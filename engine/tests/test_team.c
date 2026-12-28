// test_team.c - Sameness, parity, and feature-invariant verification for the
// unified ore_team engine on top of next/:
//   1. Incremental mel stream == batch mel (0.0 exact float diff)
//   2. Scribe GPU subsampling + 32-token speculative Metal decoder == CPU ref
//   3. Unified ore_team WHOLE_PIPELINED == IN_TURN (Voice+Scribe and Voice+Ear)
//   4. Safe neural-VAD pause-reset read-ahead (ORE_TEAM_PAUSE_READAHEAD)
//   5. ORHINT01 encoder hints ON/OFF parity through ore_team (scratch isolation)
//   6. Voice Lock (FiLM + FDDT), ore_score_span, cuts, words, certainties parity
//   7. Cancel / abort mid-run returns ORE_ERR_ABORTED cleanly without leaking scratch
#include "ore.h"
#include "ore_ear.h"
#include "ore_hints.h"
#include "ore_scribe.h"
#include "ore_team.h"
#include "../src/ore_base.h"
#include "../src/ore_ear_internal.h"
#include "../src/ore_internal.h"
#include "../src/ore_mel.h"
#include "../src/ore_scribe_internal.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static int g_failures = 0;
#define CHECK(cond, ...)                                                       \
    do {                                                                       \
        if (!(cond)) {                                                         \
            fprintf(stderr, "FAIL (%s:%d): ", __FILE__, __LINE__);             \
            fprintf(stderr, __VA_ARGS__);                                      \
            fprintf(stderr, "\n");                                             \
            ++g_failures;                                                      \
        }                                                                      \
    } while (0)

static uint32_t rng = 0x13579bdfu;
static uint32_t rnd_u32(void) { rng = rng * 1664525u + 1013904223u; return rng >> 8; }
static float rnd_f(void) {
    float s = 0;
    for (int i = 0; i < 4; ++i) s += (float) rnd_u32() * (1.0f / 16777216.0f);
    return (s - 2.0f) * 1.7f;
}

typedef struct { uint8_t * p; size_t n, cap; } bb_t;
static void bb_push(bb_t * b, const void * src, size_t n) {
    if (b->n + n > b->cap) {
        size_t cap = b->cap ? b->cap * 2 : 4096;
        while (cap < b->n + n) cap *= 2;
        b->p = (uint8_t *) realloc(b->p, cap);
        b->cap = cap;
    }
    memcpy(b->p + b->n, src, n);
    b->n += n;
}
static void bb_u8(bb_t * b, uint8_t v)   { bb_push(b, &v, 1); }
static void bb_u32(bb_t * b, uint32_t v) { bb_push(b, &v, 4); }
static void bb_i32(bb_t * b, int32_t v)  { bb_push(b, &v, 4); }
static void bb_u64(bb_t * b, uint64_t v) { bb_push(b, &v, 8); }
static void bb_f32(bb_t * b, float v)    { bb_push(b, &v, 4); }
static void bb_str(bb_t * b, const char * s) { size_t l = strlen(s); bb_u64(b, l); bb_push(b, s, l); }
static void kv_str(bb_t * b, const char * k, const char * v, uint64_t * nk) { bb_str(b, k); bb_u32(b, 8); bb_str(b, v); (*nk)++; }
static void kv_u32(bb_t * b, const char * k, uint32_t v, uint64_t * nk)     { bb_str(b, k); bb_u32(b, 4); bb_u32(b, v); (*nk)++; }
static void kv_i32(bb_t * b, const char * k, int32_t v, uint64_t * nk)      { bb_str(b, k); bb_u32(b, 5); bb_i32(b, v); (*nk)++; }
static void kv_f32(bb_t * b, const char * k, float v, uint64_t * nk)        { bb_str(b, k); bb_u32(b, 6); bb_f32(b, v); (*nk)++; }
static void kv_bool(bb_t * b, const char * k, uint8_t v, uint64_t * nk)     { bb_str(b, k); bb_u32(b, 7); bb_u8(b, v); (*nk)++; }

typedef struct {
    char      name[80];
    uint32_t  n_dims;
    uint64_t  dims[4];
    uint32_t  type;
    size_t    bytes;
    uint8_t * data;
} tens_t;

static size_t type_bytes(uint32_t type, size_t n) {
    switch (type) {
        case ORE_T_F32:  return n * 4;
        case ORE_T_Q8_0: return (n / 32) * 34;
        case ORE_T_Q4_K: return (n / 256) * 144;
        case ORE_T_Q3_K: return (n / 256) * 110;
        case ORE_T_Q6_K: return (n / 256) * 210;
        default: return 0;
    }
}

static void fill_data(uint8_t * raw, uint32_t type, size_t n, float spread, float level) {
    if (type == ORE_T_F32) {
        float * f = (float *) raw;
        for (size_t i = 0; i < n; ++i) f[i] = level + spread * rnd_f();
    } else if (type == ORE_T_Q8_0) {
        const uint16_t d = ore_f32_to_f16(spread * 3.0f / 127.0f);
        for (size_t b = 0; b < n / 32; ++b) {
            uint8_t * p = raw + b * 34;
            memcpy(p, &d, 2);
            for (int i = 0; i < 32; ++i) p[2 + i] = (uint8_t) (int8_t) ((int) (rnd_u32() % 63) - 31);
        }
    } else if (type == ORE_T_Q3_K) {
        const uint16_t d = ore_f32_to_f16(spread / 35.0f);
        for (size_t b = 0; b < n / 256; ++b) {
            uint8_t * p = raw + b * 110;
            for (int i = 0; i < 108; ++i) p[i] = (uint8_t) rnd_u32();
            memcpy(p + 108, &d, 2);
        }
    } else if (type == ORE_T_Q4_K) {
        const uint16_t d  = ore_f32_to_f16(spread / 220.0f);
        const uint16_t mn = ore_f32_to_f16(spread / 30.0f);
        for (size_t b = 0; b < n / 256; ++b) {
            uint8_t * p = raw + b * 144;
            for (int i = 4; i < 144; ++i) p[i] = (uint8_t) rnd_u32();
            memcpy(p, &d, 2);
            memcpy(p + 2, &mn, 2);
        }
    } else if (type == ORE_T_Q6_K) {
        const uint16_t d = ore_f32_to_f16(spread / 900.0f);
        for (size_t b = 0; b < n / 256; ++b) {
            uint8_t * p = raw + b * 210;
            for (int i = 0; i < 208; ++i) p[i] = (uint8_t) rnd_u32();
            memcpy(p + 208, &d, 2);
        }
    }
}

static tens_t * add_t(tens_t ** arr, int * nt, int * cap, const char * name, uint32_t type,
                      uint32_t nd, uint64_t d0, uint64_t d1, uint64_t d2, uint64_t d3, float spread, float level) {
    if (*nt >= *cap) {
        *cap = *cap ? *cap * 2 : 128;
        *arr = (tens_t *) realloc(*arr, (size_t) (*cap) * sizeof(tens_t));
    }
    tens_t * t = &(*arr)[(*nt)++];
    memset(t, 0, sizeof(*t));
    snprintf(t->name, sizeof(t->name), "%s", name);
    t->n_dims = nd; t->dims[0] = d0; t->dims[1] = d1; t->dims[2] = d2; t->dims[3] = d3;
    t->type = type;
    size_t n = 1;
    for (uint32_t i = 0; i < nd; ++i) n *= (size_t) t->dims[i];
    t->bytes = type_bytes(type, n);
    t->data  = (uint8_t *) malloc(t->bytes);
    fill_data(t->data, type, n, spread, level);
    return t;
}

static int write_gguf(const char * path, const bb_t * kv, uint64_t n_kv, tens_t * ts, int nt, uint32_t align) {
    bb_t hdr = { 0 };
    bb_push(&hdr, "GGUF", 4); bb_u32(&hdr, 3); bb_u64(&hdr, (uint64_t) nt); bb_u64(&hdr, n_kv);
    bb_push(&hdr, kv->p, kv->n);
    uint64_t off = 0;
    for (int i = 0; i < nt; ++i) {
        bb_str(&hdr, ts[i].name); bb_u32(&hdr, ts[i].n_dims);
        for (uint32_t d = 0; d < ts[i].n_dims; ++d) bb_u64(&hdr, ts[i].dims[d]);
        bb_u32(&hdr, ts[i].type); bb_u64(&hdr, off);
        off = (off + ts[i].bytes + align - 1u) & ~(uint64_t) (align - 1u);
    }
    while (hdr.n % align) bb_u8(&hdr, 0);
    FILE * f = fopen(path, "wb");
    if (!f) return 0;
    fwrite(hdr.p, 1, hdr.n, f);
    uint8_t zero[64] = { 0 };
    for (int i = 0; i < nt; ++i) {
        fwrite(ts[i].data, 1, ts[i].bytes, f);
        size_t pad = (align - (ts[i].bytes % align)) % align;
        if (pad) fwrite(zero, 1, pad, f);
        free(ts[i].data);
    }
    fclose(f); free(hdr.p); free(ts);
    return 1;
}

