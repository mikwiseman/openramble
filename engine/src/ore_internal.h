// ore_internal.h - the model and session as the engine's own files see them.
#ifndef ORE_INTERNAL_H
#define ORE_INTERNAL_H

#include "ore_addon_internal.h"
#include "ore_cleaner.h"
#include "ore_gguf.h"
#include "ore_kernels.h"
#include "ore_mel.h"
#include "ore_metal.h"
#include "ore_threads.h"

#include <stdlib.h>

#define ORE_MAX_THREADS 64
#define ORE_MAX_DURATIONS 16
#ifndef ORE_ENC_TAP_MAX
#define ORE_ENC_TAP_MAX 2
#endif

typedef struct {
    ore_tensor norm_ff1_w, norm_ff1_b, ff1_l1, ff1_l2;
    ore_tensor norm_attn_w, norm_attn_b, att_q, att_k, att_v, att_out, att_pos, pos_u, pos_v;
    ore_tensor norm_conv_w, norm_conv_b, pw1, pw2;
    ore_tensor norm_ff2_w, norm_ff2_b, ff2_l1, ff2_l2;
    ore_tensor norm_out_w, norm_out_b;
    float *    bn_scale;  // batch norm folded into one multiply and one add
    float *    bn_bias;
    float *    dw_t;      // depthwise kernel, [tap][channel]
    // Optional encoder linear biases (F32; NULL when enc_use_bias == 0 or absent).
    float *    ff1_l1_b;
    float *    ff1_l2_b;
    float *    att_q_b;
    float *    att_k_b;
    float *    att_v_b;
    float *    att_out_b;
    float *    att_pos_b;
    float *    pw1_b;
    float *    pw2_b;
    float *    ff2_l1_b;
    float *    ff2_l2_b;
    // Optional Target-Speaker FiLM & 80 ms FDDT conditioning weights (F32).
    int        has_spk_film;
    int        has_spk_fddt;
    float *    spk_film_w1;  // [film_rank][film_dim]
    float *    spk_film_b1;  // [film_rank]
    float *    spk_film_w2;  // [2 * d_model][film_rank]
    float *    spk_film_b2;  // [2 * d_model]
    float *    spk_fddt_w;   // [2 * d_model][fddt_dim]
    float *    spk_fddt_b;   // [2 * d_model]
} ore_block;

// Per-token script class for dynamic `.orlm` language gating (computed once at
// model open from UTF-8 piece bytes).
enum {
    ORE_SCRIPT_NEUTRAL      = 0,  // whitespace ▁, digits, punctuation, specials
    ORE_SCRIPT_LATIN_ASCII  = 1,  // pure [A-Za-z]
    ORE_SCRIPT_CYR_RU       = 2,  // Russian Cyrillic А-Яа-яЁё
    ORE_SCRIPT_GREEK        = 3,  // Greek Α-Ωα-ω (incl. tonos / final sigma)
    ORE_SCRIPT_OTHER_NON_LM = 4,  // non-EN Latin diacritics, UK/BE/SR Cyrillic, other scripts
};

typedef struct {
    int          n_tokens;      // vocabulary size including blank
    const char ** piece;        // into the model file, not NUL-terminated
    uint32_t *   piece_len;
    float *      score;
    uint8_t *    type;          // 1 normal, 2 unknown, 3 control, ...
    uint8_t *    tok_script;    // [n_tokens] ORE_SCRIPT_* class for dynamic LM gating
    int          unk_id;
    // lookup for encoding terms: pieces sorted by bytes
    int *        sorted;
} ore_vocab;

// One row of weights that says something about a word: over its frames after
// joint.enc for ore_cross_out, over the hidden layer of the joint network at its
// end for ore_hear_questions.
typedef struct {
    const int8_t * weight;  // [joint_hidden]
    float          scale, bias;
    float          sure;    // above it the answer is yes
} ore_word_row;

// A decoder matrix: zero-copy Q8_0 in the mapped model file when available
// (4x smaller, fits in cache, zero load copy), else expanded FP32.
typedef struct {
    const uint8_t * q80;
    float *         f32;
} ore_dec_mat;

