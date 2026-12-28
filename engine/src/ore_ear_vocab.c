// The Russian helper emits several pieces (and blanks) per frame. Save only
// decisions it actually took, not the unused rows of a speculative batch.
// The scores are conditional on the greedy LSTM history. Matching on those
// rows is an approximation to running a separate predictor for each spelling.
#include "ore_ear_internal.h"

#include <stdlib.h>

enum { LETTERS = 48, PIECE = 12, ALTERNATIVES = 16 };
// Maximum log-score loss for an ordinary user entry, on the same steps.
static const float allowance = 7.0f;

typedef unsigned char letter;

// One byte per letter for comparing pieces regardless of case or е/ё.
// Reject anything else instead of matching through digits or separators.
static int fold(const char * text, size_t bytes, letter * out, int capacity) {
    const unsigned char * s = (const unsigned char *) text;
    int n = 0;
    for (size_t i = 0; i < bytes;) {
        if (n == capacity) return 0;
        int c = s[i++];
        if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
        if (c >= 'a' && c <= 'z') {
            out[n++] = (letter) c;
        } else {
            if ((c != 0xd0 && c != 0xd1) || i == bytes || (s[i] & 0xc0) != 0x80) return 0;
            c = ((c & 31) << 6) | (s[i++] & 63);
            if (c == 0x401 || c == 0x451) c = 0x435;
            if (c < 0x410 || c > 0x44f) return 0;
            out[n++] = (letter) (128 + ((c - 0x410) & 31));
        }
    }
    return n;
}

typedef struct {
    letter key[PIECE];
    int    n;
} ear_piece;

typedef struct {
    char   written[2 * LETTERS + 1];
    letter key[LETTERS];
    int    n, alias;
    float  weight;
} ear_form;

typedef struct {
    int    child, sibling, terminal;
    letter ch;
    float  cost[2];
} ear_node;

typedef struct ear_vocabulary {
    ear_piece * pieces;
    ear_node * nodes;
    ear_form * forms;
    int        n_nodes, n_forms, cap_nodes, cap_forms;
    int *      active[2];
    float      limit;
} ear_vocabulary;

typedef struct {
    int   id;
    float loss;
} ear_arc;

typedef struct ear_step {
    int     best, n, blank;
    ear_arc arc[ALTERNATIVES];
} ear_step;

static void release_vocabulary(ear_vocabulary * v) {
    if (!v) return;
    free(v->active[0]);
    free(v->active[1]);
    free(v->pieces);
    free(v->nodes);
    free(v->forms);
    free(v);
}

static int child(const ear_vocabulary * v, int parent, letter ch) {
    for (int i = v->nodes[parent].child; i; i = v->nodes[i].sibling)
        if (v->nodes[i].ch == ch) return i;
    return 0;
}

static int add_node(ear_vocabulary * v, int parent, letter ch) {
    if (v->cap_nodes == v->n_nodes) {
        if (v->cap_nodes >= (1 << 26)) return -1;
        const int cap = v->cap_nodes ? v->cap_nodes * 2 : 128;
        ear_node * nodes = (ear_node *) realloc(v->nodes, (size_t) cap * sizeof(*nodes));
        if (!nodes) return -1;
        v->nodes = nodes;
        v->cap_nodes = cap;
    }
    const int id = v->n_nodes++;
    ear_node * p = &v->nodes[id];
    p->ch = ch;
    p->child = p->terminal = 0;
    p->cost[0] = p->cost[1] = -1.0f;
    p->sibling = id ? v->nodes[parent].child : 0;
    v->nodes[parent].child = id;
    return id;
}

