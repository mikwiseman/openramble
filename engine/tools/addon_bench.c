// addon-bench - Measures ORLORA01 rank-16 all-layers encoder overhead (% of
// encoder time) on CPU and Apple Silicon Metal using made-up sound (no real
// recordings or model files needed; optional real GGUF paths accepted too).
//
// Usage:
//   addon-bench [--rank R] [--seconds S] [--reps N] [--threads T] [--cpu]
//               [--full] [--only scribe|ear|voice] [--scratch DIR]
//               [--scribe MODEL.gguf] [--ear MODEL.gguf] [--voice MODEL.gguf]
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

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static uint32_t g_rng = 0x517cc1b7u;
static uint32_t rnd_u32(void) {
    g_rng = g_rng * 1664525u + 1013904223u;
    return g_rng >> 8;
}

static int cmp_dbl(const void * a, const void * b) {
    const double x = *(const double *) a, y = *(const double *) b;
    return (x > y) - (x < y);
}

static double median_dbl(double * v, int n) {
    qsort(v, (size_t) n, sizeof(double), cmp_dbl);
    return (n & 1) ? v[n / 2] : 0.5 * (v[n / 2 - 1] + v[n / 2]);
}

static float * make_clip(int n) {
    float * p = (float *) malloc((size_t) n * sizeof(float));
    if (!p) abort();
    double a = 0.0;
    for (int i = 0; i < n; ++i) {
        a += 2.0 * M_PI * (190.0 + 130.0 * sin((double) i / 2500.0)) / 16000.0;
        p[i] = (float) ((0.20 * sin(a) + 0.08 * sin(3.0 * a)) * (0.55 + 0.45 * sin((double) i / 1100.0)));
    }
    return p;
}

// ---- Minimal streaming GGUF writer -----------------------------------------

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

static size_t align_up(size_t n, size_t a) { return (n + a - 1u) & ~(a - 1u); }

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

typedef struct {
    char     name[96];
    uint32_t type;
    uint32_t nd;
    uint64_t dims[4];
    size_t   bytes;
    float    level;
    float    spread;
} tdesc;

typedef struct {
    tdesc * t;
    int     n, cap;
} tlist;

static size_t tensor_bytes(uint32_t type, uint64_t elems) {
    switch (type) {
        case ORE_T_F32:  return (size_t) elems * 4u;
        case ORE_T_F16:  return (size_t) elems * 2u;
        case ORE_T_Q8_0: return (size_t) (elems / 32u) * 34u;
        case ORE_T_Q4_K: return (size_t) (elems / 256u) * 144u;
        case ORE_T_Q3_K: return (size_t) (elems / 256u) * 110u;
        case ORE_T_Q6_K: return (size_t) (elems / 256u) * 210u;
        default:         abort();
    }
}

static void tl_add(tlist * tl, const char * name, uint32_t type, uint32_t nd, uint64_t d0, uint64_t d1, uint64_t d2,
                   uint64_t d3, float level, float spread) {
    if (tl->n == tl->cap) {
        tl->cap = tl->cap ? tl->cap * 2 : 256;
        tl->t   = (tdesc *) realloc(tl->t, (size_t) tl->cap * sizeof(tdesc));
        if (!tl->t) abort();
    }
    tdesc * t = &tl->t[tl->n++];
    memset(t, 0, sizeof(*t));
    snprintf(t->name, sizeof(t->name), "%s", name);
    t->type    = type;
    t->nd      = nd;
    t->dims[0] = d0; t->dims[1] = d1; t->dims[2] = d2; t->dims[3] = d3;
    uint64_t el = 1;
    for (uint32_t i = 0; i < nd; ++i) el *= t->dims[i];
    t->bytes  = tensor_bytes(type, el);
    t->level  = level;
    t->spread = spread;
}

static int write_gguf_stream(const char * path, const bbuf * kv, uint64_t n_kv, const tlist * tl, size_t align) {
    bbuf hdr = { NULL, 0, 0 };
    bb_put(&hdr, "GGUF", 4);
    bb_u32(&hdr, 3);
    bb_u64(&hdr, (uint64_t) tl->n);
    bb_u64(&hdr, n_kv);
    bb_put(&hdr, kv->p, kv->n);

    uint64_t off = 0;
    for (int i = 0; i < tl->n; ++i) {
        const tdesc * t = &tl->t[i];
        bb_str(&hdr, t->name);
        bb_u32(&hdr, t->nd);
        for (uint32_t d = 0; d < t->nd; ++d) bb_u64(&hdr, t->dims[d]);
        bb_u32(&hdr, t->type);
        bb_u64(&hdr, off);
        off = align_up((size_t) off + t->bytes, align);
    }
    const size_t pad0 = align_up(hdr.n, align) - hdr.n;
    if (pad0) bb_put(&hdr, NULL, pad0);

    FILE * f = fopen(path, "wb");
    if (!f) { free(hdr.p); return 0; }
    if (fwrite(hdr.p, 1, hdr.n, f) != hdr.n) { fclose(f); free(hdr.p); return 0; }
    free(hdr.p);

    // Reusable tile filled once per dtype so multi-hundred-MB synthetic GGUFs write in <0.2s.
    size_t    max_b = 0;
    for (int i = 0; i < tl->n; ++i) if (tl->t[i].bytes > max_b) max_b = tl->t[i].bytes;
    const size_t chunk_cap = ORE_MIN(max_b, (size_t) (4u * 1024u * 1024u));
    uint8_t *    buf       = (uint8_t *) malloc(chunk_cap + align);
    if (!buf) abort();
    const uint8_t zeros[64] = { 0 };

    for (int i = 0; i < tl->n; ++i) {
        const tdesc * t   = &tl->t[i];
        size_t        rem = t->bytes;
        if (t->type == ORE_T_F32) {
            const size_t nf = ORE_MIN(rem, chunk_cap) / 4u;
            float *      fp = (float *) buf;
            for (size_t j = 0; j < nf; ++j) {
                fp[j] = t->level + t->spread * (((float) (rnd_u32() & 1023u) / 512.0f) - 1.0f);
            }
            while (rem > 0) {
                const size_t w = ORE_MIN(rem, nf * 4u);
                if (fwrite(buf, 1, w, f) != w) { fclose(f); free(buf); return 0; }
                rem -= w;
            }
        } else {
            const size_t bs = (t->type == ORE_T_Q8_0) ? 34u : (t->type == ORE_T_Q3_K) ? 110u
                            : (t->type == ORE_T_Q6_K) ? 210u : 144u;
            const size_t nb = ORE_MAX((size_t) 1u, (chunk_cap / bs));
            const size_t tb = nb * bs;
            const uint16_t d16 = ore_f32_to_f16(t->spread > 0.0f ? t->spread * 0.01f : 1e-4f);
            for (size_t b = 0; b < nb; ++b) {
                uint8_t * p = buf + b * bs;
                for (size_t k = 0; k < bs; ++k) p[k] = (uint8_t) ((b * 31u + k * 17u + (size_t) i) & 0x7fu);
                if (t->type == ORE_T_Q8_0) memcpy(p, &d16, 2);
                else if (t->type == ORE_T_Q3_K) memcpy(p + 108, &d16, 2);
                else if (t->type == ORE_T_Q6_K) memcpy(p + 208, &d16, 2);
                else { memcpy(p, &d16, 2); memcpy(p + 2, &d16, 2); }
            }
            while (rem > 0) {
                const size_t w = ORE_MIN(rem, tb);
                if (fwrite(buf, 1, w, f) != w) { fclose(f); free(buf); return 0; }
                rem -= w;
            }
        }
        const size_t pad = align_up(t->bytes, align) - t->bytes;
        if (pad && fwrite(zeros, 1, pad, f) != pad) { fclose(f); free(buf); return 0; }
    }
    free(buf);
    return fclose(f) == 0;
}

// ---- ORLORA01 generator for all encoder layers of a model ------------------