// Synthetic Voice 5.1 (2L, d=256, Q8_0) with native Voice Lock FiLM+FDDT weights.
static int build_voice(const char * path, int force_silent) {
    const int D = 256, DFF = 512, NH = 4, KK = 9, SC = 32, NMEL = 128;
    const int PH = 128, PL = 2, JH = 128, PV = 257, ND = 5, NL = 2, R = 8;
    tens_t * ts = NULL; int nt = 0, cap = 0;
    add_t(&ts, &nt, &cap, "enc.pre_encode.conv.0.weight", ORE_T_F32, 4, 3, 3, 1, SC, 0.1f, 0.0f);
    add_t(&ts, &nt, &cap, "enc.pre_encode.conv.0.bias",   ORE_T_F32, 1, SC, 0, 0, 0, 0.05f, 0.0f);
    add_t(&ts, &nt, &cap, "enc.pre_encode.conv.2.weight", ORE_T_F32, 4, 3, 3, 1, SC, 0.1f, 0.0f);
    add_t(&ts, &nt, &cap, "enc.pre_encode.conv.2.bias",   ORE_T_F32, 1, SC, 0, 0, 0, 0.05f, 0.0f);
    add_t(&ts, &nt, &cap, "enc.pre_encode.conv.3.weight", ORE_T_F32, 4, 1, 1, SC, SC, 0.05f, 0.0f);
    add_t(&ts, &nt, &cap, "enc.pre_encode.conv.3.bias",   ORE_T_F32, 1, SC, 0, 0, 0, 0.05f, 0.0f);
    add_t(&ts, &nt, &cap, "enc.pre_encode.conv.5.weight", ORE_T_F32, 4, 3, 3, 1, SC, 0.1f, 0.0f);
    add_t(&ts, &nt, &cap, "enc.pre_encode.conv.5.bias",   ORE_T_F32, 1, SC, 0, 0, 0, 0.05f, 0.0f);
    add_t(&ts, &nt, &cap, "enc.pre_encode.conv.6.weight", ORE_T_F32, 4, 1, 1, SC, SC, 0.05f, 0.0f);
    add_t(&ts, &nt, &cap, "enc.pre_encode.conv.6.bias",   ORE_T_F32, 1, SC, 0, 0, 0, 0.05f, 0.0f);
    add_t(&ts, &nt, &cap, "enc.pre_encode.out.weight",    ORE_T_Q8_0, 2, (uint64_t)(SC * (NMEL / 8)), D, 0, 0, 0.02f, 0.0f);
    add_t(&ts, &nt, &cap, "enc.pre_encode.out.bias",      ORE_T_F32, 1, D, 0, 0, 0, 0.05f, 0.0f);
    for (int l = 0; l < NL; ++l) {
        char nm[80];
#define VA(suf, ty, nd, a, b, c, sp, lv) (snprintf(nm, sizeof(nm), "enc.blocks.%d." suf, l), add_t(&ts, &nt, &cap, nm, ty, nd, a, b, c, 0, sp, lv))
        VA("norm_ff1.weight", ORE_T_F32, 1, D, 0, 0, 0.05f, 1.0f);
        VA("norm_ff1.bias",   ORE_T_F32, 1, D, 0, 0, 0.05f, 0.0f);
        VA("ff1.linear1.weight", ORE_T_Q8_0, 2, D, DFF, 0, 0.03f, 0.0f);
        VA("ff1.linear2.weight", ORE_T_Q8_0, 2, DFF, D, 0, 0.02f, 0.0f);
        VA("norm_attn.weight", ORE_T_F32, 1, D, 0, 0, 0.05f, 1.0f);
        VA("norm_attn.bias",   ORE_T_F32, 1, D, 0, 0, 0.05f, 0.0f);
        VA("attn.linear_q.weight", ORE_T_Q8_0, 2, D, D, 0, 0.03f, 0.0f);
        VA("attn.linear_k.weight", ORE_T_Q8_0, 2, D, D, 0, 0.03f, 0.0f);
        VA("attn.linear_v.weight", ORE_T_Q8_0, 2, D, D, 0, 0.03f, 0.0f);
        VA("attn.linear_out.weight", ORE_T_Q8_0, 2, D, D, 0, 0.03f, 0.0f);
        VA("attn.linear_pos.weight", ORE_T_Q8_0, 2, D, D, 0, 0.03f, 0.0f);
        VA("attn.pos_bias_u", ORE_T_F32, 2, D / NH, NH, 0, 0.05f, 0.0f);
        VA("attn.pos_bias_v", ORE_T_F32, 2, D / NH, NH, 0, 0.05f, 0.0f);
        VA("norm_conv.weight", ORE_T_F32, 1, D, 0, 0, 0.05f, 1.0f);
        VA("norm_conv.bias",   ORE_T_F32, 1, D, 0, 0, 0.05f, 0.0f);
        VA("conv.pointwise1.weight", ORE_T_Q8_0, 3, 1, D, 2 * D, 0.03f, 0.0f);
        VA("conv.depthwise.weight",  ORE_T_F32,  3, KK, 1, D, 0.1f, 0.0f);
        VA("conv.bn.weight",      ORE_T_F32, 1, D, 0, 0, 0.05f, 1.0f);
        VA("conv.bn.bias",        ORE_T_F32, 1, D, 0, 0, 0.05f, 0.0f);
        VA("conv.bn.running_mean",ORE_T_F32, 1, D, 0, 0, 0.05f, 0.0f);
        VA("conv.bn.running_var", ORE_T_F32, 1, D, 0, 0, 0.02f, 1.0f);
        VA("conv.pointwise2.weight", ORE_T_Q8_0, 3, 1, D, D, 0.03f, 0.0f);
        VA("norm_ff2.weight", ORE_T_F32, 1, D, 0, 0, 0.05f, 1.0f);
        VA("norm_ff2.bias",   ORE_T_F32, 1, D, 0, 0, 0.05f, 0.0f);
        VA("ff2.linear1.weight", ORE_T_Q8_0, 2, D, DFF, 0, 0.03f, 0.0f);
        VA("ff2.linear2.weight", ORE_T_Q8_0, 2, DFF, D, 0, 0.02f, 0.0f);
        VA("norm_out.weight", ORE_T_F32, 1, D, 0, 0, 0.05f, 1.0f);
        VA("norm_out.bias",   ORE_T_F32, 1, D, 0, 0, 0.05f, 0.0f);
#undef VA
#define TN(suf, a, b, sp) (snprintf(nm, sizeof(nm), "enc.layers.%d." suf, l), add_t(&ts, &nt, &cap, nm, ORE_T_F32, (b) ? 2 : 1, (a), (b), 0, 0, (sp), 0.0f))
        TN("spk_film.w1", 256, R, 0.04f);
        TN("spk_film.b1", R, 0, 0.02f);
        TN("spk_film.w2", R, 2 * D, 0.05f);
        TN("spk_film.b2", 2 * D, 0, 0.02f);
        TN("spk_fddt.w", 4, 2 * D, 0.08f);
        TN("spk_fddt.b", 2 * D, 0, 0.02f);
#undef TN
    }
    add_t(&ts, &nt, &cap, "pred.embed.weight", ORE_T_Q8_0, 2, PH, PV, 0, 0, 0.05f, 0.0f);
    for (int l = 0; l < PL; ++l) {
        char nm[64];
        snprintf(nm, sizeof(nm), "pred.lstm.%d.Wx", l); add_t(&ts, &nt, &cap, nm, ORE_T_Q8_0, 2, PH, 4 * PH, 0, 0, 0.05f, 0.0f);
        snprintf(nm, sizeof(nm), "pred.lstm.%d.Wh", l); add_t(&ts, &nt, &cap, nm, ORE_T_Q8_0, 2, PH, 4 * PH, 0, 0, 0.05f, 0.0f);
        snprintf(nm, sizeof(nm), "pred.lstm.%d.bias", l); add_t(&ts, &nt, &cap, nm, ORE_T_F32, 1, 4 * PH, 0, 0, 0, 0.05f, 0.0f);
    }
    add_t(&ts, &nt, &cap, "joint.enc.weight",  ORE_T_Q8_0, 2, D, JH, 0, 0, 0.03f, 0.0f);
    add_t(&ts, &nt, &cap, "joint.enc.bias",    ORE_T_F32,  1, JH, 0, 0, 0, 0.05f, 0.0f);
    add_t(&ts, &nt, &cap, "joint.pred.weight", ORE_T_Q8_0, 2, PH, JH, 0, 0, 0.03f, 0.0f);
    add_t(&ts, &nt, &cap, "joint.pred.bias",   ORE_T_F32,  1, JH, 0, 0, 0, 0.05f, 0.0f);
    add_t(&ts, &nt, &cap, "joint.out.weight",  ORE_T_Q8_0, 2, JH, PV + ND, 0, 0, 0.03f, 0.0f);
    tens_t * ob_t = add_t(&ts, &nt, &cap, "joint.out.bias", ORE_T_F32, 1, PV + ND, 0, 0, 0, 0.02f, 0.0f);
    float * ob = (float *) ob_t->data;
    ob[PV - 1] = force_silent ? 100.0f : 0.05f;
    ob[12]     = force_silent ? -100.0f : 0.25f;
    ob[PV + 3] = 4.0f;

    bb_t kv = { 0 }; uint64_t nk = 0;
    kv_str(&kv, "general.architecture", "parakeet", &nk);
    kv_str(&kv, "stt.parakeet.head_kind", "tdt", &nk);
    kv_str(&kv, "stt.parakeet.encoder.att_context_style", "regular", &nk);
    kv_str(&kv, "stt.parakeet.encoder.conv_norm_type", "batch_norm", &nk);
    kv_str(&kv, "stt.parakeet.joint.activation", "relu", &nk);
    kv_str(&kv, "stt.frontend.type", "mel", &nk);
    kv_str(&kv, "stt.frontend.window", "hann", &nk);
    kv_str(&kv, "stt.frontend.normalize", "per_feature", &nk);
    kv_u32(&kv, "stt.parakeet.encoder.n_layers", NL, &nk);
    kv_u32(&kv, "stt.parakeet.encoder.d_model", D, &nk);
    kv_u32(&kv, "stt.parakeet.encoder.n_heads", NH, &nk);
    kv_u32(&kv, "stt.parakeet.encoder.d_ff", DFF, &nk);
    kv_u32(&kv, "stt.parakeet.encoder.conv_kernel", KK, &nk);
    kv_u32(&kv, "stt.parakeet.encoder.subsampling_factor", 8, &nk);
    kv_u32(&kv, "stt.parakeet.encoder.subsampling_channels", SC, &nk);
    kv_bool(&kv, "stt.parakeet.encoder.use_bias", 0, &nk);
    kv_bool(&kv, "stt.parakeet.encoder.xscaling", 0, &nk);
    kv_i32(&kv, "stt.parakeet.encoder.att_context_left", -1, &nk);
    kv_i32(&kv, "stt.parakeet.encoder.att_context_right", -1, &nk);
    kv_u32(&kv, "stt.parakeet.predictor.hidden", PH, &nk);
    kv_u32(&kv, "stt.parakeet.predictor.n_layers", PL, &nk);
    kv_u32(&kv, "stt.parakeet.predictor.vocab", PV, &nk);
    kv_u32(&kv, "stt.parakeet.joint.hidden", JH, &nk);
    kv_u32(&kv, "stt.parakeet.joint.num_extra_outputs", ND, &nk);
    kv_u32(&kv, "tokenizer.ggml.blank_token_id", PV - 1, &nk);
    kv_u32(&kv, "stt.frontend.num_mels", NMEL, &nk);
    kv_u32(&kv, "stt.frontend.sample_rate", 16000, &nk);
    kv_u32(&kv, "stt.frontend.n_fft", 512, &nk);
    kv_u32(&kv, "stt.frontend.win_length", 400, &nk);
    kv_u32(&kv, "stt.frontend.hop_length", 160, &nk);
    kv_f32(&kv, "stt.frontend.f_min", 0.0f, &nk);
    kv_f32(&kv, "stt.frontend.f_max", 8000.0f, &nk);
    kv_f32(&kv, "stt.frontend.pre_emphasis", 0.97f, &nk);
    kv_f32(&kv, "stt.frontend.dither", 0.0f, &nk);
    kv_u32(&kv, "openramble.ts.has_film", 1, &nk);
    kv_u32(&kv, "openramble.ts.film_dim", 256, &nk);
    kv_u32(&kv, "openramble.ts.film_rank", R, &nk);
    kv_u32(&kv, "openramble.ts.has_fddt", 1, &nk);
    kv_u32(&kv, "openramble.ts.fddt_dim", 4, &nk);
    bb_str(&kv, "stt.parakeet.tdt.durations");
    bb_u32(&kv, 9); bb_u32(&kv, 4); bb_u64(&kv, ND);
    for (uint32_t i = 0; i < ND; ++i) bb_u32(&kv, i);
    nk++;
    bb_str(&kv, "tokenizer.ggml.tokens");
    bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, PV);
    for (int i = 0; i < PV; ++i) {
        char p[24];
        if (i == PV - 1) snprintf(p, sizeof(p), "<blk>");
        else if (i == 12) snprintf(p, sizeof(p), "\xe2\x96\x81Hello.");
        else snprintf(p, sizeof(p), "\xe2\x96\x81W%d", i);
        bb_str(&kv, p);
    }
    nk++;
    int ok = write_gguf(path, &kv, nk, ts, nt, 32);
    free(kv.p);
    return ok;
}

