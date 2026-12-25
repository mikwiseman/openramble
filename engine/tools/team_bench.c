// team_bench.c - what it costs to have more than one model read a dictation.
//
//   team-bench VOICE.gguf CLIP.wav [CLIP.wav...] [--ear EAR.gguf] [--third EAR.gguf]
//              [--seconds 5,10,20,30] [--rounds N] [--rest MS] [--cpu]
//
// VOICE is the recognizer the person dictates with. EAR and --third are its
// helpers: a network of ore_ear.h or ore_scribe.h, or another recognizer, which
// stands in for a helper the engine can't run yet. A helper that starts after
// VOICE and can use its words gets them. Every take is made of the clips, joined
// with a little quiet. Prints, for each length of a take:
//
//   how long the person waits, from the key going up to the last model's words:
//     alone         VOICE only, as the app is today
//     in turn       the helpers after it, one by one
//     beside        the helpers start when VOICE has its words, all together
//     at once       everybody starts when the key goes up
//     last piece    the helpers have read all but the last five seconds before
//   the memory of the process after each step, and how much of each model file
//     the system keeps in memory;
//   on a Mac, the energy of one reading, without what the Mac uses anyway;
//   for a network of ore_scribe.h, how long each of its parts takes.
//
// Between two takes it rests as long as --rest says, because a graphics chip that
// has just worked answers faster than one that has slept. The energy is the
// whole Mac's, so nothing else may run meanwhile. No words are printed; that
// every arrangement gives the same words as each model alone is checked.
#include "ore.h"
#include "ore_ear.h"
#include "ore_scribe.h"
#include "tools.h"

#include <fcntl.h>
#include <pthread.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(__APPLE__)
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <pthread/qos.h>
#endif

enum { MAX_READERS = 3, MAX_CLIPS = 64, MAX_LENGTHS = 8, MAX_ROUNDS = 64, RATE = 16000, LAST_PIECE = 5 };

// ---- a model on a thread of its own --------------------------------------------------

typedef struct {
    const char *       name;
    const char *       path;
    ore_model *        model;  // one of the three kinds
    ore_session *      session;
    ore_ear_model *    ear_model;
    ore_ear *          ear;
    ore_scribe_model * scribe_model;
    ore_scribe *       scribe;

    pthread_t       thread;
    pthread_mutex_t lock;
    pthread_cond_t  changed;
    const float *   pcm;
    int             n;
    int             asked, done, quit;
    double          finished;  // now_ms() when the last reading was over
    uint64_t        words;     // a number made from the words of the last reading
    int             expect_gpu;
    const char *    failure;
} reader;

static uint64_t number_of(const char * text) {
    uint64_t h = 1469598103934665603ull;
    for (; text && *text; ++text) h = (h ^ (unsigned char) *text) * 1099511628211ull;
    return h;
}

static void read_now(reader * r, const float * pcm, int n) {
    const ore_status st = r->ear      ? ore_ear_run(r->ear, pcm, n)
                          : r->scribe ? ore_scribe_run(r->scribe, pcm, n, "en")
                                      : ore_run(r->session, pcm, n);
    r->finished         = now_ms();
    const char * text = r->ear ? ore_ear_text(r->ear) : r->scribe ? ore_scribe_text(r->scribe) : ore_text(r->session);
    if (st != ORE_OK) r->failure = "reading failed";
    else if (!text || !text[strspn(text, " \t\r\n\v\f")]) r->failure = "no words to compare";
    else if (r->expect_gpu) {
        ore_scribe_timings took;
        ore_scribe_last_timings(r->scribe, &took);
        if (!took.graphics) r->failure = "fell back to processor";
    }
    r->words = number_of(text);
}

static void * reader_main(void * arg) {
    reader * r = (reader *) arg;
#if defined(__APPLE__)
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
#endif
    pthread_mutex_lock(&r->lock);
    for (;;) {
        while (r->asked == r->done && !r->quit) pthread_cond_wait(&r->changed, &r->lock);
        if (r->quit) break;
        const float * pcm = r->pcm;
        const int     n   = r->n;
        pthread_mutex_unlock(&r->lock);
        read_now(r, pcm, n);
        pthread_mutex_lock(&r->lock);
        r->done = r->asked;
        pthread_cond_broadcast(&r->changed);
    }
    pthread_mutex_unlock(&r->lock);
    return NULL;
}

