// ore_mine.c - Personal lip-reading adaptation ("ORMINE01" form, "ORMSUM01" sums).
//
// Portable C11 with zero external libraries; passes engine/scripts/check-symbols.sh.
// Optional NEON fast paths on ARM64 produce answers matching generic C within 1e-5.
#include "ore_mine.h"
#include "ore_eyes_internal.h"
#include "ore_internal.h"

#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__aarch64__) || defined(_M_ARM64)
#include <arm_neon.h>
#define ORE_MINE_HAS_NEON 1
#else
#define ORE_MINE_HAS_NEON 0
#endif

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

#define ORMINE_HEADER_BYTES 128u
#define ORMSUM_HEADER_BYTES 64u
#define ORMINE_ALIGN        64u
#define ORMINE_MAX_D        1024u
#define ORMINE_MAX_K        512u
#define ORMINE_MAX_SRC_DIM  4096u

#define ORMSUM_FLAG_HAS_VAL    (1u << 0)
#define ORMSUM_FLAG_IS_WHISPER (1u << 1)
#define ORMSUM_FLAG_T_F32      (1u << 2)

static ore_atomic_i32 g_mine_kernel_mode = ORE_MINE_KERNEL_AUTO;
static ore_atomic_i32 g_mine_tmp_seq     = 0;

static int mine_next_seq(void) {
#if defined(_MSC_VER)
    return (int) _InterlockedIncrement(&g_mine_tmp_seq);
#else
    return __atomic_add_fetch(&g_mine_tmp_seq, 1, __ATOMIC_RELAXED);
#endif
}

static int mine_use_neon(void) {
#if ORE_MINE_HAS_NEON
    const int mode = ore_atomic_load_i32(&g_mine_kernel_mode);
    return mode != ORE_MINE_KERNEL_GENERIC;
#else
    return 0;
#endif
}

void ore_mine_set_kernel_mode(int mode) {
    if (mode != ORE_MINE_KERNEL_AUTO && mode != ORE_MINE_KERNEL_GENERIC && mode != ORE_MINE_KERNEL_NEON) {
        mode = ORE_MINE_KERNEL_AUTO;
    }
    ore_atomic_store_i32(&g_mine_kernel_mode, mode);
}

const char * ore_mine_kernel_name(void) { return mine_use_neon() ? "neon" : "generic"; }

ORE_INLINE uint32_t mine_rd32(const uint8_t * p) {
    uint32_t v;
    memcpy(&v, p, 4);
    return v;
}
ORE_INLINE int32_t mine_rdi32(const uint8_t * p) {
    int32_t v;
    memcpy(&v, p, 4);
    return v;
}
ORE_INLINE uint64_t mine_rd64(const uint8_t * p) {
    uint64_t v;
    memcpy(&v, p, 8);
    return v;
}
ORE_INLINE float mine_rdf32(const uint8_t * p) {
    float v;
    memcpy(&v, p, 4);
    return v;
}
ORE_INLINE double mine_rdf64(const uint8_t * p) {
    double v;
    memcpy(&v, p, 8);
    return v;
}
ORE_INLINE void mine_wr32(uint8_t * p, uint32_t v) { memcpy(p, &v, 4); }
ORE_INLINE void mine_wri32(uint8_t * p, int32_t v) { memcpy(p, &v, 4); }
ORE_INLINE void mine_wr64(uint8_t * p, uint64_t v) { memcpy(p, &v, 8); }
ORE_INLINE void mine_wrf32(uint8_t * p, float v) { memcpy(p, &v, 4); }
ORE_INLINE void mine_wrf64(uint8_t * p, double v) { memcpy(p, &v, 8); }

ORE_INLINE uint64_t mine_align64(uint64_t n) {
    return (n + (ORMINE_ALIGN - 1u)) & ~(uint64_t) (ORMINE_ALIGN - 1u);
}

ORE_INLINE size_t mine_tri_count(int n) { return ((size_t) n * (size_t) (n + 1)) / 2u; }

// Row `i` in upper-triangular packed storage (i <= j < n):
// offset(i) = i * n - i * (i - 1) / 2, element(i, j) = offset(i) + (j - i).
ORE_INLINE size_t mine_tri_row_off(int i, int n) {
    return (size_t) i * (size_t) n - ((size_t) i * (size_t) (i - 1)) / 2u;
}

// IEEE 802.3 CRC32 (matches ore_hints.c, zero external dependencies).
static uint32_t mine_crc32(const uint8_t * data, size_t len) {
    static const uint32_t tbl[16] = {
        0x00000000u, 0x1db71064u, 0x3b6e20c8u, 0x26d930acu,
        0x76dc4190u, 0x6b6b51f4u, 0x4db26158u, 0x5005713cu,
        0xedb88320u, 0xf00f9344u, 0xd6d6a3e8u, 0xcb61b38cu,
        0x9b64c2b0u, 0x86d3d2d4u, 0xa00ae278u, 0xbdbdf21cu,
    };
    uint32_t crc = 0xffffffffu;
    for (size_t i = 0; i < len; ++i) {
        crc ^= data[i];
        crc = (crc >> 4) ^ tbl[crc & 0x0fu];
        crc = (crc >> 4) ^ tbl[crc & 0x0fu];
    }
    return crc ^ 0xffffffffu;
}

// ---- Low-level vector kernels (generic C + NEON fast path) ------------------

static double mine_dot_f64(const double * a, const double * b, int n) {
#if ORE_MINE_HAS_NEON
    if (mine_use_neon()) {
        float64x2_t acc0 = vdupq_n_f64(0.0);
        float64x2_t acc1 = vdupq_n_f64(0.0);
        int         i    = 0;
        for (; i + 4 <= n; i += 4) {
            acc0 = vfmaq_f64(acc0, vld1q_f64(a + i), vld1q_f64(b + i));
            acc1 = vfmaq_f64(acc1, vld1q_f64(a + i + 2), vld1q_f64(b + i + 2));
        }
        acc0     = vaddq_f64(acc0, acc1);
        double s = vgetq_lane_f64(acc0, 0) + vgetq_lane_f64(acc0, 1);
        for (; i < n; ++i) s += a[i] * b[i];
        return s;
    }
#endif
    double s = 0.0;
    for (int i = 0; i < n; ++i) s += a[i] * b[i];
    return s;
}

static void mine_axpy_f64(double * dst, const double * src, double alpha, int n) {
#if ORE_MINE_HAS_NEON
    if (mine_use_neon()) {
        const float64x2_t va = vdupq_n_f64(alpha);
        int               i  = 0;
        for (; i + 4 <= n; i += 4) {
            float64x2_t d0 = vld1q_f64(dst + i);
            float64x2_t d1 = vld1q_f64(dst + i + 2);
            d0             = vfmaq_f64(d0, va, vld1q_f64(src + i));
            d1             = vfmaq_f64(d1, va, vld1q_f64(src + i + 2));
            vst1q_f64(dst + i, d0);
            vst1q_f64(dst + i + 2, d1);
        }
        for (; i + 2 <= n; i += 2) {
            float64x2_t d0 = vld1q_f64(dst + i);
            d0             = vfmaq_f64(d0, va, vld1q_f64(src + i));
            vst1q_f64(dst + i, d0);
        }
        for (; i < n; ++i) dst[i] += alpha * src[i];
        return;
    }
#endif
    for (int i = 0; i < n; ++i) dst[i] += alpha * src[i];
}

static void mine_scale_f64(double * dst, double alpha, int n) {
#if ORE_MINE_HAS_NEON
    if (mine_use_neon()) {
        const float64x2_t va = vdupq_n_f64(alpha);
        int               i  = 0;
        for (; i + 4 <= n; i += 4) {
            vst1q_f64(dst + i, vmulq_f64(vld1q_f64(dst + i), va));
            vst1q_f64(dst + i + 2, vmulq_f64(vld1q_f64(dst + i + 2), va));
        }
        for (; i + 2 <= n; i += 2) {
            vst1q_f64(dst + i, vmulq_f64(vld1q_f64(dst + i), va));
        }
        for (; i < n; ++i) dst[i] *= alpha;
        return;
    }
#endif
    for (int i = 0; i < n; ++i) dst[i] *= alpha;
}

static void mine_rank4_f32_to_f64(double * dst, const float * s0, const float * s1, const float * s2,
                                  const float * s3, double a0, double a1, double a2, double a3, int n) {
#if ORE_MINE_HAS_NEON
    if (mine_use_neon()) {
        const float64x2_t va0 = vdupq_n_f64(a0);
        const float64x2_t va1 = vdupq_n_f64(a1);
        const float64x2_t va2 = vdupq_n_f64(a2);
        const float64x2_t va3 = vdupq_n_f64(a3);
        int               j   = 0;
        for (; j + 4 <= n; j += 4) {
            float64x2_t d_lo = vld1q_f64(dst + j);
            float64x2_t d_hi = vld1q_f64(dst + j + 2);
            float32x4_t v0   = vld1q_f32(s0 + j);
            float32x4_t v1   = vld1q_f32(s1 + j);
            float32x4_t v2   = vld1q_f32(s2 + j);
            float32x4_t v3   = vld1q_f32(s3 + j);
            d_lo             = vfmaq_f64(d_lo, va0, vcvt_f64_f32(vget_low_f32(v0)));
            d_hi             = vfmaq_f64(d_hi, va0, vcvt_high_f64_f32(v0));
            d_lo             = vfmaq_f64(d_lo, va1, vcvt_f64_f32(vget_low_f32(v1)));
            d_hi             = vfmaq_f64(d_hi, va1, vcvt_high_f64_f32(v1));
            d_lo             = vfmaq_f64(d_lo, va2, vcvt_f64_f32(vget_low_f32(v2)));
            d_hi             = vfmaq_f64(d_hi, va2, vcvt_high_f64_f32(v2));
            d_lo             = vfmaq_f64(d_lo, va3, vcvt_f64_f32(vget_low_f32(v3)));
            d_hi             = vfmaq_f64(d_hi, va3, vcvt_high_f64_f32(v3));
            vst1q_f64(dst + j, d_lo);
            vst1q_f64(dst + j + 2, d_hi);
        }
        for (; j < n; ++j) {
            dst[j] += a0 * (double) s0[j] + a1 * (double) s1[j] + a2 * (double) s2[j] + a3 * (double) s3[j];
        }
        return;
    }
#endif
    for (int j = 0; j < n; ++j) {
        dst[j] += a0 * (double) s0[j] + a1 * (double) s1[j] + a2 * (double) s2[j] + a3 * (double) s3[j];
    }
}

static void mine_rank1_f32_to_f64(double * dst, const float * s0, double a0, int n) {
#if ORE_MINE_HAS_NEON
    if (mine_use_neon()) {
        const float64x2_t va0 = vdupq_n_f64(a0);
        int               j   = 0;
        for (; j + 4 <= n; j += 4) {
            float64x2_t d_lo = vld1q_f64(dst + j);
            float64x2_t d_hi = vld1q_f64(dst + j + 2);
            float32x4_t v0   = vld1q_f32(s0 + j);
            d_lo             = vfmaq_f64(d_lo, va0, vcvt_f64_f32(vget_low_f32(v0)));
            d_hi             = vfmaq_f64(d_hi, va0, vcvt_high_f64_f32(v0));
            vst1q_f64(dst + j, d_lo);
            vst1q_f64(dst + j + 2, d_hi);
        }
        for (; j < n; ++j) dst[j] += a0 * (double) s0[j];
        return;
    }
#endif
    for (int j = 0; j < n; ++j) dst[j] += a0 * (double) s0[j];
}

