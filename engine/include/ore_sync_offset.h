// ore_sync_offset.h - Zero-allocation audio-visual offset estimator and
// running per-(camera, microphone) calibration store built on top of ore_sync.
//
// Sign convention (matches ore_sync_frame.delay_ms):
//   shift_ms > 0 : camera lags behind microphone (pictures arrive/are stamped
//                  later than sound). To align camera time onto the microphone
//                  clock: t_mic = t_cam - shift_ms / 1000.0
//                  (i.e. EyesTakeTimeline.cameraClockOffset = -shift_ms / 1000.0).
//   shift_ms < 0 : microphone lags behind camera (e.g. voice-processing or
//                  wireless audio latency). t_mic = t_cam - shift_ms / 1000.0.
//
// Zero heap allocation while running:
// - Single-take estimation reuses a caller-owned `ore_sync` session arena.
// - The running per-(camera, mic) tracker (`ore_sync_offset_store`) is a small
//   fixed-size value struct (~1.2 KB) with no dynamic memory.
// - On-disk storage (`ORSO01`) keeps only: 64-bit device pair hash, shift,
//   spread, count, small recent float ring, and CRC32 checksum. Never stores
//   pictures, audio, words, dates, or raw device names.
#ifndef ORE_H
#include "ore.h"
#endif

#ifndef ORE_SYNC_OFFSET_H
#define ORE_SYNC_OFFSET_H

#include "ore_sync.h"

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    ORE_SYNC_OFFSET_NLAGS     = 2 * ORE_SYNC_MAX_LAG + 1,  // 25 lags: -480..+480 ms (40 ms step)
    ORE_SYNC_OFFSET_WINDOW    = 11,                        // recent confident takes per pair
    ORE_SYNC_OFFSET_MAX_PAIRS = 16,                        // distinct (camera, mic) pairs tracked
};

// Single-take offset estimate from sliding mouth against sound across -480..+480 ms.
typedef struct {
    float  shift_ms;                           // parabolic sub-frame peak in [-480, +480] ms (+ = camera late)
    float  certainty;                          // peak-to-sidelobe ratio (PSR) over off-peak lags
    float  peak_corr;                          // combined SyncTCN+CCA correlation at best lag
    float  zero_corr;                          // combined SyncTCN+CCA correlation at 0 ms lag
    float  peak_margin;                        // peak_corr minus highest off-peak sidelobe (|dL| >= 3)
    int    is_sure;                            // 1 only when interior, enough active speech, sharp & above noise floor
    int    at_boundary;                        // 1 if argmax hit -480 ms or +480 ms edge
    int    best_lag_frames;                    // integer argmax lag in [-12, +12]
    int    total_frames;                       // total 40 ms frames evaluated
    int    seen_frames;                        // frames with seen face
    int    active_frames;                      // frames with seen face and active speech
    float  curve[ORE_SYNC_OFFSET_NLAGS];       // full -480..+480 ms correlation curve (40 ms step)
} ore_sync_offset_result;

// Summary of audio-visual match score evaluated at a fixed shift (e.g. raw 0 ms vs repaired).
typedef struct {
    float mean_sync_score;     // mean ore_sync_frame.sync_score across seen frames
    float mean_owner_logit;    // mean ore_sync_frame.owner_logit across seen frames
    float p75_owner_logit;     // 75th-percentile owner_logit across seen frames (clamped stack sample)
    int   seen_frames;
} ore_sync_offset_match_score;

// Policy configuration for the running per-(camera, microphone) estimator.
typedef struct {
    uint32_t min_takes;         // minimum confident takes before trusting & applying (default 3)
    float    max_spread_ms;     // maximum MAD spread in ms to count as steady (default 35.0)
    float    max_step_ms;       // maximum offset change applied per take in ms (default 40.0)
    float    min_certainty;     // minimum single-take PSR certainty to accept (default 3.5)
    float    min_peak_corr;     // minimum peak correlation to accept (default 0.14)
    float    min_peak_margin;   // minimum margin above best off-peak sidelobe (default 0.05)
    int      min_seen_frames;   // minimum seen 40 ms frames (default 35 = 1.4 s)
    int      min_active_frames; // minimum active speech+seen 40 ms frames (default 25 = 1.0 s)
} ore_sync_offset_config;

// Running calibration state for one (camera, microphone) pair.
typedef struct {
    uint64_t device_hash;
    float    applied_shift_ms;  // offset currently applied to new takes (never changes mid-take)
    float    median_shift_ms;   // robust median over recent confident takes
    float    spread_ms;         // robust MAD spread over recent confident takes
    uint32_t count;             // total confident takes observed
    uint8_t  window_len;        // entries currently populated in recent_ms (0..11)
    uint8_t  window_pos;        // circular write cursor in recent_ms
    uint8_t  is_active;         // 1 iff sure and steady (count >= min_takes && spread_ms <= max_spread_ms)
    uint8_t  reserved;
    float    recent_ms[ORE_SYNC_OFFSET_WINDOW];
} ore_sync_offset_pair;

// Fixed-size multi-pair store (~1.2 KB, zero heap allocation).
typedef struct {
    uint32_t             n_pairs;
    uint32_t             reserved;
    ore_sync_offset_pair pairs[ORE_SYNC_OFFSET_MAX_PAIRS];
} ore_sync_offset_store;

