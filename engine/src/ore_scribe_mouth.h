// ore_scribe_mouth.h - "ORMOUTH1" mouth-adapter sidecar loader, validator,
// temporal 6-block frontend, and per-layer/end CPU conditioning for ore_scribe.
//
// Plain C11, zero external dependencies; matches engine/scripts/check-symbols.sh.
#ifndef ORE_SCRIBE_MOUTH_H
#define ORE_SCRIBE_MOUTH_H

#include "ore_internal.h"
#include "ore_lock.h"

enum {
    ORE_MOUTH_MAX_LAYERS  = 64,
    ORE_MOUTH_MAX_TBLOCKS = 16,
    ORE_MOUTH_WINDOW      = 9,
};

typedef struct {
    int            rows;
    int            cols;
    int            is_i8;     // 0 = f32, 1 = per-row int8 (scales[rows] f32, align64, q[rows][cols] i8)
    const float *  f32;       // non-NULL when !is_i8
    const float *  scales;    // non-NULL when is_i8
    const int8_t * q;         // non-NULL when is_i8
    size_t         blob_off;  // byte offset from file base to scales (i8) or f32 data
    size_t         q_off;     // byte offset from file base to int8 weights (when is_i8)
} ore_mouth_mat;

typedef struct {
    const float * dw_w;  // [9][D] f32, tap 0 is frame k - 4
    const float * dw_b;  // [D] f32
    ore_mouth_mat up_w;  // [3*D][D]
    const float * up_b;  // [3*D] f32
    ore_mouth_mat dn_w;  // [D][3*D]
    const float * dn_b;  // [D] f32
} ore_mouth_tblock;

typedef struct {
    const float * norm_w;  // [W] f32
    const float * norm_b;  // [W] f32
    ore_mouth_mat down_w;  // [A][W]
    const float * down_b;  // [A] f32
    ore_mouth_mat film_w;  // [2*A][D]
    const float * film_b;  // [2*A] f32
    ore_mouth_mat up_w;    // [W][A] (no bias)
} ore_mouth_place;

typedef struct ore_scribe_mouth {
    const uint8_t *  base;
    size_t           size;
    int              is_mmap;
#if defined(_WIN32)
    void *           win_file;
    void *           win_mapping;
#endif
    int              n_layers;
    int              width;
    int              end_width;
    int              mouth_dim;    // D = 256
    int              adapter_dim;  // A = 64
    int              sees_dim;     // numbers a picture comes with, when that isn't D (0 = D)
    int              time_blocks;  // TB = 6
    int              window;       // 9
    int              steps;
    uint8_t          model_table_sha256[32];
    uint8_t          lock_sha256[32];
    uint8_t          eyes_sha256[32];
    size_t           data_start;
    ore_mouth_tblock tblk[ORE_MOUTH_MAX_TBLOCKS];
    const float *    sees_norm_w;  // [sees_dim], these four only with sees_dim
    const float *    sees_norm_b;  // [sees_dim]
    ore_mouth_mat    sees_w;       // [D][sees_dim]
    const float *    sees_b;       // [D]
    const float *    norm_w;  // [2*D]
    const float *    norm_b;  // [2*D]
    ore_mouth_mat    inn_w;   // [D][2*D]
    const float *    inn_b;   // [D]
    ore_mouth_place  layers[ORE_MOUTH_MAX_LAYERS];
    ore_mouth_place  end;
} ore_scribe_mouth;

// Model & Lock bindings validated when opening an "ORMOUTH1" file.
typedef struct {
    const ore_gguf * g;
    const ore_lock * lock;
    int              n_layers;
    int              width;
    int              end_width;
    const uint8_t *  expected_eyes_sha256;  // optional 32-byte digest (NULL skips eyes digest match)
} ore_mouth_model_spec;

// Per-session mouth input and cached temporal output (zero allocated when off).
typedef struct {
    ore_buf   f_in;        // [P][D] picture rows before temporal blocks
    uint8_t * seen;        // [P] face-present flags (0/1)
    size_t    seen_cap;
    int       P;
    int       any_face;    // 1 if any seen[k] != 0
    int       sample_off;  // s0 >= 0 for pieced takes
    // Computed once per (f_in, seen, mouth_gen):
    ore_buf   mouth_a;     // [S][D], S = (P + 1) / 2
    uint8_t * face;        // [S]
    size_t    face_cap;
    int       S;
    int       computed;
    int       valid_p;     // unchanged prefix length in f_in/seen since last compute
    uint64_t  comp_gen;
    uint64_t  state_rev;
} ore_mouth_state;

void               ore_mouth_close(ore_scribe_mouth * mo);
ore_scribe_mouth * ore_mouth_open_file(const char * path, const ore_mouth_model_spec * spec, const char ** error);
ore_scribe_mouth * ore_mouth_open_memory(const void * bytes, size_t size, const ore_mouth_model_spec * spec,
                                         const char ** error);

// From what a lip reader sees of each picture, rows[P][sees_dim], to the D numbers the
// temporal blocks take: layernorm, then one matrix. Zeros where no face was seen.
void ore_mouth_look(const ore_scribe_mouth * mo, const float * rows, const uint8_t * seen, int P, float * out);

ore_status ore_mouth_set_input(ore_mouth_state * st, const float * f256, const uint8_t * seen, int P, int mouth_dim);
void       ore_mouth_set_offset(ore_mouth_state * st, int sample_offset);
void       ore_mouth_state_trim(ore_mouth_state * st);
void       ore_mouth_state_free(ore_mouth_state * st);

// Runs the 6 temporal blocks + pairing + layernorm + inn once for the take
// (cached across pieced calls with different sample_off). Returns 1 on success, 0 on OOM.
int ore_mouth_ensure_computed(const ore_scribe_mouth * mo, uint64_t mouth_gen, ore_mouth_state * st,
                              const ore_kernels * k, ore_pool * pool);

// Applies mouth adapter at layer_idx (0..n_layers-1) or -1 ("end") in place on x[T][W].
// Steps with face == 0 or outside [0, S) are never touched (bit-identical).
void ore_mouth_apply_place(const ore_scribe_mouth * mo, const ore_mouth_state * st, const ore_kernels * k,
                           ore_pool * pool, int layer_idx, int T, float * x, int * oom);

#endif  // ORE_SCRIBE_MOUTH_H
