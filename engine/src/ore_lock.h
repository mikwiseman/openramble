// ore_lock.h - Shared "OREARLK1" Voice Lock sidecar loader, validator,
// once-per-owner weight folding, and CPU per-frame encoder steps shared by
// ore_ear (Russian Zapformer) and ore_scribe (English Cohere Conformer).
//
// Plain C11, zero external dependencies; implemented once in ore_ear_lock.c.
#ifndef ORE_LOCK_H
#define ORE_LOCK_H

#include "ore_internal.h"

enum {
    ORE_LOCK_MAX_LAYERS = 48,
    ORE_LOCK_MAX_WIDTH  = 4096,
    ORE_LOCK_F32        = 0,
    ORE_LOCK_F16        = 1,
    ORE_LOCK_Q8_0       = 2,
    ORE_LOCK_Q4_Q8      = 3,
    ORE_LOCK_FLAG_CRC32 = 1u,
    ORE_LOCK_Q40_BLOCK  = 32u,
    ORE_LOCK_Q40_BYTES  = 18u,
};

typedef struct {
    int             width;
    int             fddt_stride;  // 2 for 40 ms layers, 1 for 80 ms layers
    // Owner-only weights (read once per owner change).
    const uint8_t * spk_film_w1;
    const float *   spk_film_b1;
    const uint8_t * spk_film_w2;
    const float *   spk_film_b2;
    const uint8_t * adapter_film_w;
    const float *   adapter_film_b;
    // Per-frame weights (read during encoder pass).
    const float *   adapter_norm_w;
    const float *   adapter_norm_b;
    ore_tensor      adapter_down_w;
    const float *   adapter_down_b;
    const void *    adapter_fddt_w;  // [2 * adapter_rank][4], f16 or f32
    const float *   adapter_fddt_b;
    ore_tensor      adapter_up_w;
    const float *   adapter_up_b;
    const void *    spk_fddt_w;      // [2 * width][4], f16 or f32
    const float *   spk_fddt_b;
} ore_lock_layer;

typedef struct {
    // Owner-only weights.
    const uint8_t * spk_film_w1;
    const float *   spk_film_b1;
    const uint8_t * spk_film_w2;
    const float *   spk_film_b2;
    const uint8_t * owner_proj_w;
    const float *   owner_proj_b;
    const uint8_t * mlp_in_wo;       // [late_hidden, owner_proj_dim]
    // Per-frame weights.
    const float *   in_norm_w;
    const float *   in_norm_b;
    ore_tensor      mlp_in_wy;       // [late_hidden, model_width]
    const void *    mlp_in_wf;       // [late_hidden][4], f16 or f32
    const float *   mlp_in_b;
    ore_tensor      mlp_out_w;       // [model_width, late_hidden]
    const float *   mlp_out_b;
    const void *    spk_fddt_w;      // [2 * model_width][4], f16 or f32
    const float *   spk_fddt_b;
} ore_lock_late;

struct ore_ear_lock {
    ore_atomic_i32  refs;
    const uint8_t * base;
    size_t          size;
    int             is_mmap;
#if defined(_WIN32)
    void *          win_file;
    void *          win_mapping;
#endif
    uint32_t        flags;
    uint32_t        dtype;
    int             n_layers;
    int             model_width;
    int             owner_dim;
    int             fddt_dim;
    int             film_rank;
    int             adapter_rank;
    int             owner_proj_dim;
    int             late_hidden;
    int             late_fddt_stride;
    uint32_t        frame_tensor_type;  // ORE_T_F32 / ORE_T_F16 / ORE_T_Q8_0
    int             fddt_is_f16;
    uint8_t         model_table_sha256[32];
    size_t          data_start;
    size_t          owner_region_bytes;
    size_t          frame_region_bytes;
    ore_lock_layer  layers[ORE_LOCK_MAX_LAYERS];
    ore_lock_late   late;
    // Float offsets into the per-session folded owner buffer (64-byte aligned).
    size_t          folded_g_off[ORE_LOCK_MAX_LAYERS];
    size_t          folded_b_off[ORE_LOCK_MAX_LAYERS];
    size_t          folded_q_off[ORE_LOCK_MAX_LAYERS];
    size_t          folded_late_g_off;
    size_t          folded_late_b_off;
    size_t          folded_late_mlp_off;
    size_t          folded_total_floats;
};

typedef struct ore_ear_lock ore_lock;

// Model shape requirements validated against the "OREARLK1" sidecar.
typedef struct {
    const ore_gguf * g;
    int              n_layers;
    int              model_width;
    int              late_fddt_stride;  // 0 = accept 1 or 2; >0 = require exact match
    const int *      layer_widths;      // [n_layers]
    const int *      layer_strides;     // [n_layers]
} ore_lock_model_spec;

// Per-session Voice Lock conditioning and folded owner cache (zero allocated when off).
typedef struct {
    int      has_owner;
    float    owner_emb[ORE_SPEAKER_DIM];
    ore_buf  fddt;
    int      fddt_T;
    ore_buf  folded;
    int      folded_valid;
    uint64_t folded_gen;
    int      folded_has_fddt;
    float    folded_emb[ORE_SPEAKER_DIM];
    uint64_t folded_rev;
} ore_lock_state;

// Dense matmul callback for per-frame adapter/late-fusion linear layers:
// y[T][w->dims[1]] = x[T][w->dims[0]] @ w^T + (b ? b : 0).
typedef void (*ore_lock_matmul_fn)(void * user, const ore_tensor * w, const float * b, const float * x, int T,
                                   float * y);

void       ore_lock_retain(ore_lock * lk);
void       ore_lock_close(ore_lock * lk);
void       ore_lock_read_ahead(const ore_lock * lk);
ore_lock * ore_lock_open_file(const char * path, const ore_lock_model_spec * spec, const char ** error);
ore_lock * ore_lock_open_memory(const void * bytes, size_t size, const ore_lock_model_spec * spec, const char ** error);
int        ore_lock_probe_beside(const char * model_path, const ore_lock_model_spec * spec, ore_lock ** out,
                                 const char ** error);

ore_status ore_lock_set_cond(ore_lock_state * st, const float * emb256, const float * fddt_4xT, int T,
                             int off_when_T0, int clamp_voiced);
int        ore_lock_ensure_folded(const ore_lock * lk, uint64_t lock_gen, ore_lock_state * st, ore_pool * pool);
void       ore_lock_trim(ore_lock_state * st);
void       ore_lock_free(ore_lock_state * st);

void ore_lock_apply_layer(const ore_lock * lk, const ore_lock_state * st, const ore_kernels * k, ore_pool * pool,
                          int layer_idx, int T, float * x, float * r, float * tmp_norm, float * tmp_z,
                          float * tmp_delta, ore_lock_matmul_fn matmul, void * user, const int * oom);

void ore_lock_apply_late(const ore_lock * lk, const ore_lock_state * st, const ore_kernels * k, ore_pool * pool,
                         int T, float * x, float * tmp_norm, float * tmp_z, float * tmp_delta,
                         ore_lock_matmul_fn matmul, void * user, const int * oom);

#endif  // ORE_LOCK_H
