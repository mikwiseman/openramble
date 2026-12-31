// test_hints.c - Exhaustive tests and competing-design benchmark for ORHINT01
// encoder hints in `ore` (CPU and Apple Silicon Metal).
//
// Usage:
//   test_hints [SCRATCH_PREFIX]           run full correctness test suite
//   test_hints --bench [SCRATCH_PREFIX]   run Voice 5.1-scale (10 s) design benchmarks
#include "../include/ore.h"
#include "../include/ore_speaker.h"
#include "../src/ore_internal.h"
#include "mapped_pages.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__APPLE__)
#include <mach/mach.h>
#include <sys/resource.h>
#elif defined(__unix__)
#include <sys/resource.h>
#endif

extern ore_session * ore_session_open_kernels(const ore_model * model, int threads, const char * kernels);
extern void          ore_session_set_dump(ore_session * s, ore_dump_fn fn, void * user);
extern int           ore_cpu_bench_hints_only(struct ore_session * s, int T, int mode_override);
#if ORE_HAS_METAL
extern int           ore_metal_bench_hints_only(struct ore_session * s, int T, int mode, int reps,
                                                double * out_gpu_ms, double * out_wall_ms, double * out_cpu_ms);
#endif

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

static size_t current_phys_footprint(void) {
#if defined(__APPLE__)
    task_vm_info_data_t    info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t) &info, &count) == KERN_SUCCESS) {
        return (size_t) info.phys_footprint;
    }
#endif
    return 0;
}

static double current_cpu_ms(void) {
#if defined(__APPLE__) || defined(__unix__)
    struct rusage ru;
    if (getrusage(RUSAGE_SELF, &ru) == 0) {
        const double u = (double) ru.ru_utime.tv_sec * 1e3 + (double) ru.ru_utime.tv_usec * 1e-3;
        const double s = (double) ru.ru_stime.tv_sec * 1e3 + (double) ru.ru_stime.tv_usec * 1e-3;
        return u + s;
    }
#endif
    return 0.0;
}

// ---- Minimal byte buffer & GGUF writer --------------------------------------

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

typedef struct {
    char      name[96];
    uint32_t  type;
    uint32_t  n_dims;
    uint64_t  dims[4];
    uint8_t * data;
    size_t    bytes;
} gg_tensor;

