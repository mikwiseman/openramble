// ore_cleaner_metal.m - Apple Silicon Metal backend for WeSep BSRNN voice cleaner.
//
// Shares the single MTLDevice, MTLCommandQueue, compiled MTLLibrary, and private
// GPU scratch pool from ore_metal_core.m across Voice 5.1, Ear, Scribe, and Cleaner.
//
// Design:
//   - Zero transpose passes and zero U[B][T][W] copy: across LayerNorm reads X[t][B][W]
//     contiguously and packs N_h[B][bn][W]; across input/projection run as 2 giant GEMMs
//     per tile (with direct 2D scatter add back into X[t][B][W]).
//   - Gate-interleaved (4 hidden units x 4 gates = 16 cols/tile) FP16 W_rec and FP16 X_in,
//     processed by a 64-thread 32x16 simdgroup MMA BiLSTM step kernel (128 TGs per time step
//     for B=32, H=256), preserving ~70 dB waveform SNR vs CPU FP32.
#include "ore_cleaner_internal.h"

#if ORE_CLEANER_METAL

#if !__has_feature(objc_arc)
#error "ore_cleaner_metal.m must be compiled with ARC (-fobjc-arc)"
#endif

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#include "ore_metal_core.h"

typedef struct {
    uint32_t M, N, K, K_pad, a_stride, out_stride, mode, a_is_f32;
    uint32_t scatter_bn, scatter_b0, scatter_B, pad0;
} cl_gemm_params;

typedef struct { uint32_t B, H, H_pad, x_in_off0, x_in_off1, y_off0, y_off1, save_state; } cl_lstm_params;
typedef struct { uint32_t T, B, W, keep, stride_t, stride_b, t_off, bn; } cl_norm_params;
typedef struct { uint32_t at, w, in_off, scale_off, shift_off, pad0, pad1, pad2; } cl_band_meta;
typedef struct { uint32_t keep, at, w, bins; } cl_mask_params;
typedef struct { uint32_t B, H, H_pad, has_init; } cl_state_params;
typedef struct { float count_hi, count_lo, sum_hi, sum_lo, sq_hi, sq_lo; } cl_run_stats;

typedef struct {
    size_t scale_off;
    size_t shift_off;
    size_t in_w_off[2];     // [4*H_pad][W_pad] half, 4-unit gate-interleaved
    size_t rec_w_off;       // [2][4*H_pad][H_pad] half, 4-unit gate-interleaved
    size_t bias_off[2];     // [4*H_pad] float, 4-unit gate-interleaved
    size_t proj_fwd_off;    // [W][H_pad] half
    size_t proj_bwd_off;    // [W][H_pad] half
    size_t proj_bias_off;   // [W] float
} cl_rnn_gpu;

typedef struct {
    size_t   scale_off;     // [2*w] float
    size_t   shift_off;     // [2*w] float
    size_t   w_off;         // [W][K_pad] half
    size_t   b_off;         // [W] float
    uint32_t k_pad;
} cl_band_in_gpu;

typedef struct {
    size_t scale_off;       // [W] float
    size_t shift_off;       // [W] float
    size_t w1_off;          // [M][W_pad] half
    size_t b1_off;          // [M] float
    size_t w2_off;          // [M][M_pad] half
    size_t b2_off;          // [M] float
    size_t w3_off;          // [4*w][M_pad] half
    size_t b3_off;          // [4*w] float
} cl_band_out_gpu;

@interface OreCleanerMetal : NSObject {
@public
    id<MTLDevice>                device;
    id<MTLCommandQueue>          queue;
    id<MTLComputePipelineState>  pso_gemm;
    id<MTLComputePipelineState>  pso_lstm;
    id<MTLComputePipelineState>  pso_init_state;
    id<MTLComputePipelineState>  pso_norm_time;
    id<MTLComputePipelineState>  pso_norm_across;
    id<MTLComputePipelineState>  pso_band_in_norm;
    id<MTLComputePipelineState>  pso_band_out_norm;
    id<MTLComputePipelineState>  pso_band_out_mask;

    id<MTLBuffer>                weights_h;  // all 2D separator matrices in FP16
    id<MTLBuffer>                vecs_f;     // FP32 scales, shifts, biases
    id<MTLBuffer>                band_in_meta;
    id<MTLBuffer>                band_out_meta;

    uint32_t                     w_pad;
    uint32_t                     h_pad;
    uint32_t                     m_pad;
    uint32_t                     band_in_total_cols;
    cl_band_in_gpu               band_in[CL_MAX_BANDS];
    cl_band_out_gpu              band_out[CL_MAX_BANDS];
    cl_rnn_gpu                   time_rnn[CL_MAX_LAYERS];
    cl_rnn_gpu                   across_rnn[CL_MAX_LAYERS];
}
@end

@implementation OreCleanerMetal
@end

static pthread_mutex_t k_cleaner_metal_mu = PTHREAD_MUTEX_INITIALIZER;

static size_t align256(size_t n) { return (n + 255u) & ~(size_t) 255u; }
static uint32_t pad32(int n) { return (uint32_t) ((n + 31) & ~31); }

static uint16_t f32_to_f16(float x) {
    return ore_f32_to_f16(x);
}

static void split_double_to_f2(double v, float * hi, float * lo) {
    const float h = (float) v;
    const float l = (float) (v - (double) h);
    *hi = h;
    *lo = l;
}

static double join_f2_to_double(float hi, float lo) {
    return (double) hi + (double) lo;
}

static id<MTLComputePipelineState> make_pso(id<MTLDevice> dev, id<MTLLibrary> lib, NSString * name) {
    id<MTLFunction> fn = [lib newFunctionWithName:name];
    if (!fn) return nil;
    NSError * err = nil;
    return [dev newComputePipelineStateWithFunction:fn error:&err];
}

// Packs row-major src[K][N] into transposed dst[N][K_pad] half (zero-padded in K).
static void pack_mat_t(const float * src, int K, int N, uint32_t K_pad, uint16_t * dst) {
    memset(dst, 0, (size_t) N * (size_t) K_pad * sizeof(uint16_t));
    for (int n = 0; n < N; ++n) {
        uint16_t * row = dst + (size_t) n * (size_t) K_pad;
        for (int k = 0; k < K; ++k) {
            row[k] = f32_to_f16(src[(size_t) k * (size_t) N + (size_t) n]);
        }
    }
}

