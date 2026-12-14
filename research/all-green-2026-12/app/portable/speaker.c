/* Fixed, single-thread reference for the pinned 7eab74f3 speaker graph.
   All dimensions below come from model.mil. No graph parser or model copy. */
#include "speaker.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

enum {
    WEIGHT_BYTES = 7243904, FRAMES = 998, BANDS = 80, BINS = 257,
    WINDOW = 160000, MASK = 589, STEPS = 125, DIM = 256,
    PLANE = FRAMES * BANDS * 32, TILE = 32
};

typedef struct { const unsigned char *data, *lut; } Matrix;
typedef struct { Matrix weight; const unsigned char *bias; } Layer;
typedef struct {
    const unsigned char *window;
    Matrix cosine, sine;
    Layer mel, fc, conv[36];
} Model;

static uint32_t u32(const unsigned char *p) {
    uint32_t x;
    memcpy(&x, p, sizeof x);
    return x;
}

static float fp(const unsigned char *p, int i) {
    float x;
    memcpy(&x, p + 4*i, sizeof x);
    return x;
}

static float value(Matrix w, int i) {
    return w.lut ? fp(w.lut, w.data[i]) : fp(w.data, i);
}

/* Never follow a length or offset from the file. Walk the known sizes and
   require each little-endian block header to describe that exact payload. */
typedef struct { const unsigned char *data; size_t pos; int ok; } Reader;

static const unsigned char *block(Reader *r, uint32_t type, uint32_t bytes) {
    if (!r->ok || r->pos + 64 + bytes > WEIGHT_BYTES) {
        r->ok = 0;
        return NULL;
    }
    const unsigned char *h = r->data + r->pos;
    if (u32(h) != 0xDEADBEEFu || u32(h+4) != type || u32(h+8) != bytes ||
        u32(h+12) || u32(h+16) != r->pos + 64 || u32(h+20)) {
        r->ok = 0;
        return NULL;
    }
    r->pos += 64 + ((bytes + 63) / 64) * 64;
    return h + 64;
}

static Matrix palette(Reader *r, int count) {
    Matrix w;
    w.data = block(r, 3, count);
    w.lut = block(r, 2, 256*4);
    return w;
}

static Layer layer(Reader *r, int inputs, int outputs, int kernel) {
    int count = inputs * outputs * kernel * kernel;
    Layer l;
    if (count == 288 || count == 2048) { /* stem and first shortcut */
        l.weight.data = block(r, 2, 4*count);
        l.weight.lut = NULL;
    } else {
        l.weight = palette(r, count);
    }
    l.bias = block(r, 2, outputs*4);
    return l;
}

static const int depth[] = {3, 4, 6, 3};

static int parse(Model *m, const unsigned char *data, size_t size) {
    if (!data || size != WEIGHT_BYTES || sizeof(float) != 4 ||
        u32(data) != 117 || u32(data+4) != 2) return 0;
    Reader r = {data, 64, 1};
    m->fc.bias = block(&r, 2, 4*DIM);
    m->fc.weight = palette(&r, DIM*5120);
    m->window = block(&r, 2, 4*400);
    m->cosine = palette(&r, 512*512);
    m->sine = palette(&r, 512*512);
    m->mel.weight = palette(&r, BANDS*BINS);
    m->mel.bias = block(&r, 2, 4*BANDS);
    int n = 0, inputs = 32;
    m->conv[n++] = layer(&r, 1, inputs, 3);
    for (int s = 0; s < 4; ++s) {
        int outputs = 32 << s;
        for (int b = 0; b < depth[s]; ++b) {
            m->conv[n++] = layer(&r, inputs, outputs, 3);
            m->conv[n++] = layer(&r, outputs, outputs, 3);
            if (inputs != outputs) m->conv[n++] = layer(&r, inputs, outputs, 1);
            inputs = outputs;
        }
    }
    return r.ok && r.pos == size && n == 36;
}

/* The Fourier coefficients themselves were palettized. A textbook FFT
   would not implement this model. Only 400 input columns and 257 real
   spectrum bins survive padding and slicing. Scratch is reused by the stem. */
