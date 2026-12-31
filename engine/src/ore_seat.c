// ore_seat.c - see ore_seat.h.
//
// Windows of 32 ms every 8 ms. All sounds are lined up on the seat. What everything else looks like to the
// three microphones is measured anew for every moment and pitch (232 ms, 156 Hz wide), steady peaks of
// voices counting most, and taken away without touching the seat. What still doesn't look like the seat is turned down.
#include "ore_seat.h"
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum { N = 512, HOP = 128, B = ORE_SEAT_BINS, RING = 32, MED = 5, SIDE = 14, POST = 2, HIST = 2000 };
#define SEAT_PI      3.14159265358979323846
#define SEAT_DB_COEF 4.34294481903251827651  // 10.0 / ln(10)

struct ore_seat {
    double  tw[N][2], win[N], win2[N], scale[B];
    int     rev[N];
    float   look[3][B][2];                 // lines each microphone up on the seat
    float   in[3][N];                      // the last window of each microphone
    int     fill;                          // samples waiting for the next window
    int64_t got, given, frames, done;      // samples in, samples out, windows in, windows out
    float   z[RING][3][B][2], v[RING][B], raw[RING];
    float   cov[RING][9][B];               // weighted, smoothed over pitch
    float   off[RING][B], mid[RING][B];
    double  sum[9][B];
    double  ola[N], nrm[N];
    int64_t hist[HIST], held;
};

static void fft(const ore_seat * s, double (*x)[2], int back) {
    for (int i = 0; i < N; ++i) {
        const int j = s->rev[i];
        if (j > i) {
            double a = x[i][0], b = x[i][1];
            x[i][0] = x[j][0]; x[i][1] = x[j][1];
            x[j][0] = a;       x[j][1] = b;
        }
    }
    for (int len = 2; len <= N; len <<= 1) {
        const int half = len / 2, step = N / len;
        for (int i = 0; i < N; i += len) {
            for (int k = 0; k < half; ++k) {
                const double wr = s->tw[k * step][0];
                const double wi = back ? -s->tw[k * step][1] : s->tw[k * step][1];
                double * p = x[i + k], * q = x[i + k + half];
                const double r = q[0] * wr - q[1] * wi;
                const double m = q[0] * wi + q[1] * wr;
                q[0] = p[0] - r; q[1] = p[1] - m;
                p[0] += r;       p[1] += m;
            }
        }
    }
}

// rows[5] becomes the middle one of eleven, for every pitch at once
static void middle(float rows[11][B]) {
    for (int round = 0; round < 11; ++round) {
        for (int i = round & 1; i + 1 < 11; i += 2) {
            float * restrict p = rows[i], * restrict q = rows[i + 1];
            for (int k = 0; k < B; ++k) {
                const float x = p[k], y = q[k];
                p[k] = x < y ? x : y;
                q[k] = x < y ? y : x;
            }
        }
    }
}

static int64_t mirror_idx(int64_t i, int64_t n) {
    while (i < 0 || i >= n) i = i < 0 ? -i - 1 : 2 * n - 1 - i;
    return i;
}

static int64_t clamp_idx(int64_t i, int64_t n) {
    return i < 0 ? 0 : i >= n ? n - 1 : i;
}

static void over_pitch(const float * x, float * y, int side) {
    float e[B + 4];
    const float n = 1.0f / (float) (2 * side + 1);
    for (int k = 0; k < B + 2 * side; ++k) e[k] = x[clamp_idx(k - side, B)];
    memset(y, 0, B * sizeof(float));
    for (int j = 0; j <= 2 * side; ++j)
        for (int k = 0; k < B; ++k) y[k] += e[k + j];
    for (int k = 0; k < B; ++k) y[k] *= n;
}

