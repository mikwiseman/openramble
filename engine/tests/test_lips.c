// test_lips.c - verifies ore_lips without external weights.
//
// Builds a small synthetic FLARE-architecture GGUF file ("flare-lips") in both
// F32 and Q8_0 formats, checks:
// 1. Exact agreement against an independent double-precision reference of the
//    ConvNeXt visual front ends, join, bidirectional Conformer, and Transformer
//    decoder.
// 2. Bit-identical results across kernel tables ("generic", "neon", etc.) and
//    thread counts (1 vs 3).
// 3. Running in pieces:
//    - Incremental front-end feeding (ore_lips_begin / ore_lips_feed /
//      ore_lips_finish) in irregular chunks gives bit-identical output to
//      ore_lips_encode at once.
//    - Independent split calls to ore_lips_encode(part1) and
//      ore_lips_encode(part2) do NOT equal ore_lips_encode(whole), confirming
//      that the bidirectional Conformer requires full-sequence context.
// 4. Broken files are refused: missing file, bad architecture, truncated file,
//    missing tensor, wrong tensor type, wrong shape, bad arguments.
// 5. Abort callback, OOM injection recovery, trim recovery.
// 6. One person's part: it computes what a reader with the same changes in its
//    own weights computes, comes off without a trace, reads the kept rows like
//    the film, and is refused when broken or learned on another reader.
// 7. On Apple silicon macOS with Metal: GPU visual front end agrees with CPU
//    and falls back cleanly to bit-identical CPU when GPU is disabled.
#include "../src/ore_base.h"
#include "../src/ore_kernels.h"

#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Wrap allocations to test OOM refusal cleanly, matching test_ear.c.
static long refuse_at = -1, asked;
static int  refused(void) { return asked++ == refuse_at; }
static void * test_alloc(size_t n) { return refused() ? NULL : ore_alloc(n); }
static void * test_calloc(size_t a, size_t b) { return refused() ? NULL : calloc(a, b); }
static void * test_realloc(void * p, size_t n) { return refused() ? NULL : realloc(p, n); }
static int    test_reserve(ore_qact * a, int rows, int n, int block) {
    return refused() ? 0 : ore_qact_reserve(a, rows, n, block);
}
#define ore_alloc test_alloc
#define ore_qact_reserve test_reserve
#define calloc test_calloc
#define realloc test_realloc
#include "../src/ore_lips.c"
#include "mapped_pages.h"
#undef ore_alloc
#undef ore_qact_reserve
#undef calloc
#undef realloc

static int failures = 0;
#define CHECK(cond, ...)                    \
    do {                                    \
        if (!(cond)) {                      \
            printf("FAILED: " __VA_ARGS__); \
            printf("\n");                   \
            ++failures;                     \
        }                                   \
    } while (0)

static uint32_t rng = 0x51a7c0deu;
static uint32_t rnd_u32(void) {
    rng = rng * 1664525u + 1013904223u;
    return rng >> 8;
}
static float rnd_f(void) {
    float s = 0;
    for (int i = 0; i < 4; ++i) s += (float) rnd_u32() * (1.0f / 16777216.0f);
    return (s - 2.0f) * 1.4f;
}

// ---- synthetic small FLARE network -----------------------------------------

typedef struct {
    char      name[96];
    int       n_in, n_out; // GGUF dims[0], dims[1]
    uint32_t  type;
    double *  v;           // dequantized values, row-major [n_out][n_in]
    uint8_t * raw;
    size_t    bytes;
} tdesc;

typedef struct {
    tdesc t[512];
    int   n;
    int   c[4], k[4];
    int   D, FF, enc_layers, heads, kv, hd, conv_k;
    int   dec_layers, dec_ff, dec_heads, vocab;
} net;

static tdesc * find_t(const net * w, const char * name) {
    for (int i = 0; i < w->n; ++i) {
        if (strcmp(w->t[i].name, name) == 0) return (tdesc *) &w->t[i];
    }
    printf("missing test tensor %s\n", name);
    exit(2);
}

static tdesc * add_t(net * w, const char * name, int n_in, int n_out, uint32_t type, double spread, double level) {
    tdesc * t = &w->t[w->n++];
    snprintf(t->name, sizeof(t->name), "%s", name);
    t->n_in  = n_in;
    t->n_out = n_out;
    t->type  = type;
    const size_t cnt = (size_t) n_in * (size_t) n_out;
    // The second half stays zero, except where a lesson adds it after a norm (see d_rms).
    t->v             = (double *) calloc(2 * cnt, sizeof(double));
    t->bytes         = type == ORE_T_F32 ? cnt * 4 : type == ORE_T_F16 ? cnt * 2 : (cnt / 32) * 34;
    t->raw           = (uint8_t *) malloc(t->bytes);
    if (type == ORE_T_F32) {
        for (size_t i = 0; i < cnt; ++i) {
            const float f = (float) (level + spread * rnd_f());
            memcpy(t->raw + 4 * i, &f, 4);
            t->v[i] = f;
        }
    } else if (type == ORE_T_F16) {
        for (size_t i = 0; i < cnt; ++i) {
            const uint16_t h = ore_f32_to_f16((float) (level + spread * rnd_f()));
            memcpy(t->raw + 2 * i, &h, 2);
            t->v[i] = ore_f16_to_f32(h);
        }
    } else {
        for (size_t b = 0; b < cnt / 32; ++b) {
            uint8_t *      p = t->raw + b * 34;
            const uint16_t h = ore_f32_to_f16((float) (spread * 3.0 / 127.0));
            memcpy(p, &h, 2);
            for (int i = 0; i < 32; ++i) {
                const float x   = rnd_f() * 40.0f;
                const int   q   = (int) ORE_MAX(-127.0f, ORE_MIN(127.0f, x));
                p[2 + i]        = (uint8_t) (int8_t) q;
                t->v[b * 32 + i] = (double) ore_f16_to_f32(h) * q;
            }
        }
    }
    return t;
}

static void add_lin(net * w, const char * p, const char * n, int in, int out, uint32_t type, int bias) {
    char s[96];
    snprintf(s, sizeof(s), "%s%s.weight", p, n);
    add_t(w, s, in, out, type, 0.5 / sqrt((double) in), 0.0);
    if (bias) {
        snprintf(s, sizeof(s), "%s%s.bias", p, n);
        add_t(w, s, out, 1, ORE_T_F32, 0.05, 0.0);
    }
}

static void add_vec(net * w, const char * p, const char * n, int len, double spread, double level) {
    char s[96];
    snprintf(s, sizeof(s), "%s%s", p, n);
    add_t(w, s, len, 1, ORE_T_F32, spread, level);
}

static void add_eye(net * w, const char * p, uint32_t mtype) {
    char s[96];
    snprintf(s, sizeof(s), "%sstem.weight", p);
    add_t(w, s, LIPS_STEM_IN, w->c[0], ORE_T_F32, 0.1, 0.0);
    add_vec(w, p, "stem_norm.weight", w->c[0], 0.1, 1.0);
    add_vec(w, p, "stem_norm.bias", w->c[0], 0.05, 0.0);
    for (int st = 0; st < 4; ++st) {
        if (st > 0) {
            snprintf(s, sizeof(s), "%sdown.%d.", p, st);
            add_vec(w, s, "norm.weight", w->c[st - 1], 0.1, 1.0);
            add_vec(w, s, "norm.bias", w->c[st - 1], 0.05, 0.0);
            add_lin(w, s, "conv", 4 * w->c[st - 1], w->c[st], mtype, 1);
        }
        for (int b = 0; b < 2; ++b) {
            snprintf(s, sizeof(s), "%sstages.%d.%d.", p, st, b);
            char dw[96];
            snprintf(dw, sizeof(dw), "%sdwconv.weight", s);
            add_t(w, dw, w->c[st], w->k[st] * w->k[st], ORE_T_F32, 0.15, 0.0);
            add_vec(w, s, "dwconv.bias", w->c[st], 0.05, 0.0);
            add_vec(w, s, "norm.weight", w->c[st], 0.1, 1.0);
            add_vec(w, s, "norm.bias", w->c[st], 0.05, 0.0);
            add_vec(w, s, "gamma", w->c[st], 0.1, 0.2);
            add_lin(w, s, "pwconv1", w->c[st], 4 * w->c[st], mtype, 1);
            add_lin(w, s, "pwconv2", 4 * w->c[st], w->c[st], mtype, 1);
        }
    }
    add_vec(w, p, "norm.weight", w->D, 0.1, 1.0);
    add_vec(w, p, "norm.bias", w->D, 0.05, 0.0);
    add_lin(w, p, "proj", w->D, w->D, mtype, 1);
}

static void add_dec_att(net * w, const char * p, const char * n, uint32_t mtype) {
    char s[96];
    snprintf(s, sizeof(s), "%s%s.", p, n);
    add_lin(w, s, "q_proj", w->D, w->D, mtype, 1);
    add_lin(w, s, "k_proj", w->D, w->D, mtype, 1);
    add_lin(w, s, "v_proj", w->D, w->D, mtype, 1);
    add_lin(w, s, "out_proj", w->D, w->D, mtype, 1);
    snprintf(s, sizeof(s), "%s%s_layer_norm.", p, n);
    add_vec(w, s, "weight", w->D, 0.1, 1.0);
    add_vec(w, s, "bias", w->D, 0.05, 0.0);
}

static net * make_net(uint32_t mtype) {
    net * w      = (net *) calloc(1, sizeof(*w));
    w->c[0]      = 32;
    w->c[1]      = 32;
    w->c[2]      = 32;
    w->c[3]      = 64;
    w->k[0]      = 7;
    w->k[1]      = 7;
    w->k[2]      = 5;
    w->k[3]      = 3;
    w->D         = 64;
    w->FF        = 128;
    w->enc_layers = 2;
    w->heads     = 2;
    w->kv        = 1;
    w->hd        = 32;
    w->conv_k    = 5;
    w->dec_layers = 2;
    w->dec_ff    = 128;
    w->dec_heads = 2;
    w->vocab     = 48;

    add_eye(w, "face.", mtype);
    add_eye(w, "lip.", mtype);
    add_vec(w, "", "layer_norm.weight", 3 * w->D, 0.1, 1.0);
    add_vec(w, "", "layer_norm.bias", 3 * w->D, 0.05, 0.0);
    add_lin(w, "", "post_extract_proj", 3 * w->D, w->D, mtype, 1);

    char s[96];
    for (int i = 0; i < w->enc_layers; ++i) {
        snprintf(s, sizeof(s), "enc.%d.", i);
        add_vec(w, s, "input_layernorm1.weight", w->D, 0.1, 1.0);
        add_vec(w, s, "input_layernorm2.weight", w->D, 0.1, 1.0);
        add_vec(w, s, "input_layernorm3.weight", w->D, 0.1, 1.0);
        add_vec(w, s, "post_layernorm.weight", w->D, 0.1, 1.0);
        add_vec(w, s, "conv.net.0.weight", w->D, 0.1, 1.0);
        add_vec(w, s, "conv.net.6.weight", w->D, 0.1, 1.0);
        char dw[96];
        snprintf(dw, sizeof(dw), "%sconv.net.4.conv.weight", s);
        add_t(w, dw, w->D, w->conv_k, ORE_T_F32, 0.15, 0.0);
        add_vec(w, s, "conv.net.4.conv.bias", w->D, 0.05, 0.0);
        add_lin(w, s, "conv.net.1", w->D, 2 * w->D, mtype, 1);
        add_lin(w, s, "conv.net.8", w->D, w->D, mtype, 1);
        add_lin(w, s, "self_attn.q_proj", w->D, w->D, mtype, 1);
        add_lin(w, s, "self_attn.k_proj", w->D, w->kv * w->hd, mtype, 1);
        add_lin(w, s, "self_attn.v_proj", w->D, w->kv * w->hd, mtype, 1);
        add_lin(w, s, "self_attn.o_proj", w->D, w->D, mtype, 0);
        add_lin(w, s, "mlp1.gate_proj", w->D, w->FF, mtype, 0);
        add_lin(w, s, "mlp1.up_proj", w->D, w->FF, mtype, 0);
        add_lin(w, s, "mlp1.down_proj", w->FF, w->D, mtype, 0);
        add_lin(w, s, "mlp2.gate_proj", w->D, w->FF, mtype, 0);
        add_lin(w, s, "mlp2.up_proj", w->D, w->FF, mtype, 0);
        add_lin(w, s, "mlp2.down_proj", w->FF, w->D, mtype, 0);
    }
    for (int i = 0; i < w->dec_layers; ++i) {
        snprintf(s, sizeof(s), "dec.%d.", i);
        add_dec_att(w, s, "self_attn", mtype);
        add_dec_att(w, s, "encoder_attn", mtype);
        add_lin(w, s, "fc1", w->D, w->dec_ff, mtype, 1);
        add_lin(w, s, "fc2", w->dec_ff, w->D, mtype, 1);
        add_vec(w, s, "final_layer_norm.weight", w->D, 0.1, 1.0);
        add_vec(w, s, "final_layer_norm.bias", w->D, 0.05, 0.0);
    }
    add_vec(w, "dec.", "layer_norm.weight", w->D, 0.1, 1.0);
    add_vec(w, "dec.", "layer_norm.bias", w->D, 0.05, 0.0);
    add_t(w, "dec.embed_tokens.weight", w->D, w->vocab, ORE_T_F32, 0.4, 0.0);
    return w;
}

static void free_net(net * w) {
    for (int i = 0; i < w->n; ++i) {
        free(w->t[i].v);
        free(w->t[i].raw);
    }
    free(w);
}

typedef struct { uint8_t * p; size_t n, cap; } bytes;
static void put_b(bytes * b, const void * p, size_t n) {
    if (b->n + n > b->cap) {
        b->cap = 2 * (b->n + n);
        b->p   = (uint8_t *) realloc(b->p, b->cap);
    }
    memcpy(b->p + b->n, p, n);
    b->n += n;
}
static void put8(bytes * b, uint8_t v) { put_b(b, &v, 1); }
static void put32(bytes * b, uint32_t v) { put_b(b, &v, 4); }
static void putf32(bytes * b, float v) { put_b(b, &v, 4); }
static void put64(bytes * b, uint64_t v) { put_b(b, &v, 8); }
static void put_str(bytes * b, const char * s) { put64(b, strlen(s)); put_b(b, s, strlen(s)); }

