// ore_scribe_internal.h - what the parts of the writing network share. See
// include/ore_scribe.h.
#ifndef ORE_SCRIBE_INTERNAL_H
#define ORE_SCRIBE_INTERNAL_H

#include "../include/ore_scribe.h"
#include "ore_internal.h"
#include "ore_mel.h"
#include "ore_metal.h"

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
    ore_tensor    embed;    // [n_words][w_width], as the file has it
    uint8_t *     scores;   // the same as Q8_0, to weigh every piece with
    float         w_eps;
    double        w_turn_base;
    int           end;      // the piece that says there is no more
    int           longest;  // pieces the network was made to write at most, the prompt among them
    uint32_t      prompt[SCRIBE_MAX_PROMPT];
    int           n_prompt;                    // without the language, which comes last
    uint32_t      any_language;
    const char ** piece;
    uint32_t *    piece_len;
    uint32_t *    piece_kind;
    uint32_t *    places;      // a table by letters: a piece's number and one, 0 where there is none
    uint32_t      n_places;    // a power of two
};

typedef struct {
    ore_buf   f, tmp, tmp2, tmp3, tmp4, packed, scores;
    uint8_t * rows;  // weight rows, unpacked
    size_t    rows_cap;
} scribe_thread;

enum {
    SB_MEL, SB_PACK, SB_FLAT, SB_X, SB_N, SB_H, SB_Y, SB_VT, SB_O, SB_TURN, SB_SOUND,
    SB_CROSS_K, SB_CROSS_V, SB_SELF_K, SB_SELF_V, SB_WORD, SB_SCORES,
    SB_COUNT
};

typedef struct ore_scribe_metal ore_scribe_metal;

struct ore_scribe {
    const ore_scribe_model * m;
    const ore_kernels *      k;
    ore_pool *               pool;
    int                      threads;
    ore_buf                  buf[SB_COUNT];
    scribe_thread            ts[ORE_MAX_THREADS];
    ore_qact                 q8k, q80;
    int8_t                   xq[SCRIBE_MAX_WIDTH];  // one vector for a product
    float                    xd[SCRIBE_MAX_WIDTH / ORE_Q80_BLOCK];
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
    int                      guess[SCRIBE_MAX_PIECES];   // for the next one
    int                      n_guess;
    const float *            last_scores;                // what may come after the last piece, [n_words]
    char *                   text;
    size_t                   text_len, text_cap;
    ore_scribe_timings       timings;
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
// flat: [T][channels * bands] from the front end. 1 on success, *sound then
// points to [T][w_width] floats that stay until the next reading; 0 when
// stopped; -1 when the graphics processor failed or gave no answer and the
// processor should do it. After that `s->metal` has to be closed: what was sent may
// still be on its way.
int ore_scribe_metal_encode(ore_scribe * s, const float * flat, int T, const float ** sound);
#endif

#endif  // ORE_SCRIBE_INTERNAL_H
