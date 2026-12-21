// sdk/c/example.c - Minimal C example for libore (MIT License).
//
// Run without arguments to exercise backend probing, DSP front end, and O(1)
// prefix-trie biasing. Pass a GGUF model path to also run streaming + single-pass
// multi-head inference on a short synthetic clip.
#include "ore.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char ** argv) {
    printf("libore version: %s (cpu kernels: %s)\n", ore_version(), ore_processor_kernels());

    ore_backend_caps caps;
    ore_backend_probe(&caps);
    printf("active backend: %s (cores=%d, metal=%d, neon=%d, avx2=%d, avx512=%d)\n",
           ore_backend_flag_name(caps.active_backend),
           caps.cpu_cores,
           caps.has_metal,
           caps.has_neon,
           caps.has_avx2,
           caps.has_avx512);

    // 1. Lock-free circular pre-roll ring buffer (400 ms @ 16 kHz)
    ore_preroll * rb = ore_preroll_open(400, 16000);
    if (!rb) {
        fprintf(stderr, "failed to open pre-roll buffer\n");
        return 1;
    }
    float chunk[3200];
    for (int i = 0; i < 3200; ++i) {
        const float t = (float) i / 16000.0f;
        chunk[i] = 0.015f * sinf(2.0f * 3.14159265f * 260.0f * t) +
                   0.010f * sinf(2.0f * 3.14159265f * 740.0f * t);
    }
    ore_preroll_push(rb, chunk, 3200);
    float snap_buf[3200];
    const int n_snap = ore_preroll_snapshot(rb, snap_buf, 3200);

    // 2. High-pass rumble/click clean + adaptive whisper gain lift
    ore_dsp_cleaner_state cleaner;
    ore_dsp_cleaner_init(&cleaner, 16000, 80.0f);
    const int clicks = ore_dsp_clean_frame(&cleaner, snap_buf, n_snap);

    ore_dsp_whisper_state whisper;
    ore_dsp_whisper_init(&whisper, 16000);
    const float gain = ore_dsp_whisper_lift(&whisper, snap_buf, n_snap);
    printf("dsp: preroll=%d samples, clicks_suppressed=%d, whisper_gain=%.2fx\n", n_snap, clicks, gain);
    ore_preroll_close(rb);

    // 3. Fast O(1) prefix-trie biasing
    ore_trie * tr = ore_trie_create(32);
    if (!tr) return 1;
    const int seq[3] = { 101, 202, 303 };
    ore_trie_insert(tr, seq, 3, 1.0f, 1.0f, ORE_VOCAB_TIER_USER);
    ore_trie_finalize(tr);
    ore_trie_step step;
    int st = ore_trie_next(tr, 0, 101, &step);
    st     = ore_trie_next(tr, st, 202, &step);
    st     = ore_trie_next(tr, st, 303, &step);
    printf("trie: matched=%d depth=%d is_end=%d delta=%.2f\n", st > 0, step.depth, step.is_end, step.delta);
    ore_trie_destroy(tr);

    // 4. Optional model run when a GGUF path is passed on the command line
    if (argc > 1 && argv[1] && argv[1][0]) {
        const char * err = NULL;
        ore_model *  m   = ore_model_open(argv[1], &err);
        if (!m) {
            fprintf(stderr, "ore_model_open failed: %s\n", err ? err : "unknown error");
            return 1;
        }
        ore_session * s = ore_session_open(m, 0);
        if (!s) {
            ore_model_close(m);
            return 1;
        }
        const ore_vocab_entry vocab[1] = { { "OpenRamble", ORE_VOCAB_TIER_USER, 0.0f } };
        ore_session_set_vocabulary_weighted(s, vocab, 1);

        ore_pass_result pass;
        if (ore_run_pass(s, snap_buf, n_snap, &pass) == ORE_OK) {
            printf("model: arch=%s words=%d eot=%.2f pause=%s text=\"%s\"\n",
                   ore_decoder_arch_name(ore_model_decoder_arch(m)),
                   pass.n_words,
                   pass.eot_prob,
                   ore_pause_kind_name(pass.pause_kind),
                   pass.text);
        }
        ore_session_close(s);
        ore_model_close(m);
    }

    return 0;
}
