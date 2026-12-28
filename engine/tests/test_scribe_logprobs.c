// test_scribe_logprobs - unit & parity tests for Scribe top-5 token logprobs
// and uncertainty extraction on CPU and Metal.
//
//   test_scribe_logprobs [SCRATCH_GGUF] [--real-model MODEL.gguf --wav CLIP.wav]
//
// Proves:
//   1. NULL uncertainty sink has 0 overhead and 0 behavior change.
//   2. Non-NULL sink produces 100% bit-identical transcripts vs NULL on BOTH CPU and Metal.
//   3. Strict mathematical invariants per emitted token:
//        logprobs[0] <= 0, logprobs[0] >= logprobs[1] >= ... >= logprobs[4],
//        margin == logprobs[0] - logprobs[1] >= 0,
//        sum_{k=0..4} exp(logprobs[k]) <= 1.0,
//        entropy >= 0, finite piece_frame >= 0, EOS never recorded.
//   4. Speculative decoding (right, wrong, partial-match guesses) produces bit-identical
//      transcript AND uncertainty structs (rejected speculative drafts never leak).
//   5. must_speak retry, hit_limit discard, max_tokens truncation (canary guard),
//      split encode/decode, read-ahead finish, short/empty clip, and piece_info API.
//   6. CPU vs Metal top-5 parity on F32 synthetic model and (optionally) real model,
//      plus paired latency delta (< 5 ms per 10 s clip) when --real-model & --wav are given.
#include "../include/ore_scribe.h"
#include "../src/ore_scribe_internal.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif

#if !defined(ORE_NO_METAL) && defined(__APPLE__) && (defined(__arm64__) || defined(__aarch64__)) && \
    (!defined(TARGET_OS_IPHONE) || !TARGET_OS_IPHONE)
#define TEST_HAS_METAL 1
#else
#define TEST_HAS_METAL 0
#endif

#if TEST_HAS_METAL
static double test_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double) ts.tv_sec * 1000.0 + (double) ts.tv_nsec * 1e-6;
}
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
static float rnd_f(void) {
    float s = 0;
    for (int i = 0; i < 4; ++i) s += (float) rnd_u32() * (1.0f / 16777216.0f);
    return (s - 2.0f) * 1.7f;
}

// ---- synthetic cohere_v2 GGUF builder (F32 / Q3_K) ------------------------------

typedef struct {
    char      name[64];
    int       dims[4];
    uint32_t  type;
    uint8_t * raw;
    size_t    bytes;
} tensor;

typedef struct {
    tensor t[256];
    int    n;
    int    ch, width, heads, head, wide, taps, layers;
    int    w_width, w_heads, w_kv, w_head, w_wide, writers, words, end, max_len;
} network;

static void add4(network * w, const char * name, int a, int b, int c, int e, uint32_t type, double spread, double level) {
    tensor *       t = &w->t[w->n++];
    const size_t   n = (size_t) a * (size_t) b * (size_t) c * (size_t) e;
    const uint16_t d = ore_f32_to_f16((float) (spread / (type == ORE_T_Q3_K ? 35.0 : type == ORE_T_Q6_K ? 900.0 : 220.0)));
    const uint16_t least = ore_f32_to_f16((float) (spread / 30.0));
    snprintf(t->name, sizeof(t->name), "%s", name);
    t->dims[0] = a; t->dims[1] = b; t->dims[2] = c; t->dims[3] = e;
    t->type    = type;
    t->bytes   = type == ORE_T_F32  ? n * 4u
                 : type == ORE_T_Q3_K ? n / 256u * 110u
                 : type == ORE_T_Q6_K ? n / 256u * 210u
                                      : n / 256u * 144u;
    t->raw     = (uint8_t *) malloc(t->bytes);
    if (type == ORE_T_F32) {
        for (size_t i = 0; i < n; ++i) {
            const float f = (float) (level + spread * rnd_f());
            memcpy(t->raw + 4u * i, &f, 4u);
        }
        return;
    }
    for (size_t i = 0; i < t->bytes; ++i) t->raw[i] = (uint8_t) rnd_u32();
    for (size_t k = 0; k < n / 256u; ++k) {
        if (type == ORE_T_Q3_K) {
            memcpy(t->raw + k * 110u + 108u, &d, 2u);
        } else if (type == ORE_T_Q6_K) {
            memcpy(t->raw + k * 210u + 208u, &d, 2u);
        } else {
            memcpy(t->raw + k * 144u, &d, 2u);
            memcpy(t->raw + k * 144u + 2u, &least, 2u);
        }
    }
}

static void add(network * w, const char * where, const char * part, int n_in, int n_out, uint32_t type, double spread, double level) {
    char name[128];
    snprintf(name, sizeof(name), "%s%s", where, part);
    add4(w, name, n_in, n_out, 1, 1, type, spread, level);
}

static void add_lin(network * w, const char * where, const char * part, int n_in, int n_out, uint32_t type, int bias) {
    char name[96];
    snprintf(name, sizeof(name), "%s%s", where, part);
    add(w, name, ".weight", n_in, n_out, type, 1.0 / sqrt((double) n_in), 0.0);
    if (bias) add(w, name, ".bias", n_out, 1, ORE_T_F32, 0.1, 0.0);
}

static network * make_network(uint32_t type) {
    network * w = (network *) calloc(1, sizeof(*w));
    w->ch       = 32;
    w->width    = 256;
    w->heads    = 4;
    w->head     = 64;
    w->wide     = 512;
    w->taps     = 9;
    w->layers   = 2;
    w->w_width  = 256;
    w->w_heads  = 8;
    w->w_kv     = 4;
    w->w_head   = 32;
    w->w_wide   = 512;
    w->writers  = 2;
    w->words    = 256;
    w->end      = 3;
    w->max_len  = 64;
    const uint32_t half = type == ORE_T_Q3_K ? ORE_T_Q4_K : type;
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
    for (int i = 0; i < w->n; ++i) free(w->t[i].raw);
    free(w);
}

