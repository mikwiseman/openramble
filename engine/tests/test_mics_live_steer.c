// test_mics_live_steer.c - Red/green verification & measurement suite for
// ore_mics_live steering safety net, moved head, wrong marks, last-block
// edge cases, and multi-room gain retention.
//
// Uses only generated synthetic signals and the existing room simulator from
// test_mics_live.c. No recordings, models, or devices.
#define main orig_test_mics_live_main
#include "test_mics_live.c"
#undef main

enum { STEER_H = ORE_MICS_HOP_SIZE, STEER_D = ORE_MICS_FFT_SIZE - ORE_MICS_HOP_SIZE, STEER_SR = 16000 };

static int  s_checks   = 0;
static int  s_failures = 0;
static char s_fail_log[16][256];
static int  s_fail_log_n = 0;

#define S_CHECK(cond, ...)                                                       \
    do {                                                                         \
        ++s_checks;                                                              \
        if (!(cond)) {                                                           \
            char s_msg_[256];                                                    \
            snprintf(s_msg_, sizeof(s_msg_), __VA_ARGS__);                       \
            printf("FAIL: %s\n", s_msg_);                                        \
            if (s_fail_log_n < 16) snprintf(s_fail_log[s_fail_log_n++], 256, "%s", s_msg_); \
            ++s_failures;                                                        \
        }                                                                        \
    } while (0)

static double rms_win(const float * x, int a, int b) {
    if (b <= a) return 0.0;
    double s = 0.0;
    for (int i = a; i < b; ++i) s += (double) x[i] * (double) x[i];
    return sqrt(s / (double) (b - a));
}

// Measures worst owner level (dB relative to mic 0) over all 300 ms (4800-sample)
// windows stepped by 50 ms within `[start_s, end_s)` where clean owner speech is
// active (`rms(owner_ref) >= owner_thresh`).
// When `use_proj` is 1, projects `est` onto clean `owner_ref` (exact owner gain
// even in double-talk!); when 0, uses direct RMS ratio `est / ref` (solo owner).
static float worst_300ms_owner_db(
    const float * est, int n_est, const float * owner_ref, int n_ref, int lag,
    int start_smp, int end_smp, float owner_thresh, int use_proj, int * out_worst_ms) {
    const int win  = 4800;  // 300 ms at 16 kHz
    const int step = 800;   // 50 ms step
    float     worst = 999.0f;
    int       w_pos = -1;
    if (end_smp > n_ref) end_smp = n_ref;
    for (int a = start_smp; a + win <= end_smp; a += step) {
        if (a + lag < 0 || a + lag + win > n_est) continue;
        double ref_sq = 0.0, est_sq = 0.0, dot = 0.0;
        for (int i = a; i < a + win; ++i) {
            const double r = (double) owner_ref[i];
            const double y = (double) est[i + lag];
            ref_sq += r * r;
            est_sq += y * y;
            dot += y * r;
        }
        const double ref_r = sqrt(ref_sq / (double) win);
        if (ref_r < (double) owner_thresh) continue;
        double gain_lin;
        if (use_proj) {
            // Projected linear gain of owner component onto clean owner_ref
            gain_lin = dot / (ref_sq + 1e-18);
            if (gain_lin < 1e-6) gain_lin = 1e-6;
        } else {
            gain_lin = sqrt((est_sq + 1e-18) / (ref_sq + 1e-18));
        }
        const float db = (float) (20.0 * log10(gain_lin));
        if (db < worst) {
            worst = db;
            w_pos = (int) ((int64_t) a * 1000 / STEER_SR);
        }
    }
    if (out_worst_ms) *out_worst_ms = w_pos;
    return (worst > 900.0f) ? 0.0f : worst;
}

static ore_mics_live * open_live(int rate) {
    ore_mics_live_config cfg = { .sample_rate = rate, .channels = 3 };
    ore_mics_live *      m   = ore_mics_live_open(&cfg);
    S_CHECK(m != NULL && ore_mics_live_latency_samples_16k(m) == STEER_D, "open_live(%d) failed", rate);
    return m;
}

static float lcg_noise(uint32_t * seed) {
    *seed = 1664525u * (*seed) + 1013904223u;
    return (float) (*seed >> 8) * (1.0f / 8388608.0f) - 1.0f;
}

// ---- Item 4: Last-block small points ----------------------------------------

static void test_last_block_partial_hop_health(void) {
    printf("\n=== Item 4a: Partial-hop channel health at 16 kHz and 48 kHz ===\n");
    const int tail_lens[] = { 96, 384 };
    for (int f = 1; f <= 3; f += 2) {
        for (int ti = 0; ti < 2; ++ti) {
            const int end = 12 * STEER_H;
            const int n   = end + tail_lens[ti];
            const int cap = n + STEER_D + 2 * STEER_H;
            float *   in  = (float *) calloc((size_t) (3 * f * n), sizeof(float));
            float *   out = (float *) calloc((size_t) cap, sizeof(float));
            for (int i = 0; i < f * n; ++i) {
                const float v  = 0.008f * sinf(0.19634954f * (float) i / (float) f);
                in[3 * i + 0]  = (i >= f * end) ? 0.0f : v;
                in[3 * i + 1]  = v;
                in[3 * i + 2]  = v;
            }
            ore_mics_live * m = open_live(STEER_SR * f);
            int live = 0, tail = 0;
            for (int p = 0; p < f * n;) {
                int k = f * n - p, got = 0;
                if (k > 512) k = 512;
                S_CHECK(ore_mics_live_process_interleaved(m, in + 3 * p, k, out + live, cap - live, &got, NULL, 0, NULL) == ORE_OK,
                        "partial-hop process failed");
                p += k;
                live += got;
            }
            // Before flush, stats should already reflect dead ch0 on the partial hop
            // so a caller bridging a flush failure picks healthy ref channel 1!
            ore_mics_live_stats st_pre = { 0 };
            ore_mics_live_get_stats(m, &st_pre);
            S_CHECK(ore_mics_live_flush(m, out + live, cap - live, &tail, NULL, 0, NULL) == ORE_OK, "partial-hop flush failed");
            ore_mics_live_stats st_post = { 0 };
            ore_mics_live_get_stats(m, &st_post);

            const int    emitted = live > STEER_D ? live - STEER_D : 0;
            const int    chk_len = tail_lens[ti] < 192 ? tail_lens[ti] : 192;
            const double last_r  = rms_win(out + STEER_D, n - chk_len, n);
            printf("partial rate=%d tail=%d live=%d due=%d pre_ref=%d post_ref=%d lastRMS=%.6g\n",
                   STEER_SR * f, tail_lens[ti], emitted, n - emitted, st_pre.ref_channel, st_post.ref_channel, last_r);
            S_CHECK(live + tail >= STEER_D + n && emitted <= n, "rate=%d tail=%d output coverage", STEER_SR * f, tail_lens[ti]);
            S_CHECK(last_r > 0.002, "rate=%d tail=%d dead ch0 partial hop lost tail (rms=%.6g)", STEER_SR * f, tail_lens[ti], last_r);
            S_CHECK(st_post.ref_channel == 1 && st_post.channel_dead[0] == 1,
                    "rate=%d tail=%d post-flush ref=%d dead0=%d", STEER_SR * f, tail_lens[ti], st_post.ref_channel, st_post.channel_dead[0]);
            if (tail_lens[ti] >= 96) {
                S_CHECK(st_pre.ref_channel == 1, "rate=%d tail=%d pre-flush ref=%d (expected 1 for flush-fail safety)",
                        STEER_SR * f, tail_lens[ti], st_pre.ref_channel);
            }
            ore_mics_live_close(m);
            free(in);
            free(out);
        }
    }
}

static void test_last_block_48k_fir_drain(void) {
    printf("\n=== Item 4b: 48 kHz FIR filter delay (0.46 ms) drained and trimmed ===\n");
    enum { N = 4800, CAP = 8192 };
    float in[3 * N];
    float out[CAP];
    memset(in, 0, sizeof(in));
    memset(out, 0, sizeof(out));
    for (int c = 0; c < 3; ++c) {
        in[3 * (N - 1) + c]    = 0.01f;
        in[3 * (N - 1201) + c] = 0.01f;
    }
    ore_mics_live * m = open_live(48000);
    int             a = 0, b = 0;
    S_CHECK(ore_mics_live_process_interleaved(m, in, N, out, CAP, &a, NULL, 0, NULL) == ORE_OK, "48k imp process");
    S_CHECK(ore_mics_live_flush(m, out + a, CAP - a, &b, NULL, 0, NULL) == ORE_OK, "48k imp flush");
    S_CHECK(a + b >= STEER_D + N / 3, "48k imp output length %d < %d", a + b, STEER_D + N / 3);
    const double earlier = rms_win(out + STEER_D, 1184, 1216);
    const double final_r = rms_win(out + STEER_D, 1568, 1600);
    printf("48k impulses: earlier=%.8g final=%.8g ratio=%.3f\n", earlier, final_r, final_r / (earlier + 1e-12));
    S_CHECK(earlier > 3e-4 && final_r > 0.5 * earlier,
            "48k final impulse missing (earlier=%.6g final=%.6g)", earlier, final_r);
    ore_mics_live_close(m);

    // Also verify block-size invariance on impulse48 (17-frame vs full) and exact 10-min count
    ore_mics_live * m2 = open_live(48000);
    float           out2[CAP];
    memset(out2, 0, sizeof(out2));
    int a2 = 0, b2 = 0;
    for (int p = 0; p < N; p += 17) {
        int k = (N - p < 17) ? (N - p) : 17, got = 0;
        ore_mics_live_process_interleaved(m2, in + 3 * p, k, out2 + a2, CAP - a2, &got, NULL, 0, NULL);
        a2 += got;
    }
    ore_mics_live_flush(m2, out2 + a2, CAP - a2, &b2, NULL, 0, NULL);
    float maxd = 0.0f;
    for (int i = 0; i < STEER_D + N / 3; ++i) {
        const float d = fabsf(out[i] - out2[i]);
        if (d > maxd) maxd = d;
    }
    S_CHECK(a2 + b2 == a + b && maxd == 0.0f, "48k impulse block-size diff=%g", maxd);
    ore_mics_live_close(m2);
}

static void test_last_block_flush_fault_ref(void) {
    printf("\n=== Item 4c: Failure while flushing uses last healthy reference ===\n");
    // Ch0 dies at hop 6 (ref switches to ch1). Then on partial hop 12 (256 samples),
    // ALL channels drop to zero before flush. Flush must keep ref=1 (not revert to dead ch0)
    // so the buffered OLA tail from hops 10..11 drains cleanly from ch1!
    const int n_live_hops = 12;
    const int part        = 256;
    const int n           = n_live_hops * STEER_H + part;
    const int cap         = n + STEER_D + 2 * STEER_H;
    float *   in          = (float *) calloc((size_t) (3 * n), sizeof(float));
    float *   out         = (float *) calloc((size_t) cap, sizeof(float));
    for (int i = 0; i < n; ++i) {
        const float v = 0.008f * sinf(0.19634954f * (float) i);
        if (i < 6 * STEER_H) {
            in[3 * i + 0] = in[3 * i + 1] = in[3 * i + 2] = v;
        } else if (i < n_live_hops * STEER_H) {
            in[3 * i + 0] = 0.0f;  // ch0 dead!
            in[3 * i + 1] = in[3 * i + 2] = v;
        } else {
            // Final partial hop: all channels drop out (0.0)
            in[3 * i + 0] = in[3 * i + 1] = in[3 * i + 2] = 0.0f;
        }
    }
    ore_mics_live * m = open_live(STEER_SR);
    int             a = 0, b = 0;
    S_CHECK(ore_mics_live_process_interleaved(m, in, n, out, cap, &a, NULL, 0, NULL) == ORE_OK, "flush-fault process");
    S_CHECK(ore_mics_live_flush(m, out + a, cap - a, &b, NULL, 0, NULL) == ORE_OK, "flush-fault flush");
    ore_mics_live_stats st = { 0 };
    ore_mics_live_get_stats(m, &st);
    // Hops 10..11 (samples 10*H .. 12*H) were alive on ch1 and drained during flush!
    const double tail_ch1_rms = rms_win(out + STEER_D, 10 * STEER_H, 12 * STEER_H);
    printf("all-dead-on-flush: ref=%d tail_hop10_11_rms=%.6g (expected ~0.00566)\n", st.ref_channel, tail_ch1_rms);
    S_CHECK(st.ref_channel == 1, "flush all-dead reverted ref to %d instead of last healthy ref 1", st.ref_channel);
    S_CHECK(tail_ch1_rms > 0.003, "flush OLA tail lost healthy ch1 audio (rms=%.6g)", tail_ch1_rms);
    ore_mics_live_close(m);
    free(in);
    free(out);
}

// ---- Item 1 & 3: Room voice wrong marks, stopped marks, preloaded stale 50 --

