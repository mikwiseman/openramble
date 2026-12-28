// ore_eyes_cache.c - Strict EYES0001 parser and portable compact .e1 cache.
//
// Zero architecture intrinsics: uses portable IEEE binary16 helpers from
// ore_base.h and optionally accelerates s10/s8_g32 packing via ore_eyes_neon.c
// when runtime capabilities confirm FEAT_FP16 && FEAT_FHM.
//
// .e1 ("EYEC0001") layout (identical on ARM64 and x86-64):
//   - Spatial + non-residual linear weights: per-row 10-bit symmetric (`s10`)
//     + fp32 row scale. Unpacked once at open into FP16 (ARM64) or FP32 (x86).
//   - Temporal block linear weights: group-32 8-bit (`s8_g32`) + fp16 group
//     scale in SME2 N32/N16 x K2 order, mmap'd read-only directly from .e1.
//   - Depthwise weights & all biases: raw IEEE binary16.
// Written beside the `.eyes` file only if its directory is writable; when
// read-only, the identical compact buffer stays in memory and everything works.
#include "ore_eyes_internal.h"

#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <malloc.h>
#include <sys/stat.h>
#else
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

static void set_err_str(char * err, int cap, const char * msg) {
    if (!err || cap <= 0) return;
    snprintf(err, (size_t) cap, "%s", msg ? msg : "error");
}

void * ore_eyes_alloc128(size_t sz) {
    if (sz == 0) sz = 128;
    sz = (sz + 127u) & ~(size_t) 127u;
#if defined(_WIN32)
    return _aligned_malloc(sz, 128);
#else
    void * p = NULL;
    if (posix_memalign(&p, 128, sz) != 0) return NULL;
    return p;
#endif
}

void ore_eyes_free128(void * p) {
#if defined(_WIN32)
    _aligned_free(p);
#else
    free(p);
#endif
}

// ---- Strict EYES0001 raw parser ---------------------------------------------

static uint32_t read_u32_le(const uint8_t * p) {
    return (uint32_t) p[0] | ((uint32_t) p[1] << 8) | ((uint32_t) p[2] << 16) | ((uint32_t) p[3] << 24);
}

static const char * skip_ws(const char * p) {
    while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') ++p;
    return p;
}

static const char * parse_int64(const char * p, int64_t * out, int * ok) {
    p = skip_ws(p);
    int neg = 0;
    if (*p == '-') { neg = 1; ++p; }
    if (*p < '0' || *p > '9') { *ok = 0; return p; }
    uint64_t v = 0;
    while (*p >= '0' && *p <= '9') {
        const uint64_t d = (uint64_t) (*p - '0');
        if (v > (UINT64_MAX - d) / 10u) { *ok = 0; return p; }
        v = v * 10u + d;
        ++p;
    }
    if (neg) {
        if (v > (uint64_t) INT64_MAX + 1u) { *ok = 0; return p; }
        *out = -(int64_t) v;
    } else {
        if (v > (uint64_t) INT64_MAX) { *ok = 0; return p; }
        *out = (int64_t) v;
    }
    *ok = 1;
    return p;
}

static const char * parse_int_array(const char * p, int * arr, int * cnt, int maxn, int * ok) {
    p = skip_ws(p);
    if (*p != '[') { *ok = 0; return NULL; }
    ++p;
    int n = 0;
    while (*p && *p != ']') {
        p = skip_ws(p);
        if (*p == ']') break;
        int64_t v   = 0;
        int     iok = 0;
        p = parse_int64(p, &v, &iok);
        if (!iok || v < INT_MIN || v > INT_MAX) { *ok = 0; return NULL; }
        if (n < maxn) arr[n] = (int) v;
        ++n;
        p = skip_ws(p);
        if (*p == ',') { ++p; }
        else if (*p != ']') { *ok = 0; return NULL; }
    }
    if (*p != ']') { *ok = 0; return NULL; }
    ++p;
    *cnt = n;
    *ok  = 1;
    return p;
}

static const char * parse_str(const char * p, char * out, int cap) {
    p = skip_ws(p);
    if (*p != '"') return NULL;
    ++p;
    int i = 0;
    while (*p && *p != '"') {
        if (*p == '\\' && p[1]) ++p;
        if (i + 1 < cap) out[i++] = *p;
        ++p;
    }
    if (*p != '"') return NULL;
    out[i] = '\0';
    return p + 1;
}

static const char * find_next_quote(const char * p) {
    while (*p && *p != '"') ++p;
    return *p == '"' ? p : NULL;
}

void ore_eyes_free_raw(ore_eyes_raw_t * r) {
    if (!r) return;
    if (r->map) {
#if !defined(_WIN32)
        if (r->map_is_mmap) munmap(r->map, r->map_sz);
        else free(r->map);
#else
        free(r->map);
#endif
    }
    free(r->t);
    memset(r, 0, sizeof(*r));
}

const ore_eyes_raw_tensor_t * ore_eyes_find_tensor(const ore_eyes_raw_t * r, const char * name) {
    for (int i = 0; i < r->nt; ++i) {
        if (strcmp(r->t[i].name, name) == 0) return &r->t[i];
    }
    return NULL;
}

static int file_stat_meta(const char * path, uint64_t * out_size, int64_t * out_sec, int64_t * out_nsec) {
#if defined(_WIN32)
    struct __stat64 st;
    if (_stat64(path, &st) != 0) return -1;
    if (st.st_size < 0) return -1;
    *out_size = (uint64_t) st.st_size;
    *out_sec  = (int64_t) st.st_mtime;
    *out_nsec = 0;
    return 0;
#else
    int fd = open(path, O_RDONLY);
    if (fd < 0) return -1;
    struct stat st;
    const int   rc = fstat(fd, &st);
    close(fd);
    if (rc != 0 || !S_ISREG(st.st_mode) || st.st_size < 0) return -1;
    *out_size = (uint64_t) st.st_size;
#if defined(__APPLE__)
    *out_sec  = (int64_t) st.st_mtimespec.tv_sec;
    *out_nsec = (int64_t) st.st_mtimespec.tv_nsec;
#else
    *out_sec  = (int64_t) st.st_mtim.tv_sec;
    *out_nsec = (int64_t) st.st_mtim.tv_nsec;
#endif
    return 0;
#endif
}

static int validate_dims(const int C[3], const int N[3], const int K[3], int D, int TB) {
    if (D <= 0 || D > 4096 || TB < 0 || TB > 64) return 0;
    for (int i = 0; i < 3; ++i) {
        if (C[i] <= 0 || C[i] > 4096) return 0;
        if (N[i] < 0 || N[i] > 64) return 0;
        if (K[i] <= 0 || K[i] > 7 || (K[i] & 1) == 0) return 0;
    }
    return 1;
}

static int validate_raw_tensor_shape(const ore_eyes_raw_t * r, const char * name, int ndim, int d0, int d1, int d2) {
    const ore_eyes_raw_tensor_t * t = ore_eyes_find_tensor(r, name);
    if (!t || t->ndim != ndim) return 0;
    if (ndim >= 1 && t->shape[0] != d0) return 0;
    if (ndim >= 2 && t->shape[1] != d1) return 0;
    if (ndim >= 3 && t->shape[2] != d2) return 0;
    return 1;
}

