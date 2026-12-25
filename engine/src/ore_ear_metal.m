// ore_ear_metal.m - the second network's encoder on the Mac's graphics
// processor. The weights are read straight from the mapped file, and the
// matrix products are the recognizer's own shaders.
#include "ore_ear_internal.h"

#if ORE_EAR_METAL

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <stdlib.h>
#include <unistd.h>

#include "ore_ear_shaders.h"
#include "ore_metal_shaders.h"

// What the product shaders do with a result; the numbers are theirs.
enum { OUT_HALF = 0, OUT_ADD = 2, OUT_BIASED = 4, OUT_RELU_HALF = 5, OUT_FLOAT = 7, OUT_ACT_HALF = 8, OUT_COUNT };

enum { KIND_Q4K, KIND_Q80, KIND_F16, KIND_F32, KIND_COUNT };

enum {
    STEP_BEGIN, STEP_NORM, STEP_END, STEP_OUT_NORM, STEP_TURN, STEP_GATE, STEP_ATTEND, STEP_MEAN, STEP_CONVOLVE,
    STEP_COUNT
};

static const char * const k_steps[STEP_COUNT] = { "ear_begin", "ear_norm",   "ear_end",  "ear_out_norm", "ear_turn",
                                                  "ear_gate",  "ear_attend", "ear_mean", "ear_convolve" };

enum { ROOM_FRAMES, ROOM_X, ROOM_R, ROOM_SUM, ROOM_H, ROOM_S, ROOM_VG, ROOM_TURN, ROOM_MEAN, ROOM_PROJ, ROOM_COUNT };

// Laid out as GemmParams and EarParams in the shaders.
typedef struct { uint32_t M, N, K, out_stride, extra; } product_params;
typedef struct { uint32_t T, d, heads, taps; float a, b; uint32_t lang, head; } step_params;

@interface OreEarMetal : NSObject {
@public
    const ore_ear_model *       m;
    const uint8_t *             base;
    id<MTLDevice>               device;
    id<MTLCommandQueue>         queue;
    id<MTLLibrary>              library;
    id<MTLBuffer>               weights;
    id<MTLBuffer>               own;  // what is worked out when the file is opened
    size_t                      own_lang[EAR_MAX_LAYERS];
    id<MTLComputePipelineState> product[KIND_COUNT][OUT_COUNT][2];
    id<MTLComputePipelineState> step[STEP_COUNT];
    id<MTLBuffer>               room[ROOM_COUNT];
    size_t                      room_bytes[ROOM_COUNT];
    int                         turned;  // frames the table of turns covers
    id<MTLComputeCommandEncoder> enc;
}
@end

@implementation OreEarMetal
@end

// ---- opening --------------------------------------------------------------------

static int kind_of(uint32_t type) {
    switch (type) {
        case ORE_T_Q4_K: return KIND_Q4K;
        case ORE_T_Q8_0: return KIND_Q80;
        case ORE_T_F16:  return KIND_F16;
        default:         return KIND_F32;
    }
}

static int compile_product(OreEarMetal * z, const ore_tensor * w, uint32_t out, bool float_in) {
    static const char * const names[KIND_COUNT] = { "gemm_q4k", "gemm_q80", "gemm_f16", "gemm_f32" };
    const int kind = kind_of(w->type);
    if (z->product[kind][out][float_in]) return 1;
    MTLFunctionConstantValues * v = [[MTLFunctionConstantValues alloc] init];
    [v setConstantValue:&out type:MTLDataTypeUInt atIndex:0];
    [v setConstantValue:&float_in type:MTLDataTypeBool atIndex:1];
    NSError *       err = nil;
    id<MTLFunction> f   = [z->library newFunctionWithName:[NSString stringWithUTF8String:names[kind]]
                                         constantValues:v
                                                  error:&err];
    if (f) z->product[kind][out][float_in] = [z->device newComputePipelineStateWithFunction:f error:&err];
    return z->product[kind][out][float_in] != nil;
}

