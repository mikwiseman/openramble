// ore_mouth_cut.c - Canonical 88x88 zero-copy mouth cutter, patch sampler, and motion score.
#include "ore_mouth.h"
#include "ore_base.h"

#include <math.h>
#include <string.h>

#if ORE_ARM64
#include <arm_neon.h>
#define ORE_MOUTH_USE_NEON 1
#else
#define ORE_MOUTH_USE_NEON 0
#endif

// Exact BT.601 studio (16..235) -> full (0..255) table:
// clamp(((y - 16) * 298 + 128) >> 8, 0, 255)
const uint8_t ore_mouth_video_range_lut[256] = {
      0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
      0,   1,   2,   3,   5,   6,   7,   8,   9,  10,  12,  13,  14,  15,  16,  17,
     19,  20,  21,  22,  23,  24,  26,  27,  28,  29,  30,  31,  33,  34,  35,  36,
     37,  38,  40,  41,  42,  43,  44,  45,  47,  48,  49,  50,  51,  52,  54,  55,
     56,  57,  58,  59,  61,  62,  63,  64,  65,  66,  68,  69,  70,  71,  72,  73,
     75,  76,  77,  78,  79,  80,  81,  83,  84,  85,  86,  87,  88,  90,  91,  92,
     93,  94,  95,  97,  98,  99, 100, 101, 102, 104, 105, 106, 107, 108, 109, 111,
    112, 113, 114, 115, 116, 118, 119, 120, 121, 122, 123, 125, 126, 127, 128, 129,
    130, 132, 133, 134, 135, 136, 137, 139, 140, 141, 142, 143, 144, 146, 147, 148,
    149, 150, 151, 153, 154, 155, 156, 157, 158, 160, 161, 162, 163, 164, 165, 167,
    168, 169, 170, 171, 172, 173, 175, 176, 177, 178, 179, 180, 182, 183, 184, 185,
    186, 187, 189, 190, 191, 192, 193, 194, 196, 197, 198, 199, 200, 201, 203, 204,
    205, 206, 207, 208, 210, 211, 212, 213, 214, 215, 217, 218, 219, 220, 221, 222,
    224, 225, 226, 227, 228, 229, 231, 232, 233, 234, 235, 236, 238, 239, 240, 241,
    242, 243, 245, 246, 247, 248, 249, 250, 252, 253, 254, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255
};

static const double k_ref_x[4] = { 102.074, 156.361, 129.004, 129.313 };
static const double k_ref_y[4] = {  94.272,  93.578, 135.903, 157.823 };

int ore_mouth_pose_from_anchors(const ore_mouth_vision_anchor * a, ore_mouth_pose * out_pose) {
    if (!a || !out_pose) return 0;

    const double sx[4] = { a->left_eye_x, a->right_eye_x, a->nose_base_x, a->lips_x };
    const double sy[4] = { a->left_eye_y, a->right_eye_y, a->nose_base_y, a->lips_y };

    const double msx = 0.25 * (sx[0] + sx[1] + sx[2] + sx[3]);
    const double msy = 0.25 * (sy[0] + sy[1] + sy[2] + sy[3]);
    const double mdx = 0.25 * (k_ref_x[0] + k_ref_x[1] + k_ref_x[2] + k_ref_x[3]);
    const double mdy = 0.25 * (k_ref_y[0] + k_ref_y[1] + k_ref_y[2] + k_ref_y[3]);

    double var_s = 0.0, sum_a = 0.0, sum_b = 0.0;
    for (int i = 0; i < 4; ++i) {
        const double px = sx[i] - msx;
        const double py = sy[i] - msy;
        const double qx = k_ref_x[i] - mdx;
        const double qy = k_ref_y[i] - mdy;
        var_s += px * px + py * py;
        sum_a += px * qx + py * qy;
        sum_b += px * qy - py * qx;
    }
    if (var_s < 1e-6) return 0;

    const double ca = sum_a / var_s;
    const double cb = sum_b / var_s;
    const double k  = sqrt(ca * ca + cb * cb);
    if (k < 1e-6) return 0;

    out_pose->cx    = a->lips_x;
    out_pose->cy    = a->lips_y;
    out_pose->scale = (float) (1.0 / k);
    out_pose->angle = (float) (-atan2(cb, ca));
    return 1;
}

static inline uint8_t load_gray_bgra(const uint8_t * p) {
    const uint32_t b = p[0], g = p[1], r = p[2];
    return (uint8_t) ((r * 4899u + g * 9617u + b * 1868u + 8192u) >> 14);
}

