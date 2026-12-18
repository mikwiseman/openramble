// ore_metal.m - Apple Silicon Metal backend for ore (macOS & iOS arm64).
//
// Zero-copy mmap weights + fused simdgroup_matrix FastConformer encoder +
// GPU joint.enc projection. Compiled on Apple arm64 (macOS and iOS).
#include "ore_metal.h"

#if ORE_HAS_METAL

#if !__has_feature(objc_arc)
#error "ore_metal.m must be compiled with ARC (-fobjc-arc)"
#endif

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <pthread.h>
#include <unistd.h>

#include "ore_internal.h"
#include "ore_metal_shaders.h"

typedef struct {
    uint32_t M, N, K, out_stride, extra;
} mtl_gemm_params;

typedef struct {
    uint32_t T_mel, F0, H1, F1, len1, C;
} mtl_pre_conv0_params;

typedef struct {
    uint32_t H_in, F_in, H_out, F_out, len_out, C;
} mtl_pre_dw_params;

typedef struct {
    uint32_t T, d;
} mtl_ln_params;

typedef struct {
    uint32_t T, n_heads, hd;
    int32_t  att_band;
} mtl_attn_params;

typedef struct {
    uint32_t T, d, kk;
} mtl_dwconv_params;

typedef struct {
    uint32_t T, d, has_film, has_fddt;
} mtl_spk_cond_params;

enum {
    WT_Q4K = 0,
    WT_Q80 = 1,
    WT_F16 = 2,
    WT_F32 = 3,
    WT_COUNT = 4,
};

enum {
    EPI_HALF         = 0,
    EPI_SILU_HALF    = 1,
    EPI_ADD_F32      = 2,
    EPI_ADD_HALF_F32 = 3,
    EPI_BIAS_F32     = 4,
    EPI_RELU_BIAS_H  = 5,
    EPI_RELU_FLAT_H  = 6,
    EPI_F32          = 7,
    EPI_COUNT        = 8,
};

#define ORE_MTL_NO_AUX ((size_t) -1)

typedef struct {
    size_t dw_t;
    size_t bn_scale;
    size_t bn_bias;
    size_t ff1_l1_b;
    size_t ff1_l2_b;
    size_t att_q_b;
    size_t att_k_b;
    size_t att_v_b;
    size_t att_out_b;
    size_t att_pos_b;
    size_t pw1_b;
    size_t pw2_b;
    size_t ff2_l1_b;
    size_t ff2_l2_b;
    size_t spk_fddt_w;
    size_t spk_fddt_b;
    int    ff1_wkind;
    int    ff1_win;
    size_t ff1_off;
} mtl_block_aux;

#define ORE_MTL_MAX_WEIGHT_WINS 16

@interface OreMetalModel : NSObject {
@public
    id<MTLDevice>        device;
    id<MTLCommandQueue>  queue;
    id<MTLLibrary>       library;
    // Zero-copy mmap weight buffers: 1 buffer when the GGUF file fits within
    // device.maxBufferLength (macOS and modern iPhones), or overlapping
    // page-aligned windows (<= maxBufferLength each) on 256 MB-capped GPUs.
    id<MTLBuffer>        weight_bufs[ORE_MTL_MAX_WEIGHT_WINS];
    size_t               win_start[ORE_MTL_MAX_WEIGHT_WINS];
    size_t               win_end[ORE_MTL_MAX_WEIGHT_WINS];
    int                  n_wins;
    const uint8_t *      weights_base;
    id<MTLBuffer>        aux;           // c2_t, c5_t, dw_t, bn_scale, bn_bias
    size_t               c2_t_off;
    size_t               c5_t_off;
    mtl_block_aux *      blocks;
    int                  n_layers;
    int                  d_model;
    int                  d_ff;
    int                  can_gpu_enc_proj;

    id<MTLComputePipelineState> gemm[WT_COUNT][EPI_COUNT];
    id<MTLComputePipelineState> gemm_qkv[WT_COUNT];
    id<MTLComputePipelineState> pre_conv0;
    id<MTLComputePipelineState> pre_dw;
    id<MTLComputePipelineState> ln_f32_to_f16;
    id<MTLComputePipelineState> ln_chain;
    id<MTLComputePipelineState> ln_final;
    id<MTLComputePipelineState> attn_hd128;
    id<MTLComputePipelineState> attn_generic;
    id<MTLComputePipelineState> glu_f16;
    id<MTLComputePipelineState> dwconv_bn_silu;
    id<MTLComputePipelineState> apply_spk_cond;

    pthread_mutex_t prewarm_mu;
    id<MTLBuffer>   prewarm_buf;
    size_t          prewarm_cap;

    pthread_mutex_t pos_mu;
    id<MTLBuffer>   pos_proj;
    int             pos_cap;
}
@end

@implementation OreMetalModel
- (instancetype)init {
    self = [super init];
    if (self) {
        pthread_mutex_init(&prewarm_mu, NULL);
        pthread_mutex_init(&pos_mu, NULL);
    }
    return self;
}
- (void)dealloc {
    pthread_mutex_destroy(&prewarm_mu);
    pthread_mutex_destroy(&pos_mu);
    free(blocks);
}
@end

@interface OreMetalSession : NSObject {
@public
    OreMetalModel * mm;
    id<MTLBuffer> mel_buf;      size_t mel_cap;
    id<MTLBuffer> x_buf;        size_t x_cap;
    id<MTLBuffer> enc_proj_buf; size_t enc_proj_cap;
    // Two aliased private scratch buffers cover both subsampling (a1/b2/a2/b3/flat)
    // and all Conformer blocks (xn/h/q/k/v/o/gl/cv), saving ~27 MB at 30 s.
    id<MTLBuffer> scratch0;     size_t scratch0_cap;
    id<MTLBuffer> scratch1;     size_t scratch1_cap;
    id<MTLBuffer> ts_film_buf;  size_t ts_film_cap;
    id<MTLBuffer> ts_fddt_buf;  size_t ts_fddt_cap;
    id<MTLBuffer> dummy_buf;
}
@end

@implementation OreMetalSession
@end

static size_t align_up(size_t n, size_t a) { return (n + a - 1) & ~(a - 1); }

static int weight_kind(uint32_t t) {
    switch (t) {
        case ORE_T_Q4_K: return WT_Q4K;
        case ORE_T_Q8_0: return WT_Q80;
        case ORE_T_F16:  return WT_F16;
        case ORE_T_F32:  return WT_F32;
        default:         return -1;
    }
}

static inline int tensor_win(OreMetalModel * mm, const ore_tensor * t, size_t * out_off) {
    const size_t off = (size_t) (t->data - mm->weights_base);
    const size_t end = off + t->bytes;
    for (int i = 0; i < mm->n_wins; ++i) {
        if (off >= mm->win_start[i] && end <= mm->win_end[i]) {
            *out_off = off - mm->win_start[i];
            return i;
        }
    }
    return -1;
}

static inline id<MTLBuffer> tensor_buf(OreMetalModel * mm, const ore_tensor * t, size_t * out_off) {
    const int w = tensor_win(mm, t, out_off);
    return w >= 0 ? mm->weight_bufs[w] : nil;
}

static int check_tensor_window(OreMetalModel * mm, const ore_tensor * t) {
    size_t off = 0;
    return tensor_buf(mm, t, &off) != nil;
}

static int device_supported(id<MTLDevice> dev) {
    if (!dev) return 0;
#if TARGET_OS_SIMULATOR
    // Apple Silicon iOS Simulator reports supportsFamily:Apple7 == NO even
    // though the host Apple GPU executes simdgroup_matrix shaders cleanly.
    return 1;
#else
    return [dev supportsFamily:MTLGPUFamilyApple7] ? 1 : 0;
#endif
}

static id<MTLComputePipelineState> make_pipeline(id<MTLDevice> dev, id<MTLLibrary> lib, const char * name) {
    NSString * fname = [NSString stringWithUTF8String:name];
    id<MTLFunction> fn = [lib newFunctionWithName:fname];
    if (!fn) return nil;
    NSError * err = nil;
    return [dev newComputePipelineStateWithFunction:fn error:&err];
}

static id<MTLComputePipelineState> make_gemm_pipeline(id<MTLDevice> dev, id<MTLLibrary> lib, const char * name,
                                                      uint32_t epi) {
    MTLFunctionConstantValues * fcv = [[MTLFunctionConstantValues alloc] init];
    [fcv setConstantValue:&epi type:MTLDataTypeUInt atIndex:0];
    NSString * fname = [NSString stringWithUTF8String:name];
    NSError * err = nil;
    id<MTLFunction> fn = [lib newFunctionWithName:fname constantValues:fcv error:&err];
    if (!fn) return nil;
    return [dev newComputePipelineStateWithFunction:fn error:&err];
}

int ore_metal_available(void) {
    @autoreleasepool {
        return device_supported(MTLCreateSystemDefaultDevice());
    }
}

