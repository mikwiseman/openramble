/* How a take was said: pitch, loudness, pauses and the parts that were whispered. */
#ifndef ORE_TONE_H
#define ORE_TONE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/* 16 kHz, one channel. All times are milliseconds, intervals [start,end).
   Provide a count of letters, excluding punctuation, or zero when unknown.
   Words may touch but must not overlap. No text is retained. */
typedef struct { int32_t start_ms, end_ms, letters; } ore_tone_word;
/* Typical medians of this person's ordinary takes on this input path.
   A zero pitch or speed disables that comparison. Effort needs both a
   positive pitch and a positive number of calibration takes.
   Pass NaN for an unavailable effort_db reference.
   level_db is the usual speech-band (> 300 Hz) active level in dBFS from
   ore_tone_speech_db() on this microphone; 0, positive or NaN disables it. */
typedef struct {
    float pitch_hz, effort_db, speed_lps;
    int32_t takes;
    float level_db;
} ore_tone_usual;
typedef struct { float value, confidence; } ore_tone_value; /* 0..1 support, 0 = unavailable */
enum { ORE_TONE_UNKNOWN, ORE_TONE_VOICE, ORE_TONE_WHISPER };
enum {
    ORE_TONE_STRESSED = 1u, ORE_TONE_WHISPERED = 2u, ORE_TONE_QUIETER = 4u,
    ORE_TONE_LOUDER = 8u, ORE_TONE_SHOUTED = 16u, ORE_TONE_SLOWER = 32u,
    ORE_TONE_FASTER = 64u, ORE_TONE_LONG_PAUSE = 128u, ORE_TONE_RISES = 256u,
    ORE_TONE_TREMBLING = 512u
};
typedef struct {
    ore_tone_value pitch_hz, low_hz, high_hz, range_st, end_st;
    ore_tone_value voiced_share, whisper, effort_db, tilt_db, formant_db;
    ore_tone_value relative_db, length_ratio, pause_ms, speed_lps;
    ore_tone_value breathiness, trembling, creak;
    ore_tone_value level_db, active_share, periodicity;
    int32_t voice; /* unknown = abstain, otherwise see whisper.confidence */
    uint32_t marks;
} ore_tone_result;

typedef struct ore_tone ore_tone;
typedef struct {
    float pitch_hz, confidence, periodicity, level_db, tilt_db, formant_db;
    int32_t active;
} ore_tone_frame;
/* Pause-bounded whispered stretch after ore_tone_finish.
   Edges lie in detected pauses or at take boundaries. */
typedef struct {
    int32_t start_ms, end_ms;
    int32_t first_word, word_count; /* lexical words whose midpoint lies in span */
    float whisper, confidence, level_db;
} ore_tone_span;
enum { ORE_TONE_OK = 0, ORE_TONE_INVALID = -1, ORE_TONE_FULL = -2, ORE_TONE_FINISHED = -3 };

/* Use a caller-owned malloc-aligned block. No heap calls, I/O, threads or
   shared mutable state. Reuse by calling ore_tone_start again. */
size_t ore_tone_bytes(size_t max_samples); /* 0 on overflow */
ore_tone *ore_tone_start(void *memory, size_t bytes, size_t max_samples);
int ore_tone_push(ore_tone *t, const float *samples, size_t count);
int ore_tone_finish(ore_tone *t, const ore_tone_word *words, size_t n, const ore_tone_usual *usual,
                ore_tone_result *take, ore_tone_result *per_word);
/* Optional second step. Overwrites only marks. Use same inputs as finish.
   ORE_TONE_WHISPERED requires recognised lexical words (letters > 0). */
void ore_tone_marks(const ore_tone_word *words, size_t n, const ore_tone_usual *usual,
                ore_tone_result *take, ore_tone_result *per_word);
/* After finish. Frame i is centered on 5 + i * 10 ms. */
size_t ore_tone_frames(const ore_tone *t);
int ore_tone_frame_at(const ore_tone *t, size_t i, ore_tone_frame *out);
/* After finish. Speech-band (> 300 Hz) active level in dBFS, or 0 if unavailable. */
float ore_tone_speech_db(const ore_tone *t);
/* After finish. Detected pause-bounded whispered stretches. */
size_t ore_tone_spans(const ore_tone *t);
int ore_tone_span_at(const ore_tone *t, size_t i, ore_tone_span *out);

/* How a whole take was said, in numbers that don't depend on how loud the
   microphone is: pitch, the balance of the spectrum, how firm the voice is.
   Alone they say nothing. ore_manner.h compares them with the person's usual.
   After finish. Returns 0 if there is too little voice in the take. */
enum { ORE_TONE_NUMBERS = 23 };
int ore_tone_numbers(ore_tone *t, float out[ORE_TONE_NUMBERS]);
#ifdef __cplusplus
}
#endif
#endif
