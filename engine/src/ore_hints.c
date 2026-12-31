// ore_hints.c - ORHINT01 binary format loader, validator, sidecar probing, and
// session hint state management.
//
// Zero external dependencies; strictly matches engine/scripts/check-symbols.sh.
#include "ore_hints.h"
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

#define ORHINT_HEADER_BYTES 32u
#define ORHINT_ENTRY_BYTES  16u
#define ORHINT_ALIGN        64u
#define ORHINT_MAX_LAYERS   64u
#define ORHINT_MAX_DMODEL   16384u
#define ORHINT_MAX_DIM      4096u
#define ORHINT_MAX_STEPS    (1 << 20)

ORE_INLINE uint32_t hint_rd32(const uint8_t * p) {
    uint32_t v;
    memcpy(&v, p, 4);
    return v;
}

ORE_INLINE uint64_t hint_rd64(const uint8_t * p) {
    uint64_t v;
    memcpy(&v, p, 8);
    return v;
}

ORE_INLINE float hint_rdf32(const uint8_t * p) {
    float v;
    memcpy(&v, p, 4);
    return v;
}

ORE_INLINE uint64_t hint_align64(uint64_t n) { return (n + (ORHINT_ALIGN - 1u)) & ~(uint64_t) (ORHINT_ALIGN - 1u); }

// Standard IEEE 802.3 CRC32 (tableless nibble-4 or 256-entry lazy-free bitwise;
// small 16-entry nibble table uses 64 bytes of rodata and runs at ~1 GB/s).
static uint32_t hint_crc32(const uint8_t * data, size_t len) {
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

// Returns 1 if mapped, 0 if file does not exist / cannot be opened, -1 if file
// exists but is empty, non-regular, or failed to map.
static int hint_map_file(struct ore_hints * h, const char * path, const char ** error) {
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
        if (error) *error = "cannot open orhint file";
        return 0;
    }
    h->win_file = (void *) fh;
    LARGE_INTEGER sz;
    if (!GetFileSizeEx(fh, &sz) || sz.QuadPart <= 0) {
        if (error) *error = "empty or unreadable orhint file";
        return -1;
    }
    HANDLE mh = CreateFileMappingW(fh, NULL, PAGE_READONLY, 0, 0, NULL);
    if (!mh) {
        if (error) *error = "cannot map orhint file";
        return -1;
    }
    h->win_mapping = (void *) mh;
    h->base = (const uint8_t *) MapViewOfFile(mh, FILE_MAP_READ, 0, 0, 0);
    if (!h->base) {
        if (error) *error = "cannot map orhint file";
        return -1;
    }
    h->size    = (size_t) sz.QuadPart;
    h->is_mmap = 1;
    return 1;
#else
    int fd = open(path, O_RDONLY);
    if (fd < 0) {
        if (error) *error = "cannot open orhint file";
        return 0;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0) {
        close(fd);
        if (error) *error = "empty or non-regular orhint file";
        return -1;
    }
    // Shared: Metal copies every page of a private mapping. See map_file in ore_gguf.c.
    void * p = mmap(NULL, (size_t) st.st_size, PROT_READ, MAP_SHARED, fd, 0);
    close(fd);
    if (p == MAP_FAILED) {
        if (error) *error = "cannot map orhint file";
        return -1;
    }
    h->base    = (const uint8_t *) p;
    h->size    = (size_t) st.st_size;
    h->is_mmap = 1;
    return 1;
#endif
}