static void frontend(const Model *m, const float *pcm, size_t samples,
                     float *features, float *scratch) {
    float *mel = scratch + 400*2*BINS;
    for (int k = 0; k < BINS; ++k)
        for (int i = 0; i < 400; ++i) {
            scratch[i*2*BINS+k] = value(m->cosine, k*512+i);
            scratch[i*2*BINS+BINS+k] = value(m->sine, k*512+i);
        }
    for (int i = 0; i < BANDS*BINS; ++i) mel[i] = value(m->mel.weight, i);

    double sums[BANDS] = {0};
    for (int t = 0; t < FRAMES; ++t) {
        float frame[400], spectrum[2*BINS] = {0};
        double sum = 0;
        for (int i = 0; i < 400; ++i) {
            frame[i] = pcm[(t*160+i) % samples] * 32768.0f;
            sum += frame[i];
        }
        float mean = (float)(sum / 400);
        float previous = frame[0] - mean;
        for (int i = 0; i < 400; ++i) {
            float centered = frame[i] - mean;
            float v = (centered - 0.97f*previous) * fp(m->window, i);
            previous = centered;
            for (int j = 0; j < 2*BINS; ++j)
                spectrum[j] += v * scratch[i*2*BINS+j];
        }
        for (int k = 0; k < BINS; ++k) {
            float re = spectrum[k], im = spectrum[k+BINS];
            spectrum[k] = re*re + im*im;
        }
        for (int f = 0; f < BANDS; ++f) {
            float power = fp(m->mel.bias, f);
            for (int k = 0; k < BINS; ++k) power += spectrum[k] * mel[f*BINS+k];
            float log_energy = logf(fmaxf(power, 1.1920928955078125e-7f));
            features[f*FRAMES+t] = log_energy;
            sums[f] += log_energy;
        }
    }
    for (int f = 0; f < BANDS; ++f)
        for (int t = 0; t < FRAMES; ++t)
            features[f*FRAMES+t] -= (float)(sums[f] / FRAMES);
}

/* Activations are [frequency,time,channel]. Unpack only one output tile.
   Original kernels are [output,input,y,x]. All output counts divide by 32.
   A residual may alias its destination, never the convolution input. */
static void conv(const float *x, float *dst, const float *skip, int bands, int frames,
                 int inputs, int outputs, int kernel, int stride, int relu,
                 Layer l, float *tile) {
    int area = kernel*kernel;
    for (int base = 0; base < outputs; base += TILE) {
        float bias[TILE];
        for (int j = 0; j < TILE; ++j) {
            bias[j] = fp(l.bias, base+j);
            for (int c = 0; c < inputs; ++c)
                for (int k = 0; k < area; ++k)
                    tile[(k*inputs+c)*TILE+j] = value(l.weight, ((base+j)*inputs+c)*area+k);
        }
        int p = base;
        for (int f = 0; f < bands; f += stride) {
            for (int t = 0; t < frames; t += stride, p += outputs) {
                float acc[TILE];
                memcpy(acc, bias, sizeof acc);
                for (int y = 0; y < kernel; ++y) {
                    int fy = f + y - kernel/2;
                    if (fy < 0 || fy >= bands) continue;
                    for (int z = 0; z < kernel; ++z) {
                        int tz = t + z - kernel/2;
                        if (tz < 0 || tz >= frames) continue;
                        const float *a = x + (fy*frames+tz)*inputs;
                        const float *w = tile + (y*kernel+z)*inputs*TILE;
                        for (int c = 0; c < inputs; ++c)
                            for (int j = 0; j < TILE; ++j)
                                acc[j] += a[c] * w[c*TILE+j];
                    }
                }
                for (int j = 0; j < TILE; ++j) {
                    float v = acc[j] + (skip ? skip[p+j] : 0);
                    dst[p+j] = relu && v < 0 ? 0 : v;
                }
            }
        }
    }
}

static void resnet(const Model *m, float *a, float *b, float *tile) {
    int f = BANDS, t = FRAMES, c = 32, n = 0;
    conv(a, b, NULL, f, t, 1, c, 3, 1, 1, m->conv[n++], tile);
    for (int s = 0; s < 4; ++s) {
        int channels = 32 << s;
        for (int i = 0; i < depth[s]; ++i) {
            int stride = c == channels ? 1 : 2;
            conv(b, a, NULL, f, t, c, channels, 3, stride, 1, m->conv[n++], tile);
            Layer second = m->conv[n++];
            float *residual = b;
            if (stride == 2) {
                /* After halving both axes there is space for the projected
                   shortcut behind the first activation. Peak 2*40*499*64. */
                int nf = (f+1)/2, nt = (t+1)/2;
                residual = a + nf*nt*channels;
                conv(b, residual, NULL, f, t, c, channels, 1, 2, 0, m->conv[n++], tile);
                f = nf;
                t = nt;
                c = channels;
            }
            conv(a, b, residual, f, t, c, c, 3, 1, 1, second, tile);
        }
    }
}