static int validate_all_raw_tensors(const ore_eyes_raw_t * r) {
    if (!validate_raw_tensor_shape(r, "stem.w", 2, r->C[0], 80, 0)) return 0;
    if (!validate_raw_tensor_shape(r, "stem.b", 1, r->C[0], 0, 0)) return 0;
    if (!validate_raw_tensor_shape(r, "down1.w", 2, r->C[1], 4 * r->C[0], 0)) return 0;
    if (!validate_raw_tensor_shape(r, "down1.b", 1, r->C[1], 0, 0)) return 0;
    if (!validate_raw_tensor_shape(r, "down2.w", 2, r->C[2], 9 * r->C[1], 0)) return 0;
    if (!validate_raw_tensor_shape(r, "down2.b", 1, r->C[2], 0, 0)) return 0;
    for (int g = 0; g < 3; ++g) {
        for (int bi = 0; bi < r->N[g]; ++bi) {
            char n1[32], n2[32];
            snprintf(n1, sizeof n1, "s%d.%d.dw.w", g, bi);
            snprintf(n2, sizeof n2, "s%d.%d.dw.b", g, bi);
            if (!validate_raw_tensor_shape(r, n1, 3, r->K[g], r->K[g], r->C[g])) return 0;
            if (!validate_raw_tensor_shape(r, n2, 1, r->C[g], 0, 0)) return 0;
            snprintf(n1, sizeof n1, "s%d.%d.up.w", g, bi);
            snprintf(n2, sizeof n2, "s%d.%d.up.b", g, bi);
            if (!validate_raw_tensor_shape(r, n1, 2, 3 * r->C[g], r->C[g], 0)) return 0;
            if (!validate_raw_tensor_shape(r, n2, 1, 3 * r->C[g], 0, 0)) return 0;
            snprintf(n1, sizeof n1, "s%d.%d.dn.w", g, bi);
            snprintf(n2, sizeof n2, "s%d.%d.dn.b", g, bi);
            if (!validate_raw_tensor_shape(r, n1, 2, r->C[g], 3 * r->C[g], 0)) return 0;
            if (!validate_raw_tensor_shape(r, n2, 1, r->C[g], 0, 0)) return 0;
        }
    }
    if (!validate_raw_tensor_shape(r, "look.w", 3, 5, 5, r->C[2])) return 0;
    if (!validate_raw_tensor_shape(r, "look.b", 1, r->C[2], 0, 0)) return 0;
    if (!validate_raw_tensor_shape(r, "proj.w", 2, r->D, r->C[2], 0)) return 0;
    if (!validate_raw_tensor_shape(r, "proj.b", 1, r->D, 0, 0)) return 0;
    if (!validate_raw_tensor_shape(r, "half.w", 2, r->D, 2 * r->D, 0)) return 0;
    if (!validate_raw_tensor_shape(r, "half.b", 1, r->D, 0, 0)) return 0;
    for (int bi = 0; bi < r->TB; ++bi) {
        char n1[32], n2[32];
        snprintf(n1, sizeof n1, "t.%d.dw.w", bi);
        snprintf(n2, sizeof n2, "t.%d.dw.b", bi);
        if (!validate_raw_tensor_shape(r, n1, 2, 9, r->D, 0)) return 0;
        if (!validate_raw_tensor_shape(r, n2, 1, r->D, 0, 0)) return 0;
        snprintf(n1, sizeof n1, "t.%d.up.w", bi);
        snprintf(n2, sizeof n2, "t.%d.up.b", bi);
        if (!validate_raw_tensor_shape(r, n1, 2, 3 * r->D, r->D, 0)) return 0;
        if (!validate_raw_tensor_shape(r, n2, 1, 3 * r->D, 0, 0)) return 0;
        snprintf(n1, sizeof n1, "t.%d.dn.w", bi);
        snprintf(n2, sizeof n2, "t.%d.dn.b", bi);
        if (!validate_raw_tensor_shape(r, n1, 2, r->D, 3 * r->D, 0)) return 0;
        if (!validate_raw_tensor_shape(r, n2, 1, r->D, 0, 0)) return 0;
    }
    return 1;
}

int ore_eyes_parse_raw(const char * path, ore_eyes_raw_t * r, char * err, int err_cap) {
    memset(r, 0, sizeof(*r));
#if defined(_WIN32)
    if (file_stat_meta(path, &r->file_size, &r->mtime_sec, &r->mtime_nsec) != 0) {
        set_err_str(err, err_cap, "cannot open eyes file");
        return -1;
    }
    if (r->file_size < 16u || r->file_size > (512u * 1024u * 1024u)) {
        set_err_str(err, err_cap, "invalid file");
        return -1;
    }
    FILE * fp = fopen(path, "rb");
    if (!fp) { set_err_str(err, err_cap, "cannot open eyes file"); return -1; }
    r->map_sz      = (size_t) r->file_size;
    r->map         = (uint8_t *) malloc(r->map_sz);
    r->map_is_mmap = 0;
    if (!r->map || fread(r->map, 1, r->map_sz, fp) != r->map_sz) {
        fclose(fp);
        ore_eyes_free_raw(r);
        set_err_str(err, err_cap, "read failed");
        return -1;
    }
    fclose(fp);
#else
    int fd = open(path, O_RDONLY);
    if (fd < 0) { set_err_str(err, err_cap, "cannot open eyes file"); return -1; }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 16) {
        close(fd);
        set_err_str(err, err_cap, "invalid file");
        return -1;
    }
    r->file_size = (uint64_t) st.st_size;
#if defined(__APPLE__)
    r->mtime_sec  = (int64_t) st.st_mtimespec.tv_sec;
    r->mtime_nsec = (int64_t) st.st_mtimespec.tv_nsec;
#else
    r->mtime_sec  = (int64_t) st.st_mtim.tv_sec;
    r->mtime_nsec = (int64_t) st.st_mtim.tv_nsec;
#endif
    r->map_sz      = (size_t) st.st_size;
    r->map         = (uint8_t *) mmap(NULL, r->map_sz, PROT_READ, MAP_PRIVATE, fd, 0);
    r->map_is_mmap = 1;
    close(fd);
    if (r->map == MAP_FAILED) {
        r->map = NULL;
        set_err_str(err, err_cap, "mmap failed");
        return -1;
    }
