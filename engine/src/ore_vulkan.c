// ore_vulkan.c - the FastConformer encoder on a graphics card through Vulkan.
//
// One path for every maker on Windows and Linux: plain Vulkan 1.0 compute with
// storage buffers, no extension and no optional feature. The sums are the ones
// ore_encoder.c does, in single precision and with the same weights, so a
// clip gives the same words; what differs is that activations are not rounded
// to 8 bits on the way, as the processor's kernels round them for speed.
//
// The shaders are in engine/shaders, compiled into ore_vulkan_shaders.h.
#include "ore_vulkan.h"

#if ORE_HAS_VULKAN

#include "ore.h"
#include "ore_internal.h"
#include "ore_vulkan_shaders.h"

#include <stdio.h>

#define VK_NO_PROTOTYPES
#include <vulkan/vulkan_core.h>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
static SRWLOCK g_mu = SRWLOCK_INIT;
static void    lock(void) { AcquireSRWLockExclusive(&g_mu); }
static void    unlock(void) { ReleaseSRWLockExclusive(&g_mu); }
#else
#include <pthread.h>
static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER;
static void            lock(void) { pthread_mutex_lock(&g_mu); }
static void            unlock(void) { pthread_mutex_unlock(&g_mu); }
#endif

// ---- the card ---------------------------------------------------------------

#define INSTANCE_FUNCTIONS(X)              \
    X(DestroyInstance)                     \
    X(EnumeratePhysicalDevices)            \
    X(GetPhysicalDeviceProperties)         \
    X(GetPhysicalDeviceMemoryProperties)   \
    X(GetPhysicalDeviceQueueFamilyProperties) \
    X(CreateDevice)                        \
    X(EnumerateDeviceExtensionProperties)  \
    X(GetDeviceProcAddr)

#define DEVICE_FUNCTIONS(X)        \
    X(DestroyDevice)               \
    X(GetDeviceQueue)              \
    X(QueueSubmit)                 \
    X(DeviceWaitIdle)              \
    X(AllocateMemory)              \
    X(FreeMemory)                  \
    X(MapMemory)                   \
    X(FlushMappedMemoryRanges)     \
    X(InvalidateMappedMemoryRanges) \
    X(BindBufferMemory)            \
    X(GetBufferMemoryRequirements) \
    X(CreateFence)                 \
    X(DestroyFence)                \
    X(ResetFences)                 \
    X(WaitForFences)               \
    X(CreateBuffer)                \
    X(DestroyBuffer)               \
    X(CreateShaderModule)          \
    X(DestroyShaderModule)         \
    X(CreateComputePipelines)      \
    X(DestroyPipeline)             \
    X(CreatePipelineLayout)        \
    X(DestroyPipelineLayout)       \
    X(CreateDescriptorSetLayout)   \
    X(DestroyDescriptorSetLayout)  \
    X(CreateDescriptorPool)        \
    X(DestroyDescriptorPool)       \
    X(ResetDescriptorPool)         \
    X(AllocateDescriptorSets)      \
    X(UpdateDescriptorSets)        \
    X(CreateCommandPool)           \
    X(DestroyCommandPool)          \
    X(ResetCommandPool)            \
    X(AllocateCommandBuffers)      \
    X(BeginCommandBuffer)          \
    X(EndCommandBuffer)            \
    X(CmdBindPipeline)             \
    X(CmdBindDescriptorSets)       \
    X(CmdDispatch)                 \
    X(CmdPushConstants)            \
    X(CmdCopyBuffer)               \
    X(CmdPipelineBarrier)

#define BINDINGS 6           // storage buffers a shader may use
#define PUSH_BYTES 32
#define CHUNK_BYTES ((VkDeviceSize) 256 << 20)  // one buffer of weights
#define STAGING_BYTES ((VkDeviceSize) 32 << 20)
#define LAYERS_A_SUBMIT 4    // Windows takes a card back from work that lasts two seconds, so
#define LONG_CLIP       128  // frames (10 s) from which every layer is a submit of its own
#define MAX_SUBMITS     96   // of one clip

enum { GEMM_Q80, GEMM_Q4K, GEMM_F32, GEMM_KINDS };
enum { THEN_WRITE, THEN_SILU, THEN_ADD, THEN_ADD_HALF, THEN_RELU, THEN_RELU_FLAT, THEN_COUNT };
enum { P_NORM, P_SCORES, P_SOFTMAX, P_MIX, P_GLU, P_DEPTH, P_OWNER, P_FIRST, P_HALVE, P_PACK, P_COUNT };

typedef struct {
    PFN_vkGetInstanceProcAddr GetInstanceProcAddr;
#define X(name) PFN_vk##name name;
    INSTANCE_FUNCTIONS(X)
    DEVICE_FUNCTIONS(X)
#undef X
    VkInstance                       instance;
    VkPhysicalDevice                 physical;
    VkPhysicalDeviceProperties       props;
    VkPhysicalDeviceMemoryProperties mem;
    VkDevice                         device;
    VkQueue                          queue;
    uint32_t                         family;
    VkDescriptorSetLayout            sets;
    VkPipelineLayout                 layout;
    VkPipeline                       gemm[GEMM_KINDS][THEN_COUNT][2];
    VkPipeline                       plain[P_COUNT];
    uint64_t                         patience;  // nanoseconds one clip may take before the card counts as stuck
    int                              ready, lost;
    int                              stuck;  // it may still write to what it was given, so nothing is freed any more
} card;

static card g_card;

static int make_pipeline(const uint32_t * code, size_t bytes, const VkSpecializationInfo * spec, VkPipeline * out) {
    card *                   c  = &g_card;
    VkShaderModuleCreateInfo mi = { VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, NULL, 0, bytes, code };
    VkShaderModule           module;
    if (c->CreateShaderModule(c->device, &mi, NULL, &module) != VK_SUCCESS) return 0;
    VkComputePipelineCreateInfo pi;
    memset(&pi, 0, sizeof pi);
    pi.sType                     = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO;
    pi.stage.sType               = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
    pi.stage.stage               = VK_SHADER_STAGE_COMPUTE_BIT;
    pi.stage.module              = module;
    pi.stage.pName               = "main";
    pi.stage.pSpecializationInfo = spec;
    pi.layout                    = c->layout;
    const VkResult r = c->CreateComputePipelines(c->device, VK_NULL_HANDLE, 1, &pi, NULL, out);
    c->DestroyShaderModule(c->device, module, NULL);
    return r == VK_SUCCESS;
}

static VkPipeline gemm_pipeline(int kind, int then, int bias) {
    static const struct {
        const uint32_t * code;
        size_t           bytes;
    } src[GEMM_KINDS] = { { k_gemm_q80_spv, sizeof k_gemm_q80_spv },
                          { k_gemm_q4k_spv, sizeof k_gemm_q4k_spv },
                          { k_gemm_f32_spv, sizeof k_gemm_f32_spv } };
    VkPipeline * p = &g_card.gemm[kind][then][bias];
    if (!*p) {
        const uint32_t                 values[2] = { (uint32_t) then, (uint32_t) bias };
        const VkSpecializationMapEntry map[2]    = { { 0, 0, 4 }, { 1, 4, 4 } };
        const VkSpecializationInfo     spec      = { 2, map, sizeof values, values };
        if (!make_pipeline(src[kind].code, src[kind].bytes, &spec, p)) *p = VK_NULL_HANDLE;
    }
    return *p;
}

// Everything the encoder is made of, compiled before the first clip.
static int make_pipelines(void) {
    static const struct {
        const uint32_t * code;
        size_t           bytes;
    } src[P_COUNT] = {
        { k_norm_spv, sizeof k_norm_spv },       { k_scores_spv, sizeof k_scores_spv },
        { k_softmax_spv, sizeof k_softmax_spv }, { k_mix_spv, sizeof k_mix_spv },
        { k_glu_spv, sizeof k_glu_spv },         { k_depth_spv, sizeof k_depth_spv },
        { k_owner_spv, sizeof k_owner_spv },     { k_first_spv, sizeof k_first_spv },
        { k_halve_spv, sizeof k_halve_spv },     { k_pack_spv, sizeof k_pack_spv },
    };
    for (int i = 0; i < P_COUNT; ++i) {
        if (!g_card.plain[i] && !make_pipeline(src[i].code, src[i].bytes, NULL, &g_card.plain[i])) return 0;
    }
    return 1;
}

