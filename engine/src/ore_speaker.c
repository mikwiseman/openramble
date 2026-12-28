// ore_speaker.c - Variable-length WeSpeaker ResNet34-LM speaker engine.
//
// Reads the pinned 7,243,904-byte CoreML `weight.bin` (verified by SHA-256
// before parsing), runs a 512-point radix-2 FFT mel frontend with utterance or
// sliding-window CMVN, executes all 36 ResNet34 layers using OpenRamble's own
// SIMD `ore_kernels->gemm_f32` and `ore_threads` pool (L2-resident spatial
// slabs, bit-deterministic across thread counts), and computes temporal
// mean+std statistics pooling followed by `gemv_f32` projection.
//
// Plain C11, zero external dependencies, baseline x86-64/ARM64 portable.
#include "ore_speaker_internal.h"

#if ORE_DESKTOP_X86 && defined(ORE_SEPARATE_HELPERS) && !defined(ORE_HELPER_SPEAKER)
// Ordinary Voice Lock uses the original 142 speaker reductions.
#undef ORE_DESKTOP_X86
#define ORE_DESKTOP_X86 0
#endif

#include <stdlib.h>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

/* Retain reusable activation planes up to ~16 s (~49 MB across plane_a + plane_b);
 * larger one-off clips (up to 120 s) are freed on exit to avoid pinning RAM on mobile. */
static const size_t SPK_KEEP_PLANE_CAP = (size_t) 1600 * SPK_BANDS * 32u;

static const int spk_stage_depth[4] = { 3, 4, 6, 3 };

// Pinned SHA-256 of wespeaker_v2.mlmodelc/weights/weight.bin (7,243,904 bytes).
static const char SPK_EXPECTED_SHA256_HEX[] =
    "34004f6798d35cad7071e2fdc67e63faaa782f53697e1cb49bcb452cf81ae151";

static const uint8_t SPK_EXPECTED_SHA256[32] = {
    0x34, 0x00, 0x4f, 0x67, 0x98, 0xd3, 0x5c, 0xad,
    0x70, 0x71, 0xe2, 0xfd, 0xc6, 0x7e, 0x63, 0xfa,
    0xaa, 0x78, 0x2f, 0x53, 0x69, 0x7e, 0x1c, 0xb4,
    0x9b, 0xcb, 0x45, 0x2c, 0xf8, 0x1a, 0xe1, 0x51,
};

// ---- SHA-256 (FIPS 180-4, zero dependencies) --------------------------------

static const uint32_t sha256_k[64] = {
    0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
    0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u, 0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
    0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
    0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
    0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u, 0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
    0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
    0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
    0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u, 0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u,
};

static uint32_t rotr32(uint32_t x, unsigned n) {
    return (x >> n) | (x << (32u - n));
}

static void sha256_transform(uint32_t st[8], const uint8_t block[64]) {
    uint32_t w[64];
    for (int i = 0; i < 16; ++i) {
        w[i] = ((uint32_t) block[4 * i] << 24) | ((uint32_t) block[4 * i + 1] << 16) |
               ((uint32_t) block[4 * i + 2] << 8) | (uint32_t) block[4 * i + 3];
    }
    for (int i = 16; i < 64; ++i) {
        uint32_t s0 = rotr32(w[i - 15], 7) ^ rotr32(w[i - 15], 18) ^ (w[i - 15] >> 3);
        uint32_t s1 = rotr32(w[i - 2], 17) ^ rotr32(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i]        = w[i - 16] + s0 + w[i - 7] + s1;
    }
    uint32_t a = st[0], b = st[1], c = st[2], d = st[3];
    uint32_t e = st[4], f = st[5], g = st[6], h = st[7];
    for (int i = 0; i < 64; ++i) {
        uint32_t S1  = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25);
        uint32_t ch  = (e & f) ^ ((~e) & g);
        uint32_t t1  = h + S1 + ch + sha256_k[i] + w[i];
        uint32_t S0  = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22);
        uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t t2  = S0 + maj;
        h = g; g = f; f = e; e = d + t1;
        d = c; c = b; b = a; a = t1 + t2;
    }
    st[0] += a; st[1] += b; st[2] += c; st[3] += d;
    st[4] += e; st[5] += f; st[6] += g; st[7] += h;
}

void ore_speaker_sha256(const uint8_t * data, size_t len, uint8_t out[32]) {
    uint32_t st[8] = {
        0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
        0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u,
    };
    size_t off = 0;
    while (off + 64 <= len) {
        sha256_transform(st, data + off);
        off += 64;
    }
    uint8_t tail[128];
    memset(tail, 0, sizeof(tail));
    size_t rem = len - off;
    if (rem > 0) memcpy(tail, data + off, rem);
    tail[rem] = 0x80u;
    size_t pad_len = (rem < 56) ? 64 : 128;
    uint64_t bits  = (uint64_t) len * 8u;
    for (int i = 0; i < 8; ++i) {
        tail[pad_len - 1 - (size_t) i] = (uint8_t) (bits >> (8 * i));
    }
    sha256_transform(st, tail);
    if (pad_len == 128) sha256_transform(st, tail + 64);
    for (int i = 0; i < 8; ++i) {
        out[4 * i]     = (uint8_t) (st[i] >> 24);
        out[4 * i + 1] = (uint8_t) (st[i] >> 16);
        out[4 * i + 2] = (uint8_t) (st[i] >> 8);
        out[4 * i + 3] = (uint8_t) (st[i]);
    }
}

static int digest_matches(const uint8_t a[32], const uint8_t b[32]) {
    uint8_t diff = 0;
    for (int i = 0; i < 32; ++i) diff |= (uint8_t) (a[i] ^ b[i]);
    return diff == 0;
}

// ---- weight.bin parser (strict offset & header verification) ----------------

static uint32_t rd_u32(const uint8_t * p) {
    uint32_t x;
    memcpy(&x, p, 4);
    return x;
}

static float rd_f32(const uint8_t * p, size_t idx) {
    float x;
    memcpy(&x, p + 4 * idx, 4);
    return x;
}

typedef struct {
    const uint8_t * data;
    size_t          pos;
    int             ok;
} spk_reader;

static const uint8_t * rd_block(spk_reader * r, uint32_t type, uint32_t bytes) {
    size_t aligned = (((size_t) bytes + 63u) / 64u) * 64u;
    if (!r->ok || r->pos > ORE_SPEAKER_WEIGHT_BYTES || 64u + aligned > ORE_SPEAKER_WEIGHT_BYTES - r->pos) {
        r->ok = 0;
        return NULL;
    }
    const uint8_t * h = r->data + r->pos;
    if (rd_u32(h) != 0xDEADBEEFu || rd_u32(h + 4) != type || rd_u32(h + 8) != bytes ||
        rd_u32(h + 12) != 0 || rd_u32(h + 16) != (uint32_t) (r->pos + 64) || rd_u32(h + 20) != 0) {
        r->ok = 0;
        return NULL;
    }
    r->pos += 64u + aligned;
    return h + 64;
}

static float rd_pal(const uint8_t * data, const uint8_t * lut, size_t i) {
    return lut ? rd_f32(lut, data[i]) : rd_f32(data, i);
}

static int parse_conv_layer(spk_reader * r, int inputs, int outputs, int kernel, spk_layer * out, int materialize) {
    int             area  = kernel * kernel;
    size_t          count = (size_t) inputs * (size_t) outputs * (size_t) area;
    const uint8_t * wdata = NULL;
    const uint8_t * wlut  = NULL;
    if (count == 288 || count == 2048) {
        wdata = rd_block(r, 2, (uint32_t) (4 * count));
    } else {
        wdata = rd_block(r, 3, (uint32_t) count);
        wlut  = rd_block(r, 2, 256u * 4u);
    }
    const uint8_t * bdata = rd_block(r, 2, (uint32_t) (outputs * 4));
    if (!r->ok) return 0;
    if (!materialize) return 1;

    out->inputs  = inputs;
    out->outputs = outputs;
    out->kernel  = kernel;
    out->weight  = (float *) ore_alloc(count * sizeof(float));
    out->bias    = (float *) ore_alloc((size_t) outputs * sizeof(float));
    if (!out->weight || !out->bias) return 0;

    for (int o = 0; o < outputs; ++o) out->bias[o] = rd_f32(bdata, (size_t) o);

    // Reorder from CoreML [o][c][k] to GEMM row-major [o][k * inputs + c]
    // matching im2col column layout `(ky * kernel + kz) * inputs + c`.
    int n_in = area * inputs;
    for (int o = 0; o < outputs; ++o) {
        float * wrow = out->weight + (size_t) o * (size_t) n_in;
        for (int k = 0; k < area; ++k) {
            for (int c = 0; c < inputs; ++c) {
                size_t src_idx = ((size_t) o * (size_t) inputs + (size_t) c) * (size_t) area + (size_t) k;
                wrow[(size_t) k * (size_t) inputs + (size_t) c] = rd_pal(wdata, wlut, src_idx);
            }
        }
    }
    return 1;
}

static int parse_weights(const uint8_t * data, size_t size, ore_speaker * m, int materialize) {
    if (!data || size != ORE_SPEAKER_WEIGHT_BYTES || sizeof(float) != 4) return 0;
    if (rd_u32(data) != 117u || rd_u32(data + 4) != 2u) return 0;

    spk_reader r = { data, 64, 1 };
    const uint8_t * fc_b   = rd_block(&r, 2, 4u * SPK_DIM);
    const uint8_t * fc_wd  = rd_block(&r, 3, (uint32_t) (SPK_DIM * SPK_FC_IN));
    const uint8_t * fc_wl  = rd_block(&r, 2, 256u * 4u);
    const uint8_t * win    = rd_block(&r, 2, 4u * 400u);
    /* Validate cosine/sine palettized blocks structurally; runtime uses exact 512-pt FFT. */
    (void) rd_block(&r, 3, 512u * 512u);
    (void) rd_block(&r, 2, 256u * 4u);
    (void) rd_block(&r, 3, 512u * 512u);
    (void) rd_block(&r, 2, 256u * 4u);
    const uint8_t * mel_wd = rd_block(&r, 3, (uint32_t) (SPK_BANDS * SPK_BINS));
    const uint8_t * mel_wl = rd_block(&r, 2, 256u * 4u);
    const uint8_t * mel_b  = rd_block(&r, 2, 4u * SPK_BANDS);
    if (!r.ok) return 0;

    if (materialize) {
        m->fc_weight = (float *) ore_alloc((size_t) SPK_DIM * SPK_FC_IN * sizeof(float));
        if (!m->fc_weight) return 0;
        for (int i = 0; i < SPK_DIM; ++i) m->fc_bias[i] = rd_f32(fc_b, (size_t) i);
        for (size_t i = 0; i < (size_t) SPK_DIM * SPK_FC_IN; ++i) m->fc_weight[i] = rd_pal(fc_wd, fc_wl, i);
        for (int i = 0; i < 400; ++i) m->window[i] = rd_f32(win, (size_t) i);
        for (size_t i = 0; i < (size_t) SPK_BANDS * SPK_BINS; ++i) m->mel_weight[i] = rd_pal(mel_wd, mel_wl, i);
        for (int i = 0; i < SPK_BANDS; ++i) m->mel_bias[i] = rd_f32(mel_b, (size_t) i);
    }

    int n      = 0;
    int inputs = 32;
    if (!parse_conv_layer(&r, 1, inputs, 3, materialize ? &m->conv[n] : NULL, materialize)) return 0;
    ++n;
    for (int s = 0; s < 4; ++s) {
        int outputs = 32 << s;
        for (int b = 0; b < spk_stage_depth[s]; ++b) {
            if (!parse_conv_layer(&r, inputs, outputs, 3, materialize ? &m->conv[n] : NULL, materialize)) return 0;
            ++n;
            if (!parse_conv_layer(&r, outputs, outputs, 3, materialize ? &m->conv[n] : NULL, materialize)) return 0;
            ++n;
            if (inputs != outputs) {
                if (!parse_conv_layer(&r, inputs, outputs, 1, materialize ? &m->conv[n] : NULL, materialize)) return 0;
                ++n;
            }
            inputs = outputs;
        }
    }
    return r.ok && r.pos == size && n == SPK_CONV_N;
}

static void init_fft_tables(ore_speaker * m) {
    for (int i = 0; i < 512; ++i) {
        int x = i, rev = 0;
        for (int b = 0; b < 9; ++b) {
            rev = (rev << 1) | (x & 1);
            x >>= 1;
        }
        m->bitrev[i] = rev;
    }
    for (int k = 0; k < 256; ++k) {
        double a      = -2.0 * 3.14159265358979323846 * (double) k / 512.0;
        m->fft_cos[k] = (float) cos(a);
        m->fft_sin[k] = (float) sin(a);
    }
}

// ---- read-only mmap helper (matches ore_gguf.c symbol surface) --------------

typedef struct {
    const uint8_t * base;
    size_t          size;
#if defined(_WIN32)
    HANDLE          file;
    HANDLE          mapping;
#endif
} spk_mapped_file;

