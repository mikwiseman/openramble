// ore_scribe.c - the network that writes a clip down: its file, its front end,
// its encoder on the processor, and the part that writes. See
// include/ore_scribe.h.
//
// Every product runs on the kernels the recognizer uses. Nothing here is
// reached unless a program opens an ore_scribe_model. The order of the steps
// follows transcribe.cpp (MIT), whose reading of the same file is what this
// one was checked against.
#ifdef __clang__
// The app's package leaves it to the compiler to join a product and a sum, the
// tests' build forbids it. Here nobody may, so that both give the same words.
#pragma STDC FP_CONTRACT OFF
#endif
#include "ore_scribe_internal.h"
#include "ore_speaker_internal.h"

#include <stdio.h>
#include <stdlib.h>

#if defined(__ARM_NEON) && defined(__aarch64__)
#include <arm_neon.h>
#define ORE_SCRIBE_NEON 1
#else
#define ORE_SCRIBE_NEON 0
#endif

enum {
    SCRIBE_CHUNK       = 8,           // frames of the front end worked out together
    SCRIBE_PART        = 128,         // every matrix has a multiple of so many rows
    SCRIBE_MAX_SAMPLES = 16000 * 35,  // the network heard nothing longer when it was taught
    SCRIBE_FFT         = 512,
    SCRIBE_WINDOW      = 400,
    SCRIBE_HOP         = 160,
    SCRIBE_MELS        = 128,
};

// ---- the file -------------------------------------------------------------------

typedef struct {
    const ore_gguf * g;
    int              bad, oom;
} reader;

// A tensor that must be there with the given sizes; 0 stands for any.
static ore_tensor read_tensor(reader * r, const char * name, uint64_t n_in, uint64_t n_out) {
    ore_tensor t;
    memset(&t, 0, sizeof(t));
    if (!ore_gguf_tensor(r->g, name, &t) || t.dims[2] != 1 || t.dims[3] != 1 || (n_in && t.dims[0] != n_in) ||
        (n_out && t.dims[1] != n_out) || ((uintptr_t) t.data & 15u) != 0) {
        r->bad = 1;
    }
    return t;
}

static const float * read_floats(reader * r, const char * name, uint64_t n_in, uint64_t n_out) {
    const ore_tensor t = read_tensor(r, name, n_in, n_out);
    if (t.type != ORE_T_F32) r->bad = 1;
    return (const float *) t.data;
}

// The weights of a convolution, whatever axes the file gives them.
static const float * read_filters(reader * r, const char * name, uint64_t each, uint64_t n_out) {
    ore_tensor t;
    memset(&t, 0, sizeof(t));
    if (!ore_gguf_tensor(r->g, name, &t) || t.type != ORE_T_F32 || ((uintptr_t) t.data & 15u) != 0 ||
        t.dims[0] * t.dims[1] * t.dims[2] != each || t.dims[3] != n_out) {
        r->bad = 1;
    }
    return (const float *) t.data;
}

static const float * read_part(reader * r, const char * where, const char * part, uint64_t n_in) {
    char name[96];
    snprintf(name, sizeof(name), "%s.%s", where, part);
    return read_floats(r, name, n_in, 1);
}

// A weight matrix the products accept, with a bias or without.
static scribe_lin read_lin(reader * r, const char * where, const char * part, uint64_t n_in, uint64_t n_out,
                           int bias) {
    char       name[96];
    scribe_lin l;
    snprintf(name, sizeof(name), "%s%s%s.weight", where, part[0] ? "." : "", part);
    memset(&l, 0, sizeof(l));
    l.w = read_tensor(r, name, n_in, n_out);
    if (r->bad) return l;
    if (l.w.dims[0] > SCRIBE_MAX_WIDTH || l.w.dims[1] > SCRIBE_MAX_WIDTH || l.w.dims[1] % SCRIBE_PART != 0 ||
        l.w.dims[0] % ORE_Q3K_BLOCK != 0 || l.w.type == ORE_T_Q6_K) {
        r->bad = 1;
    }
    if (!bias) return l;
    snprintf(name, sizeof(name), "%s%s%s.bias", where, part[0] ? "." : "", part);
    l.b = read_floats(r, name, r->bad ? 0 : l.w.dims[1], 1);
    return l;
}

static scribe_ff read_ff(reader * r, const char * where, const char * norm, const char * part, uint64_t d, int bias) {
    char      name[96];
    scribe_ff f;
    memset(&f, 0, sizeof(f));
    snprintf(name, sizeof(name), "%s.%s", where, part);
    f.norm = read_part(r, where, norm, d);
    f.gate = read_lin(r, name, "gate_proj", d, 0, bias);
    if (r->bad) return f;
    f.wide = (int) f.gate.w.dims[1];
    f.up   = read_lin(r, name, "up_proj", d, (uint64_t) f.wide, bias);
    f.down = read_lin(r, name, "down_proj", (uint64_t) f.wide, d, bias);
    return f;
}

// A number of the file's description.
static int read_number(reader * r, const char * key, int least, int most) {
    char     name[96];
    uint32_t v = 0;
    snprintf(name, sizeof(name), "stt.cohere_v2.%s", key);
    if (!ore_gguf_u32(r->g, name, &v) || v < (uint32_t) least || v > (uint32_t) most) {
        r->bad = 1;
        return least;
    }
    return (int) v;
}

static float read_float(reader * r, const char * key) {
    char  name[96];
    float v = 0.0f;
    snprintf(name, sizeof(name), "stt.cohere_v2.%s", key);
    if (!ore_gguf_f32(r->g, name, &v) || !(v > 0.0f)) r->bad = 1;
    return v;
}

// The one way this code knows to do a step.
static void expect(reader * r, const char * key, const char * value) {
    char         name[96];
    const char * s;
    size_t       n;
    snprintf(name, sizeof(name), "stt.cohere_v2.%s", key);
    if (!ore_gguf_str(r->g, name, &s, &n) || n != strlen(value) || memcmp(s, value, n) != 0) r->bad = 1;
}

static float * make(reader * r, size_t n) {
    float * p = r->bad || r->oom ? NULL : (float *) ore_alloc(n * sizeof(float));
    if (!p) r->oom |= !r->bad;
    return p;
}

// [n][taps] to [taps][n]
static float * turned(reader * r, const float * w, int n, int taps) {
    float * out = make(r, (size_t) n * (size_t) taps);
    if (!out) return NULL;
    for (int c = 0; c < n; ++c) {
        for (int j = 0; j < taps; ++j) out[(size_t) j * n + c] = w[(size_t) c * taps + j];
    }
    return out;
}

static void read_layer(reader * r, ore_scribe_model * m, int number) {
    scribe_layer * l = &m->layers[number];
    const int      w = m->width;
    const uint64_t d = (uint64_t) w, a = (uint64_t) m->head * (uint64_t) m->heads;
    char           where[48], name[96];
    snprintf(where, sizeof(where), "enc.blocks.%d", number);
    l->ff1       = read_ff(r, where, "norm_ff1.weight", "ff1", d, 1);
    l->ff2       = read_ff(r, where, "norm_ff2.weight", "ff2", d, 1);
    l->att_norm  = read_part(r, where, "norm_attn.weight", d);
    l->q         = read_lin(r, where, "attn.linear_q", d, a, 0);
    l->k         = read_lin(r, where, "attn.linear_k", d, a, 0);
    l->v         = read_lin(r, where, "attn.linear_v", d, a, 0);
    l->att_out   = read_lin(r, where, "attn.linear_out", a, d, 1);
    l->q_norm    = read_part(r, where, "attn.q_norm.weight", (uint64_t) m->head);
    l->k_norm    = read_part(r, where, "attn.k_norm.weight", (uint64_t) m->head);
    l->conv_norm = read_part(r, where, "norm_conv.weight", d);
    l->conv_in   = read_lin(r, where, "conv.pointwise1", d, 2 * d, 1);
    l->conv_out  = read_lin(r, where, "conv.pointwise2", d, d, 1);

    ore_tensor t;
    memset(&t, 0, sizeof(t));
    snprintf(name, sizeof(name), "%s.conv.depthwise.weight", where);
    if (!ore_gguf_tensor(r->g, name, &t) || t.type != ORE_T_F32 || t.dims[0] != (uint64_t) m->n_taps ||
        t.dims[1] != 1 || t.dims[2] != d || t.dims[3] != 1) {
        r->bad = 1;
        return;
    }
    l->taps                = turned(r, (const float *) t.data, w, m->n_taps);
    l->conv_scale          = make(r, (size_t) w);
    l->conv_shift          = make(r, (size_t) w);
    const float * bias     = read_part(r, where, "conv.depthwise.bias", d);
    const float * gamma    = read_part(r, where, "conv.bn.weight", d);
    const float * beta     = read_part(r, where, "conv.bn.bias", d);
    const float * mean     = read_part(r, where, "conv.bn.running_mean", d);
    const float * variance = read_part(r, where, "conv.bn.running_var", d);
    if (r->bad || r->oom) return;
    for (int i = 0; i < w; ++i) {
        const double scale = gamma[i] / sqrt((double) variance[i] + 1e-5);
        l->conv_scale[i]   = (float) scale;
        l->conv_shift[i]   = (float) (((double) bias[i] - mean[i]) * scale + beta[i]);
    }
}

static void read_writer(reader * r, ore_scribe_model * m, int number) {
    scribe_writer * l = &m->writers[number];
    const uint64_t  d = (uint64_t) m->w_width, h = (uint64_t) m->w_head;
    const uint64_t  q = h * (uint64_t) m->w_heads, kv = h * (uint64_t) m->w_kv;
    char            where[48];
    snprintf(where, sizeof(where), "dec.blocks.%d", number);
    l->self_norm    = read_part(r, where, "norm_self.weight", d);
    l->self_q       = read_lin(r, where, "self_attn.q", d, q, 0);
    l->self_k       = read_lin(r, where, "self_attn.k", d, kv, 0);
    l->self_v       = read_lin(r, where, "self_attn.v", d, kv, 0);
    l->self_out     = read_lin(r, where, "self_attn.out", q, d, 0);
    l->self_q_norm  = read_part(r, where, "self_attn.q_norm.weight", h);
    l->self_k_norm  = read_part(r, where, "self_attn.k_norm.weight", h);
    l->cross_norm   = read_part(r, where, "norm_cross.weight", d);
    l->cross_q      = read_lin(r, where, "cross_attn.q", d, q, 0);
    l->cross_k      = read_lin(r, where, "cross_attn.k", d, q, 0);
    l->cross_v      = read_lin(r, where, "cross_attn.v", d, q, 0);
    l->cross_out    = read_lin(r, where, "cross_attn.out", q, d, 0);
    l->cross_q_norm = read_part(r, where, "cross_attn.q_norm.weight", h);
    l->cross_k_norm = read_part(r, where, "cross_attn.k_norm.weight", h);
    l->ff           = read_ff(r, where, "norm_ff.weight", "ffn", d, 0);
}

static void read_front(reader * r, ore_scribe_model * m) {
    m->ch            = read_number(r, "encoder.subsampling_channels", 16, 1024);
    const uint64_t c = (uint64_t) m->ch;
    if (m->ch % 16 != 0) r->bad = 1;
    m->c1_w = read_filters(r, "enc.pre_encode.conv.0.weight", 9, c);
    m->c1_b = read_floats(r, "enc.pre_encode.conv.0.bias", c, 1);
    for (int i = 0; i < 2 && !r->bad; ++i) {
        char          name[64];
        const int     dw = 2 + 3 * i;
        snprintf(name, sizeof(name), "enc.pre_encode.conv.%d.weight", dw);
        const float * w = read_filters(r, name, 9, c);
        if (!r->bad) m->dw_w[i] = turned(r, w, m->ch, 9);
        snprintf(name, sizeof(name), "enc.pre_encode.conv.%d.bias", dw);
        m->dw_b[i] = read_floats(r, name, c, 1);
        snprintf(name, sizeof(name), "enc.pre_encode.conv.%d.weight", dw + 1);
        m->pw_w[i] = read_filters(r, name, c, c);
        snprintf(name, sizeof(name), "enc.pre_encode.conv.%d.bias", dw + 1);
        m->pw_b[i] = read_floats(r, name, c, 1);
    }
    m->bands     = SCRIBE_MELS / 8;
    m->front_out = read_lin(r, "enc.pre_encode.out", "", c * (uint64_t) m->bands, (uint64_t) m->width, 1);
}

static void read_encoder(reader * r, ore_scribe_model * m) {
    expect(r, "encoder.ffn_act", "swiglu_silu");
    expect(r, "encoder.norm", "rms_norm");
    expect(r, "encoder.rope_style", "neox");
    expect(r, "encoder.conv_act", "silu");
    expect(r, "encoder.subsampling_act", "silu");
    m->n_layers  = read_number(r, "encoder.n_layers", 1, SCRIBE_MAX_LAYERS);
    m->width     = read_number(r, "encoder.d_model", 256, SCRIBE_MAX_WIDTH / 2);
    m->heads     = read_number(r, "encoder.n_heads", 1, 64);
    m->head      = read_number(r, "encoder.head_dim", 16, SCRIBE_MAX_HEAD);
    m->n_taps    = read_number(r, "encoder.conv_kernel", 1, SCRIBE_MAX_TAPS);
    m->eps       = read_float(r, "encoder.rms_norm_eps");
    m->turn_base = read_float(r, "encoder.rope_theta");
    if (read_number(r, "encoder.subsampling_factor", 1, 64) != 8 || m->n_taps % 2 == 0 || m->head % 16 != 0) r->bad = 1;
    if (read_float(r, "encoder.ffn_residual_scale") != 0.5f) r->bad = 1;
    if (r->bad) return;
    read_front(r, m);
    for (int i = 0; i < m->n_layers && !r->bad && !r->oom; ++i) read_layer(r, m, i);
    m->end_norm = read_floats(r, "enc.final_norm.weight", (uint64_t) m->width, 1);
}

// A row of the file's Q6_K table of pieces.
static void unpack_q6k(const uint8_t * w, size_t blocks, float * out) {
    for (; blocks > 0; --blocks, w += ORE_Q6K_BYTES, out += ORE_Q6K_BLOCK) {
        const float d = ore_f16_to_f32(ore_rd16(w + 208));
        for (int i = 0; i < ORE_Q6K_BLOCK; ++i) {
            const uint8_t * low  = w + (i >> 7) * 64 + (i & 63), * top = w + 128 + (i >> 7) * 32 + (i & 31);
            const int       half = (low[0] >> (i & 64 ? 4 : 0)) & 15;
            const int       q    = (half | ((top[0] >> (2 * ((i >> 5) & 3))) & 3) << 4) - 32;
            out[i]               = d * (float) (int8_t) w[192 + (i >> 4)] * (float) q;
        }
    }
}

static void piece_vector(const ore_scribe_model * m, int piece, float * out) {
    const size_t n = (size_t) m->w_width;
    if (m->embed.type == ORE_T_F32) {
        memcpy(out, (const float *) m->embed.data + (size_t) piece * n, n * sizeof(float));
    } else {
        const size_t blocks = n / ORE_Q6K_BLOCK;
        unpack_q6k(m->embed.data + (size_t) piece * blocks * ORE_Q6K_BYTES, blocks, out);
    }
}

#if !ORE_DESKTOP_X86
// Direct integer dot products against zero-copy mapped Q6_K rows so the
// embedding table is never copied to heap and never converted through float.
// Both paths accumulate in the exact same block/group order for bit-identity.
static void gemv_q6k_q80(const uint8_t * w, int r0, int r1, int n_in, const int8_t * xq, const float * xd, float * y) {
    const size_t nb = (size_t) n_in / ORE_Q6K_BLOCK;
    for (int r = r0; r < r1; ++r) {
        const uint8_t * blk = w + (size_t) r * nb * ORE_Q6K_BYTES;
        float           acc = 0.0f;
        for (size_t kb = 0; kb < nb; ++kb, blk += ORE_Q6K_BYTES) {
            const float    d   = ore_f16_to_f32(ore_rd16(blk + 208));
            const int8_t * sc  = (const int8_t *) (blk + 192);
            const int8_t * xp  = xq + kb * ORE_Q6K_BLOCK;
            const float *  xdp = xd + kb * 8;
            for (int g = 0; g < 8; ++g) {
                const int       half_idx = g >> 2, k_idx = g & 3;
                const uint8_t * ql  = blk + half_idx * 64 + (k_idx & 1) * 32;
                const uint8_t * qh  = blk + 128 + half_idx * 32;
                const int       lsh = (k_idx >> 1) * 4, hsh = k_idx * 2;
                const int8_t *  xg  = xp + g * 32;
                int32_t         s0  = 0, s1 = 0;
#if ORE_SCRIBE_NEON && defined(__ARM_FEATURE_DOTPROD)
                int8_t qw0[16], qw1[16];
                for (int j = 0; j < 16; ++j) {
                    qw0[j] = (int8_t) ((((ql[j] >> lsh) & 15) | (((qh[j] >> hsh) & 3) << 4)) - 32);
                    qw1[j] = (int8_t) ((((ql[j + 16] >> lsh) & 15) | (((qh[j + 16] >> hsh) & 3) << 4)) - 32);
                }
                s0 = vaddvq_s32(vdotq_s32(vdupq_n_s32(0), vld1q_s8(qw0), vld1q_s8(xg)));
                s1 = vaddvq_s32(vdotq_s32(vdupq_n_s32(0), vld1q_s8(qw1), vld1q_s8(xg + 16)));
#else
                for (int j = 0; j < 16; ++j) {
                    const int q0 = (((ql[j] >> lsh) & 15) | (((qh[j] >> hsh) & 3) << 4)) - 32;
                    const int q1 = (((ql[j + 16] >> lsh) & 15) | (((qh[j + 16] >> hsh) & 3) << 4)) - 32;
                    s0 += q0 * (int32_t) xg[j];
                    s1 += q1 * (int32_t) xg[j + 16];
                }
#endif
                acc += d * xdp[g] * (float) ((int32_t) sc[2 * g] * s0 + (int32_t) sc[2 * g + 1] * s1);
            }
        }
        y[r] = acc;
    }
}

static void gemm_q6k_q80(const uint8_t * w, int n_in, int r0, int r1, const ore_qact * x, float * y, size_t ystride) {
    const size_t nb   = (size_t) n_in / ORE_Q6K_BLOCK;
    const size_t q_tb = (size_t) (n_in / 4) * ORE_FB * 4;
    const size_t d_tb = (size_t) x->nb * ORE_FB;
    for (int r = r0; r < r1; ++r) {
        const uint8_t * row_blk = w + (size_t) r * nb * ORE_Q6K_BYTES;
        for (int tb = 0; tb < x->ntb; ++tb) {
            const int       fmax = ORE_MIN(ORE_FB, x->rows - tb * ORE_FB);
            const int8_t *  qtb  = x->q + (size_t) tb * q_tb;
            const float *   dtb  = x->d + (size_t) tb * d_tb;
            float           acc[ORE_FB] = { 0 };
            const uint8_t * blk = row_blk;
            for (size_t kb = 0; kb < nb; ++kb, blk += ORE_Q6K_BYTES) {
                const float    d  = ore_f16_to_f32(ore_rd16(blk + 208));
                const int8_t * sc = (const int8_t *) (blk + 192);
                for (int g = 0; g < 8; ++g) {
                    const int       half_idx = g >> 2, k_idx = g & 3;
                    const uint8_t * ql  = blk + half_idx * 64 + (k_idx & 1) * 32;
                    const uint8_t * qh  = blk + 128 + half_idx * 32;
                    const int       lsh = (k_idx >> 1) * 4, hsh = k_idx * 2;
                    int8_t          qw[32];
                    for (int j = 0; j < 32; ++j) {
                        qw[j] = (int8_t) ((((ql[j] >> lsh) & 15) | (((qh[j] >> hsh) & 3) << 4)) - 32);
                    }
                    const size_t   b80 = kb * 8 + (size_t) g;
                    const float *  df  = dtb + b80 * ORE_FB;
                    const int8_t * qg  = qtb + b80 * 8 * ORE_FB * 4;
                    const int32_t  s0w = sc[2 * g], s1w = sc[2 * g + 1];
                    int            f   = 0;
#if ORE_SCRIBE_NEON && defined(__ARM_FEATURE_DOTPROD)
                    uint32_t w4[8];
                    memcpy(w4, qw, 32);
                    const int8x16_t wv0 = vreinterpretq_s8_u32(vdupq_n_u32(w4[0]));
                    const int8x16_t wv1 = vreinterpretq_s8_u32(vdupq_n_u32(w4[1]));
                    const int8x16_t wv2 = vreinterpretq_s8_u32(vdupq_n_u32(w4[2]));
                    const int8x16_t wv3 = vreinterpretq_s8_u32(vdupq_n_u32(w4[3]));
                    const int8x16_t wv4 = vreinterpretq_s8_u32(vdupq_n_u32(w4[4]));
                    const int8x16_t wv5 = vreinterpretq_s8_u32(vdupq_n_u32(w4[5]));
                    const int8x16_t wv6 = vreinterpretq_s8_u32(vdupq_n_u32(w4[6]));
                    const int8x16_t wv7 = vreinterpretq_s8_u32(vdupq_n_u32(w4[7]));
                    const int32x4_t vs0 = vdupq_n_s32(s0w);
                    const int32x4_t vs1 = vdupq_n_s32(s1w);
                    const float32x4_t vd = vdupq_n_f32(d);
                    for (; f + 4 <= fmax; f += 4) {
                        int32x4_t a0 = vdupq_n_s32(0);
                        int32x4_t a1 = vdupq_n_s32(0);
                        a0 = vdotq_s32(a0, wv0, vld1q_s8(qg + 0u * ORE_FB * 4 + f * 4));
                        a0 = vdotq_s32(a0, wv1, vld1q_s8(qg + 1u * ORE_FB * 4 + f * 4));
                        a0 = vdotq_s32(a0, wv2, vld1q_s8(qg + 2u * ORE_FB * 4 + f * 4));
                        a0 = vdotq_s32(a0, wv3, vld1q_s8(qg + 3u * ORE_FB * 4 + f * 4));
                        a1 = vdotq_s32(a1, wv4, vld1q_s8(qg + 4u * ORE_FB * 4 + f * 4));
                        a1 = vdotq_s32(a1, wv5, vld1q_s8(qg + 5u * ORE_FB * 4 + f * 4));
                        a1 = vdotq_s32(a1, wv6, vld1q_s8(qg + 6u * ORE_FB * 4 + f * 4));
                        a1 = vdotq_s32(a1, wv7, vld1q_s8(qg + 7u * ORE_FB * 4 + f * 4));
                        const int32x4_t   dot = vaddq_s32(vmulq_s32(vs0, a0), vmulq_s32(vs1, a1));
                        const float32x4_t scf = vmulq_f32(vd, vld1q_f32(df + f));
                        vst1q_f32(acc + f, vaddq_f32(vld1q_f32(acc + f), vmulq_f32(scf, vcvtq_f32_s32(dot))));
                    }
#endif
                    for (; f < fmax; ++f) {
                        int32_t a0 = 0, a1 = 0;
                        for (int c4 = 0; c4 < 4; ++c4) {
                            const int8_t * xf = qg + (size_t) c4 * ORE_FB * 4 + f * 4;
                            const int8_t * wf = qw + c4 * 4;
                            a0 += (int32_t) wf[0] * xf[0] + (int32_t) wf[1] * xf[1] +
                                  (int32_t) wf[2] * xf[2] + (int32_t) wf[3] * xf[3];
                        }
                        for (int c4 = 4; c4 < 8; ++c4) {
                            const int8_t * xf = qg + (size_t) c4 * ORE_FB * 4 + f * 4;
                            const int8_t * wf = qw + c4 * 4;
                            a1 += (int32_t) wf[0] * xf[0] + (int32_t) wf[1] * xf[1] +
                                  (int32_t) wf[2] * xf[2] + (int32_t) wf[3] * xf[3];
                        }
                        acc[f] += d * df[f] * (float) (s0w * a0 + s1w * a1);
                    }
                }
            }
            for (int f = 0; f < fmax; ++f) y[(size_t) (tb * ORE_FB + f) * ystride + r] = acc[f];
        }
    }
}

#endif  // ORE_DESKTOP_X86
static void read_decoder(reader * r, ore_scribe_model * m) {
    expect(r, "decoder.ffn_act", "swiglu_silu");
    expect(r, "decoder.rope_style", "neox");
    m->n_writers   = read_number(r, "decoder.n_layers", 1, SCRIBE_MAX_WRITERS);
    m->w_width     = read_number(r, "decoder.d_model", 256, SCRIBE_MAX_WIDTH / 2);
    m->w_heads     = read_number(r, "decoder.n_heads", 1, 64);
    m->w_kv        = read_number(r, "decoder.n_kv_heads", 1, 64);
    m->w_head      = read_number(r, "decoder.head_dim", 16, SCRIBE_MAX_HEAD);
    m->w_eps       = read_float(r, "decoder.rms_norm_eps");
    m->w_turn_base = read_float(r, "decoder.rope_theta");
    m->longest     = read_number(r, "generation.max_length", 16, 1 << 16);
    m->longest     = ORE_MIN(m->longest, SCRIBE_MAX_PIECES);
    if (read_number(r, "decoder.cross_n_heads", 1, 64) != m->w_heads || m->w_heads % m->w_kv != 0 ||
        m->w_head % 16 != 0) {
        r->bad = 1;
    }
    if (r->bad) return;
    m->to_words   = read_lin(r, "enc_dec_proj", "", (uint64_t) m->width, (uint64_t) m->w_width, 0);
    m->embed      = read_tensor(r, "dec.embed.token.weight", (uint64_t) m->w_width, 0);
    m->w_end_norm = read_floats(r, "dec.final_norm.weight", (uint64_t) m->w_width, 1);
    if (r->bad || (m->embed.type != ORE_T_Q6_K && m->embed.type != ORE_T_F32) || m->embed.dims[1] < 16 ||
        m->embed.dims[1] > 1u << 18 || m->embed.dims[1] % SCRIBE_PART != 0) {
        r->bad = 1;
        return;
    }
    m->n_words = (int) m->embed.dims[1];
    for (int i = 0; i < m->n_writers && !r->bad; ++i) read_writer(r, m, i);
}

// Where the table says which piece has these letters: its number and one, or 0
// when none has.
static uint32_t * place_of_piece(const ore_scribe_model * m, const char * p, size_t len) {
    uint32_t h = 2166136261u;
    for (size_t i = 0; i < len; ++i) h = (h ^ (unsigned char) p[i]) * 16777619u;
    for (h ^= h >> 15;; ++h) {
        uint32_t *     at = &m->places[h & (m->n_places - 1)];
        const uint32_t id = *at - 1;
        if (*at == 0 || (m->piece_len[id] == len && memcmp(m->piece[id], p, len) == 0)) return at;
    }
}

// Every piece that can stand in a text. Half of the table stays free, so a
// search always ends. 0 when out of memory.
static int make_places(ore_scribe_model * m) {
    m->n_places = 4;
    while (m->n_places < 2 * (uint32_t) m->n_words) m->n_places *= 2;
    m->places = (uint32_t *) calloc((size_t) m->n_places, sizeof(uint32_t));
    if (!m->places) return 0;
    for (int i = 0; i < m->n_words; ++i) {
        if (m->piece_kind[i] != PIECE_LETTERS && m->piece_kind[i] != PIECE_BYTE) continue;
        uint32_t * at = place_of_piece(m, m->piece[i], m->piece_len[i]);
        if (*at == 0) *at = (uint32_t) i + 1;
    }
    return 1;
}

static void read_pieces(reader * r, ore_scribe_model * m) {
    uint64_t       n = 0;
    uint32_t       end;
    const uint64_t v = (uint64_t) m->n_words;
    if (!ore_gguf_str_array(r->g, "tokenizer.ggml.tokens", &n) || n != v ||
        !ore_gguf_u32(r->g, "tokenizer.ggml.eos_token_id", &end) || end >= v) {
        r->bad = 1;
        return;
    }
    m->end      = (int) end;
    m->n_prompt = ore_gguf_u32_array(r->g, "stt.cohere_v2.prompt.prefix_token_ids", m->prompt, SCRIBE_MAX_PROMPT - 2);
    uint32_t  style[8];
    const int styles = ore_gguf_u32_array(r->g, "stt.cohere_v2.prompt.transcript_style_token_ids", style, 8);
    if (m->n_prompt < 1 || m->n_prompt > SCRIBE_MAX_PROMPT - 2 || styles < 1 ||
        !ore_gguf_u32(r->g, "stt.cohere_v2.prompt.auto_language_token_id", &m->any_language) || m->any_language >= v) {
        r->bad = 1;
        return;
    }
    m->prompt[m->n_prompt++] = style[0];  // what was said, word for word
    m->knows_clean           = styles == 2;
    m->clean                 = style[m->knows_clean];  // and without the hesitations
    for (int i = 0; i < m->n_prompt; ++i) r->bad |= m->prompt[i] >= v;
    r->bad |= m->clean >= v;

    m->piece      = (const char **) calloc((size_t) n, sizeof(char *));
    m->piece_len  = (uint32_t *) calloc((size_t) n, sizeof(uint32_t));
    m->piece_kind = (uint32_t *) calloc((size_t) n, sizeof(uint32_t));
    m->word_mark  = -1;
    if (!m->piece || !m->piece_len || !m->piece_kind) {
        r->oom = 1;
        return;
    }
    if (ore_gguf_u32_array(r->g, "tokenizer.ggml.token_type", m->piece_kind, (int) n) != (int) n) r->bad = 1;
    for (uint64_t i = 0; i < n && !r->bad; ++i) {
        size_t len;
        if (!ore_gguf_str_array_item(r->g, "tokenizer.ggml.tokens", i, &m->piece[i], &len) || len > 1024) r->bad = 1;
        m->piece_len[i] = r->bad ? 0 : (uint32_t) len;
        if (!r->bad && m->word_mark < 0 && len == 3 && memcmp(m->piece[i], "\xe2\x96\x81", 3) == 0) {
            m->word_mark = (int) i;
        }
    }
    if (!r->bad && !make_places(m)) r->oom = 1;
    // The first look makes the file's list of languages. Afterwards readings only
    // read it, so several sessions may use one model at once.
    const char * languages = "stt.cohere_v2.prompt.languages", * first;
    size_t       len;
    if (!r->bad && !r->oom && ore_gguf_str_array(r->g, languages, &n) && n &&
        !ore_gguf_str_array_item(r->g, languages, 0, &first, &len)) r->oom = 1;
}

static void read_model(reader * r, ore_scribe_model * m) {
    const char * arch;
    size_t       n;
    if (!ore_gguf_str(r->g, "general.architecture", &arch, &n) || n != 9 || memcmp(arch, "cohere_v2", 9)) {
        r->bad = 1;
        return;
    }
    static const struct {
        const char * key;
        uint32_t     value;
    } sound[] = { { "stt.frontend.num_mels", SCRIBE_MELS },
                  { "stt.frontend.sample_rate", 16000 },
                  { "stt.frontend.n_fft", SCRIBE_FFT },
                  { "stt.frontend.win_length", SCRIBE_WINDOW },
                  { "stt.frontend.hop_length", SCRIBE_HOP } };
    for (size_t i = 0; i < sizeof(sound) / sizeof(sound[0]); ++i) {
        uint32_t v = 0;
        if (!ore_gguf_u32(r->g, sound[i].key, &v) || v != sound[i].value) r->bad = 1;
    }
    float emphasis = 0.0f, low = -1.0f, high = 0.0f;
    if (!ore_gguf_f32(r->g, "stt.frontend.pre_emphasis", &emphasis) ||
        !ore_gguf_f32(r->g, "stt.frontend.f_min", &low) || !ore_gguf_f32(r->g, "stt.frontend.f_max", &high) ||
        !(low >= 0.0f && high > low && high <= 8000.0f)) {
        r->bad = 1;
    }
    if (r->bad) return;
    if (!ore_mel_init(&m->mel, 16000, SCRIBE_FFT, SCRIBE_WINDOW, SCRIBE_HOP, SCRIBE_MELS, low, high, emphasis)) {
        r->oom = 1;
        return;
    }
    read_encoder(r, m);
    if (!r->bad && !r->oom) read_decoder(r, m);
    if (!r->bad && !r->oom) read_pieces(r, m);
}

