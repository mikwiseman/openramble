// ore_second_stream.h - pause-segmented live streaming coordinator for the
// second models (ore_ear and ore_scribe) on CPU-only laptops.
//
// While the person talks, completed pause-bounded clauses are encoded and
// decoded at a throttled thread count (`live_threads`, leaving cores free for
// audio capture, UI, and the primary recognizer). When the key goes up,
// `ore_second_stream_finish` bursts to `finish_threads` and runs only the short
// remaining tail (with speculative guessing via `ore_scribe_expect` when using
// Scribe), keeping post-key-up latency bounded regardless of total take length.
#ifndef ORE_SECOND_STREAM_H
#define ORE_SECOND_STREAM_H

#ifndef ORE_H
#include "ore.h"
#endif

#ifdef __cplusplus
extern "C" {
#endif

// Named here as well: whichever of the engine's headers comes first pulls in
// ore.h, and with it this one, before its own types are known.
struct ore_ear;
struct ore_scribe;

typedef struct ore_second_stream ore_second_stream;

typedef struct {
    int   live_threads;    // active threads during speech (default 2)
    int   finish_threads;  // active threads on key-up flush (default 4; 0 = session max)
    int   silence_ms;      // pause length that triggers a live clause commit (default 240)
    int   min_segment_ms;  // minimum clause length before a pause commits (default 1200)
    int   max_segment_ms;  // forced energy-trough split if no pause (default 4500 ear / 2000 scribe)
    int   overlap_ms;      // boundary padding retained on forced splits (default 120)
    float silence_rms;     // minimum RMS threshold for pause detection (default 0.012f)
} ore_second_stream_config;

typedef struct {
    int    segments_committed;  // clauses finalized during push() calls
    int    tail_samples;        // uncommitted samples processed at finish()
    double live_compute_ms;     // cumulative second-model wall ms during speech
    double keyup_ms;            // wall ms of ore_second_stream_finish()
    double keyup_sound_ms;
    double keyup_encoder_ms;
    double keyup_words_ms;
} ore_second_stream_stats;

void ore_second_stream_default_config(ore_second_stream_config * cfg, int is_scribe);

ore_second_stream * ore_second_stream_open_ear(struct ore_ear * ear, const ore_second_stream_config * cfg);
ore_second_stream * ore_second_stream_open_scribe(struct ore_scribe * scribe, const char * language,
                                                  const ore_second_stream_config * cfg);
void                ore_second_stream_close(ore_second_stream * ss);
void                ore_second_stream_reset(ore_second_stream * ss);

// Appends mono 16 kHz PCM samples arriving while the user speaks. When a pause
// or max_segment_ms boundary is reached, commits the completed clause using
// `live_threads`. `guess_hint` (optional, may be NULL) is forwarded to
// `ore_scribe_expect` for speculative decoding on Scribe.
ore_status ore_second_stream_push(ore_second_stream * ss, const float * samples, int n_samples,
                                  const char * guess_hint);

// Key-up flush: bursts to `finish_threads`, processes only the remaining tail
// (with optional `tail_guess_hint` for Scribe), appends to the final transcript,
// and restores `live_threads`.
ore_status ore_second_stream_finish(ore_second_stream * ss, const char * tail_guess_hint);

// Strictly monotonic transcript accumulated so far. Valid until the next call.
const char * ore_second_stream_text(const ore_second_stream * ss);

// Exclusive end of the last segment that added text, in 16 kHz samples.
// Neither a buffered pause nor a blank tail moves this point.
size_t ore_second_stream_text_end(const ore_second_stream * ss);

void ore_second_stream_stats_get(const ore_second_stream * ss, ore_second_stream_stats * out);

#ifdef __cplusplus
}
#endif
#endif  // ORE_SECOND_STREAM_H
