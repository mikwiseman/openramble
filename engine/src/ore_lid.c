// The fixed ECAPA graph. Only the exact file below has these tensor indices.
// The operator sequence is code. The file contributes data, never operations.
#include "ore_lid.h"
#include "ore_internal.h"
#include "ore_kernels.h"
#include "ore_threads.h"

enum { PARAMS = 251, WIDTH = 1024, MERGED = 3072, WIDEST = 9216, THREADS = 2 };
struct ore_lid {
    const ore_kernels * kernels;
    ore_pool * pool;
    float * param[PARAMS];
};

void ore_lid_close(ore_lid * m) {
    if (!m) return;
    ore_pool_free(m->pool);
    for (int i = 0; i < PARAMS; ++i) ore_free(m->param[i]);
    ore_free(m);
}

// Only the three levels of length-delimited fields that hold the graph,
// initializers and their data. No graph parser or external file references.
typedef struct { const uint8_t * p, * end; } span;

static int number(span * s, unsigned * out) {
    unsigned v = 0;
    for (int i = 0; i < 32 && s->p < s->end; i += 7) {
        unsigned b = *s->p++;
        v |= (b & 127) << i;
        if (!(b & 128)) { *out = v; return 1; }
    }
    return 0;
}

static int field(span * s, unsigned id, span * value) {
    unsigned tag, n;
    while (number(s, &tag)) {
        switch (tag & 7) {
            case 0: if (!number(s, &n)) return 0; continue;
            case 2: if (!number(s, &n)) return 0; break;
            case 5: n = 4; break;
            default: return 0;
        }
        if (n > (size_t)(s->end - s->p)) return 0;
        const uint8_t * start = s->p;
        s->p += n;
        if ((tag >> 3) == id) { value->p = start; value->end = s->p; return 1; }
    }
    return 0;
}

static int weights(ore_lid * m, span file) {
    span graph, tensor, data;
    if (!field(&file, 7, &graph)) return 0;
    for (int i = 0; i < PARAMS; ++i) {
        if (!field(&graph, 5, &tensor)) return 0;
        if (i < 197 || (i - 197) % 3 == 0) {
            // Float tensors, then one float scale per symmetric weight matrix.
            if (!field(&tensor, i < 197 ? 9 : 4, &data)) return 0;
            size_t bytes = (size_t)(data.end - data.p);
            m->param[i] = ore_alloc(bytes);
            if (!m->param[i]) return 0;
            memcpy(m->param[i], data.p, bytes);
        } else if ((i - 197) % 3 == 2) {
            // [in,out] signed bytes to [out,in] exact integer values for
            // the engine's portable matrix kernel. All weight zeros are 0.
            unsigned in, out, tag;
            if (!number(&tensor, &tag) || tag != 8 || !number(&tensor, &in) ||
                !number(&tensor, &tag) || tag != 8 || !number(&tensor, &out) ||
                !field(&tensor, 9, &data) || (size_t)(data.end - data.p) != (size_t)in*out) return 0;
            m->param[i] = ore_alloc(sizeof(float) * in * out);
            if (!m->param[i]) return 0;
            for (unsigned j = 0; j < out; ++j)
                for (unsigned k = 0; k < in; ++k)
                    m->param[i][j*in+k] = (float)(int8_t)data.p[k*out+j];
        }
    }
    return 1;
}

ore_lid * ore_lid_open(const uint8_t * bytes, size_t count) {
    static const uint8_t pin[32] = {
        0x3f,0x15,0x04,0x00,0x03,0x53,0xf1,0xda,0x50,0x15,0xae,0x0d,0xf0,0xbd,0xae,0x8d,
        0x1f,0xd7,0x06,0x46,0x80,0xe4,0x5a,0x8c,0x9c,0xb0,0x27,0x40,0xd7,0x8c,0x4f,0xa9
    };
    if (!bytes || count != 26602386) return NULL;
    uint8_t digest[32];
    ore_speaker_sha256(bytes, count, digest);
    if (memcmp(pin, digest, sizeof(pin))) return NULL;
    ore_lid * m = ore_alloc(sizeof(*m));
    if (!m) return NULL;
    m->kernels = ore_voice_kernels();
    m->pool = ore_pool_new(THREADS);
    span file = { bytes, bytes + count };
    if (!m->pool || !weights(m, file)) { ore_lid_close(m); return NULL; }
    return m;
}

typedef struct {
    ore_lid * m;
    float * packed, * scratch, * input;
    float * a, * b, * x, * merged, * stats;
} work;

typedef struct {
    work * w;
    int rows, in, out;
    const float * weight;
    float * y;
} product;

static void multiply_rows(void * ctx, int start, int end, int thread) {
    product * p = ctx;
    p->w->m->kernels->gemm_f32(p->weight, 0, p->in, p->in, start, end,
        p->w->packed, p->rows, p->y, p->out, p->w->scratch + thread * 6 * WIDEST);
}

