// ore_mine.h - Personal lip-reading adaptation ("ORMINE01" form, "ORMSUM01" sums).
//
// Follows in/FORM.md:
//   - h(t): D float32 features entering the last linear layer ("half") of mouth.eyes
//           (D = 512 for 256-dim Eyes; general D in 1..1024 from ORMINE01).
//   - z(t): K teacher targets from 1 or 2 recognizer encoder taps projected
//           through fixed tables in ORMINE01 (e.g. 128 from layer 16 + 128 from
//           final layer = 256, or 1 tap of K <= 256; all from ORMINE01).
//   - Centered augmented vector x(t) = [h(t) - mean, 1] of width D_aug = D + 1 (513).
//   - Persisted sums ("ORMSUM01", ~1.58 MB per bucket at D=512, K=256):
//       S      = sum_t x(t) x(t)'   (D_aug x D_aug, symmetric, upper half stored in double)
//       T      = sum_t x(t) z(t)'   (D_aug x K)
//       tr_Szz = sum_t ||z(t)||^2   (double scalar for exact sums-only judging)
//       step/take counts, integer UTC calendar day (never time of day).
//   - Closed-form ridge solve toward the shipped "half" layer (W0, b0):
//       Theta0 = [W0, b0 + W0 * mean]
//       Theta  = (T' + lambda * Theta0) (S + lambda * I)^-1   (double Cholesky)
//       W_new  = Theta[:, 0..D-1],   b_new = Theta[:, D] - W_new * mean
//   - Output: a personal copy of mouth.eyes ("EYES0001") with identical format,
//     sizes, and speed, touching ONLY "half.w" and "half.b". Shipped file stays
//     untouched; rejecting or deleting the lesson restores the shipped file.
//
// Privacy invariant: only second-order sums (S, T, tr_Szz), step/take counts,
// and integer UTC calendar days are ever written to ORMSUM01. Never a picture,
// sound, word, or time of day.
//
// Portable C11, zero external libraries.
#ifndef ORE_MINE_H
#define ORE_MINE_H

#ifndef ORE_H
#include "ore.h"
#endif

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ore_mine_form ore_mine_form;
typedef struct ore_mine_sums ore_mine_sums;
typedef struct ore_mine_map  ore_mine_map;

enum {
    ORE_MINE_MAX_TAPS = 2,
    ORE_MINE_F32      = 1,
    ORE_MINE_F16      = 2,
};

enum {
    ORE_MINE_FLAG_DATA_CRC32   = 1u << 0,
    ORE_MINE_FLAG_HAS_MEAN     = 1u << 1,
    ORE_MINE_FLAG_HAS_PRIOR    = 1u << 2,
    ORE_MINE_FLAG_HAS_TAP_BIAS = 1u << 3,
};

enum {
    ORE_MINE_TAP_FLAG_HAS_PROJ = 1u << 0,
};

enum {
    ORE_MINE_LAYER_JOINT = -2,  // transducer joint.enc projection [T][joint_hidden]
    ORE_MINE_LAYER_FINAL = -1,  // final encoder block output [T][d_model]
    // >= 0: encoder block index l (0 .. n_layers - 1) after block l's norm_out [T][d_model]
};

enum {
    ORE_MINE_KERNEL_AUTO    = 0,
    ORE_MINE_KERNEL_GENERIC = 1,
    ORE_MINE_KERNEL_NEON    = 2,
};

