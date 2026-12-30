// test_addon - checks ORLORA01 low-rank add-ons (W x + s * B (A x)) across
// ore_scribe (Cohere Transcribe 2.0, encoder + writer), ore_ear (Zapformer
// RNN-T, encoder), and ore (Parakeet / Voice 5.1, encoder).
//
//   test_addon [SCRATCH_PREFIX]
//
// Checks:
//   1. Direct lora_down / lora_up_add kernels against double precision across
//      all available CPU kernel tables (ranks 1..64, odd row ranges & strides).
//   2. End-to-end ON matches exact fused double-precision W + s * B A within
//      1e-4 on all CPU kernel tables (both subset of layers and all layers,
//      ranks 1..64, encoder + writer), plus Metal accuracy on Apple Silicon.
//   3. End-to-end OFF is bit-for-bit identical to a base model with no add-on,
//      and toggling ON -> OFF -> ON restores exact bit-for-bit results.
//   4. Quantized base models (Scribe Q3_K/Q4_K, Ear Q8_0, Voice Q8_0) work
//      with add-ons ON and stay bit-for-bit identical OFF.
//   5. Wrong base hash (same shape & size, 1 weight byte flipped), wrong arch,
//      wrong matrix dims, bad rank, unsorted/duplicate dir, NaN/Inf FP16,
//      bad CRC32, truncated files, and corrupt sidecars beside the GGUF are
//      all refused with clear reasons while the base model continues normally.
//   6. Sidecar auto-discovery beside GGUF (defaults to OFF until enabled).
//   7. 1,000 ON/OFF switches and 1,000 load/unload cycles without growing RSS.
#include "../include/ore.h"
#include "../include/ore_addon.h"
#include "../include/ore_ear.h"
#include "../include/ore_scribe.h"
#include "../src/ore_addon_internal.h"
#include "../src/ore_ear_internal.h"
#include "../src/ore_internal.h"
#include "../src/ore_kernels.h"
#include "../src/ore_scribe_internal.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__APPLE__)
#include <mach/mach.h>
#elif defined(__linux__)
#include <unistd.h>
#endif

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

extern ore_session * ore_session_open_kernels(const ore_model * model, int threads, const char * kernels);

static int g_checks = 0;
static int g_fails  = 0;

#define CHECK(cond, ...)                    \
    do {                                    \
        ++g_checks;                         \
        if (!(cond)) {                      \
            printf("FAILED: " __VA_ARGS__); \
            printf("\n");                   \
            ++g_fails;                      \
        }                                   \
    } while (0)

static uint32_t g_rng = 0x13579bdfu;
static uint32_t rnd_u32(void) {
    g_rng = g_rng * 1664525u + 1013904223u;
    return g_rng >> 8;
}
static float rnd_f(void) {
    float s = 0.0f;
    for (int i = 0; i < 4; ++i) s += (float) rnd_u32() * (1.0f / 16777216.0f);
    return (s - 2.0f) * 1.5f;
}

static const char * const k_tables[] = { "generic", "neon", "avx512", "avx512+avx2", "avx2", "sse" };
enum { K_TABLES = (int) (sizeof(k_tables) / sizeof(k_tables[0])) };

static size_t current_rss_bytes(void) {
#if defined(__APPLE__)
    task_vm_info_data_t    info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t) &info, &count) == KERN_SUCCESS) {
        return (size_t) info.phys_footprint;
    }
#elif defined(__linux__)
    FILE * f = fopen("/proc/self/statm", "r");
    if (f) {
        long pages = 0, rss = 0;
        if (fscanf(f, "%ld %ld", &pages, &rss) == 2 && rss > 0) {
            fclose(f);
            return (size_t) rss * (size_t) sysconf(_SC_PAGESIZE);
        }
        fclose(f);
    }
#endif
    return 0;
}

// ---- Byte buffer & CRC32 helpers -------------------------------------------

typedef struct {
    uint8_t * p;
    size_t    n, cap;
} bbuf;

static void bb_put(bbuf * b, const void * src, size_t len) {
    if (b->n + len > b->cap) {
        size_t nc = b->cap ? b->cap * 2u : 4096u;
        while (nc < b->n + len) nc *= 2u;
        uint8_t * np = (uint8_t *) realloc(b->p, nc);
        if (!np) abort();
        b->p   = np;
        b->cap = nc;
    }
    if (src) memcpy(b->p + b->n, src, len);
    else memset(b->p + b->n, 0, len);
    b->n += len;
}
static void bb_u8(bbuf * b, uint8_t v) { bb_put(b, &v, 1); }
static void bb_u32(bbuf * b, uint32_t v) { bb_put(b, &v, 4); }
static void bb_i32(bbuf * b, int32_t v) { bb_put(b, &v, 4); }
static void bb_u64(bbuf * b, uint64_t v) { bb_put(b, &v, 8); }
static void bb_f32(bbuf * b, float v) { bb_put(b, &v, 4); }
static void bb_str(bbuf * b, const char * s) {
    const size_t n = strlen(s);
    bb_u64(b, (uint64_t) n);
    bb_put(b, s, n);
}

static uint32_t crc32_ieee(const uint8_t * data, size_t len) {
    static const uint32_t tbl[16] = {
        0x00000000u, 0x1db71064u, 0x3b6e20c8u, 0x26d930acu,
        0x76dc4190u, 0x6b6b51f4u, 0x4db26158u, 0x5005713cu,
        0xedb88320u, 0xf00f9344u, 0xd6d6a3e8u, 0xcb61b38cu,
        0x9b64c2b0u, 0x86d3d2d4u, 0xa00ae278u, 0xbdbdf21cu,
    };
    uint32_t crc = 0xffffffffu;
    for (size_t i = 0; i < len; ++i) {
        crc ^= data[i];
        crc = (crc >> 4) ^ tbl[crc & 0x0fu];
        crc = (crc >> 4) ^ tbl[crc & 0x0fu];
    }
    return crc ^ 0xffffffffu;
}

static size_t align64(size_t n) { return (n + 63u) & ~(size_t) 63u; }

static int write_file_bytes(const char * path, const void * data, size_t n) {
    FILE * f = fopen(path, "wb");
    if (!f) return 0;
    const size_t w = fwrite(data, 1, n, f);
    return fclose(f) == 0 && w == n;
}

static double max_rel_err(const float * a, const float * b, size_t n, double * out_max_abs) {
    double worst = 0.0, sum2 = 0.0;
    for (size_t i = 0; i < n; ++i) {
        if (!isfinite(a[i]) || !isfinite(b[i])) {
            if (out_max_abs) *out_max_abs = INFINITY;
            return INFINITY;
        }
        const double d = fabs((double) a[i] - (double) b[i]);
        if (d > worst) worst = d;
        sum2 += (double) b[i] * (double) b[i];
    }
    if (out_max_abs) *out_max_abs = worst;
    const double rms = sqrt(sum2 / (double) (n ? n : 1u));
    return rms > 1e-12 ? (worst / rms) : worst;
}

static float * make_clip(int n) {
    float * p = (float *) malloc((size_t) n * sizeof(float));
    double  a = 0.0;
    uint32_t saved = g_rng;
    g_rng          = 0x3ade68b1u;
    for (int i = 0; i < n; ++i) {
        a += 2.0 * M_PI * (210.0 + 140.0 * sin((double) i / 2100.0)) / 16000.0;
        p[i] = (float) ((0.22 * sin(a) + 0.09 * sin(3.0 * a)) * (0.55 + 0.45 * sin((double) i / 850.0)) +
                        0.008 * rnd_f());
    }
    g_rng = saved;
    return p;
}

// ---- ORLORA01 builder (also applies exact W + s * B_f16 A_f16 to F32 W) ----

typedef struct {
    uint16_t   section;
    uint16_t   layer;
    uint16_t   slot;
    uint16_t   rank;
    uint32_t   in_dim;
    uint32_t   out_dim;
    float      scale;
    uint16_t * a_f16;  // [rank][in_dim]
    uint16_t * b_f16;  // [out_dim][rank]
} lora_spec;

static void lora_spec_fill(lora_spec * e, uint16_t sec, uint16_t layer, uint16_t slot, uint16_t rank,
                           uint32_t in_dim, uint32_t out_dim, float scale, float amp) {
    e->section = sec;
    e->layer   = layer;
    e->slot    = slot;
    e->rank    = rank;
    e->in_dim  = in_dim;
    e->out_dim = out_dim;
    e->scale   = scale;
    const size_t na = (size_t) rank * (size_t) in_dim;
    const size_t nb = (size_t) out_dim * (size_t) rank;
    e->a_f16 = (uint16_t *) malloc(na * sizeof(uint16_t));
    e->b_f16 = (uint16_t *) malloc(nb * sizeof(uint16_t));
    for (size_t i = 0; i < na; ++i) e->a_f16[i] = ore_f32_to_f16(rnd_f() * amp);
    for (size_t i = 0; i < nb; ++i) e->b_f16[i] = ore_f32_to_f16(rnd_f() * amp);
}

static void lora_spec_free(lora_spec * arr, int n) {
    for (int i = 0; i < n; ++i) {
        free(arr[i].a_f16);
        free(arr[i].b_f16);
    }
}

static int cmp_lora_spec(const void * pa, const void * pb) {
    const lora_spec * a  = (const lora_spec *) pa;
    const lora_spec * b  = (const lora_spec *) pb;
    const uint64_t    ka = ((uint64_t) a->section << 32) | ((uint64_t) a->layer << 16) | (uint64_t) a->slot;
    const uint64_t    kb = ((uint64_t) b->section << 32) | ((uint64_t) b->layer << 16) | (uint64_t) b->slot;
    return (ka > kb) - (ka < kb);
}

// Builds a valid ORLORA01 blob from `entries[0..n)`. Entries are sorted in-place.
static uint8_t * build_orlora(uint32_t arch, const uint8_t base_sha[32], lora_spec * entries, int n,
                              int with_crc, size_t * out_size) {
    qsort(entries, (size_t) n, sizeof(lora_spec), cmp_lora_spec);
    const size_t data_start = align64(96u + (size_t) n * 40u);
    uint64_t *   a_off      = (uint64_t *) calloc((size_t) n, sizeof(uint64_t));
    uint64_t *   b_off      = (uint64_t *) calloc((size_t) n, sizeof(uint64_t));
    uint64_t     cur        = 0;
    for (int i = 0; i < n; ++i) {
        a_off[i] = cur;
        cur += align64((size_t) entries[i].rank * (size_t) entries[i].in_dim * 2u);
        b_off[i] = cur;
        cur += align64((size_t) entries[i].out_dim * (size_t) entries[i].rank * 2u);
    }
    const size_t total = data_start + (size_t) cur;
    uint8_t *    buf   = (uint8_t *) calloc(1, total);
    if (!buf) abort();

    memcpy(buf, "ORLORA01", 8);
    const uint32_t ver   = 1u;
    const uint32_t flags = with_crc ? ORE_ADDON_FLAG_CRC32 : 0u;
    const uint32_t dtype = ORE_ADDON_F16;
    const uint32_t ne    = (uint32_t) n;
    memcpy(buf + 8, &ver, 4);
    memcpy(buf + 12, &flags, 4);
    memcpy(buf + 16, &arch, 4);
    memcpy(buf + 20, &dtype, 4);
    memcpy(buf + 24, &ne, 4);
    memcpy(buf + 40, base_sha, 32);
    memcpy(buf + 72, &cur, 8);

    for (int i = 0; i < n; ++i) {
        uint8_t * ent = buf + 96u + (size_t) i * 40u;
        memcpy(ent + 0, &entries[i].section, 2);
        memcpy(ent + 2, &entries[i].layer, 2);
        memcpy(ent + 4, &entries[i].slot, 2);
        memcpy(ent + 6, &entries[i].rank, 2);
        memcpy(ent + 8, &entries[i].in_dim, 4);
        memcpy(ent + 12, &entries[i].out_dim, 4);
        memcpy(ent + 16, &entries[i].scale, 4);
        memcpy(ent + 24, &a_off[i], 8);
        memcpy(ent + 32, &b_off[i], 8);
        memcpy(buf + data_start + (size_t) a_off[i], entries[i].a_f16,
               (size_t) entries[i].rank * (size_t) entries[i].in_dim * 2u);
        memcpy(buf + data_start + (size_t) b_off[i], entries[i].b_f16,
               (size_t) entries[i].out_dim * (size_t) entries[i].rank * 2u);
    }

    if (with_crc) {
        const uint32_t dcrc = crc32_ieee(buf + data_start, (size_t) cur);
        memcpy(buf + 32, &dcrc, 4);
        uint8_t * tmp = (uint8_t *) malloc(data_start - 4u);
        memcpy(tmp, buf, 36u);
        memcpy(tmp + 36u, buf + 40u, data_start - 40u);
        const uint32_t hcrc = crc32_ieee(tmp, data_start - 4u);
        free(tmp);
        memcpy(buf + 36, &hcrc, 4);
    }

    free(a_off);
    free(b_off);
    *out_size = total;
    return buf;
}

// Computes exact double-precision W_fused[o][k] = W[o][k] + s * sum_r B[o][r] * A[r][k].
static void fuse_lora_into_f32(float * w, const lora_spec * e) {
    const uint32_t K = e->in_dim, N = e->out_dim, R = e->rank;
    const double   sc = (double) e->scale;
    for (uint32_t o = 0; o < N; ++o) {
        for (uint32_t k = 0; k < K; ++k) {
            double acc = (double) w[(size_t) o * K + k];
            double dot = 0.0;
            for (uint32_t r = 0; r < R; ++r) {
                const double b = (double) ore_f16_to_f32(e->b_f16[(size_t) o * R + r]);
                const double a = (double) ore_f16_to_f32(e->a_f16[(size_t) r * K + k]);
                dot += b * a;
            }
            w[(size_t) o * K + k] = (float) (acc + sc * dot);
        }
    }
}

// ---- 1. Direct kernel accuracy across all CPU kernel tables ----------------

