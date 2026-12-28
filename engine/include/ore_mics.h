// ore_mics.h - Multi-microphone streaming & offline spatial beamformer for OpenRamble.
//
// Plain C11, zero external dependencies, zero network or OS side effects.
// Implements frequency-domain complex angular central Gaussian mixture model
// (cACGMM) direction estimation + Souden reference-channel distortionless MVDR
// beamforming (matching the MacBook 3-microphone formulation in count.py) in two
// modes:
//   1. Causal streaming (`ore_mics`): fixed single-block allocation (< 2 MB),
//      zero heap allocations after `ore_mics_open()`, < 1% of one CPU core,
//      smooth click-free weight transitions, starts as plain microphone 0 and
//      adapts within the take. Supports 16 kHz and 48 kHz input with 16 kHz
//      mono output (and optional 48 kHz mono output). Accepts live or lagged
//      (up to ~1.0 s late) Voice Lock marks, falls back to blind loudest-near-
//      voice direction tracking without a voice sample, and can remember a
//      compact per-device owner direction prior across takes.
//   2. Exact offline second pass (`ore_mics_join_offline`): full-take batch
//      cACGMM + Souden MVDR (< 30 ms for 10 s on Apple Silicon with NEON),
//      optionally localized when head motion is detected.
//
// Honest failure contract: on invalid input, dead/clipped channels, or
// degenerate statistics, safely falls back toward the healthiest reference
// microphone (channel 0 when healthy) with zero NaNs and zero clicks.
#ifndef ORE_MICS_H
#define ORE_MICS_H

#ifndef ORE_H
#include "ore.h"
#endif

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define ORE_MICS_MAX_CHANNELS     4
#define ORE_MICS_DEFAULT_CHANNELS 3
#define ORE_MICS_FFT_SIZE         2048
#define ORE_MICS_HOP_SIZE         512
#define ORE_MICS_N_BINS           (ORE_MICS_FFT_SIZE / 2 + 1)
#define ORE_MICS_PRIOR_BANDS      16
#define ORE_MICS_PRIOR_MAGIC      0x4F524D31u /* "ORM1" */
#define ORE_MICS_PRIOR_VERSION    1u
#define ORE_MICS_RTF_PRIOR_MAGIC  0x4F525231u /* "ORR1" */
#define ORE_MICS_RTF_PRIOR_VERSION 1u

// Compact per-device remembered owner direction (~568 bytes, POD).
// Holds no audio and no voiceprint — only relative transfer functions across
// 16 log-spaced bands plus broadband TDOA and gain ratios between microphones.
typedef struct {
    uint32_t magic;
    uint32_t version;
    int32_t  channels;
    int32_t  n_bands;
    float    confidence;
    float    takes;
    float    rtf_re[ORE_MICS_PRIOR_BANDS][ORE_MICS_MAX_CHANNELS];
    float    rtf_im[ORE_MICS_PRIOR_BANDS][ORE_MICS_MAX_CHANNELS];
    float    tdoa_sec[ORE_MICS_MAX_CHANNELS];
    float    gain_ratio[ORE_MICS_MAX_CHANNELS];
} ore_mics_prior;

// Full-band (1,025-bin) quiet-learned owner Relative Transfer Function prior
// with per-bin reliability weight `lambda[f]` (highest < 1.5 kHz, gently
// tapering > 2..3 kHz, automatically damped by inter-take variance).
// Holds no audio and no voiceprint — only relative transfer functions across
// microphones and online inter-take variance statistics (~51 KB, POD).
typedef struct {
    uint32_t magic;
    uint32_t version;
    int32_t  channels;
    int32_t  n_bins;
    float    confidence;
    float    takes;
    float    tdoa_sec[ORE_MICS_MAX_CHANNELS];
    float    gain_ratio[ORE_MICS_MAX_CHANNELS];
    float    rtf_re[ORE_MICS_N_BINS][ORE_MICS_MAX_CHANNELS];
    float    rtf_im[ORE_MICS_N_BINS][ORE_MICS_MAX_CHANNELS];
    float    lambda[ORE_MICS_N_BINS];
    float    sum_w[ORE_MICS_N_BINS];
    float    m2[ORE_MICS_N_BINS];
    float    variance[ORE_MICS_N_BINS];
    uint16_t bin_takes[ORE_MICS_N_BINS];
} ore_mics_rtf_prior;

// Initializes an empty (unlearned) prior for `channels` microphones.
void ore_mics_prior_init(ore_mics_prior * prior, int channels);

