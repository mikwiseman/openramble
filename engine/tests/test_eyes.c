// test_eyes.c - End-to-end integration test for ore_mouth + ore_eyes + ore_hints
// across CPU and Metal.
//
// Pipeline under test:
//   synthetic 25 fps mouth frames -> ore_mouth tracker & 88x88 cutter
//   -> ore_eyes streaming encoder -> piece-by-piece ore_session_append_hints
//   -> self-test Parakeet TDT GGUF model + .orhint file (CPU and Metal).
//
// Also verifies:
//   - all-unseen frames produce bit-for-bit identical text, tokens, words, and
//     encoder floats compared to running without hints (on both Metal and CPU);
//   - compact .e1 cache is written beside .eyes only when writable, works in
//     read-only directories without writing, and recovers from a corrupt .e1;
//   - zero worker threads remain after ore_eyes_close();
//   - chunked vs whole feed parity and portable generic vs fast backend parity.
#include "../include/ore.h"
#include "../src/ore_eyes_internal.h"
#include "../src/ore_internal.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__APPLE__)
#include <mach/mach.h>
#include <time.h>
#endif

#if !defined(_WIN32)
#include <errno.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

extern ore_session * ore_session_open_kernels(const ore_model * model, int threads, const char * kernels);

static int g_checks = 0;
static int g_fails  = 0;

#define CHECK(cond, ...)                    \
    do {                                    \
        ++g_checks;                         \
        if (!(cond)) {                      \
            printf("FAILED: " __VA_ARGS__); \
            printf("\n");                   \
            ++g_fails;                      \
        }                                   \
    } while (0)

// ---- Minimal byte buffer, GGUF, ORHINT01, and EYES0001 writers --------------

typedef struct {
    uint8_t * p;
    size_t    len, cap;
} bytebuf;

static void bb_push(bytebuf * b, const void * data, size_t n) {
    if (b->len + n > b->cap) {
        size_t cap = b->cap ? b->cap * 2u : 4096u;
        while (cap < b->len + n) cap *= 2u;
        uint8_t * np = (uint8_t *) realloc(b->p, cap);
        if (!np) abort();
        b->p   = np;
        b->cap = cap;
    }
    if (data) memcpy(b->p + b->len, data, n);
    else memset(b->p + b->len, 0, n);
    b->len += n;
}
static void bb_u8(bytebuf * b, uint8_t v) { bb_push(b, &v, 1); }
static void bb_u32(bytebuf * b, uint32_t v) { bb_push(b, &v, 4); }
static void bb_i32(bytebuf * b, int32_t v) { bb_push(b, &v, 4); }
static void bb_u64(bytebuf * b, uint64_t v) { bb_push(b, &v, 8); }
static void bb_f32(bytebuf * b, float v) { bb_push(b, &v, 4); }
static void bb_str(bytebuf * b, const char * s) {
    const size_t n = strlen(s);
    bb_u64(b, (uint64_t) n);
    bb_push(b, s, n);
}
static void bb_kv_str(bytebuf * b, const char * k, const char * v) { bb_str(b, k); bb_u32(b, 8); bb_str(b, v); }
static void bb_kv_u32(bytebuf * b, const char * k, uint32_t v) { bb_str(b, k); bb_u32(b, 4); bb_u32(b, v); }
static void bb_kv_i32(bytebuf * b, const char * k, int32_t v) { bb_str(b, k); bb_u32(b, 5); bb_i32(b, v); }
static void bb_kv_f32(bytebuf * b, const char * k, float v) { bb_str(b, k); bb_u32(b, 6); bb_f32(b, v); }
static void bb_kv_bool(bytebuf * b, const char * k, int v) { bb_str(b, k); bb_u32(b, 7); bb_u8(b, v ? 1u : 0u); }

static int write_bytes_file(const char * path, const void * data, size_t n) {
    FILE * f = fopen(path, "wb");
    if (!f) return 0;
    const size_t w = fwrite(data, 1, n, f);
    fclose(f);
    return w == n;
}

static int file_exists(const char * path) {
    FILE * f = fopen(path, "rb");
    if (!f) return 0;
    fclose(f);
    return 1;
}

typedef struct {
    char      name[96];
    uint32_t  type;
    uint32_t  n_dims;
    uint64_t  dims[4];
    uint8_t * data;
    size_t    bytes;
} gg_tensor;

static void gg_add_f32(gg_tensor * arr, int * nt, const char * name, uint32_t nd,
                       uint64_t d0, uint64_t d1, uint64_t d2, uint64_t d3, const float * vals) {
    gg_tensor * t = &arr[(*nt)++];
    memset(t, 0, sizeof(*t));
    snprintf(t->name, sizeof t->name, "%s", name);
    t->type    = ORE_T_F32;
    t->n_dims  = nd;
    t->dims[0] = d0;
    t->dims[1] = d1;
    t->dims[2] = d2;
    t->dims[3] = d3;
    uint64_t n = 1;
    for (uint32_t i = 0; i < nd; ++i) n *= t->dims[i];
    t->bytes = (size_t) n * sizeof(float);
    t->data  = (uint8_t *) calloc(1, t->bytes);
    if (vals) memcpy(t->data, vals, t->bytes);
}

