// ore_eyes_sme2.c - Apple M4 / ARMv9 SME2 matrix kernels with per-function
// target("sme2") attributes (zero per-file compiler flags).
//
// Called ONLY after runtime detection confirms FEAT_SME2 == 1 (and 64 B SVL).
// SVL = 64 bytes (512 bits): 16x16 FP32 ZA tiles (za0..za3).
#include "ore_eyes_internal.h"

#if ORE_EYES_HAS_SME2

#include <arm_neon.h>
#if defined(__clang__) && __has_feature(modules)
// SwiftPM compiles C targets with `-fmodules` and baseline `-O3` (no `-march=+sve`).
// Apple Clang's `_Builtin_intrinsics.arm.sve` module requires `sve` globally, which
// rejects `#include <arm_sme.h>` under `-fmodules` even when functions carry
// `target("sme2")`. Declare only the compiler-builtin SVE/SME2 aliases we use.
#define ORE_SVE_AI static __inline__ __attribute__((__always_inline__, __nodebug__))
typedef __SVBool_t              svbool_t;
typedef __SVFloat16_t           svfloat16_t;
typedef __SVFloat32_t           svfloat32_t;
typedef __clang_svfloat32x2_t   svfloat32x2_t;

ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svptrue_b16)))
svbool_t svptrue_b16(void);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svptrue_b32)))
svbool_t svptrue_b32(void);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svwhilelt_b16_s32)))
svbool_t svwhilelt_b16(int32_t, int32_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svwhilelt_b32_s32)))
svbool_t svwhilelt_b32(int32_t, int32_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svdup_n_f32)))
svfloat32_t svdup_f32(float32_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svld1_f16)))
svfloat16_t svld1_f16(svbool_t, float16_t const *);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svld1_f32)))
svfloat32_t svld1_f32(svbool_t, float32_t const *);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svst1_f16)))
void svst1_f16(svbool_t, float16_t *, svfloat16_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svst1_f32)))
void svst1_f32(svbool_t, float32_t *, svfloat32_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svadd_f32_x)))
svfloat32_t svadd_f32_x(svbool_t, svfloat32_t, svfloat32_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svadd_n_f32_x)))
svfloat32_t svadd_n_f32_x(svbool_t, svfloat32_t, float32_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svmax_n_f32_x)))
svfloat32_t svmax_n_f32_x(svbool_t, svfloat32_t, float32_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svcvt_f32_f16_x)))
svfloat32_t svcvt_f32_f16_x(svbool_t, svfloat16_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svcvt_f16_f32_x)))
svfloat16_t svcvt_f16_f32_x(svbool_t, svfloat32_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svcvt_f16_f32_x2)))
svfloat16_t svcvt_f16_f32_x2(svfloat32x2_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svcvtnt_f16_f32_m)))
svfloat16_t svcvtnt_f16_f32_m(svfloat16_t, svbool_t, svfloat32_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svcreate2_f32)))
svfloat32x2_t svcreate2_f32(svfloat32_t, svfloat32_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svzip1_f16)))
svfloat16_t svzip1_f16(svfloat16_t, svfloat16_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svzip2_f16)))
svfloat16_t svzip2_f16(svfloat16_t, svfloat16_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svuzp1_f16)))
svfloat16_t svuzp1_f16(svfloat16_t, svfloat16_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sve_svtrn1_f16)))
svfloat16_t svtrn1_f16(svfloat16_t, svfloat16_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sme_svzero_za)))
void svzero_za(void);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sme_svld1_hor_za32)))
void svld1_hor_za32(uint64_t, uint32_t, svbool_t, void const *);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sme_svst1_ver_za32)))
void svst1_ver_za32(uint64_t, uint32_t, svbool_t, void *);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sme_svmopa_za32_f16_m)))
void svmopa_za32_f16_m(uint64_t, svbool_t, svbool_t, svfloat16_t, svfloat16_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sme_svmopa_za32_f32_m)))
void svmopa_za32_f32_m(uint64_t, svbool_t, svbool_t, svfloat32_t, svfloat32_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sme_svread_hor_za32_f32_m)))
svfloat32_t svread_hor_za32_f32_m(svfloat32_t, svbool_t, uint64_t, uint32_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sme_svread_ver_za32_f32_m)))
svfloat32_t svread_ver_za32_f32_m(svfloat32_t, svbool_t, uint64_t, uint32_t);
ORE_SVE_AI __attribute__((__clang_arm_builtin_alias(__builtin_sme_svwrite_hor_za32_f32_m)))
void svwrite_hor_za32_f32_m(uint64_t, uint32_t, svbool_t, svfloat32_t);
#undef ORE_SVE_AI
#else
#include <arm_sme.h>
#endif
#include <string.h>

ORE_EYES_SME2
static void sme2_pack_a_f16_tile(const float16_t * A, float16_t * Ap, int rem_m, int K, int Kp)
    __arm_streaming __arm_inout("za") {
    if ((K & 1) == 0) {
        const int      K2   = K >> 1;
        const svbool_t pt32 = svptrue_b32();
        if (rem_m > 16) {
            const int rem2 = rem_m - 16;
            for (int k2 = 0; k2 < K2; k2 += 16) {
                const svbool_t pk = svwhilelt_b32(k2, K2);
                svzero_za();
                for (int r = 0; r < 16; ++r) {
                    svld1_hor_za32(0, (uint32_t) r, pk, (const uint32_t *) (A + (size_t) r * (size_t) K) + k2);
                }
                for (int r = 0; r < rem2; ++r) {
                    svld1_hor_za32(1, (uint32_t) r, pk, (const uint32_t *) (A + (size_t) (16 + r) * (size_t) K) + k2);
                }
                const int jlim = (K2 - k2 < 16) ? (K2 - k2) : 16;
                for (int j = 0; j < jlim; ++j) {
                    uint32_t * dst = (uint32_t *) (Ap + (size_t) (k2 + j) * 64u);
                    svst1_ver_za32(0, (uint32_t) j, pt32, dst);
                    svst1_ver_za32(1, (uint32_t) j, pt32, dst + 16);
                }
            }
        } else {
            for (int k2 = 0; k2 < K2; k2 += 16) {
                const svbool_t pk = svwhilelt_b32(k2, K2);
                svzero_za();
                for (int r = 0; r < rem_m; ++r) {
                    svld1_hor_za32(0, (uint32_t) r, pk, (const uint32_t *) (A + (size_t) r * (size_t) K) + k2);
                }
                const int jlim = (K2 - k2 < 16) ? (K2 - k2) : 16;
                for (int j = 0; j < jlim; ++j) {
                    svst1_ver_za32(0, (uint32_t) j, pt32, (uint32_t *) (Ap + (size_t) (k2 + j) * 32u));
                }
            }
        }
    } else {
        const int stride = (rem_m > 16) ? 64 : 32;
        for (int k = 0; k < Kp; k += 2) {
            float16_t * d = Ap + (size_t) (k >> 1) * (size_t) stride;
            for (int r = 0; r < 16; ++r) {
                d[2 * r + 0] = (r < rem_m && k < K)     ? A[(size_t) r * (size_t) K + (size_t) k]     : (float16_t) 0;
                d[2 * r + 1] = (r < rem_m && k + 1 < K) ? A[(size_t) r * (size_t) K + (size_t) k + 1] : (float16_t) 0;
            }
            if (rem_m > 16) {
                for (int r = 0; r < 16; ++r) {
                    const int mr = 16 + r;
                    d[32 + 2 * r + 0] = (mr < rem_m && k < K)     ? A[(size_t) mr * (size_t) K + (size_t) k]     : (float16_t) 0;
                    d[32 + 2 * r + 1] = (mr < rem_m && k + 1 < K) ? A[(size_t) mr * (size_t) K + (size_t) k + 1] : (float16_t) 0;
                }
            }
        }
    }
}

ORE_EYES_SME2
static inline void sme2_store_16(svfloat32_t v, float * Y_f32, float16_t * Y_f16,
                                 const float16_t * res_f16, const float * res_f32,
                                 svbool_t pn32, svbool_t pn16, int relu) __arm_streaming {
    if (relu) v = svmax_n_f32_x(pn32, v, 0.0f);
    if (res_f16) {
        const svfloat16_t rh = svld1_f16(pn16, res_f16);
        const svfloat16_t rz = svzip1_f16(rh, rh);
        v = svadd_f32_x(pn32, v, svcvt_f32_f16_x(pn32, rz));
    } else if (res_f32) {
        v = svadd_f32_x(pn32, v, svld1_f32(pn32, res_f32));
    }
    if (Y_f32) svst1_f32(pn32, Y_f32, v);
    if (Y_f16) {
        const svfloat16_t h = svcvt_f16_f32_x(pn32, v);
        svst1_f16(pn16, Y_f16, svuzp1_f16(h, h));
    }
}

