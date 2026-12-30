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

typedef struct ore_scribe_model ore_scribe_model;
typedef struct ore_scribe       ore_scribe;
typedef struct ore_speaker      ore_speaker;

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
ore_scribe_model * ore_scribe_model_open(const char * path, const char ** error);
void               ore_scribe_model_close(ore_scribe_model * model);

// Weight formats carried by an "OREARLK1" Voice Lock sidecar.
enum {
    ORE_SCRIBE_LOCK_F32   = 0,  // 32-bit float (reference)
    ORE_SCRIBE_LOCK_F16   = 1,  // 16-bit IEEE float16
    ORE_SCRIBE_LOCK_Q8_0  = 2,  // 8-bit group-32 Q8_0 matrices + F16 FDDT
    ORE_SCRIBE_LOCK_Q4_Q8 = 3,  // 4-bit Q4_0 owner-only + 8-bit Q8_0 per-frame + F16 FDDT
};

// Queries whether `model` has a Voice Lock sidecar loaded, and its dtype (-1 if none).
int ore_scribe_model_has_lock(const ore_scribe_model * model);
int ore_scribe_model_lock_dtype(const ore_scribe_model * model);

// Explicitly loads and attaches an "OREARLK1" Voice Lock sidecar (from disk or
// memory) to `model`, validating its checksum, layer sizes and model tensor-table
// hash. Pass path == NULL (or bytes == NULL && size == 0) to detach any loaded
// lesson. Call between readings before sharing the model across threads.
ore_status ore_scribe_model_load_lock(ore_scribe_model * model, const char * path, const char ** error);
ore_status ore_scribe_load_lock(ore_scribe_model * model, const char * path, const char ** error);
ore_status ore_scribe_model_load_lock_memory(ore_scribe_model * model, const void * bytes, size_t size,
                                             const char ** error);

// Has the whole file in memory when it returns. A file the system has dropped
// is read from the disk; one that is still there costs a few milliseconds.
void ore_scribe_model_read_ahead(const ore_scribe_model * model);

// Whether the model writes a language, named as in ISO 639-1 ("en").
int ore_scribe_model_knows(const ore_scribe_model * model, const char * language);

// Whether it was taught to write clean as well; see ore_scribe_set_clean.
int ore_scribe_model_writes_clean(const ore_scribe_model * model);

// One reader. `threads` counts the caller, 0 picks a default. NULL when out of
// memory.
ore_scribe * ore_scribe_open(const ore_scribe_model * model, int threads);
void         ore_scribe_close(ore_scribe * scribe);

// Configures optional Voice Lock conditioning for subsequent readings on this
// reader (same contract as ore_ear_set_speaker_cond).
// - `emb256`: 256-float owner voice vector (L2-normalized internally). Passing
//   NULL, an all-zero vector, or T == 0 switches Voice Lock off so the next
//   reading is bit-identical to an untaught model while keeping the folded
//   owner cache across clear (freed by ore_scribe_trim()).
// - `fddt_4xT`: row-major [T][4] 80 ms features [sim_short, sim_long,
//   rel_energy, voiced] from ore_speaker_build_fddt_multi (copied internally
//   with voiced clamped to min(voiced, 1)). May be NULL when T == 0.
ore_status ore_scribe_set_speaker_cond(ore_scribe * scribe, const float * emb256, const float * fddt_4xT, int T);

// Pre-folds the owner voice vector into the attached Voice Lock sidecar and
// warms the Metal Lock & mel pipelines before a take begins (keeping the Lock
// off for subsequent plain runs until configured). Call once after opening or
// owner enrollment so take #1 pays zero cold fold/compile overhead at key-up.
ore_status ore_scribe_warm_lock(ore_scribe * scribe, const float * owner_emb);

// Opens an "ORMOUTH1" mouth-adapter sidecar (f32 or i8) and attaches it to
// `scribe`, checking CRC32, dimensions, model_table_sha256, and lock_sha256.
// Pass path == NULL to close and detach any loaded mouth file.
ore_status ore_scribe_open_mouth(ore_scribe * scribe, const char * path);