static int spk_map_file(spk_mapped_file * f, const char * path) {
    memset(f, 0, sizeof(*f));
#if defined(_WIN32)
    int       wlen = MultiByteToWideChar(CP_UTF8, 0, path, -1, NULL, 0);
    wchar_t * w    = (wchar_t *) malloc(sizeof(wchar_t) * (size_t) (wlen > 0 ? wlen : 1));
    if (!w || wlen <= 0) {
        free(w);
        return 0;
    }
    MultiByteToWideChar(CP_UTF8, 0, path, -1, w, wlen);
    f->file = CreateFileW(w, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    free(w);
    if (f->file == INVALID_HANDLE_VALUE) {
        f->file = NULL;
        return 0;
    }
    LARGE_INTEGER sz;
    if (!GetFileSizeEx(f->file, &sz) || sz.QuadPart <= 0) return 0;
    f->mapping = CreateFileMappingW(f->file, NULL, PAGE_READONLY, 0, 0, NULL);
    if (!f->mapping) return 0;
    f->base = (const uint8_t *) MapViewOfFile(f->mapping, FILE_MAP_READ, 0, 0, 0);
    if (!f->base) return 0;
    f->size = (size_t) sz.QuadPart;
    return 1;
#else
    int fd = open(path, O_RDONLY);
    if (fd < 0) return 0;
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size <= 0) {
        close(fd);
        return 0;
    }
    void * p = mmap(NULL, (size_t) st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (p == MAP_FAILED) return 0;
    f->base = (const uint8_t *) p;
    f->size = (size_t) st.st_size;
    return 1;
#endif
}

static void spk_unmap_file(spk_mapped_file * f) {
#if defined(_WIN32)
    if (f->base) UnmapViewOfFile(f->base);
    if (f->mapping) CloseHandle(f->mapping);
    if (f->file) CloseHandle(f->file);
#else
    if (f->base) munmap((void *) f->base, f->size);
#endif
    memset(f, 0, sizeof(*f));
}

// ---- lifecycle --------------------------------------------------------------

const char * ore_speaker_expected_sha256(void) {
    return SPK_EXPECTED_SHA256_HEX;
}

int ore_speaker_validate_bytes(const uint8_t * bytes, size_t n_bytes) {
    if (!bytes || n_bytes != ORE_SPEAKER_WEIGHT_BYTES) return 0;
    uint8_t digest[32];
    ore_speaker_sha256(bytes, n_bytes, digest);
    if (!digest_matches(digest, SPK_EXPECTED_SHA256)) return 0;
    return parse_weights(bytes, n_bytes, NULL, 0);
}

static int spk_init_runtime(ore_speaker * m, int threads) {
    m->k           = ore_voice_kernels();
    m->pool        = ore_pool_new(threads);
    if (!m->pool) return 0;
    m->n_threads   = ore_pool_threads(m->pool);
    m->slab_xp     = (float *) ore_alloc((size_t) m->n_threads * SPK_SLAB_ROWS * SPK_MAX_NIN * sizeof(float));
    m->slab_y      = (float *) ore_alloc((size_t) m->n_threads * SPK_SLAB_ROWS * SPK_MAX_OUT * sizeof(float));
    if (!m->slab_xp || !m->slab_y) return 0;
    init_fft_tables(m);
    m->gpu_enabled = 1;
    m->used_gpu    = 0;
    m->metal_tried = 0;
    m->metal       = NULL;
    return 1;
}

ore_speaker * ore_speaker_open_bytes(const uint8_t * bytes, size_t n_bytes, int threads, const char ** error) {
    const char * err = "invalid speaker weight buffer";
    if (!bytes || n_bytes != ORE_SPEAKER_WEIGHT_BYTES) {
        if (error) *error = "speaker weights have unexpected byte length";
        return NULL;
    }
    uint8_t digest[32];
    ore_speaker_sha256(bytes, n_bytes, digest);
    if (!digest_matches(digest, SPK_EXPECTED_SHA256)) {
        if (error) *error = "speaker weights SHA-256 verification failed";
        return NULL;
    }
    ore_speaker * m = (ore_speaker *) calloc(1, sizeof(*m));
    if (!m) {
        if (error) *error = "out of memory";
        return NULL;
    }
    err = "corrupt speaker weight layout";
    if (!parse_weights(bytes, n_bytes, m, 1)) goto fail;
    err = "out of memory initializing speaker runtime";
    if (!spk_init_runtime(m, threads)) goto fail;
    return m;

fail:
    ore_speaker_close(m);
    if (error) *error = err;
    return NULL;
}

ore_speaker * ore_speaker_open(const char * path, int threads, const char ** error) {
    if (!path || !path[0]) {
        if (error) *error = "missing speaker model path";
        return NULL;
    }
    spk_mapped_file f;
    if (!spk_map_file(&f, path)) {
        spk_unmap_file(&f);
        if (error) *error = "cannot open or map speaker weights";
        return NULL;
    }
    ore_speaker * m = ore_speaker_open_bytes(f.base, f.size, threads, error);
    spk_unmap_file(&f);
    return m;
}

void ore_speaker_trim(ore_speaker * spk) {
    if (!spk) return;
    ore_free(spk->plane_a);
    ore_free(spk->plane_b);
    spk->plane_a   = NULL;
    spk->plane_b   = NULL;
    spk->plane_cap = 0;
    ore_speaker_forget(spk);
#if ORE_SPEAKER_METAL
    if (spk->metal) ore_speaker_metal_trim(spk->metal);
#endif
}

void ore_speaker_close(ore_speaker * spk) {
    if (!spk) return;
#if ORE_SPEAKER_METAL
    ore_speaker_metal_release(spk->metal);
    spk->metal = NULL;
#endif
    ore_pool_free(spk->pool);
    ore_free(spk->fc_weight);
    for (int i = 0; i < SPK_CONV_N; ++i) {
        ore_free(spk->conv[i].weight);
        ore_free(spk->conv[i].bias);
    }
    ore_free(spk->slab_xp);
    ore_free(spk->slab_y);
    ore_free(spk->plane_a);
    ore_free(spk->plane_b);
    ore_speaker_forget(spk);
    free(spk);
}

const char * ore_speaker_kernels(const ore_speaker * spk) {
    return (spk && spk->k) ? spk->k->name : "none";
}

int ore_speaker_threads(const ore_speaker * spk) {
    return spk ? spk->n_threads : 0;
}

void ore_speaker_set_gpu_enabled(ore_speaker * spk, int enabled) {
    if (!spk) return;
    spk->gpu_enabled = enabled ? 1 : 0;
    if (!spk->gpu_enabled) spk->used_gpu = 0;
#if ORE_SPEAKER_METAL
    ore_speaker_metal_invalidate_plane_b(spk);
#endif
}

int ore_speaker_uses_gpu(const ore_speaker * spk) {
    return spk ? spk->used_gpu : 0;
}

// ---- 512-pt FFT mel frontend with utterance / sliding-window CMVN -----------

static void fft512(const ore_speaker * m, float * re, float * im) {
    for (int i = 0; i < 512; ++i) {
        int j = m->bitrev[i];
        if (i < j) {
            float tr = re[i]; re[i] = re[j]; re[j] = tr;
            float ti = im[i]; im[i] = im[j]; im[j] = ti;
        }
    }
    for (int len = 2; len <= 512; len <<= 1) {
        int half = len >> 1;
        int step = 512 / len;
        for (int i = 0; i < 512; i += len) {
            int tidx = 0;
            for (int j = 0; j < half; ++j) {
                float wr = m->fft_cos[tidx];
                float wi = m->fft_sin[tidx];
                tidx += step;
                int   u  = i + j;
                int   v  = u + half;
                float tr = wr * re[v] - wi * im[v];
                float ti = wr * im[v] + wi * re[v];
                re[v]    = re[u] - tr;
                im[v]    = im[u] - ti;
                re[u]   += tr;
                im[u]   += ti;
            }
        }
    }
}

typedef struct {
    const ore_speaker * m;
    const float *       pcm;
    int                 first; /* the first frame to look at */
    int                 frames;
    float *             features; /* [SPK_BANDS][frames] */
    float *             rows;     /* or, where wanted, [frame][SPK_BANDS] */
} frontend_ctx;

static void job_frontend(void * v, int begin, int end, int thread) {
    const frontend_ctx * ctx = (const frontend_ctx *) v;
    const ore_speaker *  m   = ctx->m;
    (void) thread;
    for (int t = ctx->first + begin; t < ctx->first + end; ++t) {
        float  frame[400];
        float  re[512];
        float  im[512];
        double sum  = 0.0;
        size_t base = (size_t) t * 160u;
        for (int i = 0; i < 400; ++i) {
            float raw = ctx->pcm[base + (size_t) i];
            if (raw > 1.0f) raw = 1.0f;
            else if (raw < -1.0f) raw = -1.0f;
            float s  = raw * 32768.0f;
            frame[i] = s;
            sum     += (double) s;
        }
        float mean = (float) (sum / 400.0);
        float prev = frame[0] - mean;
        for (int i = 0; i < 400; ++i) {
            float c = frame[i] - mean;
            re[i]   = (c - 0.97f * prev) * m->window[i];
            im[i]   = 0.0f;
            prev    = c;
        }
        for (int i = 400; i < 512; ++i) {
            re[i] = 0.0f;
            im[i] = 0.0f;
        }
        fft512(m, re, im);
        float power[SPK_BINS];
        for (int k = 0; k < SPK_BINS; ++k) {
            power[k] = re[k] * re[k] + im[k] * im[k];
        }
#if ORE_DESKTOP_X86
        float mel_lin[SPK_BANDS];
        m->k->gemv_f32(m->mel_weight, SPK_BANDS, SPK_BINS, power, mel_lin);
        for (int f = 0; f < SPK_BANDS; ++f) {
            const float p = mel_lin[f] + m->mel_bias[f];
#else  // ORE_DESKTOP_X86
        for (int f = 0; f < SPK_BANDS; ++f) {
            float         p  = m->mel_bias[f];
            const float * mw = m->mel_weight + (size_t) f * SPK_BINS;
            for (int k = 0; k < SPK_BINS; ++k) p += power[k] * mw[k];
#endif  // ORE_DESKTOP_X86
            const float v = logf(p > 1.1920928955078125e-7f ? p : 1.1920928955078125e-7f);
            if (ctx->rows) ctx->rows[(size_t) t * SPK_BANDS + (size_t) f] = v;
            else ctx->features[(size_t) f * (size_t) ctx->frames + (size_t) t] = v;
        }
    }
}

static int apply_cmvn(float * features, int bands, int frames, int cmvn_win) {
    if (cmvn_win <= 0 || cmvn_win >= frames) {
        for (int f = 0; f < bands; ++f) {
            float * row = features + (size_t) f * (size_t) frames;
            double  s   = 0.0;
            for (int t = 0; t < frames; ++t) s += (double) row[t];
            float mu = (float) (s / (double) frames);
            for (int t = 0; t < frames; ++t) row[t] -= mu;
        }
        return 1;
    }
    int      half   = cmvn_win / 2;
    double * prefix = (double *) malloc((size_t) (frames + 1) * sizeof(double));
    if (!prefix) return 0;
    for (int f = 0; f < bands; ++f) {
        float * row = features + (size_t) f * (size_t) frames;
        prefix[0]   = 0.0;
        for (int t = 0; t < frames; ++t) prefix[t + 1] = prefix[t] + (double) row[t];
        for (int t = 0; t < frames; ++t) {
            int   lo = t - half;
            int   hi = t + half + 1;
            if (lo < 0) lo = 0;
            if (hi > frames) hi = frames;
            float mu = (float) ((prefix[hi] - prefix[lo]) / (double) (hi - lo));
            row[t] -= mu;
        }
    }
    free(prefix);
    return 1;
}

// The first `n_mel` frames were looked at before and lie in `mel`.
static int run_frontend(const ore_speaker * m, const float * pcm, const float * mel, int n_mel,
                        int frames, int cmvn_win, float * features) {
    for (int f = 0; f < SPK_BANDS && n_mel > 0; ++f) {
        float * row = features + (size_t) f * (size_t) frames;
        for (int t = 0; t < n_mel; ++t) row[t] = mel[(size_t) t * SPK_BANDS + (size_t) f];
    }
    frontend_ctx ctx = { m, pcm, n_mel, frames, features, NULL };
    ore_parallel_for(m->pool, frames - n_mel, 16, job_frontend, &ctx);
    return apply_cmvn(features, SPK_BANDS, frames, cmvn_win);
}

// ---- SIMD conv2d via L2-resident fused im2col_pack16 + ore_kernels->gemm_f32

typedef struct {
    const ore_kernels * k;
    const spk_layer *   l;
    const float *       x;
    float *             dst;
    const float *       skip;
    float *             slab_xp;
    float *             slab_y;
    int                 bands;
    int                 frames;
    int                 out_bands;
    int                 out_frames;
    int                 stride;
    int                 relu;
    int                 total_rows;
} conv_ctx;

static void job_conv_slabs(void * v, int begin, int end, int thread) {
    const conv_ctx *  c      = (const conv_ctx *) v;
    const spk_layer * l      = c->l;
    const int         inputs = l->inputs;
    const int         outputs = l->outputs;
    const int         kernel = l->kernel;
    const int         area   = kernel * kernel;
    const int         n_in   = area * inputs;
    const int         pad    = kernel / 2;
    float *           xp     = c->slab_xp + (size_t) thread * SPK_SLAB_ROWS * SPK_MAX_NIN;
    float *           y_tmp  = c->slab_y + (size_t) thread * SPK_SLAB_ROWS * SPK_MAX_OUT;

    for (int slab = begin; slab < end; ++slab) {
        const int pos0 = slab * SPK_SLAB_ROWS;
        const int rows = ORE_MIN(SPK_SLAB_ROWS, c->total_rows - pos0);
        const int ntb  = ore_frame_blocks(rows);

        // 1. Fuse im2col + 16-row packing into thread-local L2 slab `xp`:
        //    xp[(tb * n_in + col) * 16 + lane] = x[fy, tz, ch].
#if ORE_DESKTOP_X86
        //    When all lanes of a block lie on the same band row and inputs >= 8,
        //    transpose directly with SIMD `pack16` to avoid 64-byte-strided L1 thrashing.
        int cur_ob = pos0 / c->out_frames;
        int cur_ot = pos0 - cur_ob * c->out_frames;
        for (int tb = 0; tb < ntb; ++tb) {
            float *   xb       = xp + (size_t) tb * (size_t) n_in * ORE_FB;
            const int base_pos = pos0 + tb * ORE_FB;
            const int n_lanes  = ORE_MIN(ORE_FB, pos0 + rows - base_pos);
            if (inputs >= 8 && cur_ot + n_lanes <= c->out_frames) {
                const int    f       = cur_ob * c->stride;
                const int    t0      = cur_ot * c->stride;
                const size_t xstride = (size_t) c->stride * (size_t) inputs;
                if (kernel == 1) {
                    const float * src = c->x + ((size_t) f * (size_t) c->frames + (size_t) t0) * (size_t) inputs;
                    c->k->pack16(src, xstride, n_lanes, inputs, 0, 1, xb);
                } else {
                    for (int ky = 0; ky < kernel; ++ky) {
                        const int fy = f + ky - pad;
                        if (fy < 0 || fy >= c->bands) {
                            memset(xb + (size_t) (ky * kernel * inputs) * ORE_FB, 0,
                                   (size_t) (kernel * inputs) * ORE_FB * sizeof(float));
                            continue;
                        }
                        const float * row_fy = c->x + (size_t) fy * (size_t) c->frames * (size_t) inputs;
                        for (int kz = 0; kz < kernel; ++kz) {
                            float *   dst     = xb + (size_t) ((ky * kernel + kz) * inputs) * ORE_FB;
                            const int tz0     = t0 + kz - pad;
                            const int tz_last = tz0 + (n_lanes - 1) * c->stride;
                            if (tz0 >= 0 && tz_last < c->frames) {
                                c->k->pack16(row_fy + (size_t) tz0 * (size_t) inputs, xstride, n_lanes, inputs, 0, 1,
                                             dst);
                            } else {
                                memset(dst, 0, (size_t) inputs * ORE_FB * sizeof(float));
                                for (int lane = 0; lane < n_lanes; ++lane) {
                                    const int tz = tz0 + lane * c->stride;
                                    if (tz < 0 || tz >= c->frames) continue;
                                    const float * src = row_fy + (size_t) tz * (size_t) inputs;
                                    for (int ch = 0; ch < inputs; ++ch) {
                                        dst[(size_t) ch * ORE_FB + (size_t) lane] = src[ch];
                                    }
                                }
                            }
                        }
                    }
                }
                cur_ot += n_lanes;
                if (cur_ot == c->out_frames) {
                    cur_ot = 0;
                    ++cur_ob;
                }
            } else {
                memset(xb, 0, (size_t) n_in * ORE_FB * sizeof(float));
                for (int lane = 0; lane < n_lanes; ++lane) {
                    const int f = cur_ob * c->stride;
                    const int t = cur_ot * c->stride;
                    if (kernel == 1) {
                        const float * src = c->x + ((size_t) f * (size_t) c->frames + (size_t) t) * (size_t) inputs;
                        for (int ch = 0; ch < inputs; ++ch) {
                            xb[(size_t) ch * ORE_FB + (size_t) lane] = src[ch];
                        }
                    } else {
                        for (int ky = 0; ky < kernel; ++ky) {
                            const int fy = f + ky - pad;
                            if (fy < 0 || fy >= c->bands) continue;
                            for (int kz = 0; kz < kernel; ++kz) {
                                const int tz = t + kz - pad;
                                if (tz < 0 || tz >= c->frames) continue;
                                const float * src =
                                    c->x + ((size_t) fy * (size_t) c->frames + (size_t) tz) * (size_t) inputs;
                                const int col0 = (ky * kernel + kz) * inputs;
                                for (int ch = 0; ch < inputs; ++ch) {
                                    xb[(size_t) (col0 + ch) * ORE_FB + (size_t) lane] = src[ch];
                                }
                            }
                        }
                    }
                    if (++cur_ot == c->out_frames) {
                        cur_ot = 0;
                        ++cur_ob;
                    }
                }
            }
        }

        // 2. SIMD GEMM into thread-local L1 buffer `y_tmp` (never aliases `c->skip`).
        c->k->gemm_f32(l->weight, 0, (size_t) n_in, n_in, 0, outputs, xp, rows, y_tmp, (size_t) outputs, NULL);

        // 3. Fused SIMD bias + residual + ReLU stored once into `c->dst` (safe when dst == skip).
        c->k->conv_epilogue(y_tmp, l->bias, c->skip ? (c->skip + (size_t) pos0 * (size_t) outputs) : NULL,
                            c->dst + (size_t) pos0 * (size_t) outputs, rows, outputs, c->relu);
#else  // ORE_DESKTOP_X86
        for (int tb = 0; tb < ntb; ++tb) {
            float * xb = xp + (size_t) tb * (size_t) n_in * ORE_FB;
            memset(xb, 0, (size_t) n_in * ORE_FB * sizeof(float));
            const int base_pos = pos0 + tb * ORE_FB;
            const int n_lanes  = ORE_MIN(ORE_FB, pos0 + rows - base_pos);
            for (int lane = 0; lane < n_lanes; ++lane) {
                const int pos = base_pos + lane;
                const int ob  = pos / c->out_frames;
                const int ot  = pos - ob * c->out_frames;
                const int f   = ob * c->stride;
                const int t   = ot * c->stride;
                if (kernel == 1) {
                    const float * src = c->x + ((size_t) f * (size_t) c->frames + (size_t) t) * (size_t) inputs;
                    for (int ch = 0; ch < inputs; ++ch) {
                        xb[(size_t) ch * ORE_FB + (size_t) lane] = src[ch];
                    }
                } else {
                    for (int ky = 0; ky < kernel; ++ky) {
                        const int fy = f + ky - pad;
                        if (fy < 0 || fy >= c->bands) continue;
                        for (int kz = 0; kz < kernel; ++kz) {
                            const int tz = t + kz - pad;
                            if (tz < 0 || tz >= c->frames) continue;
                            const float * src =
                                c->x + ((size_t) fy * (size_t) c->frames + (size_t) tz) * (size_t) inputs;
                            const int col0 = (ky * kernel + kz) * inputs;
                            for (int ch = 0; ch < inputs; ++ch) {
                                xb[(size_t) (col0 + ch) * ORE_FB + (size_t) lane] = src[ch];
                            }
                        }
                    }
                }
            }
        }

        // 2. SIMD GEMM into thread-local L1 buffer `y_tmp` (never aliases `c->skip`).
        c->k->gemm_f32(l->weight, 0, (size_t) n_in, n_in, 0, outputs, xp, rows, y_tmp, (size_t) outputs, NULL);

        // 3. Fused bias + residual + ReLU stored once into `c->dst` (safe when dst == skip).
        float *       y    = c->dst + (size_t) pos0 * (size_t) outputs;
        const float * bias = l->bias;
        const float * skip = c->skip ? (c->skip + (size_t) pos0 * (size_t) outputs) : NULL;
        for (int r = 0; r < rows; ++r) {
            const float * tr = y_tmp + (size_t) r * (size_t) outputs;
            float *       yr = y + (size_t) r * (size_t) outputs;
            const float * sr = skip ? (skip + (size_t) r * (size_t) outputs) : NULL;
            if (sr) {
                if (c->relu) {
                    for (int o = 0; o < outputs; ++o) {
                        float val = tr[o] + bias[o] + sr[o];
                        yr[o]     = val > 0.0f ? val : 0.0f;
                    }
                } else {
                    for (int o = 0; o < outputs; ++o) yr[o] = tr[o] + bias[o] + sr[o];
                }
            } else {
                if (c->relu) {
                    for (int o = 0; o < outputs; ++o) {
                        float val = tr[o] + bias[o];
                        yr[o]     = val > 0.0f ? val : 0.0f;
                    }
                } else {
                    for (int o = 0; o < outputs; ++o) yr[o] = tr[o] + bias[o];
                }
            }
        }
#endif  // ORE_DESKTOP_X86
    }
}

static void run_conv(const ore_kernels * k, ore_pool * pool, float * slab_xp, float * slab_y,
                     const float * x, float * dst, const float * skip,
                     int bands, int frames, int stride, int relu, const spk_layer * l) {
    const int out_bands  = (bands + stride - 1) / stride;
    const int out_frames = (frames + stride - 1) / stride;
    const int total_rows = out_bands * out_frames;
    const int n_slabs    = (total_rows + SPK_SLAB_ROWS - 1) / SPK_SLAB_ROWS;
    conv_ctx  ctx        = { k, l, x, dst, skip, slab_xp, slab_y, bands, frames, out_bands, out_frames, stride, relu, total_rows };
    ore_parallel_for(pool, n_slabs, 1, job_conv_slabs, &ctx);
}

typedef struct {
    int (*stop)(void *);
    void * user;
} spk_watch;

static int stopped(const spk_watch * w) {
    return w && w->stop && w->stop(w->user);
}

static int run_resnet(const ore_speaker * m, int frames, float * a, float * b, const spk_watch * watch) {
    int f = SPK_BANDS;
    int t = frames;
    int c = 32;
    int n = 0;
    if (stopped(watch)) return 0;
    run_conv(m->k, m->pool, m->slab_xp, m->slab_y, a, b, NULL, f, t, 1, 1, &m->conv[n++]);
    for (int s = 0; s < 4; ++s) {
        int channels = 32 << s;
        for (int i = 0; i < spk_stage_depth[s]; ++i) {
            int stride = (c == channels) ? 1 : 2;
            if (stopped(watch)) return 0;
            run_conv(m->k, m->pool, m->slab_xp, m->slab_y, b, a, NULL, f, t, stride, 1, &m->conv[n++]);
            const spk_layer * second   = &m->conv[n++];
            float *           residual = b;
            if (stride == 2) {
                if (stopped(watch)) return 0;
                int nf   = (f + 1) / 2;
                int nt   = (t + 1) / 2;
                residual = a + (size_t) nf * (size_t) nt * (size_t) channels;
                run_conv(m->k, m->pool, m->slab_xp, m->slab_y, b, residual, NULL, f, t, 2, 0, &m->conv[n++]);
                f = nf;
                t = nt;
                c = channels;
            }
            if (stopped(watch)) return 0;
            run_conv(m->k, m->pool, m->slab_xp, m->slab_y, a, b, residual, f, t, 1, 1, second);
        }
    }
    return t; /* final shape in b: [10][t][256] */
}

// ---- statistics pooling + FC projection -------------------------------------

// Contiguous (f, i, c) temporal mean+std pooling over b[10][t_out][256]:
// preserves the exact per-(f, c) addition order over i = 0..n-1 while scanning
// `b` sequentially (stride 1 float instead of stride 1 KB).
static int spk_pool_stats(const float * b, int t_out, int first, int last,
                          const float * weights, float stats[SPK_FC_IN]) {
    if (first < 0) first = 0;
    if (last > t_out) last = t_out;
    const int n = last - first;
    if (n < 2) return 0;

    int    use_w = 0;
    double w_sum = 0.0, w_sq = 0.0, denom = 0.0;
    if (weights) {
        for (int i = 0; i < n; ++i) {
            const double wi = (double) weights[first + i];
            if (wi > 0.0) {
                w_sum += wi;
                w_sq  += wi * wi;
            }
        }
        if (w_sum > 1e-12 && w_sq > 0.0) {
            const double n_eff = (w_sum * w_sum) / w_sq;
            denom              = w_sum - (w_sq / w_sum);
            if (n_eff >= 1.5 && denom > 1e-12) use_w = 1;
        }
    }

    if (use_w) {
        for (int f = 0; f < 10; ++f) {
            const float * bf = b + ((size_t) f * (size_t) t_out + (size_t) first) * SPK_DIM;
            double        mean[SPK_DIM];
            double        sq[SPK_DIM];
            memset(mean, 0, sizeof(mean));
            memset(sq, 0, sizeof(sq));
            for (int i = 0; i < n; ++i) {
                const double wi = (double) weights[first + i];
                if (wi > 0.0) {
                    const float * row = bf + (size_t) i * SPK_DIM;
                    for (int c = 0; c < SPK_DIM; ++c) mean[c] += wi * (double) row[c];
                }
            }
            for (int c = 0; c < SPK_DIM; ++c) mean[c] /= w_sum;
            for (int i = 0; i < n; ++i) {
                const double wi = (double) weights[first + i];
                if (wi > 0.0) {
                    const float * row = bf + (size_t) i * SPK_DIM;
                    for (int c = 0; c < SPK_DIM; ++c) {
                        const double d = (double) row[c] - mean[c];
                        sq[c]         += wi * d * d;
                    }
                }
            }
            for (int c = 0; c < SPK_DIM; ++c) {
                double var               = sq[c] / denom;
                if (var < 0.0) var       = 0.0;
                stats[c * 10 + f]        = (float) mean[c];
                stats[2560 + c * 10 + f] = sqrtf((float) var);
            }
        }
    } else {
        const float nf   = (float) n;
        const float nm1f = (float) (n - 1);
        for (int f = 0; f < 10; ++f) {
            const float * bf = b + ((size_t) f * (size_t) t_out + (size_t) first) * SPK_DIM;
            float         mean[SPK_DIM];
            float         sq[SPK_DIM];
            memset(mean, 0, sizeof(mean));
            memset(sq, 0, sizeof(sq));
            for (int i = 0; i < n; ++i) {
                const float * row = bf + (size_t) i * SPK_DIM;
                for (int c = 0; c < SPK_DIM; ++c) mean[c] += row[c];
            }
            for (int c = 0; c < SPK_DIM; ++c) mean[c] /= nf;
            for (int i = 0; i < n; ++i) {
                const float * row = bf + (size_t) i * SPK_DIM;
                for (int c = 0; c < SPK_DIM; ++c) {
                    const float d = row[c] - mean[c];
                    sq[c]        += d * d;
                }
            }
            for (int c = 0; c < SPK_DIM; ++c) {
                stats[c * 10 + f]        = mean[c];
                stats[2560 + c * 10 + f] = sqrtf(sq[c] / nm1f);
            }
        }
    }
    return 1;
}

static int spk_bias_norm_256(const float bias[SPK_DIM], float out_256[SPK_DIM]) {
    double norm = 0.0;
    for (int i = 0; i < SPK_DIM; ++i) {
        const float v = out_256[i] + bias[i];
        out_256[i]    = v;
        norm         += (double) v * (double) v;
    }
    if (!isfinite(norm) || norm <= 1e-12) return 0;
    const float inv = (float) (1.0 / sqrt(norm));
    for (int i = 0; i < SPK_DIM; ++i) out_256[i] *= inv;
    return 1;
}

#if ORE_DESKTOP_X86
static int pool_and_project_weighted(const ore_speaker * m, const float * b, int t_out,
                                     int first, int last, const float * weights, float * out_256) {
    float stats[SPK_FC_IN];
    if (!spk_pool_stats(b, t_out, first, last, weights, stats)) return 0;
    m->k->gemv_f32(m->fc_weight, SPK_DIM, SPK_FC_IN, stats, out_256);
    return spk_bias_norm_256(m->fc_bias, out_256);
}

static int pool_and_project(const ore_speaker * m, const float * b, int t_out,
                            int first, int last, float * out_256) {
    return pool_and_project_weighted(m, b, t_out, first, last, NULL, out_256);
}
#else  // ORE_DESKTOP_X86
static int pool_and_project_weighted(const ore_speaker * m, const float * b, int t_out,
                                     int first, int last, const float * weights, float * out_256) {
    if (first < 0) first = 0;
    if (last > t_out) last = t_out;
    int n = last - first;
    if (n < 2) return 0;

    int    use_w = 0;
    double w_sum = 0.0, w_sq = 0.0, denom = 0.0;
    if (weights) {
        for (int i = 0; i < n; ++i) {
            const double wi = (double) weights[first + i];
            if (wi > 0.0) {
                w_sum += wi;
                w_sq  += wi * wi;
            }
        }
        if (w_sum > 1e-12 && w_sq > 0.0) {
            const double n_eff = (w_sum * w_sum) / w_sq;
            denom              = w_sum - (w_sq / w_sum);
            if (n_eff >= 1.5 && denom > 1e-12) use_w = 1;
        }
    }

    float stats[SPK_FC_IN];
    if (use_w) {
        for (int c = 0; c < SPK_DIM; ++c) {
            for (int f = 0; f < 10; ++f) {
                const float * p    = b + ((size_t) f * (size_t) t_out + (size_t) first) * SPK_DIM + c;
                double        mean = 0.0;
                for (int i = 0; i < n; ++i) {
                    const double wi = (double) weights[first + i];
                    if (wi > 0.0) mean += wi * (double) p[(size_t) i * SPK_DIM];
                }
                mean /= w_sum;
                double sq = 0.0;
                for (int i = 0; i < n; ++i) {
                    const double wi = (double) weights[first + i];
                    if (wi > 0.0) {
                        const double d = (double) p[(size_t) i * SPK_DIM] - mean;
                        sq            += wi * d * d;
                    }
                }
                double var               = sq / denom;
                if (var < 0.0) var       = 0.0;
                stats[c * 10 + f]        = (float) mean;
                stats[2560 + c * 10 + f] = sqrtf((float) var);
            }
        }
    } else {
        for (int c = 0; c < SPK_DIM; ++c) {
            for (int f = 0; f < 10; ++f) {
                const float * p    = b + ((size_t) f * (size_t) t_out + (size_t) first) * SPK_DIM + c;
                float         mean = 0.0f;
                for (int i = 0; i < n; ++i) mean += p[(size_t) i * SPK_DIM];
                mean /= (float) n;
                float sq = 0.0f;
                for (int i = 0; i < n; ++i) {
                    float d = p[(size_t) i * SPK_DIM] - mean;
                    sq     += d * d;
                }
                stats[c * 10 + f]        = mean;
                stats[2560 + c * 10 + f] = sqrtf(sq / (float) (n - 1));
            }
        }
    }

    m->k->gemv_f32(m->fc_weight, SPK_DIM, SPK_FC_IN, stats, out_256);
    double norm = 0.0;
    for (int i = 0; i < SPK_DIM; ++i) {
        float v    = out_256[i] + m->fc_bias[i];
        out_256[i] = v;
        norm      += (double) v * (double) v;
    }
    if (!isfinite(norm) || norm <= 1e-12) return 0;
    float inv = (float) (1.0 / sqrt(norm));
    for (int i = 0; i < SPK_DIM; ++i) out_256[i] *= inv;
    return 1;
}

static int pool_and_project(const ore_speaker * m, const float * b, int t_out,
                            int first, int last, float * out_256) {
    return pool_and_project_weighted(m, b, t_out, first, last, NULL, out_256);
}
#endif  // ORE_DESKTOP_X86

// Batched CPU window statistics pooling + packed SIMD GEMM over `fc_weight`
// (5.24 MB), streaming `fc_weight` once per <= 64 windows instead of once per
// window. Bit-deterministic across thread counts. Returns 1 on success, 0 on OOM.
enum { SPK_PROJ_BATCH = 64 };

typedef struct {
    const ore_speaker * m;
    const float *       b;
    int                 t_out;
    const int *         rlo;
    const int *         rhi;
    const float *       weights;
    float *             stats;
    float *             packed;
    uint8_t *           valid;
    float *             out_embs;
    int                 chunk;
} spk_proj_ctx;

static void job_spk_pool_stats(void * v, int begin, int end, int thread) {
    const spk_proj_ctx * c = (const spk_proj_ctx *) v;
    (void) thread;
    for (int i = begin; i < end; ++i) {
        float * st  = c->stats + (size_t) i * SPK_FC_IN;
        const int ok = spk_pool_stats(c->b, c->t_out, c->rlo[i], c->rhi[i], c->weights, st);
        c->valid[i]  = (uint8_t) ok;
        if (!ok) memset(st, 0, SPK_FC_IN * sizeof(float));
    }
}

static void job_spk_pack_stats(void * v, int begin, int end, int thread) {
    const spk_proj_ctx * c = (const spk_proj_ctx *) v;
    (void) thread;
    c->m->k->pack16(c->stats, SPK_FC_IN, c->chunk, SPK_FC_IN, begin, end, c->packed);
}

static void job_spk_fc_gemm(void * v, int begin, int end, int thread) {
    const spk_proj_ctx * c = (const spk_proj_ctx *) v;
    (void) thread;
    c->m->k->gemm_f32(c->m->fc_weight, 0, SPK_FC_IN, SPK_FC_IN, begin, end, c->packed, c->chunk, c->out_embs, SPK_DIM,
                      NULL);
}

static int spk_project_ranges_cpu(const ore_speaker * m, const float * b, int t_out,
                                  const int * rlo, const int * rhi, int n_ranges,
                                  const float * weights, float * out_embs) {
    if (n_ranges <= 0) return 1;
    if (n_ranges == 1) {
        if (!pool_and_project_weighted(m, b, t_out, rlo[0], rhi[0], weights, out_embs)) {
            memset(out_embs, 0, SPK_DIM * sizeof(float));
        }
        return 1;
    }
    const int cap    = ORE_MIN(n_ranges, SPK_PROJ_BATCH);
    const int max_tb = ore_frame_blocks(cap);
    float *   stats  = (float *) ore_alloc((size_t) cap * SPK_FC_IN * sizeof(float));
    float *   packed = (float *) ore_alloc((size_t) max_tb * SPK_FC_IN * ORE_FB * sizeof(float));
    uint8_t * valid  = (uint8_t *) malloc((size_t) cap);
    if (!stats || !packed || !valid) {
        ore_free(stats);
        ore_free(packed);
        free(valid);
        return 0;
    }
    for (int off = 0; off < n_ranges; off += SPK_PROJ_BATCH) {
        const int    chunk = ORE_MIN(SPK_PROJ_BATCH, n_ranges - off);
        const int    ntb   = ore_frame_blocks(chunk);
        float *      embs  = out_embs + (size_t) off * SPK_DIM;
        spk_proj_ctx ctx   = { m, b, t_out, rlo + off, rhi + off, weights, stats, packed, valid, embs, chunk };
        ore_parallel_for(m->pool, chunk, 2, job_spk_pool_stats, &ctx);
        ore_parallel_for(m->pool, ntb, 1, job_spk_pack_stats, &ctx);
        ore_parallel_for(m->pool, SPK_DIM, 12, job_spk_fc_gemm, &ctx);
        for (int i = 0; i < chunk; ++i) {
            float * ei = embs + (size_t) i * SPK_DIM;
            if (!valid[i] || !spk_bias_norm_256(m->fc_bias, ei)) memset(ei, 0, SPK_DIM * sizeof(float));
        }
    }
    ore_free(stats);
    ore_free(packed);
    free(valid);
    return 1;
}

// ---- scratch management & input checks --------------------------------------

#if ORE_SPEAKER_METAL
// Allocates only `plane_b` (`10 * steps * SPK_DIM` floats) for the Metal path,
// avoiding the ~60 MB CPU Stage-0 activation planes when GPU executes ResNet.
static int ensure_plane_b(ore_speaker * m, int steps) {
    const size_t need = (size_t) ORE_MAX(steps, 1) * 10u * SPK_DIM;
    if (need <= m->plane_cap && m->plane_b) return 1;
    float * b = (float *) ore_alloc(need * sizeof(float));
    if (!b) return 0;
    ore_free(m->plane_a);
    ore_free(m->plane_b);
    m->plane_a   = NULL;
    m->plane_b   = b;
    m->plane_cap = need;
    return 1;
}
#endif

static int ensure_planes(ore_speaker * m, int frames) {
    size_t need = (size_t) frames * SPK_BANDS * 32u;
    if (need <= m->plane_cap && m->plane_a && m->plane_b) return 1;
    float * a = (float *) ore_alloc(need * 2u * sizeof(float));
    float * b = (float *) ore_alloc(need * sizeof(float));
    if (!a || !b) {
        ore_free(a);
        ore_free(b);
        return 0;
    }
    ore_free(m->plane_a);
    ore_free(m->plane_b);
    m->plane_a   = a;
    m->plane_b   = b;
    m->plane_cap = need;
    return 1;
}

static void release_oversized_planes(ore_speaker * m) {
    if (m->plane_cap > SPK_KEEP_PLANE_CAP) {
        ore_free(m->plane_a);
        ore_free(m->plane_b);
        m->plane_a   = NULL;
        m->plane_b   = NULL;
        m->plane_cap = 0;
    }
}

// ---- working ahead on a clip that is still growing ---------------------------
//
// A step of the network looks SPK_REACH frames to both sides, and a frame is
// levelled over half a window to both sides. What lies further back than that
// stays as it is, whatever is said next, so it can be done while the person
// speaks. Frames, levelling and steps are the same as in a clip that comes at
// once, and so is every bit of the result.

#define SPK_REACH  112 // frames of 10 ms: 1 + 6, 1 + 7 * 2, 2 + 11 * 4, 4 + 5 * 8 along the four stages
#define SPK_STRIDE 8
#define SPK_OUT    (10 * SPK_DIM)

static int spk_frames(int n_samples) {
    return n_samples < 400 ? 0 : (n_samples - 400) / 160 + 1;
}

// How many steps of a clip no later sample can change.
static int spk_settled(int n_samples) {
    const int frames = spk_frames(n_samples);
    if (frames <= ORE_SPEAKER_DEFAULT_CMVN) return 0;  // levelled as a whole so far
    const int still = frames - ORE_SPEAKER_DEFAULT_CMVN / 2;
    return still > SPK_REACH ? (still - SPK_REACH - 1) / SPK_STRIDE + 1 : 0;
}

static int spk_room(float ** p, int * cap, int need, int width) {
    if (need <= *cap) return 1;
    const int room = ORE_MAX(need, *cap + *cap / 2);
    float *   more = (float *) realloc(*p, (size_t) room * (size_t) width * sizeof(float));
    if (!more) return 0;
    *p   = more;
    *cap = room;
    return 1;
}

void ore_speaker_forget(ore_speaker * spk) {
    if (!spk) return;
    free(spk->ahead.pcm);
    free(spk->ahead.mel);
    free(spk->ahead.out);
    memset(&spk->ahead, 0, sizeof(spk->ahead));
}

// Whether the clip begins with what was heard so far, or the other way round.
static int is_same_clip(const spk_ahead * a, const float * pcm, int n) {
    const int both = ORE_MIN(a->n_pcm, n);
    return both == 0 || memcmp(a->pcm, pcm, (size_t) both * sizeof(float)) == 0;
}

// Takes in the new end of the clip.
static int hear_on(ore_speaker * m, const float * pcm, int n) {
    spk_ahead * a      = &m->ahead;
    const int   frames = spk_frames(n);
    if (!is_same_clip(a, pcm, n) || n < a->n_pcm) a->n_pcm = a->n_mel = a->settled = a->total = a->n_whole = 0;
    if (!spk_room(&a->pcm, &a->cap_pcm, n, 1) || !spk_room(&a->mel, &a->cap_mel, frames, SPK_BANDS)) return 0;
    if (n > a->n_pcm) {
        memcpy(a->pcm + a->n_pcm, pcm + a->n_pcm, (size_t) (n - a->n_pcm) * sizeof(float));
    }
    a->n_pcm = n;
    if (frames > a->n_mel) {
        int gpu_ok = 0;
#if ORE_SPEAKER_METAL
        if (m->gpu_enabled) {
            gpu_ok = (ore_speaker_metal_mel_rows(m, a->pcm, a->n_pcm, a->n_mel, frames, a->mel) == 1);
        }
#endif
        if (!gpu_ok) {
            frontend_ctx ctx = { m, a->pcm, a->n_mel, frames, NULL, a->mel };
            ore_parallel_for(m->pool, frames - a->n_mel, 16, job_frontend, &ctx);
        }
        a->n_mel = frames;
    }
    return 1;
}

static void keep_step(float * step, const float * b, int steps, int at) {
    for (int f = 0; f < 10; ++f) {
        memcpy(step + (size_t) f * SPK_DIM, b + ((size_t) f * (size_t) steps + (size_t) at) * SPK_DIM,
               SPK_DIM * sizeof(float));
    }
}

static int emb_is_valid(const float emb[SPK_DIM]) {
    float s = 0.0f;
    for (int i = 0; i < SPK_DIM; ++i) s += emb[i] * emb[i];
    return isfinite(s) && s > 0.25f;
}

static void spk_centered_range(int t_out, int t, int win_steps, int * out_lo, int * out_hi) {
    int lo = t - win_steps / 2;
    int hi = lo + win_steps;
    if (lo < 0) {
        lo = 0;
        hi = win_steps;
    }
    if (hi > t_out) {
        hi = t_out;
        lo = t_out - win_steps;
        if (lo < 0) lo = 0;
    }
    *out_lo = lo;
    *out_hi = hi;
}

// The network over the frames [from, to) of a levelled clip in plane_a.
// Optionally fuses batched window pooling + FC projection into the same GPU pass.
static int run_window_ex(ore_speaker * m, int frames, int from, int to,
                         const int * rlo, const int * rhi, int nr, float * out_embs, int * out_proj_ok,
                         const spk_watch * watch) {
    if (out_proj_ok) *out_proj_ok = 0;
    const int window = to - from;
    if (window != frames) {
        for (int f = 0; f < SPK_BANDS; ++f) {
            memmove(m->plane_a + (size_t) f * (size_t) window,
                    m->plane_a + (size_t) f * (size_t) frames + (size_t) from, (size_t) window * sizeof(float));
        }
    }
#if ORE_SPEAKER_METAL
    if (m->gpu_enabled) {
        const int rc = ore_speaker_metal_resnet(
            m, m->plane_a, window, m->plane_b, rlo, rhi, nr, out_embs,
            watch ? watch->stop : NULL, watch ? watch->user : NULL);
        if (rc == 0) return 0;  /* aborted */
        if (rc == 1) {
            if (out_proj_ok) *out_proj_ok = (nr > 0);
            return (window + SPK_STRIDE - 1) / SPK_STRIDE;
        }
    }
#else
    (void) rlo; (void) rhi; (void) nr; (void) out_embs;
#endif
    m->used_gpu = 0;
    return run_resnet(m, window, m->plane_a, m->plane_b, watch);
}

static int run_window(ore_speaker * m, int frames, int from, int to, const spk_watch * watch) {
    return run_window_ex(m, frames, from, to, NULL, NULL, 0, NULL, NULL, watch);
}

// plane_a also has to hold the levelled frames of the whole clip.
static int window_planes(ore_speaker * m, int window, int frames) {
    return ensure_planes(m, ORE_MAX(window, ORE_MAX(frames / 64 + 1, (frames + SPK_STRIDE - 1) / SPK_STRIDE)));
}

ore_status ore_speaker_work_ahead(ore_speaker * spk, const float * samples, int n_samples,
                                  int (*stop)(void *), void * user) {
    if (!spk || n_samples < 0 || (n_samples > 0 && !samples)) return ORE_ERR_INVALID;
    if (n_samples > ORE_SPEAKER_MAX_SAMPLES) return ORE_OK;
    const spk_watch watch = { stop, user };
    spk_ahead *     a     = &spk->ahead;
    a->follows            = 1;
    if (!hear_on(spk, samples, n_samples)) {
        ore_speaker_forget(spk);
        return ORE_ERR_MEMORY;
    }
    const int settled = spk_settled(n_samples);
    if (settled <= a->settled) return ORE_OK;
    const int frames = a->n_mel;
    const int still  = frames - ORE_SPEAKER_DEFAULT_CMVN / 2;
    const int skip   = ORE_MAX(0, a->settled - SPK_REACH / SPK_STRIDE);
    if (!spk_room(&a->out, &a->cap_out, settled, SPK_OUT)) return ORE_ERR_MEMORY;
    int steps = 0;
#if ORE_SPEAKER_METAL
    if (spk->gpu_enabled) {
        const int win_steps = (still - skip * SPK_STRIDE + SPK_STRIDE - 1) / SPK_STRIDE;
        if (!ensure_plane_b(spk, win_steps)) return ORE_ERR_MEMORY;
        const int rc = ore_speaker_metal_from_mel_rows(
            spk, a->mel, frames, ORE_SPEAKER_DEFAULT_CMVN, skip * SPK_STRIDE, still,
            spk->plane_b, NULL, NULL, 0, NULL, stop, user);
        if (rc == 0) {
            release_oversized_planes(spk);
            return ORE_ERR_ABORTED;
        }
        if (rc == 1) steps = win_steps;
    }
#endif
    if (!steps) {
        if (!window_planes(spk, still - skip * SPK_STRIDE, frames) ||
            !run_frontend(spk, a->pcm, a->mel, frames, frames, ORE_SPEAKER_DEFAULT_CMVN, spk->plane_a)) {
            return ORE_ERR_MEMORY;
        }
        steps = run_window(spk, frames, skip * SPK_STRIDE, still, &watch);
    }
    if (steps && !stopped(&watch)) {
        for (int s = a->settled; s < settled; ++s) {
            keep_step(a->out + (size_t) s * SPK_OUT, spk->plane_b, steps, s - skip);
        }
        a->settled = settled;
        a->n_whole = 0;
    }
    release_oversized_planes(spk);
    return steps ? ORE_OK : ORE_ERR_ABORTED;
}

// The network over a whole clip, [10][steps][SPK_DIM] in plane_b. What was
// done ahead on the same sound is not done again. When `nr > 0` and Metal is
// active, fuses batched window pooling + FC projection into the same GPU pass
// (when `done == 0`) or runs a single GPU projection pass over stitched `plane_b`.
static int run_network_ex(ore_speaker * m, const float * pcm, int n_samples, int frames, int cmvn,
                          const int * rlo, const int * rhi, int nr, float * out_embs, int * out_proj_ok,
                          const spk_watch * watch, int * out_steps) {
    spk_ahead * a       = &m->ahead;
    const int   steps   = (frames + SPK_STRIDE - 1) / SPK_STRIDE;
    int         is_kept = cmvn == ORE_SPEAKER_DEFAULT_CMVN && a->follows && is_same_clip(a, pcm, n_samples);
    int         done    = 0, n_mel = 0;
    *out_steps          = 0;
    if (out_proj_ok) *out_proj_ok = 0;
    if (is_kept) {
        done  = n_samples == a->n_whole ? a->total : ORE_MIN(a->settled, spk_settled(n_samples));
        n_mel = ORE_MIN(a->n_mel, frames);
        // A shorter clip takes what is there and leaves the longer one alone.
        is_kept = n_samples >= a->n_pcm && hear_on(m, pcm, n_samples) &&
                  spk_room(&a->out, &a->cap_out, steps, SPK_OUT);
    }
    const int skip      = ORE_MAX(0, done - SPK_REACH / SPK_STRIDE);
    const int fuse_proj = (done == 0 && nr > 0 && out_embs != NULL);
    int       fused_ok  = 0;
    int       ran_gpu   = 0;
#if ORE_SPEAKER_METAL
    if (m->gpu_enabled) {
        if (!ensure_plane_b(m, steps)) return 0;
        if (done < steps) {
            int rc = -1;
            const int more = (frames - skip * SPK_STRIDE + SPK_STRIDE - 1) / SPK_STRIDE;
            if (done == 0) {
                if (is_kept && n_mel >= frames) {
                    rc = ore_speaker_metal_from_mel_rows(
                        m, a->mel, frames, cmvn, 0, frames, m->plane_b,
                        fuse_proj ? rlo : NULL, fuse_proj ? rhi : NULL,
                        fuse_proj ? nr : 0, fuse_proj ? out_embs : NULL,
                        watch ? watch->stop : NULL, watch ? watch->user : NULL);
                } else {
                    rc = ore_speaker_metal_full(
                        m, pcm, n_samples, frames, cmvn, m->plane_b,
                        fuse_proj ? rlo : NULL, fuse_proj ? rhi : NULL,
                        fuse_proj ? nr : 0, fuse_proj ? out_embs : NULL,
                        watch ? watch->stop : NULL, watch ? watch->user : NULL);
                }
            } else if (a->n_mel >= frames) {
                rc = ore_speaker_metal_from_mel_rows(
                    m, a->mel, frames, cmvn, skip * SPK_STRIDE, frames, m->plane_b,
                    NULL, NULL, 0, NULL,
                    watch ? watch->stop : NULL, watch ? watch->user : NULL);
            }
            if (rc == 0) return 1;  /* aborted */
            if (rc == 1) {
                ran_gpu  = 1;
                fused_ok = fuse_proj;
                if (stopped(watch)) return 1;
                if (is_kept) {
                    for (int s = done; s < steps; ++s) keep_step(a->out + (size_t) s * SPK_OUT, m->plane_b, more, s - skip);
                    a->settled = ORE_MAX(a->settled, spk_settled(n_samples));
                    a->total   = steps;
                    a->n_whole = n_samples;
                } else if (done > 0) {
                    float * tmp = (float *) malloc((size_t) more * SPK_OUT * sizeof(float));
                    if (!tmp) return 0;
                    memcpy(tmp, m->plane_b, (size_t) more * SPK_OUT * sizeof(float));
                    for (int f = 0; f < 10; ++f) {
                        for (int s = done; s < steps; ++s) {
                            memcpy(m->plane_b + ((size_t) f * (size_t) steps + (size_t) s) * SPK_DIM,
                                   tmp + ((size_t) f * (size_t) more + (size_t) (s - skip)) * SPK_DIM,
                                   SPK_DIM * sizeof(float));
                        }
                    }
                    free(tmp);
                }
            }
        } else {
            ran_gpu = 1;
        }
    }
#endif
    if (!ran_gpu) {
        if (!window_planes(m, done < steps ? frames - skip * SPK_STRIDE : 0, frames)) return 0;
        if (done < steps) {
            if (!run_frontend(m, pcm, a->mel, is_kept ? frames : n_mel, frames, cmvn, m->plane_a)) return 0;
            const int more = run_window_ex(m, frames, skip * SPK_STRIDE, frames,
                                           fuse_proj ? rlo : NULL, fuse_proj ? rhi : NULL,
                                           fuse_proj ? nr : 0, fuse_proj ? out_embs : NULL,
                                           &fused_ok, watch);
            if (!more || stopped(watch)) return 1;  // told to stop
            if (is_kept) {
                for (int s = done; s < steps; ++s) keep_step(a->out + (size_t) s * SPK_OUT, m->plane_b, more, s - skip);
                a->settled = ORE_MAX(a->settled, spk_settled(n_samples));
                a->total   = steps;
                a->n_whole = n_samples;
            } else if (done > 0) {
                memcpy(m->plane_a, m->plane_b, (size_t) more * SPK_OUT * sizeof(float));
            }
            if (done > 0) {
                for (int f = 0; f < 10; ++f) {
                    for (int s = done; s < steps && !is_kept; ++s) {
                        memcpy(m->plane_b + ((size_t) f * (size_t) steps + (size_t) s) * SPK_DIM,
                               m->plane_a + ((size_t) f * (size_t) more + (size_t) (s - skip)) * SPK_DIM,
                               SPK_DIM * sizeof(float));
                    }
                }
            }
        }
    }
    if (done > 0) {
        const int known = is_kept ? steps : done;
        for (int f = 0; f < 10; ++f) {
            for (int s = 0; s < known; ++s) {
                memcpy(m->plane_b + ((size_t) f * (size_t) steps + (size_t) s) * SPK_DIM,
                       a->out + (size_t) s * SPK_OUT + (size_t) f * SPK_DIM, SPK_DIM * sizeof(float));
            }
        }
#if ORE_SPEAKER_METAL
        ore_speaker_metal_invalidate_plane_b(m);
#endif
    }
    if (out_proj_ok) *out_proj_ok = fused_ok;
#if ORE_SPEAKER_METAL
    if (!fused_ok && nr > 0 && out_embs != NULL && m->gpu_enabled) {
        if (ore_speaker_metal_project_ranges(m, m->plane_b, steps, rlo, rhi, nr, out_embs) == 1) {
            if (out_proj_ok) *out_proj_ok = 1;
        }
    }
#endif
    *out_steps = steps;
    return 1;
}

static int run_network(ore_speaker * m, const float * pcm, int n_samples, int frames, int cmvn,
                       const spk_watch * watch, int * out_steps) {
    return run_network_ex(m, pcm, n_samples, frames, cmvn, NULL, NULL, 0, NULL, NULL, watch, out_steps);
}

static int validate_pcm(const float * samples, int n_samples) {
    if (!samples || n_samples < ORE_SPEAKER_MIN_SAMPLES || n_samples > ORE_SPEAKER_MAX_SAMPLES) return 0;
    int nonzero = 0;
    for (int i = 0; i < n_samples; ++i) {
        float s = samples[i];
        // Allow mild floating-point mic/AGC overshoot (clamped in frontend)
        // while rejecting NaN/Inf and unnormalized int16-range buffers.
        if (!isfinite(s) || fabsf(s) > 10.0f) return 0;
        if (s != 0.0f) nonzero = 1;
    }
    return nonzero;
}

static int normalize_256(const float * in, float out[SPK_DIM]) {
    if (!in) return 0;
    double norm = 0.0;
    for (int i = 0; i < SPK_DIM; ++i) {
        if (!isfinite(in[i])) return 0;
        norm += (double) in[i] * (double) in[i];
    }
    if (!isfinite(norm) || norm <= 1e-12) return 0;
    float inv = (float) (1.0 / sqrt(norm));
    for (int i = 0; i < SPK_DIM; ++i) out[i] = in[i] * inv;
    return 1;
}

static float dot256_clamped(const float a[SPK_DIM], const float b[SPK_DIM]) {
    float s = 0.0f;
    for (int i = 0; i < SPK_DIM; ++i) s += a[i] * b[i];
    if (s > 1.0f) return 1.0f;
    if (s < -1.0f) return -1.0f;
    return s;
}

static int normalize_protos(const float * protos, int n_protos, float out[ORE_SPEAKER_MAX_PROTOS][SPK_DIM]) {
    if (!protos || n_protos < 1 || n_protos > ORE_SPEAKER_MAX_PROTOS) return 0;
    for (int k = 0; k < n_protos; ++k) {
        if (!normalize_256(protos + (size_t) k * SPK_DIM, out[k])) return 0;
    }
    return 1;
}

static int validate_handicaps(const float * handicaps, int n_protos, float out[ORE_SPEAKER_MAX_PROTOS]) {
    if (n_protos < 1 || n_protos > ORE_SPEAKER_MAX_PROTOS) return 0;
    for (int k = 0; k < n_protos; ++k) {
        const float h = handicaps ? handicaps[k] : 0.0f;
        if (!isfinite(h) || h < 0.0f) return 0;
        out[k] = h;
    }
    return 1;
}

int ore_speaker_normalize_marks(const float * protos, const float * handicaps, int n_protos,
                                float out_protos[ORE_SPEAKER_MAX_PROTOS][SPK_DIM],
                                float out_handicaps[ORE_SPEAKER_MAX_PROTOS]) {
    return normalize_protos(protos, n_protos, out_protos) &&
           validate_handicaps(handicaps, n_protos, out_handicaps);
}

int ore_speaker_ahead_snapshot(const ore_speaker * spk, const float * pcm, int n_samples, int frames,
                               int * out_skip, int * out_n_mel, const float ** out_mel,
                               const float ** out_settled) {
    if (!spk || !pcm || n_samples < ORE_SPEAKER_MIN_SAMPLES || frames < 16) return 0;
    const spk_ahead * a = &spk->ahead;
    if (!a->follows || a->settled <= 0 || !a->out || !a->mel || a->n_mel <= 0) return 0;
    if (!is_same_clip(a, pcm, n_samples)) return 0;
    const int done = (n_samples == a->n_whole) ? a->total : ORE_MIN(a->settled, spk_settled(n_samples));
    if (done <= 0) return 0;
    const int t_out    = (frames + SPK_STRIDE - 1) / SPK_STRIDE;
    const int eff_done = ORE_MIN(done, t_out);
    const int skip     = ORE_MAX(0, eff_done - SPK_REACH / SPK_STRIDE);
    // Only pay the settled-step upload & stitch when work-ahead skips >= 25% of ResNet frames.
    if (eff_done < t_out && skip * SPK_STRIDE * 4 < frames) return 0;
    if (out_skip) *out_skip = skip;
    if (out_n_mel) *out_n_mel = ORE_MIN(a->n_mel, frames);
    if (out_mel) *out_mel = a->mel;
    if (out_settled) *out_settled = a->out;
    return eff_done;
}

static float apply_handicap(float sim, float handicap) {
    if (handicap == 0.0f) return sim;
    float s = sim - handicap;
    if (s > 1.0f) return 1.0f;
    if (s < -1.0f) return -1.0f;
    return s;
}

static float dot256_max_handicapped(const float a[SPK_DIM], const float protos[][SPK_DIM],
                                    const float handicaps[ORE_SPEAKER_MAX_PROTOS], int n_protos) {
    float best = apply_handicap(dot256_clamped(a, protos[0]), handicaps[0]);
    for (int k = 1; k < n_protos; ++k) {
        const float s = apply_handicap(dot256_clamped(a, protos[k]), handicaps[k]);
        if (s > best) best = s;
    }
    return best;
}

// ---- public inference API ---------------------------------------------------

ore_status ore_speaker_embed(ore_speaker * spk, const float * samples, int n_samples,
                             int cmvn_frames, float * out_embedding) {
    if (!spk || !out_embedding || !validate_pcm(samples, n_samples)) return ORE_ERR_INVALID;
    int frames = (n_samples - 400) / 160 + 1;
    if (frames < 16) frames = 16;
    const int cmvn   = (cmvn_frames == 0) ? ORE_SPEAKER_DEFAULT_CMVN : (cmvn_frames < 0 ? 0 : cmvn_frames);
    const int steps  = (frames + SPK_STRIDE - 1) / SPK_STRIDE;
    const int rlo[1] = { 0 };
    const int rhi[1] = { steps };
    int       t_out  = 0;
    int       proj_ok = 0;
    if (!run_network_ex(spk, samples, n_samples, frames, cmvn,
                        spk->gpu_enabled ? rlo : NULL, spk->gpu_enabled ? rhi : NULL,
                        spk->gpu_enabled ? 1 : 0, spk->gpu_enabled ? out_embedding : NULL,
                        &proj_ok, NULL, &t_out)) {
        release_oversized_planes(spk);
        return ORE_ERR_MEMORY;
    }
    ore_status st;
    if (proj_ok) {
        st = (t_out >= 2 && emb_is_valid(out_embedding)) ? ORE_OK : ORE_ERR_INVALID;
    } else {
        st = pool_and_project(spk, spk->plane_b, t_out, 0, t_out, out_embedding) ? ORE_OK : ORE_ERR_INVALID;
    }
    release_oversized_planes(spk);
    return st;
}

static int spk_cmp_float_asc(const void * a, const void * b) {
    const float fa = *(const float *) a;
    const float fb = *(const float *) b;
    return fa < fb ? -1 : (fa > fb ? 1 : 0);
}

static void spk_compute_step_rms(const float * samples, int n_samples, int t_out, float * rms, float * sorted_rms) {
    for (int t = 0; t < t_out; ++t) {
        const int s0 = t * ORE_SPEAKER_STEP_SAMPLES;
        const int s1 = ORE_MIN(s0 + ORE_SPEAKER_STEP_SAMPLES, n_samples);
        double    sq = 0.0;
        if (s1 > s0) {
            for (int i = s0; i < s1; ++i) {
                float v = samples[i];
                if (v > 1.0f) v = 1.0f;
                else if (v < -1.0f) v = -1.0f;
                sq += (double) v * (double) v;
            }
            rms[t] = sqrtf((float) (sq / (double) (s1 - s0)));
        } else {
            rms[t] = 0.0f;
        }
        if (sorted_rms) sorted_rms[t] = rms[t];
    }
    if (sorted_rms && t_out > 1) qsort(sorted_rms, (size_t) t_out, sizeof(float), spk_cmp_float_asc);
}

// Robust voiced gate that:
//  1) stays above the -78 dBFS digital floor (1.26e-4),
//  2) caps upper reference at 4x p75 (+12 dB) when p75 is active so a brief
//     loud clink or mic tap cannot raise the gate above quiet owner speech, and
//  3) gates flat, unmodulated steady beds (< 1.9 dB p95/p10 spread) to unvoiced
//     instead of flagging 100% of steady background music as voiced speech.
static float spk_voiced_threshold(const float * sorted_rms, int t_out, float * out_ref_rms) {
    if (!sorted_rms || t_out <= 0) {
        if (out_ref_rms) *out_ref_rms = 0.0f;
        return 1.26e-4f;
    }
    const int   p10_idx = (int) (((long long) (t_out - 1) * 10) / 100);
    const int   p75_idx = (int) (((long long) (t_out - 1) * 75) / 100);
    const int   p95_idx = (int) (((long long) (t_out - 1) * 95) / 100);
    const float p10_rms = sorted_rms[p10_idx];
    const float p75_rms = sorted_rms[p75_idx];
    const float p95_rms = sorted_rms[p95_idx];
    float       ref_rms = p95_rms;
    if (p75_rms >= 1.26e-4f && ref_rms > 4.0f * p75_rms) ref_rms = 4.0f * p75_rms;
    if (out_ref_rms) *out_ref_rms = ref_rms;

    float voiced_thresh = 0.015f * ref_rms;
    if (voiced_thresh < 1.26e-4f) voiced_thresh = 1.26e-4f;
    if (t_out >= 8 && p10_rms >= 1.26e-4f && ref_rms < 1.25f * p10_rms) {
        const float flat_thresh = 1.25f * p10_rms;
        if (flat_thresh > voiced_thresh) voiced_thresh = flat_thresh;
    }
    return voiced_thresh;
}

int ore_speaker_plain_step_stats(const float * samples, int n_samples, int t_out,
                                 float * out_rel_energy, float * out_voiced) {
    if (!samples || n_samples < 0 || t_out <= 0 || !out_rel_energy || !out_voiced) return 0;
    float * scratch = (float *) malloc((size_t) t_out * 4u * sizeof(float));
    if (!scratch) return 0;
    float * rms        = scratch;
    float * log_rms    = rms + t_out;
    float * sorted_rms = log_rms + t_out;
    float * sorted_log = sorted_rms + t_out;
    // 1.0 / ln(10) = 0.43429448190325182765 (avoids log10 symbol outside check-symbols allowlist).
    static const double INV_LN10 = 0.43429448190325182765;
    spk_compute_step_rms(samples, n_samples, t_out, rms, sorted_rms);
    for (int t = 0; t < t_out; ++t) {
        log_rms[t]    = (float) (log((double) rms[t] + 1e-6) * INV_LN10);
        sorted_log[t] = log_rms[t];
    }
    qsort(sorted_log, (size_t) t_out, sizeof(float), spk_cmp_float_asc);
    const float median_log =
        (t_out & 1) ? sorted_log[t_out / 2] : 0.5f * (sorted_log[t_out / 2 - 1] + sorted_log[t_out / 2]);
    const float voiced_thresh = spk_voiced_threshold(sorted_rms, t_out, NULL);
    for (int t = 0; t < t_out; ++t) {
        float rel_e = log_rms[t] - median_log;
        if (rel_e > 2.0f) rel_e = 2.0f;
        else if (rel_e < -2.0f) rel_e = -2.0f;
        out_rel_energy[t] = rel_e;
        out_voiced[t]     = (rms[t] >= voiced_thresh) ? 1.0f : 0.0f;
    }
    free(scratch);
    return 1;
}

typedef struct {
    const ore_speaker * m;
    const float *       b;
    int                 t_out;
    int                 win_steps;
    const float      (* protos)[SPK_DIM];
    const float *       handicaps;
    int                 n_protos;
    const float *       weights;
    float *             out_curve;
} scan_curve_ctx;

static int pool_centered_emb(const ore_speaker * m, const float * b, int t_out,
                             int t, int win_steps, const float * weights, float out_emb[SPK_DIM]) {
    int lo, hi;
    spk_centered_range(t_out, t, win_steps, &lo, &hi);
    return pool_and_project_weighted(m, b, t_out, lo, hi, weights, out_emb);
}

static float pool_centered_sim_multi_weighted(const ore_speaker * m, const float * b, int t_out,
                                              int t, int win_steps, const float protos[][SPK_DIM],
                                              const float handicaps[ORE_SPEAKER_MAX_PROTOS],
                                              int n_protos, const float * weights) {
    float emb[SPK_DIM];
    if (pool_centered_emb(m, b, t_out, t, win_steps, weights, emb)) {
        return dot256_max_handicapped(emb, protos, handicaps, n_protos);
    }
    return 0.0f;
}

static float pool_centered_sim(const ore_speaker * m, const float * b, int t_out,
                               int t, int win_steps, const float owner[SPK_DIM]) {
    const float (*single)[SPK_DIM] = (const float (*)[SPK_DIM]) owner;
    const float zero_h[ORE_SPEAKER_MAX_PROTOS] = { 0.0f };
    return pool_centered_sim_multi_weighted(m, b, t_out, t, win_steps, single, zero_h, 1, NULL);
}

// Accumulates each mark's handicapped likeness over the loud half of voiced
// 80 ms steps in this piece (weighted by the loud-step count so multi-piece
// clips combine consistently). Returns 1 on success, 0 on OOM.
static int spk_score_loud_half(const ore_speaker * m, const float * b, int t_out,
                               const float * rms, const float * sorted_rms, float voiced_thresh,
                               const float protos[][SPK_DIM], const float handicaps[ORE_SPEAKER_MAX_PROTOS],
                               int n_protos, double score_sum[ORE_SPEAKER_MAX_PROTOS], int * total_loud) {
    if (t_out <= 0 || n_protos <= 1) return 1;
    int v0 = 0;
    while (v0 < t_out && sorted_rms[v0] < voiced_thresh) ++v0;
    const int n_voiced = t_out - v0;
    if (n_voiced <= 0) return 1;

    if (n_voiced == 1) {
        int tv = 0;
        for (int t = 0; t < t_out; ++t) {
            if (rms[t] >= voiced_thresh) {
                tv = t;
                break;
            }
        }
        float     emb_s[SPK_DIM], emb_l[SPK_DIM];
        const int ok_s = pool_centered_emb(m, b, t_out, tv, ORE_SPEAKER_FDDT_WIN_SHORT, NULL, emb_s);
        const int ok_l = pool_centered_emb(m, b, t_out, tv, ORE_SPEAKER_FDDT_WIN_LONG, NULL, emb_l);
        if (ok_s || ok_l) {
            for (int k = 0; k < n_protos; ++k) {
                const float s = ok_s ? apply_handicap(dot256_clamped(emb_s, protos[k]), handicaps[k]) : 0.0f;
                const float l = ok_l ? apply_handicap(dot256_clamped(emb_l, protos[k]), handicaps[k]) : 0.0f;
                score_sum[k] += 0.5 * ((double) s + (double) l);
            }
            *total_loud += 1;
        }
        return 1;
    }

    int loud_idx = v0 + n_voiced / 2;
    if (t_out - loud_idx < 2) loud_idx = t_out - 2;
    const float loud_thresh = sorted_rms[loud_idx];

    float * loud_weights = (float *) malloc((size_t) t_out * sizeof(float));
    if (!loud_weights) return 0;
    int n_loud = 0;
    for (int t = 0; t < t_out; ++t) {
        if (rms[t] >= loud_thresh) {
            loud_weights[t] = 1.0f;
            ++n_loud;
        } else {
            loud_weights[t] = 0.0f;
        }
    }
    float     emb_loud[SPK_DIM];
    const int ok = (n_loud >= 2) ? pool_and_project_weighted(m, b, t_out, 0, t_out, loud_weights, emb_loud) : 0;
    free(loud_weights);
    if (ok) {
        for (int k = 0; k < n_protos; ++k) {
            const float s = apply_handicap(dot256_clamped(emb_loud, protos[k]), handicaps[k]);
            score_sum[k] += (double) s * (double) n_loud;
        }
        *total_loud += n_loud;
    }
    return 1;
}

static int spk_pick_best_proto(const double score_sum[ORE_SPEAKER_MAX_PROTOS], int n_protos, int total_loud) {
    if (n_protos <= 1 || total_loud <= 0) return 0;
    int    best   = 0;
    double best_s = score_sum[0];
    for (int k = 1; k < n_protos; ++k) {
        if (score_sum[k] > best_s) {
            best_s = score_sum[k];
            best   = k;
        }
    }
    return best;
}

static void job_scan_curve(void * v, int begin, int end, int thread) {
    const scan_curve_ctx * c = (const scan_curve_ctx *) v;
    (void) thread;
    for (int t = begin; t < end; ++t) {
        c->out_curve[t] = pool_centered_sim_multi_weighted(
            c->m, c->b, c->t_out, t, c->win_steps, c->protos, c->handicaps, c->n_protos, c->weights);
    }
}

ore_status ore_speaker_scan_marks(ore_speaker * spk, const float * samples, int n_samples,
                                  const float * protos, const float * handicaps, int n_protos,
                                  int cmvn_frames, int win_steps, float * out_whole_sim, float * out_curve,
                                  int max_steps, int * out_n_steps, int * out_best_proto) {
    if (out_best_proto) *out_best_proto = 0;
    float norm_protos[ORE_SPEAKER_MAX_PROTOS][SPK_DIM];
    float norm_handicaps[ORE_SPEAKER_MAX_PROTOS];
    if (!spk || !validate_pcm(samples, n_samples) || !normalize_protos(protos, n_protos, norm_protos) ||
        !validate_handicaps(handicaps, n_protos, norm_handicaps)) {
        return ORE_ERR_INVALID;
    }
    if (max_steps < 0 || (max_steps > 0 && !out_curve)) return ORE_ERR_INVALID;

    int cmvn = (cmvn_frames == 0) ? ORE_SPEAKER_DEFAULT_CMVN : (cmvn_frames < 0 ? 0 : cmvn_frames);
    int win  = (win_steps <= 0) ? ORE_SPEAKER_DEFAULT_WIN : win_steps;
    if (win < 2) win = 2;

    int frames = (n_samples - 400) / 160 + 1;
    if (frames < 16) frames = 16;
    int t_out;
    if (!run_network(spk, samples, n_samples, frames, cmvn, NULL, &t_out)) {
        release_oversized_planes(spk);
        return ORE_ERR_MEMORY;
    }
    if (out_n_steps) *out_n_steps = t_out;

    // Build per-80ms voiced-energy pooling weights so silent frames inside a
    // 1.28 s scan window do not dilute short replies or sharp turn boundaries.
    float * rms        = t_out > 0 ? (float *) malloc((size_t) t_out * sizeof(float)) : NULL;
    float * sorted_rms = t_out > 0 ? (float *) malloc((size_t) t_out * sizeof(float)) : NULL;
    float * weights    = t_out > 0 ? (float *) malloc((size_t) t_out * sizeof(float)) : NULL;
    if (t_out > 0 && (!rms || !sorted_rms || !weights)) {
        free(rms);
        free(sorted_rms);
        free(weights);
        release_oversized_planes(spk);
        return ORE_ERR_MEMORY;
    }
    float voiced_thresh = 1.26e-4f;
    if (t_out > 0) {
        spk_compute_step_rms(samples, n_samples, t_out, rms, sorted_rms);
        float ref_rms = 0.0f;
        voiced_thresh = spk_voiced_threshold(sorted_rms, t_out, &ref_rms);
        const float cap_rms = ref_rms > 0.0f ? 2.0f * ref_rms : 1.0f;
        for (int t = 0; t < t_out; ++t) {
            weights[t] = (rms[t] >= voiced_thresh) ? ORE_MIN(rms[t], cap_rms) : 0.0f;
        }
    }

    if (out_whole_sim) {
        float emb[SPK_DIM];
        if (!pool_and_project_weighted(spk, spk->plane_b, t_out, 0, t_out, weights, emb)) {
            free(rms);
            free(sorted_rms);
            free(weights);
            release_oversized_planes(spk);
            return ORE_ERR_INVALID;
        }
        *out_whole_sim = dot256_max_handicapped(emb, norm_protos, norm_handicaps, n_protos);
    }

    if (out_best_proto && n_protos > 1 && t_out > 0) {
        double score_sum[ORE_SPEAKER_MAX_PROTOS] = { 0.0 };
        int    total_loud                        = 0;
        if (!spk_score_loud_half(spk, spk->plane_b, t_out, rms, sorted_rms, voiced_thresh, norm_protos,
                                 norm_handicaps, n_protos, score_sum, &total_loud)) {
            free(rms);
            free(sorted_rms);
            free(weights);
            release_oversized_planes(spk);
            return ORE_ERR_MEMORY;
        }
        *out_best_proto = spk_pick_best_proto(score_sum, n_protos, total_loud);
    }

    if (out_curve && max_steps > 0) {
#if ORE_DESKTOP_X86
        const int n_write = ORE_MIN(t_out, max_steps);
        int       batched = 0;
        if (n_write >= 2) {
            int *   rlo  = (int *) malloc((size_t) n_write * 2u * sizeof(int));
            float * embs = (float *) malloc((size_t) n_write * SPK_DIM * sizeof(float));
            if (rlo && embs) {
                int * rhi = rlo + n_write;
                for (int t = 0; t < n_write; ++t) spk_centered_range(t_out, t, win, &rlo[t], &rhi[t]);
                if (spk_project_ranges_cpu(spk, spk->plane_b, t_out, rlo, rhi, n_write, weights, embs)) {
                    for (int t = 0; t < n_write; ++t) {
                        const float * et = embs + (size_t) t * SPK_DIM;
                        out_curve[t]     = emb_is_valid(et)
                                               ? dot256_max_handicapped(et, norm_protos, norm_handicaps, n_protos)
                                               : 0.0f;
                    }
                    batched = 1;
                }
            }
            free(rlo);
            free(embs);
        }
        if (!batched) {
            scan_curve_ctx ctx = { spk, spk->plane_b, t_out, win, norm_protos, norm_handicaps, n_protos, weights, out_curve };
            ore_parallel_for(spk->pool, n_write, 4, job_scan_curve, &ctx);
        }
#else  // ORE_DESKTOP_X86
        int n_write = ORE_MIN(t_out, max_steps);
        scan_curve_ctx ctx = { spk, spk->plane_b, t_out, win, norm_protos, norm_handicaps, n_protos, weights, out_curve };
        ore_parallel_for(spk->pool, n_write, 4, job_scan_curve, &ctx);
#endif  // ORE_DESKTOP_X86
    }
    free(rms);
    free(sorted_rms);
    free(weights);
    release_oversized_planes(spk);
    return ORE_OK;
}

ore_status ore_speaker_scan_multi(ore_speaker * spk, const float * samples, int n_samples,
                                  const float * protos, int n_protos, int cmvn_frames, int win_steps,
                                  float * out_whole_sim, float * out_curve, int max_steps, int * out_n_steps) {
    return ore_speaker_scan_marks(spk, samples, n_samples, protos, NULL, n_protos, cmvn_frames, win_steps,
                                  out_whole_sim, out_curve, max_steps, out_n_steps, NULL);
}

ore_status ore_speaker_scan(ore_speaker * spk, const float * samples, int n_samples,
                            const float * owner_embedding, int cmvn_frames, int win_steps,
                            float * out_whole_sim, float * out_curve, int max_steps, int * out_n_steps) {
    return ore_speaker_scan_marks(spk, samples, n_samples, owner_embedding, NULL, 1, cmvn_frames, win_steps,
                                  out_whole_sim, out_curve, max_steps, out_n_steps, NULL);
}

// ---- whose part it is ---------------------------------------------------------

#define SPK_PAUSE      7      // 140 ms of quiet, in 20 ms, are a pause
#define SPK_PART_SAID  19     // voiced steps a part has at least: 1.5 s
#define SPK_ONE_VOICE  0.40f  // two neighbours at least this alike are one part
#define SPK_TWO_VOICES 0.35f  // the two sides of a border inside a piece are less alike
#define SPK_OWNER      0.50f  // the part most like the owner is his from here
#define SPK_OWNER_TOO  0.80f  // another part: likeness to him and to that part together
#define SPK_MIXED      0.20f  // seconds of a part that agree less may hold two voices

static int spk_cmp_double_asc(const void * a, const void * b) {
    const double x = *(const double *) a, y = *(const double *) b;
    return x < y ? -1 : (x > y ? 1 : 0);
}

static double spk_percentile(const double * sorted, int n, double p) {
    const double at = p * (double) (n - 1);
    const int    k  = (int) at;
    return k + 1 < n ? sorted[k] + (at - k) * (sorted[k + 1] - sorted[k]) : sorted[n - 1];
}

int ore_pauses(const float * samples, int n_samples, int * pause, int most, uint8_t * loud) {
    const int n = n_samples / 320;
    if (n < 1) return 0;
    double * level = (double *) malloc(2u * (size_t) n * sizeof(double));
    if (!level) return -1;
    double * sorted = level + n;
    for (int i = 0; i < n; ++i) {
        const float * x   = samples + (size_t) i * 320u;
        double        sum = 0.0;
        for (int k = 0; k < 320; ++k) sum += (double) x[k] * (double) x[k];
        level[i] = sorted[i] = sqrt(sum / 320.0 + 1e-12);
    }
    qsort(sorted, (size_t) n, sizeof(double), spk_cmp_double_asc);
    // 30 dB under the loud moments, or twice the room where the room is louder.
    const double high = 0.25 * spk_percentile(sorted, n, 0.95), room = 2.0 * spk_percentile(sorted, n, 0.10);
    double       limit = ORE_MAX(1.26e-4, high * 0.126491106406735);
    limit = ORE_MIN(ORE_MAX(limit, ORE_MIN(room, high)), high);
    int found = 0, from = -1;
    for (int i = 0; i <= n; ++i) {
        const int quiet = i < n && level[i] < limit;
        if (loud && i < n) loud[i] = (uint8_t) !quiet;
        if (quiet && from < 0) from = i;
        if (quiet || from < 0) continue;
        // The middle in steps; the edges of the take are no pauses.
        if (i - from >= SPK_PAUSE && from > 0 && i < n && found < most) {
            const int step = (from + i + 4) / 8;
            if (step > 0 && (found == 0 || pause[found - 1] < step)) pause[found++] = step;
        }
        from = -1;
    }
    free(level);
    return found;
}

typedef struct {
    int   from, to;  // steps
    int   said;      // voiced ones among them
    int   his;       // the owner's
    float alike;     // to his sample
    float mark[SPK_DIM];
} spk_part;

static void mark_part(const ore_speaker * m, const float * b, int t_out, spk_part * p) {
    if (!pool_and_project(m, b, t_out, p->from, p->to, p->mark)) memset(p->mark, 0, sizeof(p->mark));
}

// One voice can take over from another without any pause. Where the two sides of a
// piece, 1.5 s of voice each, sound least alike, it is cut in two, and so on.
static int cut_by_voice(const ore_speaker * m, const float * b, int t_out, const int * said, int from, int to,
                        int * cut, int n) {
    if (to - from < 2 * SPK_PART_SAID) return n;
    float least = 2.0f;
    int   at    = 0;
#if ORE_DESKTOP_X86
    const int max_cand = (to - from) / 3 + 1;
    int *     cand_c   = (int *) malloc((size_t) max_cand * 5u * sizeof(int));
    if (cand_c) {
        int * rlo = cand_c + max_cand;
        int * rhi = rlo + 2 * max_cand;
        int   nc  = 0;
        for (int c = from + 4; c < to - 3; c += 3) {
            if (said[c] - said[from] < SPK_PART_SAID || said[to] - said[c] < SPK_PART_SAID) continue;
            cand_c[nc]      = c;
            rlo[2 * nc]     = from;
            rhi[2 * nc]     = c;
            rlo[2 * nc + 1] = c;
            rhi[2 * nc + 1] = to;
            ++nc;
        }
        if (nc == 0) {
            free(cand_c);
            return n;
        }
        float * embs = (float *) malloc((size_t) (2 * nc) * SPK_DIM * sizeof(float));
        int     ok   = 0;
        if (embs) {
#if ORE_SPEAKER_METAL
            if (m->gpu_enabled && m->used_gpu) {
                ok = (ore_speaker_metal_project_ranges((ore_speaker *) m, b, t_out, rlo, rhi, 2 * nc, embs) == 1);
            }
#endif
            if (!ok) ok = spk_project_ranges_cpu(m, b, t_out, rlo, rhi, 2 * nc, NULL, embs);
        }
        if (ok) {
            for (int i = 0; i < nc; ++i) {
                const float * lm    = embs + (size_t) (2 * i) * SPK_DIM;
                const float * rm    = embs + (size_t) (2 * i + 1) * SPK_DIM;
                const float   alike = (emb_is_valid(lm) && emb_is_valid(rm)) ? dot256_clamped(lm, rm) : 0.0f;
                if (alike < least) {
                    least = alike;
                    at    = cand_c[i];
                }
            }
            free(embs);
            free(cand_c);
            if (least >= SPK_TWO_VOICES) return n;
            n        = cut_by_voice(m, b, t_out, said, from, at, cut, n);
            cut[n++] = at;
            return cut_by_voice(m, b, t_out, said, at, to, cut, n);
        }
        free(embs);
        free(cand_c);
    }
#else  // ORE_DESKTOP_X86
#if ORE_SPEAKER_METAL
    if (m->gpu_enabled && m->used_gpu) {
        const int max_cand = (to - from) / 3 + 1;
        int *     cand_c   = (int *) malloc((size_t) max_cand * 5u * sizeof(int));
        int *     rlo      = cand_c ? cand_c + max_cand : NULL;
        int *     rhi      = cand_c ? rlo + 2 * max_cand : NULL;
        int       nc       = 0;
        if (cand_c) {
            for (int c = from + 4; c < to - 3; c += 3) {
                if (said[c] - said[from] < SPK_PART_SAID || said[to] - said[c] < SPK_PART_SAID) continue;
                cand_c[nc]      = c;
                rlo[2 * nc]     = from;
                rhi[2 * nc]     = c;
                rlo[2 * nc + 1] = c;
                rhi[2 * nc + 1] = to;
                ++nc;
            }
            if (nc > 0) {
                float * embs = (float *) malloc((size_t) (2 * nc) * SPK_DIM * sizeof(float));
                if (embs && ore_speaker_metal_project_ranges((ore_speaker *) m, b, t_out, rlo, rhi, 2 * nc, embs) == 1) {
                    for (int i = 0; i < nc; ++i) {
                        const float * lm = embs + (size_t) (2 * i) * SPK_DIM;
                        const float * rm = embs + (size_t) (2 * i + 1) * SPK_DIM;
                        const float   alike = (emb_is_valid(lm) && emb_is_valid(rm)) ? dot256_clamped(lm, rm) : 0.0f;
                        if (alike < least) {
                            least = alike;
                            at    = cand_c[i];
                        }
                    }
                    free(embs);
                    free(cand_c);
                    if (least >= SPK_TWO_VOICES) return n;
                    n        = cut_by_voice(m, b, t_out, said, from, at, cut, n);
                    cut[n++] = at;
                    return cut_by_voice(m, b, t_out, said, at, to, cut, n);
                }
                free(embs);
            }
            free(cand_c);
            if (nc == 0) return n;
        }
    }
#endif
#endif  // ORE_DESKTOP_X86
    spk_part left, right;
    left.from = from;
    right.to  = to;
    for (int c = from + 4; c < to - 3; c += 3) {
        if (said[c] - said[from] < SPK_PART_SAID || said[to] - said[c] < SPK_PART_SAID) continue;
        left.to = right.from = c;
        mark_part(m, b, t_out, &left);
        mark_part(m, b, t_out, &right);
        const float alike = dot256_clamped(left.mark, right.mark);
        if (alike < least) {
            least = alike;
            at    = c;
        }
    }
    if (least >= SPK_TWO_VOICES) return n;
    n        = cut_by_voice(m, b, t_out, said, from, at, cut, n);
    cut[n++] = at;
    return cut_by_voice(m, b, t_out, said, at, to, cut, n);
}

// The take between its pauses and where the voice changes. NULL when out of memory.
static spk_part * cut_take(const ore_speaker * m, const float * b, int t_out, const float * samples, int n_samples,
                           const float * rms, float voiced_thresh, int * out_n) {
    int *     cut     = (int *) malloc(3u * ((size_t) t_out + 1u) * sizeof(int));
    int *     pause   = cut ? cut + t_out + 1 : NULL, * said = cut ? pause + t_out + 1 : NULL;
    const int n_pause = cut ? ore_pauses(samples, n_samples, pause, t_out, NULL) : -1;
    if (n_pause < 0) {
        free(cut);
        return NULL;
    }
    said[0] = 0;
    for (int t = 0; t < t_out; ++t) said[t + 1] = said[t] + (rms[t] >= voiced_thresh);
    int n = 0;
    for (int i = 0, from = 0; i <= n_pause; ++i) {
        const int to = i < n_pause && pause[i] < t_out ? pause[i] : t_out;
        if (to <= from) continue;
        n        = cut_by_voice(m, b, t_out, said, from, to, cut, n);
        cut[n++] = to;
        from     = to;
    }
    spk_part * part = (spk_part *) malloc((size_t) n * sizeof(spk_part));
    if (part) {
        for (int k = 0, from = 0; k < n; from = cut[k++]) {
            part[k].from = from;
            part[k].to   = cut[k];
            part[k].said = said[cut[k]] - said[from];
        }
        int batched = 0;
#if ORE_DESKTOP_X86
        if (n >= 2) {
            int *   rlo  = (int *) malloc((size_t) n * 2u * sizeof(int));
            float * embs = (float *) malloc((size_t) n * SPK_DIM * sizeof(float));
            if (rlo && embs) {
                int * rhi = rlo + n;
                for (int k = 0; k < n; ++k) { rlo[k] = part[k].from; rhi[k] = part[k].to; }
                int ok = 0;
#if ORE_SPEAKER_METAL
                if (m->gpu_enabled && m->used_gpu) {
                    ok = (ore_speaker_metal_project_ranges((ore_speaker *) m, b, t_out, rlo, rhi, n, embs) == 1);
                }
#endif
                if (!ok) ok = spk_project_ranges_cpu(m, b, t_out, rlo, rhi, n, NULL, embs);
                if (ok) {
                    for (int k = 0; k < n; ++k) {
                        const float * ek = embs + (size_t) k * SPK_DIM;
                        if (part[k].to - part[k].from >= 2 && emb_is_valid(ek)) {
                            memcpy(part[k].mark, ek, sizeof(part[k].mark));
                        } else {
                            memset(part[k].mark, 0, sizeof(part[k].mark));
                        }
                    }
                    batched = 1;
                }
            }
            free(rlo);
            free(embs);
        }
#else  // ORE_DESKTOP_X86
#if ORE_SPEAKER_METAL
        if (m->gpu_enabled && m->used_gpu && n >= 2) {
            int *   rlo  = (int *) malloc((size_t) n * 2u * sizeof(int));
            float * embs = (float *) malloc((size_t) n * SPK_DIM * sizeof(float));
            if (rlo && embs) {
                int * rhi = rlo + n;
                for (int k = 0; k < n; ++k) { rlo[k] = part[k].from; rhi[k] = part[k].to; }
                if (ore_speaker_metal_project_ranges((ore_speaker *) m, b, t_out, rlo, rhi, n, embs) == 1) {
                    for (int k = 0; k < n; ++k) {
                        const float * ek = embs + (size_t) k * SPK_DIM;
                        if (part[k].to - part[k].from >= 2 && emb_is_valid(ek)) {
                            memcpy(part[k].mark, ek, sizeof(part[k].mark));
                        } else {
                            memset(part[k].mark, 0, sizeof(part[k].mark));
                        }
                    }
                    batched = 1;
                }
            }
            free(rlo);
            free(embs);
        }
#endif
#endif  // ORE_DESKTOP_X86
        if (!batched) {
            for (int k = 0; k < n; ++k) mark_part(m, b, t_out, &part[k]);
        }
    }
    free(cut);
    *out_n = n;
    return part;
}

static int join_next(const ore_speaker * m, const float * b, int t_out, spk_part * part, int n, int at) {
    part[at].to    = part[at + 1].to;
    part[at].said += part[at + 1].said;
    mark_part(m, b, t_out, &part[at]);
    memmove(part + at + 1, part + at + 2, (size_t) (n - at - 2) * sizeof(spk_part));
    return n - 1;
}

// Every piece too short to tell a voice by joins the neighbour it sounds more like.
static int join_short(const ore_speaker * m, const float * b, int t_out, spk_part * part, int n) {
    while (n > 1) {
        int k = 0;
        for (int i = 1; i < n; ++i) {
            if (part[i].said < part[k].said) k = i;
        }
        if (part[k].said >= SPK_PART_SAID) break;
        const int next = k == 0 || (k + 1 < n && dot256_clamped(part[k].mark, part[k + 1].mark) >
                                                     dot256_clamped(part[k - 1].mark, part[k].mark));
        n = join_next(m, b, t_out, part, n, next ? k : k - 1);
    }
    return n;
}

// Neighbours that sound like one voice join, the most alike first.
static int join_alike(const ore_speaker * m, const float * b, int t_out, spk_part * part, int n) {
    while (n > 1) {
        float best = -2.0f;
        int   at   = 0;
        for (int i = 0; i + 1 < n; ++i) {
            const float alike = dot256_clamped(part[i].mark, part[i + 1].mark);
            if (alike > best) {
                best = alike;
                at   = i;
            }
        }
        if (best < SPK_ONE_VOICE) break;
        n = join_next(m, b, t_out, part, n, at);
    }
    return n;
}

// Which parts are the owner's. The likeness of a step stays what it is: with a
// stranger over him a part holds both, and moving its steps up or down as a whole
// costs his words.
static void judge_parts(const float protos[][SPK_DIM], const float * handicaps, int n_protos, spk_part * part, int n) {
    int best = 0;
    for (int k = 0; k < n; ++k) {
        part[k].alike = dot256_max_handicapped(part[k].mark, protos, handicaps, n_protos);
        if (part[k].alike > part[best].alike) best = k;
    }
    const int here = part[best].alike >= SPK_OWNER;
    for (int k = 0; k < n; ++k) {
        part[k].his = here && (k == best || part[k].alike + dot256_clamped(part[k].mark, part[best].mark) >= SPK_OWNER_TOO);
    }
}

// How much the seconds of a part agree with each other, 1 when it is too short to
// tell and -1 when out of memory. A mix of two voices agrees less than one does.
static float part_agrees(const ore_speaker * m, const float * b, int t_out, const float * rms, float voiced_thresh,
                         const spk_part * p) {
    enum { LONG = 13, HOP = 6, MOST = 128 };
    float (* mark)[SPK_DIM] = (float (*)[SPK_DIM]) malloc(sizeof(float) * MOST * SPK_DIM);
    if (!mark) return -1.0f;
    int n = 0;
#if ORE_DESKTOP_X86
    if (b != NULL && m->k != NULL) {
        int rlo[MOST], rhi[MOST];
        int nc = 0;
        for (int from = p->from; from + LONG <= p->to && nc < MOST; from += HOP) {
            int said = 0;
            for (int t = from; t < from + LONG; ++t) said += rms[t] >= voiced_thresh;
            if (said >= 8) {
                rlo[nc] = from;
                rhi[nc] = from + LONG;
                ++nc;
            }
        }
        if (nc == 0) goto score_pairs;
        int ok = 0;
#if ORE_SPEAKER_METAL
        if (m->gpu_enabled && m->used_gpu) {
            ok = (ore_speaker_metal_project_ranges((ore_speaker *) m, b, t_out, rlo, rhi, nc, (float *) mark) == 1);
        }
#endif
        if (!ok) ok = spk_project_ranges_cpu(m, b, t_out, rlo, rhi, nc, NULL, (float *) mark);
        if (ok) {
            for (int i = 0; i < nc; ++i) {
                if (emb_is_valid(mark[i])) {
                    if (n != i) memcpy(mark[n], mark[i], sizeof(mark[n]));
                    ++n;
                }
            }
            goto score_pairs;
        }
    }
    for (int from = p->from; from + LONG <= p->to && n < MOST; from += HOP) {
        int said = 0;
        for (int t = from; t < from + LONG; ++t) said += rms[t] >= voiced_thresh;
        if (said >= 8 && pool_and_project(m, b, t_out, from, from + LONG, mark[n])) ++n;
    }
score_pairs:;
#else  // ORE_DESKTOP_X86
#if ORE_SPEAKER_METAL
    if (m->gpu_enabled && m->used_gpu && b != NULL) {
        int rlo[MOST], rhi[MOST];
        int nc = 0;
        for (int from = p->from; from + LONG <= p->to && nc < MOST; from += HOP) {
            int said = 0;
            for (int t = from; t < from + LONG; ++t) said += rms[t] >= voiced_thresh;
            if (said >= 8) {
                rlo[nc] = from;
                rhi[nc] = from + LONG;
                ++nc;
            }
        }
        if (nc > 0 && ore_speaker_metal_project_ranges((ore_speaker *) m, b, t_out, rlo, rhi, nc, (float *) mark) == 1) {
            for (int i = 0; i < nc; ++i) {
                if (emb_is_valid(mark[i])) {
                    if (n != i) memcpy(mark[n], mark[i], sizeof(mark[n]));
                    ++n;
                }
            }
            goto score_pairs;
        }
        if (nc == 0) goto score_pairs;
    }
#endif
    for (int from = p->from; from + LONG <= p->to && n < MOST; from += HOP) {
        int said = 0;
        for (int t = from; t < from + LONG; ++t) said += rms[t] >= voiced_thresh;
        if (said >= 8 && pool_and_project(m, b, t_out, from, from + LONG, mark[n])) ++n;
    }
#if ORE_SPEAKER_METAL
score_pairs:;
#endif
#endif  // ORE_DESKTOP_X86
    // Seconds that share sound agree anyway.
    const int apart = n > 2 ? 2 : 1;
    double    sum   = 0.0;
    int       pairs = 0;
    for (int i = 0; i < n; ++i) {
        for (int j = i + apart; j < n; ++j, ++pairs) sum += (double) dot256_clamped(mark[i], mark[j]);
    }
    free(mark);
    return pairs ? (float) (sum / pairs) : 1.0f;
}

// Who speaks in these parts, added to what the pieces of the clip before them held.
// 0 when out of memory.
static int count_voices(ore_speaker * m, const float * b, int t_out, const float * rms, float voiced_thresh,
                        int knows_owner, const spk_part * part, int n) {
    int most = 0;
    for (int k = 1; k < n; ++k) {
        if (part[k].said > part[most].said) most = k;
    }
    const int is_first = m->voices.voiced == 0;
    if (!knows_owner && is_first) memcpy(m->voices.mark, part[most].mark, sizeof(m->voices.mark));
    for (int k = 0; k < n; ++k) {
        m->voices.voiced += part[k].said;
        const int is_one = knows_owner ? part[k].his
                                       : ((k == most && is_first) || dot256_clamped(part[k].mark, part[most].mark) >= SPK_ONE_VOICE) &&
                                             (is_first || dot256_clamped(part[most].mark, m->voices.mark) >= SPK_ONE_VOICE);
        if (!is_one) continue;
        m->voices.one += part[k].said;
        const float agrees = part_agrees(m, b, t_out, rms, voiced_thresh, &part[k]);
        if (agrees <= -1.0f) return 0;
        if (agrees < SPK_MIXED) m->voices.mixed += part[k].said;
    }
    return 1;
}

// The parts of the take, one voice each, with whose they are. NULL when out of memory.
static spk_part * find_parts(const ore_speaker * m, const float * b, int t_out, const float * samples, int n_samples,
                             const float * rms, float voiced_thresh, const float protos[][SPK_DIM],
                             const float * handicaps, int n_protos, int * out_n) {
    spk_part * part = cut_take(m, b, t_out, samples, n_samples, rms, voiced_thresh, out_n);
    if (!part) return NULL;
    *out_n = join_short(m, b, t_out, part, *out_n);
    *out_n = join_alike(m, b, t_out, part, *out_n);
    if (n_protos > 0) judge_parts(protos, handicaps, n_protos, part, *out_n);
    return part;
}

typedef struct {
    const ore_speaker * m;
    const float *       b;
    int                 t_out;
    const float      (* protos)[SPK_DIM];
    const float *       handicaps;
    int                 n_protos;
    const float *       rms;
    const float *       log_rms;
    float               median_log;
    float               voiced_thresh;
    const spk_part *    part;
    int                 n_parts;
    const float *       pre_emb_s;
    const float *       pre_emb_l;
    float *             out_fddt;
    float *             out_raw_long;
    float *             out_marks;
} fddt_ctx;

static void job_build_fddt(void * v, int begin, int end, int thread) {
    const fddt_ctx * c = (const fddt_ctx *) v;
    (void) thread;
    for (int t = begin; t < end; ++t) {
        float rel_e = c->log_rms[t] - c->median_log;
        if (rel_e > 2.0f) rel_e = 2.0f;
        else if (rel_e < -2.0f) rel_e = -2.0f;
        const int   voiced = (c->rms[t] >= c->voiced_thresh) ? 1 : 0;
        float       sim_s  = 0.0f;
        float       sim_l  = 0.0f;
        int         k      = 0;
        while (c->part && k + 1 < c->n_parts && t >= c->part[k].to) ++k;
        float * row      = c->out_fddt ? (c->out_fddt + (size_t) t * (size_t) ORE_SPEAKER_FDDT_DIM) : NULL;
        float * raw_row  = (c->out_raw_long && c->n_protos > 0)
                               ? (c->out_raw_long + (size_t) t * (size_t) c->n_protos)
                               : NULL;
        float * mark_row = c->out_marks ? (c->out_marks + (size_t) t * (size_t) SPK_DIM) : NULL;
        if (voiced) {
            const int     want_s = (row != NULL && c->n_protos > 0);
            float         emb_s[SPK_DIM], emb_l[SPK_DIM];
            const float * ps   = NULL;
            const float * pl   = NULL;
            int           ok_s = 0, ok_l = 0;
            if (want_s) {
                if (c->pre_emb_s) {
                    ps   = c->pre_emb_s + (size_t) t * SPK_DIM;
                    ok_s = (c->t_out >= 2) && emb_is_valid(ps);
                } else {
                    ok_s = pool_centered_emb(c->m, c->b, c->t_out, t, ORE_SPEAKER_FDDT_WIN_SHORT, NULL, emb_s);
                    ps   = emb_s;
                }
            }
            if (want_s || mark_row || raw_row) {
                if (c->pre_emb_l) {
                    pl   = c->pre_emb_l + (size_t) t * SPK_DIM;
                    ok_l = (c->t_out >= 2) && emb_is_valid(pl);
                } else {
                    ok_l = pool_centered_emb(c->m, c->b, c->t_out, t, ORE_SPEAKER_FDDT_WIN_LONG, NULL, emb_l);
                    pl   = emb_l;
                }
            }
            if (mark_row) {
                if (ok_l) memcpy(mark_row, pl, SPK_DIM * sizeof(float));
                else      memset(mark_row, 0, SPK_DIM * sizeof(float));
            }
            if (want_s) {
                float best_s   = 0.0f;
                float best_l   = 0.0f;
                float best_sum = 0.0f;
                for (int j = 0; j < c->n_protos; ++j) {
                    const float raw_s = ok_s ? dot256_clamped(ps, c->protos[j]) : 0.0f;
                    const float raw_l = ok_l ? dot256_clamped(pl, c->protos[j]) : 0.0f;
                    if (raw_row) raw_row[j] = raw_l;
                    const float s   = ok_s ? apply_handicap(raw_s, c->handicaps[j]) : 0.0f;
                    const float l   = ok_l ? apply_handicap(raw_l, c->handicaps[j]) : 0.0f;
                    const float sum = s + l;
                    if (j == 0 || sum > best_sum) {
                        best_sum = sum;
                        best_s   = s;
                        best_l   = l;
                    }
                }
                sim_s = best_s;
                sim_l = best_l;
            }
        } else {
            if (raw_row) {
                for (int j = 0; j < c->n_protos; ++j) raw_row[j] = 0.0f;
            }
            if (mark_row) memset(mark_row, 0, SPK_DIM * sizeof(float));
        }
        if (row) {
            row[0] = sim_s;
            row[1] = sim_l;
            row[2] = rel_e;
            row[3] = !voiced ? 0.0f : ((c->part && c->part[k].his) ? ORE_SPEAKER_OWNER_PART : 1.0f);
        }
    }
}

// Step rows keep energy and voicing even without owner prototypes or a marks buffer.
typedef enum { FDDT_NORMAL, FDDT_PLAIN, FDDT_VOICES, FDDT_STEPS } fddt_mode;

static ore_status build_fddt_piece(ore_speaker * spk, const float * samples, int n_samples,
                                   const float * protos, const float * handicaps, int n_protos,
                                   fddt_mode mode,
                                   float * out_fddt, float * out_raw_long, float * out_marks,
                                   int max_steps, int * out_n_steps,
                                   double * score_sum, int * total_loud, const spk_watch * watch) {
    if (out_n_steps) *out_n_steps = 0;
    if (!spk || n_samples < 0 || n_samples > ORE_SPEAKER_MAX_SAMPLES || max_steps < 0 ||
        (n_samples > 0 && !samples) || (max_steps > 0 && !out_fddt && !out_marks)) {
        return ORE_ERR_INVALID;
    }
    int nonzero = 0;
    for (int i = 0; i < n_samples; ++i) {
        const float s = samples[i];
        if (!isfinite(s) || fabsf(s) > 10.0f) return ORE_ERR_INVALID;
        if (s != 0.0f) nonzero = 1;
    }

    int frames = 0;
    int t_out  = 0;
    if (n_samples >= ORE_SPEAKER_MIN_SAMPLES) {
        frames = (n_samples - 400) / 160 + 1;
        if (frames < 16) frames = 16;
        t_out = (frames + 7) / 8;
    } else if (n_samples >= 400) {
        frames = (n_samples - 400) / 160 + 1;
        t_out  = (frames + 7) / 8;
    } else if (n_samples > 0) {
        t_out = (n_samples + ORE_SPEAKER_STEP_SAMPLES - 1) / ORE_SPEAKER_STEP_SAMPLES;
    }

    const int only_voices = mode == FDDT_VOICES;
    const int plain_only = mode == FDDT_PLAIN;
    const int no_owner = !protos && n_protos == 0;
    if (no_owner && !only_voices && mode != FDDT_STEPS) {
        if (out_n_steps) *out_n_steps = t_out;
        if (out_fddt && max_steps > 0 && t_out > 0) {
            const int n_write = ORE_MIN(t_out, max_steps);
            memset(out_fddt, 0, (size_t) n_write * (size_t) ORE_SPEAKER_FDDT_DIM * sizeof(float));
        }
        return ORE_OK;
    }

    float norm_protos[ORE_SPEAKER_MAX_PROTOS][SPK_DIM];
    float norm_handicaps[ORE_SPEAKER_MAX_PROTOS];
    if (!only_voices && !no_owner) {
        if (!normalize_protos(protos, n_protos, norm_protos) ||
            !validate_handicaps(handicaps, n_protos, norm_handicaps)) {
            return ORE_ERR_INVALID;
        }
    }

    // Digital silence or clips shorter than WeSpeaker minimum: return all-zero unvoiced outputs.
    if (!nonzero || n_samples < ORE_SPEAKER_MIN_SAMPLES) {
        if (out_n_steps) *out_n_steps = t_out;
        if (max_steps > 0 && t_out > 0) {
            const int n_write = ORE_MIN(t_out, max_steps);
            if (out_fddt) {
                memset(out_fddt, 0, (size_t) n_write * (size_t) ORE_SPEAKER_FDDT_DIM * sizeof(float));
            }
            if (out_raw_long && n_protos > 0) {
                memset(out_raw_long, 0, (size_t) n_write * (size_t) n_protos * sizeof(float));
            }
            if (out_marks) {
                memset(out_marks, 0, (size_t) n_write * (size_t) SPK_DIM * sizeof(float));
            }
        }
        return ORE_OK;
    }

#if ORE_SPEAKER_METAL
    // Zero-readback single-CB GPU plain FDDT path (skips plane_b copy, find_parts, count_voices).
    if (plain_only && !only_voices && !out_raw_long && !out_marks && (!score_sum || n_protos <= 1) &&
        spk->gpu_enabled && !spk->ahead.follows && !watch && out_fddt && max_steps > 0 && t_out > 0) {
        float * rel_e = (float *) malloc((size_t) t_out * 2u * sizeof(float));
        if (!rel_e) return ORE_ERR_MEMORY;
        float * vf = rel_e + t_out;
        if (!ore_speaker_plain_step_stats(samples, n_samples, t_out, rel_e, vf)) {
            free(rel_e);
            return ORE_ERR_MEMORY;
        }
        const int rc = ore_speaker_metal_plain_fddt(
            spk, samples, n_samples, frames,
            &norm_protos[0][0], norm_handicaps, n_protos,
            rel_e, vf, out_fddt, max_steps, NULL, NULL);
        free(rel_e);
        if (rc == 1) {
            if (out_n_steps) *out_n_steps = t_out;
            return ORE_OK;
        }
    }
#endif

    int *     gpu_rlo    = NULL;
    int *     gpu_rhi    = NULL;
    float *   batch_embs = NULL;
    int       n_batch    = 0;
    int       proj_ok    = 0;
#if ORE_SPEAKER_METAL
    const int steps_est      = (frames + SPK_STRIDE - 1) / SPK_STRIDE;
    const int need_fddt_est  = (out_fddt && max_steps > 0 && steps_est > 0);
    const int need_marks_est = (out_marks && max_steps > 0 && steps_est > 0);
    const int need_short_est = (need_fddt_est && n_protos > 0);
    const int need_long_est  = (need_short_est || need_marks_est);
    if (spk->gpu_enabled && steps_est > 0) {
        n_batch    = 1 + (need_short_est ? steps_est : 0) + (need_long_est ? steps_est : 0);
        gpu_rlo    = (int *) malloc((size_t) n_batch * 2u * sizeof(int));
        batch_embs = (float *) malloc((size_t) n_batch * SPK_DIM * sizeof(float));
        if (!gpu_rlo || !batch_embs) {
            free(gpu_rlo);
            free(batch_embs);
            release_oversized_planes(spk);
            return ORE_ERR_MEMORY;
        }
        gpu_rhi    = gpu_rlo + n_batch;
        gpu_rlo[0] = 0;
        gpu_rhi[0] = steps_est;
        if (need_short_est) {
            for (int t = 0; t < steps_est; ++t) {
                spk_centered_range(steps_est, t, ORE_SPEAKER_FDDT_WIN_SHORT, &gpu_rlo[1 + t], &gpu_rhi[1 + t]);
                spk_centered_range(steps_est, t, ORE_SPEAKER_FDDT_WIN_LONG,
                                   &gpu_rlo[1 + steps_est + t], &gpu_rhi[1 + steps_est + t]);
            }
        } else if (need_long_est) {
            for (int t = 0; t < steps_est; ++t) {
                spk_centered_range(steps_est, t, ORE_SPEAKER_FDDT_WIN_LONG, &gpu_rlo[1 + t], &gpu_rhi[1 + t]);
            }
        }
    }
#endif

    if (!run_network_ex(spk, samples, n_samples, frames, ORE_SPEAKER_DEFAULT_CMVN,
                        gpu_rlo, gpu_rhi, n_batch, batch_embs, &proj_ok, watch, &t_out)) {
        free(gpu_rlo);
        free(batch_embs);
        release_oversized_planes(spk);
        return ORE_ERR_MEMORY;
    }
    free(gpu_rlo);
    gpu_rlo = NULL;
    if (!t_out || stopped(watch)) {
        free(batch_embs);
        release_oversized_planes(spk);
        return ORE_ERR_ABORTED;
    }
    if (out_n_steps) *out_n_steps = t_out;
    if (proj_ok) {
        if (t_out >= 2 && emb_is_valid(batch_embs)) {
            memcpy(spk->voices.whole, batch_embs, sizeof(spk->voices.whole));
        } else {
            memset(spk->voices.whole, 0, sizeof(spk->voices.whole));
        }
    } else if (!pool_and_project(spk, spk->plane_b, t_out, 0, t_out, spk->voices.whole)) {
        memset(spk->voices.whole, 0, sizeof(spk->voices.whole));
    }
    const int need_fddt  = (out_fddt && max_steps > 0 && t_out > 0);
    const int need_marks = (out_marks && max_steps > 0 && t_out > 0);
    const int need_best  = (score_sum != NULL && total_loud != NULL && n_protos > 1 && t_out > 0);
    const int need_parts = !plain_only && ((need_fddt && n_protos > 0) || (only_voices && t_out > 0));
    if (!need_fddt && !need_marks && !need_parts && !need_best) {
        free(batch_embs);
        release_oversized_planes(spk);
        return ORE_OK;
    }

    float * rms        = (float *) malloc((size_t) t_out * sizeof(float));
    float * log_rms    = (float *) malloc((size_t) t_out * sizeof(float));
    float * sorted_rms = (float *) malloc((size_t) t_out * sizeof(float));
    float * sorted_log = (float *) malloc((size_t) t_out * sizeof(float));
    if (!rms || !log_rms || !sorted_rms || !sorted_log) {
        free(batch_embs);
        free(rms);
        free(log_rms);
        free(sorted_rms);
        free(sorted_log);
        release_oversized_planes(spk);
        return ORE_ERR_MEMORY;
    }

    // 1.0 / ln(10) = 0.43429448190325182765 (avoids log10 symbol outside check-symbols allowlist).
    static const double INV_LN10 = 0.43429448190325182765;
    spk_compute_step_rms(samples, n_samples, t_out, rms, sorted_rms);
    for (int t = 0; t < t_out; ++t) {
        log_rms[t]    = (float) (log((double) rms[t] + 1e-6) * INV_LN10);
        sorted_log[t] = log_rms[t];
    }
    qsort(sorted_log, (size_t) t_out, sizeof(float), spk_cmp_float_asc);

    const float median_log =
        (t_out & 1) ? sorted_log[t_out / 2] : 0.5f * (sorted_log[t_out / 2 - 1] + sorted_log[t_out / 2]);
    const float voiced_thresh = spk_voiced_threshold(sorted_rms, t_out, NULL);

    int        n_parts = 0;
    spk_part * part    = need_parts ? find_parts(spk, spk->plane_b, t_out, samples, n_samples, rms, voiced_thresh,
                                    (const float (*)[SPK_DIM]) norm_protos, norm_handicaps, n_protos, &n_parts) : NULL;
    if (need_parts && (!part || !count_voices(spk, spk->plane_b, t_out, rms, voiced_thresh, n_protos > 0, part, n_parts))) {
        free(batch_embs);
        free(part);
        free(rms);
        free(log_rms);
        free(sorted_rms);
        free(sorted_log);
        release_oversized_planes(spk);
        return ORE_ERR_MEMORY;
    }
    if (need_fddt || need_marks) {
        const int     n_write    = ORE_MIN(t_out, max_steps);
        const int     need_short = (need_fddt && n_protos > 0);
        const int     need_long  = (need_short || need_marks);
        const float * pre_s      = (proj_ok && need_short && n_batch >= 1 + 2 * t_out) ? (batch_embs + SPK_DIM) : NULL;
        const float * pre_l      = NULL;
        if (proj_ok && need_long) {
            if (need_short && n_batch >= 1 + 2 * t_out)      pre_l = batch_embs + (size_t) (1 + t_out) * SPK_DIM;
            else if (!need_short && n_batch >= 1 + t_out)    pre_l = batch_embs + SPK_DIM;
        }
        float * cpu_embs = NULL;
#if ORE_DESKTOP_X86
        const int use_cpu_batch = (!pre_l && need_long && n_write > 0);
#else
        // Keep existing FDDT calls bit-exact on non-x86; batch FC GEMM for step_marks.
        const int use_cpu_batch = (need_marks && !pre_l && need_long && n_write > 0);
#endif
        if (use_cpu_batch) {
            int n_voiced = 0;
            for (int t = 0; t < n_write; ++t) {
                if (rms[t] >= voiced_thresh) ++n_voiced;
            }
            if (n_voiced >= 2) {
                const int mult   = need_short ? 2 : 1;
                int *     v_idx  = (int *) malloc((size_t) n_voiced * (size_t) (1 + 2 * mult) * sizeof(int));
                float *   v_embs = (float *) malloc((size_t) (mult * n_voiced) * SPK_DIM * sizeof(float));
                cpu_embs         = (float *) calloc((size_t) (mult * n_write) * SPK_DIM, sizeof(float));
                if (v_idx && v_embs && cpu_embs) {
                    int * rlo = v_idx + n_voiced;
                    int * rhi = rlo + mult * n_voiced;
                    int   vi  = 0;
                    for (int t = 0; t < n_write; ++t) {
                        if (rms[t] < voiced_thresh) continue;
                        v_idx[vi] = t;
                        if (need_short) {
                            spk_centered_range(t_out, t, ORE_SPEAKER_FDDT_WIN_SHORT, &rlo[vi], &rhi[vi]);
                            spk_centered_range(t_out, t, ORE_SPEAKER_FDDT_WIN_LONG,
                                               &rlo[n_voiced + vi], &rhi[n_voiced + vi]);
                        } else {
                            spk_centered_range(t_out, t, ORE_SPEAKER_FDDT_WIN_LONG, &rlo[vi], &rhi[vi]);
                        }
                        ++vi;
                    }
                    if (spk_project_ranges_cpu(spk, spk->plane_b, t_out, rlo, rhi, mult * n_voiced, NULL, v_embs)) {
                        for (int i = 0; i < n_voiced; ++i) {
                            const int t = v_idx[i];
                            if (need_short) {
                                memcpy(cpu_embs + (size_t) t * SPK_DIM, v_embs + (size_t) i * SPK_DIM,
                                       SPK_DIM * sizeof(float));
                                memcpy(cpu_embs + (size_t) (n_write + t) * SPK_DIM,
                                       v_embs + (size_t) (n_voiced + i) * SPK_DIM, SPK_DIM * sizeof(float));
                            } else {
                                memcpy(cpu_embs + (size_t) t * SPK_DIM, v_embs + (size_t) i * SPK_DIM,
                                       SPK_DIM * sizeof(float));
                            }
                        }
                        if (need_short) {
                            pre_s = cpu_embs;
                            pre_l = cpu_embs + (size_t) n_write * SPK_DIM;
                        } else {
                            pre_l = cpu_embs;
                        }
                    }
                }
                free(v_idx);
                free(v_embs);
            }
        }
        fddt_ctx ctx = { spk, spk->plane_b, t_out, norm_protos, norm_handicaps, n_protos,
                         rms, log_rms, median_log, voiced_thresh, part, n_parts, pre_s, pre_l,
                         out_fddt, out_raw_long, out_marks };
        ore_parallel_for(spk->pool, n_write, 4, job_build_fddt, &ctx);
        free(cpu_embs);
    }

    ore_status ret = ORE_OK;
    if (need_best && !spk_score_loud_half(spk, spk->plane_b, t_out, rms, sorted_rms, voiced_thresh,
                                          norm_protos, norm_handicaps, n_protos, score_sum, total_loud)) {
        ret = ORE_ERR_MEMORY;
    }

    free(batch_embs);
    free(part);
    free(rms);
    free(log_rms);
    free(sorted_rms);
    free(sorted_log);
    release_oversized_planes(spk);
    return ret;
}

// The rows of `samples` read `most` samples at a time. The network's memory
// grows with the clip, so a long one is read in pieces of whole steps, and the
// rows join up as if it had been read at once.
static ore_status build_fddt_pieces(ore_speaker * spk, const float * samples, int n_samples, int most,
                                    const float * protos, const float * handicaps, int n_protos,
                                    fddt_mode mode,
                                    float * out_fddt, float * out_raw_long, float * out_marks,
                                    int max_steps, int * out_n_steps,
                                    int * out_best_proto, const spk_watch * watch) {
    if (out_n_steps) *out_n_steps = 0;
    if (out_best_proto) *out_best_proto = 0;
    if (n_samples < 0 || max_steps < 0) return ORE_ERR_INVALID;
    if (spk) memset(&spk->voices, 0, sizeof(spk->voices));
    double score_sum[ORE_SPEAKER_MAX_PROTOS] = { 0.0 };
    int    total_loud                        = 0;
    int    at = 0, done = 0;
    do {
        if (stopped(watch)) return ORE_ERR_ABORTED;
        int n = n_samples - at;
        // The last two pieces share what is left: a short end of its own would
        // hold too little speech to tell a voice by.
        if (n > most) n = n / 2 < most ? (n / 2 / ORE_SPEAKER_STEP_SAMPLES + 1) * ORE_SPEAKER_STEP_SAMPLES : most;
        if (n > most) n = most;
        int              steps    = 0;
        const int        room     = max_steps > done ? max_steps - done : 0;
        float *          fddt_dst = (room && out_fddt) ? (out_fddt + (size_t) done * ORE_SPEAKER_FDDT_DIM) : NULL;
        float *          raw_dst  =
            (room && out_raw_long && n_protos > 0) ? (out_raw_long + (size_t) done * (size_t) n_protos) : NULL;
        float *          mark_dst = (room && out_marks) ? (out_marks + (size_t) done * SPK_DIM) : NULL;
        const ore_status st = build_fddt_piece(
            spk, samples ? samples + at : NULL, n, protos, handicaps, n_protos, mode,
            fddt_dst, raw_dst, mark_dst, room, &steps,
            out_best_proto ? score_sum : NULL, out_best_proto ? &total_loud : NULL, watch);
        if (st != ORE_OK) return st;
        at += n;
        done += steps;
    } while (at < n_samples);
    if (n_samples > most) memset(spk->voices.whole, 0, sizeof(spk->voices.whole));
    if (stopped(watch)) return ORE_ERR_ABORTED;
    if (out_n_steps) *out_n_steps = done;
    if (out_best_proto) *out_best_proto = spk_pick_best_proto(score_sum, n_protos, total_loud);
    return ORE_OK;
}

ore_status ore_speaker_build_fddt_marks_detail(ore_speaker * spk, const float * samples, int n_samples,
                                               const float * protos, const float * handicaps, int n_protos,
                                               float * out_fddt, float * out_raw_long, int max_steps,
                                               int * out_n_steps, int * out_best_proto,
                                               int (*stop)(void *), void * user) {
    if (out_best_proto) *out_best_proto = 0;
    if (max_steps > 0 && !out_fddt) return ORE_ERR_INVALID;
    const spk_watch watch = { stop, user };
    return build_fddt_pieces(spk, samples, n_samples, ORE_SPEAKER_MAX_SAMPLES, protos, handicaps, n_protos, FDDT_NORMAL,
                             out_fddt, out_raw_long, NULL, max_steps, out_n_steps, out_best_proto,
                             stop ? &watch : NULL);
}

ore_status ore_speaker_build_fddt_plain(ore_speaker * spk, const float * samples, int n_samples,
                                        const float * protos, const float * handicaps, int n_protos,
                                        float * out_fddt, int max_steps, int * out_n_steps,
                                        int * out_best_proto, int (*stop)(void *), void * user) {
    if (out_best_proto) *out_best_proto = 0;
    if (max_steps > 0 && !out_fddt) return ORE_ERR_INVALID;
    const spk_watch watch = { stop, user };
    return build_fddt_pieces(spk, samples, n_samples, ORE_SPEAKER_MAX_SAMPLES, protos, handicaps, n_protos, FDDT_PLAIN,
                             out_fddt, NULL, NULL, max_steps, out_n_steps, out_best_proto, stop ? &watch : NULL);
}

ore_status ore_speaker_step_marks(ore_speaker * spk, const float * samples, int n,
                                  float * out_marks, float * out_fddt,
                                  const float * protos, const float * handicaps, int n_protos,
                                  int max_steps, int * out_n_steps,
                                  int (*stop)(void *), void * user) {
    if (out_n_steps) *out_n_steps = 0;
    if (max_steps > 0 && !out_marks && !out_fddt) return ORE_ERR_INVALID;
    const spk_watch watch = { stop, user };
    return build_fddt_pieces(spk, samples, n, ORE_SPEAKER_MAX_SAMPLES, protos, handicaps, n_protos, FDDT_STEPS,
                             out_fddt, NULL, out_marks, max_steps, out_n_steps, NULL, stop ? &watch : NULL);
}

ore_status ore_speaker_build_fddt_marks(ore_speaker * spk, const float * samples, int n_samples,
                                        const float * protos, const float * handicaps, int n_protos,
                                        float * out_fddt, int max_steps, int * out_n_steps,
                                        int * out_best_proto, int (*stop)(void *), void * user) {
    return ore_speaker_build_fddt_marks_detail(spk, samples, n_samples, protos, handicaps, n_protos,
                                               out_fddt, NULL, max_steps, out_n_steps, out_best_proto,
                                               stop, user);
}

ore_status ore_speaker_build_fddt_multi(ore_speaker * spk, const float * samples, int n_samples,
                                        const float * protos, int n_protos, float * out_fddt,
                                        int max_steps, int * out_n_steps) {
    return ore_speaker_build_fddt_marks(spk, samples, n_samples, protos, NULL, n_protos, out_fddt,
                                        max_steps, out_n_steps, NULL, NULL, NULL);
}

void ore_speaker_last_voices(const ore_speaker * spk, ore_speaker_voices * out) {
    static const ore_speaker_voices nobody = { 0, 0, 0, { 0.0f }, { 0.0f } };
    if (out) *out = spk ? spk->voices : nobody;
}

ore_status ore_speaker_count_voices(ore_speaker * spk, const float * samples, int n_samples,
                                    ore_speaker_voices * out) {
    if (!out) return ORE_ERR_INVALID;
    const ore_status st = build_fddt_pieces(spk, samples, n_samples, ORE_SPEAKER_MAX_SAMPLES, NULL, NULL, 0, FDDT_VOICES,
                                            NULL, NULL, NULL, 0, NULL, NULL, NULL);
    ore_speaker_last_voices(st == ORE_OK ? spk : NULL, out);
    return st;
}

ore_status ore_speaker_build_fddt_watching(
    ore_speaker * spk, const float * samples, int n_samples, const float * owner_embedding,
    float * out_fddt, int max_steps, int * out_n_steps, int (*stop)(void *), void * user) {
    return ore_speaker_build_fddt_marks(spk, samples, n_samples, owner_embedding, NULL,
                                        owner_embedding ? 1 : 0, out_fddt, max_steps, out_n_steps,
                                        NULL, stop, user);
}

ore_status ore_speaker_build_fddt(ore_speaker * spk, const float * samples, int n_samples,
                                  const float * owner_embedding, float * out_fddt, int max_steps,
                                  int * out_n_steps) {
    return ore_speaker_build_fddt_marks(spk, samples, n_samples, owner_embedding, NULL,
                                        owner_embedding ? 1 : 0, out_fddt, max_steps, out_n_steps,
                                        NULL, NULL, NULL);
}

// ---- internal self-test helpers (linked into selftest, never production I/O) -

static float spk_test_rng(uint32_t * state) {
    *state = *state * 1664525u + 1013904223u;
    return ((float) (int32_t) (*state >> 8) / 8388608.0f) - 1.0f;
}

int ore_speaker_test_conv_gemm(const ore_kernels * k, int threads) {
    if (!k) return 0;
    ore_pool * pool = ore_pool_new(threads);
    if (!pool) return 0;
    int nt = ore_pool_threads(pool);
    float * slab_xp = (float *) ore_alloc((size_t) nt * SPK_SLAB_ROWS * SPK_MAX_NIN * sizeof(float));
    float * slab_y  = (float *) ore_alloc((size_t) nt * SPK_SLAB_ROWS * SPK_MAX_OUT * sizeof(float));
    if (!slab_xp || !slab_y) { ore_free(slab_xp); ore_free(slab_y); ore_pool_free(pool); return 0; }

    static const int cases[4][6] = {
        { 5, 9,  4, 32, 3, 1 }, /* 3x3 stride 1 with separate skip */
        { 6, 11, 8, 32, 3, 2 }, /* 3x3 stride 2 */
        { 6, 11, 8, 32, 1, 2 }, /* 1x1 stride 2 shortcut */
        { 5, 9,  8, 32, 3, 1 }, /* 3x3 stride 1 with in-place dst == skip (ResNet residual) */
    };
    int ok = 1;
    uint32_t st = 0x51a7c0deu;
    for (int ci = 0; ci < 4 && ok; ++ci) {
        int F = cases[ci][0], T = cases[ci][1], I = cases[ci][2];
        int O = cases[ci][3], K = cases[ci][4], S = cases[ci][5];
        int OF = (F + S - 1) / S, OT = (T + S - 1) / S;
        int area = K * K, n_in = area * I;
        int relu = (K == 3);
        int has_skip = (ci == 0 || ci == 3);
        int in_place = (ci == 3);

        float * x    = (float *) ore_alloc((size_t) F * T * I * sizeof(float));
        float * w    = (float *) ore_alloc((size_t) O * n_in * sizeof(float));
        float * bias = (float *) ore_alloc((size_t) O * sizeof(float));
        float * skip = (float *) ore_alloc((size_t) OF * OT * O * sizeof(float));
        float * y    = (float *) ore_alloc((size_t) OF * OT * O * sizeof(float));
        if (!x || !w || !bias || !skip || !y) {
            ore_free(x); ore_free(w); ore_free(bias); ore_free(skip); ore_free(y);
            ok = 0;
            break;
        }
        for (int i = 0; i < F * T * I; ++i) x[i] = spk_test_rng(&st);
        for (int i = 0; i < O * n_in; ++i) w[i] = spk_test_rng(&st) * 0.5f;
        for (int i = 0; i < O; ++i) bias[i] = spk_test_rng(&st) * 0.25f;
        for (int i = 0; i < OF * OT * O; ++i) skip[i] = spk_test_rng(&st);
        if (in_place) memcpy(y, skip, (size_t) OF * OT * O * sizeof(float));

        spk_layer layer = { I, O, K, w, bias };
        run_conv(k, pool, slab_xp, slab_y, x, y, in_place ? y : (has_skip ? skip : NULL), F, T, S, relu, &layer);

        int pad = K / 2;
        for (int ob = 0; ob < OF && ok; ++ob) {
            for (int ot = 0; ot < OT && ok; ++ot) {
                int f = ob * S, t = ot * S;
                for (int o = 0; o < O && ok; ++o) {
                    float acc = 0.0f;
                    for (int ky = 0; ky < K; ++ky) {
                        int fy = f + ky - pad;
                        if (fy < 0 || fy >= F) continue;
                        for (int kz = 0; kz < K; ++kz) {
                            int tz = t + kz - pad;
                            if (tz < 0 || tz >= T) continue;
                            for (int ch = 0; ch < I; ++ch) {
                                float xv = x[(fy * T + tz) * I + ch];
                                float wv = w[o * n_in + (ky * K + kz) * I + ch];
                                acc = fmaf(wv, xv, acc);
                            }
                        }
                    }
                    acc += bias[o] + (has_skip ? skip[(ob * OT + ot) * O + o] : 0.0f);
                    if (relu && acc < 0.0f) acc = 0.0f;
                    float got = y[(ob * OT + ot) * O + o];
                    if (!isfinite(got) || fabsf(got - acc) > 1e-4f) ok = 0;
                }
            }
        }
        ore_free(x); ore_free(w); ore_free(bias); ore_free(skip); ore_free(y);
    }
    ore_free(slab_xp);
    ore_free(slab_y);
    ore_pool_free(pool);
    return ok;
}

static ore_speaker * make_synthetic_speaker(int threads) {
    ore_speaker * m = (ore_speaker *) calloc(1, sizeof(*m));
    if (!m) return NULL;
    if (!spk_init_runtime(m, threads)) { ore_speaker_close(m); return NULL; }
    uint32_t st = 0x13579bdfu;
    for (int i = 0; i < 400; ++i) {
        m->window[i] = 0.54f - 0.46f * cosf(2.0f * 3.14159265f * (float) i / 399.0f);
    }
    for (int i = 0; i < SPK_BANDS * SPK_BINS; ++i) {
        int band = i / SPK_BINS;
        int bin  = i % SPK_BINS;
        int center = 2 + band * 3;
        int dist = bin > center ? bin - center : center - bin;
        m->mel_weight[i] = (dist < 4) ? (0.25f * (float) (4 - dist)) : 0.0f;
    }
    for (int i = 0; i < SPK_BANDS; ++i) m->mel_bias[i] = 0.0f;
    m->fc_weight = (float *) ore_alloc((size_t) SPK_DIM * SPK_FC_IN * sizeof(float));
    if (!m->fc_weight) { ore_speaker_close(m); return NULL; }
    for (int i = 0; i < SPK_DIM; ++i) m->fc_bias[i] = spk_test_rng(&st) * 0.05f;
    for (size_t i = 0; i < (size_t) SPK_DIM * SPK_FC_IN; ++i) m->fc_weight[i] = spk_test_rng(&st) * 0.02f;

    int n = 0, inputs = 32;
    struct { int in_c, out_c, k; } specs[SPK_CONV_N];
    specs[n].in_c = 1; specs[n].out_c = 32; specs[n].k = 3; ++n;
    for (int s = 0; s < 4; ++s) {
        int outputs = 32 << s;
        for (int b = 0; b < spk_stage_depth[s]; ++b) {
            specs[n].in_c = inputs; specs[n].out_c = outputs; specs[n].k = 3; ++n;
            specs[n].in_c = outputs; specs[n].out_c = outputs; specs[n].k = 3; ++n;
            if (inputs != outputs) {
                specs[n].in_c = inputs; specs[n].out_c = outputs; specs[n].k = 1; ++n;
            }
            inputs = outputs;
        }
    }
    for (int i = 0; i < SPK_CONV_N; ++i) {
        int area = specs[i].k * specs[i].k;
        size_t cnt = (size_t) specs[i].out_c * (size_t) specs[i].in_c * (size_t) area;
        m->conv[i].inputs  = specs[i].in_c;
        m->conv[i].outputs = specs[i].out_c;
        m->conv[i].kernel  = specs[i].k;
        m->conv[i].weight  = (float *) ore_alloc(cnt * sizeof(float));
        m->conv[i].bias    = (float *) ore_alloc((size_t) specs[i].out_c * sizeof(float));
        if (!m->conv[i].weight || !m->conv[i].bias) { ore_speaker_close(m); return NULL; }
        float scale = 0.9f / sqrtf((float) (specs[i].in_c * area));
        for (size_t j = 0; j < cnt; ++j) m->conv[i].weight[j] = spk_test_rng(&st) * scale;
        for (int j = 0; j < specs[i].out_c; ++j) m->conv[i].bias[j] = 0.0f;
    }
    return m;
}

int ore_speaker_test_synthetic_pipeline(int threads_a, int threads_b) {
    ore_speaker * ma = make_synthetic_speaker(threads_a);
    ore_speaker * mb = make_synthetic_speaker(threads_b);
    if (!ma || !mb) { ore_speaker_close(ma); ore_speaker_close(mb); return 0; }

    // 1. Variable-length modulated clips + quiet -24 dB scale invariance + exact thread determinism.
    const int n1 = 32000; /* 2.0 s */
    const int n2 = 32000; /* 2.0 s */
    float * clip_a = (float *) ore_alloc((size_t) n1 * sizeof(float));
    float * clip_q = (float *) ore_alloc((size_t) n1 * sizeof(float));
    float * clip_b = (float *) ore_alloc((size_t) n2 * sizeof(float));
    if (!clip_a || !clip_q || !clip_b) {
        ore_free(clip_a); ore_free(clip_q); ore_free(clip_b);
        ore_speaker_close(ma); ore_speaker_close(mb);
        return 0;
    }
    for (int i = 0; i < n1; ++i) {
        float t = (float) i / 16000.0f;
        float env = 0.5f + 0.5f * sinf(2.0f * 3.14159265f * 3.5f * t);
        float s = env * (0.25f * sinf(2.0f * 3.14159265f * (140.0f + 40.0f * sinf(4.0f * t)) * t)
                       + 0.12f * sinf(2.0f * 3.14159265f * 420.0f * t));
        clip_a[i] = s;
        clip_q[i] = s * 0.06309573f; /* exact -24 dB attenuation */
    }
    for (int i = 0; i < n2; ++i) {
        float t = (float) i / 16000.0f;
        float env = 0.5f + 0.5f * sinf(2.0f * 3.14159265f * 6.0f * t);
        clip_b[i] = env * (0.22f * sinf(2.0f * 3.14159265f * (520.0f + 160.0f * sinf(5.0f * t)) * t)
                         + 0.10f * sinf(2.0f * 3.14159265f * 1560.0f * t));
    }

    float emb_a1[SPK_DIM], emb_a2[SPK_DIM], emb_q[SPK_DIM], emb_b[SPK_DIM];
    int ok = 1;
    if (ore_speaker_embed(ma, clip_a, n1, 0, emb_a1) != ORE_OK) ok = 0;
    if (ore_speaker_embed(mb, clip_a, n1, 0, emb_a2) != ORE_OK) ok = 0;
    // Exact bit-for-bit thread determinism (threads_a vs threads_b).
    if (ok && memcmp(emb_a1, emb_a2, sizeof(emb_a1)) != 0) ok = 0;

    // Isolated embedding after running an unrelated clip must stay bit-identical (0.000000 drift).
    if (ok && ore_speaker_embed(ma, clip_b, n2, 0, emb_b) != ORE_OK) ok = 0;
    float emb_a3[SPK_DIM];
    if (ok && ore_speaker_embed(ma, clip_a, n1, 0, emb_a3) != ORE_OK) ok = 0;
    if (ok && memcmp(emb_a1, emb_a3, sizeof(emb_a1)) != 0) ok = 0;

    // -24 dB quiet speech stays nearly identical under per-clip log-mel CMVN (cosine > 0.999).
    if (ok && ore_speaker_embed(ma, clip_q, n1, 0, emb_q) != ORE_OK) ok = 0;
    if (ok && dot256_clamped(emb_a1, emb_q) < 0.999f) ok = 0;

    // Default cmvn_frames == 0 must match ORE_SPEAKER_DEFAULT_CMVN (2.0 s sliding window)
    // bit-for-bit on clips > 2.0 s and differ from explicit global CMVN (cmvn_frames < 0).
    {
        const int pad = 32000; /* 2.0 s digital zeros on each side -> 6.0 s total */
        const int n_pad = n1 + 2 * pad;
        float * clip_pad = (float *) calloc((size_t) n_pad, sizeof(float));
        if (!clip_pad) {
            ok = 0;
        } else {
            memcpy(clip_pad + pad, clip_a, (size_t) n1 * sizeof(float));
            float emb_pad_def[SPK_DIM], emb_pad_200[SPK_DIM], emb_pad_global[SPK_DIM];
            if (ok && ore_speaker_embed(ma, clip_pad, n_pad, 0, emb_pad_def) != ORE_OK) ok = 0;
            if (ok && ore_speaker_embed(ma, clip_pad, n_pad, ORE_SPEAKER_DEFAULT_CMVN, emb_pad_200) != ORE_OK) ok = 0;
            if (ok && ore_speaker_embed(ma, clip_pad, n_pad, -1, emb_pad_global) != ORE_OK) ok = 0;
            if (ok && memcmp(emb_pad_def, emb_pad_200, sizeof(emb_pad_def)) != 0) ok = 0;
            if (ok && memcmp(emb_pad_def, emb_pad_global, sizeof(emb_pad_def)) == 0) ok = 0;
            if (ok && dot256_clamped(emb_a1, emb_pad_def) <= dot256_clamped(emb_a1, emb_pad_global)) ok = 0;
            free(clip_pad);
        }
    }

    // Unit L2 norm check.
    if (ok) {
        double norm = 0.0;
        for (int i = 0; i < SPK_DIM; ++i) norm += (double) emb_a1[i] * (double) emb_a1[i];
        if (fabs(norm - 1.0) > 1e-4) ok = 0;
    }

    // Dense scan API: verifies sliding-window CMVN + curve bounds + thread determinism +
    // non-flat multi-region sensitivity (catches compiler IPA-CP regressions flattening curves).
    const int n_cat = n1 + n2;
    float * clip_cat = (float *) ore_alloc((size_t) n_cat * sizeof(float));
    if (!clip_cat) {
        ok = 0;
    } else {
        memcpy(clip_cat, clip_a, (size_t) n1 * sizeof(float));
        memcpy(clip_cat + n1, clip_b, (size_t) n2 * sizeof(float));
    }
    float whole_a = 0.0f, whole_b = 0.0f;
    float curve_a[64], curve_b[64];
    int   steps_a = 0, steps_b = 0;
    if (ok && ore_speaker_scan(ma, clip_cat, n_cat, emb_a1, ORE_SPEAKER_DEFAULT_CMVN, ORE_SPEAKER_DEFAULT_WIN,
                               &whole_a, curve_a, 64, &steps_a) != ORE_OK) ok = 0;
    if (ok && ore_speaker_scan(mb, clip_cat, n_cat, emb_a1, ORE_SPEAKER_DEFAULT_CMVN, ORE_SPEAKER_DEFAULT_WIN,
                               &whole_b, curve_b, 64, &steps_b) != ORE_OK) ok = 0;
    if (ok && (steps_a < 20 || steps_a != steps_b || whole_a != whole_b)) ok = 0;
    if (ok) {
        float cmin = 2.0f, cmax = -2.0f;
        for (int i = 0; i < ORE_MIN(steps_a, 64); ++i) {
            if (!isfinite(curve_a[i]) || fabsf(curve_a[i]) > 1.0001f || curve_a[i] != curve_b[i]) ok = 0;
            if (curve_a[i] < cmin) cmin = curve_a[i];
            if (curve_a[i] > cmax) cmax = curve_a[i];
        }
        // Early clip_a region must score noticeably higher against emb_a1 than late clip_b region.
        int last_idx = ORE_MIN(steps_a, 64) - 1;
        if ((cmax - cmin) < 5e-3f || curve_a[4] <= curve_a[last_idx - 4] + 5e-3f) ok = 0;
    }
    ore_free(clip_cat);

    // Mild float32 mic overshoot (1.05) must be clamped and accepted;
    // unnormalized int16-scale (500.0), NaN, too-short, and silent inputs must fail cleanly.
    if (ok) {
        float saved = clip_a[0];
        clip_a[0] = 1.05f;
        if (ore_speaker_embed(ma, clip_a, n1, 0, emb_a3) != ORE_OK) ok = 0;
        clip_a[0] = 500.0f;
        if (ore_speaker_embed(ma, clip_a, n1, 0, emb_a3) != ORE_ERR_INVALID) ok = 0;
        clip_a[0] = NAN;
        if (ore_speaker_embed(ma, clip_a, n1, 0, emb_a3) != ORE_ERR_INVALID) ok = 0;
        clip_a[0] = saved;
    }
    if (ok && ore_speaker_embed(ma, clip_a, ORE_SPEAKER_MIN_SAMPLES - 1, 0, emb_a1) != ORE_ERR_INVALID) ok = 0;
    float zeros[ORE_SPEAKER_MIN_SAMPLES];
    memset(zeros, 0, sizeof(zeros));
    if (ok && ore_speaker_embed(ma, zeros, ORE_SPEAKER_MIN_SAMPLES, 0, emb_a1) != ORE_ERR_INVALID) ok = 0;

    ore_free(clip_a); ore_free(clip_q); ore_free(clip_b);
    ore_speaker_close(ma); ore_speaker_close(mb);
    return ok;
}

int ore_speaker_test_fddt_synthetic(int threads_a, int threads_b) {
    ore_speaker * ma = make_synthetic_speaker(threads_a);
    ore_speaker * mb = make_synthetic_speaker(threads_b);
    if (!ma || !mb) { ore_speaker_close(ma); ore_speaker_close(mb); return 0; }

    // 4.0 s clip: [0..1.5s) speaker A, [1.5..2.5s) digital silence pause, [2.5..4.0s) speaker B.
    const int sr   = 16000;
    const int n    = 4 * sr;
    const int n_sp = (3 * sr) / 2;
    float * clip   = (float *) calloc((size_t) n, sizeof(float));
    if (!clip) { ore_speaker_close(ma); ore_speaker_close(mb); return 0; }
    for (int i = 0; i < n_sp; ++i) {
        float t = (float) i / (float) sr;
        float env = 0.5f + 0.5f * sinf(2.0f * 3.14159265f * 3.5f * t);
        clip[i] = env * (0.25f * sinf(2.0f * 3.14159265f * (140.0f + 40.0f * sinf(4.0f * t)) * t)
                       + 0.12f * sinf(2.0f * 3.14159265f * 420.0f * t));
    }
    for (int i = 0; i < n_sp; ++i) {
        float t = (float) i / (float) sr;
        float env = 0.5f + 0.5f * sinf(2.0f * 3.14159265f * 6.0f * t);
        clip[(5 * sr) / 2 + i] = env * (0.22f * sinf(2.0f * 3.14159265f * (520.0f + 160.0f * sinf(5.0f * t)) * t)
                                      + 0.10f * sinf(2.0f * 3.14159265f * 1560.0f * t));
    }

    int   ok = 1;
    float emb_a[SPK_DIM];
    if (ore_speaker_embed(ma, clip, n_sp, 0, emb_a) != ORE_OK) ok = 0;

    enum { MAX_T = 64 };
    float fddt_a[MAX_T * 4], fddt_b[MAX_T * 4], fddt_off[MAX_T * 4];
    int   ta = 0, tb = 0, toff = 0;
    if (ok && ore_speaker_build_fddt(ma, clip, n, emb_a, fddt_a, MAX_T, &ta) != ORE_OK) ok = 0;
    if (ok && ore_speaker_build_fddt(mb, clip, n, emb_a, fddt_b, MAX_T, &tb) != ORE_OK) ok = 0;
    // Exact step count (4.0 s -> 50 steps) & bit-identical determinism across thread counts.
    if (ok && (ta != 50 || tb != 50 || memcmp(fddt_a, fddt_b, (size_t) ta * 4u * sizeof(float)) != 0)) ok = 0;

    // Bounds & semantics check:
    // - all values finite, sim_short/sim_long in [-1, 1], rel_energy in [-2, 2], voiced in {0, 1, 2}.
    // - silent pause center (t = 22..27, ~1.8..2.2s): voiced == 0, sim_short == 0, sim_long == 0, rel_energy < 0.
    // - speaker A active center (t = 6..12): voiced == 1, sim higher than speaker B active center (t = 38..44).
    if (ok) {
        for (int t = 0; t < ta; ++t) {
            const float * r = fddt_a + (size_t) t * 4u;
            if (!isfinite(r[0]) || !isfinite(r[1]) || !isfinite(r[2]) || !isfinite(r[3])) ok = 0;
            if (fabsf(r[0]) > 1.0001f || fabsf(r[1]) > 1.0001f || fabsf(r[2]) > 2.0001f) ok = 0;
            if (r[3] != 0.0f && r[3] != 1.0f && r[3] != ORE_SPEAKER_OWNER_PART) ok = 0;
            if (r[3] == 0.0f && (r[0] != 0.0f || r[1] != 0.0f)) ok = 0;
        }
        for (int t = 22; t <= 27 && ok; ++t) {
            const float * r = fddt_a + (size_t) t * 4u;
            if (r[3] != 0.0f || r[0] != 0.0f || r[1] != 0.0f || r[2] >= -0.5f) ok = 0;
        }
        float sum_a = 0.0f, sum_b = 0.0f;
        for (int t = 6; t <= 12; ++t) {
            if (fddt_a[t * 4 + 3] <= 0.0f) ok = 0;
            sum_a += fddt_a[t * 4 + 0];
        }
        for (int t = 38; t <= 44; ++t) {
            if (fddt_a[t * 4 + 3] <= 0.0f) ok = 0;
            sum_b += fddt_a[t * 4 + 0];
        }
        if (sum_a <= sum_b + 0.02f) ok = 0;
    }

    // Longer than one pass may be: read in pieces of whole steps, whose rows
    // are each piece's own, in order. 3 s at most splits 4 s in two halves.
    for (int most = 2 * sr; most <= 3 * sr && ok; most += sr) {
        const int cut = most == 2 * sr ? most : 26 * ORE_SPEAKER_STEP_SAMPLES;
        int       tp = 0, t1 = 0, t2 = 0;
        if (build_fddt_pieces(ma, clip, n, most, emb_a, NULL, 1, FDDT_NORMAL, fddt_b, NULL, NULL, MAX_T, &tp, NULL, NULL) != ORE_OK || tp != ta) ok = 0;
        if (ok && build_fddt_piece(ma, clip, cut, emb_a, NULL, 1, FDDT_NORMAL, fddt_off, NULL, NULL, MAX_T, &t1, NULL, NULL, NULL) != ORE_OK) ok = 0;
        if (ok && build_fddt_piece(ma, clip + cut, n - cut, emb_a, NULL, 1, FDDT_NORMAL, fddt_off + t1 * 4, NULL, NULL, MAX_T - t1, &t2, NULL, NULL, NULL) != ORE_OK) ok = 0;
        if (ok && (t1 + t2 != tp || memcmp(fddt_b, fddt_off, (size_t) tp * 4u * sizeof(float)) != 0)) ok = 0;
    }

    // Lock OFF (`owner_embedding == NULL`): exact all-zeros and matching step count.
    if (ok) {
        for (int i = 0; i < MAX_T * 4; ++i) fddt_off[i] = 99.0f;
        if (ore_speaker_build_fddt(ma, clip, n, NULL, fddt_off, MAX_T, &toff) != ORE_OK || toff != ta) ok = 0;
        for (int i = 0; i < ta * 4 && ok; ++i) {
            if (fddt_off[i] != 0.0f) ok = 0;
        }
    }

    // Pure silence & short (< 0.35 s) clips return ORE_OK with zero FDDT features.
    if (ok) {
        float zeros[ORE_SPEAKER_MIN_SAMPLES];
        memset(zeros, 0, sizeof(zeros));
        int tz = -1;
        for (int i = 0; i < MAX_T * 4; ++i) fddt_off[i] = 77.0f;
        if (ore_speaker_build_fddt(ma, zeros, ORE_SPEAKER_MIN_SAMPLES, emb_a, fddt_off, MAX_T, &tz) != ORE_OK ||
            tz <= 0) {
            ok = 0;
        }
        for (int i = 0; i < tz * 4 && ok; ++i) {
            if (fddt_off[i] != 0.0f) ok = 0;
        }
        int ts = -1;
        if (ore_speaker_build_fddt(ma, clip, 2560, emb_a, fddt_off, MAX_T, &ts) != ORE_OK || ts <= 0) ok = 0;
        for (int i = 0; i < ts * 4 && ok; ++i) {
            if (fddt_off[i] != 0.0f) ok = 0;
        }
    }

    free(clip);
    ore_speaker_close(ma);
    ore_speaker_close(mb);
    return ok;
}

// Parts with known marks before the judge. Returns a bitmask of failures.
int ore_speaker_test_judge(void) {
    static const float none[ORE_SPEAKER_MAX_PROTOS] = { 0.0f };
    // Likeness to him and direction 1: 0.40 with none of it, 0.56 with all the rest
    // in it, 0.45 with much of it, 0.10 with none.
    static const float at[4][2] = { { 0.40f, 0.0f }, { 0.56f, 0.8285f }, { 0.45f, 0.70f }, { 0.10f, 0.0f } };
    float              sample[1][SPK_DIM] = { { 1.0f } };
    spk_part           part[4];
    memset(part, 0, sizeof(part));
    for (int k = 0; k < 4; ++k) {
        part[k].mark[0]     = at[k][0];
        part[k].mark[1]     = at[k][1];
        part[k].mark[2 + k] = sqrtf(ORE_MAX(0.0f, 1.0f - at[k][0] * at[k][0] - at[k][1] * at[k][1]));
    }
    int fail = 0;
    judge_parts((const float (*)[SPK_DIM]) sample, none, 1, part, 4);
    if (!part[1].his || !part[2].his) fail |= 1;
    if (part[0].his || part[3].his) fail |= 2;
    ore_speaker * m = (ore_speaker *) calloc(1, sizeof(ore_speaker));
    float         rms[1] = { 0.0f };
    if (!m) return 0xff;
    // Parts too short to disagree with themselves.
    for (int k = 0; k < 4; ++k) part[k].said = 10 * (k + 1);
    if (!count_voices(m, NULL, 1, rms, 0.5f, 1, part, 4) || m->voices.voiced != 100 || m->voices.one != 50) fail |= 8;
    // Without a sample the longest part says who it is, and none sounds like it here.
    memset(&m->voices, 0, sizeof(m->voices));
    if (!count_voices(m, NULL, 1, rms, 0.5f, 0, part, 4) || m->voices.voiced != 100 || m->voices.one != 40) fail |= 16;
    // The next piece of the clip is somebody else's.
    if (!count_voices(m, NULL, 1, rms, 0.5f, 0, part, 2) || m->voices.voiced != 130 || m->voices.one != 40) fail |= 16;
    free(m);
    // Without the first of his parts nobody is the owner.
    part[1].mark[0] = 0.0f;
    judge_parts((const float (*)[SPK_DIM]) sample, none, 1, part, 4);
    for (int k = 0; k < 4; ++k) {
        if (part[k].his) fail |= 4;
    }
    return fail;
}

// Tests Part 2 speaker fixes:
//   - Bug #7:  ORE_SPEAKER_MIN_SAMPLES == 3200 (0.20 s) short-reply support.
//   - Bug #10a: voiced-energy-weighted pooling in ore_speaker_scan preserves
//               short-burst similarity when padded with silence.
//   - Bug #10b: voiced_thresh resists loud transient clinks without zeroing quiet owner.
//   - Bug #10c: voiced_thresh does not mark flat steady unmodulated music as 100% voiced.
// Returns bitmask of failures (0 = all passed).
int ore_speaker_test_v52_fixes(void) {
    ore_speaker * m = make_synthetic_speaker(2);
    if (!m) return 0xFF;

    const int sr   = 16000;
    int       fail = 0;

    // Build speaker A (2.0 s) and enroll.
    const int n_enr = 2 * sr;
    float *   spk_a = (float *) calloc((size_t) n_enr, sizeof(float));
    if (!spk_a) { ore_speaker_close(m); return 0xFF; }
    for (int i = 0; i < n_enr; ++i) {
        float t   = (float) i / (float) sr;
        float env = 0.5f + 0.5f * sinf(2.0f * 3.14159265f * 3.5f * t);
        spk_a[i]  = env * (0.25f * sinf(2.0f * 3.14159265f * (140.0f + 40.0f * sinf(4.0f * t)) * t) +
                           0.12f * sinf(2.0f * 3.14159265f * 420.0f * t));
    }
    float emb_a[SPK_DIM];
    if (ore_speaker_embed(m, spk_a, n_enr, 0, emb_a) != ORE_OK) fail |= 1;

    // 1. Bug #7: 0.20 s (3200) and 0.25 s (4000) short replies must produce valid
    //    embeddings and non-zero voiced FDDT (matching Python speaker_features.py=3200),
    //    while 3199 samples remains rejected.
    {
        float emb_short[SPK_DIM];
        if (ORE_SPEAKER_MIN_SAMPLES != 3200) fail |= 2;
        if (ore_speaker_embed(m, spk_a, 3200, 0, emb_short) != ORE_OK) fail |= 2;
        if (ore_speaker_embed(m, spk_a, 3199, 0, emb_short) != ORE_ERR_INVALID) fail |= 2;
        float fddt_s[16 * 4];
        int   ts = 0;
        if (ore_speaker_build_fddt(m, spk_a, 4000, emb_a, fddt_s, 16, &ts) != ORE_OK || ts < 2) {
            fail |= 2;
        } else {
            int any_voiced = 0;
            for (int t = 0; t < ts; ++t) {
                if (fddt_s[t * 4 + 3] > 0.0f && fddt_s[t * 4 + 0] != 0.0f) any_voiced = 1;
            }
            if (!any_voiced) fail |= 2;
        }
    }

    // 2. Bug #10a: Voiced-energy-weighted pooling in ore_speaker_scan.
    //    For a 0.64 s (8-step) active speech burst padded with 1.28 s (16 steps)
    //    of silence on both sides (40 steps total):
    //    - Unweighted pooling dilutes whole_sim with 80% silence and curve[mid]
    //      with 50% silence, making whole_sim != curve[mid] and lowering similarity.
    //    - Voiced-energy-weighted pooling zeroes silent steps so BOTH whole_sim
    //      and the 16-step window centered on the 8-step burst pool strictly the
    //      exact same voiced speech steps (|whole_sim - curve[mid]| < 1e-4),
    //      strictly beating unweighted pooling AND staying -24 dB scale-invariant.
    {
        const int n_burst = 10240;  /* 0.64 s = 8 steps */
        const int pad     = 20480;  /* 1.28 s = 16 steps each side */
        const int n_tot   = n_burst + 2 * pad;
        float *   padded  = (float *) calloc((size_t) n_tot, sizeof(float));
        float *   paddedq = (float *) calloc((size_t) n_tot, sizeof(float));
        if (!padded || !paddedq) {
            fail |= 4;
        } else {
            memcpy(padded + pad, spk_a, (size_t) n_burst * sizeof(float));
            for (int i = 0; i < n_tot; ++i) paddedq[i] = padded[i] * 0.06309573f; /* -24 dB */

            float whole_w = 0.0f, curve_w[64];
            float whole_a = 0.0f, whole_q = 0.0f;
            int   ns = 0;
            for (int i = 0; i < n_enr; ++i) paddedq[i] = spk_a[i] * 0.06309573f; /* -24 dB active speech */
            if (ore_speaker_scan(m, padded, n_tot, emb_a, ORE_SPEAKER_DEFAULT_CMVN, ORE_SPEAKER_DEFAULT_WIN,
                                 &whole_w, curve_w, 64, &ns) != ORE_OK ||
                ore_speaker_scan(m, spk_a, n_enr, emb_a, ORE_SPEAKER_DEFAULT_CMVN, ORE_SPEAKER_DEFAULT_WIN,
                                 &whole_a, NULL, 0, NULL) != ORE_OK ||
                ore_speaker_scan(m, paddedq, n_enr, emb_a, ORE_SPEAKER_DEFAULT_CMVN, ORE_SPEAKER_DEFAULT_WIN,
                                 &whole_q, NULL, 0, NULL) != ORE_OK ||
                ns < 30) {
                fail |= 4;
            } else {
                // Step 20's 16-step window is [12..28), which strictly covers all
                // 8 voiced burst steps [16..24) plus 8 silent steps. With voiced-
                // energy weighting, silent steps receive weight 0, so curve_w[20]
                // equals whole_w (which covers all 40 steps) to < 1e-4, and -24 dB
                // gain scaling on active speech preserves whole_sim to < 2e-3.
                if (fabsf(whole_w - curve_w[20]) > 1e-4f) fail |= 4;
                if (fabsf(whole_a - whole_q) > 2e-3f) fail |= 4;

                // Compare directly against unweighted pooling on the exact same plane_b:
                // unweighted whole vs unweighted window[20] diverges due to 80% vs 50% silence.
                int frames = (n_tot - 400) / 160 + 1;
                int t_ref  = 0;
                if (!run_network(m, padded, n_tot, frames, ORE_SPEAKER_DEFAULT_CMVN, NULL, &t_ref)) {
                    fail |= 4;
                } else {
                    float emb_unw[SPK_DIM];
                    if (!pool_and_project(m, m->plane_b, t_ref, 0, t_ref, emb_unw)) {
                        fail |= 4;
                    } else {
                        const float unw_whole = dot256_clamped(emb_unw, emb_a);
                        const float unw_win20 =
                            pool_centered_sim(m, m->plane_b, t_ref, 20, ORE_SPEAKER_DEFAULT_WIN, emb_a);
                        // Verify unweighted really was silence-diluted (differs from weighted).
                        if (fabsf(unw_whole - unw_win20) < 1e-3f) fail |= 4;
                        if (fabsf(whole_w - unw_whole) < 1e-3f) fail |= 4;
                    }
                }
            }
        }
        free(padded);
        free(paddedq);
    }

    // 3. Bug #10b: Quiet owner speech (~0.005 RMS, -46 dBFS) + brief loud transient
    //    clink (0.85 RMS across 4 steps = 320 ms = 8% of clip) + silence tail.
    //    Quiet owner frames must stay voiced == 1.0 (not zeroed by 0.015 * p95_rms = 0.01275).
    {
        const int n_clink = 4 * sr;  /* 50 steps */
        float *   buf     = (float *) calloc((size_t) n_clink, sizeof(float));
        if (!buf) {
            fail |= 8;
        } else {
            // [0..2.8s): quiet owner (~0.005 RMS)
            for (int i = 0; i < (28 * sr) / 10; ++i) {
                float t = (float) i / (float) sr;
                buf[i]  = 0.007f * sinf(2.0f * 3.14159265f * 180.0f * t) +
                          0.003f * sinf(2.0f * 3.14159265f * 540.0f * t);
            }
            // [3.6s..3.92s): loud 320 ms transient clink (~0.85 RMS, 4 steps = 8% -> sets p95!)
            for (int i = (36 * sr) / 10; i < (392 * sr) / 100; ++i) {
                float t = (float) i / (float) sr;
                buf[i]  = 0.95f * sinf(2.0f * 3.14159265f * 2200.0f * t);
            }
            float fddt_c[64 * 4];
            int   tc = 0;
            if (ore_speaker_build_fddt(m, buf, n_clink, emb_a, fddt_c, 64, &tc) != ORE_OK || tc < 45) {
                fail |= 8;
            } else {
                int owner_voiced = 0;
                for (int t = 2; t < 32; ++t) {
                    if (fddt_c[t * 4 + 3] > 0.0f) ++owner_voiced;
                }
                if (owner_voiced < 25) fail |= 8;
            }
            free(buf);
        }
    }

    // 4. Bug #10c: Flat steady unmodulated music / stationary bed (~0.08 RMS,
    //    < 1 dB spread across all frames) must NOT be flagged 100% voiced.
    {
        const int n_flat = 4 * sr;
        float *   buf    = (float *) calloc((size_t) n_flat, sizeof(float));
        if (!buf) {
            fail |= 16;
        } else {
            uint32_t st = 0x2468ace1u;
            for (int i = 0; i < n_flat; ++i) {
                float t = (float) i / (float) sr;
                buf[i]  = 0.07f * sinf(2.0f * 3.14159265f * 220.0f * t) +
                          0.05f * sinf(2.0f * 3.14159265f * 330.0f * t) +
                          0.03f * spk_test_rng(&st);
            }
            float fddt_f[64 * 4];
            int   tf = 0;
            if (ore_speaker_build_fddt(m, buf, n_flat, emb_a, fddt_f, 64, &tf) != ORE_OK || tf < 45) {
                fail |= 16;
            } else {
                int voiced_cnt = 0;
                for (int t = 0; t < tf; ++t) {
                    if (fddt_f[t * 4 + 3] > 0.0f) ++voiced_cnt;
                }
                // Flat stationary music must have almost zero voiced frames (not 100%).
                if (voiced_cnt > tf / 10) fail |= 16;
            }
            free(buf);
        }
    }

    free(spk_a);
    ore_speaker_close(m);
    return fail;
}

// Exposes a deterministic synthetic ResNet34-LM handle for unit tests that run
// without shipping the 7.2 MB weight.bin fixture in git.
ore_speaker * ore_speaker_test_synthetic_open(int threads) {
    return make_synthetic_speaker(threads);
}
