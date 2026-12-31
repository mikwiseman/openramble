// ore_decoder.c - the transducer decoder: a two-layer LSTM over the tokens
// written so far, a joint network that scores the next token and how many
// frames to skip, and the greedy loop over them. Also the tokenizer's two
// directions and the automaton that favours taught words.
#include "ore.h"
#include "ore_internal.h"

// ---- pieces -------------------------------------------------------------------

static const char   k_marker[]   = "\xE2\x96\x81";  // U+2581, opens a word
static const size_t k_marker_len = 3;

static int hex_nibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'A' && c <= 'F') return 10 + (c - 'A');
    if (c >= 'a' && c <= 'f') return 10 + (c - 'a');
    return -1;
}

size_t ore_piece_text(const struct ore_model * m, int id, char * out) {
    if (id < 0 || id >= m->vocab.n_tokens) return 0;
    const char * p = m->vocab.piece[id];
    const size_t n = m->vocab.piece_len[id];
    // "<0xHH>" stands for one raw byte.
    if (n == 6 && p[0] == '<' && p[1] == '0' && p[2] == 'x' && p[5] == '>') {
        const int hi = hex_nibble(p[3]), lo = hex_nibble(p[4]);
        if (hi >= 0 && lo >= 0) {
            out[0] = (char) ((hi << 4) | lo);
            return 1;
        }
    }
    size_t w = 0;
    for (size_t j = 0; j < n;) {
        if (j + k_marker_len <= n && memcmp(p + j, k_marker, k_marker_len) == 0) {
            out[w++] = ' ';
            j += k_marker_len;
        } else {
            out[w++] = p[j++];
        }
    }
    return w;
}

int ore_piece_starts_word(const struct ore_model * m, int id) {
    if (id < 0 || id >= m->vocab.n_tokens) return 0;
    return m->vocab.piece_len[id] >= k_marker_len && memcmp(m->vocab.piece[id], k_marker, k_marker_len) == 0;
}

// "<ll-RR>": two or three lower-case letters, a dash, two to four letters.
static int is_lang_tag(const char * p, size_t n) {
    if (n < 7 || p[0] != '<' || p[n - 1] != '>') return 0;
    size_t i = 1, end = n - 1, lang = 0, reg = 0;
    while (i < end && p[i] >= 'a' && p[i] <= 'z') {
        ++i;
        ++lang;
    }
    if (lang < 2 || lang > 3 || i >= end || p[i] != '-') return 0;
    ++i;
    while (i < end && ((p[i] >= 'a' && p[i] <= 'z') || (p[i] >= 'A' && p[i] <= 'Z'))) {
        ++i;
        ++reg;
    }
    return reg >= 2 && reg <= 4 && i == end;
}

int ore_piece_is_unknown(const struct ore_model * m, int id) {
    if (id < 0 || id >= m->vocab.n_tokens) return 0;
    return id == m->vocab.unk_id || (m->vocab.piece_len[id] == 5 && memcmp(m->vocab.piece[id], "<unk>", 5) == 0);
}

int ore_piece_is_special(const struct ore_model * m, int id) {
    if (id < 0 || id >= m->vocab.n_tokens) return 1;
    if (m->vocab.type[id] == 3 || m->vocab.type[id] == 2 || ore_piece_is_unknown(m, id)) return 1;
    return is_lang_tag(m->vocab.piece[id], m->vocab.piece_len[id]);
}

// ---- encoding a term into pieces (SentencePiece BPE) -----------------------------

typedef struct {
    const char * s;
    size_t       n;
} span_t;

static uint32_t hash_bytes(const char * s, size_t n) {
    uint32_t h = 2166136261u;
    for (size_t i = 0; i < n; ++i) h = (h ^ (uint8_t) s[i]) * 16777619u;
    return h;
}

// Open-addressing table from piece bytes to the lowest id that spells them.
// Control and unknown pieces never match text.
typedef struct {
    int *    slot;
    uint32_t mask;
} piece_map;

static int piece_map_build(const struct ore_model * m, piece_map * pm) {
    uint32_t cap = 64;
    while (cap < (uint32_t) m->vocab.n_tokens * 2u) cap *= 2;
    pm->slot = (int *) malloc(sizeof(int) * cap);
    if (!pm->slot) return 0;
    pm->mask = cap - 1;
    for (uint32_t i = 0; i < cap; ++i) pm->slot[i] = -1;
    for (int id = 0; id < m->vocab.n_tokens; ++id) {
        const char * p = m->vocab.piece[id];
        const size_t n = m->vocab.piece_len[id];
        if (n == 0 || m->vocab.type[id] == 2 || m->vocab.type[id] == 3) continue;
        if (n == 5 && memcmp(p, "<unk>", 5) == 0) continue;
        uint32_t h = hash_bytes(p, n) & pm->mask;
        for (;;) {
            const int o = pm->slot[h];
            if (o < 0) {
                pm->slot[h] = id;
                break;
            }
            if (m->vocab.piece_len[o] == n && memcmp(m->vocab.piece[o], p, n) == 0) break;  // the lower id stays
            h = (h + 1) & pm->mask;
        }
    }
    return 1;
}

static int ensure_piece_map(struct ore_session * s, piece_map * pm) {
    ore_dec * d = &s->dec;
    if (!d->pm_slot) {
        piece_map built = { NULL, 0 };
        if (!piece_map_build(s->m, &built)) return 0;
        d->pm_slot = built.slot;
        d->pm_mask = built.mask;
    }
    pm->slot = d->pm_slot;
    pm->mask = d->pm_mask;
    return 1;
}

static int piece_map_find(const struct ore_model * m, const piece_map * pm, const char * p, size_t n) {
    uint32_t h = hash_bytes(p, n) & pm->mask;
    for (;;) {
        const int o = pm->slot[h];
        if (o < 0) return -1;
        if (m->vocab.piece_len[o] == n && memcmp(m->vocab.piece[o], p, n) == 0) return o;
        h = (h + 1) & pm->mask;
    }
}

// Encodes one term. ids has room for strlen(term) + 2 entries. Returns the
// count, or -1 when the term holds something the model cannot write.
static int encode_term(const struct ore_model * m, const piece_map * pm, const char * term, int * ids) {
    const size_t len = strlen(term);
    // Normalized text: tabs and newlines are spaces, runs collapse, ends are
    // trimmed, a few compatibility characters are spelled out, and every
    // space becomes the marker, with one marker in front.
    char * ws = (char *) malloc(len * 3 + 8);
    if (!ws) return -1;
    size_t w = 0;
    for (size_t i = 0; i < len;) {
        const unsigned char c0 = (unsigned char) term[i];
        if (c0 < 0x80) {
            const char c = (c0 == '\t' || c0 == '\n' || c0 == '\r') ? ' ' : (char) c0;
            if (!(c == ' ' && (w == 0 || ws[w - 1] == ' '))) ws[w++] = c;
            ++i;
            continue;
        }
        size_t l = 1;
        while (i + l < len && ((unsigned char) term[i + l] & 0xC0) == 0x80) ++l;
        uint32_t cp = l == 2 ? (c0 & 0x1Fu) : l == 3 ? (c0 & 0x0Fu) : (c0 & 0x07u);
        for (size_t k = 1; k < l; ++k) cp = (cp << 6) | ((unsigned char) term[i + k] & 0x3Fu);
        if (cp == 0x2026) {
            memcpy(ws + w, "...", 3);
            w += 3;
        } else if (cp == 0x00A0 || cp == 0x3000) {
            if (!(w == 0 || ws[w - 1] == ' ')) ws[w++] = ' ';
        } else if (cp >= 0xFF01 && cp <= 0xFF5E) {
            ws[w++] = (char) (cp - 0xFF01 + 0x21);
        } else if (cp >= 0xFB00 && cp <= 0xFB04) {
            static const char * const lig[] = { "ff", "fi", "fl", "ffi", "ffl" };
            const size_t              ll    = strlen(lig[cp - 0xFB00]);
            memcpy(ws + w, lig[cp - 0xFB00], ll);
            w += ll;
        } else if (cp == 0x03C2u && piece_map_find(m, pm, "\xCF\x82", 2) < 0) {
            // Vocabularies without final sigma (ς) write medial sigma (σ); fold
            // Greek boost terms so they encode instead of being silently dropped.
            ws[w++] = (char) 0xCF;
            ws[w++] = (char) 0x83;
        } else if ((cp == 0x0451u || cp == 0x0401u) && piece_map_find(m, pm, "\xD1\x91", 2) < 0) {
            // The same for ё: the model writes е, so a name taught as "Пётр"
            // is hinted and checked against the sound as "Петр".
            ws[w++] = (char) 0xD0;
            ws[w++] = (char) (cp == 0x0451u ? 0xB5 : 0x95);
        } else {
            memcpy(ws + w, term + i, l);
            w += l;
        }
        i += l;
    }
    while (w > 0 && ws[w - 1] == ' ') --w;
    if (w == 0) {
        free(ws);
        return 0;
    }
    // Symbols: the marker, then one per character (a space is the marker).
    // They are kept as one growing string with split points.
    char *   text = (char *) malloc(w * 3 + 8);
    span_t * sym  = (span_t *) malloc(sizeof(span_t) * (w + 2));
    if (!text || !sym) {
        free(ws);
        free(text);
        free(sym);
        return -1;
    }
    size_t tn = 0;
    int    ns = 0;
    memcpy(text, k_marker, k_marker_len);
    sym[ns].s = text;
    sym[ns].n = k_marker_len;
    ++ns;
    tn = k_marker_len;
    for (size_t i = 0; i < w;) {
        size_t j = i + 1;
        while (j < w && ((unsigned char) ws[j] & 0xC0) == 0x80) ++j;
        sym[ns].s = text + tn;
        if (ws[i] == ' ') {
            memcpy(text + tn, k_marker, k_marker_len);
            sym[ns].n = k_marker_len;
            tn += k_marker_len;
        } else {
            memcpy(text + tn, ws + i, j - i);
            sym[ns].n = j - i;
            tn += j - i;
        }
        ++ns;
        i = j;
    }
    free(ws);
    // Greedy merges: the adjacent pair whose joined bytes are the piece with
    // the lowest id, leftmost on ties. Symbols are contiguous in `text`, so a
    // merged pair is just a longer span.
    for (;;) {
        int best_at = -1, best_id = 0x7fffffff;
        for (int i = 0; i + 1 < ns; ++i) {
            const int id = piece_map_find(m, pm, sym[i].s, sym[i].n + sym[i + 1].n);
            if (id >= 0 && id < best_id) {
                best_id = id;
                best_at = i;
            }
        }
        if (best_at < 0) break;
        sym[best_at].n += sym[best_at + 1].n;
        memmove(sym + best_at + 1, sym + best_at + 2, sizeof(span_t) * (size_t) (ns - best_at - 2));
        --ns;
    }
    int n = 0, unknown = 0;
    for (int i = 0; i < ns; ++i) {
        const int id = piece_map_find(m, pm, sym[i].s, sym[i].n);
        if (id < 0) unknown = 1;
        ids[n++] = id;
    }
    free(text);
    free(sym);
    return unknown ? -1 : n;
}

// ---- favouring taught words ---------------------------------------------------------
//
// Backed by `ore_trie` (O(1) hash-indexed prefix-trie automaton with flat CSR
// transitions and priority tiers). The first piece receives a small entry bonus
// so terms whose first piece the model mis-starts (such as "Qwen" -> "Quen"/
// "Gwen") can enter the graph; subsequent pieces receive a depth-scaled bonus
// with full take-back on abandonment. The bonus never overrides blank, and any
// boosted term that changes letters is acoustically checked via TDT forced
// alignment against the unboosted span before acceptance.

#define ORE_SPAN_ACCEPT_TOTAL_GAP -7.5f
#define ORE_SPAN_ACCEPT_FRAME_GAP -1.1f

static size_t dec_utf8_cp(const char * s, size_t len, uint32_t * out) {
    const unsigned char c0 = (unsigned char) s[0];
    if (c0 < 0x80u) {
        *out = c0;
        return 1;
    }
    size_t n = (c0 & 0xE0u) == 0xC0u ? 2 : (c0 & 0xF0u) == 0xE0u ? 3 : (c0 & 0xF8u) == 0xF0u ? 4 : 1;
    if (n > len) n = 1;
    uint32_t cp = n == 2 ? (c0 & 0x1Fu) : n == 3 ? (c0 & 0x0Fu) : n == 4 ? (c0 & 0x07u) : c0;
    for (size_t k = 1; k < n; ++k) {
        if (((unsigned char) s[k] & 0xC0u) != 0x80u) {
            *out = c0;
            return 1;
        }
        cp = (cp << 6) | ((unsigned char) s[k] & 0x3Fu);
    }
    *out = cp;
    return n;
}

static size_t enc_utf8_cp(uint32_t cp, char * dst) {
    if (cp < 0x80u) {
        dst[0] = (char) cp;
        return 1;
    }
    if (cp < 0x800u) {
        dst[0] = (char) (0xC0u | (cp >> 6));
        dst[1] = (char) (0x80u | (cp & 0x3Fu));
        return 2;
    }
    if (cp < 0x10000u) {
        dst[0] = (char) (0xE0u | (cp >> 12));
        dst[1] = (char) (0x80u | ((cp >> 6) & 0x3Fu));
        dst[2] = (char) (0x80u | (cp & 0x3Fu));
        return 3;
    }
    dst[0] = (char) (0xF0u | (cp >> 18));
    dst[1] = (char) (0x80u | ((cp >> 12) & 0x3Fu));
    dst[2] = (char) (0x80u | ((cp >> 6) & 0x3Fu));
    dst[3] = (char) (0x80u | (cp & 0x3Fu));
    return 4;
}

static uint32_t cp_to_lower(uint32_t cp) {
    if (cp >= 'A' && cp <= 'Z') return cp + 32u;
    if ((cp >= 0x00C0u && cp <= 0x00D6u) || (cp >= 0x00D8u && cp <= 0x00DEu)) return cp + 32u;
    if (cp >= 0x0410u && cp <= 0x042Fu) return cp + 32u;
    if (cp == 0x0401u) return 0x0451u;
    return cp;
}

static uint32_t cp_to_upper(uint32_t cp) {
    if (cp >= 'a' && cp <= 'z') return cp - 32u;
    if ((cp >= 0x00E0u && cp <= 0x00F6u) || (cp >= 0x00F8u && cp <= 0x00FEu)) return cp - 32u;
    if (cp >= 0x0430u && cp <= 0x044Fu) return cp - 32u;
    if (cp == 0x0451u) return 0x0401u;
    return cp;
}

// mode 0: all lowercase; mode 1: title-case word starts; mode 2: first word lowercase only.
static void utf8_case_copy(const char * src, char * dst, int mode) {
    const size_t len        = strlen(src);
    size_t       w          = 0;
    int          word_start = 1;
    int          word_index = 0;
    for (size_t i = 0; i < len;) {
        uint32_t     cp = 0;
        const size_t l  = dec_utf8_cp(src + i, len - i, &cp);
        if (cp == ' ' || cp == '\t' || cp == '-' || cp == '\n' || cp == '\r') {
            memcpy(dst + w, src + i, l);
            w += l;
            if (!word_start) ++word_index;
            word_start = 1;
        } else if (l == 1 && cp >= 0x80u) {
            // Invalid UTF-8 byte: keep it as one byte so output never outgrows input.
            dst[w++]   = src[i];
            word_start = 0;
        } else {
            uint32_t out_cp = cp;
            if (mode == 0) {
                out_cp = cp_to_lower(cp);
            } else if (mode == 1) {
                out_cp = word_start ? cp_to_upper(cp) : cp;
            } else if (mode == 2) {
                out_cp = (word_index == 0) ? cp_to_lower(cp) : cp;
            }
            w += enc_utf8_cp(out_cp, dst + w);
            word_start = 0;
        }
        i += l;
    }
    dst[w] = 0;
}

void ore_boost_free(struct ore_trie * b) { ore_trie_destroy(b); }

// Inserts a term's standard BPE encoding plus a variative first-piece split
// when the leading piece decomposes into two valid vocab pieces (e.g. "▁Cod"
// -> "▁C" + "od"), matching case-insensitive variative BPE biasing.
static int boost_insert_term_form(const struct ore_model * m, const piece_map * pm, struct ore_trie * tr,
                                  const char * form, float first_scale, float step_scale, ore_vocab_tier tier,
                                  int * ids) {
    const int n = encode_term(m, pm, form, ids);
    if (n <= 0) return 1;  // unwritable or empty: skip without failing
    if (!ore_trie_insert(tr, ids, n, first_scale, step_scale, tier)) return 0;

    // Variative split of the first piece: find the shortest valid leading piece
    // after the word marker whose remainder is also a valid piece.
    const int    first_id  = ids[0];
    const char * p         = m->vocab.piece[first_id];
    const size_t plen      = m->vocab.piece_len[first_id];
    const size_t min_start = (plen > k_marker_len && memcmp(p, k_marker, k_marker_len) == 0) ? k_marker_len : 0;
    if (plen > min_start + 1) {
        size_t split = min_start + 1;
        while (split < plen && ((unsigned char) p[split] & 0xC0u) == 0x80u) ++split;
        if (split < plen) {
            const int p1 = piece_map_find(m, pm, p, split);
            const int p2 = piece_map_find(m, pm, p + split, plen - split);
            if (p1 >= 0 && p2 >= 0) {
                int   alt_stack[256];
                int * alt = (n + 1 <= 256) ? alt_stack : (int *) malloc(sizeof(int) * (size_t) (n + 1));
                if (!alt) return 0;
                alt[0] = p1;
                alt[1] = p2;
                for (int i = 1; i < n; ++i) alt[i + 1] = ids[i];
                const int ok = ore_trie_insert(tr, alt, n + 1, first_scale * 0.94f, step_scale * 0.94f, tier);
                if (alt != alt_stack) free(alt);
                if (!ok) return 0;
            }
        }
    }
    return 1;
}

static int boost_insert_one_term(const struct ore_model * m, const piece_map * pm, struct ore_trie * tr,
                                 const char * term, float weight_scale, ore_vocab_tier tier) {
    if (!term || !term[0]) return 1;
    const size_t tlen = strlen(term);
    int          ids_stack[256];
    char         low_stack[256], tit_stack[256], mix_stack[256];
    int *        ids = (tlen + 4 <= 256) ? ids_stack : (int *) malloc(sizeof(int) * (tlen + 4));
    char *       low = (tlen + 4 <= 256) ? low_stack : (char *) malloc(tlen + 4);
    char *       tit = (tlen + 4 <= 256) ? tit_stack : (char *) malloc(tlen + 4);
    char *       mix = (tlen + 4 <= 256) ? mix_stack : (char *) malloc(tlen + 4);
    if (!ids || !low || !tit || !mix) {
        if (ids != ids_stack) free(ids);
        if (low != low_stack) free(low);
        if (tit != tit_stack) free(tit);
        if (mix != mix_stack) free(mix);
        return 0;
    }

    utf8_case_copy(term, low, 0);
    utf8_case_copy(term, tit, 1);
    utf8_case_copy(term, mix, 2);
    const int is_all_lower = (strcmp(low, term) == 0);
    int       has_space    = 0;
    for (size_t k = 0; k < tlen; ++k) {
        if (term[k] == ' ') {
            has_space = 1;
            break;
        }
    }

    // 1. Canonical spelling at full tier weight (including first-piece entry bonus).
    int ok = boost_insert_term_form(m, pm, tr, term, 1.0f * weight_scale, 1.0f * weight_scale, tier, ids);
    // 2. All-lowercase term: also boost Title-case at full tier weight.
    if (ok && is_all_lower && strcmp(tit, term) != 0) {
        ok = boost_insert_term_form(m, pm, tr, tit, 1.0f * weight_scale, 1.0f * weight_scale, tier, ids);
    }
    // 3. Multi-word terms: add zero-first-bonus lowercase-lead path.
    if (ok && has_space && strcmp(mix, term) != 0) {
        ok = boost_insert_term_form(m, pm, tr, mix, 0.0f, 0.90f * weight_scale, tier, ids);
    }
    // 4. Multi-word or long non-lowercase terms (>= 8 bytes): zero-first-bonus lowercase path.
    if (ok && !is_all_lower && (has_space || tlen >= 8) && strcmp(low, term) != 0 && strcmp(low, mix) != 0) {
        ok = boost_insert_term_form(m, pm, tr, low, 0.0f, 0.80f * weight_scale, tier, ids);
    }

    if (ids != ids_stack) free(ids);
    if (low != low_stack) free(low);
    if (tit != tit_stack) free(tit);
    if (mix != mix_stack) free(mix);
    return ok;
}

int ore_boost_set_weighted(struct ore_session * s, const void * raw_entries, int n_entries) {
    const struct ore_model * m = s->m;
    const ore_vocab_entry *  entries = (const ore_vocab_entry *) raw_entries;
    ore_boost_free(s->dec.boost);
    s->dec.boost = NULL;
    if (!entries || n_entries <= 0) return 1;
    piece_map pm;
    if (!ensure_piece_map(s, &pm)) return 0;

    ore_trie * tr = ore_trie_create(n_entries * 4);
    int        ok = tr != NULL;
    for (int i = 0; ok && i < n_entries; ++i) {
        if (!entries[i].term || !entries[i].term[0]) continue;
        float w = entries[i].weight > 0.0f ? entries[i].weight : ore_trie_tier_default_weight(entries[i].tier);
        if (!isfinite(w)) w = 1.0f;
        if (w < 0.1f) w = 0.1f;
        if (w > 2.5f) w = 2.5f;
        ok = boost_insert_one_term(m, &pm, tr, entries[i].term, w, entries[i].tier);
    }
    if (ok) ok = ore_trie_finalize(tr);
    if (!ok) {
        ore_trie_destroy(tr);
        return 0;
    }
    if (ore_trie_node_count(tr) > 1) {
        s->dec.boost = tr;
    } else {
        ore_trie_destroy(tr);
    }
    return 1;
}

int ore_boost_set(struct ore_session * s, const char * const * terms, int n_terms) {
    const struct ore_model * m = s->m;
    ore_boost_free(s->dec.boost);
    s->dec.boost = NULL;
    if (!terms || n_terms <= 0) return 1;
    piece_map pm;
    if (!ensure_piece_map(s, &pm)) return 0;

    ore_trie * tr = ore_trie_create(n_terms * 4);
    int        ok = tr != NULL;
    for (int i = 0; ok && i < n_terms; ++i) {
        ok = boost_insert_one_term(m, &pm, tr, terms[i], 1.0f, ORE_VOCAB_TIER_USER);
    }
    if (ok) ok = ore_trie_finalize(tr);
    if (!ok) {
        ore_trie_destroy(tr);
        return 0;
    }
    if (ore_trie_node_count(tr) > 1) {
        s->dec.boost = tr;
    } else {
        ore_trie_destroy(tr);
    }
    return 1;
}

// ---- the decoder ----------------------------------------------------------------

static int argmax(const float * v, int n) {
    int   bi = 0;
    float bv = v[0];
    for (int i = 1; i < n; ++i) {
        if (v[i] > bv) {
            bv = v[i];
            bi = i;
        }
    }
    return bi;
}

// 1 - entropy / log(classes) of the token distribution.
static float confidence(const float * logits, int n, float * probs) {
    float mx = logits[0];
    for (int i = 1; i < n; ++i) {
        if (logits[i] > mx) mx = logits[i];
    }
    // Logits more than 20 below the maximum contribute < 2e-9 to the partition
    // function and < 4e-8 to entropy; skipping them avoids ~8,000 scalar log()
    // calls per emitted token while preserving confidence to 6 decimal places.
    double sum   = 0.0;
    int    n_act = 0;
    for (int i = 0; i < n; ++i) {
        const float d = logits[i] - mx;
        if (d > -20.0f) {
            const float e  = ore_expf(d);
            probs[n_act++] = e;
            sum += (double) e;
        }
    }
    const float inv     = (float) (1.0 / sum);
    double      entropy = 0.0;
    for (int i = 0; i < n_act; ++i) {
        const float p = probs[i] * inv;
        entropy -= (double) p * log((double) p + 1e-10);
    }
    const double max_entropy = log((double) n);
    if (max_entropy <= 0.0) return 1.0f;
    return (float) (1.0 - entropy / max_entropy);
}

static int push_token(ore_dec * d, int id, float p, int step, int duration) {
    if (d->n_raw == d->cap_raw) {
        const int       cap = d->cap_raw ? d->cap_raw * 2 : 256;
        ore_raw_token * nn  = (ore_raw_token *) realloc(d->raw, sizeof(ore_raw_token) * (size_t) cap);
        if (!nn) return 0;
        d->raw     = nn;
        d->cap_raw = cap;
    }
    d->raw[d->n_raw].id       = id;
    d->raw[d->n_raw].p        = p;
    d->raw[d->n_raw].step     = step;
    d->raw[d->n_raw].duration = duration;
    d->raw[d->n_raw].latin    = 0.f;
    ++d->n_raw;
    return 1;
}

static int keep_token(ore_dec * d, ore_raw_token t) {
    if (!push_token(d, t.id, t.p, t.step, t.duration)) return 0;
    d->raw[d->n_raw - 1] = t;
    return 1;
}

// How much a Russian piece is ahead of the best piece in Latin letters, which is
// looked for only once at a place: `best` is NAN until then. 0 for other pieces.
static float short_of_latin(const struct ore_model * m, const float * logits, int token, float * best) {
    const uint8_t * script = m->vocab.tok_script;
    const int       n      = ORE_MIN(m->n_token_cls, m->vocab.n_tokens);
    if (!script || token >= n || script[token] != ORE_SCRIPT_CYR_RU) return 0.f;
    if (isnan(*best)) {
        *best = -INFINITY;
        for (int i = 0; i < n; ++i) {
            if (script[i] == ORE_SCRIPT_LATIN_ASCII && logits[i] > *best) *best = logits[i];
        }
    }
    return ORE_MAX(logits[token] - *best, 1e-3f);
}

typedef struct {
    struct ore_session * s;
    const float *        enc_w;
    const float *        xp;
    int                  T;
    float *              y;
} proj_ctx;
static void job_proj(void * v, int b, int e, int thread) {
    proj_ctx *               c = (proj_ctx *) v;
    const struct ore_model * m = c->s->m;
    c->s->k->gemm_f32(c->enc_w, 0, (size_t) m->d_model, m->d_model, b, e, c->xp, c->T, c->y, (size_t) m->joint_hidden,
                      c->s->ts[thread].f.p);
}

// One vector through a large matrix, the rows shared among the threads. Each
// row is summed by one thread exactly as it would be alone.
void ore_quantize_vec_q80(const float * x, int cols, int8_t * xq, float * xd) {
    const int nb = cols / ORE_Q80_BLOCK;
    for (int b = 0; b < nb; ++b) {
        const float * xb   = x + (size_t) b * 32;
        float         amax = 0.0f;
        for (int k = 0; k < 32; ++k) {
            const float a = fabsf(xb[k]);
            if (isfinite(a) && a > amax) amax = a;
        }
        const float d  = amax / 127.0f;
        const float id = (d > 0.0f && isfinite(1.0f / d)) ? 1.0f / d : 0.0f;
        xd[b]          = id != 0.0f ? d : 0.0f;
        int8_t * dst   = xq + (size_t) b * 32;
        for (int k = 0; k < 32; ++k) {
            const float f = isfinite(xb[k]) ? nearbyintf(xb[k] * id) : 0.0f;
            int         v = !isfinite(f) ? 0 : f > 127.0f ? 127 : f < -127.0f ? -127 : (int) f;
            dst[k]        = (int8_t) v;
        }
    }
}

typedef struct {
    const ore_kernels * k;
    const ore_dec_mat * w;
    const float *       x;
    const int8_t *      xq;
    const float *       xd;
    float *             y;
    int                 cols;
} gemv_ctx;
static void job_gemv(void * v, int b, int e, int thread) {
    gemv_ctx * c = (gemv_ctx *) v;
    (void) thread;
    if (c->w->q80) {
        const size_t rstride = (size_t) (c->cols / ORE_Q80_BLOCK) * ORE_Q80_BYTES;
        c->k->gemv_q80(c->w->q80 + (size_t) b * rstride, e - b, c->cols, c->xq, c->xd, c->y + b);
    } else {
        c->k->gemv_f32(c->w->f32 + (size_t) b * c->cols, e - b, c->cols, c->x, c->y + b);
    }
}
static void gemv_mat(struct ore_session * s, const ore_dec_mat * w, int rows, int cols, const float * x, float * y) {
    int8_t stack_xq[2048];
    float  stack_xd[64];
    int8_t * xq = NULL;
    float *  xd = NULL;
    if (w->q80) {
        xq = cols <= 2048 ? stack_xq : (int8_t *) malloc((size_t) cols);
        xd = cols <= 2048 ? stack_xd : (float *) malloc((size_t) (cols / 32) * sizeof(float));
        if (!xq || !xd) {
            if (xq != stack_xq) free(xq);
            if (xd != stack_xd) free(xd);
            return;
        }
        ore_quantize_vec_q80(x, cols, xq, xd);
    }
    gemv_ctx c = { s->k, w, x, xq, xd, y, cols };
    // Avoid thread-pool wakeup overhead for tiny matrices; parallelize large ones.
    if (rows >= 1024 && s->n_threads > 1) {
        ore_parallel_for(s->pool, rows, 512, job_gemv, &c);
    } else {
        job_gemv(&c, 0, rows, 0);
    }
    if (w->q80) {
        if (xq != stack_xq) free(xq);
        if (xd != stack_xd) free(xd);
    }
}

static void embed_row(const ore_dec_mat * embed, int token, int H, float * dst) {
    if (embed->q80) {
        const int       nb  = H / ORE_Q80_BLOCK;
        const uint8_t * row = embed->q80 + (size_t) token * (size_t) nb * ORE_Q80_BYTES;
        for (int b = 0; b < nb; ++b) {
            const uint8_t * blk = row + (size_t) b * ORE_Q80_BYTES;
            const float     d   = ore_f16_to_f32(ore_rd16(blk));
            const int8_t *  qs  = (const int8_t *) (blk + 2);
            for (int j = 0; j < 32; ++j) dst[b * 32 + j] = (float) qs[j] * d;
        }
    } else {
        memcpy(dst, embed->f32 + (size_t) token * H, sizeof(float) * (size_t) H);
    }
}

typedef struct {
    const ore_kernels * k;
    const ore_dec_mat * w0;
    const ore_dec_mat * w1;
    const float *       x0;
    const float *       x1;
    const int8_t *      xq0;
    const float *       xd0;
    const int8_t *      xq1;
    const float *       xd1;
    float *             y0;
    float *             y1;
    int                 rows;
    int                 cols;
} gemv_pair_ctx;

