// test_seat.c - Unit tests for ore_seat (100 random block splits, custom seat,
// off-axis rejection, silence, 0 samples, 0.3s, dead mic, identical mics, NaN).
#include "ore_seat.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static int g_checks = 0;
static int g_fails  = 0;

#define CHECK(cond, ...)                                           \
    do {                                                           \
        ++g_checks;                                                \
        if (!(cond)) {                                             \
            fprintf(stderr, "FAIL [%s:%d]: ", __FILE__, __LINE__); \
            fprintf(stderr, __VA_ARGS__);                          \
            fprintf(stderr, "\n");                                 \
            ++g_fails;                                             \
        }                                                          \
    } while (0)

static uint32_t xorshift32(uint32_t * s) {
    uint32_t x = *s;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    *s = x;
    return x;
}

static void make_3mic_scene(float * m[3], int n, int from_seat, uint32_t seed) {
    uint32_t st = seed;
    // Fractional delay offsets for seat vs off-axis side source at 16 kHz
    const float delay[3] = { 0.0f, from_seat ? -0.35f : 1.05f, from_seat ? -0.22f : 0.65f };
    const float gain[3]  = { 1.0f, from_seat ? 0.96f : 1.15f, from_seat ? 0.98f : 0.88f };
    float * src = (float *) malloc((size_t) (n + 8) * sizeof(float));
    for (int i = 0; i < n + 8; ++i) {
        const float t = (float) i / 16000.0f;
        const float env = 0.4f + 0.6f * sinf(10.0f * t) * sinf(10.0f * t);
        const float rnd = ((float) (int32_t) (xorshift32(&st) >> 8) / 8388608.0f) - 1.0f;
        src[i] = env * (0.04f * sinf(2.0f * (float) M_PI * 420.0f * t) +
                        0.03f * sinf(2.0f * (float) M_PI * 3200.0f * t) +
                        0.025f * rnd);
    }
    for (int c = 0; c < 3; ++c) {
        for (int i = 0; i < n; ++i) {
            float pos = (float) (i + 4) - delay[c];
            int   k   = (int) floorf(pos);
            float f   = pos - (float) k;
            m[c][i]   = gain[c] * ((1.0f - f) * src[k] + f * src[k + 1]);
        }
    }
    free(src);
}

static int run_blocks(ore_seat * s, const float * const mic[3], int n, float * out,
                      uint32_t * rng, int single_block) {
    ore_seat_reset(s);
    int pos = 0, written = 0;
    while (pos < n) {
        int chunk = single_block ? (n - pos) : (1 + (int) (xorshift32(rng) % 700u));
        if (chunk > n - pos) chunk = n - pos;
        const float * sub[3] = { mic[0] + pos, mic[1] + pos, mic[2] + pos };
        written += ore_seat_push(s, sub, chunk, out + written);
        pos     += chunk;
    }
    written += ore_seat_flush(s, out + written);
    return written;
}

