// ore_sync.c - Streaming 40 ms audio-visual sync engine.
//
// Plain C11, no per-file compiler flags: portable scalar kernels always live
// here, with ARM64 NEON and optional GCC/Clang x86-64 AVX2+FMA fast paths
// selected via function target attributes and runtime CPU probing.
//
// One contiguous arena per session (`ore_sync_open`), zero heap allocation
// while streaming, and read-only shared model weights opened from memory or a
// local file. See include/ore_sync.h for the public interface.
#include "ore_sync.h"
#include "ore_sync_internal.h"

#include "ore_base.h"
#include "ore_kernels.h"

#include <stdio.h>
#include <stdlib.h>

#if !defined(_WIN32)
#include <sys/stat.h>
#endif

#if ORE_ARM64
#include <arm_neon.h>
#endif

#define ORE_SYNC_PI 3.14159265358979323846

// ---- Fixed model dimensions (verified against BTS1 weight header) -----------

enum {
    SYNC_SR           = ORE_SYNC_SAMPLE_RATE,
    SYNC_HOP          = ORE_SYNC_HOP_SAMPLES,
    SYNC_SUB_HOP      = 160,
    SYNC_WIN_SAMPLES  = 400,
    SYNC_HIST_SAMPLES = 240,
    SYNC_FFT_N        = 512,
    SYNC_FFT_BINS     = 257,
    SYNC_NMEL         = 20,
    SYNC_MOUTH_N      = ORE_SYNC_MOUTH_PIXELS,
    SYNC_NPC          = 24,
    SYNC_H_SYNC       = 40,
    SYNC_D_SYNC       = 24,
    SYNC_H_ART        = 24,
    SYNC_D_CCA        = 8,
    SYNC_D_VIS_SYNC   = 56,   // 8 + 2 * 24
    SYNC_D_AUD_SYNC   = 44,   // 20 + 20 + 4
    SYNC_D_ART        = 22,
    SYNC_D_WORD       = 20,
    SYNC_D_VAD        = 11,
    SYNC_D_AUD        = 6,
    SYNC_D_VOICED     = 9,
    SYNC_MAX_LAG      = ORE_SYNC_MAX_LAG,
    SYNC_NLAGS        = 25,   // -12..+12
    SYNC_DELAY_WIN    = 38,   // 1.52 s sliding window for lag voting
    SYNC_WIN_MAX      = 100,  // 4.00 s max sync horizon
    SYNC_LAG_RING     = 16,   // >= SYNC_MAX_LAG + 1, power of 2
    SYNC_HDR_BYTES    = 80,
    SYNC_N_FLOATS     = 48140,
};

// ---- Plain C11 scalar kernels -----------------------------------------------

static float dot_f32_generic(const float * a, const float * b, int n) {
    float s0 = 0.0f, s1 = 0.0f, s2 = 0.0f, s3 = 0.0f;
    int   i  = 0;
    for (; i + 4 <= n; i += 4) {
        s0 += a[i]     * b[i];
        s1 += a[i + 1] * b[i + 1];
        s2 += a[i + 2] * b[i + 2];
        s3 += a[i + 3] * b[i + 3];
    }
    float sum = (s0 + s1) + (s2 + s3);
    for (; i < n; ++i) sum += a[i] * b[i];
    return sum;
}

static void matvec_add_generic(const float * W, const float * x, const float * bias,
                               float * y, int out_dim, int in_dim) {
    for (int r = 0; r < out_dim; ++r) {
        const float s = dot_f32_generic(W + (size_t) r * (size_t) in_dim, x, in_dim);
        y[r]          = bias ? (s + bias[r]) : s;
    }
}

static void rmsnorm_generic(const float * x, const float * g, float * y, int n) {
    const float ss  = dot_f32_generic(x, x, n);
    const float inv = 1.0f / sqrtf(ss / (float) n + 1e-5f);
    for (int i = 0; i < n; ++i) y[i] = x[i] * inv * g[i];
}

static const sync_kernels sync_kernels_generic = {
    "generic",
    dot_f32_generic,
    matvec_add_generic,
    rmsnorm_generic,
};

// ---- ARM64 NEON fast path ---------------------------------------------------

#if ORE_ARM64
static float dot_f32_neon(const float * a, const float * b, int n) {
    float32x4_t acc0 = vdupq_n_f32(0.0f);
    float32x4_t acc1 = vdupq_n_f32(0.0f);
    int         i    = 0;
    for (; i + 8 <= n; i += 8) {
        acc0 = vfmaq_f32(acc0, vld1q_f32(a + i),     vld1q_f32(b + i));
        acc1 = vfmaq_f32(acc1, vld1q_f32(a + i + 4), vld1q_f32(b + i + 4));
    }
    acc0 = vaddq_f32(acc0, acc1);
    for (; i + 4 <= n; i += 4) {
        acc0 = vfmaq_f32(acc0, vld1q_f32(a + i), vld1q_f32(b + i));
    }
    float sum = vaddvq_f32(acc0);
    for (; i < n; ++i) sum += a[i] * b[i];
    return sum;
}

static void matvec_add_neon(const float * W, const float * x, const float * bias,
                            float * y, int out_dim, int in_dim) {
    for (int r = 0; r < out_dim; ++r) {
        const float s = dot_f32_neon(W + (size_t) r * (size_t) in_dim, x, in_dim);
        y[r]          = bias ? (s + bias[r]) : s;
    }
}

static void rmsnorm_neon(const float * x, const float * g, float * y, int n) {
    const float ss   = dot_f32_neon(x, x, n);
    const float inv  = 1.0f / sqrtf(ss / (float) n + 1e-5f);
    float32x4_t vinv = vdupq_n_f32(inv);
    int         i    = 0;
    for (; i + 4 <= n; i += 4) {
        float32x4_t vx = vld1q_f32(x + i);
        float32x4_t vg = vld1q_f32(g + i);
        vst1q_f32(y + i, vmulq_f32(vmulq_f32(vx, vinv), vg));
    }
    for (; i < n; ++i) y[i] = x[i] * inv * g[i];
}

static const sync_kernels sync_kernels_neon = {
    "neon",
    dot_f32_neon,
    matvec_add_neon,
    rmsnorm_neon,
};
#endif

static const sync_kernels * pick_sync_kernels(const char * name) {
    if (name != NULL) {
        if (strcmp(name, "generic") == 0) return &sync_kernels_generic;
#if ORE_ARM64
        if (strcmp(name, "neon") == 0) return &sync_kernels_neon;
#endif
#if ORE_SYNC_HAVE_AVX2
        if (strcmp(name, "avx2") == 0) {
            return ore_kernels_named("avx2") != NULL ? &ore_sync_kernels_avx2 : NULL;
        }
#endif
        return NULL;
    }
#if ORE_ARM64
    return &sync_kernels_neon;
#elif ORE_SYNC_HAVE_AVX2
    if (ore_kernels_named("avx2") != NULL) return &ore_sync_kernels_avx2;
    return &sync_kernels_generic;
#else
    return &sync_kernels_generic;
#endif
}

// ---- Model & single-arena streaming state -----------------------------------

struct ore_sync_model {
    float thr_word;
    float thr_vad;
    float thr_aud;
    float thr_whisp;

    float V_pca[SYNC_NPC * SYNC_MOUTH_N];
    float Av_cca[SYNC_D_CCA * 234];
    float Aq_cca[SYNC_D_CCA * 60];

    // v_sync: 56 -> 40, blocks d=(1,2,4), -> 24
    float vs_W_in[SYNC_H_SYNC * SYNC_D_VIS_SYNC], vs_b_in[SYNC_H_SYNC], vs_g_in[SYNC_H_SYNC];
    float vs_g[3][SYNC_H_SYNC], vs_W[3][SYNC_H_SYNC * 3 * SYNC_H_SYNC], vs_b[3][SYNC_H_SYNC];
    float vs_g_out[SYNC_H_SYNC], vs_W_emb[SYNC_D_SYNC * SYNC_H_SYNC], vs_b_emb[SYNC_D_SYNC];

    // a_sync: 44 -> 40, blocks d=(1,2,4), -> 24
    float as_W_in[SYNC_H_SYNC * SYNC_D_AUD_SYNC], as_b_in[SYNC_H_SYNC], as_g_in[SYNC_H_SYNC];
    float as_g[3][SYNC_H_SYNC], as_W[3][SYNC_H_SYNC * 3 * SYNC_H_SYNC], as_b[3][SYNC_H_SYNC];
    float as_g_out[SYNC_H_SYNC], as_W_emb[SYNC_D_SYNC * SYNC_H_SYNC], as_b_emb[SYNC_D_SYNC];

    // art_net: 22 -> 24, blocks d=(1,3), -> vs, vf
    float ar_W_in[SYNC_H_ART * SYNC_D_ART], ar_b_in[SYNC_H_ART], ar_g_in[SYNC_H_ART];
    float ar_g[2][SYNC_H_ART], ar_W[2][SYNC_H_ART * 3 * SYNC_H_ART], ar_b[2][SYNC_H_ART];
    float ar_g_out[SYNC_H_ART];
    float ar_W_vs[SYNC_H_ART], ar_b_vs;
    float ar_W_vf[SYNC_H_ART], ar_b_vf;

    // Linear fusion heads
    float word_w[SYNC_D_WORD], word_b;
    float vad_w[SYNC_D_VAD], vad_b;
    float aud_w[SYNC_D_AUD], aud_b;
    float voiced_w[SYNC_D_VOICED], voiced_b;

    // Precomputed DSP tables
    float   hann[SYNC_WIN_SAMPLES];
    float   fft_cos[SYNC_FFT_N / 2], fft_sin[SYNC_FFT_N / 2];
    int     mel_start[SYNC_NMEL], mel_len[SYNC_NMEL];
    float   mel_w[SYNC_NMEL][SYNC_FFT_BINS];
    uint8_t inner_idx[48];
    uint8_t border_idx[112];
    float   bq_syll[5];
    float   bq_chew[5];
};

typedef struct {
    float buf[9][SYNC_H_SYNC];  // max 2*d + 1 = 9 for d = 4
    int   pos;
    int   inited;
} sync_dil_ring40;

typedef struct {
    float buf[7][SYNC_H_ART];   // max 2*d + 1 = 7 for d = 3
    int   pos;
    int   inited;
} sync_dil_ring24;

typedef struct {
    double cxy[SYNC_NLAGS], cxx[SYNC_NLAGS], cyy[SYNC_NLAGS], cww[SYNC_NLAGS];
    double vote_num[SYNC_NLAGS], vote_den[SYNC_NLAGS];
    float  win_xy[SYNC_DELAY_WIN][SYNC_NLAGS];
    float  win_xx[SYNC_DELAY_WIN][SYNC_NLAGS];
    float  win_yy[SYNC_DELAY_WIN][SYNC_NLAGS];
    float  win_ww[SYNC_DELAY_WIN][SYNC_NLAGS];
    double run_xy[SYNC_NLAGS], run_xx[SYNC_NLAGS], run_yy[SYNC_NLAGS], run_ww[SYNC_NLAGS];
    int    win_pos;

    float  s_xy[SYNC_WIN_MAX][SYNC_NLAGS];
    float  s_xx[SYNC_WIN_MAX][SYNC_NLAGS];
    float  s_yy[SYNC_WIN_MAX][SYNC_NLAGS];
    double h_xy[4][SYNC_NLAGS], h_xx[4][SYNC_NLAGS], h_yy[4][SYNC_NLAGS];
    int    s_pos;
} sync_lag_stats;

// Single contiguous arena for the entire streaming session.
struct ore_sync {
    const ore_sync_model * m;
    const sync_kernels *   k;
    int                    frame_idx;
    int                    seen_frames;
    int                    active_frames;
    int                    locked_lag;
    int                    use_locked_lag;

    // Audio streaming state
    float pcm_hist[SYNC_HIST_SAMPLES];
    float prev_log_mel_sf[SYNC_NMEL];
    int   aud_sf_inited;
    int   aud_inited;
    float mu_m[SYNC_NMEL], var_m[SYNC_NMEL], prev_mel[SYNC_NMEL];
    float mu_b[4];
    float nf_sp, nf_vo, ema_evo, ema_evo2;

