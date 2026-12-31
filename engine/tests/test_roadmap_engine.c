// test_roadmap_engine.c - Unit tests and benchmarks for OpenRamble Track 1
// engine roadmap deliverables:
//   1. Real-time DSP front end (ore_dsp.h)
//   2. Fast O(1) prefix-trie biasing + weighted priority tiers (ore_trie.h)
//   3. Incremental streaming & two-pass speculative preview (ore_stream.h)
//   4. Single-pass multi-head outputs & backend/decoder registry (ore_heads.h)
#include "../include/ore.h"
#include "../src/ore_internal.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int g_tests_run = 0;
static int g_failures  = 0;

#define CHECK(cond, ...)                    \
    do {                                    \
        ++g_tests_run;                      \
        if (!(cond)) {                      \
            printf("FAILED: " __VA_ARGS__); \
            printf("\n");                   \
            ++g_failures;                   \
        }                                   \
    } while (0)

static float calc_rms(const float * x, int n) {
    if (!x || n <= 0) return 0.0f;
    double sq = 0.0;
    for (int i = 0; i < n; ++i) sq += (double) x[i] * (double) x[i];
    return (float) sqrt(sq / (double) n);
}

static float calc_peak(const float * x, int n) {
    float pk = 0.0f;
    for (int i = 0; i < n; ++i) {
        const float a = fabsf(x[i]);
        if (a > pk) pk = a;
    }
    return pk;
}

// ---- 1. DSP Frontend tests --------------------------------------------------

static void test_dsp_preroll(void) {
    // Default open: 400 ms at 16 kHz == 6400 samples
    ore_preroll * rb = ore_preroll_open(0, 0);
    CHECK(rb != NULL, "preroll: default open failed");
    CHECK(ore_preroll_capacity(rb) == 6400, "preroll: expected 6400 cap, got %d", ore_preroll_capacity(rb));
    CHECK(ore_preroll_available(rb) == 0, "preroll: initial available should be 0");

    // Push 10,000 monotonically numbered samples across multiple chunks (tests wraparound)
    float chunk[500];
    for (int base = 0; base < 10000; base += 500) {
        for (int i = 0; i < 500; ++i) chunk[i] = (float) (base + i);
        ore_preroll_push(rb, chunk, 500);
    }
    CHECK(ore_preroll_available(rb) == 6400, "preroll: available after wrap expected 6400, got %d",
          ore_preroll_available(rb));

    // Snapshot preserves chronological order of last 6400 samples: [3600 .. 9999]
    float out[6400];
    const int n_snap = ore_preroll_snapshot(rb, out, 6400);
    CHECK(n_snap == 6400, "preroll: snapshot count expected 6400, got %d", n_snap);
    int order_ok = 1;
    for (int i = 0; i < 6400; ++i) {
        if (out[i] != (float) (3600 + i)) {
            order_ok = 0;
            break;
        }
    }
    CHECK(order_ok, "preroll: snapshot samples out of chronological order");

    // Partial snapshot asks for last 100 samples: [9900 .. 9999]
    float tail[100];
    const int n_tail = ore_preroll_snapshot(rb, tail, 100);
    CHECK(n_tail == 100 && tail[0] == 9900.0f && tail[99] == 9999.0f,
          "preroll: partial snapshot expected [9900..9999], got n=%d [%.0f..%.0f]",
          n_tail, tail[0], tail[99]);

    // Drain consumes samples and leaves buffer empty
    const int n_drain = ore_preroll_drain(rb, out, 6400);
    CHECK(n_drain == 6400 && out[0] == 3600.0f && out[6399] == 9999.0f, "preroll: drain values mismatch");
    CHECK(ore_preroll_available(rb) == 0, "preroll: available after drain should be 0");

    // Push larger than capacity in a single call keeps only the final `capacity` samples
    float * big = (float *) malloc(sizeof(float) * 8000);
    for (int i = 0; i < 8000; ++i) big[i] = (float) (i + 1);
    ore_preroll_push(rb, big, 8000);
    const int n_big = ore_preroll_snapshot(rb, out, 6400);
    CHECK(n_big == 6400 && out[0] == 1601.0f && out[6399] == 8000.0f,
          "preroll: single oversized push expected [1601..8000], got [%.0f..%.0f]", out[0], out[6399]);
    free(big);
    ore_preroll_close(rb);

    // Zero-alloc caller-backed buffer initialization
    const int    cap   = 1600;
    const size_t bytes = ore_preroll_required_bytes(cap);
    CHECK(bytes > (size_t) cap * sizeof(float), "preroll: required bytes too small");
    uint64_t * backing = (uint64_t *) calloc((bytes + 7) / 8, sizeof(uint64_t));
    ore_preroll * zrb  = ore_preroll_init_buffer(backing, bytes, cap);
    CHECK(zrb != NULL && ore_preroll_capacity(zrb) == cap, "preroll: static init failed");
    float seq[10] = { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 };
    ore_preroll_push(zrb, seq, 10);
    float got[10] = { 0 };
    CHECK(ore_preroll_snapshot(zrb, got, 10) == 10 && got[0] == 1.0f && got[9] == 10.0f,
          "preroll: zero-alloc snapshot failed");
    ore_preroll_close(zrb);  // safe no-op for caller-backed ring buffer
    free(backing);
}

static void test_dsp_whisper_lift(void) {
    const int sr = 16000;
    const int N  = 8000;  // 0.5 s
    float *   x  = (float *) malloc(sizeof(float) * (size_t) N);

    // 1. Whispered speech (RMS ~ 0.008) should be lifted strongly without clipping
    for (int i = 0; i < N; ++i) {
        x[i] = 0.011f * sinf(2.0f * 3.14159265f * 320.0f * (float) i / (float) sr);
    }
    const float rms_before = calc_rms(x, N);
    ore_dsp_whisper_state st;
    ore_dsp_whisper_init(&st, sr);
    const float gain = ore_dsp_whisper_lift(&st, x, N);
    const float rms_after = calc_rms(x, N);
    const float pk_after  = calc_peak(x, N);
    CHECK(gain > 3.0f, "whisper: expected gain > 3x, got %.2f", gain);
    CHECK(rms_after > rms_before * 3.5f, "whisper: RMS not lifted enough (%.4f -> %.4f)", rms_before, rms_after);
    CHECK(pk_after < 1.0f, "whisper: output clipped (peak=%.4f)", pk_after);

    // 2. Loud speech with high peaks (amplitude 1.4) must be softly limited strictly < 1.0
    for (int i = 0; i < N; ++i) {
        x[i] = 0.6f * sinf(2.0f * 3.14159265f * 440.0f * (float) i / (float) sr);
    }
    x[2000] = 1.45f;
    x[4000] = -1.60f;
    ore_dsp_whisper_init(&st, sr);
    ore_dsp_whisper_lift(&st, x, N);
    CHECK(calc_peak(x, N) < 1.0f, "whisper: soft tanh limiter failed to bound peaks < 1.0 (%.4f)", calc_peak(x, N));
    CHECK(x[2000] > 0.85f && x[2000] < 1.0f, "whisper: positive peak should soft-saturate cleanly (%.4f)", x[2000]);
    CHECK(x[4000] < -0.85f && x[4000] > -1.0f, "whisper: negative peak should soft-saturate cleanly (%.4f)", x[4000]);

    // 3. Very quiet noise floor (< noise_floor) must not be blown up by max_gain
    for (int i = 0; i < N; ++i) {
        x[i] = 0.0001f * sinf(2.0f * 3.14159265f * 200.0f * (float) i / (float) sr);
    }
    ore_dsp_whisper_init(&st, sr);
    const float floor_gain = ore_dsp_whisper_lift(&st, x, N);
    CHECK(floor_gain < 1.5f && calc_rms(x, N) < 0.0003f,
          "whisper: noise floor was over-amplified (gain=%.2f, rms=%.6f)", floor_gain, calc_rms(x, N));

    // 4. Stateless NULL-state helper works cleanly
    for (int i = 0; i < N; ++i) {
        x[i] = 0.01f * sinf(2.0f * 3.14159265f * 300.0f * (float) i / (float) sr);
    }
    const float g_stateless = ore_dsp_whisper_lift(NULL, x, N);
    CHECK(g_stateless > 3.0f && calc_peak(x, N) < 1.0f,
          "whisper: stateless lift failed (gain=%.2f, peak=%.4f)", g_stateless, calc_peak(x, N));

    // 5. A single NaN/Inf sample must not permanently poison env_rms and disable future gain lift.
    ore_dsp_whisper_init(&st, sr);
    float bad_blk[160] = { 0 };
    bad_blk[5] = NAN;
    bad_blk[6] = INFINITY;
    const float g_bad = ore_dsp_whisper_lift(&st, bad_blk, 160);
    CHECK(isfinite(g_bad) && isfinite(bad_blk[5]) && isfinite(bad_blk[6]), "whisper: non-finite leaked");
    for (int i = 0; i < N; ++i) {
        x[i] = 0.011f * sinf(2.0f * 3.14159265f * 320.0f * (float) i / (float) sr);
    }
    const float g_after = ore_dsp_whisper_lift(&st, x, N);
    CHECK(isfinite(g_after) && g_after > 3.0f, "whisper: NaN permanently disabled future gain lift (got %.2f)", g_after);

    free(x);
}

