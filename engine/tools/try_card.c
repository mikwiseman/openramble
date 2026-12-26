// try-card - does this computer's graphics card write the same words, and how fast?
//
//   try-card MODEL.gguf CLIP.wav
//
// Reads 2, 8 and 30 seconds made of CLIP (16 kHz) with the processor and with
// the graphics card and prints the times and whether the words agree. Prints
// no words, so what it shows can be passed on whatever the clip says.
#include "graphics.h"

ore_session * ore_session_open_kernels(const ore_model * model, int threads, const char * kernels);

#define REPS 5

// The middle of REPS runs after one that isn't counted.
static double middle(ore_session * s, const float * clip, long n, ore_timings * parts) {
    double all[REPS];
    for (int r = -1; r < REPS; ++r) {
        const double t = now_ms();
        if (ore_run(s, clip, (int) n) != ORE_OK) return -1;
        if (r >= 0) all[r] = now_ms() - t;
    }
    ore_last_timings(s, parts);
    qsort(all, REPS, sizeof *all, cmp_double);
    return all[REPS / 2];
}

int main(int argc, char ** argv) {
    if (argc != 3) {
        fprintf(stderr, "usage: try-card MODEL.gguf CLIP.wav\n");
        return 2;
    }
    long    n   = 0;
    float * pcm = wav_read(argv[2], &n);
    if (!pcm || n < 1600) {
        fprintf(stderr, "cannot read %s (a WAV of 16,000 samples a second)\n", argv[2]);
        return 1;
    }
    if (!graphics_open()) {
        printf("no usable graphics card: the engine would stay on the processor\n");
        return 1;
    }
    const char * why = "";
    ore_model *  m   = ore_model_open(argv[1], &why);
    if (!m) {
        fprintf(stderr, "cannot open the model: %s\n", why);
        return 1;
    }
    const char *  processor = ore_processor_kernels();
    ore_session * cpu       = ore_session_open_kernels(m, 0, processor);
    const double  t0        = now_ms();
    ore_session * card      = ore_session_open_kernels(m, 0, "vulkan");
    const double  opened    = now_ms() - t0;
    if (!cpu || !card) {
        printf("%s: the card can't hold the model, the engine would stay on the processor\n", ore_graphics_name());
        return 1;
    }
    printf("card: %s\nprocessor: %s, %d threads\nweights to the card: %.0f ms\n", ore_graphics_name(), processor,
           ore_session_threads(cpu), opened);
    printf("seconds of speech | processor ms | card ms (encoder) | same words\n");
    static const double lengths[] = { 2, 8, 30 };
    for (int i = 0; i < 3; ++i) {
        long         len  = 0;
        float *      clip = clip_of(pcm, n, lengths[i], &len);
        ore_timings  a, b;
        const double slow = middle(cpu, clip, len, &a), fast = middle(card, clip, len, &b);
        printf("%17.0f | %12.0f | %7.0f (%.0f) | %s\n", lengths[i], slow, fast, b.encode_ms,
               strcmp(ore_text(cpu), ore_text(card)) ? "no" : "yes");
        free(clip);
    }
    if (strcmp(ore_session_kernels(card), "vulkan")) printf("the card failed on the way and the processor took over\n");
    ore_session_close(card);
    ore_session_close(cpu);
    ore_model_close(m);
    free(pcm);
    return 0;
}
