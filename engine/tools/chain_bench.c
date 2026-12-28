// chain_bench.c - Synthetic four-network dictation chain benchmark (CPU & Metal).
//
// Generates made-up weight files of realistic shapes in a temporary directory,
// runs all four dictation networks on made-up 16 kHz sound and made-up 25 fps
// mouth frames, prints milliseconds and private memory (MB) per network, and
// deletes all temporary files before exiting.
//
//   chain-bench [--cpu] [--threads N] [--dir TMPDIR] [--fail-after-print]
//   chain-bench --lips [LIPS.gguf] [--cpu] [--threads N] [--dir TMPDIR]
//
// --lips times only the lip reader, with made-up weights in its true size or a real file: what a
// person waits for after a take of 3 to 12 s.
#if defined(_MSC_VER) && !defined(_CRT_SECURE_NO_WARNINGS)
#define _CRT_SECURE_NO_WARNINGS
#endif

#include "ore.h"
#include "ore_cleaner.h"
#include "ore_ear.h"
#include "ore_eyes.h"
#include "ore_hints.h"
#include "ore_lips.h"
#include "ore_mine.h"
#include "ore_scribe.h"
#include "ore_sync.h"
#include "ore_sync_offset.h"
#include "ore_team.h"
#include "../src/ore_base.h"

extern ore_session * ore_session_open_kernels(const ore_model * model, int threads, const char * kernels);
extern int           ore_cpu_bench_hints_only(ore_session * s, int T, int mode_override);

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#if defined(__APPLE__)
#include <mach/mach.h>
#include <unistd.h>
#elif !defined(_WIN32)
#include <unistd.h>
#endif

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

// ---- timers & process memory ------------------------------------------------

static double bench_now_ms(void) {
#if !defined(_WIN32)
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double) ts.tv_sec * 1e3 + (double) ts.tv_nsec * 1e-6;
#else
    return (double) clock() * 1000.0 / (double) CLOCKS_PER_SEC;
#endif
}

static double bench_private_mb(void) {
#if defined(__APPLE__)
    task_vm_info_data_t    info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t) &info, &count) != KERN_SUCCESS) return 0.0;
    return (double) info.phys_footprint / (1024.0 * 1024.0);
#elif defined(__linux__)
    FILE * f = fopen("/proc/self/statm", "r");
    if (!f) return 0.0;
    long total = 0, res = 0, sh = 0;
    const int got = fscanf(f, "%ld %ld %ld", &total, &res, &sh);
    fclose(f);
    return got == 3 ? (double) (res - sh) * (double) sysconf(_SC_PAGESIZE) / (1024.0 * 1024.0) : 0.0;
#else
    return 0.0;
#endif
}

static double bench_rss_mb(void) {
#if defined(__APPLE__)
    return bench_private_mb();
#elif defined(__linux__)
    FILE * f = fopen("/proc/self/status", "r");
    if (!f) return 0.0;
    char line[256];
    double mb = 0.0;
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "VmRSS:", 6) == 0) {
            unsigned long kb = 0;
            if (sscanf(line + 6, "%lu", &kb) == 1) mb = (double) kb / 1024.0;
            break;
        }
    }
    fclose(f);
    return mb;
#else
    return 0.0;
#endif
}

// ---- deterministic RNG & made-up signals ------------------------------------

static uint32_t g_rng = 0x2545f491u;
static uint32_t rng_u32(void) {
    g_rng = g_rng * 1664525u + 1013904223u;
    return g_rng >> 8;
}
static float rng_f(void) {
    float s = 0.0f;
    for (int i = 0; i < 4; ++i) s += (float) rng_u32() * (1.0f / 16777216.0f);
    return (s - 2.0f) * 1.4f;
}

static float * make_sound(int n_samples) {
    float * p = (float *) malloc((size_t) n_samples * sizeof(float));
    if (!p) abort();
    uint32_t saved = g_rng;
    g_rng          = 0x3ade68b1u;
    double ph      = 0.0;
    for (int i = 0; i < n_samples; ++i) {
        ph += 2.0 * M_PI * (190.0 + 130.0 * sin(i / 2100.0)) / 16000.0;
        p[i] = (float) ((0.22 * sin(ph) + 0.09 * sin(3.0 * ph)) * (0.5 + 0.5 * sin(i / 850.0)) + 0.008 * rng_f());
    }
    g_rng = saved;
    return p;
}

// ---- byte buffer & GGUF writer ----------------------------------------------

typedef struct {
    uint8_t * p;
    size_t    n, cap;
} bb;

static void bb_put(bb * b, const void * src, size_t n) {
    if (b->n + n > b->cap) {
        size_t cap = b->cap ? b->cap * 2u : 4096u;
        while (cap < b->n + n) cap *= 2u;
        uint8_t * np = (uint8_t *) realloc(b->p, cap);
        if (!np) abort();
        b->p   = np;
        b->cap = cap;
    }
    if (src) memcpy(b->p + b->n, src, n);
    else memset(b->p + b->n, 0, n);
    b->n += n;
}
static void bb_u8(bb * b, uint8_t v)   { bb_put(b, &v, 1); }
static void bb_u32(bb * b, uint32_t v) { bb_put(b, &v, 4); }
static void bb_i32(bb * b, int32_t v)  { bb_put(b, &v, 4); }
static void bb_u64(bb * b, uint64_t v) { bb_put(b, &v, 8); }
static void bb_f32(bb * b, float v)    { bb_put(b, &v, 4); }
static void bb_str(bb * b, const char * s) {
    const size_t n = strlen(s);
    bb_u64(b, (uint64_t) n);
    bb_put(b, s, n);
}
static void kv_str(bb * b, uint64_t * nkv, const char * k, const char * v) { bb_str(b, k); bb_u32(b, 8); bb_str(b, v); ++(*nkv); }
static void kv_u32(bb * b, uint64_t * nkv, const char * k, uint32_t v)     { bb_str(b, k); bb_u32(b, 4); bb_u32(b, v); ++(*nkv); }
static void kv_i32(bb * b, uint64_t * nkv, const char * k, int32_t v)      { bb_str(b, k); bb_u32(b, 5); bb_i32(b, v); ++(*nkv); }
static void kv_f32(bb * b, uint64_t * nkv, const char * k, float v)        { bb_str(b, k); bb_u32(b, 6); bb_f32(b, v); ++(*nkv); }
static void kv_bool(bb * b, uint64_t * nkv, const char * k, int v)         { bb_str(b, k); bb_u32(b, 7); bb_u8(b, v ? 1u : 0u); ++(*nkv); }

typedef struct {
    char     name[96];
    uint32_t n_dims;
    uint64_t dims[4];
    uint32_t type;
    size_t   bytes;
    double   spread;
    double   level;
    int      special;
} tspec;

typedef struct {
    tspec * t;
    int     n, cap;
} tlist;

static size_t type_bytes(uint32_t type, uint64_t nelem) {
    switch (type) {
        case ORE_T_F32:  return (size_t) nelem * 4u;
        case ORE_T_F16:  return (size_t) nelem * 2u;
        case ORE_T_Q8_0: return (size_t) (nelem / 32u) * 34u;
        case ORE_T_Q4_K: return (size_t) (nelem / 256u) * 144u;
        case ORE_T_Q3_K: return (size_t) (nelem / 256u) * 110u;
        case ORE_T_Q6_K: return (size_t) (nelem / 256u) * 210u;
        default: abort();
    }
}

static void tl_add(tlist * tl, const char * name, uint32_t nd, uint64_t d0, uint64_t d1, uint64_t d2, uint64_t d3,
                   uint32_t type, double spread, double level, int special) {
    if (tl->n == tl->cap) {
        tl->cap = tl->cap ? tl->cap * 2 : 512;
        tl->t   = (tspec *) realloc(tl->t, (size_t) tl->cap * sizeof(tspec));
        if (!tl->t) abort();
    }
    tspec * s = &tl->t[tl->n++];
    memset(s, 0, sizeof(*s));
    snprintf(s->name, sizeof(s->name), "%s", name);
    s->n_dims  = nd;
    s->dims[0] = d0;
    s->dims[1] = d1 ? d1 : 1;
    s->dims[2] = d2 ? d2 : 1;
    s->dims[3] = d3 ? d3 : 1;
    if (type == ORE_T_Q4_K && (d0 % 256u != 0u)) type = ORE_T_Q8_0;
    s->type    = type;
    uint64_t ne = 1;
    for (uint32_t i = 0; i < nd; ++i) ne *= s->dims[i];
    s->bytes   = type_bytes(type, ne);
    s->spread  = spread;
    s->level   = level;
    s->special = special;
}

static void write_tensor_data(FILE * f, const tspec * s, uint32_t seed) {
    enum { CHUNK = 262144 };
    uint8_t * buf = (uint8_t *) malloc(CHUNK);
    if (!buf) abort();
    uint32_t st = seed ^ 0x9e3779b9u;
#define NX() (st = st * 1664525u + 1013904223u)
    if (s->special == 1) {
        float w[320];
        for (int i = 0; i < 320; ++i) w[i] = (float) (0.5 - 0.5 * cos(2.0 * M_PI * i / 320.0));
        fwrite(w, 1, sizeof(w), f);
        free(buf);
        return;
    }
    if (s->special == 2) {
        float * fb = (float *) malloc(161u * 64u * sizeof(float));
        for (int b = 0; b < 64; ++b)
            for (int k = 0; k < 161; ++k) fb[b * 161 + k] = (float) fmax(0.0, 1.0 - fabs(k - 2.5 * b - 1.0) / 2.5);
        fwrite(fb, 1, 161u * 64u * sizeof(float), f);
        free(fb);
        free(buf);
        return;
    }
    if (s->special == 4) {
        const float on[2] = { 0.9f, 1e-3f };
        fwrite(on, 1, 8, f);
        free(buf);
        return;
    }
    if (s->type == ORE_T_F32) {
        size_t total = s->bytes / 4u, pos = 0;
        while (pos < total) {
            size_t  cnt = ORE_MIN(total - pos, (size_t) (CHUNK / 4));
            float * fp  = (float *) buf;
            for (size_t i = 0; i < cnt; ++i) {
                float u = ((float) (NX() >> 8) * (1.0f / 16777216.0f) - 0.5f) * 2.0f;
                fp[i]   = (float) (s->level + s->spread * u);
            }
            if (s->special == 3 && pos + cnt == total) fp[cnt - 1] = 2.5f;
            if (s->special == 5 && pos + cnt >= total - 6u) {
                for (size_t i = 0; i < cnt; ++i) {
                    const size_t idx = pos + i;
                    if (idx == total - 6u) fp[i] = 4.0f;
                    if (idx == total - 4u) fp[i] = 3.0f;
                }
            }
            fwrite(buf, 4, cnt, f);
            pos += cnt;
        }
    } else if (s->type == ORE_T_F16) {
        size_t total = s->bytes / 2u, pos = 0;
        while (pos < total) {
            size_t     cnt = ORE_MIN(total - pos, (size_t) (CHUNK / 2));
            uint16_t * hp  = (uint16_t *) buf;
            for (size_t i = 0; i < cnt; ++i) {
                float u = ((float) (NX() >> 8) * (1.0f / 16777216.0f) - 0.5f) * 2.0f;
                hp[i]   = ore_f32_to_f16((float) (s->level + s->spread * u));
            }
            fwrite(buf, 2, cnt, f);
            pos += cnt;
        }
    } else if (s->type == ORE_T_Q8_0) {
        const uint16_t d = ore_f32_to_f16((float) (s->spread / 42.0));
        size_t         nblk = s->bytes / 34u;
        while (nblk > 0) {
            size_t cnt = ORE_MIN(nblk, (size_t) (CHUNK / 34));
            for (size_t b = 0; b < cnt; ++b) {
                uint8_t * p = buf + b * 34u;
                memcpy(p, &d, 2);
                for (int i = 0; i < 32; ++i) p[2 + i] = (uint8_t) (int8_t) ((int) (NX() % 201u) - 100);
            }
            fwrite(buf, 34, cnt, f);
            nblk -= cnt;
        }
    } else if (s->type == ORE_T_Q4_K) {
        const uint16_t d = ore_f32_to_f16((float) (s->spread / 220.0));
        const uint16_t m = ore_f32_to_f16((float) (s->spread / 30.0));
        size_t         nblk = s->bytes / 144u;
        while (nblk > 0) {
            size_t cnt = ORE_MIN(nblk, (size_t) (CHUNK / 144));
            for (size_t b = 0; b < cnt; ++b) {
                uint8_t * p = buf + b * 144u;
                memcpy(p, &d, 2);
                memcpy(p + 2, &m, 2);
                for (int i = 4; i < 144; ++i) p[i] = (uint8_t) (NX() >> 24);
                for (int i = 4; i < 12; ++i) p[i] = (uint8_t) ((p[i] & 0xc0u) | 48u);
                for (int i = 12; i < 16; ++i) p[i] = 0x33u;
            }
            fwrite(buf, 144, cnt, f);
            nblk -= cnt;
        }
    } else if (s->type == ORE_T_Q3_K) {
        const uint16_t d = ore_f32_to_f16((float) (s->spread / 35.0));
        size_t         nblk = s->bytes / 110u;
        while (nblk > 0) {
            size_t cnt = ORE_MIN(nblk, (size_t) (CHUNK / 110));
            for (size_t b = 0; b < cnt; ++b) {
                uint8_t * p = buf + b * 110u;
                for (int i = 0; i < 108; ++i) p[i] = (uint8_t) (NX() >> 24);
                memcpy(p + 108, &d, 2);
            }
            fwrite(buf, 110, cnt, f);
            nblk -= cnt;
        }
    } else if (s->type == ORE_T_Q6_K) {
        const uint16_t d = ore_f32_to_f16((float) (s->spread / 900.0));
        size_t         nblk = s->bytes / 210u;
        while (nblk > 0) {
            size_t cnt = ORE_MIN(nblk, (size_t) (CHUNK / 210));
            for (size_t b = 0; b < cnt; ++b) {
                uint8_t * p = buf + b * 210u;
                for (int i = 0; i < 208; ++i) p[i] = (uint8_t) (NX() >> 24);
                memcpy(p + 208, &d, 2);
            }
            fwrite(buf, 210, cnt, f);
            nblk -= cnt;
        }
    }
#undef NX
    free(buf);
}

