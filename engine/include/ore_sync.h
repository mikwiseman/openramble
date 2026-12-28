// ore_sync.h - Streaming 40 ms audio-visual sync engine.
//
// Answers "Does this mouth make this sound, right now?" strictly causally at
// 25 fps (40 ms / 640 samples at 16 kHz) with zero heap allocation during
// streaming, one contiguous state arena, and under 200 KB of float32 weights.
//
// Outputs every 40 ms:
// - Self-found camera delay (lag-aligned window-voted cross-correlation with
//   parabolic sub-frame peak and PSR confidence lock).
// - Owner-mouth match (decoupled contrastive SyncTCN + Causal-Matched CCA +
//   speaker-invariant mouth-zone ArticNet) without requiring a voice sample.
// - Fast speech Begin/End probability (with sound-alone baseline) and
//   gain-invariant Whisper / Silent-Mouthing detection (anti-smile/anti-chew).
//
// Input geometry expected by trained weights:
// - 16 kHz mono PCM, 640 samples per 40 ms step (float in [-1, 1] or int16).
// - 18 x 14 uint8 greyscale mouth crop (`[24..80) x [12..84)` of a 96 x 96
//   upright mouth crop, or `[20..76) x [8..80)` of an 88 x 88 crop, downsampled
//   by 4 x 4 area averaging).
// - Normalized mouth points `(opening, width)` from a mouth landmark finder
//   (`ore_mouth_*` or Vision / MediaPipe): inner lip height / face height and
//   outer mouth width / face width.
//
// A model is immutable and may be shared across threads. A session (`ore_sync`)
// is used by one thread at a time.
#ifndef ORE_H
#include "ore.h"
#endif

#ifndef ORE_SYNC_H
#define ORE_SYNC_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ore_sync_model ore_sync_model;
typedef struct ore_sync       ore_sync;

enum {
    ORE_SYNC_SAMPLE_RATE  = 16000,
    ORE_SYNC_HOP_SAMPLES  = 640,     // 40 ms at 16 kHz (25 fps)
    ORE_SYNC_MOUTH_W      = 18,
    ORE_SYNC_MOUTH_H      = 14,
    ORE_SYNC_MOUTH_PIXELS = 252,     // 14 x 18
    ORE_SYNC_CROP96_SIZE  = 96,      // LipCropSequence frame size
    ORE_SYNC_CROP88_SIZE  = 88,      // ore_lips inner crop size
    ORE_SYNC_MAX_LAG      = 12,      // +-480 ms search range at 25 fps
    ORE_SYNC_WEIGHT_BYTES = 192640,  // 80-byte BTS1 header + 48,140 float32 weights
};

typedef enum {
    ORE_SYNC_STATE_SILENT            = 0,
    ORE_SYNC_STATE_STARTING          = 1,
    ORE_SYNC_STATE_SPEAKING          = 2,
    ORE_SYNC_STATE_ENDING            = 3,
    ORE_SYNC_STATE_WHISPER_OR_SILENT = 4,
    ORE_SYNC_STATE_OTHER_SPEAKER     = 5,
} ore_sync_state;

// Normalized mouth geometry points, compatible with `ore_mouth_*` landmarks
// or Apple Vision / MediaPipe mouth keypoints.
typedef struct {
    float opening;  // inner lip vertical span / face height
    float width;    // outer mouth corner distance / face width
} ore_sync_mouth_points;

// Per-40ms streaming output.
typedef struct {
    float delay_ms;           // self-found camera lag behind sound (ms, + = camera late)
    float delay_conf;         // peak-to-sidelobe ratio (PSR); >= 2.5 means reliable lock
    int   delay_locked;       // 1 if delay_conf >= 2.5 and interior peak
    float sync_score;         // 1.0 s AV sync correlation at active lag
    float owner_logit;        // log-odds that this mouth owns the active speech
    float owner_prob;         // sigmoid(owner_logit)
    int   keep_owner;         // 1 if word should be kept (always 1 when seen == 0)
    float vad_prob;           // fast audio+mouth Begin/End speech probability
    float aud_vad_prob;       // sound-alone VAD baseline probability
    float mouth_rhythm_prob;  // visual speech articulation probability (anti-smile/chew/nod)
    float voiced_audio_prob;  // gain-invariant voiced audio probability
    float whisp_prob;         // whisper or silent mouthing probability
    int   is_whisper_silent;  // 1 when "whisper or silent" triggered
    int   speech_state;       // ore_sync_state
} ore_sync_frame;

