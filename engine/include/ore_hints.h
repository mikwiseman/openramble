// ore_hints.h - Encoder hints ("ORHINT01") loader and session API.
//
// Adds 80 ms frame-aligned hint vectors e[t] (length D) into chosen encoder
// layers before layer l's norm_ff1 (after Voice Lock speaker conditioning when
// active):
//
//   x[t] += s_l * (e[t] W_l)
//
// where W_l has mathematical shape [D, d_model] without bias (stored row-major
// [d_model][D] on disk) and s_l is one float32 scale per hinted layer.
//
// Binary layout ("ORHINT01", little-endian):
//   Header (32 bytes):
//     [0..7]   char[8]   magic       = "ORHINT01"
//     [8..11]  uint32_t  flags       = bit 0: ORE_HINT_FLAG_DATA_CRC32; others 0
//     [12..15] uint32_t  d_model     = encoder width (must match model d_model)
//     [16..19] uint32_t  hint_dim    = D (e.g. 256 or 384)
//     [20..23] uint32_t  n_layers    = K, number of hinted layers (1..64)
//     [24..27] uint32_t  dtype       = ORE_HINT_F16 (1), ORE_HINT_Q8_0 (2), ORE_HINT_I8 (3)
//     [28..31] uint32_t  data_crc32  = IEEE CRC32 of data region if flag bit 0 set, else 0
//   Layer directory (K * 16 bytes at offset 32):
//     [0..3]   uint32_t  layer_idx   = encoder layer index (strictly increasing)
//     [4..7]   float     scale       = s_l (finite float32; 0.0f skips the layer)
//     [8..15]  uint64_t  data_offset = 64-byte-aligned offset from data_start
//   Zero padding up to 64-byte boundary -> data_start = align_up(32 + 16*K, 64)
//   Data region (K blobs, each padded with zeros to a 64-byte boundary):
//     ORE_HINT_F16  (1): uint16_t W[d_model][D] (IEEE 754 half)
//     ORE_HINT_Q8_0 (2): Q8_0 blocks [d_model][D/32] (34 bytes each; D % 32 == 0)
//     ORE_HINT_I8   (3): float row_scale[d_model] (zero-padded to 64 B), then int8_t W_q[d_model][D]
//
// When `ore_model_open(path, &err)` opens a model file from disk, it checks for
// `<path>.orhint` and (if `<path>` ends with `.gguf`) `<stem>.orhint` beside
// the model file. If neither exists, the model opens without hints and zero
// added memory. If a sidecar exists and is broken or incompatible, open fails.
#ifndef ORE_HINTS_H
#define ORE_HINTS_H

#ifndef ORE_H
#include "ore.h"
#endif

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ore_hints ore_hints;

enum {
    ORE_HINT_F16  = 1,  // 16-bit IEEE float16 [d_model][D]
    ORE_HINT_Q8_0 = 2,  // 8-bit group-32 Q8_0 [d_model][D/32]
    ORE_HINT_I8   = 3,  // 8-bit per-row symmetric int8: float[d_model] scales + int8[d_model][D]
};

#define ORE_HINT_FLAG_DATA_CRC32 1u

// Opens and validates an ORHINT01 file via read-only mmap. The file must stay
// in place, unchanged, until closed. Returns NULL on failure and stores a
// static description in `*error` when non-NULL.
ore_hints * ore_hints_open(const char * path, const char ** error);

// Opens and validates an ORHINT01 buffer from memory (copied internally into a
// 64-byte-aligned buffer so `bytes` need not outlive this call).
ore_hints * ore_hints_open_memory(const void * bytes, size_t size, const char ** error);

void ore_hints_close(ore_hints * hints);

// Metadata inspection (returns 0 / -1 / 0.0f on NULL or out-of-range index).
int   ore_hints_d_model(const ore_hints * hints);
int   ore_hints_dim(const ore_hints * hints);
int   ore_hints_n_layers(const ore_hints * hints);
int   ore_hints_dtype(const ore_hints * hints);
int   ore_hints_layer_index(const ore_hints * hints, int k);
float ore_hints_layer_scale(const ore_hints * hints, int k);

// Queries whether `model` has ORHINT01 matrices loaded.
int ore_model_has_hints(const ore_model * model);
int ore_model_hint_dim(const ore_model * model);
int ore_model_hint_layers(const ore_model * model);

// Explicitly loads and attaches an ORHINT01 file (or in-memory bytes) to a
// model, validating d_model and layer indices against `model`. Pass path == NULL
// (or bytes == NULL && size == 0) to detach any loaded hints. Call between runs
// before sharing the model across threads.
ore_status ore_model_load_hints(ore_model * model, const char * path, const char ** error);
ore_status ore_model_load_hints_memory(ore_model * model, const void * bytes, size_t size, const char ** error);

// Sets (replaces) the 80 ms frame-aligned hint vectors `[n_steps][dim]` for
// subsequent ore_run() calls on this session, and resets the step offset to 0.
// - Passing `hints == NULL` or `n_steps == 0` clears hints and frees storage.
// - Passing all-zero floats marks hints inactive with zero added memory, so
//   every number and every text is bit-identical to running without hints.
// - Any encoder frame outside `[0, n_steps)` counts as zeros.
// - When the model has hints loaded, `dim` must equal `ore_model_hint_dim(m)`.
ore_status ore_session_set_hints(ore_session * session, const float * hints, int n_steps, int dim);

// Appends `n_steps` rows of `dim` floats to the take's hints while the take is
// read piece by piece. Appending all-zero chunks advances the step count with
// zero allocation until the first non-zero value arrives.
ore_status ore_session_append_hints(ore_session * session, const float * hints, int n_steps, int dim);

// Sets the starting 80 ms step index into the take's hints for subsequent
// ore_run() calls (default 0; reset to 0 by ore_session_set_hints). Encoder
// frame `t` of a run starting at segment offset `seg` reads hint step
// `step_offset + seg + t` (or zeros when out of `[0, n_steps)`).
void ore_session_set_hints_offset(ore_session * session, int step_offset);

// Number of 80 ms hint steps currently recorded for the take (0 when cleared).
int ore_session_hint_steps(const ore_session * session);

#ifdef __cplusplus
}
#endif

#endif  // ORE_HINTS_H
