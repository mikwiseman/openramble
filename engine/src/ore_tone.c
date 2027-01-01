/* ore_tone.c - How a take was said: whispered parts, and the numbers behind them.
   Plain C99. One context per take, in memory the caller owns. Only the math and
   memory functions that engine/scripts/check-symbols.sh allows.
   Only the Mac app uses it, so core/ramble-engine/build.rs leaves it out. */
#include "ore_tone.h"
#include <math.h>
#include <string.h>

/* All decision cutoffs for ore_tone_marks and whisper detection.
   Signal estimation and quality checks are independent of marks. */
static const struct {
    float pitch_ok, voice_ok, effort_ok, time_ok;
    int min_takes;
    float whisper_min, whisper_ok;
    float quiet_db, quiet_st, loud_db, loud_st, shout_db, shout_st;
    float slow_ratio, fast_ratio;
    int min_words;
    float pause_ms, rise_st, rise_ok, tremble_min, tremble_ok;
    float stress_db, stress_st, stress_length, local_ok;
    /* Whisper acoustic and stretch rules */
    float w_hi_rise_db, w_hp_r_max, w_hp_r_low, w_env_r_max, w_env_r_low;
    float w_raw_r_max, w_lo_excess_db;
    float w_div_rms_min, w_div_share_min, w_div_fl_eps, w_tilt_min_db, w_level_drop_db;
    float w_pause_floor_db, w_act_gate_min_db, w_low_snr_drop_db;
    float w_agc_top_min, w_agc_sp_flat, w_agc_sp_spike, w_agc_hi_flat;
    int w_min_pause, w_min_whole_ms, w_min_stretch_ms;
    int w_min_whole_act, w_min_stretch_act;
    float w_min_act_share, w_dp_switch;
} cut = {
    .72f, .72f, .46f, .72f, 10,
    .95f, .85f,
    -6.5f, -3.f, 6.5f, 3.f, 9.f, 9.f,
    .55f, 1.8f, 5,
    1600.f, 9.f, .82f, .80f, .72f,
    9.f, 6.f, 1.95f, .54f,
    4.0f, .74f, .61f, .655f, .55f,
    .72f, 5.0f,
    2.2f, .18f, .25f, -13.0f, 8.0f,
    3.5f, 3.5f, 4.0f,
    17.0f, 2.2f, 14.5f, 2.3f,
    10, 800, 1500,
    50, 60,
    .22f, 24.0f
};

#define PI 3.14159265358979323846
enum { WIN = 640, HOP = 160, FFT = 512, DOWN = 160 };
enum { FLAG_BP0 = 1u, FLAG_BP1 = 2u, FLAG_PAUSE = 4u, FLAG_WHISP = 8u };

/* 4th-order Butterworth high-pass at 300 Hz, fs = 16000 Hz (b0,b1,b2,a1,a2). */
static const double hp300_sos[2][5] = {
    {0.85724608479567443, -1.7144921695913489, 0.85724608479567443,
     -1.791587696777784, 0.80409284398316272},
    {1.0, -2.0, 1.0, -1.9006465638071277, 0.91391293369153392}
};

/* 4th-order Butterworth band-pass at 700..3500 Hz, fs = 16000 Hz (4 biquads). */
static const double bp700_sos[4][5] = {
    {0.030485269849154176, 0.060970539698308353, 0.030485269849154176,
     -0.53420455345007334, 0.17374805192609732},
    {1.0, 2.0, 1.0, -1.4545097293416649, 0.55818047845507457},
    {1.0, -2.0, 1.0, -0.34849651436720536, 0.57389077848980974},
    {1.0, -2.0, 1.0, -1.7827911543085762, 0.85635433461383204}
};

typedef struct {
    float db, f0, r, quality, tilt, formant, air, bass, purity, treble;
    float hp_db, lo_db, sp_db, hi_db, mid_p, hi_p, hp_r, env_r, hp_purity;
    float m8[8];
    float scratch;
    int active;
    uint8_t flags, pad[3];
} frame;

struct ore_tone {
    size_t limit, samples, count, span_cap, span_count;
    int fill, done, invalid;
    float gate, clean, band, modulation, anchor, contrast, speech_db;
    double hp_z[2][2], bp_z[4][2];
    ore_tone_span *spans;
    float buf[WIN], hp_buf[WIN], env_buf[WIN];
    float win[FFT], cs[FFT/2], sn[FFT/2];
    int rev[FFT];
    frame frames[];
};

static float limit(float a, float b, float x) { return x < a ? a : x > b ? b : x; }
static float unit(float x) { return limit(0.f, 1.f, x); }
static float minf(float a, float b) { return a < b ? a : b; }
static float maxf(float a, float b) { return a > b ? a : b; }
/* log10 and log2 by way of log, the only one of them the engine may ask for. */
static float db(float p) { return 10.f * (float)(log((double)(p + 1.e-30f)) * 0.43429448190325182765); }
static float st(float a, float b) { return 12.f * (float)(log((double)(a/b)) * 1.44269504088896340736); }
static ore_tone_value val(float x, float q) {
    ore_tone_value v;
    v.value = x;
    v.confidence = unit(q);
    return v;
}

static double biquad(const double (*sos)[5], int sections, double (*z)[2], double x) {
    int s;
    for (s = 0; s < sections; ++s) {
        double y = sos[s][0] * x + z[s][0];
        z[s][0] = sos[s][1] * x - sos[s][3] * y + z[s][1];
        z[s][1] = sos[s][2] * x - sos[s][4] * y;
        x = y;
    }
    return x;
}

static size_t align8(size_t x) { return (x + 7u) & ~(size_t)7u; }

static size_t spans_offset(size_t n_frames) {
    return align8(sizeof(ore_tone) + n_frames * sizeof(frame));
}

size_t ore_tone_bytes(size_t samples) {
    size_t n = samples / HOP + (samples % HOP != 0);
    size_t ns = n / 150 + 2;
    size_t off, span_bytes;
    if (samples > INT32_MAX || n > (SIZE_MAX - sizeof(ore_tone) - 8) / sizeof(frame))
        return 0;
    off = spans_offset(n);
    if (ns > (SIZE_MAX - off) / sizeof(ore_tone_span)) return 0;
    span_bytes = ns * sizeof(ore_tone_span);
    return off + span_bytes;
}

ore_tone *ore_tone_start(void *memory, size_t bytes, size_t samples) {
    ore_tone *t = (ore_tone *)memory;
    size_t need = ore_tone_bytes(samples);
    size_t n = samples / HOP + (samples % HOP != 0);
    size_t off;
    int i, j;
    if (!t || !need || bytes < need) return NULL;
    memset(t, 0, sizeof(*t));
    off = spans_offset(n);
    t->limit = samples;
    t->fill = (WIN - HOP) / 2;
    t->spans = (ore_tone_span *)((char *)memory + off);
    t->span_cap = n / 150 + 2;
    for (i = 0; i < FFT; ++i) {
        int rev = 0;
        for (j = 1; j < FFT; j *= 2) rev = 2 * rev + !!(i & j);
        t->rev[i] = rev;
        t->win[i] = (float)(.5 - .5 * cos(2 * PI * i / FFT));
        if (i < FFT / 2) {
            t->cs[i] = (float)cos(2 * PI * i / FFT);
            t->sn[i] = (float)-sin(2 * PI * i / FFT);
        }
    }
    return t;
}