static void test_direct_kernels(void) {
    const int ranks[]   = { 1, 2, 4, 5, 7, 12, 16, 25, 32, 48, 64 };
    const int rows_ls[] = { 1, 3, 15, 16, 17, 33 };
    const int K = 131, N = 97, y_stride = 109;

    float *    x     = (float *) ore_alloc((size_t) 33 * K * sizeof(float));
    float *    y0    = (float *) ore_alloc((size_t) 33 * y_stride * sizeof(float));
    float *    y_got = (float *) ore_alloc((size_t) 33 * y_stride * sizeof(float));
    float *    y_ref = (float *) ore_alloc((size_t) 33 * y_stride * sizeof(float));
    float *    z     = (float *) ore_alloc((size_t) 33 * 64 * sizeof(float));
    uint16_t * a_f16 = (uint16_t *) ore_alloc((size_t) 64 * K * sizeof(uint16_t));
    uint16_t * b_f16 = (uint16_t *) ore_alloc((size_t) N * 64 * sizeof(uint16_t));

    for (int i = 0; i < 33 * K; ++i) x[i] = rnd_f();
    for (int i = 0; i < 33 * y_stride; ++i) y0[i] = rnd_f() * 2.0f;
    for (int i = 0; i < 64 * K; ++i) a_f16[i] = ore_f32_to_f16(rnd_f() * 0.15f);
    for (int i = 0; i < N * 64; ++i) b_f16[i] = ore_f32_to_f16(rnd_f() * 0.15f);

    for (size_t ri = 0; ri < sizeof(ranks) / sizeof(ranks[0]); ++ri) {
        const int   R     = ranks[ri];
        const float scale = (ri & 1u) ? (-1.25f / (float) R) : (2.0f / (float) R);
        for (size_t mi = 0; mi < sizeof(rows_ls) / sizeof(rows_ls[0]); ++mi) {
            const int M = rows_ls[mi];
            memcpy(y_ref, y0, (size_t) M * y_stride * sizeof(float));
            // Exact double-precision reference: y += scale * B (A x)
            for (int f = 0; f < M; ++f) {
                double zref[64];
                for (int r = 0; r < R; ++r) {
                    double acc = 0.0;
                    for (int k = 0; k < K; ++k) {
                        acc += (double) ore_f16_to_f32(a_f16[(size_t) r * K + k]) * (double) x[(size_t) f * K + k];
                    }
                    zref[r] = acc;
                }
                for (int o = 0; o < N; ++o) {
                    double dot = 0.0;
                    for (int r = 0; r < R; ++r) {
                        dot += (double) ore_f16_to_f32(b_f16[(size_t) o * R + r]) * zref[r];
                    }
                    y_ref[(size_t) f * y_stride + o] = (float) ((double) y_ref[(size_t) f * y_stride + o] + (double) scale * dot);
                }
            }

            for (int ti = 0; ti < K_TABLES; ++ti) {
                const ore_kernels * kt = ore_kernels_named(k_tables[ti]);
                if (!kt) continue;
                memset(z, 0, (size_t) M * R * sizeof(float));
                memcpy(y_got, y0, (size_t) M * y_stride * sizeof(float));
                // Split across odd row ranges like the thread pool does.
                const int mid_f = M / 2;
                const int mid_o = 37;
                if (mid_f > 0) kt->lora_down(a_f16, R, K, scale, x, (size_t) K, 0, mid_f, z);
                kt->lora_down(a_f16, R, K, scale, x, (size_t) K, mid_f, M, z);
                kt->lora_up_add(b_f16, 0, mid_o, R, z, M, y_got, (size_t) y_stride);
                kt->lora_up_add(b_f16, mid_o, N, R, z, M, y_got, (size_t) y_stride);

                double       mabs = 0.0;
                const double rel  = max_rel_err(y_got, y_ref, (size_t) M * y_stride, &mabs);
                CHECK(rel < 1e-5 && mabs < 1e-4, "kernel %s R=%d M=%d: rel=%.3g abs=%.3g", k_tables[ti], R, M, rel, mabs);
            }
        }
    }

    ore_free(x);
    ore_free(y0);
    ore_free(y_got);
    ore_free(y_ref);
    ore_free(z);
    ore_free(a_f16);
    ore_free(b_f16);
}

// ---- 2. Synthetic Scribe (`cohere_v2`) builder & tests ---------------------

typedef struct {
    char      name[80];
    int       dims[4];
    uint32_t  type;
    uint8_t * raw;
    size_t    bytes;
} s_tensor;

typedef struct {
    s_tensor t[256];
    int      n;
    int      ch, width, heads, head, wide, taps, layers;
    int      w_width, w_heads, w_kv, w_head, w_wide, writers, words, end;
} s_net;

static s_tensor * s_find(s_net * w, const char * name) {
    for (int i = 0; i < w->n; ++i) {
        if (strcmp(w->t[i].name, name) == 0) return &w->t[i];
    }
    return NULL;
}

static void s_add4(s_net * w, const char * name, int a, int b, int c, int e, uint32_t type, double spread, double level) {
    s_tensor *   t = &w->t[w->n++];
    const size_t n = (size_t) a * (size_t) b * (size_t) c * (size_t) e;
    snprintf(t->name, sizeof(t->name), "%s", name);
    t->dims[0] = a; t->dims[1] = b; t->dims[2] = c; t->dims[3] = e;
    t->type  = type;
    t->bytes = type == ORE_T_F32 ? n * 4u
             : type == ORE_T_Q8_0 ? (n / 32u) * 34u
             : (n / 256u) * (type == ORE_T_Q3_K ? 110u : type == ORE_T_Q6_K ? 210u : 144u);
    t->raw = (uint8_t *) calloc(1, t->bytes);
    if (type == ORE_T_F32) {
        for (size_t i = 0; i < n; ++i) {
            const float f = (float) (level + spread * rnd_f());
            memcpy(t->raw + 4u * i, &f, 4);
        }
        return;
    }
    const uint16_t d = ore_f32_to_f16((float) (spread / (type == ORE_T_Q8_0 ? 42.0 : type == ORE_T_Q3_K ? 35.0 : type == ORE_T_Q6_K ? 900.0 : 220.0)));
    const uint16_t m = ore_f32_to_f16((float) (spread / 30.0));
    for (size_t i = 0; i < t->bytes; ++i) t->raw[i] = (uint8_t) rnd_u32();
    if (type == ORE_T_Q8_0) {
        for (size_t k = 0; k < n / 32u; ++k) {
            memcpy(t->raw + k * 34u, &d, 2);
            for (int i = 0; i < 32; ++i) t->raw[k * 34u + 2u + (size_t) i] = (uint8_t) (int8_t) ((int) (rnd_u32() % 251u) - 125);
        }
    } else if (type == ORE_T_Q3_K) {
        for (size_t k = 0; k < n / 256u; ++k) memcpy(t->raw + k * 110u + 108u, &d, 2);
    } else if (type == ORE_T_Q6_K) {
        for (size_t k = 0; k < n / 256u; ++k) memcpy(t->raw + k * 210u + 208u, &d, 2);
    } else {
        for (size_t k = 0; k < n / 256u; ++k) {
            memcpy(t->raw + k * 144u, &d, 2);
            memcpy(t->raw + k * 144u + 2u, &m, 2);
        }
    }
}

static void s_add(s_net * w, const char * where, const char * part, int n_in, int n_out, uint32_t type, double spread, double level) {
    char name[96];
    snprintf(name, sizeof(name), "%s%s", where, part);
    s_add4(w, name, n_in, n_out, 1, 1, type, spread, level);
}

static void s_add_lin(s_net * w, const char * where, const char * part, int n_in, int n_out, uint32_t type, int bias) {
    char name[80];
    snprintf(name, sizeof(name), "%s%s", where, part);
    s_add(w, name, ".weight", n_in, n_out, type, 0.7 / sqrt((double) n_in), 0.0);
    if (bias) s_add(w, name, ".bias", n_out, 1, ORE_T_F32, 0.05, 0.0);
}

static s_net * make_scribe_net(uint32_t type) {
    s_net * w  = (s_net *) calloc(1, sizeof(*w));
    w->ch      = 32;
    w->width   = 256;
    w->heads   = 4;
    w->head    = 64;
    w->wide    = 512;
    w->taps    = 5;
    w->layers  = 2;
    w->w_width = 256;
    w->w_heads = 4;
    w->w_kv    = 2;
    w->w_head  = 64;
    w->w_wide  = 512;
    w->writers = 2;
    w->words   = 256;
    w->end     = 3;
    const uint32_t half = (type == ORE_T_Q3_K) ? ORE_T_Q4_K : type;
    s_add4(w, "enc.pre_encode.conv.0.weight", 3, 3, 1, w->ch, ORE_T_F32, 0.3, 0.0);
    s_add(w, "enc.pre_encode.conv.0", ".bias", w->ch, 1, ORE_T_F32, 0.05, 0.0);
    for (int i = 0; i < 2; ++i) {
        char name[64];
        snprintf(name, sizeof(name), "enc.pre_encode.conv.%d.weight", 2 + 3 * i);
        s_add4(w, name, 3, 3, 1, w->ch, ORE_T_F32, 0.3, 0.0);
        snprintf(name, sizeof(name), "enc.pre_encode.conv.%d.bias", 2 + 3 * i);
        s_add(w, name, "", w->ch, 1, ORE_T_F32, 0.05, 0.0);
        snprintf(name, sizeof(name), "enc.pre_encode.conv.%d.weight", 3 + 3 * i);
        s_add4(w, name, 1, 1, w->ch, w->ch, ORE_T_F32, 0.3, 0.0);
        snprintf(name, sizeof(name), "enc.pre_encode.conv.%d.bias", 3 + 3 * i);
        s_add(w, name, "", w->ch, 1, ORE_T_F32, 0.05, 0.0);
    }
    s_add_lin(w, "enc.pre_encode.out", "", 16 * w->ch, w->width, type, 1);
    for (int i = 0; i < w->layers; ++i) {
        const int d = w->width, a = w->heads * w->head;
        char      b[32], name[64];
        snprintf(b, sizeof(b), "enc.blocks.%d.", i);
        for (int f = 1; f <= 2; ++f) {
            snprintf(name, sizeof(name), "%snorm_ff%d.weight", b, f);
            s_add(w, name, "", d, 1, ORE_T_F32, 0.15, 1.0);
            snprintf(name, sizeof(name), "%sff%d.", b, f);
            s_add_lin(w, name, "gate_proj", d, w->wide, type, 1);
            s_add_lin(w, name, "up_proj", d, w->wide, type, 1);
            s_add_lin(w, name, "down_proj", w->wide, d, type, 1);
        }
        s_add(w, b, "norm_attn.weight", d, 1, ORE_T_F32, 0.15, 1.0);
        s_add_lin(w, b, "attn.linear_q", d, a, type, 0);
        s_add_lin(w, b, "attn.linear_k", d, a, type, 0);
        s_add_lin(w, b, "attn.linear_v", d, a, type, 0);
        s_add_lin(w, b, "attn.linear_out", a, d, half, 1);
        s_add(w, b, "attn.q_norm.weight", w->head, 1, ORE_T_F32, 0.15, 1.0);
        s_add(w, b, "attn.k_norm.weight", w->head, 1, ORE_T_F32, 0.15, 1.0);
        s_add(w, b, "norm_conv.weight", d, 1, ORE_T_F32, 0.15, 1.0);
        s_add_lin(w, b, "conv.pointwise1", d, 2 * d, type, 1);
        snprintf(name, sizeof(name), "%sconv.depthwise.weight", b);
        s_add4(w, name, w->taps, 1, d, 1, ORE_T_F32, 0.3, 0.0);
        s_add(w, b, "conv.depthwise.bias", d, 1, ORE_T_F32, 0.05, 0.0);
        s_add(w, b, "conv.bn.weight", d, 1, ORE_T_F32, 0.15, 1.0);
        s_add(w, b, "conv.bn.bias", d, 1, ORE_T_F32, 0.05, 0.0);
        s_add(w, b, "conv.bn.running_mean", d, 1, ORE_T_F32, 0.05, 0.0);
        s_add(w, b, "conv.bn.running_var", d, 1, ORE_T_F32, 0.02, 0.5);
        s_add_lin(w, b, "conv.pointwise2", d, d, type, 1);
    }
    s_add(w, "enc.final_norm.weight", "", w->width, 1, ORE_T_F32, 0.15, 1.0);
    s_add_lin(w, "enc_dec_proj", "", w->width, w->w_width, type, 0);
    s_add(w, "dec.embed.token.weight", "", w->w_width, w->words, type == ORE_T_F32 ? ORE_T_F32 : ORE_T_Q6_K, 0.03, 0.0);
    for (int i = 0; i < w->writers; ++i) {
        const int d = w->w_width, a = w->w_heads * w->w_head, kv = w->w_kv * w->w_head;
        char      b[32];
        snprintf(b, sizeof(b), "dec.blocks.%d.", i);
        s_add(w, b, "norm_self.weight", d, 1, ORE_T_F32, 0.15, 1.0);
        s_add_lin(w, b, "self_attn.q", d, a, type, 0);
        s_add_lin(w, b, "self_attn.k", d, kv, type, 0);
        s_add_lin(w, b, "self_attn.v", d, kv, type, 0);
        s_add_lin(w, b, "self_attn.out", a, d, half, 0);
        s_add(w, b, "self_attn.q_norm.weight", w->w_head, 1, ORE_T_F32, 0.15, 1.0);
        s_add(w, b, "self_attn.k_norm.weight", w->w_head, 1, ORE_T_F32, 0.15, 1.0);
        s_add(w, b, "norm_cross.weight", d, 1, ORE_T_F32, 0.15, 1.0);
        s_add_lin(w, b, "cross_attn.q", d, a, type, 0);
        s_add_lin(w, b, "cross_attn.k", d, a, type, 0);
        s_add_lin(w, b, "cross_attn.v", d, a, type, 0);
        s_add_lin(w, b, "cross_attn.out", a, d, half, 0);
        s_add(w, b, "cross_attn.q_norm.weight", w->w_head, 1, ORE_T_F32, 0.15, 1.0);
        s_add(w, b, "cross_attn.k_norm.weight", w->w_head, 1, ORE_T_F32, 0.15, 1.0);
        s_add(w, b, "norm_ff.weight", d, 1, ORE_T_F32, 0.15, 1.0);
        s_add_lin(w, b, "ffn.gate_proj", d, w->w_wide, type, 0);
        s_add_lin(w, b, "ffn.up_proj", d, w->w_wide, type, 0);
        s_add_lin(w, b, "ffn.down_proj", w->w_wide, d, type, 0);
    }
    s_add(w, "dec.final_norm.weight", "", w->w_width, 1, ORE_T_F32, 0.15, 1.0);
    return w;
}