typedef struct {
    uint16_t sec, layer, slot, rank;
    uint32_t in_dim, out_dim;
    float    scale;
} ad_entry;

static uint8_t * make_all_layer_orlora(uint32_t arch, const uint8_t base_sha[32], const ad_entry * es, int n,
                                       size_t * out_sz) {
    const size_t ds = align_up(96u + (size_t) n * 40u, 64u);
    uint64_t *   ao = (uint64_t *) calloc((size_t) n, sizeof(uint64_t));
    uint64_t *   bo = (uint64_t *) calloc((size_t) n, sizeof(uint64_t));
    uint64_t     cur = 0;
    for (int i = 0; i < n; ++i) {
        ao[i] = cur;
        cur += align_up((size_t) es[i].rank * (size_t) es[i].in_dim * 2u, 64u);
        bo[i] = cur;
        cur += align_up((size_t) es[i].out_dim * (size_t) es[i].rank * 2u, 64u);
    }
    const size_t total = ds + (size_t) cur;
    uint8_t *    buf   = (uint8_t *) calloc(1, total);
    if (!buf) abort();
    memcpy(buf, "ORLORA01", 8);
    const uint32_t ver = 1u, flags = ORE_ADDON_FLAG_CRC32, dtype = ORE_ADDON_F16, ne = (uint32_t) n;
    memcpy(buf + 8, &ver, 4);
    memcpy(buf + 12, &flags, 4);
    memcpy(buf + 16, &arch, 4);
    memcpy(buf + 20, &dtype, 4);
    memcpy(buf + 24, &ne, 4);
    memcpy(buf + 40, base_sha, 32);
    memcpy(buf + 72, &cur, 8);

    const uint16_t h1 = ore_f32_to_f16(0.01f);
    const uint16_t h2 = ore_f32_to_f16(-0.01f);
    for (int i = 0; i < n; ++i) {
        uint8_t * ent = buf + 96u + (size_t) i * 40u;
        memcpy(ent + 0, &es[i].sec, 2);
        memcpy(ent + 2, &es[i].layer, 2);
        memcpy(ent + 4, &es[i].slot, 2);
        memcpy(ent + 6, &es[i].rank, 2);
        memcpy(ent + 8, &es[i].in_dim, 4);
        memcpy(ent + 12, &es[i].out_dim, 4);
        memcpy(ent + 16, &es[i].scale, 4);
        memcpy(ent + 24, &ao[i], 8);
        memcpy(ent + 32, &bo[i], 8);
        uint16_t * ap = (uint16_t *) (buf + ds + (size_t) ao[i]);
        uint16_t * bp = (uint16_t *) (buf + ds + (size_t) bo[i]);
        const size_t na = (size_t) es[i].rank * (size_t) es[i].in_dim;
        const size_t nb = (size_t) es[i].out_dim * (size_t) es[i].rank;
        for (size_t j = 0; j < na; ++j) ap[j] = ((j + (size_t) i) & 1u) ? h1 : h2;
        for (size_t j = 0; j < nb; ++j) bp[j] = ((j + (size_t) i) & 1u) ? h2 : h1;
    }
    const uint32_t dcrc = crc32_ieee(buf + ds, (size_t) cur);
    memcpy(buf + 32, &dcrc, 4);
    uint8_t * tmp = (uint8_t *) malloc(ds - 4u);
    memcpy(tmp, buf, 36u);
    memcpy(tmp + 36u, buf + 40u, ds - 40u);
    const uint32_t hcrc = crc32_ieee(tmp, ds - 4u);
    free(tmp);
    memcpy(buf + 36, &hcrc, 4);
    free(ao);
    free(bo);
    *out_sz = total;
    return buf;
}

// ---- Synthetic model builders (production widths) --------------------------

static int build_synth_scribe(const char * path, int n_layers) {
    const int ch = 256, d = 1024, heads = 8, hd = 128, wide = 4096, taps = 9;
    const int ww = 1024, wh = 8, wkv = 4, whd = 128, wwide = 4096, writers = 2, words = 256;
    const uint32_t wt = ORE_T_Q3_K, half = ORE_T_Q4_K;
    tlist tl = { 0 };
    tl_add(&tl, "enc.pre_encode.conv.0.weight", ORE_T_F32, 4, 3, 3, 1, (uint64_t) ch, 0.0f, 0.2f);
    tl_add(&tl, "enc.pre_encode.conv.0.bias", ORE_T_F32, 1, (uint64_t) ch, 0, 0, 0, 0.0f, 0.05f);
    for (int i = 0; i < 2; ++i) {
        char nm[64];
        snprintf(nm, sizeof(nm), "enc.pre_encode.conv.%d.weight", 2 + 3 * i);
        tl_add(&tl, nm, ORE_T_F32, 4, 3, 3, 1, (uint64_t) ch, 0.0f, 0.2f);
        snprintf(nm, sizeof(nm), "enc.pre_encode.conv.%d.bias", 2 + 3 * i);
        tl_add(&tl, nm, ORE_T_F32, 1, (uint64_t) ch, 0, 0, 0, 0.0f, 0.05f);
        snprintf(nm, sizeof(nm), "enc.pre_encode.conv.%d.weight", 3 + 3 * i);
        tl_add(&tl, nm, ORE_T_F32, 4, 1, 1, (uint64_t) ch, (uint64_t) ch, 0.0f, 0.1f);
        snprintf(nm, sizeof(nm), "enc.pre_encode.conv.%d.bias", 3 + 3 * i);
        tl_add(&tl, nm, ORE_T_F32, 1, (uint64_t) ch, 0, 0, 0, 0.0f, 0.05f);
    }
    tl_add(&tl, "enc.pre_encode.out.weight", wt, 2, (uint64_t) (16 * ch), (uint64_t) d, 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "enc.pre_encode.out.bias", ORE_T_F32, 1, (uint64_t) d, 0, 0, 0, 0.0f, 0.05f);
    for (int l = 0; l < n_layers; ++l) {
        char n[80];
#define SL(s, t, k, o, b) do { \
    snprintf(n, sizeof(n), "enc.blocks.%d." s ".weight", l); tl_add(&tl, n, (t), 2, (uint64_t) (k), (uint64_t) (o), 0, 0, 0.0f, 0.1f); \
    if (b) { snprintf(n, sizeof(n), "enc.blocks.%d." s ".bias", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) (o), 0, 0, 0, 0.0f, 0.02f); } \
} while (0)
        snprintf(n, sizeof(n), "enc.blocks.%d.norm_ff1.weight", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) d, 0, 0, 0, 1.0f, 0.05f);
        SL("ff1.gate_proj", wt, d, wide, 1); SL("ff1.up_proj", wt, d, wide, 1); SL("ff1.down_proj", wt, wide, d, 1);
        snprintf(n, sizeof(n), "enc.blocks.%d.norm_attn.weight", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) d, 0, 0, 0, 1.0f, 0.05f);
        SL("attn.linear_q", wt, d, heads * hd, 0); SL("attn.linear_k", wt, d, heads * hd, 0);
        SL("attn.linear_v", wt, d, heads * hd, 0); SL("attn.linear_out", half, heads * hd, d, 1);
        snprintf(n, sizeof(n), "enc.blocks.%d.attn.q_norm.weight", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) hd, 0, 0, 0, 1.0f, 0.05f);
        snprintf(n, sizeof(n), "enc.blocks.%d.attn.k_norm.weight", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) hd, 0, 0, 0, 1.0f, 0.05f);
        snprintf(n, sizeof(n), "enc.blocks.%d.norm_conv.weight", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) d, 0, 0, 0, 1.0f, 0.05f);
        SL("conv.pointwise1", wt, d, 2 * d, 1);
        snprintf(n, sizeof(n), "enc.blocks.%d.conv.depthwise.weight", l); tl_add(&tl, n, ORE_T_F32, 3, (uint64_t) taps, 1, (uint64_t) d, 0, 0.0f, 0.2f);
        snprintf(n, sizeof(n), "enc.blocks.%d.conv.depthwise.bias", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) d, 0, 0, 0, 0.0f, 0.02f);
        snprintf(n, sizeof(n), "enc.blocks.%d.conv.bn.weight", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) d, 0, 0, 0, 1.0f, 0.05f);
        snprintf(n, sizeof(n), "enc.blocks.%d.conv.bn.bias", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) d, 0, 0, 0, 0.0f, 0.02f);
        snprintf(n, sizeof(n), "enc.blocks.%d.conv.bn.running_mean", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) d, 0, 0, 0, 0.0f, 0.02f);
        snprintf(n, sizeof(n), "enc.blocks.%d.conv.bn.running_var", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) d, 0, 0, 0, 1.0f, 0.02f);
        SL("conv.pointwise2", wt, d, d, 1);
        snprintf(n, sizeof(n), "enc.blocks.%d.norm_ff2.weight", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) d, 0, 0, 0, 1.0f, 0.05f);
        SL("ff2.gate_proj", wt, d, wide, 1); SL("ff2.up_proj", wt, d, wide, 1); SL("ff2.down_proj", wt, wide, d, 1);
