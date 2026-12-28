// ore_encoder.c - the FastConformer encoder: subsampling, then N blocks of
// feed-forward, relative-position attention, convolution and feed-forward.
//
// The arithmetic follows NeMo's model as transcribe.cpp runs it on the CPU:
// quantized weights meet activations quantized the way ggml quantizes them,
// everything else is single precision. What differs is how the work is laid
// out: no graph, no per-run allocation, every product over all frames at once.
#include "ore_hints.h"
#include "ore_internal.h"

#include <stdio.h>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
double ore_now_ms(void) {
    LARGE_INTEGER f, c;
    QueryPerformanceFrequency(&f);
    QueryPerformanceCounter(&c);
    return (double) c.QuadPart * 1000.0 / (double) f.QuadPart;
}
#else
#include <time.h>
double ore_now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}
#endif

#define LN_EPS 1e-5f

static float * need(struct ore_session * s, ore_buf * b, size_t n) {
    float * p = ore_buf_need(b, n);
    if (!p) s->oom = 1;
    return p;
}

static void dump(struct ore_session * s, const char * name, const float * data, int rows, int cols) {
    if (s->dump) s->dump(s->dump_user, name, data, rows, cols);
}

// ---- matrix products --------------------------------------------------------

static void lin_in_set(ore_lin_in * in, const float * x, size_t stride, int rows, int n) {
    in->x        = x;
    in->stride   = stride;
    in->rows     = rows;
    in->n        = n;
    in->have_q8k = in->have_q80 = in->have_xp = 0;
}

typedef struct {
    struct ore_session *    s;
    const ore_tensor *      w;
    ore_lin_in *            in;
    float *                 y;
    size_t                  ystride;
    int                     n_in;
    const ore_addon_entry * addon;
    float *                 addon_z;
    int                     n_down;
    const ore_addon_entry * down_entries[3];
    float *                 down_z[3];
} lin_ctx;

static void lin_ctx_lora_down_blocks(const lin_ctx * c, int b, int e) {
    const int t0 = b * ORE_FB;
    const int t1 = ORE_MIN(c->in->rows, e * ORE_FB);
    if (t0 >= t1) return;
    for (int i = 0; i < c->n_down; ++i) {
        const ore_addon_entry * a = c->down_entries[i];
        c->s->k->lora_down(a->a, a->rank, c->n_in, a->scale, c->in->x, c->in->stride, t0, t1, c->down_z[i]);
    }
}

static void job_lora_down(void * v, int b, int e, int thread) {
    const lin_ctx * c = (const lin_ctx *) v;
    (void) thread;
    lin_ctx_lora_down_blocks(c, b, e);
}

static void job_quant_q8k(void * v, int b, int e, int thread) {
    lin_ctx * c = (lin_ctx *) v;
    (void) thread;
    c->s->k->quantize_q8k(c->in->x, c->in->stride, b, e, &c->in->q8k);
    if (c->n_down > 0) lin_ctx_lora_down_blocks(c, b, e);
}
static void job_quant_q80(void * v, int b, int e, int thread) {
    lin_ctx * c = (lin_ctx *) v;
    (void) thread;
    c->s->k->quantize_q80(c->in->x, c->in->stride, b, e, &c->in->q80);
    if (c->n_down > 0) lin_ctx_lora_down_blocks(c, b, e);
}
static void job_pack(void * v, int b, int e, int thread) {
    lin_ctx * c = (lin_ctx *) v;
    (void) thread;
    c->s->k->pack16(c->in->x, c->in->stride, c->in->rows, c->in->n, b, e, c->in->xp.p);
    if (c->n_down > 0) lin_ctx_lora_down_blocks(c, b, e);
}
static void job_gemm_q4k(void * v, int b, int e, int thread) {
    lin_ctx * c = (lin_ctx *) v;
    (void) thread;
    c->s->k->gemm_q4k(c->w->data, c->n_in, b, e, &c->in->q8k, c->y, c->ystride);
    if (c->addon) {
        c->s->k->lora_up_add(c->addon->b, b, e, c->addon->rank, c->addon_z, c->in->rows, c->y, c->ystride);
    }
}
static void job_gemm_q80(void * v, int b, int e, int thread) {
    lin_ctx * c = (lin_ctx *) v;
    (void) thread;
    c->s->k->gemm_q80(c->w->data, c->n_in, b, e, &c->in->q80, c->y, c->ystride);
    if (c->addon) {
        c->s->k->lora_up_add(c->addon->b, b, e, c->addon->rank, c->addon_z, c->in->rows, c->y, c->ystride);
    }
}
static void job_gemm_f32(void * v, int b, int e, int thread) {
    lin_ctx * c = (lin_ctx *) v;
    c->s->k->gemm_f32(c->w->data, c->w->type == ORE_T_F16, (size_t) c->n_in, c->n_in, b, e, c->in->xp.p, c->in->rows,
                      c->y, c->ystride, c->s->ts[thread].f.p);
    if (c->addon) {
        c->s->k->lora_up_add(c->addon->b, b, e, c->addon->rank, c->addon_z, c->in->rows, c->y, c->ystride);
    }
}

// y[t][r] = sum_k W[r][k] * in[t][k] (+ optional LoRA delta) for every frame.
static void linear_ex(struct ore_session * s, const ore_tensor * w, ore_lin_in * in, float * y, size_t ystride,
                      const ore_addon_entry * addon, float * pre_z, int n_down,
                      const ore_addon_entry * const * down_entries, float * const * down_z) {
    const int n_in  = (int) (w->n_dims == 3 ? w->dims[1] : w->dims[0]);
    const int n_out = (int) (w->n_dims == 3 ? w->dims[2] : w->dims[1]);
    const int ntb   = ore_frame_blocks(in->rows);
    lin_ctx   c;
    memset(&c, 0, sizeof(c));
    c.s       = s;
    c.w       = w;
    c.in      = in;
    c.y       = y;
    c.ystride = ystride;
    c.n_in    = n_in;
    c.addon   = addon;
    c.addon_z = pre_z;
    if (s->oom || in->rows <= 0) return;

    if (n_down > 0) {
        c.n_down = n_down;
        for (int i = 0; i < n_down; ++i) {
            c.down_entries[i] = down_entries[i];
            c.down_z[i]       = down_z[i];
        }
    } else if (addon && !pre_z) {
        float * zb = need(s, &s->addon_z, (size_t) in->rows * (size_t) addon->rank);
        if (!zb) return;
        c.addon_z         = zb;
        c.n_down          = 1;
        c.down_entries[0] = addon;
        c.down_z[0]       = zb;
    }

    int did_down = (c.n_down == 0);
    if (w->type == ORE_T_Q4_K) {
        if (!in->have_q8k) {
            if (!ore_qact_reserve(&in->q8k, in->rows, in->n, ORE_Q4K_BLOCK)) {
                s->oom = 1;
                return;
            }
            ore_parallel_for(s->pool, ntb, 1, job_quant_q8k, &c);
            in->have_q8k = 1;
            did_down     = 1;
        }
        if (!did_down) ore_parallel_for(s->pool, ntb, 1, job_lora_down, &c);
        ore_parallel_for(s->pool, n_out, 48, job_gemm_q4k, &c);
    } else if (w->type == ORE_T_Q8_0) {
        if (!in->have_q80) {
            if (!ore_qact_reserve(&in->q80, in->rows, in->n, ORE_Q80_BLOCK)) {
                s->oom = 1;
                return;
            }
            ore_parallel_for(s->pool, ntb, 1, job_quant_q80, &c);
            in->have_q80 = 1;
            did_down     = 1;
        }
        if (!did_down) ore_parallel_for(s->pool, ntb, 1, job_lora_down, &c);
        ore_parallel_for(s->pool, n_out, 48, job_gemm_q80, &c);
    } else {
        if (!in->have_xp) {
            if (!need(s, &in->xp, (size_t) ntb * in->n * ORE_FB)) return;
            ore_parallel_for(s->pool, ntb, 1, job_pack, &c);
            in->have_xp = 1;
            did_down    = 1;
        }
        if (!did_down) ore_parallel_for(s->pool, ntb, 1, job_lora_down, &c);
        ore_parallel_for(s->pool, n_out, 48, job_gemm_f32, &c);
    }
}

static void linear(struct ore_session * s, const ore_tensor * w, ore_lin_in * in, float * y, size_t ystride) {
    linear_ex(s, w, in, y, ystride, NULL, NULL, 0, NULL, NULL);
}

static void linear_addon(struct ore_session * s, const ore_tensor * w, ore_lin_in * in, float * y, size_t ystride,
                         const ore_addon_entry * addon) {
    linear_ex(s, w, in, y, ystride, addon, NULL, 0, NULL, NULL);
}

// ---- per-frame steps --------------------------------------------------------

enum { OP_LN, OP_SILU, OP_ADD, OP_ADD_HALF, OP_ADD_VEC2, OP_GLU, OP_DWCONV, OP_ADD_BIAS };

typedef struct {
    struct ore_session * s;
    int                  op, n, T;
    const float *        a;   // input, [T][astride]
    size_t               astride;
    float *              out; // [T][ostride]
    size_t               ostride;
    const float *        p0;  // per-op parameters
    const float *        p1;
    float *              out2;
    const ore_block *    blk;
} frame_ctx;

