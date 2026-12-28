// ore_guard.c - "ORGUARD1" wrong-mouth guard (streaming CPU work-ahead) and
// frozen whole-take camera decision rule (ENGINE-GUARD.md, guard_file.py,
// count3.py, camera_team.py).
//
// Plain C11, zero external dependencies outside standard C / POSIX mmap /
// optional Accelerate cblas_sgemm on macOS; clean against check-symbols.sh.
#include "../include/ore_guard.h"
#include "ore_internal.h"
#include "ore_kernels.h"
#include "ore_threads.h"

#include <limits.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#else
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

#if defined(__APPLE__) && !ORE_IOS
#include <Availability.h>
#if defined(__MAC_OS_X_VERSION_MIN_REQUIRED) && __MAC_OS_X_VERSION_MIN_REQUIRED >= 130300
#define ACCELERATE_NEW_LAPACK
#endif
#include <Accelerate/Accelerate.h>
#define ORE_GUARD_USE_ACCELERATE 1
#else
#define ORE_GUARD_USE_ACCELERATE 0
#endif

extern void ore_speaker_sha256(const uint8_t * data, size_t len, uint8_t out[32]);

enum {
    ORGUARD_HDR_BYTES = 32,
    ORGUARD_ALIGN     = 64,
    ORGUARD_IN_SOUND  = 1024,
    ORGUARD_IN_MOUTH  = 512,
    ORGUARD_INSIDE    = 256,
    ORGUARD_MEET      = 128,
    ORGUARD_TAPS      = 5,
    ORGUARD_MAX_WRONG = 64,
};

typedef struct {
    int           in_dim;
    const float * nw;    // [in_dim]
    const float * nb;    // [in_dim]
    const float * aw;    // [256][in_dim]
    const float * ab;    // [256]
    float         tw[ORGUARD_TAPS * ORGUARD_INSIDE];  // transposed [5][256] for SIMD FMA
    const float * tb;    // [256]
    const float * bw;    // [128][256]
    const float * bb;    // [128]
} guard_branch;

struct ore_guard {
    const uint8_t * base;
    size_t          size;
    int             is_mmap;
#if defined(_WIN32)
    void *          win_file;
    void *          win_mapping;
#endif
    size_t          data_start;
    int             wrong_lo;  // 4
    int             wrong_hi;  // 25
    float           border;    // from JSON (default 0.95)
    int             has_eyes_sha256;
    uint8_t         eyes_sha256[32];
    guard_branch    sx;        // sound branch (1024 -> 256 -> 128)
    guard_branch    sv;        // mouth branch (512 -> 256 -> 128)
    const float *   w_weight;  // [256]
    float           w_bias;
    float           exp_scale; // exp(scale[0])
};

struct ore_guard_state {
    const ore_guard *   g;
    const ore_kernels * k;
    ore_pool *          pool;
    int                 threads;
    // Mouth branch streaming state
    ore_buf             yv;        // [S][256] after a + gelu (* face)
    ore_buf             b_emb;     // [S][128] L2-normalized mouth embeddings
    uint8_t *           face;      // [S] 0/1
    size_t              face_cap;
    int                 S;
    int                 b_ready;   // steps [0 .. b_ready) have finalized b_emb
    // Sound branch streaming state
    ore_buf             yx;        // [T][256] after a + gelu
    ore_buf             a_emb;     // [T][128] L2-normalized sound embeddings
    ore_buf             u_wt;      // [T] sigmoid owner-speaking weights
    int                 T;
    int                 a_ready;   // steps [0 .. a_ready) have finalized a_emb & u_wt
    // Scratch for batch matmuls (kept across takes until trim)
    ore_buf             ln_buf;    // [chunk][1024]
    ore_buf             hy_buf;    // [chunk][256]
    ore_buf             q_buf;     // [chunk][128]
    ore_buf             pack_buf;  // for non-Accelerate gemm_f32
    ore_buf             gemm_f;    // per-thread scratch for non-Accelerate gemm_f32
};

// ---- Low-level utilities (matching check-symbols.sh) ------------------------

static uint32_t read_u32_le(const uint8_t * p) {
    return (uint32_t) p[0] | ((uint32_t) p[1] << 8) | ((uint32_t) p[2] << 16) | ((uint32_t) p[3] << 24);
}

static size_t align64(size_t n) { return (n + 63u) & ~(size_t) 63u; }

