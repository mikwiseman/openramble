// ore_scribe_internal.h - what the parts of the writing network share. See
// include/ore_scribe.h.
#ifndef ORE_SCRIBE_INTERNAL_H
#define ORE_SCRIBE_INTERNAL_H

#include "../include/ore_scribe.h"
#include "ore_addon_internal.h"
#include "ore_internal.h"
#include "ore_lock.h"
#include "ore_mel.h"
#include "ore_metal.h"
#include "ore_scribe_mouth.h"

// The iPhone has no such network, so its Metal part is the Mac's alone.
#if ORE_HAS_METAL && !ORE_IOS
#define ORE_SCRIBE_METAL 1
#else
#define ORE_SCRIBE_METAL 0
#endif

enum {
    SCRIBE_MAX_LAYERS  = 64,    // of the encoder
    SCRIBE_MAX_WRITERS = 16,    // layers of the decoder
    SCRIBE_MAX_TAPS    = 31,    // of a depthwise convolution
    SCRIBE_MAX_WIDTH   = 4096,  // of anything a product reads or writes, the vocabulary not counted
    SCRIBE_MAX_HEAD    = 256,
    SCRIBE_MAX_PROMPT  = 8,
    SCRIBE_MAX_PIECES  = 512,   // written for one clip, the prompt among them
    SCRIBE_AT_ONCE     = ORE_FB,  // pieces the decoder takes together at most: a product of as many costs little more
    SCRIBE_GPU_AT_ONCE = 128,   // pieces the Metal decoder verifies in one pass when the guess is aligned
};

enum { PIECE_LETTERS = 1, PIECE_UNKNOWN = 2, PIECE_CONTROL = 3, PIECE_BYTE = 6 };

// y = w x + b
typedef struct {
    ore_tensor    w;  // dims[0] in, dims[1] out
    const float * b;  // NULL: none
} scribe_lin;

// down(silu(gate x) * up x)
typedef struct {
    const float * norm;
    scribe_lin    gate, up, down;
    int           wide;
} scribe_ff;

typedef struct {
    scribe_ff     ff1, ff2;
    const float * att_norm, * q_norm, * k_norm;
    scribe_lin    q, k, v, att_out;
    const float * conv_norm;
    scribe_lin    conv_in, conv_out;
    float *       taps;                      // [n_taps][width], turned from the file's [width][n_taps]
    float *       conv_scale, * conv_shift;  // [width] each: batch norm and the convolution's bias as one step
} scribe_layer;

typedef struct {
    const float * self_norm, * self_q_norm, * self_k_norm;
    scribe_lin    self_q, self_k, self_v, self_out;
    const float * cross_norm, * cross_q_norm, * cross_k_norm;
    scribe_lin    cross_q, cross_k, cross_v, cross_out;
    scribe_ff     ff;
} scribe_writer;

struct ore_scribe_model {
#if ORE_SCRIBE_METAL
    ore_atomic_i32 refs;  // whoever opened it, and every buffer of Metal over its file
#endif
    ore_gguf *    g;
    ore_mel       mel;
    // The front end: three convolutions with steps of two, the later two
    // depthwise and followed by a product over the channels.
    int           ch;       // channels
    int           bands;    // left of the spectrum's after the three
    const float * c1_w, * c1_b, * dw_b[2], * pw_w[2], * pw_b[2];
    float *       dw_w[2];  // [9][ch]
    scribe_lin    front_out;
    int           width, head, heads, n_taps, n_layers;
    scribe_layer  layers[SCRIBE_MAX_LAYERS];
    const float * end_norm;
    scribe_lin    to_words;
    float         eps;
    double        turn_base;
    // The part that writes.
    int           w_width, w_head, w_heads, w_kv, n_writers, n_words;
    scribe_writer writers[SCRIBE_MAX_WRITERS];
    const float * w_end_norm;
    ore_tensor    embed;    // [n_words][w_width], mapped zero-copy (Q6_K or F32)
    float         w_eps;
    double        w_turn_base;
    int           end;      // the piece that says there is no more
    int           word_mark;// the lone "▁" piece id in the file, or -1 if absent
    int           longest;  // pieces the network was made to write at most, the prompt among them
    uint32_t      prompt[SCRIBE_MAX_PROMPT];
    int           n_prompt;                    // without the language, which comes last
    uint32_t      clean;                       // stands in the last place of it where a reading leaves the hesitations out
    int           knows_clean;
    uint32_t      any_language;
    const char ** piece;
    uint32_t *    piece_len;
    uint32_t *    piece_kind;
    uint32_t *    places;      // a table by letters: a piece's number and one, 0 where there is none
    uint32_t      n_places;    // a power of two
    ore_lock *    lock;
    uint64_t      lock_gen;    // bumped whenever `lock` is loaded or detached
    ore_addon *   addon;
    uint64_t      addon_gen;   // bumped whenever `addon` is loaded or detached
};

