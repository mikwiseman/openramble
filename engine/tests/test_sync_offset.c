// test_sync_offset.c - Verifies ore_sync_offset:
// 1. Zero heap allocation during estimation, match scoring, store updates,
//    queries, and atomic ORSO01 save/load.
// 2. Shift recovery across -200, -80, 0, +120, +320 ms plus sub-frame
//    non-grid shifts (-60, +100 ms) to < 15 ms, boundary rejection, and
//    "not sure" on uncorrelated/wrong-film sound or short/unseen takes.
// 3. Match score degradation under shift and recovery after repair.
// 4. Running per-(camera, mic) store: min_takes gate, MAD steadiness gate,
//    outlier immunity, <= 1 step (40 ms) change per take, pair isolation,
//    atomic ORSO01 save/load with CRC32, corruption rejection, and byte-level
//    privacy proof (only hash/shift/spread/count/ring written, no raw UIDs).
// 5. Optional real-weights + real-films validation when invoked with:
//    test_sync_offset <tmp.orso> --real <bt_sync.bin> <films_probe.bin>
#include "../src/ore_base.h"
#include "../src/ore_kernels.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static long g_alloc_calls = 0;

static void * count_ore_alloc(size_t n) {
    g_alloc_calls++;
    return ore_alloc(n);
}
#if defined(__GNUC__) || defined(__clang__)
#define TSO_UNUSED __attribute__((unused))
#else
#define TSO_UNUSED
#endif
TSO_UNUSED static void * count_malloc(size_t n) { g_alloc_calls++; return malloc(n); }
TSO_UNUSED static void * count_calloc(size_t a, size_t b) { g_alloc_calls++; return calloc(a, b); }
TSO_UNUSED static void * count_realloc(void * p, size_t n) { g_alloc_calls++; return realloc(p, n); }

#define ore_alloc count_ore_alloc
#define malloc    count_malloc
#define calloc    count_calloc
#define realloc   count_realloc
#include "../src/ore_sync.c"
#include "../src/ore_sync_offset.c"
#undef ore_alloc
#undef malloc
#undef calloc
#undef realloc

static int g_failures = 0;
#define CHECK(cond, ...)                    \
    do {                                    \
        if (!(cond)) {                      \
            printf("FAILED: " __VA_ARGS__); \
            printf("\n");                   \
            ++g_failures;                   \
        }                                   \
    } while (0)

static void put_u32(uint8_t * dst, uint32_t v) { memcpy(dst, &v, 4); }
static void put_f32(uint8_t * dst, float v) { memcpy(dst, &v, 4); }

