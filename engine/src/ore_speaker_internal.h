// ore_speaker_internal.h - internal structs shared between ore_speaker.c and
// ore_speaker_metal.m. See include/ore_speaker.h.
#ifndef ORE_SPEAKER_INTERNAL_H
#define ORE_SPEAKER_INTERNAL_H

#include "../include/ore_speaker.h"
#include "ore_internal.h"
#include "ore_kernels.h"
#include "ore_metal.h"
#include "ore_threads.h"

#if ORE_HAS_METAL && !ORE_IOS
#define ORE_SPEAKER_METAL 1
#else
#define ORE_SPEAKER_METAL 0
#endif

enum {
    SPK_BANDS     = 80,
    SPK_BINS      = 257,
    SPK_DIM       = ORE_SPEAKER_DIM,
    SPK_FC_IN     = 5120,
    SPK_CONV_N    = 36,
    SPK_MAX_NIN   = 9 * 256,   /* 2304: widest 3x3 conv input column count */
    SPK_MAX_OUT   = 256,       /* widest conv output channel count */
    SPK_SLAB_ROWS = 2 * ORE_FB /* 32 spatial positions per L2-resident slab */
};

typedef struct {
    int     inputs;
    int     outputs;
    int     kernel;
    float * weight; /* [outputs][kernel * kernel * inputs], row-major for gemm_f32 */
    float * bias;   /* [outputs] */
} spk_layer;

// What is known of a clip that is still growing (ore_speaker_work_ahead).
typedef struct {
    int     follows; /* somebody asked for it */
    float * pcm;     /* the clip so far */
    int     n_pcm, cap_pcm;
    float * mel;     /* [frame][SPK_BANDS], before levelling */
    int     n_mel, cap_mel;
    float * out;     /* [step][10 * SPK_DIM], what the network gives */
    int     settled; /* steps that no later sample can change */
    int     total;   /* and all steps of the clip that ends after n_whole samples */
    int     n_whole;
    int     cap_out;
} spk_ahead;

typedef struct ore_speaker_metal ore_speaker_metal;

struct ore_speaker {
    const ore_kernels * k;
    ore_pool *          pool;
    int                 n_threads;

    float               window[400];
    float               mel_weight[SPK_BANDS * SPK_BINS];
    float               mel_bias[SPK_BANDS];
    float *             fc_weight; /* [SPK_DIM][SPK_FC_IN] */
    float               fc_bias[SPK_DIM];
    spk_layer           conv[SPK_CONV_N];

    // Precomputed 512-point radix-2 FFT tables
    float               fft_cos[256];
    float               fft_sin[256];
    int                 bitrev[512];

    // Per-thread L2-resident packed im2col slab: [n_threads][SPK_SLAB_ROWS * SPK_MAX_NIN]
    // and L1-resident slab output buffer: [n_threads][SPK_SLAB_ROWS * SPK_MAX_OUT]
    // (safe for in-place ResNet residual addition when dst == skip).
    float *             slab_xp;
    float *             slab_y;
    // Reusable activation planes (grown lazily, freed on close)
    float *             plane_a;
    float *             plane_b;
    size_t              plane_cap; /* floats in plane_b; plane_a holds 2 * plane_cap */
    ore_speaker_voices  voices;    /* who spoke in the last rows */
    spk_ahead           ahead;

    int                 gpu_enabled;
    int                 used_gpu;
    int                 metal_tried;
    ore_speaker_metal * metal;
};

// Shared helpers for plain 80 ms FDDT statistics & mark validation (used by
// ore_speaker.c and ore_scribe.c's fused Voice-Locked Metal chain).
int ore_speaker_plain_step_stats(
    const float * samples,
    int           n_samples,
    int           t_out,
    float *       out_rel_energy,
    float *       out_voiced);
int ore_speaker_normalize_marks(
    const float * protos,
    const float * handicaps,
    int           n_protos,
    float         out_protos[ORE_SPEAKER_MAX_PROTOS][SPK_DIM],
    float         out_handicaps[ORE_SPEAKER_MAX_PROTOS]);
// Checks if `spk->ahead` holds settled ResNet steps matching `pcm[0..n_samples)`.
// Returns `done > 0` (number of settled 80 ms steps reusable at key-up), or 0.
int ore_speaker_ahead_snapshot(
    const ore_speaker * spk,
    const float *       pcm,
    int                 n_samples,
    int                 frames,
    int *               out_skip,
    int *               out_n_mel,
    const float **      out_mel,
    const float **      out_settled);

#if ORE_SPEAKER_METAL
int  ore_speaker_metal_supported(void);
void ore_speaker_metal_release(ore_speaker_metal * m);
void ore_speaker_metal_trim(ore_speaker_metal * m);
void ore_speaker_metal_invalidate_plane_b(ore_speaker * m);
// Standalone Metal plain FDDT (zero plane_b / embs CPU readback).
int  ore_speaker_metal_plain_fddt(
    ore_speaker * spk,
    const float * pcm,
    int           n_samples,
    int           frames,
    const float * norm_protos,
    const float * handicaps,
    int           n_protos,
    const float * rel_energy,
    const float * voiced,
    float *       out_fddt,
    int           max_steps,
    int           (*stop)(void *),
    void *        user);
