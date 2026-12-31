// ore_dsp.c - Real-time zero-allocation audio front end for OpenRamble.
//
// Plain C11, zero external dependencies, zero network/process/env surface.
#include "ore_dsp.h"

#include "ore_base.h"

#include <stdlib.h>

#if defined(_MSC_VER)
#include <intrin.h>
typedef volatile long long ore_atomic_u64;
ORE_INLINE uint64_t ore_atomic_load_u64(const ore_atomic_u64 * a) {
    return (uint64_t) _InterlockedOr64((ore_atomic_u64 *) a, 0);
}
ORE_INLINE void ore_atomic_store_u64(ore_atomic_u64 * a, uint64_t v) {
    _InterlockedExchange64((ore_atomic_u64 *) a, (long long) v);
}
#else
typedef uint64_t ore_atomic_u64;
ORE_INLINE uint64_t ore_atomic_load_u64(const ore_atomic_u64 * a) {
    return __atomic_load_n(a, __ATOMIC_ACQUIRE);
}
ORE_INLINE void ore_atomic_store_u64(ore_atomic_u64 * a, uint64_t v) {
    __atomic_store_n(a, v, __ATOMIC_RELEASE);
}
#endif

// ---- 1. Lock-free / zero-alloc circular pre-roll ring buffer ----------------

struct ore_preroll {
    int            cap;
    int            heap_owned;
    ore_atomic_u64 seq;            // even = stable, odd = writer updating
    ore_atomic_u64 total_written;  // monotonic count of pushed samples
    ore_atomic_u64 floor_pos;      // samples before this were cleared/drained
    float *        buf;
};

static size_t align_up_8(size_t n) { return (n + 7u) & ~(size_t) 7u; }

size_t ore_preroll_required_bytes(int capacity_samples) {
    if (capacity_samples <= 0) return 0;
    return align_up_8(sizeof(struct ore_preroll)) + (size_t) capacity_samples * sizeof(float);
}

ore_preroll * ore_preroll_init_buffer(void * mem, size_t mem_bytes, int capacity_samples) {
    if (!mem || capacity_samples <= 0) return NULL;
    const size_t needed = ore_preroll_required_bytes(capacity_samples);
    if (needed == 0 || mem_bytes < needed) return NULL;
    memset(mem, 0, needed);
    struct ore_preroll * rb = (struct ore_preroll *) mem;
    rb->cap                 = capacity_samples;
    rb->heap_owned          = 0;
    rb->buf                 = (float *) ((uint8_t *) mem + align_up_8(sizeof(struct ore_preroll)));
    ore_atomic_store_u64(&rb->seq, 0);
    ore_atomic_store_u64(&rb->total_written, 0);
    ore_atomic_store_u64(&rb->floor_pos, 0);
    return rb;
}

ore_preroll * ore_preroll_open(int duration_ms, int sample_rate) {
    if (duration_ms <= 0) duration_ms = ORE_PREROLL_DEFAULT_MS;
    if (sample_rate <= 0) sample_rate = ORE_PREROLL_DEFAULT_SR;
    const int64_t cap64 = ((int64_t) duration_ms * (int64_t) sample_rate + 500) / 1000;
    if (cap64 <= 0 || cap64 > 16 * 60 * 48000) return NULL;
    const int    cap   = (int) cap64;
    const size_t bytes = ore_preroll_required_bytes(cap);
    void *       mem   = malloc(bytes);
    if (!mem) return NULL;
    ore_preroll * rb = ore_preroll_init_buffer(mem, bytes, cap);
    if (!rb) {
        free(mem);
        return NULL;
    }
    rb->heap_owned = 1;
    return rb;
}

void ore_preroll_close(ore_preroll * rb) {
    if (!rb) return;
    if (rb->heap_owned) free(rb);
}

void ore_preroll_reset(ore_preroll * rb) {
    if (!rb) return;
    const uint64_t s = ore_atomic_load_u64(&rb->seq);
    ore_atomic_store_u64(&rb->seq, s + 1u);
    const uint64_t w = ore_atomic_load_u64(&rb->total_written);
    ore_atomic_store_u64(&rb->floor_pos, w);
    ore_atomic_store_u64(&rb->seq, s + 2u);
}

