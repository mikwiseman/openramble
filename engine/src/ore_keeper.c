// ore_keeper.c - see ore_keeper.h. All mutable storage belongs to one open instance.
#include "ore_keeper.h"
#include <complex.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef ORE_KEEPER_STEP
#define ORE_KEEPER_STEP 144
#endif
// Limit the spectrum cache by frame count. Set to 0 for minimum memory.
#ifndef ORE_KEEPER_CACHE
#define ORE_KEEPER_CACHE 2048
#endif
_Static_assert(ORE_KEEPER_CACHE >= 0, "negative cache size");
_Static_assert(ORE_KEEPER_STEP >= 64, "need room for the longest shift");
_Static_assert(sizeof(float) == 4, "keeper1 needs binary32");

enum { N = 512, F = 257, H = 160, WIN = 400, B = 64, MAX_W = 512, MAX_E = 24,
       BLOCKS = 18, DELAY = 189, STEP = ORE_KEEPER_STEP, RING = STEP + DELAY,
       WORK = (STEP + 32) * MAX_W + STEP * B * MAX_E + 3 * DELAY * MAX_W };
#define PI 3.14159265358979323846
typedef double complex z64;
typedef struct { float r, i; } pair;
typedef struct { z64 a[3][3]; } matrix;
typedef struct {
    float *weight, *bias, *scale;
    int8_t *q;
    int in, out;
} layer;
typedef struct { layer norm, lin, out; } block;

struct ore_keeper {
    int w, each, blocks, limit;
    size_t bytes;
    float *mean, *scale, *pitch;
    layer one, two, input, post, mask, direct, kind;
    block b[BLOCKS];
    float win[WIN], periodic[N];
    int rev[N], band[F];
    double wr[N], wi[N];
    matrix learned[F], speech[F], noise[F];
    z64 aim[F][3];
    pair align[F][3];
    float direct_logit[RING][B];
    float work[WORK];          // also holds per-pitch energies while learning
    // A bounded prefix of the take avoids repeating three forward FFTs
    // for the level, features, covariances and synthesis. No cache for big.
    int cached;
    pair (*spectra)[3][F];
    float *stats;
    const float (*usual)[6];
    float data[];              // weights, usual place, statistics, then cache
};

static int min_i(int a, int b) { return a < b ? a : b; }
static int max_i(int a, int b) { return a > b ? a : b; }
static float power(pair x) { return x.r*x.r + x.i*x.i; }
static z64 as_z(pair x) { return x.r + I*(double)x.i; }

static int valid(const ore_keeper *s, const float *const mic[3], int n) {
    if (!s || n < 0 || n > s->limit) return 0;
    for (int c = 0; c < 3 && n; ++c) {
        if (!mic || !mic[c]) return 0;
        for (int i = 0; i < n; ++i) if (!isfinite(mic[c][i])) return 0;
    }
    return 1;
}

// The wire format is little endian, float32 except for row-scaled int8 matrices.
// Matrix panels in memory run across sixteen output channels. Both
// formats keep the on-disk weight size. Only a hot panel needs expanding.
typedef struct { FILE *file; float *base; size_t off; int bits, bad; } reader;
static void get(reader *r, void *p, size_t n) {
    if (!r->bad && fread(p, 1, n, r->file) != n) r->bad = 1;
}
static float *vector(reader *r, int n) {
    size_t start = r->off;
    r->off += n;
    float *v = r->base + start;
    get(r, v, n*sizeof *v);
    for (int i = 0; i < n && !r->bad; ++i) if (!isfinite(v[i])) r->bad = 1;
    return v;
}
static layer linear(reader *r, int in, int out, int big) {
    layer l = { .in=in, .out=out };
    int quant = big && r->bits == 8;
    if (quant) {
        l.scale = vector(r, out);
        l.q = (int8_t *)(r->base+r->off);
        r->off += in*out/4;
    } else {
        l.weight = r->base+r->off;
        r->off += in*out;
    }
    for (int j = 0; j < out && !r->bad; ++j) {
        float row[B*MAX_E];
        int8_t bytes[B*MAX_E];
        if (quant) get(r, bytes, in);
        else get(r, row, in*sizeof(float));
        for (int k = 0; k < in && !r->bad; ++k) {
            int idx = big ? (j/16*in+k)*16+j%16 : k*out+j;
            if (quant) {
                if (!(l.scale[j] > 0) || !isfinite(bytes[k]*l.scale[j])) r->bad = 1;
                l.q[idx] = bytes[k];
            } else {
                if (!isfinite(row[k])) r->bad = 1;
                l.weight[idx] = row[k];
            }
        }
    }
    l.bias = vector(r, out);
    return l;
}
static layer norm_params(reader *r, int w) {
    layer l = {0};
    l.weight = vector(r, w);
    l.bias = vector(r, w);
    return l;
}
static void read_net(ore_keeper *s, reader *r, int w, int e, int depth) {
    s->mean = vector(r, 10);
    s->scale = vector(r, 10);
    s->pitch = vector(r, B*32);
    s->one = linear(r, 10, 32, 0);
    s->two = linear(r, 96, e, 0);
    s->input = linear(r, B*e, w, 1);
    for (int i = 0; i < depth; ++i) {
        s->b[i].norm = norm_params(r, w);
        s->b[i].lin = linear(r, w, w, 1);
        s->b[i].out = linear(r, w, w, 1);
    }
    s->post = norm_params(r, w);
    s->mask = linear(r, w, B, 1);
    s->direct = linear(r, e, 1, 0);
    s->kind = linear(r, w, 5, 0);
}

