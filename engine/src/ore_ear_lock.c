// ore_ear_lock.c - Shared "OREARLK1" Voice Lock sidecar loader, validator,
// sidecar discovery, once-per-owner weight folding, and CPU per-frame encoder
// steps shared by ore_ear and ore_scribe.
//
// Plain C11, zero external dependencies; matches engine/scripts/check-symbols.sh.
#include "ore_ear_internal.h"
#include "ore_lock.h"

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

#define EARLK_HEADER_BYTES 128u
#define EARLK_ENTRY_BYTES  32u
#define EARLK_ALIGN        64u
#define EARLK_MAX_RANK     1024u
#define EARLK_MAX_HIDDEN   4096u

ORE_INLINE uint32_t earlk_rd32(const uint8_t * p) {
    uint32_t v;
    memcpy(&v, p, 4);
    return v;
}

ORE_INLINE uint64_t earlk_rd64(const uint8_t * p) {
    uint64_t v;
    memcpy(&v, p, 8);
    return v;
}

ORE_INLINE uint64_t earlk_align64(uint64_t n) {
    return (n + (EARLK_ALIGN - 1u)) & ~(uint64_t) (EARLK_ALIGN - 1u);
}

ORE_INLINE size_t earlk_align16f(size_t n) { return (n + 15u) & ~(size_t) 15u; }

// Standard IEEE 802.3 CRC32 (16-entry nibble table, 64 bytes of rodata).
static uint32_t earlk_crc32_update(uint32_t crc, const uint8_t * data, size_t len) {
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

static uint32_t earlk_crc32(const uint8_t * data, size_t len) {
    return earlk_crc32_update(0xffffffffu, data, len) ^ 0xffffffffu;
}

// Matrix byte sizes for owner-only and per-frame weights (cols must be a multiple of 32).
static uint64_t earlk_mat_bytes(uint32_t fmt, uint32_t rows, uint32_t cols) {
    const uint64_t n = (uint64_t) rows * (uint64_t) cols;
    switch (fmt) {
        case ORE_EAR_LOCK_F32:   return n * 4u;
        case ORE_EAR_LOCK_F16:   return n * 2u;
        case ORE_EAR_LOCK_Q8_0:  return (n / ORE_Q80_BLOCK) * (uint64_t) ORE_Q80_BYTES;
        case ORE_EAR_LOCK_Q4_Q8: return (n / ORE_EAR_LOCK_Q40_BLOCK) * (uint64_t) ORE_EAR_LOCK_Q40_BYTES;
        default:                 return 0u;
    }
}

static uint32_t earlk_owner_fmt(uint32_t dtype) {
    return dtype;  // F32 -> F32, F16 -> F16, Q8_0 -> Q8_0, Q4_Q8 -> Q4_0
}

static uint32_t earlk_frame_fmt(uint32_t dtype) {
    return dtype == ORE_EAR_LOCK_Q4_Q8 ? ORE_EAR_LOCK_Q8_0 : dtype;
}

static uint32_t earlk_frame_tensor_type(uint32_t dtype) {
    switch (dtype) {
        case ORE_EAR_LOCK_F32: return ORE_T_F32;
        case ORE_EAR_LOCK_F16: return ORE_T_F16;
        default:               return ORE_T_Q8_0;
    }
}

static uint64_t earlk_fddt_mat_bytes(int fddt_is_f16, uint32_t rows, uint32_t cols) {
    return (uint64_t) rows * (uint64_t) cols * (fddt_is_f16 ? 2u : 4u);
}

// Returns 1 if mapped, 0 if absent/unopenable, -1 if present and broken.
static int earlk_map_file(struct ore_ear_lock * lk, const char * path, const char ** error) {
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
        if (error) *error = "cannot open orearlk file";
        return 0;
    }
    lk->win_file = (void *) fh;
    LARGE_INTEGER sz;
    if (!GetFileSizeEx(fh, &sz) || sz.QuadPart <= 0) {
        if (error) *error = "empty or unreadable orearlk file";
        return -1;
    }
    HANDLE mh = CreateFileMappingW(fh, NULL, PAGE_READONLY, 0, 0, NULL);
    if (!mh) {
        if (error) *error = "cannot map orearlk file";
        return -1;
    }
    lk->win_mapping = (void *) mh;
    lk->base        = (const uint8_t *) MapViewOfFile(mh, FILE_MAP_READ, 0, 0, 0);
    if (!lk->base) {
        if (error) *error = "cannot map orearlk file";
        return -1;
    }
    lk->size    = (size_t) sz.QuadPart;
    lk->is_mmap = 1;
    return 1;
#else
    int fd = open(path, O_RDONLY);
    if (fd < 0) {
        if (error) *error = "cannot open orearlk file";
        return 0;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0) {
        close(fd);
        if (error) *error = "empty or non-regular orearlk file";
        return -1;
    }
    // Shared: Metal copies every page of a private mapping. See map_file in ore_gguf.c.
    void * p = mmap(NULL, (size_t) st.st_size, PROT_READ, MAP_SHARED, fd, 0);
    close(fd);
    if (p == MAP_FAILED) {
        if (error) *error = "cannot map orearlk file";
        return -1;
    }
    lk->base    = (const uint8_t *) p;
    lk->size    = (size_t) st.st_size;
    lk->is_mmap = 1;
    return 1;
#endif
}

typedef struct {
    const uint8_t * data;
    uint64_t        limit;
    uint64_t        pos;
    int             bad;
} earlk_cur;

static const uint8_t * earlk_take(earlk_cur * c, uint64_t bytes) {
    const uint64_t aligned = earlk_align64(bytes);
    if (c->bad || bytes == 0u || aligned > c->limit - c->pos) {
        c->bad = 1;
        return NULL;
    }
    const uint8_t * p = c->data + c->pos;
    c->pos += aligned;
    return p;
}

static ore_tensor earlk_make_tensor(const uint8_t * data, uint32_t type, uint32_t n_in, uint32_t n_out, uint64_t bytes) {
    ore_tensor t;
    memset(&t, 0, sizeof(t));
    t.type    = type;
    t.n_dims  = 2;
    t.dims[0] = n_in;
    t.dims[1] = n_out;
    t.dims[2] = 1;
    t.dims[3] = 1;
    t.data    = data;
    t.bytes   = (size_t) bytes;
    return t;
}

static int earlk_check_floats(const float * p, size_t n) {
    for (size_t i = 0; i < n; ++i) {
        if (!isfinite(p[i])) return 0;
    }
    return 1;
}

