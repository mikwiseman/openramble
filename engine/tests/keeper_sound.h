// The test's sound, the same on every machine: integers only, no library noise.
// Somebody near the laptop (bursts of hiss between 1 and 5 kHz, four a second),
// somebody far away (a buzz that comes and goes), three microphones, 5 seconds.
#include <stdint.h>
#define SOUND_N 80000
static uint32_t sound_seed;
static int32_t sound_rand(void) { sound_seed = sound_seed*1664525u + 1013904223u; return (int32_t)(sound_seed >> 16) - 32768; }
static void sound_make(float out[3][SOUND_N]) {
    static int32_t near_[SOUND_N + 16], far_[SOUND_N + 16]; sound_seed = 1; int32_t a = 0, b = 0; uint32_t phase = 0;
    for (int i = 0; i < SOUND_N + 16; i++) {
        int32_t x = sound_rand(), t = i % 4000, up = t < 400 ? t : t < 2000 ? 400 : t < 2400 ? 2400 - t : 0;
        near_[i] = (x - a)/2*up/400/4; a = x;                       // hiss, 4 bursts a second
        phase += 145u*268435u + (uint32_t)(i/16000)*3000000u; int32_t s = (int32_t)(phase >> 16) - 32768; b += (s - b)/6;
        far_[i] = (i/9000) % 3 == 1 ? 0 : b/5;                       // a buzz with pauses
    }
    for (int i = 0; i < SOUND_N; i++) for (int m = 0; m < 3; m++)    // the near one arrives at the microphones 0, 1, 0 steps later, the far one 0, 0, 1
        out[m][i] = (float)(near_[i + 8 - (m == 1)]*(m == 2 ? 15 : 16)/16 + far_[i + 8 - (m == 2)] + sound_rand()/256)/32768.f;
}