static void mine_matvec_f32(const float * W, int rows, int cols, const float * x, const float * bias, float * out) {
#if ORE_MINE_HAS_NEON
    if (mine_use_neon()) {
        int r = 0;
        for (; r + 4 <= rows; r += 4) {
            const float * w0 = W + (size_t) (r + 0) * (size_t) cols;
            const float * w1 = W + (size_t) (r + 1) * (size_t) cols;
            const float * w2 = W + (size_t) (r + 2) * (size_t) cols;
            const float * w3 = W + (size_t) (r + 3) * (size_t) cols;
            float32x4_t   s0 = vdupq_n_f32(0.0f);
            float32x4_t   s1 = vdupq_n_f32(0.0f);
            float32x4_t   s2 = vdupq_n_f32(0.0f);
            float32x4_t   s3 = vdupq_n_f32(0.0f);
            int           c  = 0;
            for (; c + 4 <= cols; c += 4) {
                const float32x4_t xv = vld1q_f32(x + c);
                s0                   = vfmaq_f32(s0, vld1q_f32(w0 + c), xv);
                s1                   = vfmaq_f32(s1, vld1q_f32(w1 + c), xv);
                s2                   = vfmaq_f32(s2, vld1q_f32(w2 + c), xv);
                s3                   = vfmaq_f32(s3, vld1q_f32(w3 + c), xv);
            }
            float a0 = vaddvq_f32(s0);
            float a1 = vaddvq_f32(s1);
            float a2 = vaddvq_f32(s2);
            float a3 = vaddvq_f32(s3);
            for (; c < cols; ++c) {
                const float xc = x[c];
                a0 += w0[c] * xc;
                a1 += w1[c] * xc;
                a2 += w2[c] * xc;
                a3 += w3[c] * xc;
            }
            if (bias) {
                a0 += bias[r + 0];
                a1 += bias[r + 1];
                a2 += bias[r + 2];
                a3 += bias[r + 3];
            }
            out[r + 0] = a0;
            out[r + 1] = a1;
            out[r + 2] = a2;
            out[r + 3] = a3;
        }
        for (; r < rows; ++r) {
            const float * w0 = W + (size_t) r * (size_t) cols;
            float32x4_t   s0 = vdupq_n_f32(0.0f);
            int           c  = 0;
            for (; c + 4 <= cols; c += 4) s0 = vfmaq_f32(s0, vld1q_f32(w0 + c), vld1q_f32(x + c));
            float a0 = vaddvq_f32(s0);
            for (; c < cols; ++c) a0 += w0[c] * x[c];
            if (bias) a0 += bias[r];
            out[r] = a0;
        }
        return;
    }
#endif
    for (int r = 0; r < rows; ++r) {
        const float * w0  = W + (size_t) r * (size_t) cols;
        float         acc = 0.0f;
        for (int c = 0; c < cols; ++c) acc += w0[c] * x[c];
        if (bias) acc += bias[r];
        out[r] = acc;
    }
}

// ---- File mapping and atomic write helpers (allowed POSIX/Win32 symbols) ----

typedef struct {
    const uint8_t * base;
    size_t          size;
    void *          win_file;
    void *          win_mapping;
} mine_mmap_t;

static void mine_unmap(mine_mmap_t * mm) {
    if (!mm) return;
#if defined(_WIN32)
    if (mm->base) UnmapViewOfFile(mm->base);
    if (mm->win_mapping) CloseHandle((HANDLE) mm->win_mapping);
    if (mm->win_file) CloseHandle((HANDLE) mm->win_file);
#else
    if (mm->base) munmap((void *) mm->base, mm->size);
#endif
    memset(mm, 0, sizeof(*mm));
}