static int hint_parse_and_validate(struct ore_hints * h, const char ** error) {
    const uint8_t * b = h->base;
    const size_t    n = h->size;
    if (!b || n < ORHINT_HEADER_BYTES) {
        if (error) *error = "orhint file too small";
        return 0;
    }
    if (memcmp(b, "ORHINT01", 8) != 0) {
        if (error) *error = "invalid orhint magic";
        return 0;
    }
    const uint32_t flags      = hint_rd32(b + 8);
    const uint32_t d_model    = hint_rd32(b + 12);
    const uint32_t hint_dim   = hint_rd32(b + 16);
    const uint32_t n_layers   = hint_rd32(b + 20);
    const uint32_t dtype      = hint_rd32(b + 24);
    const uint32_t data_crc32 = hint_rd32(b + 28);

    if ((flags & ~ORE_HINT_FLAG_DATA_CRC32) != 0u) {
        if (error) *error = "unsupported orhint flags";
        return 0;
    }
    if (!(flags & ORE_HINT_FLAG_DATA_CRC32) && data_crc32 != 0u) {
        if (error) *error = "unexpected orhint checksum field";
        return 0;
    }
    if (d_model < 16u || d_model > ORHINT_MAX_DMODEL || (d_model & 15u) != 0u) {
        if (error) *error = "invalid orhint d_model";
        return 0;
    }
    if (hint_dim == 0u || hint_dim > ORHINT_MAX_DIM) {
        if (error) *error = "invalid orhint hint_dim";
        return 0;
    }
    if (n_layers == 0u || n_layers > ORHINT_MAX_LAYERS) {
        if (error) *error = "invalid orhint n_layers";
        return 0;
    }
    if (dtype != ORE_HINT_F16 && dtype != ORE_HINT_Q8_0 && dtype != ORE_HINT_I8) {
        if (error) *error = "unsupported orhint dtype";
        return 0;
    }
    if (dtype == ORE_HINT_Q8_0 && (hint_dim % ORE_Q80_BLOCK) != 0u) {
        if (error) *error = "orhint Q8_0 requires hint_dim multiple of 32";
        return 0;
    }

    const uint64_t table_end  = (uint64_t) ORHINT_HEADER_BYTES + (uint64_t) n_layers * ORHINT_ENTRY_BYTES;
    const uint64_t data_start = hint_align64(table_end);
    if ((uint64_t) n < data_start) {
        if (error) *error = "truncated orhint layer table";
        return 0;
    }
    for (uint64_t i = table_end; i < data_start; ++i) {
        if (b[i] != 0u) {
            if (error) *error = "corrupt orhint header padding";
            return 0;
        }
    }

    uint64_t scale_bytes = 0;
    uint64_t w_bytes     = 0;
    if (dtype == ORE_HINT_F16) {
        w_bytes = (uint64_t) d_model * (uint64_t) hint_dim * 2u;
    } else if (dtype == ORE_HINT_Q8_0) {
        w_bytes = (uint64_t) d_model * (uint64_t) (hint_dim / ORE_Q80_BLOCK) * (uint64_t) ORE_Q80_BYTES;
    } else {
        scale_bytes = hint_align64((uint64_t) d_model * 4u);
        w_bytes     = (uint64_t) d_model * (uint64_t) hint_dim;
    }
    const uint64_t layer_bytes  = scale_bytes + w_bytes;
    const uint64_t layer_stride = hint_align64(layer_bytes);
    if (layer_stride == 0u || (uint64_t) n_layers > (UINT64_MAX - data_start) / layer_stride) {
        if (error) *error = "orhint size overflow";
        return 0;
    }
    const uint64_t expected_size = data_start + (uint64_t) n_layers * layer_stride;
    if ((uint64_t) n != expected_size) {
        if (error) *error = "orhint byte size mismatch";
        return 0;
    }

    for (int i = 0; i < 64; ++i) h->layer_to_k[i] = -1;

    uint32_t prev_idx = 0;
    for (uint32_t k = 0; k < n_layers; ++k) {
        const uint8_t * ent   = b + ORHINT_HEADER_BYTES + (size_t) k * ORHINT_ENTRY_BYTES;
        const uint32_t  lidx  = hint_rd32(ent);
        const float     scale = hint_rdf32(ent + 4);
        const uint64_t  off   = hint_rd64(ent + 8);
        if (lidx >= ORHINT_MAX_LAYERS) {
            if (error) *error = "orhint layer index out of range";
            return 0;
        }
        if (k > 0 && lidx <= prev_idx) {
            if (error) *error = "orhint layer indices must be strictly increasing";
            return 0;
        }
        if (!isfinite(scale)) {
            if (error) *error = "non-finite orhint layer scale";
            return 0;
        }
        if ((off & (ORHINT_ALIGN - 1u)) != 0u || off != (uint64_t) k * layer_stride) {
            if (error) *error = "invalid orhint layer offset";
            return 0;
        }
        prev_idx                = lidx;
        h->layers[k].layer_idx  = (int) lidx;
        h->layers[k].scale      = scale;
        h->layers[k].data_off   = (size_t) (data_start + off);
        h->layers[k].data       = b + h->layers[k].data_off;
        if (dtype == ORE_HINT_I8) {
            h->layers[k].row_scales = (const float *) h->layers[k].data;
            h->layers[k].weights    = h->layers[k].data + (size_t) scale_bytes;
            for (uint32_t c = 0; c < d_model; ++c) {
                if (!isfinite(h->layers[k].row_scales[c])) {
                    if (error) *error = "non-finite orhint row scale";
                    return 0;
                }
            }
        } else {
            h->layers[k].row_scales = NULL;
            h->layers[k].weights    = h->layers[k].data;
        }
        h->layer_to_k[lidx] = (int8_t) k;
    }

    if (flags & ORE_HINT_FLAG_DATA_CRC32) {
        const uint32_t got = hint_crc32(b + (size_t) data_start, n - (size_t) data_start);
        if (got != data_crc32) {
            if (error) *error = "orhint data checksum mismatch";
            return 0;
        }
    }

    h->flags        = flags;
    h->d_model      = (int) d_model;
    h->hint_dim     = (int) hint_dim;
    h->n_layers     = (int) n_layers;
    h->dtype        = (int) dtype;
    h->data_start   = (size_t) data_start;
    h->scale_bytes  = (size_t) scale_bytes;
    h->layer_bytes  = (size_t) layer_bytes;
    h->layer_stride = (size_t) layer_stride;
    return 1;
}

