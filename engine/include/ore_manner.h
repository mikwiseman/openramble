/* How a take was said, next to how this person usually says things on this
   microphone. It names a sound ("raised voice") and never a feeling.
   Plain C99, no memory of its own, nothing kept but the numbers of the last takes. */
#ifndef ORE_MANNER_H
#define ORE_MANNER_H
#include "ore_tone.h"
#ifdef __cplusplus
extern "C" {
#endif

enum {
    ORE_MANNER_KEPT = 30,  /* so many takes make the usual */
    ORE_MANNER_LEAST = 5   /* with fewer there is no usual yet, and no mark */
};
enum { ORE_MANNER_RAISED = 1u };

/* Start it with zeros. One for each person and microphone. */
typedef struct {
    float takes[ORE_MANNER_KEPT][ORE_TONE_NUMBERS];
    int32_t count, next;
} ore_manner_usual;

/* Take the numbers of one more take in. The oldest goes. */
void ore_manner_keep(ore_manner_usual *usual, const float numbers[ORE_TONE_NUMBERS]);
/* The middle of every number over the kept takes. 0 while there are too few. */
int ore_manner_middle(const ore_manner_usual *usual, float out[ORE_TONE_NUMBERS]);
/* How far a take is from the usual, as the net sees it. Above 0 it is a raised voice. */
float ore_manner_raised(const float middle[ORE_TONE_NUMBERS], const float numbers[ORE_TONE_NUMBERS]);
/* The marks of a take, or 0. Ask before the take itself is kept. */
uint32_t ore_manner_marks(const ore_manner_usual *usual, const float numbers[ORE_TONE_NUMBERS]);

#ifdef __cplusplus
}
#endif
#endif
