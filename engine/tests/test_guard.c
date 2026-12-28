// test_guard.c - Unit tests for ORGUARD1 wrong-mouth guard, streaming
// work-ahead parity, and frozen whole-take rule (ENGINE-GUARD.md, count3.py).
#include "../include/ore_guard.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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

// ---- Minimal bytebuf & synthetic ORGUARD1 builder ---------------------------

typedef struct {
    uint8_t * p;
    size_t    n, cap;
} gbuf;

static void gb_push(gbuf * b, const void * src, size_t len) {
    if (b->n + len > b->cap) {
        size_t nc = b->cap ? b->cap * 2u : 4096u;
        while (nc < b->n + len) nc *= 2u;
        b->p   = (uint8_t *) realloc(b->p, nc);
        b->cap = nc;
    }
    if (src) memcpy(b->p + b->n, src, len);
    else memset(b->p + b->n, 0, len);
    b->n += len;
}
static void gb_pad64(gbuf * b) {
    size_t r = b->n & 63u;
    if (r) gb_push(b, NULL, 64u - r);
}
static uint32_t crc32_ref(const uint8_t * data, size_t len) {
    uint32_t c = 0xffffffffu;
    for (size_t i = 0; i < len; ++i) {
        c ^= data[i];
        for (int b = 0; b < 8; ++b) c = (c >> 1) ^ (0xedb88320u & (uint32_t) (-(int32_t) (c & 1u)));
    }
    return c ^ 0xffffffffu;
}

static uint32_t g_rng = 0x51a7f311u;
static float    rnd_f(float sc) {
    g_rng = g_rng * 1664525u + 1013904223u;
    return ((float) ((int32_t) (g_rng >> 8) - (1 << 23)) / (float) (1 << 23)) * sc;
}

typedef struct {
    float x_nw[1024], x_nb[1024], x_aw[256 * 1024], x_ab[256], x_tw[256 * 5], x_tb[256], x_bw[128 * 256], x_bb[128];
    float v_nw[512], v_nb[512], v_aw[256 * 512], v_ab[256], v_tw[256 * 5], v_tb[256], v_bw[128 * 256], v_bb[128];
    float w_w[256], w_b[1], scale[1];
} synth_guard;

static void fill_rand(float * p, int n, float sc, float bias) {
    for (int i = 0; i < n; ++i) p[i] = bias + rnd_f(sc);
}

static void add_t(gbuf * js, gbuf * blob, int * first, const char * name, int ndim, int s0, int s1, const float * v) {
    const size_t off = blob->n;
    char         e[160];
    if (ndim == 1) snprintf(e, sizeof e, "%s{\"n\":\"%s\",\"s\":[%d],\"d\":\"f32\",\"o\":%zu}", *first ? "" : ",", name, s0, off);
    else snprintf(e, sizeof e, "%s{\"n\":\"%s\",\"s\":[%d,%d],\"d\":\"f32\",\"o\":%zu}", *first ? "" : ",", name, s0, s1, off);
    *first = 0;
    gb_push(js, e, strlen(e));
    const size_t n = ndim == 1 ? (size_t) s0 : (size_t) s0 * (size_t) s1;
    gb_push(blob, v, n * sizeof(float));
    gb_pad64(blob);
}

