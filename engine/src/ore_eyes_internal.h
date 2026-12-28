// ore_eyes_internal.h - Internal definitions and runtime kernel dispatch for ore_eyes.
//
// Pure portable C11: no architecture intrinsics or float16_t types appear in this
// header. Hardware-specific kernels live in ore_eyes_neon.c, ore_eyes_i8mm.c,
// and ore_eyes_sme2.c with per-function target attributes so every build system
// (SwiftPM, CMake, Cargo build.rs) compiles all files with one baseline flag set.
#ifndef ORE_EYES_INTERNAL_H
#define ORE_EYES_INTERNAL_H

#include "ore_base.h"
#include "ore_eyes.h"

#include <stddef.h>
#include <stdint.h>

// ---- Function-level target attributes (zero per-file compiler flags) --------

#if ORE_ARM64
#if defined(_MSC_VER)
#define ORE_EYES_HAS_FP16    0
#define ORE_EYES_HAS_DOTPROD 0
#define ORE_EYES_HAS_I8MM    0
#define ORE_EYES_HAS_SME2    0
#elif defined(__clang__)
#define ORE_EYES_HAS_FP16    1
#define ORE_EYES_HAS_DOTPROD 1
#define ORE_EYES_HAS_I8MM    1
#define ORE_EYES_FP16        __attribute__((target("fp16,fp16fml")))
#define ORE_EYES_DOTPROD     __attribute__((target("dotprod")))
#define ORE_EYES_I8MM        __attribute__((target("i8mm")))
#if __has_include(<arm_sme.h>) && !defined(ORE_NO_SME2) && \
    ((defined(__apple_build_version__) && __apple_build_version__ >= 16000000) || \
     (!defined(__apple_build_version__) && __clang_major__ >= 19))
#define ORE_EYES_HAS_SME2 1
#define ORE_EYES_SME2     __attribute__((target("sme2")))
#else
#define ORE_EYES_HAS_SME2 0
#endif
#elif defined(__GNUC__)
#define ORE_EYES_HAS_FP16    1
#define ORE_EYES_HAS_DOTPROD 1
#define ORE_EYES_HAS_I8MM    1
#define ORE_EYES_FP16        __attribute__((target("+fp16+fp16fml")))
#define ORE_EYES_DOTPROD     __attribute__((target("+dotprod")))
#define ORE_EYES_I8MM        __attribute__((target("+i8mm")))
#define ORE_EYES_HAS_SME2    0
#else
#define ORE_EYES_HAS_FP16    0
#define ORE_EYES_HAS_DOTPROD 0
#define ORE_EYES_HAS_I8MM    0
#define ORE_EYES_HAS_SME2    0
#endif
#else
#define ORE_EYES_HAS_FP16    0
#define ORE_EYES_HAS_DOTPROD 0
#define ORE_EYES_HAS_I8MM    0
#define ORE_EYES_HAS_SME2    0
#endif

// ---- Backends and runtime CPU capabilities ----------------------------------

typedef enum {
    ORE_EYES_BE_GENERIC       = 0,  // portable blocked FP32 (x86-64 / baseline floor)
    ORE_EYES_BE_GENERIC_NAIVE = 1,  // naive scalar FP32 (benchmark comparison only)
    ORE_EYES_BE_NEON_F32      = 2,  // ARM64 baseline NEON FP32
    ORE_EYES_BE_NEON_F16      = 3,  // ARM64 NEON FP16+FHM (M1-M3, A12+)
    ORE_EYES_BE_NEON_I8       = 4,  // ARM64 INT8 (DotProd / I8MM)
    ORE_EYES_BE_SME2_F16      = 5,  // Apple M4 / ARMv9 SME2 FP16 FMOPA
    ORE_EYES_BE_SME2_F32      = 6,  // Apple M4 / ARMv9 SME2 FP32 FMOPA
} ore_eyes_backend_t;

typedef struct {
    int has_fp16_fhm;
    int has_dotprod;
    int has_i8mm;
    int has_sme2;
} ore_eyes_caps_t;

// ---- Clean FP32 kernel vtable (portable C + future x86 AVX2/AVX-512 seam) ---

typedef struct ore_eyes_f32_ops {
    const char * name;
    void (*pack_w)(const float * src, float * dst, int N, int K);
    void (*gemm)(const float * A, const float * Wp, const float * b, float * Y,
                 int M, int N, int K, int relu, const float * res_add);
    void (*gemm_s8g32)(const float * A, const uint8_t * W_s8g32, const float * b, float * Y,
                       int M, int N, int K, int Np, int Kp, int relu, const float * res_add,
                       float * scratch_w);
    void (*dw2)(const float * xp, const float * w, const float * b, float * y,
                int H, int W, int C, int K);
    void (*dw2_valid)(const float * x, const float * w, const float * b, float * y,
                      int H, int W, int C, int K);
    void (*dw1_temporal)(const float * ring, int t0, int cnt, int produced, int ring_mask,
                         const float * dw, const float * db, float * y, int D);
} ore_eyes_f32_ops;

