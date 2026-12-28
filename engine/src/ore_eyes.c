// ore_eyes.c - Streaming visual mouth encoder ("Eyes") runtime & public C API.
//
// Zero architecture intrinsics and zero environment lookups: selects SME2 FP16,
// NEON FP16+FHM, NEON FP32, future x86 AVX, or portable blocked plain-C at
// runtime based on hardware capabilities. Pre-allocates streaming output
// buffers so ore_eyes_feed() performs zero heap allocations on takes up to
// 4,096 steps (~5.4 minutes) and joins its optional background thread cleanly
// in ore_eyes_close().
#include "ore_eyes_internal.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
typedef HANDLE             eyes_thread_t;
typedef CRITICAL_SECTION   eyes_mutex_t;
typedef CONDITION_VARIABLE eyes_cond_t;
#define eyes_mutex_init(m)    InitializeCriticalSection(m)
#define eyes_mutex_destroy(m) DeleteCriticalSection(m)
#define eyes_mutex_lock(m)    EnterCriticalSection(m)
#define eyes_mutex_unlock(m)  LeaveCriticalSection(m)
#define eyes_cond_init(c)     InitializeConditionVariable(c)
#define eyes_cond_destroy(c)  ((void) 0)
#define eyes_cond_wait(c, m)  SleepConditionVariableCS(c, m, INFINITE)
#define eyes_cond_wake(c)     WakeAllConditionVariable(c)
#elif !defined(__EMSCRIPTEN__)
#include <pthread.h>
#include <sys/mman.h>
#if defined(__APPLE__)
#include <pthread/qos.h>
#include <sys/sysctl.h>
#elif defined(__linux__) && ORE_ARM64
#include <sys/auxv.h>
#endif
typedef pthread_t       eyes_thread_t;
typedef pthread_mutex_t eyes_mutex_t;
typedef pthread_cond_t  eyes_cond_t;
#define eyes_mutex_init(m)    pthread_mutex_init(m, NULL)
#define eyes_mutex_destroy(m) pthread_mutex_destroy(m)
#define eyes_mutex_lock(m)    pthread_mutex_lock(m)
#define eyes_mutex_unlock(m)  pthread_mutex_unlock(m)
#define eyes_cond_init(c)     pthread_cond_init(c, NULL)
#define eyes_cond_destroy(c)  pthread_cond_destroy(c)
#define eyes_cond_wait(c, m)  pthread_cond_wait(c, m)
#define eyes_cond_wake(c)     pthread_cond_broadcast(c)
#endif

static void set_err_str(char * err, int cap, const char * msg) {
    if (!err || cap <= 0) return;
    snprintf(err, (size_t) cap, "%s", msg ? msg : "error");
}

// ---- Runtime hardware capability probing ------------------------------------

#if ORE_ARM64 && defined(__APPLE__)
static int query_sysctl_int(const char * name) {
    int    v  = 0;
    size_t sz = sizeof(v);
    return (sysctlbyname(name, &v, &sz, NULL, 0) == 0) ? v : 0;
}
#endif

static ore_eyes_caps_t probe_cpu_caps(void) {
    ore_eyes_caps_t c;
    memset(&c, 0, sizeof(c));
#if ORE_ARM64
#if defined(__APPLE__)
    const int fp16 = query_sysctl_int("hw.optional.arm.FEAT_FP16") || query_sysctl_int("hw.optional.neon_fp16");
    const int fhm  = query_sysctl_int("hw.optional.arm.FEAT_FHM")  || query_sysctl_int("hw.optional.armv8_2_fhm");
    const int dp   = query_sysctl_int("hw.optional.arm.FEAT_DotProd");
    const int i8mm = query_sysctl_int("hw.optional.arm.FEAT_I8MM");
    const int sme2 = query_sysctl_int("hw.optional.arm.FEAT_SME2");
    const int f16f = query_sysctl_int("hw.optional.arm.SME_F16F32");
    const int svl  = query_sysctl_int("hw.optional.arm.sme_max_svl_b");
#if ORE_EYES_HAS_FP16
    c.has_fp16_fhm = (fp16 && fhm) ? 1 : 0;
#endif
#if ORE_EYES_HAS_DOTPROD
    c.has_dotprod = dp ? 1 : 0;
#endif
#if ORE_EYES_HAS_I8MM
    c.has_i8mm = i8mm ? 1 : 0;
#endif
#if ORE_EYES_HAS_SME2
    c.has_sme2 = (sme2 && f16f && svl == 64 && c.has_fp16_fhm) ? 1 : 0;
#endif
#elif defined(__linux__)
    const unsigned long hw1 = getauxval(AT_HWCAP);
#ifdef AT_HWCAP2
    const unsigned long hw2 = getauxval(AT_HWCAP2);
#else
    const unsigned long hw2 = 0;
#endif
#if ORE_EYES_HAS_FP16
    c.has_fp16_fhm = ((hw1 & (1ul << 9)) && (hw1 & (1ul << 10)) && (hw1 & (1ul << 23))) ? 1 : 0;
#endif
#if ORE_EYES_HAS_DOTPROD
    c.has_dotprod = (hw1 & (1ul << 20)) ? 1 : 0;
#endif
#if ORE_EYES_HAS_I8MM
    c.has_i8mm = (hw2 & (1ul << 13)) ? 1 : 0;
#endif
#if ORE_EYES_HAS_SME2
    c.has_sme2 = ((hw2 & (1ul << 37)) && c.has_fp16_fhm) ? 1 : 0;
#endif
#endif
#endif
    return c;
}

// ---- Raw model initializer (when compact cache is disabled) -----------------

static int init_lin_raw(const ore_eyes_raw_t * r, const char * wn, const char * bn,
                        ore_eyes_lin_t * lin, ore_eyes_model_t * m) {
    const ore_eyes_raw_tensor_t * wt = ore_eyes_find_tensor(r, wn);
    const ore_eyes_raw_tensor_t * bt = ore_eyes_find_tensor(r, bn);
    if (!wt || !bt) return -1;
    lin->N    = wt->shape[0];
    lin->K    = wt->shape[1];
    lin->Np   = (lin->N + 15) & ~15;
    lin->Kp   = (lin->K + 1) & ~1;
    lin->bias = (float *) ore_eyes_alloc128((size_t) lin->Np * sizeof(float));
    if (!lin->bias) return -1;
    memset(lin->bias, 0, (size_t) lin->Np * sizeof(float));
    memcpy(lin->bias, bt->data, (size_t) lin->N * sizeof(float));

    const ore_eyes_backend_t be = m->backend;
    if (be == ORE_EYES_BE_GENERIC || be == ORE_EYES_BE_GENERIC_NAIVE || be == ORE_EYES_BE_NEON_F32) {
        const int np8 = (lin->N + 7) & ~7;
        lin->w_f32    = (float *) ore_eyes_alloc128((size_t) np8 * (size_t) lin->K * sizeof(float));
        if (!lin->w_f32) return -1;
        m->f32_ops->pack_w(wt->data, lin->w_f32, lin->N, lin->K);
#if ORE_EYES_HAS_SME2
    } else if (be == ORE_EYES_BE_SME2_F32) {
        lin->w_f32 = (float *) ore_eyes_alloc128((size_t) lin->Np * (size_t) lin->K * sizeof(float));
        if (!lin->w_f32) return -1;
        ore_eyes_sme2_pack_w_f32(wt->data, lin->w_f32, lin->N, lin->K, lin->Np);
#endif
#if ORE_EYES_HAS_FP16
    } else if (be == ORE_EYES_BE_NEON_F16 || be == ORE_EYES_BE_SME2_F16) {
        lin->w_f16 = (uint16_t *) ore_eyes_alloc128((size_t) lin->Np * (size_t) lin->Kp * sizeof(uint16_t));
        if (!lin->w_f16) return -1;
        ore_eyes_neon_pack_w_f16_sme(wt->data, lin->w_f16, lin->N, lin->K, lin->Np, lin->Kp);
#endif
#if ORE_EYES_HAS_DOTPROD || ORE_EYES_HAS_I8MM
    } else if (be == ORE_EYES_BE_NEON_I8) {
        lin->w_i8_sc  = (float *) ore_eyes_alloc128((size_t) lin->Np * sizeof(float));
        lin->w_i8_sum = (int32_t *) ore_eyes_alloc128((size_t) lin->Np * sizeof(int32_t));
        if (!lin->w_i8_sc || !lin->w_i8_sum) return -1;
#if ORE_EYES_HAS_I8MM
        if (m->caps.has_i8mm) {
            const int np2 = (lin->N + 1) & ~1, kp8 = (lin->K + 7) & ~7;
            lin->w_i8 = (int8_t *) ore_eyes_alloc128((size_t) np2 * (size_t) kp8);
            if (!lin->w_i8) return -1;
            ore_eyes_i8mm_pack_w(wt->data, lin->w_i8, lin->w_i8_sc, lin->w_i8_sum, lin->N, lin->K);
            return 0;
        }
#endif
        const int kp16 = (lin->K + 15) & ~15;
        lin->w_i8      = (int8_t *) ore_eyes_alloc128((size_t) lin->N * (size_t) kp16);
        if (!lin->w_i8) return -1;
        memset(lin->w_i8, 0, (size_t) lin->N * (size_t) kp16);
        for (int n = 0; n < lin->N; ++n) {
            const float * wnp = wt->data + (size_t) n * (size_t) lin->K;
            float         mx  = 0.0f;
            for (int k = 0; k < lin->K; ++k) {
                const float a = fabsf(wnp[k]);
                if (a > mx) mx = a;
            }
            lin->w_i8_sc[n] = mx > 0.0f ? mx / 127.0f : 1.0f;
            const float isc = mx > 0.0f ? 127.0f / mx : 0.0f;
            int32_t     s   = 0;
            for (int k = 0; k < lin->K; ++k) {
                long q = llround((double) (wnp[k] * isc));
                if (q < -127) q = -127;
                if (q > 127) q = 127;
                lin->w_i8[(size_t) n * (size_t) kp16 + (size_t) k] = (int8_t) q;
                s += (int32_t) q;
            }
            lin->w_i8_sum[n] = s;
        }
#endif
    } else {
        return -1;
    }
    return 0;
}

