// ore_speaker_metal.m - Apple Silicon Metal FP32 backend for WeSpeaker ResNet34-LM.
//
// Shares the single MTLDevice, MTLCommandQueue, compiled MTLLibrary, and private
// GPU scratch pool from ore_metal_core.m across Voice 5.1, Ear, Scribe, Cleaner,
// and Speaker.
//
// Full IEEE FP32 end-to-end:
//   - GPU 512-pt radix-2 FFT mel frontend + sliding/global CMVN (FP32).
//   - Fused 2D spatial-halo implicit-GEMM (`spk_conv3x3_s1_halo_n32_f32` / `n64_f32`)
//     using native Apple Silicon `simdgroup_float8x8` MMA (zero im2col buffer,
//     4.8x fewer input reads, fused bias + skip + ReLU, ~6e-7 vs CPU FP32).
//   - General FP32 implicit-GEMM (`spk_conv_impgemm_gen_f32`) for stride-2 convs
//     and 1x1 shortcuts.
//   - Batched FP32 two-pass temporal statistics pooling + FP32 FC GEMM + L2 norm
//     fused in the exact same GPU command buffer.
//   - Abortable via `stop(user)` polled before each conv and split across the
//     4 ResNet stages when `stop != NULL` (1 single command buffer when NULL).
#include "ore_speaker_internal.h"

#if ORE_SPEAKER_METAL

#if !__has_feature(objc_arc)
#error "ore_speaker_metal.m must be compiled with ARC (-fobjc-arc)"
#endif

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#include "ore_metal_core.h"

typedef struct { uint32_t frames, cmvn_win, first_frame, row_major, slice_from, slice_len, pad0, pad1; } spk_mel_params;
typedef struct {
    uint32_t F_in, T_in, F_out, T_out, C_in, C_out, ksize, stride;
    uint32_t relu, has_skip, out_f32, pad0;
} spk_conv_params;
typedef struct { uint32_t M, N, K, relu, has_skip, out_f32, pad0, pad1; } spk_gemm_params;
typedef struct { uint32_t t_out, n_win, pad0, pad1; } spk_pool_params;
typedef struct { uint32_t lo, hi; } spk_win_range;
typedef struct { uint32_t t_out, n_protos, pad0, pad1; } spk_fddt_params;
typedef struct { uint32_t t_out, done, skip, more; } spk_stitch_params;

static const int k_spk_stage_depth[4] = { 3, 4, 6, 3 };
static const size_t k_spk_keep_io_bytes = 8u * 1024u * 1024u;

@interface OreSpeakerMetal : NSObject {
@public
    id<MTLDevice>                device;
    id<MTLCommandQueue>          queue;
    id<MTLComputePipelineState>  pso_mel;
    id<MTLComputePipelineState>  pso_cmvn;
    id<MTLComputePipelineState>  pso_conv0_f32;
    id<MTLComputePipelineState>  pso_halo_n64_f32;
    id<MTLComputePipelineState>  pso_halo_n32_f32;
    id<MTLComputePipelineState>  pso_impgemm_f32;
    id<MTLComputePipelineState>  pso_pool_f32;
    id<MTLComputePipelineState>  pso_fc_f32;
    id<MTLComputePipelineState>  pso_l2norm;
    id<MTLComputePipelineState>  pso_plain_fddt;
    id<MTLComputePipelineState>  pso_stitch_pb;

    // Persistent FP32 weights (~26.5 MB total).
    id<MTLBuffer>                weights_halo_f; // conv 1..35 [k_tap][C_out][C_in] + fc [256][5120] float
    id<MTLBuffer>                vecs_f;         // conv0_w, biases, fc_bias, mel/fft/window FP32
    id<MTLBuffer>                bitrev_i;       // bitrev[512] int32

    size_t                       halo_f_off[SPK_CONV_N];
    size_t                       fc_f_off;
    size_t                       conv0_w_off;
    size_t                       bias_off[SPK_CONV_N];
    size_t                       fc_bias_off;
    size_t                       win_off;
    size_t                       mel_w_off;
    size_t                       mel_b_off;
    size_t                       fft_cos_off;
    size_t                       fft_sin_off;

    // Reusable unified-memory I/O staging buffer for inputs, plane_b FP32, ranges, embeddings.
    id<MTLBuffer>                io_buf;
    size_t                       io_cap;
    size_t                       plane_b_off;
    const float *                plane_b_src;
    int                          plane_b_t_out;
    int                          plane_b_valid;
    // Tiny dedicated metadata staging buffer for plain FDDT (ranges + marks + step stats, ~15 KB).
    id<MTLBuffer>                fddt_meta_buf;
    size_t                       fddt_meta_cap;
}
@end

@implementation OreSpeakerMetal
@end

static pthread_mutex_t k_spk_metal_mu = PTHREAD_MUTEX_INITIALIZER;

static size_t align256(size_t n) { return (n + 255u) & ~(size_t) 255u; }

static id<MTLComputePipelineState> make_pso(id<MTLDevice> dev, id<MTLLibrary> lib, NSString * name) {
    id<MTLFunction> fn = [lib newFunctionWithName:name];
    if (!fn) return nil;
    NSError * err = nil;
    return [dev newComputePipelineStateWithFunction:fn error:&err];
}

// Reorders CPU conv weight [C_out][k_tap * C_in + c] FP32 -> [k_tap][C_out][C_in] FP32.
static void pack_conv_halo_f32(const spk_layer * l, float * dst) {
    const int area = l->kernel * l->kernel;
    const int n_in = area * l->inputs;
    for (int k = 0; k < area; ++k) {
        float * tap = dst + (size_t) k * (size_t) l->outputs * (size_t) l->inputs;
        for (int o = 0; o < l->outputs; ++o) {
            const float * src = l->weight + (size_t) o * (size_t) n_in + (size_t) k * (size_t) l->inputs;
            float *       row = tap + (size_t) o * (size_t) l->inputs;
            memcpy(row, src, (size_t) l->inputs * sizeof(float));
        }
    }
}

int ore_speaker_metal_supported(void) {
    return ore_metal_core_device() != nil ? 1 : 0;
}