static int add_form(ear_vocabulary * v, const char * sound, const char * written, float weight, int alias) {
    ear_form f = {0};
    f.n = fold(sound, strlen(sound), f.key, LETTERS);
    if (f.n < 3 || strlen(written) >= sizeof(f.written)) return 1;
    f.weight = weight;
    f.alias = alias;
    strcpy(f.written, written);
    int node = 0;
    for (int i = 0; i < f.n; ++i) {
        int next = child(v, node, f.key[i]);
        if (!next) next = add_node(v, node, f.key[i]);
        if (next < 0) return 0;
        node = next;
    }
    int * index = &v->nodes[node].terminal;
    if (*index) {
        ear_form * prev = &v->forms[*index - 1];
        if (weight > prev->weight || (weight == prev->weight && alias < prev->alias)) *prev = f;
        return 1;
    }
    if (v->n_forms == v->cap_forms) {
        const int cap = v->cap_forms ? 2 * v->cap_forms : 64;
        ear_form * forms = (ear_form *) realloc(v->forms, (size_t) cap * sizeof(*forms));
        if (!forms) return 0;
        v->forms = forms;
        v->cap_forms = cap;
    }
    v->forms[v->n_forms++] = f;
    *index = v->n_forms;
    return 1;
}

// A small fallback for Latin names pronounced in Russian. Keep the Latin
// path too. Irregular readings follow the app's name-spellings.tsv.
static int pronunciation(const letter * key, int n, char * out) {
    static const char * const one[] = {
        "а","б","к","д","е","ф","г","х","и","дж","к","л","м",
        "н","о","п","к","р","с","т","у","в","в","кс","и","з"
    };
    static const struct { const char * from, * to; } sounds[] = {
        {"claude","клод"}, {"github","гитхаб"}, {"gitlab","гитлаб"},
        {"iphone","айфон"}, {"slack","слак"}, {"docker","докер"},
        {"ch","ч"}, {"sh","ш"}, {"ph","ф"}, {"ck","к"}, {"ee","и"}, {"oo","у"}, {"th","т"}
    };
    int bytes = 0;
    for (int i = 0; i < n;) {
        int used = 1;
        const char * s = one[key[i] - 'a'];
        for (size_t j = 0; j < sizeof(sounds) / sizeof(sounds[0]); ++j) {
            const int len = (int) strlen(sounds[j].from);
            if (len > 2 && len != n) continue;
            if (len <= n - i && !memcmp(key + i, sounds[j].from, (size_t) len)) {
                s = sounds[j].to;
                used = len;
                break;
            }
        }
        const int len = (int) strlen(s);
        if (bytes + len > 2 * LETTERS) return 0;
        memcpy(out + bytes, s, (size_t) len + 1);
        bytes += len;
        i += used;
    }
    return 1;
}