static int init_dw_raw(const ore_eyes_raw_t * r, const char * wn, const char * bn,
                       ore_eyes_dw_t * dw, int is_1d, ore_eyes_backend_t be) {
    const ore_eyes_raw_tensor_t * wt = ore_eyes_find_tensor(r, wn);
    const ore_eyes_raw_tensor_t * bt = ore_eyes_find_tensor(r, bn);
    if (!wt || !bt) return -1;
    dw->K            = wt->shape[0];
    dw->C            = is_1d ? wt->shape[1] : wt->shape[2];
    const size_t wne = is_1d ? (size_t) dw->K * (size_t) dw->C
                             : (size_t) dw->K * (size_t) dw->K * (size_t) dw->C;
    if (!is_1d && (be == ORE_EYES_BE_NEON_F16 || be == ORE_EYES_BE_SME2_F16)) {
        dw->w_f16 = (uint16_t *) ore_eyes_alloc128(wne * sizeof(uint16_t));
        dw->b_f16 = (uint16_t *) ore_eyes_alloc128((size_t) dw->C * sizeof(uint16_t));
        if (!dw->w_f16 || !dw->b_f16) return -1;
#if ORE_EYES_HAS_FP16
        ore_eyes_neon_f32_to_f16(wt->data, dw->w_f16, (int) wne);
        ore_eyes_neon_f32_to_f16(bt->data, dw->b_f16, dw->C);
#else
        for (size_t i = 0; i < wne; ++i) dw->w_f16[i] = ore_f32_to_f16(wt->data[i]);
        for (int i = 0; i < dw->C; ++i) dw->b_f16[i] = ore_f32_to_f16(bt->data[i]);
#endif
    } else {
        dw->w_f32 = (float *) ore_eyes_alloc128(wne * sizeof(float));
        dw->b_f32 = (float *) ore_eyes_alloc128((size_t) dw->C * sizeof(float));
        if (!dw->w_f32 || !dw->b_f32) return -1;
        memcpy(dw->w_f32, wt->data, wne * sizeof(float));
        memcpy(dw->b_f32, bt->data, (size_t) dw->C * sizeof(float));
    }
    return 0;
}

static void free_lin(ore_eyes_lin_t * l) {
    ore_eyes_free128(l->bias);
    ore_eyes_free128(l->w_f16);
    ore_eyes_free128(l->w_f32);
    ore_eyes_free128(l->w_i8);
    ore_eyes_free128(l->w_i8_sc);
    ore_eyes_free128(l->w_i8_sum);
}

static void free_dw(ore_eyes_dw_t * d) {
    ore_eyes_free128(d->w_f32);
    ore_eyes_free128(d->b_f32);
    ore_eyes_free128(d->w_f16);
    ore_eyes_free128(d->b_f16);
}

// ---- Streaming handle & zero-copy async worker ------------------------------

#define ORE_EYES_T_RING        32
#define ORE_EYES_RAW_Q_CAP     4
#define ORE_EYES_PREALLOC_STEP 4096  // ~5.4 min; lazy-zeroed via calloc -> 0 phys_footprint until written!

typedef struct {
    float * ring;
    int     produced;
    int     consumed;
} eyes_tstage_t;

typedef struct {
    ore_eyes_model_t m;
    float            px_lut_f32[256];

    // Rolling 8-frame normalized pixel window
    float *    v_ring_f32;
    uint16_t * v_ring_f16;
    uint64_t   hash_ring[8];
    uint8_t    seen_ring[8];
    int        frames_fed;
    int        spatial_done;
    uint64_t   prev_win_hash[5];
    uint8_t    prev_win_seen[5];
    int        has_prev_spatial;

    // Spatial & temporal scratch (all pre-allocated at open: zero alloc in feed!)
    float *    patch_f32, * x_pad_f32, * y_f32, * mid_f32, * dp_f32, * sme_scratch_f32, * t_scratch_f32;
    uint16_t * patch_f16, * x_pad_a, * x_pad_b, * y_f16, * mid_f16, * dp_f16;
    uint16_t * sme_scratch_f16;
    uint16_t * t_scratch_Ap, * t_scratch_midp, * t_scratch_Bp;
    uint8_t *  i8_scratch;
    size_t     i8_scratch_bytes;

    // Streaming temporal ring
    eyes_tstage_t * tstages;
    float *         ty_f32, * tmid_f32;
    uint16_t *      ty_f16, * tmid_f16;
    float *         half_pair_f32;
    uint16_t *      half_pair_f16;

    // Pre-allocated output accumulator (zero alloc in feed up to ORE_EYES_PREALLOC_STEP!)
    float *   out_e;
    int       out_steps, out_cap;
    int       half_done_frames;
    uint8_t * step_seen;
    int       step_seen_cap;
    int       step_seen_used;

    // Optional zero-cost-when-off capture of the 2*D input vectors to "half".
    int       capture_half_in;
    float *   out_half_in;
    int       out_half_in_cap;
    int       out_half_in_steps;

    // Optional zero-cost-when-off capture of per-picture D vectors before temporal blocks.
    int       capture_pictures;
    int       pictures_only;
    float *   out_pictures;
    uint8_t * out_pictures_seen;
    int       out_pictures_cap;
    int       out_pictures_frames;

    // SHA-256 of the opened `.eyes` file (for ORMOUTH1 binding verification).
    uint8_t   file_sha256[32];
    int       has_file_sha256;

    // Optional background worker state (only created when m.use_async != 0)
#if !defined(__EMSCRIPTEN__)
    eyes_thread_t worker;
    eyes_mutex_t  mu;
    eyes_cond_t   cv_work;
    eyes_cond_t   cv_space;
    eyes_cond_t   cv_idle;
#endif
    int       worker_started;
    uint8_t * raw_q_px;
    uint8_t   raw_q_seen[ORE_EYES_RAW_Q_CAP];
    int       raw_q_head;
    int       raw_q_tail;
    int       raw_q_count;
    int       worker_busy;
    int       finish_req;
    int       shutdown;
} ore_eyes_handle_t;

#if ORE_EYES_HAS_FP16
static uint64_t fast_frame_hash(const uint8_t * px) {
    static const int idx[8] = { 0, 137, 293, 451, 517, 643, 797, 967 };
    uint64_t         h      = 0xcbf29ce484222325ULL;
    for (int i = 0; i < 8; ++i) {
        uint64_t word = 0;
        memcpy(&word, px + (size_t) idx[i] * 8u, 8);
        h = (h ^ word) * 0x100000001b3ULL;
    }
    return h;
}
#endif

static void mark_frame_seen(ore_eyes_handle_t * h, int frame_idx, uint8_t s) {
    const int step = frame_idx >> 1;
    if (step >= h->step_seen_cap) {
        int nc = h->step_seen_cap ? h->step_seen_cap * 2 : ORE_EYES_PREALLOC_STEP;
        while (nc <= step) nc *= 2;
        uint8_t * np = (uint8_t *) realloc(h->step_seen, (size_t) nc);
        if (!np) return;
        memset(np + h->step_seen_cap, 0, (size_t) (nc - h->step_seen_cap));
        h->step_seen     = np;
        h->step_seen_cap = nc;
    }
    if (step + 1 > h->step_seen_used) h->step_seen_used = step + 1;
    if (s) h->step_seen[step] = 1;
}

static void ensure_out_cap(ore_eyes_handle_t * h, int need_steps) {
    if (need_steps <= h->out_cap) return;
    int nc = h->out_cap ? h->out_cap * 2 : ORE_EYES_PREALLOC_STEP;
    while (nc < need_steps) nc *= 2;
    float * np = (float *) realloc(h->out_e, (size_t) nc * (size_t) h->m.D * sizeof(float));
    if (!np) return;
    h->out_e   = np;
    h->out_cap = nc;
}

static void ensure_half_in_cap(ore_eyes_handle_t * h, int need_steps) {
    if (need_steps <= h->out_half_in_cap) return;
    int nc = h->out_half_in_cap ? h->out_half_in_cap * 2 : 512;
    while (nc < need_steps) nc *= 2;
    const size_t stride = 2u * (size_t) h->m.D;
    float *      np     = (float *) realloc(h->out_half_in, (size_t) nc * stride * sizeof(float));
    if (!np) return;
    h->out_half_in     = np;
    h->out_half_in_cap = nc;
}

static void ensure_pictures_cap(ore_eyes_handle_t * h, int need_frames) {
    if (need_frames <= h->out_pictures_cap) return;
    int nc = h->out_pictures_cap ? h->out_pictures_cap * 2 : 512;
    while (nc < need_frames) nc *= 2;
    float * np = (float *) realloc(h->out_pictures, (size_t) nc * (size_t) h->m.D * sizeof(float));
    if (!np) return;
    h->out_pictures = np;
    uint8_t * ns = (uint8_t *) realloc(h->out_pictures_seen, (size_t) nc);
    if (!ns) return;
    h->out_pictures_seen = ns;
    h->out_pictures_cap  = nc;
}

static void capture_picture_row(ore_eyes_handle_t * h, int sf, const float * f_slot, uint8_t seen) {
    if (!h->capture_pictures || sf < 0) return;
    ensure_pictures_cap(h, sf + 1);
    if (!h->out_pictures || !h->out_pictures_seen || sf >= h->out_pictures_cap) return;
    const int D = h->m.D;
    memcpy(h->out_pictures + (size_t) sf * (size_t) D, f_slot, (size_t) D * sizeof(float));
    h->out_pictures_seen[sf] = seen ? 1u : 0u;
    if (sf + 1 > h->out_pictures_frames) h->out_pictures_frames = sf + 1;
}

static void lin_run_f32_or_i8(ore_eyes_handle_t * h, const ore_eyes_lin_t * lin,
                              const float * A, float * Y, int M,
                              int relu_in, int relu_out, const float * res_add) {
    const ore_eyes_model_t * m = &h->m;
    if (lin->w_s8g32 && m->f32_ops) {
        m->f32_ops->gemm_s8g32(A, lin->w_s8g32, lin->bias, Y, M, lin->N, lin->K, lin->Np, lin->Kp,
                               relu_out, res_add, h->t_scratch_f32);
        return;
    }
#if ORE_EYES_HAS_SME2
    if (m->backend == ORE_EYES_BE_SME2_F32) {
        ore_eyes_sme2_gemm_f32(A, lin->w_f32, lin->bias, Y, M, lin->N, lin->K, lin->Np,
                               relu_out, res_add, h->sme_scratch_f32);
        return;
    }
#endif
    if (m->backend == ORE_EYES_BE_NEON_I8) {
#if ORE_EYES_HAS_I8MM
        if (m->caps.has_i8mm) {
            ore_eyes_i8mm_gemm_u8_s8(A, lin->w_i8, lin->w_i8_sc, lin->w_i8_sum, lin->bias, Y,
                                     M, lin->N, lin->K, relu_in, relu_out, res_add,
                                     h->i8_scratch, h->i8_scratch_bytes);
            return;
        }
#endif
#if ORE_EYES_HAS_DOTPROD
        if (m->caps.has_dotprod) {
            ore_eyes_neon_gemm_i8_u8(A, lin->w_i8, lin->w_i8_sc, lin->w_i8_sum, lin->bias, Y,
                                     M, lin->N, lin->K, relu_in, relu_out, res_add,
                                     h->i8_scratch, h->i8_scratch_bytes);
            return;
        }
#endif
    }
    (void) relu_in;
    m->f32_ops->gemm(A, lin->w_f32, lin->bias, Y, M, lin->N, lin->K, relu_out, res_add);
}