static uint32_t guard_crc32(const uint8_t * data, size_t len) {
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

static int parse_hex32(const char * s, size_t len, uint8_t out[32]) {
    if (len != 64u) return 0;
    for (int i = 0; i < 32; ++i) {
        uint8_t hi = 0, lo = 0;
        for (int nib = 0; nib < 2; ++nib) {
            const char c = s[2 * i + nib];
            uint8_t    v = 0;
            if (c >= '0' && c <= '9') v = (uint8_t) (c - '0');
            else if (c >= 'a' && c <= 'f') v = (uint8_t) (10 + (c - 'a'));
            else if (c >= 'A' && c <= 'F') v = (uint8_t) (10 + (c - 'A'));
            else return 0;
            if (nib == 0) hi = v;
            else lo = v;
        }
        out[i] = (uint8_t) ((hi << 4) | lo);
    }
    return 1;
}

static int check_floats(const float * p, size_t n) {
    for (size_t i = 0; i < n; ++i) {
        if (!isfinite(p[i])) return 0;
    }
    return 1;
}

// Exact float32 GELU via Abramowitz & Stegun 7.1.26 erf (max |err| < 1.5e-7,
// zero libm erff symbol dependency).
static inline float guard_gelu(float x) {
    const float z  = x * 0.70710678118654752440f;
    const float ax = fabsf(z);
    const float t  = 1.0f / (1.0f + 0.3275911f * ax);
    const float p  = ((((1.061405429f * t - 1.453152027f) * t + 1.421413741f) * t - 0.284496736f) * t +
                      0.254829592f) *
                    t;
    const float e = 1.0f - p * expf(-ax * ax);
    const float r = z < 0.0f ? -e : e;
    return 0.5f * x * (1.0f + r);
}

// ---- Strict bounds-checked JSON parser for ORGUARD1 -------------------------

typedef struct {
    const char * p;
    const char * end;
    int          err;
} gcur;

static void g_ws(gcur * c) {
    while (c->p < c->end && (*c->p == ' ' || *c->p == '\t' || *c->p == '\r' || *c->p == '\n')) ++c->p;
}

static int g_expect(gcur * c, char ch) {
    g_ws(c);
    if (c->p < c->end && *c->p == ch) { ++c->p; return 1; }
    c->err = 1;
    return 0;
}

static int g_str(gcur * c, char * out, size_t cap, size_t * out_len) {
    g_ws(c);
    if (c->p >= c->end || *c->p != '"') { c->err = 1; return 0; }
    ++c->p;
    size_t n = 0;
    while (c->p < c->end && *c->p != '"') {
        char ch = *c->p++;
        if (ch == '\\') {
            if (c->p >= c->end) { c->err = 1; return 0; }
            ch = *c->p++;
        }
        if (out && n + 1 < cap) out[n] = ch;
        ++n;
    }
    if (c->p >= c->end || *c->p != '"') { c->err = 1; return 0; }
    ++c->p;
    if (out && cap > 0) out[n < cap ? n : cap - 1] = '\0';
    if (out_len) *out_len = n;
    return 1;
}

static int g_u64(gcur * c, uint64_t * out) {
    g_ws(c);
    if (c->p >= c->end || *c->p < '0' || *c->p > '9') { c->err = 1; return 0; }
    uint64_t v = 0;
    while (c->p < c->end && *c->p >= '0' && *c->p <= '9') {
        const uint64_t d = (uint64_t) (*c->p++ - '0');
        if (v > (UINT64_MAX - d) / 10u) { c->err = 1; return 0; }
        v = v * 10u + d;
    }
    *out = v;
    return 1;
}

static int g_f64(gcur * c, double * out) {
    g_ws(c);
    if (c->p >= c->end) { c->err = 1; return 0; }
    char   tmp[64];
    size_t n = 0;
    while (c->p < c->end && n + 1 < sizeof(tmp)) {
        const char ch = *c->p;
        if ((ch >= '0' && ch <= '9') || ch == '-' || ch == '+' || ch == '.' || ch == 'e' || ch == 'E') {
            tmp[n++] = ch;
            ++c->p;
        } else {
            break;
        }
    }
    if (n == 0) { c->err = 1; return 0; }
    tmp[n]      = '\0';
    char * ep   = NULL;
    double val  = strtod(tmp, &ep);
    if (!ep || ep != tmp + n || !isfinite(val)) { c->err = 1; return 0; }
    *out = val;
    return 1;
}

static int g_skip_val(gcur * c, int depth) {
    if (depth > 16) { c->err = 1; return 0; }
    g_ws(c);
    if (c->p >= c->end) { c->err = 1; return 0; }
    const char ch = *c->p;
    if (ch == '"') return g_str(c, NULL, 0, NULL);
    if (ch == '{') {
        ++c->p;
        g_ws(c);
        if (c->p < c->end && *c->p == '}') { ++c->p; return 1; }
        for (;;) {
            if (!g_str(c, NULL, 0, NULL) || !g_expect(c, ':') || !g_skip_val(c, depth + 1)) return 0;
            g_ws(c);
            if (c->p < c->end && *c->p == ',') { ++c->p; continue; }
            return g_expect(c, '}');
        }
    }
    if (ch == '[') {
        ++c->p;
        g_ws(c);
        if (c->p < c->end && *c->p == ']') { ++c->p; return 1; }
        for (;;) {
            if (!g_skip_val(c, depth + 1)) return 0;
            g_ws(c);
            if (c->p < c->end && *c->p == ',') { ++c->p; continue; }
            return g_expect(c, ']');
        }
    }
    if ((ch >= '0' && ch <= '9') || ch == '-') {
        double dummy = 0.0;
        return g_f64(c, &dummy);
    }
    if (c->end - c->p >= 4 && memcmp(c->p, "true", 4) == 0) { c->p += 4; return 1; }
    if (c->end - c->p >= 5 && memcmp(c->p, "false", 5) == 0) { c->p += 5; return 1; }
    if (c->end - c->p >= 4 && memcmp(c->p, "null", 4) == 0) { c->p += 4; return 1; }
    c->err = 1;
    return 0;
}

typedef struct {
    char     name[32];
    int      ndim;
    int      s0, s1;
    uint64_t off;
} guard_tentry;

static int parse_tensor_entry(gcur * c, guard_tentry * te) {
    memset(te, 0, sizeof(*te));
    int got_n = 0, got_s = 0, got_d = 0, got_o = 0;
    if (!g_expect(c, '{')) return 0;
    for (;;) {
        char   key[16];
        size_t klen = 0;
        if (!g_str(c, key, sizeof(key), &klen) || !g_expect(c, ':')) return 0;
        if (strcmp(key, "n") == 0) {
            size_t nlen = 0;
            if (!g_str(c, te->name, sizeof(te->name), &nlen) || nlen == 0 || nlen >= sizeof(te->name)) return 0;
            got_n = 1;
        } else if (strcmp(key, "s") == 0) {
            if (!g_expect(c, '[')) return 0;
            uint64_t v0 = 0, v1 = 0;
            if (!g_u64(c, &v0) || v0 == 0 || v0 > 65536u) return 0;
            te->ndim = 1;
            te->s0   = (int) v0;
            g_ws(c);
            if (c->p < c->end && *c->p == ',') {
                ++c->p;
                if (!g_u64(c, &v1) || v1 == 0 || v1 > 65536u) return 0;
                te->ndim = 2;
                te->s1   = (int) v1;
            }
            if (!g_expect(c, ']')) return 0;
            got_s = 1;
        } else if (strcmp(key, "d") == 0) {
            char dt[16];
            if (!g_str(c, dt, sizeof(dt), NULL) || strcmp(dt, "f32") != 0) return 0;
            got_d = 1;
        } else if (strcmp(key, "o") == 0) {
            if (!g_u64(c, &te->off)) return 0;
            got_o = 1;
        } else {
            if (!g_skip_val(c, 0)) return 0;
        }
        g_ws(c);
        if (c->p < c->end && *c->p == ',') { ++c->p; continue; }
        if (!g_expect(c, '}')) return 0;
        break;
    }
    return got_n && got_s && got_d && got_o;
}

static const float * bind_f32_slice(const ore_guard * g, const guard_tentry * te, int ndim, int s0, int s1) {
    if (te->ndim != ndim || te->s0 != s0 || (ndim == 2 && te->s1 != s1)) return NULL;
    if ((te->off & (ORGUARD_ALIGN - 1u)) != 0u) return NULL;
    const size_t n_el  = (ndim == 1) ? (size_t) s0 : (size_t) s0 * (size_t) s1;
    const size_t bytes = n_el * sizeof(float);
    if (te->off > g->size - g->data_start || bytes > g->size - g->data_start - (size_t) te->off) return NULL;
    const float * p = (const float *) (g->base + g->data_start + (size_t) te->off);
    if (!check_floats(p, n_el)) return NULL;
    return p;
}

static int route_branch_tensor(const ore_guard * g, guard_branch * br, const char * suffix, const guard_tentry * te,
                               uint32_t * mask, uint32_t bit_base) {
    if (strcmp(suffix, "n.weight") == 0) {
        if (*mask & (1u << (bit_base + 0u))) return 0;
        br->nw = bind_f32_slice(g, te, 1, br->in_dim, 0);
        if (!br->nw) return 0;
        *mask |= (1u << (bit_base + 0u));
        return 1;
    }
    if (strcmp(suffix, "n.bias") == 0) {
        if (*mask & (1u << (bit_base + 1u))) return 0;
        br->nb = bind_f32_slice(g, te, 1, br->in_dim, 0);
        if (!br->nb) return 0;
        *mask |= (1u << (bit_base + 1u));
        return 1;
    }
    if (strcmp(suffix, "a.weight") == 0) {
        if (*mask & (1u << (bit_base + 2u))) return 0;
        br->aw = bind_f32_slice(g, te, 2, ORGUARD_INSIDE, br->in_dim);
        if (!br->aw) return 0;
        *mask |= (1u << (bit_base + 2u));
        return 1;
    }
    if (strcmp(suffix, "a.bias") == 0) {
        if (*mask & (1u << (bit_base + 3u))) return 0;
        br->ab = bind_f32_slice(g, te, 1, ORGUARD_INSIDE, 0);
        if (!br->ab) return 0;
        *mask |= (1u << (bit_base + 3u));
        return 1;
    }
    if (strcmp(suffix, "t.weight") == 0) {
        if (*mask & (1u << (bit_base + 4u))) return 0;
        const float * raw = bind_f32_slice(g, te, 2, ORGUARD_INSIDE, ORGUARD_TAPS);
        if (!raw) return 0;
        // Transpose [256][5] -> [5][256] for contiguous channel FMA.
        for (int c = 0; c < ORGUARD_INSIDE; ++c) {
            for (int k = 0; k < ORGUARD_TAPS; ++k) {
                br->tw[k * ORGUARD_INSIDE + c] = raw[c * ORGUARD_TAPS + k];
            }
        }
        *mask |= (1u << (bit_base + 4u));
        return 1;
    }
    if (strcmp(suffix, "t.bias") == 0) {
        if (*mask & (1u << (bit_base + 5u))) return 0;
        br->tb = bind_f32_slice(g, te, 1, ORGUARD_INSIDE, 0);
        if (!br->tb) return 0;
        *mask |= (1u << (bit_base + 5u));
        return 1;
    }
    if (strcmp(suffix, "b.weight") == 0) {
        if (*mask & (1u << (bit_base + 6u))) return 0;
        br->bw = bind_f32_slice(g, te, 2, ORGUARD_MEET, ORGUARD_INSIDE);
        if (!br->bw) return 0;
        *mask |= (1u << (bit_base + 6u));
        return 1;
    }
    if (strcmp(suffix, "b.bias") == 0) {
        if (*mask & (1u << (bit_base + 7u))) return 0;
        br->bb = bind_f32_slice(g, te, 1, ORGUARD_MEET, 0);
        if (!br->bb) return 0;
        *mask |= (1u << (bit_base + 7u));
        return 1;
    }
    return 0;
}

static int guard_parse_and_validate(ore_guard * g, const uint8_t * expected_eyes_sha256, const char ** error) {
    if (g->size < ORGUARD_HDR_BYTES) {
        if (error) *error = "orguard file too short";
        return 0;
    }
    if (memcmp(g->base, "ORGUARD1", 8) != 0) {
        if (error) *error = "bad ORGUARD1 magic";
        return 0;
    }
    const uint32_t version = read_u32_le(g->base + 8);
    const uint32_t jlen    = read_u32_le(g->base + 12);
    const uint32_t crc_hdr = read_u32_le(g->base + 16);
    if (version != 1u) {
        if (error) *error = "unsupported ORGUARD1 version";
        return 0;
    }
    for (int i = 20; i < 32; ++i) {
        if (g->base[i] != 0u) {
            if (error) *error = "non-zero ORGUARD1 reserved header bytes";
            return 0;
        }
    }
    if (jlen < 2u || jlen > g->size - ORGUARD_HDR_BYTES) {
        if (error) *error = "invalid ORGUARD1 JSON length";
        return 0;
    }
    const size_t data_start = align64((size_t) ORGUARD_HDR_BYTES + (size_t) jlen);
    if (data_start >= g->size) {
        if (error) *error = "ORGUARD1 truncated before data blobs";
        return 0;
    }
    if (guard_crc32(g->base + data_start, g->size - data_start) != crc_hdr) {
        if (error) *error = "ORGUARD1 CRC32 mismatch";
        return 0;
    }
    g->data_start = data_start;
    g->sx.in_dim  = ORGUARD_IN_SOUND;
    g->sv.in_dim  = ORGUARD_IN_MOUTH;
    g->wrong_lo   = 4;
    g->wrong_hi   = 25;
    g->border     = ORE_GUARD_DEFAULT_BORDER;

    const char * jbeg = (const char *) (g->base + ORGUARD_HDR_BYTES);
    const char * jend = jbeg + jlen;
    gcur         c    = { jbeg, jend, 0 };
    if (!g_expect(&c, '{')) goto bad_json;

    const char * t_arr  = NULL;
    int          got_sd = 0, got_md = 0, got_in = 0, got_mt = 0;
    for (;;) {
        char   key[48];
        size_t klen = 0;
        if (!g_str(&c, key, sizeof(key), &klen) || !g_expect(&c, ':')) goto bad_json;
        if (strcmp(key, "sound") == 0) {
            uint64_t v = 0;
            if (!g_u64(&c, &v) || v != ORGUARD_IN_SOUND) goto bad_shape;
            got_sd = 1;
        } else if (strcmp(key, "mouth") == 0) {
            uint64_t v = 0;
            if (!g_u64(&c, &v) || v != ORGUARD_IN_MOUTH) goto bad_shape;
            got_md = 1;
        } else if (strcmp(key, "inside") == 0) {
            uint64_t v = 0;
            if (!g_u64(&c, &v) || v != ORGUARD_INSIDE) goto bad_shape;
            got_in = 1;
        } else if (strcmp(key, "meet") == 0) {
            uint64_t v = 0;
            if (!g_u64(&c, &v) || v != ORGUARD_MEET) goto bad_shape;
            got_mt = 1;
        } else if (strcmp(key, "wrong") == 0) {
            uint64_t lo = 0, hi = 0;
            if (!g_expect(&c, '[') || !g_u64(&c, &lo) || !g_expect(&c, ',') || !g_u64(&c, &hi) ||
                !g_expect(&c, ']')) {
                goto bad_json;
            }
            if (lo < 1u || hi < lo || hi > ORGUARD_MAX_WRONG) goto bad_shape;
            g->wrong_lo = (int) lo;
            g->wrong_hi = (int) hi;
        } else if (strcmp(key, "border") == 0) {
            double b = 0.0;
            if (!g_f64(&c, &b)) goto bad_json;
            if (isfinite(b) && b > 0.0) g->border = (float) b;
        } else if (strcmp(key, "eyes_sha256") == 0) {
            char   hex[80];
            size_t hlen = 0;
            if (!g_str(&c, hex, sizeof(hex), &hlen) || !parse_hex32(hex, hlen, g->eyes_sha256)) goto bad_json;
            g->has_eyes_sha256 = 1;
        } else if (strcmp(key, "t") == 0) {
            g_ws(&c);
            t_arr = c.p;
            if (!g_skip_val(&c, 0)) goto bad_json;
        } else {
            if (!g_skip_val(&c, 0)) goto bad_json;
        }
        g_ws(&c);
        if (c.p < c.end && *c.p == ',') { ++c.p; continue; }
        if (!g_expect(&c, '}')) goto bad_json;
        break;
    }
    if (!got_sd || !got_md || !got_in || !got_mt || !t_arr) goto bad_shape;
    if (expected_eyes_sha256) {
        if (!g->has_eyes_sha256 || memcmp(expected_eyes_sha256, g->eyes_sha256, 32u) != 0) {
            if (error) *error = "ORGUARD1 eyes_sha256 mismatch";
            return 0;
        }
    }

    // Bind all 19 float32 tensors.
    uint32_t mask = 0;
    gcur     tc   = { t_arr, jend, 0 };
    if (!g_expect(&tc, '[')) goto bad_json;
    for (;;) {
        guard_tentry te;
        if (!parse_tensor_entry(&tc, &te)) goto bad_json;
        int ok = 0;
        if (te.name[0] == 'x' && te.name[1] == '.') {
            ok = route_branch_tensor(g, &g->sx, te.name + 2, &te, &mask, 0u);
        } else if (te.name[0] == 'v' && te.name[1] == '.') {
            ok = route_branch_tensor(g, &g->sv, te.name + 2, &te, &mask, 8u);
        } else if (strcmp(te.name, "w.weight") == 0 && !(mask & (1u << 16u))) {
            g->w_weight = bind_f32_slice(g, &te, 1, ORGUARD_INSIDE, 0);
            ok          = (g->w_weight != NULL);
            if (ok) mask |= (1u << 16u);
        } else if (strcmp(te.name, "w.bias") == 0 && !(mask & (1u << 17u))) {
            const float * p = bind_f32_slice(g, &te, 1, 1, 0);
            ok              = (p != NULL);
            if (ok) { g->w_bias = p[0]; mask |= (1u << 17u); }
        } else if (strcmp(te.name, "scale") == 0 && !(mask & (1u << 18u))) {
            const float * p = bind_f32_slice(g, &te, 1, 1, 0);
            ok              = (p != NULL && p[0] > -20.0f && p[0] < 20.0f);
            if (ok) { g->exp_scale = expf(p[0]); mask |= (1u << 18u); }
        }
        if (!ok) {
            if (error) *error = "unexpected, duplicate, or out-of-bounds ORGUARD1 tensor";
            return 0;
        }
        g_ws(&tc);
        if (tc.p < tc.end && *tc.p == ',') { ++tc.p; continue; }
        if (!g_expect(&tc, ']')) goto bad_json;
        break;
    }
    if (mask != ((1u << 19u) - 1u)) {
        if (error) *error = "missing required ORGUARD1 tensor";
        return 0;
    }
    return 1;

bad_shape:
    if (error) *error = "ORGUARD1 shape mismatch";
    return 0;
bad_json:
    if (error) *error = "malformed ORGUARD1 JSON header";
    return 0;
}

void ore_guard_close(ore_guard * g) {
    if (!g) return;
    if (g->base) {
        if (g->is_mmap) {
#if defined(_WIN32)
            UnmapViewOfFile(g->base);
            if (g->win_mapping) CloseHandle((HANDLE) g->win_mapping);
            if (g->win_file) CloseHandle((HANDLE) g->win_file);
#else
            munmap((void *) g->base, g->size);
#endif
        } else {
            ore_free((void *) g->base);
        }
    }
    free(g);
}

ore_guard * ore_guard_open(const char * path, const uint8_t * expected_eyes_sha256, const char ** error) {
    if (!path || !*path) {
        if (error) *error = "invalid orguard path";
        return NULL;
    }
    ore_guard * g = (ore_guard *) calloc(1, sizeof(*g));
    if (!g) {
        if (error) *error = "out of memory";
        return NULL;
    }
#if defined(_WIN32)
    HANDLE f = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (f == INVALID_HANDLE_VALUE) { free(g); if (error) *error = "cannot open orguard file"; return NULL; }
    LARGE_INTEGER sz;
    if (!GetFileSizeEx(f, &sz) || sz.QuadPart < ORGUARD_HDR_BYTES) {
        CloseHandle(f); free(g); if (error) *error = "orguard file too short"; return NULL;
    }
    HANDLE mp = CreateFileMappingA(f, NULL, PAGE_READONLY, 0, 0, NULL);
    if (!mp) { CloseHandle(f); free(g); if (error) *error = "cannot map orguard file"; return NULL; }
    void * view = MapViewOfFile(mp, FILE_MAP_READ, 0, 0, 0);
    if (!view) { CloseHandle(mp); CloseHandle(f); free(g); if (error) *error = "cannot view orguard file"; return NULL; }
    g->base        = (const uint8_t *) view;
    g->size        = (size_t) sz.QuadPart;
    g->is_mmap     = 1;
    g->win_file    = f;
    g->win_mapping = mp;
#else
    const int fd = open(path, O_RDONLY);
    if (fd < 0) { free(g); if (error) *error = "cannot open orguard file"; return NULL; }
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size < ORGUARD_HDR_BYTES) {
        close(fd); free(g); if (error) *error = "orguard file too short"; return NULL;
    }
    void * view = mmap(NULL, (size_t) st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (view == MAP_FAILED) { free(g); if (error) *error = "cannot map orguard file"; return NULL; }
    g->base    = (const uint8_t *) view;
    g->size    = (size_t) st.st_size;
    g->is_mmap = 1;
#endif
    if (!guard_parse_and_validate(g, expected_eyes_sha256, error)) {
        ore_guard_close(g);
        return NULL;
    }
    if (error) *error = NULL;
    return g;
}

ore_guard * ore_guard_open_memory(const void * bytes, size_t size, const uint8_t * expected_eyes_sha256,
                                  const char ** error) {
    if (!bytes || size < ORGUARD_HDR_BYTES) {
        if (error) *error = "invalid orguard buffer";
        return NULL;
    }
    ore_guard * g = (ore_guard *) calloc(1, sizeof(*g));
    if (!g) { if (error) *error = "out of memory"; return NULL; }
    uint8_t * copy = (uint8_t *) ore_alloc(size);
    if (!copy) { free(g); if (error) *error = "out of memory"; return NULL; }
    memcpy(copy, bytes, size);
    g->base    = copy;
    g->size    = size;
    g->is_mmap = 0;
    if (!guard_parse_and_validate(g, expected_eyes_sha256, error)) {
        ore_guard_close(g);
        return NULL;
    }
    if (error) *error = NULL;
    return g;
}

float ore_guard_border(const ore_guard * g) {
    return (g && g->border > 0.0f) ? g->border : ORE_GUARD_DEFAULT_BORDER;
}

int ore_guard_eyes_sha256(const ore_guard * g, uint8_t out32[32]) {
    if (!g || !g->has_eyes_sha256 || !out32) return 0;
    memcpy(out32, g->eyes_sha256, 32u);
    return 1;
}

// ---- Fast CPU math & streaming work-ahead -----------------------------------

// Y[M][N] = X[M][K] @ W[N][K]^T + bias[N]
static int guard_linear(ore_guard_state * st, const float * X, const float * W, const float * bias,
                        int M, int N, int K, float * Y) {
    if (M <= 0 || N <= 0) return 1;
#if ORE_GUARD_USE_ACCELERATE
    (void) st;
    cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans,
                M, N, K, 1.0f, X, K, W, K, 0.0f, Y, N);
#else
    const int blocks = ore_frame_blocks(M);
    float *   packed = ore_buf_need(&st->pack_buf, (size_t) blocks * (size_t) K * ORE_FB);
    float *   fscr   = ore_buf_need(&st->gemm_f, (size_t) 6 * (size_t) K);
    if (!packed || !fscr) return 0;
    st->k->pack16(X, (size_t) K, M, K, 0, blocks, packed);
    st->k->gemm_f32(W, 0, (size_t) K, K, 0, N, packed, M, Y, (size_t) N, fscr);
#endif
    if (bias) {
        for (int r = 0; r < M; ++r) {
            float * yr = Y + (size_t) r * (size_t) N;
            for (int c = 0; c < N; ++c) yr[c] += bias[c];
        }
    }
    return 1;
}