static s_net * clone_scribe_net(const s_net * src) {
    s_net * dst = (s_net *) malloc(sizeof(*dst));
    *dst        = *src;
    for (int i = 0; i < src->n; ++i) {
        dst->t[i].raw = (uint8_t *) malloc(src->t[i].bytes);
        memcpy(dst->t[i].raw, src->t[i].raw, src->t[i].bytes);
    }
    return dst;
}

static void free_scribe_net(s_net * w) {
    for (int i = 0; i < w->n; ++i) free(w->t[i].raw);
    free(w);
}

static bbuf serialize_scribe(const s_net * w) {
    bbuf     b    = { NULL, 0, 0 };
    uint64_t keys = 0;
    bb_put(&b, "GGUF", 4);
    bb_u32(&b, 3);
    bb_u64(&b, (uint64_t) w->n);
    bb_u64(&b, 0);
#define KV_S(k, v) do { bb_str(&b, (k)); bb_u32(&b, 8); bb_str(&b, (v)); ++keys; } while (0)
#define KV_U(k, v) do { bb_str(&b, (k)); bb_u32(&b, 4); bb_u32(&b, (uint32_t) (v)); ++keys; } while (0)
#define KV_F(k, v) do { bb_str(&b, (k)); bb_u32(&b, 6); bb_f32(&b, (float) (v)); ++keys; } while (0)
    KV_S("general.architecture", "cohere_v2");
    KV_U("general.alignment", 32);
    KV_U("stt.frontend.num_mels", 128);
    KV_U("stt.frontend.sample_rate", 16000);
    KV_U("stt.frontend.n_fft", 512);
    KV_U("stt.frontend.win_length", 400);
    KV_U("stt.frontend.hop_length", 160);
    KV_F("stt.frontend.pre_emphasis", 0.97f);
    KV_F("stt.frontend.f_min", 0.0f);
    KV_F("stt.frontend.f_max", 8000.0f);
    KV_U("stt.cohere_v2.encoder.n_layers", w->layers);
    KV_U("stt.cohere_v2.encoder.d_model", w->width);
    KV_U("stt.cohere_v2.encoder.n_heads", w->heads);
    KV_U("stt.cohere_v2.encoder.head_dim", w->head);
    KV_S("stt.cohere_v2.encoder.ffn_act", "swiglu_silu");
    KV_F("stt.cohere_v2.encoder.ffn_residual_scale", 0.5f);
    KV_S("stt.cohere_v2.encoder.norm", "rms_norm");
    KV_F("stt.cohere_v2.encoder.rms_norm_eps", 1e-6f);
    KV_F("stt.cohere_v2.encoder.rope_theta", 10000.0f);
    KV_S("stt.cohere_v2.encoder.rope_style", "neox");
    KV_U("stt.cohere_v2.encoder.conv_kernel", w->taps);
    KV_S("stt.cohere_v2.encoder.conv_act", "silu");
    KV_U("stt.cohere_v2.encoder.subsampling_factor", 8);
    KV_U("stt.cohere_v2.encoder.subsampling_channels", w->ch);
    KV_S("stt.cohere_v2.encoder.subsampling_act", "silu");
    KV_U("stt.cohere_v2.decoder.n_layers", w->writers);
    KV_U("stt.cohere_v2.decoder.d_model", w->w_width);
    KV_U("stt.cohere_v2.decoder.n_heads", w->w_heads);
    KV_U("stt.cohere_v2.decoder.n_kv_heads", w->w_kv);
    KV_U("stt.cohere_v2.decoder.cross_n_heads", w->w_heads);
    KV_U("stt.cohere_v2.decoder.head_dim", w->w_head);
    KV_S("stt.cohere_v2.decoder.ffn_act", "swiglu_silu");
    KV_F("stt.cohere_v2.decoder.rms_norm_eps", 1e-6f);
    KV_F("stt.cohere_v2.decoder.rope_theta", 10000.0f);
    KV_S("stt.cohere_v2.decoder.rope_style", "neox");
    KV_U("stt.cohere_v2.generation.max_length", 16);
    {
        const uint32_t prefix[4] = { 9, 7, 4, 5 }, style[2] = { 6, 8 }, lang[2] = { 10, 11 };
        bb_str(&b, "stt.cohere_v2.prompt.prefix_token_ids");
        bb_u32(&b, 9); bb_u32(&b, 5); bb_u64(&b, 4); bb_put(&b, prefix, 16); ++keys;
        bb_str(&b, "stt.cohere_v2.prompt.transcript_style_token_ids");
        bb_u32(&b, 9); bb_u32(&b, 5); bb_u64(&b, 2); bb_put(&b, style, 8); ++keys;
        bb_str(&b, "stt.cohere_v2.prompt.language_token_ids");
        bb_u32(&b, 9); bb_u32(&b, 5); bb_u64(&b, 2); bb_put(&b, lang, 8); ++keys;
    }
    KV_U("stt.cohere_v2.prompt.auto_language_token_id", 2);
    bb_str(&b, "stt.cohere_v2.prompt.languages");
    bb_u32(&b, 9); bb_u32(&b, 8); bb_u64(&b, 2); bb_str(&b, "en"); bb_str(&b, "fr"); ++keys;
    KV_U("tokenizer.ggml.eos_token_id", w->end);
    bb_str(&b, "tokenizer.ggml.tokens");
    bb_u32(&b, 9); bb_u32(&b, 8); bb_u64(&b, (uint64_t) w->words); ++keys;
    for (int i = 0; i < w->words; ++i) {
        char s[16];
        if (i == 0) snprintf(s, sizeof(s), "<unk>");
        else if (i < 12) snprintf(s, sizeof(s), "<|p%d|>", i);
        else snprintf(s, sizeof(s), "%s%c%c", (i % 3 == 0) ? "\xe2\x96\x81" : "", 'a' + (i % 26), 'a' + (i / 26));
        bb_str(&b, s);
    }
    bb_str(&b, "tokenizer.ggml.token_type");
    bb_u32(&b, 9); bb_u32(&b, 5); bb_u64(&b, (uint64_t) w->words); ++keys;
    for (int i = 0; i < w->words; ++i) bb_u32(&b, i == 0 ? 2u : i < 12 ? 3u : 1u);
#undef KV_S
#undef KV_U
#undef KV_F
    memcpy(b.p + 16, &keys, 8);
    uint64_t at = 0;
    for (int i = 0; i < w->n; ++i) {
        const s_tensor * t    = &w->t[i];
        const uint32_t   dims = t->dims[3] > 1 ? 4u : t->dims[2] > 1 ? 3u : t->dims[1] > 1 ? 2u : 1u;
        bb_str(&b, t->name);
        bb_u32(&b, dims);
        for (uint32_t k = 0; k < dims; ++k) bb_u64(&b, (uint64_t) t->dims[k]);
        bb_u32(&b, t->type);
        bb_u64(&b, at);
        at += (t->bytes + 31u) & ~(uint64_t) 31u;
    }
    const uint8_t zero[32] = { 0 };
    bb_put(&b, zero, (32u - (b.n & 31u)) & 31u);
    for (int i = 0; i < w->n; ++i) {
        bb_put(&b, w->t[i].raw, w->t[i].bytes);
        bb_put(&b, zero, (32u - (w->t[i].bytes & 31u)) & 31u);
    }
    return b;
}

static const char * scribe_slot_tensor_name(int sec, int layer, int slot, char buf[80]) {
    if (sec == ORE_ADDON_SEC_ENC) {
        static const char * const parts[14] = {
            "ff1.gate_proj.weight", "ff1.up_proj.weight", "ff1.down_proj.weight",
            "attn.linear_q.weight", "attn.linear_k.weight", "attn.linear_v.weight", "attn.linear_out.weight",
            "ff2.gate_proj.weight", "ff2.up_proj.weight", "ff2.down_proj.weight",
            "", "",
            "conv.pointwise1.weight", "conv.pointwise2.weight",
        };
        snprintf(buf, 80, "enc.blocks.%d.%s", layer, parts[slot]);
    } else {
        static const char * const parts[11] = {
            "self_attn.q.weight", "self_attn.k.weight", "self_attn.v.weight", "self_attn.out.weight",
            "cross_attn.q.weight", "cross_attn.k.weight", "cross_attn.v.weight", "cross_attn.out.weight",
            "ffn.gate_proj.weight", "ffn.up_proj.weight", "ffn.down_proj.weight",
        };
        snprintf(buf, 80, "dec.blocks.%d.%s", layer, parts[slot]);
    }
    return buf;
}