static void job_frames(void * v, int b, int e, int thread) {
    frame_ctx *         c = (frame_ctx *) v;
    const ore_kernels * k = c->s->k;
    (void) thread;
    if (c->op == OP_DWCONV) {
        const int kk = c->blk ? c->s->m->conv_kernel : 0;
        k->dwconv_bn_silu_rows(c->a, c->astride, c->blk->dw_t, c->blk->bn_scale, c->blk->bn_bias, c->T, b, e, kk,
                               c->n, c->out, c->ostride);
        return;
    }
    for (int t = b; t < e; ++t) {
        const float * a = c->a + (size_t) t * c->astride;
        float *       o = c->out + (size_t) t * c->ostride;
        switch (c->op) {
            case OP_LN: k->layer_norm(a, o, c->n, c->p0, c->p1, LN_EPS); break;
            case OP_SILU: k->silu(o, (size_t) c->n); break;
            case OP_ADD:
                for (int i = 0; i < c->n; ++i) o[i] = o[i] + a[i];
                break;
            case OP_ADD_HALF:
                for (int i = 0; i < c->n; ++i) o[i] = o[i] + a[i] * 0.5f;
                break;
            case OP_ADD_BIAS:
                for (int i = 0; i < c->n; ++i) o[i] = o[i] + c->p0[i];
                break;
            case OP_ADD_VEC2: {
                // q + pos_bias_u and q + pos_bias_v
                float * o2 = c->out2 + (size_t) t * c->ostride;
                for (int i = 0; i < c->n; ++i) {
                    o[i]  = a[i] + c->p0[i];
                    o2[i] = a[i] + c->p1[i];
                }
            } break;
            case OP_GLU: k->glu(a, a + c->n, o, (size_t) c->n); break;
            case OP_DWCONV: {
                const int     kk   = c->blk ? c->s->m->conv_kernel : 0;
                const int     half = (kk - 1) / 2;
                const float * taps[64];
                for (int j = 0; j < kk; ++j) {
                    const int tt = t + j - half;
                    taps[j]      = (tt >= 0 && tt < c->T) ? c->a + (size_t) tt * c->astride : NULL;
                }
                k->dwconv_bn_silu(taps, c->blk->dw_t, kk, c->n, c->blk->bn_scale, c->blk->bn_bias, o);
            } break;
        }
    }
}

static void frames(struct ore_session * s, frame_ctx * c) {
    c->s = s;
    ore_parallel_for(s->pool, c->T, 4, job_frames, c);
}

static void layer_norm(struct ore_session * s, const float * x, float * y, int T, int n, const ore_tensor * g,
                       const ore_tensor * b) {
    frame_ctx c = { 0 };
    c.op        = OP_LN;
    c.n         = n;
    c.T         = T;
    c.a         = x;
    c.astride   = (size_t) n;
    c.out       = y;
    c.ostride   = (size_t) n;
    c.p0        = (const float *) g->data;
    c.p1        = (const float *) b->data;
    frames(s, &c);
}

static void add_bias(struct ore_session * s, float * x, int T, int n, const float * bias) {
    if (!bias || T <= 0 || s->oom) return;
    frame_ctx c = { 0 };
    c.op        = OP_ADD_BIAS;
    c.n         = n;
    c.T         = T;
    c.a         = x;
    c.astride   = (size_t) n;
    c.out       = x;
    c.ostride   = (size_t) n;
    c.p0        = bias;
    frames(s, &c);
}

typedef struct {
    const struct ore_model * m;
    const ore_block *        b;
    float *                  x;
    const float *            gamma_g;
    const float *            beta_g;
    const struct ore_session * s;
    int                      has_film;
    int                      has_fddt;
} spk_cond_ctx;

// The row of step t as the weights take it, on the processor and on the graphics
// chip. Whose part a step lies in is not for them: they know voiced as 0 and 1.
void ore_owner_row(const struct ore_session * s, int t, float * row) {
    int idx = s->fddt_frame_offset + t;
    if (idx < 0) idx = 0;
    if (idx >= s->owner_fddt_T) idx = s->owner_fddt_T - 1;
    memcpy(row, s->owner_fddt + (size_t) idx * 4u, 4u * sizeof(float));
    if (row[3] > 1.0f) row[3] = 1.0f;
    if (row[3] >= 0.5f && s->owner_floor > 0.0f) {
        row[0] = ORE_MAX(row[0], s->owner_floor);
        row[1] = ORE_MAX(row[1], s->owner_floor);
    }
}

static void job_spk_cond(void * v, int t0, int t1, int thread) {
    const spk_cond_ctx * c = (const spk_cond_ctx *) v;
    const int            d = c->m->d_model;
    (void) thread;
    for (int t = t0; t < t1; ++t) {
        float * xt = c->x + (size_t) t * (size_t) d;
        if (c->has_fddt) {
            float f[4];
            ore_owner_row(c->s, t, f);
            const float   f0 = f[0], f1 = f[1], f2 = f[2], f3 = f[3];
            const float * fw = c->b->spk_fddt_w;
            const float * fb = c->b->spk_fddt_b;
            for (int ch = 0; ch < d; ++ch) {
                const float * wg = fw + (size_t) ch * 4u;
                const float * wb = fw + (size_t) (d + ch) * 4u;
                const float   gf = tanhf(wg[0] * f0 + wg[1] * f1 + wg[2] * f2 + wg[3] * f3 + fb[ch]);
                const float   bf = wb[0] * f0 + wb[1] * f1 + wb[2] * f2 + wb[3] * f3 + fb[d + ch];
                const float   gg = c->has_film ? c->gamma_g[ch] : 0.0f;
                const float   bg = c->has_film ? c->beta_g[ch] : 0.0f;
                xt[ch] = xt[ch] * (1.0f + gg + gf) + (bg + bf);
            }
        } else {
            for (int ch = 0; ch < d; ++ch) {
                xt[ch] = xt[ch] * (1.0f + c->gamma_g[ch]) + c->beta_g[ch];
            }
        }
    }
}

// Dual Target-Speaker Conditioning (FiLM + 80 ms FDDT) at the start of layer `l`
// before `ff1`. Completely skipped when `has_owner == 0` (0.00 diff vs legacy).
static void apply_speaker_cond(struct ore_session * s, const ore_block * b, float * x, int T) {
    if (!s->has_owner || s->oom || T <= 0) return;
    const int use_film = b->has_spk_film;
    const int use_fddt = b->has_spk_fddt && s->owner_fddt != NULL && s->owner_fddt_T > 0;
    if (!use_film && !use_fddt) return;

    const struct ore_model * m = s->m;
    const int                d = m->d_model;
    float * gamma_g = NULL;
    float * beta_g  = NULL;
    if (use_film) {
        const int r  = m->ts_film_rank;
        const int fd = m->ts_film_dim;
        float *   h  = need(s, &s->spk_h, (size_t) r);
        float *   gb = need(s, &s->spk_gb, (size_t) (2 * d));
        if (!h || !gb) return;
        s->k->gemv_f32(b->spk_film_w1, r, fd, s->owner_emb, h);
        for (int i = 0; i < r; ++i) {
            const float z = h[i] + b->spk_film_b1[i];
            h[i]          = z / (1.0f + ore_expf(-z));
        }
        s->k->gemv_f32(b->spk_film_w2, 2 * d, r, h, gb);
        gamma_g = gb;
        beta_g  = gb + d;
        for (int ch = 0; ch < d; ++ch) {
            gamma_g[ch] = tanhf(gamma_g[ch] + b->spk_film_b2[ch]);
            beta_g[ch]  = beta_g[ch] + b->spk_film_b2[d + ch];
        }
    }

    spk_cond_ctx ctx = { m, b, x, gamma_g, beta_g, s, use_film, use_fddt };
    ore_parallel_for(s->pool, T, 4, job_spk_cond, &ctx);
}

// ---- encoder hints (CPU) ----------------------------------------------------

#if ORE_ARM64
void ore_hint_i8_q8_add_neon(const int8_t * w, const float * row_scales, float layer_scale, int dim, int r0, int r1,
                             const int8_t * eq, const float * es, int rows, float * x, size_t xstride);
void ore_hint_i8_q80_add_neon(const int8_t * w, const float * row_scales, float layer_scale, int dim, int r0, int r1,
                              const ore_qact * xq, float * x, size_t xstride);
#endif

ORE_INLINE int hint_nearest_even(float v) {
    float   s = v + 12582912.f;
    int32_t i;
    memcpy(&i, &s, 4);
    return (i & 0x007fffff) - 0x00400000;
}

typedef struct {
    struct ore_session *     s;
    const struct ore_hints * hints;
    const ore_hint_layer *   hl;
    float *                  x_dst;  // x + hint_t0 * d_model
    float *                  y_tmp;  // [M][d_model]
    int                      M;      // active frames (hint_t1 - hint_t0)
    int                      d;      // d_model
    int                      use_q8_dot;
} hint_cpu_ctx;

typedef struct {
    const float * e;
    int           rows, dim;
    int8_t *      eq;  // [ntb][d4][16][4]
    float *       es;  // [ntb][16]
} hint_q8_prep_ctx;

static void job_hint_quant_frame_i8(void * v, int tb0, int tb1, int thread) {
    const hint_q8_prep_ctx * c  = (const hint_q8_prep_ctx *) v;
    const int                d4 = (c->dim + 3) / 4;
    (void) thread;
    for (int tb = tb0; tb < tb1; ++tb) {
        int8_t * qblk = c->eq + (size_t) tb * (size_t) d4 * 64u;
        float *  eblk = c->es + (size_t) tb * ORE_FB;
        memset(qblk, 0, (size_t) d4 * 64u);
        for (int f = 0; f < ORE_FB; ++f) {
            const int t = tb * ORE_FB + f;
            if (t >= c->rows) {
                eblk[f] = 0.0f;
                continue;
            }
            const float * row  = c->e + (size_t) t * (size_t) c->dim;
            float         amax = 0.0f;
            for (int k = 0; k < c->dim; ++k) {
                const float a = fabsf(row[k]);
                if (a > amax) amax = a;
            }
            const float sc  = amax / 127.0f;
            const float isc = sc != 0.0f ? (1.0f / sc) : 0.0f;
            eblk[f]         = sc;
            if (isc != 0.0f) {
                for (int k = 0; k < c->dim; ++k) {
                    int q = hint_nearest_even(row[k] * isc);
                    if (q > 127) q = 127;
                    if (q < -127) q = -127;
                    qblk[((size_t) (k >> 2) * ORE_FB + (size_t) f) * 4u + (size_t) (k & 3)] = (int8_t) q;
                }
            }
        }
    }
}

