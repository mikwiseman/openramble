// ore_lips_metal.m - Apple Silicon Metal backend for FLARE's ConvNeXt visual
// front end (68.8% of encoder FLOPs), reusing ore_metal_shaders.h's GEMM
// kernels on zero-copy memory-mapped GGUF weights. Falls back cleanly to CPU
// on any error or when disabled.
#include "ore_lips_internal.h"

#if ORE_LIPS_METAL

#if !__has_feature(objc_arc)
#error "ore_lips_metal.m must be compiled with ARC (-fobjc-arc)"
#endif

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "ore_lips_shaders.h"
#include "ore_metal_shaders.h"

enum {
    LIPS_MTL_BATCH = 16, // frames per GPU command buffer (~11 MB scratch at FLARE Large)
};

enum {
    LIPS_WK_Q4K = 0,
    LIPS_WK_Q80 = 1,
    LIPS_WK_F16 = 2,
    LIPS_WK_F32 = 3,
    LIPS_WK_COUNT = 4,
};

enum {
    LIPS_EPI_BIAS_F32  = 4,
    LIPS_EPI_GELU_HALF = 11,
};

enum {
    LIPS_STEP_STEM = 0,
    LIPS_STEP_DW2D = 1,
    LIPS_STEP_GAMMA = 2,
    LIPS_STEP_DOWN = 3,
    LIPS_STEP_POOL = 4,
    LIPS_STEP_COUNT = 5,
};

static const char * const k_lips_step_names[LIPS_STEP_COUNT] = {
    "lips_stem_ln",
    "lips_dwconv2d_ln",
    "lips_gamma_add",
    "lips_downsample_ln_gather",
    "lips_pool_ln",
};

typedef struct {
    uint32_t M, N, K, out_stride, extra;
} lips_gemm_params;

typedef struct {
    uint32_t n, s, os, c, k, pad;
    int32_t  pic_start, pic_count, out_start, total_T;
} lips_step_params;

@interface OreLipsMetal : NSObject {
@public
    const ore_lips_model *      m;
    const uint8_t *             base;
    id<MTLDevice>               device;
    id<MTLCommandQueue>         queue;
    id<MTLLibrary>              library;
    id<MTLBuffer>               weights;
    id<MTLComputePipelineState> gemm_bias_f32[LIPS_WK_COUNT];
    id<MTLComputePipelineState> gemm_gelu_h[LIPS_WK_COUNT];
    id<MTLComputePipelineState> step[LIPS_STEP_COUNT];
    id<MTLBuffer>               pic_buf;   size_t pic_cap;
    id<MTLBuffer>               out_buf;   size_t out_cap;
    id<MTLBuffer>               x_buf;     size_t x_cap;
    id<MTLBuffer>               y_f32_buf; size_t y_f32_cap;
    id<MTLBuffer>               y_h_buf;   size_t y_h_cap;
    id<MTLBuffer>               z_h_buf;   size_t z_h_cap;
    id<MTLBuffer>               dummy_buf;
}
@end

@implementation OreLipsMetal
@end

static int lips_wkind(uint32_t type) {
    switch (type) {
        case ORE_T_Q4_K: return LIPS_WK_Q4K;
        case ORE_T_Q8_0: return LIPS_WK_Q80;
        case ORE_T_F16:  return LIPS_WK_F16;
        case ORE_T_F32:  return LIPS_WK_F32;
        default:         return -1;
    }
}

static size_t lips_at(const OreLipsMetal * z, const void * p) {
    return (size_t) ((const uint8_t *) p - z->base);
}

static int compile_gemm(OreLipsMetal * z, uint32_t type, uint32_t epi) {
    static const char * const names[LIPS_WK_COUNT] = { "gemm_q4k", "gemm_q80", "gemm_f16", "gemm_f32" };
    const int wk = lips_wkind(type);
    if (wk < 0) return 0;
    id<MTLComputePipelineState> __strong * slot = (epi == LIPS_EPI_GELU_HALF) ? &z->gemm_gelu_h[wk] : &z->gemm_bias_f32[wk];
    if (*slot) return 1;
    MTLFunctionConstantValues * fcv = [[MTLFunctionConstantValues alloc] init];
    [fcv setConstantValue:&epi type:MTLDataTypeUInt atIndex:0];
    const bool float_in = false;
    [fcv setConstantValue:&float_in type:MTLDataTypeBool atIndex:1];
    NSError *       err = nil;
    id<MTLFunction> fn  = [z->library newFunctionWithName:[NSString stringWithUTF8String:names[wk]]
                                           constantValues:fcv
                                                    error:&err];
    if (!fn) return 0;
    *slot = [z->device newComputePipelineStateWithFunction:fn error:&err];
    return *slot != nil;
}

