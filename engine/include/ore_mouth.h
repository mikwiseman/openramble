// ore_mouth.h - Canonical 88x88 mouth cutter and zero-copy face/mouth tracker.
//
// Shared bit-for-bit between live camera frames (BGRA, NV12 video/full, Gray8)
// and offline training film extraction. Pure C11 with ARM64 NEON acceleration
// and a bit-exact portable scalar fallback.
//
// Canonical 256x256 face reference (OpenRamble v1):
//   R0 (viewer-left eye) : (102.074,  94.272)
//   R1 (viewer-right eye): (156.361,  93.578)
//   R2 (nose base)       : (129.004, 135.903)
//   R3 (lips centroid)   : (129.313, 157.823)
//   88 px cut = 1.6209 inter-eye spans; output center (43.5, 43.5) -> (cx, cy).
#ifndef ORE_MOUTH_H
#define ORE_MOUTH_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define ORE_MOUTH_CUT_SIZE   88
#define ORE_MOUTH_CUT_PIXELS (ORE_MOUTH_CUT_SIZE * ORE_MOUTH_CUT_SIZE)
#define ORE_MOUTH_CUT_CENTER 43.5f

typedef enum {
    ORE_MOUTH_FMT_GRAY8      = 0,  // 1 byte/px full-range luma
    ORE_MOUTH_FMT_NV12_FULL  = 1,  // Y-plane of bi-planar NV12, full range 0..255
    ORE_MOUTH_FMT_NV12_VIDEO = 2,  // Y-plane of bi-planar NV12, studio range 16..235
    ORE_MOUTH_FMT_BGRA       = 3,  // 4 bytes/px B,G,R,A interleaved (32BGRA)
} ore_mouth_pixel_format;

// Zero-copy view into a locked camera pixel buffer or decoded film frame.
typedef struct {
    const uint8_t *        data;
    int32_t                width;
    int32_t                height;
    int32_t                stride;  // bytes per row
    ore_mouth_pixel_format format;
} ore_mouth_image_view;

// Canonical 4-DOF similarity pose of the mouth in source pixel coordinates.
typedef struct {
    float cx;     // mouth center x in source pixels
    float cy;     // mouth center y in source pixels
    float scale;  // source pixels per 88x88 cut pixel
    float angle;  // head roll in radians (+ = clockwise in image coords)
} ore_mouth_pose;

// Face anchors in top-left upright source pixel coordinates.
typedef struct {
    float   left_eye_x, left_eye_y;
    float   right_eye_x, right_eye_y;
    float   nose_base_x, nose_base_y;
    float   lips_x, lips_y;
    float   mouth_l_x, mouth_l_y;
    float   mouth_r_x, mouth_r_y;
    float   nose_tip_x, nose_tip_y;
    float   face_width;
    float   face_height;
    float   box_x, box_y, box_w, box_h;
    float   vision_yaw;
    float   vision_roll;
    float   vision_conf;
    int32_t face_count;
} ore_mouth_vision_anchor;

typedef enum {
    ORE_MOUTH_TRACKER_ICLK       = 0,  // 3-level orthogonal rigid-face Inverse Compositional LK
    ORE_MOUTH_TRACKER_KLT        = 1,  // fixed-grid 12-point pyramidal KLT + Huber-IRLS
    ORE_MOUTH_TRACKER_ZNCC       = 2,  // 3-anchor coarse-to-fine ZNCC + parabolic subpixel
    ORE_MOUTH_TRACKER_ANCHOR_KLT = 3,  // landmark-anchored yaw-adaptive KLT + centered Huber-IRLS (default)
} ore_mouth_tracker_kind;

typedef struct {
    ore_mouth_pose pose;
    float          confidence;    // [0..1] combined confidence
    float          correlation;   // [-1..1] photometric correlation vs keyframe
    float          step_can;      // frame-to-frame shift in canonical pixels
    float          drift_can;     // cumulative shift from keyframe in canonical pixels
    int32_t        needs_vision;  // 1 when tracker recommends early keyframe refresh
    int32_t        valid;         // 1 if tracking succeeded
} ore_mouth_track_step;

typedef struct ore_mouth_tracker ore_mouth_tracker;

// Computes canonical pose from 4 face anchors. Returns 1 on success, 0 if degenerate.
int ore_mouth_pose_from_anchors(const ore_mouth_vision_anchor * a, ore_mouth_pose * out_pose);

// Computes the exact 88x88 canonical greyscale mouth cut directly from `img` (zero copy).
void ore_mouth_cut_88x88(const ore_mouth_image_view * img, const ore_mouth_pose * pose,
                         uint8_t out_cut[ORE_MOUTH_CUT_PIXELS]);

// Reference portable scalar cutter (bit-exact with ARM64 NEON).
void ore_mouth_cut_88x88_scalar(const ore_mouth_image_view * img, const ore_mouth_pose * pose,
                                uint8_t out_cut[ORE_MOUTH_CUT_PIXELS]);

// Zero-copy oriented float32 [0..255] patch sampler centered at pose + canonical offset.
void ore_mouth_sample_patch_f32(const ore_mouth_image_view * img, const ore_mouth_pose * pose,
                                float off_u, float off_v, float step_can,
                                int32_t pw, int32_t ph, float * out_patch);

// Rigid-zone-compensated mouth motion score between consecutive 88x88 cuts.
float ore_mouth_compute_motion_score(const uint8_t prev_cut[ORE_MOUTH_CUT_PIXELS],
                                     const uint8_t curr_cut[ORE_MOUTH_CUT_PIXELS]);

// Exact studio (16..235) -> full (0..255) BT.601 luma LUT.
extern const uint8_t ore_mouth_video_range_lut[256];

// Tracker lifecycle and per-frame tracking (zero full-frame copy, zero heap alloc in step).
ore_mouth_tracker * ore_mouth_tracker_create(ore_mouth_tracker_kind kind);
void                ore_mouth_tracker_destroy(ore_mouth_tracker * t);
size_t              ore_mouth_tracker_state_bytes(const ore_mouth_tracker * t);

void ore_mouth_tracker_reset(ore_mouth_tracker * t, const ore_mouth_image_view * img,
                             const ore_mouth_pose * vision_pose);
void ore_mouth_tracker_reset_anchor(ore_mouth_tracker * t, const ore_mouth_image_view * img,
                                    const ore_mouth_pose * vision_pose,
                                    const ore_mouth_vision_anchor * anchor);

ore_mouth_track_step ore_mouth_tracker_step(ore_mouth_tracker * t, const ore_mouth_image_view * img);

// Weighted 2D Umeyama similarity fit helpers.
int ore_mouth_fit_similarity_weighted(const float * src_u, const float * src_v,
                                      const float * dst_x, const float * dst_y,
                                      const float * weights, int n,
                                      ore_mouth_pose * out_pose);

int ore_mouth_fit_similarity_damped(const float * src_u, const float * src_v,
                                    const float * dst_x, const float * dst_y,
                                    const float * weights, int n,
                                    const ore_mouth_pose * prior_pose,
                                    float sa_alpha,
                                    ore_mouth_pose * out_pose);

#ifdef __cplusplus
}
#endif

#endif  // ORE_MOUTH_H
