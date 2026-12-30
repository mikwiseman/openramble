// ore_mouth_tracker.c - Mouth tracker dispatcher and weighted/damped Umeyama similarity fits.
#include "ore_mouth.h"
#include "ore_base.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

extern size_t               ore_mouth_iclk_state_size(void);
extern void                 ore_mouth_iclk_init(void * mem);
extern void                 ore_mouth_iclk_reset(void * mem, const ore_mouth_image_view * img,
                                                 const ore_mouth_pose * vision_pose);
extern ore_mouth_track_step ore_mouth_iclk_step(void * mem, const ore_mouth_image_view * img);

extern size_t               ore_mouth_klt_state_size(void);
extern void                 ore_mouth_klt_init(void * mem);
extern void                 ore_mouth_klt_reset(void * mem, const ore_mouth_image_view * img,
                                                const ore_mouth_pose * vision_pose);
extern ore_mouth_track_step ore_mouth_klt_step(void * mem, const ore_mouth_image_view * img);

extern size_t               ore_mouth_zncc_state_size(void);
extern void                 ore_mouth_zncc_init(void * mem);
extern void                 ore_mouth_zncc_reset(void * mem, const ore_mouth_image_view * img,
                                                 const ore_mouth_pose * vision_pose);
extern ore_mouth_track_step ore_mouth_zncc_step(void * mem, const ore_mouth_image_view * img);

extern size_t               ore_mouth_aklt_state_size(void);
extern void                 ore_mouth_aklt_init(void * mem);
extern void                 ore_mouth_aklt_reset(void * mem, const ore_mouth_image_view * img,
                                                 const ore_mouth_pose * vision_pose);
extern void                 ore_mouth_aklt_reset_anchor(void * mem, const ore_mouth_image_view * img,
                                                        const ore_mouth_pose * vision_pose,
                                                        const ore_mouth_vision_anchor * anc);
extern ore_mouth_track_step ore_mouth_aklt_step(void * mem, const ore_mouth_image_view * img);

struct ore_mouth_tracker {
    ore_mouth_tracker_kind kind;
    size_t                 state_size;
    void *                 state;
};

int ore_mouth_fit_similarity_weighted(
    const float * src_u, const float * src_v,
    const float * dst_x, const float * dst_y,
    const float * weights, int n,
    ore_mouth_pose * out_pose
) {
    double wsum = 0.0, mu = 0.0, mv = 0.0, mx = 0.0, my = 0.0;
    for (int i = 0; i < n; ++i) {
        const double w = (double) weights[i];
        if (w <= 0.0) continue;
        wsum += w;
        mu += w * (double) src_u[i];
        mv += w * (double) src_v[i];
        mx += w * (double) dst_x[i];
        my += w * (double) dst_y[i];
    }
    if (wsum < 1e-9) return 0;
    mu /= wsum; mv /= wsum; mx /= wsum; my /= wsum;

    double var_s = 0.0, sa = 0.0, sb = 0.0;
    for (int i = 0; i < n; ++i) {
        const double w = (double) weights[i];
        if (w <= 0.0) continue;
        const double du = (double) src_u[i] - mu;
        const double dv = (double) src_v[i] - mv;
        const double dx = (double) dst_x[i] - mx;
        const double dy = (double) dst_y[i] - my;
        var_s += w * (du * du + dv * dv);
        sa    += w * (du * dx + dv * dy);
        sb    += w * (du * dy - dv * dx);
    }
    if (var_s < 1e-6) return 0;
    const double a  = sa / var_s;
    const double b  = sb / var_s;
    const double sc = sqrt(a * a + b * b);
    if (sc < 1e-5) return 0;

    out_pose->scale = (float) sc;
    out_pose->angle = (float) atan2(b, a);
    out_pose->cx    = (float) (mx - (a * mu - b * mv));
    out_pose->cy    = (float) (my - (b * mu + a * mv));
    return 1;
}

int ore_mouth_fit_similarity_damped(
    const float * src_u, const float * src_v,
    const float * dst_x, const float * dst_y,
    const float * weights, int n,
    const ore_mouth_pose * prior_pose,
    float sa_alpha,
    ore_mouth_pose * out_pose
) {
    if (!src_u || !src_v || !dst_x || !dst_y || !weights || n <= 0 || !prior_pose || !out_pose) return 0;
    if (!isfinite(prior_pose->scale) || !isfinite(prior_pose->angle) || !isfinite(sa_alpha)) return 0;
    double wsum = 0.0, mu = 0.0, mv = 0.0, mx = 0.0, my = 0.0;
    for (int i = 0; i < n; ++i) {
        const double w = (double) weights[i];
        if (!isfinite(w) || w <= 0.0) continue;
        wsum += w;
        mu += w * (double) src_u[i];
        mv += w * (double) src_v[i];
        mx += w * (double) dst_x[i];
        my += w * (double) dst_y[i];
    }
    if (wsum < 1e-9 || !isfinite(mu) || !isfinite(mv) || !isfinite(mx) || !isfinite(my)) return 0;
    mu /= wsum; mv /= wsum; mx /= wsum; my /= wsum;

    double var_s = 0.0, sa = 0.0, sb = 0.0;
    for (int i = 0; i < n; ++i) {
        const double w = (double) weights[i];
        if (!isfinite(w) || w <= 0.0) continue;
        const double du = (double) src_u[i] - mu;
        const double dv = (double) src_v[i] - mv;
        const double dx = (double) dst_x[i] - mx;
        const double dy = (double) dst_y[i] - my;
        var_s += w * (du * du + dv * dv);
        sa    += w * (du * dx + dv * dy);
        sb    += w * (du * dy - dv * dx);
    }

    double sc  = (double) prior_pose->scale;
    double ang = (double) prior_pose->angle;
    if (var_s >= 1e-6 && isfinite(var_s) && isfinite(sa) && isfinite(sb) && sa_alpha > 0.0f) {
        const double a_raw  = sa / var_s;
        const double b_raw  = sb / var_s;
        const double sc_raw = sqrt(a_raw * a_raw + b_raw * b_raw);
        if (sc_raw > 1e-5 && isfinite(sc_raw)) {
            const double ang_raw = atan2(b_raw, a_raw);
            double       dang    = ang_raw - ang;
            if (dang > 3.141592653589793 || dang < -3.141592653589793) {
                if (fabs(dang) < 1e9) {
                    dang -= nearbyint(dang * (1.0 / 6.283185307179586)) * 6.283185307179586;
                } else {
                    dang = atan2(sin(dang), cos(dang));
                }
            }
            sc  = sc + (double) sa_alpha * (sc_raw - sc);
            ang = ang + (double) sa_alpha * dang;
        }
    }

    const double a = sc * cos(ang);
    const double b = sc * sin(ang);
    out_pose->scale = (float) sc;
    out_pose->angle = (float) ang;
    out_pose->cx    = (float) (mx - (a * mu - b * mv));
    out_pose->cy    = (float) (my - (b * mu + a * mv));
    return 1;
}

