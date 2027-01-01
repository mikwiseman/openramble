#include "ore_tone.h"
#include <stdlib.h>
int num(const float *x, int n, float *out) { size_t b=ore_tone_bytes((size_t)n); void*m=malloc(b); ore_tone*t=ore_tone_start(m,b,(size_t)n); ore_tone_result r; int ok=0;
  if(t&&!ore_tone_push(t,x,(size_t)n)&&!ore_tone_finish(t,0,0,0,&r,0)) ok=ore_tone_numbers(t,out); free(m); return ok; }
