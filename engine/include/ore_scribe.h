// ore_scribe.h - a third network, which hears a clip and writes it down.
//
// It hears English better than the recognizer does, among people talking most
// of all. Like ore_ear.h it writes nothing the person sees by itself and is
// asked only for its text: which of its words are taken is decided outside the
// engine. It has its own file, model and session, and shares nothing with the
// recognizer but the kernels, so a program that never opens one computes and
// keeps in memory what it did before.
//
// The network is a Conformer (attention, convolution and two feed-forward
// parts a layer, 80 ms a frame) whose frames are read by a transformer that
// writes one piece of a word after another, like a language model that listens.
// The file is a GGUF of architecture "cohere_v2" as transcribe.cpp reads it,
// its weights packed to three bits and more; every size is read from its
// tensors and checked against the others. What the file holds besides, for the
// times of words, is left alone.
//
//   ore_scribe_model * m = ore_scribe_model_open("scribe.gguf", &err);
//   ore_scribe *       s = ore_scribe_open(m, 0);
//   if (ore_scribe_run(s, samples, n_samples, "en") == ORE_OK) puts(ore_scribe_text(s));
#ifndef ORE_SCRIBE_H
#define ORE_SCRIBE_H

#ifndef ORE_H
#include "ore.h"
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ore_scribe_model ore_scribe_model;
typedef struct ore_scribe       ore_scribe;

// Maps the file and checks every tensor the network needs. NULL when the file
// is missing, cut short, damaged in its tables or of another kind; `error` (may
// be NULL) then receives a short static description. Whether the weights are
// the published ones is the caller's to check, by the file's hash.
ore_scribe_model * ore_scribe_model_open(const char * path, const char ** error);
void               ore_scribe_model_close(ore_scribe_model * model);

// Has the whole file in memory when it returns. A file the system has dropped
// is read from the disk; one that is still there costs a few milliseconds.
void ore_scribe_model_read_ahead(const ore_scribe_model * model);

// Whether the model writes a language, named as in ISO 639-1 ("en").
int ore_scribe_model_knows(const ore_scribe_model * model, const char * language);

// One reader. `threads` counts the caller, 0 picks a default. NULL when out of
// memory.
ore_scribe * ore_scribe_open(const ore_scribe_model * model, int threads);
void         ore_scribe_close(ore_scribe * scribe);

// Asked between the parts of a reading and between two pieces of a word;
// nonzero stops it and ore_scribe_run returns ORE_ERR_ABORTED. NULL removes it.
void ore_scribe_set_abort(ore_scribe * scribe, int (*callback)(void * user), void * user);

// Apple silicon Macs compute the encoder on the graphics processor, with the
// weights read straight from the mapped file, everything else on the processor.
// Off for comparisons. When it fails or never answers, the processor takes over
// that reading, and after three in a row all that follow; which one it was says
// ore_scribe_timings.graphics.
void ore_scribe_set_gpu_enabled(ore_scribe * scribe, int enabled);
int  ore_scribe_uses_gpu(const ore_scribe * scribe);

// What the next reading will probably find, such as the recognizer's text. The
// reading then checks many pieces of words at once instead of writing one after
// another. It writes the same text without this and with a wrong guess, only
// later. For one reading; NULL takes it back.
void ore_scribe_expect(ore_scribe * scribe, const char * text);

// Reads up to 35 seconds of mono 16 kHz samples in [-1, 1]; what is longer the
// caller cuts. `language` as above, or NULL when nobody knows it. A clip too
// short to hold a word gives ORE_OK and no text. So does one it can't stop
// writing about: a network of this kind can fall into repeating itself, and
// then nothing it wrote is worth having. The text of the reading before is gone
// either way.
ore_status ore_scribe_run(ore_scribe * scribe, const float * samples, int n_samples, const char * language);

// The words with marks and capitals, separated by single spaces; "" before the
// first reading and after a failed one. Valid until the next call on `scribe`.
const char * ore_scribe_text(const ore_scribe * scribe);

// Gives back what readings have taken for their work; the next one takes it
// again. The model stays mapped.
void ore_scribe_trim(ore_scribe * scribe);

typedef struct {
    double sound_ms;    // spectrum and front end
    double encoder_ms;
    double words_ms;
    int    pieces;      // written, the end not counted
    int    rounds;      // it took to write them
    int    graphics;    // 1 when the encoder ran on the graphics processor to the end
} ore_scribe_timings;

void ore_scribe_last_timings(const ore_scribe * scribe, ore_scribe_timings * out);

#ifdef __cplusplus
}
#endif
#endif  // ORE_SCRIBE_H