static void job_gemv_pair(void * v, int b, int e, int thread) {
    gemv_pair_ctx * c = (gemv_pair_ctx *) v;
    (void) thread;
    const int rows = c->rows;
    if (b < rows) {
        const int e0 = e < rows ? e : rows;
        if (c->w0->q80) {
            const size_t rstride = (size_t) (c->cols / ORE_Q80_BLOCK) * ORE_Q80_BYTES;
            c->k->gemv_q80(c->w0->q80 + (size_t) b * rstride, e0 - b, c->cols, c->xq0, c->xd0, c->y0 + b);
        } else {
            c->k->gemv_f32(c->w0->f32 + (size_t) b * c->cols, e0 - b, c->cols, c->x0, c->y0 + b);
        }
    }
    if (e > rows) {
        const int b1 = (b > rows ? b : rows) - rows;
        const int e1 = e - rows;
        if (c->w1->q80) {
            const size_t rstride = (size_t) (c->cols / ORE_Q80_BLOCK) * ORE_Q80_BYTES;
            c->k->gemv_q80(c->w1->q80 + (size_t) b1 * rstride, e1 - b1, c->cols, c->xq1, c->xd1, c->y1 + b1);
        } else {
            c->k->gemv_f32(c->w1->f32 + (size_t) b1 * c->cols, e1 - b1, c->cols, c->x1, c->y1 + b1);
        }
    }
}

// Computes y0 = w0 * x0 and y1 = w1 * x1 (each [rows x cols]) in one parallel
// dispatch, halving thread-pool barriers across the two LSTM gate matrices.
static void gemv_mat_pair(struct ore_session * s, const ore_dec_mat * w0, const float * x0, float * y0,
                          const ore_dec_mat * w1, const float * x1, float * y1, int rows, int cols) {
    if (rows < 1024 || s->n_threads <= 1) {
        gemv_mat(s, w0, rows, cols, x0, y0);
        gemv_mat(s, w1, rows, cols, x1, y1);
        return;
    }
    int8_t   stack_xq0[2048], stack_xq1[2048];
    float    stack_xd0[64], stack_xd1[64];
    int8_t * xq0 = NULL, *xq1 = NULL;
    float *  xd0 = NULL, *xd1 = NULL;
    if (w0->q80) {
        xq0 = cols <= 2048 ? stack_xq0 : (int8_t *) malloc((size_t) cols);
        xd0 = cols <= 2048 ? stack_xd0 : (float *) malloc((size_t) (cols / 32) * sizeof(float));
        if (!xq0 || !xd0) {
            if (xq0 != stack_xq0) free(xq0);
            if (xd0 != stack_xd0) free(xd0);
            gemv_mat(s, w0, rows, cols, x0, y0);
            gemv_mat(s, w1, rows, cols, x1, y1);
            return;
        }
        ore_quantize_vec_q80(x0, cols, xq0, xd0);
    }
    if (w1->q80) {
        xq1 = cols <= 2048 ? stack_xq1 : (int8_t *) malloc((size_t) cols);
        xd1 = cols <= 2048 ? stack_xd1 : (float *) malloc((size_t) (cols / 32) * sizeof(float));
        if (!xq1 || !xd1) {
            if (xq0 && xq0 != stack_xq0) free(xq0);
            if (xd0 && xd0 != stack_xd0) free(xd0);
            if (xq1 != stack_xq1) free(xq1);
            if (xd1 != stack_xd1) free(xd1);
            gemv_mat(s, w0, rows, cols, x0, y0);
            gemv_mat(s, w1, rows, cols, x1, y1);
            return;
        }
        ore_quantize_vec_q80(x1, cols, xq1, xd1);
    }
    gemv_pair_ctx c = { s->k, w0, w1, x0, x1, xq0, xd0, xq1, xd1, y0, y1, rows, cols };
    ore_parallel_for(s->pool, 2 * rows, 512, job_gemv_pair, &c);
    if (xq0 && xq0 != stack_xq0) free(xq0);
    if (xd0 && xd0 != stack_xd0) free(xd0);
    if (xq1 && xq1 != stack_xq1) free(xq1);
    if (xd1 && xd1 != stack_xd1) free(xd1);
}

static void predictor_step(struct ore_session * s, const float * prev_hc, int token, float * next_hc, float * pred_p,
                           float * xin, float * ga, float * re) {
    const struct ore_model * m = s->m;
    const int                H = m->pred_hidden, L = m->pred_layers, JH = m->joint_hidden;
    if (token < 0) {
        memset(xin, 0, sizeof(float) * (size_t) H);
    } else {
        embed_row(&m->embed, token, H, xin);
    }
    const float * in = xin;
    for (int l = 0; l < L; ++l) {
        const float * hp = prev_hc + (size_t) (2 * l) * H;
        const float * cp = prev_hc + (size_t) (2 * l + 1) * H;
        float *       hn = next_hc + (size_t) (2 * l) * H;
        float *       cn = next_hc + (size_t) (2 * l + 1) * H;
        const float * b  = m->lstm_b + (size_t) l * 4 * H;
        gemv_mat_pair(s, &m->lstm_wx[l], in, ga, &m->lstm_wh[l], hp, re, 4 * H, H);
        for (int i = 0; i < 4 * H; ++i) ga[i] = (ga[i] + re[i]) + b[i];
        // exp is the engine's own and tanh is double-precision rounded once,
        // so the result does not depend on C library single-precision rounding.
        for (int i = 0; i < H; ++i) {
            const float ig = 1.f / (1.f + ore_expf(-ga[i]));
            const float fg = 1.f / (1.f + ore_expf(-ga[H + i]));
            const float gg = (float) tanh((double) ga[2 * H + i]);
            const float og = 1.f / (1.f + ore_expf(-ga[3 * H + i]));
            const float c_ = fg * cp[i] + ig * gg;
            cn[i]          = c_;
            hn[i]          = og * (float) tanh((double) c_);
        }
        in = hn;
    }
    const float * dec_out = next_hc + (size_t) (2 * (L - 1)) * H;
    gemv_mat(s, &m->pred_w, JH, H, dec_out, pred_p);
    for (int i = 0; i < JH; ++i) pred_p[i] = pred_p[i] + m->pred_b[i];
}

// ---- frame-synchronous TDT beam search -----------------------------------------

typedef struct {
    int     parent;
    int     id;
    float   conf;
    int     step;
    int     duration;
    float   latin;  // as in ore_raw_token
    uint8_t did_override;
} beam_tok_node;

typedef struct {
    float    score;
    uint64_t seq_hash;
    int      tail;
    int      n_toks;
    int      pred_slot;        // predictor state for prefix (or parent state when pending_tok >= 0)
    int      pending_tok;      // < 0: pred_slot materialized; >= 0: lazily run predictor_step(pred_slot, pending_tok)
    int      bstate;
    int      same_frame;
    uint8_t  other_script_ttl; // decrements on EN/RU/EL tokens; reset to 6 on ORE_SCRIPT_OTHER_NON_LM
    uint8_t  ascii_tok_cnt;    // consecutive ORE_SCRIPT_LATIN_ASCII tokens (capped at 16)
    float    ascii_lm_ema;     // EMA of raw log10 P_LM over emitted ASCII tokens (init -2.5f)
} beam_hyp;

typedef struct {
    float *    hc;       // [cap][hc_dim]
    float *    proj;     // [cap][jh_dim]
    int *      ref;
    uint64_t * gen;      // monotonic allocation generation per slot (guards transition cache against reuse)
    uint64_t   next_gen;
    int        cap;
    size_t     hc_dim;
    size_t     jh_dim;
} beam_pred_pool;

static int pred_pool_alloc(beam_pred_pool * p) {
    for (int i = 0; i < p->cap; ++i) {
        if (p->ref[i] == 0) {
            p->ref[i] = 1;
            p->gen[i] = ++p->next_gen;
            return i;
        }
    }
    const int  ncap = p->cap ? p->cap * 2 : 32;
    float *    nhc  = (float *) realloc(p->hc, sizeof(float) * (size_t) ncap * p->hc_dim);
    float *    npr  = (float *) realloc(p->proj, sizeof(float) * (size_t) ncap * p->jh_dim);
    int *      nrf  = (int *) realloc(p->ref, sizeof(int) * (size_t) ncap);
    uint64_t * ngn  = (uint64_t *) realloc(p->gen, sizeof(uint64_t) * (size_t) ncap);
    if (!nhc || !npr || !nrf || !ngn) {
        if (nhc) p->hc = nhc;
        if (npr) p->proj = npr;
        if (nrf) p->ref = nrf;
        if (ngn) p->gen = ngn;
        return -1;
    }
    p->hc   = nhc;
    p->proj = npr;
    p->ref  = nrf;
    p->gen  = ngn;
    for (int i = p->cap; i < ncap; ++i) {
        p->ref[i] = 0;
        p->gen[i] = 0;
    }
    const int idx = p->cap;
    p->cap        = ncap;
    p->ref[idx]   = 1;
    p->gen[idx]   = ++p->next_gen;
    return idx;
}

static void pred_pool_retain(beam_pred_pool * p, int idx) {
    if (idx >= 0) ++p->ref[idx];
}

static void pred_pool_release(beam_pred_pool * p, int idx) {
    if (idx >= 0 && p->ref[idx] > 0) --p->ref[idx];
}

static void pred_pool_free(beam_pred_pool * p) {
    free(p->hc);
    free(p->proj);
    free(p->ref);
    free(p->gen);
}

#define ORE_PRED_CACHE_SIZE 16

typedef struct {
    uint64_t parent_gen;
    int      tok;
    int      child_slot;
} pred_cache_entry;

typedef struct {
    pred_cache_entry e[ORE_PRED_CACHE_SIZE];
    int              next;
} pred_trans_cache;

static void pred_cache_init(pred_trans_cache * c) {
    c->next = 0;
    for (int i = 0; i < ORE_PRED_CACHE_SIZE; ++i) {
        c->e[i].parent_gen = 0;
        c->e[i].tok        = -1;
        c->e[i].child_slot = -1;
    }
}

static int pred_cache_find(const pred_trans_cache * c, uint64_t parent_gen, int tok) {
    if (parent_gen == 0) return -1;
    for (int i = 0; i < ORE_PRED_CACHE_SIZE; ++i) {
        if (c->e[i].child_slot >= 0 && c->e[i].parent_gen == parent_gen && c->e[i].tok == tok) {
            return c->e[i].child_slot;
        }
    }
    return -1;
}

static void pred_cache_put(pred_trans_cache * c, beam_pred_pool * pp, uint64_t parent_gen, int tok, int child_slot) {
    if (parent_gen == 0 || child_slot < 0) return;
    const int slot = c->next;
    c->next        = (slot + 1) & (ORE_PRED_CACHE_SIZE - 1);
    if (c->e[slot].child_slot >= 0) pred_pool_release(pp, c->e[slot].child_slot);
    pred_pool_retain(pp, child_slot);
    c->e[slot].parent_gen = parent_gen;
    c->e[slot].tok        = tok;
    c->e[slot].child_slot = child_slot;
}

static void pred_cache_clear(pred_trans_cache * c, beam_pred_pool * pp) {
    for (int i = 0; i < ORE_PRED_CACHE_SIZE; ++i) {
        if (c->e[i].child_slot >= 0) {
            pred_pool_release(pp, c->e[i].child_slot);
            c->e[i].child_slot = -1;
        }
    }
}

typedef struct {
    beam_hyp * a;
    int        n, cap;
} beam_list;

static int beam_list_push(beam_list * bl, const beam_hyp * h) {
    if (bl->n == bl->cap) {
        const int  ncap = bl->cap ? bl->cap * 2 : 16;
        beam_hyp * na   = (beam_hyp *) realloc(bl->a, sizeof(beam_hyp) * (size_t) ncap);
        if (!na) return 0;
        bl->a   = na;
        bl->cap = ncap;
    }
    bl->a[bl->n++] = *h;
    return 1;
}

static void beam_list_clear(beam_list * bl, beam_pred_pool * pp) {
    for (int i = 0; i < bl->n; ++i) pred_pool_release(pp, bl->a[i].pred_slot);
    bl->n = 0;
}

static float log_add_exp_f(float a, float b) {
    if (a < b) {
        float t = a;
        a       = b;
        b       = t;
    }
    const float d = b - a;
    if (d < -30.0f) return a;
    return a + logf(1.0f + ore_expf(d));
}

static int tok_seq_equal(const beam_tok_node * nodes, int a, int b) {
    while (a >= 0 && b >= 0) {
        if (a == b) return 1;
        if (nodes[a].id != nodes[b].id) return 0;
        a = nodes[a].parent;
        b = nodes[b].parent;
    }
    return a == b;
}

// Beam ranking score in total log-prob units plus optional per-token reward
// (default 0.0f: unbiased pure log-probability without bribing blank frames).
static float beam_norm_score(const beam_hyp * h, float token_reward) {
    return h->score + token_reward * (float) h->n_toks;
}

// Sort descending by beam ranking score, merge identical token sequences
// via logaddexp, and prune to top `beam_width` within `prune_margin` of the leader.
static void beam_prune(beam_list * bl, const beam_tok_node * nodes, beam_pred_pool * pp, int beam_width,
                       float prune_margin, float token_reward) {
    if (bl->n <= 1) return;
    // Insertion sort descending by beam ranking score (lists are small: <= ~40 items).
    for (int i = 1; i < bl->n; ++i) {
        const beam_hyp key    = bl->a[i];
        const float    key_ns = beam_norm_score(&key, token_reward);
        int            j      = i - 1;
        while (j >= 0 && beam_norm_score(&bl->a[j], token_reward) < key_ns) {
            bl->a[j + 1] = bl->a[j];
            --j;
        }
        bl->a[j + 1] = key;
    }
    // Merge identical emitted sequences (exact alignment marginalization).
    int out = 0;
    for (int i = 0; i < bl->n; ++i) {
        int merged = 0;
        for (int j = 0; j < out; ++j) {
            if (bl->a[j].n_toks == bl->a[i].n_toks && bl->a[j].seq_hash == bl->a[i].seq_hash &&
                bl->a[j].bstate == bl->a[i].bstate && tok_seq_equal(nodes, bl->a[j].tail, bl->a[i].tail)) {
                bl->a[j].score = log_add_exp_f(bl->a[j].score, bl->a[i].score);
                // Prefer keeping an already-materialized predictor state over a lazy one.
                if (bl->a[j].pending_tok >= 0 && bl->a[i].pending_tok < 0 && bl->a[i].pred_slot >= 0) {
                    const int old_slot  = bl->a[j].pred_slot;
                    bl->a[j].pred_slot  = bl->a[i].pred_slot;
                    bl->a[j].pending_tok = -1;
                    pred_pool_release(pp, old_slot);
                } else {
                    pred_pool_release(pp, bl->a[i].pred_slot);
                }
                merged = 1;
                break;
            }
        }
        if (!merged) bl->a[out++] = bl->a[i];
    }
    bl->n = out;
    // Re-sort after merging (a merged runner-up can overtake the leader).
    for (int i = 1; i < bl->n; ++i) {
        const beam_hyp key    = bl->a[i];
        const float    key_ns = beam_norm_score(&key, token_reward);
        int            j      = i - 1;
        while (j >= 0 && beam_norm_score(&bl->a[j], token_reward) < key_ns) {
            bl->a[j + 1] = bl->a[j];
            --j;
        }
        bl->a[j + 1] = key;
    }
    const float leader_ns = beam_norm_score(&bl->a[0], token_reward);
    const float cutoff    = leader_ns - prune_margin;
    int         keep        = 0;
    while (keep < bl->n && keep < beam_width && beam_norm_score(&bl->a[keep], token_reward) >= cutoff) ++keep;
    if (keep < 1) keep = 1;
    for (int i = keep; i < bl->n; ++i) pred_pool_release(pp, bl->a[i].pred_slot);
    bl->n = keep;
}

static float log_sum_exp_with_max(const float * v, int n, float mx) {
    double sum = 0.0;
    for (int i = 0; i < n; ++i) {
        const float d = v[i] - mx;
        if (d > -14.0f) sum += (double) ore_expf(d);
    }
    return mx + (float) log(sum);
}

typedef struct {
    const ore_kernels * k;
    const ore_dec_mat * w;
    const float *       x[8];
    const int8_t *      xq[8];
    const float *       xd[8];
    float *             y[8];
    int                 n_vec;
    int                 cols;
} gemv_batch_ctx;

static void job_gemv_batch(void * v, int b, int e, int thread) {
    gemv_batch_ctx * c = (gemv_batch_ctx *) v;
    (void) thread;
    const size_t rstride = c->w->q80 ? (size_t) (c->cols / ORE_Q80_BLOCK) * ORE_Q80_BYTES : (size_t) c->cols;
    if (c->w->q80) {
        float * yptrs[8];
        for (int vi = 0; vi < c->n_vec; ++vi) yptrs[vi] = c->y[vi] + b;
        c->k->gemv_q80_nvec(c->w->q80 + (size_t) b * rstride, e - b, c->cols, c->n_vec, c->xq, c->xd, yptrs);
    } else {
        // Tile 32 rows at a time so all FP32 vectors hit L1 cache.
        for (int r = b; r < e; r += 32) {
            const int nr = ORE_MIN(32, e - r);
            for (int vi = 0; vi < c->n_vec; ++vi) {
                c->k->gemv_f32(c->w->f32 + (size_t) r * rstride, nr, c->cols, c->x[vi], c->y[vi] + r);
            }
        }
    }
}

static void gemv_mat_batch(struct ore_session * s, const ore_dec_mat * w, int rows, int cols, int n_vec,
                           const float * const * xs, float * const * ys) {
    if (n_vec <= 1) {
        if (n_vec == 1) gemv_mat(s, w, rows, cols, xs[0], ys[0]);
        return;
    }
    int8_t  stack_xq[8][2048];
    float   stack_xd[8][64];
    gemv_batch_ctx c = { s->k, w, { 0 }, { 0 }, { 0 }, { 0 }, n_vec, cols };
    int     use_heap = w->q80 && cols > 2048;
    int8_t * hxq     = use_heap ? (int8_t *) malloc((size_t) n_vec * (size_t) cols) : NULL;
    float *  hxd     = use_heap ? (float *) malloc((size_t) n_vec * (size_t) (cols / 32) * sizeof(float)) : NULL;
    if (use_heap && (!hxq || !hxd)) {
        free(hxq);
        free(hxd);
        for (int vi = 0; vi < n_vec; ++vi) gemv_mat(s, w, rows, cols, xs[vi], ys[vi]);
        return;
    }
    for (int vi = 0; vi < n_vec; ++vi) {
        c.x[vi] = xs[vi];
        c.y[vi] = ys[vi];
        if (w->q80) {
            int8_t * xq = use_heap ? hxq + (size_t) vi * (size_t) cols : stack_xq[vi];
            float *  xd = use_heap ? hxd + (size_t) vi * (size_t) (cols / 32) : stack_xd[vi];
            ore_quantize_vec_q80(xs[vi], cols, xq, xd);
            c.xq[vi] = xq;
            c.xd[vi] = xd;
        }
    }
    if (rows >= 2048 && s->n_threads > 1) {
        ore_parallel_for(s->pool, rows, 512, job_gemv_batch, &c);
    } else {
        job_gemv_batch(&c, 0, rows, 0);
    }
    free(hxq);
    free(hxd);
}

typedef struct {
    const ore_kernels * k;
    const ore_dec_mat * w0;
    const ore_dec_mat * w1;
    const float *       x0[8];
    const float *       x1[8];
    const int8_t *      xq0[8];
    const float *       xd0[8];
    const int8_t *      xq1[8];
    const float *       xd1[8];
    float *             y0[8];
    float *             y1[8];
    int                 n_vec;
    int                 rows;
    int                 cols;
} gemv_pair_batch_ctx;

static void job_gemv_pair_batch(void * v, int b, int e, int thread) {
    gemv_pair_batch_ctx * c = (gemv_pair_batch_ctx *) v;
    (void) thread;
    const int rows = c->rows;
    if (b < rows) {
        const int e0 = e < rows ? e : rows;
        if (c->w0->q80) {
            const size_t rstride = (size_t) (c->cols / ORE_Q80_BLOCK) * ORE_Q80_BYTES;
            float *      yp[8];
            for (int vi = 0; vi < c->n_vec; ++vi) yp[vi] = c->y0[vi] + b;
            c->k->gemv_q80_nvec(c->w0->q80 + (size_t) b * rstride, e0 - b, c->cols, c->n_vec, c->xq0, c->xd0, yp);
        } else {
            for (int vi = 0; vi < c->n_vec; ++vi) {
                c->k->gemv_f32(c->w0->f32 + (size_t) b * c->cols, e0 - b, c->cols, c->x0[vi], c->y0[vi] + b);
            }
        }
    }
    if (e > rows) {
        const int b1 = (b > rows ? b : rows) - rows;
        const int e1 = e - rows;
        if (c->w1->q80) {
            const size_t rstride = (size_t) (c->cols / ORE_Q80_BLOCK) * ORE_Q80_BYTES;
            float *      yp[8];
            for (int vi = 0; vi < c->n_vec; ++vi) yp[vi] = c->y1[vi] + b1;
            c->k->gemv_q80_nvec(c->w1->q80 + (size_t) b1 * rstride, e1 - b1, c->cols, c->n_vec, c->xq1, c->xd1, yp);
        } else {
            for (int vi = 0; vi < c->n_vec; ++vi) {
                c->k->gemv_f32(c->w1->f32 + (size_t) b1 * c->cols, e1 - b1, c->cols, c->x1[vi], c->y1[vi] + b1);
            }
        }
    }
}

// Batched paired GEMV for LSTM Wx*x + Wh*h across `n_vec` hypotheses in one
// parallel dispatch using fused multi-vector `gemv_q80_nvec`.
static void gemv_mat_pair_batch(struct ore_session * s, const ore_dec_mat * w0, const float * const * xs0,
                                float * const * ys0, const ore_dec_mat * w1, const float * const * xs1,
                                float * const * ys1, int rows, int cols, int n_vec) {
    if (n_vec <= 1) {
        if (n_vec == 1) gemv_mat_pair(s, w0, xs0[0], ys0[0], w1, xs1[0], ys1[0], rows, cols);
        return;
    }
    int8_t stack_xq0[8][2048], stack_xq1[8][2048];
    float  stack_xd0[8][64], stack_xd1[8][64];
    const int use_heap0 = w0->q80 && cols > 2048;
    const int use_heap1 = w1->q80 && cols > 2048;
    int8_t * hxq0 = use_heap0 ? (int8_t *) malloc((size_t) n_vec * (size_t) cols) : NULL;
    float *  hxd0 = use_heap0 ? (float *) malloc((size_t) n_vec * (size_t) (cols / 32) * sizeof(float)) : NULL;
    int8_t * hxq1 = use_heap1 ? (int8_t *) malloc((size_t) n_vec * (size_t) cols) : NULL;
    float *  hxd1 = use_heap1 ? (float *) malloc((size_t) n_vec * (size_t) (cols / 32) * sizeof(float)) : NULL;
    if ((use_heap0 && (!hxq0 || !hxd0)) || (use_heap1 && (!hxq1 || !hxd1))) {
        free(hxq0); free(hxd0); free(hxq1); free(hxd1);
        for (int vi = 0; vi < n_vec; ++vi) gemv_mat_pair(s, w0, xs0[vi], ys0[vi], w1, xs1[vi], ys1[vi], rows, cols);
        return;
    }
    gemv_pair_batch_ctx c;
    memset(&c, 0, sizeof(c));
    c.k     = s->k;
    c.w0    = w0;
    c.w1    = w1;
    c.n_vec = n_vec;
    c.rows  = rows;
    c.cols  = cols;
    for (int vi = 0; vi < n_vec; ++vi) {
        c.x0[vi] = xs0[vi];
        c.y0[vi] = ys0[vi];
        c.x1[vi] = xs1[vi];
        c.y1[vi] = ys1[vi];
        if (w0->q80) {
            int8_t * xq = use_heap0 ? hxq0 + (size_t) vi * (size_t) cols : stack_xq0[vi];
            float *  xd = use_heap0 ? hxd0 + (size_t) vi * (size_t) (cols / 32) : stack_xd0[vi];
            ore_quantize_vec_q80(xs0[vi], cols, xq, xd);
            c.xq0[vi] = xq;
            c.xd0[vi] = xd;
        }
        if (w1->q80) {
            int8_t * xq = use_heap1 ? hxq1 + (size_t) vi * (size_t) cols : stack_xq1[vi];
            float *  xd = use_heap1 ? hxd1 + (size_t) vi * (size_t) (cols / 32) : stack_xd1[vi];
            ore_quantize_vec_q80(xs1[vi], cols, xq, xd);
            c.xq1[vi] = xq;
            c.xd1[vi] = xd;
        }
    }
    if (2 * rows >= 2048 && s->n_threads > 1) {
        ore_parallel_for(s->pool, 2 * rows, 512, job_gemv_pair_batch, &c);
    } else {
        job_gemv_pair_batch(&c, 0, 2 * rows, 0);
    }
    free(hxq0); free(hxd0); free(hxq1); free(hxd1);
}

// Runs `n_vec` (1..8) LSTM predictor steps together so each layer's Q8_0 weight
// matrices (lstm_wx, lstm_wh, pred_w) are loaded once across all surviving beams.
static void predictor_step_batch(struct ore_session * s, int n_vec, const float * const * prev_hcs,
                                 const int * tokens, float * const * next_hcs, float * const * pred_ps,
                                 float * b_xin, float * b_ga, float * b_re) {
    if (n_vec <= 0) return;
    if (n_vec == 1) {
        predictor_step(s, prev_hcs[0], tokens[0], next_hcs[0], pred_ps[0], b_xin, b_ga, b_re);
        return;
    }
    const struct ore_model * m = s->m;
    const int                H = m->pred_hidden, L = m->pred_layers, JH = m->joint_hidden;
    const float *            in_ptrs[8];
    float *                  ga_ptrs[8];
    float *                  re_ptrs[8];
    for (int vi = 0; vi < n_vec; ++vi) {
        float * x = b_xin + (size_t) vi * H;
        if (tokens[vi] < 0) {
            memset(x, 0, sizeof(float) * (size_t) H);
        } else {
            embed_row(&m->embed, tokens[vi], H, x);
        }
        in_ptrs[vi] = x;
        ga_ptrs[vi] = b_ga + (size_t) vi * 4 * H;
        re_ptrs[vi] = b_re + (size_t) vi * 4 * H;
    }
    for (int l = 0; l < L; ++l) {
        const float * hp_ptrs[8];
        for (int vi = 0; vi < n_vec; ++vi) hp_ptrs[vi] = prev_hcs[vi] + (size_t) (2 * l) * H;
        gemv_mat_pair_batch(s, &m->lstm_wx[l], in_ptrs, ga_ptrs, &m->lstm_wh[l], hp_ptrs, re_ptrs, 4 * H, H, n_vec);
        const float * b = m->lstm_b + (size_t) l * 4 * H;
        for (int vi = 0; vi < n_vec; ++vi) {
            const float * cp = prev_hcs[vi] + (size_t) (2 * l + 1) * H;
            float *       hn = next_hcs[vi] + (size_t) (2 * l) * H;
            float *       cn = next_hcs[vi] + (size_t) (2 * l + 1) * H;
            float *       ga = ga_ptrs[vi];
            const float * re = re_ptrs[vi];
            for (int i = 0; i < 4 * H; ++i) ga[i] = (ga[i] + re[i]) + b[i];
            for (int i = 0; i < H; ++i) {
                const float ig = 1.f / (1.f + ore_expf(-ga[i]));
                const float fg = 1.f / (1.f + ore_expf(-ga[H + i]));
                const float gg = (float) tanh((double) ga[2 * H + i]);
                const float og = 1.f / (1.f + ore_expf(-ga[3 * H + i]));
                const float c_ = fg * cp[i] + ig * gg;
                cn[i]          = c_;
                hn[i]          = og * (float) tanh((double) c_);
            }
            in_ptrs[vi] = hn;
        }
    }
    gemv_mat_batch(s, &m->pred_w, JH, H, n_vec, in_ptrs, pred_ps);
    for (int vi = 0; vi < n_vec; ++vi) {
        for (int i = 0; i < JH; ++i) pred_ps[vi][i] = pred_ps[vi][i] + m->pred_b[i];
    }
}

typedef struct {
    int bi0;
    int bi1;
} boost_span;