static size_t write_gguf(const char * path, const bb * kv, uint64_t nkv, const tlist * tl, uint32_t align) {
    FILE * f = fopen(path, "wb");
    if (!f) { perror(path); abort(); }
    bb hdr = { 0 };
    bb_put(&hdr, "GGUF", 4);
    bb_u32(&hdr, 3);
    bb_u64(&hdr, (uint64_t) tl->n);
    bb_u64(&hdr, nkv);
    bb_put(&hdr, kv->p, kv->n);
    uint64_t at = 0;
    for (int i = 0; i < tl->n; ++i) {
        const tspec * s = &tl->t[i];
        bb_str(&hdr, s->name);
        bb_u32(&hdr, s->n_dims);
        for (uint32_t d = 0; d < s->n_dims; ++d) bb_u64(&hdr, s->dims[d]);
        bb_u32(&hdr, s->type);
        bb_u64(&hdr, at);
        at += ((uint64_t) s->bytes + align - 1u) / align * align;
    }
    uint8_t zero[64] = { 0 };
    const size_t hpad = (align - hdr.n % align) % align;
    bb_put(&hdr, zero, hpad);
    fwrite(hdr.p, 1, hdr.n, f);
    size_t total = hdr.n;
    free(hdr.p);
    for (int i = 0; i < tl->n; ++i) {
        write_tensor_data(f, &tl->t[i], (uint32_t) (i * 2654435761u + 17u));
        const size_t pad = (align - tl->t[i].bytes % align) % align;
        if (pad) fwrite(zero, 1, pad, f);
        total += tl->t[i].bytes + pad;
    }
    fclose(f);
    return total;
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

// ---- 1. Voice 5.1 (Parakeet TDT + VAD + ORHINT01 INT8) ----------------------

static size_t build_voice_gguf(const char * path, int layers) {
    enum { D = 1024, NH = 8, DFF = 4096, KK = 9, NMEL = 128, SC = 256, PH = 640, JH = 640, PV = 256, ND = 5, VH = 128, VK = 5 };
    tlist tl = { 0 };
    char  n[96];
#define V1(nm, a, ty, sp, lv, spc) tl_add(&tl, nm, 1, a, 1, 1, 1, ty, sp, lv, spc)
#define V2(nm, a, b, ty, sp, lv)   tl_add(&tl, nm, 2, a, b, 1, 1, ty, sp, lv, 0)
#define V3(nm, a, b, c, ty, sp)    tl_add(&tl, nm, 3, a, b, c, 1, ty, sp, 0.0, 0)
#define V4(nm, a, b, c, e, ty, sp) tl_add(&tl, nm, 4, a, b, c, e, ty, sp, 0.0, 0)

    V4("enc.pre_encode.conv.0.weight", 3, 3, 1, SC, ORE_T_F32, 0.2);
    V1("enc.pre_encode.conv.0.bias", SC, ORE_T_F32, 0.05, 0.0, 0);
    V4("enc.pre_encode.conv.2.weight", 3, 3, 1, SC, ORE_T_F32, 0.2);
    V1("enc.pre_encode.conv.2.bias", SC, ORE_T_F32, 0.05, 0.0, 0);
    V4("enc.pre_encode.conv.3.weight", 1, 1, SC, SC, ORE_T_F32, 0.2);
    V1("enc.pre_encode.conv.3.bias", SC, ORE_T_F32, 0.05, 0.0, 0);
    V4("enc.pre_encode.conv.5.weight", 3, 3, 1, SC, ORE_T_F32, 0.2);
    V1("enc.pre_encode.conv.5.bias", SC, ORE_T_F32, 0.05, 0.0, 0);
    V4("enc.pre_encode.conv.6.weight", 1, 1, SC, SC, ORE_T_F32, 0.2);
    V1("enc.pre_encode.conv.6.bias", SC, ORE_T_F32, 0.05, 0.0, 0);
    V2("enc.pre_encode.out.weight", SC * (NMEL / 8), D, ORE_T_F16, 0.1, 0.0);
    V1("enc.pre_encode.out.bias", D, ORE_T_F32, 0.05, 0.0, 0);

    for (int l = 0; l < layers; ++l) {
#define BN(s) (snprintf(n, sizeof(n), "enc.blocks.%d." s, l), n)
        V1(BN("norm_ff1.weight"), D, ORE_T_F32, 0.1, 1.0, 0);
        V1(BN("norm_ff1.bias"), D, ORE_T_F32, 0.05, 0.0, 0);
        V2(BN("ff1.linear1.weight"), D, DFF, ORE_T_Q8_0, 0.03, 0.0);
        V2(BN("ff1.linear2.weight"), DFF, D, ORE_T_Q8_0, 0.015, 0.0);
        V1(BN("norm_attn.weight"), D, ORE_T_F32, 0.1, 1.0, 0);
        V1(BN("norm_attn.bias"), D, ORE_T_F32, 0.05, 0.0, 0);
        V2(BN("attn.linear_q.weight"), D, D, ORE_T_Q8_0, 0.03, 0.0);
        V2(BN("attn.linear_k.weight"), D, D, ORE_T_Q8_0, 0.03, 0.0);
        V2(BN("attn.linear_v.weight"), D, D, ORE_T_Q8_0, 0.03, 0.0);
        V2(BN("attn.linear_out.weight"), D, D, ORE_T_Q8_0, 0.03, 0.0);
        V2(BN("attn.linear_pos.weight"), D, D, ORE_T_Q8_0, 0.03, 0.0);
        V2(BN("attn.pos_bias_u"), D / NH, NH, ORE_T_F32, 0.05, 0.0);
        V2(BN("attn.pos_bias_v"), D / NH, NH, ORE_T_F32, 0.05, 0.0);
        V1(BN("norm_conv.weight"), D, ORE_T_F32, 0.1, 1.0, 0);
        V1(BN("norm_conv.bias"), D, ORE_T_F32, 0.05, 0.0, 0);
        V3(BN("conv.pointwise1.weight"), 1, D, 2 * D, ORE_T_Q8_0, 0.03);
        V3(BN("conv.pointwise2.weight"), 1, D, D, ORE_T_Q8_0, 0.03);
        V3(BN("conv.depthwise.weight"), KK, 1, D, ORE_T_F32, 0.2);
        V1(BN("conv.bn.weight"), D, ORE_T_F32, 0.1, 1.0, 0);
        V1(BN("conv.bn.bias"), D, ORE_T_F32, 0.05, 0.0, 0);
        V1(BN("conv.bn.running_mean"), D, ORE_T_F32, 0.05, 0.0, 0);
        V1(BN("conv.bn.running_var"), D, ORE_T_F32, 0.02, 0.5, 0);
        V1(BN("norm_ff2.weight"), D, ORE_T_F32, 0.1, 1.0, 0);
        V1(BN("norm_ff2.bias"), D, ORE_T_F32, 0.05, 0.0, 0);
        V2(BN("ff2.linear1.weight"), D, DFF, ORE_T_Q8_0, 0.03, 0.0);
        V2(BN("ff2.linear2.weight"), DFF, D, ORE_T_Q8_0, 0.015, 0.0);
        V1(BN("norm_out.weight"), D, ORE_T_F32, 0.1, 1.0, 0);
        V1(BN("norm_out.bias"), D, ORE_T_F32, 0.05, 0.0, 0);
#undef BN
    }
    V2("pred.embed.weight", PH, PV, ORE_T_Q8_0, 0.1, 0.0);
    for (int l = 0; l < 2; ++l) {
        snprintf(n, sizeof(n), "pred.lstm.%d.Wx", l);   V2(n, PH, 4 * PH, ORE_T_Q8_0, 0.05, 0.0);
        snprintf(n, sizeof(n), "pred.lstm.%d.Wh", l);   V2(n, PH, 4 * PH, ORE_T_Q8_0, 0.05, 0.0);
        snprintf(n, sizeof(n), "pred.lstm.%d.bias", l); V1(n, 4 * PH, ORE_T_F32, 0.05, 0.0, 0);
    }
    V2("joint.enc.weight", D, JH, ORE_T_F32, 0.05, 0.0);
    V1("joint.enc.bias", JH, ORE_T_F32, 0.05, 0.0, 0);
    V2("joint.pred.weight", PH, JH, ORE_T_Q8_0, 0.05, 0.0);
    V1("joint.pred.bias", JH, ORE_T_F32, 0.05, 0.0, 0);
    V2("joint.out.weight", JH, PV + ND, ORE_T_Q8_0, 0.05, 0.0);
    V1("joint.out.bias", PV + ND, ORE_T_F32, 0.05, 0.0, 5);
    // VAD head
    V3("vad.proj.weight", 1, D, VH, ORE_T_F32, 0.05);
    V1("vad.proj.bias", VH, ORE_T_F32, 0.02, 0.0, 0);
    V3("vad.ctx.weight", VK, VH, VH, ORE_T_F32, 0.05);
    V1("vad.ctx.bias", VH, ORE_T_F32, 0.02, 0.0, 0);
    V1("vad.out.weight", VH, ORE_T_F32, 0.1, 0.0, 0);
    V1("vad.out.bias", 1, ORE_T_F32, 0.0, 0.2, 0);

    bb kv = { 0 };
    uint64_t nkv = 0;
    kv_str(&kv, &nkv, "general.architecture", "parakeet");
    kv_str(&kv, &nkv, "stt.parakeet.head_kind", "tdt");
    kv_str(&kv, &nkv, "stt.parakeet.encoder.att_context_style", "regular");
    kv_str(&kv, &nkv, "stt.parakeet.encoder.conv_norm_type", "batch_norm");
    kv_str(&kv, &nkv, "stt.parakeet.joint.activation", "relu");
    kv_str(&kv, &nkv, "stt.frontend.type", "mel");
    kv_str(&kv, &nkv, "stt.frontend.window", "hann");
    kv_str(&kv, &nkv, "stt.frontend.normalize", "per_feature");
    kv_u32(&kv, &nkv, "stt.parakeet.encoder.n_layers", (uint32_t) layers);
    kv_u32(&kv, &nkv, "stt.parakeet.encoder.d_model", D);
    kv_u32(&kv, &nkv, "stt.parakeet.encoder.n_heads", NH);
    kv_u32(&kv, &nkv, "stt.parakeet.encoder.d_ff", DFF);
    kv_u32(&kv, &nkv, "stt.parakeet.encoder.conv_kernel", KK);
    kv_u32(&kv, &nkv, "stt.parakeet.encoder.subsampling_factor", 8);
    kv_u32(&kv, &nkv, "stt.parakeet.encoder.subsampling_channels", SC);
    kv_bool(&kv, &nkv, "stt.parakeet.encoder.use_bias", 0);
    kv_bool(&kv, &nkv, "stt.parakeet.encoder.xscaling", 0);
    kv_i32(&kv, &nkv, "stt.parakeet.encoder.att_context_left", -1);
    kv_i32(&kv, &nkv, "stt.parakeet.encoder.att_context_right", -1);
    kv_u32(&kv, &nkv, "stt.parakeet.predictor.hidden", PH);
    kv_u32(&kv, &nkv, "stt.parakeet.predictor.n_layers", 2);
    kv_u32(&kv, &nkv, "stt.parakeet.predictor.vocab", PV);
    kv_u32(&kv, &nkv, "stt.parakeet.joint.hidden", JH);
    kv_u32(&kv, &nkv, "stt.parakeet.joint.num_extra_outputs", ND);
    kv_u32(&kv, &nkv, "tokenizer.ggml.blank_token_id", PV - 1);
    kv_u32(&kv, &nkv, "stt.frontend.num_mels", NMEL);
    kv_u32(&kv, &nkv, "stt.frontend.sample_rate", 16000);
    kv_u32(&kv, &nkv, "stt.frontend.n_fft", 512);
    kv_u32(&kv, &nkv, "stt.frontend.win_length", 400);
    kv_u32(&kv, &nkv, "stt.frontend.hop_length", 160);
    kv_f32(&kv, &nkv, "stt.frontend.f_min", 0.0f);
    kv_f32(&kv, &nkv, "stt.frontend.f_max", 8000.0f);
    kv_f32(&kv, &nkv, "stt.frontend.pre_emphasis", 0.97f);
    kv_f32(&kv, &nkv, "stt.frontend.dither", 0.0f);
    kv_u32(&kv, &nkv, "stt.parakeet.vad.hidden", VH);
    kv_u32(&kv, &nkv, "stt.parakeet.vad.context_kernel", VK);
    kv_str(&kv, &nkv, "stt.parakeet.vad.activation", "silu");
    kv_f32(&kv, &nkv, "stt.parakeet.vad.speech_threshold", 0.35f);
    kv_f32(&kv, &nkv, "stt.parakeet.vad.min_speech_seconds", 0.1f);
    kv_f32(&kv, &nkv, "stt.parakeet.vad.min_gap_seconds", 0.3f);
    kv_f32(&kv, &nkv, "stt.parakeet.segmenter.max_segment_seconds", 28.0f);
    kv_f32(&kv, &nkv, "stt.parakeet.segmenter.min_segment_seconds", 4.0f);
    kv_f32(&kv, &nkv, "stt.parakeet.segmenter.min_pause_seconds", 0.3f);
    kv_f32(&kv, &nkv, "stt.parakeet.segmenter.scan_block_seconds", 29.0f);
    bb_str(&kv, "stt.parakeet.tdt.durations"); bb_u32(&kv, 9); bb_u32(&kv, 4); bb_u64(&kv, ND);
    for (uint32_t i = 0; i < ND; ++i) bb_u32(&kv, i);
    ++nkv;
    bb_str(&kv, "tokenizer.ggml.tokens"); bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, PV);
    for (int i = 0; i < PV; ++i) {
        char s[16];
        if (i == PV - 1) strcpy(s, "<blk>");
        else snprintf(s, sizeof(s), "\xe2\x96\x81w%d", i);
        bb_str(&kv, s);
    }
    ++nkv;

    const size_t sz = write_gguf(path, &kv, nkv, &tl, 32);
    free(kv.p);
    free(tl.t);
    return sz;
#undef V1
#undef V2
#undef V3
#undef V4
}

