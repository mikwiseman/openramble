// Stock tables used by Voice on desktop. Compile the unchanged reductions
// from the same source as Apple, under distinct table names. The accelerated
// tables remain available to the optional readers and the speed probe.
#include "ore_base.h"
#if ORE_DESKTOP_X86 && defined(ORE_SEPARATE_HELPERS)
#undef ORE_DESKTOP_X86
#define ORE_DESKTOP_X86 0
#define ore_kernels_avx2 ore_voice_avx2
#define ore_kernels_avx512 ore_voice_avx512
#define ore_kernels_avx512_f256 ore_voice_avx512_f256
#include "ore_kernels_avx2.c"
#endif
