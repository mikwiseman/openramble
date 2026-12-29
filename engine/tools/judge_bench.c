// judge_bench.c - how long a person waits for the words of a whisper.
//
//   judge-bench ENGLISH.gguf CLIP.wav [--voice VOICE.gguf] [--lips LIPS.gguf]
//               [--seconds 3,5,8,12] [--rounds N] [--noisy] [--cpu]
//
// ENGLISH is the second model for English (ore_scribe.h), VOICE the first one, LIPS the lip
// reader. A take is the clip's first seconds. It does what the app does where the camera saw
// the person whisper (LipListeners in DictationCore). When the key comes up, the lips read
// the rest of their film and search for a sentence, on a thread of their own. Meanwhile the
// first model reads the take, then the English one, which reads it again while it follows a
// voice, for which its Voice Lock file has to lie beside it. When both are through, the
// English model goes back to the plain sound and weighs four sentences, and so do the lips.
//
// `lips` is when they had their sentence, `wait` is when all was done, both from the key.
// Without LIPS the wait is that of the ears alone.
//
// Sentences that agree cost nothing, so three of them get other words here: two words in
// the wrong place, a wrong end, both. --noisy lays noise as loud as the voice over the
// clip: an unsure model takes longer. The voice and the film are made up, and the lips take
// four steps for each second, more than people need. No words are printed.
#include "ore.h"
#include "ore_lips.h"
#include "ore_scribe.h"
#include "tools.h"

#include <math.h>
#include <pthread.h>

enum { SENTENCES = 4, STEPS = 4096, LONGEST = 4096, WORDS = 512, MAX_ROUNDS = 64 };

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
            if (k != 2 && n > 3 && (i == n / 3 || i == n / 3 + 1)) from = 2 * (n / 3) + 1 - i;
            if (k >= 2 && i >= n - n / 4) from = 2 * n - n / 4 - 1 - i;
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

// The lips of one take. Each half is run on a thread of its own.
typedef struct {
    ore_lips * lips;
    uint8_t *  film;
    float *    logp;
    int        frames, pieces, ok;
    int        root;
    double     key, ready;
} film_take;

enum { WIDE = 10, PIXELS = 96 * 96, MOST_SECONDS = 30 };

static void * read_the_lips(void * user) {
    film_take * f = (film_take *) user;
    int         at[WIDE], next[WIDE];
    f->ok = ore_lips_finish(f->lips, NULL) == ORE_OK && ore_lips_next(f->lips, -1, 2, f->logp, &f->root) == ORE_OK;
    for (int i = 0; i < WIDE; ++i) at[i] = f->root;
    for (int p = 0; f->ok && p < f->pieces; ++p) {
        for (int i = 0; i < WIDE; ++i) next[i] = 4 + i + p;
        f->ok = ore_lips_next_many(f->lips, WIDE, at, next, f->logp, at) == ORE_OK;
    }
    f->ready = now_ms() - f->key;
    return NULL;
}

static void * weigh_by_the_lips(void * user) {
    film_take * f = (film_take *) user;
    int         parents[ORE_LIPS_MAX_NEXT], tokens[ORE_LIPS_MAX_NEXT];
    const int   most = SENTENCES * f->pieces < ORE_LIPS_MAX_NEXT ? SENTENCES * f->pieces : ORE_LIPS_MAX_NEXT;
    for (int n = 0; n < most; ++n) {
        parents[n] = n % f->pieces ? ore_lips_next_node(f->lips) + n - 1 : f->root;
        tokens[n]  = 40 + n / f->pieces + n % f->pieces;
    }
    f->ok = f->ok && ore_lips_next_many(f->lips, most, parents, tokens, f->logp, NULL) == ORE_OK;
    return NULL;
}

static double middle(double * v, int n) {
    qsort(v, (size_t) n, sizeof(*v), cmp_double);
    return v[n / 2];
}