static void test_scribe_addon(const char * prefix) {
    char p_base[512], p_fused[512], p_q3k[512], p_orlora[512], p_sidecar[512], p_alt[512];
    snprintf(p_base, sizeof(p_base), "%s_scribe_f32.gguf", prefix);
    snprintf(p_fused, sizeof(p_fused), "%s_scribe_fused.gguf", prefix);
    snprintf(p_q3k, sizeof(p_q3k), "%s_scribe_q3k.gguf", prefix);
    snprintf(p_orlora, sizeof(p_orlora), "%s_scribe.orlora", prefix);
    snprintf(p_sidecar, sizeof(p_sidecar), "%s_scribe_f32.gguf.orlora", prefix);
    snprintf(p_alt, sizeof(p_alt), "%s_scribe_alt.gguf", prefix);
    remove(p_sidecar);

    s_net * w = make_scribe_net(ORE_T_F32);
    bbuf    fb = serialize_scribe(w);
    CHECK(write_file_bytes(p_base, fb.p, fb.n), "scribe: write base gguf");

    const char *       err = NULL;
    ore_scribe_model * m   = ore_scribe_model_open(p_base, &err);
    CHECK(m != NULL, "scribe: open base: %s", err ? err : "?");
    if (!m) exit(1);
    CHECK(ore_scribe_model_has_addon(m) == 0, "scribe: base should have no addon");

    uint8_t base_sha[32];
    CHECK(ore_scribe_model_base_hash(m, base_sha) == 1, "scribe: base hash");

    float * clip = make_clip(8000);

    // Baseline run with NO add-on loaded.
    ore_scribe * s_clean = ore_scribe_open_kernels(m, 2, "generic");
    CHECK(s_clean && ore_scribe_run(s_clean, clip, 8000, "en") == ORE_OK, "scribe: clean run");
    const int    T_base    = s_clean->frames;
    const size_t n_sound   = (size_t) T_base * (size_t) m->w_width;
    float *      sound_off = (float *) malloc(n_sound * sizeof(float));
    float *      score_off = (float *) malloc((size_t) m->n_words * sizeof(float));
    memcpy(sound_off, s_clean->sound, n_sound * sizeof(float));
    memcpy(score_off, s_clean->last_scores, (size_t) m->n_words * sizeof(float));
    char text_off[1024];
    snprintf(text_off, sizeof(text_off), "%s", ore_scribe_text(s_clean));
    ore_scribe_close(s_clean);

    // Test both (mode 0 = subset of layers/slots, mode 1 = ALL layers & ALL 12+11 slots, ranks 2..64).
    const uint16_t ranks[] = { 2, 4, 7, 12, 16, 24, 32, 64 };
    static const int s_enc_slots[12] = {
        ORE_ADDON_ENC_FF1_UP, ORE_ADDON_ENC_FF1_UP2, ORE_ADDON_ENC_FF1_DOWN,
        ORE_ADDON_ENC_ATT_Q, ORE_ADDON_ENC_ATT_K, ORE_ADDON_ENC_ATT_V, ORE_ADDON_ENC_ATT_OUT,
        ORE_ADDON_ENC_FF2_UP, ORE_ADDON_ENC_FF2_UP2, ORE_ADDON_ENC_FF2_DOWN,
        ORE_ADDON_ENC_CONV_IN, ORE_ADDON_ENC_CONV_OUT,
    };
    for (int mode = 0; mode < 2; ++mode) {
        lora_spec specs[64];
        int       ns = 0;
        s_net *   wf = clone_scribe_net(w);

        for (int l = 0; l < w->layers; ++l) {
            if (mode == 0 && l == 0) continue;  // subset: only layer 1
            for (int si = 0; si < 12; ++si) {
                if (mode == 0 && (si % 2 != 0)) continue;
                const int  sl = s_enc_slots[si];
                char       tname[80];
                s_tensor * t = s_find(wf, scribe_slot_tensor_name(ORE_ADDON_SEC_ENC, l, sl, tname));
                const uint16_t r = ranks[(ns) % 8];
                lora_spec_fill(&specs[ns], ORE_ADDON_SEC_ENC, (uint16_t) l, (uint16_t) sl, r,
                               (uint32_t) t->dims[0], (uint32_t) t->dims[1], 0.4f / (float) r, 0.08f);
                fuse_lora_into_f32((float *) t->raw, &specs[ns]);
                ++ns;
            }
        }
        for (int l = 0; l < w->writers; ++l) {
            if (mode == 0 && l == 1) continue;  // subset: only writer 0
            for (int sl = 0; sl < 11; ++sl) {
                if (mode == 0 && (sl % 3 != 0)) continue;
                char       tname[80];
                s_tensor * t = s_find(wf, scribe_slot_tensor_name(ORE_ADDON_SEC_DEC, l, sl, tname));
                const uint16_t r = ranks[(ns + 3) % 8];
                lora_spec_fill(&specs[ns], ORE_ADDON_SEC_DEC, (uint16_t) l, (uint16_t) sl, r,
                               (uint32_t) t->dims[0], (uint32_t) t->dims[1], 0.4f / (float) r, 0.08f);
                fuse_lora_into_f32((float *) t->raw, &specs[ns]);
                ++ns;
            }
        }

        bbuf ff = serialize_scribe(wf);
        CHECK(write_file_bytes(p_fused, ff.p, ff.n), "scribe mode %d: write fused", mode);
        free(ff.p);
        free_scribe_net(wf);

        size_t    ad_sz = 0;
        uint8_t * ad_b  = build_orlora(ORE_ADDON_ARCH_SCRIBE, base_sha, specs, ns, 1, &ad_sz);
        CHECK(write_file_bytes(p_orlora, ad_b, ad_sz), "scribe mode %d: write orlora", mode);

        ore_scribe_model * mf = ore_scribe_model_open(p_fused, &err);
        CHECK(mf != NULL, "scribe mode %d: open fused: %s", mode, err ? err : "?");

        // Run fused reference on generic CPU.
        ore_scribe * sf = ore_scribe_open_kernels(mf, 2, "generic");
        CHECK(ore_scribe_run(sf, clip, 8000, "en") == ORE_OK, "scribe mode %d: run fused", mode);
        const int    ref_n_pieces = sf->m->n_prompt + 1 + sf->timings.pieces;
        float *      ref_sound    = (float *) malloc(n_sound * sizeof(float));
        float *      ref_scores   = (float *) malloc((size_t) m->n_words * sizeof(float));
        memcpy(ref_sound, sf->sound, n_sound * sizeof(float));
        memcpy(ref_scores, sf->last_scores, (size_t) m->n_words * sizeof(float));

        // Load add-on into base model (via file for mode 0, via memory for mode 1).
        const ore_status lst = (mode == 0)
                                   ? ore_scribe_model_load_addon(m, p_orlora, &err)
                                   : ore_scribe_model_load_addon_memory(m, ad_b, ad_sz, &err);
        CHECK(lst == ORE_OK && ore_scribe_model_has_addon(m) == 1, "scribe mode %d: load addon: %s", mode,
              err ? err : "?");

        // Confirm add-on actually changes outputs significantly!
        double diff_vs_off = 0.0;
        max_rel_err(ref_sound, sound_off, n_sound, &diff_vs_off);
        CHECK(diff_vs_off > 1e-3, "scribe mode %d: addon had negligible effect (%.3g)", mode, diff_vs_off);

        // Compare every available CPU kernel table against exact fused reference + bit-for-bit OFF.
        for (int ti = 0; ti < K_TABLES; ++ti) {
            ore_scribe * s = ore_scribe_open_kernels(m, 3, k_tables[ti]);
            if (!s) continue;
            // Default is OFF -> bit-for-bit identical to no add-on!
            CHECK(ore_scribe_addon_enabled(s) == 0, "scribe: default should be off");
            CHECK(ore_scribe_run(s, clip, 8000, "en") == ORE_OK, "scribe %s: run off", k_tables[ti]);
            if (strcmp(k_tables[ti], "sse") != 0) {
                CHECK(memcmp(s->sound, sound_off, n_sound * sizeof(float)) == 0,
                      "scribe mode %d %s: OFF sound not bit-for-bit identical", mode, k_tables[ti]);
                CHECK(memcmp(s->last_scores, score_off, (size_t) m->n_words * sizeof(float)) == 0,
                      "scribe mode %d %s: OFF scores not bit-for-bit identical", mode, k_tables[ti]);
                CHECK(strcmp(ore_scribe_text(s), text_off) == 0, "scribe mode %d %s: OFF text changed", mode, k_tables[ti]);
            }

            // Switch ON -> matches exact W + s B A within 1e-4 on BOTH encoder and writer!
            ore_scribe_set_addon(s, 1);
            CHECK(ore_scribe_addon_enabled(s) == 1, "scribe: enabled flag");
            CHECK(ore_scribe_run(s, clip, 8000, "en") == ORE_OK, "scribe %s: run on", k_tables[ti]);
            double       mabs = 0.0;
            const double erel = max_rel_err(s->sound, ref_sound, n_sound, &mabs);
            CHECK(erel < 1e-4 && mabs < 1e-4, "scribe mode %d %s enc: rel=%.3g abs=%.3g", mode, k_tables[ti], erel, mabs);
            const int got_n_pieces = s->m->n_prompt + 1 + s->timings.pieces;
            CHECK(got_n_pieces == ref_n_pieces &&
                      memcmp(s->pieces, sf->pieces, (size_t) ref_n_pieces * sizeof(int)) == 0,
                  "scribe mode %d %s writer: pieces differ (%d vs %d)", mode, k_tables[ti], got_n_pieces, ref_n_pieces);
            const double wrel = max_rel_err(s->last_scores, ref_scores, (size_t) m->n_words, &mabs);
            CHECK(wrel < 1e-4 && mabs < 1e-4, "scribe mode %d %s writer scores: rel=%.3g abs=%.3g", mode, k_tables[ti], wrel, mabs);

            // Switch OFF again -> restores exact bit-for-bit output!
            ore_scribe_set_addon(s, 0);
            CHECK(ore_scribe_run(s, clip, 8000, "en") == ORE_OK, "scribe %s: run off 2", k_tables[ti]);
            if (strcmp(k_tables[ti], "sse") != 0) {
                CHECK(memcmp(s->sound, sound_off, n_sound * sizeof(float)) == 0,
                      "scribe mode %d %s: ON->OFF sound not bit-for-bit identical", mode, k_tables[ti]);
                CHECK(memcmp(s->last_scores, score_off, (size_t) m->n_words * sizeof(float)) == 0,
                      "scribe mode %d %s: ON->OFF scores not bit-for-bit identical", mode, k_tables[ti]);
            }
            ore_scribe_close(s);
        }

        // Incremental read-ahead: feed with OFF, toggle ON before finish -> must NOT reuse stale prefix!
        if (mode == 1) {
            ore_scribe * sa = ore_scribe_open_kernels(m, 2, "generic");
            ore_scribe_set_addon(sa, 0);
            CHECK(ore_scribe_ahead_begin(sa, 0.5f) == ORE_OK, "scribe ahead begin");
            CHECK(ore_scribe_ahead_feed(sa, clip, 6400, NULL, NULL, 0) == ORE_OK, "scribe ahead feed");
            ore_scribe_set_addon(sa, 1);
            CHECK(ore_scribe_ahead_finish(sa, clip, 8000, -1, NULL, NULL, 0, "en") == ORE_OK, "scribe ahead finish");
            double       mabs = 0.0;
            const double erel = max_rel_err(sa->sound, ref_sound, n_sound, &mabs);
            CHECK(erel < 1e-4, "scribe ahead toggle ON: rel=%.3g (stale prefix?)", erel);
            ore_scribe_close(sa);
        }

#if ORE_SCRIBE_METAL
        {
            ore_scribe * sg = ore_scribe_open(m, 2);
            if (sg && ore_scribe_uses_gpu(sg)) {
                ore_scribe_set_addon(sg, 0);
                CHECK(ore_scribe_run(sg, clip, 8000, "en") == ORE_OK && sg->timings.graphics, "scribe metal off");
                float * gpu_off = (float *) malloc(n_sound * sizeof(float));
                memcpy(gpu_off, sg->sound, n_sound * sizeof(float));

                ore_scribe_set_addon(sg, 1);
                CHECK(ore_scribe_run(sg, clip, 8000, "en") == ORE_OK && sg->timings.graphics, "scribe metal on");
                double       mabs = 0.0;
                const double grel = max_rel_err(sg->sound, ref_sound, n_sound, &mabs);
                CHECK(grel < 0.02, "scribe mode %d metal enc: rel=%.4g", mode, grel);
                CHECK(sg->last_scores != NULL, "scribe mode %d metal writer: missing last_scores", mode);
                if (sg->last_scores) {
                    const double wrel = max_rel_err(sg->last_scores, ref_scores, (size_t) m->n_words, &mabs);
                    CHECK(wrel < 0.05, "scribe mode %d metal writer: rel=%.4g", mode, wrel);
                }

                ore_scribe_set_addon(sg, 0);
                CHECK(ore_scribe_run(sg, clip, 8000, "en") == ORE_OK && sg->timings.graphics, "scribe metal off2");
                CHECK(memcmp(sg->sound, gpu_off, n_sound * sizeof(float)) == 0,
                      "scribe mode %d metal ON->OFF not bit-for-bit identical", mode);
                free(gpu_off);
            }
            ore_scribe_close(sg);
        }
#endif

        // Validation & negative refusal tests (once, on mode 1).
        if (mode == 1) {
            // 1. Same-shape, same-size base model with 1 flipped weight byte in the tail -> MUST refuse!
            bbuf alt = fb;
            alt.p    = (uint8_t *) malloc(fb.n);
            memcpy(alt.p, fb.p, fb.n);
            alt.p[fb.n - 77u] ^= 0x55u;
            CHECK(write_file_bytes(p_alt, alt.p, alt.n), "scribe: write alt gguf");
            free(alt.p);
            ore_scribe_model * ma = ore_scribe_model_open(p_alt, &err);
            CHECK(ma != NULL, "scribe: open alt");
            uint8_t alt_sha[32];
            CHECK(ore_scribe_model_base_hash(ma, alt_sha) == 1 && memcmp(alt_sha, base_sha, 32) != 0,
                  "scribe: ORBASEH1 must distinguish flipped weight byte");
            err = NULL;
            CHECK(ore_scribe_model_load_addon_memory(ma, ad_b, ad_sz, &err) == ORE_ERR_INVALID && err && *err,
                  "scribe: wrong base hash not refused");
            CHECK(ore_scribe_model_has_addon(ma) == 0, "scribe: refused addon must leave has_addon=0");
            ore_scribe * sa_ok = ore_scribe_open_kernels(ma, 1, "generic");
            CHECK(ore_scribe_run(sa_ok, clip, 8000, "en") == ORE_OK, "scribe: base continues after refusal");
            ore_scribe_close(sa_ok);
            ore_scribe_model_close(ma);

            // 2. Corruptions & truncations on valid base model (existing add-on stays intact on failure!).
            // First unload so has_addon == 0, then verify every bad blob is refused with clear reason.
            CHECK(ore_scribe_model_load_addon(m, NULL, &err) == ORE_OK && !ore_scribe_model_has_addon(m),
                  "scribe: unload");
            const size_t cuts[] = { 0, 1, 7, 8, 40, 95, 96, 120, ad_sz / 2, ad_sz - 64, ad_sz - 1 };
            for (size_t ci = 0; ci < sizeof(cuts) / sizeof(cuts[0]); ++ci) {
                err = NULL;
                CHECK(ore_scribe_model_load_addon_memory(m, ad_b, cuts[ci], &err) == ORE_ERR_INVALID && err && *err,
                      "scribe: cut=%zu not refused", cuts[ci]);
            }
            // Flipped magic, version, flags, arch, dtype, header CRC, data CRC, padding, rank=3, rank=65, NaN, Inf.
            uint8_t * mut = (uint8_t *) malloc(ad_sz);
            const size_t flips[] = { 0, 8, 12, 16, 20, 32, 36, 40, ad_sz - 10 };
            for (size_t fi = 0; fi < sizeof(flips) / sizeof(flips[0]); ++fi) {
                memcpy(mut, ad_b, ad_sz);
                mut[flips[fi]] ^= 0x01u;
                err = NULL;
                CHECK(ore_scribe_model_load_addon_memory(m, mut, ad_sz, &err) == ORE_ERR_INVALID && err && *err,
                      "scribe: flip at %zu not refused", flips[fi]);
            }
            // Corrupt rank=0, rank=65, wrong out_dim, NaN FP16 weight (with CRC disabled so parser checks it!).
            {
                size_t    nc_sz = 0;
                uint8_t * nc    = build_orlora(ORE_ADDON_ARCH_SCRIBE, base_sha, specs, 1, 0, &nc_sz);
                uint8_t * b2    = (uint8_t *) malloc(nc_sz);
                const uint16_t bad_ranks[2] = { 0, 65 };
                for (int k = 0; k < 2; ++k) {
                    memcpy(b2, nc, nc_sz);
                    memcpy(b2 + 96 + 6, &bad_ranks[k], 2);
                    err = NULL;
                    CHECK(ore_scribe_model_load_addon_memory(m, b2, nc_sz, &err) == ORE_ERR_INVALID && err && *err,
                          "scribe: bad rank %u not refused", bad_ranks[k]);
                }
                memcpy(b2, nc, nc_sz);
                const uint32_t bad_out = specs[0].out_dim + 1u;
                memcpy(b2 + 96 + 12, &bad_out, 4);
                err = NULL;
                CHECK(ore_scribe_model_load_addon_memory(m, b2, nc_sz, &err) == ORE_ERR_INVALID && err && *err,
                      "scribe: wrong dim not refused");
                // Non-finite FP16 weight (0x7e00 = NaN, 0x7c00 = +Inf)
                const size_t ds = align64(96u + 40u);
                const uint16_t bad_h[2] = { 0x7e00u, 0x7c00u };
                for (int k = 0; k < 2; ++k) {
                    memcpy(b2, nc, nc_sz);
                    memcpy(b2 + ds, &bad_h[k], 2);
                    err = NULL;
                    CHECK(ore_scribe_model_load_addon_memory(m, b2, nc_sz, &err) == ORE_ERR_INVALID && err && *err,
                          "scribe: non-finite f16 0x%04x not refused", bad_h[k]);
                }
                // Non-finite scale
                memcpy(b2, nc, nc_sz);
                const float nanf = NAN;
                memcpy(b2 + 96 + 16, &nanf, 4);
                err = NULL;
                CHECK(ore_scribe_model_load_addon_memory(m, b2, nc_sz, &err) == ORE_ERR_INVALID && err && *err,
                      "scribe: NaN scale not refused");
                free(b2);
                free(nc);
            }
            // Duplicate / unsorted directory entries (with CRC disabled)
            if (ns >= 2) {
                size_t    nc_sz = 0;
                uint8_t * nc    = build_orlora(ORE_ADDON_ARCH_SCRIBE, base_sha, specs, 2, 0, &nc_sz);
                uint8_t   tmp40[40];
                memcpy(tmp40, nc + 96, 40);
                memcpy(nc + 96, nc + 96 + 40, 40);
                memcpy(nc + 96 + 40, tmp40, 40);
                err = NULL;
                CHECK(ore_scribe_model_load_addon_memory(m, nc, nc_sz, &err) == ORE_ERR_INVALID && err && *err,
                      "scribe: unsorted directory not refused");
                free(nc);
            }
            free(mut);

            // Base model still runs bit-for-bit identically after all refusals!
            ore_scribe * s_after = ore_scribe_open_kernels(m, 2, "generic");
            CHECK(ore_scribe_run(s_after, clip, 8000, "en") == ORE_OK &&
                      memcmp(s_after->sound, sound_off, n_sound * sizeof(float)) == 0,
                  "scribe: base model damaged after refusals");
            ore_scribe_close(s_after);

            // 3. Sidecar auto-discovery: corrupt sidecar does NOT break open; valid sidecar auto-loads (default OFF).
            uint8_t junk[128];
            memset(junk, 0xaa, sizeof(junk));
            CHECK(write_file_bytes(p_sidecar, junk, sizeof(junk)), "scribe: write junk sidecar");
            ore_scribe_model * mc = ore_scribe_model_open(p_base, &err);
            CHECK(mc != NULL && ore_scribe_model_has_addon(mc) == 0,
                  "scribe: corrupt sidecar broke model open or loaded");
            ore_scribe_model_close(mc);

            CHECK(write_file_bytes(p_sidecar, ad_b, ad_sz), "scribe: write valid sidecar");
            ore_scribe_model * ms = ore_scribe_model_open(p_base, &err);
            CHECK(ms != NULL && ore_scribe_model_has_addon(ms) == 1, "scribe: sidecar not auto-discovered");
            if (ms) {
                ore_scribe * ss = ore_scribe_open_kernels(ms, 2, "generic");
                CHECK(ore_scribe_addon_enabled(ss) == 0, "scribe: sidecar should default to off");
                CHECK(ore_scribe_run(ss, clip, 8000, "en") == ORE_OK &&
                          memcmp(ss->sound, sound_off, n_sound * sizeof(float)) == 0,
                      "scribe: sidecar off not bit-for-bit identical");
                ore_scribe_set_addon(ss, 1);
                CHECK(ore_scribe_run(ss, clip, 8000, "en") == ORE_OK, "scribe: sidecar on run");
                double       mabs = 0.0;
                const double erel = max_rel_err(ss->sound, ref_sound, n_sound, &mabs);
                CHECK(erel < 1e-4, "scribe: sidecar on accuracy rel=%.3g", erel);
                ore_scribe_close(ss);
                ore_scribe_model_close(ms);
            }
            remove(p_sidecar);
        }

        ore_scribe_close(sf);
        ore_scribe_model_close(mf);
        free(ref_sound);
        free(ref_scores);
        free(ad_b);
        lora_spec_free(specs, ns);
    }

    // Quantized Q3_K/Q4_K Scribe: verify ON works deterministically across SIMD tables and OFF is bit-for-bit identical.
    {
        s_net * wq  = make_scribe_net(ORE_T_Q3_K);
        bbuf    fq  = serialize_scribe(wq);
        CHECK(write_file_bytes(p_q3k, fq.p, fq.n), "scribe q3k: write");
        free(fq.p);
        ore_scribe_model * mq = ore_scribe_model_open(p_q3k, &err);
        CHECK(mq != NULL, "scribe q3k: open: %s", err ? err : "?");
        if (mq) {
            uint8_t qsha[32];
            ore_scribe_model_base_hash(mq, qsha);
            ore_scribe * sq0 = ore_scribe_open_kernels(mq, 2, "generic");
            CHECK(ore_scribe_run(sq0, clip, 8000, "en") == ORE_OK, "scribe q3k: clean");
            const size_t qn = (size_t) sq0->frames * (size_t) mq->w_width;
            float *      q_off = (float *) malloc(qn * sizeof(float));
            memcpy(q_off, sq0->sound, qn * sizeof(float));
            ore_scribe_close(sq0);

            lora_spec qsp[4];
            lora_spec_fill(&qsp[0], ORE_ADDON_SEC_ENC, 0, ORE_ADDON_ENC_FF1_UP, 16, 256, 512, 0.05f, 0.1f);
            lora_spec_fill(&qsp[1], ORE_ADDON_SEC_ENC, 0, ORE_ADDON_ENC_ATT_Q, 16, 256, 256, 0.05f, 0.1f);
            lora_spec_fill(&qsp[2], ORE_ADDON_SEC_DEC, 0, ORE_ADDON_DEC_CROSS_K, 16, 256, 256, 0.05f, 0.1f);
            lora_spec_fill(&qsp[3], ORE_ADDON_SEC_DEC, 1, ORE_ADDON_DEC_FF_DOWN, 16, 512, 256, 0.05f, 0.1f);
            size_t    qsz = 0;
            uint8_t * qb  = build_orlora(ORE_ADDON_ARCH_SCRIBE, qsha, qsp, 4, 1, &qsz);
            CHECK(ore_scribe_model_load_addon_memory(mq, qb, qsz, &err) == ORE_OK, "scribe q3k: load addon");
            float * q_on_ref = NULL;
            for (int ti = 0; ti < K_TABLES; ++ti) {
                ore_scribe * sq = ore_scribe_open_kernels(mq, 2, k_tables[ti]);
                if (!sq) continue;
                CHECK(ore_scribe_run(sq, clip, 8000, "en") == ORE_OK, "scribe q3k %s off", k_tables[ti]);
                if (strcmp(k_tables[ti], "sse") != 0) {
                    CHECK(memcmp(sq->sound, q_off, qn * sizeof(float)) == 0, "scribe q3k %s off diff", k_tables[ti]);
                }
                ore_scribe_set_addon(sq, 1);
                CHECK(ore_scribe_run(sq, clip, 8000, "en") == ORE_OK, "scribe q3k %s on", k_tables[ti]);
                if (!q_on_ref) {
                    q_on_ref = (float *) malloc(qn * sizeof(float));
                    memcpy(q_on_ref, sq->sound, qn * sizeof(float));
                    double da = 0.0;
                    max_rel_err(q_on_ref, q_off, qn, &da);
                    CHECK(da > 1e-3, "scribe q3k: addon had no effect");
                } else if (strcmp(k_tables[ti], "sse") != 0) {
                    double       da = 0.0;
                    const double dr = max_rel_err(sq->sound, q_on_ref, qn, &da);
                    CHECK(dr < 1e-5, "scribe q3k %s vs generic: rel=%.3g", k_tables[ti], dr);
                }
                ore_scribe_close(sq);
            }
            free(q_on_ref);
            free(q_off);
            free(qb);
            lora_spec_free(qsp, 4);
            ore_scribe_model_close(mq);
        }
        free_scribe_net(wq);
    }

    // 1,000 ON/OFF switches + 1,000 load/unload cycles without growing memory.
    {
        lora_spec sp[2];
        lora_spec_fill(&sp[0], ORE_ADDON_SEC_ENC, 0, ORE_ADDON_ENC_ATT_Q, 16, 256, 256, 0.05f, 0.08f);
        lora_spec_fill(&sp[1], ORE_ADDON_SEC_DEC, 0, ORE_ADDON_DEC_FF_UP, 16, 256, 512, 0.05f, 0.08f);
        size_t    asz = 0;
        uint8_t * ab  = build_orlora(ORE_ADDON_ARCH_SCRIBE, base_sha, sp, 2, 1, &asz);
        CHECK(ore_scribe_model_load_addon_memory(m, ab, asz, &err) == ORE_OK, "scribe stress: load");
        ore_scribe * ss = ore_scribe_open_kernels(m, 1, "generic");
        // Warm up once both ON and OFF.
        ore_scribe_set_addon(ss, 1);
        CHECK(ore_scribe_encode(ss, clip, 1600) == ORE_OK, "scribe stress warm on");
        ore_scribe_set_addon(ss, 0);
        CHECK(ore_scribe_encode(ss, clip, 1600) == ORE_OK, "scribe stress warm off");
        const size_t rss0 = current_rss_bytes();
        for (int i = 0; i < 1000; ++i) {
            ore_scribe_set_addon(ss, i & 1);
            if ((i % 20) == 0) {
                CHECK(ore_scribe_encode(ss, clip, 1600) == ORE_OK, "scribe stress enc %d", i);
            }
        }
        for (int i = 0; i < 1000; ++i) {
            CHECK(ore_scribe_model_load_addon_memory(m, ab, asz, &err) == ORE_OK, "scribe stress reload %d", i);
            CHECK(ore_scribe_model_load_addon_memory(m, NULL, 0, &err) == ORE_OK, "scribe stress unload %d", i);
        }
        const size_t rss1 = current_rss_bytes();
        if (rss0 > 0 && rss1 > rss0) {
            const size_t delta = rss1 - rss0;
            CHECK(delta < 8u * 1024u * 1024u, "scribe 1000 switches grew RSS by %zu bytes", delta);
        }
        ore_scribe_close(ss);
        free(ab);
        lora_spec_free(sp, 2);
    }

    free(sound_off);
    free(score_off);
    free(clip);
    free(fb.p);
    ore_scribe_model_close(m);
    free_scribe_net(w);
    remove(p_base);
    remove(p_fused);
    remove(p_q3k);
    remove(p_orlora);
    remove(p_alt);
}