static int earlk_parse_and_validate(struct ore_ear_lock * lk, const char ** error) {
    const uint8_t * b = lk->base;
    const size_t    n = lk->size;
    if (!b || n < EARLK_HEADER_BYTES) {
        if (error) *error = "orearlk file too small";
        return 0;
    }
    if (memcmp(b, "OREARLK1", 8) != 0) {
        if (error) *error = "invalid orearlk magic";
        return 0;
    }
    const uint32_t version          = earlk_rd32(b + 8);
    const uint32_t flags            = earlk_rd32(b + 12);
    const uint32_t dtype            = earlk_rd32(b + 16);
    const uint32_t n_layers         = earlk_rd32(b + 20);
    const uint32_t model_width      = earlk_rd32(b + 24);
    const uint32_t owner_dim        = earlk_rd32(b + 28);
    const uint32_t fddt_dim         = earlk_rd32(b + 32);
    const uint32_t film_rank        = earlk_rd32(b + 36);
    const uint32_t adapter_rank     = earlk_rd32(b + 40);
    const uint32_t owner_proj_dim   = earlk_rd32(b + 44);
    const uint32_t late_hidden      = earlk_rd32(b + 48);
    const uint32_t late_fddt_stride = earlk_rd32(b + 52);
    const uint32_t data_crc32       = earlk_rd32(b + 56);
    const uint32_t header_crc32     = earlk_rd32(b + 60);
    const uint64_t late_owner_off   = earlk_rd64(b + 96);
    const uint64_t late_frame_off   = earlk_rd64(b + 104);
    const uint64_t owner_reg_bytes  = earlk_rd64(b + 112);
    const uint64_t frame_reg_bytes  = earlk_rd64(b + 120);

    if (version != 1u) {
        if (error) *error = "unsupported orearlk version";
        return 0;
    }
    if ((flags & ~ORE_EAR_LOCK_FLAG_CRC32) != 0u) {
        if (error) *error = "unsupported orearlk flags";
        return 0;
    }
    if (!(flags & ORE_EAR_LOCK_FLAG_CRC32) && (data_crc32 != 0u || header_crc32 != 0u)) {
        if (error) *error = "unexpected orearlk checksum field";
        return 0;
    }
    if (dtype > ORE_EAR_LOCK_Q4_Q8) {
        if (error) *error = "unsupported orearlk dtype";
        return 0;
    }
    if (n_layers == 0u || n_layers > EAR_MAX_LAYERS) {
        if (error) *error = "invalid orearlk n_layers";
        return 0;
    }
    if (model_width < 32u || model_width > EAR_MAX_WIDTH || (model_width % 32u) != 0u) {
        if (error) *error = "invalid orearlk model_width";
        return 0;
    }
    if (owner_dim != ORE_SPEAKER_DIM || fddt_dim != ORE_SPEAKER_FDDT_DIM) {
        if (error) *error = "invalid orearlk speaker dimensions";
        return 0;
    }
    if (film_rank == 0u || film_rank > EARLK_MAX_RANK || (film_rank % 32u) != 0u ||
        adapter_rank == 0u || adapter_rank > EARLK_MAX_RANK || (adapter_rank % 32u) != 0u ||
        owner_proj_dim == 0u || owner_proj_dim > EARLK_MAX_RANK || (owner_proj_dim % 32u) != 0u ||
        late_hidden == 0u || late_hidden > EARLK_MAX_HIDDEN || (late_hidden % 32u) != 0u) {
        if (error) *error = "invalid orearlk rank or hidden dimension";
        return 0;
    }
    if (late_fddt_stride != 1u && late_fddt_stride != 2u) {
        if (error) *error = "invalid orearlk late_fddt_stride";
        return 0;
    }
    if ((owner_reg_bytes & (EARLK_ALIGN - 1u)) != 0u || (frame_reg_bytes & (EARLK_ALIGN - 1u)) != 0u) {
        if (error) *error = "unaligned orearlk region size";
        return 0;
    }

    const uint64_t dir_end    = (uint64_t) EARLK_HEADER_BYTES + (uint64_t) n_layers * EARLK_ENTRY_BYTES;
    const uint64_t data_start = earlk_align64(dir_end);
    if ((uint64_t) n < data_start) {
        if (error) *error = "truncated orearlk directory";
        return 0;
    }
    for (uint64_t i = dir_end; i < data_start; ++i) {
        if (b[i] != 0u) {
            if (error) *error = "corrupt orearlk directory padding";
            return 0;
        }
    }
    if (owner_reg_bytes > UINT64_MAX - data_start || frame_reg_bytes > UINT64_MAX - (data_start + owner_reg_bytes)) {
        if (error) *error = "orearlk size overflow";
        return 0;
    }
    const uint64_t expected_size = data_start + owner_reg_bytes + frame_reg_bytes;
    if ((uint64_t) n != expected_size) {
        if (error) *error = "orearlk byte size mismatch";
        return 0;
    }

    if (flags & ORE_EAR_LOCK_FLAG_CRC32) {
        uint32_t hcrc = earlk_crc32_update(0xffffffffu, b, 60u);
        hcrc          = earlk_crc32_update(hcrc, b + 64u, (size_t) data_start - 64u) ^ 0xffffffffu;
        if (hcrc != header_crc32) {
            if (error) *error = "orearlk header checksum mismatch";
            return 0;
        }
        const uint32_t dcrc = earlk_crc32(b + (size_t) data_start, n - (size_t) data_start);
        if (dcrc != data_crc32) {
            if (error) *error = "orearlk data checksum mismatch";
            return 0;
        }
    }

    const uint32_t own_fmt     = earlk_owner_fmt(dtype);
    const uint32_t frm_fmt     = earlk_frame_fmt(dtype);
    const uint32_t frm_ttype   = earlk_frame_tensor_type(dtype);
    const int      fddt_is_f16 = (dtype != ORE_EAR_LOCK_F32);

    uint64_t dir_owner_off[EAR_MAX_LAYERS];
    uint64_t dir_frame_off[EAR_MAX_LAYERS];
    for (uint32_t k = 0; k < n_layers; ++k) {
        const uint8_t * ent = b + EARLK_HEADER_BYTES + (size_t) k * EARLK_ENTRY_BYTES;
        const uint32_t  idx = earlk_rd32(ent + 0);
        const uint32_t  w   = earlk_rd32(ent + 4);
        const uint32_t  st  = earlk_rd32(ent + 8);
        const uint32_t  res = earlk_rd32(ent + 12);
        dir_owner_off[k]    = earlk_rd64(ent + 16);
        dir_frame_off[k]    = earlk_rd64(ent + 24);
        if (idx != k || res != 0u) {
            if (error) *error = "invalid orearlk directory entry";
            return 0;
        }
        if (w < 32u || w > EAR_MAX_WIDTH || (w % 32u) != 0u || (st != 1u && st != 2u)) {
            if (error) *error = "invalid orearlk layer shape";
            return 0;
        }
        lk->layers[k].width       = (int) w;
        lk->layers[k].fddt_stride = (int) st;
    }

    // Parse Owner Region [0 .. owner_reg_bytes).
    earlk_cur oc = { b + (size_t) data_start, owner_reg_bytes, 0u, 0 };
    for (uint32_t k = 0; k < n_layers; ++k) {
        if (oc.pos != dir_owner_off[k]) {
            if (error) *error = "invalid orearlk layer owner offset";
            return 0;
        }
        ear_lock_layer * l = &lk->layers[k];
        const uint32_t   d = (uint32_t) l->width;
        l->spk_film_w1     = earlk_take(&oc, earlk_mat_bytes(own_fmt, film_rank, owner_dim));
        l->spk_film_b1     = (const float *) earlk_take(&oc, (uint64_t) film_rank * 4u);
        l->spk_film_w2     = earlk_take(&oc, earlk_mat_bytes(own_fmt, 2u * d, film_rank));
        l->spk_film_b2     = (const float *) earlk_take(&oc, (uint64_t) (2u * d) * 4u);
        l->adapter_film_w  = earlk_take(&oc, earlk_mat_bytes(own_fmt, 2u * adapter_rank, owner_dim));
        l->adapter_film_b  = (const float *) earlk_take(&oc, (uint64_t) (2u * adapter_rank) * 4u);
        if (oc.bad) {
            if (error) *error = "truncated orearlk owner region";
            return 0;
        }
        if (!earlk_check_floats(l->spk_film_b1, film_rank) || !earlk_check_floats(l->spk_film_b2, 2u * d) ||
            !earlk_check_floats(l->adapter_film_b, 2u * adapter_rank)) {
            if (error) *error = "non-finite orearlk bias";
            return 0;
        }
    }
    if (oc.pos != late_owner_off) {
        if (error) *error = "invalid orearlk late owner offset";
        return 0;
    }
    lk->late.spk_film_w1  = earlk_take(&oc, earlk_mat_bytes(own_fmt, film_rank, owner_dim));
    lk->late.spk_film_b1  = (const float *) earlk_take(&oc, (uint64_t) film_rank * 4u);
    lk->late.spk_film_w2  = earlk_take(&oc, earlk_mat_bytes(own_fmt, 2u * model_width, film_rank));
    lk->late.spk_film_b2  = (const float *) earlk_take(&oc, (uint64_t) (2u * model_width) * 4u);
    lk->late.owner_proj_w = earlk_take(&oc, earlk_mat_bytes(own_fmt, owner_proj_dim, owner_dim));
    lk->late.owner_proj_b = (const float *) earlk_take(&oc, (uint64_t) owner_proj_dim * 4u);
    lk->late.mlp_in_wo    = earlk_take(&oc, earlk_mat_bytes(own_fmt, late_hidden, owner_proj_dim));
    if (oc.bad || oc.pos != owner_reg_bytes) {
        if (error) *error = "orearlk owner region size mismatch";
        return 0;
    }
    if (!earlk_check_floats(lk->late.spk_film_b1, film_rank) ||
        !earlk_check_floats(lk->late.spk_film_b2, 2u * model_width) ||
        !earlk_check_floats(lk->late.owner_proj_b, owner_proj_dim)) {
        if (error) *error = "non-finite orearlk late bias";
        return 0;
    }

    // Parse Per-Frame Region [owner_reg_bytes .. owner_reg_bytes + frame_reg_bytes).
    earlk_cur fc = { b + (size_t) data_start, owner_reg_bytes + frame_reg_bytes, owner_reg_bytes, 0 };
    for (uint32_t k = 0; k < n_layers; ++k) {
        if (fc.pos != dir_frame_off[k]) {
            if (error) *error = "invalid orearlk layer frame offset";
            return 0;
        }
        ear_lock_layer * l      = &lk->layers[k];
        const uint32_t   d      = (uint32_t) l->width;
        const uint64_t   down_b = earlk_mat_bytes(frm_fmt, adapter_rank, d);
        const uint64_t   up_b   = earlk_mat_bytes(frm_fmt, d, adapter_rank);
        l->adapter_norm_w       = (const float *) earlk_take(&fc, (uint64_t) d * 4u);
        l->adapter_norm_b       = (const float *) earlk_take(&fc, (uint64_t) d * 4u);
        const uint8_t * dw      = earlk_take(&fc, down_b);
        l->adapter_down_b       = (const float *) earlk_take(&fc, (uint64_t) adapter_rank * 4u);
        l->adapter_fddt_w       = earlk_take(&fc, earlk_fddt_mat_bytes(fddt_is_f16, 2u * adapter_rank, fddt_dim));
        l->adapter_fddt_b       = (const float *) earlk_take(&fc, (uint64_t) (2u * adapter_rank) * 4u);
        const uint8_t * uw      = earlk_take(&fc, up_b);
        l->adapter_up_b         = (const float *) earlk_take(&fc, (uint64_t) d * 4u);
        l->spk_fddt_w           = earlk_take(&fc, earlk_fddt_mat_bytes(fddt_is_f16, 2u * d, fddt_dim));
        l->spk_fddt_b           = (const float *) earlk_take(&fc, (uint64_t) (2u * d) * 4u);
        if (fc.bad) {
            if (error) *error = "truncated orearlk frame region";
            return 0;
        }
        l->adapter_down_w = earlk_make_tensor(dw, frm_ttype, d, adapter_rank, down_b);
        l->adapter_up_w   = earlk_make_tensor(uw, frm_ttype, adapter_rank, d, up_b);
        if (!earlk_check_floats(l->adapter_norm_w, d) || !earlk_check_floats(l->adapter_norm_b, d) ||
            !earlk_check_floats(l->adapter_down_b, adapter_rank) ||
            !earlk_check_floats(l->adapter_fddt_b, 2u * adapter_rank) || !earlk_check_floats(l->adapter_up_b, d) ||
            !earlk_check_floats(l->spk_fddt_b, 2u * d)) {
            if (error) *error = "non-finite orearlk frame vector";
            return 0;
        }
    }
    if (fc.pos != late_frame_off) {
        if (error) *error = "invalid orearlk late frame offset";
        return 0;
    }
    const uint64_t wy_b = earlk_mat_bytes(frm_fmt, late_hidden, model_width);
    const uint64_t mo_b = earlk_mat_bytes(frm_fmt, model_width, late_hidden);
    lk->late.in_norm_w  = (const float *) earlk_take(&fc, (uint64_t) model_width * 4u);
    lk->late.in_norm_b  = (const float *) earlk_take(&fc, (uint64_t) model_width * 4u);
    const uint8_t * wy  = earlk_take(&fc, wy_b);
    lk->late.mlp_in_wf  = earlk_take(&fc, earlk_fddt_mat_bytes(fddt_is_f16, late_hidden, fddt_dim));
    lk->late.mlp_in_b   = (const float *) earlk_take(&fc, (uint64_t) late_hidden * 4u);
    const uint8_t * mo  = earlk_take(&fc, mo_b);
    lk->late.mlp_out_b  = (const float *) earlk_take(&fc, (uint64_t) model_width * 4u);
    lk->late.spk_fddt_w = earlk_take(&fc, earlk_fddt_mat_bytes(fddt_is_f16, 2u * model_width, fddt_dim));
    lk->late.spk_fddt_b = (const float *) earlk_take(&fc, (uint64_t) (2u * model_width) * 4u);
    if (fc.bad || fc.pos != owner_reg_bytes + frame_reg_bytes) {
        if (error) *error = "orearlk frame region size mismatch";
        return 0;
    }
    lk->late.mlp_in_wy = earlk_make_tensor(wy, frm_ttype, model_width, late_hidden, wy_b);
    lk->late.mlp_out_w = earlk_make_tensor(mo, frm_ttype, late_hidden, model_width, mo_b);
    if (!earlk_check_floats(lk->late.in_norm_w, model_width) ||
        !earlk_check_floats(lk->late.in_norm_b, model_width) || !earlk_check_floats(lk->late.mlp_in_b, late_hidden) ||
        !earlk_check_floats(lk->late.mlp_out_b, model_width) ||
        !earlk_check_floats(lk->late.spk_fddt_b, 2u * model_width)) {
        if (error) *error = "non-finite orearlk late vector";
        return 0;
    }

    lk->flags              = flags;
    lk->dtype              = dtype;
    lk->n_layers           = (int) n_layers;
    lk->model_width        = (int) model_width;
    lk->owner_dim          = (int) owner_dim;
    lk->fddt_dim           = (int) fddt_dim;
    lk->film_rank          = (int) film_rank;
    lk->adapter_rank       = (int) adapter_rank;
    lk->owner_proj_dim     = (int) owner_proj_dim;
    lk->late_hidden        = (int) late_hidden;
    lk->late_fddt_stride   = (int) late_fddt_stride;
    lk->frame_tensor_type  = frm_ttype;
    lk->fddt_is_f16        = fddt_is_f16;
    lk->data_start         = (size_t) data_start;
    lk->owner_region_bytes = (size_t) owner_reg_bytes;
    lk->frame_region_bytes = (size_t) frame_reg_bytes;
    memcpy(lk->model_table_sha256, b + 64u, 32u);

    // Precompute 64-byte-aligned float offsets for the folded owner buffer.
    size_t foff = 0u;
    for (uint32_t k = 0; k < n_layers; ++k) {
        const size_t d      = (size_t) lk->layers[k].width;
        lk->folded_g_off[k] = foff;
        foff += earlk_align16f(d);
        lk->folded_b_off[k] = foff;
        foff += earlk_align16f(d);
        lk->folded_q_off[k] = foff;
        foff += earlk_align16f((size_t) (2u * adapter_rank));
    }
    lk->folded_late_g_off   = foff;
    foff += earlk_align16f((size_t) model_width);
    lk->folded_late_b_off   = foff;
    foff += earlk_align16f((size_t) model_width);
    lk->folded_late_mlp_off = foff;
    foff += earlk_align16f((size_t) late_hidden);
    lk->folded_total_floats = foff;
    return 1;
}

