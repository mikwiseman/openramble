// Fixed 107-language classifier. One caller per instance.
#ifndef ORE_LID_H
#define ORE_LID_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct ore_lid ore_lid;
// Checks the pin before reading any tensors. Copies all needed weights.
ore_lid * ore_lid_open(const uint8_t * bytes, size_t count);
void ore_lid_close(ore_lid * lid);
// Mono 16 kHz, one to three seconds. Returns 1 on success. Scores are in
// label order, before log-softmax. No sound is kept between calls.
int ore_lid_scores(ore_lid * lid, const float * pcm, int count, float scores[107]);

#ifdef __cplusplus
}
#endif
#endif