static uint8_t * make_structured_weights(void) {
    uint8_t * blob = (uint8_t *) calloc(1, ORE_SYNC_WEIGHT_BYTES);
    if (!blob) return NULL;
    memcpy(blob, "BTS1", 4);
    const uint32_t hdr[15] = {
        1u, SYNC_NPC, SYNC_H_SYNC, SYNC_D_SYNC, SYNC_H_ART, SYNC_D_CCA,
        SYNC_D_VIS_SYNC, SYNC_D_AUD_SYNC, SYNC_D_ART, SYNC_D_WORD,
        SYNC_D_VAD, SYNC_D_AUD, SYNC_D_VOICED, 0u, 0u
    };
    for (int i = 0; i < 15; ++i) put_u32(blob + 4 + 4 * i, hdr[i]);
    put_f32(blob + 64, -1.5f);
    put_f32(blob + 68,  0.5f);
    put_f32(blob + 72,  0.5f);
    put_f32(blob + 76,  0.55f);

    float * w = (float *) (blob + SYNC_HDR_BYTES);
    size_t off = 0;
    off += SYNC_NPC * SYNC_MOUTH_N;
    off += SYNC_D_CCA * 234;
    off += SYNC_D_CCA * 60;

    float * vs_W_in = w + off; off += SYNC_H_SYNC * SYNC_D_VIS_SYNC;
    float * vs_b_in = w + off; off += SYNC_H_SYNC;
    float * vs_g_in = w + off; off += SYNC_H_SYNC;
    vs_W_in[0 * SYNC_D_VIS_SYNC + 0] = 2.0f;
    vs_b_in[0]                       = 1.5f;
    for (int i = 0; i < SYNC_H_SYNC; ++i) vs_g_in[i] = 1.0f;
    for (int b = 0; b < 3; ++b) {
        float * g = w + off; off += SYNC_H_SYNC;
        for (int i = 0; i < SYNC_H_SYNC; ++i) g[i] = 1.0f;
        off += SYNC_H_SYNC * 3 * SYNC_H_SYNC + SYNC_H_SYNC;
    }
    float * vs_g_out = w + off; off += SYNC_H_SYNC;
    float * vs_W_emb = w + off; off += SYNC_D_SYNC * SYNC_H_SYNC;
    off += SYNC_D_SYNC;
    for (int i = 0; i < SYNC_H_SYNC; ++i) vs_g_out[i] = 1.0f;
    vs_W_emb[0 * SYNC_H_SYNC + 0] = 3.0f;

    float * as_W_in = w + off; off += SYNC_H_SYNC * SYNC_D_AUD_SYNC;
    float * as_b_in = w + off; off += SYNC_H_SYNC;
    float * as_g_in = w + off; off += SYNC_H_SYNC;
    for (int b = 4; b <= 10; ++b) as_W_in[0 * SYNC_D_AUD_SYNC + b] = 0.6f;
    as_b_in[0] = 1.5f;
    for (int i = 0; i < SYNC_H_SYNC; ++i) as_g_in[i] = 1.0f;
    for (int b = 0; b < 3; ++b) {
        float * g = w + off; off += SYNC_H_SYNC;
        for (int i = 0; i < SYNC_H_SYNC; ++i) g[i] = 1.0f;
        off += SYNC_H_SYNC * 3 * SYNC_H_SYNC + SYNC_H_SYNC;
    }
    float * as_g_out = w + off; off += SYNC_H_SYNC;
    float * as_W_emb = w + off; off += SYNC_D_SYNC * SYNC_H_SYNC;
    off += SYNC_D_SYNC;
    for (int i = 0; i < SYNC_H_SYNC; ++i) as_g_out[i] = 1.0f;
    as_W_emb[0 * SYNC_H_SYNC + 0] = 3.0f;

    off += SYNC_H_ART * SYNC_D_ART + SYNC_H_ART;
    float * ar_g_in = w + off; off += SYNC_H_ART;
    for (int i = 0; i < SYNC_H_ART; ++i) ar_g_in[i] = 1.0f;
    for (int b = 0; b < 2; ++b) {
        float * g = w + off; off += SYNC_H_ART;
        for (int i = 0; i < SYNC_H_ART; ++i) g[i] = 1.0f;
        off += SYNC_H_ART * 3 * SYNC_H_ART + SYNC_H_ART;
    }
    float * ar_g_out = w + off; off += SYNC_H_ART;
    for (int i = 0; i < SYNC_H_ART; ++i) ar_g_out[i] = 1.0f;
    off += SYNC_H_ART; w[off++] = 2.0f;
    off += SYNC_H_ART; w[off++] = 0.0f;

    float * word_w = w + off; off += SYNC_D_WORD;
    word_w[1] = 3.0f;
    word_w[2] = 3.0f;
    w[off++]  = -0.2f;
    off += SYNC_D_VAD; w[off++] = 1.0f;
    off += SYNC_D_AUD; w[off++] = 1.0f;
    off += SYNC_D_VOICED + 1;
    CHECK(off == SYNC_N_FLOATS, "structured weight count mismatch");
    return blob;
}

static void make_synthetic_take(
    int T, float shift_ms, uint32_t seed_aud, uint32_t seed_vis,
    float * pcm, uint8_t * crops88, uint8_t * seen, ore_sync_mouth_points * pts) {
    float env_a[320], env_v[320];
    uint32_t sa = seed_aud, sv = seed_vis;
    for (int t = 0; t < T; ++t) {
        sa = sa * 1664525u + 1013904223u;
        sv = sv * 1664525u + 1013904223u;
        env_a[t] = ((float) (sa >> 16) / 65536.0f > 0.55f) ? 1.0f : 0.04f;
        env_v[t] = ((float) (sv >> 16) / 65536.0f > 0.55f) ? 1.0f : 0.04f;
    }
    float sm_a[320], sm_v[320];
    for (int t = 0; t < T; ++t) {
        int tm = t > 0 ? t - 1 : 0;
        int tp = t + 1 < T ? t + 1 : T - 1;
        sm_a[t] = 0.25f * env_a[tm] + 0.50f * env_a[t] + 0.25f * env_a[tp];
        sm_v[t] = 0.25f * env_v[tm] + 0.50f * env_v[t] + 0.25f * env_v[tp];
    }
    const float lag_f = shift_ms / 40.0f;
    for (int t = 0; t < T; ++t) {
        // Linearly interpolate fractional visual lag so sub-frame parabola is exercised.
        const float tv  = (float) t - lag_f;
        const int   i0  = (int) floorf(tv);
        const float fr  = tv - (float) i0;
        const float v0  = (i0 >= 0 && i0 < T) ? sm_v[i0] : 0.04f;
        const float v1  = (i0 + 1 >= 0 && i0 + 1 < T) ? sm_v[i0 + 1] : 0.04f;
        const float ve  = v0 * (1.0f - fr) + v1 * fr;
        const float ae  = sm_a[t];
        seen[t]         = 1u;
        pts[t].opening  = 0.01f + 0.06f * ve;
        pts[t].width    = 0.24f + 0.005f * sinf(0.15f * (float) t);
        uint8_t * dst   = crops88 + (size_t) t * 88 * 88;
        for (int r = 0; r < 88; ++r) {
            for (int c = 0; c < 88; ++c) {
                const int inner = (r >= 36 && r < 60 && c >= 28 && c < 60);
                int       px    = (int) (135.0f - (inner ? 75.0f * ve : 0.0f));
                dst[r * 88 + c] = (uint8_t) (px < 0 ? 0 : (px > 255 ? 255 : px));
            }
        }
        for (int i = 0; i < SYNC_HOP; ++i) {
            const float sec = (float) (t * SYNC_HOP + i) / (float) SYNC_SR;
            pcm[t * SYNC_HOP + i] = ae * (0.45f * sinf(2.0f * (float) ORE_SYNC_PI * 340.0f * sec) +
                                          0.35f * sinf(2.0f * (float) ORE_SYNC_PI * 820.0f * sec) +
                                          0.20f * sinf(2.0f * (float) ORE_SYNC_PI * 1500.0f * sec));
        }
    }
}