static int add_term(ear_vocabulary * v, const ore_vocab_entry * entry) {
    const char * s = entry->term;
    if (!s || !*s) return 1;
    letter key[LETTERS];
    int n = fold(s, strlen(s), key, LETTERS);
    if (n < 3) return 1;
    const int latin = key[0] < 128;
    for (int i = 1; i < n; ++i)
        if ((key[i] < 128) != latin) return 1;
    float w = entry->weight > 0 ? entry->weight : ore_trie_tier_default_weight(entry->tier);
    w = isfinite(w) ? ORE_MIN(2.5f, ORE_MAX(.1f, w)) : 1.0f;
    v->limit = ORE_MAX(v->limit, w * allowance);
    if (!add_form(v, s, s, w, 0)) return 0;
    char phonetic[2 * LETTERS + 1];
    if (latin) {
        if (n < 4 || !pronunciation(key, n, phonetic)) return 1;
        s = phonetic;
        n = (int) strlen(s) / 2;
        if (n < 3) return 1;
        if (!add_form(v, s, entry->term, w, 1)) return 0;
    }
    // Productive endings only. The original form is always available.
    static const char * const hard[] = {"а","у","ом","ым","е","ы","и","ов","ам","ами","ах",NULL};
    static const char * const soft[] = {"я","ю","ем","е","и","ей","ью","ям","ями","ях",NULL};
    static const char * const a[]    = {"у","ы","и","е","ой","ою","ам","ами","ах",NULL};
    static const char * const ya[]   = {"ю","и","е","ей","ям","ями","ях",NULL};
    static const char * const ie[]   = {"я","ю","ем","и","й","ям","ями","ях",NULL};
    static const char * const neut[] = {"а","у","ом","е","ам","ами","ах",NULL};
    static const char * const adj[]  = {"ая","ой","ую","ое","ого","ому","ым","ом","ые","ых","ыми",NULL};
    static const char * const sk[]   = {"ая","ой","ую","ое","ого","ому","им","ом","ие","их","ими",NULL};
    const char * const * endings = hard;
    const char * last = s + 2 * n - 2;
    int cut = 0;
    // Дмитрий takes Дмитрия. A surname like Петровский takes Петровского.
    if (!strcmp(last - 2, "ий") && strcmp(last - 4, "кий") &&
        strcmp(last - 4, "гий") && strcmp(last - 4, "хий")) {
        endings = soft;
        cut = 1;
    } else if (!strcmp(last - 2, "ый") || !strcmp(last - 2, "ой") || !strcmp(last - 2, "ий")) {
        endings = !strcmp(last - 2, "ий") ? sk : adj;
        cut = 2;
    } else if (!strcmp(last - 2, "ие") || !strcmp(last - 2, "ье")) {
        endings = ie;
        cut = 1;
    } else if (!strcmp(last - 2, "во") || !strcmp(last - 2, "ще")) {
        endings = neut;
        cut = 1;
    } else if (!strcmp(last, "ь") || !strcmp(last, "й")) {
        endings = soft;
        cut = 1;
    } else if (!strcmp(last, "а") || !strcmp(last, "я")) {
        endings = !strcmp(last, "а") ? a : ya;
        cut = 1;
    } else if (strstr("еуоыэиюё", last)) return 1;
    const int stem = n - cut;
    if (stem < 4) return 1;
    for (int i = 0; endings[i]; ++i) {
        char variant[2 * LETTERS + 1];
        if (2 * stem + strlen(endings[i]) >= sizeof(variant)) continue;
        memcpy(variant, s, (size_t) 2 * stem);
        strcpy(variant + 2 * stem, endings[i]);
        if (!add_form(v, variant, latin ? entry->term : variant, w, latin)) return 0;
    }
    return 1;
}

ore_status ore_ear_set_vocabulary_weighted(ore_ear * e, const ore_vocab_entry * entries, int n) {
    if (!e) return ORE_ERR_INVALID;
    ear_vocabulary * v = NULL;
    if (entries && n > 0) {
        v = (ear_vocabulary *) calloc(1, sizeof(*v));
        if (!v || add_node(v, 0, 0) < 0) goto memory;
        for (int i = 0; i < n; ++i)
            if (!add_term(v, &entries[i])) goto memory;
        if (v->n_forms) {
            const ore_ear_model * m = e->m;
            v->pieces = (ear_piece *) calloc((size_t) m->n_pieces, sizeof(ear_piece));
            v->active[0] = (int *) calloc((size_t) v->n_nodes, sizeof(int));
            v->active[1] = (int *) calloc((size_t) v->n_nodes, sizeof(int));
            if (!v->pieces || !v->active[0] || !v->active[1]) goto memory;
            for (int i = 0; i < m->n_pieces; ++i)
                if (m->piece_kind[i] == 1)
                    v->pieces[i].n = fold(m->piece[i], m->piece_len[i], v->pieces[i].key, PIECE);
        } else {
            release_vocabulary(v);
            v = NULL;
        }
    }
    release_vocabulary(e->vocabulary);
    e->vocabulary = v;
    if (!v) {
        free(e->steps);
        e->steps = NULL;
        e->step_cap = e->step_count = 0;
    }
    return ORE_OK;
memory:
    release_vocabulary(v);
    return ORE_ERR_MEMORY;
}

int ore_ear_steps_begin(ore_ear * e, int frames) {
    const int cap = e->m->per_frame * frames;
    e->step_count = 0;
    if (cap <= e->step_cap) return 1;
    ear_step * steps = (ear_step *) realloc(e->steps, (size_t) cap * sizeof(*steps));
    if (!steps) return 0;
    e->steps = steps;
    e->step_cap = cap;
    return 1;
}