static uint8_t * build_orhint_i8(int d_model, int hint_dim, int n_layers, size_t * out_sz) {
    const size_t scale_bytes  = align64((size_t) d_model * sizeof(float));
    const size_t w_bytes      = (size_t) d_model * (size_t) hint_dim;
    const size_t layer_stride = align64(scale_bytes + w_bytes);
    const size_t data_start   = align64(32u + (size_t) n_layers * 16u);
    const size_t total        = data_start + (size_t) n_layers * layer_stride;
    uint8_t *    buf          = (uint8_t *) calloc(1, total);
    if (!buf) abort();
    memcpy(buf, "ORHINT01", 8);
    const uint32_t flags = ORE_HINT_FLAG_DATA_CRC32, udm = (uint32_t) d_model, uhd = (uint32_t) hint_dim;
    const uint32_t unl = (uint32_t) n_layers, udt = (uint32_t) ORE_HINT_I8;
    memcpy(buf + 8, &flags, 4);
    memcpy(buf + 12, &udm, 4);
    memcpy(buf + 16, &uhd, 4);
    memcpy(buf + 20, &unl, 4);
    memcpy(buf + 24, &udt, 4);
    for (int k = 0; k < n_layers; ++k) {
        uint8_t *      ent = buf + 32u + (size_t) k * 16u;
        const uint32_t li  = (uint32_t) k;
        const float    sc  = 0.5f;
        const uint64_t off = (uint64_t) k * (uint64_t) layer_stride;
        memcpy(ent, &li, 4);
        memcpy(ent + 4, &sc, 4);
        memcpy(ent + 8, &off, 8);
        uint8_t * dst = buf + data_start + (size_t) off;
        float *   rs  = (float *) dst;
        int8_t *  wq  = (int8_t *) (dst + scale_bytes);
        for (int r = 0; r < d_model; ++r) {
            rs[r] = 0.005f;
            for (int c = 0; c < hint_dim; ++c) wq[(size_t) r * (size_t) hint_dim + (size_t) c] = (int8_t) (((r * 17 + c * 31 + k * 7) % 199) - 99);
        }
    }
    const uint32_t crc = crc32_ieee(buf + data_start, total - data_start);
    memcpy(buf + 28, &crc, 4);
    *out_sz = total;
    return buf;
}

// ---- 2. Helper: Scribe (Cohere v2) & Ear (Zapformer-RNNT) -------------------

static size_t build_scribe_gguf(const char * path, int enc_layers, int dec_layers) {
    enum { CH = 256, W = 1024, NH = 8, HD = 128, WIDE = 4096, TAPS = 9, WW = 1024, WNH = 8, WKV = 4, WHD = 128, WWIDE = 4096, WORDS = 1024 };
    tlist tl = { 0 };
    char  n[128];
#define S1(nm, a, ty, sp, lv)       tl_add(&tl, nm, 1, a, 1, 1, 1, ty, sp, lv, 0)
#define S2(nm, a, b, ty, sp, lv)    tl_add(&tl, nm, 2, a, b, 1, 1, ty, sp, lv, 0)
#define S4(nm, a, b, c, e, ty, sp)  tl_add(&tl, nm, 4, a, b, c, e, ty, sp, 0.0, 0)
#define SL(w, p, a, b, ty, bias) do { \
    snprintf(n, sizeof(n), "%s%s.weight", w, p); S2(n, a, b, ty, 1.0 / sqrt((double)(a)), 0.0); \
    if (bias) { snprintf(n, sizeof(n), "%s%s.bias", w, p); S1(n, b, ORE_T_F32, 0.05, 0.0); } \
} while (0)

    S4("enc.pre_encode.conv.0.weight", 3, 3, 1, CH, ORE_T_F32, 0.3);
    S1("enc.pre_encode.conv.0.bias", CH, ORE_T_F32, 0.05, 0.0);
    for (int i = 0; i < 2; ++i) {
        snprintf(n, sizeof(n), "enc.pre_encode.conv.%d.weight", 2 + 3 * i); S4(n, 3, 3, 1, CH, ORE_T_F32, 0.3);
        snprintf(n, sizeof(n), "enc.pre_encode.conv.%d.bias", 2 + 3 * i);   S1(n, CH, ORE_T_F32, 0.05, 0.0);
        snprintf(n, sizeof(n), "enc.pre_encode.conv.%d.weight", 3 + 3 * i); S4(n, 1, 1, CH, CH, ORE_T_F32, 0.3);
        snprintf(n, sizeof(n), "enc.pre_encode.conv.%d.bias", 3 + 3 * i);   S1(n, CH, ORE_T_F32, 0.05, 0.0);
    }
    SL("enc.pre_encode.out", "", 16 * CH, W, ORE_T_Q3_K, 1);

    for (int i = 0; i < enc_layers; ++i) {
        char b[48], f[64];
        snprintf(b, sizeof(b), "enc.blocks.%d.", i);
        for (int k = 1; k <= 2; ++k) {
            snprintf(n, sizeof(n), "%snorm_ff%d.weight", b, k); S1(n, W, ORE_T_F32, 0.1, 1.0);
            snprintf(f, sizeof(f), "%sff%d.", b, k);
            SL(f, "gate_proj", W, WIDE, ORE_T_Q3_K, 1);
            SL(f, "up_proj", W, WIDE, ORE_T_Q3_K, 1);
            SL(f, "down_proj", WIDE, W, ORE_T_Q3_K, 1);
        }
        snprintf(n, sizeof(n), "%snorm_attn.weight", b);   S1(n, W, ORE_T_F32, 0.1, 1.0);
        SL(b, "attn.linear_q", W, NH * HD, ORE_T_Q3_K, 0);
        SL(b, "attn.linear_k", W, NH * HD, ORE_T_Q3_K, 0);
        SL(b, "attn.linear_v", W, NH * HD, ORE_T_Q3_K, 0);
        SL(b, "attn.linear_out", NH * HD, W, ORE_T_Q4_K, 1);
        snprintf(n, sizeof(n), "%sattn.q_norm.weight", b); S1(n, HD, ORE_T_F32, 0.1, 1.0);
        snprintf(n, sizeof(n), "%sattn.k_norm.weight", b); S1(n, HD, ORE_T_F32, 0.1, 1.0);
        snprintf(n, sizeof(n), "%snorm_conv.weight", b);   S1(n, W, ORE_T_F32, 0.1, 1.0);
        SL(b, "conv.pointwise1", W, 2 * W, ORE_T_Q3_K, 1);
        snprintf(n, sizeof(n), "%sconv.depthwise.weight", b); tl_add(&tl, n, 3, TAPS, 1, W, 1, ORE_T_F32, 0.3, 0.0, 0);
        snprintf(n, sizeof(n), "%sconv.depthwise.bias", b);   S1(n, W, ORE_T_F32, 0.05, 0.0);
        snprintf(n, sizeof(n), "%sconv.bn.weight", b);        S1(n, W, ORE_T_F32, 0.1, 1.0);
        snprintf(n, sizeof(n), "%sconv.bn.bias", b);          S1(n, W, ORE_T_F32, 0.05, 0.0);
        snprintf(n, sizeof(n), "%sconv.bn.running_mean", b);  S1(n, W, ORE_T_F32, 0.05, 0.0);
        snprintf(n, sizeof(n), "%sconv.bn.running_var", b);   S1(n, W, ORE_T_F32, 0.02, 0.5);
        SL(b, "conv.pointwise2", W, W, ORE_T_Q3_K, 1);
    }
    S1("enc.final_norm.weight", W, ORE_T_F32, 0.1, 1.0);
    SL("enc_dec_proj", "", W, WW, ORE_T_Q3_K, 0);
    S2("dec.embed.token.weight", WW, WORDS, ORE_T_Q6_K, 0.02, 0.0);
    for (int i = 0; i < dec_layers; ++i) {
        char b[48];
        snprintf(b, sizeof(b), "dec.blocks.%d.", i);
        snprintf(n, sizeof(n), "%snorm_self.weight", b);        S1(n, WW, ORE_T_F32, 0.1, 1.0);
        SL(b, "self_attn.q", WW, WNH * WHD, ORE_T_Q3_K, 0);
        SL(b, "self_attn.k", WW, WKV * WHD, ORE_T_Q3_K, 0);
        SL(b, "self_attn.v", WW, WKV * WHD, ORE_T_Q3_K, 0);
        SL(b, "self_attn.out", WNH * WHD, WW, ORE_T_Q4_K, 0);
        snprintf(n, sizeof(n), "%sself_attn.q_norm.weight", b); S1(n, WHD, ORE_T_F32, 0.1, 1.0);
        snprintf(n, sizeof(n), "%sself_attn.k_norm.weight", b); S1(n, WHD, ORE_T_F32, 0.1, 1.0);
        snprintf(n, sizeof(n), "%snorm_cross.weight", b);       S1(n, WW, ORE_T_F32, 0.1, 1.0);
        SL(b, "cross_attn.q", WW, WNH * WHD, ORE_T_Q3_K, 0);
        SL(b, "cross_attn.k", WW, WNH * WHD, ORE_T_Q3_K, 0);
        SL(b, "cross_attn.v", WW, WNH * WHD, ORE_T_Q3_K, 0);
        SL(b, "cross_attn.out", WNH * WHD, WW, ORE_T_Q4_K, 0);
        snprintf(n, sizeof(n), "%scross_attn.q_norm.weight", b); S1(n, WHD, ORE_T_F32, 0.1, 1.0);
        snprintf(n, sizeof(n), "%scross_attn.k_norm.weight", b); S1(n, WHD, ORE_T_F32, 0.1, 1.0);
        snprintf(n, sizeof(n), "%snorm_ff.weight", b);          S1(n, WW, ORE_T_F32, 0.1, 1.0);
        SL(b, "ffn.gate_proj", WW, WWIDE, ORE_T_Q3_K, 0);
        SL(b, "ffn.up_proj", WW, WWIDE, ORE_T_Q3_K, 0);
        SL(b, "ffn.down_proj", WWIDE, WW, ORE_T_Q3_K, 0);
    }
    S1("dec.final_norm.weight", WW, ORE_T_F32, 0.1, 1.0);

    bb kv = { 0 };
    uint64_t nkv = 0;
    kv_str(&kv, &nkv, "general.architecture", "cohere_v2");
    kv_u32(&kv, &nkv, "general.alignment", 32);
    kv_u32(&kv, &nkv, "stt.frontend.num_mels", 128);
    kv_u32(&kv, &nkv, "stt.frontend.sample_rate", 16000);
    kv_u32(&kv, &nkv, "stt.frontend.n_fft", 512);
    kv_u32(&kv, &nkv, "stt.frontend.win_length", 400);
    kv_u32(&kv, &nkv, "stt.frontend.hop_length", 160);
    kv_f32(&kv, &nkv, "stt.frontend.pre_emphasis", 0.97f);
    kv_f32(&kv, &nkv, "stt.frontend.f_min", 0.0f);
    kv_f32(&kv, &nkv, "stt.frontend.f_max", 8000.0f);
    kv_u32(&kv, &nkv, "stt.cohere_v2.encoder.n_layers", (uint32_t) enc_layers);
    kv_u32(&kv, &nkv, "stt.cohere_v2.encoder.d_model", W);
    kv_u32(&kv, &nkv, "stt.cohere_v2.encoder.n_heads", NH);
    kv_u32(&kv, &nkv, "stt.cohere_v2.encoder.head_dim", HD);
    kv_str(&kv, &nkv, "stt.cohere_v2.encoder.ffn_act", "swiglu_silu");
    kv_f32(&kv, &nkv, "stt.cohere_v2.encoder.ffn_residual_scale", 0.5f);
    kv_str(&kv, &nkv, "stt.cohere_v2.encoder.norm", "rms_norm");
    kv_f32(&kv, &nkv, "stt.cohere_v2.encoder.rms_norm_eps", 1e-6f);
    kv_f32(&kv, &nkv, "stt.cohere_v2.encoder.rope_theta", 10000.0f);
    kv_str(&kv, &nkv, "stt.cohere_v2.encoder.rope_style", "neox");
    kv_u32(&kv, &nkv, "stt.cohere_v2.encoder.conv_kernel", TAPS);
    kv_str(&kv, &nkv, "stt.cohere_v2.encoder.conv_act", "silu");
    kv_u32(&kv, &nkv, "stt.cohere_v2.encoder.subsampling_factor", 8);
    kv_u32(&kv, &nkv, "stt.cohere_v2.encoder.subsampling_channels", CH);
    kv_str(&kv, &nkv, "stt.cohere_v2.encoder.subsampling_act", "silu");
    kv_u32(&kv, &nkv, "stt.cohere_v2.decoder.n_layers", (uint32_t) dec_layers);
    kv_u32(&kv, &nkv, "stt.cohere_v2.decoder.d_model", WW);
    kv_u32(&kv, &nkv, "stt.cohere_v2.decoder.n_heads", WNH);
    kv_u32(&kv, &nkv, "stt.cohere_v2.decoder.n_kv_heads", WKV);
    kv_u32(&kv, &nkv, "stt.cohere_v2.decoder.cross_n_heads", WNH);
    kv_u32(&kv, &nkv, "stt.cohere_v2.decoder.head_dim", WHD);
    kv_str(&kv, &nkv, "stt.cohere_v2.decoder.ffn_act", "swiglu_silu");
    kv_f32(&kv, &nkv, "stt.cohere_v2.decoder.rms_norm_eps", 1e-6f);
    kv_f32(&kv, &nkv, "stt.cohere_v2.decoder.rope_theta", 10000.0f);
    kv_str(&kv, &nkv, "stt.cohere_v2.decoder.rope_style", "neox");
    kv_u32(&kv, &nkv, "stt.cohere_v2.generation.max_length", 18);
    const uint32_t prefix[4] = { 9, 7, 4, 5 }, style[2] = { 6, 8 }, lang_ids[1] = { 10 };
    bb_str(&kv, "stt.cohere_v2.prompt.prefix_token_ids"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, 4); bb_put(&kv, prefix, 16); ++nkv;
    bb_str(&kv, "stt.cohere_v2.prompt.transcript_style_token_ids"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, 2); bb_put(&kv, style, 8); ++nkv;
    bb_str(&kv, "stt.cohere_v2.prompt.language_token_ids"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, 1); bb_put(&kv, lang_ids, 4); ++nkv;
    kv_u32(&kv, &nkv, "stt.cohere_v2.prompt.auto_language_token_id", 2);
    bb_str(&kv, "stt.cohere_v2.prompt.languages"); bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, 1); bb_str(&kv, "en"); ++nkv;
    kv_u32(&kv, &nkv, "tokenizer.ggml.eos_token_id", 3);
    bb_str(&kv, "tokenizer.ggml.tokens"); bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, WORDS);
    for (int i = 0; i < WORDS; ++i) {
        char s[16];
        if (i < 12) snprintf(s, sizeof(s), "<|c%d|>", i);
        else snprintf(s, sizeof(s), "%sw%d", (i % 3) ? "" : "\xe2\x96\x81", i);
        bb_str(&kv, s);
    }
    ++nkv;
    bb_str(&kv, "tokenizer.ggml.token_type"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, WORDS);
    for (int i = 0; i < WORDS; ++i) bb_u32(&kv, i < 12 ? 3u : 1u);
    ++nkv;

    const size_t sz = write_gguf(path, &kv, nkv, &tl, 32);
    free(kv.p);
    free(tl.t);
    return sz;
