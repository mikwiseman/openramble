// ore_ear_metal.m - the second network's encoder on the Mac's graphics
// processor. The weights are read straight from the mapped file, and the
// matrix products are the recognizer's own shaders.
#include "ore_ear_internal.h"

#if ORE_EAR_METAL

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <stdlib.h>
#include <unistd.h>

#include "ore_metal_core.h"

// What the product shaders do with a result; the numbers are theirs.
enum { OUT_HALF = 0, OUT_ADD = 2, OUT_BIASED = 4, OUT_RELU_HALF = 5, OUT_FLOAT = 7, OUT_ACT_HALF = 8, OUT_COUNT };

enum { KIND_Q4K, KIND_Q80, KIND_F16, KIND_F32, KIND_COUNT };

enum {
    STEP_BEGIN, STEP_NORM, STEP_END, STEP_OUT_NORM, STEP_TURN, STEP_GATE, STEP_ATTEND, STEP_MEAN, STEP_CONVOLVE,
    STEP_BEGIN_LOCK, STEP_END_LOCK, STEP_LOCK_LN, STEP_LOCK_DOWN_Q80, STEP_LOCK_UP_Q80, STEP_LOCK_ZGATE,
    STEP_LOCK_LATE_ACT, STEP_LOCK_APPLY,
    STEP_COUNT
};

static const char * const k_steps[STEP_COUNT] = {
    "ear_begin",          "ear_norm",        "ear_end",          "ear_out_norm",   "ear_turn",
    "ear_gate",           "ear_attend",      "ear_mean",         "ear_convolve",   "ear_begin_lock",
    "ear_end_lock",       "ear_lock_ln",     "ear_lock_down_q80","ear_lock_up_q80","ear_lock_z_gate",
    "ear_lock_late_act",  "ear_lock_apply"
};

enum {
    ROOM_FRAMES, ROOM_X, ROOM_R, ROOM_SUM, ROOM_H, ROOM_S, ROOM_VG, ROOM_TURN, ROOM_MEAN, ROOM_PROJ,
    ROOM_LOCK_Z, ROOM_LOCK_ZH, ROOM_LOCK_FOLDED, ROOM_LOCK_FDDT,
    ROOM_ADDON_Z,
    ROOM_COUNT
};

// Laid out as GemmParams, EarParams, and EarLockParams in the shaders.
typedef struct { uint32_t M, N, K, out_stride, extra; } product_params;
typedef struct { uint32_t T, d, heads, taps; float a, b; uint32_t lang, head; } step_params;
typedef struct { uint32_t M, N, K, fddt_T, stride, flags; } lock_params;

@interface OreEarMetal : NSObject {
@public
    const ore_ear_model *       m;
    const uint8_t *             base;
    id<MTLDevice>               device;
    id<MTLCommandQueue>         queue;
    id<MTLLibrary>              library;
    id<MTLBuffer>               weights;
    id<MTLBuffer>               lock_weights;  // lazily mapped when Voice Lock runs
    const uint8_t *             lock_base;
    uint64_t                    lock_gen;
    uint64_t                    lock_folded_rev;
    id<MTLBuffer>               addon_weights;  // lazily uploaded when ORLORA01 add-on runs
    uint64_t                    addon_gen;
    id<MTLComputePipelineState> lora_down;
    id<MTLComputePipelineState> lora_up;
    id<MTLBuffer>               own;  // what is worked out when the file is opened
    size_t                      own_lang[EAR_MAX_LAYERS];
    id<MTLComputePipelineState> product[KIND_COUNT][OUT_COUNT][2];
    id<MTLComputePipelineState> step[STEP_COUNT];
    id<MTLBuffer>               room[ROOM_COUNT];
    size_t                      room_off[ROOM_COUNT];
    size_t                      room_bytes[ROOM_COUNT];
    int                         turned;  // frames the table of turns covers
    id<MTLComputeCommandEncoder> enc;
}
@end

@implementation OreEarMetal
@end

// ---- opening --------------------------------------------------------------------

static int kind_of(uint32_t type) {
    switch (type) {
        case ORE_T_Q4_K: return KIND_Q4K;
        case ORE_T_Q8_0: return KIND_Q80;
        case ORE_T_F16:  return KIND_F16;
        default:         return KIND_F32;
    }
}

static int compile_product(OreEarMetal * z, const ore_tensor * w, uint32_t out, bool float_in) {
    static const char * const names[KIND_COUNT] = { "gemm_q4k", "gemm_q80", "gemm_f16", "gemm_f32" };
    const int kind = kind_of(w->type);
    if (z->product[kind][out][float_in]) return 1;
    MTLFunctionConstantValues * v = [[MTLFunctionConstantValues alloc] init];
    [v setConstantValue:&out type:MTLDataTypeUInt atIndex:0];
    [v setConstantValue:&float_in type:MTLDataTypeBool atIndex:1];
    NSError *       err = nil;
    id<MTLFunction> f   = [z->library newFunctionWithName:[NSString stringWithUTF8String:names[kind]]
                                         constantValues:v
                                                  error:&err];
    if (f) z->product[kind][out][float_in] = [z->device newComputePipelineStateWithFunction:f error:&err];
    return z->product[kind][out][float_in] != nil;
}