static gbuf serialize_synth_guard(const synth_guard * sg, const uint8_t esha[32], float border) {
    char hex[65];
    static const char hx[] = "0123456789abcdef";
    for (int i = 0; i < 32; ++i) { hex[2 * i] = hx[esha[i] >> 4]; hex[2 * i + 1] = hx[esha[i] & 15]; }
    hex[64] = '\0';

    gbuf js = { 0 }, blob = { 0 };
    char head[256];
    snprintf(head, sizeof head,
             "{\"sound\":1024,\"mouth\":512,\"inside\":256,\"meet\":128,\"wrong\":[4,25],\"border\":%.4f,\"eyes_sha256\":\"%s\",\"t\":[",
             (double) border, hex);
    gb_push(&js, head, strlen(head));
    int first = 1;
    add_t(&js, &blob, &first, "x.n.weight", 1, 1024, 0, sg->x_nw);
    add_t(&js, &blob, &first, "x.n.bias",   1, 1024, 0, sg->x_nb);
    add_t(&js, &blob, &first, "x.a.weight", 2, 256, 1024, sg->x_aw);
    add_t(&js, &blob, &first, "x.a.bias",   1, 256, 0, sg->x_ab);
    add_t(&js, &blob, &first, "x.t.weight", 2, 256, 5, sg->x_tw);
    add_t(&js, &blob, &first, "x.t.bias",   1, 256, 0, sg->x_tb);
    add_t(&js, &blob, &first, "x.b.weight", 2, 128, 256, sg->x_bw);
    add_t(&js, &blob, &first, "x.b.bias",   1, 128, 0, sg->x_bb);
    add_t(&js, &blob, &first, "v.n.weight", 1, 512, 0, sg->v_nw);
    add_t(&js, &blob, &first, "v.n.bias",   1, 512, 0, sg->v_nb);
    add_t(&js, &blob, &first, "v.a.weight", 2, 256, 512, sg->v_aw);
    add_t(&js, &blob, &first, "v.a.bias",   1, 256, 0, sg->v_ab);
    add_t(&js, &blob, &first, "v.t.weight", 2, 256, 5, sg->v_tw);
    add_t(&js, &blob, &first, "v.t.bias",   1, 256, 0, sg->v_tb);
    add_t(&js, &blob, &first, "v.b.weight", 2, 128, 256, sg->v_bw);
    add_t(&js, &blob, &first, "v.b.bias",   1, 128, 0, sg->v_bb);
    add_t(&js, &blob, &first, "w.weight",   1, 256, 0, sg->w_w);
    add_t(&js, &blob, &first, "w.bias",     1, 1, 0, sg->w_b);
    add_t(&js, &blob, &first, "scale",      1, 1, 0, sg->scale);
    gb_push(&js, "]}", 2);

    gbuf out = { 0 };
    gb_push(&out, "ORGUARD1", 8);
    uint32_t ver = 1u, jl = (uint32_t) js.n, crc = crc32_ref(blob.p, blob.n);
    gb_push(&out, &ver, 4);
    gb_push(&out, &jl, 4);
    gb_push(&out, &crc, 4);
    gb_push(&out, NULL, 12);
    gb_push(&out, js.p, js.n);
    gb_pad64(&out);
    gb_push(&out, blob.p, blob.n);
    free(js.p);
    free(blob.p);
    return out;
}

// ---- Exact double-precision reference of guard_file.py `fits()` -------------

static double d_gelu(double x) { return 0.5 * x * (1.0 + erf(x / sqrt(2.0))); }