static bytes serialize_vocab(const net * w, const char * arch, int include_vocab, int bad_dict_n, int bad_spm_scores,
                             int misalign_second, size_t * header_out) {
    bytes b = { NULL, 0, 0 };
    put_b(&b, "GGUF", 4);
    put32(&b, 3);
    put64(&b, (uint64_t) w->n);
    put64(&b, include_vocab ? 16 : 4);
    put_str(&b, "general.architecture"); put32(&b, 8); put_str(&b, arch);
    put_str(&b, "general.alignment");    put32(&b, 4); put32(&b, 64);
    put_str(&b, "flare.head_dim");       put32(&b, 4); put32(&b, (uint32_t) w->hd);
    put_str(&b, "flare.dec_heads");      put32(&b, 4); put32(&b, (uint32_t) w->dec_heads);
    if (include_vocab) {
        const int dict_n = bad_dict_n ? w->vocab - 1 : w->vocab;
        put_str(&b, "flare.dict.pieces");
        put32(&b, 9); put32(&b, 8); put64(&b, (uint64_t) dict_n);
        for (int i = 0; i < dict_n; ++i) {
            char tok[32];
            if (i == 0) snprintf(tok, sizeof(tok), "<s>");
            else if (i == 1) snprintf(tok, sizeof(tok), "<pad>");
            else if (i == 2) snprintf(tok, sizeof(tok), "</s>");
            else if (i == 3) snprintf(tok, sizeof(tok), "<unk>");
            else snprintf(tok, sizeof(tok), "\xE2\x96\x81w%d", i);
            put_str(&b, tok);
        }
        static const char * const spm_p[5] = { "<unk>", "<s>", "</s>", ("\xE2\x96\x81" "cat"), "s" };
        static const float        spm_s[5] = { 0.0f, 0.0f, 0.0f, -2.25f, -3.5f };
        static const uint32_t     spm_t[5] = { 2u, 3u, 3u, 1u, 1u };
        put_str(&b, "flare.spm.pieces");
        put32(&b, 9); put32(&b, 8); put64(&b, 5);
        for (int i = 0; i < 5; ++i) put_str(&b, spm_p[i]);
        put_str(&b, "flare.spm.scores");
        put32(&b, 9); put32(&b, 6); put64(&b, bad_spm_scores ? 4 : 5);
        for (int i = 0; i < (bad_spm_scores ? 4 : 5); ++i) putf32(&b, spm_s[i]);
        put_str(&b, "flare.spm.types");
        put32(&b, 9); put32(&b, 4); put64(&b, 5);
        for (int i = 0; i < 5; ++i) put32(&b, spm_t[i]);
        put_str(&b, "flare.spm.model_type");                 put32(&b, 4); put32(&b, 1u);
        put_str(&b, "flare.spm.unk_id");                     put32(&b, 4); put32(&b, 0u);
        put_str(&b, "flare.spm.byte_fallback");              put32(&b, 7); put8(&b, 0u);
        put_str(&b, "flare.spm.add_dummy_prefix");           put32(&b, 7); put8(&b, 1u);
        put_str(&b, "flare.spm.remove_extra_whitespaces");   put32(&b, 7); put8(&b, 1u);
        put_str(&b, "flare.spm.escape_whitespaces");         put32(&b, 7); put8(&b, 1u);
        put_str(&b, "flare.spm.treat_whitespace_as_suffix"); put32(&b, 7); put8(&b, 0u);
        put_str(&b, "flare.spm.normalizer_name");            put32(&b, 8); put_str(&b, "nmt_nfkc");
    }
    uint64_t at = 0;
    for (int i = 0; i < w->n; ++i) {
        const tdesc * t = &w->t[i];
        put_str(&b, t->name);
        put32(&b, t->n_out > 1 ? 2 : 1);
        put64(&b, (uint64_t) t->n_in);
        if (t->n_out > 1) put64(&b, (uint64_t) t->n_out);
        put32(&b, t->type);
        const uint64_t off = (misalign_second && i == 1) ? at + 4 : at;
        put64(&b, off);
        at += (t->bytes + 63) / 64 * 64;
    }
    const uint8_t zero[64] = { 0 };
    put_b(&b, zero, (64 - b.n % 64) % 64);
    if (header_out) *header_out = b.n;
    for (int i = 0; i < w->n; ++i) {
        put_b(&b, w->t[i].raw, w->t[i].bytes);
        put_b(&b, zero, (64 - w->t[i].bytes % 64) % 64);
    }
    if (misalign_second) put_b(&b, zero, 64);
    return b;
}

static bytes serialize(const net * w, const char * arch, size_t * header_out) {
    return serialize_vocab(w, arch, 0, 0, 0, 0, header_out);
}

static int write_all(const char * path, const uint8_t * p, size_t n) {
    FILE * f = fopen(path, "wb");
    if (!f) return 0;
    const size_t w = fwrite(p, 1, n, f);
    return fclose(f) == 0 && w == n;
}

// ---- double-precision reference implementation -----------------------------

static double * droom(size_t n) { return (double *) calloc(n, sizeof(double)); }

static void d_ln(const double * x, double * y, int n, const double * g, const double * b, double eps) {
    double m = 0, v = 0;
    for (int i = 0; i < n; ++i) m += x[i];
    m /= n;
    for (int i = 0; i < n; ++i) v += (x[i] - m) * (x[i] - m);
    const double inv = 1.0 / sqrt(v / n + eps);
    for (int i = 0; i < n; ++i) y[i] = (x[i] - m) * inv * g[i] + b[i];
}

static void d_rms(const double * x, double * y, const double * w, int rows, int D) {
    for (int t = 0; t < rows; ++t) {
        double s = 0;
        for (int i = 0; i < D; ++i) s += x[(size_t) t * D + i] * x[(size_t) t * D + i];
        const double inv = 1.0 / sqrt(s / D + 1e-6);
        for (int i = 0; i < D; ++i) y[(size_t) t * D + i] = x[(size_t) t * D + i] * inv * w[i] + w[D + i];
    }
}

static void d_mul(const double * w, const double * b, int in, int out, const double * x, int rows, double * y) {
    for (int r = 0; r < rows; ++r) {
        for (int o = 0; o < out; ++o) {
            double s = b ? b[o] : 0.0;
            for (int i = 0; i < in; ++i) s += w[(size_t) o * in + i] * x[(size_t) r * in + i];
            y[(size_t) r * out + o] = s;
        }
    }
}

static double d_gelu(double x) { return 0.5 * x * (1.0 + erf(x * 0.7071067811865475)); }
static double d_silu(double x) { return x / (1.0 + exp(-x)); }

static void d_see(const net * w, const char * p, const uint8_t * pic, int T, double * out) {
    static const int S[4] = { 22, 11, 6, 3 };
    char nm[96];
    double * crop = droom((size_t) T * 88 * 88);
    for (int t = 0; t < T; ++t)
        for (int v = 0; v < 88; ++v)
            for (int u = 0; u < 88; ++u)
                crop[((size_t) t * 88 + v) * 88 + u] = ((double) pic[((size_t) t * 96 + v + 4) * 96 + u + 4] / 255.0 - 0.421) / 0.165;

    size_t big = (size_t) T * 22 * 22 * (size_t) ORE_MAX(4 * w->c[0], w->D);
    double * x = droom(big), * y = droom(big), * z = droom(big);
    for (int t = 0; t < T; ++t)
        for (int v = 0; v < 22; ++v)
            for (int u = 0; u < 22; ++u) {
                double * o = y + ((size_t) t * 484 + v * 22 + u) * 80;
                for (int d = 0; d < 5; ++d) {
                    int g = t + d - 2;
                    for (int i = 0; i < 4; ++i)
                        for (int j = 0; j < 4; ++j)
                            o[d * 16 + i * 4 + j] = (g < 0 || g >= T) ? 0.0 : crop[((size_t) g * 88 + v * 4 + i) * 88 + u * 4 + j];
                }
            }
    snprintf(nm, sizeof(nm), "%sstem.weight", p);
    d_mul(find_t(w, nm)->v, NULL, 80, w->c[0], y, T * 484, z);
    snprintf(nm, sizeof(nm), "%sstem_norm.weight", p); const double * sg = find_t(w, nm)->v;
    snprintf(nm, sizeof(nm), "%sstem_norm.bias", p);   const double * sb = find_t(w, nm)->v;
    for (int i = 0; i < T * 484; ++i) d_ln(z + (size_t) i * w->c[0], x + (size_t) i * w->c[0], w->c[0], sg, sb, 1e-6);

    for (int st = 0; st < 4; ++st) {
        int sw = S[st], c = w->c[st], k = w->k[st], h = k / 2;
        if (st > 0) {
            int ow = S[st - 1], oc = w->c[st - 1], pad = (st == 2);
            snprintf(nm, sizeof(nm), "%sdown.%d.norm.weight", p, st); const double * dg = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sdown.%d.norm.bias", p, st);   const double * db = find_t(w, nm)->v;
            for (int i = 0; i < T * ow * ow; ++i) d_ln(x + (size_t) i * oc, y + (size_t) i * oc, oc, dg, db, 1e-6);
            for (int t = 0; t < T; ++t)
                for (int v = 0; v < sw; ++v)
                    for (int u = 0; u < sw; ++u)
                        for (int q = 0; q < 4; ++q) {
                            int yy = v * 2 - pad + q / 2, xx = u * 2 - pad + q % 2;
                            double * o = z + (((size_t) t * sw * sw + v * sw + u) * 4 + q) * oc;
                            if (yy < 0 || xx < 0 || yy >= ow || xx >= ow) memset(o, 0, sizeof(double) * (size_t) oc);
                            else memcpy(o, y + ((size_t) t * ow * ow + yy * ow + xx) * oc, sizeof(double) * (size_t) oc);
                        }
            snprintf(nm, sizeof(nm), "%sdown.%d.conv.weight", p, st); const double * cw = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sdown.%d.conv.bias", p, st);   const double * cb = find_t(w, nm)->v;
            d_mul(cw, cb, 4 * oc, c, z, T * sw * sw, x);
        }
        for (int b = 0; b < 2; ++b) {
            char bp[96];
            snprintf(bp, sizeof(bp), "%sstages.%d.%d.", p, st, b);
            snprintf(nm, sizeof(nm), "%sdwconv.weight", bp); const double * dw = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sdwconv.bias", bp);   const double * dwb = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%snorm.weight", bp);   const double * ng = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%snorm.bias", bp);     const double * nb = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sgamma", bp);         const double * gm = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%spwconv1.weight", bp); const double * u1 = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%spwconv1.bias", bp);   const double * b1 = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%spwconv2.weight", bp); const double * u2 = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%spwconv2.bias", bp);   const double * b2 = find_t(w, nm)->v;
            int rows = T * sw * sw;
            for (int f = 0; f < T; ++f)
                for (int py = 0; py < sw; ++py)
                    for (int px = 0; px < sw; ++px) {
                        double tmp[LIPS_MAX_DIM];
                        for (int ch = 0; ch < c; ++ch) {
                            double acc = dwb[ch];
                            for (int vv = 0; vv < k; ++vv)
                                for (int uu = 0; uu < k; ++uu) {
                                    int yy = py + vv - h, xx = px + uu - h;
                                    if (yy >= 0 && xx >= 0 && yy < sw && xx < sw)
                                        acc += dw[(vv * k + uu) * c + ch] * x[((size_t) f * sw * sw + yy * sw + xx) * c + ch];
                                }
                            tmp[ch] = acc;
                        }
                        d_ln(tmp, y + ((size_t) f * sw * sw + py * sw + px) * c, c, ng, nb, 1e-6);
                    }
            d_mul(u1, b1, c, 4 * c, y, rows, z);
            for (size_t i = 0; i < (size_t) rows * 4 * (size_t) c; ++i) z[i] = d_gelu(z[i]);
            d_mul(u2, b2, 4 * c, c, z, rows, y);
            for (int i = 0; i < rows; ++i)
                for (int ch = 0; ch < c; ++ch)
                    x[(size_t) i * c + ch] += gm[ch] * y[(size_t) i * c + ch];
        }
    }
    snprintf(nm, sizeof(nm), "%snorm.weight", p); const double * ng = find_t(w, nm)->v;
    snprintf(nm, sizeof(nm), "%snorm.bias", p);   const double * nb = find_t(w, nm)->v;
    for (int t = 0; t < T; ++t) {
        double avg[LIPS_MAX_DIM] = { 0 };
        for (int p9 = 0; p9 < 9; ++p9)
            for (int q = 0; q < w->D; ++q) avg[q] += x[((size_t) t * 9 + p9) * w->D + q];
        for (int q = 0; q < w->D; ++q) avg[q] /= 9.0;
        d_ln(avg, y + (size_t) t * w->D, w->D, ng, nb, 1e-5);
    }
    snprintf(nm, sizeof(nm), "%sproj.weight", p); const double * pw = find_t(w, nm)->v;
    snprintf(nm, sizeof(nm), "%sproj.bias", p);   const double * pb = find_t(w, nm)->v;
    d_mul(pw, pb, w->D, w->D, y, T, out);
    free(crop); free(x); free(y); free(z);
}

static void d_turn(double * x, int T, int heads, int hd) {
    for (int t = 0; t < T; ++t)
        for (int i = 0; i < hd / 2; ++i) {
            const double a = (double) t * exp(-log(1e6) * (2.0 * i / hd));
            const double c = cos(a), s = sin(a);
            for (int h = 0; h < heads; ++h) {
                double * p = x + ((size_t) t * heads + h) * hd;
                const double u = p[i], v = p[i + hd / 2];
                p[i]          = u * c - v * s;
                p[i + hd / 2] = v * c + u * s;
            }
        }
}

// What the next d_encode hears, and whether its eyes are closed.
static const float * d_ear;
static int           d_ear_rows, d_shut;
enum { EAR_DIM = 96 };

static void add_ear(net * w, uint32_t mtype) {
    add_vec(w, "ear.", "norm.weight", EAR_DIM, 0.1, 1.0);
    add_vec(w, "ear.", "norm.bias", EAR_DIM, 0.05, 0.0);
    add_lin(w, "ear.", "two", EAR_DIM, 2 * w->D, mtype, 1);
    add_lin(w, "ear.", "into", w->D, w->D, mtype, 1);
    add_lin(w, "ear.", "tail", w->D, w->D, mtype, 1);
}

// One row for each picture, zero where the hearing has ended. NULL when nothing is heard.
static double * d_hear(const net * w, int T) {
    if (!d_ear) return NULL;
    double * h = droom((size_t) T * w->D), * in = droom(EAR_DIM), * n = droom(EAR_DIM), * two = droom((size_t) 2 * w->D);
    for (int t = 0; t < T && t / 2 < d_ear_rows; ++t) {
        for (int i = 0; i < EAR_DIM; ++i) in[i] = d_ear[(size_t) (t / 2) * EAR_DIM + i];
        d_ln(in, n, EAR_DIM, find_t(w, "ear.norm.weight")->v, find_t(w, "ear.norm.bias")->v, 1e-5);
        d_mul(find_t(w, "ear.two.weight")->v, find_t(w, "ear.two.bias")->v, EAR_DIM, 2 * w->D, n, 1, two);
        for (int i = 0; i < w->D; ++i) h[(size_t) t * w->D + i] = d_gelu(two[(t & 1) * w->D + i]);
    }
    free(in); free(n); free(two);
    return h;
}

