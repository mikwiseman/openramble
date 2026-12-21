// ore_dsp.h - Real-time zero-allocation audio front end for OpenRamble.
//
// Plain C11, zero external dependencies, zero network or OS side effects.
// Provides:
//   1. Lock-free / zero-alloc circular pre-roll ring buffer (default 400 ms @ 16 kHz)
//      so initial syllables before key-down are never clipped.
//   2. Adaptive quiet/whisper gain lift with C1-continuous soft tanh limiter.
//   3. 80 Hz Butterworth high-pass wind/rumble filter + transient keyboard-click
//      impulse suppressor.
//   4. Lightweight normalized LMS (NLMS) acoustic echo attenuation filter for
//      speakerphone or muted-call bleed.
#ifndef ORE_DSP_H
#define ORE_DSP_H

#ifndef ORE_H
#include "ore.h"
#endif

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define ORE_PREROLL_DEFAULT_MS 400
#define ORE_PREROLL_DEFAULT_SR 16000
#define ORE_DSP_DEFAULT_HPF_HZ 80.0f
#define ORE_DSP_AEC_DEFAULT_TAPS 256
#define ORE_DSP_AEC_DEFAULT_STEP 0.35f

// ---- 1. Lock-free / zero-alloc circular pre-roll ring buffer ----------------

typedef struct ore_preroll ore_preroll;

// Returns the byte count required to place an `ore_preroll` with
// `capacity_samples` inside caller-supplied memory (zero heap allocation).
size_t ore_preroll_required_bytes(int capacity_samples);

// Initializes a zero-allocation `ore_preroll` inside caller-supplied `mem`
// (must be 8-byte aligned and at least `ore_preroll_required_bytes(cap)` bytes).
// Returns NULL if arguments are invalid or `mem_bytes` is too small.
ore_preroll * ore_preroll_init_buffer(void * mem, size_t mem_bytes, int capacity_samples);

// Allocates a pre-roll ring buffer holding `duration_ms` at `sample_rate` Hz.
// Values <= 0 select defaults (400 ms, 16000 Hz => 6400 samples).
// After open, `push`, `snapshot`, `drain`, and `reset` never allocate or lock.
ore_preroll * ore_preroll_open(int duration_ms, int sample_rate);

// Frees a heap-allocated pre-roll buffer (no-op on NULL or buffer-backed handles).
void ore_preroll_close(ore_preroll * rb);

// Clears buffered audio without freeing storage.
void ore_preroll_reset(ore_preroll * rb);

// Appends `n_samples` mono float samples into the ring buffer (lock-free,
// zero-alloc, overwrites oldest samples when full).
void ore_preroll_push(ore_preroll * rb, const float * samples, int n_samples);

// Configured window capacity in samples.
int ore_preroll_capacity(const ore_preroll * rb);

// Number of valid samples currently held (0 .. capacity).
int ore_preroll_available(const ore_preroll * rb);

// Copies up to `max_samples` of the most recent buffered samples in
// chronological order into `out` without consuming them. Returns count copied.
int ore_preroll_snapshot(const ore_preroll * rb, float * out, int max_samples);

// Copies the most recent samples in chronological order into `out` and resets
// the ring buffer so subsequent drains will not repeat them.
int ore_preroll_drain(ore_preroll * rb, float * out, int max_samples);

// ---- 2. Adaptive quiet/whisper gain lift + soft tanh limiter ----------------

typedef struct {
    float target_rms;   // target speech RMS (default 0.08f, ~-22 dBFS)
    float max_gain;     // maximum linear gain (default 12.0f, ~+21.5 dB)
    float noise_floor;  // RMS below which gain eases back to 1.0 (default 0.0008f)
    float knee;         // soft tanh limiter onset in (0, 0.99] (default 0.85f)
    float env_rms;      // smoothed short-term RMS envelope state
    float current_gain; // smoothed applied gain
    int   sample_rate;  // default 16000
} ore_dsp_whisper_state;

void ore_dsp_whisper_init(ore_dsp_whisper_state * st, int sample_rate);

// Applies adaptive quiet/whisper gain lift and C1-continuous soft tanh limiting
// in place to `samples[0..n_samples)`. `st` may be NULL for stateless single-clip
// processing. Returns the average linear gain applied (>= 1.0f on quiet speech).
float ore_dsp_whisper_lift(ore_dsp_whisper_state * st, float * samples, int n_samples);

// ---- 3. 80 Hz high-pass wind/rumble filter + keyboard-click suppressor ------

typedef struct {
    // 2nd-order Butterworth high-pass biquad (Direct Form II Transposed)
    float b0, b1, b2;
    float a1, a2;
    float z1, z2;
    // Adaptive background envelope & click-suppression config
    int   sample_rate;
    float env_rms;
    float click_ratio;     // impulse peak / local envelope threshold (default 5.5f)
    float click_floor;     // minimum absolute peak to treat as a click (default 0.06f)
    int   max_click_ms;    // maximum transient burst width in ms (default 4 ms)
} ore_dsp_cleaner_state;

// Initializes the cleaner with a Butterworth high-pass filter at `cutoff_hz`
// (<= 0 selects 80.0 Hz) and click suppressor tuned for `sample_rate` (<= 0 -> 16000).
void ore_dsp_cleaner_init(ore_dsp_cleaner_state * st, int sample_rate, float cutoff_hz);
void ore_dsp_cleaner_reset(ore_dsp_cleaner_state * st);

// Filters `samples[0..n_samples)` in place: removes wind/rumble below cutoff
// and suppresses brief high-slew keyboard-click impulses while preserving
// sustained speech. Returns the number of transient click bursts suppressed.
int ore_dsp_clean_frame(ore_dsp_cleaner_state * st, float * samples, int n_samples);

// ---- 4. Lightweight normalized LMS acoustic echo attenuation ----------------

typedef struct ore_dsp_aec_state ore_dsp_aec_state;

// Creates an NLMS echo canceller with `n_taps` FIR taps (<= 0 -> 256, i.e. 16 ms
// at 16 kHz) and adaptation `step_size` (<= 0 -> 0.35f, clamped to (0, 1]).
ore_dsp_aec_state * ore_dsp_aec_open(int n_taps, float step_size);
void                ore_dsp_aec_close(ore_dsp_aec_state * st);
void                ore_dsp_aec_reset(ore_dsp_aec_state * st);

// Attenuates acoustic echo from `mic` using the time-aligned far-end reference
// `ref`, writing cleaned output to `out` (`out` may alias `mic` for in-place).
// Returns ORE_OK on success or ORE_ERR_INVALID on invalid pointers/length.
ore_status ore_dsp_aec(
    ore_dsp_aec_state * st,
    const float *       mic,
    const float *       ref,
    float *             out,
    int                 n_samples);

#ifdef __cplusplus
}
#endif

#endif  // ORE_DSP_H
