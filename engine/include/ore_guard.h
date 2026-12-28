// ore_guard.h - "ORGUARD1" wrong-mouth guard and whole-take camera decision rule.
//
// Determines whether the mouth seen by the camera (`mouth.eyes` pre-"half"
// 512-d vectors) belongs to the owner heard by Voice 5.1 (last encoder layer
// 1024-d vectors on the recorded sound with Voice Lock, without eye hints),
// and applies the frozen whole-take rule (ENGINE-GUARD.md, count3.py).
//
// Plain C11 CPU with streaming work-ahead: call ore_guard_feed_mouth() while
// the person speaks so <= 10 ms remains at key-up for takes of any length.
#ifndef ORE_GUARD_H
#define ORE_GUARD_H

#ifndef ORE_H
#include "ore.h"
#endif

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define ORE_GUARD_SOUND_DIM       1024
#define ORE_GUARD_MOUTH_DIM       512
#define ORE_GUARD_DEFAULT_BORDER  0.95f
#define ORE_GUARD_DEFAULT_FLOOR   4.5f
#define ORE_GUARD_POINTS_FLOOR    6.0f
#define ORE_GUARD_MIN_FACE_STEPS  13

typedef struct ore_guard       ore_guard;
typedef struct ore_guard_state ore_guard_state;

// Opens an "ORGUARD1" file (mmap read-only, CRC32 + shapes + optional
// `expected_eyes_sha256` 32-byte digest verified). Returns NULL on failure.
ore_guard * ore_guard_open(const char * path, const uint8_t * expected_eyes_sha256, const char ** error);
ore_guard * ore_guard_open_memory(const void * bytes, size_t size, const uint8_t * expected_eyes_sha256,
                                  const char ** error);
void        ore_guard_close(ore_guard * g);

// Metadata read from the ORGUARD1 header.
// `ore_guard_border` returns the file's border when > 0, else 0.95.
float ore_guard_border(const ore_guard * g);
int   ore_guard_eyes_sha256(const ore_guard * g, uint8_t out32[32]);

// Streaming work-ahead session (one per take; reuse across takes with begin()).
ore_guard_state * ore_guard_state_open(const ore_guard * g, int threads);
void              ore_guard_state_close(ore_guard_state * st);
void              ore_guard_state_trim(ore_guard_state * st);
void              ore_guard_begin(ore_guard_state * st);

// Feeds `n_steps` 80 ms mouth rows (`[n_steps][512]` from ore_eyes_half_in)
// and per-step face flags (`0`/`1`), computing the mouth branch ahead while
// the person speaks.
ore_status ore_guard_feed_mouth(ore_guard_state * st, const float * mouth512, const uint8_t * face, int n_steps);

// Feeds `n_steps` 80 ms sound rows (`[n_steps][1024]`, Voice 5.1's last encoder
// layer on the recorded sound with Lock, without eye hints). May be called
// incrementally while speaking or once at key-up.
ore_status ore_guard_feed_sound(ore_guard_state * st, const float * sound1024, int n_steps);

// Finishes the take, matching guard_file.py `fits()` identically regardless of
// how chunks were fed or whether S < T, S == T, or S > T. Returns 0.0f if total
// owner-speech weight <= 1.0. Optionally writes the number of face-present
// steps in [0, min(T, S)) to *out_face_steps.
float ore_guard_finish(ore_guard_state * st, int * out_face_steps);

// One-shot convenience wrapper (reuses `st` if non-NULL, otherwise allocates
// temporarily).
float ore_guard_score(const ore_guard * g, ore_guard_state * st,
                      const float * sound1024, int T,
                      const float * mouth512, const uint8_t * face, int S,
                      int * out_face_steps);

// ---- Frozen whole-take rule helpers (ENGINE-GUARD.md, count3.py, camera_team.py) ----

// Returns 1 if `text` is a repetition loop (`camera_team.py` `loops()`), 0 else.
int ore_guard_text_loops(const char * text);

// Returns 1 if `text` has at least one word and is not a loop (`says()`), 0 else.
int ore_guard_text_says(const char * text);
// Same, and when `take_seconds > 0` also rejects runaway readings (> 8 words/s).
int ore_guard_text_says_for(const char * text, double take_seconds);

// Computes the two doors from plain 80 ms Lock rows `[T][4]` (`[short, long, rel_energy, voiced]`):
// - narrow_open: mean long likeness over the loudest fifth (`quantile 0.8`) < 0.33 (`EyesDoor`).
// - wide_open: narrow_open OR (`voiced >= 12` and `>= 20%` of voiced steps have `short < 0.25`, `VoiceCleaning`).
void ore_guard_doors_from_fddt(const float * fddt4, int T, int * out_narrow_open, int * out_wide_open);

typedef enum {
    ORE_GUARD_PICK_N     = 0,  // no-camera text N
    ORE_GUARD_PICK_K     = 1,  // helper + Lock, no mouth (P = 0)
    ORE_GUARD_PICK_E     = 2,  // helper + Lock + mouth (P = 1)
    ORE_GUARD_PICK_L     = 3,  // Voice 5.1 + mouth hints
    ORE_GUARD_PICK_EMPTY = 4,  // silent owner ("")
    ORE_GUARD_PICK_FLOOR = 5,  // Floor fallback (writer without Lock when lip sync >= floor)
} ore_guard_pick;

typedef struct {
    int          camera_on;        // 0 = no camera or switched off -> N
    int          wide_door_open;   // 0 = quiet/easy take -> N
    int          narrow_door_open; // 1 = stranger loud -> CALM prefers K over N
    int          face_steps;       // count of 80 ms steps with a face (< 13 -> CALM)
    float        guard_score;      // score from ore_guard_finish()
    float        border;           // <= 0 uses ORE_GUARD_DEFAULT_BORDER (0.95)
    float        lip_sync_score;   // OreLipSyncScorer take score (e.g. -9.0f if unavailable)
    float        lip_sync_floor;   // <= 0 uses 4.5 (pass 6.0 when mouth points present)
    double       take_seconds;     // > 0 rejects > 8 words/s runaway readings; <= 0 off
    const char * text_N;           // N: no-camera text
    const char * text_K;           // K: helper + Lock without mouth (may be NULL if not yet run)
    const char * text_E;           // E: helper + Lock with mouth
    const char * text_L;           // L: Voice 5.1 with mouth hints
    const char * text_floor;       // Floor: writer without Lock (if NULL, uses text_N)
} ore_guard_rule_in;

// Applies the frozen whole-take rule (point 0 CALM through point 5 Floor).
// Writes the chosen text pointer ("" for ORE_GUARD_PICK_EMPTY) to *out_text if non-NULL.
ore_guard_pick ore_guard_rule(const ore_guard_rule_in * in, const char ** out_text);

// Returns 1 if evaluating `ore_guard_rule(in)` requires `text_K` (so callers
// only run K when CALM is actually needed and the narrow door is open).
int ore_guard_needs_calm_k(const ore_guard_rule_in * in);

#ifdef __cplusplus
}
#endif

#endif  // ORE_GUARD_H