// The alphabet a piece is written in, for `ore_session.letters`. A piece without
// letters has none of these bits.
enum {
    ORE_LETTERS_LATIN    = 1,
    ORE_LETTERS_CYRILLIC = 2,
    ORE_LETTERS_GREEK    = 4,
    ORE_LETTERS_FOREIGN  = 128,  // it has a letter that none of the person's languages uses
};

typedef struct {
    int             layer_idx;
    float           scale;
    size_t          data_off;    // byte offset from base (64-byte aligned)
    const uint8_t * data;        // start of layer blob
    const float *   row_scales;  // ORE_HINT_I8 only: [d_model], else NULL
    const uint8_t * weights;     // F16 / Q8_0 / int8 weight matrix [d_model][hint_dim]
} ore_hint_layer;

struct ore_hints {
    const uint8_t * base;
    size_t          size;
    int             is_mmap;
    void *          win_file;
    void *          win_mapping;
    uint32_t        flags;
    int             d_model;
    int             hint_dim;
    int             n_layers;
    int             dtype;
    size_t          data_start;
    size_t          scale_bytes;
    size_t          layer_bytes;
    size_t          layer_stride;
    ore_hint_layer  layers[64];
    int8_t          layer_to_k[64];  // encoder layer -> index in layers[], or -1
};

struct ore_model {
    ore_gguf * g;
    // encoder
    int         n_layers, d_model, n_heads, d_ff, conv_kernel, n_mels, sub_ch;
    int         enc_use_bias;    // 1: optional encoder linear .bias tensors enabled
    int         length_masking;  // 1: valid lengths count from the samples (Parakeet Ultra)
    int         att_band;        // frames attention reaches each way; 0 = the whole clip
    // Optional Target-Speaker FastConformer conditioning metadata.
    int         ts_has_film, ts_film_dim, ts_film_rank;
    int         ts_has_fddt, ts_fddt_dim;
    ore_mel     mel;
    ore_tensor  c0w, c0b, c2b, c3w, c3b, c5b, c6w, c6b, pre_out_w, pre_out_b;
    float *     c2_t;  // depthwise 3x3 kernels, [tap][channel]
    float *     c5_t;
    ore_block * blocks;
    // decoder
    int         pred_hidden, pred_layers, joint_hidden, joint_n, n_token_cls, blank_id;
    int         n_dur, durations[ORE_MAX_DURATIONS], max_symbols, global_budget;
    ore_dec_mat embed;          // [n_token_cls][pred_hidden]
    ore_dec_mat lstm_wx[8];     // [layers][4H][H]
    ore_dec_mat lstm_wh[8];
    float *     lstm_b;         // [layers][4H]
    ore_tensor  enc_w_tensor;   // mapped joint.enc.weight (used directly by Metal)
    ore_tensor  enc_b_tensor;
    float *     enc_w;          // [joint_hidden][d_model] (lazy CPU fallback; NULL when unused or F32-mapped)
    float *     enc_b;
    ore_dec_mat pred_w;         // [joint_hidden][pred_hidden]
    float *     pred_b;
    ore_dec_mat out_w;          // [joint_n][joint_hidden]
    float *     out_b;
    ore_vocab   vocab;
    // Rows for one voice, NULL with every other model.
    const ore_word_row * not_meant;          // the word was not meant, for English
    const ore_word_row * not_meant_russian;
    const ore_word_row * asks;               // a question ends with the word
    // The speech-detection head and the long-audio settings (Parakeet Ultra).
    int     has_vad, vad_hidden, vad_kernel;
    const float * vad_proj_w;  // [H][d_model], in the model file
    const float * vad_proj_b;
    const float * vad_ctx_w;   // [H][H * K]
    const float * vad_ctx_b;
    const float * vad_out_w;   // [H]
    float   vad_out_b;
    float   vad_threshold;
    double  vad_min_speech, vad_min_gap;          // seconds
    double  seg_max, seg_min, seg_min_pause, seg_scan_block;
    // Decoder architecture (ORE_DECODER_*) & optional zero-copy GGUF side heads.
    int           decoder_arch;
    uint32_t      side_head_mask;  // ORE_HEAD_EOT | ORE_HEAD_AFFECT | ORE_HEAD_BURSTS | ORE_HEAD_SPEAKER
    const float * eot_w;           // [d_model]
    const float * eot_b;           // [1]
    const float * affect_w;        // [2][d_model]
    const float * affect_b;        // [2]
    const float * burst_w;         // [3][d_model]
    const float * burst_b;         // [3]
    const float * spk_head_w;      // [256][d_model]
    const float * spk_head_b;      // [256]
    // Optional encoder hints ("ORHINT01"), read beside the model file or loaded explicitly.
    struct ore_hints * hints;
    // Optional low-rank add-on ("ORLORA01"), read beside the model file or loaded explicitly.
    ore_addon *        addon;
    uint64_t           addon_gen;
#if ORE_HAS_METAL
    ore_metal_model * metal;
    int               metal_failed;
#endif
};