static void test_dsp_clean_frame(void) {
    const int sr = 16000;
    const int N  = 8000;  // 0.5 s
    float *   x  = (float *) malloc(sizeof(float) * (size_t) N);
    ore_dsp_cleaner_state st;

    // 1. 25 Hz wind rumble should be heavily attenuated (> 14 dB)
    for (int i = 0; i < N; ++i) {
        x[i] = 0.5f * sinf(2.0f * 3.14159265f * 25.0f * (float) i / (float) sr);
    }
    const float rumble_in = calc_rms(x + 1600, N - 1600);
    ore_dsp_cleaner_init(&st, sr, 80.0f);
    ore_dsp_clean_frame(&st, x, N);
    const float rumble_out = calc_rms(x + 1600, N - 1600);
    const float atten_db   = 20.0f * log10f((rumble_in + 1e-7f) / (rumble_out + 1e-7f));
    CHECK(atten_db > 14.0f, "cleaner: 25 Hz rumble attenuation too weak (%.2f dB)", atten_db);

    // 2. 600 Hz speech tone should pass cleanly (< 0.5 dB loss)
    for (int i = 0; i < N; ++i) {
        x[i] = 0.25f * sinf(2.0f * 3.14159265f * 600.0f * (float) i / (float) sr);
    }
    const float speech_in = calc_rms(x + 1600, N - 1600);
    ore_dsp_cleaner_init(&st, sr, 80.0f);
    const int false_clicks = ore_dsp_clean_frame(&st, x, N);
    const float speech_out = calc_rms(x + 1600, N - 1600);
    CHECK(speech_out > speech_in * 0.94f, "cleaner: 600 Hz speech attenuated too much (%.4f -> %.4f)",
          speech_in, speech_out);
    CHECK(false_clicks == 0, "cleaner: steady speech falsely triggered %d click suppressions", false_clicks);

    // 3. Sharp 1.5 ms keyboard click impulses embedded in soft speech background
    for (int i = 0; i < N; ++i) {
        x[i] = 0.03f * sinf(2.0f * 3.14159265f * 500.0f * (float) i / (float) sr);
    }
    // Inject two crisp 16-sample (~1 ms) mechanical keystroke spikes
    for (int k = 0; k < 16; ++k) {
        const float env = (k % 2 == 0 ? 1.0f : -0.85f) * (1.0f - (float) k / 16.0f);
        x[2400 + k] += 0.80f * env;
        x[5200 + k] += 0.75f * env;
    }
    ore_dsp_cleaner_init(&st, sr, 80.0f);
    const int n_clicks = ore_dsp_clean_frame(&st, x, N);
    const float click1_pk = calc_peak(x + 2396, 24);
    const float click2_pk = calc_peak(x + 5196, 24);
    const float bg_rms    = calc_rms(x + 3000, 1500);
    CHECK(n_clicks >= 2, "cleaner: expected >= 2 clicks suppressed, got %d", n_clicks);
    CHECK(click1_pk < 0.25f && click2_pk < 0.25f,
          "cleaner: click peaks not sufficiently suppressed (%.3f, %.3f)", click1_pk, click2_pk);
    CHECK(bg_rms > 0.018f, "cleaner: background speech damaged (rms=%.4f)", bg_rms);

    // 4. Extreme sample rate must not overflow int32, and a NaN sample must not poison future clean audio.
    ore_dsp_cleaner_init(&st, 2147483647, 80.0f);
    float hi_sr[64] = { 0 };
    ore_dsp_clean_frame(&st, hi_sr, 64);

    ore_dsp_cleaner_init(&st, sr, 80.0f);
    float nan_blk[256] = { 0 };
    nan_blk[0] = NAN;
    ore_dsp_clean_frame(&st, nan_blk, 256);
    float clean_blk[256];
    for (int i = 0; i < 256; ++i) clean_blk[i] = 0.25f * sinf(2.0f * 3.14159265f * 500.0f * (float) i / (float) sr);
    ore_dsp_clean_frame(&st, clean_blk, 256);
    int cleaner_finite = 1;
    for (int i = 0; i < 256; ++i) {
        if (!isfinite(nan_blk[i]) || !isfinite(clean_blk[i])) cleaner_finite = 0;
    }
    CHECK(cleaner_finite, "cleaner: NaN permanently poisoned subsequent clean audio");

    free(x);
}

static void test_dsp_aec(void) {
    const int N_CONV = 20000;  // 1.25 s echo-only convergence
    const int N_DT   = 4000;   // 0.25 s continuous double-talk right after convergence
    const int N      = N_CONV + N_DT;
    float *   ref    = (float *) calloc((size_t) N, sizeof(float));
    float *   mic    = (float *) calloc((size_t) N, sizeof(float));
    float *   out    = (float *) calloc((size_t) N, sizeof(float));

    // Pseudo-random colored far-end reference speech-like signal
    uint32_t rng = 0x12345678u;
    for (int i = 0; i < N; ++i) {
        rng     = rng * 1664525u + 1013904223u;
        float w = ((float) (rng >> 8) * (1.0f / 8388608.0f) - 1.0f) * 0.35f;
        ref[i]  = i > 0 ? (0.5f * ref[i - 1] + 0.5f * w) : w;
    }

    // Simulated acoustic echo path: 3-tap room impulse response at delays 20, 47, 95 samples
    for (int i = 0; i < N; ++i) {
        float echo = 0.0f;
        if (i >= 20) echo += 0.45f * ref[i - 20];
        if (i >= 47) echo -= 0.22f * ref[i - 47];
        if (i >= 95) echo += 0.12f * ref[i - 95];
        mic[i] = echo;
    }

    ore_dsp_aec_state * aec = ore_dsp_aec_open(128, 0.4f);
    CHECK(aec != NULL, "aec: open failed");
    CHECK(ore_dsp_aec(aec, mic, ref, out, N_CONV) == ORE_OK, "aec: process failed");

    // Measure ERLE on converged tail (samples 12000..20000)
    const float echo_in  = calc_rms(mic + 12000, 8000);
    const float echo_out = calc_rms(out + 12000, 8000);
    const float erle_db  = 20.0f * log10f((echo_in + 1e-7f) / (echo_out + 1e-7f));
    CHECK(erle_db > 18.0f, "aec: converged ERLE too low (%.2f dB, in=%.4f out=%.4f)", erle_db, echo_in, echo_out);

    // Continuous double-talk: near-end speech added on top of continuing echo
    float near_only[4000];
    float mic_dt[4000];
    float out_dt[4000];
    for (int i = 0; i < N_DT; ++i) {
        near_only[i] = 0.25f * sinf(2.0f * 3.14159265f * 420.0f * (float) i / 16000.0f);
        mic_dt[i]    = mic[N_CONV + i] + near_only[i];
    }
    CHECK(ore_dsp_aec(aec, mic_dt, ref + N_CONV, out_dt, N_DT) == ORE_OK, "aec: double-talk pass failed");
    double err2 = 0.0, sig2 = 0.0;
    for (int i = 0; i < N_DT; ++i) {
        const double d = (double) out_dt[i] - (double) near_only[i];
        err2 += d * d;
        sig2 += (double) near_only[i] * (double) near_only[i];
    }
    const float snr_db = 10.0f * log10f((float) (sig2 / (err2 + 1e-12)));
    CHECK(snr_db > 15.0f, "aec: near-end speech fidelity under double-talk too low (SNR=%.2f dB)", snr_db);

    // NaN step_size and non-finite mic/ref samples must not poison future clean audio.
    {
        ore_dsp_aec_state * aec_nan = ore_dsp_aec_open(64, NAN);
        CHECK(aec_nan != NULL, "aec: open with NaN step_size failed");
        float a_mic[256], a_ref[256], a_out[256];
        for (int i = 0; i < 256; ++i) {
            a_mic[i] = 0.1f * sinf((float) i * 0.2f);
            a_ref[i] = 0.1f * cosf((float) i * 0.2f);
        }
        CHECK(ore_dsp_aec(aec_nan, a_mic, a_ref, a_out, 256) == ORE_OK, "aec: NaN step_size run failed");
        int nan_step_ok = 1;
        for (int i = 0; i < 256; ++i) if (!isfinite(a_out[i])) nan_step_ok = 0;
        CHECK(nan_step_ok, "aec: NaN step_size produced non-finite output");
        // Now inject one NaN sample, then run a clean block.
        a_mic[0] = NAN;
        a_ref[1] = INFINITY;
        CHECK(ore_dsp_aec(aec_nan, a_mic, a_ref, a_out, 256) == ORE_OK, "aec: NaN sample run failed");
        a_mic[0] = 0.1f;
        a_ref[1] = 0.1f;
        CHECK(ore_dsp_aec(aec_nan, a_mic, a_ref, a_out, 256) == ORE_OK, "aec: clean block after NaN failed");
        int post_nan_ok = 1;
        for (int i = 0; i < 256; ++i) if (!isfinite(a_out[i])) post_nan_ok = 0;
        CHECK(post_nan_ok, "aec: single NaN permanently poisoned future clean audio");
        ore_dsp_aec_close(aec_nan);
    }

    ore_dsp_aec_close(aec);
    free(ref);
    free(mic);
    free(out);
}

// ---- 2. Fast O(1) Prefix-Trie Biasing tests + 3,000-term benchmark ----------

