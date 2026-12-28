// ore_addon.h - Small-rank ("ORLORA01") model add-ons: y = W x + s * B (A x).
//
// Lets a packed (quantized) base model load a few-megabyte half-precision
// low-rank add-on file beside it (rank 4..64) for any chosen set of encoder
// and writer attention/feed-forward matrices, and switch the add-on on or off
// per take without reloading the base model.
//
// Binary layout ("ORLORA01", little-endian):
//   Header (96 bytes):
//     [0..7]   char[8]   magic               = "ORLORA01"
//     [8..11]  uint32_t  version             = 1
//     [12..15] uint32_t  flags               = bit 0: ORE_ADDON_FLAG_CRC32; others 0
//     [16..19] uint32_t  arch                = ORE_ADDON_ARCH_{SCRIBE,EAR,VOICE}
//     [20..23] uint32_t  dtype               = ORE_ADDON_F16 (1)
//     [24..27] uint32_t  n_entries           = 1..1024 adapted matrices
//     [28..31] uint32_t  reserved0           = 0
//     [32..35] uint32_t  data_crc32          = IEEE CRC32 of [data_start..size) if CRC32 flag set, else 0
//     [36..39] uint32_t  header_crc32        = IEEE CRC32 of [0..36)||[40..data_start) if CRC32 flag set, else 0
//     [40..71] uint8_t   base_model_sha256[32] = SHA-256 base fingerprint ("ORBASEH1")
//     [72..79] uint64_t  data_bytes          = 64-byte-aligned byte size of data region
//     [80..95] uint64_t  reserved1, reserved2 = 0
//   Directory (n_entries * 40 bytes at offset 96, sorted strictly by (section, layer, slot)):
//     [0..1]   uint16_t  section             = ORE_ADDON_SEC_ENC (0) or ORE_ADDON_SEC_DEC (1)
//     [2..3]   uint16_t  layer               = layer index (0..n_layers-1)
//     [4..5]   uint16_t  slot                = ORE_ADDON_ENC_* or ORE_ADDON_DEC_*
//     [6..7]   uint16_t  rank                = 4..64
//     [8..11]  uint32_t  in_dim              = K (base matrix dims[0])
//     [12..15] uint32_t  out_dim             = N (base matrix dims[1])
//     [16..19] float     scale               = finite float32 s (e.g. alpha / rank)
//     [20..23] uint32_t  reserved            = 0
//     [24..31] uint64_t  a_offset            = 64-byte-aligned offset from data_start to FP16 A[rank][in_dim]
//     [32..39] uint64_t  b_offset            = 64-byte-aligned offset from data_start to FP16 B[out_dim][rank]
//   Zero padding up to 64-byte boundary -> data_start = align_up(96 + 40 * n_entries, 64)
//   Data region: 64-byte-aligned finite IEEE binary16 A and B matrices, zero-padded to 64 bytes.
//
// Base model fingerprint ("ORBASEH1"):
//   SHA-256 of:
//     "ORBASEH1" (8 B) || le64(file_bytes) || le64(header_end) ||
//     SHA-256(file[0..header_end]) (32 B) ||
//     weight_samples (all bytes of [header_end..file_bytes) if <= 16384 B, else
//     64 evenly-spaced 256-byte slices across [header_end..file_bytes)).
//   Takes < 1 ms even on 2 GB files while binding metadata, tensor table, file
//   size, and weight content.
#ifndef ORE_ADDON_H
#define ORE_ADDON_H

#ifndef ORE_H
#include "ore.h"
#endif

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Target model architectures carried in the ORLORA01 header.
enum {
    ORE_ADDON_ARCH_SCRIBE = 1,  // Cohere Transcribe 2.0 (cohere_v2, encoder + writer)
    ORE_ADDON_ARCH_EAR    = 2,  // Zapformer RNN-T (zapformer-rnnt, encoder)
    ORE_ADDON_ARCH_VOICE  = 3,  // Parakeet TDT / OpenRamble Voice 5.1 (encoder)
};

// Weight storage format and header flags.
enum {
    ORE_ADDON_F16        = 1,
    ORE_ADDON_FLAG_CRC32 = 1u,
    ORE_ADDON_MIN_RANK   = 1,
    ORE_ADDON_MAX_RANK   = 64,
};

// Model sections.
enum {
    ORE_ADDON_SEC_ENC = 0,  // encoder layers
    ORE_ADDON_SEC_DEC = 1,  // writer / decoder layers (Scribe)
};