static int compile_all(OreEarMetal * z) {
    z->library = ore_metal_core_library();
    if (!z->library) return 0;
    NSError * err = nil;
    for (int i = 0; i < STEP_COUNT; ++i) {
        id<MTLFunction> f = [z->library newFunctionWithName:[NSString stringWithUTF8String:k_steps[i]]];
        if (f) z->step[i] = [z->device newComputePipelineStateWithFunction:f error:&err];
        // The steps over rows count on groups of 32 lanes.
        if (!z->step[i] || [z->step[i] threadExecutionWidth] != 32) return 0;
    }

    const ore_ear_model * m  = z->m;
    int                   ok = 1;
    for (int s = 0; s < m->n_stacks; ++s) {
        ok &= compile_product(z, &m->stacks[s].in, OUT_FLOAT, true) &&
              compile_product(z, &m->stacks[s].back, OUT_ADD, true);
    }
    for (int i = 0; i < m->n_layers && ok; ++i) {
        const ear_layer * l = &m->layers[i];
        ok = compile_product(z, &l->ff1_up.w, OUT_ACT_HALF, true) && compile_product(z, &l->ff1_down.w, OUT_ADD, false) &&
             compile_product(z, &l->query_key.w, OUT_HALF, false) &&
             compile_product(z, &l->value_gate.w, OUT_HALF, true) && compile_product(z, &l->att_out.w, OUT_ADD, false) &&
             compile_product(z, &l->conv_in.w, OUT_HALF, true) && compile_product(z, &l->conv_out.w, OUT_ADD, false) &&
             compile_product(z, &l->ff2_up.w, OUT_ACT_HALF, true) && compile_product(z, &l->ff2_down.w, OUT_ADD, false);
    }
    return ok && compile_product(z, &m->lang_a.w, OUT_RELU_HALF, true) &&
           compile_product(z, &m->lang_b.w, OUT_ADD, false) && compile_product(z, &m->enc.w, OUT_BIASED, true);
}

ore_ear_metal * ore_ear_metal_open(const ore_ear_model * m) {
    @autoreleasepool {
        OreEarMetal * z = [[OreEarMetal alloc] init];
        if (!z) return NULL;
        z->m      = m;
        z->base   = ore_gguf_base(m->g);
        z->device = ore_metal_core_device();
        if (!z->device) return NULL;
        z->queue = ore_metal_core_queue();
        const size_t page = (size_t) getpagesize(), bytes = (ore_gguf_file_bytes(m->g) + page - 1) / page * page;
        if (!z->queue || bytes > (size_t) [z->device maxBufferLength]) return NULL;
        z->weights = [z->device newBufferWithBytesNoCopy:(void *) z->base
                                                  length:bytes
                                                 options:MTLResourceStorageModeShared
                                             deallocator:nil];
        const size_t up  = (size_t) m->lang_a.w.dims[1] * sizeof(float);
        size_t       own = (up + 255) / 256 * 256;
        for (int i = 0; i < m->n_layers; ++i) {
            z->own_lang[i] = own;
            if (m->layers[i].lang) own += (size_t) (2 * m->layers[i].width) * sizeof(float);
        }
        z->own = [z->device newBufferWithLength:own options:MTLResourceStorageModeShared];
        if (!z->weights || !z->own || !compile_all(z)) return NULL;
        uint8_t * p = (uint8_t *) [z->own contents];
        memcpy(p, m->lang_a_b, up);
        for (int i = 0; i < m->n_layers; ++i) {
            const ear_layer * l = &m->layers[i];
            if (l->lang) memcpy(p + z->own_lang[i], l->lang, (size_t) (2 * l->width) * sizeof(float));
        }
        return (ore_ear_metal *) CFBridgingRetain(z);
    }
}

void ore_ear_metal_close(ore_ear_metal * h) {
    if (!h) return;
    @autoreleasepool {
        (void) CFBridgingRelease((CFTypeRef) h);
    }
}

void ore_ear_metal_trim(ore_ear_metal * h) {
    if (!h) return;
    @autoreleasepool {
        OreEarMetal * z = (__bridge OreEarMetal *) h;
        for (int i = 0; i < ROOM_COUNT; ++i) {
            z->room[i]       = nil;
            z->room_off[i]   = 0;
            z->room_bytes[i] = 0;
        }
        z->lock_weights    = nil;
        z->lock_base       = NULL;
        z->lock_gen        = 0;
        z->lock_folded_rev = 0;
        z->addon_weights   = nil;
        z->addon_gen       = 0;
        z->turned          = 0;
        ore_metal_scratch_trim();
    }
}

// ---- one reading ------------------------------------------------------------------

static int make_room(OreEarMetal * z, int i, size_t bytes, MTLResourceOptions mode) {
    z->room_off[i] = 0;
    if (bytes <= z->room_bytes[i]) return 1;
    z->room[i]       = nil;
    z->room[i]       = [z->device newBufferWithLength:bytes options:mode];
    z->room_bytes[i] = z->room[i] ? bytes : 0;
    if (i == ROOM_TURN) z->turned = 0;
    if (i == ROOM_LOCK_FOLDED) z->lock_folded_rev = 0;
    return z->room[i] != nil;
}

static size_t align256(size_t n) { return (n + 255u) & ~(size_t) 255u; }

static size_t at(const OreEarMetal * z, const void * p) { return (size_t) ((const uint8_t *) p - z->base); }
static size_t lock_at(const OreEarMetal * z, const void * p) { return (size_t) ((const uint8_t *) p - z->lock_base); }