static void compute_spatial_f32_or_i8(ore_eyes_handle_t * h, int t, float * out_f) {
    const ore_eyes_model_t * m = &h->m;
    const int                D = m->D;
    if (!h->seen_ring[t & 7]) {
        memset(out_f, 0, (size_t) D * sizeof(float));
        return;
    }

    const float * fr_ptrs[5];
    for (int dt = -2; dt <= 2; ++dt) {
        const int tt = t + dt;
        fr_ptrs[dt + 2] = (tt < 0 || tt >= h->frames_fed || !h->seen_ring[tt & 7])
                              ? NULL
                              : (h->v_ring_f32 + (size_t) (tt & 7) * 88u * 88u);
    }
    for (int r = 0; r < 22; ++r) {
        for (int c = 0; c < 22; ++c) {
            float * dst = h->patch_f32 + ((size_t) r * 22u + (size_t) c) * 80u;
            for (int k = 0; k < 5; ++k) {
                const float * fr = fr_ptrs[k];
                if (!fr) {
                    memset(dst + k * 16, 0, 64);
                } else {
                    const float * src = fr + (r * 4) * 88 + c * 4;
                    memcpy(dst + k * 16 + 0,  src,          16);
                    memcpy(dst + k * 16 + 4,  src + 88,     16);
                    memcpy(dst + k * 16 + 8,  src + 88 * 2, 16);
                    memcpy(dst + k * 16 + 12, src + 88 * 3, 16);
                }
            }
        }
    }
    lin_run_f32_or_i8(h, &m->stem, h->patch_f32, h->y_f32, 484, 0, 0, NULL);

    int H = 22, W = 22;
    for (int g = 0; g < 3; ++g) {
        if (g > 0) {
            const int k   = (g == 1) ? 2 : 3;
            const int n   = (H - k) / 2 + 1;
            const int Cin = m->C[g - 1];
            for (int i = 0; i < n; ++i) {
                for (int j = 0; j < n; ++j) {
                    float * dst = h->dp_f32 + ((size_t) i * (size_t) n + (size_t) j) * (size_t) (k * k * Cin);
                    int     off = 0;
                    for (int ki = 0; ki < k; ++ki) {
                        for (int kj = 0; kj < k; ++kj) {
                            memcpy(dst + off,
                                   h->y_f32 + ((size_t) (i * 2 + ki) * (size_t) W + (size_t) (j * 2 + kj)) * (size_t) Cin,
                                   (size_t) Cin * sizeof(float));
                            off += Cin;
                        }
                    }
                }
            }
            lin_run_f32_or_i8(h, &m->down[g - 1], h->dp_f32, h->y_f32, n * n, 0, 0, NULL);
            H = W = n;
        }
        const int C = m->C[g], K = m->K[g], pad = K / 2, Hp = H + 2 * pad, Wp = W + 2 * pad;
        for (int bi = 0; bi < m->N[g]; ++bi) {
            const ore_eyes_block_t * blk = &m->sblk[g][bi];
            memset(h->x_pad_f32, 0, (size_t) Hp * (size_t) Wp * (size_t) C * sizeof(float));
            for (int r = 0; r < H; ++r) {
                memcpy(h->x_pad_f32 + ((size_t) (r + pad) * (size_t) Wp + (size_t) pad) * (size_t) C,
                       h->y_f32 + (size_t) r * (size_t) W * (size_t) C, (size_t) W * (size_t) C * sizeof(float));
            }
            m->f32_ops->dw2(h->x_pad_f32, blk->dw.w_f32, blk->dw.b_f32, h->dp_f32, H, W, C, K);
            lin_run_f32_or_i8(h, &blk->up, h->dp_f32, h->mid_f32, H * W, 0, 1, NULL);
            lin_run_f32_or_i8(h, &blk->dn, h->mid_f32, h->y_f32, H * W, 1, 0, h->y_f32);
        }
    }
    m->f32_ops->dw2_valid(h->y_f32, m->look.w_f32, m->look.b_f32, h->dp_f32, H, W, m->C[2], 5);
    lin_run_f32_or_i8(h, &m->proj, h->dp_f32, out_f, 1, 0, 1, NULL);
}

#if ORE_EYES_HAS_FP16
static void zero_pad_border_f16(uint16_t * buf, int H, int W, int C, int pad) {
    const int Wp = W + 2 * pad;
    memset(buf, 0, (size_t) pad * (size_t) Wp * (size_t) C * sizeof(uint16_t));
    memset(buf + (size_t) (pad + H) * (size_t) Wp * (size_t) C, 0,
           (size_t) pad * (size_t) Wp * (size_t) C * sizeof(uint16_t));
    for (int r = 0; r < H; ++r) {
        uint16_t * row = buf + (size_t) (r + pad) * (size_t) Wp * (size_t) C;
        memset(row, 0, (size_t) pad * (size_t) C * sizeof(uint16_t));
        memset(row + (size_t) (pad + W) * (size_t) C, 0, (size_t) pad * (size_t) C * sizeof(uint16_t));
    }
}