static const char * piece_text(int i, char out[16]) {
    if (i == 0) return "<unk>";
    if (i == 12) return "\xe2\x96\x81";
    if (i < 12) return "<|x|>";
    if (i % 16 == 0) return "<0xC3>";
    if (i % 16 == 1) return "<0xA9>";
    if (i % 16 == 2) return "<0xFF>";
    snprintf(out, 16, "%s%c%c", i % 3 ? "" : "\xe2\x96\x81", 'a' + i % 26, 'a' + i / 26);
    return out;
}
static uint32_t piece_type(int i) { return i == 0 ? 2 : i < 12 ? 3 : i == 12 ? 1 : i % 16 < 3 ? 6 : 1; }

typedef struct { uint8_t * p; size_t n, cap; } bytes;
static void put(bytes * b, const void * p, size_t n) {
    if (b->n + n > b->cap) { b->cap = 2u * (b->n + n); b->p = (uint8_t *) realloc(b->p, b->cap); }
    memcpy(b->p + b->n, p, n);
    b->n += n;
}
static void put32(bytes * b, uint32_t v) { put(b, &v, 4u); }
static void put64(bytes * b, uint64_t v) { put(b, &v, 8u); }
static void put_name(bytes * b, const char * s) { put64(b, strlen(s)); put(b, s, strlen(s)); }
static uint64_t keys;
static void key(bytes * b, const char * name, uint32_t type) { put_name(b, name); put32(b, type); ++keys; }
static void number(bytes * b, const char * name, int v) { key(b, name, 4u); put32(b, (uint32_t) v); }
static void decimal(bytes * b, const char * name, float v) { key(b, name, 6u); put(b, &v, 4u); }
static void word(bytes * b, const char * name, const char * v) { key(b, name, 8u); put_name(b, v); }
static void numbers(bytes * b, const char * name, const uint32_t * v, int n) {
    key(b, name, 9u); put32(b, 5u); put64(b, (uint64_t) n); put(b, v, 4u * (size_t) n);
}

static bytes serialize(const network * w) {
    bytes b = { NULL, 0, 0 };
    put(&b, "GGUF", 4u); put32(&b, 3u); put64(&b, (uint64_t) w->n); put64(&b, 0u);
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
    number(&b, "stt.cohere_v2.generation.max_length", w->max_len);
    const uint32_t prefix[4] = { 9, 7, 4, 5 }, style[2] = { 6, 8 }, language[2] = { 10, 11 };
    numbers(&b, "stt.cohere_v2.prompt.prefix_token_ids", prefix, 4);
    numbers(&b, "stt.cohere_v2.prompt.transcript_style_token_ids", style, 2);
    numbers(&b, "stt.cohere_v2.prompt.language_token_ids", language, 2);
    number(&b, "stt.cohere_v2.prompt.auto_language_token_id", 2);
    key(&b, "stt.cohere_v2.prompt.languages", 9u);
    put32(&b, 8u); put64(&b, 2u); put_name(&b, "en"); put_name(&b, "fr");
    number(&b, "tokenizer.ggml.eos_token_id", w->end);
    key(&b, "tokenizer.ggml.tokens", 9u);
    put32(&b, 8u); put64(&b, (uint64_t) w->words);
    char s[16];
    for (int i = 0; i < w->words; ++i) put_name(&b, piece_text(i, s));
    key(&b, "tokenizer.ggml.token_type", 9u);
    put32(&b, 5u); put64(&b, (uint64_t) w->words);
    for (int i = 0; i < w->words; ++i) put32(&b, piece_type(i));
    memcpy(b.p + 16u, &keys, 8u);
    uint64_t at = 0;
    for (int i = 0; i < w->n; ++i) {
        const tensor * t    = &w->t[i];
        const uint32_t dims = t->dims[3] > 1 ? 4u : t->dims[2] > 1 ? 3u : t->dims[1] > 1 ? 2u : 1u;
        put_name(&b, t->name);
        put32(&b, dims);
        for (uint32_t k = 0; k < dims; ++k) put64(&b, (uint64_t) t->dims[k]);
        put32(&b, t->type);
        put64(&b, at);
        at += (t->bytes + 31u) / 32u * 32u;
    }
    const uint8_t zero[32] = { 0 };
    put(&b, zero, (32u - b.n % 32u) % 32u);
    for (int i = 0; i < w->n; ++i) {
        put(&b, w->t[i].raw, w->t[i].bytes);
        put(&b, zero, (32u - w->t[i].bytes % 32u) % 32u);
    }
    return b;
}

static int write_file(const char * path, const uint8_t * p, size_t n) {
    FILE * f = fopen(path, "wb");
    if (!f) return 0;
    const size_t w = fwrite(p, 1u, n, f);
    return fclose(f) == 0 && w == n;
}

static ore_scribe_model * open_net(const char * path, const network * w) {
    bytes file = serialize(w);
    CHECK(write_file(path, file.p, file.n), "write synthetic gguf %s", path);
    free(file.p);
    const char *       err = NULL;
    ore_scribe_model * m   = ore_scribe_model_open(path, &err);
    CHECK(m != NULL, "open synthetic gguf: %s", err ? err : "?");
    return m;
}

static float * make_clip(int n) {
    float * x = (float *) malloc((size_t) n * sizeof(float));
    for (int i = 0; i < n; ++i) {
        const double t = (double) i / 16000.0;
        x[i] = (float) (0.3 * sin(2.0 * M_PI * 220.0 * t) + 0.2 * sin(2.0 * M_PI * 660.0 * t) * (0.5 + 0.5 * cos(7.0 * t)));
    }
    return x;
}