// Same as ore_scribe_open_mouth(), additionally validating an optional 32-byte
// `expected_eyes_sha256` (from ore_eyes_sha256) and returning a static error.
ore_status ore_scribe_open_mouth_ex(ore_scribe * scribe, const char * path,
                                    const uint8_t * expected_eyes_sha256, const char ** error);

// Same from an in-memory buffer; pass bytes == NULL && size == 0 to detach.
ore_status ore_scribe_open_mouth_memory(ore_scribe * scribe, const void * bytes, size_t size,
                                        const uint8_t * expected_eyes_sha256, const char ** error);

// Queries whether `scribe` has an "ORMOUTH1" sidecar attached, and copies its
// bound 32-byte `eyes_sha256` digest (returns 1 if loaded, 0 otherwise).
int ore_scribe_has_mouth(const ore_scribe * scribe);
// How many numbers a picture has to have for ore_scribe_set_mouth(), 0 without a file.
int ore_scribe_mouth_dim(const ore_scribe * scribe);
int ore_scribe_mouth_eyes_sha256(const ore_scribe * scribe, uint8_t out32[32]);

// Configures optional mouth features for subsequent readings on `scribe` (same
// contract as ore_scribe_set_speaker_cond; active only when Voice Lock is also
// active). `rows` is row-major [P][ore_scribe_mouth_dim()] picture features at 25 fps:
// 256 before the temporal blocks, or what a lip reader's encoder wrote (ore_lips_enc)
// where the file brings the step from there ("sees"); `seen` is [P] face-present flags (0/1). Pass P == 0 or
// NULL to switch the mouth off so readings match no-mouth bit-for-bit with zero
// extra steps. Resets any sample offset back to 0.
ore_status ore_scribe_set_mouth(ore_scribe * scribe, const float * rows, const uint8_t * seen, int P);

// Sets the starting sample offset `sample_offset` (>= 0) into the whole take
// when reading a cut piece while reusing whole-take mouth features set by
// ore_scribe_set_mouth(). Encoder step t reads mouth row
// floor((sample_offset + 1280*t + 640) / 1280). Default 0.
void ore_scribe_set_mouth_offset(ore_scribe * scribe, int sample_offset);

// Asked between the parts of a reading and between two pieces of a word;
// nonzero stops it and ore_scribe_run returns ORE_ERR_ABORTED. NULL removes it.
void ore_scribe_set_abort(ore_scribe * scribe, int (*callback)(void * user), void * user);
void ore_scribe_set_active_threads(ore_scribe * scribe, int threads);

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

// How the readings from now on are written. Without it every word stands as it was
// said, with "um" and what was said twice. Clean leaves those out and sets
// full stops and commas, as somebody would who writes for a reader. One piece in
// front of the text tells the network; the encoder's work is the same, so it may
// be decided between ore_scribe_encode_mel and ore_scribe_decode.
void ore_scribe_set_clean(ore_scribe * scribe, int enabled);

// When nonzero and the next reading finishes with empty text, decodes once more
// from the same encoder output while forbidding EOS, every special token, and
// the lone word-boundary mark ("▁", looked up by its id in the file) as the
// FIRST generated token only. Set only when the primary recognizer wrote at
// least one word (never on silence). Applies to one reading; 0 takes it back.
void ore_scribe_must_speak(ore_scribe * scribe, int enabled);

// Reads up to 35 seconds of mono 16 kHz samples in [-1, 1]; what is longer the
// caller cuts. `language` as above, or NULL when nobody knows it. A clip too
// short to hold a word gives ORE_OK and no text. So does one it can't stop
// writing about: a network of this kind can fall into repeating itself, and
// then nothing it wrote is worth having. The text of the reading before is gone
// either way.
ore_status ore_scribe_run(ore_scribe * scribe, const float * samples, int n_samples, const char * language);