static int write_synth_gguf(const char * path) {
    enum { NL = 4, D = 64, NH = 2, DFF = 128, KK = 3, NMEL = 16, SC = 32, PH = 16, JH = 16, PV = 4, ND = 2 };
    gg_tensor * ts = (gg_tensor *) calloc(256, sizeof(gg_tensor));
    int         nt = 0;

    float ones_d[D], ones_sc[SC];
    for (int i = 0; i < D; ++i) ones_d[i] = 1.0f;
    for (int i = 0; i < SC; ++i) ones_sc[i] = 1.0f;

    float c0w[3 * 3 * SC], c3w[SC * SC], pre_w[(SC * (NMEL / 8)) * D], pre_b[D];
    for (int i = 0; i < 9 * SC; ++i) c0w[i] = 0.04f * sinf((float) (i + 1) * 0.31f);
    for (int i = 0; i < SC * SC; ++i) c3w[i] = (i % (SC + 1) == 0) ? 0.35f : 0.015f * cosf((float) (i + 1) * 0.17f);
    for (int i = 0; i < SC * (NMEL / 8) * D; ++i) pre_w[i] = 0.08f * sinf((float) (i + 1) * 0.13f);
    for (int i = 0; i < D; ++i) pre_b[i] = 0.03f * (float) ((i % 7) - 3);

    gg_add_f32(ts, &nt, "enc.pre_encode.conv.0.weight", 4, 3, 3, 1, SC, c0w);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.0.bias", 1, SC, 0, 0, 0, ones_sc);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.2.weight", 4, 3, 3, 1, SC, c0w);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.2.bias", 1, SC, 0, 0, 0, ones_sc);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.3.weight", 4, 1, 1, SC, SC, c3w);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.3.bias", 1, SC, 0, 0, 0, NULL);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.5.weight", 4, 3, 3, 1, SC, c0w);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.5.bias", 1, SC, 0, 0, 0, ones_sc);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.6.weight", 4, 1, 1, SC, SC, c3w);
    gg_add_f32(ts, &nt, "enc.pre_encode.conv.6.bias", 1, SC, 0, 0, 0, NULL);
    gg_add_f32(ts, &nt, "enc.pre_encode.out.weight", 2, SC * (NMEL / 8), D, 0, 0, pre_w);
    gg_add_f32(ts, &nt, "enc.pre_encode.out.bias", 1, D, 0, 0, 0, pre_b);

    float w_dff[D * DFF], w_d[D * D], w_2d[D * 2 * D], dw[KK * D];
    for (int i = 0; i < D * DFF; ++i) w_dff[i] = 0.03f * sinf((float) (i + 1) * 0.19f);
    for (int i = 0; i < D * D; ++i) w_d[i] = 0.04f * cosf((float) (i + 1) * 0.23f);
    for (int i = 0; i < D * 2 * D; ++i) w_2d[i] = 0.025f * sinf((float) (i + 1) * 0.29f);
    for (int i = 0; i < KK * D; ++i) dw[i] = 0.15f * cosf((float) (i + 1) * 0.41f);

    for (int l = 0; l < NL; ++l) {
        char n[96];
#define BN(s) (snprintf(n, sizeof n, "enc.blocks.%d." s, l), n)
        gg_add_f32(ts, &nt, BN("norm_ff1.weight"), 1, D, 0, 0, 0, ones_d);
        gg_add_f32(ts, &nt, BN("norm_ff1.bias"), 1, D, 0, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("ff1.linear1.weight"), 2, D, DFF, 0, 0, w_dff);
        gg_add_f32(ts, &nt, BN("ff1.linear2.weight"), 2, DFF, D, 0, 0, w_dff);
        gg_add_f32(ts, &nt, BN("norm_attn.weight"), 1, D, 0, 0, 0, ones_d);
        gg_add_f32(ts, &nt, BN("norm_attn.bias"), 1, D, 0, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("attn.linear_q.weight"), 2, D, D, 0, 0, w_d);
        gg_add_f32(ts, &nt, BN("attn.linear_k.weight"), 2, D, D, 0, 0, w_d);
        gg_add_f32(ts, &nt, BN("attn.linear_v.weight"), 2, D, D, 0, 0, w_d);
        gg_add_f32(ts, &nt, BN("attn.linear_out.weight"), 2, D, D, 0, 0, w_d);
        gg_add_f32(ts, &nt, BN("attn.linear_pos.weight"), 2, D, D, 0, 0, w_d);
        gg_add_f32(ts, &nt, BN("attn.pos_bias_u"), 2, D / NH, NH, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("attn.pos_bias_v"), 2, D / NH, NH, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("norm_conv.weight"), 1, D, 0, 0, 0, ones_d);
        gg_add_f32(ts, &nt, BN("norm_conv.bias"), 1, D, 0, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("conv.pointwise1.weight"), 3, 1, D, 2 * D, 0, w_2d);
        gg_add_f32(ts, &nt, BN("conv.pointwise2.weight"), 3, 1, D, D, 0, w_d);
        gg_add_f32(ts, &nt, BN("conv.depthwise.weight"), 3, KK, 1, D, 0, dw);
        gg_add_f32(ts, &nt, BN("conv.bn.weight"), 1, D, 0, 0, 0, ones_d);
        gg_add_f32(ts, &nt, BN("conv.bn.bias"), 1, D, 0, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("conv.bn.running_mean"), 1, D, 0, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("conv.bn.running_var"), 1, D, 0, 0, 0, ones_d);
        gg_add_f32(ts, &nt, BN("norm_ff2.weight"), 1, D, 0, 0, 0, ones_d);
        gg_add_f32(ts, &nt, BN("norm_ff2.bias"), 1, D, 0, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("ff2.linear1.weight"), 2, D, DFF, 0, 0, w_dff);
        gg_add_f32(ts, &nt, BN("ff2.linear2.weight"), 2, DFF, D, 0, 0, w_dff);
        gg_add_f32(ts, &nt, BN("norm_out.weight"), 1, D, 0, 0, 0, ones_d);
        gg_add_f32(ts, &nt, BN("norm_out.bias"), 1, D, 0, 0, 0, NULL);
#undef BN
    }

    float enc_w[D * JH], out_w[JH * (PV + ND)], out_b[PV + ND];
    for (int i = 0; i < D * JH; ++i) enc_w[i] = 0.25f * sinf((float) (i + 1) * 0.27f);
    for (int i = 0; i < JH * (PV + ND); ++i) out_w[i] = 0.30f * cosf((float) (i + 1) * 0.19f);
    out_b[0] = 0.4f; out_b[1] = 0.35f; out_b[2] = 0.3f; out_b[3] = 0.2f;
    out_b[4] = 0.0f; out_b[5] = 2.0f;

    gg_add_f32(ts, &nt, "pred.embed.weight", 2, PH, PV, 0, 0, NULL);
    gg_add_f32(ts, &nt, "pred.lstm.0.Wx", 2, PH, 4 * PH, 0, 0, NULL);
    gg_add_f32(ts, &nt, "pred.lstm.0.Wh", 2, PH, 4 * PH, 0, 0, NULL);
    gg_add_f32(ts, &nt, "pred.lstm.0.bias", 1, 4 * PH, 0, 0, 0, NULL);
    gg_add_f32(ts, &nt, "joint.enc.weight", 2, D, JH, 0, 0, enc_w);
    gg_add_f32(ts, &nt, "joint.enc.bias", 1, JH, 0, 0, 0, NULL);
    gg_add_f32(ts, &nt, "joint.pred.weight", 2, PH, JH, 0, 0, NULL);
    gg_add_f32(ts, &nt, "joint.pred.bias", 1, JH, 0, 0, 0, NULL);
    gg_add_f32(ts, &nt, "joint.out.weight", 2, JH, PV + ND, 0, 0, out_w);
    gg_add_f32(ts, &nt, "joint.out.bias", 1, PV + ND, 0, 0, 0, out_b);

    bytebuf  kv   = { 0 };
    uint64_t n_kv = 0;
    bb_kv_str(&kv, "general.architecture", "parakeet"); ++n_kv;
    bb_kv_str(&kv, "stt.parakeet.head_kind", "tdt"); ++n_kv;
    bb_kv_str(&kv, "stt.parakeet.encoder.att_context_style", "regular"); ++n_kv;
    bb_kv_str(&kv, "stt.parakeet.encoder.conv_norm_type", "batch_norm"); ++n_kv;
    bb_kv_str(&kv, "stt.parakeet.joint.activation", "relu"); ++n_kv;
    bb_kv_str(&kv, "stt.frontend.type", "mel"); ++n_kv;
    bb_kv_str(&kv, "stt.frontend.window", "hann"); ++n_kv;
    bb_kv_str(&kv, "stt.frontend.normalize", "per_feature"); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.encoder.n_layers", NL); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.encoder.d_model", D); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.encoder.n_heads", NH); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.encoder.d_ff", DFF); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.encoder.conv_kernel", KK); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.encoder.subsampling_factor", 8); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.encoder.subsampling_channels", SC); ++n_kv;
    bb_kv_bool(&kv, "stt.parakeet.encoder.use_bias", 0); ++n_kv;
    bb_kv_bool(&kv, "stt.parakeet.encoder.xscaling", 0); ++n_kv;
    bb_kv_i32(&kv, "stt.parakeet.encoder.att_context_left", -1); ++n_kv;
    bb_kv_i32(&kv, "stt.parakeet.encoder.att_context_right", -1); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.predictor.hidden", PH); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.predictor.n_layers", 1); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.predictor.vocab", PV); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.joint.hidden", JH); ++n_kv;
    bb_kv_u32(&kv, "stt.parakeet.joint.num_extra_outputs", ND); ++n_kv;
    bb_kv_u32(&kv, "tokenizer.ggml.blank_token_id", PV - 1); ++n_kv;
    bb_kv_u32(&kv, "stt.frontend.num_mels", NMEL); ++n_kv;
    bb_kv_u32(&kv, "stt.frontend.sample_rate", 16000); ++n_kv;
    bb_kv_u32(&kv, "stt.frontend.n_fft", 512); ++n_kv;
    bb_kv_u32(&kv, "stt.frontend.win_length", 400); ++n_kv;
    bb_kv_u32(&kv, "stt.frontend.hop_length", 160); ++n_kv;
    bb_kv_f32(&kv, "stt.frontend.f_min", 0.0f); ++n_kv;
    bb_kv_f32(&kv, "stt.frontend.f_max", 8000.0f); ++n_kv;
    bb_kv_f32(&kv, "stt.frontend.pre_emphasis", 0.97f); ++n_kv;
    bb_kv_f32(&kv, "stt.frontend.dither", 0.0f); ++n_kv;
    bb_str(&kv, "stt.parakeet.tdt.durations");
    bb_u32(&kv, 9); bb_u32(&kv, 4); bb_u64(&kv, ND); bb_u32(&kv, 0); bb_u32(&kv, 1); ++n_kv;
    bb_str(&kv, "tokenizer.ggml.tokens");
    bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, PV);
    bb_str(&kv, "\xe2\x96\x81" "cat"); bb_str(&kv, "\xe2\x96\x81" "dog");
    bb_str(&kv, "\xe2\x96\x81" "sun"); bb_str(&kv, "<blk>");
    ++n_kv;

    bytebuf out = { 0 };
    bb_push(&out, "GGUF", 4);
    bb_u32(&out, 3);
    bb_u64(&out, (uint64_t) nt);
    bb_u64(&out, n_kv);
    bb_push(&out, kv.p, kv.len);
    free(kv.p);

    uint64_t data_off = 0;
    for (int i = 0; i < nt; ++i) {
        bb_str(&out, ts[i].name);
        bb_u32(&out, ts[i].n_dims);
        for (uint32_t d = 0; d < ts[i].n_dims; ++d) bb_u64(&out, ts[i].dims[d]);
        bb_u32(&out, ts[i].type);
        bb_u64(&out, data_off);
        data_off = (data_off + ts[i].bytes + 31u) & ~(uint64_t) 31u;
    }
    while (out.len & 31u) bb_u8(&out, 0);
    for (int i = 0; i < nt; ++i) {
        bb_push(&out, ts[i].data, ts[i].bytes);
        while (out.len & 31u) bb_u8(&out, 0);
        free(ts[i].data);
    }
    free(ts);
    const int ok = write_bytes_file(path, out.p, out.len);
    free(out.p);
    return ok;
}

static uint32_t crc32_ieee(const uint8_t * data, size_t len) {
    static const uint32_t tbl[16] = {
        0x00000000u, 0x1db71064u, 0x3b6e20c8u, 0x26d930acu,
        0x76dc4190u, 0x6b6b51f4u, 0x4db26158u, 0x5005713cu,
        0xedb88320u, 0xf00f9344u, 0xd6d6a3e8u, 0xcb61b38cu,
        0x9b64c2b0u, 0x86d3d2d4u, 0xa00ae278u, 0xbdbdf21cu,
    };
    uint32_t crc = 0xffffffffu;
    for (size_t i = 0; i < len; ++i) {
        crc ^= data[i];
        crc = (crc >> 4) ^ tbl[crc & 0x0fu];
        crc = (crc >> 4) ^ tbl[crc & 0x0fu];
    }
    return crc ^ 0xffffffffu;
}

static size_t align64(size_t n) { return (n + 63u) & ~(size_t) 63u; }