static int scribe_fill_lock_spec(const ore_scribe_model * m, ore_lock_model_spec * spec,
                                 int widths[ORE_LOCK_MAX_LAYERS], int strides[ORE_LOCK_MAX_LAYERS]) {
    memset(spec, 0, sizeof(*spec));
    if (!m || !m->g || m->n_layers <= 0 || m->n_layers > ORE_LOCK_MAX_LAYERS) return 0;
    for (int i = 0; i < m->n_layers; ++i) {
        widths[i]  = m->width;
        strides[i] = 1;
    }
    spec->g                = m->g;
    spec->n_layers         = m->n_layers;
    spec->model_width      = m->w_width;
    spec->late_fddt_stride = 1;
    spec->layer_widths     = widths;
    spec->layer_strides    = strides;
    return 1;
}

static int scribe_addon_shape(const void * model, int section, int layer, int slot,
                              uint32_t * out_in, uint32_t * out_out) {
    const ore_scribe_model * m = (const ore_scribe_model *) model;
    if (!m) return 0;
    const ore_tensor * w = NULL;
    if (section == ORE_ADDON_SEC_ENC) {
        if (layer < 0 || layer >= m->n_layers) return 0;
        const scribe_layer * l = &m->layers[layer];
        switch (slot) {
            case ORE_ADDON_ENC_FF1_UP:   w = &l->ff1.gate.w; break;
            case ORE_ADDON_ENC_FF1_UP2:  w = &l->ff1.up.w; break;
            case ORE_ADDON_ENC_FF1_DOWN: w = &l->ff1.down.w; break;
            case ORE_ADDON_ENC_ATT_Q:    w = &l->q.w; break;
            case ORE_ADDON_ENC_ATT_K:    w = &l->k.w; break;
            case ORE_ADDON_ENC_ATT_V:    w = &l->v.w; break;
            case ORE_ADDON_ENC_ATT_OUT:  w = &l->att_out.w; break;
            case ORE_ADDON_ENC_FF2_UP:   w = &l->ff2.gate.w; break;
            case ORE_ADDON_ENC_FF2_UP2:  w = &l->ff2.up.w; break;
            case ORE_ADDON_ENC_FF2_DOWN: w = &l->ff2.down.w; break;
            case ORE_ADDON_ENC_CONV_IN:  w = &l->conv_in.w; break;
            case ORE_ADDON_ENC_CONV_OUT: w = &l->conv_out.w; break;
            default: return 0;
        }
    } else if (section == ORE_ADDON_SEC_DEC) {
        if (layer < 0 || layer >= m->n_writers) return 0;
        const scribe_writer * l = &m->writers[layer];
        switch (slot) {
            case ORE_ADDON_DEC_SELF_Q:    w = &l->self_q.w; break;
            case ORE_ADDON_DEC_SELF_K:    w = &l->self_k.w; break;
            case ORE_ADDON_DEC_SELF_V:    w = &l->self_v.w; break;
            case ORE_ADDON_DEC_SELF_OUT:  w = &l->self_out.w; break;
            case ORE_ADDON_DEC_CROSS_Q:   w = &l->cross_q.w; break;
            case ORE_ADDON_DEC_CROSS_K:   w = &l->cross_k.w; break;
            case ORE_ADDON_DEC_CROSS_V:   w = &l->cross_v.w; break;
            case ORE_ADDON_DEC_CROSS_OUT: w = &l->cross_out.w; break;
            case ORE_ADDON_DEC_FF_GATE:   w = &l->ff.gate.w; break;
            case ORE_ADDON_DEC_FF_UP:     w = &l->ff.up.w; break;
            case ORE_ADDON_DEC_FF_DOWN:   w = &l->ff.down.w; break;
            default: return 0;
        }
    } else {
        return 0;
    }
    if (!w) return 0;
    *out_in  = (uint32_t) w->dims[0];
    *out_out = (uint32_t) w->dims[1];
    return 1;
}

static void scribe_fill_addon_spec(const ore_scribe_model * m, ore_addon_model_spec * spec) {
    spec->g        = m->g;
    spec->arch     = ORE_ADDON_ARCH_SCRIBE;
    spec->model    = m;
    spec->shape_fn = scribe_addon_shape;
}

ore_scribe_model * ore_scribe_model_open(const char * path, const char ** error) {
    if (error) *error = "no file named";
    if (!path) return NULL;
    ore_scribe_model * m = (ore_scribe_model *) calloc(1, sizeof(*m));
    if (!m) {
        if (error) *error = "out of memory";
        return NULL;
    }
#if ORE_SCRIBE_METAL
    m->refs = 1;
#endif
    m->g = ore_gguf_open_packed(path, error);
    if (!m->g) {
        ore_scribe_model_close(m);
        return NULL;
    }
    reader r = { m->g, 0, 0 };
    read_model(&r, m);
    if (r.bad || r.oom) {
        if (error) *error = r.oom ? "out of memory" : "not a model of this kind, or a tensor is missing";
        ore_scribe_model_close(m);
        return NULL;
    }
    ore_lock_model_spec spec;
    int                 widths[ORE_LOCK_MAX_LAYERS], strides[ORE_LOCK_MAX_LAYERS];
    if (scribe_fill_lock_spec(m, &spec, widths, strides)) {
        // A lesson beside the model that is damaged or made for another one is left
        // alone: without it the model reads as well as ever (ore_scribe_model_has_lock).
        if (!ore_lock_probe_beside(path, &spec, &m->lock, NULL)) m->lock = NULL;
        if (m->lock) m->lock_gen = 1u;
    }
    {
        ore_addon_model_spec aspec;
        scribe_fill_addon_spec(m, &aspec);
        ore_addon_probe_beside(path, &aspec, &m->addon);
        if (m->addon) m->addon_gen = 1u;
    }
    if (error) *error = NULL;
    return m;
}

void ore_scribe_model_close(ore_scribe_model * m) {
    if (!m) return;
#if ORE_SCRIBE_METAL
    if (__atomic_sub_fetch(&m->refs, 1, __ATOMIC_ACQ_REL)) return;
#endif
    ore_addon_close(m->addon);
    ore_lock_close(m->lock);
    for (int i = 0; i < SCRIBE_MAX_LAYERS; ++i) {
        ore_free(m->layers[i].taps);
        ore_free(m->layers[i].conv_scale);
        ore_free(m->layers[i].conv_shift);
    }
    ore_free(m->dw_w[0]);
    ore_free(m->dw_w[1]);
    ore_mel_free(&m->mel);
    free((void *) m->piece);
    free(m->piece_len);
    free(m->piece_kind);
    free(m->places);
    ore_gguf_close(m->g);
    free(m);
}

int ore_scribe_model_has_lock(const ore_scribe_model * m) { return (m && m->lock != NULL) ? 1 : 0; }

int ore_scribe_model_lock_dtype(const ore_scribe_model * m) { return (m && m->lock) ? (int) m->lock->dtype : -1; }

ore_status ore_scribe_model_load_lock(ore_scribe_model * m, const char * path, const char ** error) {
    if (!m) {
        if (error) *error = "invalid scribe model";
        return ORE_ERR_INVALID;
    }
    if (!path) {
        ore_lock_close(m->lock);
        m->lock = NULL;
        ++m->lock_gen;
        if (error) *error = NULL;
        return ORE_OK;
    }
    ore_lock_model_spec spec;
    int                 widths[ORE_LOCK_MAX_LAYERS], strides[ORE_LOCK_MAX_LAYERS];
    if (!scribe_fill_lock_spec(m, &spec, widths, strides)) {
        if (error) *error = "model shape does not support orearlk";
        return ORE_ERR_INVALID;
    }
    ore_lock * lk = ore_lock_open_file(path, &spec, error);
    if (!lk) return ORE_ERR_INVALID;
    ore_lock_close(m->lock);
    m->lock = lk;
    ++m->lock_gen;
    if (error) *error = NULL;
    return ORE_OK;
}

ore_status ore_scribe_load_lock(ore_scribe_model * m, const char * path, const char ** error) {
    return ore_scribe_model_load_lock(m, path, error);
}

ore_status ore_scribe_model_load_lock_memory(ore_scribe_model * m, const void * bytes, size_t size,
                                             const char ** error) {
    if (!m) {
        if (error) *error = "invalid scribe model";
        return ORE_ERR_INVALID;
    }
    if (!bytes && size == 0u) {
        ore_lock_close(m->lock);
        m->lock = NULL;
        ++m->lock_gen;
        if (error) *error = NULL;
        return ORE_OK;
    }
    ore_lock_model_spec spec;
    int                 widths[ORE_LOCK_MAX_LAYERS], strides[ORE_LOCK_MAX_LAYERS];
    if (!scribe_fill_lock_spec(m, &spec, widths, strides)) {
        if (error) *error = "model shape does not support orearlk";
        return ORE_ERR_INVALID;
    }
    ore_lock * lk = ore_lock_open_memory(bytes, size, &spec, error);
    if (!lk) return ORE_ERR_INVALID;
    ore_lock_close(m->lock);
    m->lock = lk;
    ++m->lock_gen;
    if (error) *error = NULL;
    return ORE_OK;
}

void ore_scribe_model_read_ahead(const ore_scribe_model * m) {
    if (!m) return;
    ore_gguf_read_ahead(m->g);
    ore_lock_read_ahead(m->lock);
    ore_addon_read_ahead(m->addon);
}

int ore_scribe_model_base_hash(const ore_scribe_model * m, uint8_t out32[32]) {
    if (!m || !out32) return 0;
    return ore_addon_gguf_hash(m->g, out32);
}

int ore_scribe_model_has_addon(const ore_scribe_model * m) { return (m && m->addon != NULL) ? 1 : 0; }

ore_status ore_scribe_model_load_addon(ore_scribe_model * m, const char * path, const char ** error) {
    if (!m) {
        if (error) *error = "invalid scribe model";
        return ORE_ERR_INVALID;
    }
    if (!path) {
        ore_addon_close(m->addon);
        m->addon = NULL;
        ++m->addon_gen;
        if (error) *error = NULL;
        return ORE_OK;
    }
    ore_addon_model_spec spec;
    scribe_fill_addon_spec(m, &spec);
    ore_addon * a = ore_addon_open_file(path, &spec, error);
    if (!a) return ORE_ERR_INVALID;
    ore_addon_close(m->addon);
    m->addon = a;
    ++m->addon_gen;
    if (error) *error = NULL;
    return ORE_OK;
}

ore_status ore_scribe_model_load_addon_memory(ore_scribe_model * m, const void * bytes, size_t size,
                                              const char ** error) {
    if (!m) {
        if (error) *error = "invalid scribe model";
        return ORE_ERR_INVALID;
    }
    if (!bytes && size == 0u) {
        ore_addon_close(m->addon);
        m->addon = NULL;
        ++m->addon_gen;
        if (error) *error = NULL;
        return ORE_OK;
    }
    ore_addon_model_spec spec;
    scribe_fill_addon_spec(m, &spec);
    ore_addon * a = ore_addon_open_memory(bytes, size, &spec, error);
    if (!a) return ORE_ERR_INVALID;
    ore_addon_close(m->addon);
    m->addon = a;
    ++m->addon_gen;
    if (error) *error = NULL;
    return ORE_OK;
}

void ore_scribe_set_addon(ore_scribe * s, int enabled) {
    if (s) s->addon_enabled = enabled != 0;
}

int ore_scribe_addon_enabled(const ore_scribe * s) { return (s && s->addon_enabled != 0) ? 1 : 0; }

// The piece that names a language to the network, or -1.
static int language_piece(const ore_scribe_model * m, const char * language) {
    uint32_t   ids[64];
    uint64_t   n   = 0;
    const int  got = ore_gguf_u32_array(m->g, "stt.cohere_v2.prompt.language_token_ids", ids, 64);
    if (!language) return (int) m->any_language;
    if (got < 1 || got > 64 || !ore_gguf_str_array(m->g, "stt.cohere_v2.prompt.languages", &n) || n != (uint64_t) got) {
        return -1;
    }
    for (int i = 0; i < got; ++i) {
        const char * s;
        size_t       len;
        if (ore_gguf_str_array_item(m->g, "stt.cohere_v2.prompt.languages", (uint64_t) i, &s, &len) &&
            len == strlen(language) && memcmp(s, language, len) == 0) {
            return ids[i] < (uint32_t) m->n_words ? (int) ids[i] : -1;
        }
    }
    return -1;
}

int ore_scribe_model_knows(const ore_scribe_model * m, const char * language) {
    return m && language && language_piece(m, language) >= 0;
}

int ore_scribe_model_writes_clean(const ore_scribe_model * m) { return m && m->knows_clean; }

// ---- products -------------------------------------------------------------------

// Room in a buffer; a refusal is remembered and ends the reading at its next
// step. Called from the calling thread only.
static float * need(ore_scribe * s, ore_buf * b, size_t n) {
    float * p = ore_buf_need(b, n);
    if (!p) s->oom = 1;
    return p;
}

typedef struct {
    const ore_tensor *      w;
    const float *           b;
    float *                 y;
    const ore_addon_entry * addon;
} part;

// One input for every part: y[t * stride + r] = w[r] x[t] + s * B(A x[t]) + b[r].
typedef struct {
    ore_scribe *  s;
    const float * x;
    size_t        xstride;
    int           rows, n_in, n_parts;
    const part *  parts;
    size_t        stride;
    float *       packed;
    float *       addon_z[3];
    int           lora_in_quant;
} product;

static void product_lora_down_blocks(const product * p, int begin, int end) {
    const int t0 = begin * ORE_FB;
    const int t1 = ORE_MIN(p->rows, end * ORE_FB);
    if (t0 >= t1) return;
    for (int i = 0; i < p->n_parts; ++i) {
        const ore_addon_entry * a = p->parts[i].addon;
        if (a) {
            p->s->k->lora_down(a->a, a->rank, p->n_in, a->scale, p->x, p->xstride, t0, t1, p->addon_z[i]);
        }
    }
}

static void job_quantize_q8k(void * v, int begin, int end, int th) {
    product * p = (product *) v;
    (void) th;
    p->s->k->quantize_q8k(p->x, p->xstride, begin, end, &p->s->q8k);
    if (p->lora_in_quant) product_lora_down_blocks(p, begin, end);
}

static void job_quantize_q80(void * v, int begin, int end, int th) {
    product * p = (product *) v;
    (void) th;
    p->s->k->quantize_q80(p->x, p->xstride, begin, end, &p->s->q80);
    if (p->lora_in_quant) product_lora_down_blocks(p, begin, end);
}

static void job_pack(void * v, int begin, int end, int th) {
    product * p = (product *) v;
    (void) th;
    p->s->k->pack16(p->x, p->xstride, p->rows, p->n_in, begin, end, p->packed);
    if (p->lora_in_quant) product_lora_down_blocks(p, begin, end);
}

static void multiply_rows(const product * p, const part * a, int r0, int r1, scribe_thread * ts) {
    ore_scribe *        s = p->s;
    const ore_kernels * k = s->k;
    if (a->w->type == ORE_T_Q3_K) {
        if (p->rows == 1) {
            const size_t rb = (size_t) p->n_in / ORE_Q3K_BLOCK * ORE_Q3K_BYTES;
            k->gemv_q3k(a->w->data + (size_t) r0 * rb, r1 - r0, p->n_in, s->xq_q8k, s->xd_q8k, a->y + r0);
        } else {
            k->gemm_q3k(a->w->data, p->n_in, r0, r1, &s->q8k, a->y, p->stride);
        }
        return;
    }
    if (a->w->type == ORE_T_Q4_K) {
        if (p->rows == 1) {
            const size_t rb = (size_t) p->n_in / ORE_Q4K_BLOCK * ORE_Q4K_BYTES;
            k->gemv_q4k(a->w->data + (size_t) r0 * rb, r1 - r0, p->n_in, s->xq_q8k, s->xd_q8k, s->xgs_q8k, a->y + r0);
        } else {
            k->gemm_q4k(a->w->data, p->n_in, r0, r1, &s->q8k, a->y, p->stride);
        }
        return;
    }
    if (a->w->type == ORE_T_Q6_K) {
        if (p->rows == 1) {
#if ORE_DESKTOP_X86
            k->gemv_q6k(a->w->data, r0, r1, p->n_in, s->xq, s->xd, a->y);
        } else {
            k->gemm_q6k(a->w->data, p->n_in, r0, r1, &s->q80, a->y, p->stride);
#else  // ORE_DESKTOP_X86
            gemv_q6k_q80(a->w->data, r0, r1, p->n_in, s->xq, s->xd, a->y);
        } else {
            gemm_q6k_q80(a->w->data, p->n_in, r0, r1, &s->q80, a->y, p->stride);
#endif  // ORE_DESKTOP_X86
        }
        return;
    }
    if (a->w->type == ORE_T_Q8_0) {
        if (p->rows == 1) {
            const size_t rb = (size_t) p->n_in / ORE_Q80_BLOCK * ORE_Q80_BYTES;
            k->gemv_q80(a->w->data + (size_t) r0 * rb, r1 - r0, p->n_in, s->xq, s->xd, a->y + r0);
        } else {
            k->gemm_q80(a->w->data, p->n_in, r0, r1, &s->q80, a->y, p->stride);
        }
        return;
    }
    k->gemm_f32(a->w->data, a->w->type == ORE_T_F16, (size_t) p->n_in, p->n_in, r0, r1, p->packed, p->rows, a->y,
                p->stride, ts->f.p);
}

// Rows of all parts are counted through.
static void job_multiply(void * v, int begin, int end, int th) {
    const product * p = (const product *) v;
    for (int pi = 0; begin < end; ++pi) {
        const part * a    = &p->parts[pi];
        const int    rows = (int) a->w->dims[1], last = ORE_MIN(end, rows);
        if (begin < last) {
            multiply_rows(p, a, begin, last, &p->s->ts[th]);
            if (a->addon) {
                p->s->k->lora_up_add(a->addon->b, begin, last, a->addon->rank, p->addon_z[pi], p->rows, a->y,
                                     p->stride);
            }
#if ORE_DESKTOP_X86
            if (a->b) {
                const size_t cnt = (size_t) (last - begin);
                for (int t = 0; t < p->rows; ++t) {
                    p->s->k->add_scaled(a->y + (size_t) t * p->stride + begin, a->b + begin, 1.0f, cnt);
                }
#else  // ORE_DESKTOP_X86
            for (int t = 0; a->b && t < p->rows; ++t) {
                float * y = a->y + (size_t) t * p->stride;
                for (int r = begin; r < last; ++r) y[r] += a->b[r];
#endif  // ORE_DESKTOP_X86
            }
        }
        begin = ORE_MAX(begin, rows) - rows;
        end -= rows;
    }
}

static void multiply(ore_scribe * s, const float * x, size_t xstride, int rows, const part * parts, int n_parts,
                     size_t stride) {
    if (s->oom) return;
    const int n_in   = (int) parts[0].w->dims[0];
    const int blocks = ore_frame_blocks(rows);
    product   p      = { s, x, xstride, rows, n_in, n_parts, parts, stride, NULL, { NULL, NULL, NULL }, 0 };
    int       q8k = 0, q80 = 0, floats = 0, total = 0, any_addon = 0;
    size_t    z_total = 0;
    for (int i = 0; i < n_parts; ++i) {
        const uint32_t type = parts[i].w->type;
        q8k |= type == ORE_T_Q3_K || type == ORE_T_Q4_K;
        q80 |= type == ORE_T_Q8_0 || type == ORE_T_Q6_K;
        floats |= type == ORE_T_F32 || type == ORE_T_F16;
        total += (int) parts[i].w->dims[1];
        if (parts[i].addon) {
            any_addon = 1;
            z_total += (size_t) rows * (size_t) parts[i].addon->rank;
        }
    }
    if (q8k && rows > 1) s->oom |= !ore_qact_reserve(&s->q8k, rows, n_in, ORE_Q4K_BLOCK);
    if (q80 && rows > 1) s->oom |= !ore_qact_reserve(&s->q80, rows, n_in, ORE_Q80_BLOCK);
    if (floats) p.packed = need(s, &s->buf[SB_PACK], (size_t) blocks * (size_t) n_in * ORE_FB);
    if (any_addon) {
        float * zb = need(s, &s->buf[SB_ADDON_Z], z_total);
        if (zb) {
            size_t off = 0;
            for (int i = 0; i < n_parts; ++i) {
                if (parts[i].addon) {
                    p.addon_z[i] = zb + off;
                    off += (size_t) rows * (size_t) parts[i].addon->rank;
                }
            }
        }
    }
    for (int t = 0; t < s->threads; ++t) {
        scribe_thread * ts = &s->ts[t];
        if (floats) need(s, &ts->f, (size_t) 6 * (size_t) n_in);
    }
    if (s->oom) return;
    int lora_pending = any_addon;
    if (q8k && rows > 1) {
        p.lora_in_quant = lora_pending;
        ore_parallel_for(s->pool, blocks, 1, job_quantize_q8k, &p);
        p.lora_in_quant = 0;
        lora_pending    = 0;
    }
    if (q8k && rows == 1) ore_quantize_vec_q8k(x, n_in, s->xq_q8k, s->xd_q8k, s->xgs_q8k);
    if (q80 && rows > 1) {
        p.lora_in_quant = lora_pending;
        ore_parallel_for(s->pool, blocks, 1, job_quantize_q80, &p);
        p.lora_in_quant = 0;
        lora_pending    = 0;
    }
    if (q80 && rows == 1) {
        ore_quantize_vec_q80(x, n_in, s->xq, s->xd);
        // Many rows have their scales in half precision, so one alone does too.
        for (int b = 0; b < n_in / ORE_Q80_BLOCK; ++b) s->xd[b] = ore_f16_to_f32(ore_f32_to_f16(s->xd[b]));
    }
    if (floats) {
        p.lora_in_quant = lora_pending && rows > 1;
        ore_parallel_for(s->pool, blocks, 1, job_pack, &p);
        if (p.lora_in_quant) lora_pending = 0;
        p.lora_in_quant = 0;
    }
    if (lora_pending) {
        for (int i = 0; i < n_parts; ++i) {
            const ore_addon_entry * a = parts[i].addon;
            if (a) s->k->lora_down(a->a, a->rank, n_in, a->scale, x, xstride, 0, rows, p.addon_z[i]);
        }
    }
#if ORE_DESKTOP_X86
    // Every part has a multiple of SCRIBE_PART (128) rows, so 64 and 32 also divide every part cleanly.
    ore_parallel_for(s->pool, total, rows == 1 ? 64 : 32, job_multiply, &p);
}

static void multiply_lin_addon(ore_scribe * s, const scribe_lin * l, const ore_addon_entry * addon,
                               const float * x, size_t xstride, int rows, float * y) {
    const part a = { &l->w, l->b, y, addon };
    multiply(s, x, xstride, rows, &a, 1, (size_t) l->w.dims[1]);
}

static void multiply_lin(ore_scribe * s, const scribe_lin * l, const float * x, size_t xstride, int rows, float * y) {
    multiply_lin_addon(s, l, NULL, x, xstride, rows, y);
}

// ---- steps of both parts ----------------------------------------------------------
#else  // ORE_DESKTOP_X86
    // Every part has a multiple of SCRIBE_PART rows, so no chunk lies in two.
    ore_parallel_for(s->pool, total, rows == 1 ? SCRIBE_PART : 32, job_multiply, &p);
}

static void multiply_lin_addon(ore_scribe * s, const scribe_lin * l, const ore_addon_entry * addon,
                               const float * x, size_t xstride, int rows, float * y) {
    const part a = { &l->w, l->b, y, addon };
    multiply(s, x, xstride, rows, &a, 1, (size_t) l->w.dims[1]);
}

static void multiply_lin(ore_scribe * s, const scribe_lin * l, const float * x, size_t xstride, int rows, float * y) {
    multiply_lin_addon(s, l, NULL, x, xstride, rows, y);
}

// ---- steps of both parts ----------------------------------------------------------

// Turns one head's vector by its place: the first half against the second.
static void turn(float * q, const float * c, int head) {
    const int     h = head / 2;
    const float * s = c + h;
    for (int i = 0; i < h; ++i) {
        const float a = q[i], b = q[h + i];
        q[i]     = a * c[i] - b * s[i];
        q[h + i] = b * c[i] + a * s[i];
    }
}
#endif  // ORE_DESKTOP_X86

void ore_scribe_make_turns(float * out, int first, int n, int head, double base) {
    for (int t = 0; t < n; ++t) {
        for (int i = 0; i < head / 2; ++i) {
            const double a                        = (first + t) * pow(base, -2.0 * i / head);
            out[(size_t) t * head + i]            = (float) cos(a);
            out[(size_t) t * head + head / 2 + i] = (float) sin(a);
        }
    }
}

// ---- the front end ----------------------------------------------------------------

typedef struct {
    ore_scribe *  s;
    const float * mel;  // [SCRIBE_MELS][stride]
    int           stride, L, T1, T2, T;
    float *       flat;  // [T][channels * bands]
} sound;

// y = silu(w x + b) for a few rows on one thread.
static void mix_channels(const ore_scribe * s, scribe_thread * ts, const float * w, const float * b, int n_in,
                         const float * x, int rows, float * y) {
    const int c = s->m->ch;
    s->k->pack16(x, (size_t) n_in, rows, n_in, 0, ore_frame_blocks(rows), ts->packed.p);
    s->k->gemm_f32(w, 0, (size_t) n_in, n_in, 0, c, ts->packed.p, rows, y, (size_t) c, ts->f.p);
    for (int r = 0; r < rows; ++r) {
        for (int i = 0; i < c; ++i) y[(size_t) r * c + i] += b[i];
    }
    s->k->silu(y, (size_t) rows * (size_t) c);
}

// One depthwise convolution with steps of two, and the channels mixed. x holds
// frames [x0, x0 + ...) of `T` with `bands` bands each; frames [begin, end) come out.
static void halve(const ore_scribe * s, scribe_thread * ts, int which, const float * x, int x0, int T, int bands,
                  int begin, int end, float * y) {
    const ore_scribe_model * m = s->m;
    const int                c = m->ch, out = bands / 2;
    float *                  d = ts->tmp3.p;
    for (int t = begin; t < end; ++t) {
        for (int f = 0; f < out; ++f) {
            const float * taps[9];
            for (int i = 0; i < 9; ++i) {
                const int tt = 2 * t + i / 3 - 1, ff = 2 * f + i % 3 - 1;
                taps[i] = tt >= 0 && tt < T && ff >= 0 && ff < bands
                              ? x + ((size_t) (tt - x0) * (size_t) bands + (size_t) ff) * (size_t) c
                              : NULL;
            }
            s->k->dwconv_bias(taps, m->dw_w[which], 9, c, m->dw_b[which],
                              d + ((size_t) (t - begin) * (size_t) out + (size_t) f) * (size_t) c);
        }
    }
    mix_channels(s, ts, m->pw_w[which], m->pw_b[which], c, d, (end - begin) * out, y);
}

// Frames [begin, end) of 80 ms from the spectrum, SCRIBE_CHUNK at most: what
// lies between the steps would be large for a whole clip.
static void make_frames(const sound * j, scribe_thread * ts, int begin, int end) {
    const ore_scribe *       s  = j->s;
    const ore_scribe_model * m  = s->m;
    const int                c = m->ch, b1 = SCRIBE_MELS / 2, b2 = b1 / 2, b3 = m->bands;
    const int                lo2 = ORE_MAX(0, 2 * begin - 1), hi2 = ORE_MIN(j->T2, 2 * end);
    const int                lo1 = ORE_MAX(0, 2 * lo2 - 1), hi1 = ORE_MIN(j->T1, 2 * hi2);
    float *                  p = ts->tmp3.p;
    for (int t = lo1; t < hi1; ++t) {
        for (int f = 0; f < b1; ++f, p += 9) {
            for (int i = 0; i < 9; ++i) {
                const int tt = 2 * t + i / 3 - 1, ff = 2 * f + i % 3 - 1;
                p[i] = tt >= 0 && tt < j->L && ff >= 0 && ff < SCRIBE_MELS ? j->mel[(size_t) ff * j->stride + tt] : 0.0f;
            }
        }
    }
    mix_channels(s, ts, m->c1_w, m->c1_b, 9, ts->tmp3.p, (hi1 - lo1) * b1, ts->tmp.p);
    halve(s, ts, 0, ts->tmp.p, lo1, j->T1, b1, lo2, hi2, ts->tmp2.p);
    halve(s, ts, 1, ts->tmp2.p, lo2, j->T2, b2, begin, end, ts->tmp4.p);
    // A frame lists its bands channel by channel.
    for (int t = begin; t < end; ++t) {
        const float * x = ts->tmp4.p + (size_t) (t - begin) * b3 * c;
        float *       y = j->flat + (size_t) t * b3 * c;
        for (int f = 0; f < b3; ++f) {
            for (int i = 0; i < c; ++i) y[(size_t) i * b3 + f] = x[(size_t) f * c + i];
        }
    }
}

static void job_sound(void * v, int begin, int end, int th) {
    const sound * j = (const sound *) v;
    for (int i = begin; i < end; ++i) {
        make_frames(j, &j->s->ts[th], i * SCRIBE_CHUNK, ORE_MIN(j->T, (i + 1) * SCRIBE_CHUNK));
    }
}

// Samples or precomputed mel to frames of 80 ms, [T][channels * bands].
// Returns how many, 0 when there is nothing to read or no memory.
static int front_end_from_mel(ore_scribe * s, const float * mel, int frames, int n, float ** out) {
    const ore_scribe_model * m = s->m;
    const int                L = n / SCRIBE_HOP;
    if (L < 2) return 0;
    const int    T1 = (L + 1) / 2, T2 = (T1 + 1) / 2, T = (T2 + 1) / 2;
    const size_t c = (size_t) m->ch, flat = c * (size_t) m->bands;
    sound        j = { s, mel, frames, L, T1, T2, T, need(s, &s->buf[SB_FLAT], (size_t) T * flat) };
    // Frames a chunk needs of the two steps before it.
    const size_t n2 = (2 * SCRIBE_CHUNK + 1) * (SCRIBE_MELS / 4), n1 = (4 * SCRIBE_CHUNK + 3) * (SCRIBE_MELS / 2);
    for (int t = 0; t < s->threads; ++t) {
        scribe_thread * ts = &s->ts[t];
        need(s, &ts->tmp, n1 * c);
        need(s, &ts->tmp2, n2 * c);
        need(s, &ts->tmp3, ORE_MAX(n1 * 9, n2 * c));
        need(s, &ts->tmp4, SCRIBE_CHUNK * flat);
        need(s, &ts->packed, ORE_MAX((n1 + ORE_FB) * 9, (n2 + ORE_FB) * c));
        need(s, &ts->f, 6 * ORE_MAX((size_t) 9, c));
    }
    if (s->oom) return 0;
    ore_parallel_for(s->pool, (T + SCRIBE_CHUNK - 1) / SCRIBE_CHUNK, 1, job_sound, &j);
    *out = j.flat;
    return T;
}