static void job_hint_f16(void * v, int r0, int r1, int thread) {
    const hint_cpu_ctx * c = (const hint_cpu_ctx *) v;
    const int            D = c->hints->hint_dim, d = c->d, M = c->M;
    const float          sc = c->hl->scale;
    c->s->k->gemm_f32(c->hl->weights, 1, (size_t) D, D, r0, r1, c->s->hint_in.xp.p, M, c->y_tmp, (size_t) d,
                      c->s->ts[thread].f.p);
    for (int m = 0; m < M; ++m) {
        float *       xr = c->x_dst + (size_t) m * (size_t) d;
        const float * yr = c->y_tmp + (size_t) m * (size_t) d;
        for (int r = r0; r < r1; ++r) xr[r] = ore_fmaf(sc, yr[r], xr[r]);
    }
}

static void job_hint_q80(void * v, int r0, int r1, int thread) {
    const hint_cpu_ctx * c  = (const hint_cpu_ctx *) v;
    const int            D  = c->hints->hint_dim, d = c->d, M = c->M;
    const float          sc = c->hl->scale;
    (void) thread;
    c->s->k->gemm_q80(c->hl->weights, D, r0, r1, &c->s->hint_in.q80, c->y_tmp, (size_t) d);
    for (int m = 0; m < M; ++m) {
        float *       xr = c->x_dst + (size_t) m * (size_t) d;
        const float * yr = c->y_tmp + (size_t) m * (size_t) d;
        for (int r = r0; r < r1; ++r) xr[r] = ore_fmaf(sc, yr[r], xr[r]);
    }
}

static void job_hint_i8_f32(void * v, int r0, int r1, int thread) {
    const hint_cpu_ctx * c    = (const hint_cpu_ctx *) v;
    const int            D    = c->hints->hint_dim, d = c->d, M = c->M;
    const float          sc   = c->hl->scale;
    const int8_t *       wq   = (const int8_t *) c->hl->weights;
    const float *        rsca = c->hl->row_scales;
    float *              wbuf = c->s->ts[thread].f.p;
    // Unpack 6 int8 rows at a time into thread scratch (pre-scaled by sc * row_scale)
    // and reuse ore's full SIMD gemm_f32 kernel (NEON/AVX2/AVX-512/SSE/generic).
    for (int r = r0; r < r1; r += 6) {
        const int nr = ORE_MIN(6, r1 - r);
        for (int i = 0; i < nr; ++i) {
            const float    rs  = sc * rsca[r + i];
            const int8_t * src = wq + (size_t) (r + i) * (size_t) D;
            float *        dst = wbuf + (size_t) i * (size_t) D;
            for (int k = 0; k < D; ++k) dst[k] = (float) src[k] * rs;
        }
        c->s->k->gemm_f32(wbuf, 0, (size_t) D, D, 0, nr, c->s->hint_in.xp.p, M, c->y_tmp + r, (size_t) d, NULL);
        for (int m = 0; m < M; ++m) {
            float *       xr = c->x_dst + (size_t) m * (size_t) d + r;
            const float * yr = c->y_tmp + (size_t) m * (size_t) d + r;
            for (int i = 0; i < nr; ++i) xr[i] += yr[i];
        }
    }
}

static void job_hint_i8_q8(void * v, int r0, int r1, int thread) {
    const hint_cpu_ctx * c   = (const hint_cpu_ctx *) v;
    const int            D   = c->hints->hint_dim, d = c->d, M = c->M;
    const int            d4  = (D + 3) / 4;
    const int            ntb = ore_frame_blocks(M);
    const size_t         q_b = (size_t) ntb * (size_t) d4 * 64u;
    const int8_t *       eq  = (const int8_t *) c->s->hint_eq.p;
    const float *        es  = (const float *) ((const uint8_t *) c->s->hint_eq.p + ((q_b + 63u) & ~(size_t) 63u));
    const int8_t *       wq  = (const int8_t *) c->hl->weights;
    (void) thread;
#if ORE_ARM64
    if (c->s->k == &ore_kernels_neon) {
        ore_hint_i8_q8_add_neon(wq, c->hl->row_scales, c->hl->scale, D, r0, r1, eq, es, M, c->x_dst, (size_t) d);
        return;
    }
#endif
    for (int r = r0; r < r1; ++r) {
        const int8_t * wr = wq + (size_t) r * (size_t) D;
        const float    rs = c->hl->scale * c->hl->row_scales[r];
        for (int t = 0; t < M; ++t) {
            const int      tb  = t / ORE_FB, f = t % ORE_FB;
            const int8_t * blk = eq + (size_t) tb * (size_t) d4 * 64u;
            int32_t        dot = 0;
            for (int k = 0; k < D; ++k) {
                dot += (int32_t) wr[k] * (int32_t) blk[((size_t) (k >> 2) * ORE_FB + (size_t) f) * 4u + (size_t) (k & 3)];
            }
            const float eff = rs * es[(size_t) tb * ORE_FB + (size_t) f];
            c->x_dst[(size_t) t * (size_t) d + (size_t) r] += (float) dot * eff;
        }
    }
}

static void job_hint_i8_q80(void * v, int r0, int r1, int thread) {
    const hint_cpu_ctx * c   = (const hint_cpu_ctx *) v;
    const int            D   = c->hints->hint_dim, d = c->d, M = c->M;
    const int            nb  = D / 32;
    const int8_t *       wq  = (const int8_t *) c->hl->weights;
    const ore_qact *     xq  = &c->s->hint_in.q80;
    (void) thread;
#if ORE_ARM64
    if (c->s->k == &ore_kernels_neon) {
        ore_hint_i8_q80_add_neon(wq, c->hl->row_scales, c->hl->scale, D, r0, r1, xq, c->x_dst, (size_t) d);
        return;
    }
#endif
    for (int r = r0; r < r1; ++r) {
        const int8_t * wr = wq + (size_t) r * (size_t) D;
        const float    rs = c->hl->scale * c->hl->row_scales[r];
        for (int t = 0; t < M; ++t) {
            const int tb  = t / ORE_FB, f = t % ORE_FB;
            float     sum = 0.0f;
            for (int b = 0; b < nb; ++b) {
                const int8_t * kw  = wr + (size_t) b * 32u;
                int32_t        dot = 0;
                for (int cc = 0; cc < 8; ++cc) {
                    const int8_t * a =
                        xq->q + (((size_t) tb * (size_t) (D / 4) + (size_t) (b * 8 + cc)) * ORE_FB + (size_t) f) * 4u;
                    dot += kw[4 * cc] * a[0] + kw[4 * cc + 1] * a[1] + kw[4 * cc + 2] * a[2] + kw[4 * cc + 3] * a[3];
                }
                sum = ore_fmaf((float) dot, xq->d[((size_t) tb * (size_t) nb + (size_t) b) * ORE_FB + (size_t) f], sum);
            }
            c->x_dst[(size_t) t * (size_t) d + (size_t) r] += sum * rs;
        }
    }
}

static int prepare_cpu_hints(struct ore_session * s, const struct ore_hints * hints, const float * e_ptr, int M,
                             int cpu_i8_mode) {
    const int D         = hints->hint_dim;
    const int ntb       = ore_frame_blocks(M);
    const int use_i8q80 = (hints->dtype == ORE_HINT_I8 && (cpu_i8_mode == 0 || cpu_i8_mode == 5) && (D % 32) == 0);
    if (hints->dtype == ORE_HINT_Q8_0 || use_i8q80) {
        lin_in_set(&s->hint_in, e_ptr, (size_t) D, M, D);
        if (!ore_qact_reserve(&s->hint_in.q80, M, D, ORE_Q80_BLOCK)) {
            s->oom = 1;
            return 0;
        }
        lin_ctx lc = { s, NULL, &s->hint_in, NULL, 0, D, NULL, NULL, 0, { NULL }, { NULL } };
        ore_parallel_for(s->pool, ntb, 1, job_quant_q80, &lc);
        s->hint_in.have_q80 = 1;
        return 1;
    }
    if (hints->dtype == ORE_HINT_I8 && cpu_i8_mode == 4) {
        const int    d4    = (D + 3) / 4;
        const size_t q_b   = ((size_t) ntb * (size_t) d4 * 64u + 63u) & ~(size_t) 63u;
        const size_t s_b   = (size_t) ntb * ORE_FB * sizeof(float);
        float *      store = need(s, &s->hint_eq, (q_b + s_b + sizeof(float) - 1u) / sizeof(float));
        if (!store) return 0;
        hint_q8_prep_ctx pc = { e_ptr, M, D, (int8_t *) store, (float *) ((uint8_t *) store + q_b) };
        ore_parallel_for(s->pool, ntb, 1, job_hint_quant_frame_i8, &pc);
        return 1;
    }
    // ORE_HINT_F16 or ORE_HINT_I8 (float activations / non-multiple-of-32 D): pack e once.
    lin_in_set(&s->hint_in, e_ptr, (size_t) D, M, D);
    if (!need(s, &s->hint_in.xp, (size_t) ntb * (size_t) D * ORE_FB)) return 0;
    lin_ctx lc = { s, NULL, &s->hint_in, NULL, 0, D, NULL, NULL, 0, { NULL }, { NULL } };
    ore_parallel_for(s->pool, ntb, 1, job_pack, &lc);
    s->hint_in.have_xp = 1;
    return 1;
}