ORE_EYES_SME2
static inline void sme2_store_32_full(svfloat32_t v0, svfloat32_t v1,
                                      float * Y_f32, float16_t * Y_f16,
                                      const float16_t * res_f16, const float * res_f32,
                                      int relu) __arm_streaming {
    const svbool_t pt32 = svptrue_b32();
    const svbool_t pt16 = svptrue_b16();
    if (relu) {
        v0 = svmax_n_f32_x(pt32, v0, 0.0f);
        v1 = svmax_n_f32_x(pt32, v1, 0.0f);
    }
    if (res_f16) {
        const svfloat16_t rh = svld1_f16(pt16, res_f16);
        v0 = svadd_f32_x(pt32, v0, svcvt_f32_f16_x(pt32, svzip1_f16(rh, rh)));
        v1 = svadd_f32_x(pt32, v1, svcvt_f32_f16_x(pt32, svzip2_f16(rh, rh)));
    } else if (res_f32) {
        v0 = svadd_f32_x(pt32, v0, svld1_f32(pt32, res_f32));
        v1 = svadd_f32_x(pt32, v1, svld1_f32(pt32, res_f32 + 16));
    }
    if (Y_f32) {
        svst1_f32(pt32, Y_f32, v0);
        svst1_f32(pt32, Y_f32 + 16, v1);
    }
    if (Y_f16) {
        svst1_f16(pt16, Y_f16, svcvt_f16_f32_x2(svcreate2_f32(v0, v1)));
    }
}