static void ask(reader * r, const float * pcm, int n) {
    pthread_mutex_lock(&r->lock);
    r->pcm = pcm;
    r->n   = n;
    r->asked++;
    pthread_cond_broadcast(&r->changed);
    pthread_mutex_unlock(&r->lock);
}

static void wait_for(reader * r) {
    pthread_mutex_lock(&r->lock);
    while (r->asked != r->done) pthread_cond_wait(&r->changed, &r->lock);
    pthread_mutex_unlock(&r->lock);
    if (r->failure) {
        fprintf(stderr, "%s: %s\n", r->name, r->failure);
        exit(1);
    }
}

// A helper is of the kind its file is.
static int open_reader(reader * r, const char * name, const char * path, int is_helper, int cpu) {
    const char * err = NULL;
    memset(r, 0, sizeof(*r));
    r->name = name;
    r->path = path;
    if (is_helper) r->ear_model = ore_ear_model_open(path, &err);
    if (is_helper && !r->ear_model) r->scribe_model = ore_scribe_model_open(path, &err);
    if (r->ear_model) {
        ore_ear_model_read_ahead(r->ear_model);
        r->ear = ore_ear_open(r->ear_model, 0);
        if (cpu) ore_ear_set_gpu_enabled(r->ear, 0);
    } else if (r->scribe_model) {
        ore_scribe_model_read_ahead(r->scribe_model);
        r->scribe = ore_scribe_open(r->scribe_model, 0);
        if (cpu) ore_scribe_set_gpu_enabled(r->scribe, 0);
        r->expect_gpu = ore_scribe_uses_gpu(r->scribe);
    } else {
        r->model = ore_model_open(path, &err);
        if (r->model) {
            ore_model_read_ahead(r->model);
            r->session = ore_session_open(r->model, 0);
        }
        if (r->session && cpu) ore_session_set_gpu_enabled(r->session, 0);
    }
    if (!r->ear && !r->scribe && !r->session) {
        fprintf(stderr, "cannot open %s: %s\n", path, err ? err : "no memory");
        return 0;
    }
    pthread_mutex_init(&r->lock, NULL);
    pthread_cond_init(&r->changed, NULL);
    return pthread_create(&r->thread, NULL, reader_main, r) == 0;
}

static void close_reader(reader * r) {
    pthread_mutex_lock(&r->lock);
    r->quit = 1;
    pthread_cond_broadcast(&r->changed);
    pthread_mutex_unlock(&r->lock);
    pthread_join(r->thread, NULL);
    ore_ear_close(r->ear);
    ore_ear_model_close(r->ear_model);
    ore_scribe_close(r->scribe);
    ore_scribe_model_close(r->scribe_model);
    ore_session_close(r->session);
    ore_model_close(r->model);
}

// ---- memory ------------------------------------------------------------------------

// What the system charges the process for, in MB. A mapped model file is not in it.
static double footprint_mb(void) {
#if defined(__APPLE__)
    task_vm_info_data_t    info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t) &info, &count) != KERN_SUCCESS) return 0;
    return (double) info.phys_footprint / 1e6;
#else
    long   total = 0, resident = 0, shared = 0;
    FILE * f = fopen("/proc/self/statm", "r");
    if (!f) return 0;
    const int got = fscanf(f, "%ld %ld %ld", &total, &resident, &shared);
    fclose(f);
    return got == 3 ? (double) (resident - shared) * (double) sysconf(_SC_PAGESIZE) / 1e6 : 0;
#endif
}

// How much of a file is in memory right now, for whoever has it open.
static double cached_mb(const char * path) {
    struct stat st;
    const int   fd = open(path, O_RDONLY);
    if (fd < 0) return 0;
    double mb = 0;
    if (fstat(fd, &st) == 0 && st.st_size > 0) {
        const size_t page = (size_t) sysconf(_SC_PAGESIZE), pages = ((size_t) st.st_size + page - 1) / page;
        void *       map  = mmap(NULL, (size_t) st.st_size, PROT_READ, MAP_SHARED, fd, 0);
        void *       seen = malloc(pages);
        if (map != MAP_FAILED && seen && mincore(map, (size_t) st.st_size, seen) == 0) {
            size_t in = 0;
            for (size_t i = 0; i < pages; ++i) in += ((const unsigned char *) seen)[i] & 1;
            mb = (double) in * (double) page / 1e6;
        }
        free(seen);
        if (map != MAP_FAILED) munmap(map, (size_t) st.st_size);
    }
    close(fd);
    return mb;
}