static int ore_decode_beam(struct ore_session * s, const float * proj, int T, int beam_width,
                           const struct ore_trie * bo, int step1_before_first, float first_blank_bias,
                           int * out_overrides, boost_span * out_spans, int max_spans, int * out_n_spans) {
    const struct ore_model * m     = s->m;
    ore_dec *                d     = &s->dec;
    const int                H     = m->pred_hidden, L = m->pred_layers, JH = m->joint_hidden;
    const int                NT    = m->n_token_cls, blank = m->blank_id, ND = m->n_dur;
    float *                  boost = d->boosted.p;
    float *                  ga    = d->gates.p;
    float *                  re    = d->recur.p;
    float *                  xin   = d->x.p;

    d->n_raw = 0;
    if (out_n_spans) *out_n_spans = 0;

    int max_dur  = 1;
    int dur1_idx = -1;
    for (int i = 0; i < ND; ++i) {
        if (m->durations[i] > max_dur) max_dur = m->durations[i];
        if (m->durations[i] == 1 && dur1_idx < 0) dur1_idx = i;
    }
    const int ring = max_dur + 1;

    beam_pred_pool pp = { 0 };
    pp.hc_dim         = (size_t) 2 * L * H;
    pp.jh_dim         = (size_t) JH;

    pred_trans_cache pcache;
    pred_cache_init(&pcache);

    beam_list * buckets = (beam_list *) calloc((size_t) ring, sizeof(beam_list));
    beam_list   active  = { 0 };
    beam_list   nxt_sf  = { 0 };
    beam_list   done    = { 0 };
    int         tn_n = 0, tn_cap = 256;
    beam_tok_node * nodes = (beam_tok_node *) malloc(sizeof(beam_tok_node) * (size_t) tn_cap);
    float *         z_hc  = (float *) calloc(pp.hc_dim, sizeof(float));
    float *         b_act = (float *) malloc(sizeof(float) * (size_t) beam_width * (size_t) JH);
    float *         b_log = (float *) malloc(sizeof(float) * (size_t) beam_width * (size_t) m->joint_n);
    float *         b_xin = (float *) malloc(sizeof(float) * (size_t) beam_width * (size_t) H);
    float *         b_ga  = (float *) malloc(sizeof(float) * (size_t) beam_width * (size_t) 4 * (size_t) H);
    float *         b_re  = (float *) malloc(sizeof(float) * (size_t) beam_width * (size_t) 4 * (size_t) H);
    int             ok    = buckets != NULL && nodes != NULL && z_hc != NULL && b_act != NULL && b_log != NULL &&
                            b_xin != NULL && b_ga != NULL && b_re != NULL;

    int root_slot = ok ? pred_pool_alloc(&pp) : -1;
    if (root_slot < 0) ok = 0;
    if (ok) {
        predictor_step(s, z_hc, -1, pp.hc + (size_t) root_slot * pp.hc_dim,
                       pp.proj + (size_t) root_slot * pp.jh_dim, xin, ga, re);
        beam_hyp h0 = { 0.0f, 14695981039346656037ULL, -1, 0, root_slot, -1, 0, 0, 0, 0, -2.5f };
        if (!beam_list_push(&buckets[0], &h0)) {
            pred_pool_release(&pp, root_slot);
            ok = 0;
        }
    }

    const int          max_sym        = m->max_symbols > 0 ? m->max_symbols : 10;
    const float        beam_prune_m   = 6.5f;
    const float        tok_prune_m    = 5.5f;
    const float        dur_prune_m    = 1.8f;
    const ore_bpe_lm * lm             = s->bpe_lm;
    const float        lm_lam         = (lm != NULL && s->lm_weight > 0.0f) ? s->lm_weight : 0.0f;
    const float        lm_bonus       = s->lm_token_bonus;
    const int          use_lm         = (lm_lam > 0.0f);
    const int          lm_bos         = use_lm ? ore_bpe_lm_bos_id(lm) : -1;
    const uint32_t     lm_script_mask = use_lm ? ore_bpe_lm_script_mask(lm) : 0u;

    for (int step = 0; ok && step < T; ++step) {
        if ((step & 7) == 0 && s->abort_fn && s->abort_fn(s->abort_user)) {
            ok = 0;
            break;
        }
        const int bidx = step % ring;
        // Transfer bucket[bidx] into active.
        beam_list tmp = active;
        active        = buckets[bidx];
        buckets[bidx] = tmp;
        buckets[bidx].n = 0;

        const float * ep = proj + (size_t) step * JH;

        for (int round = 0; ok && active.n > 0 && round <= max_sym; ++round) {
            beam_prune(&active, nodes, &pp, beam_width, beam_prune_m, s->token_reward);
            nxt_sf.n = 0;

            // Lazily materialize predictor states ONLY for surviving beams (deduplicated
            // against the 16-entry transition cache and batched through gemv_q80_nvec).
            {
                int      mat_parent_slot[8];
                uint64_t mat_parent_gen[8];
                int      mat_tok[8];
                int      mat_child_slot[8];
                int      hyp_mat_idx[8];
                int      n_mat = 0;
                for (int hi = 0; ok && hi < active.n; ++hi) {
                    hyp_mat_idx[hi] = -1;
                    if (active.a[hi].pending_tok < 0) continue;
                    const int      ps   = active.a[hi].pred_slot;
                    const uint64_t pgen = pp.gen[ps];
                    const int      tok  = active.a[hi].pending_tok;
                    const int      hit  = pred_cache_find(&pcache, pgen, tok);
                    if (hit >= 0) {
                        pred_pool_retain(&pp, hit);
                        pred_pool_release(&pp, ps);
                        active.a[hi].pred_slot   = hit;
                        active.a[hi].pending_tok = -1;
                        continue;
                    }
                    int mi = -1;
                    for (int k = 0; k < n_mat; ++k) {
                        if (mat_parent_slot[k] == ps && mat_tok[k] == tok) {
                            mi = k;
                            break;
                        }
                    }
                    if (mi < 0) {
                        const int cslot = pred_pool_alloc(&pp);
                        if (cslot < 0) {
                            ok = 0;
                            break;
                        }
                        mi                  = n_mat++;
                        mat_parent_slot[mi] = ps;
                        mat_parent_gen[mi]  = pgen;
                        mat_tok[mi]         = tok;
                        mat_child_slot[mi]  = cslot;
                    }
                    hyp_mat_idx[hi] = mi;
                }
                if (ok && n_mat > 0) {
                    const float * prev_hcs[8];
                    float *       next_hcs[8];
                    float *       pred_ps[8];
#if defined(_MSC_VER) && defined(_M_X64) && !defined(__clang__)
                    // MSVC emits AVX-512 VPMULLQ for these three slot offsets
                    // even on baseline x64. Keep the eight pointer sets scalar.
#pragma loop(no_vector)
#endif
                    for (int mi = 0; mi < n_mat; ++mi) {
                        prev_hcs[mi] = pp.hc + (size_t) mat_parent_slot[mi] * pp.hc_dim;
                        next_hcs[mi] = pp.hc + (size_t) mat_child_slot[mi] * pp.hc_dim;
                        pred_ps[mi]  = pp.proj + (size_t) mat_child_slot[mi] * pp.jh_dim;
                    }
                    predictor_step_batch(s, n_mat, prev_hcs, mat_tok, next_hcs, pred_ps, b_xin, b_ga, b_re);
                    for (int mi = 0; mi < n_mat; ++mi) {
                        pred_cache_put(&pcache, &pp, mat_parent_gen[mi], mat_tok[mi], mat_child_slot[mi]);
                    }
                    for (int hi = 0; hi < active.n; ++hi) {
                        const int mi = hyp_mat_idx[hi];
                        if (mi < 0) continue;
                        const int cslot = mat_child_slot[mi];
                        const int old_s = active.a[hi].pred_slot;
                        pred_pool_retain(&pp, cslot);
                        pred_pool_release(&pp, old_s);
                        active.a[hi].pred_slot   = cslot;
                        active.a[hi].pending_tok = -1;
                    }
                }
                for (int mi = 0; mi < n_mat; ++mi) pred_pool_release(&pp, mat_child_slot[mi]);
                if (!ok) break;
            }

            // Batch out_w over unique pred_slots in active using fused gemv_q80_nvec.
            int           uniq_slot[8];
            int           hyp_to_uniq[8];
            const float * act_ptrs[8];
            float *       log_ptrs[8];
            float         uniq_best_nb[8];
            int           uniq_best_nb_id[8];
            float         uniq_lse_raw[8];
            float         uniq_lse_dur[8];
            int           uniq_d_idx[8][2];
            float         uniq_d_val[8][2];
            int           n_uniq = 0;
            for (int hi = 0; hi < active.n; ++hi) {
                const int ps = active.a[hi].pred_slot;
                int       ui = -1;
                for (int u = 0; u < n_uniq; ++u) {
                    if (uniq_slot[u] == ps) {
                        ui = u;
                        break;
                    }
                }
                if (ui < 0) {
                    ui                = n_uniq++;
                    uniq_slot[ui]     = ps;
                    float *       ap  = b_act + (size_t) ui * JH;
                    const float * ppj = pp.proj + (size_t) ps * pp.jh_dim;
                    for (int i = 0; i < JH; ++i) {
                        const float summed = ep[i] + ppj[i];
                        ap[i]              = summed > 0.f ? summed : 0.f;
                    }
                    act_ptrs[ui] = ap;
                    log_ptrs[ui] = b_log + (size_t) ui * m->joint_n;
                }
                hyp_to_uniq[hi] = ui;
            }
            gemv_mat_batch(s, &m->out_w, m->joint_n, JH, n_uniq, act_ptrs, log_ptrs);
            for (int ui = 0; ui < n_uniq; ++ui) {
                float * lg = log_ptrs[ui];
                float   best_raw = -1e30f;
                float   best_nb  = -1e30f;
                int     best_id  = -1;
                for (int i = 0; i < NT; ++i) {
                    const float v = lg[i] + m->out_b[i];
                    lg[i]         = v;
                    if (v > best_raw) best_raw = v;
                    if (i != blank && v > best_nb) {
                        best_nb = v;
                        best_id = i;
                    }
                }
                for (int di = 0; di < ND; ++di) lg[NT + di] = lg[NT + di] + m->out_b[NT + di];
                uniq_best_nb[ui]    = best_nb;
                uniq_best_nb_id[ui] = best_id;
                uniq_lse_raw[ui]    = log_sum_exp_with_max(lg, NT, best_raw);
                uniq_lse_dur[ui]    = s->k->log_sum_exp(lg + NT, ND);
                int   di0 = 0, di1 = -1;
                float dv0 = lg[NT], dv1 = -1e30f;
                for (int di = 1; di < ND; ++di) {
                    const float v = lg[NT + di];
                    if (v > dv0) {
                        dv1 = dv0;
                        di1 = di0;
                        dv0 = v;
                        di0 = di;
                    } else if (v > dv1) {
                        dv1 = v;
                        di1 = di;
                    }
                }
                uniq_d_idx[ui][0] = di0;
                uniq_d_idx[ui][1] = di1;
                uniq_d_val[ui][0] = dv0;
                uniq_d_val[ui][1] = dv1;
            }

            for (int hi = 0; ok && hi < active.n; ++hi) {
                const beam_hyp h          = active.a[hi];
                const int      ui         = hyp_to_uniq[hi];
                float *        hlog       = log_ptrs[ui];
                const float    blank_orig = hlog[blank];
                const float    eff_bias   = s->blank_bias + (h.n_toks == 0 ? first_blank_bias : 0.0f);
                const float    best_nb_raw = uniq_best_nb[ui];
                const int      raw_best_nb = uniq_best_nb_id[ui];
                float          lse_tok     = uniq_lse_raw[ui];
                float          best_raw    = blank_orig > best_nb_raw ? blank_orig : best_nb_raw;
                if (eff_bias != 0.0f) {
                    hlog[blank] = blank_orig - eff_bias;
                    best_raw    = hlog[blank] > best_nb_raw ? hlog[blank] : best_nb_raw;
                    lse_tok     = log_sum_exp_with_max(hlog, NT, best_raw);
                }

                const float lse_dur = uniq_lse_dur[ui];
                const int   d_idx0  = uniq_d_idx[ui][0];
                const int   d_idx1  = uniq_d_idx[ui][1];
                const float d_val0  = uniq_d_val[ui][0];
                const float d_val1  = uniq_d_val[ui][1];
                const int   d_idx[2] = { d_idx0, d_idx1 };
                const float d_val[2] = { d_val0, d_val1 };
                const int   n_dkeep = (d_idx1 >= 0 && (d_val0 - d_val1) <= dur_prune_m) ? 2 : 1;
                const float raw_floor = best_raw - tok_prune_m;

                // 1. Blank transitions (advance at least 1 frame, reuse pred_slot).
                const float blank_lp    = hlog[blank] - lse_tok;
                const int   blank_won   = (hlog[blank] >= best_nb_raw);
                const int   force_step1 = (step1_before_first && h.n_toks == 0);
                {
                    const int   di      = d_idx0;
                    const int   raw_dur = m->durations[di];
                    const int   clamped = (!blank_won || force_step1 || raw_dur == 0);
                    const int   dur     = clamped ? 1 : raw_dur;
                    const float dur_lp  = (clamped && !force_step1 && dur1_idx >= 0)
                                              ? (hlog[NT + dur1_idx] - lse_dur)
                                              : (d_val0 - lse_dur);
                    const float sc      = h.score + blank_lp + dur_lp;
                    beam_hyp    nh      = h;
                    nh.score            = sc;
                    nh.same_frame       = 0;
                    nh.pending_tok      = -1;
                    if (step + dur >= T) {
                        nh.pred_slot = -1;
                        if (!beam_list_push(&done, &nh)) ok = 0;
                    } else {
                        pred_pool_retain(&pp, nh.pred_slot);
                        if (!beam_list_push(&buckets[(step + dur) % ring], &nh)) {
                            pred_pool_release(&pp, nh.pred_slot);
                            ok = 0;
                        }
                    }
                }

                // 2. Non-blank top-K token transitions (only if acoustically plausible).
                // Skip non-blank expansion entirely on high-confidence silence frames
                // (blank > best_nb + 4.0 nats => p(blank) > 98.2%).
                if (!ok || h.same_frame >= max_sym || (blank_won && hlog[blank] - best_nb_raw > 4.0f)) {
                    hlog[blank] = blank_orig;
                    continue;
                }

                // Only let vocabulary boosting steer non-blank tokens when the
                // model is already willing to emit a token (never override blank
                // during silence or steady frames).
                const int     apply_boost = (bo != NULL && best_nb_raw >= hlog[blank] - 0.5f);
                const float * rank_logits = hlog;
                if (apply_boost) {
                    memcpy(boost, hlog, sizeof(float) * (size_t) NT);
                    ore_trie_apply(bo, h.bstate, boost, NT, blank);
                    rank_logits = boost;
                }
                const float lse_rank = apply_boost ? s->k->log_sum_exp(rank_logits, NT) : lse_tok;

                const int k_cand = use_lm ? ORE_MIN(ORE_MAX(beam_width * 2, 8), 16) : beam_width;
                int       cand_id[16];
                float     cand_sc[16];
                float     cand_lp[16];
                float     cand_lp10[16];
                int       cand_have_lp10 = 0;
                int       n_cand         = 0;
                for (int k = 0; k < NT; ++k) {
                    if (k == blank) continue;
                    const float v = rank_logits[k];
                    if (hlog[k] < raw_floor && v < raw_floor) continue;
                    if (n_cand < k_cand || v > cand_sc[n_cand - 1]) {
                        int pos = n_cand < k_cand ? n_cand++ : k_cand - 1;
                        while (pos > 0 && cand_sc[pos - 1] < v) {
                            cand_sc[pos] = cand_sc[pos - 1];
                            cand_id[pos] = cand_id[pos - 1];
                            --pos;
                        }
                        cand_sc[pos] = v;
                        cand_id[pos] = k;
                    }
                }

                // Mass-preserving non-blank LM re-ranking with dynamic per-hypothesis
                // script + perplexity gating (mutes EN/RU/EL LM immediately on non-LM
                // diacritic/Cyrillic scripts and diacritic-free OOD Latin while
                // re-arming instantaneously on covered RU/EL code-switches).
                int n_top = n_cand;
                int lm_h1 = -1;
                int lm_h2 = lm_bos;
                for (int ci = 0; ci < n_cand; ++ci) cand_lp[ci] = cand_sc[ci] - lse_rank;
                if (use_lm && n_cand > 0) {
                    if (h.tail >= 0) {
                        lm_h2 = nodes[h.tail].id;
                        lm_h1 = nodes[h.tail].parent >= 0 ? nodes[nodes[h.tail].parent].id : lm_bos;
                    }
                    const uint8_t top_sc =
                        (m->vocab.tok_script && cand_id[0] >= 0 && cand_id[0] < m->vocab.n_tokens)
                            ? m->vocab.tok_script[cand_id[0]]
                            : ORE_SCRIPT_NEUTRAL;
                    float eff_lam = lm_lam;
                    if (top_sc == ORE_SCRIPT_OTHER_NON_LM) {
                        if (!(lm_script_mask & (1u << 3))) eff_lam = 0.0f;
                    } else if (top_sc == ORE_SCRIPT_CYR_RU) {
                        if (!(lm_script_mask & (1u << 1))) eff_lam = 0.0f;
                    } else if (top_sc == ORE_SCRIPT_GREEK) {
                        if (!(lm_script_mask & (1u << 2))) eff_lam = 0.0f;
                    } else {
                        if (h.other_script_ttl > 0) {
                            eff_lam = 0.0f;
                        } else if (top_sc == ORE_SCRIPT_LATIN_ASCII &&
                                   (!(lm_script_mask & (1u << 0)) ||
                                    (h.ascii_tok_cnt >= 3 && h.ascii_lm_ema < -4.2f))) {
                            eff_lam = 0.0f;
                        }
                    }
                    if (eff_lam > 0.0f) {
                        const float lse_raw = s->k->log_sum_exp(cand_lp, n_cand);
                        for (int ci = 0; ci < n_cand; ++ci) {
                            const float lp10 = ore_bpe_lm_log10_prob(lm, lm_h1, lm_h2, cand_id[ci]);
                            cand_lp10[ci]    = lp10;
                            cand_lp[ci] += eff_lam * (float) ((double) lp10 * 2.3025850929940459);
                        }
                        cand_have_lp10        = 1;
                        const float lse_fused = s->k->log_sum_exp(cand_lp, n_cand);
                        const float shift     = lse_raw - lse_fused + lm_bonus;
                        for (int ci = 0; ci < n_cand; ++ci) cand_lp[ci] += shift;
                        for (int i = 1; i < n_cand; ++i) {
                            const float klp  = cand_lp[i];
                            const float ksc  = cand_sc[i];
                            const float kl10 = cand_lp10[i];
                            const int   kid  = cand_id[i];
                            int         j    = i - 1;
                            while (j >= 0 && cand_lp[j] < klp) {
                                cand_lp[j + 1]   = cand_lp[j];
                                cand_sc[j + 1]   = cand_sc[j];
                                cand_lp10[j + 1] = cand_lp10[j];
                                cand_id[j + 1]   = cand_id[j];
                                --j;
                            }
                            cand_lp[j + 1]   = klp;
                            cand_sc[j + 1]   = ksc;
                            cand_lp10[j + 1] = kl10;
                            cand_id[j + 1]   = kid;
                        }
                    }
                    if (n_top > beam_width) n_top = beam_width;
                }

                // Reuse precomputed unbiased log-sum-exp for reported token confidence.
                const float lse_conf = uniq_lse_raw[ui];
                hlog[blank]          = blank_orig;
                float best_latin     = NAN;

                for (int ti = 0; ok && ti < n_top; ++ti) {
                    const int      tok      = cand_id[ti];
                    const float    tok_lp   = cand_lp[ti];
                    const float    raw_conf = ore_expf(hlog[tok] - lse_conf);
                    const float    latin    = s->spelling ? short_of_latin(m, hlog, tok, &best_latin) : 0.f;
                    const int      nbstate  = bo ? ore_trie_next(bo, h.bstate, tok, NULL) : 0;
                    const uint8_t  did_ov   = (uint8_t) (apply_boost && tok != raw_best_nb && cand_sc[ti] > hlog[tok]);
                    const uint64_t nhash    = (h.seq_hash ^ (uint64_t) (tok + 1)) * 1099511628211ULL;

                    uint8_t n_ttl = h.other_script_ttl;
                    uint8_t n_cnt = h.ascii_tok_cnt;
                    float   n_ema = h.ascii_lm_ema;
                    if (use_lm && m->vocab.tok_script && tok >= 0 && tok < m->vocab.n_tokens) {
                        const uint8_t sc = m->vocab.tok_script[tok];
                        if (sc == ORE_SCRIPT_OTHER_NON_LM) {
                            n_ttl = 6;
                            n_cnt = 0;
                            n_ema = -2.5f;
                        } else if (sc == ORE_SCRIPT_CYR_RU || sc == ORE_SCRIPT_GREEK) {
                            n_ttl = 0;
                            n_cnt = 0;
                            n_ema = -2.5f;
                        } else if (sc == ORE_SCRIPT_LATIN_ASCII) {
                            if (n_ttl > 0) --n_ttl;
                            const float lp10 =
                                cand_have_lp10 ? cand_lp10[ti] : ore_bpe_lm_log10_prob(lm, lm_h1, lm_h2, tok);
                            n_ema = 0.7f * n_ema + 0.3f * lp10;
                            n_cnt = (uint8_t) (n_cnt < 16 ? n_cnt + 1 : 16);
                        }
                    }

                    // Defer predictor_step until this hypothesis actually survives beam_prune.
                    for (int di_k = 0; ok && di_k < n_dkeep; ++di_k) {
                        const int   di  = d_idx[di_k];
                        const int   dur = m->durations[di];
                        const float sc  = h.score + tok_lp + (d_val[di_k] - lse_dur);

                        if (tn_n == tn_cap) {
                            const int       ncap = tn_cap * 2;
                            beam_tok_node * nn   = (beam_tok_node *) realloc(nodes, sizeof(beam_tok_node) * (size_t) ncap);
                            if (!nn) {
                                ok = 0;
                                break;
                            }
                            nodes  = nn;
                            tn_cap = ncap;
                        }
                        const int nid           = tn_n++;
                        nodes[nid].parent       = h.tail;
                        nodes[nid].id           = tok;
                        nodes[nid].conf         = raw_conf;
                        nodes[nid].step         = step;
                        nodes[nid].duration     = dur;
                        nodes[nid].latin        = latin;
                        nodes[nid].did_override = did_ov;

                        beam_hyp nh = { sc, nhash, nid, h.n_toks + 1, -1, -1, nbstate, 0, n_ttl, n_cnt, n_ema };
                        if (dur == 0) {
                            nh.same_frame  = h.same_frame + 1;
                            nh.pred_slot   = h.pred_slot;
                            nh.pending_tok = tok;
                            pred_pool_retain(&pp, h.pred_slot);
                            if (!beam_list_push(&nxt_sf, &nh)) {
                                pred_pool_release(&pp, h.pred_slot);
                                ok = 0;
                            }
                        } else if (step + dur >= T) {
                            nh.pred_slot   = -1;
                            nh.pending_tok = -1;
                            if (!beam_list_push(&done, &nh)) ok = 0;
                        } else {
                            nh.pred_slot   = h.pred_slot;
                            nh.pending_tok = tok;
                            pred_pool_retain(&pp, h.pred_slot);
                            if (!beam_list_push(&buckets[(step + dur) % ring], &nh)) {
                                pred_pool_release(&pp, h.pred_slot);
                                ok = 0;
                            }
                        }
                    }
                }
            }
            beam_list_clear(&active, &pp);
            beam_list sw = active;
            active       = nxt_sf;
            nxt_sf       = sw;
        }
        beam_list_clear(&active, &pp);
    }

    if (ok) {
        // Any remaining hypotheses in future ring slots (none should remain for step < T,
        // except T itself if mapped) are already in `done`. Pick the best finished path.
        beam_prune(&done, nodes, &pp, beam_width, 1e30f, s->token_reward);
        if (done.n > 0) {
            const beam_hyp best = done.a[0];
            if (best.n_toks > 0) {
                // A blank winner must not erase the overrides that sent a
                // stalled greedy reading here. Check it against plain greedy.
                if (out_overrides) *out_overrides = 0;
                int * seq = (int *) malloc(sizeof(int) * (size_t) best.n_toks);
                if (!seq) {
                    ok = 0;
                } else {
                    int k = best.n_toks - 1;
                    for (int cur = best.tail; cur >= 0 && k >= 0; cur = nodes[cur].parent) seq[k--] = cur;
                    int bstate      = 0;
                    int override_in = 0;
                    for (int i = 0; ok && i < best.n_toks; ++i) {
                        const beam_tok_node * tn = &nodes[seq[i]];
                        if (!push_token(d, tn->id, tn->conf, tn->step, tn->duration)) {
                            ok = 0;
                            break;
                        }
                        d->raw[d->n_raw - 1].latin = tn->latin;
                        if (tn->did_override && out_overrides) ++(*out_overrides);
                        if (bo) {
                            const int next_bs = ore_trie_next(bo, bstate, tn->id, NULL);
                            if (next_bs == 0) {
                                override_in = 0;
                            } else {
                                if (bstate == 0 ||
                                    ore_trie_state_depth(bo, next_bs) <= ore_trie_state_depth(bo, bstate)) {
                                    override_in = tn->did_override;
                                } else if (tn->did_override) {
                                    override_in = 1;
                                }
                                if (ore_trie_state_is_end(bo, next_bs) && override_in && out_spans && out_n_spans &&
                                    *out_n_spans < max_spans) {
                                    const int depth = ore_trie_state_depth(bo, next_bs);
                                    const int bi1   = d->n_raw;
                                    const int bi0   = bi1 >= depth ? bi1 - depth : 0;
                                    out_spans[(*out_n_spans)++] = (boost_span) { bi0, bi1 };
                                }
                            }
                            bstate = next_bs;
                        }
                    }
                    free(seq);
                }
            }
        }
    }

    if (buckets) {
        for (int i = 0; i < ring; ++i) {
            beam_list_clear(&buckets[i], &pp);
            free(buckets[i].a);
        }
        free(buckets);
    }
    beam_list_clear(&active, &pp);
    beam_list_clear(&nxt_sf, &pp);
    beam_list_clear(&done, &pp);
    pred_cache_clear(&pcache, &pp);
    free(active.a);
    free(nxt_sf.a);
    free(done.a);
    pred_pool_free(&pp);
    free(nodes);
    free(z_hc);
    free(b_act);
    free(b_log);
    free(b_xin);
    free(b_ga);
    free(b_re);
    return ok;
}

// ---- TDT span acoustic scoring (forced forward alignment) -----------------------

typedef struct {
    const ore_kernels * k;
    const uint8_t *     w;
    int                 n_in;
    const ore_qact *    x;
    float *             y;
    size_t              ystride;
} span_gemm_q80_ctx;

static void job_span_gemm_q80(void * v, int b, int e, int thread) {
    const span_gemm_q80_ctx * c = (const span_gemm_q80_ctx *) v;
    (void) thread;
    c->k->gemm_q80(c->w, c->n_in, b, e, c->x, c->y, c->ystride);
}

// How sure the model is of a text in a stretch of frames is asked several times
// in a row: of what it wrote, of what another recognizer heard, with a capital,
// without the comma. Those texts begin alike, and up to where they part the
// joint would be asked the same again. So its answers are kept in columns, one
// for each beginning, until the question is about other frames or stands after
// other words.
//
// A column holds, one after the other: the predictor's state behind the
// beginning, its projection, and for every frame a row of
//   0          the sum over all pieces (as a logarithm), to divide by
//   1          the probability of the blank
//   2          that of the column's own last piece in the column it comes from
//   3...       those of the durations
enum { SPAN_SUM, SPAN_BLANK, SPAN_PIECE, SPAN_DUR };
enum { SPAN_ROW_KNOWN = 1, SPAN_PIECE_KNOWN = 2 };
#define SPAN_COLUMNS 96
#define SPAN_MOST_COLUMNS 1024

typedef struct {
    struct ore_session * s;
    const float *        proj;       // of the first frame
    int                  F;
    size_t               hc_dim;
    size_t               row, column;  // floats
    int                  use_gemm;
    float *              b_act;
    float *              b_log;
} span_columns;

static float * span_state(const span_columns * g, int c) {
    return (float *) g->s->dec.span_val.p + (size_t) c * g->column;
}
static float * span_pred(const span_columns * g, int c) { return span_state(g, c) + g->hc_dim; }
static float * span_row(const span_columns * g, int c, int frame) {
    return span_pred(g, c) + g->s->m->joint_hidden + (size_t) frame * g->row;
}
static uint8_t * span_known(const span_columns * g, int c) {
    return g->s->dec.span_known + (size_t) c * (size_t) g->F;
}

typedef struct {
    const span_columns * g;
    const int *          columns;
    const int *          frames;
} span_rows_ctx;

static void job_span_rows(void * v, int b, int e, int thread) {
    const span_rows_ctx *    c    = (const span_rows_ctx *) v;
    const span_columns *     g    = c->g;
    const struct ore_model * m    = g->s->m;
    const ore_dec *          d    = &g->s->dec;
    const int                NT   = m->n_token_cls, ND = m->n_dur;
    (void) thread;
    for (int k = b; k < e; ++k) {
        const int column = c->columns[k], frame = c->frames[k];
        float *   lg     = g->b_log + (size_t) k * (size_t) m->joint_n;
        for (int i = 0; i < m->joint_n; ++i) lg[i] = lg[i] + m->out_b[i];
        const float lse_tok = g->s->k->log_sum_exp(lg, NT);
        const float lse_dur = g->s->k->log_sum_exp(lg + NT, ND);
        float *     dst     = span_row(g, column, frame);
        dst[SPAN_SUM]       = lse_tok;
        dst[SPAN_BLANK]     = lg[m->blank_id] - lse_tok;
        for (int di = 0; di < ND; ++di) dst[SPAN_DUR + di] = lg[NT + di] - lse_dur;
        for (int next = column + 1; next < d->span_n; ++next) {
            if (d->span_from[2 * next] != column) continue;
            span_row(g, next, frame)[SPAN_PIECE] = lg[d->span_from[2 * next + 1]] - lse_tok;
        }
    }
}

// What the joint's last matrix is given for `nb` pairs of a column and a frame.
static void span_inputs(const span_columns * g, const int * columns, const int * frames, int nb) {
    const int JH = g->s->m->joint_hidden;
    for (int k = 0; k < nb; ++k) {
        const float * ep  = g->proj + (size_t) frames[k] * (size_t) JH;
        const float * ppj = span_pred(g, columns[k]);
        float *       ap  = g->b_act + (size_t) k * (size_t) JH;
        for (int i = 0; i < JH; ++i) {
            const float summed = ep[i] + ppj[i];
            ap[i]              = summed > 0.f ? summed : 0.f;
        }
    }
}

// Asks the joint about up to ORE_FB pairs, the number the kernels take in one
// sweep of the weights.
static int span_ask(const span_columns * g, const int * columns, const int * frames, int nb) {
    struct ore_session *     s  = g->s;
    const struct ore_model * m  = s->m;
    ore_dec *                d  = &s->dec;
    const int                JH = m->joint_hidden;
    span_inputs(g, columns, frames, nb);
    if (g->use_gemm) {
        if (!ore_qact_reserve(&d->span_qact, nb, JH, ORE_Q80_BLOCK)) return 0;
        s->k->quantize_q80(g->b_act, (size_t) JH, 0, ore_frame_blocks(nb), &d->span_qact);
        span_gemm_q80_ctx gc = { s->k, m->out_w.q80, JH, &d->span_qact, g->b_log, (size_t) m->joint_n };
        if (m->joint_n >= 1024 && s->n_threads > 1 && s->pool) {
            ore_parallel_for(s->pool, m->joint_n, 256, job_span_gemm_q80, &gc);
        } else {
            job_span_gemm_q80(&gc, 0, m->joint_n, 0);
        }
    } else {
        for (int k0 = 0; k0 < nb; k0 += 8) {
            const int     n = ORE_MIN(8, nb - k0);
            const float * xs[8];
            float *       ys[8];
#if defined(_MSC_VER) && defined(_M_X64) && !defined(__clang__)
            // MSVC can emit AVX-512 VPMULLQ for these row offsets even in a
            // baseline build. Keep the eight pointer pairs scalar.
#pragma loop(no_vector)
#endif
            for (int k = 0; k < n; ++k) {
                xs[k] = g->b_act + (size_t) (k0 + k) * (size_t) JH;
                ys[k] = g->b_log + (size_t) (k0 + k) * (size_t) m->joint_n;
            }
            gemv_mat_batch(s, &m->out_w, m->joint_n, JH, n, xs, ys);
        }
    }
    span_rows_ctx rc = { g, columns, frames };
    if (nb >= 2 && s->n_threads > 1 && s->pool) {
        ore_parallel_for(s->pool, nb, 1, job_span_rows, &rc);
    } else {
        job_span_rows(&rc, 0, nb, 0);
    }
    // Marked here and not beside the numbers: two threads would share a byte.
    for (int k = 0; k < nb; ++k) {
        span_known(g, columns[k])[frames[k]] |= SPAN_ROW_KNOWN;
        for (int next = columns[k] + 1; next < d->span_n; ++next) {
            if (d->span_from[2 * next] == columns[k]) span_known(g, next)[frames[k]] |= SPAN_PIECE_KNOWN;
        }
    }
    return 1;
}

