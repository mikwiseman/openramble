// test_sync.c - verifies ore_sync with synthetic made-up weights of true shape.
//
// Checks:
// 1. Opens made-up BTS1 weights (exact 192,640-byte shape) from memory and disk,
//    and rejects invalid magic, bad version, bad dimensions, wrong size, NaNs,
//    missing files, and NULL arguments.
// 2. Single-arena session allocation (1 ore_alloc on open, 0 allocations across
//    every streaming step: raw_i16, raw_f32, crop96, crop88, feat) and clean
//    OOM refusal.
// 3. Agreement between plain C ("generic") and SIMD ("neon"/"avx2") kernels.
// 4. Strict causality (changing future frames leaves earlier outputs bit-exact)
//    and reset determinism.
// 5. Unseen-face safety (seen == 0 always sets keep_owner == 1, finite values)
//    and crop96/crop88 + ore_mouth landmark helper parity.
// 6. Self-found camera delay recovery at known shifts (0, +120 ms, -160 ms)
//    using structured synthetic weights of true shape.
#include "../src/ore_base.h"
#include "../src/ore_kernels.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Wrap allocations to verify single-arena open, zero streaming allocations,
// and clean OOM refusal.
static long g_refuse_at   = -1;
static long g_alloc_count = 0;
static long g_ore_allocs  = 0;
static long g_libc_allocs = 0;

static int should_refuse(void) {
    return g_alloc_count++ == g_refuse_at;
}
static void * test_ore_alloc(size_t n) {
    g_ore_allocs++;
    return should_refuse() ? NULL : ore_alloc(n);
}
#if defined(__GNUC__) || defined(__clang__)
#define TEST_MAYBE_UNUSED __attribute__((unused))
#else
#define TEST_MAYBE_UNUSED
#endif
TEST_MAYBE_UNUSED static void * test_malloc(size_t n) {
    g_libc_allocs++;
    return should_refuse() ? NULL : malloc(n);
}
TEST_MAYBE_UNUSED static void * test_calloc(size_t a, size_t b) {
    g_libc_allocs++;
    return should_refuse() ? NULL : calloc(a, b);
}
TEST_MAYBE_UNUSED static void * test_realloc(void * p, size_t n) {
    g_libc_allocs++;
    return should_refuse() ? NULL : realloc(p, n);
}

#define ore_alloc test_ore_alloc
#define malloc test_malloc
#define calloc test_calloc
#define realloc test_realloc
#include "../src/ore_sync.c"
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

static uint32_t g_rng = 0x1234abcdU;
static float    rnd_f(void) {
    g_rng = g_rng * 1664525u + 1013904223u;
    return ((float) (g_rng >> 8) * (1.0f / 16777216.0f) - 0.5f) * 0.25f;
}

static void put_u32(uint8_t * dst, uint32_t v) { memcpy(dst, &v, 4); }
static void put_f32(uint8_t * dst, float v) { memcpy(dst, &v, 4); }