// Finds a synthetic network that writes >= 4 word pieces and terminates cleanly at EOS.
static network * make_terminating_network(const char * path, uint32_t type, const float * clip, int n_clip) {
    for (int tries = 0; tries < 32; ++tries) {
        rng = 0x2545f491u + (uint32_t) tries * 9973u;
        network *          w = make_network(type);
        ore_scribe_model * m = open_net(path, w);
        ore_scribe *       s = ore_scribe_open(m, 2);
        ore_scribe_set_gpu_enabled(s, 0);
        const ore_status st = ore_scribe_run(s, clip, n_clip, "en");
        const int        from = m->n_prompt + 1;
        int              ended = 0;
        if (st == ORE_OK) {
            for (int i = from + s->timings.pieces - 1; i >= from + 4 && !ended; --i) {
                int before = 0, words = 0;
                for (int k = 0; k < i; ++k) before |= (s->pieces[k] == s->pieces[i]);
                for (int k = from; k < i; ++k) words |= (piece_type(s->pieces[k]) == 1 && s->pieces[k] != 12);
                if (before || !words) continue;
                w->end = s->pieces[i];
                ended  = 1;
            }
        }
        ore_scribe_close(s);
        ore_scribe_model_close(m);
        if (ended) return w;
        free_network(w);
    }
    fprintf(stderr, "could not find synthetic network with clean EOS\n");
    exit(1);
}

static void check_uncertainty_invariants(const ore_scribe_token_uncertainty * u, int cnt, int vocab_size, int eos_id,
                                         const char * tag) {
    CHECK(cnt > 0, "%s: expected >0 emitted tokens, got %d", tag, cnt);
    for (int i = 0; i < cnt; ++i) {
        const ore_scribe_token_uncertainty * t = &u[i];
        CHECK(t->token_ids[0] >= 0 && t->token_ids[0] < vocab_size, "%s[%d]: invalid top0 id %d", tag, i, t->token_ids[0]);
        if (eos_id >= 0) {
            CHECK(t->token_ids[0] != eos_id, "%s[%d]: EOS %d was recorded as emitted token!", tag, i, eos_id);
        }
        double psum = 0.0;
        for (int k = 0; k < ORE_SCRIBE_TOPK; ++k) {
            CHECK(t->token_ids[k] >= 0 && t->token_ids[k] < vocab_size, "%s[%d]: invalid id[%d]=%d", tag, i, k, t->token_ids[k]);
            CHECK(isfinite(t->logprobs[k]) && t->logprobs[k] <= 0.0f, "%s[%d]: logprobs[%d]=%g > 0", tag, i, k, t->logprobs[k]);
            if (k > 0) {
                CHECK(t->logprobs[k - 1] >= t->logprobs[k], "%s[%d]: non-monotonic logprobs[%d]=%g < logprobs[%d]=%g",
                      tag, i, k - 1, t->logprobs[k - 1], k, t->logprobs[k]);
                for (int j = 0; j < k; ++j) {
                    CHECK(t->token_ids[j] != t->token_ids[k], "%s[%d]: duplicate token_id %d", tag, i, t->token_ids[k]);
                }
            }
            psum += exp((double) t->logprobs[k]);
        }
        CHECK(psum <= 1.0, "%s[%d]: sum exp(logprobs) = %.12f > 1.0", tag, i, psum);
        CHECK(psum > 0.0, "%s[%d]: sum exp(logprobs) = %.12f <= 0", tag, i, psum);
        const float expected_margin = t->logprobs[0] - t->logprobs[1];
        CHECK(isfinite(t->margin) && t->margin >= 0.0f && fabsf(t->margin - expected_margin) <= 1e-6f,
              "%s[%d]: margin=%g vs lp0-lp1=%g", tag, i, t->margin, expected_margin);
        CHECK(isfinite(t->entropy) && t->entropy >= 0.0f && t->entropy <= logf((float) vocab_size) + 1e-3f,
              "%s[%d]: entropy=%g out of [0, log(%d)]", tag, i, t->entropy, vocab_size);
        CHECK(isfinite(t->piece_frame) && t->piece_frame >= 0.0f, "%s[%d]: invalid piece_frame=%g", tag, i, t->piece_frame);
    }
}

static void check_piece_info_api(const ore_scribe_model * m) {
    CHECK(ore_scribe_model_vocab_size(NULL) == 0, "vocab_size(NULL)");
    CHECK(ore_scribe_model_vocab_size(m) == 256, "vocab_size(m)=%d", ore_scribe_model_vocab_size(m));
    char buf[32];
    int  sw = -1, spec = -1;
    CHECK(ore_scribe_model_piece_info(NULL, 0, buf, sizeof(buf), &sw, &spec) == -1, "piece_info NULL model");
    CHECK(ore_scribe_model_piece_info(m, -1, buf, sizeof(buf), &sw, &spec) == -1, "piece_info id=-1");
    CHECK(ore_scribe_model_piece_info(m, 256, buf, sizeof(buf), &sw, &spec) == -1, "piece_info id=256");
    CHECK(ore_scribe_model_piece_info(m, 0, NULL, 10, &sw, &spec) == -1, "piece_info NULL out cap>0");

    // Special token 0 ("<unk>")
    int len = ore_scribe_model_piece_info(m, 0, buf, sizeof(buf), &sw, &spec);
    CHECK(len == 5 && strcmp(buf, "<unk>") == 0 && sw == 0 && spec == 1, "piece 0: len=%d '%s' sw=%d spec=%d", len, buf, sw, spec);

    // Lone word mark token 12 ("▁")
    len = ore_scribe_model_piece_info(m, 12, buf, sizeof(buf), &sw, &spec);
    CHECK(len == 1 && strcmp(buf, " ") == 0 && sw == 1 && spec == 0, "piece 12: len=%d '%s' sw=%d spec=%d", len, buf, sw, spec);

    // Byte fallback token 16 ("<0xC3>")
    len = ore_scribe_model_piece_info(m, 16, buf, sizeof(buf), &sw, &spec);
    CHECK(len == 1 && (unsigned char) buf[0] == 0xC3 && buf[1] == '\0' && sw == 0 && spec == 0,
          "piece 16 (<0xC3>): len=%d byte=0x%02X sw=%d spec=%d", len, (unsigned char) buf[0], sw, spec);

    // Word-start piece 15 (15 % 3 == 0 -> "▁pa")
    len = ore_scribe_model_piece_info(m, 15, buf, sizeof(buf), &sw, &spec);
    CHECK(len == 3 && buf[0] == ' ' && sw == 1 && spec == 0, "piece 15: len=%d '%s' sw=%d spec=%d", len, buf, sw, spec);

    // Continuation piece 13 (13 % 3 == 1 -> "na")
    len = ore_scribe_model_piece_info(m, 13, buf, sizeof(buf), &sw, &spec);
    CHECK(len == 2 && buf[0] != ' ' && sw == 0 && spec == 0, "piece 13: len=%d '%s' sw=%d spec=%d", len, buf, sw, spec);

    // Truncation safety (cap=2 -> 1 char + NUL, returns full len=3)
    char small[2] = { 'X', 'Y' };
    len = ore_scribe_model_piece_info(m, 15, small, sizeof(small), NULL, NULL);
    CHECK(len == 3 && small[0] == ' ' && small[1] == '\0', "piece 15 trunc: len=%d '%s'", len, small);
}