static void apply_hints_cpu(struct ore_session * s, const struct ore_hints * hints, int l, float * x, float * y,
                            int hint_t0, int M, int cpu_i8_mode) {
    if (!hints || M <= 0 || s->oom) return;
    const int hk = hints->layer_to_k[l];
    if (hk < 0) return;
    const ore_hint_layer * hl = &hints->layers[hk];
    if (hl->scale == 0.0f) return;

    const int    d   = s->m->d_model;
    hint_cpu_ctx ctx = { s, hints, hl, x + (size_t) hint_t0 * (size_t) d, y, M, d, cpu_i8_mode };
    if (hints->dtype == ORE_HINT_F16) {
        ore_parallel_for(s->pool, d, 48, job_hint_f16, &ctx);
    } else if (hints->dtype == ORE_HINT_Q8_0) {
        ore_parallel_for(s->pool, d, 48, job_hint_q80, &ctx);
    } else if ((cpu_i8_mode == 0 || cpu_i8_mode == 5) && (hints->hint_dim % 32) == 0) {
        ore_parallel_for(s->pool, d, 48, job_hint_i8_q80, &ctx);
    } else if (cpu_i8_mode == 4) {
        ore_parallel_for(s->pool, d, 48, job_hint_i8_q8, &ctx);
    } else {
        ore_parallel_for(s->pool, d, 48, job_hint_i8_f32, &ctx);
    }
}

// Isolated CPU microbenchmark helper: runs prepare + all active hinted layers
// directly on [T][d_model] x, without unrelated Conformer block noise.
int ore_cpu_bench_hints_only(struct ore_session * s, int T, int mode_override) {
    const struct ore_model * m = s->m;
    const struct ore_hints * h = m->hints;
    if (!h || !s->hints_nonzero || !s->hints_buf || T <= 0) return 0;
    const int d  = m->d_model;
    const int M  = ORE_MIN(T, s->hints_n_steps);
    const int hD = h->hint_dim;
    s->oom       = 0;
    float * x    = need(s, &s->x, (size_t) T * (size_t) d);
    float * y    = need(s, &s->y, (size_t) T * (size_t) d);
    for (int i = 0; i < s->n_threads; ++i) {
        need(s, &s->ts[i].f, (size_t) 6 * (size_t) ORE_MAX(d, hD));
    }
    if (s->oom || !x || !y) return 0;
    if (!prepare_cpu_hints(s, h, s->hints_buf, M, mode_override)) return 0;
    for (int k = 0; k < h->n_layers; ++k) {
        apply_hints_cpu(s, h, h->layers[k].layer_idx, x, y, 0, M, mode_override);
    }
    return !s->oom;
}

static void add_into(struct ore_session * s, float * x, const float * y, int T, int n, int half) {
    frame_ctx c = { 0 };
    c.op        = half ? OP_ADD_HALF : OP_ADD;
    c.n         = n;
    c.T         = T;
    c.a         = y;
    c.astride   = (size_t) n;
    c.out       = x;
    c.ostride   = (size_t) n;
    frames(s, &c);
}

// ---- attention ----------------------------------------------------------------

typedef struct {
    struct ore_session * s;
    int                  T;
    const void *         p_data;
    int                  p_is_f16;
} att_ctx;

// One head: scores against keys and against relative positions, softmax,
// then the weighted sum of values.
static void job_heads(void * v, int h0, int h1, int thread) {
    att_ctx *            c  = (att_ctx *) v;
    struct ore_session * s  = c->s;
    const ore_kernels *  k  = s->k;
    ore_thread_scratch * ts = &s->ts[thread];
    const int            T  = c->T, d = s->m->d_model, hd = d / s->m->n_heads, P = 2 * T - 1;
    const int            ntb = ore_frame_blocks(T);
    const float          scale = 1.0f / sqrtf((float) hd);
    float *              ac = ts->ac.p;
    float *              bd = ts->bd.p;
    for (int h = h0; h < h1; ++h) {
        // content scores: ac[tq][tk] = q_u[tq] . k[tk]
        k->pack16(s->qu.p + h * hd, (size_t) d, T, hd, 0, ntb, ts->pk.p);
        k->gemm_f32(s->kk.p + h * hd, 0, (size_t) d, hd, 0, T, ts->pk.p, T, ac, (size_t) T, ts->f.p);
        // position scores: bd[tq][j] = q_v[tq] . p[j], j = tk - tq + T - 1
        k->pack16(s->qv.p + h * hd, (size_t) d, T, hd, 0, ntb, ts->pk.p);
        const void * pw = c->p_is_f16 ? (const void *) ((const uint16_t *) c->p_data + (size_t) h * hd)
                                      : (const void *) ((const float *) c->p_data + (size_t) h * hd);
        k->gemm_f32(pw, c->p_is_f16, (size_t) d, hd, 0, P, ts->pk.p, T, bd, (size_t) P, ts->f.p);
        const int band = s->m->att_band;
        for (int tq = 0; tq < T; ++tq) {
            float *       row = ac + (size_t) tq * T;
            const float * br  = bd + (size_t) tq * P + (T - 1 - tq);
            for (int tk = 0; tk < T; ++tk) row[tk] = (row[tk] + br[tk]) * scale;
            if (band > 0 && T - 1 > band) {
                // Out of reach: a score so low its weight is exactly zero.
                for (int tk = 0; tk < tq - band; ++tk) row[tk] = -1e30f;
                for (int tk = tq + band + 1; tk < T; ++tk) row[tk] = -1e30f;
            }
            k->softmax(row, T);
        }
        // out[tq][h][dd] = sum_tk attn[tq][tk] * v[tk][h][dd]
        k->pack16(ac, (size_t) T, T, T, 0, ntb, ts->pk2.p);
        k->gemm_f32(s->vt.p + (size_t) h * hd * T, 0, (size_t) T, T, 0, hd, ts->pk2.p, T, s->o.p + h * hd, (size_t) d,
                    ts->f.p);
    }
}

typedef struct {
    const float * v;
    float *       vt;
    int           T, d;
} tr_ctx;
static void job_transpose(void * vc, int c0, int c1, int thread) {
    tr_ctx * c = (tr_ctx *) vc;
    (void) thread;
    for (int ch = c0; ch < c1; ++ch) {
        float * dst = c->vt + (size_t) ch * c->T;
        for (int t = 0; t < c->T; ++t) dst[t] = c->v[(size_t) t * c->d + ch];
    }
}

#if ORE_IOS
#define ORE_CPU_POS_CACHE_MAX 192
#else
#define ORE_CPU_POS_CACHE_MAX 384
#endif

// Sinusoidal table for relative offsets T-1 .. -(T-1), as NeMo builds it.
static int build_positions(struct ore_session * s, int T) {
    const int d = s->m->d_model, P = 2 * T - 1;
    if (s->pos_T == T) return 1;
    float * pos = need(s, &s->pos, (size_t) P * d);
    if (!pos) return 0;
    // Single-precision values, as the model's reference computes them, but
    // through the double-precision functions rounded once: C libraries agree
    // on those, and not always on the single-precision ones.
    const float ln_10000 = (float) log(10000.0);
    for (int i = 0; i < P; ++i) {
        const float rel = (float) (T - 1 - i);
        float *     row = pos + (size_t) i * d;
        for (int kq = 0; kq < d / 2; ++kq) {
            const float div = (float) exp((double) ((float) (2 * kq) * (-ln_10000 / (float) d)));
            const float arg = rel * div;
            row[2 * kq]     = (float) sin((double) arg);
            row[2 * kq + 1] = (float) cos((double) arg);
        }
    }
    s->pos_T = T;
    lin_in_set(&s->in_pos, pos, (size_t) d, P, d);
    return 1;
}

// Lazily caches att_pos(sinusoid) for all layers as FP16 up to ORE_CPU_POS_CACHE_MAX
// frames so subsequent utterances skip the [2*T-1, d] x [d, d] GEMM in every block.
static int ensure_cpu_pos_cache(struct ore_session * s, int T) {
    if (T > ORE_CPU_POS_CACHE_MAX) return 0;
    if (T <= s->pos_proj_cap && s->pos_proj) return 1;
    const struct ore_model * m   = s->m;
    const int                d   = m->d_model;
    int                      cap = ((T + 63) / 64) * 64;
    if (cap < 128) cap = 128;
    if (cap > ORE_CPU_POS_CACHE_MAX) cap = ORE_CPU_POS_CACHE_MAX;
    const int    P          = 2 * cap - 1;
    const size_t layer_elem = (size_t) P * (size_t) d;
    if (!build_positions(s, cap)) return 0;
    float * tmp = need(s, &s->p, layer_elem);
    if (!tmp) return 0;
    uint16_t * cache = (uint16_t *) malloc((size_t) m->n_layers * layer_elem * sizeof(uint16_t));
    if (!cache) return 0;  // non-fatal: fall back to on-the-fly att_pos
    for (int l = 0; l < m->n_layers; ++l) {
        if (s->abort_fn && s->abort_fn(s->abort_user)) {
            free(cache);
            return 0;
        }
        linear(s, &m->blocks[l].att_pos, &s->in_pos, tmp, (size_t) d);
        add_bias(s, tmp, P, d, m->blocks[l].att_pos_b);
        if (s->oom) {
            free(cache);
            return 0;
        }
        uint16_t * dst = cache + (size_t) l * layer_elem;
        for (size_t i = 0; i < layer_elem; ++i) dst[i] = ore_f32_to_f16(tmp[i]);
    }
    free(s->pos_proj);
    s->pos_proj     = cache;
    s->pos_proj_cap = cap;
    // Release the temporary F32 position table, GEMM output, and quantized input
    // (~7-9 MB) now that all layers are cached compactly in FP16 s->pos_proj.
    ore_free(s->pos.p);
    s->pos.p   = NULL;
    s->pos.cap = 0;
    s->pos_T   = 0;
    ore_free(s->p.p);
    s->p.p   = NULL;
    s->p.cap = 0;
    ore_qact_free(&s->in_pos.q8k);
    ore_qact_free(&s->in_pos.q80);
    ore_free(s->in_pos.xp.p);
    s->in_pos.xp.p   = NULL;
    s->in_pos.xp.cap = 0;
    s->in_pos.have_q8k = s->in_pos.have_q80 = s->in_pos.have_xp = 0;
    return 1;
}

