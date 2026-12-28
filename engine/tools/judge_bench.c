// judge_bench.c - how long the English model takes to weigh the sentences of a whisper.
//
//   judge-bench ENGLISH.gguf CLIP.wav [--seconds 3,5,8,12] [--rounds N] [--noisy] [--cpu]
//
// ENGLISH is the second model for English (ore_scribe.h). A take is the clip's first
// seconds. It reads the take and then weighs three sentences of it, as the app does
// where the camera saw the person whisper (LipListeners in DictationCore). The lips'
// share of the wait comes from chain-bench --lips.
//
// Three sentences that agree cost nothing, so two of them get other words here: one
// has two words in the wrong place, the other a wrong end. --noisy lays noise as loud
// as the voice over the clip: an unsure model takes longer. No words are printed.
#include "ore_scribe.h"
#include "tools.h"

#include <math.h>

enum { SENTENCES = 3, LONGEST = 4096, WORDS = 512, MAX_ROUNDS = 64 };

// The sentence with two words changed places, and with its last quarter written backwards.
static void other_words(char sentence[SENTENCES][LONGEST]) {
    static char copy[LONGEST];
    char *      word[WORDS];
    int         n = 0;
    memcpy(copy, sentence[0], sizeof(copy));
    for (char * w = strtok(copy, " "); w && n < WORDS; w = strtok(NULL, " ")) word[n++] = w;
    for (int k = 1; k < SENTENCES; ++k) {
        size_t to = 0;
        sentence[k][0] = 0;
        for (int i = 0; i < n; ++i) {
            int from = i;
            if (k == 1 && n > 3 && (i == n / 3 || i == n / 3 + 1)) from = 2 * (n / 3) + 1 - i;
            if (k == 2 && i >= n - n / 4) from = 2 * n - n / 4 - 1 - i;
            to += (size_t) snprintf(sentence[k] + to, LONGEST - to, "%s%.80s", i ? " " : "", word[from]);
        }
    }
}

static void add_noise(float * x, long n) {
    double   loud = 0;
    uint32_t dice = 1;
    for (long i = 0; i < n; ++i) loud += (double) x[i] * x[i];
    loud = sqrt(3 * loud / (double) n);  // a die between -1 and 1 has a third of its square
    for (long i = 0; i < n; ++i) {
        dice = dice * 1664525u + 1013904223u;
        x[i] += (float) (loud * ((double) dice / 2147483648.0 - 1));
    }
}

static double middle(double * v, int n) {
    qsort(v, (size_t) n, sizeof(*v), cmp_double);
    return v[n / 2];
}

int main(int argc, char ** argv) {
    const char * paths[2], * lengths = "3,5,8,12", * error = NULL;
    int          n_paths = 0, rounds = 7, cpu = 0, noisy = 0;
    for (int i = 1; i < argc; ++i) {
        if (!strcmp(argv[i], "--seconds") && i + 1 < argc) lengths = argv[++i];
        else if (!strcmp(argv[i], "--rounds") && i + 1 < argc) rounds = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--cpu")) cpu = 1;
        else if (!strcmp(argv[i], "--noisy")) noisy = 1;
        else if (n_paths < 2 && argv[i][0] != '-') paths[n_paths++] = argv[i];
        else n_paths = 3;
    }
    if (n_paths != 2 || rounds < 1 || rounds > MAX_ROUNDS) {
        fprintf(stderr, "usage: judge-bench ENGLISH.gguf CLIP.wav [--seconds 3,5,8,12] [--rounds N] [--noisy] [--cpu]\n");
        return 2;
    }
    long               n       = 0;
    float *            clip    = wav_read(paths[1], &n);
    ore_scribe_model * english = ore_scribe_model_open(paths[0], &error);
    ore_scribe *       scribe  = english ? ore_scribe_open(english, 0) : NULL;
    static char        sentence[SENTENCES][LONGEST];
    static float       chances[SENTENCES][WORDS];
    if (!clip || !scribe) {
        fprintf(stderr, "can't open one of the two files: %s\n", error ? error : "?");
        return 1;
    }
    if (noisy) add_noise(clip, n);
    if (cpu) ore_scribe_set_gpu_enabled(scribe, 0);
    printf("milliseconds, the middle one of %d rounds, on the %s\n", rounds, ore_scribe_uses_gpu(scribe) ? "graphics chip" : "processor");
    printf("%8s %6s %6s %6s %7s\n", "seconds", "words", "read", "judge", "rounds");
    for (const char * p = lengths; *p;) {
        char *       end;
        const double seconds = strtod(p, &end);
        if (end == p) break;
        p = *end == ',' ? end + 1 : end;
        const int take = (int) (seconds * 16000 < (double) n ? seconds * 16000 : (double) n);
        double    read[MAX_ROUNDS], judge[MAX_ROUNDS];
        int       n_words = 0, judged = 0;
        for (int r = -1; r < rounds; ++r) {  // the first round warms up
            const int at = r < 0 ? 0 : r;
            double    t0 = now_ms();
            if (ore_scribe_run(scribe, clip, take, "en") != ORE_OK) return 1;
            read[at] = now_ms() - t0;
            snprintf(sentence[0], LONGEST, "%s", ore_scribe_text(scribe));
            other_words(sentence);
            ore_scribe_opinion o[SENTENCES];
            memset(o, 0, sizeof(o));
            for (int i = 0; i < SENTENCES; ++i) o[i].sentence = sentence[i], o[i].chances = chances[i], o[i].most = WORDS;
            t0 = now_ms();
            if (ore_scribe_judge(scribe, "en", o, SENTENCES) != ORE_OK) return 1;
            judge[at] = now_ms() - t0;
            ore_scribe_timings told;
            ore_scribe_last_timings(scribe, &told);
            judged  = told.judge_rounds;
            n_words = o[0].n_words;
        }
        printf("%8.1f %6d %6.0f %6.0f %7d\n", take / 16000.0, n_words, middle(read, rounds), middle(judge, rounds), judged);
        fflush(stdout);
    }
    ore_scribe_close(scribe), ore_scribe_model_close(english);
    free(clip);
    return 0;
}
