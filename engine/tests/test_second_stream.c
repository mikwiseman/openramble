// test_second_stream.c - unit test for pause-segmented streaming of ore_ear
// and ore_scribe (ore_second_stream.h), verifying live clause commits, thread
// throttling/bursting, forced trough splits, speculative guess handoff, and
// edge cases.
#include "ore_second_stream.h"
#include "../src/ore_base.h"
#include "../src/ore_ear_internal.h"
#include "../src/ore_scribe_internal.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static int fails = 0;
#define CHECK(cond, ...)                                            \
    do {                                                            \
        if (!(cond)) {                                              \
            fprintf(stderr, "FAIL (%s:%d): ", __FILE__, __LINE__);  \
            fprintf(stderr, __VA_ARGS__);                           \
            fprintf(stderr, "\n");                                  \
            ++fails;                                                \
        }                                                           \
    } while (0)

// Minimal GGUF writer for tiny valid Ear and Scribe test networks.
typedef struct { uint8_t * p; size_t n, cap; } bbuf;
static void bp(bbuf * b, const void * s, size_t n) {
    if (b->n + n > b->cap) {
        size_t cap = b->cap ? b->cap * 2 : 4096;
        while (cap < b->n + n) cap *= 2;
        b->p = (uint8_t *) realloc(b->p, cap);
        b->cap = cap;
    }
    memcpy(b->p + b->n, s, n);
    b->n += n;
}
static void bu32(bbuf * b, uint32_t v) { bp(b, &v, 4); }
static void bu64(bbuf * b, uint64_t v) { bp(b, &v, 8); }
static void bf32(bbuf * b, float v)    { bp(b, &v, 4); }
static void bstr(bbuf * b, const char * s) { bu64(b, strlen(s)); bp(b, s, strlen(s)); }
static void kvs(bbuf * b, uint64_t * k, const char * a, const char * v) { bstr(b, a); bu32(b, 8); bstr(b, v); ++(*k); }
static void kvu(bbuf * b, uint64_t * k, const char * a, uint32_t v)     { bstr(b, a); bu32(b, 4); bu32(b, v); ++(*k); }
static void kvf(bbuf * b, uint64_t * k, const char * a, float v)        { bstr(b, a); bu32(b, 6); bf32(b, v); ++(*k); }

