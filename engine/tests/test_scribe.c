// test_scribe - checks the network that writes a clip down, without its file.
//
//   test_scribe [SCRATCH_FILE]
//
// A small network of the same kind with made-up weights is written to a file
// and read back. What the engine computes must be what the plain definition,
// written out below in double precision, gives; every kernel table must give
// the same bits. Then everything that can go wrong goes wrong: files cut short
// and damaged at every place, each allocation refused in turn, and a reading
// stopped at every point where it asks. None may crash, and the reading after
// must be as good as the first.
#include "../src/ore_base.h"
#include "../src/ore_kernels.h"

#include <stdio.h>
#include <stdlib.h>

// The source is compiled into this program with allocations that can be
// refused; the library's own copy is then never linked.
static long refuse_at = -1, asked;
static int refused(void) { return refuse_at >= 0 && asked++ == refuse_at; }
static void * test_alloc(size_t n) { return refused() ? NULL : ore_alloc(n); }
static void * test_calloc(size_t a, size_t b) { return refused() ? NULL : calloc(a, b); }
static void * test_realloc(void * p, size_t n) { return refused() ? NULL : realloc(p, n); }
static int test_reserve(ore_qact * a, int rows, int n, int block) {
    return refused() ? 0 : ore_qact_reserve(a, rows, n, block);
}
#define ore_alloc test_alloc
#define ore_qact_reserve test_reserve
#define calloc test_calloc
#define realloc test_realloc
#include "../src/ore_scribe.c"
#include "mapped_pages.h"
#undef ore_alloc
#undef ore_qact_reserve
#undef calloc
#undef realloc

extern ore_speaker * ore_speaker_test_synthetic_open(int threads);

#if ORE_SCRIBE_METAL
#include <pthread.h>
static int on_graphics;  // readings on the graphics processor that were compared
#endif

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static int failures = 0;
#define CHECK(cond, ...)                    \
    do {                                    \
        if (!(cond)) {                      \
            printf("FAILED: " __VA_ARGS__); \
            printf("\n");                   \
            ++failures;                     \
        }                                   \
    } while (0)

static uint32_t rng = 0x2545f491u;
static uint32_t rnd_u32(void) {
    rng = rng * 1664525u + 1013904223u;
    return rng >> 8;
}
static float rnd_f(void) {  // about normal, 1 wide
    float s = 0;
    for (int i = 0; i < 4; ++i) s += (float) rnd_u32() * (1.0f / 16777216.0f);
    return (s - 2.0f) * 1.7f;
}

static const char * const tables[] = { "generic", "neon", "avx512", "avx512+avx2", "avx2", "sse" };
enum { TABLES = sizeof(tables) / sizeof(*tables) };

// ---- a small network ----------------------------------------------------------------

typedef struct {
    char      name[64];
    int       dims[4];
    uint32_t  type;
    double *  v;  // the values the engine must see
    uint8_t * raw;
    size_t    bytes;
} tensor;

typedef struct {
    tensor t[256];
    int    n;
    int    ch, width, heads, head, wide, taps, layers;
    int    w_width, w_heads, w_kv, w_head, w_wide, writers, words, end;
} network;

static const double * V(const network * w, const char * fmt, int a) {
    char name[64];
    snprintf(name, sizeof(name), fmt, a);
    for (int i = 0; i < w->n; ++i) {
        if (strcmp(w->t[i].name, name) == 0) return w->t[i].v;
    }
    printf("the test has no tensor %s\n", name);
    exit(2);
}

// What 110 bytes stand for, as ggml defines it.
static void q3k_values(const uint8_t * p, double * out) {
    uint8_t s[16];
    for (int i = 0; i < 16; ++i) {
        const int low = i < 8 ? p[96 + i] & 15 : p[96 + i - 8] >> 4;
        s[i]          = (uint8_t) (low | ((p[104 + i % 4] >> (2 * (i / 4))) & 3) << 4);
    }
    const double d = ore_f16_to_f32(ore_rd16(p + 108));
    for (int i = 0; i < 256; ++i) {
        const int two = (p[32 + (i / 128) * 32 + i % 32] >> (2 * ((i / 32) % 4))) & 3, top = (p[i % 32] >> (i / 32)) & 1;
        out[i]        = d * (s[i / 16] - 32) * (two - (top ? 0 : 4));
    }
}

static void q6k_values(const uint8_t * p, double * out) {
    const double d = ore_f16_to_f32(ore_rd16(p + 208));
    for (int half = 0; half < 2; ++half) {
        const uint8_t * low = p + 64 * half, * top = p + 128 + 32 * half;
        for (int l = 0; l < 32; ++l) {
            const int q[4] = { (low[l] & 15) | (top[l] & 3) << 4, (low[l + 32] & 15) | ((top[l] >> 2) & 3) << 4,
                               (low[l] >> 4) | ((top[l] >> 4) & 3) << 4, (low[l + 32] >> 4) | (top[l] >> 6) << 4 };
            for (int k = 0; k < 4; ++k) {
                const int i = 128 * half + 32 * k + l;
                out[i]      = d * (int8_t) p[192 + i / 16] * (q[k] - 32);
            }
        }
    }
}

static tensor * add4(network * w, const char * name, int a, int b, int c, int e, uint32_t type, double spread, double level) {
    tensor *       t = &w->t[w->n++];
    const size_t   n = (size_t) a * (size_t) b * (size_t) c * (size_t) e;
    const uint16_t d = ore_f32_to_f16((float) (spread / (type == ORE_T_Q8_0 ? 42.0 : type == ORE_T_Q3_K ? 35.0 : type == ORE_T_Q6_K ? 900.0 : 220.0)));
    const uint16_t least = ore_f32_to_f16((float) (spread / 30.0));
    snprintf(t->name, sizeof(t->name), "%s", name);
    t->dims[0] = a, t->dims[1] = b, t->dims[2] = c, t->dims[3] = e;
    t->type  = type;
    t->v     = (double *) malloc(n * sizeof(double));
    t->bytes = type == ORE_T_F32 ? n * 4 : type == ORE_T_Q8_0 ? n / 32 * 34 : n / 256 * (type == ORE_T_Q3_K ? 110 : type == ORE_T_Q6_K ? 210 : 144);
    t->raw   = (uint8_t *) malloc(t->bytes);
    if (type == ORE_T_F32) {
        for (size_t i = 0; i < n; ++i) {
            const float f = (float) (level + spread * rnd_f());
            memcpy(t->raw + 4 * i, &f, 4);
            t->v[i] = f;
        }
        return t;
    }
    for (size_t i = 0; i < t->bytes; ++i) t->raw[i] = (uint8_t) rnd_u32();
    for (size_t k = 0; type == ORE_T_Q8_0 && k < n / 32; ++k) {
        uint8_t * p = t->raw + k * 34;
        memcpy(p, &d, 2);
        for (int i = 0; i < 32; ++i) {
            const float x = rnd_f() * 42.0f;
            const int   q = (int) (x < -127.0f ? -127.0f : x > 127.0f ? 127.0f : x);
            p[2 + i]      = (uint8_t) (int8_t) q;
            t->v[k * 32 + i] = (double) ore_f16_to_f32(d) * q;
        }
    }
    for (size_t k = 0; type != ORE_T_Q8_0 && k < n / 256; ++k) {
        if (type == ORE_T_Q3_K) {
            memcpy(t->raw + k * 110 + 108, &d, 2);
            q3k_values(t->raw + k * 110, t->v + k * 256);
        } else if (type == ORE_T_Q6_K) {
            memcpy(t->raw + k * 210 + 208, &d, 2);
            q6k_values(t->raw + k * 210, t->v + k * 256);
        } else {
            uint8_t * p = t->raw + k * 144, sc[8], mn[8];
            memcpy(p, &d, 2);
            memcpy(p + 2, &least, 2);
            ore_q4k_scales(p, sc, mn);
            for (int i = 0; i < 256; ++i) {
                const int g = i / 32, q = (p[16 + (g / 2) * 32 + i % 32] >> ((g & 1) * 4)) & 15;
                t->v[k * 256 + i] = (double) ore_f16_to_f32(d) * sc[g] * q - (double) ore_f16_to_f32(least) * mn[g];
            }
        }
    }
    return t;
}

static void add(network * w, const char * where, const char * part, int n_in, int n_out, uint32_t type, double spread, double level) {
    char name[128];
    snprintf(name, sizeof(name), "%s%s", where, part);
    add4(w, name, n_in, n_out, 1, 1, type, spread, level);
}

static void add_lin(network * w, const char * where, const char * part, int n_in, int n_out, uint32_t type, int bias) {
    char name[96];
    snprintf(name, sizeof(name), "%s%s", where, part);
    add(w, name, ".weight", n_in, n_out, type, 1.0 / sqrt(n_in), 0.0);
    if (bias) add(w, name, ".bias", n_out, 1, ORE_T_F32, 0.1, 0.0);
}

// type: of the large matrices. other: the same network in other sizes.
static network * make_network(uint32_t type, int other, int layers) {
    network * w  = (network *) calloc(1, sizeof(*w));
    w->ch        = other ? 32 : 16;
    w->width     = other ? 512 : 256;
    w->heads     = 4;
    w->head      = other ? 128 : 64;
    w->wide      = other ? 768 : 512;
    w->taps      = other ? 5 : 9;
    w->layers    = layers;
    w->w_width   = 256;
    w->w_heads   = other ? 4 : 8;
    w->w_kv      = other ? 2 : 4;
    w->w_head    = other ? 64 : 32;
    w->w_wide    = 512;
    w->writers   = 2;
    w->words     = 256;
    w->end       = 3;
    const uint32_t half = type == ORE_T_Q3_K ? ORE_T_Q4_K : type;  // the outputs of attention are finer
    add4(w, "enc.pre_encode.conv.0.weight", 3, 3, 1, w->ch, ORE_T_F32, 0.4, 0.0);
    add(w, "enc.pre_encode.conv.0", ".bias", w->ch, 1, ORE_T_F32, 0.1, 0.0);
    for (int i = 0; i < 2; ++i) {
        char name[64];
        snprintf(name, sizeof(name), "enc.pre_encode.conv.%d.weight", 2 + 3 * i);
        add4(w, name, 3, 3, 1, w->ch, ORE_T_F32, 0.4, 0.0);
        snprintf(name, sizeof(name), "enc.pre_encode.conv.%d.bias", 2 + 3 * i);
        add(w, name, "", w->ch, 1, ORE_T_F32, 0.1, 0.0);
        snprintf(name, sizeof(name), "enc.pre_encode.conv.%d.weight", 3 + 3 * i);
        add4(w, name, 1, 1, w->ch, w->ch, ORE_T_F32, 0.4, 0.0);
        snprintf(name, sizeof(name), "enc.pre_encode.conv.%d.bias", 3 + 3 * i);
        add(w, name, "", w->ch, 1, ORE_T_F32, 0.1, 0.0);
    }
    add_lin(w, "enc.pre_encode.out", "", 16 * w->ch, w->width, type, 1);
    for (int i = 0; i < w->layers; ++i) {
        const int d = w->width, a = w->heads * w->head;
        char      b[32], name[64];
        snprintf(b, sizeof(b), "enc.blocks.%d.", i);
        for (int f = 1; f <= 2; ++f) {
            snprintf(name, sizeof(name), "%snorm_ff%d.weight", b, f);
            add(w, name, "", d, 1, ORE_T_F32, 0.2, 1.0);
            snprintf(name, sizeof(name), "%sff%d.", b, f);
            add_lin(w, name, "gate_proj", d, w->wide, type, 1);
            add_lin(w, name, "up_proj", d, w->wide, type, 1);
            add_lin(w, name, "down_proj", w->wide, d, type, 1);
        }
        add(w, b, "norm_attn.weight", d, 1, ORE_T_F32, 0.2, 1.0);
        add_lin(w, b, "attn.linear_q", d, a, type, 0);
        add_lin(w, b, "attn.linear_k", d, a, type, 0);
        add_lin(w, b, "attn.linear_v", d, a, type, 0);
        add_lin(w, b, "attn.linear_out", a, d, half, 1);
        add(w, b, "attn.q_norm.weight", w->head, 1, ORE_T_F32, 0.2, 1.0);
        add(w, b, "attn.k_norm.weight", w->head, 1, ORE_T_F32, 0.2, 1.0);
        add(w, b, "norm_conv.weight", d, 1, ORE_T_F32, 0.2, 1.0);
        add_lin(w, b, "conv.pointwise1", d, 2 * d, type, 1);
        snprintf(name, sizeof(name), "%sconv.depthwise.weight", b);
        add4(w, name, w->taps, 1, d, 1, ORE_T_F32, 0.4, 0.0);
        add(w, b, "conv.depthwise.bias", d, 1, ORE_T_F32, 0.1, 0.0);
        add(w, b, "conv.bn.weight", d, 1, ORE_T_F32, 0.2, 1.0);
        add(w, b, "conv.bn.bias", d, 1, ORE_T_F32, 0.1, 0.0);
        add(w, b, "conv.bn.running_mean", d, 1, ORE_T_F32, 0.1, 0.0);
        add(w, b, "conv.bn.running_var", d, 1, ORE_T_F32, 0.02, 0.5);
        add_lin(w, b, "conv.pointwise2", d, d, type, 1);
    }
    add(w, "enc.final_norm.weight", "", w->width, 1, ORE_T_F32, 0.2, 1.0);
    add_lin(w, "enc_dec_proj", "", w->width, w->w_width, type, 0);
    add(w, "dec.embed.token.weight", "", w->w_width, w->words, type == ORE_T_F32 ? ORE_T_F32 : ORE_T_Q6_K, 0.02, 0.0);
    for (int i = 0; i < w->writers; ++i) {
        const int d = w->w_width, a = w->w_heads * w->w_head, kv = w->w_kv * w->w_head;
        char      b[32];
        snprintf(b, sizeof(b), "dec.blocks.%d.", i);
        add(w, b, "norm_self.weight", d, 1, ORE_T_F32, 0.2, 1.0);
        add_lin(w, b, "self_attn.q", d, a, type, 0);
        add_lin(w, b, "self_attn.k", d, kv, type, 0);
        add_lin(w, b, "self_attn.v", d, kv, type, 0);
        add_lin(w, b, "self_attn.out", a, d, half, 0);
        add(w, b, "self_attn.q_norm.weight", w->w_head, 1, ORE_T_F32, 0.2, 1.0);
        add(w, b, "self_attn.k_norm.weight", w->w_head, 1, ORE_T_F32, 0.2, 1.0);
        add(w, b, "norm_cross.weight", d, 1, ORE_T_F32, 0.2, 1.0);
        add_lin(w, b, "cross_attn.q", d, a, type, 0);
        add_lin(w, b, "cross_attn.k", d, a, type, 0);
        add_lin(w, b, "cross_attn.v", d, a, type, 0);
        add_lin(w, b, "cross_attn.out", a, d, half, 0);
        add(w, b, "cross_attn.q_norm.weight", w->w_head, 1, ORE_T_F32, 0.2, 1.0);
        add(w, b, "cross_attn.k_norm.weight", w->w_head, 1, ORE_T_F32, 0.2, 1.0);
        add(w, b, "norm_ff.weight", d, 1, ORE_T_F32, 0.2, 1.0);
        add_lin(w, b, "ffn.gate_proj", d, w->w_wide, type, 0);
        add_lin(w, b, "ffn.up_proj", d, w->w_wide, type, 0);
        add_lin(w, b, "ffn.down_proj", w->w_wide, d, type, 0);
    }
    add(w, "dec.final_norm.weight", "", w->w_width, 1, ORE_T_F32, 0.2, 1.0);
    return w;
}

static void free_network(network * w) {
    for (int i = 0; i < w->n; ++i) {
        free(w->t[i].v);
        free(w->t[i].raw);
    }
    free(w);
}

// Every third piece begins a word, and some are bytes: the two of a letter, and
// one that belongs to none.
static const char * piece_text(int i, char out[16]) {
    if (i == 0) return "<unk>";
    if (i < 12) return "<|x|>";
    if (i % 16 == 0) return "<0xC3>";
    if (i % 16 == 1) return "<0xA9>";
    if (i % 16 == 2) return "<0xFF>";
    snprintf(out, 16, "%s%c%c", i % 3 ? "" : "\xe2\x96\x81", 'a' + i % 26, 'a' + i / 26);
    return out;
}
static uint32_t piece_type(int i) { return i == 0 ? 2 : i < 12 ? 3 : i % 16 < 3 ? 6 : 1; }

typedef struct {
    uint8_t * p;
    size_t    n, cap;
} bytes;
static void put(bytes * b, const void * p, size_t n) {
    if (b->n + n > b->cap) {
        b->cap = 2 * (b->n + n);
        b->p   = (uint8_t *) realloc(b->p, b->cap);
    }
    memcpy(b->p + b->n, p, n);
    b->n += n;
}
static void put32(bytes * b, uint32_t v) { put(b, &v, 4); }
static void put64(bytes * b, uint64_t v) { put(b, &v, 8); }
static void put_name(bytes * b, const char * s) {
    put64(b, strlen(s));
    put(b, s, strlen(s));
}
static uint64_t keys;
static void key(bytes * b, const char * name, uint32_t type) {
    put_name(b, name);
    put32(b, type);
    ++keys;
}
static void number(bytes * b, const char * name, int v) { key(b, name, 4), put32(b, (uint32_t) v); }
static void decimal(bytes * b, const char * name, float v) { key(b, name, 6), put(b, &v, 4); }
static void word(bytes * b, const char * name, const char * v) { key(b, name, 8), put_name(b, v); }
static void numbers(bytes * b, const char * name, const uint32_t * v, int n) {
    key(b, name, 9), put32(b, 5), put64(b, (uint64_t) n), put(b, v, 4 * (size_t) n);
}

// The file. *header: where the weights begin.
static bytes serialize(const network * w, size_t * header) {
    bytes b = { NULL, 0, 0 };
    put(&b, "GGUF", 4);
    put32(&b, 3);
    put64(&b, (uint64_t) w->n);
    put64(&b, 0);
    keys = 0;
    word(&b, "general.architecture", "cohere_v2");
    number(&b, "general.alignment", 32);
    number(&b, "stt.frontend.num_mels", 128);
    number(&b, "stt.frontend.sample_rate", 16000);
    number(&b, "stt.frontend.n_fft", 512);
    number(&b, "stt.frontend.win_length", 400);
    number(&b, "stt.frontend.hop_length", 160);
    decimal(&b, "stt.frontend.pre_emphasis", 0.97f);
    decimal(&b, "stt.frontend.f_min", 0.0f);
    decimal(&b, "stt.frontend.f_max", 8000.0f);
#define ENC "stt.cohere_v2.encoder."
#define DEC "stt.cohere_v2.decoder."
    number(&b, ENC "n_layers", w->layers);
    number(&b, ENC "d_model", w->width);
    number(&b, ENC "n_heads", w->heads);
    number(&b, ENC "head_dim", w->head);
    word(&b, ENC "ffn_act", "swiglu_silu");
    decimal(&b, ENC "ffn_residual_scale", 0.5f);
    word(&b, ENC "norm", "rms_norm");
    decimal(&b, ENC "rms_norm_eps", 1e-6f);
    decimal(&b, ENC "rope_theta", 10000.0f);
    word(&b, ENC "rope_style", "neox");
    number(&b, ENC "conv_kernel", w->taps);
    word(&b, ENC "conv_act", "silu");
    number(&b, ENC "subsampling_factor", 8);
    number(&b, ENC "subsampling_channels", w->ch);
    word(&b, ENC "subsampling_act", "silu");
    number(&b, DEC "n_layers", w->writers);
    number(&b, DEC "d_model", w->w_width);
    number(&b, DEC "n_heads", w->w_heads);
    number(&b, DEC "n_kv_heads", w->w_kv);
    number(&b, DEC "cross_n_heads", w->w_heads);
    number(&b, DEC "head_dim", w->w_head);
    word(&b, DEC "ffn_act", "swiglu_silu");
    decimal(&b, DEC "rms_norm_eps", 1e-6f);
    decimal(&b, DEC "rope_theta", 10000.0f);
    word(&b, DEC "rope_style", "neox");
    number(&b, "stt.cohere_v2.generation.max_length", 64);
    const uint32_t prefix[4] = { 9, 7, 4, 5 }, style[2] = { 6, 8 }, language[2] = { 10, 11 };
    numbers(&b, "stt.cohere_v2.prompt.prefix_token_ids", prefix, 4);
    numbers(&b, "stt.cohere_v2.prompt.transcript_style_token_ids", style, 2);
    numbers(&b, "stt.cohere_v2.prompt.language_token_ids", language, 2);
    number(&b, "stt.cohere_v2.prompt.auto_language_token_id", 2);
    key(&b, "stt.cohere_v2.prompt.languages", 9);
    put32(&b, 8), put64(&b, 2), put_name(&b, "en"), put_name(&b, "fr");
    number(&b, "tokenizer.ggml.eos_token_id", w->end);
    key(&b, "tokenizer.ggml.tokens", 9);
    put32(&b, 8), put64(&b, (uint64_t) w->words);
    char s[16];
    for (int i = 0; i < w->words; ++i) put_name(&b, piece_text(i, s));
    key(&b, "tokenizer.ggml.token_type", 9);
    put32(&b, 5), put64(&b, (uint64_t) w->words);
    for (int i = 0; i < w->words; ++i) put32(&b, piece_type(i));
    memcpy(b.p + 16, &keys, 8);
    uint64_t at = 0;
    for (int i = 0; i < w->n; ++i) {
        const tensor * t    = &w->t[i];
        const uint32_t dims = t->dims[3] > 1 ? 4 : t->dims[2] > 1 ? 3 : t->dims[1] > 1 ? 2 : 1;
        put_name(&b, t->name);
        put32(&b, dims);
        for (uint32_t k = 0; k < dims; ++k) put64(&b, (uint64_t) t->dims[k]);
        put32(&b, t->type);
        put64(&b, at);
        at += (t->bytes + 31) / 32 * 32;
    }
    const uint8_t zero[32] = { 0 };
    put(&b, zero, (32 - b.n % 32) % 32);
    *header = b.n;
    for (int i = 0; i < w->n; ++i) {
        put(&b, w->t[i].raw, w->t[i].bytes);
        put(&b, zero, (32 - w->t[i].bytes % 32) % 32);
    }
    return b;
}

static int write_file(const char * path, const uint8_t * p, size_t n) {
    FILE * f = fopen(path, "wb");
    if (!f) return 0;
    const size_t w = fwrite(p, 1, n, f);
    return fclose(f) == 0 && w == n;
}

// ---- the definition, step by step -----------------------------------------------------

static double silu(double x) { return x / (1 + exp(-x)); }

static double * room(size_t n) { return (double *) calloc(n, sizeof(double)); }

// [T][n_in] -> [T][n_out], a new array
static double * lin(const network * w, const char * name, int l, int n_in, int n_out, const double * x, int T, int bias) {
    char a[64], b[64];
    snprintf(a, sizeof(a), "%s.weight", name);
    snprintf(b, sizeof(b), "%s.bias", name);
    const double * m = V(w, a, l), * add_to = bias ? V(w, b, l) : NULL;
    double *       y = room((size_t) T * n_out);
    for (int t = 0; t < T; ++t) {
        for (int o = 0; o < n_out; ++o) {
            double s = add_to ? add_to[o] : 0;
            for (int i = 0; i < n_in; ++i) s += m[(size_t) o * n_in + i] * x[(size_t) t * n_in + i];
            y[(size_t) t * n_out + o] = s;
        }
    }
    return y;
}

static void normed(const double * x, double * y, int n, const double * g) {
    double p = 0;
    for (int i = 0; i < n; ++i) p += x[i] * x[i];
    p = 1 / sqrt(p / n + (double) 1e-6f);
    for (int i = 0; i < n; ++i) y[i] = x[i] * p * g[i];
}
static double * all_normed(const network * w, const char * name, int l, const double * x, int T, int d) {
    double * y = room((size_t) T * d);
    for (int t = 0; t < T; ++t) normed(x + t * d, y + t * d, d, V(w, name, l));
    return y;
}

// x += share * y, and y is done with
static void grow(double * x, double * y, size_t n, double share) {
    for (size_t i = 0; i < n; ++i) x[i] += share * y[i];
    free(y);
}

static void rotated(double * q, int t, int n) {
    for (int i = 0; i < n / 2; ++i) {
        const double g = t * pow(10000.0, -2.0 * i / n), a = q[i], b = q[n / 2 + i];
        q[i]         = a * cos(g) - b * sin(g);
        q[n / 2 + i] = a * sin(g) + b * cos(g);
    }
}

static double * swiglu(const network * w, const char * part, int l, int d, int wide, const double * x, int T, int bias) {
    char name[64];
    snprintf(name, sizeof(name), "%s.gate_proj", part);
    double * gate = lin(w, name, l, d, wide, x, T, bias);
    snprintf(name, sizeof(name), "%s.up_proj", part);
    double * up = lin(w, name, l, d, wide, x, T, bias);
    for (int i = 0; i < T * wide; ++i) gate[i] = silu(gate[i]) * up[i];
    snprintf(name, sizeof(name), "%s.down_proj", part);
    double * y = lin(w, name, l, wide, d, gate, T, bias);
    free(gate), free(up);
    return y;
}

// Attention of [Tq] places on [Tk]; the head h of the questions looks at the
// head h * hk / hq of the keys. causal: nobody looks ahead.
static double * attention(const double * q, const double * k, const double * v, int Tq, int Tk, int hq, int hk, int n, int causal) {
    double * o = room((size_t) Tq * hq * n), * e = room((size_t) Tk);
    for (int h = 0; h < hq; ++h) for (int t = 0; t < Tq; ++t) {
        const int g = h * hk / hq, end = causal ? t + 1 : Tk;
        double    top = -1e300, all = 0;
        for (int u = 0; u < end; ++u) {
            e[u] = 0;
            for (int i = 0; i < n; ++i) e[u] += q[(t * hq + h) * n + i] * k[(u * hk + g) * n + i];
            e[u] /= sqrt(n);
            top = fmax(top, e[u]);
        }
        for (int u = 0; u < end; ++u) all += e[u] = exp(e[u] - top);
        for (int u = 0; u < end; ++u) for (int i = 0; i < n; ++i) o[(t * hq + h) * n + i] += e[u] / all * v[(u * hk + g) * n + i];
    }
    free(e);
    return o;
}

// What the clip sounds like to the part that writes, [T][w_width], a new array.
static double * definition(const network * w, const float * pcm, int n, int * frames) {
    ore_mel mel;  // the spectrum has tests of its own
    ore_mel_init(&mel, 16000, 512, 400, 160, 128, 0.0f, 8000.0f, 0.97f);
    const int L = n / 160, F = ore_mel_frames(&mel, n), C = w->ch, d = w->width;
    float *   m = (float *) malloc((size_t) F * 128 * sizeof(float));
    ore_mel_compute(&mel, pcm, n, m);
    ore_mel_free(&mel);
    int      T = L, B = 128;
    double * x = room((size_t) T * B);
    for (int t = 0; t < T; ++t) for (int f = 0; f < B; ++f) x[t * B + f] = m[f * F + t];
    free(m);
    for (int step = 0; step < 3; ++step) {
        const int      To = (T + 1) / 2, Bo = B / 2, dw = step == 1 ? 2 : step == 2 ? 5 : 0;
        const double * k = V(w, "enc.pre_encode.conv.%d.weight", dw), * b = V(w, "enc.pre_encode.conv.%d.bias", dw);
        double *       y = room((size_t) To * Bo * C);
        for (int t = 0; t < To; ++t) for (int f = 0; f < Bo; ++f) for (int c = 0; c < C; ++c) {
            double s = b[c];
            for (int i = 0; i < 9; ++i) {
                const int tt = 2 * t + i / 3 - 1, ff = 2 * f + i % 3 - 1;
                if (tt < 0 || tt >= T || ff < 0 || ff >= B) continue;
                s += k[c * 9 + i] * (step ? x[(tt * B + ff) * C + c] : x[tt * B + ff]);
            }
            y[(t * Bo + f) * C + c] = s;
        }
        free(x);
        if (step) {
            x = room((size_t) To * Bo * C);
            const double * p = V(w, "enc.pre_encode.conv.%d.weight", dw + 1), * pb = V(w, "enc.pre_encode.conv.%d.bias", dw + 1);
            for (int t = 0; t < To * Bo; ++t) for (int c = 0; c < C; ++c) {
                x[t * C + c] = pb[c];
                for (int i = 0; i < C; ++i) x[t * C + c] += p[c * C + i] * y[t * C + i];
            }
            free(y);
        } else {
            x = y;
        }
        T = To, B = Bo;
        for (int i = 0; i < T * B * C; ++i) x[i] = silu(x[i]);
    }
    double * flat = room((size_t) T * B * C);
    for (int t = 0; t < T; ++t) for (int f = 0; f < B; ++f) for (int c = 0; c < C; ++c) flat[(t * C + c) * B + f] = x[(t * B + f) * C + c];
    free(x);
    x = lin(w, "enc.pre_encode.out", 0, B * C, d, flat, T, 1);
    free(flat);

    const int    H = w->heads, h = w->head, a = H * h;
    const size_t N = (size_t) T * d;
    for (int l = 0; l < w->layers; ++l) {
        double * z = all_normed(w, "enc.blocks.%d.norm_ff1.weight", l, x, T, d);
        grow(x, swiglu(w, "enc.blocks.%d.ff1", l, d, w->wide, z, T, 1), N, 0.5);
        free(z);
        z = all_normed(w, "enc.blocks.%d.norm_attn.weight", l, x, T, d);
        double * q = lin(w, "enc.blocks.%d.attn.linear_q", l, d, a, z, T, 0), * k = lin(w, "enc.blocks.%d.attn.linear_k", l, d, a, z, T, 0),
               * v = lin(w, "enc.blocks.%d.attn.linear_v", l, d, a, z, T, 0);
        for (int t = 0; t < T; ++t) for (int i = 0; i < H; ++i) {
            double * qh = q + t * a + i * h, * kh = k + t * a + i * h;
            normed(qh, qh, h, V(w, "enc.blocks.%d.attn.q_norm.weight", l));
            normed(kh, kh, h, V(w, "enc.blocks.%d.attn.k_norm.weight", l));
            rotated(qh, t, h), rotated(kh, t, h);
        }
        double * o = attention(q, k, v, T, T, H, H, h, 0);
        grow(x, lin(w, "enc.blocks.%d.attn.linear_out", l, a, d, o, T, 1), N, 1);
        free(z), free(q), free(k), free(v), free(o);
        z = all_normed(w, "enc.blocks.%d.norm_conv.weight", l, x, T, d);
        double *       g  = lin(w, "enc.blocks.%d.conv.pointwise1", l, d, 2 * d, z, T, 1), * c = room(N);
        const double * tw = V(w, "enc.blocks.%d.conv.depthwise.weight", l), * tb = V(w, "enc.blocks.%d.conv.depthwise.bias", l);
        const double * gamma = V(w, "enc.blocks.%d.conv.bn.weight", l), * beta = V(w, "enc.blocks.%d.conv.bn.bias", l);
        const double * mean = V(w, "enc.blocks.%d.conv.bn.running_mean", l), * var = V(w, "enc.blocks.%d.conv.bn.running_var", l);
        for (int t = 0; t < T; ++t) for (int i = 0; i < d; ++i) {
            double s = tb[i];
            for (int j = 0; j < w->taps; ++j) {
                const int u = t + j - w->taps / 2;
                if (u >= 0 && u < T) s += tw[i * w->taps + j] * g[u * 2 * d + i] / (1 + exp(-g[u * 2 * d + d + i]));
            }
            c[t * d + i] = silu((s - mean[i]) / sqrt(var[i] + 1e-5) * gamma[i] + beta[i]);
        }
        grow(x, lin(w, "enc.blocks.%d.conv.pointwise2", l, d, d, c, T, 1), N, 1);
        free(z), free(g), free(c);
        z = all_normed(w, "enc.blocks.%d.norm_ff2.weight", l, x, T, d);
        grow(x, swiglu(w, "enc.blocks.%d.ff2", l, d, w->wide, z, T, 1), N, 0.5);
        free(z);
    }
    double * z = all_normed(w, "enc.final_norm.weight", 0, x, T, d), * y = lin(w, "enc_dec_proj", 0, d, w->w_width, z, T, 0);
    free(x), free(z);
    *frames = T;
    return y;
}

