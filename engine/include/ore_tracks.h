// ore_tracks.h - Blind two-track spatial voice separator (AuxIVA) for OpenRamble.
//
// Plain C11, zero external dependencies, zero network/OS/I/O side effects, zero
// mutable global state. Separates one offline 16 kHz three-microphone take into
// two synchronized double-precision tracks whose per-sample sum reproduces
// channel 0 exactly (`track0[j] + track1[j] == (double)mic0[j]`).
//
// Track order is arbitrary and carries no speaker identity. Choosing the owner
// track and deciding whether to paste or hold for review require independent
// Voice Lock evidence. Any non-OK status leaves the original microphone route
// untouched.
#ifndef ORE_TRACKS_H
#define ORE_TRACKS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define ORE_TRACKS_CHANNELS    3
#define ORE_TRACKS_SAMPLE_RATE 16000
#define ORE_TRACKS_MIN_SAMPLES 32000   /* 2.0 s at 16 kHz */
#define ORE_TRACKS_MAX_SAMPLES 512000  /* 32.0 s at 16 kHz */

typedef enum {
    ORE_TRACKS_OK            = 0,
    ORE_TRACKS_INVALID       = 1,  // NULL pointer, overlap, negative length, or non-finite input
    ORE_TRACKS_DURATION      = 2,  // n outside [ORE_TRACKS_MIN_SAMPLES, ORE_TRACKS_MAX_SAMPLES]
    ORE_TRACKS_LEVEL         = 3,  // silent or severely imbalanced channels
    ORE_TRACKS_RANK          = 4,  // collinear / rank-1 mixture (cannot separate two sources)
    ORE_TRACKS_BANDWIDTH     = 5,  // fewer than 10% active frequency bins
    ORE_TRACKS_DECOMPOSITION = 6,  // Hermitian eigendecomposition failure
    ORE_TRACKS_SINGULAR      = 7,  // near-singular demixing matrix or non-finite reconstruction
    ORE_TRACKS_CLIP          = 8,  // separated track peak exceeds 1.5
    ORE_TRACKS_SUM           = 9,  // double-precision conservation check failed
    ORE_TRACKS_MEMORY        = 10, // allocation failure
} ore_tracks_status;

typedef struct {
    int32_t  frames;
    int32_t  active_bins;
    int32_t  adjusted_samples;
    int32_t  reserved;
    uint64_t workspace_bytes;
    double   peak;
    double   sum_error;
} ore_tracks_report;

// Separates one contiguous channel-first 16 kHz float[3][n] take into two
// contiguous channel-first double[2][n] tracks (`out[0..n)` and `out[n..2n)`).
// `xyz` and `out` must not overlap. `out` is scratch until ORE_TRACKS_OK.
// `report` may be NULL.
ore_tracks_status ore_tracks_split(
    const float *       xyz,
    int32_t             n,
    double *            out,
    ore_tracks_report * report);

// Separates three planar 16 kHz float arrays `in_planar[0..2]` of length `n`
// into `out_track0[n]` and `out_track1[n]` without requiring a contiguous copy.
// Output buffers must not overlap inputs or each other. `report` may be NULL.
ore_tracks_status ore_tracks_split_planar(
    const float * const * in_planar,
    int32_t               n,
    double *              out_track0,
    double *              out_track1,
    ore_tracks_report *   report);

#ifdef __cplusplus
}
#endif

#endif  // ORE_TRACKS_H