// ---- energy ------------------------------------------------------------------------

typedef struct { double cpu, gpu, memory; } joules;

#if defined(__APPLE__) && defined(__aarch64__)
// The counters powermetrics reads, through the library it reads them with. That
// library is Apple's own and undocumented, which is why this is a tool for
// measuring and nothing of it is in the engine.
static CFDictionaryRef (*report_channels)(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t);
static CFTypeRef (*report_subscribe)(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
static CFDictionaryRef (*report_sample)(CFTypeRef, CFMutableDictionaryRef, CFTypeRef);
static CFDictionaryRef (*report_delta)(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
static CFStringRef (*channel_name)(CFDictionaryRef);
static CFStringRef (*channel_unit)(CFDictionaryRef);
static int64_t (*channel_value)(CFDictionaryRef, int32_t);
static CFTypeRef              subscription;
static CFMutableDictionaryRef subscribed;

static int energy_open(void) {
    void * lib = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW);
    if (!lib) return 0;
    *(void **) &report_channels  = dlsym(lib, "IOReportCopyChannelsInGroup");
    *(void **) &report_subscribe = dlsym(lib, "IOReportCreateSubscription");
    *(void **) &report_sample    = dlsym(lib, "IOReportCreateSamples");
    *(void **) &report_delta     = dlsym(lib, "IOReportCreateSamplesDelta");
    *(void **) &channel_name     = dlsym(lib, "IOReportChannelGetChannelName");
    *(void **) &channel_unit     = dlsym(lib, "IOReportChannelGetUnitLabel");
    *(void **) &channel_value    = dlsym(lib, "IOReportSimpleGetIntegerValue");
    if (!report_channels || !report_subscribe || !report_sample || !report_delta || !channel_name || !channel_unit ||
        !channel_value) {
        return 0;
    }
    CFDictionaryRef found = report_channels(CFSTR("Energy Model"), NULL, 0, 0, 0);
    if (!found) return 0;
    CFMutableDictionaryRef wanted = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, found);
    CFRelease(found);
    subscription = report_subscribe(NULL, wanted, &subscribed, 0, NULL);
    CFRelease(wanted);
    return subscription && subscribed;
}

static CFDictionaryRef energy_now(void) { return report_sample(subscription, subscribed, NULL); }

static joules energy_between(CFDictionaryRef a, CFDictionaryRef b) {
    joules          j     = { 0, 0, 0 };
    CFDictionaryRef delta = a && b ? report_delta(a, b, NULL) : NULL;
    CFArrayRef      list  = delta ? (CFArrayRef) CFDictionaryGetValue(delta, CFSTR("IOReportChannels")) : NULL;
    for (CFIndex i = 0; list && i < CFArrayGetCount(list); ++i) {
        CFDictionaryRef c = (CFDictionaryRef) CFArrayGetValueAtIndex(list, i);
        char            name[64] = "", unit[16] = "";
        CFStringRef     n = channel_name(c), u = channel_unit(c);
        if (n) CFStringGetCString(n, name, sizeof(name), kCFStringEncodingUTF8);
        if (u) CFStringGetCString(u, unit, sizeof(unit), kCFStringEncodingUTF8);
        const double scale = !strncmp(unit, "mJ", 2) ? 1e-3 : !strncmp(unit, "uJ", 2) ? 1e-6 : 1e-9;
        const double v     = (double) channel_value(c, 0) * scale;
        if (!strcmp(name, "CPU Energy")) j.cpu += v;
        if (!strcmp(name, "GPU Energy")) j.gpu += v;
        if (!strncmp(name, "DRAM", 4)) j.memory += v;
    }
    if (delta) CFRelease(delta);
    return j;
}
#endif

// ---- takes ---------------------------------------------------------------------------

typedef struct { float * pcm; long n; } clip;