// What each piece of a row makes likely to come next, [n][words], a new array.
// end: [n][w_width], what is compared with the pieces for it, another.
static double * next_by_definition(const network * w, const float * sound, int T, const int * pieces, int n, double ** end) {
    const int    d = w->w_width, h = w->w_head, H = w->w_heads, K = w->w_kv, a = H * h, kv = K * h;
    const size_t N = (size_t) n * d;
    double *     clip = room((size_t) T * d), * x = room(N);
    for (int i = 0; i < T * d; ++i) clip[i] = sound[i];
    for (int i = 0; i < n; ++i) memcpy(x + i * d, V(w, "dec.embed.token.weight", 0) + pieces[i] * d, (size_t) d * sizeof(double));
    for (int l = 0; l < w->writers; ++l) {
        double * z = all_normed(w, "dec.blocks.%d.norm_self.weight", l, x, n, d);
        double * q = lin(w, "dec.blocks.%d.self_attn.q", l, d, a, z, n, 0), * k = lin(w, "dec.blocks.%d.self_attn.k", l, d, kv, z, n, 0),
               * v = lin(w, "dec.blocks.%d.self_attn.v", l, d, kv, z, n, 0);
        for (int t = 0; t < n; ++t) for (int i = 0; i < H + K; ++i) {
            double * p = i < H ? q + (t * H + i) * h : k + (t * K + i - H) * h;
            normed(p, p, h, V(w, i < H ? "dec.blocks.%d.self_attn.q_norm.weight" : "dec.blocks.%d.self_attn.k_norm.weight", l));
            rotated(p, t, h);
        }
        double * o = attention(q, k, v, n, n, H, K, h, 1);
        grow(x, lin(w, "dec.blocks.%d.self_attn.out", l, a, d, o, n, 0), N, 1);
        free(z), free(q), free(k), free(v), free(o);
        z = all_normed(w, "dec.blocks.%d.norm_cross.weight", l, x, n, d);
        q = lin(w, "dec.blocks.%d.cross_attn.q", l, d, a, z, n, 0);
        k = lin(w, "dec.blocks.%d.cross_attn.k", l, d, a, clip, T, 0);
        v = lin(w, "dec.blocks.%d.cross_attn.v", l, d, a, clip, T, 0);
        for (int i = 0; i < n * H; ++i) normed(q + i * h, q + i * h, h, V(w, "dec.blocks.%d.cross_attn.q_norm.weight", l));
        for (int i = 0; i < T * H; ++i) normed(k + i * h, k + i * h, h, V(w, "dec.blocks.%d.cross_attn.k_norm.weight", l));
        o = attention(q, k, v, n, T, H, H, h, 0);
        grow(x, lin(w, "dec.blocks.%d.cross_attn.out", l, a, d, o, n, 0), N, 1);
        free(z), free(q), free(k), free(v), free(o);
        z = all_normed(w, "dec.blocks.%d.norm_ff.weight", l, x, n, d);
        grow(x, swiglu(w, "dec.blocks.%d.ffn", l, d, w->w_wide, z, n, 0), N, 1);
        free(z);
    }
    double *       z = all_normed(w, "dec.final_norm.weight", 0, x, n, d), * y = room((size_t) n * w->words);
    const double * E = V(w, "dec.embed.token.weight", 0);
    for (int t = 0; t < n; ++t) for (int p = 0; p < w->words; ++p) for (int i = 0; i < d; ++i) y[t * w->words + p] += E[p * d + i] * z[t * d + i];
    free(clip), free(x);
    *end = z;
    return y;
}

// The text a row of pieces stands for.
static void text_by_definition(const int * written, int count, char * out) {
    int    pieces[SCRIBE_MAX_PIECES], n = 0;
    size_t len = 0;
    for (int i = 0; i < count; ++i) {
        if (piece_type(written[i]) != 2 && piece_type(written[i]) != 3) pieces[n++] = written[i];
    }
    for (int i = 0; i < n; ++i) {
        char         s[16];
        const char * p = piece_text(pieces[i], s);
        if (piece_type(pieces[i]) == 6) {
            // Only the two bytes of an e with an accent, one after the other, are a letter.
            if (pieces[i] % 16 == 0 && i + 1 < n && pieces[i + 1] % 16 == 1) {
                memcpy(out + len, "\xc3\xa9", 2), len += 2, ++i;
            }
            continue;
        }
        if (strncmp(p, "\xe2\x96\x81", 3) == 0) {
            if (len && out[len - 1] != ' ') out[len++] = ' ';
            p += 3;
        }
        memcpy(out + len, p, strlen(p));
        len += strlen(p);
    }
    while (len && out[len - 1] == ' ') --len;
    out[len] = 0;
}

// ---- the checks -------------------------------------------------------------------------

static float * make_clip(int n) {
    float * p = (float *) malloc((size_t) n * sizeof(float));
    double  a = 0;
    rng       = 0x3ade68b1u;  // the same length is the same clip
    for (int i = 0; i < n; ++i) {
        a += 2 * M_PI * (200 + 150 * sin(i / 2300.0)) / 16000.0;
        p[i] = (float) ((0.2 * sin(a) + 0.1 * sin(3 * a)) * (0.5 + 0.5 * sin(i / 900.0)) + 0.01 * rnd_f());
    }
    return p;
}

// The largest difference, against the spread of the values.
static double distance(const float * a, const double * b, size_t n) {
    double worst = 0, sum = 0;
    for (size_t i = 0; i < n; ++i) {
        if (a[i] != a[i]) return INFINITY;
        worst = fmax(worst, fabs(a[i] - b[i]));
        sum += b[i] * b[i];
    }
    return worst / sqrt(sum / (double) n);
}

static int stop_at, times_asked;
static int stop_now(void * user) {
    (void) user;
    return times_asked++ == stop_at;
}

static ore_scribe_model * open_network(const char * path, const network * w, const char * what) {
    size_t       header;
    bytes        file = serialize(w, &header);
    const char * err  = NULL;
    CHECK(write_file(path, file.p, file.n), "cannot write %s", path);
    free(file.p);
    ore_scribe_model * m = ore_scribe_model_open(path, &err);
    CHECK(m != NULL, "%s: a sound file does not open: %s", what, err ? err : "?");
    if (!m) exit(1);
    return m;
}

enum { CLIP = 21440 };

// A made-up network hardly ever says that it is done. The last new piece it
// writes for a clip becomes the one that says so. 0 when it wrote no word before.
static int make_it_end(const char * path, network * w) {
    ore_scribe_model * m    = open_network(path, w, "a first look");
    ore_scribe *       s    = ore_scribe_open_kernels(m, 1, NULL);
    float *            clip = make_clip(CLIP);
    if (ore_scribe_run(s, clip, CLIP, "en") != ORE_OK) {
        fprintf(stderr, "a first look fails\n");
        exit(1);
    }
    const int from = m->n_prompt + 1;
    int       ended = 0;
    for (int i = from + s->timings.pieces - 1; i > from && !ended; --i) {
        int before = 0, words = 0;
        for (int k = 0; k < i; ++k) before |= s->pieces[k] == s->pieces[i];
        for (int k = from; k < i; ++k) words |= piece_type(s->pieces[k]) == 1;
        if (before || !words) continue;
        w->end = s->pieces[i];
        ended  = 1;
    }
    free(clip);
    ore_scribe_close(s);
    ore_scribe_model_close(m);
    return ended;
}

static network * make_writing_network(const char * path, uint32_t type, int other, int layers) {
    for (int tries = 0; tries <= 20; ++tries) {
        network * w = make_network(type, other, layers);
        if (make_it_end(path, w)) return w;
        free_network(w);
        rng += (uint32_t) tries + 1;  // make_clip resets the generator each time
    }
    fprintf(stderr, "could not make a network that writes words\n");
    exit(1);
}

// Whatever is expected, the reading is the same to the last bit; what is
// expected rightly takes few rounds.
static void check_guesses(const network * w, ore_scribe * s, const float * clip, int n, const char * what) {
    const int from = s->m->n_prompt + 1, count = s->timings.pieces, words = s->m->n_words;
    int       pieces[SCRIBE_MAX_PIECES];
    char      text[4096];
    float *   scores = (float *) malloc((size_t) words * sizeof(float));
    memcpy(pieces, s->pieces, sizeof(pieces));
    memcpy(scores, s->last_scores, (size_t) words * sizeof(float));
    snprintf(text, sizeof(text), "%s", ore_scribe_text(s));
    CHECK(s->timings.rounds == count + 1, "%s: %d pieces in %d rounds with nothing expected", what, count, s->timings.rounds);
    enum { RIGHT, NEARLY, WRONG, TOO_LONG, AS_TEXT, OTHER_TEXT, KINDS };
    for (int kind = 0; kind < KINDS; ++kind) {
        if (kind == AS_TEXT) ore_scribe_expect(s, text);
        if (kind == OTHER_TEXT) ore_scribe_expect(s, "  a \xc3\xa9\t~\xff bcad ab\xe2\x82");
        for (int i = 0; i < SCRIBE_MAX_PIECES && kind < AS_TEXT; ++i) {
            const int at = kind == NEARLY ? i - i / 7 + i / 11 : i;  // some twice, some left out
            const int id = from + at < SCRIBE_MAX_PIECES && at < count ? pieces[from + at] : w->end;
            s->guess[i]  = kind == WRONG || (kind == NEARLY && i % 5 == 4) ? (int) (rnd_u32() % (uint32_t) words) : id;
            s->n_guess   = kind == TOO_LONG ? SCRIBE_MAX_PIECES : count;
        }
        CHECK(ore_scribe_run(s, clip, n, "en") == ORE_OK && s->n_guess == 0, "%s: a reading that expects %d fails", what, kind);
        CHECK(s->timings.pieces == count && memcmp(pieces, s->pieces, (size_t) (from + count) * sizeof(int)) == 0 &&
                  strcmp(text, ore_scribe_text(s)) == 0,
              "%s: expecting %d changes the words", what, kind);
        CHECK(memcmp(scores, s->last_scores, (size_t) words * sizeof(float)) == 0, "%s: expecting %d gives other scores", what, kind);
        // The first round has the prompt too, and each says one more than it was told.
        const int batch = (s->timings.graphics && ore_scribe_uses_gpu(s)) ? SCRIBE_GPU_AT_ONCE : SCRIBE_AT_ONCE;
        const int least = 1 + ORE_MAX(0, count + 1 - (batch - from + 1) + batch - 1) / batch;
        CHECK(s->timings.rounds <= count + 1 && (kind != RIGHT || s->timings.rounds == least),
              "%s: expecting %d, %d pieces take %d rounds", what, kind, count, s->timings.rounds);
    }
    free(scores);
}

// The clean style is another piece in the prompt and nothing else: what is written after it is the likeliest by the
// definition too, a guess changes nothing, and the next reading without it is the one from before.
static void check_clean(const network * w, ore_scribe * s, const float * clip, int n, const char * what) {
    const ore_scribe_model * m = s->m;
    int                      before[SCRIBE_MAX_PIECES];
    CHECK(ore_scribe_run(s, clip, n, "en") == ORE_OK, "%s: a reading fails", what);
    const int was = m->n_prompt + 1 + s->timings.pieces;
    memcpy(before, s->pieces, sizeof(before));
    CHECK(ore_scribe_model_writes_clean(m), "%s: the file has two styles", what);
    ore_scribe_set_clean(s, 1);
    CHECK(ore_scribe_run(s, clip, n, "en") == ORE_OK, "%s: a clean reading fails", what);
    const int took = m->n_prompt + 1 + s->timings.pieces;
    CHECK(s->pieces[0] == 9 && s->pieces[3] == 5 && s->pieces[4] == 8 && s->pieces[5] == 10, "%s: another clean beginning", what);
    double * end = NULL, * next = next_by_definition(w, s->sound, s->frames, s->pieces, took, &end);
    for (int i = 5; i + 1 < took; ++i) {
        const double * p   = next + i * w->words;
        double         top = -1e300, spread = 0;
        for (int q = 0; q < w->words; ++q) top = fmax(top, p[q]), spread += p[q] * p[q];
        CHECK(p[s->pieces[i + 1]] > top - 0.3 * sqrt(spread / w->words), "%s: clean piece %d is not the likeliest", what, i - 5);
    }
    free(next), free(end);
    char * text = strdup(ore_scribe_text(s));
    ore_scribe_expect(s, text);
    CHECK(ore_scribe_run(s, clip, n, "en") == ORE_OK && !strcmp(text, ore_scribe_text(s)), "%s: a guess changes a clean text", what);
    free(text);
    ore_scribe_set_clean(s, 0);
    CHECK(ore_scribe_run(s, clip, n, "en") == ORE_OK && was == m->n_prompt + 1 + s->timings.pieces &&
              memcmp(before, s->pieces, (size_t) was * sizeof(int)) == 0, "%s: the clean style stays", what);
}

// The natural logarithm of how likely `piece` is behind `n` pieces, by the definition.
static double chance_by_definition(const network * w, const ore_scribe * s, const int * pieces, int n, int piece) {
    double *       end = NULL, * next = next_by_definition(w, s->sound, s->frames, pieces, n, &end);
    const double * p   = next + (n - 1) * w->words;
    double         sum = 0;
    for (int q = 0; q < w->words; ++q) sum += exp(p[q]);
    const double chance = p[piece] - log(sum);
    free(next), free(end);
    return chance;
}

// Judged with a vocabulary of a few letters. Every chance is that of the way that was written down for it, by the
// definition, and no worse than the way the word came in. Neither other sentences nor judging before change anything.
static void check_judge(const network * w, ore_scribe * s, const float * clip, int n, double near_to, const char * what) {
    static const char * const letters[] = { "\xe2\x96\x81", "a", "b", "c", "\xe2\x96\x81" "a", "\xe2\x96\x81" "ab", ",", "A", "\xe2\x96\x81" "A", "." };
    enum { FIRST = 20, LETTERS = sizeof(letters) / sizeof(*letters), WORDS = 4 };
    const ore_scribe_model * m = s->m;
    ore_scribe_model         few = *m;
    few.piece      = (const char **) calloc((size_t) m->n_words, sizeof(*few.piece));
    few.piece_len  = (uint32_t *) calloc((size_t) m->n_words, sizeof(uint32_t));
    few.piece_kind = (uint32_t *) calloc((size_t) m->n_words, sizeof(uint32_t));
    for (int i = 0; i < m->n_words; ++i) {
        const int own     = i >= FIRST && i < FIRST + LETTERS;
        few.piece[i]      = own ? letters[i - FIRST] : "<|x|>";
        few.piece_len[i]  = (uint32_t) strlen(few.piece[i]);
        few.piece_kind[i] = own ? PIECE_LETTERS : PIECE_CONTROL;
    }
    CHECK(make_places(&few), "%s: no table of pieces", what);
    CHECK(ore_scribe_run(s, clip, n, "en") == ORE_OK, "%s: a reading fails", what);
    char * text = strdup(ore_scribe_text(s));
    s->m        = &few;

    float              told[WORDS] = { 0 }, again[WORDS] = { 0 }, other[2], one[1];
    char               written[64] = "", room[8];
    ore_scribe_opinion a = { "ab Ab, xa cab.", told, WORDS, written, sizeof(written), 0, 0 };
    CHECK(ore_scribe_judge(s, "en", &a, 1) == ORE_OK && a.n_words == WORDS, "%s: %d opinions", what, a.n_words);
    CHECK(strcmp(ore_scribe_text(s), text) == 0, "%s: judging changes the words of the reading", what);
    CHECK(s->timings.judge_rounds > 0 && s->timings.judge_ms >= 0, "%s: no time was taken", what);
    CHECK(told[2] == -99.0f, "%s: a letter without a piece is %.3f", what, told[2]);
    // Along the way that it wrote.
    int    line[64], at = m->n_prompt + 1, k = 0;
    double ahead = 0;  // of a mark before the word
    memcpy(line, s->pieces, (size_t) at * sizeof(int));
    for (char * word = strtok(written, " "); word; word = strtok(NULL, " "), ++k) {
        const size_t len  = strlen(word);
        const char   mark = len && strchr(",.", word[len - 1]) ? word[len - 1] : 0;
        if (mark) word[len - 1] = 0;
        if (k == 2 && *word) ++k;  // the word that can't be written
        int pieces[8];
        const int count = *word ? split_text(&few, word, pieces, 8) : 0;
        double    sum   = ahead;
        for (int i = 0; i < count; ++i) {
            sum += chance_by_definition(w, s, line, at, pieces[i]);
            line[at++] = pieces[i];
        }
        if (count) CHECK(fabs(sum - told[k]) < near_to * (count + 1), "%s: word %d is %.5f, the definition's %.5f", what, k, told[k], sum);
        ahead = 0;
        if (mark) {
            ahead = chance_by_definition(w, s, line, at, FIRST + (mark == ',' ? 6 : 9));
            line[at++] = FIRST + (mark == ',' ? 6 : 9);
        }
    }
    CHECK(k == WORDS, "%s: %d words are written", what, k);
    const double end = ahead + chance_by_definition(w, s, line, at, w->end);
    CHECK(a.end > end - 2 * near_to && a.end <= 1e-4f, "%s: the end is %.5f, the definition's %.5f", what, a.end, end);

    ore_scribe_opinion three[3] = { { "cab ab", other, 2, NULL, 0, 0, 0 }, { "ab Ab, xa cab.", again, WORDS, room, sizeof(room), 0, 0 }, { "", one, 1, NULL, 0, 0, 0 } };
    CHECK(ore_scribe_judge(s, "en", three, 3) == ORE_OK && three[0].n_words == 2 && three[1].n_words == WORDS && three[2].n_words == 0,
          "%s: three sentences at once", what);
    for (int i = 0; i < WORDS; ++i) CHECK(fabsf(told[i] - again[i]) < 1e-3f, "%s: opinion %d changes in company: %.5f, %.5f", what, i, told[i], again[i]);
    CHECK(fabsf(a.end - three[1].end) < 1e-3f && strlen(room) < sizeof(room), "%s: another end or too long a text", what);
    ore_scribe_opinion full = { "ab ab ab", other, 2, NULL, 0, 0, 0 };
    CHECK(ore_scribe_judge(s, "en", &full, 1) == ORE_OK && full.n_words == -1, "%s: more words than there is room for", what);
    CHECK(ore_scribe_judge(s, "xx", three, 1) == ORE_ERR_INVALID && ore_scribe_judge(s, "en", three, -1) == ORE_ERR_INVALID &&
              ore_scribe_judge(NULL, "en", three, 1) == ORE_ERR_INVALID, "%s: judges in an unknown language", what);
    s->m = m;
    CHECK(ore_scribe_run(s, clip, n, "en") == ORE_OK && strcmp(ore_scribe_text(s), text) == 0, "%s: the next reading differs", what);
    free(text), free((void *) few.piece), free(few.piece_len), free(few.piece_kind), free(few.places);
}

static void check_network(const char * path, uint32_t type, int other, const char * what) {
    network *          w = make_writing_network(path, type, other, 2);
    ore_scribe_model * m = open_network(path, w, what);
    ore_scribe_model_read_ahead(m);

    // Quantized products round their input too, so those only come near.
    const int exact = type == ORE_T_F32, lengths[] = { 320, 2720, 9120, CLIP };
    size_t    wrote = 0;
    int       ended = 0;
    for (int c = 0; c < 4; ++c) {
        const int n     = lengths[c];
        float *   clip  = make_clip(n), * first = NULL;
        int       T     = 0, pieces[SCRIBE_MAX_PIECES], count = 0;
        double *  want  = definition(w, clip, n, &T);
        for (int k = 0; k < TABLES; ++k) {
            for (int threads = 1; threads <= 3; threads += 2) {
                ore_scribe * s = ore_scribe_open_kernels(m, threads, tables[k]);
                if (!s) continue;
                CHECK(ore_scribe_run(s, clip, n, "en") == ORE_OK, "%s, %s: a reading fails", what, tables[k]);
                const size_t  N     = (size_t) T * (size_t) w->w_width;
                const float * sound = s->sound;
                const int     took  = m->n_prompt + 1 + s->timings.pieces;
                if (!first) {
                    const double off = distance(sound, want, N);
                    CHECK(off < (exact ? 1e-4 : 0.15), "%s, %s, %d samples: %.5f from the definition", what, tables[k], n, off);
                    CHECK(s->pieces[0] == 9 && s->pieces[4] == 6 && s->pieces[5] == 10, "%s: another beginning", what);
                    // The definition reads the pieces this engine wrote: each must be the
                    // likeliest there, or as good as that. The table of pieces always has 8 bits.
                    double *     end = NULL, * next = next_by_definition(w, sound, T, s->pieces, took, &end);
                    const int    d   = w->w_width, row = s->timings.rounds == 1 ? m->n_prompt : 0;
                    const double like = exact ? 1e-4 : 0.15, near_to = exact ? 0.05 : 0.15;
                    const double last = distance(s->buf[SB_WORD].p + (SCRIBE_AT_ONCE + row) * d, end + (took - 1) * d, (size_t) d);
                    CHECK(last < like, "%s, %d samples: the last step is %.5f from the definition", what, n, last);
                    const double score = distance(s->last_scores, next + (took - 1) * w->words, (size_t) w->words);
                    CHECK(score < near_to, "%s, %d samples: the last scores are %.5f from the definition", what, n, score);
                    for (int i = 5; i < took; ++i) {
                        const double * p   = next + i * w->words;
                        double         top = -1e300, spread = 0;
                        for (int q = 0; q < w->words; ++q) top = fmax(top, p[q]), spread += p[q] * p[q];
                        spread         = sqrt(spread / w->words);
                        const int full = i + 1 == took && s->last_scores[w->end] < top - near_to * spread;
                        const int then = i + 1 < took ? s->pieces[i + 1] : w->end;
                        CHECK(full || p[then] > top - 2 * near_to * spread, "%s, %d samples: piece %d is not the likeliest", what, n, i - 5);
                        if (i + 1 == took) ended += !full;
                    }
                    free(next), free(end);
                    char text[4096];
                    int  last_top = 0;
                    for (int i = 1; i < w->words; ++i) last_top = s->last_scores[i] > s->last_scores[last_top] ? i : last_top;
                    text_by_definition(s->pieces + 6, last_top == w->end ? took - 6 : 0, text);
                    CHECK(strcmp(text, ore_scribe_text(s)) == 0, "%s, %d samples: \"%s\", and its pieces give \"%s\"", what, n, ore_scribe_text(s), text);
                    wrote += strlen(ore_scribe_text(s));
                    first = (float *) malloc(N * sizeof(float));
                    memcpy(first, sound, N * sizeof(float));
                    memcpy(pieces, s->pieces, sizeof(pieces));
                    count = took;
                } else if (strcmp(tables[k], "sse") != 0) {
                    CHECK(memcmp(first, sound, N * sizeof(float)) == 0, "%s: %s with %d threads gives other bits", what, tables[k], threads);
                    CHECK(count == took && memcmp(pieces, s->pieces, (size_t) took * sizeof(int)) == 0,
                          "%s: %s with %d threads writes other pieces", what, tables[k], threads);
                } else {
                    CHECK(distance(sound, want, N) < (exact ? 1e-4 : 0.15), "%s: %s is far from the definition", what, tables[k]);
                }
                if (threads == 3 && c % 2) check_guesses(w, s, clip, n, what);
                if (threads == 3 && k == 0) check_clean(w, s, clip, n, what), check_judge(w, s, clip, n, exact ? 1e-3 : 0.3, what);
                ore_scribe_close(s);
            }
        }
#if ORE_SCRIBE_METAL
        ore_scribe * s = ore_scribe_open(m, 2);
        if (ore_scribe_uses_gpu(s)) {
            ++on_graphics;
            const size_t N = (size_t) T * (size_t) w->w_width;
            if (ore_scribe_run(s, clip, n, "en") != ORE_OK || !s->timings.graphics) {
                fprintf(stderr, "%s: the graphics processor fails or falls back\n", what);
                exit(1);
            }
            const double off = distance(s->sound, want, N);
            CHECK(off < 0.02, "%s, Metal, %d samples: %.5f from the definition", what, n, off);
            float * once = (float *) malloc(N * sizeof(float));
            memcpy(once, s->sound, N * sizeof(float));
            CHECK(ore_scribe_run(s, clip, n, "en") == ORE_OK && s->timings.graphics &&
                      memcmp(once, s->sound, N * sizeof(float)) == 0,
                  "%s: a second reading on the graphics processor differs", what);
            free(once);
            CHECK(copied_pages(ore_gguf_base(m->g), ore_gguf_file_bytes(m->g)) == 0,
                  "%s: the graphics processor made its own copy of the model file", what);
            if (c % 2) check_guesses(w, s, clip, n, what);
            check_judge(w, s, clip, n, exact ? 1e-2 : 0.3, what);
            CHECK(s->timings.graphics, "%s: judging fell back to the processor", what);
            ore_scribe_set_gpu_enabled(s, 0);
            CHECK(!ore_scribe_uses_gpu(s) && ore_scribe_run(s, clip, n, "en") == ORE_OK &&
                      !s->timings.graphics && memcmp(first, s->sound, N * sizeof(float)) == 0,
                  "%s: turned off, the graphics processor is still used", what);
        }
        ore_scribe_close(s);
#endif
        free(first);
        free(want);
        free(clip);
    }
    CHECK(wrote > 0 && ended > 0, "%s: the made-up network hardly writes (%d letters, %d ends)", what, (int) wrote, ended);
    ore_scribe_model_close(m);
    free_network(w);
}

// Three-bit rows as every table unpacks them, and the table of pieces.
static void check_unpacking(void) {
    enum { BLOCKS = 7 };
    uint8_t in[BLOCKS * 110 + 1], want[BLOCKS * 272], got[BLOCKS * 272 + 1];
    for (int round = 0; round < 50; ++round) {
        for (size_t i = 0; i < sizeof(in); ++i) in[i] = (uint8_t) rnd_u32();
        for (int b = 0; b < BLOCKS; ++b) {
            const uint16_t d = ore_f32_to_f16(0.01f * rnd_f());
            memcpy(in + 1 + b * 110 + 108, &d, 2);
        }
        ore_kernels_generic.q3k_to_q80(in + 1, BLOCKS, want);
        double v[256];
        int    wrong = 0;
        for (int i = 0; i < BLOCKS * 256; ++i) {
            if (i % 256 == 0) q3k_values(in + 1 + i / 256 * 110, v);
            const uint8_t * p = want + i / 32 * 34;
            wrong += (double) ore_f16_to_f32(ore_rd16(p)) * (int8_t) p[2 + i % 32] != v[i % 256];
        }
        CHECK(wrong == 0, "%d weights are unpacked wrong", wrong);
        for (int k = 0; k < TABLES; ++k) {
            const ore_kernels * t = ore_kernels_named(tables[k]);
            if (!t) continue;
            got[sizeof(want)] = 0x5a;
            t->q3k_to_q80(in + 1, BLOCKS, got);
            CHECK(memcmp(want, got, sizeof(want)) == 0 && got[sizeof(want)] == 0x5a, "%s unpacks other weights", tables[k]);
        }
    }
}

