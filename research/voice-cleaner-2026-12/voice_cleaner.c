#include "voice_cleaner.h"
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef __APPLE__
#include <Accelerate/Accelerate.h>
#endif

enum { BANDS = 32, WIDTH = 128, HIDDEN = 256, LAYERS = 6, WIN = 512, HOP = 128, BINS = WIN / 2 + 1, OWNER = 192, MASK = 512 };
static const float EPS = 1.1920929e-07f;

typedef struct { const float *scale, *shift, *in[2], *rec[2], *bias[2], *proj, *proj_bias; } rnn_weights;      // in: 128 x 1024, rec: 256 x 1024, proj: 512 x 128
typedef struct { const float *scale, *shift, *w, *b; } band_in;
typedef struct { const float *scale, *shift, *w1, *b1, *w2, *b2, *w3, *b3; } band_out;
struct voice_cleaner { float * data; int width[BANDS]; band_in in[BANDS]; band_out out[BANDS]; const float *owner_w, *owner_b; rnn_weights time[LAYERS], across[LAYERS]; };

// c[m,n] += a[m,k] * b[k,n], or = when fresh
static void multiply(int m, int n, int k, const float * a, int la, const float * b, float * c, int lc, int fresh) {
#ifdef __APPLE__
    cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, m, n, k, 1.f, a, la, b, n, fresh ? 0.f : 1.f, c, lc);
#else
    for (int i = 0; i < m; ++i) {
        float * restrict y = c + (size_t) i * lc;
        if (fresh) memset(y, 0, n * sizeof *y);
        int j = 0;
        for (; j + 4 <= k; j += 4) {
            const float p = a[(size_t) i * la + j], q = a[(size_t) i * la + j + 1], r = a[(size_t) i * la + j + 2], s = a[(size_t) i * la + j + 3];
            const float *u = b + (size_t) j * n, *v = u + n, *w = v + n, *x = w + n;
            for (int l = 0; l < n; ++l) y[l] += p * u[l] + q * v[l] + r * w[l] + s * x[l];
        }
        for (; j < k; ++j) { const float p = a[(size_t) i * la + j]; const float * u = b + (size_t) j * n; for (int l = 0; l < n; ++l) y[l] += p * u[l]; }
    }
#endif
}

static inline float quick_exp(float x) {      // 2^(x/ln 2), relative error under 2e-7 between -87 and 87
    x = x < -87.f ? -87.f : x > 87.f ? 87.f : x;
    const float z = x * 1.44269504f, k = floorf(z + .5f), r = (x - k * .693359375f) + k * 2.12194440e-4f;
    const float p = 1.f + r * (1.f + r * (.5f + r * (1.6666667e-1f + r * (4.1666663e-2f + r * (8.3333310e-3f + r * 1.3888990e-3f)))));
    union { int32_t i; float f; } u = { ((int32_t) k + 127) << 23 };
    return p * u.f;
}
static inline float quick_tanh(float x) { const float e = quick_exp(2.f * (x > 9.f ? 9.f : x < -9.f ? -9.f : x)); return (e - 1.f) / (e + 1.f); }
static inline float quick_sigmoid(float x) { return 1.f / (1.f + quick_exp(-x)); }