ORE_EYES_SME2
__arm_locally_streaming __arm_new("za")
void ore_eyes_sme2_gemm_f16(const uint16_t * A_u16, const uint16_t * Wp_u16, const float * b,
                            float * Y_f32, uint16_t * Y_f16_u16, int Y_row_stride,
                            int M, int N, int K, int Np, int Kp,
                            int relu, const uint16_t * res_f16_u16, int res_row_stride,
                            const float * res_f32, uint16_t * scratch_Ap_u16) {
    const float16_t * A_rowmaj   = (const float16_t *) A_u16;
    const float16_t * Wp         = (const float16_t *) Wp_u16;
    float16_t *       Y_f16      = (float16_t *) Y_f16_u16;
    const float16_t * res_f16    = (const float16_t *) res_f16_u16;
    float16_t *       scratch_Ap = (float16_t *) scratch_Ap_u16;

    const svbool_t    pt16 = svptrue_b16();
    const svbool_t    pt32 = svptrue_b32();
    const svfloat32_t vz   = svdup_f32(0.0f);

    for (int m0 = 0; m0 < M; m0 += 32) {
        const int rem_m = (M - m0 < 32) ? (M - m0) : 32;
        sme2_pack_a_f16_tile(A_rowmaj + (size_t) m0 * (size_t) K, scratch_Ap, rem_m, K, Kp);

        if (rem_m > 16) {
            const int         rem2     = rem_m - 16;
            const float16_t * bp_strip = Wp;
            int               n0       = 0;
            for (; n0 + 32 <= Np; n0 += 32) {
                svzero_za();
                const float16_t * ap = scratch_Ap;
                const float16_t * bp = bp_strip;
                int               k  = 0;
                for (; k + 4 <= Kp; k += 4) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap),      va1 = svld1_f16(pt16, ap + 32);
                    const svfloat16_t vb0 = svld1_f16(pt16, bp),      vb1 = svld1_f16(pt16, bp + 32);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, vb0);
                    svmopa_za32_f16_m(1, pt16, pt16, va0, vb1);
                    svmopa_za32_f16_m(2, pt16, pt16, va1, vb0);
                    svmopa_za32_f16_m(3, pt16, pt16, va1, vb1);
                    const svfloat16_t va2 = svld1_f16(pt16, ap + 64), va3 = svld1_f16(pt16, ap + 96);
                    const svfloat16_t vb2 = svld1_f16(pt16, bp + 64), vb3 = svld1_f16(pt16, bp + 96);
                    svmopa_za32_f16_m(0, pt16, pt16, va2, vb2);
                    svmopa_za32_f16_m(1, pt16, pt16, va2, vb3);
                    svmopa_za32_f16_m(2, pt16, pt16, va3, vb2);
                    svmopa_za32_f16_m(3, pt16, pt16, va3, vb3);
                    ap += 128; bp += 128;
                }
                for (; k < Kp; k += 2) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap), va1 = svld1_f16(pt16, ap + 32);
                    const svfloat16_t vb0 = svld1_f16(pt16, bp), vb1 = svld1_f16(pt16, bp + 32);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, vb0);
                    svmopa_za32_f16_m(1, pt16, pt16, va0, vb1);
                    svmopa_za32_f16_m(2, pt16, pt16, va1, vb0);
                    svmopa_za32_f16_m(3, pt16, pt16, va1, vb1);
                    ap += 64; bp += 64;
                }
                bp_strip += (size_t) 32 * (size_t) Kp;

                const svfloat32_t b0 = svld1_f32(pt32, b + n0);
                const svfloat32_t b1 = svld1_f32(pt32, b + n0 + 16);
                if (n0 + 32 <= N) {
                    for (int r = 0; r < 16; ++r) {
                        const int mr = m0 + r;
                        sme2_store_32_full(
                            svadd_f32_x(pt32, svread_hor_za32_f32_m(vz, pt32, 0, (uint32_t) r), b0),
                            svadd_f32_x(pt32, svread_hor_za32_f32_m(vz, pt32, 1, (uint32_t) r), b1),
                            Y_f32 ? Y_f32 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                            Y_f16 ? Y_f16 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                            res_f16 ? res_f16 + (size_t) mr * (size_t) res_row_stride + n0 : NULL,
                            res_f32 ? res_f32 + (size_t) mr * (size_t) res_row_stride + n0 : NULL, relu);
                    }
                    for (int r = 0; r < rem2; ++r) {
                        const int mr = m0 + 16 + r;
                        sme2_store_32_full(
                            svadd_f32_x(pt32, svread_hor_za32_f32_m(vz, pt32, 2, (uint32_t) r), b0),
                            svadd_f32_x(pt32, svread_hor_za32_f32_m(vz, pt32, 3, (uint32_t) r), b1),
                            Y_f32 ? Y_f32 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                            Y_f16 ? Y_f16 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                            res_f16 ? res_f16 + (size_t) mr * (size_t) res_row_stride + n0 : NULL,
                            res_f32 ? res_f32 + (size_t) mr * (size_t) res_row_stride + n0 : NULL, relu);
                    }
                } else {
                    const svbool_t p0_32 = svwhilelt_b32(n0, N),      p0_16 = svwhilelt_b16(n0, N);
                    const svbool_t p1_32 = svwhilelt_b32(n0 + 16, N), p1_16 = svwhilelt_b16(n0 + 16, N);
                    for (int r = 0; r < 16; ++r) {
                        const int mr = m0 + r;
                        sme2_store_16(svadd_f32_x(p0_32, svread_hor_za32_f32_m(vz, p0_32, 0, (uint32_t) r), b0),
                                      Y_f32 ? Y_f32 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                                      Y_f16 ? Y_f16 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                                      res_f16 ? res_f16 + (size_t) mr * (size_t) res_row_stride + n0 : NULL,
                                      res_f32 ? res_f32 + (size_t) mr * (size_t) res_row_stride + n0 : NULL,
                                      p0_32, p0_16, relu);
                        if (n0 + 16 < N) {
                            sme2_store_16(svadd_f32_x(p1_32, svread_hor_za32_f32_m(vz, p1_32, 1, (uint32_t) r), b1),
                                          Y_f32 ? Y_f32 + (size_t) mr * (size_t) Y_row_stride + n0 + 16 : NULL,
                                          Y_f16 ? Y_f16 + (size_t) mr * (size_t) Y_row_stride + n0 + 16 : NULL,
                                          res_f16 ? res_f16 + (size_t) mr * (size_t) res_row_stride + n0 + 16 : NULL,
                                          res_f32 ? res_f32 + (size_t) mr * (size_t) res_row_stride + n0 + 16 : NULL,
                                          p1_32, p1_16, relu);
                        }
                    }
                    for (int r = 0; r < rem2; ++r) {
                        const int mr = m0 + 16 + r;
                        sme2_store_16(svadd_f32_x(p0_32, svread_hor_za32_f32_m(vz, p0_32, 2, (uint32_t) r), b0),
                                      Y_f32 ? Y_f32 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                                      Y_f16 ? Y_f16 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                                      res_f16 ? res_f16 + (size_t) mr * (size_t) res_row_stride + n0 : NULL,
                                      res_f32 ? res_f32 + (size_t) mr * (size_t) res_row_stride + n0 : NULL,
                                      p0_32, p0_16, relu);
                        if (n0 + 16 < N) {
                            sme2_store_16(svadd_f32_x(p1_32, svread_hor_za32_f32_m(vz, p1_32, 3, (uint32_t) r), b1),
                                          Y_f32 ? Y_f32 + (size_t) mr * (size_t) Y_row_stride + n0 + 16 : NULL,
                                          Y_f16 ? Y_f16 + (size_t) mr * (size_t) Y_row_stride + n0 + 16 : NULL,
                                          res_f16 ? res_f16 + (size_t) mr * (size_t) res_row_stride + n0 + 16 : NULL,
                                          res_f32 ? res_f32 + (size_t) mr * (size_t) res_row_stride + n0 + 16 : NULL,
                                          p1_32, p1_16, relu);
                        }
                    }
                }
            }
            if (n0 < Np) {
                svzero_za();
                const float16_t * ap = scratch_Ap, * bp = bp_strip;
                for (int k = 0; k < Kp; k += 2) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap), va1 = svld1_f16(pt16, ap + 32);
                    const svfloat16_t vb0 = svld1_f16(pt16, bp);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, vb0);
                    svmopa_za32_f16_m(2, pt16, pt16, va1, vb0);
                    ap += 64; bp += 32;
                }
                const svbool_t    p0_32 = svwhilelt_b32(n0, N), p0_16 = svwhilelt_b16(n0, N);
                const svfloat32_t b0    = svld1_f32(p0_32, b + n0);
                for (int r = 0; r < 16; ++r) {
                    const int mr = m0 + r;
                    sme2_store_16(svadd_f32_x(p0_32, svread_hor_za32_f32_m(vz, p0_32, 0, (uint32_t) r), b0),
                                  Y_f32 ? Y_f32 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                                  Y_f16 ? Y_f16 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                                  res_f16 ? res_f16 + (size_t) mr * (size_t) res_row_stride + n0 : NULL,
                                  res_f32 ? res_f32 + (size_t) mr * (size_t) res_row_stride + n0 : NULL,
                                  p0_32, p0_16, relu);
                }
                for (int r = 0; r < rem2; ++r) {
                    const int mr = m0 + 16 + r;
                    sme2_store_16(svadd_f32_x(p0_32, svread_hor_za32_f32_m(vz, p0_32, 2, (uint32_t) r), b0),
                                  Y_f32 ? Y_f32 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                                  Y_f16 ? Y_f16 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                                  res_f16 ? res_f16 + (size_t) mr * (size_t) res_row_stride + n0 : NULL,
                                  res_f32 ? res_f32 + (size_t) mr * (size_t) res_row_stride + n0 : NULL,
                                  p0_32, p0_16, relu);
                }
            }
        } else {
            const float16_t * bp_strip = Wp;
            int               n0       = 0;
            for (; n0 + 64 <= Np; n0 += 64) {
                svzero_za();
                const float16_t * ap  = scratch_Ap;
                const float16_t * bp0 = bp_strip;
                const float16_t * bp1 = bp_strip + (size_t) 32 * (size_t) Kp;
                int               k   = 0;
                for (; k + 4 <= Kp; k += 4) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, svld1_f16(pt16, bp0));
                    svmopa_za32_f16_m(1, pt16, pt16, va0, svld1_f16(pt16, bp0 + 32));
                    svmopa_za32_f16_m(2, pt16, pt16, va0, svld1_f16(pt16, bp1));
                    svmopa_za32_f16_m(3, pt16, pt16, va0, svld1_f16(pt16, bp1 + 32));
                    const svfloat16_t va1 = svld1_f16(pt16, ap + 32);
                    svmopa_za32_f16_m(0, pt16, pt16, va1, svld1_f16(pt16, bp0 + 64));
                    svmopa_za32_f16_m(1, pt16, pt16, va1, svld1_f16(pt16, bp0 + 96));
                    svmopa_za32_f16_m(2, pt16, pt16, va1, svld1_f16(pt16, bp1 + 64));
                    svmopa_za32_f16_m(3, pt16, pt16, va1, svld1_f16(pt16, bp1 + 96));
                    ap += 64; bp0 += 128; bp1 += 128;
                }
                for (; k < Kp; k += 2) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, svld1_f16(pt16, bp0));
                    svmopa_za32_f16_m(1, pt16, pt16, va0, svld1_f16(pt16, bp0 + 32));
                    svmopa_za32_f16_m(2, pt16, pt16, va0, svld1_f16(pt16, bp1));
                    svmopa_za32_f16_m(3, pt16, pt16, va0, svld1_f16(pt16, bp1 + 32));
                    ap += 32; bp0 += 64; bp1 += 64;
                }
                bp_strip += (size_t) 64 * (size_t) Kp;
                const svfloat32_t b0 = svld1_f32(pt32, b + n0),      b1 = svld1_f32(pt32, b + n0 + 16);
                const svfloat32_t b2 = svld1_f32(pt32, b + n0 + 32), b3 = svld1_f32(pt32, b + n0 + 48);
                if (n0 + 64 <= N) {
                    for (int r = 0; r < rem_m; ++r) {
                        const int mr = m0 + r;
                        sme2_store_32_full(
                            svadd_f32_x(pt32, svread_hor_za32_f32_m(vz, pt32, 0, (uint32_t) r), b0),
                            svadd_f32_x(pt32, svread_hor_za32_f32_m(vz, pt32, 1, (uint32_t) r), b1),
                            Y_f32 ? Y_f32 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                            Y_f16 ? Y_f16 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                            res_f16 ? res_f16 + (size_t) mr * (size_t) res_row_stride + n0 : NULL,
                            res_f32 ? res_f32 + (size_t) mr * (size_t) res_row_stride + n0 : NULL, relu);
                        sme2_store_32_full(
                            svadd_f32_x(pt32, svread_hor_za32_f32_m(vz, pt32, 2, (uint32_t) r), b2),
                            svadd_f32_x(pt32, svread_hor_za32_f32_m(vz, pt32, 3, (uint32_t) r), b3),
                            Y_f32 ? Y_f32 + (size_t) mr * (size_t) Y_row_stride + n0 + 32 : NULL,
                            Y_f16 ? Y_f16 + (size_t) mr * (size_t) Y_row_stride + n0 + 32 : NULL,
                            res_f16 ? res_f16 + (size_t) mr * (size_t) res_row_stride + n0 + 32 : NULL,
                            res_f32 ? res_f32 + (size_t) mr * (size_t) res_row_stride + n0 + 32 : NULL, relu);
                    }
                } else {
                    for (int r = 0; r < rem_m; ++r) {
                        const int mr = m0 + r;
#define ORE_STQ(TIDX, OFF)                                                                              \
    do {                                                                                                \
        const int nn = n0 + (OFF);                                                                      \
        if (nn < N) {                                                                                   \
            const svbool_t    p32 = svwhilelt_b32(nn, N), p16 = svwhilelt_b16(nn, N);                   \
            const svfloat32_t vq  = svadd_f32_x(p32, svread_hor_za32_f32_m(vz, p32, TIDX, (uint32_t) r), svld1_f32(p32, b + nn)); \
            sme2_store_16(vq, Y_f32 ? Y_f32 + (size_t) mr * (size_t) Y_row_stride + nn : NULL,          \
                          Y_f16 ? Y_f16 + (size_t) mr * (size_t) Y_row_stride + nn : NULL,              \
                          res_f16 ? res_f16 + (size_t) mr * (size_t) res_row_stride + nn : NULL,        \
                          res_f32 ? res_f32 + (size_t) mr * (size_t) res_row_stride + nn : NULL,        \
                          p32, p16, relu);                                                              \
        }                                                                                               \
    } while (0)
                        ORE_STQ(0, 0); ORE_STQ(1, 16); ORE_STQ(2, 32); ORE_STQ(3, 48);
#undef ORE_STQ
                    }
                }
            }
            for (; n0 + 32 <= Np; n0 += 32) {
                svzero_za();
                const float16_t * ap = scratch_Ap, * bp = bp_strip;
                for (int k = 0; k < Kp; k += 2) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, svld1_f16(pt16, bp));
                    svmopa_za32_f16_m(1, pt16, pt16, va0, svld1_f16(pt16, bp + 32));
                    ap += 32; bp += 64;
                }
                bp_strip += (size_t) 32 * (size_t) Kp;
                const svfloat32_t b0 = svld1_f32(pt32, b + n0), b1 = svld1_f32(pt32, b + n0 + 16);
                for (int r = 0; r < rem_m; ++r) {
                    const int mr = m0 + r;
                    if (n0 + 32 <= N) {
                        sme2_store_32_full(
                            svadd_f32_x(pt32, svread_hor_za32_f32_m(vz, pt32, 0, (uint32_t) r), b0),
                            svadd_f32_x(pt32, svread_hor_za32_f32_m(vz, pt32, 1, (uint32_t) r), b1),
                            Y_f32 ? Y_f32 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                            Y_f16 ? Y_f16 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                            res_f16 ? res_f16 + (size_t) mr * (size_t) res_row_stride + n0 : NULL,
                            res_f32 ? res_f32 + (size_t) mr * (size_t) res_row_stride + n0 : NULL, relu);
                    } else {
                        const svbool_t p0_32 = svwhilelt_b32(n0, N), p0_16 = svwhilelt_b16(n0, N);
                        sme2_store_16(svadd_f32_x(p0_32, svread_hor_za32_f32_m(vz, p0_32, 0, (uint32_t) r), b0),
                                      Y_f32 ? Y_f32 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                                      Y_f16 ? Y_f16 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                                      res_f16 ? res_f16 + (size_t) mr * (size_t) res_row_stride + n0 : NULL,
                                      res_f32 ? res_f32 + (size_t) mr * (size_t) res_row_stride + n0 : NULL,
                                      p0_32, p0_16, relu);
                        if (n0 + 16 < N) {
                            const svbool_t p1_32 = svwhilelt_b32(n0 + 16, N), p1_16 = svwhilelt_b16(n0 + 16, N);
                            sme2_store_16(svadd_f32_x(p1_32, svread_hor_za32_f32_m(vz, p1_32, 1, (uint32_t) r), b1),
                                          Y_f32 ? Y_f32 + (size_t) mr * (size_t) Y_row_stride + n0 + 16 : NULL,
                                          Y_f16 ? Y_f16 + (size_t) mr * (size_t) Y_row_stride + n0 + 16 : NULL,
                                          res_f16 ? res_f16 + (size_t) mr * (size_t) res_row_stride + n0 + 16 : NULL,
                                          res_f32 ? res_f32 + (size_t) mr * (size_t) res_row_stride + n0 + 16 : NULL,
                                          p1_32, p1_16, relu);
                        }
                    }
                }
            }
            if (n0 < Np) {
                svzero_za();
                const float16_t * ap = scratch_Ap, * bp = bp_strip;
                for (int k = 0; k < Kp; k += 2) {
                    svmopa_za32_f16_m(0, pt16, pt16, svld1_f16(pt16, ap), svld1_f16(pt16, bp));
                    ap += 32; bp += 32;
                }
                const svbool_t    p0_32 = svwhilelt_b32(n0, N), p0_16 = svwhilelt_b16(n0, N);
                const svfloat32_t b0    = svld1_f32(p0_32, b + n0);
                for (int r = 0; r < rem_m; ++r) {
                    const int mr = m0 + r;
                    sme2_store_16(svadd_f32_x(p0_32, svread_hor_za32_f32_m(vz, p0_32, 0, (uint32_t) r), b0),
                                  Y_f32 ? Y_f32 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                                  Y_f16 ? Y_f16 + (size_t) mr * (size_t) Y_row_stride + n0 : NULL,
                                  res_f16 ? res_f16 + (size_t) mr * (size_t) res_row_stride + n0 : NULL,
                                  res_f32 ? res_f32 + (size_t) mr * (size_t) res_row_stride + n0 : NULL,
                                  p0_32, p0_16, relu);
                }
            }
        }
    }
}

