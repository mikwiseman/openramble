// ore.h - OpenRamble's speech recognition engine.
//
// Runs NVIDIA Parakeet TDT models (FastConformer encoder, transducer decoder)
// from the GGUF files OpenRamble ships, on the CPU, on any 64-bit x86 or Arm
// processor. Plain C, no dependencies, no network, no files other than the
// model it is given.
//
//   ore_model *   m = ore_model_open("parakeet-ultra-Q4_K_M.gguf", NULL);
//   ore_session * s = ore_session_open(m, 0);
//   if (ore_run(s, samples, n_samples) == ORE_OK) puts(ore_text(s));
//   ore_session_close(s);
//   ore_model_close(m);
//
// A model may be shared by any number of sessions on any threads. A session
// is used by one thread at a time.
#ifndef ORE_H
#define ORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ore_model   ore_model;
typedef struct ore_session ore_session;

typedef enum {
    ORE_OK          = 0,
    ORE_ERR_INVALID = 1,  // a NULL argument, or a clip the model cannot take
    ORE_ERR_MEMORY  = 2,
    ORE_ERR_ABORTED = 3,  // the abort callback returned nonzero
} ore_status;

// The version of this library, for example "0.1.0".
const char * ore_version(void);

// Opens a model file. The file is memory-mapped and must stay in place,
// unchanged, until the model is closed. Returns NULL on failure; `error`, when
// not NULL, then receives a short description that stays valid forever.
ore_model * ore_model_open(const char * path, const char ** error);
// The same for a model file that is already in memory, where there are no files
// to map: a browser. The bytes stay the caller's and must stay in place,
// unchanged, until the model is closed.
ore_model * ore_model_open_memory(const void * bytes, size_t size, const char ** error);
void        ore_model_close(ore_model * model);
// Reads the whole model file into memory, as fast as the disk gives it, and
// returns when it is there. Opening a model only maps the file, so without this
// the first recognition after a start, or after the system took the memory for
// something else, waits for the disk. Call it from a thread of its own when a
// person begins to speak: a file that is in memory costs a few milliseconds.
// May run beside recognitions; the model must stay open until it returns.
void        ore_model_read_ahead(const ore_model * model);

// Opens a session. `threads` is the number of threads one recognition may
// use; 0 picks a default for this machine. Returns NULL when out of memory.
ore_session * ore_session_open(const ore_model * model, int threads);
void          ore_session_close(ore_session * session);

// Words and names to favour, as they should be written. The strings are
// copied. Passing NULL or 0 clears the list.
ore_status ore_session_set_vocabulary(ore_session * session, const char * const * terms, int n_terms);

// What a person's dictionary looks for in the finished text: a word or a phrase as it
// comes out, and the way they want it written. With `takes_endings` a Russian one is
// looked for with its case endings too.
typedef struct ore_taught_form {
    const char * text;
    int          takes_endings;
} ore_taught_form;

// Every form of the person's own dictionary, so that their entries still find them:
// whoever taught "клод" for "Claude" would get "cloud" from ore_session_set_spelling()
// otherwise. A place that holds a form keeps its words and letters as they were heard,
// in every step that would put others there or take some away, and gets no mark
// inside. The rest of the clip is what it is without them. The strings are copied, NULL
// or empty ones are skipped, and a list takes the place of the one before it. NULL and
// 0 clear it. After ORE_ERR_MEMORY the list from before is still there.
ore_status ore_session_set_taught(ore_session * session, const ore_taught_form * forms, int n);

// 1 where the caller has cut the next clips out of a longer recording whose text it puts
// together again: before them, after them. A taught phrase may lie across a cut, so the
// part of one that a clip begins or ends with there stays as well. 0 and 0 by default.
void ore_session_set_cut(ore_session * session, int before, int after);

// The languages the person writes in, as their keyboards say: "en", "ru-RU".
// One to four words that came out as no language spells, or in a-z when one of
// theirs has another alphabet, are read again in their letters, and that
// reading stays when it is nearly as likely. More words are not touched, nor is
// a word of another language with the same alphabet. With Polish, Czech, Slovak,
// Slovenian or Croatian in the list, a-z stays a-z. NULL or 0 clears the list.
// A language the engine has no letters for turns this off, because its speaker
// would be read as somebody else.
ore_status ore_session_set_languages(ore_session * session, const char * const * codes, int n);