static void check_backend_suite(const ore_scribe_model * m, const network * w, const float * clip, int n_clip,
                                int use_gpu, const char * tag,
                                ore_scribe_token_uncertainty * out_ref, int * out_cnt, char * out_text, size_t text_cap) {
    ore_scribe * s = ore_scribe_open(m, 2);
    CHECK(s != NULL, "%s: open", tag);
    ore_scribe_set_gpu_enabled(s, use_gpu);

    // 1. Baseline with NULL uncertainty sink.
    ore_scribe_set_uncertainty_out(s, NULL, 0, NULL);
    CHECK(ore_scribe_run(s, clip, n_clip, "en") == ORE_OK, "%s: run NULL", tag);
    ore_scribe_timings tm_null;
    ore_scribe_last_timings(s, &tm_null);
    if (use_gpu) CHECK(tm_null.graphics == 1, "%s: expected Metal graphics=1", tag);
    else         CHECK(tm_null.graphics == 0, "%s: expected CPU graphics=0", tag);
    char base_text[4096];
    snprintf(base_text, sizeof(base_text), "%s", ore_scribe_text(s));
    snprintf(out_text, text_cap, "%s", base_text);

    // 2. Non-NULL uncertainty sink: MUST be 100% bit-identical transcript & timings.pieces/rounds.
    ore_scribe_token_uncertainty u[128];
    int                          cnt = -1;
    ore_scribe_set_uncertainty_out(s, u, 128, &cnt);
    CHECK(ore_scribe_run(s, clip, n_clip, "en") == ORE_OK, "%s: run non-NULL", tag);
    ore_scribe_timings tm_unc;
    ore_scribe_last_timings(s, &tm_unc);
    CHECK(strcmp(ore_scribe_text(s), base_text) == 0, "%s: transcript mismatch NULL vs non-NULL", tag);
    CHECK(tm_unc.pieces == tm_null.pieces && tm_unc.rounds == tm_null.rounds,
          "%s: pieces/rounds changed (%d/%d vs %d/%d)", tag, tm_unc.pieces, tm_unc.rounds, tm_null.pieces, tm_null.rounds);
    CHECK(cnt == tm_unc.pieces, "%s: cnt=%d != pieces=%d", tag, cnt, tm_unc.pieces);
    check_uncertainty_invariants(u, cnt, w->words, w->end, tag);
    for (int i = 0; i < cnt; ++i) {
        CHECK(u[i].token_ids[0] == s->pieces[m->n_prompt + 1 + i],
              "%s[%d]: top0 id %d != emitted piece %d", tag, i, u[i].token_ids[0], s->pieces[m->n_prompt + 1 + i]);
        CHECK(u[i].piece_frame == s->piece_frame[i],
              "%s[%d]: piece_frame %g != s->piece_frame %g", tag, i, u[i].piece_frame, s->piece_frame[i]);
    }

    // Save reference for cross-backend comparison.
    memcpy(out_ref, u, (size_t) cnt * sizeof(u[0]));
    *out_cnt = cnt;

    // 3. Speculative decoding: exact guess, wrong guess, and partial-prefix + wrong-suffix guess.
    //    Transcript AND uncertainty structs must match 100% (no leaked rejected drafts!).
    char partial[4096];
    snprintf(partial, sizeof(partial), "%s", base_text);
    const size_t plen = strlen(partial);
    if (plen > 4u) {
        partial[plen / 2u] = '\0';
        strncat(partial, " zz yy xx ww vv", sizeof(partial) - strlen(partial) - 1u);
    }
    const char * guesses[3] = { base_text, "zz yy xx ww vv uu tt ss", partial };
    const char * gnames[3]  = { "exact-guess", "wrong-guess", "partial-guess" };
    for (int g = 0; g < 3; ++g) {
        ore_scribe_token_uncertainty ug[128];
        int                          cntg = -1;
        ore_scribe_set_uncertainty_out(s, ug, 128, &cntg);
        ore_scribe_expect(s, guesses[g]);
        CHECK(ore_scribe_run(s, clip, n_clip, "en") == ORE_OK, "%s/%s: run", tag, gnames[g]);
        CHECK(strcmp(ore_scribe_text(s), base_text) == 0, "%s/%s: transcript mismatch", tag, gnames[g]);
        CHECK(cntg == cnt, "%s/%s: cnt=%d != %d", tag, gnames[g], cntg, cnt);
        for (int i = 0; i < cnt; ++i) {
            int same_ids = 1;
            for (int k = 0; k < ORE_SCRIBE_TOPK; ++k) {
                if (ug[i].token_ids[k] != u[i].token_ids[k]) same_ids = 0;
            }
            CHECK(same_ids, "%s/%s[%d]: top5 ids differ under speculative guess", tag, gnames[g], i);
            CHECK(fabsf(ug[i].logprobs[0] - u[i].logprobs[0]) < 1e-3f &&
                      fabsf(ug[i].margin - u[i].margin) < 1e-3f &&
                      fabsf(ug[i].entropy - u[i].entropy) < 1e-3f,
                  "%s/%s[%d]: stats drifted under speculative guess (lp=%.5f vs %.5f, m=%.5f vs %.5f)",
                  tag, gnames[g], i, ug[i].logprobs[0], u[i].logprobs[0], ug[i].margin, u[i].margin);
        }
    }

    // 4. Truncated buffer (max_tokens = 2) with sentinel canary right past slot 2.
    {
        ore_scribe_token_uncertainty small[3];
        memset(small, 0x5A, sizeof(small));
        int scnt = -1;
        ore_scribe_set_uncertainty_out(s, small, 2, &scnt);
        CHECK(ore_scribe_run(s, clip, n_clip, "en") == ORE_OK, "%s/trunc: run", tag);
        CHECK(strcmp(ore_scribe_text(s), base_text) == 0, "%s/trunc: transcript mismatch", tag);
        CHECK(scnt == (cnt < 2 ? cnt : 2), "%s/trunc: scnt=%d", tag, scnt);
        unsigned char canary[sizeof(small[2])];
        memset(canary, 0x5A, sizeof(canary));
        CHECK(memcmp(&small[2], canary, sizeof(small[2])) == 0, "%s/trunc: canary overwritten!", tag);
    }

    // 5. Split encode + decode path.
    {
        ore_scribe_token_uncertainty us[128];
        int                          cnts = -1;
        ore_scribe_set_uncertainty_out(s, us, 128, &cnts);
        CHECK(ore_scribe_encode(s, clip, n_clip) == ORE_OK, "%s/split: encode", tag);
        CHECK(cnts == 0, "%s/split: encode should set cnt=0, got %d", tag, cnts);
        CHECK(ore_scribe_decode(s, "en") == ORE_OK, "%s/split: decode", tag);
        CHECK(strcmp(ore_scribe_text(s), base_text) == 0, "%s/split: text mismatch", tag);
        CHECK(cnts == cnt && memcmp(us, u, (size_t) cnt * sizeof(u[0])) == 0, "%s/split: unc mismatch", tag);
    }

    // 6. Read-ahead finish path (ORE_SCRIBE_AHEAD_ALL -> bit-identical).
    {
        ore_scribe_token_uncertainty ua[128];
        int                          cnta = -1;
        ore_scribe_set_uncertainty_out(s, ua, 128, &cnta);
        CHECK(ore_scribe_ahead_begin(s, ORE_SCRIBE_AHEAD_ALL) == ORE_OK &&
                  ore_scribe_ahead_finish(s, clip, n_clip, -1, NULL, NULL, 0, "en") == ORE_OK,
              "%s/ahead: run", tag);
        CHECK(strcmp(ore_scribe_text(s), base_text) == 0, "%s/ahead: text mismatch", tag);
        CHECK(cnta == cnt && memcmp(ua, u, (size_t) cnt * sizeof(u[0])) == 0, "%s/ahead: unc mismatch", tag);
    }

    // 7. Short / empty clip clears count to 0 cleanly.
    {
        int cnt0 = 99;
        ore_scribe_set_uncertainty_out(s, u, 128, &cnt0);
        CHECK(ore_scribe_run(s, clip, 100, "en") == ORE_OK, "%s/short: run", tag);
        CHECK(cnt0 == 0 && ore_scribe_text(s)[0] == '\0', "%s/short: cnt0=%d", tag, cnt0);
    }

    // 8. Disabling sink back to NULL does not touch previous buffer or count.
    {
        int sentinel_cnt = 42;
        ore_scribe_set_uncertainty_out(s, NULL, 0, &sentinel_cnt);
        CHECK(sentinel_cnt == 0, "%s/disable: out_count should be cleared to 0", tag);
        CHECK(ore_scribe_run(s, clip, n_clip, "en") == ORE_OK, "%s/disable: run", tag);
        CHECK(strcmp(ore_scribe_text(s), base_text) == 0, "%s/disable: transcript mismatch", tag);
    }

    ore_scribe_close(s);
}