void ore_preroll_push(ore_preroll * rb, const float * samples, int n_samples) {
    if (!rb || !samples || n_samples <= 0 || rb->cap <= 0) return;
    const int      cap = rb->cap;
    const uint64_t s   = ore_atomic_load_u64(&rb->seq);
    ore_atomic_store_u64(&rb->seq, s + 1u);

    uint64_t w = ore_atomic_load_u64(&rb->total_written);
    if (n_samples >= cap) {
        // Oversized push: only the final `cap` samples survive in the ring.
        const int     skip = n_samples - cap;
        const float * src  = samples + skip;
        const uint64_t nw  = w + (uint64_t) n_samples;
        const uint64_t st  = nw - (uint64_t) cap;
        const int      pos = (int) (st % (uint64_t) cap);
        const int      n1  = ORE_MIN(cap, cap - pos);
        memcpy(rb->buf + pos, src, (size_t) n1 * sizeof(float));
        if (n1 < cap) {
            memcpy(rb->buf, src + n1, (size_t) (cap - n1) * sizeof(float));
        }
        ore_atomic_store_u64(&rb->total_written, nw);
    } else {
        const int pos = (int) (w % (uint64_t) cap);
        const int n1  = ORE_MIN(n_samples, cap - pos);
        memcpy(rb->buf + pos, samples, (size_t) n1 * sizeof(float));
        if (n1 < n_samples) {
            memcpy(rb->buf, samples + n1, (size_t) (n_samples - n1) * sizeof(float));
        }
        ore_atomic_store_u64(&rb->total_written, w + (uint64_t) n_samples);
    }

    ore_atomic_store_u64(&rb->seq, s + 2u);
}

int ore_preroll_capacity(const ore_preroll * rb) { return rb ? rb->cap : 0; }

int ore_preroll_available(const ore_preroll * rb) {
    if (!rb) return 0;
    const uint64_t w  = ore_atomic_load_u64(&rb->total_written);
    const uint64_t fl = ore_atomic_load_u64(&rb->floor_pos);
    if (w <= fl) return 0;
    const uint64_t avail = w - fl;
    return avail > (uint64_t) rb->cap ? rb->cap : (int) avail;
}

int ore_preroll_snapshot(const ore_preroll * rb, float * out, int max_samples) {
    if (!rb || !out || max_samples <= 0) return 0;
    const int cap    = rb->cap;
    int       copied = 0;

    for (int attempt = 0; attempt < 16; ++attempt) {
        const uint64_t s1 = ore_atomic_load_u64(&rb->seq);
        if (s1 & 1u) continue;

        const uint64_t w  = ore_atomic_load_u64(&rb->total_written);
        const uint64_t fl = ore_atomic_load_u64(&rb->floor_pos);
        if (w <= fl) {
            copied = 0;
        } else {
            uint64_t avail = w - fl;
            if (avail > (uint64_t) cap) avail = (uint64_t) cap;
            const int take  = (int) avail < max_samples ? (int) avail : max_samples;
            const uint64_t start = w - (uint64_t) take;
            const int pos   = (int) (start % (uint64_t) cap);
            const int n1    = ORE_MIN(take, cap - pos);
            memcpy(out, rb->buf + pos, (size_t) n1 * sizeof(float));
            if (n1 < take) {
                memcpy(out + n1, rb->buf, (size_t) (take - n1) * sizeof(float));
            }
            copied = take;
        }

        const uint64_t s2 = ore_atomic_load_u64(&rb->seq);
        if (s1 == s2) return copied;
    }
    return copied;
}

int ore_preroll_drain(ore_preroll * rb, float * out, int max_samples) {
    if (!rb || !out || max_samples <= 0) return 0;
    const int n = ore_preroll_snapshot(rb, out, max_samples);
    ore_preroll_reset(rb);
    return n;
}

// ---- 2. Adaptive quiet/whisper gain lift + soft tanh limiter ----------------

void ore_dsp_whisper_init(ore_dsp_whisper_state * st, int sample_rate) {
    if (!st) return;
    st->target_rms   = 0.08f;
    st->max_gain     = 12.0f;
    st->noise_floor  = 0.0008f;
    st->knee         = 0.85f;
    st->env_rms      = 0.0f;
    st->current_gain = 1.0f;
    st->sample_rate  = sample_rate > 0 ? sample_rate : ORE_PREROLL_DEFAULT_SR;
}