static void guard_layernorm(const float * x, const float * nw, const float * nb, int D, float * out) {
    double sum = 0.0;
    for (int i = 0; i < D; ++i) sum += (double) x[i];
    const float mean = (float) (sum / (double) D);
    double      var  = 0.0;
    for (int i = 0; i < D; ++i) {
        const double d = (double) x[i] - (double) mean;
        var += d * d;
    }
    const float inv = 1.0f / sqrtf((float) (var / (double) D) + 1e-5f);
    for (int i = 0; i < D; ++i) out[i] = (x[i] - mean) * inv * nw[i] + nb[i];
}

// Compute branch tail for rows [r0, r1) given full y_in[0 .. n_total) with zero
// padding outside [0, n_total). Writes L2-normalized [128] into emb_out[r], and
// if u_out != NULL (sound branch), writes sigmoid(hx @ w_weight + w_bias) to u_out[r].
static int guard_branch_tail(ore_guard_state * st, const guard_branch * br,
                             const float * y_in, int n_total, int r0, int r1,
                             float * emb_out, float * u_out) {
    if (r0 >= r1) return 1;
    const int count = r1 - r0;
    float *   hy    = ore_buf_need(&st->hy_buf, (size_t) count * ORGUARD_INSIDE);
    float *   q     = ore_buf_need(&st->q_buf, (size_t) count * ORGUARD_MEET);
    if (!hy || !q) return 0;

    const ore_guard * g = st->g;
    for (int i = 0; i < count; ++i) {
        const int     t   = r0 + i;
        const float * yt  = y_in + (size_t) t * ORGUARD_INSIDE;
        float *       hyt = hy + (size_t) i * ORGUARD_INSIDE;
        for (int c = 0; c < ORGUARD_INSIDE; ++c) hyt[c] = yt[c] + br->tb[c];
        for (int k = 0; k < ORGUARD_TAPS; ++k) {
            const int src = t + k - 2;
            if (src < 0 || src >= n_total) continue;
            const float * ys = y_in + (size_t) src * ORGUARD_INSIDE;
            const float * wk = br->tw + (size_t) k * ORGUARD_INSIDE;
            for (int c = 0; c < ORGUARD_INSIDE; ++c) hyt[c] += ys[c] * wk[c];
        }
        if (u_out) {
            double dot = (double) g->w_bias;
            for (int c = 0; c < ORGUARD_INSIDE; ++c) dot += (double) hyt[c] * (double) g->w_weight[c];
            u_out[t] = (float) (1.0 / (1.0 + exp(-dot)));
        }
        for (int c = 0; c < ORGUARD_INSIDE; ++c) hyt[c] = guard_gelu(hyt[c]);
    }

    if (!guard_linear(st, hy, br->bw, br->bb, count, ORGUARD_MEET, ORGUARD_INSIDE, q)) return 0;

    for (int i = 0; i < count; ++i) {
        const float * qi = q + (size_t) i * ORGUARD_MEET;
        float *       eo = emb_out + (size_t) (r0 + i) * ORGUARD_MEET;
        double        n2 = 0.0;
        for (int c = 0; c < ORGUARD_MEET; ++c) n2 += (double) qi[c] * (double) qi[c];
        const double inv = 1.0 / (sqrt(n2) > 1e-12 ? sqrt(n2) : 1e-12);
        for (int c = 0; c < ORGUARD_MEET; ++c) eo[c] = (float) ((double) qi[c] * inv);
    }
    return 1;
}

