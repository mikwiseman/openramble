// one_bench.c - what one more English reading costs when it looks at the lips, too.
//   one-bench ENGLISH.gguf ONE.ormouth CLIP.wav...      (ENGLISH.orearlk beside ENGLISH.gguf)
// For 3, 5, 10 and 20 seconds of sound, the middle of five: the reading that follows a voice,
// and the same with the lips, on the graphics chip and on the processor. Voice and lips are made up,
// so the words mean nothing and none are printed; whether both ways write the same ones is.
#include "ore.h"
#include "ore_scribe.h"
#include "tools.h"
#include <math.h>
#include <sys/resource.h>
#if defined(__APPLE__)
#include <mach/mach.h>
static double held_mb(void) {
    task_vm_info_data_t v; mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t) &v, &n) == KERN_SUCCESS ? v.phys_footprint / 1e6 : 0;
}
#else
static double held_mb(void) { return 0; }
#endif
static uint32_t dice = 7;
static float roll(void) { dice = dice * 1664525u + 1013904223u; return (float) (dice / 2147483648.0 - 1); }
static int by_size(const void * a, const void * b) { double x = *(const double *) a, y = *(const double *) b; return (x > y) - (x < y); }
int main(int argc, char ** argv) {
    if (argc < 4) return 2;
    const char * why = NULL;
    ore_scribe_model * m = ore_scribe_model_open(argv[1], &why);
    if (!m || !ore_scribe_model_has_lock(m)) { printf("no model or no Voice Lock: %s\n", why ? why : ""); return 1; }
    ore_scribe * s = ore_scribe_open(m, 0);
    static float mark[256], rows[4 * 4096], mouth[256 * 8192]; static uint8_t seen[8192];
    double len = 0;
    for (int i = 0; i < 256; ++i) { mark[i] = roll(); len += mark[i] * mark[i]; }
    for (int i = 0; i < 256; ++i) mark[i] /= (float) sqrt(len);
    for (int i = 0; i < 4096; ++i) { rows[4 * i] = .7f; rows[4 * i + 1] = .7f; rows[4 * i + 3] = 1; }
    for (int i = 0; i < 256; ++i) { mouth[i] = roll(); for (int p = 1; p < 8192; ++p) mouth[256 * p + i] = .8f * mouth[256 * (p - 1) + i] + .6f * roll(); }
    memset(seen, 1, sizeof(seen));
    static const int secs[] = { 3, 5, 10, 20 };
    int same = 0, all = 0;
    for (int gpu = 1; gpu >= 0; --gpu) {
        ore_scribe_set_gpu_enabled(s, gpu);
        for (int k = 0; k < 4; ++k) {
            for (int lips = 0; lips < 2; ++lips) {
                double t[64], words = 0; int n = 0, on = 0;
                if (ore_scribe_open_mouth_ex(s, lips ? argv[2] : NULL, NULL, &why) != ORE_OK) { printf("the lips' file: %s\n", why ? why : "?"); return 1; }
                for (int c = 3; c < argc && n < 60; ++c) {
                    long got = 0; float * x = wav_read(argv[c], &got);
                    if (!x) continue;
                    if (got < secs[k] * 16000L) { free(x); continue; }
                    const int N = secs[k] * 16000, T = (N + 1279) / 1280, P = secs[k] * 25;
                    for (int r = 0; r < 5; ++r) {
                        ore_scribe_set_speaker_cond(s, mark, rows, T);
                        if (lips) ore_scribe_set_mouth(s, mouth, seen, P);
                        const double a = now_ms();
                        if (ore_scribe_run(s, x, N, "en") != ORE_OK) { printf("the reading failed\n"); return 1; }
                        if (r) { t[n++] = now_ms() - a; ore_scribe_timings q; ore_scribe_last_timings(s, &q); on += q.graphics; words += q.pieces; }
                    }
                    if (lips && gpu) {
                        char * one = strdup(ore_scribe_text(s));
                        ore_scribe_set_gpu_enabled(s, 0); ore_scribe_set_speaker_cond(s, mark, rows, T); ore_scribe_set_mouth(s, mouth, seen, P);
                        if (ore_scribe_run(s, x, N, "en") == ORE_OK) { ++all; same += !strcmp(one, ore_scribe_text(s)); }
                        ore_scribe_set_gpu_enabled(s, 1); free(one);
                    }
                    free(x);
                }
                if (!n) continue;
                qsort(t, (size_t) n, sizeof(double), by_size);
                printf("%s %2d s %-13s middle %6.0f ms, slowest %6.0f, %2.0f pieces, graphics chip %d of %d, held %4.0f MB\n", gpu ? "chip     " : "processor", secs[k], lips ? "with the lips" : "voice only", t[n / 2], t[n - 1], words / n, on, n, held_mb());
                fflush(stdout);
            }
        }
    }
    printf("same words on the chip and on the processor: %d of %d\n", same, all);
    return 0;
}