static double * d_encode(const net * w, const uint8_t * lip, const uint8_t * face, int T) {
    const int D = w->D, FF = w->FF;
    double * fa = droom((size_t) T * D), * li = droom((size_t) T * D);
    d_see(w, "face.", face, T, fa);
    d_see(w, "lip.", lip, T, li);
    if (d_shut) {
        memset(fa, 0, sizeof(double) * (size_t) T * D);
        memset(li, 0, sizeof(double) * (size_t) T * D);
    }
    double * j = droom((size_t) T * 3 * D), * n = droom((size_t) T * 3 * D);
    const double * lng = find_t(w, "layer_norm.weight")->v, * lnb = find_t(w, "layer_norm.bias")->v;
    for (int t = 0; t < T; ++t) {
        memcpy(j + (size_t) t * 3 * D + D, fa + (size_t) t * D, sizeof(double) * (size_t) D);
        memcpy(j + (size_t) t * 3 * D + 2 * D, li + (size_t) t * D, sizeof(double) * (size_t) D);
        d_ln(j + (size_t) t * 3 * D, n + (size_t) t * 3 * D, 3 * D, lng, lnb, 1e-5);
    }
    double * x = droom((size_t) T * D);
    d_mul(find_t(w, "post_extract_proj.weight")->v, find_t(w, "post_extract_proj.bias")->v, 3 * D, D, n, T, x);
    free(fa); free(li); free(j); free(n);

    double * a = droom((size_t) T * FF), * b = droom((size_t) T * FF), * c = droom((size_t) T * FF), * d = droom((size_t) T * FF);
    double * h = d_hear(w, T);
    if (h) {
        d_mul(find_t(w, "ear.into.weight")->v, find_t(w, "ear.into.bias")->v, D, D, h, T, a);
        for (size_t i = 0; i < (size_t) T * D; ++i) x[i] += a[i];
    }
    char nm[96];
    for (int l = 0; l < w->enc_layers; ++l) {
        char p[32];
        snprintf(p, sizeof(p), "enc.%d.", l);
        // FFN1
        snprintf(nm, sizeof(nm), "%sinput_layernorm1.weight", p); d_rms(x, a, find_t(w, nm)->v, T, D);
        snprintf(nm, sizeof(nm), "%smlp1.gate_proj.weight", p);   d_mul(find_t(w, nm)->v, NULL, D, FF, a, T, b);
        snprintf(nm, sizeof(nm), "%smlp1.up_proj.weight", p);     d_mul(find_t(w, nm)->v, NULL, D, FF, a, T, c);
        for (size_t i = 0; i < (size_t) T * FF; ++i) b[i] = d_silu(b[i]) * c[i];
        snprintf(nm, sizeof(nm), "%smlp1.down_proj.weight", p);   d_mul(find_t(w, nm)->v, NULL, FF, D, b, T, a);
        for (size_t i = 0; i < (size_t) T * D; ++i) x[i] += 0.5 * a[i];

        // Self-attention
        snprintf(nm, sizeof(nm), "%sinput_layernorm2.weight", p); d_rms(x, a, find_t(w, nm)->v, T, D);
        snprintf(nm, sizeof(nm), "%sself_attn.q_proj.weight", p); const double * qw = find_t(w, nm)->v;
        snprintf(nm, sizeof(nm), "%sself_attn.q_proj.bias", p);   const double * qb = find_t(w, nm)->v;
        snprintf(nm, sizeof(nm), "%sself_attn.k_proj.weight", p); const double * kw = find_t(w, nm)->v;
        snprintf(nm, sizeof(nm), "%sself_attn.k_proj.bias", p);   const double * kb = find_t(w, nm)->v;
        snprintf(nm, sizeof(nm), "%sself_attn.v_proj.weight", p); const double * vw = find_t(w, nm)->v;
        snprintf(nm, sizeof(nm), "%sself_attn.v_proj.bias", p);   const double * vb = find_t(w, nm)->v;
        d_mul(qw, qb, D, D, a, T, b);
        d_mul(kw, kb, D, w->kv * w->hd, a, T, c);
        d_mul(vw, vb, D, w->kv * w->hd, a, T, d);
        d_turn(b, T, w->heads, w->hd);
        d_turn(c, T, w->kv, w->hd);
        const double scale = 1.0 / sqrt((double) w->hd);
        for (int h = 0; h < w->heads; ++h) {
            const int g = h / (w->heads / w->kv);
            for (int t = 0; t < T; ++t) {
                double sc[256], mx = -1e300, sum = 0;
                for (int u = 0; u < T; ++u) {
                    double dot = 0;
                    for (int i = 0; i < w->hd; ++i)
                        dot += b[(size_t) t * D + h * w->hd + i] * c[(size_t) u * w->kv * w->hd + g * w->hd + i];
                    sc[u] = dot * scale;
                    if (sc[u] > mx) mx = sc[u];
                }
                for (int u = 0; u < T; ++u) { sc[u] = exp(sc[u] - mx); sum += sc[u]; }
                for (int i = 0; i < w->hd; ++i) {
                    double acc = 0;
                    for (int u = 0; u < T; ++u) acc += (sc[u] / sum) * d[(size_t) u * w->kv * w->hd + g * w->hd + i];
                    a[(size_t) t * D + h * w->hd + i] = acc;
                }
            }
        }
        snprintf(nm, sizeof(nm), "%sself_attn.o_proj.weight", p); d_mul(find_t(w, nm)->v, NULL, D, D, a, T, b);
        for (size_t i = 0; i < (size_t) T * D; ++i) x[i] += b[i];

        // Conv module
        snprintf(nm, sizeof(nm), "%sconv.net.0.weight", p); d_rms(x, a, find_t(w, nm)->v, T, D);
        snprintf(nm, sizeof(nm), "%sconv.net.1.weight", p); const double * c1w = find_t(w, nm)->v;
        snprintf(nm, sizeof(nm), "%sconv.net.1.bias", p);   const double * c1b = find_t(w, nm)->v;
        d_mul(c1w, c1b, D, 2 * D, a, T, b);
        for (int t = 0; t < T; ++t)
            for (int i = 0; i < D; ++i)
                a[(size_t) t * D + i] = b[(size_t) t * 2 * D + i] / (1.0 + exp(-b[(size_t) t * 2 * D + D + i]));
        snprintf(nm, sizeof(nm), "%sconv.net.4.conv.weight", p); const double * dw = find_t(w, nm)->v;
        snprintf(nm, sizeof(nm), "%sconv.net.4.conv.bias", p);   const double * dwb = find_t(w, nm)->v;
        const int half = w->conv_k / 2;
        for (int t = 0; t < T; ++t)
            for (int i = 0; i < D; ++i) {
                double acc = dwb[i];
                for (int q = 0; q < w->conv_k; ++q) {
                    int u = t + q - half;
                    if (u >= 0 && u < T) acc += dw[(size_t) q * D + i] * a[(size_t) u * D + i];
                }
                b[(size_t) t * D + i] = acc;
            }
        snprintf(nm, sizeof(nm), "%sconv.net.6.weight", p); d_rms(b, a, find_t(w, nm)->v, T, D);
        for (size_t i = 0; i < (size_t) T * D; ++i) a[i] = d_silu(a[i]);
        snprintf(nm, sizeof(nm), "%sconv.net.8.weight", p); const double * c2w = find_t(w, nm)->v;
        snprintf(nm, sizeof(nm), "%sconv.net.8.bias", p);   const double * c2b = find_t(w, nm)->v;
        d_mul(c2w, c2b, D, D, a, T, b);
        for (size_t i = 0; i < (size_t) T * D; ++i) x[i] += b[i];

        // FFN2 + post_layernorm
        snprintf(nm, sizeof(nm), "%sinput_layernorm3.weight", p); d_rms(x, a, find_t(w, nm)->v, T, D);
        snprintf(nm, sizeof(nm), "%smlp2.gate_proj.weight", p);   d_mul(find_t(w, nm)->v, NULL, D, FF, a, T, b);
        snprintf(nm, sizeof(nm), "%smlp2.up_proj.weight", p);     d_mul(find_t(w, nm)->v, NULL, D, FF, a, T, c);
        for (size_t i = 0; i < (size_t) T * FF; ++i) b[i] = d_silu(b[i]) * c[i];
        snprintf(nm, sizeof(nm), "%smlp2.down_proj.weight", p);   d_mul(find_t(w, nm)->v, NULL, FF, D, b, T, a);
        for (size_t i = 0; i < (size_t) T * D; ++i) x[i] += 0.5 * a[i];
        snprintf(nm, sizeof(nm), "%spost_layernorm.weight", p);   d_rms(x, a, find_t(w, nm)->v, T, D);
        memcpy(x, a, sizeof(double) * (size_t) T * D);
    }
    if (h) {
        d_mul(find_t(w, "ear.tail.weight")->v, find_t(w, "ear.tail.bias")->v, D, D, h, T, a);
        for (size_t i = 0; i < (size_t) T * D; ++i) x[i] += a[i];
    }
    free(a); free(b); free(c); free(d); free(h);
    return x;
}

static void d_decode_seq(const net * w, const double * enc, int T, const int * toks, int n_toks, double * logp_out) {
    const int D = w->D, FF = w->dec_ff, L = w->dec_layers, H = w->dec_heads, HD = D / H;
    double * ck[LIPS_MAX_DEC_LAYERS], * cv[LIPS_MAX_DEC_LAYERS];
    double * sk[LIPS_MAX_DEC_LAYERS], * sv[LIPS_MAX_DEC_LAYERS];
    char nm[96];
    for (int i = 0; i < L; ++i) {
        ck[i] = droom((size_t) T * D); cv[i] = droom((size_t) T * D);
        sk[i] = droom((size_t) n_toks * D); sv[i] = droom((size_t) n_toks * D);
        snprintf(nm, sizeof(nm), "dec.%d.encoder_attn.k_proj.weight", i); const double * kw = find_t(w, nm)->v;
        snprintf(nm, sizeof(nm), "dec.%d.encoder_attn.k_proj.bias", i);   const double * kb = find_t(w, nm)->v;
        snprintf(nm, sizeof(nm), "dec.%d.encoder_attn.v_proj.weight", i); const double * vw = find_t(w, nm)->v;
        snprintf(nm, sizeof(nm), "dec.%d.encoder_attn.v_proj.bias", i);   const double * vb = find_t(w, nm)->v;
        d_mul(kw, kb, D, D, enc, T, ck[i]);
        d_mul(vw, vb, D, D, enc, T, cv[i]);
    }
    const double * emb = find_t(w, "dec.embed_tokens.weight")->v;
    double x[LIPS_MAX_DIM], a[LIPS_MAX_DIM], b[LIPS_MAX_DIM], f[LIPS_MAX_FF];
    const double sc = 1.0 / sqrt((double) HD);
    for (int step = 0; step < n_toks; ++step) {
        const int tok = toks[step], pos = step + 2, half = D / 2;
        for (int i = 0; i < half; ++i) {
            const double ang = (double) pos * exp(-(log(10000.0) / (half - 1)) * i);
            x[i]        = emb[(size_t) tok * D + i] + sin(ang);
            x[half + i] = emb[(size_t) tok * D + half + i] + cos(ang);
        }
        for (int l = 0; l < L; ++l) {
            char p[32];
            snprintf(p, sizeof(p), "dec.%d.", l);
            snprintf(nm, sizeof(nm), "%sself_attn_layer_norm.weight", p); const double * sg = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sself_attn_layer_norm.bias", p);   const double * sb = find_t(w, nm)->v;
            d_ln(x, a, D, sg, sb, 1e-5);
            snprintf(nm, sizeof(nm), "%sself_attn.k_proj.weight", p); const double * kw = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sself_attn.k_proj.bias", p);   const double * kb = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sself_attn.v_proj.weight", p); const double * vw = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sself_attn.v_proj.bias", p);   const double * vb = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sself_attn.q_proj.weight", p); const double * qw = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sself_attn.q_proj.bias", p);   const double * qb = find_t(w, nm)->v;
            d_mul(kw, kb, D, D, a, 1, sk[l] + (size_t) step * D);
            d_mul(vw, vb, D, D, a, 1, sv[l] + (size_t) step * D);
            d_mul(qw, qb, D, D, a, 1, b);
            memset(a, 0, sizeof(double) * (size_t) D);
            for (int h = 0; h < H; ++h) {
                double s[64], mx = -1e300, sum = 0;
                for (int u = 0; u <= step; ++u) {
                    double dot = 0;
                    for (int i = 0; i < HD; ++i) dot += b[h * HD + i] * sk[l][(size_t) u * D + h * HD + i];
                    s[u] = dot * sc; if (s[u] > mx) mx = s[u];
                }
                for (int u = 0; u <= step; ++u) { s[u] = exp(s[u] - mx); sum += s[u]; }
                for (int u = 0; u <= step; ++u)
                    for (int i = 0; i < HD; ++i) a[h * HD + i] += (s[u] / sum) * sv[l][(size_t) u * D + h * HD + i];
            }
            snprintf(nm, sizeof(nm), "%sself_attn.out_proj.weight", p); const double * ow = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sself_attn.out_proj.bias", p);   const double * ob = find_t(w, nm)->v;
            d_mul(ow, ob, D, D, a, 1, b);
            for (int i = 0; i < D; ++i) x[i] += b[i];

            snprintf(nm, sizeof(nm), "%sencoder_attn_layer_norm.weight", p); const double * cg = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sencoder_attn_layer_norm.bias", p);   const double * cb = find_t(w, nm)->v;
            d_ln(x, a, D, cg, cb, 1e-5);
            snprintf(nm, sizeof(nm), "%sencoder_attn.q_proj.weight", p); const double * cqw = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sencoder_attn.q_proj.bias", p);   const double * cqb = find_t(w, nm)->v;
            d_mul(cqw, cqb, D, D, a, 1, b);
            memset(a, 0, sizeof(double) * (size_t) D);
            for (int h = 0; h < H; ++h) {
                double s[256], mx = -1e300, sum = 0;
                for (int u = 0; u < T; ++u) {
                    double dot = 0;
                    for (int i = 0; i < HD; ++i) dot += b[h * HD + i] * ck[l][(size_t) u * D + h * HD + i];
                    s[u] = dot * sc; if (s[u] > mx) mx = s[u];
                }
                for (int u = 0; u < T; ++u) { s[u] = exp(s[u] - mx); sum += s[u]; }
                for (int u = 0; u < T; ++u)
                    for (int i = 0; i < HD; ++i) a[h * HD + i] += (s[u] / sum) * cv[l][(size_t) u * D + h * HD + i];
            }
            snprintf(nm, sizeof(nm), "%sencoder_attn.out_proj.weight", p); const double * cow = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sencoder_attn.out_proj.bias", p);   const double * cob = find_t(w, nm)->v;
            d_mul(cow, cob, D, D, a, 1, b);
            for (int i = 0; i < D; ++i) x[i] += b[i];

            snprintf(nm, sizeof(nm), "%sfinal_layer_norm.weight", p); const double * fg = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sfinal_layer_norm.bias", p);   const double * fb = find_t(w, nm)->v;
            d_ln(x, a, D, fg, fb, 1e-5);
            snprintf(nm, sizeof(nm), "%sfc1.weight", p); const double * f1w = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sfc1.bias", p);   const double * f1b = find_t(w, nm)->v;
            d_mul(f1w, f1b, D, FF, a, 1, f);
            for (int i = 0; i < FF; ++i) if (f[i] < 0) f[i] = 0;
            snprintf(nm, sizeof(nm), "%sfc2.weight", p); const double * f2w = find_t(w, nm)->v;
            snprintf(nm, sizeof(nm), "%sfc2.bias", p);   const double * f2b = find_t(w, nm)->v;
            d_mul(f2w, f2b, FF, D, f, 1, b);
            for (int i = 0; i < D; ++i) x[i] += b[i];
        }
        d_ln(x, a, D, find_t(w, "dec.layer_norm.weight")->v, find_t(w, "dec.layer_norm.bias")->v, 1e-5);
        d_mul(emb, NULL, D, w->vocab, a, 1, logp_out);
        double mx = logp_out[0], sum = 0;
        for (int i = 1; i < w->vocab; ++i) if (logp_out[i] > mx) mx = logp_out[i];
        for (int i = 0; i < w->vocab; ++i) sum += exp(logp_out[i] - mx);
        const double lse = log(sum) + mx;
        for (int i = 0; i < w->vocab; ++i) logp_out[i] -= lse;
    }
    for (int i = 0; i < L; ++i) { free(ck[i]); free(cv[i]); free(sk[i]); free(sv[i]); }
}