/* Swift rounds into 589 mask bins, then the graph samples that binary mask
   at floor(i*589/125). Preserve both operations, including the end bin. */
static int mask_span(uint32_t lo, uint32_t hi, int *first, int *last) {
    if (lo >= hi || hi > WINDOW) return 0;
    int start = lo*MASK/WINDOW, end = (hi*MASK+WINDOW-1)/WINDOW;
    *first = (start*STEPS+MASK-1)/MASK;
    *last = (end*STEPS+MASK-1)/MASK;
    return 1;
}

static int build_mask(or_speaker_mask mask, size_t samples, unsigned char *active) {
    if (!mask.bounds || !mask.pairs || mask.pairs > samples) return 0;
    memset(active, 0, STEPS);
    for (size_t i = 0; i < mask.pairs; ++i) {
        int first, last;
        uint32_t lo = mask.bounds[2*i], hi = mask.bounds[2*i+1];
        if (hi > samples || !mask_span(lo, hi, &first, &last)) return 0;
        for (int t = first; t < last; ++t) active[t] = 1;
    }
    int n = 0;
    for (int t = 0; t < STEPS; ++t) n += active[t];
    return n >= 2;
}

/* Binary-mask statistics in [channel,frequency] order, sample variance.
   The graph's 1e-8 stabilizer rounds away for counts >= 2 in binary32. */
static void pool(const float *x, const unsigned char *active, float *stats) {
    int indices[STEPS], n = 0;
    for (int t = 0; t < STEPS; ++t)
        if (active[t]) indices[n++] = t;
    for (int c = 0; c < DIM; ++c)
        for (int f = 0; f < 10; ++f) {
            const float *p = x + f*STEPS*DIM + c;
            float mean = 0, sq = 0;
            for (int i = 0; i < n; ++i) mean += p[indices[i]*DIM];
            mean /= n;
            for (int i = 0; i < n; ++i) {
                float diff = p[indices[i]*DIM] - mean;
                sq += diff * diff;
            }
            stats[c*10+f] = mean;
            stats[2560+c*10+f] = sqrtf(sq / (n-1));
        }
}

static int project(Layer fc, const float *stats, float *row) {
    double norm = 0;
    for (int i = 0; i < DIM; ++i) {
        float v = fp(fc.bias, i);
        for (int j = 0; j < 5120; ++j)
            v += stats[j] * value(fc.weight, i*5120+j);
        row[i] = v;
        norm += (double)v * v;
    }
    if (!isfinite(norm) || norm <= 1e-12) return 0;
    float inv = (float)(1.0 / sqrt(norm));
    for (int i = 0; i < DIM; ++i) row[i] *= inv;
    return 1;
}

int or_speaker_validate(const unsigned char *verified, size_t byte_count) {
    Model m;
    return parse(&m, verified, byte_count);
}

int or_speaker_window(const unsigned char *verified, size_t byte_count,
                      const float *pcm, size_t samples,
                      const uint32_t *bounds, size_t rows, float *out) {
    if (!bounds || !rows || rows > 6) return 0;
    or_speaker_mask masks[6];
    for (size_t r = 0; r < rows; ++r)
        masks[r] = (or_speaker_mask){bounds + 2*r, 1};
    return or_speaker_masks(verified, byte_count, pcm, samples, masks, rows, out);
}

int or_speaker_masks(const unsigned char *verified, size_t byte_count,
                     const float *pcm, size_t samples,
                     const or_speaker_mask *masks, size_t rows, float *out) {
    Model m;
    unsigned char active[6][STEPS];
    if (!pcm || !masks || !out || samples < 5600 || samples > WINDOW ||
        !rows || rows > 6 || !parse(&m, verified, byte_count)) return 0;
    for (size_t r = 0; r < rows; ++r)
        if (!build_mask(masks[r], samples, active[r])) return 0;
    int nonzero = 0;
    for (size_t i = 0; i < samples; ++i) {
        if (!isfinite(pcm[i]) || fabsf(pcm[i]) > 1) return 0;
        if (pcm[i] != 0) nonzero = 1;
    }
    if (!nonzero) return 0;
    float *a = malloc((2*PLANE + TILE*DIM*9) * sizeof(float));
    if (!a) return 0;
    float *b = a + PLANE;
    frontend(&m, pcm, samples, a, b);
    resnet(&m, a, b, b + PLANE);
    int ok = 1;
    for (size_t r = 0; r < rows && ok; ++r) {
        pool(b, active[r], a);
        ok = project(m.fc, a, out + r*DIM);
    }
    free(a);
    return ok;
}
