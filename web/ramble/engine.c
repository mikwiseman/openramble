// engine.c - what the page calls in the engine.
//
// A browser has no files to map, so the model lies in this module's memory,
// where worker.js put it, and stays there until the tab is closed.
#include "ore.h"

#include <emscripten.h>
#include <stdlib.h>

static ore_model *   model;
static ore_session * session;
static const char *  problem = "";
static float *       samples;

// How often people type a spelling, for English words in a Russian text.
static const unsigned char spelling[] = {
#embed "../../Packages/LocalASR/Sources/LocalASR/Resources/spelling.bin"
};

EMSCRIPTEN_KEEPALIVE void * ramble_room(size_t bytes) { return malloc(bytes); }

// Returns 1 when the engine is ready to hear.
EMSCRIPTEN_KEEPALIVE int ramble_open(const void * bytes, size_t size, int threads) {
    model = ore_model_open_memory(bytes, size, &problem);
    if (!model) return 0;
    session = ore_session_open(model, threads);
    if (!session) problem = "out of memory";
    ore_session_set_spelling(session, spelling, sizeof spelling);
    ore_session_set_crossing_out(session, 1);
    return session != NULL;
}

EMSCRIPTEN_KEEPALIVE const char * ramble_problem(void) { return problem; }

// A place for `count` samples of 16 kHz sound, or NULL when out of memory.
EMSCRIPTEN_KEEPALIVE float * ramble_samples(int count) {
    free(samples);
    samples = (float *) malloc(sizeof(float) * (size_t) (count > 0 ? count : 1));
    return samples;
}

// What was said in them, or NULL when recognition failed.
EMSCRIPTEN_KEEPALIVE const char * ramble_hear(int count) {
    const ore_status status = ore_run(session, samples, count);
    if (status == ORE_OK) return ore_text(session);
    problem = status == ORE_ERR_MEMORY ? "out of memory" : "the sound cannot be recognized";
    return NULL;
}
