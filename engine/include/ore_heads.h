// ore_heads.h - Unified single-pass multi-head outputs & backend/decoder
// capability registry for OpenRamble.
//
// Populates `ore_pass_result` in one pass from session state and optional
// GGUF side-head tensors (`eot.head.*`, `affect.head.*`, `burst.head.*`,
// `spk.head.*`, `vad.*`), falling back cleanly with zero overhead when a
// GGUF omits optional heads.
//
// Also exposes `ore_backend_caps` (CPU SIMD, Metal, ANE pipeline hook,
// Vulkan/CUDA capability probe stubs without banned syscalls) and the
// multi-architecture decoder enum (`ORE_DECODER_TDT`, `ORE_DECODER_RNNT`,
// `ORE_DECODER_AED`).
#ifndef ORE_HEADS_H
#define ORE_HEADS_H

#ifndef ORE_H
#include "ore.h"
#endif

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// ---- Multi-head output structs & enums --------------------------------------

enum {
    ORE_HEAD_VAD     = 1u << 0,
    ORE_HEAD_SPEAKER = 1u << 1,
    ORE_HEAD_EOT     = 1u << 2,
    ORE_HEAD_AFFECT  = 1u << 3,
    ORE_HEAD_BURSTS  = 1u << 4,
};

typedef enum {
    ORE_PAUSE_NONE          = 0,  // active speech / no trailing pause
    ORE_PAUSE_BREATH        = 1,  // brief prosodic breath pause
    ORE_PAUSE_HESITATION    = 2,  // mid-thought stall or incomplete phrase
    ORE_PAUSE_TURN_COMPLETE = 3,  // semantic end-of-turn boundary
} ore_pause_kind;

typedef enum {
    ORE_BURST_NONE       = 0,
    ORE_BURST_LAUGHTER   = 1,  // "[laughter]"
    ORE_BURST_SIGH       = 2,  // "[sigh]"
    ORE_BURST_HESITATION = 3,  // "[hesitation]"
} ore_burst_kind;

typedef struct {
    ore_burst_kind kind;
    const char *   tag;         // static string: "[laughter]", "[sigh]", "[hesitation]"
    float          confidence;  // 0..1
    int64_t        t0_ms;
    int64_t        t1_ms;
} ore_acoustic_burst;

#define ORE_MAX_PASS_BURSTS 16

typedef struct {
    // Transcript & word alignments (valid until next ore_run / ore_run_pass / close)
    const char *       text;
    int                n_words;
    const ore_word *   words;

    // Neural VAD frame probabilities (80 ms frames), NULL when model has no VAD
    const float *      vad_probs;
    int                n_vad_frames;
    float              vad_threshold;

    // Voice Lock / speaker embedding
    int                has_voice_lock;
    float              voice_lock_score;   // cosine similarity in [-1, 1], 0 if unavailable
    const float *      speaker_embedding;  // pointer to 256-float embedding or NULL
    int                speaker_dim;        // 256 when speaker_embedding != NULL, else 0

    // Semantic end-of-turn probability + pause classification
    float              eot_prob;           // 0..1
    ore_pause_kind     pause_kind;
    int64_t            trailing_silence_ms;

    // Affect (valence/arousal in [-1, 1]) & acoustic burst events
    float              affect_valence;
    float              affect_arousal;
    int                n_bursts;
    ore_acoustic_burst bursts[ORE_MAX_PASS_BURSTS];

    // Bitmasks of ORE_HEAD_* flags
    uint32_t           model_heads;        // optional heads present in the loaded GGUF
    uint32_t           active_heads;       // heads populated by model tensors on this pass
} ore_pass_result;

// Bitmask of optional ORE_HEAD_* heads present in `model`.
uint32_t     ore_model_heads_mask(const ore_model * model);
const char * ore_burst_tag(ore_burst_kind kind);
const char * ore_pause_kind_name(ore_pause_kind kind);

// Runs single-pass recognition (`ore_run`) and populates `out` with words,
// VAD probabilities, Voice Lock / speaker embedding, semantic EOT / pause
// classification, affect valence/arousal, and acoustic burst tags.
ore_status ore_run_pass(
    ore_session *     session,
    const float *     samples,
    int               n_samples,
    ore_pass_result * out);

// Populates `out` from the session's last `ore_run()` without re-decoding.
// `samples` / `n_samples` may be NULL / 0 to skip optional VAD refresh.
ore_status ore_session_last_pass(
    ore_session *     session,
    const float *     samples,
    int               n_samples,
    ore_pass_result * out);

// ---- Backend & decoder capability registry ----------------------------------

typedef enum {
    ORE_DECODER_UNKNOWN = 0,
    ORE_DECODER_TDT     = 1,  // Token-and-Duration Transducer
    ORE_DECODER_RNNT    = 2,  // Standard RNN-Transducer
    ORE_DECODER_AED     = 3,  // Attention Encoder-Decoder
} ore_decoder_arch;

typedef enum {
    ORE_BACKEND_CPU_GENERIC = 1u << 0,
    ORE_BACKEND_CPU_SSE     = 1u << 1,
    ORE_BACKEND_CPU_AVX2    = 1u << 2,
    ORE_BACKEND_CPU_AVX512  = 1u << 3,
    ORE_BACKEND_CPU_NEON    = 1u << 4,
    ORE_BACKEND_METAL       = 1u << 5,
    ORE_BACKEND_ANE         = 1u << 6,
    ORE_BACKEND_VULKAN      = 1u << 7,
    ORE_BACKEND_CUDA        = 1u << 8,
} ore_backend_flag;

// Optional Apple Neural Engine (ANE) encoder pipeline hook supplied by the
// host application layer so libore stays free of dynamic loaders and extra
// framework dependencies.
typedef int (*ore_ane_encode_fn)(
    void *        user,
    const float * mel,
    int           n_mel_frames,
    int           n_mels,
    float *       out_enc,
    int           max_enc_frames,
    int *         out_enc_frames);

typedef struct {
    const char *      name;
    ore_ane_encode_fn encode_fn;
    void *            user;
} ore_ane_hook;

typedef struct {
    uint32_t     available_mask;      // bitmask of ore_backend_flag available on this host
    uint32_t     compiled_mask;       // bitmask of ore_backend_flag compiled into this build
    uint32_t     active_backend;      // highest-priority available backend flag
    uint32_t     supported_decoders;  // bitmask of (1u << ORE_DECODER_*)
    const char * cpu_kernels;         // "neon", "avx512", "avx512+avx2", "avx2", "sse", "generic"
    int          has_neon;
    int          has_avx2;
    int          has_avx512;
    int          has_metal;
    int          has_ane_hook;
    int          has_vulkan;
    int          has_cuda;
    int          cpu_cores;
} ore_backend_caps;

// Queries host and build backend/decoder capabilities without banned syscalls.
void ore_backend_probe(ore_backend_caps * out);

// Registers or clears (pass NULL) an optional ANE encoder pipeline hook.
ore_status   ore_backend_register_ane_hook(const ore_ane_hook * hook);
int          ore_backend_has_ane_hook(void);
const char * ore_backend_flag_name(uint32_t flag);

ore_decoder_arch ore_model_decoder_arch(const ore_model * model);
const char *     ore_decoder_arch_name(ore_decoder_arch arch);
int              ore_decoder_arch_supported(ore_decoder_arch arch);

#ifdef __cplusplus
}
#endif

#endif  // ORE_HEADS_H