void ore_metal_model_destroy(ore_metal_model * mm) {
    if (!mm) return;
    @autoreleasepool {
        (void) CFBridgingRelease((CFTypeRef) mm);
    }
}

static ore_metal_model * create_metal_model(const struct ore_model * m) {
    if (m->sub_ch % 32 != 0 || m->d_model % 32 != 0 || m->d_ff % 32 != 0) return NULL;
    const uint8_t * base  = ore_gguf_base(m->g);
    const size_t    fsize = ore_gguf_file_bytes(m->g);
    if (!base || fsize == 0) return NULL;
    if (((uintptr_t) (m->pre_out_w.data - base) & 15u) != 0) return NULL;
    for (int l = 0; l < m->n_layers; ++l) {
        const ore_block * b = &m->blocks[l];
        if (weight_kind(b->ff1_l1.type) < 0 || weight_kind(b->ff1_l2.type) < 0 ||
            weight_kind(b->att_q.type) < 0 || weight_kind(b->att_k.type) < 0 ||
            weight_kind(b->att_v.type) < 0 || weight_kind(b->att_out.type) < 0 ||
            weight_kind(b->att_pos.type) < 0 || weight_kind(b->pw1.type) < 0 ||
            weight_kind(b->pw2.type) < 0 || weight_kind(b->ff2_l1.type) < 0 ||
            weight_kind(b->ff2_l2.type) < 0) {
            return NULL;
        }
    }

    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!device_supported(dev)) return NULL;

        OreMetalModel * mm = [[OreMetalModel alloc] init];
        if (!mm) return NULL;
        mm->device       = dev;
        mm->weights_base = base;
        mm->n_layers     = m->n_layers;
        mm->d_model      = m->d_model;
        mm->d_ff         = m->d_ff;
        mm->can_gpu_enc_proj = (weight_kind(m->enc_w_tensor.type) >= 0 && (m->joint_hidden % 4 == 0) &&
                                !(m->enc_w_tensor.type == ORE_T_Q4_K && m->d_model % ORE_Q4K_BLOCK != 0));

        mm->queue = [dev newCommandQueue];
        if (!mm->queue) return NULL;

        const size_t pg      = (size_t) getpagesize();
        const size_t map_len = align_up(fsize, pg);
        const size_t max_len = (size_t) [dev maxBufferLength];
        const size_t win_max = (max_len / pg) * pg;
        if (win_max < 64u * 1024u * 1024u) return NULL;

        if (map_len <= win_max) {
            id<MTLBuffer> wb = [dev newBufferWithBytesNoCopy:(void *) base
                                                      length:map_len
                                                     options:MTLResourceStorageModeShared
                                                 deallocator:nil];
#if !ORE_IOS
            // On iOS, never copy the 486 MB model into dirty anonymous GPU memory
            // (would trigger Jetsam OOM); fall back to zero-copy NEON CPU instead.
            if (!wb) {
                wb = [dev newBufferWithBytes:base length:fsize options:MTLResourceStorageModeShared];
            }
#endif
            if (!wb) return NULL;
            mm->weight_bufs[0] = wb;
            mm->win_start[0]   = 0;
            mm->win_end[0]     = map_len;
            mm->n_wins         = 1;
        } else {
            // Overlapping page-aligned zero-copy windows so every tensor fits
            // contiguously inside a single MTLBuffer <= maxBufferLength (e.g.,
            // 256 MB limit on 4 GB iPhones and iOS Simulator).
            const size_t overlap = align_up(32u * 1024u * 1024u, pg);
            const size_t step    = win_max - overlap;
            size_t start = 0;
            while (start < map_len) {
                if (mm->n_wins >= ORE_MTL_MAX_WEIGHT_WINS) return NULL;
                const size_t len = ORE_MIN(win_max, map_len - start);
                id<MTLBuffer> wb = [dev newBufferWithBytesNoCopy:(void *) (base + start)
                                                          length:len
                                                         options:MTLResourceStorageModeShared
                                                     deallocator:nil];
                if (!wb) return NULL;
                mm->weight_bufs[mm->n_wins] = wb;
                mm->win_start[mm->n_wins]   = start;
                mm->win_end[mm->n_wins]     = start + len;
                mm->n_wins++;
                if (start + len >= map_len) break;
                start += step;
            }
        }

        // Verify every tensor the Metal encoder reads lives inside one window.
        if (!check_tensor_window(mm, &m->c0w) || !check_tensor_window(mm, &m->c0b) ||
            !check_tensor_window(mm, &m->c2b) || !check_tensor_window(mm, &m->c3w) ||
            !check_tensor_window(mm, &m->c3b) || !check_tensor_window(mm, &m->c5b) ||
            !check_tensor_window(mm, &m->c6w) || !check_tensor_window(mm, &m->c6b) ||
            !check_tensor_window(mm, &m->pre_out_w) || !check_tensor_window(mm, &m->pre_out_b)) {
            return NULL;
        }
        if (mm->can_gpu_enc_proj &&
            (!check_tensor_window(mm, &m->enc_w_tensor) || !check_tensor_window(mm, &m->enc_b_tensor))) {
            mm->can_gpu_enc_proj = 0;
        }
        for (int l = 0; l < m->n_layers; ++l) {
            const ore_block * b = &m->blocks[l];
            if (!check_tensor_window(mm, &b->norm_ff1_w)  || !check_tensor_window(mm, &b->norm_ff1_b) ||
                !check_tensor_window(mm, &b->ff1_l1)      || !check_tensor_window(mm, &b->ff1_l2) ||
                !check_tensor_window(mm, &b->norm_attn_w) || !check_tensor_window(mm, &b->norm_attn_b) ||
                !check_tensor_window(mm, &b->att_q)       || !check_tensor_window(mm, &b->att_k) ||
                !check_tensor_window(mm, &b->att_v)       || !check_tensor_window(mm, &b->att_out) ||
                !check_tensor_window(mm, &b->att_pos)     || !check_tensor_window(mm, &b->pos_u) ||
                !check_tensor_window(mm, &b->pos_v)       || !check_tensor_window(mm, &b->norm_conv_w) ||
                !check_tensor_window(mm, &b->norm_conv_b) || !check_tensor_window(mm, &b->pw1) ||
                !check_tensor_window(mm, &b->pw2)         || !check_tensor_window(mm, &b->norm_ff2_w) ||
                !check_tensor_window(mm, &b->norm_ff2_b)  || !check_tensor_window(mm, &b->ff2_l1) ||
                !check_tensor_window(mm, &b->ff2_l2)      || !check_tensor_window(mm, &b->norm_out_w) ||
                !check_tensor_window(mm, &b->norm_out_b)) {
                return NULL;
            }
        }

        mm->blocks = (mtl_block_aux *) calloc((size_t) m->n_layers, sizeof(mtl_block_aux));
        if (!mm->blocks) return NULL;

        size_t aux_off = 0;
        const size_t c_tap_bytes = (size_t) 9 * (size_t) m->sub_ch * sizeof(float);
        mm->c2_t_off = aux_off; aux_off = align_up(aux_off + c_tap_bytes, 256);
        mm->c5_t_off = aux_off; aux_off = align_up(aux_off + c_tap_bytes, 256);

        const size_t dw_bytes   = (size_t) m->conv_kernel * (size_t) m->d_model * sizeof(float);
        const size_t bn_bytes   = (size_t) m->d_model * sizeof(float);
        const size_t dff_bytes  = (size_t) m->d_ff * sizeof(float);
        const size_t d2_bytes   = (size_t) (2 * m->d_model) * sizeof(float);
        const size_t fddtw_bytes = (size_t) (2 * m->d_model) * 4u * sizeof(float);
