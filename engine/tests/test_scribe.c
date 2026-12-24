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
#undef ore_alloc
#undef ore_qact_reserve
#undef calloc
#undef realloc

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
        const int least = 1 + ORE_MAX(0, count + 1 - (SCRIBE_AT_ONCE - from + 1) + SCRIBE_AT_ONCE - 1) / SCRIBE_AT_ONCE;
        CHECK(s->timings.rounds <= count + 1 && (kind != RIGHT || s->timings.rounds == least),
              "%s: expecting %d, %d pieces take %d rounds", what, kind, count, s->timings.rounds);
    }
    free(scores);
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
        const int count = s->timings.pieces;
        CHECK(count > 16 && count <= 33 + CLIP / 1000, "without an end: it stops after %d pieces", count);
        if (!count) break;
    }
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
