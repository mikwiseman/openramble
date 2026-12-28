// ore_cleaner.h - keeps one known voice in a recording.
//
// Runs WeSep's BSRNN separator and ECAPA-TDNN speaker encoder in plain C11
// over 16 kHz mono float samples in [-1, 1], either whole or while speech is
// still arriving. On macOS matrix products use Accelerate; elsewhere pure C11
// loops. A loaded cleaner is immutable and may be shared across concurrent
// takes; a take is used by one thread at a time.
#ifndef ORE_CLEANER_H
#define ORE_CLEANER_H

#ifndef ORE_H
#include "ore.h"
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define ORE_CLEANER_OWNER_DIM    192
#define ORE_CLEANER_SAMPLE_RATE  16000
#define ORE_CLEANER_MIN_SAMPLES  512     /* shorter takes come back as not cleaned */
#define ORE_CLEANER_MIN_OWNER    8000    /* 0.5 s minimum owner sample */
#define ORE_CLEANER_MAX_OWNER    160000  /* 10.0 s maximum owner sample used */

typedef struct ore_cleaner      ore_cleaner;
typedef struct ore_cleaner_take ore_cleaner_take;

// Opens a CLEANER1 (32-bit) or CLEANER8 (8-bit quantized) weights file.
// Returns NULL when the file is missing, truncated, malformed, or out of memory.
ore_cleaner * ore_cleaner_open(const char * path);
void          ore_cleaner_close(ore_cleaner * cleaner);

// Extracts the 192-float owner vector from up to ten seconds of 16 kHz mono
// speech (`n_samples >= ORE_CLEANER_MIN_OWNER`). Returns ORE_OK on success.
ore_status ore_cleaner_owner(
    const ore_cleaner * cleaner,
    const float *       sample,
    int                 n_samples,
    float *             out_owner);

// Cleans one whole clip (`n_samples >= ORE_CLEANER_MIN_SAMPLES`). `out` must
// hold `n_samples` floats. `threads` is 1, 2 or 4 (clamped).
// Returns ORE_OK on success, ORE_ERR_INVALID when shorter than 512 samples or
// given invalid arguments, or ORE_ERR_MEMORY when allocation fails.
ore_status ore_cleaner_run(
    const ore_cleaner * cleaner,
    const float *       sound,
    int                 n_samples,
    const float *       owner,
    float *             out,
    int                 threads);

// Begins a streaming take. Every `piece_seconds` of speech it cleans what has
// arrived, looking `after_seconds` ahead, on the caller's thread. Passing
// `piece_seconds == 0` defers all work until `ore_cleaner_finish`.
// Returns NULL on invalid arguments or out of memory.
ore_cleaner_take * ore_cleaner_begin(
    const ore_cleaner * cleaner,
    const float *       owner,
    float               piece_seconds,
    float               after_seconds,
    int                 threads);

// Feeds `n_samples` of 16 kHz mono speech into `take` and cleans any ready
// pieces. Returns ORE_OK on success.
ore_status ore_cleaner_hear(
    ore_cleaner_take * take,
    const float *      sound,
    int                n_samples);

// Finishes `take` and writes all heard samples into `out` (which must hold
// `ore_cleaner_heard(take)` floats). Returns ORE_ERR_INVALID ("not cleaned")
// if fewer than ORE_CLEANER_MIN_SAMPLES samples were heard. Always call
// `ore_cleaner_forget` afterwards.
ore_status ore_cleaner_finish(
    ore_cleaner_take * take,
    float *            out);

// Releases `take` and all of its memory. Safe to pass NULL.
void ore_cleaner_forget(ore_cleaner_take * take);

// Returns how many samples have been fed into `take` so far (0 if NULL).
int ore_cleaner_heard(const ore_cleaner_take * take);

// Copies what is cleaned of `take` already, from sample `from` on and at most
// `n_samples`, and returns how many samples that were. They stay as they are:
// `ore_cleaner_finish` gives the same ones. With `out` NULL it only counts.
int ore_cleaner_so_far(const ore_cleaner_take * take, int from, float * out, int n_samples);

// Asked between bands and recurrent layers while cleaning; nonzero stops
// promptly and ore_cleaner_hear / ore_cleaner_finish returns ORE_ERR_ABORTED.
// On abort during ore_cleaner_hear, streaming state is rolled back so clearing
// the callback lets the caller resume cleanly without losing prior output.
// Passing NULL removes the callback.
void ore_cleaner_set_abort(
    ore_cleaner_take * take,
    int (*callback)(void * user),
    void *             user);

// Updates the worker thread count for subsequent pieces or ore_cleaner_finish
// (clamped to [1, CL_MAX_THREADS]).
void ore_cleaner_set_threads(ore_cleaner_take * take, int threads);

// On Apple Silicon Macs, enables or disables the Metal GPU backend for this
// take (enabled by default). Disabling forces the CPU/Accelerate path.
void ore_cleaner_set_gpu_enabled(ore_cleaner_take * take, int enabled);
int  ore_cleaner_uses_gpu(const ore_cleaner_take * take);

#ifdef __cplusplus
}
#endif

#endif  // ORE_CLEANER_H