// Same as ore_scribe_run(), but reuses a precomputed normalized [n_mels][n_frames]
// mel spectrogram (for example from ore_session_last_mel) instead of recomputing
// the STFT and filterbank. Falls back cleanly when n_mels != 128.
ore_status ore_scribe_run_mel(ore_scribe * scribe, const float * mel, int n_mels, int n_frames, int n_samples,
                              const char * language);

// Runs the full Voice-Locked helper chain in one call without stopping between
// stages: WeSpeaker plain 80 ms FDDT on `samples`, Scribe mel + subsampling +
// Voice-Locked Conformer encoder, and Scribe decoder. On Apple silicon Metal
// with a loaded Voice Lock sidecar and single-piece audio (<= 25 s), executes
// WeSpeaker -> plain FDDT -> Scribe mel -> encoder -> first decoder pass in ONE
// Metal command buffer sharing one GPU scratch pool.
// - `speaker`: open WeSpeaker handle (or NULL to run with Lock OFF).
// - `owner_emb`: 256-float owner voice vector (if NULL and `protos` is set,
//   defaults to `protos[0]`; if both are NULL/0, runs with Lock OFF).
// - `protos`/`handicaps`/`n_protos`: marks for plain FDDT (pass NULL/NULL/0
//   with `owner_emb != NULL` to use `owner_emb` as the single mark).
// - Respects `ore_scribe_expect`, `ore_scribe_set_clean`, `ore_scribe_must_speak`,
//   and `ore_scribe_set_abort`, clearing one-shot options on return.
ore_status ore_scribe_run_locked(ore_scribe * scribe, ore_speaker * speaker, const float * samples, int n_samples,
                                 const float * owner_emb, const float * protos, const float * handicaps, int n_protos,
                                 const char * language);

// The same without the decoder, for whoever has the sound before he knows what to
// expect: ore_scribe_decode() writes the words. `speaker` is in use until it
// returns, as in ore_scribe_run_locked().
ore_status ore_scribe_encode_locked(ore_scribe * scribe, ore_speaker * speaker, const float * samples, int n_samples,
                                    const float * owner_emb, const float * protos, const float * handicaps,
                                    int n_protos);

// Split encode / decode helpers so a coordinator can overlap Scribe's GPU
// encoder with Voice 5.1's CPU decoder, then pass Voice 5.1's text via
// ore_scribe_expect() before running Scribe's speculative GPU decoder.
ore_status ore_scribe_encode_mel(ore_scribe * scribe, const float * mel, int n_mels, int n_frames, int n_samples);
ore_status ore_scribe_decode(ore_scribe * scribe, const char * language);

// The first half of ore_scribe_run() for whoever has the sound before he knows
// what to expect: ore_scribe_decode() writes the words.
ore_status ore_scribe_encode(ore_scribe * scribe, const float * samples, int n_samples);

// The words with marks and capitals, separated by single spaces; "" before the
// first reading and after a failed one. Valid until the next call on `scribe`.
const char * ore_scribe_text(const ore_scribe * scribe);

// After a successful read, nonzero if the decoder reached its length
// limit without an end token and discarded the text. A complete reading
// may also be empty, even when the model emitted pieces. Like the text,
// this describes slot 0 after ore_scribe_ahead_finish_pair().
int ore_scribe_hit_limit(const ore_scribe * scribe);

// ---- what it thinks of somebody else's sentence ---------------------------------

// A sentence that another reader proposes for the sound heard last, in words
// between single spaces, and how likely this network finds it. Capitals and marks
// are only a guess of how it is written: of every word the likeliest way counts,
// as it came, small or with a capital, with or without one of , . ? ! before it.
typedef struct {
    const char * sentence;
    float *      chances;  // natural logarithm, one for each word that has letters
    int          most;     // room in `chances`
    char *       written;  // the sentence in its likeliest way; may be NULL
    size_t       room;     // bytes in `written`
    int          n_words;  // out: chances told, -1 for a sentence too long to judge
    float        end;      // out: how likely nothing follows, by a mark or without
} ore_scribe_opinion;

