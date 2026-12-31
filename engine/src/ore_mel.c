// ore_mel.c - see ore_mel.h. Follows transcribe.cpp's front end for the
// power-of-two FFT sizes (its non-BLAS path: double-precision FFT and
// filterbank sums), which in turn follows NeMo.
#include "ore_mel.h"
#include "ore_threads.h"

#include <stdlib.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static const double k_log_eps  = 5.9604644775390625e-08;  // 2^-24
static const double k_norm_eps = 1.0e-05;

static double hz_to_mel(double hz) {
    const double fsp = 200.0 / 3.0, min_log_hz = 1000.0;
    if (hz < min_log_hz) return hz / fsp;
    return min_log_hz / fsp + log(hz / min_log_hz) / (log(6.4) / 27.0);
}
static double mel_to_hz(double mel) {
    const double fsp = 200.0 / 3.0, min_log_hz = 1000.0, min_log_mel = min_log_hz / fsp;
    if (mel < min_log_mel) return mel * fsp;
    return min_log_hz * exp((log(6.4) / 27.0) * (mel - min_log_mel));
}

void ore_mel_free(ore_mel * m) {
    free(m->window);
    free(m->fb);
    free(m->fb_lo);
    free(m->fb_hi);
    memset(m, 0, sizeof(*m));
}

int ore_mel_init(ore_mel * m, int sample_rate, int n_fft, int win_length, int hop_length, int n_mels, float f_min,
                 float f_max, float pre_emphasis) {
    memset(m, 0, sizeof(*m));
    if (n_fft < 2 || (n_fft & (n_fft - 1)) != 0 || win_length < 2 || win_length > n_fft || hop_length < 1 ||
        n_mels < 1 || sample_rate < 1 ||
        !isfinite(f_min) || !isfinite(f_max) || !isfinite(pre_emphasis) ||
        f_min < 0.0f || f_min >= f_max || f_max > (float) sample_rate * 0.5f + 1.0f) {
        return 0;
    }
    m->sample_rate  = sample_rate;
    m->n_fft        = n_fft;
    m->win_length   = win_length;
    m->hop_length   = hop_length;
    m->n_mels       = n_mels;
    m->pre_emphasis = pre_emphasis;
    m->f_min        = f_min;
    m->f_max        = f_max;
    m->n_freq       = n_fft / 2 + 1;
    const int nf    = m->n_freq;
    m->window       = (double *) calloc((size_t) n_fft, sizeof(double));
    m->fb           = (float *) calloc((size_t) n_mels * nf, sizeof(float));
    m->fb_lo        = (int *) calloc((size_t) n_mels, sizeof(int));
    m->fb_hi        = (int *) calloc((size_t) n_mels, sizeof(int));
    double * hz     = (double *) calloc((size_t) n_mels + 2, sizeof(double));
    if (!m->window || !m->fb || !m->fb_lo || !m->fb_hi || !hz) {
        free(hz);
        ore_mel_free(m);
        return 0;
    }
    // Symmetric Hann of win_length, centred in the FFT frame.
    const int pad_each = (n_fft - win_length) / 2;
    for (int k = 0; k < win_length; ++k) {
        m->window[pad_each + k] = 0.5 - 0.5 * cos(2.0 * M_PI * k / (double) (win_length - 1));
    }
    // Slaney filterbank with area normalization.
    const double mel_min = hz_to_mel(f_min), mel_max = hz_to_mel(f_max);
    for (int i = 0; i < n_mels + 2; ++i) hz[i] = mel_to_hz(mel_min + (mel_max - mel_min) * i / (double) (n_mels + 1));
    for (int i = 0; i < n_mels; ++i) {
        const double enorm = 2.0 / (hz[i + 2] - hz[i]);
        int          lo = nf, hi = 0;
        for (int k = 0; k < nf; ++k) {
            const double f     = (double) sample_rate * k / (double) n_fft;
            const double lower = (f - hz[i]) / (hz[i + 1] - hz[i]);
            const double upper = (hz[i + 2] - f) / (hz[i + 2] - hz[i + 1]);
            double       w     = lower < upper ? lower : upper;
            if (w < 0.0) w = 0.0;
            const float v            = (float) (w * enorm);
            m->fb[(size_t) i * nf + k] = v;
            if (v != 0.0f) {
                if (k < lo) lo = k;
                hi = k + 1;
            }
        }
        if (lo < hi) {
            m->fb_lo[i] = lo - lo % 4;
            m->fb_hi[i] = hi;
        }
    }
    free(hz);
    return 1;
}