// Discrete before integrated before virtual; a processor pretending to be a
// card only when the caller asks for it, to test the arithmetic.
static int rank_of(VkPhysicalDeviceType type, int software) {
    switch (type) {
        case VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU: return 4;
        case VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU: return 3;
        case VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU: return 2;
        default: return software ? 1 : 0;
    }
}

static int open_card(card * c, int software) {
    const VkApplicationInfo app = { VK_STRUCTURE_TYPE_APPLICATION_INFO, NULL, "ore", 1, "ore", 1, VK_API_VERSION_1_0 };
    VkInstanceCreateInfo    ii;
    memset(&ii, 0, sizeof ii);
    ii.sType            = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
    ii.pApplicationInfo = &app;
    PFN_vkCreateInstance create = (PFN_vkCreateInstance) c->GetInstanceProcAddr(NULL, "vkCreateInstance");
    if (!create) return 0;
    if (create(&ii, NULL, &c->instance) != VK_SUCCESS) {
        // MoltenVK, which the tests use on a Mac, asks to be named.
        static const char * const portability[] = { "VK_KHR_portability_enumeration" };
        ii.flags                   = 1;  // VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR
        ii.enabledExtensionCount   = 1;
        ii.ppEnabledExtensionNames = portability;
        if (create(&ii, NULL, &c->instance) != VK_SUCCESS) return 0;
    }
#define X(name)                                                                           \
    c->name = (PFN_vk##name) c->GetInstanceProcAddr(c->instance, "vk" #name);             \
    if (!c->name) return 0;
    INSTANCE_FUNCTIONS(X)
#undef X

    VkPhysicalDevice found[16];
    uint32_t         n = 16;
    const VkResult   r = c->EnumeratePhysicalDevices(c->instance, &n, found);
    if (r != VK_SUCCESS && r != VK_INCOMPLETE) return 0;
    int best = 0;
    for (uint32_t i = 0; i < n; ++i) {
        VkPhysicalDeviceProperties p;
        c->GetPhysicalDeviceProperties(found[i], &p);
        const VkPhysicalDeviceLimits * l    = &p.limits;
        const int                      rank = rank_of(p.deviceType, software);
        if (rank <= best || l->maxPerStageDescriptorStorageBuffers < BINDINGS ||
            l->maxComputeSharedMemorySize < 16384 || l->maxComputeWorkGroupInvocations < 64 ||
            l->maxComputeWorkGroupSize[0] < 64 || l->maxPushConstantsSize < PUSH_BYTES ||
            l->maxStorageBufferRange < (128u << 20) - 1u) {
            continue;
        }
        VkQueueFamilyProperties fam[16];
        uint32_t                nf = 16;
        c->GetPhysicalDeviceQueueFamilyProperties(found[i], &nf, fam);
        int family = -1;
        for (uint32_t f = 0; f < nf; ++f) {
            if (!(fam[f].queueFlags & VK_QUEUE_COMPUTE_BIT) || fam[f].queueCount == 0) continue;
            // A queue without graphics leaves the screen's own work alone.
            if (family < 0 || !(fam[f].queueFlags & VK_QUEUE_GRAPHICS_BIT)) family = (int) f;
        }
        if (family < 0) continue;
        best        = rank;
        c->physical = found[i];
        c->props    = p;
        c->family   = (uint32_t) family;
    }
    if (!best) return 0;
    c->GetPhysicalDeviceMemoryProperties(c->physical, &c->mem);

    const float             priority = 0.5f;
    VkDeviceQueueCreateInfo qi       = { VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, NULL, 0, c->family, 1, &priority };
    VkDeviceCreateInfo      di;
    memset(&di, 0, sizeof di);
    di.sType                = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO;
    di.queueCreateInfoCount = 1;
    di.pQueueCreateInfos    = &qi;
    // A device that names this extension must have it switched on (MoltenVK).
    static const char * const subset[] = { "VK_KHR_portability_subset" };
    static VkExtensionProperties ext[512];
    uint32_t                     ne = 512;
    if (c->EnumerateDeviceExtensionProperties(c->physical, NULL, &ne, ext) >= 0) {
        for (uint32_t i = 0; i < ne; ++i) {
            if (strcmp(ext[i].extensionName, subset[0]) == 0) {
                di.enabledExtensionCount   = 1;
                di.ppEnabledExtensionNames = subset;
            }
        }
    }
    if (c->CreateDevice(c->physical, &di, NULL, &c->device) != VK_SUCCESS) return 0;
#define X(name)                                                                 \
    c->name = (PFN_vk##name) c->GetDeviceProcAddr(c->device, "vk" #name);       \
    if (!c->name) return 0;
    DEVICE_FUNCTIONS(X)
#undef X
    c->GetDeviceQueue(c->device, c->family, 0, &c->queue);

    VkDescriptorSetLayoutBinding b[BINDINGS];
    memset(b, 0, sizeof b);
    for (uint32_t i = 0; i < BINDINGS; ++i) {
        b[i].binding         = i;
        b[i].descriptorType  = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
        b[i].descriptorCount = 1;
        b[i].stageFlags      = VK_SHADER_STAGE_COMPUTE_BIT;
    }
    const VkDescriptorSetLayoutCreateInfo si = { VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO, NULL, 0, BINDINGS, b };
    if (c->CreateDescriptorSetLayout(c->device, &si, NULL, &c->sets) != VK_SUCCESS) return 0;
    const VkPushConstantRange        range = { VK_SHADER_STAGE_COMPUTE_BIT, 0, PUSH_BYTES };
    const VkPipelineLayoutCreateInfo li    = { VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO, NULL, 0, 1, &c->sets, 1, &range };
    if (c->CreatePipelineLayout(c->device, &li, NULL, &c->layout) != VK_SUCCESS) return 0;
    return make_pipelines();
}

static void close_card(card * c) {
    if (c->device) {
        for (int k = 0; k < GEMM_KINDS; ++k)
            for (int t = 0; t < THEN_COUNT; ++t)
                for (int b = 0; b < 2; ++b)
                    if (c->gemm[k][t][b]) c->DestroyPipeline(c->device, c->gemm[k][t][b], NULL);
        for (int i = 0; i < P_COUNT; ++i)
            if (c->plain[i]) c->DestroyPipeline(c->device, c->plain[i], NULL);
        if (c->layout) c->DestroyPipelineLayout(c->device, c->layout, NULL);
        if (c->sets) c->DestroyDescriptorSetLayout(c->device, c->sets, NULL);
        c->DestroyDevice(c->device, NULL);
    }
    if (c->instance && c->DestroyInstance) c->DestroyInstance(c->instance, NULL);
    memset(c, 0, sizeof *c);
}

int ore_graphics_attach(void * get_instance_proc_addr, int allow_software) {
    if (!get_instance_proc_addr) return 0;
    lock();
    if (!g_card.ready) {
        memset(&g_card, 0, sizeof g_card);
        memcpy(&g_card.GetInstanceProcAddr, &get_instance_proc_addr, sizeof get_instance_proc_addr);
        if (open_card(&g_card, allow_software)) {
            const int slow  = g_card.props.deviceType == VK_PHYSICAL_DEVICE_TYPE_CPU;
            g_card.patience = (uint64_t) (slow ? 1800 : 30) * 1000000000u;
            g_card.ready    = 1;
        } else {
            close_card(&g_card);
        }
    }
    const int ok = g_card.ready;
    unlock();
    return ok;
}

int          ore_vk_available(void) { return g_card.ready && !g_card.lost; }
const char * ore_vk_device_name(void) { return g_card.ready ? g_card.props.deviceName : ""; }
const char * ore_graphics_name(void) { return ore_vk_device_name(); }

// ---- memory -------------------------------------------------------------------

typedef struct {
    VkBuffer       buf;
    VkDeviceMemory mem;
    VkDeviceSize   size;
    uint8_t *      map;       // NULL when only the card can reach it
    int            coherent;
} vk_buf;

typedef struct {
    VkBuffer     buf;
    VkDeviceSize off, size;
} vk_slice;

static void buf_free(vk_buf * b) {
    card * c = &g_card;
    if (b->buf && !c->stuck) c->DestroyBuffer(c->device, b->buf, NULL);
    if (b->mem && !c->stuck) c->FreeMemory(c->device, b->mem, NULL);
    memset(b, 0, sizeof *b);
}

static int memory_type(uint32_t allowed, VkMemoryPropertyFlags want, VkDeviceSize room) {
    const VkPhysicalDeviceMemoryProperties * m = &g_card.mem;
    for (uint32_t i = 0; i < m->memoryTypeCount; ++i) {
        if (!(allowed & (1u << i)) || (m->memoryTypes[i].propertyFlags & want) != want) continue;
        if (m->memoryHeaps[m->memoryTypes[i].heapIndex].size < room) continue;
        return (int) i;
    }
    return -1;
}

enum { MEM_CARD, MEM_CARD_MAPPED, MEM_UPLOAD, MEM_READBACK };

// `room`: how large the heap must be. A card's window into its own memory is
// often 256 MB, too small for the weights and no reason to fail.
static int buf_make(vk_buf * b, VkDeviceSize size, int where, VkDeviceSize room) {
    card * c = &g_card;
    memset(b, 0, sizeof *b);
    const VkBufferCreateInfo bi = { VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, NULL, 0, size,
                                    VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VK_BUFFER_USAGE_TRANSFER_SRC_BIT |
                                        VK_BUFFER_USAGE_TRANSFER_DST_BIT,
                                    VK_SHARING_MODE_EXCLUSIVE, 0, NULL };
    if (c->CreateBuffer(c->device, &bi, NULL, &b->buf) != VK_SUCCESS) return 0;
    VkMemoryRequirements req;
    c->GetBufferMemoryRequirements(c->device, b->buf, &req);
    const VkMemoryPropertyFlags dev = VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, vis = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT,
                                coh = VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, hot = VK_MEMORY_PROPERTY_HOST_CACHED_BIT;
    int type = -1;
    if (where == MEM_CARD_MAPPED) {
        type = memory_type(req.memoryTypeBits, dev | vis | coh, room);
    } else if (where == MEM_CARD) {
        type = memory_type(req.memoryTypeBits, dev, room);
        if (type < 0) type = memory_type(req.memoryTypeBits, 0, room);
    } else {
        if (where == MEM_READBACK) type = memory_type(req.memoryTypeBits, vis | hot, room);
        if (type < 0) type = memory_type(req.memoryTypeBits, vis | coh, room);
        if (type < 0) type = memory_type(req.memoryTypeBits, vis, room);
    }
    const VkMemoryAllocateInfo ai = { VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, NULL, req.size, (uint32_t) (type < 0 ? 0 : type) };
    if (type < 0 || c->AllocateMemory(c->device, &ai, NULL, &b->mem) != VK_SUCCESS ||
        c->BindBufferMemory(c->device, b->buf, b->mem, 0) != VK_SUCCESS) {
        buf_free(b);
        return 0;
    }
    b->size     = size;
    b->coherent = (c->mem.memoryTypes[type].propertyFlags & coh) != 0;
    if (where != MEM_CARD) {
        void * p = NULL;
        if (c->MapMemory(c->device, b->mem, 0, VK_WHOLE_SIZE, 0, &p) != VK_SUCCESS) {
            buf_free(b);
            return 0;
        }
        b->map = (uint8_t *) p;
    }
    return 1;
}

static void buf_sync(const vk_buf * b, int to_card) {
    if (b->coherent) return;
    const VkMappedMemoryRange r = { VK_STRUCTURE_TYPE_MAPPED_MEMORY_RANGE, NULL, b->mem, 0, VK_WHOLE_SIZE };
    if (to_card) g_card.FlushMappedMemoryRanges(g_card.device, 1, &r);
    else g_card.InvalidateMappedMemoryRanges(g_card.device, 1, &r);
}

// Room for `need` bytes, kept between clips and grown when a longer one comes.
static int buf_need(vk_buf * b, VkDeviceSize need, int where) {
    if (b->buf && b->size >= need) return 1;
    buf_free(b);
    return buf_make(b, (need + 65535) & ~(VkDeviceSize) 65535, where, 0);
}

static vk_slice whole(const vk_buf * b) {
    vk_slice s = { b->buf, 0, VK_WHOLE_SIZE };
    return s;
}

// ---- commands -------------------------------------------------------------------

typedef struct {
    VkCommandPool    pool;
    VkDescriptorPool sets;
    uint32_t         max_sets;
    VkCommandBuffer  cmd[MAX_SUBMITS];  // one a submit
    VkFence          fence[MAX_SUBMITS];
    int              n, open, failed;
    VkBuffer         spare;  // stands in for bindings a shader doesn't use
} recorder;

static void rec_free(recorder * r) {
    card * c = &g_card;
    if (c->stuck) memset(r, 0, sizeof *r);
    for (int i = 0; i < MAX_SUBMITS; ++i)
        if (r->fence[i]) c->DestroyFence(c->device, r->fence[i], NULL);
    if (r->sets) c->DestroyDescriptorPool(c->device, r->sets, NULL);
    if (r->pool) c->DestroyCommandPool(c->device, r->pool, NULL);
    memset(r, 0, sizeof *r);
}

static int rec_make(recorder * r, uint32_t dispatches, VkBuffer spare) {
    card * c = &g_card;
    memset(r, 0, sizeof *r);
    r->spare    = spare;
    r->max_sets = dispatches;
    const VkCommandPoolCreateInfo    pi   = { VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, NULL, 0, c->family };
    const VkDescriptorPoolSize       size = { VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, dispatches * BINDINGS };
    const VkDescriptorPoolCreateInfo di   = { VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO, NULL, 0, dispatches, 1, &size };
    if (c->CreateCommandPool(c->device, &pi, NULL, &r->pool) != VK_SUCCESS ||
        c->CreateDescriptorPool(c->device, &di, NULL, &r->sets) != VK_SUCCESS) {
        rec_free(r);
        return 0;
    }
    const VkCommandBufferAllocateInfo ai = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, NULL, r->pool,
                                             VK_COMMAND_BUFFER_LEVEL_PRIMARY, MAX_SUBMITS };
    if (c->AllocateCommandBuffers(c->device, &ai, r->cmd) != VK_SUCCESS) {
        rec_free(r);
        return 0;
    }
    return 1;
}

static void rec_reset(recorder * r) {
    card * c = &g_card;
    r->n = r->open = r->failed = 0;
    if (c->ResetCommandPool(c->device, r->pool, 0) != VK_SUCCESS ||
        c->ResetDescriptorPool(c->device, r->sets, 0) != VK_SUCCESS) {
        r->failed = 1;
    }
}

static VkCommandBuffer rec_cmd(recorder * r) {
    if (!r->open) {
        const VkCommandBufferBeginInfo bi = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, NULL,
                                              VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT, NULL };
        if (r->n >= MAX_SUBMITS || g_card.BeginCommandBuffer(r->cmd[r->n], &bi) != VK_SUCCESS) {
            r->failed = 1;
            return VK_NULL_HANDLE;
        }
        r->open = 1;
    }
    return r->cmd[r->n];
}

