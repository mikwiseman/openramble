#include "voice_cleaner.h"
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifndef M_PI   // strict C11 leaves it out of math.h
#define M_PI 3.14159265358979323846
#endif
#ifdef __APPLE__
#include <Accelerate/Accelerate.h>
#endif

enum { BANDS = 32, WIDTH = 128, HIDDEN = 256, LAYERS = 6, WIN = 512, HOP = 128, BINS = WIN / 2 + 1, OWNER = 192, MASK = 512 };
static const float EPS = 1.1920929e-07f;

typedef struct { const float *scale, *shift, *in[2], *rec[2], *bias[2], *proj, *proj_bias; } rnn_weights;      // in: 128 x 1024, rec: 256 x 1024, proj: 512 x 128
typedef struct { const float *scale, *shift, *w, *b; } band_in;
typedef struct { const float *scale, *shift, *w1, *b1, *w2, *b2, *w3, *b3; } band_out;
enum { MEL = 80, FRAME = 400, WIDE = 512, PARTS = 8, NARROW = WIDE / PARTS, SQUEEZE = 128, TALL = 3 * WIDE, SAMPLE = 160000 };
typedef struct { const float *w, *b, *scale, *shift; } step;                 // a layer over time, then scale and shift
typedef struct { step in, part[PARTS - 1], out; const float *w1, *b1, *w2, *b2; } voice_block;
typedef struct { const float *window, *mel, *w1, *b1, *w2, *b2, *scale, *shift, *last_w, *last_b; step first, all; voice_block block[3]; } voice_net;
struct voice_cleaner { float * data; int width[BANDS]; band_in in[BANDS]; band_out out[BANDS]; const float *owner_w, *owner_b; rnn_weights time[LAYERS], across[LAYERS]; voice_net voice; };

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

// The file: "CLEANER1" and 32-bit numbers, or "CLEANER8", where every block of 4,096 numbers or more is stored in 8 bits, 32 of them after one 32-bit scale.
typedef struct { const uint8_t * at, * end; float * to; size_t left; int small, bad; } reader;
static const float * take(reader * r, size_t k) {
    const int packed = r->small && k >= 4096; const size_t groups = (k + 31) / 32, bytes = packed ? groups * 4 + k : k * 4;
    if (r->bad || k > r->left || (size_t) (r->end - r->at) < bytes) { r->bad = 1; return 0; }
    float * x = r->to; r->to += k; r->left -= k;
    if (!packed) memcpy(x, r->at, bytes);
    else { const uint8_t * p = r->at; for (size_t i = 0; i < k; i += 32) { float scale; memcpy(&scale, p, 4); p += 4; for (size_t j = i; j < i + 32 && j < k; ++j) x[j] = scale * (int8_t) *p++; } }
    r->at += bytes; return x;
}
static step take_step(reader * r, size_t from, size_t to, int norm) { step s; s.w = take(r, from * to); s.b = take(r, to); s.scale = norm ? take(r, to) : 0; s.shift = norm ? take(r, to) : 0; return s; }