static inline uint8_t sample_pixel_oob(const ore_mouth_image_view * img, int32_t x, int32_t y) {
    if ((uint32_t) x >= (uint32_t) img->width || (uint32_t) y >= (uint32_t) img->height) {
        return 0;
    }
    const uint8_t * row = img->data + (size_t) y * (size_t) img->stride;
    switch (img->format) {
        case ORE_MOUTH_FMT_GRAY8:
        case ORE_MOUTH_FMT_NV12_FULL:
            return row[x];
        case ORE_MOUTH_FMT_NV12_VIDEO:
            return ore_mouth_video_range_lut[row[x]];
        case ORE_MOUTH_FMT_BGRA:
            return load_gray_bgra(row + (size_t) x * 4u);
    }
    return 0;
}

static inline uint32_t sample_bilinear_q16_scalar(const ore_mouth_image_view * img, int32_t sx_q16, int32_t sy_q16) {
    const int32_t  x0 = sx_q16 >> 16;
    const int32_t  y0 = sy_q16 >> 16;
    const uint32_t fx = (uint32_t) ((sx_q16 >> 8) & 255);
    const uint32_t fy = (uint32_t) ((sy_q16 >> 8) & 255);
    const uint32_t ix = 256u - fx;
    const uint32_t iy = 256u - fy;

    uint32_t p00, p10, p01, p11;
    if ((uint32_t) x0 < (uint32_t) (img->width - 1) && (uint32_t) y0 < (uint32_t) (img->height - 1)) {
        const uint8_t * r0 = img->data + (size_t) y0 * (size_t) img->stride;
        const uint8_t * r1 = r0 + img->stride;
        switch (img->format) {
            case ORE_MOUTH_FMT_GRAY8:
            case ORE_MOUTH_FMT_NV12_FULL:
                p00 = r0[x0]; p10 = r0[x0 + 1];
                p01 = r1[x0]; p11 = r1[x0 + 1];
                break;
            case ORE_MOUTH_FMT_NV12_VIDEO:
                p00 = ore_mouth_video_range_lut[r0[x0]];
                p10 = ore_mouth_video_range_lut[r0[x0 + 1]];
                p01 = ore_mouth_video_range_lut[r1[x0]];
                p11 = ore_mouth_video_range_lut[r1[x0 + 1]];
                break;
            case ORE_MOUTH_FMT_BGRA: {
                const uint8_t * q0 = r0 + (size_t) x0 * 4u;
                const uint8_t * q1 = r1 + (size_t) x0 * 4u;
                p00 = load_gray_bgra(q0);
                p10 = load_gray_bgra(q0 + 4);
                p01 = load_gray_bgra(q1);
                p11 = load_gray_bgra(q1 + 4);
                break;
            }
            default:
                p00 = p10 = p01 = p11 = 0;
                break;
        }
    } else {
        p00 = sample_pixel_oob(img, x0,     y0);
        p10 = sample_pixel_oob(img, x0 + 1, y0);
        p01 = sample_pixel_oob(img, x0,     y0 + 1);
        p11 = sample_pixel_oob(img, x0 + 1, y0 + 1);
    }

    const uint32_t top = p00 * ix + p10 * fx;
    const uint32_t bot = p01 * ix + p11 * fx;
    return (top * iy + bot * fy + 32768u) >> 16;
}

static inline int32_t round_q16(double v) {
    return (int32_t) llround(v * 65536.0);
}

static int mouth_pose_valid_q16(const ore_mouth_image_view * img, const ore_mouth_pose * pose) {
    if (!img || !img->data || !pose || img->width <= 0 || img->height <= 0 || img->stride <= 0) return 0;
    if (!isfinite(pose->cx) || !isfinite(pose->cy) || !isfinite(pose->scale) || !isfinite(pose->angle)) return 0;
    if (pose->scale <= 0.0f) return 0;
    const double reach = 100.0 * (double) pose->scale;
    if (fabs((double) pose->cx) + reach > 30000.0 || fabs((double) pose->cy) + reach > 30000.0) return 0;
    return 1;
}

