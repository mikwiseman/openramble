// ore_lm.c - Read-only mmap CSR loader and lookup for CompactBPELM (`.orlm` v1).
//
// Binary layout (little-endian, exact match with `build_bpe_lm.py`):
//   Header (28 bytes): magic "ORLM", u16 version (1), u16 order (1..3),
//                      u16 vocab_size, u16 ext_vocab_size,
//                      u32 n1, u32 n2, u32 n3, u32 flags
//   Unigrams (n1 * 8 bytes):  f16 log10_p, f16 log10_bow, u32 bi_end
//   Bigrams  (n2 * 10 bytes): u16 tok, f16 log10_p, f16 log10_bow, u32 tri_end
//   Trigrams (n3 * 4 bytes):  u16 tok, f16 log10_p
//
// Zero external dependencies; matches `engine/scripts/check-symbols.sh` surface.
#include "ore_lm.h"
#include "ore_base.h"

#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

#define ORLM_HEADER_BYTES  28u
#define ORLM_UNI_BYTES     8u
#define ORLM_BI_BYTES      10u
#define ORLM_TRI_BYTES     4u
#define ORLM_LOG10_FLOOR   (-12.0f)
#define ORLM_LN10          2.3025850929940459

struct ore_bpe_lm {
    const uint8_t * base;
    size_t          size;
    int             is_mmap;
#if defined(_WIN32)
    HANDLE          file;
    HANDLE          mapping;
#endif
    uint16_t        order;
    uint16_t        vocab_size;
    uint16_t        ext_vocab_size;
    uint32_t        n1;
    uint32_t        n2;
    uint32_t        n3;
    uint32_t        flags;
    const uint8_t * uni;
    const uint8_t * bi;
    const uint8_t * tri;
};

ORE_INLINE uint32_t lm_rd32(const uint8_t * p) {
    uint32_t v;
    memcpy(&v, p, 4);
    return v;
}