static void test_trie_accuracy_and_tiers(void) {
    ore_trie * tr = ore_trie_create(64);
    CHECK(tr != NULL, "trie: create failed");

    // Insert overlapping prefixes across priority tiers:
    //   [10, 20, 30] in CONTEXT (0.70x)
    //   [10, 20, 31] in USER    (1.00x)
    //   [10, 21]     in PRIORITY (1.25x)
    //   [20, 30]     in USER    (1.00x) -> tests Aho-Corasick failure link from [10,20]
    const int p_ctx[3]  = { 10, 20, 30 };
    const int p_usr[3]  = { 10, 20, 31 };
    const int p_prio[2] = { 10, 21 };
    const int p_suf[2]  = { 20, 30 };
    CHECK(ore_trie_insert(tr, p_ctx, 3, 0.70f, 0.70f, ORE_VOCAB_TIER_CONTEXT), "trie: insert ctx failed");
    CHECK(ore_trie_insert(tr, p_usr, 3, 1.00f, 1.00f, ORE_VOCAB_TIER_USER), "trie: insert usr failed");
    CHECK(ore_trie_insert(tr, p_prio, 2, 1.25f, 1.25f, ORE_VOCAB_TIER_PRIORITY), "trie: insert prio failed");
    CHECK(ore_trie_insert(tr, p_suf, 2, 1.00f, 1.00f, ORE_VOCAB_TIER_USER), "trie: insert suffix failed");
    CHECK(ore_trie_finalize(tr), "trie: finalize failed");
    CHECK(ore_trie_term_count(tr) == 4, "trie: expected 4 terms, got %d", ore_trie_term_count(tr));

    // Step through [10, 20, 31] and check depth, tier, end, and deltas
    ore_trie_step s1, s2, s3_usr, s3_ctx, s_abandon;
    const int st1 = ore_trie_next(tr, 0, 10, &s1);
    CHECK(st1 > 0 && s1.depth == 1 && s1.tier == ORE_VOCAB_TIER_PRIORITY && s1.delta > 0.0f,
          "trie: step 10 mismatch (st=%d depth=%d tier=%d delta=%.2f)", st1, s1.depth, (int) s1.tier, s1.delta);

    const int st2 = ore_trie_next(tr, st1, 20, &s2);
    CHECK(st2 > 0 && s2.depth == 2 && s2.tier == ORE_VOCAB_TIER_USER && s2.delta > 0.0f,
          "trie: step 20 mismatch (st=%d depth=%d tier=%d delta=%.2f)", st2, s2.depth, (int) s2.tier, s2.delta);

    const int st3_u = ore_trie_next(tr, st2, 31, &s3_usr);
    const int st3_c = ore_trie_next(tr, st2, 30, &s3_ctx);
    CHECK(st3_u > 0 && s3_usr.is_end == 1 && s3_usr.tier == ORE_VOCAB_TIER_USER,
          "trie: step 31 user end mismatch");
    CHECK(st3_c > 0 && s3_ctx.is_end == 1 && s3_ctx.tier == ORE_VOCAB_TIER_CONTEXT,
          "trie: step 30 context end mismatch");
    CHECK(s3_usr.delta > s3_ctx.delta,
          "trie: user tier delta (%.3f) should exceed context tier delta (%.3f)", s3_usr.delta, s3_ctx.delta);

    // Abandoning partial prefix [10, 20] on unrelated token 99 takes back full earned bonus
    const int st_ab = ore_trie_next(tr, st2, 99, &s_abandon);
    CHECK(st_ab == 0 && s_abandon.delta < -5.0f,
          "trie: abandon should return to root with negative take-back (st=%d delta=%.2f)", st_ab, s_abandon.delta);

    // Verify ore_trie_apply agrees bit-for-bit with ore_trie_next on every token 0..63
    float logits[64];
    for (int st = 0; st < ore_trie_node_count(tr); ++st) {
        memset(logits, 0, sizeof(logits));
        const int blank = 63;
        ore_trie_apply(tr, st, logits, 64, blank);
        CHECK(logits[blank] == 0.0f, "trie: apply must never modify blank logit");
        int agree = 1;
        for (int tok = 0; tok < 63; ++tok) {
            ore_trie_step step;
            ore_trie_next(tr, st, tok, &step);
            if (fabsf(logits[tok] - step.delta) > 1e-4f) {
                agree = 0;
                break;
            }
        }
        CHECK(agree, "trie: ore_trie_apply disagrees with ore_trie_next at state %d", st);
    }

    ore_trie_destroy(tr);
}

static void test_trie_weighted_session_and_benchmark_3000(void) {
    // 1. Verify ore_session_set_vocabulary_weighted on synthetic TDT session:
    //    USER tier beats CONTEXT tier on competing token paths.
    enum { H = 4, L = 1, JH = 16, NT = 7, ND = 5 };
    const char * pieces[NT] = {
        "\xE2\x96\x81Q", "w", "en", "\xE2\x96\x81Qu", "\xE2\x96\x81""alpha", "\xE2\x96\x81""beta", "<blank>"
    };
    uint32_t plen[NT];
    uint8_t  ptype[NT];
    for (int i = 0; i < NT; ++i) {
        plen[i]  = (uint32_t) strlen(pieces[i]);
        ptype[i] = (i == NT - 1) ? 3 : 1;
    }

    struct ore_model m;
    memset(&m, 0, sizeof m);
    m.pred_hidden     = H;
    m.pred_layers     = L;
    m.joint_hidden    = JH;
    m.n_token_cls     = NT;
    m.blank_id        = NT - 1;
    m.n_dur           = ND;
    m.joint_n         = NT + ND;
    m.max_symbols     = 10;
    m.mel.sample_rate = 16000;
    m.mel.hop_length  = 160;
    m.vocab.n_tokens  = NT;
    m.vocab.piece     = pieces;
    m.vocab.piece_len = plen;
    m.vocab.type      = ptype;
    m.vocab.unk_id    = -1;
    for (int i = 0; i < ND; ++i) m.durations[i] = i;

    float * zero_embed = (float *) calloc((size_t) NT * H, sizeof(float));
    float * zero_wx    = (float *) calloc((size_t) 4 * H * H, sizeof(float));
    float * zero_wh    = (float *) calloc((size_t) 4 * H * H, sizeof(float));
    float * zero_lb    = (float *) calloc((size_t) 4 * H, sizeof(float));
    float * zero_pw    = (float *) calloc((size_t) JH * H, sizeof(float));
    float * zero_pb    = (float *) calloc((size_t) JH, sizeof(float));
    float * eye_ow     = (float *) calloc((size_t) JH * JH, sizeof(float));
    float * zero_ob    = (float *) calloc((size_t) JH, sizeof(float));
    for (int i = 0; i < JH; ++i) eye_ow[i * JH + i] = 1.0f;

    m.embed.f32      = zero_embed;
    m.lstm_wx[0].f32 = zero_wx;
    m.lstm_wh[0].f32 = zero_wh;
    m.lstm_b         = zero_lb;
    m.pred_w.f32     = zero_pw;
    m.pred_b         = zero_pb;
    m.out_w.f32      = eye_ow;
    m.out_b          = zero_ob;

    struct ore_session s;
    memset(&s, 0, sizeof s);
    s.m          = &m;
    s.k          = &ore_kernels_generic;
    s.n_threads  = 1;
    s.beam_width = 1;

    const ore_vocab_entry entries[2] = {
        { "Qwen", ORE_VOCAB_TIER_USER, 0.0f },
        { "alpha", ORE_VOCAB_TIER_CONTEXT, 0.0f },
    };
    CHECK(ore_session_set_vocabulary_weighted(&s, entries, 2) == ORE_OK,
          "trie: weighted vocabulary set failed");

    float proj[4 * JH];
    memset(proj, 0, sizeof proj);
    proj[0 * JH + 3] = 9.0f;  // "▁Qu"
    proj[0 * JH + 0] = 7.5f;  // "▁Q"
    proj[0 * JH + 6] = 1.0f;
    proj[0 * JH + NT + 1] = 10.0f;
    proj[1 * JH + 1] = 8.5f;  // "w"
    proj[1 * JH + 6] = 1.0f;
    proj[1 * JH + NT + 1] = 10.0f;
    proj[2 * JH + 2] = 9.0f;  // "en"
    proj[2 * JH + 6] = 1.0f;
    proj[2 * JH + NT + 1] = 10.0f;
    proj[3 * JH + 6] = 10.0f;
    proj[3 * JH + NT + 1] = 10.0f;

    s.dec.ext_enc_proj = proj;
    CHECK(ore_decode(&s, NULL, 4, ORE_SCAN_FRAGMENT), "trie: decode with weighted vocab failed");
    CHECK(s.dec.n_raw == 3 && s.dec.raw[0].id == 0 && s.dec.raw[1].id == 1 && s.dec.raw[2].id == 2,
          "trie: weighted vocab failed to steer 'Qwen' (n=%d)", s.dec.n_raw);

    // Backwards-compatible clear
    CHECK(ore_session_set_vocabulary(&s, NULL, 0) == ORE_OK, "trie: clear vocabulary failed");

    free(s.dec.raw);
    ore_boost_free(s.dec.boost);
    ore_session_trim(&s);  // including the span scorer's word buffers
    free(zero_embed);
    free(zero_wx);
    free(zero_wh);
    free(zero_lb);
    free(zero_pw);
    free(zero_pb);
    free(eye_ow);
    free(zero_ob);

    // 2. Benchmark: 3,000 realistic repo paths & symbols tokenized into 3..6 BPE tokens
    enum { N_TERMS = 3000, MAX_TOK = 6 };
    static const char * dirs[10] = {
        "engine/src/", "core/ramble-text/", "apps/macos/", "apps/ios/", "apps/android/",
        "Packages/DictationCore/", "sdk/python/", "sdk/node/", "scripts/", "docs/"
    };
    static const char * stems[15] = {
        "ore_decoder", "ore_encoder", "ore_stream", "ore_trie", "ore_dsp",
        "SessionMachine", "LocalAgreement", "VoiceLock", "PreRollBuffer", "WordBook",
        "FastConformer", "TargetSpeaker", "QuantizeMixed", "AcousticHead", "BackendCaps"
    };
    static const char * suffixes[20] = {
        "Init", "Open", "Close", "Feed", "Peek", "Flush", "Apply", "Next", "Insert", "Finalize",
        "Reset", "Probe", "Score", "Filter", "Encode", "Decode", "Config", "Result", "State", "Entry"
    };

    int (*term_toks)[MAX_TOK] = (int (*)[MAX_TOK]) malloc(sizeof(int) * N_TERMS * MAX_TOK);
    int * term_lens           = (int *) malloc(sizeof(int) * N_TERMS);
    for (int i = 0; i < N_TERMS; ++i) {
        // Deterministic realistic BPE token IDs derived from dir + stem + suffix + shard
        const int d = i % 10;
        const int st = (i / 10) % 15;
        const int sf = (i / 150) % 20;
        (void) dirs[d];
        (void) stems[st];
        (void) suffixes[sf];
        term_toks[i][0] = 100 + d * 17 + (st % 5);
        term_toks[i][1] = 400 + st * 23 + (sf % 7);
        term_toks[i][2] = 900 + sf * 31 + (d % 11);
        term_toks[i][3] = 2000 + (i % 1024);
        term_toks[i][4] = 4000 + ((i * 7) % 1024);
        term_lens[i]    = (i % 3 == 0) ? 5 : 4;
    }

    // The shortest of ten rounds counts: a busy machine makes any one of them long.
    ore_trie * big      = NULL;
    double     build_ms = 1e9, lookup_ms = 1e9;
    int        exact_hits = 0;
    for (int round = 0; round < 10; ++round) {
        ore_trie_destroy(big);
        const double t0 = ore_now_ms();
        big             = ore_trie_create(N_TERMS * 3);
        CHECK(big != NULL, "trie-bench: create failed");
        for (int i = 0; i < N_TERMS; ++i) {
            const ore_vocab_tier tier = (i < 300) ? ORE_VOCAB_TIER_USER : ORE_VOCAB_TIER_CONTEXT;
            const float          w    = ore_trie_tier_default_weight(tier);
            if (!ore_trie_insert(big, term_toks[i], term_lens[i], w, w, tier)) {
                CHECK(0, "trie-bench: insert %d failed", i);
                break;
            }
        }
        CHECK(ore_trie_finalize(big), "trie-bench: finalize failed");
        build_ms = fmin(build_ms, ore_now_ms() - t0);

        // Verify accuracy and lookup batch latency across all 3,000 terms (12,000+ O(1) lookups)
        const double t1 = ore_now_ms();
        exact_hits      = 0;
        for (int i = 0; i < N_TERMS; ++i) {
            int           state = 0;
            ore_trie_step step;
            memset(&step, 0, sizeof(step));
            for (int k = 0; k < term_lens[i]; ++k) {
                state = ore_trie_next(big, state, term_toks[i][k], &step);
            }
            if (state > 0 && step.is_end && step.depth == term_lens[i]) ++exact_hits;
        }
        lookup_ms = fmin(lookup_ms, ore_now_ms() - t1);
    }

    printf("  [bench] 3,000-term ore_trie: nodes=%d, build=%.3f ms, 3,000-term lookup batch=%.3f ms\n",
           ore_trie_node_count(big), build_ms, lookup_ms);
    CHECK(exact_hits == N_TERMS, "trie-bench: expected %d exact hits, got %d", N_TERMS, exact_hits);
    CHECK(build_ms < 5.0, "trie-bench: 3,000-term build too slow (%.3f ms)", build_ms);
    CHECK(lookup_ms < 1.0, "trie-bench: 3,000-term lookup batch exceeded 1 ms (%.3f ms)", lookup_ms);

    ore_trie_destroy(big);
    free(term_toks);
    free(term_lens);
}