// Returns 1 when the loaded model carries native Target-Speaker conditioning
// weights (global 256-d owner FiLM and/or 80 ms FDDT), or 0 for legacy models.
int ore_model_has_speaker_cond(const ore_model * model);

// Returns 1 when post-hoc Voice Lock filtering should run for `model`
// (Voice Lock is enabled and `model` is loaded without native Target-Speaker
// conditioning), or 0 otherwise.
int ore_speaker_use_post_filter(const ore_model * model, int voice_lock_enabled);

// Configures optional Target-Speaker FastConformer conditioning (global 256-d
// WeSpeaker owner FiLM + 80 ms frame-aligned 4-d FDDT features) for subsequent
// ore_run() calls on this session.
//
// - `emb256`: 256-float owner embedding (L2-normalized internally). Passing
//   NULL (or an all-zero vector) clears conditioning (`has_owner = 0`) so
//   conditioned models produce bit-identical output to unconditioned runs.
// - `fddt_4xT`: row-major `[T][4]` 80 ms features from `ore_speaker_build_fddt`
//   (copied by the session). May be NULL when `T == 0` for FiLM-only runs.
// - Returns 0 (`ORE_OK`) on success, or a nonzero `ore_status` error code.
int ore_session_set_speaker_cond(ore_session * s, const float * emb256, const float * fddt_4xT, int T);

// Sets the transducer decoder beam width: 1 selects greedy decoding (default),
// values 2..8 run frame-synchronous TDT beam search with alignment merging.
void ore_session_set_beam_width(ore_session * session, int width);

// Sets an additive blank-logit penalty (subtracted from the blank logit before
// token selection in both greedy and beam decoding; default 0.0f). Positive
// values gently discourage blank deletions in noisy speech; clamped to [-4, 4].
void ore_session_set_blank_bias(ore_session * session, float bias);

// Sets an additive per-token reward for TDT beam search (nats per emitted
// token; default 0.0f). Positive values favor longer hypotheses over blank
// paths; clamped to [-2, 2]. Ignored in greedy mode (beam width == 1).
void ore_session_set_token_reward(ore_session * session, float reward);

// English that comes out without commas, full stops and capitals gets them from
// one more look at the same frames; the words stay as they are. A lone letter
// that nobody said by its name ("so s we can") is taken out before. A sentence
// that asks by its sound gets its question mark, in every language but Greek
// (Voice 5.1). On by default. 0 leaves the text as the model wrote it, which is
// for measuring.
void ore_session_set_marks(ore_session * session, int enabled);

// English words in a Russian text come out in the letters people type them in:
// "digital" and not "диджитал", but "деплой" and not "deploy". `table` says how
// often people type a spelling (LocalASR/Resources/spelling.bin). It is not copied and
// has to outlive the session. Returns 1, or 0 when it is no such table, and
// then, or with NULL, words stay as the model wrote them. Off by default.
int ore_session_set_spelling(ore_session * session, const void * table, size_t size);

// Leaves out the words an editor would cross out because they only came out
// while the next thought loaded: a filler "like", a repeat, a start that was
// given up. Told from the sound, so "I like it" stays. "Uh" and "um" stay too, for
// the caller's text rules. Only for the voice it was made for; with any other
// model nothing changes. Off by default.
void ore_session_set_crossing_out(ore_session * session, int enabled);

// A clip that the model was not sure of is heard once more, 7% slower,
// and the surer text is kept. `extra_ms` is how much longer a person may
// wait for the words, judged by the first listen, so slow devices leave it out. 0
// (the default) never listens again, and a negative value sets no limit. For clips
// of one segment.
void ore_session_set_listening_again(ore_session * session, int extra_ms);

// `callback` is asked with the text of the first listen before a clip is heard
// again, and then without a text again and again while it is: as soon as the
// answer is nonzero, what is written so far stands. During the first of these
// calls the words and tokens of the first listen can be read as after ore_run.
// Pass NULL to remove it.
void ore_session_set_enough(ore_session * session, int (*callback)(const char * text, void * user), void * user);

