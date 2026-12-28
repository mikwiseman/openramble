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

typedef struct ore_ear_model ore_ear_model;
typedef struct ore_ear       ore_ear;
typedef struct ore_vocab_entry ore_vocab_entry;

// One word of the last reading: UTF-8 text, start and end in seconds, and the
// certainty (0..1) of its weakest piece, matching `words` in ref/texts.json.
typedef struct {
    const char * text;
    float        begin;
    float        end;
    float        certainty;
} ore_ear_word;

#ifndef ORE_H
#include "ore.h"
#endif

#ifdef __cplusplus
extern "C" {
#endif


// Maps the file and checks every tensor the network needs. NULL when the file
// is missing, cut short, damaged in its tables or of another kind; `error` (may
// be NULL) then receives a short static description. Whether the weights are
// the published ones is the caller's to check, by the file's hash.
//
// Also checks for a Voice Lock sidecar (`<path>.orearlk` or, when `<path>` ends
// with `.gguf`, `<stem>.orearlk`) beside the model file. If absent, the model
// opens untaught with zero added memory. If present and damaged or for another
// model, opening fails with a description in `error`.
ore_ear_model * ore_ear_model_open(const char * path, const char ** error);
void            ore_ear_model_close(ore_ear_model * model);

// Weight formats carried by an "OREARLK1" Voice Lock sidecar.
enum {
    ORE_EAR_LOCK_F32   = 0,  // 32-bit float (reference)
    ORE_EAR_LOCK_F16   = 1,  // 16-bit IEEE float16
    ORE_EAR_LOCK_Q8_0  = 2,  // 8-bit group-32 Q8_0 matrices + F16 FDDT
    ORE_EAR_LOCK_Q4_Q8 = 3,  // 4-bit Q4_0 owner-only + 8-bit Q8_0 per-frame + F16 FDDT
};

// Queries whether `model` has a Voice Lock sidecar loaded, and its dtype (-1 if none).
int ore_ear_model_has_lock(const ore_ear_model * model);
int ore_ear_model_lock_dtype(const ore_ear_model * model);

// Explicitly loads and attaches an "OREARLK1" Voice Lock sidecar (from disk or
// memory) to `model`, validating its checksum, layer sizes and model tensor-table
// hash. Pass path == NULL (or bytes == NULL && size == 0) to detach any loaded
// lesson. Call between readings before sharing the model across threads.
ore_status ore_ear_model_load_lock(ore_ear_model * model, const char * path, const char ** error);
ore_status ore_ear_model_load_lock_memory(ore_ear_model * model, const void * bytes, size_t size, const char ** error);

// Has the whole file in memory when it returns. A file the system has dropped
// is read from the disk; one that is still there costs a few milliseconds.
void ore_ear_model_read_ahead(const ore_ear_model * model);

// One reader. `threads` counts the caller, 0 picks a default. On an Apple
// silicon Mac the encoder runs on the graphics processor, everywhere else on
// the processor. NULL when out of memory.
ore_ear * ore_ear_open(const ore_ear_model * model, int threads);
void      ore_ear_close(ore_ear * ear);

// Favour the person's spellings on subsequent readings. Single Russian and
// Latin words are copied. NULL or a nonpositive count clears the list.
// Phrases and unsupported spellings are skipped. The previous list survives
// allocation failure. Call between readings, including before opening a stream.
ore_status ore_ear_set_vocabulary_weighted(ore_ear * ear, const ore_vocab_entry * entries, int n);

// Configures optional Voice Lock conditioning for subsequent ore_ear_run()
// calls on this reader (follows ore_session_set_speaker_cond in ore.h).
// - `emb256`: 256-float owner voice vector (L2-normalized internally). Passing
//   NULL or an all-zero vector clears conditioning so the next reading is
//   bit-identical to an untaught model.
// - `fddt_4xT`: row-major [T][4] 80 ms features from ore_speaker_build_fddt
//   (copied into reusable reader storage). May be NULL when T == 0.
ore_status ore_ear_set_speaker_cond(ore_ear * ear, const float * emb256, const float * fddt_4xT, int T);

// Asked between the parts of a reading; nonzero stops it and ore_ear_run
// returns ORE_ERR_ABORTED. NULL removes it.
void ore_ear_set_abort(ore_ear * ear, int (*callback)(void * user), void * user);
void ore_ear_set_active_threads(ore_ear * ear, int threads);
void ore_ear_set_gpu_enabled(ore_ear * ear, int enabled);
int  ore_ear_uses_gpu(const ore_ear * ear);

// Reads up to a minute of mono 16 kHz samples in [-1, 1]; what is longer the
// caller cuts. A clip too short to hold a word gives ORE_OK and no text. The
// text of the reading before is gone either way.
ore_status ore_ear_run(ore_ear * ear, const float * samples, int n_samples);

// The words with marks and capitals, separated by single spaces; "" before the
// first reading and after a failed one. Valid until the next call on `ear`.
const char * ore_ear_text(const ore_ear * ear);

int ore_ear_word_count(const ore_ear * ear);
// Fills `out` and returns 1, or returns 0 when `index` is out of range.
int ore_ear_word_at(const ore_ear * ear, int index, ore_ear_word * out);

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
