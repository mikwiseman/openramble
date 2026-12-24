// lips.c - the lip reader FLARE Large in plain C, on the kernels of OpenRamble's own engine. A test, not part of any app.
//
// Two small picture networks (ConvNeXt) look at the lips and at the face, 88 x 88 grey, 25 pictures a second. A conformer
// of 18 layers reads the row of pictures, a decoder of 6 layers says how likely each next piece of a word is.
// Every matrix is Q8_0; what happens between them is float. Pictures and pixels are both "frames" for the engine's gemm.
#include "ore_gguf.h"
#include "ore_kernels.h"
#include "ore_threads.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { D = 768, FF = 3072, LAYERS = 18, HEADS = 12, KV = 2, HD = 64, DEC = 6, DHEADS = 4, CROP = 88, VOCAB_MAX = 4096 };

typedef struct { const uint8_t * w; const float * b; int in, out; } lin;
typedef struct { const float * dw, * dwb, * g, * nb, * gamma; lin up, down; } block;
typedef struct { const float * stem, * sg, * sb; block bl[4][2]; struct { const float * g, * b; lin conv; } dn[4]; const float * ng, * nb; lin proj; } eye;
typedef struct { const float * n1, * n2, * n3, * post, * cn1, * cn2, * dw, * dwb; lin g1, u1, d1, g2, u2, d2, q, k, v, o, c1, c2; } layer;
typedef struct { lin q, k, v, o; const float * g, * b; } att;
typedef struct { att self, cross; lin fc1, fc2; const float * g, * b; } dlayer;

typedef struct {
    ore_gguf * file; ore_pool * pool; const ore_kernels * k; ore_qact qa;
    eye face, lip; const float * lng, * lnb; lin join; layer l[LAYERS];
    dlayer d[DEC]; const float * dg, * db, * emb; int vocab;
    float * enc; int T; float * ck[DEC], * cv[DEC];  // the decoder's keys and values of the pictures
    float * nodes; int * up; int * len; int n, cap;  // each node: one token's keys and values in every layer
    char bad[128];
} lips;

// ---- file ----------------------------------------------------------------------------------------------------------
static const void * need(lips * m, const char * name, uint32_t type) {
    ore_tensor t;
    if (!ore_gguf_tensor(m->file, name, &t) || t.type != type) { if (!m->bad[0]) snprintf(m->bad, sizeof m->bad, "%s", name); return NULL; }
    return t.data;
}
static const float * vec(lips * m, const char * p, const char * n) { char s[96]; snprintf(s, sizeof s, "%s%s", p, n); return (const float *) need(m, s, ORE_T_F32); }
static lin mat(lips * m, const char * p, const char * n, int in, int out, int bias) {
    char s[96]; lin l = {0}; l.in = in; l.out = out;
    snprintf(s, sizeof s, "%s%s.weight", p, n); l.w = (const uint8_t *) need(m, s, ORE_T_Q8_0);
    if (bias) { snprintf(s, sizeof s, "%s%s.bias", p, n); l.b = (const float *) need(m, s, ORE_T_F32); }
    return l;
}