// The clips one after another with 0.4 s of quiet between, from `first` on, cut
// at exactly `seconds`. The quiet is a whisper of noise: pure zeros are rare in life.
static clip take_of(const clip * from, int count, int first, int seconds) {
    clip     t    = { NULL, (long) seconds * RATE };
    uint32_t seed = 1;
    long     at   = 0;
    t.pcm         = (float *) malloc(sizeof(float) * (size_t) t.n);
    if (!t.pcm) exit(1);
    for (int i = first; at < t.n; ++i) {
        const clip * c = &from[i % count];
        for (long k = 0; k < c->n && at < t.n; ++k) t.pcm[at++] = c->pcm[k];
        for (long k = 0; k < RATE * 2 / 5 && at < t.n; ++k) {
            seed        = seed * 1664525u + 1013904223u;
            t.pcm[at++] = ((float) (seed >> 16) / 65536.0f - 0.5f) * 2e-4f;
        }
    }
    return t;
}

static void rest(int ms) { if (ms > 0) usleep((useconds_t) ms * 1000); }

// The person speaks. As the app does, twice a second it keeps the graphics chip awake.
static void speak(ore_session * s, int ms) {
    for (; ms > 0; ms -= 500) {
        ore_session_wake_gpu(s);
        rest(ms < 500 ? ms : 500);
    }
}

static double median(double * v, int n) {
    qsort(v, (size_t) n, sizeof(double), cmp_double);
    return n % 2 ? v[n / 2] : (v[n / 2 - 1] + v[n / 2]) / 2;
}

enum { ALONE, IN_TURN, BESIDE, AT_ONCE, LAST_PIECE_ONLY, WAYS };
static const char * const k_ways[WAYS] = { "alone", "in turn", "beside", "at once", "last piece" };

// One key-up. Returns the wait, and in *first the wait for the recognizer.
static double key_up(reader * r, int count, int way, const clip * take, int rest_ms, double * first) {
    speak(r[0].session, rest_ms);
    ore_session_prewarm_gpu(r[0].session);
    rest(40);  // the microphone closes
    const int     n    = (int) take->n;
    const int     last = n < LAST_PIECE * RATE ? n : LAST_PIECE * RATE;
    const double  t0   = now_ms();
    double        end  = 0;
    if (way == AT_ONCE) {
        for (int i = 0; i < count; ++i) ask(&r[i], take->pcm, n);
        for (int i = 0; i < count; ++i) wait_for(&r[i]);
    } else {
        ask(&r[0], take->pcm, n);
        wait_for(&r[0]);
        for (int i = 1; i < count && way != ALONE; ++i) {
            if (way != LAST_PIECE_ONLY) ore_scribe_expect(r[i].scribe, ore_text(r[0].session));
            if (way == LAST_PIECE_ONLY) {
                ask(&r[i], take->pcm + (n - last), last);
            } else {
                ask(&r[i], take->pcm, n);
            }
            if (way == IN_TURN) wait_for(&r[i]);
        }
        for (int i = 1; i < count && way != ALONE; ++i) wait_for(&r[i]);
    }
    for (int i = 0; i < (way == ALONE ? 1 : count); ++i) end = r[i].finished > end ? r[i].finished : end;
    *first = r[0].finished - t0;
    return end - t0;
}

static int numbers(const char * list, int * out, int most) {
    int n = 0;
    while (*list && n < most) {
        char * end = NULL;
        out[n]     = (int) strtol(list, &end, 10);
        if (end == list || out[n] < 1 || out[n] > 60) return 0;
        ++n;
        list = *end == ',' ? end + 1 : end;
    }
    return n;
}

static const char * place_of(const reader * r) {
    if (r->session) return ore_session_kernels(r->session);
    return ore_ear_uses_gpu(r->ear) || ore_scribe_uses_gpu(r->scribe) ? "graphics" : "processor";
}

static void print_memory(const char * step, const reader * r, int count) {
    printf("memory\t%s\t%.0f MB", step, footprint_mb());
    for (int i = 0; i < count; ++i) printf("\t%s file %.0f MB", r[i].name, cached_mb(r[i].path));
    printf("\n");
}