static int compile_all(OreEarMetal * z) {
    static const char head[] = "#define ORE_EAR 1\n";
    const size_t      n0 = strlen(head), n1 = strlen(k_ore_metal_source), n2 = strlen(k_ore_ear_source);
    char *            text = (char *) malloc(n0 + n1 + n2 + 1);
    if (!text) return 0;
    memcpy(text, head, n0);
    memcpy(text + n0, k_ore_metal_source, n1);
    memcpy(text + n0 + n1, k_ore_ear_source, n2 + 1);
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
    for (int i = 0; i < STEP_COUNT; ++i) {
        id<MTLFunction> f = [z->library newFunctionWithName:[NSString stringWithUTF8String:k_steps[i]]];
        if (f) z->step[i] = [z->device newComputePipelineStateWithFunction:f error:&err];
        // The steps over rows count on groups of 32 lanes.
        if (!z->step[i] || [z->step[i] threadExecutionWidth] != 32) return 0;
    }

    const ore_ear_model * m  = z->m;
    int                   ok = 1;
    for (int s = 0; s < m->n_stacks; ++s) {
        ok &= compile_product(z, &m->stacks[s].in, OUT_FLOAT, true) &&
              compile_product(z, &m->stacks[s].back, OUT_ADD, true);
    }
    for (int i = 0; i < m->n_layers && ok; ++i) {
        const ear_layer * l = &m->layers[i];
        ok = compile_product(z, &l->ff1_up.w, OUT_ACT_HALF, true) && compile_product(z, &l->ff1_down.w, OUT_ADD, false) &&
             compile_product(z, &l->query_key.w, OUT_HALF, false) &&
             compile_product(z, &l->value_gate.w, OUT_HALF, true) && compile_product(z, &l->att_out.w, OUT_ADD, false) &&
             compile_product(z, &l->conv_in.w, OUT_HALF, true) && compile_product(z, &l->conv_out.w, OUT_ADD, false) &&
             compile_product(z, &l->ff2_up.w, OUT_ACT_HALF, true) && compile_product(z, &l->ff2_down.w, OUT_ADD, false);
    }
    return ok && compile_product(z, &m->lang_a.w, OUT_RELU_HALF, true) &&
           compile_product(z, &m->lang_b.w, OUT_ADD, false) && compile_product(z, &m->enc.w, OUT_BIASED, true);
}

ore_ear_metal * ore_ear_metal_open(const ore_ear_model * m) {
    @autoreleasepool {
        OreEarMetal * z = [[OreEarMetal alloc] init];
        if (!z) return NULL;
        z->m      = m;
        z->base   = ore_gguf_base(m->g);
        z->device = MTLCreateSystemDefaultDevice();
        if (!z->device || ![z->device supportsFamily:MTLGPUFamilyApple7]) return NULL;
        z->queue = [z->device newCommandQueue];
        const size_t page = (size_t) getpagesize(), bytes = (ore_gguf_file_bytes(m->g) + page - 1) / page * page;
        if (!z->queue || bytes > (size_t) [z->device maxBufferLength]) return NULL;
        z->weights = [z->device newBufferWithBytesNoCopy:(void *) z->base
                                                  length:bytes
                                                 options:MTLResourceStorageModeShared
                                             deallocator:nil];
        const size_t up  = (size_t) m->lang_a.w.dims[1] * sizeof(float);
        size_t       own = (up + 255) / 256 * 256;
        for (int i = 0; i < m->n_layers; ++i) {
            z->own_lang[i] = own;
            if (m->layers[i].lang) own += (size_t) (2 * m->layers[i].width) * sizeof(float);
        }
        z->own = [z->device newBufferWithLength:own options:MTLResourceStorageModeShared];
        if (!z->weights || !z->own || !compile_all(z)) return NULL;
        uint8_t * p = (uint8_t *) [z->own contents];
        memcpy(p, m->lang_a_b, up);
        for (int i = 0; i < m->n_layers; ++i) {
            const ear_layer * l = &m->layers[i];
            if (l->lang) memcpy(p + z->own_lang[i], l->lang, (size_t) (2 * l->width) * sizeof(float));
        }
        return (ore_ear_metal *) CFBridgingRetain(z);
    }
}

void ore_ear_metal_close(ore_ear_metal * h) {
    if (!h) return;
    @autoreleasepool {
        (void) CFBridgingRelease((CFTypeRef) h);
    }
}