// A growable, 64-byte aligned buffer of floats.
typedef struct {
    float * p;
    size_t  cap;
} ore_buf;

ORE_INLINE float * ore_buf_need(ore_buf * b, size_t n) {
    if (n > b->cap) {
        ore_free(b->p);
        b->p   = (float *) ore_alloc(n * sizeof(float));
        b->cap = b->p ? n : 0;
    }
    return b->p;
}

// One vector as int8, with a scale for every 32 columns (ore_decoder.c).
void ore_quantize_vec_q80(const float * x, int cols, int8_t * xq, float * xd);

// The input of a matrix product, with whichever prepared forms the weight
// types that consume it have asked for.
typedef struct {
    const float * x;
    size_t        stride;
    int           rows, n;
    ore_qact      q8k, q80;
    ore_buf       xp;
    int           have_q8k, have_q80, have_xp;
} ore_lin_in;

typedef struct {
    ore_buf ac, bd, pk, pk2, f;  // attention scores and packed operands; f: weight-row scratch
    ore_buf pre[8];              // subsampling bands
} ore_thread_scratch;

// One emitted token before it is turned into text.
typedef struct {
    int   id;
    float p;
    int   step;      // encoder frame it was emitted at
    int   duration;  // frames the model said it spans
    float latin;     // nats that Latin letters were short of being written here, 0 = not known
} ore_raw_token;

struct ore_trie;
struct ore_taught;
struct ore_taught_form;
struct ore_bpe_lm;

typedef struct {
    ore_buf         enc_proj, pred_proj, state, logits, probs, boosted, gates, recur, act, x;
    ore_buf         span_act, span_log, span_pre_hc, span_pre_p0;
    ore_qact        span_qact;
    int             span_pre_valid;
    int             span_pre_n;
    int             span_pre_ids[8];
    // What the last questions to ore_score_span asked the joint about one
    // stretch of frames, see `span_columns` in ore_decoder.c.
    ore_buf         span_proj, span_val;
    int *           span_from;     // [2 * span_cap]: the text a column adds a piece to, and that piece
    uint8_t *       span_known;    // [span_cap][span_F]
    int             span_n, span_cap, span_F;
    int             span_key_n, span_key[8];
    ore_raw_token * raw;
    int             n_raw, cap_raw;
    struct ore_trie * boost;   // NULL when no vocabulary is set
    int *           pm_slot;   // lazily cached vocab piece hash table (NULL until first use)
    uint32_t        pm_mask;
    const float *   ext_enc_proj;  // non-NULL when Metal already computed joint.enc
    const float *   last_proj;     // valid single-segment [last_T][joint_hidden] for ore_score_span
    int             last_T;
    int             last_has_owner;  // 1 when last_proj came from a Voice Lock conditioned pass
    double          last_stretch;  // how much longer than the clip those frames are, 0 = not at all
    uint8_t         alphabets;             // while a reading is held to them: ORE_LETTERS_*, else 0
    int             want_score;
    double          path_score;            // of the last greedy decode, when asked for
    int             other_from, other_to;  // raw[from, to) was heard in another encoding than last_proj
    float           lean;  // added to the score of every piece in Latin letters, see the end of ore_decoder.c
} ore_dec;

typedef void (*ore_dump_fn)(void * user, const char * name, const float * data, int rows, int cols);