// A new text goes on from a beginning whose rows are known: only its next piece
// is missing there, one line of the weights instead of all of them.
static int span_ask_piece(const span_columns * g, int column) {
    struct ore_session *     s      = g->s;
    const struct ore_model * m      = s->m;
    ore_dec *                d      = &s->dec;
    const int                before = d->span_from[2 * column], piece = d->span_from[2 * column + 1];
    int                      columns[ORE_FB], frames[ORE_FB], nb = 0;
    for (int frame = 0; frame < g->F; ++frame) {
        if ((span_known(g, before)[frame] & SPAN_ROW_KNOWN) && !(span_known(g, column)[frame] & SPAN_PIECE_KNOWN)) {
            columns[nb]  = before;
            frames[nb++] = frame;
        }
        if (nb == 0 || (nb < ORE_FB && frame + 1 < g->F)) continue;
        if (!g->use_gemm) {
            if (!span_ask(g, columns, frames, nb)) return 0;
        } else {
            span_inputs(g, columns, frames, nb);
            if (!ore_qact_reserve(&d->span_qact, nb, m->joint_hidden, ORE_Q80_BLOCK)) return 0;
            s->k->quantize_q80(g->b_act, (size_t) m->joint_hidden, 0, ore_frame_blocks(nb), &d->span_qact);
            s->k->gemm_q80(m->out_w.q80, m->joint_hidden, piece, piece + 1, &d->span_qact, g->b_log,
                           (size_t) m->joint_n);
            for (int k = 0; k < nb; ++k) {
                const float lg = g->b_log[(size_t) k * (size_t) m->joint_n + (size_t) piece] + m->out_b[piece];
                span_row(g, column, frames[k])[SPAN_PIECE] = lg - span_row(g, before, frames[k])[SPAN_SUM];
                span_known(g, column)[frames[k]] |= SPAN_PIECE_KNOWN;
            }
        }
        nb = 0;
    }
    return 1;
}

// Forward pass over frames and pieces written, `path` the U + 1 columns of the
// text, over the states of at least `floor` (natural logarithm). What a state
// below it could still add to the end is less than itself, so the sum is short
// of the true one by no more than `*dropped` times exp(floor).
static int span_forward(const span_columns * g, const int * path, int U, float floor, float * dp, float * out_ll,
                        int * dropped) {
    const struct ore_model * m  = g->s->m;
    const int                F  = g->F, U1 = U + 1, ND = m->n_dur;

    *dropped = 0;
    for (int i = 0; i < (F + 1) * U1; ++i) dp[i] = -1e30f;
    dp[0] = 0.0f;
    for (int fi = 0; fi < F; ++fi) {
        for (int u = 0; u < U1; ++u) {
            const float cur_v = dp[fi * U1 + u];
            if (cur_v <= -1e20f) continue;
            if (cur_v < floor) {
                ++*dropped;
                continue;
            }
            if (!(span_known(g, path[u])[fi] & SPAN_ROW_KNOWN)) {
                // Those beside it and after it will be asked about next.
                int columns[ORE_FB], frames[ORE_FB], nb = 0, top = u;
                while (top < U && dp[fi * U1 + top + 1] >= floor) ++top;
                if (top < U) ++top;
                for (int a = fi; a < F && nb < ORE_FB; ++a) {
                    for (int v = u; v <= top && nb < ORE_FB; ++v) {
                        if (span_known(g, path[v])[a] & SPAN_ROW_KNOWN) continue;
                        columns[nb]  = path[v];
                        frames[nb++] = a;
                    }
                }
                if (!span_ask(g, columns, frames, nb)) return 0;
            }
            const float * row      = span_row(g, path[u], fi);
            const float   blank_lp = row[SPAN_BLANK];
            for (int di = 0; di < ND; ++di) {
                const int   dur = m->durations[di] == 0 ? 1 : m->durations[di];
                const int   nf  = fi + dur > F ? F : fi + dur;
                const float v   = cur_v + blank_lp + row[SPAN_DUR + di];
                dp[nf * U1 + u] = log_add_exp_f(dp[nf * U1 + u], v);
            }
            if (u < U) {
                if (!(span_known(g, path[u + 1])[fi] & SPAN_PIECE_KNOWN) && !span_ask_piece(g, path[u + 1])) return 0;
                const float tok_lp = span_row(g, path[u + 1], fi)[SPAN_PIECE];
                for (int di = 0; di < ND; ++di) {
                    const int   dur     = m->durations[di];
                    const int   nf      = fi + dur > F ? F : fi + dur;
                    const float v       = cur_v + tok_lp + row[SPAN_DUR + di];
                    dp[nf * U1 + u + 1] = log_add_exp_f(dp[nf * U1 + u + 1], v);
                }
            }
        }
    }
    *out_ll = dp[F * U1 + U];
    return 1;
}

// The column of the text of column `c` with `piece` after it, or `d->span_n`
// when there is none yet.
static int span_after(const ore_dec * d, int c, int piece) {
    int next = c + 1;
    while (next < d->span_n && (d->span_from[2 * next] != c || d->span_from[2 * next + 1] != piece)) ++next;
    return next;
}

// Makes room for `cap` columns and keeps those that are there. 0 without memory.
static int span_room(const span_columns * g, int cap) {
    ore_dec * d    = &g->s->dec;
    int *     from = (int *) realloc(d->span_from, sizeof(int) * 2 * (size_t) cap);
    if (!from) return 0;
    d->span_from    = from;
    uint8_t * known = (uint8_t *) realloc(d->span_known, (size_t) cap * (size_t) g->F);
    if (!known) return 0;
    d->span_known     = known;
    const size_t need = (size_t) cap * g->column;
    if (d->span_n == 0) {
        if (!ore_buf_need(&d->span_val, need)) return 0;
    } else if (need > d->span_val.cap) {
        float * val = (float *) ore_alloc(need * sizeof(float));
        if (!val) return 0;
        memcpy(val, d->span_val.p, (size_t) d->span_n * g->column * sizeof(float));
        ore_free(d->span_val.p);
        d->span_val = (ore_buf) { val, need };
    }
    d->span_cap = cap;
    return 1;
}

// Makes `d->span_*` ready for the question about `ids` in the frames of `g`
// behind `prefix`: what is there stays when it is about the same, with room for
// what is new in this text. Returns 2 when nothing was, 0 without memory.
static int span_open(const span_columns * g, const int * prefix, int n_prefix, const int * ids, int U) {
    ore_dec *    d      = &g->s->dec;
    const size_t frames = (size_t) g->F * (size_t) g->s->m->joint_hidden;
    if (d->span_n > 0 && d->span_F == g->F && n_prefix <= 8 && d->span_key_n == n_prefix &&
        (n_prefix == 0 || memcmp(d->span_key, prefix, (size_t) n_prefix * sizeof(int)) == 0) &&
        memcmp(d->span_proj.p, g->proj, frames * sizeof(float)) == 0) {
        int u = 0;
        for (int c = 0; u < U && (c = span_after(d, c, ids[u])) < d->span_n; ++u) {}
        const int want = d->span_n + U - u;
        if (want <= d->span_cap) return 1;
        // Without memory for both the old and the new, what is there goes.
        if (want <= SPAN_MOST_COLUMNS && span_room(g, ORE_MIN(2 * want, SPAN_MOST_COLUMNS))) return 1;
    }
    d->span_n    = 0;
    float * keys = ore_buf_need(&d->span_proj, frames);
    if (!keys || !span_room(g, ORE_MAX(SPAN_COLUMNS, U + 1))) return 0;
    memcpy(keys, g->proj, frames * sizeof(float));
    d->span_F     = g->F;
    d->span_key_n = n_prefix <= 8 ? n_prefix : -1;
    if (n_prefix > 0 && n_prefix <= 8) memcpy(d->span_key, prefix, (size_t) n_prefix * sizeof(int));
    return 2;
}

void ore_span_free(ore_dec * d) {
    ore_free(d->span_proj.p);
    ore_free(d->span_val.p);
    free(d->span_from);
    free(d->span_known);
    d->span_proj  = (ore_buf) { NULL, 0 };
    d->span_val   = (ore_buf) { NULL, 0 };
    d->span_from  = NULL;
    d->span_known = NULL;
    d->span_n = d->span_cap = 0;
}

// Computes the TDT forward log-likelihood log P(ids[0..U-1] | prefix, proj[f0..f1))
// summed over all valid token/duration alignments within [f0, f1).
//
// Asking the joint about every pair of a frame and a piece is what costs, and
// far from the way the text runs through the frames a pair adds nothing. So the
// unlikely states are left out, and the pass is repeated with more of them until
// what is missing is less than a millionth of the result.
static int score_span_frames(struct ore_session * s, const float * proj, int T, int f0, int f1,
                             const int * prefix, int n_prefix, const int * ids, int U, float * out_ll) {
    const struct ore_model * m  = s->m;
    ore_dec *                d  = &s->dec;
    const int                H  = m->pred_hidden, L = m->pred_layers, JH = m->joint_hidden;
    if (!proj || T <= 0 || f0 < 0 || f1 <= f0 || f1 > T || U < 0) return ORE_ERR_INVALID;

    float * ga  = ore_buf_need(&d->gates, (size_t) 4 * H);
    float * re  = ore_buf_need(&d->recur, (size_t) 4 * H);
    float * xin = ore_buf_need(&d->x, (size_t) H);
    if (!ga || !re || !xin) return ORE_ERR_MEMORY;

    const int    F      = f1 - f0;
    const size_t hc_dim = (size_t) 2 * L * H, row = (size_t) (SPAN_DUR + m->n_dur);
    span_columns g      = { s,
                            proj + (size_t) f0 * (size_t) JH,
                            F,
                            hc_dim,
                            row,
                            hc_dim + (size_t) JH + (size_t) F * row,
                            m->out_w.q80 != NULL && JH % ORE_Q80_BLOCK == 0,
                            ore_buf_need(&d->span_act, (size_t) ORE_FB * (size_t) JH),
                            ore_buf_need(&d->span_log, (size_t) ORE_FB * (size_t) m->joint_n) };
    const int opened = span_open(&g, prefix, n_prefix, ids, U);
    float *   dp     = (float *) malloc(sizeof(float) * (size_t) (F + 1) * (size_t) (U + 1));
    int *     path   = (int *) malloc(sizeof(int) * (size_t) (U + 1));
    float *   hc     = opened == 2 ? (float *) calloc(2 * hc_dim, sizeof(float)) : NULL;
    if (!opened || !dp || !path || !g.b_act || !g.b_log || (opened == 2 && !hc)) {
        d->span_n = 0;
        free(dp);
        free(path);
        free(hc);
        return ORE_ERR_MEMORY;
    }

    if (opened == 2) {
        // Warm the predictor from SOS through any preceding prefix tokens, reusing
        // the cached predictor state when the frames are others but the words
        // before them are not (pure function of model + prefix token IDs).
        float *   cur = hc, *nxt = hc + hc_dim, *pred = span_pred(&g, 0);
        const int prefix_hit =
            d->span_pre_valid && d->span_pre_n == n_prefix && n_prefix <= 8 &&
            (n_prefix == 0 || memcmp(d->span_pre_ids, prefix, (size_t) n_prefix * sizeof(int)) == 0) &&
            d->span_pre_hc.p && d->span_pre_hc.cap >= hc_dim &&
            d->span_pre_p0.p && d->span_pre_p0.cap >= (size_t) JH;
        if (prefix_hit) {
            memcpy(cur, d->span_pre_hc.p, hc_dim * sizeof(float));
            memcpy(pred, d->span_pre_p0.p, (size_t) JH * sizeof(float));
        } else {
            for (int i = -1; i < n_prefix; ++i) {
                predictor_step(s, cur, i < 0 ? -1 : prefix[i], nxt, pred, xin, ga, re);
                float * tmp = cur;
                cur         = nxt;
                nxt         = tmp;
            }
            if (n_prefix <= 8) {
                float * c_hc = ore_buf_need(&d->span_pre_hc, hc_dim);
                float * c_p0 = ore_buf_need(&d->span_pre_p0, (size_t) JH);
                if (c_hc && c_p0) {
                    memcpy(c_hc, cur, hc_dim * sizeof(float));
                    memcpy(c_p0, pred, (size_t) JH * sizeof(float));
                    d->span_pre_n = n_prefix;
                    if (n_prefix > 0) memcpy(d->span_pre_ids, prefix, (size_t) n_prefix * sizeof(int));
                    d->span_pre_valid = 1;
                }
            }
        }
        memcpy(span_state(&g, 0), cur, hc_dim * sizeof(float));
        memset(span_known(&g, 0), 0, (size_t) F);
        d->span_from[0] = d->span_from[1] = -1;
        d->span_n                         = 1;
    }
    free(hc);

    path[0] = 0;
    for (int u = 0; u < U; ++u) {
        const int next = span_after(d, path[u], ids[u]);
        if (next == d->span_n) {
            predictor_step(s, span_state(&g, path[u]), ids[u], span_state(&g, next), span_pred(&g, next), xin, ga, re);
            memset(span_known(&g, next), 0, (size_t) F);
            d->span_from[2 * next]     = path[u];
            d->span_from[2 * next + 1] = ids[u];
            ++d->span_n;
        }
        path[u + 1] = next;
    }

    // Every state left out adds less than exp(floor), and there are no more than
    // `most` of them. A first result, which can only grow, tells how low the next
    // floor has to be.
    const float most = logf((float) F * (float) (U + 1));
    int         ok   = 0, dropped = 0;
    float       ll   = -1e30f;
    for (float floor = -32.0f; (ok = span_forward(&g, path, U, floor, dp, &ll, &dropped)) != 0 && dropped > 0;) {
        if (ll - floor > 14.0f + most) break;
        floor = ORE_MAX(2.0f * floor, ll - 15.0f - most);
    }
    free(dp);
    free(path);
    if (!ok) return ORE_ERR_MEMORY;
    *out_ll = ll;
    return ORE_OK;
}

int ore_score_span_internal(struct ore_session * s, const char * text, int64_t t0_ms, int64_t t1_ms,
                            float * out_score) {
    const struct ore_model * m = s->m;
    const ore_dec *          d = &s->dec;
    if (!d->last_proj || d->last_T <= 0 || !text || !text[0]) return ORE_ERR_INVALID;
    if (t0_ms < 0 || t1_ms < t0_ms) return ORE_ERR_INVALID;

    piece_map pm;
    if (!ensure_piece_map(s, &pm)) return ORE_ERR_MEMORY;
    int * ids = (int *) malloc(sizeof(int) * (strlen(text) + 4));
    if (!ids) return ORE_ERR_MEMORY;
    const int U = encode_term(m, &pm, text, ids);
    if (U <= 0) {
        free(ids);
        return ORE_ERR_INVALID;
    }

    const double frame_ms = ore_session_joint_frame_ms(s);
    const double max_ms   = frame_ms * (double) d->last_T;
    if (frame_ms > 0.0 && (double) t0_ms >= max_ms) {
        free(ids);
        return ORE_ERR_INVALID;
    }
    int f0 = frame_ms > 0.0 ? (int) floor((double) t0_ms / frame_ms) : 0;
    int f1 = (frame_ms > 0.0 && (double) t1_ms < max_ms) ? (int) ceil((double) t1_ms / frame_ms) : d->last_T;
    if (f0 < 0) f0 = 0;
    if (f0 >= d->last_T) f0 = d->last_T - 1;
    if (f1 <= f0) f1 = f0 + 1;
    // Include same-frame continuation tokens (duration == 0) sitting on f1.
    if (f1 < d->last_T) {
        for (int i = 0; i < d->n_raw; ++i) {
            if (d->raw[i].step == f1 && d->raw[i].duration == 0 && !ore_piece_is_special(m, d->raw[i].id) &&
                !ore_piece_starts_word(m, d->raw[i].id)) {
                ++f1;
                break;
            }
        }
    }
    if (f1 > d->last_T) f1 = d->last_T;

    // Seed predictor with up to 8 decoded tokens immediately before f0.
    int prefix[8];
    int n_pre = 0;
    int last_before = 0;
    while (last_before < d->n_raw && d->raw[last_before].step < f0) ++last_before;
    const int pre_start = last_before > 8 ? last_before - 8 : 0;
    for (int i = pre_start; i < last_before; ++i) {
        if (!ore_piece_is_special(m, d->raw[i].id)) prefix[n_pre++] = d->raw[i].id;
    }

    float     ll = -1e30f;
    const int st = score_span_frames(s, d->last_proj, d->last_T, f0, f1, prefix, n_pre, ids, U, &ll);
    free(ids);
    if (st != ORE_OK) return st;
    *out_score = ll / (float) (f1 - f0);
    return ORE_OK;
}

static int raw_spans_equal_ignore_case(const struct ore_model * m, const ore_raw_token * a, int na,
                                       const ore_raw_token * b, int nb) {
    char ba[512], bb[512], la[512], lb[512];
    size_t wa = 0, wb = 0;
    for (int i = 0; i < na; ++i) {
        if (ore_piece_is_special(m, a[i].id)) continue;
        if (wa + m->vocab.piece_len[a[i].id] + 4 >= sizeof(ba)) return 0;
        wa += ore_piece_text(m, a[i].id, ba + wa);
    }
    for (int i = 0; i < nb; ++i) {
        if (ore_piece_is_special(m, b[i].id)) continue;
        if (wb + m->vocab.piece_len[b[i].id] + 4 >= sizeof(bb)) return 0;
        wb += ore_piece_text(m, b[i].id, bb + wb);
    }
    ba[wa] = 0;
    bb[wb] = 0;
    size_t sa = 0, sb = 0;
    while (sa < wa && ba[sa] == ' ') ++sa;
    while (wa > sa && ba[wa - 1] == ' ') --wa;
    ba[wa] = 0;
    while (sb < wb && bb[sb] == ' ') ++sb;
    while (wb > sb && bb[wb - 1] == ' ') --wb;
    bb[wb] = 0;
    utf8_case_copy(ba + sa, la, 0);
    utf8_case_copy(bb + sb, lb, 0);
    return strcmp(la, lb) == 0;
}

// What a look that leans to Latin letters writes where the model has decided to
// write. A word keeps the alphabet it began with.
static int leaning_token(const struct ore_model * m, const float * logits, float lean, int * alphabet) {
    int   best  = -1;
    float score = -INFINITY;
    for (int i = 0; i < m->n_token_cls; ++i) {
        if (i == m->blank_id || i >= m->vocab.n_tokens) continue;
        const int script = m->vocab.tok_script[i];
        float     v      = logits[i];
        if (script == ORE_SCRIPT_LATIN_ASCII) v += lean;
        if (v <= score) continue;
        const int other = *alphabet == ORE_SCRIPT_LATIN_ASCII ? ORE_SCRIPT_CYR_RU
                        : *alphabet == ORE_SCRIPT_CYR_RU      ? ORE_SCRIPT_LATIN_ASCII
                                                              : -1;
        if (script == other && !ore_piece_starts_word(m, i)) continue;
        score = v;
        best  = i;
    }
    const int script = m->vocab.tok_script[best];
    if (ore_piece_starts_word(m, best) || *alphabet == ORE_SCRIPT_NEUTRAL) *alphabet = script;
    return best;
}

// ---- the person's letters ---------------------------------------------------------

// The letters each language adds to a-z, or, for the Cyrillic and Greek ones, its
// whole alphabet. Small letters; capitals are folded before the look-up.
typedef struct {
    const char * code;
    uint8_t      alphabet;
    const char * letters;
} language_letters;

static const language_letters k_language_letters[] = {
    { "en", ORE_LETTERS_LATIN, "éèêïñç" },
    { "de", ORE_LETTERS_LATIN, "äöüßé" },
    { "fr", ORE_LETTERS_LATIN, "àâæçéèêëîïôœùûüÿ" },
    { "es", ORE_LETTERS_LATIN, "áéíñóúü" },
    { "it", ORE_LETTERS_LATIN, "àèéìíîòóùú" },
    { "pt", ORE_LETTERS_LATIN, "àáâãçéêíóôõúü" },
    { "nl", ORE_LETTERS_LATIN, "áéèëêíïóöôúü" },
    { "da", ORE_LETTERS_LATIN, "æøåé" },
    { "sv", ORE_LETTERS_LATIN, "åäöéàü" },
    { "fi", ORE_LETTERS_LATIN, "äöåšžé" },
    { "et", ORE_LETTERS_LATIN, "äöõüšž" },
    { "lv", ORE_LETTERS_LATIN, "āčēģīķļņšūž" },
    { "lt", ORE_LETTERS_LATIN, "ąčęėįšųūž" },
    { "pl", ORE_LETTERS_LATIN, "ąćęłńóśźż" },
    { "cs", ORE_LETTERS_LATIN, "áčďéěíňóřšťúůýž" },
    { "sk", ORE_LETTERS_LATIN, "áäčďéíĺľňóôŕšťúýž" },
    { "sl", ORE_LETTERS_LATIN, "čšžćđ" },
    { "hr", ORE_LETTERS_LATIN, "čćđšž" },
    { "hu", ORE_LETTERS_LATIN, "áéíóöőúüű" },
    { "ro", ORE_LETTERS_LATIN, "ăâîșțşţ" },
    { "mt", ORE_LETTERS_LATIN, "ċġħżàèìòù" },
    { "ru", ORE_LETTERS_CYRILLIC, "абвгдеёжзийклмнопрстуфхцчшщъыьэюя" },
    { "uk", ORE_LETTERS_CYRILLIC, "абвгґдеєжзиіїйклмнопрстуфхцчшщьюя" },
    { "bg", ORE_LETTERS_CYRILLIC, "абвгдежзийклмнопрстуфхцчшщъьюяѝ" },
    { "el", ORE_LETTERS_GREEK, "αβγδεζηθικλμνξοπρσςτυφχψωάέήίόύώϊϋΐΰ" },
    // Hebrew has a model of its own, and this one never writes it.
    { "he", 0, "" },
};

// Small form of the letters the recognizer's alphabet can hold.
static uint32_t fold_letter(uint32_t cp) {
    if ((cp >= 'A' && cp <= 'Z') || (cp >= 0x00C0u && cp <= 0x00DEu && cp != 0x00D7u)) return cp + 32u;
    if (cp >= 0x0100u && cp <= 0x0137u) return cp | 1u;
    if (cp >= 0x0139u && cp <= 0x0148u) return cp + (cp & 1u);
    if (cp >= 0x014Au && cp <= 0x0177u) return cp | 1u;
    if (cp == 0x0178u) return 0x00FFu;
    if (cp >= 0x0179u && cp <= 0x017Eu) return cp + (cp & 1u);
    if (cp >= 0x0218u && cp <= 0x021Bu) return cp | 1u;
    if (cp >= 0x0410u && cp <= 0x042Fu) return cp + 32u;
    if (cp >= 0x0400u && cp <= 0x040Fu) return cp + 80u;
    if (cp == 0x0490u) return 0x0491u;
    if (cp >= 0x0391u && cp <= 0x03ABu) return cp + 32u;
    switch (cp) {
        case 0x0386u: return 0x03ACu;
        case 0x0388u: return 0x03ADu;
        case 0x0389u: return 0x03AEu;
        case 0x038Au: return 0x03AFu;
        case 0x038Cu: return 0x03CCu;
        case 0x038Eu: return 0x03CDu;
        case 0x038Fu: return 0x03CEu;
        default: return cp;
    }
}

static uint8_t letter_alphabet(uint32_t cp) {
    if ((cp >= 'a' && cp <= 'z') || (cp >= 0x00DFu && cp <= 0x024Fu && cp != 0x00F7u)) return ORE_LETTERS_LATIN;
    if (cp >= 0x0400u && cp <= 0x052Fu) return ORE_LETTERS_CYRILLIC;
    if (cp >= 0x0386u && cp <= 0x03CEu && cp != 0x0387u) return ORE_LETTERS_GREEK;
    return 0;
}

static int language_has(const language_letters * language, uint32_t cp) {
    const char * a = language->letters;
    for (size_t left = strlen(a); left > 0;) {
        uint32_t     letter = 0;
        const size_t step   = dec_utf8_cp(a, left, &letter);
        if (letter == cp) return 1;
        a += step;
        left -= step;
    }
    return 0;
}

int ore_letters_set(struct ore_session * s, const char * const * codes, int n) {
    const struct ore_model * m = s->m;
    free(s->letters);
    s->letters        = NULL;
    s->letters_mine   = 0;
    s->letters_slavic = 0;
    enum { MAX_LANGUAGES = 16 };
    const language_letters * mine[MAX_LANGUAGES];
    if (!codes || n <= 0 || n > MAX_LANGUAGES) return 1;
    uint8_t alphabets = 0;
    for (int i = 0; i < n; ++i) {
        mine[i] = NULL;
        for (size_t k = 0; codes[i] && k < sizeof(k_language_letters) / sizeof(k_language_letters[0]); ++k) {
            // "pt-BR" and "pt_BR" are "pt".
            if (strncmp(codes[i], k_language_letters[k].code, 2) == 0 &&
                (codes[i][2] == 0 || codes[i][2] == '-' || codes[i][2] == '_')) mine[i] = &k_language_letters[k];
        }
        if (!mine[i]) return 1;
        alphabets |= mine[i]->alphabet;
        s->letters_slavic |= strstr("pl cs sk sl hr", mine[i]->code) != NULL;
    }
    uint8_t * letters = (uint8_t *) calloc((size_t) m->n_token_cls, 1);
    if (!letters) return 0;
    for (int id = 0; id < m->n_token_cls && id < m->vocab.n_tokens; ++id) {
        if (id == m->blank_id || ore_piece_is_special(m, id)) continue;
        const char * p   = m->vocab.piece[id];
        const size_t len = m->vocab.piece_len[id];
        for (size_t at = 0; at < len;) {
            uint32_t cp = 0;
            at += dec_utf8_cp(p + at, len - at, &cp);
            cp                     = fold_letter(cp);
            const uint8_t alphabet = letter_alphabet(cp);
            letters[id] |= alphabet;
            if (!alphabet || (cp >= 'a' && cp <= 'z')) continue;  // every keyboard has a-z
            int known = 0;
            for (int i = 0; !known && i < n; ++i) known = language_has(mine[i], cp);
            if (!known) letters[id] |= ORE_LETTERS_FOREIGN;
        }
    }
    s->letters      = letters;
    s->letters_mine = alphabets | ORE_LETTERS_LATIN;
    return 1;
}

// ---- what the person taught --------------------------------------------------------
//
// Somebody teaches Ramble that the "клод" it writes is their "Claude". The caller's
// dictionary puts it right in the finished text. Until then the place has to stay as it
// was heard: once it says "cloud", the dictionary doesn't know it any more, and the
// person's own word is lost. So the steps after the search leave alone what holds a
// taught form.
//
// What holds one is decided as the dictionary decides it (apply_exact() in
// core/ramble-text/src/dictionary.rs, applyExact in DictionaryReplacements.swift): whole
// words, large letters like small ones, "ё" like "е", any white space between two words,
// and one of the Russian case endings where the entry takes them. A full stop before
// white space is looked past, because the text steps take one back that was written for
// a pause, and they do it before the dictionary reads.

enum { TAUGHT_HERE = 1, TAUGHT_GOES_ON = 2 };  // a word of a taught form, and the form has another word after it

typedef struct {
    const char * text;  // its letters, without the "й" that an ending stands for
    size_t       len;
    uint8_t      endings;  // the Russian ones may follow
    uint8_t      short_i;  // and "й" too
} taught_form;

struct ore_taught {
    char *        text;
    taught_form * form;  // in the order of their letters
    int           n;
};

static int is_any_letter(uint32_t cp);

static int is_white(uint32_t cp) {
    return cp == ' ' || (cp >= '\t' && cp <= '\r') || cp == 0x00A0u || cp == 0x1680u || (cp >= 0x2000u && cp <= 0x200Au) ||
           cp == 0x2028u || cp == 0x2029u || cp == 0x202Fu || cp == 0x205Fu || cp == 0x3000u;
}

// Appends text to `out` as forms are compared. It never takes more room than it had.
static size_t taught_letters(const char * text, size_t len, char * out, size_t n) {
    for (size_t i = 0; i < len;) {
        uint32_t     cp   = 0;
        const size_t step = dec_utf8_cp(text + i, len - i, &cp);
        if (is_white(cp)) {
            while (n > 0 && out[n - 1] == '.') --n;
            if (n > 0 && out[n - 1] != ' ') out[n++] = ' ';
        } else if (cp < 0x80u || step == 1) {
            out[n++] = cp >= 'A' && cp <= 'Z' ? (char) (cp + 32u) : (char) cp;  // or a byte that is no UTF-8
        } else {
            cp = fold_letter(cp);
            n += enc_utf8_cp(cp == 0x0451u ? 0x0435u : cp, out + n);
        }
        i += step;
    }
    return n;
}

static size_t taught_length(const char * text, size_t n) {
    while (n > 0 && (text[n - 1] == '.' || text[n - 1] == ' ')) --n;
    return n;
}

// Whether the dictionary looks for case endings on it, see is_inflectable() there.
static int takes_endings(const char * text, size_t len) {
    size_t last = 0;  // the letters of its last word
    for (size_t i = 0; i < len;) {
        uint32_t cp = 0;
        i += dec_utf8_cp(text + i, len - i, &cp);
        if (cp != ' ' && cp != '-' && !(cp >= 0x0400u && cp <= 0x04FFu)) return 0;
        last = cp == ' ' ? 0 : last + 1;
    }
    return last >= 4;
}

static int compare_forms(const void * a, const void * b) {
    const taught_form * x = (const taught_form *) a, *y = (const taught_form *) b;
    const int           order = memcmp(x->text, y->text, ORE_MIN(x->len, y->len));
    return order != 0 ? order : (x->len > y->len) - (x->len < y->len);
}