static int build_scribe(const char * path, uint32_t eos_id) {
    const int ch = 32, width = 256, heads = 4, head = 64, wide = 512, taps = 9;
    const int w_width = 256, w_heads = 4, w_kv = 2, w_head = 64, w_wide = 512, words = 256;
    const int a = heads * head, wa = w_heads * w_head, wkv = w_kv * w_head, nl = 2, nw = 2;
    tens_t * ts = NULL; int nt = 0, cap = 0;
    add_t(&ts, &nt, &cap, "enc.pre_encode.conv.0.weight", ORE_T_F32, 4, 3, 3, 1, ch, 0.1f, 0.0f);
    add_t(&ts, &nt, &cap, "enc.pre_encode.conv.0.bias",   ORE_T_F32, 1, ch, 0, 0, 0, 0.05f, 0.0f);
    for (int i = 0; i < 2; ++i) {
        char nm[64];
        snprintf(nm, sizeof(nm), "enc.pre_encode.conv.%d.weight", 2 + 3 * i); add_t(&ts, &nt, &cap, nm, ORE_T_F32, 4, 3, 3, 1, ch, 0.1f, 0.0f);
        snprintf(nm, sizeof(nm), "enc.pre_encode.conv.%d.bias",   2 + 3 * i); add_t(&ts, &nt, &cap, nm, ORE_T_F32, 1, ch, 0, 0, 0, 0.05f, 0.0f);
        snprintf(nm, sizeof(nm), "enc.pre_encode.conv.%d.weight", 3 + 3 * i); add_t(&ts, &nt, &cap, nm, ORE_T_F32, 4, 1, 1, ch, ch, 0.05f, 0.0f);
        snprintf(nm, sizeof(nm), "enc.pre_encode.conv.%d.bias",   3 + 3 * i); add_t(&ts, &nt, &cap, nm, ORE_T_F32, 1, ch, 0, 0, 0, 0.05f, 0.0f);
    }
    add_t(&ts, &nt, &cap, "enc.pre_encode.out.weight", ORE_T_Q3_K, 2, (uint64_t)(16 * ch), width, 0, 0, 0.02f, 0.0f);
    add_t(&ts, &nt, &cap, "enc.pre_encode.out.bias",   ORE_T_F32,  1, width, 0, 0, 0, 0.05f, 0.0f);
    for (int i = 0; i < nl; ++i) {
        char nm[96];
#define SA(suf, ty, nd, x, y, z, sp, lv) (snprintf(nm, sizeof(nm), "enc.blocks.%d." suf, i), add_t(&ts, &nt, &cap, nm, ty, nd, x, y, z, 0, sp, lv))
        for (int f = 1; f <= 2; ++f) {
            snprintf(nm, sizeof(nm), "enc.blocks.%d.norm_ff%d.weight", i, f); add_t(&ts, &nt, &cap, nm, ORE_T_F32, 1, width, 0, 0, 0, 0.05f, 1.0f);
            snprintf(nm, sizeof(nm), "enc.blocks.%d.ff%d.gate_proj.weight", i, f); add_t(&ts, &nt, &cap, nm, ORE_T_Q3_K, 2, width, wide, 0, 0, 0.03f, 0.0f);
            snprintf(nm, sizeof(nm), "enc.blocks.%d.ff%d.gate_proj.bias",   i, f); add_t(&ts, &nt, &cap, nm, ORE_T_F32,  1, wide, 0, 0, 0, 0.05f, 0.0f);
            snprintf(nm, sizeof(nm), "enc.blocks.%d.ff%d.up_proj.weight",   i, f); add_t(&ts, &nt, &cap, nm, ORE_T_Q3_K, 2, width, wide, 0, 0, 0.03f, 0.0f);
            snprintf(nm, sizeof(nm), "enc.blocks.%d.ff%d.up_proj.bias",     i, f); add_t(&ts, &nt, &cap, nm, ORE_T_F32,  1, wide, 0, 0, 0, 0.05f, 0.0f);
            snprintf(nm, sizeof(nm), "enc.blocks.%d.ff%d.down_proj.weight", i, f); add_t(&ts, &nt, &cap, nm, ORE_T_Q3_K, 2, wide, width, 0, 0, 0.02f, 0.0f);
            snprintf(nm, sizeof(nm), "enc.blocks.%d.ff%d.down_proj.bias",   i, f); add_t(&ts, &nt, &cap, nm, ORE_T_F32,  1, width, 0, 0, 0, 0.05f, 0.0f);
        }
        SA("norm_attn.weight", ORE_T_F32, 1, width, 0, 0, 0.05f, 1.0f);
        SA("attn.linear_q.weight", ORE_T_Q3_K, 2, width, a, 0, 0.03f, 0.0f);
        SA("attn.linear_k.weight", ORE_T_Q3_K, 2, width, a, 0, 0.03f, 0.0f);
        SA("attn.linear_v.weight", ORE_T_Q3_K, 2, width, a, 0, 0.03f, 0.0f);
        SA("attn.linear_out.weight", ORE_T_Q4_K, 2, a, width, 0, 0.03f, 0.0f);
        SA("attn.linear_out.bias", ORE_T_F32, 1, width, 0, 0, 0.05f, 0.0f);
        SA("attn.q_norm.weight", ORE_T_F32, 1, head, 0, 0, 0.05f, 1.0f);
        SA("attn.k_norm.weight", ORE_T_F32, 1, head, 0, 0, 0.05f, 1.0f);
        SA("norm_conv.weight", ORE_T_F32, 1, width, 0, 0, 0.05f, 1.0f);
        SA("conv.pointwise1.weight", ORE_T_Q3_K, 2, width, 2 * width, 0, 0.03f, 0.0f);
        SA("conv.pointwise1.bias", ORE_T_F32, 1, 2 * width, 0, 0, 0.05f, 0.0f);
        SA("conv.depthwise.weight", ORE_T_F32, 3, taps, 1, width, 0.1f, 0.0f);
        SA("conv.depthwise.bias", ORE_T_F32, 1, width, 0, 0, 0.05f, 0.0f);
        SA("conv.bn.weight", ORE_T_F32, 1, width, 0, 0, 0.05f, 1.0f);
        SA("conv.bn.bias", ORE_T_F32, 1, width, 0, 0, 0.05f, 0.0f);
        SA("conv.bn.running_mean", ORE_T_F32, 1, width, 0, 0, 0.05f, 0.0f);
        SA("conv.bn.running_var", ORE_T_F32, 1, width, 0, 0, 0.02f, 1.0f);
        SA("conv.pointwise2.weight", ORE_T_Q3_K, 2, width, width, 0, 0.03f, 0.0f);
        SA("conv.pointwise2.bias", ORE_T_F32, 1, width, 0, 0, 0.05f, 0.0f);
#undef SA
    }
    add_t(&ts, &nt, &cap, "enc.final_norm.weight", ORE_T_F32, 1, width, 0, 0, 0, 0.05f, 1.0f);
    add_t(&ts, &nt, &cap, "enc_dec_proj.weight",   ORE_T_Q3_K, 2, width, w_width, 0, 0, 0.03f, 0.0f);
    add_t(&ts, &nt, &cap, "dec.embed.token.weight", ORE_T_Q6_K, 2, w_width, words, 0, 0, 0.03f, 0.0f);
    for (int i = 0; i < nw; ++i) {
        char nm[96];
#define DA(suf, ty, nd, x, y, sp, lv) (snprintf(nm, sizeof(nm), "dec.blocks.%d." suf, i), add_t(&ts, &nt, &cap, nm, ty, nd, x, y, 0, 0, sp, lv))
        DA("norm_self.weight", ORE_T_F32, 1, w_width, 0, 0.05f, 1.0f);
        DA("self_attn.q.weight", ORE_T_Q3_K, 2, w_width, wa, 0.03f, 0.0f);
        DA("self_attn.k.weight", ORE_T_Q3_K, 2, w_width, wkv, 0.03f, 0.0f);
        DA("self_attn.v.weight", ORE_T_Q3_K, 2, w_width, wkv, 0.03f, 0.0f);
        DA("self_attn.out.weight", ORE_T_Q4_K, 2, wa, w_width, 0.03f, 0.0f);
        DA("self_attn.q_norm.weight", ORE_T_F32, 1, w_head, 0, 0.05f, 1.0f);
        DA("self_attn.k_norm.weight", ORE_T_F32, 1, w_head, 0, 0.05f, 1.0f);
        DA("norm_cross.weight", ORE_T_F32, 1, w_width, 0, 0.05f, 1.0f);
        DA("cross_attn.q.weight", ORE_T_Q3_K, 2, w_width, wa, 0.03f, 0.0f);
        DA("cross_attn.k.weight", ORE_T_Q3_K, 2, w_width, wa, 0.03f, 0.0f);
        DA("cross_attn.v.weight", ORE_T_Q3_K, 2, w_width, wa, 0.03f, 0.0f);
        DA("cross_attn.out.weight", ORE_T_Q4_K, 2, wa, w_width, 0.03f, 0.0f);
        DA("cross_attn.q_norm.weight", ORE_T_F32, 1, w_head, 0, 0.05f, 1.0f);
        DA("cross_attn.k_norm.weight", ORE_T_F32, 1, w_head, 0, 0.05f, 1.0f);
        DA("norm_ff.weight", ORE_T_F32, 1, w_width, 0, 0.05f, 1.0f);
        DA("ffn.gate_proj.weight", ORE_T_Q3_K, 2, w_width, w_wide, 0.03f, 0.0f);
        DA("ffn.up_proj.weight",   ORE_T_Q3_K, 2, w_width, w_wide, 0.03f, 0.0f);
        DA("ffn.down_proj.weight", ORE_T_Q3_K, 2, w_wide, w_width, 0.02f, 0.0f);
#undef DA
    }
    add_t(&ts, &nt, &cap, "dec.final_norm.weight", ORE_T_F32, 1, w_width, 0, 0, 0, 0.05f, 1.0f);

    bb_t kv = { 0 }; uint64_t nk = 0;
    kv_str(&kv, "general.architecture", "cohere_v2", &nk);
    kv_u32(&kv, "general.alignment", 32, &nk);
    kv_u32(&kv, "stt.frontend.num_mels", 128, &nk);
    kv_u32(&kv, "stt.frontend.sample_rate", 16000, &nk);
    kv_u32(&kv, "stt.frontend.n_fft", 512, &nk);
    kv_u32(&kv, "stt.frontend.win_length", 400, &nk);
    kv_u32(&kv, "stt.frontend.hop_length", 160, &nk);
    kv_f32(&kv, "stt.frontend.pre_emphasis", 0.97f, &nk);
    kv_f32(&kv, "stt.frontend.f_min", 0.0f, &nk);
    kv_f32(&kv, "stt.frontend.f_max", 8000.0f, &nk);
    kv_u32(&kv, "stt.cohere_v2.encoder.n_layers", nl, &nk);
    kv_u32(&kv, "stt.cohere_v2.encoder.d_model", width, &nk);
    kv_u32(&kv, "stt.cohere_v2.encoder.n_heads", heads, &nk);
    kv_u32(&kv, "stt.cohere_v2.encoder.head_dim", head, &nk);
    kv_str(&kv, "stt.cohere_v2.encoder.ffn_act", "swiglu_silu", &nk);
    kv_f32(&kv, "stt.cohere_v2.encoder.ffn_residual_scale", 0.5f, &nk);
    kv_str(&kv, "stt.cohere_v2.encoder.norm", "rms_norm", &nk);
    kv_f32(&kv, "stt.cohere_v2.encoder.rms_norm_eps", 1e-6f, &nk);
    kv_f32(&kv, "stt.cohere_v2.encoder.rope_theta", 10000.0f, &nk);
    kv_str(&kv, "stt.cohere_v2.encoder.rope_style", "neox", &nk);
    kv_u32(&kv, "stt.cohere_v2.encoder.conv_kernel", taps, &nk);
    kv_str(&kv, "stt.cohere_v2.encoder.conv_act", "silu", &nk);
    kv_u32(&kv, "stt.cohere_v2.encoder.subsampling_factor", 8, &nk);
    kv_u32(&kv, "stt.cohere_v2.encoder.subsampling_channels", ch, &nk);
    kv_str(&kv, "stt.cohere_v2.encoder.subsampling_act", "silu", &nk);
    kv_u32(&kv, "stt.cohere_v2.decoder.n_layers", nw, &nk);
    kv_u32(&kv, "stt.cohere_v2.decoder.d_model", w_width, &nk);
    kv_u32(&kv, "stt.cohere_v2.decoder.n_heads", w_heads, &nk);
    kv_u32(&kv, "stt.cohere_v2.decoder.n_kv_heads", w_kv, &nk);
    kv_u32(&kv, "stt.cohere_v2.decoder.cross_n_heads", w_heads, &nk);
    kv_u32(&kv, "stt.cohere_v2.decoder.head_dim", w_head, &nk);
    kv_str(&kv, "stt.cohere_v2.decoder.ffn_act", "swiglu_silu", &nk);
    kv_f32(&kv, "stt.cohere_v2.decoder.rms_norm_eps", 1e-6f, &nk);
    kv_f32(&kv, "stt.cohere_v2.decoder.rope_theta", 10000.0f, &nk);
    kv_str(&kv, "stt.cohere_v2.decoder.rope_style", "neox", &nk);
    kv_u32(&kv, "stt.cohere_v2.generation.max_length", 24, &nk);
    const uint32_t pref[4] = { 9, 7, 4, 5 }, sty[2] = { 6, 8 }, lids[1] = { 10 };
    bb_str(&kv, "stt.cohere_v2.prompt.prefix_token_ids"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, 4); bb_push(&kv, pref, 16); nk++;
    bb_str(&kv, "stt.cohere_v2.prompt.transcript_style_token_ids"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, 2); bb_push(&kv, sty, 8); nk++;
    bb_str(&kv, "stt.cohere_v2.prompt.language_token_ids"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, 1); bb_push(&kv, lids, 4); nk++;
    kv_u32(&kv, "stt.cohere_v2.prompt.auto_language_token_id", 2, &nk);
    bb_str(&kv, "stt.cohere_v2.prompt.languages"); bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, 1); bb_str(&kv, "en"); nk++;
    kv_u32(&kv, "tokenizer.ggml.eos_token_id", eos_id, &nk);
    bb_str(&kv, "tokenizer.ggml.tokens"); bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, words);
    for (int i = 0; i < words; ++i) {
        char s[24];
        if (i < 12) snprintf(s, sizeof(s), "<|c%d|>", i);
        else snprintf(s, sizeof(s), "\xe2\x96\x81W%d.", i);
        bb_str(&kv, s);
    }
    nk++;
    bb_str(&kv, "tokenizer.ggml.token_type"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, words);
    for (int i = 0; i < words; ++i) bb_u32(&kv, i < 12 ? 3 : 1);
    nk++;
    int ok = write_gguf(path, &kv, nk, ts, nt, 32);
    free(kv.p);
    return ok;
}