int ore_mel_frames(const ore_mel * m, int n_samples) { return n_samples / m->hop_length + 1; }

// In-place radix-2 FFT on interleaved complex doubles; the twiddles advance
// by multiplication inside each stage, as in the code this follows.
static void fft_radix2(double * data, int n) {
    int j = 0;
    for (int i = 1; i < n; ++i) {
        int bit = n >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) {
            double t        = data[2 * i];
            data[2 * i]     = data[2 * j];
            data[2 * j]     = t;
            t               = data[2 * i + 1];
            data[2 * i + 1] = data[2 * j + 1];
            data[2 * j + 1] = t;
        }
    }
    for (int len = 2; len <= n; len <<= 1) {
        const double ang     = -2.0 * M_PI / (double) len;
        const double wlen_re = cos(ang), wlen_im = sin(ang);
        for (int i = 0; i < n; i += len) {
            double w_re = 1.0, w_im = 0.0;
            for (int k = 0; k < len / 2; ++k) {
                const int    a    = 2 * (i + k), b = 2 * (i + k + len / 2);
                const double u_re = data[a], u_im = data[a + 1];
                const double v_re = data[b] * w_re - data[b + 1] * w_im;
                const double v_im = data[b] * w_im + data[b + 1] * w_re;
                data[a]           = u_re + v_re;
                data[a + 1]       = u_im + v_im;
                data[b]           = u_re - v_re;
                data[b + 1]       = u_im - v_im;
                const double t_re = w_re * wlen_re - w_im * wlen_im;
                const double t_im = w_re * wlen_im + w_im * wlen_re;
                w_re              = t_re;
                w_im              = t_im;
            }
        }
    }
}

typedef struct {
    const ore_mel * m;
    const double *  padded;
    float *         out;
    int             n_frames;
    int             oom;
} mel_job_ctx;

static void job_mel_frames(void * v, int t0, int t1, int thread) {
    mel_job_ctx *   c      = (mel_job_ctx *) v;
    const ore_mel * m      = c->m;
    const int       n_fft  = m->n_fft, hop = m->hop_length, n_mels = m->n_mels, nf = m->n_freq;
    const int       nf_out = c->n_frames;
    (void) thread;
    double   stack_frame[1024];
    float    stack_power[513];
    double * frame = n_fft <= 512 ? stack_frame : (double *) malloc(sizeof(double) * 2 * (size_t) n_fft);
    float *  power = nf <= 513 ? stack_power : (float *) malloc(sizeof(float) * (size_t) nf);
    if (!frame || !power) {
        if (frame != stack_frame) free(frame);
        if (power != stack_power) free(power);
        c->oom = 1;
        return;
    }
    for (int t = t0; t < t1; ++t) {
        const double * src = c->padded + (size_t) t * hop;
        for (int k = 0; k < n_fft; ++k) {
            frame[2 * k]     = src[k] * m->window[k];
            frame[2 * k + 1] = 0.0;
        }
        fft_radix2(frame, n_fft);
        for (int k = 0; k < nf; ++k) {
            const double re = frame[2 * k], im = frame[2 * k + 1];
            power[k]        = (float) (re * re + im * im);
        }
        for (int i = 0; i < n_mels; ++i) {
            const float * fb  = m->fb + (size_t) i * nf;
            const int     khi = m->fb_hi[i];
            double        sum = 0.0;
            int           k   = m->fb_lo[i];
            for (; k < khi && k < nf - 3; k += 4) {
                sum += (double) fb[k] * (double) power[k] + (double) fb[k + 1] * (double) power[k + 1] +
                       (double) fb[k + 2] * (double) power[k + 2] + (double) fb[k + 3] * (double) power[k + 3];
            }
            for (; k < khi; ++k) sum += (double) fb[k] * (double) power[k];
            c->out[(size_t) i * nf_out + t] = (float) log(sum + k_log_eps);
        }
    }
    if (frame != stack_frame) free(frame);
    if (power != stack_power) free(power);
}

static void job_mel_norm(void * v, int i0, int i1, int thread) {
    mel_job_ctx * c        = (mel_job_ctx *) v;
    const int     n_frames = c->n_frames;
    const int     n_norm   = n_frames - 1;
    (void) thread;
    for (int i = i0; i < i1; ++i) {
        float * row = c->out + (size_t) i * n_frames;
        double  sum = 0.0;
        for (int t = 0; t < n_norm; ++t) sum += (double) row[t];
        const double mean  = sum / (double) n_norm;
        double       sumsq = 0.0;
        for (int t = 0; t < n_norm; ++t) {
            const double d = (double) row[t] - mean;
            sumsq += d * d;
        }
        const double inv = 1.0 / (sqrt(sumsq / (double) (n_norm - 1)) + k_norm_eps);
        for (int t = 0; t < n_norm; ++t) row[t] = (float) (((double) row[t] - mean) * inv);
        row[n_norm] = 0.0f;
    }
}