static void test_room_voice_and_wrong_marks(void) {
    printf("\n=== Items 1 & 3: Room voice wrong4s, wrong-stop, stale50, right, blind ===\n");
    scene_t sc;
    build_multi_scene(&sc, STEER_SR, 12.0f, 0.35f, 0.05f, 1, 1.0f, 0.02f, 1, 9017u);
    for (int i = 0; i < sc.n; ++i) {
        const int owner = i >= 4 * STEER_SR || (i / STEER_SR) % 2;
        for (int c = 0; c < 3; ++c) {
            sc.ch[c][i] = 0.03f * ((owner ? sc.owner_ch[c][i] : sc.interf_ch[c][i]) + sc.noise_ch[c][i]);
        }
    }
    const char * names[] = { "right", "wrong4s", "wrong-stop", "stale50", "blind" };
    for (int mode = 0; mode < 5; ++mode) {
        ore_mics_live * m     = open_live(STEER_SR);
        int             sent  = 0;
        int             avail = (mode == 3) ? 50 : 0;
        int             nout  = 0;
        const int       cap   = sc.n + STEER_D + 2 * STEER_H;
        float *         out   = (float *) calloc((size_t) cap, sizeof(float));
        for (int i = 0; i < sc.n; i += STEER_H) {
            if (mode != 4 && (avail - sent >= 12) && (mode != 2 || sent < 48)) {
                for (; sent < avail; ++sent) {
                    const int   mid   = 1280 * sent + 640;
                    int         owner = mid >= 4 * STEER_SR || (mid / STEER_SR) % 2;
                    if (mid < 4 * STEER_SR && mode != 0) owner = !owner;
                    const float like  = owner ? 0.65f : 0.10f;
                    const float row[4] = { like, like * 0.95f, 0.0f, 1.0f };
                    S_CHECK(ore_mics_live_push_fddt(m, sent, row, 1) == ORE_OK, "room_voice push_fddt");
                }
            }
            const int     k         = (sc.n - i < STEER_H) ? (sc.n - i) : STEER_H;
            const float * planes[3] = { sc.ch[0] + i, sc.ch[1] + i, sc.ch[2] + i };
            int           got       = 0;
            S_CHECK(ore_mics_live_process_planar(m, planes, k, out + nout, cap - nout, &got, NULL, 0, NULL) == ORE_OK,
                    "room_voice process");
            nout += got;
            avail = nout > STEER_D ? (nout - STEER_D) / 1280 : 0;
        }
        int f16 = 0;
        ore_mics_live_flush(m, out + nout, cap - nout, &f16, NULL, 0, NULL);
        nout += f16;

        ore_mics_live_stats st = { 0 };
        ore_mics_live_get_stats(m, &st);
        const int times[] = { 2, 3, 4, 5, 6, 8, 10 };
        double    g[7];
        for (int k = 0; k < 7; ++k) {
            const int a = times[k] * STEER_SR + STEER_SR / 5;
            const int b = a + 3 * STEER_SR / 5;
            g[k]        = 20.0 * log10(rms_win(out + STEER_D, a, b) / (rms_win(sc.ch[0], a, b) + 1e-12));
        }
        int         w_ms   = -1;
        // Measure worst 300 ms owner level after healing window:
        // right/blind: from 4.0 s; wrong4s/wrong-stop/stale50: from 6.0 s (1 s after right marks/stop)
        const int   eval_a = (mode == 0 || mode == 4) ? (4 * STEER_SR) : (6 * STEER_SR);
        const float w300   = worst_300ms_owner_db(out, nout, sc.ch[0], sc.n, STEER_D,
                                                  eval_a, 11 * STEER_SR, 0.001f, 0, &w_ms);
        printf("voice_room %-10s shifts=%d t=2,3,4,5,6,8,10: %+.2f %+.2f %+.2f %+.2f %+.2f %+.2f %+.2f | worst300(%ds..11s)=%+.2f dB @%dms\n",
               names[mode], st.head_shifts, g[0], g[1], g[2], g[3], g[4], g[5], g[6], eval_a / STEER_SR, w300, w_ms);

        // Assertions:
        if (mode == 0 || mode == 4) {
            S_CHECK(g[2] > -2.0 && g[3] > -2.0 && g[4] > -2.0 && g[5] > -2.0 && g[6] > -2.0,
                    "voice_room %s degraded owner", names[mode]);
        } else if (mode == 1) {
            // wrong4s: right marks for 4..4.8s arrive at ~4.9s; by t=6s (within 1s!) must be healed!
            S_CHECK(g[4] > -2.0 && g[5] > -2.0 && g[6] > -2.0 && w300 > -3.0f,
                    "voice_room wrong4s did not heal within 1s (t6=%+.2f t10=%+.2f w300=%+.2f)", g[4], g[6], w300);
        } else if (mode == 2) {
            // wrong-stop: marks stop at 3.84s -> safety net must fall back within ~1.5s!
            S_CHECK(g[4] > -2.0 && g[5] > -2.0 && g[6] > -2.0 && w300 > -3.0f,
                    "voice_room wrong-stop stayed suppressed (t6=%+.2f t8=%+.2f t10=%+.2f w300=%+.2f)", g[4], g[5], g[6], w300);
        } else if (mode == 3) {
            // stale50: right marks start at step 50 (~5.05s) -> by t=6s must be healed!
            S_CHECK(g[4] > -2.0 && g[5] > -2.0 && g[6] > -2.0 && w300 > -3.0f,
                    "voice_room stale50 did not heal (t6=%+.2f t10=%+.2f w300=%+.2f)", g[4], g[6], w300);
        }
        ore_mics_live_close(m);
        free(out);
    }
    scene_free(&sc);
}

// ---- Item 1, 2, 3: Directional aim & head turns (from test_bt_live.c) -------

static void test_survey_aim_and_turns(void) {
    printf("\n=== Items 1, 2, 3: Survey aim (6 modes) & realistic head turns (5 modes) ===\n");
    const char * aim_labels[] = {
        "correct", "inverted-then-correct", "inverted-then-absent",
        "preloaded-50-wrong", "turn-and-correct", "turn-and-absent"
    };
    for (int mode = 0; mode < 6; ++mode) {
        enum { N = 12 * STEER_SR, CAP = N + STEER_D + 2 * STEER_H };
        float * in     = (float *) calloc(3 * N, sizeof(float));
        float * out    = (float *) calloc(CAP, sizeof(float));
        float * source = (float *) calloc(N + 4, sizeof(float));
        float * ref    = (float *) calloc(N, sizeof(float));
        uint32_t seed  = 765;
        float    slow  = 0.0f;
        for (int i = 0; i < N; ++i) {
            const int target = i >= 4 * STEER_SR || (i / STEER_SR) % 2;
            const float v    = lcg_noise(&seed);
            slow             = 0.7f * slow + 0.3f * v;
            source[i + 4]    = 0.009f * (1.0f + 0.9f * sinf(0.00185f * (float) i)) * slow;
            for (int c = 0; c < 3; ++c) {
                int d = target ? c * 2 : (2 - c) * 2;
                if (mode >= 4 && i >= 6 * STEER_SR) d = (2 - c) * 2;
                in[3 * i + c] = source[i + 4 - d] + 0.0001f * lcg_noise(&seed);
            }
            ref[i] = in[3 * i];
        }
        ore_mics_live * m     = open_live(STEER_SR);
        int             total = 0, step = 0;
        if (mode == 3) {
            float old[50 * 4];
            for (int k = 0; k < 50; ++k) {
                const int target = ((k * 1280 + 640) / STEER_SR) % 2;
                old[4 * k]       = old[4 * k + 1] = target ? -0.25f : 0.95f;
                old[4 * k + 2]   = old[4 * k + 3] = 1.0f;
            }
            ore_mics_live_push_fddt(m, 0, old, 50);
            step = 50;
        }
        for (int p = 0; p < N; p += STEER_H) {
            const int n   = (N - p < STEER_H) ? (N - p) : STEER_H;
            int       got = 0;
            ore_mics_live_process_interleaved(m, in + 3 * p, n, out + total, CAP - total, &got, NULL, 0, NULL);
            total += got;
            const int available = (total > STEER_D ? (total - STEER_D) / 1280 : 0);
            if (available - step >= 12 && (mode != 2 || step < 48) && (mode != 5 || step < 72)) {
                for (; step < available; ++step) {
                    const int   mid    = step * 1280 + 640;
                    int         target = mid >= 4 * STEER_SR || (mid / STEER_SR) % 2;
                    if ((mode == 1 || mode == 2) && mid < 4 * STEER_SR) target = !target;
                    const float row[4] = { target ? 0.95f : -0.25f, target ? 0.95f : -0.25f, 1.0f, 1.0f };
                    ore_mics_live_push_fddt(m, step, row, 1);
                }
            }
        }
        int f16 = 0;
        ore_mics_live_flush(m, out + total, CAP - total, &f16, NULL, 0, NULL);
        total += f16;
        ore_mics_live_stats st = { 0 };
        ore_mics_live_get_stats(m, &st);

        double g[9];
        for (int sec = 2; sec <= 10; ++sec) {
            const int a = sec * STEER_SR + STEER_SR / 5;
            const int b = sec * STEER_SR + 4 * STEER_SR / 5;
            g[sec - 2]  = 20.0 * log10(rms_win(out + STEER_D, a, b) / (rms_win(ref, a, b) + 1e-12));
        }
        // Evaluate worst 300 ms owner level after recovery window:
        // mode 0: s4..11; mode 1,2,3: s6..11; mode 4,5 (turn@6s): s6.5..11 (within 0.5 s of move!)
        const int   eval_a = (mode == 0) ? (4 * STEER_SR)
                             : (mode >= 4) ? (6 * STEER_SR + STEER_SR / 2)
                             : (6 * STEER_SR);
        int         w_ms   = -1;
        const float w300   = worst_300ms_owner_db(out, total, ref, N, STEER_D, eval_a, 11 * STEER_SR, 0.001f, 0, &w_ms);
        printf("aim %-22s upd=%2d sh=%d s2..10: %+.2f %+.2f %+.2f %+.2f %+.2f %+.2f %+.2f %+.2f %+.2f | w300=%+.2f @%dms\n",
               aim_labels[mode], st.aim_updates, st.head_shifts,
               g[0], g[1], g[2], g[3], g[4], g[5], g[6], g[7], g[8], w300, w_ms);

        if (mode == 0) {
            S_CHECK(w300 > -2.0f, "aim correct worst300=%+.2f", w300);
        } else if (mode == 1 || mode == 2 || mode == 3) {
            S_CHECK(g[4] > -2.0 && g[6] > -2.0 && g[8] > -2.0 && w300 > -3.0f,
                    "aim %s failed recovery (s6=%+.2f s10=%+.2f w300=%+.2f)", aim_labels[mode], g[4], g[8], w300);
        } else {
            // Turn at 6.0 s: must notice/fallback within 0.5 s (w300 from 6.5 s > -3 dB) and stay healthy s7..10!
            S_CHECK(g[5] > -2.0 && g[6] > -2.0 && g[8] > -2.0 && w300 > -3.0f,
                    "aim %s turn failed (s7=%+.2f s10=%+.2f w300@6.5s+=%+.2f)", aim_labels[mode], g[5], g[8], w300);
        }
        ore_mics_live_close(m);
        free(in); free(out); free(source); free(ref);
    }

    const char * move_names[] = { "front", "into-other", "away", "into-other-soft", "back-at14" };
    for (int mode = 0; mode < 5; ++mode) {
        enum { N = 20 * STEER_SR, CAP = N + STEER_D + 2 * STEER_H };
        float *  in     = (float *) calloc(3 * N, sizeof(float));
        float *  out    = (float *) calloc(CAP, sizeof(float));
        float *  source = (float *) calloc(N + 2, sizeof(float));
        float *  ref    = (float *) calloc(N, sizeof(float));
        uint32_t seed   = 465;
        float    slow   = 0.0f;
        for (int i = 0; i < N; ++i) {
            const int target = i >= 4 * STEER_SR || (i / STEER_SR) % 2;
            slow             = 0.8f * slow + 0.2f * lcg_noise(&seed);
            source[i + 2]    = 0.009f * (1.0f + 0.9f * sinf(0.00185f * (float) i)) * slow;
            for (int c = 0; c < 3; ++c) {
                int d = target ? 1 : 2 - c;
                if (i >= 6 * STEER_SR && mode != 0) d = (mode == 2 ? c : 2 - c);
                if (i >= 14 * STEER_SR && mode == 4) d = 1;
                in[3 * i + c] = source[i + 2 - d] + 0.0001f * lcg_noise(&seed);
            }
            ref[i] = in[3 * i];
        }
        ore_mics_live * m     = open_live(STEER_SR);
        int             total = 0, step = 0;
        for (int p = 0; p < N; p += STEER_H) {
            const int n   = (N - p < STEER_H) ? (N - p) : STEER_H;
            int       got = 0;
            ore_mics_live_process_interleaved(m, in + 3 * p, n, out + total, CAP - total, &got, NULL, 0, NULL);
            total += got;
            const int available = (total > STEER_D ? (total - STEER_D) / 1280 : 0);
            if (available - step >= 12) {
                for (; step < available; ++step) {
                    const int   mid    = step * 1280 + 640;
                    const int   target = mid >= 4 * STEER_SR || (mid / STEER_SR) % 2;
                    const float sim    = (mode == 3) ? (target ? 0.58f : 0.12f) : (target ? 0.95f : -0.25f);
                    const float row[4] = { sim, sim, 1.0f, 1.0f };
                    ore_mics_live_push_fddt(m, step, row, 1);
                }
            }
        }
        int f16 = 0;
        ore_mics_live_flush(m, out + total, CAP - total, &f16, NULL, 0, NULL);
        total += f16;
        ore_mics_live_stats st = { 0 };
        ore_mics_live_get_stats(m, &st);

        // Check t=5, 6.5 (0.5s after move!), 7, 9, 12, 15, 18
        const int win_a[7] = {
            5 * STEER_SR + 3200,
            6 * STEER_SR + 8000,   // 6.5..7.0 s
            7 * STEER_SR + 3200,
            9 * STEER_SR + 3200,
            12 * STEER_SR + 3200,
            15 * STEER_SR + 3200,
            18 * STEER_SR + 3200
        };
        const int win_b[7] = {
            5 * STEER_SR + 12800,
            7 * STEER_SR,
            7 * STEER_SR + 12800,
            9 * STEER_SR + 12800,
            12 * STEER_SR + 12800,
            15 * STEER_SR + 12800,
            18 * STEER_SR + 12800
        };
        double g[7];
        for (int k = 0; k < 7; ++k) {
            g[k] = 20.0 * log10(rms_win(out + STEER_D, win_a[k], win_b[k]) / (rms_win(ref, win_a[k], win_b[k]) + 1e-12));
        }
        int         w_ms = -1;
        const float w300 = worst_300ms_owner_db(out, total, ref, N, STEER_D,
                                                6 * STEER_SR + STEER_SR / 2, 19 * STEER_SR, 0.001f, 0, &w_ms);
        printf("move %-16s sh=%d t=5,6.5,7,9,12,15,18: %+.2f %+.2f %+.2f %+.2f %+.2f %+.2f %+.2f | w300(6.5s+)=%+.2f @%dms\n",
               move_names[mode], st.head_shifts, g[0], g[1], g[2], g[3], g[4], g[5], g[6], w300, w_ms);

        // Within 0.5 s (at t=6.5s) must not be deeply attenuated; within 1.0 s (t=7s+) must stay within ~1.5 dB!
        S_CHECK(g[1] > -2.5 && g[2] > -2.0 && g[3] > -1.5 && w300 > -3.0f,
                "move %s failed fast recovery (t6.5=%+.2f t7=%+.2f t9=%+.2f w300=%+.2f)",
                move_names[mode], g[1], g[2], g[3], w300);
        if (mode == 2) {
            // Moving away should not stay boosted > +2.0 dB at t=7s (1s after move)
            S_CHECK(fabs(g[2]) < 2.0, "move away still distorted at t=7s (%+.2f dB)", g[2]);
        }
        ore_mics_live_close(m);
        free(in); free(out); free(source); free(ref);
    }
}