void ore_ear_metal_trim(ore_ear_metal * h) {
    if (!h) return;
    @autoreleasepool {
        OreEarMetal * z = (__bridge OreEarMetal *) h;
        for (int i = 0; i < ROOM_COUNT; ++i) {
            z->room[i]       = nil;
            z->room_bytes[i] = 0;
        }
        z->turned = 0;
    }
}

// ---- one reading ------------------------------------------------------------------

static int make_room(OreEarMetal * z, int i, size_t bytes, MTLResourceOptions mode) {
    if (bytes <= z->room_bytes[i]) return 1;
    z->room[i]       = nil;
    z->room[i]       = [z->device newBufferWithLength:bytes options:mode];
    z->room_bytes[i] = z->room[i] ? bytes : 0;
    if (i == ROOM_TURN) z->turned = 0;
    return z->room[i] != nil;
}

static size_t at(const OreEarMetal * z, const void * p) { return (size_t) ((const uint8_t *) p - z->base); }

// y = w x + b with what `out` does to it. b_own: the bias is the first thing in
// the model's own buffer instead of the file.
static void product(OreEarMetal * z, const ore_tensor * w, const float * b, int b_own, int x, bool float_in, int rows,
                    int y, uint32_t out) {
    const uint32_t K = (uint32_t) w->dims[0], N = (uint32_t) w->dims[1];
    product_params p = { (uint32_t) rows, N, K, N, (b || b_own) ? 1u : 0u };
    [z->enc setComputePipelineState:z->product[kind_of(w->type)][out][float_in]];
    [z->enc setBuffer:z->room[x] offset:0 atIndex:0];
    [z->enc setBuffer:z->room[x] offset:0 atIndex:6];
    [z->enc setBuffer:z->weights offset:at(z, w->data) atIndex:1];
    [z->enc setBuffer:z->room[y] offset:0 atIndex:2];
    [z->enc setBuffer:z->room[y] offset:0 atIndex:3];
    if (b) {
        [z->enc setBuffer:z->weights offset:at(z, b) atIndex:4];
    } else {
        [z->enc setBuffer:z->own offset:0 atIndex:4];
    }
    [z->enc setBytes:&p length:sizeof(p) atIndex:5];
    [z->enc dispatchThreadgroups:MTLSizeMake((N + 63) / 64, ((NSUInteger) rows + 31) / 32, 1)
           threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
}

static void product_lin(OreEarMetal * z, const ear_lin * l, int x, bool float_in, int rows, int y, uint32_t out) {
    product(z, &l->w, l->b, 0, x, float_in, rows, y, out);
}

// A step reads and writes up to three rooms and two arrays of the file.
static void step(OreEarMetal * z, int which, const step_params * p, int a, int b, int c, const float * w4,
                 const float * w5) {
    const int rooms[3] = { a, b, c };
    [z->enc setComputePipelineState:z->step[which]];
    [z->enc setBytes:p length:sizeof(*p) atIndex:3];
    for (int i = 0; i < 3; ++i) {
        if (rooms[i] >= 0) [z->enc setBuffer:z->room[rooms[i]] offset:0 atIndex:(NSUInteger) i];
    }
    if (w4) [z->enc setBuffer:z->weights offset:at(z, w4) atIndex:4];
    if (w5) [z->enc setBuffer:z->weights offset:at(z, w5) atIndex:5];
}

static void over_rows(OreEarMetal * z, int rows) {
    [z->enc dispatchThreadgroups:MTLSizeMake((NSUInteger) rows, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
}

static void over_grid(OreEarMetal * z, size_t across, int rows) {
    [z->enc dispatchThreads:MTLSizeMake(across, (NSUInteger) rows, 1)
        threadsPerThreadgroup:MTLSizeMake(rows > 1 ? 32 : 64, rows > 1 ? 4 : 1, 1)];
}

static void put_layer(OreEarMetal * z, const ear_layer * l, int number, int T, float scale) {
    const size_t quarter = (size_t) l->width / 4;
    const int    head    = z->m->head;
    step_params  p = { (uint32_t) T, (uint32_t) l->width, (uint32_t) l->heads, (uint32_t) l->taps, scale, 0.0f,
                       l->lang != NULL, (uint32_t) head };
    step_params  q = p;  // the attention's own width and scale
    q.d            = (uint32_t) l->att;
    q.b            = 1.0f / sqrtf((float) head);

    product_lin(z, &l->ff1_up, ROOM_X, true, T, ROOM_H, OUT_ACT_HALF);
    product_lin(z, &l->ff1_down, ROOM_H, false, T, ROOM_X, OUT_ADD);

    step(z, STEP_NORM, &p, ROOM_R, ROOM_H, -1, NULL, NULL);
    [z->enc setBuffer:z->weights offset:at(z, l->att_norm) atIndex:2];
    over_rows(z, T);
    product_lin(z, &l->query_key, ROOM_H, false, T, ROOM_S, OUT_HALF);
    product_lin(z, &l->value_gate, ROOM_X, true, T, ROOM_VG, OUT_HALF);
    step(z, STEP_TURN, &q, ROOM_S, ROOM_TURN, -1, NULL, NULL);
    over_grid(z, (size_t) l->att / 2, T);
    step(z, STEP_GATE, &q, ROOM_VG, -1, -1, NULL, NULL);
    over_grid(z, (size_t) l->att / 4, T);
    step(z, STEP_ATTEND, &q, ROOM_S, ROOM_VG, ROOM_H, NULL, NULL);
    [z->enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) T + 3) / 4, (NSUInteger) l->heads, 1)
           threadsPerThreadgroup:MTLSizeMake(32, 4, 1)];
    product_lin(z, &l->att_out, ROOM_H, false, T, ROOM_X, OUT_ADD);

    product_lin(z, &l->conv_in, ROOM_X, true, T, ROOM_S, OUT_HALF);
    step(z, STEP_MEAN, &p, ROOM_S, ROOM_MEAN, -1, NULL, NULL);
    [z->enc setBuffer:z->weights offset:at(z, l->mean_w) atIndex:2];
    over_grid(z, quarter, 1);
    step(z, STEP_CONVOLVE, &p, ROOM_S, ROOM_MEAN, ROOM_H, l->dw, l->dw_b);
    over_grid(z, quarter, T);
    product_lin(z, &l->conv_out, ROOM_H, false, T, ROOM_X, OUT_ADD);

    product_lin(z, &l->ff2_up, ROOM_X, true, T, ROOM_H, OUT_ACT_HALF);
    product_lin(z, &l->ff2_down, ROOM_H, false, T, ROOM_X, OUT_ADD);
    step(z, STEP_END, &p, ROOM_X, ROOM_R, ROOM_SUM, l->end_norm, NULL);
    [z->enc setBuffer:z->own offset:l->lang ? z->own_lang[number] : 0 atIndex:5];
    over_rows(z, T);
}