#undef SL
    }
    tl_add(&tl, "enc.final_norm.weight", ORE_T_F32, 1, (uint64_t) d, 0, 0, 0, 1.0f, 0.05f);
    tl_add(&tl, "enc_dec_proj.weight", wt, 2, (uint64_t) d, (uint64_t) ww, 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "dec.embed.token.weight", ORE_T_Q6_K, 2, (uint64_t) ww, (uint64_t) words, 0, 0, 0.0f, 0.05f);
    for (int l = 0; l < writers; ++l) {
        char n[80];
        const int a = wh * whd, kv = wkv * whd;
#define DL(s, t, k, o) do { snprintf(n, sizeof(n), "dec.blocks.%d." s ".weight", l); tl_add(&tl, n, (t), 2, (uint64_t) (k), (uint64_t) (o), 0, 0, 0.0f, 0.1f); } while (0)
        snprintf(n, sizeof(n), "dec.blocks.%d.norm_self.weight", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) ww, 0, 0, 0, 1.0f, 0.05f);
        DL("self_attn.q", wt, ww, a); DL("self_attn.k", wt, ww, kv); DL("self_attn.v", wt, ww, kv); DL("self_attn.out", half, a, ww);
        snprintf(n, sizeof(n), "dec.blocks.%d.self_attn.q_norm.weight", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) whd, 0, 0, 0, 1.0f, 0.05f);
        snprintf(n, sizeof(n), "dec.blocks.%d.self_attn.k_norm.weight", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) whd, 0, 0, 0, 1.0f, 0.05f);
        snprintf(n, sizeof(n), "dec.blocks.%d.norm_cross.weight", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) ww, 0, 0, 0, 1.0f, 0.05f);
        DL("cross_attn.q", wt, ww, a); DL("cross_attn.k", wt, ww, a); DL("cross_attn.v", wt, ww, a); DL("cross_attn.out", half, a, ww);
        snprintf(n, sizeof(n), "dec.blocks.%d.cross_attn.q_norm.weight", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) whd, 0, 0, 0, 1.0f, 0.05f);
        snprintf(n, sizeof(n), "dec.blocks.%d.cross_attn.k_norm.weight", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) whd, 0, 0, 0, 1.0f, 0.05f);
        snprintf(n, sizeof(n), "dec.blocks.%d.norm_ff.weight", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) ww, 0, 0, 0, 1.0f, 0.05f);
        DL("ffn.gate_proj", wt, ww, wwide); DL("ffn.up_proj", wt, ww, wwide); DL("ffn.down_proj", wt, wwide, ww);
#undef DL
    }
    tl_add(&tl, "dec.final_norm.weight", ORE_T_F32, 1, (uint64_t) ww, 0, 0, 0, 1.0f, 0.05f);

    bbuf kv = { 0 }; uint64_t nkv = 0;
#define KVS(k, v) do { bb_str(&kv, (k)); bb_u32(&kv, 8); bb_str(&kv, (v)); ++nkv; } while (0)
#define KVU(k, v) do { bb_str(&kv, (k)); bb_u32(&kv, 4); bb_u32(&kv, (uint32_t) (v)); ++nkv; } while (0)
#define KVF(k, v) do { bb_str(&kv, (k)); bb_u32(&kv, 6); bb_f32(&kv, (float) (v)); ++nkv; } while (0)
    KVS("general.architecture", "cohere_v2"); KVU("general.alignment", 32);
    KVU("stt.frontend.num_mels", 128); KVU("stt.frontend.sample_rate", 16000);
    KVU("stt.frontend.n_fft", 512); KVU("stt.frontend.win_length", 400); KVU("stt.frontend.hop_length", 160);
    KVF("stt.frontend.pre_emphasis", 0.97f); KVF("stt.frontend.f_min", 0.0f); KVF("stt.frontend.f_max", 8000.0f);
    KVU("stt.cohere_v2.encoder.n_layers", n_layers); KVU("stt.cohere_v2.encoder.d_model", d);
    KVU("stt.cohere_v2.encoder.n_heads", heads); KVU("stt.cohere_v2.encoder.head_dim", hd);
    KVS("stt.cohere_v2.encoder.ffn_act", "swiglu_silu"); KVF("stt.cohere_v2.encoder.ffn_residual_scale", 0.5f);
    KVS("stt.cohere_v2.encoder.norm", "rms_norm"); KVF("stt.cohere_v2.encoder.rms_norm_eps", 1e-6f);
    KVF("stt.cohere_v2.encoder.rope_theta", 10000.0f); KVS("stt.cohere_v2.encoder.rope_style", "neox");
    KVU("stt.cohere_v2.encoder.conv_kernel", taps); KVS("stt.cohere_v2.encoder.conv_act", "silu");
    KVU("stt.cohere_v2.encoder.subsampling_factor", 8); KVU("stt.cohere_v2.encoder.subsampling_channels", ch);
    KVS("stt.cohere_v2.encoder.subsampling_act", "silu");
    KVU("stt.cohere_v2.decoder.n_layers", writers); KVU("stt.cohere_v2.decoder.d_model", ww);
    KVU("stt.cohere_v2.decoder.n_heads", wh); KVU("stt.cohere_v2.decoder.n_kv_heads", wkv);
    KVU("stt.cohere_v2.decoder.cross_n_heads", wh); KVU("stt.cohere_v2.decoder.head_dim", whd);
    KVS("stt.cohere_v2.decoder.ffn_act", "swiglu_silu"); KVF("stt.cohere_v2.decoder.rms_norm_eps", 1e-6f);
    KVF("stt.cohere_v2.decoder.rope_theta", 10000.0f); KVS("stt.cohere_v2.decoder.rope_style", "neox");
    KVU("stt.cohere_v2.generation.max_length", 16);
    {
        const uint32_t prefix[4] = { 9, 7, 4, 5 }, style[2] = { 6, 8 }, lang[2] = { 10, 11 };
        bb_str(&kv, "stt.cohere_v2.prompt.prefix_token_ids"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, 4); bb_put(&kv, prefix, 16); ++nkv;
        bb_str(&kv, "stt.cohere_v2.prompt.transcript_style_token_ids"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, 2); bb_put(&kv, style, 8); ++nkv;
        bb_str(&kv, "stt.cohere_v2.prompt.language_token_ids"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, 2); bb_put(&kv, lang, 8); ++nkv;
    }
    KVU("stt.cohere_v2.prompt.auto_language_token_id", 2);
    bb_str(&kv, "stt.cohere_v2.prompt.languages"); bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, 2); bb_str(&kv, "en"); bb_str(&kv, "fr"); ++nkv;
    KVU("tokenizer.ggml.eos_token_id", 3);
    bb_str(&kv, "tokenizer.ggml.tokens"); bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, (uint64_t) words); ++nkv;
    for (int i = 0; i < words; ++i) {
        char s[16];
        if (i == 0) snprintf(s, sizeof(s), "<unk>");
        else if (i < 12) snprintf(s, sizeof(s), "<|p%d|>", i);
        else snprintf(s, sizeof(s), "w%d", i);
        bb_str(&kv, s);
    }
    bb_str(&kv, "tokenizer.ggml.token_type"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, (uint64_t) words); ++nkv;
    for (int i = 0; i < words; ++i) bb_u32(&kv, i == 0 ? 2u : i < 12 ? 3u : 1u);