// ---- steps ---------------------------------------------------------------------------------------------------------
typedef struct { lips * m; const lin * l; const float * x; size_t xs; int rows; float * y; size_t ys; } prod;
static void prod_q(void * c, int a, int b, int t) { prod * p = c; (void) t; p->m->k->quantize_q80(p->x, p->xs, a, b, &p->m->qa); }
static void prod_m(void * c, int a, int b, int t) { prod * p = c; (void) t; int e = b * 48 < p->l->out ? b * 48 : p->l->out; p->m->k->gemm_q80(p->l->w, p->l->in, a * 48, e, &p->m->qa, p->y, p->ys); }
static void prod_b(void * c, int a, int b, int t) { prod * p = c; (void) t; for (int i = a; i < b; i++) for (int j = 0; j < p->l->out; j++) p->y[i * p->ys + j] += p->l->b[j]; }
// y = x W^T + b for `rows` rows
static void mul(lips * m, const lin * l, const float * x, int rows, float * y) {
    ore_qact_reserve(&m->qa, rows, l->in, 32);
    prod p = {m, l, x, (size_t) l->in, rows, y, (size_t) l->out};
    ore_parallel_for(m->pool, ore_frame_blocks(rows), 1, prod_q, &p);
    ore_parallel_for(m->pool, (l->out + 47) / 48, 1, prod_m, &p);
    if (l->b) ore_parallel_for(m->pool, rows, 64, prod_b, &p);
}
static void rms(const float * x, float * y, const float * w, int rows) {
    for (int t = 0; t < rows; t++) {
        const float * a = x + (size_t) t * D; float s = 0; for (int i = 0; i < D; i++) s += a[i] * a[i];
        s = 1.0f / sqrtf(s / D + 1e-6f); for (int i = 0; i < D; i++) y[(size_t) t * D + i] = a[i] * s * w[i];
    }
}
// x * Phi(x), with the error function by Abramowitz and Stegun 7.1.26 (1.5e-7) and a polynomial exponential
static void gelu(float * restrict x, size_t n) {
    for (size_t i = 0; i < n; i++) {
        float z = fabsf(x[i]) * 0.70710678f, t = 1.0f / (1.0f + 0.3275911f * z), q = -z * z; q = q < -87.0f ? -87.0f : q;
        float f = q * 1.44269504f, r = (float) (int32_t) (f - 0.5f); f = (f - r) * 0.69314718f;
        float e = 1.0f + f * (1.0f + f * (0.5f + f * (0.16666667f + f * (0.041666667f + f * (0.0083333333f + f * 0.0013888889f)))));
        union { int32_t i; float f; } u; u.i = ((int32_t) r + 127) << 23; e *= u.f;
        float s = 1.0f - e * t * (0.254829592f + t * (-0.284496736f + t * (1.421413741f + t * (-1.453152027f + t * 1.061405429f))));
        x[i] *= 0.5f * (1.0f + (x[i] < 0 ? -s : s));
    }
}
typedef struct { lips * m; const block * b; const float * x; float * y; int s, c, ks; } dwj;
static void dw2(void * c, int a, int b, int t) {  // one picture: depthwise 2d, then the norm
    dwj * j = c; (void) t; int s = j->s, n = j->c, k = j->ks, h = k / 2; const float * tap[49]; float tmp[D];
    for (int f = a; f < b; f++) for (int y = 0; y < s; y++) for (int x = 0; x < s; x++) {
        const float * p = j->x + (size_t) f * s * s * n;
        for (int v = 0; v < k; v++) for (int u = 0; u < k; u++) { int yy = y + v - h, xx = x + u - h; tap[v * k + u] = yy < 0 || xx < 0 || yy >= s || xx >= s ? NULL : p + (size_t) (yy * s + xx) * n; }
        j->m->k->dwconv_bias(tap, j->b->dw, k * k, n, j->b->dwb, tmp);
        j->m->k->layer_norm(tmp, j->y + ((size_t) f * s * s + y * s + x) * n, n, j->b->g, j->b->nb, 1e-6f);
    }
}
// T pictures of 88 x 88 into T rows of 768
static void see(lips * m, const eye * e, const float * pic, int T, float * out) {
    enum { B = 8 }; static const int S[4] = {22, 11, 6, 3}, C[4] = {96, 192, 384, 768}, K[4] = {7, 7, 5, 3};
    size_t big = (size_t) B * 22 * 22 * 384; float * x = malloc(big * 4), * y = malloc(big * 4), * z = malloc(big * 4), * scratch = malloc(6 * 80 * 4);
    for (int t0 = 0; t0 < T; t0 += B) {
        int n = T - t0 < B ? T - t0 : B, px = n * 22 * 22;
        for (int f = 0; f < n; f++) for (int v = 0; v < 22; v++) for (int u = 0; u < 22; u++) {   // the only step that looks at time: 5 pictures, 4 x 4 pixels
            float * o = y + ((size_t) f * 484 + v * 22 + u) * 80;
            for (int d = 0; d < 5; d++) { int g = t0 + f + d - 2; for (int i = 0; i < 4; i++) { if (g < 0 || g >= T) memset(o + d * 16 + i * 4, 0, 16); else memcpy(o + d * 16 + i * 4, pic + ((size_t) g * CROP + v * 4 + i) * CROP + u * 4, 16); } }
        }
        ore_pack16(y, 80, px, 80, 0, ore_frame_blocks(px), z); m->k->gemm_f32(e->stem, 0, 80, 80, 0, 96, z, px, y, 96, scratch);
        for (int i = 0; i < px; i++) m->k->layer_norm(y + (size_t) i * 96, x + (size_t) i * 96, 96, e->sg, e->sb, 1e-6f);
        for (int s = 0; s < 4; s++) {
            int w = S[s], c = C[s];
            if (s) {   // half the size: norm, then 2 x 2 pixels become one row of the product
                int ow = S[s - 1], oc = C[s - 1], pad = s == 2;
                for (int i = 0; i < n * ow * ow; i++) m->k->layer_norm(x + (size_t) i * oc, y + (size_t) i * oc, oc, e->dn[s].g, e->dn[s].b, 1e-6f);
                for (int f = 0; f < n; f++) for (int v = 0; v < w; v++) for (int u = 0; u < w; u++) for (int q = 0; q < 4; q++) {
                    int yy = v * 2 - pad + q / 2, xx = u * 2 - pad + q % 2; float * o = z + (((size_t) f * w * w + v * w + u) * 4 + q) * oc;
                    if (yy < 0 || xx < 0 || yy >= ow || xx >= ow) memset(o, 0, 4 * oc); else memcpy(o, y + ((size_t) f * ow * ow + yy * ow + xx) * oc, 4 * oc);
                }
                mul(m, &e->dn[s].conv, z, n * w * w, x);
            }
            for (int b = 0; b < 2; b++) {
                dwj j = {m, &e->bl[s][b], x, y, w, c, K[s]}; int r = n * w * w; ore_parallel_for(m->pool, n, 1, dw2, &j);
                mul(m, &j.b->up, y, r, z); gelu(z, (size_t) r * c * 4); mul(m, &j.b->down, z, r, y);
                for (int i = 0; i < r; i++) for (int q = 0; q < c; q++) x[(size_t) i * c + q] += j.b->gamma[q] * y[(size_t) i * c + q];
            }
        }
        for (int f = 0; f < n; f++) { float a[D] = {0}; for (int p = 0; p < 9; p++) for (int q = 0; q < D; q++) a[q] += x[((size_t) f * 9 + p) * D + q]; for (int q = 0; q < D; q++) a[q] /= 9; m->k->layer_norm(a, y + (size_t) f * D, D, e->ng, e->nb, 1e-5f); }
        mul(m, &e->proj, y, n, out + (size_t) t0 * D);
    }
    free(x); free(y); free(z); free(scratch);
}
static float dot(const float * restrict a, const float * restrict b, int n) { float s[16] = {0}; for (int i = 0; i + 16 <= n; i += 16) for (int j = 0; j < 16; j++) s[j] += a[i + j] * b[i + j]; float r = 0; for (int j = 0; j < 16; j++) r += s[j]; return r; }
typedef struct { lips * m; const float * q, * k, * v; float * o; int T; } attj;
static void attend(void * c, int a, int b, int th) {
    attj * j = c; (void) th; int T = j->T; float * s = malloc(4 * (size_t) T);
    for (int h = a; h < b; h++) for (int t = 0; t < T; t++) {
        int g = h / (HEADS / KV); const float * q = j->q + (size_t) t * D + h * HD; float * o = j->o + (size_t) t * D + h * HD;
        for (int u = 0; u < T; u++) s[u] = dot(q, j->k + (size_t) u * KV * HD + g * HD, HD) * 0.125f;
        j->m->k->softmax(s, T); memset(o, 0, 4 * HD);
        for (int u = 0; u < T; u++) { const float * v = j->v + (size_t) u * KV * HD + g * HD; for (int i = 0; i < HD; i++) o[i] += s[u] * v[i]; }
    }
    free(s);
}
static void turn(float * x, int T, int heads) {   // rotary places, base 1e6
    for (int t = 0; t < T; t++) for (int i = 0; i < HD / 2; i++) {
        float a = (float) t * (float) (1.0 / pow(1e6, 2.0 * i / HD)), c = cosf(a), s = sinf(a);
        for (int h = 0; h < heads; h++) { float * p = x + (size_t) t * heads * HD + h * HD, u = p[i], v = p[i + HD / 2]; p[i] = u * c - v * s; p[i + HD / 2] = v * c + u * s; }
    }
}
static void ffn(lips * m, const lin * g, const lin * u, const lin * d, const float * n, float * x, int T, float * a, float * b, float * c) {
    rms(x, a, n, T); mul(m, g, a, T, b); mul(m, u, a, T, c); m->k->silu(b, (size_t) T * FF); for (size_t i = 0; i < (size_t) T * FF; i++) b[i] *= c[i];
    mul(m, d, b, T, a); for (size_t i = 0; i < (size_t) T * D; i++) x[i] += 0.5f * a[i];
}
static void read_row(lips * m, float * x, int T) {
    size_t n = (size_t) T * FF; float * a = malloc(4 * n), * b = malloc(4 * n), * c = malloc(4 * n), * d = malloc(4 * n);
    for (int i = 0; i < LAYERS; i++) {
        const layer * l = &m->l[i]; ffn(m, &l->g1, &l->u1, &l->d1, l->n1, x, T, a, b, c);
        rms(x, a, l->n2, T); mul(m, &l->q, a, T, b); mul(m, &l->k, a, T, c); mul(m, &l->v, a, T, d); turn(b, T, HEADS); turn(c, T, KV);
        attj j = {m, b, c, d, a, T}; ore_parallel_for(m->pool, HEADS, 1, attend, &j); mul(m, &l->o, a, T, b); for (size_t q = 0; q < (size_t) T * D; q++) x[q] += b[q];
        rms(x, a, l->cn1, T); mul(m, &l->c1, a, T, b);
        for (int t = 0; t < T; t++) m->k->glu(b + (size_t) t * 2 * D, b + (size_t) t * 2 * D + D, a + (size_t) t * D, D);
        for (int t = 0; t < T; t++) { const float * tap[15]; for (int q = 0; q < 15; q++) { int u = t + q - 7; tap[q] = u < 0 || u >= T ? NULL : a + (size_t) u * D; } m->k->dwconv_bias(tap, l->dw, 15, D, l->dwb, b + (size_t) t * D); }
        rms(b, a, l->cn2, T); m->k->silu(a, (size_t) T * D); mul(m, &l->c2, a, T, b); for (size_t q = 0; q < (size_t) T * D; q++) x[q] += b[q];
        ffn(m, &l->g2, &l->u2, &l->d2, l->n3, x, T, a, b, c); rms(x, a, l->post, T); memcpy(x, a, 4 * (size_t) T * D);
    }
    free(a); free(b); free(c); free(d);
}