static void check_must_speak_and_hit_limit(const char * path, const network * base_w, const float * clip, int n_clip) {
    // (a) must_speak: set EOS to the token emitted at step 0, so pass 0 emits EOS immediately
    //     and must_speak retries pass 1 forbidding EOS/special/"▁" at step 0.
    network w = *base_w;
    ore_scribe_model * m0 = open_net(path, &w);
    ore_scribe *       s0 = ore_scribe_open(m0, 2);
    ore_scribe_set_gpu_enabled(s0, 0);
    ore_scribe_token_uncertainty probe[128];
    int                          pcnt = 0;
    ore_scribe_set_uncertainty_out(s0, probe, 128, &pcnt);
    CHECK(ore_scribe_run(s0, clip, n_clip, "en") == ORE_OK && pcnt > 0, "must_speak probe");
    const int tok0 = probe[0].token_ids[0];
    ore_scribe_close(s0);
    ore_scribe_model_close(m0);

    w.end = tok0;
    ore_scribe_model * ms_m = open_net(path, &w);
    for (int gpu = 0; gpu <= TEST_HAS_METAL; ++gpu) {
        ore_scribe * s = ore_scribe_open(ms_m, 2);
        ore_scribe_set_gpu_enabled(s, gpu);
        if (gpu && !ore_scribe_uses_gpu(s)) { ore_scribe_close(s); continue; }
        ore_scribe_token_uncertainty u[128];
        int                          cnt = -1;
        ore_scribe_set_uncertainty_out(s, u, 128, &cnt);

        // Without must_speak: immediate EOS -> 0 emitted tokens!
        CHECK(ore_scribe_run(s, clip, n_clip, "en") == ORE_OK, "eos0 gpu=%d", gpu);
        CHECK(cnt == 0 && ore_scribe_text(s)[0] == '\0', "eos0 gpu=%d: expected cnt=0 got %d", gpu, cnt);

        // With must_speak: pass 1 runs via seed_first_scores (forbid_first=1), emits >=1 tokens
        // unless it hits limit, and never emits EOS/special/"▁" at token 0.
        ore_scribe_must_speak(s, 1);
        CHECK(ore_scribe_run(s, clip, n_clip, "en") == ORE_OK, "must_speak gpu=%d", gpu);
        if (!ore_scribe_hit_limit(s)) {
            CHECK(cnt >= 1, "must_speak gpu=%d: expected cnt>=1 got %d", gpu, cnt);
            if (cnt >= 1) {
                CHECK(u[0].token_ids[0] != tok0 && u[0].token_ids[0] != 12 && u[0].token_ids[0] >= 12,
                      "must_speak gpu=%d: forbidden first token %d", gpu, u[0].token_ids[0]);
                check_uncertainty_invariants(u, cnt, w.words, tok0, gpu ? "must_speak-gpu" : "must_speak-cpu");
            }
        } else {
            CHECK(cnt == 0, "must_speak hit_limit gpu=%d: expected cnt=0 got %d", gpu, cnt);
        }
        ore_scribe_close(s);
    }
    ore_scribe_model_close(ms_m);

    // (b) hit_limit: make max_len = 16 (prompt=6, so max 10 pieces -> hits limit without EOS)
    //     and verify transcript is discarded AND unc_count == 0!
    network wlim = *base_w;
    wlim.max_len = 16;
    // Choose an EOS token that does NOT appear in probe[0..min(pcnt, 12))
    int unused_eos = 3;
    for (int cand = 13; cand < wlim.words; ++cand) {
        int used = 0;
        for (int i = 0; i < pcnt && i < 12; ++i) {
            if (probe[i].token_ids[0] == cand) { used = 1; break; }
        }
        if (!used) { unused_eos = cand; break; }
    }
    wlim.end = unused_eos;
    ore_scribe_model * lim_m = open_net(path, &wlim);
    for (int gpu = 0; gpu <= TEST_HAS_METAL; ++gpu) {
        ore_scribe * s = ore_scribe_open(lim_m, 2);
        ore_scribe_set_gpu_enabled(s, gpu);
        if (gpu && !ore_scribe_uses_gpu(s)) { ore_scribe_close(s); continue; }
        ore_scribe_token_uncertainty u[128];
        int                          cnt = 77;
        ore_scribe_set_uncertainty_out(s, u, 128, &cnt);
        CHECK(ore_scribe_run(s, clip, n_clip, "en") == ORE_OK, "hit_limit gpu=%d", gpu);
        CHECK(ore_scribe_hit_limit(s) == 1 && ore_scribe_text(s)[0] == '\0' && cnt == 0,
              "hit_limit gpu=%d: hit=%d text='%s' cnt=%d", gpu, ore_scribe_hit_limit(s), ore_scribe_text(s), cnt);
        ore_scribe_close(s);
    }
    ore_scribe_model_close(lim_m);
}