// 0 before a run says that nobody waits for its words yet, because the person still
// speaks. Listening again may then take a quarter of the clip's length. 1 (the
// default), also from the abort callback of that run, says that somebody waits from
// now on: `extra_ms` counts from there, and a listen that needs more is given up.
void ore_session_set_awaited(ore_session * session, int awaited);

// `callback` is asked between steps of a recognition; a nonzero answer stops
// it and ore_run returns ORE_ERR_ABORTED. Pass NULL to remove it.
void ore_session_set_abort(ore_session * session, int (*callback)(void * user), void * user);

// Enables or disables GPU (Metal) execution for this session.
// On Apple platforms with Metal, GPU execution starts enabled and can be
// toggled dynamically (for example, disabled while an iOS app is in the
// background, where iOS forbids GPU work). Thread-safe: may be called from any
// thread, including while ore_run is in flight, to stop submitting new GPU
// work and fall back to CPU. Ignored when Metal is unavailable.
void ore_session_set_gpu_enabled(ore_session * session, int enabled);

// Submits a tiny non-blocking single-threadgroup Metal pulse on the session's
// command queue to keep the macOS IOGPU power domain awake while a dictation
// take is actively recording. Thread-safe no-op when Metal is unavailable,
// disabled, or a recognition is already in flight.
void ore_session_wake_gpu(ore_session * session);

// Submits a non-blocking Metal compute ramp on the session's command queue at
// key-up so the Apple Silicon GPU lifts to peak P-state during microphone
// stop/drain before ore_run() begins. Thread-safe no-op when Metal is
// unavailable, disabled, or a recognition is already in flight.
void ore_session_prewarm_gpu(ore_session * session);

// Caps the number of CPU threads (including the caller) that subsequent CPU
// stages may use, clamped to the session's pool size; 0 restores the pool's
// full size. Call between runs (for example, to step down under iOS Low Power
// Mode or high thermal state).
void ore_session_set_active_threads(ore_session * session, int threads);

// Builds the tables that recognition on the processor keeps from run to run.
// Without it the first run builds them, and again the first longer one: a person
// waits for that. They take about 38 MB. Call between runs, on a thread where
// nobody waits; does nothing once they are there. Results stay the same.
void ore_session_prepare(ore_session * session);

// Releases temporary encoder, decoder, and GPU scratch buffers plus cached
// positional projections while keeping the mapped model, compiled pipelines,
// and taught vocabulary ready for the next run. Call between runs (for example,
// on iOS backgrounding or memory warnings).
void ore_session_trim(ore_session * session);

// Recognizes one clip: mono, 16 kHz, samples in [-1, 1]. The result replaces
// the session's previous one. A clip too short to hold speech gives ORE_OK and
// empty text.
//
// A clip longer than the model's segment limit (30 s for Parakeet Ultra) is
// cut at pauses with the model's own speech detector and recognized piece by
// piece, as the model's reference implementation does. A model without that
// detector takes clips of at most two minutes; longer ones give
// ORE_ERR_INVALID.
ore_status ore_run(ore_session * session, const float * samples, int n_samples);

// Incremental sound-feature read-ahead: call while the person is still speaking
// with the audio recorded so far (or incrementally per chunk via
// ore_session_feed_chunk) so FFT/mel work happens before key-up. The following
// ore_run() verifies the fed audio and finishes only the uncomputed tail,
// producing the exact same mel features (or transparently computing exact batch
// mel if the key-up buffer was gain-scaled or belongs to another clip).
ore_status ore_session_feed_audio(ore_session * session, const float * samples, int n_samples);
ore_status ore_session_feed_chunk(ore_session * session, const float * chunk, int n_chunk);

// Returns the [n_mels][n_frames] normalized mel spectrogram from the last
// single-segment ore_run() so a second model with matching frontend settings
// (such as ore_scribe) can reuse it without recomputing sound features.
// Valid until the next ore_run() or ore_session_trim(); NULL if unavailable.
const float * ore_session_last_mel(const ore_session * session, int * out_n_mels, int * out_n_frames,
                                   int * out_n_samples);