static int lm_map_file(struct ore_bpe_lm * lm, const char * path) {
#if defined(_WIN32)
    int       wlen = MultiByteToWideChar(CP_UTF8, 0, path, -1, NULL, 0);
    wchar_t * w    = (wchar_t *) malloc(sizeof(wchar_t) * (size_t) (wlen > 0 ? wlen : 1));
    if (!w || wlen <= 0) {
        free(w);
        return 0;
    }
    MultiByteToWideChar(CP_UTF8, 0, path, -1, w, wlen);
    lm->file = CreateFileW(w, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    free(w);
    if (lm->file == INVALID_HANDLE_VALUE) {
        lm->file = NULL;
        return 0;
    }
    LARGE_INTEGER sz;
    if (!GetFileSizeEx(lm->file, &sz) || sz.QuadPart <= 0) return 0;
    lm->mapping = CreateFileMappingW(lm->file, NULL, PAGE_READONLY, 0, 0, NULL);
    if (!lm->mapping) return 0;
    lm->base = (const uint8_t *) MapViewOfFile(lm->mapping, FILE_MAP_READ, 0, 0, 0);
    if (!lm->base) return 0;
    lm->size    = (size_t) sz.QuadPart;
    lm->is_mmap = 1;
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
    lm->base    = (const uint8_t *) p;
    lm->size    = (size_t) st.st_size;
    lm->is_mmap = 1;
    return 1;
#endif
}

static int lm_parse_and_validate(struct ore_bpe_lm * lm, const char ** error) {
    const uint8_t * b = lm->base;
    const size_t    n = lm->size;
    if (!b || n < ORLM_HEADER_BYTES) {
        if (error) *error = "orlm file too small";
        return 0;
    }
    if (memcmp(b, "ORLM", 4) != 0) {
        if (error) *error = "invalid orlm magic";
        return 0;
    }
    const uint16_t version   = ore_rd16(b + 4);
    const uint16_t order     = ore_rd16(b + 6);
    const uint16_t vocab     = ore_rd16(b + 8);
    const uint16_t ext_vocab = ore_rd16(b + 10);
    const uint32_t n1        = lm_rd32(b + 12);
    const uint32_t n2        = lm_rd32(b + 16);
    const uint32_t n3        = lm_rd32(b + 20);
    const uint32_t flags     = lm_rd32(b + 24);
    if (version != 1) {
        if (error) *error = "unsupported orlm version";
        return 0;
    }
    if (order < 1 || order > 3 || vocab == 0 || ext_vocab < vocab + 2u || n1 != (uint32_t) ext_vocab) {
        if (error) *error = "invalid orlm header dimensions";
        return 0;
    }
    const uint64_t off_bi   = (uint64_t) ORLM_HEADER_BYTES + (uint64_t) n1 * ORLM_UNI_BYTES;
    const uint64_t off_tri  = off_bi + (uint64_t) n2 * ORLM_BI_BYTES;
    const uint64_t expected = off_tri + (uint64_t) n3 * ORLM_TRI_BYTES;
    if (expected != (uint64_t) n) {
        if (error) *error = "orlm byte size mismatch";
        return 0;
    }

    const uint8_t * uni = b + ORLM_HEADER_BYTES;
    const uint8_t * bi  = b + (size_t) off_bi;
    const uint8_t * tri = b + (size_t) off_tri;

    // Validate CSR end offsets and finite F16 scores once at open so binary searches
    // never read out of bounds and NaN/Inf entries never poison beam search.
    uint32_t prev = 0;
    for (uint32_t i = 0; i < n1; ++i) {
        const uint8_t * p   = uni + (size_t) i * ORLM_UNI_BYTES;
        const uint32_t  end = lm_rd32(p + 4u);
        if (end < prev || end > n2) {
            if (error) *error = "corrupt orlm bigram CSR offsets";
            return 0;
        }
        if ((ore_rd16(p + 0u) & 0x7C00u) == 0x7C00u || (ore_rd16(p + 2u) & 0x7C00u) == 0x7C00u) {
            if (error) *error = "non-finite orlm unigram score";
            return 0;
        }
        prev = end;
    }
    prev = 0;
    for (uint32_t i = 0; i < n2; ++i) {
        const uint8_t * p   = bi + (size_t) i * ORLM_BI_BYTES;
        const uint32_t  end = lm_rd32(p + 6u);
        if (end < prev || end > n3) {
            if (error) *error = "corrupt orlm trigram CSR offsets";
            return 0;
        }
        if ((ore_rd16(p + 2u) & 0x7C00u) == 0x7C00u || (ore_rd16(p + 4u) & 0x7C00u) == 0x7C00u) {
            if (error) *error = "non-finite orlm bigram score";
            return 0;
        }
        prev = end;
    }
    for (uint32_t i = 0; i < n3; ++i) {
        const uint8_t * p = tri + (size_t) i * ORLM_TRI_BYTES;
        if ((ore_rd16(p + 2u) & 0x7C00u) == 0x7C00u) {
            if (error) *error = "non-finite orlm trigram score";
            return 0;
        }
    }

    lm->order          = order;
    lm->vocab_size     = vocab;
    lm->ext_vocab_size = ext_vocab;
    lm->n1             = n1;
    lm->n2             = n2;
    lm->n3             = n3;
    lm->flags          = flags;
    lm->uni            = uni;
    lm->bi             = bi;
    lm->tri            = tri;
    return 1;
}

ore_bpe_lm * ore_bpe_lm_open(const char * path, const char ** error) {
    if (!path || !*path) {
        if (error) *error = "no orlm path";
        return NULL;
    }
    struct ore_bpe_lm * lm = (struct ore_bpe_lm *) calloc(1, sizeof(*lm));
    if (!lm) {
        if (error) *error = "out of memory";
        return NULL;
    }
    // Mark as mmap-backed before lm_map_file so partial Windows handle failures
    // are always closed by ore_bpe_lm_close().
    lm->is_mmap = 1;
    if (!lm_map_file(lm, path)) {
        if (error) *error = "cannot map orlm file";
        ore_bpe_lm_close(lm);
        return NULL;
    }
    if (!lm_parse_and_validate(lm, error)) {
        ore_bpe_lm_close(lm);
        return NULL;
    }
    return lm;
}

ore_bpe_lm * ore_bpe_lm_open_bytes(const uint8_t * bytes, size_t n_bytes, const char ** error) {
    if (!bytes || n_bytes < ORLM_HEADER_BYTES) {
        if (error) *error = "invalid orlm buffer";
        return NULL;
    }
    struct ore_bpe_lm * lm = (struct ore_bpe_lm *) calloc(1, sizeof(*lm));
    if (!lm) {
        if (error) *error = "out of memory";
        return NULL;
    }
    uint8_t * copy = (uint8_t *) malloc(n_bytes);
    if (!copy) {
        if (error) *error = "out of memory";
        free(lm);
        return NULL;
    }
    memcpy(copy, bytes, n_bytes);
    lm->base    = copy;
    lm->size    = n_bytes;
    lm->is_mmap = 0;
    if (!lm_parse_and_validate(lm, error)) {
        ore_bpe_lm_close(lm);
        return NULL;
    }
    return lm;
}

void ore_bpe_lm_close(ore_bpe_lm * lm) {
    if (!lm) return;
    if (lm->is_mmap) {
#if defined(_WIN32)
        if (lm->base) UnmapViewOfFile(lm->base);
        if (lm->mapping) CloseHandle(lm->mapping);
        if (lm->file) CloseHandle(lm->file);
#else
        if (lm->base) munmap((void *) lm->base, lm->size);
#endif
    } else {
        free((void *) lm->base);
    }
    free(lm);
}

int      ore_bpe_lm_vocab_size(const ore_bpe_lm * lm) { return lm ? (int) lm->vocab_size : 0; }
int      ore_bpe_lm_bos_id(const ore_bpe_lm * lm) { return lm ? (int) lm->vocab_size : 0; }
int      ore_bpe_lm_eos_id(const ore_bpe_lm * lm) { return lm ? (int) lm->vocab_size + 1 : 0; }
uint32_t ore_bpe_lm_unigram_count(const ore_bpe_lm * lm) { return lm ? lm->n1 : 0u; }
uint32_t ore_bpe_lm_bigram_count(const ore_bpe_lm * lm) { return lm ? lm->n2 : 0u; }
uint32_t ore_bpe_lm_trigram_count(const ore_bpe_lm * lm) { return lm ? lm->n3 : 0u; }
uint32_t ore_bpe_lm_script_mask(const ore_bpe_lm * lm) {
    if (!lm) return 0u;
    const uint32_t mask = lm->flags & 0x0Fu;
    return mask ? mask : 0x07u;  // default: EN (bit 0) | RU (bit 1) | EL (bit 2)
}

static int32_t find_bi(const struct ore_bpe_lm * lm, int w1, int w2) {
    if (w1 < 0 || (uint32_t) w1 >= lm->n1 || w2 < 0 || w2 > 0xffff) return -1;
    uint32_t lo = (w1 == 0) ? 0u : lm_rd32(lm->uni + (size_t) (w1 - 1) * ORLM_UNI_BYTES + 4u);
    uint32_t hi = lm_rd32(lm->uni + (size_t) w1 * ORLM_UNI_BYTES + 4u);
    const uint16_t target = (uint16_t) w2;
    while (lo < hi) {
        const uint32_t mid = lo + ((hi - lo) >> 1);
        const uint16_t tok = ore_rd16(lm->bi + (size_t) mid * ORLM_BI_BYTES);
        if (tok < target) {
            lo = mid + 1u;
        } else if (tok > target) {
            hi = mid;
        } else {
            return (int32_t) mid;
        }
    }
    return -1;
}

static int32_t find_tri(const struct ore_bpe_lm * lm, int32_t bi_idx, int w3) {
    if (bi_idx < 0 || (uint32_t) bi_idx >= lm->n2 || w3 < 0 || w3 > 0xffff) return -1;
    uint32_t lo = (bi_idx == 0) ? 0u : lm_rd32(lm->bi + (size_t) (bi_idx - 1) * ORLM_BI_BYTES + 6u);
    uint32_t hi = lm_rd32(lm->bi + (size_t) bi_idx * ORLM_BI_BYTES + 6u);
    const uint16_t target = (uint16_t) w3;
    while (lo < hi) {
        const uint32_t mid = lo + ((hi - lo) >> 1);
        const uint16_t tok = ore_rd16(lm->tri + (size_t) mid * ORLM_TRI_BYTES);
        if (tok < target) {
            lo = mid + 1u;
        } else if (tok > target) {
            hi = mid;
        } else {
            return (int32_t) mid;
        }
    }
    return -1;
}

static float log10_bigram(const struct ore_bpe_lm * lm, int h2, int w) {
    const int32_t bi_i = find_bi(lm, h2, w);
    if (bi_i >= 0) {
        return ore_f16_to_f32(ore_rd16(lm->bi + (size_t) bi_i * ORLM_BI_BYTES + 2u));
    }
    const float bow = ore_f16_to_f32(ore_rd16(lm->uni + (size_t) h2 * ORLM_UNI_BYTES + 2u));
    const float lp  = ore_f16_to_f32(ore_rd16(lm->uni + (size_t) w * ORLM_UNI_BYTES));
    return bow + lp;
}

float ore_bpe_lm_log10_prob(const ore_bpe_lm * lm, int h1, int h2, int w) {
    if (!lm || w < 0 || (uint32_t) w >= lm->n1) return ORLM_LOG10_FLOOR;
    if (h1 >= 0 && (uint32_t) h1 < lm->n1 && h2 >= 0 && (uint32_t) h2 < lm->n1) {
        const int32_t bi_h = find_bi(lm, h1, h2);
        if (bi_h >= 0) {
            const int32_t tri_i = find_tri(lm, bi_h, w);
            if (tri_i >= 0) {
                return ore_f16_to_f32(ore_rd16(lm->tri + (size_t) tri_i * ORLM_TRI_BYTES + 2u));
            }
            const float bow12 = ore_f16_to_f32(ore_rd16(lm->bi + (size_t) bi_h * ORLM_BI_BYTES + 4u));
            return bow12 + log10_bigram(lm, h2, w);
        }
    }
    if (h2 >= 0 && (uint32_t) h2 < lm->n1) {
        return log10_bigram(lm, h2, w);
    }
    return ore_f16_to_f32(ore_rd16(lm->uni + (size_t) w * ORLM_UNI_BYTES));
}

float ore_bpe_lm_ln_prob(const ore_bpe_lm * lm, int h1, int h2, int w) {
    return (float) ((double) ore_bpe_lm_log10_prob(lm, h1, h2, w) * ORLM_LN10);
}