static int build_ear(const char * path) {
    const int d = 32, up = 64, c1 = 16, c2 = 16, c3 = 32, mid = 32, h = 32, P = 32;
    tens_t * ts = NULL; int nt = 0, cap = 0;
#define E1(nm, a, sp, lv) add_t(&ts, &nt, &cap, nm, ORE_T_F32, 1, (a), 0, 0, 0, (sp), (lv))
#define E2(nm, a, b, ty, sp) add_t(&ts, &nt, &cap, nm, (ty), 2, (a), (b), 0, 0, (sp), 0.0f)
#define EL(nm, a, b, ty) do { char s[64]; snprintf(s, sizeof(s), "%s.w", nm); E2(s, a, b, ty, 0.03f); snprintf(s, sizeof(s), "%s.b", nm); E1(s, b, 0.02f, 0.0f); } while (0)
    E1("mel.window", 320, 0.0f, 1.0f);
    E2("mel.fb", 161, 64, ORE_T_F32, 0.05f);
    EL("fe.c1", 9, c1, ORE_T_F32);
    EL("fe.c2", 9 * c1, c2, ORE_T_F32);
    EL("fe.c3", 9 * c2, c3, ORE_T_F32);
    E2("fe.cd.w", c3, 9, ORE_T_F32, 0.05f); E1("fe.cd.b", c3, 0.02f, 0.0f);
    EL("fe.cp1", c3, mid, ORE_T_F32); EL("fe.cp2", mid, c3, ORE_T_F32);
    EL("fe.out", 15 * c3, d, ORE_T_Q8_0);
    E2("lang.emb", 128, 2, ORE_T_F32, 0.05f);
    E2("s0.proj", d, d, ORE_T_Q8_0, 0.03f); E2("s0.back", d, d, ORE_T_Q8_0, 0.03f);
    E1("s0.rs", 2, 0.01f, 0.5f); E1("s0.in", 1, 0.0f, 0.7f);
    EL("l0.ff1a", d, up, ORE_T_Q8_0); EL("l0.ff1b", up, d, ORE_T_Q8_0);
    EL("l0.ff2a", d, up, ORE_T_Q8_0); EL("l0.ff2b", up, d, ORE_T_Q8_0);
    EL("l0.qk", d, 2 * d, ORE_T_Q8_0); EL("l0.vg", d, 3 * d, ORE_T_Q8_0); EL("l0.ao", d, d, ORE_T_Q8_0);
    EL("l0.ca", d, 2 * d, ORE_T_Q8_0); EL("l0.cb", d, d, ORE_T_Q8_0);
    E1("l0.an", d, 0.05f, 1.0f); E1("l0.no", d, 0.05f, 1.0f); E1("l0.wm", d, 0.05f, 0.0f);
    E2("l0.dw.w", d, 3, ORE_T_F32, 0.05f); E1("l0.dw.b", d, 0.02f, 0.0f);
    tens_t * on = E1("out.norm", 2, 0.0f, 0.0f);
    ((float *) on->data)[0] = 0.9f; ((float *) on->data)[1] = 1e-3f;
    EL("fuse.a", d, 2 * d, ORE_T_Q8_0); E2("fuse.a.lang", 128, 2 * d, ORE_T_F32, 0.03f); EL("fuse.b", 2 * d, d, ORE_T_Q8_0);
    E2("e2e.embed", h, P + 1, ORE_T_F32, 0.05f);
    E2("e2e.wx", h, 4 * h, ORE_T_F32, 0.05f); E2("e2e.wh", h, 4 * h, ORE_T_F32, 0.05f); E1("e2e.wb", 4 * h, 0.02f, 0.0f);
    EL("e2e.pred", h, h, ORE_T_F32); EL("e2e.enc", d, h, ORE_T_F32);
    E2("e2e.out.w", h, P + 1, ORE_T_F32, 0.05f);
    tens_t * eb = E1("e2e.out.b", P + 1, 0.02f, 0.0f);
    ((float *) eb->data)[0] = 1.5f; ((float *) eb->data)[P] = 0.5f;
#undef E1
#undef E2
#undef EL
    bb_t kv = { 0 }; uint64_t nk = 0;
    kv_str(&kv, "general.architecture", "zapformer-rnnt", &nk);
    kv_u32(&kv, "general.alignment", 64, &nk);
    kv_u32(&kv, "attention.head", 16, &nk);
    kv_u32(&kv, "e2e.per_frame", 1, &nk);
    bb_str(&kv, "e2e.pieces"); bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, P);
    for (int i = 0; i < P; ++i) { char s[16]; snprintf(s, sizeof(s), "\xe2\x96\x81r%d", i); bb_str(&kv, s); }
    nk++;
    bb_str(&kv, "e2e.types"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, P);
    for (int i = 0; i < P; ++i) bb_u32(&kv, 1);
    nk++;
    int ok = write_gguf(path, &kv, nk, ts, nt, 64);
    free(kv.p);
    return ok;
}

static void bb_pad64(bb_t * b) {
    static const uint8_t z[64] = { 0 };
    const size_t rem = b->n & 63u;
    if (rem) bb_push(b, z, 64u - rem);
}

static void bb_f32s(bb_t * b, size_t n, float spread, float level) {
    for (size_t i = 0; i < n; ++i) bb_f32(b, level + spread * rnd_f());
    bb_pad64(b);
}