// ---- Synthetic minimal Parakeet GGUF builder for end-to-end tests -----------

typedef struct {
    uint8_t * data;
    size_t    len;
    size_t    cap;
} rm_buf;

static void rm_push(rm_buf * b, const void * p, size_t n) {
    if (b->len + n > b->cap) {
        size_t cap = b->cap ? b->cap * 2 : 4096;
        while (cap < b->len + n) cap *= 2;
        b->data = (uint8_t *) realloc(b->data, cap);
        b->cap  = cap;
    }
    memcpy(b->data + b->len, p, n);
    b->len += n;
}
static void rm_u8(rm_buf * b, uint8_t v) { rm_push(b, &v, 1); }
static void rm_u32(rm_buf * b, uint32_t v) { rm_push(b, &v, 4); }
static void rm_i32(rm_buf * b, int32_t v) { rm_push(b, &v, 4); }
static void rm_f32(rm_buf * b, float v) { rm_push(b, &v, 4); }
static void rm_u64(rm_buf * b, uint64_t v) { rm_push(b, &v, 8); }
static void rm_str(rm_buf * b, const char * s) {
    const uint64_t n = (uint64_t) strlen(s);
    rm_u64(b, n);
    rm_push(b, s, (size_t) n);
}
static void rm_kv_str(rm_buf * b, const char * k, const char * v) { rm_str(b, k); rm_u32(b, 8); rm_str(b, v); }
static void rm_kv_u32(rm_buf * b, const char * k, uint32_t v) { rm_str(b, k); rm_u32(b, 4); rm_u32(b, v); }
static void rm_kv_i32(rm_buf * b, const char * k, int32_t v) { rm_str(b, k); rm_u32(b, 5); rm_i32(b, v); }
static void rm_kv_f32(rm_buf * b, const char * k, float v) { rm_str(b, k); rm_u32(b, 6); rm_f32(b, v); }
static void rm_kv_bool(rm_buf * b, const char * k, uint8_t v) { rm_str(b, k); rm_u32(b, 7); rm_u8(b, v); }

typedef struct {
    char      name[96];
    uint32_t  type;
    uint32_t  n_dims;
    uint64_t  dims[4];
    uint8_t * data;
    size_t    bytes;
} rm_tensor;

static void rm_add_f32(rm_tensor * arr, int * count, const char * name, uint32_t n_dims,
                       uint64_t d0, uint64_t d1, uint64_t d2, uint64_t d3, const float * vals) {
    rm_tensor * t = &arr[(*count)++];
    memset(t, 0, sizeof(*t));
    snprintf(t->name, sizeof(t->name), "%s", name);
    t->type    = 0;
    t->n_dims  = n_dims;
    t->dims[0] = d0;
    t->dims[1] = d1;
    t->dims[2] = d2;
    t->dims[3] = d3;
    size_t n   = 1;
    for (uint32_t i = 0; i < n_dims; ++i) n *= (size_t) t->dims[i];
    t->bytes = n * sizeof(float);
    t->data  = (uint8_t *) calloc(1, t->bytes);
    if (vals) memcpy(t->data, vals, t->bytes);
}