// Binary layout ("ORMINE01", little-endian):
//   Header (128 bytes):
//     [0..7]    char[8]   magic             = "ORMINE01"
//     [8..11]   uint32_t  flags             = ORE_MINE_FLAG_*
//     [12..15]  uint32_t  D                 = input width h (1..1024; 512 for 256-dim Eyes)
//     [16..19]  uint32_t  K                 = target width z (1..512; sum of tap out_dims, e.g. 256)
//     [20..23]  uint32_t  n_taps            = 1 or 2
//     [24..27]  uint32_t  dtype             = ORE_MINE_F32 (1) or ORE_MINE_F16 (2)
//     [28..31]  float     lambda            = ridge pull strength toward shipped layer (> 0)
//     [32..35]  uint32_t  min_steps         = least number of steps before accepting (>= 0)
//     [36..39]  uint32_t  max_age_days      = oldest allowed age in UTC calendar days (0 = no limit)
//     [40..43]  float     judge_margin      = minimum relative held-out error reduction (>= 0)
//     [44..47]  float     half_life_seconds = speech-time fade half-life in seconds (0 = no fade)
//     [48..51]  float     step_ms           = step duration in ms (> 0, typically 80.0)
//     [52..55]  uint32_t  holdout_every     = every Nth good take fills held-out sums (2..1000, typically 5)
//     [56..59]  uint32_t  min_val_steps     = minimum held-out steps to judge (0 => 1)
//     [60..63]  uint32_t  data_crc32        = IEEE CRC32 of bytes [128..size) if DATA_CRC32, else 0
//     [64..79]  Tap 0: int32_t layer, uint32_t src_dim, uint32_t out_dim, uint32_t tap_flags
//     [80..95]  Tap 1: int32_t layer, uint32_t src_dim, uint32_t out_dim, uint32_t tap_flags (zeros if n_taps==1)
//     [96..127] uint32_t  reserved[8]       = 0
//   Data region (starts at offset 128, each blob zero-padded to 64-byte alignment):
//     1. If HAS_MEAN: mean [D] float32
//     2. For t = 0..n_taps-1:
//          a. If tap[t].flags & HAS_PROJ: W_tap[t] [out_dim][src_dim] in `dtype`
//          b. If HAS_TAP_BIAS:            b_tap[t] [out_dim] float32
//     3. If HAS_PRIOR:
//          a. W0 [K][D] in `dtype`
//          b. b0 [K]    float32

typedef struct {
    int           layer;    // ORE_MINE_LAYER_JOINT (-2), ORE_MINE_LAYER_FINAL (-1), or >= 0
    int           src_dim;  // source encoder frame width (e.g. d_model = 1024)
    int           out_dim;  // output target slice width (sum across taps == K)
    const float * W;        // optional [out_dim][src_dim] row-major (NULL => direct copy, src_dim == out_dim)
    const float * b;        // optional [out_dim] float32 (or NULL)
} ore_mine_tap_spec;

typedef struct {
    int               D;
    int               K;
    int               n_taps;
    ore_mine_tap_spec taps[ORE_MINE_MAX_TAPS];
    int               dtype;
    float             lambda;
    uint32_t          min_steps;
    uint32_t          max_age_days;
    float             judge_margin;
    float             half_life_seconds;
    float             step_ms;
    int               holdout_every;
    uint32_t          min_val_steps;
    int               with_crc;
    const float *     mean;  // optional [D] float32 (NULL => zeros)
    const float *     W0;    // optional [K][D] row-major prior (NULL => read from shipped mouth.eyes)
    const float *     b0;    // optional [K] float32 prior (NULL when W0 == NULL, or zeros)
} ore_mine_form_spec;

typedef struct {
    int    use_personal;     // 1 iff personal layer passes min_steps, max_age_days, and beats prior by judge_margin
    int    is_expired;       // 1 iff sums exceeded form's max_age_days
    double err_prior;        // tr_Szz - 2 tr(Theta0 T) + tr(Theta0 S Theta0') on held-out sums
    double err_personal;     // tr_Szz - 2 tr(Theta T) + tr(Theta S Theta') on held-out sums
    double mse_prior;        // max(0, err_prior) / val_eff_steps
    double mse_personal;     // max(0, err_personal) / val_eff_steps
    double rel_gain;         // (err_prior - err_personal) / err_prior when err_prior > 0
    double learned_seconds;  // (train_eff_steps + val_eff_steps) * (step_ms / 1000)
    double val_seconds;      // val_eff_steps * (step_ms / 1000)
    double total_eff_steps;  // train_eff_steps + val_eff_steps
} ore_mine_judge_result;

// ---- Form file ("ORMINE01") -------------------------------------------------

ore_mine_form * ore_mine_form_open(const char * path, const char ** error);
ore_mine_form * ore_mine_form_open_memory(const void * bytes, size_t size, const char ** error);
void            ore_mine_form_close(ore_mine_form * form);

size_t     ore_mine_form_pack_size(const ore_mine_form_spec * spec);
ore_status ore_mine_form_pack(const ore_mine_form_spec * spec, void * out_buf, size_t buf_cap, size_t * out_written);