static void compute_spatial_f16(ore_eyes_handle_t * h, int t, float * out_f) {
    const ore_eyes_model_t * m = &h->m;
    const int                D = m->D;
    if (!h->seen_ring[t & 7]) {
        memset(out_f, 0, (size_t) D * sizeof(float));
        return;
    }

    uint64_t         wh[5];
    uint8_t          ws[5];
    const uint16_t * fr_ptrs[5];
    for (int dt = -2; dt <= 2; ++dt) {
        const int tt = t + dt;
        if (tt < 0 || tt >= h->frames_fed || !h->seen_ring[tt & 7]) {
            fr_ptrs[dt + 2] = NULL;
            wh[dt + 2]      = 0;
            ws[dt + 2]      = 0;
        } else {
            fr_ptrs[dt + 2] = h->v_ring_f16 + (size_t) (tt & 7) * 484u * 16u;
            wh[dt + 2]      = h->hash_ring[tt & 7];
            ws[dt + 2]      = 1;
        }
    }
    if (h->has_prev_spatial && t > 0 && h->seen_ring[(t - 1) & 7] &&
        memcmp(wh, h->prev_win_hash, sizeof(wh)) == 0 &&
        memcmp(ws, h->prev_win_seen, sizeof(ws)) == 0) {
        int exact = 1;
        for (int dt = -2; dt <= 2; ++dt) {
            const int t_cur = t + dt, t_prv = t - 1 + dt;
            const int sc = (t_cur >= 0 && t_cur < h->frames_fed && h->seen_ring[t_cur & 7]);
            const int sp = (t_prv >= 0 && t_prv < h->frames_fed && h->seen_ring[t_prv & 7]);
            if (sc != sp) { exact = 0; break; }
            if (sc && memcmp(h->v_ring_f16 + (size_t) (t_cur & 7) * 484u * 16u,
                             h->v_ring_f16 + (size_t) (t_prv & 7) * 484u * 16u,
                             484u * 16u * sizeof(uint16_t)) != 0) {
                exact = 0;
                break;
            }
        }
        if (exact) {
            const float * prev_f = h->tstages[0].ring + (size_t) ((t - 1) & (ORE_EYES_T_RING - 1)) * (size_t) D;
            memcpy(out_f, prev_f, (size_t) D * sizeof(float));
            return;
        }
    }
    memcpy(h->prev_win_hash, wh, sizeof(wh));
    memcpy(h->prev_win_seen, ws, sizeof(ws));
    h->has_prev_spatial = 1;

    for (int p = 0; p < 484; ++p) {
        uint16_t *   dst = h->patch_f16 + (size_t) p * 80u;
        const size_t off = (size_t) p * 16u;
        for (int k = 0; k < 5; ++k) {
            const uint16_t * fr = fr_ptrs[k];
            if (!fr) memset(dst + k * 16, 0, 32);
            else     memcpy(dst + k * 16, fr + off, 32);
        }
    }

#if ORE_EYES_HAS_SME2
    if (m->backend == ORE_EYES_BE_SME2_F16) {
        ore_eyes_sme2_gemm_f16(h->patch_f16, m->stem.w_f16, m->stem.bias, NULL, h->y_f16, m->C[0],
                               484, m->stem.N, m->stem.K, m->stem.Np, m->stem.Kp, 0, NULL, 0, NULL, h->sme_scratch_f16);
        int        H = 22, W = 22;
        uint16_t * cur = h->x_pad_a, * nxt = h->x_pad_b;
        for (int g = 0; g < 3; ++g) {
            const int C = m->C[g], K = m->K[g], pad = K / 2;
            int       Wp = W + 2 * pad;
            if (g == 0) {
                zero_pad_border_f16(cur, H, W, C, pad);
                zero_pad_border_f16(nxt, H, W, C, pad);
                for (int r = 0; r < H; ++r) {
                    memcpy(cur + ((size_t) (r + pad) * (size_t) Wp + (size_t) pad) * (size_t) C,
                           h->y_f16 + (size_t) r * (size_t) W * (size_t) C, (size_t) W * (size_t) C * 2u);
                }
            } else {
                const int k        = (g == 1) ? 2 : 3;
                const int n        = (H - k) / 2 + 1;
                const int Cin      = m->C[g - 1];
                const int prev_pad = m->K[g - 1] / 2;
                const int prev_Wp  = W + 2 * prev_pad;
                for (int i = 0; i < n; ++i) {
                    for (int j = 0; j < n; ++j) {
                        uint16_t * dst = h->dp_f16 + ((size_t) i * (size_t) n + (size_t) j) * (size_t) (k * k * Cin);
                        int        off = 0;
                        for (int ki = 0; ki < k; ++ki) {
                            for (int kj = 0; kj < k; ++kj) {
                                memcpy(dst + off,
                                       cur + ((size_t) (i * 2 + ki + prev_pad) * (size_t) prev_Wp +
                                              (size_t) (j * 2 + kj + prev_pad)) * (size_t) Cin,
                                       (size_t) Cin * 2u);
                                off += Cin;
                            }
                        }
                    }
                }
                const ore_eyes_lin_t * dn = &m->down[g - 1];
                ore_eyes_sme2_gemm_f16(h->dp_f16, dn->w_f16, dn->bias, NULL, h->y_f16, C,
                                       n * n, dn->N, dn->K, dn->Np, dn->Kp, 0, NULL, 0, NULL, h->sme_scratch_f16);
                H = W = n;
                Wp    = W + 2 * pad;
                zero_pad_border_f16(cur, H, W, C, pad);
                zero_pad_border_f16(nxt, H, W, C, pad);
                for (int r = 0; r < H; ++r) {
                    memcpy(cur + ((size_t) (r + pad) * (size_t) Wp + (size_t) pad) * (size_t) C,
                           h->y_f16 + (size_t) r * (size_t) W * (size_t) C, (size_t) W * (size_t) C * 2u);
                }
            }
            for (int bi = 0; bi < m->N[g]; ++bi) {
                const ore_eyes_block_t * blk = &m->sblk[g][bi];
                ore_eyes_neon_dw2_f16(cur, blk->dw.w_f16, blk->dw.b_f16, h->dp_f16, H, W, C, K);
                ore_eyes_sme2_fused_block_f16(h->dp_f16, blk->up.w_f16, blk->up.bias,
                                              blk->dn.w_f16, blk->dn.bias,
                                              cur, nxt, H, W, C, pad, h->sme_scratch_f16);
                uint16_t * tmp = cur; cur = nxt; nxt = tmp;
            }
        }
        const int C2 = m->C[2], pad2 = m->K[2] / 2, Wp2 = W + 2 * pad2;
        for (int r = 0; r < H; ++r) {
            memcpy(h->y_f16 + (size_t) r * (size_t) W * (size_t) C2,
                   cur + ((size_t) (r + pad2) * (size_t) Wp2 + (size_t) pad2) * (size_t) C2,
                   (size_t) W * (size_t) C2 * 2u);
        }
        ore_eyes_neon_dw2_valid_f16(h->y_f16, m->look.w_f16, m->look.b_f16, h->dp_f32, H, W, C2, 5);
        ore_eyes_neon_f32_to_f16(h->dp_f32, h->dp_f16, C2);
        ore_eyes_sme2_gemm_f16(h->dp_f16, m->proj.w_f16, m->proj.bias, out_f, NULL, D,
                               1, m->proj.N, m->proj.K, m->proj.Np, m->proj.Kp, 1, NULL, 0, NULL, h->sme_scratch_f16);
        return;
    }
#endif

    // M1-M3 / iPhone NEON FP16+FHM path
    ore_eyes_neon_gemm_f16(h->patch_f16, m->stem.w_f16, m->stem.bias, NULL, h->y_f16,
                           484, m->stem.N, m->stem.K, m->stem.Np, m->stem.Kp, 0, NULL, NULL);
    int H = 22, W = 22;
    for (int g = 0; g < 3; ++g) {
        if (g > 0) {
            const int k   = (g == 1) ? 2 : 3;
            const int n   = (H - k) / 2 + 1;
            const int Cin = m->C[g - 1];
            for (int i = 0; i < n; ++i) {
                for (int j = 0; j < n; ++j) {
                    uint16_t * dst = h->dp_f16 + ((size_t) i * (size_t) n + (size_t) j) * (size_t) (k * k * Cin);
                    int        off = 0;
                    for (int ki = 0; ki < k; ++ki) {
                        for (int kj = 0; kj < k; ++kj) {
                            memcpy(dst + off,
                                   h->y_f16 + ((size_t) (i * 2 + ki) * (size_t) W + (size_t) (j * 2 + kj)) * (size_t) Cin,
                                   (size_t) Cin * 2u);
                            off += Cin;
                        }
                    }
                }
            }
            const ore_eyes_lin_t * dn = &m->down[g - 1];
            ore_eyes_neon_gemm_f16(h->dp_f16, dn->w_f16, dn->bias, NULL, h->y_f16,
                                   n * n, dn->N, dn->K, dn->Np, dn->Kp, 0, NULL, NULL);
            H = W = n;
        }
        const int C = m->C[g], K = m->K[g], pad = K / 2, Wp = W + 2 * pad;
        for (int bi = 0; bi < m->N[g]; ++bi) {
            const ore_eyes_block_t * blk = &m->sblk[g][bi];
            zero_pad_border_f16(h->x_pad_a, H, W, C, pad);
            for (int r = 0; r < H; ++r) {
                memcpy(h->x_pad_a + ((size_t) (r + pad) * (size_t) Wp + (size_t) pad) * (size_t) C,
                       h->y_f16 + (size_t) r * (size_t) W * (size_t) C, (size_t) W * (size_t) C * 2u);
            }
            ore_eyes_neon_dw2_f16(h->x_pad_a, blk->dw.w_f16, blk->dw.b_f16, h->dp_f16, H, W, C, K);
            ore_eyes_neon_gemm_f16(h->dp_f16, blk->up.w_f16, blk->up.bias, NULL, h->mid_f16,
                                   H * W, blk->up.N, blk->up.K, blk->up.Np, blk->up.Kp, 1, NULL, NULL);
            ore_eyes_neon_gemm_f16(h->mid_f16, blk->dn.w_f16, blk->dn.bias, NULL, h->y_f16,
                                   H * W, blk->dn.N, blk->dn.K, blk->dn.Np, blk->dn.Kp, 0, h->y_f16, NULL);
        }
    }
    ore_eyes_neon_dw2_valid_f16(h->y_f16, m->look.w_f16, m->look.b_f16, h->dp_f32, H, W, m->C[2], 5);
    ore_eyes_neon_f32_to_f16(h->dp_f32, h->dp_f16, m->C[2]);
    ore_eyes_neon_gemm_f16(h->dp_f16, m->proj.w_f16, m->proj.bias, out_f, NULL,
                           1, m->proj.N, m->proj.K, m->proj.Np, m->proj.Kp, 1, NULL, NULL);
}
#endif  // ORE_EYES_HAS_FP16