int ore_mel_compute_pool(const ore_mel * m, const float * pcm, int n_samples, float * out, struct ore_pool * pool) {
    const int n_fft = m->n_fft, pad = n_fft / 2;
    const int n_frames = ore_mel_frames(m, n_samples);
    if (!pcm || n_frames < 3) return 0;  // the statistics need two real frames

    double * padded = (double *) calloc((size_t) n_samples + 2 * (size_t) pad, sizeof(double));
    if (!padded) return 0;
    // Pre-emphasis into the middle of a zero-padded buffer.
    if (m->pre_emphasis != 0.0f) {
        const double alpha = (double) m->pre_emphasis;
        padded[pad]        = (double) pcm[0];
        for (int i = 1; i < n_samples; ++i) padded[pad + i] = (double) pcm[i] - alpha * (double) pcm[i - 1];
    } else {
        for (int i = 0; i < n_samples; ++i) padded[pad + i] = (double) pcm[i];
    }

    mel_job_ctx ctx = { m, padded, out, n_frames, 0 };
    if (pool && n_frames >= 64) {
        ore_parallel_for(pool, n_frames, 32, job_mel_frames, &ctx);
    } else {
        job_mel_frames(&ctx, 0, n_frames, 0);
    }
    free(padded);
    if (ctx.oom) return 0;

    if (pool && n_frames >= 256) {
        ore_parallel_for(pool, m->n_mels, 16, job_mel_norm, &ctx);
    } else {
        job_mel_norm(&ctx, 0, m->n_mels, 0);
    }
    return 1;
}

int ore_mel_compute(const ore_mel * m, const float * pcm, int n_samples, float * out) {
    return ore_mel_compute_pool(m, pcm, n_samples, out, NULL);
}

// ---- Incremental streaming log-mel (bit-identical to ore_mel_compute_pool) ----

static const uint64_t k_mel_hash_init = 0xcbf29ce484222325ULL;

static uint64_t mel_hash_update(uint64_t h, const float * src, int n) {
    for (int i = 0; i < n; ++i) {
        uint32_t bits = 0;
        memcpy(&bits, src + i, sizeof(bits));
        h ^= (uint64_t) bits;
        h *= 0x100000001b3ULL;
    }
    return h;
}

void ore_mel_stream_init(ore_mel_stream * st, const ore_mel * m) {
    memset(st, 0, sizeof(*st));
    st->m       = m;
    st->fp_hash = k_mel_hash_init;
}

void ore_mel_stream_reset(ore_mel_stream * st) {
    if (!st) return;
    st->done_frames = 0;
    st->ring_len    = 0;
    st->ring_base   = 0;
    st->fed_samples = 0;
    st->fp_hash     = k_mel_hash_init;
}

void ore_mel_stream_free(ore_mel_stream * st) {
    if (!st) return;
    free(st->log_mel);
    free(st->ring);
    memset(st, 0, sizeof(*st));
    st->fp_hash = k_mel_hash_init;
}

typedef struct {
    const ore_mel * m;
    const float *   pcm;
    int             pcm_base;
    int             n_samples;
    int             t_base;
    float *         log_mel;  // [frame][n_mels]
    int             oom;
} mel_stream_ctx;