static int align_place(ore_keeper *s, const float (*place)[6]);

ore_keeper *ore_keeper_open(const char *file, int limit) {
    uint32_t h[6];
    if (!file || limit < 0) return NULL;
    FILE *f = fopen(file, "rb");
    if (!f) return NULL;
    if (fread(h, 1, sizeof h, f) != sizeof h || (memcmp(h, "OREKEEP1", 8) && memcmp(h, "OREKEEP2", 8)) ||
        !((h[2] == 256 && h[3] == 16 && h[4] == 2) ||
          (h[2] == 512 && h[3] == 24 && h[4] == 3)) || (h[5] != 8 && h[5] != 32)) {
        fclose(f); return NULL;
    }
    if (!limit) limit = 60*16000;
    int w = h[2], e = h[3], depth = 6*h[4];
    reader r = {f, NULL, 0, h[5], 0};
    // The input, block projections and final mask are the large matrices.
    size_t count = 20 + B*32 + 11*32 + 97*e + (B*e+1)*w +
                   depth*(2*w + 2*(w+1)*w) + 2*w + (w+1)*(B+5) + e+1;
    if (r.bits == 8) {
        size_t matrices = B*e*w + depth*2*w*w + B*w;
        count = count - 3*matrices/4 + (2*depth+1)*w+B;
    }
    int has_place = !memcmp(h, "OREKEEP2", 8);
    if (has_place) count += F*6;
    size_t bytes = sizeof(ore_keeper) + (count + 3*(limit/H+1))*sizeof(float);
    int cached = w == 256 ? min_i(limit/H+1, ORE_KEEPER_CACHE) : 0;
    bytes += (size_t)cached*sizeof(pair[3][F]);
    ore_keeper *s = calloc(1, bytes);
    if (!s) { fclose(f); return NULL; }
    s->w = w; s->each = e; s->blocks = depth; s->limit = limit; s->bytes = bytes;
    s->cached = cached;
    s->spectra = (pair (*)[3][F])(s->data+count+3*(limit/H+1));
    r.base = s->data; s->stats = s->data+count;
    read_net(s, &r, w, e, depth);
    if (has_place) s->usual = (const float (*)[6])vector(&r, F*6);
    if (r.off != count || r.bad || fgetc(f) != EOF || ferror(f) ||
        (has_place && align_place(s, s->usual))) {
        free(s); fclose(f); return NULL;
    }
    fclose(f);
    for (int i = 0; i < N; ++i) {
        if (i < WIN) s->win[i] = .5 - .5*cos(2*PI*i/(WIN-1));
        s->periodic[i] = .5 - .5*cos(2*PI*i/N);
        if (i) {
            int h = 1;
            while (2*h <= i) h *= 2;
            s->wr[i] = cos(PI*(i-h)/h);
            s->wi[i] = -sin(PI*(i-h)/h);
        }
        int j = 0;
        for (int b = 0; b < 9; ++b) j = 2*j + ((i >> b) & 1);
        s->rev[i] = j;
        if (i < F) s->band[i] = i < 64 ? i/2 : i < 128 ? 32+(i-64)/4 : min_i(63, 48+(i-128)/8);
    }
    return s;
}
void ore_keeper_close(ore_keeper *s) { free(s); }
size_t ore_keeper_bytes(const ore_keeper *s) { return s ? s->bytes : 0; }
int ore_keeper_has_usual_place(const ore_keeper *s) { return s && s->usual; }
void ore_keeper_reset(ore_keeper *s) { if (s) memset(s->learned, 0, sizeof s->learned); }