ore_guard_state * ore_guard_state_open(const ore_guard * g, int threads) {
    if (!g) return NULL;
    ore_guard_state * st = (ore_guard_state *) calloc(1, sizeof(*st));
    if (!st) return NULL;
    st->g       = g;
    st->k       = ore_voice_kernels();
    st->threads = threads > 0 ? threads : 1;
    return st;
}

void ore_guard_state_trim(ore_guard_state * st) {
    if (!st) return;
    ore_buf * bufs[] = { &st->yv, &st->b_emb, &st->yx, &st->a_emb, &st->u_wt,
                         &st->ln_buf, &st->hy_buf, &st->q_buf, &st->pack_buf, &st->gemm_f };
    for (size_t i = 0; i < sizeof(bufs) / sizeof(bufs[0]); ++i) {
        ore_free(bufs[i]->p);
        bufs[i]->p   = NULL;
        bufs[i]->cap = 0;
    }
    free(st->face);
    st->face     = NULL;
    st->face_cap = 0;
    st->S        = 0;
    st->b_ready  = 0;
    st->T        = 0;
    st->a_ready  = 0;
}

void ore_guard_state_close(ore_guard_state * st) {
    if (!st) return;
    ore_guard_state_trim(st);
    ore_pool_free(st->pool);
    free(st);
}