void ore_taught_free(struct ore_taught * t) {
    if (!t) return;
    free(t->text);
    free(t->form);
    free(t);
}

// Returns 0 when out of memory, and then nothing has changed.
int ore_taught_set(struct ore_session * s, const ore_taught_form * forms, int n) {
    struct ore_taught * t     = NULL;
    size_t              bytes = 0, count = 0;
    for (int i = 0; i < n; ++i) {
        const size_t len = forms[i].text ? strlen(forms[i].text) : 0;
        if (len > SIZE_MAX - bytes) return 0;
        bytes += len;
        count += len > 0;
    }
    if (count > SIZE_MAX / sizeof(taught_form)) return 0;
    if (count > 0) {
        t = (struct ore_taught *) calloc(1, sizeof(*t));
        if (t) t->text = (char *) malloc(bytes);
        if (t) t->form = (taught_form *) malloc(sizeof(*t->form) * count);
        if (!t || !t->text || !t->form) {
            ore_taught_free(t);
            return 0;
        }
    }
    char * room = t ? t->text : NULL;
    for (int i = 0; t && i < n; ++i) {
        if (!forms[i].text) continue;
        const size_t len = taught_length(room, taught_letters(forms[i].text, strlen(forms[i].text), room, 0));
        if (len == 0) continue;  // nothing to look for
        taught_form * form = &t->form[t->n++];
        *form              = (taught_form) { room, len, 0, 0 };
        form->endings      = forms[i].takes_endings && takes_endings(room, len);
        form->short_i      = form->endings && memcmp(room + len - 2, "й", 2) == 0;
        if (form->short_i) form->len -= 2;
        room += len;
    }
    if (t && t->n > 1) qsort(t->form, (size_t) t->n, sizeof(*t->form), compare_forms);
    ore_taught_free(s->taught);
    s->taught = t;
    return 1;
}

static int is_word_end(const char * text, size_t len, size_t at) {
    uint32_t cp = 0;
    if (at >= len) return 1;
    if (((unsigned char) text[at] & 0xC0u) == 0x80u) return 0;  // inside a letter
    dec_utf8_cp(text + at, len - at, &cp);
    return !is_any_letter(cp);
}

// Whether a word ends at `at`, where the letters of the form do, or one ending later.
static int form_ends(const taught_form * f, const char * text, size_t len, size_t at) {
    static const char * const k_endings[] = { "ами", "ями", "ой", "ей", "ом", "ем", "ов", "ев", "ам", "ям",
                                              "ах",  "ях",  "а",  "е",  "и",  "ы",  "у",  "ю",  "я",  "й" };
    const size_t              n_endings   = sizeof(k_endings) / sizeof(k_endings[0]) - !f->short_i;
    if (is_word_end(text, len, at)) return 1;
    for (size_t i = 0; f->endings && i < n_endings; ++i) {
        const size_t n = strlen(k_endings[i]);
        if (at + n <= len && memcmp(text + at, k_endings[i], n) == 0 && is_word_end(text, len, at + n)) return 1;
    }
    return 0;
}

// Of the forms [*from, *to), which have their first `k` bytes in common, those whose next
// one is `next`.
static void forms_with(const struct ore_taught * t, int * from, int * to, size_t k, char next) {
    const unsigned char want = (unsigned char) next;
    int                 a = *from, b = *to;
    while (a < b) {
        const int mid = a + (b - a) / 2;
        if ((unsigned char) t->form[mid].text[k] < want) a = mid + 1;
        else b = mid;
    }
    *from = a;
    b     = *to;
    while (a < b) {
        const int mid = a + (b - a) / 2;
        if ((unsigned char) t->form[mid].text[k] <= want) a = mid + 1;
        else b = mid;
    }
    *to = a;
}

// Where the longest form ends that begins at `at`, without its ending. 0 when there is
// none. At the end of a piece of a longer recording a form may go on in the next piece:
// then its end is past the text.
static size_t taught_from(const struct ore_taught * t, const char * text, size_t len, size_t at, int goes_on) {
    size_t reach = 0;
    int    from = 0, to = t->n;
    for (size_t k = 0; from < to; ++k) {
        for (; from < to && t->form[from].len == k; ++from) {
            if (form_ends(&t->form[from], text, len, at + k)) reach = at + k;
        }
        if (at + k == len) {
            if (goes_on) forms_with(t, &from, &to, k, ' ');
            return goes_on && from < to ? len + 1 : reach;
        }
        forms_with(t, &from, &to, k, text[at + k]);
    }
    return reach;
}

// The same for the first words of a piece, when the form began in the piece before it.
static size_t taught_since(const struct ore_taught * t, const char * text, size_t len, int goes_on) {
    size_t reach = 0;
    for (int i = 0; i < t->n; ++i) {
        const taught_form * f = &t->form[i];
        for (size_t k = 1; k < f->len; ++k) {
            const size_t left = f->len - k;
            if (f->text[k - 1] != ' ' || memcmp(text, f->text + k, ORE_MIN(left, len)) != 0) continue;
            if (left > len ? goes_on && f->text[k + len] == ' ' : form_ends(f, text, len, left)) {
                reach = ORE_MAX(reach, left > len ? len + 1 : left);
            }
        }
    }
    return reach;
}

// For each token whether its word is one of a taught form, as TAUGHT_*. The caller frees
// them. NULL when nothing was taught, or, with `*ok` 0, when out of memory: then nothing
// is known, and every word has to stay.
static uint8_t * find_taught(const struct ore_session * s, const ore_raw_token * raw, int n_raw, int * ok) {
    const struct ore_model * m     = s->m;
    size_t                   bytes = 0;
    *ok                            = 1;
    if (!s->taught || n_raw <= 0) return NULL;
    for (int i = 0; i < n_raw; ++i) bytes += (size_t) m->vocab.piece_len[raw[i].id] + 8;
    uint8_t * holds = (uint8_t *) calloc((size_t) n_raw, 1);
    size_t *  first = (size_t *) malloc(sizeof(*first) * 2 * (size_t) n_raw);  // where the token's word begins
    char *    text  = (char *) malloc(2 * bytes);
    if (!holds || !first || !text) {
        free(holds);
        free(first);
        free(text);
        *ok = 0;
        return NULL;
    }
    size_t * end = first + n_raw;  // and where the next one does
    size_t   len = 0;
    for (int i = 0; i < n_raw;) {
        // A piece can be one byte of a letter, so a word is put together first.
        const int from = i;
        char *    word = text + bytes;
        size_t    n    = 0;
        do n += ore_raw_text(m, raw, n_raw, i++, word + n);
        while (i < n_raw && !ore_piece_starts_word(m, raw[i].id));
        const int gap = n > 0 && word[0] == ' ';
        len           = taught_letters(word, (size_t) gap, text, len);
        for (int k = from; k < i; ++k) first[k] = len;
        len = taught_letters(word + gap, n - (size_t) gap, text, len);
    }
    len = taught_length(text, len);
    for (int i = n_raw - 1; i >= 0; --i) {
        end[i] = i + 1 == n_raw ? len : first[i + 1] != first[i] ? first[i + 1] : end[i + 1];
    }
    int begins = 1;  // a word may
    for (size_t at = 0; at < len;) {
        uint32_t     cp    = 0;
        const size_t step  = dec_utf8_cp(text + at, len - at, &cp);
        size_t       reach = begins && cp != ' ' ? taught_from(s->taught, text, len, at, s->goes_on) : 0;
        if (at == 0 && s->went_before) reach = ORE_MAX(reach, taught_since(s->taught, text, len, s->goes_on));
        for (int i = 0; reach > 0 && i < n_raw; ++i) {
            if (first[i] < reach && end[i] > at) holds[i] |= (uint8_t) (end[i] < reach ? TAUGHT_HERE | TAUGHT_GOES_ON : TAUGHT_HERE);
        }
        begins = !is_any_letter(cp);
        at += step;
    }
    free(first);
    free(text);
    return holds;
}

// Whether a taught form is in what the decoder has written. Also when that is not known.
static int holds_taught(const struct ore_session * s) {
    int       ok = 1, any = 0;
    uint8_t * holds = find_taught(s, s->dec.raw, s->dec.n_raw, &ok);
    for (int i = 0; holds && i < s->dec.n_raw; ++i) any |= holds[i];
    free(holds);
    return any || !ok;
}

// Greedy TDT decode over the projected encoder frames. When `step1_before_first`
// is set, blanks advance one frame at a time until a first token emits so a
// multi-frame duration jump cannot leap past a brief word onset; `first_blank_bias`
// trims blank only on that initial search and is restored before confidence is read.
static int decode_greedy(struct ore_session * s, const float * proj, int T, const struct ore_trie * bo,
                         int step1_before_first, float first_blank_bias, int * out_overrides,
                         boost_span * out_spans, int max_spans, int * out_n_spans) {
    const struct ore_model * m      = s->m;
    ore_dec *                d      = &s->dec;
    const int                H      = m->pred_hidden, L = m->pred_layers, JH = m->joint_hidden;
    const int                NT     = m->n_token_cls, blank = m->blank_id;
    float *                  pred_p = (float *) d->pred_proj.p;
    float *                  st     = (float *) d->state.p;
    float *                  logits = (float *) d->logits.p;
    float *                  probs  = (float *) d->probs.p;
    float *                  boost  = (float *) d->boosted.p;
    float *                  ga     = (float *) d->gates.p;
    float *                  re     = (float *) d->recur.p;
    float *                  act    = (float *) d->act.p;
    float *                  xin    = (float *) d->x.p;

    d->n_raw      = 0;
    d->path_score = 0.0;
    if (out_overrides) *out_overrides = 0;
    if (out_n_spans) *out_n_spans = 0;

    // Committed state, and the state the predictor writes: [h, c] per layer.
    float * cur = st, *nxt = st + (size_t) 2 * L * H;
    memset(st, 0, sizeof(float) * (size_t) 4 * L * H);

    int         last_token = -1, step = 0, new_symbols = 0, iter = 0, dirty = 1;
    const int   max_iters    = 16 * T + 1024;
    int64_t     remaining    = (int64_t) m->max_symbols * T;
    int         bstate       = 0;
    int         override_in  = 0;  // whether the active boost path has overridden raw argmax
    int         alphabet     = ORE_SCRIPT_NEUTRAL;  // of the word being written, for a leaning look

    while (step < T && iter < max_iters && (!m->global_budget || remaining > 0)) {
        ++iter;
        if ((iter & 63) == 0 && s->abort_fn && s->abort_fn(s->abort_user)) return 0;
        // The predictor and its joint projection move only after a token is written.
        if (dirty) {
            predictor_step(s, cur, last_token, nxt, pred_p, xin, ga, re);
            dirty = 0;
        }

        // Joint network: combine cached pred_proj with this frame's enc_proj.
        const float * ep = proj + (size_t) step * JH;
        for (int i = 0; i < JH; ++i) {
            const float summed = ep[i] + pred_p[i];
            act[i]             = summed > 0.f ? summed : 0.f;
        }
        gemv_mat(s, &m->out_w, m->joint_n, JH, act, logits);
        for (int i = 0; i < m->joint_n; ++i) logits[i] = logits[i] + m->out_b[i];

        const float blank_raw = logits[blank];
        const float eff_bias  = s->blank_bias + (last_token < 0 ? first_blank_bias : 0.0f);
        if (eff_bias != 0.0f) logits[blank] = blank_raw - eff_bias;

        // The model alone decides whether to write; taught words only choose
        // among tokens once it has (never overrides blank).
        int       token = argmax(logits, NT);
        const int raw_t = token;
        logits[blank]   = blank_raw;
        if (bo && token != blank) {
            memcpy(boost, logits, sizeof(float) * (size_t) NT);
            ore_trie_apply(bo, bstate, boost, NT, blank);
            boost[blank] = -INFINITY;
            token        = argmax(boost, NT);
        }
        float latin = 0.f;
        if (d->lean > 0.f && token != blank) {
            token = leaning_token(m, logits, d->lean, &alphabet);
        } else if (d->alphabets && token != blank) {
            // Alphabets choose the same way: which letters, never whether.
            token = -1;
            for (int i = 0; i < NT; ++i) {
                if (i == blank || (s->letters[i] & ~d->alphabets)) continue;
                if (token < 0 || logits[i] > logits[token]) token = i;
            }
            if (token < 0) token = blank;
        }
        if (d->lean <= 0.f && s->spelling && token != blank) {
            float best = NAN;
            latin      = short_of_latin(m, logits, token, &best);
        }
        const int di       = argmax(logits + NT, m->n_dur);
        const int duration = m->durations[di];
        const int is_blank = token == blank;
        if (d->want_score) {
            d->path_score += (double) (logits[token] - s->k->log_sum_exp(logits, NT)) +
                             (double) (logits[NT + di] - s->k->log_sum_exp(logits + NT, m->n_dur));
        }
        if (!is_blank) {
            if (!push_token(d, token, confidence(logits, NT, probs), step, duration)) return 0;
            d->raw[d->n_raw - 1].latin = latin;
            const int did_override = (bo != NULL && token != raw_t);
            if (did_override && out_overrides) ++(*out_overrides);
            last_token   = token;
            float * swap = cur;
            cur          = nxt;
            nxt          = swap;
            dirty        = 1;
            if (bo) {
                const int next_bs = ore_trie_next(bo, bstate, token, NULL);
                if (next_bs == 0) {
                    override_in = 0;
                } else {
                    if (bstate == 0 || ore_trie_state_depth(bo, next_bs) <= ore_trie_state_depth(bo, bstate)) {
                        override_in = did_override;
                    } else if (did_override) {
                        override_in = 1;
                    }
                    if (ore_trie_state_is_end(bo, next_bs) && override_in && out_spans && out_n_spans &&
                        *out_n_spans < max_spans) {
                        const int depth = ore_trie_state_depth(bo, next_bs);
                        const int bi1   = d->n_raw;
                        const int bi0   = bi1 >= depth ? bi1 - depth : 0;
                        out_spans[(*out_n_spans)++] = (boost_span) { bi0, bi1 };
                    }
                }
                bstate = next_bs;
            }
        }
        if (is_blank && last_token < 0 && step1_before_first) {
            step += 1;
            new_symbols = 0;
            if (m->global_budget) --remaining;
            continue;
        }
        if (m->global_budget) {
            // One stalled frame must not spend the entire clip's
            // symbol budget. Bound zero-duration runs as in beam search.
            if (duration != 0 || is_blank || ++new_symbols >= m->max_symbols) {
                step += duration != 0 ? duration : 1;
                new_symbols = 0;
            }
            --remaining;
            continue;
        }
        step += duration;
        new_symbols += 1;
        if (duration != 0) {
            new_symbols = 0;
        } else if (m->max_symbols > 0 && new_symbols >= m->max_symbols) {
            step += 1;
            new_symbols = 0;
        } else if (is_blank && m->max_symbols > 0) {
            // A blank that does not advance repeats until the per-frame limit
            // moves it on; skip straight there.
            const int skip = m->max_symbols - new_symbols;
            if (skip > 0 && iter + skip < max_iters) {
                iter += skip;
                step += 1;
                new_symbols = 0;
            }
        }
    }
    return 1;
}

// The unbiased fragment rescan can encounter the same stall as the first pass.
// Explicit onset rescue has its own first-word and duration policy.
typedef enum { PASS_FIRST, PASS_FRAGMENT, PASS_RESCUE } decode_pass;

static int verify_boosted_decode(struct ore_session * s, const float * proj, int T, const boost_span * spans,
                                 int n_spans, decode_pass pass, float first_blank_bias, int check_first);

// A fresh prediction history, using the original encoder context. Step
// through blanks one frame at a time until the first token appears. Taught
// words steer this look as they steer the first pass, under the same check.
int ore_decode_gap(struct ore_session * s, int begin, int end, float first_blank_bias) {
    ore_dec * d = &s->dec;
    if (!d->last_proj || begin < 0 || end > d->last_T || begin >= end) return 0;
    const float * proj = d->last_proj + (size_t) begin * s->m->joint_hidden;
    boost_span    spans[64];
    int           n_overrides = 0, n_spans = 0;
    if (!decode_greedy(s, proj, end - begin, d->boost, 1, first_blank_bias, &n_overrides, spans, 64, &n_spans)) return 0;
    return !(d->boost && n_overrides > 0) ||
           verify_boosted_decode(s, proj, end - begin, spans, n_spans, PASS_RESCUE, first_blank_bias, 0);
}

// Whether the few words just written survive one more look in which silence
// weighs `doubt` more until a word begins. Speech wins that look easily. Leaves
// the words as they are. -1 when out of memory or aborted.
int ore_words_hold(struct ore_session * s, float doubt) {
    enum { FEW = 24 };
    ore_dec *     d = &s->dec;
    const int     n = d->n_raw;
    ore_raw_token kept[FEW];
    if (n <= 0 || n > FEW || !d->last_proj) return 1;
    memcpy(kept, d->raw, sizeof(ore_raw_token) * (size_t) n);
    boost_span spans[64];
    int        n_overrides = 0, n_spans = 0;
    const int  ok = decode_greedy(s, d->last_proj, d->last_T, d->boost, 0, -doubt, &n_overrides, spans, 64, &n_spans);
    int        held = 0;
    for (int i = 0; i < d->n_raw && !held; ++i) held = !ore_piece_is_special(s->m, d->raw[i].id);
    memcpy(d->raw, kept, sizeof(ore_raw_token) * (size_t) n);
    d->n_raw = n;
    return ok ? held : -1;
}

static int ensure_decode_buffers(struct ore_session * s);

int ore_decode_leaning(struct ore_session * s, float lean) {
    ore_dec * d = &s->dec;
    if (!d->last_proj || d->last_T <= 0 || !s->m->vocab.tok_script || !ensure_decode_buffers(s)) return 0;
    d->lean      = lean;
    const int ok = decode_greedy(s, d->last_proj, d->last_T, NULL, 0, 0.0f, NULL, NULL, 0, NULL);
    d->lean      = 0.f;
    return ok;
}

// Runs the session's active decoder (greedy or beam) with optional boost/onset params.
static int decode_active(struct ore_session * s, const float * proj, int T, const struct ore_trie * bo,
                         decode_pass pass, float first_blank_bias, int * out_overrides,
                         boost_span * out_spans, int max_spans, int * out_n_spans) {
    const int step1_before_first = pass != PASS_FIRST;
    if (s->beam_width > 1) {
        return ore_decode_beam(s, proj, T, s->beam_width, bo, step1_before_first, first_blank_bias, out_overrides,
                               out_spans, max_spans, out_n_spans);
    }
    if (!decode_greedy(s, proj, T, bo, step1_before_first, first_blank_bias, out_overrides, out_spans, max_spans,
                       out_n_spans)) return 0;

    // Six consecutive symbols emitted on one encoder frame indicate a possible
    // predictor loop. Search the cached projection again before accepting it.
    // Keep the original session policy and the same speaker and onset inputs.
    if (pass == PASS_RESCUE) return 1;
    const ore_dec * d = &s->dec;
    for (int i = 5; i < d->n_raw; ++i) {
        if (d->raw[i].step == d->raw[i - 5].step) {
            return ore_decode_beam(s, proj, T, 4, bo, step1_before_first, first_blank_bias, out_overrides,
                                   out_spans, max_spans, out_n_spans);
        }
    }
    return 1;
}

// If the first pass heard a whole dictionary entry on its own, a retry
// without the dictionary may add words but should still contain that entry.
static int lost_taught_reply(const ore_dec * d, const ore_raw_token * first, int n) {
    int reply = 0;
    for (int i = 0; i < n; ++i) reply = ore_trie_next(d->boost, reply, first[i].id, NULL);
    if (!ore_trie_state_is_end(d->boost, reply) || ore_trie_state_depth(d->boost, reply) != n) return 0;
    int state = 0;
    for (int i = 0; i < d->n_raw; ++i) {
        state = ore_trie_next(d->boost, state, d->raw[i].id, NULL);
        if (state == reply) return 0;
    }
    return 1;
}

// Verifies boosted overrides against the unboosted decode using TDT
// forced alignment, keeping only acoustically supported boosted terms and
// reverting abandoned first-piece prefixes or false triggers cleanly.
// Without Voice Lock the second look can pick up other voices, so check
// completed names against the first pass. If none survives, keep what the
// same second look hears without the dictionary, including its onset bias.
// In 1,366 clips of noise and 200 pauses in a crowd that writes 168 to 209
// words more than the first pass alone, and 18 to 23 fewer than dictation
// without a dictionary. The first pass alone erased short dictations.
static int verify_boosted_decode(struct ore_session * s, const float * proj, int T, const boost_span * spans,
                                 int n_spans, decode_pass pass, float first_blank_bias, int check_first) {
    const struct ore_model * m = s->m;
    ore_dec *                d = &s->dec;

    if (n_spans <= 0) {
        // First-piece boost nudged a token without completing any term: revert.
        return decode_active(s, proj, T, NULL, pass, first_blank_bias, NULL, NULL, 0, NULL);
    }

    const int       n_boost   = d->n_raw;
    ore_raw_token * boost_raw = (ore_raw_token *) malloc(sizeof(ore_raw_token) * (size_t) (n_boost > 0 ? n_boost : 1));
    if (!boost_raw) return 0;
    if (n_boost > 0) memcpy(boost_raw, d->raw, sizeof(ore_raw_token) * (size_t) n_boost);

    // Run plain unboosted decode once to obtain the reference sequence.
    if (!decode_active(s, proj, T, NULL, check_first ? PASS_FIRST : pass, check_first ? 0.f : first_blank_bias,
                       NULL, NULL, 0, NULL)) {
        free(boost_raw);
        return 0;
    }
    const int       n_plain   = d->n_raw;
    ore_raw_token * plain_raw = (ore_raw_token *) malloc(sizeof(ore_raw_token) * (size_t) (n_plain > 0 ? n_plain : 1));
    if (!plain_raw) {
        free(boost_raw);
        return 0;
    }
    if (n_plain > 0) memcpy(plain_raw, d->raw, sizeof(ore_raw_token) * (size_t) n_plain);

    d->n_raw       = 0;
    int plain_cur  = 0;
    int accepted   = 0;
    int ok         = 1;

    for (int si = 0; ok && si < n_spans; ++si) {
        int bi0 = spans[si].bi0;
        int bi1 = spans[si].bi1;
        if (bi0 < 0 || bi1 <= bi0 || bi1 > n_boost) continue;
        // Expand boosted span to whole words so partial pieces never splice unevenly.
        while (bi0 > 0 && !ore_piece_starts_word(m, boost_raw[bi0].id)) --bi0;
        while (bi1 < n_boost && !ore_piece_starts_word(m, boost_raw[bi1].id)) ++bi1;

        const int bf0 = boost_raw[bi0].step;
        const int bf1 =
            boost_raw[bi1 - 1].step + (boost_raw[bi1 - 1].duration > 0 ? boost_raw[bi1 - 1].duration : 1);

        // Find all plain tokens overlapping [bf0, bf1) and expand to whole words.
        int pi0 = n_plain, pi1 = 0;
        for (int j = 0; j < n_plain; ++j) {
            const int ps = plain_raw[j].step;
            const int pe = ps + (plain_raw[j].duration > 0 ? plain_raw[j].duration : 1);
            if (pe > bf0 && ps < bf1) {
                if (j < pi0) pi0 = j;
                if (j + 1 > pi1) pi1 = j + 1;
            }
        }
        if (pi0 < n_plain) {
            while (pi0 > 0 && !ore_piece_starts_word(m, plain_raw[pi0].id)) --pi0;
            while (pi1 < n_plain && !ore_piece_starts_word(m, plain_raw[pi1].id)) ++pi1;
        } else {
            // Boosted span sits in a blank region of the plain decode.
            pi0 = plain_cur;
            while (pi0 < n_plain && plain_raw[pi0].step < bf0) ++pi0;
            pi1 = pi0;
        }
        if (pi0 < plain_cur) continue;  // overlapping earlier span already resolved

        int accept = 0;
        if (pi1 > pi0 && raw_spans_equal_ignore_case(m, boost_raw + bi0, bi1 - bi0, plain_raw + pi0, pi1 - pi0)) {
            // Same letters case-insensitively (e.g. "codex" -> "Codex"): always safe.
            accept = 1;
        } else {
            int f0 = bf0;
            int f1 = bf1;
            if (pi1 > pi0) {
                const int pf0 = plain_raw[pi0].step;
                const int pf1 =
                    plain_raw[pi1 - 1].step + (plain_raw[pi1 - 1].duration > 0 ? plain_raw[pi1 - 1].duration : 1);
                if (pf0 < f0) f0 = pf0;
                if (pf1 > f1) f1 = pf1;
            }
            if (f0 < 0) f0 = 0;
            if (f0 >= T) f0 = T - 1;
            if (f1 <= f0) f1 = f0 + 1;
            if (f1 > T) f1 = T;

            int prefix[8];
            int n_pre     = 0;
            const int ps0 = pi0 > 8 ? pi0 - 8 : 0;
            for (int j = ps0; j < pi0; ++j) {
                if (!ore_piece_is_special(m, plain_raw[j].id)) prefix[n_pre++] = plain_raw[j].id;
            }
            int b_ids[64], p_ids[64];
            int nb_ids = 0, np_ids = 0;
            for (int j = bi0; j < bi1 && nb_ids < 64; ++j) b_ids[nb_ids++] = boost_raw[j].id;
            for (int j = pi0; j < pi1 && np_ids < 64; ++j) p_ids[np_ids++] = plain_raw[j].id;

            float ll_boost = -1e30f, ll_plain = -1e30f;
            if (nb_ids > 0 &&
                score_span_frames(s, proj, T, f0, f1, prefix, n_pre, b_ids, nb_ids, &ll_boost) == ORE_OK &&
                score_span_frames(s, proj, T, f0, f1, prefix, n_pre, p_ids, np_ids, &ll_plain) == ORE_OK) {
                const float total_gap = ll_boost - ll_plain;
                const float frame_gap = total_gap / (float) (f1 - f0);
                if (np_ids == 0) {
                    // Never insert a term into a blank gap unless audio strongly prefers it.
                    accept = (total_gap > 0.0f);
                } else {
                    // When the model itself chose the first piece of a taught
                    // word, allow one extra frame of evidence for its spelling.
                    // Retain the same per-frame veto and never relax insertions.
                    const int shared_start = np_ids > 1 && nb_ids > 1 && p_ids[0] == b_ids[0];
                    const float limit = ORE_SPAN_ACCEPT_TOTAL_GAP + (shared_start ? ORE_SPAN_ACCEPT_FRAME_GAP : 0.f);
                    accept = (total_gap >= limit && frame_gap >= ORE_SPAN_ACCEPT_FRAME_GAP);
                }
            }
        }

        if (accept) {
            accepted = 1;
            for (int j = plain_cur; ok && j < pi0; ++j) {
                if (!keep_token(d, plain_raw[j])) ok = 0;
            }
            for (int j = bi0; ok && j < bi1; ++j) {
                if (!keep_token(d, boost_raw[j])) ok = 0;
            }
            plain_cur = pi1;
        }
    }

    for (int j = plain_cur; ok && j < n_plain; ++j) {
        if (!keep_token(d, plain_raw[j])) ok = 0;
    }

    free(boost_raw);
    if (ok && check_first && !accepted) {
        ok = decode_active(s, proj, T, NULL, pass, first_blank_bias, NULL, NULL, 0, NULL);
        if (ok && lost_taught_reply(d, plain_raw, n_plain)) {
            memcpy(d->raw, plain_raw, sizeof(*plain_raw) * (size_t) n_plain);
            d->n_raw = n_plain;
        }
    }
    free(plain_raw);
    return ok;
}

// Few words give the recognizer little to tell languages apart by, and it can
// write "девять" as "Devite" or "два" as "dva". So a short reading that has a
// letter none of the person's languages has, or that is all in a-z when the
// person also writes in another alphabet, is read again from the same frames in
// the person's letters. The second reading wins when it is nearly as likely.
// Longer takes stay as they are. So does a reading in an alphabet the person has
// no keyboard for, and one spelled as another language of the same alphabet
// spells: they speak a language the keyboards don't tell about. "Антонімы" is
// spelled in no language, "Вірю" is Ukrainian. And a reading in a-z stays with a
// person who writes a Slavic language that way: Polish "nie" and Russian "не"
// sound the same, and 6 of 253 short Polish takes went over to Russian.
#define ORE_LETTERS_MAX_WORDS       4
#define ORE_LETTERS_ALPHABET_MARGIN 4.0    // nats, for the person's other alphabet
#define ORE_LETTERS_STRANGE_MARGIN  2.0    // nats, against a letter that isn't theirs
#define ORE_LETTERS_FLOOR           -20.0  // a first reading below it is a guess, and so is the second

static uint8_t letters_written(const struct ore_session * s) {
    uint8_t written = 0;
    for (int i = 0; i < s->dec.n_raw; ++i) written |= s->letters[s->dec.raw[i].id];
    return written;
}

// Whether one of the languages we know has every letter of the reading.
static int spelled_in_one_language(const struct ore_session * s) {
    for (size_t k = 0; k < sizeof(k_language_letters) / sizeof(k_language_letters[0]); ++k) {
        int all = 1;
        for (int i = 0; all && i < s->dec.n_raw; ++i) {
            const char * p   = s->m->vocab.piece[s->dec.raw[i].id];
            const size_t len = s->m->vocab.piece_len[s->dec.raw[i].id];
            for (size_t at = 0; all && at < len;) {
                uint32_t cp = 0;
                at += dec_utf8_cp(p + at, len - at, &cp);
                cp  = fold_letter(cp);
                all = !letter_alphabet(cp) || (cp >= 'a' && cp <= 'z') || language_has(&k_language_letters[k], cp);
            }
        }
        if (all) return 1;
    }
    return 0;
}

static int read_alphabets(struct ore_session * s, const float * proj, int T, uint8_t alphabets) {
    s->dec.alphabets  = alphabets;
    s->dec.want_score = 1;
    const int ok      = decode_greedy(s, proj, T, NULL, 0, 0.0f, NULL, NULL, 0, NULL);
    s->dec.alphabets  = 0;
    s->dec.want_score = 0;
    return ok;
}