// Opens weights from a local BTS1 binary file (192,640 bytes). Returns NULL on
// failure; `error` (may be NULL) receives a short static description.
ore_sync_model * ore_sync_model_open(const char * path, const char ** error);

// Opens weights already in memory. Bytes are validated and copied, so caller
// memory need not outlive this call.
ore_sync_model * ore_sync_model_open_memory(const void * bytes, size_t size, const char ** error);

void ore_sync_model_close(ore_sync_model * model);

// Copies the four calibrated thresholds: [thr_word, thr_vad, thr_aud, thr_whisp].
void ore_sync_model_thresholds(const ore_sync_model * model, float out_thrs[4]);

// Byte size of the single contiguous state arena allocated by `ore_sync_open`.
size_t ore_sync_arena_bytes(void);

// Opens a streaming session backed by one contiguous arena allocation. Performs
// zero heap allocations during streaming steps. Returns NULL on failure.
ore_sync * ore_sync_open(const ore_sync_model * model);

// Same as `ore_sync_open`, choosing a specific kernel table ("generic",
// "neon", "avx2") or NULL to pick the fastest supported on this processor.
ore_sync * ore_sync_open_kernels(const ore_sync_model * model, const char * kernel_name);

void ore_sync_close(ore_sync * sync);

// Resets streaming state to frame 0 without allocating or freeing memory.
// Preserves any locked lag setting.
void ore_sync_reset(ore_sync * sync);

// Locks or unlocks the active lag (in 40 ms frames, clamped to [-12, +12])
// used for multi-horizon sync readout.
void ore_sync_set_locked_lag(ore_sync * sync, int lag_frames, int enable);

// Name of the active kernel path ("neon", "avx2", or "generic").
const char * ore_sync_kernels(const ore_sync * sync);

// Converts 2D mouth landmarks (from `ore_mouth_*` or Vision / MediaPipe) into
// normalized `(opening, width)` points.
ore_sync_mouth_points ore_sync_mouth_points_from_landmarks(
    float left_x, float left_y,
    float right_x, float right_y,
    float inner_top_x, float inner_top_y,
    float inner_bot_x, float inner_bot_y,
    float face_width, float face_height);

// Area-downsamples a 96 x 96 lip crop (`[24..80) x [12..84)`) into 18 x 14.
void ore_sync_crop96_to_18x14(const uint8_t * crop96, uint8_t out_18x14[ORE_SYNC_MOUTH_PIXELS]);

// Area-downsamples an 88 x 88 inner lip crop (`[20..76) x [8..80)`) into 18 x 14.
void ore_sync_crop88_to_18x14(const uint8_t * crop88, uint8_t out_18x14[ORE_SYNC_MOUTH_PIXELS]);

// Primary streaming step: 640 int16 PCM samples (40 ms @ 16 kHz) + 18 x 14
// mouth crop + normalized `(opening, width)`. Zero heap allocations.
ore_status ore_sync_step_raw_i16(
    ore_sync *      sync,
    const int16_t * pcm640,
    int             seen,
    float           opening,
    float           width,
    const uint8_t * mouth_18x14,
    ore_sync_frame * out);

// Same as `ore_sync_step_raw_i16`, taking float PCM in [-1, 1].
ore_status ore_sync_step_raw_f32(
    ore_sync *      sync,
    const float *   pcm640,
    int             seen,
    float           opening,
    float           width,
    const uint8_t * mouth_18x14,
    ore_sync_frame * out);

// Streaming step directly from a 96 x 96 `LipCropSequence` mouth crop and
// optional `ore_mouth` / Vision points (`points == NULL` falls back to an
// intensity-cavity proxy from the 18 x 14 crop). Zero heap allocations.
ore_status ore_sync_step_crop96(
    ore_sync *                    sync,
    const float *                 pcm640,
    int                           seen,
    const uint8_t *               crop96,
    const ore_sync_mouth_points * points,
    ore_sync_frame *              out);

// Streaming step directly from an 88 x 88 inner mouth crop and optional points.
ore_status ore_sync_step_crop88(
    ore_sync *                    sync,
    const float *                 pcm640,
    int                           seen,
    const uint8_t *               crop88,
    const ore_sync_mouth_points * points,
    ore_sync_frame *              out);

// Feature-mode streaming step taking pre-normalized 254-dim lip vector and
// 20-band log-mel vector. Zero heap allocations.
ore_status ore_sync_step_feat(
    ore_sync *      sync,
    const float *   lip254,
    const float *   mel20,
    int             seen,
    ore_sync_frame * out);

#ifdef __cplusplus
}
#endif

#endif  // ORE_SYNC_H