// Judges `n` sentences against the sound of the last successful reading, with the
// network's settings of now, and leaves ore_scribe_text() as it is. A word it can't
// write counts as -99. ORE_ERR_INVALID when no sound is there.
ore_status ore_scribe_judge(ore_scribe * scribe, const char * language, ore_scribe_opinion * opinions, int n);

// ---- optional top-K token logprob & uncertainty extraction ----------------------

enum { ORE_SCRIBE_TOPK = 5 };

// Per-emitted-token top-5 acoustic uncertainty captured strictly for final
// emitted pieces (never rejected speculative drafts, discarded retries,
// hit-limit discards, or EOS).
typedef struct {
    int32_t token_ids[ORE_SCRIBE_TOPK];  // top-5 token IDs sorted by descending logprob (-1 if absent)
    float   logprobs[ORE_SCRIBE_TOPK];   // log-softmax probabilities (<= 0, monotonic non-increasing)
    float   margin;                      // logprobs[0] - logprobs[1] (>= 0)
    float   entropy;                     // full-vocabulary Shannon entropy in nats (>= 0)
    float   piece_frame;                 // cross-attention aligned 80 ms encoder frame index
} ore_scribe_token_uncertainty;

// Attaches an optional caller-owned output buffer to receive per-emitted-token
// top-5 uncertainty on subsequent readings (`ore_scribe_run`, `ore_scribe_run_mel`,
// `ore_scribe_decode`, `ore_scribe_run_locked`, and `ore_scribe_ahead_*`).
// - Passing `out == NULL` (or `max_tokens <= 0`) disables extraction with zero
//   overhead and zero behavior change (the default).
// - When active, `*out_count` (if non-NULL) receives the number of emitted final
//   tokens written into `out[0 .. min(emitted, max_tokens))`.
// - Remains configured until cleared with `out == NULL`; callers must keep `out`
//   and `out_count` valid while any reading is in progress.
void ore_scribe_set_uncertainty_out(ore_scribe * scribe, ore_scribe_token_uncertainty * out, int max_tokens,
                                    int * out_count);

// Number of tokens in the Scribe decoder vocabulary (0 if model is NULL).
int ore_scribe_model_vocab_size(const ore_scribe_model * model);

// Writes the UTF-8 display text of Scribe token `id` (with SentencePiece U+2581
// expanded to ' ' and `<0xNN>` byte-fallback tokens decoded to their raw byte,
// NUL-terminated when `out != NULL && out_cap > 0`). Control/unknown tokens set
// `*out_is_special = 1` and copy their raw piece name. `*out_starts_word` is 1
// when a non-special piece begins with U+2581. Returns full byte length
// (excluding NUL), or -1 on invalid arguments.
int ore_scribe_model_piece_info(const ore_scribe_model * model, int id, char * out, size_t out_cap,
                                int * out_starts_word, int * out_is_special);

// Gives back what readings have taken for their work; the next one takes it
// again. The model stays mapped.
void ore_scribe_trim(ore_scribe * scribe);

// ---- incremental read-ahead encoder ---------------------------------------------
//
// Reads ahead while the key is held down and caches per-layer encoder state
// (attention keys/values, depthwise-convolution inputs and output rows). At
// key-up, only the last `recompute_sec` seconds of the fed prefix plus the new
// tail are computed again, while new queries attend over all cached and new
// keys/values at every layer. Works with Voice Lock ON and OFF (falls back
// safely to full encode when mouth rows are active until mouth read-ahead is wired).
//
// Pass ORE_SCRIBE_AHEAD_ALL (< 0 or >= 35.0f) to force whole-take encoding
// that gives bit-for-bit today's ore_scribe_encode / ore_scribe_run output.
#define ORE_SCRIBE_AHEAD_ALL (-1.0f)

enum { ORE_SCRIBE_AHEAD_SLOTS = 2 };