// A real 512-point transform is a complex 256-point transform of
// even and odd samples, followed by one butterfly with the mirror bin.
enum { HALF = N/2 };
static void fft(const ore_keeper *s, double *restrict r, double *restrict u) {
    for (int h = 1; h < HALF; h *= 2) {
        const double *wr = s->wr+h, *wi = s->wi+h;
        for (int i = 0; i < HALF; i += 2*h) for (int k = 0; k < h; ++k) {
            int p = i+k, q = p+h;
            double re = r[q]*wr[k]-u[q]*wi[k], im = r[q]*wi[k]+u[q]*wr[k];
            r[q] = r[p]-re; u[q] = u[p]-im;
            r[p] += re; u[p] += im;
        }
    }
}
static void analysis(const ore_keeper *s, const float *const mic[3], int n, int t,
                     int channels, int lesson, pair x[3][F]) {
    int len = lesson ? N : WIN;
    long long start = (long long)t*(lesson ? 128 : H) - len/2;
    const float *win = lesson ? s->periodic : s->win;
    double gain = lesson ? .5/256 : .5;
    for (int c = 0; c < channels; ++c) {
        double r[HALF], u[HALF];
        float a[N] = {0};
        int lo = start < 0 ? (int)-start : 0, hi = n-start < len ? (int)(n-start) : len;
        for (int j = lo; j < hi; ++j) a[j] = mic[c][start+j]*win[j];
        for (int j = 0; j < HALF; ++j) {
            int p = s->rev[j];
            r[j] = a[p]; u[j] = a[p+1];
        }
        fft(s, r, u);
        for (int k = 0; k <= HALF/2; ++k) {
            int j = (HALF-k)%HALF;
            double ar = r[k]+r[j], ai = u[k]-u[j], br = u[k]+u[j], bi = r[j]-r[k];
            double re = br*s->wr[HALF+k]-bi*s->wi[HALF+k];
            double im = br*s->wi[HALF+k]+bi*s->wr[HALF+k];
            x[c][k] = (pair){(ar+re)*gain, (ai+im)*gain};
            x[c][HALF-k] = (pair){(ar-re)*gain, (im-ai)*gain};
        }
    }
}
// Order statistics in place. libc qsort can allocate internally.
static float select_k(float *a, int n, int k) {
    int i = 0, j = n-1;
    while (i < j) {
        int l = i, r = j;
        float pivot = a[(i+j)/2];
        while (l <= r) {
            while (a[l] < pivot) ++l;
            while (a[r] > pivot) --r;
            if (l <= r) {
                float u = a[l]; a[l++] = a[r]; a[r--] = u;
            }
        }
        if (k <= r) j = r;
        else if (k >= l) i = l;
        else break;
    }
    return a[k];
}
static double quantile(float *a, int n, double p) {
    double u = (n-1)*p;
    int k = (int)u;
    double v = select_k(a, n, k);
    return u == k ? v : v + (u-k)*(select_k(a, n, k+1)-v);
}
static void add_cov(matrix *m, pair x[3][F], int k, double w) {
    for (int i = 0; i < 3; ++i) for (int j = 0; j <= i; ++j)
        m->a[i][j] += w*as_z(x[i][k])*conj(as_z(x[j][k]));
}
static void hermitian(matrix *m) {
    for (int i = 0; i < 3; ++i) {
        m->a[i][i] = creal(m->a[i][i]);
        for (int j = 0; j < i; ++j) m->a[j][i] = conj(m->a[i][j]);
    }
}
static double trace(const matrix *m) { return creal(m->a[0][0]+m->a[1][1]+m->a[2][2]); }
static double abs2(z64 z) { return creal(z)*creal(z) + cimag(z)*cimag(z); }

// Largest algebraic eigenvalue of a Hermitian 3x3 from its centred cubic.
// A longest column of the adjugate at that root gives its eigenvector.
static void direction(const matrix *m, z64 v[3]) {
    matrix a = *m;
    double avg = trace(m)/3, sum = 0;
    for (int i = 0; i < 3; ++i) {
        a.a[i][i] -= avg;
        for (int j = 0; j < 3; ++j) sum += abs2(a.a[i][j]);
    }
    double p = sqrt(sum/6), best = 0;
    v[0] = 0; v[1] = 0; v[2] = 1;
    if (p > 0) {
        z64 (*u)[3] = a.a;
        double det = creal(u[0][0]*(u[1][1]*u[2][2]-u[1][2]*u[2][1])
                         - u[0][1]*(u[1][0]*u[2][2]-u[1][2]*u[2][0])
                         + u[0][2]*(u[1][0]*u[2][1]-u[1][1]*u[2][0]));
        double top = 2*p*cos(acos(fmin(1, fmax(-1, det/(2*p*p*p))))/3);
        for (int i = 0; i < 3; ++i) u[i][i] -= top;
        for (int i = 0; i < 3; ++i) {
            const z64 *b = u[i], *c = u[(i+1)%3];
            z64 q[3] = {b[1]*c[2]-b[2]*c[1], b[2]*c[0]-b[0]*c[2], b[0]*c[1]-b[1]*c[0]};
            double len = abs2(q[0])+abs2(q[1])+abs2(q[2]);
            if (len > best) { best = len; memcpy(v, q, sizeof q); }
        }
    }
    z64 ref = v[0] + 1e-12*(best > 0 ? sqrt(best) : 1);
    for (int i = 0; i < 3; ++i) {
        z64 z = v[i]/ref;
        double mag = cabs(z);
        v[i] = mag > 0 ? z*(fmin(2.8, fmax(.35, mag))/mag) : .35;
    }
}