#define AUX_ALLOC(dst_off, ptr, bytes) \
        do { \
            if (ptr) { (dst_off) = aux_off; aux_off = align_up(aux_off + (bytes), 256); } \
            else { (dst_off) = ORE_MTL_NO_AUX; } \
        } while (0)
        for (int l = 0; l < m->n_layers; ++l) {
            const ore_block * blk = &m->blocks[l];
            mtl_block_aux *   ma  = &mm->blocks[l];
            ma->dw_t      = aux_off; aux_off = align_up(aux_off + dw_bytes, 256);
            ma->bn_scale  = aux_off; aux_off = align_up(aux_off + bn_bytes, 256);
            ma->bn_bias   = aux_off; aux_off = align_up(aux_off + bn_bytes, 256);
            AUX_ALLOC(ma->ff1_l1_b,   blk->ff1_l1_b,   dff_bytes);
            AUX_ALLOC(ma->ff1_l2_b,   blk->ff1_l2_b,   bn_bytes);
            AUX_ALLOC(ma->att_q_b,    blk->att_q_b,    bn_bytes);
            AUX_ALLOC(ma->att_k_b,    blk->att_k_b,    bn_bytes);
            AUX_ALLOC(ma->att_v_b,    blk->att_v_b,    bn_bytes);
            AUX_ALLOC(ma->att_out_b,  blk->att_out_b,  bn_bytes);
            AUX_ALLOC(ma->att_pos_b,  blk->att_pos_b,  bn_bytes);
            AUX_ALLOC(ma->pw1_b,      blk->pw1_b,      d2_bytes);
            AUX_ALLOC(ma->pw2_b,      blk->pw2_b,      bn_bytes);
            AUX_ALLOC(ma->ff2_l1_b,   blk->ff2_l1_b,   dff_bytes);
            AUX_ALLOC(ma->ff2_l2_b,   blk->ff2_l2_b,   bn_bytes);
            AUX_ALLOC(ma->spk_fddt_w, blk->has_spk_fddt ? blk->spk_fddt_w : NULL, fddtw_bytes);
            AUX_ALLOC(ma->spk_fddt_b, blk->has_spk_fddt ? blk->spk_fddt_b : NULL, d2_bytes);
            ma->ff1_wkind = weight_kind(blk->ff1_l1.type);
            ma->ff1_win   = tensor_win(mm, &blk->ff1_l1, &ma->ff1_off);
        }
#undef AUX_ALLOC
        mm->aux = [dev newBufferWithLength:aux_off options:MTLResourceStorageModeShared];
        if (!mm->aux) return NULL;
        uint8_t * ap = (uint8_t *) [mm->aux contents];
        memcpy(ap + mm->c2_t_off, m->c2_t, c_tap_bytes);
        memcpy(ap + mm->c5_t_off, m->c5_t, c_tap_bytes);
#define AUX_COPY(off, ptr, bytes) do { if ((off) != ORE_MTL_NO_AUX) memcpy(ap + (off), (ptr), (bytes)); } while (0)
        for (int l = 0; l < m->n_layers; ++l) {
            const ore_block *     blk = &m->blocks[l];
            const mtl_block_aux * ma  = &mm->blocks[l];
            memcpy(ap + ma->dw_t,     blk->dw_t,     dw_bytes);
            memcpy(ap + ma->bn_scale, blk->bn_scale, bn_bytes);
            memcpy(ap + ma->bn_bias,  blk->bn_bias,  bn_bytes);
            AUX_COPY(ma->ff1_l1_b,   blk->ff1_l1_b,   dff_bytes);
            AUX_COPY(ma->ff1_l2_b,   blk->ff1_l2_b,   bn_bytes);
            AUX_COPY(ma->att_q_b,    blk->att_q_b,    bn_bytes);
            AUX_COPY(ma->att_k_b,    blk->att_k_b,    bn_bytes);
            AUX_COPY(ma->att_v_b,    blk->att_v_b,    bn_bytes);
            AUX_COPY(ma->att_out_b,  blk->att_out_b,  bn_bytes);
            AUX_COPY(ma->att_pos_b,  blk->att_pos_b,  bn_bytes);
            AUX_COPY(ma->pw1_b,      blk->pw1_b,      d2_bytes);
            AUX_COPY(ma->pw2_b,      blk->pw2_b,      bn_bytes);
            AUX_COPY(ma->ff2_l1_b,   blk->ff2_l1_b,   dff_bytes);
            AUX_COPY(ma->ff2_l2_b,   blk->ff2_l2_b,   bn_bytes);
            AUX_COPY(ma->spk_fddt_w, blk->spk_fddt_w, fddtw_bytes);
            AUX_COPY(ma->spk_fddt_b, blk->spk_fddt_b, d2_bytes);
        }
#undef AUX_COPY

        MTLCompileOptions * opts = [[MTLCompileOptions alloc] init];
        if (@available(macOS 15.0, iOS 18.0, *)) {
            opts.mathMode = MTLMathModeFast;
        } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            opts.fastMathEnabled = YES;
#pragma clang diagnostic pop
        }
        NSString * src = [NSString stringWithUTF8String:k_ore_metal_source];
        NSError * err = nil;
        mm->library = [dev newLibraryWithSource:src options:opts error:&err];
        if (!mm->library) return NULL;

        mm->pre_conv0      = make_pipeline(dev, mm->library, "pre_conv0");
        mm->pre_dw         = make_pipeline(dev, mm->library, "pre_dw");
        mm->ln_f32_to_f16  = make_pipeline(dev, mm->library, "layer_norm_f32_to_f16");
        mm->ln_chain       = make_pipeline(dev, mm->library, "layer_norm_chain");
        mm->ln_final       = make_pipeline(dev, mm->library, "layer_norm_final");
        mm->attn_hd128     = make_pipeline(dev, mm->library, "rel_pos_attn_hd128");
        mm->attn_generic   = make_pipeline(dev, mm->library, "rel_pos_attn_generic");
        mm->glu_f16        = make_pipeline(dev, mm->library, "glu_f16");
        mm->dwconv_bn_silu = make_pipeline(dev, mm->library, "dwconv_bn_silu_f16");
        if (m->ts_has_film || m->ts_has_fddt) {
            mm->apply_spk_cond = make_pipeline(dev, mm->library, "apply_speaker_cond");
            if (!mm->apply_spk_cond) return NULL;
        }
        if (!mm->pre_conv0 || !mm->pre_dw || !mm->ln_f32_to_f16 || !mm->ln_chain || !mm->ln_final ||
            !mm->attn_hd128 || !mm->attn_generic || !mm->glu_f16 || !mm->dwconv_bn_silu) {
            return NULL;
        }

        static const char * const wnames[WT_COUNT]   = { "gemm_q4k", "gemm_q80", "gemm_f16", "gemm_f32" };
        static const char * const qkvnames[WT_COUNT] = { "gemm_qkv_q4k", "gemm_qkv_q80", "gemm_qkv_f16", "gemm_qkv_f32" };
        uint8_t needed[WT_COUNT][EPI_COUNT];
        uint8_t needed_qkv[WT_COUNT];
        memset(needed, 0, sizeof(needed));
        memset(needed_qkv, 0, sizeof(needed_qkv));
        needed[WT_F32][EPI_RELU_BIAS_H] = 1;
        needed[WT_F32][EPI_RELU_FLAT_H] = 1;
        int wk_pre = weight_kind(m->pre_out_w.type);
        if (wk_pre >= 0) needed[wk_pre][EPI_BIAS_F32] = 1;
        if (mm->can_gpu_enc_proj) needed[weight_kind(m->enc_w_tensor.type)][EPI_BIAS_F32] = 1;
        for (int l = 0; l < m->n_layers; ++l) {
            const ore_block * b = &m->blocks[l];
            needed[weight_kind(b->ff1_l1.type)][EPI_SILU_HALF]    = 1;
            needed[weight_kind(b->ff1_l2.type)][EPI_ADD_HALF_F32] = 1;
            const int wq = weight_kind(b->att_q.type);
            const int wk = weight_kind(b->att_k.type);
            const int wv = weight_kind(b->att_v.type);
            if (wq == wk && wk == wv && !b->att_q_b && !b->att_k_b && !b->att_v_b) {
                needed_qkv[wq] = 1;
            } else {
                needed[wq][EPI_HALF] = 1;
                needed[wk][EPI_HALF] = 1;
                needed[wv][EPI_HALF] = 1;
            }
            needed[weight_kind(b->att_pos.type)][EPI_HALF]        = 1;
            needed[weight_kind(b->att_out.type)][EPI_ADD_F32]     = 1;
            needed[weight_kind(b->pw1.type)][EPI_HALF]            = 1;
            needed[weight_kind(b->pw2.type)][EPI_ADD_F32]         = 1;
            needed[weight_kind(b->ff2_l1.type)][EPI_SILU_HALF]    = 1;
            needed[weight_kind(b->ff2_l2.type)][EPI_ADD_HALF_F32] = 1;
        }
        for (int w = 0; w < WT_COUNT; ++w) {
            if (needed_qkv[w]) {
                mm->gemm_qkv[w] = make_pipeline(dev, mm->library, qkvnames[w]);
                if (!mm->gemm_qkv[w]) return NULL;
            }
            for (int e = 0; e < EPI_COUNT; ++e) {
                if (!needed[w][e]) continue;
                mm->gemm[w][e] = make_gemm_pipeline(dev, mm->library, wnames[w], (uint32_t) e);
                if (!mm->gemm[w][e]) return NULL;
            }
        }
        return (ore_metal_model *) CFBridgingRetain(mm);
    }
}

static pthread_mutex_t k_model_init_mu = PTHREAD_MUTEX_INITIALIZER;

ore_metal_model * ore_metal_model_get(const struct ore_model * m) {
    if (!m) return NULL;
    struct ore_model * mut = (struct ore_model *) m;
    if (mut->metal) return mut->metal;
    pthread_mutex_lock(&k_model_init_mu);
    if (!mut->metal && !mut->metal_failed) {
        mut->metal = create_metal_model(m);
        if (!mut->metal) mut->metal_failed = 1;
    }
    ore_metal_model * mm = mut->metal;
    pthread_mutex_unlock(&k_model_init_mu);
    return mm;
}

