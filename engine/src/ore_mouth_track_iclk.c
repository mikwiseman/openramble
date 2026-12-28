// ore_mouth_track_iclk.c - Orthogonal 3-level rigid-lower-face Inverse Compositional LK tracker.
#include "ore_mouth.h"
#include "ore_base.h"

#include <math.h>
#include <string.h>

#if ORE_ARM64
#include <arm_neon.h>
#define ORE_ICLK_NEON 1
#else
#define ORE_ICLK_NEON 0
#endif

#define ICLK_L0_W  16
#define ICLK_L0_H  16
#define ICLK_L0_N  (ICLK_L0_W * ICLK_L0_H)
#define ICLK_L1_W  20
#define ICLK_L1_H  20
#define ICLK_L1_N  (ICLK_L1_W * ICLK_L1_H)
#define ICLK_L2_W  28
#define ICLK_L2_H  24
#define ICLK_L2_N  (ICLK_L2_W * ICLK_L2_H)
#define ICLK_MAX_N ICLK_L2_N

typedef struct {
    int32_t w, h, n;
    float   off_u, off_v, step_can;
    float   mask[ICLK_MAX_N];
    float   w_sum;
    float   T[ICLK_MAX_N];
    float   wSD0[ICLK_MAX_N];
    float   wSD1[ICLK_MAX_N];
    float   wSD2[ICLK_MAX_N];
    float   wSD3[ICLK_MAX_N];
    float   H_inv[16];
    int32_t ready;
} iclk_level;

typedef struct {
    iclk_level     lv[3];
    iclk_level     prev_mid;
    ore_mouth_pose key_pose;
    ore_mouth_pose curr_pose;
    float          vel_x, vel_y;
    int32_t        frames_since_key;
    int32_t        initialized;
} iclk_state;

static inline float iclk_hypot(float x, float y) { return sqrtf(x * x + y * y); }
static inline float iclk_maxf(float a, float b)  { return a > b ? a : b; }

static int invert_4x4(const double M[16], float out[16]) {
    double A[4][8];
    for (int r = 0; r < 4; ++r) {
        for (int c = 0; c < 4; ++c) {
            A[r][c]     = M[r * 4 + c];
            A[r][c + 4] = (r == c) ? 1.0 : 0.0;
        }
    }
    for (int col = 0; col < 4; ++col) {
        int    piv  = col;
        double best = fabs(A[col][col]);
        for (int r = col + 1; r < 4; ++r) {
            const double v = fabs(A[r][col]);
            if (v > best) { best = v; piv = r; }
        }
        if (best < 1e-12) return 0;
        if (piv != col) {
            for (int j = 0; j < 8; ++j) {
                const double tmp = A[col][j]; A[col][j] = A[piv][j]; A[piv][j] = tmp;
            }
        }
        const double inv = 1.0 / A[col][col];
        for (int j = 0; j < 8; ++j) A[col][j] *= inv;
        for (int r = 0; r < 4; ++r) {
            if (r == col) continue;
            const double f = A[r][col];
            for (int j = 0; j < 8; ++j) A[r][j] -= f * A[col][j];
        }
    }
    for (int r = 0; r < 4; ++r)
        for (int c = 0; c < 4; ++c)
            out[r * 4 + c] = (float) A[r][c + 4];
    return 1;
}

static void init_mask(iclk_level * lv) {
    const float hw   = 0.5f * (float) (lv->w - 1);
    const float hh   = 0.5f * (float) (lv->h - 1);
    float       wsum = 0.0f;
    for (int r = 0; r < lv->h; ++r) {
        const float v        = lv->off_v + ((float) r - hh) * lv->step_can;
        const int   border_r = (r == 0 || r == lv->h - 1);
        for (int c = 0; c < lv->w; ++c) {
            const float u        = lv->off_u + ((float) c - hw) * lv->step_can;
            const int   border_c = (c == 0 || c == lv->w - 1);
            float       w        = 0.0f;
            if (!border_r && !border_c) {
                const float eu = (u - lv->off_u) / (hw * lv->step_can + 1.0f);
                const float ev = (v - lv->off_v) / (hh * lv->step_can + 1.0f);
                w = expf(-0.9f * (eu * eu + ev * ev));
                const float mu = u / 13.0f;
                const float mv = (v - 2.0f) / 8.0f;
                const float m2 = mu * mu + mv * mv;
                if (m2 < 1.5f) w *= (0.40f + 0.60f * (1.0f - expf(-2.5f * m2 * m2)));
                const float nu = u / 22.0f;
                const float nv = (v + 18.0f) / 14.0f;
                if (nu * nu + nv * nv < 1.0f) w *= 1.30f;
            }
            lv->mask[r * lv->w + c] = w;
            wsum += w;
        }
    }
    lv->w_sum = wsum;
}