int ore_keeper_learn(ore_keeper *s, const float *const mic[3], int n, float (*place)[6]) {
    if (!valid(s, mic, n) || !place) return -1;
    // A place is relative to mic 1. Do not invent a direction without that reference.
    int i = 0;
    while (i < n && mic[0][i] == 0) ++i;
    if (i == n) return -1;
    int frames = n/128 + (n%128 != 0) + 1;
    int space = 3*(s->limit/H+1);
    float *energies = space > WORK ? s->stats : s->work;
    int stripe = max_i(space, WORK)/frames;
    for (int first = 0; first < F; first += stripe) {
        int end = min_i(F, first + stripe);
        pair x[3][F];
        for (int t = 0; t < frames; ++t) {
            analysis(s, mic, n, t, 3, 1, x);
            for (int k = first; k < end; ++k)
                energies[(k-first)*frames+t] = power(x[0][k])+power(x[1][k])+power(x[2][k]);
        }
        double hi[F], lo[F];
        int nh[F] = {0}, nl[F] = {0};
        for (int k = first; k < end; ++k) {
            float *a = energies+(k-first)*frames;
            hi[k] = quantile(a, frames, .7);
            lo[k] = quantile(a, frames, .2);
        }
        memset(s->speech, 0, sizeof s->speech);
        memset(s->noise, 0, sizeof s->noise);
        for (int t = 0; t < frames; ++t) {
            analysis(s, mic, n, t, 3, 1, x);
            for (int k = first; k < end; ++k) {
                float e = power(x[0][k])+power(x[1][k])+power(x[2][k]);
                if (e >= hi[k]) { add_cov(s->speech+k, x, k, 1); ++nh[k]; }
                if (e <= lo[k]) { add_cov(s->noise+k, x, k, 1); ++nl[k]; }
            }
        }
        for (int k = first; k < end; ++k) {
            matrix d = {0};
            for (int i = 0; i < 3; ++i) for (int j = 0; j <= i; ++j)
                d.a[i][j] = s->speech[k].a[i][j]/nh[k] - s->noise[k].a[i][j]/nl[k];
            double q = 1/(trace(&d)+1e-20);
            for (int i = 0; i < 3; ++i) for (int j = 0; j <= i; ++j)
                s->learned[k].a[i][j] += d.a[i][j]*q;
            hermitian(s->learned+k);
        }
    }
    z64 v[F][3];
    for (int k = 0; k < F; ++k) direction(s->learned+k, v[k]);
    for (int k = 1; k < F-1; ++k) for (int i = 0; i < 3; ++i) {
        z64 z = (v[k-1][i] + 2*v[k][i] + v[k+1][i])*.25;
        place[k][2*i] = creal(z); place[k][2*i+1] = cimag(z);
    }
    memcpy(place[0], place[1], sizeof place[0]);
    memcpy(place[F-1], place[F-2], sizeof place[0]);
    return 0;
}

// Rows are frames (bands for the first two layers). The inner loop runs
// across adjacent output channels, independent even under strict float rules.
// Six frames by sixteen channels fit in the vector registers of AVX2
// and NEON. Stream through the reduction once with 12 (24 on NEON)
// independent vector accumulators. The arithmetic order stays unchanged.
enum { ROWS = 6, COLS = 16, PACK = 48*512 };
static void product(const float *restrict x, const float *restrict y,
                    float *restrict z, const float *bias, int depth, int stride, int rows) {
    float a[ROWS][COLS];
    for (int i = 0; i < ROWS; ++i) for (int j = 0; j < COLS; ++j) a[i][j] = bias[j];
    for (int k = 0; k < depth; ++k)
        for (int i = 0; i < ROWS; ++i) for (int j = 0; j < COLS; ++j)
            a[i][j] += x[k*ROWS+i]*y[k*COLS+j];
    for (int i = 0; i < rows; ++i) for (int j = 0; j < COLS; ++j)
        z[i*stride+j] = a[i][j];
}
static void large(ore_keeper *s, const layer *l, const float *restrict x, float *restrict y, int rows) {
    int m = l->in, n = l->out;
    // With small weights use idle big-model workspace for a whole step of
    // input panels. Each int8 weight then needs expanding just once per step.
    // The small model leaves at least (3*189*512 - 3*126*256)
    // unused floats at the end of work, enough for 192 rows of 1024.
    float local[PACK];
    int batch = PACK/(m*ROWS)*ROWS;
    float *pack = local;
    if (s->w == 256 && l->q && STEP <= 192) {
        batch = (STEP+ROWS-1)/ROWS*ROWS;
        pack = s->work+WORK-batch*m;
    }
    for (int base = 0; base < rows; base += batch) {
        int count = min_i(batch, rows-base);
        for (int i = 0; i < count; i += ROWS) {
            float *to = pack+i*m;
            const float *from = x+(base+i)*m;
            if (i+ROWS <= count) {
                for (int k = 0; k < m; ++k) for (int r = 0; r < ROWS; ++r)
                    to[k*ROWS+r] = from[r*m+k];
            } else {
                for (int k = 0; k < m; ++k) for (int r = 0; r < ROWS; ++r)
                    to[k*ROWS+r] = i+r < count ? from[r*m+k] : 0;
            }
        }
        for (int j = 0; j < n; j += COLS) {
            float panel[COLS*B*MAX_E];
            const float *weights;
            if (l->q) {
                const int8_t *q = l->q+j*m;
                for (int k = 0; k < m; ++k) for (int r = 0; r < COLS; ++r)
                    panel[k*COLS+r] = q[k*COLS+r]*l->scale[j+r];
                weights = panel;
            } else weights = l->weight+j*m;
            for (int i = 0; i < count; i += ROWS)
                product(pack+i*m, weights, y+(base+i)*n+j,
                        l->bias+j, m, n, min_i(ROWS, count-i));
        }
    }
}
static void affine(const layer *l, const float *restrict x, float *restrict y, int rows) {
    int m = l->in, n = l->out;
    for (int i = 0; i < rows; ++i) {
        float *a = y+i*n;
        memcpy(a, l->bias, n*sizeof(float));
        for (int k = 0; k < m; ++k) {
            float v = x[i*m+k];
            const float *b = l->weight+k*n;
            for (int j = 0; j < n; ++j) a[j] += v*b[j];
        }
    }
}
// Reduce exp(-x) to exp(r) * 2^k, |r| <= log(2)/2. The two parts
// of log(2) keep cancellation small even without fused multiply-add.
// Using memcpy for the exponent bits keeps the loop vectorizable in C11.
static float sigmoid(float x) {
    float z = -x;
    z = z < -80 ? -80 : z;
    z = z > 80 ? 80 : z;
    float k = (z*1.44269504089f + 12582912.f) - 12582912.f;
    float r = (z-k*.693145751953125f) - k*1.42860682e-6f;
    float p = 1.f+r*(1.f+r*(.5f+r*(1.f/6+r*(1.f/24+r*(1.f/120+r*(1.f/720+r/5040))))));
    uint32_t bits;
    float biased = k+12582912.f;
    memcpy(&bits, &biased, sizeof bits);
    bits = (bits+127u) << 23;
    float scale;
    memcpy(&scale, &bits, sizeof scale);
    return 1.f/(1.f+scale*p);
}
static void activate(float *a, int n) {
    for (int i = 0; i < n; ++i) a[i] *= sigmoid(a[i]);
}
static void norm(const layer *l, int w, const float *x, float *out, int rows) {
    for (int i = 0; i < rows; ++i, x += w, out += w) {
        double sum = 0, sq = 0;
        for (int j = 0; j < w; ++j) { sum += x[j]; sq += (double)x[j]*x[j]; }
        float mean = sum/w, scale = 1/sqrt(sq/w-(sum/w)*(sum/w)+1e-5);
        for (int j = 0; j < w; ++j) out[j] = (x[j]-mean)*scale*l->weight[j]+l->bias[j];
    }
}
typedef struct {
    ore_keeper *s;
    const float *const *mic;
    int n, frames, mode, filled;
    float scale, *audio, *masks, *energy, *ratio;
    double kind[5];
    float sum[WIN], den[WIN];
} take;