static int write_synth_orhint(const char * path, int d_model, int hint_dim) {
    const int   lidx[2]   = { 0, 2 };
    const float scales[2] = { 0.85f, -0.65f };
    const size_t scale_bytes  = align64((size_t) d_model * sizeof(float));
    const size_t w_bytes      = (size_t) d_model * (size_t) hint_dim;
    const size_t layer_stride = align64(scale_bytes + w_bytes);
    const size_t data_start   = align64(32u + 2u * 16u);
    const size_t total        = data_start + 2u * layer_stride;
    uint8_t *    buf          = (uint8_t *) calloc(1, total);
    if (!buf) abort();

    memcpy(buf, "ORHINT01", 8);
    const uint32_t flags = ORE_HINT_FLAG_DATA_CRC32;
    const uint32_t u_dm  = (uint32_t) d_model;
    const uint32_t u_hd  = (uint32_t) hint_dim;
    const uint32_t u_nl  = 2u;
    const uint32_t u_dt  = (uint32_t) ORE_HINT_I8;
    memcpy(buf + 8, &flags, 4);
    memcpy(buf + 12, &u_dm, 4);
    memcpy(buf + 16, &u_hd, 4);
    memcpy(buf + 20, &u_nl, 4);
    memcpy(buf + 24, &u_dt, 4);

    for (int k = 0; k < 2; ++k) {
        uint8_t *      ent = buf + 32u + (size_t) k * 16u;
        const uint32_t li  = (uint32_t) lidx[k];
        const float    sc  = scales[k];
        const uint64_t off = (uint64_t) k * (uint64_t) layer_stride;
        memcpy(ent, &li, 4);
        memcpy(ent + 4, &sc, 4);
        memcpy(ent + 8, &off, 8);

        uint8_t * dst     = buf + data_start + (size_t) off;
        float *   rscales = (float *) dst;
        int8_t *  wq      = (int8_t *) (dst + scale_bytes);
        for (int r = 0; r < d_model; ++r) {
            rscales[r] = 0.006f;
            for (int c = 0; c < hint_dim; ++c) {
                const float v = sinf((float) ((k + 1) * 131 + r * 37 + c * 17) * 0.23f);
                int         q = (int) llround((double) (v * 110.0f));
                if (q < -127) q = -127;
                if (q > 127) q = 127;
                wq[(size_t) r * (size_t) hint_dim + (size_t) c] = (int8_t) q;
            }
        }
    }

    const uint32_t crc = crc32_ieee(buf + data_start, total - data_start);
    memcpy(buf + 28, &crc, 4);
    const int ok = write_bytes_file(path, buf, total);
    free(buf);
    return ok;
}

typedef struct {
    bytebuf js;
    bytebuf blob;
    int     first;
    uint32_t rng;
} eyes_writer_t;

static float ew_next_f32(eyes_writer_t * w, float scale) {
    w->rng = w->rng * 1664525u + 1013904223u;
    const float u = (float) ((int32_t) (w->rng >> 8) - (1 << 23)) / (float) (1 << 23);
    return u * scale;
}

static void ew_add_tensor(eyes_writer_t * w, const char * name, int ndim, int d0, int d1, int d2, float scale) {
    const size_t off = w->blob.len;
    char         entry[256];
    if (ndim == 1) {
        snprintf(entry, sizeof entry, "%s{\"n\":\"%s\",\"s\":[%d],\"o\":%zu}",
                 w->first ? "" : ",", name, d0, off);
    } else if (ndim == 2) {
        snprintf(entry, sizeof entry, "%s{\"n\":\"%s\",\"s\":[%d,%d],\"o\":%zu}",
                 w->first ? "" : ",", name, d0, d1, off);
    } else {
        snprintf(entry, sizeof entry, "%s{\"n\":\"%s\",\"s\":[%d,%d,%d],\"o\":%zu}",
                 w->first ? "" : ",", name, d0, d1, d2, off);
    }
    w->first = 0;
    bb_push(&w->js, entry, strlen(entry));

    size_t n = (size_t) d0;
    if (ndim >= 2) n *= (size_t) d1;
    if (ndim >= 3) n *= (size_t) d2;
    for (size_t i = 0; i < n; ++i) {
        bb_f32(&w->blob, ew_next_f32(w, scale));
    }
}

static int write_synth_eyes_model(const char * path, int D) {
    const int C[3] = { 16, 32, 64 };
    const int N[3] = { 1, 1, 1 };
    const int K[3] = { 5, 5, 3 };
    const int TB   = 2;

    eyes_writer_t w;
    memset(&w, 0, sizeof(w));
    w.first = 1;
    w.rng   = 0x243f6a88u;

    char hdr[160];
    snprintf(hdr, sizeof hdr, "{\"C\":[%d,%d,%d],\"N\":[%d,%d,%d],\"K\":[%d,%d,%d],\"D\":%d,\"TB\":%d,\"t\":[",
             C[0], C[1], C[2], N[0], N[1], N[2], K[0], K[1], K[2], D, TB);
    bb_push(&w.js, hdr, strlen(hdr));

    ew_add_tensor(&w, "stem.w", 2, C[0], 80, 0, 0.14f);
    ew_add_tensor(&w, "stem.b", 1, C[0], 0, 0, 0.05f);
    ew_add_tensor(&w, "down1.w", 2, C[1], 4 * C[0], 0, 0.12f);
    ew_add_tensor(&w, "down1.b", 1, C[1], 0, 0, 0.04f);
    ew_add_tensor(&w, "down2.w", 2, C[2], 9 * C[1], 0, 0.08f);
    ew_add_tensor(&w, "down2.b", 1, C[2], 0, 0, 0.04f);

    for (int g = 0; g < 3; ++g) {
        for (int bi = 0; bi < N[g]; ++bi) {
            char n1[32], n2[32];
            snprintf(n1, sizeof n1, "s%d.%d.dw.w", g, bi);
            snprintf(n2, sizeof n2, "s%d.%d.dw.b", g, bi);
            ew_add_tensor(&w, n1, 3, K[g], K[g], C[g], 0.15f);
            ew_add_tensor(&w, n2, 1, C[g], 0, 0, 0.03f);
            snprintf(n1, sizeof n1, "s%d.%d.up.w", g, bi);
            snprintf(n2, sizeof n2, "s%d.%d.up.b", g, bi);
            ew_add_tensor(&w, n1, 2, 3 * C[g], C[g], 0, 0.12f);
            ew_add_tensor(&w, n2, 1, 3 * C[g], 0, 0, 0.03f);
            snprintf(n1, sizeof n1, "s%d.%d.dn.w", g, bi);
            snprintf(n2, sizeof n2, "s%d.%d.dn.b", g, bi);
            ew_add_tensor(&w, n1, 2, C[g], 3 * C[g], 0, 0.08f);
            ew_add_tensor(&w, n2, 1, C[g], 0, 0, 0.02f);
        }
    }
    ew_add_tensor(&w, "look.w", 3, 5, 5, C[2], 0.12f);
    ew_add_tensor(&w, "look.b", 1, C[2], 0, 0, 0.04f);
    ew_add_tensor(&w, "proj.w", 2, D, C[2], 0, 0.22f);
    ew_add_tensor(&w, "proj.b", 1, D, 0, 0, 0.15f);
    ew_add_tensor(&w, "half.w", 2, D, 2 * D, 0, 0.20f);
    ew_add_tensor(&w, "half.b", 1, D, 0, 0, 0.05f);

    for (int bi = 0; bi < TB; ++bi) {
        char n1[32], n2[32];
        snprintf(n1, sizeof n1, "t.%d.dw.w", bi);
        snprintf(n2, sizeof n2, "t.%d.dw.b", bi);
        ew_add_tensor(&w, n1, 2, 9, D, 0, 0.12f);
        ew_add_tensor(&w, n2, 1, D, 0, 0, 0.03f);
        snprintf(n1, sizeof n1, "t.%d.up.w", bi);
        snprintf(n2, sizeof n2, "t.%d.up.b", bi);
        ew_add_tensor(&w, n1, 2, 3 * D, D, 0, 0.14f);
        ew_add_tensor(&w, n2, 1, 3 * D, 0, 0, 0.03f);
        snprintf(n1, sizeof n1, "t.%d.dn.w", bi);
        snprintf(n2, sizeof n2, "t.%d.dn.b", bi);
        ew_add_tensor(&w, n1, 2, D, 3 * D, 0, 0.09f);
        ew_add_tensor(&w, n2, 1, D, 0, 0, 0.02f);
    }

    bb_push(&w.js, "]}", 2);

    bytebuf out = { 0 };
    bb_push(&out, "EYES0001", 8);
    bb_u32(&out, (uint32_t) w.js.len);
    bb_push(&out, w.js.p, w.js.len);
    while (out.len & 63u) bb_u8(&out, 0);
    bb_push(&out, w.blob.p, w.blob.len);

    const int ok = write_bytes_file(path, out.p, out.len);
    free(w.js.p);
    free(w.blob.p);
    free(out.p);
    return ok;
}

// ---- Synthetic mouth frame generator & speech clip --------------------------

