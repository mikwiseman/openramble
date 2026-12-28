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
#define ORE_SPEAKER_WHISPERED_HANDICAP 0.15f /* subtracted from whispered mark's short & long similarity */

/* voiced(t) of a step in a part of the take that is the owner's as a whole, see
 * `ore_speaker_build_fddt_multi`. The recognizer's weights see 1 there. */
#define ORE_SPEAKER_OWNER_PART      2.0f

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
// Releases reusable activation planes, read-ahead buffers, and GPU I/O scratch
// without closing the model weights.
void          ore_speaker_trim(ore_speaker * spk);
const char *  ore_speaker_kernels(const ore_speaker * spk);
int           ore_speaker_threads(const ore_speaker * spk);
// Enables or disables the Apple Silicon Metal backend (enabled by default on
// macOS Apple Silicon). Passing 0 forces the bit-exact CPU path.
void          ore_speaker_set_gpu_enabled(ore_speaker * spk, int enabled);
// Returns 1 if the most recent inference ran on Metal, 0 otherwise.
int           ore_speaker_uses_gpu(const ore_speaker * spk);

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

// Multi-prototype dense scan with per-mark handicaps and loud-half mark
// selection. Runs ONE variable-length ResNet34-LM pass and scores the whole
// clip and each 80 ms sliding window as
// `max_{k in 0..n_protos-1} clamp(cos(e, protos[k]) - handicaps[k], -1, 1)`.
//
// - `protos`: row-major `[n_protos][ORE_SPEAKER_DIM]` (normalized internally).
// - `handicaps`: optional `[n_protos]` non-negative finite floats subtracted
//   from mark `k`'s cosine similarity (NULL treats every handicap as 0.0f).
// - `*out_best_proto` (when non-NULL): index `k in [0, n_protos)` of the mark
//   with the highest handicapped similarity over the loud half of voiced steps.
// - Passing `n_protos == 1` with `handicaps == NULL` or `handicaps[0] == 0.0f`
//   is bit-identical to `ore_speaker_scan`.
ore_status ore_speaker_scan_marks(
    ore_speaker * spk,
    const float * samples,
    int           n_samples,
    const float * protos,
    const float * handicaps,
    int           n_protos,
    int           cmvn_frames,
    int           win_steps,
    float *       out_whole_sim,
    float *       out_curve,
    int           max_steps,
    int *         out_n_steps,
    int *         out_best_proto);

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
//                       (ORE_SPEAKER_OWNER_PART in the owner's parts, see below)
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

// As above, polling on the calling thread between layers. A nonzero reply
// discards the result (ORE_ERR_ABORTED, zero rows). Neither pointer is kept.
ore_status ore_speaker_build_fddt_watching(
    ore_speaker * spk, const float * samples, int n_samples, const float * owner_embedding,
    float * out_fddt, int max_steps, int * out_n_steps, int (*stop)(void *), void * user);

// Multi-prototype 80 ms FDDT builder: runs ONE variable-length ResNet34-LM pass.
// Per voiced 80 ms step `t`, the mark `k in 0..n_protos-1` with the largest
// `sim_short_k(t) + sim_long_k(t)` supplies both `sim_short(t)` and `sim_long(t)`
// while preserving exact `rel_energy(t)` and `voiced(t)`.
//
// A voice changes its mark with the language: the same person lies at 0.8 in the
// language of the sample and at 0.4 to 0.6 in another one, and there a second of
// speech at a time falls under what the recognizer takes for the owner. So the
// take is cut at its pauses and where the voice changes, neighbours of one voice
// join, and every part is judged as a whole:
// - The part that is most like the owner is his from 0.50. Another one of the take
//   is his when its likeness to him and to that first one make 0.80.
// - The voiced steps of his parts say ORE_SPEAKER_OWNER_PART. There the recognizer
//   reads a stretch of voice without words a second time.
// - The similarities stay each step's own. With a stranger over the owner a part
//   holds both voices, and moving it as a whole costs the owner's words.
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

// Multi-prototype 80 ms FDDT builder with per-mark handicaps, whole-take mark
// selection over the loud half of the take, and optional abort callback.
//
// - `protos`: row-major `[n_protos][ORE_SPEAKER_DIM]` (normalized internally).
//   Passing `protos == NULL` with `n_protos == 0` writes all zeros (Lock OFF)
//   and sets `*out_best_proto = 0`.
// - `handicaps`: optional `[n_protos]` non-negative finite floats subtracted
//   from BOTH `sim_short` and `sim_long` (and loud-half whole-take similarity)
//   of mark `k`, clamped to `[-1, 1]`. Passing NULL treats every handicap as
//   0.0f. Negative or non-finite values return ORE_ERR_INVALID.
// - Per voiced 80 ms step `t`, the mark `k` with the larger sum
//   `sim_short_k(t) + sim_long_k(t)` (after handicap; lower index breaks ties)
//   gives BOTH `sim_short(t)` and `sim_long(t)`.
// - `*out_best_proto` (when non-NULL): index `k in [0, n_protos)` of the mark
//   nearest (after handicap) over the loud half of the take's voiced 80 ms
//   steps (0 when Lock OFF, unvoiced, or `n_protos == 1`).
// - `stop`/`user`: optional abort callback polled between layers (may be NULL).
// - Passing `n_protos == 1` with `handicaps == NULL` or `handicaps[0] == 0.0f`
//   is bit-identical to `ore_speaker_build_fddt`.
ore_status ore_speaker_build_fddt_marks(
    ore_speaker * spk,
    const float * samples,
    int           n_samples,
    const float * protos,
    const float * handicaps,
    int           n_protos,
    float *       out_fddt,
    int           max_steps,
    int *         out_n_steps,
    int *         out_best_proto,
    int (*stop)(void *),
    void *        user);