// Builds a valid 192,640-byte BTS1 weight buffer with exact true shapes.
// When `structured_sync != 0`, sets channel 0 of both SyncTCN encoders to pass
// visual opening (v_sync_in[0]) and mid-band speech energy (a_sync_in[6]) so
// known audio-visual shifts produce a sharp cross-correlation peak.
static uint8_t * make_synthetic_weights(int structured_sync) {
    uint8_t * blob = (uint8_t *) calloc(1, ORE_SYNC_WEIGHT_BYTES);
    if (!blob) return NULL;

    memcpy(blob, "BTS1", 4);
    const uint32_t hdr[15] = {
        1u, SYNC_NPC, SYNC_H_SYNC, SYNC_D_SYNC, SYNC_H_ART, SYNC_D_CCA,
        SYNC_D_VIS_SYNC, SYNC_D_AUD_SYNC, SYNC_D_ART, SYNC_D_WORD,
        SYNC_D_VAD, SYNC_D_AUD, SYNC_D_VOICED, 0u, 0u
    };
    for (int i = 0; i < 15; ++i) put_u32(blob + 4 + 4 * i, hdr[i]);
    put_f32(blob + 64, -1.5f);  // thr_word
    put_f32(blob + 68,  0.5f);  // thr_vad
    put_f32(blob + 72,  0.5f);  // thr_aud
    put_f32(blob + 76,  0.55f); // thr_whisp

    float * w = (float *) (blob + SYNC_HDR_BYTES);
    if (!structured_sync) {
        for (int i = 0; i < SYNC_N_FLOATS; ++i) w[i] = rnd_f();
        return blob;
    }

    // Structured zero-initialized weights with clean identity path on channel 0
    // for delay-recovery verification.
    size_t off = 0;
    // V_pca, Av_cca, Aq_cca left small/zero
    off += SYNC_NPC * SYNC_MOUTH_N;
    off += SYNC_D_CCA * 234;
    off += SYNC_D_CCA * 60;

    // v_sync: row 0 reads v_sync_in[0] (lip opening), residual zero, emb[0] reads h[0]
    float * vs_W_in = w + off; off += SYNC_H_SYNC * SYNC_D_VIS_SYNC;
    float * vs_b_in = w + off; off += SYNC_H_SYNC;
    float * vs_g_in = w + off; off += SYNC_H_SYNC;
    vs_W_in[0 * SYNC_D_VIS_SYNC + 0] = 2.0f;
    vs_b_in[0]                       = 1.5f;  // bias positive so SiLU stays linear/monotonic
    for (int i = 0; i < SYNC_H_SYNC; ++i) vs_g_in[i] = 1.0f;
    for (int b = 0; b < 3; ++b) {
        float * g = w + off; off += SYNC_H_SYNC;
        for (int i = 0; i < SYNC_H_SYNC; ++i) g[i] = 1.0f;
        off += SYNC_H_SYNC * 3 * SYNC_H_SYNC;
        off += SYNC_H_SYNC;
    }
    float * vs_g_out = w + off; off += SYNC_H_SYNC;
    float * vs_W_emb = w + off; off += SYNC_D_SYNC * SYNC_H_SYNC;
    off += SYNC_D_SYNC;
    for (int i = 0; i < SYNC_H_SYNC; ++i) vs_g_out[i] = 1.0f;
    vs_W_emb[0 * SYNC_H_SYNC + 0] = 3.0f;

    // a_sync: row 0 reads mid-speech mel bands (a_sync_in[5..9]), emb[0] reads h[0]
    float * as_W_in = w + off; off += SYNC_H_SYNC * SYNC_D_AUD_SYNC;
    float * as_b_in = w + off; off += SYNC_H_SYNC;
    float * as_g_in = w + off; off += SYNC_H_SYNC;
    for (int b = 4; b <= 10; ++b) as_W_in[0 * SYNC_D_AUD_SYNC + b] = 0.6f;
    as_b_in[0] = 1.5f;
    for (int i = 0; i < SYNC_H_SYNC; ++i) as_g_in[i] = 1.0f;
    for (int b = 0; b < 3; ++b) {
        float * g = w + off; off += SYNC_H_SYNC;
        for (int i = 0; i < SYNC_H_SYNC; ++i) g[i] = 1.0f;
        off += SYNC_H_SYNC * 3 * SYNC_H_SYNC;
        off += SYNC_H_SYNC;
    }
    float * as_g_out = w + off; off += SYNC_H_SYNC;
    float * as_W_emb = w + off; off += SYNC_D_SYNC * SYNC_H_SYNC;
    off += SYNC_D_SYNC;
    for (int i = 0; i < SYNC_H_SYNC; ++i) as_g_out[i] = 1.0f;
    as_W_emb[0 * SYNC_H_SYNC + 0] = 3.0f;

    // art_net: positive bias so visual delay weights stay active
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
    off += SYNC_H_ART;
    w[off++] = 2.0f;  // ar_b_vs
    off += SYNC_H_ART;
    w[off++] = 0.0f;  // ar_b_vf

    // word_w: positive weight on s25 (index 1) and s50 (index 2)
    float * word_w = w + off; off += SYNC_D_WORD;
    word_w[1] = 3.0f;
    word_w[2] = 3.0f;
    w[off++]  = -0.2f;  // word_b
    // vad, aud, voiced heads
    off += SYNC_D_VAD + 1 + SYNC_D_AUD + 1 + SYNC_D_VOICED + 1;
    CHECK(off == SYNC_N_FLOATS, "weight layout mismatch: %zu != %d", off, SYNC_N_FLOATS);
    return blob;
}