static int make_rooms(OreEarMetal * z, int T) {
    const ore_ear_model * m = z->m;
    int                   d = 0, att = 0, up = (int) m->lang_a.w.dims[1];
    for (int i = 0; i < m->n_layers; ++i) {
        const ear_layer * l = &m->layers[i];
        d   = ORE_MAX(d, l->width);
        att = ORE_MAX(att, l->att);
        up  = ORE_MAX(up, (int) ORE_MAX(l->ff1_up.w.dims[1], l->ff2_up.w.dims[1]));
    }
    const size_t P = (size_t) T + 1, F = sizeof(float), H = sizeof(uint16_t), D = (size_t) d, A = (size_t) att;
    return make_room(z, ROOM_FRAMES, P * (size_t) m->width * F, MTLResourceStorageModeShared) &&
           make_room(z, ROOM_TURN, P * (size_t) m->head * F, MTLResourceStorageModeShared) &&
           make_room(z, ROOM_PROJ, P * (size_t) m->hidden * F, MTLResourceStorageModeShared) &&
           make_room(z, ROOM_X, P * D * F, MTLResourceStorageModePrivate) &&
           make_room(z, ROOM_R, P * D * F, MTLResourceStorageModePrivate) &&
           make_room(z, ROOM_SUM, P * D * F, MTLResourceStorageModePrivate) &&
           make_room(z, ROOM_H, P * (size_t) ORE_MAX(up, ORE_MAX(d, att)) * H, MTLResourceStorageModePrivate) &&
           make_room(z, ROOM_S, P * 2 * ORE_MAX(D, A) * H, MTLResourceStorageModePrivate) &&
           make_room(z, ROOM_VG, P * 3 * A * H, MTLResourceStorageModePrivate) &&
           make_room(z, ROOM_MEAN, D * F, MTLResourceStorageModePrivate);
}

