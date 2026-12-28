// ore_scribe_metal.m - the encoder of the network that writes on the Mac's
// graphics processor. The weights are read straight from the mapped file, and
// the matrix products are the recognizer's own shaders.
#include "ore_scribe_internal.h"

#if ORE_SCRIBE_METAL

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <math.h>
#include <stdlib.h>
#include <unistd.h>

#include "ore_metal_core.h"
#include "ore_speaker_internal.h"

// What the product shaders do with a result; the numbers are theirs. The first
// four add a bias where there is one.
enum {
    OUT_HALF         = 0,
    OUT_SILU_HALF    = 1,
    OUT_ADD          = 2,
    OUT_ADD_HALF_OF  = 3,
    OUT_FLOAT_BIASED = 4,
    OUT_FLOAT        = 7,
    OUT_SILU_BIAS_H  = 9,
    OUT_SILU_FLAT_H  = 10,
    OUT_COUNT        = 11
};

enum { KIND_Q3K, KIND_Q4K, KIND_Q6K, KIND_Q80, KIND_F16, KIND_F32, KIND_COUNT };

enum { STEP_NORM, STEP_GATE, STEP_TURN, STEP_ATTEND, STEP_OPEN, STEP_CONVOLVE, STEP_COUNT };

static const char * const k_steps[STEP_COUNT] = { "scribe_norm",   "scribe_gate", "scribe_turn",
                                                  "scribe_attend", "scribe_open", "scribe_convolve" };

// Reused Voice Lock shaders from ore_ear_shaders.h + high-occupancy Scribe Q8_0 Lock shaders.
enum {
    LSTEP_LN, LSTEP_DOWN_Q80, LSTEP_UP_Q80, LSTEP_ZGATE, LSTEP_LATE_ACT, LSTEP_APPLY,
    LSTEP_DOWN_M16N16_K128, LSTEP_DOWN_M32N16_K128,
    LSTEP_UP_BN32, LSTEP_UP_M64N32, LSTEP_LATE_IN_Q80, LSTEP_COUNT
};

static const char * const k_lock_steps[LSTEP_COUNT] = {
    "ear_lock_ln", "ear_lock_down_q80", "ear_lock_up_q80", "ear_lock_z_gate", "ear_lock_late_act", "ear_lock_apply",
    "scribe_lock_down_q80_m16n16_k128", "scribe_lock_down_q80_m32n16_k128",
    "scribe_lock_up_q80_bn32", "scribe_lock_up_q80_m64n32", "scribe_lock_late_in_q80"
};

// ORMOUTH1 mouth-adapter shaders (lazily compiled only when mouth is active).
enum {
    MSTEP_DW9, MSTEP_PAIR_LN,
    MSTEP_GEMM_I8, MSTEP_GEMM_F32,
    MSTEP_FILM_ALL_I8, MSTEP_FILM_ALL_F32,
    MSTEP_DOWN_GEN_I8, MSTEP_DOWN_GEN_F32,
    MSTEP_UP_GEN_I8, MSTEP_UP_GEN_F32,
    MSTEP_DOWN_M16N16_K128, MSTEP_DOWN_M32N16_K128,
    MSTEP_UP_M32N32_K64, MSTEP_UP_M64N32_K64,
    MSTEP_COUNT
};

static const char * const k_mouth_steps[MSTEP_COUNT] = {
    "scribe_mouth_dw9", "scribe_mouth_pair_ln",
    "scribe_mouth_gemm_i8", "scribe_mouth_gemm_f32",
    "scribe_mouth_film_all_i8", "scribe_mouth_film_all_f32",
    "scribe_mouth_down_gen_i8", "scribe_mouth_down_gen_f32",
    "scribe_mouth_up_gen_i8", "scribe_mouth_up_gen_f32",
    "scribe_mouth_down_i8_m16n16_k128", "scribe_mouth_down_i8_m32n16_k128",
    "scribe_mouth_up_i8_m32n32_k64", "scribe_mouth_up_i8_m64n32_k64"
};

// FLAT, TURN and SOUND are shared with the processor. The others hold: X the
// running value, N a part's input, G, U and V what lies in it. LOCK_* and
// MOUTH_* are allocated lazily only when Voice Lock / Mouth are active.
enum {
    ROOM_FLAT, ROOM_TURN, ROOM_SOUND, ROOM_X, ROOM_N, ROOM_G, ROOM_U, ROOM_V,
    ROOM_LOCK_Z, ROOM_LOCK_ZH, ROOM_LOCK_FOLDED, ROOM_LOCK_FDDT,
    ROOM_MOUTH_F, ROOM_MOUTH_SEEN, ROOM_MOUTH_A, ROOM_MOUTH_FACE, ROOM_MOUTH_GH,
    ROOM_ADDON_Z,
    ROOM_COUNT
};

// Laid out as GemmParams, PreConv0Params, PreDwParams, ScribeParams, EarParams, EarLockParams, Mouth*Params, and Dec*Params.
typedef struct { uint32_t M, N, K, out_stride, extra; } product_params;
typedef struct { uint32_t M, N, K, has_bias, is_glu, b_row_off, pad0, pad1; } pair_params;
typedef struct { uint32_t T_mel, F0, H1, F1, len1, C, r_off; } pre_conv0_params;
typedef struct { uint32_t H_in, F_in, H_out, F_out, len_out, C, r_off, in_off; } pre_dw_params;
typedef struct { uint32_t T, d, heads, head, taps; float eps; } step_params;
typedef struct { uint32_t T, d, r0, r1; float a, b; uint32_t r2, r3; } ear_ln_params;
typedef struct { uint32_t M, N, K, fddt_T, stride, flags; } lock_params;
typedef struct { uint32_t P, D; } mouth_dw_params;
typedef struct { uint32_t P, S, D, pad; } mouth_pair_params;
typedef struct { uint32_t M, N, K, mode; } mouth_gemm_params;
typedef struct { uint32_t S, A2, D, n_places; uint32_t w_off[65]; uint32_t sc_off[65]; uint32_t b_off[65]; } mouth_film_params;
typedef struct { uint32_t M, N, K, S; int32_t m_off; uint32_t A, pad0, pad1; } mouth_adapter_params;
typedef struct { uint32_t n, d, nb; } dec_embed_params;
typedef struct { uint32_t n_q, n_kv, heads, kv_heads, head, pos0, causal; } dec_attn_params;
typedef struct { uint32_t n, kv4, pos0; } dec_kv_params;
typedef struct { uint32_t n_samples, n_frames; float pre_emphasis; uint32_t pad0; } scribe_mel_params;
typedef struct { uint32_t M, start, T_total, heads, head, taps, d, cin_base; } scribe_inc_q8_params;
typedef struct { uint32_t n_rows, dim, src_row0, dst_row0; } scribe_q8_pack_params;
typedef struct { uint32_t n_rows, row_v4, src_row0, dst_row0; } scribe_copy_params;

@interface OreScribeMetal : NSObject {
@public
    const ore_scribe_model *     m;
    const uint8_t *              base;
    id<MTLDevice>                device;
    id<MTLCommandQueue>          queue;
    id<MTLLibrary>               library;
    id<MTLBuffer>                weights;
    id<MTLBuffer>                lock_weights;  // lazily mapped when Voice Lock runs
    const uint8_t *              lock_base;
    uint64_t                     lock_gen;
    uint64_t                     lock_folded_rev;
    id<MTLBuffer>                mouth_weights;  // lazily mapped when ORMOUTH1 runs
    const uint8_t *              mouth_base;
    uint64_t                     mouth_gen;
    uint64_t                     mouth_a_rev;
    id<MTLBuffer>                addon_weights;  // lazily uploaded when ORLORA01 runs
    uint64_t                     addon_gen;
    id<MTLComputePipelineState>  lora_down;
    id<MTLComputePipelineState>  lora_up;
    id<MTLBuffer>                dec_addon_z;
    size_t                       dec_addon_z_bytes;
    uint64_t                     dec_cross_addon_key;
    uint64_t                     dec_cross_addon_key_slot[ORE_SCRIBE_AHEAD_SLOTS];
    id<MTLBuffer>                own;  // the convolutions, turned when the file is opened
    size_t                       own_dw[2];
    int                          can_sub;
    int                          can_dec;
    id<MTLComputePipelineState>  product[KIND_COUNT][OUT_COUNT][2];
    id<MTLComputePipelineState>  product_thin[KIND_COUNT][OUT_COUNT][2];
    id<MTLComputePipelineState>  product_m64n32_hdb[2][OUT_COUNT][2];  // [0=Q3K, 1=Q4K] BM64 BN32 BK64 HDB
    id<MTLComputePipelineState>  product_m32n32_hdb[2][OUT_COUNT][2];  // [0=Q3K, 1=Q4K] BM32 BN32 BK64 HDB
    id<MTLComputePipelineState>  qkv_pso[KIND_COUNT];
    id<MTLComputePipelineState>  qkv_q3k_m64n32_hdb;
    id<MTLComputePipelineState>  qkv_q3k_m32n32_hdb;
    id<MTLComputePipelineState>  pair_q3k_m64n16_hdb;
    id<MTLComputePipelineState>  pair_q3k_m32n16_hdb;
    id<MTLComputePipelineState>  attend_tiled;
    id<MTLComputePipelineState>  step[STEP_COUNT];
    id<MTLComputePipelineState>  lock_step[LSTEP_COUNT];
    id<MTLComputePipelineState>  lock_ln_fast;
    id<MTLComputePipelineState>  lock_ln_fast_late;
    id<MTLComputePipelineState>  mouth_step[MSTEP_COUNT];
    id<MTLComputePipelineState>  pre_conv0;
    id<MTLComputePipelineState>  pre_dw;
    id<MTLComputePipelineState>  mel_fft;
    id<MTLComputePipelineState>  mel_norm;
    id<MTLComputePipelineState>  attend_tiled_inc_q8;
    id<MTLComputePipelineState>  convolve_inc_q8;
    id<MTLComputePipelineState>  kv_append_q8;
    id<MTLComputePipelineState>  rows_pack_q8;
    id<MTLComputePipelineState>  copy_rows_f4;
    id<MTLComputePipelineState>  dec_embed;
    id<MTLComputePipelineState>  dec_head_norm;
    id<MTLComputePipelineState>  dec_kv_append;
    id<MTLComputePipelineState>  dec_attend;
    id<MTLComputePipelineState>  dec_argmax;
    id<MTLBuffer>                mel_tables;
    size_t                       mt_win_off, mt_fb_off, mt_lo_off, mt_hi_off;
    size_t                       mt_cos_off, mt_sin_off, mt_br_off;
    id<MTLBuffer>                pcm_buf;
    size_t                       pcm_bytes;
    id<MTLBuffer>                mel_buf;
    size_t                       mel_bytes;
    id<MTLBuffer>                room[ROOM_COUNT];
    size_t                       room_off[ROOM_COUNT];
    size_t                       room_bytes[ROOM_COUNT];
    int                          turned;  // frames the table of turns covers
    // GPU Transformer decoder persistent buffers (FP16 KV caches + scratch + shared IO).
    id<MTLBuffer>                dec_cross;
    size_t                       dec_cross_bytes;
    size_t                       cross_layer_bytes;
    size_t                       cross_v_off;
    int                          dec_T;
    id<MTLBuffer>                dec_cross_slot[ORE_SCRIBE_AHEAD_SLOTS];
    size_t                       dec_cross_bytes_slot[ORE_SCRIBE_AHEAD_SLOTS];
    size_t                       cross_layer_bytes_slot[ORE_SCRIBE_AHEAD_SLOTS];
    size_t                       cross_v_off_slot[ORE_SCRIBE_AHEAD_SLOTS];
    int                          dec_T_slot[ORE_SCRIBE_AHEAD_SLOTS];
    id<MTLBuffer>                dec_state;
    size_t                       dec_state_bytes;
    size_t                       self_layer_bytes;
    size_t                       dec_self_v_off;
    size_t                       dec_x_off, dec_n_off, dec_g_off, dec_u_off, dec_v_off, dec_o_off;
    id<MTLBuffer>                dec_io;
    size_t                       dec_io_bytes;
    size_t                       dec_ids_off, dec_argmax_off, dec_turns_off, dec_scores_off, dec_cross_pos_off;
    // Two compact Q8_32 incremental encoder caches (allocated lazily per slot).
    id<MTLBuffer>                inc_k[ORE_SCRIBE_AHEAD_SLOTS];
    id<MTLBuffer>                inc_v[ORE_SCRIBE_AHEAD_SLOTS];
    id<MTLBuffer>                inc_cin[ORE_SCRIBE_AHEAD_SLOTS];
    id<MTLBuffer>                inc_sound[ORE_SCRIBE_AHEAD_SLOTS];
    int                          inc_cap[ORE_SCRIBE_AHEAD_SLOTS];
    int                          inc_cin_cap[ORE_SCRIBE_AHEAD_SLOTS];
    int                          inc_cin_base[ORE_SCRIBE_AHEAD_SLOTS];
    int                          inc_valid_T[ORE_SCRIBE_AHEAD_SLOTS];
    size_t                       inc_kv_q_bytes[ORE_SCRIBE_AHEAD_SLOTS];
    size_t                       inc_kv_layer_bytes[ORE_SCRIBE_AHEAD_SLOTS];
    size_t                       inc_cin_q_bytes[ORE_SCRIBE_AHEAD_SLOTS];
    size_t                       inc_cin_layer_bytes[ORE_SCRIBE_AHEAD_SLOTS];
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
        case ORE_T_Q6_K: return KIND_Q6K;
        case ORE_T_Q8_0: return KIND_Q80;
        case ORE_T_F16:  return KIND_F16;
        default:         return KIND_F32;
    }
}

static int compile_product_kind(OreScribeMetal * z, int kind, uint32_t out, bool float_in) {
    static const char * const names[KIND_COUNT]      = { "gemm_q3k", "gemm_q4k", "gemm_q6k",
                                                         "gemm_q80", "gemm_f16", "gemm_f32" };
    static const char * const thin_names[KIND_COUNT] = { "gemm_thin_q3k", "gemm_thin_q4k", "gemm_thin_q6k",
                                                         "gemm_thin_q80", "gemm_thin_f16", "gemm_thin_f32" };
    if (z->product[kind][out][float_in]) return 1;
    MTLFunctionConstantValues * v = [[MTLFunctionConstantValues alloc] init];
    [v setConstantValue:&out type:MTLDataTypeUInt atIndex:0];
    [v setConstantValue:&float_in type:MTLDataTypeBool atIndex:1];
    NSError *       err = nil;
    id<MTLFunction> f   = [z->library newFunctionWithName:[NSString stringWithUTF8String:names[kind]]
                                         constantValues:v
                                                  error:&err];
    if (f) z->product[kind][out][float_in] = [z->device newComputePipelineStateWithFunction:f error:&err];
    if (out <= OUT_FLOAT && out != 5 && out != 6) {
        id<MTLFunction> ft = [z->library newFunctionWithName:[NSString stringWithUTF8String:thin_names[kind]]
                                              constantValues:v
                                                       error:&err];
        if (ft) z->product_thin[kind][out][float_in] = [z->device newComputePipelineStateWithFunction:ft error:&err];
    }
    if ((kind == KIND_Q3K || kind == KIND_Q4K) && (out <= OUT_FLOAT && out != 5 && out != 6)) {
        static const char * const m64_names[2] = { "scribe_gemm_q3k_m64n32_hdb", "scribe_gemm_q4k_m64n32_hdb" };
        static const char * const m32_names[2] = { "scribe_gemm_q3k_m32n32_hdb", "scribe_gemm_q4k_m32n32_hdb" };
        const int wi = (kind == KIND_Q3K) ? 0 : 1;
        if (!z->product_m64n32_hdb[wi][out][float_in]) {
            id<MTLFunction> fm = [z->library newFunctionWithName:[NSString stringWithUTF8String:m64_names[wi]]
                                                 constantValues:v error:&err];
            if (fm) z->product_m64n32_hdb[wi][out][float_in] = [z->device newComputePipelineStateWithFunction:fm error:&err];
        }
        if (!z->product_m32n32_hdb[wi][out][float_in]) {
            id<MTLFunction> fm = [z->library newFunctionWithName:[NSString stringWithUTF8String:m32_names[wi]]
                                                 constantValues:v error:&err];
            if (fm) z->product_m32n32_hdb[wi][out][float_in] = [z->device newComputePipelineStateWithFunction:fm error:&err];
        }
    }
    return z->product[kind][out][float_in] != nil;
}

static int compile_qkv_kind(OreScribeMetal * z, int kind) {
    static const char * const names[KIND_COUNT] = { "gemm_qkv_q3k", "gemm_qkv_q4k", NULL,
                                                    "gemm_qkv_q80", "gemm_qkv_f16", "gemm_qkv_f32" };
    if (!names[kind]) return 0;
    if (z->qkv_pso[kind]) return 1;
    NSError *       err = nil;
    id<MTLFunction> f   = [z->library newFunctionWithName:[NSString stringWithUTF8String:names[kind]]];
    if (f) z->qkv_pso[kind] = [z->device newComputePipelineStateWithFunction:f error:&err];
    if (kind == KIND_Q3K) {
        if (!z->qkv_q3k_m64n32_hdb) {
            id<MTLFunction> f64 = [z->library newFunctionWithName:@"scribe_qkv_q3k_m64n32_hdb"];
            if (f64) z->qkv_q3k_m64n32_hdb = [z->device newComputePipelineStateWithFunction:f64 error:&err];
        }
        if (!z->qkv_q3k_m32n32_hdb) {
            id<MTLFunction> f32 = [z->library newFunctionWithName:@"scribe_qkv_q3k_m32n32_hdb"];
            if (f32) z->qkv_q3k_m32n32_hdb = [z->device newComputePipelineStateWithFunction:f32 error:&err];
        }
    }
    return z->qkv_pso[kind] != nil;
}

static int compile_product(OreScribeMetal * z, const scribe_lin * l, uint32_t out, bool float_in) {
    return compile_product_kind(z, kind_of(l->w.type), out, float_in);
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
    if (z->m->head <= 256) {
        NSError *       err = nil;
        id<MTLFunction> fat = [z->library newFunctionWithName:@"scribe_attend_tiled" constantValues:v error:&err];
        if (fat) z->attend_tiled = [z->device newComputePipelineStateWithFunction:fat error:&err];
    }
    return 1;
}

static int compile_forward(OreScribeMetal * z, const scribe_ff * f) {
    return compile_product(z, &f->gate, OUT_SILU_HALF, false) && compile_product(z, &f->up, OUT_HALF, false) &&
           compile_product(z, &f->down, OUT_ADD_HALF_OF, false);
}

static int compile_decoder(OreScribeMetal * z) {
    const ore_scribe_model * m = z->m;
    NSError * err = nil;
    NSString * emb_name = m->embed.type == ORE_T_Q6_K ? @"scribe_embed_q6k" : @"scribe_embed_f32";
    id<MTLFunction> fe  = [z->library newFunctionWithName:emb_name];
    id<MTLFunction> fhn = [z->library newFunctionWithName:@"scribe_head_norm"];
    id<MTLFunction> fkv = [z->library newFunctionWithName:@"scribe_kv_append"];
    id<MTLFunction> fam = [z->library newFunctionWithName:@"scribe_argmax"];
    const uint32_t  dlw = (uint32_t) m->w_head / 32u;
    MTLFunctionConstantValues * dv = [[MTLFunctionConstantValues alloc] init];
    [dv setConstantValue:&dlw type:MTLDataTypeUInt atIndex:3];
    id<MTLFunction> fda = [z->library newFunctionWithName:@"scribe_dec_attend" constantValues:dv error:&err];
    if (fe)  z->dec_embed     = [z->device newComputePipelineStateWithFunction:fe error:&err];
    if (fhn) z->dec_head_norm = [z->device newComputePipelineStateWithFunction:fhn error:&err];
    if (fkv) z->dec_kv_append = [z->device newComputePipelineStateWithFunction:fkv error:&err];
    if (fda) z->dec_attend    = [z->device newComputePipelineStateWithFunction:fda error:&err];
    if (fam) z->dec_argmax    = [z->device newComputePipelineStateWithFunction:fam error:&err];
    if (!z->dec_embed || !z->dec_head_norm || !z->dec_kv_append || !z->dec_attend || !z->dec_argmax) return 0;
    if ([z->dec_head_norm threadExecutionWidth] != 32 || [z->dec_attend threadExecutionWidth] != 32 ||
        [z->dec_argmax threadExecutionWidth] != 32) {
        return 0;
    }
    int ok = compile_product_kind(z, kind_of(m->embed.type), OUT_FLOAT, false);
    for (int i = 0; i < m->n_writers && ok; ++i) {
        const scribe_writer * w = &m->writers[i];
        ok = compile_product(z, &w->self_q, OUT_HALF, false) &&
             compile_product(z, &w->self_k, OUT_HALF, false) &&
             compile_product(z, &w->self_v, OUT_HALF, false) &&
             compile_product(z, &w->self_out, OUT_ADD, false) &&
             compile_product(z, &w->cross_k, OUT_HALF, true) &&
             compile_product(z, &w->cross_v, OUT_HALF, true) &&
             compile_product(z, &w->cross_q, OUT_HALF, false) &&
             compile_product(z, &w->cross_out, OUT_ADD, false) &&
             compile_product(z, &w->ff.gate, OUT_SILU_HALF, false) &&
             compile_product(z, &w->ff.up, OUT_HALF, false) &&
             compile_product(z, &w->ff.down, OUT_ADD, false);
    }
    return ok;
}

static uint32_t front_out(const ore_scribe_model * m) { return m->front_out.b ? OUT_FLOAT_BIASED : OUT_FLOAT; }

static int compile_all(OreScribeMetal * z) {
    z->library = ore_metal_core_library();
    if (!z->library || !compile_steps(z)) return 0;

    const ore_scribe_model * m  = z->m;
    int                      ok = compile_product(z, &m->front_out, front_out(m), true);
    if (z->can_sub && ok) {
        NSError * err = nil;
        id<MTLFunction> f0 = [z->library newFunctionWithName:@"scribe_pre_conv0"];
        id<MTLFunction> f1 = [z->library newFunctionWithName:@"pre_dw"];
        if (f0) z->pre_conv0 = [z->device newComputePipelineStateWithFunction:f0 error:&err];
        if (f1) z->pre_dw    = [z->device newComputePipelineStateWithFunction:f1 error:&err];
        ok = z->pre_conv0 != nil && z->pre_dw != nil &&
             compile_product_kind(z, KIND_F32, OUT_SILU_BIAS_H, false) &&
             compile_product_kind(z, KIND_F32, OUT_SILU_FLAT_H, false) &&
             compile_product(z, &m->front_out, front_out(m), false);
    }
    for (int i = 0; i < m->n_layers && ok; ++i) {
        const scribe_layer * l = &m->layers[i];
        ok = compile_forward(z, &l->ff1) && compile_forward(z, &l->ff2) && compile_product(z, &l->q, OUT_HALF, false) &&
             compile_product(z, &l->k, OUT_HALF, false) && compile_product(z, &l->v, OUT_HALF, false) &&
             compile_product(z, &l->att_out, OUT_ADD, false) && compile_product(z, &l->conv_in, OUT_HALF, false) &&
             compile_product(z, &l->conv_out, OUT_ADD, false);
        if (ok && l->q.w.type == l->k.w.type && l->q.w.type == l->v.w.type) {
            (void) compile_qkv_kind(z, kind_of(l->q.w.type));
        }
    }
    if (ok) {
        NSError * err = nil;
        id<MTLFunction> fp64 = [z->library newFunctionWithName:@"scribe_pair_q3k_m64n16_hdb"];
        id<MTLFunction> fp32 = [z->library newFunctionWithName:@"scribe_pair_q3k_m32n16_hdb"];
        if (fp64) z->pair_q3k_m64n16_hdb = [z->device newComputePipelineStateWithFunction:fp64 error:&err];
        if (fp32) z->pair_q3k_m32n16_hdb = [z->device newComputePipelineStateWithFunction:fp32 error:&err];
    }
    ok = ok && compile_product(z, &m->to_words, OUT_FLOAT, false);
    if (ok && z->can_dec && !compile_decoder(z)) z->can_dec = 0;
    return ok;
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
        z->device = ore_metal_core_device();
        if (!z->device) return NULL;
        z->queue = ore_metal_core_queue();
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
        const size_t layer_bytes = own * (size_t) m->n_layers * sizeof(float);
        const size_t dw_bytes    = (size_t) 9 * (size_t) m->ch * sizeof(float);
        const size_t dw0_off     = (layer_bytes + 255u) & ~(size_t) 255u;
        const size_t dw1_off     = (dw0_off + dw_bytes + 255u) & ~(size_t) 255u;
        z->own_dw[0] = dw0_off;
        z->own_dw[1] = dw1_off;
        z->can_sub   = (m->ch % 32 == 0) ? 1 : 0;
        z->can_dec   = (m->w_head % 32 == 0 && m->w_head <= 256 && m->w_width % 32 == 0) ? 1 : 0;
        z->own = [z->device newBufferWithLength:dw1_off + dw_bytes
                                        options:MTLResourceStorageModeShared];
        if (!z->own || !compile_all(z)) return NULL;
        for (int i = 0; i < m->n_layers; ++i) {
            float * p = (float *) [z->own contents] + (size_t) i * own;
            memcpy(p, m->layers[i].taps, taps * d * sizeof(float));
            memcpy(p + taps * d, m->layers[i].conv_scale, d * sizeof(float));
            memcpy(p + (taps + 1) * d, m->layers[i].conv_shift, d * sizeof(float));
        }
        uint8_t * ob = (uint8_t *) [z->own contents];
        memcpy(ob + dw0_off, m->dw_w[0], dw_bytes);
        memcpy(ob + dw1_off, m->dw_w[1], dw_bytes);
        return (ore_scribe_metal *) CFBridgingRetain(z);
    }
}