static void fft512(const ore_tone *t, const float *x, float mean, float *re, float *im) {
    int i, m, j;
    for (i = 0; i < FFT; ++i) {
        re[t->rev[i]] = (x[i + (WIN - FFT) / 2] - mean) * t->win[i];
        im[i] = 0.f;
    }
    for (m = 1; m < FFT; m *= 2) {
        int step = FFT / (m * 2);
        for (i = 0; i < FFT; i += m * 2) {
            for (j = 0; j < m; ++j) {
                int a = i + j, b = a + m, k = j * step;
                float r = t->cs[k] * re[b] - t->sn[k] * im[b];
                float v = t->sn[k] * re[b] + t->cs[k] * im[b];
                re[b] = re[a] - r; im[b] = im[a] - v;
                re[a] += r; im[a] += v;
            }
        }
    }
}

/* Log ratios of Hann-windowed band powers on raw input. */
static void spectrum(const ore_tone *t, const float *x, float mean, frame *f) {
    float re[FFT], im[FFT];
    float bands[5] = {0}, sum, peak = 0, floor_p, treble = 0, lo = 0;
    int i;
    fft512(t, x, mean, re, im);
    /* 62.5, 281, 437.5, 1250, 4000, 8000 Hz */
    for (i = 2; i < FFT / 2; ++i) {
        float p = re[i] * re[i] + im[i] * im[i];
        if (p > peak) peak = p;
        if (i >= 168) treble += p;
        if (i < 10) lo += p; /* 62.5..312.5 Hz */
        bands[i < 9 ? 0 : i < 14 ? 1 : i < 40 ? 2 : i < 128 ? 3 : 4] += p;
    }
    sum = bands[0] + bands[1] + bands[2] + bands[3] + bands[4];
    floor_p = sum * 1.e-9f + 1.e-25f;
    f->tilt = db(bands[3] + floor_p) - db(bands[0] + bands[1] + bands[2] + floor_p);
    f->formant = db(bands[2] + floor_p) - db(bands[0] + bands[1] + floor_p);
    f->treble = treble / (sum + floor_p);
    f->air = bands[4] / (sum + floor_p);
    f->bass = bands[0] / (sum + floor_p);
    f->purity = peak / (sum + floor_p);
    f->lo_db = db(lo + 1.e-24f);
}

/* Band powers and 8-band linear profile on 300 Hz high-passed input. */
static void hp_spectrum(const ore_tone *t, const float *x, float mean, frame *f) {
    float re[FFT], im[FFT];
    float mid_p = 0, hi_p = 0, sp_p = 0, peak = 0, tot8 = 0;
    float m8[8] = {0};
    int i, g;
    fft512(t, x, mean, re, im);
    for (i = 10; i < 194; ++i) {
        float p = re[i] * re[i] + im[i] * im[i];
        if (p > peak) peak = p;
        if (i < 40) mid_p += p;
        if (i >= 16 && i <= 192) sp_p += p;
        if (i >= 48 && i <= 192) hi_p += p;
        m8[(i - 10) / 23] += p;
    }
    f->mid_p = mid_p;
    f->hi_p = hi_p;
    f->sp_db = db(sp_p + 1.e-24f);
    f->hi_db = db(hi_p + 1.e-24f);
    for (g = 0; g < 8; ++g) {
        f->m8[g] = m8[g];
        tot8 += m8[g];
    }
    f->hp_purity = peak / (tot8 + 1.e-24f);
}

/* Low-pass and decimate to 4 kHz. Search normalized correlation peaks at
   60..500 Hz, discount long lags, then refine by parabolic interpolation. */
static float autocorr_pitch(const float *x, float mean, float *f0_out) {
    /* 21-tap Hamming-windowed sinc, 1200 Hz cutoff. */
    static const float h[] = {
        -.00260128f, -.00330004f, -.00401008f, -.00195921f, .00666270f,
        .02483169f, .05273784f, .08675321f, .11997490f, .14429618f, .15322818f
    };
    enum { N = DOWN - 5 };
    float y[N], corr[69], best = 0, best_r = 0;
    int i, k;
    float a = 0, b = 0;
    if (f0_out) *f0_out = 0;
    for (i = 0; i < N; ++i) {
        const float *s = x + 4 * i;
        float z = s[10] * h[10];
        for (k = 0; k < 10; ++k) z += (s[k] + s[20 - k]) * h[k];
        y[i] = z - mean;
        a += y[i] * y[i];
    }
    if (a < 1.e-17f) return 0;
    b = a;
    for (k = 1; k <= 68; ++k) {
        int len = N - k;
        float prod = 0;
        a -= y[len] * y[len];
        b -= y[k - 1] * y[k - 1];
        if (k < 7) continue;
        for (i = 0; i < len; ++i) prod += y[i] * y[i + k];
        corr[k] = a > 1.e-17f && b > 1.e-17f ? limit(-1.f, 1.f, prod / sqrtf(a * b)) : 0;
    }
    for (k = 8; k <= 67; ++k) {
        float l = corr[k - 1], c = corr[k], r = corr[k + 1];
        if (c >= l && c > r && c > 0) {
            float offset = limit(-.5f, .5f, (r - l) * .5f / ((c - l) + (c - r) + 1.e-8f));
            float peak = unit(c + .25f * (r - l) * offset);
            float score = peak - .003f * (k - 8);
            if (score > best) {
                best = score;
                best_r = peak;
                if (f0_out) *f0_out = peak >= .58f ? 4000.f / (k + offset) : 0;
            }
        }
    }
    return best_r;
}

static void emit(ore_tone *t) {
    frame *f = &t->frames[t->count++];
    const float *x = t->buf, *xhp = t->hp_buf, *xenv = t->env_buf;
    float sum = 0, mean, power = 0;
    float hp_sum = 0, hp_mean, hp_power = 0;
    float env_sum = 0, env_mean, env_power = 0;
    int i, bad = 0;
    memset(f, 0, sizeof(*f));
    for (i = 0; i < WIN; ++i) {
        sum += x[i];
        hp_sum += xhp[i];
        env_sum += xenv[i];
    }
    mean = sum / WIN;
    hp_mean = hp_sum / WIN;
    env_mean = env_sum / WIN;
    for (i = 0; i < WIN; ++i) {
        float v = x[i] - mean;
        float hv = xhp[i] - hp_mean;
        float ev = xenv[i] - env_mean;
        if (fabsf(x[i]) >= .9999f) ++bad;
        power += v * v;
        hp_power += hv * hv;
        env_power += ev * ev;
    }
    power /= WIN;
    hp_power /= WIN;
    env_power /= WIN;
    f->db = db(power);
    f->hp_db = db(hp_power);
    f->lo_db = -240.f;
    f->sp_db = -240.f;
    f->hi_db = -240.f;
    if (power > 1.e-16f) {
        f->quality = t->invalid ? 0 : (bad ? unit(.55f - bad * .015f) : 1);
        f->r = autocorr_pitch(x, mean, &f->f0);
        spectrum(t, x, mean, f);
    }
    if (hp_power > 1.e-16f) {
        f->hp_r = autocorr_pitch(xhp, hp_mean, NULL);
        hp_spectrum(t, xhp, hp_mean, f);
    }
    if (env_power > 1.e-16f) {
        f->env_r = autocorr_pitch(xenv, env_mean, NULL);
    }
    memmove(t->buf, t->buf + HOP, (WIN - HOP) * sizeof(float));
    memmove(t->hp_buf, t->hp_buf + HOP, (WIN - HOP) * sizeof(float));
    memmove(t->env_buf, t->env_buf + HOP, (WIN - HOP) * sizeof(float));
    t->fill = WIN - HOP;
    if (t->invalid) --t->invalid;
}

