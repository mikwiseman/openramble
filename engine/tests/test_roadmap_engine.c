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
    free(s.dec.pm_slot);
    ore_free(s.dec.enc_proj.p);
    ore_free(s.dec.pred_proj.p);
    ore_free(s.dec.state.p);
    ore_free(s.dec.logits.p);
    ore_free(s.dec.probs.p);
    ore_free(s.dec.boosted.p);
    ore_free(s.dec.gates.p);
    ore_free(s.dec.recur.p);
    ore_free(s.dec.act.p);
    ore_free(s.dec.x.p);
    ore_free(s.dec.span_act.p);
    ore_free(s.dec.span_log.p);
    ore_free(s.dec.span_pre_hc.p);
    ore_free(s.dec.span_pre_p0.p);
    ore_qact_free(&s.dec.span_qact);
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

    const double t0 = ore_now_ms();
    ore_trie * big  = ore_trie_create(N_TERMS * 3);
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
    const double build_ms = ore_now_ms() - t0;

    // Verify accuracy and lookup batch latency across all 3,000 terms (12,000+ O(1) lookups)
    const double t1 = ore_now_ms();
    int exact_hits  = 0;
    for (int i = 0; i < N_TERMS; ++i) {
        int           state = 0;
        ore_trie_step step;
        memset(&step, 0, sizeof(step));
        for (int k = 0; k < term_lens[i]; ++k) {
            state = ore_trie_next(big, state, term_toks[i][k], &step);
        }
        if (state > 0 && step.is_end && step.depth == term_lens[i]) ++exact_hits;
    }
    const double lookup_ms = ore_now_ms() - t1;

    printf("  [bench] 3,000-term ore_trie: nodes=%d, build=%.3f ms, 3,000-term lookup batch=%.3f ms\n",
           ore_trie_node_count(big), build_ms, lookup_ms);
    CHECK(exact_hits == N_TERMS, "trie-bench: expected %d exact hits, got %d", N_TERMS, exact_hits);
    CHECK(build_ms < 5.0, "trie-bench: 3,000-term build too slow (%.3f ms)", build_ms);
    CHECK(lookup_ms < 1.0, "trie-bench: 3,000-term lookup batch exceeded 1 ms (%.3f ms)", lookup_ms);

    ore_trie_destroy(big);
    free(term_toks);
    free(term_lens);
}

int main(int argc, char ** argv) {
    (void) argc;
    (void) argv;
    test_dsp_preroll();
    test_dsp_whisper_lift();
    test_dsp_clean_frame();
    test_dsp_aec();
    test_trie_accuracy_and_tiers();
    test_trie_weighted_session_and_benchmark_3000();

    if (g_failures == 0) {
        printf("test_roadmap_engine: ALL %d CHECKS PASSED\n", g_tests_run);
        return 0;
    }
    printf("test_roadmap_engine: %d of %d CHECKS FAILED\n", g_failures, g_tests_run);
    return 1;
}