extern const ore_eyes_f32_ops ore_eyes_ops_generic;
extern const ore_eyes_f32_ops ore_eyes_ops_generic_naive;
#if ORE_ARM64
extern const ore_eyes_f32_ops ore_eyes_ops_neon_f32;
#endif

// Single clean extension point for x86-64 SSE2 / AVX2 / AVX-512 kernels
// (implemented in `ore_kernels_eyes_x86.c` with function-level target attributes and
// runtime CPUID+XGETBV dispatch). Returns NULL on non-x86 targets.
const ore_eyes_f32_ops * ore_eyes_x86_ops_pick(void);
const ore_eyes_f32_ops * ore_eyes_x86_ops_named(const char * name);

// ---- Model weight structures ------------------------------------------------

typedef struct {
    int             N, K;
    int             Np, Kp;       // Np: mult of 16; Kp: mult of 2 (or 32 for s8_g32)
    float *         bias;         // Np fp32
    uint16_t *      w_f16;        // SME2/NEON N32/N16 x K2 packed IEEE binary16
    float *         w_f32;        // packed FP32 (generic / NEON_F32 / SME2_F32 / AVX)
    const uint8_t * w_s8g32;      // compact SME2-ordered s8_g32 weights (mmap or owned)
    int             s8g32_owned;
    int8_t *        w_i8;
    float *         w_i8_sc;
    int32_t *       w_i8_sum;
} ore_eyes_lin_t;

typedef struct {
    int        K, C;
    float *    w_f32;
    float *    b_f32;
    uint16_t * w_f16;
    uint16_t * b_f16;
} ore_eyes_dw_t;

typedef struct {
    ore_eyes_dw_t  dw;
    ore_eyes_lin_t up;
    ore_eyes_lin_t dn;
} ore_eyes_block_t;

typedef struct {
    int                      C[3], N[3], K[3], D, TB;
    ore_eyes_backend_t       backend;
    ore_eyes_caps_t          caps;
    const ore_eyes_f32_ops * f32_ops;
    int                      use_async;
    int                      use_compact;

    ore_eyes_lin_t     stem;
    ore_eyes_lin_t     down[2];
    ore_eyes_block_t * sblk[3];
    ore_eyes_dw_t      look;
    ore_eyes_lin_t     proj;
    ore_eyes_block_t * tblk;
    ore_eyes_lin_t     half;

    // mmap (POSIX) or owned buffer (Windows / read-only dir fallback) of .e1
    void *    cache_mmap;
    size_t    cache_mmap_len;
    uint8_t * cache_owned;
} ore_eyes_model_t;

// ---- Raw EYES0001 parser ----------------------------------------------------

typedef struct {
    char          name[32];
    int           shape[4];
    int           ndim;
    size_t        offset;
    const float * data;
} ore_eyes_raw_tensor_t;

typedef struct {
    int                     C[3], N[3], K[3], D, TB;
    uint64_t                file_size;
    int64_t                 mtime_sec;
    int64_t                 mtime_nsec;
    uint8_t *               map;
    size_t                  map_sz;
    int                     map_is_mmap;
    ore_eyes_raw_tensor_t * t;
    int                     nt, cap_t;
} ore_eyes_raw_t;

void * ore_eyes_alloc128(size_t sz);
void   ore_eyes_free128(void * p);

int                           ore_eyes_parse_raw(const char * path, ore_eyes_raw_t * r, char * err, int err_cap);
void                          ore_eyes_free_raw(ore_eyes_raw_t * r);
const ore_eyes_raw_tensor_t * ore_eyes_find_tensor(const ore_eyes_raw_t * r, const char * name);

// Compact .e1 cache (Sp s10 + Tm s8_g32): builds from .eyes if needed, writes
// beside .eyes only if writable, falls back to in-memory buffer if read-only.
int ore_eyes_load_compact(const char * eyes_path, ore_eyes_model_t * m, int want_f16,
                          char * err, int err_cap);

size_t ore_eyes_s8g32_strip_bytes(int n_rows, int Kp);

// Portable FP32 strip unpacker (used by generic C and future x86 AVX paths).
void ore_eyes_unpack_s8g32_strip_f32_packed8(const uint8_t * src, float * dst, int n_rows, int Kp);

// Internal option-driven open (used by unit tests & benchmarks).
// `backend` may be NULL/"auto", "generic", "generic_naive", "neon_f32",
// "neon_f16", "neon_i8", "sme2_f16", or "sme2_f32".
// `use_compact` / `use_async`: -1 = default, 0 = off, 1 = on.
void *       ore_eyes_open_opts(const char * path, const char * backend, int use_compact, int use_async,
                                char * err, int err_cap);
const char * ore_eyes_backend_name(void * h);
int          ore_eyes_file_sha256(const char * path, uint8_t out32[32]);

// ---- ARM64 NEON / FP16 / I8MM / SME2 kernel declarations --------------------

#if ORE_ARM64
void ore_eyes_neon_pack_w_f32(const float * src, float * dst, int N, int K);
void ore_eyes_neon_gemm_f32(const float * A, const float * Wp, const float * b, float * Y,
                            int M, int N, int K, int relu, const float * res_add);