void ore_lock_retain(ore_lock * lk) {
    if (lk) (void) ore_atomic_inc_i32(&lk->refs);
}

void ore_lock_close(ore_lock * lk) {
    if (!lk) return;
    if (ore_atomic_dec_i32(&lk->refs) > 0) return;
    if (lk->is_mmap) {
#if defined(_WIN32)
        if (lk->base) UnmapViewOfFile(lk->base);
        if (lk->win_mapping) CloseHandle((HANDLE) lk->win_mapping);
        if (lk->win_file) CloseHandle((HANDLE) lk->win_file);
#else
        if (lk->base) munmap((void *) lk->base, lk->size);
#endif
    } else {
        ore_free((void *) lk->base);
    }
    free(lk);
}

void ore_ear_lock_close(struct ore_ear_lock * lk) { ore_lock_close(lk); }

void ore_lock_read_ahead(const ore_lock * lk) {
    if (!lk || !lk->is_mmap || !lk->base) return;
    const volatile uint8_t * p = lk->base;
    for (size_t at = 0; at < lk->size; at += 4096) (void) p[at];
}

static int earlk_check_spec(const ore_lock * lk, const ore_lock_model_spec * spec, const char ** error) {
    if (!lk || !spec || !spec->g || !spec->layer_widths || !spec->layer_strides) {
        if (error) *error = "invalid model or lock";
        return 0;
    }
    if (lk->n_layers != spec->n_layers) {
        if (error) *error = "orearlk layer count does not match model";
        return 0;
    }
    if (lk->model_width != spec->model_width) {
        if (error) *error = "orearlk width does not match model";
        return 0;
    }
    if (spec->late_fddt_stride > 0 && lk->late_fddt_stride != spec->late_fddt_stride) {
        if (error) *error = "orearlk late stride does not match model";
        return 0;
    }
    for (int i = 0; i < spec->n_layers; ++i) {
        if (lk->layers[i].width != spec->layer_widths[i]) {
            if (error) *error = "orearlk layer width does not match model";
            return 0;
        }
        if (lk->layers[i].fddt_stride != spec->layer_strides[i]) {
            if (error) *error = "orearlk layer stride does not match model";
            return 0;
        }
    }
    size_t          tlen = 0;
    const uint8_t * tbuf = ore_gguf_tensor_table(spec->g, &tlen);
    if (!tbuf || tlen == 0u) {
        if (error) *error = "missing model tensor table";
        return 0;
    }
    uint8_t digest[32];
    ore_speaker_sha256(tbuf, tlen, digest);
    if (memcmp(digest, lk->model_table_sha256, 32u) != 0) {
        if (error) *error = "orearlk does not belong to this model";
        return 0;
    }
    return 1;
}