void ore_mouth_cut_88x88_scalar(const ore_mouth_image_view * img, const ore_mouth_pose * pose,
                                uint8_t out_cut[ORE_MOUTH_CUT_PIXELS]) {
    if (!out_cut) return;
    if (!mouth_pose_valid_q16(img, pose)) {
        memset(out_cut, 0, ORE_MOUTH_CUT_PIXELS);
        return;
    }

    const double  scale   = (double) pose->scale;
    const double  ca      = cos((double) pose->angle) * scale;
    const double  sa      = sin((double) pose->angle) * scale;
    const double  vx      = -sa;
    const double  vy      =  ca;
    const int     sub     = (pose->scale <= 2.0f) ? 1 : ((pose->scale <= 4.5f) ? 2 : 3);
    const int32_t dux_q16 = round_q16(ca);
    const int32_t duy_q16 = round_q16(sa);

    if (sub == 1) {
        for (int v = 0; v < ORE_MOUTH_CUT_SIZE; ++v) {
            const double  dv    = (double) v - (double) ORE_MOUTH_CUT_CENTER;
            const double  row_x = (double) pose->cx + (-ORE_MOUTH_CUT_CENTER) * ca + dv * vx;
            const double  row_y = (double) pose->cy + (-ORE_MOUTH_CUT_CENTER) * sa + dv * vy;
            int32_t       sx    = round_q16(row_x);
            int32_t       sy    = round_q16(row_y);
            uint8_t *     dst   = out_cut + v * ORE_MOUTH_CUT_SIZE;
            for (int u = 0; u < ORE_MOUTH_CUT_SIZE; ++u) {
                dst[u] = (uint8_t) sample_bilinear_q16_scalar(img, sx, sy);
                sx += dux_q16;
                sy += duy_q16;
            }
        }
    } else {
        double offs[3];
        if (sub == 2) {
            offs[0] = -0.25; offs[1] = 0.25;
        } else {
            offs[0] = -1.0 / 3.0; offs[1] = 0.0; offs[2] = 1.0 / 3.0;
        }
        int32_t sub_dx_q16[9], sub_dy_q16[9];
        const int nsub = sub * sub;
        int k = 0;
        for (int sv = 0; sv < sub; ++sv) {
            for (int su = 0; su < sub; ++su) {
                sub_dx_q16[k] = round_q16(offs[su] * ca + offs[sv] * vx);
                sub_dy_q16[k] = round_q16(offs[su] * sa + offs[sv] * vy);
                ++k;
            }
        }
        const uint32_t half_nsub = (uint32_t) (nsub / 2);
        for (int v = 0; v < ORE_MOUTH_CUT_SIZE; ++v) {
            const double dv    = (double) v - (double) ORE_MOUTH_CUT_CENTER;
            const double row_x = (double) pose->cx + (-ORE_MOUTH_CUT_CENTER) * ca + dv * vx;
            const double row_y = (double) pose->cy + (-ORE_MOUTH_CUT_CENTER) * sa + dv * vy;
            int32_t      sx    = round_q16(row_x);
            int32_t      sy    = round_q16(row_y);
            uint8_t *    dst   = out_cut + v * ORE_MOUTH_CUT_SIZE;
            for (int u = 0; u < ORE_MOUTH_CUT_SIZE; ++u) {
                uint32_t sum = 0;
                for (int s = 0; s < nsub; ++s) {
                    sum += sample_bilinear_q16_scalar(img, sx + sub_dx_q16[s], sy + sub_dy_q16[s]);
                }
                dst[u] = (uint8_t) ((sum + half_nsub) / (uint32_t) nsub);
                sx += dux_q16;
                sy += duy_q16;
            }
        }
    }
}

#if ORE_MOUTH_USE_NEON

static inline uint8x8_t bilinear_eval_8_neon(
    uint16x8_t p00, uint16x8_t p10, uint16x8_t p01, uint16x8_t p11,
    uint16x8_t fx,  uint16x8_t fy
) {
    const uint16x8_t c256 = vdupq_n_u16(256);
    const uint16x8_t ix   = vsubq_u16(c256, fx);
    const uint16x8_t iy   = vsubq_u16(c256, fy);
    const uint16x8_t top  = vmlaq_u16(vmulq_u16(p00, ix), p10, fx);
    const uint16x8_t bot  = vmlaq_u16(vmulq_u16(p01, ix), p11, fx);
    uint32x4_t lo = vmull_u16(vget_low_u16(top), vget_low_u16(iy));
    lo = vmlal_u16(lo, vget_low_u16(bot), vget_low_u16(fy));
    uint32x4_t hi = vmull_high_u16(top, iy);
    hi = vmlal_high_u16(hi, bot, fy);
    return vmovn_u16(vcombine_u16(vrshrn_n_u32(lo, 16), vrshrn_n_u32(hi, 16)));
}

static inline uint16x4_t bgra4_to_gray_u16_neon(const uint8_t * p0, const uint8_t * p1) {
    const uint8x16_t  raw = vcombine_u8(vld1_u8(p0), vld1_u8(p1));
    const uint8x8x2_t uz1 = vuzp_u8(vget_low_u8(raw), vget_high_u8(raw));
    const uint8x8x2_t br  = vuzp_u8(uz1.val[0], uz1.val[0]);
    const uint8x8x2_t ga  = vuzp_u8(uz1.val[1], uz1.val[1]);
    const uint16x4_t  b   = vget_low_u16(vmovl_u8(br.val[0]));
    const uint16x4_t  r   = vget_low_u16(vmovl_u8(br.val[1]));
    const uint16x4_t  g   = vget_low_u16(vmovl_u8(ga.val[0]));
    uint32x4_t acc = vmull_n_u16(r, 4899);
    acc = vmlal_n_u16(acc, g, 9617);
    acc = vmlal_n_u16(acc, b, 1868);
    return vrshrn_n_u32(acc, 14);
}