static double rel_max_err(const float * a, const double * b, size_t n) {
    double worst = 0, sq = 0;
    for (size_t i = 0; i < n; ++i) {
        worst = fmax(worst, fabs((double) a[i] - b[i]));
        sq += b[i] * b[i];
    }
    return worst / sqrt(sq / (double) n + 1e-12);
}

static void make_frames(uint8_t * lip, uint8_t * face, int T) {
    for (int t = 0; t < T; ++t) {
        for (int y = 0; y < 96; ++y) {
            for (int x = 0; x < 96; ++x) {
                const size_t idx = ((size_t) t * 96 + y) * 96 + x;
                lip[idx]  = (uint8_t) ((t * 37 + y * 5 + x * 3 + (int) (rnd_u32() & 15)) & 255);
                face[idx] = (uint8_t) ((t * 23 + y * 3 + x * 7 + (int) (rnd_u32() & 15)) & 255);
            }
        }
    }
}

// Several sentences in one call: the very digits of one call for each. The sentences
// stand on one another within the call, go past 16 rows and are of different lengths.
static void check_many_are_the_same(ore_lips * s, int vocab, const char * label, const char * table) {
    enum { ROWS = 37 };
    int     before[ROWS], tokens[ROWS], parents[ROWS], nodes[ROWS];
    float * one  = (float *) malloc((size_t) ROWS * (size_t) vocab * sizeof(float));
    float * many = (float *) malloc((size_t) ROWS * (size_t) vocab * sizeof(float));
    for (int r = 0; r < ROWS; ++r) {
        before[r]    = r == 0 ? -1 : r < 20 ? r - 1 : (r * 7) % 20;  // a long one, then branches off it
        tokens[r]    = r == 0 ? 2 : 4 + (r * 5) % (vocab - 4);
        const int up = before[r] < 0 ? -1 : nodes[before[r]];
        CHECK(ore_lips_next(s, up, tokens[r], one + (size_t) r * (size_t) vocab, &nodes[r]) == ORE_OK,
              "%s/%s: next %d failed", label, table, r);
    }
    for (int split = 0; split <= ROWS; split += 17) {
        for (int at = 0, count; at < ROWS; at += count) {
            count = at < split ? split - at : ROWS - at;
            for (int r = at; r < at + count; ++r) {
                parents[r] = before[r] < 0 ? -1 : before[r] < at ? nodes[before[r]] : ore_lips_next_node(s) + before[r] - at;
            }
            CHECK(ore_lips_next_many(s, count, parents + at, tokens + at, many + (size_t) at * (size_t) vocab, nodes + at) == ORE_OK,
                  "%s/%s: next_many failed at %d", label, table, at);
        }
        CHECK(memcmp(one, many, (size_t) ROWS * (size_t) vocab * sizeof(float)) == 0,
              "%s/%s: many at once (first %d) differ from one by one", label, table, split);
    }
    free(one);
    free(many);
}

static void check_accuracy_and_pieces(const char * path, uint32_t mtype, const char * label) {
    net * w = make_net(mtype);
    size_t hdr = 0;
    bytes file = serialize(w, "flare-lips", &hdr);
    CHECK(write_all(path, file.p, file.n), "%s: cannot write %s", label, path);
    const char * err = NULL;
    ore_lips_model * m = ore_lips_model_open(path, &err);
    CHECK(m != NULL, "%s: valid file refused: %s", label, err ? err : "?");
    if (!m) { free(file.p); free_net(w); return; }
    CHECK(ore_lips_model_vocab(m) == w->vocab, "%s: vocab mismatch", label);
    CHECK(ore_lips_model_dim(m) == w->D, "%s: dim mismatch", label);
    ore_lips_model_read_ahead(m);

    const int T = 9;
    uint8_t * lip = (uint8_t *) malloc((size_t) T * LIPS_FRAME_PIXELS);
    uint8_t * face = (uint8_t *) malloc((size_t) T * LIPS_FRAME_PIXELS);
    make_frames(lip, face, T);
    double * ref_enc = d_encode(w, lip, face, T);
    const int seq[3] = { 2, 7, 15 };
    double ref_lp[64];
    d_decode_seq(w, ref_enc, T, seq, 3, ref_lp);

    const int exact = (mtype == ORE_T_F32);
    const char * tables[] = { "generic", "neon", "avx512", "avx512+avx2", "avx2", "sse" };
    float * first_enc = NULL;
    float * first_lp = NULL;

    for (size_t k = 0; k < sizeof(tables) / sizeof(*tables); ++k) {
        for (int th = 1; th <= 3; th += 2) {
            ore_lips * s = ore_lips_open_kernels(m, th, tables[k]);
            if (!s) continue;
            float * enc = (float *) calloc((size_t) T * (size_t) w->D, sizeof(float));
            CHECK(ore_lips_encode(s, lip, face, T, enc) == ORE_OK, "%s/%s: encode failed", label, tables[k]);
            CHECK(ore_lips_frames(s) == T, "%s/%s: frame count mismatch", label, tables[k]);
            const double enc_err = rel_max_err(enc, ref_enc, (size_t) T * (size_t) w->D);
            CHECK(enc_err < (exact ? 5e-4 : 0.15), "%s/%s: enc rel err %.5f", label, tables[k], enc_err);

            float lp[64];
            int node = -1;
            for (int step = 0; step < 3; ++step) {
                CHECK(ore_lips_next(s, node, seq[step], lp, &node) == ORE_OK, "%s/%s: next %d failed", label, tables[k], step);
            }
            const double lp_err = rel_max_err(lp, ref_lp, (size_t) w->vocab);
            CHECK(lp_err < (exact ? 5e-4 : 0.15), "%s/%s: dec rel err %.5f", label, tables[k], lp_err);

            check_many_are_the_same(s, w->vocab, label, tables[k]);

            if (!first_enc) {
                first_enc = (float *) malloc((size_t) T * (size_t) w->D * sizeof(float));
                first_lp  = (float *) malloc((size_t) w->vocab * sizeof(float));
                memcpy(first_enc, enc, (size_t) T * (size_t) w->D * sizeof(float));
                memcpy(first_lp, lp, (size_t) w->vocab * sizeof(float));
            } else if (strcmp(tables[k], "sse") != 0) {
                CHECK(memcmp(first_enc, enc, (size_t) T * (size_t) w->D * sizeof(float)) == 0,
                      "%s: %s (%d threads) enc differs from generic", label, tables[k], th);
                CHECK(memcmp(first_lp, lp, (size_t) w->vocab * sizeof(float)) == 0,
                      "%s: %s (%d threads) dec differs from generic", label, tables[k], th);
            }
            free(enc);
            ore_lips_close(s);
        }
    }

    // Piece-by-piece front-end feeding (begin/feed/finish) MUST be bit-identical
    // to ore_lips_encode at once across irregular chunk sizes (including 0 and 1).
    {
        ore_lips * s = ore_lips_open_kernels(m, 2, NULL);
        const int chunks[] = { 1, 0, 2, 3, 1, 2 }; // sums to 9
        CHECK(ore_lips_begin(s) == ORE_OK, "%s: begin failed", label);
        int off = 0;
        for (size_t i = 0; i < sizeof(chunks) / sizeof(*chunks); ++i) {
            const int n = chunks[i];
            CHECK(ore_lips_feed(s, lip + (size_t) off * LIPS_FRAME_PIXELS,
                                face + (size_t) off * LIPS_FRAME_PIXELS, n) == ORE_OK,
                  "%s: feed chunk %zu failed", label, i);
            off += n;
        }
        float * streamed = (float *) calloc((size_t) T * (size_t) w->D, sizeof(float));
        CHECK(ore_lips_finish(s, streamed) == ORE_OK, "%s: finish failed", label);
        CHECK(ore_lips_frames(s) == T, "%s: streamed frame count mismatch", label);
        CHECK(first_enc && memcmp(first_enc, streamed, (size_t) T * (size_t) w->D * sizeof(float)) == 0,
              "%s: incremental front-end feeding differs from one-shot encode", label);
        float lp[64];
        int node = -1;
        for (int step = 0; step < 3; ++step) {
            CHECK(ore_lips_next(s, node, seq[step], lp, &node) == ORE_OK, "%s: streamed next failed", label);
        }
        CHECK(first_lp && memcmp(first_lp, lp, (size_t) w->vocab * sizeof(float)) == 0,
              "%s: incremental front-end decoder output differs from one-shot", label);

        // Contrast: running the bidirectional Conformer independently on [0..4)
        // and [4..9) MUST differ from running on [0..9) at once because of global
        // self-attention and centered temporal convs.
        float * half_a = (float *) calloc(4 * (size_t) w->D, sizeof(float));
        CHECK(ore_lips_encode(s, lip, face, 4, half_a) == ORE_OK, "%s: half encode failed", label);
        double max_diff = 0;
        for (size_t i = 0; i < 4 * (size_t) w->D; ++i) {
            max_diff = fmax(max_diff, fabs((double) half_a[i] - (double) first_enc[i]));
        }
        CHECK(max_diff > 1e-3, "%s: independent split unexpectedly matched global Conformer (diff %.6f)", label, max_diff);
        free(half_a);
        free(streamed);
        ore_lips_close(s);
    }

    // Also test Metal visual front end & CPU fallback when available.
#if ORE_LIPS_METAL
    {
        ore_lips * s = ore_lips_open(m, 2);
        CHECK(s != NULL, "%s: ore_lips_open failed", label);
        if (ore_metal_available()) {
            CHECK(s && ore_lips_uses_gpu(s), "%s: expected Metal GPU active on Apple Silicon", label);
        }
        if (s && ore_lips_uses_gpu(s)) {
            float * gpu_enc = (float *) calloc((size_t) T * (size_t) w->D, sizeof(float));
            CHECK(ore_lips_encode(s, lip, face, T, gpu_enc) == ORE_OK, "%s: Metal encode failed", label);
            const double off = rel_max_err(gpu_enc, ref_enc, (size_t) T * (size_t) w->D);
            CHECK(off < (exact ? 0.02 : 0.15), "%s: Metal rel err %.5f", label, off);
            CHECK(copied_pages(ore_gguf_base(m->g), ore_gguf_file_bytes(m->g)) == 0,
                  "%s: the graphics processor made its own copy of the model file", label);

            // Incremental feeding on Metal matches one-shot Metal.
            float * gpu_inc = (float *) calloc((size_t) T * (size_t) w->D, sizeof(float));
            CHECK(ore_lips_begin(s) == ORE_OK, "%s: Metal begin failed", label);
            CHECK(ore_lips_feed(s, lip, face, 4) == ORE_OK, "%s: Metal feed 1 failed", label);
            CHECK(ore_lips_feed(s, lip + 4 * LIPS_FRAME_PIXELS, face + 4 * LIPS_FRAME_PIXELS, 5) == ORE_OK,
                  "%s: Metal feed 2 failed", label);
            CHECK(ore_lips_finish(s, gpu_inc) == ORE_OK, "%s: Metal finish failed", label);
            double inc_diff = 0;
            for (size_t i = 0; i < (size_t) T * (size_t) w->D; ++i) {
                inc_diff = fmax(inc_diff, fabs((double) gpu_enc[i] - (double) gpu_inc[i]));
            }
            CHECK(inc_diff < 1e-4, "%s: Metal incremental vs one-shot diff %.6f", label, inc_diff);

            // Disabling GPU falls back cleanly to bit-identical CPU.
            ore_lips_set_gpu_enabled(s, 0);
            CHECK(!ore_lips_uses_gpu(s), "%s: GPU still reported active after disable", label);
            CHECK(ore_lips_encode(s, lip, face, T, gpu_enc) == ORE_OK, "%s: CPU fallback encode failed", label);
            CHECK(first_enc && memcmp(first_enc, gpu_enc, (size_t) T * (size_t) w->D * sizeof(float)) == 0,
                  "%s: CPU fallback differs from generic CPU", label);

            // Multi-batch check (T = 18 > LIPS_MTL_BATCH=16 and > LIPS_SEE_BATCH=8).
            ore_lips_set_gpu_enabled(s, 1);
            const int T18 = 18;
            uint8_t * l18 = (uint8_t *) malloc((size_t) T18 * LIPS_FRAME_PIXELS);
            uint8_t * f18 = (uint8_t *) malloc((size_t) T18 * LIPS_FRAME_PIXELS);
            float *   e_gpu = (float *) calloc((size_t) T18 * (size_t) w->D, sizeof(float));
            float *   e_cpu = (float *) calloc((size_t) T18 * (size_t) w->D, sizeof(float));
            make_frames(l18, f18, T18);
            CHECK(ore_lips_encode(s, l18, f18, T18, e_gpu) == ORE_OK, "%s: Metal T=18 failed", label);
            ore_lips_set_gpu_enabled(s, 0);
            CHECK(ore_lips_encode(s, l18, f18, T18, e_cpu) == ORE_OK, "%s: CPU T=18 failed", label);
            double diff18 = 0, sq18 = 0;
            for (size_t i = 0; i < (size_t) T18 * (size_t) w->D; ++i) {
                diff18 = fmax(diff18, fabs((double) e_gpu[i] - (double) e_cpu[i]));
                sq18 += (double) e_cpu[i] * (double) e_cpu[i];
            }
            const double rel18 = diff18 / sqrt(sq18 / (double) ((size_t) T18 * (size_t) w->D) + 1e-12);
            CHECK(rel18 < (exact ? 0.02 : 0.15), "%s: Metal vs CPU T=18 rel err %.5f", label, rel18);
            free(l18); free(f18); free(e_gpu); free(e_cpu);
            free(gpu_inc);
            free(gpu_enc);
        }
        ore_lips_close(s);
    }
#endif

    free(first_enc);
    free(first_lp);
    free(ref_enc);
    free(lip);
    free(face);
    ore_lips_model_close(m);
    free(file.p);
    free_net(w);
}