#endif

    if (memcmp(r->map, "EYES0001", 8) != 0) {
        ore_eyes_free_raw(r);
        set_err_str(err, err_cap, "bad magic");
        return -1;
    }

    const uint64_t jlen = (uint64_t) read_u32_le(r->map + 8);
    if (jlen == 0u || jlen > (16u * 1024u * 1024u) || 12u + jlen > (uint64_t) r->map_sz) {
        ore_eyes_free_raw(r);
        set_err_str(err, err_cap, "truncated header");
        return -1;
    }
    const uint64_t blob_base = ((12u + jlen + 63u) / 64u) * 64u;
    if (blob_base > (uint64_t) r->map_sz) {
        ore_eyes_free_raw(r);
        set_err_str(err, err_cap, "truncated header");
        return -1;
    }

    char * js = (char *) malloc((size_t) jlen + 1u);
    if (!js) { ore_eyes_free_raw(r); set_err_str(err, err_cap, "oom"); return -1; }
    memcpy(js, r->map + 12, (size_t) jlen);
    js[jlen] = '\0';

    r->cap_t = 256;
    r->t     = (ore_eyes_raw_tensor_t *) calloc((size_t) r->cap_t, sizeof(ore_eyes_raw_tensor_t));
    if (!r->t) { free(js); ore_eyes_free_raw(r); set_err_str(err, err_cap, "oom"); return -1; }

    int          has_c = 0, has_n = 0, has_k = 0, has_d = 0, has_tb = 0, has_t = 0;
    int          parse_err = 0;
    const char * p         = js;
    while (*p && !parse_err) {
        p = find_next_quote(p);
        if (!p) break;
        char key[32];
        p = parse_str(p, key, (int) sizeof(key));
        if (!p) { parse_err = 1; break; }
        p = skip_ws(p);
        if (*p != ':') { parse_err = 1; break; }
        ++p;
        int     cnt = 0, ok = 0;
        int64_t lv  = 0;
        if (strcmp(key, "C") == 0) {
            p = parse_int_array(p, r->C, &cnt, 3, &ok);
            if (!ok || cnt != 3) parse_err = 1; else has_c = 1;
        } else if (strcmp(key, "N") == 0) {
            p = parse_int_array(p, r->N, &cnt, 3, &ok);
            if (!ok || cnt != 3) parse_err = 1; else has_n = 1;
        } else if (strcmp(key, "K") == 0) {
            p = parse_int_array(p, r->K, &cnt, 3, &ok);
            if (!ok || cnt != 3) parse_err = 1; else has_k = 1;
        } else if (strcmp(key, "D") == 0) {
            p = parse_int64(p, &lv, &ok);
            if (!ok || lv <= 0 || lv > 4096) parse_err = 1; else { r->D = (int) lv; has_d = 1; }
        } else if (strcmp(key, "TB") == 0) {
            p = parse_int64(p, &lv, &ok);
            if (!ok || lv < 0 || lv > 64) parse_err = 1; else { r->TB = (int) lv; has_tb = 1; }
        } else if (strcmp(key, "t") == 0) {
            p = skip_ws(p);
            if (*p != '[') { parse_err = 1; break; }
            ++p;
            has_t = 1;
            while (*p && *p != ']' && !parse_err) {
                p = skip_ws(p);
                if (*p == ']') break;
                if (*p != '{') { parse_err = 1; break; }
                ++p;
                if (r->nt == r->cap_t) {
                    const int                nc = r->cap_t * 2;
                    ore_eyes_raw_tensor_t * nt = (ore_eyes_raw_tensor_t *) realloc(
                        r->t, (size_t) nc * sizeof(ore_eyes_raw_tensor_t));
                    if (!nt) { parse_err = 1; break; }
                    r->t     = nt;
                    r->cap_t = nc;
                }
                ore_eyes_raw_tensor_t * t = &r->t[r->nt++];
                memset(t, 0, sizeof(*t));
                int has_tn = 0, has_ts = 0, has_to = 0;
                while (*p && *p != '}' && !parse_err) {
                    p = skip_ws(p);
                    if (*p == '}') break;
                    char tk[16];
                    p = parse_str(p, tk, (int) sizeof(tk));
                    if (!p) { parse_err = 1; break; }
                    p = skip_ws(p);
                    if (*p != ':') { parse_err = 1; break; }
                    ++p;
                    if (strcmp(tk, "n") == 0) {
                        p = parse_str(p, t->name, (int) sizeof(t->name));
                        if (!p) parse_err = 1; else has_tn = 1;
                    } else if (strcmp(tk, "s") == 0) {
                        p = parse_int_array(p, t->shape, &t->ndim, 4, &ok);
                        if (!ok || t->ndim < 1 || t->ndim > 4) parse_err = 1; else has_ts = 1;
                    } else if (strcmp(tk, "o") == 0) {
                        p = parse_int64(p, &lv, &ok);
                        if (!ok || lv < 0 || (uint64_t) lv > (uint64_t) r->map_sz - blob_base) {
                            parse_err = 1;
                        } else {
                            t->offset = (size_t) lv;
                            has_to    = 1;
                        }
                    } else {
                        parse_err = 1;
                    }
                    if (!p || parse_err) break;
                    p = skip_ws(p);
                    if (*p == ',') ++p;
                    else if (*p != '}') { parse_err = 1; break; }
                }
                if (parse_err || !p || *p != '}' || !has_tn || !has_ts || !has_to) {
                    parse_err = 1;
                    break;
                }
                ++p;
                // Strict tensor payload bounds & overflow check!
                uint64_t numel = 1;
                for (int d = 0; d < t->ndim; ++d) {
                    if (t->shape[d] <= 0 || numel > (UINT64_MAX / 4u) / (uint64_t) t->shape[d]) {
                        parse_err = 1;
                        break;
                    }
                    numel *= (uint64_t) t->shape[d];
                }
                if (parse_err) break;
                const uint64_t bytes = numel * 4u;
                const uint64_t avail = (uint64_t) r->map_sz - blob_base;
                if ((uint64_t) t->offset > avail || bytes > avail - (uint64_t) t->offset ||
                    ((blob_base + (uint64_t) t->offset) & 3u) != 0u) {
                    parse_err = 1;
                    break;
                }
                t->data = (const float *) (r->map + blob_base + t->offset);
                p       = skip_ws(p);
                if (*p == ',') ++p;
                else if (*p != ']') { parse_err = 1; break; }
            }
            if (!parse_err && p && *p == ']') ++p;
            else parse_err = 1;
        }
        if (!p) { parse_err = 1; break; }
    }
    free(js);

    if (parse_err || !has_c || !has_n || !has_k || !has_d || !has_tb || !has_t ||
        !validate_dims(r->C, r->N, r->K, r->D, r->TB)) {
        ore_eyes_free_raw(r);
        set_err_str(err, err_cap, "invalid model dims or truncated blob");
        return -1;
    }
    if (!validate_all_raw_tensors(r)) {
        ore_eyes_free_raw(r);
        set_err_str(err, err_cap, "missing or mismatched tensor");
        return -1;
    }
    return 0;
}

// ---- s10 packing & unpacking (portable + ARM64 FP16 fast paths) -------------

static size_t s10_blob_bytes(int N, int K) {
    const size_t nvals  = (size_t) N * (size_t) K;
    const size_t qbytes = ((nvals + 3u) / 4u) * 5u;
    return (size_t) N * sizeof(float) + qbytes;
}

static void pack_s10_portable(const float * src, uint8_t * dst, int N, int K) {
    float *   scales = (float *) dst;
    uint8_t * qdst   = dst + (size_t) N * sizeof(float);
    uint16_t  buf4[4];
    int       bpos = 0;

    for (int n = 0; n < N; ++n) {
        const float * row = src + (size_t) n * (size_t) K;
        float         mx  = 0.0f;
        for (int k = 0; k < K; ++k) {
            const float a = fabsf(row[k]);
            if (a > mx) mx = a;
        }
        scales[n]       = mx > 0.0f ? mx / 511.0f : 1.0f;
        const float isc = mx > 0.0f ? 511.0f / mx : 0.0f;
        for (int k = 0; k < K; ++k) {
            long q = llround((double) (row[k] * isc));
            if (q < -511) q = -511;
            if (q > 511) q = 511;
            buf4[bpos++] = (uint16_t) (q + 512);
            if (bpos == 4) {
                qdst[0] = (uint8_t) (buf4[0] & 0xFFu);
                qdst[1] = (uint8_t) ((buf4[0] >> 8) | ((buf4[1] & 0x3Fu) << 2));
                qdst[2] = (uint8_t) ((buf4[1] >> 6) | ((buf4[2] & 0x0Fu) << 4));
                qdst[3] = (uint8_t) ((buf4[2] >> 4) | ((buf4[3] & 0x03u) << 6));
                qdst[4] = (uint8_t) (buf4[3] >> 2);
                qdst += 5;
                bpos = 0;
            }
        }
    }
    if (bpos > 0) {
        while (bpos < 4) buf4[bpos++] = 512;
        qdst[0] = (uint8_t) (buf4[0] & 0xFFu);
        qdst[1] = (uint8_t) ((buf4[0] >> 8) | ((buf4[1] & 0x3Fu) << 2));
        qdst[2] = (uint8_t) ((buf4[1] >> 6) | ((buf4[2] & 0x0Fu) << 4));
        qdst[3] = (uint8_t) ((buf4[2] >> 4) | ((buf4[3] & 0x03u) << 6));
        qdst[4] = (uint8_t) (buf4[3] >> 2);
    }
}

