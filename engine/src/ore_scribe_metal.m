// ore_scribe_metal.m - the encoder of the network that writes on the Mac's
// graphics processor. The weights are read straight from the mapped file, and
// the matrix products are the recognizer's own shaders.
#include "ore_scribe_internal.h"

#if ORE_SCRIBE_METAL

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <stdlib.h>
#include <unistd.h>

#include "ore_metal_shaders.h"
#include "ore_scribe_shaders.h"

// What the product shaders do with a result; the numbers are theirs. The first
// four add a bias where there is one.
enum { OUT_HALF = 0, OUT_SILU_HALF = 1, OUT_ADD = 2, OUT_ADD_HALF_OF = 3, OUT_FLOAT_BIASED = 4, OUT_FLOAT = 7, OUT_COUNT };

enum { KIND_Q3K, KIND_Q4K, KIND_Q80, KIND_F16, KIND_F32, KIND_COUNT };

enum { STEP_NORM, STEP_GATE, STEP_TURN, STEP_ATTEND, STEP_OPEN, STEP_CONVOLVE, STEP_COUNT };

static const char * const k_steps[STEP_COUNT] = { "scribe_norm",   "scribe_gate", "scribe_turn",
                                                  "scribe_attend", "scribe_open", "scribe_convolve" };

// FLAT, TURN and SOUND are shared with the processor. The others hold: X the
// running value, N a part's input, G, U and V what lies in it.
enum { ROOM_FLAT, ROOM_TURN, ROOM_SOUND, ROOM_X, ROOM_N, ROOM_G, ROOM_U, ROOM_V, ROOM_COUNT };

// Laid out as GemmParams and ScribeParams in the shaders.
typedef struct { uint32_t M, N, K, out_stride, extra; } product_params;
typedef struct { uint32_t T, d, heads, head, taps; float eps; } step_params;

@interface OreScribeMetal : NSObject {
@public
    const ore_scribe_model *     m;
    const uint8_t *              base;
    id<MTLDevice>                device;
    id<MTLCommandQueue>          queue;
    id<MTLLibrary>               library;
    id<MTLBuffer>                weights;
    id<MTLBuffer>                own;  // the convolutions, turned when the file is opened
    id<MTLComputePipelineState>  product[KIND_COUNT][OUT_COUNT][2];
    id<MTLComputePipelineState>  step[STEP_COUNT];
    id<MTLBuffer>                room[ROOM_COUNT];
    size_t                       room_bytes[ROOM_COUNT];
    int                          turned;  // frames the table of turns covers
    id<MTLComputeCommandEncoder> enc;
}
@end

@implementation OreScribeMetal
@end

// ---- opening --------------------------------------------------------------------

static int kind_of(uint32_t type) {
    switch (type) {
        case ORE_T_Q3_K: return KIND_Q3K;
        case ORE_T_Q4_K: return KIND_Q4K;
        case ORE_T_Q8_0: return KIND_Q80;
        case ORE_T_F16:  return KIND_F16;
        default:         return KIND_F32;
    }
}