static void earlk_fill_ear_spec(const ore_ear_model * m, ore_lock_model_spec * spec, int widths[ORE_LOCK_MAX_LAYERS],
                                int strides[ORE_LOCK_MAX_LAYERS]) {
    memset(spec, 0, sizeof(*spec));
    if (!m) return;
    for (int s = 0; s < m->n_stacks; ++s) {
        const ear_stack * st              = &m->stacks[s];
        const int         expected_stride = st->pair == 2 ? 1 : 2;
        for (int i = 0; i < st->n_layers; ++i) {
            const int idx = st->first + i;
            if (idx >= 0 && idx < ORE_LOCK_MAX_LAYERS) {
                widths[idx]  = st->width;
                strides[idx] = expected_stride;
            }
        }
    }
    spec->g                = m->g;
    spec->n_layers         = m->n_layers;
    spec->model_width      = m->width;
    spec->late_fddt_stride = 0;
    spec->layer_widths     = widths;
    spec->layer_strides    = strides;
}

static ore_lock * earlk_open_file_raw(const char * path, const char ** error, int * absent) {
    if (absent) *absent = 0;
    if (!path || !*path) {
        if (error) *error = "no orearlk path";
        return NULL;
    }
    ore_lock * lk = (ore_lock *) calloc(1, sizeof(*lk));
    if (!lk) {
        if (error) *error = "out of memory";
        return NULL;
    }
    ore_atomic_store_i32(&lk->refs, 1);
    lk->is_mmap  = 1;
    const int mr = earlk_map_file(lk, path, error);
    if (mr != 1) {
        if (mr == 0 && absent) *absent = 1;
        ore_lock_close(lk);
        return NULL;
    }
    if (!earlk_parse_and_validate(lk, error)) {
        ore_lock_close(lk);
        return NULL;
    }
    return lk;
}

ore_lock * ore_lock_open_file(const char * path, const ore_lock_model_spec * spec, const char ** error) {
    int        absent = 0;
    ore_lock * lk     = earlk_open_file_raw(path, error, &absent);
    if (!lk) return NULL;
    if (!earlk_check_spec(lk, spec, error)) {
        ore_lock_close(lk);
        return NULL;
    }
    return lk;
}

ore_lock * ore_lock_open_memory(const void * bytes, size_t size, const ore_lock_model_spec * spec,
                                const char ** error) {
    if (!bytes || size < EARLK_HEADER_BYTES) {
        if (error) *error = "invalid orearlk buffer";
        return NULL;
    }
    ore_lock * lk = (ore_lock *) calloc(1, sizeof(*lk));
    if (!lk) {
        if (error) *error = "out of memory";
        return NULL;
    }
    ore_atomic_store_i32(&lk->refs, 1);
    uint8_t * copy = (uint8_t *) ore_alloc(size);
    if (!copy) {
        if (error) *error = "out of memory";
        free(lk);
        return NULL;
    }
    memcpy(copy, bytes, size);
    lk->base    = copy;
    lk->size    = size;
    lk->is_mmap = 0;
    if (!earlk_parse_and_validate(lk, error) || !earlk_check_spec(lk, spec, error)) {
        ore_lock_close(lk);
        return NULL;
    }
    return lk;
}

// Probes one candidate sidecar path. Returns 1 loaded, 0 absent, -1 broken/wrong model.
static int earlk_probe_one(const char * candidate, const ore_lock_model_spec * spec, ore_lock ** out,
                           const char ** error) {
    const char * side_err = NULL;
    int          absent   = 0;
    ore_lock *   lk       = earlk_open_file_raw(candidate, &side_err, &absent);
    if (!lk) {
        if (absent) return 0;
        if (error && side_err) *error = side_err;
        return -1;
    }
    if (!earlk_check_spec(lk, spec, &side_err)) {
        if (error && side_err) *error = side_err;
        ore_lock_close(lk);
        return -1;
    }
    *out = lk;
    return 1;
}

int ore_lock_probe_beside(const char * model_path, const ore_lock_model_spec * spec, ore_lock ** out,
                          const char ** error) {
    *out = NULL;
    if (!model_path || !*model_path || !spec) return 1;
    const size_t plen = strlen(model_path);
    const char * ext  = ".orearlk";
    const size_t elen = 8u;
    char *       cand = (char *) malloc(plen + elen + 1u);
    if (!cand) {
        if (error) *error = "out of memory";
        return 0;
    }
    memcpy(cand, model_path, plen);
    memcpy(cand + plen, ext, elen + 1u);
    int r = earlk_probe_one(cand, spec, out, error);
    if (r != 0) {
        free(cand);
        return r > 0 ? 1 : 0;
    }
    if (plen > 5u && memcmp(model_path + plen - 5u, ".gguf", 5u) == 0) {
        memcpy(cand, model_path, plen - 5u);
        memcpy(cand + plen - 5u, ext, elen + 1u);
        r = earlk_probe_one(cand, spec, out, error);
        free(cand);
        return r >= 0 ? 1 : 0;
    }
    free(cand);
    return 1;
}