#undef KVS
#undef KVU
#undef KVF
    const int ok = write_gguf_stream(path, &kv, nkv, &tl, 32u);
    free(kv.p);
    free(tl.t);
    return ok;
}

static int build_synth_ear(const char * path, int full) {
    const int width = 512, hidden = 512, pieces = 256, c1 = 16, c2 = 64, c3 = 128, mid = 384;
    const int d[3] = { 1024, 1280, 1024 }, up[3] = { 4096, 3840, 4096 }, pair[3] = { 1, 2, 1 }, taps[3] = { 15, 7, 15 };
    const int nl[3] = { full ? 7 : 3, full ? 12 : 6, full ? 6 : 3 };
    const uint32_t wt = ORE_T_Q8_0;
    tlist tl = { 0 };
    tl_add(&tl, "mel.window", ORE_T_F32, 1, 320, 0, 0, 0, 0.5f, 0.1f);
    tl_add(&tl, "mel.fb", ORE_T_F32, 2, 161, 64, 0, 0, 0.05f, 0.02f);
    tl_add(&tl, "fe.c1.w", ORE_T_F32, 2, 9, (uint64_t) c1, 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "fe.c1.b", ORE_T_F32, 1, (uint64_t) c1, 0, 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "fe.c2.w", ORE_T_F32, 2, (uint64_t) (9 * c1), (uint64_t) c2, 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "fe.c2.b", ORE_T_F32, 1, (uint64_t) c2, 0, 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "fe.c3.w", ORE_T_F32, 2, (uint64_t) (9 * c2), (uint64_t) c3, 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "fe.c3.b", ORE_T_F32, 1, (uint64_t) c3, 0, 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "fe.cd.w", ORE_T_F32, 2, (uint64_t) c3, 9, 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "fe.cd.b", ORE_T_F32, 1, (uint64_t) c3, 0, 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "fe.cp1.w", ORE_T_F32, 2, (uint64_t) c3, (uint64_t) mid, 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "fe.cp1.b", ORE_T_F32, 1, (uint64_t) mid, 0, 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "fe.cp2.w", ORE_T_F32, 2, (uint64_t) mid, (uint64_t) c3, 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "fe.cp2.b", ORE_T_F32, 1, (uint64_t) c3, 0, 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "fe.out.w", wt, 2, (uint64_t) (15 * c3), (uint64_t) width, 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "fe.out.b", ORE_T_F32, 1, (uint64_t) width, 0, 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "lang.emb", ORE_T_F32, 2, 128, 2, 0, 0, 0.0f, 0.1f);
    int l = 0;
    for (int s = 0; s < 3; ++s) {
        char n[48];
        snprintf(n, sizeof(n), "s%d.proj", s); tl_add(&tl, n, wt, 2, (uint64_t) (width * pair[s]), (uint64_t) d[s], 0, 0, 0.0f, 0.1f);
        snprintf(n, sizeof(n), "s%d.back", s); tl_add(&tl, n, wt, 2, (uint64_t) d[s], (uint64_t) (width * pair[s]), 0, 0, 0.0f, 0.1f);
        snprintf(n, sizeof(n), "s%d.rs", s);   tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) (nl[s] + 1), 0, 0, 0, 0.5f, 0.02f);
        snprintf(n, sizeof(n), "s%d.in", s);   tl_add(&tl, n, ORE_T_F32, 1, 1, 0, 0, 0, 0.7f, 0.0f);
        for (int i = 0; i < nl[s]; ++i, ++l) {
#define EL(p, k, o) do { \
    snprintf(n, sizeof(n), "l%d." p ".w", l); tl_add(&tl, n, wt, 2, (uint64_t) (k), (uint64_t) (o), 0, 0, 0.0f, 0.1f); \
    snprintf(n, sizeof(n), "l%d." p ".b", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) (o), 0, 0, 0, 0.0f, 0.02f); \
} while (0)
            EL("ff1a", d[s], up[s]); EL("ff1b", up[s], d[s]);
            EL("ff2a", d[s], up[s]); EL("ff2b", up[s], d[s]);
            EL("qk", d[s], 2 * d[s]); EL("vg", d[s], 3 * d[s]); EL("ao", d[s], d[s]);
            EL("ca", d[s], 2 * d[s]); EL("cb", d[s], d[s]);
            snprintf(n, sizeof(n), "l%d.an", l);   tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) d[s], 0, 0, 0, 1.0f, 0.05f);
            snprintf(n, sizeof(n), "l%d.no", l);   tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) d[s], 0, 0, 0, 1.0f, 0.05f);
            snprintf(n, sizeof(n), "l%d.wm", l);   tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) d[s], 0, 0, 0, 0.0f, 0.05f);
            snprintf(n, sizeof(n), "l%d.dw.w", l); tl_add(&tl, n, ORE_T_F32, 2, (uint64_t) d[s], (uint64_t) taps[s], 0, 0, 0.0f, 0.1f);
            snprintf(n, sizeof(n), "l%d.dw.b", l); tl_add(&tl, n, ORE_T_F32, 1, (uint64_t) d[s], 0, 0, 0, 0.0f, 0.02f);
#undef EL
        }
    }
    tl_add(&tl, "out.norm", ORE_T_F32, 1, 2, 0, 0, 0, 0.9f, 0.0f);
    tl_add(&tl, "fuse.a.w", wt, 2, (uint64_t) width, (uint64_t) (2 * width), 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "fuse.a.b", ORE_T_F32, 1, (uint64_t) (2 * width), 0, 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "fuse.a.lang", ORE_T_F32, 2, 128, (uint64_t) (2 * width), 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "fuse.b.w", wt, 2, (uint64_t) (2 * width), (uint64_t) width, 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "fuse.b.b", ORE_T_F32, 1, (uint64_t) width, 0, 0, 0, 0.0f, 0.02f);
    const int v = pieces + 1;
    tl_add(&tl, "e2e.embed", ORE_T_F32, 2, (uint64_t) hidden, (uint64_t) v, 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "e2e.wx", ORE_T_F32, 2, (uint64_t) hidden, (uint64_t) (4 * hidden), 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "e2e.wh", ORE_T_F32, 2, (uint64_t) hidden, (uint64_t) (4 * hidden), 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "e2e.wb", ORE_T_F32, 1, (uint64_t) (4 * hidden), 0, 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "e2e.pred.w", ORE_T_F32, 2, (uint64_t) hidden, (uint64_t) hidden, 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "e2e.pred.b", ORE_T_F32, 1, (uint64_t) hidden, 0, 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "e2e.enc.w", ORE_T_F32, 2, (uint64_t) width, (uint64_t) hidden, 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "e2e.enc.b", ORE_T_F32, 1, (uint64_t) hidden, 0, 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "e2e.out.w", ORE_T_F32, 2, (uint64_t) hidden, (uint64_t) v, 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "e2e.out.b", ORE_T_F32, 1, (uint64_t) v, 0, 0, 0, 0.0f, 0.02f);

    bbuf kv = { 0 };
    bb_str(&kv, "general.architecture"); bb_u32(&kv, 8); bb_str(&kv, "zapformer-rnnt");
    bb_str(&kv, "general.alignment");    bb_u32(&kv, 4); bb_u32(&kv, 64);
    bb_str(&kv, "e2e.pieces");           bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, (uint64_t) pieces);
    for (int i = 0; i < pieces; ++i) {
        char s[16];
        if (i == 0) snprintf(s, sizeof(s), "<unk>");
        else if (i == 1) snprintf(s, sizeof(s), "<s>");
        else snprintf(s, sizeof(s), "p%d", i);
        bb_str(&kv, s);
    }
    bb_str(&kv, "e2e.types"); bb_u32(&kv, 9); bb_u32(&kv, 5); bb_u64(&kv, (uint64_t) pieces);
    for (int i = 0; i < pieces; ++i) bb_u32(&kv, i == 0 ? 2u : i == 1 ? 3u : 1u);
    const int ok = write_gguf_stream(path, &kv, 4, &tl, 64u);
    free(kv.p);
    free(tl.t);
    return ok;
}