static int compile_product(OreScribeMetal * z, const scribe_lin * l, uint32_t out, bool float_in) {
    static const char * const names[KIND_COUNT] = { "gemm_q3k", "gemm_q4k", "gemm_q80", "gemm_f16", "gemm_f32" };
    const int kind = kind_of(l->w.type);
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

static int compile_steps(OreScribeMetal * z) {
    const uint32_t              lane = (uint32_t) z->m->head / 32;
    MTLFunctionConstantValues * v    = [[MTLFunctionConstantValues alloc] init];
    [v setConstantValue:&lane type:MTLDataTypeUInt atIndex:2];
    for (int i = 0; i < STEP_COUNT; ++i) {
        NSString *      name = [NSString stringWithUTF8String:k_steps[i]];
        NSError *       err  = nil;
        id<MTLFunction> f    = i == STEP_ATTEND ? [z->library newFunctionWithName:name constantValues:v error:&err]
                                                : [z->library newFunctionWithName:name];
        if (f) z->step[i] = [z->device newComputePipelineStateWithFunction:f error:&err];
        // The steps over rows and heads count on groups of 32 lanes.
        if (!z->step[i] || [z->step[i] threadExecutionWidth] != 32) return 0;
    }
    return 1;
}

static int compile_forward(OreScribeMetal * z, const scribe_ff * f) {
    return compile_product(z, &f->gate, OUT_SILU_HALF, false) && compile_product(z, &f->up, OUT_HALF, false) &&
           compile_product(z, &f->down, OUT_ADD_HALF_OF, false);
}

static uint32_t front_out(const ore_scribe_model * m) { return m->front_out.b ? OUT_FLOAT_BIASED : OUT_FLOAT; }

static int compile_all(OreScribeMetal * z) {
    static const char head[] = "#define ORE_EAR 1\n";
    const size_t      n0 = strlen(head), n1 = strlen(k_ore_metal_source), n2 = strlen(k_ore_scribe_source);
    char *            text = (char *) malloc(n0 + n1 + n2 + 1);
    if (!text) return 0;
    memcpy(text, head, n0);
    memcpy(text + n0, k_ore_metal_source, n1);
    memcpy(text + n0 + n1, k_ore_scribe_source, n2 + 1);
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
    if (!z->library || !compile_steps(z)) return 0;

    const ore_scribe_model * m  = z->m;
    int                      ok = compile_product(z, &m->front_out, front_out(m), true);
    for (int i = 0; i < m->n_layers && ok; ++i) {
        const scribe_layer * l = &m->layers[i];
        ok = compile_forward(z, &l->ff1) && compile_forward(z, &l->ff2) && compile_product(z, &l->q, OUT_HALF, false) &&
             compile_product(z, &l->k, OUT_HALF, false) && compile_product(z, &l->v, OUT_HALF, false) &&
             compile_product(z, &l->att_out, OUT_ADD, false) && compile_product(z, &l->conv_in, OUT_HALF, false) &&
             compile_product(z, &l->conv_out, OUT_ADD, false);
    }
    return ok && compile_product(z, &m->to_words, OUT_FLOAT, false);
}

// Floats of one layer's convolution: its taps, a scale and a shift.
static size_t own_floats(const ore_scribe_model * m) { return (size_t) (m->n_taps + 2) * (size_t) m->width; }

ore_scribe_metal * ore_scribe_metal_open(const ore_scribe_model * m) {
    @autoreleasepool {
        // Heads are shared out among 32 lanes, and rows are read four numbers at a time.
        if (m->head % 32 != 0 || m->width % 32 != 0) return NULL;
        OreScribeMetal * z = [[OreScribeMetal alloc] init];
        if (!z) return NULL;
        z->m      = m;
        z->base   = ore_gguf_base(m->g);
        z->device = MTLCreateSystemDefaultDevice();
        if (!z->device || ![z->device supportsFamily:MTLGPUFamilyApple7]) return NULL;
        z->queue = [z->device newCommandQueue];
        const size_t page = (size_t) getpagesize(), bytes = (ore_gguf_file_bytes(m->g) + page - 1) / page * page;
        if (!z->queue || bytes > (size_t) [z->device maxBufferLength]) return NULL;
        // A command that never came back keeps this buffer, and the bytes under it
        // belong to the model. So the file stays mapped until Metal lets go of it,
        // also when reader and model are closed before.
        __block ore_scribe_model * owner = NULL;
        z->weights = [z->device newBufferWithBytesNoCopy:(void *) z->base
                                                  length:bytes
                                                 options:MTLResourceStorageModeShared
                                             deallocator:^(void * ptr, NSUInteger length) {
                                                 (void) ptr;
                                                 (void) length;
                                                 ore_scribe_model_close(owner);
                                             }];
        if (!z->weights) return NULL;
        owner = (ore_scribe_model *) m;
        __atomic_add_fetch(&owner->refs, 1, __ATOMIC_RELAXED);
        const size_t own = own_floats(m), d = (size_t) m->width, taps = (size_t) m->n_taps;
        z->own = [z->device newBufferWithLength:own * (size_t) m->n_layers * sizeof(float)
                                        options:MTLResourceStorageModeShared];
        if (!z->own || !compile_all(z)) return NULL;
        for (int i = 0; i < m->n_layers; ++i) {
            float * p = (float *) [z->own contents] + (size_t) i * own;
            memcpy(p, m->layers[i].taps, taps * d * sizeof(float));
            memcpy(p + taps * d, m->layers[i].conv_scale, d * sizeof(float));
            memcpy(p + (taps + 1) * d, m->layers[i].conv_shift, d * sizeof(float));
        }
        return (ore_scribe_metal *) CFBridgingRetain(z);
    }
}

void ore_scribe_metal_close(ore_scribe_metal * h) {
    if (!h) return;
    @autoreleasepool {
        (void) CFBridgingRelease((CFTypeRef) h);
    }
}

void ore_scribe_metal_trim(ore_scribe_metal * h) {
    if (!h) return;
    @autoreleasepool {
        OreScribeMetal * z = (__bridge OreScribeMetal *) h;
        for (int i = 0; i < ROOM_COUNT; ++i) {
            z->room[i]       = nil;
            z->room_bytes[i] = 0;
        }
        z->turned = 0;
    }
}

// ---- one reading ------------------------------------------------------------------

static int make_room(OreScribeMetal * z, int i, size_t bytes, MTLResourceOptions mode) {
    if (bytes <= z->room_bytes[i]) return 1;
    z->room[i]       = nil;
    z->room[i]       = [z->device newBufferWithLength:bytes options:mode];
    z->room_bytes[i] = z->room[i] ? bytes : 0;
    if (i == ROOM_TURN) z->turned = 0;
    return z->room[i] != nil;
}

static int make_rooms(OreScribeMetal * z, int T) {
    const ore_scribe_model * m = z->m;
    const size_t P = (size_t) T, F = sizeof(float), H = sizeof(uint16_t), d = (size_t) m->width, a = (size_t) (m->head * m->heads);
    size_t       wide = ORE_MAX(d, a);
    for (int i = 0; i < m->n_layers; ++i) wide = ORE_MAX(wide, (size_t) ORE_MAX(m->layers[i].ff1.wide, m->layers[i].ff2.wide));
    return make_room(z, ROOM_FLAT, P * (size_t) m->front_out.w.dims[0] * F, MTLResourceStorageModeShared) &&
           make_room(z, ROOM_TURN, P * (size_t) m->head * F, MTLResourceStorageModeShared) &&
           make_room(z, ROOM_SOUND, P * (size_t) m->w_width * F, MTLResourceStorageModeShared) &&
           make_room(z, ROOM_X, P * d * F, MTLResourceStorageModePrivate) &&
           make_room(z, ROOM_N, P * ORE_MAX(d, a) * H, MTLResourceStorageModePrivate) &&
           make_room(z, ROOM_G, P * ORE_MAX(wide, 2 * d) * H, MTLResourceStorageModePrivate) &&
           make_room(z, ROOM_U, P * wide * H, MTLResourceStorageModePrivate) &&
           make_room(z, ROOM_V, P * a * H, MTLResourceStorageModePrivate);
}

static size_t at(const OreScribeMetal * z, const void * p) { return (size_t) ((const uint8_t *) p - z->base); }

// y = w x + b with what `out` does to it.
static void product(OreScribeMetal * z, const scribe_lin * l, int x, bool float_in, int rows, int y, uint32_t out) {
    const uint32_t K = (uint32_t) l->w.dims[0], N = (uint32_t) l->w.dims[1];
    product_params p = { (uint32_t) rows, N, K, N, l->b ? 1u : 0u };
    [z->enc setComputePipelineState:z->product[kind_of(l->w.type)][out][float_in]];
    [z->enc setBuffer:z->room[x] offset:0 atIndex:0];
    [z->enc setBuffer:z->room[x] offset:0 atIndex:6];
    [z->enc setBuffer:z->weights offset:at(z, l->w.data) atIndex:1];
    [z->enc setBuffer:z->room[y] offset:0 atIndex:2];
    [z->enc setBuffer:z->room[y] offset:0 atIndex:3];
    [z->enc setBuffer:z->weights offset:l->b ? at(z, l->b) : 0 atIndex:4];
    [z->enc setBytes:&p length:sizeof(p) atIndex:5];
    [z->enc dispatchThreadgroups:MTLSizeMake((N + 63) / 64, ((NSUInteger) rows + 31) / 32, 1)
           threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
}

// A step reads and writes up to three rooms and one array of the file.
static void step(OreScribeMetal * z, int which, const step_params * p, int a, int b, int c, const float * w) {
    const int rooms[3] = { a, b, c };
    [z->enc setComputePipelineState:z->step[which]];
    [z->enc setBytes:p length:sizeof(*p) atIndex:3];
    for (int i = 0; i < 3; ++i) {
        if (rooms[i] >= 0) [z->enc setBuffer:z->room[rooms[i]] offset:0 atIndex:(NSUInteger) i];
    }
    if (w) [z->enc setBuffer:z->weights offset:at(z, w) atIndex:4];
}

static void over_rows(OreScribeMetal * z, int across, int rows) {
    [z->enc dispatchThreadgroups:MTLSizeMake((NSUInteger) across, (NSUInteger) rows, 1)
           threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
}

static void over_grid(OreScribeMetal * z, int numbers, int rows) {
    [z->enc dispatchThreads:MTLSizeMake((NSUInteger) numbers / 4, (NSUInteger) rows, 1)
        threadsPerThreadgroup:MTLSizeMake(32, 4, 1)];
}

static void put_norm(OreScribeMetal * z, const step_params * p, const float * norm) {
    step(z, STEP_NORM, p, ROOM_X, ROOM_N, -1, norm);
    over_rows(z, (int) p->T, 1);
}

static void put_forward(OreScribeMetal * z, const step_params * p, const scribe_ff * f) {
    const int   T = (int) p->T;
    step_params q = *p;
    q.d           = (uint32_t) f->wide;
    put_norm(z, p, f->norm);
    product(z, &f->gate, ROOM_N, false, T, ROOM_G, OUT_SILU_HALF);
    product(z, &f->up, ROOM_N, false, T, ROOM_U, OUT_HALF);
    step(z, STEP_GATE, &q, ROOM_G, ROOM_U, -1, NULL);
    over_grid(z, f->wide, T);
    product(z, &f->down, ROOM_G, false, T, ROOM_X, OUT_ADD_HALF_OF);
}

static void put_layer(OreScribeMetal * z, const step_params * p, int number) {
    const ore_scribe_model * m = z->m;
    const scribe_layer *     l = &m->layers[number];
    const int                T = (int) p->T;
    put_forward(z, p, &l->ff1);

    put_norm(z, p, l->att_norm);
    product(z, &l->q, ROOM_N, false, T, ROOM_G, OUT_HALF);
    product(z, &l->k, ROOM_N, false, T, ROOM_U, OUT_HALF);
    product(z, &l->v, ROOM_N, false, T, ROOM_V, OUT_HALF);
    step(z, STEP_TURN, p, ROOM_G, ROOM_TURN, -1, l->q_norm);
    over_rows(z, m->heads, T);
    step(z, STEP_TURN, p, ROOM_U, ROOM_TURN, -1, l->k_norm);
    over_rows(z, m->heads, T);
    step(z, STEP_ATTEND, p, ROOM_G, ROOM_U, ROOM_V, NULL);
    [z->enc setBuffer:z->room[ROOM_N] offset:0 atIndex:4];
    [z->enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) T + 3) / 4, (NSUInteger) m->heads, 1)
           threadsPerThreadgroup:MTLSizeMake(32, 4, 1)];
    product(z, &l->att_out, ROOM_N, false, T, ROOM_X, OUT_ADD);

    put_norm(z, p, l->conv_norm);
    product(z, &l->conv_in, ROOM_N, false, T, ROOM_G, OUT_HALF);
    step(z, STEP_OPEN, p, ROOM_G, ROOM_N, -1, NULL);
    over_grid(z, m->width, T);
    step(z, STEP_CONVOLVE, p, ROOM_N, ROOM_U, -1, NULL);
    [z->enc setBuffer:z->own offset:(size_t) number * own_floats(m) * sizeof(float) atIndex:4];
    over_grid(z, m->width, T);
    product(z, &l->conv_out, ROOM_U, false, T, ROOM_X, OUT_ADD);

    put_forward(z, p, &l->ff2);
}

