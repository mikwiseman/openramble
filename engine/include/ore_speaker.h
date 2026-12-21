// ore_speaker.h - On-device variable-length WeSpeaker ResNet34-LM speaker engine.
//
// Reads the exact pinned 7,243,904-byte CoreML weight.bin (verified by SHA-256
// before any weight is parsed or used) and computes 256-dim L2-normalized
// speaker embeddings and dense 80 ms sliding-window owner similarity curves
// with zero external dependencies, zero network access, and bit-deterministic
// multi-threaded execution via OpenRamble's own SIMD kernels (`ore_kernels`)
// and thread pool (`ore_threads`).
//
// An `ore_speaker` instance is used by one thread at a time (just like
// `ore_session`). Multiple instances may run concurrently.
#ifndef ORE_SPEAKER_H
#define ORE_SPEAKER_H

#ifndef ORE_H
#include "ore.h"
#endif

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define ORE_SPEAKER_DIM             256
#define ORE_SPEAKER_WEIGHT_BYTES    7243904
#define ORE_SPEAKER_SAMPLE_RATE     16000
#define ORE_SPEAKER_MIN_SAMPLES     3200     /* 0.20 s at 16 kHz */
#define ORE_SPEAKER_MAX_SAMPLES     1920000  /* 120.0 s at 16 kHz */
#define ORE_SPEAKER_STEP_SAMPLES    1280     /* 80 ms per ResNet output step */
#define ORE_SPEAKER_DEFAULT_CMVN    200      /* 2.0 s sliding-window CMVN (10 ms frames) */
#define ORE_SPEAKER_DEFAULT_WIN     16       /* 1.28 s dense curve window (16 * 80 ms) */
#define ORE_SPEAKER_FDDT_DIM        4        /* [sim_short, sim_long, rel_energy, voiced] */
#define ORE_SPEAKER_FDDT_WIN_SHORT  8        /* 0.64 s short FDDT window (8 * 80 ms) */
#define ORE_SPEAKER_FDDT_WIN_LONG   20       /* 1.60 s long FDDT window (20 * 80 ms) */
#define ORE_SPEAKER_MAX_PROTOS      8        /* maximum owner prototypes per multi-proto call */

typedef struct ore_speaker ore_speaker;

// Lowercase hex SHA-256 of the pinned WeSpeaker ResNet34-LM weight.bin.
const char * ore_speaker_expected_sha256(void);

// Verifies byte length, exact SHA-256 digest, and binary block layout of an
// in-memory `weight.bin` buffer. Returns 1 when valid, 0 otherwise.
int ore_speaker_validate_bytes(const uint8_t * bytes, size_t n_bytes);

// Opens `weight.bin` from disk (read-only mmap), verifies its SHA-256 and
// structure, unpacks layer weights, and initializes an internal thread pool
// (`threads == 0` picks a default capped at 4). Returns NULL on failure and
// writes a static description to `*error` when non-NULL.
ore_speaker * ore_speaker_open(const char * path, int threads, const char ** error);

// Same as `ore_speaker_open`, reading from caller-provided bytes. The bytes
// are only read during this call and need not outlive it.
ore_speaker * ore_speaker_open_bytes(const uint8_t * bytes, size_t n_bytes, int threads, const char ** error);

void          ore_speaker_close(ore_speaker * spk);
const char *  ore_speaker_kernels(const ore_speaker * spk);
int           ore_speaker_threads(const ore_speaker * spk);

// Extracts one 256-dim L2-normalized speaker embedding from variable-length
// 16 kHz mono PCM (`samples` in `[-1, 1]`, `n_samples` in
// `[ORE_SPEAKER_MIN_SAMPLES, ORE_SPEAKER_MAX_SAMPLES]`).
//
// `cmvn_frames == 0` uses `ORE_SPEAKER_DEFAULT_CMVN = 200` (2.0 s sliding-window
// CMVN, matching `ore_speaker_scan` and `ore_speaker_build_fddt` so leading or
// trailing silence does not skew the log-mel mean). Pass `< 0` for utterance-level
// global CMVN across the whole clip, or `> 0` for a custom window in 10 ms frames.
ore_status ore_speaker_embed(
    ore_speaker * spk,
    const float * samples,
    int           n_samples,
    int           cmvn_frames,
    float *       out_embedding);

