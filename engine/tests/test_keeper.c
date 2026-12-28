// cc -std=c11 -O3 -ffp-contract=fast -o test_keeper test_keeper.c ore_keeper.c -lm && ./test_keeper WEIGHTS.bin
// Runs the way the app uses ("beam", no lesson) on a made-up sound and compares with the Python network's answers.
#include <math.h>
#include <stdio.h>
#include "ore_keeper.h"
#include "keeper_sound.h"
#include "keeper_answers.h"
static float x[3][SOUND_N], y[SOUND_N];
int main(int argc, char ** argv) {
    ore_keeper * k = argc > 1 ? ore_keeper_open(argv[1], 0) : 0; if (!k) { puts("FAIL: can't open the weights"); return 1; }
    sound_make(x); const float * mic[3] = {x[0], x[1], x[2]}; ore_keeper_result r; int bad = 0; double loud = 0, worst = 0, off = 0;
    if (ore_keeper_run(k, mic, SOUND_N, 0, ORE_KEEPER_BEAM, y, &r, 0)) { puts("FAIL: run"); return 1; }
    for (int i = 0; i < 5; i++) if (fabs(r.kind[i] - ANSWER_KIND[i]) > .03) { printf("kind %d: %.4f, should be %.4f\n", i, r.kind[i], ANSWER_KIND[i]); bad++; }
    for (int i = 0; i < 20; i++) loud = fmax(loud, ANSWER_RMS[i]);
    for (int i = 0; i < 20; i++) { double e = 0; for (int j = 0; j < 4000; j++) e += (double)y[i*4000 + j]*y[i*4000 + j]; worst = fmax(worst, fabs(sqrt(e/4000) - ANSWER_RMS[i])/loud); }
    for (int i = 0; i < 16; i++) off = fmax(off, fabs(y[ANSWER_AT[i]] - ANSWER_Y[i])/loud);
    printf("loudness off by at most %.2f%%, single samples by %.2f%% of the loudest part\n", 100*worst, 100*off); if (worst > .02 || off > .05) bad++;
    ore_keeper_close(k); puts(bad ? "FAIL" : "PASS"); return bad != 0;
}