    // Visual streaming state
    int   vis_inited;
    float ema_op, ema_wd, ema_op_slow, ema_wd_slow, ema_dark;
    float prev_op, prev_wd, prev_dop, prev_dark;
    float ema_m[SYNC_MOUTH_N], prev_m[SYNC_MOUTH_N];
    float prev_z[SYNC_NPC];
    int   z_inited;
    float bq_syll_st[4], bq_chew_st[4], bq_dsyll_st[4];
    float ema_esyll, ema_echew, ema_edsyll;
    float op_ring[32];
    int   op_ring_pos;

    // CCA causal context rings
    float cca_v_ring[9][26];
    int   cca_v_pos, cca_v_inited;
    float cca_a_ring[6][SYNC_NMEL];
    int   cca_a_pos, cca_a_inited;

    // TCN streaming rings
    sync_dil_ring40 vs_ring[3];
    sync_dil_ring40 as_ring[3];
    sync_dil_ring24 ar_ring[2];

    // Causal high-pass embedding EMAs & lag ring buffers
    int     emb_inited;
    float   mu_Vt[SYNC_D_SYNC], mu_At[SYNC_D_SYNC];
    float   mu_Pc[SYNC_D_CCA],  mu_Qc[SYNC_D_CCA];
    float   ring_Vt[SYNC_LAG_RING][SYNC_D_SYNC];
    float   ring_At[SYNC_LAG_RING][SYNC_D_SYNC];
    float   ring_Pc[SYNC_LAG_RING][SYNC_D_CCA];
    float   ring_Qc[SYNC_LAG_RING][SYNC_D_CCA];
    float   ring_n2_Vt[SYNC_LAG_RING];
    float   ring_n2_At[SYNC_LAG_RING];
    float   ring_n2_Pc[SYNC_LAG_RING];
    float   ring_n2_Qc[SYNC_LAG_RING];
    float   ring_wvis[SYNC_LAG_RING];
    float   ring_waud[SYNC_LAG_RING];
    uint8_t ring_seen[SYNC_LAG_RING];
    int     lag_ring_pos;
    int     offset_fast_mode;

    // Lag accumulators for TCN and CCA
    sync_lag_stats lag_tcn;
    sync_lag_stats lag_cca;

    // Fusion causal EMAs & max ring
    int   fus_inited;
    float ema_vs_f, ema_vs_m, ema_vs_s, ema_vs_dly, ema_vf_f;
    float vs_max_ring[9];
    int   vs_max_pos;
    float ema_af_f[6], ema_af_m[6];
    float ema_vo_mod, ema_dop_f, ema_ibr_f;
    float ema_pm_wh, ema_pv_wh;
    int   prev_active;
};

// ---- Scalar helpers ---------------------------------------------------------

ORE_INLINE float sync_clipf(float x, float lo, float hi) {
    return x < lo ? lo : (x > hi ? hi : x);
}

ORE_INLINE float sync_finitef(float x) {
    return isfinite(x) ? x : 0.0f;
}

ORE_INLINE float sync_sigmoidf(float x) {
    const float z = sync_clipf(x, -30.0f, 30.0f);
    return 1.0f / (1.0f + expf(-z));
}

ORE_INLINE float sync_siluf(float x) {
    const float z = sync_clipf(x, -20.0f, 20.0f);
    return x / (1.0f + expf(-z));
}

ORE_INLINE float sync_biquad_step(float x, const float c[5], float st[4]) {
    const float y = c[0] * x + c[1] * st[0] + c[2] * st[1] - c[3] * st[2] - c[4] * st[3];
    st[1]         = st[0];
    st[0]         = x;
    st[3]         = st[2];
    st[2]         = y;
    return y;
}

static void sync_fft512(const ore_sync_model * m, float re[SYNC_FFT_N], float im[SYNC_FFT_N]) {
    for (int i = 1, j = 0; i < SYNC_FFT_N; ++i) {
        int bit = SYNC_FFT_N >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) {
            const float tr = re[i]; re[i] = re[j]; re[j] = tr;
            const float ti = im[i]; im[i] = im[j]; im[j] = ti;
        }
    }
    for (int len = 2; len <= SYNC_FFT_N; len <<= 1) {
        const int half = len >> 1;
        const int step = SYNC_FFT_N / len;
        for (int i = 0; i < SYNC_FFT_N; i += len) {
            for (int k = 0; k < half; ++k) {
                const int   tw = k * step;
                const float wr = m->fft_cos[tw];
                const float wi = m->fft_sin[tw];
                const int   u  = i + k;
                const int   v  = u + half;
                const float tr = wr * re[v] - wi * im[v];
                const float ti = wr * im[v] + wi * re[v];
                re[v]          = re[u] - tr;
                im[v]          = im[u] - ti;
                re[u] += tr;
                im[u] += ti;
            }
        }
    }
}

static void init_dsp_tables(ore_sync_model * m) {
    for (int i = 0; i < SYNC_WIN_SAMPLES; ++i) {
        m->hann[i] = (float) (0.5 - 0.5 * cos(2.0 * ORE_SYNC_PI * (double) i / (double) (SYNC_WIN_SAMPLES - 1)));
    }
    for (int k = 0; k < SYNC_FFT_N / 2; ++k) {
        const double ang = -2.0 * ORE_SYNC_PI * (double) k / (double) SYNC_FFT_N;
        m->fft_cos[k]    = (float) cos(ang);
        m->fft_sin[k]    = (float) sin(ang);
    }
    const double m_lo = 2595.0 * log10(1.0 + 80.0 / 700.0);
    const double m_hi = 2595.0 * log10(1.0 + 7600.0 / 700.0);
    double       edges[SYNC_NMEL + 2];
    for (int i = 0; i < SYNC_NMEL + 2; ++i) {
        const double mv = m_lo + (m_hi - m_lo) * (double) i / (double) (SYNC_NMEL + 1);
        edges[i]        = 700.0 * (pow(10.0, mv / 2595.0) - 1.0) * (double) SYNC_FFT_N / (double) SYNC_SR;
    }
    memset(m->mel_w, 0, sizeof(m->mel_w));
    for (int b = 0; b < SYNC_NMEL; ++b) {
        const double a = edges[b], c = edges[b + 1], d = edges[b + 2];
        int          first = -1, last = -1;
        for (int k = 0; k < SYNC_FFT_BINS; ++k) {
            const double left  = ((double) k - a) / (c - a);
            const double right = (d - (double) k) / (d - c);
            const double w     = left < right ? left : right;
            if (w > 0.0) {
                m->mel_w[b][k] = (float) w;
                if (first < 0) first = k;
                last = k;
            }
        }
        m->mel_start[b] = first >= 0 ? first : 0;
        m->mel_len[b]   = first >= 0 ? (last - first + 1) : 0;
    }
    int ni = 0, nb = 0;
    for (int r = 0; r < ORE_SYNC_MOUTH_H; ++r) {
        for (int c = 0; c < ORE_SYNC_MOUTH_W; ++c) {
            const uint8_t idx = (uint8_t) (r * ORE_SYNC_MOUTH_W + c);
            if (r >= 4 && r < 10 && c >= 5 && c < 13) m->inner_idx[ni++] = idx;
            if (r < 2 || r >= 12 || c < 2 || c >= 16) m->border_idx[nb++] = idx;
        }
    }
    const double freqs[2] = { 4.5, 1.35 };
    const double qs[2]    = { 1.0, 1.4 };
    float *      dsts[2]  = { m->bq_syll, m->bq_chew };
    for (int i = 0; i < 2; ++i) {
        const double w0    = 2.0 * ORE_SYNC_PI * freqs[i] / 25.0;
        const double alpha = sin(w0) / (2.0 * qs[i]);
        const double cw    = cos(w0);
        const double a0    = 1.0 + alpha;
        dsts[i][0]         = (float) (alpha / a0);
        dsts[i][1]         = 0.0f;
        dsts[i][2]         = (float) (-alpha / a0);
        dsts[i][3]         = (float) ((-2.0 * cw) / a0);
        dsts[i][4]         = (float) ((1.0 - alpha) / a0);
    }
}

// ---- Model loading (memory and file) ----------------------------------------

static void set_err(const char ** error, const char * msg) {
    if (error) *error = msg;
}

static int read_mem_f32(const uint8_t ** p, const uint8_t * end, float * dst, size_t n) {
    const size_t bytes = n * sizeof(float);
    if ((size_t) (end - *p) < bytes) return -1;
    memcpy(dst, *p, bytes);
    *p += bytes;
    for (size_t i = 0; i < n; ++i) {
        if (!isfinite(dst[i])) return -1;
    }
    return 0;
}