static int write_tiny_parakeet_gguf_ex(const char * path, float tok0_bias, float tok1_bias, float blank_bias,
                                       int with_side_heads) {
    enum { NL = 1, D = 16, NH = 2, DFF = 32, KK = 3, NMEL = 16, SC = 4, PH = 4, JH = 8, PV = 3, ND = 2 };
    rm_tensor ts[144];
    int       nt = 0;

    float ones_d[D], ones_sc[SC];
    for (int i = 0; i < D; ++i) ones_d[i] = 1.0f;
    for (int i = 0; i < SC; ++i) ones_sc[i] = 1.0f;

    rm_add_f32(ts, &nt, "enc.pre_encode.conv.0.weight", 4, 3, 3, 1, SC, NULL);
    rm_add_f32(ts, &nt, "enc.pre_encode.conv.0.bias", 1, SC, 0, 0, 0, ones_sc);
    rm_add_f32(ts, &nt, "enc.pre_encode.conv.2.weight", 4, 3, 3, 1, SC, NULL);
    rm_add_f32(ts, &nt, "enc.pre_encode.conv.2.bias", 1, SC, 0, 0, 0, ones_sc);
    rm_add_f32(ts, &nt, "enc.pre_encode.conv.3.weight", 4, 1, 1, SC, SC, NULL);
    rm_add_f32(ts, &nt, "enc.pre_encode.conv.3.bias", 1, SC, 0, 0, 0, NULL);
    rm_add_f32(ts, &nt, "enc.pre_encode.conv.5.weight", 4, 3, 3, 1, SC, NULL);
    rm_add_f32(ts, &nt, "enc.pre_encode.conv.5.bias", 1, SC, 0, 0, 0, ones_sc);
    rm_add_f32(ts, &nt, "enc.pre_encode.conv.6.weight", 4, 1, 1, SC, SC, NULL);
    rm_add_f32(ts, &nt, "enc.pre_encode.conv.6.bias", 1, SC, 0, 0, 0, NULL);
    rm_add_f32(ts, &nt, "enc.pre_encode.out.weight", 2, SC * (NMEL / 8), D, 0, 0, NULL);
    rm_add_f32(ts, &nt, "enc.pre_encode.out.bias", 1, D, 0, 0, 0, ones_d);

    for (int l = 0; l < NL; ++l) {
        char n[96];
#define BN(s) (snprintf(n, sizeof n, "enc.blocks.%d." s, l), n)
        rm_add_f32(ts, &nt, BN("norm_ff1.weight"), 1, D, 0, 0, 0, ones_d);
        rm_add_f32(ts, &nt, BN("norm_ff1.bias"), 1, D, 0, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("ff1.linear1.weight"), 2, D, DFF, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("ff1.linear2.weight"), 2, DFF, D, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("norm_attn.weight"), 1, D, 0, 0, 0, ones_d);
        rm_add_f32(ts, &nt, BN("norm_attn.bias"), 1, D, 0, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("attn.linear_q.weight"), 2, D, D, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("attn.linear_k.weight"), 2, D, D, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("attn.linear_v.weight"), 2, D, D, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("attn.linear_out.weight"), 2, D, D, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("attn.linear_pos.weight"), 2, D, D, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("attn.pos_bias_u"), 2, D / NH, NH, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("attn.pos_bias_v"), 2, D / NH, NH, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("norm_conv.weight"), 1, D, 0, 0, 0, ones_d);
        rm_add_f32(ts, &nt, BN("norm_conv.bias"), 1, D, 0, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("conv.pointwise1.weight"), 3, 1, D, 2 * D, 0, NULL);
        rm_add_f32(ts, &nt, BN("conv.pointwise2.weight"), 3, 1, D, D, 0, NULL);
        rm_add_f32(ts, &nt, BN("conv.depthwise.weight"), 3, KK, 1, D, 0, NULL);
        rm_add_f32(ts, &nt, BN("conv.bn.weight"), 1, D, 0, 0, 0, ones_d);
        rm_add_f32(ts, &nt, BN("conv.bn.bias"), 1, D, 0, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("conv.bn.running_mean"), 1, D, 0, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("conv.bn.running_var"), 1, D, 0, 0, 0, ones_d);
        rm_add_f32(ts, &nt, BN("norm_ff2.weight"), 1, D, 0, 0, 0, ones_d);
        rm_add_f32(ts, &nt, BN("norm_ff2.bias"), 1, D, 0, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("ff2.linear1.weight"), 2, D, DFF, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("ff2.linear2.weight"), 2, DFF, D, 0, 0, NULL);
        rm_add_f32(ts, &nt, BN("norm_out.weight"), 1, D, 0, 0, 0, ones_d);
        rm_add_f32(ts, &nt, BN("norm_out.bias"), 1, D, 0, 0, 0, NULL);
#undef BN
    }

    // Joint out bias controls deterministic token emission (dur=1 preferred).
    float out_b[PV + ND] = { tok0_bias, tok1_bias, blank_bias, 0.0f, 8.0f };
    rm_add_f32(ts, &nt, "pred.embed.weight", 2, PH, PV, 0, 0, NULL);
    rm_add_f32(ts, &nt, "pred.lstm.0.Wx", 2, PH, 4 * PH, 0, 0, NULL);
    rm_add_f32(ts, &nt, "pred.lstm.0.Wh", 2, PH, 4 * PH, 0, 0, NULL);
    rm_add_f32(ts, &nt, "pred.lstm.0.bias", 1, 4 * PH, 0, 0, 0, NULL);
    rm_add_f32(ts, &nt, "joint.enc.weight", 2, D, JH, 0, 0, NULL);
    rm_add_f32(ts, &nt, "joint.enc.bias", 1, JH, 0, 0, 0, NULL);
    rm_add_f32(ts, &nt, "joint.pred.weight", 2, PH, JH, 0, 0, NULL);
    rm_add_f32(ts, &nt, "joint.pred.bias", 1, JH, 0, 0, 0, NULL);
    rm_add_f32(ts, &nt, "joint.out.weight", 2, JH, PV + ND, 0, 0, NULL);
    rm_add_f32(ts, &nt, "joint.out.bias", 1, PV + ND, 0, 0, 0, out_b);

    if (with_side_heads) {
        // Optional single-pass side-head tensors:
        // EOT head -> bias +2.5 => sigmoid(2.5) ~ 0.924 -> TURN_COMPLETE
        float eot_w[D] = { 0 };
        float eot_b[1] = { 2.5f };
        rm_add_f32(ts, &nt, "eot.head.weight", 1, D, 0, 0, 0, eot_w);
        rm_add_f32(ts, &nt, "eot.head.bias", 1, 1, 0, 0, 0, eot_b);

        // Affect head -> bias (+0.9, -0.5) => tanh ~ (+0.716, -0.462)
        float aff_w[2 * D] = { 0 };
        float aff_b[2]     = { 0.9f, -0.5f };
        rm_add_f32(ts, &nt, "affect.head.weight", 2, D, 2, 0, 0, aff_w);
        rm_add_f32(ts, &nt, "affect.head.bias", 1, 2, 0, 0, 0, aff_b);

        // Acoustic burst head -> class 0 ([laughter]) bias +3.0, class 1 ([sigh]) -4.0, class 2 ([hesitation]) +2.0
        float br_w[3 * D] = { 0 };
        float br_b[3]     = { 3.0f, -4.0f, 2.0f };
        rm_add_f32(ts, &nt, "burst.head.weight", 2, D, 3, 0, 0, br_w);
        rm_add_f32(ts, &nt, "burst.head.bias", 1, 3, 0, 0, 0, br_b);

        // Speaker embedding head -> bias puts unit energy on dim 0 (matches owner_emb = [1, 0, ...])
        float * spk_w = (float *) calloc((size_t) D * 256, sizeof(float));
        float * spk_b = (float *) calloc(256, sizeof(float));
        spk_b[0]      = 1.0f;
        rm_add_f32(ts, &nt, "spk.head.weight", 2, D, 256, 0, 0, spk_w);
        rm_add_f32(ts, &nt, "spk.head.bias", 1, 256, 0, 0, 0, spk_b);
        free(spk_w);
        free(spk_b);
    }

    rm_buf   kv   = { 0 };
    uint64_t n_kv = 0;
    rm_kv_str(&kv, "general.architecture", "parakeet"); ++n_kv;
    rm_kv_str(&kv, "stt.parakeet.head_kind", "tdt"); ++n_kv;
    rm_kv_str(&kv, "stt.parakeet.encoder.att_context_style", "regular"); ++n_kv;
    rm_kv_str(&kv, "stt.parakeet.encoder.conv_norm_type", "batch_norm"); ++n_kv;
    rm_kv_str(&kv, "stt.parakeet.joint.activation", "relu"); ++n_kv;
    rm_kv_str(&kv, "stt.frontend.type", "mel"); ++n_kv;
    rm_kv_str(&kv, "stt.frontend.window", "hann"); ++n_kv;
    rm_kv_str(&kv, "stt.frontend.normalize", "per_feature"); ++n_kv;
    rm_kv_u32(&kv, "stt.parakeet.encoder.n_layers", NL); ++n_kv;
    rm_kv_u32(&kv, "stt.parakeet.encoder.d_model", D); ++n_kv;
    rm_kv_u32(&kv, "stt.parakeet.encoder.n_heads", NH); ++n_kv;
    rm_kv_u32(&kv, "stt.parakeet.encoder.d_ff", DFF); ++n_kv;
    rm_kv_u32(&kv, "stt.parakeet.encoder.conv_kernel", KK); ++n_kv;
    rm_kv_u32(&kv, "stt.parakeet.encoder.subsampling_factor", 8); ++n_kv;
    rm_kv_u32(&kv, "stt.parakeet.encoder.subsampling_channels", SC); ++n_kv;
    rm_kv_bool(&kv, "stt.parakeet.encoder.use_bias", 0); ++n_kv;
    rm_kv_bool(&kv, "stt.parakeet.encoder.xscaling", 0); ++n_kv;
    rm_kv_i32(&kv, "stt.parakeet.encoder.att_context_left", -1); ++n_kv;
    rm_kv_i32(&kv, "stt.parakeet.encoder.att_context_right", -1); ++n_kv;
    rm_kv_u32(&kv, "stt.parakeet.predictor.hidden", PH); ++n_kv;
    rm_kv_u32(&kv, "stt.parakeet.predictor.n_layers", 1); ++n_kv;
    rm_kv_u32(&kv, "stt.parakeet.predictor.vocab", PV); ++n_kv;
    rm_kv_u32(&kv, "stt.parakeet.joint.hidden", JH); ++n_kv;
    rm_kv_u32(&kv, "stt.parakeet.joint.num_extra_outputs", ND); ++n_kv;
    rm_kv_u32(&kv, "tokenizer.ggml.blank_token_id", PV - 1); ++n_kv;
    rm_kv_u32(&kv, "stt.frontend.num_mels", NMEL); ++n_kv;
    rm_kv_u32(&kv, "stt.frontend.sample_rate", 16000); ++n_kv;
    rm_kv_u32(&kv, "stt.frontend.n_fft", 512); ++n_kv;
    rm_kv_u32(&kv, "stt.frontend.win_length", 400); ++n_kv;
    rm_kv_u32(&kv, "stt.frontend.hop_length", 160); ++n_kv;
    rm_kv_f32(&kv, "stt.frontend.f_min", 0.0f); ++n_kv;
    rm_kv_f32(&kv, "stt.frontend.f_max", 8000.0f); ++n_kv;
    rm_kv_f32(&kv, "stt.frontend.pre_emphasis", 0.97f); ++n_kv;
    rm_kv_f32(&kv, "stt.frontend.dither", 0.0f); ++n_kv;
    rm_str(&kv, "stt.parakeet.tdt.durations");
    rm_u32(&kv, 9); rm_u32(&kv, 4); rm_u64(&kv, ND); rm_u32(&kv, 0); rm_u32(&kv, 1); ++n_kv;
    rm_str(&kv, "tokenizer.ggml.tokens");
    rm_u32(&kv, 9); rm_u32(&kv, 8); rm_u64(&kv, PV);
    rm_str(&kv, "\xE2\x96\x81hello"); rm_str(&kv, "\xE2\x96\x81world"); rm_str(&kv, "<blk>"); ++n_kv;

    rm_buf out = { 0 };
    rm_push(&out, "GGUF", 4);
    rm_u32(&out, 3);
    rm_u64(&out, (uint64_t) nt);
    rm_u64(&out, n_kv);
    rm_push(&out, kv.data, kv.len);
    free(kv.data);

    uint64_t data_off = 0;
    for (int i = 0; i < nt; ++i) {
        rm_str(&out, ts[i].name);
        rm_u32(&out, ts[i].n_dims);
        for (uint32_t d = 0; d < ts[i].n_dims; ++d) rm_u64(&out, ts[i].dims[d]);
        rm_u32(&out, ts[i].type);
        rm_u64(&out, data_off);
        data_off = (data_off + ts[i].bytes + 31u) & ~(uint64_t) 31u;
    }
    while (out.len & 31u) rm_u8(&out, 0);
    for (int i = 0; i < nt; ++i) {
        rm_push(&out, ts[i].data, ts[i].bytes);
        while (out.len & 31u) rm_u8(&out, 0);
        free(ts[i].data);
    }

    FILE * f  = fopen(path, "wb");
    int    ok = f != NULL && fwrite(out.data, 1, out.len, f) == out.len;
    if (f) fclose(f);
    free(out.data);
    return ok;
}