ORE_EYES_SME2
__arm_locally_streaming __arm_new("za")
void ore_eyes_sme2_fused_block_f16(const uint16_t * y_dw_u16,
                                   const uint16_t * up_w_u16, const float * up_b,
                                   const uint16_t * dn_w_u16, const float * dn_b,
                                   const uint16_t * x_in_pad_u16, uint16_t * x_out_pad_u16,
                                   int H, int W, int C, int pad,
                                   uint16_t * scratch_u16) {
    const float16_t * y_dw      = (const float16_t *) y_dw_u16;
    const float16_t * up_w      = (const float16_t *) up_w_u16;
    const float16_t * dn_w      = (const float16_t *) dn_w_u16;
    const float16_t * x_in_pad  = (const float16_t *) x_in_pad_u16;
    float16_t *       x_out_pad = (float16_t *) x_out_pad_u16;
    float16_t *       scratch   = (float16_t *) scratch_u16;

    const int M    = H * W;
    const int Wp   = W + 2 * pad;
    const int C3   = 3 * C;
    const int Cp   = (C + 15) & ~15;
    const int C3p  = (C3 + 15) & ~15;
    const int K_up = (C + 1) & ~1;
    const int K_dn = (C3 + 1) & ~1;

    float16_t * y_packed   = scratch;
    float16_t * mid_packed = scratch + ((size_t) 32 * (size_t) K_up + 63u);
    mid_packed             = (float16_t *) (((uintptr_t) mid_packed + 127u) & ~(uintptr_t) 127u);

    const svbool_t    pt16 = svptrue_b16();
    const svbool_t    pt32 = svptrue_b32();
    const svfloat32_t vz   = svdup_f32(0.0f);

    for (int m0 = 0; m0 < M; m0 += 32) {
        const int rem_m = (M - m0 < 32) ? (M - m0) : 32;
        size_t    row_off[32];
        {
            int ho = m0 / W, wo = m0 - ho * W;
            for (int r = 0; r < rem_m; ++r) {
                row_off[r] = ((size_t) (ho + pad) * (size_t) Wp + (size_t) (wo + pad)) * (size_t) C;
                if (++wo == W) { wo = 0; ++ho; }
            }
        }
        sme2_pack_a_f16_tile(y_dw + (size_t) m0 * (size_t) C, y_packed, rem_m, C, K_up);

        if (rem_m > 16) {
            const float16_t * bp_strip = up_w;
            int               n0       = 0;
            for (; n0 + 32 <= C3p; n0 += 32) {
                const svfloat32_t b0 = svld1_f32(pt32, up_b + n0);
                const svfloat32_t b1 = svld1_f32(pt32, up_b + n0 + 16);
                for (int r = 0; r < 16; ++r) {
                    svwrite_hor_za32_f32_m(0, (uint32_t) r, pt32, b0);
                    svwrite_hor_za32_f32_m(1, (uint32_t) r, pt32, b1);
                    svwrite_hor_za32_f32_m(2, (uint32_t) r, pt32, b0);
                    svwrite_hor_za32_f32_m(3, (uint32_t) r, pt32, b1);
                }
                const float16_t * ap = y_packed, * bp = bp_strip;
                int               k  = 0;
                for (; k + 4 <= K_up; k += 4) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap),      va1 = svld1_f16(pt16, ap + 32);
                    const svfloat16_t vb0 = svld1_f16(pt16, bp),      vb1 = svld1_f16(pt16, bp + 32);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, vb0);
                    svmopa_za32_f16_m(1, pt16, pt16, va0, vb1);
                    svmopa_za32_f16_m(2, pt16, pt16, va1, vb0);
                    svmopa_za32_f16_m(3, pt16, pt16, va1, vb1);
                    const svfloat16_t va2 = svld1_f16(pt16, ap + 64), va3 = svld1_f16(pt16, ap + 96);
                    const svfloat16_t vb2 = svld1_f16(pt16, bp + 64), vb3 = svld1_f16(pt16, bp + 96);
                    svmopa_za32_f16_m(0, pt16, pt16, va2, vb2);
                    svmopa_za32_f16_m(1, pt16, pt16, va2, vb3);
                    svmopa_za32_f16_m(2, pt16, pt16, va3, vb2);
                    svmopa_za32_f16_m(3, pt16, pt16, va3, vb3);
                    ap += 128; bp += 128;
                }
                for (; k < K_up; k += 2) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap), va1 = svld1_f16(pt16, ap + 32);
                    const svfloat16_t vb0 = svld1_f16(pt16, bp), vb1 = svld1_f16(pt16, bp + 32);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, vb0);
                    svmopa_za32_f16_m(1, pt16, pt16, va0, vb1);
                    svmopa_za32_f16_m(2, pt16, pt16, va1, vb0);
                    svmopa_za32_f16_m(3, pt16, pt16, va1, vb1);
                    ap += 64; bp += 64;
                }
                bp_strip += (size_t) 32 * (size_t) K_up;
                if (n0 + 32 <= C3) {
                    for (int j = 0; j < 16; j += 2) {
                        float16_t * dst0 = mid_packed + (size_t) ((n0 + j) >> 1) * 64u;
                        const svfloat32_t v0 = svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 0, (uint32_t) j), 0.0f);
                        const svfloat32_t v1 = svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 0, (uint32_t) (j + 1)), 0.0f);
                        svst1_f16(pt16, dst0, svcvtnt_f16_f32_m(svcvt_f16_f32_x(pt32, v0), pt32, v1));
                        const svfloat32_t v2 = svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 2, (uint32_t) j), 0.0f);
                        const svfloat32_t v3 = svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 2, (uint32_t) (j + 1)), 0.0f);
                        svst1_f16(pt16, dst0 + 32, svcvtnt_f16_f32_m(svcvt_f16_f32_x(pt32, v2), pt32, v3));

                        float16_t * dst1 = mid_packed + (size_t) ((n0 + 16 + j) >> 1) * 64u;
                        const svfloat32_t u0 = svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 1, (uint32_t) j), 0.0f);
                        const svfloat32_t u1 = svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 1, (uint32_t) (j + 1)), 0.0f);
                        svst1_f16(pt16, dst1, svcvtnt_f16_f32_m(svcvt_f16_f32_x(pt32, u0), pt32, u1));
                        const svfloat32_t u2 = svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 3, (uint32_t) j), 0.0f);
                        const svfloat32_t u3 = svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 3, (uint32_t) (j + 1)), 0.0f);
                        svst1_f16(pt16, dst1 + 32, svcvtnt_f16_f32_m(svcvt_f16_f32_x(pt32, u2), pt32, u3));
                    }
                } else {
                    for (int j = 0; j < 16; j += 2) {
                        const int k_idx = n0 + j;
                        if (k_idx >= K_dn) break;
                        float16_t *       dst = mid_packed + (size_t) (k_idx >> 1) * 64u;
                        const svfloat32_t v0  = (k_idx < C3) ? svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 0, (uint32_t) j), 0.0f) : vz;
                        const svfloat32_t v1  = (k_idx + 1 < C3) ? svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 0, (uint32_t) (j + 1)), 0.0f) : vz;
                        svst1_f16(pt16, dst, svcvtnt_f16_f32_m(svcvt_f16_f32_x(pt32, v0), pt32, v1));
                        const svfloat32_t v2  = (k_idx < C3) ? svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 2, (uint32_t) j), 0.0f) : vz;
                        const svfloat32_t v3  = (k_idx + 1 < C3) ? svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 2, (uint32_t) (j + 1)), 0.0f) : vz;
                        svst1_f16(pt16, dst + 32, svcvtnt_f16_f32_m(svcvt_f16_f32_x(pt32, v2), pt32, v3));
                    }
                    for (int j = 0; j < 16; j += 2) {
                        const int k_idx = n0 + 16 + j;
                        if (k_idx >= K_dn) break;
                        float16_t *       dst = mid_packed + (size_t) (k_idx >> 1) * 64u;
                        const svfloat32_t v0  = (k_idx < C3) ? svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 1, (uint32_t) j), 0.0f) : vz;
                        const svfloat32_t v1  = (k_idx + 1 < C3) ? svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 1, (uint32_t) (j + 1)), 0.0f) : vz;
                        svst1_f16(pt16, dst, svcvtnt_f16_f32_m(svcvt_f16_f32_x(pt32, v0), pt32, v1));
                        const svfloat32_t v2  = (k_idx < C3) ? svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 3, (uint32_t) j), 0.0f) : vz;
                        const svfloat32_t v3  = (k_idx + 1 < C3) ? svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 3, (uint32_t) (j + 1)), 0.0f) : vz;
                        svst1_f16(pt16, dst + 32, svcvtnt_f16_f32_m(svcvt_f16_f32_x(pt32, v2), pt32, v3));
                    }
                }
            }
            if (n0 < C3p) {
                const svfloat32_t b0 = svld1_f32(pt32, up_b + n0);
                for (int r = 0; r < 16; ++r) {
                    svwrite_hor_za32_f32_m(0, (uint32_t) r, pt32, b0);
                    svwrite_hor_za32_f32_m(2, (uint32_t) r, pt32, b0);
                }
                const float16_t * ap = y_packed, * bp = bp_strip;
                for (int k = 0; k < K_up; k += 2) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap), va1 = svld1_f16(pt16, ap + 32);
                    const svfloat16_t vb0 = svld1_f16(pt16, bp);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, vb0);
                    svmopa_za32_f16_m(2, pt16, pt16, va1, vb0);
                    ap += 64; bp += 32;
                }
                for (int j = 0; j < 16; j += 2) {
                    const int k_idx = n0 + j;
                    if (k_idx >= K_dn) break;
                    float16_t *       dst = mid_packed + (size_t) (k_idx >> 1) * 64u;
                    const svfloat32_t v0  = (k_idx < C3) ? svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 0, (uint32_t) j), 0.0f) : vz;
                    const svfloat32_t v1  = (k_idx + 1 < C3) ? svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 0, (uint32_t) (j + 1)), 0.0f) : vz;
                    svst1_f16(pt16, dst, svcvtnt_f16_f32_m(svcvt_f16_f32_x(pt32, v0), pt32, v1));
                    const svfloat32_t v2  = (k_idx < C3) ? svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 2, (uint32_t) j), 0.0f) : vz;
                    const svfloat32_t v3  = (k_idx + 1 < C3) ? svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 2, (uint32_t) (j + 1)), 0.0f) : vz;
                    svst1_f16(pt16, dst + 32, svcvtnt_f16_f32_m(svcvt_f16_f32_x(pt32, v2), pt32, v3));
                }
            }

            bp_strip = dn_w;
            n0       = 0;
            for (; n0 + 32 <= Cp; n0 += 32) {
                svzero_za();
                const float16_t * ap = mid_packed, * bp = bp_strip;
                int               k  = 0;
                for (; k + 4 <= K_dn; k += 4) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap),      va1 = svld1_f16(pt16, ap + 32);
                    const svfloat16_t vb0 = svld1_f16(pt16, bp),      vb1 = svld1_f16(pt16, bp + 32);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, vb0);
                    svmopa_za32_f16_m(1, pt16, pt16, va0, vb1);
                    svmopa_za32_f16_m(2, pt16, pt16, va1, vb0);
                    svmopa_za32_f16_m(3, pt16, pt16, va1, vb1);
                    const svfloat16_t va2 = svld1_f16(pt16, ap + 64), va3 = svld1_f16(pt16, ap + 96);
                    const svfloat16_t vb2 = svld1_f16(pt16, bp + 64), vb3 = svld1_f16(pt16, bp + 96);
                    svmopa_za32_f16_m(0, pt16, pt16, va2, vb2);
                    svmopa_za32_f16_m(1, pt16, pt16, va2, vb3);
                    svmopa_za32_f16_m(2, pt16, pt16, va3, vb2);
                    svmopa_za32_f16_m(3, pt16, pt16, va3, vb3);
                    ap += 128; bp += 128;
                }
                for (; k < K_dn; k += 2) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap), va1 = svld1_f16(pt16, ap + 32);
                    const svfloat16_t vb0 = svld1_f16(pt16, bp), vb1 = svld1_f16(pt16, bp + 32);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, vb0);
                    svmopa_za32_f16_m(1, pt16, pt16, va0, vb1);
                    svmopa_za32_f16_m(2, pt16, pt16, va1, vb0);
                    svmopa_za32_f16_m(3, pt16, pt16, va1, vb1);
                    ap += 64; bp += 64;
                }
                bp_strip += (size_t) 32 * (size_t) K_dn;
                const svfloat32_t b0 = svld1_f32(pt32, dn_b + n0), b1 = svld1_f32(pt32, dn_b + n0 + 16);
                for (int r = 0; r < rem_m; ++r) {
                    const size_t      poff = row_off[r] + (size_t) n0;
                    const uint32_t    sl   = (uint32_t) (r & 15);
                    const svfloat32_t v0   = svadd_f32_x(pt32, (r < 16) ? svread_hor_za32_f32_m(vz, pt32, 0, sl) : svread_hor_za32_f32_m(vz, pt32, 2, sl), b0);
                    const svfloat32_t v1   = svadd_f32_x(pt32, (r < 16) ? svread_hor_za32_f32_m(vz, pt32, 1, sl) : svread_hor_za32_f32_m(vz, pt32, 3, sl), b1);
                    if (n0 + 32 <= C) {
                        sme2_store_32_full(v0, v1, NULL, x_out_pad + poff, x_in_pad + poff, NULL, 0);
                    } else {
                        const svbool_t p0_32 = svwhilelt_b32(n0, C), p0_16 = svwhilelt_b16(n0, C);
                        sme2_store_16(v0, NULL, x_out_pad + poff, x_in_pad + poff, NULL, p0_32, p0_16, 0);
                        if (n0 + 16 < C) {
                            const svbool_t p1_32 = svwhilelt_b32(n0 + 16, C), p1_16 = svwhilelt_b16(n0 + 16, C);
                            sme2_store_16(v1, NULL, x_out_pad + poff + 16, x_in_pad + poff + 16, NULL, p1_32, p1_16, 0);
                        }
                    }
                }
            }
            if (n0 < Cp) {
                svzero_za();
                const float16_t * ap = mid_packed, * bp = bp_strip;
                for (int k = 0; k < K_dn; k += 2) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap), va1 = svld1_f16(pt16, ap + 32);
                    const svfloat16_t vb0 = svld1_f16(pt16, bp);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, vb0);
                    svmopa_za32_f16_m(2, pt16, pt16, va1, vb0);
                    ap += 64; bp += 32;
                }
                const svbool_t    p0_32 = svwhilelt_b32(n0, C), p0_16 = svwhilelt_b16(n0, C);
                const svfloat32_t b0    = svld1_f32(p0_32, dn_b + n0);
                for (int r = 0; r < rem_m; ++r) {
                    const size_t      poff = row_off[r] + (size_t) n0;
                    const uint32_t    sl   = (uint32_t) (r & 15);
                    const svfloat32_t v0   = svadd_f32_x(p0_32, (r < 16) ? svread_hor_za32_f32_m(vz, p0_32, 0, sl) : svread_hor_za32_f32_m(vz, p0_32, 2, sl), b0);
                    sme2_store_16(v0, NULL, x_out_pad + poff, x_in_pad + poff, NULL, p0_32, p0_16, 0);
                }
            }
        } else {
            const float16_t * bp_strip = up_w;
            int               n0       = 0;
            for (; n0 + 64 <= C3p; n0 += 64) {
                const svfloat32_t b0 = svld1_f32(pt32, up_b + n0),      b1 = svld1_f32(pt32, up_b + n0 + 16);
                const svfloat32_t b2 = svld1_f32(pt32, up_b + n0 + 32), b3 = svld1_f32(pt32, up_b + n0 + 48);
                for (int r = 0; r < rem_m; ++r) {
                    svwrite_hor_za32_f32_m(0, (uint32_t) r, pt32, b0);
                    svwrite_hor_za32_f32_m(1, (uint32_t) r, pt32, b1);
                    svwrite_hor_za32_f32_m(2, (uint32_t) r, pt32, b2);
                    svwrite_hor_za32_f32_m(3, (uint32_t) r, pt32, b3);
                }
                const float16_t * ap = y_packed, * bp0 = bp_strip, * bp1 = bp_strip + (size_t) 32 * (size_t) K_up;
                int               k  = 0;
                for (; k + 4 <= K_up; k += 4) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, svld1_f16(pt16, bp0));
                    svmopa_za32_f16_m(1, pt16, pt16, va0, svld1_f16(pt16, bp0 + 32));
                    svmopa_za32_f16_m(2, pt16, pt16, va0, svld1_f16(pt16, bp1));
                    svmopa_za32_f16_m(3, pt16, pt16, va0, svld1_f16(pt16, bp1 + 32));
                    const svfloat16_t va1 = svld1_f16(pt16, ap + 32);
                    svmopa_za32_f16_m(0, pt16, pt16, va1, svld1_f16(pt16, bp0 + 64));
                    svmopa_za32_f16_m(1, pt16, pt16, va1, svld1_f16(pt16, bp0 + 96));
                    svmopa_za32_f16_m(2, pt16, pt16, va1, svld1_f16(pt16, bp1 + 64));
                    svmopa_za32_f16_m(3, pt16, pt16, va1, svld1_f16(pt16, bp1 + 96));
                    ap += 64; bp0 += 128; bp1 += 128;
                }
                for (; k < K_up; k += 2) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, svld1_f16(pt16, bp0));
                    svmopa_za32_f16_m(1, pt16, pt16, va0, svld1_f16(pt16, bp0 + 32));
                    svmopa_za32_f16_m(2, pt16, pt16, va0, svld1_f16(pt16, bp1));
                    svmopa_za32_f16_m(3, pt16, pt16, va0, svld1_f16(pt16, bp1 + 32));
                    ap += 32; bp0 += 64; bp1 += 64;
                }
                bp_strip += (size_t) 64 * (size_t) K_up;