struct ore_session {
    const struct ore_model * m;
    const ore_kernels *      k;
    ore_pool *               pool;
    int                      n_threads;
    // encoder state
    ore_buf            mel, flat, x, xn, h, y, q, kk, v, vt, p, qu, qv, o, gl, cv, pos;
    ore_buf            pre_x;               // cached CPU pre_encode output [pre_x_H3][d_model] for VAD/hints reuse
    int                pre_x_T;
    int                pre_x_H3;
    int                pre_x_T_mel;
    int                pre_x_samples;
    uint64_t           pre_x_hash;
    int                pre_x_on_metal;      // 1 = Metal ms->pre_x_buf holds cached pre_encode; 0 = CPU s->pre_x
    ore_mel_stream     mel_stream;
    int                mel_stream_active;
    int                last_mel_frames;
    int                last_mel_samples;
    uint64_t           last_mel_hash;
    const float *      enc_loaded_ptr;      // encoder output ready for ore_session_decode_loaded()
    const float *      enc_loaded_pcm;      // borrowed clip pointer for post-encode recovery checks
    int                enc_loaded_T;
    int                enc_loaded_samples;
    ore_buf            spk_h, spk_gb;  // Target-Speaker FiLM per-layer scratch
    int                pos_T;          // frames the positional table was built for
    uint16_t *         pos_proj;       // CPU lazy FP16 cache: [n_layers][2*pos_proj_cap-1][d_model]
    int                pos_proj_cap;   // max T covered by pos_proj
    ore_lin_in         in_a, in_pos;
    ore_thread_scratch ts[ORE_MAX_THREADS];
    int                oom;
    // Target-Speaker conditioning (persists across ore_session_trim).
    int                has_owner;
    float              owner_emb[256];
    float *            owner_fddt;         // [owner_fddt_T][4]
    int                owner_fddt_T;
    float              owner_floor;        // while a stretch of the owner's is read alone: what its voiced steps are like at least
    int                fddt_frame_offset;  // segment offset in 80 ms frames during ore_run
    // Optional 80 ms encoder hints (persists across ore_session_trim; zero alloc when off/all-zero).
    float *            hints_buf;          // [hints_n_steps][hints_dim], NULL when off or all-zero
    int                hints_cap_steps;
    int                hints_n_steps;
    int                hints_dim;
    int                hints_nonzero;      // 1 only when at least one stored float != 0.0f
    int                hints_base_offset;  // caller-configured base 80 ms step offset
    int                hints_seg_offset;   // per-segment / per-crop 80 ms step offset during ore_run
    ore_lin_in         hint_in;            // prepared activation cache for CPU hints (freed on trim)
    ore_buf            hint_eq;            // per-frame int8/scale scratch for CPU I8 hints (freed on trim)
    int                hint_mode_override; // 0 = default, >0 = benchmark mode selector for tests
    // Low-rank add-on ("ORLORA01") per-take switch (0 = off by default) & lazy CPU scratch.
    int                addon_enabled;
    ore_buf            addon_z;
    // Optional encoder layer taps for lip learning (0 taps by default: zero alloc/copy).
    int                n_enc_taps;
    int                enc_tap_layers[ORE_ENC_TAP_MAX];
    ore_buf            enc_tap_bufs[ORE_ENC_TAP_MAX];
    int                enc_tap_T[ORE_ENC_TAP_MAX];
    int                enc_tap_dim[ORE_ENC_TAP_MAX];
    // abort
    int (*abort_fn)(void * user);
    void * abort_user;
    int    beam_width;         // 1 = greedy (default), 2..8 = TDT beam search
    float  blank_bias;         // subtracted from blank logit during decoding (default 0.0f)
    float  token_reward;       // per-token reward in beam ranking (nats/token, default 0.0f)
    const struct ore_bpe_lm * bpe_lm;         // optional borrowed BPE LM (NULL = disabled)
    float                     lm_weight;      // mass-preserving LM scale lambda in [0, 2] (0 = disabled)
    float                     lm_token_bonus; // optional additive nudge in [-4, 4]
    int    marks_off;          // 1 = leave text without marks as it is
    int    crossing_out;       // 1 = words that were not meant go
    int    listening_ms;       // time a person may wait for listening again, 0 = never, below 0 = any
    int (*enough_fn)(const char * text, void * user);  // asked before and while a clip is heard again
    void * enough_user;
    int    nobody_waits;       // 1 = the person still speaks
    double awaited_at;         // when that ended
    const uint8_t * spelling;  // the caller's table, NULL = words stay as heard
    struct ore_taught * taught;  // what the person's dictionary looks for in the text, NULL = nothing
    int    cut_before, cut_after;  // 1 = the caller has cut the clip out of a longer recording there
    int    more_pieces;            // 1 = the clip has another piece after the one that is read now
    int    went_before, goes_on;   // of the piece that is read now: a taught phrase may lie across that end
    uint8_t * letters;         // [n_token_cls] ORE_LETTERS_* of each piece, NULL when no languages are known
    uint8_t   letters_mine;    // the ORE_LETTERS_* alphabets the person's languages are written in
    uint8_t   letters_slavic;  // 1 = one of them is a Slavic language written in a-z
    ore_atomic_i32 gpu_enabled; // 1 = Metal allowed when available, 0 = CPU only
    ore_atomic_i32 in_flight;   // 1 while ore_run is executing on this session
    // timings of the last run, milliseconds
    double t_mel, t_encode, t_decode;
    // debugging
    ore_dump_fn dump;
    void *      dump_user;
    ore_dec dec;
    void *  res;  // the public result, see ore.c
    // Lazy single-pass multi-head state (zero allocations when unused).
    void *  pass_words;      // ore_word * array mirroring s->res
    int     pass_words_cap;
    float * pass_vad;
    int     pass_vad_cap;
    int     pass_vad_n;
    int     pass_heads_valid;
    uint32_t pass_active_heads;
    float   pass_eot_prob;
    float   pass_affect[2];
    float   pass_spk_emb[256];
    int     pass_has_spk_emb;
    int     pass_n_bursts;
    int     pass_burst_kind[16];
    float   pass_burst_conf[16];
    int64_t pass_burst_t0_ms[16];
    int64_t pass_burst_t1_ms[16];
#if ORE_HAS_METAL
    ore_metal_session * metal;
#endif
};