int ore_ear_lock_probe_beside(const char * model_path, const ore_ear_model * m, struct ore_ear_lock ** out,
                              const char ** error) {
    ore_lock_model_spec spec;
    int                 widths[ORE_LOCK_MAX_LAYERS], strides[ORE_LOCK_MAX_LAYERS];
    earlk_fill_ear_spec(m, &spec, widths, strides);
    return ore_lock_probe_beside(model_path, &spec, out, error);
}

int ore_ear_model_has_lock(const ore_ear_model * m) { return (m && m->lock != NULL) ? 1 : 0; }

int ore_ear_model_lock_dtype(const ore_ear_model * m) { return (m && m->lock) ? (int) m->lock->dtype : -1; }

ore_status ore_ear_model_load_lock(ore_ear_model * m, const char * path, const char ** error) {
    if (!m) {
        if (error) *error = "invalid ear model";
        return ORE_ERR_INVALID;
    }
    if (!path) {
        ore_lock_close(m->lock);
        m->lock = NULL;
        ++m->lock_gen;
        if (error) *error = NULL;
        return ORE_OK;
    }
    ore_lock_model_spec spec;
    int                 widths[ORE_LOCK_MAX_LAYERS], strides[ORE_LOCK_MAX_LAYERS];
    earlk_fill_ear_spec(m, &spec, widths, strides);
    ore_lock * lk = ore_lock_open_file(path, &spec, error);
    if (!lk) return ORE_ERR_INVALID;
    ore_lock_close(m->lock);
    m->lock = lk;
    ++m->lock_gen;
    if (error) *error = NULL;
    return ORE_OK;
}

ore_status ore_ear_model_load_lock_memory(ore_ear_model * m, const void * bytes, size_t size, const char ** error) {
    if (!m) {
        if (error) *error = "invalid ear model";
        return ORE_ERR_INVALID;
    }
    if (!bytes && size == 0u) {
        ore_lock_close(m->lock);
        m->lock = NULL;
        ++m->lock_gen;
        if (error) *error = NULL;
        return ORE_OK;
    }
    ore_lock_model_spec spec;
    int                 widths[ORE_LOCK_MAX_LAYERS], strides[ORE_LOCK_MAX_LAYERS];
    earlk_fill_ear_spec(m, &spec, widths, strides);
    ore_lock * lk = ore_lock_open_memory(bytes, size, &spec, error);
    if (!lk) return ORE_ERR_INVALID;
    ore_lock_close(m->lock);
    m->lock = lk;
    ++m->lock_gen;
    if (error) *error = NULL;
    return ORE_OK;
}

// ---- Once-per-owner folding (runs only when owner / sidecar changes) -------------

// y = W x + bias for a single FP32 vector x (exact FP32 dot against dequantized W,
// bit-identical across every CPU kernel table and Metal).
static void earlk_gemv_owner(uint32_t fmt, const uint8_t * w, const float * bias, int rows, int cols, const float * x,
                             float * y) {
    if (fmt == ORE_EAR_LOCK_F32) {
        const float * wf = (const float *) w;
        for (int r = 0; r < rows; ++r) {
            const float * wr = wf + (size_t) r * (size_t) cols;
            double        s  = bias ? (double) bias[r] : 0.0;
            for (int c = 0; c < cols; ++c) s += (double) wr[c] * (double) x[c];
            y[r] = (float) s;
        }
    } else if (fmt == ORE_EAR_LOCK_F16) {
        const uint16_t * wh = (const uint16_t *) w;
        for (int r = 0; r < rows; ++r) {
            const uint16_t * wr = wh + (size_t) r * (size_t) cols;
            double           s  = bias ? (double) bias[r] : 0.0;
            for (int c = 0; c < cols; ++c) s += (double) ore_f16_to_f32(wr[c]) * (double) x[c];
            y[r] = (float) s;
        }
    } else if (fmt == ORE_EAR_LOCK_Q8_0) {
        const int    nb = cols / ORE_Q80_BLOCK;
        const size_t rb = (size_t) nb * ORE_Q80_BYTES;
        for (int r = 0; r < rows; ++r) {
            const uint8_t * wr = w + (size_t) r * rb;
            double          s  = bias ? (double) bias[r] : 0.0;
            for (int b = 0; b < nb; ++b) {
                const uint8_t * blk = wr + (size_t) b * ORE_Q80_BYTES;
                const double    d   = (double) ore_f16_to_f32(ore_rd16(blk));
                const int8_t *  q   = (const int8_t *) (blk + 2);
                const float *   xb  = x + (size_t) b * ORE_Q80_BLOCK;
                double          acc = 0.0;
                for (int i = 0; i < 32; ++i) acc += (double) q[i] * (double) xb[i];
                s += d * acc;
            }
            y[r] = (float) s;
        }
    } else {
        // ORE_EAR_LOCK_Q4_Q8 -> Q4_0 owner-only blocks (2-byte f16 scale + 16 packed bytes).
        const int    nb = cols / (int) ORE_EAR_LOCK_Q40_BLOCK;
        const size_t rb = (size_t) nb * ORE_EAR_LOCK_Q40_BYTES;
        for (int r = 0; r < rows; ++r) {
            const uint8_t * wr = w + (size_t) r * rb;
            double          s  = bias ? (double) bias[r] : 0.0;
            for (int b = 0; b < nb; ++b) {
                const uint8_t * blk = wr + (size_t) b * ORE_EAR_LOCK_Q40_BYTES;
                const double    d   = (double) ore_f16_to_f32(ore_rd16(blk));
                const uint8_t * qs  = blk + 2;
                const float *   xb  = x + (size_t) b * 32u;
                double          acc = 0.0;
                for (int i = 0; i < 16; ++i) {
                    const int lo = (int) (qs[i] & 0x0fu) - 8;
                    const int hi = (int) (qs[i] >> 4) - 8;
                    acc += (double) lo * (double) xb[i] + (double) hi * (double) xb[i + 16];
                }
                s += d * acc;
            }
            y[r] = (float) s;
        }
    }
}

typedef struct {
    const struct ore_ear_lock * lk;
    const float *               emb;
    float *                     out;
    int                         has_fddt;
} earlk_fold_ctx;