enum {
    ORE_SCRIBE_AHEAD_REUSED             = 0,  // reused cached prefix up to recompute boundary
    ORE_SCRIBE_AHEAD_FALLBACK_ALL       = 1,  // recompute_sec requested whole take ("all")
    ORE_SCRIBE_AHEAD_FALLBACK_NONE      = 2,  // no valid cached prefix (or take too short to reuse)
    ORE_SCRIBE_AHEAD_FALLBACK_PCM       = 3,  // prefix waveform changed (e.g. cleaned or different sound)
    ORE_SCRIBE_AHEAD_FALLBACK_GAIN      = 4,  // constant gain shift exceeded 3.0 dB survival threshold
    ORE_SCRIBE_AHEAD_FALLBACK_LOCK      = 5,  // Voice Lock mode, owner mark, or prefix likeness rows changed
    ORE_SCRIBE_AHEAD_FALLBACK_MEM       = 6,  // backend or cache unavailable
    ORE_SCRIBE_AHEAD_FALLBACK_MOUTH     = 7,  // mouth rows or face mask drifted beyond safe threshold
    ORE_SCRIBE_AHEAD_FALLBACK_TRUNCATED = 8,  // early-EOS guard detected missing tail speech and re-read all
};

typedef struct {
    int   fell_back;        // 1 if finish read the whole take, 0 if cache was reused
    int   fallback_reason;  // ORE_SCRIBE_AHEAD_* code above
    int   reused_frames;    // 80 ms encoder frames kept from feed (0 on fallback)
    int   computed_frames;  // 80 ms encoder frames computed in finish
    int   total_frames;     // total 80 ms frames of the finished take
    float gain_db;          // detected constant gain shift (dB) between fed prefix and whole take
} ore_scribe_ahead_info;

// Input descriptor for paired (2-slot) read-ahead feeding and finishing.
typedef struct {
    const float * samples;       // 16 kHz mono float32 audio
    int           n_samples;     // sample count
    int           changed_from;  // sample index from which audio may differ (< 0 if prefix unchanged)
    const float * owner_emb;     // 256-float owner vector, or NULL for Lock OFF
    const float * fddt_4xT;      // [fddt_T][4] plain FDDT rows, or NULL
    int           fddt_T;        // number of FDDT rows
} ore_scribe_ahead_input;

// Starts a new read-ahead take on slot 0, discarding any previous cached state on slot 0.
// `recompute_sec`: seconds of the fed prefix recomputed at finish (recommended
// 3.0f-4.0f; switch supports 0.5f, 1.0f, 2.0f, 3.0f, 4.0f, or ORE_SCRIBE_AHEAD_ALL).
ore_status ore_scribe_ahead_begin(ore_scribe * scribe, float recompute_sec);

// Multi-slot variants (slot = 0 or 1; slot 0 aliases the single-slot functions).
// Both slots share mapped weights and GPU scratch; each slot's compact Q8 Metal
// cache uses <= 60 MB even for 30 s takes.
ore_status ore_scribe_ahead_begin_slot(ore_scribe * scribe, int slot, float recompute_sec);

// Encodes the prefix recorded so far while the key is down and caches layer
// state for reuse at finish. `owner_emb` (256 floats) and `fddt_4xT` ([fddt_T][4]
// 80 ms rows) configure Voice Lock for this prefix (pass NULL/NULL/0 for Lock OFF).
// Polls ore_scribe_set_abort between short GPU command buffers (<= 8 ms abort).
ore_status ore_scribe_ahead_feed(ore_scribe * scribe, const float * samples, int n_samples,
                                 const float * owner_emb, const float * fddt_4xT, int fddt_T);
ore_status ore_scribe_ahead_feed_slot(ore_scribe * scribe, int slot, const float * samples, int n_samples,
                                      const float * owner_emb, const float * fddt_4xT, int fddt_T);

// Feeds BOTH slots 0 and 1 in one weight-shared Metal batch (or sequentially on CPU).
ore_status ore_scribe_ahead_feed_pair(ore_scribe * scribe,
                                      const ore_scribe_ahead_input * in0,
                                      const ore_scribe_ahead_input * in1);

