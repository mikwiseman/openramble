// ore_mouth_track_anchor_klt.c - Landmark-anchored yaw-adaptive pyramidal KLT tracker (default).
#include "ore_mouth.h"
#include "ore_base.h"

#include <math.h>
#include <string.h>

#if ORE_ARM64
#include <arm_neon.h>
#define ORE_AKLT_NEON 1
#else
#define ORE_AKLT_NEON 0
#endif

#define AKLT_NUM_PTS 12
#define AKLT_PW      9
#define AKLT_PH      9
#define AKLT_PN      (AKLT_PW * AKLT_PH)
#define AKLT_IN_W    7
#define AKLT_IN_H    7
#define AKLT_IN_N    49
#define AKLT_IN_PAD  52

typedef struct {
    float   T[AKLT_IN_PAD];
    float   Tx[AKLT_IN_PAD];
    float   Ty[AKLT_IN_PAD];
    float   g00, g01, g11;
    int32_t ok;
} aklt_patch;

typedef struct {
    float          pt_u[AKLT_NUM_PTS];
    float          pt_v[AKLT_NUM_PTS];
    float          pt_prior[AKLT_NUM_PTS];
    float          step_l0, step_l1, step_l2;
    aklt_patch     l0[AKLT_NUM_PTS];
    aklt_patch     l1[AKLT_NUM_PTS];
    aklt_patch     l2[AKLT_NUM_PTS];
    aklt_patch     prev_c[4];
    ore_mouth_pose key_pose;
    ore_mouth_pose curr_pose;
    float          vel_x, vel_y;
    float          key_yaw_abs;
    int32_t        initialized;
} aklt_state;

static inline float aklt_hypot(float x, float y) { return sqrtf(x * x + y * y); }
static inline float aklt_maxf(float a, float b)  { return a > b ? a : b; }
static inline float aklt_minf(float a, float b)  { return a < b ? a : b; }

static void build_patch(aklt_patch * kp, const ore_mouth_image_view * img,
                        const ore_mouth_pose * pose, float u, float v, float step_can) {
    float raw[AKLT_PN];
    ore_mouth_sample_patch_f32(img, pose, u, v, step_can, AKLT_PW, AKLT_PH, raw);

    float sum = 0.0f;
    for (int r = 1; r <= AKLT_IN_H; ++r)
        for (int c = 1; c <= AKLT_IN_W; ++c)
            sum += raw[r * AKLT_PW + c];
    const float mean = sum * (1.0f / (float) AKLT_IN_N);

    float vsum = 0.0f;
    for (int r = 1; r <= AKLT_IN_H; ++r)
        for (int c = 1; c <= AKLT_IN_W; ++c) {
            const float d = raw[r * AKLT_PW + c] - mean;
            vsum += d * d;
        }
    const float sd = sqrtf(vsum * (1.0f / (float) AKLT_IN_N) + 1e-4f);
    if (sd < 1.2f) { kp->ok = 0; return; }
    const float inv_sd = 1.0f / sd;
    for (int i = 0; i < AKLT_PN; ++i) raw[i] = (raw[i] - mean) * inv_sd;

    memset(kp->T,  0, sizeof(kp->T));
    memset(kp->Tx, 0, sizeof(kp->Tx));
    memset(kp->Ty, 0, sizeof(kp->Ty));

    float       h00   = 0.0f, h01 = 0.0f, h11 = 0.0f;
    const float inv2s = 0.5f / step_can;
    int         idx   = 0;
    for (int r = 1; r <= AKLT_IN_H; ++r) {
        for (int c = 1; c <= AKLT_IN_W; ++c) {
            const int   p  = r * AKLT_PW + c;
            const float gx = (raw[p + 1] - raw[p - 1]) * inv2s;
            const float gy = (raw[p + AKLT_PW] - raw[p - AKLT_PW]) * inv2s;
            kp->T[idx]  = raw[p];
            kp->Tx[idx] = gx;
            kp->Ty[idx] = gy;
            h00 += gx * gx;
            h01 += gx * gy;
            h11 += gy * gy;
            idx++;
        }
    }

    const float tr      = h00 + h11;
    const float disc    = sqrtf(aklt_maxf(0.0f, (h00 - h11) * (h00 - h11) + 4.0f * h01 * h01));
    const float lam_min = 0.5f * (tr - disc);
    const float damp    = 1e-3f * tr + 1e-5f;
    h00 += damp;
    h11 += damp;
    const float det = h00 * h11 - h01 * h01;
    if (det < 1e-8f || lam_min < 0.004f) { kp->ok = 0; return; }
    const float inv_det = 1.0f / det;
    kp->g00 =  h11 * inv_det;
    kp->g01 = -h01 * inv_det;
    kp->g11 =  h00 * inv_det;
    kp->ok  = 1;
}