int ore_tone_push(ore_tone *t, const float *x, size_t n) {
    size_t i;
    if (!t || (!x && n)) return ORE_TONE_INVALID;
    if (t->done) return ORE_TONE_FINISHED;
    if (n > t->limit - t->samples) return ORE_TONE_FULL;
    for (i = 0; i < n; ++i) {
        float v = x[i];
        double hp, bp;
        if (!isfinite(v)) {
            v = 0;
            t->invalid = t->fill / HOP + 1;
        }
        v = limit(-1.f, 1.f, v);
        hp = biquad(hp300_sos, 2, t->hp_z, (double)v);
        bp = biquad(bp700_sos, 4, t->bp_z, (double)v);
        t->buf[t->fill] = v;
        t->hp_buf[t->fill] = (float)hp;
        t->env_buf[t->fill] = fabsf((float)bp);
        if (++t->fill == WIN) emit(t);
    }
    t->samples += n;
    return ORE_TONE_OK;
}

/* In-place selection in the dedicated scratch column. Avoid qsort (some
   standard libraries allocate), recursion and take-sized stack storage. */
static float quantile(frame *f, int n, float q) {
    int a = 0, b = n - 1, k = (int)((n - 1) * q + .5f);
    if (!n) return 0;
    while (a < b) {
        int i = a, j = b;
        float p = f[a + (b - a) / 2].scratch;
        while (i <= j) {
            while (f[i].scratch < p) ++i;
            while (f[j].scratch > p) --j;
            if (i <= j) {
                float v = f[i].scratch;
                f[i++].scratch = f[j].scratch;
                f[j--].scratch = v;
            }
        }
        if (k <= j) b = j;
        else if (k >= i) a = i;
        else break;
    }
    return f[k].scratch;
}

static void track(ore_tone *t, int n) {
    frame *f = t->frames;
    int i, reliable = 0;
    for (i = 0; i < n; ++i) {
        if (f[i].f0 && f[i].r > .75f && f[i].db > t->gate + 6.f)
            f[reliable++].scratch = f[i].f0;
    }
    t->anchor = quantile(f, reliable, .5f);
    i = 0;
    while (i < n) {
        int start, length, j, distant;
        if (!f[i].f0) { ++i; continue; }
        start = i++;
        while (i < n && f[i].f0 && fabsf(st(f[i].f0, f[i - 1].f0)) < 2.8f) ++i;
        length = i - start;
        distant = t->anchor && fabsf(st(f[start + length / 2].f0, t->anchor)) > 8.f;
        if (length < (distant ? 13 : 3))
            for (j = start; j < i; ++j) f[j].f0 = 0;
    }
}

static void prepare(ore_tone *t) {
    frame *f = t->frames;
    int i, n = (int)t->count;
    float top, bottom, hi = 0, lo = 0, purity = 0, quality = 0, avg = 0, vary = 0;
    int count = 0;
    for (i = 0; i < n; ++i) f[i].scratch = f[i].db;
    top = quantile(f, n, .93f);
    bottom = quantile(f, n, .10f);
    t->contrast = top - bottom;
    t->gate = limit(-155.f, 0.f, top - limit(15.f, 26.f, t->contrast - 4.f));
    for (i = 0; i < n; ++i) {
        if (f[i].db < t->gate) { f[i].f0 = 0; continue; }
        f[i].active = 1;
        if (f[i].f0 > 505.f || (f[i].tilt > 10 && f[i].r < .85f)) f[i].f0 = 0;
        hi += f[i].treble; lo += f[i].bass; purity += f[i].purity;
        avg += f[i].tilt; vary += f[i].tilt * f[i].tilt;
        quality += f[i].quality;
        ++count;
    }
    if (!count) return;
    track(t, n);
    avg /= count;
    t->modulation = unit((vary / count - avg * avg - 4.f) / 16.f);
    t->band = unit(hi / count / .0008f) * unit(lo / count / .04f);
    t->clean = quality / count * unit((t->contrast - 6.f) / 14.f);
    if (purity / count > .46f) t->clean = 0;
}

static float pitch_q(const frame *f) {
    return f->f0 ? f->quality * unit((f->r - .50f) / .38f) : 0;
}
size_t ore_tone_frames(const ore_tone *t) { return t && t->done ? t->count : 0; }
int ore_tone_frame_at(const ore_tone *t, size_t i, ore_tone_frame *out) {
    const frame *f;
    if (!out || i >= ore_tone_frames(t)) return ORE_TONE_INVALID;
    f = &t->frames[i];
    out->pitch_hz = f->f0; out->confidence = pitch_q(f); out->periodicity = f->r;
    out->level_db = f->db; out->tilt_db = f->tilt; out->formant_db = f->formant;
    out->active = f->active;
    return ORE_TONE_OK;
}
float ore_tone_speech_db(const ore_tone *t) { return t && t->done ? t->speech_db : 0.f; }
size_t ore_tone_spans(const ore_tone *t) { return t && t->done ? t->span_count : 0; }
int ore_tone_span_at(const ore_tone *t, size_t i, ore_tone_span *out) {
    if (!out || i >= ore_tone_spans(t)) return ORE_TONE_INVALID;
    *out = t->spans[i];
    return ORE_TONE_OK;
}

static ore_tone_value ending(frame *f, int n) {
    int i, last = n - 1, first, voiced = 0, gap = 0, group, seen = 0;
    float start = 0, end = 0, weight = 0, prev = 0, variation = 0, delta;
    while (last >= 0 && !f[last].f0) --last;
    first = last + 1;
    for (i = last; i >= 0 && i > last - 24; --i) {
        if (!f[i].f0) { if (++gap > 3) break; continue; }
        if (prev && fabsf(st(prev, f[i].f0)) > 3.f) break;
        if (prev) variation += fabsf(st(prev, f[i].f0));
        prev = f[i].f0;
        weight += pitch_q(f + i);
        first = i;
        gap = 0;
        ++voiced;
    }
    if (voiced < 7 || last < n - 36) return val(0, 0);
    group = voiced / 3;
    for (i = first; i <= last; ++i) if (f[i].f0) {
        if (seen < group) start += f[i].f0;
        if (seen >= voiced - group) end += f[i].f0;
        ++seen;
    }
    delta = st(end, start);
    return val(delta, weight / voiced * unit(voiced / 14.f) *
               unit((fabsf(delta) + 5.f) / (variation + 1.f)));
}