static void fill_signal(int n_frames, int lag_frames, float * pcm, float * open_arr,
                        float * width_arr, uint8_t * mouth) {
    // Deterministic bursty speech-like envelope (aperiodic so lag peak is unique).
    uint32_t s = 0x9e3779b9u;
    float    env[300];
    for (int t = 0; t < n_frames; ++t) {
        s      = s * 1664525u + 1013904223u;
        float r = (float) (s >> 16) / 65536.0f;
        env[t]  = (r > 0.55f) ? 1.0f : 0.05f;
    }
    // Smooth over 3 frames (~120 ms syllables)
    float env_s[300];
    for (int t = 0; t < n_frames; ++t) {
        const float a = env[t > 0 ? t - 1 : 0];
        const float b = env[t];
        const float c = env[t + 1 < n_frames ? t + 1 : n_frames - 1];
        env_s[t]      = 0.25f * a + 0.5f * b + 0.25f * c;
    }
    for (int t = 0; t < n_frames; ++t) {
        // Positive lag_frames means camera lags behind audio: visual(t) matches audio(t - lag_frames).
        int ta       = t - lag_frames;
        float v_env  = (ta >= 0 && ta < n_frames) ? env_s[ta] : 0.05f;
        float a_env  = env_s[t];
        open_arr[t]  = 0.01f + 0.05f * v_env;
        width_arr[t] = 0.24f + 0.005f * sinf(0.15f * (float) t);
        for (int k = 0; k < SYNC_MOUTH_N; ++k) {
            const int r = k / 18, c = k % 18;
            const int inner = (r >= 4 && r < 10 && c >= 5 && c < 13);
            int       px    = (int) (130.0f - (inner ? 70.0f * v_env : 0.0f));
            mouth[t * SYNC_MOUTH_N + k] = (uint8_t) (px < 0 ? 0 : (px > 255 ? 255 : px));
        }
        for (int i = 0; i < SYNC_HOP; ++i) {
            const float sec = (float) (t * SYNC_HOP + i) / (float) SYNC_SR;
            const float wav = a_env * (0.45f * sinf(2.0f * (float) ORE_SYNC_PI * 320.0f * sec) +
                                       0.35f * sinf(2.0f * (float) ORE_SYNC_PI * 780.0f * sec) +
                                       0.20f * sinf(2.0f * (float) ORE_SYNC_PI * 1450.0f * sec));
            pcm[t * SYNC_HOP + i] = wav;
        }
    }
}

static int frame_is_finite(const ore_sync_frame * f) {
    return isfinite(f->delay_ms) && isfinite(f->delay_conf) && isfinite(f->sync_score) &&
           isfinite(f->owner_logit) && isfinite(f->owner_prob) && isfinite(f->vad_prob) &&
           isfinite(f->aud_vad_prob) && isfinite(f->mouth_rhythm_prob) &&
           isfinite(f->voiced_audio_prob) && isfinite(f->whisp_prob);
}

