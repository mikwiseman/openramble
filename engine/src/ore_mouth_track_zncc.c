// ore_mouth_track_zncc.c - 3-anchor coarse-to-fine ZNCC + parabolic subpixel tracker.
#include "ore_mouth.h"
#include "ore_base.h"

#include <math.h>
#include <string.h>

#if ORE_ARM64
#include <arm_neon.h>
#define ORE_ZNCC_NEON 1
#else
#define ORE_ZNCC_NEON 0
#endif

#define ZNCC_ANCHORS 3
#define ZNCC_TW      16
#define ZNCC_TH      12
#define ZNCC_TN      (ZNCC_TW * ZNCC_TH)
#define ZNCC_RAD     8
#define ZNCC_SW      (ZNCC_TW + 2 * ZNCC_RAD)
#define ZNCC_SH      (ZNCC_TH + 2 * ZNCC_RAD)
#define ZNCC_STEP    2.0f

static const float k_zncc_u[ZNCC_ANCHORS] = {  0.0f, -18.0f,  18.0f };
static const float k_zncc_v[ZNCC_ANCHORS] = { -14.0f, -20.0f, -20.0f };

typedef struct {
    float   T[ZNCC_TN];
    int32_t ok;
} zncc_template;

typedef struct {
    zncc_template  tmpl[ZNCC_ANCHORS];
    ore_mouth_pose key_pose;
    ore_mouth_pose curr_pose;
    float          vel_x, vel_y;
    int32_t        initialized;
} zncc_state;

static inline float zncc_hypot(float x, float y) { return sqrtf(x * x + y * y); }
static inline float zncc_maxf(float a, float b)  { return a > b ? a : b; }

static void build_zncc_tmpl(zncc_template * zt, const ore_mouth_image_view * img,
                            const ore_mouth_pose * pose, float u, float v) {
    ore_mouth_sample_patch_f32(img, pose, u, v, ZNCC_STEP, ZNCC_TW, ZNCC_TH, zt->T);
    float sum = 0.0f;
    for (int i = 0; i < ZNCC_TN; ++i) sum += zt->T[i];
    const float mean = sum / (float) ZNCC_TN;
    float       sq   = 0.0f;
    for (int i = 0; i < ZNCC_TN; ++i) {
        const float d = zt->T[i] - mean;
        zt->T[i] = d;
        sq += d * d;
    }
    if (sq < 3.0f * (float) ZNCC_TN) { zt->ok = 0; return; }
    const float inv_norm = 1.0f / sqrtf(sq);
    for (int i = 0; i < ZNCC_TN; ++i) zt->T[i] *= inv_norm;
    zt->ok = 1;
}

static inline float eval_zncc_16x12(const float * T, const float * S, int ox, int oy) {
#if ORE_ZNCC_NEON
    float32x4_t vdot = vdupq_n_f32(0.0f), vsum = vdot, vsq = vdot;
    for (int r = 0; r < ZNCC_TH; ++r) {
        const float * tr = T + r * ZNCC_TW;
        const float * sr = S + (oy + r) * ZNCC_SW + ox;
        const float32x4_t s0 = vld1q_f32(sr + 0);
        const float32x4_t s1 = vld1q_f32(sr + 4);
        const float32x4_t s2 = vld1q_f32(sr + 8);
        const float32x4_t s3 = vld1q_f32(sr + 12);
        vdot = vmlaq_f32(vdot, s0, vld1q_f32(tr + 0));
        vdot = vmlaq_f32(vdot, s1, vld1q_f32(tr + 4));
        vdot = vmlaq_f32(vdot, s2, vld1q_f32(tr + 8));
        vdot = vmlaq_f32(vdot, s3, vld1q_f32(tr + 12));
        vsum = vaddq_f32(vsum, vaddq_f32(vaddq_f32(s0, s1), vaddq_f32(s2, s3)));
        vsq  = vmlaq_f32(vsq, s0, s0);
        vsq  = vmlaq_f32(vsq, s1, s1);
        vsq  = vmlaq_f32(vsq, s2, s2);
        vsq  = vmlaq_f32(vsq, s3, s3);
    }
    const float dot = vaddvq_f32(vdot);
    const float sum = vaddvq_f32(vsum);
    const float sq  = vaddvq_f32(vsq);
#else
    float dot = 0.0f, sum = 0.0f, sq = 0.0f;
    for (int r = 0; r < ZNCC_TH; ++r) {
        const float * tr = T + r * ZNCC_TW;
        const float * sr = S + (oy + r) * ZNCC_SW + ox;
        for (int c = 0; c < ZNCC_TW; ++c) {
            const float s = sr[c];
            dot += s * tr[c]; sum += s; sq += s * s;
        }
    }
#endif
    const float var = sq - (sum * sum) * (1.0f / (float) ZNCC_TN);
    if (var < 1e-3f) return 0.0f;
    return dot / sqrtf(var);
}