static int ensure_lock_metal(OreEarMetal * z, const ore_ear * e, int T0) {
    const struct ore_ear_lock * lk = z->m->lock;
    if (!lk) return 0;
    if (!z->lock_weights || z->lock_gen != z->m->lock_gen) {
        z->lock_weights = nil;
        z->lock_base    = lk->base;
        const size_t pg = (size_t) getpagesize();
        if (lk->is_mmap && (((uintptr_t) lk->base & (pg - 1u)) == 0u)) {
            const size_t map_len = (lk->size + pg - 1u) / pg * pg;
            if (map_len <= (size_t) [z->device maxBufferLength]) {
                z->lock_weights = [z->device newBufferWithBytesNoCopy:(void *) lk->base
                                                               length:map_len
                                                              options:MTLResourceStorageModeShared
                                                          deallocator:nil];
            }
        }
        if (!z->lock_weights) {
            z->lock_weights = [z->device newBufferWithBytes:lk->base
                                                     length:lk->size
                                                    options:MTLResourceStorageModeShared];
        }
        if (!z->lock_weights) return 0;
        if (!compile_product(z, &lk->late.mlp_in_wy, OUT_FLOAT, false)) return 0;
        z->lock_gen        = z->m->lock_gen;
        z->lock_folded_rev = 0;
    }
    const size_t P     = (size_t) T0 + 1u;
    const size_t z_w   = (size_t) ORE_MAX(lk->adapter_rank, lk->late_hidden);
    const size_t f_cnt = (size_t) ORE_MAX(1, e->lock.fddt_T);
    if (!make_room(z, ROOM_LOCK_Z, P * z_w * sizeof(float), MTLResourceStorageModePrivate) ||
        !make_room(z, ROOM_LOCK_ZH, P * z_w * sizeof(uint16_t), MTLResourceStorageModePrivate) ||
        !make_room(z, ROOM_LOCK_FOLDED, lk->folded_total_floats * sizeof(float), MTLResourceStorageModeShared) ||
        !make_room(z, ROOM_LOCK_FDDT, f_cnt * 4u * sizeof(float), MTLResourceStorageModeShared)) {
        return 0;
    }
    if (z->lock_folded_rev != e->lock.folded_rev) {
        memcpy([z->room[ROOM_LOCK_FOLDED] contents], e->lock.folded.p, lk->folded_total_floats * sizeof(float));
        z->lock_folded_rev = e->lock.folded_rev;
    }
    if (e->lock.fddt_T > 0 && e->lock.fddt.p) {
        memcpy([z->room[ROOM_LOCK_FDDT] contents], e->lock.fddt.p, (size_t) e->lock.fddt_T * 4u * sizeof(float));
    } else {
        memset([z->room[ROOM_LOCK_FDDT] contents], 0, 4u * sizeof(float));
    }
    return 1;
}