// ---- the encoder on the processor --------------------------------------------------

typedef struct {
    ore_scribe *         s;
    const scribe_layer * l;
    int                  layer;
    int                  T;
    float *              x;            // [T][width], the running value
    float *              n, * h, * y;  // what goes into a part, what lies in it, what comes out
    float *              o;
    const float *        turns;        // [T][head]
    const float *        norm;
    int                  wide;
    float                share;
} layer_job;

ORE_INLINE const ore_addon * scribe_active_addon(const ore_scribe * s) {
    return (s && s->addon_enabled && s->m) ? s->m->addon : NULL;
}

static void job_norm(void * v, int begin, int end, int th) {
    layer_job *         j = (layer_job *) v;
    const ore_kernels * k = j->s->k;
    const size_t        d = (size_t) j->s->m->width;
    (void) th;
    for (size_t t = (size_t) begin; t < (size_t) end; ++t) {
        k->rms_norm(j->x + t * d, j->n + t * d, (int) d, j->norm, j->s->m->eps);
    }
}

#if ORE_DESKTOP_X86
static void job_add(void * v, int begin, int end, int th) {
    layer_job *  j = (layer_job *) v;
    const size_t d = (size_t) j->s->m->width;
    (void) th;
    j->s->k->add_scaled(j->x + (size_t) begin * d, j->y + (size_t) begin * d, j->share, (size_t) (end - begin) * d);
}

static void job_gate(void * v, int begin, int end, int th) {
    layer_job * j = (layer_job *) v;
    const int   n = j->wide;
    (void) th;
    for (int t = begin; t < end; ++t) {
        float * h = j->h + (size_t) t * 2 * n;
        j->s->k->silu_mul(h, h + n, (size_t) n);
    }
}
#else  // ORE_DESKTOP_X86
static void job_add(void * v, int begin, int end, int th) {
    layer_job *  j = (layer_job *) v;
    const size_t d = (size_t) j->s->m->width;
    const float  a = j->share;
    (void) th;
    for (size_t i = (size_t) begin * d; i < (size_t) end * d; ++i) j->x[i] += a * j->y[i];
}

static void job_gate(void * v, int begin, int end, int th) {
    layer_job * j = (layer_job *) v;
    const int   n = j->wide;
    (void) th;
    for (int t = begin; t < end; ++t) {
        float * h = j->h + (size_t) t * 2 * n;
        j->s->k->silu(h, (size_t) n);
        for (int i = 0; i < n; ++i) h[i] *= h[n + i];
    }
}
#endif  // ORE_DESKTOP_X86

static void feed_forward(layer_job * j, const scribe_ff * f, int is_ff2) {
    ore_scribe *      s  = j->s;
    const ore_addon * ad = scribe_active_addon(s);
    const size_t      d  = (size_t) s->m->width, n = (size_t) f->wide;
    const int         sg = is_ff2 ? ORE_ADDON_ENC_FF2_UP : ORE_ADDON_ENC_FF1_UP;
    const int         su = is_ff2 ? ORE_ADDON_ENC_FF2_UP2 : ORE_ADDON_ENC_FF1_UP2;
    const int         sd = is_ff2 ? ORE_ADDON_ENC_FF2_DOWN : ORE_ADDON_ENC_FF1_DOWN;
    const part        in[2] = { { &f->gate.w, f->gate.b, j->h, ore_addon_enc(ad, j->layer, sg) },
                                { &f->up.w, f->up.b, j->h + n, ore_addon_enc(ad, j->layer, su) } };
    j->norm  = f->norm;
    j->wide  = f->wide;
    j->share = 0.5f;
    ore_parallel_for(s->pool, j->T, 4, job_norm, j);
    multiply(s, j->n, d, j->T, in, 2, 2 * n);
    ore_parallel_for(s->pool, j->T, 4, job_gate, j);
    multiply_lin_addon(s, &f->down, ore_addon_enc(ad, j->layer, sd), j->h, 2 * n, j->T, j->y);
    if (!s->oom) ore_parallel_for(s->pool, j->T, 4, job_add, j);
}

static void job_turn(void * v, int begin, int end, int th) {
    layer_job *              j = (layer_job *) v;
    const ore_scribe_model * m = j->s->m;
    const ore_kernels *      k = j->s->k;
    const int                n = m->head, a = m->head * m->heads;
    (void) th;
    for (int t = begin; t < end; ++t) {
        float * q = j->h + (size_t) t * 3 * a;
        for (int h = 0; h < 2 * m->heads; ++h, q += n) {
            k->rms_norm(q, q, n, h < m->heads ? j->l->q_norm : j->l->k_norm, m->eps);
#if ORE_DESKTOP_X86
            k->rope_neox(q, j->turns + (size_t) t * n, n);
#else  // ORE_DESKTOP_X86
            turn(q, j->turns + (size_t) t * n, n);
#endif  // ORE_DESKTOP_X86
        }
    }
}

static void job_attend(void * v, int begin, int end, int th) {
    layer_job *              j     = (layer_job *) v;
    const ore_scribe_model * m     = j->s->m;
    scribe_thread *          ts    = &j->s->ts[th];
    const ore_kernels *      k     = j->s->k;
    const int                T     = j->T, n = m->head, a = n * m->heads;
    const float              scale = 1.0f / sqrtf((float) n);
    for (int h = begin; h < end; ++h) {
        const float * q = j->h + (size_t) h * n;
        k->attend_f32(q, (size_t) (3 * a), q + a, (size_t) (3 * a), q + 2 * a, (size_t) (3 * a),
                      j->o + (size_t) h * n, (size_t) a, T, n, scale, ts->scores.p);
    }
}

static void attend(layer_job * j) {
    ore_scribe *             s  = j->s;
    const ore_scribe_model * m  = s->m;
    const ore_addon *        ad = scribe_active_addon(s);
    const size_t             a  = (size_t) m->head * (size_t) m->heads;
    const part               in[3] = {
        { &j->l->q.w, NULL, j->h, ore_addon_enc(ad, j->layer, ORE_ADDON_ENC_ATT_Q) },
        { &j->l->k.w, NULL, j->h + a, ore_addon_enc(ad, j->layer, ORE_ADDON_ENC_ATT_K) },
        { &j->l->v.w, NULL, j->h + 2 * a, ore_addon_enc(ad, j->layer, ORE_ADDON_ENC_ATT_V) },
    };
    j->norm  = j->l->att_norm;
    j->share = 1.0f;
    ore_parallel_for(s->pool, j->T, 4, job_norm, j);
    multiply(s, j->n, (size_t) m->width, j->T, in, 3, 3 * a);
    if (s->oom) return;
    ore_parallel_for(s->pool, j->T, 4, job_turn, j);
    ore_parallel_for(s->pool, m->heads, 1, job_attend, j);
    multiply_lin_addon(s, &j->l->att_out, ore_addon_enc(ad, j->layer, ORE_ADDON_ENC_ATT_OUT), j->o, a, j->T, j->y);
    if (!s->oom) ore_parallel_for(s->pool, j->T, 4, job_add, j);
}

static void job_open(void * v, int begin, int end, int th) {
    layer_job * j = (layer_job *) v;
    const int   d = j->s->m->width;
    (void) th;
    for (int t = begin; t < end; ++t) {
        const float * h = j->h + (size_t) t * 2 * d;
        j->s->k->glu(h, h + d, j->n + (size_t) t * d, (size_t) d);
    }
}

static void job_convolve(void * v, int begin, int end, int th) {
    layer_job *          j = (layer_job *) v;
    const scribe_layer * l = j->l;
    const int            d = j->s->m->width, n = j->s->m->n_taps;
    (void) th;
    j->s->k->dwconv_bn_silu_rows(j->n, (size_t) d, l->taps, l->conv_scale, l->conv_shift, j->T, begin, end, n, d,
                                 j->o, (size_t) d);
}

static void convolve(layer_job * j) {
    ore_scribe * s = j->s;
    const size_t d = (size_t) s->m->width;
    j->norm        = j->l->conv_norm;
    const ore_addon * ad = scribe_active_addon(s);
    j->share       = 1.0f;
    ore_parallel_for(s->pool, j->T, 4, job_norm, j);
    multiply_lin_addon(s, &j->l->conv_in, ore_addon_enc(ad, j->layer, ORE_ADDON_ENC_CONV_IN), j->n, d, j->T, j->h);
    if (s->oom) return;
    ore_parallel_for(s->pool, j->T, 4, job_open, j);
    ore_parallel_for(s->pool, j->T, 4, job_convolve, j);
    multiply_lin_addon(s, &j->l->conv_out, ore_addon_enc(ad, j->layer, ORE_ADDON_ENC_CONV_OUT), j->o, d, j->T, j->y);
    if (!s->oom) ore_parallel_for(s->pool, j->T, 4, job_add, j);
}

int ore_scribe_stopped(const ore_scribe * s) { return s->abort_fn && s->abort_fn(s->abort_user); }

static void scribe_lock_matmul(void * user, const ore_tensor * w, const float * b, const float * x, int T,
                               float * y) {
    const part a = { w, b, y, NULL };
    multiply((ore_scribe *) user, x, (size_t) w->dims[0], T, &a, 1, (size_t) w->dims[1]);
}

// The front end's frames to what the clip sounds like, [T][w_width]. 1 on
// success, 0 when stopped or out of memory.
static int encode(ore_scribe * s, const float * flat, int T, const float ** out) {
    const ore_scribe_model * m         = s->m;
    const int                use_lock  = m->lock != NULL && s->lock.has_owner;
    const int                use_mouth = use_lock && s->mouth != NULL && s->mouth_state.P > 0 && s->mouth_state.any_face;
    const size_t             P = (size_t) T, d = (size_t) m->width, a = (size_t) m->head * (size_t) m->heads;
    const size_t             dn = use_lock ? ORE_MAX(d, (size_t) m->w_width) : d;
    size_t                   wide = 0;
    for (int i = 0; i < m->n_layers; ++i) wide = ORE_MAX(wide, (size_t) ORE_MAX(m->layers[i].ff1.wide, m->layers[i].ff2.wide));
    layer_job j;
    memset(&j, 0, sizeof(j));
    j.s  = s;
    j.T  = T;
    j.x  = need(s, &s->buf[SB_X], P * d);
    j.n  = need(s, &s->buf[SB_N], P * dn);
    j.h  = need(s, &s->buf[SB_H], P * ORE_MAX(2 * ORE_MAX(wide, d), 3 * a));
    j.y  = need(s, &s->buf[SB_Y], P * dn);
    j.o  = need(s, &s->buf[SB_O], P * ORE_MAX(a, d));
    float *      turns   = need(s, &s->buf[SB_TURN], P * (size_t) m->head);
    float *      y       = need(s, &s->buf[SB_SOUND], P * (size_t) m->w_width);
    float *      lock_z  = NULL;
    if (use_lock) {
        const size_t z_w = (size_t) ORE_MAX(m->lock->adapter_rank, m->lock->late_hidden);
        lock_z           = need(s, &s->buf[SB_LOCK_Z], P * z_w);
    }
    const size_t att_scr = 2 * P * (size_t) m->head + 16 * P + 22 * (size_t) m->head;
    for (int t = 0; t < s->threads; ++t) {
        need(s, &s->ts[t].scores, att_scr);
    }
    if (s->oom) return 0;
    if (use_lock && !ore_lock_ensure_folded(m->lock, m->lock_gen, &s->lock, s->pool)) {
        s->oom = 1;
        return 0;
    }
    if (use_mouth && !ore_mouth_ensure_computed(s->mouth, s->mouth_gen, &s->mouth_state, s->k, s->pool)) {
        s->oom = 1;
        return 0;
    }
    ore_scribe_make_turns(turns, 0, T, m->head, m->turn_base);
    j.turns = turns;
    multiply_lin(s, &m->front_out, flat, (size_t) m->front_out.w.dims[0], T, j.x);
    if (s->oom) return 0;
    for (int i = 0; i < m->n_layers; ++i) {
        if (ore_scribe_stopped(s)) return 0;
        j.l     = &m->layers[i];
        j.layer = i;
        if (use_lock) {
            ore_lock_apply_layer(m->lock, &s->lock, s->k, s->pool, i, T, j.x, NULL, j.n, lock_z, j.y,
                                 scribe_lock_matmul, s, &s->oom);
            if (s->oom) return 0;
        }
        if (use_mouth) {
            ore_mouth_apply_place(s->mouth, &s->mouth_state, s->k, s->pool, i, T, j.x, &s->oom);
            if (s->oom) return 0;
        }
        feed_forward(&j, &j.l->ff1, 0);
        if (!s->oom) attend(&j);
        if (!s->oom) convolve(&j);
        if (!s->oom) feed_forward(&j, &j.l->ff2, 1);
        if (s->oom) return 0;
    }
    j.norm = m->end_norm;
    ore_parallel_for(s->pool, T, 4, job_norm, &j);
    multiply_lin(s, &m->to_words, j.n, d, T, y);
    if (use_lock && !s->oom) {
        ore_lock_apply_late(m->lock, &s->lock, s->k, s->pool, T, y, j.n, lock_z, j.y, scribe_lock_matmul, s, &s->oom);
    }
    if (use_mouth && !s->oom) {
        ore_mouth_apply_place(s->mouth, &s->mouth_state, s->k, s->pool, -1, T, y, &s->oom);
    }
    *out = y;
    return !s->oom;
}

// ---- the part that writes ----------------------------------------------------------

// Every head of every layer looks at the whole clip for every piece, so what it
// compares with is worked out once: keys [layer][head][T][w_head], and values by
// channel, [layer][head][w_head][T].
typedef struct {
    ore_scribe *  s;
    const float * h;  // [T][2 a]: keys, then values
    const float * norm;
    float *       k, * v;
    int           T;
} listen_job;

static void job_listen(void * v, int begin, int end, int th) {
    listen_job *             j = (listen_job *) v;
    const ore_scribe_model * m = j->s->m;
    const ore_kernels *      k = j->s->k;
    const int                n = m->w_head, a = n * m->w_heads, T = j->T;
    (void) th;
    for (int h = begin; h < end; ++h) {
        for (int t = 0; t < T; ++t) {
            const float * x = j->h + (size_t) t * 2 * a + (size_t) h * n;
            k->rms_norm(x, j->k + ((size_t) h * T + t) * n, n, j->norm, m->w_eps);
            for (int i = 0; i < n; ++i) j->v[((size_t) h * n + i) * T + t] = x[a + i];
        }
    }
}

// Each of `n` pieces has its own row of heads, one piece after the other.
typedef struct {
    ore_scribe *  s;
    const float * q;     // [n][stride], a row of [w_heads][w_head], turned already where that is due
    size_t        stride;
    const float * k, * v;
    float *       o;     // [n][w_heads * w_head]
    int           at;    // the first piece's place, when it looks among the pieces written,
    int           T;     // or the clip's frames, when it looks there
    float *       attn_pos;  // optional [n * w_heads] attended frame center-of-mass (when T > 0)
} look_job;

static void job_look(void * v, int begin, int end, int th) {
    const look_job *         j     = (const look_job *) v;
    const ore_scribe_model * m     = j->s->m;
    const ore_kernels *      k     = j->s->k;
    float *                  a     = j->s->ts[th].scores.p;
    const int                w     = m->w_head;
    const float              scale = 1.0f / sqrtf((float) w);
    for (int i = begin; i < end; ++i) {
        const int     t = i / m->w_heads, h = i % m->w_heads;
        const float * q = j->q + (size_t) t * j->stride + (size_t) h * w;
        float *       o = j->o + (size_t) i * w;
        // Several heads share the keys and values of the pieces written.
        const int    n    = j->T ? j->T : j->at + t + 1;
        const size_t room = j->T ? (size_t) j->T : (size_t) m->longest;
        const size_t from = (size_t) (j->T ? h : h * m->w_kv / m->w_heads) * room * (size_t) w;
        k->gemv_f32(j->k + from, n, w, q, a);
        for (int p = 0; p < n; ++p) a[p] *= scale;
        k->softmax(a, n);
        if (j->T) {
            if (j->attn_pos) {
                float wsum = 0.0f;
                for (int p = 0; p < n; ++p) wsum = ore_fmaf(a[p], (float) p, wsum);
                j->attn_pos[i] = wsum;
            }
            k->gemv_f32(j->v + from, w, n, a, o);
            continue;
        }
        memset(o, 0, (size_t) w * sizeof(float));
        for (int p = 0; p < n; ++p) {
#if ORE_DESKTOP_X86
            k->add_scaled(o, j->v + from + (size_t) p * w, a[p], (size_t) w);
        }
    }
}

// Rows of up to SCRIBE_AT_ONCE pieces.
typedef struct {
    int     T;
    float * cross_k, * cross_v, * self_k, * self_v;
    float * x, * n, * h, * o, * y, * turns;
} writing;

static void add_and_norm(const ore_scribe * s, writing * w, int n, const float * g, int add) {
    const ore_scribe_model * m = s->m;
    const int                d = m->w_width;
    if (add) s->k->add_scaled(w->x, w->y, 1.0f, (size_t) n * (size_t) d);
    for (int t = 0; t < n; ++t) {
        s->k->rms_norm(w->x + (size_t) t * d, w->n + (size_t) t * d, d, g, m->w_eps);
    }
}
#else  // ORE_DESKTOP_X86
            const float * x = j->v + from + (size_t) p * w;
            for (int c = 0; c < w; ++c) o[c] += a[p] * x[c];
        }
    }
}

// Rows of up to SCRIBE_AT_ONCE pieces.
typedef struct {
    int     T;
    float * cross_k, * cross_v, * self_k, * self_v;
    float * x, * n, * h, * o, * y, * turns;
} writing;

static void add_and_norm(const ore_scribe * s, writing * w, int n, const float * g, int add) {
    const ore_scribe_model * m = s->m;
    const int                d = m->w_width;
    for (int t = 0; t < n; ++t) {
        float * x = w->x + (size_t) t * d;
        for (int i = 0; add && i < d; ++i) x[i] += w->y[(size_t) t * d + i];
        s->k->rms_norm(x, w->n + (size_t) t * d, d, g, m->w_eps);
    }
}
#endif  // ORE_DESKTOP_X86

// Takes `n` pieces, the first at place `at`, and says for each from the
// `first` on what comes after it: scores[t - first][n_words]. No piece hears of
// those behind it, so the scores are bit for bit the same whether the pieces
// come at once or one by one. The keys and values of all of them are
// remembered; what comes at the same places later takes their room.
static void take_pieces(ore_scribe * s, writing * w, const int * pieces, int n, int at, int first,
                        float * scores, float * cross_pos) {
    const ore_scribe_model * m = s->m;
    const int                d = m->w_width, hd = m->w_head, a = hd * m->w_heads, kv = hd * m->w_kv;
    for (int t = 0; t < n; ++t) piece_vector(m, pieces[t], w->x + (size_t) t * d);
    ore_scribe_make_turns(w->turns, at, n, hd, m->w_turn_base);
    const ore_addon *        ad = scribe_active_addon(s);
    for (int i = 0; i < m->n_writers; ++i) {
        const scribe_writer * l      = &m->writers[i];
        float *               self_k = w->self_k + (size_t) i * (size_t) m->longest * (size_t) kv;
        float *               self_v = w->self_v + (size_t) i * (size_t) m->longest * (size_t) kv;
        const size_t          clip   = (size_t) i * (size_t) w->T * (size_t) a, row = (size_t) (a + 2 * kv);

        add_and_norm(s, w, n, l->self_norm, i > 0);
        const part in[3] = {
            { &l->self_q.w, NULL, w->h, ore_addon_dec(ad, i, ORE_ADDON_DEC_SELF_Q) },
            { &l->self_k.w, NULL, w->h + a, ore_addon_dec(ad, i, ORE_ADDON_DEC_SELF_K) },
            { &l->self_v.w, NULL, w->h + a + kv, ore_addon_dec(ad, i, ORE_ADDON_DEC_SELF_V) },
        };
        multiply(s, w->n, (size_t) d, n, in, 3, row);
        if (s->oom) return;
        for (int t = 0; t < n; ++t) {
            float * q = w->h + (size_t) t * row;
            for (int h = 0; h < m->w_heads + m->w_kv; ++h) {
                s->k->rms_norm(q + (size_t) h * hd, q + (size_t) h * hd, hd,
                               h < m->w_heads ? l->self_q_norm : l->self_k_norm, m->w_eps);
#if ORE_DESKTOP_X86
                s->k->rope_neox(q + (size_t) h * hd, w->turns + (size_t) t * hd, hd);
            }
            for (int h = 0; h < m->w_kv; ++h) {
                const size_t to = ((size_t) h * (size_t) m->longest + (size_t) (at + t)) * (size_t) hd;
                memcpy(self_k + to, q + a + (size_t) h * hd, (size_t) hd * sizeof(float));
                memcpy(self_v + to, q + a + kv + (size_t) h * hd, (size_t) hd * sizeof(float));
            }
        }
        look_job written = { s, w->h, row, self_k, self_v, w->o, at, 0, NULL };
        ore_parallel_for(s->pool, n * m->w_heads, 1, job_look, &written);
#else  // ORE_DESKTOP_X86
                turn(q + (size_t) h * hd, w->turns + (size_t) t * hd, hd);
            }
            for (int h = 0; h < m->w_kv; ++h) {
                const size_t to = ((size_t) h * (size_t) m->longest + (size_t) (at + t)) * (size_t) hd;
                memcpy(self_k + to, q + a + (size_t) h * hd, (size_t) hd * sizeof(float));
                memcpy(self_v + to, q + a + kv + (size_t) h * hd, (size_t) hd * sizeof(float));
            }
        }
        look_job written = { s, w->h, row, self_k, self_v, w->o, at, 0, NULL };
        ore_parallel_for(s->pool, n * m->w_heads, m->w_heads, job_look, &written);
#endif  // ORE_DESKTOP_X86
        multiply_lin_addon(s, &l->self_out, ore_addon_dec(ad, i, ORE_ADDON_DEC_SELF_OUT), w->o, (size_t) a, n, w->y);
        if (s->oom) return;

        add_and_norm(s, w, n, l->cross_norm, 1);
        multiply_lin_addon(s, &l->cross_q, ore_addon_dec(ad, i, ORE_ADDON_DEC_CROSS_Q), w->n, (size_t) d, n, w->h);
        if (s->oom) return;
        for (int h = 0; h < n * m->w_heads; ++h) {
            s->k->rms_norm(w->h + (size_t) h * hd, w->h + (size_t) h * hd, hd, l->cross_q_norm, m->w_eps);
        }
        const int track_base = ORE_MAX(0, m->n_writers - 2);
        const int track_i    = (i >= track_base) ? (i - track_base) : -1;
        float *   pos_out    = (cross_pos && track_i >= 0)
                                   ? (cross_pos + (size_t) track_i * (size_t) n * (size_t) m->w_heads)
                                   : NULL;
        look_job  heard      = { s, w->h, (size_t) a, w->cross_k + clip, w->cross_v + clip, w->o, 0, w->T, pos_out };
        ore_parallel_for(s->pool, n * m->w_heads, 1, job_look, &heard);
        multiply_lin_addon(s, &l->cross_out, ore_addon_dec(ad, i, ORE_ADDON_DEC_CROSS_OUT), w->o, (size_t) a, n, w->y);
        if (s->oom) return;

        add_and_norm(s, w, n, l->ff.norm, 1);
        const int  wide  = l->ff.wide;
        const part up[2] = {
            { &l->ff.gate.w, NULL, w->h, ore_addon_dec(ad, i, ORE_ADDON_DEC_FF_GATE) },
            { &l->ff.up.w, NULL, w->h + wide, ore_addon_dec(ad, i, ORE_ADDON_DEC_FF_UP) },
        };
        multiply(s, w->n, (size_t) d, n, up, 2, (size_t) (2 * wide));
        if (s->oom) return;
        for (int t = 0; t < n; ++t) {
            float * gate = w->h + (size_t) t * 2 * wide;
#if ORE_DESKTOP_X86
            s->k->silu_mul(gate, gate + wide, (size_t) wide);
#else  // ORE_DESKTOP_X86
            s->k->silu(gate, (size_t) wide);
            for (int k = 0; k < wide; ++k) gate[k] *= gate[wide + k];
#endif  // ORE_DESKTOP_X86
        }
        multiply_lin_addon(s, &l->ff.down, ore_addon_dec(ad, i, ORE_ADDON_DEC_FF_DOWN), w->h, (size_t) (2 * wide), n,
                           w->y);
        if (s->oom) return;
    }
    add_and_norm(s, w, n, m->w_end_norm, 1);
    const part all = { &m->embed, NULL, scores, NULL };
    multiply(s, w->n + (size_t) first * d, (size_t) d, n - first, &all, 1, (size_t) m->n_words);
}

// ---- what is probably being said -------------------------------------------------------

// Bytes in the row of a letter that starts with this one, 0 when none does.
static int letter_bytes(const unsigned char * p, const unsigned char * end) {
    const int n = p[0] < 0x80 ? 1 : p[0] >= 0xc2 && p[0] < 0xe0 ? 2 : (p[0] & 0xf0) == 0xe0 ? 3 : p[0] >= 0xf0 && p[0] < 0xf5 ? 4 : 0;
    if (n == 0 || end - p < n) return 0;
    for (int i = 1; i < n; ++i) {
        if ((p[i] & 0xc0) != 0x80) return 0;
    }
    if ((p[0] == 0xe0 && p[1] < 0xa0) || (p[0] == 0xed && p[1] >= 0xa0) || (p[0] == 0xf0 && p[1] < 0x90) ||
        (p[0] == 0xf4 && p[1] >= 0x90)) {
        return 0;
    }
    return n;
}

// A run of letters that is one piece so far, and the piece it would be together
// with the next run, or -1.
typedef struct {
    int from, len, id, joined;
} run;

static int joined_piece(const ore_scribe_model * m, const char * text, const run * a) {
    const uint32_t id = *place_of_piece(m, text + a[0].from, (size_t) (a[0].len + a[1].len));
    return id && m->piece_kind[id - 1] == PIECE_LETTERS ? (int) id - 1 : -1;
}

// Splits a text into the pieces the network would write it with: single letters
// first, then again and again the two neighbours that together are the piece
// with the lowest number. The vocabulary is numbered in the order in which its
// makers joined pieces, and has every way to join one.
static int split_text(const ore_scribe_model * m, const char * from, int * pieces, int most) {
    enum { LONGEST = 4096 };
    const size_t given = strlen(from);
    const int    bytes = (int) ORE_MIN(given, (size_t) LONGEST);
    char *       text  = (char *) calloc((size_t) (3 * bytes + 3), 1);
    run *        runs  = (run *) calloc((size_t) (3 * bytes + 3), sizeof(run));
    int          len = 0, n = 0, gap = 1, out = 0;
    if (!text || !runs) {
        free(text);
        free(runs);
        return 0;
    }
    for (int i = 0; i < bytes; ++i) {
        if ((unsigned char) from[i] <= ' ') {
            gap = 1;
            continue;
        }
        if (gap) {
            memcpy(text + len, "\xe2\x96\x81", 3);
            len += 3;
        }
        gap         = 0;
        text[len++] = from[i];
    }
    for (int i = 0; i < len;) {
        const int      size = ORE_MAX(1, letter_bytes((const unsigned char *) text + i, (const unsigned char *) text + len));
        const uint32_t id   = *place_of_piece(m, text + i, (size_t) size);
        if (id) {
            runs[n++] = (run) { i, size, (int) id - 1, -1 };
        } else {
            for (int b = i; b < i + size; ++b) {
                char name[8];
                snprintf(name, sizeof(name), "<0x%02X>", (unsigned char) text[b]);
                runs[n++] = (run) { b, 1, (int) *place_of_piece(m, name, 6) - 1, -1 };
            }
        }
        i += size;
    }
    for (int i = 0; i + 1 < n; ++i) runs[i].joined = joined_piece(m, text, runs + i);
    for (;;) {
        int best = -1;
        for (int i = 0; i + 1 < n; ++i) {
            if (runs[i].joined >= 0 && (best < 0 || runs[i].joined < runs[best].joined)) best = i;
        }
        if (best < 0) break;
        runs[best].id = runs[best].joined;
        runs[best].len += runs[best + 1].len;
        --n;
        memmove(runs + best + 1, runs + best + 2, (size_t) (n - best - 1) * sizeof(run));
        runs[best].joined = best + 1 < n ? joined_piece(m, text, runs + best) : -1;
        if (best > 0) runs[best - 1].joined = joined_piece(m, text, runs + best - 1);
    }
    // A letter with no piece at all ends what can be guessed.
    while (out < n && out < most && runs[out].id >= 0) {
        pieces[out] = runs[out].id;
        ++out;
    }
    free(text);
    free(runs);
    return out;
}

void ore_scribe_expect(ore_scribe * s, const char * text) {
    if (s) s->n_guess = text ? split_text(s->m, text, s->guess, SCRIBE_MAX_PIECES) : 0;
}

void ore_scribe_set_clean(ore_scribe * s, int enabled) {
    if (s) s->clean = enabled != 0;
}

void ore_scribe_must_speak(ore_scribe * s, int enabled) {
    if (s) s->must_speak = enabled != 0;
}

static int is_forbidden_first(const ore_scribe_model * m, int id) {
    if (id == m->end || id == m->word_mark) return 1;
    const uint32_t k = m->piece_kind[id];
    return k != PIECE_LETTERS && k != PIECE_BYTE;
}

static int pick_first_allowed(const ore_scribe_model * m, const float * score) {
    int best = -1;
    for (int i = 0; i < m->n_words; ++i) {
        if (is_forbidden_first(m, i)) continue;
        if (best < 0 || score[i] > score[best]) best = i;
    }
    return best;
}

// The network wrote a piece that the guess doesn't have at place *g. Where the
// guess goes on: behind the nearest place that has the last three pieces
// written, else the last two, else the last one. 0 when it has none of them
// near by; then *g is one further, as if one piece stood for the other.
static int find_again(const ore_scribe * s, const int * written, int n, int * g) {
    const int here = *g + 1;
    for (int same = ORE_MIN(3, n); same > 0; --same) {
        int best = -1;
        for (int e = ORE_MAX(here - 3, same); e <= ORE_MIN(here + 7, s->n_guess); ++e) {
            if (memcmp(s->guess + e - same, written + n - same, (size_t) same * sizeof(int)) != 0) continue;
            if (best < 0 || abs(e - here) < abs(best - here)) best = e;
        }
        if (best >= 0) {
            *g = best;
            return 1;
        }
    }
    *g = ORE_MIN(here, s->n_guess);
    return 0;
}

static int text_add(ore_scribe * s, const char * from, size_t n) {
    if (s->text_len + n + 1 > s->text_cap) {
        const size_t cap = ORE_MAX(s->text_cap * 2, s->text_len + n + 1024);
        char *       t   = (char *) realloc(s->text, cap);
        if (!t) return 0;
        s->text     = t;
        s->text_cap = cap;
    }
    memcpy(s->text + s->text_len, from, n);
    s->text_len += n;
    s->text[s->text_len] = 0;
    return 1;
}

static int hex_digit(char c) { return c >= '0' && c <= '9' ? c - '0' : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1; }