// Returns 1 if `prior` has valid magic, version, finite values, and confidence > 0.
int ore_mics_prior_is_valid(const ore_mics_prior * prior, int channels);

// Initializes an empty (unlearned) full-band 1,025-bin RTF prior.
void ore_mics_rtf_prior_init(ore_mics_rtf_prior * prior, int channels);

// Returns 1 if `prior` has valid magic, version, finite values, and confidence > 0.
int ore_mics_rtf_prior_is_valid(const ore_mics_rtf_prior * prior, int channels);

// Enrolls one quiet multi-channel take (16 kHz or 48 kHz planar) into `inout_prior`
// using energy-based in-take pause subtraction, 3-bin cross-spectral smoothing,
// and exact online Welford inter-take variance damping. No marks or clean stems
// required. Returns 1 if `inout_prior` was updated, 0 if insufficient quiet/speech
// contrast or unhealthy channels.
int ore_mics_rtf_prior_enroll(
    ore_mics_rtf_prior *  inout_prior,
    int                   sample_rate,
    int                   channels,
    const float * const * in_planar,
    int                   n_samples);

// Projects a valid full-band 1,025-bin RTF prior down to a compact 16-band prior.
int ore_mics_rtf_prior_to_compact(const ore_mics_rtf_prior * full, ore_mics_prior * out_compact);

// Converts one 80 ms Voice Lock FDDT row `[sim_short, sim_long, rel_energy, voiced]`
// into an owner probability in (0, 1), matching count.py's `lock_marks`.
float ore_mics_mark_from_fddt_row(float sim_short, float sim_long, float rel_energy, float voiced);

// ---- 1. Causal streaming joiner ---------------------------------------------

typedef struct ore_mics ore_mics;

typedef struct {
    int                    sample_rate;   // 16000 or 48000
    int                    channels;      // 2..ORE_MICS_MAX_CHANNELS (default 3)
    int                    want_48k_out;  // 1 to enable 48 kHz mono output when sample_rate == 48000
    const ore_mics_prior * prior;         // optional remembered per-device owner direction (NULL if none)
} ore_mics_config;

typedef struct {
    int   active_channels_mask;                 // bitmask of healthy channels
    int   ref_channel;                          // reference channel (0 when healthy)
    int   used_voice_lock;                      // 1 once Voice Lock marks have supervised stats
    int   frames_processed;                     // 16 kHz STFT frames processed
    int   channel_dead[ORE_MICS_MAX_CHANNELS];  // 1 if channel is currently dead/silent
    int   channel_clipped[ORE_MICS_MAX_CHANNELS]; // 1 if channel is currently clipping
    float owner_frames;                         // accumulated effective owner frame count
    float room_frames;                          // accumulated effective room frame count
} ore_mics_stats;

// Opens a streaming joiner with one single contiguous allocation (< 2 MB).
// After open, `process`, `flush`, `push_mark`, `push_fddt`, `reset`,
// `export_prior`, and `get_stats` perform ZERO heap allocations.
ore_mics * ore_mics_open(const ore_mics_config * cfg);
void       ore_mics_close(ore_mics * m);

// Resets streaming state for a new take without allocating or freeing memory.
// Optionally loads a new `prior` (NULL clears prior).
void ore_mics_reset(ore_mics * m, const ore_mics_prior * prior);

// Exact total memory footprint owned by `m` in bytes (always < 2 MB).
size_t ore_mics_memory_bytes(const ore_mics * m);

// Algorithmic analysis-synthesis delay of the 16 kHz output in samples.
int ore_mics_latency_samples_16k(const ore_mics * m);

// Processes `n_frames` interleaved multi-channel frames (`n_frames * channels` floats).
// Writes emitted 16 kHz mono samples into `out_16k` (capacity `cap_16k`) and sets
// `*out_n_16k`. When configured with `want_48k_out` and `out_48k != NULL`, writes
// emitted 48 kHz mono samples into `out_48k` (capacity `cap_48k`) and sets `*out_n_48k`.
// Also optionally writes decimated channel-0 reference samples into `out_ref_16k`
// if supplied via `ore_mics_process_interleaved_with_ref`. Zero allocations.
ore_status ore_mics_process_interleaved(
    ore_mics *    m,
    const float * in_interleaved,
    int           n_frames,
    float *       out_16k,
    int           cap_16k,
    int *         out_n_16k,
    float *       out_48k,
    int           cap_48k,
    int *         out_n_48k);

