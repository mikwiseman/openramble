// ore_metal.h - Apple Silicon Metal backend for ore (macOS & iOS arm64).
//
// Runs the FastConformer encoder on the Apple Silicon GPU using zero-copy
// memory-mapped GGUF weights and simdgroup_matrix tiled GEMM kernels.
// Compiled on Apple arm64 (macOS and iOS); Intel Macs, Windows, Linux, and
// Rust builds (ORE_NO_METAL) keep the pure-C CPU path with zero Objective-C
// or Metal symbols.
#ifndef ORE_METAL_H
#define ORE_METAL_H

#include <stddef.h>
#include <stdint.h>

#if defined(__APPLE__) && defined(__aarch64__) && !defined(ORE_NO_METAL)
#define ORE_HAS_METAL 1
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
// Releases any cached GPU hint weight buffer when model hints are replaced.
void              ore_metal_model_reset_hints(ore_metal_model * mm);

ore_metal_session * ore_metal_session_create(const struct ore_model * m, ore_metal_model * mm);
void                ore_metal_session_destroy(ore_metal_session * ms);

// Releases temporary GPU activation buffers on this session, and optionally
// drops the shared model's cached relative-position projections. Keeps the
// zero-copy weight buffer and compiled pipeline states intact.
void ore_metal_session_trim(ore_metal_session * ms, int trim_model_cache);

// Submits a tiny non-blocking single-threadgroup compute pulse on the model's
// command queue so the IOGPU power domain stays awake while recording.
void ore_metal_session_wake(ore_metal_session * ms);

// Submits a non-blocking GEMM compute ramp on the model's command queue at
// key-up so the GPU lifts to peak P-state before ore_metal_encode().
void ore_metal_session_prewarm(ore_metal_session * ms);

// Runs subsampling + all Conformer blocks on Metal.
// When `reuse_pre_x != 0`, skips mel upload and subsampling by blitting the
// session's cached pre-encode `x_buf` (`save_pre_x != 0` populates that cache).
// On success *enc_out points to [*T_out][d_model] floats owned by the session.
// Returns 1 on success, 0 on abort or out-of-memory, or -1 when GPU work is
// disallowed or failed (for example, iOS backgrounding) so the caller can
// transparently complete the clip on CPU.
int ore_metal_encode(struct ore_session * s, const float * mel, int T_mel, int n_samples,
                     const float ** enc_out, int * T_out);
int ore_metal_encode_ex(struct ore_session * s, const float * mel, int T_mel, int n_samples,
                        int reuse_pre_x, int save_pre_x, const float ** enc_out, int * T_out);

#endif  // ORE_HAS_METAL

#endif  // ORE_METAL_H