static int keep_persons_letters(struct ore_session * s, const float * proj, int T) {
    ore_dec * d = &s->dec;
    if (!s->letters || d->n_raw == 0) return 1;
    int words = 0;
    for (int i = 0; i < d->n_raw; ++i) words += ore_piece_starts_word(s->m, d->raw[i].id);
    const uint8_t written  = letters_written(s);
    const uint8_t alphabet = written & (uint8_t) ~ORE_LETTERS_FOREIGN;
    const int     latin    = alphabet == ORE_LETTERS_LATIN;
    const uint8_t others   = latin && s->letters_slavic ? 0 : s->letters_mine & (uint8_t) ~ORE_LETTERS_LATIN;
    const int     strange  = (written & ORE_LETTERS_FOREIGN) != 0 && !spelled_in_one_language(s);
    if (words > ORE_LETTERS_MAX_WORDS || !alphabet || (alphabet & ~s->letters_mine)) return 1;
    if (!strange && !(latin && others)) return 1;
    // The dictionary knows this word as it is written here.
    if (holds_taught(s)) return 1;

    const int       n_first = d->n_raw;
    ore_raw_token * kept    = (ore_raw_token *) malloc(sizeof(ore_raw_token) * (size_t) n_first);
    if (!kept) return 0;
    memcpy(kept, d->raw, sizeof(ore_raw_token) * (size_t) n_first);
    int n_kept = n_first;

    // A word from the person's dictionary, which a plain reading does not
    // repeat, stays.
    int ok     = read_alphabets(s, proj, T, 0);
    int plain  = ok && d->n_raw == n_first && d->path_score >= ORE_LETTERS_FLOOR;
    for (int i = 0; plain && i < n_first; ++i) plain = d->raw[i].id == kept[i].id;
    const double first = d->path_score;
    double       best  = -INFINITY;

    uint8_t tries[4];
    int     n_tries = 0;
    if (strange) tries[n_tries++] = s->letters_mine;
    for (uint8_t one = ORE_LETTERS_CYRILLIC; one <= ORE_LETTERS_GREEK; one = (uint8_t) (one << 1)) {
        if ((others & one) && (latin || (alphabet & one))) tries[n_tries++] = one;
    }
    for (int i = 0; ok && plain && i < n_tries; ++i) {
        ok = read_alphabets(s, proj, T, tries[i]);
        const double margin = latin && tries[i] != s->letters_mine ? ORE_LETTERS_ALPHABET_MARGIN
                                                                    : ORE_LETTERS_STRANGE_MARGIN;
        if (!ok || !letters_written(s) || d->path_score <= first - margin || d->path_score <= best) continue;
        ore_raw_token * better = (ore_raw_token *) realloc(kept, sizeof(ore_raw_token) * (size_t) d->n_raw);
        if (!better) {
            ok = 0;
            break;
        }
        kept   = better;
        n_kept = d->n_raw;
        memcpy(kept, d->raw, sizeof(ore_raw_token) * (size_t) n_kept);
        best = d->path_score;
    }
    d->n_raw = 0;
    for (int i = 0; ok && i < n_kept; ++i) {
        ok = keep_token(d, kept[i]);
    }
    free(kept);
    return ok;
}

static const float * ensure_enc_proj(struct ore_session * s, const float * enc, int T, int reuse_proj) {
    const struct ore_model * m = s->m;
    ore_dec *                d = &s->dec;
    if (d->ext_enc_proj) return d->ext_enc_proj;
    const int JH = m->joint_hidden;
    if (reuse_proj && d->enc_proj.p && d->enc_proj.cap >= (size_t) T * (size_t) JH) {
        return (const float *) d->enc_proj.p;
    }
    if (!enc) return NULL;
    float *   pbuf = ore_buf_need(&d->enc_proj, (size_t) T * (size_t) JH);
    const int ntb  = ore_frame_blocks(T);
    float *   xp   = ore_buf_need(&s->in_a.xp, (size_t) ntb * (size_t) m->d_model * ORE_FB);
    const float * enc_w = ore_model_enc_w(m);
    if (!pbuf || !xp || !enc_w) return NULL;
    // The encoder's side of the joint network, for every frame at once.
    ore_pack16(enc, (size_t) m->d_model, T, m->d_model, 0, ntb, xp);
    {
        proj_ctx c = { s, enc_w, xp, T, pbuf };
        ore_parallel_for(s->pool, JH, 48, job_proj, &c);
    }
    for (int t = 0; t < T; ++t) {
        float * row = pbuf + (size_t) t * JH;
        for (int i = 0; i < JH; ++i) row[i] = row[i] + m->enc_b[i];
    }
    return pbuf;
}

static int ensure_decode_buffers(struct ore_session * s) {
    const struct ore_model * m  = s->m;
    ore_dec *                d  = &s->dec;
    const int                H  = m->pred_hidden, L = m->pred_layers, JH = m->joint_hidden;
    const int                NT = m->n_token_cls;
    float * pred_p = ore_buf_need(&d->pred_proj, (size_t) JH);
    float * st     = ore_buf_need(&d->state, (size_t) 4 * L * H);
    float * logits = ore_buf_need(&d->logits, (size_t) m->joint_n);
    float * probs  = ore_buf_need(&d->probs, (size_t) NT);
    float * boost  = ore_buf_need(&d->boosted, (size_t) NT);
    float * ga     = ore_buf_need(&d->gates, (size_t) 4 * H);
    float * re     = ore_buf_need(&d->recur, (size_t) 4 * H);
    float * act    = ore_buf_need(&d->act, (size_t) JH);
    float * xin    = ore_buf_need(&d->x, (size_t) H);
    return pred_p && st && logits && probs && boost && ga && re && act && xin;
}

int ore_decode(struct ore_session * s, const float * enc, int T, ore_scan scan) {
    ore_dec * d = &s->dec;
    d->n_raw    = 0;
    if (!ensure_decode_buffers(s)) return 0;

    const float * proj = ensure_enc_proj(s, enc, T, 0);
    if (!proj) return 0;

    // Cache projection pointer and frame count for post-decode ore_score_span().
    d->last_proj      = proj;
    d->last_T         = T;
    d->last_has_owner = s->has_owner;

    boost_span spans[64];
    int        n_overrides = 0, n_spans = 0;
    if (!decode_active(s, proj, T, d->boost, PASS_FIRST, 0.0f, &n_overrides, spans, 64, &n_spans)) return 0;
    if (d->boost && n_overrides > 0) {
        if (!verify_boosted_decode(s, proj, T, spans, n_spans, PASS_FIRST, 0.0f, 0)) return 0;
    }
    // A multi-frame blank duration jump before the first token can leap
    // straight past a word onset. Rescan the already-projected frames one step
    // at a time without any onset bias.
    if (d->n_raw == 0 && scan != ORE_SCAN_NONE) {
        n_overrides = 0;
        n_spans     = 0;
        if (!decode_active(s, proj, T, d->boost, PASS_FRAGMENT, 0.0f, &n_overrides, spans, 64, &n_spans)) {
            return 0;
        }
        if (d->boost && n_overrides > 0) {
            if (!verify_boosted_decode(s, proj, T, spans, n_spans, PASS_FRAGMENT, 0.0f, !s->has_owner)) return 0;
        }
    }
    return keep_persons_letters(s, proj, T);
}

int ore_decode_onset_rescue(struct ore_session * s, const float * enc, int T, float first_blank_bias, int reuse_proj) {
    ore_dec * d = &s->dec;
    d->n_raw    = 0;
    if (!ensure_decode_buffers(s)) return 0;
    const float * proj = ensure_enc_proj(s, enc, T, reuse_proj);
    if (!proj) return 0;
    d->last_proj      = proj;
    d->last_T         = T;
    d->last_has_owner = s->has_owner;
    boost_span spans[64];
    int        n_overrides = 0, n_spans = 0;
    if (!decode_active(s, proj, T, d->boost, PASS_RESCUE, first_blank_bias, &n_overrides, spans, 64, &n_spans)) return 0;
    if (d->boost && n_overrides > 0) {
        if (!verify_boosted_decode(s, proj, T, spans, n_spans, PASS_RESCUE, first_blank_bias, !s->has_owner)) return 0;
    }
    return 1;
}

// ---- public transducer inner-step API (see ore.h) ---------------------------

int ore_model_piece_info(const ore_model * m, int id, char * out, size_t out_cap, int * out_starts_word,
                         int * out_is_special) {
    if (!m || id < 0 || id >= m->vocab.n_tokens) return -1;
    if (out_starts_word) *out_starts_word = ore_piece_starts_word(m, id);
    if (out_is_special) *out_is_special = ore_piece_is_special(m, id);
    const size_t need = (size_t) m->vocab.piece_len[id] * 4u + 1u;
    char         stack[256];
    char *       tmp = need <= sizeof(stack) ? stack : (char *) malloc(need);
    if (!tmp) return -1;
    const size_t len = ore_piece_text(m, id, tmp);
    if (out && out_cap > 0) {
        const size_t copy = len < out_cap - 1 ? len : out_cap - 1;
        if (copy > 0) memcpy(out, tmp, copy);
        out[copy] = '\0';
    }
    if (tmp != stack) free(tmp);
    return (int) len;
}

int ore_model_decode_tokens(const ore_model * m, const int32_t * ids, int n_ids, char * out, size_t out_cap) {
    if (!m || n_ids < 0 || (n_ids > 0 && !ids)) return -1;
    size_t total = 0;
    char   stack[256];
    for (int i = 0; i < n_ids; ++i) {
        const int id = (int) ids[i];
        if (id < 0 || id >= m->vocab.n_tokens) return -1;
        if (ore_piece_is_special(m, id)) continue;
        const size_t need = (size_t) m->vocab.piece_len[id] * 4u + 1u;
        char *       tmp  = need <= sizeof(stack) ? stack : (char *) malloc(need);
        if (!tmp) return -1;
        const size_t len = ore_piece_text(m, id, tmp);
        if (out && out_cap > 0 && total < out_cap - 1) {
            const size_t avail = (out_cap - 1) - total;
            const size_t copy  = len < avail ? len : avail;
            if (copy > 0) memcpy(out + total, tmp, copy);
        }
        total += len;
        if (tmp != stack) free(tmp);
    }
    if (out && out_cap > 0) {
        out[total < out_cap - 1 ? total : out_cap - 1] = '\0';
    }
    return (int) total;
}

ore_status ore_session_pred_step(ore_session * s, const float * prev_state, int last_token, float * next_state,
                                 float * pred_out) {
    if (!s || !next_state || !pred_out) return ORE_ERR_INVALID;
    const struct ore_model * m = s->m;
    if (last_token >= m->n_token_cls) return ORE_ERR_INVALID;
    if (!ensure_decode_buffers(s)) return ORE_ERR_MEMORY;
    ore_dec *     d      = &s->dec;
    const size_t  hc_dim = (size_t) 2 * (size_t) m->pred_layers * (size_t) m->pred_hidden;
    const float * prev   = prev_state;
    if (!prev) {
        memset(d->state.p, 0, hc_dim * sizeof(float));
        prev = d->state.p;
    }
    predictor_step(s, prev, last_token < 0 ? -1 : last_token, next_state, pred_out, d->x.p, d->gates.p, d->recur.p);
    return ORE_OK;
}

ore_status ore_session_joint_eval(ore_session * s, const float * enc_frame, const float * pred_proj, int n_pred,
                                  float * logits_out) {
    if (!s || !enc_frame || n_pred < 0 || (n_pred > 0 && (!pred_proj || !logits_out))) return ORE_ERR_INVALID;
    if (n_pred == 0) return ORE_OK;
    const struct ore_model * m  = s->m;
    const int                JH = m->joint_hidden;
    const int                JN = m->joint_n;
    if (JH <= 0 || JN <= 0) return ORE_ERR_INVALID;
    ore_dec * d = &s->dec;

    for (int off = 0; off < n_pred; off += 8) {
        const int batch = ORE_MIN(8, n_pred - off);
        float *   acts  = ore_buf_need(&d->act, (size_t) batch * (size_t) JH);
        if (!acts) return ORE_ERR_MEMORY;
        const float * act_ptrs[8];
        float *       log_ptrs[8];
        for (int vi = 0; vi < batch; ++vi) {
            float *       ap = acts + (size_t) vi * (size_t) JH;
            const float * pp = pred_proj + (size_t) (off + vi) * (size_t) JH;
            for (int i = 0; i < JH; ++i) {
                const float v = enc_frame[i] + pp[i];
                ap[i]         = v > 0.0f ? v : 0.0f;
            }
            act_ptrs[vi] = ap;
            log_ptrs[vi] = logits_out + (size_t) (off + vi) * (size_t) JN;
        }
        gemv_mat_batch(s, &m->out_w, JN, JH, batch, act_ptrs, log_ptrs);
        for (int vi = 0; vi < batch; ++vi) {
            float * lg = log_ptrs[vi];
            for (int i = 0; i < JN; ++i) lg[i] += m->out_b[i];
        }
    }
    return ORE_OK;
}

// ---- marks for words that came without any --------------------------------------
//
// In hesitating English and in quick Russian the model can write a whole take
// without a comma, a full stop or a capital. It still hears where they belong:
// at such a place the mark is the second choice, a few nats behind writing
// nothing. So the settled words are read to the model once more, and between two
// words a mark needs a little less than usual to win. The words are given, not
// guessed again, which is why this pass can add marks and capitals and nothing
// else.
//
// It runs only on a text that ends in five or more words without a mark. Read
// text ends with a full stop, so it rarely gets here, and neither does a model
// that writes its own marks. A take left in the middle of a sentence gets a
// wrong full stop no more often than the model writes one itself. The numbers
// come from research/marks-2026-12.

#define ORE_BARE_WORDS 5
#define ORE_COMMA_LIFT        4.0f  // nats
#define ORE_STOP_LIFT         2.0f
#define ORE_STOP_LIFT_RUSSIAN 3.0f

typedef struct {
    int     first, end;  // its tokens
    uint8_t marked;      // a mark or a dash follows already
    uint8_t fixed;       // taught, or spelled with a capital: keeps its letters
    uint8_t is_i;        // "i", "i'm", "i've", ...
    uint8_t letter;      // one letter, as in "x m l"; 2 when it can be the article
    uint8_t number;      // a number or a part of one; 2 for "third", which only ends one
} mark_word;