static void job_earlk_fold(void * v, int begin, int end, int th) {
    const earlk_fold_ctx *      c   = (const earlk_fold_ctx *) v;
    const struct ore_ear_lock * lk  = c->lk;
    const uint32_t              fmt = earlk_owner_fmt(lk->dtype);
    (void) th;
    float h[EARLK_MAX_RANK];
    float a[2 * EAR_MAX_WIDTH];
    for (int idx = begin; idx < end; ++idx) {
        if (idx < lk->n_layers) {
            const ear_lock_layer * l = &lk->layers[idx];
            const int              d = l->width;
            earlk_gemv_owner(fmt, l->spk_film_w1, l->spk_film_b1, lk->film_rank, lk->owner_dim, c->emb, h);
            for (int i = 0; i < lk->film_rank; ++i) h[i] = h[i] / (1.0f + expf(-h[i]));
            earlk_gemv_owner(fmt, l->spk_film_w2, l->spk_film_b2, 2 * d, lk->film_rank, h, a);
            float * g_out = c->out + lk->folded_g_off[idx];
            float * b_out = c->out + lk->folded_b_off[idx];
            float * q_out = c->out + lk->folded_q_off[idx];
            for (int i = 0; i < d; ++i) {
                g_out[i] = 1.0f + tanhf(a[i]);
                b_out[i] = a[d + i] + l->adapter_up_b[i] + (c->has_fddt ? l->spk_fddt_b[d + i] : 0.0f);
            }
            earlk_gemv_owner(fmt, l->adapter_film_w, l->adapter_film_b, 2 * lk->adapter_rank, lk->owner_dim, c->emb,
                             q_out);
            if (c->has_fddt) {
                for (int i = 0; i < 2 * lk->adapter_rank; ++i) q_out[i] += l->adapter_fddt_b[i];
            }
        } else {
            const ear_lock_late * lt = &lk->late;
            const int             W  = lk->model_width;
            earlk_gemv_owner(fmt, lt->spk_film_w1, lt->spk_film_b1, lk->film_rank, lk->owner_dim, c->emb, h);
            for (int i = 0; i < lk->film_rank; ++i) h[i] = h[i] / (1.0f + expf(-h[i]));
            earlk_gemv_owner(fmt, lt->spk_film_w2, lt->spk_film_b2, 2 * W, lk->film_rank, h, a);
            float * g_out = c->out + lk->folded_late_g_off;
            float * b_out = c->out + lk->folded_late_b_off;
            float * m_out = c->out + lk->folded_late_mlp_off;
            for (int i = 0; i < W; ++i) {
                g_out[i] = 1.0f + tanhf(a[i]);
                b_out[i] = a[W + i] + lt->mlp_out_b[i] + (c->has_fddt ? lt->spk_fddt_b[W + i] : 0.0f);
            }
            earlk_gemv_owner(fmt, lt->owner_proj_w, lt->owner_proj_b, lk->owner_proj_dim, lk->owner_dim, c->emb, h);
            earlk_gemv_owner(fmt, lt->mlp_in_wo, lt->mlp_in_b, lk->late_hidden, lk->owner_proj_dim, h, m_out);
        }
    }
}

ore_status ore_lock_set_cond(ore_lock_state * st, const float * emb256, const float * fddt_4xT, int T,
                             int off_when_T0, int clamp_voiced) {
    if (!st) return ORE_ERR_INVALID;
    if (emb256 == NULL) {
        st->has_owner = 0;
        st->fddt_T    = 0;
        memset(st->owner_emb, 0, sizeof(st->owner_emb));
        ore_free(st->fddt.p);
        memset(&st->fddt, 0, sizeof(st->fddt));
        // Keep st->folded cached across clear so repeated takes for the same
        // owner skip CPU dequant+fold and GPU upload; ore_lock_trim() frees it.
        return ORE_OK;
    }
    if (T < 0 || T > (1 << 20) || (T > 0 && !fddt_4xT)) return ORE_ERR_INVALID;
    double norm2 = 0.0;
    for (int i = 0; i < ORE_SPEAKER_DIM; ++i) {
        if (!isfinite(emb256[i])) return ORE_ERR_INVALID;
        norm2 += (double) emb256[i] * (double) emb256[i];
    }
    if (!isfinite(norm2)) return ORE_ERR_INVALID;
    if (norm2 <= 1e-12 || (off_when_T0 && T == 0)) {
        st->has_owner = 0;
        st->fddt_T    = 0;
        memset(st->owner_emb, 0, sizeof(st->owner_emb));
        ore_free(st->fddt.p);
        memset(&st->fddt, 0, sizeof(st->fddt));
        return ORE_OK;
    }
    const size_t n_fddt = (size_t) T * (size_t) ORE_SPEAKER_FDDT_DIM;
    for (size_t i = 0; i < n_fddt; ++i) {
        if (!isfinite(fddt_4xT[i])) return ORE_ERR_INVALID;
    }
    if (n_fddt > 0) {
        float * dst = ore_buf_need(&st->fddt, n_fddt);
        if (!dst) return ORE_ERR_MEMORY;
        memcpy(dst, fddt_4xT, n_fddt * sizeof(float));
        if (clamp_voiced) {
            for (int t = 0; t < T; ++t) {
                float * v = &dst[(size_t) t * (size_t) ORE_SPEAKER_FDDT_DIM + 3u];
                if (*v > 1.0f) *v = 1.0f;
            }
        }
    }
    const float inv = (float) (1.0 / sqrt(norm2));
    for (int i = 0; i < ORE_SPEAKER_DIM; ++i) st->owner_emb[i] = emb256[i] * inv;
    st->fddt_T    = T;
    st->has_owner = 1;
    return ORE_OK;
}

void ore_lock_trim(ore_lock_state * st) {
    if (!st) return;
    ore_free(st->folded.p);
    memset(&st->folded, 0, sizeof(st->folded));
    st->folded_valid = 0;
}

void ore_lock_free(ore_lock_state * st) {
    if (!st) return;
    ore_lock_trim(st);
    ore_free(st->fddt.p);
    memset(&st->fddt, 0, sizeof(st->fddt));
    st->fddt_T    = 0;
    st->has_owner = 0;
}

int ore_lock_ensure_folded(const ore_lock * lk, uint64_t lock_gen, ore_lock_state * st, ore_pool * pool) {
    if (!lk || !st || !st->has_owner) return 1;
    const int has_fddt = st->fddt_T > 0;
    if (st->folded_valid && st->folded_gen == lock_gen && st->folded_has_fddt == has_fddt && st->folded.p != NULL &&
        memcmp(st->folded_emb, st->owner_emb, sizeof(st->owner_emb)) == 0) {
        return 1;
    }
    float * out = ore_buf_need(&st->folded, lk->folded_total_floats);
    if (!out) return 0;
    earlk_fold_ctx ctx = { lk, st->owner_emb, out, has_fddt };
    ore_parallel_for(pool, lk->n_layers + 1, 1, job_earlk_fold, &ctx);
    st->folded_valid    = 1;
    st->folded_gen      = lock_gen;
    st->folded_has_fddt = has_fddt;
    memcpy(st->folded_emb, st->owner_emb, sizeof(st->owner_emb));
    ++st->folded_rev;
    return 1;
}

int ore_ear_lock_ensure_folded(ore_ear * e) {
    if (!e) return 0;
    if (!ore_lock_ensure_folded(e->m->lock, e->m->lock_gen, &e->lock, e->pool)) {
        e->oom = 1;
        return 0;
    }
    return 1;
}

// ---- Shared CPU per-frame encoder Voice Lock steps (used by ore_ear & ore_scribe) ----

#if !ORE_DESKTOP_X86
ORE_INLINE float lock_fddt_dot4(const void * w, int is_f16, int row, const float f[4]) {
    if (is_f16) {
        const uint16_t * wr = (const uint16_t *) w + (size_t) row * 4u;
        return ore_f16_to_f32(wr[0]) * f[0] + ore_f16_to_f32(wr[1]) * f[1] + ore_f16_to_f32(wr[2]) * f[2] +
               ore_f16_to_f32(wr[3]) * f[3];
    }
    const float * wr = (const float *) w + (size_t) row * 4u;
    return wr[0] * f[0] + wr[1] * f[1] + wr[2] * f[2] + wr[3] * f[3];
}

#endif  // ORE_DESKTOP_X86
typedef struct {
    const ore_kernels * k;
    const float *       x;
    float *             y;
    const float *       nw, * nb;
    int                 d;
} lock_ln_job;

static void job_lock_ln(void * v, int begin, int end, int th) {
    const lock_ln_job * j = (const lock_ln_job *) v;
    const ore_kernels * k = j->k;
    const int           d = j->d;
    (void) th;
    for (int t = begin; t < end; ++t) {
        k->layer_norm(j->x + (size_t) t * d, j->y + (size_t) t * d, d, j->nw, j->nb, 1e-5f);
    }
}