void ore_hints_close(ore_hints * h) {
    if (!h) return;
    if (h->is_mmap) {
#if defined(_WIN32)
        if (h->base) UnmapViewOfFile(h->base);
        if (h->win_mapping) CloseHandle((HANDLE) h->win_mapping);
        if (h->win_file) CloseHandle((HANDLE) h->win_file);
#else
        if (h->base) munmap((void *) h->base, h->size);
#endif
    } else {
        ore_free((void *) h->base);
    }
    free(h);
}

ore_hints * ore_hints_open(const char * path, const char ** error) {
    if (!path || !*path) {
        if (error) *error = "no orhint path";
        return NULL;
    }
    struct ore_hints * h = (struct ore_hints *) calloc(1, sizeof(*h));
    if (!h) {
        if (error) *error = "out of memory";
        return NULL;
    }
    h->is_mmap = 1;
    if (hint_map_file(h, path, error) != 1) {
        ore_hints_close(h);
        return NULL;
    }
    if (!hint_parse_and_validate(h, error)) {
        ore_hints_close(h);
        return NULL;
    }
    return h;
}

ore_hints * ore_hints_open_memory(const void * bytes, size_t size, const char ** error) {
    if (!bytes || size < ORHINT_HEADER_BYTES) {
        if (error) *error = "invalid orhint buffer";
        return NULL;
    }
    struct ore_hints * h = (struct ore_hints *) calloc(1, sizeof(*h));
    if (!h) {
        if (error) *error = "out of memory";
        return NULL;
    }
    uint8_t * copy = (uint8_t *) ore_alloc(size);
    if (!copy) {
        if (error) *error = "out of memory";
        free(h);
        return NULL;
    }
    memcpy(copy, bytes, size);
    h->base    = copy;
    h->size    = size;
    h->is_mmap = 0;
    if (!hint_parse_and_validate(h, error)) {
        ore_hints_close(h);
        return NULL;
    }
    return h;
}

int ore_hints_check_model(const struct ore_hints * h, const struct ore_model * m, const char ** error) {
    if (!h || !m) {
        if (error) *error = "invalid model or hints";
        return 0;
    }
    if (h->d_model != m->d_model) {
        if (error) *error = "orhint d_model does not match model";
        return 0;
    }
    for (int k = 0; k < h->n_layers; ++k) {
        if (h->layers[k].layer_idx < 0 || h->layers[k].layer_idx >= m->n_layers) {
            if (error) *error = "orhint layer index exceeds model n_layers";
            return 0;
        }
    }
    return 1;
}

// Probes one candidate sidecar path beside `model_path`.
// Returns: 1 = loaded successfully into *out, 0 = file does not exist, -1 = file exists and is broken.
static int probe_sidecar_path(const char * candidate, const struct ore_model * m, struct ore_hints ** out,
                              const char ** error) {
    struct ore_hints * h = (struct ore_hints *) calloc(1, sizeof(*h));
    if (!h) {
        if (error) *error = "out of memory";
        return -1;
    }
    const char * side_err = NULL;
    h->is_mmap            = 1;
    const int mr          = hint_map_file(h, candidate, &side_err);
    if (mr == 0) {
        ore_hints_close(h);
        return 0;  // absent; do not clobber *error
    }
    if (mr < 0 || !hint_parse_and_validate(h, &side_err) || !ore_hints_check_model(h, m, &side_err)) {
        if (error && side_err) *error = side_err;
        ore_hints_close(h);
        return -1;
    }
    *out = h;
    return 1;
}