ore_seat * ore_seat_open(const float (*how_heard)[6]) {
    ore_seat * s = (ore_seat *) calloc(1, sizeof *s);
    if (!s) return NULL;
    static const double at[3][2] = { { 0, 0 }, { .008, .023 }, { .004, .015 } };
    const double nom_r = sqrt(.42 * .42 + .36 * .36);
    for (int i = 0; i < N; ++i) {
        s->tw[i][0] = cos(-2 * SEAT_PI * i / N);
        s->tw[i][1] = sin(-2 * SEAT_PI * i / N);
        s->win[i]   = .5 - .5 * cos(2 * SEAT_PI * i / N);
        s->win2[i]  = s->win[i] * s->win[i];
        int r = 0;
        for (int b = 0; b < 9; ++b)
            if ((i >> b) & 1) r |= 256 >> b;
        s->rev[i] = r;
    }
    for (int k = 0; k < B; ++k) {
        const double f = k * 16000.0 / N, g = 2 * SEAT_PI * f * .024 / 343.0, q = g * g;
        s->scale[k] = q < .075 ? .075 : q > 2.0 ? 2.0 : q;
        for (int m = 0; m < 3; ++m) {
            double re = 1.0, im = 0.0;
            if (how_heard) {
                const double a = isfinite(how_heard[k][2 * m]) ? (double) how_heard[k][2 * m] : 0.0;
                const double b = isfinite(how_heard[k][2 * m + 1]) ? (double) how_heard[k][2 * m + 1] : 0.0;
                const double e = a * a + b * b + 1e-12;
                re = a / e;
                im = -b / e;
            } else {
                const double dx   = at[m][0];
                const double dy   = at[m][1] - .42;
                const double late = (sqrt(dx * dx + dy * dy + .36 * .36) - nom_r) / 343.0;
                const double p    = 2 * SEAT_PI * f * late;
                re = cos(p);
                im = sin(p);
            }
            s->look[m][k][0] = (float) re;
            s->look[m][k][1] = (float) im;
        }
    }
    ore_seat_reset(s);
    return s;
}

void   ore_seat_close(ore_seat * s) { free(s); }
size_t ore_seat_bytes(void) { return sizeof(ore_seat); }

void ore_seat_reset(ore_seat * s) {
    if (!s) return;
    memset((char *) s + offsetof(ore_seat, in), 0, sizeof *s - offsetof(ore_seat, in));
    s->fill = N / 2;  // the first window is centred on the first sample
}

static void window_in(ore_seat * s) {
    const int r = (int) (s->frames % RING);
    double a[N][2], b[N][2];
    for (int i = 0; i < N; ++i) {
        a[i][0] = s->in[0][i] * s->win[i];
        a[i][1] = s->in[1][i] * s->win[i];
        b[i][0] = s->in[2][i] * s->win[i];
        b[i][1] = 0.0;
    }
    fft(s, a, 0);
    fft(s, b, 0);
    double hi = 0.0;
    float off[B], mid[B];
    for (int k = 0; k < B; ++k) {
        const int j = (N - k) % N;
        const double c = .5 / 256.0;
        const double x[3][2] = {
            { (a[k][0] + a[j][0]) * c, (a[k][1] - a[j][1]) * c },
            { (a[k][1] + a[j][1]) * c, (a[j][0] - a[k][0]) * c },
            { b[k][0] * 2.0 * c,       b[k][1] * 2.0 * c       }
        };
        double mr = 0.0, mi = 0.0;
        if (k > 80 && k < 224) hi += x[0][0] * x[0][0] + x[0][1] * x[0][1];  // 2.5 to 7 kHz
        for (int m = 0; m < 3; ++m) {
            const double lr = s->look[m][k][0], li = s->look[m][k][1];
            const double re = x[m][0] * lr - x[m][1] * li;
            const double im = x[m][0] * li + x[m][1] * lr;
            s->z[r][m][k][0] = (float) re;
            s->z[r][m][k][1] = (float) im;
            mr += re / 3.0;
            mi += im / 3.0;
        }
        const double dr = (double) s->z[r][0][k][0] - s->z[r][1][k][0];
        const double di = (double) s->z[r][0][k][1] - s->z[r][1][k][1];
        s->v[r][k] = (float) sqrt((double) s->z[r][0][k][0] * s->z[r][0][k][0] +
                                  (double) s->z[r][0][k][1] * s->z[r][0][k][1]);
        off[k] = (float) (dr * dr + di * di);
        mid[k] = (float) (mr * mr + mi * mi);
    }
    over_pitch(off, s->off[r], 1);
    over_pitch(mid, s->mid[r], 1);
    s->raw[r] = (float) hi;
    s->frames++;
}