#define ORE_VPACK_TILE(TIDX, OFF)                                                                                       \
    do {                                                                                                                \
        for (int j = 0; j < 16; j += 2) {                                                                               \
            const int k_idx = n0 + (OFF) + j;                                                                           \
            if (k_idx >= K_dn) break;                                                                                   \
            const svfloat32_t v0 = (k_idx < C3) ? svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, TIDX, (uint32_t) j), 0.0f) : vz; \
            const svfloat32_t v1 = (k_idx + 1 < C3) ? svmax_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, TIDX, (uint32_t) (j + 1)), 0.0f) : vz; \
            svst1_f16(pt16, mid_packed + (size_t) (k_idx >> 1) * 32u, svcvtnt_f16_f32_m(svcvt_f16_f32_x(pt32, v0), pt32, v1)); \
        }                                                                                                               \
    } while (0)
                ORE_VPACK_TILE(0, 0); ORE_VPACK_TILE(1, 16); ORE_VPACK_TILE(2, 32); ORE_VPACK_TILE(3, 48);
#undef ORE_VPACK_TILE
            }
            for (; n0 + 32 <= C3p; n0 += 32) {
                svzero_za();
                const float16_t * ap = y_packed, * bp = bp_strip;
                for (int k = 0; k < K_up; k += 2) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, svld1_f16(pt16, bp));
                    svmopa_za32_f16_m(1, pt16, pt16, va0, svld1_f16(pt16, bp + 32));
                    ap += 32; bp += 64;
                }
                bp_strip += (size_t) 32 * (size_t) K_up;
                for (int j = 0; j < 16; j += 2) {
                    int k_idx = n0 + j;
                    if (k_idx < K_dn) {
                        const float b_a = (k_idx < C3) ? up_b[k_idx] : 0.0f;
                        const float b_b = (k_idx + 1 < C3) ? up_b[k_idx + 1] : 0.0f;
                        const svfloat32_t v0 = svmax_n_f32_x(pt32, svadd_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 0, (uint32_t) j), b_a), 0.0f);
                        const svfloat32_t v1 = (k_idx + 1 < C3) ? svmax_n_f32_x(pt32, svadd_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 0, (uint32_t) (j + 1)), b_b), 0.0f) : vz;
                        svst1_f16(pt16, mid_packed + (size_t) (k_idx >> 1) * 32u, svtrn1_f16(svcvt_f16_f32_x(pt32, v0), svcvt_f16_f32_x(pt32, v1)));
                    }
                    k_idx = n0 + 16 + j;
                    if (k_idx < K_dn) {
                        const float b_a = (k_idx < C3) ? up_b[k_idx] : 0.0f;
                        const float b_b = (k_idx + 1 < C3) ? up_b[k_idx + 1] : 0.0f;
                        const svfloat32_t v0 = svmax_n_f32_x(pt32, svadd_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 1, (uint32_t) j), b_a), 0.0f);
                        const svfloat32_t v1 = (k_idx + 1 < C3) ? svmax_n_f32_x(pt32, svadd_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 1, (uint32_t) (j + 1)), b_b), 0.0f) : vz;
                        svst1_f16(pt16, mid_packed + (size_t) (k_idx >> 1) * 32u, svtrn1_f16(svcvt_f16_f32_x(pt32, v0), svcvt_f16_f32_x(pt32, v1)));
                    }
                }
            }
            if (n0 < C3p) {
                svzero_za();
                const float16_t * ap = y_packed, * bp = bp_strip;
                for (int k = 0; k < K_up; k += 2) {
                    svmopa_za32_f16_m(0, pt16, pt16, svld1_f16(pt16, ap), svld1_f16(pt16, bp));
                    ap += 32; bp += 32;
                }
                for (int j = 0; j < 16; j += 2) {
                    const int k_idx = n0 + j;
                    if (k_idx >= K_dn) break;
                    const float b_a = (k_idx < C3) ? up_b[k_idx] : 0.0f;
                    const float b_b = (k_idx + 1 < C3) ? up_b[k_idx + 1] : 0.0f;
                    const svfloat32_t v0 = svmax_n_f32_x(pt32, svadd_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 0, (uint32_t) j), b_a), 0.0f);
                    const svfloat32_t v1 = (k_idx + 1 < C3) ? svmax_n_f32_x(pt32, svadd_n_f32_x(pt32, svread_ver_za32_f32_m(vz, pt32, 0, (uint32_t) (j + 1)), b_b), 0.0f) : vz;
                    svst1_f16(pt16, mid_packed + (size_t) (k_idx >> 1) * 32u, svtrn1_f16(svcvt_f16_f32_x(pt32, v0), svcvt_f16_f32_x(pt32, v1)));
                }
            }

            bp_strip = dn_w;
            n0       = 0;
            for (; n0 + 64 <= Cp; n0 += 64) {
                svzero_za();
                const float16_t * ap = mid_packed, * bp0 = bp_strip, * bp1 = bp_strip + (size_t) 32 * (size_t) K_dn;
                for (int k = 0; k < K_dn; k += 2) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, svld1_f16(pt16, bp0));
                    svmopa_za32_f16_m(1, pt16, pt16, va0, svld1_f16(pt16, bp0 + 32));
                    svmopa_za32_f16_m(2, pt16, pt16, va0, svld1_f16(pt16, bp1));
                    svmopa_za32_f16_m(3, pt16, pt16, va0, svld1_f16(pt16, bp1 + 32));
                    ap += 32; bp0 += 64; bp1 += 64;
                }
                bp_strip += (size_t) 64 * (size_t) K_dn;
                const svfloat32_t b0 = svld1_f32(pt32, dn_b + n0),      b1 = svld1_f32(pt32, dn_b + n0 + 16);
                const svfloat32_t b2 = svld1_f32(pt32, dn_b + n0 + 32), b3 = svld1_f32(pt32, dn_b + n0 + 48);
                for (int r = 0; r < rem_m; ++r) {
                    const size_t poff = row_off[r] + (size_t) n0;
                    if (n0 + 64 <= C) {
                        sme2_store_32_full(
                            svadd_f32_x(pt32, svread_hor_za32_f32_m(vz, pt32, 0, (uint32_t) r), b0),
                            svadd_f32_x(pt32, svread_hor_za32_f32_m(vz, pt32, 1, (uint32_t) r), b1),
                            NULL, x_out_pad + poff, x_in_pad + poff, NULL, 0);
                        sme2_store_32_full(
                            svadd_f32_x(pt32, svread_hor_za32_f32_m(vz, pt32, 2, (uint32_t) r), b2),
                            svadd_f32_x(pt32, svread_hor_za32_f32_m(vz, pt32, 3, (uint32_t) r), b3),
                            NULL, x_out_pad + poff + 32, x_in_pad + poff + 32, NULL, 0);
                    } else {
#define ORE_FSTQ(TIDX, OFF)                                                                                     \
    do {                                                                                                        \
        const int nn = n0 + (OFF);                                                                              \
        if (nn < C) {                                                                                           \
            const svbool_t    p32 = svwhilelt_b32(nn, C), p16 = svwhilelt_b16(nn, C);                           \
            const svfloat32_t vq  = svadd_f32_x(p32, svread_hor_za32_f32_m(vz, p32, TIDX, (uint32_t) r), svld1_f32(p32, dn_b + nn)); \
            sme2_store_16(vq, NULL, x_out_pad + poff + (OFF), x_in_pad + poff + (OFF), NULL, p32, p16, 0);      \
        }                                                                                                       \
    } while (0)
                        ORE_FSTQ(0, 0); ORE_FSTQ(1, 16); ORE_FSTQ(2, 32); ORE_FSTQ(3, 48);
#undef ORE_FSTQ
                    }
                }
            }
            for (; n0 + 32 <= Cp; n0 += 32) {
                svzero_za();
                const float16_t * ap = mid_packed, * bp = bp_strip;
                for (int k = 0; k < K_dn; k += 2) {
                    const svfloat16_t va0 = svld1_f16(pt16, ap);
                    svmopa_za32_f16_m(0, pt16, pt16, va0, svld1_f16(pt16, bp));
                    svmopa_za32_f16_m(1, pt16, pt16, va0, svld1_f16(pt16, bp + 32));
                    ap += 32; bp += 64;
                }
                bp_strip += (size_t) 32 * (size_t) K_dn;
                const svfloat32_t b0 = svld1_f32(pt32, dn_b + n0), b1 = svld1_f32(pt32, dn_b + n0 + 16);
                for (int r = 0; r < rem_m; ++r) {
                    const size_t poff = row_off[r] + (size_t) n0;
                    if (n0 + 32 <= C) {
                        sme2_store_32_full(
                            svadd_f32_x(pt32, svread_hor_za32_f32_m(vz, pt32, 0, (uint32_t) r), b0),
                            svadd_f32_x(pt32, svread_hor_za32_f32_m(vz, pt32, 1, (uint32_t) r), b1),
                            NULL, x_out_pad + poff, x_in_pad + poff, NULL, 0);
                    } else {
                        const svbool_t p0_32 = svwhilelt_b32(n0, C), p0_16 = svwhilelt_b16(n0, C);
                        sme2_store_16(svadd_f32_x(p0_32, svread_hor_za32_f32_m(vz, p0_32, 0, (uint32_t) r), b0),
                                      NULL, x_out_pad + poff, x_in_pad + poff, NULL, p0_32, p0_16, 0);
                        if (n0 + 16 < C) {
                            const svbool_t p1_32 = svwhilelt_b32(n0 + 16, C), p1_16 = svwhilelt_b16(n0 + 16, C);
                            sme2_store_16(svadd_f32_x(p1_32, svread_hor_za32_f32_m(vz, p1_32, 1, (uint32_t) r), b1),
                                          NULL, x_out_pad + poff + 16, x_in_pad + poff + 16, NULL, p1_32, p1_16, 0);
                        }
                    }
                }
            }
            if (n0 < Cp) {
                svzero_za();
                const float16_t * ap = mid_packed, * bp = bp_strip;
                for (int k = 0; k < K_dn; k += 2) {
                    svmopa_za32_f16_m(0, pt16, pt16, svld1_f16(pt16, ap), svld1_f16(pt16, bp));
                    ap += 32; bp += 32;
                }
                const svbool_t    p0_32 = svwhilelt_b32(n0, C), p0_16 = svwhilelt_b16(n0, C);
                const svfloat32_t b0    = svld1_f32(p0_32, dn_b + n0);
                for (int r = 0; r < rem_m; ++r) {
                    const size_t poff = row_off[r] + (size_t) n0;
                    sme2_store_16(svadd_f32_x(p0_32, svread_hor_za32_f32_m(vz, p0_32, 0, (uint32_t) r), b0),
                                  NULL, x_out_pad + poff, x_in_pad + poff, NULL, p0_32, p0_16, 0);
                }
            }
        }
    }
}

