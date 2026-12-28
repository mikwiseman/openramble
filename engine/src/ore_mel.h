// ore_mel.h - log-mel features, as NeMo's preprocessor computes them for the
// Parakeet models: pre-emphasis, zero-padded centred frames, Hann window,
// power spectrum, Slaney mel filterbank, log, and per-feature normalization.
#ifndef ORE_MEL_H
#define ORE_MEL_H

#include "ore_base.h"

typedef struct {
    int     sample_rate, n_fft, win_length, hop_length, n_mels;
    float   pre_emphasis, f_min, f_max;
    int     n_freq;      // n_fft / 2 + 1
    double * window;     // [n_fft], the window centred in the FFT frame
    float *  fb;         // [n_mels][n_freq]
    int *    fb_lo;      // first and one-past-last nonzero bin of each filter
    int *    fb_hi;
} ore_mel;

// Returns 0 when the settings are unsupported or memory runs out.
int  ore_mel_init(ore_mel * m, int sample_rate, int n_fft, int win_length, int hop_length, int n_mels, float f_min,
                  float f_max, float pre_emphasis);
void ore_mel_free(ore_mel * m);

// Frames for n samples: n / hop + 1.
int ore_mel_frames(const ore_mel * m, int n_samples);

struct ore_pool;

// out[m * n_frames + t], n_mels rows. The last frame is zero (it is padding);
// the statistics cover the frames before it. Returns 0 on bad input (fewer
// than two frames) or when memory runs out.
int ore_mel_compute(const ore_mel * m, const float * pcm, int n_samples, float * out);
// Same computation, parallelized across `pool` when non-NULL (bit-identical).
int ore_mel_compute_pool(const ore_mel * m, const float * pcm, int n_samples, float * out, struct ore_pool * pool);

// Incremental log-mel accumulator: computes immutable per-frame log-mel features
// while speech is arriving so key-up only runs FFTs on the final tail frames and
// normalizes once. Output is bit-identical to ore_mel_compute_pool.
typedef struct {
    const ore_mel * m;
    float *         log_mel;     // [cap_frames][n_mels] row-major per frame
    int             done_frames; // frames already computed
    int             cap_frames;
    float *         ring;        // tiny sliding sample window (~2 KB) for chunked feeding
    int             ring_cap;
    int             ring_len;
    int             ring_base;   // global sample index of ring[0]
    int             fed_samples; // total samples covered by fed prefix/chunks
    uint64_t        fp_hash;     // exact 64-bit content hash over pcm[0..fed_samples)
} ore_mel_stream;

void ore_mel_stream_init(ore_mel_stream * st, const ore_mel * m);
void ore_mel_stream_reset(ore_mel_stream * st);
void ore_mel_stream_free(ore_mel_stream * st);
// Computes raw log-mel for every frame whose samples are all present in pcm[0..n_avail).
int  ore_mel_stream_feed(ore_mel_stream * st, const float * pcm, int n_avail, struct ore_pool * pool);
// Appends an incremental live audio chunk without keeping a full copy of the audio.
int  ore_mel_stream_feed_chunk(ore_mel_stream * st, const float * chunk, int n_chunk, struct ore_pool * pool);
// Finishes remaining tail frames and writes per-feature-normalized [n_mels][n_frames] into `out`.
// Automatically verifies sample checkpoints against `pcm` and falls back to exact batch mel on mismatch.
int  ore_mel_stream_finish(ore_mel_stream * st, const float * pcm, int n_total, float * out, struct ore_pool * pool);

#endif  // ORE_MEL_H
