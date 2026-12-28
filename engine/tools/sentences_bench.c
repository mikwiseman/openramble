// sentences_bench.c - how long a person waits for the sentences of a whisper to be weighed.
//
//   sentences-bench VOICE.gguf ENGLISH.gguf CLIP.wav [--seconds 3,5,8,12] [--rounds N] [--noisy] [--cpu]
//
// VOICE is Voice 5.1, ENGLISH the second model for English (ore_scribe.h). A take
// is the clip's first seconds. Times every step of the app's SentenceListeners:
//
//   read      VOICE hears the take
//   english   ENGLISH reads it
//   open      VOICE hears it once more, which the older rule for whispers doesn't need
//   judge     ENGLISH weighs the three sentences, and in how many rounds
//   ears      VOICE weighs them in the frames of both its readings, on two threads
//   more      what the sentences add to the wait: open, then the longer of judge and ears
//
// Three sentences that agree cost nothing, so two of them get other words here: one
// has two words in the wrong place, the other a wrong end. --noisy lays noise as loud
// as the voice over the clip: unsure listeners take longer. No words are printed.
#include "ore.h"
#include "ore_scribe.h"
#include "tools.h"

#include <math.h>
#include <pthread.h>

enum { SENTENCES = 3, LONGEST = 4096, WORDS = 512, MAX_ROUNDS = 64, MAX_LENGTHS = 8 };

typedef struct {
    ore_session * session;
    float *       frames;
    int           n;
    char       (* sentence)[LONGEST];
    double        ms;
    float         told[2 * SENTENCES];
} ear;

// Small letters and no marks, the second way in which the ear may know a sentence.
static void plain(const char * from, char * to) {
    size_t n = 0;
    for (; *from && n + 1 < LONGEST; ++from) {
        const char c = *from >= 'A' && *from <= 'Z' ? (char) (*from + 32) : *from;
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '\'' || c < 0) to[n++] = c;
        else if (n && to[n - 1] != ' ') to[n++] = ' ';
    }
    while (n && to[n - 1] == ' ') --n;
    to[n] = 0;
}

static void * weigh(void * arg) {
    ear *        e  = (ear *) arg;
    const double t0 = now_ms();
    char         small[LONGEST];
    for (int i = 0; i < SENTENCES; ++i) {
        plain(e->sentence[i], small);
        if (ore_score_frames(e->session, e->frames, e->n, e->sentence[i], e->told + 2 * i) != ORE_OK) e->told[2 * i] = -1e9f;
        if (ore_score_frames(e->session, e->frames, e->n, small, e->told + 2 * i + 1) != ORE_OK) e->told[2 * i + 1] = -1e9f;
    }
    e->ms = now_ms() - t0;
    return NULL;
}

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