void ore_eyes_neon_gemm_f32_s8g32(const float * A, const uint8_t * W_s8g32, const float * b, float * Y,
                                  int M, int N, int K, int Np, int Kp, int relu, const float * res_add,
                                  float * scratch_w);
void ore_eyes_neon_dw2_f32(const float * xp, const float * w, const float * b, float * y,
                           int H, int W, int C, int K);
void ore_eyes_neon_dw2_valid_f32(const float * x, const float * w, const float * b, float * y,
                                 int H, int W, int C, int K);
void ore_eyes_neon_dw1_temporal_f32(const float * ring, int t0, int cnt, int produced, int ring_mask,
                                    const float * dw, const float * db, float * y, int D);
void ore_eyes_neon_add_f32(const float * a, const float * b, float * out, int n);
#endif

#if ORE_EYES_HAS_FP16
void ore_eyes_neon_f32_to_f16(const float * src, uint16_t * dst, int n);
void ore_eyes_neon_px_to_patches_f16(const uint8_t * px, uint16_t * dst_22x22x16);
void ore_eyes_neon_pack_s10(const float * src, uint8_t * dst, int N, int K);
void ore_eyes_neon_unpack_s10_to_f16_sme(const uint8_t * src, uint16_t * dst, int N, int K, int Np, int Kp);
void ore_eyes_neon_pack_s8g32_sme(const float * src, uint8_t * dst, int N, int K, int Np, int Kp);
void ore_eyes_neon_unpack_s8g32_strip(const uint8_t * src, uint16_t * dst, int n_rows, int Kp);
void ore_eyes_neon_pack_w_f16_sme(const float * src, uint16_t * dst, int N, int K, int Np, int Kp);
void ore_eyes_neon_dw2_f16(const uint16_t * xp, const uint16_t * w, const uint16_t * b, uint16_t * y,
                           int H, int W, int C, int K);
void ore_eyes_neon_dw2_valid_f16(const uint16_t * x, const uint16_t * w, const uint16_t * b, float * y,
                                 int H, int W, int C, int K);
void ore_eyes_neon_gemm_f16(const uint16_t * A, const uint16_t * Wp_sme, const float * b,
                            float * Y_f32, uint16_t * Y_f16,
                            int M, int N, int K, int Np, int Kp, int relu,
                            const uint16_t * res_f16, const float * res_f32);
void ore_eyes_neon_gemm_f16_s8g32(const uint16_t * A, const uint8_t * W_s8g32, const float * b,
                                  float * Y_f32, uint16_t * Y_f16,
                                  int M, int N, int K, int Np, int Kp, int relu,
                                  const float * res_f32, uint16_t * scratch_Bp);
#endif

#if ORE_EYES_HAS_DOTPROD
void ore_eyes_neon_gemm_i8_u8(const float * A, const int8_t * W, const float * w_sc, const int32_t * w_sum,
                              const float * b, float * Y, int M, int N, int K,
                              int relu_in, int relu_out, const float * res_add,
                              uint8_t * scratch_buf, size_t scratch_bytes);
#endif

#if ORE_EYES_HAS_I8MM
void ore_eyes_i8mm_pack_w(const float * src, int8_t * dst, float * sc_out, int32_t * sum_out, int N, int K);
void ore_eyes_i8mm_gemm_u8_s8(const float * A, const int8_t * Wp, const float * w_sc, const int32_t * w_sum,
                              const float * b, float * Y, int M, int N, int K,
                              int relu_in, int relu_out, const float * res_add,
                              uint8_t * scratch_buf, size_t scratch_bytes);
#endif

#if ORE_EYES_HAS_SME2
void ore_eyes_sme2_gemm_f16(const uint16_t * A_rowmaj, const uint16_t * Wp, const float * b,
                            float * Y_f32, uint16_t * Y_f16, int Y_row_stride,
                            int M, int N, int K, int Np, int Kp,
                            int relu, const uint16_t * res_f16, int res_row_stride,
                            const float * res_f32, uint16_t * scratch_Ap);
void ore_eyes_sme2_fused_block_f16(const uint16_t * y_dw,
                                   const uint16_t * up_w, const float * up_b,
                                   const uint16_t * dn_w, const float * dn_b,
                                   const uint16_t * x_in_pad, uint16_t * x_out_pad,
                                   int H, int W, int C, int pad,
                                   uint16_t * scratch);
void ore_eyes_sme2_fused_tblock_s8g32(const float * y_dw_f32,
                                      const uint8_t * up_s8g32, const float * up_b,
                                      const uint8_t * dn_s8g32, const float * dn_b,
                                      float * out_f32,
                                      int M, int D, int Dp, int D3p, int Kp_up, int Kp_dn,
                                      uint16_t * scratch_Ap, uint16_t * scratch_midp, uint16_t * scratch_Bp);
void ore_eyes_sme2_pack_w_f32(const float * src, float * dst, int N, int K, int Np);
void ore_eyes_sme2_gemm_f32(const float * A_rowmaj, const float * Wp, const float * b,
                            float * Y_f32, int M, int N, int K, int Np,
                            int relu, const float * res_f32, float * scratch_Ap);
#endif

#endif  // ORE_EYES_INTERNAL_H