// What comes after sees everything written before.
static void rec_barrier(recorder * r) {
    const VkCommandBuffer cmd = rec_cmd(r);
    if (r->failed) return;
    const VkAccessFlags   rw = VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT | VK_ACCESS_TRANSFER_READ_BIT |
                             VK_ACCESS_TRANSFER_WRITE_BIT;
    const VkMemoryBarrier b  = { VK_STRUCTURE_TYPE_MEMORY_BARRIER, NULL,
                                 VK_ACCESS_SHADER_WRITE_BIT | VK_ACCESS_TRANSFER_WRITE_BIT, rw };
    const VkPipelineStageFlags at = VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_TRANSFER_BIT;
    g_card.CmdPipelineBarrier(cmd, at, at, 0, 1, &b, 0, NULL, 0, NULL);
}

static void rec_run(recorder * r, VkPipeline p, const void * push, uint32_t push_bytes, uint32_t x, uint32_t y,
                    uint32_t z, int n, const vk_slice * s) {
    card *                c   = &g_card;
    const VkCommandBuffer cmd = rec_cmd(r);
    if (!p) r->failed = 1;
    if (r->failed) return;
    VkDescriptorSet                   set;
    const VkDescriptorSetAllocateInfo ai = { VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO, NULL, r->sets, 1, &c->sets };
    if (c->AllocateDescriptorSets(c->device, &ai, &set) != VK_SUCCESS) {
        r->failed = 1;
        return;
    }
    VkDescriptorBufferInfo info[BINDINGS];
    for (int i = 0; i < BINDINGS; ++i) {
        const int used = i < n && s[i].buf;
        info[i].buffer = used ? s[i].buf : r->spare;
        info[i].offset = used ? s[i].off : 0;
        info[i].range  = used ? s[i].size : VK_WHOLE_SIZE;
    }
    VkWriteDescriptorSet w;
    memset(&w, 0, sizeof w);
    w.sType           = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
    w.dstSet          = set;
    w.descriptorCount = BINDINGS;
    w.descriptorType  = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
    w.pBufferInfo     = info;
    c->UpdateDescriptorSets(c->device, 1, &w, 0, NULL);
    c->CmdBindPipeline(cmd, VK_PIPELINE_BIND_POINT_COMPUTE, p);
    c->CmdBindDescriptorSets(cmd, VK_PIPELINE_BIND_POINT_COMPUTE, c->layout, 0, 1, &set, 0, NULL);
    c->CmdPushConstants(cmd, c->layout, VK_SHADER_STAGE_COMPUTE_BIT, 0, push_bytes, push);
    c->CmdDispatch(cmd, x, y, z);
}