// ---- 3. Synthetic Ear (`zapformer-rnnt`) builder & tests -------------------

typedef struct {
    char      name[48];
    int       n_in, n_out;
    uint32_t  type;
    uint8_t * raw;
    size_t    bytes;
} e_tensor;

typedef struct {
    e_tensor t[256];
    int      n;
    int      width, hidden, pieces, languages;
    int      c1, c2, c3, mid, head, per_frame, att;
    int      stacks, d[4], layers[4], pair[4], taps[4], up[4];
} e_net;

static e_tensor * e_find(e_net * w, const char * name) {
    for (int i = 0; i < w->n; ++i) {
        if (strcmp(w->t[i].name, name) == 0) return &w->t[i];
    }
    return NULL;
}

static e_tensor * e_add(e_net * w, const char * name, int n_in, int n_out, uint32_t type, double spread, double level) {
    e_tensor * t = &w->t[w->n++];
    snprintf(t->name, sizeof(t->name), "%s", name);
    t->n_in  = n_in;
    t->n_out = n_out;
    if (type == ORE_T_Q4_K && (n_in % 256) != 0) type = ORE_T_Q8_0;
    t->type        = type;
    const size_t n = (size_t) n_in * (size_t) n_out;
    t->bytes       = type == ORE_T_F32 ? n * 4u : type == ORE_T_Q8_0 ? (n / 32u) * 34u : (n / 256u) * 144u;
    t->raw         = (uint8_t *) calloc(1, t->bytes);
    if (type == ORE_T_F32) {
        for (size_t i = 0; i < n; ++i) {
            const float f = (float) (level + spread * rnd_f());
            memcpy(t->raw + 4u * i, &f, 4);
        }
    } else if (type == ORE_T_Q8_0) {
        const uint16_t h = ore_f32_to_f16((float) (spread * 3.0 / 127.0));
        for (size_t b = 0; b < n / 32u; ++b) {
            memcpy(t->raw + b * 34u, &h, 2);
            for (int i = 0; i < 32; ++i) t->raw[b * 34u + 2u + (size_t) i] = (uint8_t) (int8_t) ((int) (rnd_u32() % 251u) - 125);
        }
    }
    return t;
}

static void e_add_lin(e_net * w, const char * name, int n_in, int n_out, uint32_t type) {
    char s[48];
    snprintf(s, sizeof(s), "%s.w", name);
    e_add(w, s, n_in, n_out, type, 0.7 / sqrt((double) n_in), 0.0);
    snprintf(s, sizeof(s), "%s.b", name);
    e_add(w, s, n_out, 1, ORE_T_F32, 0.05, 0.0);
}

static void e_add_layer_lin(e_net * w, int l, const char * part, int n_in, int n_out, uint32_t type) {
    char s[32];
    snprintf(s, sizeof(s), "l%d.%s", l, part);
    e_add_lin(w, s, n_in, n_out, type);
}

static void e_add_layer(e_net * w, int l, const char * part, int n_in, int n_out, double spread, double level) {
    char s[32];
    snprintf(s, sizeof(s), "l%d.%s", l, part);
    e_add(w, s, n_in, n_out, ORE_T_F32, spread, level);
}

static e_net * make_ear_net(uint32_t type) {
    e_net * w    = (e_net *) calloc(1, sizeof(*w));
    const int u  = 64;
    w->width     = u;
    w->hidden    = 64;
    w->pieces    = 40;
    w->languages = 2;
    w->stacks    = 3;
    w->c1        = 32;
    w->c2        = 32;
    w->c3        = 32;
    w->mid       = 96;
    w->head      = 64;
    w->per_frame = 3;
    w->att       = 2;
    const int d[3] = { u, 2 * u, u }, layers[3] = { 2, 2, 1 }, pair[3] = { 1, 2, 1 }, taps[3] = { 5, 3, 5 },
              up[3] = { 4 * u, 3 * 2 * u, 4 * u };
    e_tensor * win = e_add(w, "mel.window", 320, 1, ORE_T_F32, 0.0, 0.0);
    for (int i = 0; i < 320; ++i) {
        const float f = (float) (0.5 - 0.5 * cos(2.0 * M_PI * i / 320.0));
        memcpy(win->raw + 4u * (size_t) i, &f, 4);
    }
    e_tensor * fb = e_add(w, "mel.fb", 161, 64, ORE_T_F32, 0.0, 0.0);
    for (int b = 0; b < 64; ++b) {
        for (int f = 0; f < 161; ++f) {
            const float x = (float) fmax(0.0, 1.0 - fabs((double) f - 2.5 * (double) b - 1.0) / 2.5);
            memcpy(fb->raw + 4u * (size_t) (b * 161 + f), &x, 4);
        }
    }
    e_add_lin(w, "fe.c1", 9, w->c1, ORE_T_F32);
    e_add_lin(w, "fe.c2", 9 * w->c1, w->c2, ORE_T_F32);
    e_add_lin(w, "fe.c3", 9 * w->c2, w->c3, ORE_T_F32);
    e_add(w, "fe.cd.w", w->c3, 9, ORE_T_F32, 1.0 / sqrt((double) w->c3), 0.0);
    e_add(w, "fe.cd.b", w->c3, 1, ORE_T_F32, 0.05, 0.0);
    e_add_lin(w, "fe.cp1", w->c3, w->mid, ORE_T_F32);
    e_add_lin(w, "fe.cp2", w->mid, w->c3, ORE_T_F32);
    e_add_lin(w, "fe.out", 15 * w->c3, w->width, type);
    e_add(w, "lang.emb", 128, w->languages, ORE_T_F32, 0.25, 0.0);
    int l = 0;
    for (int s = 0; s < 3; ++s) {
        char name[32];
        w->d[s] = d[s]; w->layers[s] = layers[s]; w->pair[s] = pair[s]; w->taps[s] = taps[s]; w->up[s] = up[s];
        snprintf(name, sizeof(name), "s%d.proj", s);
        e_add(w, name, w->width * pair[s], d[s], type, 0.7 / sqrt((double) (w->width * pair[s])), 0.0);
        snprintf(name, sizeof(name), "s%d.back", s);
        e_add(w, name, d[s], w->width * pair[s], type, 0.7 / sqrt((double) d[s]), 0.0);
        snprintf(name, sizeof(name), "s%d.rs", s);
        e_add(w, name, layers[s] + 1, 1, ORE_T_F32, 0.1, 0.5);
        snprintf(name, sizeof(name), "s%d.in", s);
        e_add(w, name, 1, 1, ORE_T_F32, 0.0, 0.7);
        for (int i = 0; i < layers[s]; ++i, ++l) {
            e_add_layer_lin(w, l, "ff1a", d[s], up[s], type);
            e_add_layer_lin(w, l, "ff1b", up[s], d[s], type);
            e_add_layer_lin(w, l, "ff2a", d[s], up[s], type);
            e_add_layer_lin(w, l, "ff2b", up[s], d[s], type);
            e_add_layer_lin(w, l, "qk", d[s], w->att * d[s], type);
            e_add_layer_lin(w, l, "vg", d[s], 3 * w->att * d[s] / 2, type);
            e_add_layer_lin(w, l, "ao", w->att * d[s] / 2, d[s], type);
            e_add_layer_lin(w, l, "ca", d[s], 2 * d[s], type);
            e_add_layer_lin(w, l, "cb", d[s], d[s], type);
            e_add_layer(w, l, "an", d[s], 1, 0.15, 1.0);
            e_add_layer(w, l, "no", d[s], 1, 0.15, 1.0);
            e_add_layer(w, l, "wm", d[s], 1, 0.15, 0.0);
            e_add_layer(w, l, "dw.w", d[s], taps[s], 0.3, 0.0);
            e_add_layer(w, l, "dw.b", d[s], 1, 0.05, 0.0);
        }
    }
    e_tensor *  norm  = e_add(w, "out.norm", 2, 1, ORE_T_F32, 0.0, 0.0);
    const float on[2] = { 0.9f, 1e-3f };
    memcpy(norm->raw, on, 8);
    e_add_lin(w, "fuse.a", w->width, 2 * w->width, type);
    e_add(w, "fuse.a.lang", 128, 2 * w->width, ORE_T_F32, 0.05, 0.0);
    e_add_lin(w, "fuse.b", 2 * w->width, w->width, type);
    const int h = w->hidden, v = w->pieces + 1;
    e_add(w, "e2e.embed", h, v, ORE_T_F32, 0.5, 0.0);
    e_add(w, "e2e.wx", h, 4 * h, ORE_T_F32, 0.2, 0.0);
    e_add(w, "e2e.wh", h, 4 * h, ORE_T_F32, 0.2, 0.0);
    e_add(w, "e2e.wb", 4 * h, 1, ORE_T_F32, 0.05, 0.0);
    e_add_lin(w, "e2e.pred", h, h, ORE_T_F32);
    e_add_lin(w, "e2e.enc", w->width, h, ORE_T_F32);
    e_add(w, "e2e.out.w", h, v, ORE_T_F32, 0.25, 0.0);
    e_tensor * out_b = e_add(w, "e2e.out.b", v, 1, ORE_T_F32, 0.1, 0.0);
    const float quiet = 2.5f;
    memcpy(out_b->raw + 4u * (size_t) (v - 1), &quiet, 4);
    return w;
}

