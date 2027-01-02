/* A take next to the person's usual: what makes the usual, when nothing may be
   said, and that recorded takes get the same mark here as in the lesson. */
#undef NDEBUG /* the checks are asserts, and a Release build leaves those out */
#include "ore_manner.h"
#include "manner_takes.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define PI 3.14159265358979323846
enum { RATE = 16000, N = 3 * RATE };
static float x[N];

static int measure(const float *sound, size_t n, float out[ORE_TONE_NUMBERS]) {
    size_t size = ore_tone_bytes(n);
    void *memory = malloc(size);
    ore_tone *t = ore_tone_start(memory, size, n);
    ore_tone_result take;
    int is_heard;
    assert(t && !ore_tone_numbers(t, out)); /* not before the end */
    assert(!ore_tone_push(t, sound, n) && !ore_tone_finish(t, NULL, 0, NULL, &take, NULL));
    is_heard = ore_tone_numbers(t, out);
    free(memory);
    return is_heard;
}

static void test_usual(void) {
    ore_manner_usual usual;
    float take[ORE_TONE_NUMBERS] = {0}, middle[ORE_TONE_NUMBERS];
    int i;
    memset(&usual, 0, sizeof usual);
    for (i = 0; i < ORE_MANNER_LEAST - 1; ++i) ore_manner_keep(&usual, k_usual[i]);
    assert(!ore_manner_middle(&usual, middle) && !ore_manner_marks(&usual, k_raised[0]));
    take[3] = NAN;
    ore_manner_keep(&usual, take);
    assert(usual.count == ORE_MANNER_LEAST - 1);

    memset(&usual, 0, sizeof usual);
    for (i = 0; i < ORE_MANNER_KEPT + 3; ++i) {
        take[3] = (float)((i * 7) % (ORE_MANNER_KEPT + 3)); /* in a mixed order */
        take[0] = (float)i;
        ore_manner_keep(&usual, take);
    }
    /* The first three are gone: 3 to 32 are left, and their middle is 17.5. */
    assert(ore_manner_middle(&usual, middle) && middle[0] == 17.5f && usual.count == ORE_MANNER_KEPT);
    assert(!ore_manner_middle(NULL, middle) && !ore_manner_marks(&usual, NULL));
}

static void test_raised_voice(void) {
    ore_manner_usual usual;
    float middle[ORE_TONE_NUMBERS];
    int i;
    memset(&usual, 0, sizeof usual);
    for (i = 0; i < TAKES_USUAL; ++i) ore_manner_keep(&usual, k_usual[i]);
    assert(ore_manner_middle(&usual, middle));
    for (i = 0; i < TAKES_RAISED; ++i) {
        assert(ore_manner_marks(&usual, k_raised[i]) == ORE_MANNER_RAISED);
        assert(fabsf(ore_manner_raised(middle, k_raised[i]) - k_raised_score[i]) < .02f);
    }
    for (i = 0; i < TAKES_PLAIN; ++i) {
        assert(!ore_manner_marks(&usual, k_plain[i]));
        assert(fabsf(ore_manner_raised(middle, k_plain[i]) - k_plain_score[i]) < .02f);
    }
}

/* The same voice nearer to the microphone is no raised voice. */
static void test_loudness_says_nothing(void) {
    float near[ORE_TONE_NUMBERS], far[ORE_TONE_NUMBERS];
    double phase = 0;
    int i;
    for (i = 0; i < N; ++i) {
        double s = i / (double)RATE;
        phase += 2 * PI * (146 + 12 * sin(2 * PI * 1.9 * s)) / RATE;
        x[i] = (float)((.13 + .11 * cos(2 * PI * 3.1 * s)) * (sin(phase) + .6 * sin(4 * phase) + .25 * sin(11 * phase)));
    }
    assert(measure(x, N, near));
    for (i = 0; i < N; ++i) x[i] *= .2f;
    assert(measure(x, N, far));
    for (i = 0; i < ORE_TONE_NUMBERS; ++i) assert(fabsf(near[i] - far[i]) < .1f);
    assert(fabsf(near[0] - 12.f * log2f(146.f / 100.f)) < .5f);
    assert(!measure(x, RATE / 10, near));
    memset(x, 0, sizeof x);
    assert(!measure(x, N, near) && !ore_tone_numbers(NULL, near));
}

int main(void) {
    test_usual();
    test_raised_voice();
    test_loudness_says_nothing();
    puts("manner: ok");
    return 0;
}