static float soft_tanh_limit(float y, float knee) {
    const float ay = fabsf(y);
    if (ay <= knee) return y;
    const float headroom = 1.0f - knee;
    if (headroom <= 1e-5f) return y >= 0.0f ? 0.9999f : -0.9999f;
    const float limited = knee + headroom * tanhf((ay - knee) / headroom);
    return y >= 0.0f ? limited : -limited;
}

float ore_dsp_whisper_lift(ore_dsp_whisper_state * st, float * samples, int n_samples) {
    if (!samples || n_samples <= 0) return 1.0f;

    ore_dsp_whisper_state local;
    if (!st) {
        ore_dsp_whisper_init(&local, ORE_PREROLL_DEFAULT_SR);
        st = &local;
    }

    const int   sr        = st->sample_rate > 0 ? st->sample_rate : ORE_PREROLL_DEFAULT_SR;
    const int   frame_len = ORE_MAX(sr / 100, 32);  // 10 ms sub-frames (160 samples @ 16 kHz)
    const float target    = (isfinite(st->target_rms) && st->target_rms > 1e-4f) ? st->target_rms : 0.08f;
    const float max_g     = (isfinite(st->max_gain) && st->max_gain >= 1.0f) ? st->max_gain : 12.0f;
    const float nfloor    = (isfinite(st->noise_floor) && st->noise_floor > 0.0f) ? st->noise_floor : 0.0008f;
    float       knee      = isfinite(st->knee) ? st->knee : 0.85f;
    if (knee < 0.25f) knee = 0.25f;
    if (knee > 0.98f) knee = 0.98f;
    if (!isfinite(st->env_rms) || st->env_rms < 0.0f) st->env_rms = 0.0f;
    if (!isfinite(st->current_gain) || st->current_gain < 1.0f) st->current_gain = 1.0f;

    double gain_sum = 0.0;
    int    n_frames = 0;

    for (int off = 0; off < n_samples; off += frame_len) {
        const int len = ORE_MIN(frame_len, n_samples - off);
        double    sq  = 0.0;
        for (int i = 0; i < len; ++i) {
            float v = samples[off + i];
            if (!isfinite(v)) {
                v               = 0.0f;
                samples[off + i] = 0.0f;
            }
            sq += (double) v * (double) v;
        }
        float rms = sqrtf((float) (sq / (double) len));
        if (!isfinite(rms)) rms = 1.0f;

        // Smooth envelope: fast attack on onset, gentle release to avoid pumping.
        if (st->env_rms <= 0.0f) {
            st->env_rms = rms;
        } else {
            const float alpha = (rms > st->env_rms) ? 0.45f : 0.08f;
            st->env_rms       = st->env_rms + alpha * (rms - st->env_rms);
        }

        // Compute desired gain: ramp smoothly from 1.0 below noise_floor up to
        // target/env_rms above 2*noise_floor so quiet room noise is not amplified.
        float desired = 1.0f;
        if (st->env_rms > nfloor) {
            float raw_g = target / (st->env_rms + 1e-7f);
            if (raw_g < 1.0f) raw_g = 1.0f;
            if (raw_g > max_g) raw_g = max_g;
            // Smooth voice-activity gate factor in [0, 1] over [nfloor, 2*nfloor].
            float gate = (st->env_rms - nfloor) / nfloor;
            if (gate > 1.0f) gate = 1.0f;
            desired = 1.0f + gate * (raw_g - 1.0f);
        }

        // Smooth applied gain across sub-frames (fast release down on loud spikes).
        const float g_alpha = (desired < st->current_gain) ? 0.50f : 0.25f;
        const float g_start = st->current_gain;
        const float g_end   = g_start + g_alpha * (desired - g_start);
        st->current_gain    = g_end;

        const float inv_len = 1.0f / (float) len;
        for (int i = 0; i < len; ++i) {
            const float t = (float) i * inv_len;
            const float g = g_start + t * (g_end - g_start);
            samples[off + i] = soft_tanh_limit(samples[off + i] * g, knee);
        }

        gain_sum += 0.5 * ((double) g_start + (double) g_end);
        ++n_frames;
    }

    return n_frames > 0 ? (float) (gain_sum / (double) n_frames) : 1.0f;
}

// ---- 3. 80 Hz high-pass wind/rumble filter + keyboard-click suppressor ------