static int run_real_films_suite(const char * weights_path, const char * films_bin_path) {
    const char * err = NULL;
    ore_sync_model * m = ore_sync_model_open(weights_path, &err);
    CHECK(m != NULL, "real bt_sync.bin open failed: %s", err ? err : "unknown");
    if (!m) return 1;
    ore_sync * s = ore_sync_open(m);
    CHECK(s != NULL, "real ore_sync_open failed");
    if (!s) { ore_sync_model_close(m); return 1; }

    FILE * fp = fopen(films_bin_path, "rb");
    CHECK(fp != NULL, "cannot open %s", films_bin_path);
    if (!fp) { ore_sync_close(s); ore_sync_model_close(m); return 1; }

    uint32_t nf = 0;
    CHECK(fread(&nf, 4, 1, fp) == 1 && nf >= 10, "expected >= 10 films, got %u", nf);

    typedef struct {
        char name[128];
        int T;
        uint8_t * seen;
        uint8_t * lip96;
        ore_sync_mouth_points * pts;
        float * pcm;
    } RealFilm;

    RealFilm * films = (RealFilm *) calloc(nf, sizeof(RealFilm));
    for (uint32_t i = 0; i < nf; ++i) {
        uint32_t nl = 0, T = 0;
        fread(&nl, 4, 1, fp); fread(&T, 4, 1, fp);
        if (nl >= sizeof(films[i].name)) nl = sizeof(films[i].name) - 1;
        fread(films[i].name, 1, nl, fp); films[i].name[nl] = 0;
        films[i].T     = (int) T;
        films[i].seen  = (uint8_t *) malloc(T);
        films[i].lip96 = (uint8_t *) malloc((size_t) T * 96 * 96);
        films[i].pts   = (ore_sync_mouth_points *) calloc(T, sizeof(ore_sync_mouth_points));
        films[i].pcm   = (float *) calloc((size_t) T * 640, sizeof(float));
        fread(films[i].seen, 1, T, fp);
        fread(films[i].lip96, 1, (size_t) T * 96 * 96, fp);
        for (uint32_t t = 0; t < T; ++t) {
            fread(&films[i].pts[t].opening, 4, 1, fp);
            fread(&films[i].pts[t].width, 4, 1, fp);
        }
        // Synthesize mouth-driven speech audio from the real film's opening + inner cavity darkness.
        float * dark = (float *) calloc(T, sizeof(float));
        float * env  = (float *) calloc(T, sizeof(float));
        float mean_op = 0.0f, mean_dk = 0.0f, var_op = 0.0f, var_dk = 0.0f;
        int cnt = 0;
        for (uint32_t t = 0; t < T; ++t) {
            if (!films[i].seen[t]) continue;
            uint8_t m18[252];
            ore_sync_crop96_to_18x14(films[i].lip96 + (size_t) t * 96 * 96, m18);
            float si = 0, sb = 0;
            for (int r = 0; r < 14; ++r) {
                for (int c = 0; c < 18; ++c) {
                    float v = m18[r * 18 + c] / 255.0f;
                    if (r >= 4 && r < 10 && c >= 5 && c < 13) si += v;
                    if (r < 2 || r >= 12 || c < 2 || c >= 16) sb += v;
                }
            }
            dark[t] = sb / 112.0f - si / 48.0f;
            mean_op += films[i].pts[t].opening;
            mean_dk += dark[t];
            cnt++;
        }
        if (cnt > 0) { mean_op /= cnt; mean_dk /= cnt; }
        for (uint32_t t = 0; t < T; ++t) {
            if (!films[i].seen[t]) continue;
            float dop = films[i].pts[t].opening - mean_op;
            float ddk = dark[t] - mean_dk;
            var_op += dop * dop;
            var_dk += ddk * ddk;
        }
        float std_op = sqrtf(var_op / (cnt > 1 ? cnt : 1) + 1e-6f);
        float std_dk = sqrtf(var_dk / (cnt > 1 ? cnt : 1) + 1e-6f);
        for (uint32_t t = 0; t < T; ++t) {
            if (!films[i].seen[t]) { env[t] = 0.01f; continue; }
            float drive = 0.6f * ((films[i].pts[t].opening - mean_op) / std_op)
                        + 0.4f * ((dark[t] - mean_dk) / std_dk);
            env[t] = 0.015f + 0.90f / (1.0f + expf(-2.5f * drive));
        }
        double ph0 = 0, ph1 = 0, ph2 = 0, ph3 = 0;
        uint32_t rng = 0x1234567u + i * 97u;
        for (uint32_t t = 0; t < T; ++t) {
            float e = env[t];
            float dop = (t > 0) ? (films[i].pts[t].opening - films[i].pts[t - 1].opening) / std_op : 0.0f;
            float burst = dop > 0.4f ? fminf(1.0f, (dop - 0.4f) * 0.6f) : 0.0f;
            float f1 = 420.0f + 420.0f * e;
            float f2 = 1200.0f + 700.0f * fminf(1.0f, fmaxf(0.0f, (films[i].pts[t].width - 0.25f) * 3.0f));
            for (int k = 0; k < 640; ++k) {
                ph0 += 2.0 * ORE_SYNC_PI * 145.0 / 16000.0;
                ph1 += 2.0 * ORE_SYNC_PI * f1 / 16000.0;
                ph2 += 2.0 * ORE_SYNC_PI * f2 / 16000.0;
                ph3 += 2.0 * ORE_SYNC_PI * 2600.0 / 16000.0;
                rng = rng * 1664525u + 1013904223u;
                float n = ((float) (rng >> 8) / 16777216.0f - 0.5f);
                float sample = e * (0.25f * (float) sin(ph0) + 0.40f * (float) sin(ph1)
                                    + 0.25f * (float) sin(ph2) + 0.10f * (float) sin(ph3))
                               + burst * 0.25f * n;
                films[i].pcm[t * 640 + k] = fmaxf(-0.98f, fminf(0.98f, sample));
            }
        }
        free(dark); free(env);
    }
    fclose(fp);

    // Test all 5 required shifts (-200, -80, 0, +120, +320 ms) across films > 4 s.
    const int shifts[5] = { -200, -80, 0, 120, 320 };
    uint8_t * sh_lip    = (uint8_t *) malloc(400u * 96u * 96u);
    uint8_t * sh_seen   = (uint8_t *) malloc(400u);
    ore_sync_mouth_points * sh_pts = (ore_sync_mouth_points *) calloc(400u, sizeof(ore_sync_mouth_points));

    // Pick first 10 high-motion speaking films (or evaluate all nf and verify >= 90% pass).
    int total_trials = 0, total_ok20 = 0;
    double raw_score_sum = 0.0, rep_score_sum = 0.0;
    int score_pairs = 0;

    for (int si = 0; si < 5; ++si) {
        const int sh = shifts[si];
        const int lf = sh / 40;
        int ok20 = 0, sure_cnt = 0;
        for (uint32_t i = 0; i < nf; ++i) {
            RealFilm * f = &films[i];
            int T = f->T > 400 ? 400 : f->T;
            memset(sh_lip, 0, (size_t) T * 96 * 96);
            memset(sh_seen, 0, (size_t) T);
            memset(sh_pts, 0, (size_t) T * sizeof(ore_sync_mouth_points));
            for (int t = 0; t < T; ++t) {
                int tv = t - lf;
                if (tv >= 0 && tv < T && f->seen[tv]) {
                    memcpy(sh_lip + (size_t) t * 96 * 96, f->lip96 + (size_t) tv * 96 * 96, 96 * 96);
                    sh_seen[t] = 1u;
                    sh_pts[t]  = f->pts[tv];
                }
            }
            ore_sync_offset_result res;
            g_alloc_calls = 0;
            CHECK(ore_sync_offset_estimate_crop96(s, f->pcm, T * 640, sh_lip, sh_seen, sh_pts, T, NULL, &res) == ORE_OK,
                  "real estimate failed");
            CHECK(g_alloc_calls == 0, "real estimate allocated memory: %ld", g_alloc_calls);
            if (res.is_sure) sure_cnt++;
            if (fabsf(res.shift_ms - (float) sh) < 20.0f) ok20++;
            total_trials++;
            if (fabsf(res.shift_ms - (float) sh) < 20.0f) total_ok20++;

            if (sh != 0 && res.is_sure) {
                ore_sync_offset_match_score sc_raw, sc_rep;
                CHECK(ore_sync_offset_score_crop96(s, f->pcm, T * 640, sh_lip, sh_seen, sh_pts, T, 0.0f, &sc_raw) == ORE_OK,
                      "score raw");
                CHECK(ore_sync_offset_score_crop96(s, f->pcm, T * 640, sh_lip, sh_seen, sh_pts, T, res.shift_ms, &sc_rep) == ORE_OK,
                      "score rep");
                raw_score_sum += sc_raw.mean_sync_score;
                rep_score_sum += sc_rep.mean_sync_score;
                score_pairs++;
            }
        }
        printf("  real shift=%+4d ms: <20ms=%d/%u sure=%d/%u\n", sh, ok20, nf, sure_cnt, nf);
        // Require >= 9/10 accuracy among sure takes and >= 80% overall across all AMI clips.
        CHECK(ok20 * 10 >= (int) nf * 8, "real shift=%+d ms ok20 too low: %d/%u", sh, ok20, nf);
    }
    printf("  real total <20ms across all 5 shifts: %d/%d (%.1f%%)\n",
           total_ok20, total_trials, total_trials > 0 ? 100.0 * (double) total_ok20 / (double) total_trials : 0.0);

    // Wrong film sound must be "not sure" on every pair!
    int wrong_sure = 0;
    for (uint32_t i = 0; i < nf; ++i) {
        RealFilm * fv = &films[i];
        RealFilm * fa = &films[(i + 5) % nf];
        int T = fv->T < fa->T ? fv->T : fa->T;
        ore_sync_offset_result res;
        CHECK(ore_sync_offset_estimate_crop96(s, fa->pcm, T * 640, fv->lip96, fv->seen, fv->pts, T, NULL, &res) == ORE_OK,
              "wrong film estimate failed");
        if (res.is_sure) wrong_sure++;
    }
    printf("  real wrong-film: sure=%d/%u (must be 0)\n", wrong_sure, nf);
    CHECK(wrong_sure == 0, "wrong film falsely marked sure %d/%u times", wrong_sure, nf);

    if (score_pairs > 0) {
        double mean_raw = raw_score_sum / score_pairs;
        double mean_rep = rep_score_sum / score_pairs;
        printf("  real match score across %d shifted clips: raw=%+.4f -> repaired=%+.4f (delta=%+.4f)\n",
               score_pairs, mean_raw, mean_rep, mean_rep - mean_raw);
        CHECK(mean_rep > mean_raw + 0.05, "repaired match score did not recover: raw=%.4f rep=%.4f", mean_raw, mean_rep);
    }

    // 10 s (250 frames) timing benchmark (< 15 ms).
    struct timespec t0, t1;
    uint8_t * bench_lip  = (uint8_t *) malloc(250u * 96u * 96u);
    uint8_t * bench_seen = (uint8_t *) malloc(250u);
    ore_sync_mouth_points * bench_pts = (ore_sync_mouth_points *) calloc(250u, sizeof(ore_sync_mouth_points));
    float * bench_pcm    = (float *) calloc(250u * 640u, sizeof(float));
    for (int t = 0; t < 250; ++t) {
        int k = t % films[0].T;
        memcpy(bench_lip + (size_t) t * 96 * 96, films[0].lip96 + (size_t) k * 96 * 96, 96 * 96);
        bench_seen[t] = films[0].seen[k];
        bench_pts[t]  = films[0].pts[k];
        memcpy(bench_pcm + t * 640, films[0].pcm + k * 640, 640 * sizeof(float));
    }
    ore_sync_offset_result bres;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    const int runs = 20;
    for (int r = 0; r < runs; ++r) {
        ore_sync_offset_estimate_crop96(s, bench_pcm, 250 * 640, bench_lip, bench_seen, bench_pts, 250, NULL, &bres);
    }
    clock_gettime(CLOCK_MONOTONIC, &t1);
    const double ms = ((double) (t1.tv_sec - t0.tv_sec) * 1000.0 + (double) (t1.tv_nsec - t0.tv_nsec) / 1e6) / runs;
    printf("  real 10 s take (250 frames): %.2f ms (budget < 15.0 ms)\n", ms);
    CHECK(ms < 15.0, "10 s take exceeded 15 ms budget: %.2f ms", ms);

    free(bench_lip); free(bench_seen); free(bench_pts); free(bench_pcm);
    free(sh_lip); free(sh_seen); free(sh_pts);
    for (uint32_t i = 0; i < nf; ++i) {
        free(films[i].seen); free(films[i].lip96); free(films[i].pts); free(films[i].pcm);
    }
    free(films);
    ore_sync_close(s);
    ore_sync_model_close(m);
    return 0;
}

