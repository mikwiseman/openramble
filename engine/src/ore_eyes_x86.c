// Dispatch stays at the x86-64 baseline, including in a build with AVX2 kernels.
#include "ore_eyes_internal.h"

#if ORE_X86
extern const ore_eyes_f32_ops ore_eyes_ops_x86_sse2;
#if !defined(_MSC_VER) || defined(__AVX2__)
extern const ore_eyes_f32_ops ore_eyes_ops_x86_avx2;

#if defined(_MSC_VER)
#include <intrin.h>
static void eyes_x86_cpuid(unsigned leaf, unsigned sub, unsigned out[4]) {
    int r[4];
    __cpuidex(r, (int) leaf, (int) sub);
    for (int i = 0; i < 4; ++i) out[i] = (unsigned) r[i];
}
static unsigned eyes_x86_xcr0(void) { return (unsigned) _xgetbv(0); }
#else
#include <cpuid.h>
static void eyes_x86_cpuid(unsigned leaf, unsigned sub, unsigned out[4]) {
    out[0] = out[1] = out[2] = out[3] = 0;
    __get_cpuid_count(leaf, sub, &out[0], &out[1], &out[2], &out[3]);
}
static unsigned eyes_x86_xcr0(void) {
    unsigned eax, edx;
    __asm__ volatile(".byte 0x0f, 0x01, 0xd0" : "=a"(eax), "=d"(edx) : "c"(0));
    (void) edx;
    return eax;
}
#endif

static int eyes_x86_has_avx2_fma(void) {
    unsigned r[4];
    eyes_x86_cpuid(0, 0, r);
    if (r[0] < 7) return 0;
    eyes_x86_cpuid(1, 0, r);
    const unsigned osxsave = (r[2] >> 27) & 1u;
    const unsigned avx     = (r[2] >> 28) & 1u;
    const unsigned fma     = (r[2] >> 12) & 1u;
    if (!osxsave || !avx || !fma) return 0;
    if ((eyes_x86_xcr0() & 6u) != 6u) return 0;
    eyes_x86_cpuid(7, 0, r);
    return (int) ((r[1] >> 5) & 1u);
}
#endif

const ore_eyes_f32_ops * ore_eyes_x86_ops_pick(void) {
#if !defined(_MSC_VER) || defined(__AVX2__)
    if (eyes_x86_has_avx2_fma()) return &ore_eyes_ops_x86_avx2;
#endif
    return &ore_eyes_ops_x86_sse2;
}

const ore_eyes_f32_ops * ore_eyes_x86_ops_named(const char * name) {
    if (!name) return NULL;
    if (strcmp(name, "x86_sse2") == 0) return &ore_eyes_ops_x86_sse2;
#if !defined(_MSC_VER) || defined(__AVX2__)
    if (strcmp(name, "x86_avx2") == 0 && eyes_x86_has_avx2_fma()) return &ore_eyes_ops_x86_avx2;
#endif
    return NULL;
}

#else

const ore_eyes_f32_ops * ore_eyes_x86_ops_pick(void) {
    return NULL;
}

const ore_eyes_f32_ops * ore_eyes_x86_ops_named(const char * name) {
    (void) name;
    return NULL;
}

#endif  // ORE_X86