static inline void warp_row_88_sub1_neon(
    const ore_mouth_image_view * img,
    int32_t sx_q16, int32_t sy_q16,
    int32_t dux_q16, int32_t duy_q16,
    uint8_t * dst
) {
    const int32_t                max_x  = img->width - 1;
    const int32_t                max_y  = img->height - 1;
    const int32_t                stride = img->stride;
    const uint8_t *              base   = img->data;
    const ore_mouth_pixel_format fmt    = img->format;

    const int32_t end_x  = sx_q16 + 87 * dux_q16;
    const int32_t end_y  = sy_q16 + 87 * duy_q16;
    const int32_t min_ix = (sx_q16 < end_x ? sx_q16 : end_x) >> 16;
    const int32_t max_ix = (sx_q16 > end_x ? sx_q16 : end_x) >> 16;
    const int32_t min_iy = (sy_q16 < end_y ? sy_q16 : end_y) >> 16;
    const int32_t max_iy = (sy_q16 > end_y ? sy_q16 : end_y) >> 16;

    if (min_ix < 0 || max_ix >= max_x || min_iy < 0 || max_iy >= max_y) {
        for (int u = 0; u < ORE_MOUTH_CUT_SIZE; ++u) {
            dst[u] = (uint8_t) sample_bilinear_q16_scalar(img, sx_q16, sy_q16);
            sx_q16 += dux_q16;
            sy_q16 += duy_q16;
        }
        return;
    }

    const int32_t    offs_arr[4] = { 0, 1, 2, 3 };
    const int32x4_t  voffs       = vld1q_s32(offs_arr);
    const int32x4_t  vstep4x     = vdupq_n_s32(dux_q16 * 4);
    const int32x4_t  vstep4y     = vdupq_n_s32(duy_q16 * 4);
    int32x4_t        vx_lo       = vmlaq_n_s32(vdupq_n_s32(sx_q16), voffs, dux_q16);
    int32x4_t        vy_lo       = vmlaq_n_s32(vdupq_n_s32(sy_q16), voffs, duy_q16);
    int32x4_t        vx_hi       = vaddq_s32(vx_lo, vstep4x);
    int32x4_t        vy_hi       = vaddq_s32(vy_lo, vstep4y);
    const int32x4_t  vstep8x     = vaddq_s32(vstep4x, vstep4x);
    const int32x4_t  vstep8y     = vaddq_s32(vstep4y, vstep4y);
    const uint16x8_t vmask255    = vdupq_n_u16(255);

    int32_t  x_idx[8], y_idx[8];
    uint16_t a00[8], a10[8], a01[8], a11[8];

    for (int u = 0; u < ORE_MOUTH_CUT_SIZE; u += 8) {
        const int32x4_t ix_lo = vshrq_n_s32(vx_lo, 16);
        const int32x4_t ix_hi = vshrq_n_s32(vx_hi, 16);
        const int32x4_t iy_lo = vshrq_n_s32(vy_lo, 16);
        const int32x4_t iy_hi = vshrq_n_s32(vy_hi, 16);

        const uint16x8_t fx = vandq_u16(
            vcombine_u16(vshrn_n_u32(vreinterpretq_u32_s32(vx_lo), 8),
                         vshrn_n_u32(vreinterpretq_u32_s32(vx_hi), 8)),
            vmask255);
        const uint16x8_t fy = vandq_u16(
            vcombine_u16(vshrn_n_u32(vreinterpretq_u32_s32(vy_lo), 8),
                         vshrn_n_u32(vreinterpretq_u32_s32(vy_hi), 8)),
            vmask255);

        vst1q_s32(x_idx,     ix_lo);
        vst1q_s32(x_idx + 4, ix_hi);
        vst1q_s32(y_idx,     iy_lo);
        vst1q_s32(y_idx + 4, iy_hi);

        if (fmt == ORE_MOUTH_FMT_GRAY8 || fmt == ORE_MOUTH_FMT_NV12_FULL) {
            for (int k = 0; k < 8; ++k) {
                const uint8_t * r0 = base + (size_t) y_idx[k] * (size_t) stride + x_idx[k];
                const uint8_t * r1 = r0 + stride;
                a00[k] = r0[0]; a10[k] = r0[1];
                a01[k] = r1[0]; a11[k] = r1[1];
            }
        } else if (fmt == ORE_MOUTH_FMT_NV12_VIDEO) {
            for (int k = 0; k < 8; ++k) {
                const uint8_t * r0 = base + (size_t) y_idx[k] * (size_t) stride + x_idx[k];
                const uint8_t * r1 = r0 + stride;
                a00[k] = ore_mouth_video_range_lut[r0[0]];
                a10[k] = ore_mouth_video_range_lut[r0[1]];
                a01[k] = ore_mouth_video_range_lut[r1[0]];
                a11[k] = ore_mouth_video_range_lut[r1[1]];
            }
        } else {
            for (int k = 0; k < 8; ++k) {
                const uint8_t * r0 = base + (size_t) y_idx[k] * (size_t) stride + (size_t) x_idx[k] * 4u;
                const uint8_t * r1 = r0 + stride;
                const uint16x4_t g4 = bgra4_to_gray_u16_neon(r0, r1);
                a00[k] = vget_lane_u16(g4, 0);
                a10[k] = vget_lane_u16(g4, 1);
                a01[k] = vget_lane_u16(g4, 2);
                a11[k] = vget_lane_u16(g4, 3);
            }
        }

        const uint8x8_t res = bilinear_eval_8_neon(
            vld1q_u16(a00), vld1q_u16(a10), vld1q_u16(a01), vld1q_u16(a11),
            fx, fy);
        vst1_u8(dst + u, res);

        vx_lo = vaddq_s32(vx_lo, vstep8x);
        vy_lo = vaddq_s32(vy_lo, vstep8y);
        vx_hi = vaddq_s32(vx_hi, vstep8x);
        vy_hi = vaddq_s32(vy_hi, vstep8y);
    }
}