#undef S1
#undef S2
#undef S4
#undef SL
}

static size_t build_ear_gguf(const char * path, int l0, int l1, int l2) {
    const int width = 512, head = 64, hidden = 512, pieces = 512, c1 = 16, c2 = 64, c3 = 128, mid = 384;
    const int d[3] = { 512, 1024, 512 }, up[3] = { 2048, 3072, 2048 }, pair[3] = { 1, 2, 1 }, taps[3] = { 15, 7, 15 };
    const int layers[3] = { l0, l1, l2 };
    tlist tl = { 0 };
    char  n[96];
#define E1(nm, a, ty, sp, lv, spc) tl_add(&tl, nm, 1, a, 1, 1, 1, ty, sp, lv, spc)
#define E2(nm, a, b, ty, sp, lv)   tl_add(&tl, nm, 2, a, b, 1, 1, ty, sp, lv, 0)
#define EL(nm, a, b, ty) do { \
    snprintf(n, sizeof(n), "%s.w", nm); E2(n, a, b, ty, 1.0 / sqrt((double)(a)), 0.0); \
    snprintf(n, sizeof(n), "%s.b", nm); E1(n, b, ORE_T_F32, 0.05, 0.0, 0); \
} while (0)

    E1("mel.window", 320, ORE_T_F32, 0.0, 0.0, 1);
    tl_add(&tl, "mel.fb", 2, 161, 64, 1, 1, ORE_T_F32, 0.0, 0.0, 2);
    EL("fe.c1", 9, c1, ORE_T_F32);
    EL("fe.c2", 9 * c1, c2, ORE_T_F32);
    EL("fe.c3", 9 * c2, c3, ORE_T_F32);
    E2("fe.cd.w", c3, 9, ORE_T_F32, 1.0 / sqrt((double) c3), 0.0);
    E1("fe.cd.b", c3, ORE_T_F32, 0.05, 0.0, 0);
    EL("fe.cp1", c3, mid, ORE_T_F32);
    EL("fe.cp2", mid, c3, ORE_T_F32);
    EL("fe.out", 15 * c3, width, ORE_T_Q8_0);
    E2("lang.emb", 128, 3, ORE_T_F32, 0.2, 0.0);
    int l = 0;
    for (int s = 0; s < 3; ++s) {
        const int in = width * pair[s];
        snprintf(n, sizeof(n), "s%d.proj", s); E2(n, in, d[s], ORE_T_Q8_0, 1.0 / sqrt((double) in), 0.0);
        snprintf(n, sizeof(n), "s%d.back", s); E2(n, d[s], in, ORE_T_Q8_0, 1.0 / sqrt((double) d[s]), 0.0);
        snprintf(n, sizeof(n), "s%d.rs", s);   E1(n, layers[s] + 1, ORE_T_F32, 0.05, 0.5, 0);
        snprintf(n, sizeof(n), "s%d.in", s);   E1(n, 1, ORE_T_F32, 0.0, 0.7, 0);
        for (int i = 0; i < layers[s]; ++i, ++l) {
            char p[48];
            snprintf(p, sizeof(p), "l%d.ff1a", l); EL(p, d[s], up[s], ORE_T_Q8_0);
            snprintf(p, sizeof(p), "l%d.ff1b", l); EL(p, up[s], d[s], ORE_T_Q8_0);
            snprintf(p, sizeof(p), "l%d.ff2a", l); EL(p, d[s], up[s], ORE_T_Q8_0);
            snprintf(p, sizeof(p), "l%d.ff2b", l); EL(p, up[s], d[s], ORE_T_Q8_0);
            snprintf(p, sizeof(p), "l%d.qk", l);   EL(p, d[s], 2 * d[s], ORE_T_Q8_0);
            snprintf(p, sizeof(p), "l%d.vg", l);   EL(p, d[s], 3 * d[s], ORE_T_Q8_0);
            snprintf(p, sizeof(p), "l%d.ao", l);   EL(p, d[s], d[s], ORE_T_Q8_0);
            snprintf(p, sizeof(p), "l%d.ca", l);   EL(p, d[s], 2 * d[s], ORE_T_Q8_0);
            snprintf(p, sizeof(p), "l%d.cb", l);   EL(p, d[s], d[s], ORE_T_Q8_0);
            snprintf(n, sizeof(n), "l%d.an", l);   E1(n, d[s], ORE_T_F32, 0.1, 1.0, 0);
            snprintf(n, sizeof(n), "l%d.no", l);   E1(n, d[s], ORE_T_F32, 0.1, 1.0, 0);
            snprintf(n, sizeof(n), "l%d.wm", l);   E1(n, d[s], ORE_T_F32, 0.1, 0.0, 0);
            snprintf(n, sizeof(n), "l%d.dw.w", l); E2(n, d[s], taps[s], ORE_T_F32, 0.3, 0.0);
            snprintf(n, sizeof(n), "l%d.dw.b", l); E1(n, d[s], ORE_T_F32, 0.05, 0.0, 0);
            snprintf(n, sizeof(n), "film.%d.w", l); E2(n, 128, 2 * d[s], ORE_T_F32, 0.02, 0.0);
            snprintf(n, sizeof(n), "film.%d.b", l); E1(n, 2 * d[s], ORE_T_F32, 0.05, 0.0, 0);
        }
    }
    E1("out.norm", 2, ORE_T_F32, 0.0, 0.0, 4);
    EL("fuse.a", width, 2 * width, ORE_T_Q8_0);
    E2("fuse.a.lang", 128, 2 * width, ORE_T_F32, 0.03, 0.0);
    EL("fuse.b", 2 * width, width, ORE_T_Q8_0);
    const int v = pieces + 1;
    E2("e2e.embed", hidden, v, ORE_T_F32, 0.5, 0.0);
    E2("e2e.wx", hidden, 4 * hidden, ORE_T_F32, 0.1, 0.0);
    E2("e2e.wh", hidden, 4 * hidden, ORE_T_F32, 0.1, 0.0);
    E1("e2e.wb", 4 * hidden, ORE_T_F32, 0.05, 0.0, 0);
    E2("e2e.pred.w", hidden, hidden, ORE_T_F32, 0.005, 0.0);
    E1("e2e.pred.b", hidden, ORE_T_F32, 0.01, 0.0, 0);
    EL("e2e.enc", width, hidden, ORE_T_F32);
    E2("e2e.out.w", hidden, v, ORE_T_F32, 0.04, 0.0);
    E1("e2e.out.b", v, ORE_T_F32, 0.05, 0.0, 3);

    bb kv = { 0 };
    uint64_t nkv = 0;
    kv_str(&kv, &nkv, "general.architecture", "zapformer-rnnt");
    kv_u32(&kv, &nkv, "general.alignment", 64);
    kv_u32(&kv, &nkv, "attention.head", head);
    kv_u32(&kv, &nkv, "e2e.per_frame", 3);
    bb_str(&kv, "e2e.pieces"); bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, pieces);
    for (int i = 0; i < pieces; ++i) {
        char s[16];
        snprintf(s, sizeof(s), "%sp%d", (i & 1) ? "" : "\xe2\x96\x81", i);
        bb_str(&kv, s);
    }
    ++nkv;
    bb_str(&kv, "e2e.types"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, pieces);
    for (int i = 0; i < pieces; ++i) bb_u32(&kv, 1);
    ++nkv;

    const size_t sz = write_gguf(path, &kv, nkv, &tl, 64);
    free(kv.p);
    free(tl.t);
    return sz;