static int compile_eye_pipelines(OreLipsMetal * z, const lips_eye * e) {
    if (!compile_gemm(z, e->proj.w.type, LIPS_EPI_BIAS_F32)) return 0;
    for (int st = 0; st < LIPS_STAGES; ++st) {
        if (st > 0 && !compile_gemm(z, e->dn[st].conv.w.type, LIPS_EPI_BIAS_F32)) return 0;
        for (int b = 0; b < LIPS_STAGE_BLOCKS; ++b) {
            if (!compile_gemm(z, e->bl[st][b].up.w.type, LIPS_EPI_GELU_HALF)) return 0;
            if (!compile_gemm(z, e->bl[st][b].down.w.type, LIPS_EPI_BIAS_F32)) return 0;
        }
    }
    return 1;
}

static int compile_all(OreLipsMetal * z) {
    static const char head[] = "#define ORE_LIPS 1\n";
    const size_t      n0 = strlen(head), n1 = strlen(k_ore_metal_source), n2 = strlen(k_ore_lips_source);
    char *            text = (char *) malloc(n0 + n1 + n2 + 1);
    if (!text) return 0;
    memcpy(text, head, n0);
    memcpy(text + n0, k_ore_metal_source, n1);
    memcpy(text + n0 + n1, k_ore_lips_source, n2 + 1);

    MTLCompileOptions * opts = [[MTLCompileOptions alloc] init];
    if (@available(macOS 15.0, *)) {
        opts.mathMode = MTLMathModeFast;
    } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        opts.fastMathEnabled = YES;
#pragma clang diagnostic pop
    }
    NSError * err = nil;
    z->library    = [z->device newLibraryWithSource:[NSString stringWithUTF8String:text] options:opts error:&err];
    free(text);
    if (!z->library) return 0;

    for (int i = 0; i < LIPS_STEP_COUNT; ++i) {
        id<MTLFunction> fn = [z->library newFunctionWithName:[NSString stringWithUTF8String:k_lips_step_names[i]]];
        if (!fn) return 0;
        z->step[i] = [z->device newComputePipelineStateWithFunction:fn error:&err];
        if (!z->step[i] || [z->step[i] threadExecutionWidth] != 32) return 0;
    }
    return compile_eye_pipelines(z, &z->m->face) && compile_eye_pipelines(z, &z->m->lip);
}

ore_lips_metal * ore_lips_metal_open(const ore_lips_model * m) {
    if (!m) return NULL;
    for (int st = 0; st < LIPS_STAGES; ++st) {
        if (m->eye_c[st] > 1024 || m->eye_c[st] % 32 != 0) return NULL;
    }
    if (m->d_model > 1024 || m->d_model % 32 != 0) return NULL;
    const uint8_t * base  = ore_gguf_base(m->g);
    const size_t    fsize = ore_gguf_file_bytes(m->g);
    if (!base || fsize == 0) return NULL;

    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev || ![dev supportsFamily:MTLGPUFamilyApple7]) return NULL;
        const size_t page    = (size_t) getpagesize();
        const size_t map_len = ((fsize + page - 1) / page) * page;
        if (map_len > (size_t) [dev maxBufferLength]) return NULL;

        OreLipsMetal * z = [[OreLipsMetal alloc] init];
        if (!z) return NULL;
        z->m      = m;
        z->base   = base;
        z->device = dev;
        z->queue  = [dev newCommandQueue];
        if (!z->queue) return NULL;

        if (!ore_gguf_is_borrowed(m->g) && ((uintptr_t) base & (page - 1)) == 0) {
            z->weights = [dev newBufferWithBytesNoCopy:(void *) base
                                                length:map_len
                                               options:MTLResourceStorageModeShared
                                           deallocator:nil];
        }
        if (!z->weights) {
            // Borrowed in-memory buffer or non-page-aligned mapping: copy exact fsize bytes.
            z->weights = [dev newBufferWithBytes:base length:fsize options:MTLResourceStorageModeShared];
        }
        z->dummy_buf = [dev newBufferWithLength:64 options:MTLResourceStorageModePrivate];
        if (!z->weights || !z->dummy_buf || !compile_all(z)) return NULL;
        return (ore_lips_metal *) CFBridgingRetain(z);
    }
}

