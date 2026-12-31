// ore_scribe_mouth.c - "ORMOUTH1" mouth-adapter sidecar loader, validator,
// temporal 6-block frontend, and CPU per-layer/end conditioning for ore_scribe.
//
// Plain C11, zero external dependencies; matches engine/scripts/check-symbols.sh.
#include "ore_scribe_mouth.h"

#include <limits.h>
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

#define ORMOUTH_HEADER_BYTES 32u
#define ORMOUTH_ALIGN        64u
#define ORMOUTH_MAX_DIM      4096

ORE_INLINE uint32_t mouth_rd32(const uint8_t * p) {
    uint32_t v;
    memcpy(&v, p, 4);
    return v;
}

ORE_INLINE uint64_t mouth_align64(uint64_t n) {
    return (n + (ORMOUTH_ALIGN - 1u)) & ~(uint64_t) (ORMOUTH_ALIGN - 1u);
}

static uint32_t mouth_crc32(const uint8_t * data, size_t len) {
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

static int mouth_check_floats(const float * p, size_t n) {
    for (size_t i = 0; i < n; ++i) {
        if (!isfinite(p[i])) return 0;
    }
    return 1;
}

static int mouth_hex_nibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static int mouth_parse_hex32(const char * s, size_t len, uint8_t out[32]) {
    if (len != 64u) return 0;
    for (int i = 0; i < 32; ++i) {
        const int hi = mouth_hex_nibble(s[2 * i]);
        const int lo = mouth_hex_nibble(s[2 * i + 1]);
        if (hi < 0 || lo < 0) return 0;
        out[i] = (uint8_t) ((hi << 4) | lo);
    }
    return 1;
}

// ---- Minimal bounds-checked JSON parser for ORMOUTH1 header -----------------

typedef struct {
    const char * p;
    const char * end;
    int          err;
} jcur;

static void j_ws(jcur * c) {
    while (c->p < c->end) {
        const char ch = *c->p;
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') ++c->p;
        else break;
    }
}

static int j_expect(jcur * c, char ch) {
    j_ws(c);
    if (c->p >= c->end || *c->p != ch) {
        c->err = 1;
        return 0;
    }
    ++c->p;
    return 1;
}

// Parses a plain JSON string without escapes (all ORMOUTH1 keys/names/hex are plain ASCII).
static int j_str(jcur * c, const char ** out, size_t * out_len) {
    j_ws(c);
    if (c->p >= c->end || *c->p != '"') {
        c->err = 1;
        return 0;
    }
    ++c->p;
    const char * start = c->p;
    while (c->p < c->end && *c->p != '"') {
        if ((unsigned char) *c->p < 0x20u || *c->p == '\\') {
            c->err = 1;
            return 0;
        }
        ++c->p;
    }
    if (c->p >= c->end) {
        c->err = 1;
        return 0;
    }
    *out     = start;
    *out_len = (size_t) (c->p - start);
    ++c->p;
    return 1;
}

static int j_u64(jcur * c, uint64_t * out) {
    j_ws(c);
    if (c->p >= c->end || *c->p < '0' || *c->p > '9') {
        c->err = 1;
        return 0;
    }
    uint64_t v = 0;
    while (c->p < c->end && *c->p >= '0' && *c->p <= '9') {
        const uint64_t d = (uint64_t) (*c->p - '0');
        if (v > (UINT64_MAX - d) / 10u) {
            c->err = 1;
            return 0;
        }
        v = v * 10u + d;
        ++c->p;
    }
    *out = v;
    return 1;
}

static int j_skip_value(jcur * c, int depth) {
    if (depth > 16) {
        c->err = 1;
        return 0;
    }
    j_ws(c);
    if (c->p >= c->end) {
        c->err = 1;
        return 0;
    }
    const char ch = *c->p;
    if (ch == '"') {
        ++c->p;
        while (c->p < c->end && *c->p != '"') {
            if (*c->p == '\\') {
                ++c->p;
                if (c->p >= c->end) { c->err = 1; return 0; }
            }
            ++c->p;
        }
        if (c->p >= c->end) { c->err = 1; return 0; }
        ++c->p;
        return 1;
    }
    if (ch == '{') {
        ++c->p;
        j_ws(c);
        if (c->p < c->end && *c->p == '}') { ++c->p; return 1; }
        for (;;) {
            const char * k;
            size_t       kl;
            if (!j_str(c, &k, &kl) || !j_expect(c, ':') || !j_skip_value(c, depth + 1)) return 0;
            j_ws(c);
            if (c->p < c->end && *c->p == ',') { ++c->p; continue; }
            return j_expect(c, '}');
        }
    }
    if (ch == '[') {
        ++c->p;
        j_ws(c);
        if (c->p < c->end && *c->p == ']') { ++c->p; return 1; }
        for (;;) {
            if (!j_skip_value(c, depth + 1)) return 0;
            j_ws(c);
            if (c->p < c->end && *c->p == ',') { ++c->p; continue; }
            return j_expect(c, ']');
        }
    }
    if (ch == '-' || (ch >= '0' && ch <= '9')) {
        if (ch == '-') ++c->p;
        if (c->p >= c->end || *c->p < '0' || *c->p > '9') { c->err = 1; return 0; }
        while (c->p < c->end && ((*c->p >= '0' && *c->p <= '9') || *c->p == '.' ||
                                 *c->p == 'e' || *c->p == 'E' || *c->p == '+' || *c->p == '-')) {
            ++c->p;
        }
        return 1;
    }
    if ((size_t) (c->end - c->p) >= 4u && memcmp(c->p, "true", 4) == 0)  { c->p += 4; return 1; }
    if ((size_t) (c->end - c->p) >= 5u && memcmp(c->p, "false", 5) == 0) { c->p += 5; return 1; }
    if ((size_t) (c->end - c->p) >= 4u && memcmp(c->p, "null", 4) == 0)  { c->p += 4; return 1; }
    c->err = 1;
    return 0;
}

static int j_key_eq(const char * k, size_t kl, const char * lit) {
    return strlen(lit) == kl && memcmp(k, lit, kl) == 0;
}

// ---- Tensor binding & file parsing ------------------------------------------

typedef struct {
    const char * name;
    size_t       name_len;
    int          ndim;
    int          s0, s1;
    int          is_i8;
    uint64_t     off;
} mouth_tentry;

static int mouth_bind_vec(const ore_scribe_mouth * mo, const mouth_tentry * te, int expect_len,
                          const float ** dst) {
    if (*dst != NULL) return 0;  // duplicate tensor
    if (te->is_i8 || te->ndim != 1 || te->s0 != expect_len) return 0;
    const uint64_t bytes = (uint64_t) expect_len * 4u;
    if ((te->off & (ORMOUTH_ALIGN - 1u)) != 0u || te->off > mo->size - mo->data_start ||
        bytes > mo->size - mo->data_start - te->off) {
        return 0;
    }
    const float * p = (const float *) (mo->base + mo->data_start + (size_t) te->off);
    if (!mouth_check_floats(p, (size_t) expect_len)) return 0;
    *dst = p;
    return 1;
}

static int mouth_bind_f32_2d(const ore_scribe_mouth * mo, const mouth_tentry * te, int r, int c,
                             const float ** dst) {
    if (*dst != NULL) return 0;
    if (te->is_i8 || te->ndim != 2 || te->s0 != r || te->s1 != c) return 0;
    const uint64_t bytes = (uint64_t) r * (uint64_t) c * 4u;
    if ((te->off & (ORMOUTH_ALIGN - 1u)) != 0u || te->off > mo->size - mo->data_start ||
        bytes > mo->size - mo->data_start - te->off) {
        return 0;
    }
    const float * p = (const float *) (mo->base + mo->data_start + (size_t) te->off);
    if (!mouth_check_floats(p, (size_t) r * (size_t) c)) return 0;
    *dst = p;
    return 1;
}

static int mouth_bind_mat(const ore_scribe_mouth * mo, const mouth_tentry * te, int r, int c,
                          ore_mouth_mat * dst) {
    if (dst->rows != 0) return 0;  // duplicate tensor
    if (te->ndim != 2 || te->s0 != r || te->s1 != c) return 0;
    if ((te->off & (ORMOUTH_ALIGN - 1u)) != 0u || te->off > mo->size - mo->data_start) return 0;
    const size_t avail = mo->size - mo->data_start - (size_t) te->off;
    const size_t base_off = mo->data_start + (size_t) te->off;
    if (!te->is_i8) {
        const uint64_t bytes = (uint64_t) r * (uint64_t) c * 4u;
        if (bytes > avail) return 0;
        const float * p = (const float *) (mo->base + base_off);
        if (!mouth_check_floats(p, (size_t) r * (size_t) c)) return 0;
        dst->rows     = r;
        dst->cols     = c;
        dst->is_i8    = 0;
        dst->f32      = p;
        dst->scales   = NULL;
        dst->q        = NULL;
        dst->blob_off = base_off;
        dst->q_off    = 0u;
    } else {
        const uint64_t sc_pad = mouth_align64((uint64_t) r * 4u);
        const uint64_t q_bytes = (uint64_t) r * (uint64_t) c;
        if (sc_pad > avail || q_bytes > avail - sc_pad) return 0;
        const float * sc = (const float *) (mo->base + base_off);
        if (!mouth_check_floats(sc, (size_t) r)) return 0;
        dst->rows     = r;
        dst->cols     = c;
        dst->is_i8    = 1;
        dst->f32      = NULL;
        dst->scales   = sc;
        dst->q        = (const int8_t *) (mo->base + base_off + (size_t) sc_pad);
        dst->blob_off = base_off;
        dst->q_off    = base_off + (size_t) sc_pad;
    }
    return 1;
}

static const char * mouth_find_char(const char * s, char ch, size_t n) {
    for (size_t i = 0; i < n; ++i) {
        if (s[i] == ch) return s + i;
    }
    return NULL;
}

static int parse_small_int(const char * s, size_t len, int * out) {
    if (len == 0 || len > 3) return 0;
    int v = 0;
    for (size_t i = 0; i < len; ++i) {
        if (s[i] < '0' || s[i] > '9') return 0;
        v = v * 10 + (s[i] - '0');
    }
    *out = v;
    return 1;
}

static int mouth_route_tensor(ore_scribe_mouth * mo, const mouth_tentry * te) {
    const char * n  = te->name;
    const size_t nl = te->name_len;
    const int    D  = mo->mouth_dim;
    const int    A  = mo->adapter_dim;

    const int    E  = mo->sees_dim;

    if (E > 0) {
        if (j_key_eq(n, nl, "sees.norm.w")) return mouth_bind_vec(mo, te, E, &mo->sees_norm_w);
        if (j_key_eq(n, nl, "sees.norm.b")) return mouth_bind_vec(mo, te, E, &mo->sees_norm_b);
        if (j_key_eq(n, nl, "sees.w"))      return mouth_bind_mat(mo, te, D, E, &mo->sees_w);
        if (j_key_eq(n, nl, "sees.b"))      return mouth_bind_vec(mo, te, D, &mo->sees_b);
    }
    if (j_key_eq(n, nl, "norm.w")) return mouth_bind_vec(mo, te, 2 * D, &mo->norm_w);
    if (j_key_eq(n, nl, "norm.b")) return mouth_bind_vec(mo, te, 2 * D, &mo->norm_b);
    if (j_key_eq(n, nl, "inn.w"))  return mouth_bind_mat(mo, te, D, 2 * D, &mo->inn_w);
    if (j_key_eq(n, nl, "inn.b"))  return mouth_bind_vec(mo, te, D, &mo->inn_b);

    // Temporal blocks: "t.<i>.<subname>"
    if (nl > 4u && n[0] == 't' && n[1] == '.') {
        const char * dot = mouth_find_char(n + 2, '.', nl - 2);
        int          bi  = -1;
        if (!dot || !parse_small_int(n + 2, (size_t) (dot - (n + 2)), &bi) || bi < 0 || bi >= mo->time_blocks) {
            return 0;
        }
        const char *     sub = dot + 1;
        const size_t     sl  = (size_t) ((n + nl) - sub);
        ore_mouth_tblock * b = &mo->tblk[bi];
        if (j_key_eq(sub, sl, "dw.w")) return mouth_bind_f32_2d(mo, te, mo->window, D, &b->dw_w);
        if (j_key_eq(sub, sl, "dw.b")) return mouth_bind_vec(mo, te, D, &b->dw_b);
        if (j_key_eq(sub, sl, "up.w")) return mouth_bind_mat(mo, te, 3 * D, D, &b->up_w);
        if (j_key_eq(sub, sl, "up.b")) return mouth_bind_vec(mo, te, 3 * D, &b->up_b);
        if (j_key_eq(sub, sl, "dn.w")) return mouth_bind_mat(mo, te, D, 3 * D, &b->dn_w);
        if (j_key_eq(sub, sl, "dn.b")) return mouth_bind_vec(mo, te, D, &b->dn_b);
        return 0;
    }

    // Adapter places: "at.<L>.<subname>" or "at.end.<subname>"
    if (nl > 5u && memcmp(n, "at.", 3) == 0) {
        const char * dot = mouth_find_char(n + 3, '.', nl - 3);
        if (!dot) return 0;
        const size_t     id_len = (size_t) (dot - (n + 3));
        ore_mouth_place * pl    = NULL;
        int               W     = 0;
        if (j_key_eq(n + 3, id_len, "end")) {
            pl = &mo->end;
            W  = mo->end_width;
        } else {
            int li = -1;
            if (!parse_small_int(n + 3, id_len, &li) || li < 0 || li >= mo->n_layers) return 0;
            pl = &mo->layers[li];
            W  = mo->width;
        }
        const char * sub = dot + 1;
        const size_t sl  = (size_t) ((n + nl) - sub);
        if (j_key_eq(sub, sl, "norm.w")) return mouth_bind_vec(mo, te, W, &pl->norm_w);
        if (j_key_eq(sub, sl, "norm.b")) return mouth_bind_vec(mo, te, W, &pl->norm_b);
        if (j_key_eq(sub, sl, "down.w")) return mouth_bind_mat(mo, te, A, W, &pl->down_w);
        if (j_key_eq(sub, sl, "down.b")) return mouth_bind_vec(mo, te, A, &pl->down_b);
        if (j_key_eq(sub, sl, "film.w")) return mouth_bind_mat(mo, te, 2 * A, D, &pl->film_w);
        if (j_key_eq(sub, sl, "film.b")) return mouth_bind_vec(mo, te, 2 * A, &pl->film_b);
        if (j_key_eq(sub, sl, "up.w"))   return mouth_bind_mat(mo, te, W, A, &pl->up_w);
        return 0;
    }
    return 0;
}

static int mouth_parse_tensor_obj(jcur * c, mouth_tentry * te) {
    memset(te, 0, sizeof(*te));
    int has_n = 0, has_s = 0, has_d = 0, has_o = 0;
    if (!j_expect(c, '{')) return 0;
    j_ws(c);
    if (c->p < c->end && *c->p == '}') { c->err = 1; return 0; }
    for (;;) {
        const char * k;
        size_t       kl;
        if (!j_str(c, &k, &kl) || !j_expect(c, ':')) return 0;
        if (j_key_eq(k, kl, "n")) {
            if (has_n || !j_str(c, &te->name, &te->name_len)) return 0;
            has_n = 1;
        } else if (j_key_eq(k, kl, "d")) {
            const char * dv;
            size_t       dl;
            if (has_d || !j_str(c, &dv, &dl)) return 0;
            if (j_key_eq(dv, dl, "f32")) te->is_i8 = 0;
            else if (j_key_eq(dv, dl, "i8")) te->is_i8 = 1;
            else { c->err = 1; return 0; }
            has_d = 1;
        } else if (j_key_eq(k, kl, "o")) {
            if (has_o || !j_u64(c, &te->off)) return 0;
            has_o = 1;
        } else if (j_key_eq(k, kl, "s")) {
            if (has_s || !j_expect(c, '[')) return 0;
            uint64_t v0 = 0, v1 = 0;
            if (!j_u64(c, &v0) || v0 == 0 || v0 > ORMOUTH_MAX_DIM) { c->err = 1; return 0; }
            te->ndim = 1;
            te->s0   = (int) v0;
            j_ws(c);
            if (c->p < c->end && *c->p == ',') {
                ++c->p;
                if (!j_u64(c, &v1) || v1 == 0 || v1 > ORMOUTH_MAX_DIM) { c->err = 1; return 0; }
                te->ndim = 2;
                te->s1   = (int) v1;
            }
            if (!j_expect(c, ']')) return 0;
            has_s = 1;
        } else {
            if (!j_skip_value(c, 0)) return 0;
        }
        j_ws(c);
        if (c->p < c->end && *c->p == ',') { ++c->p; continue; }
        if (!j_expect(c, '}')) return 0;
        break;
    }
    return has_n && has_s && has_d && has_o;
}

static int mouth_parse_and_validate(ore_scribe_mouth * mo, const ore_mouth_model_spec * spec, const char ** error) {
    if (!mo->base || mo->size < ORMOUTH_HEADER_BYTES) {
        if (error) *error = "ormouth file too short";
        return 0;
    }
    if (memcmp(mo->base, "ORMOUTH1", 8) != 0) {
        if (error) *error = "not an ORMOUTH1 file";
        return 0;
    }
    const uint32_t ver   = mouth_rd32(mo->base + 8);
    const uint32_t jlen  = mouth_rd32(mo->base + 12);
    const uint32_t crc32 = mouth_rd32(mo->base + 16);
    if (ver != 1u) {
        if (error) *error = "unsupported ORMOUTH1 version";
        return 0;
    }
    for (int i = 20; i < 32; ++i) {
        if (mo->base[i] != 0u) {
            if (error) *error = "non-zero reserved header bytes in ORMOUTH1";
            return 0;
        }
    }
    if (jlen == 0u || (uint64_t) ORMOUTH_HEADER_BYTES + (uint64_t) jlen > (uint64_t) mo->size) {
        if (error) *error = "truncated ORMOUTH1 JSON header";
        return 0;
    }
    const uint64_t dstart = mouth_align64((uint64_t) ORMOUTH_HEADER_BYTES + (uint64_t) jlen);
    if (dstart > (uint64_t) mo->size) {
        if (error) *error = "truncated ORMOUTH1 header padding";
        return 0;
    }
    mo->data_start = (size_t) dstart;
    if (mouth_crc32(mo->base + mo->data_start, mo->size - mo->data_start) != crc32) {
        if (error) *error = "ORMOUTH1 data CRC32 mismatch";
        return 0;
    }

    // Two-pass JSON parse: first metadata & bindings, then tensor list (order-independent).
    const char * jbeg = (const char *) (mo->base + ORMOUTH_HEADER_BYTES);
    const char * jend = jbeg + jlen;
    jcur         c    = { jbeg, jend, 0 };
    if (!j_expect(&c, '{')) {
        if (error) *error = "malformed ORMOUTH1 JSON";
        return 0;
    }
    uint64_t layers = 0, width = 0, end_w = 0, mouth_d = 0, adap = 0, tb = 0, win = 0, steps = 0, sees = 0;
    int      has_l = 0, has_w = 0, has_e = 0, has_d = 0, has_a = 0, has_tb = 0, has_win = 0;
    int      has_ms = 0, has_ls = 0, has_es = 0;
    const char * t_arr_start = NULL;

    j_ws(&c);
    if (c.p >= c.end || *c.p == '}') {
        if (error) *error = "empty ORMOUTH1 JSON";
        return 0;
    }
    for (;;) {
        const char * k;
        size_t       kl;
        if (!j_str(&c, &k, &kl) || !j_expect(&c, ':')) {
            if (error) *error = "malformed ORMOUTH1 JSON key";
            return 0;
        }
        if (j_key_eq(k, kl, "layers"))           { if (!j_u64(&c, &layers)) goto bad_json; has_l = 1; }
        else if (j_key_eq(k, kl, "width"))       { if (!j_u64(&c, &width)) goto bad_json; has_w = 1; }
        else if (j_key_eq(k, kl, "end"))         { if (!j_u64(&c, &end_w)) goto bad_json; has_e = 1; }
        else if (j_key_eq(k, kl, "mouth"))       { if (!j_u64(&c, &mouth_d)) goto bad_json; has_d = 1; }
        else if (j_key_eq(k, kl, "sees"))        { if (!j_u64(&c, &sees) || sees == 0) goto bad_json; }
        else if (j_key_eq(k, kl, "adapter"))     { if (!j_u64(&c, &adap)) goto bad_json; has_a = 1; }
        else if (j_key_eq(k, kl, "time_blocks")) { if (!j_u64(&c, &tb)) goto bad_json; has_tb = 1; }
        else if (j_key_eq(k, kl, "window"))      { if (!j_u64(&c, &win)) goto bad_json; has_win = 1; }
        else if (j_key_eq(k, kl, "steps"))       { if (!j_u64(&c, &steps)) goto bad_json; }
        else if (j_key_eq(k, kl, "model_table_sha256")) {
            const char * s; size_t sl;
            if (!j_str(&c, &s, &sl) || !mouth_parse_hex32(s, sl, mo->model_table_sha256)) goto bad_json;
            has_ms = 1;
        } else if (j_key_eq(k, kl, "lock_sha256")) {
            const char * s; size_t sl;
            if (!j_str(&c, &s, &sl) || !mouth_parse_hex32(s, sl, mo->lock_sha256)) goto bad_json;
            has_ls = 1;
        } else if (j_key_eq(k, kl, "eyes_sha256")) {
            const char * s; size_t sl;
            if (!j_str(&c, &s, &sl) || !mouth_parse_hex32(s, sl, mo->eyes_sha256)) goto bad_json;
            has_es = 1;
        } else if (j_key_eq(k, kl, "t")) {
            j_ws(&c);
            t_arr_start = c.p;
            if (!j_skip_value(&c, 0)) goto bad_json;
        } else {
            if (!j_skip_value(&c, 0)) goto bad_json;
        }
        j_ws(&c);
        if (c.p < c.end && *c.p == ',') { ++c.p; continue; }
        if (!j_expect(&c, '}')) goto bad_json;
        break;
    }
    j_ws(&c);
    if (c.p != c.end || !has_l || !has_w || !has_e || !has_d || !has_a || !has_tb || !has_win ||
        !has_ms || !has_ls || !has_es || !t_arr_start) {
        goto bad_json;
    }

    if (layers == 0 || layers > ORE_MOUTH_MAX_LAYERS || width == 0 || width > ORMOUTH_MAX_DIM ||
        end_w == 0 || end_w > ORMOUTH_MAX_DIM || mouth_d == 0 || mouth_d > ORMOUTH_MAX_DIM ||
        sees > ORMOUTH_MAX_DIM ||
        adap == 0 || adap > ORMOUTH_MAX_DIM || tb == 0 || tb > ORE_MOUTH_MAX_TBLOCKS ||
        win != ORE_MOUTH_WINDOW) {
        if (error) *error = "unsupported ORMOUTH1 dimensions";
        return 0;
    }
    mo->n_layers    = (int) layers;
    mo->width       = (int) width;
    mo->end_width   = (int) end_w;
    mo->mouth_dim   = (int) mouth_d;
    mo->adapter_dim = (int) adap;
    mo->sees_dim    = (int) sees;
    mo->time_blocks = (int) tb;
    mo->window      = (int) win;
    mo->steps       = (int) steps;

    // Validate model, Lock, and optional Eyes SHA-256 bindings.
    if (spec) {
        if (mo->n_layers != spec->n_layers || mo->width != spec->width || mo->end_width != spec->end_width) {
            if (error) *error = "ORMOUTH1 dimensions do not match scribe model";
            return 0;
        }
        if (spec->g) {
            size_t          tlen = 0;
            const uint8_t * tbuf = ore_gguf_tensor_table(spec->g, &tlen);
            uint8_t         dig[32];
            if (!tbuf || tlen == 0u) {
                if (error) *error = "missing scribe tensor table";
                return 0;
            }
            ore_speaker_sha256(tbuf, tlen, dig);
            if (memcmp(dig, mo->model_table_sha256, 32u) != 0) {
                if (error) *error = "ORMOUTH1 model_table_sha256 mismatch";
                return 0;
            }
        }
        if (!spec->lock || !spec->lock->base || spec->lock->size == 0u) {
            if (error) *error = "ORMOUTH1 requires a loaded Voice Lock sidecar";
            return 0;
        }
        {
            uint8_t ldig[32];
            ore_speaker_sha256(spec->lock->base, spec->lock->size, ldig);
            if (memcmp(ldig, mo->lock_sha256, 32u) != 0) {
                if (error) *error = "ORMOUTH1 lock_sha256 mismatch";
                return 0;
            }
        }
        if (spec->expected_eyes_sha256 &&
            memcmp(spec->expected_eyes_sha256, mo->eyes_sha256, 32u) != 0) {
            if (error) *error = "ORMOUTH1 eyes_sha256 mismatch";
            return 0;
        }
    }

    // Second pass: parse & bind every tensor entry in "t".
    {
        jcur tc = { t_arr_start, jend, 0 };
        if (!j_expect(&tc, '[')) goto bad_json;
        const int expect_total = 6 * mo->time_blocks + 4 + (mo->n_layers + 1) * 7 + (mo->sees_dim > 0 ? 4 : 0);
        int       bound        = 0;
        j_ws(&tc);
        if (tc.p < tc.end && *tc.p == ']') {
            if (error) *error = "empty ORMOUTH1 tensor table";
            return 0;
        }
        for (;;) {
            mouth_tentry te;
            if (!mouth_parse_tensor_obj(&tc, &te)) {
                if (error) *error = "malformed ORMOUTH1 tensor entry";
                return 0;
            }
            if (!mouth_route_tensor(mo, &te)) {
                if (error) *error = "unexpected, duplicate, or out-of-bounds ORMOUTH1 tensor";
                return 0;
            }
            ++bound;
            j_ws(&tc);
            if (tc.p < tc.end && *tc.p == ',') { ++tc.p; continue; }
            if (!j_expect(&tc, ']')) goto bad_json;
            break;
        }
        if (bound != expect_total) {
            if (error) *error = "missing required ORMOUTH1 tensor";
            return 0;
        }
    }
    return 1;

bad_json:
    if (error) *error = "malformed ORMOUTH1 JSON header";
    return 0;
}

static int mouth_map_file(ore_scribe_mouth * mo, const char * path, const char ** error) {
#if defined(_WIN32)
    HANDLE f = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (f == INVALID_HANDLE_VALUE) {
        if (error) *error = "cannot open ormouth file";
        return 0;
    }
    LARGE_INTEGER sz;
    if (!GetFileSizeEx(f, &sz) || sz.QuadPart < (LONGLONG) ORMOUTH_HEADER_BYTES ||
        (uint64_t) sz.QuadPart > (uint64_t) SIZE_MAX) {
        CloseHandle(f);
        if (error) *error = "invalid ormouth file size";
        return 0;
    }
    HANDLE m = CreateFileMappingA(f, NULL, PAGE_READONLY, 0, 0, NULL);
    if (!m) { CloseHandle(f); if (error) *error = "cannot map ormouth file"; return 0; }
    void * p = MapViewOfFile(m, FILE_MAP_READ, 0, 0, 0);
    if (!p) { CloseHandle(m); CloseHandle(f); if (error) *error = "cannot view ormouth file"; return 0; }
    mo->win_file    = f;
    mo->win_mapping = m;
    mo->base        = (const uint8_t *) p;
    mo->size        = (size_t) sz.QuadPart;
    mo->is_mmap     = 1;
    return 1;
#else
    const int fd = open(path, O_RDONLY);
    if (fd < 0) {
        if (error) *error = "cannot open ormouth file";
        return 0;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size < (off_t) ORMOUTH_HEADER_BYTES) {
        close(fd);
        if (error) *error = "invalid ormouth file size";
        return 0;
    }
    // Shared: Metal copies every page of a private mapping. See map_file in ore_gguf.c.
    void * p = mmap(NULL, (size_t) st.st_size, PROT_READ, MAP_SHARED, fd, 0);
    close(fd);
    if (p == MAP_FAILED) {
        if (error) *error = "cannot map ormouth file";
        return 0;
    }
    mo->base    = (const uint8_t *) p;
    mo->size    = (size_t) st.st_size;
    mo->is_mmap = 1;
    return 1;
#endif
}

void ore_mouth_close(ore_scribe_mouth * mo) {
    if (!mo) return;
    if (mo->is_mmap) {
#if defined(_WIN32)
        if (mo->base) UnmapViewOfFile(mo->base);
        if (mo->win_mapping) CloseHandle((HANDLE) mo->win_mapping);
        if (mo->win_file) CloseHandle((HANDLE) mo->win_file);
#else
        if (mo->base) munmap((void *) mo->base, mo->size);
#endif
    } else {
        ore_free((void *) mo->base);
    }
    free(mo);
}

ore_scribe_mouth * ore_mouth_open_file(const char * path, const ore_mouth_model_spec * spec, const char ** error) {
    if (!path || !*path) {
        if (error) *error = "no ormouth path";
        return NULL;
    }
    ore_scribe_mouth * mo = (ore_scribe_mouth *) calloc(1, sizeof(*mo));
    if (!mo) {
        if (error) *error = "out of memory";
        return NULL;
    }
    if (!mouth_map_file(mo, path, error) || !mouth_parse_and_validate(mo, spec, error)) {
        ore_mouth_close(mo);
        return NULL;
    }
    if (error) *error = NULL;
    return mo;
}

ore_scribe_mouth * ore_mouth_open_memory(const void * bytes, size_t size, const ore_mouth_model_spec * spec,
                                         const char ** error) {
    if (!bytes || size < ORMOUTH_HEADER_BYTES) {
        if (error) *error = "invalid ormouth buffer";
        return NULL;
    }
    ore_scribe_mouth * mo = (ore_scribe_mouth *) calloc(1, sizeof(*mo));
    if (!mo) {
        if (error) *error = "out of memory";
        return NULL;
    }
    uint8_t * copy = (uint8_t *) ore_alloc(size);
    if (!copy) {
        free(mo);
        if (error) *error = "out of memory";
        return NULL;
    }
    memcpy(copy, bytes, size);
    mo->base    = copy;
    mo->size    = size;
    mo->is_mmap = 0;
    if (!mouth_parse_and_validate(mo, spec, error)) {
        ore_mouth_close(mo);
        return NULL;
    }
    if (error) *error = NULL;
    return mo;
}

// ---- Per-session state management -------------------------------------------

ore_status ore_mouth_set_input(ore_mouth_state * st, const float * f256, const uint8_t * seen, int P, int mouth_dim) {
    if (!st || P < 0 || mouth_dim <= 0) return ORE_ERR_INVALID;
    if (P == 0 || !f256 || !seen) {
        if (P > 0 && (!f256 || !seen)) return ORE_ERR_INVALID;
        st->P          = 0;
        st->any_face   = 0;
        st->sample_off = 0;
        st->valid_p    = 0;
        ore_mouth_state_trim(st);
        ++st->state_rev;
        return ORE_OK;
    }
    const size_t nf = (size_t) P * (size_t) mouth_dim;
    for (size_t i = 0; i < nf; ++i) {
        if (!isfinite(f256[i])) return ORE_ERR_INVALID;
    }

    // Detect exact unchanged prefix so streaming updates only recompute the tail.
    int same_p = 0;
    if (st->f_in.p && st->seen && st->P > 0) {
        const int lim = ORE_MIN(st->P, P);
        const size_t row_bytes = (size_t) mouth_dim * sizeof(float);
        while (same_p < lim) {
            const uint8_t ns = seen[same_p] ? 1u : 0u;
            if (st->seen[same_p] != ns ||
                memcmp(st->f_in.p + (size_t) same_p * (size_t) mouth_dim,
                       f256 + (size_t) same_p * (size_t) mouth_dim, row_bytes) != 0) {
                break;
            }
            ++same_p;
        }
        if (st->computed && P == st->P && same_p == P) {
            st->sample_off = 0;
            return ORE_OK;
        }
    }

    float * dst = ore_buf_need(&st->f_in, nf);
    if (!dst) return ORE_ERR_MEMORY;
    if ((size_t) P > st->seen_cap) {
        uint8_t * ns = (uint8_t *) realloc(st->seen, (size_t) P);
        if (!ns) return ORE_ERR_MEMORY;
        st->seen     = ns;
        st->seen_cap = (size_t) P;
    }
    memcpy(dst, f256, nf * sizeof(float));
    int any = 0;
    for (int i = 0; i < P; ++i) {
        st->seen[i] = seen[i] ? 1u : 0u;
        any |= (st->seen[i] != 0u);
    }
    st->valid_p    = st->computed ? same_p : ORE_MIN(st->valid_p, same_p);
    st->P          = P;
    st->any_face   = any;
    st->sample_off = 0;
    st->computed   = 0;
    ++st->state_rev;
    return ORE_OK;
}

void ore_mouth_set_offset(ore_mouth_state * st, int sample_offset) {
    if (!st) return;
    if (sample_offset < 0) sample_offset = 0;
    st->sample_off = sample_offset;
}

void ore_mouth_state_trim(ore_mouth_state * st) {
    if (!st) return;
    ore_free(st->mouth_a.p);
    memset(&st->mouth_a, 0, sizeof(st->mouth_a));
    free(st->face);
    st->face     = NULL;
    st->face_cap = 0;
    st->S        = 0;
    st->computed = 0;
    st->valid_p  = 0;
    if (st->P == 0) {
        ore_free(st->f_in.p);
        memset(&st->f_in, 0, sizeof(st->f_in));
        free(st->seen);
        st->seen     = NULL;
        st->seen_cap = 0;
    }
}

void ore_mouth_state_free(ore_mouth_state * st) {
    if (!st) return;
    ore_mouth_state_trim(st);
    ore_free(st->f_in.p);
    free(st->seen);
    memset(st, 0, sizeof(*st));
}

// ---- Exact CPU math (matches mouth_file.py) ---------------------------------

// y[r] = sum_c W[r, c] * x[c] + (bias ? bias[r] : 0)  (or accumulate into y when add != 0)
static void mouth_matvec(const ore_mouth_mat * W, const float * bias, const float * x, float * y, int add) {
    const int R = W->rows, C = W->cols;
    if (!W->is_i8) {
        for (int r = 0; r < R; ++r) {
            const float * wr  = W->f32 + (size_t) r * (size_t) C;
            float         acc = bias ? bias[r] : 0.0f;
            int           c   = 0;
            float         s0 = 0.0f, s1 = 0.0f, s2 = 0.0f, s3 = 0.0f;
            for (; c + 3 < C; c += 4) {
                s0 = fmaf(wr[c + 0], x[c + 0], s0);
                s1 = fmaf(wr[c + 1], x[c + 1], s1);
                s2 = fmaf(wr[c + 2], x[c + 2], s2);
                s3 = fmaf(wr[c + 3], x[c + 3], s3);
            }
            acc += (s0 + s1) + (s2 + s3);
            for (; c < C; ++c) acc = fmaf(wr[c], x[c], acc);
            if (add) y[r] += acc;
            else     y[r]  = acc;
        }
    } else {
        for (int r = 0; r < R; ++r) {
            const int8_t * qr = W->q + (size_t) r * (size_t) C;
            float          s0 = 0.0f, s1 = 0.0f, s2 = 0.0f, s3 = 0.0f;
            int            c  = 0;
            for (; c + 3 < C; c += 4) {
                s0 = fmaf((float) qr[c + 0], x[c + 0], s0);
                s1 = fmaf((float) qr[c + 1], x[c + 1], s1);
                s2 = fmaf((float) qr[c + 2], x[c + 2], s2);
                s3 = fmaf((float) qr[c + 3], x[c + 3], s3);
            }
            float sum = (s0 + s1) + (s2 + s3);
            for (; c < C; ++c) sum = fmaf((float) qr[c], x[c], sum);
            const float v = fmaf(sum, W->scales[r], bias ? bias[r] : 0.0f);
            if (add) y[r] += v;
            else     y[r]  = v;
        }
    }
}

void ore_mouth_look(const ore_scribe_mouth * mo, const float * rows, const uint8_t * seen, int P, float * out) {
    const int E = mo->sees_dim, D = mo->mouth_dim;
    float     x[ORMOUTH_MAX_DIM];
    for (int k = 0; k < P; ++k) {
        const float * v = rows + (size_t) k * (size_t) E;
        float *       y = out + (size_t) k * (size_t) D;
        if (!seen[k]) {
            memset(y, 0, (size_t) D * sizeof(float));
            continue;
        }
        double mean = 0.0, var = 0.0;
        for (int i = 0; i < E; ++i) mean += v[i];
        mean /= E;
        for (int i = 0; i < E; ++i) var += (v[i] - mean) * (v[i] - mean);
        const double scale = 1.0 / sqrt(var / E + 1e-5);
        for (int i = 0; i < E; ++i) {
            x[i] = (float) ((v[i] - mean) * scale) * mo->sees_norm_w[i] + mo->sees_norm_b[i];
        }
        mouth_matvec(&mo->sees_w, mo->sees_b, x, y, 0);
    }
}

typedef struct {
    const ore_mouth_tblock * blk;
    const float *            x;   // [P][D]
    float *                  nx;  // [P][D]
    int                      P, D;
} mouth_tb_ctx;

static void job_mouth_tblock(void * v, int begin, int end, int th) {
    const mouth_tb_ctx *     c = (const mouth_tb_ctx *) v;
    const ore_mouth_tblock * b = c->blk;
    const int                P = c->P, D = c->D, H = 3 * D;
    (void) th;
    float y[ORMOUTH_MAX_DIM];
    float h[ORMOUTH_MAX_DIM];
    for (int k = begin; k < end; ++k) {
        // 9-tap depthwise conv with zero padding outside [0, P).
        for (int d = 0; d < D; ++d) y[d] = b->dw_b[d];
        for (int tap = 0; tap < ORE_MOUTH_WINDOW; ++tap) {
            const int src_k = k + tap - 4;
            if (src_k < 0 || src_k >= P) continue;
            const float * xk = c->x + (size_t) src_k * (size_t) D;
            const float * wk = b->dw_w + (size_t) tap * (size_t) D;
            for (int d = 0; d < D; ++d) y[d] = fmaf(xk[d], wk[d], y[d]);
        }
        mouth_matvec(&b->up_w, b->up_b, y, h, 0);
        for (int i = 0; i < H; ++i) {
            if (h[i] < 0.0f) h[i] = 0.0f;
        }
        float * out = c->nx + (size_t) k * (size_t) D;
        memcpy(out, c->x + (size_t) k * (size_t) D, (size_t) D * sizeof(float));
        mouth_matvec(&b->dn_w, b->dn_b, h, out, 1);
    }
}

typedef struct {
    const ore_scribe_mouth * mo;
    const ore_kernels *      k;
    const float *            x;     // [sub_P][D] representing global [p_lo .. P)
    const uint8_t *          face;  // [S]
    float *                  a;     // [S][D]
    int                      P, p_lo, s_start, S, D;
} mouth_inn_ctx;

static void job_mouth_inn(void * v, int begin, int end, int th) {
    const mouth_inn_ctx *    c  = (const mouth_inn_ctx *) v;
    const ore_scribe_mouth * mo = c->mo;
    const int                P = c->P, p_lo = c->p_lo, D = c->D;
    (void) th;
    float pair[ORMOUTH_MAX_DIM];
    float vn[ORMOUTH_MAX_DIM];
    for (int idx = begin; idx < end; ++idx) {
        const int t   = c->s_start + idx;
        float *   dst = c->a + (size_t) t * (size_t) D;
        if (!c->face[t]) {
            memset(dst, 0, (size_t) D * sizeof(float));
            continue;
        }
        const int i0 = 2 * t;
        const int i1 = i0 + 1;
        memcpy(pair, c->x + (size_t) (i0 - p_lo) * (size_t) D, (size_t) D * sizeof(float));
        if (i1 < P) memcpy(pair + D, c->x + (size_t) (i1 - p_lo) * (size_t) D, (size_t) D * sizeof(float));
        else        memset(pair + D, 0, (size_t) D * sizeof(float));
        c->k->layer_norm(pair, vn, 2 * D, mo->norm_w, mo->norm_b, 1e-5f);
        mouth_matvec(&mo->inn_w, mo->inn_b, vn, dst, 0);
    }
}

int ore_mouth_ensure_computed(const ore_scribe_mouth * mo, uint64_t mouth_gen, ore_mouth_state * st,
                              const ore_kernels * k, ore_pool * pool) {
    if (!mo || !st || !k) return 0;
    if (st->P <= 0 || !st->any_face) return 1;
    if (st->computed && st->comp_gen == mouth_gen && st->mouth_a.p != NULL && st->face != NULL) return 1;

    const int P   = st->P;
    const int D   = mo->mouth_dim;
    const int S   = (P + 1) / 2;
    const int rad = 4 * mo->time_blocks;

    // Preserve already-valid prefix rows [0 .. s_keep) when extending incrementally.
    int s_keep = 0;
    if (st->comp_gen == mouth_gen && st->mouth_a.p != NULL && st->face != NULL &&
        st->S > 0 && st->valid_p > 2 * rad) {
        s_keep = (st->valid_p - rad) / 2;
        if (s_keep > st->S) s_keep = st->S;
        if (s_keep > S)     s_keep = S;
    }

    const size_t want_a = (size_t) S * (size_t) D;
    if (want_a > st->mouth_a.cap) {
        float * na = (float *) ore_alloc(want_a * sizeof(float));
        if (!na) return 0;
        if (s_keep > 0 && st->mouth_a.p) {
            memcpy(na, st->mouth_a.p, (size_t) s_keep * (size_t) D * sizeof(float));
        }
        ore_free(st->mouth_a.p);
        st->mouth_a.p   = na;
        st->mouth_a.cap = want_a;
    }
    float * a_dst = st->mouth_a.p;
    if ((size_t) S > st->face_cap) {
        uint8_t * nf = (uint8_t *) realloc(st->face, (size_t) S);
        if (!nf) return 0;
        st->face     = nf;
        st->face_cap = (size_t) S;
    }
    for (int t = s_keep; t < S; ++t) {
        const uint8_t s0 = st->seen[2 * t];
        const uint8_t s1 = (2 * t + 1 < P) ? st->seen[2 * t + 1] : 0u;
        st->face[t]      = (s0 | s1) ? 1u : 0u;
    }

    const int s_todo = S - s_keep;
    if (s_todo > 0) {
        const int p_need = 2 * s_keep;
        const int p_lo   = ORE_MAX(0, p_need - rad);
        const int sub_P  = P - p_lo;

        float * buf0 = (float *) ore_alloc((size_t) sub_P * (size_t) D * sizeof(float));
        float * buf1 = (float *) ore_alloc((size_t) sub_P * (size_t) D * sizeof(float));
        if (!buf0 || !buf1) {
            ore_free(buf0);
            ore_free(buf1);
            return 0;
        }
        memcpy(buf0, st->f_in.p + (size_t) p_lo * (size_t) D, (size_t) sub_P * (size_t) D * sizeof(float));

        float * cur = buf0, * nxt = buf1;
        for (int bi = 0; bi < mo->time_blocks; ++bi) {
            mouth_tb_ctx ctx = { &mo->tblk[bi], cur, nxt, sub_P, D };
            if (pool && sub_P >= 16) ore_parallel_for(pool, sub_P, 8, job_mouth_tblock, &ctx);
            else                     job_mouth_tblock(&ctx, 0, sub_P, 0);
            float * tmp = cur;
            cur         = nxt;
            nxt         = tmp;
        }

        mouth_inn_ctx ictx = { mo, k, cur, st->face, a_dst, P, p_lo, s_keep, S, D };
        if (pool && s_todo >= 16) ore_parallel_for(pool, s_todo, 8, job_mouth_inn, &ictx);
        else                      job_mouth_inn(&ictx, 0, s_todo, 0);

        ore_free(buf0);
        ore_free(buf1);
    }

    st->S        = S;
    st->computed = 1;
    st->valid_p  = P;
    st->comp_gen = mouth_gen;
    ++st->state_rev;
    return 1;
}

typedef struct {
    const ore_mouth_place * pl;
    const ore_kernels *     k;
    const float *           mouth_a;  // [S][D]
    const int *             act_t;    // [n_act]
    const int *             act_m;    // [n_act]
    float *                 x;        // [T][W]
    int                     W, D, A;
} mouth_place_ctx;

static void job_mouth_place(void * v, int begin, int end, int th) {
    const mouth_place_ctx * c  = (const mouth_place_ctx *) v;
    const ore_mouth_place * pl = c->pl;
    const int               W = c->W, D = c->D, A = c->A;
    (void) th;
    float xn[ORMOUTH_MAX_DIM];
    float z[ORMOUTH_MAX_DIM];
    float gh[ORMOUTH_MAX_DIM];
    for (int idx = begin; idx < end; ++idx) {
        const int     t  = c->act_t[idx];
        const int     mi = c->act_m[idx];
        float *       xt = c->x + (size_t) t * (size_t) W;
        const float * am = c->mouth_a + (size_t) mi * (size_t) D;

        c->k->layer_norm(xt, xn, W, pl->norm_w, pl->norm_b, 1e-5f);
        mouth_matvec(&pl->down_w, pl->down_b, xn, z, 0);
        mouth_matvec(&pl->film_w, pl->film_b, am, gh, 0);
        for (int j = 0; j < A; ++j) {
            const float zv = z[j] * (1.0f + tanhf(gh[j])) + gh[A + j];
            z[j]           = zv / (1.0f + expf(-zv));
        }
        mouth_matvec(&pl->up_w, NULL, z, xt, 1);
    }
}

void ore_mouth_apply_place(const ore_scribe_mouth * mo, const ore_mouth_state * st, const ore_kernels * k,
                           ore_pool * pool, int layer_idx, int T, float * x, int * oom) {
    if (!mo || !st || !k || !x || T <= 0 || st->S <= 0 || !st->face || !st->mouth_a.p || (oom && *oom)) return;
    const ore_mouth_place * pl = (layer_idx < 0) ? &mo->end : &mo->layers[layer_idx];
    const int               W  = (layer_idx < 0) ? mo->end_width : mo->width;
    const int               S  = st->S;
    const int               s0 = st->sample_off;

    int   stack_t[512], stack_m[512];
    int * act_t = T <= 512 ? stack_t : (int *) malloc((size_t) T * 2u * sizeof(int));
    int * act_m = T <= 512 ? stack_m : (act_t ? act_t + T : NULL);
    if (!act_t) {
        if (oom) *oom = 1;
        return;
    }
    int n_act = 0;
    for (int t = 0; t < T; ++t) {
        const int64_t num = (int64_t) s0 + (int64_t) t * 1280 + 640;
        const int     mi  = (int) (num / 1280);
        if (mi >= 0 && mi < S && st->face[mi]) {
            act_t[n_act] = t;
            act_m[n_act] = mi;
            ++n_act;
        }
    }
    if (n_act > 0) {
        mouth_place_ctx ctx = { pl, k, st->mouth_a.p, act_t, act_m, x, W, mo->mouth_dim, mo->adapter_dim };
        if (pool && n_act >= 8) ore_parallel_for(pool, n_act, 4, job_mouth_place, &ctx);
        else                    job_mouth_place(&ctx, 0, n_act, 0);
    }
    if (act_t != stack_t) free(act_t);
}