// The normalizer cancels between two paths on exactly the same rows.
// Subtract each score from its greedy maximum. Greedy thus costs zero.
void ore_ear_save_step(ore_ear * e, int best, const float * logits) {
    ear_step * row = &e->steps[e->step_count++];
    const ear_vocabulary * v = e->vocabulary;
    const int blank = e->m->n_pieces;
    row->best = best;
    row->blank = best == blank;
    row->n = 0;
    float bound = v->limit;
    for (int i = 0; i < blank; ++i) {
        const float gap = logits[best] - logits[i];
        if (!(gap <= bound) || !v->pieces[i].n) continue;
        int j = row->n;
        if (j < ALTERNATIVES) ++row->n;
        else --j;
        for (; j > 0 && row->arc[j - 1].loss > gap; --j) row->arc[j] = row->arc[j - 1];
        row->arc[j].id = i;
        row->arc[j].loss = gap;
        if (row->n == ALTERNATIVES) bound = row->arc[row->n - 1].loss;
    }
}

// Viterbi alignment for all the taught forms at once. Each reachable trie
// prefix either stays put on a blank or consumes one complete piece. A
// prefix shared by different segmentations pays only for the best path.
static void relax(ear_vocabulary * v, int side, int node, float cost, int * count) {
    if (!(cost <= v->limit)) return;
    float * prev = &v->nodes[node].cost[side];
    if (*prev < 0) v->active[side][(*count)++] = node;
    else if (*prev <= cost) return;
    *prev = cost;
}

static int align_forms(ear_vocabulary * v, const ear_step * rows, int count) {
    int n = 0;
    relax(v, 0, 0, 0.0f, &n);
    for (int t = 0; t < count; ++t) {
        const ear_step * r = rows + t;
        const int side = t & 1;
        int next = 0;
        for (int j = 0; j < n; ++j) {
            const int parent = v->active[side][j];
            const float cost = v->nodes[parent].cost[side];
            v->nodes[parent].cost[side] = -1;
            // A blank can delay the greedy emission to a later frame. Its
            // score here is not evidence that a whole spoken piece may be
            // deleted (e.g. выдвижение -> движение). Cover every emission.
            if (r->blank) relax(v, !side, parent, cost, &next);
            for (int a = 0; a < r->n; ++a) {
                const float loss = cost + r->arc[a].loss;
                if (loss > v->limit) break;
                const ear_piece * p = &v->pieces[r->arc[a].id];
                int idx = parent;
                for (int k = 0; k < p->n; ++k) {
                    idx = child(v, idx, p->key[k]);
                    if (!idx) break;
                }
                if (idx) relax(v, !side, idx, loss, &next);
            }
        }
        n = next;
        if (!n) break;
    }
    return n;
}

// A close spelling only. A brief hesitation by itself is not evidence
// for replacing a short everyday word with a name from the list.
static int near_spelling(const letter * heard, int n, const ear_form * f) {
    const int limit = ORE_MIN(3, ORE_MAX(n, f->n) / 3);
    if (abs(n - f->n) > limit) return 0;
    // A separate prefix may even reverse the meaning (не-).
    if (f->n > n && !memcmp(f->key + f->n - n, heard, (size_t) n)) return 0;
    if (f->n < n && !memcmp(heard + n - f->n, f->key, (size_t) f->n)) return 0;
    int d[LETTERS + 1];
    for (int j = 0; j <= n; ++j) d[j] = j;
    for (int i = 0; i < f->n; ++i) {
        int prev = d[0]++;
        for (int j = 1; j <= n; ++j) {
            const int tmp = d[j];
            d[j] = ORE_MIN(prev + (heard[j - 1] != f->key[i]), 1 + ORE_MIN(d[j - 1], d[j]));
            prev = tmp;
        }
    }
    return d[n] <= limit;
}

static int capital(const char * s) {
    const unsigned char * p = (const unsigned char *) s;
    return (*p >= 'A' && *p <= 'Z') ||
           (*p == 0xd0 && (p[1] == 0x81 || (p[1] >= 0x90 && p[1] <= 0xaf)));
}