static void multiply(work * w, int n, int in, int out, int weight, const float * x, float * y) {
    ore_pack16(x, in, n, in, 0, ore_frame_blocks(n), w->packed);
    product p = { w, n, in, out, w->m->param[weight], y };
    ore_parallel_for(w->m->pool, out, 48, multiply_rows, &p);
}

// Relu (or the classifier's leaky Relu), then frozen batch normalization.
// A negative slope asks only for normalization.
static void norm(work * w, int n, int channels, int params, float slope, float * x) {
    float ** p = w->m->param + params;
    for (int j = 0; j < channels; ++j) {
        float a = p[0][j] / sqrtf(p[3][j] + 1e-5f);
        float b = p[1][j] - a*p[2][j];
        for (int i = j; i < n*channels; i += channels) {
            float v = x[i];
            if (v < 0 && slope >= 0) v *= slope;
            x[i] = v*a + b;
        }
    }
}

// One scale and zero point across the complete activation, including time.
// Dequantize the dot product before adding the bias.
static void linear(work * w, int n, int in, int out, int layer, int bias, const float * x, float * y) {
    int scale = 197 + 3*layer;
    float lo = 0, hi = 0;
    for (int i = 0; i < n*in; ++i) {
        if (x[i] < lo) lo = x[i];
        if (x[i] > hi) hi = x[i];
    }
    float d = hi > lo ? (hi - lo) / 255.0f : 1;
    float zero = nearbyintf(-lo / d);
    float inv = 1 / d;
    for (int i = 0; i < n*in; ++i) {
        float q = nearbyintf(x[i]*inv) + zero;
        w->input[i] = (q < 0 ? 0 : q > 255 ? 255 : q) - zero;
    }
    multiply(w, n, in, out, scale + 2, w->input, y);
    float multiplier = d*w->m->param[scale][0];
    for (int i = 0; i < n; ++i)
        for (int j = 0; j < out; ++j)
            y[i*out+j] = y[i*out+j]*multiplier + w->m->param[bias][j];
}

static void conv(work * w, int n, int in, int out, int weight, int taps, int dilation,
                 const float * x, float * y) {
    for (int i = 0; i < n; ++i) {
        for (int k = 0; k < taps; ++k) {
            int t = i + (k - taps/2)*dilation;
            if (t < 0) t = -t;
            if (t >= n) t = 2*n-2-t;
            for (int j = 0; j < in; ++j)
                w->input[(i*in+j)*taps+k] = x[t*in+j];
        }
    }
    multiply(w, n, in*taps, out, weight, w->input, y);
    for (int i = 0; i < n; ++i)
        for (int j = 0; j < out; ++j) y[i*out+j] += w->m->param[weight+1][j];
    norm(w, n, out, weight+2, 0, y);
}

static void features(work * w, const float * pcm, int count, int n) {
    // The pinned cosine and sine rows already include the 400-sample window.
    for (int t = 0; t < n; ++t) {
        for (int j = 0; j < 400; ++j) {
            int i = t*160 - 200 + j;
            w->input[t*400+j] = i < 0 || i >= count ? 0 : pcm[i];
        }
    }
    multiply(w, n, 400, 201, 0, w->input, w->a);
    multiply(w, n, 400, 201, 1, w->input, w->b);
    float peak = -100;
    for (int t = 0; t < n; ++t) {
        float bands[60] = {0};
        for (int j = 0; j < 201; ++j) {
            float a = w->a[t*201+j], b = w->b[t*201+j];
            float power = a*a + b*b;
            for (int k = 0; k < 60; ++k) bands[k] += power*w->m->param[2][j*60+k];
        }
        for (int j = 0; j < 60; ++j) {
            float v = logf(fmaxf(bands[j], 1e-10f)) / 2.3025851f * 10;
            w->x[t*60+j] = v;
            if (v > peak) peak = v;
        }
    }
    for (int j = 0; j < 60; ++j) {
        float sum = 0;
        for (int i = j; i < n*60; i += 60) {
            w->x[i] = fmaxf(w->x[i], peak-80);
            sum += w->x[i];
        }
        for (int i = j; i < n*60; i += 60) w->x[i] -= sum/n;
    }
    conv(w, n, 60, WIDTH, 3, 5, 1, w->x, w->a);
}