static ore_tone_value wobble(const frame *f, int n) {
    ore_tone_value best = val(0, 0);
    int i = 0;
    while (i < n) {
        int start, j, m, k;
        float mean = 0, slope = 0, norm = 0, energy = 0, peak = 0, q = 0, y[100];
        while (i < n && pitch_q(f + i) < .55f) ++i;
        start = i;
        while (i < n && i < start + 100 && pitch_q(f + i) >= .55f &&
               (i == start || fabsf(st(f[i].f0, f[i - 1].f0)) < 1.6f)) ++i;
        m = i - start;
        if (m < 65) continue;
        for (j = 0; j < m; ++j) {
            float x = j - (m - 1) * .5f;
            y[j] = st(f[start + j].f0, f[start].f0);
            mean += y[j]; slope += x * y[j]; norm += x * x;
            q += pitch_q(f + start + j);
        }
        for (j = 0; j < m; ++j) {
            y[j] -= mean / m + (j - (m - 1) * .5f) * slope / norm;
            energy += y[j] * y[j];
        }
        for (k = 8; k <= 18; ++k) {
            float c = (float)cos(PI * k / 100), s = (float)sin(PI * k / 100);
            float a = 1, b = 0, u = 0, v = 0, p;
            for (j = 0; j < m; ++j) {
                float next = a * c - b * s;
                u += a * y[j]; v += b * y[j];
                b = a * s + b * c; a = next;
            }
            p = 2 * (u * u + v * v) / (m * energy + 1.e-6f);
            if (p > peak) peak = p;
        }
        peak = unit(peak) * unit((sqrtf(energy / m) - .18f) / .5f);
        if (!best.confidence || peak > best.value) best = val(peak, q / m * unit(m / 85.f));
    }
    return best;
}

static void describe(ore_tone *t, int begin, int end, const ore_tone_usual *u, ore_tone_result *o) {
    int i, n = end - begin, active = 0, voiced = 0, strong = 0, irregular = 0, pairs = 0;
    float levels = 0, q = 0, pq = 0, periodic = 0, tilt = 0, formant = 0, air = 0;
    float support, clarity, prev = 0, low, high, mid, spectral, span_q;
    float bandwidth = t->clean > 0 && t->modulation > .1f ? .5f + .5f * t->band : 1;
    frame *f = t->frames + begin;
    memset(o, 0, sizeof(*o));
    if (n <= 0) return;
    for (i = 0; i < n; ++i) {
        if (!f[i].active) { prev = 0; continue; }
        levels += f[i].db; periodic += f[i].r;
        q += f[i].quality;
        ++active;
        if (f[i].f0) {
            f[voiced++].scratch = f[i].f0;
            pq += pitch_q(f + i);
            if (prev) {
                ++pairs;
                if (fabsf(st(f[i].f0, prev)) > 1.3f) ++irregular;
            }
            if (f[i].db > t->gate + 9.f) {
                tilt += f[i].tilt; formant += f[i].formant; air += f[i].air;
                ++strong;
            }
        }
        prev = f[i].f0;
    }
    o->active_share = val((float)active / n, unit(n / 8.f) * .6f);
    if (!active) return;
    q /= active;
    support = unit(active / 12.f) * q;
    clarity = support * t->clean;
    o->level_db = val(levels / active, support);
    o->periodicity = val(periodic / active, support * .65f);
    o->voiced_share = val((float)voiced / active, support * .85f * bandwidth);
    if (voiced >= 4 && pq >= 3 && o->voiced_share.value > .18f && t->clean > .15f)
        o->voice = ORE_TONE_VOICE;
    if (!voiced) return;
    pq = pq / voiced * unit(voiced / 8.f);
    low = quantile(f, voiced, .10f);
    high = quantile(f, voiced, .90f);
    mid = quantile(f, voiced, .50f);
    pq *= bandwidth;
    o->pitch_hz = val(mid, pq);
    span_q = pq * unit(voiced / 20.f) * unit((15.f - st(high, low)) / 5.f);
    o->low_hz = val(low, span_q);
    o->high_hz = val(high, o->low_hz.confidence);
    o->range_st = val(st(high, low), o->low_hz.confidence);
    o->end_st = ending(f, n);
    o->end_st.confidence *= bandwidth;
    o->trembling = wobble(f, n);
    o->trembling.confidence *= bandwidth;
    if (pairs && t->anchor) {
        float ref = u && u->pitch_hz > 0 && isfinite(u->pitch_hz) ? u->pitch_hz : t->anchor;
        float low_pitch = unit((st(ref, low) - 1) / 5.f);
        o->creak = val(low_pitch * unit(6.f * irregular / pairs), .4f * clarity * unit(pairs / 20.f));
    }
    if (!strong) return;
    tilt /= strong; formant /= strong; air /= strong;
    spectral = .62f * unit(strong / 18.f) * t->band * clarity * unit((t->contrast - 16.f) / 10.f);
    o->tilt_db = val(tilt, spectral);
    o->formant_db = val(formant, spectral);
    o->effort_db = val(.65f * tilt + .35f * formant, spectral);
    o->breathiness = val(sqrtf(unit(air / .04f) * unit((1 - periodic / active) / .45f)), .4f * spectral);
}

/* Mean-centered floor-subtracted 8-band log profile for one frame. */
static void band_z(const frame *f, const float fl_m8[8], float z[8]) {
    float e[8], tot = 0, zmean = 0;
    int g;
    for (g = 0; g < 8; ++g) {
        e[g] = f->m8[g] > fl_m8[g] ? f->m8[g] - fl_m8[g] : 0.f;
        tot += e[g];
    }
    for (g = 0; g < 8; ++g) {
        z[g] = db(e[g] + cut.w_div_fl_eps * fl_m8[g] + tot * 1.e-5f + 1.e-24f);
        zmean += z[g];
    }
    zmean *= .125f;
    for (g = 0; g < 8; ++g) z[g] -= zmean;
}

/* 8-band spectral diversity after removing the room floor and dominant direction. */
static void div8(const frame *f, int a, int b, float fl_sp, float fl_hi,
                 const float fl_m8[8], float gate, float *rms_out, float *share_out) {
    float mean[8] = {0}, cov[8][8], v[8], w[8];
    float tr = 0, lam = 0, rem;
    int i, g, h, iter, cnt = 0;
    *rms_out = 0;
    *share_out = 0;
    for (i = a; i < b; ++i) {
        float exc = maxf(f[i].sp_db - fl_sp, f[i].hi_db - fl_hi);
        float z[8];
        if (exc < gate || f[i].quality < .5f) continue;
        band_z(&f[i], fl_m8, z);
        for (g = 0; g < 8; ++g) mean[g] += z[g];
        ++cnt;
    }
    if (cnt < 10) return;
    for (g = 0; g < 8; ++g) mean[g] /= cnt;
    memset(cov, 0, sizeof(cov));
    for (i = a; i < b; ++i) {
        float exc = maxf(f[i].sp_db - fl_sp, f[i].hi_db - fl_hi);
        float z[8];
        if (exc < gate || f[i].quality < .5f) continue;
        band_z(&f[i], fl_m8, z);
        for (g = 0; g < 8; ++g) z[g] -= mean[g];
        for (g = 0; g < 8; ++g)
            for (h = g; h < 8; ++h)
                cov[g][h] += z[g] * z[h];
    }
    for (g = 0; g < 8; ++g) {
        for (h = g; h < 8; ++h) {
            cov[g][h] /= cnt;
            cov[h][g] = cov[g][h];
        }
        tr += cov[g][g];
        v[g] = .35355339f; /* 1 / sqrt(8) */
    }
    if (tr <= 1.e-10f) return;
    for (iter = 0; iter < 16; ++iter) {
        float norm = 0;
        for (g = 0; g < 8; ++g) {
            float s = 0;
            for (h = 0; h < 8; ++h) s += cov[g][h] * v[h];
            w[g] = s;
            norm += s * s;
        }
        if (norm <= 1.e-20f) break;
        norm = sqrtf(norm);
        for (g = 0; g < 8; ++g) v[g] = w[g] / norm;
    }
    for (g = 0; g < 8; ++g) {
        float s = 0;
        for (h = 0; h < 8; ++h) s += cov[g][h] * v[h];
        lam += v[g] * s;
    }
    rem = tr > lam ? tr - lam : 0.f;
    *rms_out = sqrtf(rem * .125f);
    *share_out = rem / tr;
}