static void rec_copy(recorder * r, VkBuffer from, VkDeviceSize from_off, VkBuffer to, VkDeviceSize to_off,
                     VkDeviceSize size) {
    const VkCommandBuffer cmd = rec_cmd(r);
    if (r->failed) return;
    const VkBufferCopy region = { from_off, to_off, size };
    g_card.CmdCopyBuffer(cmd, from, to, 1, &region);
}

// Hands what was recorded to the card and goes on recording.
static int rec_submit(recorder * r) {
    card * c = &g_card;
    if (r->failed) return 0;
    if (!r->open) return 1;
    // The host reads what the last commands wrote.
    const VkMemoryBarrier b = { VK_STRUCTURE_TYPE_MEMORY_BARRIER, NULL,
                                VK_ACCESS_SHADER_WRITE_BIT | VK_ACCESS_TRANSFER_WRITE_BIT, VK_ACCESS_HOST_READ_BIT };
    c->CmdPipelineBarrier(r->cmd[r->n], VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_TRANSFER_BIT,
                          VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &b, 0, NULL, 0, NULL);
    r->open = 0;
    if (c->EndCommandBuffer(r->cmd[r->n]) != VK_SUCCESS) return 0;
    if (!r->fence[r->n]) {
        const VkFenceCreateInfo fi = { VK_STRUCTURE_TYPE_FENCE_CREATE_INFO, NULL, 0 };
        if (c->CreateFence(c->device, &fi, NULL, &r->fence[r->n]) != VK_SUCCESS) return 0;
    } else if (c->ResetFences(c->device, 1, &r->fence[r->n]) != VK_SUCCESS) {
        return 0;
    }
    VkSubmitInfo si;
    memset(&si, 0, sizeof si);
    si.sType              = VK_STRUCTURE_TYPE_SUBMIT_INFO;
    si.commandBufferCount = 1;
    si.pCommandBuffers    = &r->cmd[r->n];
    lock();  // one queue for all sessions
    const VkResult v = c->QueueSubmit(c->queue, 1, &si, r->fence[r->n]);
    if (v == VK_ERROR_DEVICE_LOST) c->lost = 1;
    unlock();
    if (v != VK_SUCCESS) return 0;
    r->n++;
    return 1;
}

static int rec_wait(recorder * r) {
    card * c = &g_card;
    if (!r->n) return 1;
    const VkResult v = c->WaitForFences(c->device, (uint32_t) r->n, r->fence, VK_TRUE, c->patience);
    if (v == VK_SUCCESS) return 1;
    if (v == VK_TIMEOUT) c->stuck = 1;
    c->lost = 1;  // the processor takes over for good
    return 0;
}

// ---- the weights ------------------------------------------------------------------

typedef struct {
    vk_slice s;
    int      kind;  // GEMM_*
} vk_weight;

typedef struct {
    vk_slice  norm_ff1_w, norm_ff1_b, norm_attn_w, norm_attn_b, norm_conv_w, norm_conv_b, norm_ff2_w, norm_ff2_b,
        norm_out_w, norm_out_b, pos_u, pos_v, taps, bn_scale, bn_bias;
    vk_weight ff1_l1, ff1_l2, att_q, att_k, att_v, att_out, att_pos, pw1, pw2, ff2_l1, ff2_l2;
    // Optional; an empty slice when the model has none.
    vk_slice ff1_l1_b, ff1_l2_b, att_q_b, att_k_b, att_v_b, att_out_b, att_pos_b, pw1_b, pw2_b, ff2_l1_b, ff2_l2_b;
    vk_slice fddt_w, fddt_b;
} vk_block;

#define MAX_CHUNKS 16

struct ore_vk_model {
    vk_buf     chunk[MAX_CHUNKS];
    int        n_chunks;
    vk_slice   c0w, c0b, c2t, c2b, c3b, c5t, c5b, c6b, pre_out_b, enc_b;
    vk_weight  c3w, c6w, pre_out, enc;
    vk_block * blocks;
    // Relative positions seen through every layer's weights, for clips of up
    // to `pos_cap` frames, as half floats.
    vk_buf     pos;
    int        pos_cap;
};

// Packs weights and carries them to the card: straight into its memory where
// the processor can write there, otherwise through a buffer both can reach.
typedef struct {
    ore_vk_model * vm;
    VkDeviceSize   used;       // of the last chunk
    VkDeviceSize   room;       // the whole model
    vk_buf         staging;
    VkDeviceSize   staged;
    recorder       rec;
    int            direct, failed;
} uploader;

static void up_flush(uploader * u) {
    if (u->failed || !u->staged) return;
    buf_sync(&u->staging, 1);
    if (!rec_submit(&u->rec) || !rec_wait(&u->rec)) u->failed = 1;
    rec_reset(&u->rec);
    u->staged = 0;
}

static uint8_t * up_room(uploader * u, VkDeviceSize bytes, vk_slice * out) {
    ore_vk_model *     vm    = u->vm;
    const VkDeviceSize align = ORE_MAX(g_card.props.limits.minStorageBufferOffsetAlignment, 16);
    if (u->failed) return NULL;
    u->used = (u->used + align - 1) / align * align;
    if (!vm->n_chunks || u->used + bytes > vm->chunk[vm->n_chunks - 1].size) {
        const VkDeviceSize size = ORE_MAX(ORE_MIN(CHUNK_BYTES, u->room), bytes);
        if (vm->n_chunks == MAX_CHUNKS) {
            u->failed = 1;
            return NULL;
        }
        vk_buf * b = &vm->chunk[vm->n_chunks];
        if (!vm->n_chunks) u->direct = buf_make(b, size, MEM_CARD_MAPPED, u->room + u->room / 2);
        else if (u->direct && !buf_make(b, size, MEM_CARD_MAPPED, 0)) u->failed = 1;
        if (!u->direct && !buf_make(b, size, MEM_CARD, u->room)) u->failed = 1;
        if (u->failed) return NULL;
        u->room -= ORE_MIN(u->room, size);
        vm->n_chunks++;
        u->used = 0;
    }
    vk_buf * b = &vm->chunk[vm->n_chunks - 1];
    out->buf   = b->buf;
    out->off   = u->used;
    out->size  = bytes;
    u->used += bytes;
    if (u->direct) return b->map + out->off;
    if (u->staged + bytes > STAGING_BYTES) up_flush(u);
    if (u->failed || bytes > STAGING_BYTES) {
        u->failed = 1;
        return NULL;
    }
    rec_copy(&u->rec, u->staging.buf, u->staged, b->buf, out->off, bytes);
    uint8_t * p = u->staging.map + u->staged;
    u->staged += (bytes + 15) & ~(VkDeviceSize) 15;
    return p;
}