void ore_dsp_cleaner_init(ore_dsp_cleaner_state * st, int sample_rate, float cutoff_hz) {
    if (!st) return;
    memset(st, 0, sizeof(*st));
    const int   sr = sample_rate > 0 ? sample_rate : ORE_PREROLL_DEFAULT_SR;
    float       fc = (isfinite(cutoff_hz) && cutoff_hz > 0.0f) ? cutoff_hz : ORE_DSP_DEFAULT_HPF_HZ;
    const float nyq = 0.45f * (float) sr;
    if (fc > nyq) fc = nyq;

    // 2nd-order Butterworth HPF (Q = 1/sqrt(2)), Audio EQ Cookbook.
    const float w0    = 2.0f * 3.14159265358979323846f * fc / (float) sr;
    const float cs    = cosf(w0);
    const float sn    = sinf(w0);
    const float alpha = sn * 0.70710678118654752440f;  // sin(w0) / (2 * (1/sqrt(2)))
    const float a0    = 1.0f + alpha;
    const float inv0  = 1.0f / a0;

    st->b0           = (0.5f * (1.0f + cs)) * inv0;
    st->b1           = -(1.0f + cs) * inv0;
    st->b2           = (0.5f * (1.0f + cs)) * inv0;
    st->a1           = (-2.0f * cs) * inv0;
    st->a2           = (1.0f - alpha) * inv0;
    st->z1           = 0.0f;
    st->z2           = 0.0f;
    st->sample_rate  = sr;
    st->env_rms      = 0.0f;
    st->click_ratio  = 5.5f;
    st->click_floor  = 0.06f;
    st->max_click_ms = 4;
}

void ore_dsp_cleaner_reset(ore_dsp_cleaner_state * st) {
    if (!st) return;
    st->z1      = 0.0f;
    st->z2      = 0.0f;
    st->env_rms = 0.0f;
}