static OreSpeakerMetal * get_or_create_metal(ore_speaker * m) {
    if (!m || !ore_speaker_metal_supported()) return nil;
    pthread_mutex_lock(&k_spk_metal_mu);
    if (m->metal_tried) {
        OreSpeakerMetal * existing = (__bridge OreSpeakerMetal *) m->metal;
        pthread_mutex_unlock(&k_spk_metal_mu);
        return existing;
    }
    m->metal_tried = 1;
    OreSpeakerMetal * z = nil;
    @autoreleasepool {
        id<MTLDevice>       dev = ore_metal_core_device();
        id<MTLCommandQueue> q   = ore_metal_core_queue();
        id<MTLLibrary>      lib = ore_metal_core_library();
        if (!dev || !q || !lib) goto done;

        z = [[OreSpeakerMetal alloc] init];
        z->device           = dev;
        z->queue            = q;
        z->pso_mel          = make_pso(dev, lib, @"spk_mel_fft512");
        z->pso_cmvn         = make_pso(dev, lib, @"spk_cmvn_slide");
        z->pso_conv0_f32    = make_pso(dev, lib, @"spk_conv0_f32");
        z->pso_halo_n64_f32 = make_pso(dev, lib, @"spk_conv3x3_s1_halo_n64_f32");
        z->pso_halo_n32_f32 = make_pso(dev, lib, @"spk_conv3x3_s1_halo_n32_f32");
        z->pso_impgemm_f32  = make_pso(dev, lib, @"spk_conv_impgemm_gen_f32");
        z->pso_pool_f32     = make_pso(dev, lib, @"spk_pool_windows_f32");
        z->pso_fc_f32       = make_pso(dev, lib, @"spk_fc_gemm_f32");
        z->pso_l2norm       = make_pso(dev, lib, @"spk_l2norm_256");
        z->pso_plain_fddt   = make_pso(dev, lib, @"spk_embs_to_plain_fddt");
        z->pso_stitch_pb    = make_pso(dev, lib, @"spk_stitch_plane_b");

        if (!z->pso_mel || !z->pso_cmvn || !z->pso_conv0_f32 || !z->pso_halo_n64_f32 ||
            !z->pso_halo_n32_f32 || !z->pso_impgemm_f32 || !z->pso_pool_f32 || !z->pso_fc_f32 ||
            !z->pso_l2norm || !z->pso_plain_fddt || !z->pso_stitch_pb) {
            z = nil;
            goto done;
        }

        size_t wf_total = 0;
        z->halo_f_off[0] = 0;
        for (int i = 1; i < SPK_CONV_N; ++i) {
            z->halo_f_off[i] = wf_total;
            const size_t cnt = (size_t) m->conv[i].outputs * (size_t) m->conv[i].kernel *
                               (size_t) m->conv[i].kernel * (size_t) m->conv[i].inputs;
            wf_total = align256(wf_total + cnt * sizeof(float));
        }
        z->fc_f_off = wf_total;
        wf_total    = align256(wf_total + (size_t) SPK_DIM * SPK_FC_IN * sizeof(float));

        z->weights_halo_f = [dev newBufferWithLength:wf_total options:MTLResourceStorageModeShared];
        if (!z->weights_halo_f) {
            z = nil;
            goto done;
        }
        uint8_t * wf_base = (uint8_t *) z->weights_halo_f.contents;
        memset(wf_base, 0, wf_total);
        for (int i = 1; i < SPK_CONV_N; ++i) {
            pack_conv_halo_f32(&m->conv[i], (float *) (wf_base + z->halo_f_off[i]));
        }
        memcpy(wf_base + z->fc_f_off, m->fc_weight, (size_t) SPK_DIM * SPK_FC_IN * sizeof(float));

        size_t v_total = 0;
        z->conv0_w_off = v_total;
        v_total        = align256(v_total + 32u * 9u * sizeof(float));
        for (int i = 0; i < SPK_CONV_N; ++i) {
            z->bias_off[i] = v_total;
            v_total        = align256(v_total + (size_t) m->conv[i].outputs * sizeof(float));
        }
        z->fc_bias_off = v_total;
        v_total        = align256(v_total + (size_t) SPK_DIM * sizeof(float));
        z->win_off     = v_total;
        v_total        = align256(v_total + 400u * sizeof(float));
        z->mel_w_off   = v_total;
        v_total        = align256(v_total + (size_t) SPK_BANDS * SPK_BINS * sizeof(float));
        z->mel_b_off   = v_total;
        v_total        = align256(v_total + (size_t) SPK_BANDS * sizeof(float));
        z->fft_cos_off = v_total;
        v_total        = align256(v_total + 256u * sizeof(float));
        z->fft_sin_off = v_total;
        v_total        = align256(v_total + 256u * sizeof(float));

        z->vecs_f   = [dev newBufferWithLength:v_total options:MTLResourceStorageModeShared];
        z->bitrev_i = [dev newBufferWithLength:512u * sizeof(int32_t) options:MTLResourceStorageModeShared];
        if (!z->vecs_f || !z->bitrev_i) {
            z = nil;
            goto done;
        }
        uint8_t * v_base = (uint8_t *) z->vecs_f.contents;
        memset(v_base, 0, v_total);
        memcpy(v_base + z->conv0_w_off, m->conv[0].weight, 32u * 9u * sizeof(float));
        for (int i = 0; i < SPK_CONV_N; ++i) {
            memcpy(v_base + z->bias_off[i], m->conv[i].bias, (size_t) m->conv[i].outputs * sizeof(float));
        }
        memcpy(v_base + z->fc_bias_off, m->fc_bias, (size_t) SPK_DIM * sizeof(float));
        memcpy(v_base + z->win_off, m->window, 400u * sizeof(float));
        memcpy(v_base + z->mel_w_off, m->mel_weight, (size_t) SPK_BANDS * SPK_BINS * sizeof(float));
        memcpy(v_base + z->mel_b_off, m->mel_bias, (size_t) SPK_BANDS * sizeof(float));
        memcpy(v_base + z->fft_cos_off, m->fft_cos, 256u * sizeof(float));
        memcpy(v_base + z->fft_sin_off, m->fft_sin, 256u * sizeof(float));
        memcpy(z->bitrev_i.contents, m->bitrev, 512u * sizeof(int32_t));

        m->metal = (ore_speaker_metal *) CFBridgingRetain(z);
    }
done:
    pthread_mutex_unlock(&k_spk_metal_mu);
    return z;
}

void ore_speaker_metal_release(ore_speaker_metal * metal) {
    if (!metal) return;
    @autoreleasepool {
        CFRelease((CFTypeRef) metal);
    }
}

void ore_speaker_metal_trim(ore_speaker_metal * metal) {
    if (!metal) return;
    @autoreleasepool {
        OreSpeakerMetal * z = (__bridge OreSpeakerMetal *) metal;
        z->io_buf        = nil;
        z->io_cap        = 0;
        z->plane_b_valid = 0;
        z->plane_b_src   = NULL;
        z->plane_b_t_out = 0;
        ore_metal_scratch_trim();
    }
}

void ore_speaker_metal_invalidate_plane_b(ore_speaker * m) {
    if (!m || !m->metal) return;
    OreSpeakerMetal * z = (__bridge OreSpeakerMetal *) m->metal;
    z->plane_b_valid    = 0;
    z->plane_b_src      = NULL;
    z->plane_b_t_out    = 0;
}

static int ensure_io_buf(OreSpeakerMetal * z, size_t need) {
    if (need <= z->io_cap && z->io_buf) return 1;
    const size_t alloc_sz = (need + 4095u) & ~(size_t) 4095u;
    id<MTLBuffer> buf = [z->device newBufferWithLength:alloc_sz options:MTLResourceStorageModeShared];
    if (!buf) return 0;
    z->io_buf        = buf;
    z->io_cap        = alloc_sz;
    z->plane_b_valid = 0;
    return 1;
}

static int ensure_fddt_meta(OreSpeakerMetal * z, size_t need) {
    if (need <= z->fddt_meta_cap && z->fddt_meta_buf) return 1;
    const size_t alloc_sz = (need + 4095u) & ~(size_t) 4095u;
    id<MTLBuffer> buf = [z->device newBufferWithLength:alloc_sz options:MTLResourceStorageModeShared];
    if (!buf) return 0;
    z->fddt_meta_buf = buf;
    z->fddt_meta_cap = alloc_sz;
    return 1;
}

static void spk_centered_range_u32(int t_out, int t, int win_steps, uint32_t * out_lo, uint32_t * out_hi) {
    int lo = t - win_steps / 2;
    int hi = lo + win_steps;
    if (lo < 0) {
        lo = 0;
        hi = win_steps;
    }
    if (hi > t_out) {
        hi = t_out;
        lo = t_out - win_steps;
        if (lo < 0) lo = 0;
    }
    *out_lo = (uint32_t) lo;
    *out_hi = (uint32_t) hi;
}

static void trim_oversized_io_buf(OreSpeakerMetal * z) {
    if (z->io_cap > k_spk_keep_io_bytes) {
        z->io_buf        = nil;
        z->io_cap        = 0;
        z->plane_b_valid = 0;
        z->plane_b_src   = NULL;
        z->plane_b_t_out = 0;
    }
}