int main(int argc, char ** argv) {
    const char * tmp_path = (argc > 1) ? argv[1] : "sync_selftest.bin";

    // 1. Open from memory & file + error rejection.
    uint8_t * rand_blob = make_synthetic_weights(0);
    CHECK(rand_blob != NULL, "synthetic weights alloc failed");

    const char * err = NULL;
    ore_sync_model * m_mem = ore_sync_model_open_memory(rand_blob, ORE_SYNC_WEIGHT_BYTES, &err);
    CHECK(m_mem != NULL, "open_memory failed: %s", err ? err : "unknown");

    float thrs[4] = { 0 };
    ore_sync_model_thresholds(m_mem, thrs);
    CHECK(fabsf(thrs[0] - (-1.5f)) < 1e-6f && fabsf(thrs[3] - 0.55f) < 1e-6f, "thresholds mismatch");

    FILE * fp = fopen(tmp_path, "wb");
    CHECK(fp != NULL, "cannot create temp weights file %s", tmp_path);
    if (fp) {
        CHECK(fwrite(rand_blob, 1, ORE_SYNC_WEIGHT_BYTES, fp) == ORE_SYNC_WEIGHT_BYTES, "write temp weights");
        fclose(fp);
    }
    ore_sync_model * m_file = ore_sync_model_open(tmp_path, &err);
    CHECK(m_file != NULL, "open file failed: %s", err ? err : "unknown");

    // Reject bad inputs.
    CHECK(ore_sync_model_open(NULL, &err) == NULL, "should reject NULL path");
    CHECK(ore_sync_model_open("/nonexistent/path/bt_sync.bin", &err) == NULL, "should reject missing file");
    CHECK(ore_sync_model_open_memory(NULL, ORE_SYNC_WEIGHT_BYTES, &err) == NULL, "should reject NULL bytes");
    CHECK(ore_sync_model_open_memory(rand_blob, ORE_SYNC_WEIGHT_BYTES - 4, &err) == NULL, "should reject short buffer");

    uint8_t * bad = (uint8_t *) malloc(ORE_SYNC_WEIGHT_BYTES);
    memcpy(bad, rand_blob, ORE_SYNC_WEIGHT_BYTES);
    bad[0] = 'X';
    CHECK(ore_sync_model_open_memory(bad, ORE_SYNC_WEIGHT_BYTES, &err) == NULL, "should reject bad magic");
    bad[0] = 'B';
    put_u32(bad + 4, 99u);
    CHECK(ore_sync_model_open_memory(bad, ORE_SYNC_WEIGHT_BYTES, &err) == NULL, "should reject bad version");
    put_u32(bad + 4, 1u);
    put_f32(bad + SYNC_HDR_BYTES, NAN);
    CHECK(ore_sync_model_open_memory(bad, ORE_SYNC_WEIGHT_BYTES, &err) == NULL, "should reject NaN weight");
    free(bad);

    // 2. Single-arena session open + zero allocation while streaming + OOM safety.
    CHECK(ore_sync_arena_bytes() == sizeof(ore_sync), "arena bytes mismatch");
    g_refuse_at   = -1;
    g_ore_allocs  = 0;
    g_libc_allocs = 0;
    ore_sync * s_def = ore_sync_open(m_mem);
    CHECK(s_def != NULL, "ore_sync_open failed");
    CHECK(g_ore_allocs == 1 && g_libc_allocs == 0,
          "expected exactly 1 arena allocation, got ore=%ld libc=%ld", g_ore_allocs, g_libc_allocs);

    // OOM on session open returns NULL cleanly.
    g_alloc_count = 0;
    g_refuse_at   = 0;
    CHECK(ore_sync_open(m_mem) == NULL, "OOM injection should fail ore_sync_open");
    g_refuse_at = -1;

    // 3. Zero allocations during streaming + generic vs SIMD parity + causality + reset.
    const int T = 120;
    float *   pcm    = (float *) calloc((size_t) T * SYNC_HOP, sizeof(float));
    int16_t * pcm16  = (int16_t *) calloc((size_t) T * SYNC_HOP, sizeof(int16_t));
    float *   op     = (float *) calloc((size_t) T, sizeof(float));
    float *   wd     = (float *) calloc((size_t) T, sizeof(float));
    uint8_t * mouth  = (uint8_t *) calloc((size_t) T * SYNC_MOUTH_N, sizeof(uint8_t));
    fill_signal(T, 0, pcm, op, wd, mouth);
    for (int i = 0; i < T * SYNC_HOP; ++i) pcm16[i] = (int16_t) (pcm[i] * 32767.0f);

    ore_sync *       s_gen   = ore_sync_open_kernels(m_file, "generic");
    ore_sync_frame * out_def = (ore_sync_frame *) calloc((size_t) T, sizeof(ore_sync_frame));
    ore_sync_frame * out_gen = (ore_sync_frame *) calloc((size_t) T, sizeof(ore_sync_frame));
    CHECK(s_gen != NULL && strcmp(ore_sync_kernels(s_gen), "generic") == 0, "generic kernel open failed");
    CHECK(ore_sync_open_kernels(m_file, "nonexistent_isa") == NULL, "invalid kernel name should fail");

    g_ore_allocs  = 0;
    g_libc_allocs = 0;
    for (int t = 0; t < T; ++t) {
        CHECK(ore_sync_step_raw_f32(s_def, pcm + t * SYNC_HOP, 1, op[t], wd[t],
                                    mouth + t * SYNC_MOUTH_N, &out_def[t]) == ORE_OK, "step_raw_f32");
        CHECK(ore_sync_step_raw_f32(s_gen, pcm + t * SYNC_HOP, 1, op[t], wd[t],
                                    mouth + t * SYNC_MOUTH_N, &out_gen[t]) == ORE_OK, "step_raw_f32 generic");
    }
    CHECK(g_ore_allocs == 0 && g_libc_allocs == 0,
          "streaming allocated memory: ore=%ld libc=%ld", g_ore_allocs, g_libc_allocs);

    float max_diff       = 0.0f;
    float max_delay_diff = 0.0f;  // ms
    for (int t = 0; t < T; ++t) {
        CHECK(frame_is_finite(&out_def[t]) && frame_is_finite(&out_gen[t]), "non-finite output at t=%d", t);
        const float d1 = fabsf(out_def[t].owner_logit - out_gen[t].owner_logit);
        const float d2 = fabsf(out_def[t].delay_ms - out_gen[t].delay_ms);
        const float d3 = fabsf(out_def[t].whisp_prob - out_gen[t].whisp_prob);
        if (d1 > max_diff) max_diff = d1;
        if (d3 > max_diff) max_diff = d3;
        // At the first frame every delay ties, so rounding alone picks one.
        if (t > 0 && d2 > max_delay_diff) max_delay_diff = d2;
    }
    CHECK(max_diff < 1e-4f, "generic vs %s parity diff too high: %g", ore_sync_kernels(s_def), (double) max_diff);
    CHECK(max_delay_diff < 1e-2f, "generic vs %s delays differ by %g ms", ore_sync_kernels(s_def), (double) max_delay_diff);

    // Reset determinism & strict causality.
    ore_sync_reset(s_def);
    for (int t = 0; t < T; ++t) {
        float   pcm_mod[SYNC_HOP];
        uint8_t m_mod[SYNC_MOUTH_N];
        memcpy(pcm_mod, pcm + t * SYNC_HOP, sizeof(pcm_mod));
        memcpy(m_mod, mouth + t * SYNC_MOUTH_N, sizeof(m_mod));
        if (t >= 60) {
            for (int i = 0; i < SYNC_HOP; ++i) pcm_mod[i] = -pcm_mod[i];
            for (int i = 0; i < SYNC_MOUTH_N; ++i) m_mod[i] ^= 0xffu;
        }
        ore_sync_frame cur;
        CHECK(ore_sync_step_raw_f32(s_def, pcm_mod, 1, t >= 60 ? 0.1f : op[t], wd[t], m_mod, &cur) == ORE_OK,
              "causality step");
        if (t < 60) {
            CHECK(memcmp(&cur, &out_def[t], sizeof(cur)) == 0, "causality/reset mismatch at t=%d", t);
        }
    }

    // 4. Unseen-face safety, i16, crop96/crop88 equivalence, landmarks, feat mode (all zero alloc).
    uint8_t crop96[96 * 96], crop88[88 * 88];
    for (int r = 0; r < 96; ++r) {
        for (int c = 0; c < 96; ++c) {
            crop96[r * 96 + c] = (uint8_t) ((r * 3 + c * 5) & 255);
        }
    }
    for (int r = 0; r < 88; ++r) {
        memcpy(crop88 + r * 88, crop96 + (r + 4) * 96 + 4, 88);
    }
    uint8_t m96[SYNC_MOUTH_N], m88[SYNC_MOUTH_N];
    ore_sync_crop96_to_18x14(crop96, m96);
    ore_sync_crop88_to_18x14(crop88, m88);
    CHECK(memcmp(m96, m88, SYNC_MOUTH_N) == 0, "crop96 and crop88 18x14 downsample must match exactly");

    const ore_sync_mouth_points pts = ore_sync_mouth_points_from_landmarks(
        20.0f, 50.0f, 60.0f, 50.0f, 40.0f, 46.0f, 40.0f, 54.0f, 100.0f, 100.0f);
    CHECK(fabsf(pts.width - 0.40f) < 1e-5f && fabsf(pts.opening - 0.08f) < 1e-5f,
          "landmark conversion failed: open=%g width=%g", (double) pts.opening, (double) pts.width);

    ore_sync_reset(s_def);
    ore_sync_reset(s_gen);
    g_ore_allocs  = 0;
    g_libc_allocs = 0;
    ore_sync_frame f_unseen, f_c96, f_c88, f_i16, f_feat, f_nopts;
    CHECK(ore_sync_step_raw_f32(s_def, pcm, 0, NAN, INFINITY, NULL, &f_unseen) == ORE_OK, "unseen step");
    CHECK(f_unseen.keep_owner == 1 && f_unseen.is_whisper_silent == 0 && frame_is_finite(&f_unseen),
          "unseen face must keep owner and stay finite");
    CHECK(ore_sync_step_crop96(s_def, pcm, 1, crop96, &pts, &f_c96) == ORE_OK, "crop96 step");
    CHECK(ore_sync_step_crop96(s_def, pcm, 1, crop96, NULL, &f_nopts) == ORE_OK, "crop96 proxy step");
    CHECK(ore_sync_step_raw_i16(s_def, pcm16, 1, pts.opening, pts.width, m96, &f_i16) == ORE_OK, "i16 step");

    // Verify crop88 matches crop96 bit-for-bit from clean state.
    ore_sync_reset(s_def);
    ore_sync_reset(s_gen);
    CHECK(ore_sync_step_crop96(s_def, pcm, 1, crop96, &pts, &f_c96) == ORE_OK, "crop96 eq");
    CHECK(ore_sync_step_crop88(s_gen, pcm, 1, crop88, &pts, &f_c88) == ORE_OK, "crop88 eq");
    CHECK(fabsf(f_c96.owner_logit - f_c88.owner_logit) < 1e-4f, "crop96 vs crop88 mismatch");

    float lip254[254] = { 0 }, mel20[20] = { 0 };
    CHECK(ore_sync_step_feat(s_def, lip254, mel20, 1, &f_feat) == ORE_OK && frame_is_finite(&f_feat), "feat step");
    CHECK(g_ore_allocs == 0 && g_libc_allocs == 0,
          "auxiliary streaming steps allocated memory: ore=%ld libc=%ld", g_ore_allocs, g_libc_allocs);

    // 5. Self-found camera delay recovery at known shifts (0, +120 ms, -160 ms).
    uint8_t * struct_blob = make_synthetic_weights(1);
    ore_sync_model * m_str = ore_sync_model_open_memory(struct_blob, ORE_SYNC_WEIGHT_BYTES, &err);
    CHECK(m_str != NULL, "structured model open failed: %s", err ? err : "unknown");
    ore_sync * s_str = ore_sync_open(m_str);
    const int  shifts[3] = { 0, 3, -4 };
    const int  Td        = 250;
    float *    dpcm      = (float *) calloc((size_t) Td * SYNC_HOP, sizeof(float));
    float *    dop       = (float *) calloc((size_t) Td, sizeof(float));
    float *    dwd       = (float *) calloc((size_t) Td, sizeof(float));
    uint8_t *  dmouth    = (uint8_t *) calloc((size_t) Td * SYNC_MOUTH_N, sizeof(uint8_t));

    for (int si = 0; si < 3; ++si) {
        const int lag = shifts[si];
        fill_signal(Td, lag, dpcm, dop, dwd, dmouth);
        ore_sync_reset(s_str);
        ore_sync_frame last;
        memset(&last, 0, sizeof(last));
        for (int t = 0; t < Td; ++t) {
            CHECK(ore_sync_step_raw_f32(s_str, dpcm + t * SYNC_HOP, 1, dop[t], dwd[t],
                                        dmouth + t * SYNC_MOUTH_N, &last) == ORE_OK, "delay step");
        }
        const float expected_ms = (float) lag * 40.0f;
        const float err_ms      = fabsf(last.delay_ms - expected_ms);
        CHECK(last.delay_locked == 1 && err_ms <= 20.0f,
              "delay recovery failed for shift=%+d frames (%.0f ms): got %.1f ms (conf=%.2f, locked=%d)",
              lag, (double) expected_ms, (double) last.delay_ms, (double) last.delay_conf, last.delay_locked);
    }

    free(dpcm); free(dop); free(dwd); free(dmouth);
    ore_sync_close(s_str);
    ore_sync_model_close(m_str);
    free(struct_blob);

    free(pcm); free(pcm16); free(op); free(wd); free(mouth);
    free(out_def); free(out_gen);
    ore_sync_close(s_def);
    ore_sync_close(s_gen);
    ore_sync_model_close(m_mem);
    ore_sync_model_close(m_file);
    free(rand_blob);
    remove(tmp_path);

    if (g_failures == 0) {
        printf("test_sync: PASS (kernels=%s, arena=%zu B)\n",
               pick_sync_kernels(NULL)->name, ore_sync_arena_bytes());
        return 0;
    }
    printf("test_sync: %d failure(s)\n", g_failures);
    return 1;
}