static void job_mel_stream_frames(void * v, int b0, int b1, int thread) {
    mel_stream_ctx * c      = (mel_stream_ctx *) v;
    const ore_mel *  m      = c->m;
    const int        n_fft  = m->n_fft, pad = n_fft / 2, hop = m->hop_length;
    const int        n_mels = m->n_mels, nf = m->n_freq, n_samp = c->n_samples, base = c->pcm_base;
    const double     alpha  = (double) m->pre_emphasis;
    const int        has_pe = m->pre_emphasis != 0.0f;
    (void) thread;
    double   stack_frame[1024];
    float    stack_power[513];
    double * frame = n_fft <= 512 ? stack_frame : (double *) malloc(sizeof(double) * 2 * (size_t) n_fft);
    float *  power = nf <= 513 ? stack_power : (float *) malloc(sizeof(float) * (size_t) nf);
    if (!frame || !power) {
        if (frame != stack_frame) free(frame);
        if (power != stack_power) free(power);
        c->oom = 1;
        return;
    }
    for (int rel = b0; rel < b1; ++rel) {
        const int t = c->t_base + rel;
        for (int k = 0; k < n_fft; ++k) {
            const int si = t * hop + k - pad;
            double    sv = 0.0;
            if (si >= 0 && si < n_samp) {
                const float cur = c->pcm[si - base];
                sv = (si > 0 && has_pe) ? (double) cur - alpha * (double) c->pcm[si - 1 - base] : (double) cur;
            }
            frame[2 * k]     = sv * m->window[k];
            frame[2 * k + 1] = 0.0;
        }
        fft_radix2(frame, n_fft);
        for (int k = 0; k < nf; ++k) {
            const double re = frame[2 * k], im = frame[2 * k + 1];
            power[k]        = (float) (re * re + im * im);
        }
        float * dst = c->log_mel + (size_t) t * (size_t) n_mels;
        for (int i = 0; i < n_mels; ++i) {
            const float * fb  = m->fb + (size_t) i * nf;
            const int     khi = m->fb_hi[i];
            double        sum = 0.0;
            int           k   = m->fb_lo[i];
            for (; k < khi && k < nf - 3; k += 4) {
                sum += (double) fb[k] * (double) power[k] + (double) fb[k + 1] * (double) power[k + 1] +
                       (double) fb[k + 2] * (double) power[k + 2] + (double) fb[k + 3] * (double) power[k + 3];
            }
            for (; k < khi; ++k) sum += (double) fb[k] * (double) power[k];
            dst[i] = (float) log(sum + k_log_eps);
        }
    }
    if (frame != stack_frame) free(frame);
    if (power != stack_power) free(power);
}

static int mel_stream_reserve(ore_mel_stream * st, int need_frames) {
    if (need_frames <= st->cap_frames) return 1;
    int cap = st->cap_frames ? st->cap_frames * 2 : 512;
    while (cap < need_frames) cap *= 2;
    float * p = (float *) realloc(st->log_mel, (size_t) cap * (size_t) st->m->n_mels * sizeof(float));
    if (!p) return 0;
    st->log_mel    = p;
    st->cap_frames = cap;
    return 1;
}

int ore_mel_stream_feed(ore_mel_stream * st, const float * pcm, int n_avail, struct ore_pool * pool) {
    if (!st || !st->m || !pcm || n_avail < 0) return 0;
    if (n_avail < st->fed_samples || st->ring_len > 0) ore_mel_stream_reset(st);
    if (n_avail > st->fed_samples) {
        st->fp_hash     = mel_hash_update(st->fp_hash, pcm + st->fed_samples, n_avail - st->fed_samples);
        st->fed_samples = n_avail;
    }
    const ore_mel * m   = st->m;
    const int       pad = m->n_fft / 2;
    if (n_avail < pad) return 1;
    // Every frame t with t * hop + pad <= n_avail depends only on pcm[0..n_avail).
    const int ready = (n_avail - pad) / m->hop_length + 1;
    if (ready <= st->done_frames) return 1;
    if (!mel_stream_reserve(st, ready)) return 0;
    const int      count = ready - st->done_frames;
    mel_stream_ctx ctx   = { m, pcm, 0, n_avail, st->done_frames, st->log_mel, 0 };
    if (pool && count >= 64) {
        ore_parallel_for(pool, count, 32, job_mel_stream_frames, &ctx);
    } else {
        job_mel_stream_frames(&ctx, 0, count, 0);
    }
    if (ctx.oom) return 0;
    st->done_frames = ready;
    return 1;
}