static inline void warp_row_88_subN_neon(
    const ore_mouth_image_view * img,
    int32_t sx_q16, int32_t sy_q16,
    int32_t dux_q16, int32_t duy_q16,
    const int32_t * sub_dx_q16, const int32_t * sub_dy_q16,
    int nsub,
    uint8_t * dst
) {
    uint8_t  tmp[ORE_MOUTH_CUT_SIZE];
    uint16_t acc[ORE_MOUTH_CUT_SIZE];
    memset(acc, 0, sizeof(acc));

    for (int s = 0; s < nsub; ++s) {
        warp_row_88_sub1_neon(img, sx_q16 + sub_dx_q16[s], sy_q16 + sub_dy_q16[s], dux_q16, duy_q16, tmp);
        for (int u = 0; u < ORE_MOUTH_CUT_SIZE; u += 8) {
            const uint16x8_t a = vld1q_u16(acc + u);
            const uint16x8_t t = vmovl_u8(vld1_u8(tmp + u));
            vst1q_u16(acc + u, vaddq_u16(a, t));
        }
    }

    if (nsub == 4) {
        for (int u = 0; u < ORE_MOUTH_CUT_SIZE; u += 8) {
            vst1_u8(dst + u, vrshrn_n_u16(vld1q_u16(acc + u), 2));
        }
    } else {
        const uint16x8_t c4 = vdupq_n_u16(4);
        for (int u = 0; u < ORE_MOUTH_CUT_SIZE; u += 8) {
            const uint16x8_t a  = vaddq_u16(vld1q_u16(acc + u), c4);
            const uint32x4_t lo = vmull_n_u16(vget_low_u16(a), 7282);
            const uint32x4_t hi = vmull_high_n_u16(a, 7282);
            const uint16x8_t q  = vcombine_u16(vshrn_n_u32(lo, 16), vshrn_n_u32(hi, 16));
            vst1_u8(dst + u, vmovn_u16(q));
        }
    }
}

#endif  // ORE_MOUTH_USE_NEON

void ore_mouth_cut_88x88(const ore_mouth_image_view * img, const ore_mouth_pose * pose,
                         uint8_t out_cut[ORE_MOUTH_CUT_PIXELS]) {
#if ORE_MOUTH_USE_NEON
    if (!out_cut) return;
    if (!mouth_pose_valid_q16(img, pose)) {
        memset(out_cut, 0, ORE_MOUTH_CUT_PIXELS);
        return;
    }

    const double  scale   = (double) pose->scale;
    const double  ca      = cos((double) pose->angle) * scale;
    const double  sa      = sin((double) pose->angle) * scale;
    const double  vx      = -sa;
    const double  vy      =  ca;
    const int     sub     = (pose->scale <= 2.0f) ? 1 : ((pose->scale <= 4.5f) ? 2 : 3);
    const int32_t dux_q16 = round_q16(ca);
    const int32_t duy_q16 = round_q16(sa);

    if (sub == 1) {
        for (int v = 0; v < ORE_MOUTH_CUT_SIZE; ++v) {
            const double dv    = (double) v - (double) ORE_MOUTH_CUT_CENTER;
            const double row_x = (double) pose->cx + (-ORE_MOUTH_CUT_CENTER) * ca + dv * vx;
            const double row_y = (double) pose->cy + (-ORE_MOUTH_CUT_CENTER) * sa + dv * vy;
            warp_row_88_sub1_neon(img, round_q16(row_x), round_q16(row_y), dux_q16, duy_q16,
                                  out_cut + v * ORE_MOUTH_CUT_SIZE);
        }
    } else {
        double offs[3];
        if (sub == 2) {
            offs[0] = -0.25; offs[1] = 0.25;
        } else {
            offs[0] = -1.0 / 3.0; offs[1] = 0.0; offs[2] = 1.0 / 3.0;
        }
        int32_t sub_dx_q16[9], sub_dy_q16[9];
        const int nsub = sub * sub;
        int k = 0;
        for (int sv = 0; sv < sub; ++sv) {
            for (int su = 0; su < sub; ++su) {
                sub_dx_q16[k] = round_q16(offs[su] * ca + offs[sv] * vx);
                sub_dy_q16[k] = round_q16(offs[su] * sa + offs[sv] * vy);
                ++k;
            }
        }
        for (int v = 0; v < ORE_MOUTH_CUT_SIZE; ++v) {
            const double dv    = (double) v - (double) ORE_MOUTH_CUT_CENTER;
            const double row_x = (double) pose->cx + (-ORE_MOUTH_CUT_CENTER) * ca + dv * vx;
            const double row_y = (double) pose->cy + (-ORE_MOUTH_CUT_CENTER) * sa + dv * vy;
            warp_row_88_subN_neon(img, round_q16(row_x), round_q16(row_y), dux_q16, duy_q16,
                                  sub_dx_q16, sub_dy_q16, nsub, out_cut + v * ORE_MOUTH_CUT_SIZE);
        }
    }
#else
    ore_mouth_cut_88x88_scalar(img, pose, out_cut);
#endif
}