void ore_guard_begin(ore_guard_state * st) {
    if (!st) return;
    st->S       = 0;
    st->b_ready = 0;
    st->T       = 0;
    st->a_ready = 0;
}

static int grow_buf_preserve(ore_buf * b, size_t old_count, size_t new_count) {
    if (new_count <= b->cap) return 1;
    size_t nc = b->cap ? b->cap * 2u : 65536u;
    while (nc < new_count) nc *= 2u;
    float * np = (float *) ore_alloc(nc * sizeof(float));
    if (!np) return 0;
    if (b->p && old_count > 0) memcpy(np, b->p, old_count * sizeof(float));
    ore_free(b->p);
    b->p   = np;
    b->cap = nc;
    return 1;
}

ore_status ore_guard_feed_mouth(ore_guard_state * st, const float * mouth512, const uint8_t * face, int n_steps) {
    if (!st || !st->g || n_steps < 0) return ORE_ERR_INVALID;
    if (n_steps == 0) return ORE_OK;
    if (!mouth512 || !face) return ORE_ERR_INVALID;
    const int old_S = st->S;
    if (n_steps > INT_MAX - old_S) return ORE_ERR_INVALID;
    const int new_S = old_S + n_steps;

    if (!grow_buf_preserve(&st->yv, (size_t) old_S * ORGUARD_INSIDE, (size_t) new_S * ORGUARD_INSIDE) ||
        !grow_buf_preserve(&st->b_emb, (size_t) st->b_ready * ORGUARD_MEET, (size_t) new_S * ORGUARD_MEET)) {
        return ORE_ERR_MEMORY;
    }
    if ((size_t) new_S > st->face_cap) {
        size_t nc = st->face_cap ? st->face_cap * 2u : 256u;
        while (nc < (size_t) new_S) nc *= 2u;
        uint8_t * nf = (uint8_t *) realloc(st->face, nc);
        if (!nf) return ORE_ERR_MEMORY;
        st->face     = nf;
        st->face_cap = nc;
    }

    // Collect active (face != 0) rows for batched LayerNorm + v.a GEMM; unseen rows are exact 0.
    int n_act = 0;
    for (int i = 0; i < n_steps; ++i) {
        const uint8_t fv = face[i] ? 1u : 0u;
        st->face[old_S + i] = fv;
        if (fv) ++n_act;
    }
    memset(st->yv.p + (size_t) old_S * ORGUARD_INSIDE, 0, (size_t) n_steps * ORGUARD_INSIDE * sizeof(float));

    if (n_act > 0) {
        float * ln = ore_buf_need(&st->ln_buf, (size_t) n_act * ORGUARD_IN_MOUTH);
        float * ya = ore_buf_need(&st->hy_buf, (size_t) n_act * ORGUARD_INSIDE);
        if (!ln || !ya) return ORE_ERR_MEMORY;
        int pos = 0;
        for (int i = 0; i < n_steps; ++i) {
            if (!st->face[old_S + i]) continue;
            guard_layernorm(mouth512 + (size_t) i * ORGUARD_IN_MOUTH, st->g->sv.nw, st->g->sv.nb,
                            ORGUARD_IN_MOUTH, ln + (size_t) pos * ORGUARD_IN_MOUTH);
            ++pos;
        }
        if (!guard_linear(st, ln, st->g->sv.aw, st->g->sv.ab, n_act, ORGUARD_INSIDE, ORGUARD_IN_MOUTH, ya)) {
            return ORE_ERR_MEMORY;
        }
        pos = 0;
        for (int i = 0; i < n_steps; ++i) {
            if (!st->face[old_S + i]) continue;
            const float * src = ya + (size_t) pos * ORGUARD_INSIDE;
            float *       dst = st->yv.p + (size_t) (old_S + i) * ORGUARD_INSIDE;
            for (int c = 0; c < ORGUARD_INSIDE; ++c) dst[c] = guard_gelu(src[c]);
            ++pos;
        }
    }

    st->S = new_S;
    // Steps [0 .. new_S - 2) have full 5-tap context; compute them right now while speaking!
    const int settled = new_S - 2;
    if (settled > st->b_ready) {
        if (!guard_branch_tail(st, &st->g->sv, st->yv.p, new_S, st->b_ready, settled, st->b_emb.p, NULL)) {
            return ORE_ERR_MEMORY;
        }
        st->b_ready = settled;
    }
    return ORE_OK;
}

