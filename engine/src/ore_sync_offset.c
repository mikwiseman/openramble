// ore_sync_offset.c - Zero-allocation AV offset estimator & running pair store.
//
// Portable C11, zero external libraries, zero heap allocations while running,
// passes engine/scripts/check-symbols.sh.
#include "ore_sync_offset.h"
#include "ore_sync_internal.h"
#include "ore_base.h"

#include <math.h>
#include <stdio.h>
#include <string.h>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

#define ORSO_MAGIC         "ORSO01\0\0"
#define ORSO_MAGIC_BYTES   8u
#define ORSO_VERSION       1u
#define ORSO_HEADER_BYTES  16u
#define ORSO_PAIR_BYTES    72u
#define ORSO_TRAILER_BYTES 4u
#define ORSO_MAX_FILE_BYTES \
    (ORSO_HEADER_BYTES + (size_t) ORE_SYNC_OFFSET_MAX_PAIRS * ORSO_PAIR_BYTES + ORSO_TRAILER_BYTES)

static void orso_set_err(const char ** error, const char * msg) {
    if (error) *error = msg;
}

static inline float clampf_local(float x, float lo, float hi) {
    return x < lo ? lo : (x > hi ? hi : x);
}

static void sort_f32_small(float * a, int n) {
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

static float median_f32_small(float * a, int n) {
    if (n <= 0) return 0.0f;
    sort_f32_small(a, n);
    return (n & 1) ? a[n >> 1] : 0.5f * (a[(n >> 1) - 1] + a[n >> 1]);
}

// IEEE 802.3 CRC32 (matches ore_hints.c / ore_mine.c).
static uint32_t orso_crc32(const uint8_t * data, size_t len) {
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

static inline uint32_t rd32(const uint8_t * p) { uint32_t v; memcpy(&v, p, 4); return v; }
static inline uint64_t rd64(const uint8_t * p) { uint64_t v; memcpy(&v, p, 8); return v; }
static inline float    rdf32(const uint8_t * p) { float v; memcpy(&v, p, 4); return v; }
static inline void     wr32(uint8_t * p, uint32_t v) { memcpy(p, &v, 4); }
static inline void     wr64(uint8_t * p, uint64_t v) { memcpy(p, &v, 8); }
static inline void     wrf32(uint8_t * p, float v) { memcpy(p, &v, 4); }

ore_sync_offset_config ore_sync_offset_default_config(void) {
    ore_sync_offset_config cfg;
    cfg.min_takes         = 3u;
    cfg.max_spread_ms     = 35.0f;
    cfg.max_step_ms       = 40.0f;
    cfg.min_certainty     = 3.5f;
    cfg.min_peak_corr     = 0.14f;
    cfg.min_peak_margin   = 0.05f;
    cfg.min_seen_frames   = 35;
    cfg.min_active_frames = 25;
    return cfg;
}

// ---- Single-take offset readout & batch estimation --------------------------

ore_status ore_sync_offset_read(
    const ore_sync *               sync,
    const ore_sync_offset_config * cfg_in,
    ore_sync_offset_result *       out) {
    if (!sync || !out) return ORE_ERR_INVALID;
    memset(out, 0, sizeof(*out));

    ore_sync_lag_snapshot snap;
    if (!ore_sync_snapshot_lags(sync, &snap)) return ORE_ERR_INVALID;

    const ore_sync_offset_config cfg = cfg_in ? *cfg_in : ore_sync_offset_default_config();

    int   bi     = ORE_SYNC_MAX_LAG;
    float best_v = -1e9f;
    for (int li = 0; li < ORE_SYNC_OFFSET_NLAGS; ++li) {
        const float v = isfinite(snap.curve[li]) ? snap.curve[li] : 0.0f;
        out->curve[li] = v;
        if (v > best_v) {
            best_v = v;
            bi     = li;
        }
    }

    float frac = 0.0f;
    const int interior = (bi > 0 && bi < ORE_SYNC_OFFSET_NLAGS - 1) ? 1 : 0;
    if (interior) {
        const float ym  = out->curve[bi - 1];
        const float y0  = out->curve[bi];
        const float yp  = out->curve[bi + 1];
        const float den = ym - 2.0f * y0 + yp;
        if (den < -1e-6f) {
            frac = clampf_local(0.5f * (ym - yp) / den, -0.5f, 0.5f);
        }
    }

    float off_vals[ORE_SYNC_OFFSET_NLAGS];
    float abs_dev[ORE_SYNC_OFFSET_NLAGS];
    int   n_off       = 0;
    float second_peak = -1e9f;
    for (int j = 0; j < ORE_SYNC_OFFSET_NLAGS; ++j) {
        const int d = j >= bi ? (j - bi) : (bi - j);
        if (d >= 3) {
            off_vals[n_off++] = out->curve[j];
            if (out->curve[j] > second_peak) second_peak = out->curve[j];
        }
    }
    const float med = median_f32_small(off_vals, n_off);
    for (int j = 0; j < n_off; ++j) abs_dev[j] = fabsf(off_vals[j] - med);
    const float mad       = median_f32_small(abs_dev, n_off) + 0.015f;
    const float certainty = (best_v - med) / mad;
    const float margin    = (n_off > 0) ? (best_v - second_peak) : 0.0f;

    out->shift_ms        = ((float) (bi - ORE_SYNC_MAX_LAG) + frac) * 40.0f;
    out->certainty       = isfinite(certainty) ? certainty : 0.0f;
    out->peak_corr       = best_v;
    out->zero_corr       = out->curve[ORE_SYNC_MAX_LAG];
    out->peak_margin     = isfinite(margin) ? margin : 0.0f;
    out->at_boundary     = interior ? 0 : 1;
    out->best_lag_frames = bi - ORE_SYNC_MAX_LAG;
    out->total_frames    = snap.total_frames;
    out->seen_frames     = snap.seen_frames;
    out->active_frames   = snap.active_frames;

    const int enough_frames = (snap.seen_frames >= cfg.min_seen_frames) &&
                              (snap.active_frames >= cfg.min_active_frames) &&
                              (snap.total_weight >= 2.0);
    const int margin_ok     = (out->peak_margin >= cfg.min_peak_margin) ||
                              (out->peak_corr >= 0.24f && out->peak_margin >= 0.5f * cfg.min_peak_margin);
    const int peak_ok       = (out->certainty >= cfg.min_certainty) &&
                              (out->peak_corr >= cfg.min_peak_corr) &&
                              margin_ok;

    out->is_sure = (interior && enough_frames && peak_ok) ? 1 : 0;
    return ORE_OK;
}

static void fill_pcm_frame(const float * pcm16k, int n_samples, int frame_idx, float out640[ORE_SYNC_HOP_SAMPLES]) {
    const int s0    = frame_idx * ORE_SYNC_HOP_SAMPLES;
    int       avail = n_samples - s0;
    if (avail < 0) avail = 0;
    if (avail > ORE_SYNC_HOP_SAMPLES) avail = ORE_SYNC_HOP_SAMPLES;
    if (avail > 0) {
        memcpy(out640, pcm16k + s0, (size_t) avail * sizeof(float));
    }
    if (avail < ORE_SYNC_HOP_SAMPLES) {
        memset(out640 + avail, 0, (size_t) (ORE_SYNC_HOP_SAMPLES - avail) * sizeof(float));
    }
}

ore_status ore_sync_offset_estimate_crop96(
    ore_sync *                     sync,
    const float *                  pcm16k,
    int                            n_samples,
    const uint8_t *                crops96,
    const uint8_t *                seen,
    const ore_sync_mouth_points *  points,
    int                            n_frames,
    const ore_sync_offset_config * cfg,
    ore_sync_offset_result *       out) {
    if (!sync || !pcm16k || !crops96 || !seen || !out || n_samples <= 0 || n_frames <= 0) {
        return ORE_ERR_INVALID;
    }
    ore_sync_set_locked_lag(sync, 0, 0);
    ore_sync_reset(sync);
    ore_sync_set_offset_fast_mode(sync, 1);
    float          pcm640[ORE_SYNC_HOP_SAMPLES];
    ore_sync_frame frame;
    const size_t   stride = (size_t) ORE_SYNC_CROP96_SIZE * (size_t) ORE_SYNC_CROP96_SIZE;
    for (int t = 0; t < n_frames; ++t) {
        fill_pcm_frame(pcm16k, n_samples, t, pcm640);
        const int is_seen = seen[t] != 0 ? 1 : 0;
        const ore_sync_mouth_points * pt = (is_seen && points) ? &points[t] : NULL;
        const ore_status st = ore_sync_step_crop96(
            sync, pcm640, is_seen, is_seen ? (crops96 + (size_t) t * stride) : NULL, pt, &frame);
        if (st != ORE_OK) {
            ore_sync_set_offset_fast_mode(sync, 0);
            return st;
        }
    }
    ore_sync_set_offset_fast_mode(sync, 0);
    return ore_sync_offset_read(sync, cfg, out);
}

ore_status ore_sync_offset_estimate_crop88(
    ore_sync *                     sync,
    const float *                  pcm16k,
    int                            n_samples,
    const uint8_t *                crops88,
    const uint8_t *                seen,
    const ore_sync_mouth_points *  points,
    int                            n_frames,
    const ore_sync_offset_config * cfg,
    ore_sync_offset_result *       out) {
    if (!sync || !pcm16k || !crops88 || !seen || !out || n_samples <= 0 || n_frames <= 0) {
        return ORE_ERR_INVALID;
    }
    ore_sync_set_locked_lag(sync, 0, 0);
    ore_sync_reset(sync);
    ore_sync_set_offset_fast_mode(sync, 1);
    float          pcm640[ORE_SYNC_HOP_SAMPLES];
    ore_sync_frame frame;
    const size_t   stride = (size_t) ORE_SYNC_CROP88_SIZE * (size_t) ORE_SYNC_CROP88_SIZE;
    for (int t = 0; t < n_frames; ++t) {
        fill_pcm_frame(pcm16k, n_samples, t, pcm640);
        const int is_seen = seen[t] != 0 ? 1 : 0;
        const ore_sync_mouth_points * pt = (is_seen && points) ? &points[t] : NULL;
        const ore_status st = ore_sync_step_crop88(
            sync, pcm640, is_seen, is_seen ? (crops88 + (size_t) t * stride) : NULL, pt, &frame);
        if (st != ORE_OK) {
            ore_sync_set_offset_fast_mode(sync, 0);
            return st;
        }
    }
    ore_sync_set_offset_fast_mode(sync, 0);
    return ore_sync_offset_read(sync, cfg, out);
}

ore_status ore_sync_offset_estimate_raw_f32(
    ore_sync *                     sync,
    const float *                  pcm16k,
    int                            n_samples,
    const uint8_t *                mouths_18x14,
    const uint8_t *                seen,
    const ore_sync_mouth_points *  points,
    int                            n_frames,
    const ore_sync_offset_config * cfg,
    ore_sync_offset_result *       out) {
    if (!sync || !pcm16k || !mouths_18x14 || !seen || !out || n_samples <= 0 || n_frames <= 0) {
        return ORE_ERR_INVALID;
    }
    ore_sync_set_locked_lag(sync, 0, 0);
    ore_sync_reset(sync);
    ore_sync_set_offset_fast_mode(sync, 1);
    float          pcm640[ORE_SYNC_HOP_SAMPLES];
    ore_sync_frame frame;
    for (int t = 0; t < n_frames; ++t) {
        fill_pcm_frame(pcm16k, n_samples, t, pcm640);
        const int is_seen = seen[t] != 0 ? 1 : 0;
        const float op    = (is_seen && points) ? points[t].opening : 0.0f;
        const float wd    = (is_seen && points) ? points[t].width : 0.25f;
        const ore_status st = ore_sync_step_raw_f32(
            sync, pcm640, is_seen, op, wd,
            is_seen ? (mouths_18x14 + (size_t) t * (size_t) ORE_SYNC_MOUTH_PIXELS) : NULL, &frame);
        if (st != ORE_OK) {
            ore_sync_set_offset_fast_mode(sync, 0);
            return st;
        }
    }
    ore_sync_set_offset_fast_mode(sync, 0);
    return ore_sync_offset_read(sync, cfg, out);
}

static ore_status score_shifted_common(
    ore_sync *                    sync,
    const float *                 pcm16k,
    int                           n_samples,
    const uint8_t *               crops,
    int                           is_crop96,
    const uint8_t *               seen,
    const ore_sync_mouth_points * points,
    int                           n_frames,
    float                         repair_shift_ms,
    ore_sync_offset_match_score * out) {
    if (!sync || !pcm16k || !crops || !seen || !out || n_samples <= 0 || n_frames <= 0 || !isfinite(repair_shift_ms)) {
        return ORE_ERR_INVALID;
    }
    memset(out, 0, sizeof(*out));
    const int shift_frames = (int) llround((double) repair_shift_ms / 40.0);
    // Lock ore_sync lag to 0 so we directly measure match quality at the shifted alignment.
    ore_sync_set_locked_lag(sync, 0, 1);
    ore_sync_reset(sync);

    float          pcm640[ORE_SYNC_HOP_SAMPLES];
    ore_sync_frame frame;
    const size_t   stride = is_crop96
        ? ((size_t) ORE_SYNC_CROP96_SIZE * (size_t) ORE_SYNC_CROP96_SIZE)
        : ((size_t) ORE_SYNC_CROP88_SIZE * (size_t) ORE_SYNC_CROP88_SIZE);

    double sum_sync  = 0.0;
    double sum_logit = 0.0;
    int    n_seen    = 0;
    // Fixed stack reservoir (zero heap alloc) for p75 owner_logit.
    enum { SCORE_SAMPLE_CAP = 512 };
    float sample_logits[SCORE_SAMPLE_CAP];
    int   n_sampled = 0;

    for (int t = 0; t < n_frames; ++t) {
        fill_pcm_frame(pcm16k, n_samples, t, pcm640);
        // Positive repair_shift_ms removes positive camera lag: pull later visual frame `t + shift_frames`.
        const int tv      = t + shift_frames;
        const int is_seen = (tv >= 0 && tv < n_frames && seen[tv] != 0) ? 1 : 0;
        const ore_sync_mouth_points * pt = (is_seen && points) ? &points[tv] : NULL;
        const uint8_t * crop = is_seen ? (crops + (size_t) tv * stride) : NULL;
        const ore_status st = is_crop96
            ? ore_sync_step_crop96(sync, pcm640, is_seen, crop, pt, &frame)
            : ore_sync_step_crop88(sync, pcm640, is_seen, crop, pt, &frame);
        if (st != ORE_OK) {
            ore_sync_set_locked_lag(sync, 0, 0);
            return st;
        }
        if (is_seen) {
            // Skip initial 12-frame warmup so causal EMAs have settled.
            if (t >= 12) {
                sum_sync += (double) frame.sync_score;
                sum_logit += (double) frame.owner_logit;
                n_seen++;
                if (n_sampled < SCORE_SAMPLE_CAP) {
                    sample_logits[n_sampled++] = frame.owner_logit;
                }
            }
        }
    }

    ore_sync_set_locked_lag(sync, 0, 0);

    out->seen_frames = n_seen;
    if (n_seen > 0) {
        out->mean_sync_score  = (float) (sum_sync / (double) n_seen);
        out->mean_owner_logit = (float) (sum_logit / (double) n_seen);
        if (n_sampled > 0) {
            sort_f32_small(sample_logits, n_sampled);
            int idx = (n_sampled * 3) / 4;
            if (idx >= n_sampled) idx = n_sampled - 1;
            out->p75_owner_logit = sample_logits[idx];
        }
    }
    return ORE_OK;
}

ore_status ore_sync_offset_score_crop96(
    ore_sync *                    sync,
    const float *                 pcm16k,
    int                           n_samples,
    const uint8_t *               crops96,
    const uint8_t *               seen,
    const ore_sync_mouth_points * points,
    int                           n_frames,
    float                         repair_shift_ms,
    ore_sync_offset_match_score * out) {
    return score_shifted_common(sync, pcm16k, n_samples, crops96, 1, seen, points, n_frames, repair_shift_ms, out);
}

ore_status ore_sync_offset_score_crop88(
    ore_sync *                    sync,
    const float *                 pcm16k,
    int                           n_samples,
    const uint8_t *               crops88,
    const uint8_t *               seen,
    const ore_sync_mouth_points * points,
    int                           n_frames,
    float                         repair_shift_ms,
    ore_sync_offset_match_score * out) {
    return score_shifted_common(sync, pcm16k, n_samples, crops88, 0, seen, points, n_frames, repair_shift_ms, out);
}

// ---- Running per-(camera, microphone) pair store ----------------------------

uint64_t ore_sync_offset_pair_hash(const char * camera_uid, const char * mic_uid) {
    uint64_t h = 14695981039346656037ULL;  // FNV-1a 64-bit offset basis
    const uint64_t prime = 1099511628211ULL;
    if (camera_uid) {
        for (const unsigned char * p = (const unsigned char *) camera_uid; *p; ++p) {
            h ^= (uint64_t) (*p);
            h *= prime;
        }
    }
    h ^= 0x1fULL;
    h *= prime;
    if (mic_uid) {
        for (const unsigned char * p = (const unsigned char *) mic_uid; *p; ++p) {
            h ^= (uint64_t) (*p);
            h *= prime;
        }
    }
    return h != 0ULL ? h : 1ULL;
}

void ore_sync_offset_store_init(ore_sync_offset_store * store) {
    if (!store) return;
    memset(store, 0, sizeof(*store));
}

static int find_pair_index(const ore_sync_offset_store * store, uint64_t device_hash) {
    if (!store || device_hash == 0ULL) return -1;
    const uint32_t n = store->n_pairs <= ORE_SYNC_OFFSET_MAX_PAIRS ? store->n_pairs : ORE_SYNC_OFFSET_MAX_PAIRS;
    for (uint32_t i = 0; i < n; ++i) {
        if (store->pairs[i].device_hash == device_hash) return (int) i;
    }
    return -1;
}

int ore_sync_offset_store_query(
    const ore_sync_offset_store * store,
    uint64_t                      device_hash,
    float *                       out_shift_ms,
    float *                       out_spread_ms,
    uint32_t *                    out_count) {
    if (out_shift_ms)  *out_shift_ms  = 0.0f;
    if (out_spread_ms) *out_spread_ms = 0.0f;
    if (out_count)     *out_count     = 0u;
    const int idx = find_pair_index(store, device_hash);
    if (idx < 0) return 0;

    const ore_sync_offset_pair * p = &store->pairs[idx];
    if (out_spread_ms) *out_spread_ms = isfinite(p->spread_ms) ? p->spread_ms : 0.0f;
    if (out_count)     *out_count     = p->count;
    if (p->is_active && isfinite(p->applied_shift_ms)) {
        if (out_shift_ms) *out_shift_ms = clampf_local(p->applied_shift_ms, -480.0f, 480.0f);
        return 1;
    }
    return 0;
}

int ore_sync_offset_store_observe(
    ore_sync_offset_store *        store,
    uint64_t                       device_hash,
    const ore_sync_offset_result * obs,
    const ore_sync_offset_config * cfg_in,
    ore_sync_offset_pair *         out_pair) {
    if (!store || device_hash == 0ULL || !obs) return 0;
    if (!obs->is_sure || !isfinite(obs->shift_ms) || obs->shift_ms < -480.0f || obs->shift_ms > 480.0f) {
        return 0;
    }
    const ore_sync_offset_config cfg = cfg_in ? *cfg_in : ore_sync_offset_default_config();

    int idx = find_pair_index(store, device_hash);
    if (idx < 0) {
        if (store->n_pairs < ORE_SYNC_OFFSET_MAX_PAIRS) {
            idx = (int) store->n_pairs++;
        } else {
            // Evict lowest-count slot.
            uint32_t min_c = store->pairs[0].count;
            idx = 0;
            for (uint32_t i = 1; i < ORE_SYNC_OFFSET_MAX_PAIRS; ++i) {
                if (store->pairs[i].count < min_c) {
                    min_c = store->pairs[i].count;
                    idx   = (int) i;
                }
            }
        }
        memset(&store->pairs[idx], 0, sizeof(store->pairs[idx]));
        store->pairs[idx].device_hash = device_hash;
    }

    ore_sync_offset_pair * p = &store->pairs[idx];
    const uint8_t pos        = (uint8_t) (p->window_pos % ORE_SYNC_OFFSET_WINDOW);
    p->recent_ms[pos]        = obs->shift_ms;
    p->window_pos            = (uint8_t) ((pos + 1u) % ORE_SYNC_OFFSET_WINDOW);
    if (p->window_len < ORE_SYNC_OFFSET_WINDOW) p->window_len++;
    if (p->count < UINT32_MAX) p->count++;

    float vals[ORE_SYNC_OFFSET_WINDOW];
    float devs[ORE_SYNC_OFFSET_WINDOW];
    const int n = (int) p->window_len;
    for (int i = 0; i < n; ++i) vals[i] = p->recent_ms[i];
    const float med = median_f32_small(vals, n);
    for (int i = 0; i < n; ++i) devs[i] = fabsf(p->recent_ms[i] - med);
    const float mad = median_f32_small(devs, n);

    p->median_shift_ms = med;
    p->spread_ms       = mad;

    const uint32_t min_takes = cfg.min_takes > 0u ? cfg.min_takes : 1u;
    const float    max_step  = (isfinite(cfg.max_step_ms) && cfg.max_step_ms > 0.0f) ? cfg.max_step_ms : 40.0f;
    const int      steady    = (p->count >= min_takes && mad <= cfg.max_spread_ms) ? 1 : 0;

    if (steady) {
        const float target = clampf_local(med, -480.0f, 480.0f);
        float       delta  = target - p->applied_shift_ms;
        if (delta > max_step) delta = max_step;
        else if (delta < -max_step) delta = -max_step;
        p->applied_shift_ms = clampf_local(p->applied_shift_ms + delta, -480.0f, 480.0f);
        p->is_active        = 1u;
    } else {
        p->is_active = 0u;
    }

    if (out_pair) *out_pair = *p;
    return 1;
}

int ore_sync_offset_store_forget(ore_sync_offset_store * store, uint64_t device_hash) {
    const int idx = find_pair_index(store, device_hash);
    if (idx < 0) return 0;
    const uint32_t last = store->n_pairs - 1u;
    if ((uint32_t) idx < last) {
        store->pairs[idx] = store->pairs[last];
    }
    memset(&store->pairs[last], 0, sizeof(store->pairs[last]));
    store->n_pairs = last;
    return 1;
}

void ore_sync_offset_store_clear(ore_sync_offset_store * store) {
    ore_sync_offset_store_init(store);
}

// ---- Atomic binary persistence (ORSO01 + CRC32, zero heap alloc) ------------

static ore_atomic_i32 g_orso_tmp_seq = 0;

static int orso_next_seq(void) {
#if defined(_MSC_VER)
    return (int) _InterlockedIncrement(&g_orso_tmp_seq);
#else
    return __atomic_add_fetch(&g_orso_tmp_seq, 1, __ATOMIC_RELAXED);
#endif
}

ore_status ore_sync_offset_store_save(
    const ore_sync_offset_store * store,
    const char *                  path,
    const char **                 error) {
    if (!store || !path || !*path) {
        orso_set_err(error, "ore_sync_offset: invalid save arguments");
        return ORE_ERR_INVALID;
    }
    if (store->n_pairs > ORE_SYNC_OFFSET_MAX_PAIRS) {
        orso_set_err(error, "ore_sync_offset: invalid pair count");
        return ORE_ERR_INVALID;
    }

    uint8_t buf[ORSO_MAX_FILE_BYTES];
    size_t  off = 0;
    memcpy(buf + off, ORSO_MAGIC, ORSO_MAGIC_BYTES);
    off += ORSO_MAGIC_BYTES;
    wr32(buf + off, ORSO_VERSION);
    off += 4;
    wr32(buf + off, store->n_pairs);
    off += 4;

    for (uint32_t i = 0; i < store->n_pairs; ++i) {
        const ore_sync_offset_pair * p = &store->pairs[i];
        if (!isfinite(p->applied_shift_ms) || !isfinite(p->median_shift_ms) || !isfinite(p->spread_ms) ||
            p->window_len > ORE_SYNC_OFFSET_WINDOW) {
            orso_set_err(error, "ore_sync_offset: non-finite pair state");
            return ORE_ERR_INVALID;
        }
        wr64(buf + off, p->device_hash);        off += 8;
        wrf32(buf + off, p->applied_shift_ms);  off += 4;
        wrf32(buf + off, p->median_shift_ms);   off += 4;
        wrf32(buf + off, p->spread_ms);         off += 4;
        wr32(buf + off, p->count);              off += 4;
        buf[off++] = p->window_len;
        buf[off++] = (uint8_t) (p->window_pos % ORE_SYNC_OFFSET_WINDOW);
        buf[off++] = p->is_active ? 1u : 0u;
        buf[off++] = 0u;
        for (int j = 0; j < ORE_SYNC_OFFSET_WINDOW; ++j) {
            const float v = (j < (int) p->window_len && isfinite(p->recent_ms[j])) ? p->recent_ms[j] : 0.0f;
            wrf32(buf + off, v);
            off += 4;
        }
    }

    const uint32_t crc = orso_crc32(buf, off);
    wr32(buf + off, crc);
    off += 4;

    char tmp_path[1024];
    const int seq = orso_next_seq();
    const int n   = snprintf(tmp_path, sizeof(tmp_path), "%s.tmp.%d", path, seq);
    if (n <= 0 || (size_t) n >= sizeof(tmp_path)) {
        orso_set_err(error, "ore_sync_offset: save path too long");
        return ORE_ERR_INVALID;
    }

#if defined(_WIN32)
    HANDLE hf = CreateFileA(tmp_path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (hf == INVALID_HANDLE_VALUE) {
        orso_set_err(error, "ore_sync_offset: cannot create temp file");
        return ORE_ERR_INVALID;
    }
    DWORD written = 0;
    BOOL  ok      = WriteFile(hf, buf, (DWORD) off, &written, NULL);
    CloseHandle(hf);
    if (!ok || written != (DWORD) off) {
        DeleteFileA(tmp_path);
        orso_set_err(error, "ore_sync_offset: write failed");
        return ORE_ERR_INVALID;
    }
    if (!MoveFileExA(tmp_path, path, MOVEFILE_REPLACE_EXISTING)) {
        DeleteFileA(tmp_path);
        orso_set_err(error, "ore_sync_offset: atomic rename failed");
        return ORE_ERR_INVALID;
    }
#else
    const int fd = open(tmp_path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) {
        orso_set_err(error, "ore_sync_offset: cannot create temp file");
        return ORE_ERR_INVALID;
    }
    size_t done = 0;
    while (done < off) {
        const ssize_t w = write(fd, buf + done, off - done);
        if (w <= 0) {
            close(fd);
            unlink(tmp_path);
            orso_set_err(error, "ore_sync_offset: write failed");
            return ORE_ERR_INVALID;
        }
        done += (size_t) w;
    }
    if (close(fd) != 0) {
        unlink(tmp_path);
        orso_set_err(error, "ore_sync_offset: close failed");
        return ORE_ERR_INVALID;
    }
    if (rename(tmp_path, path) != 0) {
        unlink(tmp_path);
        orso_set_err(error, "ore_sync_offset: atomic rename failed");
        return ORE_ERR_INVALID;
    }
#endif
    return ORE_OK;
}

static ore_status parse_orso_bytes(const uint8_t * data, size_t size, ore_sync_offset_store * out, const char ** error) {
    if (size < ORSO_HEADER_BYTES + ORSO_TRAILER_BYTES || size > ORSO_MAX_FILE_BYTES) {
        orso_set_err(error, "ore_sync_offset: invalid file size");
        return ORE_ERR_INVALID;
    }
    if (memcmp(data, ORSO_MAGIC, ORSO_MAGIC_BYTES) != 0) {
        orso_set_err(error, "ore_sync_offset: invalid magic");
        return ORE_ERR_INVALID;
    }
    const uint32_t ver     = rd32(data + 8);
    const uint32_t n_pairs = rd32(data + 12);
    if (ver != ORSO_VERSION || n_pairs > ORE_SYNC_OFFSET_MAX_PAIRS) {
        orso_set_err(error, "ore_sync_offset: unsupported version or pair count");
        return ORE_ERR_INVALID;
    }
    const size_t expected = ORSO_HEADER_BYTES + (size_t) n_pairs * ORSO_PAIR_BYTES + ORSO_TRAILER_BYTES;
    if (size != expected) {
        orso_set_err(error, "ore_sync_offset: truncated or trailing bytes");
        return ORE_ERR_INVALID;
    }
    const uint32_t got_crc = rd32(data + expected - 4u);
    const uint32_t exp_crc = orso_crc32(data, expected - 4u);
    if (got_crc != exp_crc) {
        orso_set_err(error, "ore_sync_offset: checksum mismatch");
        return ORE_ERR_INVALID;
    }

    ore_sync_offset_store parsed;
    ore_sync_offset_store_init(&parsed);
    parsed.n_pairs = n_pairs;
    size_t off     = ORSO_HEADER_BYTES;
    for (uint32_t i = 0; i < n_pairs; ++i) {
        ore_sync_offset_pair * p = &parsed.pairs[i];
        p->device_hash      = rd64(data + off);  off += 8;
        p->applied_shift_ms = rdf32(data + off); off += 4;
        p->median_shift_ms  = rdf32(data + off); off += 4;
        p->spread_ms        = rdf32(data + off); off += 4;
        p->count            = rd32(data + off);  off += 4;
        p->window_len       = data[off++];
        p->window_pos       = data[off++];
        p->is_active        = data[off++];
        p->reserved         = data[off++];
        if (p->device_hash == 0ULL || p->window_len > ORE_SYNC_OFFSET_WINDOW ||
            p->window_pos >= ORE_SYNC_OFFSET_WINDOW || p->is_active > 1u ||
            !isfinite(p->applied_shift_ms) || !isfinite(p->median_shift_ms) || !isfinite(p->spread_ms) ||
            p->applied_shift_ms < -480.0f || p->applied_shift_ms > 480.0f ||
            p->median_shift_ms < -480.0f || p->median_shift_ms > 480.0f ||
            p->spread_ms < 0.0f || p->spread_ms > 1000.0f) {
            orso_set_err(error, "ore_sync_offset: corrupted pair values");
            return ORE_ERR_INVALID;
        }
        for (int j = 0; j < ORE_SYNC_OFFSET_WINDOW; ++j) {
            const float v = rdf32(data + off);
            off += 4;
            if (!isfinite(v) || v < -480.0f || v > 480.0f) {
                orso_set_err(error, "ore_sync_offset: corrupted recent sample");
                return ORE_ERR_INVALID;
            }
            p->recent_ms[j] = v;
        }
    }
    *out = parsed;
    return ORE_OK;
}

ore_status ore_sync_offset_store_load(
    ore_sync_offset_store * store,
    const char *            path,
    const char **           error) {
    if (!store || !path || !*path) {
        orso_set_err(error, "ore_sync_offset: invalid load arguments");
        return ORE_ERR_INVALID;
    }
#if defined(_WIN32)
    HANDLE hf = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (hf == INVALID_HANDLE_VALUE) {
        orso_set_err(error, "ore_sync_offset: cannot open file");
        return ORE_ERR_INVALID;
    }
    LARGE_INTEGER sz;
    if (!GetFileSizeEx(hf, &sz) || sz.QuadPart <= 0 || (uint64_t) sz.QuadPart > ORSO_MAX_FILE_BYTES) {
        CloseHandle(hf);
        orso_set_err(error, "ore_sync_offset: invalid file size");
        return ORE_ERR_INVALID;
    }
    uint8_t buf[ORSO_MAX_FILE_BYTES];
    DWORD   nread = 0;
    BOOL    ok    = ReadFile(hf, buf, (DWORD) sz.QuadPart, &nread, NULL);
    CloseHandle(hf);
    if (!ok || nread != (DWORD) sz.QuadPart) {
        orso_set_err(error, "ore_sync_offset: read failed");
        return ORE_ERR_INVALID;
    }
    return parse_orso_bytes(buf, (size_t) nread, store, error);
#else
    const int fd = open(path, O_RDONLY);
    if (fd < 0) {
        orso_set_err(error, "ore_sync_offset: cannot open file");
        return ORE_ERR_INVALID;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 ||
        (uint64_t) st.st_size > ORSO_MAX_FILE_BYTES) {
        close(fd);
        orso_set_err(error, "ore_sync_offset: invalid file size");
        return ORE_ERR_INVALID;
    }
    const size_t size = (size_t) st.st_size;
    void *       map  = mmap(NULL, size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (map == MAP_FAILED) {
        orso_set_err(error, "ore_sync_offset: mmap failed");
        return ORE_ERR_INVALID;
    }
    const ore_status rc = parse_orso_bytes((const uint8_t *) map, size, store, error);
    munmap(map, size);
    return rc;
#endif
}