// Auto-discovers `<model_path>.orhint` or (if ending in `.gguf`) `<stem>.orhint`
// beside the model file. Returns 1 on success (with `*out == NULL` when no
// sidecar exists), or 0 when a sidecar exists and is broken/incompatible.
int ore_hints_probe_beside(const char * model_path, const struct ore_model * m, struct ore_hints ** out,
                           const char ** error) {
    *out = NULL;
    if (!model_path || !*model_path || !m) return 1;
    const size_t plen = strlen(model_path);
    const char * ext  = ".orhint";
    const size_t elen = 7u;
    char *       cand = (char *) malloc(plen + elen + 1u);
    if (!cand) {
        if (error) *error = "out of memory";
        return 0;
    }
    memcpy(cand, model_path, plen);
    memcpy(cand + plen, ext, elen + 1u);
    int r = probe_sidecar_path(cand, m, out, error);
    if (r != 0) {
        free(cand);
        return r > 0 ? 1 : 0;
    }
    // Also probe `<stem>.orhint` when model_path ends with `.gguf`.
    if (plen > 5u && memcmp(model_path + plen - 5u, ".gguf", 5u) == 0) {
        memcpy(cand, model_path, plen - 5u);
        memcpy(cand + plen - 5u, ext, elen + 1u);
        r = probe_sidecar_path(cand, m, out, error);
        free(cand);
        return r >= 0 ? 1 : 0;
    }
    free(cand);
    return 1;
}

int   ore_hints_d_model(const ore_hints * h) { return h ? h->d_model : 0; }
int   ore_hints_dim(const ore_hints * h) { return h ? h->hint_dim : 0; }
int   ore_hints_n_layers(const ore_hints * h) { return h ? h->n_layers : 0; }
int   ore_hints_dtype(const ore_hints * h) { return h ? h->dtype : 0; }
int   ore_hints_layer_index(const ore_hints * h, int k) {
    return (h && k >= 0 && k < h->n_layers) ? h->layers[k].layer_idx : -1;
}
float ore_hints_layer_scale(const ore_hints * h, int k) {
    return (h && k >= 0 && k < h->n_layers) ? h->layers[k].scale : 0.0f;
}

int ore_model_has_hints(const ore_model * m) { return (m && m->hints != NULL) ? 1 : 0; }
int ore_model_hint_dim(const ore_model * m) { return (m && m->hints) ? m->hints->hint_dim : 0; }
int ore_model_hint_layers(const ore_model * m) { return (m && m->hints) ? m->hints->n_layers : 0; }

static void model_replace_hints(struct ore_model * m, struct ore_hints * nh) {
#if ORE_HAS_METAL
    if (m->metal) ore_metal_model_reset_hints(m->metal);
#endif
    ore_hints_close(m->hints);
    m->hints = nh;
}

ore_status ore_model_load_hints(ore_model * m, const char * path, const char ** error) {
    if (!m) {
        if (error) *error = "invalid model";
        return ORE_ERR_INVALID;
    }
    if (!path) {
        model_replace_hints(m, NULL);
        return ORE_OK;
    }
    ore_hints * h = ore_hints_open(path, error);
    if (!h) return ORE_ERR_INVALID;
    if (!ore_hints_check_model(h, m, error)) {
        ore_hints_close(h);
        return ORE_ERR_INVALID;
    }
    model_replace_hints(m, h);
    return ORE_OK;
}

ore_status ore_model_load_hints_memory(ore_model * m, const void * bytes, size_t size, const char ** error) {
    if (!m) {
        if (error) *error = "invalid model";
        return ORE_ERR_INVALID;
    }
    if (!bytes && size == 0) {
        model_replace_hints(m, NULL);
        return ORE_OK;
    }
    ore_hints * h = ore_hints_open_memory(bytes, size, error);
    if (!h) return ORE_ERR_INVALID;
    if (!ore_hints_check_model(h, m, error)) {
        ore_hints_close(h);
        return ORE_ERR_INVALID;
    }
    model_replace_hints(m, h);
    return ORE_OK;
}

// ---- Session hint state -----------------------------------------------------

void ore_hints_session_clear(struct ore_session * s) {
    if (!s) return;
    ore_free(s->hints_buf);
    s->hints_buf         = NULL;
    s->hints_cap_steps   = 0;
    s->hints_n_steps     = 0;
    s->hints_dim         = 0;
    s->hints_nonzero     = 0;
    s->hints_base_offset = 0;
    s->hints_seg_offset  = 0;
}