static void weigh(ore_seat * s, int64_t u, int64_t total) {
    const int r = (int) (u % RING);
    float p[9][B], t[11][B], f[11][B];
    for (int j = -MED; j <= MED; ++j) {
        memcpy(t[j + MED], s->v[mirror_idx(u + j, total) % RING], sizeof t[0]);
        for (int k = 0; k < B; ++k) f[j + MED][k] = s->v[r][mirror_idx(k + j, B)];
    }
    middle(t);
    middle(f);
    for (int k = 0; k < B; ++k) {
        float q = (t[5][k] / (f[5][k] + 1e-7f) - 1.0f) / 1.5f;
        q = q < 0.0f ? 0.0f : q > 1.0f ? 1.0f : q;
        const float w = .03f + .97f * q;
        const float * z0 = s->z[r][0][k], * z1 = s->z[r][1][k], * z2 = s->z[r][2][k];
        p[0][k] = w * (z0[0] * z0[0] + z0[1] * z0[1]);
        p[1][k] = w * (z1[0] * z1[0] + z1[1] * z1[1]);
        p[2][k] = w * (z2[0] * z2[0] + z2[1] * z2[1]);
        p[3][k] = w * (z0[0] * z1[0] + z0[1] * z1[1]);
        p[4][k] = w * (z0[1] * z1[0] - z0[0] * z1[1]);
        p[5][k] = w * (z0[0] * z2[0] + z0[1] * z2[1]);
        p[6][k] = w * (z0[1] * z2[0] - z0[0] * z2[1]);
        p[7][k] = w * (z1[0] * z2[0] + z1[1] * z2[1]);
        p[8][k] = w * (z1[1] * z2[0] - z1[0] * z2[1]);
        for (int i = 0; i < 9; ++i) {
            if (!isfinite(p[i][k])) p[i][k] = 0.0f;
        }
    }
    for (int i = 0; i < 9; ++i) over_pitch(p[i], s->cov[r][i], 2);
}

static int window_out(ore_seat * s, int64_t t, int64_t total, float * out) {
    if (t == 0) {
        memset(s->sum, 0, sizeof s->sum);
        for (int j = -SIDE; j <= SIDE; ++j)
            for (int i = 0; i < 9; ++i)
                for (int k = 0; k < B; ++k) s->sum[i][k] += s->cov[clamp_idx(j, total) % RING][i][k];
    } else {
        const int add = (int) (clamp_idx(t + SIDE, total) % RING);
        const int sub = (int) (clamp_idx(t - SIDE - 1, total) % RING);
        for (int i = 0; i < 9; ++i)
            for (int k = 0; k < B; ++k) s->sum[i][k] += (double) s->cov[add][i][k] - s->cov[sub][i][k];
    }
    const int r = (int) (t % RING);
    double y[N][2], hi = 0.0;
    for (int k = 0; k < B; ++k) {
        const double n = 1.0 / (2 * SIDE + 1);
        double a = s->sum[0][k] * n, b = s->sum[1][k] * n, c = s->sum[2][k] * n;
        const double ridge = .012 * (a + b + c) + 1e-12;
        a += ridge; b += ridge; c += ridge;
        const double dr = s->sum[3][k] * n, di = s->sum[4][k] * n;
        const double er = s->sum[5][k] * n, ei = s->sum[6][k] * n;
        const double gr = s->sum[7][k] * n, gi = s->sum[8][k] * n;
        const double hr = er * gr + ei * gi - dr * c, hh = ei * gr - er * gi - di * c;
        const double kr = dr * gr - di * gi - er * b, ki = dr * gi + di * gr - ei * b;
        const double lr = dr * er + di * ei - a * gr, li = dr * ei - di * er - a * gi;
        const double w[3][2] = {
            { b * c - gr * gr - gi * gi + hr + kr, hh + ki },
            { a * c - er * er - ei * ei + hr + lr, li - hh },
            { a * b - dr * dr - di * di + kr + lr, -ki - li }
        };
        double all = w[0][0] + w[1][0] + w[2][0], yr = 0.0, yi = 0.0;
        if (!isfinite(all) || all < 1e-27) all = 1e-27;
        for (int m = 0; m < 3; ++m) {
            const float * z = s->z[r][m][k];
            yr += w[m][0] * z[0] + w[m][1] * z[1];
            yi += w[m][0] * z[1] - w[m][1] * z[0];
        }
        double off = 0.0, mid = 0.0;
        for (int j = -POST; j <= POST; ++j) {
            const int64_t q = clamp_idx(t + j, total) % RING;
            off += s->off[q][k];
            mid += s->mid[q][k];
        }
        off *= .2 / s->scale[k];
        mid *= .2;
        double g = 1.0 - 1.65 * off / (mid + off + 1e-12);
        if (!isfinite(g) || g < 0.0) g = 0.0;
        g = sqrt(.09 + .91 * g * g) / all;
        y[k][0] = isfinite(yr * g) ? yr * g : 0.0;
        y[k][1] = isfinite(yi * g) ? yi * g : 0.0;
        if (k > 80 && k < 224) hi += y[k][0] * y[k][0] + y[k][1] * y[k][1];
    }
    // Silent frames carry no evidence of a voice. Two equal noise floors give a misleading 0 dB.
    if (s->raw[r] > 0.0f && isfinite(s->raw[r]) && isfinite(hi)) {
        const double left = SEAT_DB_COEF * log((hi + 1e-12) / ((double) s->raw[r] + 1e-12));
        if (isfinite(left)) {
            const double bin = floor((left + 80.0) * 20.0);
            const int    h   = bin < 0.0 ? 0 : bin >= (double) HIST ? HIST - 1 : (int) bin;
            s->hist[h]++;
            s->held++;
        }
    }
    y[0][1] = y[N / 2][1] = 0.0;
    for (int k = 1; k < N / 2; ++k) { y[N - k][0] = y[k][0]; y[N - k][1] = -y[k][1]; }
    fft(s, y, 1);
    for (int i = 0; i < N; ++i) {
        s->ola[i] += y[i][0] * .5 * s->win[i];
        s->nrm[i] += s->win2[i];
    }
    int w = 0;
    if (t >= 2) {
        for (int i = 0; i < HOP && s->given < s->got; ++i, ++s->given) {
            const float val = (float) (s->ola[i] / (s->nrm[i] > 1e-10 ? s->nrm[i] : 1.0));
            out[w++] = isfinite(val) ? val : 0.0f;
        }
    }
    memmove(s->ola, s->ola + HOP, (N - HOP) * sizeof(double));
    memmove(s->nrm, s->nrm + HOP, (N - HOP) * sizeof(double));
    memset(s->ola + N - HOP, 0, HOP * sizeof(double));
    memset(s->nrm + N - HOP, 0, HOP * sizeof(double));
    s->done++;
    return w;
}