ore_sync_model * ore_sync_model_open_memory(const void * bytes, size_t size, const char ** error) {
    if (!bytes) {
        set_err(error, "ore_sync: NULL weights buffer");
        return NULL;
    }
    if (size != ORE_SYNC_WEIGHT_BYTES) {
        set_err(error, "ore_sync: unexpected weights byte size");
        return NULL;
    }

    const uint8_t * p   = (const uint8_t *) bytes;
    const uint8_t * end = p + size;
    if (memcmp(p, "BTS1", 4) != 0) {
        set_err(error, "ore_sync: invalid BTS1 magic");
        return NULL;
    }
    p += 4;

    uint32_t hdr[15];
    float    thrs[4];
    memcpy(hdr, p, sizeof(hdr));
    p += sizeof(hdr);
    memcpy(thrs, p, sizeof(thrs));
    p += sizeof(thrs);

    if (hdr[0] != 1u || hdr[1] != (uint32_t) SYNC_NPC || hdr[2] != (uint32_t) SYNC_H_SYNC ||
        hdr[3] != (uint32_t) SYNC_D_SYNC || hdr[4] != (uint32_t) SYNC_H_ART || hdr[5] != (uint32_t) SYNC_D_CCA ||
        hdr[6] != (uint32_t) SYNC_D_VIS_SYNC || hdr[7] != (uint32_t) SYNC_D_AUD_SYNC ||
        hdr[8] != (uint32_t) SYNC_D_ART || hdr[9] != (uint32_t) SYNC_D_WORD || hdr[10] != (uint32_t) SYNC_D_VAD ||
        hdr[11] != (uint32_t) SYNC_D_AUD || hdr[12] != (uint32_t) SYNC_D_VOICED) {
        set_err(error, "ore_sync: incompatible model header dimensions");
        return NULL;
    }
    for (int i = 0; i < 4; ++i) {
        if (!isfinite(thrs[i])) {
            set_err(error, "ore_sync: non-finite threshold in header");
            return NULL;
        }
    }

    ore_sync_model * m = (ore_sync_model *) ore_alloc(sizeof(ore_sync_model));
    if (!m) {
        set_err(error, "ore_sync: out of memory");
        return NULL;
    }
    m->thr_word  = thrs[0];
    m->thr_vad   = thrs[1];
    m->thr_aud   = thrs[2];
    m->thr_whisp = thrs[3];

    int err = 0;
    err |= read_mem_f32(&p, end, m->V_pca, SYNC_NPC * SYNC_MOUTH_N);
    err |= read_mem_f32(&p, end, m->Av_cca, SYNC_D_CCA * 234);
    err |= read_mem_f32(&p, end, m->Aq_cca, SYNC_D_CCA * 60);

    // v_sync
    err |= read_mem_f32(&p, end, m->vs_W_in, SYNC_H_SYNC * SYNC_D_VIS_SYNC);
    err |= read_mem_f32(&p, end, m->vs_b_in, SYNC_H_SYNC);
    err |= read_mem_f32(&p, end, m->vs_g_in, SYNC_H_SYNC);
    for (int i = 0; i < 3; ++i) {
        err |= read_mem_f32(&p, end, m->vs_g[i], SYNC_H_SYNC);
        err |= read_mem_f32(&p, end, m->vs_W[i], SYNC_H_SYNC * 3 * SYNC_H_SYNC);
        err |= read_mem_f32(&p, end, m->vs_b[i], SYNC_H_SYNC);
    }
    err |= read_mem_f32(&p, end, m->vs_g_out, SYNC_H_SYNC);
    err |= read_mem_f32(&p, end, m->vs_W_emb, SYNC_D_SYNC * SYNC_H_SYNC);
    err |= read_mem_f32(&p, end, m->vs_b_emb, SYNC_D_SYNC);

    // a_sync
    err |= read_mem_f32(&p, end, m->as_W_in, SYNC_H_SYNC * SYNC_D_AUD_SYNC);
    err |= read_mem_f32(&p, end, m->as_b_in, SYNC_H_SYNC);
    err |= read_mem_f32(&p, end, m->as_g_in, SYNC_H_SYNC);
    for (int i = 0; i < 3; ++i) {
        err |= read_mem_f32(&p, end, m->as_g[i], SYNC_H_SYNC);
        err |= read_mem_f32(&p, end, m->as_W[i], SYNC_H_SYNC * 3 * SYNC_H_SYNC);
        err |= read_mem_f32(&p, end, m->as_b[i], SYNC_H_SYNC);
    }
    err |= read_mem_f32(&p, end, m->as_g_out, SYNC_H_SYNC);
    err |= read_mem_f32(&p, end, m->as_W_emb, SYNC_D_SYNC * SYNC_H_SYNC);
    err |= read_mem_f32(&p, end, m->as_b_emb, SYNC_D_SYNC);

    // art_net
    err |= read_mem_f32(&p, end, m->ar_W_in, SYNC_H_ART * SYNC_D_ART);
    err |= read_mem_f32(&p, end, m->ar_b_in, SYNC_H_ART);
    err |= read_mem_f32(&p, end, m->ar_g_in, SYNC_H_ART);
    for (int i = 0; i < 2; ++i) {
        err |= read_mem_f32(&p, end, m->ar_g[i], SYNC_H_ART);
        err |= read_mem_f32(&p, end, m->ar_W[i], SYNC_H_ART * 3 * SYNC_H_ART);
        err |= read_mem_f32(&p, end, m->ar_b[i], SYNC_H_ART);
    }
    err |= read_mem_f32(&p, end, m->ar_g_out, SYNC_H_ART);
    err |= read_mem_f32(&p, end, m->ar_W_vs, SYNC_H_ART);
    err |= read_mem_f32(&p, end, &m->ar_b_vs, 1);
    err |= read_mem_f32(&p, end, m->ar_W_vf, SYNC_H_ART);
    err |= read_mem_f32(&p, end, &m->ar_b_vf, 1);

    // Fusion heads
    err |= read_mem_f32(&p, end, m->word_w, SYNC_D_WORD);
    err |= read_mem_f32(&p, end, &m->word_b, 1);
    err |= read_mem_f32(&p, end, m->vad_w, SYNC_D_VAD);
    err |= read_mem_f32(&p, end, &m->vad_b, 1);
    err |= read_mem_f32(&p, end, m->aud_w, SYNC_D_AUD);
    err |= read_mem_f32(&p, end, &m->aud_b, 1);
    err |= read_mem_f32(&p, end, m->voiced_w, SYNC_D_VOICED);
    err |= read_mem_f32(&p, end, &m->voiced_b, 1);

    if (err != 0 || p != end) {
        ore_free(m);
        set_err(error, "ore_sync: corrupted or non-finite weights");
        return NULL;
    }

    init_dsp_tables(m);
    return m;
}

ore_sync_model * ore_sync_model_open(const char * path, const char ** error) {
    if (!path || path[0] == '\0') {
        set_err(error, "ore_sync: empty model path");
        return NULL;
    }
#if !defined(_WIN32)
    struct stat st;
    if (stat(path, &st) != 0) {
        set_err(error, "ore_sync: cannot stat weights file");
        return NULL;
    }
    if (!S_ISREG(st.st_mode)) {
        set_err(error, "ore_sync: weights path is not a regular file");
        return NULL;
    }
    if ((uint64_t) st.st_size != (uint64_t) ORE_SYNC_WEIGHT_BYTES) {
        set_err(error, "ore_sync: unexpected weights file size");
        return NULL;
    }
#endif
    FILE * fp = fopen(path, "rb");
    if (!fp) {
        set_err(error, "ore_sync: cannot open weights file");
        return NULL;
    }
    uint8_t * buf = (uint8_t *) ore_alloc(ORE_SYNC_WEIGHT_BYTES);
    if (!buf) {
        fclose(fp);
        set_err(error, "ore_sync: out of memory reading weights");
        return NULL;
    }
    const size_t nread = fread(buf, 1, ORE_SYNC_WEIGHT_BYTES, fp);
    uint8_t      extra = 0;
    const size_t nextra = fread(&extra, 1, 1, fp);
    fclose(fp);

    if (nread != ORE_SYNC_WEIGHT_BYTES || nextra != 0) {
        ore_free(buf);
        set_err(error, "ore_sync: weights file size mismatch");
        return NULL;
    }
    ore_sync_model * m = ore_sync_model_open_memory(buf, ORE_SYNC_WEIGHT_BYTES, error);
    ore_free(buf);
    return m;
}

void ore_sync_model_close(ore_sync_model * model) {
    ore_free(model);
}

void ore_sync_model_thresholds(const ore_sync_model * model, float out_thrs[4]) {
    if (!model || !out_thrs) return;
    out_thrs[0] = model->thr_word;
    out_thrs[1] = model->thr_vad;
    out_thrs[2] = model->thr_aud;
    out_thrs[3] = model->thr_whisp;
}

// ---- Session lifecycle (single contiguous arena) ----------------------------

size_t ore_sync_arena_bytes(void) {
    return sizeof(ore_sync);
}

ore_sync * ore_sync_open_kernels(const ore_sync_model * model, const char * kernel_name) {
    if (!model) return NULL;
    const sync_kernels * k = pick_sync_kernels(kernel_name);
    if (!k) return NULL;
    ore_sync * st = (ore_sync *) ore_alloc(sizeof(ore_sync));
    if (!st) return NULL;
    st->m = model;
    st->k = k;
    return st;
}

ore_sync * ore_sync_open(const ore_sync_model * model) {
    return ore_sync_open_kernels(model, NULL);
}

void ore_sync_close(ore_sync * sync) {
    ore_free(sync);
}

void ore_sync_reset(ore_sync * sync) {
    if (!sync) return;
    const ore_sync_model * m  = sync->m;
    const sync_kernels *   k  = sync->k;
    const int              ll = sync->locked_lag;
    const int              ul = sync->use_locked_lag;
    memset(sync, 0, sizeof(*sync));
    sync->m              = m;
    sync->k              = k;
    sync->locked_lag     = ll;
    sync->use_locked_lag = ul;
}

void ore_sync_set_locked_lag(ore_sync * sync, int lag_frames, int enable) {
    if (!sync) return;
    if (lag_frames < -SYNC_MAX_LAG) lag_frames = -SYNC_MAX_LAG;
    if (lag_frames > SYNC_MAX_LAG) lag_frames = SYNC_MAX_LAG;
    sync->locked_lag     = lag_frames;
    sync->use_locked_lag = enable ? 1 : 0;
}

const char * ore_sync_kernels(const ore_sync * sync) {
    return (sync && sync->k) ? sync->k->name : "generic";
}

// ---- Mouth landmark & crop conversion helpers -------------------------------

ore_sync_mouth_points ore_sync_mouth_points_from_landmarks(
    float left_x, float left_y,
    float right_x, float right_y,
    float inner_top_x, float inner_top_y,
    float inner_bot_x, float inner_bot_y,
    float face_width, float face_height) {
    ore_sync_mouth_points out = { 0.0f, 0.0f };
    if (!isfinite(face_width) || !isfinite(face_height) || face_width <= 1e-6f || face_height <= 1e-6f) {
        return out;
    }
    const float dx_w = sync_finitef(right_x) - sync_finitef(left_x);
    const float dy_w = sync_finitef(right_y) - sync_finitef(left_y);
    const float dx_o = sync_finitef(inner_bot_x) - sync_finitef(inner_top_x);
    const float dy_o = sync_finitef(inner_bot_y) - sync_finitef(inner_top_y);
    out.width        = sqrtf(dx_w * dx_w + dy_w * dy_w) / face_width;
    out.opening      = sqrtf(dx_o * dx_o + dy_o * dy_o) / face_height;
    return out;
}

static void downsample_4x4_subrect(const uint8_t * img, int stride, int top, int left,
                                   uint8_t out_18x14[ORE_SYNC_MOUTH_PIXELS]) {
    for (int r = 0; r < ORE_SYNC_MOUTH_H; ++r) {
        const int y0 = top + r * 4;
        for (int c = 0; c < ORE_SYNC_MOUTH_W; ++c) {
            const int x0  = left + c * 4;
            int       sum = 0;
            for (int dy = 0; dy < 4; ++dy) {
                const uint8_t * row = img + (size_t) (y0 + dy) * (size_t) stride + (size_t) x0;
                sum += (int) row[0] + (int) row[1] + (int) row[2] + (int) row[3];
            }
            out_18x14[r * ORE_SYNC_MOUTH_W + c] = (uint8_t) ((sum + 8) >> 4);
        }
    }
}

void ore_sync_crop96_to_18x14(const uint8_t * crop96, uint8_t out_18x14[ORE_SYNC_MOUTH_PIXELS]) {
    if (!crop96 || !out_18x14) return;
    downsample_4x4_subrect(crop96, ORE_SYNC_CROP96_SIZE, 24, 12, out_18x14);
}

void ore_sync_crop88_to_18x14(const uint8_t * crop88, uint8_t out_18x14[ORE_SYNC_MOUTH_PIXELS]) {
    if (!crop88 || !out_18x14) return;
    downsample_4x4_subrect(crop88, ORE_SYNC_CROP88_SIZE, 20, 8, out_18x14);
}

// Intensity-cavity fallback when `ore_mouth` / Vision points are not supplied.
static ore_sync_mouth_points proxy_points_from_mouth(const ore_sync_model * m,
                                                     const uint8_t mouth[SYNC_MOUTH_N]) {
    ore_sync_mouth_points p = { 0.0f, 0.25f };
    if (!mouth) return p;
    float sum_in = 0.0f, sum_bd = 0.0f;
    for (int i = 0; i < 48; ++i) sum_in += (float) mouth[m->inner_idx[i]] * (1.0f / 255.0f);
    for (int i = 0; i < 112; ++i) sum_bd += (float) mouth[m->border_idx[i]] * (1.0f / 255.0f);
    const float dark = sum_bd * (1.0f / 112.0f) - sum_in * (1.0f / 48.0f);
    // Horizontal mouth-band variance as a weak proxy for corner spread.
    float mid_mean = 0.0f;
    for (int r = 5; r < 9; ++r) {
        for (int c = 2; c < 16; ++c) mid_mean += (float) mouth[r * 18 + c] * (1.0f / 255.0f);
    }
    mid_mean *= (1.0f / 56.0f);
    float w_spread = 0.0f, w_sum = 1e-4f;
    for (int r = 5; r < 9; ++r) {
        for (int c = 2; c < 16; ++c) {
            const float px = (float) mouth[r * 18 + c] * (1.0f / 255.0f);
            const float d  = mid_mean - px;
            if (d > 0.0f) {
                w_spread += d * fabsf((float) c - 8.5f);
                w_sum += d;
            }
        }
    }
    p.opening = sync_clipf(0.015f + 0.12f * dark, 0.0f, 0.18f);
    p.width   = sync_clipf(0.20f + 0.02f * (w_spread / w_sum), 0.15f, 0.45f);
    return p;
}

// ---- Internal streaming sub-steps -------------------------------------------