void ore_lips_metal_trim(ore_lips_metal * h) {
    if (!h) return;
    @autoreleasepool {
        OreLipsMetal * z = (__bridge OreLipsMetal *) h;
        z->pic_buf   = nil; z->pic_cap   = 0;
        z->out_buf   = nil; z->out_cap   = 0;
        z->x_buf     = nil; z->x_cap     = 0;
        z->y_f32_buf = nil; z->y_f32_cap = 0;
        z->y_h_buf   = nil; z->y_h_cap   = 0;
        z->z_h_buf   = nil; z->z_h_cap   = 0;
    }
}

void ore_lips_metal_close(ore_lips_metal * h) {
    if (!h) return;
    @autoreleasepool {
        (void) CFBridgingRelease((CFTypeRef) h);
    }
}

static int ensure_mtl_buf(id<MTLDevice> dev, id<MTLBuffer> __strong * buf, size_t * cap, size_t need,
                          MTLResourceOptions opts) {
    if (need == 0) need = 64;
    if (need <= *cap && *buf != nil) return 1;
    const size_t alloc_sz = (need + 4095u) & ~(size_t) 4095u;
    id<MTLBuffer> nb      = [dev newBufferWithLength:alloc_sz options:opts];
    if (!nb) return 0;
    *buf = nb;
    *cap = alloc_sz;
    return 1;
}

static void encode_gemm(id<MTLComputeCommandEncoder> enc, OreLipsMetal * z, const lips_lin * l, uint32_t epi,
                        id<MTLBuffer> A_h, id<MTLBuffer> Y_h, id<MTLBuffer> Y_f, uint32_t rows) {
    const int wk = lips_wkind(l->w.type);
    id<MTLComputePipelineState> pso = (epi == LIPS_EPI_GELU_HALF) ? z->gemm_gelu_h[wk] : z->gemm_bias_f32[wk];
    lips_gemm_params gp = { rows, (uint32_t) l->out, (uint32_t) l->in, (uint32_t) l->out, l->b ? 1u : 0u };
    [enc setComputePipelineState:pso];
    [enc setBuffer:A_h offset:0 atIndex:0];
    [enc setBuffer:z->weights offset:lips_at(z, l->w.data) atIndex:1];
    [enc setBuffer:(Y_h ? Y_h : z->dummy_buf) offset:0 atIndex:2];
    [enc setBuffer:(Y_f ? Y_f : z->dummy_buf) offset:0 atIndex:3];
    if (l->b) {
        [enc setBuffer:z->weights offset:lips_at(z, l->b) atIndex:4];
    } else {
        [enc setBuffer:z->dummy_buf offset:0 atIndex:4];
    }
    [enc setBytes:&gp length:sizeof(gp) atIndex:5];
    [enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) l->out + 63u) / 64u, ((NSUInteger) rows + 31u) / 32u, 1)
        threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
}

