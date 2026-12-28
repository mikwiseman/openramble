// The recognizer behind cohere_ear.h, on the C interface of transcribe.cpp.
// scripts/build-cohere-ear.sh compiles it into the framework.
//
// How it reads was measured with exactly these settings: the whole clip at
// once, English, every word as it was said, with the times of the words, on the
// graphics processor. Another setting is another recognizer and is measured
// again. The times are not used, but what looks for them runs beside the rest.
//
// The one for Russian is of the Whisper family and has settings of its own: its
// text alone, the likeliest word every time, and never a second try.
#include "cohere_ear.h"
#include "transcribe.h"
#include "transcribe/whisper.h"

#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

struct cohere_ear {
    struct transcribe_model *   model;
    struct transcribe_session * session;
    bool (*stops)(void * user);
    void *       user;
    int32_t      asks_left;
    bool         is_whisper;
    char *       text;
    cohere_ear * next;
};

// Held by whoever opens, closes or reads.
static pthread_mutex_t at_work = PTHREAD_MUTEX_INITIALIZER;
static cohere_ear *    open_ears;
static atomic_bool     is_ending;

// Asked before every piece of a word, and a few times besides.
static bool is_stopped(void * user) {
    cohere_ear * ear = user;
    return atomic_load(&is_ending) || --ear->asks_left < 0 || (ear->stops && ear->stops(ear->user));
}

static void give_back(cohere_ear * ear) {
    transcribe_session_free(ear->session);
    transcribe_model_free(ear->model);
}

// ggml ends the program with a crash report when a model is still open as it
// exits. So a reading that is going on is stopped, every model is closed, and
// nothing begins any more: the lock is kept.
static void end(void) {
    atomic_store(&is_ending, true);
    pthread_mutex_lock(&at_work);
    for (cohere_ear * ear = open_ears; ear; ear = ear->next) give_back(ear);
}

// The library's messages would go to the error output.
static void say_nothing(transcribe_log_level level, const char * message, void * user) {
    (void) level, (void) message, (void) user;
}

static void begin(void) { transcribe_log_set(say_nothing, NULL); }

bool cohere_ear_is_built(void) { return true; }

cohere_ear * cohere_ear_open(const char * path) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, begin);

    cohere_ear * ear = calloc(1, sizeof *ear);
    if (!ear) return NULL;

    struct transcribe_model_load_params model;
    transcribe_model_load_params_init(&model);
    model.backend = TRANSCRIBE_BACKEND_METAL;
    struct transcribe_session_params session;
    transcribe_session_params_init(&session);

    pthread_mutex_lock(&at_work);
    if (transcribe_model_load_file(path, &model, &ear->model) != TRANSCRIBE_OK ||
        transcribe_session_init(ear->model, &session, &ear->session) != TRANSCRIBE_OK) {
        give_back(ear);
        free(ear);
        ear = NULL;
    } else {
        // Behind the first model, and with that before ggml's own end.
        static bool is_registered;
        if (!is_registered) is_registered = atexit(end) == 0;
        transcribe_set_abort_callback(ear->session, is_stopped, ear);
        ear->is_whisper = transcribe_model_accepts_ext_kind(ear->model, TRANSCRIBE_EXT_SLOT_RUN,
                                                            TRANSCRIBE_EXT_KIND_WHISPER_RUN);
        ear->next = open_ears;
        open_ears = ear;
    }
    pthread_mutex_unlock(&at_work);
    return ear;
}

void cohere_ear_close(cohere_ear * ear) {
    if (!ear) return;
    pthread_mutex_lock(&at_work);
    for (cohere_ear ** p = &open_ears; *p; p = &(*p)->next) {
        if (*p == ear) {
            *p = ear->next;
            give_back(ear);
            free(ear->text);
            free(ear);
            break;
        }
    }
    pthread_mutex_unlock(&at_work);
}

cohere_ear_result cohere_ear_run(cohere_ear * ear, const float * samples, int32_t count, bool hurries,
                                 bool (*stops)(void * user), void * user) {
    if (!ear) return COHERE_EAR_BROKEN;
    struct transcribe_run_params run;
    transcribe_run_params_init(&run);
    run.language         = "en";
    run.timestamps       = TRANSCRIBE_TIMESTAMPS_WORD;
    run.transcript_style = TRANSCRIBE_TRANSCRIPT_STYLE_VERBATIM;
    // Whisper's own recipe reads a clip it is unsure of again with chance in it, and
    // calls quiet speech silence. Whether its words count is decided elsewhere.
    struct transcribe_whisper_run_ext whisper;
    if (ear->is_whisper) {
        transcribe_whisper_run_ext_init(&whisper);
        whisper.temperature_inc         = 0;
        whisper.compression_ratio_thold = TRANSCRIBE_WHISPER_THOLD_DISABLED;
        whisper.logprob_thold           = TRANSCRIBE_WHISPER_LOGPROB_DISABLED;
        whisper.no_speech_thold         = TRANSCRIBE_WHISPER_THOLD_DISABLED;
        run.language                    = "ru";
        run.timestamps                  = TRANSCRIBE_TIMESTAMPS_NONE;
        run.transcript_style            = TRANSCRIBE_TRANSCRIPT_STYLE_DEFAULT;
        run.family                      = &whisper.ext;
    }

    pthread_mutex_lock(&at_work);
    free(ear->text);
    ear->text                = NULL;
    cohere_ear_result result = COHERE_EAR_READ;
    // A tenth of a second holds no word, and less than two hundredths is an
    // error to the library.
    if (count >= 1600) {
        ear->stops                     = stops;
        ear->user                      = user;
        // Nobody says sixteen pieces a second. In a pause full of other
        // people's voices this kind of network can begin to repeat itself, and
        // then it writes many more and none that count.
        ear->asks_left                 = 40 + count / 1000;
        // The library gives a clip the shortest window that holds it
        // (6-short-window.patch), and silence behind it makes that the whole one.
        const int32_t half_a_minute = 30 * 16000;
        float *       filled        = NULL;
        if (ear->is_whisper && !hurries && count < half_a_minute) {
            filled = calloc(half_a_minute, sizeof *filled);
            if (filled) {
                memcpy(filled, samples, count * sizeof *samples);
                samples = filled;
                count   = half_a_minute;
            }
        }
        const transcribe_status status = transcribe_run(ear->session, samples, count, &run);
        free(filled);
        ear->stops                     = NULL;
        ear->user                      = NULL;
        if (status == TRANSCRIBE_OK) {
            const char * text = transcribe_full_text(ear->session);
            ear->text         = strdup(text ? text : "");
            if (!ear->text) result = COHERE_EAR_BROKEN;
        } else if (status == TRANSCRIBE_ERR_ABORTED || status == TRANSCRIBE_ERR_OUTPUT_TRUNCATED) {
            result = COHERE_EAR_NOTHING;
        } else {
            result = COHERE_EAR_BROKEN;
        }
    }
    pthread_mutex_unlock(&at_work);
    return result;
}

const char * cohere_ear_text(const cohere_ear * ear) { return ear && ear->text ? ear->text : ""; }