static int build_synth_voice(const char * path, int n_layers) {
    const int D = 1024, NH = 8, DFF = 4096, KK = 9, NMEL = 128, SC = 256, PH = 64, JH = 64, PV = 8, ND = 2;
    const uint32_t wt = ORE_T_Q8_0;
    tlist tl = { 0 };
    tl_add(&tl, "enc.pre_encode.conv.0.weight", ORE_T_F32, 4, 3, 3, 1, (uint64_t) SC, 0.0f, 0.1f);
    tl_add(&tl, "enc.pre_encode.conv.0.bias", ORE_T_F32, 1, (uint64_t) SC, 0, 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "enc.pre_encode.conv.2.weight", ORE_T_F32, 4, 3, 3, 1, (uint64_t) SC, 0.0f, 0.1f);
    tl_add(&tl, "enc.pre_encode.conv.2.bias", ORE_T_F32, 1, (uint64_t) SC, 0, 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "enc.pre_encode.conv.3.weight", ORE_T_F32, 4, 1, 1, (uint64_t) SC, (uint64_t) SC, 0.0f, 0.1f);
    tl_add(&tl, "enc.pre_encode.conv.3.bias", ORE_T_F32, 1, (uint64_t) SC, 0, 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "enc.pre_encode.conv.5.weight", ORE_T_F32, 4, 3, 3, 1, (uint64_t) SC, 0.0f, 0.1f);
    tl_add(&tl, "enc.pre_encode.conv.5.bias", ORE_T_F32, 1, (uint64_t) SC, 0, 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "enc.pre_encode.conv.6.weight", ORE_T_F32, 4, 1, 1, (uint64_t) SC, (uint64_t) SC, 0.0f, 0.1f);
    tl_add(&tl, "enc.pre_encode.conv.6.bias", ORE_T_F32, 1, (uint64_t) SC, 0, 0, 0, 0.0f, 0.02f);
    tl_add(&tl, "enc.pre_encode.out.weight", wt, 2, (uint64_t) (SC * (NMEL / 8)), (uint64_t) D, 0, 0, 0.0f, 0.1f);
    tl_add(&tl, "enc.pre_encode.out.bias", ORE_T_F32, 1, (uint64_t) D, 0, 0, 0, 0.0f, 0.02f);
    for (int l = 0; l < n_layers; ++l) {
        char n[96];
#define BN(s) (snprintf(n, sizeof(n), "enc.blocks.%d." s, l), n)
        tl_add(&tl, BN("norm_ff1.weight"), ORE_T_F32, 1, (uint64_t) D, 0, 0, 0, 1.0f, 0.02f);
        tl_add(&tl, BN("norm_ff1.bias"), ORE_T_F32, 1, (uint64_t) D, 0, 0, 0, 0.0f, 0.01f);
        tl_add(&tl, BN("ff1.linear1.weight"), wt, 2, (uint64_t) D, (uint64_t) DFF, 0, 0, 0.0f, 0.1f);
        tl_add(&tl, BN("ff1.linear2.weight"), wt, 2, (uint64_t) DFF, (uint64_t) D, 0, 0, 0.0f, 0.1f);
        tl_add(&tl, BN("norm_attn.weight"), ORE_T_F32, 1, (uint64_t) D, 0, 0, 0, 1.0f, 0.02f);
        tl_add(&tl, BN("norm_attn.bias"), ORE_T_F32, 1, (uint64_t) D, 0, 0, 0, 0.0f, 0.01f);
        tl_add(&tl, BN("attn.linear_q.weight"), wt, 2, (uint64_t) D, (uint64_t) D, 0, 0, 0.0f, 0.1f);
        tl_add(&tl, BN("attn.linear_k.weight"), wt, 2, (uint64_t) D, (uint64_t) D, 0, 0, 0.0f, 0.1f);
        tl_add(&tl, BN("attn.linear_v.weight"), wt, 2, (uint64_t) D, (uint64_t) D, 0, 0, 0.0f, 0.1f);
        tl_add(&tl, BN("attn.linear_out.weight"), wt, 2, (uint64_t) D, (uint64_t) D, 0, 0, 0.0f, 0.1f);
        tl_add(&tl, BN("attn.linear_pos.weight"), wt, 2, (uint64_t) D, (uint64_t) D, 0, 0, 0.0f, 0.1f);
        tl_add(&tl, BN("attn.pos_bias_u"), ORE_T_F32, 2, (uint64_t) (D / NH), (uint64_t) NH, 0, 0, 0.0f, 0.02f);
        tl_add(&tl, BN("attn.pos_bias_v"), ORE_T_F32, 2, (uint64_t) (D / NH), (uint64_t) NH, 0, 0, 0.0f, 0.02f);
        tl_add(&tl, BN("norm_conv.weight"), ORE_T_F32, 1, (uint64_t) D, 0, 0, 0, 1.0f, 0.02f);
        tl_add(&tl, BN("norm_conv.bias"), ORE_T_F32, 1, (uint64_t) D, 0, 0, 0, 0.0f, 0.01f);
        tl_add(&tl, BN("conv.pointwise1.weight"), wt, 3, 1, (uint64_t) D, (uint64_t) (2 * D), 0, 0.0f, 0.1f);
        tl_add(&tl, BN("conv.pointwise2.weight"), wt, 3, 1, (uint64_t) D, (uint64_t) D, 0, 0.0f, 0.1f);
        tl_add(&tl, BN("conv.depthwise.weight"), ORE_T_F32, 3, (uint64_t) KK, 1, (uint64_t) D, 0, 0.0f, 0.1f);
        tl_add(&tl, BN("conv.bn.weight"), ORE_T_F32, 1, (uint64_t) D, 0, 0, 0, 1.0f, 0.02f);
        tl_add(&tl, BN("conv.bn.bias"), ORE_T_F32, 1, (uint64_t) D, 0, 0, 0, 0.0f, 0.01f);
        tl_add(&tl, BN("conv.bn.running_mean"), ORE_T_F32, 1, (uint64_t) D, 0, 0, 0, 0.0f, 0.01f);
        tl_add(&tl, BN("conv.bn.running_var"), ORE_T_F32, 1, (uint64_t) D, 0, 0, 0, 1.0f, 0.01f);
        tl_add(&tl, BN("norm_ff2.weight"), ORE_T_F32, 1, (uint64_t) D, 0, 0, 0, 1.0f, 0.02f);
        tl_add(&tl, BN("norm_ff2.bias"), ORE_T_F32, 1, (uint64_t) D, 0, 0, 0, 0.0f, 0.01f);
        tl_add(&tl, BN("ff2.linear1.weight"), wt, 2, (uint64_t) D, (uint64_t) DFF, 0, 0, 0.0f, 0.1f);
        tl_add(&tl, BN("ff2.linear2.weight"), wt, 2, (uint64_t) DFF, (uint64_t) D, 0, 0, 0.0f, 0.1f);
        tl_add(&tl, BN("norm_out.weight"), ORE_T_F32, 1, (uint64_t) D, 0, 0, 0, 1.0f, 0.02f);
        tl_add(&tl, BN("norm_out.bias"), ORE_T_F32, 1, (uint64_t) D, 0, 0, 0, 0.0f, 0.01f);
#undef BN
    }
    tl_add(&tl, "pred.embed.weight", ORE_T_F32, 2, (uint64_t) PH, (uint64_t) PV, 0, 0, 0.0f, 0.05f);
    tl_add(&tl, "pred.lstm.0.Wx", ORE_T_F32, 2, (uint64_t) PH, (uint64_t) (4 * PH), 0, 0, 0.0f, 0.05f);
    tl_add(&tl, "pred.lstm.0.Wh", ORE_T_F32, 2, (uint64_t) PH, (uint64_t) (4 * PH), 0, 0, 0.0f, 0.05f);
    tl_add(&tl, "pred.lstm.0.bias", ORE_T_F32, 1, (uint64_t) (4 * PH), 0, 0, 0, 0.0f, 0.01f);
    tl_add(&tl, "joint.enc.weight", ORE_T_F32, 2, (uint64_t) D, (uint64_t) JH, 0, 0, 0.0f, 0.05f);
    tl_add(&tl, "joint.enc.bias", ORE_T_F32, 1, (uint64_t) JH, 0, 0, 0, 0.0f, 0.01f);
    tl_add(&tl, "joint.pred.weight", ORE_T_F32, 2, (uint64_t) PH, (uint64_t) JH, 0, 0, 0.0f, 0.05f);
    tl_add(&tl, "joint.pred.bias", ORE_T_F32, 1, (uint64_t) JH, 0, 0, 0, 0.0f, 0.01f);
    tl_add(&tl, "joint.out.weight", ORE_T_F32, 2, (uint64_t) JH, (uint64_t) (PV + ND), 0, 0, 0.0f, 0.05f);
    tl_add(&tl, "joint.out.bias", ORE_T_F32, 1, (uint64_t) (PV + ND), 0, 0, 0, 0.0f, 0.01f);

    bbuf kv = { 0 }; uint64_t nkv = 0;
#define KVS(k, v) do { bb_str(&kv, (k)); bb_u32(&kv, 8); bb_str(&kv, (v)); ++nkv; } while (0)
#define KVU(k, v) do { bb_str(&kv, (k)); bb_u32(&kv, 4); bb_u32(&kv, (uint32_t) (v)); ++nkv; } while (0)
#define KVI(k, v) do { bb_str(&kv, (k)); bb_u32(&kv, 5); bb_i32(&kv, (int32_t) (v)); ++nkv; } while (0)
#define KVF(k, v) do { bb_str(&kv, (k)); bb_u32(&kv, 6); bb_f32(&kv, (float) (v)); ++nkv; } while (0)
#define KVB(k, v) do { bb_str(&kv, (k)); bb_u32(&kv, 7); bb_u8(&kv, (v) ? 1u : 0u); ++nkv; } while (0)
    KVS("general.architecture", "parakeet"); KVS("stt.parakeet.head_kind", "tdt");
    KVS("stt.parakeet.encoder.att_context_style", "regular"); KVS("stt.parakeet.encoder.conv_norm_type", "batch_norm");
    KVS("stt.parakeet.joint.activation", "relu"); KVS("stt.frontend.type", "mel");
    KVS("stt.frontend.window", "hann"); KVS("stt.frontend.normalize", "per_feature");
    KVU("stt.parakeet.encoder.n_layers", n_layers); KVU("stt.parakeet.encoder.d_model", D);
    KVU("stt.parakeet.encoder.n_heads", NH); KVU("stt.parakeet.encoder.d_ff", DFF);
    KVU("stt.parakeet.encoder.conv_kernel", KK); KVU("stt.parakeet.encoder.subsampling_factor", 8);
    KVU("stt.parakeet.encoder.subsampling_channels", SC); KVB("stt.parakeet.encoder.use_bias", 0);
    KVB("stt.parakeet.encoder.xscaling", 0); KVI("stt.parakeet.encoder.att_context_left", -1);
    KVI("stt.parakeet.encoder.att_context_right", -1);
    KVU("stt.parakeet.predictor.hidden", PH); KVU("stt.parakeet.predictor.n_layers", 1);
    KVU("stt.parakeet.predictor.vocab", PV); KVU("stt.parakeet.joint.hidden", JH);
    KVU("stt.parakeet.joint.num_extra_outputs", ND); KVU("tokenizer.ggml.blank_token_id", PV - 1);
    KVU("stt.frontend.num_mels", NMEL); KVU("stt.frontend.sample_rate", 16000);
    KVU("stt.frontend.n_fft", 512); KVU("stt.frontend.win_length", 400); KVU("stt.frontend.hop_length", 160);
    KVF("stt.frontend.f_min", 0.0f); KVF("stt.frontend.f_max", 8000.0f);
    KVF("stt.frontend.pre_emphasis", 0.97f); KVF("stt.frontend.dither", 0.0f);
    bb_str(&kv, "stt.parakeet.tdt.durations"); bb_u32(&kv, 9); bb_u32(&kv, 4); bb_u64(&kv, ND); bb_u32(&kv, 0); bb_u32(&kv, 1); ++nkv;
    bb_str(&kv, "tokenizer.ggml.tokens"); bb_u32(&kv, 9); bb_u32(&kv, 8); bb_u64(&kv, PV);
    for (int i = 0; i < PV; ++i) { char s[16]; snprintf(s, sizeof(s), "t%d", i); bb_str(&kv, s); }
    ++nkv;
#undef KVS
#undef KVU
#undef KVI
#undef KVF
#undef KVB
    const int ok = write_gguf_stream(path, &kv, nkv, &tl, 32u);
    free(kv.p);
    free(tl.t);
    return ok;
}