ORE_EYES_FP16
void ore_eyes_sme2_fused_tblock_s8g32(const float * y_dw_f32,
                                      const uint8_t * up_s8g32, const float * up_b,
                                      const uint8_t * dn_s8g32, const float * dn_b,
                                      float * out_f32,
                                      int M, int D, int Dp, int D3p, int Kp_up, int Kp_dn,
                                      uint16_t * scratch_Ap, uint16_t * scratch_midp, uint16_t * scratch_Bp) {
    ore_eyes_neon_f32_to_f16(y_dw_f32, scratch_midp, M * D);

    const uint8_t * wp      = up_s8g32;
    const size_t    sb_up32 = ore_eyes_s8g32_strip_bytes(32, Kp_up);
    uint16_t *      bp      = scratch_Bp;
    for (int n0 = 0; n0 < D3p; n0 += 32) {
        const int nr = (n0 + 32 <= D3p) ? 32 : 16;
        ore_eyes_neon_unpack_s8g32_strip(wp, bp, nr, Kp_up);
        wp += (nr == 32) ? sb_up32 : ore_eyes_s8g32_strip_bytes(16, Kp_up);
        bp += (size_t) nr * (size_t) Kp_up;
    }
    uint16_t * mid_f16 = scratch_midp + (size_t) 32 * (size_t) D;
    ore_eyes_sme2_gemm_f16(scratch_midp, scratch_Bp, up_b, NULL, mid_f16, 3 * D,
                           M, 3 * D, D, D3p, Kp_up, 1, NULL, 0, NULL, scratch_Ap);

    wp = dn_s8g32;
    const size_t sb_dn32 = ore_eyes_s8g32_strip_bytes(32, Kp_dn);
    bp = scratch_Bp;
    for (int n0 = 0; n0 < Dp; n0 += 32) {
        const int nr = (n0 + 32 <= Dp) ? 32 : 16;
        ore_eyes_neon_unpack_s8g32_strip(wp, bp, nr, Kp_dn);
        wp += (nr == 32) ? sb_dn32 : ore_eyes_s8g32_strip_bytes(16, Kp_dn);
        bp += (size_t) nr * (size_t) Kp_dn;
    }
    ore_eyes_sme2_gemm_f16(mid_f16, scratch_Bp, dn_b, out_f32, NULL, D,
                           M, D, 3 * D, Dp, Kp_dn, 0, NULL, 0, NULL, scratch_Ap);
}

