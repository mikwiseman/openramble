// test_tracks.c - Unit, contract, edge-case, conservation, and speed tests for ore_tracks.
#include "../include/ore.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static int g_checks   = 0;
static int g_failures = 0;

#define CHECK(cond, ...)                    \
    do {                                    \
        ++g_checks;                         \
        if (!(cond)) {                      \
            printf("FAILED: " __VA_ARGS__); \
            printf("\n");                   \
            ++g_failures;                   \
        }                                   \
    } while (0)

#if defined(__APPLE__) && defined(__aarch64__)
#define CHECK_SPEED(cond, ...) CHECK(cond, __VA_ARGS__)
#else
#define CHECK_SPEED(cond, ...)              \
    do {                                    \
        if (!(cond)) {                      \
            printf("not judged here: ");    \
            printf(__VA_ARGS__);            \
            printf("\n");                   \
        }                                   \
    } while (0)
#endif

static double now_cpu_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts);
    return (double) ts.tv_sec * 1000.0 + (double) ts.tv_nsec * 1e-6;
}

typedef struct { uint64_t s; } rng_t;
static uint64_t rng_u64(rng_t * r) {
    uint64_t z = (r->s += 0x9e3779b97f4a7c15ULL);
    z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
    z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
    return z ^ (z >> 31);
}
static double rng_uni(rng_t * r) {
    return ((double) (rng_u64(r) >> 11) * (1.0 / 9007199254740992.0)) * 2.0 - 1.0;
}

// Non-stationary 2-source 3-channel synthetic mixture (matches track-native contract test).
static void make_bursts(float * xyz, int32_t n, uint64_t seed) {
    rng_t r = { seed };
    for (int32_t j = 0; j < n; ++j) {
        const int    phase = (j / 2759) % 2;
        const double a     = (phase ? 0.08 : 0.007) * rng_uni(&r);
        const double b     = (!phase ? 0.065 : 0.009) * rng_uni(&r);
        xyz[j]             = (float) (a + b);
        xyz[n + j]         = (float) (0.5 * a + 1.9 * b);
        xyz[2 * n + j]     = (float) (1.25 * a - 0.5 * b);
    }
}

static void test_contract_and_conservation(void) {
    const int32_t n   = 32003;  // non-hop-aligned
    float *       xyz = (float *) malloc((size_t) 3 * (size_t) n * sizeof(float));
    double *      out = (double *) malloc((size_t) 2 * (size_t) n * sizeof(double));
    double *      t0  = (double *) malloc((size_t) n * sizeof(double));
    double *      t1  = (double *) malloc((size_t) n * sizeof(double));
    make_bursts(xyz, n, 992);

    ore_tracks_report rep = { 0 };
    ore_tracks_status st  = ore_tracks_split(xyz, n, out, &rep);
    CHECK(st == ORE_TRACKS_OK, "expected ORE_TRACKS_OK, got %d", (int) st);
    CHECK(rep.sum_error == 0.0, "expected exact sum_error == 0, got %g", rep.sum_error);
    CHECK(rep.active_bins > 200, "expected >200 active bins, got %d", rep.active_bins);

    double max_diff = 0.0;
    int    sum_bad  = 0;
    for (int32_t j = 0; j < n; ++j) {
        if (out[j] + out[n + j] != (double) xyz[j]) ++sum_bad;
        const double d = fabs(out[j] - out[n + j]);
        if (d > max_diff) max_diff = d;
    }
    CHECK(sum_bad == 0, "exact conservation failed at %d samples", sum_bad);
    CHECK(max_diff > 0.01, "tracks did not separate (max_diff=%g)", max_diff);

    // Planar entry point must produce bit-identical output.
    const float * const planes[3] = { xyz, xyz + n, xyz + 2 * n };
    ore_tracks_report   rep2      = { 0 };
    ore_tracks_status   st2       = ore_tracks_split_planar(planes, n, t0, t1, &rep2);
    CHECK(st2 == ORE_TRACKS_OK, "planar returned %d", (int) st2);
    CHECK(memcmp(out, t0, (size_t) n * sizeof(double)) == 0, "planar track 0 mismatch");
    CHECK(memcmp(out + n, t1, (size_t) n * sizeof(double)) == 0, "planar track 1 mismatch");

    // Bit-exact repeatability.
    double * out2 = (double *) malloc((size_t) 2 * (size_t) n * sizeof(double));
    CHECK(ore_tracks_split(xyz, n, out2, NULL) == ORE_TRACKS_OK, "repeat call failed");
    CHECK(memcmp(out, out2, (size_t) 2 * (size_t) n * sizeof(double)) == 0, "non-deterministic output");

    free(out2);
    free(t1);
    free(t0);
    free(out);
    free(xyz);
}

