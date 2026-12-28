// ore_trie.h - O(1) hash-indexed prefix-trie token biasing for OpenRamble.
//
// Replaces per-state quadratic edge materialization with a flat CSR +
// open-addressing hash-indexed Aho-Corasick automaton, supporting 3,000+
// hot-swapped terms (user dictionary + active repo symbols) in sub-millisecond
// time with zero per-node heap allocations.
#ifndef ORE_TRIE_H
#define ORE_TRIE_H

#ifndef ORE_H
#include "ore.h"
#endif

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Priority tiers for weighted vocabulary biasing.
typedef enum {
    ORE_VOCAB_TIER_CONTEXT  = 0,  // active repo paths/symbols, open tabs (default 0.70x)
    ORE_VOCAB_TIER_USER     = 1,  // user personal dictionary (default 1.00x)
    ORE_VOCAB_TIER_PRIORITY = 2,  // pinned / explicit high-priority terms (default 1.25x)
} ore_vocab_tier;

typedef struct ore_vocab_entry {
    const char *   term;
    ore_vocab_tier tier;
    float          weight;  // <= 0 uses tier default; > 0 overrides scale (clamped to [0.1, 2.5])
} ore_vocab_entry;

// Hot-swaps weighted vocabulary terms with priority tiers on a session.
// User dictionary terms take precedence over repo context terms when prefixes
// overlap. Passing NULL or n_entries <= 0 clears the session vocabulary.
// Backwards-compatible: `ore_session_set_vocabulary` delegates here with
// `ORE_VOCAB_TIER_USER` and default weight 1.0f.
ore_status ore_session_set_vocabulary_weighted(
    ore_session *           session,
    const ore_vocab_entry * entries,
    int                     n_entries);

// ---- Standalone O(1) prefix-trie automaton ----------------------------------

typedef struct ore_trie ore_trie;

typedef struct {
    int            next_state;  // 0 = root (no prefix continuation)
    float          delta;       // logit delta for transitioning state -> next_state
    int            depth;       // matched prefix depth of next_state
    int            is_end;      // 1 when next_state completes a full term
    ore_vocab_tier tier;        // highest priority tier reaching next_state
} ore_trie_step;

// Creates an empty prefix-trie automaton (`initial_node_cap <= 0` picks default).
ore_trie * ore_trie_create(int initial_node_cap);
void       ore_trie_destroy(ore_trie * trie);
void       ore_trie_clear(ore_trie * trie);

// Inserts a tokenized sequence with first-piece and continuation scales and
// priority tier. Returns 1 on success, 0 on OOM.
int ore_trie_insert(
    ore_trie *     trie,
    const int *    tokens,
    int            n_tokens,
    float          first_scale,
    float          step_scale,
    ore_vocab_tier tier);

// Builds Aho-Corasick failure links and compacts per-state children into flat
// CSR storage. Must be called after inserts before `ore_trie_next` or
// `ore_trie_apply`. Returns 1 on success, 0 on OOM.
int ore_trie_finalize(ore_trie * trie);

// O(1) hash-indexed transition lookup from `state` on `token`.
// Returns next_state (0 = root) and populates `out_step` when non-NULL.
int ore_trie_next(const ore_trie * trie, int state, int token, ore_trie_step * out_step);

// Applies logit deltas for all transitions out of `state` (including unearned
// partial-bonus take-back on abandonment), never modifying `blank_id`.
void ore_trie_apply(const ore_trie * trie, int state, float * logits, int n_logits, int blank_id);

// Introspection helpers.
int            ore_trie_node_count(const ore_trie * trie);
int            ore_trie_term_count(const ore_trie * trie);
int            ore_trie_state_depth(const ore_trie * trie, int state);
int            ore_trie_state_is_end(const ore_trie * trie, int state);
ore_vocab_tier ore_trie_state_tier(const ore_trie * trie, int state);
float          ore_trie_tier_default_weight(ore_vocab_tier tier);

#ifdef __cplusplus
}
#endif

#endif  // ORE_TRIE_H