// Identical to `ore_speaker_build_fddt_marks`, additionally writing row-major
// `[T][n_protos]` raw (unhandicapped) long-window similarities into
// `out_raw_long` when non-NULL (`0.0f` on unvoiced steps or Lock OFF) in the
// same single ResNet pass. Used by the whisper-mode policy to compare
// loud-half whispered vs spoken long-window likeness without running the
// speaker network a second time.
ore_status ore_speaker_build_fddt_marks_detail(
    ore_speaker * spk,
    const float * samples,
    int           n_samples,
    const float * protos,
    const float * handicaps,
    int           n_protos,
    float *       out_fddt,
    float *       out_raw_long,
    int           max_steps,
    int *         out_n_steps,
    int *         out_best_proto,
    int (*stop)(void *),
    void *        user);

// Computes PLAIN 80 ms FDDT rows [T][4] ([sim_short, sim_long, rel_energy,
// voiced in {0, 1}]) in ONE ResNet34-LM pass without speaker-part segmentation
// (`find_parts`/`count_voices`). Matches `ore_speaker_build_fddt_marks` with
// `voiced` clamped to min(voiced, 1), avoiding the extra projection round-trips
// and plane_b readback when only plain Lock features are needed.
ore_status ore_speaker_build_fddt_plain(
    ore_speaker * spk,
    const float * samples,
    int           n_samples,
    const float * protos,
    const float * handicaps,
    int           n_protos,
    float *       out_fddt,
    int           max_steps,
    int *         out_n_steps,
    int *         out_best_proto,
    int (*stop)(void *),
    void *        user);

// Runs ONE ResNet34-LM pass and writes each voiced 80 ms step's 256-dim
// L2-normalized long-window voice mark to `out_marks` (`[T][256]`, all zeros on
// unvoiced steps or silence). When `out_fddt` is non-NULL, also writes `[T][4]`
// FDDT rows for `protos`/`handicaps` (when `n_protos == 0 && protos == NULL`,
// `sim_short` and `sim_long` are 0 while `rel_energy` and `voiced` in {0, 1}
// are filled normally).
ore_status ore_speaker_step_marks(
    ore_speaker * spk,
    const float * samples,
    int           n,
    float *       out_marks,
    float *       out_fddt,
    const float * protos,
    const float * handicaps,
    int           n_protos,
    int           max_steps,
    int *         out_n_steps,
    int (*stop)(void *),
    void *        user);

// Works ahead on a clip that is still growing, for example while a key is held.
// `samples` is the clip so far; the next call brings it with more at its end,
// or another clip, which begins anew. The rows, the voices and the embedding
// asked for afterwards, of this clip or of a part from its beginning, are the
// same bit for bit as without this call and leave about the last three seconds
// to do. The clip is remembered until ore_speaker_forget. `stop` as above.
ore_status ore_speaker_work_ahead(ore_speaker * spk, const float * samples, int n_samples,
                                  int (*stop)(void *), void * user);

// Forgets the clip and what was found in it.
void ore_speaker_forget(ore_speaker * spk);

// Who speaks in a clip, in voiced steps of its parts (see above).
typedef struct {
    int voiced;
    int one;    // in the owner's parts, or in those that sound like the longest one
    int mixed;  // of these, in parts whose seconds disagree: they may hold two voices
    float mark[ORE_SPEAKER_DIM];  // the longest part's voice, zero where the owner is known
    // The voice of the whole clip, bit for bit what ore_speaker_embed gives with
    // cmvn_frames == 0. Zero for a clip longer than ORE_SPEAKER_MAX_SAMPLES.
    float whole[ORE_SPEAKER_DIM];
} ore_speaker_voices;

// What the last call that built rows found. All zero before the first one, with
// Lock OFF, and after a clip too short to tell a voice by.
void ore_speaker_last_voices(const ore_speaker * spk, ore_speaker_voices * out);

// The same without anybody's sample, in a pass of its own.
ore_status ore_speaker_count_voices(ore_speaker * spk, const float * samples, int n_samples,
                                    ore_speaker_voices * out);

#ifdef __cplusplus
}
#endif

#endif  // ORE_SPEAKER_H