static float track_patch(const aklt_patch * kp, const ore_mouth_image_view * img,
                         const ore_mouth_pose * ref_pose, float step_can,
                         float * io_x, float * io_y, int max_iters) {
    if (!kp->ok) return 0.0f;
    ore_mouth_pose p  = *ref_pose;
    p.cx              = *io_x;
    p.cy              = *io_y;
    const float ca    = cosf(p.angle) * p.scale;
    const float sa    = sinf(p.angle) * p.scale;

    float I_buf[AKLT_IN_PAD];
    I_buf[49] = I_buf[50] = I_buf[51] = 0.0f;
    float last_corr = 0.0f;

    for (int iter = 0; iter < max_iters; ++iter) {
        ore_mouth_sample_patch_f32(img, &p, 0.0f, 0.0f, step_can, AKLT_IN_W, AKLT_IN_H, I_buf);

#if ORE_AKLT_NEON
        float32x4_t vs = vdupq_n_f32(0.0f);
        for (int i = 0; i < 48; i += 4) vs = vaddq_f32(vs, vld1q_f32(I_buf + i));
        const float mean = (vaddvq_f32(vs) + I_buf[48]) * (1.0f / (float) AKLT_IN_N);
        const float32x4_t vm = vdupq_n_f32(mean);
        float32x4_t       vv = vdupq_n_f32(0.0f);
        for (int i = 0; i < 48; i += 4) {
            const float32x4_t d = vsubq_f32(vld1q_f32(I_buf + i), vm);
            vst1q_f32(I_buf + i, d);
            vv = vmlaq_f32(vv, d, d);
        }
        I_buf[48] -= mean;
        const float var = (vaddvq_f32(vv) + I_buf[48] * I_buf[48]) * (1.0f / (float) AKLT_IN_N);
        const float sd  = sqrtf(var + 1e-4f);
        if (sd < 0.8f) return 0.0f;
        const float       inv_sd = 1.0f / sd;
        const float32x4_t vinv   = vdupq_n_f32(inv_sd);
        for (int i = 0; i < 48; i += 4) {
            vst1q_f32(I_buf + i, vmulq_f32(vld1q_f32(I_buf + i), vinv));
        }
        I_buf[48] *= inv_sd;

        float32x4_t vbx = vdupq_n_f32(0.0f);
        float32x4_t vby = vdupq_n_f32(0.0f);
        float32x4_t vc  = vdupq_n_f32(0.0f);
        for (int i = 0; i < AKLT_IN_PAD; i += 4) {
            const float32x4_t vi = vld1q_f32(I_buf + i);
            const float32x4_t vt = vld1q_f32(kp->T + i);
            const float32x4_t ve = vsubq_f32(vi, vt);
            vbx = vmlaq_f32(vbx, vld1q_f32(kp->Tx + i), ve);
            vby = vmlaq_f32(vby, vld1q_f32(kp->Ty + i), ve);
            vc  = vmlaq_f32(vc,  vi, vt);
        }
        const float bx   = vaddvq_f32(vbx);
        const float by   = vaddvq_f32(vby);
        const float corr = vaddvq_f32(vc) * (1.0f / (float) AKLT_IN_N);
#else
        float sum = 0.0f;
        for (int i = 0; i < AKLT_IN_N; ++i) sum += I_buf[i];
        const float mean = sum * (1.0f / (float) AKLT_IN_N);
        float vsum = 0.0f;
        for (int i = 0; i < AKLT_IN_N; ++i) {
            const float d = I_buf[i] - mean;
            I_buf[i] = d;
            vsum += d * d;
        }
        const float sd = sqrtf(vsum * (1.0f / (float) AKLT_IN_N) + 1e-4f);
        if (sd < 0.8f) return 0.0f;
        const float inv_sd = 1.0f / sd;
        for (int i = 0; i < AKLT_IN_N; ++i) I_buf[i] *= inv_sd;
        float bx = 0.0f, by = 0.0f, corr = 0.0f;
        for (int i = 0; i < AKLT_IN_N; ++i) {
            const float e = I_buf[i] - kp->T[i];
            bx += kp->Tx[i] * e;
            by += kp->Ty[i] * e;
            corr += I_buf[i] * kp->T[i];
        }
        corr *= (1.0f / (float) AKLT_IN_N);
#endif
        last_corr = corr;

        float       du  = kp->g00 * bx + kp->g01 * by;
        float       dv  = kp->g01 * bx + kp->g11 * by;
        const float lim = 4.0f * step_can;
        if (du >  lim) du =  lim; else if (du < -lim) du = -lim;
        if (dv >  lim) dv =  lim; else if (dv < -lim) dv = -lim;

        p.cx -= (ca * du - sa * dv);
        p.cy -= (sa * du + ca * dv);

        if (du * du + dv * dv < 0.0020f) break;
    }
    *io_x = p.cx;
    *io_y = p.cy;
    return last_corr;
}