static int write_tiny_parakeet_gguf(const char * path, float tok0_bias, float tok1_bias, float blank_bias) {
    return write_tiny_parakeet_gguf_ex(path, tok0_bias, tok1_bias, blank_bias, 0);
}

// ---- 3. Incremental Streaming & Two-Pass Speculative Preview tests ----------

static void test_stream_agreement_and_two_pass(const char * scratch_gguf) {
    CHECK(write_tiny_parakeet_gguf(scratch_gguf, 6.0f, 1.0f, 0.5f), "stream: write tiny gguf failed");
    const char * err = NULL;
    ore_model *  m   = ore_model_open(scratch_gguf, &err);
    CHECK(m != NULL, "stream: open tiny gguf failed: %s", err ? err : "(null)");
    ore_session * primary = ore_session_open(m, 1);
    ore_session * fast    = ore_session_open(m, 1);
    CHECK(primary != NULL && fast != NULL, "stream: session open failed");

    // 1. White-box LocalAgreement-2 zero-flicker monotonicity test
    ore_stream_config cfg;
    ore_stream_config_default(&cfg);
    cfg.agreement_passes = 2;
    ore_stream * st = ore_stream_open(primary, &cfg);
    CHECK(st != NULL, "stream: open failed");

    char prev_committed[512] = "";
    ore_stream_snapshot snap;

    // Pass 1: "the qu" -> nothing committed yet (1st pass)
    const char * p1[] = { "the", "qu" };
    const int64_t t1[] = { 160, 320 };
    CHECK(ore_stream_submit_words_for_test(st, p1, t1, 2, 0, 0), "stream: submit p1 failed");
    CHECK(ore_stream_peek(st, &snap) == ORE_OK, "stream: peek 1 failed");
    CHECK(strcmp(snap.committed, "") == 0 && strcmp(snap.tentative, "the qu") == 0,
          "stream: pass1 expected committed='' tentative='the qu', got '%s' / '%s'", snap.committed, snap.tentative);
    snprintf(prev_committed, sizeof(prev_committed), "%s", snap.committed);

    // Pass 2: "the quick bro" -> "the" agreed twice AND is not trailing word => commits "the"
    const char * p2[] = { "the", "quick", "bro" };
    const int64_t t2[] = { 160, 400, 640 };
    CHECK(ore_stream_submit_words_for_test(st, p2, t2, 3, 0, 0), "stream: submit p2 failed");
    CHECK(ore_stream_peek(st, &snap) == ORE_OK, "stream: peek 2 failed");
    CHECK(memcmp(snap.committed, prev_committed, strlen(prev_committed)) == 0, "stream: committed prefix flickered!");
    CHECK(strcmp(snap.committed, "the") == 0 && strcmp(snap.tentative, "quick bro") == 0,
          "stream: pass2 expected 'the' / 'quick bro', got '%s' / '%s'", snap.committed, snap.tentative);
    snprintf(prev_committed, sizeof(prev_committed), "%s", snap.committed);

    // Fast speculative preview pass: "the quick brown fox" -> updates tentative ONLY, never mutates committed!
    const char * pf[] = { "the", "quick", "brown", "fox" };
    const int64_t tf[] = { 160, 400, 680, 920 };
    CHECK(ore_stream_submit_words_for_test(st, pf, tf, 4, 1, 0), "stream: submit fast failed");
    CHECK(ore_stream_peek(st, &snap) == ORE_OK, "stream: peek fast failed");
    CHECK(strcmp(snap.committed, "the") == 0 && snap.used_fast_pass == 1,
          "stream: fast pass must not mutate committed ('%s', fast=%d)", snap.committed, snap.used_fast_pass);
    CHECK(strcmp(snap.tentative, "quick brown fox") == 0 && strcmp(snap.full_text, "the quick brown fox") == 0,
          "stream: fast tentative mismatch: '%s' / '%s'", snap.tentative, snap.full_text);

    // Pass 3 (primary): "the quick brown f" -> "quick" now agreed twice by primary => commits "the quick"
    const char * p3[] = { "the", "quick", "brown", "f" };
    const int64_t t3[] = { 160, 400, 680, 820 };
    CHECK(ore_stream_submit_words_for_test(st, p3, t3, 4, 0, 0), "stream: submit p3 failed");
    CHECK(ore_stream_peek(st, &snap) == ORE_OK, "stream: peek 3 failed");
    CHECK(memcmp(snap.committed, prev_committed, strlen(prev_committed)) == 0, "stream: committed flickered on p3!");
    CHECK(strcmp(snap.committed, "the quick") == 0 && strcmp(snap.tentative, "brown f") == 0,
          "stream: pass3 expected 'the quick' / 'brown f', got '%s' / '%s'", snap.committed, snap.tentative);
    snprintf(prev_committed, sizeof(prev_committed), "%s", snap.committed);

    // Final flush submission: "the quick brown fox" -> commits all remaining words, tentative becomes ""
    const char * p4[] = { "the", "quick", "brown", "fox" };
    const int64_t t4[] = { 160, 400, 680, 960 };
    CHECK(ore_stream_submit_words_for_test(st, p4, t4, 4, 0, 1), "stream: submit final failed");
    CHECK(ore_stream_peek(st, &snap) == ORE_OK, "stream: peek final failed");
    CHECK(memcmp(snap.committed, prev_committed, strlen(prev_committed)) == 0, "stream: committed flickered on final!");
    CHECK(strcmp(snap.committed, "the quick brown fox") == 0 && strcmp(snap.tentative, "") == 0 &&
              snap.is_final == 1 && snap.n_committed_words == 4 && snap.n_tentative_words == 0,
          "stream: final mismatch: '%s' / '%s' (final=%d, nc=%d)",
          snap.committed, snap.tentative, snap.is_final, snap.n_committed_words);

    // 2. End-to-end audio streaming with real ore_run + two-pass fast session + flush trick
    CHECK(ore_stream_reset(st) == ORE_OK, "stream: reset failed");
    CHECK(ore_stream_set_fast_session(st, fast) == ORE_OK, "stream: set fast session failed");

    // Multi-harmonic speech-like waveform (not a pure sinusoid, which ore_run skips)
    float pcm[3200];  // 200 ms chunk at 16 kHz
    for (int i = 0; i < 3200; ++i) {
        const float t = (float) i / 16000.0f;
        pcm[i] = 0.14f * sinf(2.0f * 3.14159265f * 210.0f * t) +
                 0.10f * sinf(2.0f * 3.14159265f * 685.0f * t) +
                 0.06f * sinf(2.0f * 3.14159265f * 1420.0f * t);
    }

    // Feed 200 ms (< primary 480 ms step, >= fast 160 ms step) -> fast preview triggers!
    CHECK(ore_stream_feed(st, pcm, 3200) == ORE_OK, "stream: feed 1 failed");
    CHECK(ore_stream_peek(st, &snap) == ORE_OK, "stream: e2e fast peek failed");
    CHECK(snap.used_fast_pass == 1 && snap.last_latency_ms < 30.0,
          "stream: expected fast preview < 30 ms (used_fast=%d lat=%.2f ms)", snap.used_fast_pass, snap.last_latency_ms);
    CHECK(snap.full_text[0] != '\0', "stream: expected non-empty fast preview text");

    // Feed two more 200 ms chunks (total 600 ms >= primary step 480 ms) -> primary settles
    CHECK(ore_stream_feed(st, pcm, 3200) == ORE_OK, "stream: feed 2 failed");
    CHECK(ore_stream_feed(st, pcm, 3200) == ORE_OK, "stream: feed 3 failed");
    CHECK(ore_stream_peek(st, &snap) == ORE_OK, "stream: e2e primary peek failed");
    CHECK(snap.used_fast_pass == 0 && snap.audio_ms >= 599.0,
          "stream: expected primary pass at 600 ms (used_fast=%d audio=%.1f)", snap.used_fast_pass, snap.audio_ms);

    // Flush-trick finalization commits everything via primary
    CHECK(ore_stream_flush(st, &snap) == ORE_OK, "stream: e2e flush failed");
    CHECK(snap.is_final == 1 && snap.n_tentative_words == 0 && snap.n_committed_words > 0 &&
              snap.committed[0] != '\0',
          "stream: e2e flush expected final committed text, got '%s' (n=%d)", snap.committed, snap.n_committed_words);

    ore_stream_close(st);
    ore_session_close(fast);
    ore_session_close(primary);
    ore_model_close(m);
}