// A network that repeats itself and never says that it is done, as one can in a
// pause full of other people's voices. Nobody says sixteen pieces a second, so
// the reading ends there and none of it is kept, whatever was expected.
static void check_without_an_end(const char * path) {
    network *          w    = make_network(ORE_T_Q3_K, 0, 2);
    float *            clip = make_clip(CLIP);
    ore_scribe_model * m    = open_network(path, w, "without an end");
    m->end = m->n_words;  // unreachable on either processor, whatever the scores
    ore_scribe *       s    = ore_scribe_open(m, 1);
    for (int expects = 0; expects < 2; ++expects) {
        s->n_guess = expects ? SCRIBE_MAX_PIECES : 0;
        for (int i = 0; i < s->n_guess; ++i) s->guess[i] = s->pieces[m->n_prompt + 1 + i % s->timings.pieces];
        CHECK(ore_scribe_run(s, clip, CLIP, "en") == ORE_OK && !*ore_scribe_text(s), "without an end: a reading fails or keeps its words");
        CHECK(ore_scribe_hit_limit(s), "cap forgotten (expected text=%d)", expects);
        const int count = s->timings.pieces;
        CHECK(count > 16 && count <= 33 + CLIP / 1000, "without an end: it stops after %d pieces", count);
        if (!count) break;
    }
    CHECK(ore_scribe_run(s, clip, 1, "en") == ORE_OK && !ore_scribe_hit_limit(s),
          "a short silence inherited the last cap");
    ore_scribe_close(s);
    ore_scribe_model_close(m);
    free_network(w);
    free(clip);
}

// A text as the pieces of a small vocabulary, joined in the order of their numbers.
static void check_splitting(void) {
    static const char * const all[] = { "<unk>", "<0xE2>", "<0x82>", "<0xAC>", "\xe2\x96\x81", "t", "h", "e", "a", "n", "th",
                                        "\xe2\x96\x81th", "he", "\xe2\x96\x81the", "an", "\xe2\x96\x81" "a", "\xe2\x96\x81" "an", "<|x|>", "the" };
    enum { N = sizeof(all) / sizeof(*all) };
    uint32_t         len[N], kind[N];
    ore_scribe_model m = { 0 };
    for (int i = 0; i < N; ++i) {
        len[i]  = (uint32_t) strlen(all[i]);
        kind[i] = i == 0 ? PIECE_UNKNOWN : i < 4 ? PIECE_BYTE : i == 17 ? PIECE_CONTROL : PIECE_LETTERS;
    }
    m.n_words = N, m.piece = (const char **) all, m.piece_len = len, m.piece_kind = kind;
    CHECK(make_places(&m), "no table of pieces");
    static const struct {
        const char * text;
        int          n, pieces[8];
    } cases[] = { { "the", 1, { 13 } },         { " an\n the ", 2, { 16, 13 } }, { "then he", 4, { 13, 9, 4, 12 } },
                  { "", 0, { 0 } },             { " \t", 0, { 0 } },            { "a\xe2\x82\xac", 4, { 15, 1, 2, 3 } },
                  { "the xan", 2, { 13, 4 } },  { "\xe2\x82", 3, { 4, 1, 2 } }, { "\xe2\x96\x81the", 2, { 4, 13 } } };
    for (size_t c = 0; c < sizeof(cases) / sizeof(*cases); ++c) {
        int       got[8];
        const int n = split_text(&m, cases[c].text, got, 8);
        CHECK(n == cases[c].n && memcmp(got, cases[c].pieces, (size_t) n * sizeof(int)) == 0, "text %d is split into %d other pieces", (int) c, n);
    }
    int one;
    CHECK(split_text(&m, "the an", &one, 1) == 1 && one == 13, "more pieces than there is room for");
    char * large = (char *) malloc(100001);
    memset(large, 'a', 100000);
    large[100000] = 0;
    int many[SCRIBE_MAX_PIECES];
    CHECK(split_text(&m, large, many, SCRIBE_MAX_PIECES) == SCRIBE_MAX_PIECES, "a text far too long");
    free(large);
    free(m.places);
}

// What a reading may be handed and must take calmly.
static void check_arguments(const char * path, const network * w) {
    const char * err = "x";
    CHECK(ore_scribe_model_open(NULL, &err) == NULL && err, "no path opens");
    CHECK(ore_scribe_model_open("/nowhere/at/all.gguf", &err) == NULL && err, "a missing file opens");
    CHECK(ore_scribe_open(NULL, 1) == NULL, "no model opens");
    ore_scribe_model * m = open_network(path, w, "arguments");
    CHECK(ore_gguf_open(path, NULL) == NULL, "the recognizer opens a file it can't read");
    CHECK(ore_scribe_model_knows(m, "en") && ore_scribe_model_knows(m, "fr") && !ore_scribe_model_knows(m, "ru") &&
              !ore_scribe_model_knows(m, "e") && !ore_scribe_model_knows(m, "") && !ore_scribe_model_knows(m, NULL) &&
              !ore_scribe_model_knows(NULL, "en"),
          "it says it knows other languages than it does");
    ore_scribe * s        = ore_scribe_open(m, 2);
    float        few[319] = { 0 };
    CHECK(ore_scribe_run(NULL, few, 1, "en") == ORE_ERR_INVALID && ore_scribe_run(s, NULL, 5, "en") == ORE_ERR_INVALID &&
              ore_scribe_run(s, few, -1, "en") == ORE_ERR_INVALID && ore_scribe_run(s, few, 35 * 16000 + 1, "en") == ORE_ERR_INVALID &&
              ore_scribe_run(s, few, 319, "ru") == ORE_ERR_INVALID,
          "nonsense is not refused");
    CHECK(ore_scribe_run(s, NULL, 0, "en") == ORE_OK && !*ore_scribe_text(s), "nothing to read");
    CHECK(ore_scribe_run(s, few, 319, "en") == ORE_OK && !*ore_scribe_text(s), "too short to read");
    float * odd = (float *) calloc(16000, sizeof(float));
    CHECK(ore_scribe_run(s, odd, 16000, NULL) == ORE_OK && s->pieces[5] == 2, "silence, in no language");
    CHECK(ore_scribe_run(s, odd, 16000, "fr") == ORE_OK && s->pieces[5] == 11, "silence, in French");
    CHECK(s->timings.rounds > 0 && ore_scribe_run(s, NULL, 1, "en") == ORE_ERR_INVALID &&
              !*ore_scribe_text(s) && !s->timings.rounds && !s->timings.graphics && !s->last_scores && !s->sound,
          "an invalid reading kept the last result");
    for (int i = 0; i < 16000; ++i) odd[i] = i % 3 ? 1e30f : -1e30f;
    CHECK(ore_scribe_run(s, odd, 16000, "en") == ORE_OK, "huge samples");
    for (int i = 0; i < 16000; ++i) odd[i] = NAN;
    CHECK(ore_scribe_run(s, odd, 16000, "en") == ORE_OK && !*ore_scribe_text(s), "samples that are no numbers");
    free(odd);
    CHECK(!*ore_scribe_text(NULL) && !ore_scribe_uses_gpu(NULL), "NULL");
    ore_scribe_expect(NULL, "a");
    ore_scribe_expect(s, "a");
    ore_scribe_expect(s, NULL);
    CHECK(s->n_guess == 0, "what is expected can't be taken back");
    ore_scribe_trim(NULL);
    ore_scribe_close(NULL);
    ore_scribe_model_close(NULL);
    ore_scribe_close(s);
    ore_scribe_model_close(m);
}

#if ORE_SCRIBE_METAL
typedef struct {
    ore_scribe *  s;
    const float * clip;
    ore_status    status;
} peer_reading;

static void * read_peer(void * arg) {
    peer_reading * peer = arg;
    peer->status = ore_scribe_run(peer->s, peer->clip, CLIP, "en");
    return NULL;
}

// A chip that gives no answer in time: the processor reads, another session keeps
// the chip, and after three such readings in a row this one leaves it alone.
static void check_no_answer(const char * path, const network * w) {
    ore_scribe_model * m    = open_network(path, w, "no answer");
    ore_scribe *       s    = ore_scribe_open(m, 1), * cpu = ore_scribe_open_kernels(m, 1, NULL);
    float *            clip = make_clip(CLIP);
    CHECK(ore_scribe_run(cpu, clip, CLIP, "en") == ORE_OK && *ore_scribe_text(cpu), "no answer: the processor fails");
    if (ore_scribe_uses_gpu(s)) {
        // Expire only the decoder. The encoder succeeded and a style
        // change may still request another decode of exactly those frames.
        ore_scribe * late = ore_scribe_open(m, 1);
        CHECK(ore_scribe_encode(late, clip, CLIP) == ORE_OK && ore_scribe_metal_can_dec(late->metal),
              "decoder timeout needs a Metal encode");
        if (ore_scribe_metal_can_dec(late->metal)) {
            const size_t size = (size_t) late->frames * (size_t) w->w_width * sizeof(float);
            float * saved = malloc(size);
            memcpy(saved, late->sound, size);
            late->patience_ms = -1e6;
            CHECK(ore_scribe_decode(late, "en") == ORE_OK && !ore_scribe_uses_gpu(late),
                  "decoder timeout must fall back");
            CHECK(late->sound == late->buf[SB_SOUND].p && late->sound && !memcmp(saved, late->sound, size),
                  "CPU decoder lost the encoded frames");
            char * first = strdup(ore_scribe_text(late));
            CHECK(*first && ore_scribe_decode(late, "en") == ORE_OK && !strcmp(first, ore_scribe_text(late)),
                  "second decode after timeout");
            free(first);
            free(saved);
        }
        ore_scribe_close(late);
        const double patience = s->patience_ms;
        const struct { int in_time, failures; } readings[] = { { 0, 1 }, { 1, 0 }, { 0, 1 }, { 0, 2 }, { 0, 3 }, { 1, 3 } };
        for (int i = 0; i < 6; ++i) {
            const int    graphics = readings[i].in_time && readings[i].failures == 0;
            peer_reading peer     = { ore_scribe_open(m, 1), clip, ORE_ERR_INVALID };
            pthread_t    thread;
            if (pthread_create(&thread, NULL, read_peer, &peer) != 0) exit(1);
            s->patience_ms = readings[i].in_time ? patience : -1e6;
            CHECK(ore_scribe_run(s, clip, CLIP, "en") == ORE_OK && s->timings.graphics == graphics &&
                      s->metal_failures == readings[i].failures && ore_scribe_uses_gpu(s) == graphics,
                  "no answer, reading %d: graphics %d, %d failures", i, s->timings.graphics, s->metal_failures);
            CHECK(graphics || (s->frames == cpu->frames && !strcmp(ore_scribe_text(s), ore_scribe_text(cpu)) &&
                               !memcmp(s->sound, cpu->sound, (size_t) s->frames * (size_t) w->w_width * sizeof(float))),
                  "no answer, reading %d: not what the processor hears", i);
            ore_scribe_trim(s);
            if (pthread_join(thread, NULL) != 0) exit(1);
            CHECK(peer.status == ORE_OK && peer.s->timings.graphics, "no answer, reading %d: another session lost the chip", i);
            ore_scribe_close(peer.s);
        }
    }
    ore_scribe_close(s);
    ore_scribe_close(cpu);
    ore_scribe_model_close(m);  // some of what was sent may still read its file
    free(clip);
}

// Look-ahead no longer yields the chip. With or without a stop callback it
// must still write the same words and let a cancellation through mid-encode.
static void check_lets_pass(const char * path, const network * w) {
    ore_scribe_model * m    = open_network(path, w, "lets pass");
    float *            clip = make_clip(CLIP);
    ore_scribe *       s    = ore_scribe_open(m, 2);
    if (ore_scribe_uses_gpu(s)) {
        CHECK(ore_scribe_run(s, clip, CLIP, "en") == ORE_OK, "lets pass: a reading fails");
        char whole[4096];
        snprintf(whole, sizeof(whole), "%s", ore_scribe_text(s));
        stop_at = -1;
        for (int parts = 0; parts < 2; ++parts) {
            ore_scribe_set_abort(s, parts ? stop_now : NULL, NULL);
            CHECK(ore_scribe_encode(s, clip, CLIP) == ORE_OK && s->timings.graphics, "lets pass %d: encode", parts);
            CHECK(ore_scribe_decode(s, "en") == ORE_OK && !strcmp(whole, ore_scribe_text(s)), "lets pass %d: other words", parts);
        }
        times_asked = 0;
        stop_at     = 1;
        CHECK(ore_scribe_encode(s, clip, CLIP) == ORE_ERR_ABORTED, "lets pass: nobody can stop it while it waits");
    }
    ore_scribe_close(s);
    free(clip);
    ore_scribe_model_close(m);
}
#endif

// Stopped at every place it asks, on both processors where there are two.
static void check_stops(const char * path, const network * w) {
    ore_scribe_model * m    = open_network(path, w, "stops");
    float *            clip = make_clip(CLIP);
    ore_scribe *       s    = ore_scribe_open(m, 2);
    for (int gpu = ore_scribe_uses_gpu(s); gpu >= 0; --gpu) {
        ore_scribe_set_gpu_enabled(s, gpu);
        ore_scribe_set_abort(s, NULL, NULL);
        CHECK(ore_scribe_run(s, clip, CLIP, "en") == ORE_OK && s->timings.graphics == gpu, "a reading fails or falls back");
        char whole[4096];
        snprintf(whole, sizeof(whole), "%s", ore_scribe_text(s));
        CHECK(gpu || *whole, "a reading writes nothing");
        const int pieces = s->timings.pieces;
        ore_scribe_set_abort(s, stop_now, NULL);
        int places = 0;
        for (stop_at = 0;; ++stop_at) {
            times_asked           = 0;
            const ore_status done = ore_scribe_run(s, clip, CLIP, "en");
            if (done == ORE_OK) break;
            ++places;
            CHECK(done == ORE_ERR_ABORTED && !*ore_scribe_text(s), "stopped at %d: status %d or some text", stop_at, done);
        }
        CHECK(s->timings.graphics == gpu, "stops: wrong processor");
        CHECK(places >= 1 + (gpu ? (w->layers + 3) / 4 : w->layers) + pieces,
              "a reading of %d pieces asks only %d times whether to stop", pieces, places);
        CHECK(strcmp(whole, ore_scribe_text(s)) == 0, "other words after readings that were stopped");
        float              chances[3];
        ore_scribe_opinion o = { "pa va bb", chances, 3, NULL, 0, 0, 0 };
        for (stop_at = 0;; ++stop_at) {
            times_asked           = 0;
            const ore_status done = ore_scribe_judge(s, "en", &o, 1);
            if (done == ORE_OK) break;
            CHECK(done == ORE_ERR_ABORTED && stop_at < 200, "judging stopped at %d: status %d", stop_at, done);
        }
        CHECK(stop_at > 0 && o.n_words == 3, "judging never asks whether to stop");
        CHECK(ore_scribe_run(s, NULL, 1, "en") == ORE_ERR_INVALID && !*ore_scribe_text(s) &&
                  !s->timings.pieces && !s->timings.rounds && !s->timings.graphics,
              "invalid input kept the previous words or timings");
    }
    ore_scribe_close(s);
    free(clip);
    ore_scribe_model_close(m);
}

// Every allocation refused once: an error, and the next reading is whole.
static void check_memory(const char * path, const network * w) {
    ore_scribe_model_close(open_network(path, w, "memory"));
    float * clip = make_clip(CLIP);
    long    n    = 0;
    for (refuse_at = 0;; ++refuse_at) {
        asked                  = 0;
        const char *       err = NULL;
        ore_scribe_model * m   = ore_scribe_model_open(path, &err);
        if (m) {
            ore_scribe_model_close(m);
            break;
        }
        CHECK(err && strcmp(err, "out of memory") == 0, "allocation %ld of opening: %s", refuse_at, err ? err : "no reason");
        ++n;
    }
    CHECK(n >= 6, "opening allocates only %ld times", n);
    refuse_at            = -1;
    ore_scribe_model * m = ore_scribe_model_open(path, NULL);
    for (refuse_at = 0;; ++refuse_at) {
        asked          = 0;
        ore_scribe * s = ore_scribe_open_kernels(m, 3, NULL);
        ore_scribe_close(s);
        if (s) break;
    }
    CHECK(refuse_at >= 1, "a session allocates nothing");
    refuse_at      = -1;
    ore_scribe * s = ore_scribe_open(m, 3);
    for (int gpu = ore_scribe_uses_gpu(s); gpu >= 0; --gpu) {
        ore_scribe_set_gpu_enabled(s, gpu);
        CHECK(ore_scribe_run(s, clip, CLIP, "en") == ORE_OK, "a reading fails");
        char text[4096];
        snprintf(text, sizeof(text), "%s", ore_scribe_text(s));
        for (long at = 0;; ++at) {
            ore_scribe_trim(s);  // starts again from nothing
            free(s->text);
            s->text     = NULL;
            s->text_cap = 0;
            asked       = 0;
            refuse_at   = at;
            ore_scribe_expect(s, text);  // goes on without it where memory is refused
            const ore_status st = ore_scribe_run(s, clip, CLIP, "en");
            refuse_at           = -1;
            if (st == ORE_OK && asked > at) {
                CHECK(at < 2 && strcmp(text, ore_scribe_text(s)) == 0, "allocation %ld: no error", at);
                continue;
            }
            if (st == ORE_OK) {
                CHECK(strcmp(text, ore_scribe_text(s)) == 0, "other words after a trim");
                CHECK(at >= 15, "a reading allocates only %ld times", at);
                break;
            }
            CHECK(st == ORE_ERR_MEMORY && !*ore_scribe_text(s), "allocation %ld: status %d or some text", at, st);
            CHECK(ore_scribe_run(s, clip, CLIP, "en") == ORE_OK && strcmp(text, ore_scribe_text(s)) == 0,
                  "allocation %ld: the next reading fails too", at);
        }
        for (long at = 0; at < 64; ++at) {
            float              chances[3];
            ore_scribe_opinion o = { "pa va bb", chances, 3, NULL, 0, 0, 0 };
            CHECK(ore_scribe_run(s, clip, CLIP, "en") == ORE_OK, "a reading fails");
            asked = 0, refuse_at = at;
            const ore_status st = ore_scribe_judge(s, "en", &o, 1);
            refuse_at           = -1;
            CHECK(st == ORE_OK || st == ORE_ERR_MEMORY, "allocation %ld of judging: status %d", at, st);
            if (st == ORE_OK && asked <= at) break;
        }
    }
    ore_scribe_close(s);
    ore_scribe_model_close(m);
    free(clip);
}

// Files cut short, with a tensor gone or of another size, and with single
// bytes changed all over the tables. Refused, or read without harm.
static void check_damage(const char * path, network * w) {
    size_t  header;
    bytes   file   = serialize(w, &header);
    float * clip   = make_clip(1600);
    int     opened = 0;
    for (size_t cut = 0; cut < file.n; cut += cut < header ? 211 : 65537) {
        write_file(path, file.p, cut);
        ore_scribe_model * m = ore_scribe_model_open(path, NULL);
        opened += m != NULL;
        ore_scribe_model_close(m);
    }
    CHECK(opened == 0, "%d files that were cut short open", opened);

    for (int i = 0; i < w->n; ++i) {
        tensor * t = &w->t[i];
        size_t   h2;
        for (int what = 0; what < 2; ++what) {
            if (what && t->type != ORE_T_F32) continue;
            t->name[0] ^= (char) !what;
            t->dims[0] += what;  // one more than there are
            bytes other = serialize(w, &h2);
            t->dims[0] -= what;
            t->name[0] ^= (char) !what;
            write_file(path, other.p, other.n);
            ore_scribe_model * m = ore_scribe_model_open(path, NULL);
            CHECK(m == NULL, "%s %s the file opens", what ? "with one more of" : "without", t->name);
            ore_scribe_model_close(m);
            free(other.p);
        }
    }

    int read = 0;
    for (int i = 0; i < 1000; ++i) {
        const size_t  at  = (rnd_u32() * 251u + rnd_u32()) % header;
        const uint8_t was = file.p[at];
        file.p[at] ^= (uint8_t) (1u << (rnd_u32() & 7));
        write_file(path, file.p, file.n);
        file.p[at]           = was;
        ore_scribe_model * m = ore_scribe_model_open(path, NULL);
        ore_scribe *       s = m ? ore_scribe_open_kernels(m, 1, NULL) : NULL;
        if (s) {
            const ore_status st = ore_scribe_run(s, clip, 1600, "en");
            CHECK(st == ORE_OK || st == ORE_ERR_INVALID || st == ORE_ERR_MEMORY, "a damaged file gives status %d", st);
            ++read;
        }
        ore_scribe_close(s);
        ore_scribe_model_close(m);
    }
    CHECK(read > 20, "only %d of the damaged files still opened, so little was tried", read);
    free(clip);
    free(file.p);
}

// When a loud room makes Scribe finish empty on its first reading, setting
// ore_scribe_must_speak(s, 1) retries once from the SAME encoder output while
// forbidding EOS, every special token, and the lone word mark ("▁") as the
// FIRST generated token only. Never retries when must_speak == 0 (silence).
static void check_must_speak(const char * path) {
    network *          w    = make_writing_network(path, ORE_T_Q3_K, 1, 2);
    float *            clip = make_clip(CLIP);
    ore_scribe_model * m    = open_network(path, w, "must_speak");
    ore_scribe *       cpu  = ore_scribe_open_kernels(m, 2, NULL);
    ore_scribe *       gpu  = ore_scribe_open(m, 2);
    CHECK(cpu && gpu, "must_speak: open sessions");
    CHECK(!ore_scribe_hit_limit(NULL) && !ore_scribe_hit_limit(cpu), "a new session hit the limit");

    // Baseline normal run (already non-empty): must_speak=1 must not alter text or rounds.
    CHECK(ore_scribe_run(cpu, clip, CLIP, "en") == ORE_OK && *ore_scribe_text(cpu), "must_speak: baseline writes");
    const int base_rounds = cpu->timings.rounds;
    const int natural_t0  = cpu->pieces[m->n_prompt + 1];
    char      base_txt[1024];
    snprintf(base_txt, sizeof(base_txt), "%s", ore_scribe_text(cpu));
    ore_scribe_must_speak(cpu, 1);
    CHECK(ore_scribe_run(cpu, clip, CLIP, "en") == ORE_OK && strcmp(ore_scribe_text(cpu), base_txt) == 0 &&
              cpu->timings.rounds == base_rounds && cpu->must_speak == 0,
          "must_speak: non-empty clip changed or added rounds");

    // Save mutable metadata so we can force each forbidden token at position 0.
    const int      orig_end  = m->end;
    const int      orig_wm   = m->word_mark;
    const uint32_t orig_kind = m->piece_kind[natural_t0];

    // Case 1: EOS wins at token 0 (the loud-room failure).
    m->end = natural_t0;
    for (int use_gpu = 0; use_gpu < 2; ++use_gpu) {
        ore_scribe * s = use_gpu ? gpu : cpu;
        if (use_gpu && !ore_scribe_uses_gpu(s)) continue;
        // must_speak == 0: silence must stay silent.
        CHECK(ore_scribe_run(s, clip, CLIP, "en") == ORE_OK && !*ore_scribe_text(s) && s->timings.pieces == 0,
              "must_speak=0 (gpu=%d): silence did not stay silent", use_gpu);

        // must_speak == 1: retries from same encoder output, forbidding EOS/special/word_mark as token 0 only.
        ore_scribe_must_speak(s, 1);
        CHECK(ore_scribe_run(s, clip, CLIP, "en") == ORE_OK && *ore_scribe_text(s) && s->timings.pieces > 0,
              "must_speak=1 EOS (gpu=%d): still empty", use_gpu);
        const int picked0 = s->pieces[m->n_prompt + 1];
        CHECK(picked0 != m->end && picked0 != m->word_mark &&
                  (m->piece_kind[picked0] == PIECE_LETTERS || m->piece_kind[picked0] == PIECE_BYTE),
              "must_speak=1 EOS (gpu=%d): picked forbidden first token %d", use_gpu, picked0);
        // One-shot reset: next call without ore_scribe_must_speak stays silent.
        CHECK(s->must_speak == 0 && ore_scribe_run(s, clip, CLIP, "en") == ORE_OK && !*ore_scribe_text(s),
              "must_speak one-shot reset failed (gpu=%d)", use_gpu);

        // Verify encoder never runs twice via encode_mel + decode with and without speculative guess.
        char retry_txt[1024];
        ore_scribe_must_speak(s, 1);
        CHECK(ore_scribe_run(s, clip, CLIP, "en") == ORE_OK, "must_speak retry ref");
        snprintf(retry_txt, sizeof(retry_txt), "%s", ore_scribe_text(s));
        // Encoder already loaded in s->sound / z->dec_cross: calling ore_scribe_decode alone must match!
        ore_scribe_expect(s, retry_txt);
        ore_scribe_must_speak(s, 1);
        CHECK(ore_scribe_decode(s, "en") == ORE_OK && strcmp(ore_scribe_text(s), retry_txt) == 0,
              "must_speak decode-only with expect mismatch (gpu=%d)", use_gpu);
    }
    if (ore_scribe_uses_gpu(gpu)) {
        ore_scribe_must_speak(cpu, 1);
        ore_scribe_run(cpu, clip, CLIP, "en");
        ore_scribe_must_speak(gpu, 1);
        ore_scribe_run(gpu, clip, CLIP, "en");
        CHECK(strcmp(ore_scribe_text(cpu), ore_scribe_text(gpu)) == 0,
              "must_speak EOS: CPU (%s) != GPU (%s)", ore_scribe_text(cpu), ore_scribe_text(gpu));
    }

    // Case 2: initial word marks ("▁") followed by EOS -> empty text on pass 1, non-empty on retry.
    m->end = orig_end;
    CHECK(ore_scribe_run(cpu, clip, CLIP, "en") == ORE_OK && cpu->timings.pieces >= 2, "need >=2 pieces");
    // The tiny model may repeat the first piece. Calling its second
    // piece EOS in that case would test zero pieces again, just like case 1.
    const int * generated = cpu->pieces + m->n_prompt + 1;
    int marks = 1;
    while (marks < cpu->timings.pieces && generated[marks] == natural_t0) ++marks;
    const int after_marks = marks < cpu->timings.pieces ? generated[marks] : orig_end;
    m->word_mark         = natural_t0;
    m->piece[natural_t0] = "\xe2\x96\x81";
    m->piece_len[natural_t0] = 3;
    m->end               = after_marks;
    for (int use_gpu = 0; use_gpu < 2; ++use_gpu) {
        ore_scribe * s = use_gpu ? gpu : cpu;
        if (use_gpu && !ore_scribe_uses_gpu(s)) continue;
        CHECK(ore_scribe_run(s, clip, CLIP, "en") == ORE_OK && !*ore_scribe_text(s),
              "must_speak=0 lone word_mark (gpu=%d) should be empty", use_gpu);
        CHECK(s->timings.pieces == marks && marks > 0, "expected %d word marks (gpu=%d)", marks, use_gpu);
        CHECK(!ore_scribe_hit_limit(s), "a finished word mark counted as a runaway (gpu=%d)", use_gpu);
        // On the very same encoding, make the end unreachable and then restore
        // it. A blank may mean either result. Decoding again must reset it.
        m->end = m->n_words;
        CHECK(ore_scribe_decode(s, "en") == ORE_OK && !*ore_scribe_text(s) && ore_scribe_hit_limit(s),
              "missing end was treated as silence (gpu=%d)", use_gpu);
        m->end = after_marks;
        CHECK(ore_scribe_decode(s, "en") == ORE_OK && !*ore_scribe_text(s) && !ore_scribe_hit_limit(s),
              "a new blank kept a previous limit (gpu=%d)", use_gpu);
        ore_scribe_must_speak(s, 1);
        CHECK(ore_scribe_run(s, clip, CLIP, "en") == ORE_OK && *ore_scribe_text(s) &&
                  s->pieces[m->n_prompt + 1] != m->word_mark && s->pieces[m->n_prompt + 1] != m->end,
              "must_speak=1 lone word_mark (gpu=%d) failed to forbid word_mark", use_gpu);
        CHECK(!ore_scribe_hit_limit(s), "retry with words reported a limit (gpu=%d)", use_gpu);
    }
    if (ore_scribe_uses_gpu(gpu)) {
        ore_scribe_must_speak(cpu, 1);
        ore_scribe_run(cpu, clip, CLIP, "en");
        ore_scribe_must_speak(gpu, 1);
        ore_scribe_run(gpu, clip, CLIP, "en");
        CHECK(strcmp(ore_scribe_text(cpu), ore_scribe_text(gpu)) == 0,
              "must_speak word_mark: CPU (%s) != GPU (%s)", ore_scribe_text(cpu), ore_scribe_text(gpu));
    }

    // Case 3: special/control token at token 0 followed by EOS -> empty text on pass 1, non-empty on retry.
    m->word_mark             = orig_wm;
    m->piece_kind[natural_t0] = PIECE_CONTROL;
    for (int use_gpu = 0; use_gpu < 2; ++use_gpu) {
        ore_scribe * s = use_gpu ? gpu : cpu;
        if (use_gpu && !ore_scribe_uses_gpu(s)) continue;
        CHECK(ore_scribe_run(s, clip, CLIP, "en") == ORE_OK && !*ore_scribe_text(s),
              "must_speak=0 control (gpu=%d) should be empty", use_gpu);
        ore_scribe_must_speak(s, 1);
        CHECK(ore_scribe_run(s, clip, CLIP, "en") == ORE_OK && *ore_scribe_text(s) &&
                  s->pieces[m->n_prompt + 1] != natural_t0 && s->pieces[m->n_prompt + 1] != m->end,
              "must_speak=1 control (gpu=%d) failed to forbid control token", use_gpu);
    }

    m->piece_kind[natural_t0] = orig_kind;
    m->end                    = orig_end;
    ore_scribe_must_speak(NULL, 1);  // NULL safety
    ore_scribe_close(gpu);
    ore_scribe_close(cpu);
    ore_scribe_model_close(m);
    free_network(w);
    free(clip);
}