static void step_tcn40(const sync_kernels * k,
                       const float * x_in, int d_in,
                       const float * W_in, const float * b_in, const float * g_in,
                       const float g_blk[3][SYNC_H_SYNC],
                       const float W_blk[3][SYNC_H_SYNC * 3 * SYNC_H_SYNC],
                       const float b_blk[3][SYNC_H_SYNC],
                       const float * g_out, const float * W_emb, const float * b_emb,
                       sync_dil_ring40 rings[3], float out_emb[SYNC_D_SYNC]) {
    static const int dils[3] = { 1, 2, 4 };
    float            h_pre[SYNC_H_SYNC], h_n[SYNC_H_SYNC], h[SYNC_H_SYNC];
    float            cat[3 * SYNC_H_SYNC], z[SYNC_H_SYNC];

    k->matvec_add(W_in, x_in, b_in, h_pre, SYNC_H_SYNC, d_in);
    k->rmsnorm(h_pre, g_in, h_n, SYNC_H_SYNC);
    for (int i = 0; i < SYNC_H_SYNC; ++i) h[i] = sync_siluf(h_n[i]);

    for (int b = 0; b < 3; ++b) {
        const int         d   = dils[b];
        const int         cap = 2 * d + 1;
        sync_dil_ring40 * rg  = &rings[b];
        k->rmsnorm(h, g_blk[b], h_n, SYNC_H_SYNC);
        if (!rg->inited) {
            for (int j = 0; j < cap; ++j) memcpy(rg->buf[j], h_n, sizeof(h_n));
            rg->pos    = 0;
            rg->inited = 1;
        } else {
            rg->pos = (rg->pos + 1) % cap;
            memcpy(rg->buf[rg->pos], h_n, sizeof(h_n));
        }
        const int p0 = rg->pos;
        const int p1 = (p0 + cap - d) % cap;
        const int p2 = (p0 + cap - 2 * d) % cap;
        memcpy(cat,                   rg->buf[p0], sizeof(h_n));
        memcpy(cat + SYNC_H_SYNC,     rg->buf[p1], sizeof(h_n));
        memcpy(cat + 2 * SYNC_H_SYNC, rg->buf[p2], sizeof(h_n));

        k->matvec_add(W_blk[b], cat, b_blk[b], z, SYNC_H_SYNC, 3 * SYNC_H_SYNC);
        for (int i = 0; i < SYNC_H_SYNC; ++i) h[i] += sync_siluf(z[i]);
    }
    k->rmsnorm(h, g_out, h_n, SYNC_H_SYNC);
    k->matvec_add(W_emb, h_n, b_emb, out_emb, SYNC_D_SYNC, SYNC_H_SYNC);
}

static void step_artnet(const sync_kernels * k, const ore_sync_model * m,
                        const float x_in[SYNC_D_ART], sync_dil_ring24 rings[2],
                        float * out_vs, float * out_vf) {
    static const int dils[2] = { 1, 3 };
    float            h_pre[SYNC_H_ART], h_n[SYNC_H_ART], h[SYNC_H_ART], h_b0[SYNC_H_ART];
    float            cat[3 * SYNC_H_ART], z[SYNC_H_ART];

    k->matvec_add(m->ar_W_in, x_in, m->ar_b_in, h_pre, SYNC_H_ART, SYNC_D_ART);
    k->rmsnorm(h_pre, m->ar_g_in, h_n, SYNC_H_ART);
    for (int i = 0; i < SYNC_H_ART; ++i) h[i] = sync_siluf(h_n[i]);

    for (int b = 0; b < 2; ++b) {
        const int         d   = dils[b];
        const int         cap = 2 * d + 1;
        sync_dil_ring24 * rg  = &rings[b];
        k->rmsnorm(h, m->ar_g[b], h_n, SYNC_H_ART);
        if (!rg->inited) {
            for (int j = 0; j < cap; ++j) memcpy(rg->buf[j], h_n, sizeof(h_n));
            rg->pos    = 0;
            rg->inited = 1;
        } else {
            rg->pos = (rg->pos + 1) % cap;
            memcpy(rg->buf[rg->pos], h_n, sizeof(h_n));
        }
        const int p0 = rg->pos;
        const int p1 = (p0 + cap - d) % cap;
        const int p2 = (p0 + cap - 2 * d) % cap;
        memcpy(cat,                  rg->buf[p0], sizeof(h_n));
        memcpy(cat + SYNC_H_ART,     rg->buf[p1], sizeof(h_n));
        memcpy(cat + 2 * SYNC_H_ART, rg->buf[p2], sizeof(h_n));

        k->matvec_add(m->ar_W[b], cat, m->ar_b[b], z, SYNC_H_ART, 3 * SYNC_H_ART);
        for (int i = 0; i < SYNC_H_ART; ++i) h[i] += sync_siluf(z[i]);
        if (b == 0) memcpy(h_b0, h, sizeof(h));
    }
    k->rmsnorm(h, m->ar_g_out, h_n, SYNC_H_ART);
    *out_vs = k->dot_f32(m->ar_W_vs, h_n, SYNC_H_ART) + m->ar_b_vs;
    *out_vf = k->dot_f32(m->ar_W_vf, h_b0, SYNC_H_ART) + m->ar_b_vf;
}

static void update_lag_stats(const sync_kernels * k, sync_lag_stats * ls, int t, int dim, int stride,
                             const float * ring_P,
                             const float * ring_Q,
                             const float ring_n2_P[SYNC_LAG_RING],
                             const float ring_n2_Q[SYNC_LAG_RING],
                             const uint8_t ring_seen[SYNC_LAG_RING],
                             const float ring_wvis[SYNC_LAG_RING],
                             const float ring_waud[SYNC_LAG_RING],
                             int cur_pos,
                             int skip_horizons) {
    static const int wins[4] = { 12, 25, 50, 100 };
    const int        wp      = ls->win_pos;
    const int        sp      = ls->s_pos;

    for (int li = 0; li < SYNC_NLAGS; ++li) {
        const int L    = li - SYNC_MAX_LAG;
        const int absL = L >= 0 ? L : -L;
        float     xy = 0.0f, xx = 0.0f, yy = 0.0f, w = 0.0f;
        float     sxy = 0.0f, sxx = 0.0f, syy = 0.0f;

        if (t >= absL) {
            int ip, iq;
            if (L >= 0) {
                ip = cur_pos;
                iq = (cur_pos - L) & (SYNC_LAG_RING - 1);
            } else {
                ip = (cur_pos - absL) & (SYNC_LAG_RING - 1);
                iq = cur_pos;
            }
            if (ring_seen[ip]) {
                const float * p = ring_P + (size_t) ip * (size_t) stride;
                const float * q = ring_Q + (size_t) iq * (size_t) stride;
                sxy             = k->dot_f32(p, q, dim);
                sxx             = ring_n2_P[ip];
                syy             = ring_n2_Q[iq];
                w               = ring_wvis[ip] * ring_waud[iq];
                xy              = sxy * w;
                xx              = sxx * w;
                yy              = syy * w;
            }
        }

        ls->cxy[li] += (double) xy;
        ls->cxx[li] += (double) xx;
        ls->cyy[li] += (double) yy;
        ls->cww[li] += (double) w;

        ls->run_xy[li] += (double) xy - (double) ls->win_xy[wp][li];
        ls->run_xx[li] += (double) xx - (double) ls->win_xx[wp][li];
        ls->run_yy[li] += (double) yy - (double) ls->win_yy[wp][li];
        ls->run_ww[li] += (double) w  - (double) ls->win_ww[wp][li];
        ls->win_xy[wp][li] = xy;
        ls->win_xx[wp][li] = xx;
        ls->win_yy[wp][li] = yy;
        ls->win_ww[wp][li] = w;

        const double denom = ls->run_xx[li] * ls->run_yy[li];
        const double r_win = ls->run_xy[li] / sqrt(denom > 1e-7 ? denom : 1e-7);
        ls->vote_num[li] += r_win * ls->run_ww[li];
        ls->vote_den[li] += ls->run_ww[li];

        if (!skip_horizons) {
            for (int h = 0; h < 4; ++h) {
                const int old_i = (sp + SYNC_WIN_MAX - wins[h]) % SYNC_WIN_MAX;
                ls->h_xy[h][li] += (double) sxy - (double) ls->s_xy[old_i][li];
                ls->h_xx[h][li] += (double) sxx - (double) ls->s_xx[old_i][li];
                ls->h_yy[h][li] += (double) syy - (double) ls->s_yy[old_i][li];
            }
            ls->s_xy[sp][li] = sxy;
            ls->s_xx[sp][li] = sxx;
            ls->s_yy[sp][li] = syy;
        }
    }

    ls->win_pos = (wp + 1) % SYNC_DELAY_WIN;
    if (!skip_horizons) ls->s_pos = (sp + 1) % SYNC_WIN_MAX;
}

ORE_INLINE float lag_corr_horizon(const sync_lag_stats * ls, int h, int lag) {
    if (lag < -SYNC_MAX_LAG) lag = -SYNC_MAX_LAG;
    if (lag > SYNC_MAX_LAG) lag = SYNC_MAX_LAG;
    const int    li = lag + SYNC_MAX_LAG;
    const double d  = ls->h_xx[h][li] * ls->h_yy[h][li];
    return (float) (ls->h_xy[h][li] / sqrt(d > 1e-8 ? d : 1e-8));
}

static void read_4horizon_smooth(const sync_lag_stats * ls, int lag,
                                 float * s12, float * s25, float * s50, float * s100,
                                 float * prom50_m, float * prom50_x, float * prom100) {
    float * dsts[4] = { s12, s25, s50, s100 };
    for (int h = 0; h < 4; ++h) {
        const float lm = lag_corr_horizon(ls, h, lag - 1);
        const float l0 = lag_corr_horizon(ls, h, lag);
        const float lp = lag_corr_horizon(ls, h, lag + 1);
        *dsts[h]       = 0.5f * l0 + 0.25f * lm + 0.25f * lp;
    }
    const int offs[4] = { -7, -4, 4, 7 };
    float     sum50 = 0.0f, max50 = -2.0f, sum100 = 0.0f;
    int       cnt = 0;
    for (int j = 0; j < 4; ++j) {
        const int ol = lag + offs[j];
        if (ol >= -SYNC_MAX_LAG && ol <= SYNC_MAX_LAG) {
            const float v50  = lag_corr_horizon(ls, 2, ol);
            const float v100 = lag_corr_horizon(ls, 3, ol);
            sum50 += v50;
            if (v50 > max50) max50 = v50;
            sum100 += v100;
            cnt++;
        }
    }
    const float invc = cnt > 0 ? (1.0f / (float) cnt) : 0.0f;
    *prom50_m        = *s50 - sum50 * invc;
    *prom50_x        = *s50 - (cnt > 0 ? max50 : 0.0f);
    *prom100         = *s100 - sum100 * invc;
}

static void sort_small(float * a, int n) {
    for (int i = 1; i < n; ++i) {
        const float v = a[i];
        int         j = i - 1;
        while (j >= 0 && a[j] > v) {
            a[j + 1] = a[j];
            --j;
        }
        a[j + 1] = v;
    }
}

static float median_small(float * a, int n) {
    if (n <= 0) return 0.0f;
    sort_small(a, n);
    return (n & 1) ? a[n >> 1] : 0.5f * (a[(n >> 1) - 1] + a[n >> 1]);
}

// ---- Core shared step -------------------------------------------------------

