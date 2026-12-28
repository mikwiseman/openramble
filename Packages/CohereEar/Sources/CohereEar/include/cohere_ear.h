// cohere_ear.h - a second recognizer that reads the same clip as the first, on
// transcribe.cpp and the graphics processor of an Apple silicon Mac: TheWhisper
// for Russian, and Cohere Transcribe 2.0 for English.
//
// It is asked only for its text. scripts/build-cohere-ear.sh builds it; without
// that, and on Intel, cohere_ear_is_built() is false and nothing can be opened.
//
//   cohere_ear * e = cohere_ear_open("ear.gguf");
//   if (cohere_ear_run(e, samples, count, false, NULL, NULL) == COHERE_EAR_READ) puts(cohere_ear_text(e));
//
// One reader belongs to one thread at a time. Two never read at once.
#ifndef COHERE_EAR_H
#define COHERE_EAR_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct cohere_ear cohere_ear;

typedef enum {
    COHERE_EAR_READ,     // the text is there; "" when the clip is too short for a word
    COHERE_EAR_NOTHING,  // stopped, or it wrote more than anybody can say in that time
    COHERE_EAR_BROKEN,   // no memory, or the graphics processor failed: close it and open another
} cohere_ear_result;

bool cohere_ear_is_built(void);

// Maps the file and has the graphics processor ready. NULL when the file is no
// such model or there is no memory for it. Whether it is the published file is
// the caller's to check, by its hash: a damaged one may end the program.
cohere_ear * cohere_ear_open(const char * path);
void         cohere_ear_close(cohere_ear * ear);

// Reads mono 16 kHz samples in [-1, 1]. `stops` may be NULL; it is asked before
// the sound is looked at and before every piece of a word, and true ends the
// reading. The sound itself is looked at in one go, which nothing interrupts.
//
// TheWhisper looks at half a minute, however short the clip. With `hurries` it looks
// at the shortest of the 10, 15, 20 and 30 s it was taught that holds the clip: less
// exact, and in a third to a half of the time.
cohere_ear_result cohere_ear_run(cohere_ear * ear, const float * samples, int32_t count, bool hurries,
                                 bool (*stops)(void * user), void * user);

// What the last reading heard, "" when it did not end well. Valid until the
// next call on `ear`.
const char * cohere_ear_text(const cohere_ear * ear);

#ifdef __cplusplus
}
#endif
#endif  // COHERE_EAR_H