void ore_scribe_metal_close(ore_scribe_metal * h) {
    if (!h) return;
    @autoreleasepool {
        (void) CFBridgingRelease((CFTypeRef) h);
    }
}

void ore_scribe_metal_clear_mouth(ore_scribe_metal * h) {
    if (!h) return;
    @autoreleasepool {
        OreScribeMetal * z = (__bridge OreScribeMetal *) h;
        for (int i = ROOM_MOUTH_F; i <= ROOM_MOUTH_GH; ++i) {
            z->room[i]       = nil;
            z->room_off[i]   = 0;
            z->room_bytes[i] = 0;
        }
        z->mouth_a_rev = 0;
    }
}

void ore_scribe_metal_trim(ore_scribe_metal * h) {
    if (!h) return;
    @autoreleasepool {
        OreScribeMetal * z = (__bridge OreScribeMetal *) h;
        for (int i = 0; i < ROOM_COUNT; ++i) {
            z->room[i]       = nil;
            z->room_off[i]   = 0;
            z->room_bytes[i] = 0;
        }
        z->mel_buf         = nil;
        z->mel_bytes       = 0;
        z->pcm_buf         = nil;
        z->pcm_bytes       = 0;
        z->lock_weights    = nil;
        z->lock_base       = NULL;
        z->lock_gen        = 0;
        z->lock_folded_rev = 0;
        z->mouth_weights       = nil;
        z->mouth_base          = NULL;
        z->mouth_gen           = 0;
        z->mouth_a_rev         = 0;
        z->addon_weights       = nil;
        z->addon_gen           = 0;
        z->dec_addon_z         = nil;
        z->dec_addon_z_bytes   = 0;
        z->dec_cross_addon_key = 0;
        for (int sl = 0; sl < ORE_SCRIBE_AHEAD_SLOTS; ++sl) z->dec_cross_addon_key_slot[sl] = 0;
        z->dec_cross       = nil;
        z->dec_cross_bytes = 0;
        z->dec_T           = 0;
        for (int sl = 0; sl < ORE_SCRIBE_AHEAD_SLOTS; ++sl) {
            z->dec_cross_slot[sl]       = nil;
            z->dec_cross_bytes_slot[sl] = 0;
            z->dec_T_slot[sl]           = 0;
            z->inc_k[sl]                = nil;
            z->inc_v[sl]                = nil;
            z->inc_cin[sl]              = nil;
            z->inc_sound[sl]            = nil;
            z->inc_cap[sl]              = 0;
            z->inc_cin_cap[sl]          = 0;
            z->inc_cin_base[sl]         = 0;
            z->inc_valid_T[sl]          = 0;
        }
        z->dec_state       = nil;
        z->dec_state_bytes = 0;
        z->dec_io          = nil;
        z->dec_io_bytes    = 0;
        z->turned          = 0;
        ore_metal_scratch_trim();
    }
}

int ore_scribe_metal_can_sub(const ore_scribe_metal * h) {
    if (!h) return 0;
    OreScribeMetal * z = (__bridge OreScribeMetal *) h;
    return z->can_sub;
}

int ore_scribe_metal_can_dec(const ore_scribe_metal * h) {
    if (!h) return 0;
    OreScribeMetal * z = (__bridge OreScribeMetal *) h;
    return z->can_dec && z->dec_cross != nil && z->dec_T > 0;
}

// ---- one reading ------------------------------------------------------------------

static size_t align256(size_t n) { return (n + 255u) & ~(size_t) 255u; }

static int make_room(OreScribeMetal * z, int i, size_t bytes, MTLResourceOptions mode) {
    z->room_off[i] = 0;
    if (bytes <= z->room_bytes[i]) return 1;
    z->room[i]       = nil;
    z->room[i]       = [z->device newBufferWithLength:bytes options:mode];
    z->room_bytes[i] = z->room[i] ? bytes : 0;
    if (i == ROOM_TURN) z->turned = 0;
    if (i == ROOM_LOCK_FOLDED) z->lock_folded_rev = 0;
    if (i == ROOM_MOUTH_A || i == ROOM_MOUTH_FACE || i == ROOM_MOUTH_GH) z->mouth_a_rev = 0;
    return z->room[i] != nil;
}

static size_t lock_at(const OreScribeMetal * z, const void * p) { return (size_t) ((const uint8_t *) p - z->lock_base); }
static size_t mouth_at(const OreScribeMetal * z, const void * p) { return (size_t) ((const uint8_t *) p - z->mouth_base); }

static int mouth_step_offset(int s0) {
    const int64_t num = (int64_t) s0 + 640LL;
    return (num >= 0) ? (int) (num / 1280LL) : (int) -((-num + 1279LL) / 1280LL);
}

static int ensure_mel_metal(OreScribeMetal * z) {
    if (z->mel_fft && z->mel_norm && z->mel_tables) return 1;
    NSError * err = nil;
    if (!z->mel_fft) {
        id<MTLFunction> f = [z->library newFunctionWithName:@"scribe_mel_fft512"];
        if (f) z->mel_fft = [z->device newComputePipelineStateWithFunction:f error:&err];
    }
    if (!z->mel_norm) {
        id<MTLFunction> f = [z->library newFunctionWithName:@"scribe_mel_norm"];
        if (f) z->mel_norm = [z->device newComputePipelineStateWithFunction:f error:&err];
    }
    if (!z->mel_fft || !z->mel_norm) return 0;
    if (!z->mel_tables) {
        const ore_mel * mel = &z->m->mel;
        if (mel->n_fft != 512 || mel->n_mels != 128 || mel->n_freq != 257 || mel->hop_length != 160) return 0;
        size_t off = 0;
        z->mt_win_off = off; off = align256(off + 512u * sizeof(float));
        z->mt_fb_off  = off; off = align256(off + 128u * 257u * sizeof(float));
        z->mt_lo_off  = off; off = align256(off + 128u * sizeof(int32_t));
        z->mt_hi_off  = off; off = align256(off + 128u * sizeof(int32_t));
        z->mt_cos_off = off; off = align256(off + 256u * sizeof(float));
        z->mt_sin_off = off; off = align256(off + 256u * sizeof(float));
        z->mt_br_off  = off; off = align256(off + 512u * sizeof(int32_t));
        z->mel_tables = [z->device newBufferWithLength:off options:MTLResourceStorageModeShared];
        if (!z->mel_tables) return 0;
        uint8_t * base = (uint8_t *) [z->mel_tables contents];
        memset(base, 0, off);
        float * win = (float *) (base + z->mt_win_off);
        for (int i = 0; i < 512; ++i) win[i] = (float) mel->window[i];
        memcpy(base + z->mt_fb_off, mel->fb, 128u * 257u * sizeof(float));
        int32_t * lo = (int32_t *) (base + z->mt_lo_off);
        int32_t * hi = (int32_t *) (base + z->mt_hi_off);
        for (int i = 0; i < 128; ++i) {
            lo[i] = (int32_t) mel->fb_lo[i];
            hi[i] = (int32_t) mel->fb_hi[i];
        }
        float * fcos = (float *) (base + z->mt_cos_off);
        float * fsin = (float *) (base + z->mt_sin_off);
        for (int i = 0; i < 256; ++i) {
            const double ang = -2.0 * 3.14159265358979323846 * (double) i / 512.0;
            fcos[i]          = (float) cos(ang);
            fsin[i]          = (float) sin(ang);
        }
        int32_t * br = (int32_t *) (base + z->mt_br_off);
        for (int i = 0; i < 512; ++i) {
            int r = 0;
            for (int b = 0; b < 9; ++b) r = (r << 1) | ((i >> b) & 1);
            br[i] = (int32_t) r;
        }
    }
    return 1;
}

static int ensure_lock_metal(OreScribeMetal * z, const ore_scribe * s, int T, int gpu_fddt) {
    const ore_lock * lk = z->m->lock;
    if (!lk) return 0;
    for (int i = 0; i < LSTEP_COUNT; ++i) {
        if (z->lock_step[i]) continue;
        NSError *       err = nil;
        id<MTLFunction> f   = [z->library newFunctionWithName:[NSString stringWithUTF8String:k_lock_steps[i]]];
        if (f) z->lock_step[i] = [z->device newComputePipelineStateWithFunction:f error:&err];
        if (!z->lock_step[i] || [z->lock_step[i] threadExecutionWidth] != 32) return 0;
    }
    if (!z->lock_ln_fast && (z->m->width % 128) == 0 && z->m->width <= 1280) {
        const uint32_t strips = (uint32_t) (z->m->width / 128);
        MTLFunctionConstantValues * lv = [[MTLFunctionConstantValues alloc] init];
        [lv setConstantValue:&strips type:MTLDataTypeUInt atIndex:4];
        NSError * err = nil;
        id<MTLFunction> fln = [z->library newFunctionWithName:@"scribe_lock_ln_fast" constantValues:lv error:&err];
        if (fln) z->lock_ln_fast = [z->device newComputePipelineStateWithFunction:fln error:&err];
    }
    if (!z->lock_ln_fast_late && (z->m->w_width % 128) == 0 && z->m->w_width <= 1280) {
        if (z->m->w_width == z->m->width && z->lock_ln_fast) {
            z->lock_ln_fast_late = z->lock_ln_fast;
        } else {
            const uint32_t strips = (uint32_t) (z->m->w_width / 128);
            MTLFunctionConstantValues * lv = [[MTLFunctionConstantValues alloc] init];
            [lv setConstantValue:&strips type:MTLDataTypeUInt atIndex:4];
            NSError * err = nil;
            id<MTLFunction> fln = [z->library newFunctionWithName:@"scribe_lock_ln_fast" constantValues:lv error:&err];
            if (fln) z->lock_ln_fast_late = [z->device newComputePipelineStateWithFunction:fln error:&err];
        }
    }
    if (!z->lock_weights || z->lock_gen != z->m->lock_gen) {
        z->lock_weights = nil;
        z->lock_base    = lk->base;
        // Zero-copy mmap wrap with a refcounted deallocator so detaching the
        // lesson while a command buffer is in flight keeps the mapping alive
        // without duplicating ~23.5 MB of dirty RAM.
        const size_t pg = (size_t) getpagesize();
        if (lk->is_mmap && (((uintptr_t) lk->base & (pg - 1u)) == 0u)) {
            const size_t map_len = (lk->size + pg - 1u) / pg * pg;
            if (map_len <= (size_t) [z->device maxBufferLength]) {
                ore_lock * retained = (ore_lock *) lk;
                ore_lock_retain(retained);
                z->lock_weights = [z->device newBufferWithBytesNoCopy:(void *) lk->base
                                                               length:map_len
                                                              options:MTLResourceStorageModeShared
                                                          deallocator:^(void * ptr, NSUInteger len) {
                                                              (void) ptr;
                                                              (void) len;
                                                              ore_lock_close(retained);
                                                          }];
                if (!z->lock_weights) ore_lock_close(retained);
            }
        }
        if (!z->lock_weights) {
            z->lock_weights = [z->device newBufferWithBytes:lk->base
                                                     length:lk->size
                                                    options:MTLResourceStorageModeShared];
        }
        if (!z->lock_weights) return 0;
        if (!compile_product_kind(z, kind_of(lk->late.mlp_in_wy.type), OUT_FLOAT, false)) return 0;
        z->lock_gen        = z->m->lock_gen;
        z->lock_folded_rev = 0;
    }
    const size_t P     = (size_t) T;
    const size_t z_w   = (size_t) ORE_MAX(lk->adapter_rank, lk->late_hidden);
    const size_t f_cnt = (size_t) ORE_MAX(1, s->lock.fddt_T);
    if (!make_room(z, ROOM_LOCK_Z, P * z_w * sizeof(float), MTLResourceStorageModePrivate) ||
        !make_room(z, ROOM_LOCK_ZH, P * z_w * sizeof(uint16_t), MTLResourceStorageModePrivate) ||
        !make_room(z, ROOM_LOCK_FOLDED, lk->folded_total_floats * sizeof(float), MTLResourceStorageModeShared) ||
        !make_room(z, ROOM_LOCK_FDDT, f_cnt * 4u * sizeof(float), MTLResourceStorageModeShared)) {
        return 0;
    }
    if (z->lock_folded_rev != s->lock.folded_rev) {
        memcpy([z->room[ROOM_LOCK_FOLDED] contents], s->lock.folded.p, lk->folded_total_floats * sizeof(float));
        z->lock_folded_rev = s->lock.folded_rev;
    }
    if (!gpu_fddt) {
        if (s->lock.fddt_T > 0 && s->lock.fddt.p) {
            memcpy([z->room[ROOM_LOCK_FDDT] contents], s->lock.fddt.p, (size_t) s->lock.fddt_T * 4u * sizeof(float));
        } else {
            memset([z->room[ROOM_LOCK_FDDT] contents], 0, f_cnt * 4u * sizeof(float));
        }
    }
    return 1;
}

static int ensure_mouth_metal(OreScribeMetal * z, const ore_scribe * s, int T,
                              int * out_need_front, size_t * out_tmp_need) {
    const ore_scribe_mouth * mo = s->mouth;
    if (!mo) return 0;
    if ((mo->mouth_dim & 31) != 0 || (mo->adapter_dim & 15) != 0 ||
        (mo->width & 31) != 0 || (mo->end_width & 31) != 0 ||
        mo->n_layers + 1 > 65 || mo->window != 9) {
        return 0;
    }
    for (int i = 0; i < MSTEP_COUNT; ++i) {
        if (z->mouth_step[i]) continue;
        NSError *       err = nil;
        id<MTLFunction> f   = [z->library newFunctionWithName:[NSString stringWithUTF8String:k_mouth_steps[i]]];
        if (f) z->mouth_step[i] = [z->device newComputePipelineStateWithFunction:f error:&err];
        if (!z->mouth_step[i] || [z->mouth_step[i] threadExecutionWidth] != 32) return 0;
    }
    if (!z->mouth_weights || z->mouth_gen != s->mouth_gen) {
        z->mouth_weights = nil;
        z->mouth_base    = mo->base;
        const size_t pg  = (size_t) getpagesize();
        if (mo->is_mmap && (((uintptr_t) mo->base & (pg - 1u)) == 0u)) {
            const size_t map_len = (mo->size + pg - 1u) / pg * pg;
            if (map_len <= (size_t) [z->device maxBufferLength]) {
                z->mouth_weights = [z->device newBufferWithBytesNoCopy:(void *) mo->base
                                                                length:map_len
                                                               options:MTLResourceStorageModeShared
                                                           deallocator:nil];
            }
        }
        if (!z->mouth_weights) {
            z->mouth_weights = [z->device newBufferWithBytes:mo->base
                                                      length:mo->size
                                                     options:MTLResourceStorageModeShared];
        }
        if (!z->mouth_weights) return 0;
        z->mouth_gen   = s->mouth_gen;
        z->mouth_a_rev = 0;
    }
    const int    P      = s->mouth_state.P;
    const int    S      = (P + 1) / 2;
    const size_t D      = (size_t) mo->mouth_dim;
    const size_t A      = (size_t) mo->adapter_dim;
    const size_t places = (size_t) (mo->n_layers + 1);
    if (!make_room(z, ROOM_LOCK_ZH, (size_t) T * A * sizeof(uint16_t), MTLResourceStorageModePrivate) ||
        !make_room(z, ROOM_MOUTH_F, (size_t) ORE_MAX(1, P) * D * sizeof(float), MTLResourceStorageModeShared) ||
        !make_room(z, ROOM_MOUTH_SEEN, (size_t) ORE_MAX(1, P), MTLResourceStorageModeShared) ||
        !make_room(z, ROOM_MOUTH_A, (size_t) ORE_MAX(1, S) * D * sizeof(uint16_t), MTLResourceStorageModePrivate) ||
        !make_room(z, ROOM_MOUTH_FACE, (size_t) ORE_MAX(1, S), MTLResourceStorageModePrivate) ||
        !make_room(z, ROOM_MOUTH_GH, places * (size_t) ORE_MAX(1, S) * 2u * A * sizeof(float),
                   MTLResourceStorageModePrivate)) {
        return 0;
    }
    const int need_front = (P > 0 && z->mouth_a_rev != s->mouth_state.state_rev);
    if (need_front) {
        memcpy([z->room[ROOM_MOUTH_F] contents], s->mouth_state.f_in.p, (size_t) P * D * sizeof(float));
        memcpy([z->room[ROOM_MOUTH_SEEN] contents], s->mouth_state.seen, (size_t) P);
        const size_t mx = align256((size_t) P * D * sizeof(float));
        const size_t md = align256((size_t) P * D * sizeof(uint16_t));
        const size_t m3 = align256(ORE_MAX((size_t) P * 3u * D, (size_t) S * 2u * D) * sizeof(uint16_t));
        if (out_tmp_need) *out_tmp_need = mx + md + m3;
    } else if (out_tmp_need) {
        *out_tmp_need = 0u;
    }
    if (out_need_front) *out_need_front = need_front;
    return 1;
}

static int make_rooms(OreScribeMetal * z, int T, int use_mel, int T_mel, int use_lock,
                      size_t extra_need0, size_t extra_need1, size_t * out_sub_a_off,
                      ore_metal_scratch * scratch) {
    const ore_scribe_model * m = z->m;
    const size_t P = (size_t) T, F = sizeof(float), H = sizeof(uint16_t), d = (size_t) m->width, a = (size_t) (m->head * m->heads);
    const size_t dn = use_lock ? ORE_MAX(d, (size_t) m->w_width) : d;
    size_t       wide = ORE_MAX(d, a);
    for (int i = 0; i < m->n_layers; ++i) wide = ORE_MAX(wide, (size_t) ORE_MAX(m->layers[i].ff1.wide, m->layers[i].ff2.wide));
    if (use_mel) {
        const size_t mb = (size_t) 128 * (size_t) T_mel * F;
        if (mb > z->mel_bytes || !z->mel_buf) {
            z->mel_buf   = [z->device newBufferWithLength:mb options:MTLResourceStorageModeShared];
            z->mel_bytes = z->mel_buf ? mb : 0;
            if (!z->mel_buf) return 0;
        }
    } else if (!make_room(z, ROOM_FLAT, P * (size_t) m->front_out.w.dims[0] * F, MTLResourceStorageModeShared)) {
        return 0;
    }
    if (!make_room(z, ROOM_TURN, P * (size_t) m->head * F, MTLResourceStorageModeShared) ||
        !make_room(z, ROOM_SOUND, P * (size_t) m->w_width * F, MTLResourceStorageModeShared)) {
        return 0;
    }
    size_t off = 0;
    z->room_off[ROOM_X] = off; off = align256(off + P * d * F);
    const size_t sub_a_off = off;
    z->room_off[ROOM_N] = off; off = align256(off + P * ORE_MAX(dn, a) * H);
    z->room_off[ROOM_G] = off; off = align256(off + P * ORE_MAX(wide, 2 * dn) * H);
    z->room_off[ROOM_U] = off; off = align256(off + P * wide * H);
    z->room_off[ROOM_V] = off; off = align256(off + P * a * H);
    size_t need0 = off, need1 = 0;
    if (use_mel) {
        enum { SUB_STRIP = 64 };
        const int    st = ORE_MIN(T, SUB_STRIP);
        const int    s2 = 2 * st + 1;
        const int    s1 = 2 * s2 + 1;
        const size_t C  = (size_t) m->ch;
        const size_t a1 = (size_t) s1 * 64u * C * H;
        const size_t b2 = (size_t) s2 * 32u * C * H;
        const size_t b3 = (size_t) st * 16u * C * H;
        const size_t fl = (size_t) st * 16u * C * H;
        need0 = ORE_MAX(need0, sub_a_off + align256(ORE_MAX(a1, ORE_MAX(b2, fl))));
        need1 = align256(ORE_MAX(b2, b3));
    }
    need0 = ORE_MAX(need0, extra_need0);
    need1 = ORE_MAX(need1, extra_need1);
    if (out_sub_a_off) *out_sub_a_off = sub_a_off;
    if (!ore_metal_scratch_acquire(need0, need1, scratch)) return 0;
    for (int i = ROOM_X; i <= ROOM_V; ++i) z->room[i] = scratch->buf0;
    return 1;
}

static size_t at(const OreScribeMetal * z, const void * p) { return (size_t) ((const uint8_t *) p - z->base); }