int           ore_mine_form_dim(const ore_mine_form * form);
int           ore_mine_form_aug_dim(const ore_mine_form * form);
int           ore_mine_form_target_dim(const ore_mine_form * form);
int           ore_mine_form_tap_count(const ore_mine_form * form);
int           ore_mine_form_tap_layer(const ore_mine_form * form, int tap_index);
int           ore_mine_form_tap_src_dim(const ore_mine_form * form, int tap_index);
int           ore_mine_form_tap_out_dim(const ore_mine_form * form, int tap_index);
int           ore_mine_form_tap_has_proj(const ore_mine_form * form, int tap_index);
int           ore_mine_form_dtype(const ore_mine_form * form);
int           ore_mine_form_has_prior(const ore_mine_form * form);
float         ore_mine_form_lambda(const ore_mine_form * form);
uint32_t      ore_mine_form_min_steps(const ore_mine_form * form);
float         ore_mine_form_min_seconds(const ore_mine_form * form);
uint32_t      ore_mine_form_max_age_days(const ore_mine_form * form);
float         ore_mine_form_judge_margin(const ore_mine_form * form);
float         ore_mine_form_half_life_seconds(const ore_mine_form * form);
float         ore_mine_form_step_ms(const ore_mine_form * form);
int           ore_mine_form_holdout_every(const ore_mine_form * form);
uint32_t      ore_mine_form_min_val_steps(const ore_mine_form * form);
uint32_t      ore_mine_form_crc32(const ore_mine_form * form);
const float * ore_mine_form_mean(const ore_mine_form * form);  // [D] float32 (always valid, zeros if omitted)

// Projects 1 or 2 recognizer encoder tap tensors into teacher targets `out_z`
// ([n_steps][K]) by concatenating each tap's projection slice.
ore_status ore_mine_form_project_taps(
    const ore_mine_form * form,
    const float * const * tap_srcs,
    const int *           tap_src_dims,
    int                   n_taps,
    int                   n_steps,
    float *               out_z);

// ---- Sums accumulator (S = sum x'x, T = sum x'z, tr_Szz, counts, days) ------

ore_mine_sums * ore_mine_sums_new(int D, int K);
ore_mine_sums * ore_mine_sums_clone(const ore_mine_sums * src);
void            ore_mine_sums_free(ore_mine_sums * sums);
void            ore_mine_sums_reset(ore_mine_sums * sums);

int      ore_mine_sums_dim(const ore_mine_sums * sums);
int      ore_mine_sums_aug_dim(const ore_mine_sums * sums);
int      ore_mine_sums_target_dim(const ore_mine_sums * sums);
double   ore_mine_sums_eff_steps(const ore_mine_sums * sums);
uint64_t ore_mine_sums_total_steps(const ore_mine_sums * sums);
int32_t  ore_mine_sums_date_days(const ore_mine_sums * sums);
int32_t  ore_mine_sums_oldest_date_days(const ore_mine_sums * sums);
void     ore_mine_sums_set_date_days(ore_mine_sums * sums, int32_t date_days);

// Returns 1 if `sums` exceeded `form`'s max_age_days relative to `today_date_days`.
int ore_mine_sums_is_expired(
    const ore_mine_form * form,
    const ore_mine_sums * sums,
    int32_t               today_date_days);

// Accumulates `n_steps` pairs of h ([n_steps][D]) and z ([n_steps][K]) using
// x = [h - mean, 1] (`mean` may be NULL for zeros). When `mask != NULL`, only
// steps with `mask[t] != 0` are included. Atomic on error.
ore_status ore_mine_sums_add(
    ore_mine_sums * sums,
    const float *   mean,
    const float *   h,
    const float *   z,
    int             n_steps,
    const uint8_t * mask,
    int32_t         date_days);

// Merges `src` into `dst` (matching D and K). Atomic on error.
ore_status ore_mine_sums_merge(ore_mine_sums * dst, const ore_mine_sums * src);

// Fades S, T, tr_Szz, and eff_steps by 2^(-elapsed_speech_seconds / half_life_seconds).
// A half_life_seconds of 0 disables fading (no-op).
ore_status ore_mine_sums_fade(ore_mine_sums * sums, double half_life_seconds, double elapsed_speech_seconds);

// ---- Atomic checksummed persistence ("ORMSUM01") ----------------------------
//
// Writes ONLY S (upper tri, double), T (float32 by default -> ~1.58 MB per
// bucket at D=512, K=256), tr_Szz (double), step/take counts, form CRC32, and
// integer UTC calendar days. Never writes pictures, audio, words, or time of day.

ore_status ore_mine_store_save(
    const char *          path,
    uint32_t              form_crc32,
    int                   is_whisper,
    uint64_t              take_count,
    const ore_mine_sums * train,
    const ore_mine_sums * val);

// Variant allowing caller to choose T storage precision on disk (t_as_f32: 1 or 0).
ore_status ore_mine_store_save_ex(
    const char *          path,
    uint32_t              form_crc32,
    int                   is_whisper,
    int                   t_as_f32,
    uint64_t              take_count,
    const ore_mine_sums * train,
    const ore_mine_sums * val);