static int stop_at, times_asked;
static int stop_cb(void * user) { (void) user; return times_asked++ == stop_at; }

static void check_broken_files_and_args(const char * path) {
    const char * err = "sentinel";
    CHECK(ore_lips_model_open(NULL, &err) == NULL && err != NULL, "NULL path opened");
    CHECK(ore_lips_model_open("/no/such/flare.gguf", &err) == NULL && err != NULL, "missing path opened");
    CHECK(ore_lips_model_open_memory(NULL, 0, &err) == NULL && err != NULL, "NULL memory opened");
    CHECK(ore_lips_open(NULL, 1) == NULL, "NULL model opened session");

    net * w = make_net(ORE_T_Q8_0);
    size_t hdr = 0;
    // Wrong architecture refused.
    bytes wrong_arch = serialize(w, "not-flare", &hdr);
    CHECK(ore_lips_model_open_memory(wrong_arch.p, wrong_arch.n, &err) == NULL && err != NULL, "wrong arch opened");
    free(wrong_arch.p);

    bytes good = serialize(w, "flare-lips", &hdr);
    // Truncated files refused at header and tensor payload boundaries.
    int opened = 0;
    for (size_t cut = 0; cut < good.n; cut += cut < hdr ? 137 : 65537) {
        ore_lips_model * m = ore_lips_model_open_memory(good.p, cut, NULL);
        opened += (m != NULL);
        ore_lips_model_close(m);
    }
    ore_lips_model * m_short = ore_lips_model_open_memory(good.p, good.n - 64, NULL);
    opened += (m_short != NULL);
    ore_lips_model_close(m_short);
    CHECK(opened == 0, "%d truncated files opened", opened);

    // Missing critical tensors (including mid/last layer probe tensors) refused.
    const char * probe_names[] = {
        "face.stem.weight", "lip.down.1.conv.weight", "face.stages.2.1.dwconv.weight",
        "post_extract_proj.weight", "enc.0.self_attn.q_proj.weight", "enc.1.input_layernorm1.weight",
        "dec.0.fc1.weight", "dec.1.fc1.weight", "dec.embed_tokens.weight",
    };
    for (size_t i = 0; i < sizeof(probe_names) / sizeof(*probe_names); ++i) {
        tdesc * t = find_t(w, probe_names[i]);
        t->name[0] ^= 1;
        bytes broken = serialize(w, "flare-lips", NULL);
        t->name[0] ^= 1;
        ore_lips_model * m = ore_lips_model_open_memory(broken.p, broken.n, NULL);
        CHECK(m == NULL, "missing tensor %s still opened", probe_names[i]);
        ore_lips_model_close(m);
        free(broken.p);
    }

    // Wrong tensor type (e.g. F16 on an F32 norm) refused.
    {
        tdesc * t = find_t(w, "face.stem_norm.weight");
        uint32_t saved = t->type;
        t->type = ORE_T_F16;
        bytes broken = serialize(w, "flare-lips", NULL);
        t->type = saved;
        ore_lips_model * m = ore_lips_model_open_memory(broken.p, broken.n, NULL);
        CHECK(m == NULL, "wrong tensor type F16 on stem_norm still opened");
        ore_lips_model_close(m);
        free(broken.p);
    }

    // Wrong tensor shape refused.
    {
        tdesc * t = find_t(w, "face.stem_norm.weight");
        int saved_in = t->n_in;
        size_t saved_bytes = t->bytes;
        t->n_in  = saved_in - 1;
        t->bytes = (size_t) t->n_in * 4;
        bytes broken = serialize(w, "flare-lips", NULL);
        t->n_in  = saved_in;
        t->bytes = saved_bytes;
        ore_lips_model * m = ore_lips_model_open_memory(broken.p, broken.n, NULL);
        CHECK(m == NULL, "wrong tensor shape on stem_norm still opened");
        ore_lips_model_close(m);
        free(broken.p);
    }

    // Unsigned >= 2^31 head_dim / dec_heads refused (no negative signed cast).
    {
        const int saved_hd = w->hd;
        w->hd = -64; // casts to 0xFFFFFFC0u
        bytes broken_hd = serialize(w, "flare-lips", NULL);
        w->hd = saved_hd;
        ore_lips_model * m_hd = ore_lips_model_open_memory(broken_hd.p, broken_hd.n, NULL);
        CHECK(m_hd == NULL, "flare.head_dim=0xFFFFFFC0u still opened");
        ore_lips_model_close(m_hd);
        free(broken_hd.p);

        const int saved_dh = w->dec_heads;
        w->dec_heads = -1; // casts to 0xFFFFFFFFu
        bytes broken_dh = serialize(w, "flare-lips", NULL);
        w->dec_heads = saved_dh;
        ore_lips_model * m_dh = ore_lips_model_open_memory(broken_dh.p, broken_dh.n, NULL);
        CHECK(m_dh == NULL, "flare.dec_heads=0xFFFFFFFFu still opened");
        ore_lips_model_close(m_dh);
        free(broken_dh.p);
    }

    // Unaligned tensor data offset refused.
    {
        bytes bad_align = serialize_vocab(w, "flare-lips", 0, 0, 0, 1, NULL);
        ore_lips_model * m_al = ore_lips_model_open_memory(bad_align.p, bad_align.n, NULL);
        CHECK(m_al == NULL, "unaligned tensor offset still opened");
        ore_lips_model_close(m_al);
        free(bad_align.p);
    }

    // Bad arguments on valid session.
    CHECK(write_all(path, good.p, good.n), "write good file");
    ore_lips_model * m = ore_lips_model_open(path, &err);
    CHECK(m != NULL && err == NULL, "good file failed to open: %s", err ? err : "?");
    ore_lips * s = ore_lips_open(m, 2);
    CHECK(s != NULL, "session open failed");
    if (!m || !s) {
        ore_lips_close(s);
        ore_lips_model_close(m);
        free(good.p);
        free_net(w);
        return;
    }

    uint8_t dummy[LIPS_FRAME_PIXELS] = { 0 };
    float   lp[64];
    CHECK(ore_lips_encode(NULL, dummy, dummy, 1, NULL) == ORE_ERR_INVALID, "NULL session encode");
    CHECK(ore_lips_encode(s, NULL, dummy, 1, NULL) == ORE_ERR_INVALID, "NULL lip encode");
    CHECK(ore_lips_encode(s, dummy, NULL, 1, NULL) == ORE_ERR_INVALID, "NULL face encode");
    CHECK(ore_lips_encode(s, dummy, dummy, -1, NULL) == ORE_ERR_INVALID, "negative frames");
    CHECK(ore_lips_encode(s, dummy, dummy, ORE_LIPS_MAX_FRAMES + 1, NULL) == ORE_ERR_INVALID, "too many frames");
    CHECK(ore_lips_encode(s, NULL, NULL, 0, NULL) == ORE_OK && ore_lips_frames(s) == 0, "0 frames encode");
    CHECK(ore_lips_next(s, -1, 2, lp, NULL) == ORE_ERR_INVALID, "next before encode");
    CHECK(ore_lips_feed(s, dummy, dummy, 1) == ORE_ERR_INVALID, "feed before begin");
    CHECK(ore_lips_finish(s, NULL) == ORE_ERR_INVALID, "finish before begin");
    CHECK(ore_lips_begin(s) == ORE_OK, "begin for overflow check");
    CHECK(ore_lips_feed(s, dummy, dummy, 1) == ORE_OK, "feed 1 before overflow check");
    CHECK(ore_lips_feed(s, dummy, dummy, INT_MAX) == ORE_ERR_INVALID, "feed INT_MAX overflow");

    CHECK(ore_lips_encode(s, dummy, dummy, 1, NULL) == ORE_OK, "1 frame encode");
    CHECK(ore_lips_next(s, -2, 2, lp, NULL) == ORE_ERR_INVALID, "bad parent -2");
    CHECK(ore_lips_next(s, 0, 2, lp, NULL) == ORE_ERR_INVALID, "bad parent out of range");
    CHECK(ore_lips_next(s, -1, -1, lp, NULL) == ORE_ERR_INVALID, "bad token -1");
    CHECK(ore_lips_next(s, -1, w->vocab, lp, NULL) == ORE_ERR_INVALID, "bad token >= vocab");
    CHECK(ore_lips_next(s, -1, 2, NULL, NULL) == ORE_ERR_INVALID, "NULL logp");
    {
        const int start[2] = { -1, 0 }, bad[2] = { -1, 1 }, toks[2] = { 2, 5 };
        float     two[2 * 64];
        CHECK(ore_lips_next_node(s) == 0 && ore_lips_next_node(NULL) == 0, "nodes before the first");
        CHECK(ore_lips_next_many(s, 0, start, toks, two, NULL) == ORE_ERR_INVALID, "no rows");
        CHECK(ore_lips_next_many(s, ORE_LIPS_MAX_NEXT + 1, start, toks, two, NULL) == ORE_ERR_INVALID, "too many rows");
        CHECK(ore_lips_next_many(s, 2, bad, toks, two, NULL) == ORE_ERR_INVALID, "a row that stands on itself");
        CHECK(ore_lips_next_many(s, 2, NULL, toks, two, NULL) == ORE_ERR_INVALID, "NULL parents");
        CHECK(ore_lips_next_many(s, 2, start, NULL, two, NULL) == ORE_ERR_INVALID, "NULL tokens");
        CHECK(ore_lips_next_node(s) == 0, "a refused call left a node");
    }

    // Atomic GPU toggle readback.
    const int had_gpu = ore_lips_uses_gpu(s);
    ore_lips_set_gpu_enabled(s, 0);
    CHECK(ore_lips_uses_gpu(s) == 0, "gpu still reported active after disable");
    ore_lips_set_gpu_enabled(s, 1);
    CHECK(ore_lips_uses_gpu(s) == had_gpu, "gpu state did not restore after enable");

    // Decoder abort & clean recovery (tree must remain uncorrupted on abort).
    ore_lips_set_abort(s, stop_cb, NULL);
    for (stop_at = 0; stop_at < 2; ++stop_at) {
        times_asked = 0;
        CHECK(ore_lips_next(s, -1, 2, lp, NULL) == ORE_ERR_ABORTED, "next abort at %d failed", stop_at);
    }
    ore_lips_set_abort(s, NULL, NULL);
    int root_node = -1;
    CHECK(ore_lips_next(s, -1, 2, lp, &root_node) == ORE_OK && root_node == 0,
          "next after abort gave node %d != 0", root_node);

    // Decoder branching & growth past initial 256-node capacity.
    int branches[6];
    for (int bi = 0; bi < 6; ++bi) {
        CHECK(ore_lips_next(s, root_node, 4 + bi, lp, &branches[bi]) == ORE_OK, "branch %d failed", bi);
    }
    int last_node = -1;
    for (int bi = 0; bi < 6; ++bi) {
        for (int cj = 0; cj < 44; ++cj) {
            CHECK(ore_lips_next(s, branches[bi], 4 + cj, lp, &last_node) == ORE_OK,
                  "child %d/%d failed", bi, cj);
        }
    }
    CHECK(last_node > 256, "expected decoder tree > 256 nodes, got %d", last_node);

    // Abort & recovery.
    ore_lips_set_gpu_enabled(s, 0);
    ore_lips_set_abort(s, stop_cb, NULL);
    int places = 0;
    for (stop_at = 0; stop_at < 200; ++stop_at) {
        times_asked = 0;
        const ore_status st = ore_lips_encode(s, dummy, dummy, 1, NULL);
        if (st == ORE_OK) break;
        CHECK(st == ORE_ERR_ABORTED, "abort at %d gave %d", stop_at, st);
        ++places;
    }
    CHECK(places >= 3, "only %d abort checks in encode", places);
    ore_lips_set_abort(s, NULL, NULL);

    // Trim & re-run.
    ore_lips_trim(s);
    CHECK(ore_lips_frames(s) == 0, "frames nonzero after trim");
    CHECK(ore_lips_encode(s, dummy, dummy, 1, NULL) == ORE_OK && ore_lips_frames(s) == 1, "encode after trim");

    // OOM injection during session encode + clean recovery.
    long oom_hits = 0;
    for (refuse_at = 0; refuse_at < 500; ++refuse_at) {
        asked = 0;
        ore_lips * ts = ore_lips_open_kernels(m, 2, NULL);
        if (!ts) { ++oom_hits; continue; }
        const ore_status st = ore_lips_encode(ts, dummy, dummy, 1, NULL);
        if (st == ORE_OK) {
            ore_lips_close(ts);
            break;
        }
        CHECK(st == ORE_ERR_MEMORY, "OOM at %ld gave status %d", refuse_at, st);
        const long saved_at = refuse_at;
        refuse_at = -1;
        CHECK(ore_lips_encode(ts, dummy, dummy, 1, NULL) == ORE_OK, "recovery after OOM at %ld failed", saved_at);
        refuse_at = saved_at;
        ore_lips_close(ts);
        ++oom_hits;
    }
    refuse_at = -1;
    CHECK(oom_hits >= 5, "too few allocations tested under OOM (%ld)", oom_hits);

    ore_lips_close(s);
    ore_lips_model_close(m);
    free(good.p);
    free_net(w);
}