static int mine_map_ro(const char * path, mine_mmap_t * out, const char ** error) {
    memset(out, 0, sizeof(*out));
    if (!path || !*path) {
        if (error) *error = "empty file path";
        return 0;
    }
#if defined(_WIN32)
    int       wlen = MultiByteToWideChar(CP_UTF8, 0, path, -1, NULL, 0);
    wchar_t * w    = (wchar_t *) malloc(sizeof(wchar_t) * (size_t) (wlen > 0 ? wlen : 1));
    if (!w || wlen <= 0) {
        free(w);
        if (error) *error = "out of memory";
        return 0;
    }
    MultiByteToWideChar(CP_UTF8, 0, path, -1, w, wlen);
    HANDLE fh = CreateFileW(w, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    free(w);
    if (fh == INVALID_HANDLE_VALUE) {
        if (error) *error = "cannot open file";
        return 0;
    }
    out->win_file = (void *) fh;
    LARGE_INTEGER sz;
    if (!GetFileSizeEx(fh, &sz) || sz.QuadPart <= 0) {
        mine_unmap(out);
        if (error) *error = "empty or unreadable file";
        return 0;
    }
    HANDLE mh = CreateFileMappingW(fh, NULL, PAGE_READONLY, 0, 0, NULL);
    if (!mh) {
        mine_unmap(out);
        if (error) *error = "cannot map file";
        return 0;
    }
    out->win_mapping = (void *) mh;
    out->base        = (const uint8_t *) MapViewOfFile(mh, FILE_MAP_READ, 0, 0, 0);
    if (!out->base) {
        mine_unmap(out);
        if (error) *error = "cannot map file";
        return 0;
    }
    out->size = (size_t) sz.QuadPart;
    return 1;
#else
    int fd = open(path, O_RDONLY);
    if (fd < 0) {
        if (error) *error = "cannot open file";
        return 0;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0) {
        close(fd);
        if (error) *error = "empty or non-regular file";
        return 0;
    }
    void * p = mmap(NULL, (size_t) st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (p == MAP_FAILED) {
        if (error) *error = "cannot map file";
        return 0;
    }
    out->base = (const uint8_t *) p;
    out->size = (size_t) st.st_size;
    return 1;
#endif
}

static int mine_write_atomic(const char * path, const uint8_t * data, size_t size) {
    if (!path || !*path || !data || size == 0) return 0;
    const size_t plen = strlen(path);
    char *       tmp  = (char *) malloc(plen + 48u);
    if (!tmp) return 0;
    const int seq = mine_next_seq();
    snprintf(tmp, plen + 48u, "%s.tmp.%d.%lx", path, seq, (unsigned long) (uintptr_t) tmp);

#if defined(_WIN32)
    int       wlen   = MultiByteToWideChar(CP_UTF8, 0, tmp, -1, NULL, 0);
    wchar_t * wtmp   = (wchar_t *) malloc(sizeof(wchar_t) * (size_t) (wlen > 0 ? wlen : 1));
    int       plen_w = MultiByteToWideChar(CP_UTF8, 0, path, -1, NULL, 0);
    wchar_t * wpath  = (wchar_t *) malloc(sizeof(wchar_t) * (size_t) (plen_w > 0 ? plen_w : 1));
    if (!wtmp || !wpath || wlen <= 0 || plen_w <= 0) {
        free(wtmp);
        free(wpath);
        free(tmp);
        return 0;
    }
    MultiByteToWideChar(CP_UTF8, 0, tmp, -1, wtmp, wlen);
    MultiByteToWideChar(CP_UTF8, 0, path, -1, wpath, plen_w);
    HANDLE fh = CreateFileW(wtmp, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    int    ok = 0;
    if (fh != INVALID_HANDLE_VALUE) {
        size_t off = 0;
        ok         = 1;
        while (off < size) {
            DWORD chunk = (size - off) > 0x40000000u ? 0x40000000u : (DWORD) (size - off);
            DWORD nw    = 0;
            if (!WriteFile(fh, data + off, chunk, &nw, NULL) || nw == 0) {
                ok = 0;
                break;
            }
            off += (size_t) nw;
        }
        CloseHandle(fh);
        if (ok && !MoveFileExW(wtmp, wpath, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) ok = 0;
        if (!ok) DeleteFileW(wtmp);
    }
    free(wtmp);
    free(wpath);
    free(tmp);
    return ok;
#else
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) {
        free(tmp);
        return 0;
    }
    size_t off = 0;
    int    ok  = 1;
    while (off < size) {
        const ssize_t nw = write(fd, data + off, size - off);
        if (nw <= 0) {
            ok = 0;
            break;
        }
        off += (size_t) nw;
    }
    if (close(fd) != 0) ok = 0;
    if (ok && rename(tmp, path) != 0) ok = 0;
    if (!ok) unlink(tmp);
    free(tmp);
    return ok;
#endif
}

static void mine_unlink_path(const char * path) {
    if (!path || !*path) return;
#if defined(_WIN32)
    int       wlen = MultiByteToWideChar(CP_UTF8, 0, path, -1, NULL, 0);
    wchar_t * w    = (wchar_t *) malloc(sizeof(wchar_t) * (size_t) (wlen > 0 ? wlen : 1));
    if (w && wlen > 0) {
        MultiByteToWideChar(CP_UTF8, 0, path, -1, w, wlen);
        DeleteFileW(w);
    }
    free(w);
#else
    unlink(path);
#endif
}

// ---- ORMINE01 Form ----------------------------------------------------------

typedef struct {
    int      layer;
    int      src_dim;
    int      out_dim;
    uint32_t flags;
    float *  W;  // optional [out_dim][src_dim] float32
    float *  b;  // optional [out_dim] float32
} mine_tap_t;

struct ore_mine_form {
    uint32_t   flags;
    int        D;
    int        K;
    int        n_taps;
    mine_tap_t taps[ORE_MINE_MAX_TAPS];
    int        dtype;
    float      lambda;
    uint32_t   min_steps;
    uint32_t   max_age_days;
    float      judge_margin;
    float      half_life_seconds;
    float      step_ms;
    int        holdout_every;
    uint32_t   min_val_steps;
    uint32_t   form_crc32;
    float *    mean;  // [D] float32 (always allocated; zeros when HAS_MEAN unset)
    float *    W0;    // optional [K][D] float32 (when HAS_PRIOR)
    float *    b0;    // optional [K] float32 (when HAS_PRIOR)
};

static int mine_spec_valid(const ore_mine_form_spec * s) {
    if (!s) return 0;
    if (s->D <= 0 || s->D > (int) ORMINE_MAX_D) return 0;
    if (s->K <= 0 || s->K > (int) ORMINE_MAX_K) return 0;
    if (s->n_taps < 1 || s->n_taps > ORE_MINE_MAX_TAPS) return 0;
    if (s->dtype != ORE_MINE_F32 && s->dtype != ORE_MINE_F16) return 0;
    if (!isfinite(s->lambda) || s->lambda <= 0.0f) return 0;
    if (!isfinite(s->judge_margin) || s->judge_margin < 0.0f) return 0;
    if (!isfinite(s->half_life_seconds) || s->half_life_seconds < 0.0f) return 0;
    const float sm = s->step_ms > 0.0f ? s->step_ms : 80.0f;
    if (!isfinite(sm) || sm <= 0.0f) return 0;
    const int he = s->holdout_every > 0 ? s->holdout_every : 5;
    if (he < 2 || he > 1000) return 0;

    int sum_out = 0;
    for (int ti = 0; ti < s->n_taps; ++ti) {
        const ore_mine_tap_spec * tp = &s->taps[ti];
        if (tp->layer < ORE_MINE_LAYER_JOINT || tp->layer >= 64) return 0;
        if (tp->out_dim <= 0 || tp->out_dim > s->K) return 0;
        const int src = tp->W ? tp->src_dim : (tp->src_dim > 0 ? tp->src_dim : tp->out_dim);
        if (src <= 0 || src > (int) ORMINE_MAX_SRC_DIM) return 0;
        if (!tp->W && src != tp->out_dim) return 0;
        sum_out += tp->out_dim;
    }
    if (sum_out != s->K) return 0;
    if (!s->W0 && s->b0) return 0;
    return 1;
}

static int mine_spec_has_any_tap_bias(const ore_mine_form_spec * s) {
    for (int ti = 0; ti < s->n_taps; ++ti) {
        if (s->taps[ti].b != NULL) return 1;
    }
    return 0;
}

size_t ore_mine_form_pack_size(const ore_mine_form_spec * s) {
    if (!mine_spec_valid(s)) return 0;
    const size_t elem         = (s->dtype == ORE_MINE_F16) ? 2u : 4u;
    const int    has_tap_bias = mine_spec_has_any_tap_bias(s);
    uint64_t     sz           = ORMINE_HEADER_BYTES;
    if (s->mean) sz += mine_align64((uint64_t) s->D * 4u);
    for (int ti = 0; ti < s->n_taps; ++ti) {
        const ore_mine_tap_spec * tp = &s->taps[ti];
        if (tp->W) sz += mine_align64((uint64_t) tp->out_dim * (uint64_t) tp->src_dim * elem);
        if (has_tap_bias) sz += mine_align64((uint64_t) tp->out_dim * 4u);
    }
    if (s->W0) {
        sz += mine_align64((uint64_t) s->K * (uint64_t) s->D * elem);
        sz += mine_align64((uint64_t) s->K * 4u);
    }
    return (size_t) sz;
}

static int mine_pack_mat(uint8_t * dst, const float * src, size_t count, int dtype) {
    for (size_t i = 0; i < count; ++i) {
        if (!isfinite(src[i])) return 0;
    }
    if (dtype == ORE_MINE_F16) {
        uint16_t * h = (uint16_t *) dst;
        for (size_t i = 0; i < count; ++i) h[i] = ore_f32_to_f16(src[i]);
    } else {
        memcpy(dst, src, count * sizeof(float));
    }
    return 1;
}

ore_status ore_mine_form_pack(const ore_mine_form_spec * s, void * out_buf, size_t buf_cap, size_t * out_written) {
    if (out_written) *out_written = 0;
    if (!mine_spec_valid(s) || !out_buf) return ORE_ERR_INVALID;
    const size_t total = ore_mine_form_pack_size(s);
    if (total == 0 || buf_cap < total) return ORE_ERR_INVALID;

    uint8_t * buf = (uint8_t *) out_buf;
    memset(buf, 0, total);

    const int has_tap_bias = mine_spec_has_any_tap_bias(s);
    uint32_t  flags        = 0u;
    if (s->with_crc) flags |= ORE_MINE_FLAG_DATA_CRC32;
    if (s->mean) flags |= ORE_MINE_FLAG_HAS_MEAN;
    if (s->W0) flags |= ORE_MINE_FLAG_HAS_PRIOR;
    if (has_tap_bias) flags |= ORE_MINE_FLAG_HAS_TAP_BIAS;

    const float    sm = s->step_ms > 0.0f ? s->step_ms : 80.0f;
    const uint32_t he = (uint32_t) (s->holdout_every > 0 ? s->holdout_every : 5);
    const uint32_t mv = s->min_val_steps > 0u ? s->min_val_steps : 1u;

    memcpy(buf, "ORMINE01", 8);
    mine_wr32(buf + 8, flags);
    mine_wr32(buf + 12, (uint32_t) s->D);
    mine_wr32(buf + 16, (uint32_t) s->K);
    mine_wr32(buf + 20, (uint32_t) s->n_taps);
    mine_wr32(buf + 24, (uint32_t) s->dtype);
    mine_wrf32(buf + 28, s->lambda);
    mine_wr32(buf + 32, s->min_steps);
    mine_wr32(buf + 36, s->max_age_days);
    mine_wrf32(buf + 40, s->judge_margin);
    mine_wrf32(buf + 44, s->half_life_seconds);
    mine_wrf32(buf + 48, sm);
    mine_wr32(buf + 52, he);
    mine_wr32(buf + 56, mv);
    mine_wr32(buf + 60, 0u);

    for (int ti = 0; ti < s->n_taps; ++ti) {
        const ore_mine_tap_spec * tp  = &s->taps[ti];
        const uint32_t            src = (uint32_t) (tp->W ? tp->src_dim : tp->out_dim);
        const uint32_t            tf  = tp->W ? ORE_MINE_TAP_FLAG_HAS_PROJ : 0u;
        uint8_t *                 dst = buf + 64 + ti * 16;
        mine_wri32(dst + 0, (int32_t) tp->layer);
        mine_wr32(dst + 4, src);
        mine_wr32(dst + 8, (uint32_t) tp->out_dim);
        mine_wr32(dst + 12, tf);
    }

    const size_t elem = (s->dtype == ORE_MINE_F16) ? 2u : 4u;
    size_t       off  = ORMINE_HEADER_BYTES;

    if (s->mean) {
        if (!mine_pack_mat(buf + off, s->mean, (size_t) s->D, ORE_MINE_F32)) return ORE_ERR_INVALID;
        off += (size_t) mine_align64((uint64_t) s->D * 4u);
    }
    for (int ti = 0; ti < s->n_taps; ++ti) {
        const ore_mine_tap_spec * tp = &s->taps[ti];
        if (tp->W) {
            const size_t cnt = (size_t) tp->out_dim * (size_t) tp->src_dim;
            if (!mine_pack_mat(buf + off, tp->W, cnt, s->dtype)) return ORE_ERR_INVALID;
            off += (size_t) mine_align64((uint64_t) cnt * elem);
        }
        if (has_tap_bias) {
            if (tp->b) {
                if (!mine_pack_mat(buf + off, tp->b, (size_t) tp->out_dim, ORE_MINE_F32)) return ORE_ERR_INVALID;
            }
            off += (size_t) mine_align64((uint64_t) tp->out_dim * 4u);
        }
    }
    if (s->W0) {
        const size_t cnt = (size_t) s->K * (size_t) s->D;
        if (!mine_pack_mat(buf + off, s->W0, cnt, s->dtype)) return ORE_ERR_INVALID;
        off += (size_t) mine_align64((uint64_t) cnt * elem);
        if (s->b0) {
            if (!mine_pack_mat(buf + off, s->b0, (size_t) s->K, ORE_MINE_F32)) return ORE_ERR_INVALID;
        }
        off += (size_t) mine_align64((uint64_t) s->K * 4u);
    }

    if (s->with_crc) {
        const uint32_t crc = mine_crc32(buf + ORMINE_HEADER_BYTES, total - ORMINE_HEADER_BYTES);
        mine_wr32(buf + 60, crc);
    }
    if (out_written) *out_written = total;
    return ORE_OK;
}

static int mine_unpack_f32(const uint8_t * src, size_t count, int dtype, float * dst) {
    if (dtype == ORE_MINE_F16) {
        const uint16_t * h = (const uint16_t *) src;
        for (size_t i = 0; i < count; ++i) {
            const float v = ore_f16_to_f32(h[i]);
            if (!isfinite(v)) return 0;
            dst[i] = v;
        }
    } else {
        const float * f = (const float *) src;
        for (size_t i = 0; i < count; ++i) {
            const float v = f[i];
            if (!isfinite(v)) return 0;
            dst[i] = v;
        }
    }
    return 1;
}

static ore_mine_form * mine_form_parse(const uint8_t * b, size_t size, const char ** error) {
    if (!b || size < ORMINE_HEADER_BYTES) {
        if (error) *error = "ormine file too small";
        return NULL;
    }
    if (memcmp(b, "ORMINE01", 8) != 0) {
        if (error) *error = "invalid ormine magic";
        return NULL;
    }

    const uint32_t flags      = mine_rd32(b + 8);
    const uint32_t D          = mine_rd32(b + 12);
    const uint32_t K          = mine_rd32(b + 16);
    const uint32_t n_taps     = mine_rd32(b + 20);
    const uint32_t dtype      = mine_rd32(b + 24);
    const float    lambda     = mine_rdf32(b + 28);
    const uint32_t min_steps  = mine_rd32(b + 32);
    const uint32_t max_age    = mine_rd32(b + 36);
    const float    margin     = mine_rdf32(b + 40);
    const float    half_life  = mine_rdf32(b + 44);
    const float    step_ms    = mine_rdf32(b + 48);
    const uint32_t holdout    = mine_rd32(b + 52);
    const uint32_t min_val    = mine_rd32(b + 56);
    const uint32_t data_crc32 = mine_rd32(b + 60);

    const uint32_t known_flags = ORE_MINE_FLAG_DATA_CRC32 | ORE_MINE_FLAG_HAS_MEAN | ORE_MINE_FLAG_HAS_PRIOR |
                                 ORE_MINE_FLAG_HAS_TAP_BIAS;
    if ((flags & ~known_flags) != 0u) {
        if (error) *error = "unsupported ormine flags";
        return NULL;
    }
    for (int r = 0; r < 8; ++r) {
        if (mine_rd32(b + 96 + r * 4) != 0u) {
            if (error) *error = "non-zero reserved field";
            return NULL;
        }
    }
    if (!(flags & ORE_MINE_FLAG_DATA_CRC32) && data_crc32 != 0u) {
        if (error) *error = "unexpected ormine checksum";
        return NULL;
    }
    if (D == 0u || D > ORMINE_MAX_D || K == 0u || K > ORMINE_MAX_K) {
        if (error) *error = "invalid ormine dimensions";
        return NULL;
    }
    if (n_taps < 1u || n_taps > (uint32_t) ORE_MINE_MAX_TAPS) {
        if (error) *error = "invalid ormine tap count";
        return NULL;
    }
    if (dtype != ORE_MINE_F32 && dtype != ORE_MINE_F16) {
        if (error) *error = "unsupported ormine dtype";
        return NULL;
    }
    if (!isfinite(lambda) || lambda <= 0.0f || !isfinite(margin) || margin < 0.0f || !isfinite(half_life) ||
        half_life < 0.0f || !isfinite(step_ms) || step_ms <= 0.0f || holdout < 2u || holdout > 1000u) {
        if (error) *error = "invalid ormine scalar parameter";
        return NULL;
    }

    // Parse & validate tap descriptors.
    int      tap_layer[ORE_MINE_MAX_TAPS]   = { 0 };
    uint32_t tap_src[ORE_MINE_MAX_TAPS]     = { 0 };
    uint32_t tap_out[ORE_MINE_MAX_TAPS]     = { 0 };
    uint32_t tap_flags[ORE_MINE_MAX_TAPS]   = { 0 };
    uint32_t out_sum                        = 0u;
    for (uint32_t ti = 0; ti < (uint32_t) ORE_MINE_MAX_TAPS; ++ti) {
        const uint8_t * td = b + 64 + ti * 16;
        const int32_t   ly = mine_rdi32(td + 0);
        const uint32_t  sd = mine_rd32(td + 4);
        const uint32_t  od = mine_rd32(td + 8);
        const uint32_t  tf = mine_rd32(td + 12);
        if (ti < n_taps) {
            if (ly < ORE_MINE_LAYER_JOINT || ly >= 64) {
                if (error) *error = "invalid tap layer";
                return NULL;
            }
            if (sd == 0u || sd > ORMINE_MAX_SRC_DIM || od == 0u || od > K) {
                if (error) *error = "invalid tap dimensions";
                return NULL;
            }
            if ((tf & ~ORE_MINE_TAP_FLAG_HAS_PROJ) != 0u) {
                if (error) *error = "unsupported tap flags";
                return NULL;
            }
            if (!(tf & ORE_MINE_TAP_FLAG_HAS_PROJ) && sd != od) {
                if (error) *error = "unprojected tap requires src_dim == out_dim";
                return NULL;
            }
            tap_layer[ti] = (int) ly;
            tap_src[ti]   = sd;
            tap_out[ti]   = od;
            tap_flags[ti] = tf;
            out_sum += od;
        } else {
            if (ly != 0 || sd != 0u || od != 0u || tf != 0u) {
                if (error) *error = "non-zero unused tap slot";
                return NULL;
            }
        }
    }
    if (out_sum != K) {
        if (error) *error = "tap out_dims do not sum to K";
        return NULL;
    }

    const uint64_t elem     = (dtype == ORE_MINE_F16) ? 2u : 4u;
    uint64_t       expected = ORMINE_HEADER_BYTES;
    if (flags & ORE_MINE_FLAG_HAS_MEAN) expected += mine_align64((uint64_t) D * 4u);
    for (uint32_t ti = 0; ti < n_taps; ++ti) {
        if (tap_flags[ti] & ORE_MINE_TAP_FLAG_HAS_PROJ) {
            expected += mine_align64((uint64_t) tap_out[ti] * (uint64_t) tap_src[ti] * elem);
        }
        if (flags & ORE_MINE_FLAG_HAS_TAP_BIAS) {
            expected += mine_align64((uint64_t) tap_out[ti] * 4u);
        }
    }
    if (flags & ORE_MINE_FLAG_HAS_PRIOR) {
        expected += mine_align64((uint64_t) K * (uint64_t) D * elem);
        expected += mine_align64((uint64_t) K * 4u);
    }
    if ((uint64_t) size != expected) {
        if (error) *error = "ormine byte size mismatch";
        return NULL;
    }

    if (flags & ORE_MINE_FLAG_DATA_CRC32) {
        const uint32_t got = mine_crc32(b + ORMINE_HEADER_BYTES, size - ORMINE_HEADER_BYTES);
        if (got != data_crc32) {
            if (error) *error = "ormine data checksum mismatch";
            return NULL;
        }
    }

    ore_mine_form * f = (ore_mine_form *) calloc(1, sizeof(*f));
    if (!f) {
        if (error) *error = "out of memory";
        return NULL;
    }
    f->flags             = flags;
    f->D                 = (int) D;
    f->K                 = (int) K;
    f->n_taps            = (int) n_taps;
    f->dtype             = (int) dtype;
    f->lambda            = lambda;
    f->min_steps         = min_steps;
    f->max_age_days      = max_age;
    f->judge_margin      = margin;
    f->half_life_seconds = half_life;
    f->step_ms           = step_ms;
    f->holdout_every     = (int) holdout;
    f->min_val_steps     = min_val > 0u ? min_val : 1u;
    f->form_crc32        = mine_crc32(b, size);

    f->mean = (float *) ore_alloc((size_t) D * sizeof(float));
    if (!f->mean) {
        ore_mine_form_close(f);
        if (error) *error = "out of memory";
        return NULL;
    }
    memset(f->mean, 0, (size_t) D * sizeof(float));

    size_t off = ORMINE_HEADER_BYTES;
    if (flags & ORE_MINE_FLAG_HAS_MEAN) {
        if (!mine_unpack_f32(b + off, (size_t) D, ORE_MINE_F32, f->mean)) {
            ore_mine_form_close(f);
            if (error) *error = "non-finite value in mean";
            return NULL;
        }
        off += (size_t) mine_align64((uint64_t) D * 4u);
    }

    for (uint32_t ti = 0; ti < n_taps; ++ti) {
        mine_tap_t * tp = &f->taps[ti];
        tp->layer       = tap_layer[ti];
        tp->src_dim     = (int) tap_src[ti];
        tp->out_dim     = (int) tap_out[ti];
        tp->flags       = tap_flags[ti];
        if (tap_flags[ti] & ORE_MINE_TAP_FLAG_HAS_PROJ) {
            const size_t cnt = (size_t) tp->out_dim * (size_t) tp->src_dim;
            tp->W            = (float *) ore_alloc(cnt * sizeof(float));
            if (!tp->W) {
                ore_mine_form_close(f);
                if (error) *error = "out of memory";
                return NULL;
            }
            if (!mine_unpack_f32(b + off, cnt, (int) dtype, tp->W)) {
                ore_mine_form_close(f);
                if (error) *error = "non-finite value in tap projection";
                return NULL;
            }
            off += (size_t) mine_align64((uint64_t) cnt * elem);
        }
        if (flags & ORE_MINE_FLAG_HAS_TAP_BIAS) {
            tp->b = (float *) ore_alloc((size_t) tp->out_dim * sizeof(float));
            if (!tp->b) {
                ore_mine_form_close(f);
                if (error) *error = "out of memory";
                return NULL;
            }
            if (!mine_unpack_f32(b + off, (size_t) tp->out_dim, ORE_MINE_F32, tp->b)) {
                ore_mine_form_close(f);
                if (error) *error = "non-finite value in tap bias";
                return NULL;
            }
            off += (size_t) mine_align64((uint64_t) tp->out_dim * 4u);
        }
    }

    if (flags & ORE_MINE_FLAG_HAS_PRIOR) {
        const size_t cnt = (size_t) K * (size_t) D;
        f->W0            = (float *) ore_alloc(cnt * sizeof(float));
        f->b0            = (float *) ore_alloc((size_t) K * sizeof(float));
        if (!f->W0 || !f->b0) {
            ore_mine_form_close(f);
            if (error) *error = "out of memory";
            return NULL;
        }
        if (!mine_unpack_f32(b + off, cnt, (int) dtype, f->W0)) {
            ore_mine_form_close(f);
            if (error) *error = "non-finite value in W0";
            return NULL;
        }
        off += (size_t) mine_align64((uint64_t) cnt * elem);
        if (!mine_unpack_f32(b + off, (size_t) K, ORE_MINE_F32, f->b0)) {
            ore_mine_form_close(f);
            if (error) *error = "non-finite value in b0";
            return NULL;
        }
    }
    return f;
}

ore_mine_form * ore_mine_form_open(const char * path, const char ** error) {
    mine_mmap_t mm;
    if (!mine_map_ro(path, &mm, error)) return NULL;
    ore_mine_form * f = mine_form_parse(mm.base, mm.size, error);
    mine_unmap(&mm);
    return f;
}

ore_mine_form * ore_mine_form_open_memory(const void * bytes, size_t size, const char ** error) {
    if (!bytes) {
        if (error) *error = "null ormine buffer";
        return NULL;
    }
    return mine_form_parse((const uint8_t *) bytes, size, error);
}

void ore_mine_form_close(ore_mine_form * f) {
    if (!f) return;
    ore_free(f->mean);
    for (int ti = 0; ti < ORE_MINE_MAX_TAPS; ++ti) {
        ore_free(f->taps[ti].W);
        ore_free(f->taps[ti].b);
    }
    ore_free(f->W0);
    ore_free(f->b0);
    free(f);
}

int ore_mine_form_dim(const ore_mine_form * f) { return f ? f->D : 0; }
int ore_mine_form_aug_dim(const ore_mine_form * f) { return f ? f->D + 1 : 0; }
int ore_mine_form_target_dim(const ore_mine_form * f) { return f ? f->K : 0; }
int ore_mine_form_tap_count(const ore_mine_form * f) { return f ? f->n_taps : 0; }
int ore_mine_form_tap_layer(const ore_mine_form * f, int ti) {
    return (f && ti >= 0 && ti < f->n_taps) ? f->taps[ti].layer : ORE_ENC_TAP_OFF;
}
int ore_mine_form_tap_src_dim(const ore_mine_form * f, int ti) {
    return (f && ti >= 0 && ti < f->n_taps) ? f->taps[ti].src_dim : 0;
}
int ore_mine_form_tap_out_dim(const ore_mine_form * f, int ti) {
    return (f && ti >= 0 && ti < f->n_taps) ? f->taps[ti].out_dim : 0;
}
int ore_mine_form_tap_has_proj(const ore_mine_form * f, int ti) {
    return (f && ti >= 0 && ti < f->n_taps && f->taps[ti].W != NULL) ? 1 : 0;
}
int           ore_mine_form_dtype(const ore_mine_form * f) { return f ? f->dtype : 0; }
int           ore_mine_form_has_prior(const ore_mine_form * f) { return (f && f->W0 != NULL) ? 1 : 0; }
float         ore_mine_form_lambda(const ore_mine_form * f) { return f ? f->lambda : 0.0f; }
uint32_t      ore_mine_form_min_steps(const ore_mine_form * f) { return f ? f->min_steps : 0u; }
float         ore_mine_form_min_seconds(const ore_mine_form * f) {
    return f ? ((float) f->min_steps * f->step_ms * 0.001f) : 0.0f;
}
uint32_t      ore_mine_form_max_age_days(const ore_mine_form * f) { return f ? f->max_age_days : 0u; }
float         ore_mine_form_judge_margin(const ore_mine_form * f) { return f ? f->judge_margin : 0.0f; }
float         ore_mine_form_half_life_seconds(const ore_mine_form * f) { return f ? f->half_life_seconds : 0.0f; }
float         ore_mine_form_step_ms(const ore_mine_form * f) { return f ? f->step_ms : 0.0f; }
int           ore_mine_form_holdout_every(const ore_mine_form * f) { return f ? f->holdout_every : 0; }
uint32_t      ore_mine_form_min_val_steps(const ore_mine_form * f) { return f ? f->min_val_steps : 1u; }
uint32_t      ore_mine_form_crc32(const ore_mine_form * f) { return f ? f->form_crc32 : 0u; }
const float * ore_mine_form_mean(const ore_mine_form * f) { return f ? f->mean : NULL; }

ore_status ore_mine_form_project_taps(const ore_mine_form * f, const float * const * tap_srcs,
                                      const int * tap_src_dims, int n_taps, int n_steps, float * out_z) {
    if (!f || !tap_srcs || !tap_src_dims || n_taps != f->n_taps || n_steps < 0) return ORE_ERR_INVALID;
    if (n_steps == 0) return ORE_OK;
    if (!out_z) return ORE_ERR_INVALID;

    for (int ti = 0; ti < n_taps; ++ti) {
        const mine_tap_t * tp = &f->taps[ti];
        if (!tap_srcs[ti] || tap_src_dims[ti] != tp->src_dim) return ORE_ERR_INVALID;
        const size_t total = (size_t) n_steps * (size_t) tp->src_dim;
        for (size_t i = 0; i < total; ++i) {
            if (!isfinite(tap_srcs[ti][i])) return ORE_ERR_INVALID;
        }
    }

    int z_off = 0;
    for (int ti = 0; ti < n_taps; ++ti) {
        const mine_tap_t * tp  = &f->taps[ti];
        const float *      src = tap_srcs[ti];
        for (int t = 0; t < n_steps; ++t) {
            const float * x = src + (size_t) t * (size_t) tp->src_dim;
            float *       z = out_z + (size_t) t * (size_t) f->K + (size_t) z_off;
            if (tp->W) {
                mine_matvec_f32(tp->W, tp->out_dim, tp->src_dim, x, tp->b, z);
            } else {
                if (tp->b) {
                    for (int k = 0; k < tp->out_dim; ++k) z[k] = x[k] + tp->b[k];
                } else {
                    memcpy(z, x, (size_t) tp->out_dim * sizeof(float));
                }
            }
        }
        z_off += tp->out_dim;
    }
    return ORE_OK;
}

// ---- Sums Accumulator (S = sum x'x upper tri, T = sum x'z, tr_Szz) ----------

struct ore_mine_sums {
    int      D;                // raw h width (e.g. 512)
    int      D_aug;            // D + 1 (e.g. 513) for x = [h - mean, 1]
    int      K;                // teacher z width (e.g. 256)
    double   eff_steps;        // effective (faded) step count
    uint64_t total_steps;      // cumulative non-masked steps added
    int32_t  date_days;        // newest UTC calendar day (never time of day)
    int32_t  oldest_date_days; // oldest UTC calendar day since reset (never time of day)
    double   tr_Szz;           // sum_t ||z(t)||^2 (double scalar)
    double * S_upper;          // upper triangle of S = sum x'x, len = D_aug*(D_aug+1)/2
    double * T;                // [D_aug][K] = sum x'z
};

ore_mine_sums * ore_mine_sums_new(int D, int K) {
    if (D <= 0 || D > (int) ORMINE_MAX_D || K <= 0 || K > (int) ORMINE_MAX_K) return NULL;
    ore_mine_sums * s = (ore_mine_sums *) calloc(1, sizeof(*s));
    if (!s) return NULL;
    const int    Da = D + 1;
    const size_t ns = mine_tri_count(Da);
    const size_t nt = (size_t) Da * (size_t) K;
    s->D            = D;
    s->D_aug        = Da;
    s->K            = K;
    s->S_upper      = (double *) ore_alloc(ns * sizeof(double));
    s->T            = (double *) ore_alloc(nt * sizeof(double));
    if (!s->S_upper || !s->T) {
        ore_mine_sums_free(s);
        return NULL;
    }
    ore_mine_sums_reset(s);
    return s;
}

ore_mine_sums * ore_mine_sums_clone(const ore_mine_sums * src) {
    if (!src) return NULL;
    ore_mine_sums * dst = ore_mine_sums_new(src->D, src->K);
    if (!dst) return NULL;
    dst->eff_steps        = src->eff_steps;
    dst->total_steps      = src->total_steps;
    dst->date_days        = src->date_days;
    dst->oldest_date_days = src->oldest_date_days;
    dst->tr_Szz           = src->tr_Szz;
    memcpy(dst->S_upper, src->S_upper, mine_tri_count(src->D_aug) * sizeof(double));
    memcpy(dst->T, src->T, (size_t) src->D_aug * (size_t) src->K * sizeof(double));
    return dst;
}

void ore_mine_sums_free(ore_mine_sums * s) {
    if (!s) return;
    ore_free(s->S_upper);
    ore_free(s->T);
    free(s);
}

void ore_mine_sums_reset(ore_mine_sums * s) {
    if (!s) return;
    s->eff_steps        = 0.0;
    s->total_steps      = 0u;
    s->date_days        = 0;
    s->oldest_date_days = 0;
    s->tr_Szz           = 0.0;
    memset(s->S_upper, 0, mine_tri_count(s->D_aug) * sizeof(double));
    memset(s->T, 0, (size_t) s->D_aug * (size_t) s->K * sizeof(double));
}

int      ore_mine_sums_dim(const ore_mine_sums * s) { return s ? s->D : 0; }
int      ore_mine_sums_aug_dim(const ore_mine_sums * s) { return s ? s->D_aug : 0; }
int      ore_mine_sums_target_dim(const ore_mine_sums * s) { return s ? s->K : 0; }
double   ore_mine_sums_eff_steps(const ore_mine_sums * s) { return s ? s->eff_steps : 0.0; }
uint64_t ore_mine_sums_total_steps(const ore_mine_sums * s) { return s ? s->total_steps : 0u; }
int32_t  ore_mine_sums_date_days(const ore_mine_sums * s) { return s ? s->date_days : 0; }
int32_t  ore_mine_sums_oldest_date_days(const ore_mine_sums * s) { return s ? s->oldest_date_days : 0; }
void     ore_mine_sums_set_date_days(ore_mine_sums * s, int32_t d) {
    if (!s) return;
    s->date_days = d;
    if (d > 0 && (s->oldest_date_days == 0 || d < s->oldest_date_days)) s->oldest_date_days = d;
}

int ore_mine_sums_is_expired(const ore_mine_form * f, const ore_mine_sums * s, int32_t today_date_days) {
    if (!f || !s || f->max_age_days == 0u || today_date_days <= 0) return 0;
    if (s->total_steps == 0u && s->eff_steps <= 0.0) return 0;
    const int64_t max_age = (int64_t) f->max_age_days;
    if (s->date_days > 0 && (int64_t) today_date_days - (int64_t) s->date_days > max_age) return 1;
    // When speech-time fading is disabled, the oldest un-faded step also expires after max_age_days.
    if (f->half_life_seconds == 0.0f && s->oldest_date_days > 0 &&
        (int64_t) today_date_days - (int64_t) s->oldest_date_days > max_age) {
        return 1;
    }
    return 0;
}

ore_status ore_mine_sums_add(ore_mine_sums * s, const float * mean, const float * h, const float * z, int n_steps,
                             const uint8_t * mask, int32_t date_days) {
    if (!s || n_steps < 0) return ORE_ERR_INVALID;
    if (n_steps == 0) return ORE_OK;
    if (!h || !z) return ORE_ERR_INVALID;

    const int D  = s->D;
    const int Da = s->D_aug;
    const int K  = s->K;

    if (mean) {
        for (int i = 0; i < D; ++i) {
            if (!isfinite(mean[i])) return ORE_ERR_INVALID;
        }
    }

    // Pass 1: validate finiteness of all active steps BEFORE mutating `s` (atomic on error).
    int active_count = 0;
    for (int t = 0; t < n_steps; ++t) {
        if (mask && !mask[t]) continue;
        const float * ht = h + (size_t) t * (size_t) D;
        const float * zt = z + (size_t) t * (size_t) K;
        for (int i = 0; i < D; ++i) {
            if (!isfinite(ht[i])) return ORE_ERR_INVALID;
        }
        for (int k = 0; k < K; ++k) {
            if (!isfinite(zt[k])) return ORE_ERR_INVALID;
        }
        ++active_count;
    }
    if (active_count == 0) return ORE_OK;

    // Pass 2: rank-4 batched NEON/generic outer-product accumulation in double precision.
    float         xbuf[4][ORMINE_MAX_D + 1];
    const float * zbatch[4];
    int           nb = 0;

    for (int t = 0; t < n_steps; ++t) {
        if (mask && !mask[t]) continue;
        const float * ht = h + (size_t) t * (size_t) D;
        const float * zt = z + (size_t) t * (size_t) K;

        float * xq = xbuf[nb];
        if (mean) {
            for (int j = 0; j < D; ++j) xq[j] = ht[j] - mean[j];
        } else {
            memcpy(xq, ht, (size_t) D * sizeof(float));
        }
        xq[D]      = 1.0f;
        zbatch[nb] = zt;
        ++nb;

        double zn2 = 0.0;
        for (int k = 0; k < K; ++k) zn2 += (double) zt[k] * (double) zt[k];
        s->tr_Szz += zn2;

        if (nb == 4) {
            const float * x0 = xbuf[0], * x1 = xbuf[1], * x2 = xbuf[2], * x3 = xbuf[3];
            const float * z0 = zbatch[0], * z1 = zbatch[1], * z2 = zbatch[2], * z3 = zbatch[3];
            for (int i = 0; i < Da; ++i) {
                const double a0 = (double) x0[i];
                const double a1 = (double) x1[i];
                const double a2 = (double) x2[i];
                const double a3 = (double) x3[i];
                double *     Sr = s->S_upper + mine_tri_row_off(i, Da);
                mine_rank4_f32_to_f64(Sr, x0 + i, x1 + i, x2 + i, x3 + i, a0, a1, a2, a3, Da - i);
                double * Tr = s->T + (size_t) i * (size_t) K;
                mine_rank4_f32_to_f64(Tr, z0, z1, z2, z3, a0, a1, a2, a3, K);
            }
            nb = 0;
        }
    }
    for (int q = 0; q < nb; ++q) {
        const float * xq = xbuf[q];
        const float * zq = zbatch[q];
        for (int i = 0; i < Da; ++i) {
            const double a0 = (double) xq[i];
            double *     Sr = s->S_upper + mine_tri_row_off(i, Da);
            mine_rank1_f32_to_f64(Sr, xq + i, a0, Da - i);
            double * Tr = s->T + (size_t) i * (size_t) K;
            mine_rank1_f32_to_f64(Tr, zq, a0, K);
        }
    }

    s->eff_steps += (double) active_count;
    s->total_steps += (uint64_t) active_count;
    if (date_days > 0) {
        if (date_days > s->date_days) s->date_days = date_days;
        if (s->oldest_date_days == 0 || date_days < s->oldest_date_days) s->oldest_date_days = date_days;
    }
    return ORE_OK;
}

ore_status ore_mine_sums_merge(ore_mine_sums * dst, const ore_mine_sums * src) {
    if (!dst || !src) return ORE_ERR_INVALID;
    if (dst->D != src->D || dst->K != src->K) return ORE_ERR_INVALID;
    if (!isfinite(src->eff_steps) || src->eff_steps < 0.0 || !isfinite(src->tr_Szz) || src->tr_Szz < 0.0) {
        return ORE_ERR_INVALID;
    }
    const size_t ns = mine_tri_count(dst->D_aug);
    const size_t nt = (size_t) dst->D_aug * (size_t) dst->K;
    for (size_t i = 0; i < ns; ++i) {
        if (!isfinite(src->S_upper[i])) return ORE_ERR_INVALID;
    }
    for (size_t i = 0; i < nt; ++i) {
        if (!isfinite(src->T[i])) return ORE_ERR_INVALID;
    }
    for (size_t i = 0; i < ns; ++i) dst->S_upper[i] += src->S_upper[i];
    for (size_t i = 0; i < nt; ++i) dst->T[i] += src->T[i];
    dst->tr_Szz += src->tr_Szz;
    dst->eff_steps += src->eff_steps;
    dst->total_steps += src->total_steps;
    if (src->date_days > dst->date_days) dst->date_days = src->date_days;
    if (src->oldest_date_days > 0 && (dst->oldest_date_days == 0 || src->oldest_date_days < dst->oldest_date_days)) {
        dst->oldest_date_days = src->oldest_date_days;
    }
    return ORE_OK;
}

ore_status ore_mine_sums_fade(ore_mine_sums * s, double half_life_seconds, double elapsed_speech_seconds) {
    if (!s || !isfinite(half_life_seconds) || half_life_seconds < 0.0 || !isfinite(elapsed_speech_seconds) ||
        elapsed_speech_seconds < 0.0) {
        return ORE_ERR_INVALID;
    }
    if (half_life_seconds == 0.0 || elapsed_speech_seconds == 0.0) return ORE_OK;

    // Avoid pow() to stay within engine/scripts/check-symbols.sh allowlist.
    const double decay = exp(-0.69314718055994530942 * (elapsed_speech_seconds / half_life_seconds));
    if (!isfinite(decay) || decay < 0.0) return ORE_ERR_INVALID;

    const size_t ns = mine_tri_count(s->D_aug);
    const size_t nt = (size_t) s->D_aug * (size_t) s->K;
    for (size_t i = 0; i < ns; ++i) s->S_upper[i] *= decay;
    for (size_t i = 0; i < nt; ++i) s->T[i] *= decay;
    s->tr_Szz *= decay;
    s->eff_steps *= decay;
    return ORE_OK;
}

// ---- Atomic Checksummed Persistence ("ORMSUM01") ----------------------------

static int mine_sums_all_finite(const ore_mine_sums * s) {
    if (!s || !isfinite(s->eff_steps) || s->eff_steps < 0.0 || !isfinite(s->tr_Szz) || s->tr_Szz < 0.0) return 0;
    const size_t ns = mine_tri_count(s->D_aug);
    const size_t nt = (size_t) s->D_aug * (size_t) s->K;
    for (size_t i = 0; i < ns; ++i) {
        if (!isfinite(s->S_upper[i])) return 0;
    }
    for (size_t i = 0; i < nt; ++i) {
        if (!isfinite(s->T[i])) return 0;
    }
    return 1;
}

static void mine_pack_sums_payload(uint8_t * dst, const ore_mine_sums * s, int t_as_f32) {
    const size_t ns = mine_tri_count(s->D_aug);
    const size_t nt = (size_t) s->D_aug * (size_t) s->K;
    mine_wrf64(dst, s->tr_Szz);
    dst += 8;
    memcpy(dst, s->S_upper, ns * sizeof(double));
    dst += ns * sizeof(double);
    if (t_as_f32) {
        float * tf = (float *) dst;
        for (size_t i = 0; i < nt; ++i) tf[i] = (float) s->T[i];
    } else {
        memcpy(dst, s->T, nt * sizeof(double));
    }
}

static int mine_unpack_sums_payload(const uint8_t * src, ore_mine_sums * s, int t_as_f32) {
    const size_t ns = mine_tri_count(s->D_aug);
    const size_t nt = (size_t) s->D_aug * (size_t) s->K;
    s->tr_Szz       = mine_rdf64(src);
    src += 8;
    if (!isfinite(s->tr_Szz) || s->tr_Szz < 0.0) return 0;
    memcpy(s->S_upper, src, ns * sizeof(double));
    src += ns * sizeof(double);
    for (size_t i = 0; i < ns; ++i) {
        if (!isfinite(s->S_upper[i])) return 0;
    }
    if (t_as_f32) {
        const float * tf = (const float *) src;
        for (size_t i = 0; i < nt; ++i) {
            if (!isfinite(tf[i])) return 0;
            s->T[i] = (double) tf[i];
        }
    } else {
        memcpy(s->T, src, nt * sizeof(double));
        for (size_t i = 0; i < nt; ++i) {
            if (!isfinite(s->T[i])) return 0;
        }
    }
    return 1;
}

ore_status ore_mine_store_save_ex(const char * path, uint32_t form_crc32, int is_whisper, int t_as_f32,
                                  uint64_t take_count, const ore_mine_sums * train, const ore_mine_sums * val) {
    if (!path || !*path || !train) return ORE_ERR_INVALID;
    if (!mine_sums_all_finite(train)) return ORE_ERR_INVALID;
    if (val) {
        if (val->D != train->D || val->K != train->K || !mine_sums_all_finite(val)) return ORE_ERR_INVALID;
    }

    const size_t ns        = mine_tri_count(train->D_aug);
    const size_t nt        = (size_t) train->D_aug * (size_t) train->K;
    const size_t t_bytes   = nt * (t_as_f32 ? sizeof(float) : sizeof(double));
    const size_t one_bytes = 8u + ns * sizeof(double) + t_bytes;
    const size_t payload   = val ? (one_bytes + 16u + one_bytes) : one_bytes;
    const size_t total     = ORMSUM_HEADER_BYTES + payload;

    uint8_t * buf = (uint8_t *) malloc(total);
    if (!buf) return ORE_ERR_MEMORY;
    memset(buf, 0, ORMSUM_HEADER_BYTES);

    uint32_t flags = 0u;
    if (val) flags |= ORMSUM_FLAG_HAS_VAL;
    if (is_whisper) flags |= ORMSUM_FLAG_IS_WHISPER;
    if (t_as_f32) flags |= ORMSUM_FLAG_T_F32;

    const int32_t last_day = (val && val->date_days > train->date_days) ? val->date_days : train->date_days;
    int32_t       old_day  = train->oldest_date_days;
    if (val && val->oldest_date_days > 0 && (old_day == 0 || val->oldest_date_days < old_day)) {
        old_day = val->oldest_date_days;
    }
    const uint32_t tr_steps = train->total_steps > UINT32_MAX ? UINT32_MAX : (uint32_t) train->total_steps;
    const uint32_t vl_steps = (val && val->total_steps > UINT32_MAX) ? UINT32_MAX : (uint32_t) (val ? val->total_steps : 0u);

    memcpy(buf, "ORMSUM01", 8);
    mine_wr32(buf + 8, flags);
    mine_wr32(buf + 12, (uint32_t) train->D);
    mine_wr32(buf + 16, (uint32_t) train->K);
    mine_wr32(buf + 20, form_crc32);
    mine_wri32(buf + 24, last_day);
    mine_wri32(buf + 28, old_day);
    mine_wr32(buf + 32, tr_steps);
    mine_wr32(buf + 36, vl_steps);
    mine_wr64(buf + 40, take_count);
    mine_wrf64(buf + 48, train->eff_steps);
    mine_wr32(buf + 60, 0u);

    uint8_t * p = buf + ORMSUM_HEADER_BYTES;
    mine_pack_sums_payload(p, train, t_as_f32);
    p += one_bytes;
    if (val) {
        mine_wrf64(p + 0, val->eff_steps);
        mine_wri32(p + 8, val->date_days);
        mine_wri32(p + 12, val->oldest_date_days);
        p += 16;
        mine_pack_sums_payload(p, val, t_as_f32);
    }

    const uint32_t crc = mine_crc32(buf + ORMSUM_HEADER_BYTES, payload);
    mine_wr32(buf + 56, crc);

    const int ok = mine_write_atomic(path, buf, total);
    free(buf);
    return ok ? ORE_OK : ORE_ERR_INVALID;
}

ore_status ore_mine_store_save(const char * path, uint32_t form_crc32, int is_whisper, uint64_t take_count,
                               const ore_mine_sums * train, const ore_mine_sums * val) {
    // Store S in double (53-bit precision for Gram matrix) and T in float32 (~1.58 MB per bucket at D=512, K=256).
    return ore_mine_store_save_ex(path, form_crc32, is_whisper, 1, take_count, train, val);
}

ore_status ore_mine_store_load(const char * path, uint32_t expected_form_crc32, int * out_is_whisper,
                               uint64_t * out_take_count, ore_mine_sums ** out_train, ore_mine_sums ** out_val,
                               const char ** error) {
    if (out_is_whisper) *out_is_whisper = 0;
    if (out_take_count) *out_take_count = 0;
    if (out_train) *out_train = NULL;
    if (out_val) *out_val = NULL;
    if (!path || !*path || !out_train) {
        if (error) *error = "invalid load arguments";
        return ORE_ERR_INVALID;
    }

    mine_mmap_t mm;
    if (!mine_map_ro(path, &mm, error)) return ORE_ERR_INVALID;
    if (mm.size < ORMSUM_HEADER_BYTES || memcmp(mm.base, "ORMSUM01", 8) != 0) {
        mine_unmap(&mm);
        if (error) *error = "invalid ormsum header";
        return ORE_ERR_INVALID;
    }

    const uint8_t * b          = mm.base;
    const uint32_t  flags      = mine_rd32(b + 8);
    const uint32_t  D          = mine_rd32(b + 12);
    const uint32_t  K          = mine_rd32(b + 16);
    const uint32_t  form_crc   = mine_rd32(b + 20);
    const int32_t   last_day   = mine_rdi32(b + 24);
    const int32_t   old_day    = mine_rdi32(b + 28);
    const uint32_t  tr_steps   = mine_rd32(b + 32);
    const uint32_t  vl_steps   = mine_rd32(b + 36);
    const uint64_t  take_count = mine_rd64(b + 40);
    const double    tr_eff     = mine_rdf64(b + 48);
    const uint32_t  want_crc   = mine_rd32(b + 56);
    const uint32_t  reserved   = mine_rd32(b + 60);

    const uint32_t known = ORMSUM_FLAG_HAS_VAL | ORMSUM_FLAG_IS_WHISPER | ORMSUM_FLAG_T_F32;
    if ((flags & ~known) != 0u || reserved != 0u || D == 0u || D > ORMINE_MAX_D || K == 0u || K > ORMINE_MAX_K ||
        !isfinite(tr_eff) || tr_eff < 0.0) {
        mine_unmap(&mm);
        if (error) *error = "corrupt ormsum header fields";
        return ORE_ERR_INVALID;
    }
    if (expected_form_crc32 != 0u && form_crc != expected_form_crc32) {
        mine_unmap(&mm);
        if (error) *error = "ormsum form checksum mismatch";
        return ORE_ERR_INVALID;
    }

    const int    has_val   = (flags & ORMSUM_FLAG_HAS_VAL) != 0u;
    const int    t_as_f32  = (flags & ORMSUM_FLAG_T_F32) != 0u;
    const int    Da        = (int) D + 1;
    const size_t ns        = mine_tri_count(Da);
    const size_t nt        = (size_t) Da * (size_t) K;
    const size_t one_bytes = 8u + ns * sizeof(double) + nt * (t_as_f32 ? sizeof(float) : sizeof(double));
    const size_t payload   = has_val ? (one_bytes + 16u + one_bytes) : one_bytes;
    if (mm.size != ORMSUM_HEADER_BYTES + payload) {
        mine_unmap(&mm);
        if (error) *error = "ormsum byte size mismatch";
        return ORE_ERR_INVALID;
    }
    if (mine_crc32(b + ORMSUM_HEADER_BYTES, payload) != want_crc) {
        mine_unmap(&mm);
        if (error) *error = "ormsum checksum mismatch";
        return ORE_ERR_INVALID;
    }

    ore_mine_sums * tr = ore_mine_sums_new((int) D, (int) K);
    ore_mine_sums * vl = has_val ? ore_mine_sums_new((int) D, (int) K) : NULL;
    if (!tr || (has_val && !vl)) {
        ore_mine_sums_free(tr);
        ore_mine_sums_free(vl);
        mine_unmap(&mm);
        if (error) *error = "out of memory";
        return ORE_ERR_MEMORY;
    }

    const uint8_t * p = b + ORMSUM_HEADER_BYTES;
    if (!mine_unpack_sums_payload(p, tr, t_as_f32)) {
        ore_mine_sums_free(tr);
        ore_mine_sums_free(vl);
        mine_unmap(&mm);
        if (error) *error = "non-finite values in train sums";
        return ORE_ERR_INVALID;
    }
    tr->eff_steps        = tr_eff;
    tr->total_steps      = (uint64_t) tr_steps;
    tr->date_days        = last_day;
    tr->oldest_date_days = old_day;
    p += one_bytes;

    if (has_val) {
        const double  vl_eff = mine_rdf64(p + 0);
        const int32_t vl_day = mine_rdi32(p + 8);
        const int32_t vl_old = mine_rdi32(p + 12);
        p += 16;
        if (!isfinite(vl_eff) || vl_eff < 0.0 || !mine_unpack_sums_payload(p, vl, t_as_f32)) {
            ore_mine_sums_free(tr);
            ore_mine_sums_free(vl);
            mine_unmap(&mm);
            if (error) *error = "non-finite values in held-out sums";
            return ORE_ERR_INVALID;
        }
        vl->eff_steps        = vl_eff;
        vl->total_steps      = (uint64_t) vl_steps;
        vl->date_days        = vl_day;
        vl->oldest_date_days = vl_old;
    }

    mine_unmap(&mm);
    if (out_is_whisper) *out_is_whisper = (flags & ORMSUM_FLAG_IS_WHISPER) ? 1 : 0;
    if (out_take_count) *out_take_count = take_count;
    *out_train = tr;
    if (out_val) {
        *out_val = vl;
    } else {
        ore_mine_sums_free(vl);
    }
    return ORE_OK;
}

ore_status ore_mine_sums_save(const char * path, uint32_t form_crc32, const ore_mine_sums * sums) {
    return ore_mine_store_save(path, form_crc32, 0, 0, sums, NULL);
}

ore_mine_sums * ore_mine_sums_load(const char * path, uint32_t expected_form_crc32, const char ** error) {
    ore_mine_sums * tr = NULL;
    if (ore_mine_store_load(path, expected_form_crc32, NULL, NULL, &tr, NULL, error) != ORE_OK) return NULL;
    return tr;
}

// ---- Shipped mouth.eyes ("half") reader & personal copy writer --------------

ore_status ore_mine_eyes_read_half(const char * eyes_path, int expected_D, int expected_K, float * out_W, float * out_b,
                                   const char ** error) {
    if (!eyes_path || !*eyes_path || !out_W || !out_b || expected_D <= 0 || expected_K <= 0) {
        if (error) *error = "invalid eyes read arguments";
        return ORE_ERR_INVALID;
    }
    ore_eyes_raw_t raw;
    char           errbuf[128] = { 0 };
    if (ore_eyes_parse_raw(eyes_path, &raw, errbuf, (int) sizeof(errbuf)) != 0) {
        if (error) *error = "cannot parse eyes file";
        return ORE_ERR_INVALID;
    }
    const ore_eyes_raw_tensor_t * hw = ore_eyes_find_tensor(&raw, "half.w");
    const ore_eyes_raw_tensor_t * hb = ore_eyes_find_tensor(&raw, "half.b");
    if (!hw || !hb || hw->ndim != 2 || hb->ndim != 1 || hw->shape[0] != expected_K || hw->shape[1] != expected_D ||
        hb->shape[0] != expected_K) {
        ore_eyes_free_raw(&raw);
        if (error) *error = "half layer shape mismatch";
        return ORE_ERR_INVALID;
    }
    const size_t nw = (size_t) expected_K * (size_t) expected_D;
    for (size_t i = 0; i < nw; ++i) {
        if (!isfinite(hw->data[i])) {
            ore_eyes_free_raw(&raw);
            if (error) *error = "non-finite half.w";
            return ORE_ERR_INVALID;
        }
    }
    for (int k = 0; k < expected_K; ++k) {
        if (!isfinite(hb->data[k])) {
            ore_eyes_free_raw(&raw);
            if (error) *error = "non-finite half.b";
            return ORE_ERR_INVALID;
        }
    }
    memcpy(out_W, hw->data, nw * sizeof(float));
    memcpy(out_b, hb->data, (size_t) expected_K * sizeof(float));
    ore_eyes_free_raw(&raw);
    return ORE_OK;
}

// ---- Solve (Cholesky, double precision), Judge, and Apply/Predict -----------

struct ore_mine_map {
    int      D;       // raw h width (e.g. 512)
    int      D_aug;   // D + 1 (e.g. 513)
    int      K;       // target width (e.g. 256)
    double * Theta0;  // [K][D_aug] shipped prior in centered coords
    double * Theta;   // [K][D_aug] solved personal map in centered coords
    float *  W_f32;   // [K][D] new "half.w"
    float *  b_f32;   // [K] new "half.b"
};

void ore_mine_map_close(ore_mine_map * map) {
    if (!map) return;
    ore_free(map->Theta0);
    ore_free(map->Theta);
    ore_free(map->W_f32);
    ore_free(map->b_f32);
    free(map);
}

int            ore_mine_map_dim(const ore_mine_map * m) { return m ? m->D : 0; }
int            ore_mine_map_aug_dim(const ore_mine_map * m) { return m ? m->D_aug : 0; }
int            ore_mine_map_target_dim(const ore_mine_map * m) { return m ? m->K : 0; }
const double * ore_mine_map_theta(const ore_mine_map * m) { return m ? m->Theta : NULL; }
const double * ore_mine_map_prior_theta(const ore_mine_map * m) { return m ? m->Theta0 : NULL; }
const float *  ore_mine_map_weights_f32(const ore_mine_map * m) { return m ? m->W_f32 : NULL; }
const float *  ore_mine_map_bias_f32(const ore_mine_map * m) { return m ? m->b_f32 : NULL; }

ore_mine_map * ore_mine_solve_with_prior(const ore_mine_form * f, const ore_mine_sums * train, const float * W0_in,
                                         const float * b0_in, const char ** error) {
    if (!f || !train || train->D != f->D || train->K != f->K) {
        if (error) *error = "dimension mismatch";
        return NULL;
    }
    const float * W0 = W0_in ? W0_in : f->W0;
    const float * b0 = W0_in ? b0_in : f->b0;
    if (!W0) {
        if (error) *error = "missing prior weights W0";
        return NULL;
    }
    if (!mine_sums_all_finite(train)) {
        if (error) *error = "non-finite training sums";
        return NULL;
    }

    const int    D   = f->D;
    const int    Da  = D + 1;
    const int    K   = f->K;
    const double lam = (double) f->lambda;
    if (!isfinite(lam) || lam <= 0.0) {
        if (error) *error = "invalid lambda";
        return NULL;
    }

    // Validate prior finiteness.
    const size_t n_kd = (size_t) K * (size_t) D;
    for (size_t i = 0; i < n_kd; ++i) {
        if (!isfinite(W0[i])) {
            if (error) *error = "non-finite prior W0";
            return NULL;
        }
    }
    if (b0) {
        for (int k = 0; k < K; ++k) {
            if (!isfinite(b0[k])) {
                if (error) *error = "non-finite prior b0";
                return NULL;
            }
        }
    }

    // Allocate Cholesky factor L [Da][Da] and row-major RHS [Da][K].
    double * L   = (double *) ore_alloc((size_t) Da * (size_t) Da * sizeof(double));
    double * RHS = (double *) ore_alloc((size_t) Da * (size_t) K * sizeof(double));
    if (!L || !RHS) {
        ore_free(L);
        ore_free(RHS);
        if (error) *error = "out of memory";
        return NULL;
    }

    // 1. Double-precision Cholesky factorization: L L' = S + lambda * I.
    for (int i = 0; i < Da; ++i) {
        double * Li = L + (size_t) i * (size_t) Da;
        for (int j = 0; j < i; ++j) {
            const double * Lj  = L + (size_t) j * (size_t) Da;
            const double   sji = train->S_upper[mine_tri_row_off(j, Da) + (size_t) (i - j)];
            const double   v   = (sji - mine_dot_f64(Li, Lj, j)) / Lj[j];
            if (!isfinite(v)) {
                ore_free(L);
                ore_free(RHS);
                if (error) *error = "cholesky numerical failure";
                return NULL;
            }
            Li[j] = v;
        }
        const double sii  = train->S_upper[mine_tri_row_off(i, Da)];
        const double diag = (sii + lam) - mine_dot_f64(Li, Li, i);
        if (!isfinite(diag) || diag <= 1e-12) {
            ore_free(L);
            ore_free(RHS);
            if (error) *error = "S + lambda*I is not positive definite";
            return NULL;
        }
        Li[i] = sqrt(diag);
    }

    // Allocate result map early so we store Theta0 = [W0, b0 + W0*mean] directly.
    ore_mine_map * map = (ore_mine_map *) calloc(1, sizeof(*map));
    if (!map) {
        ore_free(L);
        ore_free(RHS);
        if (error) *error = "out of memory";
        return NULL;
    }
    map->D      = D;
    map->D_aug  = Da;
    map->K      = K;
    map->Theta0 = (double *) ore_alloc((size_t) K * (size_t) Da * sizeof(double));
    map->Theta  = (double *) ore_alloc((size_t) K * (size_t) Da * sizeof(double));
    map->W_f32  = (float *) ore_alloc(n_kd * sizeof(float));
    map->b_f32  = (float *) ore_alloc((size_t) K * sizeof(float));
    if (!map->Theta0 || !map->Theta || !map->W_f32 || !map->b_f32) {
        ore_free(L);
        ore_free(RHS);
        ore_mine_map_close(map);
        if (error) *error = "out of memory";
        return NULL;
    }

    // Build Theta0 [K][Da] and RHS [Da][K] = T + lambda * Theta0'.
    for (int k = 0; k < K; ++k) {
        const float * w0k = W0 + (size_t) k * (size_t) D;
        double *      t0k = map->Theta0 + (size_t) k * (size_t) Da;
        double        wm  = 0.0;
        for (int j = 0; j < D; ++j) {
            const double w = (double) w0k[j];
            t0k[j]         = w;
            wm += w * (double) f->mean[j];
        }
        t0k[D] = (b0 ? (double) b0[k] : 0.0) + wm;
    }
    for (int i = 0; i < Da; ++i) {
        const double * Ti = train->T + (size_t) i * (size_t) K;
        double *       Ri = RHS + (size_t) i * (size_t) K;
        for (int k = 0; k < K; ++k) {
            Ri[k] = Ti[k] + lam * map->Theta0[(size_t) k * (size_t) Da + (size_t) i];
        }
    }

    // 2. Contiguous row-major forward substitution: L U = RHS.
    for (int i = 0; i < Da; ++i) {
        const double * Li = L + (size_t) i * (size_t) Da;
        double *       Ri = RHS + (size_t) i * (size_t) K;
        for (int j = 0; j < i; ++j) {
            mine_axpy_f64(Ri, RHS + (size_t) j * (size_t) K, -Li[j], K);
        }
        mine_scale_f64(Ri, 1.0 / Li[i], K);
    }

    // 3. Contiguous row-major backward substitution: L' X = U.
    for (int i = Da - 1; i >= 0; --i) {
        const double * Li = L + (size_t) i * (size_t) Da;
        double *       Ri = RHS + (size_t) i * (size_t) K;
        mine_scale_f64(Ri, 1.0 / Li[i], K);
        for (int j = 0; j < i; ++j) {
            mine_axpy_f64(RHS + (size_t) j * (size_t) K, Ri, -Li[j], K);
        }
    }

    // 4. Transpose X [Da][K] -> Theta [K][Da], recover W_new and b_new = b_c - W_new * mean.
    int bad = 0;
    for (int k = 0; k < K; ++k) {
        double * tk = map->Theta + (size_t) k * (size_t) Da;
        float *  wk = map->W_f32 + (size_t) k * (size_t) D;
        double   wm = 0.0;
        for (int j = 0; j < D; ++j) {
            const double v = RHS[(size_t) j * (size_t) K + (size_t) k];
            if (!isfinite(v)) bad = 1;
            tk[j] = v;
            wk[j] = (float) v;
            wm += v * (double) f->mean[j];
        }
        const double bc = RHS[(size_t) D * (size_t) K + (size_t) k];
        const double bn = bc - wm;
        if (!isfinite(bc) || !isfinite(bn)) bad = 1;
        tk[D]         = bc;
        map->b_f32[k] = (float) bn;
    }

    ore_free(L);
    ore_free(RHS);

    if (bad) {
        ore_mine_map_close(map);
        if (error) *error = "non-finite solution";
        return NULL;
    }
    return map;
}

ore_mine_map * ore_mine_solve_for_eyes(const ore_mine_form * f, const ore_mine_sums * train,
                                       const char * shipped_eyes_path, const char ** error) {
    if (!f || !train || !shipped_eyes_path || !*shipped_eyes_path) {
        if (error) *error = "invalid arguments";
        return NULL;
    }
    const size_t n_kd = (size_t) f->K * (size_t) f->D;
    float *      W0   = (float *) ore_alloc(n_kd * sizeof(float));
    float *      b0   = (float *) ore_alloc((size_t) f->K * sizeof(float));
    if (!W0 || !b0) {
        ore_free(W0);
        ore_free(b0);
        if (error) *error = "out of memory";
        return NULL;
    }
    const ore_status st = ore_mine_eyes_read_half(shipped_eyes_path, f->D, f->K, W0, b0, error);
    if (st != ORE_OK) {
        ore_free(W0);
        ore_free(b0);
        return NULL;
    }
    ore_mine_map * map = ore_mine_solve_with_prior(f, train, W0, b0, error);
    ore_free(W0);
    ore_free(b0);
    return map;
}

ore_mine_map * ore_mine_solve(const ore_mine_form * f, const ore_mine_sums * train, const char ** error) {
    return ore_mine_solve_with_prior(f, train, NULL, NULL, error);
}

ore_status ore_mine_eval_error(const ore_mine_sums * val, const double * Theta, int D_aug, int K, double * out_error) {
    if (!val || !Theta || !out_error || D_aug != val->D_aug || K != val->K) return ORE_ERR_INVALID;
    if (!mine_sums_all_finite(val)) return ORE_ERR_INVALID;

    const size_t n_kd = (size_t) K * (size_t) D_aug;
    for (size_t i = 0; i < n_kd; ++i) {
        if (!isfinite(Theta[i])) return ORE_ERR_INVALID;
    }

    // Expand upper-triangular S into symmetric S_full [Da][Da] for fast cache-friendly NEON dots.
    double * S_full = (double *) ore_alloc((size_t) D_aug * (size_t) D_aug * sizeof(double));
    if (!S_full) return ORE_ERR_MEMORY;
    for (int i = 0; i < D_aug; ++i) {
        const double * Sr = val->S_upper + mine_tri_row_off(i, D_aug);
        for (int j = i; j < D_aug; ++j) {
            const double v                                  = Sr[j - i];
            S_full[(size_t) i * (size_t) D_aug + (size_t) j] = v;
            S_full[(size_t) j * (size_t) D_aug + (size_t) i] = v;
        }
    }

    // tr(Theta * T) = sum_{i, k} Theta[k][i] * T[i][k]
    double tr_mt = 0.0;
    for (int i = 0; i < D_aug; ++i) {
        const double * Ti = val->T + (size_t) i * (size_t) K;
        for (int k = 0; k < K; ++k) {
            tr_mt += Theta[(size_t) k * (size_t) D_aug + (size_t) i] * Ti[k];
        }
    }

    // tr(Theta * S * Theta') = sum_k sum_j Theta[k][j] * dot(Theta[k], S_full[j]),
    // blocking 4 rows of Theta at a time so each S_full row is reused 4x in L1.
    double tr_msm = 0.0;
    int    k      = 0;
    for (; k + 4 <= K; k += 4) {
        const double * t0 = Theta + (size_t) (k + 0) * (size_t) D_aug;
        const double * t1 = Theta + (size_t) (k + 1) * (size_t) D_aug;
        const double * t2 = Theta + (size_t) (k + 2) * (size_t) D_aug;
        const double * t3 = Theta + (size_t) (k + 3) * (size_t) D_aug;
        double         s0 = 0.0, s1 = 0.0, s2 = 0.0, s3 = 0.0;
        for (int j = 0; j < D_aug; ++j) {
            const double * Sj = S_full + (size_t) j * (size_t) D_aug;
            s0 += t0[j] * mine_dot_f64(t0, Sj, D_aug);
            s1 += t1[j] * mine_dot_f64(t1, Sj, D_aug);
            s2 += t2[j] * mine_dot_f64(t2, Sj, D_aug);
            s3 += t3[j] * mine_dot_f64(t3, Sj, D_aug);
        }
        tr_msm += s0 + s1 + s2 + s3;
    }
    for (; k < K; ++k) {
        const double * tk = Theta + (size_t) k * (size_t) D_aug;
        for (int j = 0; j < D_aug; ++j) {
            tr_msm += tk[j] * mine_dot_f64(tk, S_full + (size_t) j * (size_t) D_aug, D_aug);
        }
    }

    ore_free(S_full);

    const double err = val->tr_Szz - 2.0 * tr_mt + tr_msm;
    if (!isfinite(err)) return ORE_ERR_INVALID;
    *out_error = err;
    return ORE_OK;
}

ore_status ore_mine_judge(const ore_mine_form * f, const ore_mine_sums * train, const ore_mine_sums * val,
                          const ore_mine_map * candidate, int32_t today_date_days, ore_mine_judge_result * out) {
    if (!f || !train || !val || !candidate || !out) return ORE_ERR_INVALID;
    if (train->D != f->D || train->K != f->K || val->D != f->D || val->K != f->K || candidate->D != f->D ||
        candidate->K != f->K) {
        return ORE_ERR_INVALID;
    }
    memset(out, 0, sizeof(*out));

    const double step_s  = (double) f->step_ms * 0.001;
    out->total_eff_steps = train->eff_steps + val->eff_steps;
    out->learned_seconds = out->total_eff_steps * step_s;
    out->val_seconds     = val->eff_steps * step_s;

    if (ore_mine_sums_is_expired(f, train, today_date_days) || ore_mine_sums_is_expired(f, val, today_date_days)) {
        out->is_expired   = 1;
        out->use_personal = 0;
        return ORE_OK;
    }

    if (val->eff_steps <= 0.0) {
        out->use_personal = 0;
        return ORE_OK;
    }

    double err0 = 0.0;
    double err1 = 0.0;
    ore_status st = ore_mine_eval_error(val, candidate->Theta0, candidate->D_aug, candidate->K, &err0);
    if (st != ORE_OK) return st;
    st = ore_mine_eval_error(val, candidate->Theta, candidate->D_aug, candidate->K, &err1);
    if (st != ORE_OK) return st;

    const double e0_clamped = err0 > 0.0 ? err0 : 0.0;
    const double e1_clamped = err1 > 0.0 ? err1 : 0.0;
    out->err_prior          = err0;
    out->err_personal       = err1;
    out->mse_prior          = e0_clamped / val->eff_steps;
    out->mse_personal       = e1_clamped / val->eff_steps;
    out->rel_gain           = (e0_clamped > 1e-12) ? ((e0_clamped - e1_clamped) / e0_clamped) : 0.0;

    const double min_val = (double) (f->min_val_steps > 0u ? f->min_val_steps : 1u);
    const int    enough  = (out->total_eff_steps + 1e-9 >= (double) f->min_steps) && (val->eff_steps + 1e-9 >= min_val);
    const int    better  = (e0_clamped > 1e-12) && (e1_clamped < e0_clamped) && (out->rel_gain >= (double) f->judge_margin);
    out->use_personal    = (enough && better) ? 1 : 0;
    return ORE_OK;
}

ore_status ore_mine_eyes_write_personal(const char * shipped_eyes_path, const char * out_personal_eyes_path,
                                        const ore_mine_map * map, const char ** error) {
    if (!shipped_eyes_path || !*shipped_eyes_path || !out_personal_eyes_path || !*out_personal_eyes_path || !map) {
        if (error) *error = "invalid personal eyes write arguments";
        return ORE_ERR_INVALID;
    }
    if (strcmp(shipped_eyes_path, out_personal_eyes_path) == 0) {
        if (error) *error = "refusing to overwrite shipped mouth.eyes";
        return ORE_ERR_INVALID;
    }

    const size_t nw = (size_t) map->K * (size_t) map->D;
    for (size_t i = 0; i < nw; ++i) {
        if (!isfinite(map->W_f32[i])) {
            if (error) *error = "non-finite personal half.w";
            return ORE_ERR_INVALID;
        }
    }
    for (int k = 0; k < map->K; ++k) {
        if (!isfinite(map->b_f32[k])) {
            if (error) *error = "non-finite personal half.b";
            return ORE_ERR_INVALID;
        }
    }

    ore_eyes_raw_t raw;
    char           errbuf[128] = { 0 };
    if (ore_eyes_parse_raw(shipped_eyes_path, &raw, errbuf, (int) sizeof(errbuf)) != 0) {
        if (error) *error = "cannot parse shipped eyes file";
        return ORE_ERR_INVALID;
    }
    const ore_eyes_raw_tensor_t * hw = ore_eyes_find_tensor(&raw, "half.w");
    const ore_eyes_raw_tensor_t * hb = ore_eyes_find_tensor(&raw, "half.b");
    if (!hw || !hb || hw->ndim != 2 || hb->ndim != 1 || hw->shape[0] != map->K || hw->shape[1] != map->D ||
        hb->shape[0] != map->K) {
        ore_eyes_free_raw(&raw);
        if (error) *error = "shipped eyes half shape mismatch";
        return ORE_ERR_INVALID;
    }

    const size_t w_off   = (size_t) ((const uint8_t *) hw->data - raw.map);
    const size_t b_off   = (size_t) ((const uint8_t *) hb->data - raw.map);
    const size_t w_bytes = nw * sizeof(float);
    const size_t b_bytes = (size_t) map->K * sizeof(float);
    if (w_off + w_bytes > raw.map_sz || b_off + b_bytes > raw.map_sz) {
        ore_eyes_free_raw(&raw);
        if (error) *error = "shipped eyes tensor bounds error";
        return ORE_ERR_INVALID;
    }

    uint8_t * copy = (uint8_t *) malloc(raw.map_sz);
    if (!copy) {
        ore_eyes_free_raw(&raw);
        if (error) *error = "out of memory";
        return ORE_ERR_MEMORY;
    }
    memcpy(copy, raw.map, raw.map_sz);
    memcpy(copy + w_off, map->W_f32, w_bytes);
    memcpy(copy + b_off, map->b_f32, b_bytes);
    const size_t total_bytes = raw.map_sz;
    ore_eyes_free_raw(&raw);

    // Remove any stale .e1 cache beside the personal copy before/after atomic swap.
    const size_t oplen = strlen(out_personal_eyes_path);
    char *       e1    = (char *) malloc(oplen + 8u);
    if (e1) snprintf(e1, oplen + 8u, "%s.e1", out_personal_eyes_path);

    if (e1) mine_unlink_path(e1);
    const int ok = mine_write_atomic(out_personal_eyes_path, copy, total_bytes);
    free(copy);
    if (e1) {
        mine_unlink_path(e1);
        free(e1);
    }
    if (!ok) {
        if (error) *error = "failed writing personal eyes copy";
        return ORE_ERR_INVALID;
    }
    return ORE_OK;
}

ore_status ore_mine_map_predict(const ore_mine_map * map, const float * h_in, int n_steps, int h_dim, float * z_out,
                                int z_dim) {
    if (!map || n_steps < 0 || h_dim != map->D || z_dim != map->K) return ORE_ERR_INVALID;
    if (n_steps == 0) return ORE_OK;
    if (!h_in || !z_out) return ORE_ERR_INVALID;

    const size_t total_in = (size_t) n_steps * (size_t) h_dim;
    for (size_t i = 0; i < total_in; ++i) {
        if (!isfinite(h_in[i])) return ORE_ERR_INVALID;
    }
    for (int t = 0; t < n_steps; ++t) {
        mine_matvec_f32(map->W_f32, z_dim, h_dim, h_in + (size_t) t * (size_t) h_dim, map->b_f32,
                        z_out + (size_t) t * (size_t) z_dim);
    }
    return ORE_OK;
}

ore_status ore_mine_map_apply(const ore_mine_map * map, float * vec_inout, int n_steps, int dim) {
    if (!map || n_steps < 0 || dim != map->D || map->D != map->K) return ORE_ERR_INVALID;
    if (n_steps == 0) return ORE_OK;
    if (!vec_inout) return ORE_ERR_INVALID;

    const size_t total = (size_t) n_steps * (size_t) dim;
    for (size_t i = 0; i < total; ++i) {
        if (!isfinite(vec_inout[i])) return ORE_ERR_INVALID;
    }
    float tmp[ORMINE_MAX_K];
    for (int t = 0; t < n_steps; ++t) {
        float * v = vec_inout + (size_t) t * (size_t) dim;
        mine_matvec_f32(map->W_f32, dim, dim, v, map->b_f32, tmp);
        memcpy(v, tmp, (size_t) dim * sizeof(float));
    }
    return ORE_OK;
}