static vk_slice up_floats(uploader * u, const float * x, size_t n) {
    vk_slice s = { VK_NULL_HANDLE, 0, 0 };
    if (!x) return s;
    uint8_t * p = up_room(u, n * sizeof(float), &s);
    if (p) memcpy(p, x, n * sizeof(float));
    return s;
}

static vk_slice up_tensor(uploader * u, const ore_tensor * t) {
    if (t->type != ORE_T_F32) u->failed = 1;
    return up_floats(u, (const float *) t->data, t->bytes / sizeof(float));
}

static size_t packed_bytes(const ore_tensor * t) {
    size_t n = 1;
    for (uint32_t i = 0; i < t->n_dims; ++i) n *= (size_t) t->dims[i];
    switch (t->type) {
        case ORE_T_Q8_0: return n / 32 * 36;
        case ORE_T_Q4_K: return n / 32 * 24;
        case ORE_T_F16:
        case ORE_T_F32: return n * 4;
        default: return 0;
    }
}

static vk_weight up_weight(uploader * u, const ore_tensor * t) {
    vk_weight    w     = { { VK_NULL_HANDLE, 0, 0 }, GEMM_F32 };
    const size_t bytes = packed_bytes(t);
    uint8_t *    p     = bytes ? up_room(u, bytes, &w.s) : NULL;
    if (!p) {
        u->failed = 1;
        return w;
    }
    if (t->type == ORE_T_Q8_0) {
        w.kind = GEMM_Q80;
        for (size_t i = 0; i < bytes / 36; ++i) {
            const uint8_t * b = t->data + i * ORE_Q80_BYTES;
            uint16_t        h;
            memcpy(&h, b, 2);
            const float d = ore_f16_to_f32(h);
            memcpy(p + i * 36, &d, 4);
            memcpy(p + i * 36 + 4, b + 2, 32);
        }
    } else if (t->type == ORE_T_Q4_K) {
        w.kind = GEMM_Q4K;
        for (size_t i = 0; i < bytes / (24 * 8); ++i) {
            const uint8_t * b = t->data + i * ORE_Q4K_BYTES;
            uint16_t        h[2];
            uint8_t         sc[8], mn[8];
            memcpy(h, b, 4);
            ore_q4k_scales(b, sc, mn);
            const float d = ore_f16_to_f32(h[0]), dmin = ore_f16_to_f32(h[1]);
            for (int g = 0; g < 8; ++g) {
                uint8_t *       o     = p + (i * 8 + (size_t) g) * 24;
                const uint8_t * q     = b + 16 + (g >> 1) * 32;
                const int       shift = (g & 1) * 4;
                const float     v[2]  = { d * (float) sc[g], dmin * (float) mn[g] };
                memcpy(o, v, 8);
                for (int j = 0; j < 16; ++j) {
                    o[8 + j] = (uint8_t) (((q[2 * j] >> shift) & 15) | (((q[2 * j + 1] >> shift) & 15) << 4));
                }
            }
        }
    } else if (t->type == ORE_T_F16) {
        float * f = (float *) (void *) p;
        for (size_t i = 0; i < bytes / 4; ++i) {
            uint16_t h;
            memcpy(&h, t->data + 2 * i, 2);
            f[i] = ore_f16_to_f32(h);
        }
    } else {
        memcpy(p, t->data, bytes);
    }
    return w;
}

void ore_vk_model_destroy(ore_vk_model * vm) {
    if (!vm) return;
    if (g_card.device) {
        g_card.DeviceWaitIdle(g_card.device);
        for (int i = 0; i < vm->n_chunks; ++i) buf_free(&vm->chunk[i]);
        buf_free(&vm->pos);
    }
    free(vm->blocks);
    free(vm);
}

static size_t model_bytes(const struct ore_model * m) {
    const size_t d = (size_t) m->d_model;
    size_t       n = packed_bytes(&m->pre_out_w) + packed_bytes(&m->enc_w_tensor) + packed_bytes(&m->c3w) +
               packed_bytes(&m->c6w) + ((size_t) 1 << 20);
    for (int l = 0; l < m->n_layers; ++l) {
        const ore_block *  b    = &m->blocks[l];
        const ore_tensor * w[]  = { &b->ff1_l1, &b->ff1_l2, &b->att_q, &b->att_k, &b->att_v, &b->att_out,
                                    &b->att_pos, &b->pw1, &b->pw2, &b->ff2_l1, &b->ff2_l2 };
        for (size_t i = 0; i < sizeof w / sizeof w[0]; ++i) n += packed_bytes(w[i]);
        n += (size_t) (24 + m->conv_kernel + 2 * ORE_MAX(1, m->ts_fddt_dim) + 4) * d * 4 + 16384;
        if (b->ff1_l1_b) n += (size_t) (2 * m->d_ff + 10 * m->d_model) * 4;
    }
    return n;
}

static ore_vk_model * model_make(const struct ore_model * m) {
    const int d = m->d_model, dff = m->d_ff, C = m->sub_ch;
    if (C % 32 || d % 32 || dff % 32 || (d / m->n_heads) % 32 || m->joint_hidden % 4 || m->ts_fddt_dim > 4) return NULL;
    ore_vk_model * vm = (ore_vk_model *) calloc(1, sizeof *vm);
    if (!vm) return NULL;
    vm->blocks = (vk_block *) calloc((size_t) m->n_layers, sizeof(vk_block));
    uploader u;
    memset(&u, 0, sizeof u);
    u.vm   = vm;
    u.room = model_bytes(m);
    if (!vm->blocks || !buf_make(&u.staging, STAGING_BYTES, MEM_UPLOAD, 0) || !rec_make(&u.rec, 1, u.staging.buf)) {
        buf_free(&u.staging);
        ore_vk_model_destroy(vm);
        return NULL;
    }
    const size_t taps = 9u * (size_t) C, D = (size_t) d;
    vm->c0w       = up_tensor(&u, &m->c0w);
    vm->c0b       = up_tensor(&u, &m->c0b);
    vm->c2t       = up_floats(&u, m->c2_t, taps);
    vm->c2b       = up_tensor(&u, &m->c2b);
    vm->c3w       = up_weight(&u, &m->c3w);
    vm->c3b       = up_tensor(&u, &m->c3b);
    vm->c5t       = up_floats(&u, m->c5_t, taps);
    vm->c5b       = up_tensor(&u, &m->c5b);
    vm->c6w       = up_weight(&u, &m->c6w);
    vm->c6b       = up_tensor(&u, &m->c6b);
    vm->pre_out   = up_weight(&u, &m->pre_out_w);
    vm->pre_out_b = up_tensor(&u, &m->pre_out_b);
    vm->enc       = up_weight(&u, &m->enc_w_tensor);
    vm->enc_b     = up_tensor(&u, &m->enc_b_tensor);
    for (int l = 0; l < m->n_layers && !u.failed; ++l) {
        const ore_block * b = &m->blocks[l];
        vk_block *        v = &vm->blocks[l];
#define NORM(name)                              \
    v->name##_w = up_tensor(&u, &b->name##_w);  \
    v->name##_b = up_tensor(&u, &b->name##_b);
        NORM(norm_ff1) NORM(norm_attn) NORM(norm_conv) NORM(norm_ff2) NORM(norm_out)
#undef NORM
        v->pos_u    = up_tensor(&u, &b->pos_u);
        v->pos_v    = up_tensor(&u, &b->pos_v);
        v->taps     = up_floats(&u, b->dw_t, (size_t) m->conv_kernel * D);
        v->bn_scale = up_floats(&u, b->bn_scale, D);
        v->bn_bias  = up_floats(&u, b->bn_bias, D);
#define WEIGHT(name, out)                 \
    v->name     = up_weight(&u, &b->name); \
    v->name##_b = up_floats(&u, b->name##_b, (size_t) (out));
        WEIGHT(ff1_l1, dff) WEIGHT(ff1_l2, d) WEIGHT(att_q, d) WEIGHT(att_k, d) WEIGHT(att_v, d) WEIGHT(att_out, d)
        WEIGHT(att_pos, d) WEIGHT(pw1, 2 * d) WEIGHT(pw2, d) WEIGHT(ff2_l1, dff) WEIGHT(ff2_l2, d)
#undef WEIGHT
        if (b->has_spk_fddt) {
            v->fddt_w = up_floats(&u, b->spk_fddt_w, 2u * D * 4u);
            v->fddt_b = up_floats(&u, b->spk_fddt_b, 2u * D);
        }
    }
    up_flush(&u);
    rec_free(&u.rec);
    buf_free(&u.staging);
    if (u.failed) {
        ore_vk_model_destroy(vm);
        return NULL;
    }
    return vm;
}