static void check_embedded_vocab(void) {
    net * w = make_net(ORE_T_Q8_0);
    // 1. Legacy GGUF without vocab metadata opens cleanly with count == 0.
    bytes plain = serialize_vocab(w, "flare-lips", 0, 0, 0, 0, NULL);
    ore_lips_model * mp = ore_lips_model_open_memory(plain.p, plain.n, NULL);
    CHECK(mp != NULL, "vocab: legacy GGUF failed to open");
    if (mp) {
        ore_lips_spm_info si;
        CHECK(ore_lips_model_has_dict(mp) == 0, "vocab: legacy should have no dict");
        CHECK(ore_lips_model_dict_piece(mp, 0, NULL, 0) == -1, "vocab: legacy dict_piece should fail");
        CHECK(ore_lips_model_spm_info(mp, &si) == ORE_OK && si.count == 0, "vocab: legacy spm count != 0");
        CHECK(ore_lips_model_spm_piece(mp, 0, NULL, 0, NULL, NULL) == -1, "vocab: legacy spm_piece should fail");
        ore_lips_model_close(mp);
    }
    free(plain.p);

    // 2. Full embedded dict + spm metadata round-trips cleanly.
    bytes full = serialize_vocab(w, "flare-lips", 1, 0, 0, 0, NULL);
    ore_lips_model * mf = ore_lips_model_open_memory(full.p, full.n, NULL);
    CHECK(mf != NULL, "vocab: full GGUF failed to open");
    if (mf) {
        CHECK(ore_lips_model_has_dict(mf) == 1, "vocab: dict missing");
        char buf[64];
        CHECK(ore_lips_model_dict_piece(mf, 2, buf, sizeof(buf)) == 4 && strcmp(buf, "</s>") == 0, "vocab: dict[2]");
        CHECK(ore_lips_model_dict_piece(mf, 3, buf, sizeof(buf)) == 5 && strcmp(buf, "<unk>") == 0, "vocab: dict[3]");
        CHECK(ore_lips_model_dict_piece(mf, 4, buf, sizeof(buf)) == 5 && strcmp(buf, "\xE2\x96\x81w4") == 0,
              "vocab: dict[4]");
        CHECK(ore_lips_model_dict_piece(mf, w->vocab, buf, sizeof(buf)) == -1, "vocab: dict OOB");

        ore_lips_spm_info si;
        CHECK(ore_lips_model_spm_info(mf, &si) == ORE_OK, "vocab: spm_info failed");
        CHECK(si.count == 5 && si.model_type == 1 && si.unk_id == 0 && si.byte_fallback == 0 &&
                  si.add_dummy_prefix == 1 && si.remove_extra_whitespaces == 1 && si.escape_whitespaces == 1 &&
                  si.treat_whitespace_as_suffix == 0 && strcmp(si.normalizer_name, "nmt_nfkc") == 0,
              "vocab: spm_info fields mismatch");
        float    sc = 0.0f;
        uint32_t ty = 0u;
        CHECK(ore_lips_model_spm_piece(mf, 3, buf, sizeof(buf), &sc, &ty) == 6 &&
                  strcmp(buf, "\xE2\x96\x81" "cat") == 0 && sc == -2.25f && ty == 1u,
              "vocab: spm[3] mismatch");
        CHECK(ore_lips_model_spm_piece(mf, 4, buf, sizeof(buf), &sc, &ty) == 1 &&
                  strcmp(buf, "s") == 0 && sc == -3.5f && ty == 1u,
              "vocab: spm[4] mismatch");
        CHECK(ore_lips_model_spm_piece(mf, 5, buf, sizeof(buf), &sc, &ty) == -1, "vocab: spm OOB");
        ore_lips_model_close(mf);
    }
    free(full.p);

    // 3. Mismatched dict count or mismatched spm score count is refused.
    bytes bad_d = serialize_vocab(w, "flare-lips", 1, 1, 0, 0, NULL);
    ore_lips_model * mbd = ore_lips_model_open_memory(bad_d.p, bad_d.n, NULL);
    CHECK(mbd == NULL, "vocab: mismatched dict count opened");
    ore_lips_model_close(mbd);
    free(bad_d.p);

    bytes bad_s = serialize_vocab(w, "flare-lips", 1, 0, 1, 0, NULL);
    ore_lips_model * mbs = ore_lips_model_open_memory(bad_s.p, bad_s.n, NULL);
    CHECK(mbs == NULL, "vocab: mismatched spm scores count opened");
    ore_lips_model_close(mbs);
    free(bad_s.p);

    free_net(w);
}

// ---- one person's part -----------------------------------------------------

enum { RANK = 3 };

static const char * const LEARN_NORMS[] = { "input_layernorm1", "input_layernorm2", "input_layernorm3",
                                            "post_layernorm",   "conv.net.0",       "conv.net.6" };
static const char * const LEARN_LINS[]  = { "mlp1.gate_proj",   "mlp1.up_proj",     "mlp1.down_proj",
                                            "mlp2.gate_proj",   "mlp2.up_proj",     "mlp2.down_proj",
                                            "self_attn.q_proj", "self_attn.k_proj", "self_attn.v_proj",
                                            "self_attn.o_proj", "conv.net.1",       "conv.net.8" };
static const char * const LEARN_DEC[]   = { "self_attn_layer_norm", "encoder_attn_layer_norm", "final_layer_norm" };

static tdesc * add_learned(net * part, const char * p, const char * n, const char * what, int in, int out, double spread) {
    char s[96];
    snprintf(s, sizeof(s), "%s%s.%s", p, n, what);
    return add_t(part, s, in, out, ORE_T_F32, spread, 0.0);
}

// A part for `w`. `size` 0 gives one that says nothing.
static net * make_part(const net * w, double size) {
    net * part = (net *) calloc(1, sizeof(*part));
    char  p[32], s[96];
    for (int i = 0; i < w->enc_layers + w->dec_layers; ++i) {
        const int dec = i >= w->enc_layers;
        snprintf(p, sizeof(p), "%s.%d.", dec ? "dec" : "enc", dec ? i - w->enc_layers : i);
        for (int k = 0; k < (dec ? 3 : 6); ++k) {
            add_learned(part, p, dec ? LEARN_DEC[k] : LEARN_NORMS[k], "scale", w->D, 1, 0.2 * size);
            add_learned(part, p, dec ? LEARN_DEC[k] : LEARN_NORMS[k], "shift", w->D, 1, 0.1 * size);
        }
        for (int k = 0; !dec && k < 12; ++k) {
            snprintf(s, sizeof(s), "%s%s.weight", p, LEARN_LINS[k]);
            const tdesc * t = find_t(w, s);
            add_learned(part, p, LEARN_LINS[k], "down", t->n_in, RANK, 0.3 / sqrt((double) t->n_in));
            add_learned(part, p, LEARN_LINS[k], "up", t->n_out, RANK, 0.3 * size);
        }
    }
    return part;
}

// The reader that `part` is meant to make of `w`, with everything in its own weights.
static void work_in(net * w, const net * part) {
    char p[32], s[96];
    for (int i = 0; i < w->enc_layers + w->dec_layers; ++i) {
        const int dec = i >= w->enc_layers;
        snprintf(p, sizeof(p), "%s.%d.", dec ? "dec" : "enc", dec ? i - w->enc_layers : i);
        for (int k = 0; k < (dec ? 3 : 6); ++k) {
            const char * n = dec ? LEARN_DEC[k] : LEARN_NORMS[k];
            snprintf(s, sizeof(s), "%s%s.weight", p, n); double * g = find_t(w, s)->v;
            snprintf(s, sizeof(s), "%s%s.scale", p, n);  const double * a = find_t(part, s)->v;
            snprintf(s, sizeof(s), "%s%s.shift", p, n);  const double * b = find_t(part, s)->v;
            for (int q = 0; q < w->D; ++q) g[q] *= 1.0 + a[q];
            if (dec) {
                snprintf(s, sizeof(s), "%s%s.bias", p, n);
                double * nb = find_t(w, s)->v;
                for (int q = 0; q < w->D; ++q) nb[q] = nb[q] * (1.0 + a[q]) + b[q];
            } else {
                for (int q = 0; q < w->D; ++q) g[w->D + q] = b[q];
            }
        }
        for (int k = 0; !dec && k < 12; ++k) {
            snprintf(s, sizeof(s), "%s%s.weight", p, LEARN_LINS[k]); tdesc * t = find_t(w, s);
            snprintf(s, sizeof(s), "%s%s.down", p, LEARN_LINS[k]);   const double * d = find_t(part, s)->v;
            snprintf(s, sizeof(s), "%s%s.up", p, LEARN_LINS[k]);     const double * u = find_t(part, s)->v;
            for (int o = 0; o < t->n_out; ++o)
                for (int in = 0; in < t->n_in; ++in)
                    for (int r = 0; r < RANK; ++r) t->v[(size_t) o * t->n_in + in] += u[r * t->n_out + o] * d[r * t->n_in + in];
        }
    }
}

static bytes serialize_part(const net * part, const char * arch, uint64_t mark) {
    bytes b = { NULL, 0, 0 };
    char  hex[17];
    snprintf(hex, sizeof(hex), "%016llx", (unsigned long long) mark);
    put_b(&b, "GGUF", 4);
    put32(&b, 3);
    put64(&b, (uint64_t) part->n);
    put64(&b, 3);
    put_str(&b, "general.architecture"); put32(&b, 8); put_str(&b, arch);
    put_str(&b, "general.alignment");    put32(&b, 4); put32(&b, 64);
    put_str(&b, "flare.learned.reader"); put32(&b, 8); put_str(&b, hex);
    uint64_t at = 0;
    for (int i = 0; i < part->n; ++i) {
        const tdesc * t = &part->t[i];
        put_str(&b, t->name);
        put32(&b, t->n_out > 1 ? 2 : 1);
        put64(&b, (uint64_t) t->n_in);
        if (t->n_out > 1) put64(&b, (uint64_t) t->n_out);
        put32(&b, t->type);
        put64(&b, at);
        at += (t->bytes + 63) / 64 * 64;
    }
    const uint8_t zero[64] = { 0 };
    put_b(&b, zero, (64 - b.n % 64) % 64);
    for (int i = 0; i < part->n; ++i) {
        put_b(&b, part->t[i].raw, part->t[i].bytes);
        put_b(&b, zero, (64 - part->t[i].bytes % 64) % 64);
    }
    return b;
}