int ore_lips_metal_see(ore_lips * s, const lips_eye * e, const uint8_t * pic, int pic_start, int pic_count,
                       int out_start, int out_n, int total_T, float * out) {
    if (!s || !s->metal || out_n <= 0) return -1;
    static const uint32_t S[LIPS_STAGES] = { 22u, 11u, 6u, 3u };

    @autoreleasepool {
        OreLipsMetal *         z = (__bridge OreLipsMetal *) s->metal;
        const ore_lips_model * m = z->m;

        // Compute peak scratch bytes across all 4 ConvNeXt stages for LIPS_MTL_BATCH frames.
        const size_t batch = (size_t) ORE_MIN(out_n, LIPS_MTL_BATCH);
        size_t max_xf = 0, max_zh = 0;
        for (int st = 0; st < LIPS_STAGES; ++st) {
            const size_t r  = batch * (size_t) S[st] * (size_t) S[st];
            const size_t xf = r * (size_t) m->eye_c[st] * sizeof(float);
            const size_t zh = r * (size_t) (4 * m->eye_c[st]) * sizeof(uint16_t);
            if (xf > max_xf) max_xf = xf;
            if (zh > max_zh) max_zh = zh;
            if (st > 0) {
                const size_t dh = r * (size_t) (4 * m->eye_c[st - 1]) * sizeof(uint16_t);
                if (dh > max_zh) max_zh = dh;
            }
        }
        const size_t max_yh   = max_xf / 2; // same count as x_f32 in FP16
        const size_t pic_need = (batch + 4u) * LIPS_FRAME_PIXELS;
        const size_t out_need = batch * (size_t) m->d_model * sizeof(float);

        if (!ensure_mtl_buf(z->device, &z->pic_buf,   &z->pic_cap,   pic_need, MTLResourceStorageModeShared) ||
            !ensure_mtl_buf(z->device, &z->out_buf,   &z->out_cap,   out_need, MTLResourceStorageModeShared) ||
            !ensure_mtl_buf(z->device, &z->x_buf,     &z->x_cap,     max_xf,   MTLResourceStorageModePrivate) ||
            !ensure_mtl_buf(z->device, &z->y_f32_buf, &z->y_f32_cap, max_xf,   MTLResourceStorageModePrivate) ||
            !ensure_mtl_buf(z->device, &z->y_h_buf,   &z->y_h_cap,   max_yh,   MTLResourceStorageModePrivate) ||
            !ensure_mtl_buf(z->device, &z->z_h_buf,   &z->z_h_cap,   max_zh,   MTLResourceStorageModePrivate)) {
            return -1;
        }

        for (int off = 0; off < out_n; off += LIPS_MTL_BATCH) {
            if (ore_lips_stopped(s)) return 0;
            const int n       = ORE_MIN(LIPS_MTL_BATCH, out_n - off);
            const int cur_out = out_start + off;
            const int copy_lo = ORE_MAX(pic_start, cur_out - 2);
            const int copy_hi = ORE_MIN(pic_start + pic_count, cur_out + n + 2);
            const int copy_n  = ORE_MAX(0, copy_hi - copy_lo);
            if (copy_n > 0) {
                memcpy([z->pic_buf contents], pic + (size_t) (copy_lo - pic_start) * LIPS_FRAME_PIXELS,
                       (size_t) copy_n * LIPS_FRAME_PIXELS);
            }

            id<MTLCommandBuffer>         cmd = [z->queue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
            if (!cmd || !enc) return -1;

            // 1. Fused 88x88 crop + normalize + 5x4x4 stem conv + LayerNorm -> x_buf (FP32)
            {
                lips_step_params sp = { (uint32_t) n, 22u, 0u, (uint32_t) m->eye_c[0], 0u, 0u,
                                        copy_lo, copy_n, cur_out, total_T };
                [enc setComputePipelineState:z->step[LIPS_STEP_STEM]];
                [enc setBuffer:z->pic_buf offset:0 atIndex:0];
                [enc setBuffer:z->weights offset:lips_at(z, e->stem) atIndex:1];
                [enc setBuffer:z->weights offset:lips_at(z, e->sg) atIndex:2];
                [enc setBuffer:z->weights offset:lips_at(z, e->sb) atIndex:3];
                [enc setBuffer:z->x_buf offset:0 atIndex:4];
                [enc setBytes:&sp length:sizeof(sp) atIndex:5];
                [enc dispatchThreadgroups:MTLSizeMake(22, 22, (NSUInteger) n)
                    threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
            }

            // 2. Four ConvNeXt stages
            for (int st = 0; st < LIPS_STAGES; ++st) {
                const uint32_t w    = S[st];
                const uint32_t c    = (uint32_t) m->eye_c[st];
                const uint32_t rows = (uint32_t) n * w * w;
                if (st > 0) {
                    const uint32_t ow  = S[st - 1];
                    const uint32_t oc  = (uint32_t) m->eye_c[st - 1];
                    const uint32_t pad = (st == 2) ? 1u : 0u;
                    lips_step_params dp = { (uint32_t) n, w, ow, oc, 0u, pad, 0, 0, 0, 0 };
                    [enc setComputePipelineState:z->step[LIPS_STEP_DOWN]];
                    [enc setBuffer:z->x_buf offset:0 atIndex:0];
                    [enc setBuffer:z->weights offset:lips_at(z, e->dn[st].g) atIndex:1];
                    [enc setBuffer:z->weights offset:lips_at(z, e->dn[st].b) atIndex:2];
                    [enc setBuffer:z->z_h_buf offset:0 atIndex:3];
                    [enc setBytes:&dp length:sizeof(dp) atIndex:4];
                    [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) (4u * w * w), (NSUInteger) n, 1)
                        threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];

                    encode_gemm(enc, z, &e->dn[st].conv, LIPS_EPI_BIAS_F32, z->z_h_buf, nil, z->x_buf, rows);
                }
                for (int b = 0; b < LIPS_STAGE_BLOCKS; ++b) {
                    const lips_eye_block * bl = &e->bl[st][b];
                    lips_step_params       bp = { (uint32_t) n, w, 0u, c, (uint32_t) m->eye_k[st], 0u, 0, 0, 0, 0 };
                    [enc setComputePipelineState:z->step[LIPS_STEP_DW2D]];
                    [enc setBuffer:z->x_buf offset:0 atIndex:0];
                    [enc setBuffer:z->weights offset:lips_at(z, bl->dw) atIndex:1];
                    [enc setBuffer:z->weights offset:lips_at(z, bl->dwb) atIndex:2];
                    [enc setBuffer:z->weights offset:lips_at(z, bl->g) atIndex:3];
                    [enc setBuffer:z->weights offset:lips_at(z, bl->nb) atIndex:4];
                    [enc setBuffer:z->y_h_buf offset:0 atIndex:5];
                    [enc setBytes:&bp length:sizeof(bp) atIndex:6];
                    [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) w, (NSUInteger) w, (NSUInteger) n)
                        threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];

                    encode_gemm(enc, z, &bl->up, LIPS_EPI_GELU_HALF, z->y_h_buf, z->z_h_buf, nil, rows);
                    encode_gemm(enc, z, &bl->down, LIPS_EPI_BIAS_F32, z->z_h_buf, nil, z->y_f32_buf, rows);

                    lips_step_params gp = { rows, 0u, 0u, c, 0u, 0u, 0, 0, 0, 0 };
                    const NSUInteger c4 = (NSUInteger) (c >> 2u);
                    [enc setComputePipelineState:z->step[LIPS_STEP_GAMMA]];
                    [enc setBuffer:z->x_buf offset:0 atIndex:0];
                    [enc setBuffer:z->y_f32_buf offset:0 atIndex:1];
                    [enc setBuffer:z->weights offset:lips_at(z, bl->gamma) atIndex:2];
                    [enc setBytes:&gp length:sizeof(gp) atIndex:3];
                    [enc dispatchThreads:MTLSizeMake(c4, (NSUInteger) rows, 1)
                        threadsPerThreadgroup:MTLSizeMake(ORE_MIN(c4, (NSUInteger) 64), 1, 1)];
                }
            }

            // 3. Spatial 3x3 mean pool + LayerNorm (1e-5) -> z_h_buf (FP16), then proj -> out_buf (FP32)
            {
                lips_step_params pp = { (uint32_t) n, 3u, 0u, (uint32_t) m->d_model, 0u, 0u, 0, 0, 0, 0 };
                [enc setComputePipelineState:z->step[LIPS_STEP_POOL]];
                [enc setBuffer:z->x_buf offset:0 atIndex:0];
                [enc setBuffer:z->weights offset:lips_at(z, e->ng) atIndex:1];
                [enc setBuffer:z->weights offset:lips_at(z, e->nb) atIndex:2];
                [enc setBuffer:z->z_h_buf offset:0 atIndex:3];
                [enc setBytes:&pp length:sizeof(pp) atIndex:4];
                [enc dispatchThreadgroups:MTLSizeMake((NSUInteger) n, 1, 1)
                    threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];

                encode_gemm(enc, z, &e->proj, LIPS_EPI_BIAS_F32, z->z_h_buf, nil, z->out_buf, (uint32_t) n);
            }

            [enc endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted];
            if (cmd.status != MTLCommandBufferStatusCompleted) return -1;
            memcpy(out + (size_t) off * (size_t) m->d_model, [z->out_buf contents],
                   (size_t) n * (size_t) m->d_model * sizeof(float));
        }
        return 1;
    }
}

#else
typedef int ore_lips_metal_unused_t;
#endif  // ORE_LIPS_METAL