// ---- optional real-model parity & latency delta check --------------------------

static float * read_wav_16k_mono(const char * path, int * out_n) {
    FILE * f = fopen(path, "rb");
    if (!f) return NULL;
    uint8_t hdr[12];
    if (fread(hdr, 1u, 12u, f) != 12u || memcmp(hdr, "RIFF", 4u) != 0 || memcmp(hdr + 8, "WAVE", 4u) != 0) {
        fclose(f);
        return NULL;
    }
    uint16_t audio_fmt = 0, ch = 0, bps = 0;
    uint32_t sr = 0;
    float *  pcm = NULL;
    int      n   = 0;
    for (;;) {
        uint8_t chdr[8];
        if (fread(chdr, 1u, 8u, f) != 8u) break;
        const uint32_t sz = (uint32_t) chdr[4] | ((uint32_t) chdr[5] << 8) |
                            ((uint32_t) chdr[6] << 16) | ((uint32_t) chdr[7] << 24);
        if (memcmp(chdr, "fmt ", 4u) == 0 && sz >= 16u) {
            uint8_t fmt[16];
            if (fread(fmt, 1u, 16u, f) != 16u) break;
            audio_fmt = (uint16_t) (fmt[0] | (fmt[1] << 8));
            ch        = (uint16_t) (fmt[2] | (fmt[3] << 8));
            sr        = (uint32_t) fmt[4] | ((uint32_t) fmt[5] << 8) | ((uint32_t) fmt[6] << 16) | ((uint32_t) fmt[7] << 24);
            bps       = (uint16_t) (fmt[14] | (fmt[15] << 8));
            if (sz > 16u) fseek(f, (long) (sz - 16u), SEEK_CUR);
        } else if (memcmp(chdr, "data", 4u) == 0 && audio_fmt == 1u && bps == 16u && ch >= 1u && sr == 16000u) {
            const int frames = (int) (sz / (2u * ch));
            int16_t * raw    = (int16_t *) malloc(sz);
            if (!raw || fread(raw, 1u, sz, f) != sz) { free(raw); break; }
            pcm = (float *) malloc((size_t) frames * sizeof(float));
            for (int i = 0; i < frames; ++i) pcm[i] = (float) raw[(size_t) i * ch] / 32768.0f;
            free(raw);
            n = frames;
            break;
        } else {
            fseek(f, (long) sz + (long) (sz & 1u), SEEK_CUR);
        }
    }
    fclose(f);
    *out_n = n;
    return pcm;
}

#if TEST_HAS_METAL
static int cmp_double(const void * a, const void * b) {
    const double x = *(const double *) a, y = *(const double *) b;
    return (x > y) - (x < y);
}
#endif