typedef struct {
    ore_buf   f, tmp, tmp2, tmp3, tmp4, packed, scores;
    uint8_t * rows;  // weight rows, unpacked
    size_t    rows_cap;
} scribe_thread;

enum {
    SB_MEL, SB_PACK, SB_FLAT, SB_X, SB_N, SB_H, SB_Y, SB_VT, SB_O, SB_TURN, SB_SOUND,
    SB_CROSS_K, SB_CROSS_V, SB_SELF_K, SB_SELF_V, SB_WORD, SB_SCORES,
    SB_LOCK_Z, SB_CIN_WIN,
    SB_ADDON_Z,
    SB_COUNT
};

typedef struct ore_scribe_metal ore_scribe_metal;

// Per-slot incremental read-ahead state & lazy CPU cache (zero allocated when unused).
typedef struct {
    float                 recompute_sec;
    int                   begun;
    int                   valid;
    int                   on_gpu;
    int                   fed_samples;
    int                   fed_T;
    int                   anchor_T;
    int                   has_lock;
    uint64_t              addon_key;
    float                 owner[ORE_SPEAKER_DIM];
    ore_buf               pcm;
    ore_buf               fddt;
    int                   fddt_T;
    // Mouth snapshot (for mouth read-ahead & drift detection)
    int                   has_mouth;
    uint64_t              mouth_gen;
    int                   mouth_sample_off;
    int                   mouth_P;
    int                   mouth_S;
    ore_buf               mouth_f;
    uint8_t *             mouth_seen;
    size_t                mouth_seen_cap;
    ore_buf               mouth_a;
    uint8_t *             mouth_face;
    size_t                mouth_face_cap;
    // Incremental log-mel stream for CPU read-ahead (zero allocated when unused).
    ore_mel_stream        mel_stream;
    // Lazy CPU cache (zero allocated on Metal; cpu_cin is a fixed 128-row ring)
    ore_buf               cpu_k;
    ore_buf               cpu_v;
    ore_buf               cpu_cin;
    ore_buf               cpu_sound;
    int                   cpu_cap;
    int                   cpu_cin_base;
    // Finished slot output (for paired finish_encode + decode_slot)
    const float *         fin_sound;
    ore_buf               fin_sound_cpu;  // owned copy when CPU paired finish runs
    int                   fin_frames;
    int                   fin_graphics;
    char *                fin_text;
    size_t                fin_text_cap;
    ore_scribe_ahead_info info;
} ore_scribe_ahead_slot;

struct ore_scribe {
    const ore_scribe_model * m;
    const ore_kernels *      k;
    ore_pool *               pool;
    int                      threads;
    ore_buf                  buf[SB_COUNT];
    scribe_thread            ts[ORE_MAX_THREADS];
    ore_qact                 q8k, q80;
    int8_t                   xq[SCRIBE_MAX_WIDTH];  // one vector for a Q8_0 product
    float                    xd[SCRIBE_MAX_WIDTH / ORE_Q80_BLOCK];
    int8_t                   xq_q8k[SCRIBE_MAX_WIDTH];  // one vector for a Q3_K / Q4_K product
    float                    xd_q8k[SCRIBE_MAX_WIDTH / ORE_Q4K_BLOCK];
    int32_t                  xgs_q8k[SCRIBE_MAX_WIDTH / 32];
    int                      oom;
    int (*abort_fn)(void *);
    void *                   abort_user;
    ore_scribe_metal *       metal;
    int                      gpu_enabled;
    double                   patience_ms;     // how long the graphics processor may take, and more for long clips
    int                      metal_failures;  // in a row
    const float *            sound;                      // what the encoder heard, [frames][w_width]
    int                      frames;
    int                      pieces[SCRIBE_MAX_PIECES];  // of the last reading
    float                    piece_frame[SCRIBE_MAX_PIECES];  // cross-attention encoder frame per written piece
    int                      n_piece_frames;
    int                      guess[SCRIBE_MAX_PIECES];   // for the next one
    int                      n_guess;
    int                      clean;                      // see ore_scribe_set_clean
    int                      must_speak;                 // retry once without EOS/special/"▁" as token 0 if empty
    const float *            last_scores;                // what may come after the last piece, [n_words]
    char *                   text;
    size_t                   text_len, text_cap;
    // Voice Lock conditioning & folded owner cache (zero allocated when off).
    ore_lock_state           lock;
    // Low-rank add-on ("ORLORA01") per-take switch (0 = off by default).
    int                      addon_enabled;
    // Mouth-adapter ("ORMOUTH1") sidecar & cached take features (zero when off).
    ore_scribe_mouth *       mouth;
    uint64_t                 mouth_gen;
    ore_mouth_state          mouth_state;
    // Two independent incremental read-ahead slots (zero allocated when unused).
    ore_scribe_ahead_slot    ahead[ORE_SCRIBE_AHEAD_SLOTS];
    ore_scribe_timings       timings;
    int                      hit_limit;
    // Optional caller-owned per-emitted-token top-5 uncertainty sink (NULL = off, zero overhead).
    ore_scribe_token_uncertainty * unc_out;
    int                            unc_cap;
    int *                          unc_count;
    int                            unc_written;
};