void ore_encoder_prepare(struct ore_session * s) { ensure_cpu_pos_cache(s, ORE_CPU_POS_CACHE_MAX); }

// ---- subsampling ----------------------------------------------------------------

typedef struct {
    struct ore_session * s;
    const float *        mel;  // [n_mels][T_mel]
    int                  T_mel, H1, H2, H3, len1, len2, len3;
    float *              flat;  // [T][sub_ch * n_mels / 8]
} pre_ctx;

static void relu_bias(float * a, size_t rows, int n, const float * bias) {
    for (size_t r = 0; r < rows; ++r) {
        float * p = a + r * (size_t) n;
        for (int i = 0; i < n; ++i) {
            const float v = p[i] + bias[i];
            p[i]          = v > 0.0f ? v : 0.0f;
        }
    }
}

// Output frames [e0, e1): three stride-2 stages over the rows they need.
// Rows past a stage's valid length are zeroed where the model zeroes them
// (after the first ReLU and after each depthwise convolution), not elsewhere.
static void job_pre(void * v, int e0, int e1, int thread) {
    pre_ctx *                c  = (pre_ctx *) v;
    struct ore_session *     s  = c->s;
    const struct ore_model * m  = s->m;
    const ore_kernels *      k  = s->k;
    ore_thread_scratch *     ts = &s->ts[thread];
    const int                C  = m->sub_ch, F0 = m->n_mels, F1 = F0 / 2, F2 = F0 / 4, F3 = F0 / 8;
    const int r2a = ORE_MAX(0, 2 * e0 - 1), r2b = ORE_MIN(c->H2, 2 * (e1 - 1) + 2);
    const int r1a = ORE_MAX(0, 2 * r2a - 1), r1b = ORE_MIN(c->H1, 2 * (r2b - 1) + 2);
    const int n1 = r1b - r1a, n2 = r2b - r2a, n3 = e1 - e0;
    const size_t P1 = (size_t) n1 * F1, P2 = (size_t) n2 * F2, P3 = (size_t) n3 * F3;
    float * patch = ore_buf_need(&ts->pre[0], P1 * 9);
    float * A1    = ore_buf_need(&ts->pre[1], P1 * C);
    float * B2    = ore_buf_need(&ts->pre[2], P2 * C);
    float * A2    = ore_buf_need(&ts->pre[3], P2 * C);
    float * B3    = ore_buf_need(&ts->pre[4], P3 * C);
    float * A3    = ore_buf_need(&ts->pre[5], P3 * C);
    size_t  xpn   = (size_t) ore_frame_blocks((int) P1) * 9 * ORE_FB;
    xpn           = ORE_MAX(xpn, (size_t) ore_frame_blocks((int) P2) * C * ORE_FB);
    float * xp    = ore_buf_need(&ts->pre[6], xpn);
    if (!patch || !A1 || !B2 || !A2 || !B3 || !A3 || !xp) {
        s->oom = 1;
        return;
    }
    // conv0: 3x3, stride 2, one input channel.
    for (int r = r1a; r < r1b; ++r) {
        for (int f = 0; f < F1; ++f) {
            float * pp = patch + ((size_t) (r - r1a) * F1 + f) * 9;
            for (int kh = 0; kh < 3; ++kh) {
                const int tt = 2 * r + kh - 1;
                for (int kw = 0; kw < 3; ++kw) {
                    const int ff = 2 * f + kw - 1;
                    pp[kh * 3 + kw] =
                        (tt >= 0 && tt < c->T_mel && ff >= 0 && ff < F0) ? c->mel[(size_t) ff * c->T_mel + tt] : 0.0f;
                }
            }
        }
    }
    ore_pack16(patch, 9, (int) P1, 9, 0, ore_frame_blocks((int) P1), xp);
    k->gemm_f32(m->c0w.data, 0, 9, 9, 0, C, xp, (int) P1, A1, (size_t) C, ts->f.p);
    relu_bias(A1, P1, C, (const float *) m->c0b.data);
    for (int r = ORE_MAX(r1a, c->len1); r < r1b; ++r) memset(A1 + (size_t) (r - r1a) * F1 * C, 0, sizeof(float) * F1 * C);

    // conv2 (depthwise, stride 2), conv3 (1x1), ReLU.
    for (int r = r2a; r < r2b; ++r) {
        float * row = B2 + (size_t) (r - r2a) * F2 * C;
        if (r >= c->len2) {
            memset(row, 0, sizeof(float) * F2 * C);
            continue;
        }
        for (int f = 0; f < F2; ++f) {
            const float * taps[9];
            for (int kh = 0; kh < 3; ++kh) {
                const int rr = 2 * r + kh - 1;
                for (int kw = 0; kw < 3; ++kw) {
                    const int ff = 2 * f + kw - 1;
                    taps[kh * 3 + kw] =
                        (rr >= 0 && rr < c->H1 && ff >= 0 && ff < F1) ? A1 + ((size_t) (rr - r1a) * F1 + ff) * C : NULL;
                }
            }
            k->dwconv_bias(taps, m->c2_t, 9, C, (const float *) m->c2b.data, row + (size_t) f * C);
        }
    }
    ore_pack16(B2, (size_t) C, (int) P2, C, 0, ore_frame_blocks((int) P2), xp);
    k->gemm_f32(m->c3w.data, 0, (size_t) C, C, 0, C, xp, (int) P2, A2, (size_t) C, ts->f.p);
    relu_bias(A2, P2, C, (const float *) m->c3b.data);

    // conv5 (depthwise, stride 2), conv6 (1x1), ReLU.
    for (int e = e0; e < e1; ++e) {
        float * row = B3 + (size_t) (e - e0) * F3 * C;
        if (e >= c->len3) {
            memset(row, 0, sizeof(float) * F3 * C);
            continue;
        }
        for (int f = 0; f < F3; ++f) {
            const float * taps[9];
            for (int kh = 0; kh < 3; ++kh) {
                const int rr = 2 * e + kh - 1;
                for (int kw = 0; kw < 3; ++kw) {
                    const int ff = 2 * f + kw - 1;
                    taps[kh * 3 + kw] =
                        (rr >= 0 && rr < c->H2 && ff >= 0 && ff < F2) ? A2 + ((size_t) (rr - r2a) * F2 + ff) * C : NULL;
                }
            }
            k->dwconv_bias(taps, m->c5_t, 9, C, (const float *) m->c5b.data, row + (size_t) f * C);
        }
    }
    ore_pack16(B3, (size_t) C, (int) P3, C, 0, ore_frame_blocks((int) P3), xp);
    k->gemm_f32(m->c6w.data, 0, (size_t) C, C, 0, C, xp, (int) P3, A3, (size_t) C, ts->f.p);
    relu_bias(A3, P3, C, (const float *) m->c6b.data);

    // Flatten: feature index is channel * F3 + frequency.
    for (int e = e0; e < e1; ++e) {
        float * dst = c->flat + (size_t) e * C * F3;
        for (int f = 0; f < F3; ++f) {
            const float * src = A3 + ((size_t) (e - e0) * F3 + f) * C;
            for (int ch = 0; ch < C; ++ch) dst[(size_t) ch * F3 + f] = src[ch];
        }
    }
}

// ---- the whole encoder ----------------------------------------------------------

static int aborted(struct ore_session * s) { return s->abort_fn && s->abort_fn(s->abort_user); }

static uint64_t hash_pcm_f32(const float * pcm, int n_samples) {
    uint64_t h = 0xcbf29ce484222325ULL ^ (uint64_t) (uint32_t) n_samples;
    const uint8_t * p = (const uint8_t *) pcm;
    const size_t nbytes = (size_t) n_samples * sizeof(float);
    size_t i = 0;
    for (; i + 8 <= nbytes; i += 8) {
        uint64_t w;
        memcpy(&w, p + i, 8);
        h = (h ^ w) * 0x100000001b3ULL;
    }
    if (i < nbytes) {
        uint64_t w = 0;
        memcpy(&w, p + i, nbytes - i);
        h = (h ^ w) * 0x100000001b3ULL;
    }
    return h ^ (h >> 33);
}