// Builds a valid OREARLK1 F32 Voice Lock sidecar matching `em` (1 layer, W=32).
static uint8_t * make_ear_lock_f32(const ore_ear_model * em, size_t * out_sz) {
    const uint32_t nl = 1, W = 32, d = 32, fr = 32, ar = 32, opd = 32, lh = 32;
    size_t          tlen = 0;
    const uint8_t * tbuf = ore_gguf_tensor_table(em->g, &tlen);
    uint8_t         sha[32];
    ore_speaker_sha256(tbuf, tlen, sha);

    bb_t ob = { 0 }, fb = { 0 };
    const uint64_t o_off0 = 0;
    bb_f32s(&ob, (size_t) fr * 256, 0.05f, 0.0f);     // spk_film_w1
    bb_f32s(&ob, fr, 0.02f, 0.0f);                    // spk_film_b1
    bb_f32s(&ob, (size_t) 2 * d * fr, 0.05f, 0.0f);   // spk_film_w2
    bb_f32s(&ob, 2 * d, 0.02f, 0.0f);                 // spk_film_b2
    bb_f32s(&ob, (size_t) 2 * ar * 256, 0.05f, 0.0f); // adapter_film_w
    bb_f32s(&ob, 2 * ar, 0.02f, 0.0f);                // adapter_film_b
    const uint64_t late_o_off = ob.n;
    bb_f32s(&ob, (size_t) fr * 256, 0.05f, 0.0f);     // late spk_film_w1
    bb_f32s(&ob, fr, 0.02f, 0.0f);                    // late spk_film_b1
    bb_f32s(&ob, (size_t) 2 * W * fr, 0.05f, 0.0f);   // late spk_film_w2
    bb_f32s(&ob, 2 * W, 0.02f, 0.0f);                 // late spk_film_b2
    bb_f32s(&ob, (size_t) opd * 256, 0.05f, 0.0f);    // owner_proj_w
    bb_f32s(&ob, opd, 0.02f, 0.0f);                   // owner_proj_b
    bb_f32s(&ob, (size_t) lh * opd, 0.05f, 0.0f);     // mlp_in_wo
    const uint64_t owner_bytes = ob.n;

    const uint64_t f_off0 = owner_bytes;
    bb_f32s(&fb, d, 0.02f, 1.0f);                     // ln_w
    bb_f32s(&fb, d, 0.02f, 0.0f);                     // ln_b
    bb_f32s(&fb, (size_t) ar * d, 0.05f, 0.0f);       // down_w
    bb_f32s(&fb, ar, 0.02f, 0.0f);                    // down_b
    bb_f32s(&fb, (size_t) 2 * ar * 4, 0.08f, 0.0f);   // adapter_fddt_w
    bb_f32s(&fb, 2 * ar, 0.02f, 0.0f);                // adapter_fddt_b
    bb_f32s(&fb, (size_t) d * ar, 0.05f, 0.0f);       // up_w
    bb_f32s(&fb, d, 0.02f, 0.0f);                     // up_b
    bb_f32s(&fb, (size_t) 2 * d * 4, 0.08f, 0.0f);    // spk_fddt_w
    bb_f32s(&fb, 2 * d, 0.02f, 0.0f);                 // spk_fddt_b
    const uint64_t late_f_off = owner_bytes + fb.n;
    bb_f32s(&fb, W, 0.02f, 1.0f);                     // late ln_w
    bb_f32s(&fb, W, 0.02f, 0.0f);                     // late ln_b
    bb_f32s(&fb, (size_t) lh * W, 0.05f, 0.0f);       // mlp_in_wy
    bb_f32s(&fb, (size_t) lh * 4, 0.08f, 0.0f);       // mlp_in_wf
    bb_f32s(&fb, lh, 0.02f, 0.0f);                    // mlp_in_b
    bb_f32s(&fb, (size_t) W * lh, 0.05f, 0.0f);       // mlp_out_w
    bb_f32s(&fb, W, 0.02f, 0.0f);                     // mlp_out_b
    bb_f32s(&fb, (size_t) 2 * W * 4, 0.08f, 0.0f);    // late spk_fddt_w
    bb_f32s(&fb, 2 * W, 0.02f, 0.0f);                 // late spk_fddt_b
    const uint64_t frame_bytes = fb.n;

    bb_t out = { 0 };
    bb_push(&out, "OREARLK1", 8);
    bb_u32(&out, 1);                      // version
    bb_u32(&out, 0);                      // flags (no CRC)
    bb_u32(&out, ORE_EAR_LOCK_F32);       // dtype
    bb_u32(&out, nl);
    bb_u32(&out, W);
    bb_u32(&out, 256);
    bb_u32(&out, 4);
    bb_u32(&out, fr);
    bb_u32(&out, ar);
    bb_u32(&out, opd);
    bb_u32(&out, lh);
    bb_u32(&out, 2);                      // late_fddt_stride
    bb_u32(&out, 0);                      // data_crc32
    bb_u32(&out, 0);                      // header_crc32
    bb_push(&out, sha, 32);
    bb_u64(&out, late_o_off);
    bb_u64(&out, late_f_off);
    bb_u64(&out, owner_bytes);
    bb_u64(&out, frame_bytes);
    bb_u32(&out, 0);                      // layer 0 idx
    bb_u32(&out, d);                      // width
    bb_u32(&out, 2);                      // stride (40 ms frames -> 2 per 80 ms FDDT row)
    bb_u32(&out, 0);                      // reserved
    bb_u64(&out, o_off0);
    bb_u64(&out, f_off0);
    bb_pad64(&out);
    bb_push(&out, ob.p, ob.n);
    bb_push(&out, fb.p, fb.n);
    free(ob.p);
    free(fb.p);
    *out_sz = out.n;
    return out.p;
}

// Builds a valid OREARLK1 F32 Voice Lock sidecar matching `sm` (2 layers, d=256, W=256, stride 1).
static uint8_t * make_scribe_lock_f32(const ore_scribe_model * sm, size_t * out_sz) {
    const uint32_t nl = (uint32_t) sm->n_layers, W = (uint32_t) sm->w_width, d = (uint32_t) sm->width;
    const uint32_t fr = 32, ar = 32, opd = 32, lh = 32;
    size_t          tlen = 0;
    const uint8_t * tbuf = ore_gguf_tensor_table(sm->g, &tlen);
    uint8_t         sha[32];
    ore_speaker_sha256(tbuf, tlen, sha);

    bb_t     ob = { 0 }, fb = { 0 };
    uint64_t o_off[4], f_off[4];
    for (uint32_t k = 0; k < nl; ++k) {
        o_off[k] = ob.n;
        bb_f32s(&ob, (size_t) fr * 256, 0.05f, 0.0f);
        bb_f32s(&ob, fr, 0.02f, 0.0f);
        bb_f32s(&ob, (size_t) 2 * d * fr, 0.05f, 0.0f);
        bb_f32s(&ob, 2 * d, 0.02f, 0.0f);
        bb_f32s(&ob, (size_t) 2 * ar * 256, 0.05f, 0.0f);
        bb_f32s(&ob, 2 * ar, 0.02f, 0.0f);
    }
    const uint64_t late_o_off = ob.n;
    bb_f32s(&ob, (size_t) fr * 256, 0.05f, 0.0f);
    bb_f32s(&ob, fr, 0.02f, 0.0f);
    bb_f32s(&ob, (size_t) 2 * W * fr, 0.05f, 0.0f);
    bb_f32s(&ob, 2 * W, 0.02f, 0.0f);
    bb_f32s(&ob, (size_t) opd * 256, 0.05f, 0.0f);
    bb_f32s(&ob, opd, 0.02f, 0.0f);
    bb_f32s(&ob, (size_t) lh * opd, 0.05f, 0.0f);
    const uint64_t owner_bytes = ob.n;

    for (uint32_t k = 0; k < nl; ++k) {
        f_off[k] = owner_bytes + fb.n;
        bb_f32s(&fb, d, 0.02f, 1.0f);
        bb_f32s(&fb, d, 0.02f, 0.0f);
        bb_f32s(&fb, (size_t) ar * d, 0.05f, 0.0f);
        bb_f32s(&fb, ar, 0.02f, 0.0f);
        bb_f32s(&fb, (size_t) 2 * ar * 4, 0.08f, 0.0f);
        bb_f32s(&fb, 2 * ar, 0.02f, 0.0f);
        bb_f32s(&fb, (size_t) d * ar, 0.05f, 0.0f);
        bb_f32s(&fb, d, 0.02f, 0.0f);
        bb_f32s(&fb, (size_t) 2 * d * 4, 0.08f, 0.0f);
        bb_f32s(&fb, 2 * d, 0.02f, 0.0f);
    }
    const uint64_t late_f_off = owner_bytes + fb.n;
    bb_f32s(&fb, W, 0.02f, 1.0f);
    bb_f32s(&fb, W, 0.02f, 0.0f);
    bb_f32s(&fb, (size_t) lh * W, 0.05f, 0.0f);
    bb_f32s(&fb, (size_t) lh * 4, 0.08f, 0.0f);
    bb_f32s(&fb, lh, 0.02f, 0.0f);
    bb_f32s(&fb, (size_t) W * lh, 0.05f, 0.0f);
    bb_f32s(&fb, W, 0.02f, 0.0f);
    bb_f32s(&fb, (size_t) 2 * W * 4, 0.08f, 0.0f);
    bb_f32s(&fb, 2 * W, 0.02f, 0.0f);
    const uint64_t frame_bytes = fb.n;

    bb_t out = { 0 };
    bb_push(&out, "OREARLK1", 8);
    bb_u32(&out, 1);
    bb_u32(&out, 0);
    bb_u32(&out, ORE_SCRIBE_LOCK_F32);
    bb_u32(&out, nl);
    bb_u32(&out, W);
    bb_u32(&out, 256);
    bb_u32(&out, 4);
    bb_u32(&out, fr);
    bb_u32(&out, ar);
    bb_u32(&out, opd);
    bb_u32(&out, lh);
    bb_u32(&out, 1);  // late_fddt_stride = 1 for Scribe
    bb_u32(&out, 0);
    bb_u32(&out, 0);
    bb_push(&out, sha, 32);
    bb_u64(&out, late_o_off);
    bb_u64(&out, late_f_off);
    bb_u64(&out, owner_bytes);
    bb_u64(&out, frame_bytes);
    for (uint32_t k = 0; k < nl; ++k) {
        bb_u32(&out, k);
        bb_u32(&out, d);
        bb_u32(&out, 1);
        bb_u32(&out, 0);
        bb_u64(&out, o_off[k]);
        bb_u64(&out, f_off[k]);
    }
    bb_pad64(&out);
    bb_push(&out, ob.p, ob.n);
    bb_push(&out, fb.p, fb.n);
    free(ob.p);
    free(fb.p);
    *out_sz = out.n;
    return out.p;
}

static size_t align64(size_t n) { return (n + 63u) & ~(size_t) 63u; }

static uint8_t * make_orhint_i8(int d_model, int D, size_t * out_sz) {
    const int    lidx[2]      = { 0, 1 };
    const float  scales[2]    = { 0.35f, -0.25f };
    const size_t scale_bytes  = align64((size_t) d_model * sizeof(float));
    const size_t w_bytes      = (size_t) d_model * (size_t) D;
    const size_t layer_stride = align64(scale_bytes + w_bytes);
    const size_t data_start   = align64(32u + 2u * 16u);
    const size_t total        = data_start + 2u * layer_stride;
    uint8_t *    buf          = (uint8_t *) calloc(1, total);
    memcpy(buf, "ORHINT01", 8);
    const uint32_t fl = 0, udm = (uint32_t) d_model, ud = (uint32_t) D, unl = 2, udt = ORE_HINT_I8;
    memcpy(buf + 8, &fl, 4); memcpy(buf + 12, &udm, 4); memcpy(buf + 16, &ud, 4);
    memcpy(buf + 20, &unl, 4); memcpy(buf + 24, &udt, 4);
    for (int k = 0; k < 2; ++k) {
        uint8_t * ent = buf + 32u + (size_t) k * 16u;
        uint32_t  li  = (uint32_t) lidx[k];
        uint64_t  off = (uint64_t) k * (uint64_t) layer_stride;
        memcpy(ent, &li, 4); memcpy(ent + 4, &scales[k], 4); memcpy(ent + 8, &off, 8);
        uint8_t * dst = buf + data_start + (size_t) off;
        float *   rs  = (float *) dst;
        int8_t *  wq  = (int8_t *) (dst + scale_bytes);
        for (int r = 0; r < d_model; ++r) {
            rs[r] = 0.02f;
            for (int c = 0; c < D; ++c) wq[r * D + c] = (int8_t) (((k * 31 + r * 7 + c * 13) % 121) - 60);
        }
    }
    *out_sz = total;
    return buf;
}