// One direction of one layer: x[steps][batch][128] -> y[steps][batch][256], batch rows from .. to
typedef struct { const float * x; float * y; const rnn_weights * w; int steps, batch, from, to, back; } half;
static void * run_half(void * arg) {
    const half * a = arg; const int B = a->to - a->from, G = 4 * HIDDEN;
    float * h = calloc((size_t) B * HIDDEN * 2, sizeof(float)), * c = h + (size_t) B * HIDDEN, * g = malloc((size_t) B * G * sizeof(float));
    for (int s = 0; s < a->steps; ++s) {
        const int t = a->back ? a->steps - 1 - s : s;
        multiply(B, G, WIDTH, a->x + ((size_t) t * a->batch + a->from) * WIDTH, WIDTH, a->w->in[a->back], g, G, 1);
        multiply(B, G, HIDDEN, h, HIDDEN, a->w->rec[a->back], g, G, 0);
        for (int b = 0; b < B; ++b) {
            float * restrict H = h + (size_t) b * HIDDEN, * restrict C = c + (size_t) b * HIDDEN; const float * restrict q = g + (size_t) b * G, * restrict e = a->w->bias[a->back];
            for (int i = 0; i < HIDDEN; ++i) {
                const float in = quick_sigmoid(q[i] + e[i]), keep = quick_sigmoid(q[HIDDEN + i] + e[HIDDEN + i]), cell = quick_tanh(q[2 * HIDDEN + i] + e[2 * HIDDEN + i]), out = quick_sigmoid(q[3 * HIDDEN + i] + e[3 * HIDDEN + i]);
                C[i] = keep * C[i] + in * cell; H[i] = out * quick_tanh(C[i]);
            }
            memcpy(a->y + ((size_t) t * a->batch + a->from + b) * HIDDEN * 2 + a->back * HIDDEN, H, HIDDEN * sizeof(float));
        }
    }
    free(h); free(g); return 0;
}
// x[steps][batch][128] += proj(both directions of norm(x)); the norm runs over all steps of a batch row
static void rnn(const rnn_weights * w, float * x, int steps, int batch, float * n, float * y, int threads) {
    for (int b = 0; b < batch; ++b) {
        double m = 0, v = 0;
        for (int s = 0; s < steps; ++s) { const float * p = x + ((size_t) s * batch + b) * WIDTH; float a = 0, q = 0; for (int i = 0; i < WIDTH; ++i) { a += p[i]; q += p[i] * p[i]; } m += a; v += q; }
        m /= (double) steps * WIDTH; v = v / ((double) steps * WIDTH) - m * m; const float mean = (float) m, k = 1.f / sqrtf((float) (v > 0 ? v : 0) + EPS);
        for (int s = 0; s < steps; ++s) { const float * restrict p = x + ((size_t) s * batch + b) * WIDTH; float * restrict q = n + ((size_t) s * batch + b) * WIDTH; for (int i = 0; i < WIDTH; ++i) q[i] = (p[i] - mean) * k * w->scale[i] + w->shift[i]; }
    }
    const int parts = threads > 2 && batch > 1 ? threads / 2 : 1; half job[8]; pthread_t id[8]; int jobs = 0;
    for (int d = 0; d < 2; ++d) for (int p = 0; p < parts; ++p) job[jobs++] = (half) { n, y, w, steps, batch, batch * p / parts, batch * (p + 1) / parts, d };
    if (threads < 2) for (int i = 0; i < jobs; ++i) run_half(job + i);
    else { for (int i = 1; i < jobs; ++i) pthread_create(id + i, 0, run_half, job + i); run_half(job); for (int i = 1; i < jobs; ++i) pthread_join(id[i], 0); }
    const size_t rows = (size_t) steps * batch; multiply((int) rows, WIDTH, 2 * HIDDEN, y, 2 * HIDDEN, w->proj, n, WIDTH, 1);
    for (size_t r = 0; r < rows; ++r) { float * restrict p = x + r * WIDTH; const float * restrict q = n + r * WIDTH; for (int i = 0; i < WIDTH; ++i) p[i] += q[i] + w->proj_bias[i]; }
}

static void fft(float * re, float * im, int inverse) {      // 512 points in place
    for (int i = 1, j = 0; i < WIN; ++i) { int b = WIN >> 1; for (; j & b; b >>= 1) j ^= b; j ^= b; if (i < j) { float t = re[i]; re[i] = re[j]; re[j] = t; t = im[i]; im[i] = im[j]; im[j] = t; } }
    for (int l = 2; l <= WIN; l <<= 1) {
        const double a = (inverse ? 2 : -2) * M_PI / l;
        for (int k = 0; k < l / 2; ++k) { const float c = (float) cos(a * k), s = (float) sin(a * k); for (int i = k; i < WIN; i += l) { const int j = i + l / 2; const float x = re[j] * c - im[j] * s, y = re[j] * s + im[j] * c; re[j] = re[i] - x; im[j] = im[i] - y; re[i] += x; im[i] += y; } }
    }
}
// one normalising step over a whole [rows][width] block
static void norm_block(const float * scale, const float * shift, float * x, int rows, int width) {
    double m = 0, v = 0; const size_t n = (size_t) rows * width; for (size_t i = 0; i < n; ++i) { m += x[i]; v += (double) x[i] * x[i]; } m /= n; v = v / n - m * m; const float k = 1.f / sqrtf((float) (v > 0 ? v : 0) + EPS), a = (float) m;
    for (int r = 0; r < rows; ++r) for (int i = 0; i < width; ++i) x[(size_t) r * width + i] = (x[(size_t) r * width + i] - a) * k * scale[i] + shift[i];
}
static void add_bias(float * x, const float * b, int rows, int width, int bend) { for (int r = 0; r < rows; ++r) { float * p = x + (size_t) r * width; if (bend) for (int i = 0; i < width; ++i) p[i] = quick_tanh(p[i] + b[i]); else for (int i = 0; i < width; ++i) p[i] += b[i]; } }