#if defined(__APPLE__) && defined(__aarch64__)
// What the first `count` readers use for one 10-second take: that many readings
// back to back for a few seconds, less what the Mac uses in as many seconds of rest.
static void print_energy(const char * what, reader * r, int count, const clip * take) {
    CFDictionaryRef a = energy_now();
    sleep(4);
    CFDictionaryRef b      = energy_now();
    const joules    still  = energy_between(a, b);
    const double    t0     = now_ms();
    int             rounds = 0;
    while (now_ms() - t0 < 4000) {
        for (int i = 0; i < count; ++i) {
            ask(&r[i], take->pcm, (int) take->n);
            wait_for(&r[i]);
        }
        ++rounds;
    }
    const double    share = (now_ms() - t0) / 4000;
    CFDictionaryRef c     = energy_now();
    const joules    busy  = energy_between(b, c);
    printf("energy\t%s\t%.2f J a take\tprocessor %.2f\tgraphics %.2f\tmemory %.2f\tat rest %.2f W\n", what,
           (busy.cpu + busy.gpu + busy.memory - share * (still.cpu + still.gpu + still.memory)) / rounds,
           (busy.cpu - share * still.cpu) / rounds, (busy.gpu - share * still.gpu) / rounds,
           (busy.memory - share * still.memory) / rounds, (still.cpu + still.gpu + still.memory) / 4);
    CFRelease(a);
    CFRelease(b);
    CFRelease(c);
}
#endif

