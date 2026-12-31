// try_lips MODEL TAKE.bin... : the engine's numbers for takes that a graphics card has read before. One JSON line each.
#define _POSIX_C_SOURCE 200809L
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "ore_lips.h"
#define OK(x) do { ore_status st_ = (x); if (st_ != ORE_OK) { fprintf(stderr, "%s: %d\n", #x, (int) st_); exit(1); } } while (0)
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return 1e3 * t.tv_sec + 1e-6 * t.tv_nsec; }
static void * get(FILE * f, size_t n) { void * p = malloc(n + 1); if (fread(p, 1, n, f) != n) { fprintf(stderr, "short\n"); exit(1); } return p; }
static double off(const float * a, const float * b, size_t n) { double e = 0, s = 0; for (size_t i = 0; i < n; ++i) e += (a[i] - b[i]) * (double) (a[i] - b[i]), s += b[i] * (double) b[i]; return sqrt(e / s); }
static void list(const char * k, const int * t, int n) { printf(",\"%s\":[", k); for (int i = 0; i < n; ++i) printf("%s%d", i ? "," : "", t[i]); printf("]"); }
int main(int argc, char ** argv) {
    const char * err = NULL; ore_lips_model * m = ore_lips_model_open(argv[1], &err); if (!m) { fprintf(stderr, "%s\n", err); return 1; }
    const int th = getenv("TH") ? atoi(getenv("TH")) : 4; ore_lips * a = ore_lips_open(m, th), * b = ore_lips_open(m, th);
    for (int q = 2; q < argc; ++q) {
        FILE * f = fopen(argv[q], "rb"); int * h = get(f, 28); const int n = h[0], o = h[1], ny = h[2], dy = h[3]; const size_t px = 9216, w = 768, all = (size_t) n * w;
        int * ids[3]; for (int i = 0; i < 3; ++i) ids[i] = get(f, 4u * h[4 + i]);
        uint8_t * lip = get(f, n * px), * face = get(f, n * px), * ol = get(f, o * px), * of = get(f, o * px); float * y = get(f, 4u * ny * dy); float * ref[3]; for (int i = 0; i < 3; ++i) ref[i] = get(f, 4 * all); fclose(f);
        float * enc = malloc(4 * all), * rows = malloc(4 * all), * shut = malloc(4 * all), * other = malloc(4 * all); ore_lips_timings t;
        printf("{\"take\":\"%s\",\"n\":%d", argv[q], n);
        OK(ore_lips_encode(a, ol, of, o, NULL)); OK(ore_lips_set_ear(b, NULL, 0, 0)); OK(ore_lips_encode_shut(b, n, NULL)); memcpy(shut, ore_lips_rows(b), 4 * all);
        memcpy(other, shut, 4 * all); memcpy(other, ore_lips_rows(a), 4 * w * (size_t) (o < n ? o : n));
        for (int k = 0; k < 2; ++k) { // the right lips, then somebody else's
            const char * s = k ? "w" : "";
            if (!k) { OK(ore_lips_set_ear(a, NULL, 0, 0)); OK(ore_lips_encode(a, lip, face, n, enc)); ore_lips_last_timings(a, &t); memcpy(rows, ore_lips_rows(a), 4 * all); printf(",\"lips_off\":%.4f,\"eyes_ms\":%.0f,\"layers_ms\":%.0f", off(enc, ref[2], all), t.frontend_ms, t.encoder_ms); }
            else { OK(ore_lips_set_ear(a, NULL, 0, 0)); OK(ore_lips_encode_rows(a, other, n, NULL)); }
            float fit, none; const int * ear = ids[2]; OK(ore_lips_two_sure(a, NULL, 1, ear, h[6], &fit)); OK(ore_lips_set_ear(b, NULL, 0, 0)); OK(ore_lips_encode_shut(b, n, NULL)); OK(ore_lips_two_sure(b, NULL, 1, ear, h[6], &none));
            int alone[ORE_LIPS_MAX_WRITTEN], na; OK(ore_lips_two_write(a, NULL, 1, 4, alone, &na, NULL)); if (!k) list("alone", alone, na);
            OK(ore_lips_set_ear(a, y, ny, dy)); OK(ore_lips_set_ear(b, y, ny, dy)); OK(ore_lips_encode_rows(a, k ? other : rows, n, enc)); if (!k) printf(",\"open_off\":%.4f", off(enc, ref[0], all));
            OK(ore_lips_encode_shut(b, n, enc)); if (!k) printf(",\"closed_off\":%.4f", off(enc, ref[1], all));
            int got[ORE_LIPS_MAX_WRITTEN], ng, heard[ORE_LIPS_MAX_WRITTEN], nh; float sure, me, sear; const double t0 = now(); OK(ore_lips_two_write(a, b, .6f, 4, got, &ng, &sure)); const double t1 = now(); OK(ore_lips_two_write(b, NULL, 1, 4, heard, &nh, NULL)); OK(ore_lips_two_sure(a, b, .6f, ids[1], h[5], &me)); OK(ore_lips_two_sure(a, b, .6f, ids[2], h[6], &sear));
            char z[16]; snprintf(z, 16, "joined%s", s); list(z, got, ng); if (!k) list("ear", heard, nh), printf(",\"write_ms\":%.0f", t1 - t0);
            printf(",\"sure%s\":[%.3f,%.3f,%.3f],\"fit%s\":%.3f,\"none%s\":%.3f", s, sure, me, sear, s, fit, s, none);
        }
        printf("}\n"); fflush(stdout);
        for (int i = 0; i < 3; ++i) free(ids[i]), free(ref[i]);
        free(h); free(lip); free(face); free(ol); free(of); free(y); free(enc); free(rows); free(shut); free(other);
    }
    ore_lips_close(a); ore_lips_close(b); ore_lips_model_close(m); return 0;
}