// y = w x + b with what `out` does to it.
static void product(OreScribeMetal * z, const scribe_lin * l, int x, bool float_in, int rows, int y, uint32_t out) {
    const uint32_t K = (uint32_t) l->w.dims[0], N = (uint32_t) l->w.dims[1];
    product_params p = { (uint32_t) rows, N, K, N, l->b ? 1u : 0u };
    const int kind   = kind_of(l->w.type);
    if ((kind == KIND_Q3K || kind == KIND_Q4K) && (K & 255u) == 0u && rows > 16) {
        const int wi = (kind == KIND_Q3K) ? 0 : 1;
        const int use64 = (rows > 80 && z->product_m64n32_hdb[wi][out][float_in] != nil);
        id<MTLComputePipelineState> wpso = use64 ? z->product_m64n32_hdb[wi][out][float_in]
                                                 : z->product_m32n32_hdb[wi][out][float_in];
        const uint32_t bm = use64 ? 64u : 32u;
        if (wpso) {
            [z->enc setComputePipelineState:wpso];
            [z->enc setBuffer:z->room[x] offset:z->room_off[x] atIndex:0];
            [z->enc setBuffer:z->room[x] offset:z->room_off[x] atIndex:6];
            [z->enc setBuffer:z->weights offset:at(z, l->w.data) atIndex:1];
            [z->enc setBuffer:z->room[y] offset:z->room_off[y] atIndex:2];
            [z->enc setBuffer:z->room[y] offset:z->room_off[y] atIndex:3];
            [z->enc setBuffer:z->weights offset:l->b ? at(z, l->b) : 0 atIndex:4];
            [z->enc setBytes:&p length:sizeof(p) atIndex:5];
            [z->enc dispatchThreadgroups:MTLSizeMake((N + 31u) / 32u, ((NSUInteger) rows + bm - 1u) / bm, 1)
                   threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
            return;
        }
    }
    const int thin = (rows <= 16 && (K & 63u) == 0u && (N & 15u) == 0u &&
                      z->product_thin[kind][out][float_in] != nil);
    [z->enc setComputePipelineState:thin ? z->product_thin[kind][out][float_in] : z->product[kind][out][float_in]];
    [z->enc setBuffer:z->room[x] offset:z->room_off[x] atIndex:0];
    [z->enc setBuffer:z->room[x] offset:z->room_off[x] atIndex:6];
    [z->enc setBuffer:z->weights offset:at(z, l->w.data) atIndex:1];
    [z->enc setBuffer:z->room[y] offset:z->room_off[y] atIndex:2];
    [z->enc setBuffer:z->room[y] offset:z->room_off[y] atIndex:3];
    [z->enc setBuffer:z->weights offset:l->b ? at(z, l->b) : 0 atIndex:4];
    [z->enc setBytes:&p length:sizeof(p) atIndex:5];
    [z->enc dispatchThreadgroups:MTLSizeMake(thin ? (N + 15u) / 16u : (N + 63u) / 64u, ((NSUInteger) rows + 31u) / 32u, 1)
           threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
}

// Fused SwiGLU (`is_glu == 0`, gate + up) or Conv-GLU (`is_glu == 1`, conv_in halves) for Q3_K.
static int put_pair_q3k(OreScribeMetal * z, const void * wa, const void * wb, const float * ba, const float * bb,
                        int x, int y, int rows, int N, int K, uint32_t is_glu, uint32_t b_row_off) {
    if ((K & 255) != 0 || (N & 31) != 0 || rows <= 16) return 0;
    const int use64 = (rows > 80 && z->pair_q3k_m64n16_hdb != nil);
    id<MTLComputePipelineState> pso = use64 ? z->pair_q3k_m64n16_hdb : z->pair_q3k_m32n16_hdb;
    const uint32_t bm = use64 ? 64u : 32u;
    if (!pso) return 0;
    pair_params pp = { (uint32_t) rows, (uint32_t) N, (uint32_t) K, (ba && bb) ? 1u : 0u, is_glu, b_row_off, 0u, 0u };
    [z->enc setComputePipelineState:pso];
    [z->enc setBuffer:z->room[x] offset:z->room_off[x] atIndex:0];
    [z->enc setBuffer:z->weights offset:at(z, wa) atIndex:1];
    [z->enc setBuffer:z->weights offset:at(z, wb) atIndex:2];
    [z->enc setBuffer:z->weights offset:ba ? at(z, ba) : 0 atIndex:3];
    [z->enc setBuffer:z->weights offset:bb ? at(z, bb) : 0 atIndex:4];
    [z->enc setBuffer:z->room[y] offset:z->room_off[y] atIndex:5];
    [z->enc setBytes:&pp length:sizeof(pp) atIndex:6];
    [z->enc dispatchThreadgroups:MTLSizeMake(((uint32_t) N + 15u) / 16u,
                                             ((NSUInteger) rows + bm - 1u) / bm, 1)
           threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
    return 1;
}

// A step reads and writes up to three rooms and one array of the file.
static void step(OreScribeMetal * z, int which, const step_params * p, int a, int b, int c, const float * w) {
    const int rooms[3] = { a, b, c };
    [z->enc setComputePipelineState:z->step[which]];
    [z->enc setBytes:p length:sizeof(*p) atIndex:3];
    for (int i = 0; i < 3; ++i) {
        if (rooms[i] >= 0) [z->enc setBuffer:z->room[rooms[i]] offset:z->room_off[rooms[i]] atIndex:(NSUInteger) i];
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

static void over_lock_rows(OreScribeMetal * z, int rows) {
    [z->enc dispatchThreadgroups:MTLSizeMake((NSUInteger) rows, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
}

static void over_lock_grid(OreScribeMetal * z, size_t across, int rows) {
    [z->enc dispatchThreads:MTLSizeMake(across, (NSUInteger) rows, 1)
        threadsPerThreadgroup:MTLSizeMake(rows > 1 ? 32 : 64, rows > 1 ? 4 : 1, 1)];
}

static void product_lock(OreScribeMetal * z, const ore_tensor * w, int x, int rows, int y) {
    const uint32_t K = (uint32_t) w->dims[0], N = (uint32_t) w->dims[1];
    product_params p = { (uint32_t) rows, N, K, N, 0u };
    [z->enc setComputePipelineState:z->product[kind_of(w->type)][OUT_FLOAT][false]];
    [z->enc setBuffer:z->room[x] offset:z->room_off[x] atIndex:0];
    [z->enc setBuffer:z->room[x] offset:z->room_off[x] atIndex:6];
    [z->enc setBuffer:z->lock_weights offset:lock_at(z, w->data) atIndex:1];
    [z->enc setBuffer:z->room[y] offset:z->room_off[y] atIndex:2];
    [z->enc setBuffer:z->room[y] offset:z->room_off[y] atIndex:3];
    [z->enc setBuffer:z->own offset:0 atIndex:4];
    [z->enc setBytes:&p length:sizeof(p) atIndex:5];
    [z->enc dispatchThreadgroups:MTLSizeMake((N + 63u) / 64u, ((NSUInteger) rows + 31u) / 32u, 1)
           threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
}

static void put_ln_buf_at(OreScribeMetal * z, id<MTLComputePipelineState> fast_pso, int src_room,
                          size_t src_byte_off, int T, uint32_t d,
                          id<MTLBuffer> wbuf, size_t nw_off, size_t nb_off) {
    ear_ln_params pln = { (uint32_t) T, d, 0, 0, 0.0f, 0.0f, 0, 0 };
    if (fast_pso) {
        [z->enc setComputePipelineState:fast_pso];
        [z->enc setBuffer:z->room[src_room] offset:z->room_off[src_room] + src_byte_off atIndex:0];
        [z->enc setBuffer:z->room[ROOM_N] offset:z->room_off[ROOM_N] atIndex:1];
        [z->enc setBuffer:wbuf offset:nw_off atIndex:2];
        [z->enc setBytes:&pln length:sizeof(pln) atIndex:3];
        [z->enc setBuffer:wbuf offset:nb_off atIndex:4];
        [z->enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) T + 3u) / 4u, 1, 1)
               threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
    } else {
        [z->enc setComputePipelineState:z->lock_step[LSTEP_LN]];
        [z->enc setBuffer:z->room[src_room] offset:z->room_off[src_room] + src_byte_off atIndex:0];
        [z->enc setBuffer:z->room[ROOM_N] offset:z->room_off[ROOM_N] atIndex:1];
        [z->enc setBuffer:wbuf offset:nw_off atIndex:2];
        [z->enc setBytes:&pln length:sizeof(pln) atIndex:3];
        [z->enc setBuffer:wbuf offset:nb_off atIndex:4];
        over_lock_rows(z, T);
    }
}

static void put_mouth_gemm(OreScribeMetal * z, const ore_mouth_mat * mat, const float * bias,
                           id<MTLBuffer> a_buf, size_t a_off, int M,
                           id<MTLBuffer> yh_buf, size_t yh_off,
                           id<MTLBuffer> yf_buf, size_t yf_off,
                           id<MTLBuffer> res_buf, size_t res_off,
                           id<MTLBuffer> face_buf, size_t face_off, uint32_t mode) {
    const uint32_t N = (uint32_t) mat->rows, K = (uint32_t) mat->cols;
    mouth_gemm_params gp = { (uint32_t) M, N, K, mode };
    [z->enc setComputePipelineState:z->mouth_step[mat->is_i8 ? MSTEP_GEMM_I8 : MSTEP_GEMM_F32]];
    [z->enc setBuffer:a_buf offset:a_off atIndex:0];
    [z->enc setBuffer:z->mouth_weights offset:mat->is_i8 ? mat->q_off : mat->blob_off atIndex:1];
    [z->enc setBuffer:z->mouth_weights offset:mat->is_i8 ? mat->blob_off : 0 atIndex:2];
    [z->enc setBuffer:z->mouth_weights offset:mouth_at(z, bias) atIndex:3];
    [z->enc setBuffer:yh_buf offset:yh_off atIndex:4];
    [z->enc setBuffer:yf_buf offset:yf_off atIndex:5];
    [z->enc setBuffer:res_buf offset:res_off atIndex:6];
    [z->enc setBuffer:face_buf offset:face_off atIndex:7];
    [z->enc setBytes:&gp length:sizeof(gp) atIndex:8];
    [z->enc dispatchThreadgroups:MTLSizeMake((N + 31u) / 32u, ((NSUInteger) M + 31u) / 32u, 1)
           threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
}

static void put_mouth_frontend(OreScribeMetal * z, const ore_scribe * s, id<MTLBuffer> scratch0) {
    const ore_scribe_mouth * mo = s->mouth;
    const int                P  = s->mouth_state.P;
    const int                S  = (P + 1) / 2;
    const size_t             D  = (size_t) mo->mouth_dim;
    const size_t             mx_off = 0u;
    const size_t             md_off = align256((size_t) P * D * sizeof(float));
    const size_t             m3_off = md_off + align256((size_t) P * D * sizeof(uint16_t));

    // 1. Six temporal depthwise-9 + up(relu) + dn + residual blocks.
    const mouth_dw_params dwp = { (uint32_t) P, (uint32_t) D };
    const NSUInteger      dw_tx = (NSUInteger) ORE_MIN((int) (D / 4u), 32);
    const NSUInteger      dw_ty = (NSUInteger) ORE_MIN(P, 4);
    for (int bi = 0; bi < mo->time_blocks; ++bi) {
        const ore_mouth_tblock * tb    = &mo->tblk[bi];
        id<MTLBuffer>            x_in  = (bi == 0) ? z->room[ROOM_MOUTH_F] : scratch0;
        const size_t             x_off = (bi == 0) ? z->room_off[ROOM_MOUTH_F] : mx_off;

        [z->enc setComputePipelineState:z->mouth_step[MSTEP_DW9]];
        [z->enc setBuffer:x_in offset:x_off atIndex:0];
        [z->enc setBuffer:z->mouth_weights offset:mouth_at(z, tb->dw_w) atIndex:1];
        [z->enc setBuffer:z->mouth_weights offset:mouth_at(z, tb->dw_b) atIndex:2];
        [z->enc setBuffer:scratch0 offset:md_off atIndex:3];
        [z->enc setBytes:&dwp length:sizeof(dwp) atIndex:4];
        [z->enc dispatchThreads:MTLSizeMake(D / 4u, (NSUInteger) P, 1)
            threadsPerThreadgroup:MTLSizeMake(dw_tx, dw_ty, 1)];

        put_mouth_gemm(z, &tb->up_w, tb->up_b,
                       scratch0, md_off, P,
                       scratch0, m3_off,
                       scratch0, mx_off,
                       x_in, x_off,
                       z->room[ROOM_MOUTH_FACE], z->room_off[ROOM_MOUTH_FACE], 0u);
        put_mouth_gemm(z, &tb->dn_w, tb->dn_b,
                       scratch0, m3_off, P,
                       scratch0, md_off,
                       scratch0, mx_off,
                       x_in, x_off,
                       z->room[ROOM_MOUTH_FACE], z->room_off[ROOM_MOUTH_FACE], 1u);
    }

    // 2. Pair 25 fps -> 80 ms + LayerNorm + inn -> ROOM_MOUTH_A & ROOM_MOUTH_FACE.
    {
        id<MTLBuffer>           x_fin  = (mo->time_blocks > 0) ? scratch0 : z->room[ROOM_MOUTH_F];
        const size_t            x_foff = (mo->time_blocks > 0) ? mx_off : z->room_off[ROOM_MOUTH_F];
        const mouth_pair_params pp     = { (uint32_t) P, (uint32_t) S, (uint32_t) D, 0u };
        [z->enc setComputePipelineState:z->mouth_step[MSTEP_PAIR_LN]];
        [z->enc setBuffer:x_fin offset:x_foff atIndex:0];
        [z->enc setBuffer:z->room[ROOM_MOUTH_SEEN] offset:z->room_off[ROOM_MOUTH_SEEN] atIndex:1];
        [z->enc setBuffer:z->mouth_weights offset:mouth_at(z, mo->norm_w) atIndex:2];
        [z->enc setBuffer:z->mouth_weights offset:mouth_at(z, mo->norm_b) atIndex:3];
        [z->enc setBuffer:scratch0 offset:m3_off atIndex:4];
        [z->enc setBuffer:z->room[ROOM_MOUTH_FACE] offset:z->room_off[ROOM_MOUTH_FACE] atIndex:5];
        [z->enc setBytes:&pp length:sizeof(pp) atIndex:6];
        [z->enc dispatchThreadgroups:MTLSizeMake((NSUInteger) S, 1, 1)
               threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];

        put_mouth_gemm(z, &mo->inn_w, mo->inn_b,
                       scratch0, m3_off, S,
                       z->room[ROOM_MOUTH_A], z->room_off[ROOM_MOUTH_A],
                       scratch0, mx_off,
                       scratch0, mx_off,
                       z->room[ROOM_MOUTH_FACE], z->room_off[ROOM_MOUTH_FACE], 2u);
    }

    // 3. Precompute all (n_layers + 1) FiLM projections [1 + tanh(g), h] in ONE dispatch.
    {
        const int         n_places = mo->n_layers + 1;
        const int         is_i8    = mo->end.film_w.is_i8;
        mouth_film_params fp;
        memset(&fp, 0, sizeof(fp));
        fp.S        = (uint32_t) S;
        fp.A2       = (uint32_t) (2 * mo->adapter_dim);
        fp.D        = (uint32_t) D;
        fp.n_places = (uint32_t) n_places;
        for (int i = 0; i < n_places; ++i) {
            const ore_mouth_place * pl = (i < mo->n_layers) ? &mo->layers[i] : &mo->end;
            fp.w_off[i]  = (uint32_t) (pl->film_w.is_i8 ? pl->film_w.q_off : pl->film_w.blob_off);
            fp.sc_off[i] = (uint32_t) (pl->film_w.is_i8 ? pl->film_w.blob_off : 0u);
            fp.b_off[i]  = (uint32_t) mouth_at(z, pl->film_b);
        }
        [z->enc setComputePipelineState:z->mouth_step[is_i8 ? MSTEP_FILM_ALL_I8 : MSTEP_FILM_ALL_F32]];
        [z->enc setBuffer:z->room[ROOM_MOUTH_A] offset:z->room_off[ROOM_MOUTH_A] atIndex:0];
        [z->enc setBuffer:z->mouth_weights offset:0 atIndex:1];
        [z->enc setBuffer:z->room[ROOM_MOUTH_GH] offset:z->room_off[ROOM_MOUTH_GH] atIndex:2];
        [z->enc setBytes:&fp length:sizeof(fp) atIndex:3];
        [z->enc dispatchThreadgroups:MTLSizeMake((fp.A2 + 31u) / 32u, ((NSUInteger) S + 31u) / 32u,
                                                 (NSUInteger) n_places)
               threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
    }
}

static void put_mouth_place_at(OreScribeMetal * z, const ore_scribe * s, int place_idx, int T,
                               int x_room, int x_row_off, int step_off) {
    const ore_scribe_mouth * mo    = s->mouth;
    const ore_mouth_place *  pl    = (place_idx < mo->n_layers) ? &mo->layers[place_idx] : &mo->end;
    const uint32_t           W     = (uint32_t) ((place_idx < mo->n_layers) ? mo->width : mo->end_width);
    const uint32_t           A     = (uint32_t) mo->adapter_dim;
    const uint32_t           S     = (uint32_t) ((s->mouth_state.P + 1) / 2);
    const int32_t            m_off = (int32_t) mouth_step_offset(s->mouth_state.sample_off) + (int32_t) step_off;
    const size_t             x_rel = (size_t) x_row_off * (size_t) W * sizeof(float);
    const size_t             gh_off =
        z->room_off[ROOM_MOUTH_GH] + (size_t) place_idx * (size_t) S * (size_t) (2u * A) * sizeof(float);

    id<MTLComputePipelineState> ln_fast = nil;
    if (W == (uint32_t) z->m->width) ln_fast = z->lock_ln_fast;
    else if (W == (uint32_t) z->m->w_width) ln_fast = z->lock_ln_fast_late;
    put_ln_buf_at(z, ln_fast, x_room, x_rel, T, W, z->mouth_weights, mouth_at(z, pl->norm_w), mouth_at(z, pl->norm_b));

    const int use_big = (T > 80);
    // Down + precomputed FiLM + SiLU -> ROOM_LOCK_ZH
    {
        const int            fast_down = pl->down_w.is_i8 && ((W & 127u) == 0u) && ((A & 15u) == 0u);
        mouth_adapter_params pd        = { (uint32_t) T, A, W, S, m_off, A, 0u, 0u };
        const int            pso_idx   = fast_down ? (use_big ? MSTEP_DOWN_M32N16_K128 : MSTEP_DOWN_M16N16_K128)
                                                   : (pl->down_w.is_i8 ? MSTEP_DOWN_GEN_I8 : MSTEP_DOWN_GEN_F32);
        [z->enc setComputePipelineState:z->mouth_step[pso_idx]];
        [z->enc setBuffer:z->room[ROOM_N] offset:z->room_off[ROOM_N] atIndex:0];
        [z->enc setBuffer:z->mouth_weights offset:pl->down_w.is_i8 ? pl->down_w.q_off : pl->down_w.blob_off atIndex:1];
        [z->enc setBuffer:z->mouth_weights offset:pl->down_w.is_i8 ? pl->down_w.blob_off : 0 atIndex:2];
        [z->enc setBuffer:z->mouth_weights offset:mouth_at(z, pl->down_b) atIndex:3];
        [z->enc setBuffer:z->room[ROOM_MOUTH_GH] offset:gh_off atIndex:4];
        [z->enc setBuffer:z->room[ROOM_MOUTH_FACE] offset:z->room_off[ROOM_MOUTH_FACE] atIndex:5];
        [z->enc setBuffer:z->room[ROOM_LOCK_ZH] offset:z->room_off[ROOM_LOCK_ZH] atIndex:6];
        [z->enc setBytes:&pd length:sizeof(pd) atIndex:7];
        if (fast_down) {
            const uint32_t bm = use_big ? 32u : 16u;
            [z->enc dispatchThreadgroups:MTLSizeMake((A + 15u) / 16u, ((NSUInteger) T + bm - 1u) / bm, 1)
                   threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
        } else {
            [z->enc dispatchThreadgroups:MTLSizeMake((A + 31u) / 32u, ((NSUInteger) T + 31u) / 32u, 1)
                   threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
        }
    }

    // Up + active-only residual add -> x_room
    {
        const int            fast_up = pl->up_w.is_i8 && (A == 64u) && ((W & 31u) == 0u);
        mouth_adapter_params pu      = { (uint32_t) T, W, A, S, m_off, A, 0u, 0u };
        const int            pso_idx = fast_up ? (use_big ? MSTEP_UP_M64N32_K64 : MSTEP_UP_M32N32_K64)
                                               : (pl->up_w.is_i8 ? MSTEP_UP_GEN_I8 : MSTEP_UP_GEN_F32);
        const uint32_t       ubm     = (fast_up && use_big) ? 64u : 32u;
        [z->enc setComputePipelineState:z->mouth_step[pso_idx]];
        [z->enc setBuffer:z->room[ROOM_LOCK_ZH] offset:z->room_off[ROOM_LOCK_ZH] atIndex:0];
        [z->enc setBuffer:z->mouth_weights offset:pl->up_w.is_i8 ? pl->up_w.q_off : pl->up_w.blob_off atIndex:1];
        [z->enc setBuffer:z->mouth_weights offset:pl->up_w.is_i8 ? pl->up_w.blob_off : 0 atIndex:2];
        [z->enc setBuffer:z->room[ROOM_MOUTH_FACE] offset:z->room_off[ROOM_MOUTH_FACE] atIndex:3];
        [z->enc setBuffer:z->room[x_room] offset:z->room_off[x_room] + x_rel atIndex:4];
        [z->enc setBytes:&pu length:sizeof(pu) atIndex:5];
        [z->enc dispatchThreadgroups:MTLSizeMake((W + 31u) / 32u, ((NSUInteger) T + ubm - 1u) / ubm, 1)
               threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
    }
}

static void put_mouth_place(OreScribeMetal * z, const ore_scribe * s, int place_idx, int T, int x_room) {
    put_mouth_place_at(z, s, place_idx, T, x_room, 0, 0);
}

static void put_lock_layer_at(OreScribeMetal * z, int layer_idx, int T, int fddt_row_off,
                              int x_row_off, size_t fddt_buf_off, int fddt_T_slot) {
    const ore_lock *       lk = z->m->lock;
    const ore_lock_layer * ll = &lk->layers[layer_idx];
    const uint32_t         d  = (uint32_t) ll->width;
    const uint32_t         R  = (uint32_t) lk->adapter_rank;
    const uint32_t         raw_fT = (uint32_t) fddt_T_slot;
    const uint32_t         base_r = (raw_fT > 0u && (uint32_t) fddt_row_off < raw_fT) ? (uint32_t) fddt_row_off
                                  : (raw_fT > 0u ? raw_fT - 1u : 0u);
    const uint32_t         fT = (raw_fT > 0u && (uint32_t) fddt_row_off < raw_fT) ? (raw_fT - (uint32_t) fddt_row_off)
                              : (raw_fT > 0u ? 1u : 0u);
    const size_t           f_off = z->room_off[ROOM_LOCK_FDDT] + fddt_buf_off + (size_t) base_r * 4u * sizeof(float);
    const size_t           x_rel = (size_t) x_row_off * (size_t) d * sizeof(float);
    const size_t           x_off = z->room_off[ROOM_X] + x_rel;
    const uint32_t         st = (uint32_t) ll->fddt_stride;
    const uint32_t         fl = lk->fddt_is_f16 ? 2u : 0u;  // bit 0 = 0: Scribe has no R residual copy

    put_ln_buf_at(z, (d == (uint32_t) z->m->width) ? z->lock_ln_fast : nil, ROOM_X, x_rel, T, d,
                  z->lock_weights, lock_at(z, ll->adapter_norm_w), lock_at(z, ll->adapter_norm_b));

    if (lk->frame_tensor_type == ORE_T_Q8_0 && lk->fddt_is_f16) {
        const int use_fast_down = ((d & 127u) == 0u && (R & 15u) == 0u);
        const int use_big       = (T > 80);
        lock_params pd = { (uint32_t) T, R, d, fT, st, fl };
        [z->enc setComputePipelineState:z->lock_step[use_fast_down ? (use_big ? LSTEP_DOWN_M32N16_K128 : LSTEP_DOWN_M16N16_K128)
                                                                   : LSTEP_DOWN_Q80]];
        [z->enc setBuffer:z->room[ROOM_N] offset:z->room_off[ROOM_N] atIndex:0];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->adapter_down_w.data) atIndex:1];
        [z->enc setBuffer:z->room[ROOM_LOCK_ZH] offset:z->room_off[ROOM_LOCK_ZH] atIndex:2];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->adapter_down_b) atIndex:3];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_q_off[layer_idx] * sizeof(float) atIndex:4];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->adapter_fddt_w) atIndex:5];
        [z->enc setBuffer:z->room[ROOM_LOCK_FDDT] offset:f_off atIndex:6];
        [z->enc setBytes:&pd length:sizeof(pd) atIndex:7];
        if (use_fast_down) {
            const uint32_t dbm = use_big ? 32u : 16u;
            [z->enc dispatchThreadgroups:MTLSizeMake((R + 15u) / 16u, ((NSUInteger) T + dbm - 1u) / dbm, 1)
                   threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
        } else {
            [z->enc dispatchThreadgroups:MTLSizeMake((R + 63u) / 64u, ((NSUInteger) T + 31u) / 32u, 1)
                   threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
        }

        const int use_fast_up = ((R & 63u) == 0u && (d & 31u) == 0u);
        const uint32_t ubm    = (use_fast_up && use_big) ? 64u : 32u;
        lock_params pu = { (uint32_t) T, d, R, fT, st, fl };
        [z->enc setComputePipelineState:z->lock_step[use_fast_up ? (use_big ? LSTEP_UP_M64N32 : LSTEP_UP_BN32)
                                                                 : LSTEP_UP_Q80]];
        [z->enc setBuffer:z->room[ROOM_LOCK_ZH] offset:z->room_off[ROOM_LOCK_ZH] atIndex:0];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->adapter_up_w.data) atIndex:1];
        [z->enc setBuffer:z->room[ROOM_X] offset:x_off atIndex:2];
        [z->enc setBuffer:z->room[ROOM_X] offset:x_off atIndex:3];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_g_off[layer_idx] * sizeof(float) atIndex:4];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_b_off[layer_idx] * sizeof(float) atIndex:5];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->spk_fddt_w) atIndex:6];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->spk_fddt_b) atIndex:7];
        [z->enc setBuffer:z->room[ROOM_LOCK_FDDT] offset:f_off atIndex:8];
        [z->enc setBytes:&pu length:sizeof(pu) atIndex:9];
        [z->enc dispatchThreadgroups:MTLSizeMake(use_fast_up ? (d + 31u) / 32u : (d + 63u) / 64u,
                                                 ((NSUInteger) T + ubm - 1u) / ubm, 1)
               threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
    } else {
        product_lock(z, &ll->adapter_down_w, ROOM_N, T, ROOM_LOCK_Z);
        lock_params pg = { (uint32_t) T, R, d, fT, st, fl };
        [z->enc setComputePipelineState:z->lock_step[LSTEP_ZGATE]];
        [z->enc setBuffer:z->room[ROOM_LOCK_Z] offset:z->room_off[ROOM_LOCK_Z] atIndex:0];
        [z->enc setBuffer:z->room[ROOM_LOCK_ZH] offset:z->room_off[ROOM_LOCK_ZH] atIndex:1];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->adapter_down_b) atIndex:2];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_q_off[layer_idx] * sizeof(float) atIndex:3];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->adapter_fddt_w) atIndex:4];
        [z->enc setBuffer:z->room[ROOM_LOCK_FDDT] offset:f_off atIndex:5];
        [z->enc setBytes:&pg length:sizeof(pg) atIndex:6];
        over_lock_grid(z, R / 4u, T);

        product_lock(z, &ll->adapter_up_w, ROOM_LOCK_ZH, T, ROOM_G);
        lock_params pa = { (uint32_t) T, d, R, fT, st, fl };
        [z->enc setComputePipelineState:z->lock_step[LSTEP_APPLY]];
        [z->enc setBuffer:z->room[ROOM_X] offset:x_off atIndex:0];
        [z->enc setBuffer:z->room[ROOM_X] offset:x_off atIndex:1];
        [z->enc setBuffer:z->room[ROOM_G] offset:z->room_off[ROOM_G] atIndex:2];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_g_off[layer_idx] * sizeof(float) atIndex:3];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_b_off[layer_idx] * sizeof(float) atIndex:4];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->spk_fddt_w) atIndex:5];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, ll->spk_fddt_b) atIndex:6];
        [z->enc setBuffer:z->room[ROOM_LOCK_FDDT] offset:f_off atIndex:7];
        [z->enc setBytes:&pa length:sizeof(pa) atIndex:8];
        over_lock_grid(z, d / 4u, T);
    }
}

static void put_lock_layer(OreScribeMetal * z, const ore_scribe * s, int layer_idx, int T) {
    put_lock_layer_at(z, layer_idx, T, 0, 0, 0u, s->lock.fddt_T);
}

