// ore_mouth_track_klt.c - Fixed-grid 12-point pyramidal KLT + Huber-IRLS tracker.
#include "ore_mouth.h"
#include "ore_base.h"

#include <math.h>
#include <string.h>

#if ORE_ARM64
#include <arm_neon.h>
#define ORE_KLT_NEON 1
#else
#define ORE_KLT_NEON 0
#endif

#define KLT_NUM_PTS 12
#define KLT_PW      9
#define KLT_PH      9
#define KLT_PN      (KLT_PW * KLT_PH)
#define KLT_IN_W    7
#define KLT_IN_H    7
#define KLT_IN_N    49
#define KLT_IN_PAD  52

static const float k_klt_u[KLT_NUM_PTS] = {
    -18.0f,  18.0f,   0.0f,   0.0f,
    -11.0f,  11.0f, -22.0f,  22.0f,
    -20.0f,  20.0f, -12.0f,  12.0f
};
static const float k_klt_v[KLT_NUM_PTS] = {
    -44.0f, -44.0f, -38.0f, -22.0f,
    -20.0f, -20.0f, -18.0f, -18.0f,
     -2.0f,  -2.0f, +10.0f, +10.0f
};

typedef struct {
    float   T[KLT_IN_PAD];
    float   Tx[KLT_IN_PAD];
    float   Ty[KLT_IN_PAD];
    float   g00, g01, g11;
    int32_t ok;
} klt_patch;

typedef struct {
    klt_patch      l0[KLT_NUM_PTS];
    klt_patch      l1[KLT_NUM_PTS];
    klt_patch      l2[KLT_NUM_PTS];
    ore_mouth_pose key_pose;
    ore_mouth_pose curr_pose;
    float          vel_x, vel_y;
    int32_t        initialized;
} klt_state;

static inline float klt_hypot(float x, float y) { return sqrtf(x * x + y * y); }
static inline float klt_maxf(float a, float b)  { return a > b ? a : b; }
static inline float klt_minf(float a, float b)  { return a < b ? a : b; }

static void build_klt_patch(klt_patch * kp, const ore_mouth_image_view * img,
                            const ore_mouth_pose * pose, float u, float v, float step_can) {
    float raw[KLT_PN];
    ore_mouth_sample_patch_f32(img, pose, u, v, step_can, KLT_PW, KLT_PH, raw);

    float sum = 0.0f;
    for (int r = 1; r <= 7; ++r)
        for (int c = 1; c <= 7; ++c)
            sum += raw[r * KLT_PW + c];
    const float mean = sum / (float) KLT_IN_N;

    float vsum = 0.0f;
    for (int r = 1; r <= 7; ++r)
        for (int c = 1; c <= 7; ++c) {
            const float d = raw[r * KLT_PW + c] - mean;
            vsum += d * d;
        }
    const float sd = sqrtf(vsum / (float) KLT_IN_N + 1e-4f);
    if (sd < 1.2f) { kp->ok = 0; return; }
    const float inv_sd = 1.0f / sd;
    for (int i = 0; i < KLT_PN; ++i) raw[i] = (raw[i] - mean) * inv_sd;

    memset(kp->T,  0, sizeof(kp->T));
    memset(kp->Tx, 0, sizeof(kp->Tx));
    memset(kp->Ty, 0, sizeof(kp->Ty));

    float       h00   = 0.0f, h01 = 0.0f, h11 = 0.0f;
    const float inv2s = 0.5f / step_can;
    int         idx   = 0;
    for (int r = 1; r <= 7; ++r) {
        for (int c = 1; c <= 7; ++c) {
            const int   p  = r * KLT_PW + c;
            const float gx = (raw[p + 1] - raw[p - 1]) * inv2s;
            const float gy = (raw[p + KLT_PW] - raw[p - KLT_PW]) * inv2s;
            kp->T[idx]  = raw[p];
            kp->Tx[idx] = gx;
            kp->Ty[idx] = gy;
            h00 += gx * gx; h01 += gx * gy; h11 += gy * gy;
            idx++;
        }
    }

    const float tr      = h00 + h11;
    const float disc    = sqrtf(klt_maxf(0.0f, (h00 - h11) * (h00 - h11) + 4.0f * h01 * h01));
    const float lam_min = 0.5f * (tr - disc);
    h00 += 0.02f; h11 += 0.02f;
    const float det = h00 * h11 - h01 * h01;
    if (det < 1e-6f || lam_min < 0.015f) { kp->ok = 0; return; }
    const float inv_det = 1.0f / det;
    kp->g00 =  h11 * inv_det;
    kp->g01 = -h01 * inv_det;
    kp->g11 =  h00 * inv_det;
    kp->ok  = 1;
}