void ore_mouth_sample_patch_f32(
    const ore_mouth_image_view * img,
    const ore_mouth_pose * pose,
    float off_u, float off_v,
    float step_can,
    int32_t pw, int32_t ph,
    float * out_patch
) {
    if (!out_patch || pw <= 0 || ph <= 0) return;
    if (!img || !img->data || !pose || img->width <= 0 || img->height <= 0 || img->stride <= 0 ||
        !isfinite(pose->cx) || !isfinite(pose->cy) || !isfinite(pose->scale) || !isfinite(pose->angle) ||
        pose->scale <= 0.0f || !isfinite(off_u) || !isfinite(off_v) || !isfinite(step_can)) {
        memset(out_patch, 0, (size_t) pw * (size_t) ph * sizeof(float));
        return;
    }
    const float sc     = pose->scale;
    const float ca     = cosf(pose->angle) * sc;
    const float sa     = sinf(pose->angle) * sc;
    const float vx     = -sa;
    const float vy     =  ca;
    const float dux    = ca * step_can;
    const float duy    = sa * step_can;
    const float dvx    = vx * step_can;
    const float dvy    = vy * step_can;
    const float half_w = 0.5f * (float) (pw - 1);
    const float half_h = 0.5f * (float) (ph - 1);
    const float base_x = pose->cx + off_u * ca + off_v * vx - half_w * dux - half_h * dvx;
    const float base_y = pose->cy + off_u * sa + off_v * vy - half_w * duy - half_h * dvy;
    const float span_x = fabsf(base_x) + fabsf((float) pw * dux) + fabsf((float) ph * dvx);
    const float span_y = fabsf(base_y) + fabsf((float) pw * duy) + fabsf((float) ph * dvy);
    if (!isfinite(span_x) || !isfinite(span_y) || span_x > 1e9f || span_y > 1e9f) {
        memset(out_patch, 0, (size_t) pw * (size_t) ph * sizeof(float));
        return;
    }

    const int32_t                max_x  = img->width - 1;
    const int32_t                max_y  = img->height - 1;
    const int32_t                stride = img->stride;
    const uint8_t *              base   = img->data;
    const ore_mouth_pixel_format fmt    = img->format;

    for (int32_t r = 0; r < ph; ++r) {
        float   sx     = base_x + (float) r * dvx;
        float   sy     = base_y + (float) r * dvy;
        float * dst    = out_patch + (size_t) r * (size_t) pw;
        const float end_x  = sx + (float) (pw - 1) * dux;
        const float end_y  = sy + (float) (pw - 1) * duy;
        const float min_x  = sx < end_x ? sx : end_x;
        const float max_xf = sx > end_x ? sx : end_x;
        const float min_y  = sy < end_y ? sy : end_y;
        const float max_yf = sy > end_y ? sy : end_y;

        if (min_x >= 0.0f && max_xf < (float) max_x && min_y >= 0.0f && max_yf < (float) max_y) {
#if ORE_MOUTH_USE_NEON
            int32_t           c      = 0;
            const float32x4_t v0123  = { 0.0f, 1.0f, 2.0f, 3.0f };
            const float32x4_t vdux4  = vdupq_n_f32(dux * 4.0f);
            const float32x4_t vduy4  = vdupq_n_f32(duy * 4.0f);
            float32x4_t       vsx    = vmlaq_n_f32(vdupq_n_f32(sx), v0123, dux);
            float32x4_t       vsy    = vmlaq_n_f32(vdupq_n_f32(sy), v0123, duy);
            const float32x4_t vone   = vdupq_n_f32(1.0f);
            int32_t           xi[4], yi[4];
            float             p00[4], p10[4], p01[4], p11[4];

            for (; c + 3 < pw; c += 4) {
                const int32x4_t   vxi = vcvtq_s32_f32(vsx);
                const int32x4_t   vyi = vcvtq_s32_f32(vsy);
                const float32x4_t fx  = vsubq_f32(vsx, vcvtq_f32_s32(vxi));
                const float32x4_t fy  = vsubq_f32(vsy, vcvtq_f32_s32(vyi));
                vst1q_s32(xi, vxi);
                vst1q_s32(yi, vyi);

                if (fmt == ORE_MOUTH_FMT_GRAY8 || fmt == ORE_MOUTH_FMT_NV12_FULL) {
                    for (int k = 0; k < 4; ++k) {
                        const uint8_t * r0 = base + (size_t) yi[k] * (size_t) stride + xi[k];
                        const uint8_t * r1 = r0 + stride;
                        p00[k] = (float) r0[0]; p10[k] = (float) r0[1];
                        p01[k] = (float) r1[0]; p11[k] = (float) r1[1];
                    }
                } else if (fmt == ORE_MOUTH_FMT_NV12_VIDEO) {
                    for (int k = 0; k < 4; ++k) {
                        const uint8_t * r0 = base + (size_t) yi[k] * (size_t) stride + xi[k];
                        const uint8_t * r1 = r0 + stride;
                        p00[k] = (float) ore_mouth_video_range_lut[r0[0]];
                        p10[k] = (float) ore_mouth_video_range_lut[r0[1]];
                        p01[k] = (float) ore_mouth_video_range_lut[r1[0]];
                        p11[k] = (float) ore_mouth_video_range_lut[r1[1]];
                    }
                } else {
                    for (int k = 0; k < 4; ++k) {
                        const uint8_t * r0 = base + (size_t) yi[k] * (size_t) stride + (size_t) xi[k] * 4u;
                        const uint8_t * r1 = r0 + stride;
                        const uint16x4_t g4 = bgra4_to_gray_u16_neon(r0, r1);
                        p00[k] = (float) vget_lane_u16(g4, 0);
                        p10[k] = (float) vget_lane_u16(g4, 1);
                        p01[k] = (float) vget_lane_u16(g4, 2);
                        p11[k] = (float) vget_lane_u16(g4, 3);
                    }
                }

                const float32x4_t ix  = vsubq_f32(vone, fx);
                const float32x4_t iy  = vsubq_f32(vone, fy);
                const float32x4_t top = vmlaq_f32(vmulq_f32(vld1q_f32(p00), ix), vld1q_f32(p10), fx);
                const float32x4_t bot = vmlaq_f32(vmulq_f32(vld1q_f32(p01), ix), vld1q_f32(p11), fx);
                vst1q_f32(dst + c, vmlaq_f32(vmulq_f32(top, iy), bot, fy));

                vsx = vaddq_f32(vsx, vdux4);
                vsy = vaddq_f32(vsy, vduy4);
            }
            sx += (float) c * dux;
            sy += (float) c * duy;
            for (; c < pw; ++c) {
                const int32_t x0  = (int32_t) sx, y0 = (int32_t) sy;
                const float   fx  = sx - (float) x0, fy = sy - (float) y0;
                const float   v00 = (float) sample_pixel_oob(img, x0,     y0);
                const float   v10 = (float) sample_pixel_oob(img, x0 + 1, y0);
                const float   v01 = (float) sample_pixel_oob(img, x0,     y0 + 1);
                const float   v11 = (float) sample_pixel_oob(img, x0 + 1, y0 + 1);
                dst[c] = (v00 * (1.0f - fx) + v10 * fx) * (1.0f - fy) + (v01 * (1.0f - fx) + v11 * fx) * fy;
                sx += dux; sy += duy;
            }
#else
            (void) stride; (void) base; (void) fmt;
            for (int32_t c = 0; c < pw; ++c) {
                const int32_t x0  = (int32_t) sx, y0 = (int32_t) sy;
                const float   fx  = sx - (float) x0, fy = sy - (float) y0;
                const float   v00 = (float) sample_pixel_oob(img, x0,     y0);
                const float   v10 = (float) sample_pixel_oob(img, x0 + 1, y0);
                const float   v01 = (float) sample_pixel_oob(img, x0,     y0 + 1);
                const float   v11 = (float) sample_pixel_oob(img, x0 + 1, y0 + 1);
                dst[c] = (v00 * (1.0f - fx) + v10 * fx) * (1.0f - fy) + (v01 * (1.0f - fx) + v11 * fx) * fy;
                sx += dux; sy += duy;
            }
#endif
        } else {
            for (int32_t c = 0; c < pw; ++c) {
                const int32_t x0  = (int32_t) floorf(sx);
                const int32_t y0  = (int32_t) floorf(sy);
                const float   fx  = sx - (float) x0;
                const float   fy  = sy - (float) y0;
                const float   v00 = (float) sample_pixel_oob(img, x0,     y0);
                const float   v10 = (float) sample_pixel_oob(img, x0 + 1, y0);
                const float   v01 = (float) sample_pixel_oob(img, x0,     y0 + 1);
                const float   v11 = (float) sample_pixel_oob(img, x0 + 1, y0 + 1);
                dst[c] = (v00 * (1.0f - fx) + v10 * fx) * (1.0f - fy) + (v01 * (1.0f - fx) + v11 * fx) * fy;
                sx += dux; sy += duy;
            }
        }
    }
}