#if ORE_DESKTOP_X86
typedef struct {
    const ore_kernels * k;
    float *             z;
    const float *       q_owner;
    const void *        afddt_w;
    const float *       fddt;
    int                 fddt_T, stride, R, is_f16;
} lock_gate_job;

static void job_lock_gate(void * v, int begin, int end, int th) {
    const lock_gate_job * j        = (const lock_gate_job *) v;
    const ore_kernels *   k        = j->k;
    const int             R        = j->R;
    const int             has_fddt = j->fddt != NULL && j->fddt_T > 0;
    const size_t          row_b    = j->is_f16 ? 8u : 16u;
    float                 qg[EARLK_MAX_RANK];
    float                 qb[EARLK_MAX_RANK];
    (void) th;
    if (!has_fddt) {
        for (int r = 0; r < R; ++r) qg[r] = 1.0f + tanhf(j->q_owner[r]);
        for (int t = begin; t < end; ++t) {
            float * zt = j->z + (size_t) t * R;
            for (int r = 0; r < R; ++r) zt[r] = zt[r] * qg[r] + j->q_owner[R + r];
            k->silu(zt, (size_t) R);
        }
        return;
    }
    const uint8_t * wb = (const uint8_t *) j->afddt_w + (size_t) R * row_b;
    for (int t = begin; t < end; ++t) {
        float *       zt = j->z + (size_t) t * R;
        int           u  = t / j->stride;
        if (u >= j->fddt_T) u = j->fddt_T - 1;
        const float * f  = j->fddt + (size_t) u * 4u;
        k->fddt_proj4(j->afddt_w, j->is_f16, f, j->q_owner, qg, R, 1);
        k->fddt_proj4(wb, j->is_f16, f, j->q_owner + R, qb, R, 0);
        for (int r = 0; r < R; ++r) zt[r] = zt[r] * (1.0f + qg[r]) + qb[r];
        k->silu(zt, (size_t) R);
    }
}

typedef struct {
    const ore_kernels * k;
    float *             z;
    const void *        wf;
    const float *       fddt;
    int                 fddt_T, stride, H, is_f16;
} lock_late_act_job;

static void job_lock_late_act(void * v, int begin, int end, int th) {
    const lock_late_act_job * j        = (const lock_late_act_job *) v;
    const ore_kernels *       k        = j->k;
    const int                 H        = j->H;
    const int                 has_fddt = j->fddt != NULL && j->fddt_T > 0;
    float                     tmp[EARLK_MAX_HIDDEN];
    (void) th;
    for (int t = begin; t < end; ++t) {
        float * zt = j->z + (size_t) t * H;
        if (has_fddt) {
            int u = t / j->stride;
            if (u >= j->fddt_T) u = j->fddt_T - 1;
            const float * f = j->fddt + (size_t) u * 4u;
            k->fddt_proj4(j->wf, j->is_f16, f, NULL, tmp, H, 0);
            k->add_scaled(zt, tmp, 1.0f, (size_t) H);
        }
        k->silu(zt, (size_t) H);
    }
}

typedef struct {
    const ore_kernels * k;
    float *             x;
    float *             r;  // non-NULL for layer entry when a separate residual copy is kept, else NULL
    const float *       delta;
    const float *       g_owner;
    const float *       b_const;
    const void *        fddt_w;
    const float *       fddt_b;
    const float *       fddt;
    int                 fddt_T, stride, d, is_f16;
} lock_apply_job;

static void job_lock_apply(void * v, int begin, int end, int th) {
    const lock_apply_job * j        = (const lock_apply_job *) v;
    const ore_kernels *    k        = j->k;
    const int              d        = j->d;
    const int              has_fddt = j->fddt != NULL && j->fddt_T > 0;
    const size_t           row_b    = j->is_f16 ? 8u : 16u;
    const uint8_t *        wb       = has_fddt ? ((const uint8_t *) j->fddt_w + (size_t) d * row_b) : NULL;
    float                  tg[EAR_MAX_WIDTH];
    float                  tb[EAR_MAX_WIDTH];
    (void) th;
    for (int t = begin; t < end;) {
        if (has_fddt) {
            int u = t / j->stride;
            if (u >= j->fddt_T) u = j->fddt_T - 1;
            const float * f = j->fddt + (size_t) u * 4u;
            k->fddt_proj4(j->fddt_w, j->is_f16, f, j->fddt_b, tg, d, 1);
            k->fddt_proj4(wb, j->is_f16, f, j->b_const, tb, d, 0);
            // On 40 ms layers (stride == 2), pairs (2u, 2u + 1) share the exact same FDDT row.
            const int pair_next = (j->stride == 2 && t + 1 < end &&
                                   ((t + 1) / 2 < j->fddt_T ? (t + 1) / 2 : j->fddt_T - 1) == u);
            float *       x0    = j->x + (size_t) t * d;
            float *       r0    = j->r ? j->r + (size_t) t * d : NULL;
            const float * d0    = j->delta + (size_t) t * d;
            if (pair_next) {
                float *       x1 = x0 + d;
                float *       r1 = r0 ? r0 + d : NULL;
                const float * d1 = d0 + d;
                for (int i = 0; i < d; ++i) {
                    const float g  = j->g_owner[i] + tg[i];
                    const float b  = tb[i];
                    const float v0 = x0[i] * g + b + d0[i];
                    const float v1 = x1[i] * g + b + d1[i];
                    x0[i]          = v0;
                    x1[i]          = v1;
                    if (r0) {
                        r0[i] = v0;
                        r1[i] = v1;
                    }
                }
                t += 2;
                continue;
            }
            for (int i = 0; i < d; ++i) {
                const float g  = j->g_owner[i] + tg[i];
                const float v0 = x0[i] * g + tb[i] + d0[i];
                x0[i]          = v0;
                if (r0) r0[i] = v0;
            }
            ++t;
        } else {
            float *       x0 = j->x + (size_t) t * d;
            float *       r0 = j->r ? j->r + (size_t) t * d : NULL;
            const float * d0 = j->delta + (size_t) t * d;
            for (int i = 0; i < d; ++i) {
                const float v0 = x0[i] * j->g_owner[i] + j->b_const[i] + d0[i];
                x0[i]          = v0;
                if (r0) r0[i] = v0;
            }
            ++t;
        }
    }
}
#else  // ORE_DESKTOP_X86
typedef struct {
    const ore_kernels * k;
    float *             z;
    const float *       q_owner;
    const void *        afddt_w;
    const float *       fddt;
    int                 fddt_T, stride, R, is_f16;
} lock_gate_job;

static void job_lock_gate(void * v, int begin, int end, int th) {
    const lock_gate_job * j        = (const lock_gate_job *) v;
    const ore_kernels *   k        = j->k;
    const int             R        = j->R;
    const int             has_fddt = j->fddt != NULL && j->fddt_T > 0;
    (void) th;
    for (int t = begin; t < end; ++t) {
        float *       zt = j->z + (size_t) t * R;
        const float * f  = NULL;
        if (has_fddt) {
            int u = t / j->stride;
            if (u >= j->fddt_T) u = j->fddt_T - 1;
            f = j->fddt + (size_t) u * 4u;
        }
        for (int r = 0; r < R; ++r) {
            float qg = j->q_owner[r];
            float qb = j->q_owner[R + r];
            if (f) {
                qg += lock_fddt_dot4(j->afddt_w, j->is_f16, r, f);
                qb += lock_fddt_dot4(j->afddt_w, j->is_f16, R + r, f);
            }
            zt[r] = zt[r] * (1.0f + tanhf(qg)) + qb;
        }
        k->silu(zt, (size_t) R);
    }
}

typedef struct {
    const ore_kernels * k;
    float *             z;
    const void *        wf;
    const float *       fddt;
    int                 fddt_T, stride, H, is_f16;
} lock_late_act_job;