voice_cleaner * voice_cleaner_open(const char * path) {
    FILE * f = fopen(path, "rb"); if (!f) return 0; char head[8]; int32_t n = 0; voice_cleaner * c = calloc(1, sizeof *c); if (fread(head, 1, 8, f) != 8 || memcmp(head, "CLEANER1", 8) || fread(&n, 4, 1, f) != 1 || fread(c->width, 4, BANDS, f) != BANDS) goto bad;
    c->data = malloc((size_t) n * 4); if (!c->data || fread(c->data, 4, n, f) != (size_t) n) goto bad; fclose(f); const float * p = c->data;
#define TAKE(x, k) x = p; p += (k)
    for (int i = 0; i < BANDS; ++i) { const int w = 2 * c->width[i]; TAKE(c->in[i].scale, w); TAKE(c->in[i].shift, w); TAKE(c->in[i].w, w * WIDTH); TAKE(c->in[i].b, WIDTH); }
    TAKE(c->owner_w, OWNER * WIDTH); TAKE(c->owner_b, WIDTH);
    for (int l = 0; l < LAYERS; ++l) for (int k = 0; k < 2; ++k) { rnn_weights * r = k ? c->across + l : c->time + l; TAKE(r->scale, WIDTH); TAKE(r->shift, WIDTH); for (int d = 0; d < 2; ++d) { TAKE(r->in[d], WIDTH * 4 * HIDDEN); TAKE(r->rec[d], HIDDEN * 4 * HIDDEN); TAKE(r->bias[d], 4 * HIDDEN); } TAKE(r->proj, 2 * HIDDEN * WIDTH); TAKE(r->proj_bias, WIDTH); }
    for (int i = 0; i < BANDS; ++i) { band_out * o = c->out + i; const int w = 4 * c->width[i]; TAKE(o->scale, WIDTH); TAKE(o->shift, WIDTH); TAKE(o->w1, WIDTH * MASK); TAKE(o->b1, MASK); TAKE(o->w2, MASK * MASK); TAKE(o->b2, MASK); TAKE(o->w3, MASK * w); TAKE(o->b3, w); }
    if (p != c->data + n) { voice_cleaner_close(c); return 0; } return c;
bad: fclose(f); voice_cleaner_close(c); return 0;
}
void voice_cleaner_close(voice_cleaner * c) { if (c) { free(c->data); free(c); } }