// Packs src[K][4*H] into 4-unit gate-interleaved transposed dst[4*H_pad][K_pad] half:
// row (u_tile * 16 + gate * 4 + u) corresponds to original col (gate * H + u_tile * 4 + u).
static void pack_gates_mat_t_u4(const float * src, int K, int H, uint32_t K_pad, uint32_t H_pad, uint16_t * dst) {
    memset(dst, 0, (size_t) (4u * H_pad) * (size_t) K_pad * sizeof(uint16_t));
    const int n_tiles = (H + 3) / 4;
    const int G       = 4 * H;
    for (int ut = 0; ut < n_tiles; ++ut) {
        for (int gate = 0; gate < 4; ++gate) {
            for (int u = 0; u < 4; ++u) {
                const int gh = ut * 4 + u;
                if (gh >= H) continue;
                const uint32_t dst_row = (uint32_t) ut * 16u + (uint32_t) gate * 4u + (uint32_t) u;
                const int      src_col = gate * H + gh;
                uint16_t *     row     = dst + (size_t) dst_row * (size_t) K_pad;
                for (int k = 0; k < K; ++k) {
                    row[k] = f32_to_f16(src[(size_t) k * (size_t) G + (size_t) src_col]);
                }
            }
        }
    }
}

static void pack_gates_bias_u4(const float * src, int H, uint32_t H_pad, float * dst) {
    memset(dst, 0, (size_t) (4u * H_pad) * sizeof(float));
    const int n_tiles = (H + 3) / 4;
    for (int ut = 0; ut < n_tiles; ++ut) {
        for (int gate = 0; gate < 4; ++gate) {
            for (int u = 0; u < 4; ++u) {
                const int gh = ut * 4 + u;
                if (gh >= H) continue;
                dst[(size_t) ut * 16u + (size_t) gate * 4u + (size_t) u] = src[gate * H + gh];
            }
        }
    }
}

int ore_cleaner_metal_supported(const ore_cleaner * c) {
    if (!c) return 0;
    const ore_cleaner_shape * sh = &c->sh;
    if (sh->width_dim < 16 || sh->hidden < 16 || sh->mask < 16) return 0;
    if ((sh->width_dim % 16) != 0 || (sh->hidden % 16) != 0 || (sh->mask % 16) != 0) return 0;
    return ore_metal_core_device() != nil ? 1 : 0;
}