static void ref_side(const float * nw, const float * nb, const float * aw, const float * ab,
                     const float * tw, const float * tb, const float * bw, const float * bb,
                     int D, int T, const float * x, const uint8_t * ok, double * out_y, double * out_q) {
    double * y0 = (double *) calloc((size_t) T * 256u, sizeof(double));
    double   xn[1024];
    for (int t = 0; t < T; ++t) {
        if (!ok[t]) continue;
        double m = 0.0;
        for (int i = 0; i < D; ++i) m += (double) x[t * D + i];
        m /= (double) D;
        double v = 0.0;
        for (int i = 0; i < D; ++i) { double d = (double) x[t * D + i] - m; v += d * d; }
        double inv = 1.0 / sqrt(v / (double) D + 1e-5);
        for (int i = 0; i < D; ++i) xn[i] = ((double) x[t * D + i] - m) * inv * (double) nw[i] + (double) nb[i];
        for (int r = 0; r < 256; ++r) {
            double s = (double) ab[r];
            for (int c = 0; c < D; ++c) s += xn[c] * (double) aw[r * D + c];
            y0[t * 256 + r] = d_gelu(s);
        }
    }
    for (int t = 0; t < T; ++t) {
        double yg[256];
        for (int c = 0; c < 256; ++c) {
            double s = y0[t * 256 + c] + (double) tb[c];
            for (int k = 0; k < 5; ++k) {
                int src = t + k - 2;
                if (src >= 0 && src < T) s += y0[src * 256 + c] * (double) tw[c * 5 + k];
            }
            if (out_y) out_y[t * 256 + c] = s;
            yg[c] = d_gelu(s);
        }
        double n2 = 0.0, q[128];
        for (int r = 0; r < 128; ++r) {
            double s = (double) bb[r];
            for (int c = 0; c < 256; ++c) s += yg[c] * (double) bw[r * 256 + c];
            q[r] = s;
            n2 += s * s;
        }
        double inv = 1.0 / (sqrt(n2) > 1e-12 ? sqrt(n2) : 1e-12);
        for (int r = 0; r < 128; ++r) out_q[t * 128 + r] = q[r] * inv;
    }
    free(y0);
}

static double ref_fits(const synth_guard * sg, const float * snd, int T, const float * mth, const uint8_t * face, int S) {
    float *   v  = (float *) calloc((size_t) T * 512u, sizeof(float));
    uint8_t * ok = (uint8_t *) calloc((size_t) T, 1);
    uint8_t * f  = (uint8_t *) calloc((size_t) T, 1);
    int       n  = S < T ? S : T;
    memcpy(v, mth, (size_t) n * 512u * sizeof(float));
    for (int i = 0; i < n; ++i) f[i] = face[i] ? 1u : 0u;
    memset(ok, 1, (size_t) T);
    double * hx = (double *) calloc((size_t) T * 256u, sizeof(double));
    double * a  = (double *) calloc((size_t) T * 128u, sizeof(double));
    double * b  = (double *) calloc((size_t) T * 128u, sizeof(double));
    ref_side(sg->x_nw, sg->x_nb, sg->x_aw, sg->x_ab, sg->x_tw, sg->x_tb, sg->x_bw, sg->x_bb, 1024, T, snd, ok, hx, a);
    ref_side(sg->v_nw, sg->v_nb, sg->v_aw, sg->v_ab, sg->v_tw, sg->v_tb, sg->v_bw, sg->v_bb, 512,  T, v,   f,  NULL, b);
    double sc = exp((double) sg->scale[0]), up = 0.0, down = 0.0;
    for (int t = 0; t < T; ++t) {
        if (!f[t]) continue;
        double qs[64];
        int    nq = 0;
        double mx = -1e30;
        for (int l = -25; l <= 25; ++l) {
            if (l > -4 && l < 4) continue;
            int j = t + l;
            if (j < 0 || j >= T || !f[j]) continue;
            double d = 0.0;
            for (int c = 0; c < 128; ++c) d += a[t * 128 + c] * b[j * 128 + c];
            d *= sc;
            qs[nq++] = d;
            if (d > mx) mx = d;
        }
        if (nq < 3) continue;
        double se = 0.0;
        for (int i = 0; i < nq; ++i) se += exp(qs[i] - mx);
        double d0 = 0.0;
        for (int c = 0; c < 128; ++c) d0 += a[t * 128 + c] * b[t * 128 + c];
        d0 *= sc;
        double dot = (double) sg->w_b[0];
        for (int c = 0; c < 256; ++c) dot += hx[t * 256 + c] * (double) sg->w_w[c];
        double ut = 1.0 / (1.0 + exp(-dot));
        up += ut * (d0 - (mx + log(se / (double) nq)));
        down += ut;
    }
    free(v); free(ok); free(f); free(hx); free(a); free(b);
    return down > 1.0 ? up / down : 0.0;
}