// Split encode / decode helpers so a team coordinator can run Voice 5.1's CPU
// TDT decoder concurrently with a second model's GPU encoder.
void       ore_session_reset_mel(ore_session * session);
ore_status ore_session_encode_only(ore_session * session, const float * samples, int n_samples);
ore_status ore_session_decode_loaded(ore_session * session);
ore_status ore_session_listen_again_loaded(ore_session * session, const float * samples, int n_samples,
                                           double first_ms);

// Whether the model carries a built-in neural speech-detection (VAD) head.
int ore_model_has_vad(const ore_model * model);

// The model's calibrated per-frame speech probability threshold (0..1),
// or 0.0f when the model has no speech-detection head.
float ore_model_vad_threshold(const ore_model * model);

// Samples per VAD output frame (8 * mel hop length, 1280 = 80 ms at 16 kHz),
// or 0 when the model has no speech-detection head.
int ore_model_vad_frame_samples(const ore_model * model);

// Runs the model's lightweight neural speech-detection head (mel + subsampling
// + small 2-layer head; skips Conformer blocks and decoder) on mono 16 kHz
// samples in [-1, 1] of any length, without waiting for long-form (> 30 s) mode.
//
// Writes up to `max_frames` per-frame speech probabilities (0..1) into
// `out_probs` (when non-NULL) and stores the total valid frame count in
// `*out_n_frames` (when non-NULL). Preserves the session's last ore_run()
// transcript, words, tokens, and timings.
//
// A clip too short to form 3 mel frames returns ORE_OK with 0 frames.
// Returns ORE_ERR_INVALID if `session` is NULL, `n_samples < 0`, `max_frames < 0`,
// `samples` is NULL with `n_samples > 0`, or the model has no VAD head.
ore_status ore_session_vad_probs(
    ore_session * session,
    const float * samples,
    int           n_samples,
    float *       out_probs,
    int           max_frames,
    int *         out_n_frames);

// The result of the last ore_run. Strings are UTF-8 and stay valid until the
// next ore_run on the session or until it is closed.
const char * ore_text(const ore_session * session);

typedef struct {
    const char * text;
    int64_t      t0_ms;  // start and end within the clip
    int64_t      t1_ms;
} ore_word;

int ore_word_count(const ore_session * session);
// Fills `out` and returns 1, or returns 0 when `index` is out of range.
int ore_word_at(const ore_session * session, int index, ore_word * out);

typedef struct {
    int32_t      id;
    float        confidence;  // 0..1
    int64_t      t0_ms;
    int64_t      t1_ms;
    const char * text;
} ore_token;

int ore_token_count(const ore_session * session);
int ore_token_at(const ore_session * session, int index, ore_token * out);

// Forced-aligns `text` against the encoder frames of the last single-segment
// ore_run() covering [t0_ms, t1_ms] and writes its length-normalized acoustic
// log-likelihood (per encoder frame, <= 0, higher is better) to `out_score`.
// Returns ORE_OK on success, ORE_ERR_INVALID when no single-segment encoder
// projection is cached, the span is empty, or `text` cannot be tokenized.
ore_status ore_score_span(ore_session * session, const char * text, int64_t t0_ms, int64_t t1_ms, float * out_score);

// How likely a whole text is in frames kept from an earlier run, as
// ore_session_joint_enc() gave them: the natural logarithm of the chance, summed
// over all ways the text can lie in the sound, not divided by anything. "" asks
// how likely it is that nobody spoke. Any session of the model may be asked, and
// what it remembers of its own last run stays.
ore_status ore_score_frames(ore_session * session, const float * frames, int n_frames, const char * text,
                            float * out_total);

// ---- transducer inner steps (encoder projection, predictor, joint) ----------
//
// Official read-only access to the transducer's inner steps after a single-
// segment `ore_run()` (for example, external n-best beam search or audiovisual
// lattice joining). Calling these functions never alters the session's last
// recognition result or cached encoder projection.