// Same as `ore_mics_process_interleaved`, reading planar `in_planar[ch][0..n_frames)`.
ore_status ore_mics_process_planar(
    ore_mics *            m,
    const float * const * in_planar,
    int                   n_frames,
    float *               out_16k,
    int                   cap_16k,
    int *                 out_n_16k,
    float *               out_48k,
    int                   cap_48k,
    int *                 out_n_48k);

// Flushes buffered overlap-add tail at the end of a take. Zero allocations.
ore_status ore_mics_flush(
    ore_mics * m,
    float *    out_16k,
    int        cap_16k,
    int *      out_n_16k,
    float *    out_48k,
    int        cap_48k,
    int *      out_n_48k);

// Supplies an owner-presence probability in [0, 1] covering 16 kHz sample range
// `[start_sample_16k, end_sample_16k)`. Late marks (up to ~1.0 s behind the live
// edge) are matched against the internal STFT frame ring buffer. Zero allocations.
ore_status ore_mics_push_mark(
    ore_mics * m,
    int64_t    start_sample_16k,
    int64_t    end_sample_16k,
    float      owner_prob);

// Supplies `n_steps` Voice Lock FDDT rows (`[n_steps][4]`) starting at 80 ms step
// `first_step` (1280 samples per step at 16 kHz). Zero allocations.
ore_status ore_mics_push_fddt(
    ore_mics *    m,
    int           first_step,
    const float * fddt_4xT,
    int           n_steps);

// Blends the learned owner direction from the current take into `inout_prior`
// (or initializes it if invalid). Returns 1 if updated, 0 if insufficient data.
int ore_mics_export_prior(const ore_mics * m, ore_mics_prior * inout_prior);

// Fills a diagnostic health & adaptation snapshot. Zero allocations.
void ore_mics_get_stats(const ore_mics * m, ore_mics_stats * out);

// Loads a dense 1,025-bin quiet-learned owner RTF prior into `m`, immediately
// initializing frame-0 distortionless weights (cold-start streaming) and fusing
// `lambda(f) * d(f) d(f)^H` into MVDR target covariance. Passing NULL clears it.
// Zero allocations.
void ore_mics_set_rtf_prior(ore_mics * m, const ore_mics_rtf_prior * rtf_prior);

// ---- 2. Exact offline second pass -------------------------------------------

typedef struct {
    int                    sample_rate;       // 16000 or 48000
    int                    channels;          // 2..ORE_MICS_MAX_CHANNELS (default 3)
    int                    cacgmm_rounds;     // 0 -> default (10)
    int                    enable_head_track; // 1 -> localize Phi_ss when head movement detected (default 1)
    const ore_mics_prior * prior;             // optional remembered owner direction (NULL if none)
} ore_mics_offline_config;

// Full-take exact offline pass (cACGMM + Souden MVDR) over planar multi-channel
// input `in_planar[ch][0..n_samples)`.
// - `fddt_4xT` / `n_fddt`: optional 80 ms Voice Lock FDDT rows (`NULL` / `0` for blind mode).
// - `out_16k`: receives `n_out_16k` mono 16 kHz samples (must hold at least
//   `sample_rate == 48000 ? n_samples / 3 : n_samples` floats).
// - `out_48k`: optional, receives `n_samples` mono 48 kHz samples when `sample_rate == 48000`
//   (pass NULL to skip 48 kHz reconstruction).
// - `inout_prior`: optional, blended with this take's learned owner direction.
ore_status ore_mics_join_offline(
    const ore_mics_offline_config * cfg,
    const float * const *           in_planar,
    int                             n_samples,
    const float *                   fddt_4xT,
    int                             n_fddt,
    float *                         out_16k,
    int *                           out_n_16k,
    float *                         out_48k,
    ore_mics_prior *                inout_prior);

// Convenience wrapper accepting interleaved multi-channel audio `[n_samples * channels]`.
ore_status ore_mics_join_offline_interleaved(
    const ore_mics_offline_config * cfg,
    const float *                   in_interleaved,
    int                             n_samples,
    const float *                   fddt_4xT,
    int                             n_fddt,
    float *                         out_16k,
    int *                           out_n_16k,
    float *                         out_48k,
    ore_mics_prior *                inout_prior);

// Offline pass accepting caller-supplied per-STFT-frame scalar owner marks in [0, 1]
// (useful for testing and external VAD/speaker pipelines).
ore_status ore_mics_join_offline_marks(
    const ore_mics_offline_config * cfg,
    const float * const *           in_planar,
    int                             n_samples,
    const float *                   frame_marks,
    int                             n_frame_marks,
    float *                         out_16k,
    int *                           out_n_16k,
    float *                         out_48k,
    ore_mics_prior *                inout_prior);

