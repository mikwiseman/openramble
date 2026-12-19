// ore_lm.h - Compact zero-dependency BPE trigram language model (`.orlm` v1).
//
// Memory-maps a CSR-encoded Modified Kneser-Ney trigram table produced by
// `build_bpe_lm.py` (`ORLM` v1) for ALSD++ Eq.(3) blank-compensated shallow
// fusion inside OpenRamble's TDT beam decoder (`ore_decoder.c`).
//
// Once opened, an `ore_bpe_lm` is read-only and safe to share concurrently
// across any number of `ore_session` instances on any threads.
#ifndef ORE_LM_H
#define ORE_LM_H

#ifndef ORE_H
#include "ore.h"
#endif

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ore_bpe_lm ore_bpe_lm;

// Opens a `.orlm` v1 language model file via read-only mmap and validates its
// header, byte length, and CSR bounds. The file must stay in place unchanged
// until `ore_bpe_lm_close`. Returns NULL on failure and stores a static error
// message in `*error` when non-NULL.
ore_bpe_lm * ore_bpe_lm_open(const char * path, const char ** error);

// Opens a `.orlm` v1 language model from caller-provided bytes (copied
// internally, so `bytes` need not outlive this call).
ore_bpe_lm * ore_bpe_lm_open_bytes(const uint8_t * bytes, size_t n_bytes, const char ** error);

void ore_bpe_lm_close(ore_bpe_lm * lm);

// Model metadata (return 0 when `lm` is NULL).
int      ore_bpe_lm_vocab_size(const ore_bpe_lm * lm);
int      ore_bpe_lm_bos_id(const ore_bpe_lm * lm);
int      ore_bpe_lm_eos_id(const ore_bpe_lm * lm);
uint32_t ore_bpe_lm_unigram_count(const ore_bpe_lm * lm);
uint32_t ore_bpe_lm_bigram_count(const ore_bpe_lm * lm);
uint32_t ore_bpe_lm_trigram_count(const ore_bpe_lm * lm);
// Bitmask of scripts covered by this LM (bits 0..3: EN Latin ASCII, Russian
// Cyrillic, Greek, Other). Legacy v1 headers with flags==0 default to 0x07
// (EN | RU | EL). Returns 0 when `lm` is NULL.
uint32_t ore_bpe_lm_script_mask(const ore_bpe_lm * lm);

// Exact backed-off log10 P(w | h1, h2). Pass `h1 < 0` for 1-token history
// `(h2,)` or both `< 0` for unigram P(w).
float ore_bpe_lm_log10_prob(const ore_bpe_lm * lm, int h1, int h2, int w);

// Natural-log `ln P(w | h1, h2)` matching `ore_decoder.c` nats scale.
float ore_bpe_lm_ln_prob(const ore_bpe_lm * lm, int h1, int h2, int w);

// Attaches (or detaches when `lm == NULL` or `weight <= 0`) a BPE LM to a
// session for mass-preserving non-blank LM re-ranking during beam decoding
// (`beam_width >= 2`). `lm` must outlive all `ore_run()` calls until detached
// or the session is closed.
// - `weight`: LM scale lambda clamped to [0, 2] (0 disables LM with 0 overhead).
// - `token_bonus`: optional additive nudge in nats clamped to [-4, 4].
void ore_session_set_bpe_lm(ore_session * session, const ore_bpe_lm * lm, float weight, float token_bonus);

#ifdef __cplusplus
}
#endif

#endif  // ORE_LM_H