static float normalize_weighted(float * buf, const float * mask, float w_sum, int n) {
#if ORE_ICLK_NEON
    float32x4_t vm = vdupq_n_f32(0.0f);
    for (int i = 0; i < n; i += 4) vm = vmlaq_f32(vm, vld1q_f32(buf + i), vld1q_f32(mask + i));
    const float       mean  = vaddvq_f32(vm) / w_sum;
    const float32x4_t vmean = vdupq_n_f32(mean);
    float32x4_t       vv    = vdupq_n_f32(0.0f);
    for (int i = 0; i < n; i += 4) {
        const float32x4_t d = vsubq_f32(vld1q_f32(buf + i), vmean);
        vst1q_f32(buf + i, d);
        vv = vmlaq_f32(vv, vmulq_f32(d, d), vld1q_f32(mask + i));
    }
    const float       sd   = sqrtf(vaddvq_f32(vv) / w_sum + 1e-4f);
    const float32x4_t vinv = vdupq_n_f32(1.0f / sd);
    for (int i = 0; i < n; i += 4) vst1q_f32(buf + i, vmulq_f32(vld1q_f32(buf + i), vinv));
    return sd;
#else
    float sum = 0.0f;
    for (int i = 0; i < n; ++i) sum += buf[i] * mask[i];
    const float mean = sum / w_sum;
    float       vsum = 0.0f;
    for (int i = 0; i < n; ++i) {
        const float d = buf[i] - mean;
        buf[i] = d;
        vsum += d * d * mask[i];
    }
    const float sd  = sqrtf(vsum / w_sum + 1e-4f);
    const float inv = 1.0f / sd;
    for (int i = 0; i < n; ++i) buf[i] *= inv;
    return sd;
#endif
}

static void build_level(iclk_level * lv, const ore_mouth_image_view * img, const ore_mouth_pose * pose) {
    ore_mouth_sample_patch_f32(img, pose, lv->off_u, lv->off_v, lv->step_can, lv->w, lv->h, lv->T);
    const float sd = normalize_weighted(lv->T, lv->mask, lv->w_sum, lv->n);
    if (sd < 1.2f) { lv->ready = 0; return; }

    const float hw       = 0.5f * (float) (lv->w - 1);
    const float hh       = 0.5f * (float) (lv->h - 1);
    const float inv2step = 0.5f / lv->step_can;
    double      H[16];
    memset(H, 0, sizeof(H));

    memset(lv->wSD0, 0, (size_t) lv->n * sizeof(float));
    memset(lv->wSD1, 0, (size_t) lv->n * sizeof(float));
    memset(lv->wSD2, 0, (size_t) lv->n * sizeof(float));
    memset(lv->wSD3, 0, (size_t) lv->n * sizeof(float));

    for (int r = 1; r < lv->h - 1; ++r) {
        const float vl = ((float) r - hh) * lv->step_can;
        for (int c = 1; c < lv->w - 1; ++c) {
            const int   idx = r * lv->w + c;
            const float w   = lv->mask[idx];
            if (w <= 0.0f) continue;
            const float ul = ((float) c - hw) * lv->step_can;
            const float tx = (lv->T[idx + 1] - lv->T[idx - 1]) * inv2step;
            const float ty = (lv->T[idx + lv->w] - lv->T[idx - lv->w]) * inv2step;
            float       sd_vec[4];
            sd_vec[0] = tx;
            sd_vec[1] = ty;
            sd_vec[2] = ul * tx + vl * ty;
            sd_vec[3] = -vl * tx + ul * ty;
            lv->wSD0[idx] = w * sd_vec[0];
            lv->wSD1[idx] = w * sd_vec[1];
            lv->wSD2[idx] = w * sd_vec[2];
            lv->wSD3[idx] = w * sd_vec[3];
            for (int a = 0; a < 4; ++a)
                for (int b = a; b < 4; ++b)
                    H[a * 4 + b] += (double) w * (double) sd_vec[a] * (double) sd_vec[b];
        }
    }
    for (int a = 0; a < 4; ++a)
        for (int b = 0; b < a; ++b)
            H[a * 4 + b] = H[b * 4 + a];

    H[0]  += 1e-3;
    H[5]  += 1e-3;
    H[10] += 0.35 * H[10] + 2.0;
    H[15] += 0.35 * H[15] + 2.0;

    lv->ready = invert_4x4(H, lv->H_inv);
}