// A piece's letters, its word marker as a space. A letter the vocabulary lacks
// is written byte by byte, as "<0xE2>".
static int text_piece(ore_scribe * s, int id) {
    const ore_scribe_model * m = s->m;
    const char *             p = m->piece[id], * end = p + m->piece_len[id];
    if (m->piece_kind[id] == PIECE_UNKNOWN || m->piece_kind[id] == PIECE_CONTROL) return 1;
    if (m->piece_len[id] == 6 && memcmp(p, "<0x", 3) == 0 && p[5] == '>' && hex_digit(p[3]) >= 0 && hex_digit(p[4]) >= 0) {
        const char byte = (char) (hex_digit(p[3]) * 16 + hex_digit(p[4]));
        return text_add(s, &byte, 1);
    }
    while (p < end) {
        const int mark = end - p >= 3 && memcmp(p, "\xe2\x96\x81", 3) == 0;
        if (!text_add(s, mark ? " " : p, 1)) return 0;
        p += mark ? 3 : 1;
    }
    return 1;
}

// Single spaces, none at the ends, and no bytes that are not a letter.
static void text_tidy(ore_scribe * s) {
    if (!s->text) return;
    const unsigned char * p = (const unsigned char *) s->text, * end = p + s->text_len;
    char *                out = s->text;
    int                   gap = 0;
    while (p < end) {
        const int n = letter_bytes(p, end);
        if (n == 0) {
            ++p;
        } else if (n == 1 && (p[0] <= ' ' || p[0] == 0x7f)) {
            gap = 1;
            ++p;
        } else {
            if (gap && out > s->text) *out++ = ' ';
            gap = 0;
            memmove(out, p, (size_t) n);
            out += n;
            p += n;
        }
    }
    *out        = 0;
    s->text_len = (size_t) (out - s->text);
}

// Second-highest cross-attention frame index across the tracked decoder layers & heads
// for step `t` — locks onto monotonic alignment heads while ignoring frame-0 attention-sink
// heads and single-head outliers (prevents false truncation triggers on 24-30 s takes).
static float cross_pos_align(const float * cross_pos, int n_layers, int n, int w_heads, int t) {
    float vals[64];
    int   nv = 0;
    for (int li = 0; li < n_layers && nv < 64; ++li) {
        const float * row = cross_pos + ((size_t) li * (size_t) n + (size_t) t) * (size_t) w_heads;
        for (int h = 0; h < w_heads && nv < 64; ++h) {
            const float v = row[h];
            if (isfinite(v)) vals[nv++] = v;
        }
    }
    if (nv <= 0) return 0.0f;
    for (int i = 1; i < nv; ++i) {
        const float x = vals[i];
        int         j = i - 1;
        while (j >= 0 && vals[j] > x) { vals[j + 1] = vals[j]; --j; }
        vals[j + 1] = x;
    }
    return (nv >= 3) ? vals[nv - 2] : vals[nv - 1];
}

// What stands before the first word: the style in the last place but one, then the language.
static void write_prompt(const ore_scribe * s, int * pieces, int language) {
    const ore_scribe_model * m = s->m;
    for (int i = 0; i < m->n_prompt; ++i) pieces[i] = (int) m->prompt[i];
    if (s->clean) pieces[m->n_prompt - 1] = (int) m->clean;
    pieces[m->n_prompt] = language;
}

static void scribe_clear_uncertainty(ore_scribe * s) {
    if (!s) return;
    s->unc_written = 0;
    if (s->unc_count) *s->unc_count = 0;
}

// Computes exact top-5 log-softmax candidates, top-1/top-2 margin, and
// full-vocabulary Shannon entropy (nats) from one logit row `scores[0..n_words)`.
// Called strictly for final emitted tokens when `s->unc_out != NULL`.
static void scribe_record_uncertainty(ore_scribe * s, const float * scores, float piece_frame, int mask_first) {
    if (!s || !s->unc_out || !scores || s->unc_written >= s->unc_cap) return;
    const ore_scribe_model * m = s->m;
    const int                V = m->n_words;
    float                    top_v[ORE_SCRIBE_TOPK];
    int32_t                  top_id[ORE_SCRIBE_TOPK];
    for (int k = 0; k < ORE_SCRIBE_TOPK; ++k) {
        top_v[k]  = -INFINITY;
        top_id[k] = -1;
    }

    float min5 = -INFINITY;
    if (mask_first) {
        for (int i = 0; i < V; ++i) {
            if (is_forbidden_first(m, i)) continue;
            const float v = scores[i];
            if (v > min5) {
                int pos = ORE_SCRIBE_TOPK - 1;
                while (pos > 0 && v > top_v[pos - 1]) {
                    top_v[pos]  = top_v[pos - 1];
                    top_id[pos] = top_id[pos - 1];
                    --pos;
                }
                top_v[pos]  = v;
                top_id[pos] = (int32_t) i;
                min5        = top_v[ORE_SCRIBE_TOPK - 1];
            }
        }
    } else {
        for (int i = 0; i < V; ++i) {
            const float v = scores[i];
            if (v > min5) {
                int pos = ORE_SCRIBE_TOPK - 1;
                while (pos > 0 && v > top_v[pos - 1]) {
                    top_v[pos]  = top_v[pos - 1];
                    top_id[pos] = top_id[pos - 1];
                    --pos;
                }
                top_v[pos]  = v;
                top_id[pos] = (int32_t) i;
                min5        = top_v[ORE_SCRIBE_TOPK - 1];
            }
        }
    }

    ore_scribe_token_uncertainty * u = &s->unc_out[s->unc_written];
    if (top_id[0] < 0 || !isfinite(top_v[0])) {
        for (int k = 0; k < ORE_SCRIBE_TOPK; ++k) {
            u->token_ids[k] = -1;
            u->logprobs[k]  = -INFINITY;
        }
        u->margin      = 0.0f;
        u->entropy     = 0.0f;
        u->piece_frame = piece_frame;
        ++s->unc_written;
        if (s->unc_count) *s->unc_count = s->unc_written;
        return;
    }

    // Accumulate exp(z_i - max_v) over all i != top_id[0] first to preserve
    // precision when top_id[0] dominates, skipping terms with d <= -40
    // (exp(-40) = 4.25e-18, < 1e-13 cumulative across 16384 vocab entries).
    const double max_v     = (double) top_v[0];
    const int    best_id   = (int) top_id[0];
    double       sum_other = 0.0;
    double       sum_wd    = 0.0;
    if (mask_first) {
        for (int i = 0; i < V; ++i) {
            if (i == best_id || is_forbidden_first(m, i)) continue;
            const double d = (double) scores[i] - max_v;
            if (d > -40.0) {
                const double w = exp(d);
                sum_other += w;
                sum_wd    += w * d;
            }
        }
    } else {
        for (int i = 0; i < V; ++i) {
            if (i == best_id) continue;
            const double d = (double) scores[i] - max_v;
            if (d > -40.0) {
                const double w = exp(d);
                sum_other += w;
                sum_wd    += w * d;
            }
        }
    }
    const double sum_exp = 1.0 + sum_other;
    const double log_z   = log(sum_exp);

    for (int k = 0; k < ORE_SCRIBE_TOPK; ++k) {
        u->token_ids[k] = top_id[k];
        if (top_id[k] >= 0 && isfinite(top_v[k])) {
            double lp = ((double) top_v[k] - max_v) - log_z;
            if (lp > 0.0) lp = 0.0;
            float f = (float) lp;
            if (f > 0.0f) f = 0.0f;
            // Round at most 1 ULP toward -INFINITY so sum exp(logprobs[k]) <= 1.0 strictly.
            if ((double) f > lp && isfinite(f) && f > -3.0e38f) {
                if (f == 0.0f) {
                    f = -1.17549435e-38f;
                } else {
                    uint32_t bits;
                    memcpy(&bits, &f, sizeof(bits));
                    ++bits;
                    memcpy(&f, &bits, sizeof(f));
                }
            }
            u->logprobs[k] = f;
        } else {
            u->logprobs[k] = -INFINITY;
        }
    }
    for (int k = 1; k < ORE_SCRIBE_TOPK; ++k) {
        if (u->logprobs[k] > u->logprobs[k - 1]) u->logprobs[k] = u->logprobs[k - 1];
    }
    float margin = (top_id[1] >= 0 && isfinite(u->logprobs[0]) && isfinite(u->logprobs[1]))
                       ? (u->logprobs[0] - u->logprobs[1])
                       : 0.0f;
    if (margin < 0.0f) margin = 0.0f;
    u->margin = margin;

    double H = log_z - sum_wd / sum_exp;
    if (H < 0.0 || !isfinite(H)) H = 0.0;
    u->entropy     = (float) H;
    u->piece_frame = piece_frame;
    ++s->unc_written;
    if (s->unc_count) *s->unc_count = s->unc_written;
}

void ore_scribe_set_uncertainty_out(ore_scribe * s, ore_scribe_token_uncertainty * out, int max_tokens,
                                    int * out_count) {
    if (!s) {
        if (out_count) *out_count = 0;
        return;
    }
    if (!out || max_tokens <= 0) {
        s->unc_out     = NULL;
        s->unc_cap     = 0;
        s->unc_count   = NULL;
        s->unc_written = 0;
        if (out_count) *out_count = 0;
        return;
    }
    s->unc_out     = out;
    s->unc_cap     = max_tokens;
    s->unc_count   = out_count;
    s->unc_written = 0;
}

int ore_scribe_model_vocab_size(const ore_scribe_model * m) { return m ? m->n_words : 0; }

int ore_scribe_model_piece_info(const ore_scribe_model * m, int id, char * out, size_t out_cap,
                                int * out_starts_word, int * out_is_special) {
    if (!m || id < 0 || id >= m->n_words || (out_cap > 0 && !out)) return -1;
    const char *   p    = m->piece[id];
    const size_t   plen = (size_t) m->piece_len[id];
    const uint32_t kind = m->piece_kind[id];
    const int      spec = (kind == PIECE_UNKNOWN || kind == PIECE_CONTROL) ? 1 : 0;
    const int      sw   = (!spec && plen >= 3u && memcmp(p, "\xe2\x96\x81", 3) == 0) ? 1 : 0;
    if (out_starts_word) *out_starts_word = sw;
    if (out_is_special) *out_is_special = spec;

    size_t len = 0;
    if (spec) {
        len = plen;
        if (out && out_cap > 0) {
            const size_t copy = ORE_MIN(len, out_cap - 1u);
            if (copy > 0) memcpy(out, p, copy);
            out[copy] = '\0';
        }
        return (int) len;
    }
    if (plen == 6u && memcmp(p, "<0x", 3) == 0 && p[5] == '>' && hex_digit(p[3]) >= 0 && hex_digit(p[4]) >= 0) {
        const char byte = (char) (hex_digit(p[3]) * 16 + hex_digit(p[4]));
        if (out && out_cap > 0) {
            if (out_cap > 1u) out[0] = byte;
            out[out_cap > 1u ? 1u : 0u] = '\0';
        }
        return 1;
    }
    const char * cur = p, * end = p + plen;
    while (cur < end) {
        const int  mark = (end - cur >= 3 && memcmp(cur, "\xe2\x96\x81", 3) == 0);
        const char ch   = mark ? ' ' : *cur;
        if (out && out_cap > 0 && len + 1u < out_cap) out[len] = ch;
        ++len;
        cur += mark ? 3 : 1;
    }
    if (out && out_cap > 0) out[ORE_MIN(len, out_cap - 1u)] = '\0';
    return (int) len;
}

#if ORE_SCRIBE_METAL
static int write_words_gpu_pass(ore_scribe * s, int T, int language, int forbid_first,
                                const float * seed_first_scores, int pre_n, const int * pre_argmax,
                                const float * pre_scores) {
    const ore_scribe_model * m = s->m;
    int * pieces = s->pieces;
    int   known  = m->n_prompt + 1, taken = 0, guessed = 0, sure = 1, next = -1;
    s->hit_limit      = 0;
    s->n_piece_frames = 0;
    scribe_clear_uncertainty(s);
    write_prompt(s, pieces, language);
    const int most = ORE_MIN(m->longest, m->n_prompt + 33 + (int) ((size_t) T * 16 * 8 / 100));
    enum { GPU_AT_ONCE = SCRIBE_GPU_AT_ONCE, GPU_TILE = 32 };
    int argmax[GPU_AT_ONCE];
    if (forbid_first && seed_first_scores) {
        next = pick_first_allowed(m, seed_first_scores);
        if (next < 0) return 1;
        taken = known;
        if (known == most) {
            s->hit_limit   = 1;
            s->text_len    = 0;
            if (s->text) s->text[0] = 0;
            scribe_clear_uncertainty(s);
            return 1;
        }
        if (!text_piece(s, next)) {
            s->oom = 1;
            return 0;
        }
        if (s->n_piece_frames < SCRIBE_MAX_PIECES) s->piece_frame[s->n_piece_frames++] = 0.0f;
        if (s->unc_out) scribe_record_uncertainty(s, seed_first_scores, 0.0f, 1);
        pieces[known++]   = next;
        s->timings.pieces = known - m->n_prompt - 1;
        const int hit     = guessed < s->n_guess && s->guess[guessed] == next;
        if (hit) ++guessed;
        sure = hit || find_again(s, pieces + m->n_prompt + 1, known - m->n_prompt - 1, &guessed);
    }
    while (next != m->end) {
        if (ore_scribe_stopped(s)) return 0;
        const int first = known - 1 - taken, room = ORE_MIN(sure ? GPU_AT_ONCE : GPU_TILE, most - taken);
        int       n = first + 1;
        // Metal thin-GEMM tiles are 32 rows tall (BM=32). When the guess is
        // aligned (`sure`), verify up to 128 tokens in one round using the
        // identical thin-GEMM row tiles; right after an unaligned mismatch,
        // cap at 32 so verification stays within a single 32-row tile.
        for (int g = guessed; n < room && g < s->n_guess; ++g) pieces[taken + n++] = s->guess[g];
        const float * scores = NULL;
        if (pre_n > 0 && pre_n == n && pre_argmax && pre_scores) {
            memcpy(argmax, pre_argmax, (size_t) (n - first) * sizeof(int));
            scores = pre_scores;
            pre_n  = 0;
        } else {
            const int rc = ore_scribe_metal_take_pieces(s, pieces + taken, n, taken, first, argmax, &scores);
            if (rc <= 0) return rc;
        }
        ++s->timings.rounds;
        int           pos_layers = 0;
        const float * cross_pos  = ore_scribe_metal_last_cross_pos(s->metal, &pos_layers);
        for (int t = first, foreseen = 1; t < n && foreseen; ++t) {
            s->last_scores         = scores + (size_t) (t - first) * (size_t) m->n_words;
            const int is_first_tok = (known == m->n_prompt + 1);
            next = (forbid_first && is_first_tok) ? pick_first_allowed(m, s->last_scores) : argmax[t - first];
            if (next < 0) {
                next = m->end;
                break;
            }
            taken             = known;
            s->timings.pieces = known - m->n_prompt - 1;
            if (next == m->end) break;
            if (known == most) {
                s->hit_limit   = 1;
                s->text_len    = 0;
                if (s->text) s->text[0] = 0;
                scribe_clear_uncertainty(s);
                return 1;
            }
            if (!text_piece(s, next)) {
                s->oom = 1;
                return 0;
            }
            float pf = 0.0f;
            if (cross_pos && pos_layers > 0) {
                pf = cross_pos_align(cross_pos, pos_layers, n, m->w_heads, t);
                if (s->n_piece_frames < SCRIBE_MAX_PIECES) s->piece_frame[s->n_piece_frames++] = pf;
            }
            if (s->unc_out) scribe_record_uncertainty(s, s->last_scores, pf, forbid_first && is_first_tok);
            pieces[known++] = next;
            foreseen        = guessed < s->n_guess && s->guess[guessed] == next;
            if (foreseen) ++guessed;
            sure = foreseen || find_again(s, pieces + m->n_prompt + 1, known - m->n_prompt - 1, &guessed);
        }
    }
    text_tidy(s);
    return !s->oom;
}

static int write_words_gpu(ore_scribe * s, int T, int language, int pre_n, const int * pre_argmax,
                           const float * pre_scores) {
    const int rc = write_words_gpu_pass(s, T, language, 0, NULL, pre_n, pre_argmax, pre_scores);
    if (rc <= 0) return rc;
    if (s->must_speak && s->text_len == 0 && !s->hit_limit) {
        const float * seed = (s->timings.pieces == 0) ? s->last_scores : NULL;
        s->text_len        = 0;
        if (s->text) s->text[0] = 0;
        return write_words_gpu_pass(s, T, language, 1, seed, 0, NULL, NULL);
    }
    return rc;
}

// The completed encoder's output belongs to ROOM_SOUND until Metal closes.
// A CPU retry and any subsequent decode must see the same frames.
static int keep_sound_for_cpu(ore_scribe * s, int T) {
    const size_t n = (size_t) T * (size_t) s->m->w_width;
    float * copy = need(s, &s->buf[SB_SOUND], n);
    if (copy) memcpy(copy, s->sound, n * sizeof(float));
    else s->frames = 0;
    s->sound = copy;
    s->last_scores = NULL;
    ore_scribe_metal_close(s->metal);
    s->metal = NULL;
    return copy != NULL;
}
#endif

static int write_words_cpu_pass(ore_scribe * s, writing * w, int language, float * scores, int forbid_first,
                                const float * seed_first_scores) {
    const ore_scribe_model * m      = s->m;
    int *                    pieces = s->pieces;
    int                      known  = m->n_prompt + 1, taken = 0, guessed = 0, sure = 1, next = -1;
    s->hit_limit      = 0;
    s->n_piece_frames = 0;
    scribe_clear_uncertainty(s);
    write_prompt(s, pieces, language);
    // Nobody says sixteen pieces a second, and a network that repeats itself does.
    const int    most       = ORE_MIN(m->longest, m->n_prompt + 33 + (int) ((size_t) w->T * 16 * 8 / 100));
    const int    pos_layers = ORE_MIN(2, m->n_writers);
    float *      cross_pos  = (float *) malloc(2u * SCRIBE_AT_ONCE * (size_t) m->w_heads * sizeof(float));
    if (forbid_first && seed_first_scores) {
        next = pick_first_allowed(m, seed_first_scores);
        if (next < 0) { free(cross_pos); return 1; }
        taken = known;
        if (known == most) {
            s->hit_limit   = 1;
            s->text_len    = 0;
            if (s->text) s->text[0] = 0;
            scribe_clear_uncertainty(s);
            free(cross_pos);
            return 1;
        }
        if (!text_piece(s, next)) {
            s->oom = 1;
            free(cross_pos);
            return 0;
        }
        if (s->n_piece_frames < SCRIBE_MAX_PIECES) s->piece_frame[s->n_piece_frames++] = 0.0f;
        if (s->unc_out) scribe_record_uncertainty(s, seed_first_scores, 0.0f, 1);
        pieces[known++]   = next;
        s->timings.pieces = known - m->n_prompt - 1;
        const int hit     = guessed < s->n_guess && s->guess[guessed] == next;
        if (hit) ++guessed;
        sure = hit || find_again(s, pieces + m->n_prompt + 1, known - m->n_prompt - 1, &guessed);
    }
    while (next != m->end) {
        if (ore_scribe_stopped(s)) { free(cross_pos); return 0; }
        const int first = known - 1 - taken, room = ORE_MIN(SCRIBE_AT_ONCE, most - taken);
        int       n = first + 1;
        for (int g = guessed; sure && n < room && g < s->n_guess; ++g) pieces[taken + n++] = s->guess[g];
        take_pieces(s, w, pieces + taken, n, taken, first, scores, cross_pos);
        if (s->oom) { free(cross_pos); return 0; }
        ++s->timings.rounds;
        for (int t = first, foreseen = 1; t < n && foreseen; ++t) {
            const float * score    = scores + (size_t) (t - first) * (size_t) m->n_words;
            s->last_scores         = score;
            const int is_first_tok = (known == m->n_prompt + 1);
            if (forbid_first && is_first_tok) {
                next = pick_first_allowed(m, score);
                if (next < 0) {
                    next = m->end;
                    break;
                }
            } else {
#if ORE_DESKTOP_X86
                next = s->k->argmax_f32(score, m->n_words);
#else  // ORE_DESKTOP_X86
                next = 0;
                for (int i = 1; i < m->n_words; ++i) {
                    if (score[i] > score[next]) next = i;
                }
#endif  // ORE_DESKTOP_X86
            }
            taken             = known;
            s->timings.pieces = known - m->n_prompt - 1;
            if (next == m->end) break;
            if (known == most) {
                s->hit_limit   = 1;
                s->text_len    = 0;
                if (s->text) s->text[0] = 0;
                scribe_clear_uncertainty(s);
                free(cross_pos);
                return 1;
            }
            if (!text_piece(s, next)) {
                s->oom = 1;
                free(cross_pos);
                return 0;
            }
            float pf = 0.0f;
            if (cross_pos && pos_layers > 0) {
                pf = cross_pos_align(cross_pos, pos_layers, n, m->w_heads, t);
                if (s->n_piece_frames < SCRIBE_MAX_PIECES) s->piece_frame[s->n_piece_frames++] = pf;
            }
            if (s->unc_out) scribe_record_uncertainty(s, score, pf, forbid_first && is_first_tok);
            pieces[known++] = next;
            foreseen        = guessed < s->n_guess && s->guess[guessed] == next;
            if (foreseen) ++guessed;
            sure = foreseen || find_again(s, pieces + m->n_prompt + 1, known - m->n_prompt - 1, &guessed);
        }
    }
    free(cross_pos);
    text_tidy(s);
    return !s->oom;
}

// The room in which the processor writes, and the sound as every layer of the
// writer looks at it. 0 when out of memory.
static int make_room_to_write(ore_scribe * s, const float * sound, int T, writing * w, float ** room) {
    const ore_scribe_model * m = s->m;
    const size_t a = (size_t) m->w_head * (size_t) m->w_heads, kv = (size_t) m->w_head * (size_t) m->w_kv, d = (size_t) m->w_width;
    size_t       wide = 0;
    for (int i = 0; i < m->n_writers; ++i) wide = ORE_MAX(wide, (size_t) m->writers[i].ff.wide);
    const size_t inner = ORE_MAX(2 * wide, a + 2 * kv), layers = (size_t) m->n_writers, rows = SCRIBE_AT_ONCE;
    w->T       = T;
    w->cross_k = need(s, &s->buf[SB_CROSS_K], layers * (size_t) T * a);
    w->cross_v = need(s, &s->buf[SB_CROSS_V], layers * (size_t) T * a);
    w->self_k  = need(s, &s->buf[SB_SELF_K], layers * (size_t) m->longest * kv);
    w->self_v  = need(s, &s->buf[SB_SELF_V], layers * (size_t) m->longest * kv);
    w->x       = need(s, &s->buf[SB_WORD], rows * (3 * d + inner + a + (size_t) m->w_head));
    float * h      = need(s, &s->buf[SB_H], (size_t) T * 2 * a);
    float * scores = need(s, &s->buf[SB_SCORES], rows * (size_t) m->n_words);
    for (int t = 0; t < s->threads; ++t) need(s, &s->ts[t].scores, (size_t) ORE_MAX(T, m->longest));
    if (s->oom) return 0;
    w->n     = w->x + rows * d;
    w->y     = w->n + rows * d;
    w->h     = w->y + rows * d;
    w->o     = w->h + rows * inner;
    w->turns = w->o + rows * a;

    const ore_addon * ad = scribe_active_addon(s);
    for (int i = 0; i < m->n_writers; ++i) {
        const scribe_writer * l     = &m->writers[i];
        const part            in[2] = {
            { &l->cross_k.w, NULL, h, ore_addon_dec(ad, i, ORE_ADDON_DEC_CROSS_K) },
            { &l->cross_v.w, NULL, h + a, ore_addon_dec(ad, i, ORE_ADDON_DEC_CROSS_V) },
        };
        multiply(s, sound, d, T, in, 2, 2 * a);
        if (s->oom) return 0;
        listen_job j = { s, h, l->cross_k_norm, w->cross_k + (size_t) i * T * a, w->cross_v + (size_t) i * T * a, T };
        ore_parallel_for(s->pool, m->w_heads, 1, job_listen, &j);
    }
    *room = scores;
    return 1;
}

// The likeliest piece after every piece, until the network says it is done. A
// guess is taken along: pieces that may come next, up to the first that the
// network itself would not have written. Several pieces together cost about as
// much as two one by one, so while the guess is lost they go one by one. 0 when
// stopped or out of memory.
static int write_words(ore_scribe * s, const float * sound, int T, int language) {
#if ORE_SCRIBE_METAL
    if (s->timings.graphics && ore_scribe_uses_gpu(s) && ore_scribe_metal_can_dec(s->metal)) {
        const int rc = write_words_gpu(s, T, language, 0, NULL, NULL);
        if (rc >= 0) return rc;
        // Metal decoder failed: reset text/timings for decode and fall back cleanly to CPU.
        ++s->metal_failures;
        if (!keep_sound_for_cpu(s, T)) return 0;
        sound = s->sound;
        s->text_len         = 0;
        s->timings.rounds   = 0;
        s->timings.pieces   = 0;
        if (s->text) s->text[0] = 0;
        if (ore_scribe_stopped(s)) return 0;
    }
#endif
    writing w;
    float * scores;
    if (!make_room_to_write(s, sound, T, &w, &scores)) return 0;
    if (!write_words_cpu_pass(s, &w, language, scores, 0, NULL)) return 0;
    if (s->must_speak && s->text_len == 0 && !s->hit_limit) {
        const float * seed = (s->timings.pieces == 0) ? s->last_scores : NULL;
        s->text_len        = 0;
        if (s->text) s->text[0] = 0;
        if (!write_words_cpu_pass(s, &w, language, scores, 1, seed)) return 0;
    }
    return 1;
}

// ---- what it thinks of somebody else's sentence ----------------------------------

// A sentence is asked for word by word, each in the way this network would write
// it: as it came, small or with a capital, and with or without a mark before it.
// Trying every way one after another would take a round for each. So the whole
// sentence goes in at once as it is guessed to be written, and only from the
// first word on that is written better in another way it goes in again.

enum { JUDGE_LETTERS = 64, JUDGE_PIECES = 24, JUDGE_WAYS = 3, JUDGE_MARKS = 5, JUDGE_WORDS = 256 };
static const char * const judge_marks[JUDGE_MARKS] = { "", ",", ".", "?", "!" };

#define JUDGE_NEVER (-99.0f)
#define JUDGE_MAYBE (-2.5f)  // a mark that is less likely than this isn't tried
#define JUDGE_NEAR  1.0f     // nor a way whose first piece is that much less likely than the best one's
#define JUDGE_WORTH 0.7f

typedef struct {
    int   n_ways;
    char  way[JUDGE_WAYS][JUDGE_LETTERS];
    int   piece[JUDGE_WAYS][JUDGE_PIECES], n[JUDGE_WAYS];
    int   mark, chosen;  // how it is guessed to be written, mark 0: none before it
    int   opened;        // what follows was measured behind the words that stay
    // How likely each way is, and until it is measured how likely at best.
    float value[JUDGE_MARKS][JUDGE_WAYS];
    int   known[JUDGE_MARKS][JUDGE_WAYS];
} judged_word;

// What is asked of the scores behind one piece.
typedef struct {
    float mark[JUDGE_MARKS], way[JUDGE_WAYS], end, next;
} judged_place;

typedef struct {
    ore_scribe *  s;
    writing *     w;       // NULL: the graphics processor writes
    float *       scores;
    int           mark[JUDGE_MARKS];
    int           rounds;
} judge;

static float judge_all(const float * x, int n) {
    float top = x[0];
    for (int i = 1; i < n; ++i) top = ORE_MAX(top, x[i]);
    double sum = 0.0;
    for (int i = 0; i < n; ++i) {
        if (x[i] > top - 18.0f) sum += exp((double) (x[i] - top));
    }
    return top + (float) log(sum);
}

// The letters of a word between marks, 0 when it has none or is too long.
static int judge_letters(const char * from, size_t len, char * out) {
    static const char around[] = ".,?!;:\"";
    while (len > 0 && strchr(around, from[0])) { ++from; --len; }
    while (len > 0 && strchr(around, from[len - 1])) --len;
    if (len == 0 || len >= JUDGE_LETTERS) return 0;
    memcpy(out, from, len);
    out[len] = 0;
    return 1;
}

// The pieces of a text, 0 when some of it has none or there are more than `most`.
static int judge_split(const ore_scribe_model * m, const char * letters, int * pieces, int most) {
    const int n   = split_text(m, letters, pieces, most + 1);
    size_t    len = 0;
    for (int i = 0; i < n; ++i) len += m->piece_kind[pieces[i]] == PIECE_BYTE ? 1 : m->piece_len[pieces[i]];
    return n <= most && len == strlen(letters) + 3 ? n : 0;  // 3: the mark of a word's beginning
}

static void judge_add_way(const ore_scribe_model * m, judged_word * a, const char * letters) {
    for (int i = 0; i < a->n_ways; ++i) {
        if (strcmp(a->way[i], letters) == 0) return;
    }
    int       pieces[JUDGE_PIECES + 1];
    const int n = judge_split(m, letters, pieces, JUDGE_PIECES);
    if (n < 1) return;
    const int i = a->n_ways++;
    snprintf(a->way[i], JUDGE_LETTERS, "%s", letters);
    memcpy(a->piece[i], pieces, (size_t) n * sizeof(int));
    a->n[i] = n;
}

static int judge_is_i(const char * small) {
    return small[0] == 'i' && (small[1] == 0 || (small[1] == '\'' && small[2] != 0 && small[3] != 's'));
}

// The words of a sentence and the ways to write each. The way it came is the first.
static int judge_words(const ore_scribe_model * m, const char * sentence, judged_word * words, int most, int * last_mark) {
    int n = 0, first_mark = 0;
    for (const char * p = sentence; *p;) {
        while (*p == ' ') ++p;
        const char * from = p;
        while (*p && *p != ' ') ++p;
        if (p == from) break;
        char letters[JUDGE_LETTERS], other[JUDGE_LETTERS];
        if (!judge_letters(from, (size_t) (p - from), letters)) continue;
        if (n == most) return -1;
        judged_word * a = words + n++;
        memset(a, 0, sizeof(*a));
        a->mark = n > 1 ? first_mark : 0;
        snprintf(other, sizeof(other), "%s", letters);
        for (char * c = other; *c; ++c) {
            if (*c >= 'A' && *c <= 'Z') *c = (char) (*c + 32);
        }
        const int only_big = judge_is_i(other);
        if (!only_big) judge_add_way(m, a, letters);
        if (!only_big) judge_add_way(m, a, other);
        snprintf(other, sizeof(other), "%s", letters);
        if (other[0] >= 'a' && other[0] <= 'z') other[0] = (char) (other[0] - 32);
        judge_add_way(m, a, other);
        // A mark behind it is a guess for the place before the next word.
        first_mark = 0;
        for (int i = 1; i < JUDGE_MARKS; ++i) {
            if (p[-1] == judge_marks[i][0]) first_mark = i;
        }
    }
    *last_mark = first_mark;
    return n;
}

