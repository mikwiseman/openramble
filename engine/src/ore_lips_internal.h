// ore_lips_internal.h - shared internals between ore_lips.c and ore_lips_metal.m.
#ifndef ORE_LIPS_INTERNAL_H
#define ORE_LIPS_INTERNAL_H

#include "../include/ore_lips.h"
#include "ore_internal.h"
#include "ore_metal.h"

// The Mac app is the only caller; iOS never runs the lip reader.
#if ORE_HAS_METAL && !ORE_IOS
#define ORE_LIPS_METAL 1
#else
#define ORE_LIPS_METAL 0
#endif

enum {
    LIPS_STAGES         = 4,
    LIPS_STAGE_BLOCKS   = 2,
    LIPS_MAX_ENC_LAYERS = 32,
    LIPS_MAX_DEC_LAYERS = 16,
    LIPS_MAX_DIM        = 1024,
    LIPS_MAX_FF         = 8192,
    LIPS_MAX_CONV_K     = 31,
    LIPS_MAX_EYE_K      = 7,
    LIPS_MAX_VOCAB      = 65536,
    LIPS_FRAME_PIXELS   = ORE_LIPS_FRAME_SIZE * ORE_LIPS_FRAME_SIZE,
    LIPS_CROP_PIXELS    = ORE_LIPS_CROP_SIZE * ORE_LIPS_CROP_SIZE,
    LIPS_STEM_IN        = 80, // 5 frames * 4 * 4 pixels
    LIPS_MAX_RANK       = 64, // of what a lesson adds beside a matrix
    LIPS_MAX_EAR        = 2048, // numbers in one row of hearing
};

// The norms of a Conformer layer.
enum { LN_N1, LN_N2, LN_N3, LN_POST, LN_CN1, LN_CN2, LN_COUNT };

typedef struct {
    ore_tensor    w; // dims[0] = in, dims[1] = out
    const float * b; // NULL when no bias
    int           in, out;
    // What a lesson added beside the weights (see ore_lips_learned_open): y += (x down^T) up. rank 0: nothing.
    const float * down; // [rank][in] F32
    const float * up;   // [rank][out] F32
    int           rank;
} lips_lin;

typedef struct {
    const float * dw;    // [k*k][c] F32
    const float * dwb;   // [c] F32
    const float * g;     // [c] F32
    const float * nb;    // [c] F32
    const float * gamma; // [c] F32
    lips_lin      up;    // c -> 4*c
    lips_lin      down;  // 4*c -> c
} lips_eye_block;

typedef struct {
    const float * g; // [prev_c]
    const float * b; // [prev_c]
    lips_lin      conv; // 4*prev_c -> c
} lips_eye_down;

typedef struct {
    const float *  stem;    // [c0][80] F32
    const float *  sg;      // [c0] F32
    const float *  sb;      // [c0] F32
    lips_eye_block bl[LIPS_STAGES][LIPS_STAGE_BLOCKS];
    lips_eye_down  dn[LIPS_STAGES]; // indices 1..3 used
    const float *  ng;      // [d_model] F32
    const float *  nb;      // [d_model] F32
    lips_lin       proj;    // d_model -> d_model
} lips_eye;

typedef struct {
    const float * n1, * n2, * n3, * post;
    const float * cn1, * cn2, * dw, * dwb;
    // What a lesson adds after each of these norms, by LN_ number. NULL: nothing.
    const float * shift[LN_COUNT];
    lips_lin      g1, u1, d1, g2, u2, d2;
    lips_lin      q, k, v, o, c1, c2;
} lips_enc_layer;

typedef struct {
    lips_lin      q, k, v, o;
    const float * g, * b;
} lips_dec_att;

typedef struct {
    lips_dec_att  self, cross;
    lips_lin      fc1, fc2;
    const float * g, * b;
} lips_dec_layer;

struct ore_lips_model {
    ore_gguf *     g;
    int            eye_c[LIPS_STAGES]; // e.g. 96, 192, 384, 768
    int            eye_k[LIPS_STAGES]; // e.g. 7, 7, 5, 3
    int            d_model;            // eye_c[3], e.g. 768
    int            d_ff;               // encoder FFN hidden, e.g. 3072
    int            enc_layers;         // e.g. 18
    int            enc_heads;          // e.g. 12
    int            enc_kv_heads;       // e.g. 2
    int            enc_hd;             // e.g. 64
    int            enc_conv_k;         // e.g. 15
    int            dec_layers;         // e.g. 6
    int            dec_ff;             // e.g. 3072
    int            dec_heads;          // e.g. 4
    int            dec_hd;             // d_model / dec_heads, e.g. 192
    int            vocab;
    lips_eye       face, lip;
    const float *  lng, * lnb;
    lips_lin       join;
    lips_enc_layer enc[LIPS_MAX_ENC_LAYERS];
    lips_dec_layer dec[LIPS_MAX_DEC_LAYERS];
    const float *  dg, * db;
    const float *  emb; // [vocab][d_model] F32
    // Optional layers that bring in what a recognizer heard (see ore_lips_set_ear). ear_dim 0: none.
    int            ear_dim;            // e.g. 1024
    const float *  ear_ng, * ear_nb;   // [ear_dim]
    lips_lin       ear_two;            // ear_dim -> 2 * d_model: one row of hearing lasts two pictures
    lips_lin       ear_into, ear_tail; // d_model -> d_model, added before and after the Conformer
    // Optional embedded dict.wrd.txt and spm.model metadata (zero-copy strings into mapped GGUF).
    int            has_dict;
    const char **  dict_piece;     // [vocab]
    uint32_t *     dict_piece_len; // [vocab]
    int            spm_count;      // 0 when absent
    const char **  spm_piece;      // [spm_count]
    uint32_t *     spm_piece_len;  // [spm_count]
    float *        spm_score;      // [spm_count]
    uint32_t *     spm_type;       // [spm_count]
    uint32_t       spm_model_type;
    uint32_t       spm_unk_id;
    int            spm_byte_fallback;
    int            spm_add_dummy_prefix;
    int            spm_remove_extra_whitespaces;
    int            spm_escape_whitespaces;
    int            spm_treat_whitespace_as_suffix;
    const char *   spm_normalizer_name;
    size_t         spm_normalizer_name_len;
};