#undef E1
#undef E2
#undef EL
}

// ---- 3. Sound Cleaner (true-shape CLEANER8, 32 bands, 6 layers + ECAPA) -----

static void cl_write_t(FILE * f, size_t k, int small, uint32_t * rng, size_t * total_floats) {
    *total_floats += k;
    const int packed = small && k >= 4096u;
    if (!f) return;
    if (!packed) {
        enum { CH = 4096 };
        float buf[CH];
        size_t pos = 0;
        while (pos < k) {
            size_t n = ORE_MIN(k - pos, (size_t) CH);
            for (size_t i = 0; i < n; ++i) {
                *rng = (*rng) * 1664525u + 1013904223u;
                buf[i] = (((float) ((*rng) >> 8) / 8388608.0f) - 1.0f) * 0.04f;
            }
            fwrite(buf, 4, n, f);
            pos += n;
        }
    } else {
        uint8_t blk[36 * 128];
        const float sc = 0.0005f;
        size_t pos = 0;
        while (pos < k) {
            size_t nb = 0;
            uint8_t * p = blk;
            while (pos < k && nb < 128) {
                const size_t end = ORE_MIN(pos + 32u, k);
                memcpy(p, &sc, 4);
                p += 4;
                for (size_t j = pos; j < end; ++j) {
                    *rng = (*rng) * 1664525u + 1013904223u;
                    *p++ = (uint8_t) (int8_t) ((int) (((*rng) >> 24) % 181u) - 90);
                }
                pos = end;
                ++nb;
            }
            fwrite(blk, 1, (size_t) (p - blk), f);
        }
    }
}

static void cl_walk_write(FILE * f, const int32_t widths[32], int small, int with_voice, size_t * total_floats) {
    const size_t W = 128, H = 256, M = 512, O = 192, wide = 512, sq = 128, narrow = wide / 8, tall = 3 * wide;
    uint32_t rng = 0x13579bdfu;
    for (int i = 0; i < 32; ++i) {
        const size_t bw = 2u * (size_t) widths[i];
        cl_write_t(f, bw, small, &rng, total_floats);
        cl_write_t(f, bw, small, &rng, total_floats);
        cl_write_t(f, bw * W, small, &rng, total_floats);
        cl_write_t(f, W, small, &rng, total_floats);
    }
    cl_write_t(f, O * W, small, &rng, total_floats);
    cl_write_t(f, W, small, &rng, total_floats);
    for (int l = 0; l < 6; ++l) {
        for (int k = 0; k < 2; ++k) {
            cl_write_t(f, W, small, &rng, total_floats);
            cl_write_t(f, W, small, &rng, total_floats);
            for (int d = 0; d < 2; ++d) {
                cl_write_t(f, W * 4u * H, small, &rng, total_floats);
                cl_write_t(f, H * 4u * H, small, &rng, total_floats);
                cl_write_t(f, 4u * H, small, &rng, total_floats);
            }
            cl_write_t(f, 2u * H * W, small, &rng, total_floats);
            cl_write_t(f, W, small, &rng, total_floats);
        }
    }
    for (int i = 0; i < 32; ++i) {
        const size_t bw = 4u * (size_t) widths[i];
        cl_write_t(f, W, small, &rng, total_floats);
        cl_write_t(f, W, small, &rng, total_floats);
        cl_write_t(f, W * M, small, &rng, total_floats);
        cl_write_t(f, M, small, &rng, total_floats);
        cl_write_t(f, M * M, small, &rng, total_floats);
        cl_write_t(f, M, small, &rng, total_floats);
        cl_write_t(f, M * bw, small, &rng, total_floats);
        cl_write_t(f, bw, small, &rng, total_floats);
    }
    if (with_voice) {
        cl_write_t(f, 400u, small, &rng, total_floats);
        cl_write_t(f, 257u * 80u, small, &rng, total_floats);
        // first: 5*80 -> wide, norm
        cl_write_t(f, 5u * 80u * wide, small, &rng, total_floats);
        cl_write_t(f, wide, small, &rng, total_floats);
        cl_write_t(f, wide, small, &rng, total_floats);
        cl_write_t(f, wide, small, &rng, total_floats);
        for (int l = 0; l < 3; ++l) {
            // in
            cl_write_t(f, wide * wide, small, &rng, total_floats);
            cl_write_t(f, wide, small, &rng, total_floats);
            cl_write_t(f, wide, small, &rng, total_floats);
            cl_write_t(f, wide, small, &rng, total_floats);
            for (int j = 0; j < 7; ++j) {
                cl_write_t(f, 3u * narrow * narrow, small, &rng, total_floats);
                cl_write_t(f, narrow, small, &rng, total_floats);
                cl_write_t(f, narrow, small, &rng, total_floats);
                cl_write_t(f, narrow, small, &rng, total_floats);
            }
            // out
            cl_write_t(f, wide * wide, small, &rng, total_floats);
            cl_write_t(f, wide, small, &rng, total_floats);
            cl_write_t(f, wide, small, &rng, total_floats);
            cl_write_t(f, wide, small, &rng, total_floats);
            // SE
            cl_write_t(f, wide * sq, small, &rng, total_floats);
            cl_write_t(f, sq, small, &rng, total_floats);
            cl_write_t(f, sq * wide, small, &rng, total_floats);
            cl_write_t(f, wide, small, &rng, total_floats);
        }
        // all: tall -> tall (no norm)
        cl_write_t(f, tall * tall, small, &rng, total_floats);
        cl_write_t(f, tall, small, &rng, total_floats);
        // asp
        cl_write_t(f, 3u * tall * sq, small, &rng, total_floats);
        cl_write_t(f, sq, small, &rng, total_floats);
        cl_write_t(f, sq * tall, small, &rng, total_floats);
        cl_write_t(f, tall, small, &rng, total_floats);
        cl_write_t(f, 2u * tall, small, &rng, total_floats);
        cl_write_t(f, 2u * tall, small, &rng, total_floats);
        cl_write_t(f, 2u * tall * O, small, &rng, total_floats);
        cl_write_t(f, O, small, &rng, total_floats);
    }
}

static size_t build_cleaner8_file(const char * path) {
    // 32 bands summing to 257 bins (matches real WeSep BSRNN layout).
    static const int32_t widths[32] = {
        2,2,2,2,2,2,2,2, 4,4,4,4,4,4,4,4, 8,8,8,8,8,8,8,8, 12,12,12,12,16,16,20,45
    };
    size_t n_floats = 0;
    cl_walk_write(NULL, widths, 1, 1, &n_floats);
    FILE * f = fopen(path, "wb");
    if (!f) abort();
    const int32_t nf = (int32_t) n_floats;
    fwrite("CLEANER8", 1, 8, f);
    fwrite(&nf, 4, 1, f);
    fwrite(widths, 4, 32, f);
    size_t dummy = 0;
    cl_walk_write(f, widths, 1, 1, &dummy);
    const long sz = ftell(f);
    fclose(f);
    return sz > 0 ? (size_t) sz : 0;
}

// ---- 4. Lip Reader (ore_lips, ore_eyes, ore_sync, ore_mine) -----------------

static size_t build_lips_gguf(const char * path, int true_size) {
    const int   small[4] = { 32, 32, 32, 64 }, large[4] = { 96, 192, 384, 768 }, kk[4] = { 7, 7, 5, 3 };
    const int * c = true_size ? large : small;
    const int   D = true_size ? 768 : 64, FF = true_size ? 3072 : 128, enc_l = true_size ? 18 : 2;
    const int   kv_h = true_size ? 2 : 1, hd = true_size ? 64 : 32, conv_k = true_size ? 15 : 5;
    const int   dec_l = true_size ? 6 : 2, dec_ff = true_size ? 3072 : 128, dec_h = true_size ? 4 : 2;
    const int   vocab = true_size ? 1000 : 48;
    const uint32_t ty = ORE_T_Q8_0;
    tlist tl = { 0 };
    char  n[96];
#define L1(nm, a, sp, lv)       tl_add(&tl, nm, 1, a, 1, 1, 1, ORE_T_F32, sp, lv, 0)
#define L2(nm, a, b, t, sp, lv) tl_add(&tl, nm, 2, a, b, 1, 1, t, sp, lv, 0)
#define LL(p, nm, a, b, t, bs) do { \
    snprintf(n, sizeof(n), "%s%s.weight", p, nm); L2(n, a, b, t, 0.3 / sqrt((double)(a)), 0.0); \
    if (bs) { snprintf(n, sizeof(n), "%s%s.bias", p, nm); L1(n, b, 0.05, 0.0); } \
} while (0)

    const char * eyes[2] = { "face.", "lip." };
    for (int ei = 0; ei < 2; ++ei) {
        const char * p = eyes[ei];
        snprintf(n, sizeof(n), "%sstem.weight", p); L2(n, 80, c[0], ORE_T_F32, 0.1, 0.0);
        snprintf(n, sizeof(n), "%sstem_norm.weight", p); L1(n, c[0], 0.1, 1.0);
        snprintf(n, sizeof(n), "%sstem_norm.bias", p);   L1(n, c[0], 0.05, 0.0);
        for (int st = 0; st < 4; ++st) {
            if (st > 0) {
                char ds[48];
                snprintf(ds, sizeof(ds), "%sdown.%d.", p, st);
                snprintf(n, sizeof(n), "%snorm.weight", ds); L1(n, c[st - 1], 0.1, 1.0);
                snprintf(n, sizeof(n), "%snorm.bias", ds);   L1(n, c[st - 1], 0.05, 0.0);
                LL(ds, "conv", 4 * c[st - 1], c[st], ty, 1);
            }
            for (int b = 0; b < 2; ++b) {
                char bs[48];
                snprintf(bs, sizeof(bs), "%sstages.%d.%d.", p, st, b);
                snprintf(n, sizeof(n), "%sdwconv.weight", bs); L2(n, c[st], kk[st] * kk[st], ORE_T_F32, 0.15, 0.0);
                snprintf(n, sizeof(n), "%sdwconv.bias", bs);   L1(n, c[st], 0.05, 0.0);
                snprintf(n, sizeof(n), "%snorm.weight", bs);   L1(n, c[st], 0.1, 1.0);
                snprintf(n, sizeof(n), "%snorm.bias", bs);     L1(n, c[st], 0.05, 0.0);
                snprintf(n, sizeof(n), "%sgamma", bs);         L1(n, c[st], 0.1, 0.2);
                LL(bs, "pwconv1", c[st], 4 * c[st], ty, 1);
                LL(bs, "pwconv2", 4 * c[st], c[st], ty, 1);
            }
        }
        snprintf(n, sizeof(n), "%snorm.weight", p); L1(n, D, 0.1, 1.0);
        snprintf(n, sizeof(n), "%snorm.bias", p);   L1(n, D, 0.05, 0.0);
        LL(p, "proj", D, D, ty, 1);
    }
    L1("layer_norm.weight", 3 * D, 0.1, 1.0);
    L1("layer_norm.bias", 3 * D, 0.05, 0.0);
    LL("", "post_extract_proj", 3 * D, D, ty, 1);

    for (int i = 0; i < enc_l; ++i) {
        char es[48];
        snprintf(es, sizeof(es), "enc.%d.", i);
        snprintf(n, sizeof(n), "%sinput_layernorm1.weight", es); L1(n, D, 0.1, 1.0);
        snprintf(n, sizeof(n), "%sinput_layernorm2.weight", es); L1(n, D, 0.1, 1.0);
        snprintf(n, sizeof(n), "%sinput_layernorm3.weight", es); L1(n, D, 0.1, 1.0);
        snprintf(n, sizeof(n), "%spost_layernorm.weight", es);   L1(n, D, 0.1, 1.0);
        snprintf(n, sizeof(n), "%sconv.net.0.weight", es);       L1(n, D, 0.1, 1.0);
        snprintf(n, sizeof(n), "%sconv.net.6.weight", es);       L1(n, D, 0.1, 1.0);
        snprintf(n, sizeof(n), "%sconv.net.4.conv.weight", es);  L2(n, D, conv_k, ORE_T_F32, 0.15, 0.0);
        snprintf(n, sizeof(n), "%sconv.net.4.conv.bias", es);    L1(n, D, 0.05, 0.0);
        LL(es, "conv.net.1", D, 2 * D, ty, 1);
        LL(es, "conv.net.8", D, D, ty, 1);
        LL(es, "self_attn.q_proj", D, D, ty, 1);
        LL(es, "self_attn.k_proj", D, kv_h * hd, ty, 1);
        LL(es, "self_attn.v_proj", D, kv_h * hd, ty, 1);
        LL(es, "self_attn.o_proj", D, D, ty, 0);
        LL(es, "mlp1.gate_proj", D, FF, ty, 0);
        LL(es, "mlp1.up_proj", D, FF, ty, 0);
        LL(es, "mlp1.down_proj", FF, D, ty, 0);
        LL(es, "mlp2.gate_proj", D, FF, ty, 0);
        LL(es, "mlp2.up_proj", D, FF, ty, 0);
        LL(es, "mlp2.down_proj", FF, D, ty, 0);
    }
    for (int i = 0; i < dec_l; ++i) {
        char ds[48];
        snprintf(ds, sizeof(ds), "dec.%d.", i);
        const char * at[2] = { "self_attn", "encoder_attn" };
        for (int ai = 0; ai < 2; ++ai) {
            char as[64];
            snprintf(as, sizeof(as), "%s%s.", ds, at[ai]);
            LL(as, "q_proj", D, D, ty, 1);
            LL(as, "k_proj", D, D, ty, 1);
            LL(as, "v_proj", D, D, ty, 1);
            LL(as, "out_proj", D, D, ty, 1);
            snprintf(n, sizeof(n), "%s%s_layer_norm.weight", ds, at[ai]); L1(n, D, 0.1, 1.0);
            snprintf(n, sizeof(n), "%s%s_layer_norm.bias", ds, at[ai]);   L1(n, D, 0.05, 0.0);
        }
        LL(ds, "fc1", D, dec_ff, ty, 1);
        LL(ds, "fc2", dec_ff, D, ty, 1);
        snprintf(n, sizeof(n), "%sfinal_layer_norm.weight", ds); L1(n, D, 0.1, 1.0);
        snprintf(n, sizeof(n), "%sfinal_layer_norm.bias", ds);   L1(n, D, 0.05, 0.0);
    }
    L1("dec.layer_norm.weight", D, 0.1, 1.0);
    L1("dec.layer_norm.bias", D, 0.05, 0.0);
    L2("dec.embed_tokens.weight", D, vocab, ORE_T_F32, 0.1, 0.0);

    bb kv = { 0 };
    uint64_t nkv = 0;
    kv_str(&kv, &nkv, "general.architecture", "flare-lips");
    kv_u32(&kv, &nkv, "general.alignment", 64);
    kv_u32(&kv, &nkv, "flare.head_dim", (uint32_t) hd);
    kv_u32(&kv, &nkv, "flare.dec_heads", (uint32_t) dec_h);

    const size_t sz = write_gguf(path, &kv, nkv, &tl, 64);
    free(kv.p);
    free(tl.t);
    return sz;