// ---- Benchmark drivers -----------------------------------------------------

static void run_scribe_bench(const char * model_path, const char * scratch, int rank, int seconds, int reps,
                             int threads, int use_gpu, int full) {
    char tmp_path[512];
    int  cleanup = 0;
    if (!model_path) {
        snprintf(tmp_path, sizeof(tmp_path), "%s/addon_bench_scribe.gguf", scratch);
        if (!build_synth_scribe(tmp_path, full ? 48 : 8)) {
            fprintf(stderr, "failed to build synthetic scribe model\n");
            exit(1);
        }
        model_path = tmp_path;
        cleanup    = 1;
    }
    const char *       err = NULL;
    ore_scribe_model * m   = ore_scribe_model_open(model_path, &err);
    if (!m) { fprintf(stderr, "scribe open failed: %s\n", err ? err : "?"); exit(1); }
    ore_scribe_model_read_ahead(m);

    uint8_t sha[32];
    ore_scribe_model_base_hash(m, sha);
    ad_entry * es = (ad_entry *) calloc((size_t) m->n_layers * 10u, sizeof(ad_entry));
    int        ne = 0;
    const int  d  = m->width, a = m->heads * m->head;
    for (int l = 0; l < m->n_layers; ++l) {
        const int w1 = m->layers[l].ff1.wide, w2 = m->layers[l].ff2.wide;
        const struct { uint16_t sl; uint32_t k, o; } tab[10] = {
            { ORE_ADDON_ENC_FF1_UP,   (uint32_t) d,  (uint32_t) w1 },
            { ORE_ADDON_ENC_FF1_UP2,  (uint32_t) d,  (uint32_t) w1 },
            { ORE_ADDON_ENC_FF1_DOWN, (uint32_t) w1, (uint32_t) d  },
            { ORE_ADDON_ENC_ATT_Q,    (uint32_t) d,  (uint32_t) a  },
            { ORE_ADDON_ENC_ATT_K,    (uint32_t) d,  (uint32_t) a  },
            { ORE_ADDON_ENC_ATT_V,    (uint32_t) d,  (uint32_t) a  },
            { ORE_ADDON_ENC_ATT_OUT,  (uint32_t) a,  (uint32_t) d  },
            { ORE_ADDON_ENC_FF2_UP,   (uint32_t) d,  (uint32_t) w2 },
            { ORE_ADDON_ENC_FF2_UP2,  (uint32_t) d,  (uint32_t) w2 },
            { ORE_ADDON_ENC_FF2_DOWN, (uint32_t) w2, (uint32_t) d  },
        };
        for (int s = 0; s < 10; ++s) {
            es[ne].sec = ORE_ADDON_SEC_ENC; es[ne].layer = (uint16_t) l; es[ne].slot = tab[s].sl;
            es[ne].rank = (uint16_t) rank; es[ne].in_dim = tab[s].k; es[ne].out_dim = tab[s].o;
            es[ne].scale = 1.0f / (float) rank;
            ++ne;
        }
    }
    size_t    asz = 0;
    uint8_t * ab  = make_all_layer_orlora(ORE_ADDON_ARCH_SCRIBE, sha, es, ne, &asz);
    free(es);
    if (ore_scribe_model_load_addon_memory(m, ab, asz, &err) != ORE_OK) {
        fprintf(stderr, "scribe addon load failed: %s\n", err ? err : "?");
        exit(1);
    }

    ore_scribe * s = ore_scribe_open(m, threads);
    ore_scribe_set_gpu_enabled(s, use_gpu);
    const int n_samples = seconds * 16000;
    float *   clip      = make_clip(n_samples);

    // Warmup both OFF and ON.
    ore_scribe_set_addon(s, 0);
    ore_scribe_encode(s, clip, n_samples);
    ore_scribe_set_addon(s, 1);
    ore_scribe_encode(s, clip, n_samples);

    double off_ms[64], on_ms[64], d_ms[64];
    int    gpu_used = 0;
    for (int r = 0; r < reps; ++r) {
        const int order = r & 1;
        for (int step = 0; step < 2; ++step) {
            const int en = (step == order);
            ore_scribe_set_addon(s, en);
            if (ore_scribe_encode(s, clip, n_samples) != ORE_OK) { fprintf(stderr, "scribe encode failed\n"); exit(1); }
            ore_scribe_timings tm;
            ore_scribe_last_timings(s, &tm);
            gpu_used = tm.graphics;
            if (en) on_ms[r] = tm.encoder_ms;
            else off_ms[r] = tm.encoder_ms;
        }
        d_ms[r] = on_ms[r] - off_ms[r];
    }
    const double med_off = median_dbl(off_ms, reps);
    const double med_on  = median_dbl(on_ms, reps);
    const double med_d   = median_dbl(d_ms, reps);
    const double pct     = med_d * 100.0 / (med_off > 1e-9 ? med_off : 1.0);
    printf("scribe\tbackend=%s\tkernels=%s\tlayers=%d\tmatrices=%d\trank=%d\taddon_MB=%.2f\tclip=%ds\toff_ms=%.2f\ton_ms=%.2f\tdelta_ms=%.2f\toverhead_pct=%.2f%%\n",
           gpu_used ? "metal" : "cpu", s->k->name, m->n_layers, ne, rank, (double) asz / 1e6, seconds,
           med_off, med_on, med_d, pct);
    fflush(stdout);

    free(clip);
    free(ab);
    ore_scribe_close(s);
    ore_scribe_model_close(m);
    if (cleanup) remove(tmp_path);
}

