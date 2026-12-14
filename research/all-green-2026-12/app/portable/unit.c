/* Linux only test driver. Include the implementation to check individual kernels. */
#include <assert.h>
#include <stdio.h>
#include "speaker.c"

static void test_masks(void) {
    int a, b;
    assert(mask_span(0, 160000, &a, &b) && a == 0 && b == 125);
    assert(mask_span(0, 5600, &a, &b) && a == 0 && b == 5);
    assert(mask_span(0, 32000, &a, &b) && a == 0 && b == 26);
    assert(mask_span(80000, 160000, &a, &b) && a == 63 && b == 125);
    assert(!mask_span(0, 0, &a, &b));
    assert(!mask_span(150000, 160001, &a, &b));
}

/* A tiny NCHW reference, with asymmetric weights, odd dimensions, stride,
   identity residuals, and a negative output that must survive a projection. */
static void test_conv(int kernel, int stride, int residual) {
    enum { F = 3, T = 5, I = 2, O = 64 };
    float x[F*T*I], w[O*I*9], bias[O], out[F*T*O], scratch[32*I*9];
    for (int i = 0; i < F*T*I; ++i) x[i] = (float)(i % 5 - 2);
    for (int i = 0; i < O*I*9; ++i) w[i] = (float)(i % 13 - 6);
    for (int i = 0; i < O; ++i) bias[i] = (float)(i - 40);
    for (int i = 0; i < F*T*O; ++i) out[i] = (float)(i % 7 - 3);
    const Layer l = {{(const unsigned char *)w, NULL}, (const unsigned char *)bias};
    conv(x, out, residual ? out : NULL, F, T, I, O, kernel, stride, residual, l, scratch);

    int dst = 0;
    for (int f = 0; f < F; f += stride)
        for (int t = 0; t < T; t += stride)
            for (int o = 0; o < O; ++o, ++dst) {
                float sum = bias[o];
                for (int i = 0; i < I; ++i)
                    for (int y = 0; y < kernel; ++y)
                        for (int z = 0; z < kernel; ++z) {
                            int fy = f + y - kernel/2, tx = t + z - kernel/2;
                            if (fy >= 0 && fy < F && tx >= 0 && tx < T)
                                sum += x[(fy*T+tx)*I+i] * w[((o*I+i)*kernel+y)*kernel+z];
                        }
                if (residual) sum = fmaxf(0, sum + (float)(dst % 7 - 3));
                assert(out[dst] == sum);
            }
}

static void test_pool(void) {
    static float x[10*125*256];
    float stats[5120];
    x[(4*125+2)*256+6] = 2;
    x[(4*125+3)*256+6] = 4;
    x[(4*125+4)*256+6] = 6;
    x[(4*125+5)*256+6] = 99; /* outside mask */
    unsigned char active[STEPS] = {0, 0, 1, 1, 1};
    pool(x, active, stats);
    assert(stats[6*10+4] == 4 && stats[2560+6*10+4] == 2);
    assert(stats[4*256+6] == 0);
}

/* Speech on both sides of a pause. A single enclosing interval would
   incorrectly let the loud frame in the middle vote for this speaker. */
static void test_pause_mask(void) {
    static float x[10*STEPS*DIM];
    float stats[5120];
    x[0] = 2;
    x[DIM] = 99;
    x[2*DIM] = 6;
    unsigned char active[STEPS];
    const uint32_t ranges[] = {0, 320, 2200, 2560};
    assert(!build_mask((or_speaker_mask){ranges, 1}, WINDOW, active));
    assert(!build_mask((or_speaker_mask){ranges, 2}, 2500, active));
    assert(!build_mask((or_speaker_mask){NULL, 2}, WINDOW, active));
    assert(build_mask((or_speaker_mask){ranges, 2}, WINDOW, active));
    assert(active[0] && !active[1] && active[2]);
    pool(x, active, stats);
    assert(stats[0] == 4 && stats[2560] == sqrtf(8));
}

static void pinned(int smoke) {
    static unsigned char weights[WEIGHT_BYTES];
    static float pcm[WINDOW];
    FILE *f = fopen("weight.bin", "rb");
    assert(f && fread(weights, 1, WEIGHT_BYTES, f) == WEIGHT_BYTES);
    assert(fgetc(f) == EOF && fclose(f) == 0);
    assert(or_speaker_validate(weights, sizeof weights));
    weights[64+16] ^= 1;
    assert(!or_speaker_validate(weights, sizeof weights));
    weights[64+16] ^= 1;
    uint32_t bounds[] = {0, 32000, WINDOW-32000, WINDOW, 0, 32000};
    float out[3*DIM];
    assert(!or_speaker_window(weights, sizeof weights, pcm, WINDOW, bounds, 1, out));
    pcm[0] = NAN;
    assert(!or_speaker_window(weights, sizeof weights, pcm, WINDOW, bounds, 1, out));
    if (!smoke) return;
    /* Two different masks on the same exposed sample, then repeat mask 0.
       No speaker label, identity score or threshold is assumed. */
    f = fopen("take-000.f32", "rb");
    assert(f && fread(pcm, sizeof(float), WINDOW, f) == WINDOW);
    assert(fclose(f) == 0);
    assert(or_speaker_window(weights, sizeof weights, pcm, WINDOW, bounds, 3, out));
    const uint32_t split[] = {0, 16000, 16000, 32000};
    const or_speaker_mask masks[] = {{split, 2}, {bounds+2, 1}, {bounds, 1}};
    float check[3*DIM];
    assert(or_speaker_masks(weights, sizeof weights, pcm, WINDOW, masks, 3, check));
    assert(memcmp(out, check, sizeof out) == 0);
    float diff = 0;
    for (int i = 0; i < DIM; ++i) {
        assert(out[i] == out[i+2*DIM]);
        diff += fabsf(out[i] - out[i+DIM]);
    }
    assert(diff > 1e-4f);
    for (int k = 0; k < 3; ++k) {
        float norm = 0;
        for (int i = 0; i < DIM; ++i) norm += out[k*DIM+i] * out[k*DIM+i];
        assert(fabsf(norm-1) < 1e-4f);
    }
    puts("One real window, distinct masks, exact repeat, normalized rows");
}

int main(int argc, char **argv) {
    test_masks();
    test_conv(3, 1, 1);
    test_conv(3, 2, 0);
    test_conv(1, 2, 0);
    test_pool();
    test_pause_mask();
    static unsigned char empty[WEIGHT_BYTES];
    float pcm[5600] = {0.5f}, out[256] = {0};
    uint32_t range[] = {0, 5600};
    assert(!or_speaker_window(NULL, 0, pcm, 5600, range, 1, out));
    assert(!or_speaker_window(empty, sizeof empty, pcm, 5600, range, 1, out));
    puts("mask, convolution, projection, residual, pooling and bad model tests passed");
    if (argc > 1) pinned(strcmp(argv[1], "--c-only") == 0);
    return 0;
}