static int unpack_s10_to_flat_f32(const uint8_t * src, float * flat, int N, int K) {
    const float *   scales     = (const float *) src;
    const uint8_t * qsrc       = src + (size_t) N * sizeof(float);
    const size_t    nvals      = (size_t) N * (size_t) K;
    const size_t    full_quads = nvals / 4u;
    size_t          idx        = 0;

    for (size_t q = 0; q < full_quads; ++q) {
        const uint8_t * p  = qsrc + q * 5u;
        const int       v0 = (int) (p[0] | ((uint16_t) (p[1] & 0x03u) << 8)) - 512;
        const int       v1 = (int) ((p[1] >> 2) | ((uint16_t) (p[2] & 0x0Fu) << 6)) - 512;
        const int       v2 = (int) ((p[2] >> 4) | ((uint16_t) (p[3] & 0x3Fu) << 4)) - 512;
        const int       v3 = (int) ((p[3] >> 6) | ((uint16_t) p[4] << 2)) - 512;
        const int       r0 = (int) (idx / (size_t) K);
        if (idx + 4u <= (size_t) (r0 + 1) * (size_t) K) {
            const float sc = scales[r0];
            flat[idx + 0]  = (float) v0 * sc;
            flat[idx + 1]  = (float) v1 * sc;
            flat[idx + 2]  = (float) v2 * sc;
            flat[idx + 3]  = (float) v3 * sc;
        } else {
            const int vs[4] = { v0, v1, v2, v3 };
            for (int j = 0; j < 4; ++j) {
                const int r  = (int) ((idx + (size_t) j) / (size_t) K);
                flat[idx + j] = (float) vs[j] * scales[r];
            }
        }
        idx += 4u;
    }
    if (idx < nvals) {
        const uint8_t * p     = qsrc + full_quads * 5u;
        const int       vs[4] = {
            (int) (p[0] | ((uint16_t) (p[1] & 0x03u) << 8)) - 512,
            (int) ((p[1] >> 2) | ((uint16_t) (p[2] & 0x0Fu) << 6)) - 512,
            (int) ((p[2] >> 4) | ((uint16_t) (p[3] & 0x3Fu) << 4)) - 512,
            (int) ((p[3] >> 6) | ((uint16_t) p[4] << 2)) - 512
        };
        for (int j = 0; idx < nvals; ++j, ++idx) {
            const int r = (int) (idx / (size_t) K);
            flat[idx]   = (float) vs[j] * scales[r];
        }
    }
    return 0;
}

static int unpack_s10_to_f16_sme(const uint8_t * src, uint16_t * dst, int N, int K, int Np, int Kp, int has_fp16) {
#if ORE_EYES_HAS_FP16
    if (has_fp16) {
        ore_eyes_neon_unpack_s10_to_f16_sme(src, dst, N, K, Np, Kp);
        return 0;
    }
#else
    (void) has_fp16;
#endif
    const float *   scales = (const float *) src;
    const uint8_t * qsrc   = src + (size_t) N * sizeof(float);
    memset(dst, 0, (size_t) Np * (size_t) Kp * sizeof(uint16_t));

    const size_t nvals = (size_t) N * (size_t) K;
    size_t       idx   = 0;
    int          r     = 0;
    int          k     = 0;
    while (idx < nvals) {
        const uint8_t * p = qsrc;
        qsrc += 5;
        const int vs[4] = {
            (int) (p[0] | ((uint16_t) (p[1] & 0x03u) << 8)) - 512,
            (int) ((p[1] >> 2) | ((uint16_t) (p[2] & 0x0Fu) << 6)) - 512,
            (int) ((p[2] >> 4) | ((uint16_t) (p[3] & 0x3Fu) << 4)) - 512,
            (int) ((p[3] >> 6) | ((uint16_t) p[4] << 2)) - 512
        };
        for (int j = 0; j < 4 && idx < nvals; ++j, ++idx) {
            const int    n_blk    = r & ~31;
            const int    r_in     = r - n_blk;
            const size_t k_stride = (n_blk + 32 <= Np) ? 64u : 32u;
            const size_t pos      = (size_t) n_blk * (size_t) Kp + (size_t) (k >> 1) * k_stride +
                                    (size_t) r_in * 2u + (size_t) (k & 1);
            dst[pos] = ore_f32_to_f16((float) vs[j] * scales[r]);
            if (++k == K) { k = 0; ++r; }
        }
    }
    return 0;
}

static int unpack_s10_to_f32_packed(const uint8_t * src, float * dst, int N, int K,
                                    const ore_eyes_f32_ops * ops) {
    // Zero-malloc direct unpack for the standard packed-8 [Np/8, K, 8] layout
    // shared by generic C, ARM64 NEON FP32, and x86-64 SSE2 / AVX2+FMA.
    if (ops != &ore_eyes_ops_generic_naive) {
        const int       np8    = (N + 7) & ~7;
        const float *   scales = (const float *) src;
        const uint8_t * qsrc   = src + (size_t) N * sizeof(float);
        memset(dst, 0, (size_t) np8 * (size_t) K * sizeof(float));

        if ((K & 3) == 0) {
            const int quads_per_row = K >> 2;
            for (int r = 0; r < N; ++r) {
                const int   n_blk = r & ~7;
                const int   r_in  = r & 7;
                const float sc    = scales[r];
                float *     dp    = dst + (size_t) n_blk * (size_t) K + (size_t) r_in;
                for (int q = 0; q < quads_per_row; ++q) {
                    const uint8_t * p = qsrc;
                    qsrc += 5;
                    dp[0]  = (float) ((int) (p[0] | ((uint16_t) (p[1] & 0x03u) << 8)) - 512) * sc;
                    dp[8]  = (float) ((int) ((p[1] >> 2) | ((uint16_t) (p[2] & 0x0Fu) << 6)) - 512) * sc;
                    dp[16] = (float) ((int) ((p[2] >> 4) | ((uint16_t) (p[3] & 0x3Fu) << 4)) - 512) * sc;
                    dp[24] = (float) ((int) ((p[3] >> 6) | ((uint16_t) p[4] << 2)) - 512) * sc;
                    dp += 32;
                }
            }
            return 0;
        }

        const size_t nvals = (size_t) N * (size_t) K;
        size_t       idx   = 0;
        int          r     = 0;
        int          k     = 0;
        while (idx < nvals) {
            const uint8_t * p = qsrc;
            qsrc += 5;
            const int vs[4] = {
                (int) (p[0] | ((uint16_t) (p[1] & 0x03u) << 8)) - 512,
                (int) ((p[1] >> 2) | ((uint16_t) (p[2] & 0x0Fu) << 6)) - 512,
                (int) ((p[2] >> 4) | ((uint16_t) (p[3] & 0x3Fu) << 4)) - 512,
                (int) ((p[3] >> 6) | ((uint16_t) p[4] << 2)) - 512
            };
            for (int j = 0; j < 4 && idx < nvals; ++j, ++idx) {
                const int n_blk = r & ~7;
                const int r_in  = r & 7;
                dst[(size_t) n_blk * (size_t) K + (size_t) k * 8u + (size_t) r_in] = (float) vs[j] * scales[r];
                if (++k == K) { k = 0; ++r; }
            }
        }
        return 0;
    }

    const size_t nvals = (size_t) N * (size_t) K;
    float *      flat  = (float *) malloc((nvals + 4u) * sizeof(float));
    if (!flat) return -1;
    unpack_s10_to_flat_f32(src, flat, N, K);
    ops->pack_w(flat, dst, N, K);
    free(flat);
    return 0;
}

// ---- s8_g32 packing (portable + ARM64 FP16 fast path) -----------------------

size_t ore_eyes_s8g32_strip_bytes(int n_rows, int Kp) {
    const int ng = Kp / 32;
    return (size_t) ng * (size_t) n_rows * 34u;
}