static int verify_span(ore_tone *t, int a, int b, int is_whole,
                       float fl_sp, float fl_hi, float fl_lo,
                       float fl_mid_p, float fl_hi_p,
                       const float fl_m8[8], float take_sp_top,
                       const ore_tone_word *words, size_t nw,
                       const ore_tone_usual *u, ore_tone_span *out) {
    frame *f = t->frames;
    int i, m = b - a, n_act = 0;
    int dur_ms = m * 10;
    float top_e, sp_top_e, gate, hi_p90, hi_p10, hi_rise;
    float snr_s, hp_max, env_max;
    float hp90, env90, lo_ex, raw90, d_rms, d_share, ex_tilt;
    float lvl_sum = 0, q_sum = 0, pur_sum = 0, lvl;
    int first_w = 0, w_cnt = 0;
    size_t k;

    if (m <= 0) return 0;
    if (is_whole ? dur_ms < cut.w_min_whole_ms : dur_ms < cut.w_min_stretch_ms)
        return 0;

    for (i = 0; i < m; ++i) f[a + i].scratch = f[a + i].sp_db - fl_sp;
    sp_top_e = quantile(f + a, m, .93f);

    /* A low-SNR partial stretch inside a spoken take must actually be quieter
       than the spoken take itself; otherwise it is ordinary speech near the room floor. */
    if (!is_whole && sp_top_e < 13.f && take_sp_top - sp_top_e < cut.w_low_snr_drop_db)
        return 0;

    for (i = 0; i < m; ++i)
        f[a + i].scratch = maxf(f[a + i].sp_db - fl_sp, f[a + i].hi_db - fl_hi);
    top_e = quantile(f + a, m, .93f);
    gate = maxf(cut.w_act_gate_min_db, top_e - 15.f);

    /* Reject AGC-boosted flat room tails glued to a brief spoken edge word.
       Use sp_db (500-6000 Hz) and hi_db (1500-6000 Hz) so <200 Hz hum cannot mimic a flat floor. */
    if (!is_whole && top_e >= cut.w_agc_top_min) {
        float sp20, sp50, sp95, hi20, hi50;
        for (i = 0; i < m; ++i) f[a + i].scratch = f[a + i].sp_db;
        sp20 = quantile(f + a, m, .20f);
        sp50 = quantile(f + a, m, .50f);
        sp95 = quantile(f + a, m, .95f);
        for (i = 0; i < m; ++i) f[a + i].scratch = f[a + i].hi_db;
        hi20 = quantile(f + a, m, .20f);
        hi50 = quantile(f + a, m, .50f);
        if (sp50 - sp20 <= cut.w_agc_sp_flat && sp95 - sp50 >= cut.w_agc_sp_spike &&
            hi50 - hi20 <= cut.w_agc_hi_flat)
            return 0;
    }

    for (i = a; i < b; ++i) {
        float exc = maxf(f[i].sp_db - fl_sp, f[i].hi_db - fl_hi);
        if (exc >= gate && f[i].quality >= .5f) {
            lvl_sum += f[i].hp_db;
            q_sum += f[i].quality;
            pur_sum += f[i].hp_purity;
            ++n_act;
        }
    }
    if (n_act < (is_whole ? cut.w_min_whole_act : cut.w_min_stretch_act))
        return 0;
    if ((float)n_act / m < cut.w_min_act_share) return 0;
    if (q_sum / n_act < .7f || pur_sum / n_act > .46f) return 0;

    for (i = 0; i < m; ++i) f[a + i].scratch = f[a + i].hi_db;
    hi_p90 = quantile(f + a, m, .90f);
    hi_p10 = minf(quantile(f + a, m, .10f), fl_hi);
    hi_rise = hi_p90 - hi_p10;
    if (hi_rise < cut.w_hi_rise_db) return 0;

    /* Periodicity checks on locally active frames; tighten smoothly at low SNR
       where uncorrelated room noise compresses autocorrelation for voiced speech too. */
    snr_s = unit((sp_top_e - 6.f) / 14.f);
    hp_max = cut.w_hp_r_low + (cut.w_hp_r_max - cut.w_hp_r_low) * snr_s;
    env_max = cut.w_env_r_low + (cut.w_env_r_max - cut.w_env_r_low) * snr_s;

    n_act = 0;
    for (i = a; i < b; ++i) {
        float exc = maxf(f[i].sp_db - fl_sp, f[i].hi_db - fl_hi);
        if (exc >= gate && f[i].quality >= .5f) f[a + n_act++].scratch = f[i].hp_r;
    }
    hp90 = quantile(f + a, n_act, .90f);
    if (hp90 > hp_max) return 0;

    n_act = 0;
    for (i = a; i < b; ++i) {
        float exc = maxf(f[i].sp_db - fl_sp, f[i].hi_db - fl_hi);
        if (exc >= gate && f[i].quality >= .5f) f[a + n_act++].scratch = f[i].env_r;
    }
    env90 = quantile(f + a, n_act, .90f);
    if (env90 > env_max) return 0;

    n_act = 0;
    for (i = a; i < b; ++i) {
        float exc = maxf(f[i].sp_db - fl_sp, f[i].hi_db - fl_hi);
        if (exc >= gate && f[i].quality >= .5f) f[a + n_act++].scratch = f[i].lo_db;
    }
    lo_ex = quantile(f + a, n_act, .50f) - fl_lo;
    if (lo_ex >= cut.w_lo_excess_db) {
        n_act = 0;
        for (i = a; i < b; ++i) {
            float exc = maxf(f[i].sp_db - fl_sp, f[i].hi_db - fl_hi);
            if (exc >= gate && f[i].quality >= .5f) f[a + n_act++].scratch = f[i].r;
        }
        raw90 = quantile(f + a, n_act, .90f);
        if (raw90 > cut.w_raw_r_max) return 0;
    }

    div8(f, a, b, fl_sp, fl_hi, fl_m8, gate, &d_rms, &d_share);
    if (d_rms < cut.w_div_rms_min || d_share < cut.w_div_share_min) return 0;

    n_act = 0;
    for (i = a; i < b; ++i) {
        float exc = maxf(f[i].sp_db - fl_sp, f[i].hi_db - fl_hi);
        if (exc >= gate && f[i].quality >= .5f) {
            float eh = f[i].hi_p > fl_hi_p ? f[i].hi_p - fl_hi_p : 0.f;
            float em = f[i].mid_p > fl_mid_p ? f[i].mid_p - fl_mid_p : 0.f;
            f[a + n_act++].scratch = db(eh + 1.e-24f) - db(em + 1.e-24f);
        }
    }
    ex_tilt = quantile(f + a, n_act, .50f);
    if (ex_tilt < cut.w_tilt_min_db) return 0;

    lvl = lvl_sum / n_act;
    if (u && u->takes >= cut.min_takes && isfinite(u->level_db) && u->level_db < 0.f) {
        if (lvl > u->level_db - cut.w_level_drop_db) return 0;
    }

    out->start_ms = a * 10;
    out->end_ms = b * 10;
    if (out->end_ms > (int32_t)((t->samples + 15) / 16))
        out->end_ms = (int32_t)((t->samples + 15) / 16);
    for (k = 0; k < nw; ++k) {
        if (words[k].letters > 0 && words[k].end_ms > words[k].start_ms) {
            int32_t mid = words[k].start_ms + (words[k].end_ms - words[k].start_ms) / 2;
            if (mid >= out->start_ms && mid <= out->end_ms) {
                if (!w_cnt) first_w = (int)k;
                ++w_cnt;
            }
        }
    }
    out->first_word = first_w;
    out->word_count = w_cnt;
    out->level_db = lvl;
    /* Passed all acoustic and personal-level gates. */
    out->whisper = limit(.95f, 1.f, .95f + .05f *
                         minf(unit((hp_max - hp90) / .20f),
                              unit((env_max - env90) / .15f)));
    out->confidence = limit(.85f, 1.f, .85f + .15f *
                            minf(unit((hi_rise - cut.w_hi_rise_db) / 12.f),
                                 unit((d_rms - cut.w_div_rms_min) / 2.f)));
    return 1;
}

