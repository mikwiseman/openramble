// ore_addon.c - Shared "ORLORA01" low-rank add-on loader, validator, base-model
// fingerprint, and sidecar discovery for ore_scribe, ore_ear, and Voice 5.1.
//
// Plain C11, zero external dependencies; matches engine/scripts/check-symbols.sh.
#include "ore_addon_internal.h"
#include "ore_internal.h"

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

#define ORLORA_HEADER_BYTES 96u
#define ORLORA_ENTRY_BYTES  40u
#define ORLORA_ALIGN        64u
#define ORBASE_SAMPLES      64u
#define ORBASE_SLICE_BYTES  256u
#define ORBASE_MAX_TAIL     (ORBASE_SAMPLES * ORBASE_SLICE_BYTES)

ORE_INLINE uint16_t lora_rd16(const uint8_t * p) {
    uint16_t v;
    memcpy(&v, p, 2);
    return v;
}

ORE_INLINE uint32_t lora_rd32(const uint8_t * p) {
    uint32_t v;
    memcpy(&v, p, 4);
    return v;
}

ORE_INLINE uint64_t lora_rd64(const uint8_t * p) {
    uint64_t v;
    memcpy(&v, p, 8);
    return v;
}

ORE_INLINE float lora_rdf32(const uint8_t * p) {
    float v;
    memcpy(&v, p, 4);
    return v;
}

ORE_INLINE void lora_wr64(uint8_t * p, uint64_t v) {
    memcpy(p, &v, 8);
}

ORE_INLINE uint64_t lora_align64(uint64_t n) {
    return (n + (ORLORA_ALIGN - 1u)) & ~(uint64_t) (ORLORA_ALIGN - 1u);
}

// IEEE 802.3 CRC32 (16-entry nibble table, 64 bytes of rodata).
static uint32_t lora_crc32_update(uint32_t crc, const uint8_t * data, size_t len) {
    static const uint32_t tbl[16] = {
        0x00000000u, 0x1db71064u, 0x3b6e20c8u, 0x26d930acu,
        0x76dc4190u, 0x6b6b51f4u, 0x4db26158u, 0x5005713cu,
        0xedb88320u, 0xf00f9344u, 0xd6d6a3e8u, 0xcb61b38cu,
        0x9b64c2b0u, 0x86d3d2d4u, 0xa00ae278u, 0xbdbdf21cu,
    };
    for (size_t i = 0; i < len; ++i) {
        crc ^= data[i];
        crc = (crc >> 4) ^ tbl[crc & 0x0fu];
        crc = (crc >> 4) ^ tbl[crc & 0x0fu];
    }
    return crc;
}

static uint32_t lora_crc32(const uint8_t * data, size_t len) {
    return lora_crc32_update(0xffffffffu, data, len) ^ 0xffffffffu;
}

// Checks every IEEE binary16 element is finite (exponent bits 0x7c00 != 0x7c00).
static int lora_check_f16(const uint16_t * p, size_t n) {
    for (size_t i = 0; i < n; ++i) {
        if ((p[i] & 0x7c00u) == 0x7c00u) return 0;
    }
    return 1;
}

int ore_addon_gguf_hash(const ore_gguf * g, uint8_t out32[32]) {
    if (!g || !out32) return 0;
    const uint8_t * base      = ore_gguf_base(g);
    const size_t    file_size = ore_gguf_file_bytes(g);
    size_t          tlen      = 0;
    const uint8_t * tbuf      = ore_gguf_tensor_table(g, &tlen);
    if (!base || file_size == 0u || !tbuf || tlen == 0u) return 0;
    if (tbuf < base || (size_t) (tbuf - base) > file_size || tlen > file_size - (size_t) (tbuf - base)) return 0;

    const size_t header_end = (size_t) (tbuf - base) + tlen;
    const size_t tail_len   = file_size - header_end;

    uint8_t hdr_sha[32];
    ore_speaker_sha256(base, header_end, hdr_sha);

    const size_t sample_bytes = tail_len <= ORBASE_MAX_TAIL ? tail_len : (size_t) ORBASE_MAX_TAIL;
    const size_t buf_len      = 56u + sample_bytes;
    uint8_t *    buf          = (uint8_t *) malloc(buf_len);
    if (!buf) return 0;

    memcpy(buf, "ORBASEH1", 8);
    lora_wr64(buf + 8, (uint64_t) file_size);
    lora_wr64(buf + 16, (uint64_t) header_end);
    memcpy(buf + 24, hdr_sha, 32);

    uint8_t * dst = buf + 56;
    if (tail_len <= ORBASE_MAX_TAIL) {
        if (tail_len > 0u) memcpy(dst, base + header_end, tail_len);
    } else {
        const uint64_t span = (uint64_t) (tail_len - ORBASE_SLICE_BYTES);
        const uint64_t q    = span / (ORBASE_SAMPLES - 1u);
        const uint64_t r    = span % (ORBASE_SAMPLES - 1u);
        for (uint64_t i = 0; i < ORBASE_SAMPLES; ++i) {
            const uint64_t off = (uint64_t) header_end + q * i + (r * i) / (ORBASE_SAMPLES - 1u);
            memcpy(dst + (size_t) i * ORBASE_SLICE_BYTES, base + (size_t) off, ORBASE_SLICE_BYTES);
        }
    }

    ore_speaker_sha256(buf, buf_len, out32);
    free(buf);
    return 1;
}