ore_status ore_mine_store_load(
    const char *     path,
    uint32_t         expected_form_crc32,
    int *            out_is_whisper,
    uint64_t *       out_take_count,
    ore_mine_sums ** out_train,
    ore_mine_sums ** out_val,
    const char **    error);

ore_status      ore_mine_sums_save(const char * path, uint32_t form_crc32, const ore_mine_sums * sums);
ore_mine_sums * ore_mine_sums_load(const char * path, uint32_t expected_form_crc32, const char ** error);

// ---- Shipped mouth.eyes ("half") reader, Cholesky solver, judge, personal copy

// Reads the shipped "half.w" ([K][D]) and "half.b" ([K]) tensors from an
// EYES0001 file without modifying it.
ore_status ore_mine_eyes_read_half(
    const char *  eyes_path,
    int           expected_D,
    int           expected_K,
    float *       out_W,
    float *       out_b,
    const char ** error);

// Solves the personal "half" layer pulled toward (W0, b0) using double-precision
// Cholesky on (S + lambda * I) in centered coordinates x = [h - mean, 1].
// Pass W0 == NULL to use the form's embedded prior (requires ORE_MINE_FLAG_HAS_PRIOR).
ore_mine_map * ore_mine_solve_with_prior(
    const ore_mine_form * form,
    const ore_mine_sums * train,
    const float *         W0,
    const float *         b0,
    const char **         error);

// Reads (W0, b0) from `shipped_eyes_path` (untouched) and solves.
ore_mine_map * ore_mine_solve_for_eyes(
    const ore_mine_form * form,
    const ore_mine_sums * train,
    const char *          shipped_eyes_path,
    const char **         error);

// Solves using the form's embedded prior (requires ORE_MINE_FLAG_HAS_PRIOR).
ore_mine_map * ore_mine_solve(const ore_mine_form * form, const ore_mine_sums * train, const char ** error);

void ore_mine_map_close(ore_mine_map * map);

int            ore_mine_map_dim(const ore_mine_map * map);
int            ore_mine_map_aug_dim(const ore_mine_map * map);
int            ore_mine_map_target_dim(const ore_mine_map * map);
const double * ore_mine_map_theta(const ore_mine_map * map);        // [K][D+1] double in centered coords
const double * ore_mine_map_prior_theta(const ore_mine_map * map);  // [K][D+1] double shipped prior
const float *  ore_mine_map_weights_f32(const ore_mine_map * map);  // [K][D] float32 new "half.w"
const float *  ore_mine_map_bias_f32(const ore_mine_map * map);     // [K] float32 new "half.b"

// Evaluates sum_t ||z(t) - Theta x(t)||^2 = tr_Szz - 2 tr(Theta T) + tr(Theta S Theta')
// from sums alone in double precision.
ore_status ore_mine_eval_error(
    const ore_mine_sums * val,
    const double *        Theta,
    int                   D_aug,
    int                   K,
    double *              out_error);

// Judges candidate personal layer against its shipped prior on held-out `val` sums.
// `today_date_days` (UTC days since 1970-01-01) enforces `max_age_days` when > 0.
ore_status ore_mine_judge(
    const ore_mine_form *   form,
    const ore_mine_sums *   train,
    const ore_mine_sums *   val,
    const ore_mine_map *    candidate,
    int32_t                 today_date_days,
    ore_mine_judge_result * out);

// Writes a personal copy of `shipped_eyes_path` to `out_personal_eyes_path`
// atomically (same EYES0001 format, sizes, and speed; ONLY "half.w" and "half.b"
// updated) and removes any stale `<out_personal_eyes_path>.e1` cache.
// Never modifies `shipped_eyes_path`.
ore_status ore_mine_eyes_write_personal(
    const char *         shipped_eyes_path,
    const char *         out_personal_eyes_path,
    const ore_mine_map * map,
    const char **        error);

// Predicts out_z[t] = W_new * h_in[t] + b_new (zero heap allocation, NEON fast path).
ore_status ore_mine_map_predict(
    const ore_mine_map * map,
    const float *        h_in,
    int                  n_steps,
    int                  h_dim,
    float *              z_out,
    int                  z_dim);

// In-place linear map apply when D == K == dim: v[t] = W_new * v[t] + b_new.
ore_status ore_mine_map_apply(const ore_mine_map * map, float * vec_inout, int n_steps, int dim);

// Kernel selector for parity tests (ORE_MINE_KERNEL_*).
void         ore_mine_set_kernel_mode(int mode);
const char * ore_mine_kernel_name(void);

#ifdef __cplusplus
}
#endif

#endif  // ORE_MINE_H