static size_t s8g32_total_bytes(int Np, int Kp) {
    const int ng = Kp / 32;
    return (size_t) Np * (size_t) ng * 34u;
}

static void pack_s8g32_sme_portable(const float * src, uint8_t * dst, int N, int K, int Np, int Kp) {
    const int ng = Kp / 32;
    int8_t    qrow[32][32];
    for (int n0 = 0; n0 < Np; n0 += 32) {
        const int nr = (n0 + 32 <= Np) ? 32 : 16;
        for (int g = 0; g < ng; ++g) {
            const int  k0     = g * 32;
            uint16_t * sc_dst = (uint16_t *) dst;
            dst += (size_t) nr * 2u;
            for (int r = 0; r < nr; ++r) {
                const int rn = n0 + r;
                float     mx = 0.0f;
                if (rn < N) {
                    const int k1 = (k0 + 32 < K) ? (k0 + 32) : K;
                    for (int k = k0; k < k1; ++k) {
                        const float a = fabsf(src[(size_t) rn * (size_t) K + (size_t) k]);
                        if (a > mx) mx = a;
                    }
                }
                const uint16_t sc_h = (mx > 0.0f) ? ore_f32_to_f16(mx / 127.0f) : 0u;
                sc_dst[r]           = sc_h;
                const float sc_f    = ore_f16_to_f32(sc_h);
                const float isc     = (sc_f > 0.0f) ? (1.0f / sc_f) : 0.0f;
                for (int j = 0; j < 32; ++j) {
                    long qv = 0;
                    if (rn < N && k0 + j < K) {
                        qv = llround((double) (src[(size_t) rn * (size_t) K + (size_t) (k0 + j)] * isc));
                        if (qv < -127) qv = -127;
                        if (qv > 127) qv = 127;
                    }
                    qrow[r][j] = (int8_t) qv;
                }
            }
            uint16_t * qdst16 = (uint16_t *) dst;
            dst += (size_t) nr * 32u;
            for (int kp = 0; kp < 16; ++kp) {
                for (int r = 0; r < nr; ++r) {
                    uint16_t pair;
                    memcpy(&pair, &qrow[r][kp * 2], 2);
                    *qdst16++ = pair;
                }
            }
        }
    }
}

// ---- .e1 cache header, builder, and loader ----------------------------------

typedef struct {
    char     magic[8];
    uint64_t src_size;
    int64_t  src_mtime_sec;
    int64_t  src_mtime_nsec;
    int32_t  C[3], N[3], K[3], D, TB;
    uint32_t reserved[15];
} e1_hdr_t;  // 128 bytes

typedef struct {
    uint8_t * data;
    size_t    len, cap;
    int       oom;
} e1_buf_t;

static void buf_grow(e1_buf_t * b, size_t add) {
    if (b->oom || b->len + add <= b->cap) return;
    size_t nc = b->cap ? b->cap * 2u : (4u * 1024u * 1024u);
    while (nc < b->len + add) nc *= 2u;
    uint8_t * np = (uint8_t *) realloc(b->data, nc);
    if (!np) { b->oom = 1; return; }
    b->data = np;
    b->cap  = nc;
}

static void buf_align(e1_buf_t * b, size_t a) {
    const size_t nlen = (b->len + a - 1u) & ~(a - 1u);
    buf_grow(b, nlen - b->len);
    if (b->oom) return;
    memset(b->data + b->len, 0, nlen - b->len);
    b->len = nlen;
}

static void buf_put_f16(e1_buf_t * b, const float * src, size_t n, int has_fp16) {
    buf_grow(b, n * 2u);
    if (b->oom) return;
    uint16_t * d = (uint16_t *) (b->data + b->len);
#if ORE_EYES_HAS_FP16
    if (has_fp16) {
        ore_eyes_neon_f32_to_f16(src, d, (int) n);
        b->len += n * 2u;
        return;
    }
#else
    (void) has_fp16;
#endif
    for (size_t i = 0; i < n; ++i) d[i] = ore_f32_to_f16(src[i]);
    b->len += n * 2u;
}

static void buf_put_s10(e1_buf_t * b, const float * src, int N, int K, int has_fp16) {
    buf_align(b, 4);
    const size_t sz = s10_blob_bytes(N, K);
    buf_grow(b, sz);
    if (b->oom) return;
#if ORE_EYES_HAS_FP16
    if (has_fp16) ore_eyes_neon_pack_s10(src, b->data + b->len, N, K);
    else          pack_s10_portable(src, b->data + b->len, N, K);
#else
    (void) has_fp16;
    pack_s10_portable(src, b->data + b->len, N, K);
#endif
    b->len += sz;
}

static void buf_put_s8g32(e1_buf_t * b, const float * src, int N, int K, int has_fp16) {
    buf_align(b, 64);
    const int    Np = (N + 15) & ~15;
    const int    Kp = (K + 31) & ~31;
    const size_t sz = s8g32_total_bytes(Np, Kp);
    buf_grow(b, sz);
    if (b->oom) return;
#if ORE_EYES_HAS_FP16
    if (has_fp16) ore_eyes_neon_pack_s8g32_sme(src, b->data + b->len, N, K, Np, Kp);
    else          pack_s8g32_sme_portable(src, b->data + b->len, N, K, Np, Kp);
#else
    (void) has_fp16;
    pack_s8g32_sme_portable(src, b->data + b->len, N, K, Np, Kp);
#endif
    b->len += sz;
}

