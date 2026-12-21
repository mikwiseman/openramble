// ore_trie.c - Fast O(1) hash-indexed prefix-trie token biasing for OpenRamble.
//
// Uses a flat node array, a flat CSR edge array, and a single open-addressing
// hash table mapping (state, token) -> child_node so 3,000+ vocabulary terms
// hot-swap in < 1 ms and decode-time transitions resolve in O(1).
#include "ore_trie.h"

#include "ore_base.h"

#include <stdlib.h>

#define ORE_TRIE_FIRST_BOOST  3.2f
#define ORE_TRIE_SINGLE_BOOST 2.4f
#define ORE_TRIE_BOOST        6.0f
#define ORE_TRIE_DEPTH_SCALE  1.5f

typedef struct {
    int            fail;
    int            depth;
    int            edge_off;  // start offset in csr_edges
    int            edge_cnt;  // number of direct children
    float          earned;
    float          locked;
    uint8_t        is_end;
    uint8_t        tier;
} trie_node;

typedef struct {
    int parent;
    int token;
    int target;
} trie_raw_edge;

typedef struct {
    int token;
    int target;
} trie_csr_edge;

typedef struct {
    uint64_t key;     // ((uint64_t)(uint32_t)state << 32) | (uint32_t)token
    int      target;  // 0 = empty slot; real targets are always >= 1
} trie_ht_slot;

struct ore_trie {
    trie_node *     nodes;
    int             n_nodes;
    int             cap_nodes;

    trie_raw_edge * raw_edges;
    int             n_edges;
    int             cap_edges;

    trie_csr_edge * csr_edges;
    int             cap_csr;

    trie_ht_slot *  ht;
    uint32_t        ht_cap;
    uint32_t        ht_mask;

    int             n_terms;
    int             finalized;
};

float ore_trie_tier_default_weight(ore_vocab_tier tier) {
    switch (tier) {
        case ORE_VOCAB_TIER_CONTEXT:  return 0.70f;
        case ORE_VOCAB_TIER_USER:     return 1.00f;
        case ORE_VOCAB_TIER_PRIORITY: return 1.25f;
        default:                      return 1.00f;
    }
}

ORE_INLINE uint64_t trie_make_key(int state, int token) {
    return ((uint64_t) (uint32_t) state << 32) | (uint32_t) token;
}

ORE_INLINE uint32_t trie_hash_key(uint64_t key, uint32_t mask) {
    key ^= key >> 33;
    key *= 0xff51afd7ed558ccdULL;
    key ^= key >> 33;
    return (uint32_t) key & mask;
}

static int trie_ht_grow(ore_trie * tr, uint32_t min_cap) {
    if (min_cap > (1u << 30)) return 0;
    uint32_t cap = tr->ht_cap ? tr->ht_cap : 64u;
    if (cap > (1u << 30)) return 0;
    while (cap < min_cap) cap *= 2u;
    trie_ht_slot * nh = (trie_ht_slot *) calloc(cap, sizeof(trie_ht_slot));
    if (!nh) return 0;
    const uint32_t mask = cap - 1u;
    for (uint32_t i = 0; i < tr->ht_cap; ++i) {
        if (tr->ht[i].target != 0) {
            uint32_t idx = trie_hash_key(tr->ht[i].key, mask);
            while (nh[idx].target != 0) idx = (idx + 1u) & mask;
            nh[idx] = tr->ht[i];
        }
    }
    free(tr->ht);
    tr->ht      = nh;
    tr->ht_cap  = cap;
    tr->ht_mask = mask;
    return 1;
}

ORE_INLINE int trie_child_lookup(const ore_trie * tr, int state, int token) {
    if (!tr->ht || token < 0 || state < 0) return -1;
    const uint64_t key = trie_make_key(state, token);
    uint32_t       idx = trie_hash_key(key, tr->ht_mask);
    for (;;) {
        const trie_ht_slot sl = tr->ht[idx];
        if (sl.target == 0) return -1;
        if (sl.key == key) return sl.target;
        idx = (idx + 1u) & tr->ht_mask;
    }
}