ORE_INLINE int ore_session_gpu_allowed(const struct ore_session * s) {
    return s && ore_atomic_load_i32(&s->gpu_enabled) != 0;
}

// Says which pieces hold letters of the languages `codes` ("en", "ru"). Returns 0
// when out of memory. `n` 0, or a language whose letters are not known, says
// nothing about any piece.
int ore_letters_set(struct ore_session * s, const char * const * codes, int n);

typedef enum {
    ORE_SCAN_NONE,       // Keep the first decode.
    ORE_SCAN_FRAGMENT,   // Retry missed frames without any onset bias.
} ore_scan;

// Greedy TDT decoding of [T][d_model] encoder frames into dec->raw.
// Returns 0 when out of memory or aborted.
int ore_decode(struct ore_session * s, const float * enc, int T, ore_scan scan);

// Takes out the lone letters nobody said by name, as in "so s we can", from the
// settled words of dec->raw when they are English. Changes nothing else.
void ore_drop_stray_letters(struct ore_session * s);

// Puts commas, full stops and capitals into the settled words of dec->raw when
// they are English and came without any. Never changes a word, its order or
// its time. `opens_text`: what stands before these words ended a sentence.
void ore_restore_marks(struct ore_session * s, int opens_text);

// Takes out the words of dec->raw that were not meant: a filler, a repeat, a
// start the person gave up. `opens_text` as above.
void ore_cross_out(struct ore_session * s, int opens_text);

// Writes the question marks into dec->raw that the voice asked for and the model
// left out, where there is no mark, a comma or a full stop.
void ore_hear_questions(struct ore_session * s);

// Listening again: the sound at 107/100 of its length (the caller frees it), and
// which of n texts to keep, from how sure the model was of each, their words and
// the part of the words that differs between text i and text j, at i * n + j. A
// text that the others contradict has to be surer, and one without words never
// wins over the first.
float * ore_slower(const float * x, int n, int * out_n);
int     ore_surest(const double * sure, const int * n_words, const double * apart, int n);

