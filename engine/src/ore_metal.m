// ore_metal.m - Apple Silicon Metal backend for ore (macOS arm64).
//
// Zero-copy mmap weights + fused simdgroup_matrix FastConformer encoder +
// GPU joint.enc projection. Compiled only on macOS arm64.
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

typedef struct {
    size_t dw_t;
    size_t bn_scale;
    size_t bn_bias;
} mtl_block_aux;

@interface OreMetalModel : NSObject {
@public
    id<MTLDevice>        device;
    id<MTLCommandQueue>  queue;
    id<MTLLibrary>       library;
    id<MTLBuffer>        weights;       // zero-copy over mmap'd GGUF file
    const uint8_t *      weights_base;
    id<MTLBuffer>        aux;           // c2_t, c5_t, dw_t, bn_scale, bn_bias
    size_t               c2_t_off;
    size_t               c5_t_off;
    mtl_block_aux *      blocks;
    int                  n_layers;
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

    pthread_mutex_t pos_mu;
    id<MTLBuffer>   pos_proj;
    int             pos_cap;
}
@end

@implementation OreMetalModel
- (instancetype)init {
    self = [super init];
    if (self) {
        pthread_mutex_init(&pos_mu, NULL);
    }
    return self;
}
- (void)dealloc {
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
    id<MTLBuffer> a1_buf;       size_t a1_cap;
    id<MTLBuffer> b2_buf;       size_t b2_cap;
    id<MTLBuffer> a2_buf;       size_t a2_cap;
    id<MTLBuffer> b3_buf;       size_t b3_cap;
    id<MTLBuffer> flat_buf;     size_t flat_cap;
    id<MTLBuffer> xn_buf;       size_t xn_cap;
    id<MTLBuffer> h_buf;        size_t h_cap;
    id<MTLBuffer> q_buf;        size_t q_cap;
    id<MTLBuffer> k_buf;        size_t k_cap;
    id<MTLBuffer> v_buf;        size_t v_cap;
    id<MTLBuffer> o_buf;        size_t o_cap;
    id<MTLBuffer> gl_buf;       size_t gl_cap;
    id<MTLBuffer> cv_buf;       size_t cv_cap;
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

static size_t tensor_off(OreMetalModel * mm, const ore_tensor * t) {
    return (size_t) (t->data - mm->weights_base);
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
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) return 0;
        return [dev supportsFamily:MTLGPUFamilyApple7] ? 1 : 0;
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
        if (!dev || ![dev supportsFamily:MTLGPUFamilyApple7]) return NULL;

        OreMetalModel * mm = [[OreMetalModel alloc] init];
        if (!mm) return NULL;
        mm->device       = dev;
        mm->weights_base = base;
        mm->n_layers     = m->n_layers;
        mm->can_gpu_enc_proj = (weight_kind(m->enc_w_tensor.type) >= 0 && (m->joint_hidden % 4 == 0));

        mm->queue = [dev newCommandQueue];
        if (!mm->queue) return NULL;

        const size_t pg      = (size_t) getpagesize();
        const size_t map_len = align_up(fsize, pg);
        mm->weights = [dev newBufferWithBytesNoCopy:(void *) base
                                             length:map_len
                                            options:MTLResourceStorageModeShared
                                        deallocator:nil];
        if (!mm->weights) {
            mm->weights = [dev newBufferWithBytes:base length:fsize options:MTLResourceStorageModeShared];
            if (!mm->weights) return NULL;
        }

        mm->blocks = (mtl_block_aux *) calloc((size_t) m->n_layers, sizeof(mtl_block_aux));
        if (!mm->blocks) return NULL;

        size_t aux_off = 0;
        const size_t c_tap_bytes = (size_t) 9 * (size_t) m->sub_ch * sizeof(float);
        mm->c2_t_off = aux_off; aux_off = align_up(aux_off + c_tap_bytes, 256);
        mm->c5_t_off = aux_off; aux_off = align_up(aux_off + c_tap_bytes, 256);

        const size_t dw_bytes = (size_t) m->conv_kernel * (size_t) m->d_model * sizeof(float);
        const size_t bn_bytes = (size_t) m->d_model * sizeof(float);
        for (int l = 0; l < m->n_layers; ++l) {
            mm->blocks[l].dw_t     = aux_off; aux_off = align_up(aux_off + dw_bytes, 256);
            mm->blocks[l].bn_scale = aux_off; aux_off = align_up(aux_off + bn_bytes, 256);
            mm->blocks[l].bn_bias  = aux_off; aux_off = align_up(aux_off + bn_bytes, 256);
        }
        mm->aux = [dev newBufferWithLength:aux_off options:MTLResourceStorageModeShared];
        if (!mm->aux) return NULL;
        uint8_t * ap = (uint8_t *) [mm->aux contents];
        memcpy(ap + mm->c2_t_off, m->c2_t, c_tap_bytes);
        memcpy(ap + mm->c5_t_off, m->c5_t, c_tap_bytes);
        for (int l = 0; l < m->n_layers; ++l) {
            memcpy(ap + mm->blocks[l].dw_t,     m->blocks[l].dw_t,     dw_bytes);
            memcpy(ap + mm->blocks[l].bn_scale, m->blocks[l].bn_scale, bn_bytes);
            memcpy(ap + mm->blocks[l].bn_bias,  m->blocks[l].bn_bias,  bn_bytes);
        }

        MTLCompileOptions * opts = [[MTLCompileOptions alloc] init];
        if (@available(macOS 15.0, *)) {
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
            if (wq == wk && wk == wv) {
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

static void encode_gemm(
    id<MTLComputeCommandEncoder> enc,
    OreMetalModel *              mm,
    id<MTLBuffer>                dummy,
    int                          wkind,
    int                          epi,
    id<MTLBuffer>                A_buf, size_t A_off,
    id<MTLBuffer>                W_buf, size_t W_off,
    id<MTLBuffer>                Y_h,   size_t Y_h_off,
    id<MTLBuffer>                Y_f,   size_t Y_f_off,
    id<MTLBuffer>                bias,  size_t bias_off,
    uint32_t M, uint32_t N, uint32_t K, uint32_t out_stride, uint32_t extra
) {
    mtl_gemm_params p = { M, N, K, out_stride, extra };
    [enc setComputePipelineState:mm->gemm[wkind][epi]];
    [enc setBuffer:A_buf offset:A_off atIndex:0];
    [enc setBuffer:W_buf offset:W_off atIndex:1];
    [enc setBuffer:(Y_h  ? Y_h  : dummy) offset:(Y_h  ? Y_h_off  : 0) atIndex:2];
    [enc setBuffer:(Y_f  ? Y_f  : dummy) offset:(Y_f  ? Y_f_off  : 0) atIndex:3];
    [enc setBuffer:(bias ? bias : dummy) offset:(bias ? bias_off : 0) atIndex:4];
    [enc setBytes:&p length:sizeof(p) atIndex:5];
    [enc dispatchThreadgroups:MTLSizeMake((N + 63u) / 64u, (M + 31u) / 32u, 1)
        threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
}

static int ensure_pos_cache(const struct ore_model * m, OreMetalModel * mm, int T) {
    if (T <= mm->pos_cap && mm->pos_proj != nil) return 1;
    pthread_mutex_lock(&mm->pos_mu);
    if (T <= mm->pos_cap && mm->pos_proj != nil) {
        pthread_mutex_unlock(&mm->pos_mu);
        return 1;
    }
    int ok = 0;
    @autoreleasepool {
        int cap = ((T + 127) / 128) * 128;
        if (cap < 384) cap = 384;  // cover every <= 30.7 s dictation from warmup without a key-up rebuild
        const int d = m->d_model;
        const int P = 2 * cap - 1;
        const size_t layer_bytes = (size_t) P * (size_t) d * sizeof(uint16_t);
        const size_t total_bytes = (size_t) m->n_layers * layer_bytes;

        id<MTLBuffer> pos_in   = [mm->device newBufferWithLength:layer_bytes options:MTLResourceStorageModeShared];
        id<MTLBuffer> new_proj = [mm->device newBufferWithLength:total_bytes options:MTLResourceStorageModePrivate];
        id<MTLBuffer> dummy    = [mm->device newBufferWithLength:64 options:MTLResourceStorageModePrivate];
        if (pos_in && new_proj && dummy) {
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
                encode_gemm(enc, mm, dummy, weight_kind(b->att_pos.type), EPI_HALF,
                            pos_in, 0,
                            mm->weights, tensor_off(mm, &b->att_pos),
                            new_proj, (size_t) l * layer_bytes,
                            nil, 0, nil, 0,
                            (uint32_t) P, (uint32_t) d, (uint32_t) d, (uint32_t) d, 0);
            }
            [enc endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted];
            if (cmd.status == MTLCommandBufferStatusCompleted) {
                mm->pos_proj = new_proj;
                mm->pos_cap  = cap;
                ok = 1;
            }
        }
    }
    pthread_mutex_unlock(&mm->pos_mu);
    return ok;
}

static int session_aborted(struct ore_session * s) {
    return s->abort_fn && s->abort_fn(s->abort_user);
}

int ore_metal_encode(struct ore_session * s, const float * mel, int T_mel, int n_samples,
                     const float ** enc_out, int * T_out) {
    const struct ore_model * m = s->m;
    if (!s->metal) return 0;
    OreMetalSession * ms = (__bridge OreMetalSession *) s->metal;
    if (!ms->mm) return 0;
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

    if (!ensure_pos_cache(m, mm, T)) return 0;
    if (session_aborted(s)) return 0;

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

        if (!ensure_buf(dev, &ms->mel_buf,      &ms->mel_cap,      mel_bytes,      MTLResourceStorageModeShared)  ||
            !ensure_buf(dev, &ms->x_buf,        &ms->x_cap,        x_bytes,        MTLResourceStorageModeShared)  ||
            !ensure_buf(dev, &ms->enc_proj_buf, &ms->enc_proj_cap, enc_proj_bytes, MTLResourceStorageModeShared)  ||
            !ensure_buf(dev, &ms->a1_buf,       &ms->a1_cap,       a1_bytes,       MTLResourceStorageModePrivate) ||
            !ensure_buf(dev, &ms->b2_buf,       &ms->b2_cap,       b2_bytes,       MTLResourceStorageModePrivate) ||
            !ensure_buf(dev, &ms->a2_buf,       &ms->a2_cap,       b2_bytes,       MTLResourceStorageModePrivate) ||
            !ensure_buf(dev, &ms->b3_buf,       &ms->b3_cap,       b3_bytes,       MTLResourceStorageModePrivate) ||
            !ensure_buf(dev, &ms->flat_buf,     &ms->flat_cap,     flat_bytes,     MTLResourceStorageModePrivate) ||
            !ensure_buf(dev, &ms->xn_buf,       &ms->xn_cap,       td_h,           MTLResourceStorageModePrivate) ||
            !ensure_buf(dev, &ms->h_buf,        &ms->h_cap,        h_bytes,        MTLResourceStorageModePrivate) ||
            !ensure_buf(dev, &ms->q_buf,        &ms->q_cap,        td_h,           MTLResourceStorageModePrivate) ||
            !ensure_buf(dev, &ms->k_buf,        &ms->k_cap,        td_h,           MTLResourceStorageModePrivate) ||
            !ensure_buf(dev, &ms->v_buf,        &ms->v_cap,        td_h,           MTLResourceStorageModePrivate) ||
            !ensure_buf(dev, &ms->o_buf,        &ms->o_cap,        td_h,           MTLResourceStorageModePrivate) ||
            !ensure_buf(dev, &ms->gl_buf,       &ms->gl_cap,       td_h,           MTLResourceStorageModePrivate) ||
            !ensure_buf(dev, &ms->cv_buf,       &ms->cv_cap,       td_h,           MTLResourceStorageModePrivate)) {
            s->oom = 1;
            return 0;
        }

        memcpy([ms->mel_buf contents], mel, mel_bytes);

        const int chunk_layers = (s->abort_fn && T > 64) ? 8 : m->n_layers;
        const size_t pos_layer_bytes = (size_t) (2 * mm->pos_cap - 1) * (size_t) d * sizeof(uint16_t);
        const size_t pos_slice_off   = (size_t) (mm->pos_cap - T) * (size_t) d * sizeof(uint16_t);

        id<MTLCommandBuffer> cmd = [mm->queue commandBuffer];
        id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];

        // ---- Subsampling ----
        {
            mtl_pre_conv0_params p0 = { (uint32_t) T_mel, (uint32_t) F0, (uint32_t) H1, (uint32_t) F1,
                                        (uint32_t) len1, (uint32_t) C };
            [enc setComputePipelineState:mm->pre_conv0];
            [enc setBuffer:ms->mel_buf offset:0 atIndex:0];
            [enc setBuffer:mm->weights offset:tensor_off(mm, &m->c0w) atIndex:1];
            [enc setBuffer:mm->weights offset:tensor_off(mm, &m->c0b) atIndex:2];
            [enc setBuffer:ms->a1_buf  offset:0 atIndex:3];
            [enc setBytes:&p0 length:sizeof(p0) atIndex:4];
            [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) F1, (NSUInteger) H1, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            mtl_pre_dw_params p2 = { (uint32_t) H1, (uint32_t) F1, (uint32_t) H2, (uint32_t) F2,
                                     (uint32_t) len2, (uint32_t) C };
            [enc setComputePipelineState:mm->pre_dw];
            [enc setBuffer:ms->a1_buf  offset:0 atIndex:0];
            [enc setBuffer:mm->aux     offset:mm->c2_t_off atIndex:1];
            [enc setBuffer:mm->weights offset:tensor_off(mm, &m->c2b) atIndex:2];
            [enc setBuffer:ms->b2_buf  offset:0 atIndex:3];
            [enc setBytes:&p2 length:sizeof(p2) atIndex:4];
            [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) F2, (NSUInteger) H2, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            encode_gemm(enc, mm, ms->dummy_buf, WT_F32, EPI_RELU_BIAS_H,
                        ms->b2_buf, 0,
                        mm->weights, tensor_off(mm, &m->c3w),
                        ms->a2_buf, 0, nil, 0,
                        mm->weights, tensor_off(mm, &m->c3b),
                        (uint32_t) (H2 * F2), (uint32_t) C, (uint32_t) C, (uint32_t) C, 0);

            mtl_pre_dw_params p5 = { (uint32_t) H2, (uint32_t) F2, (uint32_t) T, (uint32_t) F3,
                                     (uint32_t) len3, (uint32_t) C };
            [enc setComputePipelineState:mm->pre_dw];
            [enc setBuffer:ms->a2_buf  offset:0 atIndex:0];
            [enc setBuffer:mm->aux     offset:mm->c5_t_off atIndex:1];
            [enc setBuffer:mm->weights offset:tensor_off(mm, &m->c5b) atIndex:2];
            [enc setBuffer:ms->b3_buf  offset:0 atIndex:3];
            [enc setBytes:&p5 length:sizeof(p5) atIndex:4];
            [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) F3, (NSUInteger) T, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            encode_gemm(enc, mm, ms->dummy_buf, WT_F32, EPI_RELU_FLAT_H,
                        ms->b3_buf, 0,
                        mm->weights, tensor_off(mm, &m->c6w),
                        ms->flat_buf, 0, nil, 0,
                        mm->weights, tensor_off(mm, &m->c6b),
                        (uint32_t) (T * F3), (uint32_t) C, (uint32_t) C, (uint32_t) (C * F3), (uint32_t) F3);

            encode_gemm(enc, mm, ms->dummy_buf, weight_kind(m->pre_out_w.type), EPI_BIAS_F32,
                        ms->flat_buf, 0,
                        mm->weights, tensor_off(mm, &m->pre_out_w),
                        nil, 0, ms->x_buf, 0,
                        mm->weights, tensor_off(mm, &m->pre_out_b),
                        (uint32_t) T, (uint32_t) d, (uint32_t) (C * F3), (uint32_t) d, 0);
        }

        // ---- 24 Conformer blocks ----
        const mtl_ln_params ln_p = { (uint32_t) T, (uint32_t) d };
        const int hd = d / m->n_heads;
        const mtl_attn_params attn_p = { (uint32_t) T, (uint32_t) m->n_heads, (uint32_t) hd, (int32_t) m->att_band };
        const mtl_dwconv_params dw_p = { (uint32_t) T, (uint32_t) d, (uint32_t) m->conv_kernel };
        id<MTLComputePipelineState> attn_pso = (hd == 128) ? mm->attn_hd128 : mm->attn_generic;
        const uint32_t n_tiles_d = ((uint32_t) d + 63u) / 64u;

        // Layer 0 norm_ff1 (layers 1..N-1 receive xn from the previous block's fused layer_norm_chain!)
        [enc setComputePipelineState:mm->ln_f32_to_f16];
        [enc setBuffer:ms->x_buf   offset:0 atIndex:0];
        [enc setBuffer:ms->xn_buf  offset:0 atIndex:1];
        [enc setBuffer:mm->weights offset:tensor_off(mm, &m->blocks[0].norm_ff1_w) atIndex:2];
        [enc setBuffer:mm->weights offset:tensor_off(mm, &m->blocks[0].norm_ff1_b) atIndex:3];
        [enc setBytes:&ln_p length:sizeof(ln_p) atIndex:4];
        [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) T, 1, 1)
            threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

        for (int l = 0; l < m->n_layers; ++l) {
            if (l > 0 && (l % chunk_layers) == 0) {
                [enc endEncoding];
                [cmd commit];
                [cmd waitUntilCompleted];
                if (cmd.status != MTLCommandBufferStatusCompleted || session_aborted(s)) return 0;
                cmd = [mm->queue commandBuffer];
                enc = [cmd computeCommandEncoder];
            }

            const ore_block * b = &m->blocks[l];

            // 1. FFN 1 (half-weighted)
            encode_gemm(enc, mm, ms->dummy_buf, weight_kind(b->ff1_l1.type), EPI_SILU_HALF,
                        ms->xn_buf, 0, mm->weights, tensor_off(mm, &b->ff1_l1),
                        ms->h_buf, 0, nil, 0, nil, 0,
                        (uint32_t) T, (uint32_t) dff, (uint32_t) d, (uint32_t) dff, 0);

            encode_gemm(enc, mm, ms->dummy_buf, weight_kind(b->ff1_l2.type), EPI_ADD_HALF_F32,
                        ms->h_buf, 0, mm->weights, tensor_off(mm, &b->ff1_l2),
                        nil, 0, ms->x_buf, 0, nil, 0,
                        (uint32_t) T, (uint32_t) d, (uint32_t) dff, (uint32_t) d, 0);

            // 2. Self-Attention with fused QKV and cached relative positions
            [enc setComputePipelineState:mm->ln_f32_to_f16];
            [enc setBuffer:ms->x_buf   offset:0 atIndex:0];
            [enc setBuffer:ms->xn_buf  offset:0 atIndex:1];
            [enc setBuffer:mm->weights offset:tensor_off(mm, &b->norm_attn_w) atIndex:2];
            [enc setBuffer:mm->weights offset:tensor_off(mm, &b->norm_attn_b) atIndex:3];
            [enc setBytes:&ln_p length:sizeof(ln_p) atIndex:4];
            [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) T, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            const int wq = weight_kind(b->att_q.type);
            const int wk = weight_kind(b->att_k.type);
            const int wv = weight_kind(b->att_v.type);
            if (wq == wk && wk == wv && mm->gemm_qkv[wq]) {
                mtl_gemm_params qp = { (uint32_t) T, (uint32_t) d, (uint32_t) d, (uint32_t) d, n_tiles_d };
                [enc setComputePipelineState:mm->gemm_qkv[wq]];
                [enc setBuffer:ms->xn_buf  offset:0 atIndex:0];
                [enc setBuffer:mm->weights offset:tensor_off(mm, &b->att_q) atIndex:1];
                [enc setBuffer:mm->weights offset:tensor_off(mm, &b->att_k) atIndex:2];
                [enc setBuffer:mm->weights offset:tensor_off(mm, &b->att_v) atIndex:3];
                [enc setBuffer:ms->q_buf   offset:0 atIndex:4];
                [enc setBuffer:ms->k_buf   offset:0 atIndex:5];
                [enc setBuffer:ms->v_buf   offset:0 atIndex:6];
                [enc setBytes:&qp length:sizeof(qp) atIndex:7];
                [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) (3u * n_tiles_d), (NSUInteger) ((T + 31) / 32), 1)
                    threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
            } else {
                encode_gemm(enc, mm, ms->dummy_buf, wq, EPI_HALF,
                            ms->xn_buf, 0, mm->weights, tensor_off(mm, &b->att_q),
                            ms->q_buf, 0, nil, 0, nil, 0,
                            (uint32_t) T, (uint32_t) d, (uint32_t) d, (uint32_t) d, 0);
                encode_gemm(enc, mm, ms->dummy_buf, wk, EPI_HALF,
                            ms->xn_buf, 0, mm->weights, tensor_off(mm, &b->att_k),
                            ms->k_buf, 0, nil, 0, nil, 0,
                            (uint32_t) T, (uint32_t) d, (uint32_t) d, (uint32_t) d, 0);
                encode_gemm(enc, mm, ms->dummy_buf, wv, EPI_HALF,
                            ms->xn_buf, 0, mm->weights, tensor_off(mm, &b->att_v),
                            ms->v_buf, 0, nil, 0, nil, 0,
                            (uint32_t) T, (uint32_t) d, (uint32_t) d, (uint32_t) d, 0);
            }

            [enc setComputePipelineState:attn_pso];
            [enc setBuffer:ms->q_buf    offset:0 atIndex:0];
            [enc setBuffer:ms->k_buf    offset:0 atIndex:1];
            [enc setBuffer:ms->v_buf    offset:0 atIndex:2];
            [enc setBuffer:mm->pos_proj offset:(size_t) l * pos_layer_bytes + pos_slice_off atIndex:3];
            [enc setBuffer:mm->weights  offset:tensor_off(mm, &b->pos_u) atIndex:4];
            [enc setBuffer:mm->weights  offset:tensor_off(mm, &b->pos_v) atIndex:5];
            [enc setBuffer:ms->o_buf    offset:0 atIndex:6];
            [enc setBytes:&attn_p length:sizeof(attn_p) atIndex:7];
            [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) ((T + 3) / 4), (NSUInteger) m->n_heads, 1)
                threadsPerThreadgroup:MTLSizeMake(32, 4, 1)];

            encode_gemm(enc, mm, ms->dummy_buf, weight_kind(b->att_out.type), EPI_ADD_F32,
                        ms->o_buf, 0, mm->weights, tensor_off(mm, &b->att_out),
                        nil, 0, ms->x_buf, 0, nil, 0,
                        (uint32_t) T, (uint32_t) d, (uint32_t) d, (uint32_t) d, 0);

            // 3. Convolution module
            [enc setComputePipelineState:mm->ln_f32_to_f16];
            [enc setBuffer:ms->x_buf   offset:0 atIndex:0];
            [enc setBuffer:ms->xn_buf  offset:0 atIndex:1];
            [enc setBuffer:mm->weights offset:tensor_off(mm, &b->norm_conv_w) atIndex:2];
            [enc setBuffer:mm->weights offset:tensor_off(mm, &b->norm_conv_b) atIndex:3];
            [enc setBytes:&ln_p length:sizeof(ln_p) atIndex:4];
            [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) T, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            encode_gemm(enc, mm, ms->dummy_buf, weight_kind(b->pw1.type), EPI_HALF,
                        ms->xn_buf, 0, mm->weights, tensor_off(mm, &b->pw1),
                        ms->h_buf, 0, nil, 0, nil, 0,
                        (uint32_t) T, (uint32_t) (2 * d), (uint32_t) d, (uint32_t) (2 * d), 0);

            [enc setComputePipelineState:mm->glu_f16];
            [enc setBuffer:ms->h_buf  offset:0 atIndex:0];
            [enc setBuffer:ms->gl_buf offset:0 atIndex:1];
            [enc setBytes:&ln_p length:sizeof(ln_p) atIndex:2];
            [enc dispatchThreads:MTLSizeMake((NSUInteger) (d / 4), (NSUInteger) T, 1)
                threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];

            [enc setComputePipelineState:mm->dwconv_bn_silu];
            [enc setBuffer:ms->gl_buf offset:0 atIndex:0];
            [enc setBuffer:mm->aux    offset:mm->blocks[l].dw_t atIndex:1];
            [enc setBuffer:mm->aux    offset:mm->blocks[l].bn_scale atIndex:2];
            [enc setBuffer:mm->aux    offset:mm->blocks[l].bn_bias atIndex:3];
            [enc setBuffer:ms->cv_buf offset:0 atIndex:4];
            [enc setBytes:&dw_p length:sizeof(dw_p) atIndex:5];
            [enc dispatchThreads:MTLSizeMake((NSUInteger) d, (NSUInteger) T, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            encode_gemm(enc, mm, ms->dummy_buf, weight_kind(b->pw2.type), EPI_ADD_F32,
                        ms->cv_buf, 0, mm->weights, tensor_off(mm, &b->pw2),
                        nil, 0, ms->x_buf, 0, nil, 0,
                        (uint32_t) T, (uint32_t) d, (uint32_t) d, (uint32_t) d, 0);

            // 4. FFN 2 (half-weighted) + fused norm_out -> next norm_ff1
            [enc setComputePipelineState:mm->ln_f32_to_f16];
            [enc setBuffer:ms->x_buf   offset:0 atIndex:0];
            [enc setBuffer:ms->xn_buf  offset:0 atIndex:1];
            [enc setBuffer:mm->weights offset:tensor_off(mm, &b->norm_ff2_w) atIndex:2];
            [enc setBuffer:mm->weights offset:tensor_off(mm, &b->norm_ff2_b) atIndex:3];
            [enc setBytes:&ln_p length:sizeof(ln_p) atIndex:4];
            [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) T, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            encode_gemm(enc, mm, ms->dummy_buf, weight_kind(b->ff2_l1.type), EPI_SILU_HALF,
                        ms->xn_buf, 0, mm->weights, tensor_off(mm, &b->ff2_l1),
                        ms->h_buf, 0, nil, 0, nil, 0,
                        (uint32_t) T, (uint32_t) dff, (uint32_t) d, (uint32_t) dff, 0);

            encode_gemm(enc, mm, ms->dummy_buf, weight_kind(b->ff2_l2.type), EPI_ADD_HALF_F32,
                        ms->h_buf, 0, mm->weights, tensor_off(mm, &b->ff2_l2),
                        nil, 0, ms->x_buf, 0, nil, 0,
                        (uint32_t) T, (uint32_t) d, (uint32_t) dff, (uint32_t) d, 0);

            if (l + 1 < m->n_layers) {
                const ore_block * nb = &m->blocks[l + 1];
                [enc setComputePipelineState:mm->ln_chain];
                [enc setBuffer:ms->x_buf   offset:0 atIndex:0];
                [enc setBuffer:ms->xn_buf  offset:0 atIndex:1];
                [enc setBuffer:mm->weights offset:tensor_off(mm, &b->norm_out_w) atIndex:2];
                [enc setBuffer:mm->weights offset:tensor_off(mm, &b->norm_out_b) atIndex:3];
                [enc setBuffer:mm->weights offset:tensor_off(mm, &nb->norm_ff1_w) atIndex:4];
                [enc setBuffer:mm->weights offset:tensor_off(mm, &nb->norm_ff1_b) atIndex:5];
                [enc setBytes:&ln_p length:sizeof(ln_p) atIndex:6];
                [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) T, 1, 1)
                    threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
            } else {
                [enc setComputePipelineState:mm->ln_final];
                [enc setBuffer:ms->x_buf   offset:0 atIndex:0];
                [enc setBuffer:ms->xn_buf  offset:0 atIndex:1];
                [enc setBuffer:mm->weights offset:tensor_off(mm, &b->norm_out_w) atIndex:2];
                [enc setBuffer:mm->weights offset:tensor_off(mm, &b->norm_out_b) atIndex:3];
                [enc setBytes:&ln_p length:sizeof(ln_p) atIndex:4];
                [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) T, 1, 1)
                    threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
            }
        }

        // Compute joint.enc projection on GPU right at the end of the same command buffer.
        if (mm->can_gpu_enc_proj) {
            encode_gemm(enc, mm, ms->dummy_buf, weight_kind(m->enc_w_tensor.type), EPI_BIAS_F32,
                        ms->xn_buf, 0,
                        mm->weights, tensor_off(mm, &m->enc_w_tensor),
                        nil, 0, ms->enc_proj_buf, 0,
                        mm->weights, tensor_off(mm, &m->enc_b_tensor),
                        (uint32_t) T, (uint32_t) m->joint_hidden, (uint32_t) d,
                        (uint32_t) m->joint_hidden, 0);
        }

        [enc endEncoding];
        [cmd commit];
        [cmd waitUntilCompleted];
        if (cmd.status != MTLCommandBufferStatusCompleted) return 0;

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