static e_net * clone_ear_net(const e_net * src) {
    e_net * dst = (e_net *) malloc(sizeof(*dst));
    *dst        = *src;
    for (int i = 0; i < src->n; ++i) {
        dst->t[i].raw = (uint8_t *) malloc(src->t[i].bytes);
        memcpy(dst->t[i].raw, src->t[i].raw, src->t[i].bytes);
    }
    return dst;
}

static void free_ear_net(e_net * w) {
    for (int i = 0; i < w->n; ++i) free(w->t[i].raw);
    free(w);
}

static bbuf serialize_ear(const e_net * w) {
    bbuf b = { NULL, 0, 0 };
    bb_put(&b, "GGUF", 4);
    bb_u32(&b, 3);
    bb_u64(&b, (uint64_t) w->n);
    bb_u64(&b, 4);
    bb_str(&b, "general.architecture"); bb_u32(&b, 8); bb_str(&b, "zapformer-rnnt");
    bb_str(&b, "general.alignment");    bb_u32(&b, 4); bb_u32(&b, 64);
    bb_str(&b, "e2e.pieces");           bb_u32(&b, 9); bb_u32(&b, 8); bb_u64(&b, (uint64_t) w->pieces);
    for (int i = 0; i < w->pieces; ++i) {
        char s[16];
        if (i == 0) snprintf(s, sizeof(s), "<unk>");
        else if (i == 1) snprintf(s, sizeof(s), "<s>");
        else snprintf(s, sizeof(s), "%s%c%c", (i % 2 == 0) ? "\xe2\x96\x81" : "", 'a' + (i % 26), 'a' + (i / 26));
        bb_str(&b, s);
    }
    bb_str(&b, "e2e.types"); bb_u32(&b, 9); bb_u32(&b, 5); bb_u64(&b, (uint64_t) w->pieces);
    for (int i = 0; i < w->pieces; ++i) bb_u32(&b, i == 0 ? 2u : i == 1 ? 3u : 1u);
    uint64_t at = 0;
    for (int i = 0; i < w->n; ++i) {
        const e_tensor * t = &w->t[i];
        bb_str(&b, t->name);
        bb_u32(&b, t->n_out > 1 ? 2u : 1u);
        bb_u64(&b, (uint64_t) t->n_in);
        if (t->n_out > 1) bb_u64(&b, (uint64_t) t->n_out);
        bb_u32(&b, t->type);
        bb_u64(&b, at);
        at += (t->bytes + 63u) & ~(uint64_t) 63u;
    }
    const uint8_t zero[64] = { 0 };
    bb_put(&b, zero, (64u - (b.n & 63u)) & 63u);
    for (int i = 0; i < w->n; ++i) {
        bb_put(&b, w->t[i].raw, w->t[i].bytes);
        bb_put(&b, zero, (64u - (w->t[i].bytes & 63u)) & 63u);
    }
    return b;
}

static void test_ear_addon(const char * prefix) {
    char p_base[512], p_fused[512], p_q80[512], p_orlora[512], p_side[512];
    snprintf(p_base, sizeof(p_base), "%s_ear_f32.gguf", prefix);
    snprintf(p_fused, sizeof(p_fused), "%s_ear_fused.gguf", prefix);
    snprintf(p_q80, sizeof(p_q80), "%s_ear_q80.gguf", prefix);
    snprintf(p_orlora, sizeof(p_orlora), "%s_ear.orlora", prefix);
    snprintf(p_side, sizeof(p_side), "%s_ear_f32.orlora", prefix);
    remove(p_side);

    e_net * w  = make_ear_net(ORE_T_F32);
    bbuf    fb = serialize_ear(w);
    CHECK(write_file_bytes(p_base, fb.p, fb.n), "ear: write base");
    free(fb.p);

    const char *    err = NULL;
    ore_ear_model * m   = ore_ear_model_open(p_base, &err);
    CHECK(m != NULL, "ear: open base: %s", err ? err : "?");
    if (!m) exit(1);

    uint8_t base_sha[32];
    CHECK(ore_ear_model_base_hash(m, base_sha) == 1, "ear: base hash");

    float *   clip    = make_clip(9600);
    ore_ear * e_clean = ore_ear_open_kernels(m, 2, "generic");
    CHECK(ore_ear_run(e_clean, clip, 9600) == ORE_OK, "ear: clean run");
    const size_t n_proj   = (size_t) e_clean->frames * (size_t) m->hidden;
    float *      proj_off = (float *) malloc(n_proj * sizeof(float));
    memcpy(proj_off, e_clean->proj, n_proj * sizeof(float));
    ore_ear_close(e_clean);

    static const int          ear_slots[9] = {
        ORE_ADDON_ENC_FF1_UP, ORE_ADDON_ENC_FF1_DOWN, ORE_ADDON_ENC_ATT_QK, ORE_ADDON_ENC_ATT_VG,
        ORE_ADDON_ENC_ATT_OUT, ORE_ADDON_ENC_CONV_IN, ORE_ADDON_ENC_CONV_OUT,
        ORE_ADDON_ENC_FF2_UP, ORE_ADDON_ENC_FF2_DOWN,
    };
    static const char * const ear_parts[9] = {
        "ff1a.w", "ff1b.w", "qk.w", "vg.w", "ao.w", "ca.w", "cb.w", "ff2a.w", "ff2b.w",
    };
    const uint16_t            ranks[]      = { 2, 4, 8, 12, 16, 24, 32, 64 };

    for (int mode = 0; mode < 2; ++mode) {
        lora_spec specs[64];
        int       ns = 0;
        e_net *   wf = clone_ear_net(w);
        for (int l = 0; l < 5; ++l) {
            if (mode == 0 && (l == 1 || l == 3)) continue;  // subset of layers
            for (int si = 0; si < 9; ++si) {
                if (mode == 0 && (si % 2 != 0)) continue;
                char       tname[48];
                snprintf(tname, sizeof(tname), "l%d.%s", l, ear_parts[si]);
                e_tensor *     t = e_find(wf, tname);
                const uint16_t r = ranks[ns % 8];
                lora_spec_fill(&specs[ns], ORE_ADDON_SEC_ENC, (uint16_t) l, (uint16_t) ear_slots[si], r,
                               (uint32_t) t->n_in, (uint32_t) t->n_out, 0.35f / (float) r, 0.08f);
                fuse_lora_into_f32((float *) t->raw, &specs[ns]);
                ++ns;
            }
        }
        bbuf ff = serialize_ear(wf);
        CHECK(write_file_bytes(p_fused, ff.p, ff.n), "ear mode %d: write fused", mode);
        free(ff.p);
        free_ear_net(wf);

        size_t    ad_sz = 0;
        uint8_t * ad_b  = build_orlora(ORE_ADDON_ARCH_EAR, base_sha, specs, ns, 1, &ad_sz);
        CHECK(write_file_bytes(p_orlora, ad_b, ad_sz), "ear mode %d: write orlora", mode);

        ore_ear_model * mf = ore_ear_model_open(p_fused, &err);
        CHECK(mf != NULL, "ear mode %d: open fused: %s", mode, err ? err : "?");
        ore_ear * ef = ore_ear_open_kernels(mf, 2, "generic");
        CHECK(ore_ear_run(ef, clip, 9600) == ORE_OK, "ear mode %d: run fused", mode);
        float * ref_proj = (float *) malloc(n_proj * sizeof(float));
        memcpy(ref_proj, ef->proj, n_proj * sizeof(float));

        const ore_status lst = (mode == 0)
                                   ? ore_ear_model_load_addon(m, p_orlora, &err)
                                   : ore_ear_model_load_addon_memory(m, ad_b, ad_sz, &err);
        CHECK(lst == ORE_OK && ore_ear_model_has_addon(m) == 1, "ear mode %d: load addon: %s", mode, err ? err : "?");

        double diff_off = 0.0;
        max_rel_err(ref_proj, proj_off, n_proj, &diff_off);
        CHECK(diff_off > 1e-3, "ear mode %d: addon had negligible effect", mode);

        for (int ti = 0; ti < K_TABLES; ++ti) {
            ore_ear * e = ore_ear_open_kernels(m, 3, k_tables[ti]);
            if (!e) continue;
            CHECK(ore_ear_addon_enabled(e) == 0, "ear: default off");
            CHECK(ore_ear_run(e, clip, 9600) == ORE_OK, "ear %s off", k_tables[ti]);
            if (strcmp(k_tables[ti], "sse") != 0) {
                CHECK(memcmp(e->proj, proj_off, n_proj * sizeof(float)) == 0,
                      "ear mode %d %s: OFF not bit-for-bit identical", mode, k_tables[ti]);
            }
            ore_ear_set_addon(e, 1);
            CHECK(ore_ear_run(e, clip, 9600) == ORE_OK, "ear %s on", k_tables[ti]);
            double       mabs = 0.0;
            const double erel = max_rel_err(e->proj, ref_proj, n_proj, &mabs);
            CHECK(erel < 1e-4 && mabs < 1e-4, "ear mode %d %s on: rel=%.3g abs=%.3g", mode, k_tables[ti], erel, mabs);
            ore_ear_set_addon(e, 0);
            CHECK(ore_ear_run(e, clip, 9600) == ORE_OK, "ear %s off2", k_tables[ti]);
            if (strcmp(k_tables[ti], "sse") != 0) {
                CHECK(memcmp(e->proj, proj_off, n_proj * sizeof(float)) == 0,
                      "ear mode %d %s: ON->OFF not bit-for-bit identical", mode, k_tables[ti]);
            }
            ore_ear_close(e);
        }

#if ORE_EAR_METAL
        {
            ore_ear * eg = ore_ear_open(m, 2);
            if (eg && ore_ear_uses_gpu(eg)) {
                ore_ear_set_addon(eg, 0);
                CHECK(ore_ear_run(eg, clip, 9600) == ORE_OK, "ear metal off");
                float * goff = (float *) malloc(n_proj * sizeof(float));
                memcpy(goff, eg->proj, n_proj * sizeof(float));
                ore_ear_set_addon(eg, 1);
                CHECK(ore_ear_run(eg, clip, 9600) == ORE_OK, "ear metal on");
                double       mabs = 0.0;
                const double grel = max_rel_err(eg->proj, ref_proj, n_proj, &mabs);
                CHECK(grel < 0.02, "ear mode %d metal on: rel=%.4g", mode, grel);
                ore_ear_set_addon(eg, 0);
                CHECK(ore_ear_run(eg, clip, 9600) == ORE_OK, "ear metal off2");
                CHECK(memcmp(eg->proj, goff, n_proj * sizeof(float)) == 0,
                      "ear mode %d metal ON->OFF not bit-for-bit identical", mode);
                free(goff);
            }
            ore_ear_close(eg);
        }
#endif

        // Sidecar stem discovery (`<stem>.orlora`) + wrong-arch refusal (Scribe arch on Ear).
        if (mode == 1) {
            CHECK(write_file_bytes(p_side, ad_b, ad_sz), "ear: write stem sidecar");
            ore_ear_model * ms = ore_ear_model_open(p_base, &err);
            CHECK(ms != NULL && ore_ear_model_has_addon(ms) == 1, "ear: stem sidecar not discovered");
            ore_ear_model_close(ms);
            remove(p_side);

            size_t    wa_sz = 0;
            uint8_t * wa    = build_orlora(ORE_ADDON_ARCH_SCRIBE, base_sha, specs, 1, 1, &wa_sz);
            err = NULL;
            CHECK(ore_ear_model_load_addon_memory(m, wa, wa_sz, &err) == ORE_ERR_INVALID && err && *err,
                  "ear: wrong arch not refused");
            free(wa);
        }

        ore_ear_close(ef);
        ore_ear_model_close(mf);
        free(ref_proj);
        free(ad_b);
        lora_spec_free(specs, ns);
    }

    // Quantized Q8_0 Ear + 1,000 ON/OFF switches.
    {
        e_net * wq = make_ear_net(ORE_T_Q8_0);
        bbuf    fq = serialize_ear(wq);
        CHECK(write_file_bytes(p_q80, fq.p, fq.n), "ear q80: write");
        free(fq.p);
        ore_ear_model * mq = ore_ear_model_open(p_q80, &err);
        CHECK(mq != NULL, "ear q80: open");
        if (mq) {
            uint8_t qsha[32];
            ore_ear_model_base_hash(mq, qsha);
            lora_spec sp[2];
            lora_spec_fill(&sp[0], ORE_ADDON_SEC_ENC, 0, ORE_ADDON_ENC_FF1_UP, 16, 64, 256, 0.05f, 0.1f);
            lora_spec_fill(&sp[1], ORE_ADDON_SEC_ENC, 2, ORE_ADDON_ENC_ATT_QK, 16, 128, 256, 0.05f, 0.1f);
            size_t    qsz = 0;
            uint8_t * qb  = build_orlora(ORE_ADDON_ARCH_EAR, qsha, sp, 2, 1, &qsz);
            CHECK(ore_ear_model_load_addon_memory(mq, qb, qsz, &err) == ORE_OK, "ear q80: load");
            ore_ear * eq = ore_ear_open_kernels(mq, 2, "generic");
            CHECK(ore_ear_run(eq, clip, 3200) == ORE_OK, "ear q80 warm off");
            ore_ear_set_addon(eq, 1);
            CHECK(ore_ear_run(eq, clip, 3200) == ORE_OK, "ear q80 warm on");
            const size_t rss0 = current_rss_bytes();
            for (int i = 0; i < 1000; ++i) {
                ore_ear_set_addon(eq, i & 1);
                if ((i % 25) == 0) CHECK(ore_ear_run(eq, clip, 3200) == ORE_OK, "ear stress %d", i);
            }
            const size_t rss1 = current_rss_bytes();
            if (rss0 > 0 && rss1 > rss0) {
                CHECK(rss1 - rss0 < 8u * 1024u * 1024u, "ear 1000 switches grew RSS by %zu", rss1 - rss0);
            }
            ore_ear_close(eq);
            free(qb);
            lora_spec_free(sp, 2);
            ore_ear_model_close(mq);
        }
        free_ear_net(wq);
    }

    free(proj_off);
    free(clip);
    ore_ear_model_close(m);
    free_ear_net(w);
    remove(p_base);
    remove(p_fused);
    remove(p_q80);
    remove(p_orlora);
}