ore_vk_model * ore_vk_model_get(const struct ore_model * m) {
    static ore_atomic_i32 busy;  // the weights are packed once, by whoever comes first
    struct ore_model *    mut = (struct ore_model *) m;
    if (!m || !ore_vk_available()) return NULL;
    lock();
    const int mine = !mut->vk && !mut->vk_failed && !ore_atomic_load_i32(&busy);
    if (mine) ore_atomic_store_i32(&busy, 1);
    unlock();
    if (mine) {
        ore_vk_model * vm = model_make(m);
        lock();
        mut->vk        = vm;
        mut->vk_failed = !vm;
        ore_atomic_store_i32(&busy, 0);
        unlock();
    }
    return mut->vk;
}

// ---- a session --------------------------------------------------------------------

struct ore_vk_session {
    ore_vk_model * vm;
    recorder       rec;
    vk_buf         spare, in, mel, x[2], xn, h, q, k, v, s, o, front[2], film, frames, out, shown;
};

ore_vk_session * ore_vk_session_create(const struct ore_model * m, ore_vk_model * vm) {
    if (!vm) return NULL;
    ore_vk_session * vs = (ore_vk_session *) calloc(1, sizeof *vs);
    if (!vs) return NULL;
    vs->vm = vm;
    if (!buf_make(&vs->spare, 256, MEM_CARD, 0) ||
        !rec_make(&vs->rec, (uint32_t) (24 * m->n_layers + 32), vs->spare.buf)) {
        ore_vk_session_destroy(vs);
        return NULL;
    }
    return vs;
}

void ore_vk_session_trim(ore_vk_session * vs) {
    if (!vs) return;
    vk_buf * all[] = { &vs->in, &vs->mel, &vs->x[0], &vs->x[1], &vs->xn, &vs->h, &vs->q, &vs->k, &vs->v, &vs->s,
                       &vs->o, &vs->front[0], &vs->front[1], &vs->film, &vs->frames, &vs->out, &vs->shown };
    for (size_t i = 0; i < sizeof all / sizeof all[0]; ++i) buf_free(all[i]);
}

void ore_vk_session_destroy(ore_vk_session * vs) {
    if (!vs) return;
    ore_vk_session_trim(vs);
    rec_free(&vs->rec);
    buf_free(&vs->spare);
    free(vs);
}

static void gemm(recorder * r, const vk_weight * w, int then, vk_slice a, vk_slice y, vk_slice bias, int M, int N, int K,
                 int stride, int F) {
    const uint32_t push[5] = { (uint32_t) M, (uint32_t) N, (uint32_t) K, (uint32_t) stride, (uint32_t) F };
    const vk_slice s[4]    = { a, w->s, y, bias };
    rec_run(r, gemm_pipeline(w->kind, then, bias.buf != VK_NULL_HANDLE), push, sizeof push, (uint32_t) (N + 31) / 32,
            (uint32_t) (M + 31) / 32, 1, 4, s);
}

static void norm(recorder * r, vk_slice x, vk_slice y, vk_slice w, vk_slice b, int T, int d) {
    const uint32_t push[2] = { (uint32_t) T, (uint32_t) d };
    const vk_slice s[4]    = { x, y, w, b };
    rec_run(r, g_card.plain[P_NORM], push, sizeof push, (uint32_t) T, 1, 1, 4, s);
}

static int aborted(const struct ore_session * s) { return s->abort_fn && s->abort_fn(s->abort_user); }

// The table of positions for clips of up to `cap` frames.
static int positions(ore_vk_session * vs, const struct ore_model * m, int T) {
    ore_vk_model * vm = vs->vm;
    if (vm->pos_cap >= T) return 1;
    int       cap = ORE_MAX((T + 127) / 128 * 128, 384);  // 384 frames: every piece of up to 30.7 s
    const int d = m->d_model, P = 2 * cap - 1;
    const VkDeviceSize table = (VkDeviceSize) P * d * 4, layer = (VkDeviceSize) P * d * 2;
    recorder * r = &vs->rec;
    vk_buf     in, tmp, pos;
    memset(&in, 0, sizeof in);
    memset(&tmp, 0, sizeof tmp);
    memset(&pos, 0, sizeof pos);
    int ok = buf_make(&in, table, MEM_UPLOAD, 0) && buf_make(&tmp, table, MEM_CARD, 0) &&
             buf_make(&pos, layer * (VkDeviceSize) m->n_layers, MEM_CARD, 0);
    if (ok) {
        float *     row = (float *) (void *) in.map;
        const float ln  = (float) log(10000.0);
        for (int i = 0; i < P; ++i, row += d) {
            const float rel = (float) (cap - 1 - i);
            for (int k = 0; k < d / 2; ++k) {
                const float div = (float) exp((double) ((float) (2 * k) * (-ln / (float) d)));
                row[2 * k]      = (float) sin((double) (rel * div));
                row[2 * k + 1]  = (float) cos((double) (rel * div));
            }
        }
        buf_sync(&in, 1);
        rec_reset(r);
        const uint32_t push[2] = { (uint32_t) P, (uint32_t) d };
        for (int l = 0; l < m->n_layers; ++l) {
            const vk_block * b = &vm->blocks[l];
            const vk_slice   to[2] = { whole(&tmp), { pos.buf, layer * (VkDeviceSize) l, layer } };
            gemm(r, &b->att_pos, THEN_WRITE, whole(&in), whole(&tmp), b->att_pos_b, P, d, d, d, 1);
            rec_barrier(r);
            rec_run(r, g_card.plain[P_PACK], push, sizeof push, (uint32_t) (d / 4 + 63) / 64, (uint32_t) P, 1, 2, to);
            rec_barrier(r);
            if (l % LAYERS_A_SUBMIT == LAYERS_A_SUBMIT - 1) rec_submit(r);
        }
        ok = rec_submit(r);
        ok = rec_wait(r) && ok;
    }
    buf_free(&in);
    buf_free(&tmp);
    if (!ok) {
        buf_free(&pos);
        return 0;
    }
    lock();
    buf_free(&vm->pos);
    vm->pos     = pos;
    vm->pos_cap = cap;
    unlock();
    return 1;
}