// Each take starts empty. level() fills the cache in order, and all
// later passes including a new alignment use the same raw spectra.
static pair (*spectrum(take *a, int t, int channels, pair temp[3][F]))[F] {
    ore_keeper *s = a->s;
    if (t < s->cached) {
        if (t < a->filled) return s->spectra[t];
        temp = s->spectra[t];
        ++a->filled;
    }
    analysis(s, a->mic, a->n, t, channels, 0, temp);
    return temp;
}

// P.mean() in dsp.look is over the whole recording, including the last frame.
static float level(take *a) {
    ore_keeper *s = a->s;
    double total = 0;
    for (int t = 0; t < a->frames; ++t) {
        pair temp[3][F], (*x)[F] = spectrum(a, t, 3, temp);
        for (int c = 0; c < 3; ++c) {
            double q = 0;
            for (int k = 0; k < F; ++k) q += power(x[c][k])*power(s->align[k][c]);
            total += q;
        }
    }
    return fmax(1e-12, total/(3.*a->frames*B));
}
static void features(take *a, int t, float *out) {
    ore_keeper *s = a->s;
    pair temp[3][F], y[3][F], (*x)[F] = spectrum(a, t, 3, temp);
    for (int c = 0; c < 3; ++c) for (int k = 0; k < F; ++k) {
        pair u = x[c][k], v = s->align[k][c];
        y[c][k] = (pair){u.r*v.r-u.i*v.i, u.r*v.i+u.i*v.r};
    }
    float in[B*10], z[B*32], cat[B*96];
    for (int b = 0, k = 0; b < B; ++b) {
        float p[3] = {0}, same = 0;
        pair cross[3] = {{0}};
        for (; k < F && s->band[k] == b; ++k) {
            pair u = y[0][k], v = y[1][k], w = y[2][k];
            p[0] += power(u); p[1] += power(v); p[2] += power(w);
            same += power((pair){u.r+v.r+w.r, u.i+v.i+w.i});
            for (int i = 0; i < 3; ++i) {
                pair l = y[i==2][k], r = y[1+(i!=0)][k];
                cross[i].r += l.r*r.r+l.i*r.i; cross[i].i += l.i*r.r-l.r*r.i;
            }
        }
        float *f = in+b*10, q = (p[0]+p[1]+p[2])/3, eps = a->scale*1e-7f;
        f[0] = logf(q/a->scale+1e-7f);
        f[1] = logf((p[0]+eps)/(q+eps)); f[2] = logf((p[1]+eps)/(q+eps));
        for (int i = 0; i < 3; ++i) {
            float d = sqrtf(p[i==2]*p[1+(i!=0)])+eps;
            f[3+2*i] = cross[i].r/d; f[4+2*i] = cross[i].i/d;
        }
        f[9] = logf(fmaxf(0, 1-same/(9*q+eps))+.001f);
        for (int i = 0; i < 10; ++i) {
            float v = (f[i]-s->mean[i])*s->scale[i];
            f[i] = v < -5 ? -5 : v > 5 ? 5 : v;
        }
    }
    affine(&s->one, in, z, B);
    for (int i = 0; i < B*32; ++i) z[i] += s->pitch[i];
    activate(z, B*32);
    for (int i = 0; i < B; ++i) {
        memcpy(cat+96*i, z+32*i, 32*sizeof(float));
        if (i+1 < B) memcpy(cat+96*i+32, z+32*i+32, 32*sizeof(float));
        else memset(cat+96*i+32, 0, 32*sizeof(float));
        if (i) memcpy(cat+96*i+64, z+32*i-32, 32*sizeof(float));
        else memset(cat+96*i+64, 0, 32*sizeof(float));
    }
    // The small model has exactly one 16-wide panel; its transposed
    // weights already have the layout expected by the large matrix kernel.
    if (s->each == COLS) large(s, &s->two, cat, out, B);
    else affine(&s->two, cat, out, B);
    activate(out, B*s->each);
    for (int i = 0; i < B; ++i) {
        float q = s->direct.bias[0];
        for (int k = 0; k < s->each; ++k)
            q = fmaf(out[i*s->each+k], s->direct.weight[k], q);
        s->direct_logit[t%RING][i] = q;
    }
}