// Mel features, the three subsampling stages and the projection to d_model:
// s->x holds [*T_out][d_model]. With `all_frames` the frames past the valid
// length are computed too, as the model computes them (the speech-detection
// head looks at them); otherwise they are left out, because attention never
// looks at them and the decoder never reads them. *valid_out is the number of
// valid frames. Returns 0 on failure.
static int pre_encode(struct ore_session * s, const float * pcm, int n_samples, int all_frames, int reuse_mel,
                      uint64_t pcm_hash, int * T_out, int * valid_out) {
    const struct ore_model * m = s->m;
    const int                d = m->d_model, dff = m->d_ff;

    double    t0    = ore_now_ms();
    const int T_mel = ore_mel_frames(&m->mel, n_samples);
    if (T_mel < 3) return 0;
    float * mel    = NULL;
    int     mel_ok = 0;
    if (reuse_mel && s->mel.p && s->last_mel_frames == T_mel && s->last_mel_samples == n_samples &&
        pcm_hash != 0 && s->last_mel_hash == pcm_hash) {
        mel    = s->mel.p;
        mel_ok = 1;
    } else {
        mel = need(s, &s->mel, (size_t) m->n_mels * T_mel);
        if (mel) {
            if (!all_frames && s->mel_stream_active) {
                mel_ok = ore_mel_stream_finish(&s->mel_stream, pcm, n_samples, mel, s->pool);
                ore_mel_stream_reset(&s->mel_stream);
                s->mel_stream_active = 0;
            } else {
                mel_ok = ore_mel_compute_pool(&m->mel, pcm, n_samples, mel, s->pool);
            }
        }
    }
    if (!mel_ok) return 0;
    if (!all_frames || reuse_mel) {
        s->last_mel_frames  = T_mel;
        s->last_mel_samples = n_samples;
        s->last_mel_hash    = pcm_hash;
    } else {
        // Unrelated slice (e.g. longform VAD block) overwrote s->mel.p.
        s->last_mel_frames  = 0;
        s->last_mel_samples = 0;
        s->last_mel_hash    = 0;
    }
    if (!all_frames) dump(s, "enc.mel.in", mel, m->n_mels, T_mel);
    s->t_mel += ore_now_ms() - t0;

    pre_ctx pc;
    pc.s     = s;
    pc.mel   = mel;
    pc.T_mel = T_mel;
    pc.H1    = (T_mel - 1) / 2 + 1;
    pc.H2    = (pc.H1 - 1) / 2 + 1;
    pc.H3    = (pc.H2 - 1) / 2 + 1;
    if (m->length_masking) {
        // Valid lengths count from the samples, not from the padded mel.
        const int len0 = n_samples / m->mel.hop_length;
        pc.len1        = (len0 - 1) / 2 + 1;
        pc.len2        = (pc.len1 - 1) / 2 + 1;
        pc.len3        = (pc.len2 - 1) / 2 + 1;
    } else {
        pc.len1 = pc.H1;
        pc.len2 = pc.H2;
        pc.len3 = pc.H3;
    }
    const int valid = ORE_MIN(pc.len3, pc.H3);
    const int T     = all_frames ? pc.H3 : valid;
    if (valid < 1) return 0;
    const int n_flat = m->sub_ch * (m->n_mels / 8);
    pc.flat          = need(s, &s->flat, (size_t) T * n_flat);
    for (int i = 0; i < s->n_threads; ++i) {
        size_t fs = (size_t) 6 * ORE_MAX(ORE_MAX(dff, d), ORE_MAX(n_flat, T));
        need(s, &s->ts[i].f, fs);
    }
    float * x = need(s, &s->x, (size_t) T * d);
    if (s->oom) return 0;
    ore_parallel_for(s->pool, T, 8, job_pre, &pc);
    if (s->oom) return 0;

    lin_in_set(&s->in_a, pc.flat, (size_t) n_flat, T, n_flat);
    linear(s, &m->pre_out_w, &s->in_a, x, (size_t) d);
    frame_ctx c = { 0 };
    c.op        = OP_ADD_BIAS;
    c.n         = d;
    c.T         = T;
    c.out       = x;
    c.ostride   = (size_t) d;
    c.a         = x;
    c.astride   = (size_t) d;
    c.p0        = (const float *) m->pre_out_b.data;
    frames(s, &c);
    if (s->oom) return 0;
    *T_out     = T;
    *valid_out = valid;
    return 1;
}

typedef struct {
    struct ore_session * s;
    const float *        h;      // [T][H]
    float *              patch;  // [T][H * K]
    int                  T, H, K;
} vad_ctx;
static void job_vad_patch(void * v, int b, int e, int thread) {
    vad_ctx * c = (vad_ctx *) v;
    (void) thread;
    const int half = c->K / 2;
    for (int t = b; t < e; ++t) {
        float * p = c->patch + (size_t) t * c->H * c->K;
        for (int kk = 0; kk < c->K; ++kk) {
            const int     tt  = t + kk - half;
            const float * src = (tt >= 0 && tt < c->T) ? c->h + (size_t) tt * c->H : NULL;
            for (int ic = 0; ic < c->H; ++ic) p[(size_t) ic * c->K + kk] = src ? src[ic] : 0.0f;
        }
    }
}

typedef struct {
    struct ore_session * s;
    const void *         w;
    int                  n_in, rows;
    const float *        xp;
    float *              y;
    size_t               ystride;
} plain_ctx;
static void job_plain_f32(void * v, int b, int e, int thread) {
    plain_ctx * c = (plain_ctx *) v;
    c->s->k->gemm_f32(c->w, 0, (size_t) c->n_in, c->n_in, b, e, c->xp, c->rows, c->y, c->ystride,
                      c->s->ts[thread].f.p);
}

// The speech-detection head over one stretch of audio: the probability of
// speech at each valid encoder frame (80 ms each). *probs points into the
// session. Returns 0 on failure.
int ore_speech_probs(struct ore_session * s, const float * pcm, int n_samples, const float ** probs, int * n) {
    const struct ore_model * m = s->m;
    const int                d = m->d_model, H = m->vad_hidden, K = m->vad_kernel;
    const double             t0 = ore_now_ms();
    int                      T = 0, valid = 0;
    s->oom = 0;
    if (aborted(s)) return 0;
    if (!m->has_vad) return 0;
    const uint64_t pcm_hash = (n_samples > 0 && pcm) ? hash_pcm_f32(pcm, n_samples) : 0;
    const float *  x_src    = NULL;
    if (s->pre_x.p && !s->pre_x_on_metal && s->pre_x_H3 > 0 && s->pre_x_samples == n_samples &&
        pcm_hash != 0 && s->pre_x_hash == pcm_hash) {
        T     = s->pre_x_H3;
        valid = s->pre_x_T;
        x_src = s->pre_x.p;
    } else {
        if (!pre_encode(s, pcm, n_samples, 1, 1, pcm_hash, &T, &valid)) return 0;
        x_src = s->x.p;
    }
    if (aborted(s)) return 0;
    const int ntb = ore_frame_blocks(T);
    float *   h   = need(s, &s->h, (size_t) T * ORE_MAX(H, 1) * 2);
    float *   c2  = h ? h + (size_t) T * H : NULL;
    float *   pat = need(s, &s->y, (size_t) T * H * K);
    float *   xp  = need(s, &s->in_a.xp, (size_t) ntb * ORE_MAX(d, H * K) * ORE_FB);
    float *   pr  = need(s, &s->o, (size_t) T);
    for (int i = 0; i < s->n_threads; ++i) need(s, &s->ts[i].f, (size_t) 6 * ORE_MAX(ORE_MAX(d, H * K), m->d_ff));
    if (s->oom) return 0;

    // proj (1x1 convolution), bias, SiLU.
    ore_pack16(x_src, (size_t) d, T, d, 0, ntb, xp);
    plain_ctx pc = { s, m->vad_proj_w, d, T, xp, h, (size_t) H };
    ore_parallel_for(s->pool, H, 48, job_plain_f32, &pc);
    for (int t = 0; t < T; ++t) {
        float * r = h + (size_t) t * H;
        for (int i = 0; i < H; ++i) r[i] = r[i] + m->vad_proj_b[i];
        s->k->silu(r, (size_t) H);
    }
    // Context convolution over K frames, bias, SiLU.
    vad_ctx vc = { s, h, pat, T, H, K };
    ore_parallel_for(s->pool, T, 32, job_vad_patch, &vc);
    ore_pack16(pat, (size_t) H * K, T, H * K, 0, ntb, xp);
    plain_ctx cc = { s, m->vad_ctx_w, H * K, T, xp, c2, (size_t) H };
    ore_parallel_for(s->pool, H, 48, job_plain_f32, &cc);
    for (int t = 0; t < T; ++t) {
        float * r = c2 + (size_t) t * H;
        for (int i = 0; i < H; ++i) r[i] = r[i] + m->vad_ctx_b[i];
        s->k->silu(r, (size_t) H);
        // Output: one weight per channel, bias, sigmoid.
        float acc = 0.0f;
        for (int i = 0; i < H; ++i) acc = ore_fmaf(m->vad_out_w[i], r[i], acc);
        acc   = acc + m->vad_out_b;
        pr[t] = 1.0f / (1.0f + ore_expf(-acc));
    }
    s->t_encode += ore_now_ms() - t0;
    *probs = pr;
    *n     = valid;
    return 1;
}

