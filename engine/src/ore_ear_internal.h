// ore_ear_internal.h - what the second network's processor and Metal parts
// share. See include/ore_ear.h.
#ifndef ORE_EAR_INTERNAL_H
#define ORE_EAR_INTERNAL_H

#include "../include/ore_ear.h"
#include "ore_addon_internal.h"
#include "ore_internal.h"
#include "ore_lock.h"
#include "ore_metal.h"

// The iPhone has no second network, so its Metal part is the Mac's alone.
#if ORE_HAS_METAL && !ORE_IOS
#define ORE_EAR_METAL 1
#else
#define ORE_EAR_METAL 0
#endif

enum {
    EAR_MAX_STACKS = 4,
    EAR_MAX_LAYERS = 48,
    EAR_MAX_TAPS   = 15,
    EAR_MAX_WIDTH  = 4096,
    EAR_MAX_HEAD   = 64,    // width of an attention head
    EAR_MAX_FRONT  = 1024,  // channels of the front end
    EAR_FFT        = 320,   // samples of a spectrum frame, 20 ms
    EAR_HOP        = 160,
    EAR_BINS       = EAR_FFT / 2 + 1,
    EAR_MELS       = 64,
    // Bands after the second and the third convolution of the front end.
    EAR_F2 = (EAR_MELS - 1) / 2, EAR_F3 = (EAR_F2 - 1) / 2,
};

// y = w x + b
typedef struct {
    ore_tensor    w;  // dims[0] in, dims[1] out
    const float * b;  // NULL: none
} ear_lin;

typedef struct {
    int           width, taps;
    int           att, heads;  // width of queries, keys and values, and in how many heads
    ear_lin       ff1_up, ff1_down, ff2_up, ff2_down;
    ear_lin       query_key;   // [2 att]: queries, then keys
    ear_lin       value_gate;  // [3 att]: values, their gate, the output's gate
    ear_lin       att_out, conv_in, conv_out;
    const float * att_norm, * end_norm;        // [width]
    const float * dw, * dw_b;                  // [taps][width], [width]
    const float * mean_w;                      // [width]
    float *       lang;                        // [2 width] scale and shift, or NULL
} ear_layer;

typedef struct {
    int           width, first, n_layers;
    int           pair;       // 2: two frames of 40 ms in one of 80 ms; 1: one
    ore_tensor    in, back;   // to the stack's width and back
    float         in_scale;
    const float * sum_scale;  // [n_layers + 1]
} ear_stack;

struct ore_ear_model {
    ore_gguf *    g;
    float *       dft;   // [2 EAR_BINS][EAR_FFT], cosines then sines, the window folded in
    const float * bank;  // [EAR_MELS][EAR_BINS]
    const float * c1_w, * c1_b, * c2_w, * c2_b, * c3_w, * c3_b;  // convolutions, 3 x 3
    const float * dw_w, * dw_b, * up_w, * up_b, * down_w, * down_b;
    int           c1, c2, c3, up;  // channels after each convolution, and between up and down
    ear_lin       front_out;
    int           width;  // of a frame between the stacks
    int           head;   // width of an attention head
    int           n_stacks, n_layers;
    ear_stack     stacks[EAR_MAX_STACKS];
    ear_layer     layers[EAR_MAX_LAYERS];
    float         out_scale, out_eps;
    ear_lin       lang_a, lang_b;  // the language's step after the stacks
    float *       lang_a_b;        // lang_a's bias with the language folded in
    // The words' part: a transducer with one LSTM layer.
    int           hidden, n_pieces;  // the blank's number is n_pieces
    int           per_frame;         // pieces written at one frame, at most
    ear_lin       enc;
    const float * embed, * lstm_x, * lstm_h, * lstm_b, * pred_w, * pred_b, * out_w, * out_b;
    const char ** piece;
    uint32_t *    piece_len;
    uint32_t *    piece_kind;  // sentencepiece: 1 an ordinary piece, 2 unknown, 3 control
    struct ore_ear_lock * lock;
    uint64_t      lock_gen;    // bumped whenever `lock` is loaded or detached
    ore_addon *   addon;
    uint64_t      addon_gen;   // bumped whenever `addon` is loaded or detached
};