// Solve V A = S by eliminating a column at a time. V is positive definite
// after diagonal loading. A dead reference gives a zero column of A, so
// use the first live microphone for the whole beam, keeping the array order.
static void steer(ore_keeper *s, const float *const mic[3], int n) {
    int ref = 0;
    while (ref < 2) {
        int i = 0;
        while (i < n && mic[ref][i] == 0) ++i;
        if (i < n) break;
        ++ref;
    }
    for (int k = 0; k < F; ++k) {
        matrix *v = s->noise+k, *a = s->speech+k;
        hermitian(v); hermitian(a);
        double ridge = .001*trace(v)+1e-9;
        for (int i = 0; i < 3; ++i) v->a[i][i] += ridge;
        for (int i = 0; i < 3; ++i) {
            double d = creal(v->a[i][i]);
            for (int j = 0; j < 3; ++j) { v->a[i][j] /= d; a->a[i][j] /= d; }
            for (int r = 0; r < 3; ++r) if (r != i) {
                z64 q = v->a[r][i];
                for (int j = 0; j < 3; ++j) {
                    v->a[r][j] -= q*v->a[i][j];
                    a->a[r][j] -= q*a->a[i][j];
                }
            }
        }
        double t = trace(a);
        for (int j = 0; j < 3; ++j) s->aim[k][j] = t < 1e-6 ? j == ref : conj(a->a[j][ref])/t;
    }
}
static void synth(take *a, int t, const float *m, pair x[3][F]) {
    ore_keeper *s = a->s;
    z64 y[F];
    for (int k = 0; k < F; ++k) {
        z64 z = as_z(x[0][k]);
        if (a->mode >= ORE_KEEPER_BOTH) {
            z = 0;
            for (int c = 0; c < 3; ++c) z += s->aim[k][c]*as_z(x[c][k]);
        }
        float g = m[s->band[k]];
        if (a->mode == ORE_KEEPER_BLEND) g = .1f+.9f*g;
        if (a->mode == ORE_KEEPER_BEAM) g = 1;
        if (a->mode == ORE_KEEPER_BEAM_SOFT) g = .3f+.7f*g;
        y[k] = z*g;
    }
    double r[HALF], u[HALF];
    y[0] = creal(y[0]); y[HALF] = creal(y[HALF]);
    for (int k = 0; k < HALF; ++k) {
        int j = HALF-k, p = s->rev[k]/2;
        double ar = creal(y[k])+creal(y[j]), ai = cimag(y[k])-cimag(y[j]);
        double br = cimag(y[k])+cimag(y[j]), bi = creal(y[j])-creal(y[k]);
        double wr = s->wr[HALF+k], wi = s->wi[HALF+k];
        r[p] = ar-(br*wr+bi*wi);
        u[p] = -ai-br*wi+bi*wr;
    }
    fft(s, r, u);
    for (int i = 0; i < WIN; i += 2) {
        a->sum[i] += r[i/2]*(1./N)*s->win[i];
        a->sum[i+1] -= u[i/2]*(1./N)*s->win[i+1];
        a->den[i] += s->win[i]*s->win[i];
        a->den[i+1] += s->win[i+1]*s->win[i+1];
    }
    long long start = (long long)t*H-WIN/2;
    int end = t+1 == a->frames ? WIN : H;
    for (int i = max_i(0, -start); i < end && i < a->n-start; ++i)
        a->audio[start+i] = a->sum[i]/fmaxf(a->den[i], 1e-6f);
    memmove(a->sum, a->sum+H, (WIN-H)*sizeof(float));
    memmove(a->den, a->den+H, (WIN-H)*sizeof(float));
    memset(a->sum+WIN-H, 0, H*sizeof(float));
    memset(a->den+WIN-H, 0, H*sizeof(float));
}
// One pipeline stage per time shift. A block delayed by d sees its past,
// present and future at offsets 0, d and 2d in the prefixed projection.
// Only real rows go through affine layers (padding after the bias).
static void network(take *a) {
    ore_keeper *s = a->s;
    int w = s->w, e = s->each, total = a->frames, delay = 63*(s->blocks/6);
    float *history = s->work, *x = history+3*delay*w+32*w;
    float *tmp = x+STEP*w, *proj = tmp+STEP*w;
    memset(history, 0, 3*delay*w*sizeof(float));
    for (int start = 0; start < total+delay; start += STEP) {
        int count = min_i(STEP, total+delay-start), real = max_i(0, min_i(count, total-start));
        for (int i = 0; i < real; ++i) features(a, start+i, tmp+i*B*e);
        large(s, &s->input, tmp, x, real);
        memset(x+real*w, 0, (count-real)*w*sizeof(float));
        int pos = start;
        float *state = history;
        for (int l = 0; l < s->blocks; ++l) {
            block *b = s->b+l;
            int d = 1 << (l%6), h = w/4, len = d*w;
            float *res = x-len;
            memcpy(res, state, len*sizeof(float));
            memcpy(proj, state+len, 2*len*sizeof(float));
            int first = min_i(count, max_i(0, -pos)), end = max_i(first, min_i(count, total-pos));
            norm(&b->norm, w, x+first*w, tmp, end-first);
            float *z = proj+2*len;
            memset(z, 0, first*w*sizeof(float));
            large(s, &b->lin, tmp, z+first*w, end-first);
            memset(z+end*w, 0, (count-end)*w*sizeof(float));
            memcpy(state, res+count*w, len*sizeof(float));
            memcpy(state+len, proj+count*w, 2*len*sizeof(float));
            state += 3*len;
            pos -= d;
            first = min_i(count, max_i(0, -pos)); end = max_i(first, min_i(count, total-pos));
            for (int i = first; i < end; ++i) {
                float *to = tmp+i*w, *from = proj+i*w;
                memcpy(to, from, h*sizeof(float));
                memcpy(to+h, from+2*len+h, h*sizeof(float));
                memcpy(to+2*h, from+len+2*h, 2*h*sizeof(float));
            }
            activate(tmp+first*w, (end-first)*w);
            large(s, &b->out, tmp+first*w, proj+first*w, end-first);
            for (int j = end*w-1; j >= first*w; --j) x[j] = res[j]+proj[j];
            memset(x, 0, first*w*sizeof(float));
            memset(x+end*w, 0, (count-end)*w*sizeof(float));
        }
        int first = min_i(count, max_i(0, -pos)), rows = count-first;
        norm(&s->post, w, x+first*w, tmp, rows);
        large(s, &s->mask, tmp, proj, rows);
        affine(&s->kind, tmp, x, rows);
        for (int i = 0; i < rows; ++i) {
            int t = pos+first+i;
            float *m = proj+i*B;
            for (int b = 0; b < B; ++b) m[b] = sigmoid(m[b]+s->direct_logit[t%RING][b]);
            for (int j = 0; j < 5; ++j) a->kind[j] += x[i*5+j];
            memcpy(a->masks+(size_t)t*B, m, B*sizeof(float));
        }
    }
}