// ---- Voice Lock ("OREARLK1") synthetic test against plain double-precision reference ----

static uint32_t scribe_test_crc32_update(uint32_t crc, const uint8_t * data, size_t len) {
    static const uint32_t tbl[16] = {
        0x00000000u, 0x1db71064u, 0x3b6e20c8u, 0x26d930acu,
        0x76dc4190u, 0x6b6b51f4u, 0x4db26158u, 0x5005713cu,
        0xedb88320u, 0xf00f9344u, 0xd6d6a3e8u, 0xcb61b38cu,
        0x9b64c2b0u, 0x86d3d2d4u, 0xa00ae278u, 0xbdbdf21cu,
    };
    for (size_t i = 0; i < len; ++i) {
        crc ^= data[i];
        crc = (crc >> 4) ^ tbl[crc & 0x0fu];
        crc = (crc >> 4) ^ tbl[crc & 0x0fu];
    }
    return crc;
}

typedef struct {
    int      n_layers, d, W, film_rank, adapter_rank, owner_proj_dim, late_hidden;
    double * l_fw1[4], * l_fb1[4], * l_fw2[4], * l_fb2[4], * l_afw[4], * l_afb[4];
    double * l_nw[4], * l_nb[4], * l_dw[4], * l_db[4], * l_adw[4], * l_adb[4];
    double * l_uw[4], * l_ub[4], * l_sw[4], * l_sb[4];
    double * lf_fw1, * lf_fb1, * lf_fw2, * lf_fb2, * lf_opw, * lf_opb, * lf_wo;
    double * lf_nw, * lf_nb, * lf_wy, * lf_wf, * lf_mb, * lf_ow, * lf_ob, * lf_sw, * lf_sb;
} scribe_synth_lock;

static double * rand_lock_arr(size_t n, double spread, double level) {
    double * p = (double *) malloc(n * sizeof(double));
    for (size_t i = 0; i < n; ++i) p[i] = level + spread * rnd_f();
    return p;
}

static scribe_synth_lock * make_scribe_synth_lock_rank(const network * w, int adapter_rank) {
    scribe_synth_lock * lk = (scribe_synth_lock *) calloc(1, sizeof(*lk));
    lk->n_layers           = w->layers;
    lk->d                  = w->width;
    lk->W                  = w->w_width;
    lk->film_rank          = 32;
    lk->adapter_rank       = adapter_rank;
    lk->owner_proj_dim     = 32;
    lk->late_hidden        = 64;
    const int d = lk->d, W = lk->W, Rf = lk->film_rank, Ra = lk->adapter_rank;
    const int Op = lk->owner_proj_dim, Lh = lk->late_hidden;
    for (int k = 0; k < lk->n_layers; ++k) {
        lk->l_fw1[k] = rand_lock_arr((size_t) Rf * 256, 0.06, 0.0);
        lk->l_fb1[k] = rand_lock_arr((size_t) Rf, 0.05, 0.0);
        lk->l_fw2[k] = rand_lock_arr((size_t) 2 * d * Rf, 0.06, 0.0);
        lk->l_fb2[k] = rand_lock_arr((size_t) 2 * d, 0.05, 0.0);
        lk->l_afw[k] = rand_lock_arr((size_t) 2 * Ra * 256, 0.06, 0.0);
        lk->l_afb[k] = rand_lock_arr((size_t) 2 * Ra, 0.05, 0.0);
        lk->l_nw[k]  = rand_lock_arr((size_t) d, 0.15, 1.0);
        lk->l_nb[k]  = rand_lock_arr((size_t) d, 0.05, 0.0);
        lk->l_dw[k]  = rand_lock_arr((size_t) Ra * d, 0.08, 0.0);
        lk->l_db[k]  = rand_lock_arr((size_t) Ra, 0.05, 0.0);
        lk->l_adw[k] = rand_lock_arr((size_t) 2 * Ra * 4, 0.12, 0.0);
        lk->l_adb[k] = rand_lock_arr((size_t) 2 * Ra, 0.05, 0.0);
        lk->l_uw[k]  = rand_lock_arr((size_t) d * Ra, 0.08, 0.0);
        lk->l_ub[k]  = rand_lock_arr((size_t) d, 0.05, 0.0);
        lk->l_sw[k]  = rand_lock_arr((size_t) 2 * d * 4, 0.12, 0.0);
        lk->l_sb[k]  = rand_lock_arr((size_t) 2 * d, 0.05, 0.0);
    }
    lk->lf_fw1 = rand_lock_arr((size_t) Rf * 256, 0.06, 0.0);
    lk->lf_fb1 = rand_lock_arr((size_t) Rf, 0.05, 0.0);
    lk->lf_fw2 = rand_lock_arr((size_t) 2 * W * Rf, 0.06, 0.0);
    lk->lf_fb2 = rand_lock_arr((size_t) 2 * W, 0.05, 0.0);
    lk->lf_opw = rand_lock_arr((size_t) Op * 256, 0.06, 0.0);
    lk->lf_opb = rand_lock_arr((size_t) Op, 0.05, 0.0);
    lk->lf_wo  = rand_lock_arr((size_t) Lh * Op, 0.08, 0.0);
    lk->lf_nw  = rand_lock_arr((size_t) W, 0.15, 1.0);
    lk->lf_nb  = rand_lock_arr((size_t) W, 0.05, 0.0);
    lk->lf_wy  = rand_lock_arr((size_t) Lh * W, 0.08, 0.0);
    lk->lf_wf  = rand_lock_arr((size_t) Lh * 4, 0.12, 0.0);
    lk->lf_mb  = rand_lock_arr((size_t) Lh, 0.05, 0.0);
    lk->lf_ow  = rand_lock_arr((size_t) W * Lh, 0.08, 0.0);
    lk->lf_ob  = rand_lock_arr((size_t) W, 0.05, 0.0);
    lk->lf_sw  = rand_lock_arr((size_t) 2 * W * 4, 0.12, 0.0);
    lk->lf_sb  = rand_lock_arr((size_t) 2 * W, 0.05, 0.0);
    return lk;
}

static void free_scribe_synth_lock(scribe_synth_lock * lk) {
    if (!lk) return;
    for (int k = 0; k < lk->n_layers; ++k) {
        free(lk->l_fw1[k]); free(lk->l_fb1[k]); free(lk->l_fw2[k]); free(lk->l_fb2[k]);
        free(lk->l_afw[k]); free(lk->l_afb[k]); free(lk->l_nw[k]);  free(lk->l_nb[k]);
        free(lk->l_dw[k]);  free(lk->l_db[k]);  free(lk->l_adw[k]); free(lk->l_adb[k]);
        free(lk->l_uw[k]);  free(lk->l_ub[k]);  free(lk->l_sw[k]);  free(lk->l_sb[k]);
    }
    free(lk->lf_fw1); free(lk->lf_fb1); free(lk->lf_fw2); free(lk->lf_fb2);
    free(lk->lf_opw); free(lk->lf_opb); free(lk->lf_wo);  free(lk->lf_nw);
    free(lk->lf_nb);  free(lk->lf_wy);  free(lk->lf_wf);  free(lk->lf_mb);
    free(lk->lf_ow);  free(lk->lf_ob);  free(lk->lf_sw);  free(lk->lf_sb);
    free(lk);
}

static void put_pad64(bytes * b) {
    static const uint8_t z[64] = { 0 };
    const size_t rem = b->n & 63u;
    if (rem) put(b, z, 64u - rem);
}

static void put_vec32(bytes * b, const double * v, size_t n) {
    for (size_t i = 0; i < n; ++i) {
        const float f = (float) v[i];
        put(b, &f, 4);
    }
    put_pad64(b);
}

static void put_fddt_mat(bytes * b, const double * v, size_t n, int is_f16) {
    for (size_t i = 0; i < n; ++i) {
        if (is_f16) {
            const uint16_t h = ore_f32_to_f16((float) v[i]);
            put(b, &h, 2);
        } else {
            const float f = (float) v[i];
            put(b, &f, 4);
        }
    }
    put_pad64(b);
}

static void put_lock_mat(bytes * b, const double * v, int rows, int cols, uint32_t fmt) {
    const size_t n = (size_t) rows * (size_t) cols;
    if (fmt == ORE_SCRIBE_LOCK_F32) {
        put_vec32(b, v, n);
    } else if (fmt == ORE_SCRIBE_LOCK_F16) {
        put_fddt_mat(b, v, n, 1);
    } else if (fmt == ORE_SCRIBE_LOCK_Q8_0) {
        const int nb = cols / 32;
        for (int r = 0; r < rows; ++r) {
            for (int blk = 0; blk < nb; ++blk) {
                const double * p = v + (size_t) r * cols + (size_t) blk * 32;
                double amax = 0.0;
                for (int i = 0; i < 32; ++i) amax = fmax(amax, fabs(p[i]));
                const uint16_t dh = ore_f32_to_f16((float) (amax / 127.0));
                const double   d  = (double) ore_f16_to_f32(dh);
                uint8_t out[34];
                memcpy(out, &dh, 2);
                for (int i = 0; i < 32; ++i) {
                    int q = d > 0.0 ? (int) llround(p[i] / d) : 0;
                    if (q < -127) q = -127;
                    if (q > 127) q = 127;
                    out[2 + i] = (uint8_t) (int8_t) q;
                }
                put(b, out, 34);
            }
        }
        put_pad64(b);
    } else {
        const int nb = cols / 32;
        for (int r = 0; r < rows; ++r) {
            for (int blk = 0; blk < nb; ++blk) {
                const double * p = v + (size_t) r * cols + (size_t) blk * 32;
                double amax = 0.0;
                for (int i = 0; i < 32; ++i) amax = fmax(amax, fabs(p[i]));
                const uint16_t dh = ore_f32_to_f16((float) (amax / 7.0));
                const double   d  = (double) ore_f16_to_f32(dh);
                uint8_t out[18];
                memcpy(out, &dh, 2);
                for (int i = 0; i < 16; ++i) {
                    int q0 = d > 0.0 ? (int) llround(p[i] / d) : 0;
                    int q1 = d > 0.0 ? (int) llround(p[i + 16] / d) : 0;
                    if (q0 < -7) q0 = -7;
                    if (q0 > 7) q0 = 7;
                    if (q1 < -7) q1 = -7;
                    if (q1 > 7) q1 = 7;
                    out[2 + i] = (uint8_t) (((q0 + 8) & 15) | (((q1 + 8) & 15) << 4));
                }
                put(b, out, 18);
            }
        }
        put_pad64(b);
    }
}

static bytes serialize_scribe_lock(const scribe_synth_lock * lk, const uint8_t sha256[32], uint32_t dtype,
                                   uint32_t late_stride) {
    const uint32_t own_fmt = dtype;
    const uint32_t frm_fmt = dtype == ORE_SCRIBE_LOCK_Q4_Q8 ? ORE_SCRIBE_LOCK_Q8_0 : dtype;
    const int      f16_f   = dtype != ORE_SCRIBE_LOCK_F32;

    bytes    ob = { NULL, 0, 0 }, fb = { NULL, 0, 0 };
    uint64_t o_off[4], f_off[4];
    const int d = lk->d, W = lk->W;
    for (int k = 0; k < lk->n_layers; ++k) {
        o_off[k] = ob.n;
        put_lock_mat(&ob, lk->l_fw1[k], lk->film_rank, 256, own_fmt);
        put_vec32(&ob, lk->l_fb1[k], (size_t) lk->film_rank);
        put_lock_mat(&ob, lk->l_fw2[k], 2 * d, lk->film_rank, own_fmt);
        put_vec32(&ob, lk->l_fb2[k], (size_t) 2 * d);
        put_lock_mat(&ob, lk->l_afw[k], 2 * lk->adapter_rank, 256, own_fmt);
        put_vec32(&ob, lk->l_afb[k], (size_t) 2 * lk->adapter_rank);
    }
    const uint64_t late_o_off = ob.n;
    put_lock_mat(&ob, lk->lf_fw1, lk->film_rank, 256, own_fmt);
    put_vec32(&ob, lk->lf_fb1, (size_t) lk->film_rank);
    put_lock_mat(&ob, lk->lf_fw2, 2 * W, lk->film_rank, own_fmt);
    put_vec32(&ob, lk->lf_fb2, (size_t) 2 * W);
    put_lock_mat(&ob, lk->lf_opw, lk->owner_proj_dim, 256, own_fmt);
    put_vec32(&ob, lk->lf_opb, (size_t) lk->owner_proj_dim);
    put_lock_mat(&ob, lk->lf_wo, lk->late_hidden, lk->owner_proj_dim, own_fmt);
    const uint64_t owner_bytes = ob.n;

    for (int k = 0; k < lk->n_layers; ++k) {
        f_off[k] = owner_bytes + fb.n;
        put_vec32(&fb, lk->l_nw[k], (size_t) d);
        put_vec32(&fb, lk->l_nb[k], (size_t) d);
        put_lock_mat(&fb, lk->l_dw[k], lk->adapter_rank, d, frm_fmt);
        put_vec32(&fb, lk->l_db[k], (size_t) lk->adapter_rank);
        put_fddt_mat(&fb, lk->l_adw[k], (size_t) 2 * lk->adapter_rank * 4, f16_f);
        put_vec32(&fb, lk->l_adb[k], (size_t) 2 * lk->adapter_rank);
        put_lock_mat(&fb, lk->l_uw[k], d, lk->adapter_rank, frm_fmt);
        put_vec32(&fb, lk->l_ub[k], (size_t) d);
        put_fddt_mat(&fb, lk->l_sw[k], (size_t) 2 * d * 4, f16_f);
        put_vec32(&fb, lk->l_sb[k], (size_t) 2 * d);
    }
    const uint64_t late_f_off = owner_bytes + fb.n;
    put_vec32(&fb, lk->lf_nw, (size_t) W);
    put_vec32(&fb, lk->lf_nb, (size_t) W);
    put_lock_mat(&fb, lk->lf_wy, lk->late_hidden, W, frm_fmt);
    put_fddt_mat(&fb, lk->lf_wf, (size_t) lk->late_hidden * 4, f16_f);
    put_vec32(&fb, lk->lf_mb, (size_t) lk->late_hidden);
    put_lock_mat(&fb, lk->lf_ow, W, lk->late_hidden, frm_fmt);
    put_vec32(&fb, lk->lf_ob, (size_t) W);
    put_fddt_mat(&fb, lk->lf_sw, (size_t) 2 * W * 4, f16_f);
    put_vec32(&fb, lk->lf_sb, (size_t) 2 * W);
    const uint64_t frame_bytes = fb.n;

    bytes data = { NULL, 0, 0 };
    put(&data, ob.p, ob.n);
    put(&data, fb.p, fb.n);
    free(ob.p);
    free(fb.p);
    const uint32_t dcrc = scribe_test_crc32_update(0xffffffffu, data.p, data.n) ^ 0xffffffffu;

    bytes out = { NULL, 0, 0 };
    put(&out, "OREARLK1", 8);
    put32(&out, 1);
    put32(&out, ORE_LOCK_FLAG_CRC32);
    put32(&out, dtype);
    put32(&out, (uint32_t) lk->n_layers);
    put32(&out, (uint32_t) W);
    put32(&out, 256);
    put32(&out, 4);
    put32(&out, (uint32_t) lk->film_rank);
    put32(&out, (uint32_t) lk->adapter_rank);
    put32(&out, (uint32_t) lk->owner_proj_dim);
    put32(&out, (uint32_t) lk->late_hidden);
    put32(&out, late_stride);
    put32(&out, dcrc);
    put32(&out, 0);
    put(&out, sha256, 32);
    put64(&out, late_o_off);
    put64(&out, late_f_off);
    put64(&out, owner_bytes);
    put64(&out, frame_bytes);
    for (int k = 0; k < lk->n_layers; ++k) {
        put32(&out, (uint32_t) k);
        put32(&out, (uint32_t) d);
        put32(&out, 1);  // Scribe is 80 ms everywhere -> stride 1
        put32(&out, 0);
        put64(&out, o_off[k]);
        put64(&out, f_off[k]);
    }
    put_pad64(&out);
    uint32_t hcrc = scribe_test_crc32_update(0xffffffffu, out.p, 60);
    hcrc          = scribe_test_crc32_update(hcrc, out.p + 64, out.n - 64) ^ 0xffffffffu;
    memcpy(out.p + 60, &hcrc, 4);
    put(&out, data.p, data.n);
    free(data.p);
    return out;
}

// Plain double-precision reference of in/G-english-lock/scribe_lock_math.py.
static void scribe_lock_before_layer_ref(const scribe_synth_lock * lk, int k, double * x, int T, const double * emb,
                                         const float * fddt, int fddt_T) {
    const int d = lk->d, Rf = lk->film_rank, Ra = lk->adapter_rank;
    double *  h = room((size_t) Rf), * a = room((size_t) 2 * d);
    for (int r = 0; r < Rf; ++r) {
        double s = lk->l_fb1[k][r];
        for (int c = 0; c < 256; ++c) s += lk->l_fw1[k][r * 256 + c] * emb[c];
        h[r] = silu(s);
    }
    for (int r = 0; r < 2 * d; ++r) {
        double s = lk->l_fb2[k][r];
        for (int c = 0; c < Rf; ++c) s += lk->l_fw2[k][r * Rf + c] * h[c];
        a[r] = s;
    }
    double * q0 = room((size_t) 2 * Ra);
    for (int r = 0; r < 2 * Ra; ++r) {
        double s = lk->l_afb[k][r];
        for (int c = 0; c < 256; ++c) s += lk->l_afw[k][r * 256 + c] * emb[c];
        q0[r] = s;
    }
    double * xn = room((size_t) d), * z = room((size_t) Ra), * up = room((size_t) d);
    for (int t = 0; t < T; ++t) {
        double * xt = x + (size_t) t * d;
        double   mean = 0.0, var = 0.0;
        for (int i = 0; i < d; ++i) mean += xt[i];
        mean /= (double) d;
        for (int i = 0; i < d; ++i) { const double dv = xt[i] - mean; var += dv * dv; }
        const double inv = 1.0 / sqrt(var / (double) d + 1e-5);
        for (int i = 0; i < d; ++i) xn[i] = (xt[i] - mean) * inv * lk->l_nw[k][i] + lk->l_nb[k][i];
        const int   u = t < fddt_T ? t : fddt_T - 1;
        double      f[4] = { fddt[u * 4 + 0], fddt[u * 4 + 1], fddt[u * 4 + 2], fddt[u * 4 + 3] };
        if (f[3] > 1.0) f[3] = 1.0;  // weights see min(voiced, 1)
        for (int r = 0; r < Ra; ++r) {
            double zr = lk->l_db[k][r];
            for (int c = 0; c < d; ++c) zr += lk->l_dw[k][r * d + c] * xn[c];
            double qg = q0[r] + lk->l_adb[k][r];
            double qb = q0[Ra + r] + lk->l_adb[k][Ra + r];
            for (int c = 0; c < 4; ++c) {
                qg += lk->l_adw[k][r * 4 + c] * f[c];
                qb += lk->l_adw[k][(Ra + r) * 4 + c] * f[c];
            }
            z[r] = silu(zr * (1.0 + tanh(qg)) + qb);
        }
        for (int i = 0; i < d; ++i) {
            double s = lk->l_ub[k][i];
            for (int r = 0; r < Ra; ++r) s += lk->l_uw[k][i * Ra + r] * z[r];
            up[i] = s;
        }
        for (int i = 0; i < d; ++i) {
            double fg = lk->l_sb[k][i], fb = lk->l_sb[k][d + i];
            for (int c = 0; c < 4; ++c) {
                fg += lk->l_sw[k][i * 4 + c] * f[c];
                fb += lk->l_sw[k][(d + i) * 4 + c] * f[c];
            }
            const double g = tanh(a[i]) + tanh(fg);
            const double b = a[d + i] + fb;
            xt[i]          = xt[i] * (1.0 + g) + b + up[i];
        }
    }
    free(h); free(a); free(q0); free(xn); free(z); free(up);
}

static void scribe_lock_late_ref(const scribe_synth_lock * lk, double * y, int T, const double * emb,
                                 const float * fddt, int fddt_T) {
    const int W = lk->W, Rf = lk->film_rank, Op = lk->owner_proj_dim, Lh = lk->late_hidden;
    double *  h = room((size_t) Rf), * a = room((size_t) 2 * W);
    for (int r = 0; r < Rf; ++r) {
        double s = lk->lf_fb1[r];
        for (int c = 0; c < 256; ++c) s += lk->lf_fw1[r * 256 + c] * emb[c];
        h[r] = silu(s);
    }
    for (int r = 0; r < 2 * W; ++r) {
        double s = lk->lf_fb2[r];
        for (int c = 0; c < Rf; ++c) s += lk->lf_fw2[r * Rf + c] * h[c];
        a[r] = s;
    }
    double * op = room((size_t) Op), * m_own = room((size_t) Lh);
    for (int r = 0; r < Op; ++r) {
        double s = lk->lf_opb[r];
        for (int c = 0; c < 256; ++c) s += lk->lf_opw[r * 256 + c] * emb[c];
        op[r] = s;
    }
    for (int r = 0; r < Lh; ++r) {
        double s = lk->lf_mb[r];
        for (int c = 0; c < Op; ++c) s += lk->lf_wo[r * Op + c] * op[c];
        m_own[r] = s;
    }
    double * yn = room((size_t) W), * z = room((size_t) Lh), * out = room((size_t) W);
    for (int t = 0; t < T; ++t) {
        double * yt = y + (size_t) t * W;
        double   mean = 0.0, var = 0.0;
        for (int i = 0; i < W; ++i) mean += yt[i];
        mean /= (double) W;
        for (int i = 0; i < W; ++i) { const double dv = yt[i] - mean; var += dv * dv; }
        const double inv = 1.0 / sqrt(var / (double) W + 1e-5);
        for (int i = 0; i < W; ++i) yn[i] = (yt[i] - mean) * inv * lk->lf_nw[i] + lk->lf_nb[i];
        const int u = t < fddt_T ? t : fddt_T - 1;
        double    f[4] = { fddt[u * 4 + 0], fddt[u * 4 + 1], fddt[u * 4 + 2], fddt[u * 4 + 3] };
        if (f[3] > 1.0) f[3] = 1.0;
        for (int r = 0; r < Lh; ++r) {
            double s = m_own[r];
            for (int c = 0; c < W; ++c) s += lk->lf_wy[r * W + c] * yn[c];
            for (int c = 0; c < 4; ++c) s += lk->lf_wf[r * 4 + c] * f[c];
            z[r] = silu(s);
        }
        for (int i = 0; i < W; ++i) {
            double s = lk->lf_ob[i];
            for (int r = 0; r < Lh; ++r) s += lk->lf_ow[i * Lh + r] * z[r];
            out[i] = s;
        }
        for (int i = 0; i < W; ++i) {
            double fg = lk->lf_sb[i], fb = lk->lf_sb[W + i];
            for (int c = 0; c < 4; ++c) {
                fg += lk->lf_sw[i * 4 + c] * f[c];
                fb += lk->lf_sw[(W + i) * 4 + c] * f[c];
            }
            const double g = tanh(a[i]) + tanh(fg);
            const double b = a[W + i] + fb;
            yt[i]          = yt[i] * (1.0 + g) + b + out[i];
        }
    }
    free(h); free(a); free(op); free(m_own); free(yn); free(z); free(out);
}

static double * definition_with_lock(const network * w, const float * pcm, int n, const scribe_synth_lock * lk,
                                     const double * emb, const float * fddt, int fddt_T, int * frames) {
    ore_mel mel;
    ore_mel_init(&mel, 16000, 512, 400, 160, 128, 0.0f, 8000.0f, 0.97f);
    const int L = n / 160, F = ore_mel_frames(&mel, n), C = w->ch, d = w->width;
    float *   m = (float *) malloc((size_t) F * 128 * sizeof(float));
    ore_mel_compute(&mel, pcm, n, m);
    ore_mel_free(&mel);
    int      T = L, B = 128;
    double * x = room((size_t) T * B);
    for (int t = 0; t < T; ++t) for (int f = 0; f < B; ++f) x[t * B + f] = m[f * F + t];
    free(m);
    for (int step = 0; step < 3; ++step) {
        const int      To = (T + 1) / 2, Bo = B / 2, dw = step == 1 ? 2 : step == 2 ? 5 : 0;
        const double * k = V(w, "enc.pre_encode.conv.%d.weight", dw), * b = V(w, "enc.pre_encode.conv.%d.bias", dw);
        double *       y = room((size_t) To * Bo * C);
        for (int t = 0; t < To; ++t) for (int f = 0; f < Bo; ++f) for (int c = 0; c < C; ++c) {
            double s = b[c];
            for (int i = 0; i < 9; ++i) {
                const int tt = 2 * t + i / 3 - 1, ff = 2 * f + i % 3 - 1;
                if (tt < 0 || tt >= T || ff < 0 || ff >= B) continue;
                s += k[c * 9 + i] * (step ? x[(tt * B + ff) * C + c] : x[tt * B + ff]);
            }
            y[(t * Bo + f) * C + c] = s;
        }
        free(x);
        if (step) {
            x = room((size_t) To * Bo * C);
            const double * p = V(w, "enc.pre_encode.conv.%d.weight", dw + 1), * pb = V(w, "enc.pre_encode.conv.%d.bias", dw + 1);
            for (int t = 0; t < To * Bo; ++t) for (int c = 0; c < C; ++c) {
                x[t * C + c] = pb[c];
                for (int i = 0; i < C; ++i) x[t * C + c] += p[c * C + i] * y[t * C + i];
            }
            free(y);
        } else {
            x = y;
        }
        T = To, B = Bo;
        for (int i = 0; i < T * B * C; ++i) x[i] = silu(x[i]);
    }
    double * flat = room((size_t) T * B * C);
    for (int t = 0; t < T; ++t) for (int f = 0; f < B; ++f) for (int c = 0; c < C; ++c) flat[(t * C + c) * B + f] = x[(t * B + f) * C + c];
    free(x);
    x = lin(w, "enc.pre_encode.out", 0, B * C, d, flat, T, 1);
    free(flat);

    const int    H = w->heads, h = w->head, a = H * h;
    const size_t N = (size_t) T * d;
    for (int l = 0; l < w->layers; ++l) {
        if (lk) scribe_lock_before_layer_ref(lk, l, x, T, emb, fddt, fddt_T);
        double * z = all_normed(w, "enc.blocks.%d.norm_ff1.weight", l, x, T, d);
        grow(x, swiglu(w, "enc.blocks.%d.ff1", l, d, w->wide, z, T, 1), N, 0.5);
        free(z);
        z = all_normed(w, "enc.blocks.%d.norm_attn.weight", l, x, T, d);
        double * q = lin(w, "enc.blocks.%d.attn.linear_q", l, d, a, z, T, 0), * k = lin(w, "enc.blocks.%d.attn.linear_k", l, d, a, z, T, 0),
               * v = lin(w, "enc.blocks.%d.attn.linear_v", l, d, a, z, T, 0);
        for (int t = 0; t < T; ++t) for (int i = 0; i < H; ++i) {
            double * qh = q + t * a + i * h, * kh = k + t * a + i * h;
            normed(qh, qh, h, V(w, "enc.blocks.%d.attn.q_norm.weight", l));
            normed(kh, kh, h, V(w, "enc.blocks.%d.attn.k_norm.weight", l));
            rotated(qh, t, h), rotated(kh, t, h);
        }
        double * o = attention(q, k, v, T, T, H, H, h, 0);
        grow(x, lin(w, "enc.blocks.%d.attn.linear_out", l, a, d, o, T, 1), N, 1);
        free(z), free(q), free(k), free(v), free(o);
        z = all_normed(w, "enc.blocks.%d.norm_conv.weight", l, x, T, d);
        double *       g  = lin(w, "enc.blocks.%d.conv.pointwise1", l, d, 2 * d, z, T, 1), * c = room(N);
        const double * tw = V(w, "enc.blocks.%d.conv.depthwise.weight", l), * tb = V(w, "enc.blocks.%d.conv.depthwise.bias", l);
        const double * gamma = V(w, "enc.blocks.%d.conv.bn.weight", l), * beta = V(w, "enc.blocks.%d.conv.bn.bias", l);
        const double * mean = V(w, "enc.blocks.%d.conv.bn.running_mean", l), * var = V(w, "enc.blocks.%d.conv.bn.running_var", l);
        for (int t = 0; t < T; ++t) for (int i = 0; i < d; ++i) {
            double s = tb[i];
            for (int j = 0; j < w->taps; ++j) {
                const int u = t + j - w->taps / 2;
                if (u >= 0 && u < T) s += tw[i * w->taps + j] * g[u * 2 * d + i] / (1 + exp(-g[u * 2 * d + d + i]));
            }
            c[t * d + i] = silu((s - mean[i]) / sqrt(var[i] + 1e-5) * gamma[i] + beta[i]);
        }
        grow(x, lin(w, "enc.blocks.%d.conv.pointwise2", l, d, d, c, T, 1), N, 1);
        free(z), free(g), free(c);
        z = all_normed(w, "enc.blocks.%d.norm_ff2.weight", l, x, T, d);
        grow(x, swiglu(w, "enc.blocks.%d.ff2", l, d, w->wide, z, T, 1), N, 0.5);
        free(z);
    }
    double * z = all_normed(w, "enc.final_norm.weight", 0, x, T, d), * y = lin(w, "enc_dec_proj", 0, d, w->w_width, z, T, 0);
    if (lk) scribe_lock_late_ref(lk, y, T, emb, fddt, fddt_T);
    free(x), free(z);
    *frames = T;
    return y;
}