ore_metal_session * ore_metal_session_create(const struct ore_model * m, ore_metal_model * mm_handle) {
    (void) m;
    if (!mm_handle) return NULL;
    @autoreleasepool {
        OreMetalModel * mm = (__bridge OreMetalModel *) mm_handle;
        OreMetalSession * ms = [[OreMetalSession alloc] init];
        if (!ms) return NULL;
        ms->mm = mm;
        ms->dummy_buf = [mm->device newBufferWithLength:64 options:MTLResourceStorageModePrivate];
        if (!ms->dummy_buf) return NULL;
        return (ore_metal_session *) CFBridgingRetain(ms);
    }
}

void ore_metal_session_destroy(ore_metal_session * ms) {
    if (!ms) return;
    @autoreleasepool {
        (void) CFBridgingRelease((CFTypeRef) ms);
    }
}

void ore_metal_session_trim(ore_metal_session * ms_handle, int trim_model_cache) {
    if (!ms_handle) return;
    @autoreleasepool {
        OreMetalSession * ms = (__bridge OreMetalSession *) ms_handle;
        ms->mel_buf      = nil; ms->mel_cap      = 0;
        ms->x_buf        = nil; ms->x_cap        = 0;
        ms->enc_proj_buf = nil; ms->enc_proj_cap = 0;
        ms->scratch0     = nil; ms->scratch0_cap = 0;
        ms->scratch1     = nil; ms->scratch1_cap = 0;
        ms->ts_film_buf  = nil; ms->ts_film_cap  = 0;
        ms->ts_fddt_buf  = nil; ms->ts_fddt_cap  = 0;
        if (trim_model_cache && ms->mm) {
            OreMetalModel * mm = ms->mm;
            pthread_mutex_lock(&mm->pos_mu);
            mm->pos_proj = nil;
            mm->pos_cap  = 0;
            pthread_mutex_unlock(&mm->pos_mu);
            pthread_mutex_lock(&mm->prewarm_mu);
            mm->prewarm_buf = nil;
            mm->prewarm_cap = 0;
            pthread_mutex_unlock(&mm->prewarm_mu);
        }
    }
}

#define ORE_MTL_PREWARM_M    128u
#define ORE_MTL_PREWARM_REPS 36

static int ensure_prewarm_scratch(OreMetalModel * mm, size_t need, id<MTLBuffer> __strong * out_buf) {
    pthread_mutex_lock(&mm->prewarm_mu);
    if (need > mm->prewarm_cap || !mm->prewarm_buf) {
        size_t alloc_sz = align_up(need, 4096);
        id<MTLBuffer> nb = [mm->device newBufferWithLength:alloc_sz options:MTLResourceStorageModePrivate];
        if (nb) {
            mm->prewarm_buf = nb;
            mm->prewarm_cap = alloc_sz;
        }
    }
    id<MTLBuffer> buf = (mm->prewarm_cap >= need) ? mm->prewarm_buf : nil;
    pthread_mutex_unlock(&mm->prewarm_mu);
    *out_buf = buf;
    return buf != nil;
}

static size_t prewarm_a_bytes(const OreMetalModel * mm) {
    return align_up((size_t) ORE_MTL_PREWARM_M * (size_t) mm->d_model * sizeof(uint16_t), 256);
}

static size_t prewarm_total_bytes(const OreMetalModel * mm) {
    const size_t a_bytes = prewarm_a_bytes(mm);
    const size_t y_bytes = align_up((size_t) ORE_MTL_PREWARM_M * (size_t) mm->d_ff * sizeof(uint16_t), 256);
    return align_up(a_bytes + y_bytes, 4096);
}