typedef struct { char name[96]; uint32_t nd; uint64_t d[4]; uint32_t ty; size_t nb; float val; int sp; } titem;
typedef struct { titem * t; int n, cap; } tvec;
static void tadd(tvec * tv, const char * name, uint32_t nd, uint64_t d0, uint64_t d1, uint64_t d2, uint64_t d3,
                 uint32_t ty, float val, int sp) {
    if (tv->n == tv->cap) { tv->cap = tv->cap ? tv->cap * 2 : 128; tv->t = (titem *) realloc(tv->t, (size_t) tv->cap * sizeof(titem)); }
    titem * it = &tv->t[tv->n++];
    memset(it, 0, sizeof(*it));
    snprintf(it->name, sizeof(it->name), "%s", name);
    it->nd = nd; it->d[0] = d0; it->d[1] = d1 ? d1 : 1; it->d[2] = d2 ? d2 : 1; it->d[3] = d3 ? d3 : 1;
    it->ty = ty; it->val = val; it->sp = sp;
    uint64_t ne = 1;
    for (uint32_t i = 0; i < nd; ++i) ne *= it->d[i];
    it->nb = ty == ORE_T_F32 ? (size_t) ne * 4 : (ty == ORE_T_Q3_K ? (size_t) (ne / 256) * 110 : (size_t) (ne / 32) * 34);
}
static int write_gguf(const char * path, const bbuf * kv, uint64_t nkv, const tvec * tv, uint32_t align) {
    FILE * f = fopen(path, "wb");
    if (!f) return 0;
    bbuf h = { 0 };
    bp(&h, "GGUF", 4); bu32(&h, 3); bu64(&h, (uint64_t) tv->n); bu64(&h, nkv); bp(&h, kv->p, kv->n);
    uint64_t at = 0;
    for (int i = 0; i < tv->n; ++i) {
        const titem * s = &tv->t[i];
        bstr(&h, s->name); bu32(&h, s->nd);
        for (uint32_t j = 0; j < s->nd; ++j) bu64(&h, s->d[j]);
        bu32(&h, s->ty); bu64(&h, at);
        at += ((uint64_t) s->nb + align - 1) / align * align;
    }
    uint8_t z[64] = { 0 };
    bp(&h, z, (align - h.n % align) % align);
    fwrite(h.p, 1, h.n, f);
    free(h.p);
    uint32_t st = 0x12345678u;
    for (int i = 0; i < tv->n; ++i) {
        const titem * s = &tv->t[i];
        uint8_t * buf = (uint8_t *) calloc(1, s->nb);
        if (s->ty == ORE_T_F32) {
            float * fp = (float *) buf;
            const size_t cnt = s->nb / 4;
            for (size_t k = 0; k < cnt; ++k) {
                st = st * 1664525u + 1013904223u;
                float u = ((float) (st >> 8) * (1.0f / 16777216.0f) - 0.5f) * 2.0f;
                fp[k] = s->val + 0.02f * u;
            }
            if (s->sp == 1) { fp[0] = 0.9f; fp[1] = 1e-3f; }
            if (s->sp == 2) { fp[cnt - 1] = 0.5f; fp[0] = 1.5f; }
            if (s->sp == 3) { for (size_t k = 0; k < cnt; ++k) fp[k] = 1.0f; }
        } else if (s->ty == ORE_T_Q3_K) {
            const uint16_t d = ore_f32_to_f16(0.01f);
            for (size_t b = 0; b < s->nb; b += 110) {
                for (size_t k = 0; k < 108; ++k) { st = st * 1664525u + 1013904223u; buf[b + k] = (uint8_t) (st >> 24); }
                memcpy(buf + b + 108, &d, 2);
            }
        } else {
            const uint16_t d = ore_f32_to_f16(0.01f);
            for (size_t b = 0; b < s->nb; b += 34) {
                memcpy(buf + b, &d, 2);
                for (size_t k = 2; k < 34; ++k) { st = st * 1664525u + 1013904223u; buf[b + k] = (uint8_t) (int8_t) ((int) (st % 101) - 50); }
            }
        }
        fwrite(buf, 1, s->nb, f);
        free(buf);
        const size_t pad = (align - s->nb % align) % align;
        if (pad) fwrite(z, 1, pad, f);
    }
    fclose(f);
    return 1;
}