#ifdef __OBJC__
#import <Metal/Metal.h>
// Private GPU scratch sizes (need0 returned, *out_need1 set) for
// `ore_speaker_metal_encode_plain_fddt` (and work-ahead tail stitching).
size_t ore_speaker_metal_plain_scratch(int frames, int t_out, size_t * out_need1);
size_t ore_speaker_metal_plain_ahead_scratch(int frames, int t_out, int done, int skip, size_t * out_need1);
// Encodes WeSpeaker GPU mel + CMVN + ResNet34-LM + short/long pooling + FC +
// L2 norm + `spk_embs_to_plain_fddt` onto an existing compute encoder `enc`,
// reusing shared scratch `(sc0, sc1)` and pre-uploaded `pcm_buf`, writing
// `[t_out][4]` plain FDDT directly into `out_fddt_buf` with zero CPU stop.
int    ore_speaker_metal_encode_plain_fddt(
    ore_speaker *                spk,
    id<MTLComputeCommandEncoder> enc,
    id<MTLBuffer>                sc0,
    id<MTLBuffer>                sc1,
    id<MTLBuffer>                pcm_buf,
    size_t                       pcm_off,
    int                          frames,
    const float *                norm_protos,
    const float *                handicaps,
    int                          n_protos,
    const float *                rel_energy,
    const float *                voiced,
    id<MTLBuffer>                out_fddt_buf,
    size_t                       out_fddt_off);
// Work-ahead variant: reuses `done` settled ResNet steps (`settled_out[done][10][256]`)
// and `n_mel_avail` cached raw mel rows (`mel_rows[n_mel_avail][80]`), running
// ResNet34-LM on only the unsettled tail `[skip*8 .. frames)` inside the same `enc`.
int    ore_speaker_metal_encode_plain_fddt_ahead(
    ore_speaker *                spk,
    id<MTLComputeCommandEncoder> enc,
    id<MTLBuffer>                sc0,
    id<MTLBuffer>                sc1,
    id<MTLBuffer>                pcm_buf,
    size_t                       pcm_off,
    int                          frames,
    int                          done,
    int                          skip,
    int                          n_mel_avail,
    const float *                mel_rows,
    const float *                settled_out,
    const float *                norm_protos,
    const float *                handicaps,
    int                          n_protos,
    const float *                rel_energy,
    const float *                voiced,
    id<MTLBuffer>                out_fddt_buf,
    size_t                       out_fddt_off);
#endif
// Computes raw log-mel frames [first_frame .. frames) into row-major `mel_rows[frames][80]`
// using the exact same GPU `spk_mel_fft512` kernel as `ore_speaker_metal_full`.
int  ore_speaker_metal_mel_rows(
    ore_speaker * m,
    const float * pcm,
    int           n_samples,
    int           first_frame,
    int           frames,
    float *       mel_rows);
// Runs GPU CMVN over row-major `mel_rows[frames][80]` -> slices [slice_from .. slice_to) ->
// ResNet34-LM -> optional batched window pooling + FC + L2 norm in ONE command buffer.
int  ore_speaker_metal_from_mel_rows(
    ore_speaker * m,
    const float * mel_rows,
    int           frames,
    int           cmvn_win,
    int           slice_from,
    int           slice_to,
    float *       out_b,
    const int *   ranges_lo,
    const int *   ranges_hi,
    int           n_ranges,
    float *       out_embs,
    int           (*stop)(void *),
    void *        user);
// Runs ResNet34-LM on Metal from levelled features [80][frames] FP32 in `feat_in` to
// [10][t_out][256] FP32 in `out_b`, optionally fusing batched window pooling + FC + L2 norm.
int  ore_speaker_metal_resnet(
    ore_speaker * m,
    const float * feat_in,
    int           frames,
    float *       out_b,
    const int *   ranges_lo,
    const int *   ranges_hi,
    int           n_ranges,
    float *       out_embs,
    int           (*stop)(void *),
    void *        user);
// Runs fused GPU frontend (512-pt FFT mel + sliding CMVN) + ResNet34-LM + optional
// batched window pooling + FC + L2 norm in ONE command buffer (or 4 per-stage
// command buffers when `stop != NULL`).
int  ore_speaker_metal_full(
    ore_speaker * m,
    const float * pcm,
    int           n_samples,
    int           frames,
    int           cmvn_win,
    float *       out_b,
    const int *   ranges_lo,
    const int *   ranges_hi,
    int           n_ranges,
    float *       out_embs,
    int           (*stop)(void *),
    void *        user);
// Projects arbitrary `[ranges_lo[i], ranges_hi[i])` step ranges over `plane_b`
// (`[10][t_out][256]` FP32) in one GPU batch into `out_embs[n_ranges][256]`.
int  ore_speaker_metal_project_ranges(
    ore_speaker * m,
    const float * plane_b,
    int           t_out,
    const int *   ranges_lo,
    const int *   ranges_hi,
    int           n_ranges,
    float *       out_embs);
#endif

#endif  // ORE_SPEAKER_INTERNAL_H