// ---- 4. Single-pass Multi-Head & Backend/Decoder Registry tests -------------

static int dummy_ane_encode(void * user, const float * mel, int n_mel_frames, int n_mels,
                            float * out_enc, int max_enc_frames, int * out_enc_frames) {
    (void) user; (void) mel; (void) n_mel_frames; (void) n_mels; (void) out_enc; (void) max_enc_frames;
    if (out_enc_frames) *out_enc_frames = 0;
    return 1;
}

static void test_single_pass_heads_and_backend(const char * scratch_gguf) {
    // Multi-harmonic speech-like clip (400 ms)
    float pcm[6400];
    for (int i = 0; i < 6400; ++i) {
        const float t = (float) i / 16000.0f;
        pcm[i] = 0.14f * sinf(2.0f * 3.14159265f * 210.0f * t) +
                 0.10f * sinf(2.0f * 3.14159265f * 685.0f * t) +
                 0.06f * sinf(2.0f * 3.14159265f * 1420.0f * t);
    }

    // 1. Graceful zero-cost fallback when GGUF omits optional side heads
    CHECK(write_tiny_parakeet_gguf_ex(scratch_gguf, 6.0f, 1.0f, 0.5f, 0), "heads: write plain gguf failed");
    const char * err = NULL;
    ore_model *  m0  = ore_model_open(scratch_gguf, &err);
    CHECK(m0 != NULL, "heads: open plain gguf failed");
    CHECK(ore_model_heads_mask(m0) == 0u, "heads: plain gguf should report 0 heads mask");
    CHECK(ore_model_decoder_arch(m0) == ORE_DECODER_TDT, "heads: expected ORE_DECODER_TDT");

    ore_session * s0 = ore_session_open(m0, 1);
    ore_pass_result res0;
    CHECK(ore_run_pass(s0, pcm, 6400, &res0) == ORE_OK, "heads: ore_run_pass fallback failed");
    CHECK(res0.n_words > 0 && res0.words != NULL && res0.text != NULL && res0.text[0] != '\0',
          "heads: fallback words missing (n=%d)", res0.n_words);
    CHECK(res0.model_heads == 0u && res0.active_heads == 0u, "heads: fallback masks should be 0");
    CHECK(res0.affect_valence == 0.0f && res0.affect_arousal == 0.0f, "heads: fallback affect should be neutral");
    CHECK(res0.n_bursts == 0 && res0.eot_prob >= 0.0f && res0.eot_prob <= 1.0f, "heads: fallback bounds invalid");
    ore_session_close(s0);
    ore_model_close(m0);

    // 2. Full optional side-head GGUF: EOT + Affect + Bursts + Speaker + Voice Lock
    CHECK(write_tiny_parakeet_gguf_ex(scratch_gguf, 6.0f, 1.0f, 0.5f, 1), "heads: write side-head gguf failed");
    ore_model * m1 = ore_model_open(scratch_gguf, &err);
    CHECK(m1 != NULL, "heads: open side-head gguf failed: %s", err ? err : "(null)");
    const uint32_t expect_mask = ORE_HEAD_EOT | ORE_HEAD_AFFECT | ORE_HEAD_BURSTS | ORE_HEAD_SPEAKER;
    CHECK((ore_model_heads_mask(m1) & expect_mask) == expect_mask,
          "heads: expected mask 0x%x, got 0x%x", expect_mask, ore_model_heads_mask(m1));

    ore_session * s1 = ore_session_open(m1, 1);
    float owner[256] = { 0 };
    owner[0]         = 1.0f;
    CHECK(ore_session_set_speaker_cond(s1, owner, NULL, 0) == ORE_OK, "heads: set owner failed");

    ore_pass_result res1;
    CHECK(ore_run_pass(s1, pcm, 6400, &res1) == ORE_OK, "heads: ore_run_pass with side heads failed");
    CHECK((res1.active_heads & expect_mask) == expect_mask,
          "heads: active_heads missing (0x%x)", res1.active_heads);
    CHECK(res1.eot_prob > 0.90f && res1.pause_kind == ORE_PAUSE_TURN_COMPLETE,
          "heads: expected EOT > 0.90 & TURN_COMPLETE, got %.3f / %s",
          res1.eot_prob, ore_pause_kind_name(res1.pause_kind));
    CHECK(res1.affect_valence > 0.65f && res1.affect_arousal < -0.40f,
          "heads: unexpected affect (v=%.3f, a=%.3f)", res1.affect_valence, res1.affect_arousal);
    CHECK(res1.speaker_embedding != NULL && res1.speaker_dim == 256, "heads: speaker embedding missing");
    CHECK(res1.has_voice_lock == 1 && res1.voice_lock_score > 0.99f,
          "heads: expected Voice Lock cosine ~1.0, got %.3f", res1.voice_lock_score);
    CHECK(res1.n_bursts == 2 &&
              strcmp(res1.bursts[0].tag, "[laughter]") == 0 &&
              strcmp(res1.bursts[1].tag, "[hesitation]") == 0,
          "heads: expected [laughter] + [hesitation] bursts, got n=%d", res1.n_bursts);
    CHECK(strcmp(ore_burst_tag(ORE_BURST_SIGH), "[sigh]") == 0, "heads: sigh tag mismatch");
    ore_session_close(s1);
    ore_model_close(m1);

    // 3. Backend & decoder capability registry
    ore_backend_caps caps;
    ore_backend_probe(&caps);
    CHECK(caps.cpu_kernels != NULL && caps.cpu_kernels[0] != '\0', "backend: cpu_kernels empty");
    CHECK((caps.available_mask & ORE_BACKEND_CPU_GENERIC) != 0u, "backend: generic CPU must always be available");
    CHECK(caps.cpu_cores >= 1, "backend: cpu_cores invalid (%d)", caps.cpu_cores);
    CHECK(caps.active_backend != 0u && ore_backend_flag_name(caps.active_backend)[0] != '\0',
          "backend: active_backend invalid");
    CHECK(ore_decoder_arch_supported(ORE_DECODER_TDT) == 1, "backend: TDT must be supported");
    CHECK(strcmp(ore_decoder_arch_name(ORE_DECODER_TDT), "tdt") == 0 &&
              strcmp(ore_decoder_arch_name(ORE_DECODER_RNNT), "rnnt") == 0 &&
              strcmp(ore_decoder_arch_name(ORE_DECODER_AED), "aed") == 0,
          "backend: decoder arch names mismatch");

    // ANE hook registration & teardown
    CHECK(ore_backend_has_ane_hook() == 0 && caps.has_ane_hook == 0, "backend: ANE hook should default to off");
    ore_ane_hook bad_hook = { "bad-ane", NULL, NULL };
    CHECK(ore_backend_register_ane_hook(&bad_hook) == ORE_ERR_INVALID,
          "backend: ANE hook with NULL encode_fn must be rejected");
    ore_ane_hook hook = { "test-ane", dummy_ane_encode, NULL };
    CHECK(ore_backend_register_ane_hook(&hook) == ORE_OK, "backend: ANE hook register failed");
    ore_backend_probe(&caps);
    CHECK(ore_backend_has_ane_hook() == 1 && caps.has_ane_hook == 1 &&
              (caps.available_mask & ORE_BACKEND_ANE) != 0u,
          "backend: ANE hook not reflected in probe");
    CHECK(ore_backend_register_ane_hook(NULL) == ORE_OK, "backend: ANE hook unregister failed");
    CHECK(ore_backend_has_ane_hook() == 0, "backend: ANE hook did not clear");
}

// ---- 5. Safety & Portability Regression Tests -------------------------------

static void test_trie_safety_regressions(void) {
    ore_trie * tr = ore_trie_create(32);
    CHECK(tr != NULL, "trie-safety: create failed");

    // 1. ore_trie_apply before ore_trie_finalize must be a safe no-op (no NULL deref on csr_edges).
    const int p1[3] = { 10, 20, 30 };
    CHECK(ore_trie_insert(tr, p1, 3, 1.0f, 1.0f, ORE_VOCAB_TIER_USER), "trie-safety: insert 1 failed");
    float logits[64];
    for (int i = 0; i < 64; ++i) logits[i] = 1.25f;
    ore_trie_apply(tr, 0, logits, 64, 63);
    int untouched = 1;
    for (int i = 0; i < 64; ++i) {
        if (logits[i] != 1.25f) {
            untouched = 0;
            break;
        }
    }
    CHECK(untouched, "trie-safety: apply before initial finalize must be a no-op");

    // 2. Finalize -> clear -> insert without re-finalize must also be a safe no-op
    //    (stale csr_edges may be non-NULL while finalized == 0).
    CHECK(ore_trie_finalize(tr), "trie-safety: first finalize failed");
    ore_trie_clear(tr);
    const int p2[3] = { 5, 6, 7 };
    CHECK(ore_trie_insert(tr, p2, 3, 1.0f, 1.0f, ORE_VOCAB_TIER_PRIORITY), "trie-safety: insert after clear failed");
    for (int i = 0; i < 64; ++i) logits[i] = -0.5f;
    ore_trie_apply(tr, 0, logits, 64, 63);
    untouched = 1;
    for (int i = 0; i < 64; ++i) {
        if (logits[i] != -0.5f) {
            untouched = 0;
            break;
        }
    }
    CHECK(untouched, "trie-safety: apply after clear+insert before finalize must be a no-op");

    // 3. After re-finalizing, ore_trie_apply resumes boosting normally.
    CHECK(ore_trie_finalize(tr), "trie-safety: second finalize failed");
    ore_trie_apply(tr, 0, logits, 64, 63);
    CHECK(logits[5] > -0.5f && logits[63] == -0.5f,
          "trie-safety: apply after re-finalize failed (logits[5]=%.3f, blank=%.3f)", logits[5], logits[63]);

    ore_trie_destroy(tr);

    // 4. Oversized initial_node_cap must fail cleanly without uint32 wrap / infinite loop.
    CHECK(ore_trie_create(0x60000000) == NULL, "trie-safety: oversized initial_node_cap should return NULL");
}