static void product_lock(OreEarMetal * z, const ore_tensor * w, int x, int rows, int y) {
    const uint32_t K = (uint32_t) w->dims[0], N = (uint32_t) w->dims[1];
    product_params p = { (uint32_t) rows, N, K, N, 0u };
    [z->enc setComputePipelineState:z->product[kind_of(w->type)][OUT_FLOAT][false]];
    [z->enc setBuffer:z->room[x] offset:z->room_off[x] atIndex:0];
    [z->enc setBuffer:z->room[x] offset:z->room_off[x] atIndex:6];
    [z->enc setBuffer:z->lock_weights offset:lock_at(z, w->data) atIndex:1];
    [z->enc setBuffer:z->room[y] offset:z->room_off[y] atIndex:2];
    [z->enc setBuffer:z->room[y] offset:z->room_off[y] atIndex:3];
    [z->enc setBuffer:z->own offset:0 atIndex:4];
    [z->enc setBytes:&p length:sizeof(p) atIndex:5];
    [z->enc dispatchThreadgroups:MTLSizeMake((N + 63) / 64, ((NSUInteger) rows + 31) / 32, 1)
           threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
}

// y = w x + b with what `out` does to it. b_own: the bias is the first thing in
// the model's own buffer instead of the file.
static void product(OreEarMetal * z, const ore_tensor * w, const float * b, int b_own, int x, bool float_in, int rows,
                    int y, uint32_t out) {
    const uint32_t K = (uint32_t) w->dims[0], N = (uint32_t) w->dims[1];
    product_params p = { (uint32_t) rows, N, K, N, (b || b_own) ? 1u : 0u };
    [z->enc setComputePipelineState:z->product[kind_of(w->type)][out][float_in]];
    [z->enc setBuffer:z->room[x] offset:z->room_off[x] atIndex:0];
    [z->enc setBuffer:z->room[x] offset:z->room_off[x] atIndex:6];
    [z->enc setBuffer:z->weights offset:at(z, w->data) atIndex:1];
    [z->enc setBuffer:z->room[y] offset:z->room_off[y] atIndex:2];
    [z->enc setBuffer:z->room[y] offset:z->room_off[y] atIndex:3];
    if (b) {
        [z->enc setBuffer:z->weights offset:at(z, b) atIndex:4];
    } else {
        [z->enc setBuffer:z->own offset:0 atIndex:4];
    }
    [z->enc setBytes:&p length:sizeof(p) atIndex:5];
    [z->enc dispatchThreadgroups:MTLSizeMake((N + 63) / 64, ((NSUInteger) rows + 31) / 32, 1)
           threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
}

static void product_lin(OreEarMetal * z, const ear_lin * l, int x, bool float_in, int rows, int y, uint32_t out) {
    product(z, &l->w, l->b, 0, x, float_in, rows, y, out);
}

// A step reads and writes up to three rooms and two arrays of the file.
static void step(OreEarMetal * z, int which, const step_params * p, int a, int b, int c, const float * w4,
                 const float * w5) {
    const int rooms[3] = { a, b, c };
    [z->enc setComputePipelineState:z->step[which]];
    [z->enc setBytes:p length:sizeof(*p) atIndex:3];
    for (int i = 0; i < 3; ++i) {
        if (rooms[i] >= 0) [z->enc setBuffer:z->room[rooms[i]] offset:z->room_off[rooms[i]] atIndex:(NSUInteger) i];
    }
    if (w4) [z->enc setBuffer:z->weights offset:at(z, w4) atIndex:4];
    if (w5) [z->enc setBuffer:z->weights offset:at(z, w5) atIndex:5];
}

static void over_rows(OreEarMetal * z, int rows) {
    [z->enc dispatchThreadgroups:MTLSizeMake((NSUInteger) rows, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
}

static void over_grid(OreEarMetal * z, size_t across, int rows) {
    [z->enc dispatchThreads:MTLSizeMake(across, (NSUInteger) rows, 1)
        threadsPerThreadgroup:MTLSizeMake(rows > 1 ? 32 : 64, rows > 1 ? 4 : 1, 1)];
}

static void put_lock_layer(OreEarMetal * z, const ore_ear * e, int layer_idx, int T) {
    const struct ore_ear_lock * lk = z->m->lock;
    const ear_lock_layer *      ll = &lk->layers[layer_idx];
    const uint32_t              d  = (uint32_t) ll->width;
    const uint32_t              R  = (uint32_t) lk->adapter_rank;
    const uint32_t              fT = (uint32_t) e->lock.fddt_T;
    const uint32_t              st = (uint32_t) ll->fddt_stride;
    const uint32_t              fl = 1u | (lk->fddt_is_f16 ? 2u : 0u);
    if (lk->frame_tensor_type == ORE_T_Q8_0 && lk->fddt_is_f16) {
        lock_params pd = { (uint32_t) T, R, d, fT, st, fl };
        [z->enc setComputePipelineState:z->step[STEP_LOCK_DOWN_Q80]];
        [z->enc setBuffer:z->room[ROOM_H] offset:z->room_off[ROOM_H] atIndex:0];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->adapter_down_w.data) atIndex:1];
        [z->enc setBuffer:z->room[ROOM_LOCK_ZH] offset:z->room_off[ROOM_LOCK_ZH] atIndex:2];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->adapter_down_b) atIndex:3];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_q_off[layer_idx] * sizeof(float) atIndex:4];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->adapter_fddt_w) atIndex:5];
        [z->enc setBuffer:z->room[ROOM_LOCK_FDDT] offset:z->room_off[ROOM_LOCK_FDDT] atIndex:6];
        [z->enc setBytes:&pd length:sizeof(pd) atIndex:7];
        [z->enc dispatchThreadgroups:MTLSizeMake((R + 63) / 64, ((NSUInteger) T + 31) / 32, 1)
               threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];

        lock_params pu = { (uint32_t) T, d, R, fT, st, fl };
        [z->enc setComputePipelineState:z->step[STEP_LOCK_UP_Q80]];
        [z->enc setBuffer:z->room[ROOM_LOCK_ZH] offset:z->room_off[ROOM_LOCK_ZH] atIndex:0];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->adapter_up_w.data) atIndex:1];
        [z->enc setBuffer:z->room[ROOM_X] offset:z->room_off[ROOM_X] atIndex:2];
        [z->enc setBuffer:z->room[ROOM_R] offset:z->room_off[ROOM_R] atIndex:3];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_g_off[layer_idx] * sizeof(float) atIndex:4];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_b_off[layer_idx] * sizeof(float) atIndex:5];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->spk_fddt_w) atIndex:6];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->spk_fddt_b) atIndex:7];
        [z->enc setBuffer:z->room[ROOM_LOCK_FDDT] offset:z->room_off[ROOM_LOCK_FDDT] atIndex:8];
        [z->enc setBytes:&pu length:sizeof(pu) atIndex:9];
        [z->enc dispatchThreadgroups:MTLSizeMake((d + 63) / 64, ((NSUInteger) T + 31) / 32, 1)
               threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
    } else {
        product_lock(z, &ll->adapter_down_w, ROOM_H, T, ROOM_LOCK_Z);
        lock_params pg = { (uint32_t) T, R, d, fT, st, fl };
        [z->enc setComputePipelineState:z->step[STEP_LOCK_ZGATE]];
        [z->enc setBuffer:z->room[ROOM_LOCK_Z] offset:z->room_off[ROOM_LOCK_Z] atIndex:0];
        [z->enc setBuffer:z->room[ROOM_LOCK_ZH] offset:z->room_off[ROOM_LOCK_ZH] atIndex:1];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->adapter_down_b) atIndex:2];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_q_off[layer_idx] * sizeof(float) atIndex:3];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->adapter_fddt_w) atIndex:4];
        [z->enc setBuffer:z->room[ROOM_LOCK_FDDT] offset:z->room_off[ROOM_LOCK_FDDT] atIndex:5];
        [z->enc setBytes:&pg length:sizeof(pg) atIndex:6];
        over_grid(z, R / 4u, T);

        product_lock(z, &ll->adapter_up_w, ROOM_LOCK_ZH, T, ROOM_S);
        lock_params pa = { (uint32_t) T, d, R, fT, st, fl };
        [z->enc setComputePipelineState:z->step[STEP_LOCK_APPLY]];
        [z->enc setBuffer:z->room[ROOM_X] offset:z->room_off[ROOM_X] atIndex:0];
        [z->enc setBuffer:z->room[ROOM_R] offset:z->room_off[ROOM_R] atIndex:1];
        [z->enc setBuffer:z->room[ROOM_S] offset:z->room_off[ROOM_S] atIndex:2];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_g_off[layer_idx] * sizeof(float) atIndex:3];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_b_off[layer_idx] * sizeof(float) atIndex:4];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->spk_fddt_w) atIndex:5];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->spk_fddt_b) atIndex:6];
        [z->enc setBuffer:z->room[ROOM_LOCK_FDDT] offset:z->room_off[ROOM_LOCK_FDDT] atIndex:7];
        [z->enc setBytes:&pa length:sizeof(pa) atIndex:8];
        over_grid(z, d / 4u, T);
    }
}