static int align_place(ore_keeper *s, const float (*place)[6]) {
    if (!place) return -1;
    for (int k = 0; k < F; ++k) for (int c = 0; c < 3; ++c) {
        double r = place[k][2*c], i = place[k][2*c+1], p = r*r+i*i;
        if (!(p > 1e-30) || !isfinite(p)) return -1;
        s->align[k][c] = (pair){r/p, -i/p};
    }
    return 0;
}

static int classify(take *a, ore_keeper_result *result) {
    double top = a->kind[0], sum = 0;
    for (int j = 1; j < 5; ++j) if (a->kind[j] > top) top = a->kind[j];
    for (int j = 0; j < 5; ++j) sum += (a->kind[j] = exp((a->kind[j]-top)/a->frames));
    if (!isfinite(sum)) return -1;
    for (int j = 0; j < 5; ++j) result->kind[j] = a->kind[j]/sum;
    return 0;
}

// found() uses only column zero of the speech covariance. Smooth numerator
// and denominator separately with edge replication, then trust confident bins.
static void found(const ore_keeper *s, const double sure[F],
                  const float (*place)[6], float next[F][6]) {
    for (int k = 0; k < F; ++k) {
        const matrix *l = s->speech+max_i(0, k-1), *m = s->speech+k, *r = s->speech+min_i(F-1, k+1);
        double p = creal(l->a[0][0]+2*m->a[0][0]+r->a[0][0])+4e-12;
        double u = sure[k]/(25+sure[k]);
        next[k][0] = 1; next[k][1] = 0;
        for (int c = 1; c < 3; ++c) {
            z64 z = (l->a[c][0]+2*m->a[c][0]+r->a[c][0])/p;
            double mag = cabs(z);
            z = mag > 0 ? z*(fmin(2.8, fmax(.35, mag))/mag) : .35;
            z = u*z+(1-u)*(place[k][2*c]+I*(double)place[k][2*c+1]);
            next[k][2*c] = creal(z); next[k][2*c+1] = cimag(z);
        }
    }
}