// ---- Item 1: Explicit 1.5 s stale-marks safety-net test ---------------------

static void test_stale_marks_1500ms_safety_net(void) {
    printf("\n=== Item 1: Stale marks (> 1.5 s) while aim pushes down -> fade to ref ===\n");
    scene_t sc;
    // Owner + strong off-axis interferer for 10 s; marks arrive only for 0..3.0 s then STOP!
    build_multi_scene(&sc, STEER_SR, 10.0f, 0.35f, 0.05f, 1, 1.0f, 0.30f, 1, 7701u);
    const int     cap     = sc.n + STEER_D + 2 * STEER_H;
    float *       out     = (float *) calloc((size_t) cap, sizeof(float));
    ore_mics_live * m     = open_live(STEER_SR);
    const int     stop_st = (3 * STEER_SR) / 1280;  // 3.0 s
    int           nout    = 0, next_st = 0;

    for (int i = 0; i < sc.n; i += STEER_H) {
        const int     k         = (sc.n - i < STEER_H) ? (sc.n - i) : STEER_H;
        const float * planes[3] = { sc.ch[0] + i, sc.ch[1] + i, sc.ch[2] + i };
        int           got       = 0;
        ore_mics_live_process_planar(m, planes, k, out + nout, cap - nout, &got, NULL, 0, NULL);
        nout += got;
        const int cur16 = i + k;
        const int avail = (cur16 - 1280) / 1280;
        if (avail > next_st && next_st < stop_st) {
            int cnt = avail - next_st;
            if (next_st + cnt > stop_st) cnt = stop_st - next_st;
            if (cnt > 0) {
                ore_mics_live_push_fddt(m, next_st, sc.fddt + (size_t) next_st * 4u, cnt);
                next_st += cnt;
            }
        }
    }
    int f16 = 0;
    ore_mics_live_flush(m, out + nout, cap - nout, &f16, NULL, 0, NULL);
    nout += f16;

    // At t=2.0..3.0 s (marks active): aim should be actively pushing noise down (diff from mic0 > 0.01)
    // At t=5.0..6.0 s (> 1.5 s after marks stopped at 3.0 s): must have faded back to plain mic0!
    double diff_active = 0.0, diff_stale = 0.0;
    for (int i = 2 * STEER_SR; i < 3 * STEER_SR; ++i) {
        const double d = (double) out[i + STEER_D] - (double) sc.ch[0][i];
        diff_active += d * d;
    }
    for (int i = 5 * STEER_SR; i < 6 * STEER_SR; ++i) {
        const double d = (double) out[i + STEER_D] - (double) sc.ch[0][i];
        diff_stale += d * d;
    }
    const double rms_act   = sqrt(diff_active / STEER_SR);
    const double rms_stale = sqrt(diff_stale / STEER_SR);
    const double ref_rms   = rms_win(sc.ch[0], 5 * STEER_SR, 6 * STEER_SR);
    const double rel_stale = rms_stale / (ref_rms + 1e-12);
    // Check no click at fallback transition [4.3 .. 5.0 s]
    const float  ref_j     = max_sample_jump(sc.ch[0], 4 * STEER_SR, 5 * STEER_SR);
    const float  out_j     = max_sample_jump(out, 4 * STEER_SR + STEER_D, 5 * STEER_SR + STEER_D);
    printf("stale-1.5s: active_diff_rms=%.5f stale_diff_rms=%.5f (rel=%.4f) jump=%.4f vs ref=%.4f\n",
           rms_act, rms_stale, rel_stale, out_j, ref_j);
    S_CHECK(rms_act > 0.01, "beamformer never became active before marks stopped (rms_act=%.5f)", rms_act);
    S_CHECK(rel_stale < 0.05, "stale marks (>1.5s) did not fade to reference mic (rel_diff=%.4f)", rel_stale);
    S_CHECK(out_j <= ref_j * 2.5f + 0.05f, "stale-mark fallback caused click (%.4f vs %.4f)", out_j, ref_j);

    ore_mics_live_close(m);
    free(out);
    scene_free(&sc);
}

// ---- Item 3: Reverberant wrong-start with ongoing interferer ----------------

static void test_wrong_start_with_active_interferer(void) {
    printf("\n=== Item 3: Stranger speaks first 0..2.5s (marked as owner), then owner+interferer 2.5..10s ===\n");
    scene_t sc;
    build_multi_scene(&sc, STEER_SR, 10.0f, 0.35f, 0.05f, 1, 0.90f, 0.45f, 1, 3301u);
    // Stranger speaks first during [0..2.5 s) (silence owner during [0..2.5 s) and falsely
    // mark the stranger as owner = 0.75); then owner + ongoing 0 dB interferer speak from
    // 2.5 s onward with right marks (0.50 s lag).
    const int n_first = (int) (2.5f * STEER_SR);
    for (int i = 0; i < n_first; ++i) {
        for (int c = 0; c < 3; ++c) {
            sc.ch[c][i] -= sc.owner_ch[c][i];
            sc.owner_ch[c][i] = 0.0f;
        }
    }
    float * fddt_clean = (float *) malloc((size_t) sc.n_fddt * 4u * sizeof(float));
    float * fddt_mod   = (float *) malloc((size_t) sc.n_fddt * 4u * sizeof(float));
    memcpy(fddt_clean, sc.fddt, (size_t) sc.n_fddt * 4u * sizeof(float));
    memcpy(fddt_mod, sc.fddt, (size_t) sc.n_fddt * 4u * sizeof(float));
    const int flip_steps = n_first / 1280;
    for (int s = 0; s < flip_steps && s < sc.n_fddt; ++s) {
        if (fddt_mod[s * 4 + 3] > 0.5f) {
            fddt_clean[s * 4 + 0] = 0.05f;
            fddt_clean[s * 4 + 1] = 0.05f;
            fddt_mod[s * 4 + 0]   = 0.75f;
            fddt_mod[s * 4 + 1]   = 0.72f;
        }
    }
    const int     cap     = sc.n + STEER_D + 2 * STEER_H;
    float *       y_wrong = (float *) calloc((size_t) cap, sizeof(float));
    float *       y_clean = (float *) calloc((size_t) cap, sizeof(float));
    const float * ptrs[3] = { sc.ch[0], sc.ch[1], sc.ch[2] };
    ore_mics_live_config cfg = { 16000, 3, 0, 1000, 0, NULL };
    const int n_y = run_live_aim(&cfg, ptrs, sc.n, 256, fddt_mod, sc.n_fddt, 0.50f, y_wrong, cap, NULL, 0, NULL, NULL, NULL);
    const int n_c = run_live_aim(&cfg, ptrs, sc.n, 256, fddt_clean, sc.n_fddt, 0.50f, y_clean, cap, NULL, 0, NULL, NULL, NULL);

    sec_metrics_t b_late, y_late, c_late;
    measure_window(sc.ch[0], sc.n, sc.owner_ch[0], sc.n, 5 * STEER_SR, 9 * STEER_SR, 0, STEER_SR, &b_late);
    measure_window(y_wrong, n_y, sc.owner_ch[0], sc.n, 5 * STEER_SR, 9 * STEER_SR, STEER_D, STEER_SR, &y_late);
    measure_window(y_clean, n_c, sc.owner_ch[0], sc.n, 5 * STEER_SR, 9 * STEER_SR, STEER_D, STEER_SR, &c_late);
    int         w_ms = -1, wc_ms = -1;
    const float w300  = worst_300ms_owner_db(y_wrong, n_y, sc.owner_ch[0], sc.n, STEER_D,
                                             5 * STEER_SR, 9 * STEER_SR, 0.08f, 1, &w_ms);
    const float w300c = worst_300ms_owner_db(y_clean, n_c, sc.owner_ch[0], sc.n, STEER_D,
                                             5 * STEER_SR, 9 * STEER_SR, 0.08f, 1, &wc_ms);
    printf("wrong-start+interf [5..9s]: SIR gain=%+.2f (clean %+.2f) dB, SI-SDR gain=%+.2f (clean %+.2f) dB, gain_err=%+.2f (clean %+.2f) dB, worst300=%+.2f (clean %+.2f) dB @%dms\n",
           y_late.sir_db - b_late.sir_db, c_late.sir_db - b_late.sir_db,
           y_late.sisdr_db - b_late.sisdr_db, c_late.sisdr_db - b_late.sisdr_db,
           y_late.gain_err_db, c_late.gain_err_db, w300, w300c, w_ms);
    S_CHECK((y_late.sir_db - b_late.sir_db) >= 3.0f
            && (y_late.sisdr_db - b_late.sisdr_db) >= 2.0f
            && fabsf(y_late.gain_err_db) < 3.0f,
            "wrong-start+interf did not heal cleanly (SIR=%+.2f/%+.2f SIS=%+.2f/%+.2f gain=%+.2f/%+.2f w300=%+.2f)",
            y_late.sir_db - b_late.sir_db, c_late.sir_db - b_late.sir_db,
            y_late.sisdr_db - b_late.sisdr_db, c_late.sisdr_db - b_late.sisdr_db,
            y_late.gain_err_db, c_late.gain_err_db, w300);

    free(y_wrong);
    free(y_clean);
    free(fddt_mod);
    free(fddt_clean);
    scene_free(&sc);
}

// ---- News 11:12: Quiet room & high-SNR room with realistic Voice Lock dips --

static int longest_drop_ms(
    const float * est, int n_est, const float * owner_ref, const float * noise_ref,
    int n_ref, int lag, float drop_db_thresh) {
    // Measures longest contiguous stretch (in ms) where owner is >= 10 dB over
    // noise AND joined output is more than `drop_db_thresh` dB under mic 0.
    const int hop = STEER_H;  // 32 ms blocks
    int cur_run = 0, max_run = 0;
    for (int a = 0; a + hop <= n_ref; a += hop) {
        if (a + lag < 0 || a + lag + hop > n_est) continue;
        double o2 = 0.0, n2 = 0.0, y2 = 0.0, dot = 0.0;
        for (int i = a; i < a + hop; ++i) {
            const double o = (double) owner_ref[i];
            const double n = (double) noise_ref[i];
            const double y = (double) est[i + lag];
            o2  += o * o;
            n2  += n * n;
            y2  += y * y;
            dot += y * o;
        }
        // Owner clearly speaking (>= 0.015 RMS) and >= 10 dB over noise
        if (sqrt(o2 / (double) hop) < 0.015) {
            cur_run = 0;
            continue;
        }
        if (o2 < 10.0 * (n2 + 1e-12)) {
            cur_run = 0;
            continue;
        }
        double g = dot / (o2 + 1e-18);
        if (g < 1e-6) g = 1e-6;
        const float db = (float) (20.0 * log10(g));
        if (db < -drop_db_thresh) {
            cur_run += 1;
            if (cur_run > max_run) max_run = cur_run;
        } else {
            cur_run = 0;
        }
    }
    return max_run * 32;
}