// Takes pieces along and tells of each what is asked. 1 done, 0 stopped or out of memory, -1 the graphics processor failed.
static int judge_take(judge * j, const int * pieces, int n, int at, const judged_word ** next, judged_place * seen) {
    ore_scribe *             s  = j->s;
    const ore_scribe_model * m  = s->m;
    const int                at_once = j->w ? SCRIBE_AT_ONCE : SCRIBE_GPU_AT_ONCE;
    ++j->rounds;
    for (int from = 0; from < n; from += at_once) {
        const int     k      = ORE_MIN(at_once, n - from);
        const float * scores = j->scores;
        if (ore_scribe_stopped(s)) return 0;
        if (j->w) {
            take_pieces(s, j->w, pieces + from, k, at + from, 0, j->scores, NULL);
            if (s->oom) return 0;
        }
#if ORE_SCRIBE_METAL
        else {
            int       argmax[SCRIBE_GPU_AT_ONCE];
            const int rc = ore_scribe_metal_take_pieces(s, pieces + from, k, at + from, 0, argmax, &scores);
            if (rc <= 0) return rc;
        }
#endif
        for (int t = 0; seen && t < k; ++t) {
            const float *       x = scores + (size_t) t * (size_t) m->n_words;
            const float         z = judge_all(x, m->n_words);
            judged_place *      o = seen + from + t;
            const judged_word * a = next[from + t];
            o->next = from + t + 1 < n ? x[pieces[from + t + 1]] - z : 0.0f;
            o->end  = x[m->end] - z;
            for (int i = 1; i < JUDGE_MARKS; ++i) o->mark[i] = j->mark[i] < 0 ? JUDGE_NEVER : x[j->mark[i]] - z;
            for (int i = 0; a && i < a->n_ways; ++i) o->way[i] = x[a->piece[i][0]] - z;
        }
    }
    return 1;
}

// Behind this mark, or none, a way is at best as likely as its first piece.
static void judge_narrow(judged_word * a, int mark, float before, const judged_place * o) {
    float best = JUDGE_NEVER;
    for (int i = 0; i < a->n_ways; ++i) best = ORE_MAX(best, o->way[i]);
    for (int i = 0; i < a->n_ways; ++i) {
        if (!a->known[mark][i]) a->value[mark][i] = o->way[i] > best - JUDGE_NEAR ? before + o->way[i] : JUDGE_NEVER;
    }
}

// How likely each way of a word is at best, from what stands before it.
static void judge_open(judged_word * a, const judged_place * o) {
    memset(a->known, 0, sizeof(a->known));
    for (int k = 1; k < JUDGE_MARKS; ++k) {
        for (int i = 0; i < a->n_ways; ++i) a->value[k][i] = o->mark[k] > JUDGE_MAYBE ? o->mark[k] : JUDGE_NEVER;
    }
    judge_narrow(a, 0, 0.0f, o);
    a->opened = 1;
}

// The guess for a word whose neighbours before it may still change.
static void judge_guess(judged_word * a, const judged_place * o) {
    int way = 0, mark = 0;
    for (int i = 1; i < a->n_ways; ++i) {
        if (o->way[i] > o->way[way]) way = i;
    }
    for (int k = 1; k < JUDGE_MARKS; ++k) {
        if (o->mark[k] > (mark ? o->mark[mark] : o->way[way])) mark = k;
    }
    if (mark && mark == a->mark) {  // what stands behind it was seen as well
        way = 0;
        for (int i = 1; i < a->n_ways; ++i) {
            if (o[1].way[i] > o[1].way[way]) way = i;
        }
    }
    a->chosen = way;
    a->mark   = mark;
}

static void judge_best(const judged_word * a, int * mark, int * way) {
    int found = 0;
    for (int k = 0; k < JUDGE_MARKS; ++k) {
        for (int i = 0; i < a->n_ways; ++i) {
            if (a->value[k][i] <= JUDGE_NEVER) continue;
            if (found && a->value[k][i] <= a->value[*mark][*way]) continue;
            *mark = k;
            *way  = i;
            found = 1;
        }
    }
}

static int judge_sentence(judge * j, ore_scribe_opinion * out) {
    const ore_scribe_model * m = j->s->m;
    out->n_words = -1;
    out->end     = JUDGE_NEVER;
    if (out->written && out->room) out->written[0] = 0;
    judged_word * words = (judged_word *) malloc(JUDGE_WORDS * sizeof(*words));
    const int     room  = m->longest - 2;
    int *         line  = (int *) malloc((size_t) m->longest * sizeof(int));
    const judged_word ** next = (const judged_word **) malloc((size_t) m->longest * sizeof(*next));
    judged_place * seen = (judged_place *) malloc((size_t) m->longest * sizeof(*seen));
    int            rc   = words && line && next && seen;
    int            last_mark = 0, tried_mark = 0;
    int            n    = rc ? judge_words(m, out->sentence ? out->sentence : "", words, JUDGE_WORDS, &last_mark) : 0;
    if (!rc) j->s->oom = 1;
    for (int i = 0; i < n; ++i) {
        if (words[i].n_ways == 0 || j->mark[words[i].mark] < 0) words[i].mark = 0;
    }
    if (j->mark[last_mark] < 0) last_mark = 0;
    // pieces that stay, and the last of them, behind which the next word stands
    int   stays = m->n_prompt, last = j->s->pieces[m->n_prompt], done = 0;
    float end_plain = JUDGE_NEVER;
    if (n < 0 || n > out->most) rc = 2;
    while (rc == 1) {
        int k = 0;
        line[k++] = last;
        for (int i = done; i < n; ++i) {
            judged_word * a = words + i;
            next[k - 1]     = a;
            if (a->n_ways == 0) continue;
            if (a->mark) {
                line[k] = j->mark[a->mark];
                next[k++] = a;
            }
            for (int c = 0; c < a->n[a->chosen]; ++c, ++k) {
                if (stays + k >= room) { rc = 2; break; }
                line[k] = a->piece[a->chosen][c];
                next[k] = NULL;
            }
            if (rc != 1) break;
        }
        if (rc != 1 || stays + k + 1 >= room) { rc = 2; break; }
        next[k - 1] = NULL;
        if (last_mark) {
            line[k] = j->mark[last_mark];
            next[k++] = NULL;
        }
        rc = judge_take(j, line, k, stays, next, seen);
        if (rc != 1) break;
        int at = 0, fits = 1;
        for (int i = done; i < n; ++i) {
            judged_word * a = words + i;
            if (a->n_ways == 0) {
                if (fits) { out->chances[i] = JUDGE_NEVER; done = i + 1; }
                continue;
            }
            const judged_place * before = seen + at;
            const int            len    = (a->mark ? 1 : 0) + a->n[a->chosen];
            if (!fits) {
                judge_guess(a, before);
                at += len;  // by the line as it went in
                continue;
            }
            const int mark = a->mark, way = a->chosen;
            if (!a->opened) judge_open(a, before);
            float value = 0.0f;
            for (int c = 0; c < len; ++c) value += seen[at + c].next;
            if (mark) judge_narrow(a, mark, before->mark[mark], seen + at + 1);
            a->value[mark][way] = value;
            a->known[mark][way] = 1;
            int best_mark = mark, best_way = way;
            judge_best(a, &best_mark, &best_way);
            // A way that could only be a little better isn't worth another round.
            if (a->value[best_mark][best_way] - (a->known[best_mark][best_way] ? 0.0f : JUDGE_WORTH) <= value) {
                out->chances[i] = value;
                at   += len;
                stays += len;
                last  = line[at];
                done  = i + 1;
                continue;
            }
            a->mark   = best_mark;
            a->chosen = best_way;
            fits      = 0;
            at       += len;
        }
        if (!fits || done < n) continue;
        // The end, with a mark before it or without.
        const judged_place * before = seen + at;
        if (!tried_mark) {
            tried_mark = 1;
            end_plain  = before->end;
            int best = 0;
            for (int i = 2; i < JUDGE_MARKS; ++i) {  // no sentence ends with a comma
                if (before->mark[i] > JUDGE_MAYBE && (!best || before->mark[i] > before->mark[best])) best = i;
            }
            if (best && best != last_mark) {
                last_mark = best;
                continue;
            }
            if (!best) last_mark = 0;
        }
        out->end = end_plain;
        if (last_mark) {
            const float with = before->mark[last_mark] + seen[at + 1].end, top = ORE_MAX(with, end_plain);
            out->end = top + (float) log(exp((double) (with - top)) + exp((double) (end_plain - top)));
            if (with < end_plain) last_mark = 0;
        }
        break;
    }
    if (rc == 1) {
        out->n_words = n;
        size_t to = 0;
        for (int i = 0; i < n && out->written; ++i) {
            const judged_word * a = words + i;
            const char *        t = a->n_ways ? a->way[a->chosen] : "";
            const int           k = snprintf(out->written + to, out->room - to, "%s%s%s", judge_marks[a->mark], to ? " " : "", t);
            if (k < 0 || (size_t) k >= out->room - to) { out->written[to] = 0; break; }
            to += (size_t) k;
        }
        if (out->written && to + 2 <= out->room) snprintf(out->written + to, out->room - to, "%s", judge_marks[last_mark]);
    }
    free(words);
    free(line);
    free(next);
    free(seen);
    return rc == 2 ? 1 : rc;
}

ore_status ore_scribe_judge(ore_scribe * s, const char * language, ore_scribe_opinion * opinions, int n) {
    if (!s || n < 0 || (n > 0 && !opinions)) return ORE_ERR_INVALID;
    const ore_scribe_model * m      = s->m;
    const int                spoken = language_piece(m, language);
    if (spoken < 0 || s->frames <= 0 || !s->sound) return ORE_ERR_INVALID;
    const double begun = ore_now_ms();
    writing      w;
    judge        j;
    memset(&j, 0, sizeof(j));
    j.s = s;
    for (int i = 1; i < JUDGE_MARKS; ++i) {
        const char text[3] = { 'a', judge_marks[i][0], 0 };
        int        pieces[4];
        j.mark[i] = judge_split(m, text, pieces, 3) == 2 ? pieces[1] : -1;
    }
    write_prompt(s, s->pieces, spoken);
    s->last_scores = NULL;
    int rc = -1;
#if ORE_SCRIBE_METAL
    if (s->timings.graphics && ore_scribe_uses_gpu(s) && ore_scribe_metal_can_dec(s->metal)) {
        rc = judge_take(&j, s->pieces, m->n_prompt, 0, NULL, NULL);
        for (int i = 0; i < n && rc == 1; ++i) rc = judge_sentence(&j, opinions + i);
        if (rc < 0) {
            ++s->metal_failures;
            if (!keep_sound_for_cpu(s, s->frames)) rc = 0;
        }
    }
#endif
    if (rc < 0) {
        j.w = &w;
        rc  = make_room_to_write(s, s->sound, s->frames, &w, &j.scores) &&
             judge_take(&j, s->pieces, m->n_prompt, 0, NULL, NULL) == 1;
        for (int i = 0; i < n && rc == 1; ++i) rc = judge_sentence(&j, opinions + i);
    }
    s->timings.judge_ms     = ore_now_ms() - begun;
    s->timings.judge_rounds = j.rounds;
    return rc == 1 ? ORE_OK : s->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
}

// ---- a session -------------------------------------------------------------------

ore_scribe * ore_scribe_open_kernels(const ore_scribe_model * m, int threads, const char * kernels) {
    if (!m) return NULL;
    const ore_kernels * k = kernels ? ore_kernels_named(kernels) : ore_kernels_pick();
    ore_scribe *        s = k ? (ore_scribe *) calloc(1, sizeof(*s)) : NULL;
    if (!s) return NULL;
    s->m    = m;
    s->k    = k;
    s->pool = ore_pool_new(ORE_MIN(threads, ORE_MAX_THREADS));
    if (!s->pool) {
        free(s);
        return NULL;
    }
    s->threads     = ore_pool_threads(s->pool);
    s->gpu_enabled = 1;
    s->patience_ms = 3000.0;
    return s;
}

ore_scribe * ore_scribe_open(const ore_scribe_model * m, int threads) {
    ore_scribe * s = ore_scribe_open_kernels(m, threads, NULL);
#if ORE_SCRIBE_METAL
    // The shaders are compiled here, not in the first reading.
    if (s) s->metal = ore_scribe_metal_open(m);
#endif
    return s;
}

void ore_scribe_trim(ore_scribe * s) {
    if (!s) return;
    for (int i = 0; i < SB_COUNT; ++i) {
        ore_free(s->buf[i].p);
        memset(&s->buf[i], 0, sizeof(s->buf[i]));
    }
    for (int t = 0; t < ORE_MAX_THREADS; ++t) {
        scribe_thread * ts = &s->ts[t];
        ore_free(ts->f.p);
        ore_free(ts->tmp.p);
        ore_free(ts->tmp2.p);
        ore_free(ts->tmp3.p);
        ore_free(ts->tmp4.p);
        ore_free(ts->packed.p);
        ore_free(ts->scores.p);
        ore_free(ts->rows);
        memset(ts, 0, sizeof(*ts));
    }
    ore_qact_free(&s->q8k);
    ore_qact_free(&s->q80);
    ore_lock_trim(&s->lock);
    ore_mouth_state_trim(&s->mouth_state);
    for (int sl = 0; sl < ORE_SCRIBE_AHEAD_SLOTS; ++sl) {
        ore_scribe_ahead_slot * a = &s->ahead[sl];
        ore_mel_stream_free(&a->mel_stream);
        ore_free(a->pcm.p);
        ore_free(a->fddt.p);
        ore_free(a->mouth_f.p);
        free(a->mouth_seen);
        ore_free(a->mouth_a.p);
        free(a->mouth_face);
        ore_free(a->cpu_k.p);
        ore_free(a->cpu_v.p);
        ore_free(a->cpu_cin.p);
        ore_free(a->cpu_sound.p);
        ore_free(a->fin_sound_cpu.p);
        free(a->fin_text);
        memset(a, 0, sizeof(*a));
    }
    s->sound       = NULL;
    s->last_scores = NULL;
    s->frames      = 0;
#if ORE_SCRIBE_METAL
    ore_scribe_metal_trim(s->metal);
#endif
}

void ore_scribe_close(ore_scribe * s) {
    if (!s) return;
    ore_scribe_trim(s);
#if ORE_SCRIBE_METAL
    ore_scribe_metal_close(s->metal);
#endif
    ore_mouth_state_free(&s->mouth_state);
    ore_mouth_close(s->mouth);
    ore_lock_free(&s->lock);
    ore_pool_free(s->pool);
    free(s->text);
    free(s);
}

ore_status ore_scribe_set_speaker_cond(ore_scribe * s, const float * emb256, const float * fddt_4xT, int T) {
    if (!s) return ORE_ERR_INVALID;
    return ore_lock_set_cond(&s->lock, emb256, fddt_4xT, T, 1, 1);
}

ore_status ore_scribe_warm_lock(ore_scribe * s, const float * owner_emb) {
    if (!s || !owner_emb) return ORE_ERR_INVALID;
    double norm2 = 0.0;
    for (int i = 0; i < SPK_DIM; ++i) {
        if (!isfinite(owner_emb[i])) return ORE_ERR_INVALID;
        norm2 += (double) owner_emb[i] * (double) owner_emb[i];
    }
    if (!isfinite(norm2) || norm2 <= 1e-12) return ORE_ERR_INVALID;
    if (!s->m->lock) return ORE_OK;
    const float inv = (float) (1.0 / sqrt(norm2));
    for (int i = 0; i < SPK_DIM; ++i) s->lock.owner_emb[i] = owner_emb[i] * inv;
    s->lock.has_owner = 1;
    s->lock.fddt_T    = 1;
    if (!ore_lock_ensure_folded(s->m->lock, s->m->lock_gen, &s->lock, s->pool)) {
        s->lock.has_owner = 0;
        s->lock.fddt_T    = 0;
        memset(s->lock.owner_emb, 0, sizeof(s->lock.owner_emb));
        return ORE_ERR_MEMORY;
    }
#if ORE_SCRIBE_METAL
    if (ore_scribe_uses_gpu(s)) (void) ore_scribe_metal_warm_lock(s);
#endif
    s->lock.has_owner = 0;
    s->lock.fddt_T    = 0;
    memset(s->lock.owner_emb, 0, sizeof(s->lock.owner_emb));
    return ORE_OK;
}

static void scribe_fill_mouth_spec(const ore_scribe * s, const uint8_t * expected_eyes_sha256,
                                   ore_mouth_model_spec * spec) {
    memset(spec, 0, sizeof(*spec));
    spec->g                    = s->m->g;
    spec->lock                 = s->m->lock;
    spec->n_layers             = s->m->n_layers;
    spec->width                = s->m->width;
    spec->end_width            = s->m->w_width;
    spec->expected_eyes_sha256 = expected_eyes_sha256;
}

ore_status ore_scribe_open_mouth_ex(ore_scribe * s, const char * path,
                                    const uint8_t * expected_eyes_sha256, const char ** error) {
    if (!s) {
        if (error) *error = "invalid scribe session";
        return ORE_ERR_INVALID;
    }
    if (!path) {
        ore_mouth_close(s->mouth);
        s->mouth = NULL;
        ++s->mouth_gen;
        s->mouth_state.computed = 0;
        if (error) *error = NULL;
        return ORE_OK;
    }
    ore_mouth_model_spec spec;
    scribe_fill_mouth_spec(s, expected_eyes_sha256, &spec);
    ore_scribe_mouth * mo = ore_mouth_open_file(path, &spec, error);
    if (!mo) return ORE_ERR_INVALID;
    ore_mouth_close(s->mouth);
    s->mouth = mo;
    ++s->mouth_gen;
    s->mouth_state.computed = 0;
    if (error) *error = NULL;
    return ORE_OK;
}

ore_status ore_scribe_open_mouth(ore_scribe * s, const char * path) {
    return ore_scribe_open_mouth_ex(s, path, NULL, NULL);
}

ore_status ore_scribe_open_mouth_memory(ore_scribe * s, const void * bytes, size_t size,
                                        const uint8_t * expected_eyes_sha256, const char ** error) {
    if (!s) {
        if (error) *error = "invalid scribe session";
        return ORE_ERR_INVALID;
    }
    if (!bytes && size == 0u) {
        ore_mouth_close(s->mouth);
        s->mouth = NULL;
        ++s->mouth_gen;
        s->mouth_state.computed = 0;
        if (error) *error = NULL;
        return ORE_OK;
    }
    ore_mouth_model_spec spec;
    scribe_fill_mouth_spec(s, expected_eyes_sha256, &spec);
    ore_scribe_mouth * mo = ore_mouth_open_memory(bytes, size, &spec, error);
    if (!mo) return ORE_ERR_INVALID;
    ore_mouth_close(s->mouth);
    s->mouth = mo;
    ++s->mouth_gen;
    s->mouth_state.computed = 0;
    if (error) *error = NULL;
    return ORE_OK;
}

int ore_scribe_has_mouth(const ore_scribe * s) { return (s && s->mouth != NULL) ? 1 : 0; }

int ore_scribe_mouth_dim(const ore_scribe * s) {
    if (!s || !s->mouth) return 0;
    return s->mouth->sees_dim > 0 ? s->mouth->sees_dim : s->mouth->mouth_dim;
}

int ore_scribe_mouth_eyes_sha256(const ore_scribe * s, uint8_t out32[32]) {
    if (!s || !s->mouth || !out32) return 0;
    memcpy(out32, s->mouth->eyes_sha256, 32u);
    return 1;
}

ore_status ore_scribe_set_mouth(ore_scribe * s, const float * rows, const uint8_t * seen, int P) {
    if (!s) return ORE_ERR_INVALID;
    // The reader lives across takes. Turning the input off must also drop
    // the copied spatial rows, face masks and fitted mouth buffers.
    if (P == 0 && (s->mouth_state.f_in.p || s->mouth_state.seen)) {
        ore_mouth_state_free(&s->mouth_state);
#if ORE_SCRIBE_METAL
        ore_scribe_metal_clear_mouth(s->metal);
#endif
    }
    const int d = s->mouth ? s->mouth->mouth_dim : 256;
    if (!s->mouth || s->mouth->sees_dim == 0 || P <= 0 || !rows || !seen) {
        return ore_mouth_set_input(&s->mouth_state, rows, seen, P, d);
    }
    float * f = (float *) ore_alloc((size_t) P * (size_t) d * sizeof(float));
    if (!f) return ORE_ERR_MEMORY;
    ore_mouth_look(s->mouth, rows, seen, P, f);
    const ore_status rc = ore_mouth_set_input(&s->mouth_state, f, seen, P, d);
    ore_free(f);
    return rc;
}

void ore_scribe_set_mouth_offset(ore_scribe * s, int sample_offset) {
    if (s) ore_mouth_set_offset(&s->mouth_state, sample_offset);
}

void ore_scribe_set_abort(ore_scribe * s, int (*callback)(void * user), void * user) {
    if (!s) return;
    s->abort_fn   = callback;
    s->abort_user = user;
}

void ore_scribe_set_active_threads(ore_scribe * s, int threads) {
    if (s && s->pool) ore_pool_set_active_threads(s->pool, threads);
}

void ore_scribe_set_gpu_enabled(ore_scribe * s, int enabled) {
    if (s) s->gpu_enabled = enabled != 0;
}

int ore_scribe_uses_gpu(const ore_scribe * s) { return s && s->metal && s->gpu_enabled; }

static int run_encoder(ore_scribe * s, const float * flat, int T) {
#if ORE_SCRIBE_METAL
    // After an error its queue may refuse all that follows, so the next reading has
    // a new one. A chip that has failed three times in a row is left alone.
    enum { ENOUGH = 3 };
    if (!s->metal && s->gpu_enabled && s->metal_failures > 0 && s->metal_failures < ENOUGH) {
        s->metal = ore_scribe_metal_open(s->m);
    }
    if (ore_scribe_uses_gpu(s)) {
        const int rc        = ore_scribe_metal_encode(s, flat, T, &s->sound);
        s->timings.graphics = rc > 0;
        if (rc > 0) s->metal_failures = 0;
        if (rc >= 0) return rc;
        if (s->oom) return 0;
        ++s->metal_failures;
        ore_scribe_metal_close(s->metal);
        s->metal = NULL;
        if (ore_scribe_stopped(s)) return 0;
    }
#endif
    return encode(s, flat, T, &s->sound);
}

// The reading before is gone, whatever becomes of this one.
static void begin_reading(ore_scribe * s) {
    s->oom            = 0;
    s->hit_limit      = 0;
    s->text_len       = 0;
    s->sound          = NULL;
    s->last_scores    = NULL;
    s->frames         = 0;
    s->n_piece_frames = 0;
    scribe_clear_uncertainty(s);
    if (s->text) s->text[0] = 0;
    memset(&s->timings, 0, sizeof(s->timings));
}

// `spoken` is the language's piece for the decoder, or -1 to stop behind the encoder.
static ore_status read_clip(ore_scribe * s, const float * samples, int n_samples, const float * ext_mel,
                            int ext_frames, int spoken) {
    begin_reading(s);
    if (n_samples < 0 || n_samples > SCRIBE_MAX_SAMPLES || (!ext_mel && !samples && n_samples > 0)) return ORE_ERR_INVALID;
    if (ore_scribe_stopped(s)) return ORE_ERR_ABORTED;
    if (n_samples / SCRIBE_HOP < 2) return ORE_OK;

    const double  t0     = ore_now_ms();
    const int     frames = ext_mel ? ext_frames : ore_mel_frames(&s->m->mel, n_samples);
    const float * mel    = ext_mel;
    if (!mel) {
        float * mbuf = need(s, &s->buf[SB_MEL], (size_t) SCRIBE_MELS * (size_t) frames);
        if (s->oom) return ORE_ERR_MEMORY;
        if (!ore_mel_compute_pool(&s->m->mel, samples, n_samples, mbuf, s->pool)) {
            s->oom = 1;
            return ORE_ERR_MEMORY;
        }
        mel = mbuf;
    }

    int T = 0, ok = 0, gpu_done = 0;
#if ORE_SCRIBE_METAL
    enum { ENOUGH = 3 };
    if (!s->metal && s->gpu_enabled && s->metal_failures > 0 && s->metal_failures < ENOUGH) {
        s->metal = ore_scribe_metal_open(s->m);
    }
    if (ore_scribe_uses_gpu(s) && ore_scribe_metal_can_sub(s->metal)) {
        const double t1     = ore_now_ms();
        s->timings.sound_ms = t1 - t0;
        const int rc        = ore_scribe_metal_encode_mel(s, mel, frames, n_samples, &T, &s->sound);
        s->timings.graphics = rc > 0;
        if (rc > 0) {
            s->metal_failures     = 0;
            s->frames             = T;
            s->timings.encoder_ms = ore_now_ms() - t1;
            ok                    = 1;
            gpu_done              = 1;
        } else if (rc == 0) {
            return ORE_ERR_ABORTED;
        } else if (s->oom) {
            return ORE_ERR_MEMORY;
        } else {
            ++s->metal_failures;
            ore_scribe_metal_close(s->metal);
            s->metal = NULL;
            if (ore_scribe_stopped(s)) return ORE_ERR_ABORTED;
        }
    }
#endif
    if (!gpu_done) {
        float * flat        = NULL;
        T                   = front_end_from_mel(s, mel, frames, n_samples, &flat);
        const double t1     = ore_now_ms();
        s->timings.sound_ms = t1 - t0;
        if (s->oom) return ORE_ERR_MEMORY;
        if (T == 0) return ORE_OK;
        ok                    = run_encoder(s, flat, T);
        s->frames             = ok ? T : 0;
        s->timings.encoder_ms = ore_now_ms() - t1;
    }
    if (ok && T > 0 && spoken >= 0) {
        const double t2     = ore_now_ms();
        ok                  = write_words(s, s->sound, T, spoken);
        s->timings.words_ms = ore_now_ms() - t2;
    }
    if (ok) return ORE_OK;
    s->text_len = 0;
    if (s->text) s->text[0] = 0;
    scribe_clear_uncertainty(s);
    return s->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
}

static ore_status run_clip(ore_scribe * s, const float * samples, int n_samples, const float * mel, int n_frames,
                           const char * language) {
    const int  spoken = language_piece(s->m, language);
    ore_status done   = ORE_ERR_INVALID;
    if (spoken < 0) begin_reading(s);
    else done = read_clip(s, samples, n_samples, mel, n_frames, spoken);
    s->n_guess    = 0;
    s->must_speak = 0;
    return done;
}

ore_status ore_scribe_run(ore_scribe * s, const float * samples, int n_samples, const char * language) {
    return s ? run_clip(s, samples, n_samples, NULL, 0, language) : ORE_ERR_INVALID;
}

ore_status ore_scribe_run_mel(ore_scribe * s, const float * mel, int n_mels, int n_frames, int n_samples,
                              const char * language) {
    if (!s || !mel || n_mels != SCRIBE_MELS || n_frames < ore_mel_frames(&s->m->mel, n_samples)) {
        if (s) {
            s->n_guess    = 0;
            s->must_speak = 0;
        }
        return ORE_ERR_INVALID;
    }
    return run_clip(s, NULL, n_samples, mel, n_frames, language);
}

static void scribe_clear_lock_keep_fold(ore_scribe * s) {
    s->lock.has_owner = 0;
    s->lock.fddt_T    = 0;
    memset(s->lock.owner_emb, 0, sizeof(s->lock.owner_emb));
}

