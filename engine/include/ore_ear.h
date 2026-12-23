// ore_ear.h - a second network that reads the same clip as the recognizer.
//
// It hears Russian better than the recognizer does, writes nothing the person
// sees by itself, and is asked only for its text: which of its words are taken
// is decided outside the engine. It has its own file, model and session, and
// shares nothing with the recognizer but the kernels, so a program that never
// opens one computes and keeps in memory what it did before.
//
// The network is a Zapformer (stacks of attention, convolution and feed-forward
// layers at 40 and 80 ms a frame) with a transducer head that writes pieces of
// words with their marks. The file is a GGUF of architecture "zapformer-rnnt";
// every size is read from its tensors and checked against the others.
//
//   ore_ear_model * m = ore_ear_model_open("ear.gguf", &err);
//   ore_ear *       e = ore_ear_open(m, 0);
//   if (ore_ear_run(e, samples, n_samples) == ORE_OK) puts(ore_ear_text(e));
#ifndef ORE_EAR_H
#define ORE_EAR_H

#ifndef ORE_H
#include "ore.h"
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ore_ear_model ore_ear_model;
typedef struct ore_ear       ore_ear;

// Maps the file and checks every tensor the network needs. NULL when the file
// is missing, cut short, damaged in its tables or of another kind; `error` (may
// be NULL) then receives a short static description. Whether the weights are
// the published ones is the caller's to check, by the file's hash.
ore_ear_model * ore_ear_model_open(const char * path, const char ** error);
void            ore_ear_model_close(ore_ear_model * model);

// Has the whole file in memory when it returns. A file the system has dropped
// is read from the disk; one that is still there costs a few milliseconds.
void ore_ear_model_read_ahead(const ore_ear_model * model);

// One reader. `threads` counts the caller, 0 picks a default. On an Apple
// silicon Mac the encoder runs on the graphics processor, everywhere else on
// the processor. NULL when out of memory.
ore_ear * ore_ear_open(const ore_ear_model * model, int threads);
void      ore_ear_close(ore_ear * ear);

// Asked between the parts of a reading; nonzero stops it and ore_ear_run
// returns ORE_ERR_ABORTED. NULL removes it.
void ore_ear_set_abort(ore_ear * ear, int (*callback)(void * user), void * user);
void ore_ear_set_gpu_enabled(ore_ear * ear, int enabled);
int  ore_ear_uses_gpu(const ore_ear * ear);

// Reads up to a minute of mono 16 kHz samples in [-1, 1]; what is longer the
// caller cuts. A clip too short to hold a word gives ORE_OK and no text. The
// text of the reading before is gone either way.
ore_status ore_ear_run(ore_ear * ear, const float * samples, int n_samples);

// The words with marks and capitals, separated by single spaces; "" before the
// first reading and after a failed one. Valid until the next call on `ear`.
const char * ore_ear_text(const ore_ear * ear);

// Gives back what readings have taken for their work; the next one takes it
// again. The model stays mapped.
void ore_ear_trim(ore_ear * ear);

typedef struct {
    double sound_ms;    // spectrum and front end
    double encoder_ms;
    double words_ms;
} ore_ear_timings;

void ore_ear_last_timings(const ore_ear * ear, ore_ear_timings * out);

#ifdef __cplusplus
}
#endif
#endif  // ORE_EAR_H