static void put_lock_late(OreEarMetal * z, const ore_ear * e, int T0) {
    const struct ore_ear_lock * lk = z->m->lock;
    const ear_lock_late *       lt = &lk->late;
    const uint32_t              W  = (uint32_t) lk->model_width;
    const uint32_t              H  = (uint32_t) lk->late_hidden;
    const uint32_t              fT = (uint32_t) e->lock.fddt_T;
    const uint32_t              st = (uint32_t) lk->late_fddt_stride;
    const uint32_t              fl = lk->fddt_is_f16 ? 2u : 0u;

    step_params pln = { (uint32_t) T0, W, 0, 0, 0.0f, 0.0f, 0, 0 };
    [z->enc setComputePipelineState:z->step[STEP_LOCK_LN]];
    [z->enc setBuffer:z->room[ROOM_FRAMES] offset:z->room_off[ROOM_FRAMES] atIndex:0];
    [z->enc setBuffer:z->room[ROOM_H] offset:z->room_off[ROOM_H] atIndex:1];
    [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->in_norm_w) atIndex:2];
    [z->enc setBytes:&pln length:sizeof(pln) atIndex:3];
    [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->in_norm_b) atIndex:4];
    over_rows(z, T0);

    product_lock(z, &lt->mlp_in_wy, ROOM_H, T0, ROOM_LOCK_Z);

    lock_params pla = { (uint32_t) T0, H, W, fT, st, fl };
    [z->enc setComputePipelineState:z->step[STEP_LOCK_LATE_ACT]];
    [z->enc setBuffer:z->room[ROOM_LOCK_Z] offset:z->room_off[ROOM_LOCK_Z] atIndex:0];
    [z->enc setBuffer:z->room[ROOM_LOCK_ZH] offset:z->room_off[ROOM_LOCK_ZH] atIndex:1];
    [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_late_mlp_off * sizeof(float) atIndex:2];
    [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->mlp_in_wf) atIndex:3];
    [z->enc setBuffer:z->room[ROOM_LOCK_FDDT] offset:z->room_off[ROOM_LOCK_FDDT] atIndex:4];
    [z->enc setBytes:&pla length:sizeof(pla) atIndex:5];
    over_grid(z, H / 4u, T0);

    if (lk->frame_tensor_type == ORE_T_Q8_0 && lk->fddt_is_f16) {
        lock_params pu = { (uint32_t) T0, W, H, fT, st, fl };
        [z->enc setComputePipelineState:z->step[STEP_LOCK_UP_Q80]];
        [z->enc setBuffer:z->room[ROOM_LOCK_ZH] offset:z->room_off[ROOM_LOCK_ZH] atIndex:0];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->mlp_out_w.data) atIndex:1];
        [z->enc setBuffer:z->room[ROOM_FRAMES] offset:z->room_off[ROOM_FRAMES] atIndex:2];
        [z->enc setBuffer:z->room[ROOM_FRAMES] offset:z->room_off[ROOM_FRAMES] atIndex:3];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_late_g_off * sizeof(float) atIndex:4];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_late_b_off * sizeof(float) atIndex:5];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->spk_fddt_w) atIndex:6];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->spk_fddt_b) atIndex:7];
        [z->enc setBuffer:z->room[ROOM_LOCK_FDDT] offset:z->room_off[ROOM_LOCK_FDDT] atIndex:8];
        [z->enc setBytes:&pu length:sizeof(pu) atIndex:9];
        [z->enc dispatchThreadgroups:MTLSizeMake((W + 63) / 64, ((NSUInteger) T0 + 31) / 32, 1)
               threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
    } else {
        product_lock(z, &lt->mlp_out_w, ROOM_LOCK_ZH, T0, ROOM_S);
        lock_params pa = { (uint32_t) T0, W, H, fT, st, fl };
        [z->enc setComputePipelineState:z->step[STEP_LOCK_APPLY]];
        [z->enc setBuffer:z->room[ROOM_FRAMES] offset:z->room_off[ROOM_FRAMES] atIndex:0];
        [z->enc setBuffer:z->room[ROOM_FRAMES] offset:z->room_off[ROOM_FRAMES] atIndex:1];
        [z->enc setBuffer:z->room[ROOM_S] offset:z->room_off[ROOM_S] atIndex:2];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_late_g_off * sizeof(float) atIndex:3];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_late_b_off * sizeof(float) atIndex:4];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->spk_fddt_w) atIndex:5];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->spk_fddt_b) atIndex:6];
        [z->enc setBuffer:z->room[ROOM_LOCK_FDDT] offset:z->room_off[ROOM_LOCK_FDDT] atIndex:7];
        [z->enc setBytes:&pa length:sizeof(pa) atIndex:8];
        over_grid(z, W / 4u, T0);
    }
}

static int ensure_addon_metal(OreEarMetal * z, int T0) {
    const ore_addon * ad = z->m->addon;
    if (!ad) return 0;
    if (!z->lora_down || !z->lora_up) {
        NSError * err = nil;
        if (!z->lora_down) {
            id<MTLFunction> f = [z->library newFunctionWithName:@"ore_lora_down_multi"];
            if (f) z->lora_down = [z->device newComputePipelineStateWithFunction:f error:&err];
        }
        if (!z->lora_up) {
            id<MTLFunction> f = [z->library newFunctionWithName:@"ore_lora_up_multi"];
            if (f) z->lora_up = [z->device newComputePipelineStateWithFunction:f error:&err];
        }
        if (!z->lora_down || !z->lora_up) return 0;
    }
    if (!z->addon_weights || z->addon_gen != z->m->addon_gen) {
        z->addon_weights = [z->device newBufferWithBytes:ad->base length:ad->size options:MTLResourceStorageModeShared];
        if (!z->addon_weights) return 0;
        for (int i = 0; i < z->m->n_layers; ++i) {
            if (ore_addon_enc(ad, i, ORE_ADDON_ENC_FF1_UP) &&
                !compile_product(z, &z->m->layers[i].ff1_up.w, OUT_HALF, true)) {
                return 0;
            }
            if (ore_addon_enc(ad, i, ORE_ADDON_ENC_FF2_UP) &&
                !compile_product(z, &z->m->layers[i].ff2_up.w, OUT_HALF, true)) {
                return 0;
            }
        }
        z->addon_gen = z->m->addon_gen;
    }
    const size_t z_bytes = (size_t) (T0 + 1) * (size_t) ad->max_rank * sizeof(float);
    return make_room(z, ROOM_ADDON_Z, z_bytes, MTLResourceStorageModePrivate);
}