static void job_lock_late_act(void * v, int begin, int end, int th) {
    const lock_late_act_job * j        = (const lock_late_act_job *) v;
    const ore_kernels *       k        = j->k;
    const int                 H        = j->H;
    const int                 has_fddt = j->fddt != NULL && j->fddt_T > 0;
    (void) th;
    for (int t = begin; t < end; ++t) {
        float * zt = j->z + (size_t) t * H;
        if (has_fddt) {
            int u = t / j->stride;
            if (u >= j->fddt_T) u = j->fddt_T - 1;
            const float * f = j->fddt + (size_t) u * 4u;
            for (int r = 0; r < H; ++r) zt[r] += lock_fddt_dot4(j->wf, j->is_f16, r, f);
        }
        k->silu(zt, (size_t) H);
    }
}

typedef struct {
    float *       x;
    float *       r;  // non-NULL for layer entry when a separate residual copy is kept, else NULL
    const float * delta;
    const float * g_owner;
    const float * b_const;
    const void *  fddt_w;
    const float * fddt_b;
    const float * fddt;
    int           fddt_T, stride, d, is_f16;
} lock_apply_job;

static void job_lock_apply(void * v, int begin, int end, int th) {
    const lock_apply_job * j        = (const lock_apply_job *) v;
    const int              d        = j->d;
    const int              has_fddt = j->fddt != NULL && j->fddt_T > 0;
    (void) th;
    for (int t = begin; t < end;) {
        if (has_fddt) {
            int u = t / j->stride;
            if (u >= j->fddt_T) u = j->fddt_T - 1;
            const float * f = j->fddt + (size_t) u * 4u;
            // On 40 ms layers (stride == 2), pairs (2u, 2u + 1) share the exact same FDDT row.
            const int pair_next = (j->stride == 2 && t + 1 < end &&
                                   ((t + 1) / 2 < j->fddt_T ? (t + 1) / 2 : j->fddt_T - 1) == u);
            float *       x0    = j->x + (size_t) t * d;
            float *       r0    = j->r ? j->r + (size_t) t * d : NULL;
            const float * d0    = j->delta + (size_t) t * d;
            if (pair_next) {
                float *       x1 = x0 + d;
                float *       r1 = r0 ? r0 + d : NULL;
                const float * d1 = d0 + d;
                for (int i = 0; i < d; ++i) {
                    const float g  = j->g_owner[i] + tanhf(lock_fddt_dot4(j->fddt_w, j->is_f16, i, f) + j->fddt_b[i]);
                    const float b  = j->b_const[i] + lock_fddt_dot4(j->fddt_w, j->is_f16, d + i, f);
                    const float v0 = x0[i] * g + b + d0[i];
                    const float v1 = x1[i] * g + b + d1[i];
                    x0[i]          = v0;
                    x1[i]          = v1;
                    if (r0) {
                        r0[i] = v0;
                        r1[i] = v1;
                    }
                }
                t += 2;
                continue;
            }
            for (int i = 0; i < d; ++i) {
                const float g  = j->g_owner[i] + tanhf(lock_fddt_dot4(j->fddt_w, j->is_f16, i, f) + j->fddt_b[i]);
                const float b  = j->b_const[i] + lock_fddt_dot4(j->fddt_w, j->is_f16, d + i, f);
                const float v0 = x0[i] * g + b + d0[i];
                x0[i]          = v0;
                if (r0) r0[i] = v0;
            }
            ++t;
        } else {
            float *       x0 = j->x + (size_t) t * d;
            float *       r0 = j->r ? j->r + (size_t) t * d : NULL;
            const float * d0 = j->delta + (size_t) t * d;
            for (int i = 0; i < d; ++i) {
                const float v0 = x0[i] * j->g_owner[i] + j->b_const[i] + d0[i];
                x0[i]          = v0;
                if (r0) r0[i] = v0;
            }
            ++t;
        }
    }
}
#endif  // ORE_DESKTOP_X86

void ore_lock_apply_layer(const ore_lock * lk, const ore_lock_state * st, const ore_kernels * k, ore_pool * pool,
                          int layer_idx, int T, float * x, float * r, float * tmp_norm, float * tmp_z,
                          float * tmp_delta, ore_lock_matmul_fn matmul, void * user, const int * oom) {
    const ore_lock_layer * ll = &lk->layers[layer_idx];
    const float *          fl = st->folded.p;
    const int              d  = ll->width;
    lock_ln_job            ln = { k, x, tmp_norm, ll->adapter_norm_w, ll->adapter_norm_b, d };
    ore_parallel_for(pool, T, 4, job_lock_ln, &ln);
    matmul(user, &ll->adapter_down_w, ll->adapter_down_b, tmp_norm, T, tmp_z);
    if (oom && *oom) return;
    lock_gate_job gt = { k, tmp_z, fl + lk->folded_q_off[layer_idx], ll->adapter_fddt_w, st->fddt.p, st->fddt_T,
                         ll->fddt_stride, lk->adapter_rank, lk->fddt_is_f16 };
    ore_parallel_for(pool, T, 4, job_lock_gate, &gt);
    matmul(user, &ll->adapter_up_w, NULL, tmp_z, T, tmp_delta);
    if (oom && *oom) return;
#if ORE_DESKTOP_X86
    lock_apply_job ap = { k, x, r, tmp_delta, fl + lk->folded_g_off[layer_idx], fl + lk->folded_b_off[layer_idx],
#else  // ORE_DESKTOP_X86
    lock_apply_job ap = { x, r, tmp_delta, fl + lk->folded_g_off[layer_idx], fl + lk->folded_b_off[layer_idx],
#endif  // ORE_DESKTOP_X86
                          ll->spk_fddt_w, ll->spk_fddt_b, st->fddt.p, st->fddt_T, ll->fddt_stride, d, lk->fddt_is_f16 };
    ore_parallel_for(pool, T, 4, job_lock_apply, &ap);
}

void ore_lock_apply_late(const ore_lock * lk, const ore_lock_state * st, const ore_kernels * k, ore_pool * pool,
                         int T, float * x, float * tmp_norm, float * tmp_z, float * tmp_delta,
                         ore_lock_matmul_fn matmul, void * user, const int * oom) {
    const ore_lock_late * lt = &lk->late;
    const float *         fl = st->folded.p;
    const int             W  = lk->model_width;
    lock_ln_job           ln = { k, x, tmp_norm, lt->in_norm_w, lt->in_norm_b, W };
    ore_parallel_for(pool, T, 4, job_lock_ln, &ln);
    matmul(user, &lt->mlp_in_wy, fl + lk->folded_late_mlp_off, tmp_norm, T, tmp_z);
    if (oom && *oom) return;
    lock_late_act_job la = { k, tmp_z, lt->mlp_in_wf, st->fddt.p, st->fddt_T, lk->late_fddt_stride, lk->late_hidden,
                             lk->fddt_is_f16 };
    ore_parallel_for(pool, T, 4, job_lock_late_act, &la);
    matmul(user, &lt->mlp_out_w, NULL, tmp_z, T, tmp_delta);
    if (oom && *oom) return;
#if ORE_DESKTOP_X86
    lock_apply_job ap = { k, x, NULL, tmp_delta, fl + lk->folded_late_g_off, fl + lk->folded_late_b_off, lt->spk_fddt_w,
#else  // ORE_DESKTOP_X86
    lock_apply_job ap = { x, NULL, tmp_delta, fl + lk->folded_late_g_off, fl + lk->folded_late_b_off, lt->spk_fddt_w,
#endif  // ORE_DESKTOP_X86
                          lt->spk_fddt_b, st->fddt.p, st->fddt_T, lk->late_fddt_stride, W, lk->fddt_is_f16 };
    ore_parallel_for(pool, T, 4, job_lock_apply, &ap);
}