// Finishes encoding the whole take without decoding (caller may then call
// ore_scribe_expect() and ore_scribe_decode()). `changed_from` is the sample
// index from which `samples` may differ from what was fed (< 0 or >= fed samples
// if unchanged up to the fed end). Survives constant whole-take gain shifts up
// to 3.0 dB and real part-only FDDT drift (constant energy shift up to 0.15,
// likeness drift up to 0.02); larger changes trigger a full exact encode.
ore_status ore_scribe_ahead_finish_encode(ore_scribe * scribe, const float * samples, int n_samples,
                                          int changed_from, const float * owner_emb,
                                          const float * fddt_4xT, int fddt_T);
ore_status ore_scribe_ahead_finish_encode_slot(ore_scribe * scribe, int slot, const float * samples, int n_samples,
                                               int changed_from, const float * owner_emb,
                                               const float * fddt_4xT, int fddt_T);

// Same as ore_scribe_ahead_finish_encode(), followed immediately by decoding
// in `language` (ISO 639-1 such as "en", or NULL for any language).
ore_status ore_scribe_ahead_finish(ore_scribe * scribe, const float * samples, int n_samples,
                                   int changed_from, const float * owner_emb,
                                   const float * fddt_4xT, int fddt_T, const char * language);
ore_status ore_scribe_ahead_finish_slot(ore_scribe * scribe, int slot, const float * samples, int n_samples,
                                        int changed_from, const float * owner_emb,
                                        const float * fddt_4xT, int fddt_T, const char * language);

// Finishes encoding BOTH slots 0 and 1 in ONE weight-shared Metal command buffer
// (reading the 48-layer encoder weights once for both slots, whether reusing
// read-ahead caches or encoding two short takes whole). Call
// ore_scribe_ahead_decode_slot(scribe, 0/1, language) afterwards to decode each
// slot (with optional ore_scribe_expect() before each).
ore_status ore_scribe_ahead_finish_pair_encode(ore_scribe * scribe,
                                               const ore_scribe_ahead_input * in0,
                                               const ore_scribe_ahead_input * in1);

// Decodes slot 0 or 1 after ore_scribe_ahead_finish_pair_encode().
ore_status ore_scribe_ahead_decode_slot(ore_scribe * scribe, int slot, const char * language);

// Finishes encoding BOTH slots in one weight-shared batch and decodes BOTH.
// Retrieve each slot's words with ore_scribe_ahead_slot_text(scribe, 0/1);
// ore_scribe_text(scribe) holds slot 0's text.
ore_status ore_scribe_ahead_finish_pair(ore_scribe * scribe,
                                        const ore_scribe_ahead_input * in0,
                                        const ore_scribe_ahead_input * in1,
                                        const char * language);
const char * ore_scribe_ahead_slot_text(const ore_scribe * scribe, int slot);

// Discards cached read-ahead state and releases the slot's cache buffers (<= 8 ms).
void ore_scribe_ahead_forget(ore_scribe * scribe);
void ore_scribe_ahead_forget_slot(ore_scribe * scribe, int slot);

// Reports whether the last finish call reused the cache or fell back, and why.
void ore_scribe_ahead_last(const ore_scribe * scribe, ore_scribe_ahead_info * out);
void ore_scribe_ahead_last_slot(const ore_scribe * scribe, int slot, ore_scribe_ahead_info * out);

typedef struct {
    double sound_ms;    // spectrum and front end
    double encoder_ms;
    double words_ms;
    int    pieces;      // written, the end not counted
    int    rounds;      // it took to write them
    int    graphics;    // 1 when the encoder ran on the graphics processor to the end
    double judge_ms;    // the last ore_scribe_judge() since then
    int    judge_rounds;
} ore_scribe_timings;

void ore_scribe_last_timings(const ore_scribe * scribe, ore_scribe_timings * out);

#ifdef __cplusplus
}
#endif
#endif  // ORE_SCRIBE_H