typedef struct {
    int32_t pred_hidden;    // LSTM hidden size H (state has 2 * pred_layers * pred_hidden floats)
    int32_t pred_layers;    // LSTM layers L
    int32_t joint_hidden;   // joint input width J (e.g. 640)
    int32_t joint_n;        // joint output width (n_tokens + n_durations)
    int32_t n_tokens;       // token classes including blank
    int32_t blank_id;       // blank token index
    int32_t n_durations;    // TDT duration classes (<= 16)
    int32_t durations[16];  // frame skips per duration class
} ore_joint_info;

// Fills `out` with the model's transducer predictor/joint geometry.
ore_status ore_model_joint_info(const ore_model * model, ore_joint_info * out);

// Writes the UTF-8 display text of token `id` (with SentencePiece U+2581
// expanded to ' ', NUL-terminated) into `out` when `out != NULL && out_cap > 0`.
// Optional flags `*out_starts_word` and `*out_is_special` receive 0 or 1.
// Returns the full byte length (excluding NUL), or -1 on invalid arguments.
int ore_model_piece_info(
    const ore_model * model,
    int               id,
    char *            out,
    size_t            out_cap,
    int *             out_starts_word,
    int *             out_is_special);

// Concatenates non-special tokens `ids[0..n_ids)` into UTF-8 text (NUL-
// terminated when `out != NULL && out_cap > 0`). Returns the full byte length
// (excluding NUL), or -1 on invalid arguments.
int ore_model_decode_tokens(
    const ore_model * model,
    const int32_t *   ids,
    int               n_ids,
    char *            out,
    size_t            out_cap);

// Number of 80 ms encoder frames cached from the last single-segment
// `ore_run()`, or 0 when unavailable (before a run, after trim, or after a
// multi-segment or cropped recovery pass).
int ore_session_joint_frames(const ore_session * session);

// How much of the clip one of those frames covers, in milliseconds: 80, and less
// when the text came from the slowed listen (see `ore_session_set_listening_again`).
// 0 when there are no frames.
double ore_session_joint_frame_ms(const ore_session * session);

// Pointer to the cached `[frames][joint_hidden]` encoder-to-joint projection
// from the last single-segment `ore_run()`, carrying Target-Speaker (Voice
// Lock) conditioning whenever `ore_session_set_speaker_cond` was active for
// that pass. Valid until the next `ore_run()`, `ore_session_trim()`, or
// `ore_session_close()`. Returns NULL when unavailable.
const float * ore_session_joint_enc(const ore_session * session);

// Returns 1 if the cached joint projection came from a pass with Target-
// Speaker (Voice Lock) conditioning enabled, or 0 otherwise.
int ore_session_joint_has_speaker_cond(const ore_session * session);

// ---- optional zero-cost-when-off encoder layer taps (1 or 2 taps) -----------
//
// Retains the [T][dim] float32 output of 1 or 2 chosen encoder representations
// from the last single-segment ore_run() without running the encoder a second
// time. Off by default (0 taps / ORE_ENC_TAP_OFF): zero allocations and zero copies.

#define ORE_ENC_TAP_MAX 2

enum {
    ORE_ENC_TAP_OFF   = -3,  // disabled (default)
    ORE_ENC_TAP_JOINT = -2,  // transducer joint.enc projection [T][joint_hidden]
    ORE_ENC_TAP_FINAL = -1,  // final encoder block output [T][d_model]
    // >= 0: encoder block index l (0 .. n_layers - 1) after block l's norm_out [T][d_model]
};

ore_status    ore_session_set_enc_taps(ore_session * session, const int * layers, int n_taps);
int           ore_session_enc_tap_count(const ore_session * session);
const float * ore_session_enc_tap_at(const ore_session * session, int tap_index, int * out_frames, int * out_dim);

// Single-tap convenience wrappers around ore_session_set_enc_taps / ore_session_enc_tap_at.
ore_status    ore_session_set_enc_tap(ore_session * session, int layer);
const float * ore_session_enc_tap(const ore_session * session, int * out_frames, int * out_dim);