static void make_tiny_ear(const char * path) {
    tvec tv = { 0 };
    const int d = 32, up = 64, c1 = 16, c2 = 16, c3 = 32, mid = 32, h = 32, P = 32;
#define E1(nm, a, v, sp) tadd(&tv, nm, 1, a, 1, 1, 1, ORE_T_F32, v, sp)
#define E2(nm, a, b, ty) tadd(&tv, nm, 2, a, b, 1, 1, ty, 0.0f, 0)
#define EL(nm, a, b, ty) do { char s[64]; snprintf(s, sizeof(s), "%s.w", nm); E2(s, a, b, ty); snprintf(s, sizeof(s), "%s.b", nm); E1(s, b, 0.0f, 0); } while (0)
    E1("mel.window", 320, 0.5f, 3);
    E2("mel.fb", 161, 64, ORE_T_F32);
    EL("fe.c1", 9, c1, ORE_T_F32);
    EL("fe.c2", 9 * c1, c2, ORE_T_F32);
    EL("fe.c3", 9 * c2, c3, ORE_T_F32);
    E2("fe.cd.w", c3, 9, ORE_T_F32); E1("fe.cd.b", c3, 0.0f, 0);
    EL("fe.cp1", c3, mid, ORE_T_F32); EL("fe.cp2", mid, c3, ORE_T_F32);
    EL("fe.out", 15 * c3, d, ORE_T_Q8_0);
    E2("lang.emb", 128, 2, ORE_T_F32);
    E2("s0.proj", d, d, ORE_T_Q8_0); E2("s0.back", d, d, ORE_T_Q8_0);
    E1("s0.rs", 2, 0.5f, 0); E1("s0.in", 1, 0.7f, 0);
    EL("l0.ff1a", d, up, ORE_T_Q8_0); EL("l0.ff1b", up, d, ORE_T_Q8_0);
    EL("l0.ff2a", d, up, ORE_T_Q8_0); EL("l0.ff2b", up, d, ORE_T_Q8_0);
    EL("l0.qk", d, 2 * d, ORE_T_Q8_0); EL("l0.vg", d, 3 * d, ORE_T_Q8_0); EL("l0.ao", d, d, ORE_T_Q8_0);
    EL("l0.ca", d, 2 * d, ORE_T_Q8_0); EL("l0.cb", d, d, ORE_T_Q8_0);
    E1("l0.an", d, 1.0f, 0); E1("l0.no", d, 1.0f, 0); E1("l0.wm", d, 0.0f, 0);
    E2("l0.dw.w", d, 3, ORE_T_F32); E1("l0.dw.b", d, 0.0f, 0);
    E1("out.norm", 2, 0.0f, 1);
    EL("fuse.a", d, 2 * d, ORE_T_Q8_0); E2("fuse.a.lang", 128, 2 * d, ORE_T_F32); EL("fuse.b", 2 * d, d, ORE_T_Q8_0);
    E2("e2e.embed", h, P + 1, ORE_T_F32);
    E2("e2e.wx", h, 4 * h, ORE_T_F32); E2("e2e.wh", h, 4 * h, ORE_T_F32); E1("e2e.wb", 4 * h, 0.0f, 0);
    EL("e2e.pred", h, h, ORE_T_F32); EL("e2e.enc", d, h, ORE_T_F32);
    E2("e2e.out.w", h, P + 1, ORE_T_F32); E1("e2e.out.b", P + 1, 0.0f, 2);
    bbuf kv = { 0 }; uint64_t nkv = 0;
    kvs(&kv, &nkv, "general.architecture", "zapformer-rnnt");
    kvu(&kv, &nkv, "general.alignment", 64);
    kvu(&kv, &nkv, "attention.head", 16);
    kvu(&kv, &nkv, "e2e.per_frame", 1);
    bstr(&kv, "e2e.pieces"); bu32(&kv, 9); bu32(&kv, 8); bu64(&kv, P);
    for (int i = 0; i < P; ++i) { char s[16]; snprintf(s, sizeof(s), "\xe2\x96\x81w%d", i); bstr(&kv, s); }
    ++nkv;
    bstr(&kv, "e2e.types"); bu32(&kv, 9); bu32(&kv, 5); bu64(&kv, P);
    for (int i = 0; i < P; ++i) bu32(&kv, 1);
    ++nkv;
    write_gguf(path, &kv, nkv, &tv, 64);
    free(kv.p); free(tv.t);
#undef E1
#undef E2
#undef EL
}

