// ore_stream.h - Incremental zero-flicker streaming & two-pass speculative
// preview API for OpenRamble.
//
// Maintains a monotonic, never-mutating committed prefix via LocalAgreement-N
// stability while streaming tentative tail words. Supports an optional fast
// preview session (`ore_stream_set_fast_session`) for sub-30 ms tentative
// updates while the primary session settles committed phrases silently, and
// acoustic flush-trick finalization (`ore_stream_flush`) with trailing silence
// padding so final syllables are never held back.
#ifndef ORE_STREAM_H
#define ORE_STREAM_H

#ifndef ORE_H
#include "ore.h"
#endif

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ore_stream ore_stream;

typedef struct {
    int sample_rate;       // audio sample rate in Hz (default 16000)
    int step_ms;           // primary decode cadence in ms (default 480)
    int fast_step_ms;      // fast preview cadence when fast_session attached (default 160)
    int flush_pad_ms;      // trailing silence pad appended on flush (default 320)
    int max_window_ms;     // max uncommitted sliding window before trimming (default 15000)
    int agreement_passes;  // consecutive matching passes required to commit (default 2, range 1..4)
    int enable_preroll;    // when nonzero, attach internal 400 ms pre-roll ring buffer
} ore_stream_config;

typedef struct {
    const char * committed;          // stable, monotonic committed prefix (UTF-8)
    const char * tentative;          // speculative uncommitted tail (UTF-8)
    const char * full_text;          // committed + tentative joined cleanly (UTF-8)
    int          n_committed_words;
    int          n_tentative_words;
    int          is_final;           // 1 after ore_stream_flush, 0 while streaming
    int          used_fast_pass;     // 1 when last peek refreshed tentative via fast session
    double       audio_ms;           // total audio fed so far (ms)
    double       last_latency_ms;    // duration of last decode pass (ms)
} ore_stream_snapshot;

// Fills `cfg` with sensible streaming defaults.
void ore_stream_config_default(ore_stream_config * cfg);

// Opens an incremental streaming session backed by `primary` (borrowed; must
// outlive the stream). `cfg` may be NULL for defaults.
ore_stream * ore_stream_open(ore_session * primary, const ore_stream_config * cfg);

// Attaches or detaches (pass NULL) a fast speculative preview session.
// When attached, `ore_stream_peek` uses `fast_session` on `fast_step_ms`
// cadence for low-latency tentative words while `primary` runs on `step_ms`
// cadence to confirm committed words silently and performs final `flush`.
ore_status ore_stream_set_fast_session(ore_stream * stream, ore_session * fast_session);

// Appends mono 16 kHz PCM samples in [-1, 1] to the streaming buffer.
ore_status ore_stream_feed(ore_stream * stream, const float * samples, int n_samples);

// Appends `n_steps` rows of `dim` floats (80 ms frame-aligned encoder hints)
// to the streaming take, aligned with the rolling audio window even across
// trims. Cleared automatically by `ore_stream_reset`.
ore_status ore_stream_feed_hints(ore_stream * stream, const float * hints, int n_steps, int dim);

// Updates decoding when enough new audio has arrived and returns the latest
// zero-flicker committed prefix + tentative tail. Returned strings stay valid
// until the next `ore_stream_peek`, `ore_stream_flush`, `ore_stream_reset`, or
// `ore_stream_close`.
ore_status ore_stream_peek(ore_stream * stream, ore_stream_snapshot * out);

// Finalizes the stream using the acoustic flush trick (appends `flush_pad_ms`
// of silence, runs an authoritative primary decode, commits all remaining words,
// and clears tentative). `out` may be NULL.
ore_status ore_stream_flush(ore_stream * stream, ore_stream_snapshot * out);

// Resets buffered audio and transcript state for a new utterance without
// reallocating sessions.
ore_status ore_stream_reset(ore_stream * stream);

// Closes the stream and frees its buffers (does not close borrowed sessions).
void ore_stream_close(ore_stream * stream);

#ifdef __cplusplus
}
#endif

#endif  // ORE_STREAM_H