// Runs one step of the transducer LSTM predictor without altering the
// session's last recognition result or cached encoder projection.
// - `prev_state`: `[2 * pred_layers * pred_hidden]` floats, or NULL for the
//   all-zero initial state.
// - `last_token`: previous emitted token id (`0 <= id < n_tokens`), or `< 0`
//   for start-of-sequence.
// - `next_state`: `[2 * pred_layers * pred_hidden]` output floats.
// - `pred_out`: `[joint_hidden]` output floats (`joint.pred` projection).
ore_status ore_session_pred_step(
    ore_session * session,
    const float * prev_state,
    int           last_token,
    float *       next_state,
    float *       pred_out);

// Evaluates the transducer joint network on one encoder projection frame
// `enc_frame` (`[joint_hidden]`) against `n_pred` predictor projections
// `pred_proj` (`[n_pred][joint_hidden]`):
//   logits_out[p][o] = (out_w * ReLU(enc_frame + pred_proj[p]))[o] + out_b[o]
// Writes `[n_pred][joint_n]` raw logits to `logits_out`. Does not alter the
// session's last recognition result or cached encoder projection.
ore_status ore_session_joint_eval(
    ore_session * session,
    const float * enc_frame,
    const float * pred_proj,
    int           n_pred,
    float *       logits_out);

// How long each stage of the last ore_run took, in milliseconds.
typedef struct {
    double mel_ms;
    double encode_ms;
    double decode_ms;
} ore_timings;
void ore_last_timings(const ore_session * session, ore_timings * out);

// The instruction set the session computes with ("neon", "avx2", "generic")
// and its thread count, for logs and reports.
const char * ore_session_kernels(const ore_session * session);

// The kernel set a session opened on this processor will use, known without
// opening a model: "avx512", "avx512+avx2", "avxvnni", "avx2" or "neon" for
// the fast ones, "sse" or "generic" for a processor that has none of them.
const char * ore_processor_kernels(void);
int          ore_session_threads(const ore_session * session);

// One-time startup throughput measurement (~1 second) for sizing the optional
// desktop chain on slow computers. Runs the three actual optional-chain GEMM
// kernels (WeSep INT8 cleaner `q8_gemm`, Cohere Scribe `gemm_q3k`, GigaAM
// Russian `gemm_q80`) through the active runtime kernel table and thread pool
// without disk I/O or loaded models. Intended to run once at first start and
// be persisted; never called during a dictation take.
typedef struct {
    const char * kernels;       // active kernel table name
    int          logical_cpus;  // ore_cpu_count()
    int          threads;       // worker threads used by the probe
    double       cleaner_gops;  // peak window INT8 ops/s (billions) on WeSep-shaped `q8_gemm`
    double       english_gops;  // peak window Q3_K ops/s (billions) on Scribe-shaped `gemm_q3k`
    double       russian_gops;  // peak window Q8_0 ops/s (billions) on GigaAM-shaped `gemm_q80`
    double       elapsed_ms;    // total wall clock time spent in the probe (ms)
} ore_speed_probe;

// Measures machine throughput. `threads <= 0` uses min(logical_cpus, 8).
// `target_ms <= 0` defaults to 1000 ms (clamped to [90, 2000]).
ore_status ore_probe_speed(int threads, int target_ms, ore_speed_probe * out);

#ifdef __cplusplus
}
#endif

#include "ore_addon.h"
#include "ore_cleaner.h"
#include "ore_dsp.h"
#include "ore_ear.h"
#include "ore_eyes.h"
#include "ore_guard.h"
#include "ore_heads.h"
#include "ore_hints.h"
#include "ore_keeper.h"
#include "ore_lid.h"
#include "ore_lips.h"
#include "ore_lm.h"
#include "ore_mine.h"
#include "ore_mics.h"
#include "ore_mouth.h"
#include "ore_scribe.h"
#include "ore_seat.h"
#include "ore_second_stream.h"
#include "ore_speaker.h"
#include "ore_stream.h"
#include "ore_sync.h"
#include "ore_sync_offset.h"
#include "ore_team.h"
#include "ore_tracks.h"
#include "ore_trie.h"
#include "ore_whisper_owner.h"

#endif  // ORE_H