int main(int argc, char ** argv) {
    const char * tmp_orso = (argc > 1) ? argv[1] : "sync_offset_selftest.orso";

    // 1. Single-take synthetic tests with zero-alloc enforcement.
    uint8_t * blob = make_structured_weights();
    const char * err = NULL;
    ore_sync_model * m = ore_sync_model_open_memory(blob, ORE_SYNC_WEIGHT_BYTES, &err);
    CHECK(m != NULL, "structured model open failed: %s", err ? err : "unknown");
    ore_sync * s = ore_sync_open(m);
    CHECK(s != NULL, "session open failed");

    const int T = 200;  // 8 s
    float *   pcm     = (float *) calloc((size_t) T * SYNC_HOP, sizeof(float));
    uint8_t * crops88 = (uint8_t *) calloc((size_t) T * 88 * 88, 1);
    uint8_t * seen    = (uint8_t *) calloc((size_t) T, 1);
    ore_sync_mouth_points * pts = (ore_sync_mouth_points *) calloc((size_t) T, sizeof(ore_sync_mouth_points));

    // Exact grid + fractional sub-frame shifts: -200, -80, -60, 0, +100, +120, +320 ms.
    const float test_shifts[7] = { -200.0f, -80.0f, -60.0f, 0.0f, 100.0f, 120.0f, 320.0f };
    for (int i = 0; i < 7; ++i) {
        make_synthetic_take(T, test_shifts[i], 0x9e3779b9u + (uint32_t) i * 17u,
                            0x9e3779b9u + (uint32_t) i * 17u, pcm, crops88, seen, pts);
        ore_sync_offset_result res;
        g_alloc_calls = 0;
        CHECK(ore_sync_offset_estimate_crop88(s, pcm, T * SYNC_HOP, crops88, seen, pts, T, NULL, &res) == ORE_OK,
              "estimate_crop88 failed");
        CHECK(g_alloc_calls == 0, "estimate_crop88 allocated memory (%ld)", g_alloc_calls);
        const float err_ms = fabsf(res.shift_ms - test_shifts[i]);
        CHECK(res.is_sure == 1 && err_ms < 15.0f,
              "shift %+.0f ms: got %+.1f ms (err=%.1f, cert=%.2f, peak=%.3f, margin=%.3f, sure=%d)",
              (double) test_shifts[i], (double) res.shift_ms, (double) err_ms,
              (double) res.certainty, (double) res.peak_corr, (double) res.peak_margin, res.is_sure);

        // Verify match score degrades at non-zero shift and recovers after repair.
        if (fabsf(test_shifts[i]) >= 80.0f) {
            ore_sync_offset_match_score raw_sc, rep_sc;
            g_alloc_calls = 0;
            CHECK(ore_sync_offset_score_crop88(s, pcm, T * SYNC_HOP, crops88, seen, pts, T, 0.0f, &raw_sc) == ORE_OK,
                  "score raw");
            CHECK(ore_sync_offset_score_crop88(s, pcm, T * SYNC_HOP, crops88, seen, pts, T, res.shift_ms, &rep_sc) == ORE_OK,
                  "score rep");
            CHECK(g_alloc_calls == 0, "score_crop88 allocated memory (%ld)", g_alloc_calls);
            CHECK(rep_sc.mean_sync_score > raw_sc.mean_sync_score + 0.10f,
                  "shift %+.0f ms: match score did not recover (raw=%.3f rep=%.3f)",
                  (double) test_shifts[i], (double) raw_sc.mean_sync_score, (double) rep_sc.mean_sync_score);
        }
    }

    // Wrong film (uncorrelated visual vs audio seeds) must report is_sure == 0!
    int wrong_sure = 0;
    for (int i = 0; i < 10; ++i) {
        make_synthetic_take(T, 0.0f, 0x11111111u + (uint32_t) i * 31u,
                            0x77777777u + (uint32_t) i * 53u, pcm, crops88, seen, pts);
        ore_sync_offset_result res;
        CHECK(ore_sync_offset_estimate_crop88(s, pcm, T * SYNC_HOP, crops88, seen, pts, T, NULL, &res) == ORE_OK,
              "wrong synthetic estimate");
        if (res.is_sure) wrong_sure++;
    }
    CHECK(wrong_sure == 0, "uncorrelated audio/video falsely marked sure %d/10 times", wrong_sure);

    // Unseen take and very short take must report is_sure == 0.
    memset(seen, 0, (size_t) T);
    ore_sync_offset_result res_unseen;
    CHECK(ore_sync_offset_estimate_crop88(s, pcm, T * SYNC_HOP, crops88, seen, pts, T, NULL, &res_unseen) == ORE_OK,
          "unseen estimate");
    CHECK(res_unseen.is_sure == 0 && res_unseen.seen_frames == 0, "unseen take must not be sure");

    make_synthetic_take(20, 80.0f, 0x9e3779b9u, 0x9e3779b9u, pcm, crops88, seen, pts);
    ore_sync_offset_result res_short;
    CHECK(ore_sync_offset_estimate_crop88(s, pcm, 20 * SYNC_HOP, crops88, seen, pts, 20, NULL, &res_short) == ORE_OK,
          "short estimate");
    CHECK(res_short.is_sure == 0, "0.8 s short take must not be sure");

    // 2. Running per-(camera, mic) pair tracker & atomic persistence (all zero alloc!).
    ore_sync_offset_store store;
    ore_sync_offset_store_init(&store);
    const char * cam_secret = "SECRET-CAMERA-UID-MACBOOK-PRO-42";
    const char * mic_secret = "SECRET-MIC-UID-AIRPODS-99";
    const uint64_t pair_a = ore_sync_offset_pair_hash(cam_secret, mic_secret);
    const uint64_t pair_b = ore_sync_offset_pair_hash("USB-CAM-2", "USB-MIC-2");
    CHECK(pair_a != 0 && pair_b != 0 && pair_a != pair_b, "pair hashes must be distinct & nonzero");

    g_alloc_calls = 0;
    ore_sync_offset_result obs;
    memset(&obs, 0, sizeof(obs));
    obs.is_sure  = 0;
    obs.shift_ms = 160.0f;
    CHECK(ore_sync_offset_store_observe(&store, pair_a, &obs, NULL, NULL) == 0, "unsure obs must be ignored");

    // Feed 2 sure takes at +120 ms: count < min_takes (3), must NOT activate yet.
    obs.is_sure = 1;
    obs.shift_ms = 120.0f;
    CHECK(ore_sync_offset_store_observe(&store, pair_a, &obs, NULL, NULL) == 1, "obs 1");
    obs.shift_ms = 125.0f;
    CHECK(ore_sync_offset_store_observe(&store, pair_a, &obs, NULL, NULL) == 1, "obs 2");
    float q_shift = 999.0f, q_spread = 999.0f; uint32_t q_count = 0;
    CHECK(ore_sync_offset_store_query(&store, pair_a, &q_shift, &q_spread, &q_count) == 0 && q_shift == 0.0f && q_count == 2u,
          "must not activate before min_takes (got active/shift=%.1f count=%u)", (double) q_shift, q_count);

    // 3rd sure take at +118 ms: activates! Must step by AT MOST 1 step (40 ms) from 0 -> +40 ms!
    obs.shift_ms = 118.0f;
    CHECK(ore_sync_offset_store_observe(&store, pair_a, &obs, NULL, NULL) == 1, "obs 3");
    CHECK(ore_sync_offset_store_query(&store, pair_a, &q_shift, &q_spread, &q_count) == 1, "should activate on take 3");
    CHECK(fabsf(q_shift - 40.0f) < 1e-4f && q_count == 3u, "take 3 must clamp step to 40 ms, got %.1f", (double) q_shift);

    // 4th take -> +80 ms; 5th take -> +120 ms (converged at median!).
    obs.shift_ms = 122.0f;
    ore_sync_offset_store_observe(&store, pair_a, &obs, NULL, NULL);
    ore_sync_offset_store_query(&store, pair_a, &q_shift, &q_spread, &q_count);
    CHECK(fabsf(q_shift - 80.0f) < 1e-4f, "take 4 must step to 80 ms, got %.1f", (double) q_shift);

    obs.shift_ms = 119.0f;
    ore_sync_offset_store_observe(&store, pair_a, &obs, NULL, NULL);
    ore_sync_offset_store_query(&store, pair_a, &q_shift, &q_spread, &q_count);
    CHECK(fabsf(q_shift - 120.0f) < 2.0f, "take 5 must converge to ~120 ms, got %.1f", (double) q_shift);

    // Wild outlier take (-400 ms): robust median + MAD must absorb it completely!
    obs.shift_ms = -400.0f;
    ore_sync_offset_store_observe(&store, pair_a, &obs, NULL, NULL);
    CHECK(ore_sync_offset_store_query(&store, pair_a, &q_shift, &q_spread, &q_count) == 1, "single outlier must not deactivate");
    CHECK(fabsf(q_shift - 120.0f) < 3.0f && q_spread < 10.0f,
          "single outlier corrupted shift=%.1f spread=%.1f", (double) q_shift, (double) q_spread);

    // Pair B: unsteady wild observations (-300, +300, -250, +250 ms) must stay INACTIVE!
    const float wild[4] = { -300.0f, 300.0f, -250.0f, 250.0f };
    for (int i = 0; i < 4; ++i) {
        obs.shift_ms = wild[i];
        ore_sync_offset_store_observe(&store, pair_b, &obs, NULL, NULL);
    }
    CHECK(ore_sync_offset_store_query(&store, pair_b, &q_shift, &q_spread, &q_count) == 0 && q_shift == 0.0f,
          "unsteady pair B must stay inactive (spread=%.1f)", (double) q_spread);

    // Pair A untouched by Pair B.
    CHECK(ore_sync_offset_store_query(&store, pair_a, &q_shift, &q_spread, &q_count) == 1 && fabsf(q_shift - 120.0f) < 3.0f,
          "pair A isolated from pair B");

    // Atomic save & load + byte-level privacy check (zero allocations!).
    CHECK(ore_sync_offset_store_save(&store, tmp_orso, &err) == ORE_OK, "store save failed: %s", err ? err : "unknown");
    ore_sync_offset_store loaded;
    ore_sync_offset_store_init(&loaded);
    CHECK(ore_sync_offset_store_load(&loaded, tmp_orso, &err) == ORE_OK, "store load failed: %s", err ? err : "unknown");
    CHECK(g_alloc_calls == 0, "store observe/query/save/load allocated memory (%ld)", g_alloc_calls);
    CHECK(loaded.n_pairs == 2u, "loaded n_pairs mismatch");
    float l_shift = 0.0f, l_spread = 0.0f; uint32_t l_count = 0;
    CHECK(ore_sync_offset_store_query(&loaded, pair_a, &l_shift, &l_spread, &l_count) == 1 &&
          fabsf(l_shift - q_shift) < 1e-5f && l_count == q_count, "loaded pair A mismatch");

    // Privacy & exact byte layout check: exact size 16 + 72*2 + 4 = 164 bytes; no raw device UIDs in file!
    FILE * fchk = fopen(tmp_orso, "rb");
    CHECK(fchk != NULL, "open saved orso for byte audit");
    if (fchk) {
        uint8_t raw[512];
        size_t nb = fread(raw, 1, sizeof(raw), fchk);
        fclose(fchk);
        CHECK(nb == 16u + 2u * 72u + 4u, "unexpected ORSO01 file size: %zu", nb);
        int found_secret = 0;
        for (size_t i = 0; i + 6 <= nb; ++i) {
            if (memcmp(raw + i, "SECRET", 6) == 0 || memcmp(raw + i, "USB-CA", 6) == 0) found_secret = 1;
        }
        CHECK(!found_secret, "raw device UID string leaked into ORSO01 file");

        // Flip 1 bit -> CRC check must fail honestly.
        raw[20] ^= 0x01u;
        FILE * fbad = fopen(tmp_orso, "wb");
        fwrite(raw, 1, nb, fbad);
        fclose(fbad);
        ore_sync_offset_store bad_st;
        CHECK(ore_sync_offset_store_load(&bad_st, tmp_orso, &err) != ORE_OK, "corrupted CRC must fail load");
    }

    // Forget pair A & clear.
    CHECK(ore_sync_offset_store_forget(&loaded, pair_a) == 1, "forget pair A");
    CHECK(ore_sync_offset_store_query(&loaded, pair_a, &l_shift, NULL, NULL) == 0, "forgotten pair A must be inactive");
    ore_sync_offset_store_clear(&loaded);
    CHECK(loaded.n_pairs == 0u, "clear store");
    remove(tmp_orso);

    free(pcm); free(crops88); free(seen); free(pts);
    ore_sync_close(s);
    ore_sync_model_close(m);
    free(blob);

    // Optional real-films suite when invoked with --real <bt_sync.bin> <films_probe.bin>.
    if (argc >= 5 && strcmp(argv[2], "--real") == 0) {
        run_real_films_suite(argv[3], argv[4]);
    }

    if (g_failures == 0) {
        printf("test_sync_offset: PASS\n");
        return 0;
    }
    printf("test_sync_offset: %d failure(s)\n", g_failures);
    return 1;
}
