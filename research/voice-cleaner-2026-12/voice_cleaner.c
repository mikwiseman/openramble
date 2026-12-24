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

// What a normalising step has seen so far, and where a forward direction stopped, kept from piece to piece.
typedef struct { double count, sum, squares; } running;
typedef struct { float h[BANDS][HIDDEN], c[BANDS][HIDDEN]; } stopped;
static void scale_of(running * seen, double sum, double squares, double count, double kept_sum, double kept_squares, double kept_count, float * mean, float * k) {
    const double n = seen->count + count, m = (seen->sum + sum) / n, v = (seen->squares + squares) / n - m * m;
    *mean = (float) m; *k = 1.f / sqrtf((float) (v > 0 ? v : 0) + EPS);
    seen->count += kept_count; seen->sum += kept_sum; seen->squares += kept_squares;
}

// One direction of one layer: x[steps][batch][128] -> y[steps][batch][256], batch rows from .. to.
// The forward one goes on from `state` and leaves it as it is after `keep` steps.
typedef struct { const float * x; float * y; const rnn_weights * w; int steps, batch, from, to, back, keep; stopped * state; } half;
static void * run_half(void * arg) {
    const half * a = arg; const int B = a->to - a->from, G = 4 * HIDDEN; const size_t size = (size_t) B * HIDDEN * sizeof(float); stopped * state = a->back ? 0 : a->state;
    float * h = calloc((size_t) B * HIDDEN * 2, sizeof(float)), * c = h + (size_t) B * HIDDEN, * g = malloc((size_t) B * G * sizeof(float));
    if (state) { memcpy(h, state->h[a->from], size); memcpy(c, state->c[a->from], size); }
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
        if (state && s == a->keep - 1) { memcpy(state->h[a->from], h, size); memcpy(state->c[a->from], c, size); }
    }
    free(h); free(g); return 0;
}
// x[steps][batch][128] += proj(both directions of norm(x)); the norm runs over all steps of a batch row, and over those seen before
static void rnn(const rnn_weights * w, float * x, int steps, int batch, float * n, float * y, int threads, int keep, running * seen, stopped * state) {
    for (int b = 0; b < batch; ++b) {
        double m = 0, v = 0, km = 0, kv = 0; running none = { 0 }; float mean, k;
        for (int s = 0; s < steps; ++s) { if (s == keep) { km = m; kv = v; } const float * p = x + ((size_t) s * batch + b) * WIDTH; float a = 0, q = 0; for (int i = 0; i < WIDTH; ++i) { a += p[i]; q += p[i] * p[i]; } m += a; v += q; }
        if (keep >= steps) { km = m; kv = v; }
        scale_of(seen ? seen + b : &none, m, v, (double) steps * WIDTH, km, kv, (double) keep * WIDTH, &mean, &k);
        for (int s = 0; s < steps; ++s) { const float * restrict p = x + ((size_t) s * batch + b) * WIDTH; float * restrict q = n + ((size_t) s * batch + b) * WIDTH; for (int i = 0; i < WIDTH; ++i) q[i] = (p[i] - mean) * k * w->scale[i] + w->shift[i]; }
    }
    const int parts = threads > 2 && batch > 1 ? threads / 2 : 1; half job[8]; pthread_t id[8]; int jobs = 0;
    for (int d = 0; d < 2; ++d) for (int p = 0; p < parts; ++p) job[jobs++] = (half) { n, y, w, steps, batch, batch * p / parts, batch * (p + 1) / parts, d, keep, state };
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
// one normalising step over a [rows][width] block, of which the first `keep` rows are final
static void norm_block(const float * scale, const float * shift, float * x, int rows, int width, int keep, running * seen) {
    double m = 0, v = 0, km = 0, kv = 0; const size_t n = (size_t) rows * width, kept = (size_t) keep * width; for (size_t i = 0; i < n; ++i) { if (i == kept) { km = m; kv = v; } m += x[i]; v += (double) x[i] * x[i]; } if (kept >= n) { km = m; kv = v; }
    float a, k; scale_of(seen, m, v, (double) n, km, kv, (double) kept, &a, &k);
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

struct voice_cleaner_take {
    const voice_cleaner * c; float who[WIDTH], win[WIN], top; int threads, piece, after;      // piece and after in frames of 8 ms; piece 0: everything at the end
    float * sound, * re, * im; int n, room, frames, frame_room, done;                       // frames: how many have their pitches, done: how many are clean
    running in[BANDS], time[LAYERS][BANDS], out[BANDS]; stopped state[LAYERS];
};
voice_cleaner_take * voice_cleaner_begin(const voice_cleaner * c, const float * owner, float piece, float after, int threads) {
    if (!c) return 0; voice_cleaner_take * t = calloc(1, sizeof *t); if (!t) return 0; t->c = c; t->threads = threads; t->piece = (int) (piece * 16000 / HOP); t->after = (int) (after * 16000 / HOP);
    for (int i = 0; i < WIN; ++i) t->win[i] = .5f - .5f * (float) cos(2 * M_PI * i / WIN);
    multiply(1, WIDTH, OWNER, owner, OWNER, c->owner_w, t->who, WIDTH, 1); for (int i = 0; i < WIDTH; ++i) t->who[i] += c->owner_b[i]; return t;
}
void voice_cleaner_forget(voice_cleaner_take * t) { if (t) { free(t->sound); free(t->re); free(t->im); free(t); } }

static int listen(voice_cleaner_take * t, int until) {      // pitches of the frames up to `until`
    if (until > t->frame_room) { const int room = until * 2; float * re = realloc(t->re, (size_t) room * BINS * 4), * im; if (!re) return 1; t->re = re; im = realloc(t->im, (size_t) room * BINS * 4); if (!im) return 1; t->im = im; t->frame_room = room; }
    if (!t->top) { t->top = 1e-6f; for (int i = 0; i < t->n; ++i) if (fabsf(t->sound[i]) > t->top) t->top = fabsf(t->sound[i]); }      // the first piece sets the loudness for the whole take
    for (; t->frames < until; ++t->frames) { float r[WIN], m[WIN] = { 0 }; for (int i = 0; i < WIN; ++i) { int k = t->frames * HOP + i - WIN / 2; if (k < 0) k = -k; if (k >= t->n) k = 2 * (t->n - 1) - k; r[i] = t->sound[k] / t->top * t->win[i]; } fft(r, m, 0); memcpy(t->re + (size_t) t->frames * BINS, r, BINS * 4); memcpy(t->im + (size_t) t->frames * BINS, m, BINS * 4); }
    return 0;
}
static int clean(voice_cleaner_take * t, int keep, int T) {      // T frames after the clean ones, of which `keep` become clean
    const voice_cleaner * c = t->c; const size_t cells = (size_t) T * BANDS; float * re = t->re + (size_t) t->done * BINS, * im = t->im + (size_t) t->done * BINS;
    float *x = malloc(cells * WIDTH * 4), *z = malloc(cells * WIDTH * 4), *u = malloc(cells * WIDTH * 4), *y = malloc(cells * 2 * HIDDEN * 4), *a = malloc((size_t) T * MASK * 4), *b = malloc((size_t) T * MASK * 4); const int bad = !x || !z || !u || !y || !a || !b;
    // x is [T][band][128]: each band's own pitches, brought to 128 numbers and coloured by the owner's voice
    for (int k = 0, at = 0; !bad && k < BANDS; at += c->width[k++]) { const int w = c->width[k]; for (int s = 0; s < T; ++s) for (int i = 0; i < w; ++i) { a[(size_t) s * 2 * w + i] = re[(size_t) s * BINS + at + i]; a[(size_t) s * 2 * w + w + i] = im[(size_t) s * BINS + at + i]; } norm_block(c->in[k].scale, c->in[k].shift, a, T, 2 * w, keep, t->in + k); multiply(T, WIDTH, 2 * w, a, 2 * w, c->in[k].w, b, WIDTH, 1); for (int s = 0; s < T; ++s) for (int i = 0; i < WIDTH; ++i) x[((size_t) s * BANDS + k) * WIDTH + i] = (b[(size_t) s * WIDTH + i] + c->in[k].b[i]) * t->who[i]; }
    for (int l = 0; !bad && l < LAYERS; ++l) {
        rnn(c->time + l, x, T, BANDS, z, y, t->threads, keep, t->time[l], t->state + l);
        for (int s = 0; s < T; ++s) for (int k = 0; k < BANDS; ++k) memcpy(u + ((size_t) k * T + s) * WIDTH, x + ((size_t) s * BANDS + k) * WIDTH, WIDTH * 4);
        rnn(c->across + l, u, BANDS, T, z, y, t->threads, BANDS, 0, 0);
        for (int s = 0; s < T; ++s) for (int k = 0; k < BANDS; ++k) memcpy(x + ((size_t) s * BANDS + k) * WIDTH, u + ((size_t) k * T + s) * WIDTH, WIDTH * 4);
    }
    for (int k = 0, at = 0; !bad && k < BANDS; at += c->width[k++]) {
        const band_out * o = c->out + k; const int w = c->width[k]; float * e = z; memcpy(e, u + (size_t) k * T * WIDTH, (size_t) T * WIDTH * 4);
        norm_block(o->scale, o->shift, e, T, WIDTH, keep, t->out + k); multiply(keep, MASK, WIDTH, e, WIDTH, o->w1, a, MASK, 1); add_bias(a, o->b1, keep, MASK, 1); multiply(keep, MASK, MASK, a, MASK, o->w2, b, MASK, 1); add_bias(b, o->b2, keep, MASK, 1); multiply(keep, 4 * w, MASK, b, MASK, o->w3, a, 4 * w, 1); add_bias(a, o->b3, keep, 4 * w, 0);
        for (int s = 0; s < keep; ++s) for (int i = 0; i < w; ++i) { const float * q = a + (size_t) s * 4 * w; const float mr = q[i] * quick_sigmoid(q[2 * w + i]), mi = q[w + i] * quick_sigmoid(q[3 * w + i]); float * r = re + (size_t) s * BINS + at + i, * m = im + (size_t) s * BINS + at + i; const float p = *r * mr - *m * mi, v = *r * mi + *m * mr; *r = p; *m = v; }
    }
    free(x); free(z); free(u); free(y); free(a); free(b); if (!bad) t->done += keep; return bad;
}
int voice_cleaner_hear(voice_cleaner_take * t, const float * sound, int n) {
    if (t->n + n > t->room) { const int room = (t->n + n) * 2; float * more = realloc(t->sound, (size_t) room * 4); if (!more) return 1; t->sound = more; t->room = room; }
    memcpy(t->sound + t->n, sound, (size_t) n * 4); t->n += n;
    while (t->piece > 0) { const int T = t->piece + t->after, until = t->done + T; if ((until - 1) * HOP + WIN / 2 > t->n - 1) break; if (listen(t, until) || clean(t, t->piece, T)) return 1; }
    return 0;
}
int voice_cleaner_finish(voice_cleaner_take * t, float * out) {
    const int n = t->n, T = n / HOP + 1; float * sum = 0, * weight = 0; int bad = n <= WIN / 2 || listen(t, T) || (T > t->done && clean(t, T - t->done, T - t->done));
    if (!bad) { sum = calloc(n + WIN, 4); weight = calloc(n + WIN, 4); bad = !sum || !weight; }
    for (int s = 0; !bad && s < T; ++s) { float r[WIN], m[WIN]; memcpy(r, t->re + (size_t) s * BINS, BINS * 4); memcpy(m, t->im + (size_t) s * BINS, BINS * 4); m[0] = m[WIN / 2] = 0; for (int i = 1; i < WIN / 2; ++i) { r[WIN - i] = r[i]; m[WIN - i] = -m[i]; } fft(r, m, 1); for (int i = 0; i < WIN; ++i) if (s * HOP + i < n + WIN) { sum[s * HOP + i] += r[i] / WIN * t->win[i]; weight[s * HOP + i] += t->win[i] * t->win[i]; } }
    for (int i = 0; !bad && i < n; ++i) out[i] = sum[i + WIN / 2] / (weight[i + WIN / 2] > 1e-11f ? weight[i + WIN / 2] : 1.f) * t->top;
    free(sum); free(weight); return bad;
}
int voice_cleaner_run(const voice_cleaner * c, const float * sound, int n, const float * owner, float * out, int threads) {
    voice_cleaner_take * t = voice_cleaner_begin(c, owner, 0, 0, threads); const int bad = !t || voice_cleaner_hear(t, sound, n) || voice_cleaner_finish(t, out); voice_cleaner_forget(t); return bad;
}