static float region_mad_56(const uint8_t * prev_cut, const uint8_t * curr_cut,
                           int y0, int y1, int x0, float * out_contrast) {
    const int count = (y1 - y0) * 56;
    uint32_t  sum_p = 0, sum_c = 0;
#if ORE_MOUTH_USE_NEON
    uint32x4_t vp_acc = vdupq_n_u32(0);
    uint32x4_t vc_acc = vdupq_n_u32(0);
    for (int y = y0; y < y1; ++y) {
        const uint8_t * rp = prev_cut + y * ORE_MOUTH_CUT_SIZE + x0;
        const uint8_t * rc = curr_cut + y * ORE_MOUTH_CUT_SIZE + x0;
        for (int x = 0; x < 56; x += 8) {
            vp_acc = vpadalq_u16(vp_acc, vmovl_u8(vld1_u8(rp + x)));
            vc_acc = vpadalq_u16(vc_acc, vmovl_u8(vld1_u8(rc + x)));
        }
    }
    sum_p = vaddvq_u32(vp_acc);
    sum_c = vaddvq_u32(vc_acc);
#else
    for (int y = y0; y < y1; ++y) {
        const uint8_t * rp = prev_cut + y * ORE_MOUTH_CUT_SIZE + x0;
        const uint8_t * rc = curr_cut + y * ORE_MOUTH_CUT_SIZE + x0;
        for (int x = 0; x < 56; ++x) { sum_p += rp[x]; sum_c += rc[x]; }
    }
#endif
    const int32_t mean_shift = (int32_t) ((int64_t) sum_c - (int64_t) sum_p) / count;
    const int32_t mean_c     = (int32_t) (sum_c / (uint32_t) count);

    uint32_t sad = 0, var_mad = 0;
#if ORE_MOUTH_USE_NEON
    const int16x8_t vshift = vdupq_n_s16((int16_t) mean_shift);
    const int16x8_t vmc    = vdupq_n_s16((int16_t) mean_c);
    uint32x4_t      vsad   = vdupq_n_u32(0);
    uint32x4_t      vvar   = vdupq_n_u32(0);
    for (int y = y0; y < y1; ++y) {
        const uint8_t * rp = prev_cut + y * ORE_MOUTH_CUT_SIZE + x0;
        const uint8_t * rc = curr_cut + y * ORE_MOUTH_CUT_SIZE + x0;
        for (int x = 0; x < 56; x += 8) {
            const int16x8_t p = vreinterpretq_s16_u16(vmovl_u8(vld1_u8(rp + x)));
            const int16x8_t c = vreinterpretq_s16_u16(vmovl_u8(vld1_u8(rc + x)));
            const int16x8_t d = vsubq_s16(vsubq_s16(c, p), vshift);
            vsad = vpadalq_u16(vsad, vreinterpretq_u16_s16(vabsq_s16(d)));
            vvar = vpadalq_u16(vvar, vreinterpretq_u16_s16(vabsq_s16(vsubq_s16(c, vmc))));
        }
    }
    sad     = vaddvq_u32(vsad);
    var_mad = vaddvq_u32(vvar);
#else
    for (int y = y0; y < y1; ++y) {
        const uint8_t * rp = prev_cut + y * ORE_MOUTH_CUT_SIZE + x0;
        const uint8_t * rc = curr_cut + y * ORE_MOUTH_CUT_SIZE + x0;
        for (int x = 0; x < 56; ++x) {
            const int32_t d  = (int32_t) rc[x] - (int32_t) rp[x] - mean_shift;
            const int32_t dc = (int32_t) rc[x] - mean_c;
            sad     += (uint32_t) (d < 0 ? -d : d);
            var_mad += (uint32_t) (dc < 0 ? -dc : dc);
        }
    }
#endif
    if (out_contrast) *out_contrast = (float) var_mad / (float) count;
    return (float) sad / (float) count;
}

float ore_mouth_compute_motion_score(const uint8_t prev_cut[ORE_MOUTH_CUT_PIXELS],
                                     const uint8_t curr_cut[ORE_MOUTH_CUT_PIXELS]) {
    float       mouth_contrast = 0.0f;
    const float lip_mad        = region_mad_56(prev_cut, curr_cut, 28, 64, 16, &mouth_contrast);
    const float rigid_mad      = region_mad_56(prev_cut, curr_cut,  6, 22, 16, NULL);
    float       pure_lip       = lip_mad - 0.55f * rigid_mad;
    if (pure_lip < 0.0f) pure_lip = 0.0f;
    return pure_lip / (mouth_contrast + 12.0f);
}