static int build_e1_buffer(const ore_eyes_raw_t * r, e1_buf_t * b, int has_fp16) {
    memset(b, 0, sizeof(*b));
    buf_grow(b, sizeof(e1_hdr_t));
    if (b->oom) return -1;

    e1_hdr_t hdr;
    memset(&hdr, 0, sizeof(hdr));
    memcpy(hdr.magic, "EYEC0001", 8);
    hdr.src_size       = r->file_size;
    hdr.src_mtime_sec  = r->mtime_sec;
    hdr.src_mtime_nsec = r->mtime_nsec;
    for (int i = 0; i < 3; ++i) { hdr.C[i] = r->C[i]; hdr.N[i] = r->N[i]; hdr.K[i] = r->K[i]; }
    hdr.D  = r->D;
    hdr.TB = r->TB;
    memcpy(b->data, &hdr, sizeof(hdr));
    b->len = sizeof(hdr);

#define ORE_PUT_LIN_S10(WN, BN)                                                               \
    do {                                                                                      \
        const ore_eyes_raw_tensor_t * tw = ore_eyes_find_tensor(r, WN);                       \
        const ore_eyes_raw_tensor_t * tb = ore_eyes_find_tensor(r, BN);                       \
        if (!tw || !tb) return -1;                                                            \
        buf_put_f16(b, tb->data, (size_t) tw->shape[0], has_fp16);                            \
        buf_put_s10(b, tw->data, tw->shape[0], tw->shape[1], has_fp16);                       \
        if (b->oom) return -1;                                                                \
    } while (0)

#define ORE_PUT_DW(WN, BN, IS1D)                                                              \
    do {                                                                                      \
        const ore_eyes_raw_tensor_t * tw = ore_eyes_find_tensor(r, WN);                       \
        const ore_eyes_raw_tensor_t * tb = ore_eyes_find_tensor(r, BN);                       \
        if (!tw || !tb) return -1;                                                            \
        const size_t wne = (IS1D) ? (size_t) tw->shape[0] * (size_t) tw->shape[1]             \
                                  : (size_t) tw->shape[0] * (size_t) tw->shape[1] * (size_t) tw->shape[2]; \
        const size_t bne = (IS1D) ? (size_t) tw->shape[1] : (size_t) tw->shape[2];            \
        buf_put_f16(b, tb->data, bne, has_fp16);                                              \
        buf_put_f16(b, tw->data, wne, has_fp16);                                              \
        if (b->oom) return -1;                                                                \
    } while (0)

    ORE_PUT_LIN_S10("stem.w", "stem.b");
    ORE_PUT_LIN_S10("down1.w", "down1.b");
    ORE_PUT_LIN_S10("down2.w", "down2.b");
    for (int g = 0; g < 3; ++g) {
        for (int bi = 0; bi < r->N[g]; ++bi) {
            char n1[32], n2[32];
            snprintf(n1, sizeof n1, "s%d.%d.dw.w", g, bi);
            snprintf(n2, sizeof n2, "s%d.%d.dw.b", g, bi);
            ORE_PUT_DW(n1, n2, 0);
            snprintf(n1, sizeof n1, "s%d.%d.up.w", g, bi);
            snprintf(n2, sizeof n2, "s%d.%d.up.b", g, bi);
            ORE_PUT_LIN_S10(n1, n2);
            snprintf(n1, sizeof n1, "s%d.%d.dn.w", g, bi);
            snprintf(n2, sizeof n2, "s%d.%d.dn.b", g, bi);
            ORE_PUT_LIN_S10(n1, n2);
        }
    }
    ORE_PUT_DW("look.w", "look.b", 0);
    ORE_PUT_LIN_S10("proj.w", "proj.b");
    ORE_PUT_LIN_S10("half.w", "half.b");

    for (int bi = 0; bi < r->TB; ++bi) {
        char n1[32], n2[32];
        snprintf(n1, sizeof n1, "t.%d.dw.w", bi);
        snprintf(n2, sizeof n2, "t.%d.dw.b", bi);
        ORE_PUT_DW(n1, n2, 1);

        snprintf(n1, sizeof n1, "t.%d.up.w", bi);
        snprintf(n2, sizeof n2, "t.%d.up.b", bi);
        {
            const ore_eyes_raw_tensor_t * tw = ore_eyes_find_tensor(r, n1);
            const ore_eyes_raw_tensor_t * tb = ore_eyes_find_tensor(r, n2);
            if (!tw || !tb) return -1;
            buf_put_f16(b, tb->data, (size_t) tw->shape[0], has_fp16);
            buf_put_s8g32(b, tw->data, tw->shape[0], tw->shape[1], has_fp16);
            if (b->oom) return -1;
        }
        snprintf(n1, sizeof n1, "t.%d.dn.w", bi);
        snprintf(n2, sizeof n2, "t.%d.dn.b", bi);
        {
            const ore_eyes_raw_tensor_t * tw = ore_eyes_find_tensor(r, n1);
            const ore_eyes_raw_tensor_t * tb = ore_eyes_find_tensor(r, n2);
            if (!tw || !tb) return -1;
            buf_put_f16(b, tb->data, (size_t) tw->shape[0], has_fp16);
            buf_put_s8g32(b, tw->data, tw->shape[0], tw->shape[1], has_fp16);
            if (b->oom) return -1;
        }
    }

#undef ORE_PUT_LIN_S10
#undef ORE_PUT_DW
    return 0;
}

static int unpack_e1_into_model(const uint8_t * base, size_t len, ore_eyes_model_t * m, int want_f16) {
    if (len < sizeof(e1_hdr_t)) return -1;
    const e1_hdr_t * hdr = (const e1_hdr_t *) base;
    if (memcmp(hdr->magic, "EYEC0001", 8) != 0) return -1;
    if (!validate_dims(hdr->C, hdr->N, hdr->K, hdr->D, hdr->TB)) return -1;
    for (int i = 0; i < 3; ++i) { m->C[i] = hdr->C[i]; m->N[i] = hdr->N[i]; m->K[i] = hdr->K[i]; }
    m->D  = hdr->D;
    m->TB = hdr->TB;
    size_t pos = sizeof(e1_hdr_t);

#define ORE_E1_ALIGN(A)                                                 \
    do {                                                                \
        pos = (pos + (size_t) (A) - 1u) & ~((size_t) (A) - 1u);         \
        if (pos > len) return -1;                                       \
    } while (0)

#define ORE_GET_BIAS_F32(DST, NN, NP)                                   \
    do {                                                                \
        if ((size_t) (NN) * 2u > len - pos) return -1;                  \
        DST = (float *) ore_eyes_alloc128((size_t) (NP) * sizeof(float)); \
        if (!(DST)) return -1;                                          \
        memset(DST, 0, (size_t) (NP) * sizeof(float));                  \
        for (int _i = 0; _i < (NN); ++_i)                               \
            (DST)[_i] = ore_f16_to_f32(ore_rd16(base + pos + (size_t) _i * 2u)); \
        pos += (size_t) (NN) * 2u;                                      \
    } while (0)

#define ORE_GET_LIN_S10(LIN, NN, KK)                                    \
    do {                                                                \
        (LIN)->N  = (NN);                                               \
        (LIN)->K  = (KK);                                               \
        (LIN)->Np = ((NN) + 15) & ~15;                                  \
        (LIN)->Kp = ((KK) + 1) & ~1;                                    \
        ORE_GET_BIAS_F32((LIN)->bias, NN, (LIN)->Np);                   \
        ORE_E1_ALIGN(4);                                                \
        const size_t _sz = s10_blob_bytes(NN, KK);                      \
        if (_sz > len - pos) return -1;                                 \
        if (want_f16) {                                                 \
            (LIN)->w_f16 = (uint16_t *) ore_eyes_alloc128((size_t) (LIN)->Np * (size_t) (LIN)->Kp * 2u); \
            if (!(LIN)->w_f16) return -1;                               \
            if (unpack_s10_to_f16_sme(base + pos, (LIN)->w_f16, NN, KK, (LIN)->Np, (LIN)->Kp, m->caps.has_fp16_fhm) != 0) \
                return -1;                                              \
        } else {                                                        \
            const int _np8 = ((NN) + 7) & ~7;                           \
            (LIN)->w_f32 = (float *) ore_eyes_alloc128((size_t) _np8 * (size_t) (KK) * sizeof(float)); \
            if (!(LIN)->w_f32) return -1;                               \
            if (unpack_s10_to_f32_packed(base + pos, (LIN)->w_f32, NN, KK, m->f32_ops) != 0) \
                return -1;                                              \
        }                                                               \
        pos += _sz;                                                     \
    } while (0)

#define ORE_GET_DW_2D(DW, KK, CC)                                       \
    do {                                                                \
        (DW)->K = (KK);                                                 \
        (DW)->C = (CC);                                                 \
        const size_t _wne = (size_t) (KK) * (size_t) (KK) * (size_t) (CC); \
        if (((size_t) (CC) + _wne) * 2u > len - pos) return -1;         \
        if (want_f16) {                                                 \
            (DW)->b_f16 = (uint16_t *) ore_eyes_alloc128((size_t) (CC) * 2u); \
            (DW)->w_f16 = (uint16_t *) ore_eyes_alloc128(_wne * 2u);    \
            if (!(DW)->b_f16 || !(DW)->w_f16) return -1;                \
            memcpy((DW)->b_f16, base + pos, (size_t) (CC) * 2u);        \
            pos += (size_t) (CC) * 2u;                                  \
            memcpy((DW)->w_f16, base + pos, _wne * 2u);                 \
            pos += _wne * 2u;                                           \
        } else {                                                        \
            (DW)->b_f32 = (float *) ore_eyes_alloc128((size_t) (CC) * sizeof(float)); \
            (DW)->w_f32 = (float *) ore_eyes_alloc128(_wne * sizeof(float)); \
            if (!(DW)->b_f32 || !(DW)->w_f32) return -1;                \
            for (int _i = 0; _i < (CC); ++_i)                           \
                (DW)->b_f32[_i] = ore_f16_to_f32(ore_rd16(base + pos + (size_t) _i * 2u)); \
            pos += (size_t) (CC) * 2u;                                  \
            for (size_t _i = 0; _i < _wne; ++_i)                        \
                (DW)->w_f32[_i] = ore_f16_to_f32(ore_rd16(base + pos + _i * 2u)); \
            pos += _wne * 2u;                                           \
        }                                                               \
    } while (0)

#define ORE_GET_DW1D_F32(DW, KK, CC)                                    \
    do {                                                                \
        (DW)->K = (KK);                                                 \
        (DW)->C = (CC);                                                 \
        const size_t _wne = (size_t) (KK) * (size_t) (CC);              \
        if (((size_t) (CC) + _wne) * 2u > len - pos) return -1;         \
        (DW)->b_f32 = (float *) ore_eyes_alloc128((size_t) (CC) * sizeof(float)); \
        (DW)->w_f32 = (float *) ore_eyes_alloc128(_wne * sizeof(float)); \
        if (!(DW)->b_f32 || !(DW)->w_f32) return -1;                    \
        for (int _i = 0; _i < (CC); ++_i)                               \
            (DW)->b_f32[_i] = ore_f16_to_f32(ore_rd16(base + pos + (size_t) _i * 2u)); \
        pos += (size_t) (CC) * 2u;                                      \
        for (size_t _i = 0; _i < _wne; ++_i)                            \
            (DW)->w_f32[_i] = ore_f16_to_f32(ore_rd16(base + pos + _i * 2u)); \
        pos += _wne * 2u;                                               \
    } while (0)

#define ORE_GET_LIN_S8G32(LIN, NN, KK)                                  \
    do {                                                                \
        (LIN)->N  = (NN);                                               \
        (LIN)->K  = (KK);                                               \
        (LIN)->Np = ((NN) + 15) & ~15;                                  \
        (LIN)->Kp = ((KK) + 31) & ~31;                                  \
        ORE_GET_BIAS_F32((LIN)->bias, NN, (LIN)->Np);                   \
        ORE_E1_ALIGN(64);                                               \
        const size_t _sz = s8g32_total_bytes((LIN)->Np, (LIN)->Kp);     \
        if (_sz > len - pos) return -1;                                 \
        (LIN)->w_s8g32     = base + pos;                                \
        (LIN)->s8g32_owned = 0;                                         \
        pos += _sz;                                                     \
    } while (0)

    ORE_GET_LIN_S10(&m->stem, m->C[0], 80);
    ORE_GET_LIN_S10(&m->down[0], m->C[1], 4 * m->C[0]);
    ORE_GET_LIN_S10(&m->down[1], m->C[2], 9 * m->C[1]);
    for (int g = 0; g < 3; ++g) {
        m->sblk[g] = (ore_eyes_block_t *) calloc((size_t) (m->N[g] > 0 ? m->N[g] : 1), sizeof(ore_eyes_block_t));
        if (!m->sblk[g]) return -1;
        for (int bi = 0; bi < m->N[g]; ++bi) {
            ORE_GET_DW_2D(&m->sblk[g][bi].dw, m->K[g], m->C[g]);
            ORE_GET_LIN_S10(&m->sblk[g][bi].up, 3 * m->C[g], m->C[g]);
            ORE_GET_LIN_S10(&m->sblk[g][bi].dn, m->C[g], 3 * m->C[g]);
        }
    }
    ORE_GET_DW_2D(&m->look, 5, m->C[2]);
    ORE_GET_LIN_S10(&m->proj, m->D, m->C[2]);
    ORE_GET_LIN_S10(&m->half, m->D, 2 * m->D);

    m->tblk = (ore_eyes_block_t *) calloc((size_t) (m->TB > 0 ? m->TB : 1), sizeof(ore_eyes_block_t));
    if (!m->tblk) return -1;
    for (int bi = 0; bi < m->TB; ++bi) {
        ORE_GET_DW1D_F32(&m->tblk[bi].dw, 9, m->D);
        ORE_GET_LIN_S8G32(&m->tblk[bi].up, 3 * m->D, m->D);
        ORE_GET_LIN_S8G32(&m->tblk[bi].dn, m->D, 3 * m->D);
    }

#undef ORE_E1_ALIGN
#undef ORE_GET_BIAS_F32
#undef ORE_GET_LIN_S10
#undef ORE_GET_DW_2D
#undef ORE_GET_DW1D_F32
#undef ORE_GET_LIN_S8G32
    return (pos == len) ? 0 : -1;
}