static void test_quiet_and_vl_hiccup_drops(void) {
    printf("\n=== News 11:12: Quiet room & room-noise with Voice Lock dips (no drop > 300ms) ===\n");
    // 1. Quiet room (SNR ~ +22 dB, no interferer) with realistic lagged VL marks + 2 s dip mid-take
    {
        scene_t sc;
        build_multi_scene(&sc, STEER_SR, 12.0f, 0.35f, 0.05f, 0, 0.0f, 0.08f, 1, 9101u);
        float * fddt = (float *) malloc((size_t) sc.n_fddt * 4u * sizeof(float));
        memcpy(fddt, sc.fddt, (size_t) sc.n_fddt * 4u * sizeof(float));
        // Simulate real Voice Lock dip during [2.5..4.5 s] and [7.5..9.0 s] (e.g. quiet/fast words)
        for (int s = 0; s < sc.n_fddt; ++s) {
            const float t = (float) s * 0.08f;
            if ((t >= 2.5f && t < 4.5f) || (t >= 7.5f && t < 9.0f)) {
                fddt[s * 4 + 0] = 0.08f;
                fddt[s * 4 + 1] = 0.08f;
                fddt[s * 4 + 3] = 1.0f;
            }
        }
        const int     cap     = sc.n + STEER_D + 2 * STEER_H;
        float *       out     = (float *) calloc((size_t) cap, sizeof(float));
        const float * ptrs[3] = { sc.ch[0], sc.ch[1], sc.ch[2] };
        ore_mics_live_config cfg = { 16000, 3, 0, 1000, 0, NULL };
        const int n_y = run_live_aim(&cfg, ptrs, sc.n, 256, fddt, sc.n_fddt, 0.50f, out, cap, NULL, 0, NULL, NULL, NULL);
        int         w_ms = -1;
        const float w300 = worst_300ms_owner_db(out, n_y, sc.owner_ch[0], sc.n, STEER_D, 0, sc.n, 0.015f, 1, &w_ms);
        const int   drop = longest_drop_ms(out, n_y, sc.owner_ch[0], sc.noise_ch[0], sc.n, STEER_D, 3.0f);
        printf("quiet+vl-dip: worst300=%+.2f dB @%dms, longest_drop(>3dB)=%d ms\n", w300, w_ms, drop);
        S_CHECK(drop == 0 && w300 > -2.5f, "quiet room had drop (%d ms, worst300=%+.2f dB)", drop, w300);
        free(out); free(fddt);
        scene_free(&sc);
    }

    // 2. Room noise added (owner >= 10 dB over diffuse noise) + realistic VL dip [2.5..5.0 s]
    {
        scene_t sc;
        build_multi_scene(&sc, STEER_SR, 12.0f, 0.40f, 0.05f, 0, 0.0f, 0.25f, 1, 9102u);
        float * fddt = (float *) malloc((size_t) sc.n_fddt * 4u * sizeof(float));
        memcpy(fddt, sc.fddt, (size_t) sc.n_fddt * 4u * sizeof(float));
        for (int s = 0; s < sc.n_fddt; ++s) {
            const float t = (float) s * 0.08f;
            if (t >= 2.5f && t < 5.0f) {
                fddt[s * 4 + 0] = 0.05f;
                fddt[s * 4 + 1] = 0.05f;
                fddt[s * 4 + 3] = 1.0f;
            }
        }
        const int     cap     = sc.n + STEER_D + 2 * STEER_H;
        float *       out     = (float *) calloc((size_t) cap, sizeof(float));
        const float * ptrs[3] = { sc.ch[0], sc.ch[1], sc.ch[2] };
        ore_mics_live_config cfg = { 16000, 3, 0, 1000, 0, NULL };
        const int n_y = run_live_aim(&cfg, ptrs, sc.n, 256, fddt, sc.n_fddt, 0.50f, out, cap, NULL, 0, NULL, NULL, NULL);
        int         w_ms = -1;
        const float w300 = worst_300ms_owner_db(out, n_y, sc.owner_ch[0], sc.n, STEER_D, 0, sc.n, 0.04f, 1, &w_ms);
        const int   drop = longest_drop_ms(out, n_y, sc.owner_ch[0], sc.noise_ch[0], sc.n, STEER_D, 3.0f);
        printf("room-noise+vl-dip: worst300=%+.2f dB @%dms, longest_drop(>3dB)=%d ms\n", w300, w_ms, drop);
        S_CHECK(drop <= 300 && w300 > -4.0f, "room-noise+vl-dip dropped too long (%d ms, worst300=%+.2f dB @%dms)", drop, w300, w_ms);
        free(out); free(fddt);
        scene_free(&sc);
    }

    // 3. News 11:26 Finding #1 & #2: Off-center owner before first marks (0..1.3s),
    //    then first 1s look (13 rows) returns ALL negative marks while owner speaks,
    //    followed by real marks from 2.2s onward. Must stay at ref with ZERO early drops!
    {
        scene_t sc;
        build_multi_scene(&sc, STEER_SR, 10.0f, 0.35f, 0.05f, 1, 0.85f, 0.35f, 1, 9103u);
        ore_mics_live * m   = open_live(STEER_SR);
        const int       cap = sc.n + STEER_D + 2 * STEER_H;
        float *         out = (float *) calloc((size_t) cap, sizeof(float));
        int             nout = 0, sent_1s = 0, next_st = 13;
        for (int i = 0; i < sc.n; i += STEER_H) {
            const int     k         = (sc.n - i < STEER_H) ? (sc.n - i) : STEER_H;
            const float * planes[3] = { sc.ch[0] + i, sc.ch[1] + i, sc.ch[2] + i };
            int           got       = 0;
            ore_mics_live_process_planar(m, planes, k, out + nout, cap - nout, &got, NULL, 0, NULL);
            nout += got;
            const int cur = i + k;
            // First 1.04 s look (13 rows) arrives at t = 1.30 s, ALL false negative ("not him")!
            if (!sent_1s && cur >= (int) (1.30f * STEER_SR)) {
                float neg[13 * 4];
                for (int r = 0; r < 13; ++r) {
                    neg[4 * r + 0] = 0.05f;
                    neg[4 * r + 1] = 0.05f;
                    neg[4 * r + 2] = 0.0f;
                    neg[4 * r + 3] = 1.0f;
                }
                ore_mics_live_push_fddt(m, 0, neg, 13);
                sent_1s = 1;
            }
            // Real marks begin arriving in batches from t = 2.3 s onward
            if (sent_1s && cur >= (int) (2.30f * STEER_SR)) {
                const int avail = (cur - (int) (0.30f * STEER_SR)) / 1280;
                if (avail - next_st >= 12) {
                    int cnt = avail - next_st;
                    if (next_st + cnt > sc.n_fddt) cnt = sc.n_fddt - next_st;
                    if (cnt > 0) {
                        ore_mics_live_push_fddt(m, next_st, sc.fddt + (size_t) next_st * 4u, cnt);
                        next_st += cnt;
                    }
                }
            }
        }
        int f16 = 0;
        ore_mics_live_flush(m, out + nout, cap - nout, &f16, NULL, 0, NULL);
        nout += f16;
        // During [0..2.3s], output must remain plain reference (zero blind/1s-neg drop!)
        double diff_early = 0.0;
        for (int i = 0; i < 2 * STEER_SR; ++i) {
            const double d = (double) out[i + STEER_D] - (double) sc.ch[0][i];
            diff_early += d * d;
        }
        const double rel_early = sqrt(diff_early / (2.0 * STEER_SR)) / (rms_win(sc.ch[0], 0, 2 * STEER_SR) + 1e-12);
        sec_metrics_t b_late, y_late;
        measure_window(sc.ch[0], sc.n, sc.owner_ch[0], sc.n, 4 * STEER_SR, 9 * STEER_SR, 0, STEER_SR, &b_late);
        measure_window(out, nout, sc.owner_ch[0], sc.n, 4 * STEER_SR, 9 * STEER_SR, STEER_D, STEER_SR, &y_late);
        printf("early-neg-1s: rel_diff(0..2s)=%.4f, late[4..9s] SIR=%+.2f dB SISDR=%+.2f dB\n",
               rel_early, y_late.sir_db - b_late.sir_db, y_late.sisdr_db - b_late.sisdr_db);
        S_CHECK(rel_early < 0.05, "early <2s all-neg look pushed audio away from ref (rel_diff=%.4f)", rel_early);
        S_CHECK(y_late.sir_db - b_late.sir_db >= 4.0f, "late gain degraded after early all-neg look (%+.2f dB)",
                y_late.sir_db - b_late.sir_db);
        ore_mics_live_close(m);
        free(out);
        scene_free(&sc);
    }
}

// ---- Item 5: Multi-room summary table + worst 300 ms owner level ------------