ore_status ore_guard_feed_sound(ore_guard_state * st, const float * sound1024, int n_steps) {
    if (!st || !st->g || n_steps < 0) return ORE_ERR_INVALID;
    if (n_steps == 0) return ORE_OK;
    if (!sound1024) return ORE_ERR_INVALID;
    const int old_T = st->T;
    if (n_steps > INT_MAX - old_T) return ORE_ERR_INVALID;
    const int new_T = old_T + n_steps;

    if (!grow_buf_preserve(&st->yx, (size_t) old_T * ORGUARD_INSIDE, (size_t) new_T * ORGUARD_INSIDE) ||
        !grow_buf_preserve(&st->a_emb, (size_t) st->a_ready * ORGUARD_MEET, (size_t) new_T * ORGUARD_MEET) ||
        !grow_buf_preserve(&st->u_wt, (size_t) st->a_ready, (size_t) new_T)) {
        return ORE_ERR_MEMORY;
    }

    float * ln = ore_buf_need(&st->ln_buf, (size_t) n_steps * ORGUARD_IN_SOUND);
    if (!ln) return ORE_ERR_MEMORY;
    for (int i = 0; i < n_steps; ++i) {
        guard_layernorm(sound1024 + (size_t) i * ORGUARD_IN_SOUND, st->g->sx.nw, st->g->sx.nb,
                        ORGUARD_IN_SOUND, ln + (size_t) i * ORGUARD_IN_SOUND);
    }
    float * ydst = st->yx.p + (size_t) old_T * ORGUARD_INSIDE;
    if (!guard_linear(st, ln, st->g->sx.aw, st->g->sx.ab, n_steps, ORGUARD_INSIDE, ORGUARD_IN_SOUND, ydst)) {
        return ORE_ERR_MEMORY;
    }
    const size_t n_el = (size_t) n_steps * ORGUARD_INSIDE;
    for (size_t i = 0; i < n_el; ++i) ydst[i] = guard_gelu(ydst[i]);

    st->T = new_T;
    const int settled = new_T - 2;
    if (settled > st->a_ready) {
        if (!guard_branch_tail(st, &st->g->sx, st->yx.p, new_T, st->a_ready, settled, st->a_emb.p, st->u_wt.p)) {
            return ORE_ERR_MEMORY;
        }
        st->a_ready = settled;
    }
    return ORE_OK;
}

static inline float dot128(const float * a, const float * b) {
    float s0 = 0.0f, s1 = 0.0f, s2 = 0.0f, s3 = 0.0f;
    for (int c = 0; c < ORGUARD_MEET; c += 4) {
        s0 += a[c + 0] * b[c + 0];
        s1 += a[c + 1] * b[c + 1];
        s2 += a[c + 2] * b[c + 2];
        s3 += a[c + 3] * b[c + 3];
    }
    return (s0 + s1) + (s2 + s3);
}