static inline void src_to_can(const ore_mouth_pose * pose, float sx, float sy,
                              float * out_u, float * out_v) {
    const float dx    = sx - pose->cx;
    const float dy    = sy - pose->cy;
    const float inv_s = 1.0f / aklt_maxf(pose->scale, 1e-5f);
    const float c     = cosf(pose->angle) * inv_s;
    const float s     = sinf(pose->angle) * inv_s;
    *out_u =  c * dx + s * dy;
    *out_v = -s * dx + c * dy;
}

size_t ore_mouth_aklt_state_size(void) { return sizeof(aklt_state); }
void   ore_mouth_aklt_init(void * mem) { memset(mem, 0, sizeof(aklt_state)); }

void ore_mouth_aklt_reset_anchor(void * mem, const ore_mouth_image_view * img,
                                 const ore_mouth_pose * vision_pose,
                                 const ore_mouth_vision_anchor * anc) {
    aklt_state * st = (aklt_state *) mem;
    st->key_pose    = *vision_pose;
    st->curr_pose   = *vision_pose;
    st->vel_x = st->vel_y = 0.0f;

    const float s = aklt_maxf(vision_pose->scale, 0.20f);
    st->step_l2   = aklt_maxf(1.5f, 0.90f / s);
    st->step_l1   = st->step_l2 * 1.90f;
    st->step_l0   = st->step_l1 * 1.90f;

    if (anc && (anc->mouth_r_x != 0.0f || anc->mouth_l_x != 0.0f)) {
        st->key_yaw_abs = fabsf(anc->vision_yaw);
        float px[AKLT_NUM_PTS], py[AKLT_NUM_PTS];
        const float pri[AKLT_NUM_PTS] = {
            2.4f, 2.4f, 2.4f, 2.2f,
            1.8f, 1.8f, 1.6f, 1.2f,
            1.3f, 1.3f, 0.6f, 0.6f
        };
        px[0]  = anc->mouth_l_x; py[0] = anc->mouth_l_y;
        px[1]  = anc->mouth_r_x; py[1] = anc->mouth_r_y;
        px[2]  = 0.5f * (anc->nose_base_x + anc->lips_x);
        py[2]  = 0.5f * (anc->nose_base_y + anc->lips_y);
        px[3]  = anc->nose_base_x; py[3] = anc->nose_base_y;
        px[4]  = 0.5f * (anc->nose_base_x + anc->mouth_l_x);
        py[4]  = 0.5f * (anc->nose_base_y + anc->mouth_l_y);
        px[5]  = 0.5f * (anc->nose_base_x + anc->mouth_r_x);
        py[5]  = 0.5f * (anc->nose_base_y + anc->mouth_r_y);
        px[6]  = anc->lips_x; py[6] = anc->lips_y;
        px[7]  = anc->lips_x + 0.42f * (anc->lips_x - anc->nose_base_x);
        py[7]  = anc->lips_y + 0.42f * (anc->lips_y - anc->nose_base_y);
        px[8]  = 0.45f * anc->left_eye_x  + 0.55f * anc->mouth_l_x;
        py[8]  = 0.45f * anc->left_eye_y  + 0.55f * anc->mouth_l_y;
        px[9]  = 0.45f * anc->right_eye_x + 0.55f * anc->mouth_r_x;
        py[9]  = 0.45f * anc->right_eye_y + 0.55f * anc->mouth_r_y;
        px[10] = anc->left_eye_x;  py[10] = anc->left_eye_y;
        px[11] = anc->right_eye_x; py[11] = anc->right_eye_y;

        for (int k = 0; k < AKLT_NUM_PTS; ++k) {
            src_to_can(vision_pose, px[k], py[k], &st->pt_u[k], &st->pt_v[k]);
            st->pt_prior[k] = pri[k];
        }
    } else {
        st->key_yaw_abs = 0.0f;
        static const float fu[AKLT_NUM_PTS] = { -16, 16, 0, 0, -9, 9, 0, 0, -18, 18, -24, 24 };
        static const float fv[AKLT_NUM_PTS] = {   0,  0,-11,-22,-11,-11, 0, 10,-26,-26,-62,-62 };
        static const float fp[AKLT_NUM_PTS] = { 2.4f,2.4f,2.4f,2.2f,1.8f,1.8f,1.6f,1.2f,1.3f,1.3f,0.6f,0.6f };
        for (int k = 0; k < AKLT_NUM_PTS; ++k) {
            st->pt_u[k] = fu[k]; st->pt_v[k] = fv[k]; st->pt_prior[k] = fp[k];
        }
    }

    int ok_cnt = 0;
    for (int k = 0; k < AKLT_NUM_PTS; ++k) {
        build_patch(&st->l0[k], img, vision_pose, st->pt_u[k], st->pt_v[k], st->step_l0);
        build_patch(&st->l1[k], img, vision_pose, st->pt_u[k], st->pt_v[k], st->step_l1);
        build_patch(&st->l2[k], img, vision_pose, st->pt_u[k], st->pt_v[k], st->step_l2);
        if (st->l1[k].ok || st->l2[k].ok) ok_cnt++;
    }
    for (int k = 0; k < 4; ++k) st->prev_c[k] = st->l1[k];
    st->initialized = (ok_cnt >= 3);
}