// Encoder matrix slots (section == ORE_ADDON_SEC_ENC).
enum {
    ORE_ADDON_ENC_FF1_UP   = 0,   // Scribe ff1.gate_proj; Ear ff1a; Voice ff1.l1
    ORE_ADDON_ENC_FF1_UP2  = 1,   // Scribe ff1.up_proj
    ORE_ADDON_ENC_FF1_DOWN = 2,   // Scribe ff1.down_proj; Ear ff1b; Voice ff1.l2
    ORE_ADDON_ENC_ATT_Q    = 3,   // Scribe attn.linear_q; Voice att_q
    ORE_ADDON_ENC_ATT_K    = 4,   // Scribe attn.linear_k; Voice att_k
    ORE_ADDON_ENC_ATT_V    = 5,   // Scribe attn.linear_v; Voice att_v
    ORE_ADDON_ENC_ATT_OUT  = 6,   // Scribe attn.linear_out; Ear ao; Voice att_out
    ORE_ADDON_ENC_FF2_UP   = 7,   // Scribe ff2.gate_proj; Ear ff2a; Voice ff2.l1
    ORE_ADDON_ENC_FF2_UP2  = 8,   // Scribe ff2.up_proj
    ORE_ADDON_ENC_FF2_DOWN = 9,   // Scribe ff2.down_proj; Ear ff2b; Voice ff2.l2
    ORE_ADDON_ENC_ATT_QK   = 10,  // Ear fused query_key (qk)
    ORE_ADDON_ENC_ATT_VG   = 11,  // Ear fused value_gate (vg)
    ORE_ADDON_ENC_CONV_IN  = 12,  // Ear conv_in (ca); Scribe/Voice conv pointwise1
    ORE_ADDON_ENC_CONV_OUT = 13,  // Ear conv_out (cb); Scribe/Voice conv pointwise2
    ORE_ADDON_ENC_SLOTS    = 14,
};

// Writer / decoder matrix slots (section == ORE_ADDON_SEC_DEC, Scribe only).
enum {
    ORE_ADDON_DEC_SELF_Q    = 0,
    ORE_ADDON_DEC_SELF_K    = 1,
    ORE_ADDON_DEC_SELF_V    = 2,
    ORE_ADDON_DEC_SELF_OUT  = 3,
    ORE_ADDON_DEC_CROSS_Q   = 4,
    ORE_ADDON_DEC_CROSS_K   = 5,
    ORE_ADDON_DEC_CROSS_V   = 6,
    ORE_ADDON_DEC_CROSS_OUT = 7,
    ORE_ADDON_DEC_FF_GATE   = 8,
    ORE_ADDON_DEC_FF_UP     = 9,
    ORE_ADDON_DEC_FF_DOWN   = 10,
    ORE_ADDON_DEC_SLOTS     = 11,
};

typedef struct ore_scribe_model ore_scribe_model;
typedef struct ore_scribe       ore_scribe;
typedef struct ore_ear_model    ore_ear_model;
typedef struct ore_ear          ore_ear;

// ---- Cohere Scribe (`ore_scribe`) add-on API --------------------------------

// Writes the base model's 32-byte "ORBASEH1" SHA-256 fingerprint to `out32`.
// Returns 1 on success, 0 on NULL argument.
int ore_scribe_model_base_hash(const ore_scribe_model * model, uint8_t out32[32]);

// Queries whether `model` currently has an ORLORA01 add-on loaded (1 or 0).
int ore_scribe_model_has_addon(const ore_scribe_model * model);

// Loads and attaches an ORLORA01 add-on file (or in-memory copy) to `model`,
// validating checksums, base model hash, layer bounds, matrix shapes, ranks,
// and finite half weights. A file for another base, a damaged or truncated file
// is refused (returns ORE_ERR_INVALID, stores a static reason in `*error`) and
// leaves the base model untouched. Pass path == NULL (or bytes == NULL && size == 0)
// to unload any attached add-on. Call between readings.
ore_status ore_scribe_model_load_addon(ore_scribe_model * model, const char * path, const char ** error);
ore_status ore_scribe_model_load_addon_memory(ore_scribe_model * model, const void * bytes, size_t size,
                                              const char ** error);

// Switches the model's loaded add-on on (nonzero) or off (0) for subsequent
// readings on this session without reloading the base model. Defaults to 0 (off).
// When off, output and speed are identical to a model with no add-on.
void ore_scribe_set_addon(ore_scribe * scribe, int enabled);
int  ore_scribe_addon_enabled(const ore_scribe * scribe);

// ---- Zapformer Russian helper (`ore_ear`) add-on API ------------------------

int        ore_ear_model_base_hash(const ore_ear_model * model, uint8_t out32[32]);
int        ore_ear_model_has_addon(const ore_ear_model * model);
ore_status ore_ear_model_load_addon(ore_ear_model * model, const char * path, const char ** error);
ore_status ore_ear_model_load_addon_memory(ore_ear_model * model, const void * bytes, size_t size,
                                           const char ** error);
void       ore_ear_set_addon(ore_ear * ear, int enabled);
int        ore_ear_addon_enabled(const ore_ear * ear);

// ---- Parakeet / Voice 5.1 (`ore`) encoder add-on API ------------------------

int        ore_model_base_hash(const ore_model * model, uint8_t out32[32]);
int        ore_model_has_addon(const ore_model * model);
ore_status ore_model_load_addon(ore_model * model, const char * path, const char ** error);
ore_status ore_model_load_addon_memory(ore_model * model, const void * bytes, size_t size, const char ** error);
void       ore_session_set_addon(ore_session * session, int enabled);
int        ore_session_addon_enabled(const ore_session * session);

#ifdef __cplusplus
}
#endif

#endif  // ORE_ADDON_H