static float run_level(const iclk_level * lv, const ore_mouth_image_view * img,
                       ore_mouth_pose * pose, int max_iters, int allow_sa) {
    if (!lv->ready) return 0.0f;
    float I_buf[ICLK_MAX_N];
    float last_corr = 0.0f;

    for (int iter = 0; iter < max_iters; ++iter) {
        ore_mouth_sample_patch_f32(img, pose, lv->off_u, lv->off_v, lv->step_can, lv->w, lv->h, I_buf);
        const float sd = normalize_weighted(I_buf, lv->mask, lv->w_sum, lv->n);
        if (sd < 1.0f) return 0.0f;

        float b0 = 0.0f, b1 = 0.0f, b2 = 0.0f, b3 = 0.0f, corr_num = 0.0f;
#if ORE_ICLK_NEON
        float32x4_t vb0 = vdupq_n_f32(0.0f), vb1 = vb0, vb2 = vb0, vb3 = vb0, vc = vb0;
        for (int i = 0; i < lv->n; i += 4) {
            const float32x4_t vi = vld1q_f32(I_buf + i);
            const float32x4_t vt = vld1q_f32(lv->T + i);
            const float32x4_t ve = vsubq_f32(vi, vt);
            vb0 = vmlaq_f32(vb0, vld1q_f32(lv->wSD0 + i), ve);
            vb1 = vmlaq_f32(vb1, vld1q_f32(lv->wSD1 + i), ve);
            vb2 = vmlaq_f32(vb2, vld1q_f32(lv->wSD2 + i), ve);
            vb3 = vmlaq_f32(vb3, vld1q_f32(lv->wSD3 + i), ve);
            vc  = vmlaq_f32(vc,  vmulq_f32(vi, vt), vld1q_f32(lv->mask + i));
        }
        b0 = vaddvq_f32(vb0); b1 = vaddvq_f32(vb1);
        b2 = vaddvq_f32(vb2); b3 = vaddvq_f32(vb3);
        corr_num = vaddvq_f32(vc);
#else
        for (int i = 0; i < lv->n; ++i) {
            const float e = I_buf[i] - lv->T[i];
            b0 += lv->wSD0[i] * e; b1 += lv->wSD1[i] * e;
            b2 += lv->wSD2[i] * e; b3 += lv->wSD3[i] * e;
            corr_num += I_buf[i] * lv->T[i] * lv->mask[i];
        }
#endif
        last_corr = corr_num / lv->w_sum;

        const float * Hi = lv->H_inv;
        float du = Hi[0] * b0 + Hi[1] * b1 + Hi[2] * b2 + Hi[3] * b3;
        float dv = Hi[4] * b0 + Hi[5] * b1 + Hi[6] * b2 + Hi[7] * b3;
        float ds = allow_sa ? (Hi[8]  * b0 + Hi[9]  * b1 + Hi[10] * b2 + Hi[11] * b3) : 0.0f;
        float da = allow_sa ? (Hi[12] * b0 + Hi[13] * b1 + Hi[14] * b2 + Hi[15] * b3) : 0.0f;

        if (du >  15.0f) du =  15.0f; else if (du < -15.0f) du = -15.0f;
        if (dv >  15.0f) dv =  15.0f; else if (dv < -15.0f) dv = -15.0f;
        if (ds >  0.05f) ds =  0.05f; else if (ds < -0.05f) ds = -0.05f;
        if (da >  0.06f) da =  0.06f; else if (da < -0.06f) da = -0.06f;

        const float c1  = 1.0f + ds;
        const float det = c1 * c1 + da * da;
        if (det < 0.25f) break;
        const float inv_det = 1.0f / det;
        const float qx      = lv->off_u + du;
        const float qy      = lv->off_v + dv;
        const float inv_qx  = ( c1 * qx + da * qy) * inv_det;
        const float inv_qy  = (-da * qx + c1 * qy) * inv_det;
        const float dm_u    = lv->off_u - inv_qx;
        const float dm_v    = lv->off_v - inv_qy;
        const float ca      = cosf(pose->angle) * pose->scale;
        const float sa      = sinf(pose->angle) * pose->scale;

        pose->cx    += ca * dm_u - sa * dm_v;
        pose->cy    += sa * dm_u + ca * dm_v;
        pose->scale /= sqrtf(det);
        pose->angle -= atan2f(da, c1);

        if (du * du + dv * dv < 0.0025f && ds * ds + da * da < 1e-6f) break;
    }
    return last_corr;
}

size_t ore_mouth_iclk_state_size(void) { return sizeof(iclk_state); }