float ore_guard_finish(ore_guard_state * st, int * out_face_steps) {
    if (out_face_steps) *out_face_steps = 0;
    if (!st || !st->g || st->T <= 0) return 0.0f;
    const int T = st->T;
    const int n = st->S < T ? st->S : T;
    int       n_face = 0;
    for (int t = 0; t < n; ++t) {
        if (st->face[t]) ++n_face;
    }
    if (out_face_steps) *out_face_steps = n_face;
    if (n_face < 4) return 0.0f;

    // Finalize remaining <= 2 boundary steps of sound branch [a_ready .. T).
    if (st->a_ready < T) {
        if (!guard_branch_tail(st, &st->g->sx, st->yx.p, T, st->a_ready, T, st->a_emb.p, st->u_wt.p)) {
            return 0.0f;
        }
        st->a_ready = T;
    }
    // Finalize boundary mouth steps at n = min(T, S):
    // Steps [0 .. min(b_ready, max(0, n - 2))) already used exact [t-2..t+2] < n;
    // recompute ONLY [b_start .. n) with exact zero-padding at n (<= 2 steps when S >= T!).
    const int b_valid = (n > 2 && st->b_ready >= n - 2) ? (n - 2) : (st->b_ready < n ? st->b_ready : 0);
    if (b_valid < n) {
        if (!guard_branch_tail(st, &st->g->sv, st->yv.p, n, b_valid, n, st->b_emb.p, NULL)) {
            return 0.0f;
        }
        if (n == st->S) st->b_ready = n;
        else if (b_valid < st->b_ready) st->b_ready = b_valid;
    }

    const int   lo    = st->g->wrong_lo;
    const int   hi    = st->g->wrong_hi;
    const float scale = st->g->exp_scale;
    double      up = 0.0, down = 0.0;
    double      qvals[2 * ORGUARD_MAX_WRONG];

    for (int t = 0; t < n; ++t) {
        if (!st->face[t]) continue;
        const float * at = st->a_emb.p + (size_t) t * ORGUARD_MEET;
        int           nq = 0;
        double        mx = -1e30;
        for (int l = -hi; l <= hi; ++l) {
            if (l > -lo && l < lo) continue;
            const int j = t + l;
            if (j < 0 || j >= n || !st->face[j]) continue;
            const double sv = (double) (scale * dot128(at, st->b_emb.p + (size_t) j * ORGUARD_MEET));
            qvals[nq++]     = sv;
            if (sv > mx) mx = sv;
        }
        if (nq < 3) continue;
        double se = 0.0;
        for (int i = 0; i < nq; ++i) se += exp(qvals[i] - mx);
        const double lme = mx + log(se / (double) nq);
        const double s0  = (double) (scale * dot128(at, st->b_emb.p + (size_t) t * ORGUARD_MEET));
        const double ut  = (double) st->u_wt.p[t];
        up += ut * (s0 - lme);
        down += ut;
    }
    return down > 1.0 ? (float) (up / down) : 0.0f;
}

float ore_guard_score(const ore_guard * g, ore_guard_state * st,
                      const float * sound1024, int T,
                      const float * mouth512, const uint8_t * face, int S,
                      int * out_face_steps) {
    if (out_face_steps) *out_face_steps = 0;
    if (!g || !sound1024 || T <= 0) return 0.0f;
    ore_guard_state * own = NULL;
    if (!st) {
        own = ore_guard_state_open(g, 1);
        if (!own) return 0.0f;
        st = own;
    }
    ore_guard_begin(st);
    float res = 0.0f;
    if (S > 0 && mouth512 && face) {
        if (ore_guard_feed_mouth(st, mouth512, face, S) != ORE_OK) goto done;
    }
    if (ore_guard_feed_sound(st, sound1024, T) != ORE_OK) goto done;
    res = ore_guard_finish(st, out_face_steps);
done:
    if (own) ore_guard_state_close(own);
    return res;
}

// ---- Frozen whole-take rule (ENGINE-GUARD.md, count3.py, camera_team.py) ----

static int is_ascii_space(unsigned char ch) {
    return ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == '\v' || ch == '\f';
}

static int is_hesitation(const char * s, size_t n) {
    static const char * const sounds[] = {
        "uh", "um", "uhm", "uhh", "umm", "hmm", "hm", "mm", "mmm",
        "mhm", "er", "erm", "ah", "eh", "oh", "huh", "ha"
    };
    for (size_t i = 0; i < sizeof(sounds) / sizeof(sounds[0]); ++i) {
        if (strlen(sounds[i]) == n && memcmp(s, sounds[i], n) == 0) return 1;
    }
    return 0;
}

typedef struct {
    char * p;
    size_t n;
} word_tok;