static float * make_clip(int n) {
    float * p = (float *) malloc((size_t) n * sizeof(float));
    double  a = 0.0;
    for (int i = 0; i < n; ++i) {
        a += 2.0 * M_PI * (200.0 + 130.0 * sin(i / 2200.0)) / 16000.0;
        p[i] = (float) ((0.22 * sin(a) + 0.11 * sin(3.0 * a)) * (0.55 + 0.45 * sin(i / 850.0)));
    }
    return p;
}

static int abort_always(void * u) { return *(int *) u; }

int main(int argc, char ** argv) {
    const char * vpath = argc > 1 ? argv[1] : "team_voice.gguf";
    const char * spath = argc > 2 ? argv[2] : "team_scribe.gguf";
    const char * epath = argc > 3 ? argv[3] : "team_ear.gguf";

    CHECK(build_voice(vpath, 0), "build voice gguf");
    CHECK(build_scribe(spath, 3), "build scribe gguf");
    CHECK(build_ear(epath), "build ear gguf");

    const char * err = NULL;
    ore_model *        vm = ore_model_open(vpath, &err);
    ore_scribe_model * sm = ore_scribe_model_open(spath, &err);
    ore_ear_model *    em = ore_ear_model_open(epath, &err);
    CHECK(vm && sm && em, "open synthetic models: %s", err ? err : "?");
    if (!vm || !sm || !em) return 1;

    ore_session * vs = ore_session_open(vm, 2);
    ore_scribe *  sc = ore_scribe_open(sm, 2);
    ore_ear *     ea = ore_ear_open(em, 2);
    CHECK(vs && sc && ea, "open sessions");

    const int N   = 4 * 16000;
    float *   pcm = make_clip(N);

    // 1. Incremental mel stream (prefix + chunked + scaled mismatch fallback) == batch mel (0.0 exact diff)
    {
        const int nf  = ore_mel_frames(&vm->mel, N);
        float *   ref = (float *) malloc((size_t) vm->n_mels * (size_t) nf * sizeof(float));
        float *   inc = (float *) malloc((size_t) vm->n_mels * (size_t) nf * sizeof(float));
        CHECK(ore_mel_compute_pool(&vm->mel, pcm, N, ref, vs->pool), "batch mel");
        ore_mel_stream ms;
        ore_mel_stream_init(&ms, &vm->mel);
        for (int k = 1600; k < N; k += 2400) CHECK(ore_mel_stream_feed(&ms, pcm, k, vs->pool), "mel feed");
        CHECK(ore_mel_stream_finish(&ms, pcm, N, inc, vs->pool), "mel finish");
        float max_d = 0.0f;
        for (int i = 0; i < vm->n_mels * nf; ++i) {
            const float d = fabsf(ref[i] - inc[i]);
            if (d > max_d) max_d = d;
        }
        CHECK(max_d == 0.0f, "incremental mel max_diff=%g (expected 0.0)", max_d);

        // 1b. Chunked 50 ms incremental feed (zero PCM copy) == batch mel (0.0 exact diff)
        ore_mel_stream_reset(&ms);
        for (int off = 0; off < N - 300; off += 800) {
            const int take = (off + 800 <= N - 300) ? 800 : (N - 300 - off);
            CHECK(ore_mel_stream_feed_chunk(&ms, pcm + off, take, NULL), "mel feed chunk");
        }
        CHECK(ms.done_frames > 100, "chunked mel made progress (%d frames)", ms.done_frames);
        CHECK(ore_mel_stream_finish(&ms, pcm, N, inc, vs->pool), "chunked mel finish");
        max_d = 0.0f;
        for (int i = 0; i < vm->n_mels * nf; ++i) {
            const float d = fabsf(ref[i] - inc[i]);
            if (d > max_d) max_d = d;
        }
        CHECK(max_d == 0.0f, "chunked mel max_diff=%g (expected 0.0)", max_d);

        // 1c. Quiet-speech gain mismatch auto-fallback: feed raw chunks, finish with 2.5x scaled PCM
        float * scaled = (float *) malloc((size_t) N * sizeof(float));
        for (int i = 0; i < N; ++i) scaled[i] = pcm[i] * 2.5f;
        CHECK(ore_mel_compute_pool(&vm->mel, scaled, N, ref, vs->pool), "scaled batch mel");
        ore_mel_stream_reset(&ms);
        for (int off = 0; off < N; off += 800) {
            const int take = (off + 800 <= N) ? 800 : (N - off);
            CHECK(ore_mel_stream_feed_chunk(&ms, pcm + off, take, NULL), "raw chunk before scaled finish");
        }
        CHECK(ore_mel_stream_finish(&ms, scaled, N, inc, vs->pool), "scaled mismatch finish");
        max_d = 0.0f;
        for (int i = 0; i < vm->n_mels * nf; ++i) {
            const float d = fabsf(ref[i] - inc[i]);
            if (d > max_d) max_d = d;
        }
        CHECK(max_d == 0.0f, "scaled mismatch fallback max_diff=%g (expected 0.0)", max_d);
        free(scaled);

        // 1d. Dropped mid-stream chunk between 1 s marks (e.g. offset 32800..33600) must
        // be caught by the exact 64-bit hash and never shift mel frames.
        CHECK(ore_mel_compute_pool(&vm->mel, pcm, N, ref, vs->pool), "drop-ref batch mel");
        ore_mel_stream_reset(&ms);
        for (int off = 0; off < 44000; off += 800) {
            if (off == 32800) continue;  // simulate a dropped 50 ms live chunk
            const int take = (off + 800 <= 44000) ? 800 : (44000 - off);
            CHECK(ore_mel_stream_feed_chunk(&ms, pcm + off, take, NULL), "chunk with gap");
        }
        CHECK(ore_mel_stream_finish(&ms, pcm, N, inc, vs->pool), "gap fallback finish");
        max_d = 0.0f;
        for (int i = 0; i < vm->n_mels * nf; ++i) {
            const float d = fabsf(ref[i] - inc[i]);
            if (d > max_d) max_d = d;
        }
        CHECK(max_d == 0.0f, "dropped-chunk fallback max_diff=%g (expected 0.0)", max_d);

        ore_mel_stream_free(&ms);
        free(ref); free(inc);
    }

    // 2. Scribe GPU subsampling + 32-token speculative decoder == CPU reference
    {
        ore_scribe * sc_cpu = ore_scribe_open(sm, 2);
        ore_scribe_set_gpu_enabled(sc_cpu, 0);
        CHECK(ore_scribe_run(sc_cpu, pcm, N, "en") == ORE_OK, "scribe cpu run");
        char cpu_txt[2048];
        snprintf(cpu_txt, sizeof(cpu_txt), "%s", ore_scribe_text(sc_cpu));
        CHECK(ore_scribe_run(sc, pcm, N, "en") == ORE_OK, "scribe gpu run");
        CHECK(strcmp(cpu_txt, ore_scribe_text(sc)) == 0, "scribe gpu != cpu: '%s' vs '%s'",
              ore_scribe_text(sc), cpu_txt);
        ore_scribe_expect(sc, cpu_txt);
        CHECK(ore_scribe_run(sc, pcm, N, "en") == ORE_OK, "scribe gpu expect run");
        CHECK(strcmp(cpu_txt, ore_scribe_text(sc)) == 0, "scribe gpu expect != cpu");
        ore_scribe_close(sc_cpu);
    }

    // 3. Voice + Scribe: WHOLE_PIPELINED == IN_TURN (including score_span, words, tokens, cuts)
    {
        ore_session_set_cut(vs, 1, 1);
        ore_team_config cfg;
        ore_team_config_default(&cfg, ORE_TEAM_IN_TURN);
        ore_team * tm = ore_team_open(vs, sc, NULL, &cfg);
        CHECK(ore_team_finish(tm, pcm, N, "en") == ORE_OK, "team in-turn");
        char ref_v[2048], ref_s[2048];
        snprintf(ref_v, sizeof(ref_v), "%s", ore_team_voice_text(tm));
        snprintf(ref_s, sizeof(ref_s), "%s", ore_team_second_text(tm));
        const int ref_wc = ore_word_count(vs);
        const int ref_tc = ore_token_count(vs);
        float     ref_sc = 0.0f;
        const ore_status ref_ss = ore_score_span(vs, ref_v, 0, 4000, &ref_sc);

        ore_team_config_default(&cfg, ORE_TEAM_WHOLE_PIPELINED);
        ore_team_set_config(tm, &cfg);
        ore_team_reset(tm);
        for (int k = 3200; k < N; k += 3200) CHECK(ore_team_feed(tm, pcm, k) == ORE_OK, "team feed");
        CHECK(ore_team_finish(tm, pcm, N, "en") == ORE_OK, "team pipelined");
        CHECK(strcmp(ref_v, ore_team_voice_text(tm)) == 0, "pipelined voice mismatch");
        CHECK(strcmp(ref_s, ore_team_second_text(tm)) == 0, "pipelined scribe mismatch");
        CHECK(ore_word_count(vs) == ref_wc && ore_token_count(vs) == ref_tc, "word/token count mismatch");
        float got_sc = 0.0f;
        const ore_status got_ss = ore_score_span(vs, ref_v, 0, 4000, &got_sc);
        CHECK(got_ss == ref_ss && (ref_ss != ORE_OK || fabsf(got_sc - ref_sc) < 1e-4f),
              "ore_score_span mismatch: %d/%f vs %d/%f", got_ss, got_sc, ref_ss, ref_sc);
        // Resetting incremental mel for a next take must not disturb score_span of the previous take.
        ore_session_reset_mel(vs);
        float after_reset_sc = 0.0f;
        CHECK(ore_score_span(vs, ref_v, 0, 4000, &after_reset_sc) == got_ss &&
              (got_ss != ORE_OK || fabsf(after_reset_sc - got_sc) < 1e-6f),
              "ore_session_reset_mel disturbed ore_score_span");
        ore_session_set_cut(vs, 0, 0);
        ore_team_close(tm);
    }

    // 4. Voice + Ear: WHOLE_PIPELINED == IN_TURN
    {
        ore_team_config cfg;
        ore_team_config_default(&cfg, ORE_TEAM_IN_TURN);
        ore_team * te = ore_team_open(vs, NULL, ea, &cfg);
        CHECK(ore_team_finish(te, pcm, N, "ru") == ORE_OK, "ear in-turn");
        char ref_v[2048], ref_e[2048];
        snprintf(ref_v, sizeof(ref_v), "%s", ore_team_voice_text(te));
        snprintf(ref_e, sizeof(ref_e), "%s", ore_team_second_text(te));

        ore_team_config_default(&cfg, ORE_TEAM_WHOLE_PIPELINED);
        ore_team_set_config(te, &cfg);
        ore_team_reset(te);
        for (int k = 3200; k < N; k += 3200) CHECK(ore_team_feed(te, pcm, k) == ORE_OK, "ear team feed");
        CHECK(ore_team_finish(te, pcm, N, "ru") == ORE_OK, "ear pipelined");
        CHECK(strcmp(ref_v, ore_team_voice_text(te)) == 0, "ear team voice mismatch");
        CHECK(strcmp(ref_e, ore_team_second_text(te)) == 0, "ear team ear mismatch");
        ore_team_close(te);
    }

    // 5. Safe Pause-Reset (ORE_TEAM_PAUSE_READAHEAD) on 6.5 s two-clause clip
    {
        const int Np = 16000 * 6 + 8000;
        float *   pp = (float *) calloc((size_t) Np, sizeof(float));
        float *   s1 = make_clip(38400);
        float *   s2 = make_clip(40000);
        memcpy(pp, s1, 38400 * sizeof(float));
        memcpy(pp + 38400 + 12800, s2, 40000 * sizeof(float));  // 0.8 s silence pause
        free(s1); free(s2);

        // 5a. Safe Seam Gate accepts a sentence ending in '.' on Voice + pause split
        ore_team_config cfg;
        ore_team_config_default(&cfg, ORE_TEAM_PAUSE_READAHEAD);
        ore_team * tv = ore_team_open(vs, NULL, NULL, &cfg);
        ore_team_reset(tv);
        for (int k = 3200; k < Np; k += 3200) CHECK(ore_team_feed(tv, pp, k) == ORE_OK, "pause voice feed");
        CHECK(ore_team_finish(tv, pp, Np, "en") == ORE_OK, "pause voice finish");
        ore_team_timings tms;
        ore_team_last_timings(tv, &tms);
        CHECK(tms.pause_splits >= 1 || tms.pause_rereads >= 1,
              "expected voice pause split or safe re-read (sp=%d rr=%d)", tms.pause_splits, tms.pause_rereads);
        ore_team_close(tv);

        // 5b. Voice + Scribe pause-reset executes cleanly without crash/OOM
        cfg.pause_safe_gate = 0;
        ore_team * tm = ore_team_open(vs, sc, NULL, &cfg);
        ore_team_reset(tm);
        for (int k = 3200; k < Np; k += 3200) CHECK(ore_team_feed(tm, pp, k) == ORE_OK, "pause feed");
        CHECK(ore_team_finish(tm, pp, Np, "en") == ORE_OK, "pause finish");
        ore_team_last_timings(tm, &tms);
        CHECK(tms.pause_splits >= 1, "expected voice+scribe pause split (sp=%d)", tms.pause_splits);
        ore_team_close(tm);
        free(pp);
    }

    // 6. ORHINT01 Hints ON/OFF + Voice Lock (FiLM + FDDT) parity through ore_team
    {
        size_t    hsz  = 0;
        uint8_t * hbuf = make_orhint_i8(256, 32, &hsz);
        CHECK(ore_model_load_hints_memory(vm, hbuf, hsz, &err) == ORE_OK, "load hints memory");
        free(hbuf);
        const int T_h = 64;
        float     evec[64 * 32];
        for (int i = 0; i < T_h * 32; ++i) evec[i] = 0.6f * sinf((float) (i + 1) * 0.13f);
        float emb[256], fddt[64 * 4];
        for (int i = 0; i < 256; ++i) emb[i] = 0.1f * cosf((float) (i + 1) * 0.09f);
        for (int t = 0; t < 64; ++t) { fddt[4 * t] = 0.8f; fddt[4 * t + 1] = 0.1f; fddt[4 * t + 2] = 0.05f; fddt[4 * t + 3] = 0.05f; }

        CHECK(ore_session_set_hints(vs, evec, T_h, 32) == ORE_OK, "set hints");
        CHECK(ore_session_set_speaker_cond(vs, emb, fddt, 64) == ORE_OK, "set speaker cond");

        ore_team_config cfg;
        ore_team_config_default(&cfg, ORE_TEAM_IN_TURN);
        ore_team * tm = ore_team_open(vs, sc, NULL, &cfg);
        CHECK(ore_team_finish(tm, pcm, N, "en") == ORE_OK, "hints+ts in-turn");
        char ref_v[2048], ref_s[2048];
        snprintf(ref_v, sizeof(ref_v), "%s", ore_team_voice_text(tm));
        snprintf(ref_s, sizeof(ref_s), "%s", ore_team_second_text(tm));

        ore_team_config_default(&cfg, ORE_TEAM_WHOLE_PIPELINED);
        ore_team_set_config(tm, &cfg);
        ore_team_reset(tm);
        for (int k = 3200; k < N; k += 3200) ore_team_feed(tm, pcm, k);
        CHECK(ore_team_finish(tm, pcm, N, "en") == ORE_OK, "hints+ts pipelined");
        CHECK(strcmp(ref_v, ore_team_voice_text(tm)) == 0, "hints+ts voice mismatch");
        CHECK(strcmp(ref_s, ore_team_second_text(tm)) == 0, "hints+ts scribe mismatch");

        ore_session_set_hints(vs, NULL, 0, 0);
        ore_session_set_speaker_cond(vs, NULL, NULL, 0);
        ore_team_close(tm);
    }

    // 7. Cancel / abort returns ORE_ERR_ABORTED cleanly and leaves subsequent run intact
    {
        int flag = 1;
        ore_session_set_abort(vs, abort_always, &flag);
        ore_scribe_set_abort(sc, abort_always, &flag);
        ore_team_config cfg;
        ore_team_config_default(&cfg, ORE_TEAM_WHOLE_PIPELINED);
        ore_team * tm = ore_team_open(vs, sc, NULL, &cfg);
        CHECK(ore_team_finish(tm, pcm, N, "en") == ORE_ERR_ABORTED, "aborted team must return ORE_ERR_ABORTED");
        flag = 0;
        ore_session_set_abort(vs, NULL, NULL);
        ore_scribe_set_abort(sc, NULL, NULL);
        CHECK(ore_team_finish(tm, pcm, N, "en") == ORE_OK, "run after abort must succeed");
        ore_team_close(tm);
    }

    // 8. Job 1: ore_team sets must_speak when Voice spoke, never when Voice is silent
    {
        CHECK(ore_scribe_run(sc, pcm, N, "en") == ORE_OK && sc->timings.pieces > 0, "natural scribe run");
        const int orig_end   = sm->end;
        const int natural_t0 = sc->pieces[sm->n_prompt + 1];
        sm->end              = natural_t0;  // force empty pass-1 (EOS at token 0)

        // 8a. Voice speaks ("Hello.") -> ore_team WHOLE_PIPELINED and IN_TURN retry Scribe from same encoder
        ore_team_config cfg;
        ore_team_config_default(&cfg, ORE_TEAM_WHOLE_PIPELINED);
        ore_team * tm = ore_team_open(vs, sc, NULL, &cfg);
        CHECK(ore_team_finish(tm, pcm, N, "en") == ORE_OK, "team must_speak pipelined");
        CHECK(ore_team_voice_text(tm)[0] != 0, "voice should speak in must_speak test");
        CHECK(sc->timings.pieces > 0 && sc->pieces[sm->n_prompt + 1] != natural_t0,
              "scribe must retry and forbid EOS as first token when voice spoke (pipelined: pieces=%d t0=%d)",
              sc->timings.pieces, sc->pieces[sm->n_prompt + 1]);
        const int pipe_t0 = sc->pieces[sm->n_prompt + 1];
        char pipe_txt[1024];
        snprintf(pipe_txt, sizeof(pipe_txt), "%s", ore_team_second_text(tm));

        ore_team_config_default(&cfg, ORE_TEAM_IN_TURN);
        ore_team_set_config(tm, &cfg);
        CHECK(ore_team_finish(tm, pcm, N, "en") == ORE_OK, "team must_speak in-turn");
        CHECK(sc->timings.pieces > 0 && sc->pieces[sm->n_prompt + 1] == pipe_t0 &&
              strcmp(pipe_txt, ore_team_second_text(tm)) == 0,
              "must_speak pipelined != in-turn: t0=%d/%d '%s' vs '%s'",
              pipe_t0, sc->pieces[sm->n_prompt + 1], pipe_txt, ore_team_second_text(tm));

        // 8b. Voice silent (blank-dominant Voice model) -> silence MUST stay silent
        const char * svpath = "team_voice_silent.gguf";
        CHECK(build_voice(svpath, 1), "build silent voice gguf");
        ore_model * svm = ore_model_open(svpath, &err);
        ore_session * svs = svm ? ore_session_open(svm, 2) : NULL;
        CHECK(svm && svs, "open silent voice");
        if (svs) {
            ore_team_config_default(&cfg, ORE_TEAM_WHOLE_PIPELINED);
            ore_team * stm = ore_team_open(svs, sc, NULL, &cfg);
            CHECK(ore_team_finish(stm, pcm, N, "en") == ORE_OK, "team silent finish");
            CHECK(ore_team_voice_text(stm)[0] == 0, "voice should be silent on blank-dominant model");
            CHECK(ore_team_second_text(stm)[0] == 0 && sc->timings.pieces == 0,
                  "scribe must stay silent when voice wrote nothing (pieces=%d)", sc->timings.pieces);
            ore_team_close(stm);
            ore_session_close(svs);
            ore_model_close(svm);
        }
        remove(svpath);

        sm->end = orig_end;
        ore_team_close(tm);
    }

    // 9. Job 2: Taught Russian Ear (OREARLK1 Voice Lock) in ore_team (WHOLE_PIPELINED + PAUSE_READAHEAD + OFF parity)
    {
        // Untaught reference before loading sidecar
        ore_team_config cfg;
        ore_team_config_default(&cfg, ORE_TEAM_WHOLE_PIPELINED);
        ore_team * te = ore_team_open(vs, NULL, ea, &cfg);
        CHECK(ore_team_finish(te, pcm, N, "ru") == ORE_OK, "ear untaught before lock");
        char untaught_e[2048];
        snprintf(untaught_e, sizeof(untaught_e), "%s", ore_team_second_text(te));

        size_t    lsz  = 0;
        uint8_t * lbuf = make_ear_lock_f32(em, &lsz);
        CHECK(ore_ear_model_load_lock_memory(em, lbuf, lsz, &err) == ORE_OK,
              "load synthetic orearlk: %s", err ? err : "?");
        free(lbuf);
        CHECK(ore_ear_model_has_lock(em) == 1, "ear model has lock");

        float emb[256], fddt[100 * 4];
        for (int i = 0; i < 256; ++i) emb[i] = 0.25f * sinf((float) (i + 1) * 0.17f);
        for (int t = 0; t < 100; ++t) {
            fddt[4 * t + 0] = 0.7f;
            fddt[4 * t + 1] = 0.6f;
            fddt[4 * t + 2] = -0.8f;
            fddt[4 * t + 3] = 1.0f;
        }

        // 9a. Taught IN_TURN == Taught WHOLE_PIPELINED (text + ore_ear_word times & certainties)
        CHECK(ore_team_set_speaker_cond(te, emb, fddt, 50) == ORE_OK, "team set speaker cond");
        ore_team_config_default(&cfg, ORE_TEAM_IN_TURN);
        ore_team_set_config(te, &cfg);
        CHECK(ore_team_finish(te, pcm, N, "ru") == ORE_OK, "taught ear in-turn");
        char ref_v[2048], ref_e[2048];
        snprintf(ref_v, sizeof(ref_v), "%s", ore_team_voice_text(te));
        snprintf(ref_e, sizeof(ref_e), "%s", ore_team_second_text(te));
        const int ref_ewc = ore_team_ear_word_count(te);
        ore_ear_word ref_w0 = { 0 };
        if (ref_ewc > 0) CHECK(ore_team_ear_word_at(te, 0, &ref_w0) == 1, "ref ear word 0");
        char ref_w0_txt[128] = { 0 };
        if (ref_ewc > 0 && ref_w0.text) snprintf(ref_w0_txt, sizeof(ref_w0_txt), "%s", ref_w0.text);

        ore_team_config_default(&cfg, ORE_TEAM_WHOLE_PIPELINED);
        ore_team_set_config(te, &cfg);
        ore_team_reset(te);
        for (int k = 3200; k < N; k += 3200) CHECK(ore_team_feed(te, pcm, k) == ORE_OK, "taught ear feed");
        CHECK(ore_team_finish(te, pcm, N, "ru") == ORE_OK, "taught ear pipelined");
        CHECK(strcmp(ref_v, ore_team_voice_text(te)) == 0, "taught voice mismatch");
        CHECK(strcmp(ref_e, ore_team_second_text(te)) == 0, "taught ear mismatch");
        CHECK(ore_team_ear_word_count(te) == ref_ewc, "taught ear word count mismatch: %d vs %d",
              ore_team_ear_word_count(te), ref_ewc);
        if (ref_ewc > 0) {
            ore_ear_word got_w0 = { 0 };
            CHECK(ore_team_ear_word_at(te, 0, &got_w0) == 1 && strcmp(got_w0.text, ref_w0_txt) == 0 &&
                      fabsf(got_w0.begin - ref_w0.begin) < 1e-5f && fabsf(got_w0.certainty - ref_w0.certainty) < 1e-5f,
                  "taught ear word 0 mismatch");
        }

        // 9b. Clearing conditioning restores bit-exact untaught output AND keeps lock_folded cache for repeat
        CHECK(ore_team_set_speaker_cond(te, NULL, NULL, 0) == ORE_OK, "clear team speaker cond");
        CHECK(ore_team_finish(te, pcm, N, "ru") == ORE_OK, "ear cleared finish");
        CHECK(strcmp(untaught_e, ore_team_second_text(te)) == 0, "cleared ear != untaught");
        CHECK(ea->lock.folded_valid == 1, "lock_folded cache should survive clear until trim");
        CHECK(ore_team_set_speaker_cond(te, emb, fddt, 50) == ORE_OK &&
              ore_team_finish(te, pcm, N, "ru") == ORE_OK &&
              strcmp(ref_e, ore_team_second_text(te)) == 0,
              "repeat taught ear after clear must match ref");
        ore_ear_trim(ea);
        CHECK(ea->lock.folded_valid == 0, "ore_ear_trim must free lock_folded cache");

        // 9c. Taught Ear in PAUSE_READAHEAD slices fddt at pause boundary and shifts word timestamps
        const int Np = 16000 * 6 + 8000;
        float *   pp = (float *) calloc((size_t) Np, sizeof(float));
        float *   s1 = make_clip(38400);
        float *   s2 = make_clip(40000);
        memcpy(pp, s1, 38400 * sizeof(float));
        memcpy(pp + 38400 + 12800, s2, 40000 * sizeof(float));
        free(s1); free(s2);
        ore_team_config_default(&cfg, ORE_TEAM_PAUSE_READAHEAD);
        cfg.pause_safe_gate = 0;  // synthetic random tokens lack '.' — verify pause slicing & shifted words
        ore_team_set_config(te, &cfg);
        ore_team_reset(te);
        CHECK(ore_team_set_speaker_cond(te, emb, fddt, 82) == ORE_OK, "pause set speaker cond");
        for (int k = 3200; k < Np; k += 3200) CHECK(ore_team_feed(te, pp, k) == ORE_OK, "taught pause feed");
        CHECK(ore_team_finish(te, pp, Np, "ru") == ORE_OK, "taught pause finish");
        ore_team_timings ptms;
        ore_team_last_timings(te, &ptms);
        CHECK(ptms.pause_splits >= 1, "expected taught ear pause split (sp=%d)", ptms.pause_splits);
        const int pwc = ore_team_ear_word_count(te);
        CHECK(pwc > 0, "expected ear words across pause split");
        if (pwc > 1) {
            ore_ear_word first_w = { 0 }, last_w = { 0 };
            CHECK(ore_team_ear_word_at(te, 0, &first_w) == 1 && ore_team_ear_word_at(te, pwc - 1, &last_w) == 1 &&
                      last_w.begin >= first_w.begin,
                  "shifted ear word times must be non-decreasing (%f -> %f)", first_w.begin, last_w.begin);
        }
        free(pp);

        CHECK(ore_team_set_speaker_cond(te, NULL, NULL, 0) == ORE_OK, "cleanup clear speaker cond");
        CHECK(ore_ear_model_load_lock(em, NULL, NULL) == ORE_OK, "detach synthetic orearlk");
        ore_team_close(te);
    }

    // 10. Taught English Scribe with Voice Lock in ore_team (pre-run + listen_again + clear/cache/trim + pause slice)
    {
        size_t    slk_sz = 0;
        uint8_t * slk_b  = make_scribe_lock_f32(sm, &slk_sz);
        const char * lerr = NULL;
        CHECK(ore_scribe_model_load_lock_memory(sm, slk_b, slk_sz, &lerr) == ORE_OK && ore_scribe_model_has_lock(sm),
              "load synthetic scribe orearlk: %s", lerr ? lerr : "?");
        free(slk_b);

        float emb[256], fddt[100 * 4];
        for (int i = 0; i < 256; ++i) emb[i] = 0.04f * (float) ((i % 13) - 6);
        for (int f = 0; f < 100; ++f) {
            fddt[f * 4 + 0] = 0.55f;
            fddt[f * 4 + 1] = 0.65f;
            fddt[f * 4 + 2] = 0.1f;
            fddt[f * 4 + 3] = (f % 3 == 0) ? 2.0f : 1.0f;  // voiced=2 tests min(voiced, 1)
        }

        ore_team_config cfg;
        ore_team_config_default(&cfg, ORE_TEAM_IN_TURN);
        ore_team * ts = ore_team_open(vs, sc, NULL, &cfg);
        CHECK(ts != NULL, "open team for taught scribe");

        // Untaught reference while lock is loaded but conditioning is off.
        CHECK(ore_team_set_speaker_cond(ts, NULL, NULL, 0) == ORE_OK, "clear scribe team cond");
        CHECK(ore_team_finish(ts, pcm, N, "en") == ORE_OK, "untaught scribe in-turn");
        char untaught_s[2048];
        snprintf(untaught_s, sizeof(untaught_s), "%s", ore_team_second_text(ts));

        // 10a. Taught IN_TURN == Taught WHOLE_PIPELINED (overlaps scribe encode_mel + voice decode + listen_again)
        CHECK(ore_team_set_speaker_cond(ts, emb, fddt, 50) == ORE_OK, "set scribe team cond");
        CHECK(ore_team_finish(ts, pcm, N, "en") == ORE_OK, "taught scribe in-turn");
        char ref_v[2048], ref_s[2048];
        snprintf(ref_v, sizeof(ref_v), "%s", ore_team_voice_text(ts));
        snprintf(ref_s, sizeof(ref_s), "%s", ore_team_second_text(ts));

        ore_team_config_default(&cfg, ORE_TEAM_WHOLE_PIPELINED);
        ore_team_set_config(ts, &cfg);
        ore_team_reset(ts);
        for (int k = 3200; k < N; k += 3200) CHECK(ore_team_feed(ts, pcm, k) == ORE_OK, "taught scribe feed");
        CHECK(ore_team_finish(ts, pcm, N, "en") == ORE_OK, "taught scribe pipelined");
        CHECK(strcmp(ref_v, ore_team_voice_text(ts)) == 0, "taught scribe voice mismatch");
        CHECK(strcmp(ref_s, ore_team_second_text(ts)) == 0, "taught scribe pipelined != in-turn");

        // 10b. Clear keeps folded cache & restores exact untaught text; repeat hits cache; trim frees cache.
        const uint64_t rev0 = sc->lock.folded_rev;
        CHECK(ore_team_set_speaker_cond(ts, NULL, NULL, 0) == ORE_OK, "clear taught scribe");
        CHECK(sc->lock.folded_valid == 1, "scribe folded cache must survive clear");
        CHECK(ore_team_finish(ts, pcm, N, "en") == ORE_OK && strcmp(untaught_s, ore_team_second_text(ts)) == 0,
              "cleared scribe != untaught");
        CHECK(ore_team_set_speaker_cond(ts, emb, fddt, 50) == ORE_OK &&
              ore_team_finish(ts, pcm, N, "en") == ORE_OK &&
              sc->lock.folded_rev == rev0 && strcmp(ref_s, ore_team_second_text(ts)) == 0,
              "repeat taught scribe must reuse folded cache and match ref");
        ore_scribe_trim(sc);
        CHECK(sc->lock.folded_valid == 0, "ore_scribe_trim must free folded cache");

        // 10c. Pause read-ahead with taught Scribe slices fddt across pause boundary cleanly.
        const int Np = 16000 * 6 + 8000;
        float *   pp = (float *) calloc((size_t) Np, sizeof(float));
        float *   s1 = make_clip(38400);
        float *   s2 = make_clip(40000);
        memcpy(pp, s1, 38400 * sizeof(float));
        memcpy(pp + 38400 + 12800, s2, 40000 * sizeof(float));
        free(s1); free(s2);
        ore_team_config_default(&cfg, ORE_TEAM_PAUSE_READAHEAD);
        cfg.pause_safe_gate = 0;
        ore_team_set_config(ts, &cfg);
        ore_team_reset(ts);
        CHECK(ore_team_set_speaker_cond(ts, emb, fddt, 82) == ORE_OK, "pause scribe set cond");
        for (int k = 3200; k < Np; k += 3200) CHECK(ore_team_feed(ts, pp, k) == ORE_OK, "pause scribe feed");
        CHECK(ore_team_finish(ts, pp, Np, "en") == ORE_OK, "pause scribe finish");
        ore_team_timings ptms;
        ore_team_last_timings(ts, &ptms);
        CHECK(ptms.pause_splits >= 1, "expected taught scribe pause split (sp=%d)", ptms.pause_splits);
        free(pp);

        CHECK(ore_team_set_speaker_cond(ts, NULL, NULL, 0) == ORE_OK, "cleanup scribe team cond");
        CHECK(ore_scribe_load_lock(sm, NULL, NULL) == ORE_OK && !ore_scribe_model_has_lock(sm), "detach scribe lock");
        ore_team_close(ts);
    }

    free(pcm);
    ore_ear_close(ea); ore_ear_model_close(em);
    ore_scribe_close(sc); ore_scribe_model_close(sm);
    ore_session_close(vs); ore_model_close(vm);
    remove(vpath); remove(spath); remove(epath);

    if (g_failures) {
        fprintf(stderr, "FAILED: %d check(s)\n", g_failures);
        return 1;
    }
    puts("ok: team");
    return 0;
}