static void report_multiroom_table(void) {
    printf("\n=== Item 5: Multi-room table (SIR gain, SI-SDR gain, LSD, worst 300ms owner dB) ===\n");
    typedef struct {
        const char * name;
        float        rt60;
        float        spacing;
        int          n_interf;
        float        interf_gain;
        float        diffuse_gain;
        int          use_vl;
        uint64_t     seed;
    } room_case_t;

    const room_case_t cases[] = {
        { "RoomA d=5cm RT=0.35s 1src+diff VL",  0.35f, 0.050f, 1, 0.90f, 0.50f, 1, 1001u },
        { "RoomB d=2cm RT=0.30s 2src+diff VL",  0.30f, 0.020f, 2, 0.90f, 0.45f, 1, 1002u },
        { "RoomC d=10cm RT=0.55s 3src+diff VL", 0.55f, 0.100f, 3, 0.90f, 0.50f, 1, 1003u },
        { "RoomD d=5cm RT=0.35s 1src+diff Bld", 0.35f, 0.050f, 1, 0.90f, 0.50f, 0, 1004u },
        { "RoomE d=3cm RT=0.45s 2src+diff Bld", 0.45f, 0.030f, 2, 0.85f, 0.50f, 0, 1005u },
    };
    const int n_cases = (int) (sizeof(cases) / sizeof(cases[0]));
    printf("%-34s | Off SIR | Lv SIR(s3..10) | Lv SIR(s5..10) | Lv SISDR | Lv LSD | Worst300ms(owner)\n", "Room");
    double mean_sir = 0.0, mean_sir5 = 0.0, mean_sis = 0.0;
    for (int ci = 0; ci < n_cases; ++ci) {
        const room_case_t * rc = &cases[ci];
        scene_t sc;
        build_multi_scene(&sc, 16000, 10.0f, rc->rt60, rc->spacing,
                          rc->n_interf, rc->interf_gain, rc->diffuse_gain, 1, rc->seed);
        const int     cap     = sc.n + 4096;
        float *       y_off   = (float *) calloc((size_t) cap, sizeof(float));
        float *       y_live  = (float *) calloc((size_t) cap, sizeof(float));
        const float * ptrs[3] = { sc.ch[0], sc.ch[1], sc.ch[2] };
        const float * fddt    = rc->use_vl ? sc.fddt : NULL;
        const int     nf      = rc->use_vl ? sc.n_fddt : 0;

        ore_mics_offline_config ocfg = { 16000, 3, 0, 1, NULL };
        int n_off = 0;
        ore_mics_join_offline(&ocfg, ptrs, sc.n, fddt, nf, y_off, &n_off, NULL, NULL);

        ore_mics_live_config lcfg = { 16000, 3, 0, 1000, 0, NULL };
        const int n_live = run_live_aim(&lcfg, ptrs, sc.n, 256, fddt, nf, 0.08f,
                                        y_live, cap, NULL, 0, NULL, NULL, NULL);

        double s_off = 0, s_lv = 0, s_lv5 = 0, s_sis = 0, s_lsd = 0;
        for (int sec = 2; sec < 10; ++sec) {
            sec_metrics_t m0, mo, ml;
            measure_window(sc.ch[0], sc.n, sc.owner_ch[0], sc.n, sec * 16000, (sec + 1) * 16000, 0, 16000, &m0);
            measure_window(y_off, n_off, sc.owner_ch[0], sc.n, sec * 16000, (sec + 1) * 16000, 0, 16000, &mo);
            measure_window(y_live, n_live, sc.owner_ch[0], sc.n, sec * 16000, (sec + 1) * 16000, STEER_D, 16000, &ml);
            s_off += (mo.sir_db - m0.sir_db);
            s_lv  += (ml.sir_db - m0.sir_db);
            s_sis += (ml.sisdr_db - m0.sisdr_db);
            s_lsd += ml.dist_lsd_db;
            if (sec >= 4) s_lv5 += (ml.sir_db - m0.sir_db);
        }
        int         w_ms = -1;
        const float w300 = worst_300ms_owner_db(y_live, n_live, sc.owner_ch[0], sc.n, STEER_D,
                                                0, sc.n, 0.05f, 1, &w_ms);
        // Measure room-alone quieting during the owner pauses [4.45..4.85s] and [7.25..7.65s]
        double r_ref2 = 0.0, r_lv2 = 0.0, r_off2 = 0.0;
        const int pa[2] = { (int) (4.50f * 16000), (int) (7.30f * 16000) };
        const int pb[2] = { (int) (4.80f * 16000), (int) (7.60f * 16000) };
        for (int pi = 0; pi < 2; ++pi) {
            for (int i = pa[pi]; i < pb[pi]; ++i) {
                r_ref2 += (double) sc.ch[0][i] * (double) sc.ch[0][i];
                r_lv2  += (double) y_live[i + STEER_D] * (double) y_live[i + STEER_D];
                r_off2 += (double) y_off[i] * (double) y_off[i];
            }
        }
        const float room_lv_db  = (float) (10.0 * log10((r_lv2 + 1e-18) / (r_ref2 + 1e-18)));
        const float room_off_db = (float) (10.0 * log10((r_off2 + 1e-18) / (r_ref2 + 1e-18)));
        printf("%-34s | %+7.2f | %+14.2f | %+14.2f | %+8.2f | %6.2f | %+6.2f dB @%dms | rm=%+.1f/%+.1f\n",
               rc->name, s_off / 8.0, s_lv / 8.0, s_lv5 / 6.0, s_sis / 8.0, s_lsd / 8.0, w300, w_ms,
               room_lv_db, room_off_db);
        mean_sir  += s_lv / 8.0;
        mean_sir5 += s_lv5 / 6.0;
        mean_sis  += s_sis / 8.0;
        free(y_off);
        free(y_live);
        scene_free(&sc);
    }
    printf("%-34s |         | %+14.2f | %+14.2f | %+8.2f |\n",
           "5-Room Mean", mean_sir / n_cases, mean_sir5 / n_cases, mean_sis / n_cases);

    // Also measure the 48 kHz multi-source room (Test 7 of test_mics_live.c)
    {
        scene_t sc48;
        build_multi_scene(&sc48, 48000, 10.0f, 0.35f, 0.05f, 2, 0.90f, 0.45f, 1, 7001u);
        const int     n16     = sc48.n / 3;
        const int     cap16   = n16 + 4096;
        const int     cap48   = sc48.n + 12288;
        float *       l16     = (float *) calloc((size_t) cap16, sizeof(float));
        float *       l48     = (float *) calloc((size_t) cap48, sizeof(float));
        float *       o16     = (float *) calloc((size_t) cap16, sizeof(float));
        float *       o48     = (float *) calloc((size_t) cap48, sizeof(float));
        const float * ptrs[3] = { sc48.ch[0], sc48.ch[1], sc48.ch[2] };
        ore_mics_live_config lcfg = { 48000, 3, 1, 1000, 0, NULL };
        run_live_aim(&lcfg, ptrs, sc48.n, 512, sc48.fddt, sc48.n_fddt, 0.08f,
                     l16, cap16, l48, cap48, NULL, NULL, NULL);
        ore_mics_offline_config ocfg = { 48000, 3, 0, 1, NULL };
        int n_o16 = 0;
        ore_mics_join_offline(&ocfg, ptrs, sc48.n, sc48.fddt, sc48.n_fddt, o16, &n_o16, o48, NULL);
        const int lat48 = find_exact_lag(l48, cap48, sc48.owner_ch[0], sc48.n, 2 * 48000, 9 * 48000,
                                         STEER_D * 3, 128);
        double s_off = 0, s_lv = 0, s_lv5 = 0, s_sis = 0, s_lsd = 0;
        for (int sec = 2; sec < 10; ++sec) {
            sec_metrics_t m0, mo, ml;
            measure_window(sc48.ch[0], sc48.n, sc48.owner_ch[0], sc48.n, sec * 48000, (sec + 1) * 48000, 0, 48000, &m0);
            measure_window(o48, sc48.n, sc48.owner_ch[0], sc48.n, sec * 48000, (sec + 1) * 48000, 0, 48000, &mo);
            measure_window(l48, cap48, sc48.owner_ch[0], sc48.n, sec * 48000, (sec + 1) * 48000, lat48, 48000, &ml);
            s_off += (mo.sir_db - m0.sir_db);
            s_lv  += (ml.sir_db - m0.sir_db);
            s_sis += (ml.sisdr_db - m0.sisdr_db);
            s_lsd += ml.dist_lsd_db;
            if (sec >= 4) s_lv5 += (ml.sir_db - m0.sir_db);
        }
        // Compute worst 300ms owner level on 48k output (14400-sample windows, 2400 step)
        float worst48 = 999.0f;
        int   w48_ms  = -1;
        for (int a = 0; a + 14400 <= sc48.n; a += 2400) {
            if (a + lat48 < 0 || a + lat48 + 14400 > cap48) continue;
            double ref_sq = 0.0, dot = 0.0;
            for (int i = a; i < a + 14400; ++i) {
                const double r = (double) sc48.owner_ch[0][i];
                const double y = (double) l48[i + lat48];
                ref_sq += r * r;
                dot += y * r;
            }
            if (sqrt(ref_sq / 14400.0) < 0.02) continue;
            double gl = dot / (ref_sq + 1e-18);
            if (gl < 1e-6) gl = 1e-6;
            const float db = (float) (20.0 * log10(gl));
            if (db < worst48) { worst48 = db; w48_ms = (int) ((int64_t) a * 1000 / 48000); }
        }
        printf("%-34s | %+7.2f | %+14.2f | %+14.2f | %+8.2f | %6.2f | %+6.2f dB @%dms\n",
               "Room48k d=5cm RT=0.35s 2src+diff VL", s_off / 8.0, s_lv / 8.0, s_lv5 / 6.0, s_sis / 8.0, s_lsd / 8.0,
               worst48 > 900.0f ? 0.0f : worst48, w48_ms);
        free(l16); free(l48); free(o16); free(o48);
        scene_free(&sc48);
    }

    // Memory & latency budget check (< 5 MB, <= 96 ms)
    ore_mics_live * m16 = open_live(16000);
    ore_mics_live * m48 = open_live(48000);
    const size_t    b16 = ore_mics_live_memory_bytes(m16);
    const size_t    b48 = ore_mics_live_memory_bytes(m48);
    printf("Memory: 16k=%zu B (%.2f MB), 48k=%zu B (%.2f MB), lat=%d smp (%.1f ms)\n",
           b16, (double) b16 / (1024.0 * 1024.0), b48, (double) b48 / (1024.0 * 1024.0),
           ore_mics_live_latency_samples_16k(m16), (double) ore_mics_live_latency_samples_16k(m16) / 16.0);
    S_CHECK(b16 < 5u * 1024u * 1024u && b48 < 5u * 1024u * 1024u, "memory exceeded 5 MB (%zu / %zu)", b16, b48);
    ore_mics_live_close(m16);
    ore_mics_live_close(m48);
}

// ---- Block-size invariance under safety-net fallback ------------------------

static void test_block_invariance_with_fallback(void) {
    printf("\n=== Block-size invariance under head turn & safety-net fallback ===\n");
    enum { N = 9 * STEER_SR, CAP = N + STEER_D + 2 * STEER_H };
    float *  in     = (float *) calloc(3 * N, sizeof(float));
    float *  source = (float *) calloc(N + 4, sizeof(float));
    uint32_t seed   = 881;
    float    slow   = 0.0f;
    for (int i = 0; i < N; ++i) {
        const int target = i >= 4 * STEER_SR || (i / STEER_SR) % 2;
        slow             = 0.7f * slow + 0.3f * lcg_noise(&seed);
        source[i + 4]    = 0.009f * (1.0f + 0.9f * sinf(0.00185f * (float) i)) * slow;
        for (int c = 0; c < 3; ++c) {
            int d = target ? c * 2 : (2 - c) * 2;
            if (i >= 6 * STEER_SR) d = (2 - c) * 2;
            in[3 * i + c] = source[i + 4 - d] + 0.0001f * lcg_noise(&seed);
        }
    }
    const int sizes[] = { 17, 137, 512, 1000, N };
    float *   ref_out = (float *) calloc(CAP, sizeof(float));
    float *   cur_out = (float *) calloc(CAP, sizeof(float));
    int       ref_n   = 0;

    for (int si = 0; si < 5; ++si) {
        ore_mics_live * m   = open_live(STEER_SR);
        float *         dst = (si == 0) ? ref_out : cur_out;
        memset(dst, 0, CAP * sizeof(float));
        // Preload marks for 0..6s (deterministic independent of block size!)
        for (int step = 0; step < (6 * STEER_SR) / 1280; ++step) {
            const int   mid    = step * 1280 + 640;
            const int   target = mid >= 4 * STEER_SR || (mid / STEER_SR) % 2;
            const float row[4] = { target ? 0.95f : -0.25f, target ? 0.95f : -0.25f, 1.0f, 1.0f };
            ore_mics_live_push_fddt(m, step, row, 1);
        }
        int tot = 0;
        for (int p = 0; p < N; p += sizes[si]) {
            const int k   = (N - p < sizes[si]) ? (N - p) : sizes[si];
            int       got = 0;
            ore_mics_live_process_interleaved(m, in + 3 * p, k, dst + tot, CAP - tot, &got, NULL, 0, NULL);
            tot += got;
        }
        int f16 = 0;
        ore_mics_live_flush(m, dst + tot, CAP - tot, &f16, NULL, 0, NULL);
        tot += f16;
        if (si == 0) {
            ref_n = tot;
        } else {
            float maxd = 0.0f;
            for (int i = 0; i < ref_n && i < tot; ++i) {
                const float d = fabsf(cur_out[i] - ref_out[i]);
                if (d > maxd) maxd = d;
            }
            S_CHECK(tot == ref_n && maxd == 0.0f, "block=%d fallback diff=%g (len %d vs %d)", sizes[si], maxd, tot, ref_n);
        }
        ore_mics_live_close(m);
    }
    free(in); free(source); free(ref_out); free(cur_out);
}

// ---- News 11:40: Look-back re-filtering (12 s ring, zero seam, cost 5s & 12s)

