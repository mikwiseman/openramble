// ore_backend.c - Backend & decoder capability registry for OpenRamble.
//
// Probes CPU SIMD kernels (NEON, AVX-512, AVX2, SSE, generic), Apple Silicon
// Metal, optional ANE encoder pipeline hook, and compile-time Vulkan/CUDA
// capability stubs with zero network, dynamic-loading, or environment syscalls.
#include "ore_heads.h"

#include "ore_internal.h"

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <pthread.h>
#include <unistd.h>
#endif

// ---- ANE pipeline hook registry ---------------------------------------------

static ore_ane_hook   g_ane_hook = { NULL, NULL, NULL };
static ore_atomic_i32 g_ane_set  = 0;
#if defined(_WIN32)
static SRWLOCK g_ane_mu = SRWLOCK_INIT;
#else
static pthread_mutex_t g_ane_mu = PTHREAD_MUTEX_INITIALIZER;
#endif

ore_status ore_backend_register_ane_hook(const ore_ane_hook * hook) {
    if (hook != NULL && hook->encode_fn == NULL) return ORE_ERR_INVALID;
#if defined(_WIN32)
    AcquireSRWLockExclusive(&g_ane_mu);
#else
    pthread_mutex_lock(&g_ane_mu);
#endif
    if (hook) {
        g_ane_hook = *hook;
        ore_atomic_store_i32(&g_ane_set, 1);
    } else {
        memset(&g_ane_hook, 0, sizeof(g_ane_hook));
        ore_atomic_store_i32(&g_ane_set, 0);
    }
#if defined(_WIN32)
    ReleaseSRWLockExclusive(&g_ane_mu);
#else
    pthread_mutex_unlock(&g_ane_mu);
#endif
    return ORE_OK;
}

int ore_backend_has_ane_hook(void) { return ore_atomic_load_i32(&g_ane_set) != 0 ? 1 : 0; }

// ---- Vulkan / CUDA capability probe stubs (no dlopen / getenv) --------------

static int probe_vulkan_stub(void) {
#if defined(ORE_HAS_VULKAN) && ORE_HAS_VULKAN
    return 1;
#else
    return 0;
#endif
}

static int probe_cuda_stub(void) {
#if defined(ORE_HAS_CUDA) && ORE_HAS_CUDA
    return 1;
#else
    return 0;
#endif
}

static int host_cpu_cores(void) {
#if defined(_WIN32)
    SYSTEM_INFO si;
    GetSystemInfo(&si);
    return si.dwNumberOfProcessors > 0 ? (int) si.dwNumberOfProcessors : 1;
#else
    long n = sysconf(_SC_NPROCESSORS_ONLN);
    return n > 0 ? (int) n : 1;
#endif
}

// ---- Capability probe -------------------------------------------------------

void ore_backend_probe(ore_backend_caps * out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));

    uint32_t compiled  = ORE_BACKEND_CPU_GENERIC;
    uint32_t available = ORE_BACKEND_CPU_GENERIC;

#if ORE_ARM64
    compiled |= ORE_BACKEND_CPU_NEON;
    if (ore_kernels_named("neon") != NULL) {
        available |= ORE_BACKEND_CPU_NEON;
        out->has_neon = 1;
    }
#endif
#if ORE_X86
    compiled |= ORE_BACKEND_CPU_SSE | ORE_BACKEND_CPU_AVX2 | ORE_BACKEND_CPU_AVX512;
    if (ore_kernels_named("sse") != NULL) available |= ORE_BACKEND_CPU_SSE;
    if (ore_kernels_named("avx2") != NULL) {
        available |= ORE_BACKEND_CPU_AVX2;
        out->has_avx2 = 1;
    }
    if (ore_kernels_named("avx512") != NULL) {
        available |= ORE_BACKEND_CPU_AVX512;
        out->has_avx512 = 1;
    }