static void check_voice_lock(const char * path) {
    network *          w = make_writing_network(path, ORE_T_F32, 1, 2);
    const char *       err = NULL;
    ore_scribe_model * m = open_network(path, w, "scribe lock");
    CHECK(m != NULL && !ore_scribe_model_has_lock(m) && ore_scribe_model_lock_dtype(m) == -1,
          "scribe lock: initial state");
    if (!m) { free_network(w); return; }

    size_t          tlen = 0;
    const uint8_t * tbuf = ore_gguf_tensor_table(m->g, &tlen);
    uint8_t         sha[32];
    ore_speaker_sha256(tbuf, tlen, sha);

    const int n    = 24000;  // 1.5 s -> T = 19 frames
    float *   clip = make_clip(n);
    ore_scribe * scpu = ore_scribe_open_kernels(m, 2, NULL);
    ore_scribe * sgpu = ore_scribe_open(m, 2);
    CHECK(scpu && sgpu, "scribe lock: open sessions");
    CHECK(ore_scribe_run(scpu, clip, n, "en") == ORE_OK, "scribe lock: untaught cpu");
    const int    T     = scpu->frames;
    const size_t N_off = (size_t) T * (size_t) w->w_width;
    float *      off_cpu_sound = (float *) malloc(N_off * sizeof(float));
    memcpy(off_cpu_sound, scpu->sound, N_off * sizeof(float));
    char off_cpu_txt[1024];
    snprintf(off_cpu_txt, sizeof(off_cpu_txt), "%s", ore_scribe_text(scpu));
#if ORE_SCRIBE_METAL
    float * off_gpu_sound = NULL;
    char    off_gpu_txt[1024] = { 0 };
    if (ore_scribe_uses_gpu(sgpu)) {
        CHECK(ore_scribe_run(sgpu, clip, n, "en") == ORE_OK && sgpu->timings.graphics, "scribe lock: untaught gpu");
        off_gpu_sound = (float *) malloc(N_off * sizeof(float));
        memcpy(off_gpu_sound, sgpu->sound, N_off * sizeof(float));
        snprintf(off_gpu_txt, sizeof(off_gpu_txt), "%s", ore_scribe_text(sgpu));
    }
#endif

    // Unnormalized owner embeddings and FDDT with voiced=2.0 (tests min(voiced, 1)) & T_f < T.
    float  emb1[256], emb2[256], zero_emb[256];
    double emb1_n[256];
    memset(zero_emb, 0, sizeof(zero_emb));
    double n1 = 0.0;
    for (int i = 0; i < 256; ++i) {
        emb1[i] = 2.5f * rnd_f();
        emb2[i] = 1.7f * rnd_f();
        n1 += (double) emb1[i] * (double) emb1[i];
    }
    for (int i = 0; i < 256; ++i) emb1_n[i] = (double) emb1[i] / sqrt(n1);

    float fddt_short[12 * 4], fddt_long[32 * 4];
    for (int t = 0; t < 12; ++t) {
        fddt_short[t * 4 + 0] = 0.25f * rnd_f();
        fddt_short[t * 4 + 1] = 0.25f * rnd_f();
        fddt_short[t * 4 + 2] = 0.5f * rnd_f();
        fddt_short[t * 4 + 3] = (t >= 3 && t < 8) ? 2.0f : (t % 2 ? 1.0f : 0.0f);  // voiced=2 must clamp to 1
    }
    for (int t = 0; t < 32; ++t) {
        fddt_long[t * 4 + 0] = 0.25f * rnd_f();
        fddt_long[t * 4 + 1] = 0.25f * rnd_f();
        fddt_long[t * 4 + 2] = 0.5f * rnd_f();
        fddt_long[t * 4 + 3] = (t % 3 == 0) ? 2.0f : 1.0f;
    }

    scribe_synth_lock * lk = make_scribe_synth_lock_rank(w, 32);
    int                 T_ref = 0;
    double * want_short = definition_with_lock(w, clip, n, lk, emb1_n, fddt_short, 12, &T_ref);
    double * want_long  = definition_with_lock(w, clip, n, lk, emb1_n, fddt_long, 32, &T_ref);
    CHECK(T_ref == T, "scribe lock: T mismatch");

    const uint32_t dtypes[4]  = { ORE_SCRIBE_LOCK_F32, ORE_SCRIBE_LOCK_F16, ORE_SCRIBE_LOCK_Q8_0, ORE_SCRIBE_LOCK_Q4_Q8 };
    const double   tol_cpu[4] = { 2e-4, 1.5e-2, 4e-2, 4e-2 };
    const double   tol_gpu[4] = { 1e-2, 1.5e-2, 4e-2, 4e-2 };

    // Precompute normalized mel once for pre-run (encode_mel + decode) verification.
    const int n_mel_f = ore_mel_frames(&m->mel, n);
    float *   mel_buf = (float *) malloc((size_t) 128 * (size_t) n_mel_f * sizeof(float));
    CHECK(ore_mel_compute(&m->mel, clip, n, mel_buf) == 1, "scribe lock: mel");

    for (int di = 0; di < 4; ++di) {
        bytes lk_file = serialize_scribe_lock(lk, sha, dtypes[di], 1);
        CHECK(ore_scribe_model_load_lock_memory(m, lk_file.p, lk_file.n, &err) == ORE_OK,
              "scribe lock dtype %u load failed: %s", dtypes[di], err ? err : "?");
        CHECK(ore_scribe_model_has_lock(m) && ore_scribe_model_lock_dtype(m) == (int) dtypes[di],
              "scribe lock dtype query");

        // OFF == untaught bit-for-bit (NULL, zero emb, and T == 0).
        CHECK(ore_scribe_set_speaker_cond(scpu, NULL, NULL, 0) == ORE_OK && ore_scribe_run(scpu, clip, n, "en") == ORE_OK,
              "scribe lock off null");
        CHECK(memcmp(scpu->sound, off_cpu_sound, N_off * sizeof(float)) == 0 && strcmp(ore_scribe_text(scpu), off_cpu_txt) == 0,
              "scribe lock dtype %u: CPU OFF(NULL) != untaught", dtypes[di]);
        CHECK(ore_scribe_set_speaker_cond(scpu, zero_emb, fddt_short, 12) == ORE_OK && ore_scribe_run(scpu, clip, n, "en") == ORE_OK,
              "scribe lock off zero");
        CHECK(memcmp(scpu->sound, off_cpu_sound, N_off * sizeof(float)) == 0,
              "scribe lock dtype %u: CPU OFF(zero) != untaught", dtypes[di]);
        CHECK(ore_scribe_set_speaker_cond(scpu, emb1, NULL, 0) == ORE_OK && ore_scribe_run(scpu, clip, n, "en") == ORE_OK,
              "scribe lock off T=0");
        CHECK(memcmp(scpu->sound, off_cpu_sound, N_off * sizeof(float)) == 0,
              "scribe lock dtype %u: CPU OFF(T=0) != untaught", dtypes[di]);

        // CPU across kernel tables & thread counts.
        float * first_sound = NULL;
        for (int kt = 0; kt < TABLES; ++kt) {
            for (int th = 1; th <= 3; th += 2) {
                ore_scribe * sk = ore_scribe_open_kernels(m, th, tables[kt]);
                if (!sk) continue;
                CHECK(ore_scribe_set_speaker_cond(sk, emb1, fddt_short, 12) == ORE_OK, "set_cond short");
                CHECK(ore_scribe_run(sk, clip, n, "en") == ORE_OK, "scribe lock %u %s run", dtypes[di], tables[kt]);
                const double off = distance(sk->sound, want_short, N_off);
                CHECK(off < tol_cpu[di], "scribe lock dtype %u %s: %.5f from ref (tol %.4f)", dtypes[di], tables[kt], off, tol_cpu[di]);
                if (!first_sound) {
                    first_sound = (float *) malloc(N_off * sizeof(float));
                    memcpy(first_sound, sk->sound, N_off * sizeof(float));
                    CHECK(memcmp(first_sound, off_cpu_sound, N_off * sizeof(float)) != 0,
                          "scribe lock dtype %u had no effect", dtypes[di]);
                } else if (strcmp(tables[kt], "sse") != 0) {
                    CHECK(memcmp(first_sound, sk->sound, N_off * sizeof(float)) == 0,
                          "scribe lock dtype %u %s th=%d bits differ", dtypes[di], tables[kt], th);
                }
                if (kt == 0 && th == 1) {
                    // Long FDDT + owner switch + clear keeps folded cache + pre-run + trim.
                    CHECK(ore_scribe_set_speaker_cond(sk, emb1, fddt_long, 32) == ORE_OK &&
                              ore_scribe_run(sk, clip, n, "en") == ORE_OK, "long fddt");
                    CHECK(distance(sk->sound, want_long, N_off) < tol_cpu[di], "scribe lock dtype %u long diff", dtypes[di]);
                    CHECK(ore_scribe_set_speaker_cond(sk, emb2, fddt_short, 12) == ORE_OK &&
                              ore_scribe_run(sk, clip, n, "en") == ORE_OK, "emb2");
                    CHECK(memcmp(first_sound, sk->sound, N_off * sizeof(float)) != 0, "emb2 == emb1");
                    CHECK(ore_scribe_set_speaker_cond(sk, emb1, fddt_short, 12) == ORE_OK &&
                              ore_scribe_run(sk, clip, n, "en") == ORE_OK &&
                              memcmp(first_sound, sk->sound, N_off * sizeof(float)) == 0, "emb1 restore");
                    // Clear keeps folded cache; re-set reuses exact same folded_rev.
                    const uint64_t rev = sk->lock.folded_rev;
                    CHECK(ore_scribe_set_speaker_cond(sk, NULL, NULL, 0) == ORE_OK && sk->lock.folded_valid == 1,
                          "clear must keep folded cache");
                    CHECK(ore_scribe_set_speaker_cond(sk, emb1, fddt_short, 12) == ORE_OK &&
                              ore_scribe_encode_mel(sk, mel_buf, 128, n_mel_f, n) == ORE_OK &&
                              ore_scribe_decode(sk, "en") == ORE_OK, "cpu pre-run");
                    CHECK(sk->lock.folded_rev == rev && memcmp(first_sound, sk->sound, N_off * sizeof(float)) == 0,
                          "cpu cache reuse & pre-run mismatch");
                    CHECK(ore_scribe_encode(sk, clip, n) == ORE_OK && ore_scribe_text(sk)[0] == 0 &&
                              ore_scribe_decode(sk, "en") == ORE_OK &&
                              memcmp(first_sound, sk->sound, N_off * sizeof(float)) == 0, "cpu encode from the sound");
                    char * words = strdup(ore_scribe_text(sk));
                    CHECK(ore_scribe_decode(sk, "en") == ORE_OK && strcmp(words, ore_scribe_text(sk)) == 0 &&
                              memcmp(first_sound, sk->sound, N_off * sizeof(float)) == 0, "cpu writes the same sound twice");
                    free(words);
                    CHECK(ore_scribe_encode(sk, NULL, n) == ORE_ERR_INVALID && ore_scribe_encode(sk, clip, -1) == ORE_ERR_INVALID &&
                              ore_scribe_encode(NULL, clip, n) == ORE_ERR_INVALID, "encode takes anything");
                    CHECK(ore_scribe_encode(sk, NULL, 0) == ORE_OK && ore_scribe_decode(sk, "en") == ORE_OK &&
                              ore_scribe_text(sk)[0] == 0, "encode without a sound");
                    ore_scribe_trim(sk);
                    CHECK(sk->lock.folded_valid == 0, "trim must free folded cache");
                    CHECK(ore_scribe_run(sk, clip, n, "en") == ORE_OK &&
                              memcmp(first_sound, sk->sound, N_off * sizeof(float)) == 0, "post-trim mismatch");
                }
                ore_scribe_close(sk);
            }
        }
        free(first_sound);

#if ORE_SCRIBE_METAL
        if (ore_scribe_uses_gpu(sgpu)) {
            ++on_graphics;
            CHECK(ore_scribe_set_speaker_cond(sgpu, NULL, NULL, 0) == ORE_OK && ore_scribe_run(sgpu, clip, n, "en") == ORE_OK,
                  "gpu off null");
            CHECK(sgpu->timings.graphics && memcmp(sgpu->sound, off_gpu_sound, N_off * sizeof(float)) == 0 &&
                      strcmp(ore_scribe_text(sgpu), off_gpu_txt) == 0,
                  "scribe lock dtype %u: GPU OFF(NULL) != untaught", dtypes[di]);
            CHECK(ore_scribe_set_speaker_cond(sgpu, emb1, NULL, 0) == ORE_OK && ore_scribe_run(sgpu, clip, n, "en") == ORE_OK,
                  "gpu off T=0");
            CHECK(sgpu->timings.graphics && memcmp(sgpu->sound, off_gpu_sound, N_off * sizeof(float)) == 0,
                  "scribe lock dtype %u: GPU OFF(T=0) != untaught", dtypes[di]);

            CHECK(ore_scribe_set_speaker_cond(sgpu, emb1, fddt_short, 12) == ORE_OK &&
                      ore_scribe_run(sgpu, clip, n, "en") == ORE_OK && sgpu->timings.graphics,
                  "gpu on short");
            const double off_g = distance(sgpu->sound, want_short, N_off);
            CHECK(off_g < tol_gpu[di], "scribe lock dtype %u Metal short: %.5f from ref", dtypes[di], off_g);
            float * once = (float *) malloc(N_off * sizeof(float));
            memcpy(once, sgpu->sound, N_off * sizeof(float));

            // Clear keeps folded cache; pre-run encode_mel+decode matches run bit-for-bit; trim frees cache.
            const uint64_t grev = sgpu->lock.folded_rev;
            CHECK(ore_scribe_set_speaker_cond(sgpu, NULL, NULL, 0) == ORE_OK && sgpu->lock.folded_valid == 1,
                  "gpu clear must keep folded cache");
            CHECK(ore_scribe_set_speaker_cond(sgpu, emb1, fddt_short, 12) == ORE_OK &&
                      ore_scribe_encode_mel(sgpu, mel_buf, 128, n_mel_f, n) == ORE_OK &&
                      ore_scribe_decode(sgpu, "en") == ORE_OK && sgpu->timings.graphics,
                  "gpu pre-run");
            CHECK(sgpu->lock.folded_rev == grev && memcmp(once, sgpu->sound, N_off * sizeof(float)) == 0,
                  "gpu pre-run / cache hit mismatch");
            CHECK(ore_scribe_encode(sgpu, clip, n) == ORE_OK && ore_scribe_decode(sgpu, "en") == ORE_OK &&
                      sgpu->timings.graphics && memcmp(once, sgpu->sound, N_off * sizeof(float)) == 0,
                  "gpu encode from the sound");
            char * words = strdup(ore_scribe_text(sgpu));
            CHECK(ore_scribe_decode(sgpu, "en") == ORE_OK && strcmp(words, ore_scribe_text(sgpu)) == 0 &&
                      sgpu->timings.graphics && memcmp(once, sgpu->sound, N_off * sizeof(float)) == 0,
                  "gpu writes the same sound twice");
            free(words);
            ore_scribe_trim(sgpu);
            CHECK(sgpu->lock.folded_valid == 0, "gpu trim must free folded cache");
            CHECK(ore_scribe_run(sgpu, clip, n, "en") == ORE_OK && sgpu->timings.graphics &&
                      memcmp(once, sgpu->sound, N_off * sizeof(float)) == 0,
                  "gpu post-trim mismatch");
            free(once);
        }
#endif
        free(lk_file.p);
    }

    // Also test adapter_rank = 64 at both short (T <= 80) and long (T > 80) takes so all
    // high-occupancy Metal Q8_0 Voice Lock kernels (m16n16_k128, m32n16_k128, bn32, m64n32,
    // late_in_q80, ln_fast) are verified against both the plain double reference and CPU.
    {
        scribe_synth_lock * lk64 = make_scribe_synth_lock_rank(w, 64);
        bytes               f64  = serialize_scribe_lock(lk64, sha, ORE_SCRIBE_LOCK_Q8_0, 1);
        CHECK(ore_scribe_model_load_lock_memory(m, f64.p, f64.n, &err) == ORE_OK,
              "scribe lock R=64 load failed: %s", err ? err : "?");
        const int lens[2] = { n, 108800 };  // T=19 (<=80) and T=85 (>80)
        float     fddt85[90 * 4];
        for (int t = 0; t < 90; ++t) {
            fddt85[t * 4 + 0] = 0.25f * rnd_f();
            fddt85[t * 4 + 1] = 0.25f * rnd_f();
            fddt85[t * 4 + 2] = 0.5f * rnd_f();
            fddt85[t * 4 + 3] = (t % 4 == 0) ? 2.0f : 1.0f;
        }
        for (int li = 0; li < 2; ++li) {
            float *  c64  = make_clip(lens[li]);
            int      T64  = 0;
            double * ref  = definition_with_lock(w, c64, lens[li], lk64, emb1_n, fddt85, li == 0 ? 12 : 80, &T64);
            const size_t N64 = (size_t) T64 * (size_t) w->w_width;
            CHECK(ore_scribe_set_speaker_cond(scpu, emb1, fddt85, li == 0 ? 12 : 80) == ORE_OK &&
                      ore_scribe_run(scpu, c64, lens[li], "en") == ORE_OK && scpu->frames == T64,
                  "scribe lock R=64 cpu T=%d", T64);
            CHECK(distance(scpu->sound, ref, N64) < 4e-2, "scribe lock R=64 cpu T=%d diff", T64);
#if ORE_SCRIBE_METAL
            if (ore_scribe_uses_gpu(sgpu)) {
                CHECK(ore_scribe_set_speaker_cond(sgpu, emb1, fddt85, li == 0 ? 12 : 80) == ORE_OK &&
                          ore_scribe_run(sgpu, c64, lens[li], "en") == ORE_OK && sgpu->timings.graphics &&
                          sgpu->frames == T64,
                      "scribe lock R=64 gpu T=%d", T64);
                CHECK(distance(sgpu->sound, ref, N64) < 4e-2, "scribe lock R=64 gpu T=%d diff", T64);
                CHECK(distance(sgpu->sound, ref, N64) < 4e-2, "scribe lock R=64 gpu ref T=%d", T64);
                double g_vs_c = 0.0, c_nrm = 0.0;
                for (size_t i = 0; i < N64; ++i) {
                    const double d = (double) sgpu->sound[i] - (double) scpu->sound[i];
                    g_vs_c += d * d;
                    c_nrm  += (double) scpu->sound[i] * (double) scpu->sound[i];
                }
                CHECK(sqrt(g_vs_c / (c_nrm + 1e-12)) < 2e-2, "scribe lock R=64 gpu vs cpu T=%d", T64);
            }
#endif
            free(ref);
            free(c64);
        }
        free(f64.p);
        free_scribe_synth_lock(lk64);
    }

    // Detach lock -> OFF == untaught even while conditioning is set.
    CHECK(ore_scribe_load_lock(m, NULL, &err) == ORE_OK && !ore_scribe_model_has_lock(m), "scribe lock detach");
    CHECK(ore_scribe_set_speaker_cond(scpu, emb1, fddt_short, 12) == ORE_OK && ore_scribe_run(scpu, clip, n, "en") == ORE_OK,
          "after detach");
    CHECK(memcmp(scpu->sound, off_cpu_sound, N_off * sizeof(float)) == 0, "detached lock changed output");

    // Sidecar auto-discovery (<stem>.orearlk) + corrupt/wrong-model/wrong-stride rejection.
    char side_path[512];
    const size_t plen = strlen(path);
    if (plen > 5 && strcmp(path + plen - 5, ".gguf") == 0) {
        snprintf(side_path, sizeof(side_path), "%.*s.orearlk", (int) (plen - 5), path);
    } else {
        snprintf(side_path, sizeof(side_path), "%s.orearlk", path);
    }
    bytes good = serialize_scribe_lock(lk, sha, ORE_SCRIBE_LOCK_Q8_0, 1);
    CHECK(write_file(side_path, good.p, good.n), "write scribe sidecar");
    ore_scribe_model * m2 = ore_scribe_model_open(path, &err);
    CHECK(m2 != NULL && ore_scribe_model_has_lock(m2) && ore_scribe_model_lock_dtype(m2) == ORE_SCRIBE_LOCK_Q8_0,
          "scribe auto-discovery failed: %s", err ? err : "?");
    ore_scribe_model_read_ahead(m2);
    ore_scribe_model_close(m2);
    CHECK(ore_scribe_load_lock(m, side_path, &err) == ORE_OK && ore_scribe_model_has_lock(m),
          "ore_scribe_load_lock file failed: %s", err ? err : "?");
    remove(side_path);

    // Wrong late_fddt_stride (2 instead of 1) must be rejected for Scribe.
    bytes bad_stride = serialize_scribe_lock(lk, sha, ORE_SCRIBE_LOCK_Q8_0, 2);
    CHECK(ore_scribe_model_load_lock_memory(m, bad_stride.p, bad_stride.n, &err) == ORE_ERR_INVALID && err != NULL,
          "wrong late_fddt_stride accepted");
    free(bad_stride.p);

    // Wrong model hash, truncated, bad magic, header/data CRC bit-flips must be rejected.
    uint8_t wrong_sha[32];
    memcpy(wrong_sha, sha, 32);
    wrong_sha[0] ^= 0xffu;
    bytes wrong_m = serialize_scribe_lock(lk, wrong_sha, ORE_SCRIBE_LOCK_Q8_0, 1);
    CHECK(ore_scribe_model_load_lock_memory(m, wrong_m.p, wrong_m.n, &err) == ORE_ERR_INVALID && err != NULL,
          "wrong model hash accepted");
    free(wrong_m.p);
    CHECK(ore_scribe_model_load_lock_memory(m, good.p, 32, &err) == ORE_ERR_INVALID, "short sidecar accepted");
    CHECK(ore_scribe_model_load_lock_memory(m, good.p, good.n - 64, &err) == ORE_ERR_INVALID, "trunc sidecar accepted");
    bytes bad = { (uint8_t *) malloc(good.n), good.n, good.n };
    memcpy(bad.p, good.p, good.n); bad.p[0] ^= 1u;
    CHECK(ore_scribe_model_load_lock_memory(m, bad.p, bad.n, &err) == ORE_ERR_INVALID, "bad magic accepted");
    memcpy(bad.p, good.p, good.n); bad.p[20] ^= 1u;
    CHECK(ore_scribe_model_load_lock_memory(m, bad.p, bad.n, &err) == ORE_ERR_INVALID, "header crc flip accepted");
    memcpy(bad.p, good.p, good.n); bad.p[good.n - 1] ^= 1u;
    CHECK(ore_scribe_model_load_lock_memory(m, bad.p, bad.n, &err) == ORE_ERR_INVALID, "data crc flip accepted");
    free(bad.p);
    free(good.p);

    // Test ore_scribe_run_locked end-to-end (CPU + Metal single-CB fused chain):
    // WeSpeaker -> plain FDDT -> GPU mel -> Lock Conformer -> Cross-KV -> 1st Decoder Pass.
    {
        ore_speaker * spk = ore_speaker_test_synthetic_open(2);
        CHECK(spk != NULL, "run_locked: synthetic speaker open");
        if (spk) {
            const int n_lk = 16000;  // 1.0 s -> > ORE_SPEAKER_MIN_SAMPLES (0.20 s)
            float *   c_lk = make_clip(n_lk);
            float     e0[256], e1[256], protos2[2 * 256];
            CHECK(ore_speaker_embed(spk, c_lk, n_lk, 0, e0) == ORE_OK, "run_locked: embed owner");
            for (int i = 0; i < 256; ++i) e1[i] = e0[(i + 17) & 255];
            memcpy(protos2, e0, sizeof(e0));
            memcpy(protos2 + 256, e1, sizeof(e1));
            const float hc2[2] = { 0.0f, 0.08f };

            // Load Q8_0 lock onto `m` (already loaded above via ore_scribe_load_lock).
            float fddt_ref[64 * 4];
            int   fT_ref = 0;
            CHECK(ore_speaker_build_fddt(spk, c_lk, n_lk, e0, fddt_ref, 64, &fT_ref) == ORE_OK && fT_ref > 0,
                  "run_locked: seq fddt");

            // Reference sequential CPU run
            CHECK(ore_scribe_set_speaker_cond(scpu, e0, fddt_ref, fT_ref) == ORE_OK &&
                      ore_scribe_run(scpu, c_lk, n_lk, "en") == ORE_OK,
                  "run_locked: seq cpu");
            const int    T_lk = scpu->frames;
            const size_t N_lk = (size_t) T_lk * (size_t) w->w_width;
            float *      ref_snd_cpu = (float *) malloc(N_lk * sizeof(float));
            char *       ref_txt_cpu = strdup(ore_scribe_text(scpu));
            memcpy(ref_snd_cpu, scpu->sound, N_lk * sizeof(float));

            // Fused CPU fallback (gpu disabled on scpu)
            CHECK(ore_scribe_run_locked(scpu, spk, c_lk, n_lk, e0, NULL, NULL, 0, "en") == ORE_OK &&
                      scpu->frames == T_lk,
                  "run_locked: cpu fallback");
            CHECK(strcmp(ore_scribe_text(scpu), ref_txt_cpu) == 0, "run_locked: cpu text mismatch");
            {
                double d2 = 0.0, n2 = 0.0;
                for (size_t i = 0; i < N_lk; ++i) {
                    const double d = (double) scpu->sound[i] - (double) ref_snd_cpu[i];
                    d2 += d * d;
                    n2 += (double) ref_snd_cpu[i] * (double) ref_snd_cpu[i];
                }
                CHECK(sqrt(d2 / (n2 + 1e-12)) < 1e-4, "run_locked: cpu sound mismatch");
            }
            // The encoder ahead of the words: the same text, and the words expected meanwhile are still known.
            ore_scribe_expect(scpu, ref_txt_cpu);
            CHECK(ore_scribe_encode_locked(scpu, spk, c_lk, n_lk, e0, NULL, NULL, 0) == ORE_OK &&
                      scpu->frames == T_lk && ore_scribe_text(scpu)[0] == 0,
                  "encode_locked: cpu");
            CHECK(scpu->n_guess > 0 || !ref_txt_cpu[0], "encode_locked: cpu forgot the guess");
            CHECK(ore_scribe_decode(scpu, "en") == ORE_OK && strcmp(ore_scribe_text(scpu), ref_txt_cpu) == 0,
                  "encode_locked: cpu text mismatch");
            CHECK(ore_scribe_encode_locked(NULL, spk, c_lk, n_lk, e0, NULL, NULL, 0) == ORE_ERR_INVALID &&
                      ore_scribe_encode_locked(scpu, spk, c_lk, n_lk, e0, NULL, NULL, 2) == ORE_ERR_INVALID,
                  "encode_locked: invalid arguments accepted");
            // Subsequent plain ore_scribe_run must be Lock OFF (bit-identical to untaught).
            CHECK(scpu->lock.has_owner == 0 && scpu->lock.folded_valid == 1,
                  "run_locked: cpu must clear has_owner while keeping folded cache warm");

#if ORE_SCRIBE_METAL
            if (ore_scribe_uses_gpu(sgpu)) {
                CHECK(ore_scribe_set_speaker_cond(sgpu, e0, fddt_ref, fT_ref) == ORE_OK &&
                          ore_scribe_run(sgpu, c_lk, n_lk, "en") == ORE_OK && sgpu->timings.graphics,
                      "run_locked: seq gpu");
                CHECK(m->lock->is_mmap && copied_pages(m->lock->base, m->lock->size) == 0,
                      "run_locked: the graphics processor made its own copy of the lesson");
                float * ref_snd_gpu = (float *) malloc(N_lk * sizeof(float));
                char *  ref_txt_gpu = strdup(ore_scribe_text(sgpu));
                memcpy(ref_snd_gpu, sgpu->sound, N_lk * sizeof(float));

                // Single-CB fused GPU (1 mark, no guess)
                CHECK(ore_scribe_warm_lock(sgpu, e0) == ORE_OK &&
                          sgpu->lock.has_owner == 0 && sgpu->lock.folded_valid == 1,
                      "run_locked: warm_lock failed");
                CHECK(ore_scribe_run_locked(sgpu, spk, c_lk, n_lk, e0, NULL, NULL, 0, "en") == ORE_OK &&
                          sgpu->timings.graphics && sgpu->frames == T_lk,
                      "run_locked: gpu 1-mark");
                CHECK(ore_scribe_metal_test_has_lesson_copy(sgpu->metal),
                      "replacing the mapped lesson must leave the command's weights alive");
                CHECK(strcmp(ore_scribe_text(sgpu), ref_txt_gpu) == 0, "run_locked: gpu text mismatch");
                {
                    double d2 = 0.0, n2 = 0.0;
                    for (size_t i = 0; i < N_lk; ++i) {
                        const double d = (double) sgpu->sound[i] - (double) ref_snd_gpu[i];
                        d2 += d * d;
                        n2 += (double) ref_snd_gpu[i] * (double) ref_snd_gpu[i];
                    }
                    CHECK(sqrt(d2 / (n2 + 1e-12)) < 5e-3, "run_locked: gpu sound parity");
                }
                // Work-ahead tail stitch inside single-CB run_locked (5.0 s clip so spk_settled > 0).
                {
                    const int n_5s = 5 * 16000;
                    float *   c_5s = make_clip(n_5s);
                    ore_speaker_forget(spk);
                    CHECK(ore_scribe_run_locked(sgpu, spk, c_5s, n_5s, e0, NULL, NULL, 0, "en") == ORE_OK &&
                              sgpu->timings.graphics,
                          "run_locked: cold 5s");
                    const int    T_5s   = sgpu->frames;
                    const size_t N_5s   = (size_t) T_5s * (size_t) w->w_width;
                    float *      snd_5s = (float *) malloc(N_5s * sizeof(float));
                    char *       txt_5s = strdup(ore_scribe_text(sgpu));
                    memcpy(snd_5s, sgpu->sound, N_5s * sizeof(float));

                    for (int k = 1; k <= 9; ++k) {
                        CHECK(ore_speaker_work_ahead(spk, c_5s, k * 8000, NULL, NULL) == ORE_OK,
                              "run_locked: work_ahead chunk %d", k);
                    }
                    CHECK(ore_scribe_run_locked(sgpu, spk, c_5s, n_5s, e0, NULL, NULL, 0, "en") == ORE_OK &&
                              sgpu->timings.graphics && sgpu->frames == T_5s,
                          "run_locked: ahead 5s");
                    CHECK(strcmp(ore_scribe_text(sgpu), txt_5s) == 0, "run_locked: ahead 5s text mismatch");
                    double d2 = 0.0, n2 = 0.0;
                    for (size_t i = 0; i < N_5s; ++i) {
                        const double d = (double) sgpu->sound[i] - (double) snd_5s[i];
                        d2 += d * d;
                        n2 += (double) snd_5s[i] * (double) snd_5s[i];
                    }
                    CHECK(sqrt(d2 / (n2 + 1e-12)) < 1e-4, "run_locked: ahead 5s sound parity (%g)",
                          sqrt(d2 / (n2 + 1e-12)));
                    ore_speaker_forget(spk);
                    free(snd_5s);
                    free(txt_5s);
                    free(c_5s);
                }
                // Folded cache kept warm, has_owner cleared cleanly.
                CHECK(sgpu->lock.has_owner == 0 && sgpu->lock.folded_valid == 1,
                      "run_locked: gpu must clear has_owner while keeping folded cache");
                // Speculative guess fused into the single CB (rounds == 1 when guess matches).
                ore_scribe_expect(sgpu, ref_txt_gpu);
                CHECK(ore_scribe_run_locked(sgpu, spk, c_lk, n_lk, e0, e0, NULL, 1, "en") == ORE_OK &&
                          sgpu->timings.graphics && strcmp(ore_scribe_text(sgpu), ref_txt_gpu) == 0,
                      "run_locked: gpu with guess");
                // ore_scribe_decode reuse immediately after run_locked works cleanly.
                CHECK(ore_scribe_decode(sgpu, "en") == ORE_OK && strcmp(ore_scribe_text(sgpu), ref_txt_gpu) == 0,
                      "run_locked: decode reuse after run_locked");
                // The encoder ahead of the words, and the words in a command of their own.
                CHECK(ore_scribe_encode_locked(sgpu, spk, c_lk, n_lk, e0, NULL, NULL, 0) == ORE_OK &&
                          sgpu->timings.graphics && sgpu->frames == T_lk && ore_scribe_text(sgpu)[0] == 0,
                      "encode_locked: gpu");
                {
                    int same = 1;
                    for (size_t i = 0; i < N_lk; ++i) same &= fabsf(sgpu->sound[i] - ref_snd_gpu[i]) < 5e-3f;
                    CHECK(same, "encode_locked: gpu sound parity");
                }
                ore_scribe_expect(sgpu, ref_txt_gpu);
                CHECK(ore_scribe_decode(sgpu, "en") == ORE_OK && strcmp(ore_scribe_text(sgpu), ref_txt_gpu) == 0,
                      "encode_locked: gpu text mismatch");
                CHECK(ore_scribe_run(sgpu, c_lk, n_lk, "en") == ORE_OK && sgpu->lock.has_owner == 0,
                      "encode_locked: the reading after it must not listen for anybody");
                // A deadline can expire before Metal's completion callback.
                // The same speaker handle must be usable immediately after it.
                {
                    ore_scribe * late = ore_scribe_open(m, 1);
                    const int frames = (n_lk - 400) / 160 + 1;
                    const int steps = (frames + 7) / 8;
                    float energy[64], voiced[64], handicap = 0;
                    int encoded = 0;
                    const float * sound = NULL;
                    CHECK(spk->metal && steps == fT_ref && ore_speaker_plain_step_stats(
                              c_lk, n_lk, steps, energy, voiced), "late command setup");
                    CHECK(ore_scribe_set_speaker_cond(late, e0, fddt_ref, fT_ref) == ORE_OK, "late owner");
                    late->patience_ms = -1e6;
                    CHECK(ore_scribe_metal_encode_locked_first(
                              late, spk, c_lk, n_lk, e0, &handicap, 1, energy, voiced, frames, steps,
                              NULL, 0, 0, &encoded, &sound, NULL, NULL) == -1, "expected timeout");
                    CHECK(!spk->metal && !spk->metal_tried, "speaker kept buffers of unfinished work");
                    ore_scribe_close(late);
                    CHECK(ore_scribe_run_locked(sgpu, spk, c_lk, n_lk, e0, NULL, NULL, 0, "en") == ORE_OK &&
                              spk->metal && !strcmp(ore_scribe_text(sgpu), ref_txt_gpu), "reuse after timeout");
                }
                // Multi-mark + handicaps parity vs sequential.
                CHECK(ore_speaker_build_fddt_marks(spk, c_lk, n_lk, protos2, hc2, 2, fddt_ref, 64, &fT_ref, NULL, NULL,
                                                   NULL) == ORE_OK &&
                          ore_scribe_set_speaker_cond(sgpu, e0, fddt_ref, fT_ref) == ORE_OK &&
                          ore_scribe_run(sgpu, c_lk, n_lk, "en") == ORE_OK,
                      "run_locked: seq gpu 2-mark");
                char * ref_txt_2m = strdup(ore_scribe_text(sgpu));
                CHECK(ore_scribe_run_locked(sgpu, spk, c_lk, n_lk, e0, protos2, hc2, 2, "en") == ORE_OK &&
                          sgpu->timings.graphics && strcmp(ore_scribe_text(sgpu), ref_txt_2m) == 0,
                      "run_locked: gpu 2-mark parity");
                // Lock OFF via NULL owner/protos runs cleanly on single-CB Metal.
                CHECK(ore_scribe_run_locked(sgpu, NULL, c_lk, n_lk, NULL, NULL, NULL, 0, "en") == ORE_OK &&
                          sgpu->timings.graphics,
                      "run_locked: gpu lock-off");
                // Pure silence & short (< 0.20 s) clips succeed cleanly.
                float * sil = (float *) calloc((size_t) n_lk, sizeof(float));
                CHECK(ore_scribe_run_locked(sgpu, spk, sil, n_lk, e0, NULL, NULL, 0, "en") == ORE_OK,
                      "run_locked: silence");
                CHECK(ore_scribe_run_locked(sgpu, spk, c_lk, 2560, e0, NULL, NULL, 0, "en") == ORE_OK,
                      "run_locked: short clip");
                free(sil);
                free(ref_txt_2m);
                free(ref_snd_gpu);
                free(ref_txt_gpu);
            }
#endif
            // Invalid args & pre-aborted callback.
            float bad_pcm[400];
            memset(bad_pcm, 0, sizeof(bad_pcm));
            bad_pcm[1] = 99.0f;
            CHECK(ore_scribe_run_locked(NULL, spk, c_lk, n_lk, e0, NULL, NULL, 0, "en") == ORE_ERR_INVALID,
                  "run_locked: NULL scribe");
            CHECK(ore_scribe_run_locked(scpu, spk, c_lk, -1, e0, NULL, NULL, 0, "en") == ORE_ERR_INVALID,
                  "run_locked: neg n_samples");
            CHECK(ore_scribe_run_locked(scpu, spk, c_lk, n_lk, e0, NULL, NULL, 2, "en") == ORE_ERR_INVALID,
                  "run_locked: NULL protos with n_protos>0");
            CHECK(ore_scribe_run_locked(scpu, spk, bad_pcm, 400, e0, NULL, NULL, 0, "en") == ORE_ERR_INVALID,
                  "run_locked: out-of-range pcm");
            free(ref_snd_cpu);
            free(ref_txt_cpu);
            free(c_lk);
            ore_speaker_close(spk);
        }
    }

    // Invalid set_speaker_cond arguments.
    float nan_emb[256]; memcpy(nan_emb, emb1, sizeof(nan_emb)); nan_emb[5] = NAN;
    float nan_f[4] = { 0.1f, NAN, 0.0f, 1.0f };
    CHECK(ore_scribe_set_speaker_cond(NULL, emb1, fddt_short, 12) == ORE_ERR_INVALID, "NULL scribe accepted");
    CHECK(ore_scribe_set_speaker_cond(scpu, emb1, fddt_short, -1) == ORE_ERR_INVALID, "neg T accepted");
    CHECK(ore_scribe_set_speaker_cond(scpu, emb1, NULL, 5) == ORE_ERR_INVALID, "NULL fddt with T>0 accepted");
    CHECK(ore_scribe_set_speaker_cond(scpu, nan_emb, fddt_short, 12) == ORE_ERR_INVALID, "NaN emb accepted");
    CHECK(ore_scribe_set_speaker_cond(scpu, emb1, nan_f, 1) == ORE_ERR_INVALID, "NaN fddt accepted");

    free(mel_buf); free(want_short); free(want_long); free(off_cpu_sound);
#if ORE_SCRIBE_METAL
    free(off_gpu_sound);
#endif
    free_scribe_synth_lock(lk);
    ore_scribe_close(sgpu);
    ore_scribe_close(scpu);
    ore_scribe_model_close(m);
    free_network(w);
    free(clip);
}