static void check_learned(uint32_t mtype, const char * label) {
    enum { T = 11 };
    net *            w    = make_net(mtype);
    bytes            file = serialize(w, "flare-lips", NULL);
    ore_lips_model * m    = ore_lips_model_open_memory(file.p, file.n, NULL);
    CHECK(m != NULL, "%s: reader for the part refused", label);
    if (!m) return;
    const uint64_t mark = ore_lips_model_mark(m);
    CHECK(mark != 0 && mark == ore_lips_model_mark(m) && ore_lips_model_mark(NULL) == 0, "%s: mark", label);

    net *              part  = make_part(w, 1.0);
    net *              still = make_part(w, 0.0);
    bytes              pf    = serialize_part(part, "flare-lips-learned", mark);
    bytes              sf    = serialize_part(still, "flare-lips-learned", mark);
    const char *       err   = "sentinel";
    ore_lips_learned * mine  = ore_lips_learned_open_memory(m, pf.p, pf.n, &err);
    ore_lips_learned * calm  = ore_lips_learned_open_memory(m, sf.p, sf.n, NULL);
    CHECK(mine != NULL && err == NULL, "%s: part refused: %s", label, err ? err : "?");
    CHECK(calm != NULL, "%s: silent part refused", label);

    uint8_t * lip  = (uint8_t *) malloc((size_t) T * LIPS_FRAME_PIXELS);
    uint8_t * face = (uint8_t *) malloc((size_t) T * LIPS_FRAME_PIXELS);
    make_frames(lip, face, T);
    work_in(w, part);
    double *  ref    = d_encode(w, lip, face, T);
    const int seq[3] = { 2, 9, 31 };
    double    ref_lp[64];
    d_decode_seq(w, ref, T, seq, 3, ref_lp);

    const size_t n = (size_t) T * (size_t) w->D, bytes_n = n * sizeof(float);
    float *      plain = (float *) malloc(bytes_n), * worn = (float *) malloc(bytes_n), * first = NULL;
    float *      again = (float *) malloc(bytes_n), * rows = (float *) malloc(bytes_n);
    float        lp[64], lp0[64], first_lp[64];
    const char * tables[] = { "generic", "neon", "avx512", "avx512+avx2", "avx2", "sse" };
    for (size_t k = 0; mine && calm && k < sizeof(tables) / sizeof(*tables); ++k) {
        for (int th = 1; th <= 3; th += 2) {
            ore_lips * s = ore_lips_open_kernels(m, th, tables[k]);
            if (!s) continue;
            int node = -1;
            CHECK(ore_lips_rows(s) == NULL && !ore_lips_wears(s), "%s: something before anything", label);
            CHECK(ore_lips_encode(s, lip, face, T, plain) == ORE_OK, "%s/%s: plain", label, tables[k]);
            CHECK(ore_lips_next(s, -1, 2, lp0, &node) == ORE_OK, "%s/%s: plain next", label, tables[k]);
            CHECK(ore_lips_rows(s) != NULL, "%s/%s: no rows", label, tables[k]);
            memcpy(rows, ore_lips_rows(s), bytes_n);

            CHECK(ore_lips_wear(s, mine) == ORE_OK && ore_lips_wears(s), "%s/%s: wear", label, tables[k]);
            CHECK(ore_lips_frames(s) == 0 && ore_lips_rows(s) == NULL && ore_lips_next(s, -1, 2, lp, NULL) == ORE_ERR_INVALID,
                  "%s/%s: the film of before is still there", label, tables[k]);
            CHECK(ore_lips_encode(s, lip, face, T, worn) == ORE_OK, "%s/%s: worn", label, tables[k]);
            const double off = rel_max_err(worn, ref, n);
            CHECK(off < (mtype == ORE_T_F32 ? 5e-4 : 0.15), "%s/%s: worn rel err %.5f", label, tables[k], off);
            CHECK(memcmp(rows, ore_lips_rows(s), bytes_n) == 0, "%s/%s: the part changed the eyes", label, tables[k]);
            node = -1;
            for (int step = 0; step < 3; ++step) {
                CHECK(ore_lips_next(s, node, seq[step], lp, &node) == ORE_OK, "%s/%s: worn next", label, tables[k]);
            }
            const double lp_off = rel_max_err(lp, ref_lp, (size_t) w->vocab);
            CHECK(lp_off < (mtype == ORE_T_F32 ? 5e-4 : 0.15), "%s/%s: worn dec rel err %.5f", label, tables[k], lp_off);
            check_many_are_the_same(s, w->vocab, label, tables[k]);
            if (!first) {
                first = (float *) malloc(bytes_n);
                memcpy(first, worn, bytes_n);
                memcpy(first_lp, lp, sizeof(lp));
            } else if (strcmp(tables[k], "sse") != 0) {
                CHECK(memcmp(first, worn, bytes_n) == 0 && memcmp(first_lp, lp, (size_t) w->vocab * sizeof(float)) == 0,
                      "%s: %s (%d threads) worn differs from generic", label, tables[k], th);
            }

            // Out of the kept rows, also when they are the session's own.
            CHECK(ore_lips_encode_rows(s, ore_lips_rows(s), T, again) == ORE_OK && memcmp(again, worn, bytes_n) == 0,
                  "%s/%s: own rows read otherwise", label, tables[k]);
            CHECK(ore_lips_encode_rows(s, rows, T, again) == ORE_OK && memcmp(again, worn, bytes_n) == 0 &&
                      ore_lips_frames(s) == T,
                  "%s/%s: rows read otherwise than the film", label, tables[k]);

            // Only the eyes, for a film that is read in stretches: the same rows, and nothing to ask yet.
            const int half = T / 2, D = w->D;
            memset(again, 0, bytes_n);
            CHECK(ore_lips_begin(s) == ORE_OK && ore_lips_feed(s, lip, face, 11) == ORE_OK &&
                      ore_lips_feed(s, lip + 11 * LIPS_FRAME_PIXELS, face + 11 * LIPS_FRAME_PIXELS, T - 11) == ORE_OK &&
                      ore_lips_finish_rows(s, again, T - 1) == ORE_ERR_INVALID && ore_lips_finish_rows(s, NULL, T) == ORE_ERR_INVALID &&
                      ore_lips_finish_rows(s, again, T) == ORE_OK && memcmp(again, rows, bytes_n) == 0,
                  "%s/%s: the eyes alone see something else", label, tables[k]);
            CHECK(ore_lips_frames(s) == 0 && ore_lips_rows(s) == NULL && ore_lips_next(s, -1, 2, lp, NULL) == ORE_ERR_INVALID &&
                      ore_lips_finish_rows(s, again, T) == ORE_ERR_INVALID,
                  "%s/%s: something is encoded", label, tables[k]);
            CHECK(ore_lips_encode_rows(s, rows + (size_t) half * (size_t) D, T - half, again) == ORE_OK && ore_lips_frames(s) == T - half &&
                      ore_lips_encode_rows(s, rows, half, again) == ORE_OK && ore_lips_frames(s) == half,
                  "%s/%s: a stretch", label, tables[k]);

            // Put on in the middle of a film: the eyes go on.
            CHECK(ore_lips_wear(s, NULL) == ORE_OK && ore_lips_begin(s) == ORE_OK && ore_lips_feed(s, lip, face, 10) == ORE_OK &&
                      ore_lips_wear(s, mine) == ORE_OK &&
                      ore_lips_feed(s, lip + 10 * LIPS_FRAME_PIXELS, face + 10 * LIPS_FRAME_PIXELS, T - 10) == ORE_OK &&
                      ore_lips_finish(s, again) == ORE_OK && memcmp(again, worn, bytes_n) == 0,
                  "%s/%s: put on in the middle", label, tables[k]);

            // Off again, and a part that says nothing: as if nothing had been.
            for (int silent = 0; silent < 2; ++silent) {
                CHECK(ore_lips_wear(s, silent ? calm : NULL) == ORE_OK && ore_lips_wears(s) == silent, "%s: off", label);
                CHECK(ore_lips_encode(s, lip, face, T, again) == ORE_OK && ore_lips_next(s, -1, 2, lp, NULL) == ORE_OK, "%s: off", label);
                CHECK(memcmp(again, plain, bytes_n) == 0 && memcmp(lp, lp0, (size_t) w->vocab * sizeof(float)) == 0,
                      "%s/%s: a trace of the part (silent %d)", label, tables[k], silent);
            }
            CHECK(ore_lips_encode_rows(s, NULL, 1, NULL) == ORE_ERR_INVALID && ore_lips_encode_rows(NULL, rows, 1, NULL) == ORE_ERR_INVALID &&
                      ore_lips_encode_rows(s, rows, ORE_LIPS_MAX_FRAMES + 1, NULL) == ORE_ERR_INVALID &&
                      ore_lips_encode_rows(s, NULL, 0, NULL) == ORE_OK && ore_lips_wear(NULL, NULL) == ORE_ERR_INVALID,
                  "%s: bad arguments", label);
            ore_lips_close(s);
        }
    }

    // Another reader, even one with a single other norm, doesn't take it.
    {
        net *   other = make_net(mtype);
        bytes   of    = serialize(other, "flare-lips", NULL);
        ore_lips_model * om = ore_lips_model_open_memory(of.p, of.n, NULL);
        CHECK(om && ore_lips_model_mark(om) != mark, "%s: two readers, one mark", label);
        CHECK(ore_lips_learned_open_memory(om, pf.p, pf.n, &err) == NULL && err != NULL, "%s: worn by another reader", label);
        ore_lips * os = ore_lips_open(om, 1);
        CHECK(os && mine && ore_lips_wear(os, mine) == ORE_ERR_INVALID && !ore_lips_wears(os), "%s: put on another reader", label);
        ore_lips_close(os);
        ore_lips_model_close(om);
        free(of.p);
        free_net(other);
    }
    // Broken parts.
    CHECK(ore_lips_learned_open(m, NULL, &err) == NULL && ore_lips_learned_open(m, "/no/such/part.gguf", &err) == NULL &&
              ore_lips_learned_open_memory(NULL, pf.p, pf.n, &err) == NULL && ore_lips_learned_open_memory(m, NULL, 0, &err) == NULL &&
              ore_lips_learned_open_memory(m, file.p, file.n, &err) == NULL && err != NULL,
          "%s: no part opened as one", label);
    int opened = 0;
    for (size_t cut = 0; cut < pf.n - 63; cut += 4099) {
        ore_lips_learned * q = ore_lips_learned_open_memory(m, pf.p, cut, NULL);
        opened += q != NULL;
        ore_lips_learned_close(q);
    }
    CHECK(opened == 0, "%s: %d truncated parts opened", label, opened);
    for (int i = 0; i < part->n; i += 7) {
        for (int how = 0; how < 3; ++how) { // gone, not a number, of another shape
            tdesc *     t = &part->t[i];
            float       was, nan = NAN;
            const size_t at = t->bytes - 4;
            memcpy(&was, t->raw + at, 4);
            if (how == 0) t->name[0] ^= 1;
            if (how == 1) memcpy(t->raw + at, &nan, 4);
            if (how == 2) t->n_in -= 1;
            bytes broken = serialize_part(part, "flare-lips-learned", mark);
            if (how == 0) t->name[0] ^= 1;
            if (how == 1) memcpy(t->raw + at, &was, 4);
            if (how == 2) t->n_in += 1;
            ore_lips_learned * q = ore_lips_learned_open_memory(m, broken.p, broken.n, NULL);
            CHECK(q == NULL, "%s: %s broken (%d) still opened", label, t->name, how);
            ore_lips_learned_close(q);
            free(broken.p);
        }
    }
    // Without memory.
    long hits = 0;
    for (refuse_at = 0; refuse_at < 20; ++refuse_at, ++hits) {
        asked                = 0;
        ore_lips_learned * q = ore_lips_learned_open_memory(m, pf.p, pf.n, NULL);
        if (!q) continue;
        ore_lips_learned_close(q);
        break;
    }
    refuse_at = -1;
    CHECK(hits == 2, "%s: %ld places without memory", label, hits);

    free(first); free(plain); free(worn); free(again); free(rows); free(ref); free(lip); free(face);
    ore_lips_learned_close(mine);
    ore_lips_learned_close(calm);
    ore_lips_learned_close(NULL);
    ore_lips_model_close(m);
    free(file.p); free(pf.p); free(sf.p);
    free_net(w); free_net(part); free_net(still);
}

// A reader that also hears, and one with closed eyes.
static void check_ear(uint32_t mtype, const char * label) {
    enum { T = 9 };
    const double bar = mtype == ORE_T_F32 ? 5e-4 : 0.15;
    net *        w   = make_net(mtype);
    bytes        deaf_file = serialize(w, "flare-lips", NULL);
    add_ear(w, mtype);
    bytes            file = serialize(w, "flare-lips", NULL);
    const char *     err  = "sentinel";
    ore_lips_model * m    = ore_lips_model_open_memory(file.p, file.n, &err);
    ore_lips_model * deaf = ore_lips_model_open_memory(deaf_file.p, deaf_file.n, NULL);
    CHECK(m && deaf && err == NULL, "%s: refused: %s", label, err ? err : "?");
    if (!m || !deaf) return;
    CHECK(ore_lips_model_ear_dim(m) == EAR_DIM && ore_lips_model_ear_dim(deaf) == 0 && ore_lips_model_ear_dim(NULL) == 0,
          "%s: width of the hearing", label);
    CHECK(ore_lips_model_mark(m) == ore_lips_model_mark(deaf), "%s: the mark is about the reader's own norms", label);

    uint8_t * lip  = (uint8_t *) malloc((size_t) T * LIPS_FRAME_PIXELS);
    uint8_t * face = (uint8_t *) malloc((size_t) T * LIPS_FRAME_PIXELS);
    make_frames(lip, face, T);
    float ear[6 * EAR_DIM];
    for (int i = 0; i < 6 * EAR_DIM; ++i) ear[i] = 0.4f + 3.0f * rnd_f();
    const size_t n = (size_t) T * (size_t) w->D, size = n * sizeof(float);
    float *      plain = (float *) malloc(size), * got = (float *) malloc(size), * other = (float *) malloc(size);
    float *      first[4] = { NULL, NULL, NULL, NULL }, * own[4];
    // rows of hearing (0: none), closed eyes. 5 rows are 10 pictures, one more than there are; 3 end before the pictures do.
    const int how[4][2] = { { 5, 0 }, { 3, 0 }, { 5, 1 }, { 0, 1 } };
    double *  ref[4];
    double    ref_lp[4][64];
    const int seq[3] = { 2, 11, 30 };
    for (int i = 0; i < 4; ++i) {
        d_ear      = how[i][0] ? ear : NULL;
        d_ear_rows = how[i][0];
        d_shut     = how[i][1];
        ref[i]     = d_encode(w, lip, face, T);
        d_decode_seq(w, ref[i], T, seq, 3, ref_lp[i]);
    }
    d_ear  = NULL;
    d_shut = 0;
    for (int i = 0; i < 4; ++i) own[i] = (float *) malloc(size); // what this table gave

    const char * tables[] = { "generic", "neon", "avx512", "avx512+avx2", "avx2", "sse" };
    for (size_t k = 0; k < sizeof(tables) / sizeof(*tables); ++k) {
        for (int th = 1; th <= 3; th += 2) {
            ore_lips * s = ore_lips_open_kernels(m, th, tables[k]);
            ore_lips * z = ore_lips_open_kernels(deaf, th, tables[k]);
            if (!s || !z) {
                ore_lips_close(s);
                ore_lips_close(z);
                continue;
            }
            CHECK(ore_lips_encode(z, lip, face, T, plain) == ORE_OK && ore_lips_encode(s, lip, face, T, got) == ORE_OK &&
                      memcmp(plain, got, size) == 0, "%s/%s: with nothing heard it reads otherwise", label, tables[k]);
            for (int i = 0; i < 4; ++i) {
                CHECK(ore_lips_set_ear(s, how[i][0] ? ear : NULL, how[i][0], EAR_DIM) == ORE_OK, "%s/%s: hand over", label, tables[k]);
                const ore_status st = how[i][1] ? ore_lips_encode_shut(s, T, got) : ore_lips_encode(s, lip, face, T, got);
                CHECK(st == ORE_OK && ore_lips_frames(s) == T, "%s/%s: way %d", label, tables[k], i);
                const double off = rel_max_err(got, ref[i], n);
                CHECK(off < bar, "%s/%s: way %d is %.5f off", label, tables[k], i, off);
                float lp[64];
                int   node = -1;
                for (int q = 0; q < 3; ++q) CHECK(ore_lips_next(s, node, seq[q], lp, &node) == ORE_OK, "%s: next", label);
                const double lp_off = rel_max_err(lp, ref_lp[i], (size_t) w->vocab);
                CHECK(lp_off < bar, "%s/%s: way %d writes %.5f off", label, tables[k], i, lp_off);
                memcpy(own[i], got, size);
                if (!first[i]) {
                    first[i] = (float *) malloc(size);
                    memcpy(first[i], got, size);
                } else if (strcmp(tables[k], "sse") != 0) {
                    CHECK(memcmp(first[i], got, size) == 0, "%s: %s (%d threads) way %d differs", label, tables[k], th, i);
                }
            }
            // Handed over while the pictures are still coming, and from the rows of the eyes.
            CHECK(ore_lips_set_ear(s, NULL, 0, 0) == ORE_OK && ore_lips_begin(s) == ORE_OK &&
                      ore_lips_feed(s, lip, face, 4) == ORE_OK && ore_lips_set_ear(s, ear, 5, EAR_DIM) == ORE_OK &&
                      ore_lips_feed(s, lip + 4 * LIPS_FRAME_PIXELS, face + 4 * LIPS_FRAME_PIXELS, T - 4) == ORE_OK &&
                      ore_lips_finish(s, got) == ORE_OK, "%s/%s: while it is fed", label, tables[k]);
            CHECK(memcmp(own[0], got, size) == 0, "%s/%s: fed in pieces it hears otherwise", label, tables[k]);
            memcpy(other, ore_lips_rows(s), size);
            CHECK(ore_lips_encode_rows(s, other, T, got) == ORE_OK && memcmp(own[0], got, size) == 0,
                  "%s/%s: from the rows of the eyes", label, tables[k]);
            // Taken back, by NULL and by a trim.
            CHECK(ore_lips_set_ear(s, NULL, 5, EAR_DIM) == ORE_OK && ore_lips_encode(s, lip, face, T, got) == ORE_OK &&
                      memcmp(plain, got, size) == 0, "%s/%s: taken back it still hears", label, tables[k]);
            CHECK(ore_lips_set_ear(s, ear, 5, EAR_DIM) == ORE_OK, "%s: again", label);
            ore_lips_trim(s);
            CHECK(ore_lips_encode(s, lip, face, T, got) == ORE_OK && memcmp(plain, got, size) == 0,
                  "%s/%s: after a trim it still hears", label, tables[k]);
            // What may not be handed over.
            CHECK(ore_lips_set_ear(s, ear, 5, EAR_DIM - 32) == ORE_ERR_INVALID && ore_lips_set_ear(s, ear, -1, EAR_DIM) == ORE_ERR_INVALID &&
                      ore_lips_set_ear(s, ear, ORE_LIPS_MAX_FRAMES + 1, EAR_DIM) == ORE_ERR_INVALID &&
                      ore_lips_set_ear(NULL, ear, 5, EAR_DIM) == ORE_ERR_INVALID && ore_lips_set_ear(z, ear, 5, EAR_DIM) == ORE_ERR_INVALID &&
                      ore_lips_encode_shut(NULL, T, NULL) == ORE_ERR_INVALID && ore_lips_encode_shut(s, -1, NULL) == ORE_ERR_INVALID &&
                      ore_lips_encode_shut(s, ORE_LIPS_MAX_FRAMES + 1, NULL) == ORE_ERR_INVALID && ore_lips_encode_shut(s, 0, NULL) == ORE_OK,
                  "%s/%s: what may not be handed over", label, tables[k]);
            // Stopped, and without memory: refused, and right again afterwards.
            CHECK(ore_lips_set_ear(s, ear, 5, EAR_DIM) == ORE_OK, "%s: again", label);
            times_asked = 0;
            stop_at     = 1;
            ore_lips_set_abort(s, stop_cb, NULL);
            CHECK(ore_lips_encode_shut(s, T, NULL) == ORE_ERR_ABORTED && ore_lips_frames(s) == 0, "%s/%s: stop", label, tables[k]);
            ore_lips_set_abort(s, NULL, NULL);
            CHECK(ore_lips_encode_shut(s, T, got) == ORE_OK && memcmp(own[2], got, size) == 0,
                  "%s/%s: after a stop", label, tables[k]);
            long left_out = 0;
            for (refuse_at = 0; k == 0 && th == 1 && refuse_at < 200; ++refuse_at) {
                ore_lips_trim(s);
                asked = 0;
                ore_status st = ore_lips_set_ear(s, ear, 5, EAR_DIM);
                if (st == ORE_OK) st = ore_lips_encode_shut(s, T, got);
                if (st == ORE_OK && asked <= refuse_at) break;
                CHECK(st == ORE_ERR_MEMORY || st == ORE_OK, "%s/%s: refused memory %ld gives %d", label, tables[k], refuse_at, (int) st);
                left_out += st == ORE_ERR_MEMORY;
            }
            refuse_at = -1;
            CHECK((k > 0 || th > 1 || left_out > 4) && memcmp(own[2], got, size) == 0, "%s/%s: %ld places without memory", label, tables[k], left_out);
            ore_lips_close(s);
            ore_lips_close(z);
        }
    }
    // Broken files: one of the layers missing, or of another width.
    const char * const names[] = { "ear.norm.weight", "ear.norm.bias", "ear.two.weight", "ear.two.bias", "ear.into.weight",
                                   "ear.into.bias",   "ear.tail.weight", "ear.tail.bias" };
    for (size_t i = 0; i < sizeof(names) / sizeof(*names); ++i) {
        for (int kind = 0; kind < 2; ++kind) {
            tdesc *   t    = find_t(w, names[i]);
            const int n_in = t->n_in;
            const char was = t->name[4];
            if (kind == 0) t->name[4] = 'x';
            if (kind == 1) t->n_in = n_in / 2;
            bytes            broken = serialize(w, "flare-lips", NULL);
            ore_lips_model * q      = ore_lips_model_open_memory(broken.p, broken.n, NULL);
            CHECK(q == NULL, "%s: %s broken (%d) still opened", label, names[i], kind);
            ore_lips_model_close(q);
            free(broken.p);
            t->name[4] = was;
            t->n_in    = n_in;
        }
    }
    for (int i = 0; i < 4; ++i) { free(first[i]); free(own[i]); free(ref[i]); }
    free(plain); free(got); free(other); free(lip); free(face);
    ore_lips_model_close(m);
    ore_lips_model_close(deaf);
    free(file.p); free(deaf_file.p);
    free_net(w);
}