// `spoken` as in read_clip.
static ore_status read_locked(ore_scribe * s, ore_speaker * speaker, const float * samples, int n_samples,
                              const float * owner_emb, const float * protos, const float * handicaps, int n_protos,
                              int spoken) {
    begin_reading(s);

    ore_status ret = ORE_OK;
    if (n_samples < 0 || n_samples > SCRIBE_MAX_SAMPLES || (n_samples > 0 && !samples) ||
        n_protos < 0 || n_protos > ORE_SPEAKER_MAX_PROTOS || (n_protos > 0 && !protos)) {
        ret = ORE_ERR_INVALID;
        goto out;
    }
    if (ore_scribe_stopped(s)) {
        ret = ORE_ERR_ABORTED;
        goto out;
    }

    // Resolve Lock configuration: single owner_emb, multi-mark protos, or Lock OFF.
    const float * eff_owner  = owner_emb ? owner_emb : (n_protos > 0 ? protos : NULL);
    const float * eff_protos = (n_protos > 0) ? protos : (owner_emb ? owner_emb : NULL);
    const int     eff_np     = (n_protos > 0) ? n_protos : (owner_emb ? 1 : 0);
    float         norm_owner[SPK_DIM];
    int           use_lock = 0;
    if (eff_owner && speaker && s->m->lock) {
        double norm2 = 0.0;
        for (int i = 0; i < SPK_DIM; ++i) {
            if (!isfinite(eff_owner[i])) {
                ret = ORE_ERR_INVALID;
                goto out;
            }
            norm2 += (double) eff_owner[i] * (double) eff_owner[i];
        }
        if (!isfinite(norm2)) {
            ret = ORE_ERR_INVALID;
            goto out;
        }
        if (norm2 > 1e-12) {
            const float inv = (float) (1.0 / sqrt(norm2));
            for (int i = 0; i < SPK_DIM; ++i) norm_owner[i] = eff_owner[i] * inv;
            use_lock = 1;
        }
    }

    if (n_samples / SCRIBE_HOP < 2) {
        scribe_clear_lock_keep_fold(s);
        goto out;
    }

    float norm_protos[ORE_SPEAKER_MAX_PROTOS][SPK_DIM];
    float norm_hc[ORE_SPEAKER_MAX_PROTOS];
    int   nonzero = 0;
    (void) nonzero;
    if (use_lock) {
        if (!ore_speaker_normalize_marks(eff_protos, handicaps, eff_np, norm_protos, norm_hc)) {
            ret = ORE_ERR_INVALID;
            goto out;
        }
        for (int i = 0; i < n_samples; ++i) {
            const float v = samples[i];
            if (!isfinite(v) || fabsf(v) > 10.0f) {
                ret = ORE_ERR_INVALID;
                goto out;
            }
            if (v != 0.0f) nonzero = 1;
        }
    }

#if ORE_SCRIBE_METAL
    // Fast single-command-buffer fused Metal path:
    //   WeSpeaker (if Lock ON & active) -> GPU plain FDDT -> GPU 128-bin mel ->
    //   Subsampling -> 48-layer Conformer (with Lock) -> Cross-KV -> 1st Decoder Pass.
    enum { ENOUGH = 3 };
    if (!s->metal && s->gpu_enabled && s->metal_failures > 0 && s->metal_failures < ENOUGH) {
        s->metal = ore_scribe_metal_open(s->m);
    }
    const int can_fuse_spk = !use_lock || (speaker->gpu_enabled && n_samples <= ORE_SPEAKER_MAX_SAMPLES);
    if (can_fuse_spk && ore_scribe_uses_gpu(s) && ore_scribe_metal_can_sub(s->metal)) {
        const double t0 = ore_now_ms();
        int spk_frames = 0, spk_t_out = 0;
        if (use_lock) {
            if (n_samples >= ORE_SPEAKER_MIN_SAMPLES) {
                spk_frames = (n_samples - 400) / 160 + 1;
                if (spk_frames < 16) spk_frames = 16;
                spk_t_out = (spk_frames + 7) / 8;
            } else if (n_samples >= 400) {
                spk_frames = (n_samples - 400) / 160 + 1;
                spk_t_out  = (spk_frames + 7) / 8;
            } else {
                spk_t_out = (n_samples + ORE_SPEAKER_STEP_SAMPLES - 1) / ORE_SPEAKER_STEP_SAMPLES;
            }
        }
        const int run_spk = (use_lock && nonzero && n_samples >= ORE_SPEAKER_MIN_SAMPLES);
        float *   rel_e   = NULL;
        float *   vf      = NULL;
        if (run_spk) {
            rel_e = (float *) malloc((size_t) spk_t_out * 2u * sizeof(float));
            if (!rel_e) {
                ret = ORE_ERR_MEMORY;
                goto out;
            }
            vf = rel_e + spk_t_out;
            if (!ore_speaker_plain_step_stats(samples, n_samples, spk_t_out, rel_e, vf)) {
                free(rel_e);
                ret = ORE_ERR_MEMORY;
                goto out;
            }
        }
        if (use_lock) {
            memcpy(s->lock.owner_emb, norm_owner, sizeof(s->lock.owner_emb));
            s->lock.fddt_T    = spk_t_out;
            s->lock.has_owner = 1;
            ore_free(s->lock.fddt.p);
            memset(&s->lock.fddt, 0, sizeof(s->lock.fddt));
        } else {
            scribe_clear_lock_keep_fold(s);
        }

        // Pre-build round-0 decoder pieces (prompt + up to 122 speculative guess tokens).
        const int L     = n_samples / SCRIBE_HOP;
        const int T1    = (L + 1) / 2;
        const int T2    = (T1 + 1) / 2;
        const int T_est = (T2 + 1) / 2;
        const int most  = ORE_MIN(s->m->longest, s->m->n_prompt + 33 + (int) ((size_t) T_est * 16 * 8 / 100));
        const int first = s->m->n_prompt;
        const int room  = ORE_MIN(SCRIBE_GPU_AT_ONCE, most);
        int       first_n = 0;
        if (spoken >= 0) {
            first_n = first + 1;
            write_prompt(s, s->pieces, spoken);
            for (int g = 0; first_n < room && g < s->n_guess; ++g) s->pieces[first_n++] = s->guess[g];
        }

        int           T = 0;
        int           first_argmax[SCRIBE_GPU_AT_ONCE];
        const float * first_scores = NULL;
        const int     rc = ore_scribe_metal_encode_locked_first(
            s, run_spk ? speaker : NULL, samples, n_samples,
            run_spk ? &norm_protos[0][0] : NULL, run_spk ? norm_hc : NULL, run_spk ? eff_np : 0,
            rel_e, vf, run_spk ? spk_frames : 0, run_spk ? spk_t_out : 0,
            s->pieces, first_n, first, &T, &s->sound, first_argmax, &first_scores);
        free(rel_e);
        scribe_clear_lock_keep_fold(s);

        if (rc > 0) {
            const double t1       = ore_now_ms();
            s->metal_failures     = 0;
            s->timings.graphics   = 1;
            s->timings.encoder_ms = t1 - t0;
            s->frames             = T;
            if (T > 0 && spoken >= 0) {
                const int wrc       = write_words_gpu(s, T, spoken, first_n, first_argmax, first_scores);
                s->timings.words_ms = ore_now_ms() - t1;
                if (wrc > 0) {
                    ret = ORE_OK;
                    goto out;
                }
                if (wrc == 0) {
                    s->text_len = 0;
                    if (s->text) s->text[0] = 0;
                    scribe_clear_uncertainty(s);
                    ret = s->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
                    goto out;
                }
                // GPU decode follow-up failed: fall back cleanly to CPU decoder on s->sound.
                ++s->metal_failures;
                const int saved = keep_sound_for_cpu(s, T);
                s->text_len       = 0;
                s->timings.rounds = 0;
                s->timings.pieces = 0;
                scribe_clear_uncertainty(s);
                if (s->text) s->text[0] = 0;
                if (!saved || ore_scribe_stopped(s)) {
                    ret = saved ? ORE_ERR_ABORTED : ORE_ERR_MEMORY;
                    goto out;
                }
                const double t2     = ore_now_ms();
                const int    ok     = write_words(s, s->sound, T, spoken);
                s->timings.words_ms = ore_now_ms() - t2;
                ret                 = ok ? ORE_OK : (s->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED);
                if (!ok) {
                    s->text_len = 0;
                    if (s->text) s->text[0] = 0;
                    scribe_clear_uncertainty(s);
                }
                goto out;
            }
            ret = ORE_OK;
            goto out;
        }
        if (rc == 0) {
            ret = ORE_ERR_ABORTED;
            goto out;
        }
        if (s->oom) {
            ret = ORE_ERR_MEMORY;
            goto out;
        }
        ++s->metal_failures;
        ore_scribe_metal_close(s->metal);
        s->metal = NULL;
        if (ore_scribe_stopped(s)) {
            ret = ORE_ERR_ABORTED;
            goto out;
        }
    }
#endif

    // General fallback (CPU backend, > 25 s multi-piece WeSpeaker, or Metal fallback):
    // plain FDDT (no find_parts/count_voices) -> ore_scribe_set_speaker_cond -> read_clip.
    if (use_lock) {
        const int max_steps = (n_samples + ORE_SPEAKER_STEP_SAMPLES - 1) / ORE_SPEAKER_STEP_SAMPLES + 4;
        float *   fddt      = (float *) malloc((size_t) max_steps * ORE_SPEAKER_FDDT_DIM * sizeof(float));
        if (!fddt) {
            ret = ORE_ERR_MEMORY;
            goto out;
        }
        int              n_steps = 0;
        const ore_status fst     = ore_speaker_build_fddt_plain(
            speaker, samples, n_samples, eff_protos, handicaps, eff_np,
            fddt, max_steps, &n_steps, NULL, s->abort_fn, s->abort_user);
        if (fst != ORE_OK) {
            free(fddt);
            ret = fst;
            goto out;
        }
        const ore_status cst = ore_scribe_set_speaker_cond(s, norm_owner, fddt, n_steps);
        free(fddt);
        if (cst != ORE_OK) {
            ret = cst;
            goto out;
        }
    } else {
        scribe_clear_lock_keep_fold(s);
    }
    ret = read_clip(s, samples, n_samples, NULL, 0, spoken);
    scribe_clear_lock_keep_fold(s);

out:
    if (spoken >= 0 || ret != ORE_OK) {
        s->n_guess    = 0;
        s->must_speak = 0;
    }
    return ret;
}

ore_status ore_scribe_run_locked(ore_scribe * s, ore_speaker * speaker, const float * samples, int n_samples,
                                 const float * owner_emb, const float * protos, const float * handicaps, int n_protos,
                                 const char * language) {
    if (!s) return ORE_ERR_INVALID;
    const int spoken = language_piece(s->m, language);
    if (spoken < 0) {
        begin_reading(s);
        s->n_guess    = 0;
        s->must_speak = 0;
        return ORE_ERR_INVALID;
    }
    return read_locked(s, speaker, samples, n_samples, owner_emb, protos, handicaps, n_protos, spoken);
}

ore_status ore_scribe_encode_locked(ore_scribe * s, ore_speaker * speaker, const float * samples, int n_samples,
                                    const float * owner_emb, const float * protos, const float * handicaps,
                                    int n_protos) {
    return s ? read_locked(s, speaker, samples, n_samples, owner_emb, protos, handicaps, n_protos, -1) : ORE_ERR_INVALID;
}

ore_status ore_scribe_encode_mel(ore_scribe * s, const float * mel, int n_mels, int n_frames, int n_samples) {
    if (!s || !mel || n_mels != SCRIBE_MELS || n_frames < 3 || n_samples < 0 || n_samples > SCRIBE_MAX_SAMPLES) {
        return ORE_ERR_INVALID;
    }
    begin_reading(s);
    if (ore_scribe_stopped(s)) return ORE_ERR_ABORTED;
    if (n_samples / SCRIBE_HOP < 2) return ORE_OK;
    const double t0 = ore_now_ms();
    int T = 0, ok = 0, gpu_done = 0;
#if ORE_SCRIBE_METAL
    enum { ENOUGH = 3 };
    if (!s->metal && s->gpu_enabled && s->metal_failures > 0 && s->metal_failures < ENOUGH) {
        s->metal = ore_scribe_metal_open(s->m);
    }
    if (ore_scribe_uses_gpu(s) && ore_scribe_metal_can_sub(s->metal)) {
        const int rc        = ore_scribe_metal_encode_mel(s, mel, n_frames, n_samples, &T, &s->sound);
        s->timings.graphics = rc > 0;
        if (rc > 0) {
            s->metal_failures     = 0;
            s->frames             = T;
            s->timings.encoder_ms = ore_now_ms() - t0;
            ok                    = 1;
            gpu_done              = 1;
        } else if (rc == 0) {
            return ORE_ERR_ABORTED;
        } else if (s->oom) {
            return ORE_ERR_MEMORY;
        } else {
            ++s->metal_failures;
            ore_scribe_metal_close(s->metal);
            s->metal = NULL;
            if (ore_scribe_stopped(s)) return ORE_ERR_ABORTED;
        }
    }
#endif
    if (!gpu_done) {
        float * flat        = NULL;
        T                   = front_end_from_mel(s, mel, n_frames, n_samples, &flat);
        const double t1     = ore_now_ms();
        s->timings.sound_ms = t1 - t0;
        if (s->oom) return ORE_ERR_MEMORY;
        if (T == 0) return ORE_OK;
        ok                    = run_encoder(s, flat, T);
        s->frames             = ok ? T : 0;
        s->timings.encoder_ms = ore_now_ms() - t1;
    }
    return ok ? ORE_OK : (s->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED);
}

ore_status ore_scribe_encode(ore_scribe * s, const float * samples, int n_samples) {
    if (!s || n_samples < 0 || n_samples > SCRIBE_MAX_SAMPLES || (!samples && n_samples > 0)) return ORE_ERR_INVALID;
    s->oom      = 0;
    s->frames    = 0;
    s->hit_limit = 0;
    s->text_len  = 0;
    scribe_clear_uncertainty(s);
    if (s->text) s->text[0] = 0;
    if (n_samples / SCRIBE_HOP < 2) return ORE_OK;  // too short to hold a word, as in ore_scribe_run
    const int frames = ore_mel_frames(&s->m->mel, n_samples);
    float *   mel    = need(s, &s->buf[SB_MEL], (size_t) SCRIBE_MELS * (size_t) frames);
    if (s->oom || !ore_mel_compute_pool(&s->m->mel, samples, n_samples, mel, s->pool)) return ORE_ERR_MEMORY;
    return ore_scribe_encode_mel(s, mel, SCRIBE_MELS, frames, n_samples);
}

ore_status ore_scribe_decode(ore_scribe * s, const char * language) {
    if (!s) return ORE_ERR_INVALID;
    const int spoken = language_piece(s->m, language);
    if (spoken < 0) {
        s->n_guess    = 0;
        s->must_speak = 0;
        scribe_clear_uncertainty(s);
        return ORE_ERR_INVALID;
    }
    s->hit_limit   = 0;
    s->text_len    = 0;
    s->last_scores = NULL;
    scribe_clear_uncertainty(s);
    if (s->text) s->text[0] = 0;
    s->timings.pieces   = 0;
    s->timings.rounds   = 0;
    s->timings.words_ms = 0.0;
    if (s->frames <= 0) {
        s->n_guess    = 0;
        s->must_speak = 0;
        return ORE_OK;
    }
    const double t2     = ore_now_ms();
    const int    ok     = write_words(s, s->sound, s->frames, spoken);
    s->timings.words_ms = ore_now_ms() - t2;
    s->n_guess          = 0;
    s->must_speak       = 0;
    if (ok) return ORE_OK;
    s->text_len = 0;
    if (s->text) s->text[0] = 0;
    scribe_clear_uncertainty(s);
    return s->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
}

const char * ore_scribe_text(const ore_scribe * s) { return s && s->text ? s->text : ""; }

int ore_scribe_hit_limit(const ore_scribe * s) { return s && s->hit_limit; }

void ore_scribe_last_timings(const ore_scribe * s, ore_scribe_timings * out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    if (s) *out = s->timings;
}

// ---- incremental read-ahead encoder (2-slot compact Q8 + batched 2-way) --------

static int ahead_frames_of(int n_samples) {
    const int L = n_samples / SCRIBE_HOP;
    if (L < 2) return 0;
    const int T1 = (L + 1) / 2;
    const int T2 = (T1 + 1) / 2;
    return (T2 + 1) / 2;
}

static int ahead_is_all(float recompute_sec) {
    return !isfinite(recompute_sec) || recompute_sec < 0.0f || recompute_sec >= 35.0f;
}

static int ahead_resolve_lock(const ore_scribe * s, const float * owner_emb, const float * fddt_4xT, int fddt_T,
                              int * out_use_lock, float out_norm_owner[SPK_DIM]) {
    if (fddt_T < 0 || (fddt_T > 0 && !fddt_4xT)) return 0;
    *out_use_lock = 0;
    memset(out_norm_owner, 0, SPK_DIM * sizeof(float));
    if (!owner_emb) return 1;
    double norm2 = 0.0;
    for (int i = 0; i < SPK_DIM; ++i) {
        if (!isfinite(owner_emb[i])) return 0;
        norm2 += (double) owner_emb[i] * (double) owner_emb[i];
    }
    if (!isfinite(norm2)) return 0;
    if (norm2 <= 1e-12 || !s->m->lock) return 1;
    const float inv = (float) (1.0 / sqrt(norm2));
    for (int i = 0; i < SPK_DIM; ++i) out_norm_owner[i] = owner_emb[i] * inv;
    *out_use_lock = 1;
    return 1;
}

static int ahead_save_slot_text(ore_scribe_ahead_slot * sl, const char * txt, size_t len) {
    if (len + 1u > sl->fin_text_cap) {
        const size_t ncap = ORE_MAX(len + 1u, sl->fin_text_cap * 2u);
        char *       nb   = (char *) realloc(sl->fin_text, ncap);
        if (!nb) return 0;
        sl->fin_text     = nb;
        sl->fin_text_cap = ncap;
    }
    if (len > 0 && txt) memcpy(sl->fin_text, txt, len);
    sl->fin_text[len] = 0;
    return 1;
}

enum { SCRIBE_CPU_CIN_WIN = 128 };

// Grow CPU incremental cache buffers for `sl` while preserving [0 .. preserve_T).
// `cpu_cin` is kept as a fixed SCRIBE_CPU_CIN_WIN-row ring per layer (matching
// Metal) so 30 s+ read-ahead does not scale conv history linearly with clip length.
static int ensure_cpu_inc_cache(ore_scribe * s, ore_scribe_ahead_slot * sl, int T, int preserve_T) {
    const ore_scribe_model * m  = s->m;
    const size_t             a  = (size_t) m->heads * (size_t) m->head;
    const size_t             d  = (size_t) m->width;
    const size_t             ww = (size_t) m->w_width;
    const size_t             nl = (size_t) m->n_layers;
    if (sl->cpu_k.p && sl->cpu_v.p && sl->cpu_cin.p && sl->cpu_sound.p && T <= sl->cpu_cap) {
        return 1;
    }
    const int    new_cap = ORE_MAX(T + 32, ORE_MAX(sl->cpu_cap * 2, 128));
    const size_t n_kv    = nl * (size_t) new_cap * a;
    const size_t n_cin   = nl * (size_t) SCRIBE_CPU_CIN_WIN * d;
    const size_t n_snd   = (size_t) new_cap * ww;
    float *      nk      = (float *) ore_alloc(n_kv * sizeof(float));
    float *      nv      = (float *) ore_alloc(n_kv * sizeof(float));
    float *      nc      = sl->cpu_cin.p ? NULL : (float *) ore_alloc(n_cin * sizeof(float));
    float *      nsd     = (float *) ore_alloc(n_snd * sizeof(float));
    if (!nk || !nv || (!sl->cpu_cin.p && !nc) || !nsd) {
        ore_free(nk);
        ore_free(nv);
        ore_free(nc);
        ore_free(nsd);
        s->oom = 1;
        return 0;
    }
    if (preserve_T > 0 && sl->cpu_k.p && sl->fed_T > 0) {
        const int    cp_T    = ORE_MIN(preserve_T, sl->fed_T);
        const size_t old_cap = (size_t) sl->cpu_cap;
        for (size_t l = 0; l < nl; ++l) {
            memcpy(nk + l * (size_t) new_cap * a, sl->cpu_k.p + l * old_cap * a,
                   (size_t) cp_T * a * sizeof(float));
            memcpy(nv + l * (size_t) new_cap * a, sl->cpu_v.p + l * old_cap * a,
                   (size_t) cp_T * a * sizeof(float));
        }
        memcpy(nsd, sl->cpu_sound.p, (size_t) cp_T * ww * sizeof(float));
    }
    ore_free(sl->cpu_k.p);
    ore_free(sl->cpu_v.p);
    ore_free(sl->cpu_sound.p);
    sl->cpu_k.p       = nk;
    sl->cpu_k.cap     = n_kv;
    sl->cpu_v.p       = nv;
    sl->cpu_v.cap     = n_kv;
    if (nc) {
        sl->cpu_cin.p   = nc;
        sl->cpu_cin.cap = n_cin;
    }
    sl->cpu_sound.p   = nsd;
    sl->cpu_sound.cap = n_snd;
    sl->cpu_cap       = new_cap;
    return 1;
}

typedef struct {
    ore_scribe *  s;
    const float * q;      // [M][3 * a]
    const float * k_all;  // [T_total][a]
    const float * v_all;  // [T_total][a]
    float *       o;      // [M][a]
    int           M;
    int           T_total;
} inc_attend_job;

static void job_attend_inc_cpu(void * v, int begin, int end, int th) {
    inc_attend_job *         j     = (inc_attend_job *) v;
    const ore_scribe_model * m     = j->s->m;
    float *                  sc    = j->s->ts[th].scores.p;
    const int                hd    = m->head;
    const int                a     = hd * m->heads;
    const int                M     = j->M;
    const int                T_tot = j->T_total;
    const float              scale = 1.0f / sqrtf((float) hd);
    for (int h = begin; h < end; ++h) {
        for (int tq = 0; tq < M; ++tq) {
            const float * qh  = j->q + (size_t) tq * 3u * (size_t) a + (size_t) h * (size_t) hd;
            float         top = -1e30f;
            for (int tk = 0; tk < T_tot; ++tk) {
                const float * kh  = j->k_all + (size_t) tk * (size_t) a + (size_t) h * (size_t) hd;
                float         sum = 0.0f;
                for (int c = 0; c < hd; ++c) sum = ore_fmaf(kh[c], qh[c], sum);
                const float sv = sum * scale;
                sc[tk]         = sv;
                if (sv > top) top = sv;
            }
            float denom = 0.0f;
            for (int tk = 0; tk < T_tot; ++tk) {
                const float w = expf(sc[tk] - top);
                sc[tk]        = w;
                denom += w;
            }
            const float inv = 1.0f / denom;
            float *     oh  = j->o + (size_t) tq * (size_t) a + (size_t) h * (size_t) hd;
            for (int c = 0; c < hd; ++c) oh[c] = 0.0f;
            for (int tk = 0; tk < T_tot; ++tk) {
                const float   w  = sc[tk] * inv;
                const float * vh = j->v_all + (size_t) tk * (size_t) a + (size_t) h * (size_t) hd;
                for (int c = 0; c < hd; ++c) oh[c] = ore_fmaf(vh[c], w, oh[c]);
            }
        }
    }
}

typedef struct {
    ore_scribe *         s;
    const scribe_layer * l;
    const float *        cin_all;  // [T_total][d]
    float *              out_all;  // [T_total][d]
    int                  start;
    int                  T_total;
} inc_conv_job;

static void job_convolve_inc_cpu(void * v, int begin, int end, int th) {
    inc_conv_job * j = (inc_conv_job *) v;
    const int      d = j->s->m->width;
    const int      k = j->s->m->n_taps;
    (void) th;
    j->s->k->dwconv_bn_silu_rows(j->cin_all, (size_t) d, j->l->taps, j->l->conv_scale, j->l->conv_shift,
                                 j->T_total, j->start + begin, j->start + end, k, d, j->out_all, (size_t) d);
}

static int encode_inc_cpu(ore_scribe * s, ore_scribe_ahead_slot * sl, const float * flat, int T,
                          int start, int save_cache, const float ** out) {
    const ore_scribe_model * m         = s->m;
    const int                use_lock  = m->lock != NULL && s->lock.has_owner;
    const int                use_mouth = use_lock && s->mouth != NULL && s->mouth_state.P > 0 && s->mouth_state.any_face;
    if (use_lock) {
        if (m->lock->late_fddt_stride != 1) return 0;
        for (int l = 0; l < m->n_layers; ++l) {
            if (m->lock->layers[l].fddt_stride != 1) return 0;
        }
    }
    if (!ensure_cpu_inc_cache(s, sl, T, start)) return 0;
    const int    M  = T - start;
    const size_t P  = (size_t) M;
    const size_t PT = (size_t) T;
    const size_t d  = (size_t) m->width;
    const size_t a  = (size_t) m->head * (size_t) m->heads;
    const size_t dn = use_lock ? ORE_MAX(d, (size_t) m->w_width) : d;
    const size_t ww = (size_t) m->w_width;
    size_t       wide = 0;
    for (int i = 0; i < m->n_layers; ++i) wide = ORE_MAX(wide, (size_t) ORE_MAX(m->layers[i].ff1.wide, m->layers[i].ff2.wide));

    const int    half    = m->n_taps / 2;
    const int    cin_lo  = ORE_MAX(0, start - half);
    const int    cin_span = T - cin_lo;
    if (start > 0 && cin_lo < sl->cpu_cin_base) return 0;

    layer_job j;
    memset(&j, 0, sizeof(j));
    j.s  = s;
    j.T  = M;
    j.x  = need(s, &s->buf[SB_X], P * d);
    j.n  = need(s, &s->buf[SB_N], P * dn);
    j.h  = need(s, &s->buf[SB_H], P * ORE_MAX(2 * ORE_MAX(wide, d), 3 * a));
    j.y  = need(s, &s->buf[SB_Y], P * dn);
    j.o  = need(s, &s->buf[SB_O], (size_t) ORE_MAX(cin_span, M) * ORE_MAX(a, d));
    float * cin_win = need(s, &s->buf[SB_CIN_WIN], (size_t) cin_span * d);
    float * turns   = need(s, &s->buf[SB_TURN], P * (size_t) m->head);
    float * y_full  = need(s, &s->buf[SB_SOUND], PT * ww);
    float * lock_z = NULL;
    if (use_lock) {
        const size_t z_w = (size_t) ORE_MAX(m->lock->adapter_rank, m->lock->late_hidden);
        lock_z           = need(s, &s->buf[SB_LOCK_Z], P * z_w);
    }
    for (int t = 0; t < s->threads; ++t) need(s, &s->ts[t].scores, PT);
    if (s->oom) return 0;

    ore_lock_state lock_view;
    if (use_lock) {
        if (!ore_lock_ensure_folded(m->lock, m->lock_gen, &s->lock, s->pool)) {
            s->oom = 1;
            return 0;
        }
        lock_view = s->lock;
        if (s->lock.fddt_T > 0 && s->lock.fddt.p && start > 0) {
            const int base_r = (start < s->lock.fddt_T) ? start : (s->lock.fddt_T - 1);
            lock_view.fddt.p = s->lock.fddt.p + (size_t) base_r * 4u;
            lock_view.fddt_T = (start < s->lock.fddt_T) ? (s->lock.fddt_T - start) : 1;
        }
    }
    ore_mouth_state mouth_view;
    if (use_mouth) {
        if (!ore_mouth_ensure_computed(s->mouth, s->mouth_gen, &s->mouth_state, s->k, s->pool)) {
            s->oom = 1;
            return 0;
        }
        mouth_view             = s->mouth_state;
        mouth_view.sample_off += start * 1280;
    }

    ore_scribe_make_turns(turns, start, M, m->head, m->turn_base);
    j.turns = turns;
    const size_t flat_dim = (size_t) m->front_out.w.dims[0];
    multiply_lin(s, &m->front_out, flat + (size_t) start * flat_dim, flat_dim, M, j.x);
    if (s->oom) return 0;

    const ore_addon * ad  = scribe_active_addon(s);
    const size_t      cap = (size_t) sl->cpu_cap;
    for (int i = 0; i < m->n_layers; ++i) {
        if (ore_scribe_stopped(s)) return 0;
        j.l     = &m->layers[i];
        j.layer = i;
        if (use_lock) {
            ore_lock_apply_layer(m->lock, &lock_view, s->k, s->pool, i, M, j.x, NULL, j.n, lock_z, j.y,
                                 scribe_lock_matmul, s, &s->oom);
            if (s->oom) return 0;
        }
        if (use_mouth) {
            ore_mouth_apply_place(s->mouth, &mouth_view, s->k, s->pool, i, M, j.x, &s->oom);
            if (s->oom) return 0;
        }
        feed_forward(&j, &j.l->ff1, 0);
        if (s->oom) return 0;

        const part qkv_in[3] = { { &j.l->q.w, NULL, j.h, ore_addon_enc(ad, i, ORE_ADDON_ENC_ATT_Q) },
                                 { &j.l->k.w, NULL, j.h + a, ore_addon_enc(ad, i, ORE_ADDON_ENC_ATT_K) },
                                 { &j.l->v.w, NULL, j.h + 2 * a, ore_addon_enc(ad, i, ORE_ADDON_ENC_ATT_V) } };
        j.norm  = j.l->att_norm;
        j.share = 1.0f;
        ore_parallel_for(s->pool, M, 4, job_norm, &j);
        multiply(s, j.n, d, M, qkv_in, 3, 3 * a);
        if (s->oom) return 0;
        ore_parallel_for(s->pool, M, 4, job_turn, &j);

        float * k_layer = sl->cpu_k.p + (size_t) i * cap * a;
        float * v_layer = sl->cpu_v.p + (size_t) i * cap * a;
        for (int m_row = 0; m_row < M; ++m_row) {
            const float * src = j.h + (size_t) m_row * 3u * a;
            memcpy(k_layer + (size_t) (start + m_row) * a, src + a, a * sizeof(float));
            memcpy(v_layer + (size_t) (start + m_row) * a, src + 2u * a, a * sizeof(float));
        }
        inc_attend_job aj = { s, j.h, k_layer, v_layer, j.o, M, T };
        ore_parallel_for(s->pool, m->heads, 1, job_attend_inc_cpu, &aj);
        multiply_lin_addon(s, &j.l->att_out, ore_addon_enc(ad, i, ORE_ADDON_ENC_ATT_OUT), j.o, a, M, j.y);
        if (!s->oom) ore_parallel_for(s->pool, M, 4, job_add, &j);
        if (s->oom) return 0;

        j.norm  = j.l->conv_norm;
        j.share = 1.0f;
        ore_parallel_for(s->pool, M, 4, job_norm, &j);
        multiply_lin_addon(s, &j.l->conv_in, ore_addon_enc(ad, i, ORE_ADDON_ENC_CONV_IN), j.n, d, M, j.h);
        if (s->oom) return 0;
        ore_parallel_for(s->pool, M, 4, job_open, &j);

        float * cin_ring = sl->cpu_cin.p + (size_t) i * (size_t) SCRIBE_CPU_CIN_WIN * d;
        for (int t = cin_lo; t < start; ++t) {
            memcpy(cin_win + (size_t) (t - cin_lo) * d,
                   cin_ring + (size_t) (t & (SCRIBE_CPU_CIN_WIN - 1)) * d,
                   d * sizeof(float));
        }
        memcpy(cin_win + (size_t) (start - cin_lo) * d, j.n, (size_t) M * d * sizeof(float));
        if (save_cache) {
            const int ring_from = ORE_MAX(start, T - SCRIBE_CPU_CIN_WIN);
            for (int t = ring_from; t < T; ++t) {
                memcpy(cin_ring + (size_t) (t & (SCRIBE_CPU_CIN_WIN - 1)) * d,
                       j.n + (size_t) (t - start) * d,
                       d * sizeof(float));
            }
        }
        inc_conv_job cj = { s, j.l, cin_win, j.o, start - cin_lo, cin_span };
        ore_parallel_for(s->pool, M, 4, job_convolve_inc_cpu, &cj);
        multiply_lin_addon(s, &j.l->conv_out, ore_addon_enc(ad, i, ORE_ADDON_ENC_CONV_OUT),
                           j.o + (size_t) (start - cin_lo) * d, d, M, j.y);
        if (!s->oom) ore_parallel_for(s->pool, M, 4, job_add, &j);
        if (s->oom) return 0;

        feed_forward(&j, &j.l->ff2, 1);
        if (s->oom) return 0;
    }

    j.norm = m->end_norm;
    ore_parallel_for(s->pool, M, 4, job_norm, &j);
    float * y_part = y_full + (size_t) start * ww;
    multiply_lin(s, &m->to_words, j.n, d, M, y_part);
    if (use_lock && !s->oom) {
        ore_lock_apply_late(m->lock, &lock_view, s->k, s->pool, M, y_part, j.n, lock_z, j.y,
                            scribe_lock_matmul, s, &s->oom);
    }
    if (use_mouth && !s->oom) {
        ore_mouth_apply_place(s->mouth, &mouth_view, s->k, s->pool, -1, M, y_part, &s->oom);
    }
    if (s->oom) return 0;
    if (save_cache || start > 0) {
        memcpy(sl->cpu_sound.p + (size_t) start * ww, y_part, (size_t) M * ww * sizeof(float));
        if (start > 0) memcpy(y_full, sl->cpu_sound.p, (size_t) start * ww * sizeof(float));
    }
    if (save_cache) {
        sl->cpu_cin_base = (T > SCRIBE_CPU_CIN_WIN) ? (T - SCRIBE_CPU_CIN_WIN) : 0;
    }
    if (out) *out = y_full;
    return 1;
}

static void ahead_reset_slot_internal(ore_scribe * s, int slot, int free_gpu) {
    if (!s || slot < 0 || slot >= ORE_SCRIBE_AHEAD_SLOTS) return;
    ore_scribe_ahead_slot * sl = &s->ahead[slot];
    sl->valid       = 0;
    sl->fed_samples = 0;
    sl->fed_T       = 0;
    sl->anchor_T    = 0;
    sl->fddt_T      = 0;
    sl->has_lock    = 0;
    sl->has_mouth   = 0;
    sl->mouth_P     = 0;
    sl->mouth_S     = 0;
    sl->cpu_cin_base = 0;
    if (sl->mel_stream.m) ore_mel_stream_reset(&sl->mel_stream);
    if (free_gpu) {
        ore_mel_stream_free(&sl->mel_stream);
        ore_free(sl->pcm.p);
        ore_free(sl->fddt.p);
        ore_free(sl->mouth_f.p);
        ore_free(sl->mouth_a.p);
        free(sl->mouth_seen);
        free(sl->mouth_face);
        ore_free(sl->fin_sound_cpu.p);
        ore_free(sl->cpu_k.p);
        ore_free(sl->cpu_v.p);
        ore_free(sl->cpu_cin.p);
        ore_free(sl->cpu_sound.p);
        memset(&sl->pcm, 0, sizeof(sl->pcm));
        memset(&sl->fddt, 0, sizeof(sl->fddt));
        memset(&sl->mouth_f, 0, sizeof(sl->mouth_f));
        memset(&sl->mouth_a, 0, sizeof(sl->mouth_a));
        sl->mouth_seen     = NULL;
        sl->mouth_seen_cap = 0;
        sl->mouth_face     = NULL;
        sl->mouth_face_cap = 0;
        memset(&sl->fin_sound_cpu, 0, sizeof(sl->fin_sound_cpu));
        sl->fin_sound      = NULL;
        sl->fin_frames     = 0;
        memset(&sl->cpu_k, 0, sizeof(sl->cpu_k));
        memset(&sl->cpu_v, 0, sizeof(sl->cpu_v));
        memset(&sl->cpu_cin, 0, sizeof(sl->cpu_cin));
        memset(&sl->cpu_sound, 0, sizeof(sl->cpu_sound));
        sl->cpu_cap = 0;
    }
#if ORE_SCRIBE_METAL
    ore_scribe_metal_inc_reset_slot(s->metal, slot, free_gpu);
#endif
}

void ore_scribe_ahead_forget_slot(ore_scribe * s, int slot) {
    ahead_reset_slot_internal(s, slot, 1);
}