// Whether the few words in dec->raw survive a look in which silence weighs
// `doubt` more. Leaves them as they are. -1 when out of memory or aborted.
int ore_words_hold(struct ore_session * s, float doubt);

// One more plain look at the cached frames, this time leaning to Latin letters
// by `lean` nats. Replaces dec->raw. Returns 0 when out of memory or aborted.
int ore_decode_leaning(struct ore_session * s, float lean);

// Where the settled words of dec->raw have an English word in Russian letters,
// writes it the way people type it, see the end of ore_decoder.c.
void ore_usual_spelling(struct ore_session * s);
int  ore_spelling_valid(const uint8_t * table, size_t size);

// Retry only a speech-filled hole in the cached projection, between
// tokens at split - 1 and split. Leave the first pass intact on rejection.
int ore_decode_gap(struct ore_session * s, int begin, int end, float first_blank_bias);
int ore_read_passage(struct ore_session * s, int begin, int end);
int ore_refill_gap(struct ore_session * s, int split, int begin, int end, const float * crop, int length, int offset,
                   int push);
// A take cut at its pauses, by loudness alone, and the loud moments between them.
// Pauses are written as steps of 80 ms (up to `most`), loud moments as one flag
// for every 20 ms. Returns the number of pauses, -1 when out of memory.
int ore_pauses(const float * samples, int n_samples, int * pause, int most, uint8_t * loud);
int ore_clear_voice(const float * piece, int n_samples, int begin, int end, int sample_rate);
int ore_passage_edge(int split, int n_tokens, double offset_ms, int n_samples, int sample_rate);
// Hears a take again whose last words came in one burst. Rejected, it leaves
// the words and the encoder's frames as they were.
int ore_retry_tail(struct ore_session * s, const float * samples, int n, int original_frames, int * accepted);
// The Voice Lock row of step t of the piece now read, as the weights take it.
void ore_owner_row(const struct ore_session * s, int t, float * row);
// Reads the owner's stretches of voice without words once more, each on its own,
// and puts what they say in their place.
int ore_read_owner_gaps(struct ore_session * s, const float * samples, int n_samples, int frames, double offset_ms);
// Whether a piece may look again at its longest gap. With four guesses the
// gap holds whatever the room said, so it stays as found.
int ore_gap_retry_allowed(const struct ore_session * s);
int ore_gap_candidate(const struct ore_model * m, const ore_raw_token * raw, int count, int frames);

// Greedy onset rescue over [T][d_model] encoder frames: advances blank one
// frame at a time with `first_blank_bias` until the first token emits, then
// decodes the rest plain (zero bias). When `reuse_proj` is nonzero, reuses the
// encoder projection already prepared by the preceding `ore_decode`.
int ore_decode_onset_rescue(struct ore_session * s, const float * enc, int T, float first_blank_bias, int reuse_proj);

// Lightweight 20 ms frame acoustics used to distinguish genuine close-mic
// foreground speech from silence, steady noise, clicks, and reverberant babble.
typedef struct {
    float peak;
    float floor;       // 10th-percentile 20 ms RMS (floored at 1e-5)
    float active;      // 5th-loudest 20 ms RMS (75th pct when < 10 frames)
    float dr_db;       // 20 * log10((active + 1e-7) / (floor + 1e-7))
    float voiced_rms;  // RMS of frames above max(2 * floor, 1e-4)
    int   n_voiced;
    int   n_frames;
} ore_clip_stats;

// Computes 20 ms RMS statistics; when `env_out` is non-NULL it must hold at
// least `n_samples / (sr / 50)` floats and receives the per-frame RMS envelope.
void ore_clip_analyze(const float * pcm, int n_samples, int sr, float * env_out, ore_clip_stats * out);

// Returns 1 when `env[0 .. first_env_frame)` contains foreground speech matching
// `rec_rms` (skipping leading dead-zero hardware warmup holes and any transient
// before them).
int ore_has_leading_foreground_speech(const float * env, int n_frames, int first_env_frame, float floor_rms,
                                      float rec_rms);