static void sync_core_step(ore_sync * st,
                           const float mel_norm[SYNC_NMEL],
                           const float mel_delta[SYNC_NMEL],
                           const float b4_hp[4],
                           const float aud_aux[9],
                           const float lip254[254],
                           const float v_aux[18],
                           int seen,
                           ore_sync_frame * out) {
    const ore_sync_model * m = st->m;
    const sync_kernels *   k = st->k;
    const int              t = st->frame_idx;

    // 1. Shared 24-dim PCA mouth projection & frame-difference
    float z[SYNC_NPC], dz[SYNC_NPC];
    k->matvec_add(m->V_pca, lip254 + 2, NULL, z, SYNC_NPC, SYNC_MOUTH_N);
    if (!st->z_inited) {
        memset(dz, 0, sizeof(dz));
        memcpy(st->prev_z, z, sizeof(z));
        st->z_inited = 1;
    } else {
        for (int i = 0; i < SYNC_NPC; ++i) {
            dz[i]        = z[i] - st->prev_z[i];
            st->prev_z[i] = z[i];
        }
    }

    // 2. Build SyncTCN inputs (56 vis, 44 aud) & ArticNet input (22)
    float v_sync_in[SYNC_D_VIS_SYNC];
    v_sync_in[0] = v_aux[0];  v_sync_in[1] = v_aux[1];
    v_sync_in[2] = v_aux[2];  v_sync_in[3] = v_aux[3];
    v_sync_in[4] = v_aux[4];  v_sync_in[5] = v_aux[10];
    v_sync_in[6] = v_aux[12]; v_sync_in[7] = v_aux[16];
    for (int i = 0; i < SYNC_NPC; ++i) {
        v_sync_in[8 + i]            = sync_clipf(z[i], -6.0f, 6.0f);
        v_sync_in[8 + SYNC_NPC + i] = sync_clipf(dz[i], -6.0f, 6.0f);
    }

    float a_sync_in[SYNC_D_AUD_SYNC];
    memcpy(a_sync_in,      mel_norm,  SYNC_NMEL * sizeof(float));
    memcpy(a_sync_in + 20, mel_delta, SYNC_NMEL * sizeof(float));
    memcpy(a_sync_in + 40, b4_hp,     4 * sizeof(float));

    float ss0 = 0.0f, ss1 = 0.0f, ss2 = 0.0f, max_dz = 0.0f;
    for (int i = 0; i < 6; ++i)   { ss0 += dz[i] * dz[i]; const float ad = fabsf(dz[i]); if (ad > max_dz) max_dz = ad; }
    for (int i = 6; i < 14; ++i)  { ss1 += dz[i] * dz[i]; const float ad = fabsf(dz[i]); if (ad > max_dz) max_dz = ad; }
    for (int i = 14; i < 24; ++i) { ss2 += dz[i] * dz[i]; const float ad = fabsf(dz[i]); if (ad > max_dz) max_dz = ad; }

    float art_in[SYNC_D_ART];
    art_in[0]  = fabsf(v_aux[0]);
    art_in[1]  = fabsf(v_aux[2]);
    art_in[2]  = v_aux[2];
    art_in[3]  = fabsf(v_aux[3]);
    art_in[4]  = fabsf(v_aux[10]);
    art_in[5]  = v_aux[4];
    art_in[6]  = v_aux[5];
    art_in[7]  = v_aux[6];
    art_in[8]  = v_aux[5] / (v_aux[6] + 0.08f);
    art_in[9]  = v_aux[7];
    art_in[10] = fabsf(v_aux[8]);
    art_in[11] = fabsf(v_aux[9]);
    art_in[12] = sqrtf(ss0 / 6.0f + 1e-6f);
    art_in[13] = sqrtf(ss1 / 8.0f + 1e-6f);
    art_in[14] = sqrtf(ss2 / 10.0f + 1e-6f);
    art_in[15] = max_dz;
    art_in[16] = v_aux[12];
    art_in[17] = v_aux[13];
    art_in[18] = v_aux[14];
    art_in[19] = v_aux[15];
    art_in[20] = fabsf(v_aux[16]);
    art_in[21] = v_aux[17];
    for (int i = 0; i < SYNC_D_ART; ++i) art_in[i] = sync_clipf(art_in[i], -6.0f, 6.0f);

    // 3. Forward pass through SyncTCN (visual + audio) and ArticNet
    float Vt[SYNC_D_SYNC], At[SYNC_D_SYNC], vs_logit = 0.0f, vf_logit = 0.0f;
    step_tcn40(k, v_sync_in, SYNC_D_VIS_SYNC, m->vs_W_in, m->vs_b_in, m->vs_g_in,
               m->vs_g, m->vs_W, m->vs_b, m->vs_g_out, m->vs_W_emb, m->vs_b_emb,
               st->vs_ring, Vt);
    step_tcn40(k, a_sync_in, SYNC_D_AUD_SYNC, m->as_W_in, m->as_b_in, m->as_g_in,
               m->as_g, m->as_W, m->as_b, m->as_g_out, m->as_W_emb, m->as_b_emb,
               st->as_ring, At);
    step_artnet(k, m, art_in, st->ar_ring, &vs_logit, &vf_logit);

    // 4. Causal-Matched CCA (v[t-8..t] vs a[t-5..t-3])
    float cca_v_cur[26];
    cca_v_cur[0] = lip254[0];
    cca_v_cur[1] = lip254[1];
    memcpy(cca_v_cur + 2, z, SYNC_NPC * sizeof(float));
    if (!st->cca_v_inited) {
        for (int j = 0; j < 9; ++j) memcpy(st->cca_v_ring[j], cca_v_cur, sizeof(cca_v_cur));
        st->cca_v_pos    = 0;
        st->cca_v_inited = 1;
    } else {
        st->cca_v_pos = (st->cca_v_pos + 1) % 9;
        memcpy(st->cca_v_ring[st->cca_v_pos], cca_v_cur, sizeof(cca_v_cur));
    }
    if (!st->cca_a_inited) {
        for (int j = 0; j < 6; ++j) memcpy(st->cca_a_ring[j], mel_norm, SYNC_NMEL * sizeof(float));
        st->cca_a_pos    = 0;
        st->cca_a_inited = 1;
    } else {
        st->cca_a_pos = (st->cca_a_pos + 1) % 6;
        memcpy(st->cca_a_ring[st->cca_a_pos], mel_norm, SYNC_NMEL * sizeof(float));
    }
    float cca_v_ctx[234], cca_a_ctx[60], Pc[SYNC_D_CCA], Qc[SYNC_D_CCA];
    for (int j = 0; j < 9; ++j) {
        const int idx = (st->cca_v_pos + 9 - j) % 9;
        memcpy(cca_v_ctx + j * 26, st->cca_v_ring[idx], 26 * sizeof(float));
    }
    for (int j = 0; j < 3; ++j) {
        const int idx = (st->cca_a_pos + 6 - (3 + j)) % 6;
        memcpy(cca_a_ctx + j * SYNC_NMEL, st->cca_a_ring[idx], SYNC_NMEL * sizeof(float));
    }
    k->matvec_add(m->Av_cca, cca_v_ctx, NULL, Pc, SYNC_D_CCA, 234);
    k->matvec_add(m->Aq_cca, cca_a_ctx, NULL, Qc, SYNC_D_CCA, 60);

    // 5. Causal high-pass + soft norm compression of embeddings
    float Vth[SYNC_D_SYNC], Ath[SYNC_D_SYNC], Pch[SYNC_D_CCA], Qch[SYNC_D_CCA];
    if (!st->emb_inited) {
        memcpy(st->mu_Vt, Vt, sizeof(Vt));
        memcpy(st->mu_At, At, sizeof(At));
        memcpy(st->mu_Pc, Pc, sizeof(Pc));
        memcpy(st->mu_Qc, Qc, sizeof(Qc));
        st->emb_inited = 1;
    }
    for (int i = 0; i < SYNC_D_SYNC; ++i) {
        st->mu_Vt[i] = 0.95f * st->mu_Vt[i] + 0.05f * Vt[i];
        Vth[i]       = Vt[i] - st->mu_Vt[i];
        st->mu_At[i] = 0.95f * st->mu_At[i] + 0.05f * At[i];
        Ath[i]       = At[i] - st->mu_At[i];
    }
    for (int i = 0; i < SYNC_D_CCA; ++i) {
        st->mu_Pc[i] = 0.95f * st->mu_Pc[i] + 0.05f * Pc[i];
        Pch[i]       = Pc[i] - st->mu_Pc[i];
        st->mu_Qc[i] = 0.95f * st->mu_Qc[i] + 0.05f * Qc[i];
        Qch[i]       = Qc[i] - st->mu_Qc[i];
    }
    const float inv_vt = 1.0f / (sqrtf(k->dot_f32(Vth, Vth, SYNC_D_SYNC)) + 0.8f);
    const float inv_at = 1.0f / (sqrtf(k->dot_f32(Ath, Ath, SYNC_D_SYNC)) + 0.8f);
    const float inv_pc = 1.0f / (sqrtf(k->dot_f32(Pch, Pch, SYNC_D_CCA))  + 0.8f);
    const float inv_qc = 1.0f / (sqrtf(k->dot_f32(Qch, Qch, SYNC_D_CCA))  + 0.8f);
    for (int i = 0; i < SYNC_D_SYNC; ++i) { Vth[i] *= inv_vt; Ath[i] *= inv_at; }
    for (int i = 0; i < SYNC_D_CCA; ++i)  { Pch[i] *= inv_pc; Qch[i] *= inv_qc; }

    // 6. Causal EMAs for ArticNet, audio VAD, and delay weights
    const float af_raw[6] = {
        aud_aux[1] / 10.0f, aud_aux[2] / 10.0f, aud_aux[3],
        aud_aux[4], aud_aux[5] / 5.0f, aud_aux[6]
    };
    if (!st->fus_inited) {
        st->ema_vs_f = st->ema_vs_m = st->ema_vs_s = st->ema_vs_dly = vs_logit;
        st->ema_vf_f                                                 = vf_logit;
        for (int j = 0; j < 9; ++j) st->vs_max_ring[j] = vs_logit;
        st->vs_max_pos = 0;
        for (int j = 0; j < 6; ++j) st->ema_af_f[j] = st->ema_af_m[j] = af_raw[j];
        st->ema_vo_mod = aud_aux[8];
        st->ema_dop_f  = fabsf(v_aux[2]);
        st->ema_ibr_f  = v_aux[15];
        st->fus_inited = 1;
    } else {
        st->ema_vs_f   = 0.70f  * st->ema_vs_f   + 0.30f  * vs_logit;
        st->ema_vs_m   = 0.90f  * st->ema_vs_m   + 0.10f  * vs_logit;
        st->ema_vs_s   = 0.965f * st->ema_vs_s   + 0.035f * vs_logit;
        st->ema_vs_dly = 0.85f  * st->ema_vs_dly + 0.15f  * vs_logit;
        st->ema_vf_f   = 0.45f  * st->ema_vf_f   + 0.55f  * vf_logit;
        st->vs_max_pos = (st->vs_max_pos + 1) % 9;
        st->vs_max_ring[st->vs_max_pos] = vs_logit;
        static const float af_a[6] = { 0.35f, 0.35f, 0.35f, 0.35f, 0.35f, 0.40f };
        static const float am_a[6] = { 0.12f, 0.12f, 0.12f, 0.12f, 0.12f, 0.15f };
        for (int j = 0; j < 6; ++j) {
            st->ema_af_f[j] = (1.0f - af_a[j]) * st->ema_af_f[j] + af_a[j] * af_raw[j];
            st->ema_af_m[j] = (1.0f - am_a[j]) * st->ema_af_m[j] + am_a[j] * af_raw[j];
        }
        st->ema_vo_mod = 0.88f * st->ema_vo_mod + 0.12f * aud_aux[8];
        st->ema_dop_f  = 0.50f * st->ema_dop_f  + 0.50f * fabsf(v_aux[2]);
        st->ema_ibr_f  = 0.55f * st->ema_ibr_f  + 0.45f * v_aux[15];
    }
    float vs_max9 = st->vs_max_ring[0];
    for (int j = 1; j < 9; ++j) {
        if (st->vs_max_ring[j] > vs_max9) vs_max9 = st->vs_max_ring[j];
    }

    // 7. Update lag rings and statistics
    const int   lpos     = st->lag_ring_pos;
    const float p_vs_dly = sync_sigmoidf(st->ema_vs_dly);
    memcpy(st->ring_Vt[lpos], Vth, sizeof(Vth));
    memcpy(st->ring_At[lpos], Ath, sizeof(Ath));
    memcpy(st->ring_Pc[lpos], Pch, sizeof(Pch));
    memcpy(st->ring_Qc[lpos], Qch, sizeof(Qch));
    st->ring_n2_Vt[lpos] = k->dot_f32(Vth, Vth, SYNC_D_SYNC);
    st->ring_n2_At[lpos] = k->dot_f32(Ath, Ath, SYNC_D_SYNC);
    st->ring_n2_Pc[lpos] = k->dot_f32(Pch, Pch, SYNC_D_CCA);
    st->ring_n2_Qc[lpos] = k->dot_f32(Qch, Qch, SYNC_D_CCA);
    st->ring_seen[lpos]  = seen ? 1u : 0u;
    st->ring_wvis[lpos]  = 0.04f + p_vs_dly * p_vs_dly;
    st->ring_waud[lpos]  = sync_clipf(aud_aux[6] + 0.08f, 0.08f, 2.0f);

    const int skip_h = st->offset_fast_mode ? 1 : 0;
    update_lag_stats(k, &st->lag_tcn, t, SYNC_D_SYNC, SYNC_D_SYNC,
                     &st->ring_Vt[0][0], &st->ring_At[0][0],
                     st->ring_n2_Vt, st->ring_n2_At,
                     st->ring_seen, st->ring_wvis, st->ring_waud, lpos, skip_h);
    update_lag_stats(k, &st->lag_cca, t, SYNC_D_CCA, SYNC_D_CCA,
                     &st->ring_Pc[0][0], &st->ring_Qc[0][0],
                     st->ring_n2_Pc, st->ring_n2_Qc,
                     st->ring_seen, st->ring_wvis, st->ring_waud, lpos, skip_h);
    st->lag_ring_pos = (lpos + 1) & (SYNC_LAG_RING - 1);

    if (skip_h) {
        const float x_vad[SYNC_D_VAD] = {
            vf_logit, st->ema_vf_f, sync_sigmoidf(st->ema_vf_f),
            st->ema_dop_f, st->ema_ibr_f,
            st->ema_af_f[0], st->ema_af_f[1], st->ema_af_f[2], st->ema_af_f[3], st->ema_af_f[5],
            aud_aux[8]
        };
        const float vad_prob = sync_sigmoidf(k->dot_f32(m->vad_w, x_vad, SYNC_D_VAD) + m->vad_b);
        const float aud_prob = sync_sigmoidf(k->dot_f32(m->aud_w, st->ema_af_f, SYNC_D_AUD) + m->aud_b);
        if (seen) {
            st->seen_frames++;
            if (aud_prob >= m->thr_aud || vad_prob >= m->thr_vad || st->ring_waud[lpos] >= 0.25f) {
                st->active_frames++;
            }
        }
        st->frame_idx++;
        return;
    }

    // 8. Self-found camera delay readout
    float curve[SYNC_NLAGS];
    int   bi     = 0;
    float best_v = -1e9f;
    for (int li = 0; li < SYNC_NLAGS; ++li) {
        const double dt = st->lag_tcn.cxx[li] * st->lag_tcn.cyy[li];
        const double gt = st->lag_tcn.cxy[li] / sqrt(dt > 1e-8 ? dt : 1e-8);
        const double vt = st->lag_tcn.vote_num[li] / (st->lag_tcn.vote_den[li] + 1e-6);
        const double ct = 0.5 * gt + 0.5 * vt;

        const double dc = st->lag_cca.cxx[li] * st->lag_cca.cyy[li];
        const double gc = st->lag_cca.cxy[li] / sqrt(dc > 1e-8 ? dc : 1e-8);
        const double vc = st->lag_cca.vote_num[li] / (st->lag_cca.vote_den[li] + 1e-6);
        const double cc = 0.5 * gc + 0.5 * vc;

        curve[li] = (float) (ct + 0.40 * cc);
        if (curve[li] > best_v) {
            best_v = curve[li];
            bi     = li;
        }
    }
    float frac = 0.0f;
    if (bi > 0 && bi < SYNC_NLAGS - 1) {
        const float ym  = curve[bi - 1];
        const float y0  = curve[bi];
        const float yp  = curve[bi + 1];
        const float den = ym - 2.0f * y0 + yp;
        if (den < -1e-6f) frac = sync_clipf(0.5f * (ym - yp) / den, -0.5f, 0.5f);
    }
    const float delay_ms = ((float) (bi - SYNC_MAX_LAG) + frac) * 40.0f;
    float       off_vals[SYNC_NLAGS], abs_dev[SYNC_NLAGS];
    int         n_off = 0;
    for (int j = 0; j < SYNC_NLAGS; ++j) {
        if (abs(j - bi) >= 3) off_vals[n_off++] = curve[j];
    }
    const float med = median_small(off_vals, n_off);
    for (int j = 0; j < n_off; ++j) abs_dev[j] = fabsf(off_vals[j] - med);
    const float mad          = median_small(abs_dev, n_off) + 0.015f;
    const float delay_conf   = (best_v - med) / mad;
    const int   delay_locked = (delay_conf >= 2.5f && bi > 0 && bi < SYNC_NLAGS - 1) ? 1 : 0;

    const int active_lag = st->use_locked_lag ? st->locked_lag : (delay_locked ? (bi - SYNC_MAX_LAG) : 0);

    // 9. 4-horizon variance-reduced sync readout at active_lag
    float s12, s25, s50, s100, prom50_m, prom50_x, prom100;
    float c12, c25, c50, c100, cpm50, cpx50, cpm100;
    read_4horizon_smooth(&st->lag_tcn, active_lag, &s12, &s25, &s50, &s100, &prom50_m, &prom50_x, &prom100);
    read_4horizon_smooth(&st->lag_cca, active_lag, &c12, &c25, &c50, &c100, &cpm50, &cpx50, &cpm100);
    (void) c12;
    (void) cpx50;

    // 10. Fusion heads
    const float x_word[SYNC_D_WORD] = {
        s12, s25, s50, s100, prom50_m, prom50_x, prom100,
        c25, c50, c100, cpm50, cpm100,
        vs_logit, st->ema_vs_f, st->ema_vs_m, st->ema_vs_s, vs_max9,
        v_aux[7], fabsf(v_aux[8]), v_aux[15]
    };
    const float owner_logit = k->dot_f32(m->word_w, x_word, SYNC_D_WORD) + m->word_b;

    const float x_vad[SYNC_D_VAD] = {
        vf_logit, st->ema_vf_f, sync_sigmoidf(st->ema_vf_f),
        st->ema_dop_f, st->ema_ibr_f,
        st->ema_af_f[0], st->ema_af_f[1], st->ema_af_f[2], st->ema_af_f[3], st->ema_af_f[5],
        aud_aux[8]
    };
    const float vad_prob = sync_sigmoidf(k->dot_f32(m->vad_w, x_vad, SYNC_D_VAD) + m->vad_b);
    const float aud_prob = sync_sigmoidf(k->dot_f32(m->aud_w, st->ema_af_f, SYNC_D_AUD) + m->aud_b);

    const float x_vo[SYNC_D_VOICED] = {
        st->ema_vo_mod,
        st->ema_af_m[0], st->ema_af_m[1], st->ema_af_m[2],
        st->ema_af_m[3], st->ema_af_m[4], st->ema_af_m[5],
        s50 > 0.0f ? s50 : 0.0f,
        c50 > 0.0f ? c50 : 0.0f
    };
    const float vo_logit = k->dot_f32(m->voiced_w, x_vo, SYNC_D_VOICED) + m->voiced_b;
    if (t == 0) {
        st->ema_pm_wh = st->ema_vs_m;
        st->ema_pv_wh = vo_logit;
    } else {
        st->ema_pm_wh = 0.92f * st->ema_pm_wh + 0.08f * st->ema_vs_m;
        st->ema_pv_wh = 0.92f * st->ema_pv_wh + 0.08f * vo_logit;
    }
    const float p_mouth    = sync_sigmoidf(st->ema_pm_wh);
    const float p_voiced   = sync_sigmoidf(st->ema_pv_wh);
    const float chew_damp  = 1.0f - 0.75f * sync_clipf((v_aux[7] - 0.35f) / 0.35f, 0.0f, 1.0f);
    const float whisp_prob = seen ? (p_mouth * (1.0f - p_voiced) * chew_damp) : 0.0f;

    // 11. Discrete state machine
    const int keep_owner = (!seen || owner_logit >= m->thr_word) ? 1 : 0;
    const int is_whisp   = (seen && whisp_prob >= m->thr_whisp) ? 1 : 0;
    const int active     = (vad_prob >= m->thr_vad) ? 1 : 0;
    int       state      = ORE_SYNC_STATE_SILENT;
    if (is_whisp) {
        state = ORE_SYNC_STATE_WHISPER_OR_SILENT;
    } else if (active && keep_owner) {
        state = st->prev_active ? ORE_SYNC_STATE_SPEAKING : ORE_SYNC_STATE_STARTING;
    } else if (!active && st->prev_active) {
        state = ORE_SYNC_STATE_ENDING;
    } else if (aud_prob >= m->thr_aud && !keep_owner) {
        state = ORE_SYNC_STATE_OTHER_SPEAKER;
    }
    st->prev_active = (active && keep_owner) ? 1 : 0;

    out->delay_ms          = delay_ms;
    out->delay_conf        = delay_conf;
    out->delay_locked      = delay_locked;
    out->sync_score        = s25;
    out->owner_logit       = owner_logit;
    out->owner_prob        = sync_sigmoidf(owner_logit);
    out->keep_owner        = keep_owner;
    out->vad_prob          = vad_prob;
    out->aud_vad_prob      = aud_prob;
    out->mouth_rhythm_prob = p_mouth;
    out->voiced_audio_prob = p_voiced;
    out->whisp_prob        = whisp_prob;
    out->is_whisper_silent = is_whisp;
    out->speech_state      = state;
    if (seen) {
        st->seen_frames++;
        if (aud_prob >= m->thr_aud || vad_prob >= m->thr_vad || st->ring_waud[lpos] >= 0.25f) {
            st->active_frames++;
        }
    }
    st->frame_idx++;
}