static void put_lora_1(OreEarMetal * z, const ore_addon_entry * a, int x_room, int x_is_f32, int M, int y_room,
                       uint32_t epi) {
    if (!a) return;
    ore_lora_down_params dp;
    memset(&dp, 0, sizeof(dp));
    dp.M         = (uint32_t) M;
    dp.K         = a->in_dim;
    dp.n_targets = 1u;
    dp.x_is_f32  = (uint32_t) (x_is_f32 != 0);
    dp.rank[0]   = a->rank;
    dp.a_off[0]  = (uint64_t) (a->a_byte_off / 2u);
    dp.z_off[0]  = 0u;
    [z->enc setComputePipelineState:z->lora_down];
    [z->enc setBuffer:z->room[x_room] offset:z->room_off[x_room] atIndex:0];
    [z->enc setBuffer:z->room[x_room] offset:z->room_off[x_room] atIndex:1];
    [z->enc setBuffer:z->addon_weights offset:0 atIndex:2];
    [z->enc setBuffer:z->room[ROOM_ADDON_Z] offset:z->room_off[ROOM_ADDON_Z] atIndex:3];
    [z->enc setBytes:&dp length:sizeof(dp) atIndex:4];
    [z->enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) a->rank + 63u) / 64u, ((NSUInteger) M + 31u) / 32u, 1)
           threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];

    ore_lora_up_params up;
    memset(&up, 0, sizeof(up));
    up.M         = (uint32_t) M;
    up.n_targets = 1u;
    up.N[0]      = a->out_dim;
    up.rank[0]   = a->rank;
    up.epi[0]    = epi;
    up.scale[0]  = a->scale;
    up.b_off[0]  = (uint64_t) (a->b_byte_off / 2u);
    up.z_off[0]  = 0u;
    [z->enc setComputePipelineState:z->lora_up];
    [z->enc setBuffer:z->room[ROOM_ADDON_Z] offset:z->room_off[ROOM_ADDON_Z] atIndex:0];
    [z->enc setBuffer:z->addon_weights offset:0 atIndex:1];
    [z->enc setBuffer:z->room[y_room] offset:z->room_off[y_room] atIndex:2];
    [z->enc setBuffer:z->room[y_room] offset:z->room_off[y_room] atIndex:3];
    [z->enc setBuffer:z->room[y_room] offset:z->room_off[y_room] atIndex:4];
    [z->enc setBuffer:z->room[y_room] offset:z->room_off[y_room] atIndex:5];
    [z->enc setBuffer:z->room[y_room] offset:z->room_off[y_room] atIndex:6];
    [z->enc setBuffer:z->room[y_room] offset:z->room_off[y_room] atIndex:7];
    [z->enc setBytes:&up length:sizeof(up) atIndex:8];
    [z->enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) a->out_dim + 63u) / 64u, ((NSUInteger) M + 31u) / 32u, 1)
           threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
}