static void gg_add_f32(gg_tensor * arr, int * nt, const char * name, uint32_t nd, uint64_t d0, uint64_t d1,
                       uint64_t d2, uint64_t d3, const float * vals) {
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

// Builds an ORHINT01 binary buffer in memory from row-major [n_layers][d_model][D] float32 weights.
static uint8_t * make_orhint01_buf(int d_model, int D, int n_layers, const int * layer_idx, const float * scales,
                                   const float * const * W_out_by_in, int dtype, int with_crc, size_t * out_size) {
    size_t scale_bytes = 0, w_bytes = 0;
    if (dtype == ORE_HINT_F16) {
        w_bytes = (size_t) d_model * (size_t) D * 2u;
    } else if (dtype == ORE_HINT_Q8_0) {
        w_bytes = (size_t) d_model * (size_t) (D / 32) * ORE_Q80_BYTES;
    } else {
        scale_bytes = align64((size_t) d_model * sizeof(float));
        w_bytes     = (size_t) d_model * (size_t) D;
    }
    const size_t layer_stride = align64(scale_bytes + w_bytes);
    const size_t data_start   = align64(32u + (size_t) n_layers * 16u);
    const size_t total        = data_start + (size_t) n_layers * layer_stride;
    uint8_t *    buf          = (uint8_t *) calloc(1, total);
    if (!buf) abort();

    memcpy(buf, "ORHINT01", 8);
    const uint32_t flags = with_crc ? ORE_HINT_FLAG_DATA_CRC32 : 0u;
    const uint32_t u_dm  = (uint32_t) d_model;
    const uint32_t u_d   = (uint32_t) D;
    const uint32_t u_nl  = (uint32_t) n_layers;
    const uint32_t u_dt  = (uint32_t) dtype;
    memcpy(buf + 8, &flags, 4);
    memcpy(buf + 12, &u_dm, 4);
    memcpy(buf + 16, &u_d, 4);
    memcpy(buf + 20, &u_nl, 4);
    memcpy(buf + 24, &u_dt, 4);

    for (int k = 0; k < n_layers; ++k) {
        uint8_t *      ent = buf + 32u + (size_t) k * 16u;
        const uint32_t li  = (uint32_t) layer_idx[k];
        const float    sc  = scales[k];
        const uint64_t off = (uint64_t) k * (uint64_t) layer_stride;
        memcpy(ent, &li, 4);
        memcpy(ent + 4, &sc, 4);
        memcpy(ent + 8, &off, 8);

        uint8_t *     dst = buf + data_start + (size_t) off;
        const float * W   = W_out_by_in[k];  // [d_model][D]
        if (dtype == ORE_HINT_F16) {
            uint16_t * h = (uint16_t *) dst;
            for (int i = 0; i < d_model * D; ++i) h[i] = ore_f32_to_f16(W[i]);
        } else if (dtype == ORE_HINT_Q8_0) {
            const int nb = D / 32;
            for (int r = 0; r < d_model; ++r) {
                for (int b = 0; b < nb; ++b) {
                    const float * src = W + (size_t) r * (size_t) D + (size_t) b * 32u;
                    float         amx = 0.0f;
                    for (int j = 0; j < 32; ++j) {
                        const float a = fabsf(src[j]);
                        if (a > amx) amx = a;
                    }
                    const uint16_t df16 = ore_f32_to_f16(amx / 127.0f);
                    const float    df32 = ore_f16_to_f32(df16);
                    const float    inv  = df32 != 0.0f ? (1.0f / df32) : 0.0f;
                    uint8_t *      blk  = dst + ((size_t) r * (size_t) nb + (size_t) b) * ORE_Q80_BYTES;
                    memcpy(blk, &df16, 2);
                    for (int j = 0; j < 32; ++j) {
                        int q = (int) llround((double) (src[j] * inv));
                        if (q > 127) q = 127;
                        if (q < -127) q = -127;
                        blk[2 + j] = (uint8_t) (int8_t) q;
                    }
                }
            }
        } else {
            float *  rscales = (float *) dst;
            int8_t * wq      = (int8_t *) (dst + scale_bytes);
            for (int r = 0; r < d_model; ++r) {
                const float * src = W + (size_t) r * (size_t) D;
                float         amx = 0.0f;
                for (int j = 0; j < D; ++j) {
                    const float a = fabsf(src[j]);
                    if (a > amx) amx = a;
                }
                const float rs  = amx / 127.0f;
                const float inv = rs != 0.0f ? (1.0f / rs) : 0.0f;
                rscales[r]      = rs;
                for (int j = 0; j < D; ++j) {
                    int q = (int) llround((double) (src[j] * inv));
                    if (q > 127) q = 127;
                    if (q < -127) q = -127;
                    wq[(size_t) r * (size_t) D + (size_t) j] = (int8_t) q;
                }
            }
        }
    }

    if (with_crc) {
        const uint32_t crc = crc32_ieee(buf + data_start, total - data_start);
        memcpy(buf + 28, &crc, 4);
    }
    *out_size = total;
    return buf;
}

// Writes a Metal-capable 4-layer Parakeet TDT synthetic GGUF:
//   d_model=64, n_heads=2, d_ff=128, sub_ch=32, n_mels=16, conv_kernel=3
//   (all dims multiples of 32 so BOTH CPU and Metal run natively!).
// Optional: zero_l0_ff1, with_ts (Voice Lock FiLM+FDDT), with_vad (for longform cuts).
static int write_synth_gguf(const char * path, int zero_l0_ff1, int with_ts, int with_vad) {
    enum { NL = 4, D = 64, NH = 2, DFF = 128, KK = 3, NMEL = 16, SC = 32, PH = 16, JH = 16, PV = 4, ND = 2, R = 8,
           VH = 8, VK = 3 };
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

    float w1[R * 256], b1[R], w2[2 * D * R], b2[2 * D], fw[2 * D * 4], fb[2 * D];
    for (int i = 0; i < R * 256; ++i) w1[i] = 0.04f * sinf((float) (i + 1) * 0.11f);
    for (int i = 0; i < R; ++i) b1[i] = 0.05f * (float) (i - 3);
    for (int i = 0; i < 2 * D * R; ++i) w2[i] = 0.06f * cosf((float) (i + 1) * 0.17f);
    for (int i = 0; i < 2 * D; ++i) b2[i] = 0.02f * (float) ((i % 5) - 2);
    for (int i = 0; i < 2 * D * 4; ++i) fw[i] = 0.12f * sinf((float) (i + 1) * 0.37f);
    for (int i = 0; i < 2 * D; ++i) fb[i] = -0.02f + 0.005f * (float) (i % 7);

    for (int l = 0; l < NL; ++l) {
        char n[96];
#define BN(s) (snprintf(n, sizeof n, "enc.blocks.%d." s, l), n)
        const float * l1w = (l == 0 && zero_l0_ff1) ? NULL : w_dff;
        gg_add_f32(ts, &nt, BN("norm_ff1.weight"), 1, D, 0, 0, 0, ones_d);
        gg_add_f32(ts, &nt, BN("norm_ff1.bias"), 1, D, 0, 0, 0, NULL);
        gg_add_f32(ts, &nt, BN("ff1.linear1.weight"), 2, D, DFF, 0, 0, l1w);
        gg_add_f32(ts, &nt, BN("ff1.linear2.weight"), 2, DFF, D, 0, 0, l1w);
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
        if (with_ts && (l == 0 || l == 2)) {
#define TN(s) (snprintf(n, sizeof n, "enc.layers.%d." s, l), n)
            gg_add_f32(ts, &nt, TN("spk_film.w1"), 2, 256, R, 0, 0, w1);
            gg_add_f32(ts, &nt, TN("spk_film.b1"), 1, R, 0, 0, 0, b1);
            gg_add_f32(ts, &nt, TN("spk_film.w2"), 2, R, 2 * D, 0, 0, w2);
            gg_add_f32(ts, &nt, TN("spk_film.b2"), 1, 2 * D, 0, 0, 0, b2);
            gg_add_f32(ts, &nt, TN("spk_fddt.w"), 2, 4, 2 * D, 0, 0, fw);
            gg_add_f32(ts, &nt, TN("spk_fddt.b"), 1, 2 * D, 0, 0, 0, fb);
#undef TN
        }
    }

    // Decoder weights that emit real tokens depending on encoder state!
    float enc_w[D * JH], out_w[JH * (PV + ND)], out_b[PV + ND];
    for (int i = 0; i < D * JH; ++i) enc_w[i] = 0.25f * sinf((float) (i + 1) * 0.27f);
    for (int i = 0; i < JH * (PV + ND); ++i) out_w[i] = 0.30f * cosf((float) (i + 1) * 0.19f);
    out_b[0] = 0.4f; out_b[1] = 0.35f; out_b[2] = 0.3f; out_b[3] = 0.2f;  // tokens + blank
    out_b[4] = 0.0f; out_b[5] = 2.0f;  // durations [0, 1] -> prefer advancing 1 frame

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

    if (with_vad) {
        // Simple VAD head that outputs high probability (> 0.9) on active frames.
        float vpw[D * VH], vpb[VH], vcw[VK * VH * VH], vcb[VH], vow[VH], vob[1];
        memset(vpw, 0, sizeof vpw);
        memset(vcw, 0, sizeof vcw);
        for (int i = 0; i < VH; ++i) {
            vpb[i] = 2.0f;
            vcb[i] = 2.0f;
            vow[i] = 1.0f;
        }
        vob[0] = 0.0f;
        gg_add_f32(ts, &nt, "vad.proj.weight", 3, 1, D, VH, 0, vpw);
        gg_add_f32(ts, &nt, "vad.proj.bias", 1, VH, 0, 0, 0, vpb);
        gg_add_f32(ts, &nt, "vad.ctx.weight", 3, VK, VH, VH, 0, vcw);
        gg_add_f32(ts, &nt, "vad.ctx.bias", 1, VH, 0, 0, 0, vcb);
        gg_add_f32(ts, &nt, "vad.out.weight", 1, VH, 0, 0, 0, vow);
        gg_add_f32(ts, &nt, "vad.out.bias", 1, 1, 0, 0, 0, vob);
    }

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
    bb_str(&kv, "\xe2\x96\x81" "cat"); bb_str(&kv, "\xe2\x96\x81" "dog"); bb_str(&kv, "\xe2\x96\x81" "sun"); bb_str(&kv, "<blk>");
    ++n_kv;
    if (with_ts) {
        bb_kv_u32(&kv, "openramble.ts.has_film", 1); ++n_kv;
        bb_kv_u32(&kv, "openramble.ts.film_dim", 256); ++n_kv;
        bb_kv_u32(&kv, "openramble.ts.film_rank", R); ++n_kv;
        bb_kv_u32(&kv, "openramble.ts.has_fddt", 1); ++n_kv;
        bb_kv_u32(&kv, "openramble.ts.fddt_dim", 4); ++n_kv;
    }
    if (with_vad) {
        bb_kv_u32(&kv, "stt.parakeet.vad.hidden", VH); ++n_kv;
        bb_kv_u32(&kv, "stt.parakeet.vad.context_kernel", VK); ++n_kv;
        bb_kv_str(&kv, "stt.parakeet.vad.activation", "silu"); ++n_kv;
        bb_kv_f32(&kv, "stt.parakeet.vad.speech_threshold", 0.5f); ++n_kv;
        bb_kv_f32(&kv, "stt.parakeet.vad.min_speech_seconds", 0.16f); ++n_kv;
        bb_kv_f32(&kv, "stt.parakeet.vad.min_gap_seconds", 0.16f); ++n_kv;
        bb_kv_f32(&kv, "stt.parakeet.segmenter.max_segment_seconds", 3.0f); ++n_kv;
        bb_kv_f32(&kv, "stt.parakeet.segmenter.min_segment_seconds", 1.0f); ++n_kv;
        bb_kv_f32(&kv, "stt.parakeet.segmenter.min_pause_seconds", 0.2f); ++n_kv;
        bb_kv_f32(&kv, "stt.parakeet.segmenter.scan_block_seconds", 4.0f); ++n_kv;
    }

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

static void fill_speech_clip(float * pcm, int n) {
    for (int i = 0; i < n; ++i) {
        const float t   = (float) i / 16000.0f;
        const float env = 0.55f + 0.45f * sinf(2.0f * 3.14159265f * 2.7f * t);
        pcm[i] = env * (0.20f * sinf(2.0f * 3.14159265f * 210.0f * t) +
                        0.12f * sinf(2.0f * 3.14159265f * 530.0f * t) +
                        0.07f * cosf(2.0f * 3.14159265f * 1190.0f * t));
    }
}

typedef struct {
    float pre[128 * 64];
    float ff1[128 * 64];
    int   T, has_pre, has_ff1;
} dump_cap;

static void capture_cb(void * u, const char * name, const float * data, int rows, int cols) {
    dump_cap * c = (dump_cap *) u;
    if (cols != 64 || rows > 128) return;
    if (strcmp(name, "enc.pre_encode.out") == 0) {
        memcpy(c->pre, data, (size_t) rows * 64u * sizeof(float));
        c->T       = rows;
        c->has_pre = 1;
    } else if (strcmp(name, "enc.block.0.ff1") == 0) {
        memcpy(c->ff1, data, (size_t) rows * 64u * sizeof(float));
        c->has_ff1 = 1;
    }
}

// ---- Test 1: ORHINT01 format validation, broken files, sidecar discovery ----

static void test_orhint01_format_and_broken(const char * scratch) {
    enum { D = 64, HD = 32, K = 2 };
    const int   lidx[K]   = { 0, 2 };
    const float scales[K] = { 0.25f, -0.5f };
    float       w0[D * HD], w1[D * HD];
    for (int i = 0; i < D * HD; ++i) {
        w0[i] = 0.2f * sinf((float) (i + 1) * 0.13f);
        w1[i] = 0.15f * cosf((float) (i + 1) * 0.21f);
    }
    const float * ws[K] = { w0, w1 };
    const char *  err   = NULL;

    // Valid round-trips for all 3 dtypes (memory + mmap file, with & without CRC).
    const int dtypes[3] = { ORE_HINT_F16, ORE_HINT_Q8_0, ORE_HINT_I8 };
    for (int di = 0; di < 3; ++di) {
        for (int with_crc = 0; with_crc <= 1; ++with_crc) {
            size_t    sz  = 0;
            uint8_t * buf = make_orhint01_buf(D, HD, K, lidx, scales, ws, dtypes[di], with_crc, &sz);
            ore_hints * hm = ore_hints_open_memory(buf, sz, &err);
            CHECK(hm != NULL, "format: open_memory failed dtype=%d crc=%d (%s)", dtypes[di], with_crc, err ? err : "");
            if (hm) {
                CHECK(ore_hints_d_model(hm) == D && ore_hints_dim(hm) == HD && ore_hints_n_layers(hm) == K &&
                          ore_hints_dtype(hm) == dtypes[di] && ore_hints_layer_index(hm, 0) == 0 &&
                          ore_hints_layer_index(hm, 1) == 2 && ore_hints_layer_index(hm, 2) == -1 &&
                          ore_hints_layer_scale(hm, 0) == 0.25f && ore_hints_layer_scale(hm, 1) == -0.5f,
                      "format: metadata mismatch dtype=%d", dtypes[di]);
                ore_hints_close(hm);
            }
            char hpath[4096];
            snprintf(hpath, sizeof hpath, "%s.fmt.orhint", scratch);
            CHECK(write_bytes_file(hpath, buf, sz), "format: write file");
            ore_hints * hf = ore_hints_open(hpath, &err);
            CHECK(hf != NULL && ore_hints_dtype(hf) == dtypes[di], "format: mmap open failed (%s)", err ? err : "");
            ore_hints_close(hf);
            remove(hpath);
            free(buf);
        }
    }

    // NULL / invalid metadata queries.
    CHECK(ore_hints_d_model(NULL) == 0 && ore_hints_dim(NULL) == 0 && ore_hints_n_layers(NULL) == 0 &&
              ore_hints_dtype(NULL) == 0 && ore_hints_layer_index(NULL, 0) == -1 && ore_hints_layer_scale(NULL, 0) == 0.0f,
          "format: NULL getters");
    CHECK(ore_hints_open(NULL, &err) == NULL && err != NULL, "broken: NULL path");
    CHECK(ore_hints_open("", &err) == NULL && err != NULL, "broken: empty path");
    CHECK(ore_hints_open("/nonexistent/path/to/nope.orhint", &err) == NULL, "broken: missing path");
    CHECK(ore_hints_open(".", &err) == NULL, "broken: directory path");
    CHECK(ore_hints_open_memory(NULL, 64, &err) == NULL, "broken: NULL memory");

    // Exhaustive broken-file mutations on a valid I8 + CRC buffer.
    size_t    base_sz  = 0;
    uint8_t * base_buf = make_orhint01_buf(D, HD, K, lidx, scales, ws, ORE_HINT_I8, 1, &base_sz);
    uint8_t * mut      = (uint8_t *) malloc(base_sz + 64);

#define EXPECT_BAD(desc, ptr, len)                                                         \
    do {                                                                                   \
        const char * e_ = NULL;                                                            \
        ore_hints *  h_ = ore_hints_open_memory((ptr), (len), &e_);                        \
        CHECK(h_ == NULL && e_ != NULL, "broken: %s must be rejected", (desc));            \
        if (h_) ore_hints_close(h_);                                                       \
    } while (0)

    EXPECT_BAD("0 bytes", base_buf, 0);
    EXPECT_BAD("7 bytes", base_buf, 7);
    EXPECT_BAD("31 bytes", base_buf, 31);
    EXPECT_BAD("truncated table", base_buf, 48);
    EXPECT_BAD("truncated data -1", base_buf, base_sz - 1);
    EXPECT_BAD("truncated data -64", base_buf, base_sz - 64);
    memcpy(mut, base_buf, base_sz); mut[base_sz] = 0;
    EXPECT_BAD("trailing byte +1", mut, base_sz + 1);

    // Wrong magic
    memcpy(mut, base_buf, base_sz); mut[7] = '2';
    EXPECT_BAD("wrong magic ORHINT02", mut, base_sz);
    memcpy(mut, base_buf, base_sz); memcpy(mut, "EYES0001", 8);
    EXPECT_BAD("wrong magic EYES0001", mut, base_sz);

    // Unknown flags
    memcpy(mut, base_buf, base_sz); uint32_t u = 2; memcpy(mut + 8, &u, 4);
    EXPECT_BAD("unknown flag bit", mut, base_sz);

    // Non-zero CRC when flag bit 0 is 0
    memcpy(mut, base_buf, base_sz); u = 0; memcpy(mut + 8, &u, 4);
    EXPECT_BAD("unexpected crc without flag", mut, base_sz);

    // Invalid d_model (0, 8, 24 not %16, 32768)
    const uint32_t bad_dm[4] = { 0, 8, 24, 32768 };
    for (int i = 0; i < 4; ++i) {
        memcpy(mut, base_buf, base_sz); memcpy(mut + 12, &bad_dm[i], 4);
        EXPECT_BAD("bad d_model", mut, base_sz);
    }

    // Invalid hint_dim (0, 4097)
    const uint32_t bad_hd[2] = { 0, 4097 };
    for (int i = 0; i < 2; ++i) {
        memcpy(mut, base_buf, base_sz); memcpy(mut + 16, &bad_hd[i], 4);
        EXPECT_BAD("bad hint_dim", mut, base_sz);
    }

    // Invalid n_layers (0, 65)
    const uint32_t bad_nl[2] = { 0, 65 };
    for (int i = 0; i < 2; ++i) {
        memcpy(mut, base_buf, base_sz); memcpy(mut + 20, &bad_nl[i], 4);
        EXPECT_BAD("bad n_layers", mut, base_sz);
    }

    // Invalid dtype (0, 4, 99)
    const uint32_t bad_dt[3] = { 0, 4, 99 };
    for (int i = 0; i < 3; ++i) {
        memcpy(mut, base_buf, base_sz); memcpy(mut + 24, &bad_dt[i], 4);
        EXPECT_BAD("bad dtype", mut, base_sz);
    }

    // Q8_0 with D not multiple of 32
    {
        size_t    qsz = 0;
        uint8_t * qbf = make_orhint01_buf(D, 20, 1, lidx, scales, ws, ORE_HINT_F16, 0, &qsz);
        u = ORE_HINT_Q8_0; memcpy(qbf + 24, &u, 4);
        EXPECT_BAD("Q8_0 D=20", qbf, qsz);
        free(qbf);
    }

    // Non-zero header padding byte (table ends at 32 + 2*16 = 64; test K=1 where table ends at 48, pad 48..63!)
    {
        size_t    p1sz = 0;
        uint8_t * p1   = make_orhint01_buf(D, HD, 1, lidx, scales, ws, ORE_HINT_I8, 0, &p1sz);
        p1[50]         = 0xAA;
        EXPECT_BAD("nonzero header pad", p1, p1sz);
        free(p1);
    }

    // Duplicate layer_idx, unsorted layer_idx, OOB layer_idx
    memcpy(mut, base_buf, base_sz); u = 0; memcpy(mut + 32 + 16, &u, 4);
    EXPECT_BAD("duplicate layer_idx", mut, base_sz);
    memcpy(mut, base_buf, base_sz); u = 3; memcpy(mut + 32, &u, 4); u = 1; memcpy(mut + 32 + 16, &u, 4);
    EXPECT_BAD("unsorted layer_idx", mut, base_sz);
    memcpy(mut, base_buf, base_sz); u = 64; memcpy(mut + 32 + 16, &u, 4);
    EXPECT_BAD("layer_idx >= 64", mut, base_sz);

    // Non-finite scale (NaN, +Inf, -Inf)
    const float bad_sc[3] = { NAN, INFINITY, -INFINITY };
    for (int i = 0; i < 3; ++i) {
        memcpy(mut, base_buf, base_sz); memcpy(mut + 32 + 4, &bad_sc[i], 4);
        EXPECT_BAD("non-finite scale", mut, base_sz);
    }

    // Misaligned / wrong data_offset
    memcpy(mut, base_buf, base_sz); uint64_t bad_off = 32; memcpy(mut + 32 + 8, &bad_off, 8);
    EXPECT_BAD("misaligned offset", mut, base_sz);
    memcpy(mut, base_buf, base_sz); bad_off = 64; memcpy(mut + 32 + 8, &bad_off, 8);
    EXPECT_BAD("wrong offset", mut, base_sz);

    // Single-bit flip in weight payload caught by CRC32
    memcpy(mut, base_buf, base_sz); mut[base_sz - 17] ^= 0x01;
    EXPECT_BAD("1-bit payload flip CRC32", mut, base_sz);

    // Non-finite row_scale in I8_ROW (even with CRC disabled)
    {
        size_t    isz = 0;
        uint8_t * ibf = make_orhint01_buf(D, HD, K, lidx, scales, ws, ORE_HINT_I8, 0, &isz);
        float     nanv = NAN;
        memcpy(ibf + 64 + 12, &nanv, 4);
        EXPECT_BAD("NaN row_scale", ibf, isz);
        free(ibf);
    }

    // Empty 0-byte file on disk
    {
        char epath[4096];
        snprintf(epath, sizeof epath, "%s.empty.orhint", scratch);
        write_bytes_file(epath, "", 0);
        CHECK(ore_hints_open(epath, &err) == NULL, "broken: 0-byte file on disk");
        remove(epath);
    }
#undef EXPECT_BAD

    // Auto-discovery beside model file (<model>.gguf.orhint and <stem>.orhint) + broken sidecar rejection!
    char mpath[4096], side1[4096], side2[4096];
    snprintf(mpath, sizeof mpath, "%s.side.gguf", scratch);
    snprintf(side1, sizeof side1, "%s.side.gguf.orhint", scratch);
    snprintf(side2, sizeof side2, "%s.side.orhint", scratch);
    remove(side1); remove(side2);
    CHECK(write_synth_gguf(mpath, 0, 0, 0), "sidecar: write gguf");

    // 1. No sidecar -> opens fine, has_hints == 0
    ore_model * m = ore_model_open(mpath, &err);
    CHECK(m != NULL && ore_model_has_hints(m) == 0 && ore_model_hint_dim(m) == 0 && ore_model_hint_layers(m) == 0,
          "sidecar: model without sidecar failed");
    ore_model_close(m);

    // 2. Valid <stem>.orhint -> auto-loaded!
    CHECK(write_bytes_file(side2, base_buf, base_sz), "sidecar: write <stem>.orhint");
    m = ore_model_open(mpath, &err);
    CHECK(m != NULL && ore_model_has_hints(m) == 1 && ore_model_hint_dim(m) == HD && ore_model_hint_layers(m) == K,
          "sidecar: <stem>.orhint auto-load failed (%s)", err ? err : "");
    ore_model_close(m);

    // 3. Broken <stem>.orhint -> ore_model_open MUST fail!
    memcpy(mut, base_buf, base_sz); mut[base_sz - 10] ^= 0x80;
    CHECK(write_bytes_file(side2, mut, base_sz), "sidecar: write broken <stem>.orhint");
    err = NULL;
    m   = ore_model_open(mpath, &err);
    CHECK(m == NULL && err != NULL, "sidecar: broken <stem>.orhint must fail ore_model_open");
    if (m) ore_model_close(m);
    remove(side2);

    // 4. Valid <model>.gguf.orhint -> auto-loaded!
    CHECK(write_bytes_file(side1, base_buf, base_sz), "sidecar: write <model>.gguf.orhint");
    m = ore_model_open(mpath, &err);
    CHECK(m != NULL && ore_model_has_hints(m) == 1, "sidecar: <model>.gguf.orhint auto-load failed");
    ore_model_close(m);
    remove(side1);

    // 5. Incompatible d_model / layer_idx >= n_layers -> rejected both auto and explicit!
    {
        const int   bad_li[1] = { 4 };  // model has 4 layers (0..3)
        size_t      bsz       = 0;
        uint8_t *   bbuf      = make_orhint01_buf(D, HD, 1, bad_li, scales, ws, ORE_HINT_I8, 1, &bsz);
        write_bytes_file(side2, bbuf, bsz);
        err = NULL;
        m   = ore_model_open(mpath, &err);
        CHECK(m == NULL && err != NULL, "sidecar: layer_idx >= n_layers must fail open");
        if (m) ore_model_close(m);
        remove(side2);

        m = ore_model_open(mpath, &err);
        CHECK(m != NULL, "compat: open model");
        if (m) {
            CHECK(ore_model_load_hints_memory(m, bbuf, bsz, &err) == ORE_ERR_INVALID,
                  "compat: explicit layer_idx OOB must fail");
            size_t    dsz  = 0;
            uint8_t * dbuf = make_orhint01_buf(32, HD, 1, lidx, scales, ws, ORE_HINT_I8, 1, &dsz);
            CHECK(ore_model_load_hints_memory(m, dbuf, dsz, &err) == ORE_ERR_INVALID,
                  "compat: explicit d_model mismatch must fail");
            free(dbuf);
            ore_model_close(m);
        }
        free(bbuf);
    }

    remove(mpath);
    free(base_buf);
    free(mut);
}

// ---- Test 2 & 3: Exact math, Voice Lock order, CPU/Metal parity, non-32 D ----

static void test_exact_math_and_parity(const char * scratch) {
    enum { D = 64, HD = 32, NS = 16000 };
    float clip[NS];
    fill_speech_clip(clip, NS);

    char mpath[4096];
    snprintf(mpath, sizeof mpath, "%s.math.gguf", scratch);
    CHECK(write_synth_gguf(mpath, 1, 1, 0), "math: write zero-l0-ff1 + ts gguf");

    const int   lidx[2]   = { 0, 2 };
    const float scales[2] = { 0.35f, -0.25f };
    float       w0[D * HD], w1[D * HD];
    for (int i = 0; i < D * HD; ++i) {
        w0[i] = 0.25f * sinf((float) (i + 1) * 0.17f);
        w1[i] = 0.20f * cosf((float) (i + 1) * 0.23f);
    }
    const float * ws[2] = { w0, w1 };

    // Hint sequence of length 10 (< T=13) to test missing trailing steps == zeros!
    enum { NH = 10 };
    float e[NH * HD];
    for (int t = 0; t < NH; ++t) {
        for (int k = 0; k < HD; ++k) e[t * HD + k] = (t == 4) ? 0.0f : (0.8f * sinf((float) (t * HD + k + 1) * 0.11f));
    }

    const int dtypes[3] = { ORE_HINT_F16, ORE_HINT_Q8_0, ORE_HINT_I8 };
    for (int di = 0; di < 3; ++di) {
        const char * err = NULL;
        ore_model *  m   = ore_model_open(mpath, &err);
        CHECK(m != NULL, "math: open model");
        size_t    hsz  = 0;
        uint8_t * hbuf = make_orhint01_buf(D, HD, 2, lidx, scales, ws, dtypes[di], 1, &hsz);
        CHECK(ore_model_load_hints_memory(m, hbuf, hsz, &err) == ORE_OK, "math: load hints dtype=%d", dtypes[di]);

        // Reconstruct exact dequantized W0 for layer 0 textbook reference.
        float w0_dq[D * HD];
        if (dtypes[di] == ORE_HINT_F16) {
            for (int i = 0; i < D * HD; ++i) w0_dq[i] = ore_f16_to_f32(ore_f32_to_f16(w0[i]));
        } else if (dtypes[di] == ORE_HINT_Q8_0) {
            const uint8_t * qptr = m->hints->layers[0].weights;
            for (int r = 0; r < D; ++r) {
                const uint8_t * blk = qptr + (size_t) r * ORE_Q80_BYTES;
                const float     sc  = ore_f16_to_f32(ore_rd16(blk));
                for (int k = 0; k < HD; ++k) w0_dq[r * HD + k] = sc * (float) ((const int8_t *) blk)[2 + k];
            }
        } else {
            const float *  rsc = m->hints->layers[0].row_scales;
            const int8_t * wq  = (const int8_t *) m->hints->layers[0].weights;
            for (int r = 0; r < D; ++r)
                for (int k = 0; k < HD; ++k) w0_dq[r * HD + k] = rsc[r] * (float) wq[r * HD + k];
        }

        // Exact layer-0 check on CPU generic + neon (Voice Lock OFF, offset = 0 and offset = -2!).
        const int offsets[2] = { 0, -2 };
        for (int oi = 0; oi < 2; ++oi) {
            ore_session * s = ore_session_open_kernels(m, 2, "generic");
            dump_cap      cap;
            memset(&cap, 0, sizeof cap);
            ore_session_set_dump(s, capture_cb, &cap);
            CHECK(ore_session_set_hints(s, e, NH, HD) == ORE_OK, "math: set hints");
            ore_session_set_hints_offset(s, offsets[oi]);
            const float * enc = NULL;
            int           T   = 0;
            CHECK(ore_encode(s, clip, NS, &enc, &T) && cap.has_pre && cap.has_ff1 && T == 13, "math: encode");

            float max_err = 0.0f;
            for (int t = 0; t < T; ++t) {
                const int idx = offsets[oi] + t;
                for (int c = 0; c < D; ++c) {
                    float add = 0.0f;
                    if (idx >= 0 && idx < NH) {
                        for (int k = 0; k < HD; ++k) add += e[idx * HD + k] * w0_dq[c * HD + k];
                        add *= scales[0];
                    }
                    const float want = cap.pre[t * D + c] + add;
                    const float got  = cap.ff1[t * D + c];
                    const float diff = fabsf(got - want);
                    if (diff > max_err) max_err = diff;
                    // Missing frames must be BIT-EXACT!
                    if (idx < 0 || idx >= NH) {
                        CHECK(memcmp(&got, &want, sizeof(float)) == 0,
                              "math: missing step t=%d idx=%d not bit-exact (got=%g want=%g)", t, idx, (double) got,
                              (double) want);
                    }
                }
            }
            const float tol = (dtypes[di] == ORE_HINT_F16) ? 1e-4f : 3e-2f;
            CHECK(max_err < tol, "math: dtype=%d off=%d max_err=%g (tol=%g)", dtypes[di], offsets[oi], (double) max_err,
                  (double) tol);

            // Compare generic vs neon (bit-identical!) and 1t vs 2t (bit-identical!).
            float enc_gen[128 * D];
            memcpy(enc_gen, enc, (size_t) T * D * sizeof(float));
            ore_session_close(s);

            const char * fast_k = ore_processor_kernels();
            ore_session * s_fast = ore_session_open_kernels(m, 2, fast_k);
            CHECK(ore_session_set_hints(s_fast, e, NH, HD) == ORE_OK, "math: set hints fast");
            ore_session_set_hints_offset(s_fast, offsets[oi]);
            const float * enc_f = NULL;
            int           Tf    = 0;
            CHECK(ore_encode(s_fast, clip, NS, &enc_f, &Tf) && Tf == T, "math: encode fast");
            CHECK(memcmp(enc_f, enc_gen, (size_t) T * D * sizeof(float)) == 0,
                  "math: %s diverged from generic (dtype=%d off=%d)", fast_k, dtypes[di], offsets[oi]);
            ore_session_close(s_fast);

            // Also verify CPU I8_ROW float-act (C3, mode=6) & per-frame-I8 (C4, mode=4): generic == neon bit-identical!
            if (dtypes[di] == ORE_HINT_I8) {
                const int cmodes[2] = { 4, 6 };
                for (int cmi = 0; cmi < 2; ++cmi) {
                    ore_session * sg = ore_session_open_kernels(m, 2, "generic");
                    ore_session * sn = ore_session_open_kernels(m, 2, fast_k);
                    sg->hint_mode_override = cmodes[cmi];
                    sn->hint_mode_override = cmodes[cmi];
                    ore_session_set_hints(sg, e, NH, HD);
                    ore_session_set_hints(sn, e, NH, HD);
                    ore_session_set_hints_offset(sg, offsets[oi]);
                    ore_session_set_hints_offset(sn, offsets[oi]);
                    const float *eg = NULL, *en = NULL;
                    int Tg = 0, Tn = 0;
                    CHECK(ore_encode(sg, clip, NS, &eg, &Tg) && ore_encode(sn, clip, NS, &en, &Tn) && Tg == T && Tn == T,
                          "math: i8 cmode=%d encode failed", cmodes[cmi]);
                    CHECK(memcmp(eg, en, (size_t) T * D * sizeof(float)) == 0,
                          "math: i8 cmode=%d %s diverged from generic", cmodes[cmi], fast_k);
                    double num = 0.0, den = 0.0;
                    for (int i = 0; i < T * D; ++i) {
                        const double df = (double) eg[i] - (double) enc_gen[i];
                        num += df * df; den += (double) enc_gen[i] * (double) enc_gen[i];
                    }
                    CHECK(den > 0.0 && sqrt(num / den) < 2e-2, "math: i8 cmode=%d rel_l2=%.5g vs f32",
                          cmodes[cmi], den > 0.0 ? sqrt(num / den) : 0.0);
                    ore_session_close(sg);
                    ore_session_close(sn);
                }
            }

            // Compare Metal across all Metal modes (batched FP16, unfused, BM16, batched FP32)!
#if ORE_HAS_METAL
            if (ore_metal_available()) {
                const int modes[4] = { 0, 1, 2, 3 };
                for (int mi = 0; mi < 4; ++mi) {
                    if (modes[mi] == 2 && dtypes[di] != ORE_HINT_I8) continue;
                    ore_session * sm = ore_session_open_kernels(m, 2, "metal");
                    CHECK(sm != NULL && strcmp(ore_session_kernels(sm), "metal") == 0, "math: metal open");
                    sm->hint_mode_override = modes[mi];
                    CHECK(ore_session_set_hints(sm, e, NH, HD) == ORE_OK, "math: set hints metal");
                    ore_session_set_hints_offset(sm, offsets[oi]);
                    const float * enc_m = NULL;
                    int           Tm    = 0;
                    CHECK(ore_encode(sm, clip, NS, &enc_m, &Tm) && Tm == T, "math: metal encode mode=%d", modes[mi]);
                    double num = 0.0, den = 0.0;
                    for (int i = 0; i < T * D; ++i) {
                        const double df = (double) enc_m[i] - (double) enc_gen[i];
                        num += df * df;
                        den += (double) enc_gen[i] * (double) enc_gen[i];
                    }
                    const double rel = den > 0.0 ? sqrt(num / den) : 0.0;
                    CHECK(rel < 2e-2, "math: Metal mode=%d dtype=%d off=%d rel_l2=%.5g vs CPU", modes[mi], dtypes[di],
                          offsets[oi], rel);
                    CHECK(copied_pages(ore_gguf_base(m->g), ore_gguf_file_bytes(m->g)) == 0,
                          "math: the graphics processor made its own copy of the model file");
                    ore_session_close(sm);
                }
            }
#endif
        }

        // The weights know voiced as 0 and 1, whatever a row says about whose part it
        // is, and a stretch of the owner's read alone counts as him: on the processor
        // and on the graphics chip alike.
        for (int metal = 0; metal < 2; ++metal) {
#if ORE_HAS_METAL
            if (metal && !ore_metal_available()) continue;
#else
            if (metal) continue;
#endif
            for (int again = 0; again < 2; ++again) {
                float emb[256], told[13 * 4], meant[13 * 4], out[2][128 * D];
                for (int i = 0; i < 256; ++i) emb[i] = sinf((float) (i + 1) * 0.13f);
                for (int t = 0; t < 13; ++t) {
                    float * r = told + t * 4;
                    r[0] = 0.6f; r[1] = 0.5f; r[2] = 0.1f; r[3] = t < 3 ? 0.0f : ORE_SPEAKER_OWNER_PART;
                    memcpy(meant + t * 4, r, 4 * sizeof(float));
                    if (t >= 3) meant[t * 4 + 3] = 1.0f;
                    if (t >= 3 && again) meant[t * 4] = meant[t * 4 + 1] = 0.75f;
                }
                int T = 0;
                for (int k = 0; k < 2; ++k) {
                    ore_session * s   = ore_session_open_kernels(m, 1, metal ? "metal" : "generic");
                    const float * enc = NULL;
                    CHECK(ore_session_set_speaker_cond(s, emb, k ? meant : told, 13) == (int) ORE_OK, "rows: set");
                    s->owner_floor = !k && again ? 0.75f : 0.0f;
                    CHECK(ore_encode(s, clip, NS, &enc, &T) && T == 13, "rows: encode");
                    memcpy(out[k], enc, (size_t) T * D * sizeof(float));
                    ore_session_close(s);
                }
                CHECK(!memcmp(out[0], out[1], (size_t) T * D * sizeof(float)), "rows: %s, %s: the weights saw other numbers",
                      metal ? "graphics chip" : "processor", again ? "read again" : "first reading");
            }
        }

        // Verify Voice Lock ON + Hints ON exact composition order:
        //   x_after = pre * (1 + gg + gf) + (bg + bf) + s_0 * (e @ W_0)
        {
            float emb[256], fddt[13 * 4];
            for (int i = 0; i < 256; ++i) emb[i] = sinf((float) (i + 1) * 0.13f);
            for (int t = 0; t < 13; ++t) {
                fddt[t * 4 + 0] = 0.6f; fddt[t * 4 + 1] = 0.5f; fddt[t * 4 + 2] = 0.1f; fddt[t * 4 + 3] = 1.0f;
            }
            ore_session * s_vl = ore_session_open_kernels(m, 1, "generic");
            dump_cap      cap_vl, cap_both;
            memset(&cap_vl, 0, sizeof cap_vl);
            memset(&cap_both, 0, sizeof cap_both);
            ore_session_set_dump(s_vl, capture_cb, &cap_vl);
            CHECK(ore_session_set_speaker_cond(s_vl, emb, fddt, 13) == (int) ORE_OK, "order: set vl");
            const float * enc1 = NULL;
            int           T1   = 0;
            CHECK(ore_encode(s_vl, clip, NS, &enc1, &T1) && cap_vl.has_ff1, "order: vl only");

            ore_session_set_dump(s_vl, capture_cb, &cap_both);
            CHECK(ore_session_set_hints(s_vl, e, NH, HD) == ORE_OK, "order: set hints with vl");
            const float * enc2 = NULL;
            int           T2   = 0;
            CHECK(ore_encode(s_vl, clip, NS, &enc2, &T2) && cap_both.has_ff1 && T2 == T1, "order: vl+hints");
            float max_err = 0.0f;
            for (int t = 0; t < T2; ++t) {
                for (int c = 0; c < D; ++c) {
                    float add = 0.0f;
                    if (t < NH) {
                        for (int k = 0; k < HD; ++k) add += e[t * HD + k] * w0_dq[c * HD + k];
                        add *= scales[0];
                    }
                    // Because Voice Lock runs FIRST and hints run SECOND,
                    // cap_both.ff1 == cap_vl.ff1 + s_0 * (e @ W_0) (unscaled by gamma)!
                    const float want = cap_vl.ff1[t * D + c] + add;
                    const float diff = fabsf(cap_both.ff1[t * D + c] - want);
                    if (diff > max_err) max_err = diff;
                }
            }
            const float tol = (dtypes[di] == ORE_HINT_F16) ? 1e-4f : 3e-2f;
            CHECK(max_err < tol, "order: VoiceLock-then-Hints mismatch dtype=%d max_err=%g", dtypes[di], (double) max_err);

            // Also verify Metal agrees with CPU when BOTH Voice Lock ON and Hints ON!
#if ORE_HAS_METAL
            if (ore_metal_available()) {
                ore_session * sm = ore_session_open_kernels(m, 2, "metal");
                CHECK(ore_session_set_speaker_cond(sm, emb, fddt, 13) == (int) ORE_OK, "order: metal vl");
                CHECK(ore_session_set_hints(sm, e, NH, HD) == ORE_OK, "order: metal hints");
                const float * enc_m = NULL;
                int           Tm    = 0;
                CHECK(ore_encode(sm, clip, NS, &enc_m, &Tm) && Tm == T2, "order: metal vl+hints encode");
                double num = 0.0, den = 0.0;
                for (int i = 0; i < Tm * D; ++i) {
                    const double df = (double) enc_m[i] - (double) enc2[i];
                    num += df * df;
                    den += (double) enc2[i] * (double) enc2[i];
                }
                CHECK(den > 0.0 && sqrt(num / den) < 2e-2, "order: Metal vs CPU with VL+Hints rel=%.5g",
                      den > 0.0 ? sqrt(num / den) : 0.0);
                ore_session_close(sm);
            }
#endif
            ore_session_close(s_vl);
        }

        free(hbuf);
        ore_model_close(m);
    }

    // Non-multiple-of-32 hint_dim (D=20) on F16 and I8_ROW across CPU and Metal!
    {
        enum { HD20 = 20 };
        float w20[D * HD20], e20[10 * HD20];
        for (int i = 0; i < D * HD20; ++i) w20[i] = 0.2f * sinf((float) (i + 1) * 0.29f);
        for (int i = 0; i < 10 * HD20; ++i) e20[i] = 0.6f * cosf((float) (i + 1) * 0.13f);
        const float * ws20[1] = { w20 };
        const int     li20[1] = { 1 };
        const float   sc20[1] = { 0.4f };
        const int     dts[2]  = { ORE_HINT_F16, ORE_HINT_I8 };
        for (int di = 0; di < 2; ++di) {
            const char * err = NULL;
            ore_model *  m   = ore_model_open(mpath, &err);
            size_t       sz  = 0;
            uint8_t *    buf = make_orhint01_buf(D, HD20, 1, li20, sc20, ws20, dts[di], 1, &sz);
            CHECK(ore_model_load_hints_memory(m, buf, sz, &err) == ORE_OK, "hd20: load dtype=%d", dts[di]);
            ore_session * sg = ore_session_open_kernels(m, 1, "generic");
            ore_session * sn = ore_session_open_kernels(m, 2, ore_processor_kernels());
            CHECK(ore_session_set_hints(sg, e20, 10, HD20) == ORE_OK, "hd20: set sg");
            CHECK(ore_session_set_hints(sn, e20, 10, HD20) == ORE_OK, "hd20: set sn");
            const float *eg = NULL, *en = NULL;
            int Tg = 0, Tn = 0;
            CHECK(ore_encode(sg, clip, NS, &eg, &Tg) && ore_encode(sn, clip, NS, &en, &Tn) && Tg == Tn, "hd20: encode");
            CHECK(memcmp(eg, en, (size_t) Tg * D * sizeof(float)) == 0, "hd20: generic vs neon mismatch");
#if ORE_HAS_METAL
            if (ore_metal_available()) {
                ore_session * sm = ore_session_open_kernels(m, 2, "metal");
                CHECK(ore_session_set_hints(sm, e20, 10, HD20) == ORE_OK, "hd20: set sm");
                const float * em = NULL;
                int           Tm = 0;
                CHECK(ore_encode(sm, clip, NS, &em, &Tm) && Tm == Tg, "hd20: metal encode");
                double num = 0.0, den = 0.0;
                for (int i = 0; i < Tm * D; ++i) {
                    const double df = (double) em[i] - (double) eg[i];
                    num += df * df; den += (double) eg[i] * (double) eg[i];
                }
                CHECK(den > 0.0 && sqrt(num / den) < 2e-2, "hd20: metal vs cpu rel=%.5g", sqrt(num / den));
                ore_session_close(sm);
            }
#endif
            ore_session_close(sg);
            ore_session_close(sn);
            free(buf);
            ore_model_close(m);
        }
    }

    remove(mpath);
}

// ---- Helper: compare full ore_run outputs bit-for-bit -----------------------

typedef struct {
    char *      text;
    int         n_tok, n_word;
    ore_token * tok;
    ore_word *  word;
    char *      tok_strs;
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

// ---- Test 4, 5, 6: Bit-exact identity, zero added memory, pieces, longform ----

static void test_bit_exact_streaming_and_longform(const char * scratch) {
    enum { D = 64, HD = 32 };
    char mpath[4096];
    snprintf(mpath, sizeof mpath, "%s.full.gguf", scratch);
    // Model with Voice Lock (TS FiLM+FDDT) AND VAD head (seg_max = 3.0 s) so 7.5 s clips get cut!
    CHECK(write_synth_gguf(mpath, 0, 1, 1), "full: write synthetic gguf");

    const int   lidx[2]   = { 0, 2 };
    const float scales[2] = { 0.8f, -0.7f };
    const float zscales[2] = { 0.0f, 0.0f };
    float       w0[D * HD], w1[D * HD];
    for (int i = 0; i < D * HD; ++i) {
        w0[i] = 0.45f * sinf((float) (i + 1) * 0.13f);
        w1[i] = 0.40f * cosf((float) (i + 1) * 0.19f);
    }
    const float * ws[2] = { w0, w1 };

    size_t    hsz = 0, zsz = 0;
    uint8_t * hbuf = make_orhint01_buf(D, HD, 2, lidx, scales, ws, ORE_HINT_I8, 1, &hsz);
    uint8_t * zbuf = make_orhint01_buf(D, HD, 2, lidx, zscales, ws, ORE_HINT_I8, 1, &zsz);

    // 1.8 s whole clip + 7.5 s long clip (cut at pause around 2.5 s -> >= 2 segments!).
    enum { NS_SHORT = 28800, NS_LONG = 120000 };
    float * short_clip = (float *) malloc(NS_SHORT * sizeof(float));
    float * long_clip  = (float *) calloc(NS_LONG, sizeof(float));
    fill_speech_clip(short_clip, NS_SHORT);
    fill_speech_clip(long_clip, NS_LONG);

    float emb[256], fddt[120 * 4];
    for (int i = 0; i < 256; ++i) emb[i] = cosf((float) (i + 1) * 0.09f);
    for (int t = 0; t < 120; ++t) {
        fddt[t * 4 + 0] = 0.7f; fddt[t * 4 + 1] = 0.6f; fddt[t * 4 + 2] = 0.1f; fddt[t * 4 + 3] = 1.0f;
    }

    float zeros[120 * HD];
    memset(zeros, 0, sizeof zeros);
    float hints_active[120 * HD];
    for (int t = 0; t < 120; ++t) {
        for (int k = 0; k < HD; ++k) {
            // Put non-zero hints in frames 0..9 and 55..95; leave middle frames 10..54 zero.
            hints_active[t * HD + k] =
                ((t < 10) || (t >= 55 && t < 95)) ? (1.2f * sinf((float) (t * HD + k + 1) * 0.17f)) : 0.0f;
        }
    }

    const char * backends[3] = { "generic", ore_processor_kernels(), "metal" };
    const int    n_backends  =
#if ORE_HAS_METAL
        ore_metal_available() ? 3 : 2;
#else
        2;
#endif

    for (int bi = 0; bi < n_backends; ++bi) {
        const char * bk  = backends[bi];
        const char * err = NULL;
        ore_model *  m_no = ore_model_open(mpath, &err);
        ore_model *  m_hi = ore_model_open(mpath, &err);
        ore_model *  m_zs = ore_model_open(mpath, &err);
        CHECK(m_no && m_hi && m_zs, "exact[%s]: open models", bk);
        CHECK(ore_model_load_hints_memory(m_hi, hbuf, hsz, &err) == ORE_OK, "exact[%s]: load hints", bk);
        CHECK(ore_model_load_hints_memory(m_zs, zbuf, zsz, &err) == ORE_OK, "exact[%s]: load zero-scale hints", bk);

        // Test BOTH Voice Lock OFF (vl=0) and Voice Lock ON (vl=1)!
        for (int vl = 0; vl <= 1; ++vl) {
            ore_session * s_no = ore_session_open_kernels(m_no, 2, bk);
            ore_session * s_hi = ore_session_open_kernels(m_hi, 2, bk);
            ore_session * s_zs = ore_session_open_kernels(m_zs, 2, bk);
            ore_session_set_marks(s_no, 0);
            ore_session_set_marks(s_hi, 0);
            ore_session_set_marks(s_zs, 0);
            if (vl) {
                CHECK(ore_session_set_speaker_cond(s_no, emb, fddt, 120) == (int) ORE_OK, "exact: vl s_no");
                CHECK(ore_session_set_speaker_cond(s_hi, emb, fddt, 120) == (int) ORE_OK, "exact: vl s_hi");
                CHECK(ore_session_set_speaker_cond(s_zs, emb, fddt, 120) == (int) ORE_OK, "exact: vl s_zs");
            }

            // (A) Whole take: encoder floats AND full ore_run text/tokens/words bit-exact!
            const float * enc_base = NULL;
            int           T_base   = 0;
            CHECK(ore_encode(s_no, short_clip, NS_SHORT, &enc_base, &T_base) && T_base > 0, "exact[%s vl=%d]: base enc",
                  bk, vl);
            float * base_copy = (float *) malloc((size_t) T_base * D * sizeof(float));
            memcpy(base_copy, enc_base, (size_t) T_base * D * sizeof(float));

            CHECK(ore_run(s_no, short_clip, NS_SHORT) == ORE_OK, "exact[%s vl=%d]: base run", bk, vl);
            run_snap snap_short;
            snap_capture(s_no, &snap_short);

            // A1: Model WITH ORHINT01, no hints set -> bit-exact + zero hint memory!
            const float * enc_cur = NULL;
            int           T_cur   = 0;
            CHECK(ore_encode(s_hi, short_clip, NS_SHORT, &enc_cur, &T_cur) && T_cur == T_base &&
                      memcmp(enc_cur, base_copy, (size_t) T_base * D * sizeof(float)) == 0,
                  "exact[%s vl=%d]: model-with-hints no-hints enc mismatch", bk, vl);
            CHECK(s_hi->hints_buf == NULL && s_hi->hint_in.xp.p == NULL && s_hi->hint_in.q80.mem == NULL &&
                      s_hi->hint_eq.p == NULL,
                  "exact[%s vl=%d]: hint buffers allocated when no hints set", bk, vl);
            CHECK(ore_run(s_hi, short_clip, NS_SHORT) == ORE_OK && snap_equal(&snap_short, s_hi),
                  "exact[%s vl=%d]: model-with-hints no-hints run mismatch", bk, vl);

            // A2: All-zero set_hints -> bit-exact + zero hint memory!
            const size_t fp_before = current_phys_footprint();
            CHECK(ore_session_set_hints(s_hi, zeros, 40, HD) == ORE_OK && ore_session_hint_steps(s_hi) == 40 &&
                      s_hi->hints_buf == NULL && s_hi->hints_nonzero == 0,
                  "exact[%s vl=%d]: all-zero set_hints must allocate nothing", bk, vl);
            CHECK(ore_encode(s_hi, short_clip, NS_SHORT, &enc_cur, &T_cur) && T_cur == T_base &&
                      memcmp(enc_cur, base_copy, (size_t) T_base * D * sizeof(float)) == 0,
                  "exact[%s vl=%d]: all-zero set_hints enc mismatch", bk, vl);
            CHECK(ore_run(s_hi, short_clip, NS_SHORT) == ORE_OK && snap_equal(&snap_short, s_hi),
                  "exact[%s vl=%d]: all-zero set_hints run mismatch", bk, vl);
            const size_t fp_after = current_phys_footprint();
            if (fp_before > 0 && fp_after > fp_before) {
                CHECK(fp_after - fp_before < 256u * 1024u,
                      "exact[%s vl=%d]: unexpected phys_footprint growth on zero hints (%zu B)", bk, vl,
                      fp_after - fp_before);
            }

            // A3: All-zero piece-by-piece append_hints -> bit-exact + zero hint memory!
            CHECK(ore_session_set_hints(s_hi, NULL, 0, 0) == ORE_OK, "exact: clear");
            const int chunks[4] = { 1, 3, 7, 25 };
            for (int ci = 0; ci < 4; ++ci) {
                CHECK(ore_session_append_hints(s_hi, zeros, chunks[ci], HD) == ORE_OK, "exact: append zero chunk");
            }
            CHECK(ore_session_hint_steps(s_hi) == 36 && s_hi->hints_buf == NULL && s_hi->hints_nonzero == 0,
                  "exact[%s vl=%d]: all-zero append_hints allocated memory", bk, vl);
            CHECK(ore_encode(s_hi, short_clip, NS_SHORT, &enc_cur, &T_cur) && T_cur == T_base &&
                      memcmp(enc_cur, base_copy, (size_t) T_base * D * sizeof(float)) == 0,
                  "exact[%s vl=%d]: all-zero append_hints enc mismatch", bk, vl);

            // A4: Active hints MUST change output, then clearing MUST restore bit-exact identity!
            CHECK(ore_session_set_hints(s_hi, hints_active, 40, HD) == ORE_OK && s_hi->hints_nonzero == 1,
                  "exact: set active hints");
            CHECK(ore_encode(s_hi, short_clip, NS_SHORT, &enc_cur, &T_cur) && T_cur == T_base &&
                      memcmp(enc_cur, base_copy, (size_t) T_base * D * sizeof(float)) != 0,
                  "exact[%s vl=%d]: active hints had no effect", bk, vl);
            float * active_copy = (float *) malloc((size_t) T_base * D * sizeof(float));
            memcpy(active_copy, enc_cur, (size_t) T_base * D * sizeof(float));

            // Piece-by-piece append_hints (chunks 1, 3, 7, 25 + 0 + 4 = 40) MUST be BIT-IDENTICAL to whole set_hints!
            CHECK(ore_session_set_hints(s_hi, NULL, 0, 0) == ORE_OK, "exact: clear before piece");
            const int pchunks[6] = { 1, 3, 0, 7, 25, 4 };
            int       pos        = 0;
            for (int ci = 0; ci < 6; ++ci) {
                CHECK(ore_session_append_hints(s_hi, hints_active + (size_t) pos * HD, pchunks[ci], HD) == ORE_OK,
                      "exact: append active chunk");
                pos += pchunks[ci];
            }
            CHECK(ore_session_hint_steps(s_hi) == 40, "exact: piece step count");
            ore_session_trim(s_hi);  // trim must preserve configured hints!
            CHECK(ore_session_hint_steps(s_hi) == 40 && s_hi->hints_nonzero == 1, "exact: trim wiped hints");
            CHECK(ore_encode(s_hi, short_clip, NS_SHORT, &enc_cur, &T_cur) && T_cur == T_base &&
                      memcmp(enc_cur, active_copy, (size_t) T_base * D * sizeof(float)) == 0,
                  "exact[%s vl=%d]: piece-by-piece append_hints diverged from whole set_hints", bk, vl);

            // Clearing hints restores bit-exact baseline!
            CHECK(ore_session_set_hints(s_hi, NULL, 0, 0) == ORE_OK && s_hi->hints_buf == NULL, "exact: clear after active");
            CHECK(ore_encode(s_hi, short_clip, NS_SHORT, &enc_cur, &T_cur) && T_cur == T_base &&
                      memcmp(enc_cur, base_copy, (size_t) T_base * D * sizeof(float)) == 0,
                  "exact[%s vl=%d]: clear did not restore bit-exact baseline", bk, vl);
            CHECK(ore_run(s_hi, short_clip, NS_SHORT) == ORE_OK && snap_equal(&snap_short, s_hi),
                  "exact[%s vl=%d]: clear did not restore bit-exact run", bk, vl);

            // A5: All-zero s_l ORHINT01 with active non-zero hints -> bit-exact baseline!
            CHECK(ore_session_set_hints(s_zs, hints_active, 40, HD) == ORE_OK, "exact: zero-scale set");
            CHECK(ore_encode(s_zs, short_clip, NS_SHORT, &enc_cur, &T_cur) && T_cur == T_base &&
                      memcmp(enc_cur, base_copy, (size_t) T_base * D * sizeof(float)) == 0,
                  "exact[%s vl=%d]: s_l=0 hints diverged from baseline", bk, vl);

            // (B) Legacy model (m_no): setting hints returns OK, allocates 0 bytes, bit-exact!
            CHECK(ore_session_set_hints(s_no, hints_active, 40, HD) == ORE_OK && s_no->hints_buf == NULL,
                  "exact[%s vl=%d]: legacy model allocated hints", bk, vl);
            CHECK(ore_encode(s_no, short_clip, NS_SHORT, &enc_cur, &T_cur) && T_cur == T_base &&
                      memcmp(enc_cur, base_copy, (size_t) T_base * D * sizeof(float)) == 0,
                  "exact[%s vl=%d]: legacy model with hints diverged", bk, vl);
            ore_session_set_hints(s_no, NULL, 0, 0);

            // (C) Long take that is CUT into multiple segments (7.5 s > seg_max = 3.0 s)!
            CHECK(ore_needs_segments(m_hi, NS_LONG) == 1, "longform: expected ore_needs_segments == 1");
            {
                ore_segment * segs = NULL;
                int           nseg = 0;
                CHECK(ore_segments(s_hi, long_clip, NS_LONG, &segs, &nseg) && nseg >= 2,
                      "longform[%s vl=%d]: expected >=2 segments, got %d", bk, vl, nseg);
                free(segs);
            }
            CHECK(ore_run(s_no, long_clip, NS_LONG) == ORE_OK, "longform[%s vl=%d]: base run", bk, vl);
            run_snap snap_long;
            snap_capture(s_no, &snap_long);

            CHECK(ore_session_set_hints(s_hi, NULL, 0, 0) == ORE_OK, "longform: clear");
            CHECK(ore_run(s_hi, long_clip, NS_LONG) == ORE_OK && snap_equal(&snap_long, s_hi),
                  "longform[%s vl=%d]: no-hints cut take mismatch", bk, vl);

            CHECK(ore_session_set_hints(s_hi, zeros, 120, HD) == ORE_OK, "longform: zeros");
            CHECK(ore_run(s_hi, long_clip, NS_LONG) == ORE_OK && snap_equal(&snap_long, s_hi),
                  "longform[%s vl=%d]: all-zero cut take mismatch", bk, vl);

            // Verify cut long take with active hints runs cleanly without error!
            CHECK(ore_session_set_hints(s_hi, hints_active, 120, HD) == ORE_OK, "longform: set active");
            CHECK(ore_run(s_hi, long_clip, NS_LONG) == ORE_OK, "longform[%s vl=%d]: active cut take failed", bk, vl);

            // Verify segment offset alignment directly: hints ONLY at global steps 55..95
            // must leave frames 0..20 (segment 0) bit-identical and alter frames at offset 55!
            float * late_hints = (float *) calloc(120 * HD, sizeof(float));
            memcpy(late_hints + 55 * HD, hints_active + 55 * HD, 40 * HD * sizeof(float));
            CHECK(ore_session_set_hints(s_hi, late_hints, 120, HD) == ORE_OK, "longform: set late hints");
            ore_session_set_hints_offset(s_hi, 0);
            CHECK(ore_encode(s_hi, short_clip, NS_SHORT, &enc_cur, &T_cur) && T_cur == T_base, "longform: seg0 enc");
            // Frames 0..T_base (< 23) have all-zero hints in late_hints -> exact match to base_copy!
            float max_seg0 = 0.0f;
            for (int i = 0; i < T_base * D; ++i) {
                float df = fabsf(enc_cur[i] - base_copy[i]);
                if (df > max_seg0) max_seg0 = df;
            }
            CHECK(max_seg0 < 1e-5f, "longform[%s vl=%d]: seg0 affected by late hints (max=%g)", bk, vl,
                  (double) max_seg0);
            ore_session_set_hints_offset(s_hi, 55);
            CHECK(ore_encode(s_hi, short_clip, NS_SHORT, &enc_cur, &T_cur) && T_cur == T_base &&
                      memcmp(enc_cur, base_copy, (size_t) T_base * D * sizeof(float)) != 0,
                  "longform[%s vl=%d]: seg at offset 55 missed late hints", bk, vl);
            free(late_hints);

            // (D) Pieces via ore_stream: no hints vs all-zero hints bit-exact, plus active streaming hints!
            ore_session_set_hints(s_no, NULL, 0, 0);
            ore_session_set_hints(s_hi, NULL, 0, 0);
            ore_stream_config scfg;
            ore_stream_config_default(&scfg);
            scfg.step_ms       = 480;
            scfg.max_window_ms = 2000;
            ore_stream * st_no = ore_stream_open(s_no, &scfg);
            ore_stream * st_hi = ore_stream_open(s_hi, &scfg);
            CHECK(st_no && st_hi, "stream[%s vl=%d]: open", bk, vl);
            ore_stream_snapshot sn_no, sn_hi;
            for (int off = 0; off < NS_SHORT; off += 6400) {
                const int n = ORE_MIN(6400, NS_SHORT - off);
                const int hs = n / 1280;
                CHECK(ore_stream_feed(st_no, short_clip + off, n) == ORE_OK, "stream: feed no");
                CHECK(ore_stream_feed(st_hi, short_clip + off, n) == ORE_OK, "stream: feed hi");
                CHECK(ore_stream_feed_hints(st_hi, zeros, hs, HD) == ORE_OK, "stream: feed zero hints");
                CHECK(ore_stream_peek(st_no, &sn_no) == ORE_OK && ore_stream_peek(st_hi, &sn_hi) == ORE_OK,
                      "stream: peek");
                CHECK(strcmp(sn_no.full_text, sn_hi.full_text) == 0 &&
                          strcmp(sn_no.committed, sn_hi.committed) == 0,
                      "stream[%s vl=%d]: all-zero stream hints diverged on peek", bk, vl);
            }
            CHECK(ore_stream_flush(st_no, &sn_no) == ORE_OK && ore_stream_flush(st_hi, &sn_hi) == ORE_OK,
                  "stream: flush");
            CHECK(strcmp(sn_no.full_text, sn_hi.full_text) == 0 && strcmp(sn_no.committed, sn_hi.committed) == 0,
                  "stream[%s vl=%d]: all-zero stream hints diverged on flush", bk, vl);

            // Reset clears stream hints, then feed active hints piece by piece across > max_window_ms!
            CHECK(ore_stream_reset(st_hi) == ORE_OK && ore_session_hint_steps(s_hi) == 0,
                  "stream[%s vl=%d]: reset must clear hints", bk, vl);
            for (int off = 0, stp = 0; off < 48000; off += 6400) {
                const int n  = ORE_MIN(6400, 48000 - off);
                const int hs = n / 1280;
                CHECK(ore_stream_feed(st_hi, long_clip + off, n) == ORE_OK, "stream: feed active audio");
                CHECK(ore_stream_feed_hints(st_hi, hints_active + (size_t) stp * HD, hs, HD) == ORE_OK,
                      "stream: feed active hints");
                CHECK(ore_stream_peek(st_hi, &sn_hi) == ORE_OK, "stream: peek active");
                stp += hs;
            }
            CHECK(ore_stream_flush(st_hi, &sn_hi) == ORE_OK && sn_hi.is_final == 1, "stream: flush active");
            ore_stream_close(st_no);
            ore_stream_close(st_hi);

            // (E) Invalid API inputs rejected without corrupting existing hints!
            CHECK(ore_session_set_hints(s_hi, hints_active, 10, HD) == ORE_OK, "api: setup");
            CHECK(ore_session_set_hints(NULL, hints_active, 10, HD) == ORE_ERR_INVALID, "api: NULL session");
            CHECK(ore_session_set_hints(s_hi, hints_active, -1, HD) == ORE_ERR_INVALID, "api: n<0");
            CHECK(ore_session_set_hints(s_hi, NULL, 5, HD) == ORE_ERR_INVALID, "api: NULL ptr n>0");
            CHECK(ore_session_set_hints(s_hi, hints_active, 5, HD + 1) == ORE_ERR_INVALID, "api: wrong dim");
            float bad_e[HD];
            memset(bad_e, 0, sizeof bad_e);
            bad_e[3] = NAN;
            CHECK(ore_session_set_hints(s_hi, bad_e, 1, HD) == ORE_ERR_INVALID, "api: NaN rejected");
            CHECK(ore_session_append_hints(s_hi, bad_e, 1, HD) == ORE_ERR_INVALID, "api: append NaN rejected");
            CHECK(ore_session_hint_steps(s_hi) == 10, "api: failed calls must preserve previous hints");

            snap_free(&snap_short);
            snap_free(&snap_long);
            free(base_copy);
            free(active_copy);
            ore_session_close(s_no);
            ore_session_close(s_hi);
            ore_session_close(s_zs);
        }

        ore_model_close(m_no);
        ore_model_close(m_hi);
        ore_model_close(m_zs);
    }

    free(short_clip);
    free(long_clip);
    free(hbuf);
    free(zbuf);
    remove(mpath);
}

// ---- Voice 5.1-scale streaming GGUF builder & competing-design benchmark ----

static size_t q4k_bytes(uint64_t n_elem) { return (size_t) (n_elem / ORE_Q4K_BLOCK) * ORE_Q4K_BYTES; }

typedef struct {
    char     name[96];
    uint32_t type;
    uint32_t n_dims;
    uint64_t dims[4];
    size_t   bytes;
    uint64_t off;
} v51_tmeta;

static void v51_reg(v51_tmeta * arr, int * nt, uint64_t * doff, const char * name, uint32_t type, uint32_t nd,
                    uint64_t d0, uint64_t d1, uint64_t d2, uint64_t d3) {
    v51_tmeta * t = &arr[(*nt)++];
    memset(t, 0, sizeof(*t));
    snprintf(t->name, sizeof t->name, "%s", name);
    t->type    = type;
    t->n_dims  = nd;
    t->dims[0] = d0; t->dims[1] = d1; t->dims[2] = d2; t->dims[3] = d3;
    uint64_t n = 1;
    for (uint32_t i = 0; i < nd; ++i) n *= t->dims[i];
    t->bytes = (type == ORE_T_Q4_K) ? q4k_bytes(n) : (size_t) n * sizeof(float);
    t->off   = *doff;
    *doff    = (*doff + t->bytes + 31u) & ~(uint64_t) 31u;
}

// Streams a Voice 5.1-dimension Q4_K GGUF directly to disk with < 20 MB RAM:
//   d_model=1024, d_ff=4096, n_heads=8, sub_ch=256, n_mels=128, conv_kernel=9.
static int write_v51_bench_gguf(const char * path, int n_layers) {
    enum { D = 1024, NH = 8, DFF = 4096, KK = 9, NMEL = 128, SC = 256, PH = 64, JH = 64, PV = 4, ND = 2 };
    const int   max_t = 32 + n_layers * 32;
    v51_tmeta * tm    = (v51_tmeta *) calloc((size_t) max_t, sizeof(v51_tmeta));
    int         nt    = 0;
    uint64_t    doff  = 0;

    v51_reg(tm, &nt, &doff, "enc.pre_encode.conv.0.weight", ORE_T_F32, 4, 3, 3, 1, SC);
    v51_reg(tm, &nt, &doff, "enc.pre_encode.conv.0.bias", ORE_T_F32, 1, SC, 0, 0, 0);
    v51_reg(tm, &nt, &doff, "enc.pre_encode.conv.2.weight", ORE_T_F32, 4, 3, 3, 1, SC);
    v51_reg(tm, &nt, &doff, "enc.pre_encode.conv.2.bias", ORE_T_F32, 1, SC, 0, 0, 0);
    v51_reg(tm, &nt, &doff, "enc.pre_encode.conv.3.weight", ORE_T_F32, 4, 1, 1, SC, SC);
    v51_reg(tm, &nt, &doff, "enc.pre_encode.conv.3.bias", ORE_T_F32, 1, SC, 0, 0, 0);
    v51_reg(tm, &nt, &doff, "enc.pre_encode.conv.5.weight", ORE_T_F32, 4, 3, 3, 1, SC);
    v51_reg(tm, &nt, &doff, "enc.pre_encode.conv.5.bias", ORE_T_F32, 1, SC, 0, 0, 0);
    v51_reg(tm, &nt, &doff, "enc.pre_encode.conv.6.weight", ORE_T_F32, 4, 1, 1, SC, SC);
    v51_reg(tm, &nt, &doff, "enc.pre_encode.conv.6.bias", ORE_T_F32, 1, SC, 0, 0, 0);
    v51_reg(tm, &nt, &doff, "enc.pre_encode.out.weight", ORE_T_Q4_K, 2, SC * (NMEL / 8), D, 0, 0);
    v51_reg(tm, &nt, &doff, "enc.pre_encode.out.bias", ORE_T_F32, 1, D, 0, 0, 0);

    for (int l = 0; l < n_layers; ++l) {
        char n[96];
#define BN(s) (snprintf(n, sizeof n, "enc.blocks.%d." s, l), n)
        v51_reg(tm, &nt, &doff, BN("norm_ff1.weight"), ORE_T_F32, 1, D, 0, 0, 0);
        v51_reg(tm, &nt, &doff, BN("norm_ff1.bias"), ORE_T_F32, 1, D, 0, 0, 0);
        v51_reg(tm, &nt, &doff, BN("ff1.linear1.weight"), ORE_T_Q4_K, 2, D, DFF, 0, 0);
        v51_reg(tm, &nt, &doff, BN("ff1.linear2.weight"), ORE_T_Q4_K, 2, DFF, D, 0, 0);
        v51_reg(tm, &nt, &doff, BN("norm_attn.weight"), ORE_T_F32, 1, D, 0, 0, 0);
        v51_reg(tm, &nt, &doff, BN("norm_attn.bias"), ORE_T_F32, 1, D, 0, 0, 0);
        v51_reg(tm, &nt, &doff, BN("attn.linear_q.weight"), ORE_T_Q4_K, 2, D, D, 0, 0);
        v51_reg(tm, &nt, &doff, BN("attn.linear_k.weight"), ORE_T_Q4_K, 2, D, D, 0, 0);
        v51_reg(tm, &nt, &doff, BN("attn.linear_v.weight"), ORE_T_Q4_K, 2, D, D, 0, 0);
        v51_reg(tm, &nt, &doff, BN("attn.linear_out.weight"), ORE_T_Q4_K, 2, D, D, 0, 0);
        v51_reg(tm, &nt, &doff, BN("attn.linear_pos.weight"), ORE_T_Q4_K, 2, D, D, 0, 0);
        v51_reg(tm, &nt, &doff, BN("attn.pos_bias_u"), ORE_T_F32, 2, D / NH, NH, 0, 0);
        v51_reg(tm, &nt, &doff, BN("attn.pos_bias_v"), ORE_T_F32, 2, D / NH, NH, 0, 0);
        v51_reg(tm, &nt, &doff, BN("norm_conv.weight"), ORE_T_F32, 1, D, 0, 0, 0);
        v51_reg(tm, &nt, &doff, BN("norm_conv.bias"), ORE_T_F32, 1, D, 0, 0, 0);
        v51_reg(tm, &nt, &doff, BN("conv.pointwise1.weight"), ORE_T_Q4_K, 3, 1, D, 2 * D, 0);
        v51_reg(tm, &nt, &doff, BN("conv.pointwise2.weight"), ORE_T_Q4_K, 3, 1, D, D, 0);
        v51_reg(tm, &nt, &doff, BN("conv.depthwise.weight"), ORE_T_F32, 3, KK, 1, D, 0);
        v51_reg(tm, &nt, &doff, BN("conv.bn.weight"), ORE_T_F32, 1, D, 0, 0, 0);
        v51_reg(tm, &nt, &doff, BN("conv.bn.bias"), ORE_T_F32, 1, D, 0, 0, 0);
        v51_reg(tm, &nt, &doff, BN("conv.bn.running_mean"), ORE_T_F32, 1, D, 0, 0, 0);
        v51_reg(tm, &nt, &doff, BN("conv.bn.running_var"), ORE_T_F32, 1, D, 0, 0, 0);
        v51_reg(tm, &nt, &doff, BN("norm_ff2.weight"), ORE_T_F32, 1, D, 0, 0, 0);
        v51_reg(tm, &nt, &doff, BN("norm_ff2.bias"), ORE_T_F32, 1, D, 0, 0, 0);
        v51_reg(tm, &nt, &doff, BN("ff2.linear1.weight"), ORE_T_Q4_K, 2, D, DFF, 0, 0);
        v51_reg(tm, &nt, &doff, BN("ff2.linear2.weight"), ORE_T_Q4_K, 2, DFF, D, 0, 0);
        v51_reg(tm, &nt, &doff, BN("norm_out.weight"), ORE_T_F32, 1, D, 0, 0, 0);
        v51_reg(tm, &nt, &doff, BN("norm_out.bias"), ORE_T_F32, 1, D, 0, 0, 0);
#undef BN
    }
    v51_reg(tm, &nt, &doff, "pred.embed.weight", ORE_T_F32, 2, PH, PV, 0, 0);
    v51_reg(tm, &nt, &doff, "pred.lstm.0.Wx", ORE_T_F32, 2, PH, 4 * PH, 0, 0);
    v51_reg(tm, &nt, &doff, "pred.lstm.0.Wh", ORE_T_F32, 2, PH, 4 * PH, 0, 0);
    v51_reg(tm, &nt, &doff, "pred.lstm.0.bias", ORE_T_F32, 1, 4 * PH, 0, 0, 0);
    v51_reg(tm, &nt, &doff, "joint.enc.weight", ORE_T_Q4_K, 2, D, JH, 0, 0);
    v51_reg(tm, &nt, &doff, "joint.enc.bias", ORE_T_F32, 1, JH, 0, 0, 0);
    v51_reg(tm, &nt, &doff, "joint.pred.weight", ORE_T_F32, 2, PH, JH, 0, 0);
    v51_reg(tm, &nt, &doff, "joint.pred.bias", ORE_T_F32, 1, JH, 0, 0, 0);
    v51_reg(tm, &nt, &doff, "joint.out.weight", ORE_T_F32, 2, JH, PV + ND, 0, 0);
    v51_reg(tm, &nt, &doff, "joint.out.bias", ORE_T_F32, 1, PV + ND, 0, 0, 0);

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
    bb_kv_u32(&kv, "stt.parakeet.encoder.n_layers", (uint32_t) n_layers); ++n_kv;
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
    bb_str(&kv, "a"); bb_str(&kv, "b"); bb_str(&kv, "c"); bb_str(&kv, "<blk>"); ++n_kv;

    bytebuf hdr = { 0 };
    bb_push(&hdr, "GGUF", 4);
    bb_u32(&hdr, 3);
    bb_u64(&hdr, (uint64_t) nt);
    bb_u64(&hdr, n_kv);
    bb_push(&hdr, kv.p, kv.len);
    free(kv.p);
    for (int i = 0; i < nt; ++i) {
        bb_str(&hdr, tm[i].name);
        bb_u32(&hdr, tm[i].n_dims);
        for (uint32_t d = 0; d < tm[i].n_dims; ++d) bb_u64(&hdr, tm[i].dims[d]);
        bb_u32(&hdr, tm[i].type);
        bb_u64(&hdr, tm[i].off);
    }
    while (hdr.len & 31u) bb_u8(&hdr, 0);

    FILE * f = fopen(path, "wb");
    if (!f) { free(hdr.p); free(tm); return 0; }
    fwrite(hdr.p, 1, hdr.len, f);
    free(hdr.p);

    // Stream tensor payloads using a small 2.4 MB reusable buffer (< 3 MB RAM!).
    size_t    max_b = 0;
    for (int i = 0; i < nt; ++i) if (tm[i].bytes > max_b) max_b = tm[i].bytes;
    uint8_t * zbuf  = (uint8_t *) calloc(1, max_b + 32u);
    uint8_t * qbuf  = (uint8_t *) calloc(1, max_b + 32u);
    // Fill qbuf with valid small Q4_K blocks (d=0.002, dmin=0.001, scales=16).
    const uint16_t qd = ore_f32_to_f16(0.001f), qm = ore_f32_to_f16(0.0005f);
    for (size_t off = 0; off + ORE_Q4K_BYTES <= max_b; off += ORE_Q4K_BYTES) {
        memcpy(qbuf + off, &qd, 2);
        memcpy(qbuf + off + 2, &qm, 2);
        for (int j = 4; j < 12; ++j) qbuf[off + j] = 8u;
        for (int j = 16; j < 144; ++j) qbuf[off + j] = (uint8_t) ((j * 37u) & 0xffu);
    }
    float ones[D];
    for (int i = 0; i < D; ++i) ones[i] = 1.0f;

    for (int i = 0; i < nt; ++i) {
        const size_t pad = ((tm[i].bytes + 31u) & ~(size_t) 31u) - tm[i].bytes;
        if (tm[i].type == ORE_T_Q4_K) {
            fwrite(qbuf, 1, tm[i].bytes, f);
        } else if (strstr(tm[i].name, ".weight") && tm[i].n_dims == 1 && tm[i].dims[0] == D) {
            fwrite(ones, 1, tm[i].bytes, f);
        } else if (strstr(tm[i].name, "running_var")) {
            fwrite(ones, 1, tm[i].bytes, f);
        } else {
            fwrite(zbuf, 1, tm[i].bytes, f);
        }
        if (pad) fwrite(zbuf, 1, pad, f);
    }
    fclose(f);
    free(zbuf);
    free(qbuf);
    free(tm);
    return 1;
}

static int cmp_dbl(const void * a, const void * b) {
    const double da = *(const double *) a, db = *(const double *) b;
    return da < db ? -1 : (da > db ? 1 : 0);
}

static void run_bench_suite(const char * scratch) {
    enum { D = 1024, HD = 256, K = 12, NS = 160000 };  // 10.0 s @ 16 kHz -> T = 125 frames!
    char mpath12[4096], mpath32[4096];
    snprintf(mpath12, sizeof mpath12, "%s.v51_12l.gguf", scratch);
    snprintf(mpath32, sizeof mpath32, "%s.v51_32l.gguf", scratch);

    printf("Building synthetic Voice 5.1-scale models (d_model=%d, d_ff=4096, D=%d, K=%d hinted layers, 10.0 s clip)...\n",
           D, HD, K);
    if (!write_v51_bench_gguf(mpath12, 12) || !write_v51_bench_gguf(mpath32, 32)) {
        printf("FAILED to write bench models\n");
        ++g_fails;
        return;
    }

    float * clip = (float *) malloc(NS * sizeof(float));
    fill_speech_clip(clip, NS);

    // Build deterministic realistic hint matrices for 12 layers + 125 steps of 256-d hints.
    float * e = (float *) malloc(125u * HD * sizeof(float));
    for (int i = 0; i < 125 * HD; ++i) e[i] = 2.0f * sinf((float) (i + 1) * 0.07f);
    float * zeros = (float *) calloc(125u * HD, sizeof(float));

    float * W_mem[K];
    const float * W_ptrs[K];
    float   scales[K];
    int     lidx12[K], lidx32[K];
    const int l32_sel[K] = { 0, 2, 5, 8, 11, 14, 17, 20, 23, 26, 29, 31 };
    for (int k = 0; k < K; ++k) {
        lidx12[k] = k;
        lidx32[k] = l32_sel[k];
        scales[k] = 0.05f * (float) ((k & 1) ? -1 : 1);
        W_mem[k]  = (float *) malloc((size_t) D * HD * sizeof(float));
        W_ptrs[k] = W_mem[k];
        for (int i = 0; i < D * HD; ++i) {
            W_mem[k][i] = (0.06f * sinf((float) ((k + 1) * 131 + i) * 0.031f));
        }
    }

    size_t    sz_f16 = 0, sz_q80 = 0, sz_i8 = 0;
    uint8_t * h_f16_32 = make_orhint01_buf(D, HD, K, lidx32, scales, W_ptrs, ORE_HINT_F16, 1, &sz_f16);
    uint8_t * h_q80_32 = make_orhint01_buf(D, HD, K, lidx32, scales, W_ptrs, ORE_HINT_Q8_0, 1, &sz_q80);
    uint8_t * h_i8_32  = make_orhint01_buf(D, HD, K, lidx32, scales, W_ptrs, ORE_HINT_I8, 1, &sz_i8);

    size_t    sz12_f16 = 0, sz12_q80 = 0, sz12_i8 = 0;
    uint8_t * h_f16_12 = make_orhint01_buf(D, HD, K, lidx12, scales, W_ptrs, ORE_HINT_F16, 1, &sz12_f16);
    uint8_t * h_q80_12 = make_orhint01_buf(D, HD, K, lidx12, scales, W_ptrs, ORE_HINT_Q8_0, 1, &sz12_q80);
    uint8_t * h_i8_12  = make_orhint01_buf(D, HD, K, lidx12, scales, W_ptrs, ORE_HINT_I8, 1, &sz12_i8);

    // Write ORHINT01 files to disk so the benchmark measures real zero-copy mmap deployment!
    char hp32_f16[4096], hp32_q80[4096], hp32_i8[4096];
    char hp12_f16[4096], hp12_q80[4096], hp12_i8[4096];
    snprintf(hp32_f16, sizeof hp32_f16, "%s.32_f16.orhint", scratch);
    snprintf(hp32_q80, sizeof hp32_q80, "%s.32_q80.orhint", scratch);
    snprintf(hp32_i8,  sizeof hp32_i8,  "%s.32_i8.orhint",  scratch);
    snprintf(hp12_f16, sizeof hp12_f16, "%s.12_f16.orhint", scratch);
    snprintf(hp12_q80, sizeof hp12_q80, "%s.12_q80.orhint", scratch);
    snprintf(hp12_i8,  sizeof hp12_i8,  "%s.12_i8.orhint",  scratch);
    write_bytes_file(hp32_f16, h_f16_32, sz_f16);
    write_bytes_file(hp32_q80, h_q80_32, sz_q80);
    write_bytes_file(hp32_i8,  h_i8_32,  sz_i8);
    write_bytes_file(hp12_f16, h_f16_12, sz12_f16);
    write_bytes_file(hp12_q80, h_q80_12, sz12_q80);
    write_bytes_file(hp12_i8,  h_i8_12,  sz12_i8);

    printf("ORHINT01 file sizes (12L x 256 x 1024): F16=%.2f MB, Q8_0=%.2f MB, I8_ROW=%.2f MB\n",
           (double) sz_f16 / 1048576.0, (double) sz_q80 / 1048576.0, (double) sz_i8 / 1048576.0);

#if ORE_HAS_METAL
    if (ore_metal_available()) {
        const char * err = NULL;
        ore_model *  m   = ore_model_open(mpath32, &err);
        if (!m) { printf("open 32L failed: %s\n", err ? err : "?"); ++g_fails; goto done; }

        typedef struct {
            const char * name;
            const char * hpath;
            int          mode;
        } mtl_iso_case;
        const mtl_iso_case iso[] = {
            { "Baseline (12x ln_chain, no hints)", hp32_i8,  -1 },
            { "M1: Unfused F16 (BM=32)",           hp32_f16,  1 },
            { "M2: Unfused Q8_0 (BM=32)",          hp32_q80,  1 },
            { "M3: Unfused I8_ROW (BM=32)",        hp32_i8,   1 },
            { "M3b: Unfused I8_ROW (BM=16)",       hp32_i8,   2 },
            { "M4-F16: Batched+Folded F16(h16)",   hp32_f16,  0 },
            { "M4-Q80: Batched+Folded Q8_0(h16)",  hp32_q80,  0 },
            { "M4-I8: Batched+Folded I8(h16)*",    hp32_i8,   0 },
            { "M4-I8-f32: Batched+Folded I8(f32)", hp32_i8,   3 },
        };
        const int n_iso = (int) (sizeof(iso) / sizeof(iso[0]));
        enum { IROUNDS = 19, GPU_REPS = 25 };

        printf("\n=== PART A: ISOLATED METAL 12-LAYER HINTS + LN TRANSITIONS (T=125=10s, D=256, d=1024, %d x %d reps) ===\n",
               IROUNDS, GPU_REPS);
        printf("%-36s | %9s | %9s | %9s | %9s | %9s\n",
               "Design", "gpu_med", "gpu_min", "d_gpu_med", "d_gpu_min", "wall_med");
        printf("-----------------------------------------------------------------------------------------------------\n");

        double base_gpu_med = 0.0, base_gpu_min = 0.0;
        for (int ci = 0; ci < n_iso; ++ci) {
            ore_model_load_hints(m, iso[ci].hpath, &err);
            ore_session * s = ore_session_open_kernels(m, 2, "metal");
            ore_session_set_hints(s, e, 125, HD);
            double g, w, c;
            for (int ww = 0; ww < 3; ++ww) ore_metal_bench_hints_only(s, 125, iso[ci].mode, 5, &g, &w, &c);
            double g_arr[IROUNDS], w_arr[IROUNDS];
            for (int r = 0; r < IROUNDS; ++r) {
                ore_metal_bench_hints_only(s, 125, iso[ci].mode, GPU_REPS, &g_arr[r], &w_arr[r], &c);
            }
            qsort(g_arr, IROUNDS, sizeof(double), cmp_dbl);
            qsort(w_arr, IROUNDS, sizeof(double), cmp_dbl);
            const double gm = g_arr[IROUNDS / 2], g0 = g_arr[0], wm = w_arr[IROUNDS / 2];
            if (ci == 0) { base_gpu_med = gm; base_gpu_min = g0; }
            printf("%-36s | %7.3fms | %7.3fms | %+7.3fms | %+7.3fms | %7.3fms\n",
                   iso[ci].name, gm, g0, gm - base_gpu_med, g0 - base_gpu_min, wm);
            ore_session_close(s);
        }

        // Part C: End-to-End 32L Voice 5.1 Metal (mmap sidecar + same-session memory check!)
        printf("\n=== PART C: END-TO-END 32L VOICE 5.1 METAL (mmap ORHINT01, 12 hinted layers, 10.0 s, 15 rounds) ===\n");
        printf("%-36s | %8s | %8s | %8s | %8s | %8s | %9s\n",
               "Design", "med(ms)", "min(ms)", "d_med", "d_min", "cpu(ms)", "mem_d(MB)");
        printf("--------------------------------------------------------------------------------------------------------\n");

        typedef struct {
            const char * name;
            const char * hpath;
            int          mode;
            int          use_zeros;
        } e2e_case;
        const e2e_case e2e[] = {
            { "All-zero hints (no-op gate)",      hp32_i8,  0, 1 },
            { "M1: Unfused F16 (BM=32)",          hp32_f16, 1, 0 },
            { "M2: Unfused Q8_0 (BM=32)",         hp32_q80, 1, 0 },
            { "M3: Unfused I8_ROW (BM=32)",       hp32_i8,  1, 0 },
            { "M3b: Unfused I8_ROW (BM=16)",      hp32_i8,  2, 0 },
            { "M4-I8: Batched+Folded I8(h16)*",   hp32_i8,  0, 0 },
            { "M4-Q80: Batched+Folded Q8_0(h16)", hp32_q80, 0, 0 },
            { "M4-F16: Batched+Folded F16(h16)",  hp32_f16, 0, 0 },
        };
        const int n_e2e = (int) (sizeof(e2e) / sizeof(e2e[0]));
        enum { EROUNDS = 15 };

        ore_session * s = ore_session_open_kernels(m, 2, "metal");
        const float * enc = NULL;
        int           T   = 0;
        for (int ww = 0; ww < 3; ++ww) ore_encode(s, clip, NS, &enc, &T);

        for (int ci = 0; ci < n_e2e; ++ci) {
            ore_session_set_hints(s, NULL, 0, 0);
            ore_session_trim(s);
            ore_model_load_hints(m, e2e[ci].hpath, &err);
            // Warm up baseline twice after trim so pos_proj and Conformer scratch are stable
            // before measuring the exact memory delta of enabling hints.
            for (int ww = 0; ww < 2; ++ww) ore_encode(s, clip, NS, &enc, &T);
            const size_t fp_before = current_phys_footprint();

            s->hint_mode_override = e2e[ci].mode;
            ore_session_set_hints(s, e2e[ci].use_zeros ? zeros : e, 125, HD);
            for (int ww = 0; ww < 2; ++ww) ore_encode(s, clip, NS, &enc, &T);
            const size_t fp_after = current_phys_footprint();
            const double mem_d_mb = (fp_after > fp_before) ? (double) (fp_after - fp_before) / 1048576.0 : 0.0;

            double t_b[EROUNDS], t_v[EROUNDS], dp[EROUNDS];
            double cpu_b_sum = 0.0, cpu_v_sum = 0.0;
            for (int r = 0; r < EROUNDS; ++r) {
                ore_session_set_hints(s, NULL, 0, 0);
                const double cb0 = current_cpu_ms();
                s->t_encode = 0;
                ore_encode(s, clip, NS, &enc, &T);
                t_b[r] = s->t_encode;
                cpu_b_sum += (current_cpu_ms() - cb0);

                ore_session_set_hints(s, e2e[ci].use_zeros ? zeros : e, 125, HD);
                const double cv0 = current_cpu_ms();
                s->t_encode = 0;
                ore_encode(s, clip, NS, &enc, &T);
                t_v[r] = s->t_encode;
                cpu_v_sum += (current_cpu_ms() - cv0);

                dp[r] = t_v[r] - t_b[r];
            }
            qsort(t_b, EROUNDS, sizeof(double), cmp_dbl);
            qsort(t_v, EROUNDS, sizeof(double), cmp_dbl);
            qsort(dp, EROUNDS, sizeof(double), cmp_dbl);
            if (ci == 0) {
                printf("%-36s | %8.3f | %8.3f | %8.3f | %8.3f | %8.3f | %9.2f\n",
                       "Baseline (no hints, 32L Metal)", t_b[EROUNDS / 2], t_b[0], 0.0, 0.0,
                       cpu_b_sum / (double) EROUNDS, 0.0);
            }
            printf("%-36s | %8.3f | %8.3f | %+8.3f | %+8.3f | %+8.3f | %+9.2f\n",
                   e2e[ci].name, t_v[EROUNDS / 2], t_v[0], dp[EROUNDS / 2], dp[0],
                   (cpu_v_sum - cpu_b_sum) / (double) EROUNDS, mem_d_mb);
        }
        ore_session_close(s);
        ore_model_close(m);
    }
#endif

    // Part B: Isolated 12-Layer CPU Benchmark (2 threads <= 2-core limit, mmap ORHINT01!)
    {
        printf("\n=== PART B: ISOLATED CPU 12-LAYER HINTS (%s, 2 threads, T=125=10s, D=256, d=1024, 19 rounds) ===\n",
               ore_processor_kernels());
        printf("%-36s | %9s | %9s | %10s | %7s\n",
               "Design", "wall_med", "wall_min", "cpu_u+s", "size_MB");
        printf("----------------------------------------------------------------------------------------\n");
        const char * err = NULL;
        ore_model *  m12 = ore_model_open(mpath12, &err);
        if (!m12) { printf("open 12L failed: %s\n", err ? err : "?"); ++g_fails; goto done; }

        typedef struct {
            const char * name;
            const char * hpath;
            size_t       hsz;
            int          mode;
        } cpu_iso_case;
        const cpu_iso_case ciso[] = {
            { "C1: F16 + packed f32 e (gemm_f32)",  hp12_f16, sz12_f16, 0 },
            { "C2: Q8_0 + Q8_0 e (vdotq_s32)",      hp12_q80, sz12_q80, 0 },
            { "C3: I8_ROW + f32 e (gemm_f32)",      hp12_i8,  sz12_i8,  6 },
            { "C4: I8_ROW + frame-i8 e (rejected)", hp12_i8,  sz12_i8,  4 },
            { "C5: I8_ROW + Q8_0 e (vdotq_s32)*",   hp12_i8,  sz12_i8,  0 },
        };
        const int n_ci = (int) (sizeof(ciso) / sizeof(ciso[0]));
        enum { CROUNDS = 19 };
        // Open one model+session per CPU design so all 5 can be round-robin interleaved
        // inside every round (eliminating shared-Mac load drift across designs!).
        ore_model *   cm[5] = { 0 };
        ore_session * cs[5] = { 0 };
        double        cw[5][CROUNDS];
        double        ccpu[5] = { 0 };
        for (int ci = 0; ci < n_ci; ++ci) {
            cm[ci] = ore_model_open(mpath12, &err);
            ore_model_load_hints(cm[ci], ciso[ci].hpath, &err);
            cs[ci] = ore_session_open_kernels(cm[ci], 2, ore_processor_kernels());
            ore_session_set_hints(cs[ci], e, 125, HD);
            for (int ww = 0; ww < 3; ++ww) ore_cpu_bench_hints_only(cs[ci], 125, ciso[ci].mode);
        }
        for (int r = 0; r < CROUNDS; ++r) {
            for (int ci = 0; ci < n_ci; ++ci) {
                const double c0 = current_cpu_ms();
                const double t0 = ore_now_ms();
                ore_cpu_bench_hints_only(cs[ci], 125, ciso[ci].mode);
                cw[ci][r] = ore_now_ms() - t0;
                ccpu[ci] += (current_cpu_ms() - c0);
            }
        }
        for (int ci = 0; ci < n_ci; ++ci) {
            qsort(cw[ci], CROUNDS, sizeof(double), cmp_dbl);
            printf("%-36s | %7.3fms | %7.3fms | %8.3fms | %7.2f\n",
                   ciso[ci].name, cw[ci][CROUNDS / 2], cw[ci][0], ccpu[ci] / (double) CROUNDS,
                   (double) ciso[ci].hsz / 1048576.0);
            ore_session_close(cs[ci]);
            ore_model_close(cm[ci]);
        }
        ore_model_close(m12);
    }

done:
    remove(hp32_f16); remove(hp32_q80); remove(hp32_i8);
    remove(hp12_f16); remove(hp12_q80); remove(hp12_i8);
    for (int k = 0; k < K; ++k) free(W_mem[k]);
    free(h_f16_32); free(h_q80_32); free(h_i8_32);
    free(h_f16_12); free(h_q80_12); free(h_i8_12);
    free(clip); free(e); free(zeros);
    remove(mpath12);
    remove(mpath32);
}

static int run_verify_py(int argc, char ** argv) {
    if (argc < 11) {
        fprintf(stderr, "usage: test_hints --verify-py ORHINT E.f32 N_STEPS DIM OFFSET PRE.f32 FF1.f32 CPU.f32 MTL.f32\n");
        return 2;
    }
    const char * hpath   = argv[2];
    const char * epath   = argv[3];
    const int    n_steps = atoi(argv[4]);
    const int    dim     = atoi(argv[5]);
    const int    offset  = atoi(argv[6]);
    const char * pre_p   = argv[7];
    const char * ff1_p   = argv[8];
    const char * cpu_p   = argv[9];
    const char * mtl_p   = argv[10];

    enum { D = 64, NS = 16000 };
    float clip[NS];
    fill_speech_clip(clip, NS);

    float * e = (float *) malloc((size_t) n_steps * (size_t) dim * sizeof(float));
    FILE *  f = fopen(epath, "rb");
    if (!e || !f || fread(e, sizeof(float), (size_t) n_steps * (size_t) dim, f) != (size_t) n_steps * (size_t) dim) {
        if (f) fclose(f);
        free(e);
        return 1;
    }
    fclose(f);

    char mpath[4096];
    snprintf(mpath, sizeof mpath, "%s.verify.gguf", pre_p);
    if (!write_synth_gguf(mpath, 1, 0, 0)) {
        free(e);
        return 1;
    }
    const char * err = NULL;
    ore_model *  m   = ore_model_open(mpath, &err);
    if (!m || ore_model_load_hints(m, hpath, &err) != ORE_OK) {
        fprintf(stderr, "verify-py open/load failed: %s\n", err ? err : "?");
        ore_model_close(m);
        remove(mpath);
        free(e);
        return 1;
    }

    ore_session * s = ore_session_open_kernels(m, 2, ore_processor_kernels());
    dump_cap      cap;
    memset(&cap, 0, sizeof cap);
    ore_session_set_dump(s, capture_cb, &cap);
    ore_session_set_hints(s, e, n_steps, dim);
    ore_session_set_hints_offset(s, offset);
    const float * enc = NULL;
    int           T   = 0;
    const int     ok  = ore_encode(s, clip, NS, &enc, &T) && cap.has_pre && cap.has_ff1;
    if (ok) {
        write_bytes_file(pre_p, cap.pre, (size_t) T * D * sizeof(float));
        write_bytes_file(ff1_p, cap.ff1, (size_t) T * D * sizeof(float));
        write_bytes_file(cpu_p, enc, (size_t) T * D * sizeof(float));
    }
    ore_session_close(s);

#if ORE_HAS_METAL
    if (ok && ore_metal_available()) {
        ore_session * sm = ore_session_open_kernels(m, 2, "metal");
        ore_session_set_hints(sm, e, n_steps, dim);
        ore_session_set_hints_offset(sm, offset);
        const float * em = NULL;
        int           Tm = 0;
        if (ore_encode(sm, clip, NS, &em, &Tm) && Tm == T) {
            write_bytes_file(mtl_p, em, (size_t) Tm * D * sizeof(float));
        }
        ore_session_close(sm);
    }
#else
    (void) mtl_p;
#endif

    ore_model_close(m);
    remove(mpath);
    free(e);
    return ok ? 0 : 1;
}

static void test_pre_encode_reuse_parity(const char * scratch) {
    enum { D = 64, HD = 32, NS = 16000, NH = 13 };
    float clip1[NS], clip2[NS];
    fill_speech_clip(clip1, NS);
    for (int i = 0; i < NS; ++i) {
        const float t = (float) i / 16000.0f;
        clip2[i] = 0.25f * sinf(2.0f * 3.14159265f * 340.0f * t) +
                   0.14f * cosf(2.0f * 3.14159265f * 780.0f * t);
    }

    char mpath[4096];
    snprintf(mpath, sizeof mpath, "%s.prereuse.gguf", scratch);
    CHECK(write_synth_gguf(mpath, 0, 1, 0), "prereuse: write gguf");

    const int   lidx[2]   = { 0, 2 };
    const float scales[2] = { 0.30f, -0.20f };
    float       w0[D * HD], w1[D * HD];
    for (int i = 0; i < D * HD; ++i) {
        w0[i] = 0.20f * sinf((float) (i + 1) * 0.13f);
        w1[i] = 0.18f * cosf((float) (i + 1) * 0.19f);
    }
    const float * ws[2] = { w0, w1 };
    float         e[NH * HD];
    for (int i = 0; i < NH * HD; ++i) e[i] = 0.6f * sinf((float) (i + 1) * 0.09f);

    const char * err = NULL;
    // 1. Model without hints must never populate pre_x cache.
    ore_model * m_plain = ore_model_open(mpath, &err);
    CHECK(m_plain != NULL, "prereuse: open plain model");
    if (m_plain) {
        ore_session * sp  = ore_session_open_kernels(m_plain, 2, ore_processor_kernels());
        const float * enc = NULL;
        int           T   = 0;
        CHECK(ore_encode(sp, clip1, NS, &enc, &T) && T > 0, "prereuse: plain encode");
        CHECK(sp->pre_x_T == 0, "prereuse: unhinted model must leave pre_x_T == 0");
        ore_session_close(sp);
        ore_model_close(m_plain);
    }

    // 2. Hinted model: exact 0.0 parity on CPU and Metal, plus audio-change & trim invalidation.
    ore_model * m = ore_model_open(mpath, &err);
    CHECK(m != NULL, "prereuse: open hinted model");
    size_t    hsz  = 0;
    uint8_t * hbuf = make_orhint01_buf(D, HD, 2, lidx, scales, ws, ORE_HINT_I8, 1, &hsz);
    CHECK(m && ore_model_load_hints_memory(m, hbuf, hsz, &err) == ORE_OK, "prereuse: load hints");

    const char * backends[2] = { ore_processor_kernels(), "metal" };
    const int    n_backends  =
#if ORE_HAS_METAL
        ore_metal_available() ? 2 : 1;
#else
        1;
#endif
    for (int bi = 0; bi < n_backends && m; ++bi) {
        const char * bk = backends[bi];
        // Cold references on fresh sessions
        ore_session * s_ref_p = ore_session_open_kernels(m, 2, bk);
        ore_session * s_ref_h = ore_session_open_kernels(m, 2, bk);
        ore_session * s_ref_2 = ore_session_open_kernels(m, 2, bk);
        const float * rp = NULL, * rh = NULL, * r2 = NULL;
        int           Tp = 0, Th = 0, T2 = 0;
        CHECK(ore_encode(s_ref_p, clip1, NS, &rp, &Tp) && Tp > 0, "prereuse[%s]: cold plain", bk);
        ore_session_set_hints(s_ref_h, e, NH, HD);
        CHECK(ore_encode(s_ref_h, clip1, NS, &rh, &Th) && Th == Tp, "prereuse[%s]: cold hinted", bk);
        ore_session_set_hints(s_ref_2, e, NH, HD);
        CHECK(ore_encode(s_ref_2, clip2, NS, &r2, &T2) && T2 > 0, "prereuse[%s]: cold clip2", bk);

        // Reuse session: Reading 1 (plain) -> Reading 2 (hinted on same clip1) -> clip2 -> trim -> clip1
        ore_session * sc = ore_session_open_kernels(m, 2, bk);
        const float * ep = NULL, * eh = NULL, * e2 = NULL, * et = NULL;
        int           epT = 0, ehT = 0, e2T = 0, etT = 0;
        CHECK(ore_encode(sc, clip1, NS, &ep, &epT) && epT == Tp, "prereuse[%s]: read1", bk);
        CHECK(sc->pre_x_T == Tp, "prereuse[%s]: read1 must populate pre_x cache", bk);
        float diff_p = 0.0f;
        for (int i = 0; i < Tp * D; ++i) {
            const float d = fabsf(ep[i] - rp[i]);
            if (d > diff_p) diff_p = d;
        }
        CHECK(diff_p == 0.0f, "prereuse[%s]: read1 parity diff=%.3e", bk, diff_p);

        ore_session_set_hints(sc, e, NH, HD);
        CHECK(ore_encode(sc, clip1, NS, &eh, &ehT) && ehT == Th, "prereuse[%s]: read2 reused", bk);
        float diff_h = 0.0f, diff_changed = 0.0f;
        for (int i = 0; i < Th * D; ++i) {
            const float d = fabsf(eh[i] - rh[i]);
            if (d > diff_h) diff_h = d;
            const float dc = fabsf(eh[i] - rp[i]);
            if (dc > diff_changed) diff_changed = dc;
        }
        CHECK(diff_h == 0.0f, "prereuse[%s]: read2 reused must be bit-exact (diff=%.3e)", bk, diff_h);
        CHECK(diff_changed > 1e-3f, "prereuse[%s]: hints must change encoder output (diff=%.3e)", bk, diff_changed);

        // Different clip2 must invalidate cache and match cold clip2!
        CHECK(ore_encode(sc, clip2, NS, &e2, &e2T) && e2T == T2, "prereuse[%s]: clip2", bk);
        float diff_2 = 0.0f;
        for (int i = 0; i < T2 * D; ++i) {
            const float d = fabsf(e2[i] - r2[i]);
            if (d > diff_2) diff_2 = d;
        }
        CHECK(diff_2 == 0.0f, "prereuse[%s]: clip2 invalidation diff=%.3e", bk, diff_2);

        // Trim must invalidate cache and still encode clip1 identically!
        ore_session_trim(sc);
        CHECK(sc->pre_x_T == 0, "prereuse[%s]: trim must clear pre_x_T", bk);
        CHECK(ore_encode(sc, clip1, NS, &et, &etT) && etT == Th, "prereuse[%s]: post-trim clip1", bk);
        float diff_t = 0.0f;
        for (int i = 0; i < Th * D; ++i) {
            const float d = fabsf(et[i] - rh[i]);
            if (d > diff_t) diff_t = d;
        }
        CHECK(diff_t == 0.0f, "prereuse[%s]: post-trim parity diff=%.3e", bk, diff_t);

        ore_session_close(sc);
        ore_session_close(s_ref_2);
        ore_session_close(s_ref_h);
        ore_session_close(s_ref_p);
    }

    if (m) ore_model_close(m);
    free(hbuf);
    remove(mpath);
}

int main(int argc, char ** argv) {
    if (argc >= 2 && strcmp(argv[1], "--verify-py") == 0) {
        return run_verify_py(argc, argv);
    }
    int          bench   = 0;
    const char * scratch = "hints_selftest";
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--bench") == 0) bench = 1;
        else scratch = argv[i];
    }
    if (bench) {
        run_bench_suite(scratch);
        return g_fails ? 1 : 0;
    }

    test_orhint01_format_and_broken(scratch);
    test_exact_math_and_parity(scratch);
    test_bit_exact_streaming_and_longform(scratch);
    test_pre_encode_reuse_parity(scratch);

    if (g_fails == 0) {
        printf("test_hints: ALL %d CHECKS PASSED\n", g_checks);
        return 0;
    }
    printf("test_hints: %d of %d CHECKS FAILED\n", g_fails, g_checks);
    return 1;
}
