// ore_metal.h - Apple Silicon Metal backend for ore (macOS arm64).
//
// Runs the FastConformer encoder and VAD head on the Apple Silicon GPU using
// zero-copy memory-mapped GGUF weights and simdgroup_matrix tiled GEMM kernels.
// Compiled only on macOS arm64; iOS, Intel Macs, Windows, and Linux keep the
// pure-C CPU path with zero Objective-C or Metal symbols.
#ifndef ORE_METAL_H
#define ORE_METAL_H

#include <stddef.h>
#include <stdint.h>

#if defined(__APPLE__) && defined(__aarch64__) && !defined(ORE_NO_METAL)
#include <TargetConditionals.h>
#if !TARGET_OS_IPHONE
#define ORE_HAS_METAL 1
#endif
#endif
#ifndef ORE_HAS_METAL
#define ORE_HAS_METAL 0
#endif

#if ORE_HAS_METAL

struct ore_model;
struct ore_session;

typedef struct ore_metal_model   ore_metal_model;
typedef struct ore_metal_session ore_metal_session;

// True when a Metal device with simdgroup matrix support is available.
int ore_metal_available(void);

// Lazily initializes or returns the model's shared Metal resources (zero-copy
// weight buffer, compiled pipeline states, and cached position projections).
ore_metal_model * ore_metal_model_get(const struct ore_model * m);
void              ore_metal_model_destroy(ore_metal_model * mm);

ore_metal_session * ore_metal_session_create(const struct ore_model * m, ore_metal_model * mm);
void                ore_metal_session_destroy(ore_metal_session * ms);

// Runs subsampling + all 24 Conformer blocks on Metal.
// On success *enc_out points to [*T_out][d_model] floats owned by the session.
// Returns 1 on success, 0 on error or abort.
int ore_metal_encode(struct ore_session * s, const float * mel, int T_mel, int n_samples,
                     const float ** enc_out, int * T_out);

// Runs subsampling + VAD speech-detection head on Metal.
int ore_metal_speech_probs(struct ore_session * s, const float * mel, int T_mel, int n_samples,
                           const float ** probs_out, int * n_out);

#endif  // ORE_HAS_METAL

#endif  // ORE_METAL_H