static int step_one(ore_seat * s, float * out) {
    window_in(s);
    const int64_t never = (int64_t) 1 << 40;
    const int64_t u     = s->frames - 1 - MED;
    if (u < 0) return 0;
    weigh(s, u, never);
    return u - SIDE < 0 ? 0 : window_out(s, u - SIDE, never, out);
}

int ore_seat_push(ore_seat * s, const float * const mic[3], int n, float * out) {
    if (!s || !mic || !mic[0] || !mic[1] || !mic[2] || !out || n <= 0) return 0;
    int w = 0;
    for (int i = 0; i < n;) {
        int m = N - s->fill;
        if (m > n - i) m = n - i;
        for (int c = 0; c < 3; ++c) {
            float * dst = s->in[c] + s->fill;
            const float * src = mic[c] + i;
            for (int k = 0; k < m; ++k) dst[k] = isfinite(src[k]) ? src[k] : 0.0f;
        }
        s->fill += m;
        s->got  += m;
        i       += m;
        if (s->fill == N) {
            w += step_one(s, out + w);
            for (int c = 0; c < 3; ++c) memmove(s->in[c], s->in[c] + HOP, (N - HOP) * sizeof(float));
            s->fill = N - HOP;
        }
    }
    return w;
}

int ore_seat_flush(ore_seat * s, float * out) {
    if (!s || !out || s->given == s->got) return 0;
    int w = 0;
    const int64_t total   = (s->got + HOP - 1) / HOP + 1;
    const int64_t weighed = s->frames - MED > 0 ? s->frames - MED : 0;
    int64_t u = weighed;
    while (s->frames < total) {
        for (int c = 0; c < 3; ++c) memset(s->in[c] + s->fill, 0, (size_t) (N - s->fill) * sizeof(float));
        window_in(s);
        for (int c = 0; c < 3; ++c) memmove(s->in[c], s->in[c] + HOP, (N - HOP) * sizeof(float));
        s->fill = N - HOP;
        for (; u < s->frames - MED; ++u) {
            weigh(s, u, total);
            if (u - SIDE >= 0) w += window_out(s, u - SIDE, total, out + w);
        }
    }
    for (; u < total; ++u) {
        weigh(s, u, total);
        if (u - SIDE >= 0) w += window_out(s, u - SIDE, total, out + w);
    }
    while (s->done < total) w += window_out(s, s->done, total, out + w);
    while (s->given < s->got) {
        for (int i = 0; i < HOP && s->given < s->got; ++i, ++s->given) {
            const float val = (float) (s->ola[i] / (s->nrm[i] > 1e-10 ? s->nrm[i] : 1.0));
            out[w++] = isfinite(val) ? val : 0.0f;
        }
        memmove(s->ola, s->ola + HOP, (N - HOP) * sizeof(double));
        memmove(s->nrm, s->nrm + HOP, (N - HOP) * sizeof(double));
        memset(s->ola + N - HOP, 0, HOP * sizeof(double));
        memset(s->nrm + N - HOP, 0, HOP * sizeof(double));
    }
    return w;
}

float ore_seat_left(const ore_seat * s) {
    if (!s || !s->held) return -80.0f;
    double want = .9 * (double) (s->held - 1), seen = 0.0;
    for (int i = 0; i < HIST; ++i) {
        if (seen + (double) s->hist[i] > want) return (float) (-80.0 + (i + .5) / 20.0);
        seen += (double) s->hist[i];
    }
    return 20.0f;
}