// A contiguous speech span in samples, plus active (above-threshold) samples.
typedef struct {
    int start;
    int end;
    int active_samples;
} ore_speech_span;

// Returns 1 when the waveform fits a single sinusoid per `hop` samples
// (catching steady tones and swept chirps on recovery paths).
int ore_is_pure_tone(const float * samples, int n, int hop);
int ore_is_isolated_click(const float * samples, int n, int hop);
// Returns 1 when a piece stays under the speech peak (0.02) throughout and
// the speech detector is never sure of a voice in it (no frame at 0.95).
int ore_is_quiet_room(const float * samples, int n, const float * probs, int n_probs);

// Groups VAD-active frames into pause-bounded speech islands (>= 240 ms pause
// splits islands; runs < 160 ms are dropped; up to 240 ms context per side).
int ore_extract_vad_islands(const float * probs, int n, float vad_threshold, int frame, int n_samples,
                            ore_speech_span * out, int max_out);

// Returns 1 when a blank take qualifies for unbiased multi-island VAD split
// (top-level take >= 3 s, >= 2 islands, quiet edge, close-mic DR >= 18 dB).
int ore_should_split_blank_take(int depth, int n_samples, int sr, int edges, int n_islands,
                                const ore_clip_stats * st);

// Returns 1 when an isolated-crop decode has at least one non-special token
// and strong per-token confidence (geometric mean >= 0.8).
int ore_has_tail_burst(const struct ore_model * m, const ore_raw_token * raw, int n_raw, int frames);
int ore_isolated_tokens_ok(const struct ore_model * m, const ore_raw_token * raw, int n_raw);
int ore_drop_timeless_tail(const struct ore_model * m, ore_raw_token * raw, int n_raw);

// Builds the prefix-trie automaton that favours `terms`; replaces any previous one.
// Returns 0 when out of memory.
int  ore_boost_set(struct ore_session * s, const char * const * terms, int n_terms);
int  ore_boost_set_weighted(struct ore_session * s, const void * entries, int n_entries);
void ore_boost_free(struct ore_trie * b);
int  ore_taught_set(struct ore_session * s, const struct ore_taught_form * forms, int n);
void ore_taught_free(struct ore_taught * t);

// Lets go of what the last questions to ore_score_span left behind.
void ore_span_free(ore_dec * d);

// Forced-aligns `text` over the cached single-segment projection frames covering
// [t0_ms, t1_ms]. Returns ORE_OK, ORE_ERR_INVALID, or ORE_ERR_MEMORY.
int ore_score_span_internal(struct ore_session * s, const char * text, int64_t t0_ms, int64_t t1_ms, float * out_score);
int ore_score_frames_internal(struct ore_session * s, const float * frames, int n_frames, const char * text,
                              float * out_total);

// A piece's bytes with the word-boundary marker written as a space, appended
// to out (which has room for 4 * len + 1). Returns the bytes written.
size_t ore_piece_text(const struct ore_model * m, int id, char * out);
// Control, unknown and language-tag pieces. Of these only an unknown piece can
// reach the transcript, as the letter its word shows it stands for.
int ore_piece_is_special(const struct ore_model * m, int id);
int ore_piece_is_unknown(const struct ore_model * m, int id);
// True when the piece opens a new word.
int ore_piece_starts_word(const struct ore_model * m, int id);

// `path`, or when it is NULL the `size` bytes of a file already in memory.
struct ore_model * ore_model_open_internal(const char * path, const void * bytes, size_t size, const char ** err);
void               ore_model_close_internal(struct ore_model * m);
const float *      ore_model_enc_w(const struct ore_model * m);
int                ore_vocab_classify_scripts(ore_vocab * v);

// Runs the mel front end and the encoder. On success *enc points at
// [*T][d_model] floats owned by the session. Returns 0 on failure
// (out of memory, clip too short, or aborted).
int ore_encode(struct ore_session * s, const float * pcm, int n_samples, const float ** enc, int * T);
// Builds what the encoder keeps between runs, for the longest clip it keeps it for.
void ore_encoder_prepare(struct ore_session * s);