// ---- 4. Synthetic Voice 5.1 (`parakeet`) builder & tests -------------------

typedef struct {
    char      name[96];
    uint32_t  type;
    uint32_t  n_dims;
    uint64_t  dims[4];
    uint8_t * data;
    size_t    bytes;
} v_tensor;

typedef struct {
    v_tensor t[256];
    int      n;
} v_net;

static v_tensor * v_find(v_net * w, const char * name) {
    for (int i = 0; i < w->n; ++i) {
        if (strcmp(w->t[i].name, name) == 0) return &w->t[i];
    }
    return NULL;
}

static void v_add_f32(v_net * w, const char * name, uint32_t nd, uint64_t d0, uint64_t d1, uint64_t d2, uint64_t d3,
                      const float * vals) {
    v_tensor * t = &w->t[w->n++];
    memset(t, 0, sizeof(*t));
    snprintf(t->name, sizeof(t->name), "%s", name);
    t->type    = ORE_T_F32;
    t->n_dims  = nd;
    t->dims[0] = d0; t->dims[1] = d1; t->dims[2] = d2; t->dims[3] = d3;
    uint64_t n = 1;
    for (uint32_t i = 0; i < nd; ++i) n *= t->dims[i];
    t->bytes = (size_t) n * sizeof(float);
    t->data  = (uint8_t *) calloc(1, t->bytes);
    if (vals) memcpy(t->data, vals, t->bytes);
}

static v_net * make_voice_net(void) {
    enum { NL = 4, D = 64, NH = 2, DFF = 128, KK = 3, NMEL = 16, SC = 32, PH = 16, JH = 16, PV = 4, ND = 2 };
    v_net * w = (v_net *) calloc(1, sizeof(*w));
    float   ones_d[D], ones_sc[SC];
    for (int i = 0; i < D; ++i) ones_d[i] = 1.0f;
    for (int i = 0; i < SC; ++i) ones_sc[i] = 1.0f;
    float c0w[9 * SC], c3w[SC * SC], pre_w[(SC * (NMEL / 8)) * D], pre_b[D];
    for (int i = 0; i < 9 * SC; ++i) c0w[i] = 0.04f * sinf((float) (i + 1) * 0.31f);
    for (int i = 0; i < SC * SC; ++i) c3w[i] = (i % (SC + 1) == 0) ? 0.35f : 0.015f * cosf((float) (i + 1) * 0.17f);
    for (int i = 0; i < SC * (NMEL / 8) * D; ++i) pre_w[i] = 0.08f * sinf((float) (i + 1) * 0.13f);
    for (int i = 0; i < D; ++i) pre_b[i] = 0.03f * (float) ((i % 7) - 3);

    v_add_f32(w, "enc.pre_encode.conv.0.weight", 4, 3, 3, 1, SC, c0w);
    v_add_f32(w, "enc.pre_encode.conv.0.bias", 1, SC, 0, 0, 0, ones_sc);
    v_add_f32(w, "enc.pre_encode.conv.2.weight", 4, 3, 3, 1, SC, c0w);
    v_add_f32(w, "enc.pre_encode.conv.2.bias", 1, SC, 0, 0, 0, ones_sc);
    v_add_f32(w, "enc.pre_encode.conv.3.weight", 4, 1, 1, SC, SC, c3w);
    v_add_f32(w, "enc.pre_encode.conv.3.bias", 1, SC, 0, 0, 0, NULL);
    v_add_f32(w, "enc.pre_encode.conv.5.weight", 4, 3, 3, 1, SC, c0w);
    v_add_f32(w, "enc.pre_encode.conv.5.bias", 1, SC, 0, 0, 0, ones_sc);
    v_add_f32(w, "enc.pre_encode.conv.6.weight", 4, 1, 1, SC, SC, c3w);
    v_add_f32(w, "enc.pre_encode.conv.6.bias", 1, SC, 0, 0, 0, NULL);
    v_add_f32(w, "enc.pre_encode.out.weight", 2, SC * (NMEL / 8), D, 0, 0, pre_w);
    v_add_f32(w, "enc.pre_encode.out.bias", 1, D, 0, 0, 0, pre_b);

    float w_dff[D * DFF], w_d[D * D], w_2d[D * 2 * D], dw[KK * D];
    for (int i = 0; i < D * DFF; ++i) w_dff[i] = 0.03f * sinf((float) (i + 1) * 0.19f);
    for (int i = 0; i < D * D; ++i) w_d[i] = 0.04f * cosf((float) (i + 1) * 0.23f);
    for (int i = 0; i < D * 2 * D; ++i) w_2d[i] = 0.025f * sinf((float) (i + 1) * 0.29f);
    for (int i = 0; i < KK * D; ++i) dw[i] = 0.15f * cosf((float) (i + 1) * 0.41f);

    for (int l = 0; l < NL; ++l) {
        char n[96];
#define BN(s) (snprintf(n, sizeof(n), "enc.blocks.%d." s, l), n)
        v_add_f32(w, BN("norm_ff1.weight"), 1, D, 0, 0, 0, ones_d);
        v_add_f32(w, BN("norm_ff1.bias"), 1, D, 0, 0, 0, NULL);
        v_add_f32(w, BN("ff1.linear1.weight"), 2, D, DFF, 0, 0, w_dff);
        v_add_f32(w, BN("ff1.linear2.weight"), 2, DFF, D, 0, 0, w_dff);
        v_add_f32(w, BN("norm_attn.weight"), 1, D, 0, 0, 0, ones_d);
        v_add_f32(w, BN("norm_attn.bias"), 1, D, 0, 0, 0, NULL);
        v_add_f32(w, BN("attn.linear_q.weight"), 2, D, D, 0, 0, w_d);
        v_add_f32(w, BN("attn.linear_k.weight"), 2, D, D, 0, 0, w_d);
        v_add_f32(w, BN("attn.linear_v.weight"), 2, D, D, 0, 0, w_d);
        v_add_f32(w, BN("attn.linear_out.weight"), 2, D, D, 0, 0, w_d);
        v_add_f32(w, BN("attn.linear_pos.weight"), 2, D, D, 0, 0, w_d);
        v_add_f32(w, BN("attn.pos_bias_u"), 2, D / NH, NH, 0, 0, NULL);
        v_add_f32(w, BN("attn.pos_bias_v"), 2, D / NH, NH, 0, 0, NULL);
        v_add_f32(w, BN("norm_conv.weight"), 1, D, 0, 0, 0, ones_d);
        v_add_f32(w, BN("norm_conv.bias"), 1, D, 0, 0, 0, NULL);
        v_add_f32(w, BN("conv.pointwise1.weight"), 3, 1, D, 2 * D, 0, w_2d);
        v_add_f32(w, BN("conv.pointwise2.weight"), 3, 1, D, D, 0, w_d);
        v_add_f32(w, BN("conv.depthwise.weight"), 3, KK, 1, D, 0, dw);
        v_add_f32(w, BN("conv.bn.weight"), 1, D, 0, 0, 0, ones_d);
        v_add_f32(w, BN("conv.bn.bias"), 1, D, 0, 0, 0, NULL);
        v_add_f32(w, BN("conv.bn.running_mean"), 1, D, 0, 0, 0, NULL);
        v_add_f32(w, BN("conv.bn.running_var"), 1, D, 0, 0, 0, ones_d);
        v_add_f32(w, BN("norm_ff2.weight"), 1, D, 0, 0, 0, ones_d);
        v_add_f32(w, BN("norm_ff2.bias"), 1, D, 0, 0, 0, NULL);
        v_add_f32(w, BN("ff2.linear1.weight"), 2, D, DFF, 0, 0, w_dff);
        v_add_f32(w, BN("ff2.linear2.weight"), 2, DFF, D, 0, 0, w_dff);
        v_add_f32(w, BN("norm_out.weight"), 1, D, 0, 0, 0, ones_d);
        v_add_f32(w, BN("norm_out.bias"), 1, D, 0, 0, 0, NULL);
#undef BN
    }
    float enc_w[D * JH], out_w[JH * (PV + ND)], out_b[PV + ND];
    for (int i = 0; i < D * JH; ++i) enc_w[i] = 0.25f * sinf((float) (i + 1) * 0.27f);
    for (int i = 0; i < JH * (PV + ND); ++i) out_w[i] = 0.30f * cosf((float) (i + 1) * 0.19f);
    out_b[0] = 0.4f; out_b[1] = 0.35f; out_b[2] = 0.3f; out_b[3] = 0.2f;
    out_b[4] = 0.0f; out_b[5] = 2.0f;
    v_add_f32(w, "pred.embed.weight", 2, PH, PV, 0, 0, NULL);
    v_add_f32(w, "pred.lstm.0.Wx", 2, PH, 4 * PH, 0, 0, NULL);
    v_add_f32(w, "pred.lstm.0.Wh", 2, PH, 4 * PH, 0, 0, NULL);
    v_add_f32(w, "pred.lstm.0.bias", 1, 4 * PH, 0, 0, 0, NULL);
    v_add_f32(w, "joint.enc.weight", 2, D, JH, 0, 0, enc_w);
    v_add_f32(w, "joint.enc.bias", 1, JH, 0, 0, 0, NULL);
    v_add_f32(w, "joint.pred.weight", 2, PH, JH, 0, 0, NULL);
    v_add_f32(w, "joint.pred.bias", 1, JH, 0, 0, 0, NULL);
    v_add_f32(w, "joint.out.weight", 2, JH, PV + ND, 0, 0, out_w);
    v_add_f32(w, "joint.out.bias", 1, PV + ND, 0, 0, 0, out_b);
    return w;
}

static v_net * clone_voice_net(const v_net * src) {
    v_net * dst = (v_net *) malloc(sizeof(*dst));
    *dst        = *src;
    for (int i = 0; i < src->n; ++i) {
        dst->t[i].data = (uint8_t *) malloc(src->t[i].bytes);
        memcpy(dst->t[i].data, src->t[i].data, src->t[i].bytes);
    }
    return dst;
}

static void free_voice_net(v_net * w) {
    for (int i = 0; i < w->n; ++i) free(w->t[i].data);
    free(w);
}