static void find_whispers(ore_tone *t, const ore_tone_word *words, size_t nw,
                          const ore_tone_usual *u, ore_tone_result *take, ore_tone_result *out) {
    frame *f = t->frames;
    int i, j, k, g, n = (int)t->count;
    float fl_sp, fl_hi, fl_lo, fl_mid_p, fl_hi_p, fl_m8[8], top_e, take_sp_top, gate_sp;
    float dp0, dp1, sp_sum = 0;
    int sp_cnt = 0, has_spoken = 0, cur;

    t->span_count = 0;
    t->speech_db = 0.f;
    if (n < 20) return;

    for (i = 0; i < n; ++i) f[i].scratch = f[i].sp_db;
    fl_sp = quantile(f, n, .08f);
    for (i = 0; i < n; ++i) f[i].scratch = f[i].hi_db;
    fl_hi = quantile(f, n, .08f);
    for (i = 0; i < n; ++i) f[i].scratch = f[i].lo_db;
    fl_lo = quantile(f, n, .10f);
    for (i = 0; i < n; ++i) f[i].scratch = f[i].mid_p;
    fl_mid_p = quantile(f, n, .10f);
    for (i = 0; i < n; ++i) f[i].scratch = f[i].hi_p;
    fl_hi_p = quantile(f, n, .10f);
    for (g = 0; g < 8; ++g) {
        for (i = 0; i < n; ++i) f[i].scratch = f[i].m8[g];
        fl_m8[g] = quantile(f, n, .10f);
    }

    /* Compute take speech-band (> 300 Hz) active level for ore_tone_speech_db(). */
    for (i = 0; i < n; ++i) f[i].scratch = f[i].sp_db - fl_sp;
    take_sp_top = quantile(f, n, .93f);
    for (i = 0; i < n; ++i)
        f[i].scratch = maxf(f[i].sp_db - fl_sp, f[i].hi_db - fl_hi);
    top_e = quantile(f, n, .93f);
    gate_sp = maxf(3.5f, top_e - 14.f);
    for (i = 0; i < n; ++i) {
        float exc = maxf(f[i].sp_db - fl_sp, f[i].hi_db - fl_hi);
        if (exc >= gate_sp && f[i].quality >= .5f) {
            sp_sum += f[i].hp_db;
            ++sp_cnt;
        }
    }
    if (sp_cnt >= 4 && top_e >= 3.5f) {
        float lv = sp_sum / sp_cnt;
        t->speech_db = lv < 0.f ? lv : -.01f;
    }

    /* 5-frame (50 ms) smoothed excess speech energy in f[i].scratch. */
    for (i = 0; i < n; ++i) {
        float s = 0;
        for (k = -2; k <= 2; ++k) {
            int idx = i + k < 0 ? 0 : i + k >= n ? n - 1 : i + k;
            s += maxf(f[idx].sp_db - fl_sp, f[idx].hi_db - fl_hi);
        }
        f[i].scratch = s * .2f;
        f[i].flags = 0;
    }

    /* Mark local pause frames: near room floor or deep valley vs both sides. */
    for (i = 0; i < n; ++i) {
        float lmax = 0, rmax = 0, side;
        int la = i > 60 ? i - 60 : 0;
        int rb = i + 61 < n ? i + 61 : n;
        for (k = la; k < i; ++k) if (f[k].scratch > lmax) lmax = f[k].scratch;
        for (k = i + 1; k < rb; ++k) if (f[k].scratch > rmax) rmax = f[k].scratch;
        side = minf(lmax, rmax);
        if (f[i].scratch <= cut.w_pause_floor_db || (side > 10.f && f[i].scratch <= side - 13.f))
            f[i].flags |= FLAG_PAUSE;
    }
    /* Drop short internal dips (< 100 ms); keep leading/trailing pauses. */
    i = 0;
    while (i < n) {
        if (!(f[i].flags & FLAG_PAUSE)) { ++i; continue; }
        j = i;
        while (j < n && (f[j].flags & FLAG_PAUSE)) ++j;
        if (j - i < cut.w_min_pause && i > 0 && j < n) {
            for (k = i; k < j; ++k) f[k].flags &= (uint8_t)~FLAG_PAUSE;
        }
        i = j;
    }

    /* 2-state Viterbi DP (0 = spoken/other, 1 = whispered).
       Transitions are only permitted inside pauses. */
    dp0 = 0.f;
    dp1 = 0.f;
    for (i = 0; i < n; ++i) {
        if (f[i].flags & FLAG_PAUSE) {
            float ndp0, ndp1;
            if (dp0 >= dp1 - cut.w_dp_switch) ndp0 = dp0;
            else { ndp0 = dp1 - cut.w_dp_switch; f[i].flags |= FLAG_BP0; }
            if (dp1 >= dp0 - cut.w_dp_switch) { ndp1 = dp1; f[i].flags |= FLAG_BP1; }
            else ndp1 = dp0 - cut.w_dp_switch;
            dp0 = ndp0;
            dp1 = ndp1;
        } else {
            float raw_r = (f[i].lo_db - fl_lo >= cut.w_lo_excess_db) ? f[i].r : 0.f;
            float v_hp = maxf(f[i].hp_r, raw_r);
            float delta = 0.f;
            f[i].flags |= FLAG_BP1; /* stay in state 1 if in state 1; state 0 stays 0 */
            if (f[i].quality >= .5f) {
                if (v_hp >= .74f || f[i].env_r >= .64f) delta = -3.5f;
                else if (v_hp <= .66f && f[i].env_r <= .58f) delta = 1.0f;
            }
            dp1 += delta;
        }
    }

    /* Backtrack into FLAG_WHISP. */
    cur = dp1 > dp0 ? 1 : 0;
    for (i = n - 1; i >= 0; --i) {
        if (cur) f[i].flags |= FLAG_WHISP;
        cur = cur ? !!(f[i].flags & FLAG_BP1) : !!(f[i].flags & FLAG_BP0);
    }
    for (i = 0; i < n; ++i) {
        if (!(f[i].flags & FLAG_WHISP) && !(f[i].flags & FLAG_PAUSE)) {
            has_spoken = 1;
            break;
        }
    }

    /* Collect and verify candidate whispered stretches. */
    i = 0;
    while (i < n) {
        int a, b, a_edge, b_edge;
        ore_tone_span span;
        if (!(f[i].flags & FLAG_WHISP)) { ++i; continue; }
        j = i;
        while (j < n && (f[j].flags & FLAG_WHISP)) ++j;
        a = i; b = j;
        while (a < b && (f[a].flags & FLAG_PAUSE)) ++a;
        while (b > a && (f[b - 1].flags & FLAG_PAUSE)) --b;
        if (a < b) {
            /* Place interior edges strictly inside the bordering pause (up to 80 ms or half pause). */
            a_edge = a;
            if (a > 0 && (f[a - 1].flags & FLAG_PAUSE)) {
                int ps = a - 1;
                int pad;
                while (ps > 0 && (f[ps - 1].flags & FLAG_PAUSE)) --ps;
                pad = (a - ps) / 2;
                if (pad < 1) pad = 1;
                if (pad > 8) pad = 8;
                a_edge = a - pad;
            }
            b_edge = b;
            if (b < n && (f[b].flags & FLAG_PAUSE)) {
                int pe = b + 1;
                int pad;
                while (pe < n && (f[pe].flags & FLAG_PAUSE)) ++pe;
                pad = (pe - b) / 2;
                if (pad < 1) pad = 1;
                if (pad > 8) pad = 8;
                b_edge = b + pad;
            }
            if (verify_span(t, a_edge, b_edge, !has_spoken,
                            fl_sp, fl_hi, fl_lo, fl_mid_p, fl_hi_p, fl_m8,
                            take_sp_top, words, nw, u, &span)) {
                if (t->span_count < t->span_cap)
                    t->spans[t->span_count++] = span;
                for (k = 0; k < (int)nw; ++k) {
                    if (words[k].letters > 0 && words[k].end_ms > words[k].start_ms) {
                        int32_t mid = words[k].start_ms + (words[k].end_ms - words[k].start_ms) / 2;
                        if (mid >= span.start_ms && mid <= span.end_ms) {
                            out[k].voice = ORE_TONE_WHISPER;
                            out[k].whisper = val(span.whisper, span.confidence);
                        }
                    }
                }
            }
        }
        i = j;
    }

    if (!has_spoken && t->span_count > 0) {
        size_t s;
        float best_w = 0, best_q = 0;
        for (s = 0; s < t->span_count; ++s) {
            if (t->spans[s].confidence > best_q) {
                best_w = t->spans[s].whisper;
                best_q = t->spans[s].confidence;
            }
        }
        take->voice = ORE_TONE_WHISPER;
        take->whisper = val(best_w, best_q);
    }
}