int main(void) {
    // 1. Build synthetic ORGUARD1 and test corruption/binding rejection.
    synth_guard * sg = (synth_guard *) calloc(1, sizeof(*sg));
    fill_rand(sg->x_nw, 1024, 0.2f, 1.0f); fill_rand(sg->x_nb, 1024, 0.1f, 0.0f);
    fill_rand(sg->x_aw, 256 * 1024, 0.04f, 0.0f); fill_rand(sg->x_ab, 256, 0.1f, 0.0f);
    fill_rand(sg->x_tw, 256 * 5, 0.1f, 0.0f); fill_rand(sg->x_tb, 256, 0.1f, 0.0f);
    fill_rand(sg->x_bw, 128 * 256, 0.05f, 0.0f); fill_rand(sg->x_bb, 128, 0.1f, 0.0f);
    fill_rand(sg->v_nw, 512, 0.2f, 1.0f); fill_rand(sg->v_nb, 512, 0.1f, 0.0f);
    fill_rand(sg->v_aw, 256 * 512, 0.05f, 0.0f); fill_rand(sg->v_ab, 256, 0.1f, 0.0f);
    fill_rand(sg->v_tw, 256 * 5, 0.1f, 0.0f); fill_rand(sg->v_tb, 256, 0.1f, 0.0f);
    fill_rand(sg->v_bw, 128 * 256, 0.05f, 0.0f); fill_rand(sg->v_bb, 128, 0.1f, 0.0f);
    fill_rand(sg->w_w, 256, 0.1f, 0.0f); sg->w_b[0] = 0.5f; sg->scale[0] = 2.0f;

    uint8_t esha[32], bad_esha[32];
    for (int i = 0; i < 32; ++i) esha[i] = (uint8_t) (0x30 + i);
    memcpy(bad_esha, esha, 32); bad_esha[0] ^= 1u;

    gbuf        file = serialize_synth_guard(sg, esha, 0.95f);
    const char * err = NULL;
    CHECK(ore_guard_open_memory(file.p, file.n, bad_esha, &err) == NULL, "guard: wrong eyes_sha256 accepted");
    file.p[0] ^= 1u; CHECK(ore_guard_open_memory(file.p, file.n, esha, &err) == NULL, "guard: bad magic"); file.p[0] ^= 1u;
    file.p[22] = 1u; CHECK(ore_guard_open_memory(file.p, file.n, esha, &err) == NULL, "guard: non-zero reserved"); file.p[22] = 0u;
    file.p[file.n - 1] ^= 1u; CHECK(ore_guard_open_memory(file.p, file.n, esha, &err) == NULL, "guard: crc bit-flip"); file.p[file.n - 1] ^= 1u;
    CHECK(ore_guard_open_memory(file.p, 31, esha, &err) == NULL, "guard: truncated");

    ore_guard * g = ore_guard_open_memory(file.p, file.n, esha, &err);
    CHECK(g != NULL && fabsf(ore_guard_border(g) - 0.95f) < 1e-5f, "guard: open valid (%s)", err ? err : "");
    uint8_t got_esha[32];
    CHECK(ore_guard_eyes_sha256(g, got_esha) == 1 && memcmp(got_esha, esha, 32) == 0, "guard: eyes_sha256");

    // 2. Numeric exactness vs double ref AND chunked streaming parity for S < T, S == T, S > T.
    const int cases[3][2] = { { 42, 37 }, { 40, 40 }, { 36, 47 } };
    ore_guard_state * st = ore_guard_state_open(g, 2);
    for (int ci = 0; ci < 3; ++ci) {
        const int T = cases[ci][0], S = cases[ci][1];
        float *   snd  = (float *) malloc((size_t) T * 1024u * sizeof(float));
        float *   mth  = (float *) malloc((size_t) S * 512u * sizeof(float));
        uint8_t * face = (uint8_t *) malloc((size_t) S);
        fill_rand(snd, T * 1024, 0.7f, 0.0f);
        fill_rand(mth, S * 512, 0.7f, 0.0f);
        for (int i = 0; i < S; ++i) face[i] = (i >= 12 && i <= 16) ? 0u : 1u;

        const double ref = ref_fits(sg, snd, T, mth, face, S);
        int          fc1 = 0, fc2 = 0;
        const float  whole = ore_guard_score(g, st, snd, T, mth, face, S, &fc1);
        CHECK(fabs((double) whole - ref) < 1e-4, "guard case %d (T=%d S=%d): whole=%.6f ref=%.6f", ci, T, S, whole, ref);

        // Chunked work-ahead feed (1, 2, 5, 13, rest) must match whole to < 1e-6!
        ore_guard_begin(st);
        const int chunks[5] = { 1, 2, 5, 13, 100 };
        int mp = 0, sp = 0;
        for (int k = 0; k < 5 && mp < S; ++k) {
            int n = S - mp < chunks[k] ? S - mp : chunks[k];
            CHECK(ore_guard_feed_mouth(st, mth + (size_t) mp * 512u, face + mp, n) == ORE_OK, "feed mouth chunk");
            mp += n;
        }
        for (int k = 0; k < 5 && sp < T; ++k) {
            int n = T - sp < chunks[k] ? T - sp : chunks[k];
            CHECK(ore_guard_feed_sound(st, snd + (size_t) sp * 1024u, n) == ORE_OK, "feed sound chunk");
            sp += n;
        }
        const float streamed = ore_guard_finish(st, &fc2);
        CHECK(fc1 == fc2 && fabsf(streamed - whole) < 1e-5f,
              "guard case %d: streamed=%.6f whole=%.6f fc=%d/%d", ci, streamed, whole, fc2, fc1);
        free(snd); free(mth); free(face);
    }
    ore_guard_state_trim(st);
    ore_guard_state_close(st);
    ore_guard_close(g);
    free(file.p);
    free(sg);

    // 3. Frozen whole-take rule (point 0 CALM through point 5 Floor) + loops + doors.
    CHECK(!ore_guard_text_loops("please send the plan today"), "loops: normal sentence");
    CHECK(ore_guard_text_loops("no no no no no no no no no no no no"), "loops: 12 repeated words");
    CHECK(ore_guard_text_loops("uh um a b a b a b a b a b a b a b a b a b a b a b a b"), "loops: 24+ tidy < half");
    CHECK(ore_guard_text_says("hello world") && !ore_guard_text_says("") && !ore_guard_text_says("   "), "says: basic");

    // Doors from plain FDDT
    float fddt_quiet[20 * 4], fddt_wide[20 * 4], fddt_narrow[20 * 4];
    for (int t = 0; t < 20; ++t) {
        fddt_quiet[4 * t + 0] = 0.6f; fddt_quiet[4 * t + 1] = 0.6f; fddt_quiet[4 * t + 2] = 0.5f; fddt_quiet[4 * t + 3] = 1.0f;
        fddt_wide[4 * t + 0]  = (t < 6) ? 0.1f : 0.6f; fddt_wide[4 * t + 1] = 0.5f; fddt_wide[4 * t + 2] = 0.5f; fddt_wide[4 * t + 3] = 1.0f;
        fddt_narrow[4 * t + 0] = 0.1f; fddt_narrow[4 * t + 1] = 0.2f; fddt_narrow[4 * t + 2] = 0.5f; fddt_narrow[4 * t + 3] = 1.0f;
    }
    int nar = 0, wid = 0;
    ore_guard_doors_from_fddt(fddt_quiet, 20, &nar, &wid);  CHECK(!nar && !wid, "doors: quiet");
    ore_guard_doors_from_fddt(fddt_wide, 20, &nar, &wid);   CHECK(!nar && wid, "doors: wide only");
    ore_guard_doors_from_fddt(fddt_narrow, 20, &nar, &wid); CHECK(nar && wid, "doors: narrow+wide");

    const char * out = NULL;
    ore_guard_rule_in r;
    memset(&r, 0, sizeof r);
    r.camera_on = 1; r.wide_door_open = 1; r.narrow_door_open = 1; r.face_steps = 30;
    r.guard_score = 1.5f; r.border = 0.95f; r.lip_sync_score = 1.0f; r.lip_sync_floor = 4.5f;
    r.text_N = "N"; r.text_K = "K"; r.text_E = "E"; r.text_L = "L"; r.text_floor = "APP";

    // Wide door shut -> N
    r.wide_door_open = 0;
    CHECK(ore_guard_rule(&r, &out) == ORE_GUARD_PICK_N && strcmp(out, "N") == 0, "rule: wide shut -> N");
    r.wide_door_open = 1;
    // Guard >= border -> E; E loops -> L; L empty -> CALM(K)
    CHECK(ore_guard_rule(&r, &out) == ORE_GUARD_PICK_E && strcmp(out, "E") == 0 && !ore_guard_needs_calm_k(&r), "rule: >=border -> E");
    r.text_E = "no no no no no no no no no no no no";
    CHECK(ore_guard_rule(&r, &out) == ORE_GUARD_PICK_L && strcmp(out, "L") == 0, "rule: E loops -> L");
    r.text_L = "";
    CHECK(ore_guard_rule(&r, &out) == ORE_GUARD_PICK_K && strcmp(out, "K") == 0 && ore_guard_needs_calm_k(&r), "rule: E loops L empty -> CALM(K)");
    // Guard < border -> CALM (K when narrow open, N when narrow shut)
    r.text_E = "E"; r.text_L = "L"; r.guard_score = 0.5f;
    CHECK(ore_guard_rule(&r, &out) == ORE_GUARD_PICK_K && strcmp(out, "K") == 0, "rule: <border narrow -> K");
    r.narrow_door_open = 0;
    CHECK(ore_guard_rule(&r, &out) == ORE_GUARD_PICK_N && strcmp(out, "N") == 0 && !ore_guard_needs_calm_k(&r), "rule: <border wide-only -> N");
    // Face steps < 13 -> CALM even if guard_score >= border
    r.narrow_door_open = 1; r.guard_score = 2.0f; r.face_steps = 12;
    CHECK(ore_guard_rule(&r, &out) == ORE_GUARD_PICK_K && strcmp(out, "K") == 0, "rule: <13 face -> CALM");
    // E and L both empty -> empty (silent owner), unless Floor triggers!
    r.face_steps = 30; r.text_E = ""; r.text_L = "  "; r.lip_sync_score = 3.0f;
    CHECK(ore_guard_rule(&r, &out) == ORE_GUARD_PICK_EMPTY && strcmp(out, "") == 0, "rule: silent owner -> empty");
    r.lip_sync_score = 4.6f;
    CHECK(ore_guard_rule(&r, &out) == ORE_GUARD_PICK_FLOOR && strcmp(out, "APP") == 0, "rule: floor override");
    // Runaway > 8 words/s rejection when take_seconds > 0
    CHECK(!ore_guard_text_says_for("one two three four five six seven eight nine", 1.0), "says_for: >8 wps rejected");
    CHECK(ore_guard_text_says_for("one two three four five six", 1.0), "says_for: 6 wps accepted");
    r.text_E = "one two three four five six seven eight nine"; r.text_L = "L"; r.take_seconds = 1.0;
    CHECK(ore_guard_rule(&r, &out) == ORE_GUARD_PICK_L && strcmp(out, "L") == 0, "rule: E >8 wps -> L");

    printf("test_guard: %d checks, %d failed\n", g_checks, g_fails);
    return g_fails ? 1 : 0;
}