// A part that a lesson made for one person. `worn` is the reader with it: the
// same weights in the same file, other norms, and the narrow layers beside them.
struct ore_lips_learned {
    ore_gguf *             g;
    const ore_lips_model * base;
    ore_lips_model         worn;
    float *                norms; // the norms' numbers with the part's scale and shift worked in
};

typedef struct ore_lips_metal ore_lips_metal;

enum {
    LB_SEE_X, LB_SEE_Y, LB_SEE_Z, LB_PACK,
    LB_FACE_OUT, LB_LIP_OUT, LB_JOIN_IN, LB_JOIN_NORM, LB_JOINED,
    LB_ENC, LB_ENC_A, LB_ENC_B, LB_ENC_C, LB_ENC_D,
    LB_DEC_X, LB_DEC_A, LB_DEC_B, LB_DEC_KV, LB_DEC_F,
    LB_EAR, LB_EAR_NORM, LB_EAR_H,
    LB_COUNT
};

typedef struct {
    ore_buf f;      // 6 * n_in scratch for gemm_f32
    ore_buf scores; // [T] attention scores, or the decoder's if a sentence is longer
} lips_thread;

struct ore_lips {
    const ore_lips_model * m;    // the reader as it is worn now
    const ore_lips_model * base; // the reader as it was opened
    const ore_kernels *    k;
    ore_pool *             pool;
    int                    threads;
    ore_buf                buf[LB_COUNT];
    lips_thread            ts[ORE_MAX_THREADS];
    ore_qact               q80, q8k;
    int                    oom;
    int (*abort_fn)(void *);
    void *                 abort_user;
    ore_atomic_i32         gpu_enabled;
    ore_lips_metal *       metal;

    // Incremental front-end streaming state.
    int       streaming;
    int       stream_received;  // total frames fed since ore_lips_begin
    int       stream_processed; // frames already pushed through ConvNeXt + join
    int       stage_start;      // global frame index of stage_lip[0]
    int       stage_count;      // frames currently held in stage_lip / stage_face
    int       stage_cap;        // frame capacity of stage_lip / stage_face
    uint8_t * stage_lip;
    uint8_t * stage_face;

    // Rows of hearing in LB_EAR for the encodings to come, 0 when nothing was heard.
    int ear_rows;

    // Encoded clip state.
    int     T;
    float * ck[LIPS_MAX_DEC_LAYERS];
    float * cv[LIPS_MAX_DEC_LAYERS];
    size_t  ckv_cap; // floats per ck[i] / cv[i]

    // Decoder KV-cache tree.
    float *        nodes; // [cap][dec_layers * 2 * d_model]
    int *          up;
    int *          len;
    int            n_nodes;
    int            cap_nodes;
    const float ** dec_k;
    const float ** dec_v;
    int            dec_ptrs_cap;

    ore_lips_timings timings;
};

// Internal constructor for tests (pick specific kernel table by name).
ore_lips * ore_lips_open_kernels(const ore_lips_model * model, int threads, const char * kernels);
int        ore_lips_stopped(const ore_lips * s);

#if ORE_LIPS_METAL
ore_lips_metal * ore_lips_metal_open(const ore_lips_model * m);
void             ore_lips_metal_close(ore_lips_metal * z);
void             ore_lips_metal_trim(ore_lips_metal * z);
// Runs one ConvNeXt visual front end (`eye`) over `out_n` frames starting at
// global index `out_start` (with full-sequence bounds `[0, total_T)`). `pic`
// holds `pic_count` raw 96x96 uint8 frames starting at global index `pic_start`.
// Writes `[out_n][d_model]` floats to `out`.
// Returns 1 on success, 0 when aborted, -1 on Metal failure (caller falls back to CPU).
int ore_lips_metal_see(ore_lips * s, const lips_eye * e, const uint8_t * pic, int pic_start, int pic_count,
                       int out_start, int out_n, int total_T, float * out);
#endif

#endif  // ORE_LIPS_INTERNAL_H