static int first_frame(int ms) { return ms / 10 + (ms % 10 > 5); }
static int letters(const ore_tone_word *w) { return w->letters > 0 ? w->letters : 0; }

static void pause_before(const ore_tone *t, int prev, int start, ore_tone_result *o) {
    int i = first_frame(prev), b = first_frame(start), quiet = 0;
    int gap = start - prev;
    for (; i < b; ++i) if (!t->frames[i].active) ++quiet;
    o->pause_ms = val((float)gap, gap > 50 ? unit(10.f * quiet / (gap - 40)) : .5f);
}

static void timing(const ore_tone *t, const ore_tone_word *w, size_t n,
                   const ore_tone_usual *u, ore_tone_result *take, ore_tone_result *out) {
    size_t i, known = 0, loud = 0;
    double chars = 0, duration = 0;
    float ref = 0, sum = 0;
    for (i = 0; i < n; ++i) {
        int ms = w[i].end_ms - w[i].start_ms;
        if (letters(w + i) && ms > 0) {
            chars += letters(w + i);
            duration += ms;
            ++known;
            out[i].speed_lps = val(1000.f * letters(w + i) / ms, .6f * unit(ms / 160.f));
        }
        if (out[i].level_db.confidence > .25f) { sum += out[i].level_db.value; ++loud; }
        pause_before(t, i ? w[i - 1].end_ms : 0, w[i].start_ms, out + i);
        if (i && out[i].pause_ms.value > take->pause_ms.value) take->pause_ms = out[i].pause_ms;
    }
    if (n > 1 && !take->pause_ms.value) take->pause_ms = val(0, .5f);
    if (duration) {
        float speed = (float)(1000 * chars / duration);
        take->speed_lps = val(speed, unit(known / 6.f) * unit((float)duration / 1400.f) *
                              ((float)known / n) * t->clean);
        if (u && u->takes > 0 && u->speed_lps > .01f && u->speed_lps < 1000.f) {
            ref = u->speed_lps;
            take->length_ratio = val(ref / speed, take->speed_lps.confidence);
        } else ref = speed;
    }
    if (loud > 1) take->relative_db = val(take->level_db.value - sum / loud, .5f * t->clean);
    for (i = 0; i < n; ++i) {
        size_t j, a = i > 3 ? i - 3 : 0, b = n - i > 4 ? i + 4 : n;
        float near = 0, count = 0;
        if (ref > 0 && out[i].speed_lps.confidence) {
            float expected = .7f * letters(w + i) + .3f * (float)(chars / known);
            float ratio = (w[i].end_ms - w[i].start_ms) * .001f * ref / expected;
            out[i].length_ratio = val(ratio, .8f * unit(known / 5.f) * t->clean);
        }
        if (!out[i].level_db.confidence) continue;
        for (j = a; j < b; ++j) if (i != j && out[j].level_db.confidence > .25f) {
            near += out[j].level_db.value; ++count;
        }
        if (count) out[i].relative_db = val(out[i].level_db.value - near / count,
            minf(.56f, out[i].level_db.confidence) * unit(count / 3.f) * t->clean);
    }
}

int ore_tone_finish(ore_tone *t, const ore_tone_word *w, size_t n, const ore_tone_usual *u,
                ore_tone_result *take, ore_tone_result *out) {
    size_t i;
    if (!t || !take || (n && (!w || !out))) return ORE_TONE_INVALID;
    if (t->done) return ORE_TONE_FINISHED;
    for (i = 0; i < n; ++i)
        if (w[i].start_ms < 0 || w[i].end_ms < w[i].start_ms || w[i].letters < 0 ||
            (size_t)w[i].end_ms > (t->samples + 15) / 16 ||
            (i && w[i].start_ms < w[i - 1].end_ms)) return ORE_TONE_INVALID;
    while (t->count < (t->samples + HOP - 1) / HOP) {
        memset(t->buf + t->fill, 0, (WIN - t->fill) * sizeof(float));
        memset(t->hp_buf + t->fill, 0, (WIN - t->fill) * sizeof(float));
        memset(t->env_buf + t->fill, 0, (WIN - t->fill) * sizeof(float));
        emit(t);
    }
    prepare(t);
    describe(t, 0, (int)t->count, u, take);
    for (i = 0; i < n; ++i)
        describe(t, first_frame(w[i].start_ms), first_frame(w[i].end_ms), u, out + i);
    timing(t, w, n, u, take, out);
    find_whispers(t, w, n, u, take, out);
    t->done = 1;
    return ORE_TONE_OK;
}