static float track_klt_patch(const klt_patch * kp, const ore_mouth_image_view * img,
                             const ore_mouth_pose * ref_pose, float step_can,
                             float * io_x, float * io_y, int max_iters) {
    if (!kp->ok) return 0.0f;
    ore_mouth_pose p = *ref_pose;
    p.cx             = *io_x;
    p.cy             = *io_y;
    const float ca   = cosf(p.angle) * p.scale;
    const float sa   = sinf(p.angle) * p.scale;

    float I_buf[KLT_IN_PAD];
    I_buf[49] = I_buf[50] = I_buf[51] = 0.0f;
    float last_corr = 0.0f;

    for (int iter = 0; iter < max_iters; ++iter) {
        ore_mouth_sample_patch_f32(img, &p, 0.0f, 0.0f, step_can, KLT_IN_W, KLT_IN_H, I_buf);

        float sum = 0.0f;
        for (int i = 0; i < KLT_IN_N; ++i) sum += I_buf[i];
        const float mean = sum / (float) KLT_IN_N;
        float       vsum = 0.0f;
        for (int i = 0; i < KLT_IN_N; ++i) {
            const float d = I_buf[i] - mean;
            I_buf[i] = d;
            vsum += d * d;
        }
        const float sd = sqrtf(vsum / (float) KLT_IN_N + 1e-4f);
        if (sd < 1.0f) return 0.0f;
        const float inv_sd = 1.0f / sd;
        for (int i = 0; i < KLT_IN_N; ++i) I_buf[i] *= inv_sd;

        float bx = 0.0f, by = 0.0f, corr = 0.0f;
#if ORE_KLT_NEON
        float32x4_t vbx = vdupq_n_f32(0.0f), vby = vbx, vc = vbx;
        for (int i = 0; i < KLT_IN_PAD; i += 4) {
            const float32x4_t vi = vld1q_f32(I_buf + i);
            const float32x4_t vt = vld1q_f32(kp->T + i);
            const float32x4_t ve = vsubq_f32(vi, vt);
            vbx = vmlaq_f32(vbx, vld1q_f32(kp->Tx + i), ve);
            vby = vmlaq_f32(vby, vld1q_f32(kp->Ty + i), ve);
            vc  = vmlaq_f32(vc,  vi, vt);
        }
        bx   = vaddvq_f32(vbx);
        by   = vaddvq_f32(vby);
        corr = vaddvq_f32(vc) / (float) KLT_IN_N;
#else
        for (int i = 0; i < KLT_IN_N; ++i) {
            const float e = I_buf[i] - kp->T[i];
            bx += kp->Tx[i] * e;
            by += kp->Ty[i] * e;
            corr += I_buf[i] * kp->T[i];
        }
        corr /= (float) KLT_IN_N;
#endif
        last_corr = corr;

        float du = kp->g00 * bx + kp->g01 * by;
        float dv = kp->g01 * bx + kp->g11 * by;
        if (du >  10.0f) du =  10.0f; else if (du < -10.0f) du = -10.0f;
        if (dv >  10.0f) dv =  10.0f; else if (dv < -10.0f) dv = -10.0f;

        p.cx -= (ca * du - sa * dv);
        p.cy -= (sa * du + ca * dv);

        if (du * du + dv * dv < 0.0025f) break;
    }
    *io_x = p.cx;
    *io_y = p.cy;
    return last_corr;
}

size_t ore_mouth_klt_state_size(void) { return sizeof(klt_state); }
void   ore_mouth_klt_init(void * mem) { memset(mem, 0, sizeof(klt_state)); }

void ore_mouth_klt_reset(void * mem, const ore_mouth_image_view * img, const ore_mouth_pose * vision_pose) {
    klt_state * st = (klt_state *) mem;
    st->key_pose   = *vision_pose;
    st->curr_pose  = *vision_pose;
    st->vel_x = st->vel_y = 0.0f;
    int ok_cnt = 0;
    for (int k = 0; k < KLT_NUM_PTS; ++k) {
        build_klt_patch(&st->l0[k], img, vision_pose, k_klt_u[k], k_klt_v[k], 4.0f);
        build_klt_patch(&st->l1[k], img, vision_pose, k_klt_u[k], k_klt_v[k], 2.0f);
        build_klt_patch(&st->l2[k], img, vision_pose, k_klt_u[k], k_klt_v[k], 1.2f);
        if (st->l1[k].ok || st->l2[k].ok) ok_cnt++;
    }
    st->initialized = (ok_cnt >= 3);
}