static void reset_model_weights(ore_eyes_model_t * m) {
    ore_eyes_free128(m->stem.bias); ore_eyes_free128(m->stem.w_f16); ore_eyes_free128(m->stem.w_f32);
    memset(&m->stem, 0, sizeof(m->stem));
    for (int i = 0; i < 2; ++i) {
        ore_eyes_free128(m->down[i].bias); ore_eyes_free128(m->down[i].w_f16); ore_eyes_free128(m->down[i].w_f32);
        memset(&m->down[i], 0, sizeof(m->down[i]));
    }
    for (int g = 0; g < 3; ++g) {
        if (m->sblk[g]) {
            for (int bi = 0; bi < m->N[g]; ++bi) {
                ore_eyes_free128(m->sblk[g][bi].dw.w_f32); ore_eyes_free128(m->sblk[g][bi].dw.b_f32);
                ore_eyes_free128(m->sblk[g][bi].dw.w_f16); ore_eyes_free128(m->sblk[g][bi].dw.b_f16);
                ore_eyes_free128(m->sblk[g][bi].up.bias); ore_eyes_free128(m->sblk[g][bi].up.w_f16); ore_eyes_free128(m->sblk[g][bi].up.w_f32);
                ore_eyes_free128(m->sblk[g][bi].dn.bias); ore_eyes_free128(m->sblk[g][bi].dn.w_f16); ore_eyes_free128(m->sblk[g][bi].dn.w_f32);
            }
            free(m->sblk[g]);
            m->sblk[g] = NULL;
        }
    }
    ore_eyes_free128(m->look.w_f32); ore_eyes_free128(m->look.b_f32);
    ore_eyes_free128(m->look.w_f16); ore_eyes_free128(m->look.b_f16);
    memset(&m->look, 0, sizeof(m->look));
    ore_eyes_free128(m->proj.bias); ore_eyes_free128(m->proj.w_f16); ore_eyes_free128(m->proj.w_f32);
    memset(&m->proj, 0, sizeof(m->proj));
    ore_eyes_free128(m->half.bias); ore_eyes_free128(m->half.w_f16); ore_eyes_free128(m->half.w_f32);
    memset(&m->half, 0, sizeof(m->half));
    if (m->tblk) {
        for (int bi = 0; bi < m->TB; ++bi) {
            ore_eyes_free128(m->tblk[bi].dw.w_f32); ore_eyes_free128(m->tblk[bi].dw.b_f32);
            ore_eyes_free128(m->tblk[bi].up.bias); ore_eyes_free128(m->tblk[bi].dn.bias);
        }
        free(m->tblk);
        m->tblk = NULL;
    }
}

static ore_atomic_i32 g_tmp_seq = 0;

static uint32_t next_tmp_id(const void * salt) {
    int prev;
#if defined(_MSC_VER)
    prev = (int) _InterlockedIncrement(&g_tmp_seq);
#else
    prev = __atomic_add_fetch(&g_tmp_seq, 1, __ATOMIC_RELAXED);
#endif
    uintptr_t u = (uintptr_t) salt;
    return (uint32_t) prev ^ (uint32_t) (u >> 4) ^ (uint32_t) (u >> 16);
}