static void make_tiny_scribe(const char * path) {
    tvec tv = { 0 };
    const int ch = 16, d = 256, hd = 32, nh = 8, a = 256, wide = 256, V = 128;
#define S1(nm, n, v)        tadd(&tv, nm, 1, n, 1, 1, 1, ORE_T_F32, v, 0)
#define S2(nm, x, y, ty)    tadd(&tv, nm, 2, x, y, 1, 1, ty, 0.0f, 0)
#define S4(nm, x, y, z, w)  tadd(&tv, nm, 4, x, y, z, w, ORE_T_F32, 0.0f, 0)
#define SL(w, p, x, y, bi) do { char s[96]; snprintf(s, sizeof(s), "%s%s.weight", w, p); S2(s, x, y, ORE_T_Q3_K); if (bi) { snprintf(s, sizeof(s), "%s%s.bias", w, p); S1(s, y, 0.0f); } } while (0)
    S4("enc.pre_encode.conv.0.weight", 3, 3, 1, ch); S1("enc.pre_encode.conv.0.bias", ch, 0.0f);
    for (int i = 0; i < 2; ++i) {
        char s[64];
        snprintf(s, sizeof(s), "enc.pre_encode.conv.%d.weight", 2 + 3 * i); S4(s, 3, 3, 1, ch);
        snprintf(s, sizeof(s), "enc.pre_encode.conv.%d.bias", 2 + 3 * i);   S1(s, ch, 0.0f);
        snprintf(s, sizeof(s), "enc.pre_encode.conv.%d.weight", 3 + 3 * i); S4(s, 1, 1, ch, ch);
        snprintf(s, sizeof(s), "enc.pre_encode.conv.%d.bias", 3 + 3 * i);   S1(s, ch, 0.0f);
    }
    SL("enc.pre_encode.out", "", 16 * ch, d, 1);
    S1("enc.blocks.0.norm_ff1.weight", d, 1.0f);
    SL("enc.blocks.0.ff1.", "gate_proj", d, wide, 1); SL("enc.blocks.0.ff1.", "up_proj", d, wide, 1); SL("enc.blocks.0.ff1.", "down_proj", wide, d, 1);
    S1("enc.blocks.0.norm_ff2.weight", d, 1.0f);
    SL("enc.blocks.0.ff2.", "gate_proj", d, wide, 1); SL("enc.blocks.0.ff2.", "up_proj", d, wide, 1); SL("enc.blocks.0.ff2.", "down_proj", wide, d, 1);
    S1("enc.blocks.0.norm_attn.weight", d, 1.0f);
    SL("enc.blocks.0.", "attn.linear_q", d, a, 0); SL("enc.blocks.0.", "attn.linear_k", d, a, 0);
    SL("enc.blocks.0.", "attn.linear_v", d, a, 0); SL("enc.blocks.0.", "attn.linear_out", a, d, 1);
    S1("enc.blocks.0.attn.q_norm.weight", hd, 1.0f); S1("enc.blocks.0.attn.k_norm.weight", hd, 1.0f);
    S1("enc.blocks.0.norm_conv.weight", d, 1.0f);
    SL("enc.blocks.0.", "conv.pointwise1", d, 2 * d, 1);
    tadd(&tv, "enc.blocks.0.conv.depthwise.weight", 3, 3, 1, d, 1, ORE_T_F32, 0.0f, 0);
    S1("enc.blocks.0.conv.depthwise.bias", d, 0.0f);
    S1("enc.blocks.0.conv.bn.weight", d, 1.0f); S1("enc.blocks.0.conv.bn.bias", d, 0.0f);
    S1("enc.blocks.0.conv.bn.running_mean", d, 0.0f); S1("enc.blocks.0.conv.bn.running_var", d, 1.0f);
    SL("enc.blocks.0.", "conv.pointwise2", d, d, 1);
    S1("enc.final_norm.weight", d, 1.0f);
    SL("enc_dec_proj", "", d, d, 0);
    S2("dec.embed.token.weight", d, V, ORE_T_F32);
    S1("dec.blocks.0.norm_self.weight", d, 1.0f);
    SL("dec.blocks.0.", "self_attn.q", d, a, 0); SL("dec.blocks.0.", "self_attn.k", d, a, 0);
    SL("dec.blocks.0.", "self_attn.v", d, a, 0); SL("dec.blocks.0.", "self_attn.out", a, d, 0);
    S1("dec.blocks.0.self_attn.q_norm.weight", hd, 1.0f); S1("dec.blocks.0.self_attn.k_norm.weight", hd, 1.0f);
    S1("dec.blocks.0.norm_cross.weight", d, 1.0f);
    SL("dec.blocks.0.", "cross_attn.q", d, a, 0); SL("dec.blocks.0.", "cross_attn.k", d, a, 0);
    SL("dec.blocks.0.", "cross_attn.v", d, a, 0); SL("dec.blocks.0.", "cross_attn.out", a, d, 0);
    S1("dec.blocks.0.cross_attn.q_norm.weight", hd, 1.0f); S1("dec.blocks.0.cross_attn.k_norm.weight", hd, 1.0f);
    S1("dec.blocks.0.norm_ff.weight", d, 1.0f);
    SL("dec.blocks.0.ffn.", "gate_proj", d, wide, 0); SL("dec.blocks.0.ffn.", "up_proj", d, wide, 0); SL("dec.blocks.0.ffn.", "down_proj", wide, d, 0);
    S1("dec.final_norm.weight", d, 1.0f);

    bbuf kv = { 0 }; uint64_t nkv = 0;
    kvs(&kv, &nkv, "general.architecture", "cohere_v2");
    kvu(&kv, &nkv, "general.alignment", 32);
    kvu(&kv, &nkv, "stt.frontend.num_mels", 128); kvu(&kv, &nkv, "stt.frontend.sample_rate", 16000);
    kvu(&kv, &nkv, "stt.frontend.n_fft", 512); kvu(&kv, &nkv, "stt.frontend.win_length", 400); kvu(&kv, &nkv, "stt.frontend.hop_length", 160);
    kvf(&kv, &nkv, "stt.frontend.pre_emphasis", 0.97f); kvf(&kv, &nkv, "stt.frontend.f_min", 0.0f); kvf(&kv, &nkv, "stt.frontend.f_max", 8000.0f);
    kvu(&kv, &nkv, "stt.cohere_v2.encoder.n_layers", 1); kvu(&kv, &nkv, "stt.cohere_v2.encoder.d_model", d);
    kvu(&kv, &nkv, "stt.cohere_v2.encoder.n_heads", nh); kvu(&kv, &nkv, "stt.cohere_v2.encoder.head_dim", hd);
    kvs(&kv, &nkv, "stt.cohere_v2.encoder.ffn_act", "swiglu_silu"); kvf(&kv, &nkv, "stt.cohere_v2.encoder.ffn_residual_scale", 0.5f);
    kvs(&kv, &nkv, "stt.cohere_v2.encoder.norm", "rms_norm"); kvf(&kv, &nkv, "stt.cohere_v2.encoder.rms_norm_eps", 1e-6f);
    kvf(&kv, &nkv, "stt.cohere_v2.encoder.rope_theta", 10000.0f); kvs(&kv, &nkv, "stt.cohere_v2.encoder.rope_style", "neox");
    kvu(&kv, &nkv, "stt.cohere_v2.encoder.conv_kernel", 3); kvs(&kv, &nkv, "stt.cohere_v2.encoder.conv_act", "silu");
    kvu(&kv, &nkv, "stt.cohere_v2.encoder.subsampling_factor", 8); kvu(&kv, &nkv, "stt.cohere_v2.encoder.subsampling_channels", ch);
    kvs(&kv, &nkv, "stt.cohere_v2.encoder.subsampling_act", "silu");
    kvu(&kv, &nkv, "stt.cohere_v2.decoder.n_layers", 1); kvu(&kv, &nkv, "stt.cohere_v2.decoder.d_model", d);
    kvu(&kv, &nkv, "stt.cohere_v2.decoder.n_heads", nh); kvu(&kv, &nkv, "stt.cohere_v2.decoder.n_kv_heads", nh);
    kvu(&kv, &nkv, "stt.cohere_v2.decoder.cross_n_heads", nh); kvu(&kv, &nkv, "stt.cohere_v2.decoder.head_dim", hd);
    kvs(&kv, &nkv, "stt.cohere_v2.decoder.ffn_act", "swiglu_silu"); kvf(&kv, &nkv, "stt.cohere_v2.decoder.rms_norm_eps", 1e-6f);
    kvf(&kv, &nkv, "stt.cohere_v2.decoder.rope_theta", 10000.0f); kvs(&kv, &nkv, "stt.cohere_v2.decoder.rope_style", "neox");
    kvu(&kv, &nkv, "stt.cohere_v2.generation.max_length", 16);
    const uint32_t pref[4] = { 9, 7, 4, 5 }, sty[2] = { 6, 8 }, lids[1] = { 10 };
    bstr(&kv, "stt.cohere_v2.prompt.prefix_token_ids"); bu32(&kv, 9); bu32(&kv, 5); bu64(&kv, 4); bp(&kv, pref, 16); ++nkv;
    bstr(&kv, "stt.cohere_v2.prompt.transcript_style_token_ids"); bu32(&kv, 9); bu32(&kv, 5); bu64(&kv, 2); bp(&kv, sty, 8); ++nkv;
    bstr(&kv, "stt.cohere_v2.prompt.language_token_ids"); bu32(&kv, 9); bu32(&kv, 5); bu64(&kv, 1); bp(&kv, lids, 4); ++nkv;
    kvu(&kv, &nkv, "stt.cohere_v2.prompt.auto_language_token_id", 2);
    bstr(&kv, "stt.cohere_v2.prompt.languages"); bu32(&kv, 9); bu32(&kv, 8); bu64(&kv, 1); bstr(&kv, "en"); ++nkv;
    kvu(&kv, &nkv, "tokenizer.ggml.eos_token_id", 3);
    bstr(&kv, "tokenizer.ggml.tokens"); bu32(&kv, 9); bu32(&kv, 8); bu64(&kv, V);
    for (int i = 0; i < V; ++i) { char s[16]; if (i < 12) snprintf(s, sizeof(s), "<|c%d|>", i); else snprintf(s, sizeof(s), "\xe2\x96\x81w%d", i); bstr(&kv, s); }
    ++nkv;
    bstr(&kv, "tokenizer.ggml.token_type"); bu32(&kv, 9); bu32(&kv, 5); bu64(&kv, V);
    for (int i = 0; i < V; ++i) bu32(&kv, i < 12 ? 3 : 1);
    ++nkv;
    write_gguf(path, &kv, nkv, &tv, 32);
    free(kv.p); free(tv.t);
#undef S1
#undef S2
#undef S4
#undef SL
}