void ore_eyes_sme2_pack_w_f32(const float * src, float * dst, int N, int K, int Np) {
    int n = 0;
    for (; n + 32 <= Np; n += 32) {
        for (int k = 0; k < K; ++k) {
            for (int r = 0; r < 32; ++r) {
                const int rn = n + r;
                *dst++ = (rn < N) ? src[(size_t) rn * (size_t) K + (size_t) k] : 0.0f;
            }
        }
    }
    if (n < Np) {
        for (int k = 0; k < K; ++k) {
            for (int r = 0; r < 16; ++r) {
                const int rn = n + r;
                *dst++ = (rn < N) ? src[(size_t) rn * (size_t) K + (size_t) k] : 0.0f;
            }
        }
    }
}

ORE_EYES_SME2
__arm_locally_streaming __arm_new("za")
void ore_eyes_sme2_gemm_f32(const float * A_rowmaj, const float * Wp, const float * b,
                            float * Y_f32, int M, int N, int K, int Np,
                            int relu, const float * res_f32, float * scratch_Ap) {
    const svbool_t    pt = svptrue_b32();
    const svfloat32_t vz = svdup_f32(0.0f);
    for (int m0 = 0; m0 < M; m0 += 32) {
        const int rem_m  = (M - m0 < 32) ? (M - m0) : 32;
        const int stride = (rem_m > 16) ? 32 : 16;
        for (int k0 = 0; k0 < K; k0 += 16) {
            const svbool_t pk = svwhilelt_b32(k0, K);
            svzero_za();
            const int r1 = rem_m < 16 ? rem_m : 16;
            for (int r = 0; r < r1; ++r)
                svld1_hor_za32(0, (uint32_t) r, pk, A_rowmaj + (size_t) (m0 + r) * (size_t) K + k0);
            for (int r = 16; r < rem_m; ++r)
                svld1_hor_za32(1, (uint32_t) (r - 16), pk, A_rowmaj + (size_t) (m0 + r) * (size_t) K + k0);
            const int jlim = (K - k0 < 16) ? (K - k0) : 16;
            for (int j = 0; j < jlim; ++j) {
                float * dst = scratch_Ap + (size_t) (k0 + j) * (size_t) stride;
                svst1_ver_za32(0, (uint32_t) j, pt, dst);
                if (rem_m > 16) svst1_ver_za32(1, (uint32_t) j, pt, dst + 16);
            }
        }
        const float * bp_strip = Wp;
        int           n0       = 0;
        for (; n0 + 32 <= Np; n0 += 32) {
            svzero_za();
            const float * ap = scratch_Ap, * bp = bp_strip;
            if (rem_m > 16) {
                for (int k = 0; k < K; ++k) {
                    const svfloat32_t va0 = svld1_f32(pt, ap), va1 = svld1_f32(pt, ap + 16);
                    const svfloat32_t vb0 = svld1_f32(pt, bp), vb1 = svld1_f32(pt, bp + 16);
                    svmopa_za32_f32_m(0, pt, pt, va0, vb0);
                    svmopa_za32_f32_m(1, pt, pt, va0, vb1);
                    svmopa_za32_f32_m(2, pt, pt, va1, vb0);
                    svmopa_za32_f32_m(3, pt, pt, va1, vb1);
                    ap += 32; bp += 32;
                }
            } else {
                for (int k = 0; k < K; ++k) {
                    const svfloat32_t va0 = svld1_f32(pt, ap);
                    svmopa_za32_f32_m(0, pt, pt, va0, svld1_f32(pt, bp));
                    svmopa_za32_f32_m(1, pt, pt, va0, svld1_f32(pt, bp + 16));
                    ap += 16; bp += 32;
                }
            }
            bp_strip += (size_t) 32 * (size_t) K;
            const svbool_t    p0 = svwhilelt_b32(n0, N), p1 = svwhilelt_b32(n0 + 16, N);
            const svfloat32_t b0 = svld1_f32(p0, b + n0), b1 = svld1_f32(p1, b + n0 + 16);
            for (int r = 0; r < rem_m; ++r) {
                const int      mr = m0 + r;
                const uint32_t sl = (uint32_t) (r & 15);
                svfloat32_t v0 = svadd_f32_x(p0, (r < 16) ? svread_hor_za32_f32_m(vz, p0, 0, sl) : svread_hor_za32_f32_m(vz, p0, 2, sl), b0);
                svfloat32_t v1 = svadd_f32_x(p1, (r < 16) ? svread_hor_za32_f32_m(vz, p1, 1, sl) : svread_hor_za32_f32_m(vz, p1, 3, sl), b1);
                if (relu) { v0 = svmax_n_f32_x(p0, v0, 0.0f); v1 = svmax_n_f32_x(p1, v1, 0.0f); }
                if (res_f32) {
                    v0 = svadd_f32_x(p0, v0, svld1_f32(p0, res_f32 + (size_t) mr * (size_t) N + n0));
                    if (n0 + 16 < N) v1 = svadd_f32_x(p1, v1, svld1_f32(p1, res_f32 + (size_t) mr * (size_t) N + n0 + 16));
                }
                svst1_f32(p0, Y_f32 + (size_t) mr * (size_t) N + n0, v0);
                if (n0 + 16 < N) svst1_f32(p1, Y_f32 + (size_t) mr * (size_t) N + n0 + 16, v1);
            }
        }
        if (n0 < Np) {
            svzero_za();
            const float * ap = scratch_Ap, * bp = bp_strip;
            for (int k = 0; k < K; ++k) {
                const svfloat32_t va0 = svld1_f32(pt, ap), vb0 = svld1_f32(pt, bp);
                svmopa_za32_f32_m(0, pt, pt, va0, vb0);
                if (rem_m > 16) svmopa_za32_f32_m(2, pt, pt, svld1_f32(pt, ap + 16), vb0);
                ap += stride; bp += 16;
            }
            const svbool_t    p0 = svwhilelt_b32(n0, N);
            const svfloat32_t b0 = svld1_f32(p0, b + n0);
            for (int r = 0; r < rem_m; ++r) {
                const int      mr = m0 + r;
                const uint32_t sl = (uint32_t) (r & 15);
                svfloat32_t    v0 = svadd_f32_x(p0, (r < 16) ? svread_hor_za32_f32_m(vz, p0, 0, sl) : svread_hor_za32_f32_m(vz, p0, 2, sl), b0);
                if (relu) v0 = svmax_n_f32_x(p0, v0, 0.0f);
                if (res_f32) v0 = svadd_f32_x(p0, v0, svld1_f32(p0, res_f32 + (size_t) mr * (size_t) N + n0));
                svst1_f32(p0, Y_f32 + (size_t) mr * (size_t) N + n0, v0);
            }
        }
    }
}

#endif  // ORE_EYES_HAS_SME2