static int keep_frames(const ore_session * s, int width, ear * e) {
    const float * frames = ore_session_joint_enc(s);
    e->n                 = ore_session_joint_frames(s);
    free(e->frames);
    e->frames = frames && e->n > 0 ? (float *) malloc((size_t) e->n * (size_t) width * sizeof(float)) : NULL;
    if (e->frames) memcpy(e->frames, frames, (size_t) e->n * (size_t) width * sizeof(float));
    return e->frames != NULL;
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
    const char * paths[3], * lengths = "3,5,8,12", * error = NULL;
    int          n_paths = 0, rounds = 7, cpu = 0, noisy = 0;
    for (int i = 1; i < argc; ++i) {
        if (!strcmp(argv[i], "--seconds") && i + 1 < argc) lengths = argv[++i];
        else if (!strcmp(argv[i], "--rounds") && i + 1 < argc) rounds = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--cpu")) cpu = 1;
        else if (!strcmp(argv[i], "--noisy")) noisy = 1;
        else if (n_paths < 3 && argv[i][0] != '-') paths[n_paths++] = argv[i];
        else n_paths = 4;
    }
    if (n_paths != 3 || rounds < 1 || rounds > MAX_ROUNDS) {
        fprintf(stderr, "usage: sentences-bench VOICE.gguf ENGLISH.gguf CLIP.wav [--seconds 3,5,8,12] [--rounds N] [--noisy] [--cpu]\n");
        return 2;
    }
    long               n       = 0;
    float *            clip    = wav_read(paths[2], &n);
    ore_model *        voice   = ore_model_open(paths[0], &error);
    ore_scribe_model * english = ore_scribe_model_open(paths[1], &error);
    ore_session *      s       = voice ? ore_session_open(voice, 0) : NULL;
    ore_scribe *       scribe  = english ? ore_scribe_open(english, 0) : NULL;
    ore_joint_info     info;
    static char        sentence[SENTENCES][LONGEST];
    ear                ears[2];
    memset(ears, 0, sizeof(ears));
    if (!clip || !s || !scribe || ore_model_joint_info(voice, &info) != ORE_OK) {
        fprintf(stderr, "can't open one of the three files: %s\n", error ? error : "?");
        return 1;
    }
    if (noisy) add_noise(clip, n);
    for (int i = 0; i < 2; ++i) {
        ears[i].session  = ore_session_open(voice, 1);
        ears[i].sentence = sentence;
        if (!ears[i].session) return 1;
    }
    if (cpu) ore_session_set_gpu_enabled(s, 0), ore_scribe_set_gpu_enabled(scribe, 0);
    printf("milliseconds, the middle one of %d rounds, ENGLISH on the %s\n", rounds, ore_scribe_uses_gpu(scribe) ? "graphics chip" : "processor");
    printf("%8s %6s %6s %8s %6s %6s %7s %6s %6s\n", "seconds", "words", "read", "english", "open", "judge", "rounds", "ears", "more");
    for (const char * p = lengths; *p;) {
        char *       end;
        const double seconds = strtod(p, &end);
        if (end == p) break;
        p = *end == ',' ? end + 1 : end;
        const int take = (int) (seconds * 16000 < (double) n ? seconds * 16000 : (double) n);
        double    t[5][MAX_ROUNDS], more[MAX_ROUNDS];
        int       n_words = 1, judged = 0;
        for (int r = -1; r < rounds; ++r) {  // the first round warms up
            const int at = r < 0 ? 0 : r;
            double    t0 = now_ms();
            if (ore_run(s, clip, take) != ORE_OK || !keep_frames(s, info.joint_hidden, ears)) return 1;
            t[0][at] = now_ms() - t0, t0 = now_ms();
            if (ore_scribe_run(scribe, clip, take, "en") != ORE_OK) return 1;
            t[1][at] = now_ms() - t0;
            snprintf(sentence[0], LONGEST, "%s", ore_scribe_text(scribe));
            other_words(sentence);
            t0 = now_ms();
            if (ore_run(s, clip, take) != ORE_OK || !keep_frames(s, info.joint_hidden, ears + 1)) return 1;
            t[2][at] = now_ms() - t0, t0 = now_ms();
            pthread_t    thread[2];
            static float chances[SENTENCES][WORDS];
            ore_scribe_opinion o[SENTENCES];
            memset(o, 0, sizeof(o));
            for (int i = 0; i < SENTENCES; ++i) o[i].sentence = sentence[i], o[i].chances = chances[i], o[i].most = WORDS;
            for (int i = 0; i < 2; ++i) {
                if (pthread_create(thread + i, NULL, weigh, ears + i)) return 1;
            }
            const ore_status judge = ore_scribe_judge(scribe, "en", o, SENTENCES);
            t[3][at]               = now_ms() - t0;
            for (int i = 0; i < 2; ++i) pthread_join(thread[i], NULL);
            more[at] = now_ms() - t0 + t[2][at];
            t[4][at] = ears[0].ms > ears[1].ms ? ears[0].ms : ears[1].ms;
            if (judge != ORE_OK) return 1;
            ore_scribe_timings told;
            ore_scribe_last_timings(scribe, &told);
            judged  = told.judge_rounds;
            n_words = o[0].n_words;
        }
        printf("%8.1f %6d %6.0f %8.0f %6.0f %6.0f %7d %6.0f %6.0f\n", take / 16000.0, n_words, middle(t[0], rounds), middle(t[1], rounds),
               middle(t[2], rounds), middle(t[3], rounds), judged, middle(t[4], rounds), middle(more, rounds));
        fflush(stdout);
    }
    for (int i = 0; i < 2; ++i) free(ears[i].frames), ore_session_close(ears[i].session);
    ore_scribe_close(scribe), ore_scribe_model_close(english);
    ore_session_close(s), ore_model_close(voice);
    free(clip);
    return 0;
}