static void run_ear_bench(const char * model_path, const char * scratch, int rank, int seconds, int reps,
                          int threads, int use_gpu, int full) {
    char tmp_path[512];
    int  cleanup = 0;
    if (!model_path) {
        snprintf(tmp_path, sizeof(tmp_path), "%s/addon_bench_ear.gguf", scratch);
        if (!build_synth_ear(tmp_path, full)) {
            fprintf(stderr, "failed to build synthetic ear model\n");
            exit(1);
        }
        model_path = tmp_path;
        cleanup    = 1;
    }
    const char *    err = NULL;
    ore_ear_model * m   = ore_ear_model_open(model_path, &err);
    if (!m) { fprintf(stderr, "ear open failed: %s\n", err ? err : "?"); exit(1); }
    ore_ear_model_read_ahead(m);

    uint8_t sha[32];
    ore_ear_model_base_hash(m, sha);
    ad_entry * es = (ad_entry *) calloc((size_t) m->n_layers * 9u, sizeof(ad_entry));
    int        ne = 0;
    for (int l = 0; l < m->n_layers; ++l) {
        const ear_layer * ly = &m->layers[l];
        const struct { uint16_t sl; const ear_lin * ln; } tab[9] = {
            { ORE_ADDON_ENC_FF1_UP,   &ly->ff1_up },
            { ORE_ADDON_ENC_FF1_DOWN, &ly->ff1_down },
            { ORE_ADDON_ENC_ATT_OUT,  &ly->att_out },
            { ORE_ADDON_ENC_FF2_UP,   &ly->ff2_up },
            { ORE_ADDON_ENC_FF2_DOWN, &ly->ff2_down },
            { ORE_ADDON_ENC_ATT_QK,   &ly->query_key },
            { ORE_ADDON_ENC_ATT_VG,   &ly->value_gate },
            { ORE_ADDON_ENC_CONV_IN,  &ly->conv_in },
            { ORE_ADDON_ENC_CONV_OUT, &ly->conv_out },
        };
        for (int s = 0; s < 9; ++s) {
            es[ne].sec = ORE_ADDON_SEC_ENC; es[ne].layer = (uint16_t) l; es[ne].slot = tab[s].sl;
            es[ne].rank = (uint16_t) rank;
            es[ne].in_dim = (uint32_t) tab[s].ln->w.dims[0];
            es[ne].out_dim = (uint32_t) tab[s].ln->w.dims[1];
            es[ne].scale = 1.0f / (float) rank;
            ++ne;
        }
    }
    size_t    asz = 0;
    uint8_t * ab  = make_all_layer_orlora(ORE_ADDON_ARCH_EAR, sha, es, ne, &asz);
    free(es);
    if (ore_ear_model_load_addon_memory(m, ab, asz, &err) != ORE_OK) {
        fprintf(stderr, "ear addon load failed: %s\n", err ? err : "?");
        exit(1);
    }

    ore_ear * e = ore_ear_open(m, threads);
    ore_ear_set_gpu_enabled(e, use_gpu);
    const int n_samples = seconds * 16000;
    float *   clip      = make_clip(n_samples);

    ore_ear_set_addon(e, 0);
    ore_ear_run(e, clip, n_samples);
    ore_ear_set_addon(e, 1);
    ore_ear_run(e, clip, n_samples);

    double off_ms[64], on_ms[64], d_ms[64];
    int    gpu_used = ore_ear_uses_gpu(e);
    for (int r = 0; r < reps; ++r) {
        const int order = r & 1;
        for (int step = 0; step < 2; ++step) {
            const int en = (step == order);
            ore_ear_set_addon(e, en);
            if (ore_ear_run(e, clip, n_samples) != ORE_OK) { fprintf(stderr, "ear run failed\n"); exit(1); }
            ore_ear_timings tm;
            ore_ear_last_timings(e, &tm);
            if (en) on_ms[r] = tm.encoder_ms;
            else off_ms[r] = tm.encoder_ms;
        }
        d_ms[r] = on_ms[r] - off_ms[r];
    }
    const double med_off = median_dbl(off_ms, reps);
    const double med_on  = median_dbl(on_ms, reps);
    const double med_d   = median_dbl(d_ms, reps);
    const double pct     = med_d * 100.0 / (med_off > 1e-9 ? med_off : 1.0);
    printf("ear\tbackend=%s\tkernels=%s\tlayers=%d\tmatrices=%d\trank=%d\taddon_MB=%.2f\tclip=%ds\toff_ms=%.2f\ton_ms=%.2f\tdelta_ms=%.2f\toverhead_pct=%.2f%%\n",
           gpu_used ? "metal" : "cpu", e->k->name, m->n_layers, ne, rank, (double) asz / 1e6, seconds,
           med_off, med_on, med_d, pct);
    fflush(stdout);

    free(clip);
    free(ab);
    ore_ear_close(e);
    ore_ear_model_close(m);
    if (cleanup) remove(tmp_path);
}