int main(int argc, char ** argv) {
    const char * paths[2], * lengths = "3,5,8,12", * error = NULL, * voice_path = NULL, * lips_path = NULL;
    int          n_paths = 0, rounds = 7, cpu = 0, noisy = 0;
    for (int i = 1; i < argc; ++i) {
        if (!strcmp(argv[i], "--seconds") && i + 1 < argc) lengths = argv[++i];
        else if (!strcmp(argv[i], "--rounds") && i + 1 < argc) rounds = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--voice") && i + 1 < argc) voice_path = argv[++i];
        else if (!strcmp(argv[i], "--lips") && i + 1 < argc) lips_path = argv[++i];
        else if (!strcmp(argv[i], "--cpu")) cpu = 1;
        else if (!strcmp(argv[i], "--noisy")) noisy = 1;
        else if (n_paths < 2 && argv[i][0] != '-') paths[n_paths++] = argv[i];
        else n_paths = 3;
    }
    if (n_paths != 2 || rounds < 1 || rounds > MAX_ROUNDS) {
        fprintf(stderr, "usage: judge-bench ENGLISH.gguf CLIP.wav [--voice VOICE.gguf] [--lips LIPS.gguf]\n"
                        "                   [--seconds 3,5,8,12] [--rounds N] [--noisy] [--cpu]\n");
        return 2;
    }
    long               n       = 0;
    float *            clip    = wav_read(paths[1], &n);
    ore_scribe_model * english = ore_scribe_model_open(paths[0], &error);
    ore_scribe *       scribe  = english ? ore_scribe_open(english, 0) : NULL;
    static char        sentence[SENTENCES][LONGEST];
    static float       chances[SENTENCES][WORDS];
    ore_model *        first   = voice_path ? ore_model_open(voice_path, &error) : NULL;
    ore_session *      ear     = first ? ore_session_open(first, 0) : NULL;
    ore_lips_model *   reader  = lips_path ? ore_lips_model_open(lips_path, &error) : NULL;
    film_take          film    = { 0 };
    film.lips = reader ? ore_lips_open(reader, 0) : NULL;
    if (!clip || !scribe || (voice_path && !ear) || (lips_path && !film.lips)) {
        fprintf(stderr, "can't open one of the files: %s\n", error ? error : "?");
        return 1;
    }
    if (film.lips) {
        const size_t most = (size_t) MOST_SECONDS * 25u * PIXELS;
        film.film = (uint8_t *) malloc(most);
        film.logp = (float *) malloc((size_t) ORE_LIPS_MAX_NEXT * (size_t) ore_lips_model_vocab(reader) * sizeof(float));
        if (!film.film || !film.logp) return 1;
        for (size_t i = 0; i < most; ++i) film.film[i] = (uint8_t) ((i * 37u + 13u) & 255u);
        if (cpu) ore_lips_set_gpu_enabled(film.lips, 0);
    }
    if (ear && cpu) ore_session_set_gpu_enabled(ear, 0);
    if (noisy) add_noise(clip, n);
    static float voice[256], likeness[STEPS][4];
    const int    follows = ore_scribe_model_has_lock(english);
    for (int i = 0; i < 256; ++i) voice[i] = i % 3 ? 0.06f : -0.06f;
    for (int i = 0; i < STEPS; ++i) likeness[i][0] = likeness[i][1] = 0.5f, likeness[i][3] = 1;
    if (cpu) ore_scribe_set_gpu_enabled(scribe, 0);
    if (follows) ore_scribe_warm_lock(scribe, voice);
    else printf("no Voice Lock file beside the model, so nothing is read while it follows a voice\n");
    printf("milliseconds, the middle one of %d rounds, on the %s\n", rounds, ore_scribe_uses_gpu(scribe) ? "graphics chip" : "processor");
    printf("%8s %6s %6s %6s %6s %6s %6s %6s %7s\n", "seconds", "words", "first", "read", "follow", "lips", "judge", "wait", "rounds");
    for (const char * p = lengths; *p;) {
        char *       end;
        const double seconds = strtod(p, &end);
        if (end == p) break;
        p = *end == ',' ? end + 1 : end;
        const int take = (int) (seconds * 16000 < (double) n ? seconds * 16000 : (double) n);
        const int steps = take / 1280 + 1 < STEPS ? take / 1280 + 1 : STEPS;
        double    heard[MAX_ROUNDS], read[MAX_ROUNDS], follow[MAX_ROUNDS], lips[MAX_ROUNDS], judge[MAX_ROUNDS], all[MAX_ROUNDS];
        int       n_words = 0, judged = 0;
        for (int r = -1; r < rounds; ++r) {  // the first round warms up
            const int at = r < 0 ? 0 : r;
            pthread_t meanwhile;
            film.ok = 1, film.ready = 0;
            if (film.lips) {  // the pictures up to here were read while the key was held
                film.frames = take / 640 < MOST_SECONDS * 25 ? take / 640 : MOST_SECONDS * 25;
                film.pieces = take / 4000 < ORE_LIPS_MAX_NEXT ? take / 4000 : ORE_LIPS_MAX_NEXT;
                if (ore_lips_begin(film.lips) != ORE_OK) return 1;
                for (int i = 0; i < film.frames; ++i) {
                    const uint8_t * picture = film.film + (size_t) i * PIXELS;
                    if (ore_lips_feed(film.lips, picture, picture, 1) != ORE_OK) return 1;
                }
            }
            const double key = film.key = now_ms();
            if (film.lips && pthread_create(&meanwhile, NULL, read_the_lips, &film)) return 1;
            if (ear && ore_run(ear, clip, take) != ORE_OK) return 1;
            double t0 = now_ms();
            heard[at] = t0 - key;
            if (ore_scribe_run(scribe, clip, take, "en") != ORE_OK) return 1;
            read[at] = now_ms() - t0;
            snprintf(sentence[0], LONGEST, "%s", ore_scribe_text(scribe));
            other_words(sentence);
            ore_scribe_opinion o[SENTENCES];
            memset(o, 0, sizeof(o));
            for (int i = 0; i < SENTENCES; ++i) o[i].sentence = sentence[i], o[i].chances = chances[i], o[i].most = WORDS;
            follow[at] = 0;
            t0 = now_ms();
            if (follows) {
                ore_scribe_set_speaker_cond(scribe, voice, likeness[0], steps);
                ore_scribe_expect(scribe, sentence[0]);
                if (ore_scribe_run(scribe, clip, take, "en") != ORE_OK) return 1;
                follow[at] = now_ms() - t0;
            }
            if (film.lips && pthread_join(meanwhile, NULL)) return 1;
            lips[at] = film.ready;
            t0       = now_ms();
            if (film.lips && pthread_create(&meanwhile, NULL, weigh_by_the_lips, &film)) return 1;
            if (follows) {
                ore_scribe_set_speaker_cond(scribe, NULL, NULL, 0);
                if (ore_scribe_encode(scribe, clip, take) != ORE_OK) return 1;
            }
            if (ore_scribe_judge(scribe, "en", o, SENTENCES) != ORE_OK) return 1;
            if (film.lips && pthread_join(meanwhile, NULL)) return 1;
            if (!film.ok) return 1;
            judge[at] = now_ms() - t0;
            all[at]   = now_ms() - key;
            ore_scribe_timings told;
            ore_scribe_last_timings(scribe, &told);
            judged  = told.judge_rounds;
            n_words = o[0].n_words;
        }
        printf("%8.1f %6d %6.0f %6.0f %6.0f %6.0f %6.0f %6.0f %7d\n", take / 16000.0, n_words, middle(heard, rounds), middle(read, rounds),
               middle(follow, rounds), middle(lips, rounds), middle(judge, rounds), middle(all, rounds), judged);
        fflush(stdout);
    }
    ore_scribe_close(scribe), ore_scribe_model_close(english);
    if (ear) ore_session_close(ear), ore_model_close(first);
    if (film.lips) ore_lips_close(film.lips), ore_lips_model_close(reader);
    free(film.film), free(film.logp), free(clip);
    return 0;
}