int ore_encode(struct ore_session * s, const float * pcm, int n_samples, const float ** enc, int * T_out) {
    const struct ore_model * m = s->m;
    const int                d = m->d_model, dff = m->d_ff;
    s->oom                     = 0;
    s->dec.ext_enc_proj        = NULL;
    const int      want_metal_pre = (m->hints != NULL && !s->dump && n_samples > 0);
    const int      want_cpu_pre   = ((m->hints != NULL || m->has_vad) && !s->dump && n_samples > 0);
    const uint64_t pcm_hash       = (want_metal_pre || want_cpu_pre) ? hash_pcm_f32(pcm, n_samples) : 0;
#if ORE_HAS_METAL
    if (ore_session_gpu_allowed(s)) {
        if (!s->metal && !m->metal_failed) {
            ore_metal_model * mm = ore_metal_model_get(m);
            if (mm) s->metal = ore_metal_session_create(m, mm);
        }
        if (s->metal) {
            const int    T_mel     = ore_mel_frames(&m->mel, n_samples);
            if (T_mel < 3) return 0;
            const int    metal_hit = want_metal_pre && s->pre_x_on_metal && s->pre_x_T > 0 &&
                                     s->pre_x_samples == n_samples && s->pre_x_T_mel == T_mel &&
                                     s->pre_x_hash == pcm_hash;
            float *      mel       = NULL;
            if (metal_hit) {
                if (s->mel_stream_active) {
                    ore_mel_stream_reset(&s->mel_stream);
                    s->mel_stream_active = 0;
                }
            } else {
                const double t_m0 = ore_now_ms();
                mel = need(s, &s->mel, (size_t) m->n_mels * (size_t) T_mel);
                int mel_ok = 0;
                if (mel) {
                    if (s->mel_stream_active) {
                        mel_ok = ore_mel_stream_finish(&s->mel_stream, pcm, n_samples, mel, s->pool);
                        ore_mel_stream_reset(&s->mel_stream);
                        s->mel_stream_active = 0;
                    } else {
                        mel_ok = ore_mel_compute_pool(&m->mel, pcm, n_samples, mel, s->pool);
                    }
                }
                if (!mel_ok) return 0;
                s->last_mel_frames  = T_mel;
                s->last_mel_samples = n_samples;
                s->last_mel_hash    = pcm_hash;
                dump(s, "enc.mel.in", mel, m->n_mels, T_mel);
                s->t_mel += ore_now_ms() - t_m0;
            }
            const double t_e0 = ore_now_ms();
            const int    mr   = ore_metal_encode_ex(s, mel, T_mel, n_samples, metal_hit,
                                                    want_metal_pre && !metal_hit, enc, T_out);
            if (mr > 0) {
                s->t_encode += ore_now_ms() - t_e0;
                if (want_metal_pre && !metal_hit) {
                    s->pre_x_T        = *T_out;
                    s->pre_x_H3       = 0;
                    s->pre_x_T_mel    = T_mel;
                    s->pre_x_samples  = n_samples;
                    s->pre_x_hash     = pcm_hash;
                    s->pre_x_on_metal = 1;
                }
                dump(s, "enc.final", *enc, *T_out, d);
                return 1;
            }
            if (mr == 0 || aborted(s) || s->oom) return 0;
            // mr < 0: Metal unavailable or disallowed (e.g., iOS moved to
            // background mid-take); fall through transparently to CPU NEON.
            s->dec.ext_enc_proj = NULL;
        }
    }
#endif
    int T = 0, valid = 0;
    const double mel_before = s->t_mel;
    double       t0         = ore_now_ms();
    const int    cpu_hit    = want_cpu_pre && !s->pre_x_on_metal && s->pre_x.p != NULL &&
                              s->pre_x_T > 0 && s->pre_x_samples == n_samples && s->pre_x_hash == pcm_hash;
    if (cpu_hit) {
        if (s->mel_stream_active) {
            ore_mel_stream_reset(&s->mel_stream);
            s->mel_stream_active = 0;
        }
        T     = s->pre_x_T;
        valid = T;
        float * x_dst = need(s, &s->x, (size_t) T * (size_t) d);
        if (!x_dst || s->oom) return 0;
        memcpy(x_dst, s->pre_x.p, (size_t) T * (size_t) d * sizeof(float));
        for (int i = 0; i < s->n_threads; ++i) {
            const int n_flat = m->sub_ch * (m->n_mels / 8);
            size_t    fs     = (size_t) 6 * ORE_MAX(ORE_MAX(dff, d), ORE_MAX(n_flat, T));
            need(s, &s->ts[i].f, fs);
        }
        if (s->oom) return 0;
    } else {
        const int compute_all = (m->has_vad && want_cpu_pre) ? 1 : 0;
        int       H3          = 0;
        if (compute_all) {
            // Preserve mel_stream read-ahead on the main encode pass while computing H3 rows for VAD reuse.
            const int T_mel = ore_mel_frames(&m->mel, n_samples);
            if (T_mel >= 3 && s->mel_stream_active) {
                const double tm0 = ore_now_ms();
                float *      mel = need(s, &s->mel, (size_t) m->n_mels * (size_t) T_mel);
                if (!mel || !ore_mel_stream_finish(&s->mel_stream, pcm, n_samples, mel, s->pool)) return 0;
                ore_mel_stream_reset(&s->mel_stream);
                s->mel_stream_active = 0;
                s->last_mel_frames   = T_mel;
                s->last_mel_samples  = n_samples;
                s->last_mel_hash     = pcm_hash;
                s->t_mel += ore_now_ms() - tm0;
            }
        }
        if (!pre_encode(s, pcm, n_samples, compute_all, compute_all ? 1 : 0, pcm_hash, &H3, &valid)) return 0;
        T = valid;
        if (want_cpu_pre) {
            const int save_rows = compute_all ? H3 : T;
            float *   saved     = ore_buf_need(&s->pre_x, (size_t) save_rows * (size_t) d);
            if (saved) {
                memcpy(saved, s->x.p, (size_t) save_rows * (size_t) d * sizeof(float));
                s->pre_x_T        = valid;
                s->pre_x_H3       = compute_all ? H3 : 0;
                s->pre_x_T_mel    = s->last_mel_frames;
                s->pre_x_samples  = n_samples;
                s->pre_x_hash     = pcm_hash;
                s->pre_x_on_metal = 0;
            }
        }
    }
    t0 += s->t_mel - mel_before;  // the mel's share is reported on its own

    float * x  = s->x.p;
    float * xn = need(s, &s->xn, (size_t) T * d);
    float * h  = need(s, &s->h, (size_t) T * ORE_MAX(dff, 2 * d));
    float * y  = need(s, &s->y, (size_t) T * d);
    float * q  = need(s, &s->q, (size_t) T * d);
    float * kk = need(s, &s->kk, (size_t) T * d);
    float * vv = need(s, &s->v, (size_t) T * d);
    float * vt = need(s, &s->vt, (size_t) T * d);
    float * qu = need(s, &s->qu, (size_t) T * d);
    float * qv = need(s, &s->qv, (size_t) T * d);
    float * o  = need(s, &s->o, (size_t) T * d);
    float * gl = need(s, &s->gl, (size_t) T * d);
    float * cv = need(s, &s->cv, (size_t) T * d);
    const int ntb = ore_frame_blocks(T), hd = d / m->n_heads;
    for (int i = 0; i < s->n_threads; ++i) {
        need(s, &s->ts[i].ac, (size_t) T * T);
        need(s, &s->ts[i].bd, (size_t) T * (2 * T - 1));
        need(s, &s->ts[i].pk, (size_t) ntb * hd * ORE_FB);
        need(s, &s->ts[i].pk2, (size_t) ntb * T * ORE_FB);
    }
    if (s->oom) return 0;
    const int use_pos_cache = ensure_cpu_pos_cache(s, T);
    if (aborted(s)) return 0;
    if (!use_pos_cache && !build_positions(s, T)) return 0;
    float * p = need(s, &s->p, (size_t) (2 * T - 1) * d);
    if (s->oom) return 0;
    const size_t pos_layer_elem = use_pos_cache ? (size_t) (2 * s->pos_proj_cap - 1) * (size_t) d : 0;
    const size_t pos_slice_elem = use_pos_cache ? (size_t) (s->pos_proj_cap - T) * (size_t) d : 0;
    const struct ore_hints * active_hints = NULL;
    int                      hint_t0 = 0, hint_M = 0, hint_i8_mode = s->hint_mode_override;
    if (m->hints && s->hints_nonzero && s->hints_buf && s->hints_n_steps > 0) {
        const int off = s->hints_base_offset + s->hints_seg_offset;
        int       t0h = (off < 0) ? -off : 0;
        int       t1h = s->hints_n_steps - off;
        if (t1h > T) t1h = T;
        if (t0h < t1h) {
            int any_scale = 0;
            for (int hk = 0; hk < m->hints->n_layers; ++hk) {
                if (m->hints->layers[hk].scale != 0.0f) {
                    any_scale = 1;
                    break;
                }
            }
            if (any_scale) {
                active_hints = m->hints;
                hint_t0      = t0h;
                hint_M       = t1h - t0h;
                const int hD = active_hints->hint_dim;
                for (int i = 0; i < s->n_threads; ++i) {
                    if ((size_t) 6 * (size_t) hD > s->ts[i].f.cap) need(s, &s->ts[i].f, (size_t) 6 * (size_t) hD);
                }
                if (!s->oom) {
                    const float * e_ptr = s->hints_buf + (size_t) (off + t0h) * (size_t) hD;
                    if (!prepare_cpu_hints(s, active_hints, e_ptr, hint_M, hint_i8_mode)) return 0;
                }
            }
        }
    }
    if (s->oom) return 0;
    dump(s, "enc.pre_encode.out", x, T, d);

    int tap_targets[ORE_ENC_TAP_MAX];
    const int n_taps = (s->n_enc_taps > 0 && s->n_enc_taps <= ORE_ENC_TAP_MAX) ? s->n_enc_taps : 0;
    for (int ti = 0; ti < n_taps; ++ti) {
        const int tl    = s->enc_tap_layers[ti];
        tap_targets[ti] = (tl == ORE_ENC_TAP_FINAL)
                              ? (m->n_layers - 1)
                              : ((tl >= 0 && tl < m->n_layers) ? tl : -1);
    }

    const ore_addon * active_addon = (s->addon_enabled && m->addon) ? m->addon : NULL;

    for (int l = 0; l < m->n_layers && !s->oom; ++l) {
        const ore_block * b = &m->blocks[l];
        char              name[64];
        if (aborted(s)) return 0;

        // Target-Speaker FiLM + 80 ms FDDT conditioning before ff1 (no-op when has_owner == 0).
        apply_speaker_cond(s, b, x, T);
        // Optional 80 ms encoder hints before ff1 (no-op when absent or all zeros).
        if (active_hints) apply_hints_cpu(s, active_hints, l, x, y, hint_t0, hint_M, hint_i8_mode);
        if (s->oom) return 0;

        // Feed-forward 1, half-weighted.
        layer_norm(s, x, xn, T, d, &b->norm_ff1_w, &b->norm_ff1_b);
        lin_in_set(&s->in_a, xn, (size_t) d, T, d);
        linear_addon(s, &b->ff1_l1, &s->in_a, h, (size_t) dff, ore_addon_enc(active_addon, l, ORE_ADDON_ENC_FF1_UP));
        add_bias(s, h, T, dff, b->ff1_l1_b);
        {
            frame_ctx c = { 0 };
            c.op        = OP_SILU;
            c.n         = dff;
            c.T         = T;
            c.a         = h;
            c.astride   = (size_t) dff;
            c.out       = h;
            c.ostride   = (size_t) dff;
            frames(s, &c);
        }
        lin_in_set(&s->in_a, h, (size_t) dff, T, dff);
        linear_addon(s, &b->ff1_l2, &s->in_a, y, (size_t) d, ore_addon_enc(active_addon, l, ORE_ADDON_ENC_FF1_DOWN));
        add_bias(s, y, T, d, b->ff1_l2_b);
        add_into(s, x, y, T, d, 1);
        if (l == 0) dump(s, "enc.block.0.ff1", x, T, d);
        if (aborted(s)) return 0;

        // Self-attention with relative positions.
        layer_norm(s, x, xn, T, d, &b->norm_attn_w, &b->norm_attn_b);
        lin_in_set(&s->in_a, xn, (size_t) d, T, d);
        {
            const ore_addon_entry * aq = ore_addon_enc(active_addon, l, ORE_ADDON_ENC_ATT_Q);
            const ore_addon_entry * ak = ore_addon_enc(active_addon, l, ORE_ADDON_ENC_ATT_K);
            const ore_addon_entry * av = ore_addon_enc(active_addon, l, ORE_ADDON_ENC_ATT_V);
            if (aq || ak || av) {
                const ore_addon_entry * de[3];
                float *                 dz[3];
                float *                 zq = NULL, * zk = NULL, * zv = NULL;
                int                     nd = 0;
                const size_t tot = (size_t) T * ((aq ? (size_t) aq->rank : 0u) +
                                                 (ak ? (size_t) ak->rank : 0u) +
                                                 (av ? (size_t) av->rank : 0u));
                float * zb = need(s, &s->addon_z, tot);
                if (zb) {
                    size_t off = 0;
                    if (aq) { zq = zb + off; off += (size_t) T * (size_t) aq->rank; de[nd] = aq; dz[nd++] = zq; }
                    if (ak) { zk = zb + off; off += (size_t) T * (size_t) ak->rank; de[nd] = ak; dz[nd++] = zk; }
                    if (av) { zv = zb + off;                                        de[nd] = av; dz[nd++] = zv; }
                }
                linear_ex(s, &b->att_q, &s->in_a, q, (size_t) d, aq, zq, nd, de, dz);
                add_bias(s, q, T, d, b->att_q_b);
                linear_ex(s, &b->att_k, &s->in_a, kk, (size_t) d, ak, zk, 0, NULL, NULL);
                add_bias(s, kk, T, d, b->att_k_b);
                linear_ex(s, &b->att_v, &s->in_a, vv, (size_t) d, av, zv, 0, NULL, NULL);
                add_bias(s, vv, T, d, b->att_v_b);
            } else {
                linear(s, &b->att_q, &s->in_a, q, (size_t) d);
                add_bias(s, q, T, d, b->att_q_b);
                linear(s, &b->att_k, &s->in_a, kk, (size_t) d);
                add_bias(s, kk, T, d, b->att_k_b);
                linear(s, &b->att_v, &s->in_a, vv, (size_t) d);
                add_bias(s, vv, T, d, b->att_v_b);
            }
        }
        const void * p_data = p;
        if (use_pos_cache) {
            p_data = s->pos_proj + (size_t) l * pos_layer_elem + pos_slice_elem;
        } else {
            linear(s, &b->att_pos, &s->in_pos, p, (size_t) d);
            add_bias(s, p, 2 * T - 1, d, b->att_pos_b);
        }
        {
            frame_ctx c = { 0 };
            c.op        = OP_ADD_VEC2;
            c.n         = d;
            c.T         = T;
            c.a         = q;
            c.astride   = (size_t) d;
            c.out       = qu;
            c.out2      = qv;
            c.ostride   = (size_t) d;
            c.p0        = (const float *) b->pos_u.data;
            c.p1        = (const float *) b->pos_v.data;
            frames(s, &c);
            tr_ctx tc = { vv, vt, T, d };
            ore_parallel_for(s->pool, d, 64, job_transpose, &tc);
            att_ctx ac = { s, T, p_data, use_pos_cache };
            ore_parallel_for(s->pool, m->n_heads, 1, job_heads, &ac);
        }
        lin_in_set(&s->in_a, o, (size_t) d, T, d);
        linear_addon(s, &b->att_out, &s->in_a, y, (size_t) d, ore_addon_enc(active_addon, l, ORE_ADDON_ENC_ATT_OUT));
        add_bias(s, y, T, d, b->att_out_b);
        add_into(s, x, y, T, d, 0);
        if (l == 0) dump(s, "enc.block.0.attn", x, T, d);
        if (aborted(s)) return 0;

        // Convolution module.
        layer_norm(s, x, xn, T, d, &b->norm_conv_w, &b->norm_conv_b);
        lin_in_set(&s->in_a, xn, (size_t) d, T, d);
        linear_addon(s, &b->pw1, &s->in_a, h, (size_t) (2 * d), ore_addon_enc(active_addon, l, ORE_ADDON_ENC_CONV_IN));
        add_bias(s, h, T, 2 * d, b->pw1_b);
        {
            frame_ctx c = { 0 };
            c.op        = OP_GLU;
            c.n         = d;
            c.T         = T;
            c.a         = h;
            c.astride   = (size_t) (2 * d);
            c.out       = gl;
            c.ostride   = (size_t) d;
            frames(s, &c);
            c.op      = OP_DWCONV;
            c.a       = gl;
            c.astride = (size_t) d;
            c.out     = cv;
            c.blk     = b;
            frames(s, &c);
        }
        lin_in_set(&s->in_a, cv, (size_t) d, T, d);
        linear_addon(s, &b->pw2, &s->in_a, y, (size_t) d, ore_addon_enc(active_addon, l, ORE_ADDON_ENC_CONV_OUT));
        add_bias(s, y, T, d, b->pw2_b);
        add_into(s, x, y, T, d, 0);
        if (l == 0) dump(s, "enc.block.0.conv", x, T, d);
        if (aborted(s)) return 0;

        // Feed-forward 2, half-weighted.
        layer_norm(s, x, xn, T, d, &b->norm_ff2_w, &b->norm_ff2_b);
        lin_in_set(&s->in_a, xn, (size_t) d, T, d);
        linear_addon(s, &b->ff2_l1, &s->in_a, h, (size_t) dff, ore_addon_enc(active_addon, l, ORE_ADDON_ENC_FF2_UP));
        add_bias(s, h, T, dff, b->ff2_l1_b);
        {
            frame_ctx c = { 0 };
            c.op        = OP_SILU;
            c.n         = dff;
            c.T         = T;
            c.a         = h;
            c.astride   = (size_t) dff;
            c.out       = h;
            c.ostride   = (size_t) dff;
            frames(s, &c);
        }
        lin_in_set(&s->in_a, h, (size_t) dff, T, dff);
        linear_addon(s, &b->ff2_l2, &s->in_a, y, (size_t) d, ore_addon_enc(active_addon, l, ORE_ADDON_ENC_FF2_DOWN));
        add_bias(s, y, T, d, b->ff2_l2_b);
        add_into(s, x, y, T, d, 1);
        if (l == 0) dump(s, "enc.block.0.ff2", x, T, d);

        layer_norm(s, x, x, T, d, &b->norm_out_w, &b->norm_out_b);
        if (n_taps > 0) {
            for (int ti = 0; ti < n_taps; ++ti) {
                if (l == tap_targets[ti]) {
                    float * td = need(s, &s->enc_tap_bufs[ti], (size_t) T * (size_t) d);
                    if (td) {
                        memcpy(td, x, (size_t) T * (size_t) d * sizeof(float));
                        s->enc_tap_T[ti]   = T;
                        s->enc_tap_dim[ti] = d;
                    }
                }
            }
        }
        if (s->dump) {
            snprintf(name, sizeof name, "enc.block.%d.out", l);
            dump(s, name, x, T, d);
        }
    }
    if (s->oom) return 0;
    dump(s, "enc.final", x, T, d);
    s->t_encode += ore_now_ms() - t0;
    *enc   = x;
    *T_out = T;
    return 1;
}
