// ore_cpu.c - choose the kernel table from what the processor reports at run
// time, so one binary is right on every machine: it never runs an instruction
// the processor lacks, and never leaves one unused that it has.
#include "ore.h"
#include "ore_internal.h"
#include "ore_kernels.h"
#include "ore_threads.h"

#include <stdlib.h>

#if ORE_X86
// CPUID and the register that says which vector state the system saves, read
// directly. The compiler's own feature query would do the same, but it lives
// in the compiler's runtime library, which a Rust link on an Intel Mac does
// not bring.
#if defined(_MSC_VER)
#include <immintrin.h>
#include <intrin.h>
static void x86_cpuid(unsigned leaf, unsigned sub, unsigned out[4]) {
    int r[4];
    __cpuidex(r, (int) leaf, (int) sub);
    for (int i = 0; i < 4; ++i) out[i] = (unsigned) r[i];
}
static unsigned x86_xcr0(void) { return (unsigned) _xgetbv(0); }
#else
#include <cpuid.h>
static void x86_cpuid(unsigned leaf, unsigned sub, unsigned out[4]) {
    out[0] = out[1] = out[2] = out[3] = 0;
    __get_cpuid_count(leaf, sub, &out[0], &out[1], &out[2], &out[3]);
}
static unsigned x86_xcr0(void) {
    unsigned eax, edx;
    __asm__ volatile(".byte 0x0f, 0x01, 0xd0" : "=a"(eax), "=d"(edx) : "c"(0));  // xgetbv
    (void) edx;
    return eax;
}
#endif

static int x86_has_avx2_fma_f16c(void) {
    unsigned r[4];
    x86_cpuid(0, 0, r);
    if (r[0] < 7) return 0;
    x86_cpuid(1, 0, r);
    const unsigned osxsave = (r[2] >> 27) & 1, avx = (r[2] >> 28) & 1, fma = (r[2] >> 12) & 1, f16c = (r[2] >> 29) & 1;
    if (!osxsave || !avx || !fma || !f16c) return 0;
    if ((x86_xcr0() & 6) != 6) return 0;  // the system saves YMM state
    x86_cpuid(7, 0, r);
    return (int) ((r[1] >> 5) & 1);
}
static int x86_has_sse41(void) {
    unsigned r[4];
    x86_cpuid(1, 0, r);
    return ((r[2] >> 9) & 1) && ((r[2] >> 19) & 1);  // SSSE3 and SSE4.1
}
#if ORE_DESKTOP_X86
static int x86_has_avx_vnni(void) {
    unsigned r[4];
    if (!x86_has_avx2_fma_f16c()) return 0;
    x86_cpuid(7, 0, r);
    if (r[0] < 1) return 0;
    x86_cpuid(7, 1, r);
    return (int) ((r[0] >> 4) & 1);
}
#endif
static int x86_has_avx512_vnni(void) {
    unsigned r[4];
    if (!x86_has_avx2_fma_f16c()) return 0;
    if ((x86_xcr0() & 0xe6) != 0xe6) return 0;  // the system saves the mask and ZMM state
    x86_cpuid(7, 0, r);
    const unsigned f = (r[1] >> 16) & 1, bw = (r[1] >> 30) & 1, vl = (r[1] >> 31) & 1, vnni = (r[2] >> 11) & 1;
    return f && bw && vl && vnni;
}

// AMD's Zen 4 (family 19h; its predecessor in that family has no AVX-512) runs
// a 512-bit instruction as two 256-bit halves.
static int x86_512_in_halves(void) {
    unsigned r[4];
    x86_cpuid(0, 0, r);
    if (r[1] != 0x68747541u || r[3] != 0x69746e65u || r[2] != 0x444d4163u) return 0;  // "AuthenticAMD"
    x86_cpuid(1, 0, r);
    const unsigned base = (r[0] >> 8) & 0xf;
    return base == 0xf && base + ((r[0] >> 20) & 0xff) == 0x19;
}
#endif

