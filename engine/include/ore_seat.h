// ore_seat.h - a MacBook's three microphones aimed at the usual seat, moment by moment.
//
// Made for whispers beside people who talk. Plain C11, one allocation at open, none after it.
// Input: three microphones at 16 kHz, float, sample by sample together, microphone 1 first
// (places in metres: 0,0  .008,.023  .004,.015, the person in front, y towards them).
// Output: one 16 kHz sound, same length and same timing. It comes at most 2,943 samples (184 ms)
// after its input; ore_seat_flush gives the rest at once.
// Any block sizes give the same sound to the last bit.
#ifndef ORE_SEAT_H
#define ORE_SEAT_H
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

#define ORE_SEAT_BINS 257
#define ORE_SEAT_QUIET_DB (-7.0f)  // ore_seat_left below this: nobody whispered from the seat, use microphone 1

typedef struct ore_seat ore_seat;

// how_heard: NULL for the usual seat (42 cm in front, 36 cm up), or for each bin (k * 31.25 Hz) how the
// taught mouth reaches the three microphones against microphone 1: re, im, re, im, re, im.
ore_seat * ore_seat_open(const float (*how_heard)[6]);
void       ore_seat_close(ore_seat * s);
void       ore_seat_reset(ore_seat * s);  // a new take, same seat

// Takes n samples of each microphone, writes what is ready to out (room for n + 256), returns how many.
int ore_seat_push(ore_seat * s, const float * const mic[3], int n, float * out);
// The rest of the take: at most 3,072 samples. In all exactly as many come out as went in.
int ore_seat_flush(ore_seat * s, float * out);

// How much of 2.5 to 7 kHz is left of microphone 1 after aiming, in the loudest tenth of the moments, dB.
// Ask after flush. Near 0: someone speaks from the seat. Low: only people elsewhere.
float  ore_seat_left(const ore_seat * s);
size_t ore_seat_bytes(void);

#ifdef __cplusplus
}
#endif
#endif