// A session on a named kernel table, for the tests; NULL picks.
ore_scribe * ore_scribe_open_kernels(const ore_scribe_model * model, int threads, const char * kernels);
int          ore_scribe_stopped(const ore_scribe * s);

// [n][head]: cosines, then sines, of the places from `first` on.
void ore_scribe_make_turns(float * out, int first, int n, int head, double base);

#if ORE_SCRIBE_METAL
// NULL when this Mac has no graphics processor that can do it.
ore_scribe_metal * ore_scribe_metal_open(const ore_scribe_model * m);
void               ore_scribe_metal_close(ore_scribe_metal * z);
void               ore_scribe_metal_trim(ore_scribe_metal * z);
void               ore_scribe_metal_clear_mouth(ore_scribe_metal * z);
// flat: [T][channels * bands] from the front end. 1 on success, *sound then
// points to [T][w_width] floats that stay until the next reading; 0 when
// stopped; -1 when the graphics processor failed or gave no answer and the
// processor should do it. After that `s->metal` has to be closed: what was sent may
// still be on its way.
int ore_scribe_metal_encode(ore_scribe * s, const float * flat, int T, const float ** sound);
// Runs strip-tiled subsampling convs + full Conformer encoder directly on Metal
// from [128][T_mel] normalized mel features (when ch % 32 == 0). Returns 1 on
// success, 0 when stopped, -1 on fallback/error.
int ore_scribe_metal_encode_mel(ore_scribe * s, const float * mel, int T_mel, int n_samples, int * out_T,
                                const float ** sound);
int ore_scribe_metal_can_sub(const ore_scribe_metal * z);
int ore_scribe_metal_can_dec(const ore_scribe_metal * z);
// Runs `n` pieces (1 <= n <= 128) starting at sequence position `at` through the
// Metal Transformer decoder + zero-copy Q6_K/F32 LM head, computing argmax token
// IDs for [first .. n) and pointing *out_scores at [n - first][n_words] floats.
// Returns 1 on success, 0 on abort, -1 on Metal failure.
int ore_scribe_metal_take_pieces(ore_scribe * s, const int * pieces, int n, int at, int first, int * out_argmax,
                                 const float ** out_scores);
// Single-command-buffer fused chain: optional WeSpeaker plain FDDT -> GPU 128-bin
// Scribe mel -> subsampling -> Conformer encoder (with Lock if active) -> cross-KV
// -> fused first decoder pass (`first_pieces[0..first_n)`, scoring `[first_from..first_n)`).
// Returns 1 on success, 0 on abort, -1 on Metal failure.
int ore_scribe_metal_encode_locked_first(ore_scribe * s, ore_speaker * spk, const float * samples, int n_samples,
                                         const float * norm_protos, const float * handicaps, int n_protos,
                                         const float * rel_energy, const float * voiced, int spk_frames, int spk_t_out,
                                         const int * first_pieces, int first_n, int first_from, int * out_T,
                                         const float ** out_sound, int * out_argmax, const float ** out_scores);
int ore_scribe_metal_warm_lock(ore_scribe * s);
int ore_scribe_metal_test_has_lesson_copy(const ore_scribe_metal * h);
// Batched 1- or 2-slot incremental / whole Metal encoder pass (compact Q8 cache).
typedef struct {
    int           slot;          // 0 or 1
    const float * samples;
    int           n_samples;
    int           start;         // 0 = full pass, >0 = reuse slot cache [0..start)
    int           save_cache;    // 1 = populate Q8 cache (feed), 0 = finish
    int           use_lock;      // 0 or 1 (when both items use lock, caller ensures same owner)
    const float * fddt_4xT;      // host [fddt_T][4] or NULL
    int           fddt_T;
    int           use_mouth;     // 0 or 1
    int           out_T;
    const float * out_sound;
} ore_scribe_metal_batch_item;

int  ore_scribe_metal_encode_batch_inc(ore_scribe * s, ore_scribe_metal_batch_item * items, int n_items,
                                       int need_cross_kv);
int  ore_scribe_metal_inc_cin_base(const ore_scribe_metal * z, int slot);
int  ore_scribe_metal_inc_valid_T(const ore_scribe_metal * z, int slot);
void ore_scribe_metal_inc_reset_slot(ore_scribe_metal * z, int slot, int free_buffers);
void ore_scribe_metal_select_cross_slot(ore_scribe_metal * z, int slot);
// Returns [n_tracked][n][w_heads] cross-attention center-of-mass frame indices
// from the last ore_scribe_metal_take_pieces() call (last min(2, n_writers) layers).
const float * ore_scribe_metal_last_cross_pos(const ore_scribe_metal * z, int * out_layers);
#endif

#endif  // ORE_SCRIBE_INTERNAL_H