int ore_ear_metal_encode(ore_ear * e, const float * frames, int T0, const float ** proj) {
    @autoreleasepool {
        OreEarMetal *         z = (__bridge OreEarMetal *) e->metal;
        const ore_ear_model * m = z->m;
        const size_t          w = (size_t) m->width;
        if (!make_rooms(z, T0)) return -1;
        memcpy([z->room[ROOM_FRAMES] contents], frames, ((size_t) T0 + 1) * w * sizeof(float));
        if (z->turned < T0) {
            float * c = (float *) [z->room[ROOM_TURN] contents];
            for (int t = 0; t < T0; ++t) {
                for (int i = 0; i < m->head / 2; ++i, c += 2) {
                    const double a = t * exp(-log(10000.0) * i / (m->head / 2));
                    c[0]           = (float) cos(a);
                    c[1]           = (float) sin(a);
                }
            }
            z->turned = T0;
        }

        id<MTLCommandBuffer> sent[EAR_MAX_STACKS] = { nil };
        for (int s = 0; s < m->n_stacks; ++s) {
            const ear_stack * st = &m->stacks[s];
            const int         T  = (T0 + st->pair - 1) / st->pair;
            id<MTLCommandBuffer> cmd = [z->queue commandBuffer];
            sent[s]                  = cmd;
            z->enc                   = [cmd computeCommandEncoder];
            if (!z->enc) {
                for (int i = 0; i < s; ++i) [sent[i] waitUntilCompleted];
                return -1;
            }
            product(z, &st->in, NULL, 0, ROOM_FRAMES, true, T, ROOM_X, OUT_FLOAT);
            step_params p = { (uint32_t) T, (uint32_t) st->width, 0, 0, st->sum_scale[0], st->in_scale, 0, 0 };
            step(z, STEP_BEGIN, &p, ROOM_X, ROOM_R, ROOM_SUM, NULL, NULL);
            over_grid(z, (size_t) st->width / 4 * (size_t) T, 1);
            for (int i = 0; i < st->n_layers; ++i) {
                put_layer(z, &m->layers[st->first + i], st->first + i, T, st->sum_scale[i + 1]);
            }
            product(z, &st->back, NULL, 0, ROOM_SUM, true, T, ROOM_FRAMES, OUT_ADD);
            if (s == m->n_stacks - 1) {
                step_params q = { (uint32_t) T0, (uint32_t) w, 0, 0, m->out_scale, m->out_eps, 0, 0 };
                step(z, STEP_OUT_NORM, &q, ROOM_FRAMES, -1, -1, NULL, NULL);
                over_rows(z, T0);
                product(z, &m->lang_a.w, NULL, 1, ROOM_FRAMES, true, T0, ROOM_H, OUT_RELU_HALF);
                product_lin(z, &m->lang_b, ROOM_H, false, T0, ROOM_FRAMES, OUT_ADD);
                product_lin(z, &m->enc, ROOM_FRAMES, true, T0, ROOM_PROJ, OUT_BIASED);
            }
            [z->enc endEncoding];
            z->enc = nil;
            [cmd commit];
            // Someone who may stop the reading is asked after every stack.
            if (e->abort_fn && s < m->n_stacks - 1) {
                [cmd waitUntilCompleted];
                if (cmd.status != MTLCommandBufferStatusCompleted) return -1;
                if (ore_ear_stopped(e)) return 0;
            }
        }
        // Also after one that failed: the others still read the file and write
        // into the rooms, and the caller goes on with both.
        int whole = 1;
        for (int s = 0; s < m->n_stacks; ++s) {
            [sent[s] waitUntilCompleted];
            whole &= sent[s].status == MTLCommandBufferStatusCompleted;
        }
        if (!whole) return -1;
        if (ore_ear_stopped(e)) return 0;
        *proj = (const float *) [z->room[ROOM_PROJ] contents];
        return 1;
    }
}

#endif  // ORE_EAR_METAL