static void flush_temporal(ore_eyes_handle_t * h, int is_end, int drain_all) {
    if (h->pictures_only) return;
    const ore_eyes_model_t * m      = &h->m;
    const int                D      = m->D;
    const int                TB     = m->TB;
    const int                is_f16 = (m->backend == ORE_EYES_BE_NEON_F16 || m->backend == ORE_EYES_BE_SME2_F16);
    int                      progressed = 1;

    while (progressed) {
        progressed = 0;
        for (int bi = 0; bi < TB; ++bi) {
            eyes_tstage_t * in_st   = &h->tstages[bi];
            eyes_tstage_t * out_st  = &h->tstages[bi + 1];
            const int       in_done = is_end && (in_st->produced == h->frames_fed);
            const int       ready   = in_done ? in_st->produced : (in_st->produced - 4);
            const int       todo    = ready - in_st->consumed;
            if (todo <= 0) continue;
            const int out_pending = out_st->produced - ((bi + 1 < TB) ? out_st->consumed : h->half_done_frames);
            const int free_slots  = (ORE_EYES_T_RING - 8) - out_pending;
            if (free_slots <= 0) continue;
            if (!is_end && !drain_all && todo < 8 && (in_st->produced - in_st->consumed) < (ORE_EYES_T_RING - 10)) continue;

            const int                cnt = todo < free_slots ? todo : free_slots;
            const ore_eyes_block_t * blk = &m->tblk[bi];
            const int                t0  = in_st->consumed;

            m->f32_ops->dw1_temporal(in_st->ring, t0, cnt, in_st->produced, ORE_EYES_T_RING - 1,
                                     blk->dw.w_f32, blk->dw.b_f32, h->ty_f32, D);

            if (is_f16) {
#if ORE_EYES_HAS_FP16
#if ORE_EYES_HAS_SME2
                if (m->backend == ORE_EYES_BE_SME2_F16 && blk->up.w_s8g32) {
                    ore_eyes_sme2_fused_tblock_s8g32(h->ty_f32, blk->up.w_s8g32, blk->up.bias,
                                                     blk->dn.w_s8g32, blk->dn.bias, h->ty_f32,
                                                     cnt, D, blk->dn.Np, blk->up.Np, blk->up.Kp, blk->dn.Kp,
                                                     h->t_scratch_Ap, h->t_scratch_midp, h->t_scratch_Bp);
                } else if (m->backend == ORE_EYES_BE_SME2_F16) {
                    ore_eyes_neon_f32_to_f16(h->ty_f32, h->ty_f16, cnt * D);
                    ore_eyes_sme2_gemm_f16(h->ty_f16, blk->up.w_f16, blk->up.bias, NULL, h->tmid_f16, blk->up.N,
                                           cnt, blk->up.N, blk->up.K, blk->up.Np, blk->up.Kp, 1, NULL, 0, NULL, h->sme_scratch_f16);
                    ore_eyes_sme2_gemm_f16(h->tmid_f16, blk->dn.w_f16, blk->dn.bias, h->ty_f32, NULL, blk->dn.N,
                                           cnt, blk->dn.N, blk->dn.K, blk->dn.Np, blk->dn.Kp, 0, NULL, 0, NULL, h->sme_scratch_f16);
                } else
#endif
                if (blk->up.w_s8g32) {
                    ore_eyes_neon_f32_to_f16(h->ty_f32, h->ty_f16, cnt * D);
                    ore_eyes_neon_gemm_f16_s8g32(h->ty_f16, blk->up.w_s8g32, blk->up.bias, NULL, h->tmid_f16,
                                                 cnt, blk->up.N, blk->up.K, blk->up.Np, blk->up.Kp, 1, NULL, h->t_scratch_Bp);
                    ore_eyes_neon_gemm_f16_s8g32(h->tmid_f16, blk->dn.w_s8g32, blk->dn.bias, h->ty_f32, NULL,
                                                 cnt, blk->dn.N, blk->dn.K, blk->dn.Np, blk->dn.Kp, 0, NULL, h->t_scratch_Bp);
                } else {
                    ore_eyes_neon_f32_to_f16(h->ty_f32, h->ty_f16, cnt * D);
                    ore_eyes_neon_gemm_f16(h->ty_f16, blk->up.w_f16, blk->up.bias, NULL, h->tmid_f16,
                                           cnt, blk->up.N, blk->up.K, blk->up.Np, blk->up.Kp, 1, NULL, NULL);
                    ore_eyes_neon_gemm_f16(h->tmid_f16, blk->dn.w_f16, blk->dn.bias, h->ty_f32, NULL,
                                           cnt, blk->dn.N, blk->dn.K, blk->dn.Np, blk->dn.Kp, 0, NULL, NULL);
                }
#endif
            } else {
                lin_run_f32_or_i8(h, &blk->up, h->ty_f32, h->tmid_f32, cnt, 0, 1, NULL);
                lin_run_f32_or_i8(h, &blk->dn, h->tmid_f32, h->ty_f32, cnt, 1, 0, NULL);
            }

            for (int j = 0; j < cnt; ++j) {
                const int     t  = t0 + j;
                const float * xi = in_st->ring + (size_t) (t & (ORE_EYES_T_RING - 1)) * (size_t) D;
                const float * yi = h->ty_f32 + (size_t) j * (size_t) D;
                float *       xo = out_st->ring + (size_t) (t & (ORE_EYES_T_RING - 1)) * (size_t) D;
#if ORE_ARM64
                ore_eyes_neon_add_f32(xi, yi, xo, D);
#else
                for (int d = 0; d < D; ++d) xo[d] = xi[d] + yi[d];
#endif
            }
            in_st->consumed += cnt;
            out_st->produced += cnt;
            progressed = 1;
        }

        eyes_tstage_t * last        = &h->tstages[TB];
        const int       pairs_ready = (last->produced - h->half_done_frames) / 2;
        if (pairs_ready > 0) {
            const int i0 = h->half_done_frames / 2;
            ensure_out_cap(h, i0 + pairs_ready);
            for (int p = 0; p < pairs_ready; ++p) {
                const int i = i0 + p;
                memcpy(h->half_pair_f32 + (size_t) p * 2u * (size_t) D,
                       last->ring + (size_t) ((2 * i) & (ORE_EYES_T_RING - 1)) * (size_t) D, (size_t) D * 4u);
                memcpy(h->half_pair_f32 + (size_t) p * 2u * (size_t) D + D,
                       last->ring + (size_t) ((2 * i + 1) & (ORE_EYES_T_RING - 1)) * (size_t) D, (size_t) D * 4u);
            }
            if (h->capture_half_in) {
                ensure_half_in_cap(h, i0 + pairs_ready);
                if (h->out_half_in && i0 + pairs_ready <= h->out_half_in_cap) {
                    memcpy(h->out_half_in + (size_t) i0 * 2u * (size_t) D,
                           h->half_pair_f32,
                           (size_t) pairs_ready * 2u * (size_t) D * sizeof(float));
                    h->out_half_in_steps = i0 + pairs_ready;
                }
            }
            float * eo = h->out_e + (size_t) i0 * (size_t) D;
            if (is_f16) {
#if ORE_EYES_HAS_FP16
                ore_eyes_neon_f32_to_f16(h->half_pair_f32, h->half_pair_f16, pairs_ready * 2 * D);
#if ORE_EYES_HAS_SME2
                if (m->backend == ORE_EYES_BE_SME2_F16) {
                    ore_eyes_sme2_gemm_f16(h->half_pair_f16, m->half.w_f16, m->half.bias, eo, NULL, D,
                                           pairs_ready, m->half.N, m->half.K, m->half.Np, m->half.Kp,
                                           0, NULL, 0, NULL, h->sme_scratch_f16);
                } else
#endif
                {
                    ore_eyes_neon_gemm_f16(h->half_pair_f16, m->half.w_f16, m->half.bias, eo, NULL,
                                           pairs_ready, m->half.N, m->half.K, m->half.Np, m->half.Kp,
                                           0, NULL, NULL);
                }
#endif
            } else {
                lin_run_f32_or_i8(h, &m->half, h->half_pair_f32, eo, pairs_ready, 0, 0, NULL);
            }
            h->half_done_frames += pairs_ready * 2;
            h->out_steps = i0 + pairs_ready;
            progressed   = 1;
        }
        if (is_end && last->produced == h->frames_fed && h->half_done_frames < last->produced) {
            const int i = h->half_done_frames / 2;
            ensure_out_cap(h, i + 1);
            memcpy(h->half_pair_f32, last->ring + (size_t) ((2 * i) & (ORE_EYES_T_RING - 1)) * (size_t) D,
                   (size_t) D * 4u);
            memset(h->half_pair_f32 + D, 0, (size_t) D * 4u);
            if (h->capture_half_in) {
                ensure_half_in_cap(h, i + 1);
                if (h->out_half_in && i + 1 <= h->out_half_in_cap) {
                    memcpy(h->out_half_in + (size_t) i * 2u * (size_t) D,
                           h->half_pair_f32,
                           2u * (size_t) D * sizeof(float));
                    h->out_half_in_steps = i + 1;
                }
            }
            float * eo = h->out_e + (size_t) i * (size_t) D;
            if (is_f16) {
#if ORE_EYES_HAS_FP16
                ore_eyes_neon_f32_to_f16(h->half_pair_f32, h->half_pair_f16, 2 * D);
#if ORE_EYES_HAS_SME2
                if (m->backend == ORE_EYES_BE_SME2_F16) {
                    ore_eyes_sme2_gemm_f16(h->half_pair_f16, m->half.w_f16, m->half.bias, eo, NULL, D,
                                           1, m->half.N, m->half.K, m->half.Np, m->half.Kp,
                                           0, NULL, 0, NULL, h->sme_scratch_f16);
                } else
#endif
                {
                    ore_eyes_neon_gemm_f16(h->half_pair_f16, m->half.w_f16, m->half.bias, eo, NULL,
                                           1, m->half.N, m->half.K, m->half.Np, m->half.Kp,
                                           0, NULL, NULL);
                }
#endif
            } else {
                lin_run_f32_or_i8(h, &m->half, h->half_pair_f32, eo, 1, 0, 0, NULL);
            }
            h->half_done_frames += 1;
            h->out_steps = i + 1;
            progressed   = 1;
        }
    }
}

static void process_one_frame(ore_eyes_handle_t * h, const uint8_t * px, uint8_t seen_flag) {
    const int     D      = h->m.D;
    const int     is_f16 = (h->m.backend == ORE_EYES_BE_NEON_F16 || h->m.backend == ORE_EYES_BE_SME2_F16);
    const int     t      = h->frames_fed;
    const uint8_t s      = seen_flag ? 1u : 0u;
    h->seen_ring[t & 7]  = s;
    mark_frame_seen(h, t, s);

    if (is_f16) {
#if ORE_EYES_HAS_FP16
        uint16_t * dst = h->v_ring_f16 + (size_t) (t & 7) * 484u * 16u;
        if (s) {
            h->hash_ring[t & 7] = fast_frame_hash(px);
            ore_eyes_neon_px_to_patches_f16(px, dst);
        } else {
            h->hash_ring[t & 7] = 0;
            memset(dst, 0, 484u * 16u * sizeof(uint16_t));
        }
#endif
    } else {
        float * dst = h->v_ring_f32 + (size_t) (t & 7) * 88u * 88u;
        if (s) {
            for (int p = 0; p < 88 * 88; ++p) dst[p] = h->px_lut_f32[px[p]];
        } else {
            memset(dst, 0, 88u * 88u * sizeof(float));
        }
    }
    h->frames_fed++;

    while (h->spatial_done + 2 < h->frames_fed) {
        const int sf     = h->spatial_done;
        float *   f_slot = h->tstages[0].ring + (size_t) (sf & (ORE_EYES_T_RING - 1)) * (size_t) D;
        if (is_f16) {
#if ORE_EYES_HAS_FP16
            compute_spatial_f16(h, sf, f_slot);
#endif
        } else {
            compute_spatial_f32_or_i8(h, sf, f_slot);
        }
        capture_picture_row(h, sf, f_slot, h->seen_ring[sf & 7]);
        h->spatial_done++;
        h->tstages[0].produced++;
        flush_temporal(h, 0, 0);
    }
}

// ---- Zero-copy background worker --------------------------------------------