static float search_anchor(const zncc_template * zt, const ore_mouth_image_view * img,
                           const ore_mouth_pose * pred, float u, float v,
                           float * out_du, float * out_dv) {
    if (!zt->ok) return -1.0f;
    float S[ZNCC_SW * ZNCC_SH];
    ore_mouth_sample_patch_f32(img, pred, u, v, ZNCC_STEP, ZNCC_SW, ZNCC_SH, S);

    int   best_x = ZNCC_RAD, best_y = ZNCC_RAD;
    float best_c = -2.0f;
    for (int oy = 0; oy <= 2 * ZNCC_RAD; oy += 2) {
        for (int ox = 0; ox <= 2 * ZNCC_RAD; ox += 2) {
            const float c = eval_zncc_16x12(zt->T, S, ox, oy);
            if (c > best_c) { best_c = c; best_x = ox; best_y = oy; }
        }
    }

    const int cx0 = best_x > 0 ? best_x - 1 : 0;
    const int cx1 = best_x < 2 * ZNCC_RAD ? best_x + 1 : 2 * ZNCC_RAD;
    const int cy0 = best_y > 0 ? best_y - 1 : 0;
    const int cy1 = best_y < 2 * ZNCC_RAD ? best_y + 1 : 2 * ZNCC_RAD;

    int   fx = best_x, fy = best_y;
    float fc = best_c;
    for (int oy = cy0; oy <= cy1; ++oy) {
        for (int ox = cx0; ox <= cx1; ++ox) {
            if (ox == best_x && oy == best_y) continue;
            const float c = eval_zncc_16x12(zt->T, S, ox, oy);
            if (c > fc) { fc = c; fx = ox; fy = oy; }
        }
    }

    float sub_x = 0.0f, sub_y = 0.0f;
    if (fx > 0 && fx < 2 * ZNCC_RAD) {
        const float cl    = eval_zncc_16x12(zt->T, S, fx - 1, fy);
        const float cr    = eval_zncc_16x12(zt->T, S, fx + 1, fy);
        const float denom = cl - 2.0f * fc + cr;
        if (denom < -1e-6f) {
            sub_x = 0.5f * (cl - cr) / denom;
            if (sub_x >  0.5f) sub_x =  0.5f;
            if (sub_x < -0.5f) sub_x = -0.5f;
        }
    }
    if (fy > 0 && fy < 2 * ZNCC_RAD) {
        const float cu    = eval_zncc_16x12(zt->T, S, fx, fy - 1);
        const float cd    = eval_zncc_16x12(zt->T, S, fx, fy + 1);
        const float denom = cu - 2.0f * fc + cd;
        if (denom < -1e-6f) {
            sub_y = 0.5f * (cu - cd) / denom;
            if (sub_y >  0.5f) sub_y =  0.5f;
            if (sub_y < -0.5f) sub_y = -0.5f;
        }
    }

    *out_du = ((float) (fx - ZNCC_RAD) + sub_x) * ZNCC_STEP;
    *out_dv = ((float) (fy - ZNCC_RAD) + sub_y) * ZNCC_STEP;
    return fc;
}

size_t ore_mouth_zncc_state_size(void) { return sizeof(zncc_state); }
void   ore_mouth_zncc_init(void * mem) { memset(mem, 0, sizeof(zncc_state)); }