// Delay all sound work until the caller's exit tests are known. A refinement
// pass builds just the statistics needed by found(), without steering.
static float render(take *a, const float (*place)[6], float (*next)[6]) {
    ore_keeper *s = a->s;
    int frames = a->frames, beam = a->mode >= ORE_KEEPER_BOTH;
    double sure[F] = {0};
    if (beam || next) memset(s->speech, 0, sizeof s->speech);
    if (beam && !next) memset(s->noise, 0, sizeof s->noise);
    for (int t = 0; t < frames; ++t) {
        const float *m = a->masks+(size_t)t*B;
        pair temp[3][F], (*x)[F] = spectrum(a, t, beam || next ? 3 : 1, temp);
        double p = 1e-12, q = 1e-12;
        for (int k = 0; k < F; ++k) {
            float w = m[s->band[k]], v = power(x[0][k]);
            p += v; q += w*w*v;
            if (next) {
                if (w > .5f) sure[k] += w*w;
                for (int c = 0; c < 3; ++c)
                    s->speech[k].a[c][0] += w*w*as_z(x[c][k])*conj(as_z(x[0][k]));
            } else if (beam) {
                add_cov(s->speech+k, x, k, w*w);
                add_cov(s->noise+k, x, k, (1-w)*(1-w));
            }
        }
        a->energy[t] = p; a->ratio[t] = 10*log10(q/p);
        if (!next && !beam) synth(a, t, m, x);
    }
    if (next) found(s, sure, place, next);
    else if (beam) {
        steer(s, a->mic, a->n);
        for (int t = 0; t < frames; ++t) {
            pair temp[3][F], (*x)[F] = spectrum(a, t, 3, temp);
            synth(a, t, a->masks+(size_t)t*B, x);
        }
    }
    float *scratch = a->energy+2*frames;
    memcpy(scratch, a->energy, frames*sizeof(float));
    double median = quantile(scratch, frames, .5);
    int held = 0;
    for (int i = 0; i < frames; ++i) if (a->energy[i] >= median) scratch[held++] = a->ratio[i];
    return quantile(scratch, held, .9);
}

int ore_keeper_run_ex(ore_keeper *s, const float *const mic[3], int n, const float (*place)[6],
                      enum ore_keeper_mode mode, unsigned flags, float alone_threshold,
                      float *out, ore_keeper_result *result, float *mask, float *kept2) {
    if (!valid(s, mic, n) || (n && !out) || !result || (unsigned)mode > ORE_KEEPER_AUTO ||
        (flags & ~(ORE_KEEPER_AGAIN | ORE_KEEPER_SKIP_NOBODY)) ||
        !(alone_threshold >= 0 && alone_threshold <= 1)) return -1;
    if (!place) place = s->usual;
    if (align_place(s, place)) return -1;
    int frames = n/H+1;
    float short_mask[B];
    // Each row is consumed before overlap-add can reach it (64 values
    // per 160 new samples). Tiny takes have only one row.
    if (!mask) mask = n < B ? short_mask : out+(n-frames*B);
    take a = {.s=s, .mic=mic, .n=n, .frames=frames, .mode=mode, .audio=out,
              .masks=mask, .energy=s->stats, .ratio=s->stats+frames};
    a.scale = level(&a);
    if (!isfinite(a.scale)) return -1;
    network(&a);
    if (classify(&a, result)) return -1;
    result->kept = 0;
    if (kept2) *kept2 = 0;
    if ((flags & ORE_KEEPER_SKIP_NOBODY) && result->kind[4] > .5f) return ORE_KEEPER_NOBODY;
    if (alone_threshold < 1 && result->kind[1]+result->kind[3] > alone_threshold) {
        if (n) memcpy(out, mic[0], (size_t)n*sizeof(float));
        return ORE_KEEPER_ALONE;
    }
    // The network hears other people: also turn them down between the words.
    if (mode == ORE_KEEPER_AUTO) a.mode = result->kind[0]+result->kind[2] > .5f ? ORE_KEEPER_BEAM_SOFT : ORE_KEEPER_BEAM;
    if (flags & ORE_KEEPER_AGAIN) {
        float next[F][6];
        result->kept = render(&a, place, next);
        if (align_place(s, (const float (*)[6])next)) return -1;
        a.scale = level(&a);
        if (!isfinite(a.scale)) return -1;
        memset(a.kind, 0, sizeof a.kind);
        network(&a);
    }
    float last = render(&a, NULL, NULL);
    if (!(flags & ORE_KEEPER_AGAIN)) result->kept = last;
    if (kept2) *kept2 = last;
    float peak = .95f;
    for (int i = 0; i < n; ++i) {
        if (!isfinite(out[i])) return -1;
        if (fabsf(out[i]) > peak) peak = fabsf(out[i]);
    }
    if (peak > .95f) for (int i = 0; i < n; ++i) out[i] *= .95f/peak;
    return ORE_KEEPER_OK;
}

int ore_keeper_run(ore_keeper *s, const float *const mic[3], int n, const float (*place)[6],
                   enum ore_keeper_mode mode, float *out, ore_keeper_result *result, float *mask) {
    return ore_keeper_run_ex(s, mic, n, place, mode, 0, 1, out, result, mask, NULL);
}
