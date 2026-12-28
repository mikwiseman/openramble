// The public checkout has no weights. A zero-logit small float network
// produces a constant .5 mask, sufficient for testing the audio path.
#include "ore_keeper.h"
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static int fixture(const char *path, int unfinished) {
    FILE *f = fopen(path, "wb");
    if (!f) return 0;
    const uint32_t shape[] = {256, 16, 2, 32};
    const int weights = 20 + 64*32 + 11*32 + 97*16 + 1025*256 +
                        12*(512 + 2*257*256) + 512 + 257*69 + 17;
    const float usual[6] = {1, 0, 1, 0, 1, 0};
    int ok = fwrite("OREKEEP2", 1, 8, f) == 8 && fwrite(shape, sizeof shape, 1, f) == 1 &&
             fseek(f, (long)(weights * sizeof(float)), SEEK_CUR) == 0;
    for (int i = 0; ok && i < ORE_KEEPER_BINS; i++) {
        const float empty[6] = {0};
        const float *row = unfinished && i == ORE_KEEPER_BINS-1 ? empty : usual;
        ok = fwrite(row, sizeof usual, 1, f) == 1;
    }
    return fclose(f) == 0 && ok;
}

int main(int argc, char **argv) {
    enum { n = 1600 };
    // A preallocated download stopped before the last row of the usual place.
    if (argc != 2 || !fixture(argv[1], 1)) return 1;
    ore_keeper *partial = ore_keeper_open(argv[1], n);
    if (partial) {
        fprintf(stderr, "opened a model with an unfinished usual place\n");
        ore_keeper_close(partial);
        remove(argv[1]);
        return 1;
    }
    if (!fixture(argv[1], 0)) return 1;
    ore_keeper *s = ore_keeper_open(argv[1], n);
    remove(argv[1]);
    if (!s) return 1;

    float silent[n] = {0}, live[n], out[n];
    for (int i = 0; i < n; i++) live[i] = .01f * sinf(.09f * i);
    const float *mic[3] = {silent, live, live};
    ore_keeper_result result;
    int bad = 0;
    for (int c = 1; c < 3; c++) {
        const int rc = ore_keeper_run(s, mic, n, NULL, ORE_KEEPER_BEAM, out, &result, NULL);
        double energy = 0;
        if (!rc) for (int i = 0; i < n; i++) energy += out[i]*out[i];
        if (rc || !isfinite(energy) || energy < .001) {
            fprintf(stderr, "beam lost live mic %d with a dead reference (energy %g)\n", c+1, energy);
            bad++;
        }
        mic[c] = silent;
    }
    // No recording, or no sound to use as the reference for a place.
    float place[ORE_KEEPER_BINS][6];
    const int empty = ore_keeper_learn(s, mic, 0, place);
    const int quiet = ore_keeper_learn(s, mic, n, place);
    if (empty != -1 || quiet != -1) {
        fprintf(stderr, "accepted an empty or silent lesson\n");
        bad++;
    }
    mic[0] = mic[1] = mic[2] = live;
    if (ore_keeper_learn(s, mic, n, place) != 0) bad++;
    ore_keeper_close(s);
    return bad != 0;
}