// Voice Lock's scale and shift of every block, worked out once a clip.
static int film_of(struct ore_session * s, const struct ore_model * m, float * out) {
    const int d = m->d_model, r = m->ts_film_rank;
    float *   h = ore_buf_need(&s->spk_h, (size_t) ORE_MAX(r, 1));
    if (!h) return 0;
    for (int l = 0; l < m->n_layers; ++l) {
        const ore_block * b  = &m->blocks[l];
        float *           gb = out + (size_t) l * (size_t) (2 * d);
        if (!b->has_spk_film) {
            memset(gb, 0, (size_t) (2 * d) * sizeof(float));
            continue;
        }
        s->k->gemv_f32(b->spk_film_w1, r, m->ts_film_dim, s->owner_emb, h);
        for (int i = 0; i < r; ++i) {
            const float z = h[i] + b->spk_film_b1[i];
            h[i]          = z / (1.0f + ore_expf(-z));
        }
        s->k->gemv_f32(b->spk_film_w2, 2 * d, r, h, gb);
        for (int c = 0; c < d; ++c) {
            gb[c]     = tanhf(gb[c] + b->spk_film_b2[c]);
            gb[d + c] = gb[d + c] + b->spk_film_b2[d + c];
        }
    }
    return 1;
}

// The same intermediate results as ore_encoder.c hands to a session's dump
// callback, for comparing the two number by number.
static void show(struct ore_session * s, const char * name, vk_slice x, int rows, int cols) {
    ore_vk_session * vs = s->vk;
    if (!s->dump) return;
    const VkDeviceSize bytes = (VkDeviceSize) rows * (VkDeviceSize) cols * sizeof(float);
    if (!buf_need(&vs->shown, bytes, MEM_READBACK)) return;
    rec_copy(&vs->rec, x.buf, x.off, vs->shown.buf, 0, bytes);
    if (!rec_submit(&vs->rec) || !rec_wait(&vs->rec)) return;
    buf_sync(&vs->shown, 0);
    s->dump(s->dump_user, name, (const float *) (void *) vs->shown.map, rows, cols);
}