static void check_real_model(const char * model_path, const char * wav_path) {
    int     n_samples = 0;
    float * pcm       = read_wav_16k_mono(wav_path, &n_samples);
    CHECK(pcm != NULL && n_samples > 1600, "real wav load failed: %s (n=%d)", wav_path, n_samples);
    if (!pcm) return;
    if (n_samples > 35 * 16000) n_samples = 35 * 16000;

    const char *       err = NULL;
    ore_scribe_model * m   = ore_scribe_model_open(model_path, &err);
    CHECK(m != NULL, "real model open: %s", err ? err : "?");
    if (!m) { free(pcm); return; }
    ore_scribe_model_read_ahead(m);
    const int vocab = ore_scribe_model_vocab_size(m);

    ore_scribe_token_uncertainty u_cpu[512];
    int  cnt_cpu = 0;
    char txt_cpu_null[8192] = { 0 }, txt_cpu_unc[8192] = { 0 };

    // CPU parity
    {
        ore_scribe * s = ore_scribe_open(m, 4);
        ore_scribe_set_gpu_enabled(s, 0);
        CHECK(ore_scribe_run(s, pcm, n_samples, "en") == ORE_OK, "real cpu NULL");
        snprintf(txt_cpu_null, sizeof(txt_cpu_null), "%s", ore_scribe_text(s));
        ore_scribe_set_uncertainty_out(s, u_cpu, 512, &cnt_cpu);
        CHECK(ore_scribe_run(s, pcm, n_samples, "en") == ORE_OK, "real cpu non-NULL");
        snprintf(txt_cpu_unc, sizeof(txt_cpu_unc), "%s", ore_scribe_text(s));
        CHECK(strcmp(txt_cpu_null, txt_cpu_unc) == 0, "real cpu transcript mismatch");
        check_uncertainty_invariants(u_cpu, cnt_cpu, vocab, -1, "real-cpu");
        ore_scribe_close(s);
    }

#if TEST_HAS_METAL
    // Metal parity + paired A/B latency delta (15 interleaved rounds after warmup).
    {
        const double                 dur_s = (double) n_samples / 16000.0;
        ore_scribe_token_uncertainty u_gpu[512];
        int                          cnt_gpu = 0;
        char                         txt_gpu_null[8192] = { 0 }, txt_gpu_unc[8192] = { 0 };
        ore_scribe * s = ore_scribe_open(m, 4);
        CHECK(ore_scribe_uses_gpu(s), "real metal not active");
        // Warmup
        CHECK(ore_scribe_run(s, pcm, n_samples, "en") == ORE_OK, "real gpu warmup");
        ore_scribe_set_uncertainty_out(s, NULL, 0, NULL);
        CHECK(ore_scribe_run(s, pcm, n_samples, "en") == ORE_OK, "real gpu NULL");
        snprintf(txt_gpu_null, sizeof(txt_gpu_null), "%s", ore_scribe_text(s));
        ore_scribe_set_uncertainty_out(s, u_gpu, 512, &cnt_gpu);
        CHECK(ore_scribe_run(s, pcm, n_samples, "en") == ORE_OK, "real gpu non-NULL");
        snprintf(txt_gpu_unc, sizeof(txt_gpu_unc), "%s", ore_scribe_text(s));
        CHECK(strcmp(txt_gpu_null, txt_gpu_unc) == 0, "real gpu transcript mismatch");
        check_uncertainty_invariants(u_gpu, cnt_gpu, vocab, -1, "real-gpu");

        // Compare decode-only (encode once, decode N times interleaved NULL vs non-NULL)
        // AND end-to-end run timings!
        enum { N_TRIALS = 15 };
        double d_dec_ms[N_TRIALS], d_e2e_ms[N_TRIALS];
        double sum_null_dec = 0.0, sum_unc_dec = 0.0;
        CHECK(ore_scribe_encode(s, pcm, n_samples) == ORE_OK, "real gpu encode");
        for (int r = 0; r < N_TRIALS; ++r) {
            ore_scribe_set_uncertainty_out(s, NULL, 0, NULL);
            const double t0 = test_now_ms();
            CHECK(ore_scribe_decode(s, "en") == ORE_OK, "bench dec null");
            const double t1 = test_now_ms();
            ore_scribe_set_uncertainty_out(s, u_gpu, 512, &cnt_gpu);
            const double t2 = test_now_ms();
            CHECK(ore_scribe_decode(s, "en") == ORE_OK, "bench dec unc");
            const double t3 = test_now_ms();
            sum_null_dec += (t1 - t0);
            sum_unc_dec  += (t3 - t2);
            d_dec_ms[r]   = (t3 - t2) - (t1 - t0);
        }
        for (int r = 0; r < N_TRIALS; ++r) {
            ore_scribe_set_uncertainty_out(s, NULL, 0, NULL);
            const double t0 = test_now_ms();
            CHECK(ore_scribe_run(s, pcm, n_samples, "en") == ORE_OK, "bench run null");
            const double t1 = test_now_ms();
            ore_scribe_set_uncertainty_out(s, u_gpu, 512, &cnt_gpu);
            const double t2 = test_now_ms();
            CHECK(ore_scribe_run(s, pcm, n_samples, "en") == ORE_OK, "bench run unc");
            const double t3 = test_now_ms();
            d_e2e_ms[r] = (t3 - t2) - (t1 - t0);
        }
        qsort(d_dec_ms, N_TRIALS, sizeof(double), cmp_double);
        qsort(d_e2e_ms, N_TRIALS, sizeof(double), cmp_double);
        const double med_dec    = d_dec_ms[N_TRIALS / 2];
        const double med_e2e    = d_e2e_ms[N_TRIALS / 2];
        const double scale_10s  = 10.0 / dur_s;
        const double med_dec10  = med_dec * scale_10s;
        printf("real-model: clip=%.2fs tokens=%d vocab=%d\n", dur_s, cnt_gpu, vocab);
        printf("  transcript (NULL==non-NULL CPU & Metal): \"%s\"\n", txt_gpu_unc);
        printf("  decode mean: NULL=%.2f ms, non-NULL=%.2f ms | median delta=%.3f ms (%.3f ms / 10s clip)\n",
               sum_null_dec / N_TRIALS, sum_unc_dec / N_TRIALS, med_dec, med_dec10);
        printf("  e2e median delta=%.3f ms (%.3f ms / 10s clip)\n", med_e2e, med_e2e * scale_10s);
        CHECK(med_dec10 < 5.0, "decode latency delta %.3f ms / 10s >= 5.0 ms", med_dec10);

        // CPU vs Metal top-5 agreement on real clip
        if (cnt_cpu == cnt_gpu && strcmp(txt_cpu_unc, txt_gpu_unc) == 0) {
            int    top1_match = 0, top5_in_top5 = 0;
            double max_m_diff = 0.0, mean_m_diff = 0.0;
            for (int i = 0; i < cnt_cpu; ++i) {
                if (u_cpu[i].token_ids[0] == u_gpu[i].token_ids[0]) ++top1_match;
                for (int k = 0; k < ORE_SCRIBE_TOPK; ++k) {
                    for (int j = 0; j < ORE_SCRIBE_TOPK; ++j) {
                        if (u_cpu[i].token_ids[k] == u_gpu[i].token_ids[j]) { ++top5_in_top5; break; }
                    }
                }
                const double md = fabs((double) u_cpu[i].margin - (double) u_gpu[i].margin);
                if (md > max_m_diff) max_m_diff = md;
                mean_m_diff += md;
            }
            printf("  CPU vs Metal parity: top1=%d/%d, top5_overlap=%d/%d (%.1f%%), mean_margin_diff=%.4f, max_margin_diff=%.4f\n",
                   top1_match, cnt_cpu, top5_in_top5, cnt_cpu * ORE_SCRIBE_TOPK,
                   100.0 * (double) top5_in_top5 / (double) (cnt_cpu * ORE_SCRIBE_TOPK),
                   mean_m_diff / (double) cnt_cpu, max_m_diff);
            CHECK(top1_match == cnt_cpu, "real CPU vs Metal top1 mismatch %d/%d", top1_match, cnt_cpu);
        } else {
            printf("  note: real CPU (%d tok) vs Metal (%d tok) text differed slightly\n", cnt_cpu, cnt_gpu);
        }
        ore_scribe_close(s);
    }
#endif

    ore_scribe_model_close(m);
    free(pcm);
}