static void put_layer(OreEarMetal * z, const ear_layer * l, int number, int T, float scale, int fold_next_lock,
                      const ore_addon * ad) {
    const size_t quarter = (size_t) l->width / 4;
    const int    head    = z->m->head;
    step_params  p = { (uint32_t) T, (uint32_t) l->width, (uint32_t) l->heads, (uint32_t) l->taps, scale, 0.0f,
                       l->lang != NULL, (uint32_t) head };
    step_params  q = p;  // the attention's own width and scale
    q.d            = (uint32_t) l->att;
    q.b            = 1.0f / sqrtf((float) head);

    const ore_addon_entry * af1u = ore_addon_enc(ad, number, ORE_ADDON_ENC_FF1_UP);
    if (af1u) {
        product_lin(z, &l->ff1_up, ROOM_X, true, T, ROOM_H, OUT_HALF);
        put_lora_1(z, af1u, ROOM_X, 1, T, ROOM_H, ORE_LORA_EPI_ADD_EAR_ACT_HALF);
    } else {
        product_lin(z, &l->ff1_up, ROOM_X, true, T, ROOM_H, OUT_ACT_HALF);
    }
    product_lin(z, &l->ff1_down, ROOM_H, false, T, ROOM_X, OUT_ADD);
    put_lora_1(z, ore_addon_enc(ad, number, ORE_ADDON_ENC_FF1_DOWN), ROOM_H, 0, T, ROOM_X, ORE_LORA_EPI_ADD_F32);

    step(z, STEP_NORM, &p, ROOM_R, ROOM_H, -1, NULL, NULL);
    [z->enc setBuffer:z->weights offset:at(z, l->att_norm) atIndex:2];
    over_rows(z, T);
    product_lin(z, &l->query_key, ROOM_H, false, T, ROOM_S, OUT_HALF);
    put_lora_1(z, ore_addon_enc(ad, number, ORE_ADDON_ENC_ATT_QK), ROOM_H, 0, T, ROOM_S, ORE_LORA_EPI_ADD_HALF);
    product_lin(z, &l->value_gate, ROOM_X, true, T, ROOM_VG, OUT_HALF);
    put_lora_1(z, ore_addon_enc(ad, number, ORE_ADDON_ENC_ATT_VG), ROOM_X, 1, T, ROOM_VG, ORE_LORA_EPI_ADD_HALF);
    step(z, STEP_TURN, &q, ROOM_S, ROOM_TURN, -1, NULL, NULL);
    over_grid(z, (size_t) l->att / 2, T);
    step(z, STEP_GATE, &q, ROOM_VG, -1, -1, NULL, NULL);
    over_grid(z, (size_t) l->att / 4, T);
    step(z, STEP_ATTEND, &q, ROOM_S, ROOM_VG, ROOM_H, NULL, NULL);
    [z->enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) T + 3) / 4, (NSUInteger) l->heads, 1)
           threadsPerThreadgroup:MTLSizeMake(32, 4, 1)];
    product_lin(z, &l->att_out, ROOM_H, false, T, ROOM_X, OUT_ADD);
    put_lora_1(z, ore_addon_enc(ad, number, ORE_ADDON_ENC_ATT_OUT), ROOM_H, 0, T, ROOM_X, ORE_LORA_EPI_ADD_F32);

    product_lin(z, &l->conv_in, ROOM_X, true, T, ROOM_S, OUT_HALF);
    put_lora_1(z, ore_addon_enc(ad, number, ORE_ADDON_ENC_CONV_IN), ROOM_X, 1, T, ROOM_S, ORE_LORA_EPI_ADD_HALF);
    step(z, STEP_MEAN, &p, ROOM_S, ROOM_MEAN, -1, NULL, NULL);
    [z->enc setBuffer:z->weights offset:at(z, l->mean_w) atIndex:2];
    over_grid(z, quarter, 1);
    step(z, STEP_CONVOLVE, &p, ROOM_S, ROOM_MEAN, ROOM_H, l->dw, l->dw_b);
    over_grid(z, quarter, T);
    product_lin(z, &l->conv_out, ROOM_H, false, T, ROOM_X, OUT_ADD);
    put_lora_1(z, ore_addon_enc(ad, number, ORE_ADDON_ENC_CONV_OUT), ROOM_H, 0, T, ROOM_X, ORE_LORA_EPI_ADD_F32);

    const ore_addon_entry * af2u = ore_addon_enc(ad, number, ORE_ADDON_ENC_FF2_UP);
    if (af2u) {
        product_lin(z, &l->ff2_up, ROOM_X, true, T, ROOM_H, OUT_HALF);
        put_lora_1(z, af2u, ROOM_X, 1, T, ROOM_H, ORE_LORA_EPI_ADD_EAR_ACT_HALF);
    } else {
        product_lin(z, &l->ff2_up, ROOM_X, true, T, ROOM_H, OUT_ACT_HALF);
    }
    product_lin(z, &l->ff2_down, ROOM_H, false, T, ROOM_X, OUT_ADD);
    put_lora_1(z, ore_addon_enc(ad, number, ORE_ADDON_ENC_FF2_DOWN), ROOM_H, 0, T, ROOM_X, ORE_LORA_EPI_ADD_F32);
    if (fold_next_lock) {
        const ear_lock_layer * nl = &z->m->lock->layers[number + 1];
        step(z, STEP_END_LOCK, &p, ROOM_X, ROOM_R, ROOM_SUM, l->end_norm, NULL);
        [z->enc setBuffer:z->own offset:l->lang ? z->own_lang[number] : 0 atIndex:5];
        [z->enc setBuffer:z->room[ROOM_H] offset:z->room_off[ROOM_H] atIndex:6];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, nl->adapter_norm_w) atIndex:7];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, nl->adapter_norm_b) atIndex:8];
        over_rows(z, T);
    } else {
        step(z, STEP_END, &p, ROOM_X, ROOM_R, ROOM_SUM, l->end_norm, NULL);
        [z->enc setBuffer:z->own offset:l->lang ? z->own_lang[number] : 0 atIndex:5];
        over_rows(z, T);
    }
}

static int make_rooms(OreEarMetal * z, int T, ore_metal_scratch * scratch) {
    const ore_ear_model * m = z->m;
    int                   d = 0, att = 0, up = (int) m->lang_a.w.dims[1];
    for (int i = 0; i < m->n_layers; ++i) {
        const ear_layer * l = &m->layers[i];
        d   = ORE_MAX(d, l->width);
        att = ORE_MAX(att, l->att);
        up  = ORE_MAX(up, (int) ORE_MAX(l->ff1_up.w.dims[1], l->ff2_up.w.dims[1]));
    }
    const size_t P = (size_t) T + 1, F = sizeof(float), H = sizeof(uint16_t), D = (size_t) d, A = (size_t) att;
    if (!make_room(z, ROOM_FRAMES, P * (size_t) m->width * F, MTLResourceStorageModeShared) ||
        !make_room(z, ROOM_TURN, P * (size_t) m->head * F, MTLResourceStorageModeShared) ||
        !make_room(z, ROOM_PROJ, P * (size_t) m->hidden * F, MTLResourceStorageModeShared)) {
        return 0;
    }
    size_t off = 0;
    const size_t sz_x    = P * D * F;
    const size_t sz_h    = P * (size_t) ORE_MAX(up, ORE_MAX(d, att)) * H;
    const size_t sz_s    = P * 2 * ORE_MAX(D, A) * H;
    const size_t sz_vg   = P * 3 * A * H;
    const size_t sz_mean = D * F;
    z->room_off[ROOM_X]    = off; off = align256(off + sz_x);
    z->room_off[ROOM_R]    = off; off = align256(off + sz_x);
    z->room_off[ROOM_SUM]  = off; off = align256(off + sz_x);
    z->room_off[ROOM_H]    = off; off = align256(off + sz_h);
    z->room_off[ROOM_S]    = off; off = align256(off + sz_s);
    z->room_off[ROOM_VG]   = off; off = align256(off + sz_vg);
    z->room_off[ROOM_MEAN] = off; off = align256(off + sz_mean);
    if (!ore_metal_scratch_acquire(off, 0, scratch)) return 0;
    static const int priv[] = { ROOM_X, ROOM_R, ROOM_SUM, ROOM_H, ROOM_S, ROOM_VG, ROOM_MEAN };
    for (size_t i = 0; i < sizeof(priv) / sizeof(priv[0]); ++i) z->room[priv[i]] = scratch->buf0;
    return 1;
}