// Returns 1 if mapped, 0 if file absent/unopenable, -1 if present and broken.
static int lora_map_file(ore_addon * a, const char * path, const char ** error) {
#if defined(_WIN32)
    int       wlen = MultiByteToWideChar(CP_UTF8, 0, path, -1, NULL, 0);
    wchar_t * w    = (wchar_t *) malloc(sizeof(wchar_t) * (size_t) (wlen > 0 ? wlen : 1));
    if (!w || wlen <= 0) {
        free(w);
        if (error) *error = "out of memory";
        return -1;
    }
    MultiByteToWideChar(CP_UTF8, 0, path, -1, w, wlen);
    HANDLE fh = CreateFileW(w, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    free(w);
    if (fh == INVALID_HANDLE_VALUE) {
        if (error) *error = "cannot open orlora file";
        return 0;
    }
    a->win_file = (void *) fh;
    LARGE_INTEGER sz;
    if (!GetFileSizeEx(fh, &sz) || sz.QuadPart <= 0) {
        if (error) *error = "empty or unreadable orlora file";
        return -1;
    }
    HANDLE mh = CreateFileMappingW(fh, NULL, PAGE_READONLY, 0, 0, NULL);
    if (!mh) {
        if (error) *error = "cannot map orlora file";
        return -1;
    }
    a->win_mapping = (void *) mh;
    a->base        = (const uint8_t *) MapViewOfFile(mh, FILE_MAP_READ, 0, 0, 0);
    if (!a->base) {
        if (error) *error = "cannot map orlora file";
        return -1;
    }
    a->size    = (size_t) sz.QuadPart;
    a->is_mmap = 1;
    return 1;
#else
    int fd = open(path, O_RDONLY);
    if (fd < 0) {
        if (error) *error = "cannot open orlora file";
        return 0;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0) {
        close(fd);
        if (error) *error = "empty or non-regular orlora file";
        return -1;
    }
    void * p = mmap(NULL, (size_t) st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (p == MAP_FAILED) {
        if (error) *error = "cannot map orlora file";
        return -1;
    }
    a->base    = (const uint8_t *) p;
    a->size    = (size_t) st.st_size;
    a->is_mmap = 1;
    return 1;
#endif
}

static int lora_parse_and_validate(ore_addon * a, const ore_addon_model_spec * spec, const char ** error) {
    const uint8_t * b = a->base;
    const size_t    n = a->size;
    if (!b || n < ORLORA_HEADER_BYTES) {
        if (error) *error = "orlora file too small";
        return 0;
    }
    if (memcmp(b, "ORLORA01", 8) != 0) {
        if (error) *error = "invalid orlora magic";
        return 0;
    }

    const uint32_t version      = lora_rd32(b + 8);
    const uint32_t flags        = lora_rd32(b + 12);
    const uint32_t arch         = lora_rd32(b + 16);
    const uint32_t dtype        = lora_rd32(b + 20);
    const uint32_t n_entries    = lora_rd32(b + 24);
    const uint32_t reserved0    = lora_rd32(b + 28);
    const uint32_t data_crc32   = lora_rd32(b + 32);
    const uint32_t header_crc32 = lora_rd32(b + 36);
    const uint64_t data_bytes   = lora_rd64(b + 72);
    const uint64_t reserved1    = lora_rd64(b + 80);
    const uint64_t reserved2    = lora_rd64(b + 88);

    if (version != 1u) {
        if (error) *error = "unsupported orlora version";
        return 0;
    }
    if ((flags & ~ORE_ADDON_FLAG_CRC32) != 0u) {
        if (error) *error = "unsupported orlora flags";
        return 0;
    }
    if (reserved0 != 0u || reserved1 != 0u || reserved2 != 0u) {
        if (error) *error = "invalid orlora reserved header field";
        return 0;
    }
    if (!(flags & ORE_ADDON_FLAG_CRC32) && (data_crc32 != 0u || header_crc32 != 0u)) {
        if (error) *error = "unexpected orlora checksum field";
        return 0;
    }
    if (arch != ORE_ADDON_ARCH_SCRIBE && arch != ORE_ADDON_ARCH_EAR && arch != ORE_ADDON_ARCH_VOICE) {
        if (error) *error = "unsupported orlora architecture";
        return 0;
    }
    if (spec && arch != spec->arch) {
        if (error) *error = "orlora architecture does not match model";
        return 0;
    }
    if (dtype != ORE_ADDON_F16) {
        if (error) *error = "unsupported orlora dtype";
        return 0;
    }
    if (n_entries == 0u || n_entries > ORE_ADDON_MAX_ENTRIES) {
        if (error) *error = "invalid orlora entry count";
        return 0;
    }
    if ((data_bytes & (ORLORA_ALIGN - 1u)) != 0u) {
        if (error) *error = "unaligned orlora data size";
        return 0;
    }

    const uint64_t dir_end    = (uint64_t) ORLORA_HEADER_BYTES + (uint64_t) n_entries * ORLORA_ENTRY_BYTES;
    const uint64_t data_start = lora_align64(dir_end);
    if ((uint64_t) n < data_start) {
        if (error) *error = "truncated orlora directory";
        return 0;
    }
    for (uint64_t i = dir_end; i < data_start; ++i) {
        if (b[i] != 0u) {
            if (error) *error = "corrupt orlora directory padding";
            return 0;
        }
    }
    if (data_bytes > UINT64_MAX - data_start) {
        if (error) *error = "orlora size overflow";
        return 0;
    }
    if ((uint64_t) n != data_start + data_bytes) {
        if (error) *error = "orlora byte size mismatch";
        return 0;
    }

    if (flags & ORE_ADDON_FLAG_CRC32) {
        uint32_t hcrc = lora_crc32_update(0xffffffffu, b, 36u);
        hcrc          = lora_crc32_update(hcrc, b + 40u, (size_t) data_start - 40u) ^ 0xffffffffu;
        if (hcrc != header_crc32) {
            if (error) *error = "orlora header checksum mismatch";
            return 0;
        }
        const uint32_t dcrc = lora_crc32(b + (size_t) data_start, (size_t) data_bytes);
        if (dcrc != data_crc32) {
            if (error) *error = "orlora data checksum mismatch";
            return 0;
        }
    }

    memcpy(a->base_model_sha256, b + 40u, 32u);
    if (spec) {
        uint8_t expected[32];
        if (!ore_addon_gguf_hash(spec->g, expected)) {
            if (error) *error = "cannot hash base model";
            return 0;
        }
        if (memcmp(expected, a->base_model_sha256, 32u) != 0) {
            if (error) *error = "orlora does not belong to this model";
            return 0;
        }
    }

    a->entries = (ore_addon_entry *) calloc(n_entries, sizeof(ore_addon_entry));
    if (!a->entries) {
        if (error) *error = "out of memory";
        return 0;
    }
    for (int l = 0; l < ORE_ADDON_MAX_LAYERS; ++l) {
        for (int s = 0; s < ORE_ADDON_ENC_SLOTS; ++s) a->enc_idx[l][s] = -1;
        a->enc_mask[l] = 0u;
    }
    for (int l = 0; l < ORE_ADDON_MAX_WRITERS; ++l) {
        for (int s = 0; s < ORE_ADDON_DEC_SLOTS; ++s) a->dec_idx[l][s] = -1;
        a->dec_mask[l] = 0u;
    }

    uint64_t prev_key = 0;
    uint64_t cur_off  = 0;
    int      max_rank = 0;
    for (uint32_t i = 0; i < n_entries; ++i) {
        const uint8_t * ent      = b + ORLORA_HEADER_BYTES + (size_t) i * ORLORA_ENTRY_BYTES;
        const uint16_t  section  = lora_rd16(ent + 0);
        const uint16_t  layer    = lora_rd16(ent + 2);
        const uint16_t  slot     = lora_rd16(ent + 4);
        const uint16_t  rank     = lora_rd16(ent + 6);
        const uint32_t  in_dim   = lora_rd32(ent + 8);
        const uint32_t  out_dim  = lora_rd32(ent + 12);
        const float     scale    = lora_rdf32(ent + 16);
        const uint32_t  reserved = lora_rd32(ent + 20);
        const uint64_t  a_off    = lora_rd64(ent + 24);
        const uint64_t  b_off    = lora_rd64(ent + 32);

        if (reserved != 0u) {
            if (error) *error = "invalid orlora directory entry";
            return 0;
        }
        if (rank < ORE_ADDON_MIN_RANK || rank > ORE_ADDON_MAX_RANK) {
            if (error) *error = "invalid orlora rank";
            return 0;
        }
        if (in_dim == 0u || out_dim == 0u || in_dim > 65536u || out_dim > 65536u) {
            if (error) *error = "invalid orlora matrix dimensions";
            return 0;
        }
        if (!isfinite(scale)) {
            if (error) *error = "non-finite orlora scale";
            return 0;
        }
        if (section == ORE_ADDON_SEC_ENC) {
            if (layer >= ORE_ADDON_MAX_LAYERS || slot >= ORE_ADDON_ENC_SLOTS) {
                if (error) *error = "invalid orlora encoder target";
                return 0;
            }
        } else if (section == ORE_ADDON_SEC_DEC) {
            if (layer >= ORE_ADDON_MAX_WRITERS || slot >= ORE_ADDON_DEC_SLOTS) {
                if (error) *error = "invalid orlora decoder target";
                return 0;
            }
        } else {
            if (error) *error = "invalid orlora section";
            return 0;
        }

        const uint64_t key = ((uint64_t) section << 32) | ((uint64_t) layer << 16) | (uint64_t) slot;
        if (i > 0u && key <= prev_key) {
            if (error) *error = "invalid orlora directory order";
            return 0;
        }
        prev_key = key;

        if (spec && spec->shape_fn) {
            uint32_t exp_in = 0, exp_out = 0;
            if (!spec->shape_fn(spec->model, (int) section, (int) layer, (int) slot, &exp_in, &exp_out) ||
                exp_in != in_dim || exp_out != out_dim) {
                if (error) *error = "orlora shape does not match model";
                return 0;
            }
        }

        const uint64_t a_raw = (uint64_t) rank * (uint64_t) in_dim * 2u;
        const uint64_t a_aln = lora_align64(a_raw);
        const uint64_t b_raw = (uint64_t) out_dim * (uint64_t) rank * 2u;
        const uint64_t b_aln = lora_align64(b_raw);
        if ((a_off & (ORLORA_ALIGN - 1u)) != 0u || (b_off & (ORLORA_ALIGN - 1u)) != 0u ||
            a_off < cur_off || a_off > data_bytes || a_aln > data_bytes - a_off ||
            b_off < a_off + a_aln || b_off > data_bytes || b_aln > data_bytes - b_off) {
            if (error) *error = "invalid orlora data offset";
            return 0;
        }
        cur_off = b_off + b_aln;

        const size_t           a_abs = (size_t) (data_start + a_off);
        const size_t           b_abs = (size_t) (data_start + b_off);
        const uint16_t * const a_ptr = (const uint16_t *) (b + a_abs);
        const uint16_t * const b_ptr = (const uint16_t *) (b + b_abs);
        if (!lora_check_f16(a_ptr, (size_t) rank * (size_t) in_dim) ||
            !lora_check_f16(b_ptr, (size_t) out_dim * (size_t) rank)) {
            if (error) *error = "non-finite orlora weight";
            return 0;
        }

        ore_addon_entry * e = &a->entries[i];
        e->section          = section;
        e->layer            = layer;
        e->slot             = slot;
        e->rank             = rank;
        e->in_dim           = in_dim;
        e->out_dim          = out_dim;
        e->scale            = scale;
        e->a_byte_off       = a_abs;
        e->b_byte_off       = b_abs;
        e->a                = a_ptr;
        e->b                = b_ptr;

        if ((int) rank > max_rank) max_rank = (int) rank;
        if (section == ORE_ADDON_SEC_ENC) {
            a->enc_idx[layer][slot] = (int16_t) i;
            a->enc_mask[layer] |= (1u << slot);
            a->has_enc = 1;
        } else {
            a->dec_idx[layer][slot] = (int16_t) i;
            a->dec_mask[layer] |= (1u << slot);
            a->has_dec = 1;
        }
    }

    a->flags      = flags;
    a->arch       = arch;
    a->dtype      = dtype;
    a->n_entries  = (int) n_entries;
    a->max_rank   = max_rank;
    a->data_start = (size_t) data_start;
    a->data_bytes = (size_t) data_bytes;
    return 1;
}

void ore_addon_close(ore_addon * a) {
    if (!a) return;
    free(a->entries);
    if (a->is_mmap) {
#if defined(_WIN32)
        if (a->base) UnmapViewOfFile(a->base);
        if (a->win_mapping) CloseHandle((HANDLE) a->win_mapping);
        if (a->win_file) CloseHandle((HANDLE) a->win_file);
#else
        if (a->base) munmap((void *) a->base, a->size);
#endif
    } else {
        ore_free((void *) a->base);
    }
    free(a);
}

void ore_addon_read_ahead(const ore_addon * a) {
    if (!a || !a->is_mmap || !a->base) return;
    const volatile uint8_t * p = a->base;
    for (size_t at = 0; at < a->size; at += 4096) (void) p[at];
}

static ore_addon * lora_open_file_raw(const char * path, const ore_addon_model_spec * spec, const char ** error,
                                      int * absent) {
    if (absent) *absent = 0;
    if (!path || !*path) {
        if (error) *error = "no orlora path";
        return NULL;
    }
    ore_addon * a = (ore_addon *) calloc(1, sizeof(*a));
    if (!a) {
        if (error) *error = "out of memory";
        return NULL;
    }
    a->is_mmap   = 1;
    const int mr = lora_map_file(a, path, error);
    if (mr != 1) {
        if (mr == 0 && absent) *absent = 1;
        ore_addon_close(a);
        return NULL;
    }
    if (!lora_parse_and_validate(a, spec, error)) {
        ore_addon_close(a);
        return NULL;
    }
    return a;
}

ore_addon * ore_addon_open_file(const char * path, const ore_addon_model_spec * spec, const char ** error) {
    int absent = 0;
    return lora_open_file_raw(path, spec, error, &absent);
}

ore_addon * ore_addon_open_memory(const void * bytes, size_t size, const ore_addon_model_spec * spec,
                                  const char ** error) {
    if (!bytes || size < ORLORA_HEADER_BYTES) {
        if (error) *error = "orlora file too small";
        return NULL;
    }
    ore_addon * a = (ore_addon *) calloc(1, sizeof(*a));
    if (!a) {
        if (error) *error = "out of memory";
        return NULL;
    }
    uint8_t * copy = (uint8_t *) ore_alloc(size);
    if (!copy) {
        if (error) *error = "out of memory";
        free(a);
        return NULL;
    }
    memcpy(copy, bytes, size);
    a->base    = copy;
    a->size    = size;
    a->is_mmap = 0;
    if (!lora_parse_and_validate(a, spec, error)) {
        ore_addon_close(a);
        return NULL;
    }
    return a;
}

void ore_addon_probe_beside(const char * model_path, const ore_addon_model_spec * spec, ore_addon ** out) {
    if (out) *out = NULL;
    if (!model_path || !*model_path || !spec || !out) return;
    const size_t n   = strlen(model_path);
    char *       buf = (char *) malloc(n + 16u);
    if (!buf) return;

    // 1. <model_path>.orlora
    memcpy(buf, model_path, n);
    memcpy(buf + n, ".orlora", 8u);
    int         absent = 0;
    ore_addon * a      = lora_open_file_raw(buf, spec, NULL, &absent);
    if (a) {
        *out = a;
        free(buf);
        return;
    }
    // 2. If ending with .gguf, try <stem>.orlora
    if (n > 5u && memcmp(model_path + n - 5u, ".gguf", 5u) == 0) {
        memcpy(buf, model_path, n - 5u);
        memcpy(buf + (n - 5u), ".orlora", 8u);
        a = lora_open_file_raw(buf, spec, NULL, &absent);
        if (a) *out = a;
    }
    free(buf);
}