void ore_sync_set_offset_fast_mode(ore_sync * st, int enable) {
    if (!st) return;
    st->offset_fast_mode = enable ? 1 : 0;
}

int ore_sync_snapshot_lags(const ore_sync * st, ore_sync_lag_snapshot * out) {
    if (!st || !out) return 0;
    memset(out, 0, sizeof(*out));
    double max_w = 0.0;
    for (int li = 0; li < SYNC_NLAGS; ++li) {
        const double dt = st->lag_tcn.cxx[li] * st->lag_tcn.cyy[li];
        const double gt = st->lag_tcn.cxy[li] / sqrt(dt > 1e-8 ? dt : 1e-8);
        const double vt = st->lag_tcn.vote_num[li] / (st->lag_tcn.vote_den[li] + 1e-6);
        const double ct = 0.5 * gt + 0.5 * vt;

        const double dc = st->lag_cca.cxx[li] * st->lag_cca.cyy[li];
        const double gc = st->lag_cca.cxy[li] / sqrt(dc > 1e-8 ? dc : 1e-8);
        const double vc = st->lag_cca.vote_num[li] / (st->lag_cca.vote_den[li] + 1e-6);
        const double cc = 0.5 * gc + 0.5 * vc;

        out->tcn_curve[li] = (float) ct;
        out->cca_curve[li] = (float) cc;
        out->curve[li]     = (float) (ct + 0.40 * cc);
        if (st->lag_tcn.cww[li] > max_w) max_w = st->lag_tcn.cww[li];
    }
    out->total_weight  = max_w;
    out->total_frames  = st->frame_idx;
    out->seen_frames   = st->seen_frames;
    out->active_frames = st->active_frames;
    return 1;
}

// ---- Public streaming step APIs ---------------------------------------------