// Whether a part that was sent is through. A chip that never answers must not
// hold the reader for ever, so there is an end to it, and it comes half a second
// after somebody has stopped the reading. Asked and looked at every 20 ms:
// dispatch_time stands still while the Mac sleeps.
static int is_through(ore_scribe * s, dispatch_semaphore_t done, double * end, int * stopped) {
    for (;;) {
        if (!*stopped && ore_scribe_stopped(s)) {
            *stopped = 1;
            *end     = ORE_MIN(*end, ore_now_ms() + 500.0);
        }
        const double left = *end - ore_now_ms();
        if (left <= 0.0) return 0;
        const int64_t ns = (int64_t) (ORE_MIN(left, 20.0) * NSEC_PER_MSEC);
        if (!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, ns))) return 1;
    }
}

int ore_scribe_metal_encode(ore_scribe * s, const float * flat, int T, const float ** sound) {
    @autoreleasepool {
        OreScribeMetal *         z = (__bridge OreScribeMetal *) s->metal;
        const ore_scribe_model * m = z->m;
        if (!make_rooms(z, T)) return -1;
        memcpy([z->room[ROOM_FLAT] contents], flat, (size_t) T * (size_t) m->front_out.w.dims[0] * sizeof(float));
        if (z->turned < T) {
            ore_scribe_make_turns((float *) [z->room[ROOM_TURN] contents], 0, T, m->head, m->turn_base);
            z->turned = T;
        }
        const step_params p = { (uint32_t) T, (uint32_t) m->width, (uint32_t) m->heads, (uint32_t) m->head,
                                (uint32_t) m->n_taps, m->eps };

        enum { AT_ONCE = 4, MAX_PARTS = (SCRIBE_MAX_LAYERS + AT_ONCE - 1) / AT_ONCE };
        id<MTLCommandBuffer> sent[MAX_PARTS] = { nil };
        dispatch_semaphore_t done[MAX_PARTS] = { nil };
        const int            parts = (m->n_layers + AT_ONCE - 1) / AT_ONCE;
        // Far more than the slowest chip needs, 0.1 s for each second of speech and
        // time to bring the file back from the disk.
        double end       = ore_now_ms() + s->patience_ms + 8.0 * T;
        int    submitted = 0, failed = 0, stopped = 0;
        for (int k = 0; k < parts; ++k) {
            // Someone who may stop the reading is asked at every part. The part
            // after it is on its way by then, so the graphics processor never waits.
            const int limit = s->abort_fn ? ORE_MIN(k + 2, parts) : parts;
            for (; !failed && !stopped && submitted < limit; ++submitted) {
                const int                  i   = submitted;
                const id<MTLCommandBuffer> cmd = [z->queue commandBuffer];
                z->enc                         = [cmd computeCommandEncoder];
                if (!z->enc) {
                    failed = 1;
                    break;
                }
                if (i == 0) product(z, &m->front_out, ROOM_FLAT, true, T, ROOM_X, front_out(m));
                for (int l = i * AT_ONCE; l < ORE_MIN(m->n_layers, (i + 1) * AT_ONCE); ++l) put_layer(z, &p, l);
                if (i == parts - 1) {
                    put_norm(z, &p, m->end_norm);
                    product(z, &m->to_words, ROOM_N, false, T, ROOM_SOUND, OUT_FLOAT);
                }
                [z->enc endEncoding];
                z->enc = nil;
                // The block holds only the semaphore: it may run long after this
                // reading has given up, and its session may be gone by then.
                const dispatch_semaphore_t signal = dispatch_semaphore_create(0);
                sent[i]                           = cmd;
                done[i]                           = signal;
                [cmd addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
                    (void) buffer;
                    dispatch_semaphore_signal(signal);
                }];
                [cmd commit];
            }
            // Also after one that failed, all that was sent is waited for: it still
            // writes into the rooms.
            if (k == submitted) break;
            if (!is_through(s, done[k], &end, &stopped)) return -1;
            failed |= sent[k].status != MTLCommandBufferStatusCompleted;
        }
        if (failed) return -1;
        if (stopped) return 0;
        *sound = (const float *) [z->room[ROOM_SOUND] contents];
        return 1;
    }
}

#endif  // ORE_SCRIBE_METAL