static int write_e1_atomic(const char * eyes_path, const char * cpath, const uint8_t * data, size_t len) {
    const size_t plen  = strlen(eyes_path);
    char *       tpath = (char *) malloc(plen + 48u);
    int          saved = 0;
    if (!tpath) return 0;
    snprintf(tpath, plen + 48u, "%s.e1.%08x.tmp", eyes_path, next_tmp_id(tpath));
#if !defined(_WIN32)
    int wfd = open(tpath, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (wfd >= 0) {
        size_t off = 0;
        while (off < len) {
            const ssize_t wr = write(wfd, data + off, len - off);
            if (wr <= 0) break;
            off += (size_t) wr;
        }
        if (close(wfd) == 0 && off == len && rename(tpath, cpath) == 0) saved = 1;
        else unlink(tpath);
    }
#else
    FILE * wf = fopen(tpath, "wb");
    if (wf) {
        const size_t wr = fwrite(data, 1, len, wf);
        if (fclose(wf) == 0 && wr == len && MoveFileExA(tpath, cpath, MOVEFILE_REPLACE_EXISTING)) saved = 1;
        else remove(tpath);
    }
#endif
    free(tpath);
    return saved;
}

int ore_eyes_load_compact(const char * eyes_path, ore_eyes_model_t * m, int want_f16,
                          char * err, int err_cap) {
    uint64_t src_size = 0;
    int64_t  src_sec = 0, src_nsec = 0;
    if (file_stat_meta(eyes_path, &src_size, &src_sec, &src_nsec) != 0) {
        set_err_str(err, err_cap, "cannot open eyes file");
        return -1;
    }

    const size_t plen  = strlen(eyes_path);
    char *       cpath = (char *) malloc(plen + 16u);
    if (!cpath) { set_err_str(err, err_cap, "oom"); return -1; }
    snprintf(cpath, plen + 16u, "%s.e1", eyes_path);

    // 1. Try existing valid .e1 cache beside .eyes (corrupt/stale cache falls through to rebuild)
#if !defined(_WIN32)
    {
        int fd = open(cpath, O_RDONLY);
        if (fd >= 0) {
            struct stat cst;
            if (fstat(fd, &cst) == 0 && S_ISREG(cst.st_mode) && (size_t) cst.st_size >= sizeof(e1_hdr_t)) {
                const size_t csz   = (size_t) cst.st_size;
                const int    loose = (cst.st_mode & 0077) != 0;
                void *       mp    = mmap(NULL, csz, PROT_READ, MAP_PRIVATE, fd, 0);
                close(fd);
                if (mp != MAP_FAILED) {
                    const e1_hdr_t * hdr = (const e1_hdr_t *) mp;
                    if (memcmp(hdr->magic, "EYEC0001", 8) == 0 &&
                        hdr->src_size == src_size &&
                        hdr->src_mtime_sec == src_sec &&
                        hdr->src_mtime_nsec == src_nsec) {
                        if (unpack_e1_into_model((const uint8_t *) mp, csz, m, want_f16) == 0) {
                            // Tighten legacy group/other-readable .e1 to 0600 on open when writable.
                            if (loose) (void) write_e1_atomic(eyes_path, cpath, (const uint8_t *) mp, csz);
                            m->cache_mmap     = mp;
                            m->cache_mmap_len = csz;
                            free(cpath);
                            return 0;
                        }
                        reset_model_weights(m);
                    }
                    munmap(mp, csz);
                }
            } else {
                close(fd);
            }
        }
    }
#else
    {
        FILE * fp = fopen(cpath, "rb");
        if (fp) {
            uint64_t csz = 0;
            int64_t  cs = 0, cns = 0;
            if (file_stat_meta(cpath, &csz, &cs, &cns) == 0 && csz >= sizeof(e1_hdr_t) && csz <= (256u * 1024u * 1024u)) {
                uint8_t * buf = (uint8_t *) malloc((size_t) csz);
                if (buf && fread(buf, 1, (size_t) csz, fp) == (size_t) csz) {
                    const e1_hdr_t * hdr = (const e1_hdr_t *) buf;
                    if (memcmp(hdr->magic, "EYEC0001", 8) == 0 &&
                        hdr->src_size == src_size &&
                        hdr->src_mtime_sec == src_sec &&
                        hdr->src_mtime_nsec == src_nsec) {
                        if (unpack_e1_into_model(buf, (size_t) csz, m, want_f16) == 0) {
                            fclose(fp);
                            m->cache_owned = buf;
                            free(cpath);
                            return 0;
                        }
                        reset_model_weights(m);
                    }
                }
                free(buf);
            }
            fclose(fp);
        }
    }
#endif

    // 2. Build .e1 from .eyes
    ore_eyes_raw_t raw;
    if (ore_eyes_parse_raw(eyes_path, &raw, err, err_cap) != 0) {
        free(cpath);
        return -1;
    }
    e1_buf_t b;
    if (build_e1_buffer(&raw, &b, m->caps.has_fp16_fhm) != 0) {
        ore_eyes_free_raw(&raw);
        free(b.data);
        free(cpath);
        set_err_str(err, err_cap, "failed building compact cache");
        return -1;
    }
    ore_eyes_free_raw(&raw);

    // 3. Atomically save .e1 beside .eyes ONLY if folder is writable; if not, keep in RAM!
    const int saved = write_e1_atomic(eyes_path, cpath, b.data, b.len);

#if !defined(_WIN32)
    if (saved) {
        int rfd = open(cpath, O_RDONLY);
        free(cpath);
        if (rfd >= 0) {
            void * mp = mmap(NULL, b.len, PROT_READ, MAP_PRIVATE, rfd, 0);
            close(rfd);
            if (mp != MAP_FAILED) {
                free(b.data);
                m->cache_mmap     = mp;
                m->cache_mmap_len = b.len;
                if (unpack_e1_into_model((const uint8_t *) mp, b.len, m, want_f16) != 0) {
                    set_err_str(err, err_cap, "unpack .e1 failed");
                    return -1;
                }
                return 0;
            }
        }
        // Fallback if re-mmap failed: keep owned buffer in memory.
        m->cache_owned = b.data;
        return unpack_e1_into_model(b.data, b.len, m, want_f16);
    }
#else
    (void) saved;
#endif

    free(cpath);
    m->cache_owned = b.data;
    if (unpack_e1_into_model(b.data, b.len, m, want_f16) != 0) {
        set_err_str(err, err_cap, "unpack in-memory .e1 failed");
        return -1;
    }
    return 0;
}

extern void ore_speaker_sha256(const uint8_t * data, size_t len, uint8_t out[32]);

int ore_eyes_file_sha256(const char * path, uint8_t out32[32]) {
    if (!path || !out32) return -1;
#if !defined(_WIN32) && !defined(__EMSCRIPTEN__)
    int fd = open(path, O_RDONLY);
    if (fd >= 0) {
        struct stat st;
        if (fstat(fd, &st) == 0 && st.st_size > 0) {
            void * mp = mmap(NULL, (size_t) st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
            close(fd);
            if (mp != MAP_FAILED) {
                ore_speaker_sha256((const uint8_t *) mp, (size_t) st.st_size, out32);
                munmap(mp, (size_t) st.st_size);
                return 0;
            }
        } else {
            close(fd);
        }
    }
#endif
    FILE * f = fopen(path, "rb");
    if (!f) return -1;
    if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return -1; }
    const long sz = ftell(f);
    if (sz <= 0) { fclose(f); return -1; }
    if (fseek(f, 0, SEEK_SET) != 0) { fclose(f); return -1; }
    uint8_t * buf = (uint8_t *) malloc((size_t) sz);
    if (!buf) { fclose(f); return -1; }
    const size_t rd = fread(buf, 1, (size_t) sz, f);
    fclose(f);
    if (rd != (size_t) sz) { free(buf); return -1; }
    ore_speaker_sha256(buf, (size_t) sz, out32);
    free(buf);
    return 0;
}