voice_cleaner * voice_cleaner_open(const char * path) {
    FILE * f = fopen(path, "rb"); if (!f) return 0;
    voice_cleaner * c = calloc(1, sizeof *c); char head[8]; int32_t n = 0; uint8_t * file = 0; long size = 0; reader r = { 0 };
    int good = c && fread(head, 1, 8, f) == 8 && (!memcmp(head, "CLEANER1", 8) || !memcmp(head, "CLEANER8", 8)) && fread(&n, 4, 1, f) == 1 && n > 0 && fread(c->width, 4, BANDS, f) == BANDS;
    if (good) { const long at = ftell(f); fseek(f, 0, SEEK_END); size = ftell(f) - at; fseek(f, at, SEEK_SET); good = size >= n; }
    if (good) { file = malloc((size_t) size); c->data = malloc((size_t) n * 4); good = file && c->data && fread(file, 1, (size_t) size, f) == (size_t) size; }
    fclose(f); int bins = 0; for (int i = 0; good && i < BANDS; ++i) { good = c->width[i] > 0 && c->width[i] <= BINS; bins += c->width[i]; }
    if (good && bins == BINS) {
        r = (reader) { file, file + size, c->data, (size_t) n, head[7] == '8', 0 };
        for (int i = 0; i < BANDS; ++i) { band_in * b = c->in + i; const size_t w = 2 * (size_t) c->width[i]; b->scale = take(&r, w); b->shift = take(&r, w); b->w = take(&r, w * WIDTH); b->b = take(&r, WIDTH); }
        c->owner_w = take(&r, OWNER * WIDTH); c->owner_b = take(&r, WIDTH);
        for (int l = 0; l < LAYERS; ++l) for (int k = 0; k < 2; ++k) { rnn_weights * w = k ? c->across + l : c->time + l; w->scale = take(&r, WIDTH); w->shift = take(&r, WIDTH); for (int d = 0; d < 2; ++d) { w->in[d] = take(&r, WIDTH * 4 * HIDDEN); w->rec[d] = take(&r, HIDDEN * 4 * HIDDEN); w->bias[d] = take(&r, 4 * HIDDEN); } w->proj = take(&r, 2 * HIDDEN * WIDTH); w->proj_bias = take(&r, WIDTH); }
        for (int i = 0; i < BANDS; ++i) { band_out * o = c->out + i; const size_t w = 4 * (size_t) c->width[i]; o->scale = take(&r, WIDTH); o->shift = take(&r, WIDTH); o->w1 = take(&r, WIDTH * MASK); o->b1 = take(&r, MASK); o->w2 = take(&r, MASK * MASK); o->b2 = take(&r, MASK); o->w3 = take(&r, MASK * w); o->b3 = take(&r, w); }
        if (r.left) {      // the part that learns a voice may be missing
            voice_net * v = &c->voice; v->window = take(&r, FRAME); v->mel = take(&r, BINS * MEL); v->first = take_step(&r, 5 * MEL, WIDE, 1);
            for (int i = 0; i < 3; ++i) { voice_block * k = v->block + i; k->in = take_step(&r, WIDE, WIDE, 1); for (int j = 0; j < PARTS - 1; ++j) k->part[j] = take_step(&r, 3 * NARROW, NARROW, 1); k->out = take_step(&r, WIDE, WIDE, 1); k->w1 = take(&r, WIDE * SQUEEZE); k->b1 = take(&r, SQUEEZE); k->w2 = take(&r, SQUEEZE * WIDE); k->b2 = take(&r, WIDE); }
            v->all = take_step(&r, TALL, TALL, 0); v->w1 = take(&r, 3 * TALL * SQUEEZE); v->b1 = take(&r, SQUEEZE); v->w2 = take(&r, SQUEEZE * TALL); v->b2 = take(&r, TALL); v->scale = take(&r, 2 * TALL); v->shift = take(&r, 2 * TALL); v->last_w = take(&r, 2 * TALL * OWNER); v->last_b = take(&r, OWNER);
        }
        good = !r.bad && !r.left && r.at == r.end;
    } else good = 0;
    free(file); if (!good) { voice_cleaner_close(c); return 0; } return c;
}
void voice_cleaner_close(voice_cleaner * c) { if (c) { free(c->data); free(c); } }