int voice_cleaner_run(const voice_cleaner * c, const float * sound, int n, const float * owner, float * out, int threads) {
    if (!c || n <= WIN / 2) return 1; const int T = n / HOP + 1, half_win = WIN / 2; const size_t cells = (size_t) T * BANDS;
    float *win = malloc(WIN * 4), *re = malloc((size_t) T * BINS * 4), *im = malloc((size_t) T * BINS * 4), *x = malloc(cells * WIDTH * 4), *z = malloc(cells * WIDTH * 4), *y = malloc(cells * 2 * HIDDEN * 4), *a = malloc((size_t) T * MASK * 4), *b = malloc((size_t) T * MASK * 4), *sum = calloc(n + WIN, 4), *weight = calloc(n + WIN, 4), top = 1e-6f;
    for (int i = 0; i < WIN; ++i) win[i] = .5f - .5f * (float) cos(2 * M_PI * i / WIN); for (int i = 0; i < n; ++i) if (fabsf(sound[i]) > top) top = fabsf(sound[i]);
    for (int t = 0; t < T; ++t) { float r[WIN], m[WIN] = { 0 }; for (int i = 0; i < WIN; ++i) { int k = t * HOP + i - half_win; if (k < 0) k = -k; if (k >= n) k = 2 * (n - 1) - k; r[i] = sound[k] / top * win[i]; } fft(r, m, 0); memcpy(re + (size_t) t * BINS, r, BINS * 4); memcpy(im + (size_t) t * BINS, m, BINS * 4); }
    float who[WIDTH]; multiply(1, WIDTH, OWNER, owner, OWNER, c->owner_w, who, WIDTH, 1); for (int i = 0; i < WIDTH; ++i) who[i] += c->owner_b[i];
    // x is [T][band][128]: each band's own pitches, brought to 128 numbers and coloured by the owner's voice
    for (int k = 0, at = 0; k < BANDS; at += c->width[k++]) { const int w = c->width[k]; for (int t = 0; t < T; ++t) for (int i = 0; i < w; ++i) { a[(size_t) t * 2 * w + i] = re[(size_t) t * BINS + at + i]; a[(size_t) t * 2 * w + w + i] = im[(size_t) t * BINS + at + i]; } norm_block(c->in[k].scale, c->in[k].shift, a, T, 2 * w); multiply(T, WIDTH, 2 * w, a, 2 * w, c->in[k].w, b, WIDTH, 1); for (int t = 0; t < T; ++t) for (int i = 0; i < WIDTH; ++i) x[((size_t) t * BANDS + k) * WIDTH + i] = (b[(size_t) t * WIDTH + i] + c->in[k].b[i]) * who[i]; }
    float * u = malloc(cells * WIDTH * 4);
    for (int l = 0; l < LAYERS; ++l) {
        rnn(c->time + l, x, T, BANDS, z, y, threads);
        for (int t = 0; t < T; ++t) for (int k = 0; k < BANDS; ++k) memcpy(u + ((size_t) k * T + t) * WIDTH, x + ((size_t) t * BANDS + k) * WIDTH, WIDTH * 4);
        rnn(c->across + l, u, BANDS, T, z, y, threads);
        for (int t = 0; t < T; ++t) for (int k = 0; k < BANDS; ++k) memcpy(x + ((size_t) t * BANDS + k) * WIDTH, u + ((size_t) k * T + t) * WIDTH, WIDTH * 4);
    }
    for (int k = 0, at = 0; k < BANDS; at += c->width[k++]) {
        const band_out * o = c->out + k; const int w = c->width[k]; float * e = z; memcpy(e, u + (size_t) k * T * WIDTH, (size_t) T * WIDTH * 4);
        norm_block(o->scale, o->shift, e, T, WIDTH); multiply(T, MASK, WIDTH, e, WIDTH, o->w1, a, MASK, 1); add_bias(a, o->b1, T, MASK, 1); multiply(T, MASK, MASK, a, MASK, o->w2, b, MASK, 1); add_bias(b, o->b2, T, MASK, 1); multiply(T, 4 * w, MASK, b, MASK, o->w3, a, 4 * w, 1); add_bias(a, o->b3, T, 4 * w, 0);
        for (int t = 0; t < T; ++t) for (int i = 0; i < w; ++i) { const float * q = a + (size_t) t * 4 * w; const float mr = q[i] * quick_sigmoid(q[2 * w + i]), mi = q[w + i] * quick_sigmoid(q[3 * w + i]); float * r = re + (size_t) t * BINS + at + i, * m = im + (size_t) t * BINS + at + i; const float p = *r * mr - *m * mi, s = *r * mi + *m * mr; *r = p; *m = s; }
    }
    for (int t = 0; t < T; ++t) { float r[WIN], m[WIN]; memcpy(r, re + (size_t) t * BINS, BINS * 4); memcpy(m, im + (size_t) t * BINS, BINS * 4); m[0] = m[WIN / 2] = 0; for (int i = 1; i < WIN / 2; ++i) { r[WIN - i] = r[i]; m[WIN - i] = -m[i]; } fft(r, m, 1); for (int i = 0; i < WIN; ++i) if (t * HOP + i < n + WIN) { sum[t * HOP + i] += r[i] / WIN * win[i]; weight[t * HOP + i] += win[i] * win[i]; } }
    for (int i = 0; i < n; ++i) out[i] = sum[i + half_win] / (weight[i + half_win] > 1e-11f ? weight[i + half_win] : 1.f) * top;
    free(win); free(re); free(im); free(x); free(z); free(y); free(a); free(b); free(sum); free(weight); free(u); return 0;
}