static int trie_ht_put(ore_trie * tr, int state, int token, int target) {
    if (tr->n_edges < 0 || (uint32_t) tr->n_edges >= (1u << 28)) return 0;
    if ((uint32_t) (tr->n_edges + 1) * 2u >= tr->ht_cap) {
        if (!trie_ht_grow(tr, (uint32_t) (tr->n_edges + 1) * 4u)) return 0;
    }
    const uint64_t key = trie_make_key(state, token);
    uint32_t       idx = trie_hash_key(key, tr->ht_mask);
    while (tr->ht[idx].target != 0) {
        if (tr->ht[idx].key == key) {
            tr->ht[idx].target = target;
            return 1;
        }
        idx = (idx + 1u) & tr->ht_mask;
    }
    tr->ht[idx].key    = key;
    tr->ht[idx].target = target;
    return 1;
}

static int trie_add_node(ore_trie * tr) {
    if (tr->n_nodes == tr->cap_nodes) {
        const int   cap = tr->cap_nodes ? tr->cap_nodes * 2 : 64;
        trie_node * nn  = (trie_node *) realloc(tr->nodes, sizeof(trie_node) * (size_t) cap);
        if (!nn) return -1;
        tr->nodes     = nn;
        tr->cap_nodes = cap;
    }
    memset(&tr->nodes[tr->n_nodes], 0, sizeof(trie_node));
    return tr->n_nodes++;
}

static int trie_add_edge(ore_trie * tr, int parent, int token, int target) {
    if (tr->n_edges == tr->cap_edges) {
        const int       cap = tr->cap_edges ? tr->cap_edges * 2 : 64;
        trie_raw_edge * ne  = (trie_raw_edge *) realloc(tr->raw_edges, sizeof(trie_raw_edge) * (size_t) cap);
        if (!ne) return 0;
        tr->raw_edges = ne;
        tr->cap_edges = cap;
    }
    if (!trie_ht_put(tr, parent, token, target)) return 0;
    tr->raw_edges[tr->n_edges].parent = parent;
    tr->raw_edges[tr->n_edges].token  = token;
    tr->raw_edges[tr->n_edges].target = target;
    ++tr->n_edges;
    ++tr->nodes[parent].edge_cnt;
    return 1;
}

ore_trie * ore_trie_create(int initial_node_cap) {
    if (initial_node_cap > (1 << 28)) return NULL;
    ore_trie * tr = (ore_trie *) calloc(1, sizeof(*tr));
    if (!tr) return NULL;
    int cap = initial_node_cap > 16 ? initial_node_cap : 64;
    tr->nodes = (trie_node *) calloc((size_t) cap, sizeof(trie_node));
    if (!tr->nodes) {
        free(tr);
        return NULL;
    }
    tr->cap_nodes = cap;
    tr->n_nodes   = 1;  // node 0 is root

    tr->raw_edges = (trie_raw_edge *) malloc(sizeof(trie_raw_edge) * (size_t) cap);
    if (!tr->raw_edges) {
        ore_trie_destroy(tr);
        return NULL;
    }
    tr->cap_edges = cap;

    uint32_t hcap = 128u;
    while (hcap < (uint32_t) cap * 2u) hcap *= 2u;
    if (!trie_ht_grow(tr, hcap)) {
        ore_trie_destroy(tr);
        return NULL;
    }
    return tr;
}

void ore_trie_destroy(ore_trie * tr) {
    if (!tr) return;
    free(tr->nodes);
    free(tr->raw_edges);
    free(tr->csr_edges);
    free(tr->ht);
    free(tr);
}

void ore_trie_clear(ore_trie * tr) {
    if (!tr) return;
    tr->n_nodes   = 1;
    tr->n_edges   = 0;
    tr->n_terms   = 0;
    tr->finalized = 0;
    if (tr->nodes) memset(&tr->nodes[0], 0, sizeof(trie_node));
    if (tr->ht && tr->ht_cap > 0) memset(tr->ht, 0, sizeof(trie_ht_slot) * tr->ht_cap);
}