static void test_lookback(void) {
    printf("\n=== News 11:40: Look-back re-filtering (first 3s <= 1 dB of later, zero seam, 5s & 12s cost) ===\n");
    scene_t sc;
    // Noise & interferer on from sample 0 for 13 s (exercises 12 s ring wrap too!)
    build_multi_scene(&sc, STEER_SR, 13.0f, 0.35f, 0.05f, 1, 0.90f, 0.50f, 1, 9401u);

    ore_mics_live * m_lb   = open_live(STEER_SR);
    ore_mics_live * m_twin = open_live(STEER_SR);
    const int       cap    = sc.n + STEER_D + 2 * STEER_H;
    float *         y_lb   = (float *) calloc((size_t) cap, sizeof(float));
    float *         y_twin = (float *) calloc((size_t) cap, sizeof(float));
    int             n_lb = 0, n_twin = 0, next_st = 0;

    // 1. Stream first 6.0 s identically into both sessions
    const int n6 = 6 * STEER_SR;
    for (int pos = 0; pos < n6; pos += 256) {
        const int     k    = (pos + 256 <= n6) ? 256 : (n6 - pos);
        const float * p[3] = { sc.ch[0] + pos, sc.ch[1] + pos, sc.ch[2] + pos };
        int           g1 = 0, g2 = 0;
        ore_mics_live_process_planar(m_lb, p, k, y_lb + n_lb, cap - n_lb, &g1, NULL, 0, NULL);
        ore_mics_live_process_planar(m_twin, p, k, y_twin + n_twin, cap - n_twin, &g2, NULL, 0, NULL);
        n_lb   += g1;
        n_twin += g2;
        const int avail = (pos + k - 1280) / 1280;
        if (avail > next_st) {
            int cnt = avail - next_st;
            if (next_st + cnt > sc.n_fddt) cnt = sc.n_fddt - next_st;
            if (cnt > 0) {
                ore_mics_live_push_fddt(m_lb, next_st, sc.fddt + (size_t) next_st * 4u, cnt);
                ore_mics_live_push_fddt(m_twin, next_st, sc.fddt + (size_t) next_st * 4u, cnt);
                next_st += cnt;
            }
        }
    }

    // 2. Call look-back on [0 .. 5 s) (measure 5 s CPU cost) and check first 3 s vs later [3..6 s)
    const int n5   = 5 * STEER_SR;
    const int n3   = 3 * STEER_SR;
    float *   lb5  = (float *) calloc((size_t) n5, sizeof(float));
    int       got5 = 0;
    const double t0_5s = now_cpu_ms();
    S_CHECK(ore_mics_live_lookback(m_lb, 0, n5, lb5, n5, &got5) == ORE_OK && got5 == n5,
            "lookback 5s failed (got=%d)", got5);
    const double ms_5s = now_cpu_ms() - t0_5s;

    // 3. Continue streaming [6..13 s) into both sessions and flush -> verify running stream untouched!
    for (int pos = n6; pos < sc.n; pos += 256) {
        const int     k    = (pos + 256 <= sc.n) ? 256 : (sc.n - pos);
        const float * p[3] = { sc.ch[0] + pos, sc.ch[1] + pos, sc.ch[2] + pos };
        int           g1 = 0, g2 = 0;
        ore_mics_live_process_planar(m_lb, p, k, y_lb + n_lb, cap - n_lb, &g1, NULL, 0, NULL);
        ore_mics_live_process_planar(m_twin, p, k, y_twin + n_twin, cap - n_twin, &g2, NULL, 0, NULL);
        n_lb   += g1;
        n_twin += g2;
        const int avail = (pos + k - 1280) / 1280;
        if (avail > next_st) {
            int cnt = avail - next_st;
            if (next_st + cnt > sc.n_fddt) cnt = sc.n_fddt - next_st;
            if (cnt > 0) {
                ore_mics_live_push_fddt(m_lb, next_st, sc.fddt + (size_t) next_st * 4u, cnt);
                ore_mics_live_push_fddt(m_twin, next_st, sc.fddt + (size_t) next_st * 4u, cnt);
                next_st += cnt;
            }
        }
    }
    int f1 = 0, f2 = 0;
    ore_mics_live_flush(m_lb, y_lb + n_lb, cap - n_lb, &f1, NULL, 0, NULL);
    ore_mics_live_flush(m_twin, y_twin + n_twin, cap - n_twin, &f2, NULL, 0, NULL);
    n_lb   += f1;
    n_twin += f2;

    float stream_diff = 0.0f;
    for (int i = 0; i < n_lb && i < n_twin; ++i) {
        const float d = fabsf(y_lb[i] - y_twin[i]);
        if (d > stream_diff) stream_diff = d;
    }
    S_CHECK(n_lb == n_twin && stream_diff == 0.0f, "lookback mutated running stream (diff=%g)", stream_diff);

    // Compare looked-back [0..3 s) SIR gain against live later [3..6 s) SIR gain!
    sec_metrics_t b_early, lv_early, lb_early, b_late, lv_late;
    measure_window(sc.ch[0], sc.n, sc.owner_ch[0], sc.n, 0, n3, 0, STEER_SR, &b_early);
    measure_window(y_lb, n_lb, sc.owner_ch[0], sc.n, 0, n3, STEER_D, STEER_SR, &lv_early);
    measure_window(lb5, got5, sc.owner_ch[0], sc.n, 0, n3, 0, STEER_SR, &lb_early);
    measure_window(sc.ch[0], sc.n, sc.owner_ch[0], sc.n, n3, n6, 0, STEER_SR, &b_late);
    measure_window(y_lb, n_lb, sc.owner_ch[0], sc.n, n3, n6, STEER_D, STEER_SR, &lv_late);
    const float g_lv_early = lv_early.sir_db - b_early.sir_db;
    const float g_lb_early = lb_early.sir_db - b_early.sir_db;
    const float g_lv_late  = lv_late.sir_db - b_late.sir_db;

    // Check splice seam at boundary b = 5.0 s (lb5[n5-1] meeting live[D + n5])!
    const float seam_jump = fabsf(y_lb[STEER_D + n5] - lb5[n5 - 1]);
    const float ref_jump  = max_sample_jump(sc.ch[0], n5 - 512, n5 + 512);
    // Also check exact alignment & level against live on [4.5..5.0 s) where weights were already close
    double diff_45 = 0.0;
    for (int i = 4 * STEER_SR + 8000; i < n5; ++i) {
        const double d = (double) lb5[i] - (double) y_lb[STEER_D + i];
        diff_45 += d * d;
    }
    const double rel_45 = sqrt(diff_45 / 8000.0) / (rms_win(y_lb + STEER_D, 4 * STEER_SR + 8000, n5) + 1e-12);

    // 4. Measure 12 s look-back cost after 13 s streamed, verify pinned [0, 48800) head
    //    works even after > 12 s (while expired middle [55000..56000) is rejected)
    const int n12   = 12 * STEER_SR;
    float *   lb12  = (float *) calloc((size_t) n12, sizeof(float));
    int       got12 = 0;
    // After 13 s, pinned first 3.1 s [0, 48800) MUST still succeed (long-take app path!)
    S_CHECK(ore_mics_live_lookback(m_lb, 0, 48800, lb12, n12, &got12) == ORE_OK && got12 == 48800,
            "lookback pinned head [0, 48800) after 13s failed (got=%d)", got12);
    // Ranges spanning beyond both pinned head (>50176) and before 12s ring (<16000) must fail
    S_CHECK(ore_mics_live_lookback(m_lb, 0, 60000, lb12, n12, &got12) == ORE_ERR_INVALID,
            "lookback spanning expired gap should fail");
    const double t0_12s = now_cpu_ms();
    S_CHECK(ore_mics_live_lookback(m_lb, sc.n - n12, sc.n, lb12, n12, &got12) == ORE_OK && got12 == n12,
            "lookback 12s failed (got=%d)", got12);
    const double ms_12s = now_cpu_ms() - t0_12s;

    printf("lookback: [0..3s] live=%+.2f -> lookback=%+.2f vs later[3..6s]=%+.2f dB (diff=%+.2f) | seam=%.4f (ref=%.4f) rel45=%.4f | cost 5s=%.2fms 12s=%.2fms | stream_diff=%g\n",
           g_lv_early, g_lb_early, g_lv_late, g_lb_early - g_lv_late, seam_jump, ref_jump, rel_45, ms_5s, ms_12s, stream_diff);
    S_CHECK(g_lb_early >= g_lv_late - 1.0f, "lookback first 3s (%+.2f) > 1 dB behind later (%+.2f)", g_lb_early, g_lv_late);
    S_CHECK(seam_jump <= ref_jump * 2.0f + 0.02f, "lookback seam click (%.4f vs %.4f)", seam_jump, ref_jump);

    // 5. Verify ore_mics_live_filter_planar (5 s & 12 s cost, exact match with lookback,
    //    bit-identical across live block sizes, quiet-safe, and channel-fault-safe!)
    {
        const float * ptrs[3] = { sc.ch[0], sc.ch[1], sc.ch[2] };
        float *       fp5     = (float *) calloc((size_t) n5, sizeof(float));
        float *       fp12    = (float *) calloc((size_t) n12, sizeof(float));
        int           got_fp5 = 0, got_fp12 = 0;

        const double t0_fp5 = now_cpu_ms();
        S_CHECK(ore_mics_live_filter_planar(m_lb, ptrs, n5, fp5, n5, &got_fp5) == ORE_OK && got_fp5 == n5,
                "filter_planar 5s failed (got=%d)", got_fp5);
        const double ms_fp5 = now_cpu_ms() - t0_fp5;

        const double t0_fp12 = now_cpu_ms();
        S_CHECK(ore_mics_live_filter_planar(m_lb, ptrs, n12, fp12, n12, &got_fp12) == ORE_OK && got_fp12 == n12,
                "filter_planar 12s failed (got=%d)", got_fp12);
        const double ms_fp12 = now_cpu_ms() - t0_fp12;

        sec_metrics_t fp_early;
        measure_window(fp5, got_fp5, sc.owner_ch[0], sc.n, 0, n3, 0, STEER_SR, &fp_early);
        const float g_fp_early = fp_early.sir_db - b_early.sir_db;
        printf("filter_planar: [0..3s]=%+.2f vs later[3..6s]=%+.2f dB | cost 5s=%.2fms 12s=%.2fms\n",
               g_fp_early, g_lv_late, ms_fp5, ms_fp12);
        S_CHECK(g_fp_early >= g_lv_late - 1.0f, "filter_planar first 3s (%+.2f) > 1 dB behind later (%+.2f)",
                g_fp_early, g_lv_late);

        // Bit-for-bit identical filter_planar output regardless of block size used to feed live stream!
        ore_mics_live * m_b1 = open_live(STEER_SR);
        ore_mics_live * m_b2 = open_live(STEER_SR);
        float *         d1   = (float *) calloc((size_t) (n6 + STEER_D + 2 * STEER_H), sizeof(float));
        float *         d2   = (float *) calloc((size_t) (n6 + STEER_D + 2 * STEER_H), sizeof(float));
        float *         f1o  = (float *) calloc((size_t) n5, sizeof(float));
        float *         f2o  = (float *) calloc((size_t) n5, sizeof(float));
        ore_mics_live_push_fddt(m_b1, 0, sc.fddt, (n6 / 1280));
        ore_mics_live_push_fddt(m_b2, 0, sc.fddt, (n6 / 1280));
        for (int p = 0; p < n6; p += 137) {
            const int     k    = (p + 137 <= n6) ? 137 : (n6 - p);
            const float * pp[3] = { sc.ch[0] + p, sc.ch[1] + p, sc.ch[2] + p };
            int g = 0;
            ore_mics_live_process_planar(m_b1, pp, k, d1, n6 + STEER_D, &g, NULL, 0, NULL);
        }
        for (int p = 0; p < n6; p += 1000) {
            const int     k    = (p + 1000 <= n6) ? 1000 : (n6 - p);
            const float * pp[3] = { sc.ch[0] + p, sc.ch[1] + p, sc.ch[2] + p };
            int g = 0;
            ore_mics_live_process_planar(m_b2, pp, k, d2, n6 + STEER_D, &g, NULL, 0, NULL);
        }
        int g1o = 0, g2o = 0;
        ore_mics_live_filter_planar(m_b1, ptrs, n5, f1o, n5, &g1o);
        ore_mics_live_filter_planar(m_b2, ptrs, n5, f2o, n5, &g2o);
        float max_bdiff = 0.0f;
        for (int i = 0; i < n5; ++i) {
            const float d = fabsf(f1o[i] - f2o[i]);
            if (d > max_bdiff) max_bdiff = d;
        }
        S_CHECK(g1o == n5 && g2o == n5 && max_bdiff == 0.0f,
                "filter_planar not bit-identical across block sizes (diff=%g)", max_bdiff);
        ore_mics_live_close(m_b1); ore_mics_live_close(m_b2);
        free(d1); free(d2); free(f1o); free(f2o);
        free(fp5); free(fp12);
    }

    // 6. Channel-fault safety in lookback & filter_planar:
    //    ch 1 dead during [1.0..2.0 s) and clipped (+1.0) during [2.5..3.0 s), healthy at [3.0..6.0 s).
    //    At t = 6.0 s (when live weights use all 3 mics), lookback & filter_planar MUST NOT bring
    //    dead or clipped ch 1 into those faulty hops!
    {
        scene_t scf;
        build_multi_scene(&scf, STEER_SR, 6.0f, 0.35f, 0.05f, 1, 0.85f, 0.45f, 1, 9402u);
        for (int i = 1 * STEER_SR; i < 2 * STEER_SR; ++i) scf.ch[1][i] = 0.0f;
        for (int i = 5 * STEER_SR / 2; i < 3 * STEER_SR; ++i) scf.ch[1][i] = (i & 1) ? 1.0f : -1.0f;

        ore_mics_live * mf   = open_live(STEER_SR);
        const int       capf = scf.n + STEER_D + 2 * STEER_H;
        float *         yf   = (float *) calloc((size_t) capf, sizeof(float));
        float *         lbf  = (float *) calloc((size_t) scf.n, sizeof(float));
        float *         fpf  = (float *) calloc((size_t) scf.n, sizeof(float));
        int             nf   = 0, nst = 0;
        for (int p = 0; p < scf.n; p += 256) {
            const int     k     = (p + 256 <= scf.n) ? 256 : (scf.n - p);
            const float * pp[3] = { scf.ch[0] + p, scf.ch[1] + p, scf.ch[2] + p };
            int g = 0;
            ore_mics_live_process_planar(mf, pp, k, yf + nf, capf - nf, &g, NULL, 0, NULL);
            nf += g;
            const int avail = (p + k - 1280) / 1280;
            if (avail > nst) {
                int cnt = avail - nst;
                if (nst + cnt > scf.n_fddt) cnt = scf.n_fddt - nst;
                if (cnt > 0) {
                    ore_mics_live_push_fddt(mf, nst, scf.fddt + (size_t) nst * 4u, cnt);
                    nst += cnt;
                }
            }
        }
        int glbf = 0, gfpf = 0;
        const float * ptrsf[3] = { scf.ch[0], scf.ch[1], scf.ch[2] };
        S_CHECK(ore_mics_live_lookback(mf, 0, scf.n, lbf, scf.n, &glbf) == ORE_OK && glbf == scf.n,
                "fault lookback failed");
        S_CHECK(ore_mics_live_filter_planar(mf, ptrsf, scf.n, fpf, scf.n, &gfpf) == ORE_OK && gfpf == scf.n,
                "fault filter_planar failed");

        // During [1.2..1.8 s) (ch 1 dead) and [2.6..2.9 s) (ch 1 clipped at +/-1.0),
        // both lookback & filter_planar must stay close to ref ch 0 with zero clip leakage!
        double dl_dead = 0.0, df_dead = 0.0, dl_clip = 0.0, df_clip = 0.0, ref_d = 0.0, ref_c = 0.0;
        float  max_clip_lb = 0.0f, max_clip_fp = 0.0f, max_ref_c = 0.0f;
        for (int i = (int) (1.2f * STEER_SR); i < (int) (1.8f * STEER_SR); ++i) {
            const double r = (double) scf.ch[0][i];
            ref_d   += r * r;
            dl_dead += ((double) lbf[i] - r) * ((double) lbf[i] - r);
            df_dead += ((double) fpf[i] - r) * ((double) fpf[i] - r);
        }
        for (int i = (int) (2.6f * STEER_SR); i < (int) (2.9f * STEER_SR); ++i) {
            const double r = (double) scf.ch[0][i];
            ref_c   += r * r;
            dl_clip += ((double) lbf[i] - r) * ((double) lbf[i] - r);
            df_clip += ((double) fpf[i] - r) * ((double) fpf[i] - r);
            if (fabsf(lbf[i]) > max_clip_lb) max_clip_lb = fabsf(lbf[i]);
            if (fabsf(fpf[i]) > max_clip_fp) max_clip_fp = fabsf(fpf[i]);
            if (fabsf(scf.ch[0][i]) > max_ref_c) max_ref_c = fabsf(scf.ch[0][i]);
        }
        const double rd_lb = sqrt(dl_dead / (ref_d + 1e-18));
        const double rd_fp = sqrt(df_dead / (ref_d + 1e-18));
        const double rc_lb = sqrt(dl_clip / (ref_c + 1e-18));
        const double rc_fp = sqrt(df_clip / (ref_c + 1e-18));
        printf("lookback fault safety: dead rel=(lb=%.4f fp=%.4f) | clip rel=(lb=%.4f fp=%.4f) peak=(lb=%.3f fp=%.3f ref=%.3f)\n",
               rd_lb, rd_fp, rc_lb, rc_fp, max_clip_lb, max_clip_fp, max_ref_c);
        S_CHECK(rd_lb < 0.02 && rd_fp < 0.02, "lookback brought in dead ch1 (lb=%.4f fp=%.4f)", rd_lb, rd_fp);
        S_CHECK(rc_lb < 0.02 && rc_fp < 0.02, "lookback brought in clipped ch1 (lb=%.4f fp=%.4f)", rc_lb, rc_fp);
        ore_mics_live_close(mf);
        free(yf); free(lbf); free(fpf);
        scene_free(&scf);
    }

    // 7. Verify raw MacBook quiet level (-54 dBFS) precision in block-floating-point int16 ring!
    {
        ore_mics_live * mq = open_live(STEER_SR);
        const int nq = 2 * STEER_SR;
        float * qin  = (float *) calloc((size_t) (3 * nq), sizeof(float));
        float * qout = (float *) calloc((size_t) (nq + STEER_D + 2 * STEER_H), sizeof(float));
        float * qlb  = (float *) calloc((size_t) nq, sizeof(float));
        for (int i = 0; i < nq; ++i) {
            const float v = 0.002f * sinf(0.19634954f * (float) i);
            qin[3 * i + 0] = qin[3 * i + 1] = qin[3 * i + 2] = v;
        }
        int gq = 0, fq = 0, gotq = 0;
        ore_mics_live_process_interleaved(mq, qin, nq, qout, nq + STEER_D + 2 * STEER_H, &gq, NULL, 0, NULL);
        ore_mics_live_flush(mq, qout + gq, nq + STEER_D + 2 * STEER_H - gq, &fq, NULL, 0, NULL);
        S_CHECK(ore_mics_live_lookback(mq, 0, nq, qlb, nq, &gotq) == ORE_OK && gotq == nq, "quiet lookback failed");
        double s2 = 0.0, e2 = 0.0;
        for (int i = 2048; i < nq - 2048; ++i) {
            const double r = (double) qout[STEER_D + i];
            const double d = (double) qlb[i] - r;
            s2 += r * r;
            e2 += d * d;
        }
        const double snr_db = 10.0 * log10((s2 + 1e-18) / (e2 + 1e-18));
        printf("lookback quiet(-54dBFS) fidelity: SNR=%.1f dB\n", snr_db);
        S_CHECK(snr_db > 65.0, "quiet lookback SNR too low (%.1f dB)", snr_db);
        ore_mics_live_close(mq);
        free(qin); free(qout); free(qlb);
    }

    // 8. 48 kHz post-flush lookback [0, all): refused before flush (7-sample FIR delay),
    //    succeeds after flush and matches later filter within 1 dB! (Track E 12:51 requirement)
    {
        scene_t sc48;
        build_multi_scene(&sc48, 48000, 6.0f, 0.35f, 0.05f, 1, 0.90f, 0.50f, 1, 9403u);
        const int n16_all = sc48.n / 3;
        const int cap16   = n16_all + STEER_D + 2 * STEER_H;
        float *   y48_16  = (float *) calloc((size_t) cap16, sizeof(float));
        float *   lb48    = (float *) calloc((size_t) n16_all, sizeof(float));
        ore_mics_live_config cfg48 = { 48000, 3, 0, 1000, 0, NULL };
        ore_mics_live * m48 = ore_mics_live_open(&cfg48);
        int w16 = 0, next48 = 0;
        for (int p = 0; p < sc48.n; p += 512) {
            const int     k     = (p + 512 <= sc48.n) ? 512 : (sc48.n - p);
            const float * pp[3] = { sc48.ch[0] + p, sc48.ch[1] + p, sc48.ch[2] + p };
            int g = 0;
            ore_mics_live_process_planar(m48, pp, k, y48_16 + w16, cap16 - w16, &g, NULL, 0, NULL);
            w16 += g;
            const int avail = ((p + k) / 3 - 1280) / 1280;
            if (avail > next48) {
                int cnt = avail - next48;
                if (next48 + cnt > sc48.n_fddt) cnt = sc48.n_fddt - next48;
                if (cnt > 0) {
                    ore_mics_live_push_fddt(m48, next48, sc48.fddt + (size_t) next48 * 4u, cnt);
                    next48 += cnt;
                }
            }
        }
        int got48 = 0;
        // Before flush, 7-sample FIR delay means [0, n16_all) is not yet fully drained
        S_CHECK(ore_mics_live_lookback(m48, 0, n16_all, lb48, n16_all, &got48) == ORE_ERR_INVALID,
                "48k lookback [0, all) should return ORE_ERR_INVALID before flush");
        int f16 = 0;
        ore_mics_live_flush(m48, y48_16 + w16, cap16 - w16, &f16, NULL, 0, NULL);
        w16 += f16;
        // After flush, [0, n16_all) MUST succeed and deliver full gain across [0..3 s)
        S_CHECK(ore_mics_live_lookback(m48, 0, n16_all, lb48, n16_all, &got48) == ORE_OK && got48 == n16_all,
                "48k lookback [0, all) failed after flush (got=%d vs %d)", got48, n16_all);
        // Check exact 16 kHz decimated owner alignment & gain on [0..3 s) vs live [3..6 s)
        float * own16 = (float *) calloc((size_t) n16_all, sizeof(float));
        float * ch016 = (float *) calloc((size_t) n16_all, sizeof(float));
        for (int i = 0; i < n16_all; ++i) {
            own16[i] = sc48.owner_ch[0][i * 3];
            ch016[i] = sc48.ch[0][i * 3];
        }
        sec_metrics_t b48_e, lb48_e, b48_l, lv48_l;
        measure_window(ch016, n16_all, own16, n16_all, 0, 3 * STEER_SR, 0, STEER_SR, &b48_e);
        measure_window(lb48, got48, own16, n16_all, 0, 3 * STEER_SR, 0, STEER_SR, &lb48_e);
        measure_window(ch016, n16_all, own16, n16_all, 3 * STEER_SR, 6 * STEER_SR, 0, STEER_SR, &b48_l);
        measure_window(y48_16, w16, own16, n16_all, 3 * STEER_SR, 6 * STEER_SR, STEER_D, STEER_SR, &lv48_l);
        const float g48_lb = lb48_e.sir_db - b48_e.sir_db;
        const float g48_lv = lv48_l.sir_db - b48_l.sir_db;
        printf("lookback 48k post-flush [0..%d]: [0..3s]=%+.2f vs later[3..6s]=%+.2f dB\n", n16_all, g48_lb, g48_lv);
        S_CHECK(g48_lb >= g48_lv - 1.0f, "48k post-flush lookback [0..3s] (%+.2f) > 1 dB behind later (%+.2f)", g48_lb, g48_lv);
        ore_mics_live_close(m48);
        free(y48_16); free(lb48); free(own16); free(ch016);
        scene_free(&sc48);
    }

    ore_mics_live_close(m_lb);
    ore_mics_live_close(m_twin);
    free(y_lb); free(y_twin); free(lb5); free(lb12);
    scene_free(&sc);
}