int main(void) {
    CHECK(ore_seat_bytes() > 0, "ore_seat_bytes");

    enum { N = 16000 * 2 + 373 };
    float * mic[3];
    for (int c = 0; c < 3; ++c) mic[c] = (float *) malloc((size_t) N * sizeof(float));
    float * ref = (float *) malloc((size_t) (N + 4096) * sizeof(float));
    float * got = (float *) malloc((size_t) (N + 4096) * sizeof(float));
    CHECK(mic[0] && mic[1] && mic[2] && ref && got, "alloc");

    make_3mic_scene(mic, N, 1, 0xCAFEu);
    const float * cmic[3] = { mic[0], mic[1], mic[2] };

    // 1. 100 random block splits: bit-for-bit identical to single block
    ore_seat * s = ore_seat_open(NULL);
    CHECK(s != NULL, "ore_seat_open(NULL)");
    uint32_t rng = 0x13579BDFu;
    int n_ref = run_blocks(s, cmic, N, ref, &rng, 1);
    float left_ref = ore_seat_left(s);
    CHECK(n_ref == N, "expected %d samples, got %d", N, n_ref);
    for (int i = 0; i < N; ++i) CHECK(isfinite(ref[i]), "ref[%d] not finite", i);

    int exact_matches = 0;
    for (int trial = 0; trial < 100; ++trial) {
        memset(got, 0, (size_t) (N + 4096) * sizeof(float));
        int ng = run_blocks(s, cmic, N, got, &rng, 0);
        if (ng == N && memcmp(ref, got, (size_t) N * sizeof(float)) == 0 &&
            ore_seat_left(s) == left_ref) {
            ++exact_matches;
        }
    }
    CHECK(exact_matches == 100, "random block splits exact: %d/100", exact_matches);

    // 2. Custom how_heard + 10 random block splits
    float custom[ORE_SEAT_BINS][6];
    for (int k = 0; k < ORE_SEAT_BINS; ++k) {
        const double ph1 = -2.0 * M_PI * (k * 16000.0 / 512.0) * (-0.35 / 16000.0);
        const double ph2 = -2.0 * M_PI * (k * 16000.0 / 512.0) * (-0.22 / 16000.0);
        custom[k][0] = 1.0f; custom[k][1] = 0.0f;
        custom[k][2] = (float) (0.96 * cos(ph1)); custom[k][3] = (float) (0.96 * sin(ph1));
        custom[k][4] = (float) (0.98 * cos(ph2)); custom[k][5] = (float) (0.98 * sin(ph2));
    }
    ore_seat * sc = ore_seat_open(custom);
    CHECK(sc != NULL, "ore_seat_open(custom)");
    int nc_ref = run_blocks(sc, cmic, N, ref, &rng, 1);
    float left_seat = ore_seat_left(sc);
    CHECK(nc_ref == N, "custom n_ref");
    for (int trial = 0; trial < 10; ++trial) {
        int ng = run_blocks(sc, cmic, N, got, &rng, 0);
        CHECK(ng == N && memcmp(ref, got, (size_t) N * sizeof(float)) == 0,
              "custom block trial %d differed", trial);
    }

    // Off-axis source should have lower ore_seat_left than on-seat source
    make_3mic_scene(mic, N, 0, 0xBEEFu);
    run_blocks(sc, cmic, N, got, &rng, 1);
    float left_side = ore_seat_left(sc);
    CHECK(left_seat > left_side, "seat left (%.2f dB) should beat side (%.2f dB)", left_seat, left_side);
    ore_seat_close(sc);

    // 3. Edge cases: 0 samples, silence, 0.3s, dead mic, identical mics, NaN, NULL
    ore_seat_reset(s);
    CHECK(ore_seat_push(s, cmic, 0, got) == 0, "0 samples push");
    CHECK(ore_seat_flush(s, got) == 0, "0 samples flush");
    CHECK(ore_seat_left(s) == -80.0f, "empty left");

    // The tail of a take sounds different from its start. Draining again must
    // neither emit samples nor count the tail twice in the histogram.
    make_3mic_scene(mic, 8000, 0, 77);
    for (int i = 7360; i < 8000; ++i) mic[1][i] = mic[2][i] = mic[0][i];
    CHECK(run_blocks(s, cmic, 8000, got, &rng, 1) == 8000, "drain test");
    const float drained = ore_seat_left(s);
    CHECK(ore_seat_flush(s, got) == 0, "second flush");
    CHECK(ore_seat_left(s) == drained, "draining twice changed %.3f to %.3f", drained, ore_seat_left(s));

    // Silence
    for (int c = 0; c < 3; ++c) memset(mic[c], 0, (size_t) 8000 * sizeof(float));
    CHECK(run_blocks(s, cmic, 8000, got, &rng, 1) == 8000, "silence length");
    int finite_ok = 1;
    for (int i = 0; i < 8000; ++i) if (!isfinite(got[i]) || got[i] != 0.0f) finite_ok = 0;
    CHECK(finite_ok, "silence output finite and zero");
    CHECK(ore_seat_left(s) < ORE_SEAT_QUIET_DB, "silence must not indicate a voice at the seat");

    // 0.3s take (4800 samples)
    make_3mic_scene(mic, 4800, 1, 0x333u);
    CHECK(run_blocks(s, cmic, 4800, got, &rng, 1) == 4800, "0.3s length");
    finite_ok = 1;
    for (int i = 0; i < 4800; ++i) if (!isfinite(got[i])) finite_ok = 0;
    CHECK(finite_ok, "0.3s finite");

    // One mic dead
    memset(mic[1], 0, 4800 * sizeof(float));
    CHECK(run_blocks(s, cmic, 4800, got, &rng, 1) == 4800, "dead mic length");
    finite_ok = 1;
    for (int i = 0; i < 4800; ++i) if (!isfinite(got[i])) finite_ok = 0;
    CHECK(finite_ok, "dead mic finite");

    // Two identical mics
    memcpy(mic[1], mic[0], 4800 * sizeof(float));
    CHECK(run_blocks(s, cmic, 4800, got, &rng, 1) == 4800, "identical mics length");
    finite_ok = 1;
    for (int i = 0; i < 4800; ++i) if (!isfinite(got[i])) finite_ok = 0;
    CHECK(finite_ok, "identical mics finite");

    // NaN sample in input -> no NaN in output
    mic[2][100] = NAN;
    mic[0][500] = INFINITY;
    CHECK(run_blocks(s, cmic, 4800, got, &rng, 1) == 4800, "NaN input length");
    finite_ok = 1;
    for (int i = 0; i < 4800; ++i) if (!isfinite(got[i])) finite_ok = 0;
    CHECK(finite_ok, "NaN input produced finite output");

    // Extreme finite 4 kHz signal (1e20) must not overflow histogram cast or poison output with NaN.
    for (int c = 0; c < 3; ++c) {
        for (int i = 0; i < 4800; ++i) {
            mic[c][i] = 1e20f * sinf(2.0f * (float) M_PI * 4000.0f * (float) i / 16000.0f);
        }
    }
    CHECK(run_blocks(s, cmic, 4800, got, &rng, 1) == 4800, "1e20 input length");
    finite_ok = 1;
    for (int i = 0; i < 4800; ++i) if (!isfinite(got[i])) finite_ok = 0;
    CHECK(finite_ok && isfinite(ore_seat_left(s)), "1e20 input produced finite output and left dB");

    // NULL guards
    CHECK(ore_seat_push(NULL, cmic, 100, got) == 0, "NULL seat push");
    CHECK(ore_seat_flush(NULL, got) == 0, "NULL seat flush");
    ore_seat_close(NULL);
    ore_seat_close(s);

    for (int c = 0; c < 3; ++c) free(mic[c]);
    free(ref); free(got);

    if (g_fails == 0) printf("test_seat: ALL %d CHECKS PASSED (left seat=%.2f dB, side=%.2f dB)\n",
                             g_checks, left_seat, left_side);
    else              fprintf(stderr, "test_seat: %d/%d FAILED\n", g_fails, g_checks);
    return g_fails ? 1 : 0;
}