int ore_vk_encode(struct ore_session * s, const float * mel, int T_mel, int n_samples, const float ** enc_out,
                  int * T_out) {
    const struct ore_model * m  = s->m;
    ore_vk_session *         vs = s->vk;
    if (!vs || !ore_vk_available()) return -1;
    ore_vk_model * vm = vs->vm;
    recorder *     r  = &vs->rec;
    const int      d = m->d_model, dff = m->d_ff, C = m->sub_ch, F0 = m->n_mels, F1 = F0 / 2, F2 = F0 / 4, F3 = F0 / 8;
    const int      H1 = (T_mel - 1) / 2 + 1, H2 = (H1 - 1) / 2 + 1, H3 = (H2 - 1) / 2 + 1;
    int            len1 = H1, len2 = H2, len3 = H3;
    if (m->length_masking) {
        len1 = (n_samples / m->mel.hop_length - 1) / 2 + 1;
        len2 = (len1 - 1) / 2 + 1;
        len3 = (len2 - 1) / 2 + 1;
    }
    const int T = ORE_MIN(len3, H3), Ts = (T + 3) & ~3, H = m->n_heads, hd = d / H;
    if (T < 1) return 0;

    const VkDeviceSize f = sizeof(float), rows = (VkDeviceSize) T, x_bytes = rows * d * f;
    const VkDeviceSize first_bytes = (VkDeviceSize) H1 * F1 * C * f;
    if (first_bytes > g_card.props.limits.maxStorageBufferRange) return -1;  // over 40 s in one piece
    if (!positions(vs, m, T)) return -1;
    if (aborted(s)) return 0;

    const int owner      = s->has_owner && (m->ts_has_film || m->ts_has_fddt);
    const int has_frames = owner && m->ts_has_fddt && s->owner_fddt && s->owner_fddt_T > 0;
    const VkDeviceSize mel_bytes = (VkDeviceSize) F0 * T_mel * f, film_bytes = (VkDeviceSize) m->n_layers * 2 * d * f,
                       frame_bytes = rows * 4 * f, out_bytes = x_bytes + rows * m->joint_hidden * f;
    if (!buf_need(&vs->in, mel_bytes + film_bytes + frame_bytes, MEM_UPLOAD) || !buf_need(&vs->mel, mel_bytes, MEM_CARD) ||
        !buf_need(&vs->film, film_bytes, MEM_CARD) || !buf_need(&vs->frames, frame_bytes, MEM_CARD) ||
        !buf_need(&vs->front[0], first_bytes, MEM_CARD) ||
        !buf_need(&vs->front[1], (VkDeviceSize) H2 * F2 * C * f, MEM_CARD) || !buf_need(&vs->x[0], x_bytes, MEM_CARD) ||
        !buf_need(&vs->x[1], x_bytes, MEM_CARD) || !buf_need(&vs->xn, x_bytes, MEM_CARD) ||
        !buf_need(&vs->h, rows * ORE_MAX(dff, 2 * d) * f, MEM_CARD) || !buf_need(&vs->q, x_bytes, MEM_CARD) ||
        !buf_need(&vs->k, x_bytes, MEM_CARD) || !buf_need(&vs->v, x_bytes, MEM_CARD) ||
        !buf_need(&vs->s, (VkDeviceSize) H * T * Ts * f, MEM_CARD) || !buf_need(&vs->o, x_bytes, MEM_CARD) ||
        !buf_need(&vs->out, out_bytes, MEM_READBACK)) {
        return -1;
    }

    rec_reset(r);
    memcpy(vs->in.map, mel, (size_t) mel_bytes);
    rec_copy(r, vs->in.buf, 0, vs->mel.buf, 0, mel_bytes);
    if (owner) {
        if (!film_of(s, m, (float *) (void *) (vs->in.map + mel_bytes))) {
            s->oom = 1;
            return 0;
        }
        rec_copy(r, vs->in.buf, mel_bytes, vs->film.buf, 0, film_bytes);
    }
    if (has_frames) {
        float * o = (float *) (void *) (vs->in.map + mel_bytes + film_bytes);
        for (int t = 0; t < T; ++t) {
            const int at = ORE_MIN(ORE_MAX(s->fddt_frame_offset + t, 0), s->owner_fddt_T - 1);
            memcpy(o + (size_t) t * 4u, s->owner_fddt + (size_t) at * 4u, 4u * sizeof(float));
        }
        rec_copy(r, vs->in.buf, mel_bytes + film_bytes, vs->frames.buf, 0, frame_bytes);
    }
    buf_sync(&vs->in, 1);
    rec_barrier(r);

    // The front: three halvings of time and frequency, then the projection.
    const vk_slice fr0 = whole(&vs->front[0]), fr1 = whole(&vs->front[1]);
    {
        const uint32_t p1[6] = { (uint32_t) T_mel, (uint32_t) F0, (uint32_t) H1, (uint32_t) F1, (uint32_t) len1, (uint32_t) C };
        const vk_slice s1[4] = { whole(&vs->mel), vm->c0w, vm->c0b, fr0 };
        rec_run(r, g_card.plain[P_FIRST], p1, sizeof p1, (uint32_t) (C + 63) / 64, (uint32_t) F1, (uint32_t) H1, 4, s1);
        rec_barrier(r);
        const uint32_t p2[6] = { (uint32_t) H1, (uint32_t) F1, (uint32_t) H2, (uint32_t) F2, (uint32_t) len2, (uint32_t) C };
        const vk_slice s2[4] = { fr0, vm->c2t, vm->c2b, fr1 };
        rec_run(r, g_card.plain[P_HALVE], p2, sizeof p2, (uint32_t) (C / 4 + 63) / 64, (uint32_t) F2, (uint32_t) H2, 4, s2);
        rec_barrier(r);
        gemm(r, &vm->c3w, THEN_RELU, fr1, fr0, vm->c3b, H2 * F2, C, C, C, 1);
        rec_barrier(r);
        const uint32_t p5[6] = { (uint32_t) H2, (uint32_t) F2, (uint32_t) T, (uint32_t) F3, (uint32_t) len3, (uint32_t) C };
        const vk_slice s5[4] = { fr0, vm->c5t, vm->c5b, fr1 };
        rec_run(r, g_card.plain[P_HALVE], p5, sizeof p5, (uint32_t) (C / 4 + 63) / 64, (uint32_t) F3, (uint32_t) T, 4, s5);
        rec_barrier(r);
        gemm(r, &vm->c6w, THEN_RELU_FLAT, fr1, fr0, vm->c6b, T * F3, C, C, C * F3, F3);
        rec_barrier(r);
        gemm(r, &vm->pre_out, THEN_WRITE, fr0, whole(&vs->x[0]), vm->pre_out_b, T, d, C * F3, d, 1);
        rec_barrier(r);
        rec_submit(r);
    }

    vk_slice       x = whole(&vs->x[0]), y = whole(&vs->x[1]);
    const vk_slice xn = whole(&vs->xn), h = whole(&vs->h), q = whole(&vs->q), k = whole(&vs->k), v = whole(&vs->v),
                   sc = whole(&vs->s), o = whole(&vs->o);
    const VkDeviceSize pos_row = (VkDeviceSize) d * 2, pos_layer = pos_row * (VkDeviceSize) (2 * vm->pos_cap - 1);
    const uint32_t     across = (uint32_t) (d / 4 + 63) / 64, tiles = (uint32_t) (T + 31) / 32;
    show(s, "enc.pre_encode.out", x, T, d);
    for (int l = 0; l < m->n_layers; ++l) {
        const vk_block *  b  = &vm->blocks[l];
        const ore_block * mb = &m->blocks[l];
        const int film = owner && mb->has_spk_film, frames = has_frames && mb->has_spk_fddt;
        if (film || frames) {
            const uint32_t push[4] = { (uint32_t) T, (uint32_t) d, (uint32_t) film, (uint32_t) frames };
            const VkDeviceSize one = (VkDeviceSize) 2 * d * f;
            const vk_slice from[5] = { x, { vs->film.buf, one * (VkDeviceSize) l, one }, whole(&vs->frames), b->fddt_w, b->fddt_b };
            rec_run(r, g_card.plain[P_OWNER], push, sizeof push, (uint32_t) (d + 63) / 64, (uint32_t) T, 1, 5, from);
            rec_barrier(r);
        }
        // Feed-forward 1, half-weighted.
        norm(r, x, xn, b->norm_ff1_w, b->norm_ff1_b, T, d);
        rec_barrier(r);
        gemm(r, &b->ff1_l1, THEN_SILU, xn, h, b->ff1_l1_b, T, dff, d, dff, 1);
        rec_barrier(r);
        gemm(r, &b->ff1_l2, THEN_ADD_HALF, h, x, b->ff1_l2_b, T, d, dff, d, 1);
        rec_barrier(r);
        if (l == 0) show(s, "enc.block.0.ff1", x, T, d);

        // Self-attention with relative positions.
        norm(r, x, xn, b->norm_attn_w, b->norm_attn_b, T, d);
        rec_barrier(r);
        gemm(r, &b->att_q, THEN_WRITE, xn, q, b->att_q_b, T, d, d, d, 1);
        gemm(r, &b->att_k, THEN_WRITE, xn, k, b->att_k_b, T, d, d, d, 1);
        gemm(r, &b->att_v, THEN_WRITE, xn, v, b->att_v_b, T, d, d, d, 1);
        rec_barrier(r);
        {
            const struct {
                uint32_t T, d, hd, stride, first;
                int32_t  band;
            } push = { (uint32_t) T, (uint32_t) d, (uint32_t) hd, (uint32_t) Ts, (uint32_t) (vm->pos_cap - T), m->att_band };
            const vk_slice from[6] = { q, k, { vm->pos.buf, pos_layer * (VkDeviceSize) l, pos_layer }, b->pos_u, b->pos_v, sc };
            rec_run(r, g_card.plain[P_SCORES], &push, sizeof push, tiles, tiles, (uint32_t) H, 6, from);
            rec_barrier(r);
            const uint32_t n = (uint32_t) Ts / 4;
            rec_run(r, g_card.plain[P_SOFTMAX], &n, sizeof n, (uint32_t) T, (uint32_t) H, 1, 1, &sc);
            rec_barrier(r);
            const uint32_t mix[4] = { (uint32_t) T, (uint32_t) d, (uint32_t) hd, (uint32_t) Ts };
            const vk_slice of[3]  = { sc, v, o };
            rec_run(r, g_card.plain[P_MIX], mix, sizeof mix, (uint32_t) hd / 32, tiles, (uint32_t) H, 3, of);
            rec_barrier(r);
        }
        gemm(r, &b->att_out, THEN_ADD, o, x, b->att_out_b, T, d, d, d, 1);
        rec_barrier(r);
        if (l == 0) show(s, "enc.block.0.attn", x, T, d);

        // Convolution module.
        norm(r, x, xn, b->norm_conv_w, b->norm_conv_b, T, d);
        rec_barrier(r);
        gemm(r, &b->pw1, THEN_WRITE, xn, h, b->pw1_b, T, 2 * d, d, 2 * d, 1);
        rec_barrier(r);
        {
            const uint32_t push[3] = { (uint32_t) T, (uint32_t) d, (uint32_t) m->conv_kernel };
            const vk_slice g[2]    = { h, q };
            rec_run(r, g_card.plain[P_GLU], push, 8, across, (uint32_t) T, 1, 2, g);
            rec_barrier(r);
            const vk_slice c[5] = { q, b->taps, b->bn_scale, b->bn_bias, k };
            rec_run(r, g_card.plain[P_DEPTH], push, sizeof push, across, (uint32_t) T, 1, 5, c);
            rec_barrier(r);
        }
        gemm(r, &b->pw2, THEN_ADD, k, x, b->pw2_b, T, d, d, d, 1);
        rec_barrier(r);
        if (l == 0) show(s, "enc.block.0.conv", x, T, d);

        // Feed-forward 2, half-weighted.
        norm(r, x, xn, b->norm_ff2_w, b->norm_ff2_b, T, d);
        rec_barrier(r);
        gemm(r, &b->ff2_l1, THEN_SILU, xn, h, b->ff2_l1_b, T, dff, d, dff, 1);
        rec_barrier(r);
        gemm(r, &b->ff2_l2, THEN_ADD_HALF, h, x, b->ff2_l2_b, T, d, dff, d, 1);
        rec_barrier(r);
        if (l == 0) show(s, "enc.block.0.ff2", x, T, d);
        norm(r, x, y, b->norm_out_w, b->norm_out_b, T, d);
        rec_barrier(r);
        const vk_slice was = x;
        x                  = y;
        y                  = was;
        if (s->dump) {
            char name[32];
            snprintf(name, sizeof name, "enc.block.%d.out", l);
            show(s, name, x, T, d);
        }
        if ((T >= LONG_CLIP || l % LAYERS_A_SUBMIT == LAYERS_A_SUBMIT - 1) && l + 1 < m->n_layers) {
            rec_submit(r);
            if (aborted(s)) {
                rec_wait(r);
                return 0;
            }
        }
    }
    // The decoder's projection of the encoder comes along with it.
    gemm(r, &vm->enc, THEN_WRITE, x, h, vm->enc_b, T, m->joint_hidden, d, m->joint_hidden, 1);
    rec_barrier(r);
    rec_copy(r, x.buf, 0, vs->out.buf, 0, x_bytes);
    rec_copy(r, h.buf, 0, vs->out.buf, x_bytes, out_bytes - x_bytes);
    const int sent = rec_submit(r);
    const int done = rec_wait(r);
    if (!sent || !done) return -1;
    if (aborted(s)) return 0;
    buf_sync(&vs->out, 0);
    *enc_out            = (const float *) (void *) vs->out.map;
    *T_out              = T;
    s->dec.ext_enc_proj = (const float *) (void *) (vs->out.map + x_bytes);
    return 1;
}

#else

int          ore_graphics_attach(void * get_instance_proc_addr, int allow_software) {
    (void) get_instance_proc_addr;
    (void) allow_software;
    return 0;
}
const char * ore_graphics_name(void) { return ""; }

#endif  // ORE_HAS_VULKAN