int ore_ear_metal_encode(ore_ear * e, const float * frames, int T0, const float ** proj) {
    @autoreleasepool {
        OreEarMetal *         z        = (__bridge OreEarMetal *) e->metal;
        const ore_ear_model * m        = z->m;
        const size_t          w        = (size_t) m->width;
        const int             use_lock  = m->lock != NULL && e->lock.has_owner;
        const ore_addon *     ad        = (e->addon_enabled && m->addon && m->addon->has_enc) ? m->addon : NULL;
        ore_metal_scratch     scratch   = { -1, nil, nil };
        if (use_lock && !ore_ear_lock_ensure_folded(e)) return 0;
        // The lock's rooms are its own; the shared ones are taken after them.
        if (use_lock && !ensure_lock_metal(z, e, T0)) return -1;
        if (ad && !ensure_addon_metal(z, T0)) return -1;
        if (!make_rooms(z, T0, &scratch)) return -1;
        int ret = 1;
        memcpy([z->room[ROOM_FRAMES] contents], frames, ((size_t) T0 + 1) * w * sizeof(float));
        if (z->turned < T0) {
            float * c = (float *) [z->room[ROOM_TURN] contents];
            for (int t = 0; t < T0; ++t) {
                for (int i = 0; i < m->head / 2; ++i, c += 2) {
                    const double a = t * exp(-log(10000.0) * i / (m->head / 2));
                    c[0]           = (float) cos(a);
                    c[1]           = (float) sin(a);
                }
            }
            z->turned = T0;
        }

        id<MTLCommandBuffer> sent[EAR_MAX_STACKS] = { nil };
        for (int s = 0; s < m->n_stacks; ++s) {
            const ear_stack * st = &m->stacks[s];
            const int         T  = (T0 + st->pair - 1) / st->pair;
            id<MTLCommandBuffer> cmd = [z->queue commandBuffer];
            sent[s]                  = cmd;
            z->enc                   = [cmd computeCommandEncoder];
            if (!z->enc) {
                for (int i = 0; i < s; ++i) [sent[i] waitUntilCompleted];
                ret = -1;
                goto done;
            }
            product(z, &st->in, NULL, 0, ROOM_FRAMES, true, T, ROOM_X, OUT_FLOAT);
            step_params p = { (uint32_t) T, (uint32_t) st->width, 0, 0, st->sum_scale[0], st->in_scale, 0, 0 };
            if (use_lock && st->n_layers > 0) {
                const ear_lock_layer * l0 = &m->lock->layers[st->first];
                step(z, STEP_BEGIN_LOCK, &p, ROOM_X, ROOM_H, ROOM_SUM, NULL, NULL);
                [z->enc setBuffer:z->lock_weights offset:lock_at(z, l0->adapter_norm_w) atIndex:4];
                [z->enc setBuffer:z->lock_weights offset:lock_at(z, l0->adapter_norm_b) atIndex:5];
                over_rows(z, T);
            } else {
                step(z, STEP_BEGIN, &p, ROOM_X, ROOM_R, ROOM_SUM, NULL, NULL);
                over_grid(z, (size_t) st->width / 4 * (size_t) T, 1);
            }
            for (int i = 0; i < st->n_layers; ++i) {
                const int lidx = st->first + i;
                if (use_lock) put_lock_layer(z, e, lidx, T);
                put_layer(z, &m->layers[lidx], lidx, T, st->sum_scale[i + 1], use_lock && i + 1 < st->n_layers, ad);
            }
            product(z, &st->back, NULL, 0, ROOM_SUM, true, T, ROOM_FRAMES, OUT_ADD);
            if (s == m->n_stacks - 1) {
                step_params q = { (uint32_t) T0, (uint32_t) w, 0, 0, m->out_scale, m->out_eps, 0, 0 };
                step(z, STEP_OUT_NORM, &q, ROOM_FRAMES, -1, -1, NULL, NULL);
                over_rows(z, T0);
                product(z, &m->lang_a.w, NULL, 1, ROOM_FRAMES, true, T0, ROOM_H, OUT_RELU_HALF);
                product_lin(z, &m->lang_b, ROOM_H, false, T0, ROOM_FRAMES, OUT_ADD);
                if (use_lock) put_lock_late(z, e, T0);
                product_lin(z, &m->enc, ROOM_FRAMES, true, T0, ROOM_PROJ, OUT_BIASED);
            }
            [z->enc endEncoding];
            z->enc = nil;
            [cmd commit];
            // Someone who may stop the reading is asked after every stack.
            if (e->abort_fn && s < m->n_stacks - 1) {
                [cmd waitUntilCompleted];
                if (cmd.status != MTLCommandBufferStatusCompleted) { ret = -1; goto done; }
                if (ore_ear_stopped(e)) { ret = 0; goto done; }
            }
        }
        // Also after one that failed: the others still read the file and write
        // into the rooms, and the caller goes on with both.
        int whole = 1;
        for (int s = 0; s < m->n_stacks; ++s) {
            [sent[s] waitUntilCompleted];
            whole &= sent[s].status == MTLCommandBufferStatusCompleted;
        }
        if (!whole) { ret = -1; goto done; }
        if (ore_ear_stopped(e)) { ret = 0; goto done; }
        *proj = (const float *) [z->room[ROOM_PROJ] contents];
    done: {
        static const int priv[] = { ROOM_X, ROOM_R, ROOM_SUM, ROOM_H, ROOM_S, ROOM_VG, ROOM_MEAN };
        for (size_t i = 0; i < sizeof(priv) / sizeof(priv[0]); ++i) z->room[priv[i]] = nil;
    }
        ore_metal_scratch_release(&scratch, 0);
        return ret;
    }
}

#endif  // ORE_EAR_METAL