// Extended offline configuration supporting a full-band 1,025-bin quiet-learned
// owner RTF prior (`rtf_prior`) in addition to the compact 16-band `prior`.
typedef struct {
    int                        sample_rate;       // 16000 or 48000
    int                        channels;          // 2..ORE_MICS_MAX_CHANNELS (0 -> default 3)
    int                        cacgmm_rounds;     // 0 -> default (5)
    int                        enable_head_track; // 1 -> localize Phi_ss when head movement detected
    const ore_mics_prior *     prior;             // optional compact 16-band prior
    const ore_mics_rtf_prior * rtf_prior;         // optional dense 1,025-bin RTF prior (overrides `prior` if valid)
} ore_mics_offline_ex_config;

// Full-take exact offline pass with optional dense 1,025-bin owner RTF prior
// fusion into MVDR target covariance.
ore_status ore_mics_join_offline_ex(
    const ore_mics_offline_ex_config * cfg,
    const float * const *              in_planar,
    int                                n_samples,
    const float *                      fddt_4xT,
    int                                n_fddt,
    const float *                      frame_marks,
    int                                n_frame_marks,
    float *                            out_16k,
    int *                              out_n_16k,
    float *                            out_48k,
    ore_mics_prior *                   inout_prior);

// ---- 3. Causal live-aim streaming joiner ------------------------------------
//
// Combines causal streaming (fixed memory up to 100+ s, zero allocations after
// open, same STFT latency as `ore_mics`) with the exact cACGMM + Souden MVDR
// spatial aim: once per `aim_interval_ms` (default 1000 ms), incremental
// sufficient statistics are accumulated in O(1) cost per update (never
// recounted from the start of the take) to solve a new per-frequency aim,
// which is crossfaded smoothly over 2 STFT blocks onto the next interval
// whenever the new aim is surer than the old one.

typedef struct ore_mics_live ore_mics_live;

typedef struct {
    int                    sample_rate;     // 16000 or 48000
    int                    channels;        // 2..ORE_MICS_MAX_CHANNELS (0 -> default 3)
    int                    want_48k_out;    // 1 to enable 48 kHz mono output when sample_rate == 48000
    int                    aim_interval_ms; // exact re-aim cadence in ms (0 -> default 1000; clamped to 250..4000)
    int                    cacgmm_rounds;   // exact cACGMM EM rounds per update (0 -> default 5)
    const ore_mics_prior * prior;           // optional remembered per-device owner direction (NULL if none)
} ore_mics_live_config;

typedef struct {
    int   active_channels_mask;                   // bitmask of currently healthy channels
    int   ref_channel;                            // active reference channel (0 when healthy)
    int   used_voice_lock;                        // 1 once Voice Lock marks have supervised stats
    int   frames_processed;                       // 16 kHz STFT frames processed
    int   aim_updates;                            // number of accepted aim updates
    int   aim_kept;                               // number of updates where previous aim was kept
    int   using_prior;                            // 1 while prior aim is active before live aim takes over
    int   head_shifts;                            // number of detected owner head-position shifts
    int   channel_dead[ORE_MICS_MAX_CHANNELS];    // 1 if channel is currently dead/silent
    int   channel_clipped[ORE_MICS_MAX_CHANNELS]; // 1 if channel is currently clipping
    float owner_frames;                           // accumulated effective owner frame count
    float room_frames;                            // accumulated effective room frame count
    float aim_certainty;                          // certainty score [0..1] of current active aim
} ore_mics_live_stats;

// Opens a live-aim streaming joiner with one single contiguous allocation.
// Fixed memory independent of take duration (100 s+); zero allocations after open.
ore_mics_live * ore_mics_live_open(const ore_mics_live_config * cfg);
void            ore_mics_live_close(ore_mics_live * m);

// Resets live-aim state for a new take without allocating or freeing memory.
// Optionally loads a new `prior` (NULL clears prior).
void ore_mics_live_reset(ore_mics_live * m, const ore_mics_prior * prior);

// Exact total fixed memory footprint owned by `m` in bytes.
size_t ore_mics_live_memory_bytes(const ore_mics_live * m);

// Algorithmic analysis-synthesis delay of the 16 kHz output in samples (1536).
int ore_mics_live_latency_samples_16k(const ore_mics_live * m);