void ore_scribe_ahead_forget(ore_scribe * s) {
    ore_scribe_ahead_forget_slot(s, 0);
}

ore_status ore_scribe_ahead_begin_slot(ore_scribe * s, int slot, float recompute_sec) {
    if (!s || slot < 0 || slot >= ORE_SCRIBE_AHEAD_SLOTS) return ORE_ERR_INVALID;
    ahead_reset_slot_internal(s, slot, 0);
    ore_scribe_ahead_slot * sl = &s->ahead[slot];
    sl->recompute_sec = recompute_sec;
    sl->begun         = 1;
    sl->fin_sound     = NULL;
    sl->fin_frames    = 0;
    sl->fin_graphics  = 0;
    if (sl->fin_text) sl->fin_text[0] = 0;
    memset(&sl->info, 0, sizeof(sl->info));
    return ORE_OK;
}

ore_status ore_scribe_ahead_begin(ore_scribe * s, float recompute_sec) {
    return ore_scribe_ahead_begin_slot(s, 0, recompute_sec);
}

void ore_scribe_ahead_last_slot(const ore_scribe * s, int slot, ore_scribe_ahead_info * out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    if (s && slot >= 0 && slot < ORE_SCRIBE_AHEAD_SLOTS) *out = s->ahead[slot].info;
}

void ore_scribe_ahead_last(const ore_scribe * s, ore_scribe_ahead_info * out) {
    ore_scribe_ahead_last_slot(s, 0, out);
}

const char * ore_scribe_ahead_slot_text(const ore_scribe * s, int slot) {
    if (!s || slot < 0 || slot >= ORE_SCRIBE_AHEAD_SLOTS) return "";
    return s->ahead[slot].fin_text ? s->ahead[slot].fin_text : "";
}

static ore_status ahead_save_prefix_meta(ore_scribe * s, ore_scribe_ahead_slot * sl,
                                         const float * samples, int n_samples,
                                         int use_lock, const float * fddt_4xT, int fddt_T) {
    s->oom = 0;
    float * pcm_copy = need(s, &sl->pcm, (size_t) n_samples);
    if (s->oom) return ORE_ERR_MEMORY;
    memcpy(pcm_copy, samples, (size_t) n_samples * sizeof(float));
    if (use_lock && fddt_T > 0) {
        float * fcopy = need(s, &sl->fddt, (size_t) fddt_T * 4u);
        if (s->oom) return ORE_ERR_MEMORY;
        for (int t = 0; t < fddt_T; ++t) {
            fcopy[(size_t) t * 4u + 0u] = fddt_4xT[(size_t) t * 4u + 0u];
            fcopy[(size_t) t * 4u + 1u] = fddt_4xT[(size_t) t * 4u + 1u];
            fcopy[(size_t) t * 4u + 2u] = fddt_4xT[(size_t) t * 4u + 2u];
            const float v               = fddt_4xT[(size_t) t * 4u + 3u];
            fcopy[(size_t) t * 4u + 3u] = v > 1.0f ? 1.0f : v;
        }
    }
    return ORE_OK;
}

static int ahead_mouth_step_off(int s0) {
    const int64_t num = (int64_t) s0 + 640LL;
    return (num >= 0) ? (int) (num / 1280LL) : (int) -((-num + 1279LL) / 1280LL);
}

static ore_status ahead_save_mouth_meta(ore_scribe * s, ore_scribe_ahead_slot * sl, int use_mouth) {
    sl->has_mouth = 0;
    sl->mouth_P   = 0;
    sl->mouth_S   = 0;
    if (!use_mouth) return ORE_OK;
    const int    P      = s->mouth_state.P;
    const size_t D      = (size_t) s->mouth->mouth_dim;
    const int    on_gpu = ore_scribe_uses_gpu(s);
    // On Metal the mouth temporal frontend runs on GPU and verify_prefix_mouth
    // short-circuits on raw mouth_f/mouth_seen; defer CPU mouth_a until needed.
    if (!on_gpu) {
        if (!ore_mouth_ensure_computed(s->mouth, s->mouth_gen, &s->mouth_state, s->k, s->pool)) {
            return ORE_ERR_MEMORY;
        }
    }
    s->oom = 0;
    float * fc = need(s, &sl->mouth_f, (size_t) P * D);
    if (s->oom) return ORE_ERR_MEMORY;
    if ((size_t) P > sl->mouth_seen_cap) {
        uint8_t * nb = (uint8_t *) realloc(sl->mouth_seen, (size_t) P);
        if (!nb) return ORE_ERR_MEMORY;
        sl->mouth_seen     = nb;
        sl->mouth_seen_cap = (size_t) P;
    }
    memcpy(fc, s->mouth_state.f_in.p, (size_t) P * D * sizeof(float));
    memcpy(sl->mouth_seen, s->mouth_state.seen, (size_t) P);
    if (!on_gpu) {
        const int S  = s->mouth_state.S;
        float *   ac = need(s, &sl->mouth_a, (size_t) S * D);
        if (s->oom) return ORE_ERR_MEMORY;
        if ((size_t) S > sl->mouth_face_cap) {
            uint8_t * nb = (uint8_t *) realloc(sl->mouth_face, (size_t) S);
            if (!nb) return ORE_ERR_MEMORY;
            sl->mouth_face     = nb;
            sl->mouth_face_cap = (size_t) S;
        }
        memcpy(ac, s->mouth_state.mouth_a.p, (size_t) S * D * sizeof(float));
        memcpy(sl->mouth_face, s->mouth_state.face, (size_t) S);
        sl->mouth_S = S;
    }
    sl->has_mouth        = 1;
    sl->mouth_gen        = s->mouth_gen;
    sl->mouth_sample_off = s->mouth_state.sample_off;
    sl->mouth_P          = P;
    return ORE_OK;
}

// Verify mouth rows on kept prefix [0 .. start).
// Short-circuits in O(need_p) when raw pictures & seen are unchanged up to
// 2*(m_off + start) + 24 (the exact 6 x 9-tap temporal receptive field).
// Otherwise computes current mouth_a and rejects any face-mask flip, global
// relative L2 drift > 5%, or single-step relative drift > 15%.
static int verify_prefix_mouth(ore_scribe * s, const ore_scribe_ahead_slot * sl, int start, int use_mouth) {
    if (use_mouth != sl->has_mouth) return 0;
    if (!use_mouth) return 1;
    if (s->mouth_gen != sl->mouth_gen || s->mouth_state.sample_off != sl->mouth_sample_off) return 0;

    const int    m_off  = ahead_mouth_step_off(s->mouth_state.sample_off);
    const int    need_p = 2 * (m_off + start) + 24;
    const size_t D      = (size_t) s->mouth->mouth_dim;
    if (need_p <= 0) return 1;

    if (sl->mouth_P >= need_p && s->mouth_state.P >= need_p &&
        sl->mouth_seen && s->mouth_state.seen &&
        memcmp(sl->mouth_seen, s->mouth_state.seen, (size_t) need_p) == 0) {
        const size_t  nf = (size_t) need_p * D;
        const float * a  = sl->mouth_f.p;
        const float * b  = s->mouth_state.f_in.p;
        int           same = 1;
        for (size_t i = 0; i < nf; ++i) {
            if (fabsf(a[i] - b[i]) > 1e-5f) { same = 0; break; }
        }
        if (same) return 1;
    }

    ore_mouth_state tmp_old;
    memset(&tmp_old, 0, sizeof(tmp_old));
    const float *   old_a    = sl->mouth_a.p;
    const uint8_t * old_face = sl->mouth_face;
    int             old_S    = sl->mouth_S;
    if (old_S == 0 && sl->mouth_P > 0 && sl->mouth_f.p && sl->mouth_seen) {
        tmp_old.f_in.p   = sl->mouth_f.p;
        tmp_old.f_in.cap = sl->mouth_f.cap;
        tmp_old.seen     = sl->mouth_seen;
        tmp_old.seen_cap = sl->mouth_seen_cap;
        tmp_old.P        = sl->mouth_P;
        tmp_old.any_face = 1;
        if (!ore_mouth_ensure_computed(s->mouth, s->mouth_gen, &tmp_old, s->k, s->pool)) {
            ore_free(tmp_old.mouth_a.p);
            free(tmp_old.face);
            return 0;
        }
        old_a    = tmp_old.mouth_a.p;
        old_face = tmp_old.face;
        old_S    = tmp_old.S;
    }

    if (!ore_mouth_ensure_computed(s->mouth, s->mouth_gen, &s->mouth_state, s->k, s->pool)) {
        ore_free(tmp_old.mouth_a.p);
        free(tmp_old.face);
        return 0;
    }
    double diff2 = 0.0, ref2 = 0.0;
    double max_row_rel = 0.0;
    int    ok          = 1;
    for (int t = 0; t < start; ++t) {
        const int mi    = m_off + t;
        const int f_old = (mi >= 0 && mi < old_S && old_face && old_face[mi]) ? 1 : 0;
        const int f_new = (mi >= 0 && mi < s->mouth_state.S && s->mouth_state.face && s->mouth_state.face[mi]) ? 1 : 0;
        if (f_old != f_new) { ok = 0; break; }
        if (!f_old) continue;
        const float * ao = old_a + (size_t) mi * D;
        const float * an = s->mouth_state.mouth_a.p + (size_t) mi * D;
        double        rd2 = 0.0, rr2 = 0.0;
        for (size_t c = 0; c < D; ++c) {
            const double dv = (double) an[c] - (double) ao[c];
            rd2 += dv * dv;
            rr2 += (double) ao[c] * (double) ao[c];
        }
        diff2 += rd2;
        ref2  += rr2;
        const double rrel = sqrt(rd2 / (rr2 + 1e-12));
        if (rrel > max_row_rel) max_row_rel = rrel;
    }
    ore_free(tmp_old.mouth_a.p);
    free(tmp_old.face);
    if (!ok) return 0;
    if (ref2 <= 1e-12) return 1;
    const double rel_l2 = sqrt(diff2 / (ref2 + 1e-12));
    return (rel_l2 <= 0.05 && max_row_rel <= 0.15) ? 1 : 0;
}

static int owners_close(const float a[SPK_DIM], const float b[SPK_DIM]);
static int verify_prefix_pcm(const float * fed, const float * cur, int n, float * out_gain_db);
static int verify_prefix_fddt(const float * fed, int fed_T, const float * cur, int cur_T, int start);

// Plan whether an incremental-extend feed can reuse the existing GPU cache of `slot`
// instead of recomputing from frame 0. Refreshes cleanly from frame 0 every 8 s
// (100 encoder frames) to keep background GPU work linear while bounding prefix drift.
// Returns start frame > 0 for incremental extend, or 0 for a clean feed from frame 0.
static uint64_t scribe_enc_addon_key(const ore_scribe * s) {
    return (s && s->addon_enabled && s->m && s->m->addon && s->m->addon->has_enc) ? (s->m->addon_gen + 1u) : 0u;
}

static int ahead_plan_extend_slot(ore_scribe * s, int slot, const float * samples, int n_samples,
                                  int use_lock, const float norm_owner[SPK_DIM],
                                  const float * fddt_4xT, int fddt_T, int use_mouth, int T) {
#if ORE_SCRIBE_METAL
    const ore_scribe_ahead_slot * sl = &s->ahead[slot];
    if (!sl->valid || !sl->on_gpu || sl->anchor_T <= 0 || !ore_scribe_uses_gpu(s) || !s->metal) return 0;
    if (sl->addon_key != scribe_enc_addon_key(s)) return 0;
    if (n_samples <= sl->fed_samples || T <= sl->fed_T) return 0;
    enum { ANCHOR_SPAN = 100, EXT_OVERLAP_MAX = 20 };
    if (T - sl->anchor_T >= ANCHOR_SPAN) return 0;
    const float r_sec = sl->begun ? sl->recompute_sec : 3.0f;
    const int   R_fr  = (int) floorf(r_sec / 0.08f + 0.5f);
    const int   ov    = ORE_MIN(EXT_OVERLAP_MAX, ORE_MAX(8, R_fr));
    const int   st    = sl->fed_T - ov;
    const int   before = s->m->n_taps / 2;
    if (st < 16 || st >= T) return 0;
    if (st > ore_scribe_metal_inc_valid_T(s->metal, slot)) return 0;
    if (st - before < ore_scribe_metal_inc_cin_base(s->metal, slot)) return 0;
    if (use_lock != sl->has_lock) return 0;
    if (use_lock) {
        if (!owners_close(norm_owner, sl->owner) ||
            !verify_prefix_fddt(sl->fddt.p, sl->fddt_T, fddt_4xT, fddt_T, st)) {
            return 0;
        }
    }
    if (!verify_prefix_mouth(s, sl, st, use_mouth)) return 0;
    float gain_db = 0.0f;
    if (verify_prefix_pcm(sl->pcm.p, samples, sl->fed_samples, &gain_db) != ORE_SCRIBE_AHEAD_REUSED) return 0;
    return st;
#else
    (void) s; (void) slot; (void) samples; (void) n_samples;
    (void) use_lock; (void) norm_owner; (void) fddt_4xT; (void) fddt_T; (void) use_mouth; (void) T;
    return 0;
#endif
}

static int cmp_f32_asc(const void * a, const void * b) {
    const float x = *(const float *) a, y = *(const float *) b;
    return (x > y) - (x < y);
}

// Cheap (< 0.1 ms) post-decode early-EOS / truncation guard for incremental read-ahead.
// Uses per-token cross-attention frame positions (`s->piece_frame`) vs 80 ms owner speech activity.
static int ahead_check_truncated(const ore_scribe * s, const float * samples, int n_samples, int T,
                                 int use_lock, const float * fddt_4xT, int fddt_T, int use_mouth) {
    if (!s || !samples || n_samples <= 0 || T < 25 || T > 512) return 0;
    float   rms[512], srms[512];
    uint8_t sp[512];
    for (int t = 0; t < T; ++t) {
        const int i0 = t * 1280;
        const int i1 = ORE_MIN(i0 + 1280, n_samples);
        double    e  = 0.0;
        for (int i = i0; i < i1; ++i) e += (double) samples[i] * (double) samples[i];
        const float r = (i1 > i0) ? (float) sqrt(e / (double) (i1 - i0)) : 0.0f;
        rms[t]        = r;
        srms[t]       = r;
    }
    qsort(srms, (size_t) T, sizeof(float), cmp_f32_asc);
    const float p95 = srms[((T - 1) * 95) / 100];
    if (p95 < 0.004f) return 0;
    const float eth = ORE_MAX(0.025f * p95, 0.003f);

    int n_speech = 0;
    for (int t = 0; t < T; ++t) {
        int act = (rms[t] >= eth) ? 1 : 0;
        if (act && use_lock && fddt_4xT && fddt_T > 0) {
            const int     tf  = (t < fddt_T) ? t : (fddt_T - 1);
            const float * f   = fddt_4xT + (size_t) tf * 4u;
            const float   sim = ORE_MAX(f[0], f[1]);
            if (f[3] < 0.5f || sim < 0.20f) act = 0;
        }
        if (act && use_mouth && s->mouth_state.face && s->mouth_state.S > 0) {
            const int mi = ahead_mouth_step_off(s->mouth_state.sample_off) + t;
            if (mi < 0 || mi >= s->mouth_state.S || !s->mouth_state.face[mi]) act = 0;
        }
        sp[t] = (uint8_t) act;
        n_speech += act;
    }

    // (a) Empty transcript from early EOS (not from hitting the repetition token limit) despite >= 0.8 s speech.
    if (s->text_len == 0) return (s->timings.pieces <= 2 && n_speech >= 10) ? 1 : 0;
    if (s->n_piece_frames <= 0 || T < 50) return 0;

    // Last sustained speech frame (at least 3 of 4 frames = 0.24 s active, ignoring isolated clicks).
    int last_speech = -1;
    for (int t = T - 1; t >= 3; --t) {
        if ((int) sp[t] + (int) sp[t - 1] + (int) sp[t - 2] + (int) sp[t - 3] >= 3) {
            last_speech = t;
            break;
        }
    }

    float max_pf = s->piece_frame[0];
    for (int k = 1; k < s->n_piece_frames; ++k) {
        if (s->piece_frame[k] > max_pf) max_pf = s->piece_frame[k];
    }

    // (b) Last decoded token ended > 1.8 s before last sustained owner speech, with >= 0.64 s of speech remaining.
    if (last_speech >= 0 && ((float) last_speech - max_pf) * 0.08f > 1.8f) {
        int       tail_sp = 0;
        const int t0      = ORE_MAX(0, (int) floorf(max_pf) + 4);
        for (int t = t0; t < T; ++t) tail_sp += (int) sp[t];
        if (tail_sp >= 8) return 1;
    }

    // (c) Large skipped middle speech span (> 4.0 s between consecutive attended token times with >= 60% owner speech).
    if (s->n_piece_frames >= 2 && s->n_piece_frames <= SCRIBE_MAX_PIECES) {
        float pf_s[SCRIBE_MAX_PIECES];
        memcpy(pf_s, s->piece_frame, (size_t) s->n_piece_frames * sizeof(float));
        qsort(pf_s, (size_t) s->n_piece_frames, sizeof(float), cmp_f32_asc);
        for (int k = 1; k < s->n_piece_frames; ++k) {
            const float gap_s = (pf_s[k] - pf_s[k - 1]) * 0.08f;
            if (gap_s > 4.0f) {
                const int a0 = ORE_MAX(0, (int) floorf(pf_s[k - 1]) + 4);
                const int a1 = ORE_MIN(T, (int) ceilf(pf_s[k]) - 4);
                if (a1 > a0) {
                    int mid_sp = 0;
                    for (int t = a0; t < a1; ++t) mid_sp += (int) sp[t];
                    if (mid_sp >= 20 && mid_sp * 5 >= (a1 - a0) * 3) return 1;
                }
            }
        }
    }
    return 0;
}

ore_status ore_scribe_ahead_feed_slot(ore_scribe * s, int slot, const float * samples, int n_samples,
                                      const float * owner_emb, const float * fddt_4xT, int fddt_T) {
    if (!s || slot < 0 || slot >= ORE_SCRIBE_AHEAD_SLOTS ||
        n_samples < 0 || n_samples > SCRIBE_MAX_SAMPLES || (n_samples > 0 && !samples)) {
        return ORE_ERR_INVALID;
    }
    int   use_lock = 0;
    float norm_owner[SPK_DIM];
    if (!ahead_resolve_lock(s, owner_emb, fddt_4xT, fddt_T, &use_lock, norm_owner)) return ORE_ERR_INVALID;
    if (ore_scribe_stopped(s)) return ORE_ERR_ABORTED;
    ore_scribe_ahead_slot * sl = &s->ahead[slot];
    if (!sl->begun) {
        sl->recompute_sec = 3.0f;
        sl->begun         = 1;
    }
    if (ahead_is_all(sl->recompute_sec) || n_samples / SCRIBE_HOP < 2) {
        ahead_reset_slot_internal(s, slot, 0);
        return ORE_OK;
    }
    const int use_mouth = (use_lock && s->mouth != NULL && s->mouth_state.P > 0 && s->mouth_state.any_face);

    const int T = ahead_frames_of(n_samples);
    if (T <= 0) {
        ahead_reset_slot_internal(s, slot, 0);
        return ORE_OK;
    }
    const int ext_start = ahead_plan_extend_slot(s, slot, samples, n_samples, use_lock, norm_owner,
                                                 fddt_4xT, fddt_T, use_mouth, T);
    const int prev_anchor = sl->anchor_T;
    if (ext_start == 0) ahead_reset_slot_internal(s, slot, 0);

    const ore_status mst = ahead_save_prefix_meta(s, sl, samples, n_samples, use_lock, fddt_4xT, fddt_T);
    if (mst != ORE_OK) return mst;
    const ore_status mmst = ahead_save_mouth_meta(s, sl, use_mouth);
    if (mmst != ORE_OK) return mmst;

    if (use_lock) {
        const ore_status cst = ore_scribe_set_speaker_cond(s, norm_owner, fddt_4xT, fddt_T);
        if (cst != ORE_OK) return cst;
    } else {
        scribe_clear_lock_keep_fold(s);
    }

    int ok = 0, used_gpu = 0, T_got = 0;
#if ORE_SCRIBE_METAL
    enum { ENOUGH = 3 };
    if (!s->metal && s->gpu_enabled && s->metal_failures > 0 && s->metal_failures < ENOUGH) {
        s->metal = ore_scribe_metal_open(s->m);
    }
    if (ore_scribe_uses_gpu(s) && ore_scribe_metal_can_sub(s->metal)) {
        ore_scribe_metal_batch_item item;
        memset(&item, 0, sizeof(item));
        item.slot       = slot;
        item.samples    = samples;
        item.n_samples  = n_samples;
        item.start      = ext_start;
        item.save_cache = 1;
        item.use_lock   = use_lock;
        item.fddt_4xT   = fddt_4xT;
        item.fddt_T     = fddt_T;
        item.use_mouth  = use_mouth;
        const int rc = ore_scribe_metal_encode_batch_inc(s, &item, 1, 0);
        if (rc > 0) {
            s->metal_failures = 0;
            T_got             = item.out_T;
            ok                = 1;
            used_gpu          = 1;
        } else if (rc == 0) {
            scribe_clear_lock_keep_fold(s);
            ahead_reset_slot_internal(s, slot, 0);
            return ORE_ERR_ABORTED;
        } else if (s->oom) {
            scribe_clear_lock_keep_fold(s);
            ahead_reset_slot_internal(s, slot, 0);
            return ORE_ERR_MEMORY;
        }
    }
#endif
    if (!used_gpu) {
        const int frames = ore_mel_frames(&s->m->mel, n_samples);
        float *   mel    = need(s, &s->buf[SB_MEL], (size_t) SCRIBE_MELS * (size_t) frames);
        if (!sl->mel_stream.m) ore_mel_stream_init(&sl->mel_stream, &s->m->mel);
        if (s->oom || !ore_mel_stream_feed(&sl->mel_stream, samples, n_samples, s->pool) ||
            !ore_mel_stream_finish(&sl->mel_stream, samples, n_samples, mel, s->pool)) {
            scribe_clear_lock_keep_fold(s);
            return ORE_ERR_MEMORY;
        }
        float * flat = NULL;
        T_got        = front_end_from_mel(s, mel, frames, n_samples, &flat);
        if (s->oom) {
            scribe_clear_lock_keep_fold(s);
            return ORE_ERR_MEMORY;
        }
        if (T_got > 0) ok = encode_inc_cpu(s, sl, flat, T_got, 0, 1, NULL);
        else ok = 1;
    }
    scribe_clear_lock_keep_fold(s);

    if (!ok) {
        ahead_reset_slot_internal(s, slot, 0);
        return s->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
    }
    sl->valid       = 1;
    sl->on_gpu      = used_gpu;
    sl->fed_samples = n_samples;
    sl->fed_T       = T_got;
    sl->anchor_T    = (used_gpu && ext_start > 0) ? prev_anchor : T_got;
    sl->has_lock    = use_lock;
    sl->addon_key   = scribe_enc_addon_key(s);
    sl->fddt_T      = use_lock ? fddt_T : 0;
    memcpy(sl->owner, norm_owner, sizeof(sl->owner));
    return ORE_OK;
}

ore_status ore_scribe_ahead_feed(ore_scribe * s, const float * samples, int n_samples,
                                 const float * owner_emb, const float * fddt_4xT, int fddt_T) {
    return ore_scribe_ahead_feed_slot(s, 0, samples, n_samples, owner_emb, fddt_4xT, fddt_T);
}

static int owners_close(const float a[SPK_DIM], const float b[SPK_DIM]) {
    for (int i = 0; i < SPK_DIM; ++i) {
        if (fabsf(a[i] - b[i]) > 1e-4f) return 0;
    }
    return 1;
}

ore_status ore_scribe_ahead_feed_pair(ore_scribe * s,
                                      const ore_scribe_ahead_input * in0,
                                      const ore_scribe_ahead_input * in1) {
    if (!s || !in0 || !in1) return ORE_ERR_INVALID;
    const ore_scribe_ahead_input * ins[2] = { in0, in1 };
    int   use_lock[2] = { 0, 0 };
    float norm_owner[2][SPK_DIM];
    int   skip[2]      = { 0, 0 };
    int   Ts[2]        = { 0, 0 };
    int   ext_start[2] = { 0, 0 };
    int   prev_anc[2]  = { 0, 0 };
    for (int k = 0; k < 2; ++k) {
        if (ins[k]->n_samples < 0 || ins[k]->n_samples > SCRIBE_MAX_SAMPLES ||
            (ins[k]->n_samples > 0 && !ins[k]->samples)) {
            return ORE_ERR_INVALID;
        }
        if (!ahead_resolve_lock(s, ins[k]->owner_emb, ins[k]->fddt_4xT, ins[k]->fddt_T,
                                &use_lock[k], norm_owner[k])) {
            return ORE_ERR_INVALID;
        }
        ore_scribe_ahead_slot * sl = &s->ahead[k];
        if (!sl->begun) { sl->recompute_sec = 3.0f; sl->begun = 1; }
        Ts[k] = ahead_frames_of(ins[k]->n_samples);
        if (ahead_is_all(sl->recompute_sec) || ins[k]->n_samples / SCRIBE_HOP < 2 || Ts[k] <= 0) {
            ahead_reset_slot_internal(s, k, 0);
            skip[k] = 1;
        }
    }
    if (ore_scribe_stopped(s)) return ORE_ERR_ABORTED;
    if (skip[0] && skip[1]) return ORE_OK;
    if (skip[0]) return ore_scribe_ahead_feed_slot(s, 1, in1->samples, in1->n_samples, in1->owner_emb, in1->fddt_4xT, in1->fddt_T);
    if (skip[1]) return ore_scribe_ahead_feed_slot(s, 0, in0->samples, in0->n_samples, in0->owner_emb, in0->fddt_4xT, in0->fddt_T);

    const int use_mouth[2] = {
        use_lock[0] && s->mouth != NULL && s->mouth_state.P > 0 && s->mouth_state.any_face,
        use_lock[1] && s->mouth != NULL && s->mouth_state.P > 0 && s->mouth_state.any_face
    };
    const int same_owner_ok = (!use_lock[0] || !use_lock[1] || owners_close(norm_owner[0], norm_owner[1]));
#if ORE_SCRIBE_METAL
    enum { ENOUGH = 3 };
    if (!s->metal && s->gpu_enabled && s->metal_failures > 0 && s->metal_failures < ENOUGH) {
        s->metal = ore_scribe_metal_open(s->m);
    }
    if (same_owner_ok && ore_scribe_uses_gpu(s) && ore_scribe_metal_can_sub(s->metal)) {
        for (int k = 0; k < 2; ++k) {
            ext_start[k] = ahead_plan_extend_slot(s, k, ins[k]->samples, ins[k]->n_samples, use_lock[k],
                                                  norm_owner[k], ins[k]->fddt_4xT, ins[k]->fddt_T, use_mouth[k], Ts[k]);
            prev_anc[k]  = s->ahead[k].anchor_T;
            if (ext_start[k] == 0) ahead_reset_slot_internal(s, k, 0);
            const ore_status mst = ahead_save_prefix_meta(s, &s->ahead[k], ins[k]->samples, ins[k]->n_samples,
                                                          use_lock[k], ins[k]->fddt_4xT, ins[k]->fddt_T);
            if (mst != ORE_OK) return mst;
            const ore_status mmst = ahead_save_mouth_meta(s, &s->ahead[k], use_mouth[k]);
            if (mmst != ORE_OK) return mmst;
        }
        if (use_lock[0] || use_lock[1]) {
            const int li = use_lock[0] ? 0 : 1;
            const ore_status cst = ore_lock_set_cond(&s->lock, norm_owner[li], NULL, 0, 0, 1);
            if (cst != ORE_OK) return cst;
        } else {
            scribe_clear_lock_keep_fold(s);
        }
        ore_scribe_metal_batch_item items[2];
        memset(items, 0, sizeof(items));
        for (int k = 0; k < 2; ++k) {
            items[k].slot       = k;
            items[k].samples    = ins[k]->samples;
            items[k].n_samples  = ins[k]->n_samples;
            items[k].start      = ext_start[k];
            items[k].save_cache = 1;
            items[k].use_lock   = use_lock[k];
            items[k].fddt_4xT   = ins[k]->fddt_4xT;
            items[k].fddt_T     = ins[k]->fddt_T;
            items[k].use_mouth  = use_mouth[k];
        }
        const int rc = ore_scribe_metal_encode_batch_inc(s, items, 2, 0);
        scribe_clear_lock_keep_fold(s);
        if (rc > 0) {
            s->metal_failures = 0;
            for (int k = 0; k < 2; ++k) {
                ore_scribe_ahead_slot * sl = &s->ahead[k];
                sl->valid       = 1;
                sl->on_gpu      = 1;
                sl->fed_samples = ins[k]->n_samples;
                sl->fed_T       = items[k].out_T;
                sl->anchor_T    = (ext_start[k] > 0) ? prev_anc[k] : items[k].out_T;
                sl->has_lock    = use_lock[k];
                sl->addon_key   = scribe_enc_addon_key(s);
                sl->fddt_T      = use_lock[k] ? ins[k]->fddt_T : 0;
                memcpy(sl->owner, norm_owner[k], sizeof(sl->owner));
            }
            return ORE_OK;
        }
        for (int k = 0; k < 2; ++k) ahead_reset_slot_internal(s, k, 0);
        if (rc == 0) return ORE_ERR_ABORTED;
        if (s->oom) return ORE_ERR_MEMORY;
    }
#else
    (void) use_mouth;
    (void) same_owner_ok;
    (void) ext_start;
    (void) prev_anc;
#endif
    const ore_status st0 = ore_scribe_ahead_feed_slot(s, 0, in0->samples, in0->n_samples, in0->owner_emb, in0->fddt_4xT, in0->fddt_T);
    if (st0 != ORE_OK) return st0;
    return ore_scribe_ahead_feed_slot(s, 1, in1->samples, in1->n_samples, in1->owner_emb, in1->fddt_4xT, in1->fddt_T);
}

// Checks whether `cur[0..n)` matches `fed[0..n)` up to a constant gain within
// 3.0 dB (`3.05 dB` slack for float rounding) and 2.5% relative waveform error
// (survives half-cleaned audio part-vs-whole drift up to 0.019).
static int verify_prefix_pcm(const float * fed, const float * cur, int n, float * out_gain_db) {
    *out_gain_db = 0.0f;
    if (n <= 0) return ORE_SCRIBE_AHEAD_REUSED;
    double sum_aa = 0.0, sum_bb = 0.0, sum_ab = 0.0;
    float  max_diff = 0.0f;
    for (int i = 0; i < n; ++i) {
        const float a = fed[i], b = cur[i];
        const float d = fabsf(b - a);
        if (d > max_diff) max_diff = d;
        sum_aa += (double) a * (double) a;
        sum_bb += (double) b * (double) b;
        sum_ab += (double) a * (double) b;
    }
    if (max_diff <= 1e-5f) return ORE_SCRIBE_AHEAD_REUSED;
    if (sum_aa <= 1e-10 && sum_bb <= 1e-10) return ORE_SCRIBE_AHEAD_REUSED;
    if (sum_aa <= 1e-10 || sum_bb <= 1e-10 || sum_ab <= 0.0) return ORE_SCRIBE_AHEAD_FALLBACK_PCM;

    const double g       = sum_ab / sum_aa;
    const float  gain_db = (float) ((20.0 / 2.30258509299404568402) * log(g));
    *out_gain_db         = gain_db;

    double err2 = 0.0;
    for (int i = 0; i < n; ++i) {
        const double d = (double) cur[i] - g * (double) fed[i];
        err2 += d * d;
    }
    const double rel_err = sqrt(err2 / (sum_bb + 1e-12));
    if (rel_err > 2.5e-2) return ORE_SCRIBE_AHEAD_FALLBACK_PCM;
    if (fabsf(gain_db) > 3.05f) return ORE_SCRIBE_AHEAD_FALLBACK_GAIN;
    return ORE_SCRIBE_AHEAD_REUSED;
}