// Learning a voice (ECAPA-TDNN): [T][from] -> [T][to] with `reach` steps `apart` frames from each other, silence outside.
static void over_time(const step * k, const float * x, int T, int from, int stride, int to, int reach, int apart, float * y, int y_stride, float * room) {
    const int wide = reach * from;
    for (int t = 0; t < T; ++t) for (int r = 0; r < reach; ++r) { const int s = t + (r - reach / 2) * apart; float * q = room + (size_t) t * wide + r * from; if (s < 0 || s >= T) memset(q, 0, from * sizeof(float)); else memcpy(q, x + (size_t) s * stride, from * sizeof(float)); }
    multiply(T, to, wide, room, wide, k->w, y, y_stride, 1);
    for (int t = 0; t < T; ++t) { float * q = y + (size_t) t * y_stride; for (int i = 0; i < to; ++i) { const float v = q[i] + k->b[i], p = v > 0 ? v : 0; q[i] = k->scale ? p * k->scale[i] + k->shift[i] : p; } }
}
int voice_cleaner_owner(const voice_cleaner * c, const float * sample, int n, float * owner) {
    if (!c || !c->voice.mel || n < 8000) return 1; if (n > SAMPLE) n = SAMPLE; const voice_net * v = &c->voice; const int T = (n - FRAME) / 160 + 1;
    float *x = malloc((size_t) T * WIDE * 4), *y = malloc((size_t) T * WIDE * 4), *z = malloc((size_t) T * WIDE * 4), *all = malloc((size_t) T * TALL * 4), *tall = malloc((size_t) T * TALL * 4), *weight = malloc((size_t) T * TALL * 4), *room = malloc((size_t) T * 3 * TALL * 4), *mel = malloc((size_t) T * MEL * 4), *narrow = malloc((size_t) T * SQUEEZE * 4);
    float mean[MEL] = { 0 };
    for (int t = 0; t < T; ++t) {
        float r[WIN] = { 0 }, m[WIN] = { 0 }, level = 0; const float * s = sample + (size_t) t * 160; for (int i = 0; i < FRAME; ++i) level += s[i]; level /= FRAME;
        for (int i = 0; i < FRAME; ++i) r[i] = ((s[i] - level) - .97f * (s[i ? i - 1 : 0] - level)) * v->window[i];
        fft(r, m, 0); float power[BINS]; for (int i = 0; i < BINS; ++i) power[i] = r[i] * r[i] + m[i] * m[i];
        float * q = mel + (size_t) t * MEL; multiply(1, MEL, BINS, power, BINS, v->mel, q, MEL, 1); for (int i = 0; i < MEL; ++i) { q[i] = logf(q[i] > EPS ? q[i] : EPS); mean[i] += q[i] / T; }
    }
    for (int t = 0; t < T; ++t) for (int i = 0; i < MEL; ++i) mel[(size_t) t * MEL + i] -= mean[i];
    over_time(&v->first, mel, T, MEL, MEL, WIDE, 5, 1, x, WIDE, room);
    for (int l = 0; l < 3; ++l) {
        const voice_block * k = v->block + l; over_time(&k->in, x, T, WIDE, WIDE, WIDE, 1, 1, y, WIDE, room);
        for (int j = 0; j < PARTS - 1; ++j) {      // each part hears the one before it
            float * a = y + j * NARROW; if (j) for (int t = 0; t < T; ++t) for (int i = 0; i < NARROW; ++i) a[(size_t) t * WIDE + i] += z[(size_t) t * WIDE + (j - 1) * NARROW + i];
            over_time(k->part + j, a, T, NARROW, WIDE, NARROW, 3, l + 2, z + j * NARROW, WIDE, room);
        }
        for (int t = 0; t < T; ++t) memcpy(z + (size_t) t * WIDE + (PARTS - 1) * NARROW, y + (size_t) t * WIDE + (PARTS - 1) * NARROW, NARROW * 4);
        over_time(&k->out, z, T, WIDE, WIDE, WIDE, 1, 1, y, WIDE, room);
        float sum[WIDE] = { 0 }, few[SQUEEZE], gate[WIDE]; for (int t = 0; t < T; ++t) for (int i = 0; i < WIDE; ++i) sum[i] += y[(size_t) t * WIDE + i] / T;
        multiply(1, SQUEEZE, WIDE, sum, WIDE, k->w1, few, SQUEEZE, 1); for (int i = 0; i < SQUEEZE; ++i) { few[i] += k->b1[i]; if (few[i] < 0) few[i] = 0; }
        multiply(1, WIDE, SQUEEZE, few, SQUEEZE, k->w2, gate, WIDE, 1); for (int i = 0; i < WIDE; ++i) gate[i] = quick_sigmoid(gate[i] + k->b2[i]);
        for (int t = 0; t < T; ++t) for (int i = 0; i < WIDE; ++i) { x[(size_t) t * WIDE + i] += y[(size_t) t * WIDE + i] * gate[i]; all[(size_t) t * TALL + l * WIDE + i] = x[(size_t) t * WIDE + i]; }
    }
    over_time(&v->all, all, T, TALL, TALL, TALL, 1, 1, tall, TALL, room);
    double * sum = calloc(TALL * 2, sizeof(double)), * squares = sum + TALL; for (int t = 0; t < T; ++t) for (int i = 0; i < TALL; ++i) { const double q = tall[(size_t) t * TALL + i]; sum[i] += q; squares[i] += q * q; }
    for (int t = 0; t < T; ++t) { float * q = room + (size_t) t * 3 * TALL; memcpy(q, tall + (size_t) t * TALL, TALL * 4); for (int i = 0; i < TALL; ++i) { q[TALL + i] = (float) (sum[i] / T); q[2 * TALL + i] = (float) sqrt((squares[i] - sum[i] * sum[i] / T) / (T - 1) + 1e-7); } }
    multiply(T, SQUEEZE, 3 * TALL, room, 3 * TALL, v->w1, narrow, SQUEEZE, 1); add_bias(narrow, v->b1, T, SQUEEZE, 1); multiply(T, TALL, SQUEEZE, narrow, SQUEEZE, v->w2, weight, TALL, 1); add_bias(weight, v->b2, T, TALL, 0);
    float * both = room; for (int i = 0; i < TALL; ++i) {      // the frames that say most about the voice count most
        float top = -1e30f; for (int t = 0; t < T; ++t) if (weight[(size_t) t * TALL + i] > top) top = weight[(size_t) t * TALL + i];
        double total = 0, m = 0, q = 0; for (int t = 0; t < T; ++t) { const double w = exp((double) weight[(size_t) t * TALL + i] - top), a = tall[(size_t) t * TALL + i]; total += w; m += w * a; q += w * a * a; } m /= total; q = q / total - m * m;
        both[i] = (float) m; both[TALL + i] = (float) sqrt(q > 1e-7 ? q : 1e-7);
    }
    for (int i = 0; i < 2 * TALL; ++i) both[i] = both[i] * v->scale[i] + v->shift[i];
    multiply(1, OWNER, 2 * TALL, both, 2 * TALL, v->last_w, owner, OWNER, 1); for (int i = 0; i < OWNER; ++i) owner[i] += v->last_b[i];
    free(x); free(y); free(z); free(all); free(tall); free(weight); free(room); free(mel); free(narrow); free(sum); return 0;
}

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
