// ore_cleaner_internal.h - internal structs shared between ore_cleaner.c and
// ore_cleaner_metal.m. See include/ore_cleaner.h.
#ifndef ORE_CLEANER_INTERNAL_H
#define ORE_CLEANER_INTERNAL_H

#include "../include/ore_cleaner.h"
#include "ore_base.h"
#include "ore_internal.h"
#include "ore_metal.h"

#include <stddef.h>
#include <stdint.h>

#if ORE_HAS_METAL && !ORE_IOS
#define ORE_CLEANER_METAL 1
#else
#define ORE_CLEANER_METAL 0
#endif

enum {
    CL_MAX_BANDS   = 32,
    CL_MAX_LAYERS  = 16,
#if ORE_DESKTOP_X86
    CL_MAX_THREADS = 16,
#else  // ORE_DESKTOP_X86
    CL_MAX_THREADS = 4,
#endif  // ORE_DESKTOP_X86
    CL_WIN         = 512,
    CL_HOP         = 128,
    CL_BINS        = CL_WIN / 2 + 1,
    CL_MEL         = 80,
    CL_FRAME       = 400,
    CL_PARTS       = 8,
    CL_SAMPLE_MAX  = ORE_CLEANER_MAX_OWNER,
    // 30 minutes at 16 kHz: prevents signed int overflow in sample/frame counts.
    CL_MAX_TAKE    = 30 * 60 * ORE_CLEANER_SAMPLE_RATE,
};
#if ORE_DESKTOP_X86

typedef struct {
    int8_t *  q;
    float *   scale;
    int32_t * sum;
    int       k;
    int       n;
} cl_q8_mat;
#endif  // ORE_DESKTOP_X86

typedef struct {
    const float * scale;
    const float * shift;
    const float * in[2];
    const float * rec[2];
    const float * bias[2];
    const float * proj;
    const float * proj_bias;
#if ORE_DESKTOP_X86
    cl_q8_mat     in_q8[2];
    cl_q8_mat     rec_q8[2];
    cl_q8_mat     proj_q8;
#endif  // ORE_DESKTOP_X86
} cl_rnn_weights;

typedef struct {
    const float * scale;
    const float * shift;
    const float * w;
    const float * b;
} cl_band_in;

typedef struct {
    const float * scale;
    const float * shift;
    const float * w1;
    const float * b1;
    const float * w2;
    const float * b2;
    const float * w3;
    const float * b3;
#if ORE_DESKTOP_X86
    cl_q8_mat     w1_q8;
    cl_q8_mat     w2_q8;
#endif  // ORE_DESKTOP_X86
} cl_band_out;

typedef struct {
    const float * w;
    const float * b;
    const float * scale;
    const float * shift;
} cl_step;

typedef struct {
    cl_step       in;
    cl_step       part[CL_PARTS - 1];
    cl_step       out;
    const float * w1;
    const float * b1;
    const float * w2;
    const float * b2;
} cl_voice_block;

typedef struct {
    const float *  window;
    const float *  mel;
    const float *  w1;
    const float *  b1;
    const float *  w2;
    const float *  b2;
    const float *  scale;
    const float *  shift;
    const float *  last_w;
    const float *  last_b;
    cl_step        first;
    cl_step        all;
    cl_voice_block block[3];
} cl_voice_net;

typedef struct {
    double count;
    double sum;
    double squares;
} cl_running;

typedef struct ore_cleaner_metal ore_cleaner_metal;

struct ore_cleaner {
    ore_cleaner_shape sh;
    float *           data;
    int               width[CL_MAX_BANDS];
    int               max_width;
    float             tw_c[CL_WIN / 2];
    float             tw_s[CL_WIN / 2];
    cl_band_in        in[CL_MAX_BANDS];
    cl_band_out       out[CL_MAX_BANDS];
    const float *     owner_w;
    const float *     owner_b;
    cl_rnn_weights    time[CL_MAX_LAYERS];
    cl_rnn_weights    across[CL_MAX_LAYERS];
    cl_voice_net      voice;
    uint8_t *         voice_raw;
    size_t            voice_bytes;
    size_t            voice_floats;
    int               voice_small;
    int               has_voice;
#if ORE_DESKTOP_X86
    const ore_kernels * k;
    uint8_t *           q8_mem;
#endif  // ORE_DESKTOP_X86
#if ORE_CLEANER_METAL
    // Compact separator bytes kept when Metal avoids eager F32 separator unpack.
    uint8_t *           sep_raw;
    size_t              sep_bytes;
    size_t              sep_floats;
    int                 sep_small;
    float *             owner_mem;
    // Lazily created once per immutable ore_cleaner under a mutex in ore_cleaner_metal.m.
    ore_cleaner_metal * metal;
    int                 metal_tried;
#endif
};

struct ore_cleaner_take {
    const ore_cleaner * c;
    float *             who;
    float               win[CL_WIN];
    float               top;
    int                 top_set;
    int                 threads;
    int                 piece;
    int                 after;
    ore_status          failed;
    int                 finished;
    int (*abort_fn)(void *);
    void *              abort_user;
    int                 gpu_enabled;
    int                 used_gpu;

    // Sliding input buffer covering global samples [sound_base .. total_n).
    float *             sound;
    int                 sound_base;
    int                 sound_len;
    int                 sound_cap;
    int                 total_n;

    // Sliding STFT frames covering global frames [done .. frames).
    float *             re;
    float *             im;
    int                 frame_cap;
    int                 frames;
    int                 done;

    // Incremental overlap-add state for frames [0 .. ola_frame).
    float               ola_sum[CL_WIN];
    float               ola_w[CL_WIN];
    int                 ola_frame;
    float *             out_buf;
    int                 out_len;
    int                 out_cap;

    // Streaming statistics & forward LSTM state.
    cl_running *        in_seen;
    cl_running *        time_seen;
    cl_running *        out_seen;
    float *             state_h;
    float *             state_c;
#if ORE_DESKTOP_X86
    ore_pool *          pool;
#endif  // ORE_DESKTOP_X86
};

#if ORE_CLEANER_METAL
void ore_cleaner_metal_release(ore_cleaner_metal * m);
int  ore_cleaner_metal_supported(const ore_cleaner * c);
// Builds the graphics part now instead of at the first piece. Nothing happens where it exists or can't be had.
void ore_cleaner_metal_prepare(const ore_cleaner * c);
// Unpacks compact sep_raw into a caller-owned temporary ore_cleaner for Metal weight packing.
int  ore_cleaner_unpack_sep_for_metal(const ore_cleaner * c, ore_cleaner * dst);
void ore_cleaner_free_sep_for_metal(ore_cleaner * dst);
// Runs BSRNN (band_in -> layers*(time+across) -> band_out + mask) on Metal GPU,
// updating t->re, t->im, t->in_seen, t->time_seen, t->out_seen, t->state_h, t->state_c.
// Returns 1 on success, 0 if aborted via t->abort_fn, -1 to fall back to CPU.
int  ore_cleaner_metal_clean(ore_cleaner_take * t, int keep, int T);
#endif

#endif  // ORE_CLEANER_INTERNAL_H