int ore_trie_insert(ore_trie * tr, const int * tokens, int n_tokens, float first_scale, float step_scale,
                    ore_vocab_tier tier) {
    if (!tr) return 0;
    if (!tokens || n_tokens <= 0) return 1;
    tr->finalized = 0;

    int   state = 0;
    float accum = 0.0f;
    for (int i = 0; i < n_tokens; ++i) {
        const int tok = tokens[i];
        if (tok < 0) return 0;
        const int   depth  = i + 1;
        const float step_b = (i == 0)
                                 ? ((n_tokens == 1 ? ORE_TRIE_SINGLE_BOOST : ORE_TRIE_FIRST_BOOST) * first_scale)
                                 : ((ORE_TRIE_BOOST + ORE_TRIE_DEPTH_SCALE * logf((float) depth)) * step_scale);
        accum += step_b;

        int next = trie_child_lookup(tr, state, tok);
        if (next < 0) {
            next = trie_add_node(tr);
            if (next < 0) return 0;
            tr->nodes[next].depth  = depth;
            tr->nodes[next].earned = accum;
            tr->nodes[next].tier   = (uint8_t) tier;
            if (!trie_add_edge(tr, state, tok, next)) return 0;
        } else {
            if (accum > tr->nodes[next].earned) tr->nodes[next].earned = accum;
            if ((uint8_t) tier > tr->nodes[next].tier) tr->nodes[next].tier = (uint8_t) tier;
        }
        state = next;
    }
    tr->nodes[state].is_end = 1;
    ++tr->n_terms;
    return 1;
}

int ore_trie_finalize(ore_trie * tr) {
    if (!tr) return 0;
    if (tr->n_nodes <= 1) {
        tr->finalized = 1;
        return 1;
    }

    // 1. Compact raw_edges into flat CSR per-node slices in O(N_nodes + N_edges).
    if (tr->n_edges > tr->cap_csr) {
        trie_csr_edge * nc = (trie_csr_edge *) realloc(tr->csr_edges, sizeof(trie_csr_edge) * (size_t) tr->n_edges);
        if (!nc) return 0;
        tr->csr_edges = nc;
        tr->cap_csr   = tr->n_edges;
    }
    int * cursor = (int *) malloc(sizeof(int) * (size_t) tr->n_nodes);
    int * queue  = (int *) malloc(sizeof(int) * (size_t) tr->n_nodes);
    if (!cursor || !queue) {
        free(cursor);
        free(queue);
        return 0;
    }

    int off = 0;
    for (int u = 0; u < tr->n_nodes; ++u) {
        tr->nodes[u].edge_off = off;
        cursor[u]             = off;
        off += tr->nodes[u].edge_cnt;
    }
    for (int i = 0; i < tr->n_edges; ++i) {
        const int u             = tr->raw_edges[i].parent;
        const int dst           = cursor[u]++;
        tr->csr_edges[dst].token  = tr->raw_edges[i].token;
        tr->csr_edges[dst].target = tr->raw_edges[i].target;
    }
    free(cursor);

    // 2. BFS Aho-Corasick failure links & locked bonus in O(N_nodes + N_edges).
    tr->nodes[0].fail   = 0;
    tr->nodes[0].locked = 0.0f;
    int head = 0, tail = 0;
    const int r_off = tr->nodes[0].edge_off;
    const int r_end = r_off + tr->nodes[0].edge_cnt;
    for (int i = r_off; i < r_end; ++i) {
        const int c         = tr->csr_edges[i].target;
        tr->nodes[c].fail   = 0;
        tr->nodes[c].locked = tr->nodes[c].is_end ? tr->nodes[c].earned : 0.0f;
        queue[tail++]       = c;
    }
    while (head < tail) {
        const int u     = queue[head++];
        const int e_off = tr->nodes[u].edge_off;
        const int e_end = e_off + tr->nodes[u].edge_cnt;
        for (int i = e_off; i < e_end; ++i) {
            const int tok = tr->csr_edges[i].token;
            const int v   = tr->csr_edges[i].target;
            int       f   = tr->nodes[u].fail;
            while (f != 0 && trie_child_lookup(tr, f, tok) < 0) f = tr->nodes[f].fail;
            const int target    = trie_child_lookup(tr, f, tok);
            tr->nodes[v].fail   = (target >= 0 && target != v) ? target : 0;
            tr->nodes[v].locked = tr->nodes[v].is_end ? tr->nodes[v].earned : tr->nodes[u].locked;
            queue[tail++]       = v;
        }
    }
    free(queue);
    tr->finalized = 1;
    return 1;
}