#if !defined(__EMSCRIPTEN__)
#if defined(_WIN32)
static DWORD WINAPI worker_main(LPVOID arg) {
#else
static void * worker_main(void * arg) {
#endif
    ore_eyes_handle_t * h = (ore_eyes_handle_t *) arg;
#if defined(__APPLE__)
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
#endif
    for (;;) {
        eyes_mutex_lock(&h->mu);
        while (!h->shutdown && (h->raw_q_count == 0 || h->finish_req)) {
            h->worker_busy = 0;
            eyes_cond_wake(&h->cv_idle);
            eyes_cond_wait(&h->cv_work, &h->mu);
        }
        if (h->shutdown) {
            h->worker_busy = 0;
            eyes_cond_wake(&h->cv_idle);
            eyes_mutex_unlock(&h->mu);
            break;
        }
        // Zero-copy slot peek: leave slot occupied while processing so producer
        // cannot overwrite it, avoiding a 7,744 B copy on every frame.
        const int       idx = h->raw_q_head;
        const uint8_t * px  = h->raw_q_px + (size_t) idx * 88u * 88u;
        const uint8_t   s   = h->raw_q_seen[idx];
        h->worker_busy      = 1;
        eyes_mutex_unlock(&h->mu);

        process_one_frame(h, px, s);

        eyes_mutex_lock(&h->mu);
        h->raw_q_head = (idx + 1) & (ORE_EYES_RAW_Q_CAP - 1);
        h->raw_q_count--;
        const int drain_now = (h->raw_q_count == 0 && !h->finish_req && !h->shutdown);
        eyes_cond_wake(&h->cv_space);
        eyes_mutex_unlock(&h->mu);

        if (drain_now) {
            // Queue is idle between live camera frames: drain every causally-ready
            // temporal stage now instead of buffering up to 42 frames until key-up.
            flush_temporal(h, 0, 1);
        }
    }
#if defined(_WIN32)
    return 0;
#else
    return NULL;
#endif
}
#endif

// ---- Public & internal C API ------------------------------------------------

const char * ore_eyes_backend_name(void * vp) {
    if (!vp) return "none";
    const ore_eyes_handle_t * h = (const ore_eyes_handle_t *) vp;
    switch (h->m.backend) {
        case ORE_EYES_BE_SME2_F16:      return "sme2_f16";
        case ORE_EYES_BE_SME2_F32:      return "sme2_f32";
        case ORE_EYES_BE_NEON_F16:      return "neon_f16";
        case ORE_EYES_BE_NEON_F32:      return "neon_f32";
        case ORE_EYES_BE_NEON_I8:       return "neon_i8";
        case ORE_EYES_BE_GENERIC_NAIVE: return "generic_naive";
        case ORE_EYES_BE_GENERIC:       return h->m.f32_ops ? h->m.f32_ops->name : "generic";
    }
    return "unknown";
}

void * ore_eyes_open_opts(const char * path, const char * backend, int use_compact, int use_async,
                          char * err, int err_cap) {
    if (!path) { set_err_str(err, err_cap, "null path"); return NULL; }
    ore_eyes_handle_t * h = (ore_eyes_handle_t *) calloc(1, sizeof(ore_eyes_handle_t));
    if (!h) { set_err_str(err, err_cap, "oom"); return NULL; }
    ore_eyes_model_t * m = &h->m;

    m->caps = probe_cpu_caps();

    // Default best backend for this processor
#if ORE_ARM64
    m->f32_ops = &ore_eyes_ops_neon_f32;
#if ORE_EYES_HAS_SME2
    if (m->caps.has_sme2) m->backend = ORE_EYES_BE_SME2_F16;
    else
#endif
#if ORE_EYES_HAS_FP16
    if (m->caps.has_fp16_fhm) m->backend = ORE_EYES_BE_NEON_F16;
    else
#endif
    m->backend = ORE_EYES_BE_NEON_F32;
#else
    {
        const ore_eyes_f32_ops * xops = ore_eyes_x86_ops_pick();
        m->f32_ops = xops ? xops : &ore_eyes_ops_generic;
        m->backend = ORE_EYES_BE_GENERIC;
    }
#endif

    m->use_compact = 1;
#if defined(__EMSCRIPTEN__)
    m->use_async = 0;
#else
    m->use_async = 1;
#endif

    // Optional explicit backend override (for tests & benchmarks)
    if (backend && strcmp(backend, "auto") != 0) {
        if (strcmp(backend, "generic") == 0) {
            m->backend = ORE_EYES_BE_GENERIC;
            m->f32_ops = &ore_eyes_ops_generic;
        } else if (strcmp(backend, "generic_naive") == 0) {
            m->backend     = ORE_EYES_BE_GENERIC_NAIVE;
            m->f32_ops     = &ore_eyes_ops_generic_naive;
            m->use_compact = 0;
        } else if (ore_eyes_x86_ops_named(backend) != NULL) {
            m->backend = ORE_EYES_BE_GENERIC;
            m->f32_ops = ore_eyes_x86_ops_named(backend);
        }
#if ORE_ARM64
        else if (strcmp(backend, "neon_f32") == 0) {
            m->backend = ORE_EYES_BE_NEON_F32;
            m->f32_ops = &ore_eyes_ops_neon_f32;
        }
#if ORE_EYES_HAS_FP16
        else if (strcmp(backend, "neon_f16") == 0 && m->caps.has_fp16_fhm) {
            m->backend = ORE_EYES_BE_NEON_F16;
        }
#endif
#if ORE_EYES_HAS_DOTPROD || ORE_EYES_HAS_I8MM
        else if (strcmp(backend, "neon_i8") == 0 && (m->caps.has_dotprod || m->caps.has_i8mm)) {
            m->backend     = ORE_EYES_BE_NEON_I8;
            m->use_compact = 0;
        }
#endif
#if ORE_EYES_HAS_SME2
        else if (strcmp(backend, "sme2_f16") == 0 && m->caps.has_sme2) {
            m->backend = ORE_EYES_BE_SME2_F16;
        } else if (strcmp(backend, "sme2_f32") == 0 && m->caps.has_sme2) {
            m->backend     = ORE_EYES_BE_SME2_F32;
            m->use_compact = 0;
        }
#endif
#endif
        else {
            set_err_str(err, err_cap, "requested eyes backend unavailable on this processor");
            free(h);
            return NULL;
        }
    }

    if (use_compact >= 0) m->use_compact = use_compact ? 1 : 0;
    if (use_async >= 0) {
#if defined(__EMSCRIPTEN__)
        m->use_async = 0;
#else
        m->use_async = use_async ? 1 : 0;
#endif
    }

    const int is_f16 = (m->backend == ORE_EYES_BE_NEON_F16 || m->backend == ORE_EYES_BE_SME2_F16);
    const int can_compact = (m->backend == ORE_EYES_BE_SME2_F16 || m->backend == ORE_EYES_BE_NEON_F16 ||
                             m->backend == ORE_EYES_BE_NEON_F32 || m->backend == ORE_EYES_BE_GENERIC);

    if (m->use_compact && can_compact) {
        if (ore_eyes_load_compact(path, m, is_f16, err, err_cap) != 0) {
            ore_eyes_close(h);
            return NULL;
        }
    } else {
        ore_eyes_raw_t raw;
        if (ore_eyes_parse_raw(path, &raw, err, err_cap) != 0) {
            free(h);
            return NULL;
        }
        for (int i = 0; i < 3; ++i) { m->C[i] = raw.C[i]; m->N[i] = raw.N[i]; m->K[i] = raw.K[i]; }
        m->D  = raw.D;
        m->TB = raw.TB;
        int ok = 0;
        ok |= init_lin_raw(&raw, "stem.w", "stem.b", &m->stem, m);
        ok |= init_lin_raw(&raw, "down1.w", "down1.b", &m->down[0], m);
        ok |= init_lin_raw(&raw, "down2.w", "down2.b", &m->down[1], m);
        for (int g = 0; g < 3; ++g) {
            m->sblk[g] = (ore_eyes_block_t *) calloc((size_t) (m->N[g] > 0 ? m->N[g] : 1), sizeof(ore_eyes_block_t));
            if (!m->sblk[g]) { ok = -1; break; }
            for (int bi = 0; bi < m->N[g]; ++bi) {
                char n1[32], n2[32];
                snprintf(n1, sizeof n1, "s%d.%d.dw.w", g, bi);
                snprintf(n2, sizeof n2, "s%d.%d.dw.b", g, bi);
                ok |= init_dw_raw(&raw, n1, n2, &m->sblk[g][bi].dw, 0, m->backend);
                snprintf(n1, sizeof n1, "s%d.%d.up.w", g, bi);
                snprintf(n2, sizeof n2, "s%d.%d.up.b", g, bi);
                ok |= init_lin_raw(&raw, n1, n2, &m->sblk[g][bi].up, m);
                snprintf(n1, sizeof n1, "s%d.%d.dn.w", g, bi);
                snprintf(n2, sizeof n2, "s%d.%d.dn.b", g, bi);
                ok |= init_lin_raw(&raw, n1, n2, &m->sblk[g][bi].dn, m);
            }
        }
        ok |= init_dw_raw(&raw, "look.w", "look.b", &m->look, 0, m->backend);
        ok |= init_lin_raw(&raw, "proj.w", "proj.b", &m->proj, m);
        m->tblk = (ore_eyes_block_t *) calloc((size_t) (m->TB > 0 ? m->TB : 1), sizeof(ore_eyes_block_t));
        if (!m->tblk) ok = -1;
        for (int bi = 0; bi < m->TB && ok == 0; ++bi) {
            char n1[32], n2[32];
            snprintf(n1, sizeof n1, "t.%d.dw.w", bi);
            snprintf(n2, sizeof n2, "t.%d.dw.b", bi);
            ok |= init_dw_raw(&raw, n1, n2, &m->tblk[bi].dw, 1, m->backend);
            snprintf(n1, sizeof n1, "t.%d.up.w", bi);
            snprintf(n2, sizeof n2, "t.%d.up.b", bi);
            ok |= init_lin_raw(&raw, n1, n2, &m->tblk[bi].up, m);
            snprintf(n1, sizeof n1, "t.%d.dn.w", bi);
            snprintf(n2, sizeof n2, "t.%d.dn.b", bi);
            ok |= init_lin_raw(&raw, n1, n2, &m->tblk[bi].dn, m);
        }
        ok |= init_lin_raw(&raw, "half.w", "half.b", &m->half, m);
        ore_eyes_free_raw(&raw);
        if (ok != 0) {
            set_err_str(err, err_cap, "missing tensor or oom");
            ore_eyes_close(h);
            return NULL;
        }
    }

    h->has_file_sha256 = (ore_eyes_file_sha256(path, h->file_sha256) == 0) ? 1 : 0;

    for (int i = 0; i < 256; ++i) h->px_lut_f32[i] = ((float) i / 255.0f - 0.421f) / 0.165f;

    size_t max_pad = (size_t) (22 + m->K[0]) * (size_t) (22 + m->K[0]) * (size_t) m->C[0];
    const size_t s1_pad = (size_t) (11 + m->K[1]) * (size_t) (11 + m->K[1]) * (size_t) m->C[1];
    const size_t s2_pad = (size_t) (5 + m->K[2]) * (size_t) (5 + m->K[2]) * (size_t) m->C[2];
    if (s1_pad > max_pad) max_pad = s1_pad;
    if (s2_pad > max_pad) max_pad = s2_pad;

    size_t max_sp = (size_t) 484 * (size_t) m->C[0];
    if ((size_t) 121 * (size_t) m->C[1] > max_sp) max_sp = (size_t) 121 * (size_t) m->C[1];
    if ((size_t) 25 * (size_t) m->C[2] > max_sp)  max_sp = (size_t) 25 * (size_t) m->C[2];

    size_t max_dp = max_sp;
    if ((size_t) 121 * 4u * (size_t) m->C[0] > max_dp) max_dp = (size_t) 121 * 4u * (size_t) m->C[0];
    if ((size_t) 25 * 9u * (size_t) m->C[1] > max_dp)  max_dp = (size_t) 25 * 9u * (size_t) m->C[1];

    int max_K = 9 * m->C[1];
    if (3 * m->D > max_K)    max_K = 3 * m->D;
    if (3 * m->C[2] > max_K) max_K = 3 * m->C[2];
    if (80 > max_K)          max_K = 80;

    if (is_f16) {
        h->v_ring_f16 = (uint16_t *) ore_eyes_alloc128((size_t) 8 * 484u * 16u * sizeof(uint16_t));
        h->patch_f16  = (uint16_t *) ore_eyes_alloc128((size_t) 484 * 80u * sizeof(uint16_t));
        h->x_pad_a    = (uint16_t *) ore_eyes_alloc128(max_pad * sizeof(uint16_t));
        h->x_pad_b    = (uint16_t *) ore_eyes_alloc128(max_pad * sizeof(uint16_t));
        h->y_f16      = (uint16_t *) ore_eyes_alloc128(max_sp * sizeof(uint16_t));
        if (m->backend == ORE_EYES_BE_NEON_F16) {
            h->mid_f16 = (uint16_t *) ore_eyes_alloc128(max_sp * 3u * sizeof(uint16_t));
        }
        h->dp_f16          = (uint16_t *) ore_eyes_alloc128(max_dp * sizeof(uint16_t));
        h->dp_f32          = (float *) ore_eyes_alloc128((size_t) m->C[2] * sizeof(float));
        const size_t sc_f16 = (size_t) 32 * (size_t) (max_K + m->C[2] + 64);
        h->sme_scratch_f16 = (uint16_t *) ore_eyes_alloc128(sc_f16 * sizeof(uint16_t));

        const size_t dp    = (size_t) ((m->D + 15) & ~15);
        const size_t d3p   = (size_t) ((3 * m->D + 15) & ~15);
        const size_t kp_up = (size_t) ((m->D + 31) & ~31);
        const size_t kp_dn = (size_t) ((3 * m->D + 31) & ~31);
        size_t max_tmat    = d3p * kp_up;
        if (dp * kp_dn > max_tmat) max_tmat = dp * kp_dn;
        h->t_scratch_Ap   = (uint16_t *) ore_eyes_alloc128((size_t) 32 * kp_dn * sizeof(uint16_t));
        h->t_scratch_midp = (uint16_t *) ore_eyes_alloc128((size_t) 32 * (size_t) (4 * m->D) * sizeof(uint16_t));
        h->t_scratch_Bp   = (uint16_t *) ore_eyes_alloc128(max_tmat * sizeof(uint16_t));
        if (!m->use_compact || m->backend == ORE_EYES_BE_NEON_F16) {
            h->ty_f16   = (uint16_t *) ore_eyes_alloc128((size_t) ORE_EYES_T_RING * (size_t) m->D * sizeof(uint16_t));
            h->tmid_f16 = (uint16_t *) ore_eyes_alloc128((size_t) ORE_EYES_T_RING * 3u * (size_t) m->D * sizeof(uint16_t));
        }
        h->half_pair_f16 = (uint16_t *) ore_eyes_alloc128((size_t) ORE_EYES_T_RING * (size_t) m->D * sizeof(uint16_t));
    } else {
        h->v_ring_f32 = (float *) ore_eyes_alloc128((size_t) 8 * 88u * 88u * sizeof(float));
        h->patch_f32  = (float *) ore_eyes_alloc128((size_t) 484 * 80u * sizeof(float));
        h->x_pad_f32  = (float *) ore_eyes_alloc128(max_pad * sizeof(float));
        h->y_f32      = (float *) ore_eyes_alloc128(max_sp * sizeof(float));
        h->mid_f32    = (float *) ore_eyes_alloc128(max_sp * 3u * sizeof(float));
        h->dp_f32     = (float *) ore_eyes_alloc128(max_dp * sizeof(float));
        h->tmid_f32   = (float *) ore_eyes_alloc128((size_t) ORE_EYES_T_RING * 3u * (size_t) m->D * sizeof(float));
        const size_t kp_dn = (size_t) ((3 * m->D + 31) & ~31);
        h->t_scratch_f32   = (float *) ore_eyes_alloc128((size_t) 32 * kp_dn * sizeof(float));
        if (m->backend == ORE_EYES_BE_SME2_F32) {
            h->sme_scratch_f32 = (float *) ore_eyes_alloc128((size_t) 32 * (size_t) max_K * sizeof(float));
        }
        if (m->backend == ORE_EYES_BE_NEON_I8) {
            const size_t mp  = 484u;
            const size_t kp  = (size_t) ((max_K + 15) & ~15);
            h->i8_scratch_bytes = 2u * (((mp * kp) + 63u) & ~(size_t) 63u) + 2u * (((mp * 4u) + 63u) & ~(size_t) 63u);
            h->i8_scratch       = (uint8_t *) ore_eyes_alloc128(h->i8_scratch_bytes);
        }
    }

    h->ty_f32        = (float *) ore_eyes_alloc128((size_t) ORE_EYES_T_RING * (size_t) m->D * sizeof(float));
    h->half_pair_f32 = (float *) ore_eyes_alloc128((size_t) ORE_EYES_T_RING * (size_t) m->D * sizeof(float));
    h->tstages       = (eyes_tstage_t *) calloc((size_t) (m->TB + 1), sizeof(eyes_tstage_t));
    if (!h->ty_f32 || !h->half_pair_f32 || !h->tstages) {
        set_err_str(err, err_cap, "oom");
        ore_eyes_close(h);
        return NULL;
    }
    for (int i = 0; i <= m->TB; ++i) {
        h->tstages[i].ring = (float *) ore_eyes_alloc128((size_t) ORE_EYES_T_RING * (size_t) m->D * sizeof(float));
        if (!h->tstages[i].ring) {
            set_err_str(err, err_cap, "oom");
            ore_eyes_close(h);
            return NULL;
        }
    }

    // Pre-allocate output buffers via calloc (lazy VM pages: 0 phys_footprint until touched,
    // and ZERO heap allocations in ore_eyes_feed() across all takes up to 4,096 steps!).
    h->out_cap       = ORE_EYES_PREALLOC_STEP;
    h->out_e         = (float *) calloc((size_t) h->out_cap * (size_t) m->D, sizeof(float));
    h->step_seen_cap = ORE_EYES_PREALLOC_STEP;
    h->step_seen     = (uint8_t *) calloc((size_t) h->step_seen_cap, 1);
    if (!h->out_e || !h->step_seen) {
        set_err_str(err, err_cap, "oom");
        ore_eyes_close(h);
        return NULL;
    }

#if !defined(__EMSCRIPTEN__)
    if (m->use_async) {
        h->raw_q_px = (uint8_t *) ore_eyes_alloc128((size_t) ORE_EYES_RAW_Q_CAP * 88u * 88u);
        if (h->raw_q_px) {
            eyes_mutex_init(&h->mu);
            eyes_cond_init(&h->cv_work);
            eyes_cond_init(&h->cv_space);
            eyes_cond_init(&h->cv_idle);
#if defined(_WIN32)
            h->worker = CreateThread(NULL, 0, worker_main, h, 0, NULL);
            if (h->worker) h->worker_started = 1;
            else {
                eyes_cond_destroy(&h->cv_work);
                eyes_cond_destroy(&h->cv_space);
                eyes_cond_destroy(&h->cv_idle);
                eyes_mutex_destroy(&h->mu);
                m->use_async = 0;
            }
#else
            if (pthread_create(&h->worker, NULL, worker_main, h) == 0) {
                h->worker_started = 1;
            } else {
                eyes_cond_destroy(&h->cv_work);
                eyes_cond_destroy(&h->cv_space);
                eyes_cond_destroy(&h->cv_idle);
                eyes_mutex_destroy(&h->mu);
                m->use_async = 0;
            }
#endif
        } else {
            m->use_async = 0;
        }
    }
#endif
    return h;
}

int ore_eyes_has_layout(const char * path) {
    ore_eyes_raw_t raw;
    if (!path || ore_eyes_parse_raw(path, &raw, NULL, 0) != 0) return 0;
    ore_eyes_free_raw(&raw);
    return 1;
}

void * ore_eyes_open(const char * path, char * err, int err_cap) {
    return ore_eyes_open_opts(path, NULL, -1, -1, err, err_cap);
}

void * ore_eyes_open_serial(const char * path, char * err, int err_cap) {
    return ore_eyes_open_opts(path, NULL, -1, 0, err, err_cap);
}

void * ore_eyes_open_pictures(const char * path, char * err, int err_cap) {
    ore_eyes_handle_t * h = (ore_eyes_handle_t *) ore_eyes_open_serial(path, err, err_cap);
    if (h) {
        h->pictures_only    = 1;
        h->capture_pictures = 1;
    }
    return h;
}

void ore_eyes_close(void * vp) {
    if (!vp) return;
    ore_eyes_handle_t * h = (ore_eyes_handle_t *) vp;
    ore_eyes_model_t *  m = &h->m;

#if !defined(__EMSCRIPTEN__)
    if (h->worker_started) {
        eyes_mutex_lock(&h->mu);
        h->shutdown = 1;
        eyes_cond_wake(&h->cv_work);
        eyes_mutex_unlock(&h->mu);
#if defined(_WIN32)
        WaitForSingleObject(h->worker, INFINITE);
        CloseHandle(h->worker);
#else
        pthread_join(h->worker, NULL);
#endif
        eyes_cond_destroy(&h->cv_work);
        eyes_cond_destroy(&h->cv_space);
        eyes_cond_destroy(&h->cv_idle);
        eyes_mutex_destroy(&h->mu);
        h->worker_started = 0;
    }
#endif
    ore_eyes_free128(h->raw_q_px);

    free_lin(&m->stem);
    free_lin(&m->down[0]);
    free_lin(&m->down[1]);
    for (int g = 0; g < 3; ++g) {
        if (m->sblk[g]) {
            for (int bi = 0; bi < m->N[g]; ++bi) {
                free_dw(&m->sblk[g][bi].dw);
                free_lin(&m->sblk[g][bi].up);
                free_lin(&m->sblk[g][bi].dn);
            }
            free(m->sblk[g]);
        }
    }
    free_dw(&m->look);
    free_lin(&m->proj);
    if (m->tblk) {
        for (int bi = 0; bi < m->TB; ++bi) {
            free_dw(&m->tblk[bi].dw);
            free_lin(&m->tblk[bi].up);
            free_lin(&m->tblk[bi].dn);
        }
        free(m->tblk);
    }
    free_lin(&m->half);
#if !defined(_WIN32) && !defined(__EMSCRIPTEN__)
    if (m->cache_mmap && m->cache_mmap != MAP_FAILED) munmap(m->cache_mmap, m->cache_mmap_len);
#endif
    free(m->cache_owned);

    ore_eyes_free128(h->v_ring_f32);
    ore_eyes_free128(h->v_ring_f16);
    ore_eyes_free128(h->patch_f32);
    ore_eyes_free128(h->x_pad_f32);
    ore_eyes_free128(h->y_f32);
    ore_eyes_free128(h->mid_f32);
    ore_eyes_free128(h->dp_f32);
    ore_eyes_free128(h->sme_scratch_f32);
    ore_eyes_free128(h->t_scratch_f32);
    ore_eyes_free128(h->patch_f16);
    ore_eyes_free128(h->x_pad_a);
    ore_eyes_free128(h->x_pad_b);
    ore_eyes_free128(h->y_f16);
    ore_eyes_free128(h->mid_f16);
    ore_eyes_free128(h->dp_f16);
    ore_eyes_free128(h->sme_scratch_f16);
    ore_eyes_free128(h->t_scratch_Ap);
    ore_eyes_free128(h->t_scratch_midp);
    ore_eyes_free128(h->t_scratch_Bp);
    ore_eyes_free128(h->i8_scratch);
    if (h->tstages) {
        for (int i = 0; i <= m->TB; ++i) ore_eyes_free128(h->tstages[i].ring);
        free(h->tstages);
    }
    ore_eyes_free128(h->ty_f32);
    ore_eyes_free128(h->tmid_f32);
    ore_eyes_free128(h->ty_f16);
    ore_eyes_free128(h->tmid_f16);
    ore_eyes_free128(h->half_pair_f32);
    ore_eyes_free128(h->half_pair_f16);
    free(h->out_e);
    free(h->out_half_in);
    free(h->out_pictures);
    free(h->out_pictures_seen);
    free(h->step_seen);
    free(h);
}

int ore_eyes_dim(void * vp) {
    return vp ? ((ore_eyes_handle_t *) vp)->m.D : -1;
}

int ore_eyes_begin(void * vp) {
    if (!vp) return -1;
    ore_eyes_handle_t * h = (ore_eyes_handle_t *) vp;
#if !defined(__EMSCRIPTEN__)
    if (h->worker_started) {
        eyes_mutex_lock(&h->mu);
        h->finish_req = 1;
        while (h->worker_busy) eyes_cond_wait(&h->cv_idle, &h->mu);
        h->raw_q_head = h->raw_q_tail = h->raw_q_count = 0;
        h->finish_req = 0;
        eyes_mutex_unlock(&h->mu);
    }
#endif
    h->frames_fed          = 0;
    h->spatial_done        = 0;
    h->out_steps           = 0;
    h->out_half_in_steps   = 0;
    h->out_pictures_frames = 0;
    h->half_done_frames    = 0;
    h->has_prev_spatial = 0;
    memset(h->seen_ring, 0, sizeof(h->seen_ring));
    memset(h->hash_ring, 0, sizeof(h->hash_ring));
    for (int i = 0; i <= h->m.TB; ++i) {
        h->tstages[i].produced = 0;
        h->tstages[i].consumed = 0;
    }
    if (h->step_seen && h->step_seen_used > 0) {
        memset(h->step_seen, 0, (size_t) h->step_seen_used);
        h->step_seen_used = 0;
    }
    return 0;
}

int ore_eyes_feed(void * vp, const unsigned char * px, const unsigned char * seen, int n) {
    if (!vp || n < 0) return -1;
    if (n == 0) return 0;
    if (!px || !seen) return -1;
    ore_eyes_handle_t * h = (ore_eyes_handle_t *) vp;

    if (!h->worker_started) {
        for (int i = 0; i < n; ++i) process_one_frame(h, px + (size_t) i * 88u * 88u, seen[i]);
        flush_temporal(h, 0, 1);
        return 0;
    }

#if !defined(__EMSCRIPTEN__)
    int i = 0;
    eyes_mutex_lock(&h->mu);
    while (i < n) {
        while (h->raw_q_count == ORE_EYES_RAW_Q_CAP) {
            eyes_cond_wake(&h->cv_work);
            eyes_cond_wait(&h->cv_space, &h->mu);
        }
        const int space = ORE_EYES_RAW_Q_CAP - h->raw_q_count;
        const int batch = (n - i < space) ? (n - i) : space;
        for (int j = 0; j < batch; ++j) {
            const int idx = h->raw_q_tail;
            memcpy(h->raw_q_px + (size_t) idx * 88u * 88u, px + (size_t) (i + j) * 88u * 88u, 88u * 88u);
            h->raw_q_seen[idx] = seen[i + j];
            h->raw_q_tail      = (idx + 1) & (ORE_EYES_RAW_Q_CAP - 1);
            h->raw_q_count++;
        }
        i += batch;
        eyes_cond_wake(&h->cv_work);
    }
    eyes_mutex_unlock(&h->mu);
#endif
    return 0;
}

int ore_eyes_finish(void * vp, float * out, int cap_steps) {
    if (!vp || cap_steps < 0) return -1;
    ore_eyes_handle_t * h      = (ore_eyes_handle_t *) vp;
    const int           D      = h->m.D;
    const int           is_f16 = (h->m.backend == ORE_EYES_BE_NEON_F16 || h->m.backend == ORE_EYES_BE_SME2_F16);

#if !defined(__EMSCRIPTEN__)
    if (h->worker_started) {
        eyes_mutex_lock(&h->mu);
        h->finish_req = 1;
        while (h->worker_busy) eyes_cond_wait(&h->cv_idle, &h->mu);
        while (h->raw_q_count > 0) {
            const int       idx = h->raw_q_head;
            const uint8_t * px  = h->raw_q_px + (size_t) idx * 88u * 88u;
            const uint8_t   s   = h->raw_q_seen[idx];
            h->raw_q_head       = (idx + 1) & (ORE_EYES_RAW_Q_CAP - 1);
            h->raw_q_count--;
            process_one_frame(h, px, s);
        }
        h->finish_req = 0;
        eyes_mutex_unlock(&h->mu);
    }
#endif

    while (h->spatial_done < h->frames_fed) {
        const int sf     = h->spatial_done;
        float *   f_slot = h->tstages[0].ring + (size_t) (sf & (ORE_EYES_T_RING - 1)) * (size_t) D;
        if (is_f16) {
#if ORE_EYES_HAS_FP16
            compute_spatial_f16(h, sf, f_slot);
#endif
        } else {
            compute_spatial_f32_or_i8(h, sf, f_slot);
        }
        capture_picture_row(h, sf, f_slot, h->seen_ring[sf & 7]);
        h->spatial_done++;
        h->tstages[0].produced++;
        flush_temporal(h, 0, 0);
    }
    flush_temporal(h, 1, 1);

    for (int i = 0; i < h->out_steps; ++i) {
        if (i >= h->step_seen_cap || !h->step_seen[i]) {
            memset(h->out_e + (size_t) i * (size_t) D, 0, (size_t) D * sizeof(float));
            if (h->capture_half_in && h->out_half_in && i < h->out_half_in_steps) {
                memset(h->out_half_in + (size_t) i * 2u * (size_t) D, 0, 2u * (size_t) D * sizeof(float));
            }
        }
    }

    if (cap_steps < h->out_steps) return -1;
    if (h->out_steps > 0) {
        if (!out) return -1;
        memcpy(out, h->out_e, (size_t) h->out_steps * (size_t) D * sizeof(float));
    }
    return h->out_steps;
}

void ore_eyes_set_capture_half_in(void * vp, int enabled) {
    if (!vp) return;
    ore_eyes_handle_t * h = (ore_eyes_handle_t *) vp;
    h->capture_half_in    = enabled ? 1 : 0;
    if (!h->capture_half_in) {
        free(h->out_half_in);
        h->out_half_in       = NULL;
        h->out_half_in_cap   = 0;
        h->out_half_in_steps = 0;
    }
}

int ore_eyes_half_in_dim(void * vp) {
    return vp ? 2 * ((ore_eyes_handle_t *) vp)->m.D : -1;
}

int ore_eyes_half_in(void * vp, float * out, int cap_steps) {
    if (!vp || cap_steps < 0) return -1;
    ore_eyes_handle_t * h = (ore_eyes_handle_t *) vp;
    if (!h->capture_half_in || h->out_half_in_steps <= 0) return 0;
    if (cap_steps < h->out_half_in_steps) return -1;
    if (!out || !h->out_half_in) return -1;
    memcpy(out, h->out_half_in, (size_t) h->out_half_in_steps * 2u * (size_t) h->m.D * sizeof(float));
    return h->out_half_in_steps;
}

void ore_eyes_set_capture_pictures(void * vp, int enabled) {
    if (!vp) return;
    ore_eyes_handle_t * h = (ore_eyes_handle_t *) vp;
    h->capture_pictures   = enabled ? 1 : 0;
    if (!h->capture_pictures) {
        free(h->out_pictures);
        free(h->out_pictures_seen);
        h->out_pictures        = NULL;
        h->out_pictures_seen   = NULL;
        h->out_pictures_cap    = 0;
        h->out_pictures_frames = 0;
    }
}

int ore_eyes_pictures_dim(void * vp) {
    return vp ? ((ore_eyes_handle_t *) vp)->m.D : -1;
}

int ore_eyes_pictures_count(void * vp) {
    if (!vp) return -1;
    const ore_eyes_handle_t * h = (const ore_eyes_handle_t *) vp;
    return h->capture_pictures ? h->out_pictures_frames : 0;
}

int ore_eyes_pictures(void * vp, float * out_f, unsigned char * out_seen, int cap_frames) {
    if (!vp || cap_frames < 0) return -1;
    ore_eyes_handle_t * h = (ore_eyes_handle_t *) vp;
    if (!h->capture_pictures || h->out_pictures_frames <= 0) return 0;
    if (cap_frames < h->out_pictures_frames) return -1;
    if (!out_f && !out_seen) return -1;
    if (out_f) {
        if (!h->out_pictures) return -1;
        memcpy(out_f, h->out_pictures, (size_t) h->out_pictures_frames * (size_t) h->m.D * sizeof(float));
    }
    if (out_seen) {
        if (!h->out_pictures_seen) return -1;
        memcpy(out_seen, h->out_pictures_seen, (size_t) h->out_pictures_frames);
    }
    return h->out_pictures_frames;
}

int ore_eyes_sha256(void * vp, unsigned char out32[32]) {
    if (!vp || !out32) return 0;
    const ore_eyes_handle_t * h = (const ore_eyes_handle_t *) vp;
    if (!h->has_file_sha256) return 0;
    memcpy(out32, h->file_sha256, 32);
    return 1;
}
