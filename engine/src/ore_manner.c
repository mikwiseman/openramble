/* ore_manner.c - A take next to the person's usual. Lessons and counts:
   research/how-it-sounds-2027-01/README.md */
#include "ore_manner.h"
#include "ore_manner_net.h"
#include <math.h>
#include <string.h>

void ore_manner_keep(ore_manner_usual *usual, const float numbers[ORE_TONE_NUMBERS]) {
    int i;
    if (!usual || !numbers) return;
    for (i = 0; i < ORE_TONE_NUMBERS; ++i) if (!isfinite(numbers[i])) return;
    if (usual->next < 0 || usual->next >= ORE_MANNER_KEPT) usual->next = 0;
    memcpy(usual->takes[usual->next], numbers, sizeof(usual->takes[0]));
    usual->next = (usual->next + 1) % ORE_MANNER_KEPT;
    if (usual->count < ORE_MANNER_KEPT) ++usual->count;
}

int ore_manner_middle(const ore_manner_usual *usual, float out[ORE_TONE_NUMBERS]) {
    float column[ORE_MANNER_KEPT];
    int i, j, k, n;
    if (!usual || !out || usual->count < ORE_MANNER_LEAST) return 0;
    n = usual->count < ORE_MANNER_KEPT ? usual->count : ORE_MANNER_KEPT;
    for (i = 0; i < ORE_TONE_NUMBERS; ++i) {
        for (j = 0; j < n; ++j) {
            float v = usual->takes[j][i];
            for (k = j; k > 0 && column[k - 1] > v; --k) column[k] = column[k - 1];
            column[k] = v;
        }
        out[i] = .5f * (column[(n - 1) / 2] + column[n / 2]);
    }
    return 1;
}

float ore_manner_raised(const float middle[ORE_TONE_NUMBERS], const float numbers[ORE_TONE_NUMBERS]) {
    float x[ORE_TONE_NUMBERS], sum = k_raised_line;
    int i, j;
    for (i = 0; i < ORE_TONE_NUMBERS; ++i) {
        x[i] = (numbers[i] - middle[i]) * k_raised_scale[i];
        x[i] = x[i] < -6.f ? -6.f : x[i] > 6.f ? 6.f : x[i];
    }
    for (j = 0; j < ORE_RAISED_CELLS; ++j) {
        float cell = k_raised_cell_bias[j];
        for (i = 0; i < ORE_TONE_NUMBERS; ++i) cell += x[i] * k_raised_in[j][i];
        if (cell > 0) sum += cell * k_raised_out[j];
    }
    return sum;
}

uint32_t ore_manner_marks(const ore_manner_usual *usual, const float numbers[ORE_TONE_NUMBERS]) {
    float middle[ORE_TONE_NUMBERS];
    if (!numbers || !ore_manner_middle(usual, middle)) return 0;
    return ore_manner_raised(middle, numbers) > 0 ? ORE_MANNER_RAISED : 0;
}