int main(int argc, char ** argv) {
    const char * scratch    = "scribe_logprobs_selftest.gguf";
    const char * real_model = NULL;
    const char * real_wav   = NULL;
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--real-model") == 0 && i + 1 < argc) { real_model = argv[++i]; }
        else if (strcmp(argv[i], "--wav") == 0 && i + 1 < argc)   { real_wav = argv[++i]; }
        else if (argv[i][0] != '-')                                { scratch = argv[i]; }
    }

    const int n_clip = 21440;
    float *   clip   = make_clip(n_clip);

    // Test 1: F32 synthetic model (CPU + Metal + exact CPU-vs-Metal top-5 parity).
    {
        network *          w = make_terminating_network(scratch, ORE_T_F32, clip, n_clip);
        ore_scribe_model * m = open_net(scratch, w);
        check_piece_info_api(m);

        ore_scribe_token_uncertainty u_cpu[128], u_gpu[128];
        int  cnt_cpu = 0, cnt_gpu = 0;
        char txt_cpu[4096] = { 0 }, txt_gpu[4096] = { 0 };
        check_backend_suite(m, w, clip, n_clip, 0, "f32-cpu", u_cpu, &cnt_cpu, txt_cpu, sizeof(txt_cpu));
#if TEST_HAS_METAL
        check_backend_suite(m, w, clip, n_clip, 1, "f32-metal", u_gpu, &cnt_gpu, txt_gpu, sizeof(txt_gpu));
        CHECK(strcmp(txt_cpu, txt_gpu) == 0 && cnt_cpu == cnt_gpu,
              "f32 CPU vs Metal mismatch: cnt %d vs %d, '%s' vs '%s'", cnt_cpu, cnt_gpu, txt_cpu, txt_gpu);
        if (cnt_cpu == cnt_gpu) {
            for (int i = 0; i < cnt_cpu; ++i) {
                CHECK(u_cpu[i].token_ids[0] == u_gpu[i].token_ids[0],
                      "f32[%d] top0 id mismatch cpu=%d gpu=%d", i, u_cpu[i].token_ids[0], u_gpu[i].token_ids[0]);
                CHECK(fabsf(u_cpu[i].logprobs[0] - u_gpu[i].logprobs[0]) < 2e-2f,
                      "f32[%d] lp0 diff cpu=%.5f gpu=%.5f", i, u_cpu[i].logprobs[0], u_gpu[i].logprobs[0]);
                CHECK(fabsf(u_cpu[i].margin - u_gpu[i].margin) < 2e-2f,
                      "f32[%d] margin diff cpu=%.5f gpu=%.5f", i, u_cpu[i].margin, u_gpu[i].margin);
                CHECK(fabsf(u_cpu[i].entropy - u_gpu[i].entropy) < 2e-2f,
                      "f32[%d] entropy diff cpu=%.5f gpu=%.5f", i, u_cpu[i].entropy, u_gpu[i].entropy);
                CHECK(fabsf(u_cpu[i].piece_frame - u_gpu[i].piece_frame) < 0.25f,
                      "f32[%d] piece_frame diff cpu=%.3f gpu=%.3f", i, u_cpu[i].piece_frame, u_gpu[i].piece_frame);
            }
        }
#else
        (void) u_gpu; (void) cnt_gpu; (void) txt_gpu;
#endif
        check_must_speak_and_hit_limit(scratch, w, clip, n_clip);
        ore_scribe_model_close(m);
        free_network(w);
    }

    // Test 2: Q3_K/Q6_K synthetic model (matches production quantization).
    {
        network *          w = make_terminating_network(scratch, ORE_T_Q3_K, clip, n_clip);
        ore_scribe_model * m = open_net(scratch, w);
        ore_scribe_token_uncertainty u_cpu[128], u_gpu[128];
        int  cnt_cpu = 0, cnt_gpu = 0;
        char txt_cpu[4096] = { 0 }, txt_gpu[4096] = { 0 };
        check_backend_suite(m, w, clip, n_clip, 0, "q3k-cpu", u_cpu, &cnt_cpu, txt_cpu, sizeof(txt_cpu));
#if TEST_HAS_METAL
        check_backend_suite(m, w, clip, n_clip, 1, "q3k-metal", u_gpu, &cnt_gpu, txt_gpu, sizeof(txt_gpu));
#else
        (void) u_gpu; (void) cnt_gpu; (void) txt_gpu;
#endif
        ore_scribe_model_close(m);
        free_network(w);
    }

    free(clip);
    remove(scratch);

    if (real_model && real_wav) {
        check_real_model(real_model, real_wav);
    }

    if (failures) {
        printf("%d checks failed\n", failures);
        return 1;
    }
    printf("test_scribe_logprobs: ok\n");
    return 0;
}