static int tokenize_word_keys(const char * text, word_tok ** out_toks, char ** out_buf) {
    *out_toks = NULL;
    *out_buf  = NULL;
    if (!text) return 0;
    const size_t slen = strlen(text);
    if (slen == 0) return 0;
    char * buf = (char *) malloc(slen + 1u);
    if (!buf) return 0;
    size_t cap = 32u, n_tok = 0;
    word_tok * toks = (word_tok *) malloc(cap * sizeof(word_tok));
    if (!toks) { free(buf); return 0; }

    size_t bpos = 0;
    const unsigned char * p = (const unsigned char *) text;
    while (*p) {
        while (*p && is_ascii_space(*p)) ++p;
        if (!*p) break;
        const size_t start = bpos;
        while (*p && !is_ascii_space(*p)) {
            const unsigned char ch = *p;
            if (ch < 0x80u) {
                if (ch >= 'A' && ch <= 'Z') buf[bpos++] = (char) (ch - 'A' + 'a');
                else if ((ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9')) buf[bpos++] = (char) ch;
                ++p;
            } else {
                // Keep non-ASCII UTF-8 bytes except common UTF-8 punctuation (U+2000..U+206F).
                if (ch == 0xE2u && p[1] == 0x80u && p[2] >= 0x80u && p[2] <= 0xBFu) {
                    p += 3;
                } else {
                    buf[bpos++] = (char) *p++;
                }
            }
        }
        if (bpos > start) {
            if (n_tok == cap) {
                cap *= 2u;
                word_tok * nt = (word_tok *) realloc(toks, cap * sizeof(word_tok));
                if (!nt) { free(toks); free(buf); return 0; }
                toks = nt;
            }
            toks[n_tok].p = buf + start;
            toks[n_tok].n = bpos - start;
            ++n_tok;
        }
    }
    *out_toks = toks;
    *out_buf  = buf;
    return (int) n_tok;
}

static int tok_eq(const word_tok * a, const word_tok * b) {
    return a->n == b->n && memcmp(a->p, b->p, a->n) == 0;
}

int ore_guard_text_loops(const char * text) {
    word_tok * toks = NULL;
    char *     buf  = NULL;
    const int  n    = tokenize_word_keys(text, &toks, &buf);
    if (n < 12) {
        free(toks);
        free(buf);
        return 0;
    }
    // Condition 1: n >= 12 and max_freq > n / 2.5 (i.e. max_freq * 5 > n * 2).
    int max_f = 0;
    for (int i = 0; i < n; ++i) {
        int c = 1;
        for (int j = i + 1; j < n; ++j) {
            if (tok_eq(&toks[i], &toks[j])) ++c;
        }
        if (c > max_f) max_f = c;
    }
    if (max_f * 5 > n * 2) {
        free(toks);
        free(buf);
        return 1;
    }
    // Condition 2: n >= 24 and len(tidy) < n / 2 (i.e. len(tidy) * 2 < n).
    int is_loop = 0;
    if (n >= 24) {
        word_tok * o = (word_tok *) malloc((size_t) n * sizeof(word_tok));
        if (o) {
            int on = 0;
            for (int i = 0; i < n; ++i) {
                if (is_hesitation(toks[i].p, toks[i].n)) continue;
                o[on++] = toks[i];
                for (int s = 3; s >= 1; --s) {
                    while (on >= 2 * s) {
                        int eq = 1;
                        for (int k = 0; k < s; ++k) {
                            if (!tok_eq(&o[on - s + k], &o[on - 2 * s + k])) { eq = 0; break; }
                        }
                        if (!eq) break;
                        on -= s;
                    }
                }
            }
            if (on * 2 < n) is_loop = 1;
            free(o);
        }
    }
    free(toks);
    free(buf);
    return is_loop;
}

static int text_has_non_space(const char * text) {
    if (!text) return 0;
    for (const unsigned char * p = (const unsigned char *) text; *p; ++p) {
        if (!is_ascii_space(*p)) return 1;
    }
    return 0;
}

int ore_guard_text_says_for(const char * text, double take_seconds) {
    if (!text_has_non_space(text)) return 0;
    word_tok * toks = NULL;
    char *     buf  = NULL;
    const int  n    = tokenize_word_keys(text, &toks, &buf);
    free(toks);
    free(buf);
    if (n <= 0) return 0;
    if (take_seconds > 0.0 && isfinite(take_seconds) && (double) n > 8.0 * take_seconds) return 0;
    return !ore_guard_text_loops(text);
}

int ore_guard_text_says(const char * text) {
    return ore_guard_text_says_for(text, 0.0);
}

static int cmp_double(const void * a, const void * b) {
    const double da = *(const double *) a, db = *(const double *) b;
    return da < db ? -1 : (da > db ? 1 : 0);
}

void ore_guard_doors_from_fddt(const float * fddt4, int T, int * out_narrow_open, int * out_wide_open) {
    int narrow = 0, wide = 0;
    if (fddt4 && T > 0) {
        // 1. Narrow door (EyesDoor): mean long likeness over loudest fifth (quantile 0.8) < 0.33.
        double * louds = (double *) malloc((size_t) T * sizeof(double));
        int      nv    = 0;
        if (louds) {
            for (int t = 0; t < T; ++t) {
                const float lk = fddt4[4 * t + 1];
                const float en = fddt4[4 * t + 2];
                if (isfinite(lk) && isfinite(en)) louds[nv++] = (double) en;
            }
            if (nv > 0) {
                qsort(louds, (size_t) nv, sizeof(double), cmp_double);
                const double place = 0.8 * (double) (nv - 1);
                const int    below = (int) place;
                const int    above = (below + 1 < nv) ? (below + 1) : (nv - 1);
                const double part  = place - (double) below;
                const double step  = louds[above] - louds[below];
                const double thr   = part >= 0.5 ? (louds[above] - (1.0 - part) * step)
                                                 : (louds[below] + part * step);
                double sum = 0.0;
                int    cnt = 0;
                for (int t = 0; t < T; ++t) {
                    const float lk = fddt4[4 * t + 1];
                    const float en = fddt4[4 * t + 2];
                    if (isfinite(lk) && isfinite(en) && (double) en >= thr) {
                        sum += (double) lk;
                        ++cnt;
                    }
                }
                if (cnt > 0 && (float) (sum / (double) cnt) < 0.33f) narrow = 1;
            }
            free(louds);
        }
        // 2. Wide door: narrow OR VoiceCleaning.shouldClean (>=12 voiced, >=20% short < 0.25).
        int voiced = 0, other = 0;
        for (int t = 0; t < T; ++t) {
            const float sh = fddt4[4 * t + 0];
            const float vf = fddt4[4 * t + 3];
            if (isfinite(vf) && vf > 0.5f && isfinite(sh)) {
                ++voiced;
                if (sh < 0.25f) ++other;
            }
        }
        const int should_clean = (voiced >= 12 && (double) other / (double) voiced >= 0.20);
        wide = narrow || should_clean;
    }
    if (out_narrow_open) *out_narrow_open = narrow;
    if (out_wide_open) *out_wide_open = wide;
}

static ore_guard_pick pick_calm(const ore_guard_rule_in * in, const char ** out_text) {
    if (in->narrow_door_open && ore_guard_text_says_for(in->text_K, in->take_seconds)) {
        if (out_text) *out_text = in->text_K;
        return ORE_GUARD_PICK_K;
    }
    if (out_text) *out_text = in->text_N ? in->text_N : "";
    return ORE_GUARD_PICK_N;
}

ore_guard_pick ore_guard_rule(const ore_guard_rule_in * in, const char ** out_text) {
    if (!in) {
        if (out_text) *out_text = "";
        return ORE_GUARD_PICK_EMPTY;
    }
    const char * n_txt = in->text_N ? in->text_N : "";
    if (!in->camera_on || !in->wide_door_open) {
        if (out_text) *out_text = n_txt;
        return ORE_GUARD_PICK_N;
    }
    const float border = (in->border > 0.0f && isfinite(in->border)) ? in->border : ORE_GUARD_DEFAULT_BORDER;
    const float floor  = (in->lip_sync_floor > 0.0f && isfinite(in->lip_sync_floor))
                             ? in->lip_sync_floor
                             : ORE_GUARD_DEFAULT_FLOOR;

    const char *   chosen_txt = "";
    ore_guard_pick pick       = ORE_GUARD_PICK_EMPTY;
    if (in->face_steps < ORE_GUARD_MIN_FACE_STEPS) {
        pick = pick_calm(in, &chosen_txt);
    } else if (!text_has_non_space(in->text_E) && !text_has_non_space(in->text_L)) {
        // Point 2: E and L both without a word -> silent owner (then Floor, point 5).
        pick       = ORE_GUARD_PICK_EMPTY;
        chosen_txt = "";
    } else if (isfinite(in->guard_score) && in->guard_score >= border) {
        // Point 3: guard believes this mouth -> E if says, else L if says, else CALM.
        if (ore_guard_text_says_for(in->text_E, in->take_seconds)) {
            pick       = ORE_GUARD_PICK_E;
            chosen_txt = in->text_E;
        } else if (ore_guard_text_says_for(in->text_L, in->take_seconds)) {
            pick       = ORE_GUARD_PICK_L;
            chosen_txt = in->text_L;
        } else {
            pick = pick_calm(in, &chosen_txt);
        }
    } else {
        // Point 4: guard rejects mouth -> CALM.
        pick = pick_calm(in, &chosen_txt);
    }

    // Point 5 (Floor): nothing stands, writer without Lock has words, and mouth sync >= floor.
    const char * floor_txt = in->text_floor ? in->text_floor : n_txt;
    if (!text_has_non_space(chosen_txt) && text_has_non_space(floor_txt) &&
        isfinite(in->lip_sync_score) && in->lip_sync_score >= floor) {
        pick       = ORE_GUARD_PICK_FLOOR;
        chosen_txt = floor_txt;
    }
    if (out_text) *out_text = chosen_txt;
    return pick;
}

int ore_guard_needs_calm_k(const ore_guard_rule_in * in) {
    if (!in || !in->camera_on || !in->wide_door_open || !in->narrow_door_open) return 0;
    if (in->face_steps < ORE_GUARD_MIN_FACE_STEPS) return 1;
    if (!text_has_non_space(in->text_E) && !text_has_non_space(in->text_L)) return 0;
    const float border = (in->border > 0.0f && isfinite(in->border)) ? in->border : ORE_GUARD_DEFAULT_BORDER;
    if (isfinite(in->guard_score) && in->guard_score >= border) {
        return !(ore_guard_text_says_for(in->text_E, in->take_seconds) ||
                 ore_guard_text_says_for(in->text_L, in->take_seconds));
    }
    return 1;
}