// The same search told as simply as possible: every sentence is read again from its beginning in a session of its own.
typedef struct { double sum; int n, w[ORE_LIPS_MAX_WRITTEN + 1]; } told;
static void joined_chances(ore_lips * a, ore_lips * b, double weight, const int * w, int n, int V, double * out) {
    float lp[2][64];
    for (int side = 0; side < (b ? 2 : 1); ++side) {
        int node = -1;
        CHECK(ore_lips_next(side ? b : a, -1, 2, lp[side], &node) == ORE_OK, "simple search: begin");
        for (int i = 0; i < n; ++i) CHECK(ore_lips_next(side ? b : a, node, w[i], lp[side], &node) == ORE_OK, "simple search: step");
    }
    double sum = 0;
    for (int t = 0; t < V; ++t) sum += exp(out[t] = b ? weight * lp[0][t] + (1 - weight) * lp[1][t] : lp[0][t]);
    for (int t = 0; t < V; ++t) out[t] -= log(sum);
}
static told simple_search(ore_lips * a, ore_lips * b, double weight, int beam, int V, int most) {
    static told now[16], next[16];
    told        best  = { -INFINITY, 0, { 0 } };
    double      score = -INFINITY;
    int         rows = 1, ended = 0;
    memset(&now[0], 0, sizeof(now[0]));
    for (int n = 1; n <= most && rows > 0 && ended < beam; ++n) {
        static double lp[16][64];
        for (int r = 0; r < rows; ++r) {
            joined_chances(a, b, weight, now[r].w, now[r].n, V, lp[r]);
            lp[r][0] = lp[r][1] = lp[r][3] = -99;
        }
        int kept = 0;
        for (int i = 0; i < 2 * beam && i < rows * V && kept < beam; ++i) {
            int    br = -1, bt = -1;
            double top = -INFINITY;
            for (int r = 0; r < rows; ++r) {
                for (int t = 0; t < V; ++t) {
                    if (now[r].sum + lp[r][t] > top) top = now[r].sum + lp[r][t], br = r, bt = t;
                }
            }
            lp[br][bt] = -INFINITY;
            if (bt == 2) {
                ++ended;
                if (top / n > score) score = top / n, best = now[br], best.sum = top;
            } else {
                next[kept]                  = now[br];
                next[kept].w[next[kept].n++] = bt;
                next[kept++].sum            = top;
            }
        }
        memcpy(now, next, sizeof(now));
        rows = kept;
    }
    return best;
}

static void check_two_looks(uint32_t mtype, const char * label) {
    enum { T = 12 };
    // The graphics processor's checks before this one draw numbers too. From here on a Mac makes
    // the same net as every other machine, one that writes sentences and ends them.
    rng = 1005u;
    net * w = make_net(mtype);
    add_ear(w, mtype);
    // The end piece has to come up now and then: it gets a word's place that the net likes.
    tdesc * e = find_t(w, "dec.embed_tokens.weight");
    for (int i = 0; i < w->D; ++i) {
        const float f = (float) (0.55 * (e->v[(size_t) 7 * w->D + i] + e->v[(size_t) 19 * w->D + i]));
        memcpy(e->raw + 4 * ((size_t) 2 * w->D + i), &f, 4);
        e->v[(size_t) 2 * w->D + i] = f;
    }
    bytes            file = serialize(w, "flare-lips", NULL);
    ore_lips_model * m    = ore_lips_model_open_memory(file.p, file.n, NULL);
    CHECK(m != NULL, "%s: refused", label);
    if (!m) return;
    uint8_t * lip  = (uint8_t *) malloc((size_t) T * LIPS_FRAME_PIXELS);
    uint8_t * face = (uint8_t *) malloc((size_t) T * LIPS_FRAME_PIXELS);
    make_frames(lip, face, T);
    float ear[6 * EAR_DIM];
    int   ended = 0, longest = 0;
    for (int turn = 0; turn < 4; ++turn) {
        for (int i = 0; i < 6 * EAR_DIM; ++i) ear[i] = 3.0f * rnd_f();
        ore_lips * s[4];
        for (int i = 0; i < 4; ++i) {
            s[i] = ore_lips_open_kernels(m, 2, NULL);
            CHECK(ore_lips_set_ear(s[i], ear, 6, EAR_DIM) == ORE_OK, "%s: hand over", label);
            CHECK((i & 1 ? ore_lips_encode_shut(s[i], T, NULL) : ore_lips_encode(s[i], lip, face, T, NULL)) == ORE_OK, "%s: look", label);
        }
        const float weights[] = { 0.6f, 0.3f, 1.0f };
        for (int i = 0; i < 6; ++i) {
            const int   alone = i >= 3, beam = 1 + 3 * (i % 3 != 1);
            const float share = weights[i % 3];
            int         got[ORE_LIPS_MAX_WRITTEN], n = -1;
            float       sure = 1.0f, again = 1.0f;
            CHECK(ore_lips_two_write(s[0], alone ? NULL : s[1], share, beam, got, &n, &sure) == ORE_OK, "%s: write", label);
            const told want = simple_search(s[2], alone ? NULL : s[3], share, beam, w->vocab, T / 3 + 8);
            CHECK(n == want.n && memcmp(got, want.w, (size_t) n * sizeof(int)) == 0, "%s: turn %d way %d wrote another sentence (%d, %d)",
                  label, turn, i, n, want.n);
            CHECK(isinf(want.sum) ? isinf(sure) : fabs(sure - want.sum) < 2e-3, "%s: sure %.4f, not %.4f", label, sure, want.sum);
            if (!isinf(sure)) {
                CHECK(ore_lips_two_sure(s[0], alone ? NULL : s[1], share, got, n, &again) == ORE_OK && fabsf(again - sure) < 2e-3f,
                      "%s: asked again %.4f, not %.4f", label, again, sure);
                ++ended;
                longest = ORE_MAX(longest, n);
            }
            // A sentence that is given, against the simple sum.
            const int given[5] = { 9, 3, 30, 9, 41 };
            double    sum = 0, lp[64];
            for (int q = 0; q <= 5; ++q) {
                joined_chances(s[2], alone ? NULL : s[3], share, given, q, w->vocab, lp);
                sum += lp[q < 5 ? given[q] : 2];
            }
            CHECK(ore_lips_two_sure(s[1], NULL, 1.0f, given, 0, &again) == ORE_OK && again < 0, "%s: the empty sentence", label);
            CHECK(ore_lips_two_sure(s[0], alone ? NULL : s[1], share, given, 5, &again) == ORE_OK && fabs(again - sum) < 2e-3,
                  "%s: a given sentence %.4f, not %.4f", label, again, sum);
        }
        int   got[ORE_LIPS_MAX_WRITTEN], n = 5;
        float sure = 1.0f;
        CHECK(ore_lips_two_write(NULL, s[1], 0.6f, 4, got, &n, &sure) == ORE_ERR_INVALID && n == 0 && isinf(sure) &&
                  ore_lips_two_write(s[0], s[0], 0.6f, 4, got, &n, NULL) == ORE_ERR_INVALID &&
                  ore_lips_two_write(s[0], s[1], 1.5f, 4, got, &n, NULL) == ORE_ERR_INVALID &&
                  ore_lips_two_write(s[0], s[1], NAN, 4, got, &n, NULL) == ORE_ERR_INVALID &&
                  ore_lips_two_write(s[0], s[1], 0.6f, 0, got, &n, NULL) == ORE_ERR_INVALID &&
                  ore_lips_two_write(s[0], s[1], 0.6f, 17, got, &n, NULL) == ORE_ERR_INVALID &&
                  ore_lips_two_write(s[0], s[1], 0.6f, 4, NULL, &n, NULL) == ORE_ERR_INVALID &&
                  ore_lips_two_write(s[0], s[1], 0.6f, 4, got, NULL, NULL) == ORE_ERR_INVALID &&
                  ore_lips_two_sure(s[0], s[1], 0.6f, NULL, 2, &sure) == ORE_ERR_INVALID &&
                  ore_lips_two_sure(s[0], s[1], 0.6f, got, ORE_LIPS_MAX_NEXT, &sure) == ORE_ERR_INVALID &&
                  ore_lips_two_sure(s[0], s[1], 0.6f, got, 0, NULL) == ORE_ERR_INVALID, "%s: what may not be asked", label);
        // Stopped in the middle, and without memory.
        times_asked = 0;
        stop_at     = 2;  // a sentence of nothing but its end asks nine times
        ore_lips_set_abort(s[1], stop_cb, NULL);
        CHECK(ore_lips_two_write(s[0], s[1], 0.6f, 4, got, &n, &sure) == ORE_ERR_ABORTED && n == 0 && isinf(sure), "%s: stop", label);
        ore_lips_set_abort(s[1], NULL, NULL);
        for (refuse_at = 0; refuse_at < 2; ++refuse_at) {
            asked = 0;
            CHECK(ore_lips_two_write(s[0], s[1], 0.6f, 4, got, &n, &sure) == ORE_ERR_MEMORY && n == 0, "%s: without memory %ld", label, refuse_at);
        }
        refuse_at = asked = 0;
        CHECK(ore_lips_two_sure(s[0], s[1], 0.6f, got, 0, &sure) == ORE_ERR_MEMORY && isinf(sure), "%s: sure without memory", label);
        refuse_at = -1;
        ore_lips_trim(s[1]);
        CHECK(ore_lips_two_write(s[0], s[1], 0.6f, 4, got, &n, &sure) == ORE_ERR_INVALID, "%s: a look that is gone", label);
        for (int i = 0; i < 4; ++i) ore_lips_close(s[i]);
    }
    CHECK(ended >= 6 && longest >= 2, "%s: only %d sentences came to an end, the longest of %d", label, ended, longest);
    ore_lips_model_close(m);
    free(lip); free(face); free(file.p);
    free_net(w);
}

int main(int argc, char ** argv) {
    const char * path = argc > 1 ? argv[1] : "lips_selftest.gguf";
    check_accuracy_and_pieces(path, ORE_T_F32, "f32");
    check_accuracy_and_pieces(path, ORE_T_Q8_0, "q8_0");
    check_broken_files_and_args(path);
    check_embedded_vocab();
    check_learned(ORE_T_F32, "learned f32");
    check_learned(ORE_T_Q8_0, "learned q8_0");
    check_ear(ORE_T_F32, "ear f32");
    check_ear(ORE_T_Q8_0, "ear q8_0");
    check_two_looks(ORE_T_F32, "two looks f32");
    check_two_looks(ORE_T_Q8_0, "two looks q8_0");
    remove(path);
    if (failures == 0) printf("ok: ore_lips\n");
    return failures == 0 ? 0 : 1;
}