#undef L1
#undef L2
#undef LL
}

static void ew_add(bb * js, bb * blob, int * first, uint32_t * rng, const char * name, int nd, int d0, int d1, int d2, float sc) {
    char ent[256];
    if (nd == 1) snprintf(ent, sizeof(ent), "%s{\"n\":\"%s\",\"s\":[%d],\"o\":%zu}", *first ? "" : ",", name, d0, blob->n);
    else if (nd == 2) snprintf(ent, sizeof(ent), "%s{\"n\":\"%s\",\"s\":[%d,%d],\"o\":%zu}", *first ? "" : ",", name, d0, d1, blob->n);
    else snprintf(ent, sizeof(ent), "%s{\"n\":\"%s\",\"s\":[%d,%d,%d],\"o\":%zu}", *first ? "" : ",", name, d0, d1, d2, blob->n);
    *first = 0;
    bb_put(js, ent, strlen(ent));
    size_t n = (size_t) d0;
    if (nd >= 2) n *= (size_t) d1;
    if (nd >= 3) n *= (size_t) d2;
    for (size_t i = 0; i < n; ++i) {
        *rng = (*rng) * 1664525u + 1013904223u;
        const float u = (float) ((int32_t) ((*rng) >> 8) - (1 << 23)) / (float) (1 << 23);
        bb_f32(blob, u * sc);
    }
}

static void build_eyes_file(const char * path, int D, int TB) {
    const int C[3] = { 16, 32, 64 }, N[3] = { 1, 1, 1 }, K[3] = { 5, 5, 3 };
    bb js = { 0 }, blob = { 0 };
    int first = 1;
    uint32_t rng = 0x243f6a88u;
    char hdr[160];
    snprintf(hdr, sizeof(hdr), "{\"C\":[%d,%d,%d],\"N\":[%d,%d,%d],\"K\":[%d,%d,%d],\"D\":%d,\"TB\":%d,\"t\":[",
             C[0], C[1], C[2], N[0], N[1], N[2], K[0], K[1], K[2], D, TB);
    bb_put(&js, hdr, strlen(hdr));
    ew_add(&js, &blob, &first, &rng, "stem.w", 2, C[0], 80, 0, 0.14f);
    ew_add(&js, &blob, &first, &rng, "stem.b", 1, C[0], 0, 0, 0.05f);
    ew_add(&js, &blob, &first, &rng, "down1.w", 2, C[1], 4 * C[0], 0, 0.12f);
    ew_add(&js, &blob, &first, &rng, "down1.b", 1, C[1], 0, 0, 0.04f);
    ew_add(&js, &blob, &first, &rng, "down2.w", 2, C[2], 9 * C[1], 0, 0.08f);
    ew_add(&js, &blob, &first, &rng, "down2.b", 1, C[2], 0, 0, 0.04f);
    for (int g = 0; g < 3; ++g) {
        char nm[32];
        snprintf(nm, sizeof(nm), "s%d.0.dw.w", g); ew_add(&js, &blob, &first, &rng, nm, 3, K[g], K[g], C[g], 0.15f);
        snprintf(nm, sizeof(nm), "s%d.0.dw.b", g); ew_add(&js, &blob, &first, &rng, nm, 1, C[g], 0, 0, 0.03f);
        snprintf(nm, sizeof(nm), "s%d.0.up.w", g); ew_add(&js, &blob, &first, &rng, nm, 2, 3 * C[g], C[g], 0, 0.12f);
        snprintf(nm, sizeof(nm), "s%d.0.up.b", g); ew_add(&js, &blob, &first, &rng, nm, 1, 3 * C[g], 0, 0, 0.03f);
        snprintf(nm, sizeof(nm), "s%d.0.dn.w", g); ew_add(&js, &blob, &first, &rng, nm, 2, C[g], 3 * C[g], 0, 0.08f);
        snprintf(nm, sizeof(nm), "s%d.0.dn.b", g); ew_add(&js, &blob, &first, &rng, nm, 1, C[g], 0, 0, 0.02f);
    }
    ew_add(&js, &blob, &first, &rng, "look.w", 3, 5, 5, C[2], 0.12f);
    ew_add(&js, &blob, &first, &rng, "look.b", 1, C[2], 0, 0, 0.04f);
    ew_add(&js, &blob, &first, &rng, "proj.w", 2, D, C[2], 0, 0.22f);
    ew_add(&js, &blob, &first, &rng, "proj.b", 1, D, 0, 0, 0.15f);
    ew_add(&js, &blob, &first, &rng, "half.w", 2, D, 2 * D, 0, 0.20f);
    ew_add(&js, &blob, &first, &rng, "half.b", 1, D, 0, 0, 0.05f);
    for (int bi = 0; bi < TB; ++bi) {
        char nm[32];
        snprintf(nm, sizeof(nm), "t.%d.dw.w", bi); ew_add(&js, &blob, &first, &rng, nm, 2, 9, D, 0, 0.12f);
        snprintf(nm, sizeof(nm), "t.%d.dw.b", bi); ew_add(&js, &blob, &first, &rng, nm, 1, D, 0, 0, 0.03f);
        snprintf(nm, sizeof(nm), "t.%d.up.w", bi); ew_add(&js, &blob, &first, &rng, nm, 2, 3 * D, D, 0, 0.14f);
        snprintf(nm, sizeof(nm), "t.%d.up.b", bi); ew_add(&js, &blob, &first, &rng, nm, 1, 3 * D, 0, 0, 0.03f);
        snprintf(nm, sizeof(nm), "t.%d.dn.w", bi); ew_add(&js, &blob, &first, &rng, nm, 2, D, 3 * D, 0, 0.09f);
        snprintf(nm, sizeof(nm), "t.%d.dn.b", bi); ew_add(&js, &blob, &first, &rng, nm, 1, D, 0, 0, 0.02f);
    }
    bb_put(&js, "]}", 2);
    bb out = { 0 };
    bb_put(&out, "EYES0001", 8);
    bb_u32(&out, (uint32_t) js.n);
    bb_put(&out, js.p, js.n);
    while (out.n & 63u) bb_u8(&out, 0);
    bb_put(&out, blob.p, blob.n);
    FILE * f = fopen(path, "wb");
    if (!f) abort();
    fwrite(out.p, 1, out.n, f);
    fclose(f);
    free(js.p);
    free(blob.p);
    free(out.p);
}

static uint8_t * build_sync_weights(void) {
    uint8_t * b = (uint8_t *) calloc(1, ORE_SYNC_WEIGHT_BYTES);
    if (!b) abort();
    memcpy(b, "BTS1", 4);
    const uint32_t hdr[15] = { 1u, 24u, 40u, 24u, 24u, 8u, 56u, 44u, 22u, 20u, 11u, 6u, 9u, 0u, 0u };
    for (int i = 0; i < 15; ++i) memcpy(b + 4 + 4 * i, &hdr[i], 4);
    const float th[4] = { -1.5f, 0.5f, 0.5f, 0.55f };
    memcpy(b + 64, th, sizeof(th));
    float * w = (float *) (b + 80);
    const int n_f = (ORE_SYNC_WEIGHT_BYTES - 80) / 4;
    for (int i = 0; i < n_f; ++i) w[i] = rng_f() * 0.1f;
    return b;
}

// What is left to do for the lips when the key comes up: the last of the pictures, a
// search ten sentences wide and the opinion of four sentences. 2.7 words a second of
// 1.5 pieces each, as people speak.
// `real`, if there is one, is read instead of made-up weights at `path`.
static int bench_lips_take(const char * path, const char * real, int threads, int force_cpu) {
    enum { WIDE = 10, SENTENCES = 4, ROUNDS = 5, LONGEST = 300, MOST = SENTENCES * 48 };
    const size_t     size  = real ? 0 : build_lips_gguf(path, 1);
    const char *     err   = NULL;
    ore_lips_model * model = ore_lips_model_open(real ? real : path, &err);
    ore_lips *       lips  = model ? ore_lips_open(model, threads) : NULL;
    uint8_t *        film  = (uint8_t *) malloc((size_t) LONGEST * 96u * 96u);
    float *          logp  = model ? (float *) malloc((size_t) MOST * (size_t) ore_lips_model_vocab(model) * sizeof(float)) : NULL;
    int              ok = lips != NULL && film != NULL && logp != NULL;
    if (ok) {
        for (size_t i = 0; i < (size_t) LONGEST * 96u * 96u; ++i) film[i] = (uint8_t) ((i * 37u + 13u) & 255u);
        if (force_cpu) ore_lips_set_gpu_enabled(lips, 0);
        if (real) printf("the lips, a real file");
        else printf("the lips, made-up weights, %.0f MB", (double) size / 1e6);
        printf(", on the %s, milliseconds, the best of %d\n", ore_lips_uses_gpu(lips) ? "graphics chip" : "processor", ROUNDS);
        printf("%8s %14s %8s %8s %8s %8s\n", "seconds", "while held/s", "finish", "search", "opinion", "together");
    } else {
        fprintf(stderr, "lips open failed: %s\n", err ? err : "?");
    }
    static const int seconds[4] = { 3, 5, 8, 12 };
    for (int k = 0; ok && k < 4; ++k) {
        const int frames = 25 * seconds[k], pieces = 4 * seconds[k];
        double    best[4] = { 1e9, 1e9, 1e9, 1e9 };
        for (int r = 0; ok && r <= ROUNDS; ++r) {
            const double t0 = bench_now_ms();
            ok = ore_lips_begin(lips) == ORE_OK;
            for (int f = 0; ok && f < frames; ++f) {
                ok = ore_lips_feed(lips, film + (size_t) f * 96u * 96u, film + (size_t) f * 96u * 96u, 1) == ORE_OK;
            }
            const double t1 = bench_now_ms();
            ok = ok && ore_lips_finish(lips, NULL) == ORE_OK;
            const double t2 = bench_now_ms();
            int          at[WIDE], next[WIDE], parents[MOST], tokens[MOST], root = -1;
            ok = ok && ore_lips_next(lips, -1, 2, logp, &root) == ORE_OK;
            for (int i = 0; i < WIDE; ++i) at[i] = root;
            for (int p = 0; ok && p < pieces; ++p) {
                for (int i = 0; i < WIDE; ++i) next[i] = 4 + i + p;
                ok = ore_lips_next_many(lips, WIDE, at, next, logp, at) == ORE_OK;
            }
            const double t3 = bench_now_ms();
            for (int n = 0; n < SENTENCES * pieces; ++n) {
                parents[n] = n % pieces ? ore_lips_next_node(lips) + n - 1 : root;
                tokens[n]  = 40 + n / pieces + n % pieces;
            }
            ok = ok && ore_lips_next_many(lips, SENTENCES * pieces, parents, tokens, logp, NULL) == ORE_OK;
            const double t4 = bench_now_ms(), told[4] = { t1 - t0, t2 - t1, t3 - t2, t4 - t3 };
            for (int i = 0; r && i < 4; ++i) best[i] = told[i] < best[i] ? told[i] : best[i];
        }
        printf("%8d %14.0f %8.0f %8.0f %8.0f %8.0f\n", seconds[k], best[0] / seconds[k], best[1], best[2], best[3], best[1] + best[2] + best[3]);
        fflush(stdout);
    }
    free(film);
    if (lips) ore_lips_close(lips);
    if (model) ore_lips_model_close(model);
    free(logp);
    if (!real) remove(path);
    return ok ? 0 : 1;
}