// Processes `n_frames` interleaved multi-channel frames (`n_frames * channels` floats).
// Emitted output never changes retroactively; blocks of any size produce the same result.
ore_status ore_mics_live_process_interleaved(
    ore_mics_live * m,
    const float *   in_interleaved,
    int             n_frames,
    float *         out_16k,
    int             cap_16k,
    int *           out_n_16k,
    float *         out_48k,
    int             cap_48k,
    int *           out_n_48k);

// Same as `ore_mics_live_process_interleaved`, reading planar `in_planar[ch][0..n_frames)`.
ore_status ore_mics_live_process_planar(
    ore_mics_live *       m,
    const float * const * in_planar,
    int                   n_frames,
    float *               out_16k,
    int                   cap_16k,
    int *                 out_n_16k,
    float *               out_48k,
    int                   cap_48k,
    int *                 out_n_48k);

// Flushes buffered overlap-add tail at key release. Zero allocations.
ore_status ore_mics_live_flush(
    ore_mics_live * m,
    float *         out_16k,
    int             cap_16k,
    int *           out_n_16k,
    float *         out_48k,
    int             cap_48k,
    int *           out_n_48k);

// Supplies an owner-presence probability in [0, 1] covering 16 kHz sample range
// `[start_sample_16k, end_sample_16k)`. Supports live or lagged (up to ~1 s) marks.
ore_status ore_mics_live_push_mark(
    ore_mics_live * m,
    int64_t         start_sample_16k,
    int64_t         end_sample_16k,
    float           owner_prob);

// Supplies `n_steps` Voice Lock FDDT rows (`[n_steps][4]`) starting at 80 ms step
// `first_step` (1280 samples per step at 16 kHz). Zero allocations.
ore_status ore_mics_live_push_fddt(
    ore_mics_live * m,
    int             first_step,
    const float *   fddt_4xT,
    int             n_steps);

// Blends the learned owner direction from the current take into `inout_prior`
// (or initializes it if invalid). Returns 1 if updated, 0 if insufficient data.
int ore_mics_live_export_prior(const ore_mics_live * m, ore_mics_prior * inout_prior);

// Fills a diagnostic health & live-aim snapshot. Zero allocations.
void ore_mics_live_get_stats(const ore_mics_live * m, ore_mics_live_stats * out);

// Loads a dense 1,025-bin quiet-learned owner RTF prior into `m`, immediately
// initializing frame-0 distortionless weights (cold-start streaming) and fusing
// `lambda(f) * d(f) d(f)^H` persistently into live MVDR solves. Passing NULL clears it.
// Zero allocations.
void ore_mics_live_set_rtf_prior(ore_mics_live * m, const ore_mics_rtf_prior * rtf_prior);

// Re-filters already-received 16 kHz multi-channel audio over aligned sample range
// `[start_sample_16k, end_sample_16k)` using a local snapshot of the joiner's
// current spatial aim (filtering only, nothing learned, running stream state
// untouched, same alignment and level, zero seam at boundaries, reference fallback
// on hops where any used microphone was dead or clipped).
// Valid both mid-take and after `ore_mics_live_flush`. At 48 kHz, `samples_in_16k`
// trails the 48 kHz input by the 7-sample FIR decimator delay until
// `ore_mics_live_flush` drains it, so requesting `[0, total_16k)` returns
// `ORE_ERR_INVALID` before flush and `ORE_OK` after flush.
// In fixed memory (< 5 MB total), the joiner retains both the last 12 s of 16 kHz
// raw audio AND the first 3.1 s (`[0, 50176)`) so early-take look-back remains
// available after flush even on takes longer than 12 s. Zero heap allocations.
ore_status ore_mics_live_lookback(
    const ore_mics_live * m,
    int64_t               start_sample_16k,
    int64_t               end_sample_16k,
    float *               out_16k,
    int                   cap_16k,
    int *                 out_n_16k);

// Re-filters caller-supplied 16 kHz planar multi-channel audio `[0..n_samples_16k)`
// of any length using a local snapshot of the joiner's current spatial aim
// (filtering only, nothing learned, running stream state untouched, exact same
// alignment and level, reference fallback on any hop with a dead/clipped channel).
// Zero heap allocations.
ore_status ore_mics_live_filter_planar(
    const ore_mics_live * m,
    const float * const * in_planar_16k,
    int                   n_samples_16k,
    float *               out_16k,
    int                   cap_16k,
    int *                 out_n_16k);

#ifdef __cplusplus
}
#endif

#endif  // ORE_MICS_H