static uint32_t mouth_test_crc32(const uint8_t * data, size_t len) {
    uint32_t crc = 0xffffffffu;
    for (size_t i = 0; i < len; ++i) {
        crc ^= data[i];
        for (int b = 0; b < 8; ++b) crc = (crc >> 1) ^ (0xedb88320u & (uint32_t) -(int32_t) (crc & 1u));
    }
    return crc ^ 0xffffffffu;
}

static void hex_encode32(const uint8_t in[32], char out[65]) {
    static const char hx[] = "0123456789abcdef";
    for (int i = 0; i < 32; ++i) {
        out[2 * i]     = hx[in[i] >> 4];
        out[2 * i + 1] = hx[in[i] & 15];
    }
    out[64] = 0;
}

typedef struct {
    uint8_t * p;
    size_t    n, cap;
} mbuf;

static void mb_grow(mbuf * b, size_t add) {
    if (b->n + add <= b->cap) return;
    size_t nc = b->cap ? b->cap * 2 : 4096;
    while (nc < b->n + add) nc *= 2;
    b->p   = (uint8_t *) realloc(b->p, nc);
    b->cap = nc;
}

static void mb_put(mbuf * b, const void * src, size_t len) {
    mb_grow(b, len);
    memcpy(b->p + b->n, src, len);
    b->n += len;
}

static void mb_pad64(mbuf * b) {
    const size_t rem = b->n & 63u;
    if (!rem) return;
    uint8_t z[64];
    memset(z, 0, sizeof(z));
    mb_put(b, z, 64u - rem);
}

static void mb_add_tensor(mbuf * jbuf, mbuf * dbuf, int * first, const char * name, int ndim, int s0, int s1,
                          const float * vals, int as_i8) {
    const size_t off = dbuf->n;
    char         ent[256];
    if (ndim == 1) {
        snprintf(ent, sizeof(ent), "%s{\"n\":\"%s\",\"s\":[%d],\"d\":\"f32\",\"o\":%zu}",
                 *first ? "" : ",", name, s0, off);
        mb_put(dbuf, vals, (size_t) s0 * sizeof(float));
    } else if (!as_i8) {
        snprintf(ent, sizeof(ent), "%s{\"n\":\"%s\",\"s\":[%d,%d],\"d\":\"f32\",\"o\":%zu}",
                 *first ? "" : ",", name, s0, s1, off);
        mb_put(dbuf, vals, (size_t) s0 * (size_t) s1 * sizeof(float));
    } else {
        snprintf(ent, sizeof(ent), "%s{\"n\":\"%s\",\"s\":[%d,%d],\"d\":\"i8\",\"o\":%zu}",
                 *first ? "" : ",", name, s0, s1, off);
        float *  sc = (float *) malloc((size_t) s0 * sizeof(float));
        int8_t * q  = (int8_t *) malloc((size_t) s0 * (size_t) s1);
        for (int r = 0; r < s0; ++r) {
            float mx = 0.0f;
            for (int c = 0; c < s1; ++c) {
                const float a = fabsf(vals[(size_t) r * (size_t) s1 + (size_t) c]);
                if (a > mx) mx = a;
            }
            sc[r]           = mx / 127.0f;
            const float inv = sc[r] > 0.0f ? (1.0f / sc[r]) : 0.0f;
            for (int c = 0; c < s1; ++c) {
                float v = vals[(size_t) r * (size_t) s1 + (size_t) c] * inv;
                if (v > 127.0f) v = 127.0f;
                if (v < -127.0f) v = -127.0f;
                q[(size_t) r * (size_t) s1 + (size_t) c] = (int8_t) llround(v);
            }
        }
        mb_put(dbuf, sc, (size_t) s0 * sizeof(float));
        mb_pad64(dbuf);
        mb_put(dbuf, q, (size_t) s0 * (size_t) s1);
        free(sc);
        free(q);
    }
    mb_pad64(dbuf);
    mb_put(jbuf, ent, strlen(ent));
    *first = 0;
}

typedef struct {
    int     L, W, E, D, A, TB;
    int     sees;  // numbers a lip reader gives for a picture, 0 where the rows come with D
    float * sees_nw, * sees_nb, * sees_w, * sees_b;
    float * dw_w[4], * dw_b[4], * tup_w[4], * tup_b[4], * tdn_w[4], * tdn_b[4];
    float * norm_w, * norm_b, * inn_w, * inn_b;
    float * p_nw[8], * p_nb[8], * p_dw[8], * p_db[8], * p_fw[8], * p_fb[8], * p_uw[8];
} synth_mouth;

static float * sm_rand(size_t n, float scale) {
    float * p = (float *) malloc(n * sizeof(float));
    for (size_t i = 0; i < n; ++i) p[i] = rnd_f() * scale;
    return p;
}

static synth_mouth * make_synth_mouth(int L, int W, int E, int D, int A, int TB) {
    synth_mouth * sm = (synth_mouth *) calloc(1, sizeof(*sm));
    sm->L = L; sm->W = W; sm->E = E; sm->D = D; sm->A = A; sm->TB = TB;
    for (int i = 0; i < TB; ++i) {
        sm->dw_w[i]  = sm_rand((size_t) 9 * (size_t) D, 0.2f);
        sm->dw_b[i]  = sm_rand((size_t) D, 0.05f);
        sm->tup_w[i] = sm_rand((size_t) (3 * D) * (size_t) D, 0.12f);
        sm->tup_b[i] = sm_rand((size_t) (3 * D), 0.05f);
        sm->tdn_w[i] = sm_rand((size_t) D * (size_t) (3 * D), 0.10f);
        sm->tdn_b[i] = sm_rand((size_t) D, 0.03f);
    }
    sm->norm_w = sm_rand((size_t) (2 * D), 0.5f);
    sm->norm_b = sm_rand((size_t) (2 * D), 0.05f);
    sm->inn_w  = sm_rand((size_t) D * (size_t) (2 * D), 0.12f);
    sm->inn_b  = sm_rand((size_t) D, 0.04f);
    for (int p = 0; p <= L; ++p) {
        const int pw = (p == L) ? E : W;
        sm->p_nw[p]  = sm_rand((size_t) pw, 0.5f);
        sm->p_nb[p]  = sm_rand((size_t) pw, 0.05f);
        sm->p_dw[p]  = sm_rand((size_t) A * (size_t) pw, 0.15f);
        sm->p_db[p]  = sm_rand((size_t) A, 0.05f);
        sm->p_fw[p]  = sm_rand((size_t) (2 * A) * (size_t) D, 0.15f);
        sm->p_fb[p]  = sm_rand((size_t) (2 * A), 0.05f);
        sm->p_uw[p]  = sm_rand((size_t) pw * (size_t) A, 0.15f);
    }
    return sm;
}

static void free_synth_mouth(synth_mouth * sm) {
    if (!sm) return;
    for (int i = 0; i < sm->TB; ++i) {
        free(sm->dw_w[i]); free(sm->dw_b[i]); free(sm->tup_w[i]); free(sm->tup_b[i]);
        free(sm->tdn_w[i]); free(sm->tdn_b[i]);
    }
    free(sm->norm_w); free(sm->norm_b); free(sm->inn_w); free(sm->inn_b);
    free(sm->sees_nw); free(sm->sees_nb); free(sm->sees_w); free(sm->sees_b);
    for (int p = 0; p <= sm->L; ++p) {
        free(sm->p_nw[p]); free(sm->p_nb[p]); free(sm->p_dw[p]); free(sm->p_db[p]);
        free(sm->p_fw[p]); free(sm->p_fb[p]); free(sm->p_uw[p]);
    }
    free(sm);
}

static mbuf serialize_synth_mouth(const synth_mouth * sm, const uint8_t msha[32], const uint8_t lsha[32],
                                  const uint8_t esha[32], int as_i8) {
    char mh[65], lh[65], eh[65];
    hex_encode32(msha, mh);
    hex_encode32(lsha, lh);
    hex_encode32(esha, eh);
    mbuf jbuf = { 0 }, dbuf = { 0 };
    char head[512];
    snprintf(head, sizeof(head),
             "{\"layers\":%d,\"width\":%d,\"end\":%d,\"mouth\":%d,\"adapter\":%d,\"time_blocks\":%d,\"window\":9,"
             "\"model_table_sha256\":\"%s\",\"lock_sha256\":\"%s\",\"eyes_sha256\":\"%s\",\"steps\":50,\"t\":[",
             sm->L, sm->W, sm->E, sm->D, sm->A, sm->TB, mh, lh, eh);
    mb_put(&jbuf, head, strlen(head));
    int first = 1;
    if (sm->sees) {
        jbuf.n -= 5;  // "t":[ comes after it
        snprintf(head, sizeof(head), "\"sees\":%d,\"t\":[", sm->sees);
        mb_put(&jbuf, head, strlen(head));
        mb_add_tensor(&jbuf, &dbuf, &first, "sees.norm.w", 1, sm->sees, 0, sm->sees_nw, 0);
        mb_add_tensor(&jbuf, &dbuf, &first, "sees.norm.b", 1, sm->sees, 0, sm->sees_nb, 0);
        mb_add_tensor(&jbuf, &dbuf, &first, "sees.w", 2, sm->D, sm->sees, sm->sees_w, as_i8);
        mb_add_tensor(&jbuf, &dbuf, &first, "sees.b", 1, sm->D, 0, sm->sees_b, 0);
    }
    for (int i = 0; i < sm->TB; ++i) {
        char nm[64];
        snprintf(nm, sizeof(nm), "t.%d.dw.w", i); mb_add_tensor(&jbuf, &dbuf, &first, nm, 2, 9, sm->D, sm->dw_w[i], 0);
        snprintf(nm, sizeof(nm), "t.%d.dw.b", i); mb_add_tensor(&jbuf, &dbuf, &first, nm, 1, sm->D, 0, sm->dw_b[i], 0);
        snprintf(nm, sizeof(nm), "t.%d.up.w", i); mb_add_tensor(&jbuf, &dbuf, &first, nm, 2, 3 * sm->D, sm->D, sm->tup_w[i], as_i8);
        snprintf(nm, sizeof(nm), "t.%d.up.b", i); mb_add_tensor(&jbuf, &dbuf, &first, nm, 1, 3 * sm->D, 0, sm->tup_b[i], 0);
        snprintf(nm, sizeof(nm), "t.%d.dn.w", i); mb_add_tensor(&jbuf, &dbuf, &first, nm, 2, sm->D, 3 * sm->D, sm->tdn_w[i], as_i8);
        snprintf(nm, sizeof(nm), "t.%d.dn.b", i); mb_add_tensor(&jbuf, &dbuf, &first, nm, 1, sm->D, 0, sm->tdn_b[i], 0);
    }
    mb_add_tensor(&jbuf, &dbuf, &first, "norm.w", 1, 2 * sm->D, 0, sm->norm_w, 0);
    mb_add_tensor(&jbuf, &dbuf, &first, "norm.b", 1, 2 * sm->D, 0, sm->norm_b, 0);
    mb_add_tensor(&jbuf, &dbuf, &first, "inn.w", 2, sm->D, 2 * sm->D, sm->inn_w, as_i8);
    mb_add_tensor(&jbuf, &dbuf, &first, "inn.b", 1, sm->D, 0, sm->inn_b, 0);
    for (int p = 0; p <= sm->L; ++p) {
        const int pw = (p == sm->L) ? sm->E : sm->W;
        char      tag[16], nm[64];
        if (p == sm->L) snprintf(tag, sizeof(tag), "end");
        else            snprintf(tag, sizeof(tag), "%d", p);
        snprintf(nm, sizeof(nm), "at.%s.norm.w", tag); mb_add_tensor(&jbuf, &dbuf, &first, nm, 1, pw, 0, sm->p_nw[p], 0);
        snprintf(nm, sizeof(nm), "at.%s.norm.b", tag); mb_add_tensor(&jbuf, &dbuf, &first, nm, 1, pw, 0, sm->p_nb[p], 0);
        snprintf(nm, sizeof(nm), "at.%s.down.w", tag); mb_add_tensor(&jbuf, &dbuf, &first, nm, 2, sm->A, pw, sm->p_dw[p], as_i8);
        snprintf(nm, sizeof(nm), "at.%s.down.b", tag); mb_add_tensor(&jbuf, &dbuf, &first, nm, 1, sm->A, 0, sm->p_db[p], 0);
        snprintf(nm, sizeof(nm), "at.%s.film.w", tag); mb_add_tensor(&jbuf, &dbuf, &first, nm, 2, 2 * sm->A, sm->D, sm->p_fw[p], as_i8);
        snprintf(nm, sizeof(nm), "at.%s.film.b", tag); mb_add_tensor(&jbuf, &dbuf, &first, nm, 1, 2 * sm->A, 0, sm->p_fb[p], 0);
        snprintf(nm, sizeof(nm), "at.%s.up.w", tag);   mb_add_tensor(&jbuf, &dbuf, &first, nm, 2, pw, sm->A, sm->p_uw[p], as_i8);
    }
    mb_put(&jbuf, "]}", 2);
    mbuf     out = { 0 };
    uint8_t  hdr[32];
    memset(hdr, 0, sizeof(hdr));
    memcpy(hdr, "ORMOUTH1", 8);
    const uint32_t ver = 1u, jl = (uint32_t) jbuf.n, crc = mouth_test_crc32(dbuf.p, dbuf.n);
    memcpy(hdr + 8, &ver, 4);
    memcpy(hdr + 12, &jl, 4);
    memcpy(hdr + 16, &crc, 4);
    mb_put(&out, hdr, 32);
    mb_put(&out, jbuf.p, jbuf.n);
    mb_pad64(&out);
    mb_put(&out, dbuf.p, dbuf.n);
    free(jbuf.p);
    free(dbuf.p);
    return out;
}

static void ref_mouth_double(const synth_mouth * sm, const float * f, const uint8_t * seen, int P,
                             double * out_a, uint8_t * out_face) {
    const int D = sm->D, S = (P + 1) / 2;
    double *  x  = (double *) calloc((size_t) P * (size_t) D, sizeof(double));
    double *  nx = (double *) calloc((size_t) P * (size_t) D, sizeof(double));
    for (int i = 0; i < P * D; ++i) x[i] = (double) f[i];
    double y[256], h[768];
    for (int bi = 0; bi < sm->TB; ++bi) {
        for (int k = 0; k < P; ++k) {
            for (int d = 0; d < D; ++d) y[d] = (double) sm->dw_b[bi][d];
            for (int tap = 0; tap < 9; ++tap) {
                const int sk = k + tap - 4;
                if (sk < 0 || sk >= P) continue;
                for (int d = 0; d < D; ++d) y[d] += x[(size_t) sk * D + d] * (double) sm->dw_w[bi][tap * D + d];
            }
            for (int r = 0; r < 3 * D; ++r) {
                double acc = (double) sm->tup_b[bi][r];
                for (int c = 0; c < D; ++c) acc += (double) sm->tup_w[bi][r * D + c] * y[c];
                h[r] = acc > 0.0 ? acc : 0.0;
            }
            for (int r = 0; r < D; ++r) {
                double acc = x[(size_t) k * D + r] + (double) sm->tdn_b[bi][r];
                for (int c = 0; c < 3 * D; ++c) acc += (double) sm->tdn_w[bi][r * (3 * D) + c] * h[c];
                nx[(size_t) k * D + r] = acc;
            }
        }
        double * tmp = x; x = nx; nx = tmp;
    }
    double pair[512], vn[512];
    for (int t = 0; t < S; ++t) {
        const uint8_t f0 = seen[2 * t];
        const uint8_t f1 = (2 * t + 1 < P) ? seen[2 * t + 1] : 0u;
        out_face[t]      = (f0 | f1) ? 1u : 0u;
        if (!out_face[t]) {
            memset(out_a + (size_t) t * D, 0, (size_t) D * sizeof(double));
            continue;
        }
        for (int d = 0; d < D; ++d) pair[d] = x[(size_t) (2 * t) * D + d];
        for (int d = 0; d < D; ++d) pair[D + d] = (2 * t + 1 < P) ? x[(size_t) (2 * t + 1) * D + d] : 0.0;
        double mean = 0.0;
        for (int i = 0; i < 2 * D; ++i) mean += pair[i];
        mean /= (double) (2 * D);
        double var = 0.0;
        for (int i = 0; i < 2 * D; ++i) { const double d = pair[i] - mean; var += d * d; }
        const double inv = 1.0 / sqrt(var / (double) (2 * D) + 1e-5);
        for (int i = 0; i < 2 * D; ++i) vn[i] = (pair[i] - mean) * inv * (double) sm->norm_w[i] + (double) sm->norm_b[i];
        for (int r = 0; r < D; ++r) {
            double acc = (double) sm->inn_b[r];
            for (int c = 0; c < 2 * D; ++c) acc += (double) sm->inn_w[r * (2 * D) + c] * vn[c];
            out_a[(size_t) t * D + r] = acc;
        }
    }
    free(x);
    free(nx);
}

static void ref_mouth_add_double(const synth_mouth * sm, int p, const double * a, const uint8_t * face, int S,
                                 int sample_off, int T, double * x) {
    const int W = (p == sm->L) ? sm->E : sm->W, D = sm->D, A = sm->A;
    double    xn[512], z[64], gh[128];
    for (int t = 0; t < T; ++t) {
        const int mi = (sample_off + t * 1280 + 640) / 1280;
        if (mi < 0 || mi >= S || !face[mi]) continue;
        double * xt = x + (size_t) t * W;
        double   mean = 0.0;
        for (int i = 0; i < W; ++i) mean += xt[i];
        mean /= (double) W;
        double var = 0.0;
        for (int i = 0; i < W; ++i) { const double d = xt[i] - mean; var += d * d; }
        const double inv = 1.0 / sqrt(var / (double) W + 1e-5);
        for (int i = 0; i < W; ++i) xn[i] = (xt[i] - mean) * inv * (double) sm->p_nw[p][i] + (double) sm->p_nb[p][i];
        for (int r = 0; r < A; ++r) {
            double acc = (double) sm->p_db[p][r];
            for (int c = 0; c < W; ++c) acc += (double) sm->p_dw[p][r * W + c] * xn[c];
            z[r] = acc;
        }
        for (int r = 0; r < 2 * A; ++r) {
            double acc = (double) sm->p_fb[p][r];
            for (int c = 0; c < D; ++c) acc += (double) sm->p_fw[p][r * D + c] * a[(size_t) mi * D + c];
            gh[r] = acc;
        }
        for (int j = 0; j < A; ++j) {
            const double zv = z[j] * (1.0 + tanh(gh[j])) + gh[A + j];
            z[j]            = zv / (1.0 + exp(-zv));
        }
        for (int r = 0; r < W; ++r) {
            double acc = 0.0;
            for (int c = 0; c < A; ++c) acc += (double) sm->p_uw[p][r * A + c] * z[c];
            xt[r] += acc;
        }
    }
}

// A file that brings the step from the lip reader's own numbers: the same as doing that step
// first and giving the rows to a file without it.
static void check_mouth_sees(ore_scribe * s, synth_mouth * sm, const uint8_t msha[32], const uint8_t lsha[32],
                             const uint8_t esha[32]) {
    enum { P = 15, SEES = 48 };
    const int    D = sm->D, S = (P + 1) / 2;
    const char * err = NULL;
    float *      raw = sm_rand((size_t) P * SEES, 3.0f), * rows = (float *) calloc((size_t) P * (size_t) D, sizeof(float));
    uint8_t      seen[P], ref_f[8] = { 0 };
    double *     ref_a = (double *) calloc((size_t) S * (size_t) D, sizeof(double));
    mbuf         narrow = serialize_synth_mouth(sm, msha, lsha, esha, 0);
    sm->sees    = SEES;
    sm->sees_nw = sm_rand(SEES, 0.5f);
    sm->sees_nb = sm_rand(SEES, 0.05f);
    sm->sees_w  = sm_rand((size_t) D * SEES, 0.15f);
    sm->sees_b  = sm_rand((size_t) D, 0.05f);
    for (int k = 0; k < P; ++k) {
        double mean = 0, var = 0;
        seen[k] = k < 4 || k > 7;
        for (int i = 0; i < SEES; ++i) mean += raw[k * SEES + i] / SEES;
        for (int i = 0; i < SEES; ++i) var += (raw[k * SEES + i] - mean) * (raw[k * SEES + i] - mean) / SEES;
        for (int d = 0; seen[k] && d < D; ++d) {
            double y = sm->sees_b[d];
            for (int i = 0; i < SEES; ++i) {
                y += ((raw[k * SEES + i] - mean) / sqrt(var + 1e-5) * sm->sees_nw[i] + sm->sees_nb[i]) * sm->sees_w[d * SEES + i];
            }
            rows[k * D + d] = (float) y;
        }
    }
    ref_mouth_double(sm, rows, seen, P, ref_a, ref_f);
    for (int as_i8 = 0; as_i8 < 2; ++as_i8) {
        mbuf file = serialize_synth_mouth(sm, msha, lsha, esha, as_i8);
        CHECK(ore_scribe_open_mouth_memory(s, file.p, file.n, esha, &err) == ORE_OK && ore_scribe_mouth_dim(s) == SEES,
              "mouth sees: load failed: %s", err ? err : "?");
        CHECK(ore_scribe_set_mouth(s, raw, seen, P) == ORE_OK &&
                  ore_mouth_ensure_computed(s->mouth, s->mouth_gen, &s->mouth_state, s->k, s->pool) == 1, "mouth sees: compute");
        const double far = distance(s->mouth_state.mouth_a.p, ref_a, (size_t) S * (size_t) D);
        CHECK(far < (as_i8 ? 5e-2 : 1e-4), "mouth sees %s: dist %.5f", as_i8 ? "i8" : "f32", far);
        free(file.p);
    }
    CHECK(ore_scribe_open_mouth_memory(s, narrow.p, narrow.n, esha, &err) == ORE_OK && ore_scribe_mouth_dim(s) == D,
          "mouth sees: a file without the step takes its own rows");
    sm->sees = 0;
    free(narrow.p); free(raw); free(rows); free(ref_a);
}