// ---- what a program calls -------------------------------------------------------------------------------------------
static void load_eye(lips * m, eye * e, const char * p) {
    static const int C[4] = {96, 192, 384, 768}; char s[64];
    e->stem = vec(m, p, "stem.weight"); e->sg = vec(m, p, "stem_norm.weight"); e->sb = vec(m, p, "stem_norm.bias"); e->ng = vec(m, p, "norm.weight"); e->nb = vec(m, p, "norm.bias"); e->proj = mat(m, p, "proj", D, D, 1);
    for (int i = 0; i < 4; i++) {
        if (i) { snprintf(s, sizeof s, "%sdown.%d.", p, i); e->dn[i].g = vec(m, s, "norm.weight"); e->dn[i].b = vec(m, s, "norm.bias"); e->dn[i].conv = mat(m, s, "conv", 4 * C[i - 1], C[i], 1); }
        for (int j = 0; j < 2; j++) { block * b = &e->bl[i][j]; snprintf(s, sizeof s, "%sstages.%d.%d.", p, i, j); b->dw = vec(m, s, "dwconv.weight"); b->dwb = vec(m, s, "dwconv.bias"); b->g = vec(m, s, "norm.weight"); b->nb = vec(m, s, "norm.bias"); b->gamma = vec(m, s, "gamma"); b->up = mat(m, s, "pwconv1", C[i], 4 * C[i], 1); b->down = mat(m, s, "pwconv2", 4 * C[i], C[i], 1); }
    }
}
static att load_att(lips * m, const char * p, const char * n) { char s[80]; att a; snprintf(s, sizeof s, "%s%s.", p, n); a.q = mat(m, s, "q_proj", D, D, 1); a.k = mat(m, s, "k_proj", D, D, 1); a.v = mat(m, s, "v_proj", D, D, 1); a.o = mat(m, s, "out_proj", D, D, 1); snprintf(s, sizeof s, "%s%s_layer_norm.", p, n); a.g = vec(m, s, "weight"); a.b = vec(m, s, "bias"); return a; }
void lips_close(lips * m);
lips * lips_open(const char * path, int threads) {
    const char * err = NULL; lips * m = calloc(1, sizeof *m); char s[64]; m->file = ore_gguf_open(path, &err);
    if (!m->file) { fprintf(stderr, "lips: %s\n", err ? err : "can't open"); free(m); return NULL; }
    m->pool = ore_pool_new(threads); m->k = ore_kernels_pick(); load_eye(m, &m->face, "face."); load_eye(m, &m->lip, "lip."); m->lng = vec(m, "", "layer_norm.weight"); m->lnb = vec(m, "", "layer_norm.bias"); m->join = mat(m, "", "post_extract_proj", 3 * D, D, 1);
    for (int i = 0; i < LAYERS; i++) {
        layer * l = &m->l[i]; snprintf(s, sizeof s, "enc.%d.", i);
        l->n1 = vec(m, s, "input_layernorm1.weight"); l->n2 = vec(m, s, "input_layernorm2.weight"); l->n3 = vec(m, s, "input_layernorm3.weight"); l->post = vec(m, s, "post_layernorm.weight"); l->cn1 = vec(m, s, "conv.net.0.weight"); l->cn2 = vec(m, s, "conv.net.6.weight"); l->dw = vec(m, s, "conv.net.4.conv.weight"); l->dwb = vec(m, s, "conv.net.4.conv.bias");
        l->c1 = mat(m, s, "conv.net.1", D, 2 * D, 1); l->c2 = mat(m, s, "conv.net.8", D, D, 1); l->q = mat(m, s, "self_attn.q_proj", D, D, 1); l->k = mat(m, s, "self_attn.k_proj", D, KV * HD, 1); l->v = mat(m, s, "self_attn.v_proj", D, KV * HD, 1); l->o = mat(m, s, "self_attn.o_proj", D, D, 0);
        l->g1 = mat(m, s, "mlp1.gate_proj", D, FF, 0); l->u1 = mat(m, s, "mlp1.up_proj", D, FF, 0); l->d1 = mat(m, s, "mlp1.down_proj", FF, D, 0); l->g2 = mat(m, s, "mlp2.gate_proj", D, FF, 0); l->u2 = mat(m, s, "mlp2.up_proj", D, FF, 0); l->d2 = mat(m, s, "mlp2.down_proj", FF, D, 0);
    }
    for (int i = 0; i < DEC; i++) { dlayer * d = &m->d[i]; snprintf(s, sizeof s, "dec.%d.", i); d->self = load_att(m, s, "self_attn"); d->cross = load_att(m, s, "encoder_attn"); d->fc1 = mat(m, s, "fc1", D, FF, 1); d->fc2 = mat(m, s, "fc2", FF, D, 1); d->g = vec(m, s, "final_layer_norm.weight"); d->b = vec(m, s, "final_layer_norm.bias"); }
    m->dg = vec(m, "dec.", "layer_norm.weight"); m->db = vec(m, "dec.", "layer_norm.bias"); m->emb = vec(m, "dec.", "embed_tokens.weight"); ore_tensor t; m->vocab = ore_gguf_tensor(m->file, "dec.embed_tokens.weight", &t) ? (int) t.dims[1] : 0;
    if (m->bad[0]) { fprintf(stderr, "lips: %s is missing or of another kind\n", m->bad); lips_close(m); return NULL; }
    return m;
}
void lips_close(lips * m) { if (!m) return; for (int i = 0; i < DEC; i++) { free(m->ck[i]); free(m->cv[i]); } free(m->enc); free(m->nodes); free(m->up); free(m->len); ore_qact_free(&m->qa); if (m->pool) ore_pool_free(m->pool); if (m->file) ore_gguf_close(m->file); free(m); }
int lips_vocab(const lips * m) { return m->vocab; }
// lip, face: T pictures of 96 x 96 grey bytes. out (may be NULL): T x 768, what the pictures say
static void crop(const uint8_t * p, int T, float * x) { for (int t = 0; t < T; t++) for (int v = 0; v < CROP; v++) for (int u = 0; u < CROP; u++) x[((size_t) t * CROP + v) * CROP + u] = ((float) p[((size_t) t * 96 + v + 4) * 96 + u + 4] / 255.0f - 0.421f) / 0.165f; }
int lips_look(lips * m, const uint8_t * lip, const uint8_t * face, int T, float * out) {
    float * x = malloc(4 * (size_t) T * CROP * CROP), * a = malloc(4 * (size_t) T * D), * b = malloc(4 * (size_t) T * D), * j = calloc((size_t) T * 3 * D, 4), * n = malloc(4 * (size_t) T * 3 * D);
    crop(face, T, x); see(m, &m->face, x, T, a); crop(lip, T, x); see(m, &m->lip, x, T, b);
    for (int t = 0; t < T; t++) { memcpy(j + (size_t) t * 3 * D + D, a + (size_t) t * D, 4 * D); memcpy(j + (size_t) t * 3 * D + 2 * D, b + (size_t) t * D, 4 * D); m->k->layer_norm(j + (size_t) t * 3 * D, n + (size_t) t * 3 * D, 3 * D, m->lng, m->lnb, 1e-5f); }
    m->enc = realloc(m->enc, 4 * (size_t) T * D); m->T = T; mul(m, &m->join, n, T, m->enc); read_row(m, m->enc, T); if (out) memcpy(out, m->enc, 4 * (size_t) T * D);
    for (int i = 0; i < DEC; i++) { m->ck[i] = realloc(m->ck[i], 4 * (size_t) T * D); m->cv[i] = realloc(m->cv[i], 4 * (size_t) T * D); mul(m, &m->d[i].cross.k, m->enc, T, m->ck[i]); mul(m, &m->d[i].cross.v, m->enc, T, m->cv[i]); }
    m->n = 0; free(x); free(a); free(b); free(j); free(n); return T;
}
static void heads(lips * m, const float * q, const float * const * k, const float * const * v, int n, float * s, float * o) {
    int hd = D / DHEADS; float sc = 1.0f / sqrtf((float) hd); memset(o, 0, 4 * D);
    for (int h = 0; h < DHEADS; h++) { for (int u = 0; u < n; u++) s[u] = dot(q + h * hd, k[u] + h * hd, hd) * sc; m->k->softmax(s, n); for (int u = 0; u < n; u++) for (int i = 0; i < hd; i++) o[h * hd + i] += s[u] * v[u][h * hd + i]; }
}
// One more piece after the row that ends in `parent` (-1: the start, token 2). logp: the chance of every next piece. Returns the new row's number.
int lips_next(lips * m, int parent, int token, float * logp) {
    enum { N = DEC * 2 * D }; int len = parent < 0 ? 0 : m->len[parent] + 1, me = m->n, most = len + 1 > m->T ? len + 1 : m->T;
    if (m->n == m->cap) { m->cap = m->cap ? 2 * m->cap : 256; m->nodes = realloc(m->nodes, 4 * (size_t) m->cap * N); m->up = realloc(m->up, sizeof(int) * m->cap); m->len = realloc(m->len, sizeof(int) * m->cap); }
    m->n++; m->up[me] = parent; m->len[me] = len; int * row = malloc(sizeof(int) * (len + 1)); for (int i = len, q = me; i >= 0; i--, q = m->up[q]) row[i] = q;
    const float ** k = malloc(sizeof(float *) * most), ** v = malloc(sizeof(float *) * most); float * s = malloc(4 * (size_t) most), x[D], a[D], b[D], f[FF]; int p = len + 2, half = D / 2;
    for (int i = 0; i < half; i++) { float w = (float) p * expf((float) -(log(10000.0) / (half - 1)) * i); x[i] = m->emb[(size_t) token * D + i] + sinf(w); x[half + i] = m->emb[(size_t) token * D + half + i] + cosf(w); }
    for (int i = 0; i < DEC; i++) {
        const dlayer * d = &m->d[i]; float * mine = m->nodes + (size_t) me * N + i * 2 * D;
        m->k->layer_norm(x, a, D, d->self.g, d->self.b, 1e-5f); mul(m, &d->self.k, a, 1, mine); mul(m, &d->self.v, a, 1, mine + D); mul(m, &d->self.q, a, 1, b);
        for (int u = 0; u <= len; u++) { k[u] = m->nodes + (size_t) row[u] * N + i * 2 * D; v[u] = k[u] + D; } heads(m, b, k, v, len + 1, s, a); mul(m, &d->self.o, a, 1, b); for (int q = 0; q < D; q++) x[q] += b[q];
        m->k->layer_norm(x, a, D, d->cross.g, d->cross.b, 1e-5f); mul(m, &d->cross.q, a, 1, b); for (int u = 0; u < m->T; u++) { k[u] = m->ck[i] + (size_t) u * D; v[u] = m->cv[i] + (size_t) u * D; } heads(m, b, k, v, m->T, s, a); mul(m, &d->cross.o, a, 1, b); for (int q = 0; q < D; q++) x[q] += b[q];
        m->k->layer_norm(x, a, D, d->g, d->b, 1e-5f); mul(m, &d->fc1, a, 1, f); for (int q = 0; q < FF; q++) f[q] = f[q] > 0 ? f[q] : 0; mul(m, &d->fc2, f, 1, b); for (int q = 0; q < D; q++) x[q] += b[q];
    }
    m->k->layer_norm(x, a, D, m->dg, m->db, 1e-5f); m->k->gemv_f32(m->emb, m->vocab, D, a, logp);
    float top = logp[0], sum = 0; for (int i = 1; i < m->vocab; i++) top = logp[i] > top ? logp[i] : top; for (int i = 0; i < m->vocab; i++) sum += expf(logp[i] - top); sum = logf(sum) + top; for (int i = 0; i < m->vocab; i++) logp[i] -= sum;
    free(row); free(k); free(v); free(s); return me;
}