void ore_mouth_aklt_reset(void * mem, const ore_mouth_image_view * img, const ore_mouth_pose * vision_pose) {
    ore_mouth_aklt_reset_anchor(mem, img, vision_pose, NULL);
}

ore_mouth_track_step ore_mouth_aklt_step(void * mem, const ore_mouth_image_view * img) {
    aklt_state *         st = (aklt_state *) mem;
    ore_mouth_track_step res;
    memset(&res, 0, sizeof(res));
    if (!st->initialized) { res.needs_vision = 1; return res; }

    const ore_mouth_pose prev = st->curr_pose;
    ore_mouth_pose       pred = prev;
    pred.cx += 0.50f * st->vel_x;
    pred.cy += 0.50f * st->vel_y;

    const float prev_vel_can = aklt_hypot(st->vel_x, st->vel_y) / aklt_maxf(st->key_pose.scale, 1e-4f);
    if (prev_vel_can > 1.5f) {
        const float ca = cosf(pred.angle) * pred.scale;
        const float sa = sinf(pred.angle) * pred.scale;
        float sdx = 0.0f, sdy = 0.0f, sw = 0.0f;
        for (int k = 0; k < 4; ++k) {
            if (!st->prev_c[k].ok) continue;
            const float bx = pred.cx + st->pt_u[k] * ca - st->pt_v[k] * sa;
            const float by = pred.cy + st->pt_u[k] * sa + st->pt_v[k] * ca;
            float       px = bx, py = by;
            const float c  = track_patch(&st->prev_c[k], img, &pred, st->step_l1, &px, &py, 3);
            if (c > 0.72f) {
                const float w = (c - 0.65f);
                sdx += w * (px - bx);
                sdy += w * (py - by);
                sw  += w;
            }
        }
        if (sw > 0.1f) {
            pred.cx += sdx / sw;
            pred.cy += sdy / sw;
        }
    }

    const float ca = cosf(pred.angle) * pred.scale;
    const float sa = sinf(pred.angle) * pred.scale;

    float tx[AKLT_NUM_PTS], ty[AKLT_NUM_PTS], w_base[AKLT_NUM_PTS];
    int   good_pts = 0;
    float sum_corr = 0.0f;

    for (int k = 0; k < AKLT_NUM_PTS; ++k) {
        float px = pred.cx + st->pt_u[k] * ca - st->pt_v[k] * sa;
        float py = pred.cy + st->pt_u[k] * sa + st->pt_v[k] * ca;

        if (st->l0[k].ok) (void) track_patch(&st->l0[k], img, &pred, st->step_l0, &px, &py, 3);
        float c1 = 0.0f, c2 = 0.0f;
        if (st->l1[k].ok) c1 = track_patch(&st->l1[k], img, &pred, st->step_l1, &px, &py, 4);
        if (st->l2[k].ok) c2 = track_patch(&st->l2[k], img, &pred, st->step_l2, &px, &py, 5);
        const float c = (st->l2[k].ok && st->l1[k].ok) ? (0.4f * c1 + 0.6f * c2) : (st->l2[k].ok ? c2 : c1);

        tx[k] = px; ty[k] = py;
        if (c > 0.50f) {
            const float g = c - 0.45f;
            w_base[k] = g * g * st->pt_prior[k];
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

    float w[AKLT_NUM_PTS];
    memcpy(w, w_base, sizeof(w));
    ore_mouth_pose fit         = pred;
    float          mean_reproj = 0.0f;
    const float    sa_alpha    = (st->key_pose.scale < 0.75f) ? 0.35f : 0.65f;

    for (int it = 0; it < 3; ++it) {
        if (!ore_mouth_fit_similarity_damped(st->pt_u, st->pt_v, tx, ty, w, AKLT_NUM_PTS, &prev, sa_alpha, &fit)) {
            fit = prev; break;
        }
        const float fca     = cosf(fit.angle) * fit.scale;
        const float fsa     = sinf(fit.angle) * fit.scale;
        const float huber_d = 2.2f * aklt_maxf(fit.scale, 0.25f);
        float       rsum    = 0.0f, wsum = 0.0f;
        for (int k = 0; k < AKLT_NUM_PTS; ++k) {
            if (w_base[k] <= 0.0f) { w[k] = 0.0f; continue; }
            const float ex  = tx[k] - (fit.cx + st->pt_u[k] * fca - st->pt_v[k] * fsa);
            const float ey  = ty[k] - (fit.cy + st->pt_u[k] * fsa + st->pt_v[k] * fca);
            const float err = aklt_hypot(ex, ey);
            const float hw  = (err <= huber_d) ? 1.0f : (huber_d / err);
            w[k] = w_base[k] * hw;
            rsum += (err / aklt_maxf(fit.scale, 1e-4f)) * w[k];
            wsum += w[k];
        }
        mean_reproj = (wsum > 1e-6f) ? (rsum / wsum) : 99.0f;
    }

    const float step_can  = aklt_hypot(fit.cx - prev.cx, fit.cy - prev.cy) / aklt_maxf(st->key_pose.scale, 1e-4f);
    const float drift_can = aklt_hypot(fit.cx - st->key_pose.cx, fit.cy - st->key_pose.cy) / aklt_maxf(st->key_pose.scale, 1e-4f);
    const float avg_corr  = sum_corr / (float) good_pts;

    if (step_can > 1.2f || avg_corr < 0.90f) {
        for (int k = 0; k < 4; ++k)
            build_patch(&st->prev_c[k], img, &fit, st->pt_u[k], st->pt_v[k], st->step_l1);
    }

    st->vel_x     = fit.cx - prev.cx;
    st->vel_y     = fit.cy - prev.cy;
    st->curr_pose = fit;

    float conf = ((avg_corr - 0.55f) / 0.40f) * aklt_minf(1.0f, (float) good_pts / 9.0f);
    if (mean_reproj > 2.5f) conf *= 0.6f;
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