void ore_metal_session_wake(ore_metal_session * ms_handle) {
    if (!ms_handle) return;
    @autoreleasepool {
        OreMetalSession * ms = (__bridge OreMetalSession *) ms_handle;
        OreMetalModel * mm = ms->mm;
        if (!mm || !mm->queue || !mm->blocks || mm->n_layers <= 0 || mm->d_model <= 0 || mm->d_ff <= 0) return;
        const mtl_block_aux * b = &mm->blocks[0];
        if (b->ff1_wkind < 0 || b->ff1_wkind >= WT_COUNT || b->ff1_win < 0 || b->ff1_win >= mm->n_wins) return;
        id<MTLComputePipelineState> pso = mm->gemm[b->ff1_wkind][EPI_SILU_HALF];
        id<MTLBuffer> wbuf = mm->weight_bufs[b->ff1_win];
        if (!pso || !wbuf) return;
        const size_t a_bytes = prewarm_a_bytes(mm);
        id<MTLBuffer> buf = nil;
        if (!ensure_prewarm_scratch(mm, prewarm_total_bytes(mm), &buf)) return;
        id<MTLCommandBuffer> cmd = [mm->queue commandBuffer];
        if (!cmd) return;
        id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
        if (!enc) return;
        const uint32_t N = (uint32_t) ORE_MIN(mm->d_ff, 64);
        mtl_gemm_params p = { 1u, N, (uint32_t) mm->d_model, N, 0u };
        [enc setComputePipelineState:pso];
        [enc setBuffer:buf  offset:0           atIndex:0];
        [enc setBuffer:wbuf offset:b->ff1_off  atIndex:1];
        [enc setBuffer:buf  offset:a_bytes     atIndex:2];
        [enc setBuffer:buf  offset:0           atIndex:3];
        [enc setBuffer:buf  offset:0           atIndex:4];
        [enc setBytes:&p length:sizeof(p) atIndex:5];
        [enc dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
        [enc endEncoding];
        [cmd commit];
    }
}

void ore_metal_session_prewarm(ore_metal_session * ms_handle) {
    if (!ms_handle) return;
    @autoreleasepool {
        OreMetalSession * ms = (__bridge OreMetalSession *) ms_handle;
        OreMetalModel * mm = ms->mm;
        if (!mm || !mm->queue || !mm->blocks || mm->n_layers <= 0 || mm->d_model <= 0 || mm->d_ff <= 0) return;
        const size_t a_bytes = prewarm_a_bytes(mm);
        id<MTLBuffer> buf = nil;
        if (!ensure_prewarm_scratch(mm, prewarm_total_bytes(mm), &buf)) return;
        id<MTLCommandBuffer> cmd = [mm->queue commandBuffer];
        if (!cmd) return;
        id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
        if (!enc) return;
        const uint32_t M = ORE_MTL_PREWARM_M;
        const uint32_t N = (uint32_t) mm->d_ff;
        const uint32_t K = (uint32_t) mm->d_model;
        mtl_gemm_params p = { M, N, K, N, 0u };
        const MTLSize grid = MTLSizeMake((N + 63u) / 64u, (M + 31u) / 32u, 1);
        const MTLSize tpg  = MTLSizeMake(128, 1, 1);
        for (int k = 0; k < ORE_MTL_PREWARM_REPS; ++k) {
            const mtl_block_aux * b = &mm->blocks[k % mm->n_layers];
            if (b->ff1_wkind < 0 || b->ff1_wkind >= WT_COUNT || b->ff1_win < 0 || b->ff1_win >= mm->n_wins) continue;
            id<MTLComputePipelineState> pso = mm->gemm[b->ff1_wkind][EPI_SILU_HALF];
            id<MTLBuffer> wbuf = mm->weight_bufs[b->ff1_win];
            if (!pso || !wbuf) continue;
            [enc setComputePipelineState:pso];
            [enc setBuffer:buf  offset:0          atIndex:0];
            [enc setBuffer:wbuf offset:b->ff1_off atIndex:1];
            [enc setBuffer:buf  offset:a_bytes    atIndex:2];
            [enc setBuffer:buf  offset:0          atIndex:3];
            [enc setBuffer:buf  offset:0          atIndex:4];
            [enc setBytes:&p length:sizeof(p) atIndex:5];
            [enc dispatchThreadgroups:grid threadsPerThreadgroup:tpg];
        }
        [enc endEncoding];
        [cmd commit];
    }
}

static int ensure_buf(id<MTLDevice> dev, id<MTLBuffer> __strong * buf, size_t * cap, size_t need,
                      MTLResourceOptions opts) {
    if (need == 0) need = 64;
    if (need <= *cap && *buf != nil) return 1;
    size_t alloc_sz = align_up(need, 4096);
    id<MTLBuffer> nb = [dev newBufferWithLength:alloc_sz options:opts];
    if (!nb) return 0;
    *buf = nb;
    *cap = alloc_sz;
    return 1;
}

static void set_tensor(id<MTLComputeCommandEncoder> enc, OreMetalModel * mm, const ore_tensor * t, NSUInteger idx) {
    size_t off = 0;
    id<MTLBuffer> buf = tensor_buf(mm, t, &off);
    [enc setBuffer:buf offset:off atIndex:idx];
}

static void encode_gemm_raw(
    id<MTLComputeCommandEncoder> enc,
    OreMetalModel *              mm,
    id<MTLBuffer>                dummy,
    int                          wkind,
    int                          epi,
    id<MTLBuffer>                A_buf, size_t A_off,
    const ore_tensor *           W_t,
    id<MTLBuffer>                Y_h,   size_t Y_h_off,
    id<MTLBuffer>                Y_f,   size_t Y_f_off,
    id<MTLBuffer>                bias_buf, size_t bias_off,
    uint32_t M, uint32_t N, uint32_t K, uint32_t out_stride, uint32_t extra
) {
    mtl_gemm_params p = { M, N, K, out_stride, extra };
    size_t W_off = 0;
    id<MTLBuffer> W_buf = tensor_buf(mm, W_t, &W_off);
    [enc setComputePipelineState:mm->gemm[wkind][epi]];
    [enc setBuffer:A_buf offset:A_off atIndex:0];
    [enc setBuffer:W_buf offset:W_off atIndex:1];
    [enc setBuffer:(Y_h      ? Y_h      : dummy) offset:(Y_h      ? Y_h_off  : 0) atIndex:2];
    [enc setBuffer:(Y_f      ? Y_f      : dummy) offset:(Y_f      ? Y_f_off  : 0) atIndex:3];
    [enc setBuffer:(bias_buf ? bias_buf : dummy) offset:(bias_buf ? bias_off : 0) atIndex:4];
    [enc setBytes:&p length:sizeof(p) atIndex:5];
    [enc dispatchThreadgroups:MTLSizeMake((N + 63u) / 64u, (M + 31u) / 32u, 1)
        threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
}

static void encode_gemm(
    id<MTLComputeCommandEncoder> enc,
    OreMetalModel *              mm,
    id<MTLBuffer>                dummy,
    int                          wkind,
    int                          epi,
    id<MTLBuffer>                A_buf, size_t A_off,
    const ore_tensor *           W_t,
    id<MTLBuffer>                Y_h,   size_t Y_h_off,
    id<MTLBuffer>                Y_f,   size_t Y_f_off,
    const ore_tensor *           bias_t,
    uint32_t M, uint32_t N, uint32_t K, uint32_t out_stride, uint32_t extra
) {
    size_t b_off = 0;
    id<MTLBuffer> bias_buf = bias_t ? tensor_buf(mm, bias_t, &b_off) : nil;
    encode_gemm_raw(enc, mm, dummy, wkind, epi, A_buf, A_off, W_t, Y_h, Y_h_off, Y_f, Y_f_off,
                    bias_buf, b_off, M, N, K, out_stride, extra);
}

static void encode_gemm_aux(
    id<MTLComputeCommandEncoder> enc,
    OreMetalModel *              mm,
    id<MTLBuffer>                dummy,
    int                          wkind,
    int                          epi,
    id<MTLBuffer>                A_buf, size_t A_off,
    const ore_tensor *           W_t,
    id<MTLBuffer>                Y_h,   size_t Y_h_off,
    id<MTLBuffer>                Y_f,   size_t Y_f_off,
    size_t                       bias_aux_off,
    uint32_t M, uint32_t N, uint32_t K, uint32_t out_stride
) {
    const int has_b = (bias_aux_off != ORE_MTL_NO_AUX);
    encode_gemm_raw(enc, mm, dummy, wkind, epi, A_buf, A_off, W_t, Y_h, Y_h_off, Y_f, Y_f_off,
                    has_b ? mm->aux : nil, has_b ? bias_aux_off : 0, M, N, K, out_stride, has_b ? 1u : 0u);
}

static void encode_spk_cond(
    id<MTLComputeCommandEncoder> enc,
    OreMetalModel *              mm,
    OreMetalSession *            ms,
    const struct ore_model *     m,
    int                          l,
    int                          T,
    int                          have_fddt
) {
    const ore_block *     b  = &m->blocks[l];
    const mtl_block_aux * ma = &mm->blocks[l];
    const int use_film = b->has_spk_film;
    const int use_fddt = b->has_spk_fddt && have_fddt && ma->spk_fddt_w != ORE_MTL_NO_AUX;
    if (!use_film && !use_fddt) return;
    const size_t film_off = (size_t) l * (size_t) (2 * m->d_model) * sizeof(float);
    mtl_spk_cond_params sp = { (uint32_t) T, (uint32_t) m->d_model, (uint32_t) use_film, (uint32_t) use_fddt };
    [enc setComputePipelineState:mm->apply_spk_cond];
    [enc setBuffer:ms->x_buf                               offset:0                                   atIndex:0];
    [enc setBuffer:(use_film ? ms->ts_film_buf : ms->dummy_buf) offset:(use_film ? film_off : 0)      atIndex:1];
    [enc setBuffer:(use_fddt ? ms->ts_fddt_buf : ms->dummy_buf) offset:0                              atIndex:2];
    [enc setBuffer:(use_fddt ? mm->aux         : ms->dummy_buf) offset:(use_fddt ? ma->spk_fddt_w : 0) atIndex:3];
    [enc setBuffer:(use_fddt ? mm->aux         : ms->dummy_buf) offset:(use_fddt ? ma->spk_fddt_b : 0) atIndex:4];
    [enc setBytes:&sp length:sizeof(sp) atIndex:5];
    [enc dispatchThreads:MTLSizeMake((NSUInteger) m->d_model, (NSUInteger) T, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
}

// Returns 1 on success, 0 on OOM, -1 when GPU work is disallowed or failed.
static int ensure_pos_cache(const struct ore_model * m, OreMetalModel * mm, struct ore_session * s, int T) {
    if (T <= mm->pos_cap && mm->pos_proj != nil) return 1;
    pthread_mutex_lock(&mm->pos_mu);
    if (T <= mm->pos_cap && mm->pos_proj != nil) {
        pthread_mutex_unlock(&mm->pos_mu);
        return 1;
    }
    if (!ore_session_gpu_allowed(s)) {
        pthread_mutex_unlock(&mm->pos_mu);
        return -1;
    }
    int rc = 0;
    @autoreleasepool {
        int cap = ((T + 127) / 128) * 128;
#if ORE_IOS
        // Start at 128 frames (~12.5 MB, covers <= 10.2 s) on iPhone and grow
        // lazily only when a longer clip runs; trimmed on background/pressure.
        if (cap < 128) cap = 128;
#else
        if (cap < 384) cap = 384;  // cover every <= 30.7 s dictation from warmup without a key-up rebuild
#endif
        const int d = m->d_model;
        const int P = 2 * cap - 1;
        const size_t layer_bytes = (size_t) P * (size_t) d * sizeof(uint16_t);
        const size_t total_bytes = (size_t) m->n_layers * layer_bytes;

        if (total_bytes > (size_t) [mm->device maxBufferLength]) {
            // Fall back cleanly to CPU rather than failing with OOM if a very
            // long unsegmented clip on a deep (e.g. 42L) model exceeds GPU maxBufferLength.
            rc = -1;
        } else {
            id<MTLBuffer> pos_in   = [mm->device newBufferWithLength:layer_bytes options:MTLResourceStorageModeShared];
            id<MTLBuffer> new_proj = [mm->device newBufferWithLength:total_bytes options:MTLResourceStorageModePrivate];
            id<MTLBuffer> dummy    = [mm->device newBufferWithLength:64 options:MTLResourceStorageModePrivate];
            if (!pos_in || !new_proj || !dummy) {
                s->oom = 1;
                rc = 0;
            } else {
                uint16_t * dst = (uint16_t *) [pos_in contents];
                const float ln_10000 = (float) log(10000.0);
                for (int i = 0; i < P; ++i) {
                    const float rel = (float) (cap - 1 - i);
                    uint16_t * row = dst + (size_t) i * (size_t) d;
                    for (int kq = 0; kq < d / 2; ++kq) {
                        const float div = (float) exp((double) ((float) (2 * kq) * (-ln_10000 / (float) d)));
                        const float arg = rel * div;
                        row[2 * kq]     = ore_f32_to_f16((float) sin((double) arg));
                        row[2 * kq + 1] = ore_f32_to_f16((float) cos((double) arg));
                    }
                }
                id<MTLCommandBuffer> cmd = [mm->queue commandBuffer];
                id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
                for (int l = 0; l < m->n_layers; ++l) {
                    const ore_block * b = &m->blocks[l];
                    encode_gemm_aux(enc, mm, dummy, weight_kind(b->att_pos.type), EPI_HALF,
                                    pos_in, 0,
                                    &b->att_pos,
                                    new_proj, (size_t) l * layer_bytes,
                                    nil, 0, mm->blocks[l].att_pos_b,
                                    (uint32_t) P, (uint32_t) d, (uint32_t) d, (uint32_t) d);
                }
                [enc endEncoding];
                if (!ore_session_gpu_allowed(s)) {
                    rc = -1;
                } else {
                    [cmd commit];
                    [cmd waitUntilCompleted];
                    if (cmd.status == MTLCommandBufferStatusCompleted) {
                        mm->pos_proj = new_proj;
                        mm->pos_cap  = cap;
                        rc = 1;
                    } else {
                        rc = -1;
                    }
                }
            }
        }
    }
    pthread_mutex_unlock(&mm->pos_mu);
    return rc;
}

static int session_aborted(struct ore_session * s) {
    return s->abort_fn && s->abort_fn(s->abort_user);
}

int ore_metal_encode(struct ore_session * s, const float * mel, int T_mel, int n_samples,
                     const float ** enc_out, int * T_out) {
    const struct ore_model * m = s->m;
    if (!s->metal) return -1;
    if (!ore_session_gpu_allowed(s)) return -1;
    OreMetalSession * ms = (__bridge OreMetalSession *) s->metal;
    if (!ms->mm) return -1;
    OreMetalModel * mm = ms->mm;

    const int d = m->d_model, dff = m->d_ff, C = m->sub_ch, F0 = m->n_mels;
    const int F1 = F0 / 2, F2 = F0 / 4, F3 = F0 / 8;
    const int H1 = (T_mel - 1) / 2 + 1;
    const int H2 = (H1 - 1) / 2 + 1;
    const int H3 = (H2 - 1) / 2 + 1;
    int len1, len2, len3;
    if (m->length_masking) {
        const int len0 = n_samples / m->mel.hop_length;
        len1 = (len0 - 1) / 2 + 1;
        len2 = (len1 - 1) / 2 + 1;
        len3 = (len2 - 1) / 2 + 1;
    } else {
        len1 = H1;
        len2 = H2;
        len3 = H3;
    }
    const int T = ORE_MIN(len3, H3);
    if (T < 1) return 0;

    const int pc = ensure_pos_cache(m, mm, s, T);
    if (pc <= 0) return pc;
    if (session_aborted(s)) return 0;
    if (!ore_session_gpu_allowed(s)) return -1;

    @autoreleasepool {
        id<MTLDevice> dev = mm->device;
        const size_t mel_bytes      = (size_t) F0 * (size_t) T_mel * sizeof(float);
        const size_t a1_bytes       = (size_t) H1 * (size_t) F1 * (size_t) C * sizeof(uint16_t);
        const size_t b2_bytes       = (size_t) H2 * (size_t) F2 * (size_t) C * sizeof(uint16_t);
        const size_t b3_bytes       = (size_t) T  * (size_t) F3 * (size_t) C * sizeof(uint16_t);
        const size_t flat_bytes     = (size_t) T  * (size_t) C  * (size_t) F3 * sizeof(uint16_t);
        const size_t x_bytes        = (size_t) T  * (size_t) d  * sizeof(float);
        const size_t enc_proj_bytes = (size_t) T  * (size_t) m->joint_hidden * sizeof(float);
        const size_t td_h           = (size_t) T  * (size_t) d  * sizeof(uint16_t);
        const size_t h_bytes        = (size_t) T  * (size_t) ORE_MAX(dff, 2 * d) * sizeof(uint16_t);

        // Disjoint 256-byte aligned Conformer activation slices inside scratch0
        // (reusing the dead subsampling buffers). gl aliases q, cv aliases k.
        const size_t off_xn     = 0;
        const size_t off_h      = align_up(off_xn + td_h, 256);
        const size_t off_q      = align_up(off_h  + h_bytes, 256);
        const size_t off_k      = align_up(off_q  + td_h, 256);
        const size_t off_v      = align_up(off_k  + td_h, 256);
        const size_t off_o      = align_up(off_v  + td_h, 256);
        const size_t conf_bytes = align_up(off_o  + td_h, 256);
        const size_t s0_bytes   = ORE_MAX(ORE_MAX(a1_bytes, ORE_MAX(b2_bytes, flat_bytes)), conf_bytes);
        const size_t s1_bytes   = ORE_MAX(b2_bytes, b3_bytes);

        if (!ensure_buf(dev, &ms->mel_buf,      &ms->mel_cap,      mel_bytes,      MTLResourceStorageModeShared)  ||
            !ensure_buf(dev, &ms->x_buf,        &ms->x_cap,        x_bytes,        MTLResourceStorageModeShared)  ||
            !ensure_buf(dev, &ms->enc_proj_buf, &ms->enc_proj_cap, enc_proj_bytes, MTLResourceStorageModeShared)  ||
            !ensure_buf(dev, &ms->scratch0,     &ms->scratch0_cap, s0_bytes,       MTLResourceStorageModePrivate) ||
            !ensure_buf(dev, &ms->scratch1,     &ms->scratch1_cap, s1_bytes,       MTLResourceStorageModePrivate)) {
            s->oom = 1;
            return 0;
        }

        memcpy([ms->mel_buf contents], mel, mel_bytes);

        // Prepare Target-Speaker FiLM (computed once per utterance on CPU) & 80 ms FDDT slice.
        const int ts_active = s->has_owner && (m->ts_has_film || m->ts_has_fddt);
        const int ts_have_fddt = ts_active && m->ts_has_fddt && s->owner_fddt != NULL && s->owner_fddt_T > 0;
        if (ts_active && m->ts_has_film) {
            const size_t film_bytes = (size_t) m->n_layers * (size_t) (2 * d) * sizeof(float);
            if (!ensure_buf(dev, &ms->ts_film_buf, &ms->ts_film_cap, film_bytes, MTLResourceStorageModeShared)) {
                s->oom = 1;
                return 0;
            }
            float * h_tmp = ore_buf_need(&s->spk_h, (size_t) m->ts_film_rank);
            if (!h_tmp) {
                s->oom = 1;
                return 0;
            }
            float * film_dst = (float *) [ms->ts_film_buf contents];
            const int r = m->ts_film_rank, fd = m->ts_film_dim;
            for (int l = 0; l < m->n_layers; ++l) {
                const ore_block * blk = &m->blocks[l];
                float *           gb  = film_dst + (size_t) l * (size_t) (2 * d);
                if (!blk->has_spk_film) {
                    memset(gb, 0, (size_t) (2 * d) * sizeof(float));
                    continue;
                }
                s->k->gemv_f32(blk->spk_film_w1, r, fd, s->owner_emb, h_tmp);
                for (int i = 0; i < r; ++i) {
                    const float z = h_tmp[i] + blk->spk_film_b1[i];
                    h_tmp[i]      = z / (1.0f + ore_expf(-z));
                }
                s->k->gemv_f32(blk->spk_film_w2, 2 * d, r, h_tmp, gb);
                for (int ch = 0; ch < d; ++ch) {
                    gb[ch]     = tanhf(gb[ch] + blk->spk_film_b2[ch]);
                    gb[d + ch] = gb[d + ch] + blk->spk_film_b2[d + ch];
                }
            }
        }
        if (ts_have_fddt) {
            const size_t fddt_bytes = (size_t) T * 4u * sizeof(float);
            if (!ensure_buf(dev, &ms->ts_fddt_buf, &ms->ts_fddt_cap, fddt_bytes, MTLResourceStorageModeShared)) {
                s->oom = 1;
                return 0;
            }
            float * fdst = (float *) [ms->ts_fddt_buf contents];
            for (int t = 0; t < T; ++t) {
                int idx = s->fddt_frame_offset + t;
                if (idx < 0) idx = 0;
                if (idx >= s->owner_fddt_T) idx = s->owner_fddt_T - 1;
                memcpy(fdst + (size_t) t * 4u, s->owner_fddt + (size_t) idx * 4u, 4u * sizeof(float));
            }
        }

#if ORE_IOS
        // Chunk every 6 layers on iPhone so UI stays responsive and a sudden
        // background transition can fall back to CPU without waiting on a long
        // monolithic GPU submission.
        const int chunk_layers = (T > 32) ? 6 : m->n_layers;
#else
        const int chunk_layers = (s->abort_fn && T > 64) ? 8 : m->n_layers;
#endif
        const size_t pos_layer_bytes = (size_t) (2 * mm->pos_cap - 1) * (size_t) d * sizeof(uint16_t);
        const size_t pos_slice_off   = (size_t) (mm->pos_cap - T) * (size_t) d * sizeof(uint16_t);

        id<MTLCommandBuffer> cmd = [mm->queue commandBuffer];
        id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];

        // ---- Subsampling (ping-pong between scratch0 and scratch1) ----
        {
            mtl_pre_conv0_params p0 = { (uint32_t) T_mel, (uint32_t) F0, (uint32_t) H1, (uint32_t) F1,
                                        (uint32_t) len1, (uint32_t) C };
            [enc setComputePipelineState:mm->pre_conv0];
            [enc setBuffer:ms->mel_buf  offset:0 atIndex:0];
            set_tensor(enc, mm, &m->c0w, 1);
            set_tensor(enc, mm, &m->c0b, 2);
            [enc setBuffer:ms->scratch0 offset:0 atIndex:3];  // a1
            [enc setBytes:&p0 length:sizeof(p0) atIndex:4];
            [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) F1, (NSUInteger) H1, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            mtl_pre_dw_params p2 = { (uint32_t) H1, (uint32_t) F1, (uint32_t) H2, (uint32_t) F2,
                                     (uint32_t) len2, (uint32_t) C };
            [enc setComputePipelineState:mm->pre_dw];
            [enc setBuffer:ms->scratch0 offset:0 atIndex:0];  // a1
            [enc setBuffer:mm->aux      offset:mm->c2_t_off atIndex:1];
            set_tensor(enc, mm, &m->c2b, 2);
            [enc setBuffer:ms->scratch1 offset:0 atIndex:3];  // b2
            [enc setBytes:&p2 length:sizeof(p2) atIndex:4];
            [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) F2, (NSUInteger) H2, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            encode_gemm(enc, mm, ms->dummy_buf, WT_F32, EPI_RELU_BIAS_H,
                        ms->scratch1, 0, &m->c3w,
                        ms->scratch0, 0, nil, 0, &m->c3b,
                        (uint32_t) (H2 * F2), (uint32_t) C, (uint32_t) C, (uint32_t) C, 0);

            mtl_pre_dw_params p5 = { (uint32_t) H2, (uint32_t) F2, (uint32_t) T, (uint32_t) F3,
                                     (uint32_t) len3, (uint32_t) C };
            [enc setComputePipelineState:mm->pre_dw];
            [enc setBuffer:ms->scratch0 offset:0 atIndex:0];  // a2
            [enc setBuffer:mm->aux      offset:mm->c5_t_off atIndex:1];
            set_tensor(enc, mm, &m->c5b, 2);
            [enc setBuffer:ms->scratch1 offset:0 atIndex:3];  // b3
            [enc setBytes:&p5 length:sizeof(p5) atIndex:4];
            [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) F3, (NSUInteger) T, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            encode_gemm(enc, mm, ms->dummy_buf, WT_F32, EPI_RELU_FLAT_H,
                        ms->scratch1, 0, &m->c6w,
                        ms->scratch0, 0, nil, 0, &m->c6b,
                        (uint32_t) (T * F3), (uint32_t) C, (uint32_t) C, (uint32_t) (C * F3), (uint32_t) F3);

            encode_gemm(enc, mm, ms->dummy_buf, weight_kind(m->pre_out_w.type), EPI_BIAS_F32,
                        ms->scratch0, 0, &m->pre_out_w,
                        nil, 0, ms->x_buf, 0, &m->pre_out_b,
                        (uint32_t) T, (uint32_t) d, (uint32_t) (C * F3), (uint32_t) d, 0);
        }

        // ---- Conformer blocks ----
        const mtl_ln_params ln_p = { (uint32_t) T, (uint32_t) d };
        const int hd = d / m->n_heads;
        const mtl_attn_params attn_p = { (uint32_t) T, (uint32_t) m->n_heads, (uint32_t) hd, (int32_t) m->att_band };
        const mtl_dwconv_params dw_p = { (uint32_t) T, (uint32_t) d, (uint32_t) m->conv_kernel };
        id<MTLComputePipelineState> attn_pso = (hd == 128) ? mm->attn_hd128 : mm->attn_generic;
        const uint32_t n_tiles_d = ((uint32_t) d + 63u) / 64u;

        // Layer 0 speaker conditioning (when Lock ON) + norm_ff1
        // (layers 1..N-1 receive xn from the previous block's fused layer_norm_chain when unconditioned).
        if (ts_active && (m->blocks[0].has_spk_film || (m->blocks[0].has_spk_fddt && ts_have_fddt))) {
            encode_spk_cond(enc, mm, ms, m, 0, T, ts_have_fddt);
        }
        [enc setComputePipelineState:mm->ln_f32_to_f16];
        [enc setBuffer:ms->x_buf    offset:0 atIndex:0];
        [enc setBuffer:ms->scratch0 offset:off_xn atIndex:1];
        set_tensor(enc, mm, &m->blocks[0].norm_ff1_w, 2);
        set_tensor(enc, mm, &m->blocks[0].norm_ff1_b, 3);
        [enc setBytes:&ln_p length:sizeof(ln_p) atIndex:4];
        [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) T, 1, 1)
            threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

        for (int l = 0; l < m->n_layers; ++l) {
            if (l > 0 && (l % chunk_layers) == 0) {
                [enc endEncoding];
                if (!ore_session_gpu_allowed(s)) return -1;
                [cmd commit];
                [cmd waitUntilCompleted];
                if (session_aborted(s)) return 0;
                if (cmd.status != MTLCommandBufferStatusCompleted) return -1;
                if (!ore_session_gpu_allowed(s)) return -1;
                cmd = [mm->queue commandBuffer];
                enc = [cmd computeCommandEncoder];
            }

            const ore_block *     b  = &m->blocks[l];
            const mtl_block_aux * ma = &mm->blocks[l];

            // 1. FFN 1 (half-weighted)
            encode_gemm_aux(enc, mm, ms->dummy_buf, weight_kind(b->ff1_l1.type), EPI_SILU_HALF,
                            ms->scratch0, off_xn, &b->ff1_l1,
                            ms->scratch0, off_h, nil, 0, ma->ff1_l1_b,
                            (uint32_t) T, (uint32_t) dff, (uint32_t) d, (uint32_t) dff);

            encode_gemm_aux(enc, mm, ms->dummy_buf, weight_kind(b->ff1_l2.type), EPI_ADD_HALF_F32,
                            ms->scratch0, off_h, &b->ff1_l2,
                            nil, 0, ms->x_buf, 0, ma->ff1_l2_b,
                            (uint32_t) T, (uint32_t) d, (uint32_t) dff, (uint32_t) d);

            // 2. Self-Attention with fused QKV and cached relative positions
            [enc setComputePipelineState:mm->ln_f32_to_f16];
            [enc setBuffer:ms->x_buf    offset:0 atIndex:0];
            [enc setBuffer:ms->scratch0 offset:off_xn atIndex:1];
            set_tensor(enc, mm, &b->norm_attn_w, 2);
            set_tensor(enc, mm, &b->norm_attn_b, 3);
            [enc setBytes:&ln_p length:sizeof(ln_p) atIndex:4];
            [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) T, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            const int wq = weight_kind(b->att_q.type);
            const int wk = weight_kind(b->att_k.type);
            const int wv = weight_kind(b->att_v.type);
            if (wq == wk && wk == wv && mm->gemm_qkv[wq] &&
                ma->att_q_b == ORE_MTL_NO_AUX && ma->att_k_b == ORE_MTL_NO_AUX && ma->att_v_b == ORE_MTL_NO_AUX) {
                mtl_gemm_params qp = { (uint32_t) T, (uint32_t) d, (uint32_t) d, (uint32_t) d, n_tiles_d };
                [enc setComputePipelineState:mm->gemm_qkv[wq]];
                [enc setBuffer:ms->scratch0 offset:off_xn atIndex:0];
                set_tensor(enc, mm, &b->att_q, 1);
                set_tensor(enc, mm, &b->att_k, 2);
                set_tensor(enc, mm, &b->att_v, 3);
                [enc setBuffer:ms->scratch0 offset:off_q  atIndex:4];
                [enc setBuffer:ms->scratch0 offset:off_k  atIndex:5];
                [enc setBuffer:ms->scratch0 offset:off_v  atIndex:6];
                [enc setBytes:&qp length:sizeof(qp) atIndex:7];
                [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) (3u * n_tiles_d), (NSUInteger) ((T + 31) / 32), 1)
                    threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
            } else {
                encode_gemm_aux(enc, mm, ms->dummy_buf, wq, EPI_HALF,
                                ms->scratch0, off_xn, &b->att_q,
                                ms->scratch0, off_q, nil, 0, ma->att_q_b,
                                (uint32_t) T, (uint32_t) d, (uint32_t) d, (uint32_t) d);
                encode_gemm_aux(enc, mm, ms->dummy_buf, wk, EPI_HALF,
                                ms->scratch0, off_xn, &b->att_k,
                                ms->scratch0, off_k, nil, 0, ma->att_k_b,
                                (uint32_t) T, (uint32_t) d, (uint32_t) d, (uint32_t) d);
                encode_gemm_aux(enc, mm, ms->dummy_buf, wv, EPI_HALF,
                                ms->scratch0, off_xn, &b->att_v,
                                ms->scratch0, off_v, nil, 0, ma->att_v_b,
                                (uint32_t) T, (uint32_t) d, (uint32_t) d, (uint32_t) d);
            }

            [enc setComputePipelineState:attn_pso];
            [enc setBuffer:ms->scratch0 offset:off_q atIndex:0];
            [enc setBuffer:ms->scratch0 offset:off_k atIndex:1];
            [enc setBuffer:ms->scratch0 offset:off_v atIndex:2];
            [enc setBuffer:mm->pos_proj offset:(size_t) l * pos_layer_bytes + pos_slice_off atIndex:3];
            set_tensor(enc, mm, &b->pos_u, 4);
            set_tensor(enc, mm, &b->pos_v, 5);
            [enc setBuffer:ms->scratch0 offset:off_o atIndex:6];
            [enc setBytes:&attn_p length:sizeof(attn_p) atIndex:7];
            [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) ((T + 3) / 4), (NSUInteger) m->n_heads, 1)
                threadsPerThreadgroup:MTLSizeMake(32, 4, 1)];

            encode_gemm_aux(enc, mm, ms->dummy_buf, weight_kind(b->att_out.type), EPI_ADD_F32,
                            ms->scratch0, off_o, &b->att_out,
                            nil, 0, ms->x_buf, 0, ma->att_out_b,
                            (uint32_t) T, (uint32_t) d, (uint32_t) d, (uint32_t) d);

            // 3. Convolution module (gl aliases q, cv aliases k)
            [enc setComputePipelineState:mm->ln_f32_to_f16];
            [enc setBuffer:ms->x_buf    offset:0 atIndex:0];
            [enc setBuffer:ms->scratch0 offset:off_xn atIndex:1];
            set_tensor(enc, mm, &b->norm_conv_w, 2);
            set_tensor(enc, mm, &b->norm_conv_b, 3);
            [enc setBytes:&ln_p length:sizeof(ln_p) atIndex:4];
            [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) T, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            encode_gemm_aux(enc, mm, ms->dummy_buf, weight_kind(b->pw1.type), EPI_HALF,
                            ms->scratch0, off_xn, &b->pw1,
                            ms->scratch0, off_h, nil, 0, ma->pw1_b,
                            (uint32_t) T, (uint32_t) (2 * d), (uint32_t) d, (uint32_t) (2 * d));

            [enc setComputePipelineState:mm->glu_f16];
            [enc setBuffer:ms->scratch0 offset:off_h atIndex:0];
            [enc setBuffer:ms->scratch0 offset:off_q atIndex:1];
            [enc setBytes:&ln_p length:sizeof(ln_p) atIndex:2];
            [enc dispatchThreads:MTLSizeMake((NSUInteger) (d / 4), (NSUInteger) T, 1)
                threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];

            [enc setComputePipelineState:mm->dwconv_bn_silu];
            [enc setBuffer:ms->scratch0 offset:off_q atIndex:0];
            [enc setBuffer:mm->aux      offset:ma->dw_t atIndex:1];
            [enc setBuffer:mm->aux      offset:ma->bn_scale atIndex:2];
            [enc setBuffer:mm->aux      offset:ma->bn_bias atIndex:3];
            [enc setBuffer:ms->scratch0 offset:off_k atIndex:4];
            [enc setBytes:&dw_p length:sizeof(dw_p) atIndex:5];
            [enc dispatchThreads:MTLSizeMake((NSUInteger) d, (NSUInteger) T, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            encode_gemm_aux(enc, mm, ms->dummy_buf, weight_kind(b->pw2.type), EPI_ADD_F32,
                            ms->scratch0, off_k, &b->pw2,
                            nil, 0, ms->x_buf, 0, ma->pw2_b,
                            (uint32_t) T, (uint32_t) d, (uint32_t) d, (uint32_t) d);

            // 4. FFN 2 (half-weighted) + fused norm_out -> next norm_ff1
            [enc setComputePipelineState:mm->ln_f32_to_f16];
            [enc setBuffer:ms->x_buf    offset:0 atIndex:0];
            [enc setBuffer:ms->scratch0 offset:off_xn atIndex:1];
            set_tensor(enc, mm, &b->norm_ff2_w, 2);
            set_tensor(enc, mm, &b->norm_ff2_b, 3);
            [enc setBytes:&ln_p length:sizeof(ln_p) atIndex:4];
            [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) T, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            encode_gemm_aux(enc, mm, ms->dummy_buf, weight_kind(b->ff2_l1.type), EPI_SILU_HALF,
                            ms->scratch0, off_xn, &b->ff2_l1,
                            ms->scratch0, off_h, nil, 0, ma->ff2_l1_b,
                            (uint32_t) T, (uint32_t) dff, (uint32_t) d, (uint32_t) dff);

            encode_gemm_aux(enc, mm, ms->dummy_buf, weight_kind(b->ff2_l2.type), EPI_ADD_HALF_F32,
                            ms->scratch0, off_h, &b->ff2_l2,
                            nil, 0, ms->x_buf, 0, ma->ff2_l2_b,
                            (uint32_t) T, (uint32_t) d, (uint32_t) dff, (uint32_t) d);

            if (l + 1 < m->n_layers) {
                const ore_block * nb = &m->blocks[l + 1];
                const int next_cond = ts_active && (nb->has_spk_film || (nb->has_spk_fddt && ts_have_fddt));
                if (next_cond) {
                    // Apply norm_out -> speaker conditioning for layer l+1 -> norm_ff1 for layer l+1.
                    [enc setComputePipelineState:mm->ln_final];
                    [enc setBuffer:ms->x_buf    offset:0 atIndex:0];
                    [enc setBuffer:ms->scratch0 offset:off_xn atIndex:1];
                    set_tensor(enc, mm, &b->norm_out_w, 2);
                    set_tensor(enc, mm, &b->norm_out_b, 3);
                    [enc setBytes:&ln_p length:sizeof(ln_p) atIndex:4];
                    [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) T, 1, 1)
                        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

                    encode_spk_cond(enc, mm, ms, m, l + 1, T, ts_have_fddt);

                    [enc setComputePipelineState:mm->ln_f32_to_f16];
                    [enc setBuffer:ms->x_buf    offset:0 atIndex:0];
                    [enc setBuffer:ms->scratch0 offset:off_xn atIndex:1];
                    set_tensor(enc, mm, &nb->norm_ff1_w, 2);
                    set_tensor(enc, mm, &nb->norm_ff1_b, 3);
                    [enc setBytes:&ln_p length:sizeof(ln_p) atIndex:4];
                    [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) T, 1, 1)
                        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
                } else {
                    [enc setComputePipelineState:mm->ln_chain];
                    [enc setBuffer:ms->x_buf    offset:0 atIndex:0];
                    [enc setBuffer:ms->scratch0 offset:off_xn atIndex:1];
                    set_tensor(enc, mm, &b->norm_out_w, 2);
                    set_tensor(enc, mm, &b->norm_out_b, 3);
                    set_tensor(enc, mm, &nb->norm_ff1_w, 4);
                    set_tensor(enc, mm, &nb->norm_ff1_b, 5);
                    [enc setBytes:&ln_p length:sizeof(ln_p) atIndex:6];
                    [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) T, 1, 1)
                        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
                }
            } else {
                [enc setComputePipelineState:mm->ln_final];
                [enc setBuffer:ms->x_buf    offset:0 atIndex:0];
                [enc setBuffer:ms->scratch0 offset:off_xn atIndex:1];
                set_tensor(enc, mm, &b->norm_out_w, 2);
                set_tensor(enc, mm, &b->norm_out_b, 3);
                [enc setBytes:&ln_p length:sizeof(ln_p) atIndex:4];
                [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) T, 1, 1)
                    threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
            }
        }

        // Compute joint.enc projection on GPU right at the end of the same command buffer.
        if (mm->can_gpu_enc_proj) {
            encode_gemm(enc, mm, ms->dummy_buf, weight_kind(m->enc_w_tensor.type), EPI_BIAS_F32,
                        ms->scratch0, off_xn, &m->enc_w_tensor,
                        nil, 0, ms->enc_proj_buf, 0, &m->enc_b_tensor,
                        (uint32_t) T, (uint32_t) m->joint_hidden, (uint32_t) d,
                        (uint32_t) m->joint_hidden, 0);
        }

        [enc endEncoding];
        if (!ore_session_gpu_allowed(s)) return -1;
        [cmd commit];
        [cmd waitUntilCompleted];
        if (session_aborted(s)) return 0;
        if (cmd.status != MTLCommandBufferStatusCompleted) return -1;

        *enc_out = (const float *) [ms->x_buf contents];
        *T_out   = T;
        if (mm->can_gpu_enc_proj) {
            s->dec.ext_enc_proj = (const float *) [ms->enc_proj_buf contents];
        }
        return 1;
    }
}

#else
typedef int ore_metal_unused_t;
#endif  // ORE_HAS_METAL