static void test_rejection_edges(void) {
    const int32_t n   = 32000;
    float *       xyz = (float *) calloc((size_t) 3 * (size_t) n, sizeof(float));
    double *      out = (double *) calloc((size_t) 2 * (size_t) n, sizeof(double));

    CHECK(ore_tracks_split(NULL, n, out, NULL) == ORE_TRACKS_INVALID, "NULL input");
    CHECK(ore_tracks_split(xyz, n, NULL, NULL) == ORE_TRACKS_INVALID, "NULL output");
    CHECK(ore_tracks_split(xyz, -1, out, NULL) == ORE_TRACKS_INVALID, "negative n");
    CHECK(ore_tracks_split(xyz, n - 1, out, NULL) == ORE_TRACKS_DURATION, "short n");
    CHECK(ore_tracks_split(xyz, ORE_TRACKS_MAX_SAMPLES + 1, out, NULL) == ORE_TRACKS_DURATION, "long n");
    CHECK(ore_tracks_split(xyz, n, out, NULL) == ORE_TRACKS_LEVEL, "all silence");

    // Planar buffers can be slices of a larger allocation. Check the
    // ranges before classifying a silent take or using any output as scratch.
    const float *planes[3] = { xyz, xyz + n, xyz + 2*n };
    CHECK(ore_tracks_split_planar(planes, n, out, out+n-1, NULL) == ORE_TRACKS_INVALID, "overlapping tracks");
    planes[2] = (const float *)(out + n - 1);
    CHECK(ore_tracks_split_planar(planes, n, out, out+n, NULL) == ORE_TRACKS_INVALID, "input overlaps tracks");

    // Identical channels -> rank 1 -> rejected.
    make_bursts(xyz, n, 123);
    memcpy(xyz + n, xyz, (size_t) n * sizeof(float));
    memcpy(xyz + 2 * n, xyz, (size_t) n * sizeof(float));
    CHECK(ore_tracks_split(xyz, n, out, NULL) == ORE_TRACKS_RANK, "identical channels");

    // NaN / Inf -> INVALID.
    make_bursts(xyz, n, 123);
    xyz[n + 42] = NAN;
    CHECK(ore_tracks_split(xyz, n, out, NULL) == ORE_TRACKS_INVALID, "NaN sample");
    xyz[n + 42] = INFINITY;
    CHECK(ore_tracks_split(xyz, n, out, NULL) == ORE_TRACKS_INVALID, "Inf sample");

    // Clipping -> CLIP.
    make_bursts(xyz, n, 123);
    for (int32_t i = 0; i < 3 * n; ++i) xyz[i] *= 40.0f;
    CHECK(ore_tracks_split(xyz, n, out, NULL) == ORE_TRACKS_CLIP, "clipped tracks");

    // Overlapping input/output -> INVALID.
    CHECK(ore_tracks_split((const float *) out, n, out, NULL) == ORE_TRACKS_INVALID, "overlapping buffers");

    free(out);
    free(xyz);
}

static void test_speed_5s(void) {
    const int32_t n   = 80000;  // 5.0 s at 16 kHz
    float *       xyz = (float *) malloc((size_t) 3 * (size_t) n * sizeof(float));
    double *      out = (double *) malloc((size_t) 2 * (size_t) n * sizeof(double));
    make_bursts(xyz, n, 2026);

    // Warmup
    ore_tracks_report rep = { 0 };
    CHECK(ore_tracks_split(xyz, n, out, &rep) == ORE_TRACKS_OK, "5s warmup failed");

    double times[7];
    for (int i = 0; i < 7; ++i) {
        const double t0 = now_cpu_ms();
        const ore_tracks_status st = ore_tracks_split(xyz, n, out, &rep);
        times[i] = now_cpu_ms() - t0;
        CHECK(st == ORE_TRACKS_OK, "5s run %d failed", i);
    }
    // Simple insertion sort for median
    for (int i = 1; i < 7; ++i) {
        double v = times[i];
        int    j = i - 1;
        while (j >= 0 && times[j] > v) { times[j + 1] = times[j]; --j; }
        times[j + 1] = v;
    }
    const double med_ms = times[3];
    printf("ore_tracks 5.0 s median: %.2f ms (workspace %.2f MiB, active_bins=%d)\n",
           med_ms, (double) rep.workspace_bytes / (1024.0 * 1024.0), rep.active_bins);
    CHECK_SPEED(med_ms < 10.0, "expected <10 ms for 5s on Apple Silicon, got %.2f ms", med_ms);

    free(out);
    free(xyz);
}

int main(void) {
    test_contract_and_conservation();
    test_rejection_edges();
    test_speed_5s();
    printf("test_tracks: %d checks, %d failures\n", g_checks, g_failures);
    return g_failures == 0 ? 0 : 1;
}