static void check_mouth_adapter(const char * path) {
    network *          w   = make_writing_network(path, ORE_T_F32, 1, 2);
    const char *       err = NULL;
    ore_scribe_model * m   = open_network(path, w, "scribe mouth");
    if (!m) { free_network(w); return; }

    size_t          tlen = 0;
    const uint8_t * tbuf = ore_gguf_tensor_table(m->g, &tlen);
    uint8_t         msha[32], lsha[32], esha[32];
    ore_speaker_sha256(tbuf, tlen, msha);
    for (int i = 0; i < 32; ++i) esha[i] = (uint8_t) (0x40 + i);

    scribe_synth_lock * lk      = make_scribe_synth_lock_rank(w, 32);
    bytes               lk_file = serialize_scribe_lock(lk, msha, ORE_SCRIBE_LOCK_Q8_0, 1);
    ore_speaker_sha256(lk_file.p, lk_file.n, lsha);

    synth_mouth * sm      = make_synth_mouth(m->n_layers, m->width, m->w_width, 32, 16, 2);
    mbuf          mf32    = serialize_synth_mouth(sm, msha, lsha, esha, 0);
    mbuf          mi8     = serialize_synth_mouth(sm, msha, lsha, esha, 1);
    ore_scribe *  s       = ore_scribe_open_kernels(m, 2, NULL);
    CHECK(s != NULL && !ore_scribe_has_mouth(s), "mouth: initial state");

    // Must refuse when Voice Lock is not yet loaded on the model.
    CHECK(ore_scribe_open_mouth_memory(s, mf32.p, mf32.n, esha, &err) == ORE_ERR_INVALID,
          "mouth: accepted without lock");
    CHECK(ore_scribe_model_load_lock_memory(m, lk_file.p, lk_file.n, &err) == ORE_OK,
          "mouth: load lock failed: %s", err ? err : "?");

    // Binding & corruption checks: wrong eyes_sha256, CRC bit-flip, reserved bytes, truncated.
    uint8_t bad_esha[32];
    memcpy(bad_esha, esha, 32);
    bad_esha[0] ^= 0xffu;
    CHECK(ore_scribe_open_mouth_memory(s, mf32.p, mf32.n, bad_esha, &err) == ORE_ERR_INVALID,
          "mouth: accepted wrong eyes_sha256");
    mbuf bad = { (uint8_t *) malloc(mi8.n), mi8.n, mi8.n };
    memcpy(bad.p, mi8.p, mi8.n); bad.p[0] ^= 1u;
    CHECK(ore_scribe_open_mouth_memory(s, bad.p, bad.n, esha, &err) == ORE_ERR_INVALID, "mouth: bad magic");
    memcpy(bad.p, mi8.p, mi8.n); bad.p[24] = 1u;
    CHECK(ore_scribe_open_mouth_memory(s, bad.p, bad.n, esha, &err) == ORE_ERR_INVALID, "mouth: non-zero reserved");
    memcpy(bad.p, mi8.p, mi8.n); bad.p[mi8.n - 1] ^= 1u;
    CHECK(ore_scribe_open_mouth_memory(s, bad.p, bad.n, esha, &err) == ORE_ERR_INVALID, "mouth: crc bit-flip");
    CHECK(ore_scribe_open_mouth_memory(s, mi8.p, 31, esha, &err) == ORE_ERR_INVALID, "mouth: truncated");
    free(bad.p);

    // Build test picture sequence with odd P = 15 (S = 8), unseen middle frames, and clip T = 19 > S.
    const int P = 15, S = (P + 1) / 2, D = sm->D;
    float *   pics = sm_rand((size_t) P * (size_t) D, 0.4f);
    uint8_t   seen[15];
    for (int i = 0; i < P; ++i) seen[i] = (i >= 4 && i <= 7) ? 0u : 1u;  // steps 2, 3 unseen; odd tail i=14 seen
    for (int i = 0; i < P; ++i) {
        if (!seen[i]) memset(pics + (size_t) i * D, 0, (size_t) D * sizeof(float));
    }
    double * ref_a    = (double *) calloc((size_t) S * (size_t) D, sizeof(double));
    uint8_t  ref_f[8] = { 0 };
    ref_mouth_double(sm, pics, seen, P, ref_a, ref_f);

    // Check f32 and i8 temporal + adapter place + pieced sample_off math against double ref.
    for (int as_i8 = 0; as_i8 < 2; ++as_i8) {
        const mbuf * mb = as_i8 ? &mi8 : &mf32;
        CHECK(ore_scribe_open_mouth_memory(s, mb->p, mb->n, esha, &err) == ORE_OK && ore_scribe_has_mouth(s),
              "mouth: load %s failed: %s", as_i8 ? "i8" : "f32", err ? err : "?");
        uint8_t got_esha[32];
        CHECK(ore_scribe_mouth_eyes_sha256(s, got_esha) == 1 && memcmp(got_esha, esha, 32) == 0,
              "mouth: eyes_sha256 query");
        CHECK(ore_scribe_set_mouth(s, pics, seen, P) == ORE_OK, "mouth: set_mouth");
        CHECK(ore_mouth_ensure_computed(s->mouth, s->mouth_gen, &s->mouth_state, s->k, s->pool) == 1,
              "mouth: ensure_computed");
        CHECK(s->mouth_state.S == S && memcmp(s->mouth_state.face, ref_f, (size_t) S) == 0, "mouth: face mask");
        const double a_dist = distance(s->mouth_state.mouth_a.p, ref_a, (size_t) S * (size_t) D);
        CHECK(a_dist < (as_i8 ? 3e-2 : 1e-4), "mouth %s: a dist %.5f", as_i8 ? "i8" : "f32", a_dist);

        // Verify layer 0, end, and pieced sample_off = 3200 (2.5 steps -> floor((3200+1280*t+640)/1280) = t + 3).
        const int offs[2] = { 0, 3200 };
        for (int oi = 0; oi < 2; ++oi) {
            ore_scribe_set_mouth_offset(s, offs[oi]);
            const int T_pl = 11;
            for (int pi = 0; pi <= 1; ++pi) {
                const int lidx = (pi == 0) ? 0 : -1;
                const int W    = (pi == 0) ? sm->W : sm->E;
                float *   xin  = sm_rand((size_t) T_pl * (size_t) W, 0.8f);
                float *   xgot = (float *) malloc((size_t) T_pl * (size_t) W * sizeof(float));
                double *  xref = (double *) malloc((size_t) T_pl * (size_t) W * sizeof(double));
                memcpy(xgot, xin, (size_t) T_pl * (size_t) W * sizeof(float));
                for (int i = 0; i < T_pl * W; ++i) xref[i] = (double) xin[i];
                int oom = 0;
                ore_mouth_apply_place(s->mouth, &s->mouth_state, s->k, s->pool, lidx, T_pl, xgot, &oom);
                ref_mouth_add_double(sm, pi == 0 ? 0 : sm->L, ref_a, ref_f, S, offs[oi], T_pl, xref);
                CHECK(!oom, "mouth: apply oom");
                double num = 0.0, den = 0.0;
                for (int i = 0; i < T_pl * W; ++i) {
                    const double d  = (double) xgot[i] - xref[i];
                    const double ch = xref[i] - (double) xin[i];
                    num += d * d;
                    den += ch * ch;
                }
                const double sc = sqrt(num) / (sqrt(den) + 1e-30);
                CHECK(sc < (as_i8 ? 3e-2 : 1e-4), "mouth %s off=%d place=%d share %.5f",
                      as_i8 ? "i8" : "f32", offs[oi], lidx, sc);
                // Untouched steps bit-identical to xin.
                for (int t = 0; t < T_pl; ++t) {
                    const int mi = (offs[oi] + t * 1280 + 640) / 1280;
                    if (mi < 0 || mi >= S || !ref_f[mi]) {
                        CHECK(memcmp(xgot + (size_t) t * W, xin + (size_t) t * W, (size_t) W * sizeof(float)) == 0,
                              "mouth: inactive step modified");
                    }
                }
                free(xin); free(xgot); free(xref);
            }
        }
        ore_scribe_set_mouth_offset(s, 0);
    }

    check_mouth_sees(s, sm, msha, lsha, esha);

    // End-to-end bit-identity when P == 0, all seen == 0, or Lock OFF.
    const int n    = 24000;
    float *   clip = make_clip(n);
    float     emb[256], fddt[16 * 4];
    for (int i = 0; i < 256; ++i) emb[i] = rnd_f();
    for (int i = 0; i < 16 * 4; ++i) fddt[i] = (i % 4 == 3) ? 1.0f : 0.2f * rnd_f();
    CHECK(ore_scribe_open_mouth(s, NULL) == ORE_OK && !ore_scribe_has_mouth(s), "mouth: detach");
    CHECK(ore_scribe_set_speaker_cond(s, emb, fddt, 16) == ORE_OK && ore_scribe_run(s, clip, n, "en") == ORE_OK,
          "mouth: base locked run");
    const size_t N_snd = (size_t) s->frames * (size_t) m->w_width;
    float *      base_locked = (float *) malloc(N_snd * sizeof(float));
    memcpy(base_locked, s->sound, N_snd * sizeof(float));

    CHECK(ore_scribe_open_mouth_memory(s, mi8.p, mi8.n, esha, &err) == ORE_OK, "mouth: reattach");
    CHECK(ore_scribe_set_mouth(s, NULL, NULL, 0) == ORE_OK && ore_scribe_run(s, clip, n, "en") == ORE_OK,
          "mouth: P=0 run");
    CHECK(memcmp(s->sound, base_locked, N_snd * sizeof(float)) == 0, "mouth: P=0 changed output");

    uint8_t zero_seen[15];
    memset(zero_seen, 0, sizeof(zero_seen));
    CHECK(ore_scribe_set_mouth(s, pics, zero_seen, P) == ORE_OK && ore_scribe_run(s, clip, n, "en") == ORE_OK,
          "mouth: all-unseen run");
    CHECK(memcmp(s->sound, base_locked, N_snd * sizeof(float)) == 0, "mouth: all-unseen changed output");

    // Active mouth DOES change locked output, but switching Lock OFF disables mouth bit-for-bit.
    CHECK(ore_scribe_set_mouth(s, pics, seen, P) == ORE_OK && ore_scribe_run(s, clip, n, "en") == ORE_OK,
          "mouth: active run");
    CHECK(memcmp(s->sound, base_locked, N_snd * sizeof(float)) != 0, "mouth: active run had no effect");

    CHECK(ore_scribe_set_speaker_cond(s, NULL, NULL, 0) == ORE_OK && ore_scribe_run(s, clip, n, "en") == ORE_OK,
          "mouth: lock-off with mouth set");
    float * lock_off_with_mouth = (float *) malloc(N_snd * sizeof(float));
    memcpy(lock_off_with_mouth, s->sound, N_snd * sizeof(float));
    CHECK(ore_scribe_set_mouth(s, NULL, NULL, 0) == ORE_OK && ore_scribe_run(s, clip, n, "en") == ORE_OK,
          "mouth: lock-off without mouth");
    CHECK(!s->mouth_state.f_in.p && !s->mouth_state.seen && !s->mouth_state.mouth_a.p && !s->mouth_state.face,
          "mouth: P=0 kept picture buffers");
    CHECK(memcmp(s->sound, lock_off_with_mouth, N_snd * sizeof(float)) == 0,
          "mouth: active mouth must stay off when Lock is off");

    // Invalid set_mouth arguments.
    float nan_pic[32];
    memset(nan_pic, 0, sizeof(nan_pic));
    nan_pic[3] = NAN;
    CHECK(ore_scribe_set_mouth(NULL, pics, seen, P) == ORE_ERR_INVALID, "mouth: NULL scribe");
    CHECK(ore_scribe_set_mouth(s, pics, seen, -1) == ORE_ERR_INVALID, "mouth: neg P");
    CHECK(ore_scribe_set_mouth(s, NULL, seen, 2) == ORE_ERR_INVALID, "mouth: NULL f with P>0");
    CHECK(ore_scribe_set_mouth(s, nan_pic, seen, 1) == ORE_ERR_INVALID, "mouth: NaN f");

#if ORE_SCRIBE_METAL
    // Metal backend parity: generic path (A=16 f32/i8), specialized M2 fast path
    // (A=64 i8, both T<=80 and T>80), pieced sample_off, single-CB ore_scribe_run_locked,
    // P=0 / seen=0 / Lock-OFF bit-identity, and trim recovery.
    ore_scribe * gpu = ore_scribe_open(m, 2);
    if (gpu && ore_scribe_uses_gpu(gpu)) {
        on_graphics = 1;
        CHECK(ore_scribe_set_speaker_cond(gpu, emb, fddt, 16) == ORE_OK &&
                  ore_scribe_run(gpu, clip, n, "en") == ORE_OK && gpu->timings.graphics,
              "mouth metal: base locked run");
        float * gpu_base = (float *) malloc(N_snd * sizeof(float));
        memcpy(gpu_base, gpu->sound, N_snd * sizeof(float));

        synth_mouth * sm64 = make_synth_mouth(m->n_layers, m->width, m->w_width, 32, 64, 2);
        mbuf          m64  = serialize_synth_mouth(sm64, msha, lsha, esha, 1);
        const mbuf *  cases[3] = { &mf32, &mi8, &m64 };
        const char *  cname[3] = { "f32-gen", "i8-gen", "i8-m2-A64" };

        for (int ci = 0; ci < 3; ++ci) {
            CHECK(ore_scribe_open_mouth_memory(s, cases[ci]->p, cases[ci]->n, esha, &err) == ORE_OK &&
                      ore_scribe_open_mouth_memory(gpu, cases[ci]->p, cases[ci]->n, esha, &err) == ORE_OK,
                  "mouth metal[%s]: load", cname[ci]);
            // P = 0 bit-identical on Metal
            CHECK(ore_scribe_set_mouth(gpu, NULL, NULL, 0) == ORE_OK &&
                      ore_scribe_run(gpu, clip, n, "en") == ORE_OK && gpu->timings.graphics &&
                      memcmp(gpu->sound, gpu_base, N_snd * sizeof(float)) == 0,
                  "mouth metal[%s]: P=0 bit-identical", cname[ci]);
            // All seen = 0 bit-identical on Metal
            CHECK(ore_scribe_set_mouth(gpu, pics, zero_seen, P) == ORE_OK &&
                      ore_scribe_run(gpu, clip, n, "en") == ORE_OK && gpu->timings.graphics &&
                      memcmp(gpu->sound, gpu_base, N_snd * sizeof(float)) == 0,
                  "mouth metal[%s]: seen=0 bit-identical", cname[ci]);
            // Active mouth on Metal vs CPU for sample_off = 0 and pieced sample_off = 3200
            const int offs[2] = { 0, 3200 };
            CHECK(ore_scribe_set_speaker_cond(s, emb, fddt, 16) == ORE_OK &&
                      ore_scribe_set_mouth(s, pics, seen, P) == ORE_OK &&
                      ore_scribe_set_mouth(gpu, pics, seen, P) == ORE_OK,
                  "mouth metal[%s]: set active", cname[ci]);
            for (int oi = 0; oi < 2; ++oi) {
                ore_scribe_set_mouth_offset(s, offs[oi]);
                ore_scribe_set_mouth_offset(gpu, offs[oi]);
                CHECK(ore_scribe_run(s, clip, n, "en") == ORE_OK &&
                          ore_scribe_run(gpu, clip, n, "en") == ORE_OK && gpu->timings.graphics,
                      "mouth metal[%s] off=%d: run", cname[ci], offs[oi]);
                CHECK(memcmp(gpu->sound, gpu_base, N_snd * sizeof(float)) != 0,
                      "mouth metal[%s] off=%d: had no effect", cname[ci], offs[oi]);
                double num = 0.0, den = 0.0;
                for (size_t k = 0; k < N_snd; ++k) {
                    const double d = (double) gpu->sound[k] - (double) s->sound[k];
                    num += d * d;
                    den += (double) s->sound[k] * (double) s->sound[k];
                }
                const double rel = sqrt(num) / (sqrt(den) + 1e-30);
                CHECK(rel < 1.5e-2, "mouth metal[%s] off=%d vs cpu rel_l2=%.5f", cname[ci], offs[oi], rel);
            }
            ore_scribe_set_mouth_offset(s, 0);
            ore_scribe_set_mouth_offset(gpu, 0);
        }

        // Single-CB ore_scribe_run_locked with synthetic WeSpeaker + Lock + A=64 i8 mouth
        // (both short T=19 and long T=86 > 80 to cover m16/m32 down & m32/m64 up + trim).
        ore_speaker * spk = ore_speaker_test_synthetic_open(2);
        CHECK(spk != NULL, "mouth metal locked: open synthetic speaker");
        if (spk) {
            CHECK(ore_scribe_open_mouth(gpu, NULL) == ORE_OK &&
                      ore_scribe_set_mouth(gpu, NULL, NULL, 0) == ORE_OK &&
                      ore_scribe_run_locked(gpu, spk, clip, n, emb, emb, NULL, 1, "en") == ORE_OK &&
                      gpu->timings.graphics,
                  "mouth metal locked: base");
            float * lk_base = (float *) malloc(N_snd * sizeof(float));
            memcpy(lk_base, gpu->sound, N_snd * sizeof(float));

            CHECK(ore_scribe_open_mouth_memory(gpu, m64.p, m64.n, esha, &err) == ORE_OK &&
                      ore_scribe_open_mouth_memory(s, m64.p, m64.n, esha, &err) == ORE_OK,
                  "mouth metal locked: load A=64 i8");
            CHECK(ore_scribe_set_mouth(gpu, NULL, NULL, 0) == ORE_OK &&
                      ore_scribe_run_locked(gpu, spk, clip, n, emb, emb, NULL, 1, "en") == ORE_OK &&
                      gpu->timings.graphics &&
                      memcmp(gpu->sound, lk_base, N_snd * sizeof(float)) == 0,
                  "mouth metal locked: P=0 bit-identical");

            CHECK(ore_scribe_set_mouth(gpu, pics, seen, P) == ORE_OK &&
                      ore_scribe_set_mouth(s, pics, seen, P) == ORE_OK &&
                      ore_scribe_run_locked(gpu, spk, clip, n, emb, emb, NULL, 1, "en") == ORE_OK &&
                      gpu->timings.graphics &&
                      ore_scribe_run_locked(s, spk, clip, n, emb, emb, NULL, 1, "en") == ORE_OK,
                  "mouth metal locked: active short run");
            float * lk_pre_trim = (float *) malloc(N_snd * sizeof(float));
            memcpy(lk_pre_trim, gpu->sound, N_snd * sizeof(float));
            double num = 0.0, den = 0.0;
            for (size_t k = 0; k < N_snd; ++k) {
                const double d = (double) gpu->sound[k] - (double) s->sound[k];
                num += d * d;
                den += (double) s->sound[k] * (double) s->sound[k];
            }
            CHECK(sqrt(num) / (sqrt(den) + 1e-30) < 2e-2 && memcmp(gpu->sound, lk_base, N_snd * sizeof(float)) != 0,
                  "mouth metal locked: short parity rel=%.5f", sqrt(num) / (sqrt(den) + 1e-30));

            // Cached frontend pieced offset = 3200 inside ore_scribe_run_locked
            ore_scribe_set_mouth_offset(gpu, 3200);
            ore_scribe_set_mouth_offset(s, 3200);
            CHECK(ore_scribe_run_locked(gpu, spk, clip, n, emb, emb, NULL, 1, "en") == ORE_OK &&
                      gpu->timings.graphics &&
                      ore_scribe_run_locked(s, spk, clip, n, emb, emb, NULL, 1, "en") == ORE_OK,
                  "mouth metal locked: pieced offset run");
            num = 0.0; den = 0.0;
            for (size_t k = 0; k < N_snd; ++k) {
                const double d = (double) gpu->sound[k] - (double) s->sound[k];
                num += d * d;
                den += (double) s->sound[k] * (double) s->sound[k];
            }
            CHECK(sqrt(num) / (sqrt(den) + 1e-30) < 2e-2,
                  "mouth metal locked: pieced offset parity rel=%.5f", sqrt(num) / (sqrt(den) + 1e-30));

            // Trim & reload recovery -> bit-identical to pre-trim run!
            ore_scribe_set_mouth_offset(gpu, 0);
            ore_scribe_trim(gpu);
            CHECK(ore_scribe_run_locked(gpu, spk, clip, n, emb, emb, NULL, 1, "en") == ORE_OK &&
                      gpu->timings.graphics &&
                      memcmp(gpu->sound, lk_pre_trim, N_snd * sizeof(float)) == 0,
                  "mouth metal locked: trim recovery bit-identical");

            // Long take (n=110000, T=86 > 80) exercises m32n16_k128 down + m64n32_k64 up!
            const int n_long = 110000;
            float *   clip_l = make_clip(n_long);
            const int P_long = 175;
            float *   pics_l = sm_rand((size_t) P_long * (size_t) D, 0.4f);
            uint8_t * seen_l = (uint8_t *) malloc((size_t) P_long);
            for (int k = 0; k < P_long; ++k) seen_l[k] = (k >= 50 && k < 70) ? 0u : 1u;
            ore_scribe_set_mouth_offset(gpu, 0);
            ore_scribe_set_mouth_offset(s, 0);
            CHECK(ore_scribe_set_mouth(gpu, pics_l, seen_l, P_long) == ORE_OK &&
                      ore_scribe_set_mouth(s, pics_l, seen_l, P_long) == ORE_OK &&
                      ore_scribe_run_locked(gpu, spk, clip_l, n_long, emb, emb, NULL, 1, "en") == ORE_OK &&
                      gpu->timings.graphics && gpu->frames > 80 &&
                      ore_scribe_run_locked(s, spk, clip_l, n_long, emb, emb, NULL, 1, "en") == ORE_OK &&
                      s->frames == gpu->frames,
                  "mouth metal locked: long T>80 run");
            const size_t N_long = (size_t) gpu->frames * (size_t) m->w_width;
            num = 0.0; den = 0.0;
            for (size_t k = 0; k < N_long; ++k) {
                const double d = (double) gpu->sound[k] - (double) s->sound[k];
                num += d * d;
                den += (double) s->sound[k] * (double) s->sound[k];
            }
            CHECK(sqrt(num) / (sqrt(den) + 1e-30) < 2e-2,
                  "mouth metal locked: long T>80 parity rel=%.5f", sqrt(num) / (sqrt(den) + 1e-30));

            free(seen_l);
            free(pics_l);
            free(clip_l);
            free(lk_pre_trim);
            free(lk_base);
            ore_speaker_close(spk);
        }

        free(m64.p);
        free_synth_mouth(sm64);
        free(gpu_base);
    }
    ore_scribe_close(gpu);
#endif

    free(lock_off_with_mouth);
    free(base_locked);
    free(clip);
    free(ref_a);
    free(pics);
    free(mf32.p);
    free(mi8.p);
    free_synth_mouth(sm);
    free(lk_file.p);
    free_scribe_synth_lock(lk);
    ore_scribe_close(s);
    ore_scribe_model_close(m);
    free_network(w);
}

static int ahead_abort_after_n(void * user) {
    int * left = (int *) user;
    if (*left <= 0) return 1;
    --(*left);
    return 0;
}