static bbuf serialize_voice(const v_net * w) {
    enum { NL = 4, D = 64, NH = 2, DFF = 128, KK = 3, NMEL = 16, SC = 32, PH = 16, JH = 16, PV = 4, ND = 2 };
    bbuf     kv   = { NULL, 0, 0 };
    uint64_t n_kv = 0;
#define VK_S(k, v) do { bb_str(&kv, (k)); bb_u32(&kv, 8); bb_str(&kv, (v)); ++n_kv; } while (0)
#define VK_U(k, v) do { bb_str(&kv, (k)); bb_u32(&kv, 4); bb_u32(&kv, (uint32_t) (v)); ++n_kv; } while (0)
#define VK_I(k, v) do { bb_str(&kv, (k)); bb_u32(&kv, 5); bb_i32(&kv, (int32_t) (v)); ++n_kv; } while (0)
#define VK_F(k, v) do { bb_str(&kv, (k)); bb_u32(&kv, 6); bb_f32(&kv, (float) (v)); ++n_kv; } while (0)
#define VK_B(k, v) do { bb_str(&kv, (k)); bb_u32(&kv, 7); bb_u8(&kv, (v) ? 1u : 0u); ++n_kv; } while (0)
    VK_S("general.architecture", "parakeet");
    VK_S("stt.parakeet.head_kind", "tdt");
    VK_S("stt.parakeet.encoder.att_context_style", "regular");
    VK_S("stt.parakeet.encoder.conv_norm_type", "batch_norm");
    VK_S("stt.parakeet.joint.activation", "relu");
    VK_S("stt.frontend.type", "mel");
    VK_S("stt.frontend.window", "hann");
    VK_S("stt.frontend.normalize", "per_feature");
    VK_U("stt.parakeet.encoder.n_layers", NL);
    VK_U("stt.parakeet.encoder.d_model", D);
    VK_U("stt.parakeet.encoder.n_heads", NH);
    VK_U("stt.parakeet.encoder.d_ff", DFF);
    VK_U("stt.parakeet.encoder.conv_kernel", KK);
    VK_U("stt.parakeet.encoder.subsampling_factor", 8);
    VK_U("stt.parakeet.encoder.subsampling_channels", SC);
    VK_B("stt.parakeet.encoder.use_bias", 0);
    VK_B("stt.parakeet.encoder.xscaling", 0);
    VK_I("stt.parakeet.encoder.att_context_left", -1);
    VK_I("stt.parakeet.encoder.att_context_right", -1);
    VK_U("stt.parakeet.predictor.hidden", PH);
    VK_U("stt.parakeet.predictor.n_layers", 1);
    VK_U("stt.parakeet.predictor.vocab", PV);
    VK_U("stt.parakeet.joint.hidden", JH);
    VK_U("stt.parakeet.joint.num_extra_outputs", ND);
    VK_U("tokenizer.ggml.blank_token_id", PV - 1);
    VK_U("stt.frontend.num_mels", NMEL);
    VK_U("stt.frontend.sample_rate", 16000);
    VK_U("stt.frontend.n_fft", 512);
    VK_U("stt.frontend.win_length", 400);
    VK_U("stt.frontend.hop_length", 160);
    VK_F("stt.frontend.f_min", 0.0f);
    VK_F("stt.frontend.f_max", 8000.0f);
    VK_F("stt.frontend.pre_emphasis", 0.97f);
    VK_F("stt.frontend.dither", 0.0f);
    bb_str(&kv, "stt.parakeet.tdt.durations");
    bb_u32(&kv, 9); bb_u32(&kv, 4); bb_u64(&kv, ND); bb_u32(&kv, 0); bb_u32(&kv, 1); ++n_kv;
    bb_str(&kv, "tokenizer.ggml.tokens");
    bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, PV);
    bb_str(&kv, "\xe2\x96\x81" "cat"); bb_str(&kv, "\xe2\x96\x81" "dog");
    bb_str(&kv, "\xe2\x96\x81" "sun"); bb_str(&kv, "<blk>"); ++n_kv;
#undef VK_S
#undef VK_U
#undef VK_I
#undef VK_F
#undef VK_B
    bbuf out = { NULL, 0, 0 };
    bb_put(&out, "GGUF", 4);
    bb_u32(&out, 3);
    bb_u64(&out, (uint64_t) w->n);
    bb_u64(&out, n_kv);
    bb_put(&out, kv.p, kv.n);
    free(kv.p);
    uint64_t off = 0;
    for (int i = 0; i < w->n; ++i) {
        const v_tensor * t = &w->t[i];
        bb_str(&out, t->name);
        bb_u32(&out, t->n_dims);
        for (uint32_t d = 0; d < t->n_dims; ++d) bb_u64(&out, t->dims[d]);
        bb_u32(&out, t->type);
        bb_u64(&out, off);
        off = (off + t->bytes + 31u) & ~(uint64_t) 31u;
    }
    while (out.n & 31u) bb_u8(&out, 0);
    for (int i = 0; i < w->n; ++i) {
        bb_put(&out, w->t[i].data, w->t[i].bytes);
        while (out.n & 31u) bb_u8(&out, 0);
    }
    return out;
}

static void test_voice_addon(const char * prefix) {
    char p_base[512], p_fused[512], p_orlora[512];
    snprintf(p_base, sizeof(p_base), "%s_voice_f32.gguf", prefix);
    snprintf(p_fused, sizeof(p_fused), "%s_voice_fused.gguf", prefix);
    snprintf(p_orlora, sizeof(p_orlora), "%s_voice.orlora", prefix);

    v_net * w  = make_voice_net();
    bbuf    fb = serialize_voice(w);
    CHECK(write_file_bytes(p_base, fb.p, fb.n), "voice: write base");
    free(fb.p);

    const char * err = NULL;
    ore_model *  m   = ore_model_open(p_base, &err);
    CHECK(m != NULL, "voice: open base: %s", err ? err : "?");
    if (!m) exit(1);

    uint8_t base_sha[32];
    CHECK(ore_model_base_hash(m, base_sha) == 1, "voice: base hash");

    float *       clip    = make_clip(9600);
    ore_session * s_clean = ore_session_open_kernels(m, 2, "generic");
    const float * enc_p   = NULL;
    int           T_enc   = 0;
    CHECK(ore_encode(s_clean, clip, 9600, &enc_p, &T_enc) == 1 && T_enc > 0, "voice: clean encode");
    const size_t n_enc   = (size_t) T_enc * (size_t) m->d_model;
    float *      enc_off = (float *) malloc(n_enc * sizeof(float));
    memcpy(enc_off, enc_p, n_enc * sizeof(float));
    ore_session_close(s_clean);

    static const int          v_slots[10] = {
        ORE_ADDON_ENC_FF1_UP, ORE_ADDON_ENC_FF1_DOWN,
        ORE_ADDON_ENC_ATT_Q, ORE_ADDON_ENC_ATT_K, ORE_ADDON_ENC_ATT_V, ORE_ADDON_ENC_ATT_OUT,
        ORE_ADDON_ENC_CONV_IN, ORE_ADDON_ENC_CONV_OUT,
        ORE_ADDON_ENC_FF2_UP, ORE_ADDON_ENC_FF2_DOWN,
    };
    static const char * const v_parts[10] = {
        "ff1.linear1.weight", "ff1.linear2.weight",
        "attn.linear_q.weight", "attn.linear_k.weight", "attn.linear_v.weight", "attn.linear_out.weight",
        "conv.pointwise1.weight", "conv.pointwise2.weight",
        "ff2.linear1.weight", "ff2.linear2.weight",
    };
    const uint16_t ranks[] = { 2, 4, 8, 16, 24, 32, 64 };

    for (int mode = 0; mode < 2; ++mode) {
        lora_spec specs[64];
        int       ns = 0;
        v_net *   wf = clone_voice_net(w);
        for (int l = 0; l < 4; ++l) {
            if (mode == 0 && (l == 0 || l == 2)) continue;
            for (int si = 0; si < 10; ++si) {
                if (mode == 0 && (si == 1 || si == 4 || si == 7)) continue;
                char       tname[96];
                snprintf(tname, sizeof(tname), "enc.blocks.%d.%s", l, v_parts[si]);
                v_tensor *     t = v_find(wf, tname);
                const uint32_t in_d  = (uint32_t) (t->n_dims == 3 ? t->dims[1] : t->dims[0]);
                const uint32_t out_d = (uint32_t) (t->n_dims == 3 ? t->dims[2] : t->dims[1]);
                const uint16_t r = ranks[ns % 7];
                lora_spec_fill(&specs[ns], ORE_ADDON_SEC_ENC, (uint16_t) l, (uint16_t) v_slots[si], r,
                               in_d, out_d, 0.4f / (float) r, 0.08f);
                fuse_lora_into_f32((float *) t->data, &specs[ns]);
                ++ns;
            }
        }
        bbuf ff = serialize_voice(wf);
        CHECK(write_file_bytes(p_fused, ff.p, ff.n), "voice mode %d: write fused", mode);
        free(ff.p);
        free_voice_net(wf);

        size_t    ad_sz = 0;
        uint8_t * ad_b  = build_orlora(ORE_ADDON_ARCH_VOICE, base_sha, specs, ns, 1, &ad_sz);
        CHECK(write_file_bytes(p_orlora, ad_b, ad_sz), "voice mode %d: write orlora", mode);
        if (mode == 0) {
            // Regression: flags=0 with a_off > data_bytes must not underflow and read out of bounds.
            uint8_t * oob = (uint8_t *) malloc(ad_sz);
            if (oob) {
                memcpy(oob, ad_b, ad_sz);
                uint32_t zero32 = 0u;
                uint64_t bad_a  = (uint64_t) ad_sz + 1048576ull;
                bad_a           = (bad_a + 63ull) & ~63ull;
                uint64_t bad_b  = bad_a + 65536ull;
                memcpy(oob + 12, &zero32, 4);  // flags = 0 (CRC off)
                memcpy(oob + 32, &zero32, 4);  // data_crc32 = 0
                memcpy(oob + 36, &zero32, 4);  // header_crc32 = 0
                memcpy(oob + 96 + 24, &bad_a, 8);
                memcpy(oob + 96 + 32, &bad_b, 8);
                CHECK(ore_model_load_addon_memory(m, oob, ad_sz, &err) == ORE_ERR_INVALID,
                      "voice: oob a_off > data_bytes must be rejected");
                free(oob);
            }
        }

        ore_model *   mf = ore_model_open(p_fused, &err);
        ore_session * sf = ore_session_open_kernels(mf, 2, "generic");
        const float * fp = NULL;
        int           Tf = 0;
        CHECK(ore_encode(sf, clip, 9600, &fp, &Tf) == 1 && Tf == T_enc, "voice mode %d: encode fused", mode);
        float * ref_enc = (float *) malloc(n_enc * sizeof(float));
        memcpy(ref_enc, fp, n_enc * sizeof(float));

        const ore_status lst = (mode == 0)
                                   ? ore_model_load_addon(m, p_orlora, &err)
                                   : ore_model_load_addon_memory(m, ad_b, ad_sz, &err);
        CHECK(lst == ORE_OK && ore_model_has_addon(m) == 1, "voice mode %d: load addon: %s", mode, err ? err : "?");

        double diff_off = 0.0;
        max_rel_err(ref_enc, enc_off, n_enc, &diff_off);
        CHECK(diff_off > 1e-3, "voice mode %d: addon had negligible effect", mode);

        for (int ti = 0; ti < K_TABLES; ++ti) {
            ore_session * s = ore_session_open_kernels(m, 3, k_tables[ti]);
            if (!s) continue;
            const float * ep = NULL;
            int           Te = 0;
            CHECK(ore_session_addon_enabled(s) == 0, "voice: default off");
            CHECK(ore_encode(s, clip, 9600, &ep, &Te) == 1 && Te == T_enc, "voice %s off", k_tables[ti]);
            if (strcmp(k_tables[ti], "sse") != 0) {
                CHECK(memcmp(ep, enc_off, n_enc * sizeof(float)) == 0,
                      "voice mode %d %s: OFF not bit-for-bit identical", mode, k_tables[ti]);
            }
            ore_session_set_addon(s, 1);
            CHECK(ore_encode(s, clip, 9600, &ep, &Te) == 1 && Te == T_enc, "voice %s on", k_tables[ti]);
            double       mabs = 0.0;
            const double erel = max_rel_err(ep, ref_enc, n_enc, &mabs);
            CHECK(erel < 1e-4 && mabs < 1e-4, "voice mode %d %s on: rel=%.3g abs=%.3g", mode, k_tables[ti], erel, mabs);
            ore_session_set_addon(s, 0);
            CHECK(ore_encode(s, clip, 9600, &ep, &Te) == 1 && Te == T_enc, "voice %s off2", k_tables[ti]);
            if (strcmp(k_tables[ti], "sse") != 0) {
                CHECK(memcmp(ep, enc_off, n_enc * sizeof(float)) == 0,
                      "voice mode %d %s: ON->OFF not bit-for-bit identical", mode, k_tables[ti]);
            }
            ore_session_close(s);
        }

#if ORE_HAS_METAL
        {
            ore_session * sg = ore_session_open(m, 2);
            if (sg && sg->metal != NULL && ore_session_gpu_allowed(sg)) {
                const float * ep = NULL;
                int           Te = 0;
                ore_session_set_addon(sg, 0);
                CHECK(ore_encode(sg, clip, 9600, &ep, &Te) == 1 && Te == T_enc, "voice metal off");
                float * goff = (float *) malloc(n_enc * sizeof(float));
                memcpy(goff, ep, n_enc * sizeof(float));
                ore_session_set_addon(sg, 1);
                CHECK(ore_encode(sg, clip, 9600, &ep, &Te) == 1 && Te == T_enc, "voice metal on");
                double       mabs = 0.0;
                const double grel = max_rel_err(ep, ref_enc, n_enc, &mabs);
                CHECK(grel < 0.02, "voice mode %d metal on: rel=%.4g", mode, grel);
                ore_session_set_addon(sg, 0);
                CHECK(ore_encode(sg, clip, 9600, &ep, &Te) == 1 && Te == T_enc, "voice metal off2");
                CHECK(memcmp(ep, goff, n_enc * sizeof(float)) == 0,
                      "voice mode %d metal ON->OFF not bit-for-bit identical", mode);
                free(goff);
            }
            ore_session_close(sg);
        }
#endif

        if (mode == 1) {
            // 1,000 ON/OFF switches without memory growth.
            ore_session * ss = ore_session_open_kernels(m, 1, "generic");
            const float * ep = NULL;
            int           Te = 0;
            ore_session_set_addon(ss, 1);
            CHECK(ore_encode(ss, clip, 3200, &ep, &Te) == 1, "voice stress warm on");
            ore_session_set_addon(ss, 0);
            CHECK(ore_encode(ss, clip, 3200, &ep, &Te) == 1, "voice stress warm off");
            const size_t rss0 = current_rss_bytes();
            for (int i = 0; i < 1000; ++i) {
                ore_session_set_addon(ss, i & 1);
                if ((i % 25) == 0) CHECK(ore_encode(ss, clip, 3200, &ep, &Te) == 1, "voice stress %d", i);
            }
            const size_t rss1 = current_rss_bytes();
            if (rss0 > 0 && rss1 > rss0) {
                CHECK(rss1 - rss0 < 8u * 1024u * 1024u, "voice 1000 switches grew RSS by %zu", rss1 - rss0);
            }
            ore_session_close(ss);
        }

        ore_session_close(sf);
        ore_model_close(mf);
        free(ref_enc);
        free(ad_b);
        lora_spec_free(specs, ns);
    }

    free(enc_off);
    free(clip);
    ore_model_close(m);
    free_voice_net(w);
    remove(p_base);
    remove(p_fused);
    remove(p_orlora);
}

int main(int argc, char ** argv) {
    const char * prefix = (argc > 1) ? argv[1] : "/tmp/ore_addon_test";
    test_direct_kernels();
    test_scribe_addon(prefix);
    test_ear_addon(prefix);
    test_voice_addon(prefix);
    if (g_fails == 0) {
        printf("ok (%d checks)\n", g_checks);
        return 0;
    }
    printf("FAILED: %d of %d checks\n", g_fails, g_checks);
    return 1;
}