// Returns the calibrated default policy parameters.
ore_sync_offset_config ore_sync_offset_default_config(void);

// Reads the single-take offset estimate from an `ore_sync` session after its
// frames have been stepped. Performs zero heap allocations.
ore_status ore_sync_offset_read(
    const ore_sync *               sync,
    const ore_sync_offset_config * cfg,  // NULL -> ore_sync_offset_default_config()
    ore_sync_offset_result *       out);

// Resets `sync`, streams a 25 fps take of 96 x 96 crops and 16 kHz mono PCM,
// and fills `out`. `points` may be NULL (uses cavity proxy). Zero heap alloc.
ore_status ore_sync_offset_estimate_crop96(
    ore_sync *                     sync,
    const float *                  pcm16k,
    int                            n_samples,
    const uint8_t *                crops96,
    const uint8_t *                seen,
    const ore_sync_mouth_points *  points,
    int                            n_frames,
    const ore_sync_offset_config * cfg,
    ore_sync_offset_result *       out);

// Same as `ore_sync_offset_estimate_crop96` for 88 x 88 inner mouth crops.
ore_status ore_sync_offset_estimate_crop88(
    ore_sync *                     sync,
    const float *                  pcm16k,
    int                            n_samples,
    const uint8_t *                crops88,
    const uint8_t *                seen,
    const ore_sync_mouth_points *  points,
    int                            n_frames,
    const ore_sync_offset_config * cfg,
    ore_sync_offset_result *       out);

// Same as `ore_sync_offset_estimate_crop96` for 18 x 14 mouth crops.
ore_status ore_sync_offset_estimate_raw_f32(
    ore_sync *                     sync,
    const float *                  pcm16k,
    int                            n_samples,
    const uint8_t *                mouths_18x14,
    const uint8_t *                seen,
    const ore_sync_mouth_points *  points,
    int                            n_frames,
    const ore_sync_offset_config * cfg,
    ore_sync_offset_result *       out);

// Evaluates `ore_sync` match score at zero lag after shifting the visual stream
// by `repair_shift_ms` (positive removes positive camera delay by advancing
// visual indices: `tv = t + round(repair_shift_ms / 40)`). Locks `ore_sync`
// lag to 0 during scoring so raw (0 ms) vs repaired (`result.shift_ms`) scores
// are directly comparable. Restores `sync`'s lag lock to unlocked afterward.
// Zero heap allocation.
ore_status ore_sync_offset_score_crop96(
    ore_sync *                    sync,
    const float *                 pcm16k,
    int                           n_samples,
    const uint8_t *               crops96,
    const uint8_t *               seen,
    const ore_sync_mouth_points * points,
    int                           n_frames,
    float                         repair_shift_ms,
    ore_sync_offset_match_score * out);

ore_status ore_sync_offset_score_crop88(
    ore_sync *                    sync,
    const float *                 pcm16k,
    int                           n_samples,
    const uint8_t *               crops88,
    const uint8_t *               seen,
    const ore_sync_mouth_points * points,
    int                           n_frames,
    float                         repair_shift_ms,
    ore_sync_offset_match_score * out);

// Stable 64-bit FNV-1a hash of a (camera UID, microphone UID) pair.
// Raw device strings are never stored in `ore_sync_offset_store` or on disk.
uint64_t ore_sync_offset_pair_hash(const char * camera_uid, const char * mic_uid);

// Initializes an empty store. Zero heap allocation.
void ore_sync_offset_store_init(ore_sync_offset_store * store);

// Queries the currently trusted offset for `device_hash`.
// Returns 1 if active (sure & steady), setting `*out_shift_ms` to the stepped
// `applied_shift_ms`; returns 0 otherwise, setting `*out_shift_ms = 0.0f`.
// Always snapshot this ONCE before a take begins — never change mid-take.
int ore_sync_offset_store_query(
    const ore_sync_offset_store * store,
    uint64_t                      device_hash,
    float *                       out_shift_ms,
    float *                       out_spread_ms,
    uint32_t *                    out_count);

// Records one post-take offset observation for `device_hash`.
// Returns 1 if the observation was sure and incorporated, 0 if ignored.
// Enforces: only activates when sure & steady; changes `applied_shift_ms` by
// at most `cfg->max_step_ms` per take. Zero heap allocation.
int ore_sync_offset_store_observe(
    ore_sync_offset_store *        store,
    uint64_t                       device_hash,
    const ore_sync_offset_result * obs,
    const ore_sync_offset_config * cfg,
    ore_sync_offset_pair *         out_pair);

// Removes one pair (returns 1 if found) or clears all pairs.
int  ore_sync_offset_store_forget(ore_sync_offset_store * store, uint64_t device_hash);
void ore_sync_offset_store_clear(ore_sync_offset_store * store);

// Atomic binary persistence (`ORSO01` + CRC32). Stores only device hash, shift,
// spread, count, and the small recent float ring — never pictures, sound, or
// words. Zero heap allocation.
ore_status ore_sync_offset_store_save(
    const ore_sync_offset_store * store,
    const char *                  path,
    const char **                 error);

ore_status ore_sync_offset_store_load(
    ore_sync_offset_store * store,
    const char *            path,
    const char **           error);

#ifdef __cplusplus
}
#endif

#endif  // ORE_SYNC_OFFSET_H