int ore_dsp_clean_frame(ore_dsp_cleaner_state * st, float * samples, int n_samples) {
    if (!st || !samples || n_samples <= 0) return 0;

    // Stage 1: 2nd-order Butterworth high-pass biquad (Direct Form II Transposed).
    const float b0 = st->b0, b1 = st->b1, b2 = st->b2;
    const float a1 = st->a1, a2 = st->a2;
    float       z1 = isfinite(st->z1) ? st->z1 : 0.0f;
    float       z2 = isfinite(st->z2) ? st->z2 : 0.0f;
    for (int i = 0; i < n_samples; ++i) {
        const float x = isfinite(samples[i]) ? samples[i] : 0.0f;
        float       y = b0 * x + z1;
        z1            = b1 * x - a1 * y + z2;
        z2            = b2 * x - a2 * y;
        if (!isfinite(y) || !isfinite(z1) || !isfinite(z2)) {
            y  = 0.0f;
            z1 = 0.0f;
            z2 = 0.0f;
        }
        samples[i] = y;
    }
    st->z1 = z1;
    st->z2 = z2;

    // Stage 2: Transient keyboard-click impulse suppressor.
    // Scans for ultra-short high-crest bursts (<= max_click_ms) that spike far
    // above the surrounding background envelope and cleanly attenuate only the
    // burst span while leaving sustained speech intact.
    const int     sr        = st->sample_rate > 0 ? st->sample_rate : ORE_PREROLL_DEFAULT_SR;
    const int64_t click_ms  = st->max_click_ms > 0 ? (int64_t) st->max_click_ms : 4;
    const int64_t max_w64   = ((int64_t) sr * click_ms) / 1000;
    const int     max_w     = max_w64 < 8 ? 8 : (max_w64 > 1000000 ? 1000000 : (int) max_w64);
    const int     ctx_w     = ORE_MAX(sr / 125, 32);  // 8 ms context window on each side
    const float   ratio     = (isfinite(st->click_ratio) && st->click_ratio > 1.5f) ? st->click_ratio : 5.5f;
    const float   floor_pk  = (isfinite(st->click_floor) && st->click_floor > 0.0f) ? st->click_floor : 0.06f;
    const float   env_decay = 1.0f / (float) ORE_MAX(sr / 25, 64);  // ~40 ms slow tracker
    if (!isfinite(st->env_rms) || st->env_rms < 0.0f) st->env_rms = 0.0f;

    int suppressed = 0;
    int i          = 0;
    while (i < n_samples) {
        const float ax     = fabsf(samples[i]);
        const float thresh = ORE_MAX(ratio * st->env_rms, floor_pk);
        if (ax > thresh) {
            // Measure how long the burst stays elevated above 0.35 * thresh.
            const float hold_th = 0.35f * thresh;
            int         end     = i + 1;
            int         quiet   = 0;
            float       burst_pk = ax;
            while (end < n_samples && (end - i) <= max_w + 16) {
                const float ae = fabsf(samples[end]);
                if (ae > burst_pk) burst_pk = ae;
                if (ae > hold_th) {
                    quiet = 0;
                } else {
                    ++quiet;
                    if (quiet >= 6) break;
                }
                ++end;
            }
            const int burst_end = (quiet >= 6) ? (end - quiet) : end;
            const int burst_len = burst_end - i;

            if (burst_len <= max_w) {
                // Verify both preceding and following context windows are much
                // quieter than the spike (rules out sustained speech plosives).
                double pre_sq = 0.0, post_sq = 0.0;
                int    pre_n = 0, post_n = 0;
                const int pre_s = ORE_MAX(0, i - ctx_w);
                for (int k = pre_s; k < i; ++k) {
                    pre_sq += (double) samples[k] * (double) samples[k];
                    ++pre_n;
                }
                const int post_e = ORE_MIN(n_samples, burst_end + ctx_w);
                for (int k = burst_end; k < post_e; ++k) {
                    post_sq += (double) samples[k] * (double) samples[k];
                    ++post_n;
                }
                const float pre_rms  = pre_n > 0 ? sqrtf((float) (pre_sq / (double) pre_n)) : st->env_rms;
                const float post_rms = post_n > 0 ? sqrtf((float) (post_sq / (double) post_n)) : st->env_rms;
                const float local_bg = ORE_MAX(ORE_MAX(pre_rms, post_rms), 1e-4f);

                if (burst_pk > ratio * local_bg) {
                    // Attenuate the click span smoothly down to ~1.5x local background.
                    const float cap_amp = ORE_MAX(1.5f * local_bg, 0.01f);
                    const float scale   = cap_amp / (burst_pk + 1e-7f);
                    const int   s0      = ORE_MAX(0, i - 2);
                    const int   s1      = ORE_MIN(n_samples, burst_end + 2);
                    for (int k = s0; k < s1; ++k) {
                        samples[k] *= scale;
                    }
                    ++suppressed;
                    i = s1;
                    continue;
                }
            }
        }
        // Update slow background envelope only on non-click samples.
        st->env_rms = st->env_rms + env_decay * (ax - st->env_rms);
        ++i;
    }

    return suppressed;
}

// ---- 4. Lightweight normalized LMS acoustic echo attenuation ----------------

struct ore_dsp_aec_state {
    int     n_taps;
    float   step_size;
    float   eps;
    float * weights;     // [n_taps] adaptive FIR weights
    float * delay_line;  // [n_taps] circular far-end reference buffer
    int     head;        // index of newest reference sample
    float   ref_energy;  // running sum of delay_line^2
    float   mic_pow;     // smoothed mic power
    float   yhat_pow;    // smoothed predicted-echo power
    float   err_pow;     // smoothed residual power
    float   converged;   // 0..1 echo-path lock confidence
    int     recalc_ctr;
};

ore_dsp_aec_state * ore_dsp_aec_open(int n_taps, float step_size) {
    if (n_taps <= 0) n_taps = ORE_DSP_AEC_DEFAULT_TAPS;
    if (n_taps > 4096) n_taps = 4096;
    if (!isfinite(step_size) || step_size <= 0.0f) step_size = ORE_DSP_AEC_DEFAULT_STEP;
    if (step_size > 1.0f) step_size = 1.0f;

    ore_dsp_aec_state * st = (ore_dsp_aec_state *) calloc(1, sizeof(*st));
    if (!st) return NULL;
    st->weights    = (float *) calloc((size_t) n_taps, sizeof(float));
    st->delay_line = (float *) calloc((size_t) n_taps, sizeof(float));
    if (!st->weights || !st->delay_line) {
        ore_dsp_aec_close(st);
        return NULL;
    }
    st->n_taps    = n_taps;
    st->step_size = step_size;
    st->eps       = 1e-4f;
    return st;
}