void ore_mouth_iclk_init(void * mem) {
    iclk_state * st = (iclk_state *) mem;
    memset(st, 0, sizeof(*st));

    st->lv[0].w = ICLK_L0_W; st->lv[0].h = ICLK_L0_H; st->lv[0].n = ICLK_L0_N;
    st->lv[0].off_u = 0.0f; st->lv[0].off_v = -16.0f; st->lv[0].step_can = 5.0f;
    init_mask(&st->lv[0]);

    st->lv[1].w = ICLK_L1_W; st->lv[1].h = ICLK_L1_H; st->lv[1].n = ICLK_L1_N;
    st->lv[1].off_u = 0.0f; st->lv[1].off_v = -14.0f; st->lv[1].step_can = 3.0f;
    init_mask(&st->lv[1]);

    st->lv[2].w = ICLK_L2_W; st->lv[2].h = ICLK_L2_H; st->lv[2].n = ICLK_L2_N;
    st->lv[2].off_u = 0.0f; st->lv[2].off_v = -12.0f; st->lv[2].step_can = 1.8f;
    init_mask(&st->lv[2]);

    st->prev_mid = st->lv[1];
}

void ore_mouth_iclk_reset(void * mem, const ore_mouth_image_view * img, const ore_mouth_pose * vision_pose) {
    iclk_state * st      = (iclk_state *) mem;
    st->key_pose         = *vision_pose;
    st->curr_pose        = *vision_pose;
    st->vel_x = st->vel_y = 0.0f;
    st->frames_since_key = 0;
    for (int l = 0; l < 3; ++l) build_level(&st->lv[l], img, vision_pose);
    st->prev_mid    = st->lv[1];
    st->initialized = (st->lv[1].ready && st->lv[2].ready);
}

ore_mouth_track_step ore_mouth_iclk_step(void * mem, const ore_mouth_image_view * img) {
    iclk_state *         st = (iclk_state *) mem;
    ore_mouth_track_step res;
    memset(&res, 0, sizeof(res));
    if (!st->initialized) { res.needs_vision = 1; return res; }

    const ore_mouth_pose prev = st->curr_pose;
    ore_mouth_pose       f2f  = prev;
    f2f.cx += 0.55f * st->vel_x;
    f2f.cy += 0.55f * st->vel_y;
    const float c_f2f = run_level(&st->prev_mid, img, &f2f, 4, 0);

    ore_mouth_pose pred = (c_f2f > 0.70f) ? f2f : prev;
    const float    c0   = run_level(&st->lv[0], img, &pred, 4, 0);
    const float    c1   = run_level(&st->lv[1], img, &pred, 4, 1);
    float          c2   = run_level(&st->lv[2], img, &pred, 4, 1);

    if (c2 < 0.72f && c_f2f > 0.85f) {
        pred                 = f2f;
        ore_mouth_pose probe = f2f;
        c2                   = run_level(&st->lv[2], img, &probe, 1, 0);
    }

    const float min_s = st->key_pose.scale * 0.78f;
    const float max_s = st->key_pose.scale * 1.28f;
    if (pred.scale < min_s) pred.scale = min_s;
    if (pred.scale > max_s) pred.scale = max_s;
    const float da = pred.angle - st->key_pose.angle;
    if (da >  0.35f) pred.angle = st->key_pose.angle + 0.35f;
    if (da < -0.35f) pred.angle = st->key_pose.angle - 0.35f;

    build_level(&st->prev_mid, img, &pred);

    const float step_can  = iclk_hypot(pred.cx - prev.cx, pred.cy - prev.cy) / iclk_maxf(st->key_pose.scale, 1e-4f);
    const float drift_can = iclk_hypot(pred.cx - st->key_pose.cx, pred.cy - st->key_pose.cy) / iclk_maxf(st->key_pose.scale, 1e-4f);

    st->vel_x     = pred.cx - prev.cx;
    st->vel_y     = pred.cy - prev.cy;
    st->curr_pose = pred;
    st->frames_since_key++;

    const float corr = 0.65f * c2 + 0.25f * c1 + 0.10f * c0;
    float       conf = (corr - 0.60f) / 0.35f;
    if (conf < 0.0f) conf = 0.0f;
    if (conf > 1.0f) conf = 1.0f;

    const float rel_s = pred.scale / st->key_pose.scale;
    res.pose          = pred;
    res.correlation   = corr;
    res.confidence    = conf;
    res.step_can      = step_can;
    res.drift_can     = drift_can;
    res.valid         = (corr > 0.45f || c_f2f > 0.75f) ? 1 : 0;
    res.needs_vision  = (corr < 0.80f || step_can > 7.5f || drift_can > 28.0f ||
                         rel_s < 0.84f || rel_s > 1.18f ||
                         fabsf(pred.angle - st->key_pose.angle) > 0.22f) ? 1 : 0;
    return res;
}