int main(int argc, char ** argv) {
    const char * voice = NULL, * ear = NULL, * third = NULL;
    int          lengths[MAX_LENGTHS] = { 5, 10, 20, 30 };
    int          n_lengths = 4, rounds = 8, rest_ms = 1000, cpu = 0, n_clips = 0, count = 0;
    clip         clips[MAX_CLIPS];
    reader       r[MAX_READERS];
    for (int i = 1; i < argc; ++i) {
        const char * v = i + 1 < argc ? argv[i + 1] : "";
        if (!strcmp(argv[i], "--ear")) ear = v, ++i;
        else if (!strcmp(argv[i], "--third")) third = v, ++i;
        else if (!strcmp(argv[i], "--seconds")) n_lengths = numbers(v, lengths, MAX_LENGTHS), ++i;
        else if (!strcmp(argv[i], "--rounds")) rounds = atoi(v), ++i;
        else if (!strcmp(argv[i], "--rest")) rest_ms = atoi(v), ++i;
        else if (!strcmp(argv[i], "--cpu")) cpu = 1;
        else if (!voice) voice = argv[i];
        else if (n_clips < MAX_CLIPS) {
            clips[n_clips].pcm = wav_read(argv[i], &clips[n_clips].n);
            if (!clips[n_clips].pcm || clips[n_clips].n < RATE) {
                fprintf(stderr, "cannot read %s (16 kHz WAV, a second or more)\n", argv[i]);
                return 1;
            }
            ++n_clips;
        }
    }
    if (!voice || !n_clips || !n_lengths || rounds < 1 || rounds > MAX_ROUNDS || (!ear && !third)) {
        fprintf(stderr, "usage: team-bench VOICE.gguf CLIP.wav [CLIP.wav...] [--ear EAR.gguf] [--third EAR.gguf]\n"
                        "                  [--seconds 5,10,20,30] [--rounds N] [--rest MS] [--cpu]\n");
        return 2;
    }

    // Each model reads the longest take once before the next one is opened.
    int longest = 0;
    for (int i = 0; i < n_lengths; ++i) longest = lengths[i] > longest ? lengths[i] : longest;
    const clip  whole    = take_of(clips, n_clips, 0, longest);
    const char * paths[] = { voice, ear, third }, * names[] = { "voice", "ear", "third" };
    print_memory("nothing open", r, 0);
    for (int i = 0; i < 3; ++i) {
        if (!paths[i]) continue;
        const double t0 = now_ms();
        if (!open_reader(&r[count], names[i], paths[i], i > 0, cpu)) return 1;
        const double opened = now_ms() - t0;
        ++count;
        ask(&r[count - 1], whole.pcm, (int) whole.n);
        wait_for(&r[count - 1]);
        printf("open\t%s\t%.0f ms\t%s\n", names[i], opened, place_of(&r[count - 1]));
        if (i) printf("kind\t%s\t%s\n", names[i], r[count - 1].scribe ? "scribe" : r[count - 1].ear ? "ear" : "voice");
        print_memory(names[i], r, count);
    }

    for (int i = 1; i < count; ++i) {
        for (int l = 0; l < n_lengths && r[i].scribe; ++l) {
            const clip         t = take_of(clips, n_clips, 0, lengths[l]);
            ore_scribe_timings p;
            ask(&r[0], t.pcm, (int) t.n);
            wait_for(&r[0]);
            for (int told = 0; told < 2; ++told) {
                for (int k = 0; k < 2; ++k) {
                    if (told) ore_scribe_expect(r[i].scribe, ore_text(r[0].session));
                    ask(&r[i], t.pcm, (int) t.n);
                    wait_for(&r[i]);
                }
                ore_scribe_last_timings(r[i].scribe, &p);
                printf("parts\t%s\t%d s\tsound %.0f ms\tencoder %.0f ms\twords %.0f ms\t%d pieces in %d rounds%s\n",
                       r[i].name, lengths[l], p.sound_ms, p.encoder_ms, p.words_ms, p.pieces, p.rounds,
                       told ? ", knowing the recognizer's text" : "");
            }
            free(t.pcm);
        }
    }

    int wrong = 0;
    printf("wait\tseconds\tway\tmodels\tmiddle\tslowest\tof it the recognizer\n");
    for (int l = 0; l < n_lengths; ++l) {
        static double all[WAYS][MAX_READERS + 1][MAX_ROUNDS], own[WAYS][MAX_READERS + 1][MAX_ROUNDS];
        for (int k = 0; k < rounds; ++k) {
            const clip t = take_of(clips, n_clips, k, lengths[l]);
            uint64_t   words[MAX_READERS], ending[MAX_READERS];
            const int  last = t.n < LAST_PIECE * RATE ? (int) t.n : LAST_PIECE * RATE;
            for (int i = 0; i < count; ++i) {
                ask(&r[i], t.pcm + (t.n - last), last);
                wait_for(&r[i]);
                ending[i] = r[i].words;
                ask(&r[i], t.pcm, (int) t.n);
                wait_for(&r[i]);
                words[i] = r[i].words;
            }
            // Every way by turns, so that a Mac that slows down slows all of them.
            for (int j = 0; j < WAYS * count; ++j) {
                const int at = (j + k * count) % (WAYS * count), way = at / count, with = way == ALONE ? 1 : at % count + 1;
                if ((way == ALONE && at % count) || (way != ALONE && with == 1)) continue;
                if (way == BESIDE && with == 2) continue;  // one helper has nobody beside it
                all[way][with][k] = key_up(r, with, way, &t, rest_ms, &own[way][with][k]);
                for (int i = 0; i < with; ++i) {
                    wrong += r[i].words != (way == LAST_PIECE_ONLY && i ? ending[i] : words[i]);
                }
            }
            free(t.pcm);
        }
        for (int with = 1; with <= count; ++with) {
            for (int way = 0; way < WAYS; ++way) {
                if ((way == ALONE) != (with == 1) || (way == BESIDE && with == 2)) continue;
                const double middle = median(all[way][with], rounds);
                printf("wait\t%d\t%s\t%d\t%.0f ms\t%.0f ms\t%.0f ms\n", lengths[l], k_ways[way], with, middle,
                       all[way][with][rounds - 1], median(own[way][with], rounds));
            }
        }
        fflush(stdout);
    }
    printf("words\t%d readings differ from the model alone\n", wrong);
    print_memory("after everything", r, count);

#if defined(__APPLE__) && defined(__aarch64__)
    if (energy_open()) {
        const clip t = take_of(clips, n_clips, 0, 10);
        print_energy("voice", r, 1, &t);
        for (int i = 1; i < count; ++i) print_energy(r[i].name, &r[i], 1, &t);
        print_energy("all in turn", r, count, &t);
        print_energy("voice again", r, 1, &t);
        free(t.pcm);
    } else {
        printf("energy\tthe counters can't be read here\n");
    }
#endif
    for (int i = count - 1; i > 0; --i) {
        close_reader(&r[i]);
        print_memory("one closed", r, i);
    }
    close_reader(&r[0]);
    free(whole.pcm);
    for (int i = 0; i < n_clips; ++i) free(clips[i].pcm);
    return wrong != 0;
}