int ore_mel_stream_feed_chunk(ore_mel_stream * st, const float * chunk, int n_chunk, struct ore_pool * pool) {
    if (!st || !st->m || n_chunk < 0 || (!chunk && n_chunk > 0)) return 0;
    if (n_chunk == 0) return 1;
    if (st->fed_samples > 0 && st->ring_base + st->ring_len != st->fed_samples) ore_mel_stream_reset(st);
    st->fp_hash = mel_hash_update(st->fp_hash, chunk, n_chunk);
    const int need_ring = st->ring_len + n_chunk;
    if (need_ring > st->ring_cap) {
        int cap = st->ring_cap ? st->ring_cap * 2 : 2048;
        while (cap < need_ring) cap *= 2;
        float * p = (float *) realloc(st->ring, (size_t) cap * sizeof(float));
        if (!p) return 0;
        st->ring     = p;
        st->ring_cap = cap;
    }
    memcpy(st->ring + st->ring_len, chunk, (size_t) n_chunk * sizeof(float));
    st->ring_len += n_chunk;
    st->fed_samples += n_chunk;

    const ore_mel * m   = st->m;
    const int       pad = m->n_fft / 2;
    if (st->fed_samples < pad) return 1;
    const int ready = (st->fed_samples - pad) / m->hop_length + 1;
    if (ready <= st->done_frames) return 1;
    if (!mel_stream_reserve(st, ready)) return 0;
    const int      count = ready - st->done_frames;
    mel_stream_ctx ctx   = { m, st->ring, st->ring_base, st->fed_samples, st->done_frames, st->log_mel, 0 };
    if (pool && count >= 64) {
        ore_parallel_for(pool, count, 32, job_mel_stream_frames, &ctx);
    } else {
        job_mel_stream_frames(&ctx, 0, count, 0);
    }
    if (ctx.oom) return 0;
    st->done_frames = ready;
    const int keep_from = st->done_frames * m->hop_length - pad - 1;
    if (keep_from > st->ring_base) {
        int drop = keep_from - st->ring_base;
        if (drop > st->ring_len) drop = st->ring_len;
        if (drop > 0) {
            if (drop < st->ring_len) {
                memmove(st->ring, st->ring + drop, (size_t) (st->ring_len - drop) * sizeof(float));
            }
            st->ring_len -= drop;
            st->ring_base += drop;
        }
    }
    return 1;
}

typedef struct {
    const float * log_mel;  // [n_frames][n_mels]
    float *       out;      // [n_mels][n_frames]
    int           n_mels;
    int           n_frames;
} mel_stream_norm_ctx;

static void job_mel_stream_norm(void * v, int i0, int i1, int thread) {
    mel_stream_norm_ctx * c        = (mel_stream_norm_ctx *) v;
    const int             n_frames = c->n_frames, n_norm = n_frames - 1, n_mels = c->n_mels;
    (void) thread;
    for (int i = i0; i < i1; ++i) {
        float * row = c->out + (size_t) i * (size_t) n_frames;
        double  sum = 0.0;
        for (int t = 0; t < n_norm; ++t) {
            const float val = c->log_mel[(size_t) t * (size_t) n_mels + (size_t) i];
            row[t]          = val;
            sum += (double) val;
        }
        const double mean  = sum / (double) n_norm;
        double       sumsq = 0.0;
        for (int t = 0; t < n_norm; ++t) {
            const double d = (double) row[t] - mean;
            sumsq += d * d;
        }
        const double inv = 1.0 / (sqrt(sumsq / (double) (n_norm - 1)) + k_norm_eps);
        for (int t = 0; t < n_norm; ++t) row[t] = (float) (((double) row[t] - mean) * inv);
        row[n_norm] = 0.0f;
    }
}

int ore_mel_stream_finish(ore_mel_stream * st, const float * pcm, int n_total, float * out, struct ore_pool * pool) {
    if (!st || !st->m || !pcm || !out) return 0;
    const ore_mel * m        = st->m;
    const int       n_frames = ore_mel_frames(m, n_total);
    if (n_frames < 3) return 0;
    if (!mel_stream_reserve(st, n_frames)) return 0;
    int match = (st->done_frames > 0 && st->done_frames <= n_frames &&
                 st->fed_samples > 0 && st->fed_samples <= n_total);
    if (match && mel_hash_update(k_mel_hash_init, pcm, st->fed_samples) != st->fp_hash) match = 0;
    if (!match) {
        st->done_frames = 0;
        st->fed_samples = 0;
        st->fp_hash     = k_mel_hash_init;
    }
    const int rem = n_frames - st->done_frames;
    if (rem > 0) {
        mel_stream_ctx ctx = { m, pcm, 0, n_total, st->done_frames, st->log_mel, 0 };
        if (pool && rem >= 64) {
            ore_parallel_for(pool, rem, 32, job_mel_stream_frames, &ctx);
        } else {
            job_mel_stream_frames(&ctx, 0, rem, 0);
        }
        if (ctx.oom) return 0;
    }
    mel_stream_norm_ctx nctx = { st->log_mel, out, m->n_mels, n_frames };
    if (pool && n_frames >= 256) {
        ore_parallel_for(pool, m->n_mels, 16, job_mel_stream_norm, &nctx);
    } else {
        job_mel_stream_norm(&nctx, 0, m->n_mels, 0);
    }
    return 1;
}