static void check_ahead(const char * path) {
    // Use `other = 1` (ch = 32, width = 512, head = 128) so Metal can_sub == 1 is exercised.
    network *          w   = make_writing_network(path, ORE_T_F32, 1, 3);
    const char *       err = NULL;
    ore_scribe_model * m   = ore_scribe_model_open(path, &err);
    CHECK(m != NULL, "ahead: model open (%s)", err ? err : "?");
    if (!m) { free_network(w); return; }

    size_t          tlen = 0;
    const uint8_t * tbuf = ore_gguf_tensor_table(m->g, &tlen);
    uint8_t         sha[32];
    ore_speaker_sha256(tbuf, tlen, sha);
    scribe_synth_lock * lk      = make_scribe_synth_lock_rank(w, 32);
    bytes               lk_file = serialize_scribe_lock(lk, sha, ORE_SCRIBE_LOCK_Q8_0, 1);
    CHECK(ore_scribe_model_load_lock_memory(m, lk_file.p, lk_file.n, &err) == ORE_OK,
          "ahead: lock load (%s)", err ? err : "?");

    ore_scribe * scpu = ore_scribe_open(m, 2);
    ore_scribe * sgpu = ore_scribe_open(m, 2);
    CHECK(scpu && sgpu, "ahead: session open");
    ore_scribe_set_gpu_enabled(scpu, 0);

    // 3.2 s synthetic clip (T = 40 frames at 80 ms/frame), prefix 2.4 s (T_pre = 30 frames).
    const int n_full = 51200;
    const int n_pre  = 38400;
    float *   pcm    = (float *) malloc((size_t) n_full * sizeof(float));
    float *   pcm2   = (float *) malloc((size_t) n_full * sizeof(float));
    for (int i = 0; i < n_full; ++i) {
        const double t = (double) i / 16000.0;
        pcm[i] = 0.25f * (float) (sin(2.0 * M_PI * (240.0 + 70.0 * sin(2.5 * t)) * t) +
                                  0.4 * sin(2.0 * M_PI * 720.0 * t));
    }

    float embA[256], embB[256];
    for (int i = 0; i < 256; ++i) {
        embA[i] = rnd_f();
        embB[i] = rnd_f();
    }
    float fddt[48 * 4];
    float fddt_mod_pre[48 * 4];
    float fddt_mod_tail[48 * 4];
    for (int t = 0; t < 48; ++t) {
        fddt[t * 4 + 0] = 0.5f + 0.2f * sinf((float) t * 0.2f);
        fddt[t * 4 + 1] = 0.4f + 0.1f * cosf((float) t * 0.15f);
        fddt[t * 4 + 2] = 0.1f * sinf((float) t * 0.3f);
        fddt[t * 4 + 3] = (t % 4 == 0) ? 2.0f : 1.0f;  // tests >1 clamping parity
    }
    memcpy(fddt_mod_pre, fddt, sizeof(fddt));
    fddt_mod_pre[5 * 4 + 0] += 0.25f;  // inside kept prefix [0..start)
    memcpy(fddt_mod_tail, fddt, sizeof(fddt));
    fddt_mod_tail[35 * 4 + 0] += 0.25f;  // inside recomputed tail [start..T)

    // 1. "all" mode MUST be bit-for-bit identical to ore_scribe_run on CPU and Metal.
    ore_scribe_ahead_info info;
    CHECK(ore_scribe_set_speaker_cond(scpu, NULL, NULL, 0) == ORE_OK &&
              ore_scribe_run(scpu, pcm, n_full, "en") == ORE_OK,
          "ahead: cpu baseline");
    const int    T_full  = scpu->frames;
    const size_t n_snd   = (size_t) T_full * (size_t) m->w_width;
    float *      ref_cpu = (float *) malloc(n_snd * sizeof(float));
    memcpy(ref_cpu, scpu->sound, n_snd * sizeof(float));
    char * ref_txt_cpu = strdup(ore_scribe_text(scpu));

    CHECK(ore_scribe_ahead_begin(scpu, ORE_SCRIBE_AHEAD_ALL) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, NULL, NULL, 0) == ORE_OK &&
              ore_scribe_ahead_finish(scpu, pcm, n_full, -1, NULL, NULL, 0, "en") == ORE_OK,
          "ahead: cpu ALL");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 1 && info.fallback_reason == ORE_SCRIBE_AHEAD_FALLBACK_ALL &&
              info.reused_frames == 0 && info.total_frames == T_full,
          "ahead: cpu ALL info");
    CHECK(scpu->frames == T_full && memcmp(scpu->sound, ref_cpu, n_snd * sizeof(float)) == 0 &&
              strcmp(ore_scribe_text(scpu), ref_txt_cpu) == 0,
          "ahead: cpu ALL bit-identical");

    // 2. CPU self-consistency: feed(full) -> finish(full, R=0.5s) matches baseline closely.
    CHECK(ore_scribe_ahead_begin(scpu, 0.5f) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_full, NULL, NULL, 0) == ORE_OK &&
              ore_scribe_ahead_finish_encode(scpu, pcm, n_full, -1, NULL, NULL, 0) == ORE_OK,
          "ahead: cpu full->full");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 0 && info.fallback_reason == ORE_SCRIBE_AHEAD_REUSED &&
              info.reused_frames > 0 && info.computed_frames > 0 &&
              info.reused_frames + info.computed_frames == info.total_frames,
          "ahead: cpu full->full info (reused=%d comp=%d tot=%d)",
          info.reused_frames, info.computed_frames, info.total_frames);
    double max_sc = 0.0;
    for (size_t i = 0; i < n_snd; ++i) {
        const double d = fabs((double) scpu->sound[i] - (double) ref_cpu[i]);
        if (d > max_sc) max_sc = d;
    }
    CHECK(max_sc < 1e-4, "ahead: cpu full->full self-consistency max_abs=%.3e", max_sc);

    // 3. CPU incremental prefix -> whole (Lock OFF and Lock ON) + decode.
    CHECK(ore_scribe_ahead_begin(scpu, 0.5f) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, NULL, NULL, 0) == ORE_OK &&
              ore_scribe_ahead_finish(scpu, pcm, n_full, -1, NULL, NULL, 0, "en") == ORE_OK,
          "ahead: cpu inc lock-off");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 0 && info.reused_frames > 0 && info.computed_frames > 0,
          "ahead: cpu inc lock-off reused");
    float * cpu_inc_off = (float *) malloc(n_snd * sizeof(float));
    memcpy(cpu_inc_off, scpu->sound, n_snd * sizeof(float));

    CHECK(ore_scribe_ahead_begin(scpu, 0.5f) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, embA, fddt, 30) == ORE_OK &&
              ore_scribe_ahead_finish(scpu, pcm, n_full, -1, embA, fddt, 40, "en") == ORE_OK,
          "ahead: cpu inc lock-on");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 0 && info.reused_frames > 0, "ahead: cpu inc lock-on reused");
    float * cpu_inc_on = (float *) malloc(n_snd * sizeof(float));
    memcpy(cpu_inc_on, scpu->sound, n_snd * sizeof(float));

    // 4. Gain survival (+2.8 dB, -2.8 dB) vs fallback (+4.0 dB, -4.0 dB) vs altered PCM.
    const float g_ok = powf(10.0f, 2.8f / 20.0f);
    for (int i = 0; i < n_full; ++i) pcm2[i] = pcm[i] * g_ok;
    CHECK(ore_scribe_ahead_begin(scpu, 0.5f) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, NULL, NULL, 0) == ORE_OK &&
              ore_scribe_ahead_finish_encode(scpu, pcm2, n_full, -1, NULL, NULL, 0) == ORE_OK,
          "ahead: gain +2.8 dB");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 0 && fabsf(info.gain_db - 2.8f) < 0.05f,
          "ahead: gain +2.8 dB reused (fb=%d gain=%.2f)", info.fell_back, info.gain_db);

    const float g_bad = powf(10.0f, 4.0f / 20.0f);
    for (int i = 0; i < n_full; ++i) pcm2[i] = pcm[i] * g_bad;
    CHECK(ore_scribe_ahead_begin(scpu, 0.5f) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, NULL, NULL, 0) == ORE_OK &&
              ore_scribe_ahead_finish_encode(scpu, pcm2, n_full, -1, NULL, NULL, 0) == ORE_OK,
          "ahead: gain +4.0 dB");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 1 && info.fallback_reason == ORE_SCRIBE_AHEAD_FALLBACK_GAIN &&
              fabsf(info.gain_db - 4.0f) < 0.05f,
          "ahead: gain +4.0 dB fallback (fb=%d reason=%d gain=%.2f)",
          info.fell_back, info.fallback_reason, info.gain_db);

    // Altered prefix waveform (e.g. cleaned audio swapped in) -> FALLBACK_PCM.
    memcpy(pcm2, pcm, (size_t) n_full * sizeof(float));
    for (int i = 1000; i < 6000; ++i) pcm2[i] = -pcm2[i];
    CHECK(ore_scribe_ahead_begin(scpu, 0.5f) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, NULL, NULL, 0) == ORE_OK &&
              ore_scribe_ahead_finish_encode(scpu, pcm2, n_full, -1, NULL, NULL, 0) == ORE_OK,
          "ahead: altered pcm");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 1 && info.fallback_reason == ORE_SCRIBE_AHEAD_FALLBACK_PCM,
          "ahead: altered pcm fallback (fb=%d reason=%d)", info.fell_back, info.fallback_reason);

    // 5. changed_from pulls back recompute boundary; changed_from == 0 falls back cleanly.
    CHECK(ore_scribe_ahead_begin(scpu, 0.4f) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, NULL, NULL, 0) == ORE_OK &&
              ore_scribe_ahead_finish_encode(scpu, pcm, n_full, 25600, NULL, NULL, 0) == ORE_OK,
          "ahead: changed_from pullback");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 0 && info.reused_frames <= 14 && info.reused_frames > 0,
          "ahead: changed_from reused=%d", info.reused_frames);

    // 6. Voice Lock mismatch & FDDT change checks.
    CHECK(ore_scribe_ahead_begin(scpu, 0.5f) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, embA, fddt, 30) == ORE_OK &&
              ore_scribe_ahead_finish_encode(scpu, pcm, n_full, -1, embB, fddt, 40) == ORE_OK,
          "ahead: lock owner change");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 1 && info.fallback_reason == ORE_SCRIBE_AHEAD_FALLBACK_LOCK,
          "ahead: lock owner fallback");

    CHECK(ore_scribe_ahead_begin(scpu, 0.5f) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, embA, fddt, 30) == ORE_OK &&
              ore_scribe_ahead_finish_encode(scpu, pcm, n_full, -1, embA, fddt_mod_pre, 40) == ORE_OK,
          "ahead: lock fddt prefix change");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 1 && info.fallback_reason == ORE_SCRIBE_AHEAD_FALLBACK_LOCK,
          "ahead: lock fddt prefix fallback");

    CHECK(ore_scribe_ahead_begin(scpu, 0.5f) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, embA, fddt, 30) == ORE_OK &&
              ore_scribe_ahead_finish_encode(scpu, pcm, n_full, -1, embA, fddt_mod_tail, 40) == ORE_OK,
          "ahead: lock fddt tail change");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 0, "ahead: lock fddt tail reused (fb=%d reason=%d)",
          info.fell_back, info.fallback_reason);

    // 7. Forget and abort handling.
    CHECK(ore_scribe_ahead_begin(scpu, 0.5f) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, NULL, NULL, 0) == ORE_OK,
          "ahead: before forget");
    ore_scribe_ahead_forget(scpu);
    CHECK(ore_scribe_ahead_finish_encode(scpu, pcm, n_full, -1, NULL, NULL, 0) == ORE_OK,
          "ahead: after forget");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 1 && info.fallback_reason == ORE_SCRIBE_AHEAD_FALLBACK_NONE,
          "ahead: after forget fallback");

    int left = 1;
    ore_scribe_set_abort(scpu, ahead_abort_after_n, &left);
    CHECK(ore_scribe_ahead_begin(scpu, 0.5f) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, NULL, NULL, 0) == ORE_ERR_ABORTED,
          "ahead: cpu feed abort");
    ore_scribe_set_abort(scpu, NULL, NULL);
    CHECK(ore_scribe_ahead_finish_encode(scpu, pcm, n_full, -1, NULL, NULL, 0) == ORE_OK,
          "ahead: finish after aborted feed");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 1 && info.fallback_reason == ORE_SCRIBE_AHEAD_FALLBACK_NONE,
          "ahead: fallback after aborted feed");

    // 8. Invalid arguments.
    float nan_emb[256]; memcpy(nan_emb, embA, sizeof(nan_emb)); nan_emb[3] = NAN;
    CHECK(ore_scribe_ahead_begin(NULL, 2.0f) == ORE_ERR_INVALID, "ahead: NULL begin");
    CHECK(ore_scribe_ahead_begin_slot(scpu, 2, 2.0f) == ORE_ERR_INVALID, "ahead: bad slot begin");
    CHECK(ore_scribe_ahead_feed(scpu, pcm, -1, NULL, NULL, 0) == ORE_ERR_INVALID, "ahead: neg feed");
    CHECK(ore_scribe_ahead_feed(scpu, pcm, n_pre, nan_emb, NULL, 0) == ORE_ERR_INVALID, "ahead: nan owner");
    CHECK(ore_scribe_ahead_finish(scpu, pcm, n_full, -1, NULL, NULL, 0, "zz_bad_lang") == ORE_ERR_INVALID,
          "ahead: bad lang");

    // 9. Part-only FDDT drift acceptance (+0.12 constant col-2 shift, +0.015 col 0/1 drift, 1 voiced flip)
    //    vs rejection (+0.25 col-2 shift, +0.05 col-0 drift).
    float fddt_ok_drift[48 * 4];
    float fddt_bad_col2[48 * 4];
    float fddt_bad_col0[48 * 4];
    memcpy(fddt_ok_drift, fddt, sizeof(fddt));
    memcpy(fddt_bad_col2, fddt, sizeof(fddt));
    memcpy(fddt_bad_col0, fddt, sizeof(fddt));
    for (int t = 0; t < 48; ++t) {
        fddt_ok_drift[t * 4 + 0] += 0.015f;
        fddt_ok_drift[t * 4 + 1] -= 0.012f;
        fddt_ok_drift[t * 4 + 2] += 0.12f;
        fddt_bad_col2[t * 4 + 2] += 0.25f;
        fddt_bad_col0[t * 4 + 0] += 0.05f;
    }
    fddt_ok_drift[3 * 4 + 3] = 0.0f;  // 1 boundary voiced flip allowed
    CHECK(ore_scribe_ahead_begin(scpu, 0.5f) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, embA, fddt_ok_drift, 30) == ORE_OK &&
              ore_scribe_ahead_finish_encode(scpu, pcm, n_full, -1, embA, fddt, 40) == ORE_OK,
          "ahead: part-fddt ok drift");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 0 && info.reused_frames > 0,
          "ahead: part-fddt ok drift reused (fb=%d rsn=%d)", info.fell_back, info.fallback_reason);

    CHECK(ore_scribe_ahead_begin(scpu, 0.5f) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, embA, fddt_bad_col2, 30) == ORE_OK &&
              ore_scribe_ahead_finish_encode(scpu, pcm, n_full, -1, embA, fddt, 40) == ORE_OK,
          "ahead: part-fddt bad col2");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 1 && info.fallback_reason == ORE_SCRIBE_AHEAD_FALLBACK_LOCK,
          "ahead: part-fddt bad col2 fallback (fb=%d rsn=%d)", info.fell_back, info.fallback_reason);

    CHECK(ore_scribe_ahead_begin(scpu, 0.5f) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, embA, fddt_bad_col0, 30) == ORE_OK &&
              ore_scribe_ahead_finish_encode(scpu, pcm, n_full, -1, embA, fddt, 40) == ORE_OK,
          "ahead: part-fddt bad col0");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 1 && info.fallback_reason == ORE_SCRIBE_AHEAD_FALLBACK_LOCK,
          "ahead: part-fddt bad col0 fallback (fb=%d rsn=%d)", info.fell_back, info.fallback_reason);

    // 10. Two independent slots (Slot 0 Lock OFF, Slot 1 Lock ON): feed_pair, finish_pair, forget_slot.
    ore_scribe_ahead_input fpair0 = { pcm, n_pre, -1, NULL, NULL, 0 };
    ore_scribe_ahead_input fpair1 = { pcm, n_pre, -1, embA, fddt, 30 };
    ore_scribe_ahead_input epair0 = { pcm, n_full, -1, NULL, NULL, 0 };
    ore_scribe_ahead_input epair1 = { pcm, n_full, -1, embA, fddt, 40 };
    CHECK(ore_scribe_ahead_begin_slot(scpu, 0, 0.5f) == ORE_OK &&
              ore_scribe_ahead_begin_slot(scpu, 1, 0.5f) == ORE_OK &&
              ore_scribe_ahead_feed_pair(scpu, &fpair0, &fpair1) == ORE_OK &&
              ore_scribe_ahead_finish_pair(scpu, &epair0, &epair1, "en") == ORE_OK,
          "ahead: cpu two-slot pair");
    ore_scribe_ahead_info info0, info1;
    ore_scribe_ahead_last_slot(scpu, 0, &info0);
    ore_scribe_ahead_last_slot(scpu, 1, &info1);
    CHECK(info0.fell_back == 0 && info1.fell_back == 0 &&
              strcmp(ore_scribe_text(scpu), ore_scribe_ahead_slot_text(scpu, 0)) == 0,
          "ahead: cpu two-slot pair reused (fb0=%d fb1=%d)", info0.fell_back, info1.fell_back);
    ore_scribe_ahead_forget_slot(scpu, 1);

    // 11. Mouth rows ("ORMOUTH1") in incremental read-ahead: CPU parity, later-picture reuse,
    //     face-mask flip -> FALLBACK_MOUTH, prefix drift -> FALLBACK_MOUTH.
    uint8_t lsha[32], esha[32];
    ore_speaker_sha256(lk_file.p, lk_file.n, lsha);
    for (int i = 0; i < 32; ++i) esha[i] = (uint8_t) (0x5au ^ (uint8_t) (i * 11));
    synth_mouth * sm    = make_synth_mouth(m->n_layers, m->width, m->w_width, 32, 16, 2);
    mbuf          mi8   = serialize_synth_mouth(sm, sha, lsha, esha, 1);
    const int     P_ful = 84, P_pre = 64, D_mo = 32;
    float *       mpics = sm_rand((size_t) P_ful * (size_t) D_mo, 0.5f);
    float *       mpmod = (float *) malloc((size_t) P_ful * (size_t) D_mo * sizeof(float));
    uint8_t *     mseen = (uint8_t *) malloc((size_t) P_ful);
    uint8_t *     msflp = (uint8_t *) malloc((size_t) P_ful);
    for (int p = 0; p < P_ful; ++p) mseen[p] = 1u;
    memcpy(msflp, mseen, (size_t) P_ful);
    msflp[4] = 0u; msflp[5] = 0u;  // flips face[2] inside kept prefix
    memcpy(mpmod, mpics, (size_t) P_ful * (size_t) D_mo * sizeof(float));
    for (int i = 0; i < 20 * D_mo; ++i) mpmod[i] += 2.0f;  // large prefix drift

    CHECK(ore_scribe_open_mouth_memory(scpu, mi8.p, mi8.n, esha, &err) == ORE_OK,
          "ahead: cpu open mouth (%s)", err ? err : "?");
    CHECK(ore_scribe_ahead_begin(scpu, 1.0f) == ORE_OK &&
              ore_scribe_set_mouth(scpu, mpics, mseen, P_pre) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, embA, fddt, 30) == ORE_OK &&
              ore_scribe_set_mouth(scpu, mpics, mseen, P_ful) == ORE_OK &&
              ore_scribe_ahead_finish_encode(scpu, pcm, n_full, -1, embA, fddt, 40) == ORE_OK,
          "ahead: cpu inc mouth");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 0 && info.reused_frames > 0 &&
              memcmp(scpu->sound, cpu_inc_on, n_snd * sizeof(float)) != 0,
          "ahead: cpu inc mouth reused & active (fb=%d rsn=%d)", info.fell_back, info.fallback_reason);
    float * cpu_inc_mouth = (float *) malloc(n_snd * sizeof(float));
    memcpy(cpu_inc_mouth, scpu->sound, n_snd * sizeof(float));

    // Face-mask flip on prefix -> FALLBACK_MOUTH.
    CHECK(ore_scribe_ahead_begin(scpu, 1.0f) == ORE_OK &&
              ore_scribe_set_mouth(scpu, mpics, mseen, P_pre) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, embA, fddt, 30) == ORE_OK &&
              ore_scribe_set_mouth(scpu, mpics, msflp, P_ful) == ORE_OK &&
              ore_scribe_ahead_finish_encode(scpu, pcm, n_full, -1, embA, fddt, 40) == ORE_OK,
          "ahead: mouth face flip");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 1 && info.fallback_reason == ORE_SCRIBE_AHEAD_FALLBACK_MOUTH,
          "ahead: mouth face flip fallback (fb=%d rsn=%d)", info.fell_back, info.fallback_reason);

    // Large prefix picture drift -> FALLBACK_MOUTH.
    CHECK(ore_scribe_ahead_begin(scpu, 1.0f) == ORE_OK &&
              ore_scribe_set_mouth(scpu, mpics, mseen, P_pre) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, embA, fddt, 30) == ORE_OK &&
              ore_scribe_set_mouth(scpu, mpmod, mseen, P_ful) == ORE_OK &&
              ore_scribe_ahead_finish_encode(scpu, pcm, n_full, -1, embA, fddt, 40) == ORE_OK,
          "ahead: mouth drift");
    ore_scribe_ahead_last(scpu, &info);
    CHECK(info.fell_back == 1 && info.fallback_reason == ORE_SCRIBE_AHEAD_FALLBACK_MOUTH,
          "ahead: mouth drift fallback (fb=%d rsn=%d)", info.fell_back, info.fallback_reason);

    ore_scribe_set_mouth(scpu, NULL, NULL, 0);
    ore_scribe_open_mouth(scpu, NULL);

    // 12. Cross-attention piece_frame tracking (CPU) & early-EOS truncation guard check.
    CHECK(ore_scribe_set_speaker_cond(scpu, NULL, NULL, 0) == ORE_OK &&
              ore_scribe_run(scpu, pcm, n_full, "en") == ORE_OK,
          "ahead: cpu run for piece_frame");
    CHECK(scpu->n_piece_frames == scpu->timings.pieces,
          "ahead: cpu piece_frames=%d pieces=%d", scpu->n_piece_frames, scpu->timings.pieces);
    for (int k = 0; k < scpu->n_piece_frames; ++k) {
        CHECK(isfinite(scpu->piece_frame[k]) && scpu->piece_frame[k] >= 0.0f &&
                  scpu->piece_frame[k] < (float) scpu->frames,
              "ahead: cpu piece_frame[%d]=%.2f out of [0,%d)", k, scpu->piece_frame[k], scpu->frames);
    }
    // Force instant EOS on a loud synthetic clip -> early-EOS guard must fire FALLBACK_TRUNCATED.
    CHECK(ore_scribe_ahead_begin(scpu, 0.5f) == ORE_OK &&
              ore_scribe_ahead_feed(scpu, pcm, n_pre, NULL, NULL, 0) == ORE_OK &&
              ore_scribe_ahead_finish_encode(scpu, pcm, n_full, -1, NULL, NULL, 0) == ORE_OK &&
              ore_scribe_decode(scpu, "en") == ORE_OK,
          "ahead: cpu probe inc token0");
    if (scpu->timings.pieces > 0) {
        const int orig_end = m->end;
        m->end             = scpu->pieces[m->n_prompt + 1];
        CHECK(ore_scribe_ahead_begin(scpu, 0.5f) == ORE_OK &&
                  ore_scribe_ahead_feed(scpu, pcm, n_pre, NULL, NULL, 0) == ORE_OK &&
                  ore_scribe_ahead_finish(scpu, pcm, n_full, -1, NULL, NULL, 0, "en") == ORE_OK,
              "ahead: cpu forced empty truncation");
        ore_scribe_ahead_last(scpu, &info);
        CHECK(info.fell_back == 1 && info.fallback_reason == ORE_SCRIBE_AHEAD_FALLBACK_TRUNCATED,
              "ahead: early-EOS guard fired (fb=%d rsn=%d)", info.fell_back, info.fallback_reason);
        m->end = orig_end;
    }

#if ORE_SCRIBE_METAL
    if (ore_scribe_uses_gpu(sgpu) && ore_scribe_metal_can_sub(sgpu->metal)) {
        // Metal "all" bit-identical to ore_scribe_run.
        CHECK(ore_scribe_set_speaker_cond(sgpu, NULL, NULL, 0) == ORE_OK &&
                  ore_scribe_run(sgpu, pcm, n_full, "en") == ORE_OK && sgpu->timings.graphics,
              "ahead: gpu baseline");
        float * ref_gpu = (float *) malloc(n_snd * sizeof(float));
        memcpy(ref_gpu, sgpu->sound, n_snd * sizeof(float));
        char * ref_txt_gpu = strdup(ore_scribe_text(sgpu));

        CHECK(ore_scribe_ahead_begin(sgpu, ORE_SCRIBE_AHEAD_ALL) == ORE_OK &&
                  ore_scribe_ahead_feed(sgpu, pcm, n_pre, NULL, NULL, 0) == ORE_OK &&
                  ore_scribe_ahead_finish(sgpu, pcm, n_full, -1, NULL, NULL, 0, "en") == ORE_OK,
              "ahead: gpu ALL");
        ore_scribe_ahead_last(sgpu, &info);
        CHECK(info.fell_back == 1 && info.fallback_reason == ORE_SCRIBE_AHEAD_FALLBACK_ALL &&
                  sgpu->frames == T_full && memcmp(sgpu->sound, ref_gpu, n_snd * sizeof(float)) == 0 &&
                  strcmp(ore_scribe_text(sgpu), ref_txt_gpu) == 0,
              "ahead: gpu ALL bit-identical");

        // Metal incremental parity vs CPU incremental (Lock OFF and Lock ON).
        CHECK(ore_scribe_ahead_begin(sgpu, 0.5f) == ORE_OK &&
                  ore_scribe_ahead_feed(sgpu, pcm, n_pre, NULL, NULL, 0) == ORE_OK &&
                  ore_scribe_ahead_finish(sgpu, pcm, n_full, -1, NULL, NULL, 0, "en") == ORE_OK,
              "ahead: gpu inc lock-off");
        ore_scribe_ahead_last(sgpu, &info);
        CHECK(info.fell_back == 0 && info.reused_frames > 0 && sgpu->timings.graphics,
              "ahead: gpu inc lock-off reused");
        double diff2 = 0.0, ref2 = 0.0;
        for (size_t i = 0; i < n_snd; ++i) {
            const double d = (double) sgpu->sound[i] - (double) cpu_inc_off[i];
            diff2 += d * d;
            ref2 += (double) cpu_inc_off[i] * (double) cpu_inc_off[i];
        }
        CHECK(sqrt(diff2 / (ref2 + 1e-12)) < 3e-2,
              "ahead: gpu vs cpu lock-off relL2=%.4f", sqrt(diff2 / (ref2 + 1e-12)));

        CHECK(ore_scribe_ahead_begin(sgpu, 0.5f) == ORE_OK &&
                  ore_scribe_ahead_feed(sgpu, pcm, n_pre, embA, fddt, 30) == ORE_OK &&
                  ore_scribe_ahead_finish(sgpu, pcm, n_full, -1, embA, fddt, 40, "en") == ORE_OK,
              "ahead: gpu inc lock-on");
        ore_scribe_ahead_last(sgpu, &info);
        CHECK(info.fell_back == 0 && info.reused_frames > 0 && sgpu->timings.graphics,
              "ahead: gpu inc lock-on reused");
        diff2 = 0.0; ref2 = 0.0;
        for (size_t i = 0; i < n_snd; ++i) {
            const double d = (double) sgpu->sound[i] - (double) cpu_inc_on[i];
            diff2 += d * d;
            ref2 += (double) cpu_inc_on[i] * (double) cpu_inc_on[i];
        }
        CHECK(sqrt(diff2 / (ref2 + 1e-12)) < 4e-2,
              "ahead: gpu vs cpu lock-on relL2=%.4f", sqrt(diff2 / (ref2 + 1e-12)));

        // Metal two-slot batched feed_pair + finish_pair parity vs CPU incremental.
        CHECK(ore_scribe_ahead_begin_slot(sgpu, 0, 0.5f) == ORE_OK &&
                  ore_scribe_ahead_begin_slot(sgpu, 1, 0.5f) == ORE_OK &&
                  ore_scribe_ahead_feed_pair(sgpu, &fpair0, &fpair1) == ORE_OK &&
                  ore_scribe_ahead_finish_pair(sgpu, &epair0, &epair1, "en") == ORE_OK,
              "ahead: gpu two-slot pair");
        ore_scribe_ahead_last_slot(sgpu, 0, &info0);
        ore_scribe_ahead_last_slot(sgpu, 1, &info1);
        CHECK(info0.fell_back == 0 && info1.fell_back == 0 && sgpu->timings.graphics &&
                  strcmp(ore_scribe_text(sgpu), ore_scribe_ahead_slot_text(sgpu, 0)) == 0,
              "ahead: gpu two-slot pair reused (fb0=%d fb1=%d)", info0.fell_back, info1.fell_back);
        CHECK(sgpu->n_piece_frames == sgpu->timings.pieces,
              "ahead: gpu piece_frames=%d pieces=%d", sgpu->n_piece_frames, sgpu->timings.pieces);

        // Metal incremental-extend feed (feed 1 -> feed 2 -> finish reuses extended GPU cache).
        CHECK(ore_scribe_ahead_begin(sgpu, 0.5f) == ORE_OK &&
                  ore_scribe_ahead_feed(sgpu, pcm, 32000, NULL, NULL, 0) == ORE_OK &&
                  ore_scribe_ahead_feed(sgpu, pcm, n_pre, NULL, NULL, 0) == ORE_OK &&
                  ore_scribe_ahead_finish_encode(sgpu, pcm, n_full, -1, NULL, NULL, 0) == ORE_OK,
              "ahead: gpu incremental-extend feed");
        ore_scribe_ahead_last(sgpu, &info);
        CHECK(info.fell_back == 0 && info.reused_frames > 0 && sgpu->timings.graphics,
              "ahead: gpu incremental-extend reused (fb=%d reused=%d)", info.fell_back, info.reused_frames);

        // Metal incremental mouth rows parity vs CPU incremental mouth rows.
        CHECK(ore_scribe_open_mouth_memory(sgpu, mi8.p, mi8.n, esha, &err) == ORE_OK &&
                  ore_scribe_ahead_begin(sgpu, 1.0f) == ORE_OK &&
                  ore_scribe_set_mouth(sgpu, mpics, mseen, P_pre) == ORE_OK &&
                  ore_scribe_ahead_feed(sgpu, pcm, n_pre, embA, fddt, 30) == ORE_OK &&
                  ore_scribe_set_mouth(sgpu, mpics, mseen, P_ful) == ORE_OK &&
                  ore_scribe_ahead_finish_encode(sgpu, pcm, n_full, -1, embA, fddt, 40) == ORE_OK,
              "ahead: gpu inc mouth");
        ore_scribe_ahead_last(sgpu, &info);
        CHECK(info.fell_back == 0 && info.reused_frames > 0 && sgpu->timings.graphics,
              "ahead: gpu inc mouth reused");
        diff2 = 0.0; ref2 = 0.0;
        for (size_t i = 0; i < n_snd; ++i) {
            const double d = (double) sgpu->sound[i] - (double) cpu_inc_mouth[i];
            diff2 += d * d;
            ref2 += (double) cpu_inc_mouth[i] * (double) cpu_inc_mouth[i];
        }
        CHECK(sqrt(diff2 / (ref2 + 1e-12)) < 4e-2,
              "ahead: gpu vs cpu inc mouth relL2=%.4f", sqrt(diff2 / (ref2 + 1e-12)));
        ore_scribe_set_mouth(sgpu, NULL, NULL, 0);
        ore_scribe_open_mouth(sgpu, NULL);
        ore_scribe_ahead_forget_slot(sgpu, 1);

        // Metal abort during feed.
        int gleft = 1;
        ore_scribe_set_abort(sgpu, ahead_abort_after_n, &gleft);
        CHECK(ore_scribe_ahead_begin(sgpu, 0.5f) == ORE_OK &&
                  ore_scribe_ahead_feed(sgpu, pcm, n_pre, NULL, NULL, 0) == ORE_ERR_ABORTED,
              "ahead: gpu feed abort");
        ore_scribe_set_abort(sgpu, NULL, NULL);
        CHECK(ore_scribe_ahead_finish(sgpu, pcm, n_full, -1, NULL, NULL, 0, "en") == ORE_OK,
              "ahead: gpu recover after abort");

        ore_scribe_trim(sgpu);
        free(ref_gpu);
        free(ref_txt_gpu);
    }
#endif

    ore_scribe_trim(scpu);
    free(cpu_inc_mouth);
    free(msflp);
    free(mseen);
    free(mpmod);
    free(mpics);
    free(mi8.p);
    free_synth_mouth(sm);
    free(cpu_inc_on);
    free(cpu_inc_off);
    free(ref_txt_cpu);
    free(ref_cpu);
    free(pcm2);
    free(pcm);
    free(lk_file.p);
    free_scribe_synth_lock(lk);
    ore_scribe_close(sgpu);
    ore_scribe_close(scpu);
    ore_scribe_model_close(m);
    free_network(w);
}

int main(int argc, char ** argv) {
    const char * path = argc > 1 ? argv[1] : "test_scribe.gguf";
    check_unpacking();
    check_splitting();
    check_network(path, ORE_T_F32, 0, "floats");
    check_network(path, ORE_T_F32, 1, "floats, other sizes");
    check_network(path, ORE_T_Q8_0, 0, "8 bits");
    check_network(path, ORE_T_Q3_K, 0, "3 bits");
    check_network(path, ORE_T_Q3_K, 1, "3 bits, other sizes");
    check_without_an_end(path);
    check_must_speak(path);
    check_voice_lock(path);
    check_mouth_adapter(path);
    check_ahead(path);
    network * w = make_writing_network(path, ORE_T_Q3_K, 0, 2);
    check_arguments(path, w);
    check_stops(path, w);
    check_memory(path, w);
    check_damage(path, w);
    free_network(w);
    // A fifth layer starts a second command buffer.
    w = make_writing_network(path, ORE_T_Q3_K, 0, 5);
    check_stops(path, w);
#if ORE_SCRIBE_METAL
    check_no_answer(path, w);
    check_lets_pass(path, w);
#endif
    free_network(w);
    remove(path);
    if (failures) {
        printf("%d checks failed\n", failures);
        return 1;
    }
#if ORE_SCRIBE_METAL
    // A Mac without a chip for it still passes, but nobody may take that for a test.
    printf(on_graphics ? "graphics processor: checked\n" : "graphics processor: NOT TRIED\n");
#endif
    printf("ok\n");
    return 0;
}