static int initials(const char * s, int count) {
    for (int i = 0; i < count; ++i) {
        if (!capital(s)) return 0;
        s += (unsigned char) *s < 128 ? 1 : 2;
    }
    return 1;
}

int ore_ear_match_word(ore_ear * e, const ear_word_item * word, char out[EAR_SPELLING_BYTES]) {
    const ore_ear_model * m = e->m;
    ear_vocabulary * v = e->vocabulary;
    const char * text = e->word_chars + word->text_off;
    const int bytes = (int) word->text_len;
    if (bytes >= EAR_SPELLING_BYTES) return 0;

    // Keep quotes and punctuation byte for byte. Ignore compound words and
    // pieces containing both letters and a word boundary.
    int start = -1, end = -1, prefix = 0, length = 0;
    for (int j = word->first_step; j <= word->last_step; ++j) {
        const int id = e->steps[j].best;
        if (id == m->n_pieces) continue;
        const int len = (int) m->piece_len[id];
        const char * s = m->piece[id];
        if (len == 3 && !memcmp(s, "▁", 3)) continue;
        if (v->pieces[id].n) {
            if (start < 0) start = j;
            end = j + 1;
            length += len;
        } else {
            if (len != 1 || !strchr(".,!?;:\"'()", *s)) return 0;
            if (start < 0) prefix += len;
        }
    }
    if (start < 0 || prefix + length > bytes) return 0;
    letter heard[LETTERS];
    const int n = fold(text + prefix, (size_t) length, heard, LETTERS);
    if (n < 3) return 0;
    // Include blanks on both sides, stopping at the adjoining marker or mark.
    while (start && e->steps[start - 1].best == m->n_pieces) --start;
    while (end < e->step_count && e->steps[end].best == m->n_pieces) ++end;
    const int count = align_forms(v, e->steps + start, end - start);
    const int side = (end - start) & 1;
    float best = allowance;
    const ear_form * chosen = NULL;
    for (int j = 0; j < count; ++j) {
        ear_node * node = &v->nodes[v->active[side][j]];
        const float gap = node->cost[side];
        node->cost[side] = -1;
        if (!node->terminal) continue;
        const ear_form * f = &v->forms[node->terminal - 1];
        const int exact = n == f->n && !memcmp(heard, f->key, (size_t) n);
        if (!exact) {
            if (word->certainty >= 0.95f || f->alias || !near_spelling(heard, n, f)) continue;
            // Short ordinary words have too many near neighbours. In
            // particular, don't turn one into a new proper name.
            const int name = capital(f->written);
            if (capital(text + prefix) != name) continue;
            if (ORE_MIN(n, f->n) < 5 && !name) continue;
            if (ORE_MIN(n, f->n) == 3 &&
                (!initials(text + prefix, n) || !initials(f->written, f->n))) continue;
            // Don't force competing grammatical endings on an ordinary
            // word whose stem was already clear.
            const int stem = ORE_MAX(n, f->n) - 2;
            if (!name && stem >= 4 && stem <= ORE_MIN(n, f->n) &&
                !memcmp(heard, f->key, (size_t) stem)) continue;
        }
        const float loss = gap / f->weight;
        if (loss < best || (loss == best && exact)) {
            best = loss;
            chosen = f;
        }
    }
    if (!chosen) return 0;
    // Neither uncapitalize a sentence nor remove a written ё. An exact
    // pronunciation of a Latin name still gets the caller's spelling.
    if (chosen->key[0] >= 128 && !chosen->alias && chosen->n == n &&
        !memcmp(chosen->key, heard, (size_t) n) &&
        (word->certainty >= 0.95f || !capital(chosen->written) || strstr(text, "ё") || strstr(text, "Ё"))) return 0;
    const int len = (int) strlen(chosen->written);
    if (bytes - length + len >= EAR_SPELLING_BYTES) return 0;
    memcpy(out, text, (size_t) prefix);
    memcpy(out + prefix, chosen->written, (size_t) len);
    memcpy(out + prefix + len, text + prefix + length, (size_t) (bytes - prefix - length + 1));
    return strcmp(out, text) != 0;
}