void ore_dsp_aec_close(ore_dsp_aec_state * st) {
    if (!st) return;
    free(st->weights);
    free(st->delay_line);
    free(st);
}

void ore_dsp_aec_reset(ore_dsp_aec_state * st) {
    if (!st) return;
    memset(st->weights, 0, (size_t) st->n_taps * sizeof(float));
    memset(st->delay_line, 0, (size_t) st->n_taps * sizeof(float));
    st->head       = 0;
    st->ref_energy = 0.0f;
    st->mic_pow    = 0.0f;
    st->yhat_pow   = 0.0f;
    st->err_pow    = 0.0f;
    st->converged  = 0.0f;
    st->recalc_ctr = 0;
}

ore_status ore_dsp_aec(ore_dsp_aec_state * st, const float * mic, const float * ref, float * out, int n_samples) {
    if (!st || !mic || !ref || !out || n_samples < 0) return ORE_ERR_INVALID;
    if (n_samples == 0) return ORE_OK;

    const int   L    = st->n_taps;
    const float mu   = st->step_size;
    const float eps  = st->eps;
    float *     w    = st->weights;
    float *     dl   = st->delay_line;
    int         head = st->head;
    float       re   = st->ref_energy;

    for (int n = 0; n < n_samples; ++n) {
        const float r = isfinite(ref[n]) ? ref[n] : 0.0f;
        const float d = isfinite(mic[n]) ? mic[n] : 0.0f;

        // Advance circular buffer backwards so tap k is at (head + k) % L.
        head = (head == 0) ? (L - 1) : (head - 1);
        const float old_r = dl[head];
        dl[head]          = r;
        re += r * r - old_r * old_r;
        if (++st->recalc_ctr >= 256 || re < 0.0f || !isfinite(re)) {
            st->recalc_ctr = 0;
            double sum     = 0.0;
            for (int k = 0; k < L; ++k) sum += (double) dl[k] * (double) dl[k];
            re = isfinite((float) sum) ? (float) sum : 0.0f;
        }

        // Split dot product around circular wrap to avoid modulo inside inner loop.
        const int n1   = L - head;
        float     yhat = 0.0f;
        const float * dl1 = dl + head;
        for (int k = 0; k < n1; ++k) yhat += w[k] * dl1[k];
        float * w2 = w + n1;
        for (int k = 0; k < head; ++k) yhat += w2[k] * dl[k];

        const float err = isfinite(d - yhat) ? (d - yhat) : 0.0f;
        out[n]          = err;

        // Track smoothed powers (fast attack on residual) for double-talk protection.
        const float d2 = d * d;
        const float y2 = yhat * yhat;
        const float e2 = err * err;
        if (isfinite(d2) && isfinite(y2) && isfinite(e2)) {
            st->mic_pow  = (d2 > st->mic_pow ? 0.20f : 0.02f) * d2 + (d2 > st->mic_pow ? 0.80f : 0.98f) * st->mic_pow;
            st->yhat_pow = 0.98f * st->yhat_pow + 0.02f * y2;
            st->err_pow  = (e2 > st->err_pow ? 0.25f : 0.02f) * e2 + (e2 > st->err_pow ? 0.75f : 0.98f) * st->err_pow;
        }

        if (st->yhat_pow > 1e-5f && st->err_pow < 0.20f * st->mic_pow) {
            st->converged = ORE_MIN(1.0f, st->converged + 0.005f);
        }

        // Adapt when far-end is active; once the echo path is locked, freeze
        // adaptation whenever residual energy spikes (near-end double-talk).
        if (re > 1e-6f && isfinite(re)) {
            float eff_mu = mu;
            if (st->converged > 0.5f && st->yhat_pow > 1e-5f) {
                if (e2 > 2.0f * st->yhat_pow || st->err_pow > 0.30f * st->yhat_pow) {
                    eff_mu = mu * 0.002f;
                }
            }
            const float step = eff_mu * err / (re + eps);
            if (isfinite(step)) {
                for (int k = 0; k < n1; ++k) w[k] = 0.99999f * w[k] + step * dl1[k];
                for (int k = 0; k < head; ++k) w2[k] = 0.99999f * w2[k] + step * dl[k];
            }
        }
    }

    st->head       = head;
    st->ref_energy = re;
    return ORE_OK;
}