static int is_mark(char c) { return c == '.' || c == ',' || c == '?' || c == '!' || c == ':' || c == ';'; }
static int is_lower(char c) { return c >= 'a' && c <= 'z'; }
static int is_ascii_alnum(char c) { return is_lower(c) || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'); }
static int is_russian(uint32_t cp) { return (cp >= 0x0410u && cp <= 0x044Fu) || cp == 0x0401u || cp == 0x0451u; }

// Words that English is full of. The short forms, which no other language has,
// come first and are enough alone. A few of the others are words elsewhere too,
// so a text needs two different ones. Left out because two of them do meet in
// another language: "to", "in", "was", "we", "of", "are", "do", "me", "also".
#define ORE_ENGLISH_ALONE 18

static int english_word(const char * w) {
    static const char * const k_words[] = {
        "i'm",   "i'd",   "i've",  "i'll",   "it's",  "that's", "what's", "let's", "can't", "don't", "doesn't",
        "didn't", "isn't", "won't", "we're",  "we've", "you're", "they're",
        "the",   "and",   "that",  "this",   "with",  "you",    "they",   "there", "what",  "which", "because",
        "would", "could", "should", "about", "think", "know",   "just",   "from",  "your",  "our",   "it",
        "but",   "were",  "when",  "yeah",   "not",   "then",   "some",   "been",  "into",  "than",  "now",
        "where", "how",   "very",  "i",      "my",    "is",     "can",    "have",  "need",  "want",  "please",
    };
    for (int i = 0; i < (int) (sizeof(k_words) / sizeof(k_words[0])); ++i) {
        if (strcmp(w, k_words[i]) == 0) return i;
    }
    return -1;
}

static int starts_with(const char * w, const char * start) {
    while (*start && *w == *start) ++w, ++start;
    return !*start;
}

// Words that Russian is full of and that the model's other two languages with
// these letters, Bulgarian and Ukrainian, do not have, so one is enough. Neither
// do they have the letters "ы", "э" and "ё". Left out because Serbian has them
// too: "или", "они", "где", "могу".
static int russian_word(const char * w) {
    static const char * const k_words[] = {
        "что", "чтобы", "это", "мне", "меня", "если", "только", "нет", "есть", "его", "ее", "еще", "когда",
        "нужно", "надо", "можно", "сейчас", "очень", "тоже", "к", "ко", "кто", "сегодня", "спасибо", "привет",
        "давай", "тебя", "пожалуйста", "хочу", "хотел", "хотела", "почему", "сколько", "моей", "моего", "себя",
        "ничего", "сделать", "конечно", "теперь", "здесь", "здравствуйте",
    };
    for (const char * c = w; *c; ++c) {
        if (starts_with(c, "ы") || starts_with(c, "э") || starts_with(c, "ё")) return 1;
    }
    for (size_t i = 0; i < sizeof(k_words) / sizeof(k_words[0]); ++i) {
        if (strcmp(w, k_words[i]) == 0) return 1;
    }
    return 0;
}

// True when `list`, words with spaces between them, holds `w`.
static int listed(const char * list, const char * w) {
    const size_t len = strlen(w);
    while (*list) {
        size_t n = 0;
        while (list[n] && list[n] != ' ') ++n;
        if (n > 0 && n == len && memcmp(list, w, n) == 0) return 1;
        list += n + (list[n] == ' ');
    }
    return 0;
}

// Someone who reads out "five, six, one" pauses after each, and marks there
// would keep the parts from becoming one number later. So 1 for a number in any
// form and for what is said inside one, 2 for "third", which can only end it,
// and 0 for every other word. RussianNumbers.swift has the same Russian words.
static int number_word(const char * w) {
    static const char k_numbers[] =
        "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen "
        "sixteen seventeen eighteen nineteen twenty thirty forty fifty sixty seventy eighty ninety hundred "
        "thousand million billion point minus plus dash "
        "ноль нуль ноля нуля нолю нулю нолём нолем нулём нулем ноле нуле один одна одно одни одного одной "
        "одному одним одном одну одною одних одними два две двух двум двумя три трёх трех трём трем тремя "
        "четыре четырёх четырех четырём четырем четырьмя пять пяти пятью шесть шести шестью семь семи "
        "семью восемь восьми восемью восьмью девять девяти девятью десять десяти десятью одиннадцать "
        "одиннадцати одиннадцатью двенадцать двенадцати двенадцатью тринадцать тринадцати тринадцатью "
        "четырнадцать четырнадцати четырнадцатью пятнадцать пятнадцати пятнадцатью шестнадцать шестнадцати "
        "шестнадцатью семнадцать семнадцати семнадцатью восемнадцать восемнадцати восемнадцатью "
        "девятнадцать девятнадцати девятнадцатью двадцать двадцати двадцатью тридцать тридцати тридцатью "
        "сорок сорока пятьдесят пятидесяти пятьюдесятью шестьдесят шестидесяти шестьюдесятью семьдесят "
        "семидесяти семьюдесятью восемьдесят восьмидесяти восемьюдесятью восьмьюдесятью девяносто "
        "девяноста сто ста двести двухсот двумстам двумястами двухстах триста трёхсот трехсот трёмстам "
        "тремстам тремястами трёхстах трехстах четыреста четырёхсот четырехсот четырёмстам четыремстам "
        "четырьмястами четырёхстах четырехстах пятьсот пятисот пятистам пятьюстами пятистах шестьсот "
        "шестисот шестистам шестьюстами шестистах семьсот семисот семистам семьюстами семистах восемьсот "
        "восьмисот восьмистам восемьюстами восьмьюстами восьмистах девятьсот девятисот девятистам "
        "девятьюстами девятистах тысяча тысячи тысяче тысячу тысячей тысячею тысяч тысячам тысячами "
        "тысячах миллион миллиона миллиону миллионом миллионе миллионы миллионов миллионам миллионами "
        "миллионах миллиард миллиарда миллиарду миллиардом миллиарде миллиарды миллиардов миллиардам "
        "миллиардами миллиардах полтора полторы полутора целая целой целую целых минус плюс тире дефис "
        "точка дробь слэш";
    static const char k_last[] =
        "first second third fourth fifth sixth seventh eighth ninth tenth eleventh twelfth thirteenth "
        "fourteenth fifteenth sixteenth seventeenth eighteenth nineteenth twentieth thirtieth fortieth "
        "fiftieth sixtieth seventieth eightieth ninetieth hundredth thousandth";
    // "Третьего", "двадцатом": a stem and the ending of an adjective.
    static const char * const k_stems[] = {
        "перв",  "втор",  "трет", "четверт", "четвёрт", "пят",  "шест", "седьм", "восьм", "девят",
        "десят", "одинн", "двен", "трин",    "четырн",  "семн", "восе", "двад",  "трид",  "сорок",
        "семид", "девян", "сот",  "двух",    "трех",    "трёх", "четы", "семис", "тысячн",
    };
    static const char k_endings[] = "ый ой ий го му ым им ом ем ая ья ую ью ое ье ей ые ых ми";
    for (const char * c = w; *c; ++c) {
        if (*c >= '0' && *c <= '9') return 1;
    }
    if (listed(k_numbers, w)) return 1;
    if (listed(k_last, w)) return 2;
    if (starts_with(w, "вторник") || starts_with(w, "пятниц")) return 0;
    const size_t len = strlen(w);
    for (size_t i = 0; i < sizeof(k_stems) / sizeof(k_stems[0]); ++i) {
        // An ending is two letters of two bytes.
        if (len >= strlen(k_stems[i]) + 4 && starts_with(w, k_stems[i]) && listed(k_endings, w + len - 4)) return 2;
    }
    return 0;
}

// Where "i" is a letter and not the speaker, as EnglishPronoun.swift has it.
static int names_a_letter(const char * w) {
    static const char * const k_words[] = { "variable", "index", "letter", "counter", "column",   "row",
                                            "the",      "a",     "an",     "small",   "lowercase" };
    for (size_t i = 0; i < sizeof(k_words) / sizeof(k_words[0]); ++i) {
        if (strcmp(w, k_words[i]) == 0) return 1;
    }
    return 0;
}

static int follows_a_letter(const char * w) {
    static const char * const k_words[] = { "in", "equals", "plus", "minus", "is", "from", "to" };
    for (size_t i = 0; i < sizeof(k_words) / sizeof(k_words[0]); ++i) {
        if (strcmp(w, k_words[i]) == 0) return 1;
    }
    return 0;
}

// Splits raw tokens into words. Returns their count, or 0 when the text is
// neither English nor Russian or does not end in a stretch without marks, which
// begins at `*first_bare`.
static int find_bare_words(const struct ore_session * s, const ore_raw_token * raw, int n_raw, mark_word * words,
                           int * first_bare, int * russian_text) {
    const struct ore_model * m = s->m;
    int                      n = 0, english = 0, different = 0, russian = 0, cyrillic = 0;
    uint8_t                  met[128] = { 0 };
    char                     before[128] = { 0 };  // the last word, in small letters
    for (int i = 0; i < n_raw;) {
        char   buf[sizeof(before)];
        size_t len = 0;
        int    j   = i;
        do {
            // Longer than any plain word: an address or a slip.
            if (len + (size_t) m->vocab.piece_len[raw[j].id] + 8 > sizeof(buf)) return 0;
            len += ore_raw_text(m, raw, n_raw, j++, buf + len);
        } while (j < n_raw && !ore_piece_starts_word(m, raw[j].id));
        buf[len]     = 0;
        char * word  = buf;
        while (*word == ' ') ++word;
        len -= (size_t) (word - buf);

        int      alnum = 0, capital = 0;
        uint32_t last = 0;
        for (size_t k = 0; k < len;) {
            uint32_t cp = 0;
            k += dec_utf8_cp(word + k, len - k, &cp);
            // Letters of other alphabets and accented ones. Quotes, dashes and
            // currency signs lie between the two ranges.
            if (!is_russian(cp) && ((cp >= 0xC0u && cp < 0x2000u) || cp >= 0x2E80u)) return 0;
            cyrillic |= is_russian(cp);
            alnum += is_russian(cp) || (cp < 0x80u && is_ascii_alnum((char) cp));
            capital += cp != cp_to_lower(cp);
            last = cp;
        }
        if (!alnum) {
            // A dash on its own parts the words around it as a mark does.
            if (n > 0) {
                words[n - 1].marked = 1;
                words[n - 1].end    = j;
            }
            i = j;
            continue;
        }
        mark_word * w = &words[n++];
        *w            = (mark_word) { i, j, 0, 0, 0, 0, 0 };
        w->marked     = is_mark(word[len - 1]) || word[len - 1] == '-' || (last >= 0x80u && !is_russian(last));
        w->fixed      = capital > 0;
        w->is_i       = word[0] == 'i' && (word[1] == '\'' || !is_ascii_alnum(word[1]));
        while (len > 0 && is_mark(word[len - 1])) word[--len] = 0;
        utf8_case_copy(word, word, 0);
        // "The index i", "for i in range": a name, and the model may decide.
        const int joined = n > 1 && !w[-1].marked;
        if (len == 1 && w->is_i && joined && names_a_letter(before)) w->is_i = 0;
        if (joined && w[-1].is_i && strcmp(before, "i") == 0 && follows_a_letter(word)) {
            w[-1].is_i   = 0;
            w[-1].letter = 1;
        }
        w->letter = len != 1 || !is_lower(word[0]) || w->is_i ? 0 : word[0] == 'a' ? 2 : 1;
        w->number = (uint8_t) number_word(word);
        memcpy(before, word, len + 1);
        russian += russian_word(word);
        const int common = english_word(word);
        if (common >= 0) {
            ++english;
            if (!met[common]) different += common < ORE_ENGLISH_ALONE ? 2 : 1;
            met[common] = 1;
        }
        i = j;
    }
    if (cyrillic ? russian == 0 || russian * 12 < n : different < 2 || english * 12 < n) return 0;
    for (int i = 0; cyrillic && i < n; ++i) words[i].is_i = 0;
    int bare = n;
    while (bare > 0 && !words[bare - 1].marked) --bare;
    if (n - bare < ORE_BARE_WORDS) return 0;
    *first_bare   = bare;
    *russian_text = cyrillic;

    // Taught words keep the spelling the person gave them.
    const struct ore_trie * bo = s->dec.boost;
    for (int state = 0, i = 0, w = 0; bo && i < n_raw; ++i) {
        state = ore_trie_next(bo, state, raw[i].id, NULL);
        if (!ore_trie_state_is_end(bo, state)) continue;
        const int from = i + 1 - ore_trie_state_depth(bo, state);
        while (w > 0 && words[w].first > from) --w;
        for (; w < n && words[w].first <= i; ++w) {
            if (words[w].end <= from) continue;
            words[w].fixed = 1;
            // No mark inside a term of several words.
            if (words[w].end <= i) words[w].marked = 1;
        }
        if (w == n) --w;
    }
    // Nor inside one that the dictionary puts right: it would not know it with a comma.
    int       known = 1;
    uint8_t * holds = find_taught(s, raw, n_raw, &known);
    for (int w = 0; holds && w < n; ++w) words[w].marked |= (holds[words[w].first] & TAUGHT_GOES_ON) != 0;
    free(holds);
    return known ? n : 0;
}

// The pieces that spell token `id` with its first letter large. Returns their
// count, 0 when there is none.
static int capital_pieces(const struct ore_model * m, const piece_map * pm, int id, int out[8]) {
    char         buf[64];
    const size_t n = m->vocab.piece_len[id];
    if (n <= k_marker_len || n > sizeof(buf) || !ore_piece_starts_word(m, id)) return 0;
    memcpy(buf, m->vocab.piece[id], n);
    uint32_t cp = 0;
    dec_utf8_cp(buf + k_marker_len, n - k_marker_len, &cp);
    // A large letter takes as many bytes as the small one.
    if (!(cp < 0x80u || is_russian(cp)) || cp_to_upper(cp) == cp) return 0;
    enc_utf8_cp(cp_to_upper(cp), buf + k_marker_len);
    int count = 0;
    for (size_t i = 0; i < n; ++count) {
        size_t l     = n - i;
        int    piece = -1;
        while (l > 0 && (piece = piece_map_find(m, pm, buf + i, l)) < 0) --l;
        if (piece < 0 || count == 8) return 0;
        out[count] = piece;
        i += l;
    }
    return count;
}

// The prediction after one more token. `*next` holds the newest state.
static void feed_token(struct ore_session * s, float ** cur, float ** next, int id) {
    ore_dec * d    = &s->dec;
    float *   swap = *cur;
    *cur           = *next;
    *next          = swap;
    predictor_step(s, *cur, id, *next, d->pred_proj.p, d->x.p, d->gates.p, d->recur.p);
}

// Scores a few tokens and every duration at one frame.
static void joint_rows(struct ore_session * s, const float * ep, const int * ids, int n, float * logits) {
    const struct ore_model * m      = s->m;
    const int                JH     = m->joint_hidden;
    const float *            pred_p = s->dec.pred_proj.p;
    float *                  act    = s->dec.act.p;
    for (int i = 0; i < JH; ++i) {
        const float summed = ep[i] + pred_p[i];
        act[i]             = summed > 0.f ? summed : 0.f;
    }
    const size_t row = m->out_w.q80 ? (size_t) (JH / ORE_Q80_BLOCK) * ORE_Q80_BYTES : (size_t) JH;
    for (int i = 0; i <= n; ++i) {
        const int         at   = i < n ? ids[i] : m->n_token_cls;
        const int         rows = i < n ? 1 : m->n_dur;
        const ore_dec_mat w    = { m->out_w.q80 ? m->out_w.q80 + (size_t) at * row : NULL,
                                   m->out_w.f32 ? m->out_w.f32 + (size_t) at * row : NULL };
        gemv_mat(s, &w, rows, JH, act, logits + at);
        for (int k = at; k < at + rows; ++k) logits[k] += m->out_b[k];
    }
}

// True when `b` is `a` with nothing but marks put in and letters made large.
static int only_marks_differ(const struct ore_model * m, const ore_raw_token * a, int na, const ore_raw_token * b,
                             int nb, const int mark_ids[3]) {
    char   ta[512], tb[512];
    size_t la = 0, lb = 0, ia = 0, ib = 0;
    int    i = 0, j = 0;
    for (;;) {
        while (ia == la && i < na) {
            if (m->vocab.piece_len[a[i].id] + 8 > sizeof(ta)) return 0;
            la = ore_raw_text(m, a, na, i++, ta);
            ia = 0;
        }
        while (ib == lb && j < nb) {
            // Pieces of the pass that are marks and are not the next of `a`.
            const int id   = b[j].id;
            const int mark = id == mark_ids[0] || id == mark_ids[1] || id == mark_ids[2];
            if (mark && !(ia < la && ta[ia] == m->vocab.piece[id][0])) {
                ++j;
                continue;
            }
            if (m->vocab.piece_len[id] + 8 > sizeof(tb)) return 0;
            lb = ore_raw_text(m, b, nb, j++, tb);
            ib = 0;
        }
        if (ia == la || ib == lb) return ia == la && ib == lb;
        uint32_t ca = 0, cb = 0;
        ia += dec_utf8_cp(ta + ia, la - ia, &ca);
        ib += dec_utf8_cp(tb + ib, lb - ib, &cb);
        if (ca != cb && cp_to_upper(ca) != cb) return 0;
    }
}

void ore_restore_marks(struct ore_session * s, int opens_text) {
    const struct ore_model * m    = s->m;
    ore_dec *                d    = &s->dec;
    const float *            proj = d->last_proj;
    const int                T = d->last_T, n_raw = d->n_raw, JH = m->joint_hidden;
    if (s->marks_off || !proj || T <= 0 || n_raw < ORE_BARE_WORDS) return;

    mark_word * words = (mark_word *) malloc(sizeof(*words) * (size_t) n_raw);
    // Room for a mark after every token and eight pieces for its capital.
    ore_raw_token * out = NULL;
    piece_map       pm;
    int             bare = 0, russian = 0;
    const int       n    = words ? find_bare_words(s, d->raw, n_raw, words, &bare, &russian) : 0;
    if (!n || !ensure_piece_map(s, &pm) || !ensure_decode_buffers(s)) goto done;
    const int marks[3] = { piece_map_find(m, &pm, ",", 1), piece_map_find(m, &pm, ".", 1),
                           piece_map_find(m, &pm, "?", 1) };
    if (marks[0] < 0 || marks[1] < 0 || marks[2] < 0) goto done;
    out = (ore_raw_token *) malloc(sizeof(*out) * (size_t) n_raw * 9);
    if (!out) goto done;

    const float  stop_lift = russian ? ORE_STOP_LIFT_RUSSIAN : ORE_STOP_LIFT;
    const size_t hc        = (size_t) 2 * m->pred_layers * m->pred_hidden;
    float *      cur       = d->state.p, *nxt = cur + hc;
    float *      logits    = d->logits.p;
    int          n_out = 0, fed = 0, stopped = 0;
    while (n_out < words[bare].first) {
        out[n_out] = d->raw[n_out];
        ++n_out;
    }
    // The words are read as if a full stop stood before them: a model that has
    // just seen a mark is readier to write the next one.
    memset(cur, 0, sizeof(float) * hc);
    predictor_step(s, cur, -1, nxt, d->pred_proj.p, d->x.p, d->gates.p, d->recur.p);
    feed_token(s, &cur, &nxt, marks[1]);
    for (int i = bare; i < n; ++i) {
        // Bring the prediction up to the word's first token.
        while (fed < n_out) feed_token(s, &cur, &nxt, out[fed++].id);
        const mark_word *   w     = &words[i];
        const ore_raw_token head  = d->raw[w->first];
        int                 pieces[8];
        int                 large = 0;
        if (!w->fixed && (large = capital_pieces(m, &pm, head.id, pieces)) > 0 && !w->is_i && !stopped) {
            const int ids[2] = { head.id, pieces[0] };
            const int at     = head.step < T ? head.step : T - 1;
            joint_rows(s, proj + (size_t) at * JH, ids, 2, logits);
            if ((i == 0 && !opens_text) || logits[pieces[0]] <= logits[head.id]) large = 0;
        }
        for (int k = 0; k < large; ++k) {
            out[n_out]    = head;
            out[n_out].id = pieces[k];
            if (k + 1 < large) out[n_out].duration = 0;
            ++n_out;
        }
        for (int k = w->first + (large > 0); k < w->end; ++k) out[n_out++] = d->raw[k];
        stopped = 0;
        // A number stays in one piece: nothing goes between "six hundred" and "seventy".
        if (w->marked || (w->number == 1 && i + 1 < n && words[i + 1].number)) continue;

        while (fed < n_out) feed_token(s, &cur, &nxt, out[fed++].id);
        // No sentence ends between the letters of a name spelled out: "the at m".
        const int spelled = w->letter || (i + 1 < n && words[i + 1].letter == 1);
        // Every frame the model looks at from this word's end to the next word.
        const ore_raw_token tail = d->raw[w->end - 1];
        const int           next = i + 1 < n ? d->raw[words[i + 1].first].id : -1;
        const int           hi   = ORE_MIN(T - 1, i + 1 < n ? d->raw[words[i + 1].first].step : T - 1);
        const int           from = tail.step + tail.duration;
        for (int t = ORE_MIN(from, hi); t <= hi;) {
            const int ids[5] = { marks[0], marks[1], marks[2], m->blank_id, next };
            joint_rows(s, proj + (size_t) t * JH, ids, next < 0 ? 4 : 5, logits);
            float rest = logits[m->blank_id];
            if (next >= 0 && logits[next] > rest) rest = logits[next];
            // Nothing follows the last word, so no comma does either.
            const int   stop       = logits[marks[2]] > logits[marks[1]] ? marks[2] : marks[1];
            const float stop_lead  = spelled ? -1.f : logits[stop] + stop_lift - rest;
            const float comma_lead = next < 0 ? -1.f : logits[marks[0]] + ORE_COMMA_LIFT - rest;
            if (stop_lead > 0.f || comma_lead > 0.f) {
                stopped = stop_lead >= comma_lead;
                // The mark takes no time: the word before keeps its end.
                out[n_out++] = (ore_raw_token) { stopped ? stop : marks[0], tail.p, from, 0, 0.f };
                break;
            }
            const int skip = m->durations[argmax(logits + m->n_token_cls, m->n_dur)];
            t              = t < hi ? ORE_MIN(hi, t + ORE_MAX(1, skip)) : hi + 1;
        }
    }
    if (only_marks_differ(m, d->raw, n_raw, out, n_out, marks)) {
        free(d->raw);
        d->raw     = out;
        d->n_raw   = n_out;
        d->cap_raw = n_raw * 9;
        out        = NULL;
    }
done:
    free(out);
    free(words);
}

// ---- letters nobody said -----------------------------------------------------------
//
// In hesitating English the model can write the start of a word that was broken
// off, a hum or a breath as a letter of its own: "so s we can", "it was f fine".
// A letter said by its name, as in "vitamin c", owns its frames, and the text is
// far less likely there without it. For a stray one the two are close. So the
// frames from the word before to the word after are read twice, with the letter
// and without it, and it goes when it adds too little. The other words keep their
// letters and their times.
//
// Only between two plain words of an English text. Letters beside other letters
// ("x m l"), numbers ("q four") or a name without a vowel ("df s"), letters with a
// mark or a capital, and taught words stay, and so do the words "a", "i" and "v"
// for "versus". "The" and "a" ask for a noun, so "the h in" stays as well, while
// "the w when" is a word begun twice. The numbers come from
// research/letters-2026-12.

#define ORE_LETTER_GAIN 2.0f  // nats

typedef struct {
    int     first;    // its first token
    char    letter;   // the lone small letter, 0 for every other word
    char    start;    // the first letter, small
    uint8_t plain;    // a word that can stand beside a stray letter
    uint8_t article;  // "the", "a" or "an"
} letter_word;

static int is_plain_word(const char * w) {
    static const char * const k_numbers[] = {
        "zero",     "one",     "two",       "three",    "four",     "five",   "six",    "seven",  "eight", "nine",
        "ten",      "eleven",  "twelve",    "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen",
        "nineteen", "twenty",  "thirty",    "forty",    "fifty",    "sixty",  "seventy", "eighty", "ninety", "hundred",
    };
    if (!w[0] || !w[1]) return w[0] == 'a' || w[0] == 'i';
    for (size_t i = 0; i < sizeof(k_numbers) / sizeof(k_numbers[0]); ++i) {
        if (strcmp(w, k_numbers[i]) == 0) return 0;
    }
    int vowel = 0;
    for (; *w; ++w) {
        if (*w >= '0' && *w <= '9') return 0;
        vowel |= *w == 'a' || *w == 'e' || *w == 'i' || *w == 'o' || *w == 'u' || *w == 'y';
    }
    return vowel;
}

// Splits raw tokens into words, with one more entry for the end. Returns their
// count, or 0 when the text is not English or has no lone letter.
static int find_lone_letters(const struct ore_session * s, const ore_raw_token * raw, int n_raw, letter_word * words) {
    const struct ore_model * m = s->m;
    int                      n = 0, english = 0, different = 0, letters = 0;
    uint8_t                  met[128] = { 0 };
    for (int i = 0; i < n_raw;) {
        char      buf[128];
        size_t    len   = 0;
        const int first = i;
        do {
            // Longer than any word of plain English: an address or a slip.
            if (len + (size_t) m->vocab.piece_len[raw[i].id] + 8 > sizeof(buf)) return 0;
            len += ore_raw_text(m, raw, n_raw, i++, buf + len);
        } while (i < n_raw && !ore_piece_starts_word(m, raw[i].id));
        buf[len] = 0;
        for (size_t k = 0; k < len;) {
            uint32_t cp = 0;
            k += dec_utf8_cp(buf + k, len - k, &cp);
            // Letters of other alphabets and accented ones, as for the marks.
            if ((cp >= 0xC0u && cp < 0x2000u) || cp >= 0x2E80u) return 0;
        }
        char * word = buf;
        while (*word == ' ') ++word;
        letter_word * w = &words[n++];
        *w              = (letter_word) { .first = first };
        if (is_lower(word[0]) && !word[1] && word[0] != 'a' && word[0] != 'i' && word[0] != 'v') {
            w->letter = word[0];
            ++letters;
            continue;
        }
        while (len > 0 && is_mark(buf[len - 1])) buf[--len] = 0;
        utf8_case_copy(word, word, 0);
        w->start         = word[0];
        w->plain         = (uint8_t) is_plain_word(word);
        w->article       = strcmp(word, "the") == 0 || strcmp(word, "a") == 0 || strcmp(word, "an") == 0;
        const int common = english_word(word);
        if (common >= 0) {
            ++english;
            if (!met[common]) different += common < ORE_ENGLISH_ALONE ? 2 : 1;
            met[common] = 1;
        }
    }
    words[n].first = n_raw;
    if (!letters || different < 2 || english * 12 < n) return 0;

    const struct ore_trie * bo = s->dec.boost;
    for (int state = 0, i = 0; bo && i < n_raw; ++i) {
        state = ore_trie_next(bo, state, raw[i].id, NULL);
        if (!ore_trie_state_is_end(bo, state)) continue;
        const int from = i + 1 - ore_trie_state_depth(bo, state);
        for (int w = 0; w < n; ++w) {
            if (words[w].first <= i && words[w + 1].first > from) words[w].letter = 0;
        }
    }
    int       known = 1;
    uint8_t * holds = find_taught(s, raw, n_raw, &known);
    for (int w = 0; holds && w < n; ++w) {
        if (holds[words[w].first]) words[w].letter = 0;
    }
    free(holds);
    return known ? n : 0;
}

void ore_drop_stray_letters(struct ore_session * s) {
    ore_dec *       d     = &s->dec;
    ore_raw_token * raw   = d->raw;
    const int       n_raw = d->n_raw, T = d->last_T;
    if (s->marks_off || !d->last_proj || T <= 0 || n_raw < 3) return;

    letter_word * words = (letter_word *) malloc(sizeof(*words) * ((size_t) n_raw + 1));
    int *         ids   = (int *) malloc(sizeof(*ids) * (size_t) n_raw);
    const int     n     = words && ids ? find_lone_letters(s, raw, n_raw, words) : 0;
    int           kept  = 0;  // tokens that stay, at the front of `raw` and `ids`
    for (int w = 0, next; w < n; w = next) {
        // "f f f after" is weighed as one.
        next = w + 1;
        while (words[w].letter && next < n && words[next].letter == words[w].letter) ++next;
        const int from = words[w].first, count = words[next].first - from;
        const int weigh = words[w].letter && w > 0 && next < n && words[w - 1].plain && words[next].plain &&
                          (!words[w - 1].article || words[next].start == words[w].letter);
        // Words from another encoding (Voice Lock looked into a gap again) are not
        // in these frames.
        const int end   = weigh ? words[next + 1].first : from + count;
        const int known = end <= d->other_from || from >= d->other_to;
        for (int i = from; i < end; ++i) ids[kept + i - from] = raw[i].id;
        if (weigh && known) {
            const ore_raw_token before = raw[kept - 1], last = raw[end - 1];
            const int           f0     = ORE_MIN(before.step + before.duration, T - 1);
            const int           f1     = ORE_MIN(ORE_MAX(last.step + ORE_MAX(1, last.duration), f0 + 1), T);
            const int           near   = ORE_MIN(kept, 8);
            const int *         start  = ids + kept;
            float               with = 0.f, without = 0.f;
            if (score_span_frames(s, d->last_proj, T, f0, f1, start - near, near, start, end - from, &with) == ORE_OK &&
                score_span_frames(s, d->last_proj, T, f0, f1, start - near, near, start + count, end - from - count,
                                  &without) == ORE_OK &&
                with - without < ORE_LETTER_GAIN) {
                continue;
            }
        }
        memmove(raw + kept, raw + from, sizeof(*raw) * (size_t) count);
        kept += count;
    }
    if (n) d->n_raw = kept;
    free(ids);
    free(words);
}

// ---- words that were not meant ---------------------------------------------------
//
// While the next thought loads, the mouth goes on: "it's, like, we should we should
// wait". An editor crosses such words out, and the frames already tell them apart:
// one row of weights over a word's mean frame (after joint.enc) says how sure it is
// that the word would go. The words themselves are not looked at, so "like" goes in
// "it was like really late" and stays in "I like it".
//
// The row belongs to one voice, so it is only used with that model. "Uh" and "um"
// stay for the text steps, which know them in every language. A number, a name, a
// "not", a taught word, "scratch that" and the "like" of "like 10 minutes" never go,
// and neither does the run of words around one: half a false start reads worse than
// a whole one. The "I mean" of "on Tuesday, I mean, on Wednesday" stays too, because
// the text steps read it and take the first day out. The row and its threshold come
// from research/not-meant-2026-12.

typedef struct {
    int     first, end;   // its tokens
    int     mark;         // the first of its closing marks, `end` without any
    char    last;         // its last closing mark, 0 without one
    uint8_t go;           // 1 = crossed out
    uint8_t asked;        // the row may say so: not a hum, and its frames are known
    uint8_t cyrillic;     // begins with a Russian letter
    uint8_t stay;         // never crossed out
    uint8_t capital;      // begins with a large letter
    uint8_t sentence;     // the first word of a sentence
    uint8_t amount;       // a number, or a word of how much or how long
    uint8_t value;        // an amount, a name or a day: what people correct out loud
    char    text[24];     // small letters, for telling a repeat
} meant_word;

// Whether `w` stands in a list of words with a space between them.
static int one_of(const char * w, const char * list) {
    const size_t n = strlen(w);
    for (const char * at = n > 0 ? strstr(list, w) : NULL; at; at = strstr(at + 1, w)) {
        if ((at == list || at[-1] == ' ') && (at[n] == ' ' || at[n] == 0)) return 1;
    }
    return 0;
}

static int denies(const char * w) {
    const size_t n = strlen(w);
    return one_of(w, "no not never none nothing without cannot не нет ни без") ||
           (n > 3 && strcmp(w + n - 3, "n't") == 0);
}

static int hums(const char * w) { return one_of(w, "uh um uhm er"); }

static int measures(const char * w) {
    return one_of(w, "dozen dozens couple few half third thirds quarter quarters second seconds minute minutes "
                     "hour hours day days week weeks month months year years decade decades mile miles meter meters "
                     "metre metres kilometer kilometers kilometre kilometres");
}

// Makes a guess of the amount after it.
static int guesses(const char * w) { return one_of(w, "like типа"); }

// The verb of a command that takes the last sentence back: "scratch that".
static int takes_back(const char * w) { return one_of(w, "scratch отмени удали сотри забудь"); }

// A word people correct a day, a name or a number with. "No" is among those that deny.
static int corrects(const char * w) {
    return one_of(w, "mean sorry wait actually rather oops make "
                     "есть ой вернее точнее извини извините прости стоп подожди хотя");
}

static int a_day(const char * w) {
    static const char * const k_stems[] = { "понедельник", "вторник", "сред",  "четверг", "пятниц", "суббот",
                                            "воскресен",   "январ",   "феврал", "март",   "апрел",  "июн",
                                            "июл",         "август",  "сентябр", "октябр", "ноябр",  "декабр" };
    if (one_of(w, "today tomorrow yesterday tonight monday tuesday wednesday thursday friday saturday sunday "
                  "january february march april june july august september october november december "
                  "сегодня завтра послезавтра вчера позавчера май мая мае маю")) {
        return 1;
    }
    for (size_t i = 0; i < sizeof(k_stems) / sizeof(k_stems[0]); ++i) {
        if (strncmp(w, k_stems[i], strlen(k_stems[i])) == 0) return 1;
    }
    return 0;
}

// How sure the frames of these tokens are that the word was not meant.
static float not_meant(const struct ore_session * s, const ore_word_row * row, const ore_raw_token * raw, int first, int mark) {
    const int             JH = s->m->joint_hidden, T = s->dec.last_T;
    const int             from = ORE_MIN(raw[first].step, T - 1);
    const int             to   = ORE_MIN(ORE_MAX(raw[mark - 1].step + raw[mark - 1].duration, from + 1), T);
    float                 sum  = 0.f;
    for (int t = from; t < to; ++t) {
        const float * frame = s->dec.last_proj + (size_t) t * JH;
        for (int i = 0; i < JH; ++i) sum += frame[i] * (float) row->weight[i];
    }
    return sum * row->scale / (float) (to - from) + row->bias;
}

static int find_words_said(const struct ore_session * s, const ore_raw_token * raw, int n_raw, int opens_text,
                           meant_word * words) {
    const struct ore_model * m      = s->m;
    int                      n      = 0;
    int                      opens  = opens_text;
    int                      english = 0, different = 0, russian = 0;
    uint8_t                  met[128] = { 0 };
    for (int i = 0; i < n_raw;) {
        meant_word * w = &words[n];
        memset(w, 0, sizeof(*w));
        w->first      = i;
        char     buf[256];
        size_t   len = 0;
        int      number = 0, other = 0;
        do {
            if (len + (size_t) m->vocab.piece_len[raw[i].id] + 8 > sizeof(buf)) return 0;
            const size_t before = len;
            len += ore_raw_text(m, raw, n_raw, i, buf + len);
            int says = 0;
            for (size_t k = before; k < len; ++k) {
                const unsigned char c = (unsigned char) buf[k];
                says |= c >= 0x80u || is_ascii_alnum((char) c) || c == '\'';
                number |= c >= '0' && c <= '9';
                other |= c >= 0x80u ? 0 : !(is_ascii_alnum((char) c) || c == '\'' || c == ' ' || is_mark((char) c));
            }
            ++i;
            if (says) w->mark = i;
        } while (i < n_raw && !ore_piece_starts_word(m, raw[i].id));
        w->end   = i;
        buf[len] = 0;
        char * word = buf;
        while (*word == ' ') ++word;
        if (!w->mark) {
            // Marks or a dash on their own belong to the word before.
            w->mark = w->first;
            w->stay = 1;
        }
        len = strlen(word);
        w->last = len > 0 && is_mark(word[len - 1]) ? word[len - 1] : 0;
        while (len > 0 && is_mark(word[len - 1])) word[--len] = 0;
        uint32_t cp = 0;
        if (len > 0) dec_utf8_cp(word, len, &cp);
        w->capital  = cp != cp_to_lower(cp);
        w->sentence = (uint8_t) opens;
        opens       = w->last == '.' || w->last == '?' || w->last == '!';
        const int is_i = word[0] == 'I' && (word[1] == 0 || word[1] == '\'');
        utf8_case_copy(word, word, 0);
        number |= number_word(word);
        const int name = w->capital && !w->sentence && !is_i;
        w->amount      = (uint8_t) (number || measures(word));
        w->value       = (uint8_t) (w->amount || name || a_day(word));
        w->stay |= number || other || name || denies(word) || takes_back(word);
        if (len < sizeof(w->text)) memcpy(w->text, word, len + 1);
        // Words from another encoding are not in these frames.
        const int known = w->end <= s->dec.other_from || w->first >= s->dec.other_to;
        w->asked        = (uint8_t) (!hums(word) && w->mark > w->first && known);
        w->cyrillic     = (uint8_t) is_russian(cp);
        russian += russian_word(word);
        const int common = english_word(word);
        if (common >= 0) {
            ++english;
            if (!met[common]) different += common < ORE_ENGLISH_ALONE ? 2 : 1;
            met[common] = 1;
        }
        ++n;
    }
    // Each row knows the language of its lessons and no other: in French the English
    // one takes "faire" out of "pour ce faire".
    const ore_word_row * latin    = different >= 2 && english * 12 >= n ? m->not_meant : NULL;
    const ore_word_row * cyrillic = russian > 0 && russian * 12 >= n ? m->not_meant_russian : NULL;
    for (int i = 0; i < n; ++i) {
        meant_word *         w   = &words[i];
        const ore_word_row * row = w->cyrillic ? cyrillic : latin;
        w->go = w->asked && row && not_meant(s, row, raw, w->first, w->mark) > row->sure;
    }
    // "It takes like 10 minutes" is a guess, and without the "like" a fact.
    for (int i = 0; i + 1 < n; ++i) {
        const int a = i + 2 < n && (strcmp(words[i + 1].text, "a") == 0 || strcmp(words[i + 1].text, "an") == 0);
        words[i].stay |= guesses(words[i].text) && words[i + 1 + a].amount;
    }
    const struct ore_trie * bo = s->dec.boost;
    for (int state = 0, i = 0; bo && i < n_raw; ++i) {
        state = ore_trie_next(bo, state, raw[i].id, NULL);
        if (!ore_trie_state_is_end(bo, state)) continue;
        const int from = i + 1 - ore_trie_state_depth(bo, state);
        for (int w = 0; w < n; ++w) {
            if (words[w].first <= i && words[w].end > from) words[w].stay = 1;
        }
    }
    int       known = 1;
    uint8_t * holds = find_taught(s, raw, n_raw, &known);
    for (int w = 0; holds && w < n; ++w) words[w].stay |= holds[words[w].first] != 0;
    free(holds);
    return known ? n : 0;
}

// The words [a, b) said again right after them.
static int said_again(const meant_word * words, int n, int a, int b) {
    if (b + (b - a) > n) return 0;
    for (int i = a; i < b; ++i) {
        if (!words[i].text[0] || strcmp(words[i].text, words[i + b - a].text) != 0) return 0;
    }
    return 1;
}

// The words [a, b) correct what stands before them: "on Tuesday, I mean, on Wednesday".
static int correction(const meant_word * words, int n, int a, int b) {
    int says = 0, before = 0, after = 0;
    for (int i = a; i < b; ++i) says |= corrects(words[i].text);
    for (int i = ORE_MAX(a - 3, 0); i < a; ++i) before |= words[i].value;
    for (int i = b; i < ORE_MIN(b + 3, n); ++i) after |= words[i].value;
    return says && before && after;
}

// How many words before [a, b) are said again right after it: "how files get, you know,
// get handled". "It's very, you know, very good" is meant, and so are two numbers.
static int started_again(const meant_word * words, int n, int a, int b) {
    for (int len = 3; len > 0; --len) {
        if (a < len || b + len > n) continue;
        int same = len > 1 || !(words[a - 1].amount || one_of(words[a - 1].text, "very really so очень"));
        for (int i = 0; i < len && same; ++i) {
            const meant_word * was = &words[a - len + i];
            same = !was->go && was->text[0] && strcmp(was->text, words[b + i].text) == 0 && !strchr(".?!", was->last ? was->last : ' ');
        }
        if (same) return len;
    }
    return 0;
}

void ore_cross_out(struct ore_session * s, int opens_text) {
    const struct ore_model * m = s->m;
    ore_dec *                d = &s->dec;
    const ore_raw_token *    raw   = d->raw;
    const int                n_raw = d->n_raw;
    if (!s->crossing_out || !(m->not_meant || m->not_meant_russian) || !d->last_proj || d->last_T <= 0 || n_raw < 2) return;

    meant_word *    words = (meant_word *) malloc(sizeof(*words) * (size_t) n_raw);
    ore_raw_token * out   = NULL;  // room for eight pieces for every capital
    piece_map       pm;
    const int       n    = words ? find_words_said(s, raw, n_raw, opens_text, words) : 0;
    for (int a = 0, b; a < n; a = b) {
        b = a + 1;
        if (!words[a].go) continue;
        while (b < n && words[b].go) ++b;
        // A repeat of a name or a number may go, because it is still there once.
        const int again = said_again(words, n, a, b);
        int       held  = correction(words, n, a, b);
        for (int i = a; i < b; ++i) held |= words[i].stay;
        if (held && !again) {
            for (int i = a; i < b; ++i) words[i].go = 0;
        } else if (!again) {
            for (int i = a - started_again(words, n, a, b); i < a; ++i) words[i].go = 1;
        }
    }
    int left = 0;
    for (int i = 0; i < n; ++i) left += !words[i].go && (words[i].stay || words[i].end > words[i].first);
    // A take of nothing but such words is what was said.
    if (!n || left == 0 || left == n || !ensure_piece_map(s, &pm)) goto done;
    out = (ore_raw_token *) malloc(sizeof(*out) * (size_t) n_raw * 9);
    if (!out) goto done;

    int n_out = 0, kept = -1;  // the last word that stayed
    int kept_mark = 0;         // where its marks begin in `out`
    for (int a = 0, b; a < n; a = b) {
        b = a + 1;
        if (!words[a].go) {
            for (int i = words[a].first; i < words[a].end; ++i) {
                if (i == words[a].mark) kept_mark = n_out;
                out[n_out++] = raw[i];
            }
            if (words[a].mark == words[a].end) kept_mark = n_out;
            kept = a;
            continue;
        }
        while (b < n && words[b].go) ++b;
        const meant_word * last  = &words[b - 1];
        const int          stops = last->last == '.' || last->last == '?' || last->last == '!';
        if (kept >= 0 && !words[a].sentence) {
            // "We should wait, like." keeps its full stop, and "we should, like, wait"
            // loses both commas. "Okay, like, we can" keeps the first one, and so does
            // "in Paris, the the big".
            const int pair = last->last == ',' && words[kept].last == ',' && !words[kept].sentence &&
                             !said_again(words, n, a, b);
            if (stops || pair) n_out = kept_mark;
            if (stops) {
                for (int i = last->mark; i < last->end; ++i) out[n_out++] = raw[i];
                if (b < n) words[b].sentence = 1;
            }
        }
        if (b < n && words[a].sentence) {
            words[b].sentence = 1;
            int pieces[8];
            const ore_raw_token head  = raw[words[b].first];
            const int           large = words[a].capital && !words[b].capital ? capital_pieces(m, &pm, head.id, pieces) : 0;
            if (large > 0) {
                kept_mark = -1;
                for (int k = 0; k < large; ++k) {
                    out[n_out]    = head;
                    out[n_out].id = pieces[k];
                    if (k + 1 < large) out[n_out].duration = 0;
                    ++n_out;
                }
                if (words[b].mark == words[b].first + 1) kept_mark = n_out;
                for (int i = words[b].first + 1; i < words[b].end; ++i) {
                    if (i == words[b].mark) kept_mark = n_out;
                    out[n_out++] = raw[i];
                }
                if (words[b].mark == words[b].end) kept_mark = n_out;
                kept = b++;
            }
        }
    }
    free(d->raw);
    d->raw     = out;
    d->n_raw   = n_out;
    d->cap_raw = n_raw * 9;
    out        = NULL;
done:
    free(out);
    free(words);
}

// ---- questions ---------------------------------------------------------------------
//
// "Should we eat pizza tonight" and "you broke the vacuum" can come without a mark, or
// with a full stop, although the voice asked. What the words and the sound add up to
// at the end of a word (the hidden layer of the joint network, the mean over the
// frames up to the next word) tells it better than the model's own choice of a mark:
// one row of weights says how sure it is that a question ends here.
//
// It only ever writes a question mark: after the last word, or in the place of a comma
// or a full stop. Where the model wrote no mark and the person goes on, the voice also
// rises when a word is stressed ("our group did NOT confirm"), so nothing goes there. A
// sentence that ends with a question mark gets none inside ("okay, how do we get it?").
// The row belongs to one voice. The row, its threshold and the numbers come from
// research/asking-2026-12.

#define ORE_ASKING_TAIL 12  // frames after the word that are looked at

typedef struct {
    int     first, mark, end;  // its tokens; its closing commas and full stops begin at `mark`
    float   score;             // how sure the row is that a question ends here
    uint8_t closed;            // a sentence ends here: 1 = by any mark, 2 = by a question mark
    uint8_t asks;              // gets a question mark
} asked_word;

// The word of these tokens in small letters without its marks, empty when it is long.
static void word_said(const struct ore_model * m, const ore_raw_token * raw, int n_raw, int first, int mark, char out[32]) {
    char   buf[256];
    size_t len = 0;
    out[0]     = 0;
    for (int i = first; i < mark; ++i) {
        if (len + (size_t) m->vocab.piece_len[raw[i].id] + 8 > sizeof(buf)) return;
        len += ore_raw_text(m, raw, n_raw, i, buf + len);
    }
    buf[len]          = 0;
    const char * word = buf;
    while (*word == ' ') ++word;
    if (strlen(word) < 32) utf8_case_copy(word, out, 0);
}

// The text steps read these by the mark after them: "it is, you know, big" loses its
// filler, and "scratch that." takes the sentence back.
static int read_by_its_mark(const char * before, const char * word, int has_comma) {
    return (has_comma && strcmp(before, "you") == 0 && strcmp(word, "know") == 0) || takes_back(before) || takes_back(word);
}

static int is_greek(const struct ore_model * m, int id) {
    for (size_t i = 0, n = m->vocab.piece_len[id]; i < n;) {
        uint32_t cp = 0;
        i += dec_utf8_cp(m->vocab.piece[id] + i, n - i, &cp);
        if ((cp >= 0x370u && cp < 0x400u) || (cp >= 0x1F00u && cp < 0x2000u)) return 1;
    }
    return 0;
}

// How sure the row is that a question ends with the word whose last piece is `tail`.
// The newest prediction must be the one after that word.
static float asks(const struct ore_session * s, const ore_raw_token * tail, int next_step) {
    const ore_word_row * row = s->m->asks;
    const int            JH = s->m->joint_hidden, T = s->dec.last_T;
    const int            from = ORE_MAX(ORE_MIN(tail->step + tail->duration - 1, T - 1), 0);
    const int            to   = ORE_MAX(ORE_MIN(ORE_MIN(next_step, T - 1), from + ORE_ASKING_TAIL), from);
    const float *        pred = s->dec.pred_proj.p;
    float                sum  = 0.f;
    for (int t = from; t <= to; ++t) {
        const float * frame = s->dec.last_proj + (size_t) t * JH;
        for (int i = 0; i < JH; ++i) {
            const float both = frame[i] + pred[i];
            if (both > 0.f) sum += both * (float) row->weight[i];
        }
    }
    return sum * row->scale / (float) (to - from + 1) + row->bias;
}

void ore_hear_questions(struct ore_session * s) {
    const struct ore_model * m = s->m;
    ore_dec *                d = &s->dec;
    const ore_raw_token *    raw   = d->raw;
    const int                n_raw = d->n_raw;
    if (s->marks_off || !m->asks || !d->last_proj || d->last_T <= 0 || n_raw < 2) return;

    piece_map       pm;
    ore_raw_token * out = NULL;  // room for a mark and eight pieces for every token
    if (!ensure_piece_map(s, &pm) || !ensure_decode_buffers(s)) return;
    const int comma = piece_map_find(m, &pm, ",", 1), stop = piece_map_find(m, &pm, ".", 1),
              asked = piece_map_find(m, &pm, "?", 1);
    asked_word * words = (asked_word *) malloc(sizeof(*words) * (size_t) n_raw);
    if (!words || comma < 0 || stop < 0 || asked < 0) goto done;

    const size_t hc  = (size_t) 2 * m->pred_layers * m->pred_hidden;
    float *      cur = d->state.p, *nxt = cur + hc;
    int          n = 0, n_out = 0, wrote = 0;
    char         said[2][32] = { "", "" };  // the word and the one before it
    memset(cur, 0, sizeof(float) * hc);
    predictor_step(s, cur, -1, nxt, d->pred_proj.p, d->x.p, d->gates.p, d->recur.p);
    for (int i = 0; i < n_raw; ++n) {
        asked_word * w = &words[n];
        *w             = (asked_word) { .first = i, .score = -1.f };
        do ++i;
        while (i < n_raw && !ore_piece_starts_word(m, raw[i].id));
        w->mark = w->end = i;
        while (w->mark > w->first + 1 && (raw[w->mark - 1].id == comma || raw[w->mark - 1].id == stop)) --w->mark;
        for (int k = w->first; k < w->mark; ++k) feed_token(s, &cur, &nxt, raw[k].id);
        const ore_raw_token * tail = &raw[w->mark - 1];
        const size_t          len  = m->vocab.piece_len[tail->id];
        const char            last = len > 0 ? m->vocab.piece[tail->id][len - 1] : ',';
        // Greek asks with ";", and words from another encoding are not in these frames.
        const int known = w->mark <= d->other_from || w->first >= d->other_to;
        memcpy(said[1], said[0], sizeof(said[0]));
        word_said(m, raw, n_raw, w->first, w->mark, said[0]);
        const int read = read_by_its_mark(said[1], said[0], w->mark < w->end && raw[w->mark].id == comma);
        if (!is_mark(last) && known && !read && !is_greek(m, tail->id)) {
            w->score = asks(s, tail, i < n_raw ? raw[i].step : d->last_T);
        }
        for (int k = w->mark; k < i; ++k) {
            feed_token(s, &cur, &nxt, raw[k].id);
            w->closed |= raw[k].id == stop;
        }
        if (last == '?' || last == '!') w->closed = last == '?' ? 2 : 1;
    }
    for (int i = n - 1, question = 0; i >= 0; --i) {
        asked_word * w    = &words[i];
        const int    ends = i + 1 == n || w->mark < w->end;
        w->asks           = ends && w->closed < 2 && w->score > m->asks->sure && (w->closed || !question);
        if (w->closed || w->asks) question = w->closed == 2 || w->asks;
        wrote |= w->asks;
    }
    if (!wrote || !(out = (ore_raw_token *) malloc(sizeof(*out) * (size_t) n_raw * 9))) goto done;

    for (int i = 0; i < n; ++i) {
        const asked_word * w = &words[i];
        int                pieces[8];
        const int          large = i > 0 && words[i - 1].asks ? capital_pieces(m, &pm, raw[w->first].id, pieces) : 0;
        for (int k = 0; k < large; ++k) {
            out[n_out]    = raw[w->first];
            out[n_out].id = pieces[k];
            if (k + 1 < large) out[n_out].duration = 0;
            ++n_out;
        }
        const int upto = w->asks ? w->mark : w->end;
        for (int k = w->first + (large > 0); k < upto; ++k) out[n_out++] = raw[k];
        if (w->asks) {
            // The mark takes no time: the word before keeps its end.
            const ore_raw_token * tail = &raw[w->mark - 1];
            out[n_out++]               = (ore_raw_token) { asked, tail->p, tail->step + tail->duration, 0, 0.f };
        }
    }
    free(d->raw);
    d->raw     = out;
    d->n_raw   = n_out;
    d->cap_raw = n_raw * 9;
done:
    free(words);
}

// ---- the usual spelling ------------------------------------------------------------
//
// In a Russian sentence the model hears most English words right and writes many
// of them in Russian letters: "диджитал", "реал тайм". It knows the other
// spelling. A look at the same frames that leans to Latin letters writes
// "digital" and "real time", but also "deploy" where Russians type "деплой". So
// both are asked, and in each place where they differ the spelling that people
// type more often stays, if the two sound alike. Nobody chooses a language.
//
// How often people type a spelling comes from a table of the caller,
// ore_session_set_spelling(). The numbers come from research/spelling-2026-12.

#define ORE_SPELLING_STEP    6.0f  // the table counts in sixths of a doubling
#define ORE_SPELLING_NEAR    4     // frames between two looks at one word
#define ORE_SPELLING_KEPT    127   // more often than any word: a phrase that stays
#define ORE_SPELLING_PHRASE  3     // the words of the longest of these

static const float k_leans[] = { 5.0f, 8.0f };  // nats, the gentle look goes first
#define ORE_LEANS ((int) (sizeof(k_leans) / sizeof(k_leans[0])))

typedef struct {
    int     first, end;  // its tokens
    int     text, len;   // small letters and digits, "-" between its parts
    uint8_t russian;     // has a Russian letter
    uint8_t large;       // begins with a large letter
    uint8_t taught;      // the original vocabulary or built-in repairs veto a whole change
    uint8_t personal;    // a personal form keeps its own words in an aligned change
} spelled_word;

typedef struct {
    ore_raw_token * raw;
    spelled_word *  words;
    char *          text;
    int             n_raw, n;
} spelled_text;

typedef struct {
    int look, first, end, until;  // words [first, end) of a look stand for the words up to `until`
} respelling;

static void spelled_free(spelled_text * t) {
    free(t->raw);
    free(t->words);
    free(t->text);
    memset(t, 0, sizeof(*t));
}

static int is_any_letter(uint32_t cp) {
    return cp < 0x80u ? is_ascii_alnum((char) cp)
                      : cp >= 0xC0u && cp != 0xD7u && cp != 0xF7u && (cp < 0x2000u || cp >= 0x2C00u) && cp != 0xFFFDu;
}

// Copies dec->raw and splits it into words. Returns 0 when out of memory.
static int spelled_take(struct ore_session * s, spelled_text * t) {
    const struct ore_model * m     = s->m;
    const ore_dec *          d     = &s->dec;
    size_t                   bytes = 1;
    memset(t, 0, sizeof(*t));
    for (int i = 0; i < d->n_raw; ++i) bytes += (size_t) m->vocab.piece_len[d->raw[i].id] + 8;
    t->raw   = (ore_raw_token *) malloc(sizeof(*t->raw) * (size_t) (d->n_raw + 1));
    t->words = (spelled_word *) malloc(sizeof(*t->words) * (size_t) (d->n_raw + 1));
    t->text  = (char *) malloc(bytes * 2);
    char * buf = (char *) malloc(bytes);
    if (!t->raw || !t->words || !t->text || !buf) {
        free(buf);
        spelled_free(t);
        return 0;
    }
    if (d->n_raw > 0) memcpy(t->raw, d->raw, sizeof(*t->raw) * (size_t) d->n_raw);
    t->n_raw   = d->n_raw;
    size_t at  = 0;
    for (int i = 0; i < t->n_raw;) {
        spelled_word * w = &t->words[t->n];
        *w               = (spelled_word) { .first = i, .text = (int) at };
        size_t len       = 0;
        do len += ore_raw_text(m, t->raw, t->n_raw, i++, buf + len);
        while (i < t->n_raw && !ore_piece_starts_word(m, t->raw[i].id));
        w->end    = i;
        int split = 0;
        for (size_t k = 0; k < len;) {
            uint32_t cp = 0;
            k += dec_utf8_cp(buf + k, len - k, &cp);
            if (!is_any_letter(cp)) {
                split = (int) at > w->text;
                continue;
            }
            if (split) t->text[at++] = '-';
            split               = 0;
            const uint32_t low  = cp_to_lower(cp);
            if ((int) at == w->text) w->large = low != cp;
            w->russian |= is_russian(cp);
            at += enc_utf8_cp(low == 0x0451u ? 0x0435u : low, t->text + at);
        }
        w->len = (int) at - w->text;
        t->text[at++] = 0;
        ++t->n;
    }
    free(buf);
    return 1;
}

// The languages with Russian letters that are not Russian, as cyrillic.rs has it.
static int other_cyrillic(const spelled_text * t) {
    static const char k_bulgarian[] = "това тази този тези ще още сме сте защото какво нещо нищо които обаче днес утре ние вие нея";
    for (int i = 0; i < t->n; ++i) {
        const char * w    = t->text + t->words[i].text;
        const size_t len  = (size_t) t->words[i].len;
        uint32_t     last = 0;
        for (size_t k = 0; k < len;) {
            uint32_t cp = 0;
            k += dec_utf8_cp(w + k, len - k, &cp);
            if (cp >= 0x0400u && cp <= 0x052Fu && !is_russian(cp) && !(cp >= 0x0482u && cp <= 0x0489u)) return 1;
            // After "ъ" Russian has only "е", "и", "ю" and "я".
            if (last == 0x044Au && is_russian(cp) && cp != 0x0435u && cp != 0x0438u && cp != 0x044Eu && cp != 0x044Fu) return 1;
            last = cp;
        }
        if (listed(k_bulgarian, w)) return 1;
    }
    return 0;
}

static uint32_t table_u32(const uint8_t * p) {
    return (uint32_t) p[0] | (uint32_t) p[1] << 8 | (uint32_t) p[2] << 16 | (uint32_t) p[3] << 24;
}

// The table: "ORS1", the number of words, where each of 16,384 buckets begins and
// the last one ends, then three bytes a word: 16 bits of its hash, and how often
// it is typed, with a mark in the top bit for words mostly written with large
// letters. A phrase that the app's own dictionary repairs is in it as one word with
// "-" between its parts, typed ORE_SPELLING_KEPT often.
#define ORE_SPELLING_BUCKETS 16384u
#define ORE_SPELLING_HEAD    (8u + 4u * (ORE_SPELLING_BUCKETS + 1u))

int ore_spelling_valid(const uint8_t * table, size_t size) {
    if (!table || size < ORE_SPELLING_HEAD || memcmp(table, "ORS1", 4) != 0) return 0;
    const uint32_t n    = table_u32(table + 4);
    uint32_t       last = 0;
    for (uint32_t b = 0; b <= ORE_SPELLING_BUCKETS; ++b) {
        const uint32_t at = table_u32(table + 8 + 4 * (size_t) b);
        if (at < last || at > n) return 0;
        last = at;
    }
    return last == n && size == ORE_SPELLING_HEAD + (size_t) n * 3;
}

// How often people type `w`, in doublings above the rarest, and whether they
// mostly write it with large letters.
static float typed_often(const uint8_t * table, const char * w, size_t len, int * large) {
    uint64_t h = 0xCBF29CE484222325u;
    for (size_t i = 0; i < len; ++i) h = (h ^ (uint8_t) w[i]) * 0x100000001B3u;
    h ^= h >> 32;
    const uint8_t * start = table + 8 + 4 * (size_t) ((h >> 16) & (ORE_SPELLING_BUCKETS - 1u));
    const uint32_t  end   = table_u32(start + 4);
    for (uint32_t i = table_u32(start); i < end; ++i) {
        const uint8_t * e = table + ORE_SPELLING_HEAD + (size_t) i * 3;
        if (e[0] != (uint8_t) h || e[1] != (uint8_t) (h >> 8)) continue;
        if (large) *large = e[2] >> 7;
        return (float) (e[2] & 127) / ORE_SPELLING_STEP;
    }
    if (large) *large = 0;
    return 0.f;
}

// Adds up how often the parts of a word are typed. Of a word in a Russian text
// only the parts in Russian letters count, of the other spelling all but the
// numbers. `*rarest` holds the lowest of them. A part in two alphabets is what nobody types.
static void add_typed(const uint8_t * table, const spelled_text * t, const spelled_word * w, int only_russian,
                      float * sum, int * count, float * rarest) {
    const char * text = t->text + w->text;
    for (int from = 0, to; from < w->len; from = to + 1) {
        int latin = 0, russian = 0, digits = 1;
        for (to = from; to < w->len && text[to] != '-';) {
            uint32_t cp = 0;
            to += (int) dec_utf8_cp(text + to, (size_t) (w->len - to), &cp);
            latin |= cp < 0x80u && is_lower((char) cp);
            russian |= is_russian(cp);
            digits &= cp >= '0' && cp <= '9';
        }
        if (only_russian ? !russian : digits) continue;
        const float often = latin && russian ? 0.f : typed_often(table, text + from, (size_t) (to - from), NULL);
        *sum += often;
        ++*count;
        if (often < *rarest) *rarest = often;
    }
}

#define ORE_SOUND 64

static size_t put_sound(char * out, size_t n, char c) {
    if (n < ORE_SOUND && (n == 0 || out[n - 1] != c)) out[n++] = c;
    return n;
}

// What is left of a Latin word when only its consonants are kept, one sign for
// each group that Russian ears don't tell apart. The order matters.
static size_t latin_sound(const char * w, size_t len, char * out, size_t n) {
    static const struct {
        char from[5], to[3];
    } k_rules[] = {
        { "tion", "Sn" }, { "sion", "Sn" }, { "ture", "Cr" }, { "ph", "f" }, { "ght", "t" }, { "gh", "" },
        { "sch", "sk" },  { "sh", "S" },    { "tch", "C" },   { "ch", "C" }, { "ck", "k" },  { "dge", "J" },
        { "ce", "s" },    { "ci", "s" },    { "cy", "s" },    { "ge", "J" }, { "gi", "J" },  { "j", "J" },
        { "th", "t" },    { "kn", "n" },    { "wr", "r" },    { "wh", "f" }, { "w", "f" },   { "qu", "kf" },
        { "x", "ks" },    { "c", "k" },     { "z", "s" },     { "v", "f" },  { "d", "t" },   { "b", "p" },
        { "g", "k" },
    };
    char buf[2][2 * ORE_SOUND];
    if (len > ORE_SOUND) len = ORE_SOUND;
    memcpy(buf[0], w, len);
    char * a = buf[0], *b = buf[1];
    for (size_t r = 0; r < sizeof(k_rules) / sizeof(k_rules[0]); ++r) {
        const size_t f = strlen(k_rules[r].from), t = strlen(k_rules[r].to);
        size_t       m = 0;
        for (size_t i = 0; i < len;) {
            if (i + f <= len && memcmp(a + i, k_rules[r].from, f) == 0 && m + t <= sizeof(buf[0])) {
                memcpy(b + m, k_rules[r].to, t);
                m += t;
                i += f;
            } else if (m < sizeof(buf[0])) {
                b[m++] = a[i++];
            } else {
                break;
            }
        }
        char * swap = a;
        a           = b;
        b           = swap;
        len         = m;
    }
    for (size_t i = 0; i < len; ++i) {
        if (!strchr("aeiouyh", a[i])) n = put_sound(out, n, a[i]);
    }
    return n;
}

static size_t russian_sound(uint32_t cp, char * out, size_t n) {
    // "а" to "я". A dot has no sound of its own; "ц" is two.
    static const char k_letters[] = ".pfkt.js..klmn.prst.f.*CSS......";
    if (cp < 0x0430u || cp > 0x044Fu) return n;
    const char c = k_letters[cp - 0x0430u];
    if (c == '.') return n;
    if (c == '*') return put_sound(out, put_sound(out, n, 't'), 's');
    if (c == 'j' && n > 0 && out[n - 1] == 't') {  // "дж"
        out[n - 1] = 'J';
        return n > 1 && out[n - 2] == 'J' ? n - 1 : n;
    }
    return put_sound(out, n, c);
}

static size_t words_sound(const spelled_text * t, int first, int end, char * out) {
    char   run[ORE_SOUND];  // Latin letters in a row: a group may lie across two words
    size_t n = 0, r = 0;
    for (int i = first; i < end; ++i) {
        const char * w   = t->text + t->words[i].text;
        const size_t len = (size_t) t->words[i].len;
        for (size_t k = 0; k < len;) {
            uint32_t cp = 0;
            k += dec_utf8_cp(w + k, len - k, &cp);
            if (cp == '-') continue;
            if (cp < 0x80u) {
                if (r < sizeof(run)) run[r++] = (char) cp;
                continue;
            }
            n = latin_sound(run, r, out, n);
            r = 0;
            n = russian_sound(cp, out, n);
        }
    }
    return latin_sound(run, r, out, n);
}

// Of two or three consonants one may differ, of more every second.
static int sound_alike(const char * a, size_t na, const char * b, size_t nb) {
    const size_t longer = ORE_MAX(na, nb);
    if (na == 0 || nb == 0 || longer < 2) return 0;
    size_t row[ORE_SOUND + 1];
    for (size_t j = 0; j <= nb; ++j) row[j] = j;
    for (size_t i = 0; i < na; ++i) {
        size_t before = row[0];
        row[0]        = i + 1;
        for (size_t j = 0; j < nb; ++j) {
            const size_t change = before + (a[i] != b[j]);
            before              = row[j + 1];
            row[j + 1]          = ORE_MIN(ORE_MIN(row[j + 1], row[j]) + 1, change);
        }
    }
    return longer >= 4 ? row[nb] * 2 <= longer : row[nb] * 3 <= longer;
}

static int same_word(const spelled_text * a, int i, const spelled_text * b, int j) {
    const spelled_word * x = &a->words[i], *y = &b->words[j];
    const int            apart = a->raw[x->first].step - b->raw[y->first].step;
    return x->len == y->len && abs(apart) <= ORE_SPELLING_NEAR && memcmp(a->text + x->text, b->text + y->text, (size_t) x->len) == 0;
}

// Moves to the next word that both looks have at the same moment, or to the end of both.
static void next_common(const spelled_text * a, int * i, const spelled_text * b, int * j) {
    const int left = a->n - *i, right = b->n - *j;
    for (int sum = 0; sum <= left + right; ++sum) {
        for (int x = ORE_MAX(0, sum - right); x <= ORE_MIN(sum, left); ++x) {
            const int y = sum - x;
            if (x < left && y < right && same_word(a, *i + x, b, *j + y)) {
                *i += x;
                *j += y;
                return;
            }
        }
    }
    *i = a->n;
    *j = b->n;
}

// The spelling key folds "1,5" and "1.5" to "1-5" and loses a leading
// minus or trailing percent. Get the digits and marks from the pieces.
static int spelling_number(const struct ore_model * m, const spelled_text * t, int first, int end, char * text, size_t cap) {
    // A sign can stand on its own just before or after an unchanged number.
    int       k    = ORE_MAX(0, first - 1);
    const int stop = ORE_MIN(t->n, end + 1);
    while (k < stop && !strpbrk(t->text + t->words[k].text, "0123456789")) ++k;
    if (k == stop) return 0;

    size_t len = 0;
    for (int p = t->words[first].first; p < t->words[end - 1].end; ++p) {
        // Leave room for ore_raw_text. Never approve a truncated comparison.
        if (m->vocab.piece_len[t->raw[p].id] >= (cap - len) / 4) return -1;
        len += ore_raw_text(m, t->raw, t->n_raw, p, text + len);
    }
    // Collapse the name from its first to its last letter, including any
    // spaces or hyphens between them. Never collapse across a digit.
    int n = 0, name = -1;
    for (size_t at = 0; at < len;) {
        uint32_t     cp   = 0;
        const size_t step = dec_utf8_cp(text + at, len - at, &cp);
        if (letter_alphabet(fold_letter(cp))) {
            if (name < 0) name = n;
            text[name] = 'a';
            n = name + 1;
        } else {
            if (cp >= '0' && cp <= '9') {
                name = -1;
                // The two looks can still split "15" as "1 5".
                if (n >= 2 && text[n - 1] == ' ' && text[n - 2] >= '0' && text[n - 2] <= '9') --n;
            }
            memmove(text + n, text + at, step);
            n += (int) step;
        }
        at += step;
    }
    return n;
}

// Whether words [u, v) of the leaning look are how people write [i, j).
static int is_usual_spelling(const struct ore_session * s, const spelled_text * a, int i, int j, const spelled_text * b,
                             int u, int v) {
    // A real mistake of one look changes more than this.
    if (i == j || u == v || j - i > 3 || v - u > 4) return 0;
    float heard = 0.f, other = 0.f, rarest = INFINITY, unused = INFINITY;
    int   n_heard = 0, n_other = 0, russian = 0;
    for (int k = i; k < j; ++k) {
        if (a->words[k].taught) return 0;
        russian |= a->words[k].russian;
        add_typed(s->spelling, a, &a->words[k], 1, &heard, &n_heard, &unused);
    }
    for (int k = u; k < v; ++k) {
        if (b->words[k].russian) return 0;
        add_typed(s->spelling, b, &b->words[k], 0, &other, &n_other, &rarest);
    }
    if (!russian || !n_heard || !n_other || rarest < 0.5f) return 0;
    if (other / (float) n_other <= heard / (float) n_heard) return 0;
    char         sa[ORE_SOUND], sb[ORE_SOUND];
    const size_t na = words_sound(a, i, j, sa), nb = words_sound(b, u, v, sb);
    if (!sound_alike(sa, na, sb, nb)) return 0;

    // A close sound can change a name's spelling, never its number.
    char      x[512], y[512];
    const int nx = spelling_number(s->m, a, i, j, x, sizeof(x));
    const int ny = spelling_number(s->m, b, u, v, y, sizeof(y));
    return nx >= 0 && nx == ny && memcmp(x, y, (size_t) nx) == 0;
}

// Marks the words that the person's dictionary spells or puts right, and what the app's
// own one repairs: it knows "фичер флэк" as "feature flag", and would not know "фичер
// Fleck". Returns 0 when out of memory.
static int mark_taught(const struct ore_session * s, spelled_text * t) {
    for (int w = 0; w < t->n; ++w) {
        char   phrase[4 * ORE_SOUND];
        size_t len = 0;
        for (int k = w; k < t->n && k < w + ORE_SPELLING_PHRASE; ++k) {
            const size_t more = (size_t) t->words[k].len;
            if (more == 0 || len + more + 1 > sizeof(phrase)) break;
            if (len > 0) phrase[len++] = '-';
            memcpy(phrase + len, t->text + t->words[k].text, more);
            len += more;
            if (typed_often(s->spelling, phrase, len, NULL) < ORE_SPELLING_KEPT / ORE_SPELLING_STEP) continue;
            for (int i = w; i <= k; ++i) t->words[i].taught = 1;
        }
    }
    const struct ore_trie * bo = s->dec.boost;
    for (int state = 0, i = 0; bo && i < t->n_raw; ++i) {
        state = ore_trie_next(bo, state, t->raw[i].id, NULL);
        if (!ore_trie_state_is_end(bo, state)) continue;
        const int from = i + 1 - ore_trie_state_depth(bo, state);
        for (int w = 0; w < t->n; ++w) {
            if (t->words[w].first <= i && t->words[w].end > from) t->words[w].taught = 1;
        }
    }
    int       known = 1;
    uint8_t * holds = find_taught(s, t->raw, t->n_raw, &known);
    for (int w = 0; holds && w < t->n; ++w) t->words[w].personal = holds[t->words[w].first] != 0;
    free(holds);
    return known;
}

// Appends one word of a leaning look. Its first letter is as large as in the word
// it stands for, and the others are small. A word that people mostly write with
// large letters, as a name, keeps those of the model.
static int push_respelled(struct ore_session * s, const spelled_text * t, const spelled_word * w, int large) {
    const struct ore_model * m    = s->m;
    ore_dec *                d    = &s->dec;
    int                      name = 0, count = 0;
    int                      out[ORE_SOUND];
    char                     buf[4 * ORE_SOUND];
    size_t                   len = 0;
    piece_map                pm;
    typed_often(s->spelling, t->text + w->text, (size_t) w->len, &name);
    for (int i = w->first; i < w->end; ++i) {
        const size_t n = m->vocab.piece_len[t->raw[i].id];
        if (len + n > sizeof(buf)) goto as_heard;
        memcpy(buf + len, m->vocab.piece[t->raw[i].id], n);
        len += n;
    }
    if (name || !ensure_piece_map(s, &pm)) goto as_heard;
    int changed = 0;
    for (size_t i = 0; i < len; ++i) {
        const char small = (char) (buf[i] >= 'A' && buf[i] <= 'Z' ? buf[i] + 32 : buf[i]);
        const char want  = (char) (large && is_lower(small) ? small - 32 : small);
        if (is_lower(small)) large = 0;  // only the first one
        changed |= want != buf[i];
        buf[i] = want;
    }
    if (!changed) goto as_heard;
    for (size_t i = 0; i < len; ++count) {
        size_t n     = len - i;
        int    piece = -1;
        while (n > 0 && (piece = piece_map_find(m, &pm, buf + i, n)) < 0) --n;
        if (piece < 0 || count == ORE_SOUND) goto as_heard;
        out[count] = piece;
        i += n;
    }
    const ore_raw_token head = t->raw[w->first], tail = t->raw[w->end - 1];
    float               p    = 1.f;
    for (int i = w->first; i < w->end; ++i) p = ORE_MIN(p, t->raw[i].p);
    for (int i = 0; i < count; ++i) {
        // The last piece carries the word's time.
        const int time = i + 1 < count ? 0 : tail.step + tail.duration - head.step;
        if (!push_token(d, out[i], p, head.step, time)) return 0;
    }
    return 1;
as_heard:
    for (int i = w->first; i < w->end; ++i) {
        if (!keep_token(d, t->raw[i])) return 0;
    }
    return 1;
}

void ore_usual_spelling(struct ore_session * s) {
    ore_dec * d = &s->dec;
    if (!s->spelling || !d->last_proj || d->last_T <= 0 || d->n_raw == 0) return;
    spelled_text heard, look[ORE_LEANS];
    memset(look, 0, sizeof(look));
    if (!spelled_take(s, &heard)) return;
    // Latin letters are far behind in nearly every Russian word. Where they are
    // nowhere near, a leaning look writes the same again, so it is left out. But
    // it never goes on in Russian letters in a word that began in Latin ones.
    float nearest = INFINITY;
    int   found = 0, began_latin = 0;
    for (int i = 0; i < heard.n_raw; ++i) {
        const int id = heard.raw[i].id, script = s->m->vocab.tok_script ? s->m->vocab.tok_script[id] : ORE_SCRIPT_NEUTRAL;
        if (ore_piece_starts_word(s->m, id)) began_latin = 0;
        if (heard.raw[i].latin > 0.f) nearest = ORE_MIN(nearest, began_latin ? 0.f : heard.raw[i].latin);
        began_latin |= script == ORE_SCRIPT_LATIN_ASCII;
    }
    respelling * at = NULL;
    if (nearest < k_leans[ORE_LEANS - 1] && !other_cyrillic(&heard)) at = (respelling *) calloc((size_t) heard.n, sizeof(*at));
    if (!at || !mark_taught(s, &heard)) goto done;
    for (int l = 0; l < ORE_LEANS; ++l) {
        if (nearest >= k_leans[l]) continue;
        if (!ore_decode_leaning(s, k_leans[l]) || !spelled_take(s, &look[l])) break;
        for (int i = 0, u = 0; i < heard.n;) {
            int j = i, v = u;
            next_common(&heard, &j, &look[l], &v);
            int free_place = 1;
            for (int k = i; k < j; ++k) {
                // Words from another encoding (Voice Lock looked into a gap again)
                // are not in these frames.
                const spelled_word * w = &heard.words[k];
                free_place &= !at[k].until && (w->end <= d->other_from || w->first >= d->other_to);
            }
            if (free_place && is_usual_spelling(s, &heard, i, j, &look[l], u, v)) {
                // A look may have respelled two adjacent words together. Where
                // the words line up, keep the same change for the neighbours.
                // A split or a join cannot safely be taken apart.
                int personal = 0;
                for (int k = i; k < j; ++k) personal |= heard.words[k].personal;
                if (!personal) {
                    for (int k = i; k < j; ++k) at[k] = (respelling) { l, u, v, j };
                    found = 1;
                } else if (j - i == v - u) {
                    for (int k = i; k < j; ++k) {
                        if (heard.words[k].personal) continue;
                        const int pos = u + (k - i);
                        if (!is_usual_spelling(s, &heard, k, k + 1, &look[l], pos, pos + 1)) continue;
                        at[k] = (respelling) { l, pos, pos + 1, k + 1 };
                        found = 1;
                    }
                }
            }
            i = j + 1;
            u = v + 1;
        }
    }
    // Back to the words as heard, with the found places in their usual spelling.
    d->n_raw = 0;
    int ok   = 1;
    for (int i = 0; ok && i < heard.n;) {
        const spelled_word * w = &heard.words[i];
        if (!at[i].until) {
            for (int k = w->first; ok && k < w->end; ++k) {
                ok = keep_token(d, heard.raw[k]);
            }
            ++i;
            continue;
        }
        const spelled_text * t = &look[at[i].look];
        for (int k = at[i].first; ok && k < at[i].end; ++k) {
            const int like = ORE_MIN(i + k - at[i].first, at[i].until - 1);
            ok             = push_respelled(s, t, &t->words[k], heard.words[like].large);
        }
        i = at[i].until;
    }
    if ((!ok || !found) && heard.n_raw > 0) {
        // `raw` has held all of these before, so there is room.
        memcpy(d->raw, heard.raw, sizeof(*heard.raw) * (size_t) heard.n_raw);
        d->n_raw = heard.n_raw;
    }
done:
    free(at);
    for (int l = 0; l < ORE_LEANS; ++l) spelled_free(&look[l]);
    spelled_free(&heard);
}