// See ore_encoder.c.
int ore_speech_probs(struct ore_session * s, const float * pcm, int n_samples, const float ** probs, int * n);

// A stretch of a long clip to recognize on its own. When adjacent pieces
// overlap across a forced valley cut (no clean pause), [core_start, core_end)
// holds this piece's non-overlapping ownership window in full-clip samples.
typedef struct {
    int64_t start, n_samples;
    int64_t core_start, core_end;
} ore_segment;

// Cuts a clip longer than the model's segment limit at pauses, as the
// reference segmenter does. *out is malloc'd. Returns 0 on failure.
int ore_segments(struct ore_session * s, const float * pcm, int64_t n_samples, ore_segment ** out, int * n_out);
// True when the clip has to be cut (the model has a speech-detection head and
// the clip is longer than one segment).
int ore_needs_segments(const struct ore_model * m, int64_t n_samples);

double ore_now_ms(void);
void   ore_fix_greek_final_sigma(char * s, size_t n);
// The bytes raw token i writes, appended to out (room as for ore_piece_text, and
// at least 4): its piece, or for an unknown piece the letter that its
// neighbours in the word show was meant, "ς", "ё" or "'". 0 when it writes nothing.
size_t ore_raw_text(const struct ore_model * m, const ore_raw_token * raw, int n, int i, char * out);

// Internal recovery & stitching helpers exposed for selftest verification.
int ore_recover_blank(struct ore_session * s, const float * samples, int n_samples, double offset_ms,
                      double end_ms, int depth, int edges, const ore_speech_span * islands, int n_islands);
int ore_owner_supports_gap(const struct ore_session * s, int begin, int end);
int ore_recover_isolated(struct ore_session * s, const float * samples, ore_speech_span span, double offset_ms,
                         double end_ms);
int ore_recovery_speech(struct ore_session * s, const float * samples, int n_samples, ore_speech_span * isolated,
                        ore_speech_span * islands, int * out_n_islands);
int ore_append_window_for_test(struct ore_session * s, double offset_ms, double end_ms, double keep_lo_ms,
                               double keep_hi_ms, int dedup_boundary);

struct ore_stream;
// Streaming agreement & two-pass reconciliation helper exposed for unit tests.
int ore_stream_submit_words_for_test(struct ore_stream * st, const char * const * words, const int64_t * t1_ms,
                                     int n_words, int is_fast, int is_final);
int ore_stream_audio_len_for_test(const struct ore_stream * st);
int ore_stream_audio_cap_for_test(const struct ore_stream * st);

// Single-pass side-head evaluator invoked right after ore_encode when optional
// side-head tensors exist in the model (zero-cost skipped otherwise).
void ore_heads_eval_encoder(struct ore_session * s, const float * enc, int T, double offset_ms);
void ore_heads_reset_session(struct ore_session * s);
void ore_heads_free_session(struct ore_session * s);

// Encoder hints internal helpers (defined in ore_hints.c).
int  ore_hints_check_model(const struct ore_hints * h, const struct ore_model * m, const char ** error);
int  ore_hints_probe_beside(const char * model_path, const struct ore_model * m, struct ore_hints ** out,
                            const char ** error);
void ore_hints_session_clear(struct ore_session * s);

// Speaker engine internal test helpers (defined in ore_speaker.c).
void ore_speaker_sha256(const uint8_t * data, size_t len, uint8_t out[32]);
int  ore_speaker_test_conv_gemm(const ore_kernels * k, int threads);
int  ore_speaker_test_synthetic_pipeline(int threads_a, int threads_b);
int  ore_speaker_test_fddt_synthetic(int threads_a, int threads_b);
int  ore_speaker_test_v52_fixes(void);
int  ore_speaker_test_judge(void);

// Voice cleaner internal test helper (defined in ore_cleaner.c).
typedef struct {
    int bands;
    int width_dim;
    int hidden;
    int layers;
    int mask;
    int owner_dim;
    int wide;
    int squeeze;
} ore_cleaner_shape;

ore_cleaner * ore_cleaner_test_open(const char * path, const ore_cleaner_shape * shape);

#endif  // ORE_INTERNAL_H
