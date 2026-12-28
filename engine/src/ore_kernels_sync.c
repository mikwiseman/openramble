#include "ore_sync_internal.h"

// ---- x86-64 AVX2 + FMA fast path (function target attribute, no file flags) -

#if ORE_SYNC_HAVE_AVX2
#include <immintrin.h>
#define ORE_SYNC_AVX2 __attribute__((target("avx2,fma")))

ORE_SYNC_AVX2
static float dot_f32_avx2(const float * a, const float * b, int n) {
    __m256 acc0 = _mm256_setzero_ps();
    __m256 acc1 = _mm256_setzero_ps();
    int    i    = 0;
    for (; i + 16 <= n; i += 16) {
        acc0 = _mm256_fmadd_ps(_mm256_loadu_ps(a + i),     _mm256_loadu_ps(b + i),     acc0);
        acc1 = _mm256_fmadd_ps(_mm256_loadu_ps(a + i + 8), _mm256_loadu_ps(b + i + 8), acc1);
    }
    acc0 = _mm256_add_ps(acc0, acc1);
    for (; i + 8 <= n; i += 8) {
        acc0 = _mm256_fmadd_ps(_mm256_loadu_ps(a + i), _mm256_loadu_ps(b + i), acc0);
    }
    __m128 lo = _mm256_castps256_ps128(acc0);
    __m128 hi = _mm256_extractf128_ps(acc0, 1);
    __m128 s  = _mm_add_ps(lo, hi);
    s         = _mm_add_ps(s, _mm_movehl_ps(s, s));
    s         = _mm_add_ss(s, _mm_shuffle_ps(s, s, 1));
    float sum = _mm_cvtss_f32(s);
    for (; i < n; ++i) sum += a[i] * b[i];
    return sum;
}

ORE_SYNC_AVX2
static void matvec_add_avx2(const float * W, const float * x, const float * bias,
                            float * y, int out_dim, int in_dim) {
    for (int r = 0; r < out_dim; ++r) {
        const float s = dot_f32_avx2(W + (size_t) r * (size_t) in_dim, x, in_dim);
        y[r]          = bias ? (s + bias[r]) : s;
    }
}

ORE_SYNC_AVX2
static void rmsnorm_avx2(const float * x, const float * g, float * y, int n) {
    const float ss   = dot_f32_avx2(x, x, n);
    const float inv  = 1.0f / sqrtf(ss / (float) n + 1e-5f);
    __m256      vinv = _mm256_set1_ps(inv);
    int         i    = 0;
    for (; i + 8 <= n; i += 8) {
        __m256 vx = _mm256_loadu_ps(x + i);
        __m256 vg = _mm256_loadu_ps(g + i);
        _mm256_storeu_ps(y + i, _mm256_mul_ps(_mm256_mul_ps(vx, vinv), vg));
    }
    for (; i < n; ++i) y[i] = x[i] * inv * g[i];
}

const sync_kernels ore_sync_kernels_avx2 = {
    "avx2",
    dot_f32_avx2,
    matvec_add_avx2,
    rmsnorm_avx2,
};
#endif