static void run_voice_bench(const char * model_path, const char * scratch, int rank, int seconds, int reps,
                            int threads, int use_gpu, int full) {
    char tmp_path[512];
    int  cleanup = 0;
    if (!model_path) {
        snprintf(tmp_path, sizeof(tmp_path), "%s/addon_bench_voice.gguf", scratch);
        if (!build_synth_voice(tmp_path, full ? 24 : 8)) {
            fprintf(stderr, "failed to build synthetic voice model\n");
            exit(1);
        }
        model_path = tmp_path;
        cleanup    = 1;
    }
    const char * err = NULL;
    ore_model *  m   = ore_model_open(model_path, &err);
    if (!m) { fprintf(stderr, "voice open failed: %s\n", err ? err : "?"); exit(1); }
    ore_model_read_ahead(m);

    uint8_t sha[32];
    ore_model_base_hash(m, sha);
    ad_entry * es = (ad_entry *) calloc((size_t) m->n_layers * 8u, sizeof(ad_entry));
    int        ne = 0;
    for (int l = 0; l < m->n_layers; ++l) {
        const ore_block * b = &m->blocks[l];
        const struct { uint16_t sl; const ore_tensor * t; } tab[8] = {
            { ORE_ADDON_ENC_FF1_UP,   &b->ff1_l1 },
            { ORE_ADDON_ENC_FF1_DOWN, &b->ff1_l2 },
            { ORE_ADDON_ENC_ATT_Q,    &b->att_q },
            { ORE_ADDON_ENC_ATT_K,    &b->att_k },
            { ORE_ADDON_ENC_ATT_V,    &b->att_v },
            { ORE_ADDON_ENC_ATT_OUT,  &b->att_out },
            { ORE_ADDON_ENC_FF2_UP,   &b->ff2_l1 },
            { ORE_ADDON_ENC_FF2_DOWN, &b->ff2_l2 },
        };
        for (int s = 0; s < 8; ++s) {
            es[ne].sec = ORE_ADDON_SEC_ENC; es[ne].layer = (uint16_t) l; es[ne].slot = tab[s].sl;
            es[ne].rank = (uint16_t) rank;
            es[ne].in_dim = (uint32_t) tab[s].t->dims[0];
            es[ne].out_dim = (uint32_t) tab[s].t->dims[1];
            es[ne].scale = 1.0f / (float) rank;
            ++ne;
        }
    }
    size_t    asz = 0;
    uint8_t * ab  = make_all_layer_orlora(ORE_ADDON_ARCH_VOICE, sha, es, ne, &asz);
    free(es);
    if (ore_model_load_addon_memory(m, ab, asz, &err) != ORE_OK) {
        fprintf(stderr, "voice addon load failed: %s\n", err ? err : "?");
        exit(1);
    }

    ore_session * s = ore_session_open(m, threads);
    ore_session_set_gpu_enabled(s, use_gpu);
    const int     n_samples = seconds * 16000;
    float *       clip      = make_clip(n_samples);
    const float * enc_p     = NULL;
    int           T_enc     = 0;

    ore_session_set_addon(s, 0);
    ore_encode(s, clip, n_samples, &enc_p, &T_enc);
    ore_session_set_addon(s, 1);
    ore_encode(s, clip, n_samples, &enc_p, &T_enc);

    double off_ms[64], on_ms[64], d_ms[64];
#if ORE_HAS_METAL
    int    gpu_used = (s->metal != NULL && ore_session_gpu_allowed(s));
#else
    int    gpu_used = 0;
#endif
    for (int r = 0; r < reps; ++r) {
        const int order = r & 1;
        for (int step = 0; step < 2; ++step) {
            const int    en = (step == order);
            ore_session_set_addon(s, en);
            const double t0 = ore_now_ms();
            if (!ore_encode(s, clip, n_samples, &enc_p, &T_enc)) { fprintf(stderr, "voice encode failed\n"); exit(1); }
            const double dt = ore_now_ms() - t0;
            if (en) on_ms[r] = dt;
            else off_ms[r] = dt;
        }
        d_ms[r] = on_ms[r] - off_ms[r];
    }
    const double med_off = median_dbl(off_ms, reps);
    const double med_on  = median_dbl(on_ms, reps);
    const double med_d   = median_dbl(d_ms, reps);
    const double pct     = med_d * 100.0 / (med_off > 1e-9 ? med_off : 1.0);
    printf("voice\tbackend=%s\tkernels=%s\tlayers=%d\tmatrices=%d\trank=%d\taddon_MB=%.2f\tclip=%ds\toff_ms=%.2f\ton_ms=%.2f\tdelta_ms=%.2f\toverhead_pct=%.2f%%\n",
           gpu_used ? "metal" : "cpu", s->k->name, m->n_layers, ne, rank, (double) asz / 1e6, seconds,
           med_off, med_on, med_d, pct);
    fflush(stdout);

    free(clip);
    free(ab);
    ore_session_close(s);
    ore_model_close(m);
    if (cleanup) remove(tmp_path);
}

int main(int argc, char ** argv) {
    int          rank        = 16;
    int          seconds     = 10;
    int          reps        = 5;
    int          threads     = 4;
    int          use_gpu     = 1;
    int          full        = 0;
    const char * only        = NULL;
    const char * scratch     = "/tmp";
    const char * scribe_path = NULL;
    const char * ear_path    = NULL;
    const char * voice_path  = NULL;

    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--rank") == 0 && i + 1 < argc) rank = atoi(argv[++i]);
        else if (strcmp(argv[i], "--seconds") == 0 && i + 1 < argc) seconds = atoi(argv[++i]);
        else if (strcmp(argv[i], "--reps") == 0 && i + 1 < argc) reps = atoi(argv[++i]);
        else if (strcmp(argv[i], "--threads") == 0 && i + 1 < argc) threads = atoi(argv[++i]);
        else if (strcmp(argv[i], "--cpu") == 0) use_gpu = 0;
        else if (strcmp(argv[i], "--full") == 0) full = 1;
        else if (strcmp(argv[i], "--only") == 0 && i + 1 < argc) only = argv[++i];
        else if (strcmp(argv[i], "--scratch") == 0 && i + 1 < argc) scratch = argv[++i];
        else if (strcmp(argv[i], "--scribe") == 0 && i + 1 < argc) scribe_path = argv[++i];
        else if (strcmp(argv[i], "--ear") == 0 && i + 1 < argc) ear_path = argv[++i];
        else if (strcmp(argv[i], "--voice") == 0 && i + 1 < argc) voice_path = argv[++i];
        else {
            fprintf(stderr, "usage: addon-bench [--rank 16] [--seconds 10] [--reps 5] [--threads 4] [--cpu] [--full] [--only scribe|ear|voice]\n");
            return 2;
        }
    }
    if (rank < ORE_ADDON_MIN_RANK || rank > ORE_ADDON_MAX_RANK || seconds < 1 || seconds > 35 || reps < 1 || reps > 64) {
        fprintf(stderr, "invalid benchmark parameters\n");
        return 2;
    }
    if (!only || strcmp(only, "scribe") == 0) run_scribe_bench(scribe_path, scratch, rank, seconds, reps, threads, use_gpu, full);
    if (!only || strcmp(only, "ear") == 0)    run_ear_bench(ear_path, scratch, rank, seconds, reps, threads, use_gpu, full);
    if (!only || strcmp(only, "voice") == 0)  run_voice_bench(voice_path, scratch, rank, seconds, reps, threads, use_gpu, full);
    return 0;
}