// ---- Voice Lock ("OREARLK1") internal aliases (shared types in ore_lock.h) --------

#define ORE_EAR_LOCK_FLAG_CRC32 ORE_LOCK_FLAG_CRC32
#define ORE_EAR_LOCK_Q40_BLOCK  ORE_LOCK_Q40_BLOCK
#define ORE_EAR_LOCK_Q40_BYTES  ORE_LOCK_Q40_BYTES

typedef ore_lock_layer ear_lock_layer;
typedef ore_lock_late  ear_lock_late;

typedef struct {
    uint32_t text_off;
    uint32_t text_len;
    int      first_frame;
    int      last_frame;
    int      first_step, last_step;  // inclusive decisions in the transducer
    float    begin;
    float    end;
    float    certainty;
} ear_word_item;

typedef struct ore_ear_metal ore_ear_metal;

typedef struct {
    ore_buf f, tmp, act, scores, packed;
} ear_thread;

enum {
    EB_MEL, EB_PATCH, EB_PACK, EB_C1, EB_C2, EB_C3, EB_DW, EB_UP, EB_FLAT, EB_FRAMES,
    EB_X, EB_R, EB_SUM, EB_H, EB_Y, EB_VG, EB_VT, EB_O, EB_TURN, EB_MEAN, EB_PROJ, EB_WORDS,
    EB_LOCK_Z, EB_LOCK_NORM,
    EB_ADDON_Z,
    EB_COUNT
};

struct ore_ear {
    const ore_ear_model * m;
    const ore_kernels *   k;
    ore_pool *            pool;
    int                   threads;
    ore_buf               buf[EB_COUNT];
    ore_buf               fe_cache;         // cached front_end() output [fe_cache_T+1][width]
    int                   fe_cache_samples;
    int                   fe_cache_T;
    uint64_t              fe_cache_hash;
    ear_thread            ts[ORE_MAX_THREADS];
    ore_qact              q8k, q80;
    int                   oom;
    int (*abort_fn)(void *);
    void *                abort_user;
    int                   gpu_enabled;
    ore_ear_metal *       metal;
    const float *         proj;  // [frames][hidden] of the last reading
    int                   frames;
    char *                text;
    size_t                text_len, text_cap;
    ear_word_item *       words;
    int                   words_len, words_cap;
    char *                word_chars;
    size_t                word_chars_len, word_chars_cap;
    struct ear_vocabulary * vocabulary;
    struct ear_step *     steps;  // present only for vocabulary matching
    int                   step_count, step_cap;
    // Voice Lock conditioning & folded owner cache (zero allocated when off).
    ore_lock_state        lock;
    // Low-rank add-on ("ORLORA01") per-take switch (0 = off by default).
    int                   addon_enabled;
    ore_ear_timings       timings;
};

// A session on a named kernel table, for the tests; NULL picks.
ore_ear * ore_ear_open_kernels(const ore_ear_model * model, int threads, const char * kernels);
int       ore_ear_stopped(const ore_ear * e);

// Vocabulary matching uses the decisions already taken by the greedy decoder.
int  ore_ear_steps_begin(ore_ear * e, int frames);
void ore_ear_save_step(ore_ear * e, int best, const float * logits);
enum { EAR_SPELLING_BYTES = 112 };
int  ore_ear_match_word(ore_ear * e, const ear_word_item * word, char out[EAR_SPELLING_BYTES]);

// Voice Lock internal helpers (defined in ore_ear_lock.c).
void ore_ear_lock_close(struct ore_ear_lock * lock);
int  ore_ear_lock_probe_beside(const char * model_path, const ore_ear_model * m, struct ore_ear_lock ** out,
                               const char ** error);
int  ore_ear_lock_ensure_folded(ore_ear * e);

#if ORE_EAR_METAL
ore_ear_metal * ore_ear_metal_open(const ore_ear_model * m);
void            ore_ear_metal_close(ore_ear_metal * z);
void            ore_ear_metal_trim(ore_ear_metal * z);
// frames: [T][width] from the front end. *proj is [T][hidden], the session's.
// 1 on success, 0 when stopped, -1 when the graphics processor failed.
int ore_ear_metal_encode(ore_ear * e, const float * frames, int T, const float ** proj);
#endif

#endif  // ORE_EAR_INTERNAL_H
