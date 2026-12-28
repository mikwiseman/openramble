// ore_keeper.h - keep one voice from a finished three-microphone take.
// Plain C11, 16 kHz, one allocation at open, no further allocation or threads.
#ifndef ORE_KEEPER_H
#define ORE_KEEPER_H
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

#define ORE_KEEPER_BINS 257
#define ORE_KEEPER_BANDS 64
typedef struct ore_keeper ore_keeper;
enum ore_keeper_mode {
    ORE_KEEPER_MASK, ORE_KEEPER_BLEND, ORE_KEEPER_BOTH, // mic1*M, mic1*(.1+.9*M), A*M
    ORE_KEEPER_BEAM, ORE_KEEPER_BEAM_SOFT,             // A, A*(.3+.7*M)
    ORE_KEEPER_AUTO                                    // BEAM_SOFT when kind[0]+kind[2] > .5, else BEAM
};
typedef struct {
    // Whisper beside others, whisper alone, voice beside others, voice alone, nobody.
    float kind[5];
    float kept;     // first mask's dB remaining in the loudest tenth of the louder half
} ore_keeper_result;

// File from pack.py. max_samples per microphone for either call, 0 for 60 seconds.
// Longer takes use the same fixed-size network buffers and a few floats per frame.
ore_keeper * ore_keeper_open(const char * file, int max_samples);
void         ore_keeper_close(ore_keeper * s);
size_t       ore_keeper_bytes(const ore_keeper * s);
// True when the file supplies a validated place for calls with place == NULL.
int          ore_keeper_has_usual_place(const ore_keeper * s);

// Start a new person. Learn one spoken take per call, all takes weighted equally.
// place[k] holds three complex numbers relative to mic 1, re, im, re, im, re, im.
// Empty lessons and a silent mic 1 are rejected without changing the place.
// The pitch is k * 31.25 Hz. The updated place can be saved outside the keeper.
void ore_keeper_reset(ore_keeper * s);
int  ore_keeper_learn(ore_keeper * s, const float * const mic[3], int n, float (*place)[6]);

// Three separate arrays of n floats. Write n floats to out, peak at most .95.
// Supply the person's place for this call or NULL for the usual place in the
// packed file (legacy OREKEEP1 requires an explicit place). Optional mask gets
// (n / 160 + 1) rows of 64 sigmoid probabilities. Buffers must not overlap.
// Learn and run return 0 on success, -1 for invalid input or range.
int ore_keeper_run(ore_keeper * s, const float * const mic[3], int n,
                   const float (*place)[6], enum ore_keeper_mode mode,
                   float * out, ore_keeper_result * result, float * mask);

enum ore_keeper_flags { ORE_KEEPER_AGAIN = 1, ORE_KEEPER_SKIP_NOBODY = 2 };
enum ore_keeper_status {
    ORE_KEEPER_ERROR = -1, ORE_KEEPER_OK = 0, ORE_KEEPER_NOBODY = 1, ORE_KEEPER_ALONE = 2
};
// Check the returned status before passing audio to the reader.
//   SKIP_NOBODY and kind[4] > .5 -> NOBODY, discard out (scratch).
//   Else kind[1]+kind[3] > alone_threshold -> ALONE, out is a bitwise copy
//   of mic[0], even above .95. Threshold in [0,1], use 1 to disable.
// Both exits skip the second look and synthesis. They return first-pass kind
// and optional mask, with kept and kept2 set to zero (no mask applied).
// Otherwise OK. AGAIN refines the place for this take only. kind and kept
// always describe pass one, mask and optional kept2 describe the last pass.
// No switches and threshold 1 are equivalent to ore_keeper_run.
int ore_keeper_run_ex(ore_keeper * s, const float * const mic[3], int n,
                      const float (*place)[6], enum ore_keeper_mode mode,
                      unsigned flags, float alone_threshold,
                      float * out, ore_keeper_result * result, float * mask, float * kept2);

#ifdef __cplusplus
}
#endif
#endif