// Runs ONE variable-length ResNet34-LM pass over `samples` using sliding-window
// CMVN (`cmvn_frames == 0` uses `ORE_SPEAKER_DEFAULT_CMVN = 200`, i.e. 2.0 s;
// pass `< 0` to force utterance-level CMVN) and scores against `owner_embedding`
// (256 floats, L2-normalized internally).
//
// Outputs:
// - `*out_whole_sim` (when non-NULL): whole-clip cosine similarity in [-1, 1].
// - `out_curve[0..*out_n_steps)` (when non-NULL): per-80ms-step cosine
//   similarity pooled with centered window width `win_steps` (`<= 0` uses
//   `ORE_SPEAKER_DEFAULT_WIN = 16`, i.e. 1.28 s), up to `max_steps` entries.
// - `*out_n_steps` (when non-NULL): total ResNet temporal steps `t_out`.
ore_status ore_speaker_scan(
    ore_speaker * spk,
    const float * samples,
    int           n_samples,
    const float * owner_embedding,
    int           cmvn_frames,
    int           win_steps,
    float *       out_whole_sim,
    float *       out_curve,
    int           max_steps,
    int *         out_n_steps);

// Multi-prototype dense scan: runs ONE variable-length ResNet34-LM pass over
// `samples` and scores the whole clip and each 80 ms sliding window as
// `max_{k in 0..n_protos-1} cos(e, protos[k])`.
//
// - `protos`: row-major `[n_protos][ORE_SPEAKER_DIM]` (each row is L2-normalized
//   internally; non-finite or near-zero rows return ORE_ERR_INVALID).
// - `n_protos`: must be in `[1, ORE_SPEAKER_MAX_PROTOS]`.
// - Passing `n_protos == 1` is bit-identical to `ore_speaker_scan`.
ore_status ore_speaker_scan_multi(
    ore_speaker * spk,
    const float * samples,
    int           n_samples,
    const float * protos,
    int           n_protos,
    int           cmvn_frames,
    int           win_steps,
    float *       out_whole_sim,
    float *       out_curve,
    int           max_steps,
    int *         out_n_steps);

// Computes 80 ms frame-aligned Target-Speaker FDDT features `[T][4]` on the
// exact `ORE_SPEAKER_STEP_SAMPLES = 1280` (80 ms at 16 kHz) grid in ONE
// variable-length ResNet34-LM pass (2.0 s sliding-window CMVN):
//   [0] sim_short(t)  : 8-step (0.64 s) cosine similarity vs owner in [-1, 1]
//                       (0 when unvoiced or `owner_embedding == NULL`)
//   [1] sim_long(t)   : 20-step (1.60 s) cosine similarity vs owner in [-1, 1]
//                       (0 when unvoiced or `owner_embedding == NULL`)
//   [2] rel_energy(t) : (log10(rms_80ms(t) + 1e-6) - median_clip_log_rms)
//                       clamped to [-2.0, 2.0] (0 when `owner_embedding == NULL`)
//   [3] voiced(t)     : 1.0 when frame passes the voiced gate, else 0.0
//                       (0 when `owner_embedding == NULL`)
//
// Passing `owner_embedding == NULL` writes all zeros (Lock OFF). Clips shorter
// than `ORE_SPEAKER_MIN_SAMPLES` or digital silence return ORE_OK with zeros.
// A clip longer than `ORE_SPEAKER_MAX_SAMPLES` is read in several passes whose
// rows join up, with the loudness measured against each pass's own.
// Writes up to `max_steps` rows (4 floats per step) into `out_fddt` (when
// non-NULL) and stores the total step count `T` in `*out_n_steps` (when non-NULL).
ore_status ore_speaker_build_fddt(
    ore_speaker * spk,
    const float * samples,
    int           n_samples,
    const float * owner_embedding,
    float *       out_fddt,
    int           max_steps,
    int *         out_n_steps);

// Multi-prototype 80 ms FDDT builder: runs ONE variable-length ResNet34-LM pass
// and computes `sim_short(t)` and `sim_long(t)` as
// `max_{k in 0..n_protos-1} cos(e_win(t), protos[k])` while preserving exact
// `rel_energy(t)` and `voiced(t)`.
//
// - Passing `protos == NULL` with `n_protos == 0` writes all zeros (Lock OFF).
// - Otherwise `protos` must be non-NULL and `n_protos` in `[1, ORE_SPEAKER_MAX_PROTOS]`,
//   holding row-major `[n_protos][ORE_SPEAKER_DIM]` floats (each normalized internally).
// - Passing `n_protos == 1` is bit-identical to `ore_speaker_build_fddt`.
ore_status ore_speaker_build_fddt_multi(
    ore_speaker * spk,
    const float * samples,
    int           n_samples,
    const float * protos,
    int           n_protos,
    float *       out_fddt,
    int           max_steps,
    int *         out_n_steps);

#ifdef __cplusplus
}
#endif

#endif  // ORE_SPEAKER_H