ore_status ore_sync_step_raw_f32(
    ore_sync *       st,
    const float *    pcm640,
    int              seen,
    float            open_val,
    float            width_val,
    const uint8_t *  mouth,
    ore_sync_frame * out) {
    if (!st || !pcm640 || !out) return ORE_ERR_INVALID;
    const ore_sync_model * m = st->m;
    const sync_kernels *   k = st->k;
    open_val                 = sync_finitef(open_val);
    width_val                = sync_finitef(width_val);

    // 1. Causal audio front-end (4 subframes of 400 samples, 160 hop, 512 FFT)
    float sig[SYNC_HIST_SAMPLES + SYNC_HOP];
    memcpy(sig, st->pcm_hist, SYNC_HIST_SAMPLES * sizeof(float));
    for (int i = 0; i < SYNC_HOP; ++i) {
        sig[SYNC_HIST_SAMPLES + i] = sync_clipf(sync_finitef(pcm640[i]), -1.0f, 1.0f);
    }
    memcpy(st->pcm_hist, sig + SYNC_HOP, SYNC_HIST_SAMPLES * sizeof(float));

    float           mel20[SYNC_NMEL] = { 0 };
    float           band4[4]         = { 0 };
    float           flux_acc = 0.0f, sfm_acc = 0.0f, harm_acc = 0.0f;
    float           re[SYNC_FFT_N], im[SYNC_FFT_N], P[SYNC_FFT_BINS];
    static const int b4_lo[4] = { 3, 10, 32, 96 };
    static const int b4_hi[4] = { 10, 32, 96, 244 };

    for (int sf = 0; sf < 4; ++sf) {
        const float * src = sig + sf * SYNC_SUB_HOP;
        for (int i = 0; i < SYNC_WIN_SAMPLES; ++i) { re[i] = src[i] * m->hann[i]; im[i] = 0.0f; }
        for (int i = SYNC_WIN_SAMPLES; i < SYNC_FFT_N; ++i) { re[i] = 0.0f; im[i] = 0.0f; }
        sync_fft512(m, re, im);
        for (int bin = 0; bin < SYNC_FFT_BINS; ++bin) P[bin] = re[bin] * re[bin] + im[bin] * im[bin];

        float lm_sf[SYNC_NMEL];
        for (int b = 0; b < SYNC_NMEL; ++b) {
            const int   s0 = m->mel_start[b], ln = m->mel_len[b];
            const float e  = k->dot_f32(P + s0, m->mel_w[b] + s0, ln);
            lm_sf[b]       = logf(e + 1e-6f);
            mel20[b] += lm_sf[b];
        }
        if (!st->aud_sf_inited) {
            memcpy(st->prev_log_mel_sf, lm_sf, sizeof(lm_sf));
            st->aud_sf_inited = 1;
        } else {
            float fl = 0.0f;
            for (int b = 0; b < SYNC_NMEL; ++b) {
                const float d = lm_sf[b] - st->prev_log_mel_sf[b];
                if (d > 0.0f) fl += d;
                st->prev_log_mel_sf[b] = lm_sf[b];
            }
            flux_acc += fl * (1.0f / (float) SYNC_NMEL);
        }

        for (int b = 0; b < 4; ++b) {
            float s = 0.0f;
            for (int bin = b4_lo[b]; bin < b4_hi[b]; ++bin) s += P[bin];
            band4[b] += logf(s / (float) (b4_hi[b] - b4_lo[b]) + 1e-7f);
        }

        float lP78[78];
        for (int bin = 0; bin < 78; ++bin) lP78[bin] = logf(P[2 + bin] + 1e-10f);
        float sum_p = 0.0f, sum_lp = 0.0f;
        for (int bin = 2; bin < 78; ++bin) {
            sum_p += P[2 + bin] + 1e-10f;
            sum_lp += lP78[bin];
        }
        sfm_acc += expf(sum_lp / 76.0f) / (sum_p / 76.0f);

        float rip2 = 0.0f;
        for (int bin = 0; bin < 62; ++bin) {
            const float sm = 0.2f * (lP78[bin] + lP78[bin + 1] + lP78[bin + 2] + lP78[bin + 3] + lP78[bin + 4]);
            const float d  = lP78[bin + 2] - sm;
            rip2 += d * d;
        }
        harm_acc += sqrtf(rip2 / 62.0f + 1e-8f);
    }

    for (int b = 0; b < SYNC_NMEL; ++b) mel20[b] *= 0.25f;
    for (int b = 0; b < 4; ++b) band4[b] *= 0.25f;
    const float flux   = flux_acc * 0.25f;
    const float sfm    = sfm_acc * 0.25f;
    const float harm   = harm_acc * 0.25f;
    const float e_sp   = 0.5f * (band4[1] + band4[2]);
    const float e_vo   = 0.5f * (band4[0] + band4[1]);
    const float low_hi = 0.5f * (band4[0] + band4[1]) - 0.5f * (band4[2] + band4[3]);

    float mel_norm[SYNC_NMEL], mel_delta[SYNC_NMEL], b4_hp[4];
    if (!st->aud_inited) {
        memcpy(st->mu_m, mel20, sizeof(mel20));
        for (int b = 0; b < SYNC_NMEL; ++b) st->var_m[b] = 1.5f;
        memcpy(st->prev_mel, mel20, sizeof(mel20));
        memcpy(st->mu_b, band4, sizeof(band4));
        st->nf_sp      = e_sp;
        st->nf_vo      = e_vo;
        st->ema_evo    = e_vo;
        st->ema_evo2   = 0.0f;
        st->aud_inited = 1;
    }
    for (int b = 0; b < SYNC_NMEL; ++b) {
        st->mu_m[b]    = 0.96f * st->mu_m[b] + 0.04f * mel20[b];
        const float dm = mel20[b] - st->mu_m[b];
        st->var_m[b]   = 0.98f * st->var_m[b] + 0.02f * dm * dm;
        mel_norm[b]    = dm / (sqrtf(st->var_m[b]) + 0.45f);
        mel_delta[b]   = mel20[b] - st->prev_mel[b];
        st->prev_mel[b] = mel20[b];
    }
    for (int b = 0; b < 4; ++b) {
        st->mu_b[b] = 0.95f * st->mu_b[b] + 0.05f * band4[b];
        b4_hp[b]    = band4[b] - st->mu_b[b];
    }
    st->nf_sp          = (e_sp < st->nf_sp) ? (0.78f * st->nf_sp + 0.22f * e_sp) : (0.992f * st->nf_sp + 0.008f * e_sp);
    st->nf_vo          = (e_vo < st->nf_vo) ? (0.78f * st->nf_vo + 0.22f * e_vo) : (0.992f * st->nf_vo + 0.008f * e_vo);
    const float snr_sp = (e_sp - st->nf_sp) * 4.3429448f;
    const float snr_vo = (e_vo - st->nf_vo) * 4.3429448f;
    st->ema_evo        = 0.92f * st->ema_evo + 0.08f * e_vo;
    const float dev    = e_vo - st->ema_evo;
    st->ema_evo2       = 0.90f * st->ema_evo2 + 0.10f * dev * dev;
    const float vo_mod = sqrtf(st->ema_evo2 + 1e-6f);

    const float aud_aux[9] = { e_sp, snr_sp, snr_vo, sfm, harm, low_hi, flux, e_vo, vo_mod };

    // 2. Causal visual front-end
    float lip254[254] = { 0 };
    float v_aux[18]   = { 0 };
    float op_hp = 0.0f, dark_hp = 0.0f;

    if (seen && mouth != NULL) {
        float mf[SYNC_MOUTH_N];
        for (int i = 0; i < SYNC_MOUTH_N; ++i) mf[i] = (float) mouth[i] * (1.0f / 255.0f);
        float sum_in = 0.0f, sum_bd = 0.0f;
        for (int i = 0; i < 48; ++i) sum_in += mf[m->inner_idx[i]];
        for (int i = 0; i < 112; ++i) sum_bd += mf[m->border_idx[i]];
        const float dark_t = sum_bd / 112.0f - sum_in / 48.0f;

        if (!st->vis_inited) {
            st->ema_op = st->ema_op_slow = st->prev_op = open_val;
            st->ema_wd = st->ema_wd_slow = st->prev_wd = width_val;
            st->ema_dark = st->prev_dark = dark_t;
            st->prev_dop                 = 0.0f;
            memcpy(st->ema_m, mf, sizeof(mf));
            memcpy(st->prev_m, mf, sizeof(mf));
            st->vis_inited = 1;
        } else {
            st->ema_op      = 0.97f * st->ema_op + 0.03f * open_val;
            st->ema_wd      = 0.97f * st->ema_wd + 0.03f * width_val;
            st->ema_op_slow = 0.992f * st->ema_op_slow + 0.008f * open_val;
            st->ema_wd_slow = 0.992f * st->ema_wd_slow + 0.008f * width_val;
            st->ema_dark    = 0.97f * st->ema_dark + 0.03f * dark_t;
            for (int i = 0; i < SYNC_MOUTH_N; ++i) st->ema_m[i] = 0.97f * st->ema_m[i] + 0.03f * mf[i];
        }
        const float v_op = (open_val - st->ema_op) / 0.03f;
        const float v_wd = (width_val - st->ema_wd) / 0.03f;
        const float dop  = (open_val - st->prev_op) / 0.03f;
        const float dwd  = (width_val - st->prev_wd) / 0.03f;
        const float d2op = dop - st->prev_dop;
        float       diff_m[SYNC_MOUTH_N];
        float       sum_dm = 0.0f;
        for (int i = 0; i < SYNC_MOUTH_N; ++i) {
            const float ad = fabsf(mf[i] - st->prev_m[i]);
            diff_m[i]      = ad;
            sum_dm += ad;
            lip254[2 + i] = sync_clipf((mf[i] - st->ema_m[i]) * 6.0f, -6.0f, 6.0f);
        }
        const float dm_l1 = (sum_dm / (float) SYNC_MOUTH_N) * 10.0f;
        float       sin_m = 0.0f, sbd_m = 0.0f;
        for (int i = 0; i < 48; ++i) sin_m += diff_m[m->inner_idx[i]];
        for (int i = 0; i < 112; ++i) sbd_m += diff_m[m->border_idx[i]];
        const float in_mot    = (sin_m / 48.0f) * 10.0f;
        const float bd_mot    = (sbd_m / 112.0f) * 10.0f;
        const float in_bd_rat = in_mot / (bd_mot + 0.12f);
        dark_hp               = sync_clipf((dark_t - st->ema_dark) * 10.0f, -6.0f, 6.0f);
        const float d_dark    = (dark_t - st->prev_dark) * 10.0f;

        op_hp     = sync_clipf(v_op, -6.0f, 6.0f);
        lip254[0] = op_hp;
        lip254[1] = sync_clipf(v_wd, -6.0f, 6.0f);

        v_aux[0]  = lip254[0];
        v_aux[1]  = lip254[1];
        v_aux[2]  = sync_clipf(dop, -6.0f, 6.0f);
        v_aux[3]  = sync_clipf(dwd, -6.0f, 6.0f);
        v_aux[4]  = dm_l1 < 5.0f ? dm_l1 : 5.0f;
        v_aux[8]  = sync_clipf((width_val - st->ema_wd_slow) / 0.03f, -6.0f, 6.0f);
        v_aux[9]  = sync_clipf((open_val - st->ema_op_slow) / 0.03f, -6.0f, 6.0f);
        v_aux[10] = sync_clipf(d2op, -6.0f, 6.0f);
        v_aux[11] = 1.0f;
        v_aux[12] = dark_hp;
        v_aux[13] = in_mot < 5.0f ? in_mot : 5.0f;
        v_aux[14] = bd_mot < 5.0f ? bd_mot : 5.0f;
        v_aux[15] = in_bd_rat < 5.0f ? in_bd_rat : 5.0f;
        v_aux[16] = sync_clipf(d_dark, -6.0f, 6.0f);

        st->prev_op   = open_val;
        st->prev_wd   = width_val;
        st->prev_dop  = dop;
        st->prev_dark = dark_t;
        memcpy(st->prev_m, mf, sizeof(mf));
    } else {
        st->prev_dop = 0.0f;
    }

    // Biquads & 32-frame chewing periodicity
    const float ys  = sync_biquad_step(op_hp,   m->bq_syll, st->bq_syll_st);
    const float yc  = sync_biquad_step(op_hp,   m->bq_chew, st->bq_chew_st);
    const float yds = sync_biquad_step(dark_hp, m->bq_syll, st->bq_dsyll_st);
    st->ema_esyll   = 0.88f * st->ema_esyll  + 0.12f * ys * ys;
    st->ema_echew   = 0.88f * st->ema_echew  + 0.12f * yc * yc;
    st->ema_edsyll  = 0.88f * st->ema_edsyll + 0.12f * yds * yds;
    v_aux[5]        = sqrtf(st->ema_esyll  + 1e-6f);
    v_aux[6]        = sqrtf(st->ema_echew  + 1e-6f);
    v_aux[17]       = sqrtf(st->ema_edsyll + 1e-6f);

    st->op_ring[st->op_ring_pos] = op_hp;
    if (st->frame_idx >= 32 && seen) {
        float w32[32];
        float mean_w = 0.0f;
        for (int j = 0; j < 32; ++j) {
            w32[j] = st->op_ring[(st->op_ring_pos + 1 + j) & 31];
            mean_w += w32[j];
        }
        mean_w *= (1.0f / 32.0f);
        float denom = 1e-5f;
        for (int j = 0; j < 32; ++j) {
            w32[j] -= mean_w;
            denom += w32[j] * w32[j];
        }
        if (denom > 0.25f) {
            float best_ac = 0.0f;
            for (int lag = 14; lag < 24; ++lag) {
                const float c = k->dot_f32(w32 + lag, w32, 32 - lag) / denom;
                if (c > best_ac) best_ac = c;
            }
            v_aux[7] = best_ac;
        }
    }
    st->op_ring_pos = (st->op_ring_pos + 1) & 31;

    sync_core_step(st, mel_norm, mel_delta, b4_hp, aud_aux, lip254, v_aux, seen, out);
    return ORE_OK;
}

