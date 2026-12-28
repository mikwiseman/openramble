// ore_addon_internal.h - Internal types and helpers for "ORLORA01" low-rank add-ons
// shared across ore_scribe, ore_ear, and Voice 5.1 (ore_encoder / ore_metal).
#ifndef ORE_ADDON_INTERNAL_H
#define ORE_ADDON_INTERNAL_H

#include "../include/ore_addon.h"
#include "ore_gguf.h"

enum {
    ORE_ADDON_MAX_LAYERS  = 64,
    ORE_ADDON_MAX_WRITERS = 16,
    ORE_ADDON_MAX_ENTRIES = 1024,
};

typedef struct {
    uint16_t         section;   // ORE_ADDON_SEC_ENC or ORE_ADDON_SEC_DEC
    uint16_t         layer;
    uint16_t         slot;
    uint16_t         rank;      // 1..64
    uint32_t         in_dim;    // K
    uint32_t         out_dim;   // N
    float            scale;     // s
    size_t           a_byte_off;  // offset from addon->base
    size_t           b_byte_off;  // offset from addon->base
    const uint16_t * a;         // FP16 [rank][in_dim]
    const uint16_t * b;         // FP16 [out_dim][rank]
} ore_addon_entry;

typedef struct ore_addon {
    const uint8_t *   base;
    size_t            size;
    int               is_mmap;
#if defined(_WIN32)
    void *            win_file;
    void *            win_mapping;
#endif
    uint32_t          flags;
    uint32_t          arch;
    uint32_t          dtype;
    int               n_entries;
    int               max_rank;
    int               has_enc;
    int               has_dec;
    uint8_t           base_model_sha256[32];
    size_t            data_start;
    size_t            data_bytes;
    ore_addon_entry * entries;
    int16_t           enc_idx[ORE_ADDON_MAX_LAYERS][ORE_ADDON_ENC_SLOTS];
    int16_t           dec_idx[ORE_ADDON_MAX_WRITERS][ORE_ADDON_DEC_SLOTS];
    uint32_t          enc_mask[ORE_ADDON_MAX_LAYERS];
    uint32_t          dec_mask[ORE_ADDON_MAX_WRITERS];
} ore_addon;

// Shape query callback supplied by each model type to validate (section, layer, slot)
// and return its expected base matrix dimensions (in_dim, out_dim). Returns 1 if valid.
typedef int (*ore_addon_shape_fn)(const void * model, int section, int layer, int slot,
                                  uint32_t * out_in_dim, uint32_t * out_out_dim);

typedef struct {
    const ore_gguf *   g;
    uint32_t           arch;
    const void *       model;
    ore_addon_shape_fn shape_fn;
} ore_addon_model_spec;

// Computes the "ORBASEH1" 32-byte SHA-256 fingerprint of a mapped GGUF base model.
int ore_addon_gguf_hash(const ore_gguf * g, uint8_t out32[32]);

void        ore_addon_close(ore_addon * addon);
void        ore_addon_read_ahead(const ore_addon * addon);
ore_addon * ore_addon_open_file(const char * path, const ore_addon_model_spec * spec, const char ** error);
ore_addon * ore_addon_open_memory(const void * bytes, size_t size, const ore_addon_model_spec * spec,
                                  const char ** error);

// Best-effort sidecar discovery beside `model_path` (`<path>.orlora` and `<stem>.orlora`).
// Always leaves `*out = NULL` on absent, damaged, or mismatched sidecar so the base model
// continues by itself.
void ore_addon_probe_beside(const char * model_path, const ore_addon_model_spec * spec, ore_addon ** out);

// Fast O(1) entry lookup. Returns NULL if addon is NULL or target has no entry.
ORE_INLINE const ore_addon_entry * ore_addon_enc(const ore_addon * a, int layer, int slot) {
    if (!a || !a->has_enc || layer < 0 || layer >= ORE_ADDON_MAX_LAYERS ||
        slot < 0 || slot >= ORE_ADDON_ENC_SLOTS) {
        return NULL;
    }
    const int idx = a->enc_idx[layer][slot];
    return idx >= 0 ? &a->entries[idx] : NULL;
}

ORE_INLINE const ore_addon_entry * ore_addon_dec(const ore_addon * a, int layer, int slot) {
    if (!a || !a->has_dec || layer < 0 || layer >= ORE_ADDON_MAX_WRITERS ||
        slot < 0 || slot >= ORE_ADDON_DEC_SLOTS) {
        return NULL;
    }
    const int idx = a->dec_idx[layer][slot];
    return idx >= 0 ? &a->entries[idx] : NULL;
}

ORE_INLINE uint32_t ore_addon_enc_mask(const ore_addon * a, int layer) {
    if (!a || !a->has_enc || layer < 0 || layer >= ORE_ADDON_MAX_LAYERS) return 0u;
    return a->enc_mask[layer];
}

ORE_INLINE uint32_t ore_addon_dec_mask(const ore_addon * a, int layer) {
    if (!a || !a->has_dec || layer < 0 || layer >= ORE_ADDON_MAX_WRITERS) return 0u;
    return a->dec_mask[layer];
}

// Metal LoRA kernel parameter blocks (shared layout with ore_metal_shaders.h).
enum {
    ORE_LORA_EPI_ADD_HALF         = 0u,
    ORE_LORA_EPI_ADD_SILU_HALF    = 1u,
    ORE_LORA_EPI_ADD_EAR_ACT_HALF = 2u,
    ORE_LORA_EPI_ADD_F32          = 3u,
};

typedef struct {
    uint32_t M, K, n_targets, x_is_f32;
    uint32_t rank[3];
    uint32_t pad0;
    uint64_t a_off[3];  // half-element offset into addon_weights (byte_off / 2)
    uint32_t z_off[3];  // float-element offset into Z
    uint32_t pad1;
} ore_lora_down_params;

typedef struct {
    uint32_t M, n_targets, pad0, pad1;
    uint32_t N[3];
    uint32_t pad2;
    uint32_t rank[3];
    uint32_t pad3;
    uint32_t epi[3];
    uint32_t pad4;
    float    scale[3];
    float    pad5;
    uint64_t b_off[3];  // half-element offset into addon_weights (byte_off / 2)
    uint32_t z_off[3];  // float-element offset into Z
    uint32_t pad6;
} ore_lora_up_params;

#endif  // ORE_ADDON_INTERNAL_H