static void encode_conv_layer(
    id<MTLComputeCommandEncoder> enc,
    OreSpeakerMetal * z,
    const ore_speaker * m,
    int layer_idx,
    id<MTLBuffer> x_buf, size_t x_off,
    id<MTLBuffer> y_buf, size_t y_off,
    id<MTLBuffer> skip_buf, size_t skip_off,
    int F_in, int T_in, int stride, int relu, int has_skip
) {
    const spk_layer * l     = &m->conv[layer_idx];
    const uint32_t    F_out = (uint32_t) ((F_in + stride - 1) / stride);
    const uint32_t    T_out = (uint32_t) ((T_in + stride - 1) / stride);
    const uint32_t    C_in  = (uint32_t) l->inputs;
    const uint32_t    C_out = (uint32_t) l->outputs;
    const uint32_t    K     = (uint32_t) l->kernel;

    spk_conv_params cp = {
        (uint32_t) F_in, (uint32_t) T_in, F_out, T_out, C_in, C_out, K, (uint32_t) stride,
        (uint32_t) relu, (uint32_t) has_skip, 1u, 0u
    };
    id<MTLBuffer> safe_skip = has_skip ? skip_buf : x_buf;
    size_t        safe_soff = has_skip ? skip_off : x_off;

    if (K == 3u && stride == 1) {
        if (C_out == 32u) {
            [enc setComputePipelineState:z->pso_halo_n32_f32];
            [enc setBuffer:x_buf offset:x_off atIndex:0];
            [enc setBuffer:z->weights_halo_f offset:z->halo_f_off[layer_idx] atIndex:1];
            [enc setBuffer:z->vecs_f offset:z->bias_off[layer_idx] atIndex:2];
            [enc setBuffer:safe_skip offset:safe_soff atIndex:3];
            [enc setBuffer:y_buf offset:y_off atIndex:4];
            [enc setBytes:&cp length:sizeof(cp) atIndex:5];
            [enc dispatchThreadgroups:MTLSizeMake(1, (F_out + 3u) / 4u, (T_out + 7u) / 8u)
                threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        } else {
            [enc setComputePipelineState:z->pso_halo_n64_f32];
            [enc setBuffer:x_buf offset:x_off atIndex:0];
            [enc setBuffer:z->weights_halo_f offset:z->halo_f_off[layer_idx] atIndex:1];
            [enc setBuffer:z->vecs_f offset:z->bias_off[layer_idx] atIndex:2];
            [enc setBuffer:safe_skip offset:safe_soff atIndex:3];
            [enc setBuffer:y_buf offset:y_off atIndex:4];
            [enc setBytes:&cp length:sizeof(cp) atIndex:5];
            [enc dispatchThreadgroups:MTLSizeMake((C_out + 63u) / 64u, (F_out + 3u) / 4u, (T_out + 7u) / 8u)
                threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
        }
    } else {
        const uint32_t M = F_out * T_out;
        [enc setComputePipelineState:z->pso_impgemm_f32];
        [enc setBuffer:x_buf offset:x_off atIndex:0];
        [enc setBuffer:z->weights_halo_f offset:z->halo_f_off[layer_idx] atIndex:1];
        [enc setBuffer:z->vecs_f offset:z->bias_off[layer_idx] atIndex:2];
        [enc setBuffer:safe_skip offset:safe_soff atIndex:3];
        [enc setBuffer:y_buf offset:y_off atIndex:4];
        [enc setBytes:&cp length:sizeof(cp) atIndex:5];
        [enc dispatchThreadgroups:MTLSizeMake((C_out + 63u) / 64u, (M + 31u) / 32u, 1)
            threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
    }
}

static void encode_pool_and_fc(
    id<MTLComputeCommandEncoder> enc,
    OreSpeakerMetal * z,
    id<MTLBuffer> plane_b_buf, size_t plane_b_off,
    id<MTLBuffer> ranges_buf, size_t ranges_off,
    id<MTLBuffer> stats_buf, size_t stats_off,
    id<MTLBuffer> embs_buf, size_t embs_off,
    uint32_t t_out, uint32_t n_win
) {
    spk_pool_params pp = { t_out, n_win, 0u, 0u };
    spk_gemm_params gp = { n_win, (uint32_t) SPK_DIM, (uint32_t) SPK_FC_IN, 0u, 0u, 1u, 0u, 0u };
    [enc setComputePipelineState:z->pso_pool_f32];
    [enc setBuffer:plane_b_buf offset:plane_b_off atIndex:0];
    [enc setBuffer:ranges_buf offset:ranges_off atIndex:1];
    [enc setBuffer:stats_buf offset:stats_off atIndex:2];
    [enc setBytes:&pp length:sizeof(pp) atIndex:3];
    [enc dispatchThreadgroups:MTLSizeMake(10, n_win, 1) threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

    [enc setComputePipelineState:z->pso_fc_f32];
    [enc setBuffer:stats_buf offset:stats_off atIndex:0];
    [enc setBuffer:z->weights_halo_f offset:z->fc_f_off atIndex:1];
    [enc setBuffer:z->vecs_f offset:z->fc_bias_off atIndex:2];
    [enc setBuffer:embs_buf offset:embs_off atIndex:3];
    [enc setBytes:&gp length:sizeof(gp) atIndex:4];
    [enc dispatchThreadgroups:MTLSizeMake((uint32_t) SPK_DIM / 64u, (n_win + 31u) / 32u, 1)
        threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];

    [enc setComputePipelineState:z->pso_l2norm];
    [enc setBuffer:embs_buf offset:embs_off atIndex:0];
    [enc setBytes:&n_win length:sizeof(n_win) atIndex:1];
    [enc dispatchThreadgroups:MTLSizeMake(n_win, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
}

enum { SPK_IN_FEAT = 0, SPK_IN_PCM = 1, SPK_IN_MELR = 2 };

static int run_metal_impl(
    ore_speaker * m,
    int           in_kind,
    const float * in_ptr,
    int           n_samples,
    int           total_frames,
    int           cmvn_win,
    int           slice_from,
    int           slice_to,
    float *       out_b,
    const int *   ranges_lo,
    const int *   ranges_hi,
    int           n_ranges,
    float *       out_embs,
    int           (*stop)(void *),
    void *        user
) {
    const int window = (in_kind == SPK_IN_MELR) ? (slice_to - slice_from) : total_frames;
    if (!m || !in_ptr || window <= 0 || !out_b) return -1;
    if (n_ranges > 0 && (!ranges_lo || !ranges_hi || !out_embs)) return -1;

    OreSpeakerMetal * z = get_or_create_metal(m);
    if (!z) return -1;

    const int    t_out    = (window + 7) / 8;
    const size_t plane_sz = align256((size_t) SPK_BANDS * (size_t) window * 32u * sizeof(float));
    const size_t res_sz   = align256((size_t) 40u * (size_t) ((window + 1) / 2) * 64u * sizeof(float));
    const size_t stats_sz = n_ranges > 0 ? align256((size_t) n_ranges * SPK_FC_IN * sizeof(float)) : 0u;
    const size_t mel_sz   = (in_kind == SPK_IN_PCM) ? align256((size_t) SPK_BANDS * (size_t) total_frames * sizeof(float)) : 0u;
    const size_t feat_sz  = (in_kind != SPK_IN_FEAT) ? align256((size_t) SPK_BANDS * (size_t) window * sizeof(float)) : 0u;

    size_t need0 = align256(plane_sz + res_sz);
    if (stats_sz > need0) need0 = stats_sz;
    if (mel_sz + feat_sz > need0) need0 = mel_sz + feat_sz;
    const size_t need1 = plane_sz;

    const size_t in_bytes   = (in_kind == SPK_IN_PCM)
                                  ? align256((size_t) n_samples * sizeof(float))
                                  : align256((size_t) SPK_BANDS * (size_t) total_frames * sizeof(float));
    const size_t plane_b_sz = align256((size_t) 10u * (size_t) t_out * SPK_DIM * sizeof(float));
    const size_t ranges_sz  = n_ranges > 0 ? align256((size_t) n_ranges * sizeof(spk_win_range)) : 0u;
    const size_t embs_sz    = n_ranges > 0 ? align256((size_t) n_ranges * SPK_DIM * sizeof(float)) : 0u;
    const size_t in_off     = 0u;
    const size_t pb_off     = in_bytes;
    const size_t ranges_off = pb_off + plane_b_sz;
    const size_t embs_off   = ranges_off + ranges_sz;
    const size_t io_need    = embs_off + embs_sz;

    @autoreleasepool {
        if (!ensure_io_buf(z, io_need)) return -1;
        ore_metal_scratch sc;
        if (!ore_metal_scratch_acquire(need0, need1, &sc)) return -1;

        uint8_t * io_base = (uint8_t *) z->io_buf.contents;
        if (in_kind == SPK_IN_PCM) {
            memcpy(io_base + in_off, in_ptr, (size_t) n_samples * sizeof(float));
        } else {
            memcpy(io_base + in_off, in_ptr, (size_t) SPK_BANDS * (size_t) total_frames * sizeof(float));
        }
        if (n_ranges > 0) {
            spk_win_range * wr = (spk_win_range *) (io_base + ranges_off);
            for (int i = 0; i < n_ranges; ++i) {
                int lo = ranges_lo[i];
                int hi = ranges_hi[i];
                if (lo < 0) lo = 0;
                if (hi > t_out) hi = t_out;
                if (hi < lo) hi = lo;
                wr[i].lo = (uint32_t) lo;
                wr[i].hi = (uint32_t) hi;
            }
        }

        const size_t a_off   = 0u;
        const size_t res_off = plane_sz;
        const size_t b_off   = 0u;

        id<MTLCommandBuffer>         cb       = nil;
        id<MTLComputeCommandEncoder> enc      = nil;
        id<MTLBuffer>                feat_buf = z->io_buf;
        size_t                       feat_off = in_off;
        int                          ret      = 1;
        int                          f = SPK_BANDS, t = window, c = 32, layer = 0;

        if (stop && stop(user)) {
            ret = 0;
            goto finish;
        }

        cb  = [z->queue commandBuffer];
        enc = [cb computeCommandEncoder];
        if (!cb || !enc) {
            ret = -1;
            goto finish;
        }

        if (in_kind == SPK_IN_PCM) {
            spk_mel_params mp = {
                (uint32_t) total_frames, (uint32_t) (cmvn_win > 0 ? cmvn_win : 0),
                0u, 0u, 0u, (uint32_t) total_frames, 0u, 0u
            };
            [enc setComputePipelineState:z->pso_mel];
            [enc setBuffer:z->io_buf offset:in_off atIndex:0];
            [enc setBuffer:z->vecs_f offset:z->win_off atIndex:1];
            [enc setBuffer:z->vecs_f offset:z->mel_w_off atIndex:2];
            [enc setBuffer:z->vecs_f offset:z->mel_b_off atIndex:3];
            [enc setBuffer:z->vecs_f offset:z->fft_cos_off atIndex:4];
            [enc setBuffer:z->vecs_f offset:z->fft_sin_off atIndex:5];
            [enc setBuffer:z->bitrev_i offset:0 atIndex:6];
            [enc setBuffer:sc.buf0 offset:0 atIndex:7];
            [enc setBytes:&mp length:sizeof(mp) atIndex:8];
            [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) total_frames, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            [enc setComputePipelineState:z->pso_cmvn];
            [enc setBuffer:sc.buf0 offset:0 atIndex:0];
            [enc setBuffer:sc.buf0 offset:mel_sz atIndex:1];
            [enc setBytes:&mp length:sizeof(mp) atIndex:2];
            [enc dispatchThreadgroups:MTLSizeMake(SPK_BANDS, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            feat_buf = sc.buf0;
            feat_off = mel_sz;
        } else if (in_kind == SPK_IN_MELR) {
            spk_mel_params mp = {
                (uint32_t) total_frames, (uint32_t) (cmvn_win > 0 ? cmvn_win : 0),
                0u, 1u, (uint32_t) slice_from, (uint32_t) window, 0u, 0u
            };
            [enc setComputePipelineState:z->pso_cmvn];
            [enc setBuffer:z->io_buf offset:in_off atIndex:0];
            [enc setBuffer:sc.buf0 offset:0 atIndex:1];
            [enc setBytes:&mp length:sizeof(mp) atIndex:2];
            [enc dispatchThreadgroups:MTLSizeMake(SPK_BANDS, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            feat_buf = sc.buf0;
            feat_off = 0u;
        }

        // Stem Conv 0 (1 -> 32, 3x3 stride 1, ReLU): feat -> sc.buf1 (b)
        {
            spk_conv_params cp0 = {
                (uint32_t) f, (uint32_t) t, (uint32_t) f, (uint32_t) t, 1u, 32u, 3u, 1u, 1u, 0u, 1u, 0u
            };
            [enc setComputePipelineState:z->pso_conv0_f32];
            [enc setBuffer:feat_buf offset:feat_off atIndex:0];
            [enc setBuffer:z->vecs_f offset:z->conv0_w_off atIndex:1];
            [enc setBuffer:z->vecs_f offset:z->bias_off[0] atIndex:2];
            [enc setBuffer:sc.buf1 offset:b_off atIndex:3];
            [enc setBytes:&cp0 length:sizeof(cp0) atIndex:4];
            [enc dispatchThreadgroups:MTLSizeMake(((uint32_t) t + 15u) / 16u, ((uint32_t) f + 3u) / 4u, 1)
                threadsPerThreadgroup:MTLSizeMake(32, 4, 1)];
            ++layer;
        }

        // 4 ResNet34 stages (layers 1..35).
        for (int s = 0; s < 4; ++s) {
            const int channels = 32 << s;
            for (int bi = 0; bi < k_spk_stage_depth[s]; ++bi) {
                const int stride = (c == channels) ? 1 : 2;
                if (stop && stop(user)) {
                    [enc endEncoding];
                    ret = 0;
                    goto finish;
                }
                encode_conv_layer(enc, z, m, layer++, sc.buf1, b_off, sc.buf0, a_off, nil, 0u,
                                  f, t, stride, 1, 0);
                const int     second_idx = layer++;
                id<MTLBuffer> res_buf    = sc.buf1;
                size_t        res_o      = b_off;
                if (stride == 2) {
                    if (stop && stop(user)) {
                        [enc endEncoding];
                        ret = 0;
                        goto finish;
                    }
                    const int nf = (f + 1) / 2;
                    const int nt = (t + 1) / 2;
                    encode_conv_layer(enc, z, m, layer++, sc.buf1, b_off, sc.buf0, res_off, nil, 0u,
                                      f, t, 2, 0, 0);
                    res_buf = sc.buf0;
                    res_o   = res_off;
                    f       = nf;
                    t       = nt;
                    c       = channels;
                }
                if (stop && stop(user)) {
                    [enc endEncoding];
                    ret = 0;
                    goto finish;
                }
                const int is_last = (s == 3 && bi == k_spk_stage_depth[3] - 1);
                encode_conv_layer(enc, z, m, second_idx, sc.buf0, a_off,
                                  is_last ? z->io_buf : sc.buf1, is_last ? pb_off : b_off,
                                  res_buf, res_o, f, t, 1, 1, 1);
            }
            if (stop && s < 3) {
                [enc endEncoding];
                [cb commit];
                [cb waitUntilCompleted];
                if (cb.status != MTLCommandBufferStatusCompleted) {
                    ret = -1;
                    goto finish;
                }
                cb  = [z->queue commandBuffer];
                enc = [cb computeCommandEncoder];
                if (!cb || !enc) {
                    ret = -1;
                    goto finish;
                }
            }
        }

        if (n_ranges > 0) {
            encode_pool_and_fc(enc, z,
                               z->io_buf, pb_off,
                               z->io_buf, ranges_off,
                               sc.buf0, 0u,
                               z->io_buf, embs_off,
                               (uint32_t) t_out, (uint32_t) n_ranges);
        }

        [enc endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.status != MTLCommandBufferStatusCompleted) {
            ret = -1;
            goto finish;
        }

        memcpy(out_b, io_base + pb_off, (size_t) 10u * (size_t) t_out * SPK_DIM * sizeof(float));
        if (n_ranges > 0) {
            memcpy(out_embs, io_base + embs_off, (size_t) n_ranges * SPK_DIM * sizeof(float));
        }

        if (z->io_cap <= k_spk_keep_io_bytes) {
            z->plane_b_off   = pb_off;
            z->plane_b_src   = out_b;
            z->plane_b_t_out = t_out;
            z->plane_b_valid = 1;
        } else {
            trim_oversized_io_buf(z);
        }
        m->used_gpu = 1;

    finish:
        ore_metal_scratch_release(&sc, ret < 0 ? 1 : 0);
        if (ret != 1) {
            z->plane_b_valid = 0;
            trim_oversized_io_buf(z);
        }
        return ret;
    }
}

int ore_speaker_metal_mel_rows(
    ore_speaker * m,
    const float * pcm,
    int           n_samples,
    int           first_frame,
    int           frames,
    float *       mel_rows
) {
    const int n_new = frames - first_frame;
    if (!m || !pcm || !mel_rows || n_new <= 0 || first_frame < 0) return -1;
    OreSpeakerMetal * z = get_or_create_metal(m);
    if (!z) return -1;
    const int pcm_off_samp = first_frame * 160;
    const int pcm_len      = n_samples - pcm_off_samp;
    if (pcm_len < 400) return -1;
    const size_t pcm_bytes = align256((size_t) pcm_len * sizeof(float));
    const size_t mel_bytes = align256((size_t) n_new * SPK_BANDS * sizeof(float));
    @autoreleasepool {
        if (!ensure_io_buf(z, pcm_bytes + mel_bytes)) return -1;
        z->plane_b_valid = 0;
        uint8_t * io_base = (uint8_t *) z->io_buf.contents;
        memcpy(io_base, pcm + pcm_off_samp, (size_t) pcm_len * sizeof(float));

        id<MTLCommandBuffer>         cb  = [z->queue commandBuffer];
        id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
        if (!cb || !enc) return -1;
        spk_mel_params mp = { (uint32_t) n_new, 0u, 0u, 1u, 0u, 0u, 0u, 0u };
        [enc setComputePipelineState:z->pso_mel];
        [enc setBuffer:z->io_buf offset:0 atIndex:0];
        [enc setBuffer:z->vecs_f offset:z->win_off atIndex:1];
        [enc setBuffer:z->vecs_f offset:z->mel_w_off atIndex:2];
        [enc setBuffer:z->vecs_f offset:z->mel_b_off atIndex:3];
        [enc setBuffer:z->vecs_f offset:z->fft_cos_off atIndex:4];
        [enc setBuffer:z->vecs_f offset:z->fft_sin_off atIndex:5];
        [enc setBuffer:z->bitrev_i offset:0 atIndex:6];
        [enc setBuffer:z->io_buf offset:pcm_bytes atIndex:7];
        [enc setBytes:&mp length:sizeof(mp) atIndex:8];
        [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) n_new, 1, 1)
            threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
        [enc endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.status != MTLCommandBufferStatusCompleted) return -1;
        memcpy(mel_rows + (size_t) first_frame * SPK_BANDS, io_base + pcm_bytes,
               (size_t) n_new * SPK_BANDS * sizeof(float));
        trim_oversized_io_buf(z);
        return 1;
    }
}

int ore_speaker_metal_from_mel_rows(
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
    void *        user
) {
    return run_metal_impl(m, SPK_IN_MELR, mel_rows, 0, frames, cmvn_win, slice_from, slice_to,
                          out_b, ranges_lo, ranges_hi, n_ranges, out_embs, stop, user);
}

int ore_speaker_metal_resnet(
    ore_speaker * m,
    const float * feat_in,
    int           frames,
    float *       out_b,
    const int *   ranges_lo,
    const int *   ranges_hi,
    int           n_ranges,
    float *       out_embs,
    int           (*stop)(void *),
    void *        user
) {
    return run_metal_impl(m, SPK_IN_FEAT, feat_in, 0, frames, 0, 0, frames,
                          out_b, ranges_lo, ranges_hi, n_ranges, out_embs, stop, user);
}

int ore_speaker_metal_full(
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
    void *        user
) {
    return run_metal_impl(m, SPK_IN_PCM, pcm, n_samples, frames, cmvn_win, 0, frames,
                          out_b, ranges_lo, ranges_hi, n_ranges, out_embs, stop, user);
}

size_t ore_speaker_metal_plain_scratch(int frames, int t_out, size_t * out_need1) {
    const size_t plane_sz   = align256((size_t) SPK_BANDS * (size_t) frames * 32u * sizeof(float));
    const size_t res_sz     = align256((size_t) 40u * (size_t) ((frames + 1) / 2) * 64u * sizeof(float));
    const size_t mel_sz     = align256((size_t) SPK_BANDS * (size_t) frames * sizeof(float));
    const size_t stats_sz   = align256((size_t) (2 * t_out) * SPK_FC_IN * sizeof(float));
    const size_t plane_b_sz = align256((size_t) 10u * (size_t) t_out * SPK_DIM * sizeof(float));
    const size_t embs_sz    = align256((size_t) (2 * t_out) * SPK_DIM * sizeof(float));
    size_t need0 = align256(plane_sz + res_sz);
    if (stats_sz > need0) need0 = stats_sz;
    if (2u * mel_sz > need0) need0 = 2u * mel_sz;
    size_t need1 = plane_sz;
    const size_t b_need = align256(plane_b_sz + (plane_b_sz > embs_sz ? plane_b_sz : embs_sz));
    if (b_need > need1) need1 = b_need;
    if (out_need1) *out_need1 = need1;
    return need0;
}

size_t ore_speaker_metal_plain_ahead_scratch(int frames, int t_out, int done, int skip, size_t * out_need1) {
    const int    need_tail  = (done < t_out);
    const int    win_frames = need_tail ? (frames - skip * 8) : 0;
    const int    more       = need_tail ? ((win_frames + 7) / 8) : 0;
    const size_t plane_sz   = need_tail ? align256((size_t) SPK_BANDS * (size_t) win_frames * 32u * sizeof(float)) : 0u;
    const size_t res_sz     = need_tail ? align256((size_t) 40u * (size_t) ((win_frames + 1) / 2) * 64u * sizeof(float)) : 0u;
    const size_t feat_sz    = need_tail ? align256((size_t) SPK_BANDS * (size_t) win_frames * sizeof(float)) : 0u;
    const size_t stats_sz   = align256((size_t) (2 * t_out) * SPK_FC_IN * sizeof(float));
    const size_t plane_b_sz = align256((size_t) 10u * (size_t) t_out * SPK_DIM * sizeof(float));
    const size_t tail_pb_sz = need_tail ? align256((size_t) 10u * (size_t) more * SPK_DIM * sizeof(float)) : 0u;
    const size_t embs_sz    = align256((size_t) (2 * t_out) * SPK_DIM * sizeof(float));
    size_t need0 = align256(plane_sz + res_sz);
    if (stats_sz > need0) need0 = stats_sz;
    if (feat_sz > need0) need0 = feat_sz;
    const size_t tail_or_embs = tail_pb_sz > embs_sz ? tail_pb_sz : embs_sz;
    size_t need1 = align256(plane_b_sz + tail_or_embs);
    if (plane_sz > need1) need1 = plane_sz;
    if (out_need1) *out_need1 = need1;
    return need0;
}

int ore_speaker_metal_encode_plain_fddt_ahead(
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
    size_t                       out_fddt_off
) {
    if (!spk || !enc || !sc0 || !sc1 || !pcm_buf || !out_fddt_buf || frames <= 0 ||
        done <= 0 || skip < 0 || !settled_out || !norm_protos || !handicaps ||
        n_protos < 1 || n_protos > ORE_SPEAKER_MAX_PROTOS || !rel_energy || !voiced) {
        return 0;
    }
    OreSpeakerMetal * z = get_or_create_metal(spk);
    if (!z) return 0;

    const int    t_out      = (frames + 7) / 8;
    const int    eff_done   = done < t_out ? done : t_out;
    const int    need_tail  = (eff_done < t_out);
    const int    win_frames = need_tail ? (frames - skip * 8) : 0;
    const int    more       = need_tail ? ((win_frames + 7) / 8) : 0;
    const int    n_win      = 2 * t_out;
    const size_t plane_sz   = need_tail ? align256((size_t) SPK_BANDS * (size_t) win_frames * 32u * sizeof(float)) : 0u;
    const size_t plane_b_sz = align256((size_t) 10u * (size_t) t_out * SPK_DIM * sizeof(float));

    // Populate metadata in fddt_meta_buf (~15 KB) + settled_out & mel_rows in io_buf.
    const size_t ranges_off = 0u;
    const size_t protos_off = align256(ranges_off + (size_t) n_win * sizeof(spk_win_range));
    const size_t hc_off     = align256(protos_off + (size_t) n_protos * SPK_DIM * sizeof(float));
    const size_t re_off     = align256(hc_off + (size_t) n_protos * sizeof(float));
    const size_t vf_off     = align256(re_off + (size_t) t_out * sizeof(float));
    const size_t meta_need  = align256(vf_off + (size_t) t_out * sizeof(float));
    if (!ensure_fddt_meta(z, meta_need)) return 0;

    const size_t settled_sz  = align256((size_t) eff_done * 10u * SPK_DIM * sizeof(float));
    const size_t mel_rows_sz = need_tail ? align256((size_t) frames * SPK_BANDS * sizeof(float)) : 0u;
    const size_t settled_off = 0u;
    const size_t mel_off     = settled_sz;
    if (!ensure_io_buf(z, settled_sz + mel_rows_sz)) return 0;
    z->plane_b_valid = 0;

    uint8_t * mb = (uint8_t *) z->fddt_meta_buf.contents;
    spk_win_range * wr = (spk_win_range *) (mb + ranges_off);
    for (int t = 0; t < t_out; ++t) {
        spk_centered_range_u32(t_out, t, ORE_SPEAKER_FDDT_WIN_SHORT, &wr[t].lo, &wr[t].hi);
        spk_centered_range_u32(t_out, t, ORE_SPEAKER_FDDT_WIN_LONG, &wr[t_out + t].lo, &wr[t_out + t].hi);
    }
    memcpy(mb + protos_off, norm_protos, (size_t) n_protos * SPK_DIM * sizeof(float));
    memcpy(mb + hc_off, handicaps, (size_t) n_protos * sizeof(float));
    memcpy(mb + re_off, rel_energy, (size_t) t_out * sizeof(float));
    memcpy(mb + vf_off, voiced, (size_t) t_out * sizeof(float));

    uint8_t * io = (uint8_t *) z->io_buf.contents;
    memcpy(io + settled_off, settled_out, (size_t) eff_done * 10u * SPK_DIM * sizeof(float));
    if (need_tail && n_mel_avail > 0 && mel_rows) {
        const int copy_m = n_mel_avail < frames ? n_mel_avail : frames;
        memcpy(io + mel_off, mel_rows, (size_t) copy_m * SPK_BANDS * sizeof(float));
    }

    if (need_tail) {
        const int have_mel = (n_mel_avail > 0 && mel_rows) ? (n_mel_avail < frames ? n_mel_avail : frames) : 0;
        if (have_mel < frames) {
            const int n_new = frames - have_mel;
            spk_mel_params mp_new = {
                (uint32_t) n_new, 0u, (uint32_t) have_mel, 1u, 0u, 0u, 0u, 0u
            };
            [enc setComputePipelineState:z->pso_mel];
            [enc setBuffer:pcm_buf offset:pcm_off atIndex:0];
            [enc setBuffer:z->vecs_f offset:z->win_off atIndex:1];
            [enc setBuffer:z->vecs_f offset:z->mel_w_off atIndex:2];
            [enc setBuffer:z->vecs_f offset:z->mel_b_off atIndex:3];
            [enc setBuffer:z->vecs_f offset:z->fft_cos_off atIndex:4];
            [enc setBuffer:z->vecs_f offset:z->fft_sin_off atIndex:5];
            [enc setBuffer:z->bitrev_i offset:0 atIndex:6];
            [enc setBuffer:z->io_buf offset:mel_off atIndex:7];
            [enc setBytes:&mp_new length:sizeof(mp_new) atIndex:8];
            [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) n_new, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
        }

        // Sliding-window CMVN over full [0..frames) sliced to [skip*8 .. frames) -> sc0[0].
        spk_mel_params mp_cmvn = {
            (uint32_t) frames, (uint32_t) ORE_SPEAKER_DEFAULT_CMVN,
            0u, 1u, (uint32_t) (skip * 8), (uint32_t) win_frames, 0u, 0u
        };
        [enc setComputePipelineState:z->pso_cmvn];
        [enc setBuffer:z->io_buf offset:mel_off atIndex:0];
        [enc setBuffer:sc0 offset:0u atIndex:1];
        [enc setBytes:&mp_cmvn length:sizeof(mp_cmvn) atIndex:2];
        [enc dispatchThreadgroups:MTLSizeMake(SPK_BANDS, 1, 1)
            threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

        // Stem Conv0 + 4 ResNet34 stages on ONLY the tail `win_frames`; final output -> sc1[plane_b_sz].
        int f = SPK_BANDS, t = win_frames, c = 32, layer = 0;
        {
            spk_conv_params cp0 = {
                (uint32_t) f, (uint32_t) t, (uint32_t) f, (uint32_t) t, 1u, 32u, 3u, 1u, 1u, 0u, 1u, 0u
            };
            [enc setComputePipelineState:z->pso_conv0_f32];
            [enc setBuffer:sc0 offset:0u atIndex:0];
            [enc setBuffer:z->vecs_f offset:z->conv0_w_off atIndex:1];
            [enc setBuffer:z->vecs_f offset:z->bias_off[0] atIndex:2];
            [enc setBuffer:sc1 offset:0u atIndex:3];
            [enc setBytes:&cp0 length:sizeof(cp0) atIndex:4];
            [enc dispatchThreadgroups:MTLSizeMake(((uint32_t) t + 15u) / 16u, ((uint32_t) f + 3u) / 4u, 1)
                threadsPerThreadgroup:MTLSizeMake(32, 4, 1)];
            ++layer;
        }
        const size_t res_off = plane_sz;
        for (int s = 0; s < 4; ++s) {
            const int channels = 32 << s;
            for (int bi = 0; bi < k_spk_stage_depth[s]; ++bi) {
                const int stride = (c == channels) ? 1 : 2;
                encode_conv_layer(enc, z, spk, layer++, sc1, 0u, sc0, 0u, nil, 0u,
                                  f, t, stride, 1, 0);
                const int     second_idx = layer++;
                id<MTLBuffer> res_buf    = sc1;
                size_t        res_o      = 0u;
                if (stride == 2) {
                    const int nf = (f + 1) / 2;
                    const int nt = (t + 1) / 2;
                    encode_conv_layer(enc, z, spk, layer++, sc1, 0u, sc0, res_off, nil, 0u,
                                      f, t, 2, 0, 0);
                    res_buf = sc0;
                    res_o   = res_off;
                    f       = nf;
                    t       = nt;
                    c       = channels;
                }
                const int is_last = (s == 3 && bi == k_spk_stage_depth[3] - 1);
                encode_conv_layer(enc, z, spk, second_idx, sc0, 0u,
                                  sc1, is_last ? plane_b_sz : 0u,
                                  res_buf, res_o, f, t, 1, 1, 1);
            }
        }
    }

    // Stitch settled[0..eff_done) + tail_b[eff_done..t_out) -> sc1[0..plane_b_sz).
    spk_stitch_params sp = { (uint32_t) t_out, (uint32_t) eff_done, (uint32_t) skip, (uint32_t) (need_tail ? more : 1) };
    [enc setComputePipelineState:z->pso_stitch_pb];
    [enc setBuffer:z->io_buf offset:settled_off atIndex:0];
    [enc setBuffer:sc1 offset:plane_b_sz atIndex:1];
    [enc setBuffer:sc1 offset:0u atIndex:2];
    [enc setBytes:&sp length:sizeof(sp) atIndex:3];
    [enc dispatchThreadgroups:MTLSizeMake(10, (NSUInteger) t_out, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

    // Short + long pooling (sc0[0]) -> FC + L2 norm (sc1[plane_b_sz]) -> plain FDDT.
    encode_pool_and_fc(enc, z,
                       sc1, 0u,
                       z->fddt_meta_buf, ranges_off,
                       sc0, 0u,
                       sc1, plane_b_sz,
                       (uint32_t) t_out, (uint32_t) n_win);

    spk_fddt_params fp = { (uint32_t) t_out, (uint32_t) n_protos, 0u, 0u };
    [enc setComputePipelineState:z->pso_plain_fddt];
    [enc setBuffer:sc1 offset:plane_b_sz atIndex:0];
    [enc setBuffer:z->fddt_meta_buf offset:protos_off atIndex:1];
    [enc setBuffer:z->fddt_meta_buf offset:hc_off atIndex:2];
    [enc setBuffer:z->fddt_meta_buf offset:re_off atIndex:3];
    [enc setBuffer:z->fddt_meta_buf offset:vf_off atIndex:4];
    [enc setBuffer:out_fddt_buf offset:out_fddt_off atIndex:5];
    [enc setBytes:&fp length:sizeof(fp) atIndex:6];
    [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) t_out, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];

    spk->used_gpu = 1;
    return 1;
}

int ore_speaker_metal_encode_plain_fddt(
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
    size_t                       out_fddt_off
) {
    if (!spk || !enc || !sc0 || !sc1 || !pcm_buf || !out_fddt_buf || frames <= 0 ||
        !norm_protos || !handicaps || n_protos < 1 || n_protos > ORE_SPEAKER_MAX_PROTOS ||
        !rel_energy || !voiced) {
        return 0;
    }
    OreSpeakerMetal * z = get_or_create_metal(spk);
    if (!z) return 0;

    const int    t_out      = (frames + 7) / 8;
    const int    n_win      = 2 * t_out;
    const size_t mel_sz     = align256((size_t) SPK_BANDS * (size_t) frames * sizeof(float));
    const size_t plane_sz   = align256((size_t) SPK_BANDS * (size_t) frames * 32u * sizeof(float));
    const size_t plane_b_sz = align256((size_t) 10u * (size_t) t_out * SPK_DIM * sizeof(float));

    const size_t ranges_off = 0u;
    const size_t protos_off = align256(ranges_off + (size_t) n_win * sizeof(spk_win_range));
    const size_t hc_off     = align256(protos_off + (size_t) n_protos * SPK_DIM * sizeof(float));
    const size_t re_off     = align256(hc_off + (size_t) n_protos * sizeof(float));
    const size_t vf_off     = align256(re_off + (size_t) t_out * sizeof(float));
    const size_t meta_need  = align256(vf_off + (size_t) t_out * sizeof(float));
    if (!ensure_fddt_meta(z, meta_need)) return 0;

    uint8_t * mb = (uint8_t *) z->fddt_meta_buf.contents;
    spk_win_range * wr = (spk_win_range *) (mb + ranges_off);
    for (int t = 0; t < t_out; ++t) {
        spk_centered_range_u32(t_out, t, ORE_SPEAKER_FDDT_WIN_SHORT, &wr[t].lo, &wr[t].hi);
        spk_centered_range_u32(t_out, t, ORE_SPEAKER_FDDT_WIN_LONG, &wr[t_out + t].lo, &wr[t_out + t].hi);
    }
    memcpy(mb + protos_off, norm_protos, (size_t) n_protos * SPK_DIM * sizeof(float));
    memcpy(mb + hc_off, handicaps, (size_t) n_protos * sizeof(float));
    memcpy(mb + re_off, rel_energy, (size_t) t_out * sizeof(float));
    memcpy(mb + vf_off, voiced, (size_t) t_out * sizeof(float));

    // 1. GPU Mel + sliding-window CMVN: pcm_buf -> sc0[0] -> sc0[mel_sz].
    spk_mel_params mp = {
        (uint32_t) frames, (uint32_t) ORE_SPEAKER_DEFAULT_CMVN,
        0u, 0u, 0u, (uint32_t) frames, 0u, 0u
    };
    [enc setComputePipelineState:z->pso_mel];
    [enc setBuffer:pcm_buf offset:pcm_off atIndex:0];
    [enc setBuffer:z->vecs_f offset:z->win_off atIndex:1];
    [enc setBuffer:z->vecs_f offset:z->mel_w_off atIndex:2];
    [enc setBuffer:z->vecs_f offset:z->mel_b_off atIndex:3];
    [enc setBuffer:z->vecs_f offset:z->fft_cos_off atIndex:4];
    [enc setBuffer:z->vecs_f offset:z->fft_sin_off atIndex:5];
    [enc setBuffer:z->bitrev_i offset:0 atIndex:6];
    [enc setBuffer:sc0 offset:0 atIndex:7];
    [enc setBytes:&mp length:sizeof(mp) atIndex:8];
    [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) frames, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

    [enc setComputePipelineState:z->pso_cmvn];
    [enc setBuffer:sc0 offset:0 atIndex:0];
    [enc setBuffer:sc0 offset:mel_sz atIndex:1];
    [enc setBytes:&mp length:sizeof(mp) atIndex:2];
    [enc dispatchThreadgroups:MTLSizeMake(SPK_BANDS, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

    // 2. Stem Conv0 (1 -> 32, 3x3 stride 1, ReLU): sc0[mel_sz] -> sc1[0].
    int f = SPK_BANDS, t = frames, c = 32, layer = 0;
    {
        spk_conv_params cp0 = {
            (uint32_t) f, (uint32_t) t, (uint32_t) f, (uint32_t) t, 1u, 32u, 3u, 1u, 1u, 0u, 1u, 0u
        };
        [enc setComputePipelineState:z->pso_conv0_f32];
        [enc setBuffer:sc0 offset:mel_sz atIndex:0];
        [enc setBuffer:z->vecs_f offset:z->conv0_w_off atIndex:1];
        [enc setBuffer:z->vecs_f offset:z->bias_off[0] atIndex:2];
        [enc setBuffer:sc1 offset:0u atIndex:3];
        [enc setBytes:&cp0 length:sizeof(cp0) atIndex:4];
        [enc dispatchThreadgroups:MTLSizeMake(((uint32_t) t + 15u) / 16u, ((uint32_t) f + 3u) / 4u, 1)
            threadsPerThreadgroup:MTLSizeMake(32, 4, 1)];
        ++layer;
    }

    // 3. Four ResNet34 stages (layers 1..35); final output writes disjointly to sc1[plane_b_sz].
    const size_t res_off = plane_sz;
    const size_t pb_off  = plane_b_sz;
    for (int s = 0; s < 4; ++s) {
        const int channels = 32 << s;
        for (int bi = 0; bi < k_spk_stage_depth[s]; ++bi) {
            const int stride = (c == channels) ? 1 : 2;
            encode_conv_layer(enc, z, spk, layer++, sc1, 0u, sc0, 0u, nil, 0u,
                              f, t, stride, 1, 0);
            const int     second_idx = layer++;
            id<MTLBuffer> res_buf    = sc1;
            size_t        res_o      = 0u;
            if (stride == 2) {
                const int nf = (f + 1) / 2;
                const int nt = (t + 1) / 2;
                encode_conv_layer(enc, z, spk, layer++, sc1, 0u, sc0, res_off, nil, 0u,
                                  f, t, 2, 0, 0);
                res_buf = sc0;
                res_o   = res_off;
                f       = nf;
                t       = nt;
                c       = channels;
            }
            const int is_last = (s == 3 && bi == k_spk_stage_depth[3] - 1);
            encode_conv_layer(enc, z, spk, second_idx, sc0, 0u,
                              sc1, is_last ? pb_off : 0u,
                              res_buf, res_o, f, t, 1, 1, 1);
        }
    }

    // 4. Short + long window stats pooling (sc0[0]) -> FC GEMM + L2 norm (sc1[0]).
    encode_pool_and_fc(enc, z,
                       sc1, pb_off,
                       z->fddt_meta_buf, ranges_off,
                       sc0, 0u,
                       sc1, 0u,
                       (uint32_t) t_out, (uint32_t) n_win);

    // 5. GPU plain FDDT reduction directly into out_fddt_buf[out_fddt_off].
    spk_fddt_params fp = { (uint32_t) t_out, (uint32_t) n_protos, 0u, 0u };
    [enc setComputePipelineState:z->pso_plain_fddt];
    [enc setBuffer:sc1 offset:0u atIndex:0];
    [enc setBuffer:z->fddt_meta_buf offset:protos_off atIndex:1];
    [enc setBuffer:z->fddt_meta_buf offset:hc_off atIndex:2];
    [enc setBuffer:z->fddt_meta_buf offset:re_off atIndex:3];
    [enc setBuffer:z->fddt_meta_buf offset:vf_off atIndex:4];
    [enc setBuffer:out_fddt_buf offset:out_fddt_off atIndex:5];
    [enc setBytes:&fp length:sizeof(fp) atIndex:6];
    [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) t_out, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];

    spk->used_gpu = 1;
    return 1;
}

int ore_speaker_metal_plain_fddt(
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
    void *        user
) {
    (void) user;
    if (stop != NULL) return -1;  // stage-split path handles mid-ResNet stop polling
    if (!spk || !pcm || n_samples <= 0 || frames <= 0 || !out_fddt || max_steps <= 0) return -1;
    OreSpeakerMetal * z = get_or_create_metal(spk);
    if (!z) return -1;
    const int    t_out     = (frames + 7) / 8;
    const size_t pcm_bytes = align256((size_t) n_samples * sizeof(float));
    const size_t fddt_sz   = align256((size_t) t_out * ORE_SPEAKER_FDDT_DIM * sizeof(float));
    size_t       need1     = 0u;
    const size_t need0     = ore_speaker_metal_plain_scratch(frames, t_out, &need1);

    @autoreleasepool {
        if (!ensure_io_buf(z, pcm_bytes + fddt_sz)) return -1;
        z->plane_b_valid = 0;
        ore_metal_scratch sc;
        if (!ore_metal_scratch_acquire(need0, need1, &sc)) return -1;

        uint8_t * io_base = (uint8_t *) z->io_buf.contents;
        memcpy(io_base, pcm, (size_t) n_samples * sizeof(float));

        id<MTLCommandBuffer>         cb  = [z->queue commandBuffer];
        id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
        int ok = 0;
        if (cb && enc) {
            ok = ore_speaker_metal_encode_plain_fddt(
                spk, enc, sc.buf0, sc.buf1,
                z->io_buf, 0u, frames,
                norm_protos, handicaps, n_protos,
                rel_energy, voiced,
                z->io_buf, pcm_bytes);
            [enc endEncoding];
            if (ok) {
                [cb commit];
                [cb waitUntilCompleted];
                ok = (cb.status == MTLCommandBufferStatusCompleted);
            }
        }
        if (ok) {
            const int n_write = t_out < max_steps ? t_out : max_steps;
            memcpy(out_fddt, io_base + pcm_bytes,
                   (size_t) n_write * ORE_SPEAKER_FDDT_DIM * sizeof(float));
        }
        ore_metal_scratch_release(&sc, ok ? 0 : 1);
        trim_oversized_io_buf(z);
        return ok ? 1 : -1;
    }
}

int ore_speaker_metal_project_ranges(
    ore_speaker * m,
    const float * plane_b,
    int           t_out,
    const int *   ranges_lo,
    const int *   ranges_hi,
    int           n_ranges,
    float *       out_embs
) {
    if (!m || !plane_b || t_out <= 0 || !ranges_lo || !ranges_hi || n_ranges <= 0 || !out_embs) return -1;
    OreSpeakerMetal * z = get_or_create_metal(m);
    if (!z) return -1;

    const size_t plane_b_sz  = align256((size_t) 10u * (size_t) t_out * SPK_DIM * sizeof(float));
    const size_t ranges_sz   = align256((size_t) n_ranges * sizeof(spk_win_range));
    const size_t embs_sz     = align256((size_t) n_ranges * SPK_DIM * sizeof(float));
    const size_t stats_bytes = align256((size_t) n_ranges * SPK_FC_IN * sizeof(float));

    int    reuse_pb   = 0;
    size_t pb_off     = 0u;
    size_t ranges_off = 0u;
    size_t embs_off   = 0u;
    size_t io_need    = 0u;
    if (z->plane_b_valid && z->plane_b_src == plane_b && z->plane_b_t_out == t_out && z->io_buf &&
        z->plane_b_off + plane_b_sz + ranges_sz + embs_sz <= z->io_cap) {
        reuse_pb   = 1;
        pb_off     = z->plane_b_off;
        ranges_off = pb_off + plane_b_sz;
        embs_off   = ranges_off + ranges_sz;
        io_need    = embs_off + embs_sz;
    } else {
        pb_off     = 0u;
        ranges_off = plane_b_sz;
        embs_off   = ranges_off + ranges_sz;
        io_need    = embs_off + embs_sz;
    }

    @autoreleasepool {
        if (!reuse_pb && !ensure_io_buf(z, io_need)) return -1;
        ore_metal_scratch sc;
        if (!ore_metal_scratch_acquire(stats_bytes, 0u, &sc)) return -1;

        uint8_t * io_base = (uint8_t *) z->io_buf.contents;
        if (!reuse_pb) {
            memcpy(io_base + pb_off, plane_b, (size_t) 10u * (size_t) t_out * SPK_DIM * sizeof(float));
        }
        spk_win_range * wr = (spk_win_range *) (io_base + ranges_off);
        for (int i = 0; i < n_ranges; ++i) {
            int lo = ranges_lo[i];
            int hi = ranges_hi[i];
            if (lo < 0) lo = 0;
            if (hi > t_out) hi = t_out;
            if (hi < lo) hi = lo;
            wr[i].lo = (uint32_t) lo;
            wr[i].hi = (uint32_t) hi;
        }

        id<MTLCommandBuffer>         cb  = [z->queue commandBuffer];
        id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
        if (!cb || !enc) {
            ore_metal_scratch_release(&sc, 1);
            return -1;
        }
        encode_pool_and_fc(enc, z,
                           z->io_buf, pb_off,
                           z->io_buf, ranges_off,
                           sc.buf0, 0u,
                           z->io_buf, embs_off,
                           (uint32_t) t_out, (uint32_t) n_ranges);
        [enc endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        const int ok = (cb.status == MTLCommandBufferStatusCompleted);
        if (ok) {
            memcpy(out_embs, io_base + embs_off, (size_t) n_ranges * SPK_DIM * sizeof(float));
            if (z->io_cap <= k_spk_keep_io_bytes) {
                z->plane_b_off   = pb_off;
                z->plane_b_src   = plane_b;
                z->plane_b_t_out = t_out;
                z->plane_b_valid = 1;
            } else {
                trim_oversized_io_buf(z);
            }
            m->used_gpu = 1;
        } else {
            z->plane_b_valid = 0;
            trim_oversized_io_buf(z);
        }
        ore_metal_scratch_release(&sc, ok ? 0 : 1);
        return ok ? 1 : -1;
    }
}

#else
typedef int ore_speaker_metal_unused_t;
#endif  // ORE_SPEAKER_METAL