ore_status ore_sync_step_raw_i16(
    ore_sync *       st,
    const int16_t *  pcm640,
    int              seen,
    float            opening,
    float            width,
    const uint8_t *  mouth_18x14,
    ore_sync_frame * out) {
    if (!st || !pcm640 || !out) return ORE_ERR_INVALID;
    float pcm_f[SYNC_HOP];
    for (int i = 0; i < SYNC_HOP; ++i) pcm_f[i] = (float) pcm640[i] * (1.0f / 32768.0f);
    return ore_sync_step_raw_f32(st, pcm_f, seen, opening, width, mouth_18x14, out);
}

ore_status ore_sync_step_crop96(
    ore_sync *                    st,
    const float *                 pcm640,
    int                           seen,
    const uint8_t *               crop96,
    const ore_sync_mouth_points * points,
    ore_sync_frame *              out) {
    if (!st || !pcm640 || !out) return ORE_ERR_INVALID;
    if (!seen || !crop96) {
        return ore_sync_step_raw_f32(st, pcm640, 0, 0.0f, 0.0f, NULL, out);
    }
    uint8_t mouth18x14[SYNC_MOUTH_N];
    ore_sync_crop96_to_18x14(crop96, mouth18x14);
    const ore_sync_mouth_points pts = points ? *points : proxy_points_from_mouth(st->m, mouth18x14);
    return ore_sync_step_raw_f32(st, pcm640, 1, pts.opening, pts.width, mouth18x14, out);
}

ore_status ore_sync_step_crop88(
    ore_sync *                    st,
    const float *                 pcm640,
    int                           seen,
    const uint8_t *               crop88,
    const ore_sync_mouth_points * points,
    ore_sync_frame *              out) {
    if (!st || !pcm640 || !out) return ORE_ERR_INVALID;
    if (!seen || !crop88) {
        return ore_sync_step_raw_f32(st, pcm640, 0, 0.0f, 0.0f, NULL, out);
    }
    uint8_t mouth18x14[SYNC_MOUTH_N];
    ore_sync_crop88_to_18x14(crop88, mouth18x14);
    const ore_sync_mouth_points pts = points ? *points : proxy_points_from_mouth(st->m, mouth18x14);
    return ore_sync_step_raw_f32(st, pcm640, 1, pts.opening, pts.width, mouth18x14, out);
}

ore_status ore_sync_step_feat(
    ore_sync *       st,
    const float *    lip254_in,
    const float *    mel20_in,
    int              seen,
    ore_sync_frame * out) {
    if (!st || !lip254_in || !mel20_in || !out) return ORE_ERR_INVALID;
    const ore_sync_model * m = st->m;
    const sync_kernels *   k = st->k;

    float mel20[SYNC_NMEL];
    for (int b = 0; b < SYNC_NMEL; ++b) mel20[b] = sync_finitef(mel20_in[b]);

    float mel_norm[SYNC_NMEL], mel_delta[SYNC_NMEL], band4[4], b4_hp[4];
    band4[0] = (mel20[0] + mel20[1] + mel20[2]) / 3.0f;
    band4[1] = (mel20[3] + mel20[4] + mel20[5] + mel20[6] + mel20[7] + mel20[8]) / 6.0f;
    band4[2] = (mel20[9] + mel20[10] + mel20[11] + mel20[12] + mel20[13] + mel20[14]) / 6.0f;
    band4[3] = (mel20[15] + mel20[16] + mel20[17] + mel20[18] + mel20[19]) / 5.0f;
    const float e_sp   = 0.5f * (band4[1] + band4[2]);
    const float e_vo   = 0.5f * (band4[0] + band4[1]);
    const float low_hi = 0.5f * (band4[0] + band4[1]) - 0.5f * (band4[2] + band4[3]);

    if (!st->aud_inited) {
        memcpy(st->mu_m, mel20, sizeof(mel20));
        for (int b = 0; b < SYNC_NMEL; ++b) st->var_m[b] = 1.0f;
        memcpy(st->prev_mel, mel20, sizeof(mel20));
        memcpy(st->mu_b, band4, sizeof(band4));
        st->ema_evo    = e_vo;
        st->ema_evo2   = 0.0f;
        st->aud_inited = 1;
    }
    float flux = 0.0f;
    for (int b = 0; b < SYNC_NMEL; ++b) {
        st->mu_m[b]    = 0.96f * st->mu_m[b] + 0.04f * mel20[b];
        const float dm = mel20[b] - st->mu_m[b];
        st->var_m[b]   = 0.98f * st->var_m[b] + 0.02f * dm * dm;
        mel_norm[b]    = dm / (sqrtf(st->var_m[b]) + 0.45f);
        mel_delta[b]   = mel20[b] - st->prev_mel[b];
        if (mel_delta[b] > 0.0f) flux += mel_delta[b];
        st->prev_mel[b] = mel20[b];
    }
    flux /= (float) SYNC_NMEL;
    for (int b = 0; b < 4; ++b) {
        st->mu_b[b] = 0.95f * st->mu_b[b] + 0.05f * band4[b];
        b4_hp[b]    = band4[b] - st->mu_b[b];
    }
    st->ema_evo     = 0.92f * st->ema_evo + 0.08f * e_vo;
    const float dev = e_vo - st->ema_evo;
    st->ema_evo2    = 0.90f * st->ema_evo2 + 0.10f * dev * dev;
    const float aud_aux[9] = { e_sp, 0.0f, 0.0f, 0.2f, 1.0f, low_hi, flux, e_vo, sqrtf(st->ema_evo2 + 1e-6f) };

    float lip254[254];
    for (int i = 0; i < 254; ++i) lip254[i] = sync_clipf(sync_finitef(lip254_in[i]), -6.0f, 6.0f);
    float       v_aux[18] = { 0 };
    const float op        = lip254[0];
    const float wd        = lip254[1];
    float       sum_in = 0.0f, sum_bd = 0.0f;
    for (int i = 0; i < 48; ++i) sum_in += lip254[2 + m->inner_idx[i]];
    for (int i = 0; i < 112; ++i) sum_bd += lip254[2 + m->border_idx[i]];
    const float dark_hp = sync_clipf((sum_bd / 112.0f - sum_in / 48.0f) * (10.0f / 6.0f), -6.0f, 6.0f);

    if (!st->vis_inited) {
        st->prev_op   = op;
        st->prev_wd   = wd;
        st->prev_dop  = 0.0f;
        st->prev_dark = dark_hp;
        memcpy(st->prev_m, lip254 + 2, SYNC_MOUTH_N * sizeof(float));
        st->vis_inited = 1;
    }
    const float dop    = op - st->prev_op;
    const float dwd    = wd - st->prev_wd;
    const float d2op   = dop - st->prev_dop;
    const float d_dark = dark_hp - st->prev_dark;
    float       diff_m[SYNC_MOUTH_N], sum_dm = 0.0f;
    for (int i = 0; i < SYNC_MOUTH_N; ++i) {
        const float ad = fabsf(lip254[2 + i] - st->prev_m[i]) * (10.0f / 6.0f);
        diff_m[i]      = ad;
        sum_dm += ad;
        st->prev_m[i] = lip254[2 + i];
    }
    const float dm_l1 = sum_dm / (float) SYNC_MOUTH_N;
    float       sin_m = 0.0f, sbd_m = 0.0f;
    for (int i = 0; i < 48; ++i) sin_m += diff_m[m->inner_idx[i]];
    for (int i = 0; i < 112; ++i) sbd_m += diff_m[m->border_idx[i]];
    const float in_mot = sin_m / 48.0f;
    const float bd_mot = sbd_m / 112.0f;
    st->prev_op        = op;
    st->prev_wd        = wd;
    st->prev_dop       = dop;
    st->prev_dark      = dark_hp;

    v_aux[0]        = op;
    v_aux[1]        = wd;
    v_aux[2]        = sync_clipf(dop, -6.0f, 6.0f);
    v_aux[3]        = sync_clipf(dwd, -6.0f, 6.0f);
    v_aux[4]        = dm_l1 < 5.0f ? dm_l1 : 5.0f;
    v_aux[8]        = wd;
    v_aux[9]        = op;
    v_aux[10]       = sync_clipf(d2op, -6.0f, 6.0f);
    v_aux[11]       = seen ? 1.0f : 0.0f;
    v_aux[12]       = dark_hp;
    v_aux[13]       = in_mot < 5.0f ? in_mot : 5.0f;
    v_aux[14]       = bd_mot < 5.0f ? bd_mot : 5.0f;
    const float ibr = in_mot / (bd_mot + 0.12f);
    v_aux[15]       = ibr < 5.0f ? ibr : 5.0f;
    v_aux[16]       = sync_clipf(d_dark, -6.0f, 6.0f);

    const float ys  = sync_biquad_step(op,      m->bq_syll, st->bq_syll_st);
    const float yc  = sync_biquad_step(op,      m->bq_chew, st->bq_chew_st);
    const float yds = sync_biquad_step(dark_hp, m->bq_syll, st->bq_dsyll_st);
    st->ema_esyll   = 0.88f * st->ema_esyll  + 0.12f * ys * ys;
    st->ema_echew   = 0.88f * st->ema_echew  + 0.12f * yc * yc;
    st->ema_edsyll  = 0.88f * st->ema_edsyll + 0.12f * yds * yds;
    v_aux[5]        = sqrtf(st->ema_esyll  + 1e-6f);
    v_aux[6]        = sqrtf(st->ema_echew  + 1e-6f);
    v_aux[17]       = sqrtf(st->ema_edsyll + 1e-6f);

    st->op_ring[st->op_ring_pos] = op;
    if (st->frame_idx >= 32 && seen) {
        float w32[32], mean_w = 0.0f;
        for (int j = 0; j < 32; ++j) {
            w32[j] = st->op_ring[(st->op_ring_pos + 1 + j) & 31];
            mean_w += w32[j];
        }
        mean_w *= (1.0f / 32.0f);
        float denom = 1e-5f;
        for (int j = 0; j < 32; ++j) {
            w32[j] -= mean_w;
            denom += w32[j] * w32[j];
        }
        if (denom > 0.25f) {
            float best_ac = 0.0f;
            for (int lag = 14; lag < 24; ++lag) {
                const float c = k->dot_f32(w32 + lag, w32, 32 - lag) / denom;
                if (c > best_ac) best_ac = c;
            }
            v_aux[7] = best_ac;
        }
    }
    st->op_ring_pos = (st->op_ring_pos + 1) & 31;

    sync_core_step(st, mel_norm, mel_delta, b4_hp, aud_aux, lip254, v_aux, seen, out);
    return ORE_OK;
}