void ore_tone_marks(const ore_tone_word *w, size_t n, const ore_tone_usual *u,
                ore_tone_result *take, ore_tone_result *out) {
    size_t i;
    int familiar = u && u->takes >= cut.min_takes;
    int has_words = 0;
    if (!take || (n && (!w || !out))) return;
    take->marks = 0;
    for (i = 0; i < n; ++i) {
        out[i].marks = 0;
        if (w[i].letters > 0 && w[i].end_ms > w[i].start_ms) has_words = 1;
    }
    /* Whisper marks require recognised lexical words. */
    if (has_words && take->voice == ORE_TONE_WHISPER &&
        take->whisper.value >= cut.whisper_min &&
        take->whisper.confidence >= cut.whisper_ok)
        take->marks = ORE_TONE_WHISPERED;
    for (i = 0; i < n; ++i) {
        ore_tone_result *r = out + i;
        if (w[i].letters > 0 && w[i].end_ms > w[i].start_ms &&
            r->voice == ORE_TONE_WHISPER &&
            r->whisper.value >= cut.whisper_min &&
            r->whisper.confidence >= cut.whisper_ok)
            r->marks |= ORE_TONE_WHISPERED;
    }
    if (take->voice != ORE_TONE_VOICE) return;
    if (familiar && u->pitch_hz >= 60 && u->pitch_hz <= 505 && isfinite(u->effort_db) &&
        take->voiced_share.confidence >= cut.voice_ok &&
        take->pitch_hz.confidence >= cut.pitch_ok && take->effort_db.confidence >= cut.effort_ok) {
        float d = take->effort_db.value - u->effort_db, p = st(take->pitch_hz.value, u->pitch_hz);
        if (d >= cut.shout_db && p >= cut.shout_st) take->marks |= ORE_TONE_SHOUTED;
        else if (d >= cut.loud_db && p >= cut.loud_st) take->marks |= ORE_TONE_LOUDER;
        else if (d <= cut.quiet_db && p <= cut.quiet_st) take->marks |= ORE_TONE_QUIETER;
    }
    if (familiar && n >= (size_t)cut.min_words && take->length_ratio.confidence >= cut.time_ok) {
        if (take->length_ratio.value >= 1 / cut.slow_ratio) take->marks |= ORE_TONE_SLOWER;
        if (take->length_ratio.value <= 1 / cut.fast_ratio) take->marks |= ORE_TONE_FASTER;
    }
    if (!n && take->end_st.value >= cut.rise_st && take->end_st.confidence >= cut.rise_ok)
        take->marks |= ORE_TONE_RISES;
    if (take->trembling.value >= cut.tremble_min && take->trembling.confidence >= cut.tremble_ok)
        take->marks |= ORE_TONE_TREMBLING;
    for (i = 0; i < n; ++i) {
        ore_tone_result *r = out + i;
        if (i && r->pause_ms.value >= cut.pause_ms && r->pause_ms.confidence >= cut.time_ok &&
            r->level_db.confidence >= cut.voice_ok && out[i - 1].level_db.confidence >= cut.voice_ok)
            r->marks |= ORE_TONE_LONG_PAUSE;
        if (r->voice != ORE_TONE_VOICE || r->pitch_hz.confidence < cut.pitch_ok) continue;
        if (i == n - 1 && r->end_st.value >= cut.rise_st && r->end_st.confidence >= cut.rise_ok)
            r->marks |= ORE_TONE_RISES;
        if (r->relative_db.confidence >= cut.local_ok && r->relative_db.value >= cut.stress_db &&
            r->length_ratio.confidence >= cut.time_ok && r->length_ratio.value >= cut.stress_length &&
            take->pitch_hz.confidence >= cut.pitch_ok && take->pitch_hz.value > 0 &&
            st(r->pitch_hz.value, take->pitch_hz.value) >= cut.stress_st)
            r->marks |= ORE_TONE_STRESSED;
    }
}

/* Mean shares of the eight bands from 312 to 6000 Hz over the voiced frames
   louder than `gate`, in dB. Returns how many frames that were. */
static int shares(const frame *f, int n, float gate, float out[8]) {
    int i, g, count = 0;
    memset(out, 0, 8 * sizeof(float));
    for (i = 0; i < n; ++i) {
        float sum = 1.e-24f;
        if (!f[i].active || !f[i].f0 || f[i].sp_db < gate) continue;
        for (g = 0; g < 8; ++g) sum += f[i].m8[g];
        for (g = 0; g < 8; ++g) out[g] += f[i].m8[g] / sum;
        ++count;
    }
    for (g = 0; g < 8; ++g) out[g] = db(out[g] / (float)(count ? count : 1) + 1.e-6f);
    return count;
}

int ore_tone_numbers(ore_tone *t, float out[ORE_TONE_NUMBERS]) {
    static const float at[4] = {.50f, .10f, .90f, .97f};
    frame *f;
    float bands[8], gate, top, tilt = 0, tilt2 = 0, formant = 0, air = 0, bass = 0, low = 0, level = 0;
    float r = 0, hp_r = 0, tilt_top = 0, slope = 0;
    int i, n, active = 0, voiced = 0, strong = 0, loud = 0;
    if (!t || !out || !t->done) return 0;
    f = t->frames;
    n = (int)t->count;
    for (i = 0; i < n; ++i) if (f[i].active) {
        r += f[i].r; hp_r += f[i].hp_r;
        f[active++].scratch = f[i].sp_db;
    }
    for (i = 0; i < n; ++i) voiced += f[i].active && f[i].f0 > 0;
    if (active < 30 || voiced < 15) return 0;
    gate = quantile(f, active, .5f) - 3.f;
    for (i = 0, voiced = 0; i < n; ++i)
        if (f[i].active && f[i].f0 > 0) f[voiced++].scratch = f[i].sp_db;
    top = quantile(f, voiced, .75f);
    for (i = 0, voiced = 0; i < n; ++i)
        if (f[i].active && f[i].f0 > 0) f[voiced++].scratch = st(f[i].f0, 100.f);
    for (i = 0; i < 4; ++i) out[i] = quantile(f, voiced, at[i]);
    for (i = 0; i < n; ++i) strong += f[i].active && f[i].f0 > 0 && f[i].sp_db >= gate;
    if (strong < 8) gate = -1.e9f;
    strong = shares(f, n, gate, out + 8);
    for (i = 0; i < n; ++i) {
        if (!f[i].active || !f[i].f0) continue;
        if (f[i].sp_db >= top) { tilt_top += f[i].tilt; ++loud; }
        if (f[i].sp_db < gate) continue;
        tilt += f[i].tilt; tilt2 += f[i].tilt * f[i].tilt; formant += f[i].formant;
        air += f[i].air; bass += f[i].bass; low += f[i].lo_db; level += f[i].sp_db;
    }
    tilt /= (float)strong;
    out[4] = tilt;
    out[5] = formant / (float)strong;
    out[6] = db(bass / (float)strong + 1.e-6f);
    out[7] = db(air / (float)strong + 1.e-6f);
    out[16] = tilt_top / (float)loud;
    out[17] = sqrtf(maxf(0.f, tilt2 / (float)strong - tilt * tilt));
    out[18] = r / (float)active;
    out[19] = hp_r / (float)active;
    out[20] = (float)voiced / (float)active;
    shares(f, n, top, bands);
    for (i = 0; i < 8; ++i) slope += ((float)i - 3.5f) * bands[i] / 42.f;
    out[21] = slope;
    out[22] = (low - level) / (float)strong;
    for (i = 0; i < ORE_TONE_NUMBERS; ++i) if (!isfinite(out[i])) return 0;
    return 1;
}