// Synthesize voiced tone burst or silence into dst[0..n).
static void fill_speech(float * dst, int n, double freq) {
    for (int i = 0; i < n; ++i) dst[i] = (float) (0.25 * sin(2.0 * M_PI * freq * i / 16000.0));
}
static void fill_silence(float * dst, int n) { memset(dst, 0, (size_t) n * sizeof(float)); }

int main(int argc, char ** argv) {
    const char * ear_path    = argc > 1 ? argv[1] : "stream_ear.gguf";
    const char * scribe_path = argc > 2 ? argv[2] : "stream_scribe.gguf";
    make_tiny_ear(ear_path);
    make_tiny_scribe(scribe_path);

    // 6.5 s clip with 2 natural pauses: 2.0s speech + 0.35s pause + 2.5s speech + 0.35s pause + 1.3s tail.
    const int N = 16000 * 6 + 8000;
    float * clip = (float *) calloc((size_t) N, sizeof(float));
    fill_speech(clip, 32000, 220.0);
    fill_silence(clip + 32000, 5600);
    fill_speech(clip + 37600, 40000, 260.0);
    fill_silence(clip + 77600, 5600);
    fill_speech(clip + 83200, 20800, 300.0);

    // 1. Ear pause-segmented streaming + thread throttling/bursting + reset
    {
        const char * err = NULL;
        ore_ear_model * m = ore_ear_model_open(ear_path, &err);
        CHECK(m != NULL, "ear open failed: %s", err ? err : "?");
        if (!m) return 1;
        ore_ear * e = ore_ear_open(m, 4);
        CHECK(e != NULL, "ear session failed");
        if (!e) return 1;
        ore_second_stream_config cfg;
        ore_second_stream_default_config(&cfg, 0);
        cfg.live_threads   = 1;
        cfg.finish_threads = 4;
        ore_second_stream * ss = ore_second_stream_open_ear(e, &cfg);
        CHECK(ss != NULL, "ear stream open failed");
        // Feed in 100 ms chunks
        for (int off = 0; off < N; off += 1600) {
            const int cnt = off + 1600 <= N ? 1600 : N - off;
            CHECK(ore_second_stream_push(ss, clip + off, cnt, NULL) == ORE_OK, "ear push failed");
        }
        CHECK(ore_pool_active_threads(e->pool) == 1, "expected live_threads=1 during speech, got %d", ore_pool_active_threads(e->pool));
        ore_second_stream_stats st;
        ore_second_stream_stats_get(ss, &st);
        CHECK(st.segments_committed == 2, "ear expected 2 pause commits, got %d", st.segments_committed);
        CHECK(ore_second_stream_finish(ss, NULL) == ORE_OK, "ear finish failed");
        ore_second_stream_stats_get(ss, &st);
        CHECK(st.tail_samples > 16000 && st.tail_samples < 26000, "ear unexpected tail_samples=%d", st.tail_samples);
        CHECK(strlen(ore_second_stream_text(ss)) > 0, "ear stream produced empty text");
        CHECK(ore_pool_active_threads(e->pool) == 1, "expected live_threads restored after finish");

        // Forced energy-trough split (continuous speech, no pauses, max_segment_ms=1800)
        ore_second_stream_reset(ss);
        float * cont = (float *) malloc(16000 * 4 * sizeof(float));
        fill_speech(cont, 16000 * 4, 240.0);
        cfg.max_segment_ms = 1800;
        ore_second_stream * ss2 = ore_second_stream_open_ear(e, &cfg);
        for (int off = 0; off < 16000 * 4; off += 1600) {
            CHECK(ore_second_stream_push(ss2, cont + off, 1600, NULL) == ORE_OK, "ear forced push failed");
        }
        CHECK(ore_second_stream_finish(ss2, NULL) == ORE_OK, "ear forced finish failed");
        ore_second_stream_stats_get(ss2, &st);
        CHECK(st.segments_committed >= 2, "ear forced split expected >=2 commits, got %d", st.segments_committed);
        CHECK(st.tail_samples < 16000 * 2, "ear forced split tail too long: %d", st.tail_samples);
        free(cont);
        ore_second_stream_close(ss2);

        // Edge cases: silence, empty, invalid args
        ore_second_stream_reset(ss);
        float sil[3200] = { 0 };
        CHECK(ore_second_stream_push(ss, sil, 3200, NULL) == ORE_OK, "silence push");
        CHECK(ore_second_stream_finish(ss, NULL) == ORE_OK, "silence finish");
        CHECK(ore_second_stream_push(NULL, sil, 10, NULL) == ORE_ERR_INVALID, "null stream");
        CHECK(ore_second_stream_push(ss, NULL, 10, NULL) == ORE_ERR_INVALID, "null samples");
        ore_second_stream_close(ss);

        // Overflowing max_segment_ms and NaN silence_rms must be clamped safely instead of overflowing int32.
        {
            ore_second_stream_config bad_cfg;
            ore_second_stream_default_config(&bad_cfg, 0);
            bad_cfg.min_segment_ms = 200000;
            bad_cfg.max_segment_ms = 200000;
            bad_cfg.silence_ms     = 200000;
            bad_cfg.silence_rms    = NAN;
            ore_second_stream * bss = ore_second_stream_open_ear(e, &bad_cfg);
            CHECK(bss != NULL, "bad_cfg stream open failed");
            float one[1] = { 0.25f };
            CHECK(ore_second_stream_push(bss, one, 1, NULL) == ORE_OK, "overflowing max_segment_ms push failed");
            CHECK(ore_second_stream_finish(bss, NULL) == ORE_OK, "overflowing max_segment_ms finish failed");
            ore_second_stream_close(bss);

            ore_second_stream_default_config(&bad_cfg, 0);
            bad_cfg.silence_rms = NAN;
            bss = ore_second_stream_open_ear(e, &bad_cfg);
            CHECK(bss != NULL, "nan silence_rms stream open failed");
            CHECK(ore_second_stream_push(bss, clip, 37600, NULL) == ORE_OK, "nan silence_rms push failed");
            ore_second_stream_stats bst;
            ore_second_stream_stats_get(bss, &bst);
            CHECK(bst.segments_committed == 1, "nan silence_rms must fall back to default and commit pause (got %d)",
                  bst.segments_committed);
            ore_second_stream_close(bss);
        }

        ore_ear_close(e);
        ore_ear_model_close(m);
    }

    // 2. Scribe pause-segmented streaming + speculative guess handoff
    {
        const char * err = NULL;
        ore_scribe_model * m = ore_scribe_model_open(scribe_path, &err);
        CHECK(m != NULL, "scribe open failed: %s", err ? err : "?");
        if (!m) return 1;
        ore_scribe * s = ore_scribe_open(m, 4);
        CHECK(s != NULL, "scribe session failed");
        if (!s) return 1;
        ore_second_stream_config cfg;
        ore_second_stream_default_config(&cfg, 1);
        cfg.live_threads   = 1;
        cfg.finish_threads = 4;
        cfg.max_segment_ms = 3000;
        ore_second_stream * ss = ore_second_stream_open_scribe(s, "en", &cfg);
        CHECK(ss != NULL, "scribe stream open failed");
        for (int off = 0; off < N; off += 1600) {
            const int cnt = off + 1600 <= N ? 1600 : N - off;
            CHECK(ore_second_stream_push(ss, clip + off, cnt, "w12 w13 w14") == ORE_OK, "scribe push failed");
        }
        ore_second_stream_stats st;
        ore_second_stream_stats_get(ss, &st);
        CHECK(st.segments_committed >= 2, "scribe expected >=2 live commits, got %d", st.segments_committed);
        CHECK(ore_second_stream_finish(ss, "w12 w13") == ORE_OK, "scribe finish failed");
        ore_second_stream_stats_get(ss, &st);
        CHECK(st.tail_samples > 16000 && st.tail_samples < 26000, "scribe unexpected tail_samples=%d", st.tail_samples);
        ore_second_stream_close(ss);
        ore_scribe_close(s);
        ore_scribe_model_close(m);
    }

    free(clip);
    remove(ear_path);
    remove(scribe_path);
    if (fails) {
        fprintf(stderr, "FAILED: %d check(s)\n", fails);
        return 1;
    }
    puts("ok: second_stream");
    return 0;
}