#if ORE_ARM64
#if defined(__APPLE__)
static int arm_has_dotprod(void) { return 1; }  // every Apple silicon Mac
#elif defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
static int arm_has_dotprod(void) {
#ifndef PF_ARM_V82_DP_INSTRUCTIONS_AVAILABLE
#define PF_ARM_V82_DP_INSTRUCTIONS_AVAILABLE 43
#endif
    return IsProcessorFeaturePresent(PF_ARM_V82_DP_INSTRUCTIONS_AVAILABLE) != 0;
}
#elif defined(__linux__)
#include <sys/auxv.h>
static int arm_has_dotprod(void) { return (getauxval(AT_HWCAP) & (1ul << 20)) != 0; }  // HWCAP_ASIMDDP
#else
static int arm_has_dotprod(void) { return 0; }
#endif
#endif

const ore_kernels * ore_kernels_named(const char * name) {
    if (strcmp(name, "generic") == 0) return &ore_kernels_generic;
#if ORE_ARM64
    if (strcmp(name, "neon") == 0) return arm_has_dotprod() ? &ore_kernels_neon : NULL;
#endif
#if ORE_X86
    if (strcmp(name, "avx512") == 0) return x86_has_avx512_vnni() ? &ore_kernels_avx512 : NULL;
    if (strcmp(name, "avx512+avx2") == 0) return x86_has_avx512_vnni() ? &ore_kernels_avx512_f256 : NULL;
#if ORE_DESKTOP_X86
    if (strcmp(name, "avxvnni") == 0) return x86_has_avx_vnni() ? &ore_kernels_avxvnni : NULL;
#endif
    if (strcmp(name, "avx2") == 0) return x86_has_avx2_fma_f16c() ? &ore_kernels_avx2 : NULL;
    if (strcmp(name, "sse") == 0) return x86_has_sse41() ? &ore_kernels_sse : NULL;
#endif
#if ORE_WASM
    if (strcmp(name, "sse") == 0) return &ore_kernels_sse;
#endif
    return NULL;
}

const ore_kernels * ore_kernels_pick(void) {
#if ORE_ARM64
    if (arm_has_dotprod()) return &ore_kernels_neon;
#endif
#if ORE_X86
    if (x86_has_avx512_vnni()) return x86_512_in_halves() ? &ore_kernels_avx512_f256 : &ore_kernels_avx512;
#if ORE_DESKTOP_X86
    if (x86_has_avx_vnni()) return &ore_kernels_avxvnni;
#endif
    if (x86_has_avx2_fma_f16c()) return &ore_kernels_avx2;
    if (x86_has_sse41()) return &ore_kernels_sse;
#endif
#if ORE_WASM
    return &ore_kernels_sse;
#endif
    return &ore_kernels_generic;
}

#if ORE_DESKTOP_X86 && defined(ORE_SEPARATE_HELPERS)
// Voice and its ordinary speaker pass keep the 142 kernel choice. The
// optional readers have their own tables, even during simultaneous use.
const ore_kernels * ore_voice_kernels(void) {
    extern const ore_kernels ore_voice_avx2, ore_voice_avx512, ore_voice_avx512_f256;
    if (x86_has_avx512_vnni()) return x86_512_in_halves() ? &ore_voice_avx512_f256 : &ore_voice_avx512;
    if (x86_has_avx2_fma_f16c()) return &ore_voice_avx2;
    if (x86_has_sse41()) return &ore_kernels_sse;
    return &ore_kernels_generic;
}
#endif

// ---- ~1-second startup throughput probe ------------------------------------

// This file runs before anything is known about the processor. Microsoft's
// compiler writes a loop that multiplies bytes a second time with AVX, and
// scripts/check-desktop-portability.sh allows that in kernel files only.
#ifdef _MSC_VER
#define ORE_ONE_AT_A_TIME __pragma(loop(no_vector))
#else
#define ORE_ONE_AT_A_TIME
#endif

typedef struct {
    const ore_kernels * k;
    int                 n;
    int                 kdim;
    const float *       a;
    const int8_t *      bq;
    const float *       bscale;
    const int32_t *     bsum;
    float *             c;
    uint8_t *           aq_scratch;      // [threads][grain * kdim]
    float *             ascale_scratch;  // [threads][grain]
    int                 max_chunk;
} probe_q8_ctx;