static void residual(work * w, int n, int block) {
    const int base = 9+54*block, layer = 4*block;
    linear(w, n, WIDTH, WIDTH, layer, base, w->a, w->b);
    norm(w, n, WIDTH, base+1, 0, w->b);
    // Eight groups. The first passes through. Each after the second
    // also hears the previous group's output.
    for (int g = 1; g < 8; ++g) {
        for (int t = 0; t < n; ++t) {
            const float * part = w->b+t*WIDTH+128*g;
            for (int j = 0; j < 128; ++j)
                w->x[t*128+j] = part[j] + (g == 1 ? 0 : part[j-128]);
        }
        conv(w, n, 128, 128, base+5+6*(g-1), 3, 2+block, w->x, w->x);
        for (int t = 0; t < n; ++t)
            memcpy(w->b+t*WIDTH+128*g, w->x+t*128, 128*sizeof(float));
    }
    linear(w, n, WIDTH, WIDTH, layer+1, base+47, w->b, w->x);
    norm(w, n, WIDTH, base+48, 0, w->x);
    for (int j = 0; j < WIDTH; ++j) {
        float sum = 0;
        for (int t = 0; t < n; ++t) sum += w->x[t*WIDTH+j];
        w->stats[j] = sum/n;
    }
    linear(w, 1, WIDTH, 128, layer+2, base+52, w->stats, w->b);
    for (int j = 0; j < 128; ++j) w->b[j] = fmaxf(w->b[j], 0);
    linear(w, 1, 128, WIDTH, layer+3, base+53, w->b, w->stats);
    for (int j = 0; j < WIDTH; ++j) {
        float gate = 1 / (1 + expf(-w->stats[j]));
        for (int t = 0; t < n; ++t) {
            int i = t*WIDTH+j;
            w->a[i] += gate*w->x[i];
            w->merged[t*MERGED + block*WIDTH+j] = w->a[i];
        }
    }
}

// Per-channel mean and standard deviation. First uniform, then weighted by
// that channel's own softmax over frames.
static void moments(work * w, int n, float * attention) {
    for (int j = 0; j < MERGED; ++j) {
        float total = (float)n;
        if (attention) {
            float peak = attention[j];
            for (int i = j; i < n*MERGED; i += MERGED) peak = fmaxf(peak, attention[i]);
            total = 0;
            for (int i = j; i < n*MERGED; i += MERGED) {
                attention[i] = expf(attention[i] - peak);
                total += attention[i];
            }
        }
        float mean = 0, variance = 0;
        for (int i = j; i < n*MERGED; i += MERGED)
            mean += w->a[i] * ((attention ? attention[i] : 1) / total);
        for (int i = j; i < n*MERGED; i += MERGED) {
            float diff = w->a[i] - mean;
            variance += (diff*diff) * ((attention ? attention[i] : 1) / total);
        }
        w->stats[j] = mean;
        w->stats[MERGED+j] = sqrtf(fmaxf(variance, 1e-12f));
    }
}

static void classify(work * w, int n, float * scores) {
    linear(w, n, MERGED, MERGED, 12, 171, w->merged, w->a);
    norm(w, n, MERGED, 172, 0, w->a);
    moments(w, n, NULL);
    for (int t = 0; t < n; ++t) {
        memcpy(w->input+t*WIDEST, w->a+t*MERGED, MERGED*sizeof(float));
        memcpy(w->input+t*WIDEST+MERGED, w->stats, 2*MERGED*sizeof(float));
    }
    linear(w, n, WIDEST, 128, 13, 176, w->input, w->b);
    norm(w, n, 128, 177, 0, w->b);
    for (int i = 0; i < n*128; ++i) w->b[i] = tanhf(w->b[i]);
    linear(w, n, 128, MERGED, 14, 181, w->b, w->x);
    moments(w, n, w->x);
    norm(w, 1, 2*MERGED, 182, -1, w->stats);
    linear(w, 1, 2*MERGED, 256, 15, 186, w->stats, w->a);
    norm(w, 1, 256, 187, 0.01f, w->a);
    linear(w, 1, 256, 512, 16, 191, w->a, w->b);
    norm(w, 1, 512, 192, 0.01f, w->b);
    linear(w, 1, 512, 107, 17, 196, w->b, scores);
}

int ore_lid_scores(ore_lid * m, const float * pcm, int count, float scores[107]) {
    if (!m || !pcm || !scores || count < 16000 || count > 48000) return 0;
    for (int i = 0; i < count; ++i) if (!(pcm[i] >= -1 && pcm[i] <= 1)) return 0;
    int n = count/160 + 1, padded = ore_frame_blocks(n)*ORE_FB;
    int plane = MERGED*n;
    float * mem = ore_alloc(sizeof(float) * (WIDEST*(padded+6*THREADS+n) + 4*plane + 2*MERGED));
    if (!mem) return 0;
    work w;
    w.m = m;
    w.packed = mem;
    w.scratch = w.packed + WIDEST*padded;
    w.input = w.scratch + WIDEST*6*THREADS;
    w.a = w.input + WIDEST*n;
    w.b = w.a + plane;
    w.x = w.b + plane;
    w.merged = w.x + plane;
    w.stats = w.merged + plane;
    features(&w, pcm, count, n);
    for (int i = 0; i < 3; ++i) residual(&w, n, i);
    classify(&w, n, scores);
    ore_free(mem);
    for (int j = 0; j < 107; ++j) if (!isfinite(scores[j])) return 0;
    return 1;
}
