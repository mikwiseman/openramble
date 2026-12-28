// ore_eyes.h - Streaming visual mouth encoder ("Eyes") for Voice 5.1 hints.
//
// Turns 88x88 greyscale mouth pictures (25 fps) with per-frame `seen` flags
// into D-dimensional hint vectors every 80 ms (one per pair of frames).
// Exact C API from pieces/bt-eyes-cpu/eyes.h with `ore_eyes_` names.
#ifndef ORE_EYES_H
#define ORE_EYES_H

#ifdef __cplusplus
extern "C" {
#endif

// Checks the raw tensor layout without opening a session or creating a cache.
int    ore_eyes_has_layout(const char * path);
void * ore_eyes_open(const char * path, char * err, int err_cap);
// For a caller with its own serial queue. After feed, every row whose
// look-ahead has arrived is readable until the next call. No extra worker.
void * ore_eyes_open_serial(const char * path, char * err, int err_cap);
// Serial, with per-picture capture enabled. For an adapter with a separate
// temporal network. No hints are emitted. finish(h, NULL, 0) makes the last
// two picture rows readable and returns zero.
void * ore_eyes_open_pictures(const char * path, char * err, int err_cap);
void   ore_eyes_close(void * h);
int    ore_eyes_dim(void * h);
int    ore_eyes_begin(void * h);
int    ore_eyes_feed(void * h, const unsigned char * px, const unsigned char * seen, int n);

// Flushes the take and writes `steps = ceil(T / 2)` vectors of length
// `ore_eyes_dim(h)` into `out`, returning `steps` (0 when T == 0).
// If `cap_steps < steps`, writes nothing to `out`, preserves all ready steps
// inside `h` without silent loss, and returns -1 so the caller may retry with
// a larger buffer.
int    ore_eyes_finish(void * h, float * out, int cap_steps);

// Optional zero-cost-when-off capture of the 2*D (e.g. 512) float32 feature
// vectors entering the final linear layer ("half") at each 80 ms step.
// Disabled by default: zero heap allocation and zero copies when off.
void   ore_eyes_set_capture_half_in(void * h, int enabled);
int    ore_eyes_half_in_dim(void * h);
int    ore_eyes_half_in(void * h, float * out, int cap_steps);

// Optional zero-cost-when-off capture of the D-dimensional (e.g. 256)
// per-picture float32 vectors produced by the spatial network BEFORE the
// six temporal blocks (`h->tstages[0].ring`), together with per-frame `seen`
// flags (0 or 1). Lets Voice 5.1's eyes and the English helper's mouth adapter
// share a single spatial network pass. Disabled by default: zero heap
// allocation and zero copies when off.
void   ore_eyes_set_capture_pictures(void * h, int enabled);
int    ore_eyes_pictures_dim(void * h);
int    ore_eyes_pictures_count(void * h);
int    ore_eyes_pictures(void * h, float * out_f, unsigned char * out_seen, int cap_frames);

// Copies the 32-byte SHA-256 digest of the opened `.eyes` file into `out32`.
// Returns 1 on success, 0 if unavailable or invalid arguments.
int    ore_eyes_sha256(void * h, unsigned char out32[32]);

#ifdef __cplusplus
}
#endif

#endif  // ORE_EYES_H