static void probe_q8_job(void * vctx, int begin, int end, int thread) {
    probe_q8_ctx * p  = (probe_q8_ctx *) vctx;
    uint8_t *      aq = p->aq_scratch + (size_t) thread * (size_t) p->max_chunk * (size_t) p->kdim;
    float *        as = p->ascale_scratch + (size_t) thread * (size_t) p->max_chunk;
    // Tile explicitly because `ore_parallel_for` passes `[0, n)` in one call on 1 thread.
    for (int r = begin; r < end; r += p->max_chunk) {
        const int m = ORE_MIN(p->max_chunk, end - r);
        p->k->q8_gemm(m, p->n, p->kdim, p->a + (size_t) r * (size_t) p->kdim, p->kdim, p->bq, p->bscale, p->bsum,
                      p->c + (size_t) r * (size_t) p->n, p->n, 1, aq, as);
    }
}

typedef struct {
    const ore_kernels * k;
    const uint8_t *     w;
    int                 n_in;
    int                 n_out;
    const ore_qact *    act;
    float *             y;
} probe_qgemm_ctx;

static void probe_q3k_job(void * vctx, int begin, int end, int thread) {
    (void) thread;
    probe_qgemm_ctx * p = (probe_qgemm_ctx *) vctx;
    p->k->gemm_q3k(p->w, p->n_in, begin, end, p->act, p->y, (size_t) p->n_out);
}

static void probe_q80_job(void * vctx, int begin, int end, int thread) {
    (void) thread;
    probe_qgemm_ctx * p = (probe_qgemm_ctx *) vctx;
    p->k->gemm_q80(p->w, p->n_in, begin, end, p->act, p->y, (size_t) p->n_out);
}

static void probe_fill_f32(float * dst, size_t count, uint32_t seed) {
    uint32_t s = seed;
    for (size_t i = 0; i < count; ++i) {
        s      = s * 1664525u + 1013904223u;
        int v  = (int) ((s >> 16) & 0xffu) - 128;
        dst[i] = (float) v * (1.0f / 128.0f);
    }
}

static double probe_run_windows(ore_pool * pool, int n_items, int grain, ore_range_fn fn, void * ctx, double ops,
                                double win_ms, double stage_end) {
    double best = 0.0;
    for (int w = 0; w < 3; ++w) {
        const double w0    = ore_now_ms();
        const double w_end = ORE_MIN(w0 + win_ms, stage_end);
        int          iters = 0;
        do {
            ore_parallel_for(pool, n_items, grain, fn, ctx);
            ++iters;
        } while (ore_now_ms() < w_end);
        const double dt = ore_now_ms() - w0;
        if (dt > 0.0) {
            const double gops = ((double) iters * ops) / (dt * 1e6);
            if (gops > best) best = gops;
        }
        if (ore_now_ms() >= stage_end) break;
    }
    return best;
}