static OreCleanerMetal * get_or_create_metal(const ore_cleaner * c_const) {
    if (!ore_cleaner_metal_supported(c_const)) return nil;
    ore_cleaner * c = (ore_cleaner *) c_const;
    pthread_mutex_lock(&k_cleaner_metal_mu);
    if (c->metal_tried) {
        OreCleanerMetal * existing = (__bridge OreCleanerMetal *) c->metal;
        pthread_mutex_unlock(&k_cleaner_metal_mu);
        return existing;
    }
    c->metal_tried = 1;
    OreCleanerMetal * z = nil;
    @autoreleasepool {
        id<MTLDevice>       dev = ore_metal_core_device();
        id<MTLCommandQueue> q   = ore_metal_core_queue();
        id<MTLLibrary>      lib = ore_metal_core_library();
        if (!dev || !q || !lib) goto done;

        z = [[OreCleanerMetal alloc] init];
        z->device            = dev;
        z->queue             = q;
        z->pso_gemm          = make_pso(dev, lib, @"cl_gemm_f16");
        z->pso_lstm          = make_pso(dev, lib, @"cl_lstm_step_f16");
        z->pso_init_state    = make_pso(dev, lib, @"cl_init_state");
        z->pso_norm_time     = make_pso(dev, lib, @"cl_norm_time");
        z->pso_norm_across   = make_pso(dev, lib, @"cl_norm_across");
        z->pso_band_in_norm  = make_pso(dev, lib, @"cl_band_in_norm");
        z->pso_band_out_norm = make_pso(dev, lib, @"cl_band_out_norm");
        z->pso_band_out_mask = make_pso(dev, lib, @"cl_band_out_mask");
        if (!z->pso_gemm || !z->pso_lstm || !z->pso_init_state || !z->pso_norm_time ||
            !z->pso_norm_across || !z->pso_band_in_norm || !z->pso_band_out_norm ||
            !z->pso_band_out_mask) {
            z = nil;
            goto done;
        }

        const int bands  = c->sh.bands;
        const int W      = c->sh.width_dim;
        const int H      = c->sh.hidden;
        const int layers = c->sh.layers;
        const int M      = c->sh.mask;
        z->w_pad         = pad32(W);
        z->h_pad         = pad32(H);
        z->m_pad         = pad32(M);

        // Pass 1: size FP16 weights and FP32 vector buffer.
        size_t h_elems  = 0;
        size_t f_elems  = 0;
        uint32_t in_col_off = 0;
        for (int k = 0; k < bands; ++k) {
            const int      dim   = 2 * c->width[k];
            const uint32_t k_pad = pad32(dim);
            z->band_in[k].k_pad     = k_pad;
            z->band_in[k].scale_off = f_elems; f_elems += (size_t) dim;
            z->band_in[k].shift_off = f_elems; f_elems += (size_t) dim;
            z->band_in[k].b_off     = f_elems; f_elems += (size_t) W;
            h_elems = (h_elems + 127u) & ~(size_t) 127u;
            z->band_in[k].w_off = h_elems;
            h_elems += (size_t) W * (size_t) k_pad;
            in_col_off += (uint32_t) dim;
        }
        z->band_in_total_cols = in_col_off;

        for (int l = 0; l < layers; ++l) {
            for (int kind = 0; kind < 2; ++kind) {
                cl_rnn_gpu * rg = kind ? &z->across_rnn[l] : &z->time_rnn[l];
                rg->scale_off = f_elems; f_elems += (size_t) W;
                rg->shift_off = f_elems; f_elems += (size_t) W;
                for (int d = 0; d < 2; ++d) {
                    rg->bias_off[d] = f_elems; f_elems += (size_t) (4u * z->h_pad);
                }
                rg->proj_bias_off = f_elems; f_elems += (size_t) W;

                for (int d = 0; d < 2; ++d) {
                    h_elems = (h_elems + 127u) & ~(size_t) 127u;
                    rg->in_w_off[d] = h_elems;
                    h_elems += (size_t) (4u * z->h_pad) * (size_t) z->w_pad;
                }
                h_elems = (h_elems + 127u) & ~(size_t) 127u;
                rg->rec_w_off = h_elems;
                h_elems += 2u * (size_t) (4u * z->h_pad) * (size_t) z->h_pad;

                h_elems = (h_elems + 127u) & ~(size_t) 127u;
                rg->proj_fwd_off = h_elems;
                h_elems += (size_t) W * (size_t) z->h_pad;

                h_elems = (h_elems + 127u) & ~(size_t) 127u;
                rg->proj_bwd_off = h_elems;
                h_elems += (size_t) W * (size_t) z->h_pad;
            }
        }

        for (int k = 0; k < bands; ++k) {
            const int bw = 4 * c->width[k];
            z->band_out[k].scale_off = f_elems; f_elems += (size_t) W;
            z->band_out[k].shift_off = f_elems; f_elems += (size_t) W;
            z->band_out[k].b1_off    = f_elems; f_elems += (size_t) M;
            z->band_out[k].b2_off    = f_elems; f_elems += (size_t) M;
            z->band_out[k].b3_off    = f_elems; f_elems += (size_t) bw;

            h_elems = (h_elems + 127u) & ~(size_t) 127u;
            z->band_out[k].w1_off = h_elems; h_elems += (size_t) M * (size_t) z->w_pad;
            h_elems = (h_elems + 127u) & ~(size_t) 127u;
            z->band_out[k].w2_off = h_elems; h_elems += (size_t) M * (size_t) z->m_pad;
            h_elems = (h_elems + 127u) & ~(size_t) 127u;
            z->band_out[k].w3_off = h_elems; h_elems += (size_t) bw * (size_t) z->m_pad;
        }

        z->weights_h     = [dev newBufferWithLength:align256(h_elems * sizeof(uint16_t)) options:MTLResourceStorageModeShared];
        z->vecs_f        = [dev newBufferWithLength:align256(f_elems * sizeof(float)) options:MTLResourceStorageModeShared];
        z->band_in_meta  = [dev newBufferWithLength:align256((size_t) bands * sizeof(cl_band_meta)) options:MTLResourceStorageModeShared];
        z->band_out_meta = [dev newBufferWithLength:align256((size_t) bands * sizeof(cl_band_meta)) options:MTLResourceStorageModeShared];
        if (!z->weights_h || !z->vecs_f || !z->band_in_meta || !z->band_out_meta) {
            z = nil;
            goto done;
        }

        uint16_t *     hp     = (uint16_t *) [z->weights_h contents];
        float *        fp     = (float *) [z->vecs_f contents];
        cl_band_meta * in_m   = (cl_band_meta *) [z->band_in_meta contents];
        cl_band_meta * out_m  = (cl_band_meta *) [z->band_out_meta contents];
        memset(hp, 0, h_elems * sizeof(uint16_t));
        memset(fp, 0, f_elems * sizeof(float));

        ore_cleaner         tmp_sep;
        int                 unpacked_tmp = 0;
        const ore_cleaner * src_c        = c;
        if (!c->data && c->sep_raw) {
            if (!ore_cleaner_unpack_sep_for_metal(c, &tmp_sep)) {
                z = nil;
                goto done;
            }
            unpacked_tmp = 1;
            src_c        = &tmp_sep;
        }

        uint32_t at = 0, col_acc = 0;
        for (int k = 0; k < bands; ++k) {
            const int dim = 2 * src_c->width[k];
            memcpy(fp + z->band_in[k].scale_off, src_c->in[k].scale, (size_t) dim * sizeof(float));
            memcpy(fp + z->band_in[k].shift_off, src_c->in[k].shift, (size_t) dim * sizeof(float));
            memcpy(fp + z->band_in[k].b_off,     src_c->in[k].b,     (size_t) W * sizeof(float));
            pack_mat_t(src_c->in[k].w, dim, W, z->band_in[k].k_pad, hp + z->band_in[k].w_off);

            in_m[k] = (cl_band_meta) {
                at, (uint32_t) src_c->width[k], col_acc,
                (uint32_t) z->band_in[k].scale_off, (uint32_t) z->band_in[k].shift_off, 0, 0, 0
            };
            out_m[k] = (cl_band_meta) {
                at, (uint32_t) src_c->width[k], 0,
                (uint32_t) z->band_out[k].scale_off, (uint32_t) z->band_out[k].shift_off, 0, 0, 0
            };
            at      += (uint32_t) src_c->width[k];
            col_acc += (uint32_t) dim;
        }

        for (int l = 0; l < layers; ++l) {
            for (int kind = 0; kind < 2; ++kind) {
                const cl_rnn_weights * rw = kind ? &src_c->across[l] : &src_c->time[l];
                const cl_rnn_gpu *     rg = kind ? &z->across_rnn[l] : &z->time_rnn[l];
                memcpy(fp + rg->scale_off,     rw->scale,     (size_t) W * sizeof(float));
                memcpy(fp + rg->shift_off,     rw->shift,     (size_t) W * sizeof(float));
                memcpy(fp + rg->proj_bias_off, rw->proj_bias, (size_t) W * sizeof(float));
                for (int d = 0; d < 2; ++d) {
                    pack_gates_bias_u4(rw->bias[d], H, z->h_pad, fp + rg->bias_off[d]);
                    pack_gates_mat_t_u4(rw->in[d], W, H, z->w_pad, z->h_pad, hp + rg->in_w_off[d]);
                    const size_t rec_off = rg->rec_w_off + (size_t) d * (size_t) (4u * z->h_pad) * (size_t) z->h_pad;
                    pack_gates_mat_t_u4(rw->rec[d], H, H, z->h_pad, z->h_pad, hp + rec_off);
                }
                pack_mat_t(rw->proj,                           H, W, z->h_pad, hp + rg->proj_fwd_off);
                pack_mat_t(rw->proj + (size_t) H * (size_t) W, H, W, z->h_pad, hp + rg->proj_bwd_off);
            }
        }

        for (int k = 0; k < bands; ++k) {
            const int bw = 4 * src_c->width[k];
            memcpy(fp + z->band_out[k].scale_off, src_c->out[k].scale, (size_t) W * sizeof(float));
            memcpy(fp + z->band_out[k].shift_off, src_c->out[k].shift, (size_t) W * sizeof(float));
            memcpy(fp + z->band_out[k].b1_off,    src_c->out[k].b1,    (size_t) M * sizeof(float));
            memcpy(fp + z->band_out[k].b2_off,    src_c->out[k].b2,    (size_t) M * sizeof(float));
            memcpy(fp + z->band_out[k].b3_off,    src_c->out[k].b3,    (size_t) bw * sizeof(float));
            pack_mat_t(src_c->out[k].w1, W, M,  z->w_pad, hp + z->band_out[k].w1_off);
            pack_mat_t(src_c->out[k].w2, M, M,  z->m_pad, hp + z->band_out[k].w2_off);
            pack_mat_t(src_c->out[k].w3, M, bw, z->m_pad, hp + z->band_out[k].w3_off);
        }

        if (unpacked_tmp) ore_cleaner_free_sep_for_metal(&tmp_sep);

        c->metal = (ore_cleaner_metal *) CFBridgingRetain(z);
    }
done:
    pthread_mutex_unlock(&k_cleaner_metal_mu);
    return z;
}