ore_mouth_tracker * ore_mouth_tracker_create(ore_mouth_tracker_kind kind) {
    size_t sz = 0;
    switch (kind) {
        case ORE_MOUTH_TRACKER_ICLK:       sz = ore_mouth_iclk_state_size(); break;
        case ORE_MOUTH_TRACKER_KLT:        sz = ore_mouth_klt_state_size();  break;
        case ORE_MOUTH_TRACKER_ZNCC:       sz = ore_mouth_zncc_state_size(); break;
        case ORE_MOUTH_TRACKER_ANCHOR_KLT: sz = ore_mouth_aklt_state_size(); break;
        default: return NULL;
    }
    ore_mouth_tracker * t = (ore_mouth_tracker *) calloc(1, sizeof(ore_mouth_tracker));
    if (!t) return NULL;
    t->state = calloc(1, sz);
    if (!t->state) { free(t); return NULL; }
    t->kind       = kind;
    t->state_size = sz;
    switch (kind) {
        case ORE_MOUTH_TRACKER_ICLK:       ore_mouth_iclk_init(t->state); break;
        case ORE_MOUTH_TRACKER_KLT:        ore_mouth_klt_init(t->state);  break;
        case ORE_MOUTH_TRACKER_ZNCC:       ore_mouth_zncc_init(t->state); break;
        case ORE_MOUTH_TRACKER_ANCHOR_KLT: ore_mouth_aklt_init(t->state); break;
    }
    return t;
}

void ore_mouth_tracker_destroy(ore_mouth_tracker * t) {
    if (!t) return;
    free(t->state);
    free(t);
}

size_t ore_mouth_tracker_state_bytes(const ore_mouth_tracker * t) {
    return t ? (sizeof(ore_mouth_tracker) + t->state_size) : 0;
}

void ore_mouth_tracker_reset_anchor(
    ore_mouth_tracker * t,
    const ore_mouth_image_view * img,
    const ore_mouth_pose * vision_pose,
    const ore_mouth_vision_anchor * anchor
) {
    if (!t || !img || !img->data || img->width <= 0 || img->height <= 0 || img->stride <= 0 || !vision_pose) return;
    if (!isfinite(vision_pose->cx) || !isfinite(vision_pose->cy) || !isfinite(vision_pose->scale) ||
        !isfinite(vision_pose->angle) || vision_pose->scale <= 0.0f) return;
    switch (t->kind) {
        case ORE_MOUTH_TRACKER_ICLK:       ore_mouth_iclk_reset(t->state, img, vision_pose); break;
        case ORE_MOUTH_TRACKER_KLT:        ore_mouth_klt_reset(t->state, img, vision_pose);  break;
        case ORE_MOUTH_TRACKER_ZNCC:       ore_mouth_zncc_reset(t->state, img, vision_pose); break;
        case ORE_MOUTH_TRACKER_ANCHOR_KLT: ore_mouth_aklt_reset_anchor(t->state, img, vision_pose, anchor); break;
    }
}

void ore_mouth_tracker_reset(ore_mouth_tracker * t, const ore_mouth_image_view * img,
                             const ore_mouth_pose * vision_pose) {
    ore_mouth_tracker_reset_anchor(t, img, vision_pose, NULL);
}

ore_mouth_track_step ore_mouth_tracker_step(ore_mouth_tracker * t, const ore_mouth_image_view * img) {
    ore_mouth_track_step zero;
    memset(&zero, 0, sizeof(zero));
    if (!t || !img || !img->data || img->width <= 0 || img->height <= 0 || img->stride <= 0) return zero;
    switch (t->kind) {
        case ORE_MOUTH_TRACKER_ICLK:       return ore_mouth_iclk_step(t->state, img);
        case ORE_MOUTH_TRACKER_KLT:        return ore_mouth_klt_step(t->state, img);
        case ORE_MOUTH_TRACKER_ZNCC:       return ore_mouth_zncc_step(t->state, img);
        case ORE_MOUTH_TRACKER_ANCHOR_KLT: return ore_mouth_aklt_step(t->state, img);
    }
    return zero;
}