static void render_synthetic_mouth_frame(uint8_t * gray, int W, int H, int frame_idx) {
    // Textured face centered around (320 + dx, 180 + dy) with an opening/closing mouth.
    const float dx    = 6.0f * sinf((float) frame_idx * 0.11f);
    const float dy    = 3.0f * cosf((float) frame_idx * 0.09f);
    const float open  = 6.0f + 5.0f * sinf((float) frame_idx * 0.35f);
    const float mx    = 320.0f + dx;
    const float my    = 214.0f + dy;
    const float le_x  = 278.0f + dx, le_y = 148.0f + dy;
    const float re_x  = 362.0f + dx, re_y = 148.0f + dy;
    const float n_x   = 320.0f + dx, n_y  = 184.0f + dy;

    for (int y = 0; y < H; ++y) {
        uint8_t * row = gray + (size_t) y * (size_t) W;
        for (int x = 0; x < W; ++x) {
            // Soft textured background + face ellipse
            float v = 90.0f + 16.0f * sinf((float) x * 0.05f) * cosf((float) y * 0.06f);
            const float fx = ((float) x - (320.0f + dx)) / 92.0f;
            const float fy = ((float) y - (176.0f + dy)) / 118.0f;
            const float fr = fx * fx + fy * fy;
            if (fr < 1.0f) {
                v = 172.0f - 28.0f * fr + 10.0f * sinf((float) x * 0.19f + (float) y * 0.13f);
            }
            // Two dark eyes (rich texture anchors for KLT!)
            const float dl = ((float) x - le_x) * ((float) x - le_x) + ((float) y - le_y) * ((float) y - le_y);
            const float dr = ((float) x - re_x) * ((float) x - re_x) + ((float) y - re_y) * ((float) y - re_y);
            if (dl < 160.0f) v -= 95.0f * (1.0f - dl / 160.0f);
            if (dr < 160.0f) v -= 95.0f * (1.0f - dr / 160.0f);
            // Nose shadow
            const float dn = ((float) x - n_x) * ((float) x - n_x) / 140.0f +
                             ((float) y - n_y) * ((float) y - n_y) / 90.0f;
            if (dn < 1.0f) v -= 34.0f * (1.0f - dn);
            // Moving mouth ellipse (outer lips + dark inner mouth opening)
            const float dmx = ((float) x - mx) / 30.0f;
            const float dmy = ((float) y - my) / (open + 5.0f);
            if (dmx * dmx + dmy * dmy < 1.0f) v -= 42.0f;
            const float imx = ((float) x - mx) / 21.0f;
            const float imy = ((float) y - my) / open;
            if (imx * imx + imy * imy < 1.0f) v = 26.0f + 12.0f * sinf((float) x * 0.4f);

            int iv = (int) llround((double) v);
            if (iv < 0) iv = 0;
            if (iv > 255) iv = 255;
            row[x] = (uint8_t) iv;
        }
    }
}

static void fill_speech_clip(float * pcm, int n) {
    for (int i = 0; i < n; ++i) {
        const float t   = (float) i / 16000.0f;
        const float env = 0.55f + 0.45f * sinf(2.0f * 3.14159265f * 2.7f * t);
        pcm[i] = env * (0.20f * sinf(2.0f * 3.14159265f * 210.0f * t) +
                        0.12f * sinf(2.0f * 3.14159265f * 530.0f * t) +
                        0.07f * cosf(2.0f * 3.14159265f * 1190.0f * t));
    }
}

static int current_thread_count(void) {
#if defined(__APPLE__)
    thread_act_array_t     list  = NULL;
    mach_msg_type_number_t count = 0;
    if (task_threads(mach_task_self(), &list, &count) == KERN_SUCCESS) {
        for (mach_msg_type_number_t i = 0; i < count; ++i) mach_port_deallocate(mach_task_self(), list[i]);
        vm_deallocate(mach_task_self(), (vm_address_t) list, (vm_size_t) count * sizeof(thread_t));
        return (int) count;
    }
#endif
    return -1;
}

typedef struct {
    char *      text;
    int         n_tok, n_word;
    ore_token * tok;
    ore_word *  word;
} run_snap;

static void snap_capture(const ore_session * s, run_snap * out) {
    memset(out, 0, sizeof(*out));
    const char * tx = ore_text(s);
    out->text       = (char *) malloc(strlen(tx) + 1);
    strcpy(out->text, tx);
    out->n_tok  = ore_token_count(s);
    out->n_word = ore_word_count(s);
    out->tok    = (ore_token *) calloc((size_t) (out->n_tok + 1), sizeof(ore_token));
    out->word   = (ore_word *) calloc((size_t) (out->n_word + 1), sizeof(ore_word));
    for (int i = 0; i < out->n_tok; ++i) ore_token_at(s, i, &out->tok[i]);
    for (int i = 0; i < out->n_word; ++i) ore_word_at(s, i, &out->word[i]);
}

static int snap_equal(const run_snap * a, const ore_session * sb) {
    if (strcmp(a->text, ore_text(sb)) != 0) return 0;
    if (a->n_tok != ore_token_count(sb) || a->n_word != ore_word_count(sb)) return 0;
    for (int i = 0; i < a->n_tok; ++i) {
        ore_token tb;
        ore_token_at(sb, i, &tb);
        if (a->tok[i].id != tb.id || a->tok[i].t0_ms != tb.t0_ms || a->tok[i].t1_ms != tb.t1_ms ||
            memcmp(&a->tok[i].confidence, &tb.confidence, sizeof(float)) != 0) {
            return 0;
        }
    }
    for (int i = 0; i < a->n_word; ++i) {
        ore_word wb;
        ore_word_at(sb, i, &wb);
        if (a->word[i].t0_ms != wb.t0_ms || a->word[i].t1_ms != wb.t1_ms) return 0;
    }
    return 1;
}

static void snap_free(run_snap * a) {
    free(a->text);
    free(a->tok);
    free(a->word);
    memset(a, 0, sizeof(*a));
}

// ---- Main test suite --------------------------------------------------------

