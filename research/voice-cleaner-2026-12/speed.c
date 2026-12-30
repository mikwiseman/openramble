// speed: how long the cleaner takes for 1 to 30 seconds of sound. The weights are random numbers of the right shape, so nothing is downloaded; the time doesn't depend on their values.
#include "voice_cleaner.h"
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

enum { NUMBERS = 21402504 };
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }
static float noise(void) { static uint32_t s = 7; s ^= s << 13; s ^= s >> 17; s ^= s << 5; return (float) s / 4294967296.f - .5f; }

int main(int count, char ** words) {
    const char * path = "random.bin"; const int32_t numbers = NUMBERS; int32_t width[32]; for (int i = 0; i < 32; ++i) width[i] = i < 15 ? 3 : i < 25 ? 6 : i < 30 ? 16 : i == 30 ? 64 : 8;
    FILE * f = fopen(path, "wb"); if (!f) return 1; fwrite("CLEANER1", 1, 8, f); fwrite(&numbers, 4, 1, f); fwrite(width, 4, 32, f); for (int i = 0; i < NUMBERS; ++i) { const float x = noise() * .1f; fwrite(&x, 4, 1, f); } fclose(f);
    voice_cleaner * c = voice_cleaner_open(path); if (!c) { fprintf(stderr, "wrong shape\n"); return 1; }
    float owner[192]; for (int i = 0; i < 192; ++i) owner[i] = noise();
    const int most = count > 1 ? atoi(words[1]) : 10; const float seconds[] = { 1, 2.5f, 5, 10, 30 };
    for (int s = 0; s < 5 && seconds[s] <= most; ++s) {
        const int n = (int) (seconds[s] * 16000); float * x = malloc(n * sizeof *x), * y = malloc(n * sizeof *y); for (int i = 0; i < n; ++i) x[i] = noise();
        for (int threads = 1; threads <= 4; threads *= 2) { double best = 1e18; for (int k = 0; k < 4; ++k) { const double a = now(); if (voice_cleaner_run(c, x, n, owner, y, threads)) return 1; const double b = now() - a; if (b < best) best = b; } printf("%5.1f s of sound, %d thread%s: %7.0f ms, %5.1f times faster than speech\n", seconds[s], threads, threads > 1 ? "s" : " ", best, seconds[s] * 1000 / best); fflush(stdout); }
        // the same while the sound comes in, a tenth of a second at a time: how much of the time it is busy, and how long the person waits at the end
        for (int threads = 1; threads <= 2; ++threads) {
            voice_cleaner_take * t = voice_cleaner_begin(c, owner, 2, 1, threads); double busy = 0, longest = 0; for (int i = 0; i < n; i += 1600) { const double a = now(); if (voice_cleaner_hear(t, x + i, n - i < 1600 ? n - i : 1600)) return 1; const double b = now() - a; busy += b; if (b > longest) longest = b; }
            const double a = now(); if (voice_cleaner_finish(t, y)) return 1; const double wait = now() - a; voice_cleaner_forget(t);
            printf("        in pieces, %d thread%s: busy %3.0f%% of the time, longest piece %5.0f ms, %5.0f ms after the end\n", threads, threads > 1 ? "s" : " ", busy / seconds[s] / 10, longest, wait); fflush(stdout);
        }
        free(x); free(y);
    }
    voice_cleaner_close(c); return 0;
}