void ore_cleaner_metal_prepare(const ore_cleaner * c) { (void) get_or_create_metal(c); }

void ore_cleaner_metal_release(ore_cleaner_metal * m) {
    if (!m) return;
    @autoreleasepool {
        OreCleanerMetal * z = (__bridge_transfer OreCleanerMetal *) m;
        (void) z;
    }
}

static void encode_gemm(
    id<MTLComputeCommandEncoder> enc,
    OreCleanerMetal *            z,
    id<MTLBuffer>                a_h, size_t a_h_off,
    id<MTLBuffer>                a_f, size_t a_f_off,
    size_t                       w_elem_off,
    size_t                       b_elem_off,
    id<MTLBuffer>                who_buf, size_t who_off,
    id<MTLBuffer>                y_h, size_t y_h_off,
    id<MTLBuffer>                y_f, size_t y_f_off,
    uint32_t M, uint32_t N, uint32_t K, uint32_t K_pad,
    uint32_t a_stride, uint32_t out_stride, uint32_t mode, uint32_t a_is_f32,
    uint32_t scatter_bn, uint32_t scatter_b0, uint32_t scatter_B
) {
    cl_gemm_params p = {
        M, N, K, K_pad, a_stride, out_stride, mode, a_is_f32,
        scatter_bn, scatter_b0, scatter_B, 0u
    };
    [enc setComputePipelineState:z->pso_gemm];
    [enc setBuffer:a_h          offset:a_h_off                        atIndex:0];
    [enc setBuffer:a_f          offset:a_f_off                        atIndex:1];
    [enc setBuffer:z->weights_h offset:w_elem_off * sizeof(uint16_t)  atIndex:2];
    [enc setBuffer:z->vecs_f    offset:b_elem_off * sizeof(float)     atIndex:3];
    [enc setBuffer:who_buf      offset:who_off                        atIndex:4];
    [enc setBuffer:y_h          offset:y_h_off                        atIndex:5];
    [enc setBuffer:y_f          offset:y_f_off                        atIndex:6];
    [enc setBytes:&p length:sizeof(p) atIndex:7];
    [enc dispatchThreadgroups:MTLSizeMake((N + 63u) / 64u, (M + 31u) / 32u, 1)
        threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
}

static int cl_metal_aborted(const ore_cleaner_take * t) {
    return t && t->abort_fn && t->abort_fn(t->abort_user) != 0;
}

int ore_cleaner_metal_clean(ore_cleaner_take * t, int keep, int T) {
    if (!t || !t->c || keep <= 0 || T <= 0 || keep > T) return -1;
    if (cl_metal_aborted(t)) return 0;

    OreCleanerMetal * z = get_or_create_metal(t->c);
    if (!z) return -1;

    @autoreleasepool {
        const ore_cleaner * c      = t->c;
        const int           bands  = c->sh.bands;
        const int           W      = c->sh.width_dim;
        const int           H      = c->sh.hidden;
        const int           layers = c->sh.layers;
        const int           M      = c->sh.mask;
        const uint32_t      h_pad  = z->h_pad;
        const uint32_t      w_pad  = z->w_pad;
        const uint32_t      m_pad  = z->m_pad;

        enum { S_STRIP = 128, B_TILE = 128, OUT_TILE = 256 };
        const int max_b_lstm = ORE_MAX(bands, ORE_MIN(T, B_TILE));
        const int s_strip    = ORE_MIN(T, S_STRIP);
        const int b_tile     = ORE_MIN(T, B_TILE);
        const int out_tile   = ORE_MIN(keep, OUT_TILE);

        // Layout inside shared private GPU scratch pair (buf0, buf1):
        // buf0: X[T][B][W] float | N_h[T][B][W] half (also reused by across & band_out) | band_in_h
        const size_t x_bytes       = align256((size_t) T * (size_t) bands * (size_t) W * sizeof(float));
        const size_t n_bytes       = align256((size_t) T * (size_t) bands * (size_t) W * sizeof(uint16_t));
        const size_t bin_h_bytes   = align256((size_t) T * (size_t) z->band_in_total_cols * sizeof(uint16_t));
        const size_t off_x         = 0;
        const size_t off_nh        = off_x + x_bytes;
        const size_t off_bin_h     = off_nh + n_bytes;
        const size_t need0         = off_bin_h + bin_h_bytes;

        // buf1: X_in (half) | Y_strip (half) | H_buf[2] (half) | C_state (float) | band_out temp
        const size_t xin_time      = 2u * (size_t) s_strip * (size_t) bands * (size_t) (4u * h_pad);
        const size_t xin_across    = 2u * (size_t) bands * (size_t) b_tile * (size_t) (4u * h_pad);
        const size_t xin_bytes     = align256(ORE_MAX(xin_time, xin_across) * sizeof(uint16_t));
        const size_t ys_time       = 2u * (size_t) s_strip * (size_t) bands * (size_t) h_pad;
        const size_t ys_across     = 2u * (size_t) bands * (size_t) b_tile * (size_t) h_pad;
        const size_t ys_bytes      = align256(ORE_MAX(ys_time, ys_across) * sizeof(uint16_t));
        const size_t h_one_bytes   = align256(2u * (size_t) max_b_lstm * (size_t) h_pad * sizeof(uint16_t));
        const size_t c_bytes       = align256(2u * (size_t) max_b_lstm * (size_t) H * sizeof(float));
        const size_t bo_a_bytes    = align256((size_t) out_tile * (size_t) M * sizeof(uint16_t));
        const size_t bo_b_bytes    = align256((size_t) out_tile * (size_t) M * sizeof(uint16_t));
        const size_t bo_q_bytes    = align256((size_t) out_tile * (size_t) (4 * c->max_width) * sizeof(float));

        const size_t off_xin       = 0;
        const size_t off_ys        = off_xin + xin_bytes;
        const size_t off_h0        = off_ys + ys_bytes;
        const size_t off_h1        = off_h0 + h_one_bytes;
        const size_t off_c         = off_h1 + h_one_bytes;
        const size_t off_bo_a      = 0;
        const size_t off_bo_b      = off_bo_a + bo_a_bytes;
        const size_t off_bo_q      = off_bo_b + bo_b_bytes;
        const size_t need1         = ORE_MAX(off_c + c_bytes, off_bo_q + bo_q_bytes);

        ore_metal_scratch scratch;
        if (!ore_metal_scratch_acquire(need0, need1, &scratch)) return -1;

        // Shared CPU<->GPU I/O buffer for re, im, who, running stats, and forward LSTM state.
        const size_t re_bytes      = align256((size_t) T * (size_t) CL_BINS * sizeof(float));
        const size_t who_bytes     = align256((size_t) W * sizeof(float));
        const size_t n_in_seen     = (size_t) bands;
        const size_t n_time_seen   = (size_t) layers * (size_t) bands;
        const size_t n_out_seen    = (size_t) bands;
        const size_t stats_bytes   = align256((n_in_seen + n_time_seen + n_out_seen) * sizeof(cl_run_stats));
        const size_t st_bytes      = align256((size_t) layers * (size_t) bands * (size_t) H * sizeof(float));
        const size_t io_re_off     = 0;
        const size_t io_im_off     = io_re_off + re_bytes;
        const size_t io_who_off    = io_im_off + re_bytes;
        const size_t io_stats_off  = io_who_off + who_bytes;
        const size_t io_sth_off    = io_stats_off + stats_bytes;
        const size_t io_stc_off    = io_sth_off + st_bytes;
        const size_t io_total      = io_stc_off + st_bytes;

        id<MTLBuffer> io_buf = [z->device newBufferWithLength:io_total options:MTLResourceStorageModeShared];
        if (!io_buf) {
            ore_metal_scratch_release(&scratch, 0);
            return -1;
        }

        uint8_t * io_ptr = (uint8_t *) [io_buf contents];
        memcpy(io_ptr + io_re_off,  t->re,  (size_t) T * (size_t) CL_BINS * sizeof(float));
        memcpy(io_ptr + io_im_off,  t->im,  (size_t) T * (size_t) CL_BINS * sizeof(float));
        memcpy(io_ptr + io_who_off, t->who, (size_t) W * sizeof(float));
        memcpy(io_ptr + io_sth_off, t->state_h, (size_t) layers * (size_t) bands * (size_t) H * sizeof(float));
        memcpy(io_ptr + io_stc_off, t->state_c, (size_t) layers * (size_t) bands * (size_t) H * sizeof(float));

        cl_run_stats * stats_p = (cl_run_stats *) (io_ptr + io_stats_off);
        for (size_t i = 0; i < n_in_seen; ++i) {
            split_double_to_f2(t->in_seen[i].count,   &stats_p[i].count_hi, &stats_p[i].count_lo);
            split_double_to_f2(t->in_seen[i].sum,     &stats_p[i].sum_hi,   &stats_p[i].sum_lo);
            split_double_to_f2(t->in_seen[i].squares, &stats_p[i].sq_hi,    &stats_p[i].sq_lo);
        }
        cl_run_stats * time_sp = stats_p + n_in_seen;
        for (size_t i = 0; i < n_time_seen; ++i) {
            split_double_to_f2(t->time_seen[i].count,   &time_sp[i].count_hi, &time_sp[i].count_lo);
            split_double_to_f2(t->time_seen[i].sum,     &time_sp[i].sum_hi,   &time_sp[i].sum_lo);
            split_double_to_f2(t->time_seen[i].squares, &time_sp[i].sq_hi,    &time_sp[i].sq_lo);
        }
        cl_run_stats * out_sp = time_sp + n_time_seen;
        for (size_t i = 0; i < n_out_seen; ++i) {
            split_double_to_f2(t->out_seen[i].count,   &out_sp[i].count_hi, &out_sp[i].count_lo);
            split_double_to_f2(t->out_seen[i].sum,     &out_sp[i].sum_hi,   &out_sp[i].sum_lo);
            split_double_to_f2(t->out_seen[i].squares, &out_sp[i].sq_hi,    &out_sp[i].sq_lo);
        }

        const int layers_per_cb = t->abort_fn ? 1 : layers;
        int ret = 1, poisoned = 0;

        for (int stage = 0; stage < layers + 2; ) {
            if (cl_metal_aborted(t)) { ret = 0; goto cleanup; }
            id<MTLCommandBuffer> cmd = [z->queue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
            if (!enc) { ret = -1; goto cleanup; }

            // Stage 0: band_in
            if (stage == 0) {
                cl_norm_params np = { (uint32_t) T, (uint32_t) bands, (uint32_t) W, (uint32_t) keep, 0, 0, 0, 0 };
                [enc setComputePipelineState:z->pso_band_in_norm];
                [enc setBuffer:io_buf          offset:io_re_off     atIndex:0];
                [enc setBuffer:io_buf          offset:io_im_off     atIndex:1];
                [enc setBuffer:z->vecs_f       offset:0             atIndex:2];
                [enc setBuffer:z->band_in_meta offset:0             atIndex:3];
                [enc setBuffer:io_buf          offset:io_stats_off  atIndex:4];
                [enc setBuffer:scratch.buf0    offset:off_bin_h     atIndex:5];
                [enc setBytes:&np length:sizeof(np) atIndex:6];
                [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) bands, 1, 1)
                    threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

                size_t col_acc = 0;
                for (int k = 0; k < bands; ++k) {
                    const uint32_t dim   = (uint32_t) (2 * c->width[k]);
                    const size_t   a_off = off_bin_h + col_acc * (size_t) T * sizeof(uint16_t);
                    const size_t   y_off = off_x + (size_t) k * (size_t) W * sizeof(float);
                    encode_gemm(enc, z,
                                scratch.buf0, a_off, scratch.buf0, 0,
                                z->band_in[k].w_off, z->band_in[k].b_off,
                                io_buf, io_who_off,
                                scratch.buf0, 0, scratch.buf0, y_off,
                                (uint32_t) T, (uint32_t) W, dim, z->band_in[k].k_pad,
                                dim, (uint32_t) (bands * W), 6u, 0u, 0u, 0u, 0u);
                    col_acc += dim;
                }
                ++stage;
            }

            // Stages 1..layers: BSRNN layers (time BiLSTM + zero-transpose across BiLSTM).
            const int l_end = t->abort_fn ? ORE_MIN(layers, (stage - 1) + layers_per_cb) : layers;
            while (stage >= 1 && stage <= l_end) {
                const int l = stage - 1;
                const cl_rnn_gpu * trg = &z->time_rnn[l];
                const cl_rnn_gpu * arg = &z->across_rnn[l];
                const size_t       layer_st_off = (size_t) l * (size_t) bands * (size_t) H * sizeof(float);
                const size_t       layer_ts_off = io_stats_off + (n_in_seen + (size_t) l * (size_t) bands) * sizeof(cl_run_stats);

                // 1) Time LayerNorm X[T][B][W] -> N_h[T][B][W]
                {
                    cl_norm_params np = {
                        (uint32_t) T, (uint32_t) bands, (uint32_t) W, (uint32_t) keep,
                        (uint32_t) (bands * W), (uint32_t) W, 0, 0
                    };
                    [enc setComputePipelineState:z->pso_norm_time];
                    [enc setBuffer:scratch.buf0 offset:off_x                         atIndex:0];
                    [enc setBuffer:z->vecs_f    offset:trg->scale_off * sizeof(float) atIndex:1];
                    [enc setBuffer:z->vecs_f    offset:trg->shift_off * sizeof(float) atIndex:2];
                    [enc setBuffer:io_buf       offset:layer_ts_off                  atIndex:3];
                    [enc setBuffer:scratch.buf0 offset:off_nh                        atIndex:4];
                    [enc setBytes:&np length:sizeof(np) atIndex:5];
                    [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) bands, 1, 1)
                        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
                }

                // 2) Time BiLSTM init state (dir 0 loads streaming carry; dir 1 zeros).
                {
                    cl_state_params sp = { (uint32_t) bands, (uint32_t) H, h_pad, 1u };
                    [enc setComputePipelineState:z->pso_init_state];
                    [enc setBuffer:io_buf       offset:io_sth_off + layer_st_off atIndex:0];
                    [enc setBuffer:io_buf       offset:io_stc_off + layer_st_off atIndex:1];
                    [enc setBuffer:scratch.buf1 offset:off_h0                    atIndex:2];
                    [enc setBuffer:scratch.buf1 offset:off_c                     atIndex:3];
                    [enc setBytes:&sp length:sizeof(sp) atIndex:4];
                    [enc dispatchThreads:MTLSizeMake(h_pad, (NSUInteger) bands, 2)
                        threadsPerThreadgroup:MTLSizeMake(ORE_MIN(h_pad, 64u), ORE_MIN((uint32_t) bands, 4u), 1)];
                }

                // 3) Time BiLSTM striped in S_STRIP steps, writing FP16 X_in.
                int ping = 0;
                for (int s0 = 0; s0 < T; s0 += S_STRIP) {
                    const int      sn         = ORE_MIN(S_STRIP, T - s0);
                    const uint32_t rows       = (uint32_t) (sn * bands);
                    const uint32_t g_cols     = 4u * h_pad;
                    const uint32_t xin_dir1   = rows * g_cols;
                    const uint32_t ys_dir1    = rows * h_pad;
                    const int      bwd_t_base = T - s0 - sn;

                    encode_gemm(enc, z,
                                scratch.buf0, off_nh + (size_t) s0 * (size_t) bands * (size_t) W * sizeof(uint16_t),
                                scratch.buf0, 0,
                                trg->in_w_off[0], trg->bias_off[0],
                                io_buf, io_who_off,
                                scratch.buf1, off_xin, scratch.buf1, 0,
                                rows, g_cols, (uint32_t) W, w_pad,
                                (uint32_t) W, g_cols, 5u, 0u, 0u, 0u, 0u);
                    encode_gemm(enc, z,
                                scratch.buf0, off_nh + (size_t) bwd_t_base * (size_t) bands * (size_t) W * sizeof(uint16_t),
                                scratch.buf0, 0,
                                trg->in_w_off[1], trg->bias_off[1],
                                io_buf, io_who_off,
                                scratch.buf1, off_xin + (size_t) xin_dir1 * sizeof(uint16_t), scratch.buf1, 0,
                                rows, g_cols, (uint32_t) W, w_pad,
                                (uint32_t) W, g_cols, 5u, 0u, 0u, 0u, 0u);

                    for (int k = 0; k < sn; ++k) {
                        const int s = s0 + k;
                        const size_t h_in_off  = ping ? off_h1 : off_h0;
                        const size_t h_out_off = ping ? off_h0 : off_h1;
                        cl_lstm_params lp = {
                            (uint32_t) bands, (uint32_t) H, h_pad,
                            (uint32_t) k * (uint32_t) bands * g_cols,
                            xin_dir1 + (uint32_t) (sn - 1 - k) * (uint32_t) bands * g_cols,
                            (uint32_t) k * (uint32_t) bands * h_pad,
                            ys_dir1 + (uint32_t) (sn - 1 - k) * (uint32_t) bands * h_pad,
                            (s == keep - 1) ? 1u : 0u
                        };
                        [enc setComputePipelineState:z->pso_lstm];
                        [enc setBuffer:scratch.buf1 offset:h_in_off                           atIndex:0];
                        [enc setBuffer:z->weights_h offset:trg->rec_w_off * sizeof(uint16_t)  atIndex:1];
                        [enc setBuffer:scratch.buf1 offset:off_xin                            atIndex:2];
                        [enc setBuffer:scratch.buf1 offset:off_c                              atIndex:3];
                        [enc setBuffer:scratch.buf1 offset:h_out_off                          atIndex:4];
                        [enc setBuffer:scratch.buf1 offset:off_ys                             atIndex:5];
                        [enc setBuffer:io_buf       offset:io_sth_off + layer_st_off          atIndex:6];
                        [enc setBuffer:io_buf       offset:io_stc_off + layer_st_off          atIndex:7];
                        [enc setBytes:&lp length:sizeof(lp) atIndex:8];
                        [enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) H + 3u) / 4u, ((NSUInteger) bands + 31u) / 32u, 2)
                            threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
                        ping ^= 1;
                    }

                    encode_gemm(enc, z,
                                scratch.buf1, off_ys, scratch.buf0, 0,
                                trg->proj_fwd_off, trg->proj_bias_off,
                                io_buf, io_who_off,
                                scratch.buf0, 0, scratch.buf0, off_x + (size_t) s0 * (size_t) bands * (size_t) W * sizeof(float),
                                rows, (uint32_t) W, (uint32_t) H, h_pad,
                                h_pad, (uint32_t) W, 3u, 0u, 0u, 0u, 0u);
                    encode_gemm(enc, z,
                                scratch.buf1, off_ys + (size_t) ys_dir1 * sizeof(uint16_t), scratch.buf0, 0,
                                trg->proj_bwd_off, trg->proj_bias_off,
                                io_buf, io_who_off,
                                scratch.buf0, 0, scratch.buf0, off_x + (size_t) bwd_t_base * (size_t) bands * (size_t) W * sizeof(float),
                                rows, (uint32_t) W, (uint32_t) H, h_pad,
                                h_pad, (uint32_t) W, 4u, 0u, 0u, 0u, 0u);
                }

                // 4) Zero-transpose Across BiLSTM tiled in chunks of B_TILE frames!
                //    Norm reads X[b0+dt][0..B-1][W] contiguously and packs N_h[B][bn][W];
                //    across_xin and across_proj each run as ONLY 2 giant GEMMs per tile!
                for (int b0 = 0; b0 < T; b0 += B_TILE) {
                    const int      bn       = ORE_MIN(B_TILE, T - b0);
                    const uint32_t rows     = (uint32_t) (bands * bn);
                    const uint32_t g_cols   = 4u * h_pad;
                    const uint32_t xin_dir1 = rows * g_cols;
                    const uint32_t ys_dir1  = rows * h_pad;

                    {
                        cl_norm_params np = {
                            (uint32_t) T, (uint32_t) bands, (uint32_t) W, (uint32_t) bands,
                            0u, 0u, (uint32_t) b0, (uint32_t) bn
                        };
                        [enc setComputePipelineState:z->pso_norm_across];
                        [enc setBuffer:scratch.buf0 offset:off_x                         atIndex:0];
                        [enc setBuffer:z->vecs_f    offset:arg->scale_off * sizeof(float) atIndex:1];
                        [enc setBuffer:z->vecs_f    offset:arg->shift_off * sizeof(float) atIndex:2];
                        [enc setBuffer:scratch.buf0 offset:off_nh                        atIndex:3];
                        [enc setBytes:&np length:sizeof(np) atIndex:4];
                        [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) bn, 1, 1)
                            threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
                    }

                    {
                        cl_state_params sp = { (uint32_t) bn, (uint32_t) H, h_pad, 0u };
                        [enc setComputePipelineState:z->pso_init_state];
                        [enc setBuffer:io_buf       offset:io_sth_off atIndex:0];
                        [enc setBuffer:io_buf       offset:io_stc_off atIndex:1];
                        [enc setBuffer:scratch.buf1 offset:off_h0     atIndex:2];
                        [enc setBuffer:scratch.buf1 offset:off_c      atIndex:3];
                        [enc setBytes:&sp length:sizeof(sp) atIndex:4];
                        [enc dispatchThreads:MTLSizeMake(h_pad, (NSUInteger) bn, 2)
                            threadsPerThreadgroup:MTLSizeMake(ORE_MIN(h_pad, 64u), ORE_MIN((uint32_t) bn, 4u), 1)];
                    }

                    // 2 giant contiguous GEMMs for ALL bands * bn frames (FP16 X_in)!
                    encode_gemm(enc, z,
                                scratch.buf0, off_nh, scratch.buf0, 0,
                                arg->in_w_off[0], arg->bias_off[0],
                                io_buf, io_who_off,
                                scratch.buf1, off_xin, scratch.buf1, 0,
                                rows, g_cols, (uint32_t) W, w_pad,
                                (uint32_t) W, g_cols, 5u, 0u, 0u, 0u, 0u);
                    encode_gemm(enc, z,
                                scratch.buf0, off_nh, scratch.buf0, 0,
                                arg->in_w_off[1], arg->bias_off[1],
                                io_buf, io_who_off,
                                scratch.buf1, off_xin + (size_t) xin_dir1 * sizeof(uint16_t), scratch.buf1, 0,
                                rows, g_cols, (uint32_t) W, w_pad,
                                (uint32_t) W, g_cols, 5u, 0u, 0u, 0u, 0u);

                    int aping = 0;
                    for (int s = 0; s < bands; ++s) {
                        const size_t h_in_off  = aping ? off_h1 : off_h0;
                        const size_t h_out_off = aping ? off_h0 : off_h1;
                        cl_lstm_params lp = {
                            (uint32_t) bn, (uint32_t) H, h_pad,
                            (uint32_t) s * (uint32_t) bn * g_cols,
                            xin_dir1 + (uint32_t) (bands - 1 - s) * (uint32_t) bn * g_cols,
                            (uint32_t) s * (uint32_t) bn * h_pad,
                            ys_dir1 + (uint32_t) (bands - 1 - s) * (uint32_t) bn * h_pad,
                            0u
                        };
                        [enc setComputePipelineState:z->pso_lstm];
                        [enc setBuffer:scratch.buf1 offset:h_in_off                           atIndex:0];
                        [enc setBuffer:z->weights_h offset:arg->rec_w_off * sizeof(uint16_t)  atIndex:1];
                        [enc setBuffer:scratch.buf1 offset:off_xin                            atIndex:2];
                        [enc setBuffer:scratch.buf1 offset:off_c                              atIndex:3];
                        [enc setBuffer:scratch.buf1 offset:h_out_off                          atIndex:4];
                        [enc setBuffer:scratch.buf1 offset:off_ys                             atIndex:5];
                        [enc setBuffer:io_buf       offset:io_sth_off                         atIndex:6];
                        [enc setBuffer:io_buf       offset:io_stc_off                         atIndex:7];
                        [enc setBytes:&lp length:sizeof(lp) atIndex:8];
                        [enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) H + 3u) / 4u, ((NSUInteger) bn + 31u) / 32u, 2)
                            threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
                        aping ^= 1;
                    }

                    // 2 giant scatter-add GEMMs directly back into X[(b0+dt)*B + k][0..W-1]!
                    encode_gemm(enc, z,
                                scratch.buf1, off_ys, scratch.buf0, 0,
                                arg->proj_fwd_off, arg->proj_bias_off,
                                io_buf, io_who_off,
                                scratch.buf0, 0, scratch.buf0, off_x,
                                rows, (uint32_t) W, (uint32_t) H, h_pad,
                                h_pad, (uint32_t) W, 7u, 0u,
                                (uint32_t) bn, (uint32_t) b0, (uint32_t) bands);
                    encode_gemm(enc, z,
                                scratch.buf1, off_ys + (size_t) ys_dir1 * sizeof(uint16_t), scratch.buf0, 0,
                                arg->proj_bwd_off, arg->proj_bias_off,
                                io_buf, io_who_off,
                                scratch.buf0, 0, scratch.buf0, off_x,
                                rows, (uint32_t) W, (uint32_t) H, h_pad,
                                h_pad, (uint32_t) W, 8u, 0u,
                                (uint32_t) bn, (uint32_t) b0, (uint32_t) bands);
                }

                ++stage;
            }

            // Final stage (stage == layers + 1): band_out norm (from X directly) + 3-layer MLPs + mask.
            if (stage == layers + 1) {
                const size_t out_stats_off = io_stats_off + (n_in_seen + n_time_seen) * sizeof(cl_run_stats);
                cl_norm_params np = { (uint32_t) T, (uint32_t) bands, (uint32_t) W, (uint32_t) keep, 0, 0, 0, 0 };
                [enc setComputePipelineState:z->pso_band_out_norm];
                [enc setBuffer:scratch.buf0    offset:off_x         atIndex:0];
                [enc setBuffer:z->vecs_f       offset:0             atIndex:1];
                [enc setBuffer:z->band_out_meta offset:0            atIndex:2];
                [enc setBuffer:io_buf          offset:out_stats_off atIndex:3];
                [enc setBuffer:scratch.buf0    offset:off_nh        atIndex:4];
                [enc setBytes:&np length:sizeof(np) atIndex:5];
                [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) bands, 1, 1)
                    threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

                uint32_t at = 0;
                for (int k = 0; k < bands; at += (uint32_t) c->width[k++]) {
                    const uint32_t w  = (uint32_t) c->width[k];
                    const uint32_t bw = 4u * w;
                    for (int s0 = 0; s0 < keep; s0 += OUT_TILE) {
                        const uint32_t sn    = (uint32_t) ORE_MIN(OUT_TILE, keep - s0);
                        const size_t   n_off = off_nh + ((size_t) k * (size_t) keep + (size_t) s0) * (size_t) W * sizeof(uint16_t);
                        encode_gemm(enc, z,
                                    scratch.buf0, n_off, scratch.buf0, 0,
                                    z->band_out[k].w1_off, z->band_out[k].b1_off,
                                    io_buf, io_who_off,
                                    scratch.buf1, off_bo_a, scratch.buf1, 0,
                                    sn, (uint32_t) M, (uint32_t) W, w_pad,
                                    (uint32_t) W, (uint32_t) M, 2u, 0u, 0u, 0u, 0u);
                        encode_gemm(enc, z,
                                    scratch.buf1, off_bo_a, scratch.buf0, 0,
                                    z->band_out[k].w2_off, z->band_out[k].b2_off,
                                    io_buf, io_who_off,
                                    scratch.buf1, off_bo_b, scratch.buf1, 0,
                                    sn, (uint32_t) M, (uint32_t) M, m_pad,
                                    (uint32_t) M, (uint32_t) M, 2u, 0u, 0u, 0u, 0u);
                        encode_gemm(enc, z,
                                    scratch.buf1, off_bo_b, scratch.buf0, 0,
                                    z->band_out[k].w3_off, z->band_out[k].b3_off,
                                    io_buf, io_who_off,
                                    scratch.buf1, 0, scratch.buf1, off_bo_q,
                                    sn, bw, (uint32_t) M, m_pad,
                                    (uint32_t) M, bw, 1u, 0u, 0u, 0u, 0u);

                        cl_mask_params mp = { sn, at, w, CL_BINS };
                        const size_t re_sub = io_re_off + (size_t) s0 * (size_t) CL_BINS * sizeof(float);
                        const size_t im_sub = io_im_off + (size_t) s0 * (size_t) CL_BINS * sizeof(float);
                        [enc setComputePipelineState:z->pso_band_out_mask];
                        [enc setBuffer:scratch.buf1 offset:off_bo_q atIndex:0];
                        [enc setBuffer:io_buf       offset:re_sub   atIndex:1];
                        [enc setBuffer:io_buf       offset:im_sub   atIndex:2];
                        [enc setBytes:&mp length:sizeof(mp) atIndex:3];
                        [enc dispatchThreads:MTLSizeMake(w, sn, 1)
                            threadsPerThreadgroup:MTLSizeMake(ORE_MIN(w, 16u), ORE_MIN(sn, 16u), 1)];
                    }
                }
                ++stage;
            }

            [enc endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted];
            if (cmd.status != MTLCommandBufferStatusCompleted) {
                poisoned = 1;
                ret      = -1;
                goto cleanup;
            }
        }

        // Copy masked spectrum, updated streaming stats, and forward LSTM carry back to take.
        memcpy(t->re, io_ptr + io_re_off, (size_t) keep * (size_t) CL_BINS * sizeof(float));
        memcpy(t->im, io_ptr + io_im_off, (size_t) keep * (size_t) CL_BINS * sizeof(float));
        memcpy(t->state_h, io_ptr + io_sth_off, (size_t) layers * (size_t) bands * (size_t) H * sizeof(float));
        memcpy(t->state_c, io_ptr + io_stc_off, (size_t) layers * (size_t) bands * (size_t) H * sizeof(float));
        for (size_t i = 0; i < n_in_seen; ++i) {
            t->in_seen[i].count   = join_f2_to_double(stats_p[i].count_hi, stats_p[i].count_lo);
            t->in_seen[i].sum     = join_f2_to_double(stats_p[i].sum_hi,   stats_p[i].sum_lo);
            t->in_seen[i].squares = join_f2_to_double(stats_p[i].sq_hi,    stats_p[i].sq_lo);
        }
        for (size_t i = 0; i < n_time_seen; ++i) {
            t->time_seen[i].count   = join_f2_to_double(time_sp[i].count_hi, time_sp[i].count_lo);
            t->time_seen[i].sum     = join_f2_to_double(time_sp[i].sum_hi,   time_sp[i].sum_lo);
            t->time_seen[i].squares = join_f2_to_double(time_sp[i].sq_hi,    time_sp[i].sq_lo);
        }
        for (size_t i = 0; i < n_out_seen; ++i) {
            t->out_seen[i].count   = join_f2_to_double(out_sp[i].count_hi, out_sp[i].count_lo);
            t->out_seen[i].sum     = join_f2_to_double(out_sp[i].sum_hi,   out_sp[i].sum_lo);
            t->out_seen[i].squares = join_f2_to_double(out_sp[i].sq_hi,    out_sp[i].sq_lo);
        }

    cleanup:
        ore_metal_scratch_release(&scratch, poisoned);
        return ret;
    }
}

#endif  // ORE_CLEANER_METAL