int ore_trie_next(const ore_trie * tr, int state, int token, ore_trie_step * out_step) {
    if (!tr || state < 0 || state >= tr->n_nodes || token < 0) {
        if (out_step) memset(out_step, 0, sizeof(*out_step));
        return 0;
    }
    const trie_node * from = &tr->nodes[state];

    // Fast path: direct O(1) hash lookup from current state.
    int target = trie_child_lookup(tr, state, token);
    if (target >= 0) {
        if (out_step) {
            out_step->next_state = target;
            out_step->delta      = tr->nodes[target].earned - from->earned;
            out_step->depth      = tr->nodes[target].depth;
            out_step->is_end     = tr->nodes[target].is_end;
            out_step->tier       = (ore_vocab_tier) tr->nodes[target].tier;
        }
        return target;
    }

    // Walk failure links (typically 1 hop to root) with O(1) hash probes.
    if (state != 0) {
        int f = from->fail;
        for (;;) {
            target = trie_child_lookup(tr, f, token);
            if (target >= 0) {
                if (out_step) {
                    out_step->next_state = target;
                    out_step->delta      = tr->nodes[target].earned - from->earned + from->locked;
                    out_step->depth      = tr->nodes[target].depth;
                    out_step->is_end     = tr->nodes[target].is_end;
                    out_step->tier       = (ore_vocab_tier) tr->nodes[target].tier;
                }
                return target;
            }
            if (f == 0) break;
            f = tr->nodes[f].fail;
        }
    }

    if (out_step) {
        out_step->next_state = 0;
        out_step->delta      = from->locked - from->earned;
        out_step->depth      = 0;
        out_step->is_end     = 0;
        out_step->tier       = ORE_VOCAB_TIER_CONTEXT;
    }
    return 0;
}

void ore_trie_apply(const ore_trie * tr, int state, float * logits, int n_logits, int blank_id) {
    if (!tr || !tr->finalized || !tr->csr_edges || !logits || n_logits <= 0 || state < 0 || state >= tr->n_nodes ||
        tr->n_nodes <= 1) {
        return;
    }

    const trie_node * from = &tr->nodes[state];
    const float       base = from->locked - from->earned;
    if (base != 0.0f) {
        for (int t = 0; t < n_logits; ++t) {
            if (t != blank_id) logits[t] += base;
        }
    }

    // Root transitions always add earned[target] on top of base.
    const int r_off = tr->nodes[0].edge_off;
    const int r_end = r_off + tr->nodes[0].edge_cnt;
    for (int i = r_off; i < r_end; ++i) {
        const int tok = tr->csr_edges[i].token;
        if (tok >= 0 && tok < n_logits && tok != blank_id) {
            logits[tok] += tr->nodes[tr->csr_edges[i].target].earned;
        }
    }
    if (state == 0) return;

    // Collect non-root failure chain [state, fail[state], ..., root=0].
    int chain[64];
    int len = 0;
    for (int f = state; f != 0 && len < 63; f = tr->nodes[f].fail) {
        chain[len++] = f;
    }
    chain[len++] = 0;

    // Walk shallowest non-root ancestor down to `state` so deeper matches
    // cleanly override shallower ancestor contributions in O(1) per edge.
    for (int ci = len - 2; ci >= 0; --ci) {
        const int         f       = chain[ci];
        const int         is_self = (ci == 0);
        const int         e_off   = tr->nodes[f].edge_off;
        const int         e_end   = e_off + tr->nodes[f].edge_cnt;
        const float       lock_sub = is_self ? from->locked : 0.0f;
        for (int i = e_off; i < e_end; ++i) {
            const int tok = tr->csr_edges[i].token;
            if (tok < 0 || tok >= n_logits || tok == blank_id) continue;
            float prev_add = 0.0f;
            for (int ai = ci + 1; ai < len; ++ai) {
                const int pt = trie_child_lookup(tr, chain[ai], tok);
                if (pt >= 0) {
                    prev_add = tr->nodes[pt].earned;
                    break;
                }
            }
            const float new_add = tr->nodes[tr->csr_edges[i].target].earned - lock_sub;
            logits[tok] += (new_add - prev_add);
        }
    }
}

int ore_trie_node_count(const ore_trie * tr) { return tr ? tr->n_nodes : 0; }
int ore_trie_term_count(const ore_trie * tr) { return tr ? tr->n_terms : 0; }

int ore_trie_state_depth(const ore_trie * tr, int state) {
    return (tr && state >= 0 && state < tr->n_nodes) ? tr->nodes[state].depth : 0;
}

int ore_trie_state_is_end(const ore_trie * tr, int state) {
    return (tr && state >= 0 && state < tr->n_nodes) ? (int) tr->nodes[state].is_end : 0;
}

ore_vocab_tier ore_trie_state_tier(const ore_trie * tr, int state) {
    return (tr && state >= 0 && state < tr->n_nodes) ? (ore_vocab_tier) tr->nodes[state].tier
                                                     : ORE_VOCAB_TIER_CONTEXT;
}