// ---- main benchmark ---------------------------------------------------------

int main(int argc, char ** argv) {
    int          force_cpu       = 0;
    int          threads         = 4;
    int          fail_after      = 0;
    int          only_lips       = 0;
    const char * real_lips       = NULL;
    const char * dir             = "/tmp";
    for (int i = 1; i < argc; ++i) {
        if (!strcmp(argv[i], "--cpu")) force_cpu = 1;
        else if (!strcmp(argv[i], "--lips")) {
            only_lips = 1;
            if (i + 1 < argc && argv[i + 1][0] != '-') real_lips = argv[++i];
        }
        else if (!strcmp(argv[i], "--threads") && i + 1 < argc) threads = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--dir") && i + 1 < argc) dir = argv[++i];
        else if (!strcmp(argv[i], "--fail-after-print")) fail_after = 1;
    }

    if (only_lips) {
        char path[512];
        snprintf(path, sizeof(path), "%s/cb_lips_%d.gguf", dir, (int) getpid());
        return bench_lips_take(path, real_lips, threads, force_cpu);
    }

    const int     n10   = 10 * 16000;
    const int     n30   = 30 * 16000;
    float *       pcm10 = make_sound(n10);
    float *       pcm30 = make_sound(n30);
    char          p_voice[512], p_scribe[512], p_ear[512], p_clean[512], p_lips[512], p_eyes[512], p_eyes_e1[512];
    const int     pid   = (int) getpid();
    snprintf(p_voice,   sizeof(p_voice),   "%s/cb_voice_%d.gguf", dir, pid);
    snprintf(p_scribe,  sizeof(p_scribe),  "%s/cb_scribe_%d.gguf", dir, pid);
    snprintf(p_ear,     sizeof(p_ear),     "%s/cb_ear_%d.gguf", dir, pid);
    snprintf(p_clean,   sizeof(p_clean),   "%s/cb_clean_%d.bin", dir, pid);
    snprintf(p_lips,    sizeof(p_lips),    "%s/cb_lips_%d.gguf", dir, pid);
    snprintf(p_eyes,    sizeof(p_eyes),    "%s/cb_eyes_%d.eyes", dir, pid);
    snprintf(p_eyes_e1, sizeof(p_eyes_e1), "%s/cb_eyes_%d.eyes.e1", dir, pid);

    printf("CHAIN_BENCH\tkernels=%s\tthreads=%d\tforce_cpu=%d\tbase_priv_MB=%.2f\tbase_rss_MB=%.2f\n",
           ore_processor_kernels(), threads, force_cpu, bench_private_mb(), bench_rss_mb());

    // 1. Voice 5.1 + VAD + INT8 Hints
    {
        const size_t fsz = build_voice_gguf(p_voice, 4);
        const char * err = NULL;
        const double m0  = bench_private_mb();
        ore_model *  m   = ore_model_open(p_voice, &err);
        if (!m) { fprintf(stderr, "voice open failed: %s\n", err ? err : "?"); return 1; }
        ore_session * s = ore_session_open(m, threads);
        if (!s) return 1;
        if (force_cpu) ore_session_set_gpu_enabled(s, 0);
        ore_session_set_marks(s, 0);

        // Warmup + timed run without hints
        if (ore_run(s, pcm10, n10) != ORE_OK) return 1;
        const double t0 = bench_now_ms();
        if (ore_run(s, pcm10, n10) != ORE_OK) return 1;
        const double t_run = bench_now_ms() - t0;
        ore_timings vt;
        ore_last_timings(s, &vt);

        // Duplicate work check: VAD right after ore_run on identical 10s clip
        float vad[256];
        int   n_vad = 0;
        const double tv0 = bench_now_ms();
        if (ore_session_vad_probs(s, pcm10, n10, vad, 256, &n_vad) != ORE_OK) return 1;
        const double t_vad = bench_now_ms() - tv0;

        // INT8 hints check
        size_t    hsz   = 0;
        uint8_t * hbuf  = build_orhint_i8(1024, 256, 4, &hsz);
        if (ore_model_load_hints_memory(m, hbuf, hsz, &err) != ORE_OK) { fprintf(stderr, "hints: %s\n", err ? err : "?"); return 1; }
        float * hvec = (float *) malloc(125u * 256u * sizeof(float));
        for (size_t i = 0; i < 125u * 256u; ++i) hvec[i] = 0.2f * sinf((float) i * 0.07f);
        if (ore_session_set_hints(s, hvec, 125, 256) != ORE_OK) return 1;
        const double th0 = bench_now_ms();
        if (ore_run(s, pcm10, n10) != ORE_OK) return 1;
        const double t_hints_run = bench_now_ms() - th0;

        // Isolated CPU INT8 hints projection: SIMD vs scalar generic fallback
        double t_h_simd = 0.0, t_h_gen = 0.0;
        {
            ore_cpu_bench_hints_only(s, 125, 0);
            const double a0 = bench_now_ms();
            for (int rep = 0; rep < 4; ++rep) ore_cpu_bench_hints_only(s, 125, 0);
            t_h_simd = (bench_now_ms() - a0) / 4.0;
            ore_session * sg = ore_session_open_kernels(m, threads, "generic");
            if (sg) {
                ore_session_set_hints(sg, hvec, 125, 256);
                ore_cpu_bench_hints_only(sg, 125, 0);
                const double g0 = bench_now_ms();
                for (int rep = 0; rep < 4; ++rep) ore_cpu_bench_hints_only(sg, 125, 0);
                t_h_gen = (bench_now_ms() - g0) / 4.0;
                ore_session_close(sg);
            }
        }

        const double m_peak = bench_private_mb();
        ore_session_trim(s);
        const double m_trim = bench_private_mb();
        printf("NET\tvoice51\tbackend=%s\tfile_MB=%.1f\trun10s_ms=%.2f\tmel_ms=%.2f\tenc4L_ms=%.2f\tdec_ms=%.2f\tvad_after_run_ms=%.2f\thints_i8_run_ms=%.2f\tdelta_hints_ms=%.2f\thints_only_ms=%.2f\thints_generic_ms=%.2f\tpriv_peak_MB=%.2f\tpriv_trim_MB=%.2f\n",
               ore_session_kernels(s), (double) fsz / 1e6, t_run, vt.mel_ms, vt.encode_ms, vt.decode_ms,
               t_vad, t_hints_run, t_hints_run - t_run, t_h_simd, t_h_gen, m_peak - m0, m_trim - m0);

        // 2a. Scribe + ore_team (IN_TURN mel reuse + ahead 30s cache memory)
        const size_t ssz = build_scribe_gguf(p_scribe, 2, 2);
        const double sm0 = bench_private_mb();
        ore_scribe_model * sm = ore_scribe_model_open(p_scribe, &err);
        if (!sm) { fprintf(stderr, "scribe open failed: %s\n", err ? err : "?"); return 1; }
        ore_scribe * sc = ore_scribe_open(sm, threads);
        if (!sc) return 1;
        if (force_cpu) ore_scribe_set_gpu_enabled(sc, 0);

        ore_team_config tc;
        ore_team_config_default(&tc, ORE_TEAM_IN_TURN);
        ore_team * tm = ore_team_open(s, sc, NULL, &tc);
        ore_session_set_hints(s, NULL, 0, 0);
        if (ore_team_finish(tm, pcm10, n10, "en") != ORE_OK) return 1;
        ore_scribe_timings st1, st_raw;
        ore_scribe_last_timings(sc, &st1);
        if (ore_scribe_run(sc, pcm10, n10, "en") != ORE_OK) return 1;
        ore_scribe_last_timings(sc, &st_raw);

        // Scribe ahead: 4 incremental feeds + finish on 10s, plus 30s cache memory check
        ore_scribe_ahead_begin(sc, 2.0f);
        const double sa0 = bench_now_ms();
        for (int k = 1; k <= 4; ++k) {
            if (ore_scribe_ahead_feed(sc, pcm10, (k * n10) / 5, NULL, NULL, 0) != ORE_OK) return 1;
        }
        if (ore_scribe_ahead_finish(sc, pcm10, n10, -1, NULL, NULL, 0, "en") != ORE_OK) return 1;
        const double t_ahead10 = bench_now_ms() - sa0;
        ore_scribe_timings st_ah;
        ore_scribe_last_timings(sc, &st_ah);
        ore_scribe_ahead_forget(sc);

        const double sm_pre30 = bench_private_mb();
        ore_scribe_ahead_begin(sc, 2.0f);
        if (ore_scribe_ahead_feed(sc, pcm30, n30 - 16000, NULL, NULL, 0) != ORE_OK) return 1;
        const double sm_peak30 = bench_private_mb();
        ore_scribe_ahead_forget(sc);
        ore_scribe_trim(sc);
        const double sm_post_forget = bench_private_mb();

        printf("NET\tscribe\tbackend=%s\tfile_MB=%.1f\tin_turn_sound_ms=%.2f\tno_reuse_sound_ms=%.2f\tenc2L_ms=%.2f\tdec2L_ms=%.2f\tahead10s_4feed_ms=%.2f\tahead30s_delta_MB=%.2f\tahead30s_after_forget_MB=%.2f\tpriv_open_MB=%.2f\n",
               ore_scribe_uses_gpu(sc) ? "metal" : ore_processor_kernels(), (double) ssz / 1e6,
               st1.sound_ms, st_raw.sound_ms, st1.encoder_ms, st1.words_ms, t_ahead10,
               sm_peak30 - sm_pre30, sm_post_forget - sm_pre30, sm_pre30 - sm0);

        ore_team_close(tm);
        ore_scribe_close(sc);
        ore_scribe_model_close(sm);
        free(hvec);
        free(hbuf);
        ore_session_close(s);
        ore_model_close(m);
    }

    // 2b. Ear (Zapformer-RNNT): repeat run frontend cache + 30s frontend memory
    {
        const size_t esz = build_ear_gguf(p_ear, 1, 2, 1);
        const char * err = NULL;
        const double em0 = bench_private_mb();
        ore_ear_model * em = ore_ear_model_open(p_ear, &err);
        if (!em) { fprintf(stderr, "ear open failed: %s\n", err ? err : "?"); return 1; }
        ore_ear * ea = ore_ear_open(em, threads);
        if (!ea) return 1;
        if (force_cpu) ore_ear_set_gpu_enabled(ea, 0);

        if (ore_ear_run(ea, pcm10, n10) != ORE_OK) return 1;
        ore_ear_timings et1, et2;
        ore_ear_last_timings(ea, &et1);
        // Repeat on identical 10s audio (simulates quiet-room untaught -> locked pass)
        if (ore_ear_run(ea, pcm10, n10) != ORE_OK) return 1;
        ore_ear_last_timings(ea, &et2);

        // 30s clip memory delta
        ore_ear_trim(ea);
        const double em_pre30 = bench_private_mb();
        if (ore_ear_run(ea, pcm30, n30) != ORE_OK) return 1;
        const double em_post30 = bench_private_mb();
        ore_ear_trim(ea);
        const double em_trim30 = bench_private_mb();

        printf("NET\tear\tbackend=%s\tfile_MB=%.1f\trun1_sound_ms=%.2f\trun2_same_sound_ms=%.2f\tenc4L_ms=%.2f\tdec_ms=%.2f\tmem30s_delta_MB=%.2f\tmem30s_trim_MB=%.2f\topen_MB=%.2f\n",
               ore_ear_uses_gpu(ea) ? "metal" : ore_processor_kernels(), (double) esz / 1e6,
               et1.sound_ms, et2.sound_ms, et1.encoder_ms, et1.words_ms,
               em_post30 - em_pre30, em_trim30 - em_pre30, em_pre30 - em0);

        ore_ear_close(ea);
        ore_ear_model_close(em);
    }

    // 3. Sound Cleaner (true-shape CLEANER8: 31 MB file, open RAM + 3s streaming clean)
    {
        const size_t csz = build_cleaner8_file(p_clean);
        const double cm0 = bench_private_mb();
        const double cr0 = bench_rss_mb();
        ore_cleaner * cl = ore_cleaner_open(p_clean);
        if (!cl) { fprintf(stderr, "cleaner open failed\n"); return 1; }
        const double cm_open = bench_private_mb();
        const double cr_open = bench_rss_mb();

        float owner[ORE_CLEANER_OWNER_DIM];
        for (int i = 0; i < ORE_CLEANER_OWNER_DIM; ++i) owner[i] = 0.05f * sinf((float) (i + 1) * 0.21f);
        const int n3 = 3 * 16000;
        float * out3 = (float *) malloc((size_t) n3 * sizeof(float));
        ore_cleaner_take * tk = ore_cleaner_begin(cl, owner, 2.0f, 1.0f, threads);
        if (!tk) return 1;
        if (force_cpu) ore_cleaner_set_gpu_enabled(tk, 0);
        const double ct0 = bench_now_ms();
        if (ore_cleaner_hear(tk, pcm10, n3) != ORE_OK) return 1;
        if (ore_cleaner_finish(tk, out3) != ORE_OK) return 1;
        const double t_clean3 = bench_now_ms() - ct0;
        const int    cl_gpu   = ore_cleaner_uses_gpu(tk);
        ore_cleaner_forget(tk);
        const double cm_after = bench_private_mb();
        printf("NET\tcleaner\tbackend=%s\tfile_MB=%.1f\topen_priv_MB=%.2f\topen_rss_MB=%.2f\tclean3s_ms=%.2f\tafter_forget_priv_MB=%.2f\n",
               cl_gpu ? "metal" : ore_processor_kernels(), (double) csz / 1e6,
               cm_open - cm0, cr_open - cr0, t_clean3, cm_after - cm0);
        free(out3);
        ore_cleaner_close(cl);
    }

    // 4a. Lip Personalization (ore_mine D=512, K=256, 125 steps = 10s)
    {
        enum { D = 512, K = 256, STEPS = 125 };
        float * mean = (float *) calloc(D, sizeof(float));
        float * W0   = (float *) malloc((size_t) K * D * sizeof(float));
        float * b0   = (float *) calloc(K, sizeof(float));
        float * h    = (float *) malloc((size_t) STEPS * D * sizeof(float));
        float * z    = (float *) malloc((size_t) STEPS * K * sizeof(float));
        float * pred = (float *) malloc((size_t) STEPS * K * sizeof(float));
        for (size_t i = 0; i < (size_t) K * D; ++i) W0[i] = 0.02f * rng_f();
        for (size_t i = 0; i < (size_t) STEPS * D; ++i) h[i] = 0.3f * rng_f();
        for (size_t i = 0; i < (size_t) STEPS * K; ++i) z[i] = 0.3f * rng_f();

        ore_mine_form_spec sp;
        memset(&sp, 0, sizeof(sp));
        sp.D = D; sp.K = K; sp.n_taps = 1;
        sp.taps[0].layer = ORE_MINE_LAYER_FINAL; sp.taps[0].src_dim = K; sp.taps[0].out_dim = K;
        sp.dtype = ORE_MINE_F32; sp.lambda = 10.0f; sp.min_steps = 10; sp.step_ms = 80.0f; sp.holdout_every = 5;
        sp.mean = mean; sp.W0 = W0; sp.b0 = b0;
        const size_t psz = ore_mine_form_pack_size(&sp);
        uint8_t *    pb  = (uint8_t *) malloc(psz);
        size_t       wr  = 0;
        ore_mine_form_pack(&sp, pb, psz, &wr);
        ore_mine_form * form = ore_mine_form_open_memory(pb, wr, NULL);
        ore_mine_sums * sums = ore_mine_sums_new(D, K);

        const double mt0 = bench_now_ms();
        ore_mine_sums_add(sums, mean, h, z, STEPS, NULL, 20000);
        const double mt1 = bench_now_ms();
        ore_mine_map * mp = ore_mine_solve(form, sums, NULL);
        const double mt2 = bench_now_ms();
        double err_v = 0.0;
        ore_mine_eval_error(sums, ore_mine_map_theta(mp), D + 1, K, &err_v);
        const double mt3 = bench_now_ms();
        ore_mine_map_predict(mp, h, STEPS, D, pred, K);
        const double mt4 = bench_now_ms();
        const char * auto_k = ore_mine_kernel_name();

        ore_mine_set_kernel_mode(ORE_MINE_KERNEL_GENERIC);
        ore_mine_sums * sums_g = ore_mine_sums_new(D, K);
        const double gt0 = bench_now_ms();
        ore_mine_sums_add(sums_g, mean, h, z, STEPS, NULL, 20000);
        ore_mine_map * mpg = ore_mine_solve(form, sums_g, NULL);
        double err_vg = 0.0;
        ore_mine_eval_error(sums_g, ore_mine_map_theta(mpg), D + 1, K, &err_vg);
        ore_mine_map_predict(mpg, h, STEPS, D, pred, K);
        const double gt1 = bench_now_ms();
        ore_mine_map_close(mpg);
        ore_mine_sums_free(sums_g);
        ore_mine_set_kernel_mode(ORE_MINE_KERNEL_AUTO);

        printf("NET\tmine\tkernel=%s\tsums_add_ms=%.2f\tsolve_ms=%.2f\teval_ms=%.2f\tpredict_ms=%.2f\ttotal_ms=%.2f\tgeneric_total_ms=%.2f\n",
               auto_k, mt1 - mt0, mt2 - mt1, mt3 - mt2, mt4 - mt3, mt4 - mt0, gt1 - gt0);

        ore_mine_map_close(mp);
        ore_mine_sums_free(sums);
        ore_mine_form_close(form);
        free(pb); free(mean); free(W0); free(b0); free(h); free(z); free(pred);
    }

    // 4b. Lip-Voice Sync (ore_sync + ore_sync_offset, 10s = 250 steps)
    {
        uint8_t * sb = build_sync_weights();
        ore_sync_model * sm = ore_sync_model_open_memory(sb, ORE_SYNC_WEIGHT_BYTES, NULL);
        ore_sync * sy = ore_sync_open(sm);
        uint8_t * mouths = (uint8_t *) malloc(250u * ORE_SYNC_MOUTH_PIXELS);
        uint8_t * seen   = (uint8_t *) malloc(250u);
        for (size_t i = 0; i < 250u * ORE_SYNC_MOUTH_PIXELS; ++i) mouths[i] = (uint8_t) ((i * 29u) & 255u);
        memset(seen, 1, 250u);
        ore_sync_frame fr;
        const double yt0 = bench_now_ms();
        for (int f = 0; f < 250; ++f) {
            ore_sync_step_raw_f32(sy, pcm10 + f * 640, 1, 0.1f, 0.3f, mouths + (size_t) f * ORE_SYNC_MOUTH_PIXELS, &fr);
        }
        const double yt1 = bench_now_ms();
        ore_sync_offset_result ores;
        ore_sync_offset_estimate_raw_f32(sy, pcm10, n10, mouths, seen, NULL, 250, NULL, &ores);
        const double yt2 = bench_now_ms();
        printf("NET\tsync\tkernel=%s\tstep250_ms=%.2f\toffset_est_ms=%.2f\tarena_KB=%.1f\n",
               ore_sync_kernels(sy), yt1 - yt0, yt2 - yt1, (double) ore_sync_arena_bytes() / 1024.0);
        free(mouths); free(seen);
        ore_sync_close(sy);
        ore_sync_model_close(sm);
        free(sb);
    }

    // 4c. FLARE Lip Reader (ore_lips: 32 frames batch vs 1-by-1 streaming + decode)
    {
        const size_t lsz = build_lips_gguf(p_lips, 0);
        const char * err = NULL;
        ore_lips_model * lm = ore_lips_model_open(p_lips, &err);
        if (!lm) { fprintf(stderr, "lips open failed: %s\n", err ? err : "?"); return 1; }
        ore_lips * lp = ore_lips_open(lm, threads);
        if (!lp) return 1;
        if (force_cpu) ore_lips_set_gpu_enabled(lp, 0);
        const int NF = 32;
        uint8_t * fr = (uint8_t *) malloc((size_t) NF * 96u * 96u);
        for (size_t i = 0; i < (size_t) NF * 96u * 96u; ++i) fr[i] = (uint8_t) ((i * 37u + 13u) & 255u);
        const double lt0 = bench_now_ms();
        if (ore_lips_encode(lp, fr, fr, NF, NULL) != ORE_OK) return 1;
        const double lt1 = bench_now_ms();
        ore_lips_timings ltm;
        ore_lips_last_timings(lp, &ltm);
        float logp[48];
        int   node = -1;
        const double ld0 = bench_now_ms();
        for (int s = 0; s < 8; ++s) {
            if (ore_lips_next(lp, node, 2 + s, logp, &node) != ORE_OK) return 1;
        }
        const double ld1 = bench_now_ms();
        // 1-by-1 live feed
        ore_lips_begin(lp);
        const double lf0 = bench_now_ms();
        for (int f = 0; f < NF; ++f) {
            if (ore_lips_feed(lp, fr + (size_t) f * 96u * 96u, fr + (size_t) f * 96u * 96u, 1) != ORE_OK) return 1;
        }
        const double lf1 = bench_now_ms();
        if (ore_lips_finish(lp, NULL) != ORE_OK) return 1;
        const double lf2 = bench_now_ms();
        printf("NET\tlips\tbackend=%s\tfile_MB=%.1f\tenc32_ms=%.2f\tfe_ms=%.2f\tconf_ms=%.2f\tdec8_ms=%.2f\tfeed1_ms=%.2f\tfinish_ms=%.2f\n",
               ore_lips_uses_gpu(lp) ? "metal" : ore_processor_kernels(), (double) lsz / 1e6,
               lt1 - lt0, ltm.frontend_ms, ltm.encoder_ms, ld1 - ld0, lf1 - lf0, lf2 - lf1);
        free(fr);
        ore_lips_close(lp);
        ore_lips_model_close(lm);
    }

    // 4d. Streaming Eyes (ore_eyes: D=64, TB=6, 250 frames fed live -> finish key-up wait)
    {
        build_eyes_file(p_eyes, 64, 6);
        char ebuf[128] = { 0 };
        void * ey = ore_eyes_open(p_eyes, ebuf, (int) sizeof(ebuf));
        if (!ey) { fprintf(stderr, "eyes open failed: %s\n", ebuf); return 1; }
        uint8_t * px   = (uint8_t *) malloc(250u * 88u * 88u);
        uint8_t * seen = (uint8_t *) malloc(250u);
        float *   out  = (float *) malloc(128u * 64u * sizeof(float));
        for (size_t i = 0; i < 250u * 88u * 88u; ++i) px[i] = (uint8_t) ((i * 53u) & 255u);
        memset(seen, 1, 250u);
        ore_eyes_begin(ey);
        for (int f = 0; f < 250; ++f) {
            ore_eyes_feed(ey, px + (size_t) f * 88u * 88u, seen + f, 1);
#if !defined(_WIN32)
            usleep(500);  // give background worker brief time to drain between frames
#endif
        }
#if !defined(_WIN32)
        usleep(5000);
#endif
        const double ef0 = bench_now_ms();
        const int    st  = ore_eyes_finish(ey, out, 128);
        const double ef1 = bench_now_ms();
        printf("NET\teyes\tsteps=%d\tfinish_after_live_ms=%.2f\n", st, ef1 - ef0);
        free(px); free(seen); free(out);
        ore_eyes_close(ey);
    }

    remove(p_voice); remove(p_scribe); remove(p_ear); remove(p_clean); remove(p_lips); remove(p_eyes); remove(p_eyes_e1);
    free(pcm10); free(pcm30);
    fflush(stdout);
    return fail_after ? 1 : 0;
}
