// ore_team.h - Unified multi-model dictation coordinator (Voice 5.1 + Scribe / Ear).
//
// Coordinates shared incremental mel features, safe neural-VAD pause-reset
// read-ahead while speaking, overlapped CPU/GPU execution at key-up, and
// Voice-seeded 32-token speculative Metal decoding for Scribe.
// Exact whole-clip pipelining (ORE_TEAM_WHOLE_PIPELINED) preserves
// letter-for-letter transcripts across Voice 5.1, Scribe, and Ear.
#ifndef ORE_TEAM_H
#define ORE_TEAM_H

#ifndef ORE_H
#include "ore.h"
#endif
#ifndef ORE_EAR_H
#include "ore_ear.h"
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    ORE_TEAM_IN_TURN         = 0,  // Baseline: Voice then second model sequentially after key-up
    ORE_TEAM_AT_ONCE         = 1,  // Dual-thread concurrent GPU runs after key-up (for comparison)
    ORE_TEAM_WHOLE_PIPELINED = 2,  // Exact: shared incremental mel + CPU/GPU overlap + GPU Scribe decode
    ORE_TEAM_PAUSE_READAHEAD = 3,  // Safe pause-reset: neural-VAD pause commits + Safe Seam Gate + tail re-read
} ore_team_mode;

typedef struct {
    ore_team_mode mode;
    float         pause_vad_thresh;   // neural-VAD silence threshold for PAUSE_READAHEAD (default 0.15)
    int           pause_min_frames;   // minimum silence pause in 80 ms frames (default 6 = 480 ms)
    int           pause_trim_margin;  // 80 ms silence frames kept on each side of a pause cut (default 1)
    int           pause_safe_gate;    // 1 = require terminal .?! on prefix & re-read uncertain tail (default 1)
    const char *  pause_language;     // language hint for Scribe pause commits during feed() (default "en")
} ore_team_config;

typedef struct {
    double mel_ms;                   // post-key-up mel finish
    double voice_enc_ms;             // post-key-up Voice GPU encoder
    double voice_dec_ms;             // post-key-up Voice CPU TDT decoder (overlapped with second_enc_ms)
    double second_enc_ms;            // post-key-up Scribe/Ear encoder
    double second_dec_ms;            // post-key-up Scribe GPU speculative decoder
    double total_ms;                 // key-up to both transcripts ready
    int    stream_committed_frames;  // frames committed ahead of key-up at natural pauses
    int    total_frames;             // total 80 ms encoder frames in utterance
    int    scribe_pieces;
    int    scribe_rounds;
    int    pause_splits;             // clauses committed ahead of key-up at natural pauses
    int    pause_rereads;            // 1 if uncertain-end re-read fired at key-up
} ore_team_timings;

typedef struct ore_team ore_team;

void ore_team_config_default(ore_team_config * cfg, ore_team_mode mode);

// Opens a coordinator over borrowed sessions (caller retains ownership; `scribe`
// and `ear` are optional — pass whichever second model is active, or NULL).
ore_team * ore_team_open(ore_session * voice, ore_scribe * scribe, ore_ear * ear, const ore_team_config * cfg);
void       ore_team_close(ore_team * team);
void       ore_team_set_config(ore_team * team, const ore_team_config * cfg);

// Resets incremental mel and pause-reset state for a new dictation take.
void ore_team_reset(ore_team * team);

// Configures optional Voice Lock conditioning for the team (Voice 5.1 and,
// when attached, the taught Russian second model `ear`). Passing `emb256 == NULL`
// or an all-zero vector clears conditioning on both models so untaught runs stay
// bit-identical. May be called before ore_team_feed() with the Lock numbers ready
// up to a pause, and again before ore_team_finish() with the full take's numbers.
ore_status ore_team_set_speaker_cond(ore_team * team, const float * emb256, const float * fddt_4xT, int T);

// Call periodically while the person is still speaking with all samples recorded
// so far (`samples[0..n_samples)`). Computes incremental mel features (modes 2-3)
// and commits finished clauses at natural pauses (mode 3).
ore_status ore_team_feed(ore_team * team, const float * samples, int n_samples);

// Call at key-up with the complete recording (`samples[0..n_samples)`).
// Produces both Voice 5.1 and Scribe/Ear transcripts.
ore_status ore_team_finish(ore_team * team, const float * samples, int n_samples, const char * language);

const char * ore_team_voice_text(const ore_team * team);
const char * ore_team_second_text(const ore_team * team);
int          ore_team_ear_word_count(const ore_team * team);
int          ore_team_ear_word_at(const ore_team * team, int index, ore_ear_word * out);
void         ore_team_last_timings(const ore_team * team, ore_team_timings * out);

#ifdef __cplusplus
}
#endif

#endif  // ORE_TEAM_H