// ---- News 13:00: Single-microphone case knock (ch 1 & ch 2, live & look-back)

static void test_single_mic_knock(void) {
    printf("\n=== News 13:00: Single-mic knock on ch 1 & ch 2 (live, lookback, filter_planar <= +3 dB, unlearned) ===\n");
    for (int knock_ch = 1; knock_ch <= 2; ++knock_ch) {
        scene_t sc;
        // 8 s room with owner + interferer + diffuse noise so beamformer is strongly active!
        build_multi_scene(&sc, STEER_SR, 8.0f, 0.35f, 0.05f, 1, 0.90f, 0.50f, 1, (uint64_t) (9500u + knock_ch));

        // Inject two realistic single-mic case knocks matching real MacBook captures:
        // (1) Early quiet-pause knock at t = 1.60..2.00 s: ch0 & other mic quiet (-54 dBFS),
        //     knocked mic jumps to -28 dBFS (peak ~0.69) with low + mid + broadband thump!
        // (2) Mid-take knock after beamformer is active at t = 4.45..4.85 s (owner pause):
        //     ch0 & other mic at room floor, knocked mic jumps to peak ~0.65 (+25 dB over ch0).
        const int ka[2] = { (int) (1.60f * STEER_SR), (int) (4.45f * STEER_SR) };
        const int kb[2] = { (int) (2.00f * STEER_SR), (int) (4.85f * STEER_SR) };
        uint32_t  kseed = (uint32_t) (4200 + knock_ch * 17);
        for (int ki = 0; ki < 2; ++ki) {
            if (ki == 0) {
                // Quiet pause on all 3 channels (-54 dBFS floor, peak ~0.008) before adding knock
                for (int i = ka[ki]; i < kb[ki]; ++i) {
                    const float n0 = 0.0020f * lcg_noise(&kseed);
                    sc.ch[0][i]    = n0;
                    sc.ch[1][i]    = 0.0016f * lcg_noise(&kseed);
                    sc.ch[2][i]    = 0.0018f * lcg_noise(&kseed);
                }
            }
            const int len = kb[ki] - ka[ki];
            for (int j = 0; j < len; ++j) {
                const float u    = (float) j / (float) len;
                const float env  = (u < 0.08f) ? (u / 0.08f) : expf(-4.5f * (u - 0.08f));
                const float low  = sinf(2.0f * (float) M_PI * 65.0f * (float) j / (float) STEER_SR);
                const float mid  = sinf(2.0f * (float) M_PI * 190.0f * (float) j / (float) STEER_SR);
                const float hi   = lcg_noise(&kseed);
                const float imp  = (j >= 200 && j < 260) ? (0.68f * sinf((float) M_PI * (float) (j - 200) / 60.0f)) : 0.0f;
                const float bump = env * (0.14f * low + 0.11f * mid + 0.09f * hi) + imp;
                sc.ch[knock_ch][ka[ki] + j] += bump;
            }
        }

        const int     cap     = sc.n + STEER_D + 2 * STEER_H;
        float *       y_live  = (float *) calloc((size_t) cap, sizeof(float));
        float *       y_lb    = (float *) calloc((size_t) sc.n, sizeof(float));
        float *       y_fp    = (float *) calloc((size_t) sc.n, sizeof(float));
        ore_mics_live * m     = open_live(STEER_SR);
        int           nout    = 0, next_st = 0;

        for (int p = 0; p < sc.n; p += 256) {
            const int     k     = (p + 256 <= sc.n) ? 256 : (sc.n - p);
            const float * pp[3] = { sc.ch[0] + p, sc.ch[1] + p, sc.ch[2] + p };
            int g = 0;
            ore_mics_live_process_planar(m, pp, k, y_live + nout, cap - nout, &g, NULL, 0, NULL);
            nout += g;
            const int avail = (p + k - 1280) / 1280;
            if (avail > next_st) {
                int cnt = avail - next_st;
                if (next_st + cnt > sc.n_fddt) cnt = sc.n_fddt - next_st;
                if (cnt > 0) {
                    ore_mics_live_push_fddt(m, next_st, sc.fddt + (size_t) next_st * 4u, cnt);
                    next_st += cnt;
                }
            }
        }
        int f16 = 0;
        ore_mics_live_flush(m, y_live + nout, cap - nout, &f16, NULL, 0, NULL);
        nout += f16;

        int got_lb = 0, got_fp = 0;
        const float * ptrs[3] = { sc.ch[0], sc.ch[1], sc.ch[2] };
        S_CHECK(ore_mics_live_lookback(m, 0, sc.n, y_lb, sc.n, &got_lb) == ORE_OK && got_lb == sc.n,
                "knock ch%d lookback failed", knock_ch);
        S_CHECK(ore_mics_live_filter_planar(m, ptrs, sc.n, y_fp, sc.n, &got_fp) == ORE_OK && got_fp == sc.n,
                "knock ch%d filter_planar failed", knock_ch);

        // Check max hop excess (dB over mic 0) during BOTH knock intervals AND across the whole take!
        float max_live_db = -99.0f, max_lb_db = -99.0f, max_fp_db = -99.0f;
        float k_live_db = -99.0f, k_lb_db = -99.0f, k_fp_db = -99.0f;
        for (int h = 0; h + STEER_H <= sc.n; h += STEER_H) {
            const double r0 = rms_win(sc.ch[0], h, h + STEER_H);
            if (r0 < 1e-4) continue;
            const float dlv = (float) (20.0 * log10((rms_win(y_live + STEER_D, h, h + STEER_H) + 1e-12) / r0));
            const float dlb = (float) (20.0 * log10((rms_win(y_lb, h, h + STEER_H) + 1e-12) / r0));
            const float dfp = (float) (20.0 * log10((rms_win(y_fp, h, h + STEER_H) + 1e-12) / r0));
            if (dlv > max_live_db) max_live_db = dlv;
            if (dlb > max_lb_db) max_lb_db = dlb;
            if (dfp > max_fp_db) max_fp_db = dfp;
            const int in_knock = ((h + STEER_H > ka[0] && h < kb[0]) || (h + STEER_H > ka[1] && h < kb[1]));
            if (in_knock) {
                if (dlv > k_live_db) k_live_db = dlv;
                if (dlb > k_lb_db) k_lb_db = dlb;
                if (dfp > k_fp_db) k_fp_db = dfp;
            }
        }

        // Verify knock hops were NOT learned from: post-knock [5..8 s) SIR gain must stay strong!
        sec_metrics_t b_post, lv_post, lb_post;
        measure_window(sc.ch[0], sc.n, sc.owner_ch[0], sc.n, 5 * STEER_SR, 8 * STEER_SR, 0, STEER_SR, &b_post);
        measure_window(y_live, nout, sc.owner_ch[0], sc.n, 5 * STEER_SR, 8 * STEER_SR, STEER_D, STEER_SR, &lv_post);
        measure_window(y_lb, got_lb, sc.owner_ch[0], sc.n, 5 * STEER_SR, 8 * STEER_SR, 0, STEER_SR, &lb_post);
        const float g_post_lv = lv_post.sir_db - b_post.sir_db;
        const float g_post_lb = lb_post.sir_db - b_post.sir_db;

        printf("knock ch%d: knock_max_over_mic0=(lv=%+.2f lb=%+.2f fp=%+.2f) dB | take_max=(lv=%+.2f lb=%+.2f fp=%+.2f) dB | post_SIR=(lv=%+.2f lb=%+.2f) dB\n",
               knock_ch, k_live_db, k_lb_db, k_fp_db, max_live_db, max_lb_db, max_fp_db, g_post_lv, g_post_lb);

        S_CHECK(k_live_db <= 3.0f && k_lb_db <= 3.0f && k_fp_db <= 3.0f,
                "knock ch%d exceeded +3 dB over mic 0 (lv=%+.2f lb=%+.2f fp=%+.2f)",
                knock_ch, k_live_db, k_lb_db, k_fp_db);
        S_CHECK(max_live_db <= 3.0f && max_lb_db <= 3.0f && max_fp_db <= 3.0f,
                "knock ch%d take hop exceeded +3 dB over mic 0 (lv=%+.2f lb=%+.2f fp=%+.2f)",
                knock_ch, max_live_db, max_lb_db, max_fp_db);
        S_CHECK(g_post_lv >= 4.0f && g_post_lb >= 4.0f,
                "knock ch%d corrupted learned aim (post SIR lv=%+.2f lb=%+.2f)", knock_ch, g_post_lv, g_post_lb);

        ore_mics_live_close(m);
        free(y_live); free(y_lb); free(y_fp);
        scene_free(&sc);
    }
}