static void put_lock_late_at(OreScribeMetal * z, int T, int fddt_row_off, int x_room,
                             int x_row_off, size_t fddt_buf_off, int fddt_T_slot) {
    const ore_lock *      lk = z->m->lock;
    const ore_lock_late * lt = &lk->late;
    const uint32_t        W  = (uint32_t) lk->model_width;
    const uint32_t        H  = (uint32_t) lk->late_hidden;
    const uint32_t        raw_fT = (uint32_t) fddt_T_slot;
    const uint32_t        base_r = (raw_fT > 0u && (uint32_t) fddt_row_off < raw_fT) ? (uint32_t) fddt_row_off
                                 : (raw_fT > 0u ? raw_fT - 1u : 0u);
    const uint32_t        fT = (raw_fT > 0u && (uint32_t) fddt_row_off < raw_fT) ? (raw_fT - (uint32_t) fddt_row_off)
                             : (raw_fT > 0u ? 1u : 0u);
    const size_t          f_off = z->room_off[ROOM_LOCK_FDDT] + fddt_buf_off + (size_t) base_r * 4u * sizeof(float);
    const size_t          x_rel = (size_t) x_row_off * (size_t) W * sizeof(float);
    const size_t          x_off = z->room_off[x_room] + x_rel;
    const uint32_t        st = (uint32_t) lk->late_fddt_stride;
    const uint32_t        fl = lk->fddt_is_f16 ? 2u : 0u;

    put_ln_buf_at(z, (W == (uint32_t) z->m->w_width) ? z->lock_ln_fast_late : nil, x_room, x_rel, T, W,
                  z->lock_weights, lock_at(z, lt->in_norm_w), lock_at(z, lt->in_norm_b));

    if (lk->frame_tensor_type == ORE_T_Q8_0 && lk->fddt_is_f16 && (W & 63u) == 0u && (H & 63u) == 0u) {
        lock_params pli = { (uint32_t) T, H, W, fT, st, fl };
        [z->enc setComputePipelineState:z->lock_step[LSTEP_LATE_IN_Q80]];
        [z->enc setBuffer:z->room[ROOM_N] offset:z->room_off[ROOM_N] atIndex:0];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->mlp_in_wy.data) atIndex:1];
        [z->enc setBuffer:z->room[ROOM_LOCK_ZH] offset:z->room_off[ROOM_LOCK_ZH] atIndex:2];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_late_mlp_off * sizeof(float) atIndex:3];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->mlp_in_wf) atIndex:4];
        [z->enc setBuffer:z->room[ROOM_LOCK_FDDT] offset:f_off atIndex:5];
        [z->enc setBytes:&pli length:sizeof(pli) atIndex:6];
        [z->enc dispatchThreadgroups:MTLSizeMake((H + 31u) / 32u, ((NSUInteger) T + 31u) / 32u, 1)
               threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];

        const int      use64 = (T > 80);
        const uint32_t ubm   = use64 ? 64u : 32u;
        lock_params pu = { (uint32_t) T, W, H, fT, st, fl };
        [z->enc setComputePipelineState:z->lock_step[use64 ? LSTEP_UP_M64N32 : LSTEP_UP_BN32]];
        [z->enc setBuffer:z->room[ROOM_LOCK_ZH] offset:z->room_off[ROOM_LOCK_ZH] atIndex:0];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->mlp_out_w.data) atIndex:1];
        [z->enc setBuffer:z->room[x_room] offset:x_off atIndex:2];
        [z->enc setBuffer:z->room[x_room] offset:x_off atIndex:3];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_late_g_off * sizeof(float) atIndex:4];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_late_b_off * sizeof(float) atIndex:5];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->spk_fddt_w) atIndex:6];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->spk_fddt_b) atIndex:7];
        [z->enc setBuffer:z->room[ROOM_LOCK_FDDT] offset:f_off atIndex:8];
        [z->enc setBytes:&pu length:sizeof(pu) atIndex:9];
        [z->enc dispatchThreadgroups:MTLSizeMake((W + 31u) / 32u, ((NSUInteger) T + ubm - 1u) / ubm, 1)
               threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
        return;
    }

    product_lock(z, &lt->mlp_in_wy, ROOM_N, T, ROOM_LOCK_Z);

    lock_params pla = { (uint32_t) T, H, W, fT, st, fl };
    [z->enc setComputePipelineState:z->lock_step[LSTEP_LATE_ACT]];
    [z->enc setBuffer:z->room[ROOM_LOCK_Z] offset:z->room_off[ROOM_LOCK_Z] atIndex:0];
    [z->enc setBuffer:z->room[ROOM_LOCK_ZH] offset:z->room_off[ROOM_LOCK_ZH] atIndex:1];
    [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_late_mlp_off * sizeof(float) atIndex:2];
    [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->mlp_in_wf) atIndex:3];
    [z->enc setBuffer:z->room[ROOM_LOCK_FDDT] offset:f_off atIndex:4];
    [z->enc setBytes:&pla length:sizeof(pla) atIndex:5];
    over_lock_grid(z, H / 4u, T);

    if (lk->frame_tensor_type == ORE_T_Q8_0 && lk->fddt_is_f16) {
        lock_params pu = { (uint32_t) T, W, H, fT, st, fl };
        [z->enc setComputePipelineState:z->lock_step[LSTEP_UP_Q80]];
        [z->enc setBuffer:z->room[ROOM_LOCK_ZH] offset:z->room_off[ROOM_LOCK_ZH] atIndex:0];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->mlp_out_w.data) atIndex:1];
        [z->enc setBuffer:z->room[x_room] offset:x_off atIndex:2];
        [z->enc setBuffer:z->room[x_room] offset:x_off atIndex:3];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_late_g_off * sizeof(float) atIndex:4];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_late_b_off * sizeof(float) atIndex:5];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->spk_fddt_w) atIndex:6];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->spk_fddt_b) atIndex:7];
        [z->enc setBuffer:z->room[ROOM_LOCK_FDDT] offset:f_off atIndex:8];
        [z->enc setBytes:&pu length:sizeof(pu) atIndex:9];
        [z->enc dispatchThreadgroups:MTLSizeMake((W + 63u) / 64u, ((NSUInteger) T + 31u) / 32u, 1)
               threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
    } else {
        product_lock(z, &lt->mlp_out_w, ROOM_LOCK_ZH, T, ROOM_G);
        lock_params pa = { (uint32_t) T, W, H, fT, st, fl };
        [z->enc setComputePipelineState:z->lock_step[LSTEP_APPLY]];
        [z->enc setBuffer:z->room[x_room] offset:x_off atIndex:0];
        [z->enc setBuffer:z->room[x_room] offset:x_off atIndex:1];
        [z->enc setBuffer:z->room[ROOM_G] offset:z->room_off[ROOM_G] atIndex:2];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_late_g_off * sizeof(float) atIndex:3];
        [z->enc setBuffer:z->room[ROOM_LOCK_FOLDED] offset:lk->folded_late_b_off * sizeof(float) atIndex:4];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->spk_fddt_w) atIndex:5];
        [z->enc setBuffer:z->lock_weights offset:lock_at(z, lt->spk_fddt_b) atIndex:6];
        [z->enc setBuffer:z->room[ROOM_LOCK_FDDT] offset:f_off atIndex:7];
        [z->enc setBytes:&pa length:sizeof(pa) atIndex:8];
        over_lock_grid(z, W / 4u, T);
    }
}

static void put_lock_late(OreScribeMetal * z, const ore_scribe * s, int T) {
    put_lock_late_at(z, T, 0, ROOM_SOUND, 0, 0u, s->lock.fddt_T);
}

static void put_norm(OreScribeMetal * z, const step_params * p, const float * norm) {
    step(z, STEP_NORM, p, ROOM_X, ROOM_N, -1, norm);
    over_rows(z, (int) p->T, 1);
}

static int ensure_addon_metal(OreScribeMetal * z, int max_rows, int need_dec_z) {
    const ore_addon * ad = z->m->addon;
    if (!ad) return 0;
    if (!z->lora_down || !z->lora_up) {
        NSError * err = nil;
        if (!z->lora_down) {
            id<MTLFunction> f = [z->library newFunctionWithName:@"ore_lora_down_multi"];
            if (f) z->lora_down = [z->device newComputePipelineStateWithFunction:f error:&err];
        }
        if (!z->lora_up) {
            id<MTLFunction> f = [z->library newFunctionWithName:@"ore_lora_up_multi"];
            if (f) z->lora_up = [z->device newComputePipelineStateWithFunction:f error:&err];
        }
        if (!z->lora_down || !z->lora_up) return 0;
    }
    if (!z->addon_weights || z->addon_gen != z->m->addon_gen) {
        z->addon_weights = [z->device newBufferWithBytes:ad->base length:ad->size options:MTLResourceStorageModeShared];
        if (!z->addon_weights) return 0;
        for (int i = 0; i < z->m->n_layers; ++i) {
            if (ore_addon_enc(ad, i, ORE_ADDON_ENC_FF1_UP) &&
                !compile_product(z, &z->m->layers[i].ff1.gate, OUT_HALF, false)) {
                return 0;
            }
            if (ore_addon_enc(ad, i, ORE_ADDON_ENC_FF2_UP) &&
                !compile_product(z, &z->m->layers[i].ff2.gate, OUT_HALF, false)) {
                return 0;
            }
        }
        if (z->can_dec) {
            for (int i = 0; i < z->m->n_writers; ++i) {
                if (ore_addon_dec(ad, i, ORE_ADDON_DEC_FF_GATE) &&
                    !compile_product(z, &z->m->writers[i].ff.gate, OUT_HALF, false)) {
                    return 0;
                }
            }
        }
        z->addon_gen = z->m->addon_gen;
    }
    if (max_rows > 0) {
        const size_t z_bytes = 3u * (size_t) max_rows * (size_t) ad->max_rank * sizeof(float);
        if (!make_room(z, ROOM_ADDON_Z, z_bytes, MTLResourceStorageModePrivate)) return 0;
    }
    if (need_dec_z) {
        const size_t dz_bytes = 3u * (size_t) SCRIBE_GPU_AT_ONCE * (size_t) ad->max_rank * sizeof(float);
        if (!z->dec_addon_z || dz_bytes > z->dec_addon_z_bytes) {
            z->dec_addon_z       = nil;
            z->dec_addon_z       = [z->device newBufferWithLength:dz_bytes options:MTLResourceStorageModePrivate];
            z->dec_addon_z_bytes = z->dec_addon_z ? dz_bytes : 0;
            if (!z->dec_addon_z) return 0;
        }
    }
    return 1;
}

static void put_lora_multi(OreScribeMetal * z, id<MTLBuffer> z_buf, size_t z_buf_off,
                           id<MTLBuffer> x_buf, size_t x_off, int x_is_f32, int M,
                           const ore_addon_entry * const * entries, int n_cand,
                           id<MTLBuffer> const * y_bufs, const size_t * y_offs,
                           const uint32_t * epis, const float * scale_muls) {
    const ore_addon_entry * act[3];
    id<MTLBuffer>           yb[3];
    size_t                  yo[3];
    uint32_t                ep[3];
    float                   sm[3];
    int                     cnt = 0;
    for (int i = 0; i < n_cand && cnt < 3; ++i) {
        if (!entries[i]) continue;
        act[cnt] = entries[i];
        yb[cnt]  = y_bufs[i];
        yo[cnt]  = y_offs[i];
        ep[cnt]  = epis[i];
        sm[cnt]  = scale_muls[i];
        ++cnt;
    }
    if (cnt == 0) return;

    ore_lora_down_params dp;
    ore_lora_up_params   up;
    memset(&dp, 0, sizeof(dp));
    memset(&up, 0, sizeof(up));
    dp.M         = (uint32_t) M;
    dp.K         = act[0]->in_dim;
    dp.n_targets = (uint32_t) cnt;
    dp.x_is_f32  = (uint32_t) (x_is_f32 != 0);
    up.M         = (uint32_t) M;
    up.n_targets = (uint32_t) cnt;

    uint32_t total_r = 0u, max_n = 0u, z_cur = 0u;
    for (int i = 0; i < cnt; ++i) {
        dp.rank[i]  = act[i]->rank;
        dp.a_off[i] = (uint64_t) (act[i]->a_byte_off / 2u);
        dp.z_off[i] = z_cur;
        up.N[i]     = act[i]->out_dim;
        up.rank[i]  = act[i]->rank;
        up.epi[i]   = ep[i];
        up.scale[i] = act[i]->scale * sm[i];
        up.b_off[i] = (uint64_t) (act[i]->b_byte_off / 2u);
        up.z_off[i] = z_cur;
        total_r += act[i]->rank;
        if (act[i]->out_dim > max_n) max_n = act[i]->out_dim;
        z_cur += (uint32_t) M * act[i]->rank;
    }

    [z->enc setComputePipelineState:z->lora_down];
    [z->enc setBuffer:x_buf offset:x_off atIndex:0];
    [z->enc setBuffer:x_buf offset:x_off atIndex:1];
    [z->enc setBuffer:z->addon_weights offset:0 atIndex:2];
    [z->enc setBuffer:z_buf offset:z_buf_off atIndex:3];
    [z->enc setBytes:&dp length:sizeof(dp) atIndex:4];
    [z->enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) total_r + 63u) / 64u, ((NSUInteger) M + 31u) / 32u, 1)
           threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];

    [z->enc setComputePipelineState:z->lora_up];
    [z->enc setBuffer:z_buf offset:z_buf_off atIndex:0];
    [z->enc setBuffer:z->addon_weights offset:0 atIndex:1];
    [z->enc setBuffer:yb[0] offset:yo[0] atIndex:2];
    [z->enc setBuffer:yb[0] offset:yo[0] atIndex:3];
    [z->enc setBuffer:(cnt > 1 ? yb[1] : yb[0]) offset:(cnt > 1 ? yo[1] : yo[0]) atIndex:4];
    [z->enc setBuffer:(cnt > 1 ? yb[1] : yb[0]) offset:(cnt > 1 ? yo[1] : yo[0]) atIndex:5];
    [z->enc setBuffer:(cnt > 2 ? yb[2] : yb[0]) offset:(cnt > 2 ? yo[2] : yo[0]) atIndex:6];
    [z->enc setBuffer:(cnt > 2 ? yb[2] : yb[0]) offset:(cnt > 2 ? yo[2] : yo[0]) atIndex:7];
    [z->enc setBytes:&up length:sizeof(up) atIndex:8];
    [z->enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) max_n + 63u) / 64u, ((NSUInteger) M + 31u) / 32u,
                                             (NSUInteger) cnt)
           threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
}

static void put_forward(OreScribeMetal * z, const step_params * p, const scribe_ff * f, int layer, int is_ff2,
                        const ore_addon * ad) {
    const int               T  = (int) p->T;
    const ore_addon_entry * ag = ore_addon_enc(ad, layer, is_ff2 ? ORE_ADDON_ENC_FF2_UP : ORE_ADDON_ENC_FF1_UP);
    const ore_addon_entry * au = ore_addon_enc(ad, layer, is_ff2 ? ORE_ADDON_ENC_FF2_UP2 : ORE_ADDON_ENC_FF1_UP2);
    const ore_addon_entry * dn = ore_addon_enc(ad, layer, is_ff2 ? ORE_ADDON_ENC_FF2_DOWN : ORE_ADDON_ENC_FF1_DOWN);
    step_params             q  = *p;
    q.d                        = (uint32_t) f->wide;
    put_norm(z, p, f->norm);
    if (!ag && !au && f->gate.w.type == ORE_T_Q3_K && f->up.w.type == ORE_T_Q3_K &&
        put_pair_q3k(z, f->gate.w.data, f->up.w.data, f->gate.b, f->up.b,
                     ROOM_N, ROOM_G, T, f->wide, (int) f->gate.w.dims[0], 0u, 0u)) {
        product(z, &f->down, ROOM_G, false, T, ROOM_X, OUT_ADD_HALF_OF);
        if (dn) {
            id<MTLBuffer>  yb[1] = { z->room[ROOM_X] };
            const size_t   yo[1] = { z->room_off[ROOM_X] };
            const uint32_t ep[1] = { ORE_LORA_EPI_ADD_F32 };
            const float    sm[1] = { 0.5f };
            put_lora_multi(z, z->room[ROOM_ADDON_Z], z->room_off[ROOM_ADDON_Z], z->room[ROOM_G], z->room_off[ROOM_G],
                           0, T, &dn, 1, yb, yo, ep, sm);
        }
        return;
    }
    product(z, &f->gate, ROOM_N, false, T, ROOM_G, ag ? OUT_HALF : OUT_SILU_HALF);
    product(z, &f->up, ROOM_N, false, T, ROOM_U, OUT_HALF);
    if (ag || au) {
        const ore_addon_entry * es[2] = { ag, au };
        id<MTLBuffer>           yb[2] = { z->room[ROOM_G], z->room[ROOM_U] };
        const size_t            yo[2] = { z->room_off[ROOM_G], z->room_off[ROOM_U] };
        const uint32_t          ep[2] = { ORE_LORA_EPI_ADD_SILU_HALF, ORE_LORA_EPI_ADD_HALF };
        const float             sm[2] = { 1.0f, 1.0f };
        put_lora_multi(z, z->room[ROOM_ADDON_Z], z->room_off[ROOM_ADDON_Z], z->room[ROOM_N], z->room_off[ROOM_N], 0,
                       T, es, 2, yb, yo, ep, sm);
    }
    step(z, STEP_GATE, &q, ROOM_G, ROOM_U, -1, NULL);
    over_grid(z, f->wide, T);
    product(z, &f->down, ROOM_G, false, T, ROOM_X, OUT_ADD_HALF_OF);
    if (dn) {
        id<MTLBuffer>  yb[1] = { z->room[ROOM_X] };
        const size_t   yo[1] = { z->room_off[ROOM_X] };
        const uint32_t ep[1] = { ORE_LORA_EPI_ADD_F32 };
        const float    sm[1] = { 0.5f };
        put_lora_multi(z, z->room[ROOM_ADDON_Z], z->room_off[ROOM_ADDON_Z], z->room[ROOM_G], z->room_off[ROOM_G], 0,
                       T, &dn, 1, yb, yo, ep, sm);
    }
}

static void put_layer(OreScribeMetal * z, const step_params * p, int number, const ore_addon * ad) {
    const ore_scribe_model * m = z->m;
    const scribe_layer *     l = &m->layers[number];
    const int                T = (int) p->T;
    put_forward(z, p, &l->ff1, number, 0, ad);

    put_norm(z, p, l->att_norm);
    const int qk = kind_of(l->q.w.type);
    if (l->q.w.type == l->k.w.type && l->q.w.type == l->v.w.type && z->qkv_pso[qk]) {
        const uint32_t K = (uint32_t) l->q.w.dims[0], N = (uint32_t) l->q.w.dims[1];
        id<MTLComputePipelineState> qpso = z->qkv_pso[qk];
        uint32_t bm = 32u, bn = 64u, thr = 128u;
        if (qk == KIND_Q3K && (K & 255u) == 0u && T > 16) {
            if (T > 80 && z->qkv_q3k_m64n32_hdb) {
                qpso = z->qkv_q3k_m64n32_hdb; bm = 64u; bn = 32u; thr = 128u;
            } else if (z->qkv_q3k_m32n32_hdb) {
                qpso = z->qkv_q3k_m32n32_hdb; bm = 32u; bn = 32u; thr = 128u;
            }
        }
        const uint32_t ntiles = (N + bn - 1u) / bn;
        product_params qp     = { (uint32_t) T, N, K, N, ntiles };
        [z->enc setComputePipelineState:qpso];
        [z->enc setBuffer:z->room[ROOM_N] offset:z->room_off[ROOM_N] atIndex:0];
        [z->enc setBuffer:z->weights offset:at(z, l->q.w.data) atIndex:1];
        [z->enc setBuffer:z->weights offset:at(z, l->k.w.data) atIndex:2];
        [z->enc setBuffer:z->weights offset:at(z, l->v.w.data) atIndex:3];
        [z->enc setBuffer:z->room[ROOM_G] offset:z->room_off[ROOM_G] atIndex:4];
        [z->enc setBuffer:z->room[ROOM_U] offset:z->room_off[ROOM_U] atIndex:5];
        [z->enc setBuffer:z->room[ROOM_V] offset:z->room_off[ROOM_V] atIndex:6];
        [z->enc setBytes:&qp length:sizeof(qp) atIndex:7];
        [z->enc dispatchThreadgroups:MTLSizeMake(3u * ntiles, ((NSUInteger) T + bm - 1u) / bm, 1)
               threadsPerThreadgroup:MTLSizeMake(thr, 1, 1)];
    } else {
        product(z, &l->q, ROOM_N, false, T, ROOM_G, OUT_HALF);
        product(z, &l->k, ROOM_N, false, T, ROOM_U, OUT_HALF);
        product(z, &l->v, ROOM_N, false, T, ROOM_V, OUT_HALF);
    }
    if (ad) {
        const ore_addon_entry * es[3] = {
            ore_addon_enc(ad, number, ORE_ADDON_ENC_ATT_Q),
            ore_addon_enc(ad, number, ORE_ADDON_ENC_ATT_K),
            ore_addon_enc(ad, number, ORE_ADDON_ENC_ATT_V),
        };
        if (es[0] || es[1] || es[2]) {
            id<MTLBuffer>  yb[3] = { z->room[ROOM_G], z->room[ROOM_U], z->room[ROOM_V] };
            const size_t   yo[3] = { z->room_off[ROOM_G], z->room_off[ROOM_U], z->room_off[ROOM_V] };
            const uint32_t ep[3] = { ORE_LORA_EPI_ADD_HALF, ORE_LORA_EPI_ADD_HALF, ORE_LORA_EPI_ADD_HALF };
            const float    sm[3] = { 1.0f, 1.0f, 1.0f };
            put_lora_multi(z, z->room[ROOM_ADDON_Z], z->room_off[ROOM_ADDON_Z], z->room[ROOM_N], z->room_off[ROOM_N],
                           0, T, es, 3, yb, yo, ep, sm);
        }
    }
    step(z, STEP_TURN, p, ROOM_G, ROOM_TURN, -1, l->q_norm);
    over_rows(z, m->heads, T);
    step(z, STEP_TURN, p, ROOM_U, ROOM_TURN, -1, l->k_norm);
    over_rows(z, m->heads, T);
    if (z->attend_tiled && T >= 32) {
        [z->enc setComputePipelineState:z->attend_tiled];
        [z->enc setBuffer:z->room[ROOM_G] offset:z->room_off[ROOM_G] atIndex:0];
        [z->enc setBuffer:z->room[ROOM_U] offset:z->room_off[ROOM_U] atIndex:1];
        [z->enc setBuffer:z->room[ROOM_V] offset:z->room_off[ROOM_V] atIndex:2];
        [z->enc setBytes:p length:sizeof(*p) atIndex:3];
        [z->enc setBuffer:z->room[ROOM_N] offset:z->room_off[ROOM_N] atIndex:4];
        [z->enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) T + 7u) / 8u, (NSUInteger) m->heads, 1)
               threadsPerThreadgroup:MTLSizeMake(32, 8, 1)];
    } else {
        step(z, STEP_ATTEND, p, ROOM_G, ROOM_U, ROOM_V, NULL);
        [z->enc setBuffer:z->room[ROOM_N] offset:z->room_off[ROOM_N] atIndex:4];
        [z->enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) T + 3) / 4, (NSUInteger) m->heads, 1)
               threadsPerThreadgroup:MTLSizeMake(32, 4, 1)];
    }
    product(z, &l->att_out, ROOM_N, false, T, ROOM_X, OUT_ADD);
    if (ad) {
        const ore_addon_entry * ao = ore_addon_enc(ad, number, ORE_ADDON_ENC_ATT_OUT);
        if (ao) {
            id<MTLBuffer>  yb[1] = { z->room[ROOM_X] };
            const size_t   yo[1] = { z->room_off[ROOM_X] };
            const uint32_t ep[1] = { ORE_LORA_EPI_ADD_F32 };
            const float    sm[1] = { 1.0f };
            put_lora_multi(z, z->room[ROOM_ADDON_Z], z->room_off[ROOM_ADDON_Z], z->room[ROOM_N], z->room_off[ROOM_N],
                           0, T, &ao, 1, yb, yo, ep, sm);
        }
    }

    put_norm(z, p, l->conv_norm);
    const ore_addon_entry * aci = ore_addon_enc(ad, number, ORE_ADDON_ENC_CONV_IN);
    const ore_addon_entry * aco = ore_addon_enc(ad, number, ORE_ADDON_ENC_CONV_OUT);
    if (!aci && l->conv_in.w.type == ORE_T_Q3_K &&
        put_pair_q3k(z, l->conv_in.w.data, l->conv_in.w.data, l->conv_in.b, l->conv_in.b,
                     ROOM_N, ROOM_G, T, m->width, (int) l->conv_in.w.dims[0], 1u, (uint32_t) m->width)) {
        step(z, STEP_CONVOLVE, p, ROOM_G, ROOM_U, -1, NULL);
    } else {
        product(z, &l->conv_in, ROOM_N, false, T, ROOM_G, OUT_HALF);
        if (aci) {
            id<MTLBuffer>  yb[1] = { z->room[ROOM_G] };
            const size_t   yo[1] = { z->room_off[ROOM_G] };
            const uint32_t ep[1] = { ORE_LORA_EPI_ADD_HALF };
            const float    sm[1] = { 1.0f };
            put_lora_multi(z, z->room[ROOM_ADDON_Z], z->room_off[ROOM_ADDON_Z], z->room[ROOM_N], z->room_off[ROOM_N],
                           0, T, &aci, 1, yb, yo, ep, sm);
        }
        step(z, STEP_OPEN, p, ROOM_G, ROOM_N, -1, NULL);
        over_grid(z, m->width, T);
        step(z, STEP_CONVOLVE, p, ROOM_N, ROOM_U, -1, NULL);
    }
    [z->enc setBuffer:z->own offset:(size_t) number * own_floats(m) * sizeof(float) atIndex:4];
    over_grid(z, m->width, T);
    product(z, &l->conv_out, ROOM_U, false, T, ROOM_X, OUT_ADD);
    if (aco) {
        id<MTLBuffer>  yb[1] = { z->room[ROOM_X] };
        const size_t   yo[1] = { z->room_off[ROOM_X] };
        const uint32_t ep[1] = { ORE_LORA_EPI_ADD_F32 };
        const float    sm[1] = { 1.0f };
        put_lora_multi(z, z->room[ROOM_ADDON_Z], z->room_off[ROOM_ADDON_Z], z->room[ROOM_U], z->room_off[ROOM_U],
                       0, T, &aco, 1, yb, yo, ep, sm);
    }

    put_forward(z, p, &l->ff2, number, 1, ad);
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
        const double poll_ms = s->abort_fn ? 2.0 : 20.0;
        const int64_t ns = (int64_t) (ORE_MIN(left, poll_ms) * NSEC_PER_MSEC);
        if (!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, ns))) return 1;
    }
}