// Verifies prefix FDDT [0..start) under real part-only plain FDDT drift:
// - likeness cols 0, 1: per-step move <= 0.02
// - energy col 2: constant shift (from median_log moving as the take grows) <= 0.15,
//   residual after shift + [-2, 2] clamp <= 0.03
// - voiced col 3: tolerates up to 10% (min 2) boundary threshold flips when cols 0..2 match
static int verify_prefix_fddt(const float * fed, int fed_T, const float * cur, int cur_T, int start) {
    if (fed_T <= 0 && cur_T <= 0) return 1;
    if (fed_T <= 0 || cur_T <= 0 || !fed || !cur) return 0;

    double sum_de = 0.0;
    int    n_de   = 0;
    for (int t = 0; t < start; ++t) {
        const int     tf = (t < fed_T) ? t : (fed_T - 1);
        const int     tc = (t < cur_T) ? t : (cur_T - 1);
        const float * a  = fed + (size_t) tf * 4u;
        const float * b  = cur + (size_t) tc * 4u;
        if (fabsf(a[0] - b[0]) > 0.02f || fabsf(a[1] - b[1]) > 0.02f) return 0;
        if (fabsf(a[2]) < 1.95f && fabsf(b[2]) < 1.95f) {
            sum_de += (double) b[2] - (double) a[2];
            ++n_de;
        }
    }
    const float delta_e = (n_de > 0) ? (float) (sum_de / (double) n_de) : 0.0f;
    if (fabsf(delta_e) > 0.15f) return 0;

    int voiced_flips = 0;
    const int max_flips = ORE_MAX(2, start / 10);
    for (int t = 0; t < start; ++t) {
        const int     tf = (t < fed_T) ? t : (fed_T - 1);
        const int     tc = (t < cur_T) ? t : (cur_T - 1);
        const float * a  = fed + (size_t) tf * 4u;
        const float * b  = cur + (size_t) tc * 4u;
        float         exp2 = a[2] + delta_e;
        if (exp2 > 2.0f) exp2 = 2.0f;
        else if (exp2 < -2.0f) exp2 = -2.0f;
        if (fabsf(b[2] - exp2) > 0.03f) return 0;
        const float bv3 = (b[3] > 1.0f) ? 1.0f : b[3];
        if (fabsf(a[3] - bv3) > 0.02f) {
            if (++voiced_flips > max_flips) return 0;
        }
    }
    return 1;
}

typedef struct {
    int   T;
    int   start;
    int   fallback;
    int   use_lock;
    int   use_mouth;
    float norm_owner[SPK_DIM];
    float gain_db;
} ahead_plan;

static int ahead_plan_slot(ore_scribe * s, int slot, const float * samples, int n_samples,
                           int changed_from, const float * owner_emb, const float * fddt_4xT,
                           int fddt_T, int want_gpu, ahead_plan * pl) {
    memset(pl, 0, sizeof(*pl));
    if (n_samples < 0 || n_samples > SCRIBE_MAX_SAMPLES || (n_samples > 0 && !samples)) return 0;
    if (!ahead_resolve_lock(s, owner_emb, fddt_4xT, fddt_T, &pl->use_lock, pl->norm_owner)) return 0;
    pl->use_mouth = (pl->use_lock && s->mouth != NULL && s->mouth_state.P > 0 && s->mouth_state.any_face);
    pl->T = ahead_frames_of(n_samples);
    if (pl->T <= 0) {
        pl->fallback = ORE_SCRIBE_AHEAD_FALLBACK_NONE;
        return 1;
    }
    const ore_scribe_ahead_slot * sl = &s->ahead[slot];
    if (sl->begun && ahead_is_all(sl->recompute_sec)) {
        pl->fallback = ORE_SCRIBE_AHEAD_FALLBACK_ALL;
        return 1;
    }
    if (!sl->valid || sl->fed_T <= 0 || sl->fed_samples <= 0) {
        pl->fallback = ORE_SCRIBE_AHEAD_FALLBACK_NONE;
        return 1;
    }
    if (sl->on_gpu != want_gpu || sl->addon_key != scribe_enc_addon_key(s)) {
        pl->fallback = ORE_SCRIBE_AHEAD_FALLBACK_MEM;
        return 1;
    }
    const float r_sec    = sl->begun ? sl->recompute_sec : 3.0f;
    const int   R_frames = (int) floorf(r_sec / 0.08f + 0.5f);
    int         eff_end  = sl->fed_samples;
    int         pulled   = 0;
    if (changed_from >= 0 && changed_from < eff_end) {
        eff_end = changed_from;
        pulled  = 1;
    }
    int eff_T = ahead_frames_of(eff_end);
    if (pulled && eff_T > 0) --eff_T;  // subsampling right-context safety margin
    if (eff_T > sl->fed_T) eff_T = sl->fed_T;
    const int start = eff_T - R_frames;
    if (start <= 0 || start >= pl->T) {
        pl->fallback = ORE_SCRIBE_AHEAD_FALLBACK_NONE;
        return 1;
    }
    const int before = s->m->n_taps / 2;
    if (want_gpu) {
#if ORE_SCRIBE_METAL
        if (start - before < ore_scribe_metal_inc_cin_base(s->metal, slot)) {
            pl->fallback = ORE_SCRIBE_AHEAD_FALLBACK_NONE;
            return 1;
        }
#endif
    } else if (start - before < sl->cpu_cin_base) {
        pl->fallback = ORE_SCRIBE_AHEAD_FALLBACK_NONE;
        return 1;
    }
    if (pl->use_lock != sl->has_lock) {
        pl->fallback = ORE_SCRIBE_AHEAD_FALLBACK_LOCK;
        return 1;
    }
    if (pl->use_lock) {
        if (!owners_close(pl->norm_owner, sl->owner) ||
            !verify_prefix_fddt(sl->fddt.p, sl->fddt_T, fddt_4xT, fddt_T, start)) {
            pl->fallback = ORE_SCRIBE_AHEAD_FALLBACK_LOCK;
            return 1;
        }
    }
    if (!verify_prefix_mouth(s, sl, start, pl->use_mouth)) {
        pl->fallback = ORE_SCRIBE_AHEAD_FALLBACK_MOUTH;
        return 1;
    }
    const int check_n = ORE_MIN(eff_end, n_samples);
    pl->fallback      = verify_prefix_pcm(sl->pcm.p, samples, check_n, &pl->gain_db);
    if (pl->fallback == ORE_SCRIBE_AHEAD_REUSED) pl->start = start;
    return 1;
}

static ore_status ahead_finish_core_slot(ore_scribe * s, int slot, const float * samples, int n_samples,
                                         int changed_from, const float * owner_emb, const float * fddt_4xT,
                                         int fddt_T, int spoken) {
    if (slot < 0 || slot >= ORE_SCRIBE_AHEAD_SLOTS) return ORE_ERR_INVALID;
    ore_scribe_ahead_slot * sl = &s->ahead[slot];
    memset(&sl->info, 0, sizeof(sl->info));

    const int want_gpu = ore_scribe_uses_gpu(s)
#if ORE_SCRIBE_METAL
                         && ore_scribe_metal_can_sub(s->metal)
#endif
        ;
    ahead_plan pl;
    if (!ahead_plan_slot(s, slot, samples, n_samples, changed_from, owner_emb, fddt_4xT, fddt_T, want_gpu, &pl)) {
        begin_reading(s);
        return ORE_ERR_INVALID;
    }
    if (ore_scribe_stopped(s)) {
        begin_reading(s);
        return ORE_ERR_ABORTED;
    }
    if (n_samples / SCRIBE_HOP < 2) {
        begin_reading(s);
        ahead_reset_slot_internal(s, slot, 0);
        sl->fin_sound    = NULL;
        sl->fin_frames   = 0;
        sl->fin_graphics = 0;
        if (sl->fin_text) sl->fin_text[0] = 0;
        return ORE_OK;
    }

    if (pl.fallback != ORE_SCRIBE_AHEAD_REUSED) {
        ahead_reset_slot_internal(s, slot, 0);
        if (pl.use_lock) {
            const ore_status cst = ore_scribe_set_speaker_cond(s, pl.norm_owner, fddt_4xT, fddt_T);
            if (cst != ORE_OK) return cst;
        } else {
            scribe_clear_lock_keep_fold(s);
        }
        const ore_status st = read_clip(s, samples, n_samples, NULL, 0, spoken);
        scribe_clear_lock_keep_fold(s);
        sl->info.fell_back       = 1;
        sl->info.fallback_reason = pl.fallback;
        sl->info.reused_frames   = 0;
        sl->info.computed_frames = (st == ORE_OK) ? s->frames : 0;
        sl->info.total_frames    = (st == ORE_OK) ? s->frames : 0;
        sl->info.gain_db         = pl.gain_db;
        sl->fin_sound            = (st == ORE_OK) ? s->sound : NULL;
        sl->fin_frames           = (st == ORE_OK) ? s->frames : 0;
        sl->fin_graphics         = (st == ORE_OK) ? s->timings.graphics : 0;
        if (st == ORE_OK && spoken >= 0) ahead_save_slot_text(sl, ore_scribe_text(s), s->text_len);
        return st;
    }

    begin_reading(s);
    if (pl.use_lock) {
        const ore_status cst = ore_scribe_set_speaker_cond(s, pl.norm_owner, fddt_4xT, fddt_T);
        if (cst != ORE_OK) {
            ahead_reset_slot_internal(s, slot, 0);
            return cst;
        }
    } else {
        scribe_clear_lock_keep_fold(s);
    }

    const double t0 = ore_now_ms();
    int          T_got = 0, ok = 0, used_gpu = 0;
#if ORE_SCRIBE_METAL
    if (sl->on_gpu && ore_scribe_uses_gpu(s) && ore_scribe_metal_can_sub(s->metal)) {
        ore_scribe_metal_batch_item item;
        memset(&item, 0, sizeof(item));
        item.slot       = slot;
        item.samples    = samples;
        item.n_samples  = n_samples;
        item.start      = pl.start;
        item.save_cache = 0;
        item.use_lock   = pl.use_lock;
        item.fddt_4xT   = fddt_4xT;
        item.fddt_T     = fddt_T;
        item.use_mouth  = pl.use_mouth;
        const int rc        = ore_scribe_metal_encode_batch_inc(s, &item, 1, 1);
        s->timings.graphics = rc > 0;
        if (rc > 0) {
            s->metal_failures     = 0;
            T_got                 = item.out_T;
            s->sound              = item.out_sound;
            s->frames             = T_got;
            s->timings.encoder_ms = ore_now_ms() - t0;
            ok                    = 1;
            used_gpu              = 1;
        } else if (rc == 0) {
            scribe_clear_lock_keep_fold(s);
            ahead_reset_slot_internal(s, slot, 0);
            return ORE_ERR_ABORTED;
        } else if (s->oom) {
            scribe_clear_lock_keep_fold(s);
            ahead_reset_slot_internal(s, slot, 0);
            return ORE_ERR_MEMORY;
        } else {
            ++s->metal_failures;
            ore_scribe_metal_close(s->metal);
            s->metal = NULL;
            ahead_reset_slot_internal(s, slot, 0);
            if (ore_scribe_stopped(s)) {
                scribe_clear_lock_keep_fold(s);
                return ORE_ERR_ABORTED;
            }
            const ore_status st = read_clip(s, samples, n_samples, NULL, 0, spoken);
            scribe_clear_lock_keep_fold(s);
            sl->info.fell_back       = 1;
            sl->info.fallback_reason = ORE_SCRIBE_AHEAD_FALLBACK_MEM;
            sl->info.reused_frames   = 0;
            sl->info.computed_frames = (st == ORE_OK) ? s->frames : 0;
            sl->info.total_frames    = (st == ORE_OK) ? s->frames : 0;
            sl->info.gain_db         = pl.gain_db;
            sl->fin_sound            = (st == ORE_OK) ? s->sound : NULL;
            sl->fin_frames           = (st == ORE_OK) ? s->frames : 0;
            sl->fin_graphics         = (st == ORE_OK) ? s->timings.graphics : 0;
            if (st == ORE_OK && spoken >= 0) ahead_save_slot_text(sl, ore_scribe_text(s), s->text_len);
            return st;
        }
    }
#endif
    if (!used_gpu) {
        const int frames = ore_mel_frames(&s->m->mel, n_samples);
        float *   mel    = need(s, &s->buf[SB_MEL], (size_t) SCRIBE_MELS * (size_t) frames);
        int       mel_ok = 0;
        if (!s->oom) {
            if (sl->mel_stream.m && sl->mel_stream.done_frames > 0) {
                mel_ok = ore_mel_stream_finish(&sl->mel_stream, samples, n_samples, mel, s->pool);
            } else {
                mel_ok = ore_mel_compute_pool(&s->m->mel, samples, n_samples, mel, s->pool);
            }
        }
        if (s->oom || !mel_ok) {
            scribe_clear_lock_keep_fold(s);
            ahead_reset_slot_internal(s, slot, 0);
            return ORE_ERR_MEMORY;
        }
        float * flat        = NULL;
        T_got               = front_end_from_mel(s, mel, frames, n_samples, &flat);
        const double t1     = ore_now_ms();
        s->timings.sound_ms = t1 - t0;
        if (s->oom) {
            scribe_clear_lock_keep_fold(s);
            ahead_reset_slot_internal(s, slot, 0);
            return ORE_ERR_MEMORY;
        }
        ok                    = (T_got > 0) ? encode_inc_cpu(s, sl, flat, T_got, pl.start, 0, &s->sound) : 1;
        s->frames             = ok ? T_got : 0;
        s->timings.encoder_ms = ore_now_ms() - t1;
    }
    scribe_clear_lock_keep_fold(s);
    ahead_reset_slot_internal(s, slot, 0);

    if (ok && T_got > 0 && spoken >= 0) {
        const double t2     = ore_now_ms();
        ok                  = write_words(s, s->sound, T_got, spoken);
        s->timings.words_ms = ore_now_ms() - t2;
    }
    if (ok) {
        if (T_got > 0 && spoken >= 0 && pl.start > 0 &&
            ahead_check_truncated(s, samples, n_samples, T_got, pl.use_lock, fddt_4xT, fddt_T, pl.use_mouth)) {
            if (pl.use_lock) {
                const ore_status cst = ore_scribe_set_speaker_cond(s, pl.norm_owner, fddt_4xT, fddt_T);
                if (cst != ORE_OK) return cst;
            } else {
                scribe_clear_lock_keep_fold(s);
            }
            const ore_status fst = read_clip(s, samples, n_samples, NULL, 0, spoken);
            scribe_clear_lock_keep_fold(s);
            sl->info.fell_back       = 1;
            sl->info.fallback_reason = ORE_SCRIBE_AHEAD_FALLBACK_TRUNCATED;
            sl->info.reused_frames   = 0;
            sl->info.computed_frames = (fst == ORE_OK) ? s->frames : 0;
            sl->info.total_frames    = (fst == ORE_OK) ? s->frames : 0;
            sl->info.gain_db         = pl.gain_db;
            sl->fin_sound            = (fst == ORE_OK) ? s->sound : NULL;
            sl->fin_frames           = (fst == ORE_OK) ? s->frames : 0;
            sl->fin_graphics         = (fst == ORE_OK) ? s->timings.graphics : 0;
            if (fst == ORE_OK) ahead_save_slot_text(sl, ore_scribe_text(s), s->text_len);
            return fst;
        }
        sl->info.fell_back       = 0;
        sl->info.fallback_reason = ORE_SCRIBE_AHEAD_REUSED;
        sl->info.reused_frames   = pl.start;
        sl->info.computed_frames = T_got - pl.start;
        sl->info.total_frames    = T_got;
        sl->info.gain_db         = pl.gain_db;
        sl->fin_sound            = s->sound;
        sl->fin_frames           = T_got;
        sl->fin_graphics         = used_gpu;
        if (spoken >= 0) ahead_save_slot_text(sl, ore_scribe_text(s), s->text_len);
        return ORE_OK;
    }
    s->text_len = 0;
    if (s->text) s->text[0] = 0;
    scribe_clear_uncertainty(s);
    return s->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
}

ore_status ore_scribe_ahead_finish_encode_slot(ore_scribe * s, int slot, const float * samples, int n_samples,
                                               int changed_from, const float * owner_emb,
                                               const float * fddt_4xT, int fddt_T) {
    if (!s) return ORE_ERR_INVALID;
    return ahead_finish_core_slot(s, slot, samples, n_samples, changed_from, owner_emb, fddt_4xT, fddt_T, -1);
}

ore_status ore_scribe_ahead_finish_encode(ore_scribe * s, const float * samples, int n_samples, int changed_from,
                                          const float * owner_emb, const float * fddt_4xT, int fddt_T) {
    return ore_scribe_ahead_finish_encode_slot(s, 0, samples, n_samples, changed_from, owner_emb, fddt_4xT, fddt_T);
}

ore_status ore_scribe_ahead_finish_slot(ore_scribe * s, int slot, const float * samples, int n_samples,
                                        int changed_from, const float * owner_emb,
                                        const float * fddt_4xT, int fddt_T, const char * language) {
    if (!s) return ORE_ERR_INVALID;
    const int spoken = language_piece(s->m, language);
    if (spoken < 0) {
        begin_reading(s);
        s->n_guess    = 0;
        s->must_speak = 0;
        return ORE_ERR_INVALID;
    }
    const ore_status st =
        ahead_finish_core_slot(s, slot, samples, n_samples, changed_from, owner_emb, fddt_4xT, fddt_T, spoken);
    s->n_guess    = 0;
    s->must_speak = 0;
    return st;
}

ore_status ore_scribe_ahead_finish(ore_scribe * s, const float * samples, int n_samples, int changed_from,
                                   const float * owner_emb, const float * fddt_4xT, int fddt_T,
                                   const char * language) {
    return ore_scribe_ahead_finish_slot(s, 0, samples, n_samples, changed_from, owner_emb, fddt_4xT, fddt_T, language);
}

ore_status ore_scribe_ahead_finish_pair_encode(ore_scribe * s,
                                               const ore_scribe_ahead_input * in0,
                                               const ore_scribe_ahead_input * in1) {
    if (!s || !in0 || !in1) return ORE_ERR_INVALID;
    const ore_scribe_ahead_input * ins[2] = { in0, in1 };
    const int want_gpu = ore_scribe_uses_gpu(s)
#if ORE_SCRIBE_METAL
                         && ore_scribe_metal_can_sub(s->metal)
#endif
        ;
    ahead_plan pl[2];
    for (int k = 0; k < 2; ++k) {
        memset(&s->ahead[k].info, 0, sizeof(s->ahead[k].info));
        if (!ahead_plan_slot(s, k, ins[k]->samples, ins[k]->n_samples, ins[k]->changed_from,
                             ins[k]->owner_emb, ins[k]->fddt_4xT, ins[k]->fddt_T, want_gpu, &pl[k])) {
            begin_reading(s);
            return ORE_ERR_INVALID;
        }
    }
    if (ore_scribe_stopped(s)) {
        begin_reading(s);
        return ORE_ERR_ABORTED;
    }

    const int same_owner_ok =
        (!pl[0].use_lock || !pl[1].use_lock || owners_close(pl[0].norm_owner, pl[1].norm_owner));
#if ORE_SCRIBE_METAL
    if (want_gpu && same_owner_ok && pl[0].T > 0 && pl[1].T > 0) {
        begin_reading(s);
        if (pl[0].use_lock || pl[1].use_lock) {
            const int li = pl[0].use_lock ? 0 : 1;
            const ore_status cst = ore_lock_set_cond(&s->lock, pl[li].norm_owner, NULL, 0, 0, 1);
            if (cst != ORE_OK) return cst;
        } else {
            scribe_clear_lock_keep_fold(s);
        }
        ore_scribe_metal_batch_item items[2];
        memset(items, 0, sizeof(items));
        for (int k = 0; k < 2; ++k) {
            items[k].slot       = k;
            items[k].samples    = ins[k]->samples;
            items[k].n_samples  = ins[k]->n_samples;
            items[k].start      = (pl[k].fallback == ORE_SCRIBE_AHEAD_REUSED) ? pl[k].start : 0;
            items[k].save_cache = 0;
            items[k].use_lock   = pl[k].use_lock;
            items[k].fddt_4xT   = ins[k]->fddt_4xT;
            items[k].fddt_T     = ins[k]->fddt_T;
            items[k].use_mouth  = pl[k].use_mouth;
        }
        const double t0 = ore_now_ms();
        const int    rc = ore_scribe_metal_encode_batch_inc(s, items, 2, 1);
        scribe_clear_lock_keep_fold(s);
        for (int k = 0; k < 2; ++k) ahead_reset_slot_internal(s, k, 0);
        if (rc > 0) {
            s->metal_failures     = 0;
            s->timings.graphics   = 1;
            s->timings.encoder_ms = ore_now_ms() - t0;
            s->sound              = items[0].out_sound;
            s->frames             = items[0].out_T;
            for (int k = 0; k < 2; ++k) {
                ore_scribe_ahead_slot * sl = &s->ahead[k];
                const int st_k = items[k].start;
                sl->info.fell_back       = (pl[k].fallback != ORE_SCRIBE_AHEAD_REUSED) ? 1 : 0;
                sl->info.fallback_reason = pl[k].fallback;
                sl->info.reused_frames   = st_k;
                sl->info.computed_frames = items[k].out_T - st_k;
                sl->info.total_frames    = items[k].out_T;
                sl->info.gain_db         = pl[k].gain_db;
                sl->fin_sound            = items[k].out_sound;
                sl->fin_frames           = items[k].out_T;
                sl->fin_graphics         = 1;
            }
            return ORE_OK;
        }
        if (rc == 0) return ORE_ERR_ABORTED;
        if (s->oom) return ORE_ERR_MEMORY;
    }
#else
    (void) same_owner_ok;
#endif
    // Fallback path (CPU backend, short/empty slot, or distinct owners): encode sequentially
    // and keep an owned copy of slot 0's sound so both slots can be decoded in any order.
    const ore_status st0 = ore_scribe_ahead_finish_encode_slot(s, 0, in0->samples, in0->n_samples, in0->changed_from,
                                                               in0->owner_emb, in0->fddt_4xT, in0->fddt_T);
    if (st0 != ORE_OK) return st0;
    const size_t n0 = (size_t) s->ahead[0].fin_frames * (size_t) s->m->w_width;
    if (n0 > 0 && s->ahead[0].fin_sound) {
        s->oom = 0;
        float * cp0 = need(s, &s->ahead[0].fin_sound_cpu, n0);
        if (s->oom) return ORE_ERR_MEMORY;
        memcpy(cp0, s->ahead[0].fin_sound, n0 * sizeof(float));
        s->ahead[0].fin_sound    = cp0;
        s->ahead[0].fin_graphics = 0;
    }
    const double enc0 = s->timings.encoder_ms;
    const ore_status st1 = ore_scribe_ahead_finish_encode_slot(s, 1, in1->samples, in1->n_samples, in1->changed_from,
                                                               in1->owner_emb, in1->fddt_4xT, in1->fddt_T);
    s->timings.encoder_ms += enc0;
    return st1;
}

ore_status ore_scribe_ahead_decode_slot(ore_scribe * s, int slot, const char * language) {
    if (!s || slot < 0 || slot >= ORE_SCRIBE_AHEAD_SLOTS) return ORE_ERR_INVALID;
    const int spoken = language_piece(s->m, language);
    if (spoken < 0) {
        s->n_guess    = 0;
        s->must_speak = 0;
        scribe_clear_uncertainty(s);
        return ORE_ERR_INVALID;
    }
    ore_scribe_ahead_slot * sl = &s->ahead[slot];
    s->hit_limit               = 0;
    s->text_len                = 0;
    s->last_scores             = NULL;
    scribe_clear_uncertainty(s);
    if (s->text) s->text[0] = 0;
    if (sl->fin_text) sl->fin_text[0] = 0;
    s->timings.pieces   = 0;
    s->timings.rounds   = 0;
    s->timings.words_ms = 0.0;
    if (sl->fin_frames <= 0 || !sl->fin_sound) {
        s->n_guess    = 0;
        s->must_speak = 0;
        return ORE_OK;
    }
    s->sound            = sl->fin_sound;
    s->frames           = sl->fin_frames;
    s->timings.graphics = sl->fin_graphics;
#if ORE_SCRIBE_METAL
    if (sl->fin_graphics && s->metal) {
        ore_scribe_metal_select_cross_slot(s->metal, slot);
    }
#endif
    const double t2     = ore_now_ms();
    const int    ok     = write_words(s, s->sound, s->frames, spoken);
    s->timings.words_ms = ore_now_ms() - t2;
    s->n_guess          = 0;
    s->must_speak       = 0;
    if (ok) {
        if (!ahead_save_slot_text(sl, ore_scribe_text(s), s->text_len)) return ORE_ERR_MEMORY;
        return ORE_OK;
    }
    s->text_len = 0;
    if (s->text) s->text[0] = 0;
    scribe_clear_uncertainty(s);
    return s->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
}

ore_status ore_scribe_ahead_finish_pair(ore_scribe * s,
                                        const ore_scribe_ahead_input * in0,
                                        const ore_scribe_ahead_input * in1,
                                        const char * language) {
    if (!s || !in0 || !in1) return ORE_ERR_INVALID;
    const int spoken = language_piece(s->m, language);
    if (spoken < 0) {
        begin_reading(s);
        s->n_guess    = 0;
        s->must_speak = 0;
        return ORE_ERR_INVALID;
    }
    const ore_scribe_ahead_input * ins[2] = { in0, in1 };
    const int saved_guess_n    = s->n_guess;
    const int saved_must_speak = s->must_speak;
    const ore_status est       = ore_scribe_ahead_finish_pair_encode(s, in0, in1);
    if (est != ORE_OK) {
        s->n_guess    = 0;
        s->must_speak = 0;
        return est;
    }
    double enc_ms = s->timings.encoder_ms;
    int    trunc[2] = { 0, 0 };
    int    use_lock[2] = { 0, 0 };
    float  norm_owner[2][SPK_DIM];
    int    use_mouth[2] = { 0, 0 };
    for (int k = 0; k < 2; ++k) {
        ahead_resolve_lock(s, ins[k]->owner_emb, ins[k]->fddt_4xT, ins[k]->fddt_T, &use_lock[k], norm_owner[k]);
        use_mouth[k] = use_lock[k] && s->mouth != NULL && s->mouth_state.P > 0 && s->mouth_state.any_face;
    }

    // Decode slot 1 first, then restore guess/must_speak and decode slot 0 so both use dec_cross_slot[k]
    // before any truncation retry can overwrite Metal scratch.
    const ore_status st1 = ore_scribe_ahead_decode_slot(s, 1, language);
    if (st1 != ORE_OK) return st1;
    double w_ms = s->timings.words_ms;
    if (!s->ahead[1].info.fell_back && s->ahead[1].info.reused_frames > 0) {
        trunc[1] = ahead_check_truncated(s, in1->samples, in1->n_samples, s->ahead[1].fin_frames,
                                         use_lock[1], in1->fddt_4xT, in1->fddt_T, use_mouth[1]);
    }
    s->n_guess    = saved_guess_n;
    s->must_speak = saved_must_speak;
    const ore_status st0 = ore_scribe_ahead_decode_slot(s, 0, language);
    if (st0 != ORE_OK) return st0;
    w_ms += s->timings.words_ms;
    if (!s->ahead[0].info.fell_back && s->ahead[0].info.reused_frames > 0) {
        trunc[0] = ahead_check_truncated(s, in0->samples, in0->n_samples, s->ahead[0].fin_frames,
                                         use_lock[0], in0->fddt_4xT, in0->fddt_T, use_mouth[0]);
    }

    const int limit0 = s->hit_limit;
    // Re-read any truncated slot cleanly in full (slot 1 first, then slot 0).
    for (int k = 1; k >= 0; --k) {
        if (!trunc[k]) continue;
        ore_scribe_ahead_slot * sl = &s->ahead[k];
        // When only slot 1 is retried, preserve slot 0's recorded uncertainty.
        ore_scribe_token_uncertainty * saved_unc_out = NULL;
        int *                          saved_unc_cnt = NULL;
        int                            saved_unc_cap = 0, saved_unc_wr = 0;
        const int                      preserve_unc  = (k == 1 && !trunc[0] && s->unc_out != NULL);
        if (preserve_unc) {
            saved_unc_out  = s->unc_out;
            saved_unc_cnt  = s->unc_count;
            saved_unc_cap  = s->unc_cap;
            saved_unc_wr   = s->unc_written;
            s->unc_out     = NULL;
            s->unc_count   = NULL;
            s->unc_cap     = 0;
            s->unc_written = 0;
        }
        s->n_guess                 = saved_guess_n;
        s->must_speak              = saved_must_speak;
        if (use_lock[k]) {
            const ore_status cst = ore_scribe_set_speaker_cond(s, norm_owner[k], ins[k]->fddt_4xT, ins[k]->fddt_T);
            if (cst != ORE_OK) {
                if (preserve_unc) {
                    s->unc_out     = saved_unc_out;
                    s->unc_count   = saved_unc_cnt;
                    s->unc_cap     = saved_unc_cap;
                    s->unc_written = saved_unc_wr;
                }
                s->n_guess = 0; s->must_speak = 0; return cst;
            }
        } else {
            scribe_clear_lock_keep_fold(s);
        }
        const ore_status fst = read_clip(s, ins[k]->samples, ins[k]->n_samples, NULL, 0, spoken);
        scribe_clear_lock_keep_fold(s);
        if (preserve_unc) {
            s->unc_out     = saved_unc_out;
            s->unc_count   = saved_unc_cnt;
            s->unc_cap     = saved_unc_cap;
            s->unc_written = saved_unc_wr;
        }
        s->n_guess    = 0;
        s->must_speak = 0;
        if (fst != ORE_OK) return fst;
        enc_ms                  += s->timings.encoder_ms;
        w_ms                    += s->timings.words_ms;
        sl->info.fell_back       = 1;
        sl->info.fallback_reason = ORE_SCRIBE_AHEAD_FALLBACK_TRUNCATED;
        sl->info.reused_frames   = 0;
        sl->info.computed_frames = s->frames;
        sl->info.total_frames    = s->frames;
        sl->fin_sound            = s->sound;
        sl->fin_frames           = s->frames;
        sl->fin_graphics         = s->timings.graphics;
        if (!ahead_save_slot_text(sl, ore_scribe_text(s), s->text_len)) return ORE_ERR_MEMORY;
    }
    // Keep ore_scribe_text(s) == slot 0 even if only slot 1 was retried.
    if (trunc[1] && !trunc[0]) {
        s->hit_limit = limit0;
        s->text_len  = 0;
        if (s->text) s->text[0] = 0;
        const char * t0 = ore_scribe_ahead_slot_text(s, 0);
        if (t0 && t0[0] && !text_add(s, t0, strlen(t0))) return ORE_ERR_MEMORY;
    }
    s->timings.encoder_ms = enc_ms;
    s->timings.words_ms   = w_ms;
    return ORE_OK;
}