#endif
#if ORE_HAS_METAL
    compiled |= ORE_BACKEND_METAL;
    if (ore_metal_available()) {
        available |= ORE_BACKEND_METAL;
        out->has_metal = 1;
    }
#endif
#if defined(__APPLE__)
    compiled |= ORE_BACKEND_ANE;
#endif
    if (ore_backend_has_ane_hook()) {
        compiled |= ORE_BACKEND_ANE;
        available |= ORE_BACKEND_ANE;
        out->has_ane_hook = 1;
    }

#if defined(ORE_HAS_VULKAN) && ORE_HAS_VULKAN
    compiled |= ORE_BACKEND_VULKAN;
#endif
    if (probe_vulkan_stub()) {
        available |= ORE_BACKEND_VULKAN;
        out->has_vulkan = 1;
    }

#if defined(ORE_HAS_CUDA) && ORE_HAS_CUDA
    compiled |= ORE_BACKEND_CUDA;
#endif
    if (probe_cuda_stub()) {
        available |= ORE_BACKEND_CUDA;
        out->has_cuda = 1;
    }

    out->compiled_mask  = compiled;
    out->available_mask = available;
    out->cpu_kernels    = ore_processor_kernels();
    out->cpu_cores      = host_cpu_cores();

    // Highest-priority active backend selection.
    if (available & ORE_BACKEND_ANE) out->active_backend = ORE_BACKEND_ANE;
    else if (available & ORE_BACKEND_METAL) out->active_backend = ORE_BACKEND_METAL;
    else if (available & ORE_BACKEND_CUDA) out->active_backend = ORE_BACKEND_CUDA;
    else if (available & ORE_BACKEND_VULKAN) out->active_backend = ORE_BACKEND_VULKAN;
    else if (available & ORE_BACKEND_CPU_AVX512) out->active_backend = ORE_BACKEND_CPU_AVX512;
    else if (available & ORE_BACKEND_CPU_AVX2) out->active_backend = ORE_BACKEND_CPU_AVX2;
    else if (available & ORE_BACKEND_CPU_NEON) out->active_backend = ORE_BACKEND_CPU_NEON;
    else if (available & ORE_BACKEND_CPU_SSE) out->active_backend = ORE_BACKEND_CPU_SSE;
    else out->active_backend = ORE_BACKEND_CPU_GENERIC;

    out->supported_decoders = (1u << ORE_DECODER_TDT) | (1u << ORE_DECODER_RNNT);
}

const char * ore_backend_flag_name(uint32_t flag) {
    switch (flag) {
        case ORE_BACKEND_CPU_GENERIC: return "cpu-generic";
        case ORE_BACKEND_CPU_SSE:     return "cpu-sse";
        case ORE_BACKEND_CPU_AVX2:    return "cpu-avx2";
        case ORE_BACKEND_CPU_AVX512:  return "cpu-avx512";
        case ORE_BACKEND_CPU_NEON:    return "cpu-neon";
        case ORE_BACKEND_METAL:       return "metal";
        case ORE_BACKEND_ANE:         return "ane";
        case ORE_BACKEND_VULKAN:      return "vulkan";
        case ORE_BACKEND_CUDA:        return "cuda";
        default:                      return "unknown";
    }
}

// ---- Decoder architecture registry ------------------------------------------

ore_decoder_arch ore_model_decoder_arch(const ore_model * model) {
    if (!model) return ORE_DECODER_UNKNOWN;
    return (ore_decoder_arch) model->decoder_arch;
}

const char * ore_decoder_arch_name(ore_decoder_arch arch) {
    switch (arch) {
        case ORE_DECODER_TDT:  return "tdt";
        case ORE_DECODER_RNNT: return "rnnt";
        case ORE_DECODER_AED:  return "aed";
        default:               return "unknown";
    }
}

int ore_decoder_arch_supported(ore_decoder_arch arch) {
    return (arch == ORE_DECODER_TDT || arch == ORE_DECODER_RNNT) ? 1 : 0;
}