// ---- News 13:40: App Swift tests mirror (2 equal speakers + 0.4s digital silence pause)

static void test_app_swift_scenarios(void) {
    printf("\n=== News 13:40: Two equal speakers (0.5s lag) & 0.4s digital-silence pause ===\n");
    const int n  = 6 * STEER_SR;
    float * own  = (float *) calloc((size_t) n, sizeof(float));
    float * str  = (float *) calloc((size_t) n, sizeof(float));
    float * ch[3];
    for (int c = 0; c < 3; ++c) ch[c] = (float *) calloc((size_t) n, sizeof(float));

    uint64_t rng = 0x123456789abcdef0ULL;
    double   own_ph = 0.0, str_ph = 0.0;
    float    own_lp = 0.0f, str_lp = 0.0f;
    for (int i = 0; i < n; ++i) {
        const double t = (double) i / (double) STEER_SR;
        if ((t >= 0.8 && t < 2.8) || (t >= 3.8 && t < 5.6)) {
            const double f0 = 128.0 * (1.0 + 0.14 * sin(2.0 * M_PI * 1.4 * t));
            own_ph += f0 / (double) STEER_SR;
            if (own_ph >= 1.0) own_ph -= 1.0;
            rng = rng * 6364136223846793005ULL + 1442695040888963407ULL;
            const float u   = (float) ((double) (rng >> 33) / (double) (1ULL << 31)) - 1.0f;
            const float exc = (own_ph < 0.08 ? 1.0f : -0.087f) + 0.30f * u;
            own_lp          = 0.55f * own_lp + 0.45f * exc;
            const float env = (float) (0.45 + 0.55 * (0.5 - 0.5 * cos(2.0 * M_PI * 3.5 * t)));
            own[i]          = 0.14f * env * own_lp;
        }
        if ((t >= 0.1 && t < 2.4) || (t >= 3.0 && t < 5.2)) {
            const double f0 = 205.0 * (1.0 + 0.12 * sin(2.0 * M_PI * 1.9 * t));
            str_ph += f0 / (double) STEER_SR;
            if (str_ph >= 1.0) str_ph -= 1.0;
            rng = rng * 6364136223846793005ULL + 1442695040888963407ULL;
            const float u   = (float) ((double) (rng >> 33) / (double) (1ULL << 31)) - 1.0f;
            const float exc = (str_ph < 0.08 ? 1.0f : -0.087f) + 0.30f * u;
            str_lp          = 0.50f * str_lp + 0.50f * exc;
            const float env = (float) (0.45 + 0.55 * (0.5 - 0.5 * cos(2.0 * M_PI * 4.2 * t)));
            str[i]          = 0.14f * env * str_lp;
        }
    }
    const double step_d = 0.000175 * (double) STEER_SR;
    for (int i = 0; i < n; ++i) {
        for (int c = 0; c < 3; ++c) {
            const double pos = (double) i - (double) c * step_d;
            const int    i0  = (int) floor(pos);
            const float  fr  = (float) (pos - (double) i0);
            const float  s0  = (i0 >= 0 && i0 < n) ? str[i0] : 0.0f;
            const float  s1  = (i0 + 1 >= 0 && i0 + 1 < n) ? str[i0 + 1] : 0.0f;
            rng = rng * 6364136223846793005ULL + 1442695040888963407ULL;
            const float u = (float) ((double) (rng >> 33) / (double) (1ULL << 31)) - 1.0f;
            ch[c][i]      = own[i] + (s0 + fr * (s1 - s0)) + 0.004f * u;
        }
    }
    const int steps = n / 1280 + 1;
    float *   fddt  = (float *) calloc((size_t) steps * 4u, sizeof(float));
    for (int s = 0; s < steps; ++s) {
        const int a = s * 1280;
        const int b = (a + 1280 <= n) ? (a + 1280) : n;
        const double orms = rms_win(own, a, b);
        const double srms = rms_win(str, a, b);
        const int voiced  = (orms > 0.01 || srms > 0.01) ? 1 : 0;
        const float sim   = voiced ? (float) (0.12 + 0.65 * orms / (orms + srms + 1e-6)) : 0.0f;
        fddt[s * 4 + 0] = sim;
        fddt[s * 4 + 1] = sim * 0.95f;
        fddt[s * 4 + 3] = voiced ? 1.0f : 0.0f;
    }

    // (A) Two equal speakers with 0.5 s lagged marks: running >= 0 dB, look-back >= +3.0 dB
    {
        ore_mics_live * m   = open_live(STEER_SR);
        const int       cap = n + STEER_D + 2 * STEER_H;
        float *         out = (float *) calloc((size_t) cap, sizeof(float));
        float *         lb  = (float *) calloc((size_t) n, sizeof(float));
        int             tot = 0, next_st = 0;
        for (int pos = 0; pos < n; pos += 8000) {
            const int     len   = (pos + 8000 <= n) ? 8000 : (n - pos);
            const float * pp[3] = { ch[0] + pos, ch[1] + pos, ch[2] + pos };
            int got = 0;
            ore_mics_live_process_planar(m, pp, len, out + tot, cap - tot, &got, NULL, 0, NULL);
            tot += got;
            const int avail = (pos + len - 8000) / 1280;
            if (avail > next_st) {
                int cnt = avail - next_st;
                if (next_st + cnt > steps) cnt = steps - next_st;
                if (cnt > 0) {
                    ore_mics_live_push_fddt(m, next_st, fddt + (size_t) next_st * 4u, cnt);
                    next_st += cnt;
                }
            }
        }
        int f16 = 0, glb = 0;
        ore_mics_live_flush(m, out + tot, cap - tot, &f16, NULL, 0, NULL);
        tot += f16;
        ore_mics_live_lookback(m, 0, n, lb, n, &glb);

        sec_metrics_t b0, lv, lbm;
        measure_window(ch[0], n, own, n, 40000, 90000, 0, STEER_SR, &b0);
        measure_window(out, tot, own, n, 40000, 90000, STEER_D, STEER_SR, &lv);
        measure_window(lb, glb, own, n, 40000, 90000, 0, STEER_SR, &lbm);
        const float g_run = lv.sisdr_db - b0.sisdr_db;
        const float g_lb  = lbm.sisdr_db - b0.sisdr_db;
        printf("two-equal-speakers (0.5s lag): running=%+.2f dB, lookback=%+.2f dB\n", g_run, g_lb);
        S_CHECK(g_run >= 0.0f && g_lb >= 3.0f, "two-equal-speakers gain too low (run=%+.2f lb=%+.2f)", g_run, g_lb);
        ore_mics_live_close(m);
        free(out); free(lb);
    }

    // (B) 0.4 s exact digital silence pause in blind mode: <= 1.0 dB loss after pause, no dead mic
    {
        const int pause = 48000, seam = 6400, np = n + seam;
        float * pch[3];
        for (int c = 0; c < 3; ++c) {
            pch[c] = (float *) calloc((size_t) np, sizeof(float));
            memcpy(pch[c], ch[c], (size_t) pause * sizeof(float));
            memcpy(pch[c] + pause + seam, ch[c] + pause, (size_t) (n - pause) * sizeof(float));
        }
        const int cap1 = n + STEER_D + 2 * STEER_H;
        const int cap2 = np + STEER_D + 2 * STEER_H;
        float *   y1   = (float *) calloc((size_t) cap1, sizeof(float));
        float *   y2   = (float *) calloc((size_t) cap2, sizeof(float));
        ore_mics_live * m1 = open_live(STEER_SR);
        ore_mics_live * m2 = open_live(STEER_SR);
        int t1 = 0, t2 = 0, f1 = 0, f2 = 0;
        for (int p = 0; p < n; p += 512) {
            const int     k     = (p + 512 <= n) ? 512 : (n - p);
            const float * pp[3] = { ch[0] + p, ch[1] + p, ch[2] + p };
            int g = 0;
            ore_mics_live_process_planar(m1, pp, k, y1 + t1, cap1 - t1, &g, NULL, 0, NULL);
            t1 += g;
        }
        ore_mics_live_flush(m1, y1 + t1, cap1 - t1, &f1, NULL, 0, NULL);
        t1 += f1;
        for (int p = 0; p < np; p += 512) {
            const int     k     = (p + 512 <= np) ? 512 : (np - p);
            const float * pp[3] = { pch[0] + p, pch[1] + p, pch[2] + p };
            int g = 0;
            ore_mics_live_process_planar(m2, pp, k, y2 + t2, cap2 - t2, &g, NULL, 0, NULL);
            t2 += g;
        }
        ore_mics_live_flush(m2, y2 + t2, cap2 - t2, &f2, NULL, 0, NULL);
        t2 += f2;
        ore_mics_live_stats st2 = { 0 };
        ore_mics_live_get_stats(m2, &st2);
        // Splice out the 0.4 s silence seam to compare [64000..88000] directly
        float * cut = (float *) calloc((size_t) n, sizeof(float));
        memcpy(cut, y2 + STEER_D, (size_t) pause * sizeof(float));
        memcpy(cut + pause, y2 + STEER_D + pause + seam, (size_t) (n - pause) * sizeof(float));
        sec_metrics_t m_wo, m_wi;
        measure_window(y1, t1, own, n, 64000, 88000, STEER_D, STEER_SR, &m_wo);
        measure_window(cut, n, own, n, 64000, 88000, 0, STEER_SR, &m_wi);
        printf("digital-silence-pause (0.4s): without=%+.2f dB, with=%+.2f dB (diff=%+.2f dB), dead=%d%d%d\n",
               m_wo.sisdr_db, m_wi.sisdr_db, m_wi.sisdr_db - m_wo.sisdr_db,
               st2.channel_dead[0], st2.channel_dead[1], st2.channel_dead[2]);
        S_CHECK(m_wi.sisdr_db >= m_wo.sisdr_db - 1.0f && !st2.channel_dead[0] && !st2.channel_dead[1] && !st2.channel_dead[2],
                "0.4s digital-silence pause spoiled post-pause join (with=%+.2f vs without=%+.2f dead=%d%d%d)",
                m_wi.sisdr_db, m_wo.sisdr_db, st2.channel_dead[0], st2.channel_dead[1], st2.channel_dead[2]);
        ore_mics_live_close(m1); ore_mics_live_close(m2);
        for (int c = 0; c < 3; ++c) free(pch[c]);
        free(y1); free(y2); free(cut);
    }

    for (int c = 0; c < 3; ++c) free(ch[c]);
    free(own); free(str); free(fddt);
}

int main(void) {
    test_last_block_partial_hop_health();
    test_last_block_48k_fir_drain();
    test_last_block_flush_fault_ref();
    test_room_voice_and_wrong_marks();
    test_survey_aim_and_turns();
    test_stale_marks_1500ms_safety_net();
    test_wrong_start_with_active_interferer();
    test_quiet_and_vl_hiccup_drops();
    test_lookback();
    test_single_mic_knock();
    test_app_swift_scenarios();
    test_block_invariance_with_fallback();
    report_multiroom_table();

    for (int i = 0; i < s_fail_log_n; ++i) {
        printf("  FAILED[%d]: %s\n", i + 1, s_fail_log[i]);
    }
    printf("\ntest_mics_live_steer: %d checks, %d failures\n", s_checks, s_failures);
    return s_failures == 0 ? 0 : 1;
}