ore_status ore_probe_speed_with_kernels(const ore_kernels * k, int threads, int target_ms, ore_speed_probe * out) {
    if (!k || !out) return ORE_ERR_INVALID;
    memset(out, 0, sizeof(*out));

    const int cpus = ore_cpu_count();
    if (threads <= 0) threads = ORE_MIN(cpus, 8);
    if (threads < 1) threads = 1;
    if (threads > 16) threads = 16;
    if (target_ms <= 0) target_ms = 1000;
    if (target_ms < 90) target_ms = 90;
    if (target_ms > 2000) target_ms = 2000;

    const double t_start = ore_now_ms();
    ore_pool *   pool    = ore_pool_new(threads);
    if (!pool) return ORE_ERR_MEMORY;
    const int active_threads = ore_pool_threads(pool);

    // Stage A: WeSep Bi-LSTM INT8 GEMM (`q8_gemm`, M=512, N=256, K=256 -> 67.1M ops)
    const int    q8_m     = 512;
    const int    q8_n     = 256;
    const int    q8_k     = 256;
    const int    q8_grain = 32;
    const double q8_ops   = 2.0 * (double) q8_m * (double) q8_n * (double) q8_k;

    // Stage B & C: Conformer Q3_K (Cohere Scribe) & Q8_0 (GigaAM Russian)
    // (rows=64, n_in=1024, n_out=512 -> 67.1M ops each)
    const int    enc_rows  = 64;
    const int    enc_in    = 1024;
    const int    enc_out   = 512;
    const int    enc_grain = 32;
    const size_t q3_row_b  = (size_t) (enc_in / 256) * ORE_Q3K_BYTES;
    const size_t q80_row_b = (size_t) (enc_in / 32) * ORE_Q80_BYTES;
    const double enc_ops   = 2.0 * (double) enc_rows * (double) enc_out * (double) enc_in;

    float *   a      = (float *) ore_alloc((size_t) q8_m * (size_t) q8_k * sizeof(float));
    float *   b_f32  = (float *) ore_alloc((size_t) q8_k * (size_t) q8_n * sizeof(float));
    int8_t *  bq     = (int8_t *) ore_alloc((size_t) q8_k * (size_t) q8_n);
    float *   bscale = (float *) ore_alloc((size_t) q8_n * sizeof(float));
    int32_t * bsum   = (int32_t *) ore_alloc((size_t) q8_n * sizeof(int32_t));
    float *   c      = (float *) ore_alloc((size_t) q8_m * (size_t) q8_n * sizeof(float));
    uint8_t * aq_s   = (uint8_t *) ore_alloc((size_t) active_threads * (size_t) q8_grain * (size_t) q8_k);
    float *   as_s   = (float *) ore_alloc((size_t) active_threads * (size_t) q8_grain * sizeof(float));

    float *   x_f32 = (float *) ore_alloc((size_t) enc_rows * (size_t) enc_in * sizeof(float));
    uint8_t * w_q3k = (uint8_t *) ore_alloc((size_t) enc_out * q3_row_b);
    uint8_t * w_q80 = (uint8_t *) ore_alloc((size_t) enc_out * q80_row_b);
    float *   y_f32 = (float *) ore_alloc((size_t) enc_rows * (size_t) enc_out * sizeof(float));
    ore_qact  act_q8k;
    ore_qact  act_q80;
    memset(&act_q8k, 0, sizeof(act_q8k));
    memset(&act_q80, 0, sizeof(act_q80));

    if (!a || !b_f32 || !bq || !bscale || !bsum || !c || !aq_s || !as_s || !x_f32 || !w_q3k || !w_q80 || !y_f32 ||
        !ore_qact_reserve(&act_q8k, enc_rows, enc_in, 256) || !ore_qact_reserve(&act_q80, enc_rows, enc_in, 32)) {
        ore_qact_free(&act_q80);
        ore_qact_free(&act_q8k);
        ore_free(y_f32);
        ore_free(w_q80);
        ore_free(w_q3k);
        ore_free(x_f32);
        ore_free(as_s);
        ore_free(aq_s);
        ore_free(c);
        ore_free(bsum);
        ore_free(bscale);
        ore_free(bq);
        ore_free(b_f32);
        ore_free(a);
        ore_pool_free(pool);
        return ORE_ERR_MEMORY;
    }

    probe_fill_f32(a, (size_t) q8_m * (size_t) q8_k, 0x12345678u);
    probe_fill_f32(b_f32, (size_t) q8_k * (size_t) q8_n, 0x9abcdef0u);
    k->q8_pack_b(b_f32, q8_k, q8_n, bq, bscale, bsum);

    probe_fill_f32(x_f32, (size_t) enc_rows * (size_t) enc_in, 0x2468ace0u);
    // Valid Q3_K blocks: finite f16 d = 0.0625 (stored XOR 0x8000 = 0xac00).
    for (int r = 0; r < enc_out; ++r) {
        uint8_t * row = w_q3k + (size_t) r * q3_row_b;
        for (int blk = 0; blk < enc_in / 256; ++blk) {
            uint8_t * p = row + (size_t) blk * ORE_Q3K_BYTES;
            ORE_ONE_AT_A_TIME
            for (int i = 0; i < 108; ++i) p[i] = (uint8_t) ((r * 13 + blk * 7 + i * 5) & 0xffu);
            p[108] = 0x00u;
            p[109] = 0xacu;  // 0xac00 ^ 0x8000 = 0x2c00 (f16 0.0625)
        }
    }
    // Valid Q8_0 blocks: finite f16 d = 0.0625 (0x2c00) + 32 int8 weights.
    for (int r = 0; r < enc_out; ++r) {
        uint8_t * row = w_q80 + (size_t) r * q80_row_b;
        for (int blk = 0; blk < enc_in / 32; ++blk) {
            uint8_t * p = row + (size_t) blk * ORE_Q80_BYTES;
            p[0]        = 0x00u;
            p[1]        = 0x2cu;  // f16 0.0625
            ORE_ONE_AT_A_TIME
            for (int i = 2; i < ORE_Q80_BYTES; ++i) p[i] = (uint8_t) ((r * 11 + blk * 3 + i * 7) & 0x7fu);
        }
    }
    k->quantize_q8k(x_f32, (size_t) enc_in, 0, act_q8k.ntb, &act_q8k);
    k->quantize_q80(x_f32, (size_t) enc_in, 0, act_q80.ntb, &act_q80);

    probe_q8_ctx    q8c  = { k, q8_n, q8_k, a, bq, bscale, bsum, c, aq_s, as_s, q8_grain };
    probe_qgemm_ctx q3c  = { k, w_q3k, enc_in, enc_out, &act_q8k, y_f32 };
    probe_qgemm_ctx q80c = { k, w_q80, enc_in, enc_out, &act_q80, y_f32 };

    // Brief warm-up (~5% of budget, capped at 45 ms) to wake worker threads & clocks.
    const double warm_end = t_start + ORE_MIN(45.0, (double) target_ms * 0.05);
    do {
        ore_parallel_for(pool, q8_m, q8_grain, probe_q8_job, &q8c);
        ore_parallel_for(pool, enc_out, enc_grain, probe_q3k_job, &q3c);
        ore_parallel_for(pool, enc_out, enc_grain, probe_q80_job, &q80c);
    } while (ore_now_ms() < warm_end);

    // Split remaining budget across 3 stages x 3 windows (~105 ms per window at 1 s).
    const double now0     = ore_now_ms();
    const double hard_end = t_start + (double) target_ms;
    const double rem      = ORE_MAX(45.0, hard_end - now0);
    const double stage_ms = rem / 3.0;
    const double win_ms   = stage_ms / 3.0;

    const double end_a   = now0 + stage_ms;
    const double end_b   = now0 + 2.0 * stage_ms;
    const double best_q8 = probe_run_windows(pool, q8_m, q8_grain, probe_q8_job, &q8c, q8_ops, win_ms, end_a);
    const double best_q3 = probe_run_windows(pool, enc_out, enc_grain, probe_q3k_job, &q3c, enc_ops, win_ms, end_b);
    const double best_q80 =
        probe_run_windows(pool, enc_out, enc_grain, probe_q80_job, &q80c, enc_ops, win_ms, hard_end);

    out->kernels      = k->name;
    out->logical_cpus = cpus;
    out->threads      = active_threads;
    out->cleaner_gops = best_q8;
    out->english_gops = best_q3;
    out->russian_gops = best_q80;
    out->elapsed_ms   = ore_now_ms() - t_start;

    ore_qact_free(&act_q80);
    ore_qact_free(&act_q8k);
    ore_free(y_f32);
    ore_free(w_q80);
    ore_free(w_q3k);
    ore_free(x_f32);
    ore_free(as_s);
    ore_free(aq_s);
    ore_free(c);
    ore_free(bsum);
    ore_free(bscale);
    ore_free(bq);
    ore_free(b_f32);
    ore_free(a);
    ore_pool_free(pool);
    return ORE_OK;
}

ore_status ore_probe_speed(int threads, int target_ms, ore_speed_probe * out) {
    return ore_probe_speed_with_kernels(ore_kernels_pick(), threads, target_ms, out);
}
