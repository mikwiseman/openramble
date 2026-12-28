// What stands in for the recognizer where it was not built: a checkout in which
// scripts/build-cohere-ear.sh has not run, and the Intel half of the app.
#include "cohere_ear.h"

#include <stddef.h>

bool cohere_ear_is_built(void) { return false; }

cohere_ear * cohere_ear_open(const char * path) {
    (void) path;
    return NULL;
}

void cohere_ear_close(cohere_ear * ear) { (void) ear; }

cohere_ear_result cohere_ear_run(cohere_ear * ear, const float * samples, int32_t count, bool hurries,
                                 bool (*stops)(void * user), void * user) {
    (void) ear, (void) samples, (void) count, (void) hurries, (void) stops, (void) user;
    return COHERE_EAR_BROKEN;
}

const char * cohere_ear_text(const cohere_ear * ear) {
    (void) ear;
    return "";
}