static void put_subsampling_range_at(OreScribeMetal * z, id<MTLBuffer> s0, size_t sub_a_off, id<MTLBuffer> s1,
                                     int T_mel, int n_samples, int T, int start_t, int x_row_off) {
    const ore_scribe_model * m = z->m;
    const int L = n_samples / 160, T1 = (L + 1) / 2, T2 = (T1 + 1) / 2;
    const int C = m->ch, d = m->width;
    enum { SUB_STRIP = 64 };
    for (int t0 = start_t; t0 < T; t0 += SUB_STRIP) {
        const int t1  = ORE_MIN(T, t0 + SUB_STRIP);
        const int n3  = t1 - t0;
        const int lo2 = ORE_MAX(0, 2 * t0 - 1), hi2 = ORE_MIN(T2, 2 * t1), n2 = hi2 - lo2;
        const int lo1 = ORE_MAX(0, 2 * lo2 - 1), hi1 = ORE_MIN(T1, 2 * hi2), n1 = hi1 - lo1;

        pre_conv0_params p0 = { (uint32_t) T_mel, 128u, (uint32_t) n1, 64u, (uint32_t) L, (uint32_t) C, (uint32_t) lo1 };
        [z->enc setComputePipelineState:z->pre_conv0];
        [z->enc setBuffer:z->mel_buf offset:0 atIndex:0];
        [z->enc setBuffer:z->weights offset:at(z, m->c1_w) atIndex:1];
        [z->enc setBuffer:z->weights offset:at(z, m->c1_b) atIndex:2];
        [z->enc setBuffer:s0         offset:sub_a_off atIndex:3];
        [z->enc setBytes:&p0 length:sizeof(p0) atIndex:4];
        [z->enc dispatchThreadgroups:MTLSizeMake(64u, (NSUInteger) n1, 1) threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

        pre_dw_params p2 = { (uint32_t) T1, 64u, (uint32_t) n2, 32u, (uint32_t) T2, (uint32_t) C, (uint32_t) lo2, (uint32_t) lo1 };
        [z->enc setComputePipelineState:z->pre_dw];
        [z->enc setBuffer:s0         offset:sub_a_off atIndex:0];
        [z->enc setBuffer:z->own     offset:z->own_dw[0] atIndex:1];
        [z->enc setBuffer:z->weights offset:at(z, m->dw_b[0]) atIndex:2];
        [z->enc setBuffer:s1         offset:0 atIndex:3];
        [z->enc setBytes:&p2 length:sizeof(p2) atIndex:4];
        [z->enc dispatchThreadgroups:MTLSizeMake(32u, (NSUInteger) n2, 1) threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

        {
            const uint32_t M = (uint32_t) (n2 * 32), N = (uint32_t) C, K = (uint32_t) C;
            product_params gp = { M, N, K, N, 1u };
            [z->enc setComputePipelineState:z->product[KIND_F32][OUT_SILU_BIAS_H][false]];
            [z->enc setBuffer:s1         offset:0 atIndex:0];
            [z->enc setBuffer:s1         offset:0 atIndex:6];
            [z->enc setBuffer:z->weights offset:at(z, m->pw_w[0]) atIndex:1];
            [z->enc setBuffer:s0         offset:sub_a_off atIndex:2];
            [z->enc setBuffer:s0         offset:sub_a_off atIndex:3];
            [z->enc setBuffer:z->weights offset:at(z, m->pw_b[0]) atIndex:4];
            [z->enc setBytes:&gp length:sizeof(gp) atIndex:5];
            [z->enc dispatchThreadgroups:MTLSizeMake((N + 63u) / 64u, (M + 31u) / 32u, 1) threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
        }

        pre_dw_params p5 = { (uint32_t) T2, 32u, (uint32_t) n3, 16u, (uint32_t) T, (uint32_t) C, (uint32_t) t0, (uint32_t) lo2 };
        [z->enc setComputePipelineState:z->pre_dw];
        [z->enc setBuffer:s0         offset:sub_a_off atIndex:0];
        [z->enc setBuffer:z->own     offset:z->own_dw[1] atIndex:1];
        [z->enc setBuffer:z->weights offset:at(z, m->dw_b[1]) atIndex:2];
        [z->enc setBuffer:s1         offset:0 atIndex:3];
        [z->enc setBytes:&p5 length:sizeof(p5) atIndex:4];
        [z->enc dispatchThreadgroups:MTLSizeMake(16u, (NSUInteger) n3, 1) threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

        {
            const uint32_t M = (uint32_t) (n3 * 16), N = (uint32_t) C, K = (uint32_t) C;
            product_params gp = { M, N, K, (uint32_t) (C * 16), 16u };
            [z->enc setComputePipelineState:z->product[KIND_F32][OUT_SILU_FLAT_H][false]];
            [z->enc setBuffer:s1         offset:0 atIndex:0];
            [z->enc setBuffer:s1         offset:0 atIndex:6];
            [z->enc setBuffer:z->weights offset:at(z, m->pw_w[1]) atIndex:1];
            [z->enc setBuffer:s0         offset:sub_a_off atIndex:2];
            [z->enc setBuffer:s0         offset:sub_a_off atIndex:3];
            [z->enc setBuffer:z->weights offset:at(z, m->pw_b[1]) atIndex:4];
            [z->enc setBytes:&gp length:sizeof(gp) atIndex:5];
            [z->enc dispatchThreadgroups:MTLSizeMake((N + 63u) / 64u, (M + 31u) / 32u, 1) threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
        }

        {
            const scribe_lin * l = &m->front_out;
            const uint32_t M = (uint32_t) n3, N = (uint32_t) d, K = (uint32_t) l->w.dims[0];
            product_params gp = { M, N, K, N, l->b ? 1u : 0u };
            const size_t x_off = z->room_off[ROOM_X] + (size_t) (x_row_off + (t0 - start_t)) * (size_t) d * sizeof(float);
            [z->enc setComputePipelineState:z->product[kind_of(l->w.type)][front_out(m)][false]];
            [z->enc setBuffer:s0         offset:sub_a_off atIndex:0];
            [z->enc setBuffer:s0         offset:sub_a_off atIndex:6];
            [z->enc setBuffer:z->weights offset:at(z, l->w.data) atIndex:1];
            [z->enc setBuffer:z->room[ROOM_X] offset:x_off atIndex:2];
            [z->enc setBuffer:z->room[ROOM_X] offset:x_off atIndex:3];
            [z->enc setBuffer:z->weights offset:l->b ? at(z, l->b) : 0 atIndex:4];
            [z->enc setBytes:&gp length:sizeof(gp) atIndex:5];
            [z->enc dispatchThreadgroups:MTLSizeMake((N + 63u) / 64u, (M + 31u) / 32u, 1) threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
        }
    }
}

static void put_subsampling(OreScribeMetal * z, id<MTLBuffer> s0, size_t sub_a_off, id<MTLBuffer> s1,
                            int T_mel, int n_samples, int T) {
    put_subsampling_range_at(z, s0, sub_a_off, s1, T_mel, n_samples, T, 0, 0);
}

static void dec_gemm(OreScribeMetal * z, const ore_tensor * w, const float * b, id<MTLBuffer> xbuf, size_t xoff,
                     bool float_in, int rows, id<MTLBuffer> ybuf, size_t yoff, uint32_t out) {
    const uint32_t K = (uint32_t) w->dims[0], N = (uint32_t) w->dims[1];
    product_params p = { (uint32_t) rows, N, K, N, b ? 1u : 0u };
    const int kind   = kind_of(w->type);
    const int thin   = (rows <= SCRIBE_GPU_AT_ONCE && (K & 63u) == 0u && (N & 15u) == 0u &&
                        z->product_thin[kind][out][float_in] != nil);
    [z->enc setComputePipelineState:thin ? z->product_thin[kind][out][float_in] : z->product[kind][out][float_in]];
    [z->enc setBuffer:xbuf offset:xoff atIndex:0];
    [z->enc setBuffer:xbuf offset:xoff atIndex:6];
    [z->enc setBuffer:z->weights offset:at(z, w->data) atIndex:1];
    [z->enc setBuffer:ybuf offset:yoff atIndex:2];
    [z->enc setBuffer:ybuf offset:yoff atIndex:3];
    [z->enc setBuffer:z->weights offset:b ? at(z, b) : 0 atIndex:4];
    [z->enc setBytes:&p length:sizeof(p) atIndex:5];
    [z->enc dispatchThreadgroups:MTLSizeMake(thin ? (N + 15u) / 16u : (N + 63u) / 64u, ((NSUInteger) rows + 31u) / 32u, 1)
           threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
}

static int ensure_dec_cross_slot(OreScribeMetal * z, int slot, int T) {
    const ore_scribe_model * m = z->m;
    const size_t wa = (size_t) m->w_heads * (size_t) m->w_head;
    const size_t lb = align256((size_t) T * wa * sizeof(uint16_t));
    const size_t need = 2u * (size_t) m->n_writers * lb;
    z->cross_layer_bytes_slot[slot] = lb;
    z->cross_v_off_slot[slot]       = (size_t) m->n_writers * lb;
    if (need > z->dec_cross_bytes_slot[slot] || !z->dec_cross_slot[slot]) {
        z->dec_cross_slot[slot]       = nil;
        z->dec_cross_slot[slot]       = [z->device newBufferWithLength:need options:MTLResourceStorageModePrivate];
        z->dec_cross_bytes_slot[slot] = z->dec_cross_slot[slot] ? need : 0;
        if (!z->dec_cross_slot[slot]) return 0;
    }
    if (slot == 0) {
        z->dec_cross         = z->dec_cross_slot[0];
        z->dec_cross_bytes   = z->dec_cross_bytes_slot[0];
        z->cross_layer_bytes = z->cross_layer_bytes_slot[0];
        z->cross_v_off       = z->cross_v_off_slot[0];
    }
    return 1;
}

static int ensure_dec_cross(OreScribeMetal * z, int T) {
    return ensure_dec_cross_slot(z, 0, T);
}

void ore_scribe_metal_select_cross_slot(ore_scribe_metal * h, int slot) {
    if (!h || slot < 0 || slot >= ORE_SCRIBE_AHEAD_SLOTS) return;
    OreScribeMetal * z     = (__bridge OreScribeMetal *) h;
    z->dec_cross           = z->dec_cross_slot[slot];
    z->dec_cross_bytes     = z->dec_cross_bytes_slot[slot];
    z->cross_layer_bytes   = z->cross_layer_bytes_slot[slot];
    z->cross_v_off         = z->cross_v_off_slot[slot];
    z->dec_T               = z->dec_T_slot[slot];
    z->dec_cross_addon_key = z->dec_cross_addon_key_slot[slot];
}

static int ensure_dec_state(OreScribeMetal * z) {
    const ore_scribe_model * m = z->m;
    const size_t B = SCRIBE_GPU_AT_ONCE, F = sizeof(float), H = sizeof(uint16_t);
    const size_t d = (size_t) m->w_width, wa = (size_t) m->w_heads * (size_t) m->w_head;
    const size_t wkv = (size_t) m->w_kv * (size_t) m->w_head;
    size_t wide = ORE_MAX(d, wa);
    for (int i = 0; i < m->n_writers; ++i) wide = ORE_MAX(wide, (size_t) m->writers[i].ff.wide);

    const size_t slb = align256((size_t) m->longest * wkv * H);
    size_t off = 2u * (size_t) m->n_writers * slb;
    z->self_layer_bytes = slb;
    z->dec_self_v_off   = (size_t) m->n_writers * slb;
    z->dec_x_off = off; off = align256(off + B * d * F);
    z->dec_n_off = off; off = align256(off + B * d * H);
    z->dec_g_off = off; off = align256(off + B * ORE_MAX(wide, wa) * H);
    z->dec_u_off = off; off = align256(off + B * ORE_MAX(wide, wkv) * H);
    z->dec_v_off = off; off = align256(off + B * wkv * H);
    z->dec_o_off = off; off = align256(off + B * wa * H);
    if (!z->dec_state || off > z->dec_state_bytes) {
        z->dec_state       = nil;
        z->dec_state       = [z->device newBufferWithLength:off options:MTLResourceStorageModePrivate];
        z->dec_state_bytes = z->dec_state ? off : 0;
        if (!z->dec_state) return 0;
    }

    size_t io = 0;
    z->dec_ids_off       = io; io = align256(io + B * sizeof(int));
    z->dec_argmax_off    = io; io = align256(io + B * sizeof(int));
    z->dec_turns_off     = io; io = align256(io + B * (size_t) m->w_head * F);
    z->dec_cross_pos_off = io; io = align256(io + 2u * B * (size_t) m->w_heads * F);
    z->dec_scores_off    = io; io = align256(io + B * (size_t) m->n_words * F);
    if (!z->dec_io || io > z->dec_io_bytes) {
        z->dec_io       = nil;
        z->dec_io       = [z->device newBufferWithLength:io options:MTLResourceStorageModeShared];
        z->dec_io_bytes = z->dec_io ? io : 0;
        if (!z->dec_io) return 0;
    }
    return 1;
}

static void put_cross_kv_to(OreScribeMetal * z, int T, size_t sound_byte_off,
                            id<MTLBuffer> dst, size_t lb, size_t v_base_off, const ore_addon * ad) {
    const ore_scribe_model * m = z->m;
    const step_params cp = { (uint32_t) T, (uint32_t) m->w_width, (uint32_t) m->w_heads,
                             (uint32_t) m->w_head, 0u, m->w_eps };
    for (int i = 0; i < m->n_writers; ++i) {
        const scribe_writer * w = &m->writers[i];
        const size_t k_off = (size_t) i * lb;
        const size_t v_off = v_base_off + k_off;
        dec_gemm(z, &w->cross_k.w, NULL, z->room[ROOM_SOUND], z->room_off[ROOM_SOUND] + sound_byte_off, true, T, dst, k_off, OUT_HALF);
        dec_gemm(z, &w->cross_v.w, NULL, z->room[ROOM_SOUND], z->room_off[ROOM_SOUND] + sound_byte_off, true, T, dst, v_off, OUT_HALF);
        if (ad) {
            const ore_addon_entry * es[2] = {
                ore_addon_dec(ad, i, ORE_ADDON_DEC_CROSS_K),
                ore_addon_dec(ad, i, ORE_ADDON_DEC_CROSS_V),
            };
            if (es[0] || es[1]) {
                id<MTLBuffer>  yb[2] = { dst, dst };
                const size_t   yo[2] = { k_off, v_off };
                const uint32_t ep[2] = { ORE_LORA_EPI_ADD_HALF, ORE_LORA_EPI_ADD_HALF };
                const float    sm[2] = { 1.0f, 1.0f };
                put_lora_multi(z, z->room[ROOM_ADDON_Z], z->room_off[ROOM_ADDON_Z], z->room[ROOM_SOUND],
                               z->room_off[ROOM_SOUND] + sound_byte_off, 1, T, es, 2, yb, yo, ep, sm);
            }
        }
        [z->enc setComputePipelineState:z->dec_head_norm];
        [z->enc setBuffer:dst offset:k_off atIndex:0];
        [z->enc setBytes:&cp length:sizeof(cp) atIndex:3];
        [z->enc setBuffer:z->weights offset:at(z, w->cross_k_norm) atIndex:4];
        over_rows(z, m->w_heads, T);
    }
}

static void put_cross_kv(OreScribeMetal * z, int T, const ore_addon * ad) {
    put_cross_kv_to(z, T, 0u, z->dec_cross, z->cross_layer_bytes, z->cross_v_off, ad);
}

static int encode_core(ore_scribe * s, const float * flat, const float * mel, int T_mel, int n_samples, int T,
                       const float ** sound) {
    @autoreleasepool {
        OreScribeMetal *         z = (__bridge OreScribeMetal *) s->metal;
        const ore_scribe_model * m = z->m;
        const int                use_mel   = mel != NULL;
        const int                use_lock  = m->lock != NULL && s->lock.has_owner;
        const int                use_mouth = use_lock && s->mouth != NULL && s->mouth_state.P > 0 && s->mouth_state.any_face;
        const ore_addon *        ad        = (s->addon_enabled && m->addon) ? m->addon : NULL;
        int                      need_mouth_front = 0;
        size_t                   mouth_tmp_need   = 0u;
        ore_metal_scratch        scratch  = { -1, nil, nil };
        size_t                   sub_a_off = 0;
        z->dec_T = 0;
        if (use_lock) {
            if (!ore_lock_ensure_folded(m->lock, m->lock_gen, &s->lock, s->pool)) {
                s->oom = 1;
                return -1;
            }
            if (!ensure_lock_metal(z, s, T, 0)) return -1;
        }
        if (use_mouth) {
            if (!ensure_mouth_metal(z, s, T, &need_mouth_front, &mouth_tmp_need)) return -1;
        }
        if (ad && !ensure_addon_metal(z, T, 0)) return -1;
        if (!make_rooms(z, T, use_mel, T_mel, use_lock, mouth_tmp_need, 0u, &sub_a_off, &scratch)) return -1;
        const int do_cross = z->can_dec && ensure_dec_cross(z, T);
        int ret = 1, poisoned = 0;
        if (use_mel) {
            memcpy([z->mel_buf contents], mel, (size_t) 128 * (size_t) T_mel * sizeof(float));
        } else {
            memcpy([z->room[ROOM_FLAT] contents], flat, (size_t) T * (size_t) m->front_out.w.dims[0] * sizeof(float));
        }
        if (z->turned < T) {
            ore_scribe_make_turns((float *) [z->room[ROOM_TURN] contents], 0, T, m->head, m->turn_base);
            z->turned = T;
        }
        const step_params p = { (uint32_t) T, (uint32_t) m->width, (uint32_t) m->heads, (uint32_t) m->head,
                                (uint32_t) m->n_taps, m->eps };

        enum { AT_ONCE = 4, MAX_PARTS = (SCRIBE_MAX_LAYERS + AT_ONCE - 1) / AT_ONCE };
        id<MTLCommandBuffer> sent[MAX_PARTS] = { nil };
        dispatch_semaphore_t done[MAX_PARTS] = { nil };
        const int            parts = s->abort_fn ? (m->n_layers + AT_ONCE - 1) / AT_ONCE : 1;
        const int            per   = s->abort_fn ? AT_ONCE : m->n_layers;
        double end       = ore_now_ms() + s->patience_ms + 8.0 * T;
        int    submitted = 0, failed = 0, stopped = 0;
        for (int k = 0; k < parts; ++k) {
            const int limit = s->abort_fn ? ORE_MIN(k + 2, parts) : parts;
            for (; !failed && !stopped && submitted < limit; ++submitted) {
                const int                  i   = submitted;
                const id<MTLCommandBuffer> cmd = [z->queue commandBuffer];
                z->enc                         = [cmd computeCommandEncoder];
                if (!z->enc) {
                    failed = 1;
                    break;
                }
                if (i == 0) {
                    if (use_mouth && need_mouth_front) {
                        put_mouth_frontend(z, s, scratch.buf0);
                    }
                    if (use_mel) {
                        put_subsampling(z, scratch.buf0, sub_a_off, scratch.buf1, T_mel, n_samples, T);
                    } else {
                        product(z, &m->front_out, ROOM_FLAT, true, T, ROOM_X, front_out(m));
                    }
                }
                for (int l = i * per; l < ORE_MIN(m->n_layers, (i + 1) * per); ++l) {
                    if (use_lock) put_lock_layer(z, s, l, T);
                    if (use_mouth) put_mouth_place(z, s, l, T, ROOM_X);
                    put_layer(z, &p, l, ad);
                }
                if (i == parts - 1) {
                    put_norm(z, &p, m->end_norm);
                    product(z, &m->to_words, ROOM_N, false, T, ROOM_SOUND, OUT_FLOAT);
                    if (use_lock) put_lock_late(z, s, T);
                    if (use_mouth) put_mouth_place(z, s, m->n_layers, T, ROOM_SOUND);
                    if (do_cross) put_cross_kv(z, T, ad);
                }
                [z->enc endEncoding];
                z->enc = nil;
                const dispatch_semaphore_t signal = dispatch_semaphore_create(0);
                sent[i]                           = cmd;
                done[i]                           = signal;
                [cmd addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
                    (void) buffer;
                    dispatch_semaphore_signal(signal);
                }];
                [cmd commit];
            }
            if (k == submitted) break;
            if (!is_through(s, done[k], &end, &stopped)) {
                poisoned = 1;
                ret      = -1;
                goto done;
            }
            failed |= sent[k].status != MTLCommandBufferStatusCompleted;
        }
        if (failed) { ret = -1; goto done; }
        if (stopped) { ret = 0; goto done; }
        if (use_mouth && need_mouth_front) z->mouth_a_rev = s->mouth_state.state_rev;
        if (do_cross) {
            z->dec_T               = T;
            z->dec_cross_addon_key = ad ? m->addon_gen : 0u;
        }
        *sound = (const float *) [z->room[ROOM_SOUND] contents];
    done:
        for (int i = ROOM_X; i <= ROOM_V; ++i) z->room[i] = nil;
        ore_metal_scratch_release(&scratch, poisoned);
        return ret;
    }
}

static void put_dec_pieces(OreScribeMetal * z, int n, int pos, int first, const ore_addon * ad) {
    const ore_scribe_model * m  = z->m;
    const dec_embed_params   ep = { (uint32_t) n, (uint32_t) m->w_width, (uint32_t) (m->w_width / 256) };
    [z->enc setComputePipelineState:z->dec_embed];
    [z->enc setBuffer:z->weights offset:at(z, m->embed.data) atIndex:0];
    [z->enc setBuffer:z->dec_io offset:z->dec_ids_off atIndex:1];
    [z->enc setBuffer:z->dec_state offset:z->dec_x_off atIndex:2];
    [z->enc setBytes:&ep length:sizeof(ep) atIndex:3];
    [z->enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) m->w_width + 31u) / 32u, (NSUInteger) n, 1)
           threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];

    const step_params dp_q = { (uint32_t) n, (uint32_t) m->w_width, (uint32_t) m->w_heads,
                               (uint32_t) m->w_head, 0u, m->w_eps };
    const step_params dp_k = { (uint32_t) n, (uint32_t) m->w_width, (uint32_t) m->w_kv,
                               (uint32_t) m->w_head, 0u, m->w_eps };
    const uint32_t    kv4  = (uint32_t) (m->w_kv * m->w_head / 4);

    for (int i = 0; i < m->n_writers; ++i) {
        const scribe_writer * w      = &m->writers[i];
        const size_t          sk_off = (size_t) i * z->self_layer_bytes;
        const size_t          sv_off = z->dec_self_v_off + sk_off;
        const size_t          ck_off = (size_t) i * z->cross_layer_bytes;
        const size_t          cv_off = z->cross_v_off + ck_off;

        // Self-attention: RMSNorm -> Q, K, V -> QK norm + RoPE -> KV append -> Causal GQA -> Out + Residual
        [z->enc setComputePipelineState:z->step[STEP_NORM]];
        [z->enc setBuffer:z->dec_state offset:z->dec_x_off atIndex:0];
        [z->enc setBuffer:z->dec_state offset:z->dec_n_off atIndex:1];
        [z->enc setBytes:&dp_q length:sizeof(dp_q) atIndex:3];
        [z->enc setBuffer:z->weights offset:at(z, w->self_norm) atIndex:4];
        over_rows(z, n, 1);

        dec_gemm(z, &w->self_q.w, NULL, z->dec_state, z->dec_n_off, false, n, z->dec_state, z->dec_g_off, OUT_HALF);
        dec_gemm(z, &w->self_k.w, NULL, z->dec_state, z->dec_n_off, false, n, z->dec_state, z->dec_u_off, OUT_HALF);
        dec_gemm(z, &w->self_v.w, NULL, z->dec_state, z->dec_n_off, false, n, z->dec_state, z->dec_v_off, OUT_HALF);
        if (ad) {
            const ore_addon_entry * es[3] = {
                ore_addon_dec(ad, i, ORE_ADDON_DEC_SELF_Q),
                ore_addon_dec(ad, i, ORE_ADDON_DEC_SELF_K),
                ore_addon_dec(ad, i, ORE_ADDON_DEC_SELF_V),
            };
            if (es[0] || es[1] || es[2]) {
                id<MTLBuffer>  yb[3] = { z->dec_state, z->dec_state, z->dec_state };
                const size_t   yo[3] = { z->dec_g_off, z->dec_u_off, z->dec_v_off };
                const uint32_t epi3[3] = { ORE_LORA_EPI_ADD_HALF, ORE_LORA_EPI_ADD_HALF, ORE_LORA_EPI_ADD_HALF };
                const float    sm3[3]  = { 1.0f, 1.0f, 1.0f };
                put_lora_multi(z, z->dec_addon_z, 0u, z->dec_state, z->dec_n_off, 0, n, es, 3, yb, yo, epi3, sm3);
            }
        }

        [z->enc setComputePipelineState:z->step[STEP_TURN]];
        [z->enc setBuffer:z->dec_state offset:z->dec_g_off atIndex:0];
        [z->enc setBuffer:z->dec_io offset:z->dec_turns_off atIndex:1];
        [z->enc setBytes:&dp_q length:sizeof(dp_q) atIndex:3];
        [z->enc setBuffer:z->weights offset:at(z, w->self_q_norm) atIndex:4];
        over_rows(z, m->w_heads, n);

        [z->enc setComputePipelineState:z->step[STEP_TURN]];
        [z->enc setBuffer:z->dec_state offset:z->dec_u_off atIndex:0];
        [z->enc setBuffer:z->dec_io offset:z->dec_turns_off atIndex:1];
        [z->enc setBytes:&dp_k length:sizeof(dp_k) atIndex:3];
        [z->enc setBuffer:z->weights offset:at(z, w->self_k_norm) atIndex:4];
        over_rows(z, m->w_kv, n);

        const dec_kv_params kvp = { (uint32_t) n, kv4, (uint32_t) pos };
        [z->enc setComputePipelineState:z->dec_kv_append];
        [z->enc setBuffer:z->dec_state offset:z->dec_u_off atIndex:0];
        [z->enc setBuffer:z->dec_state offset:z->dec_v_off atIndex:1];
        [z->enc setBuffer:z->dec_state offset:sk_off atIndex:2];
        [z->enc setBuffer:z->dec_state offset:sv_off atIndex:3];
        [z->enc setBytes:&kvp length:sizeof(kvp) atIndex:4];
        [z->enc dispatchThreadgroups:MTLSizeMake((kv4 + 31u) / 32u, (NSUInteger) n, 1)
               threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];

        const dec_attn_params sap = { (uint32_t) n, 0u, (uint32_t) m->w_heads, (uint32_t) m->w_kv,
                                      (uint32_t) m->w_head, (uint32_t) pos, 1u };
        [z->enc setComputePipelineState:z->dec_attend];
        [z->enc setBuffer:z->dec_state offset:z->dec_g_off atIndex:0];
        [z->enc setBuffer:z->dec_state offset:sk_off atIndex:1];
        [z->enc setBuffer:z->dec_state offset:sv_off atIndex:2];
        [z->enc setBytes:&sap length:sizeof(sap) atIndex:3];
        [z->enc setBuffer:z->dec_state offset:z->dec_o_off atIndex:4];
        [z->enc setBuffer:z->dec_io offset:z->dec_cross_pos_off atIndex:5];
        [z->enc dispatchThreadgroups:MTLSizeMake((NSUInteger) n, (NSUInteger) m->w_heads, 1)
               threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];

        dec_gemm(z, &w->self_out.w, NULL, z->dec_state, z->dec_o_off, false, n, z->dec_state, z->dec_x_off, OUT_ADD);
        if (ad) {
            const ore_addon_entry * so = ore_addon_dec(ad, i, ORE_ADDON_DEC_SELF_OUT);
            if (so) {
                id<MTLBuffer>  yb[1] = { z->dec_state };
                const size_t   yo[1] = { z->dec_x_off };
                const uint32_t ep1[1] = { ORE_LORA_EPI_ADD_F32 };
                const float    sm1[1] = { 1.0f };
                put_lora_multi(z, z->dec_addon_z, 0u, z->dec_state, z->dec_o_off, 0, n, &so, 1, yb, yo, ep1, sm1);
            }
        }

        // Cross-attention: RMSNorm -> Q -> Q norm -> Attend(cross_K, cross_V) -> Out + Residual
        [z->enc setComputePipelineState:z->step[STEP_NORM]];
        [z->enc setBuffer:z->dec_state offset:z->dec_x_off atIndex:0];
        [z->enc setBuffer:z->dec_state offset:z->dec_n_off atIndex:1];
        [z->enc setBytes:&dp_q length:sizeof(dp_q) atIndex:3];
        [z->enc setBuffer:z->weights offset:at(z, w->cross_norm) atIndex:4];
        over_rows(z, n, 1);

        dec_gemm(z, &w->cross_q.w, NULL, z->dec_state, z->dec_n_off, false, n, z->dec_state, z->dec_g_off, OUT_HALF);
        if (ad) {
            const ore_addon_entry * cq = ore_addon_dec(ad, i, ORE_ADDON_DEC_CROSS_Q);
            if (cq) {
                id<MTLBuffer>  yb[1] = { z->dec_state };
                const size_t   yo[1] = { z->dec_g_off };
                const uint32_t ep1[1] = { ORE_LORA_EPI_ADD_HALF };
                const float    sm1[1] = { 1.0f };
                put_lora_multi(z, z->dec_addon_z, 0u, z->dec_state, z->dec_n_off, 0, n, &cq, 1, yb, yo, ep1, sm1);
            }
        }

        [z->enc setComputePipelineState:z->dec_head_norm];
        [z->enc setBuffer:z->dec_state offset:z->dec_g_off atIndex:0];
        [z->enc setBytes:&dp_q length:sizeof(dp_q) atIndex:3];
        [z->enc setBuffer:z->weights offset:at(z, w->cross_q_norm) atIndex:4];
        over_rows(z, m->w_heads, n);

        const int track_base = ORE_MAX(0, m->n_writers - 2);
        const int track_i    = (i >= track_base) ? (i - track_base) : -1;
        const dec_attn_params cap = { (uint32_t) n, (uint32_t) z->dec_T, (uint32_t) m->w_heads,
                                      (uint32_t) m->w_heads, (uint32_t) m->w_head, 0u,
                                      (track_i >= 0) ? 2u : 0u };
        const size_t pos_off = z->dec_cross_pos_off +
                               (size_t) (track_i >= 0 ? track_i : 0) * (size_t) n * (size_t) m->w_heads * sizeof(float);
        [z->enc setComputePipelineState:z->dec_attend];
        [z->enc setBuffer:z->dec_state offset:z->dec_g_off atIndex:0];
        [z->enc setBuffer:z->dec_cross offset:ck_off atIndex:1];
        [z->enc setBuffer:z->dec_cross offset:cv_off atIndex:2];
        [z->enc setBytes:&cap length:sizeof(cap) atIndex:3];
        [z->enc setBuffer:z->dec_state offset:z->dec_o_off atIndex:4];
        [z->enc setBuffer:z->dec_io offset:pos_off atIndex:5];
        [z->enc dispatchThreadgroups:MTLSizeMake((NSUInteger) n, (NSUInteger) m->w_heads, 1)
               threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];

        dec_gemm(z, &w->cross_out.w, NULL, z->dec_state, z->dec_o_off, false, n, z->dec_state, z->dec_x_off, OUT_ADD);
        if (ad) {
            const ore_addon_entry * co = ore_addon_dec(ad, i, ORE_ADDON_DEC_CROSS_OUT);
            if (co) {
                id<MTLBuffer>  yb[1] = { z->dec_state };
                const size_t   yo[1] = { z->dec_x_off };
                const uint32_t ep1[1] = { ORE_LORA_EPI_ADD_F32 };
                const float    sm1[1] = { 1.0f };
                put_lora_multi(z, z->dec_addon_z, 0u, z->dec_state, z->dec_o_off, 0, n, &co, 1, yb, yo, ep1, sm1);
            }
        }

        // SwiGLU FFN: RMSNorm -> gate(SiLU), up -> mul -> down + Residual
        [z->enc setComputePipelineState:z->step[STEP_NORM]];
        [z->enc setBuffer:z->dec_state offset:z->dec_x_off atIndex:0];
        [z->enc setBuffer:z->dec_state offset:z->dec_n_off atIndex:1];
        [z->enc setBytes:&dp_q length:sizeof(dp_q) atIndex:3];
        [z->enc setBuffer:z->weights offset:at(z, w->ff.norm) atIndex:4];
        over_rows(z, n, 1);

        const ore_addon_entry * fg = ore_addon_dec(ad, i, ORE_ADDON_DEC_FF_GATE);
        const ore_addon_entry * fu = ore_addon_dec(ad, i, ORE_ADDON_DEC_FF_UP);
        dec_gemm(z, &w->ff.gate.w, NULL, z->dec_state, z->dec_n_off, false, n, z->dec_state, z->dec_g_off,
                 fg ? OUT_HALF : OUT_SILU_HALF);
        dec_gemm(z, &w->ff.up.w, NULL, z->dec_state, z->dec_n_off, false, n, z->dec_state, z->dec_u_off, OUT_HALF);
        if (fg || fu) {
            const ore_addon_entry * es[2] = { fg, fu };
            id<MTLBuffer>           yb[2] = { z->dec_state, z->dec_state };
            const size_t            yo[2] = { z->dec_g_off, z->dec_u_off };
            const uint32_t          ep2[2] = { ORE_LORA_EPI_ADD_SILU_HALF, ORE_LORA_EPI_ADD_HALF };
            const float             sm2[2] = { 1.0f, 1.0f };
            put_lora_multi(z, z->dec_addon_z, 0u, z->dec_state, z->dec_n_off, 0, n, es, 2, yb, yo, ep2, sm2);
        }

        step_params gp = dp_q;
        gp.d           = (uint32_t) w->ff.wide;
        [z->enc setComputePipelineState:z->step[STEP_GATE]];
        [z->enc setBuffer:z->dec_state offset:z->dec_g_off atIndex:0];
        [z->enc setBuffer:z->dec_state offset:z->dec_u_off atIndex:1];
        [z->enc setBytes:&gp length:sizeof(gp) atIndex:3];
        [z->enc dispatchThreads:MTLSizeMake((NSUInteger) w->ff.wide / 4u, (NSUInteger) n, 1)
            threadsPerThreadgroup:MTLSizeMake((NSUInteger) ORE_MIN(w->ff.wide / 4, 32), (NSUInteger) ORE_MIN(n, 4), 1)];

        dec_gemm(z, &w->ff.down.w, NULL, z->dec_state, z->dec_g_off, false, n, z->dec_state, z->dec_x_off, OUT_ADD);
        if (ad) {
            const ore_addon_entry * fd = ore_addon_dec(ad, i, ORE_ADDON_DEC_FF_DOWN);
            if (fd) {
                id<MTLBuffer>  yb[1] = { z->dec_state };
                const size_t   yo[1] = { z->dec_x_off };
                const uint32_t ep1[1] = { ORE_LORA_EPI_ADD_F32 };
                const float    sm1[1] = { 1.0f };
                put_lora_multi(z, z->dec_addon_z, 0u, z->dec_state, z->dec_g_off, 0, n, &fd, 1, yb, yo, ep1, sm1);
            }
        }
    }

    // Final norm + zero-copy Q6_K/F32 LM head + parallel argmax.
    [z->enc setComputePipelineState:z->step[STEP_NORM]];
    [z->enc setBuffer:z->dec_state offset:z->dec_x_off atIndex:0];
    [z->enc setBuffer:z->dec_state offset:z->dec_n_off atIndex:1];
    [z->enc setBytes:&dp_q length:sizeof(dp_q) atIndex:3];
    [z->enc setBuffer:z->weights offset:at(z, m->w_end_norm) atIndex:4];
    over_rows(z, n, 1);

    const int    m_out     = n - first;
    const size_t n_sub_off = z->dec_n_off + (size_t) first * (size_t) m->w_width * sizeof(uint16_t);
    dec_gemm(z, &m->embed, NULL, z->dec_state, n_sub_off, false, m_out, z->dec_io, z->dec_scores_off, OUT_FLOAT);

    const uint32_t nw = (uint32_t) m->n_words;
    [z->enc setComputePipelineState:z->dec_argmax];
    [z->enc setBuffer:z->dec_io offset:z->dec_scores_off atIndex:0];
    [z->enc setBuffer:z->dec_io offset:z->dec_argmax_off atIndex:1];
    [z->enc setBytes:&nw length:sizeof(nw) atIndex:2];
    [z->enc dispatchThreadgroups:MTLSizeMake((NSUInteger) m_out, 1, 1)
           threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
}

int ore_scribe_metal_take_pieces(ore_scribe * s, const int * pieces, int n, int pos, int first, int * out_argmax,
                                 const float ** out_scores) {
    @autoreleasepool {
        OreScribeMetal *         z = (__bridge OreScribeMetal *) s->metal;
        const ore_scribe_model * m = z->m;
        if (!z || !z->can_dec || !z->dec_cross || z->dec_T <= 0 || n < 1 || n > SCRIBE_GPU_AT_ONCE ||
            pos + n > m->longest || first < 0 || first >= n) {
            return -1;
        }
        const ore_addon * ad = (s->addon_enabled && m->addon && m->addon->has_dec) ? m->addon : NULL;
        const uint64_t    want_key = (s->addon_enabled && m->addon) ? m->addon_gen : 0u;
        if (z->dec_cross_addon_key != want_key) return -1;
        if (!ensure_dec_state(z)) return -1;
        if (ad && !ensure_addon_metal(z, 0, 1)) return -1;
        uint8_t * io_ptr = (uint8_t *) [z->dec_io contents];
        memcpy(io_ptr + z->dec_ids_off, pieces, (size_t) n * sizeof(int));
        ore_scribe_make_turns((float *) (io_ptr + z->dec_turns_off), pos, n, m->w_head, m->w_turn_base);

        const id<MTLCommandBuffer> cmd = [z->queue commandBuffer];
        z->enc                         = [cmd computeCommandEncoder];
        if (!z->enc) return -1;

        put_dec_pieces(z, n, pos, first, ad);

        [z->enc endEncoding];
        z->enc = nil;

        const dispatch_semaphore_t signal = dispatch_semaphore_create(0);
        [cmd addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
            (void) buffer;
            dispatch_semaphore_signal(signal);
        }];
        [cmd commit];

        double end     = ore_now_ms() + s->patience_ms + 500.0;
        int    stopped = 0;
        if (!is_through(s, signal, &end, &stopped) || cmd.status != MTLCommandBufferStatusCompleted) return -1;
        if (stopped) return 0;

        const int m_out = n - first;
        memcpy(out_argmax, io_ptr + z->dec_argmax_off, (size_t) m_out * sizeof(int));
        *out_scores = (const float *) (io_ptr + z->dec_scores_off);
        return 1;
    }
}

int ore_scribe_metal_encode_locked_first(ore_scribe * s, ore_speaker * spk, const float * samples, int n_samples,
                                         const float * norm_protos, const float * handicaps, int n_protos,
                                         const float * rel_energy, const float * voiced, int spk_frames, int spk_t_out,
                                         const int * first_pieces, int first_n, int first_from, int * out_T,
                                         const float ** out_sound, int * out_argmax, const float ** out_scores) {
    @autoreleasepool {
        OreScribeMetal *         z = (__bridge OreScribeMetal *) s->metal;
        const ore_scribe_model * m = z ? z->m : NULL;
        if (!z || !m || !z->can_sub || !z->can_dec || !samples || n_samples <= 0) return -1;
        const int L = n_samples / 160;
        if (L < 2) {
            *out_T = 0;
            return 1;
        }
        const int T1    = (L + 1) / 2;
        const int T2    = (T1 + 1) / 2;
        const int T     = (T2 + 1) / 2;
        const int T_mel = ore_mel_frames(&m->mel, n_samples);
        if (T_mel < 3) return -1;
        if (first_n > 0 && (first_n > SCRIBE_GPU_AT_ONCE || first_n > m->longest || first_from < 0 ||
                            first_from >= first_n || !first_pieces || !out_argmax || !out_scores)) {
            return -1;
        }
        if (ore_scribe_stopped(s)) return 0;

        const int         use_lock  = (m->lock != NULL && s->lock.has_owner);
        const int         use_mouth = (use_lock && s->mouth != NULL && s->mouth_state.P > 0 && s->mouth_state.any_face);
        const int         run_spk   = (use_lock && spk != NULL && spk_frames > 0 && spk_t_out > 0);
        const ore_addon * ad        = (s->addon_enabled && m->addon) ? m->addon : NULL;
        int               need_mouth_front = 0;
        size_t            mouth_tmp_need   = 0u;
        z->dec_T = 0;

        if (!ensure_mel_metal(z) || !ensure_dec_cross(z, T) || !ensure_dec_state(z)) return -1;
        if (ad && !ensure_addon_metal(z, T, ad->has_dec)) return -1;
        if (use_lock) {
            if (!ore_lock_ensure_folded(m->lock, m->lock_gen, &s->lock, s->pool)) {
                s->oom = 1;
                return -1;
            }
            if (!ensure_lock_metal(z, s, T, run_spk)) return -1;
        }
        if (use_mouth) {
            if (!ensure_mouth_metal(z, s, T, &need_mouth_front, &mouth_tmp_need)) return -1;
        }

        int           spk_done = 0, spk_skip = 0, spk_n_mel = 0;
        const float * spk_mel_rows = NULL;
        const float * spk_settled  = NULL;
        size_t        spk_need0 = 0u, spk_need1 = 0u;
        if (run_spk) {
            spk_done = ore_speaker_ahead_snapshot(spk, samples, n_samples, spk_frames,
                                                  &spk_skip, &spk_n_mel, &spk_mel_rows, &spk_settled);
            if (spk_done > 0) {
                spk_need0 = ore_speaker_metal_plain_ahead_scratch(spk_frames, spk_t_out, spk_done, spk_skip, &spk_need1);
            } else {
                spk_need0 = ore_speaker_metal_plain_scratch(spk_frames, spk_t_out, &spk_need1);
            }
        }
        ore_metal_scratch scratch   = { -1, nil, nil };
        size_t            sub_a_off = 0u;
        if (!make_rooms(z, T, 1, T_mel, use_lock, ORE_MAX(spk_need0, mouth_tmp_need), spk_need1, &sub_a_off, &scratch)) {
            return -1;
        }

        int                  ret      = 1;
        int                  poisoned = 0;
        id<MTLCommandBuffer> cmd      = nil;
        const size_t         pcm_need = align256((size_t) n_samples * sizeof(float));
        if (pcm_need > z->pcm_bytes || !z->pcm_buf) {
            z->pcm_buf   = [z->device newBufferWithLength:pcm_need options:MTLResourceStorageModeShared];
            z->pcm_bytes = z->pcm_buf ? pcm_need : 0;
            if (!z->pcm_buf) {
                ret = -1;
                goto done;
            }
        }
        memcpy([z->pcm_buf contents], samples, (size_t) n_samples * sizeof(float));

        if (z->turned < T) {
            ore_scribe_make_turns((float *) [z->room[ROOM_TURN] contents], 0, T, m->head, m->turn_base);
            z->turned = T;
        }
        uint8_t * io_ptr = (uint8_t *) [z->dec_io contents];
        if (first_n > 0) {
            memcpy(io_ptr + z->dec_ids_off, first_pieces, (size_t) first_n * sizeof(int));
            ore_scribe_make_turns((float *) (io_ptr + z->dec_turns_off), 0, first_n, m->w_head, m->w_turn_base);
        }

        cmd    = [z->queue commandBuffer];
        z->enc = [cmd computeCommandEncoder];
        if (!cmd || !z->enc) {
            ret = -1;
            goto done;
        }

        // Stage 1: WeSpeaker ResNet34-LM (or work-ahead tail stitch) + pooling + FC + plain FDDT -> ROOM_LOCK_FDDT.
        if (run_spk) {
            const int spk_ok = (spk_done > 0)
                ? ore_speaker_metal_encode_plain_fddt_ahead(
                      spk, z->enc, scratch.buf0, scratch.buf1,
                      z->pcm_buf, 0u, spk_frames, spk_done, spk_skip, spk_n_mel, spk_mel_rows, spk_settled,
                      norm_protos, handicaps, n_protos, rel_energy, voiced,
                      z->room[ROOM_LOCK_FDDT], z->room_off[ROOM_LOCK_FDDT])
                : ore_speaker_metal_encode_plain_fddt(
                      spk, z->enc, scratch.buf0, scratch.buf1,
                      z->pcm_buf, 0u, spk_frames,
                      norm_protos, handicaps, n_protos, rel_energy, voiced,
                      z->room[ROOM_LOCK_FDDT], z->room_off[ROOM_LOCK_FDDT]);
            if (!spk_ok) {
                [z->enc endEncoding];
                z->enc = nil;
                ret    = -1;
                goto done;
            }
        }

        // Stage 2: GPU 128-bin Scribe mel + unbiased per-band norm -> z->mel_buf.
        {
            const scribe_mel_params mp = { (uint32_t) n_samples, (uint32_t) T_mel, m->mel.pre_emphasis, 0u };
            [z->enc setComputePipelineState:z->mel_fft];
            [z->enc setBuffer:z->pcm_buf offset:0 atIndex:0];
            [z->enc setBuffer:z->mel_tables offset:z->mt_win_off atIndex:1];
            [z->enc setBuffer:z->mel_tables offset:z->mt_fb_off atIndex:2];
            [z->enc setBuffer:z->mel_tables offset:z->mt_lo_off atIndex:3];
            [z->enc setBuffer:z->mel_tables offset:z->mt_hi_off atIndex:4];
            [z->enc setBuffer:z->mel_tables offset:z->mt_cos_off atIndex:5];
            [z->enc setBuffer:z->mel_tables offset:z->mt_sin_off atIndex:6];
            [z->enc setBuffer:z->mel_tables offset:z->mt_br_off atIndex:7];
            [z->enc setBuffer:z->mel_buf offset:0 atIndex:8];
            [z->enc setBytes:&mp length:sizeof(mp) atIndex:9];
            [z->enc dispatchThreadgroups:MTLSizeMake((NSUInteger) T_mel, 1, 1)
                   threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

            [z->enc setComputePipelineState:z->mel_norm];
            [z->enc setBuffer:z->mel_buf offset:0 atIndex:0];
            [z->enc setBytes:&mp length:sizeof(mp) atIndex:1];
            [z->enc dispatchThreadgroups:MTLSizeMake(128, 1, 1)
                   threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
        }

        // Stage 3: Optional mouth temporal frontend + Scribe subsampling + 48-layer Conformer (Lock + Mouth) + cross-KV.
        {
            const step_params p = { (uint32_t) T, (uint32_t) m->width, (uint32_t) m->heads,
                                    (uint32_t) m->head, (uint32_t) m->n_taps, m->eps };
            if (use_mouth && need_mouth_front) {
                put_mouth_frontend(z, s, scratch.buf0);
            }
            put_subsampling(z, scratch.buf0, sub_a_off, scratch.buf1, T_mel, n_samples, T);
            for (int l = 0; l < m->n_layers; ++l) {
                if (use_lock) put_lock_layer(z, s, l, T);
                if (use_mouth) put_mouth_place(z, s, l, T, ROOM_X);
                put_layer(z, &p, l, ad);
            }
            put_norm(z, &p, m->end_norm);
            product(z, &m->to_words, ROOM_N, false, T, ROOM_SOUND, OUT_FLOAT);
            if (use_lock) put_lock_late(z, s, T);
            if (use_mouth) put_mouth_place(z, s, m->n_layers, T, ROOM_SOUND);
            put_cross_kv(z, T, ad);
        }

        // Stage 4: Fused first decoder pass (prompt + up to 122 speculative tokens).
        z->dec_T               = T;
        z->dec_cross_addon_key = ad ? m->addon_gen : 0u;
        if (first_n > 0) {
            put_dec_pieces(z, first_n, 0, first_from, (ad && ad->has_dec) ? ad : NULL);
        }

        [z->enc endEncoding];
        z->enc = nil;

        {
            const dispatch_semaphore_t sig = dispatch_semaphore_create(0);
            [cmd addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
                (void) buffer;
                dispatch_semaphore_signal(sig);
            }];
            [cmd commit];

            double end     = ore_now_ms() + s->patience_ms + 10.0 * T + 500.0;
            int    stopped = 0;
            if (!is_through(s, sig, &end, &stopped)) {
                // This command still owns the speaker's shared uploads. The next
                // holder of the speaker lock must allocate a fresh set. Metal
                // retains the old resources through completion.
                if (run_spk) {
                    ore_speaker_metal_release(spk->metal);
                    spk->metal = NULL;
                    spk->metal_tried = 0;
                }
                z->dec_T = 0;
                poisoned = 1;
                ret      = -1;
            } else if (cmd.status != MTLCommandBufferStatusCompleted) {
                z->dec_T = 0;
                ret      = -1;
            } else if (stopped) {
                z->dec_T = 0;
                ret      = 0;
            }
        }
        if (ret != 1) goto done;
        if (use_mouth && need_mouth_front) z->mouth_a_rev = s->mouth_state.state_rev;

        *out_T     = T;
        *out_sound = (const float *) [z->room[ROOM_SOUND] contents];
        if (first_n > 0) {
            const int m_out = first_n - first_from;
            memcpy(out_argmax, io_ptr + z->dec_argmax_off, (size_t) m_out * sizeof(int));
            *out_scores = (const float *) (io_ptr + z->dec_scores_off);
        }
    done:
        for (int i = ROOM_X; i <= ROOM_V; ++i) z->room[i] = nil;
        ore_metal_scratch_release(&scratch, poisoned);
        return ret;
    }
}

int ore_scribe_metal_test_has_lesson_copy(const ore_scribe_metal * h) {
    if (!h) return 0;
    OreScribeMetal * z = (__bridge OreScribeMetal *) h;
    const ore_lock * lk = z->m->lock;
    if (!lk || !lk->is_mmap || !z->lock_weights || z->lock_weights.length < lk->size) return 0;
    const void * bytes = [z->lock_weights contents];
    if (!bytes) return 0;
    if (bytes == (const void *) lk->base) {
        return ore_atomic_load_i32(&lk->refs) >= 2;
    }
    return memcmp(bytes, lk->base, lk->size) == 0;
}

int ore_scribe_metal_warm_lock(ore_scribe * s) {
    @autoreleasepool {
        OreScribeMetal * z = s ? (__bridge OreScribeMetal *) s->metal : nil;
        if (!z || !z->m || !z->m->lock || !s->lock.has_owner) return 0;
        if (!ensure_mel_metal(z)) return 0;
        if (z->can_dec && !ensure_dec_state(z)) return 0;
        if (!ensure_lock_metal(z, s, 64, 1)) return 0;
        if (s->mouth) {
            int    nf = 0;
            size_t tn = 0;
            (void) ensure_mouth_metal(z, s, 64, &nf, &tn);
        }
        return 1;
    }
}

int ore_scribe_metal_encode(ore_scribe * s, const float * flat, int T, const float ** sound) {
    return encode_core(s, flat, NULL, 0, 0, T, sound);
}

int ore_scribe_metal_encode_mel(ore_scribe * s, const float * mel, int T_mel, int n_samples, int * out_T,
                                const float ** sound) {
    const int L = n_samples / 160;
    if (L < 2) {
        *out_T = 0;
        return 1;
    }
    const int T1 = (L + 1) / 2, T2 = (T1 + 1) / 2, T = (T2 + 1) / 2;
    *out_T = T;
    return encode_core(s, NULL, mel, T_mel, n_samples, T, sound);
}

// ---- incremental / resumable 2-slot Q8 encoder -----------------------------------

enum { SCRIBE_INC_CIN_WIN = 128 };  // 10.24 s power-of-2 ring window for depthwise conv inputs

static int ensure_inc_pipelines(OreScribeMetal * z) {
    if ((z->m->head & 31) != 0 || (z->m->width & 31) != 0) return 0;
    if (z->attend_tiled_inc_q8 && z->convolve_inc_q8 && z->kv_append_q8 && z->rows_pack_q8 && z->copy_rows_f4) {
        return 1;
    }
    NSError * err = nil;
    if (!z->attend_tiled_inc_q8 && z->m->head <= 256) {
        const uint32_t lane = (uint32_t) z->m->head / 32u;
        MTLFunctionConstantValues * v = [[MTLFunctionConstantValues alloc] init];
        [v setConstantValue:&lane type:MTLDataTypeUInt atIndex:2];
        id<MTLFunction> f = [z->library newFunctionWithName:@"scribe_attend_tiled_inc_q8" constantValues:v error:&err];
        if (f) z->attend_tiled_inc_q8 = [z->device newComputePipelineStateWithFunction:f error:&err];
    }
    if (!z->convolve_inc_q8) {
        id<MTLFunction> f = [z->library newFunctionWithName:@"scribe_convolve_inc_q8"];
        if (f) z->convolve_inc_q8 = [z->device newComputePipelineStateWithFunction:f error:&err];
    }
    if (!z->kv_append_q8) {
        id<MTLFunction> f = [z->library newFunctionWithName:@"scribe_kv_append_q8"];
        if (f) z->kv_append_q8 = [z->device newComputePipelineStateWithFunction:f error:&err];
    }
    if (!z->rows_pack_q8) {
        id<MTLFunction> f = [z->library newFunctionWithName:@"scribe_rows_pack_q8"];
        if (f) z->rows_pack_q8 = [z->device newComputePipelineStateWithFunction:f error:&err];
    }
    if (!z->copy_rows_f4) {
        id<MTLFunction> f = [z->library newFunctionWithName:@"scribe_copy_rows_f4"];
        if (f) z->copy_rows_f4 = [z->device newComputePipelineStateWithFunction:f error:&err];
    }
    return z->attend_tiled_inc_q8 && z->convolve_inc_q8 && z->kv_append_q8 && z->rows_pack_q8 && z->copy_rows_f4;
}

// Allocate compact Q8_32 cache for `slot`. If `preserve_T > 0` and existing cache
// must grow (during incremental-extend feed), GPU-blits [0 .. preserve_T) of K/V/sound.
// `inc_cin` is a fixed 128-row ring buffer and never needs growing or blitting.
static int ensure_inc_cache_slot(OreScribeMetal * z, int slot, int T, int preserve_T) {
    const ore_scribe_model * m  = z->m;
    const size_t             a  = (size_t) m->heads * (size_t) m->head;
    const size_t             d  = (size_t) m->width;
    const size_t             ww = (size_t) m->w_width;
    const size_t             nl = (size_t) m->n_layers;
    const int                need_cin = SCRIBE_INC_CIN_WIN;
    if (z->inc_k[slot] && z->inc_v[slot] && z->inc_cin[slot] && z->inc_sound[slot] &&
        T <= z->inc_cap[slot] && need_cin <= z->inc_cin_cap[slot]) {
        return 1;
    }
    const int    new_cap     = (preserve_T > 0) ? ORE_MAX((T + 47) & ~15, z->inc_cap[slot] + 32)
                                                : ORE_MAX((T + 15) & ~15, 16);
    const int    new_cin_cap = SCRIBE_INC_CIN_WIN;
    const size_t kv_qb       = align256((size_t) new_cap * a);
    const size_t kv_sb       = align256((size_t) new_cap * (a >> 5u) * sizeof(uint16_t));
    const size_t kv_lb       = kv_qb + kv_sb;
    const size_t cin_qb      = align256((size_t) new_cin_cap * d);
    const size_t cin_sb      = align256((size_t) new_cin_cap * (d >> 5u) * sizeof(uint16_t));
    const size_t cin_lb      = cin_qb + cin_sb;
    const size_t snd_b       = align256((size_t) new_cap * ww * sizeof(float));

    id<MTLBuffer> nk  = [z->device newBufferWithLength:nl * kv_lb  options:MTLResourceStorageModePrivate];
    id<MTLBuffer> nv  = [z->device newBufferWithLength:nl * kv_lb  options:MTLResourceStorageModePrivate];
    id<MTLBuffer> nc  = (z->inc_cin[slot] && z->inc_cin_cap[slot] >= new_cin_cap)
                            ? z->inc_cin[slot]
                            : [z->device newBufferWithLength:nl * cin_lb options:MTLResourceStorageModePrivate];
    id<MTLBuffer> nsd = [z->device newBufferWithLength:snd_b       options:MTLResourceStorageModePrivate];
    if (!nk || !nv || !nc || !nsd) return 0;

    if (preserve_T > 0 && z->inc_k[slot] && z->inc_valid_T[slot] > 0) {
        const int cp_T = ORE_MIN(preserve_T, z->inc_valid_T[slot]);
        const id<MTLCommandBuffer> bcmd = [z->queue commandBuffer];
        const id<MTLBlitCommandEncoder> bl = [bcmd blitCommandEncoder];
        if (!bcmd || !bl) return 0;
        const size_t q_cp  = (size_t) cp_T * a;
        const size_t sc_cp = (size_t) cp_T * (a >> 5u) * sizeof(uint16_t);
        for (int l = 0; l < m->n_layers; ++l) {
            const size_t old_base = (size_t) l * z->inc_kv_layer_bytes[slot];
            const size_t new_base = (size_t) l * kv_lb;
            [bl copyFromBuffer:z->inc_k[slot] sourceOffset:old_base toBuffer:nk destinationOffset:new_base size:q_cp];
            [bl copyFromBuffer:z->inc_k[slot] sourceOffset:old_base + z->inc_kv_q_bytes[slot] toBuffer:nk destinationOffset:new_base + kv_qb size:sc_cp];
            [bl copyFromBuffer:z->inc_v[slot] sourceOffset:old_base toBuffer:nv destinationOffset:new_base size:q_cp];
            [bl copyFromBuffer:z->inc_v[slot] sourceOffset:old_base + z->inc_kv_q_bytes[slot] toBuffer:nv destinationOffset:new_base + kv_qb size:sc_cp];
        }
        [bl copyFromBuffer:z->inc_sound[slot] sourceOffset:0 toBuffer:nsd destinationOffset:0 size:(size_t) cp_T * ww * sizeof(float)];
        [bl endEncoding];
        [bcmd commit];
        [bcmd waitUntilCompleted];
        if (bcmd.status != MTLCommandBufferStatusCompleted) return 0;
    }

    z->inc_k[slot]               = nk;
    z->inc_v[slot]               = nv;
    z->inc_cin[slot]             = nc;
    z->inc_sound[slot]           = nsd;
    z->inc_cap[slot]             = new_cap;
    z->inc_cin_cap[slot]         = new_cin_cap;
    z->inc_kv_q_bytes[slot]      = kv_qb;
    z->inc_kv_layer_bytes[slot]  = kv_lb;
    z->inc_cin_q_bytes[slot]     = cin_qb;
    z->inc_cin_layer_bytes[slot] = cin_lb;
    return 1;
}

static int make_rooms_batch(OreScribeMetal * z, int M_tot, int T_turn, int T_sound, int T_mel_max,
                            int use_lock, size_t extra_need0, size_t extra_need1,
                            size_t * out_sub_a_off, ore_metal_scratch * scratch) {
    const ore_scribe_model * m = z->m;
    const size_t P = (size_t) M_tot, F = sizeof(float), H = sizeof(uint16_t);
    const size_t d = (size_t) m->width, a = (size_t) (m->head * m->heads);
    const size_t dx = ORE_MAX(d, (size_t) m->w_width);
    const size_t dn = use_lock ? dx : d;
    size_t wide = ORE_MAX(d, a);
    for (int i = 0; i < m->n_layers; ++i) wide = ORE_MAX(wide, (size_t) ORE_MAX(m->layers[i].ff1.wide, m->layers[i].ff2.wide));

    const size_t mb = (size_t) 128 * (size_t) T_mel_max * F;
    if (mb > z->mel_bytes || !z->mel_buf) {
        z->mel_buf   = [z->device newBufferWithLength:mb options:MTLResourceStorageModeShared];
        z->mel_bytes = z->mel_buf ? mb : 0;
        if (!z->mel_buf) return 0;
    }
    if (!make_room(z, ROOM_TURN, (size_t) T_turn * (size_t) m->head * F, MTLResourceStorageModeShared) ||
        !make_room(z, ROOM_SOUND, (size_t) T_sound * (size_t) m->w_width * F, MTLResourceStorageModeShared)) {
        return 0;
    }
    size_t off = 0;
    z->room_off[ROOM_X] = off; off = align256(off + P * dx * F);
    const size_t sub_a_off = off;
    z->room_off[ROOM_N] = off; off = align256(off + P * ORE_MAX(dn, a) * H);
    z->room_off[ROOM_G] = off; off = align256(off + P * ORE_MAX(wide, 2 * dn) * H);
    z->room_off[ROOM_U] = off; off = align256(off + P * wide * H);
    z->room_off[ROOM_V] = off; off = align256(off + P * a * H);
    size_t need0 = off, need1 = 0;
    {
        enum { SUB_STRIP = 64 };
        const int    st = ORE_MIN(T_turn, SUB_STRIP);
        const int    s2 = 2 * st + 1;
        const int    s1 = 2 * s2 + 1;
        const size_t C  = (size_t) m->ch;
        const size_t a1 = (size_t) s1 * 64u * C * H;
        const size_t b2 = (size_t) s2 * 32u * C * H;
        const size_t b3 = (size_t) st * 16u * C * H;
        const size_t fl = (size_t) st * 16u * C * H;
        need0 = ORE_MAX(need0, sub_a_off + align256(ORE_MAX(a1, ORE_MAX(b2, fl))));
        need1 = align256(ORE_MAX(b2, b3));
    }
    need0 = ORE_MAX(need0, extra_need0);
    need1 = ORE_MAX(need1, extra_need1);
    if (out_sub_a_off) *out_sub_a_off = sub_a_off;
    if (!ore_metal_scratch_acquire(need0, need1, scratch)) return 0;
    for (int i = ROOM_X; i <= ROOM_V; ++i) z->room[i] = scratch->buf0;
    return 1;
}

static void put_copy_f4(OreScribeMetal * z, id<MTLBuffer> src, size_t src_off, uint32_t src_r0,
                        id<MTLBuffer> dst, size_t dst_off, uint32_t dst_r0, uint32_t n_rows, uint32_t row_v4) {
    if (n_rows == 0u) return;
    const scribe_copy_params cp = { n_rows, row_v4, src_r0, dst_r0 };
    [z->enc setComputePipelineState:z->copy_rows_f4];
    [z->enc setBuffer:src offset:src_off atIndex:0];
    [z->enc setBuffer:dst offset:dst_off atIndex:1];
    [z->enc setBytes:&cp length:sizeof(cp) atIndex:2];
    [z->enc dispatchThreads:MTLSizeMake(row_v4, n_rows, 1)
        threadsPerThreadgroup:MTLSizeMake(ORE_MIN(row_v4, 32u), ORE_MIN(n_rows, 4u), 1)];
}

static void put_mel_from_pcm(OreScribeMetal * z, size_t pcm_byte_off, int n_samples, int T_mel) {
    const scribe_mel_params mp = { (uint32_t) n_samples, (uint32_t) T_mel, z->m->mel.pre_emphasis, 0u };
    [z->enc setComputePipelineState:z->mel_fft];
    [z->enc setBuffer:z->pcm_buf offset:pcm_byte_off atIndex:0];
    [z->enc setBuffer:z->mel_tables offset:z->mt_win_off atIndex:1];
    [z->enc setBuffer:z->mel_tables offset:z->mt_fb_off atIndex:2];
    [z->enc setBuffer:z->mel_tables offset:z->mt_lo_off atIndex:3];
    [z->enc setBuffer:z->mel_tables offset:z->mt_hi_off atIndex:4];
    [z->enc setBuffer:z->mel_tables offset:z->mt_cos_off atIndex:5];
    [z->enc setBuffer:z->mel_tables offset:z->mt_sin_off atIndex:6];
    [z->enc setBuffer:z->mel_tables offset:z->mt_br_off atIndex:7];
    [z->enc setBuffer:z->mel_buf offset:0 atIndex:8];
    [z->enc setBytes:&mp length:sizeof(mp) atIndex:9];
    [z->enc dispatchThreadgroups:MTLSizeMake((NSUInteger) T_mel, 1, 1)
           threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];

    [z->enc setComputePipelineState:z->mel_norm];
    [z->enc setBuffer:z->mel_buf offset:0 atIndex:0];
    [z->enc setBytes:&mp length:sizeof(mp) atIndex:1];
    [z->enc dispatchThreadgroups:MTLSizeMake(128, 1, 1)
           threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
}

// One encoder layer over `n_items` (1 or 2) concatenated items totaling `M_tot` rows.
// All Q3_K weight GEMMs (ff1, qkv, att_out, conv_in, conv_out, ff2) run ONCE on M_tot rows!
static void put_layer_batch_inc(OreScribeMetal * z, int number, int M_tot, int n_items,
                                const int * slots, const int * starts, const int * Ms,
                                const int * Ts, const int * row_offs, const int * save_caches,
                                const int * old_cin_bases, const int * cin_bases, const ore_addon * ad) {
    const ore_scribe_model * m = z->m;
    const scribe_layer *     l = &m->layers[number];
    const step_params        p = { (uint32_t) M_tot, (uint32_t) m->width, (uint32_t) m->heads,
                                   (uint32_t) m->head, (uint32_t) m->n_taps, m->eps };
    const size_t a = (size_t) m->heads * (size_t) m->head;
    const size_t d = (size_t) m->width;

    put_forward(z, &p, &l->ff1, number, 0, ad);

    put_norm(z, &p, l->att_norm);
    const int qk = kind_of(l->q.w.type);
    if (l->q.w.type == l->k.w.type && l->q.w.type == l->v.w.type && z->qkv_pso[qk]) {
        const uint32_t K = (uint32_t) l->q.w.dims[0], N = (uint32_t) l->q.w.dims[1];
        id<MTLComputePipelineState> qpso = z->qkv_pso[qk];
        uint32_t bm = 32u, bn = 64u, thr = 128u;
        if (qk == KIND_Q3K && (K & 255u) == 0u && M_tot > 16) {
            if (M_tot > 80 && z->qkv_q3k_m64n32_hdb) {
                qpso = z->qkv_q3k_m64n32_hdb; bm = 64u; bn = 32u; thr = 128u;
            } else if (z->qkv_q3k_m32n32_hdb) {
                qpso = z->qkv_q3k_m32n32_hdb; bm = 32u; bn = 32u; thr = 128u;
            }
        }
        const uint32_t ntiles = (N + bn - 1u) / bn;
        product_params qp     = { (uint32_t) M_tot, N, K, N, ntiles };
        [z->enc setComputePipelineState:qpso];
        [z->enc setBuffer:z->room[ROOM_N] offset:z->room_off[ROOM_N] atIndex:0];
        [z->enc setBuffer:z->weights offset:at(z, l->q.w.data) atIndex:1];
        [z->enc setBuffer:z->weights offset:at(z, l->k.w.data) atIndex:2];
        [z->enc setBuffer:z->weights offset:at(z, l->v.w.data) atIndex:3];
        [z->enc setBuffer:z->room[ROOM_G] offset:z->room_off[ROOM_G] atIndex:4];
        [z->enc setBuffer:z->room[ROOM_U] offset:z->room_off[ROOM_U] atIndex:5];
        [z->enc setBuffer:z->room[ROOM_V] offset:z->room_off[ROOM_V] atIndex:6];
        [z->enc setBytes:&qp length:sizeof(qp) atIndex:7];
        [z->enc dispatchThreadgroups:MTLSizeMake(3u * ntiles, ((NSUInteger) M_tot + bm - 1u) / bm, 1)
               threadsPerThreadgroup:MTLSizeMake(thr, 1, 1)];
    } else {
        product(z, &l->q, ROOM_N, false, M_tot, ROOM_G, OUT_HALF);
        product(z, &l->k, ROOM_N, false, M_tot, ROOM_U, OUT_HALF);
        product(z, &l->v, ROOM_N, false, M_tot, ROOM_V, OUT_HALF);
    }
    if (ad) {
        const ore_addon_entry * es[3] = {
            ore_addon_enc(ad, number, ORE_ADDON_ENC_ATT_Q),
            ore_addon_enc(ad, number, ORE_ADDON_ENC_ATT_K),
            ore_addon_enc(ad, number, ORE_ADDON_ENC_ATT_V),
        };
        if (es[0] || es[1] || es[2]) {
            id<MTLBuffer>  yb[3] = { z->room[ROOM_G], z->room[ROOM_U], z->room[ROOM_V] };
            const size_t   yo[3] = { z->room_off[ROOM_G], z->room_off[ROOM_U], z->room_off[ROOM_V] };
            const uint32_t ep[3] = { ORE_LORA_EPI_ADD_HALF, ORE_LORA_EPI_ADD_HALF, ORE_LORA_EPI_ADD_HALF };
            const float    sm[3] = { 1.0f, 1.0f, 1.0f };
            put_lora_multi(z, z->room[ROOM_ADDON_Z], z->room_off[ROOM_ADDON_Z], z->room[ROOM_N], z->room_off[ROOM_N],
                           0, M_tot, es, 3, yb, yo, ep, sm);
        }
    }

    // Per-item RoPE + optional Q8 K/V cache write + attention.
    for (int bi = 0; bi < n_items; ++bi) {
        const int sl      = slots[bi];
        const int cur_st  = starts[bi];
        const int M       = Ms[bi];
        const int T_tot   = Ts[bi];
        const int r0      = row_offs[bi];
        const size_t g_off = z->room_off[ROOM_G] + (size_t) r0 * a * sizeof(uint16_t);
        const size_t u_off = z->room_off[ROOM_U] + (size_t) r0 * a * sizeof(uint16_t);
        const size_t v_off = z->room_off[ROOM_V] + (size_t) r0 * a * sizeof(uint16_t);
        const size_t n_off = z->room_off[ROOM_N] + (size_t) r0 * a * sizeof(uint16_t);
        const size_t t_off = z->room_off[ROOM_TURN] + (size_t) cur_st * (size_t) m->head * sizeof(float);
        const step_params pk = { (uint32_t) M, (uint32_t) m->width, (uint32_t) m->heads,
                                 (uint32_t) m->head, (uint32_t) m->n_taps, m->eps };

        [z->enc setComputePipelineState:z->step[STEP_TURN]];
        [z->enc setBuffer:z->room[ROOM_G] offset:g_off atIndex:0];
        [z->enc setBuffer:z->room[ROOM_TURN] offset:t_off atIndex:1];
        [z->enc setBytes:&pk length:sizeof(pk) atIndex:3];
        [z->enc setBuffer:z->weights offset:at(z, l->q_norm) atIndex:4];
        over_rows(z, m->heads, M);

        [z->enc setComputePipelineState:z->step[STEP_TURN]];
        [z->enc setBuffer:z->room[ROOM_U] offset:u_off atIndex:0];
        [z->enc setBuffer:z->room[ROOM_TURN] offset:t_off atIndex:1];
        [z->enc setBytes:&pk length:sizeof(pk) atIndex:3];
        [z->enc setBuffer:z->weights offset:at(z, l->k_norm) atIndex:4];
        over_rows(z, m->heads, M);

        if (save_caches[bi]) {
            const size_t kv_off = (size_t) number * z->inc_kv_layer_bytes[sl];
            const size_t sc_off = kv_off + z->inc_kv_q_bytes[sl];
            const scribe_q8_pack_params q8p = { (uint32_t) M, (uint32_t) a, 0u, (uint32_t) cur_st };
            [z->enc setComputePipelineState:z->kv_append_q8];
            [z->enc setBuffer:z->room[ROOM_U] offset:u_off atIndex:0];
            [z->enc setBuffer:z->room[ROOM_V] offset:v_off atIndex:1];
            [z->enc setBuffer:z->inc_k[sl] offset:kv_off atIndex:2];
            [z->enc setBuffer:z->inc_k[sl] offset:sc_off atIndex:3];
            [z->enc setBuffer:z->inc_v[sl] offset:kv_off atIndex:4];
            [z->enc setBuffer:z->inc_v[sl] offset:sc_off atIndex:5];
            [z->enc setBytes:&q8p length:sizeof(q8p) atIndex:6];
            [z->enc dispatchThreadgroups:MTLSizeMake((NSUInteger) (a >> 5u), (NSUInteger) M, 1)
                   threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
        }

        if (cur_st > 0) {
            const size_t kv_off = (size_t) number * z->inc_kv_layer_bytes[sl];
            const size_t sc_off = kv_off + z->inc_kv_q_bytes[sl];
            const scribe_inc_q8_params ip = { (uint32_t) M, (uint32_t) cur_st, (uint32_t) T_tot,
                                              (uint32_t) m->heads, (uint32_t) m->head,
                                              (uint32_t) m->n_taps, (uint32_t) m->width, 0u };
            [z->enc setComputePipelineState:z->attend_tiled_inc_q8];
            [z->enc setBuffer:z->room[ROOM_G] offset:g_off atIndex:0];
            [z->enc setBuffer:z->inc_k[sl] offset:kv_off atIndex:1];
            [z->enc setBuffer:z->inc_k[sl] offset:sc_off atIndex:2];
            [z->enc setBuffer:z->inc_v[sl] offset:kv_off atIndex:3];
            [z->enc setBuffer:z->inc_v[sl] offset:sc_off atIndex:4];
            [z->enc setBuffer:z->room[ROOM_U] offset:u_off atIndex:5];
            [z->enc setBuffer:z->room[ROOM_V] offset:v_off atIndex:6];
            [z->enc setBytes:&ip length:sizeof(ip) atIndex:7];
            [z->enc setBuffer:z->room[ROOM_N] offset:n_off atIndex:8];
            [z->enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) M + 7u) / 8u, (NSUInteger) m->heads, 1)
                   threadsPerThreadgroup:MTLSizeMake(32, 8, 1)];
        } else if (z->attend_tiled && M >= 32) {
            [z->enc setComputePipelineState:z->attend_tiled];
            [z->enc setBuffer:z->room[ROOM_G] offset:g_off atIndex:0];
            [z->enc setBuffer:z->room[ROOM_U] offset:u_off atIndex:1];
            [z->enc setBuffer:z->room[ROOM_V] offset:v_off atIndex:2];
            [z->enc setBytes:&pk length:sizeof(pk) atIndex:3];
            [z->enc setBuffer:z->room[ROOM_N] offset:n_off atIndex:4];
            [z->enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) M + 7u) / 8u, (NSUInteger) m->heads, 1)
                   threadsPerThreadgroup:MTLSizeMake(32, 8, 1)];
        } else {
            [z->enc setComputePipelineState:z->step[STEP_ATTEND]];
            [z->enc setBuffer:z->room[ROOM_G] offset:g_off atIndex:0];
            [z->enc setBuffer:z->room[ROOM_U] offset:u_off atIndex:1];
            [z->enc setBuffer:z->room[ROOM_V] offset:v_off atIndex:2];
            [z->enc setBytes:&pk length:sizeof(pk) atIndex:3];
            [z->enc setBuffer:z->room[ROOM_N] offset:n_off atIndex:4];
            [z->enc dispatchThreadgroups:MTLSizeMake(((NSUInteger) M + 3u) / 4u, (NSUInteger) m->heads, 1)
                   threadsPerThreadgroup:MTLSizeMake(32, 4, 1)];
        }
    }
    product(z, &l->att_out, ROOM_N, false, M_tot, ROOM_X, OUT_ADD);
    if (ad) {
        const ore_addon_entry * ao = ore_addon_enc(ad, number, ORE_ADDON_ENC_ATT_OUT);
        if (ao) {
            id<MTLBuffer>  yb[1] = { z->room[ROOM_X] };
            const size_t   yo[1] = { z->room_off[ROOM_X] };
            const uint32_t ep[1] = { ORE_LORA_EPI_ADD_F32 };
            const float    sm[1] = { 1.0f };
            put_lora_multi(z, z->room[ROOM_ADDON_Z], z->room_off[ROOM_ADDON_Z], z->room[ROOM_N], z->room_off[ROOM_N],
                           0, M_tot, &ao, 1, yb, yo, ep, sm);
        }
    }

    put_norm(z, &p, l->conv_norm);
    const ore_addon_entry * aci = ore_addon_enc(ad, number, ORE_ADDON_ENC_CONV_IN);
    const ore_addon_entry * aco = ore_addon_enc(ad, number, ORE_ADDON_ENC_CONV_OUT);
    int cin_room = ROOM_G;
    if (!aci && l->conv_in.w.type == ORE_T_Q3_K &&
        put_pair_q3k(z, l->conv_in.w.data, l->conv_in.w.data, l->conv_in.b, l->conv_in.b,
                     ROOM_N, ROOM_G, M_tot, m->width, (int) l->conv_in.w.dims[0], 1u, (uint32_t) m->width)) {
        cin_room = ROOM_G;
    } else {
        product(z, &l->conv_in, ROOM_N, false, M_tot, ROOM_G, OUT_HALF);
        if (aci) {
            id<MTLBuffer>  yb[1] = { z->room[ROOM_G] };
            const size_t   yo[1] = { z->room_off[ROOM_G] };
            const uint32_t ep[1] = { ORE_LORA_EPI_ADD_HALF };
            const float    sm[1] = { 1.0f };
            put_lora_multi(z, z->room[ROOM_ADDON_Z], z->room_off[ROOM_ADDON_Z], z->room[ROOM_N], z->room_off[ROOM_N],
                           0, M_tot, &aci, 1, yb, yo, ep, sm);
        }
        step(z, STEP_OPEN, &p, ROOM_G, ROOM_N, -1, NULL);
        over_grid(z, m->width, M_tot);
        cin_room = ROOM_N;
    }

    // Per-item optional tail-window Q8 C_in write + depthwise convolution.
    for (int bi = 0; bi < n_items; ++bi) {
        const int sl      = slots[bi];
        const int cur_st  = starts[bi];
        const int M       = Ms[bi];
        const int T_tot   = Ts[bi];
        const int r0      = row_offs[bi];
        const size_t c_in_off = z->room_off[cin_room] + (size_t) r0 * d * sizeof(uint16_t);
        const size_t c_u_off  = z->room_off[ROOM_U]   + (size_t) r0 * d * sizeof(uint16_t);

        if (cur_st > 0) {
            const size_t cin_off = (size_t) number * z->inc_cin_layer_bytes[sl];
            const size_t sc_off  = cin_off + z->inc_cin_q_bytes[sl];
            const scribe_inc_q8_params ip = { (uint32_t) M, (uint32_t) cur_st, (uint32_t) T_tot,
                                              (uint32_t) m->heads, (uint32_t) m->head,
                                              (uint32_t) m->n_taps, (uint32_t) m->width,
                                              (uint32_t) old_cin_bases[bi] };
            [z->enc setComputePipelineState:z->convolve_inc_q8];
            [z->enc setBuffer:z->inc_cin[sl] offset:cin_off atIndex:0];
            [z->enc setBuffer:z->inc_cin[sl] offset:sc_off atIndex:1];
            [z->enc setBuffer:z->room[cin_room] offset:c_in_off atIndex:2];
            [z->enc setBuffer:z->room[ROOM_U] offset:c_u_off atIndex:3];
            [z->enc setBytes:&ip length:sizeof(ip) atIndex:4];
            [z->enc setBuffer:z->own offset:(size_t) number * own_floats(m) * sizeof(float) atIndex:5];
            over_grid(z, m->width, M);
        } else {
            const step_params pk = { (uint32_t) M, (uint32_t) m->width, (uint32_t) m->heads,
                                     (uint32_t) m->head, (uint32_t) m->n_taps, m->eps };
            [z->enc setComputePipelineState:z->step[STEP_CONVOLVE]];
            [z->enc setBuffer:z->room[cin_room] offset:c_in_off atIndex:0];
            [z->enc setBuffer:z->room[ROOM_U] offset:c_u_off atIndex:1];
            [z->enc setBytes:&pk length:sizeof(pk) atIndex:3];
            [z->enc setBuffer:z->own offset:(size_t) number * own_floats(m) * sizeof(float) atIndex:4];
            over_grid(z, m->width, M);
        }

        if (save_caches[bi]) {
            const int    cbase   = cin_bases[bi];
            const int    save_r0 = (cur_st > cbase) ? cur_st : cbase;
            const int    n_save  = T_tot - save_r0;
            const size_t cin_off = (size_t) number * z->inc_cin_layer_bytes[sl];
            const size_t sc_off  = cin_off + z->inc_cin_q_bytes[sl];
            const scribe_q8_pack_params q8p = { (uint32_t) n_save, (uint32_t) d,
                                                (uint32_t) (save_r0 - cur_st),
                                                0x80000000u | (uint32_t) save_r0 };
            [z->enc setComputePipelineState:z->rows_pack_q8];
            [z->enc setBuffer:z->room[cin_room] offset:c_in_off atIndex:0];
            [z->enc setBuffer:z->inc_cin[sl] offset:cin_off atIndex:1];
            [z->enc setBuffer:z->inc_cin[sl] offset:sc_off atIndex:2];
            [z->enc setBytes:&q8p length:sizeof(q8p) atIndex:3];
            [z->enc dispatchThreadgroups:MTLSizeMake((NSUInteger) (d >> 5u), (NSUInteger) n_save, 1)
                   threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
        }
    }
    product(z, &l->conv_out, ROOM_U, false, M_tot, ROOM_X, OUT_ADD);
    if (aco) {
        id<MTLBuffer>  yb[1] = { z->room[ROOM_X] };
        const size_t   yo[1] = { z->room_off[ROOM_X] };
        const uint32_t ep[1] = { ORE_LORA_EPI_ADD_F32 };
        const float    sm[1] = { 1.0f };
        put_lora_multi(z, z->room[ROOM_ADDON_Z], z->room_off[ROOM_ADDON_Z], z->room[ROOM_U], z->room_off[ROOM_U],
                       0, M_tot, &aco, 1, yb, yo, ep, sm);
    }

    put_forward(z, &p, &l->ff2, number, 1, ad);
}

int ore_scribe_metal_inc_cin_base(const ore_scribe_metal * h, int slot) {
    if (!h || slot < 0 || slot >= ORE_SCRIBE_AHEAD_SLOTS) return 0;
    OreScribeMetal * z = (__bridge OreScribeMetal *) h;
    return z->inc_cin_base[slot];
}

int ore_scribe_metal_inc_valid_T(const ore_scribe_metal * h, int slot) {
    if (!h || slot < 0 || slot >= ORE_SCRIBE_AHEAD_SLOTS) return 0;
    OreScribeMetal * z = (__bridge OreScribeMetal *) h;
    return z->inc_valid_T[slot];
}

const float * ore_scribe_metal_last_cross_pos(const ore_scribe_metal * h, int * out_layers) {
    if (!h) { if (out_layers) *out_layers = 0; return NULL; }
    OreScribeMetal * z = (__bridge OreScribeMetal *) h;
    if (!z->dec_io) { if (out_layers) *out_layers = 0; return NULL; }
    if (out_layers) *out_layers = ORE_MIN(2, z->m->n_writers);
    return (const float *) ((const uint8_t *) [z->dec_io contents] + z->dec_cross_pos_off);
}

void ore_scribe_metal_inc_reset_slot(ore_scribe_metal * h, int slot, int free_buffers) {
    if (!h || slot < 0 || slot >= ORE_SCRIBE_AHEAD_SLOTS) return;
    @autoreleasepool {
        OreScribeMetal * z  = (__bridge OreScribeMetal *) h;
        z->inc_valid_T[slot]  = 0;
        z->inc_cin_base[slot] = 0;
        if (free_buffers) {
            z->inc_k[slot]        = nil;
            z->inc_v[slot]        = nil;
            z->inc_cin[slot]      = nil;
            z->inc_sound[slot]    = nil;
            z->inc_cap[slot]      = 0;
            z->inc_cin_cap[slot]  = 0;
            if (z->dec_cross == z->dec_cross_slot[slot]) {
                z->dec_cross = nil;
                z->dec_T     = 0;
            }
            z->dec_cross_slot[slot]       = nil;
            z->dec_cross_bytes_slot[slot] = 0;
            z->dec_T_slot[slot]           = 0;
        }
    }
}

int ore_scribe_metal_encode_batch_inc(ore_scribe * s, ore_scribe_metal_batch_item * items, int n_items,
                                      int need_cross_kv) {
    @autoreleasepool {
        OreScribeMetal *         z = (__bridge OreScribeMetal *) s->metal;
        const ore_scribe_model * m = z ? z->m : NULL;
        if (!z || !m || !z->can_sub || !items || n_items < 1 || n_items > ORE_SCRIBE_AHEAD_SLOTS) return -1;

        int    slots[ORE_SCRIBE_AHEAD_SLOTS];
        int    starts[ORE_SCRIBE_AHEAD_SLOTS];
        int    Ms[ORE_SCRIBE_AHEAD_SLOTS];
        int    Ts[ORE_SCRIBE_AHEAD_SLOTS];
        int    T_mels[ORE_SCRIBE_AHEAD_SLOTS];
        int    row_offs[ORE_SCRIBE_AHEAD_SLOTS];
        int    snd_row_offs[ORE_SCRIBE_AHEAD_SLOTS];
        int    save_caches[ORE_SCRIBE_AHEAD_SLOTS];
        int    cin_bases[ORE_SCRIBE_AHEAD_SLOTS];
        int    old_cin_bases[ORE_SCRIBE_AHEAD_SLOTS];
        size_t pcm_offs[ORE_SCRIBE_AHEAD_SLOTS];
        size_t fddt_offs[ORE_SCRIBE_AHEAD_SLOTS];
        int    M_tot = 0, T_max = 0, T_sum = 0, T_mel_max = 0, any_lock = 0, any_mouth = 0, any_inc = 0;
        size_t pcm_need = 0u, fddt_need = 0u;
        const int before = m->n_taps / 2;

        for (int bi = 0; bi < n_items; ++bi) {
            const ore_scribe_metal_batch_item * it = &items[bi];
            if (it->slot < 0 || it->slot >= ORE_SCRIBE_AHEAD_SLOTS || !it->samples || it->n_samples <= 0) return -1;
            const int L = it->n_samples / 160;
            if (L < 2) return -1;
            const int T1    = (L + 1) / 2;
            const int T2    = (T1 + 1) / 2;
            const int T     = (T2 + 1) / 2;
            const int T_mel = ore_mel_frames(&m->mel, it->n_samples);
            if (T_mel < 3) return -1;
            int st = it->start;
            if (st < 0) st = 0;
            if (st >= T) st = T - 1;
            if (st > 0) {
                if (st > z->inc_valid_T[it->slot] || (st - before) < z->inc_cin_base[it->slot]) return -1;
                any_inc = 1;
            }
            if (it->save_cache) any_inc = 1;
            if (it->use_lock) any_lock = 1;
            if (it->use_mouth) any_mouth = 1;

            slots[bi]        = it->slot;
            starts[bi]       = st;
            Ts[bi]           = T;
            Ms[bi]           = T - st;
            T_mels[bi]       = T_mel;
            row_offs[bi]     = M_tot;
            snd_row_offs[bi] = T_sum;
            save_caches[bi]  = it->save_cache ? 1 : 0;
            old_cin_bases[bi] = z->inc_cin_base[it->slot];
            cin_bases[bi]    = it->save_cache ? (T > SCRIBE_INC_CIN_WIN ? T - SCRIBE_INC_CIN_WIN : 0)
                                              : z->inc_cin_base[it->slot];
            pcm_offs[bi]     = pcm_need;
            pcm_need        += align256((size_t) it->n_samples * sizeof(float));
            fddt_offs[bi]    = fddt_need;
            if (it->use_lock) {
                const size_t f_cnt = (size_t) ORE_MAX(1, it->fddt_T);
                fddt_need         += align256(f_cnt * 4u * sizeof(float));
            }
            M_tot += Ms[bi];
            T_sum += T;
            if (T > T_max) T_max = T;
            if (T_mel > T_mel_max) T_mel_max = T_mel;
        }

        if (any_lock) {
            if (!m->lock || !s->lock.has_owner) return -1;
            if (m->lock->late_fddt_stride != 1) return -1;
            for (int l = 0; l < m->n_layers; ++l) {
                if (m->lock->layers[l].fddt_stride != 1) return -1;
            }
        }
        if (!ensure_mel_metal(z)) return -1;
        if (any_inc && !ensure_inc_pipelines(z)) return -1;
        if (!z->copy_rows_f4 && !ensure_inc_pipelines(z)) return -1;

        for (int bi = 0; bi < n_items; ++bi) {
            if (save_caches[bi] && !ensure_inc_cache_slot(z, slots[bi], Ts[bi], starts[bi])) return -1;
        }

        z->dec_T = 0;
        for (int bi = 0; bi < n_items; ++bi) z->dec_T_slot[slots[bi]] = 0;

        if (any_lock) {
            if (!ore_lock_ensure_folded(m->lock, m->lock_gen, &s->lock, s->pool)) {
                s->oom = 1;
                return -1;
            }
            // Prepare Lock pipelines/weights/folded, then size LOCK_FDDT for all lock items.
            if (!ensure_lock_metal(z, s, ORE_MAX(M_tot, T_max), 1)) return -1;
            if (!make_room(z, ROOM_LOCK_FDDT, ORE_MAX(fddt_need, 256u), MTLResourceStorageModeShared)) return -1;
            uint8_t * fdst = (uint8_t *) [z->room[ROOM_LOCK_FDDT] contents];
            for (int bi = 0; bi < n_items; ++bi) {
                if (!items[bi].use_lock) continue;
                float * dst_f = (float *) (fdst + fddt_offs[bi]);
                if (items[bi].fddt_T > 0 && items[bi].fddt_4xT) {
                    for (int t = 0; t < items[bi].fddt_T; ++t) {
                        dst_f[(size_t) t * 4u + 0u] = items[bi].fddt_4xT[(size_t) t * 4u + 0u];
                        dst_f[(size_t) t * 4u + 1u] = items[bi].fddt_4xT[(size_t) t * 4u + 1u];
                        dst_f[(size_t) t * 4u + 2u] = items[bi].fddt_4xT[(size_t) t * 4u + 2u];
                        const float v               = items[bi].fddt_4xT[(size_t) t * 4u + 3u];
                        dst_f[(size_t) t * 4u + 3u] = v > 1.0f ? 1.0f : v;
                    }
                } else {
                    memset(dst_f, 0, 4u * sizeof(float));
                }
            }
        }

        int    need_mouth_front = 0;
        size_t mouth_tmp_need   = 0u;
        if (any_mouth) {
            if (!any_lock || !s->mouth || s->mouth_state.P <= 0 || !s->mouth_state.any_face) return -1;
            if (!ensure_mouth_metal(z, s, ORE_MAX(M_tot, T_max), &need_mouth_front, &mouth_tmp_need)) return -1;
        }
        const ore_addon * ad = (s->addon_enabled && m->addon) ? m->addon : NULL;
        if (ad && !ensure_addon_metal(z, ORE_MAX(M_tot, T_max), 0)) return -1;

        ore_metal_scratch scratch = { -1, nil, nil };
        size_t sub_a_off = 0u;
        if (!make_rooms_batch(z, M_tot, T_max, T_sum, T_mel_max, any_lock, mouth_tmp_need, 0u, &sub_a_off, &scratch)) return -1;

        int do_cross = need_cross_kv && z->can_dec;
        if (do_cross) {
            for (int bi = 0; bi < n_items; ++bi) {
                if (!ensure_dec_cross_slot(z, slots[bi], Ts[bi])) { do_cross = 0; break; }
            }
        }

        id<MTLCommandBuffer> sent[SCRIBE_MAX_LAYERS] = { nil };
        dispatch_semaphore_t done[SCRIBE_MAX_LAYERS] = { nil };
        int ret = 1, poisoned = 0;
        if (pcm_need > z->pcm_bytes || !z->pcm_buf) {
            z->pcm_buf   = [z->device newBufferWithLength:pcm_need options:MTLResourceStorageModeShared];
            z->pcm_bytes = z->pcm_buf ? pcm_need : 0;
            if (!z->pcm_buf) { ret = -1; goto done; }
        }
        {
            uint8_t * pdst = (uint8_t *) [z->pcm_buf contents];
            for (int bi = 0; bi < n_items; ++bi) {
                memcpy(pdst + pcm_offs[bi], items[bi].samples, (size_t) items[bi].n_samples * sizeof(float));
            }
        }
        if (z->turned < T_max) {
            ore_scribe_make_turns((float *) [z->room[ROOM_TURN] contents], 0, T_max, m->head, m->turn_base);
            z->turned = T_max;
        }

        // Check if item 1 can share item 0's mel + subsampling (exact same audio & start).
        const int share_front = (n_items == 2 && items[0].samples == items[1].samples &&
                                 items[0].n_samples == items[1].n_samples && starts[0] == starts[1]);

        // Background cache feeds chunk into small command buffers so concurrent
        // Voice 5.1 live decoding is never blocked behind a monolithic 48-layer CB.
        const int any_save  = save_caches[0] || (n_items == 2 && save_caches[1]);
        const int per       = s->abort_fn ? (M_tot > 120 ? 1 : 2)
                                          : (any_save ? 4 : m->n_layers);
        const int parts     = (m->n_layers + per - 1) / per;
        const int in_flight = (s->abort_fn || any_save) ? (M_tot > 120 ? 1 : 2) : parts;
        double    end       = ore_now_ms() + s->patience_ms + 8.0 * (double) T_sum;
        int       submitted = 0, failed = 0, stopped = 0;

        for (int k = 0; k < parts; ++k) {
            const int limit = ORE_MIN(k + in_flight, parts);
            for (; !failed && !stopped && submitted < limit; ++submitted) {
                if (ore_scribe_stopped(s)) { stopped = 1; break; }
                const int i = submitted;
                const id<MTLCommandBuffer> cmd = [z->queue commandBuffer];
                z->enc = [cmd computeCommandEncoder];
                if (!cmd || !z->enc) { failed = 1; break; }

                if (i == 0) {
                    if (any_mouth && need_mouth_front) {
                        put_mouth_frontend(z, s, scratch.buf0);
                    }
                    put_mel_from_pcm(z, pcm_offs[0], items[0].n_samples, T_mels[0]);
                    put_subsampling_range_at(z, scratch.buf0, sub_a_off, scratch.buf1,
                                             T_mels[0], items[0].n_samples, Ts[0], starts[0], row_offs[0]);
                    if (n_items == 2) {
                        if (share_front) {
                            put_copy_f4(z, z->room[ROOM_X], z->room_off[ROOM_X], 0u,
                                        z->room[ROOM_X], z->room_off[ROOM_X], (uint32_t) row_offs[1],
                                        (uint32_t) Ms[0], (uint32_t) (m->width / 4));
                        } else {
                            put_mel_from_pcm(z, pcm_offs[1], items[1].n_samples, T_mels[1]);
                            put_subsampling_range_at(z, scratch.buf0, sub_a_off, scratch.buf1,
                                                     T_mels[1], items[1].n_samples, Ts[1], starts[1], row_offs[1]);
                        }
                    }
                }

                const int l_begin = i * per;
                const int l_end   = ORE_MIN(m->n_layers, (i + 1) * per);
                for (int l = l_begin; l < l_end; ++l) {
                    for (int bi = 0; bi < n_items; ++bi) {
                        if (items[bi].use_lock) {
                            put_lock_layer_at(z, l, Ms[bi], starts[bi], row_offs[bi], fddt_offs[bi], items[bi].fddt_T);
                        }
                        if (items[bi].use_mouth) {
                            put_mouth_place_at(z, s, l, Ms[bi], ROOM_X, row_offs[bi], starts[bi]);
                        }
                    }
                    put_layer_batch_inc(z, l, M_tot, n_items, slots, starts, Ms, Ts, row_offs, save_caches,
                                        old_cin_bases, cin_bases, ad);
                }

                if (i == parts - 1) {
                    const step_params pe = { (uint32_t) M_tot, (uint32_t) m->width, (uint32_t) m->heads,
                                             (uint32_t) m->head, (uint32_t) m->n_taps, m->eps };
                    put_norm(z, &pe, m->end_norm);
                    // ROOM_X is dead after end_norm -> reuse it for [M_tot][w_width] float outputs.
                    product(z, &m->to_words, ROOM_N, false, M_tot, ROOM_X, OUT_FLOAT);
                    const uint32_t ww4 = (uint32_t) (m->w_width / 4);
                    for (int bi = 0; bi < n_items; ++bi) {
                        const int sl = slots[bi];
                        if (items[bi].use_lock) {
                            put_lock_late_at(z, Ms[bi], starts[bi], ROOM_X, row_offs[bi], fddt_offs[bi], items[bi].fddt_T);
                        }
                        if (items[bi].use_mouth) {
                            put_mouth_place_at(z, s, m->n_layers, Ms[bi], ROOM_X, row_offs[bi], starts[bi]);
                        }
                        if (save_caches[bi]) {
                            put_copy_f4(z, z->room[ROOM_X], z->room_off[ROOM_X], (uint32_t) row_offs[bi],
                                        z->inc_sound[sl], 0u, (uint32_t) starts[bi], (uint32_t) Ms[bi], ww4);
                        } else {
                            if (starts[bi] > 0) {
                                put_copy_f4(z, z->inc_sound[sl], 0u, 0u,
                                            z->room[ROOM_SOUND], z->room_off[ROOM_SOUND], (uint32_t) snd_row_offs[bi],
                                            (uint32_t) starts[bi], ww4);
                            }
                            put_copy_f4(z, z->room[ROOM_X], z->room_off[ROOM_X], (uint32_t) row_offs[bi],
                                        z->room[ROOM_SOUND], z->room_off[ROOM_SOUND],
                                        (uint32_t) (snd_row_offs[bi] + starts[bi]), (uint32_t) Ms[bi], ww4);
                            if (do_cross) {
                                const size_t s_off = (size_t) snd_row_offs[bi] * (size_t) m->w_width * sizeof(float);
                                put_cross_kv_to(z, Ts[bi], s_off, z->dec_cross_slot[sl],
                                                z->cross_layer_bytes_slot[sl], z->cross_v_off_slot[sl], ad);
                            }
                        }
                    }
                }

                [z->enc endEncoding];
                z->enc = nil;
                const dispatch_semaphore_t signal = dispatch_semaphore_create(0);
                sent[i] = cmd;
                done[i] = signal;
                [cmd addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
                    (void) buffer;
                    dispatch_semaphore_signal(signal);
                }];
                [cmd commit];
            }
            if (k == submitted) break;
            if (!is_through(s, done[k], &end, &stopped)) {
                poisoned = 1;
                ret      = -1;
                goto done;
            }
            failed |= sent[k].status != MTLCommandBufferStatusCompleted;
        }
        if (failed) { ret = -1; goto done; }
        if (stopped) {
            for (int bi = 0; bi < n_items; ++bi) {
                if (save_caches[bi]) z->inc_valid_T[slots[bi]] = 0;
            }
            ret = 0;
            goto done;
        }
        if (any_mouth && need_mouth_front) z->mouth_a_rev = s->mouth_state.state_rev;
        const float * base_snd = (const float *) [z->room[ROOM_SOUND] contents];
        for (int bi = 0; bi < n_items; ++bi) {
            const int sl = slots[bi];
            if (save_caches[bi]) {
                z->inc_valid_T[sl]  = Ts[bi];
                z->inc_cin_base[sl] = cin_bases[bi];
            } else if (do_cross) {
                z->dec_T_slot[sl]               = Ts[bi];
                z->dec_cross_addon_key_slot[sl] = ad ? m->addon_gen : 0u;
            }
            items[bi].out_T     = Ts[bi];
            items[bi].out_sound = save_caches[bi] ? NULL : (base_snd + (size_t) snd_row_offs[bi] * (size_t) m->w_width);
        }
        if (do_cross && !save_caches[0]) {
            ore_scribe_metal_select_cross_slot(s->metal, slots[0]);
        }
    done:
        for (int i = ROOM_X; i <= ROOM_V; ++i) z->room[i] = nil;
        ore_metal_scratch_release(&scratch, poisoned);
        return ret;
    }
}

#endif  // ORE_SCRIBE_METAL