ore_mouth_track_step ore_mouth_klt_step(void * mem, const ore_mouth_image_view * img) {
    klt_state *          st = (klt_state *) mem;
    ore_mouth_track_step res;
    memset(&res, 0, sizeof(res));
    if (!st->initialized) { res.needs_vision = 1; return res; }

    const ore_mouth_pose prev = st->curr_pose;
    ore_mouth_pose       pred = prev;
    pred.cx += 0.55f * st->vel_x;
    pred.cy += 0.55f * st->vel_y;

    const float ca = cosf(pred.angle) * pred.scale;
    const float sa = sinf(pred.angle) * pred.scale;

    float tx[KLT_NUM_PTS], ty[KLT_NUM_PTS], w_base[KLT_NUM_PTS];
    int   good_pts = 0;
    float sum_corr = 0.0f;

    for (int k = 0; k < KLT_NUM_PTS; ++k) {
        float px = pred.cx + k_klt_u[k] * ca - k_klt_v[k] * sa;
        float py = pred.cy + k_klt_u[k] * sa + k_klt_v[k] * ca;

        if (st->l0[k].ok) (void) track_klt_patch(&st->l0[k], img, &pred, 4.0f, &px, &py, 3);
        float c1 = 0.0f, c2 = 0.0f;
        if (st->l1[k].ok) c1 = track_klt_patch(&st->l1[k], img, &pred, 2.0f, &px, &py, 3);
        if (st->l2[k].ok) c2 = track_klt_patch(&st->l2[k], img, &pred, 1.2f, &px, &py, 3);
        const float c = (st->l2[k].ok && st->l1[k].ok) ? (0.5f * c1 + 0.5f * c2) : (st->l1[k].ok ? c1 : c2);
        tx[k] = px; ty[k] = py;
        if (c > 0.50f) {
            const float g    = c - 0.45f;
            const float prox = (k >= 3 && k <= 9) ? 1.8f : 1.0f;
            w_base[k] = g * g * prox;
            good_pts++;
            sum_corr += c;
        } else {
            w_base[k] = 0.0f;
        }
    }

    if (good_pts < 3) {
        res.pose = prev; res.valid = 0; res.needs_vision = 1;
        return res;
    }

    float w[KLT_NUM_PTS];
    memcpy(w, w_base, sizeof(w));
    ore_mouth_pose fit         = pred;
    float          mean_reproj = 0.0f;

    for (int it = 0; it < 3; ++it) {
        if (!ore_mouth_fit_similarity_damped(k_klt_u, k_klt_v, tx, ty, w, KLT_NUM_PTS, &prev, 0.65f, &fit)) {
            fit = prev; break;
        }
        const float fca     = cosf(fit.angle) * fit.scale;
        const float fsa     = sinf(fit.angle) * fit.scale;
        const float huber_d = 2.5f * klt_maxf(fit.scale, 0.25f);
        float       rsum    = 0.0f, wsum = 0.0f;
        for (int k = 0; k < KLT_NUM_PTS; ++k) {
            if (w_base[k] <= 0.0f) { w[k] = 0.0f; continue; }
            const float ex  = tx[k] - (fit.cx + k_klt_u[k] * fca - k_klt_v[k] * fsa);
            const float ey  = ty[k] - (fit.cy + k_klt_u[k] * fsa + k_klt_v[k] * fca);
            const float err = klt_hypot(ex, ey);
            const float hw  = (err <= huber_d) ? 1.0f : (huber_d / err);
            w[k] = w_base[k] * hw;
            rsum += (err / klt_maxf(fit.scale, 1e-4f)) * w[k];
            wsum += w[k];
        }
        mean_reproj = (wsum > 1e-6f) ? (rsum / wsum) : 99.0f;
    }

    const float step_can  = klt_hypot(fit.cx - prev.cx, fit.cy - prev.cy) / klt_maxf(st->key_pose.scale, 1e-4f);
    const float drift_can = klt_hypot(fit.cx - st->key_pose.cx, fit.cy - st->key_pose.cy) / klt_maxf(st->key_pose.scale, 1e-4f);
    const float avg_corr  = sum_corr / (float) good_pts;

    st->vel_x     = fit.cx - prev.cx;
    st->vel_y     = fit.cy - prev.cy;
    st->curr_pose = fit;

    float conf = ((avg_corr - 0.55f) / 0.40f) * klt_minf(1.0f, (float) good_pts / 9.0f);
    if (mean_reproj > 3.0f) conf *= 0.6f;
    if (conf < 0.0f) conf = 0.0f;
    if (conf > 1.0f) conf = 1.0f;

    const float rel_s = fit.scale / st->key_pose.scale;
    res.pose          = fit;
    res.correlation   = avg_corr;
    res.confidence    = conf;
    res.step_can      = step_can;
    res.drift_can     = drift_can;
    res.valid         = (good_pts >= 4 && avg_corr > 0.50f) ? 1 : 0;
    res.needs_vision  = (avg_corr < 0.80f || good_pts < 6 || mean_reproj > 3.5f ||
                         step_can > 7.5f || drift_can > 28.0f ||
                         rel_s < 0.84f || rel_s > 1.18f) ? 1 : 0;
    return res;
}