void ore_mouth_zncc_reset(void * mem, const ore_mouth_image_view * img, const ore_mouth_pose * vision_pose) {
    zncc_state * st = (zncc_state *) mem;
    st->key_pose    = *vision_pose;
    st->curr_pose   = *vision_pose;
    st->vel_x = st->vel_y = 0.0f;
    for (int a = 0; a < ZNCC_ANCHORS; ++a)
        build_zncc_tmpl(&st->tmpl[a], img, vision_pose, k_zncc_u[a], k_zncc_v[a]);
    st->initialized = st->tmpl[0].ok;
}

ore_mouth_track_step ore_mouth_zncc_step(void * mem, const ore_mouth_image_view * img) {
    zncc_state *         st = (zncc_state *) mem;
    ore_mouth_track_step res;
    memset(&res, 0, sizeof(res));
    if (!st->initialized) { res.needs_vision = 1; return res; }

    const ore_mouth_pose prev = st->curr_pose;
    ore_mouth_pose       pred = prev;
    pred.cx += 0.55f * st->vel_x;
    pred.cy += 0.55f * st->vel_y;

    const float ca = cosf(pred.angle) * pred.scale;
    const float sa = sinf(pred.angle) * pred.scale;

    float tx[ZNCC_ANCHORS], ty[ZNCC_ANCHORS], w[ZNCC_ANCHORS], c_arr[ZNCC_ANCHORS];
    int   good  = 0;
    float sum_c = 0.0f;

    for (int a = 0; a < ZNCC_ANCHORS; ++a) {
        float       du = 0.0f, dv = 0.0f;
        const float c  = search_anchor(&st->tmpl[a], img, &pred, k_zncc_u[a], k_zncc_v[a], &du, &dv);
        c_arr[a]       = c;
        const float cu = k_zncc_u[a] + du;
        const float cv = k_zncc_v[a] + dv;
        tx[a]          = pred.cx + cu * ca - cv * sa;
        ty[a]          = pred.cy + cu * sa + cv * ca;
        if (c > 0.50f) {
            const float g = c - 0.40f;
            w[a] = g * g * (a == 0 ? 2.5f : 1.0f);
            good++;
            sum_c += c;
        } else {
            w[a] = 0.0f;
        }
    }

    ore_mouth_pose fit = prev;
    if (good >= 2 && ore_mouth_fit_similarity_damped(k_zncc_u, k_zncc_v, tx, ty, w, ZNCC_ANCHORS, &prev, 0.65f, &fit)) {
        // fitted
    } else if (c_arr[0] > 0.50f) {
        fit                 = pred;
        const float base_x  = pred.cx + k_zncc_u[0] * ca - k_zncc_v[0] * sa;
        const float base_y  = pred.cy + k_zncc_u[0] * sa + k_zncc_v[0] * ca;
        fit.cx += (tx[0] - base_x);
        fit.cy += (ty[0] - base_y);
    } else {
        res.pose = prev; res.valid = 0; res.needs_vision = 1;
        return res;
    }

    const float step_can  = zncc_hypot(fit.cx - prev.cx, fit.cy - prev.cy) / zncc_maxf(st->key_pose.scale, 1e-4f);
    const float drift_can = zncc_hypot(fit.cx - st->key_pose.cx, fit.cy - st->key_pose.cy) / zncc_maxf(st->key_pose.scale, 1e-4f);
    float       corr      = (good > 0) ? (sum_c / (float) good) : c_arr[0];
    if (c_arr[0] > 0.0f) corr = 0.6f * c_arr[0] + 0.4f * corr;

    st->vel_x     = fit.cx - prev.cx;
    st->vel_y     = fit.cy - prev.cy;
    st->curr_pose = fit;

    float conf = (corr - 0.55f) / 0.40f;
    if (conf < 0.0f) conf = 0.0f;
    if (conf > 1.0f) conf = 1.0f;
    const float rel_s = fit.scale / st->key_pose.scale;

    res.pose         = fit;
    res.correlation  = corr;
    res.confidence   = conf;
    res.step_can     = step_can;
    res.drift_can    = drift_can;
    res.valid        = (corr > 0.45f) ? 1 : 0;
    res.needs_vision = (corr < 0.80f || good < 2 || step_can > 7.5f || drift_can > 28.0f ||
                        rel_s < 0.84f || rel_s > 1.18f) ? 1 : 0;
    return res;
}