int main(int argc, char ** argv) {
    const char * prefix = (argc > 1 && argv[1] && argv[1][0]) ? argv[1] : "eyes_selftest";
    enum { W = 640, H = 360, NFRAMES = 50, NSTEPS = 25, D_EYES = 32, D_MODEL = 64, NS_AUDIO = 32000 };

    // ---- 1. Synthetic mouth pictures -> ore_mouth tracker + cutter ----------
    uint8_t * gray_frame = (uint8_t *) malloc((size_t) W * (size_t) H);
    uint8_t * bgra_frame = (uint8_t *) malloc((size_t) W * (size_t) H * 4u);
    uint8_t * cuts_seen  = (uint8_t *) calloc((size_t) NFRAMES, (size_t) ORE_MOUTH_CUT_PIXELS);
    uint8_t   seen_all1[NFRAMES];
    uint8_t   seen_all0[NFRAMES];
    memset(seen_all1, 1, sizeof seen_all1);
    memset(seen_all0, 0, sizeof seen_all0);

    ore_mouth_vision_anchor anchor0;
    memset(&anchor0, 0, sizeof anchor0);
    anchor0.left_eye_x  = 278.0f; anchor0.left_eye_y  = 148.0f;
    anchor0.right_eye_x = 362.0f; anchor0.right_eye_y = 148.0f;
    anchor0.nose_base_x = 320.0f; anchor0.nose_base_y = 184.0f;
    anchor0.lips_x      = 320.0f; anchor0.lips_y      = 214.0f;
    anchor0.mouth_l_x   = 292.0f; anchor0.mouth_l_y   = 214.0f;
    anchor0.mouth_r_x   = 348.0f; anchor0.mouth_r_y   = 214.0f;
    anchor0.nose_tip_x  = 320.0f; anchor0.nose_tip_y  = 180.0f;
    anchor0.face_width  = 184.0f; anchor0.face_height = 236.0f;
    anchor0.box_x       = 228.0f; anchor0.box_y       = 58.0f;
    anchor0.box_w       = 184.0f; anchor0.box_h       = 236.0f;
    anchor0.vision_conf = 0.99f;
    anchor0.face_count  = 1;

    ore_mouth_pose pose0;
    CHECK(ore_mouth_pose_from_anchors(&anchor0, &pose0) == 1, "mouth: pose_from_anchors failed");
    CHECK(fabsf(pose0.cx - 320.0f) < 1.0f && fabsf(pose0.cy - 214.0f) < 1.0f && pose0.scale > 0.5f,
          "mouth: unexpected pose0 (%.2f, %.2f, %.3f)", (double) pose0.cx, (double) pose0.cy, (double) pose0.scale);

    // Extreme or non-finite prior angle in damped similarity fit must finish immediately, never loop forever.
    {
        const float su[4] = { -10.0f, 10.0f, -10.0f, 10.0f };
        const float sv[4] = { -10.0f, -10.0f, 10.0f, 10.0f };
        const float dx[4] = { 100.0f, 120.0f, 100.0f, 120.0f };
        const float dy[4] = { 100.0f, 100.0f, 120.0f, 120.0f };
        const float wt[4] = { 1.0f, 1.0f, 1.0f, 1.0f };
        ore_mouth_pose prior_huge = { 110.0f, 110.0f, 1.0f, 1e20f };
        ore_mouth_pose prior_inf  = { 110.0f, 110.0f, 1.0f, INFINITY };
        ore_mouth_pose fit_out    = { 0 };
        CHECK(ore_mouth_fit_similarity_damped(su, sv, dx, dy, wt, 4, &prior_huge, 0.5f, &fit_out) == 1 &&
                  isfinite(fit_out.angle) && isfinite(fit_out.scale),
              "mouth: huge prior angle must terminate with finite pose");
        CHECK(ore_mouth_fit_similarity_damped(su, sv, dx, dy, wt, 4, &prior_inf, 0.5f, &fit_out) == 0,
              "mouth: infinite prior angle must be rejected");
    }

    ore_mouth_tracker * trk = ore_mouth_tracker_create(ORE_MOUTH_TRACKER_ANCHOR_KLT);
    CHECK(trk != NULL && ore_mouth_tracker_state_bytes(trk) > 0, "mouth: tracker create");

    int max_cut_diff = 0;
    for (int f = 0; f < NFRAMES; ++f) {
        render_synthetic_mouth_frame(gray_frame, W, H, f);
        ore_mouth_image_view view = { gray_frame, W, H, W, ORE_MOUTH_FMT_GRAY8 };
        ore_mouth_pose       cur  = pose0;
        if (f == 0) {
            ore_mouth_tracker_reset_anchor(trk, &view, &pose0, &anchor0);
        } else {
            ore_mouth_track_step res = ore_mouth_tracker_step(trk, &view);
            CHECK(res.valid == 1, "mouth: tracker lost synthetic face on frame %d", f);
            cur = res.pose;
        }
        uint8_t * dst_cut = cuts_seen + (size_t) f * (size_t) ORE_MOUTH_CUT_PIXELS;
        ore_mouth_cut_88x88(&view, &cur, dst_cut);

        // Verify SIMD cutter matches scalar reference bit-for-bit on GRAY8 and BGRA!
        if (f == 0 || f == 17) {
            uint8_t ref_cut[ORE_MOUTH_CUT_PIXELS];
            ore_mouth_cut_88x88_scalar(&view, &cur, ref_cut);
            for (int i = 0; i < ORE_MOUTH_CUT_PIXELS; ++i) {
                const int d = abs((int) dst_cut[i] - (int) ref_cut[i]);
                if (d > max_cut_diff) max_cut_diff = d;
            }
            for (int i = 0; i < W * H; ++i) {
                const uint8_t g = gray_frame[i];
                bgra_frame[i * 4 + 0] = g;
                bgra_frame[i * 4 + 1] = g;
                bgra_frame[i * 4 + 2] = g;
                bgra_frame[i * 4 + 3] = 255;
            }
            ore_mouth_image_view bview = { bgra_frame, W, H, W * 4, ORE_MOUTH_FMT_BGRA };
            uint8_t bfast[ORE_MOUTH_CUT_PIXELS], bref[ORE_MOUTH_CUT_PIXELS];
            ore_mouth_cut_88x88(&bview, &cur, bfast);
            ore_mouth_cut_88x88_scalar(&bview, &cur, bref);
            for (int i = 0; i < ORE_MOUTH_CUT_PIXELS; ++i) {
                const int d = abs((int) bfast[i] - (int) bref[i]);
                if (d > max_cut_diff) max_cut_diff = d;
            }
        }
    }
    CHECK(max_cut_diff == 0, "mouth: SIMD cutter diverged from scalar (max_diff=%d)", max_cut_diff);
    CHECK(ore_mouth_compute_motion_score(cuts_seen, cuts_seen) == 0.0f, "mouth: identical frames motion != 0");
    CHECK(ore_mouth_compute_motion_score(cuts_seen, cuts_seen + 4 * ORE_MOUTH_CUT_PIXELS) > 0.0f,
          "mouth: moving mouth motion == 0");
    ore_mouth_tracker_destroy(trk);

    // NULL or empty image/pose arguments to any mouth tracker kind must be ignored safely.
    {
        const ore_mouth_tracker_kind kinds[4] = {
            ORE_MOUTH_TRACKER_ICLK, ORE_MOUTH_TRACKER_KLT,
            ORE_MOUTH_TRACKER_ZNCC, ORE_MOUTH_TRACKER_ANCHOR_KLT
        };
        ore_mouth_image_view empty_view = { NULL, 0, 0, 0, ORE_MOUTH_FMT_GRAY8 };
        ore_mouth_image_view ok_view    = { gray_frame, W, H, W, ORE_MOUTH_FMT_GRAY8 };
        for (int ki = 0; ki < 4; ++ki) {
            ore_mouth_tracker * nt = ore_mouth_tracker_create(kinds[ki]);
            CHECK(nt != NULL, "mouth: create tracker kind %d", ki);
            ore_mouth_tracker_reset(nt, NULL, &pose0);
            ore_mouth_tracker_reset(nt, &ok_view, NULL);
            ore_mouth_tracker_reset(nt, &empty_view, &pose0);
            ore_mouth_track_step s1 = ore_mouth_tracker_step(nt, NULL);
            ore_mouth_track_step s2 = ore_mouth_tracker_step(nt, &empty_view);
            CHECK(s1.valid == 0 && s2.valid == 0, "mouth: NULL/empty step must return invalid (kind=%d)", ki);
            ore_mouth_tracker_destroy(nt);
        }
    }

    free(gray_frame);
    free(bgra_frame);

    // ---- 2. Synthetic .eyes model: writable vs read-only cache, threads, parity ----
    char eyes_dir[4096], eyes_path[4096], e1_path[4096];
    snprintf(eyes_dir, sizeof eyes_dir, "%s_eyesdir", prefix);
    snprintf(eyes_path, sizeof eyes_path, "%s/synth.eyes", eyes_dir);
    snprintf(e1_path, sizeof e1_path, "%s/synth.eyes.e1", eyes_dir);

#if !defined(_WIN32)
    mkdir(eyes_dir, 0755);
    chmod(eyes_dir, 0755);
#endif
    remove(e1_path);
    remove(eyes_path);
    CHECK(write_synth_eyes_model(eyes_path, D_EYES), "eyes: write synthetic EYES0001 model");

    CHECK(ore_eyes_has_layout(eyes_path), "eyes: complete layout");

    float eyes_ro[NSTEPS * D_EYES];
    float eyes_rw[NSTEPS * D_EYES];
    float eyes_chunk[NSTEPS * D_EYES];
    float eyes_gen[NSTEPS * D_EYES];
    float eyes_unseen[NSTEPS * D_EYES];
    char  eerr[256];

    // 2a. Read-only directory: NO .e1 written, everything works!
#if !defined(_WIN32)
    if (geteuid() != 0) {
        CHECK(chmod(eyes_dir, 0555) == 0, "eyes: chmod 0555 dir");
        eerr[0] = '\0';
        void * h_ro = ore_eyes_open(eyes_path, eerr, (int) sizeof eerr);
        CHECK(h_ro != NULL, "eyes: open in read-only dir failed (%s)", eerr);
        CHECK(!file_exists(e1_path), "eyes: .e1 must NOT be written in read-only dir");
        if (h_ro) {
            CHECK(ore_eyes_dim(h_ro) == D_EYES, "eyes: dim mismatch");
            CHECK(ore_eyes_begin(h_ro) == 0, "eyes: begin ro");
            CHECK(ore_eyes_feed(h_ro, cuts_seen, seen_all1, NFRAMES) == 0, "eyes: feed ro");
            CHECK(ore_eyes_finish(h_ro, eyes_ro, NSTEPS) == NSTEPS, "eyes: finish ro");
            ore_eyes_close(h_ro);
        }
        CHECK(chmod(eyes_dir, 0755) == 0, "eyes: chmod 0755 dir");
    }
#endif

    // 2b. Writable directory + thread cleanup check + chunked vs whole parity + guards
    const int threads_before = current_thread_count();
    eerr[0]                  = '\0';
    void * h_rw              = ore_eyes_open(eyes_path, eerr, (int) sizeof eerr);
    CHECK(h_rw != NULL, "eyes: open in writable dir failed (%s)", eerr);
    CHECK(file_exists(e1_path), "eyes: .e1 cache should be created in writable dir");
#if !defined(_WIN32)
    {
        struct stat e1st;
        CHECK(stat(e1_path, &e1st) == 0 && (e1st.st_mode & 0777) == 0600,
              "eyes: new .e1 cache must be mode 0600 (got %04o)",
              (unsigned) (e1st.st_mode & 0777));
    }
#endif
    if (h_rw) {
        CHECK(ore_eyes_dim(h_rw) == D_EYES, "eyes: rw dim");
        // Whole feed
        CHECK(ore_eyes_begin(h_rw) == 0, "eyes: begin whole");
        CHECK(ore_eyes_feed(h_rw, cuts_seen, seen_all1, NFRAMES) == 0, "eyes: feed whole");
        CHECK(ore_eyes_finish(h_rw, eyes_rw, NSTEPS) == NSTEPS, "eyes: finish whole");

        // Chunked feed (1, 3, 7, 25, 14) -> bit-identical to whole!
        CHECK(ore_eyes_begin(h_rw) == 0, "eyes: begin chunk");
        const int fchunks[5] = { 1, 3, 7, 25, 14 };
        int       fpos       = 0;
        for (int ci = 0; ci < 5; ++ci) {
            CHECK(ore_eyes_feed(h_rw, cuts_seen + (size_t) fpos * ORE_MOUTH_CUT_PIXELS, seen_all1 + fpos,
                                fchunks[ci]) == 0,
                  "eyes: feed chunk %d", ci);
            fpos += fchunks[ci];
        }
        CHECK(ore_eyes_finish(h_rw, eyes_chunk, NSTEPS) == NSTEPS, "eyes: finish chunk");
        CHECK(memcmp(eyes_rw, eyes_chunk, sizeof eyes_rw) == 0, "eyes: chunked feed diverged from whole");

        // Edge-case guards: cap_steps < steps -> -1 without losing steps (retry succeeds!), T=0 -> 0
        {
            float retry_buf[2 * D_EYES];
            float ref4[2 * D_EYES];
            CHECK(ore_eyes_begin(h_rw) == 0 && ore_eyes_feed(h_rw, cuts_seen, seen_all1, 4) == 0 &&
                      ore_eyes_finish(h_rw, ref4, 2) == 2,
                  "eyes: 4-frame reference take");
            for (int i = 0; i < 2 * D_EYES; ++i) retry_buf[i] = -999.0f;
            CHECK(ore_eyes_begin(h_rw) == 0 && ore_eyes_feed(h_rw, cuts_seen, seen_all1, 4) == 0 &&
                      ore_eyes_finish(h_rw, retry_buf, 1) == -1,
                  "eyes: cap_steps < steps must return -1");
            CHECK(retry_buf[0] == -999.0f, "eyes: cap_steps < steps must not modify out buffer");
            CHECK(ore_eyes_finish(h_rw, retry_buf, 2) == 2 &&
                      memcmp(retry_buf, ref4, sizeof ref4) == 0,
                  "eyes: retry after cap_steps < steps must preserve all steps bit-for-bit");
        }
        CHECK(ore_eyes_begin(h_rw) == 0 && ore_eyes_finish(h_rw, eyes_chunk, NSTEPS) == 0,
              "eyes: T=0 must return 0");

        // All-unseen frames -> exact 0.0f!
        for (int i = 0; i < NSTEPS * D_EYES; ++i) eyes_unseen[i] = 123.45f;
        CHECK(ore_eyes_begin(h_rw) == 0 && ore_eyes_feed(h_rw, cuts_seen, seen_all0, NFRAMES) == 0 &&
                  ore_eyes_finish(h_rw, eyes_unseen, NSTEPS) == NSTEPS,
              "eyes: all-unseen take failed");
        int all_zero = 1;
        for (int i = 0; i < NSTEPS * D_EYES; ++i) {
            if (eyes_unseen[i] != 0.0f) { all_zero = 0; break; }
        }
        CHECK(all_zero, "eyes: all-unseen output must be exact 0.0f");

        // 2b2. Picture-row capture (before temporal blocks) + .eyes file SHA-256
        {
            uint8_t dig_handle[32], dig_file[32];
            memset(dig_handle, 0, sizeof dig_handle);
            memset(dig_file, 0xff, sizeof dig_file);
            CHECK(ore_eyes_sha256(h_rw, dig_handle) == 1 && ore_eyes_file_sha256(eyes_path, dig_file) == 0 &&
                      memcmp(dig_handle, dig_file, 32) == 0,
                  "eyes: ore_eyes_sha256 must match raw .eyes file digest");

            // Off by default -> zero frames captured
            float   pics_off[NFRAMES * D_EYES];
            uint8_t seen_off[NFRAMES];
            CHECK(ore_eyes_pictures_dim(h_rw) == D_EYES, "eyes: pictures_dim");
            CHECK(ore_eyes_pictures_count(h_rw) == 0 &&
                      ore_eyes_pictures(h_rw, pics_off, seen_off, NFRAMES) == 0,
                  "eyes: pictures capture must be off by default");

            // Build mixed seen + duplicate frames (20..25 identical -> tests exact-window cache path)
            uint8_t * cuts_mix = (uint8_t *) malloc((size_t) NFRAMES * ORE_MOUTH_CUT_PIXELS);
            uint8_t   seen_mix[NFRAMES];
            memcpy(cuts_mix, cuts_seen, (size_t) NFRAMES * ORE_MOUTH_CUT_PIXELS);
            for (int t = 0; t < NFRAMES; ++t) seen_mix[t] = (t >= 10 && t < 15) ? 0u : 1u;
            for (int t = 21; t <= 26; ++t) {
                memcpy(cuts_mix + (size_t) t * ORE_MOUTH_CUT_PIXELS,
                       cuts_mix + (size_t) 20 * ORE_MOUTH_CUT_PIXELS, ORE_MOUTH_CUT_PIXELS);
            }

            // Reference out_e with capture OFF
            float out_e_off[NSTEPS * D_EYES], out_e_on[NSTEPS * D_EYES];
            CHECK(ore_eyes_begin(h_rw) == 0 && ore_eyes_feed(h_rw, cuts_mix, seen_mix, NFRAMES) == 0 &&
                      ore_eyes_finish(h_rw, out_e_off, NSTEPS) == NSTEPS,
                  "eyes: mix take capture-off");

            // Same take with capture ON
            ore_eyes_set_capture_pictures(h_rw, 1);
            CHECK(ore_eyes_begin(h_rw) == 0 && ore_eyes_pictures_count(h_rw) == 0, "eyes: begin resets pictures");
            CHECK(ore_eyes_feed(h_rw, cuts_mix, seen_mix, NFRAMES) == 0 &&
                      ore_eyes_finish(h_rw, out_e_on, NSTEPS) == NSTEPS,
                  "eyes: mix take capture-on");
            CHECK(memcmp(out_e_off, out_e_on, sizeof out_e_off) == 0,
                  "eyes: enabling picture capture must not change out_e");
            CHECK(ore_eyes_pictures_count(h_rw) == NFRAMES, "eyes: pictures_count == NFRAMES");

            // Retry guard when cap_frames < P
            float   pics_rw[NFRAMES * D_EYES];
            uint8_t seen_rw[NFRAMES];
            pics_rw[0] = -777.0f;
            seen_rw[0] = 99u;
            CHECK(ore_eyes_pictures(h_rw, pics_rw, seen_rw, NFRAMES - 1) == -1 &&
                      pics_rw[0] == -777.0f && seen_rw[0] == 99u,
                  "eyes: pictures cap_frames < P must return -1 without clobbering buffers");
            CHECK(ore_eyes_pictures(h_rw, pics_rw, seen_rw, NFRAMES) == NFRAMES, "eyes: pictures retry");
            CHECK(memcmp(seen_rw, seen_mix, NFRAMES) == 0, "eyes: captured seen mismatch");

            // Unseen frames (10..14) must be exact 0.0f BEFORE temporal blocks!
            int unseen_zero = 1, seen_nz = 0;
            for (int t = 0; t < NFRAMES; ++t) {
                for (int d = 0; d < D_EYES; ++d) {
                    const float v = pics_rw[(size_t) t * D_EYES + d];
                    if (!seen_mix[t]) {
                        if (v != 0.0f) unseen_zero = 0;
                    } else if (v != 0.0f) {
                        seen_nz = 1;
                    }
                }
            }
            CHECK(unseen_zero && seen_nz, "eyes: pre-temporal unseen rows must be exact 0 and seen rows nonzero");
            // Duplicate-window frames 23 and 24 share identical 5-frame window [21..25]/[22..26] -> identical rows
            CHECK(memcmp(pics_rw + (size_t) 23 * D_EYES, pics_rw + (size_t) 24 * D_EYES, D_EYES * sizeof(float)) == 0,
                  "eyes: duplicate-window spatial cache mismatch in pictures");

            // Chunked feed matches whole feed bit-for-bit
            float   pics_chunk[NFRAMES * D_EYES];
            uint8_t seen_chunk[NFRAMES];
            CHECK(ore_eyes_begin(h_rw) == 0, "eyes: begin chunk pictures");
            int cpos = 0;
            for (int ci = 0; ci < 5; ++ci) {
                CHECK(ore_eyes_feed(h_rw, cuts_mix + (size_t) cpos * ORE_MOUTH_CUT_PIXELS, seen_mix + cpos,
                                    fchunks[ci]) == 0,
                      "eyes: feed chunk pictures %d", ci);
                cpos += fchunks[ci];
            }
            CHECK(ore_eyes_finish(h_rw, out_e_on, NSTEPS) == NSTEPS &&
                      ore_eyes_pictures(h_rw, pics_chunk, seen_chunk, NFRAMES) == NFRAMES &&
                      memcmp(pics_chunk, pics_rw, sizeof pics_rw) == 0 &&
                      memcmp(seen_chunk, seen_rw, sizeof seen_rw) == 0,
                  "eyes: chunked pictures diverged from whole");

            // A live English snapshot is taken immediately after feed. The
            // five-frame spatial filter needs two future frames. No others
            // may be missing, even with invisible or duplicated frames.
            // A second adapter may have its own spatial weights, then use
            // its own temporal stack. In this case there are no 80 ms hints.
            for (int pictures_only = 0; pictures_only <= 1; ++pictures_only) {
                void * serial = pictures_only ? ore_eyes_open_pictures(eyes_path, eerr, (int) sizeof eerr)
                                              : ore_eyes_open_serial(eyes_path, eerr, (int) sizeof eerr);
                CHECK(serial != NULL, "eyes: serial open (%s)", eerr);
                if (!serial) continue;
                if (!pictures_only) {
                    ore_eyes_set_capture_pictures(serial, 1);
                    ore_eyes_set_capture_half_in(serial, 1);
                }
                for (int take = 0; take < 2; ++take) {
                    CHECK(ore_eyes_begin(serial) == 0 && ore_eyes_pictures_count(serial) == 0,
                          "eyes: no pictures from previous serial take");
                    for (int i = 0; i < NFRAMES; ++i) {
                        CHECK(ore_eyes_feed(serial, cuts_mix + (size_t) i * ORE_MOUTH_CUT_PIXELS, seen_mix + i, 1) == 0,
                              "eyes: serial feed %d", i);
                        const int expected = i > 1 ? i - 1 : 0;
                        CHECK(ore_eyes_pictures_count(serial) == expected &&
                                  ore_eyes_pictures(serial, pics_chunk, seen_chunk, expected) == expected &&
                                  memcmp(pics_chunk, pics_rw, (size_t) expected * D_EYES * sizeof(float)) == 0 &&
                                  memcmp(seen_chunk, seen_rw, (size_t) expected) == 0,
                              "eyes: serial prefix at %d", i);
                    }
                    if (pictures_only) {
                        CHECK(ore_eyes_finish(serial, NULL, 0) == 0, "eyes: picture-only must not emit temporal hints");
                    } else {
                        CHECK(ore_eyes_finish(serial, out_e_on, NSTEPS) == NSTEPS, "eyes: serial hint count");
                    }
                    CHECK(ore_eyes_pictures(serial, pics_chunk, seen_chunk, NFRAMES) == NFRAMES &&
                              memcmp(pics_chunk, pics_rw, sizeof pics_rw) == 0 &&
                              memcmp(seen_chunk, seen_rw, sizeof seen_rw) == 0,
                          "eyes: serial tail parity");
                }
                ore_eyes_close(serial);
            }

            // Generic backend parity on pre-temporal picture rows
            void * h_pgen = ore_eyes_open_opts(eyes_path, "generic", 1, 0, eerr, (int) sizeof eerr);
            CHECK(h_pgen != NULL, "eyes: open generic for pictures parity (%s)", eerr);
            if (h_pgen) {
                float pics_gen[NFRAMES * D_EYES];
                ore_eyes_set_capture_pictures(h_pgen, 1);
                CHECK(ore_eyes_begin(h_pgen) == 0 && ore_eyes_feed(h_pgen, cuts_mix, seen_mix, NFRAMES) == 0 &&
                          ore_eyes_finish(h_pgen, out_e_on, NSTEPS) == NSTEPS &&
                          ore_eyes_pictures(h_pgen, pics_gen, NULL, NFRAMES) == NFRAMES,
                      "eyes: generic pictures run");
                double num = 0.0, den = 0.0;
                for (int i = 0; i < NFRAMES * D_EYES; ++i) {
                    const double d = (double) pics_gen[i] - (double) pics_rw[i];
                    num += d * d;
                    den += (double) pics_gen[i] * (double) pics_gen[i];
                }
                const double rel = den > 0.0 ? sqrt(num / den) : 0.0;
                CHECK(den > 0.0 && rel < 2e-3, "eyes: generic vs fast pictures rel_l2=%.5g", rel);
                ore_eyes_close(h_pgen);
            }

            // Disabling frees buffers and returns 0
            ore_eyes_set_capture_pictures(h_rw, 0);
            CHECK(ore_eyes_pictures_count(h_rw) == 0 &&
                      ore_eyes_pictures(h_rw, pics_off, seen_off, NFRAMES) == 0,
                  "eyes: disabling pictures capture must clear state");
            free(cuts_mix);
        }

        ore_eyes_close(h_rw);
    }
    int threads_after = current_thread_count();
#if defined(__APPLE__)
    // XNU finishes tearing down the Mach thread port asynchronously right after
    // pthread_join() returns; wait briefly so heavy host load doesn't cause a false
    // positive while still catching any genuinely unjoined worker thread.
    for (int w = 0; w < 200 && threads_before > 0 && threads_after > threads_before; ++w) {
        struct timespec ts = { 0, 1000000L };
        nanosleep(&ts, NULL);
        threads_after = current_thread_count();
    }
#endif
    if (threads_before > 0 && threads_after > 0) {
        CHECK(threads_after <= threads_before, "eyes: leaked thread after close (before=%d after=%d)",
              threads_before, threads_after);
    }

#if !defined(_WIN32)
    if (geteuid() != 0) {
        CHECK(memcmp(eyes_ro, eyes_rw, sizeof eyes_rw) == 0, "eyes: read-only vs cached .e1 mismatch");
    }

    // 2b3. Existing loose-mode .e1 cache is tightened to 0600 when next opened!
    {
        CHECK(chmod(e1_path, 0644) == 0, "eyes: chmod loose 0644 on existing .e1");
        void * h_tight = ore_eyes_open(eyes_path, eerr, (int) sizeof eerr);
        CHECK(h_tight != NULL, "eyes: reopen loose .e1 failed (%s)", eerr);
        if (h_tight) {
            struct stat e1st;
            CHECK(stat(e1_path, &e1st) == 0 && (e1st.st_mode & 0777) == 0600,
                  "eyes: existing loose .e1 must be tightened to 0600 on open (got %04o)",
                  (unsigned) (e1st.st_mode & 0777));
            float tight_out[NSTEPS * D_EYES];
            CHECK(ore_eyes_begin(h_tight) == 0 && ore_eyes_feed(h_tight, cuts_seen, seen_all1, NFRAMES) == 0 &&
                      ore_eyes_finish(h_tight, tight_out, NSTEPS) == NSTEPS &&
                      memcmp(tight_out, eyes_rw, sizeof eyes_rw) == 0,
                  "eyes: tightened .e1 output mismatch");
            ore_eyes_close(h_tight);
        }
    }
#endif

    // 2c. Corrupt .e1 recovery -> rebuilds and matches!
    CHECK(write_bytes_file(e1_path, "CORRUPT_E1_CACHE", 16), "eyes: write corrupt .e1");
    void * h_rec = ore_eyes_open(eyes_path, eerr, (int) sizeof eerr);
    CHECK(h_rec != NULL, "eyes: corrupt .e1 recovery failed (%s)", eerr);
    if (h_rec) {
#if !defined(_WIN32)
        struct stat e1st;
        CHECK(stat(e1_path, &e1st) == 0 && (e1st.st_mode & 0777) == 0600,
              "eyes: rebuilt .e1 cache must be mode 0600 (got %04o)",
              (unsigned) (e1st.st_mode & 0777));
#endif
        float rec_out[NSTEPS * D_EYES];
        CHECK(ore_eyes_begin(h_rec) == 0 && ore_eyes_feed(h_rec, cuts_seen, seen_all1, NFRAMES) == 0 &&
                  ore_eyes_finish(h_rec, rec_out, NSTEPS) == NSTEPS,
              "eyes: corrupt .e1 run");
        CHECK(memcmp(rec_out, eyes_rw, sizeof eyes_rw) == 0, "eyes: recovered .e1 diverged");
        ore_eyes_close(h_rec);
    }

    // 2c2. Truncated .eyes files (cut in half and 16 bytes short) must be refused cleanly
    {
        FILE * fp = fopen(eyes_path, "rb");
        CHECK(fp != NULL, "eyes: open synth.eyes for truncation tests");
        if (fp) {
            fseek(fp, 0, SEEK_END);
            const long full_sz = ftell(fp);
            fseek(fp, 0, SEEK_SET);
            uint8_t * raw_buf = (uint8_t *) malloc((size_t) full_sz);
            CHECK(raw_buf && (long) fread(raw_buf, 1, (size_t) full_sz, fp) == full_sz, "eyes: read full .eyes");
            fclose(fp);
            if (raw_buf && full_sz > 64) {
                char cut_path[4096];
                snprintf(cut_path, sizeof cut_path, "%s/cut_half.eyes", eyes_dir);
                CHECK(write_bytes_file(cut_path, raw_buf, (size_t) (full_sz / 2)), "eyes: write cut_half");
                eerr[0] = '\0';
                CHECK(!ore_eyes_has_layout(cut_path), "eyes: half copy must not count as installed");
                void * h_half = ore_eyes_open(cut_path, eerr, (int) sizeof eerr);
                CHECK(h_half == NULL && eerr[0] != '\0', "eyes: cut_half must be refused");
                if (h_half) ore_eyes_close(h_half);
                remove(cut_path);

                snprintf(cut_path, sizeof cut_path, "%s/cut_tail16.eyes", eyes_dir);
                CHECK(write_bytes_file(cut_path, raw_buf, (size_t) (full_sz - 16)), "eyes: write cut_tail16");
                eerr[0] = '\0';
                void * h_t16 = ore_eyes_open(cut_path, eerr, (int) sizeof eerr);
                CHECK(h_t16 == NULL && eerr[0] != '\0', "eyes: cut_tail_16B must be refused");
                if (h_t16) ore_eyes_close(h_t16);
                remove(cut_path);
            }
            free(raw_buf);
        }
    }

    // 2d. Portable generic backend vs default fast backend parity (plus x86 SSE2 floor on x86-64)
    void * h_gen = ore_eyes_open_opts(eyes_path, "generic", 1, 0, eerr, (int) sizeof eerr);
    CHECK(h_gen != NULL, "eyes: open generic failed (%s)", eerr);
    if (h_gen) {
        CHECK(ore_eyes_begin(h_gen) == 0 && ore_eyes_feed(h_gen, cuts_seen, seen_all1, NFRAMES) == 0 &&
                  ore_eyes_finish(h_gen, eyes_gen, NSTEPS) == NSTEPS,
              "eyes: generic run");
        double num = 0.0, den = 0.0;
        for (int i = 0; i < NSTEPS * D_EYES; ++i) {
            const double d = (double) eyes_gen[i] - (double) eyes_rw[i];
            num += d * d;
            den += (double) eyes_gen[i] * (double) eyes_gen[i];
        }
        const double rel = den > 0.0 ? sqrt(num / den) : 0.0;
        CHECK(den > 0.0 && rel < 2e-3, "eyes: generic vs fast backend rel_l2=%.5g", rel);
        ore_eyes_close(h_gen);
    }
#if ORE_X86
    {
        void * h_sse = ore_eyes_open_opts(eyes_path, "x86_sse2", 1, 0, eerr, (int) sizeof eerr);
        CHECK(h_sse != NULL, "eyes: open x86_sse2 failed (%s)", eerr);
        if (h_sse) {
            float eyes_sse[NSTEPS * D_EYES];
            CHECK(ore_eyes_begin(h_sse) == 0 && ore_eyes_feed(h_sse, cuts_seen, seen_all1, NFRAMES) == 0 &&
                      ore_eyes_finish(h_sse, eyes_sse, NSTEPS) == NSTEPS,
                  "eyes: x86_sse2 run");
            double num = 0.0, den = 0.0;
            for (int i = 0; i < NSTEPS * D_EYES; ++i) {
                const double d = (double) eyes_sse[i] - (double) eyes_gen[i];
                num += d * d;
                den += (double) eyes_gen[i] * (double) eyes_gen[i];
            }
            const double rel = den > 0.0 ? sqrt(num / den) : 0.0;
            CHECK(den > 0.0 && rel < 1e-5, "eyes: x86_sse2 vs generic rel_l2=%.5g", rel);
            ore_eyes_close(h_sse);
        }
    }
#endif

    // ---- 3. End-to-end: ore_mouth -> ore_eyes -> ore_session_append_hints -> ASR ----
    char gguf_path[4096], orhint_path[4096];
    snprintf(gguf_path, sizeof gguf_path, "%s.e2e.gguf", prefix);
    snprintf(orhint_path, sizeof orhint_path, "%s.e2e.orhint", prefix);
    remove(gguf_path);
    remove(orhint_path);
    CHECK(write_synth_gguf(gguf_path), "e2e: write self-test gguf");
    CHECK(write_synth_orhint(orhint_path, D_MODEL, D_EYES), "e2e: write made-up .orhint");

    float * clip = (float *) malloc((size_t) NS_AUDIO * sizeof(float));
    fill_speech_clip(clip, NS_AUDIO);

    const char * err    = NULL;
    ore_model *  m_base = ore_model_open(gguf_path, &err);
    // Notice <stem>.orhint was placed right beside gguf_path so m_base auto-loaded it!
    // Open a clean no-hints model by loading from a copy without sidecar, OR verify auto-load directly:
    CHECK(m_base != NULL && ore_model_has_hints(m_base) == 1 && ore_model_hint_dim(m_base) == D_EYES,
          "e2e: auto-load .orhint failed (%s)", err ? err : "");
    remove(orhint_path);
    ore_model * m_no = ore_model_open(gguf_path, &err);
    CHECK(m_no != NULL && ore_model_has_hints(m_no) == 0, "e2e: open baseline model without .orhint");

    const char * backends[2] = { ore_processor_kernels(), "metal" };
    const int    n_backends  =
#if ORE_HAS_METAL
        ore_metal_available() ? 2 : 1;
#else
        1;
#endif

    float * cpu_seen_enc = NULL;
    int     cpu_seen_T   = 0;

    for (int bi = 0; bi < n_backends; ++bi) {
        const char *  bk   = backends[bi];
        ore_session * s_no = ore_session_open_kernels(m_no, 2, bk);
        ore_session * s_hi = ore_session_open_kernels(m_base, 2, bk);
        CHECK(s_no != NULL && s_hi != NULL, "e2e[%s]: open sessions", bk);
        ore_session_set_marks(s_no, 0);
        ore_session_set_marks(s_hi, 0);

        // Baseline (no hints)
        const float * enc_no = NULL;
        int           T_no   = 0;
        CHECK(ore_encode(s_no, clip, NS_AUDIO, &enc_no, &T_no) && T_no > 0, "e2e[%s]: baseline encode", bk);
        float * base_enc = (float *) malloc((size_t) T_no * D_MODEL * sizeof(float));
        memcpy(base_enc, enc_no, (size_t) T_no * D_MODEL * sizeof(float));

        CHECK(ore_run(s_no, clip, NS_AUDIO) == ORE_OK, "e2e[%s]: baseline ore_run", bk);
        run_snap base_snap;
        snap_capture(s_no, &base_snap);

        // (A) Seen mouth frames -> ore_eyes -> piece-by-piece ore_session_append_hints
        CHECK(ore_session_set_hints(s_hi, NULL, 0, 0) == ORE_OK, "e2e[%s]: clear hints", bk);
        const int hchunks[3] = { 5, 8, 12 };
        int       hpos       = 0;
        for (int ci = 0; ci < 3; ++ci) {
            CHECK(ore_session_append_hints(s_hi, eyes_rw + (size_t) hpos * D_EYES, hchunks[ci], D_EYES) == ORE_OK,
                  "e2e[%s]: append seen hints chunk %d", bk, ci);
            hpos += hchunks[ci];
        }
        CHECK(ore_session_hint_steps(s_hi) == NSTEPS, "e2e[%s]: seen hint step count", bk);

        const float * enc_seen = NULL;
        int           T_seen   = 0;
        CHECK(ore_encode(s_hi, clip, NS_AUDIO, &enc_seen, &T_seen) && T_seen == T_no, "e2e[%s]: seen encode", bk);
        CHECK(memcmp(enc_seen, base_enc, (size_t) T_no * D_MODEL * sizeof(float)) != 0,
              "e2e[%s]: seen mouth hints did not modify encoder output", bk);
        int all_finite = 1;
        for (int i = 0; i < T_seen * D_MODEL; ++i) {
            if (!isfinite(enc_seen[i])) { all_finite = 0; break; }
        }
        CHECK(all_finite, "e2e[%s]: non-finite value with seen hints", bk);
        CHECK(ore_run(s_hi, clip, NS_AUDIO) == ORE_OK, "e2e[%s]: seen ore_run", bk);

        if (bi == 0) {
            cpu_seen_T   = T_seen;
            cpu_seen_enc = (float *) malloc((size_t) T_seen * D_MODEL * sizeof(float));
            memcpy(cpu_seen_enc, enc_seen, (size_t) T_seen * D_MODEL * sizeof(float));
        } else if (cpu_seen_enc && T_seen == cpu_seen_T) {
            double num = 0.0, den = 0.0;
            for (int i = 0; i < T_seen * D_MODEL; ++i) {
                const double d = (double) enc_seen[i] - (double) cpu_seen_enc[i];
                num += d * d;
                den += (double) cpu_seen_enc[i] * (double) cpu_seen_enc[i];
            }
            const double rel = den > 0.0 ? sqrt(num / den) : 0.0;
            CHECK(den > 0.0 && rel < 2e-2, "e2e: Metal vs CPU seen-hints rel_l2=%.5g", rel);
        }

        // (B) ALL UNSEEN mouth frames -> ore_eyes -> piece-by-piece ore_session_append_hints:
        //     BOTH text AND all encoder floats MUST be BIT-FOR-BIT identical to no hints!
        CHECK(ore_session_set_hints(s_hi, NULL, 0, 0) == ORE_OK, "e2e[%s]: clear before unseen", bk);
        hpos = 0;
        for (int ci = 0; ci < 3; ++ci) {
            CHECK(ore_session_append_hints(s_hi, eyes_unseen + (size_t) hpos * D_EYES, hchunks[ci], D_EYES) == ORE_OK,
                  "e2e[%s]: append unseen hints chunk %d", bk, ci);
            hpos += hchunks[ci];
        }
        CHECK(ore_session_hint_steps(s_hi) == NSTEPS && s_hi->hints_buf == NULL && s_hi->hints_nonzero == 0,
              "e2e[%s]: all-unseen hints must allocate zero hint buffer", bk);

        const float * enc_unseen = NULL;
        int           T_unseen   = 0;
        CHECK(ore_encode(s_hi, clip, NS_AUDIO, &enc_unseen, &T_unseen) && T_unseen == T_no &&
                  memcmp(enc_unseen, base_enc, (size_t) T_no * D_MODEL * sizeof(float)) == 0,
              "e2e[%s]: all-unseen encoder floats NOT bit-for-bit identical to no-hints", bk);
        CHECK(ore_run(s_hi, clip, NS_AUDIO) == ORE_OK && snap_equal(&base_snap, s_hi),
              "e2e[%s]: all-unseen text/tokens/words NOT bit-for-bit identical to no-hints", bk);

        snap_free(&base_snap);
        free(base_enc);
        ore_session_close(s_no);
        ore_session_close(s_hi);
    }

    free(cpu_seen_enc);
    free(clip);
    free(cuts_seen);
    ore_model_close(m_base);
    ore_model_close(m_no);
    remove(gguf_path);
    remove(e1_path);
    remove(eyes_path);
#if !defined(_WIN32)
    rmdir(eyes_dir);
#endif

    // Non-finite or out-of-range poses in mouth cutter and patch sampler must zero output without UB.
    {
        uint8_t              tiny_img[64];
        memset(tiny_img, 128, sizeof tiny_img);
        ore_mouth_image_view tv = { tiny_img, 8, 8, 8, ORE_MOUTH_FMT_GRAY8 };
        ore_mouth_pose       p_huge = { 4.0f, 4.0f, 1e6f, 0.5f };
        ore_mouth_pose       p_nan  = { NAN, 4.0f, 1.0f, 0.0f };
        uint8_t              cut_out[ORE_MOUTH_CUT_PIXELS];
        memset(cut_out, 0x55, sizeof cut_out);
        ore_mouth_cut_88x88(&tv, &p_huge, cut_out);
        ore_mouth_cut_88x88_scalar(&tv, &p_nan, cut_out);
        int all_zero = 1;
        for (int i = 0; i < ORE_MOUTH_CUT_PIXELS; ++i) {
            if (cut_out[i] != 0) { all_zero = 0; break; }
        }
        CHECK(all_zero, "mouth_cut: non-finite pose must zero output");
        float patch[16];
        for (int i = 0; i < 16; ++i) patch[i] = 1.0f;
        ore_mouth_sample_patch_f32(&tv, &p_nan, 0.0f, 0.0f, 1.0f, 4, 4, patch);
        ore_mouth_sample_patch_f32(&tv, &p_huge, 0.0f, 0.0f, 1e35f, 4, 4, patch);
        int patch_ok = 1;
        for (int i = 0; i < 16; ++i) {
            if (patch[i] != 0.0f) { patch_ok = 0; break; }
        }
        CHECK(patch_ok, "mouth_cut: non-finite/overflowing patch sampler must zero output");
    }

    printf("test_eyes: %d checks, %d failed (backends tested: %d%s)\n",
           g_checks, g_fails, n_backends, n_backends == 2 ? ", CPU+Metal" : ", CPU");
    return g_fails ? 1 : 0;
}