ore_status ore_session_set_hints(ore_session * s, const float * hints, int n_steps, int dim) {
    if (!s) return ORE_ERR_INVALID;
    if (hints == NULL || n_steps == 0) {
        if (n_steps < 0 || dim < 0 || (hints == NULL && n_steps > 0)) return ORE_ERR_INVALID;
        ore_hints_session_clear(s);
        return ORE_OK;
    }
    if (n_steps < 0 || n_steps > ORHINT_MAX_STEPS || dim <= 0 || dim > (int) ORHINT_MAX_DIM) return ORE_ERR_INVALID;
    if (s->m->hints && dim != s->m->hints->hint_dim) return ORE_ERR_INVALID;

    const size_t total   = (size_t) n_steps * (size_t) dim;
    int          nonzero = 0;
    for (size_t i = 0; i < total; ++i) {
        const float v = hints[i];
        if (!isfinite(v)) return ORE_ERR_INVALID;
        if (v != 0.0f) nonzero = 1;
    }
    if (!nonzero || !s->m->hints) {
        // All zeros or model without hints: keep zero allocated memory so
        // inference executes the exact unmodified path with zero memory delta.
        ore_hints_session_clear(s);
        s->hints_n_steps = n_steps;
        s->hints_dim     = dim;
        return ORE_OK;
    }

    float * copy = (float *) ore_alloc(total * sizeof(float));
    if (!copy) return ORE_ERR_MEMORY;
    memcpy(copy, hints, total * sizeof(float));
    ore_free(s->hints_buf);
    s->hints_buf         = copy;
    s->hints_cap_steps   = n_steps;
    s->hints_n_steps     = n_steps;
    s->hints_dim         = dim;
    s->hints_nonzero     = 1;
    s->hints_base_offset = 0;
    s->hints_seg_offset  = 0;
    return ORE_OK;
}

ore_status ore_session_append_hints(ore_session * s, const float * hints, int n_steps, int dim) {
    if (!s || n_steps < 0 || dim < 0) return ORE_ERR_INVALID;
    if (n_steps == 0) {
        if (dim != 0 && s->m->hints && dim != s->m->hints->hint_dim) return ORE_ERR_INVALID;
        if (dim != 0 && s->hints_dim > 0 && dim != s->hints_dim) return ORE_ERR_INVALID;
        return ORE_OK;
    }
    if (!hints || dim <= 0 || dim > (int) ORHINT_MAX_DIM) return ORE_ERR_INVALID;
    if (s->m->hints && dim != s->m->hints->hint_dim) return ORE_ERR_INVALID;
    if (s->hints_dim > 0 && dim != s->hints_dim) return ORE_ERR_INVALID;
    if (n_steps > ORHINT_MAX_STEPS - s->hints_n_steps) return ORE_ERR_INVALID;

    const size_t add_elem = (size_t) n_steps * (size_t) dim;
    int          nonzero  = 0;
    for (size_t i = 0; i < add_elem; ++i) {
        const float v = hints[i];
        if (!isfinite(v)) return ORE_ERR_INVALID;
        if (v != 0.0f) nonzero = 1;
    }

    const int new_steps = s->hints_n_steps + n_steps;
    if (!s->m->hints || (!s->hints_nonzero && !nonzero)) {
        s->hints_n_steps = new_steps;
        s->hints_dim     = dim;
        return ORE_OK;
    }

    if (new_steps > s->hints_cap_steps || !s->hints_buf) {
        int cap = s->hints_cap_steps > 0 ? s->hints_cap_steps : 64;
        while (cap < new_steps) {
            if (cap > ORHINT_MAX_STEPS / 2) {
                cap = new_steps;
                break;
            }
            cap *= 2;
        }
        float * nb = (float *) ore_alloc((size_t) cap * (size_t) dim * sizeof(float));
        if (!nb) return ORE_ERR_MEMORY;
        if (s->hints_buf && s->hints_n_steps > 0) {
            memcpy(nb, s->hints_buf, (size_t) s->hints_n_steps * (size_t) dim * sizeof(float));
        }
        ore_free(s->hints_buf);
        s->hints_buf       = nb;
        s->hints_cap_steps = cap;
    }
    // ore_alloc zero-fills newly allocated buffers, so any earlier implicit zero
    // steps [0 .. s->hints_n_steps) are already zero.
    memcpy(s->hints_buf + (size_t) s->hints_n_steps * (size_t) dim, hints, add_elem * sizeof(float));
    s->hints_n_steps = new_steps;
    s->hints_dim     = dim;
    s->hints_nonzero = 1;
    return ORE_OK;
}

void ore_session_set_hints_offset(ore_session * s, int step_offset) {
    if (s) s->hints_base_offset = step_offset;
}

int ore_session_hint_steps(const ore_session * s) { return s ? s->hints_n_steps : 0; }