static void test_stream_silence_bounded_and_safety(const char * scratch_gguf) {
    CHECK(write_tiny_parakeet_gguf(scratch_gguf, 0.0f, 0.0f, 10.0f), "stream-safety: write tiny gguf failed");
    const char * err = NULL;
    ore_model *  m   = ore_model_open(scratch_gguf, &err);
    CHECK(m != NULL, "stream-safety: open tiny gguf failed: %s", err ? err : "(null)");
    ore_session * primary = ore_session_open(m, 1);
    CHECK(primary != NULL, "stream-safety: session open failed");

    ore_stream_config cfg;
    ore_stream_config_default(&cfg);
    cfg.sample_rate   = 16000;
    cfg.max_window_ms = 2000;  // 32,000 samples
    cfg.step_ms       = 500;
    ore_stream * st   = ore_stream_open(primary, &cfg);
    CHECK(st != NULL, "stream-safety: stream open failed");

    // 1. Prolonged silence with feed + peek (win_committed_words == 0):
    //    60 seconds of silence must stay bounded by max_window_samples.
    float * silence = (float *) calloc(16000, sizeof(float));
    CHECK(silence != NULL, "stream-safety: calloc silence failed");
    ore_stream_snapshot snap;
    memset(&snap, 0, sizeof(snap));
    for (int i = 0; i < 120; ++i) {
        CHECK(ore_stream_feed(st, silence, 8000) == ORE_OK, "stream-safety: silence feed %d failed", i);
        CHECK(ore_stream_peek(st, &snap) == ORE_OK, "stream-safety: silence peek %d failed", i);
    }
    const int len_after_peek = ore_stream_audio_len_for_test(st);
    const int cap_after_peek = ore_stream_audio_cap_for_test(st);
    CHECK(snap.n_committed_words == 0, "stream-safety: expected 0 committed words on silence, got %d",
          snap.n_committed_words);
    CHECK(snap.audio_ms >= 59999.0, "stream-safety: expected >= 60000 ms fed, got %.1f", snap.audio_ms);
    CHECK(len_after_peek <= 32000,
          "stream-safety: silence audio_len grew unboundedly with peek (len=%d, max=32000)", len_after_peek);
    CHECK(cap_after_peek <= 65536,
          "stream-safety: silence audio_cap grew unboundedly with peek (cap=%d, max=65536)", cap_after_peek);

    // 2. Prolonged silence via ore_stream_feed alone (without calling peek):
    //    60 seconds of silence must still stay bounded in memory.
    CHECK(ore_stream_reset(st) == ORE_OK, "stream-safety: reset failed");
    for (int i = 0; i < 60; ++i) {
        CHECK(ore_stream_feed(st, silence, 16000) == ORE_OK, "stream-safety: feed-only silence %d failed", i);
    }
    const int len_feed_only = ore_stream_audio_len_for_test(st);
    const int cap_feed_only = ore_stream_audio_cap_for_test(st);
    CHECK(len_feed_only <= 64000,
          "stream-safety: silence audio_len grew unboundedly in feed-only loop (len=%d, max=64000)", len_feed_only);
    CHECK(cap_feed_only <= 131072,
          "stream-safety: silence audio_cap grew unboundedly in feed-only loop (cap=%d, max=131072)", cap_feed_only);
    CHECK(ore_stream_peek(st, &snap) == ORE_OK && snap.audio_ms >= 59999.0,
          "stream-safety: peek after feed-only silence failed (audio_ms=%.1f)", snap.audio_ms);

    // 3. NULL word pointer in hypothesis list must not crash str_copy_new(NULL).
    CHECK(ore_stream_reset(st) == ORE_OK, "stream-safety: reset before NULL word failed");
    const char *  words_with_null[] = { NULL, "ok" };
    const int64_t times_with_null[] = { 100, 300 };
    CHECK(ore_stream_submit_words_for_test(st, words_with_null, times_with_null, 2, 0, 0),
          "stream-safety: submit words with NULL entry failed");
    CHECK(ore_stream_peek(st, &snap) == ORE_OK && strcmp(snap.tentative, "ok") == 0,
          "stream-safety: expected tentative='ok' after NULL entry, got '%s'", snap.tentative);

    // 4. Invalid feed arguments return ORE_ERR_INVALID cleanly.
    CHECK(ore_stream_feed(NULL, silence, 160) == ORE_ERR_INVALID, "stream-safety: NULL stream must fail");
    CHECK(ore_stream_feed(st, silence, -1) == ORE_ERR_INVALID, "stream-safety: negative n_samples must fail");
    CHECK(ore_stream_feed(st, NULL, 160) == ORE_ERR_INVALID, "stream-safety: NULL samples with n>0 must fail");

    free(silence);
    ore_stream_close(st);
    ore_session_close(primary);
    ore_model_close(m);
}

static void test_heads_safety_regressions(const char * scratch_gguf) {
    CHECK(write_tiny_parakeet_gguf_ex(scratch_gguf, 6.0f, 1.0f, 0.5f, 0), "heads-safety: write gguf failed");
    const char * err = NULL;
    ore_model *  m   = ore_model_open(scratch_gguf, &err);
    CHECK(m != NULL, "heads-safety: open gguf failed");
    ore_session * s = ore_session_open(m, 1);
    CHECK(s != NULL, "heads-safety: session open failed");

    ore_pass_result res;
    CHECK(ore_session_last_pass(NULL, NULL, 0, &res) == ORE_ERR_INVALID,
          "heads-safety: NULL session must return ORE_ERR_INVALID");
    CHECK(ore_session_last_pass(s, NULL, 0, NULL) == ORE_ERR_INVALID,
          "heads-safety: NULL out must return ORE_ERR_INVALID");

    // Session with s->m == NULL must return ORE_ERR_INVALID without crashing.
    struct ore_session bad_sess;
    memset(&bad_sess, 0, sizeof(bad_sess));
    CHECK(ore_session_last_pass(&bad_sess, NULL, 0, &res) == ORE_ERR_INVALID,
          "heads-safety: session with NULL model must return ORE_ERR_INVALID");
    CHECK(ore_run_pass(&bad_sess, NULL, 0, &res) == ORE_ERR_INVALID,
          "heads-safety: ore_run_pass with NULL model must return ORE_ERR_INVALID");

    // ore_heads_eval_encoder with m->mel.sample_rate == 0 must not divide by zero.
    struct ore_model fake_m;
    memset(&fake_m, 0, sizeof(fake_m));
    fake_m.d_model        = 4;
    fake_m.mel.hop_length = 160;
    fake_m.mel.sample_rate = 0;  // zero sample rate!
    fake_m.side_head_mask = ORE_HEAD_BURSTS;
    float burst_w[3 * 4]  = { 0 };
    float burst_b[3]      = { 3.0f, -4.0f, -4.0f };
    fake_m.burst_w        = burst_w;
    fake_m.burst_b        = burst_b;

    struct ore_session fake_s;
    memset(&fake_s, 0, sizeof(fake_s));
    fake_s.m        = &fake_m;
    float enc[4]    = { 0 };
    ore_heads_eval_encoder(&fake_s, enc, 1, 100.0);
    CHECK(fake_s.pass_heads_valid == 1 && fake_s.pass_n_bursts == 1 &&
              fake_s.pass_burst_t0_ms[0] == 100 && fake_s.pass_burst_t1_ms[0] == 100,
          "heads-safety: zero sample_rate burst timestamps invalid (n=%d, t0=%lld, t1=%lld)",
          fake_s.pass_n_bursts, (long long) fake_s.pass_burst_t0_ms[0], (long long) fake_s.pass_burst_t1_ms[0]);

    ore_session_close(s);
    ore_model_close(m);
}

int main(int argc, char ** argv) {
    const char * scratch = (argc > 1 && argv[1] && argv[1][0]) ? argv[1] : "/tmp/roadmap_selftest.gguf";
    test_dsp_preroll();
    test_dsp_whisper_lift();
    test_dsp_clean_frame();
    test_dsp_aec();
    test_trie_accuracy_and_tiers();
    test_trie_weighted_session_and_benchmark_3000();
    test_stream_agreement_and_two_pass(scratch);
    test_single_pass_heads_and_backend(scratch);
    test_trie_safety_regressions();
    test_stream_silence_bounded_and_safety(scratch);
    test_heads_safety_regressions(scratch);

    if (g_failures == 0) {
        printf("test_roadmap_engine: ALL %d CHECKS PASSED\n", g_tests_run);
        return 0;
    }
    printf("test_roadmap_engine: %d of %d CHECKS FAILED\n", g_failures, g_tests_run);
    return 1;
}
