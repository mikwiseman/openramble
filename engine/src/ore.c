// ore.c - the public interface: models, sessions, and turning the decoder's
// tokens into text, words and times.
#include "ore.h"

#include "ore_internal.h"

#define ORE_VERSION "0.1.0"

const char * ore_version(void) { return ORE_VERSION; }

// ---- result -------------------------------------------------------------------

typedef struct {
    int     id;
    float   p;
    int64_t t0, t1;
    size_t  text;  // offset into the arena
} res_token;

typedef struct {
    int64_t t0, t1;
    size_t  text;
} res_word;

typedef struct {
    char *      arena;  // NUL-terminated strings, one after another
    size_t      len, cap;
    char *      text;   // the whole transcript
    size_t      text_len, text_cap;
    res_token * tok;
    int         n_tok, cap_tok;
    res_word *  word;
    int         n_word, cap_word;
} ore_result;

static char * arena_room(ore_result * r, size_t n) {
    if (r->len + n > r->cap) {
        size_t cap = r->cap ? r->cap * 2 : 1024;
        while (cap < r->len + n) cap *= 2;
        char * a = (char *) realloc(r->arena, cap);
        if (!a) return NULL;
        r->arena = a;
        r->cap   = cap;
    }
    return r->arena + r->len;
}

static char * text_room(ore_result * r, size_t n) {
    if (r->text_len + n > r->text_cap) {
        size_t cap = r->text_cap ? r->text_cap * 2 : 1024;
        while (cap < r->text_len + n) cap *= 2;
        char * a = (char *) realloc(r->text, cap);
        if (!a) return NULL;
        r->text     = a;
        r->text_cap = cap;
    }
    return r->text + r->text_len;
}

static int result_clear(ore_result * r) {
    r->len = r->text_len = 0;
    r->n_tok = r->n_word = 0;
    char * t             = text_room(r, 1);
    if (!t) return 0;
    t[0] = 0;
    return 1;
}

static void result_free(ore_result * r) {
    if (!r) return;
    free(r->arena);
    free(r->text);
    free(r->tok);
    free(r->word);
    free(r);
}

static int is_greek_letter(uint32_t cp) {
    if (cp >= 0x0386u && cp <= 0x03CEu) {
        return cp != 0x0387u && cp != 0x038Bu && cp != 0x038Du && cp != 0x03A2u;
    }
    return cp >= 0x1F00u && cp <= 0x1FFFu;
}

static size_t decode_utf8(const char * s, size_t len, uint32_t * out) {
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

// Restores Modern Greek word-final sigma (σ -> ς) in place. Both characters are
// two UTF-8 bytes (CF 83 -> CF 82), so length never changes and non-Greek text
// is untouched.
void ore_fix_greek_final_sigma(char * s, size_t n) {
    int prev_greek = 0;
    for (size_t i = 0; i < n;) {
        uint32_t     cp = 0;
        const size_t l  = decode_utf8(s + i, n - i, &cp);
        if (cp == 0x03C3u && l == 2 && prev_greek) {
            int next_greek = 0;
            if (i + l < n) {
                uint32_t ncp = 0;
                decode_utf8(s + i + l, n - (i + l), &ncp);
                next_greek = is_greek_letter(ncp);
            }
            if (!next_greek) {
                s[i + 1] = (char) 0x82;  // U+03C2 (ς)
                cp       = 0x03C2u;
            }
        }
        prev_greek = is_greek_letter(cp);
        i += l;
    }
}

// ---- letters the alphabet lacks ---------------------------------------------------

// The recognizer's alphabet has no "ς", no "ё" and no typographic apostrophe, so
// a model trained on texts that carry them writes the unknown piece in their
// place: "τη?", "вс?", "l?hôtel". Dropping it loses a letter the model heard.
// Within a word its neighbours say which letter it is. Where they don't (a
// quote mark, a dash), nothing is written, as before.

enum { LETTER_NONE, LETTER_GREEK, LETTER_CYRILLIC, LETTER_LATIN };

static int letter_script(uint32_t cp) {
    if (is_greek_letter(cp)) return LETTER_GREEK;
    if ((cp >= 0x0400u && cp <= 0x0481u) || (cp >= 0x048Au && cp <= 0x052Fu)) return LETTER_CYRILLIC;
    if ((cp >= 'A' && cp <= 'Z') || (cp >= 'a' && cp <= 'z')) return LETTER_LATIN;
    if (cp >= 0x00C0u && cp <= 0x024Fu && cp != 0x00D7u && cp != 0x00F7u) return LETTER_LATIN;
    return LETTER_NONE;
}

// Small form of ASCII and Cyrillic capitals; everything else stays.
static uint32_t small_letter(uint32_t cp) {
    if (cp >= 'A' && cp <= 'Z') return cp + 32u;
    if (cp >= 0x0410u && cp <= 0x042Fu) return cp + 32u;
    if (cp >= 0x0400u && cp <= 0x040Fu) return cp + 80u;
    return cp;
}

static int is_greek_vowel(uint32_t cp) {
    switch (cp) {
        case 0x03B1u: case 0x03B5u: case 0x03B7u: case 0x03B9u: case 0x03BFu: case 0x03C5u: case 0x03C9u:
        case 0x03ACu: case 0x03ADu: case 0x03AEu: case 0x03AFu: case 0x03CCu: case 0x03CDu: case 0x03CEu:
        case 0x03CAu: case 0x03CBu: return 1;
        default: return 0;
    }
}

enum { UNKNOWN_CONTEXT = 24 };

static int same_letters(const uint32_t * a, int n, const char * word) {
    const size_t len = strlen(word);
    size_t       at  = 0;
    for (int i = 0; i < n; ++i) {
        uint32_t cp = 0;
        if (at >= len) return 0;
        at += decode_utf8(word + at, len - at, &cp);
        if (cp != a[i]) return 0;
    }
    return at == len;
}

static int one_of(const uint32_t * a, int n, const char * const * words, size_t count) {
    for (size_t i = 0; i < count; ++i) {
        if (same_letters(a, n, words[i])) return 1;
    }
    return 0;
}

// `left`: the letters that end right before the unknown one, `right`: those
// that start right after it, both small and of one script. `right_capitals`:
// how many capitals `right` had at its start.
static const char * unknown_letter(const uint32_t * left, int nl, const uint32_t * right, int nr,
                                   int right_capitals) {
    // Russian words that end in ё, without it.
    static const char * const yo_end[] = { "вс",   "е",    "не",    "мо",   "тво",  "сво",  "ещ",   "ч",    "чь",
                                           "ничь", "бель", "врань", "жиль", "ружь", "сырь", "старь", "тряпь" };
    // What stands before an apostrophe in French, Italian, Catalan and English.
    static const char * const elided[] = { "l",      "d",      "n",     "s",      "c",     "j",     "m",    "t",
                                           "qu",     "jusqu",  "lorsqu", "puisqu", "quoiqu", "quelqu", "entr", "presqu",
                                           "aujourd", "un",    "dell",  "all",    "nell",  "sull",  "dall", "quest",
                                           "quell",  "bell",   "sant",  "tutt",   "mezz",  "anch",  "com",  "dov",
                                           "cos",    "senz",   "nient", "gl",     "o" };
    // What stands after it in English.
    static const char * const clitic[] = { "s", "t", "d", "m", "ll", "re", "ve" };
    const int l = nl ? letter_script(left[nl - 1]) : LETTER_NONE;
    const int r = nr ? letter_script(right[0]) : LETTER_NONE;
    if (l == LETTER_GREEK && r != LETTER_GREEK) return is_greek_vowel(left[nl - 1]) ? "ς" : NULL;
    if (r == LETTER_CYRILLIC && l == LETTER_CYRILLIC) {
        // Ukrainian п'ять, об'єкт: я, ю, є and ї follow an apostrophe.
        return right[0] == 0x044Fu || right[0] == 0x044Eu || right[0] == 0x0454u || right[0] == 0x0457u ? "'" : "ё";
    }
    if (l == LETTER_CYRILLIC && r == LETTER_NONE) {
        return one_of(left, nl, yo_end, sizeof(yo_end) / sizeof(yo_end[0])) ? "ё" : NULL;
    }
    if (l == LETTER_NONE && r == LETTER_CYRILLIC) {
        // ёлка, ёлочка, ёмкий, ёрш: no Russian word begins with what is left.
        return same_letters(right, nr < 2 ? nr : 2, "лк") || same_letters(right, nr < 2 ? nr : 2, "мк") ||
                       same_letters(right, nr < 2 ? nr : 2, "рш") || same_letters(right, nr < 3 ? nr : 3, "лоч")
                   ? "ё"
                   : NULL;
    }
    if (l == LETTER_LATIN && r == LETTER_LATIN) {
        // L'Oréal takes an apostrophe, R&D and AT&T don't.
        if (right_capitals > 1 || (right_capitals == 1 && nr < 2)) return NULL;
        return one_of(left, nl, elided, sizeof(elided) / sizeof(elided[0])) ||
                       (!right_capitals && one_of(right, nr, clitic, sizeof(clitic) / sizeof(clitic[0])))
                   ? "'"
                   : NULL;
    }
    return NULL;
}

// The letters of one script next to the piece at `at`, within its word:
// `step` -1 reads to the left, +1 to the right. In reading order, the nearest
// ones when more than fit.
static int letters_beside(const struct ore_model * m, const ore_raw_token * raw, int n, int at, int step,
                          uint32_t out[UNKNOWN_CONTEXT]) {
    int  first = at, last = at;
    if (step < 0) {
        while (first > 0) {
            if (ore_piece_is_special(m, raw[first - 1].id)) break;
            --first;
            if (ore_piece_starts_word(m, raw[first].id)) break;
        }
        last = at - 1;
    } else {
        first = at + 1;
        while (last + 1 < n && !ore_piece_is_special(m, raw[last + 1].id) &&
               !ore_piece_starts_word(m, raw[last + 1].id)) ++last;
    }
    int count = 0, script = LETTER_NONE;
    for (int i = first; i <= last; ++i) {
        char piece[256];
        if (4 * (size_t) m->vocab.piece_len[raw[i].id] + 1 > sizeof(piece)) return 0;
        const size_t bytes = ore_piece_text(m, raw[i].id, piece);
        for (size_t b = 0; b < bytes;) {
            uint32_t cp = 0;
            b += decode_utf8(piece + b, bytes - b, &cp);
            const int sc = letter_script(cp);
            if (step > 0 && (sc == LETTER_NONE || (count > 0 && sc != script))) return count;
            if (sc == LETTER_NONE || sc != script) count = 0;
            script = sc;
            if (sc == LETTER_NONE) continue;
            if (count == UNKNOWN_CONTEXT) {
                if (step > 0) return count;
                memmove(out, out + 1, sizeof(out[0]) * (UNKNOWN_CONTEXT - 1));
                --count;
            }
            out[count++] = cp;
        }
    }
    return count;
}

size_t ore_raw_text(const struct ore_model * m, const ore_raw_token * raw, int n, int i, char * out) {
    if (!ore_piece_is_special(m, raw[i].id)) return ore_piece_text(m, raw[i].id, out);
    if (!ore_piece_is_unknown(m, raw[i].id)) return 0;
    uint32_t  left[UNKNOWN_CONTEXT], right[UNKNOWN_CONTEXT];
    const int nl       = letters_beside(m, raw, n, i, -1, left);
    const int nr       = letters_beside(m, raw, n, i, 1, right);
    int       capitals = 0;
    while (capitals < nr && small_letter(right[capitals]) != right[capitals]) ++capitals;
    for (int k = 0; k < nl; ++k) left[k] = small_letter(left[k]);
    for (int k = 0; k < nr; ++k) right[k] = small_letter(right[k]);
    const char * letter = unknown_letter(left, nl, right, nr, capitals);
    if (!letter) return 0;
    const size_t bytes = strlen(letter);
    memcpy(out, letter, bytes);
    return bytes;
}

// True when the token writes something: its own piece, or the letter an
// unknown piece stands for.
static int raw_is_written(const struct ore_model * m, const ore_raw_token * raw, int n, int i) {
    char letter[8];
    return !ore_piece_is_special(m, raw[i].id) ||
           (ore_piece_is_unknown(m, raw[i].id) && ore_raw_text(m, raw, n, i, letter) > 0);
}

static int is_ascii_punct(unsigned char c) {
    return c == '.' || c == ',' || c == '!' || c == '?' || c == ';' || c == ':' || c == '"' || c == '\'';
}

// ASCII case-insensitive, outer-punctuation-trimmed word match for boundary dedup.
static int words_match_boundary(const char * a, const char * b) {
    size_t la = strlen(a), lb = strlen(b);
    size_t sa = 0, sb = 0;
    while (sa < la && (a[sa] == ' ' || is_ascii_punct((unsigned char) a[sa]))) ++sa;
    while (la > sa && (a[la - 1] == ' ' || is_ascii_punct((unsigned char) a[la - 1]))) --la;
    while (sb < lb && (b[sb] == ' ' || is_ascii_punct((unsigned char) b[sb]))) ++sb;
    while (lb > sb && (b[lb - 1] == ' ' || is_ascii_punct((unsigned char) b[lb - 1]))) --lb;
    if (la - sa == 0 || (la - sa) != (lb - sb)) return 0;
    for (size_t i = 0; i < la - sa; ++i) {
        unsigned char ca = (unsigned char) a[sa + i];
        unsigned char cb = (unsigned char) b[sb + i];
        if (ca >= 'A' && ca <= 'Z') ca = (unsigned char) (ca - 'A' + 'a');
        if (cb >= 'A' && cb <= 'Z') cb = (unsigned char) (cb - 'A' + 'a');
        if (ca != cb) return 0;
    }
    return 1;
}

// A mark as a piece of its own, or a piece that is never text.
static int says_nothing(const struct ore_model * m, int id) {
    if (ore_piece_is_special(m, id)) return 1;
    return id >= 0 && id < m->vocab.n_tokens && m->vocab.piece_len[id] == 1 && strchr(".,?!:;", m->vocab.piece[id][0]);
}

// A take that stops inside a word leaves the decoder writing on without moving
// in time: "linked" became "linked to the bank". Every piece of such a word
// stands on the last word's step and lasts nothing. The text ends before its
// first word of that kind that is less sure than a rescued fragment must be,
// with the mark it had at the end. A take never loses its first word. In 534
// takes cut inside a word this drops 98 words, in 3,187 whole ones 8, and not
// one of them was said.
int ore_drop_timeless_tail(const struct ore_model * m, ore_raw_token * raw, int n_raw) {
    int last = n_raw;
    while (last > 0 && says_nothing(m, raw[last - 1].id)) --last;
    int keep = last, end = last;
    for (int i = last - 1; i > 0 && raw[i].duration == 0 && raw[i].step == raw[last - 1].step; --i) {
        if (says_nothing(m, raw[i].id)) {
            end = i;
        } else if (ore_piece_starts_word(m, raw[i].id)) {
            if (!ore_isolated_tokens_ok(m, raw + i, end - i)) keep = i;
            end = i;
        }
    }
    if (keep == last) return n_raw;
    if (says_nothing(m, raw[keep - 1].id)) return keep;
    memmove(raw + keep, raw + last, sizeof(*raw) * (size_t) (n_raw - last));
    return keep + n_raw - last;
}

// Appends the decoder's raw tokens as tokens, words and transcript text. For
// a piece of a long clip, `offset_ms` moves the times to the piece's place in
// the clip and `end_ms` (when not negative) is the piece's end, which no time
// may pass. When `keep_lo_ms` or `keep_hi_ms` is non-negative (overlapped
// valley-cut piece), words are filtered by midpoint timestamp to [keep_lo_ms,
// keep_hi_ms) and any duplicate word right across the boundary is dropped.
static int result_append_window(struct ore_session * s, double offset_ms, double end_ms, double keep_lo_ms,
                                double keep_hi_ms, int dedup_boundary) {
    const struct ore_model * m = s->m;
    ore_result *             r = (ore_result *) s->res;
    const ore_dec *          d = &s->dec;
    // Every search and retry is over and these are the words that stay.
    const double t_marks = ore_now_ms();
    s->dec.n_raw         = ore_drop_timeless_tail(m, s->dec.raw, s->dec.n_raw);
    const char   before  = r->text_len > 0 ? r->text[r->text_len - 1] : '.';
    const int    opens   = before == '.' || before == '?' || before == '!';
    ore_usual_spelling(s);
    ore_drop_stray_letters(s);
    ore_cross_out(s, opens);
    ore_restore_marks(s, opens);
    ore_hear_questions(s);
    s->t_decode += ore_now_ms() - t_marks;
    // One encoder frame is 8 mel hops.
    const double frame_ms = 1000.0 * 8.0 * (double) m->mel.hop_length / (double) m->mel.sample_rate;
    const int    first    = r->n_tok;
    const int    windowed = (keep_lo_ms >= 0.0 || keep_hi_ms >= 0.0);

    int           n_ns = 0;
    int *         ns_i = NULL;
    unsigned char * keep_tok = NULL;
    if (windowed && d->n_raw > 0) {
        ns_i     = (int *) malloc(sizeof(int) * (size_t) d->n_raw);
        keep_tok = (unsigned char *) calloc((size_t) d->n_raw, 1);
        if (!ns_i || !keep_tok) {
            free(ns_i);
            free(keep_tok);
            return 0;
        }
        for (int i = 0; i < d->n_raw; ++i) {
            if (raw_is_written(m, d->raw, d->n_raw, i)) ns_i[n_ns++] = i;
        }
        // Group non-special tokens into whole words and keep words whose midpoint
        // falls in [keep_lo_ms, keep_hi_ms), skipping boundary duplicates.
        int first_kept_checked = 0;
        for (int wi = 0; wi < n_ns;) {
            int wj = wi + 1;
            while (wj < n_ns && !ore_piece_starts_word(m, d->raw[ns_i[wj]].id)) ++wj;
            const ore_raw_token * rt0 = &d->raw[ns_i[wi]];
            const ore_raw_token * rt1 = &d->raw[ns_i[wj - 1]];
            double                t0  = frame_ms * (double) rt0->step + offset_ms;
            double                t1  = frame_ms * ((double) rt1->step + (double) rt1->duration) + offset_ms;
            if (end_ms >= 0.0) {
                if (t0 > end_ms) t0 = end_ms;
                if (t1 > end_ms) t1 = end_ms;
            }
            const double mid = 0.5 * (t0 + t1);
            int          ok_w = 1;
            if (keep_lo_ms >= 0.0 && mid < keep_lo_ms) ok_w = 0;
            if (keep_hi_ms >= 0.0 && mid >= keep_hi_ms) ok_w = 0;
            if (ok_w && dedup_boundary && !first_kept_checked && r->n_word > 0) {
                first_kept_checked = 1;
                if (keep_lo_ms < 0.0 || t0 <= keep_lo_ms + 600.0) {
                    char   wbuf[256];
                    size_t wn = 0;
                    for (int q = wi; q < wj; ++q) {
                        const int tid = d->raw[ns_i[q]].id;
                        if (wn + (size_t) m->vocab.piece_len[tid] + 4 < sizeof(wbuf)) {
                            wn += ore_raw_text(m, d->raw, d->n_raw, ns_i[q], wbuf + wn);
                        }
                    }
                    wbuf[wn] = 0;
                    ore_fix_greek_final_sigma(wbuf, wn);
                    const char * prev_w = r->arena + r->word[r->n_word - 1].text;
                    if (words_match_boundary(prev_w, wbuf)) {
                        ok_w = 0;
                    }
                }
            }
            if (ok_w) {
                for (int q = wi; q < wj; ++q) keep_tok[ns_i[q]] = 1;
            }
            wi = wj;
        }
        free(ns_i);
    }

    for (int i = 0; i < d->n_raw; ++i) {
        const ore_raw_token * rt = &d->raw[i];
        if (!raw_is_written(m, d->raw, d->n_raw, i)) continue;
        if (keep_tok && !keep_tok[i]) continue;
        if (r->n_tok == r->cap_tok) {
            const int   cap = r->cap_tok ? r->cap_tok * 2 : 256;
            res_token * nt  = (res_token *) realloc(r->tok, sizeof(res_token) * (size_t) cap);
            if (!nt) {
                free(keep_tok);
                return 0;
            }
            r->tok     = nt;
            r->cap_tok = cap;
        }
        char * dst = arena_room(r, (size_t) m->vocab.piece_len[rt->id] + 8);
        if (!dst) {
            free(keep_tok);
            return 0;
        }
        const size_t n = ore_raw_text(m, d->raw, d->n_raw, i, dst);
        dst[n]         = 0;
        res_token * t  = &r->tok[r->n_tok++];
        t->id          = rt->id;
        t->p           = rt->p;
        t->t0          = (int64_t) llround(frame_ms * (double) rt->step);
        t->t1          = (int64_t) llround(frame_ms * ((double) rt->step + (double) rt->duration));
        if (offset_ms != 0.0 || end_ms >= 0.0) {
            const double a = (double) t->t0 + offset_ms, b = (double) t->t1 + offset_ms;
            if (end_ms >= 0.0) {
                t->t0 = (int64_t) llround(a < end_ms ? a : end_ms);
                t->t1 = (int64_t) llround(b < end_ms ? b : end_ms);
            } else {
                t->t0 = (int64_t) llround(a);
                t->t1 = (int64_t) llround(b);
            }
        }
        t->text = r->len;
        r->len += n + 1;
    }
    free(keep_tok);
    if (r->n_tok == first) return 1;

    // Words: the first token opens one, and so does every piece that begins
    // with the word marker. A word's text is its pieces without the leading
    // space.
    for (int i = first; i < r->n_tok;) {
        int j = i + 1;
        while (j < r->n_tok && !ore_piece_starts_word(m, r->tok[j].id)) ++j;
        size_t bytes = 1;
        for (int q = i; q < j; ++q) bytes += strlen(r->arena + r->tok[q].text);
        if (r->n_word == r->cap_word) {
            const int  cap = r->cap_word ? r->cap_word * 2 : 128;
            res_word * nw  = (res_word *) realloc(r->word, sizeof(res_word) * (size_t) cap);
            if (!nw) return 0;
            r->word     = nw;
            r->cap_word = cap;
        }
        char * dst = arena_room(r, bytes);
        if (!dst) return 0;
        size_t w = 0;
        for (int q = i; q < j; ++q) {
            const char * tx = r->arena + r->tok[q].text;
            const size_t n  = strlen(tx);
            memcpy(dst + w, tx, n);
            w += n;
        }
        dst[w] = 0;
        ore_fix_greek_final_sigma(dst, w);
        res_word * wd = &r->word[r->n_word++];
        wd->t0        = r->tok[i].t0;
        wd->t1        = r->tok[j - 1].t1;
        wd->text      = r->len + ((w > 0 && dst[0] == ' ') ? 1 : 0);
        r->len += w + 1;
        i = j;
    }

    // The transcript: this piece's text with runs of spaces collapsed and the
    // ends trimmed, joined to what came before by one space.
    size_t bytes = 2;
    for (int i = first; i < r->n_tok; ++i) bytes += strlen(r->arena + r->tok[i].text);
    char * dst = text_room(r, bytes);
    if (!dst) return 0;
    size_t w = 0;
    if (r->text_len > 0) dst[w++] = ' ';
    const size_t start = w;
    for (int i = first; i < r->n_tok; ++i) {
        for (const char * c = r->arena + r->tok[i].text; *c; ++c) {
            if (*c == ' ' && (w == start || dst[w - 1] == ' ')) continue;
            dst[w++] = *c;
        }
    }
    while (w > start && dst[w - 1] == ' ') --w;
    if (w == start) w = 0;  // nothing but spaces: no separator either
    dst[w] = 0;
    if (w > start) ore_fix_greek_final_sigma(dst + start, w - start);
    r->text_len += w;
    return 1;
}

int ore_append_window_for_test(struct ore_session * s, double offset_ms, double end_ms, double keep_lo_ms,
                               double keep_hi_ms, int dedup_boundary) {
    return result_append_window(s, offset_ms, end_ms, keep_lo_ms, keep_hi_ms, dedup_boundary);
}

// ---- model ----------------------------------------------------------------------

ore_model * ore_model_open(const char * path, const char ** error) {
    if (!path) {
        if (error) *error = "no path";
        return NULL;
    }
    return ore_model_open_internal(path, NULL, 0, error);
}

ore_model * ore_model_open_memory(const void * bytes, size_t size, const char ** error) {
    if (!bytes) {
        if (error) *error = "no bytes";
        return NULL;
    }
    return ore_model_open_internal(NULL, bytes, size, error);
}

void ore_model_read_ahead(const ore_model * m) {
    if (!m) return;
    ore_gguf_read_ahead(m->g);
    ore_addon_read_ahead(m->addon);
}

void ore_session_set_addon(ore_session * s, int enabled) {
    if (s) s->addon_enabled = enabled != 0;
}

int ore_session_addon_enabled(const ore_session * s) { return (s && s->addon_enabled != 0) ? 1 : 0; }

void ore_model_close(ore_model * model) { ore_model_close_internal(model); }

// ---- session --------------------------------------------------------------------

// For the tools and tests: a session on a named kernel table.
ore_session * ore_session_open_kernels(const ore_model * model, int threads, const char * kernels) {
    if (!model) return NULL;
#if ORE_HAS_METAL
    const int want_metal = (kernels == NULL) || (strcmp(kernels, "metal") == 0);
    const int must_metal = (kernels != NULL && strcmp(kernels, "metal") == 0);
    const ore_kernels * k = must_metal ? ore_voice_kernels() : (kernels ? ore_kernels_named(kernels) : ore_voice_kernels());
#else
    const ore_kernels * k = kernels ? ore_kernels_named(kernels) : ore_voice_kernels();
#endif
    if (!k) return NULL;
    ore_session * s = (ore_session *) calloc(1, sizeof(*s));
    if (!s) return NULL;
    s->m    = model;
    s->k    = k;
    s->pool = ore_pool_new(threads);
    s->res  = calloc(1, sizeof(ore_result));
    if (!s->pool || !s->res) {
        ore_session_close(s);
        return NULL;
    }
    s->n_threads  = ore_pool_threads(s->pool);
    s->n_enc_taps = 0;
    for (int ti = 0; ti < ORE_ENC_TAP_MAX; ++ti) s->enc_tap_layers[ti] = ORE_ENC_TAP_OFF;
#if ORE_HAS_METAL
    ore_atomic_store_i32(&s->gpu_enabled, want_metal ? 1 : 0);
    // On macOS (or when "metal" is requested explicitly), initialize Metal now
    // so pipelines compile during loadModels(). On iOS, defer until the first
    // GPU-enabled run so a background launch (Action Button / Lock Screen)
    // never touches Metal APIs.
    if (want_metal && (!ORE_IOS || must_metal)) {
        ore_metal_model * mm = ore_metal_model_get(model);
        if (mm) s->metal = ore_metal_session_create(model, mm);
        if (must_metal && !s->metal) {
            ore_session_close(s);
            return NULL;
        }
    }
#endif
    result_clear((ore_result *) s->res);
    return s;
}

ore_session * ore_session_open(const ore_model * model, int threads) {
    return ore_session_open_kernels(model, threads, NULL);
}

static void buf_reset(ore_buf * b) {
    ore_free(b->p);
    b->p   = NULL;
    b->cap = 0;
}

static void free_session_scratch(ore_session * s) {
    ore_buf * bufs[] = { &s->mel, &s->flat, &s->x,   &s->xn, &s->h,  &s->y,  &s->q,  &s->kk,  &s->v,
                         &s->vt,  &s->p,    &s->qu,  &s->qv, &s->o,  &s->gl, &s->cv, &s->pos,
                         &s->pre_x, &s->spk_h, &s->spk_gb, &s->hint_eq, &s->addon_z };
    for (size_t i = 0; i < sizeof(bufs) / sizeof(bufs[0]); ++i) buf_reset(bufs[i]);
    for (int ti = 0; ti < ORE_ENC_TAP_MAX; ++ti) {
        buf_reset(&s->enc_tap_bufs[ti]);
        s->enc_tap_T[ti]   = 0;
        s->enc_tap_dim[ti] = 0;
    }
    s->pre_x_T = s->pre_x_H3 = s->pre_x_T_mel = s->pre_x_samples = s->pre_x_on_metal = 0;
    s->pre_x_hash = 0;
    ore_mel_stream_free(&s->mel_stream);
    s->mel_stream_active = 0;
    s->last_mel_frames   = 0;
    s->last_mel_samples  = 0;
    s->last_mel_hash     = 0;
    s->pos_T = 0;
    free(s->pos_proj);
    s->pos_proj     = NULL;
    s->pos_proj_cap = 0;
    ore_qact_free(&s->in_a.q8k);
    ore_qact_free(&s->in_a.q80);
    buf_reset(&s->in_a.xp);
    s->in_a.have_q8k = s->in_a.have_q80 = s->in_a.have_xp = 0;
    ore_qact_free(&s->in_pos.q8k);
    ore_qact_free(&s->in_pos.q80);
    buf_reset(&s->in_pos.xp);
    s->in_pos.have_q8k = s->in_pos.have_q80 = s->in_pos.have_xp = 0;
    ore_qact_free(&s->hint_in.q8k);
    ore_qact_free(&s->hint_in.q80);
    buf_reset(&s->hint_in.xp);
    s->hint_in.have_q8k = s->hint_in.have_q80 = s->hint_in.have_xp = 0;
    for (int i = 0; i < ORE_MAX_THREADS; ++i) {
        ore_thread_scratch * t = &s->ts[i];
        buf_reset(&t->ac);
        buf_reset(&t->bd);
        buf_reset(&t->pk);
        buf_reset(&t->pk2);
        buf_reset(&t->f);
        for (int j = 0; j < 8; ++j) buf_reset(&t->pre[j]);
    }
    ore_dec * d      = &s->dec;
    ore_buf * dbuf[] = { &d->enc_proj,    &d->pred_proj, &d->state,    &d->logits, &d->probs,
                         &d->boosted,     &d->gates,     &d->recur,    &d->act,    &d->x,
                         &d->span_act,    &d->span_log,  &d->span_pre_hc, &d->span_pre_p0 };
    for (size_t i = 0; i < sizeof(dbuf) / sizeof(dbuf[0]); ++i) buf_reset(dbuf[i]);
    ore_qact_free(&d->span_qact);
    d->span_pre_valid = 0;
    d->span_pre_n     = 0;
    ore_span_free(d);
    free(d->pm_slot);
    d->pm_slot        = NULL;
    d->pm_mask        = 0;
    d->ext_enc_proj   = NULL;
    d->last_proj      = NULL;
    d->last_T         = 0;
    d->last_has_owner = 0;
    free(s->pass_vad);
    s->pass_vad     = NULL;
    s->pass_vad_cap = 0;
    s->pass_vad_n   = 0;
}

void ore_session_prepare(ore_session * s) {
    if (s) ore_encoder_prepare(s);
}

void ore_session_trim(ore_session * s) {
    if (!s) return;
#if ORE_HAS_METAL
    if (s->metal) ore_metal_session_trim(s->metal, 1);
#endif
    free_session_scratch(s);
}

ore_status ore_session_feed_audio(ore_session * s, const float * samples, int n_samples) {
    if (!s || n_samples < 0 || (!samples && n_samples > 0)) return ORE_ERR_INVALID;
    if (n_samples == 0) return ORE_OK;
    if (!s->mel_stream.m) ore_mel_stream_init(&s->mel_stream, &s->m->mel);
    if (!ore_mel_stream_feed(&s->mel_stream, samples, n_samples, s->pool)) return ORE_ERR_MEMORY;
    s->mel_stream_active = 1;
    return ORE_OK;
}

ore_status ore_session_feed_chunk(ore_session * s, const float * chunk, int n_chunk) {
    if (!s || n_chunk < 0 || (!chunk && n_chunk > 0)) return ORE_ERR_INVALID;
    if (n_chunk == 0) return ORE_OK;
    // Cap incremental mel accumulation at 30 s (1.5 MB) so long dictations never grow scratch.
    const int cap_samples = 30 * s->m->mel.sample_rate;
    if (!s->mel_stream.m) ore_mel_stream_init(&s->mel_stream, &s->m->mel);
    if (s->mel_stream.fed_samples + n_chunk > cap_samples) return ORE_OK;
    if (!ore_mel_stream_feed_chunk(&s->mel_stream, chunk, n_chunk, NULL)) return ORE_ERR_MEMORY;
    s->mel_stream_active = 1;
    return ORE_OK;
}

const float * ore_session_last_mel(const ore_session * s, int * out_n_mels, int * out_n_frames, int * out_n_samples) {
    if (!s || !s->mel.p || s->last_mel_frames <= 0 || s->last_mel_samples <= 0) {
        if (out_n_mels) *out_n_mels = 0;
        if (out_n_frames) *out_n_frames = 0;
        if (out_n_samples) *out_n_samples = 0;
        return NULL;
    }
    if (out_n_mels) *out_n_mels = s->m->n_mels;
    if (out_n_frames) *out_n_frames = s->last_mel_frames;
    if (out_n_samples) *out_n_samples = s->last_mel_samples;
    return s->mel.p;
}

static ore_status failure(const ore_session * s);
static ore_status decode_piece_window(ore_session * s, const float * samples, int n_samples, const float * enc, int T,
                                      int frame_offset, double offset_ms, double end_ms, double keep_lo_ms,
                                      double keep_hi_ms, int dedup_boundary, int depth);
static ore_status listen_again(ore_session * s, const float * samples, int n_samples, double first_ms);

void ore_session_reset_mel(ore_session * s) {
    if (!s) return;
    ore_mel_stream_reset(&s->mel_stream);
    s->mel_stream_active = 0;
}

ore_status ore_session_encode_only(ore_session * s, const float * samples, int n_samples) {
    if (!s || !samples || n_samples < 0) return ORE_ERR_INVALID;
    ore_span_free(&s->dec);
    s->dec.n_raw          = 0;
    s->dec.other_from     = 0;
    s->dec.other_to       = 0;
    s->dec.last_proj      = NULL;
    s->dec.ext_enc_proj   = NULL;
    s->dec.last_T         = 0;
    s->dec.last_stretch   = 0.0;
    s->oom                = 0;
    s->t_mel = s->t_encode = s->t_decode = 0.0;
    s->enc_loaded_ptr     = NULL;
    s->enc_loaded_pcm     = NULL;
    s->enc_loaded_T       = 0;
    s->enc_loaded_samples = n_samples;
    for (int ti = 0; ti < ORE_ENC_TAP_MAX; ++ti) {
        s->enc_tap_T[ti]   = 0;
        s->enc_tap_dim[ti] = 0;
    }
    ore_heads_reset_session(s);
    if (!result_clear((ore_result *) s->res)) return ORE_ERR_MEMORY;
    const struct ore_model * m = s->m;
    s->went_before             = s->cut_before;
    s->goes_on                 = s->cut_after;
    if (ore_mel_frames(&m->mel, n_samples) < 3) return ORE_OK;
    if (ore_is_pure_tone(samples, n_samples, m->mel.hop_length)) return ORE_OK;
    if (ore_is_isolated_click(samples, n_samples, m->mel.hop_length)) return ORE_OK;
    if (s->abort_fn && s->abort_fn(s->abort_user)) return ORE_ERR_ABORTED;
    const float * enc            = NULL;
    int           T              = 0;
    const int     saved_hint_seg = s->hints_seg_offset;
    s->fddt_frame_offset         = 0;
    s->hints_seg_offset          = 0;
    ore_atomic_store_i32(&s->in_flight, 1);
    const int ok = ore_encode(s, samples, n_samples, &enc, &T);
    ore_atomic_store_i32(&s->in_flight, 0);
    s->fddt_frame_offset = 0;
    s->hints_seg_offset  = saved_hint_seg;
    if (!ok) return failure(s);
    s->enc_loaded_ptr = enc;
    s->enc_loaded_pcm = samples;
    s->enc_loaded_T   = T;
    return ORE_OK;
}

ore_status ore_session_decode_loaded(ore_session * s) {
    if (!s) return ORE_ERR_INVALID;
    if (s->enc_loaded_T <= 0 || (!s->enc_loaded_ptr && !s->dec.ext_enc_proj)) return ORE_OK;
    if (s->enc_loaded_pcm) {
        const ore_status st = decode_piece_window(s, s->enc_loaded_pcm, s->enc_loaded_samples, s->enc_loaded_ptr,
                                                  s->enc_loaded_T, 0, 0.0, -1.0, -1.0, -1.0, 0, 0);
        s->enc_loaded_pcm   = NULL;
        return st;
    }
    const double t0 = ore_now_ms();
    const int    ok = ore_decode(s, s->enc_loaded_ptr, s->enc_loaded_T, ORE_SCAN_NONE);
    s->t_decode    += ore_now_ms() - t0;
    if (!ok) return failure(s);
    if (!result_append_window(s, 0.0, -1.0, -1.0, -1.0, 0)) return ORE_ERR_MEMORY;
    return ORE_OK;
}

ore_status ore_session_listen_again_loaded(ore_session * s, const float * samples, int n_samples, double first_ms) {
    if (!s || !samples || n_samples <= 0) return ORE_OK;
    ore_atomic_store_i32(&s->in_flight, 1);
    const ore_status st = listen_again(s, samples, n_samples, first_ms);
    ore_atomic_store_i32(&s->in_flight, 0);
    return st;
}

void ore_session_close(ore_session * s) {
    if (!s) return;
#if ORE_HAS_METAL
    ore_metal_session_destroy(s->metal);
#endif
    ore_pool_free(s->pool);
    free_session_scratch(s);
    ore_free(s->owner_fddt);
    s->owner_fddt   = NULL;
    s->owner_fddt_T = 0;
    s->has_owner    = 0;
    ore_hints_session_clear(s);
    free(s->dec.raw);
    free(s->letters);
    ore_boost_free(s->dec.boost);
    ore_taught_free(s->taught);
    ore_heads_free_session(s);
    result_free((ore_result *) s->res);
    free(s);
}

ore_status ore_session_set_vocabulary(ore_session * s, const char * const * terms, int n_terms) {
    if (!s) return ORE_ERR_INVALID;
    return ore_boost_set(s, terms, n_terms) ? ORE_OK : ORE_ERR_MEMORY;
}

ore_status ore_session_set_vocabulary_weighted(ore_session * s, const ore_vocab_entry * entries, int n_entries) {
    if (!s) return ORE_ERR_INVALID;
    return ore_boost_set_weighted(s, entries, n_entries) ? ORE_OK : ORE_ERR_MEMORY;
}

ore_status ore_session_set_taught(ore_session * s, const ore_taught_form * forms, int n) {
    if (!s || n < 0 || (n > 0 && !forms)) return ORE_ERR_INVALID;
    return ore_taught_set(s, forms, n) ? ORE_OK : ORE_ERR_MEMORY;
}

void ore_session_set_cut(ore_session * s, int before, int after) {
    if (!s) return;
    s->cut_before = before != 0;
    s->cut_after  = after != 0;
}

int ore_session_set_speaker_cond(ore_session * s, const float * emb256, const float * fddt_4xT, int T) {
    if (!s) return (int) ORE_ERR_INVALID;
    if (emb256 == NULL) {
        s->has_owner         = 0;
        s->owner_fddt_T      = 0;
        s->fddt_frame_offset = 0;
        memset(s->owner_emb, 0, sizeof(s->owner_emb));
        ore_free(s->owner_fddt);
        s->owner_fddt = NULL;
        return (int) ORE_OK;
    }
    if (T < 0 || (T > 0 && !fddt_4xT)) return (int) ORE_ERR_INVALID;
    double norm2 = 0.0;
    for (int i = 0; i < ORE_SPEAKER_DIM; ++i) {
        if (!isfinite(emb256[i])) return (int) ORE_ERR_INVALID;
        norm2 += (double) emb256[i] * (double) emb256[i];
    }
    if (!isfinite(norm2)) return (int) ORE_ERR_INVALID;
    if (norm2 <= 1e-12) {
        // All-zero embedding clears conditioning (`has_owner = 0`) per spec.
        s->has_owner         = 0;
        s->owner_fddt_T      = 0;
        s->fddt_frame_offset = 0;
        memset(s->owner_emb, 0, sizeof(s->owner_emb));
        ore_free(s->owner_fddt);
        s->owner_fddt = NULL;
        return (int) ORE_OK;
    }
    const size_t n_fddt = (size_t) T * (size_t) ORE_SPEAKER_FDDT_DIM;
    for (size_t i = 0; i < n_fddt; ++i) {
        if (!isfinite(fddt_4xT[i])) return (int) ORE_ERR_INVALID;
    }
    float * fddt_copy = NULL;
    if (n_fddt > 0) {
        fddt_copy = (float *) ore_alloc(n_fddt * sizeof(float));
        if (!fddt_copy) return (int) ORE_ERR_MEMORY;
        memcpy(fddt_copy, fddt_4xT, n_fddt * sizeof(float));
    }
    const float inv = (float) (1.0 / sqrt(norm2));
    for (int i = 0; i < ORE_SPEAKER_DIM; ++i) s->owner_emb[i] = emb256[i] * inv;
    ore_free(s->owner_fddt);
    s->owner_fddt        = fddt_copy;
    s->owner_fddt_T      = T;
    s->fddt_frame_offset = 0;
    s->has_owner         = 1;
    return (int) ORE_OK;
}

void ore_session_set_beam_width(ore_session * s, int width) {
    if (!s) return;
    if (width < 1) width = 1;
    if (width > 8) width = 8;
    s->beam_width = width;
}

void ore_session_set_blank_bias(ore_session * s, float bias) {
    if (!s) return;
    if (!isfinite(bias)) bias = 0.0f;
    if (bias < -4.0f) bias = -4.0f;
    if (bias > 4.0f) bias = 4.0f;
    s->blank_bias = bias;
}

void ore_session_set_token_reward(ore_session * s, float reward) {
    if (!s) return;
    if (!isfinite(reward)) reward = 0.0f;
    if (reward < -2.0f) reward = -2.0f;
    if (reward > 2.0f) reward = 2.0f;
    s->token_reward = reward;
}

ore_status ore_session_set_languages(ore_session * s, const char * const * codes, int n) {
    if (!s || n < 0 || (n > 0 && !codes)) return ORE_ERR_INVALID;
    return ore_letters_set(s, codes, n) ? ORE_OK : ORE_ERR_MEMORY;
}

void ore_session_set_marks(ore_session * s, int enabled) {
    if (s) s->marks_off = !enabled;
}

int ore_session_set_spelling(ore_session * s, const void * table, size_t size) {
    if (!s) return 0;
    s->spelling = ore_spelling_valid((const uint8_t *) table, size) ? (const uint8_t *) table : NULL;
    return s->spelling != NULL;
}

void ore_session_set_crossing_out(ore_session * s, int enabled) {
    if (s) s->crossing_out = enabled != 0;
}

void ore_session_set_listening_again(ore_session * s, int extra_ms) {
    if (s) s->listening_ms = extra_ms;
}

void ore_session_set_enough(ore_session * s, int (*callback)(const char * text, void * user), void * user) {
    if (!s) return;
    s->enough_fn   = callback;
    s->enough_user = user;
}

void ore_session_set_awaited(ore_session * s, int awaited) {
    if (!s) return;
    if (awaited && s->nobody_waits) s->awaited_at = ore_now_ms();
    s->nobody_waits = !awaited;
}

void ore_session_set_bpe_lm(ore_session * s, const ore_bpe_lm * lm, float weight, float token_bonus) {
    if (!s) return;
    if (!isfinite(weight) || weight < 0.0f) weight = 0.0f;
    if (weight > 2.0f) weight = 2.0f;
    if (!isfinite(token_bonus)) token_bonus = 0.0f;
    if (token_bonus < -4.0f) token_bonus = -4.0f;
    if (token_bonus > 4.0f) token_bonus = 4.0f;
    s->bpe_lm         = (lm != NULL && weight > 0.0f) ? lm : NULL;
    s->lm_weight      = (s->bpe_lm != NULL) ? weight : 0.0f;
    s->lm_token_bonus = token_bonus;
}

void ore_session_set_abort(ore_session * s, int (*callback)(void * user), void * user) {
    if (!s) return;
    s->abort_fn   = callback;
    s->abort_user = user;
}

void ore_session_set_gpu_enabled(ore_session * s, int enabled) {
    if (!s) return;
    ore_atomic_store_i32(&s->gpu_enabled, enabled ? 1 : 0);
}

void ore_session_wake_gpu(ore_session * s) {
    if (!s) return;
#if ORE_HAS_METAL
    if (!ore_session_gpu_allowed(s)) return;
    if (ore_atomic_load_i32(&s->in_flight) != 0) return;
    if (s->metal) ore_metal_session_wake(s->metal);
#endif
}

void ore_session_prewarm_gpu(ore_session * s) {
    if (!s) return;
#if ORE_HAS_METAL
    if (!ore_session_gpu_allowed(s)) return;
    if (ore_atomic_load_i32(&s->in_flight) != 0) return;
    if (s->metal) ore_metal_session_prewarm(s->metal);
#endif
}

void ore_session_set_active_threads(ore_session * s, int threads) {
    if (!s) return;
    ore_pool_set_active_threads(s->pool, threads);
}

void ore_session_set_dump(ore_session * s, ore_dump_fn fn, void * user) {
    s->dump      = fn;
    s->dump_user = user;
}

static ore_status failure(const ore_session * s) {
    if (s->abort_fn && s->abort_fn(s->abort_user)) return ORE_ERR_ABORTED;
    return s->oom ? ORE_ERR_MEMORY : ORE_ERR_INVALID;
}

typedef struct {
    size_t len, text_len;
    int    n_tok, n_word;
} result_mark;

static result_mark result_save(const ore_result * r) {
    result_mark mk = { r->len, r->text_len, r->n_tok, r->n_word };
    return mk;
}

static void result_restore(ore_result * r, result_mark mk) {
    r->len      = mk.len;
    r->text_len = mk.text_len;
    if (r->text) r->text[r->text_len] = 0;
    r->n_tok    = mk.n_tok;
    r->n_word   = mk.n_word;
}

static int cmp_float_asc(const void * a, const void * b) {
    const float fa = *(const float *) a, fb = *(const float *) b;
    return fa < fb ? -1 : (fa > fb ? 1 : 0);
}

void ore_clip_analyze(const float * pcm, int n_samples, int sr, float * env_out, ore_clip_stats * out) {
    memset(out, 0, sizeof(*out));
    if (!pcm || n_samples <= 0 || sr < 50) return;
    const int F  = sr / 50;  // 20 ms frame (320 samples at 16 kHz)
    const int nf = n_samples / F;
    out->n_frames = nf;
    if (nf < 1) {
        float pk = 0.0f;
        for (int i = 0; i < n_samples; ++i) {
            const float av = fabsf(pcm[i]);
            if (av > pk) pk = av;
        }
        out->peak = pk;
        return;
    }
    float * env    = env_out ? env_out : (float *) malloc(sizeof(float) * (size_t) nf);
    float * sorted = (float *) malloc(sizeof(float) * (size_t) nf);
    if (!env || !sorted) {
        if (!env_out) free(env);
        free(sorted);
        return;
    }
    float pk = 0.0f;
    for (int f = 0; f < nf; ++f) {
        double        sq = 0.0;
        const float * p  = pcm + (size_t) f * (size_t) F;
        for (int j = 0; j < F; ++j) {
            const float v  = p[j];
            sq += (double) v * (double) v;
            const float av = fabsf(v);
            if (av > pk) pk = av;
        }
        const float r = sqrtf((float) (sq / (double) F));
        env[f]        = r;
        sorted[f]     = r;
    }
    qsort(sorted, (size_t) nf, sizeof(float), cmp_float_asc);
    // Skip exact-zero frames (e.g. hardware mic warmup or zero-padded edges)
    // when estimating the ambient noise floor so dead zeros cannot collapse
    // `floor` to 1e-5 and inflate DR on short steady-noise or babble takes.
    int nz_start = 0;
    while (nz_start < nf && sorted[nz_start] <= 1e-6f) ++nz_start;
    const int nz = nf - nz_start;
    float     fl = nz > 0 ? sorted[nz_start + nz / 10] : 1e-5f;
    if (fl < 1e-5f) fl = 1e-5f;
    const int   top_i = nf >= 10 ? (nf - 5) : (nf * 3 / 4);
    const float act   = sorted[top_i];
    float       vth   = 2.0f * fl;
    if (vth < 1e-4f) vth = 1e-4f;
    double vsq = 0.0;
    int    nv  = 0;
    for (int f = 0; f < nf; ++f) {
        if (env[f] > vth) {
            vsq += (double) env[f] * (double) env[f];
            ++nv;
        }
    }
    out->peak       = pk;
    out->floor      = fl;
    out->active     = act;
    out->dr_db      = (20.0f / 2.302585093f) * logf((act + 1e-7f) / (fl + 1e-7f));
    out->n_voiced   = nv;
    out->voiced_rms = nv > 0 ? sqrtf((float) (vsq / (double) nv)) : 0.0f;
    free(sorted);
    if (!env_out) free(env);
}

int ore_has_leading_foreground_speech(const float * env, int n_frames, int first_env_frame, float floor_rms,
                                      float rec_rms) {
    if (!env || n_frames < 10 || first_env_frame < 12 || first_env_frame > n_frames || rec_rms <= 1e-4f) return 0;
    // Skip any leading exact-zero hardware warmup hole (>= 40 ms) within the
    // first 300 ms, plus any decaying startup transient that preceded it.
    int start_f = 0;
    int zrun    = 0;
    const int scan_lim = ORE_MIN(first_env_frame, 15);
    for (int f = 0; f < scan_lim; ++f) {
        if (env[f] <= 1e-6f) {
            ++zrun;
        } else {
            if (zrun >= 2) start_f = f;
            zrun = 0;
        }
    }
    float vth = 2.0f * floor_rms;
    if (vth < 1e-4f) vth = 1e-4f;
    double vsq    = 0.0;
    int    n_v    = 0;
    int    n_loud = 0;
    for (int f = start_f; f < first_env_frame; ++f) {
        if (env[f] > vth) {
            vsq += (double) env[f] * (double) env[f];
            ++n_v;
        }
        if (env[f] >= 0.45f * rec_rms) ++n_loud;
    }
    if (n_v < 5 || n_loud < 3) return 0;
    const float lead_rms = sqrtf((float) (vsq / (double) n_v));
    return lead_rms >= 0.50f * rec_rms ? 1 : 0;
}

static int count_non_special(const struct ore_model * m, const ore_dec * d) {
    int count = 0;
    for (int i = 0; i < d->n_raw; ++i) {
        if (!ore_piece_is_special(m, d->raw[i].id)) ++count;
    }
    return count;
}

static void token_step_bounds(const struct ore_model * m, const ore_dec * d, int * out_first_step,
                              int * out_last_end_step, int * out_count) {
    int first = -1, last_end = -1, count = 0;
    for (int i = 0; i < d->n_raw; ++i) {
        if (ore_piece_is_special(m, d->raw[i].id)) continue;
        const int st = d->raw[i].step;
        const int en = st + (d->raw[i].duration > 0 ? d->raw[i].duration : 1);
        if (first < 0) first = st;
        if (en > last_end) last_end = en;
        ++count;
    }
    *out_first_step    = first;
    *out_last_end_step = last_end;
    *out_count         = count;
}

static double clamp_end_ms(double candidate_end_ms, double parent_end_ms) {
    if (parent_end_ms >= 0.0 && candidate_end_ms > parent_end_ms) return parent_end_ms;
    return candidate_end_ms;
}

typedef enum {
    RECOVERY_ERROR = -1,
    RECOVERY_NONE,
    RECOVERY_CHECK,
    RECOVERY_FULL,
    RECOVERY_ISOLATED
} recovery_level;

enum { MAX_VAD_ISLANDS = 32 };

// A sinusoid satisfies x[t-1] + x[t+1] = 2 cos(w) x[t]. Fit the
// coefficient per 10 ms so that a swept tone is also recognized. Pure
// tones (residual <= 1e-5 * energy) skip decoding before the first pass.
int ore_is_pure_tone(const float * samples, int n, int hop) {
    if (!samples || hop <= 0 || n <= hop + 1) return 0;
    double energy = 0.0, residual = 0.0;
    for (int i = 1; i + hop < n; i += hop) {
        double aa = 0.0, ab = 0.0, bb = 0.0;
        for (int j = i; j < i + hop; ++j) {
            const double a = samples[j];
            const double b = (double) samples[j - 1] + samples[j + 1];
            aa += a * a;
            ab += a * b;
            bb += b * b;
        }
        energy += aa;
        if (aa > 1e-16) residual += bb - ab * ab / aa;
    }
    return energy > 0.0 && residual <= 1e-5 * energy;
}

// A quiet room can make the model write words nobody said: 31 words in four
// quiet recordings of everyday sounds in the crowded-rooms DEV set. Only a
// piece that never reaches the speech peak asks the speech detector, so
// ordinary dictation pays nothing. The detector does not depend on level: all
// 200 phone questions it was tried on kept a sure frame when made 25 and 35 dB
// quieter, which is what lets a quiet microphone keep its words.
static int stays_quiet(const float * samples, int n) {
    if (!samples || n <= 0) return 0;
    for (int i = 0; i < n; ++i) {
        if (fabsf(samples[i]) >= 0.02f) return 0;
    }
    return 1;
}

int ore_is_quiet_room(const float * samples, int n, const float * probs, int n_probs) {
    if (!stays_quiet(samples, n) || !probs || n_probs <= 0) return 0;
    for (int i = 0; i < n_probs; ++i) {
        if (probs[i] >= 0.95f) return 0;
    }
    return 1;
}

// A single impact can decode as an acknowledgement. Only reject it if
// every sample above -60 dBFS fits in one 10 ms hop and the peak is loud.
// Any other audible activity, including a short reply, keeps the take.
int ore_is_isolated_click(const float * samples, int n, int hop) {
    if (!samples || hop <= 0 || n / hop < 20) return 0;
    int first = -1;
    float peak = 0.0f;
    for (int i = 0; i < n; ++i) {
        const float a = fabsf(samples[i]);
        if (a <= 0.001f) continue;
        if (first < 0) first = i;
        if (i - first >= hop) return 0;
        if (a > peak) peak = a;
    }
    return peak >= 0.05f;
}

static double frame_energy(const float * samples, int n) {
    double sum = 0.0;
    for (int i = 0; i < n; ++i) sum += (double) samples[i] * samples[i];
    return sum;
}

// Group VAD-active frames into pause-bounded speech islands (>= 240 ms pause
// separates islands; runs < 160 ms are ignored). Each island keeps up to 240 ms
// of context on each side without crossing the midpoint of a neighboring pause.
int ore_extract_vad_islands(const float * probs, int n, float vad_threshold, int frame, int n_samples,
                            ore_speech_span * out, int max_out) {
    if (!probs || !out || max_out <= 0 || n <= 0 || frame <= 0) return 0;
    int raw_a[MAX_VAD_ISLANDS], raw_b[MAX_VAD_ISLANDS];
    int n_raw     = 0;
    int run_start = -1;
    for (int i = 0; i <= n; ++i) {
        const int speaking = i < n && probs[i] >= vad_threshold;
        if (speaking && run_start < 0) {
            run_start = i;
        } else if (!speaking && run_start >= 0) {
            if (n_raw > 0 && run_start - raw_b[n_raw - 1] < 3) {
                raw_b[n_raw - 1] = i;
            } else if (n_raw < MAX_VAD_ISLANDS) {
                raw_a[n_raw] = run_start;
                raw_b[n_raw] = i;
                ++n_raw;
            } else {
                raw_b[n_raw - 1] = i;
            }
            run_start = -1;
        }
    }
    int n_kept = 0;
    for (int i = 0; i < n_raw; ++i) {
        if (raw_b[i] - raw_a[i] >= 2) {
            raw_a[n_kept] = raw_a[i];
            raw_b[n_kept] = raw_b[i];
            ++n_kept;
        }
    }
    if (n_kept > max_out) n_kept = max_out;
    for (int i = 0; i < n_kept; ++i) {
        int lo = ORE_MAX(0, raw_a[i] - 3);
        int hi = ORE_MIN(n, raw_b[i] + 3);
        if (i > 0) {
            const int mid = (raw_b[i - 1] + raw_a[i]) / 2;
            if (lo < mid) lo = mid;
        }
        if (i + 1 < n_kept) {
            const int mid = (raw_b[i] + raw_a[i + 1]) / 2;
            if (hi > mid) hi = mid;
        }
        out[i].start          = lo * frame;
        out[i].end            = ORE_MIN(n_samples, hi * frame);
        if (out[i].start > out[i].end) out[i].start = out[i].end;
        out[i].active_samples = (raw_b[i] - raw_a[i]) * frame;
    }
    return n_kept;
}

static int owner_matches_frame(const float * f) {
    return f[3] >= 0.5f && ORE_MAX(f[0], f[1]) >= 0.20f;
}

// Ignore the 0.8 s nearest the bordering words. Similarity there can
// come from the words on either side of a bystander's speech.
int ore_owner_supports_gap(const struct ore_session * s, int begin, int end) {
    if (!s->has_owner) return 1;
    if (!s->owner_fddt || begin < 0 || end > s->owner_fddt_T + 1 || end - begin <= 20) return 0;
    int matches = 0;
    for (int i = begin + 10; i < end - 10; ++i) {
        matches += owner_matches_frame(s->owner_fddt + (size_t) i * 4);
    }
    return 4 * matches >= end - begin - 20;
}

// Returns 1 when Target-Speaker conditioning is inactive (Lock OFF or no FDDT)
// OR when at least one voiced 80 ms FDDT frame in `[start_sample, end_sample)`
// shows positive owner similarity (>= 0.20), preventing speaker-blind VAD
// recovery from resurrecting a bystander clip that TS-FastConformer suppressed.
static int owner_fddt_supports_span(const ore_session * s, double offset_ms, int start_sample, int end_sample) {
    if (!s || !s->has_owner || !s->owner_fddt || s->owner_fddt_T <= 0) return 1;
    const double rate         = (double) s->m->mel.sample_rate;
    const double enc_frame_ms = 1000.0 * 8.0 * (double) s->m->mel.hop_length / rate;
    if (enc_frame_ms <= 0.0 || rate <= 0.0) return 1;
    const double ms = 1000.0 / rate;
    int          f0 = (int) floor((offset_ms + (double) start_sample * ms) / enc_frame_ms);
    int          f1 = (int) ceil((offset_ms + (double) end_sample * ms) / enc_frame_ms);
    if (f0 < 0) f0 = 0;
    if (f1 > s->owner_fddt_T) f1 = s->owner_fddt_T;
    if (f0 >= s->owner_fddt_T) f0 = s->owner_fddt_T - 1;
    if (f1 <= f0) f1 = f0 + 1;
    for (int t = f0; t < f1; ++t) {
        const float * f = s->owner_fddt + (size_t) t * 4u;
        if (owner_matches_frame(f)) return 1;
    }
    return 0;
}

// A few high frames also occur in tones and clicks. A wholly blank take
// needs sustained, confident speech for a forced onset. For a missed span
// inside speech, use the normal model threshold and allow gaps between words.
static recovery_level recovery_speech(ore_session * s, const float * samples, int n_samples, double offset_ms,
                                      ore_speech_span * isolated, ore_speech_span * islands, int * out_n_islands) {
    if (out_n_islands) *out_n_islands = 0;
    if (!s->m->has_vad) return RECOVERY_FULL;  // Preserve older models without the detector.
    const float * probs = NULL;
    int           n     = 0;
    // This reuses encoder scratch. Subsequent rescans must use the cached
    // joint projection, which has its own storage on both CPU and Metal.
    if (!ore_speech_probs(s, samples, n_samples, &probs, &n)) return RECOVERY_ERROR;
    if (n <= 0) return RECOVERY_NONE;
    const float threshold = 0.95f;
    int         strong    = 0, speech = 0, active = 0, peak = 0;
    for (int i = 0; i < n; ++i) {
        active += probs[i] >= s->m->vad_threshold;
        speech += probs[i] >= threshold;
        strong += probs[i] >= 0.99f;
        if (probs[i] > probs[peak]) peak = i;
    }
    if (!isolated) {
        if (4 * active < n) return RECOVERY_NONE;
        return owner_fddt_supports_span(s, offset_ms, 0, n_samples) ? RECOVERY_FULL : RECOVERY_NONE;
    }
    const int hop   = s->m->mel.hop_length;
    const int frame = ore_model_vad_frame_samples(s->m);
    if (islands && out_n_islands) {
        int raw_n =
            ore_extract_vad_islands(probs, n, s->m->vad_threshold, frame, n_samples, islands, MAX_VAD_ISLANDS);
        if (s->has_owner && s->owner_fddt && s->owner_fddt_T > 0) {
            int kept = 0;
            for (int k = 0; k < raw_n; ++k) {
                if (owner_fddt_supports_span(s, offset_ms, islands[k].start, islands[k].end)) {
                    islands[kept++] = islands[k];
                }
            }
            raw_n = kept;
        }
        *out_n_islands = raw_n;
    }
    isolated->active_samples = ORE_MIN(n_samples, active * frame);
    // Half the take or two seconds of strong support, whichever is shorter.
    if (strong >= ORE_MIN(25, (n + 1) / 2)) {
        return owner_fddt_supports_span(s, offset_ms, 0, n_samples) ? RECOVERY_FULL : RECOVERY_NONE;
    }
    const int connected = speech >= ORE_MIN(25, (n + 2) / 3);
    if (probs[peak] < s->m->vad_threshold) return RECOVERY_NONE;

    // A short command can disappear inside a long pause. Keep the
    // natural boundaries, including quiet consonants and room tone, if
    // the outer silence is at least 50 dB below the peak 10 ms frame.
    double energy = 0.0, max_energy = 0.0;
    for (int i = 0; i < n_samples; i += hop) {
        const double e = frame_energy(samples + i, ORE_MIN(hop, n_samples - i));
        energy += e;
        if (e > max_energy) max_energy = e;
    }
    if (energy <= 0.0) return RECOVERY_NONE;
    int start = 0, end = n_samples;
    while (start + hop <= end && frame_energy(samples + start, hop) <= 1e-5 * max_energy) start += hop;
    while (end > start) {
        const int base = (end - 1) / hop * hop;
        if (frame_energy(samples + base, end - base) > 1e-5 * max_energy) break;
        end = base;
    }

    // Trim only when silence bounds both sides of a short region.
    if (start == 0 || end == n_samples || end - start > n_samples / 2) {
        start = 0;
        end   = n_samples;
    }

    // Room tone can leave a short command buried in a long interval.
    // Prefer a tighter region only if it holds 99% of the energy plus
    // 160 ms of context on each side in at most half the space.
    const double edge = energy * 0.005;
    double       sum  = 0.0;
    int          lo   = 0, hi = n_samples;
    while (lo < hi && (sum += (double) samples[lo] * samples[lo]) < edge) ++lo;
    sum = 0.0;
    while (hi > lo && (sum += (double) samples[hi - 1] * samples[hi - 1]) < edge) --hi;
    lo = ORE_MAX(0, lo - 2 * frame);
    hi = ORE_MIN(n_samples, hi + 2 * frame);
    if (hi - lo <= (end - start) / 2) {
        start = lo;
        end   = hi;
    }
    if (end - start <= n_samples / 2 && peak * frame >= start - frame && peak * frame < end) {
        isolated->start = start;
        isolated->end   = end;
    } else {
        // In noise, try the most confident run with 400 ms of context.
        // One high frame in dispersed energy can be a click. A second
        // peak outside the crop means this isn't isolated speech.
        if (probs[peak] < threshold || (speech < 2 && end - start > n_samples / 2)) return RECOVERY_NONE;
        int first = peak, last = peak + 1;
        while (first > 0 && probs[first - 1] >= threshold) --first;
        while (last < n && probs[last] >= threshold) ++last;
        first           = ORE_MAX(0, first - 5);
        last            = ORE_MIN(n, last + 5);
        isolated->start = first * frame;
        isolated->end   = ORE_MIN(n_samples, last * frame);
        for (int i = 0; i < n; ++i) {
            if ((i < first || i >= last) && probs[i] >= 0.99f) {
                isolated->start = 0;
                isolated->end   = n_samples;
                break;
            }
        }
    }
    if (!owner_fddt_supports_span(s, offset_ms, isolated->start, isolated->end)) return RECOVERY_NONE;
    if (connected) return RECOVERY_CHECK;
    if (isolated->end - isolated->start >= n_samples) return RECOVERY_NONE;
    return RECOVERY_ISOLATED;
}

int ore_isolated_tokens_ok(const struct ore_model * m, const ore_raw_token * raw, int n_raw) {
    if (!raw || n_raw <= 0) return 0;
    int    n_ns    = 0;
    double log_sum = 0.0;
    for (int i = 0; i < n_raw; ++i) {
        if (m && ore_piece_is_special(m, raw[i].id)) continue;
        const double p = raw[i].p;
        if (!(p > 0.0) || !(p <= 1.0001)) return 0;
        log_sum += log(p > 1.0 ? 1.0 : p);
        ++n_ns;
    }
    return n_ns > 0 && exp(log_sum / (double) n_ns) >= 0.8;
}

// How much more silence may weigh before the words of an isolated fragment
// fall silent. Asked at 2 nats, this path writes into 47 of 960 recordings of
// everyday sounds where it wrote into 152, and 2 of 978 right short replies go.
// The 4-bit file is less sure of what was said: there even 1 nat takes 4 of 686
// right replies, so its fragments are not asked.
static float isolated_doubt(const ore_model * m) {
    return m->n_layers > 0 && m->blocks[0].ff1_l1.type == ORE_T_Q4_K ? 0.0f : 2.0f;
}

// Decode once without rescans or onset bias. Keep the fragment only if its
// tokens have high confidence and hold under doubt. This is a conservative
// check on an isolated fragment, not a probability that it is speech.
static ore_status recover_isolated_window(ore_session * s, const float * samples, ore_speech_span span,
                                          double offset_ms, double end_ms, double keep_lo_ms, double keep_hi_ms,
                                          int dedup_boundary) {
    const int length = span.end - span.start;
    if (ore_mel_frames(&s->m->mel, length) < 3) return ORE_OK;
    const double ms           = 1000.0 / (double) s->m->mel.sample_rate;
    const double crop_off_ms  = offset_ms + (double) span.start * ms;
    const double enc_frame_ms = 1000.0 * 8.0 * (double) s->m->mel.hop_length / (double) s->m->mel.sample_rate;
    const int    saved_offset      = s->fddt_frame_offset;
    const int    saved_hint_offset = s->hints_seg_offset;
    const int    crop_off          = (crop_off_ms > 0.0 && enc_frame_ms > 0.0) ? (int) llround(crop_off_ms / enc_frame_ms) : 0;
    s->fddt_frame_offset = crop_off;
    s->hints_seg_offset  = crop_off;
    const float * enc    = NULL;
    int           T      = 0;
    const int     enc_ok = ore_encode(s, samples + span.start, length, &enc, &T);
    s->fddt_frame_offset = saved_offset;
    s->hints_seg_offset  = saved_hint_offset;
    if (!enc_ok) return failure(s);
    const double td = ore_now_ms();
    if (!ore_decode(s, enc, T, ORE_SCAN_NONE)) {
        if (s->abort_fn && s->abort_fn(s->abort_user)) return ORE_ERR_ABORTED;
        return ORE_ERR_MEMORY;
    }
    const float doubt = isolated_doubt(s->m);
    int         sure  = ore_isolated_tokens_ok(s->m, s->dec.raw, s->dec.n_raw);
    if (sure && doubt > 0.0f) sure = ore_words_hold(s, doubt);
    s->t_decode += ore_now_ms() - td;
    if (sure < 0) return s->abort_fn && s->abort_fn(s->abort_user) ? ORE_ERR_ABORTED : ORE_ERR_MEMORY;
    const int ok = !sure ||
                   result_append_window(s, crop_off_ms, clamp_end_ms(offset_ms + (double) span.end * ms, end_ms),
                                        keep_lo_ms, keep_hi_ms, dedup_boundary);
    // These frames are relative to the crop, not to the full input.
    s->dec.last_proj      = NULL;
    s->dec.last_T         = 0;
    s->dec.last_has_owner = 0;
    for (int ti = 0; ti < ORE_ENC_TAP_MAX; ++ti) {
        s->enc_tap_T[ti]   = 0;
        s->enc_tap_dim[ti] = 0;
    }
    return ok ? ORE_OK : ORE_ERR_MEMORY;
}

static ore_status recover_isolated(ore_session * s, const float * samples, ore_speech_span span, double offset_ms,
                                   double end_ms) {
    return recover_isolated_window(s, samples, span, offset_ms, end_ms, -1.0, -1.0, 0);
}

// A clipped recording can start and end inside an unrelated conversation.
// Check each boundary with the same 20 ms foreground test as the gaps.
enum { QUIET_HEAD = 1, QUIET_TAIL = 2, QUIET_BOTH = QUIET_HEAD | QUIET_TAIL };
static int quiet_edges(const float * samples, int n_samples, int sr) {
    const int F = sr / 50;
    if (F < 1 || n_samples < 2 * F) return 0;
    ore_clip_stats st;
    ore_clip_analyze(samples, n_samples, sr, NULL, &st);
    const float limit = ORE_MAX(2.0f * st.floor, 1e-4f);
    double head = 0.0, tail = 0.0;
    for (int i = 0; i < F; ++i) {
        const double a = samples[i], b = samples[n_samples - F + i];
        head += a * a;
        tail += b * b;
    }
    return (head <= limit * limit * F ? QUIET_HEAD : 0) | (tail <= limit * limit * F ? QUIET_TAIL : 0);
}

// A TDT decoder can emit several subwords without advancing time. Count
// word starts, not pieces. For a smaller burst the entire last frame must
// have zero duration and there must be speech on an earlier frame.
int ore_has_tail_burst(const struct ore_model * m, const ore_raw_token * raw, int n_raw, int frames) {
    int step = -1, words = 0, terminal = 1;
    for (int i = n_raw - 1; i >= 0 && raw[i].step >= frames - 6; --i) {
        if (raw[i].step != step) {
            step  = raw[i].step;
            words = 0;
        }
        if (raw[i].duration != 0 || step != raw[n_raw - 1].step) terminal = 0;
        if (raw[i].duration == 0 && ore_piece_starts_word(m, raw[i].id)) ++words;
        if (words >= 6) return 1;
        if (terminal && words >= 3 && i > 0 && raw[i - 1].step < step) return 1;
    }
    return 0;
}

// Decoding a crop reuses the whole piece's projection buffer, including
// on Metal. Keep a copy for a later full-length retry, the marks or a span score.
static int save_projection(ore_session * s, ore_buf * copy) {
    const size_t n = (size_t) s->dec.last_T * s->m->joint_hidden;
    if (!n || !s->dec.last_proj || !ore_buf_need(copy, n)) return 0;
    memcpy(copy->p, s->dec.last_proj, n * sizeof(float));
    return 1;
}

static void restore_projection(ore_session * s, ore_buf copy) {
    ore_free(s->dec.enc_proj.p);
    s->dec.enc_proj = copy;
    s->dec.ext_enc_proj = NULL;
    s->dec.last_proj = copy.p;
    s->dec.last_T = (int) (copy.cap / s->m->joint_hidden);
    s->dec.last_has_owner = copy.p ? s->has_owner : 0;
}

// Give the same audio a quiet right boundary once. Never change a speaker
// mask, trim the input, or substitute an empty result for spoken words.
int ore_retry_tail(ore_session * s, const float * samples, int n, int original_frames, int * accepted) {
    const struct ore_model * m = s->m;
    const int count = s->dec.n_raw;
    const int padded_n = n + m->mel.sample_rate / 2;
    float * padded = (float *) calloc((size_t) padded_n, sizeof(float));
    ore_raw_token * saved = (ore_raw_token *) malloc(sizeof(*saved) * (size_t) count);
    if (!padded || !saved) {
        free(padded);
        free(saved);
        return ORE_OK;
    }
    memcpy(padded, samples, (size_t) n * sizeof(float));
    memcpy(saved, s->dec.raw, (size_t) count * sizeof(*saved));
    ore_buf first_look = { 0 };
    const int kept = save_projection(s, &first_look);
    const float * enc = NULL;
    int frames = 0;
    const int encoded = ore_encode(s, padded, padded_n, &enc, &frames);
    free(padded);
    const double t0 = ore_now_ms();
    const int ok = encoded && ore_decode(s, enc, frames, ORE_SCAN_NONE);
    s->t_decode += ore_now_ms() - t0;
    if (!ok) {
        ore_free(first_look.p);
        free(saved);
        return failure(s);
    }
    // Keep earlier speech intact. At the boundary a number can switch
    // between spoken and written forms, so compare only the stable prefix.
    const int stable_end = (n - 2 * m->mel.sample_rate) / (8 * m->mel.hop_length);
    // A retry that lost the entire ending or began a word in the added
    // silence is not evidence for changing the transcript.
    int first, last, tokens;
    token_step_bounds(m, &s->dec, &first, &last, &tokens);
    int use = tokens > 0 && first < original_frames && last >= stable_end &&
              !ore_has_tail_burst(m, s->dec.raw, s->dec.n_raw, original_frames);
    for (int i = s->dec.n_raw - 1; use && i >= 0 && s->dec.raw[i].step >= original_frames; --i)
        if (ore_piece_starts_word(m, s->dec.raw[i].id)) use = 0;
    for (int i = 0; use && i < count && saved[i].step < stable_end; ++i)
        use = i < s->dec.n_raw && saved[i].id == s->dec.raw[i].id;
    if (!use) {
        memcpy(s->dec.raw, saved, (size_t) count * sizeof(*saved));
        s->dec.n_raw = count;
        s->dec.last_proj      = NULL;
        s->dec.last_T         = 0;
        s->dec.last_has_owner = 0;
        if (kept) {
            restore_projection(s, first_look);
            first_look.p = NULL;
        }
    }
    ore_free(first_look.p);
    free(saved);
    *accepted = use;
    return ORE_OK;
}

// A short burst or a few uncertain words cannot explain seconds of
// continuous speech. Count distinct word onsets, not subword pieces: six, or
// one a second in a stretch shorter than that, but three at least.
int ore_gap_candidate(const struct ore_model * m, const ore_raw_token * raw, int count, int frames) {
    const int least = ORE_MAX(3, ORE_MIN(6, frames / 12));  // 80 ms each
    if (!raw || count < least || raw[count - 1].step >= frames || !ore_piece_starts_word(m, raw[0].id) ||
        !ore_isolated_tokens_ok(m, raw, count)) return 0;
    int first = raw[0].step, last = -1, words = 0;
    for (int i = 0; i < count; ++i) {
        if (ore_piece_is_special(m, raw[i].id)) return 0;
        if (raw[i].step > last && ore_piece_starts_word(m, raw[i].id)) {
            ++words;
            last = raw[i].step;
        }
    }
    return words >= least && (last - first) * 2 >= frames;
}

// After a cut the model can sit silent through seconds of clear speech. Its
// first word is there, a nat or two behind silence, and once it is written the
// rest follows with hardly a doubt: 22 s of a talk gave nothing or 72 words,
// depending on a tenth of a second in where the cut fell. So the frames are
// read with a growing push toward a first word and a fresh memory each time.
static const float k_pushes[] = { 0.0f, 0.8f, 1.5f, 2.5f, 4.0f };

// How sure the model must be of a passage, and of the words beside it, on
// average. A hard push writes something into any noise, and where two voices lie
// over each other the model is unsure of both.
#define PASSAGE_SURE 0.9

static int passage_ok(const struct ore_model * m, const ore_raw_token * raw, int count, int frames) {
    if (!ore_gap_candidate(m, raw, count, frames)) return 0;
    double log_sum = 0.0;
    for (int i = 0; i < count; ++i) log_sum += log(raw[i].p);
    return exp(log_sum / count) >= PASSAGE_SURE;
}

// The words beside a passage: those of its piece, or for a blank piece the last
// fifty tokens before it. Where nothing is written yet there is nothing to doubt.
static int sure_beside(const ore_result * r, const ore_raw_token * raw, int count) {
    double log_sum = 0.0;
    int    n       = count;
    for (int i = 0; i < count; ++i) log_sum += log(raw[i].p);
    for (int i = r->n_tok - 1; !count && i >= 0 && n < 50; --i, ++n) log_sum += log(r->tok[i].p);
    return !n || exp(log_sum / n) >= PASSAGE_SURE;
}

// Words that took time. A hard push can also set off a burst of words on one
// step, and those say nothing about the sound.
static int timed_words(const struct ore_model * m, const ore_raw_token * raw, int count) {
    int words = 0, timed = 0;
    for (int i = 0; i < count; ++i) {
        if (ore_piece_starts_word(m, raw[i].id)) timed = 0;
        if (raw[i].duration > 0 && !timed) {
            timed = 1;
            ++words;
        }
    }
    return words;
}

// Reads frames [begin, end) of the cached projection with every push and leaves
// the best sure writing in the decoder, or none. The gentlest push wins, unless
// a harder one brings a passage more: three words. 0 on failure.
int ore_read_passage(ore_session * s, int begin, int end) {
    ore_dec *       d    = &s->dec;
    ore_raw_token * best = NULL;
    int             n_best = 0, most = 0, ok = 1;
    for (size_t k = 0; ok && k < sizeof(k_pushes) / sizeof(k_pushes[0]); ++k) {
        ok = ore_decode_gap(s, begin, end, k_pushes[k]);
        if (!ok || !passage_ok(s->m, d->raw, d->n_raw, end - begin)) continue;
        const int words = timed_words(s->m, d->raw, d->n_raw);
        if (n_best > 0 && words < most + 3) continue;
        ore_raw_token * room = (ore_raw_token *) realloc(best, sizeof(*best) * (size_t) d->n_raw);
        if (!room) {
            ok = 0;
            break;
        }
        best   = room;
        n_best = d->n_raw;
        most   = words;
        memcpy(best, d->raw, sizeof(*best) * (size_t) n_best);
    }
    // The decoder's own buffer held these words once, so there is room.
    if (n_best > 0) memcpy(d->raw, best, sizeof(*best) * (size_t) n_best);
    d->n_raw = n_best;
    free(best);
    return ok;
}

// Puts the first `added` tokens of the decoder between the words that were there
// before, `split` tokens of them in front. Without room for them they stay out.
static void put_in_gap(ore_session * s, const ore_raw_token * original, int count, int split, int added, int begin,
                       int end, int anew) {
    ore_dec * d = &s->dec;
    if (added && count + added > d->cap_raw) {
        ore_raw_token * larger = realloc(d->raw, (size_t) (count + added) * sizeof(*larger));
        if (larger) {
            d->raw = larger;
            d->cap_raw = count + added;
        } else {
            added = 0;
        }
    }
    if (added) {
        memmove(d->raw + split, d->raw, (size_t) added * sizeof(*original));
        for (int i = 0; i < added; ++i) {
            ore_raw_token * token = &d->raw[split + i];
            token->step += begin;
            if (token->duration > end - token->step) token->duration = end - token->step;
        }
    }
    memcpy(d->raw, original, (size_t) split * sizeof(*original));
    memcpy(d->raw + split + added, original + split, (size_t) (count - split) * sizeof(*original));
    d->n_raw = count + added;
    // Gaps are filled from the last to the first, so this range only grows.
    if (added && (anew || d->other_to > d->other_from)) {
        d->other_to   = (d->other_to > d->other_from ? d->other_to : split) + added;
        d->other_from = split;
    }
}

// Open dictation reads the frames that are there. With a push it reads them
// with every push, and if that gives nothing, the crop on its own. With Voice
// Lock a competing speaker can suppress a whole passage in the encoder itself,
// so there the crop is encoded again at once, with the original profile on the
// original timeline.
int ore_refill_gap(ore_session * s, int split, int begin, int end, const float * crop, int length, int offset,
                   int push) {
    ore_dec * d = &s->dec;
    const int count = d->n_raw;
    if (!count || split < 0 || split > count || begin < 0 || begin >= end || end > d->last_T) return 1;
    ore_raw_token * original = malloc((size_t) count * sizeof(*original));
    if (!original) return 1;
    memcpy(original, d->raw, (size_t) count * sizeof(*original));
    int ok = 1, anew = 0;
    if (!s->has_owner) {
        const double t0 = ore_now_ms();
        ok = push ? ore_read_passage(s, begin, end) : ore_decode_gap(s, begin, end, 0.0f);
        s->t_decode += ore_now_ms() - t0;
    }
    if (ok && crop && (s->has_owner || (push && !d->n_raw))) {
        ore_buf copy = { 0 };
        if (!save_projection(s, &copy)) {
            memcpy(d->raw, original, (size_t) count * sizeof(*original));
            d->n_raw = count;
            free(original);
            return 1;
        }
        const float * enc = NULL;
        int frames = 0;
        const int saved_hint_seg = s->hints_seg_offset;
        s->fddt_frame_offset = offset + begin;
        s->hints_seg_offset  = offset + begin;
        ok = ore_encode(s, crop, length, &enc, &frames);
        s->fddt_frame_offset = 0;
        s->hints_seg_offset  = saved_hint_seg;
        const double t0 = ore_now_ms();
        ok = ok && ore_decode(s, enc, frames, ORE_SCAN_FRAGMENT);
        if (ok && !s->has_owner) ok = ore_read_passage(s, 0, frames);
        s->t_decode += ore_now_ms() - t0;
        restore_projection(s, copy);
        anew = 1;
    }

    // Only insert complete new words. Never rewrite the neighbours.
    const int added = ok && ore_gap_candidate(s->m, d->raw, d->n_raw, end - begin) ? d->n_raw : 0;
    put_in_gap(s, original, count, split, added, begin, end, anew);
    free(original);
    return ok;
}

// The voice-lock rescue below keeps one plain guess whatever the session's
// search width, so Windows, Linux and the server (four guesses) get it too.
// Returns the width to put back.
static int narrow_search(ore_session * s) {
    const int width = s->beam_width;
    s->beam_width = 1;
    return width;
}

// With four guesses, a gap the search left empty is often a pause where other
// people talked. Looking again there wrote 43 of their words into 4 of the 320
// crowded-rooms DEV café pauses without the voice lock, and with the lock still
// 18 words into 2 Russian pauses of 1,600 clips while finding nothing it had
// lost. So four guesses leave the gap as found.
int ore_gap_retry_allowed(const ore_session * s) {
    return !s->bpe_lm && s->beam_width <= 1;
}

// A partially successful decode can hide a whole sentence. Check just
// the longest gap, once per piece. Never reopen an intentionally blank take.
static ore_status retry_gap(ore_session * s, const float * samples, int n_samples, int frames, double offset_ms) {
    const ore_dec * d = &s->dec;
    const ore_model * m = s->m;
    const int hop = ore_model_vad_frame_samples(m);
    if (!hop || !d->n_raw || !ore_gap_retry_allowed(s)) return ORE_OK;
    int split = 0, begin = 0, end = 0;
    for (int i = 0; i <= d->n_raw; ++i) {
        if (i < d->n_raw && !ore_piece_starts_word(m, d->raw[i].id)) continue;
        const int lo = i ? d->raw[i - 1].step + ORE_MAX(1, d->raw[i - 1].duration) : 0;
        const int hi = i < d->n_raw ? d->raw[i].step : frames;
        if (hi - lo > end - begin) {
            split = i;
            begin = lo;
            end = hi;
        }
    }
    const int start = begin * hop;
    const int length = ORE_MIN(n_samples, end * hop) - start;
    if (length < 6 * m->mel.sample_rate) return ORE_OK;
    const int offset = (int) llround(offset_ms * m->mel.sample_rate / (1000.0 * hop));
    if (!ore_owner_supports_gap(s, offset + begin, offset + end)) return ORE_OK;
    const recovery_level speech = recovery_speech(s, samples + start, length,
                                                  offset_ms + 1000.0 * start / m->mel.sample_rate, NULL, NULL, NULL);
    if (speech == RECOVERY_ERROR) return failure(s);
    if (speech == RECOVERY_NONE) return ORE_OK;
    return ore_refill_gap(s, split, begin, end, samples + start, length, offset, 0) ? ORE_OK : failure(s);
}

// ---- the owner's gaps ---------------------------------------------------------------
//
// After a change of language the model can sit silent through what follows, in one
// take of seven even without the voice lock. Read on its own, the same stretch is
// written like any other sentence. With the voice lock it is known which parts of a
// take are the owner's (`ore_speaker_build_fddt_multi`), so there, and only there, a
// stretch of 0.8 s of voice without a word is read once more on its own.

#define OWNER_GAP_VOICE 40    // loud moments of 20 ms: 0.8 s
#define OWNER_GAP_ALIKE 0.45f // the middle likeness of its steps
#define OWNER_GAP_FLOOR 0.75f // what every voiced step counts as once the stretch is the owner's

static int owner_part_step(const float * row) { return row[3] >= ORE_SPEAKER_OWNER_PART; }

// A step that belongs to somebody, and not to the owner.
static int foreign_step(const float * row) {
    return row[3] >= 0.5f && !owner_part_step(row);
}

// Whether the stretch sounds like the owner in the middle of its voiced steps.
static int stretch_is_owners(const ore_session * s, int from, int to) {
    int alike = 0, voiced = 0;
    for (int t = ORE_MAX(from, 0); t < ORE_MIN(to, s->owner_fddt_T); ++t) {
        const float * row = s->owner_fddt + (size_t) t * 4u;
        if (!owner_part_step(row)) continue;
        ++voiced;
        alike += row[1] >= OWNER_GAP_ALIKE;
    }
    return voiced > 0 && 2 * alike >= voiced;
}

// The pause nearest to `at` in [lo, hi], or `at` itself.
static int nearest_pause(const int * pause, int n_pause, int frames, int at, int lo, int hi) {
    int best = -1;
    for (int i = -1; i <= n_pause; ++i) {
        const int p = i < 0 ? 0 : (i < n_pause ? pause[i] : frames);
        if (p < lo || p > hi) continue;
        if (best < 0 || abs(p - at) < abs(best - at)) best = p;
    }
    return best < 0 ? at : best;
}

// Steps [begin, end) of the piece read alone and put behind `split` tokens.
static int read_owner_stretch(ore_session * s, const float * samples, int n_samples, int split, int begin, int end,
                              int offset, int hop) {
    ore_dec * d     = &s->dec;
    const int count = d->n_raw;
    // A tenth of a second on both sides, in whole steps to stay on the rows.
    begin = ORE_MAX(0, begin - 1);
    const int       start    = begin * hop;
    const int       length   = ORE_MIN(n_samples, end * hop + hop) - start;
    ore_raw_token * original = (ore_raw_token *) malloc(((size_t) count + 1u) * sizeof(*original));
    ore_buf         copy     = { 0 };
    if (!original || length <= 0 || !save_projection(s, &copy)) {
        free(original);
        return 1;
    }
    memcpy(original, d->raw, (size_t) count * sizeof(*original));
    const float * enc            = NULL;
    int           frames         = 0;
    const int     saved_hint_seg = s->hints_seg_offset;
    s->fddt_frame_offset         = offset + begin;
    s->hints_seg_offset          = offset + begin;
    s->owner_floor               = OWNER_GAP_FLOOR;
    int ok = ore_encode(s, samples + start, length, &enc, &frames);
    s->owner_floor       = 0.0f;
    s->fddt_frame_offset = 0;
    s->hints_seg_offset  = saved_hint_seg;
    const double t0      = ore_now_ms();
    const int    width   = narrow_search(s);
    ok                   = ok && ore_decode(s, enc, frames, ORE_SCAN_FRAGMENT);
    s->beam_width        = width;
    s->t_decode += ore_now_ms() - t0;
    restore_projection(s, copy);
    int added = ok ? d->n_raw : 0, skip = 0;
    // Words of its own, never the end of the word before.
    while (skip < added && !ore_piece_starts_word(s->m, d->raw[skip].id)) ++skip;
    memmove(d->raw, d->raw + skip, (size_t) (added - skip) * sizeof(*original));
    put_in_gap(s, original, count, split, added - skip, begin, end + 1, 1);
    free(original);
    return ok;
}

int ore_read_owner_gaps(ore_session * s, const float * samples, int n_samples, int frames, double offset_ms) {
    const ore_dec *   d   = &s->dec;
    const ore_model * m   = s->m;
    const int         hop = 8 * m->mel.hop_length, sr = m->mel.sample_rate;
    if (!s->has_owner || !s->owner_fddt || s->bpe_lm || sr != 16000) return ORE_OK;
    const int     offset = (int) llround(offset_ms * sr / (1000.0 * hop));
    const float * row    = s->owner_fddt + (size_t) ORE_MIN(offset, s->owner_fddt_T) * 4u;
    const int     rows   = ORE_MIN(frames, s->owner_fddt_T - offset);
    int           owners = 0;
    for (int t = 0; t < rows; ++t) owners += owner_part_step(row + (size_t) t * 4u);
    if (!owners) return ORE_OK;
    const int n_loud = n_samples / 320;
    uint8_t * loud   = (uint8_t *) malloc((size_t) n_loud + 1u);
    int *     pause  = (int *) malloc(((size_t) frames + 1u) * sizeof(int));
    const int n_pause = loud && pause ? ore_pauses(samples, n_samples, pause, frames, loud) : -1;
    ore_status status = n_pause < 0 ? ORE_ERR_MEMORY : ORE_OK;
    // From the last to the first: filling one moves only the words behind it.
    for (int i = d->n_raw; status == ORE_OK && i >= 0; --i) {
        if (i < d->n_raw && !ore_piece_starts_word(m, d->raw[i].id)) continue;
        const int lo = i ? d->raw[i - 1].step + ORE_MAX(1, d->raw[i - 1].duration) : 0;
        const int hi = ORE_MIN(i < d->n_raw ? d->raw[i].step : frames, rows);
        // Every run of the owner's steps in it, from the last to the first too.
        for (int to = hi; status == ORE_OK && to > lo;) {
            while (to > lo && !owner_part_step(row + (size_t) (to - 1) * 4u)) --to;
            if (to <= lo) break;
            int from = to;
            while (from > lo && !foreign_step(row + (size_t) (from - 1) * 4u)) --from;
            const int next = from;
            int       stop = to;
            while (stop < hi && !foreign_step(row + (size_t) stop * 4u)) ++stop;
            // A word's own borders are rough, the pause beside it is exact.
            const int a = from == lo && i ? nearest_pause(pause, n_pause, frames, from, from - 3, from + 7) : from;
            const int b = stop == hi && i < d->n_raw ? nearest_pause(pause, n_pause, frames, stop, stop - 7, stop + 3) : stop;
            int       voice = 0;
            for (int k = ORE_MAX(0, a * 4); k < ORE_MIN(n_loud, b * 4); ++k) voice += loud[k];
            if (voice >= OWNER_GAP_VOICE && stretch_is_owners(s, offset + a, offset + b) &&
                !read_owner_stretch(s, samples, n_samples, i, a, b, offset, hop)) status = failure(s);
            to = next;
        }
    }
    free(loud);
    free(pause);
    return status;
}

// The mean power of the louder half of the sound in steps of 20 ms, and the
// power below which its quietest tenth lies. 0 when there is too little sound.
static double louder_half(const float * samples, int n_samples, int sample_rate, double * still) {
    const int size = sample_rate / 50, n = size > 0 ? n_samples / size : 0;
    float *   power = n >= 10 ? (float *) malloc(sizeof(*power) * (size_t) n) : NULL;
    if (!power) return 0.0;
    for (int i = 0; i < n; ++i) {
        const float * x   = samples + (size_t) i * size;
        double        sum = 0.0;
        for (int k = 0; k < size; ++k) sum += (double) x[k] * x[k];
        power[i] = (float) (sum / size);
    }
    qsort(power, (size_t) n, sizeof(*power), cmp_float_asc);
    double loud = 0.0;
    for (int i = n / 2; i < n; ++i) loud += power[i];
    *still = power[n / 10];
    free(power);
    return loud / (n - n / 2);
}

// Whether one clear voice speaks in samples [begin, end) of a piece. Between
// its syllables it is nearly still, while a crowd fills every such moment: in
// lost speech the louder half lies 17 to 35 dB over the quietest tenth, in
// crowds 6 to 14. A voice 12 dB under the piece is somebody further away.
int ore_clear_voice(const float * piece, int n_samples, int begin, int end, int sample_rate) {
    double       still = 0.0, unused = 0.0;
    const double loud = louder_half(piece + begin, end - begin, sample_rate, &still);
    return loud > 1e-10 && loud >= 31.6 * still && 16.0 * loud >= louder_half(piece, n_samples, sample_rate, &unused);
}

// Where the model misses a passage: at the start or the end of a piece, because
// it starts there with an empty memory. A voice without words between the words
// of a piece is somebody in the speaker's pause. A recording under ten seconds
// has next to nothing to win and strangers to lose.
int ore_passage_edge(int split, int n_tokens, double offset_ms, int n_samples, int sample_rate) {
    return (split == 0 || split == n_tokens) && (offset_ms > 0.0 || n_samples >= 10 * sample_rate);
}

// One clear voice without a word at the start or the end of a piece: read two
// seconds or more of it again, with a push. In a crowd the silence is right, and
// with the voice lock such a voice is often a stranger.
static ore_status retry_clear_gaps(ore_session * s, const float * samples, int n_samples, int frames,
                                   double offset_ms) {
    const ore_dec *   d   = &s->dec;
    const ore_model * m   = s->m;
    const int         hop = ore_model_vad_frame_samples(m), sr = m->mel.sample_rate;
    if (!hop || !d->n_raw || s->has_owner || !ore_gap_retry_allowed(s)) return ORE_OK;
    if (!sure_beside((const ore_result *) s->res, d->raw, d->n_raw)) return ORE_OK;
    const int offset = (int) llround(offset_ms * sr / (1000.0 * hop));
    // From the last to the first: filling one moves only the words behind it.
    for (int i = d->n_raw; i >= 0; --i) {
        if (!ore_passage_edge(i, d->n_raw, offset_ms, n_samples, sr)) continue;
        if (i < d->n_raw && !ore_piece_starts_word(m, d->raw[i].id)) continue;
        const int begin  = i ? d->raw[i - 1].step + ORE_MAX(1, d->raw[i - 1].duration) : 0;
        const int end    = i < d->n_raw ? d->raw[i].step : frames;
        const int start  = begin * hop;
        const int length = ORE_MIN(n_samples, end * hop) - start;
        if (length < 2 * sr || !ore_clear_voice(samples, n_samples, start, start + length, sr)) continue;
        const float * probs = NULL;
        int           n = 0, speech = 0;
        if (!ore_speech_probs(s, samples + start, length, &probs, &n)) return failure(s);
        for (int k = 0; k < n; ++k) speech += probs[k] >= m->vad_threshold;
        if (2 * speech < n) continue;
        if (!ore_refill_gap(s, i, begin, end, samples + start, length, offset, 1)) return failure(s);
    }
    return ORE_OK;
}

// Plain first pass, leading foreground recovery when the first pass started
// late, and unbiased multi-island / isolated / continuous-music recovery on
// blank takes.
static ore_status run_piece_window(ore_session * s, const float * samples, int n_samples, double offset_ms,
                                   double end_ms, double keep_lo_ms, double keep_hi_ms, int dedup_boundary, int depth) {
    const struct ore_model * m    = s->m;
    ore_result *             r    = (ore_result *) s->res;
    const int                sr   = m->mel.sample_rate;
    const double             rate = (double) sr;
    s->dec.n_raw                  = 0;
    s->dec.other_from = s->dec.other_to = 0;
    s->went_before = s->cut_before || r->text_len > 0;
    s->goes_on     = s->cut_after || s->more_pieces;
    // Fewer than three mel frames cannot be normalized, and hold no word.
    if (ore_mel_frames(&m->mel, n_samples) < 3) return ORE_OK;
    if (ore_is_pure_tone(samples, n_samples, m->mel.hop_length)) return ORE_OK;
    if (depth == 0 && ore_is_isolated_click(samples, n_samples, m->mel.hop_length)) return ORE_OK;
    if (s->abort_fn && s->abort_fn(s->abort_user)) return ORE_ERR_ABORTED;

    const float * enc = NULL;
    int           T   = 0;
    const double  enc_frame_ms = 1000.0 * 8.0 * (double) m->mel.hop_length / rate;
    const int frame_offset = offset_ms > 0.0 && enc_frame_ms > 0.0 ? (int) llround(offset_ms / enc_frame_ms) : 0;
    const int saved_hint_seg = s->hints_seg_offset;
    s->fddt_frame_offset = frame_offset;
    s->hints_seg_offset  = frame_offset;
    const int enc_ok = ore_encode(s, samples, n_samples, &enc, &T);
    s->fddt_frame_offset = 0;
    s->hints_seg_offset  = saved_hint_seg;
    if (!enc_ok) return failure(s);
    return decode_piece_window(s, samples, n_samples, enc, T, frame_offset, offset_ms, end_ms, keep_lo_ms, keep_hi_ms,
                               dedup_boundary, depth);
}

static ore_status decode_piece_window(ore_session * s, const float * samples, int n_samples, const float * enc, int T,
                                      int frame_offset, double offset_ms, double end_ms, double keep_lo_ms,
                                      double keep_hi_ms, int dedup_boundary, int depth) {
    const struct ore_model * m    = s->m;
    ore_result *             r    = (ore_result *) s->res;
    const int                sr   = m->mel.sample_rate;
    const double             rate = (double) sr;
    if (m->side_head_mask != 0 && enc != NULL && T > 0) {
        ore_heads_eval_encoder(s, enc, T, offset_ms);
    }
    const double t0 = ore_now_ms();
    // Plain unbiased decode; split fragments allow unbiased 1-frame rescan.
    if (!ore_decode(s, enc, T, depth > 0 ? ORE_SCAN_FRAGMENT : ORE_SCAN_NONE)) {
        if (s->abort_fn && s->abort_fn(s->abort_user)) return ORE_ERR_ABORTED;
        return ORE_ERR_MEMORY;
    }
    s->t_decode += ore_now_ms() - t0;

    recovery_level  support   = RECOVERY_FULL;
    int             has_words = count_non_special(m, &s->dec);
    if (has_words && depth == 0 && m->has_vad && stays_quiet(samples, n_samples)) {
        const float * probs = NULL;
        int           n     = 0;
        if (!ore_speech_probs(s, samples, n_samples, &probs, &n)) return failure(s);
        if (ore_is_quiet_room(samples, n_samples, probs, n)) {
            s->dec.n_raw = 0;
            return ORE_OK;
        }
    }
    const int blank = !has_words;
    if (blank && depth == 0 && s->has_owner) {
        const ore_status status = (ore_status) ore_read_owner_gaps(s, samples, n_samples, T, offset_ms);
        if (status != ORE_OK) return status;
        has_words = count_non_special(m, &s->dec);
    }
    ore_speech_span isolated  = { 0 };
    ore_speech_span islands[MAX_VAD_ISLANDS] = { { 0 } };
    int             n_islands = 0;
    if (!has_words) {
        support = recovery_speech(s, samples, n_samples, offset_ms, depth == 0 ? &isolated : NULL,
                                  depth == 0 ? islands : NULL, depth == 0 ? &n_islands : NULL);
        if (support == RECOVERY_ERROR) return failure(s);
        if (support == RECOVERY_NONE) return ORE_OK;
        if (support == RECOVERY_ISOLATED) {
            return recover_isolated_window(s, samples, isolated, offset_ms, end_ms, keep_lo_ms, keep_hi_ms,
                                           dedup_boundary);
        }
    }

    const int edges = quiet_edges(samples, n_samples, sr);

    if (has_words) {
        const double frame_ms = 1000.0 * 8.0 * (double) m->mel.hop_length / rate;

        // Recover dropped leading foreground words (e.g. "Could you" skipped
        // before "please open...") when the first pass started late (>= 240 ms)
        // despite foreground speech at the speaker's level before `first_step`.
        if (depth == 0 && sr >= 50) {
            int first_step = -1, last_end_step = -1, n_ns = 0;
            token_step_bounds(m, &s->dec, &first_step, &last_end_step, &n_ns);
            const double t_start = frame_ms * (double) first_step;
            if (first_step >= 3 && t_start < 2160.0) {
                const int F  = sr / 50;
                const int nf = n_samples / F;
                float *   env = nf >= 10 ? (float *) malloc(sizeof(float) * (size_t) nf) : NULL;
                if (env) {
                    ore_clip_stats full_st;
                    ore_clip_analyze(samples, n_samples, sr, env, &full_st);
                    if (full_st.dr_db >= 22.0f && full_st.peak >= 0.002f) {
                        float vth = 2.0f * full_st.floor;
                        if (vth < 1e-4f) vth = 1e-4f;
                        const int f_lo = ORE_MAX(0, ORE_MIN(nf, (int) (t_start / 20.0)));
                        const int f_hi = ORE_MAX(f_lo, ORE_MIN(nf, (int) (frame_ms * (double) last_end_step / 20.0)));
                        double    rec_sq = 0.0;
                        int       rec_nv = 0;
                        for (int f = f_lo; f < f_hi; ++f) {
                            if (env[f] > vth) {
                                rec_sq += (double) env[f] * (double) env[f];
                                ++rec_nv;
                            }
                        }
                        const float rec_rms = rec_nv > 0 ? sqrtf((float) (rec_sq / (double) rec_nv)) : full_st.voiced_rms;
                        if (ore_has_leading_foreground_speech(env, nf, f_lo, full_st.floor, rec_rms)) {
                            const int       orig_n = s->dec.n_raw;
                            ore_raw_token * orig   = (ore_raw_token *) malloc(sizeof(ore_raw_token) * (size_t) orig_n);
                            if (orig) {
                                memcpy(orig, s->dec.raw, sizeof(ore_raw_token) * (size_t) orig_n);
                                const float lead_biases[2] = { 1.0f, 1.5f };
                                int         accepted       = 0;
                                for (int bi = 0; bi < 2; ++bi) {
                                    const double td0 = ore_now_ms();
                                    if (!ore_decode_onset_rescue(s, NULL, T, lead_biases[bi], 1)) {
                                        free(orig);
                                        free(env);
                                        if (s->abort_fn && s->abort_fn(s->abort_user)) return ORE_ERR_ABORTED;
                                        return ORE_ERR_MEMORY;
                                    }
                                    s->t_decode += ore_now_ms() - td0;
                                    int nf_step = -1, nl_end = -1, n_new = 0;
                                    token_step_bounds(m, &s->dec, &nf_step, &nl_end, &n_new);
                                    if (nf_step >= 0 && nf_step <= first_step - 2 && n_new > n_ns &&
                                        nl_end >= last_end_step - 3) {
                                        const recovery_level sp =
                                            recovery_speech(s, samples, f_lo * F, offset_ms, NULL, NULL, NULL);
                                        if (sp == RECOVERY_ERROR) {
                                            free(orig);
                                            free(env);
                                            return failure(s);
                                        }
                                        accepted = sp != RECOVERY_NONE;
                                        break;
                                    }
                                }
                                if (!accepted) {
                                    memcpy(s->dec.raw, orig, sizeof(ore_raw_token) * (size_t) orig_n);
                                    s->dec.n_raw = orig_n;
                                }
                                free(orig);
                            }
                        }
                    }
                    free(env);
                }
            }
        }

        if (depth == 0) {
            ore_status status = retry_gap(s, samples, n_samples, T, offset_ms);
            if (status == ORE_OK) status = retry_clear_gaps(s, samples, n_samples, T, offset_ms);
            if (status == ORE_OK && !blank) status = (ore_status) ore_read_owner_gaps(s, samples, n_samples, T, offset_ms);
            if (status != ORE_OK) return status;
        }
        if (depth == 0 && !s->has_owner && s->beam_width <= 1 && n_samples <= 30 * sr &&
            ore_has_tail_burst(m, s->dec.raw, s->dec.n_raw, T)) {
            int accepted = 0;
            const ore_status status = (ore_status) ore_retry_tail(s, samples, n_samples, T, &accepted);
            if (status != ORE_OK) return status;
            if (accepted) end_ms = clamp_end_ms(offset_ms + 1000.0 * n_samples / rate, end_ms);
        }
        if (!result_append_window(s, offset_ms, end_ms, keep_lo_ms, keep_hi_ms, dedup_boundary)) return ORE_ERR_MEMORY;
        return ORE_OK;
    }

    // A blank piece can split into several voiced spans. The fragment
    // decoder already rescanned without bias. For a sustained enrolled
    // speaker, try the same onset bias as the full-piece rescue once,
    // before a successful neighbouring span hides this omission.
    if (depth > 0 && s->has_owner && n_samples >= 6 * sr && !s->bpe_lm &&
        ore_owner_supports_gap(s, frame_offset, frame_offset + T)) {
        const double td0 = ore_now_ms();
        const int width = narrow_search(s);
        const int ok = ore_decode_onset_rescue(s, NULL, T, 0.8f, 1);
        s->beam_width = width;
        if (!ok) return failure(s);
        s->t_decode += ore_now_ms() - td0;
        if (ore_gap_candidate(m, s->dec.raw, s->dec.n_raw, T) &&
            !result_append_window(s, offset_ms, end_ms, keep_lo_ms, keep_hi_ms, dedup_boundary)) return ORE_ERR_MEMORY;
        return ORE_OK;
    }

    const result_mark before = result_save(r);
    const ore_status  status =
        ore_recover_blank(s, samples, n_samples, offset_ms, end_ms, depth, edges, islands, n_islands);
    // A weak detector response can be a distant sentence or isolated sounds.
    // Require at least one word per second of detected speech for a split;
    // otherwise try the unbiased isolated crop instead.
    if (status == ORE_OK && depth == 0 && support == RECOVERY_CHECK &&
        (r->n_word - before.n_word) * rate < isolated.active_samples) {
        result_restore(r, before);
        if (isolated.end - isolated.start < n_samples) {
            return recover_isolated_window(s, samples, isolated, offset_ms, end_ms, keep_lo_ms, keep_hi_ms,
                                           dedup_boundary);
        }
    }
    // Continuous loud music / dense café bed (dr_db < 18 or no quiet edges) skips
    // multi-island splitting. When strong VAD speech is present (already owner-
    // verified when Lock is ON), retry single-step decoding on cached encoder
    // projections and keep only high-confidence tokens (geom mean >= 0.8).
    if (status == ORE_OK && depth == 0 && r->n_word == before.n_word && support != RECOVERY_NONE &&
        isolated.active_samples >= (int) (0.4 * rate)) {
        // A single similar frame in each of two voices can pass the speech
        // detector even when the enrolled speaker is absent. After a failed
        // split, require sustained owner evidence before reopening the take.
        if (n_islands >= 2 && !ore_owner_supports_gap(s, frame_offset, frame_offset + T)) return ORE_OK;
        // A whole passage first, then a few words. The first look also brings
        // the frames back when a split came to nothing.
        const float  music_biases[2] = { 0.0f, 0.8f };
        const double td0             = ore_now_ms();
        int          ok              = ore_decode_onset_rescue(s, NULL, T, music_biases[0], 1);
        int          found           = 0;
        if (ok && !s->has_owner && ore_passage_edge(0, 0, offset_ms, n_samples, sr) && sure_beside(r, NULL, 0) &&
            ore_clear_voice(samples, n_samples, 0, n_samples, sr)) {
            ok    = ore_read_passage(s, 0, T);
            found = ok && s->dec.n_raw > 0;
        }
        for (int bi = 0; ok && !found && bi < 2; ++bi) {
            ok    = ore_decode_onset_rescue(s, NULL, T, music_biases[bi], 1);
            found = ok && ore_isolated_tokens_ok(m, s->dec.raw, s->dec.n_raw);
        }
        s->t_decode += ore_now_ms() - td0;
        if (!ok) return s->abort_fn && s->abort_fn(s->abort_user) ? ORE_ERR_ABORTED : ORE_ERR_MEMORY;
        if (found && !result_append_window(s, offset_ms, end_ms, keep_lo_ms, keep_hi_ms, dedup_boundary)) {
            return ORE_ERR_MEMORY;
        }
    }
    return status;
}

static ore_status run_piece_inner(ore_session * s, const float * samples, int n_samples, double offset_ms,
                                  double end_ms, int depth) {
    return run_piece_window(s, samples, n_samples, offset_ms, end_ms, -1.0, -1.0, 0, depth);
}

static int same_word(const ore_result * r, int a, int b) {
    return !strcmp(r->arena + r->word[a].text, r->arena + r->word[b].text);
}

int ore_should_split_blank_take(int depth, int n_samples, int sr, int edges, int n_islands,
                                const ore_clip_stats * st) {
    if (depth != 0 || sr < 50 || n_samples < 3 * sr || n_islands < 2 || edges == 0) return 0;
    if (!st || st->peak < 1e-4f || st->n_voiced < 3 || st->dr_db < 18.0f) return 0;
    return 1;
}

int ore_recover_blank(struct ore_session * s, const float * samples, int n_samples, double offset_ms,
                      double end_ms, int depth, int edges, const ore_speech_span * islands, int n_islands) {
    const struct ore_model * m    = s->m;
    ore_result *             r    = (ore_result *) s->res;
    const int                sr   = m->mel.sample_rate;
    const double             rate = (double) sr;

    // Multi-island VAD pause split for genuine multi-block repeated takes
    // (>= 3 s, >= 2 speech islands each >= 0.8 s) that blanked on the whole-take
    // pass. Require >= 2 islands to emit words so a single spurious non-speech
    // burst (e.g. a dog bark) is reverted. When a recording starts mid-speech
    // without a quiet head or 20 dB foreground rise, also require the first two
    // populated islands to share an opening word so continuous babble is rejected.
    if (depth != 0 || n_samples < 3 * sr || n_islands < 2 || edges == 0 || sr < 50) return ORE_OK;
    const int F   = sr / 50;
    const int nf  = n_samples / F;
    float *   env = (float *) malloc(sizeof(float) * (size_t) nf);
    if (!env) return ORE_ERR_MEMORY;
    ore_clip_stats st;
    ore_clip_analyze(samples, n_samples, sr, env, &st);
    int require_repeat = 0;
    if (!(edges & QUIET_HEAD) && nf >= 4) {
        const float onset = ORE_MAX(ORE_MAX(env[0], env[1]), ORE_MAX(env[2], env[3]));
        require_repeat    = st.active < 10.0f * onset;
    }
    free(env);
    if (!ore_should_split_blank_take(depth, n_samples, sr, edges, n_islands, &st)) return ORE_OK;

    ore_buf copy = { 0 };
    if (!save_projection(s, &copy)) return ORE_OK;
    const result_mark before            = result_save(r);
    ore_status        status            = ORE_OK;
    int               populated_islands = 0;
    int               first_start       = -1;
    int               second_start      = -1;
    for (int ki = 0; ki < n_islands && status == ORE_OK; ++ki) {
        const int len_k = islands[ki].end - islands[ki].start;
        if (len_k < (int) (0.8 * rate)) continue;
        const int    prev_w = r->n_word;
        const double off_k  = offset_ms + 1000.0 * (double) islands[ki].start / rate;
        const double end_k  = clamp_end_ms(offset_ms + 1000.0 * (double) islands[ki].end / rate, end_ms);
        status              = run_piece_inner(s, samples + islands[ki].start, len_k, off_k, end_k, 1);
        if (status == ORE_OK && r->n_word > prev_w) {
            if (populated_islands == 0) first_start = prev_w;
            else if (populated_islands == 1) second_start = prev_w;
            ++populated_islands;
        }
    }
    // The caller can still reject even a populated split on speech density.
    // Always restore the full projection for any subsequent onset scan.
    restore_projection(s, copy);
    if (status != ORE_OK || populated_islands < 2 ||
        (require_repeat && !same_word(r, first_start, second_start))) {
        result_restore(r, before);
    } else {
        // Span scoring is unavailable when the result came from multiple crops.
        s->dec.last_proj      = NULL;
        s->dec.last_T         = 0;
        s->dec.last_has_owner = 0;
    }
    return status;
}

int ore_recover_isolated(ore_session * s, const float * samples, ore_speech_span span, double offset_ms,
                         double end_ms) {
    return (int) recover_isolated(s, samples, span, offset_ms, end_ms);
}

int ore_recovery_speech(ore_session * s, const float * samples, int n_samples, ore_speech_span * isolated,
                        ore_speech_span * islands, int * out_n_islands) {
    const recovery_level lv = recovery_speech(s, samples, n_samples, 0.0, isolated, islands, out_n_islands);
    if (lv == RECOVERY_NONE) return 0;
    if (lv == RECOVERY_ISOLATED) return 1;
    if (lv == RECOVERY_CHECK) return 2;
    if (lv == RECOVERY_FULL) return 3;
    return -1;
}

static ore_status run_piece(ore_session * s, const float * samples, int n_samples, double offset_ms, double end_ms) {
    return run_piece_inner(s, samples, n_samples, offset_ms, end_ms, 0);
}

// ---- listening again ---------------------------------------------------------------
//
// In a noisy room the same model writes other words when the same sound comes a
// little changed, and the sum over a take of how sure it was tells the better text.
// So a take it was not sure of is heard once more, 7% slower, and the surer text
// stays. A third listen with a shorter throat was here before: on 41 readers who
// were not used to choose, one listen saved 76 wrong words and two saved 73, for
// half the work. Quiet rooms stay as they are, because there almost every take is
// sure at once. Measured in research/listen-again-2026-12.
//
// It takes as long as the first listen, so a slow device leaves it out.

#define ORE_SURE         (-0.02)  // mean log confidence of a take that needs no other listen
#define ORE_BEAM_SCALE   3.75     // a beam gives the probability of a piece, which falls faster
#define ORE_CONTRADICTED 0.2      // lost for words that the other listens heard otherwise
#define ORE_LISTENS      2

// The sound at 107/100 of its length.
float * ore_slower(const float * x, int n, int * out_n) {
    enum { UP = 107, DOWN = 100, HALF = 16 };
    static const double pi    = 3.14159265358979323846;
    const int           count = (int) ((int64_t) n * UP / DOWN);
    float *             y     = (float *) malloc(sizeof(float) * (size_t) (count > 0 ? count : 1));
    float *             taps  = (float *) malloc(sizeof(float) * UP * 2 * HALF);
    if (!y || !taps) {
        free(y);
        free(taps);
        return NULL;
    }
    for (int p = 0; p < UP; ++p) {
        double sum = 0.0;
        for (int k = 0; k < 2 * HALF; ++k) {
            const double t = (double) (k - HALF + 1) - (double) p / UP;
            const double c = cos(0.5 * pi * t / HALF);
            const double v = fabs(t) < 1e-9 ? 1.0 : sin(pi * t) / (pi * t) * c * c;
            taps[p * 2 * HALF + k] = (float) v;
            sum += v;
        }
        for (int k = 0; k < 2 * HALF; ++k) taps[p * 2 * HALF + k] = (float) (taps[p * 2 * HALF + k] / sum);
    }
    for (int i = 0; i < count; ++i) {
        const int64_t at   = (int64_t) i * DOWN;
        const int     from = (int) (at / UP) - HALF + 1;
        const float * tap  = taps + (size_t) (at % UP) * 2 * HALF;
        float         sum  = 0.f;
        for (int k = 0; k < 2 * HALF; ++k) {
            if (from + k >= 0 && from + k < n) sum += x[from + k] * tap[k];
        }
        y[i] = sum;
    }
    free(taps);
    *out_n = count;
    return y;
}

static double how_sure(const ore_session * s, const ore_result * r) {
    const double scale = s->beam_width > 1 ? ORE_BEAM_SCALE : 1.0;
    double       sum   = 0.0;
    for (int i = 0; i < r->n_tok; ++i) sum += log(r->tok[i].p > 1e-3f ? r->tok[i].p : 1e-3f);
    return r->n_tok > 0 ? sum / (r->n_tok * scale) : 0.0;
}

// Words that differ between two texts, as a part of the longer one.
static double words_apart(const ore_result * a, const ore_result * b) {
    const int n = a->n_word, m = b->n_word;
    int *     row = (int *) malloc(sizeof(int) * ((size_t) m + 1));
    if (!row || n == 0 || m == 0) {
        free(row);
        return n == m ? 0.0 : 1.0;
    }
    for (int j = 0; j <= m; ++j) row[j] = j;
    for (int i = 1; i <= n; ++i) {
        int left_up = row[0];
        row[0]      = i;
        for (int j = 1; j <= m; ++j) {
            const int same = words_match_boundary(a->arena + a->word[i - 1].text, b->arena + b->word[j - 1].text);
            const int up   = row[j];
            row[j]         = ORE_MIN(left_up + !same, ORE_MIN(up, row[j - 1]) + 1);
            left_up        = up;
        }
    }
    const int d = row[m];
    free(row);
    return (double) d / (double) ORE_MAX(n, m);
}

int ore_surest(const double * sure, const int * n_words, const double * apart, int n) {
    int    best  = 0;
    double score = 0.0;
    for (int i = 0; i < n; ++i) {
        double sum = 0.0;
        for (int j = 0; j < n; ++j) sum += i == j ? 0.0 : apart[i * n + j];
        const double mine = sure[i] - (n > 1 ? ORE_CONTRADICTED * sum / (n - 1) : 0.0);
        if (i == 0 || (n_words[i] > 0 && mine > score)) {
            best  = i;
            score = mine;
        }
    }
    return best;
}

// What is known about the owner's voice, frame by frame, for the slower sound.
static float * slower_owner(const float * fddt, int T, int * out_T) {
    const int count = (int) (((int64_t) T * 107 + 99) / 100);
    float *   y     = (float *) malloc(sizeof(float) * 4 * (size_t) (count > 0 ? count : 1));
    if (!y) return NULL;
    for (int t = 0; t < count; ++t) {
        memcpy(y + (size_t) t * 4, fddt + (size_t) ORE_MIN(t * 100 / 107, T - 1) * 4, sizeof(float) * 4);
    }
    *out_T = count;
    return y;
}

static float * slower_hints(const float * hints, int T, int dim, int * out_T) {
    const int count = (int) (((int64_t) T * 107 + 99) / 100);
    float *   y     = (float *) malloc(sizeof(float) * (size_t) dim * (size_t) (count > 0 ? count : 1));
    if (!y) return NULL;
    for (int t = 0; t < count; ++t) {
        const int src = t * 100 / 107;
        memcpy(y + (size_t) t * (size_t) dim, hints + (size_t) ORE_MIN(src, T - 1) * (size_t) dim,
               sizeof(float) * (size_t) dim);
    }
    *out_T = count;
    return y;
}

// Whether another `ms` of listening again are allowed. It began at `start`.
static int may_listen(const ore_session * s, double start, double ms, double clip_ms) {
    if (s->listening_ms < 0) return 1;
    const double now = ore_now_ms();
    // Slower than this the engine would fall behind a person who goes on speaking.
    if (s->nobody_waits) return now + ms - start <= clip_ms / 4.0;
    return now + ms - ORE_MAX(start, s->awaited_at) <= (double) s->listening_ms;
}

// Asked in the place of the caller's callback while a clip is heard again.
typedef struct {
    ore_session * s;
    int (*caller)(void * user);
    void * user;
    double start, due, clip_ms;
    int    is_timed;  // the clock may end a listen that has begun
    int    stopped;   // the caller wants the whole run to end
} again_watch;

static int is_enough(ore_session * s) { return s->enough_fn && s->enough_fn(NULL, s->enough_user); }

static int again_ends(void * user) {
    again_watch * w = (again_watch *) user;
    if (w->caller && w->caller(w->user)) w->stopped = 1;
    if (w->stopped || is_enough(w->s)) return 1;
    return w->is_timed && !may_listen(w->s, w->start, ORE_MAX(w->due - ore_now_ms(), 0.0), w->clip_ms);
}

static ore_status listen_again(ore_session * s, const float * samples, int n_samples, double first_ms) {
    const struct ore_model * m = s->m;
    ore_result *             heard[ORE_LISTENS] = { (ore_result *) s->res };
    ore_buf                  frames[ORE_LISTENS];
    if (s->listening_ms == 0 || heard[0]->n_word == 0 || how_sure(s, heard[0]) >= ORE_SURE) return ORE_OK;
    // Outputs that belong to the frames of one listen cannot be put together.
    if (m->side_head_mask != 0) return ORE_OK;
    if (s->enough_fn && s->enough_fn(ore_text(s), s->enough_user)) return ORE_OK;
    memset(frames, 0, sizeof(frames));

    int        n    = 1;
    int        long_n = 0;
    float *    longer = NULL;
    ore_status st     = ORE_OK;
    // The clock ends a listen that has begun only where the run began before anybody waited.
    again_watch  watch = { .s = s, .caller = s->abort_fn, .user = s->abort_user, .start = ore_now_ms(),
                           .clip_ms = 1000.0 * (double) n_samples / (double) m->mel.sample_rate };
    watch.is_timed        = s->nobody_waits || s->awaited_at > watch.start - first_ms;
    const int is_watched  = watch.is_timed || s->enough_fn != NULL;
    save_projection(s, &frames[0]);
    while (n < ORE_LISTENS && may_listen(s, watch.start, 1.1 * first_ms, watch.clip_ms)) {
        watch.due = ore_now_ms() + 1.1 * first_ms;
        longer = ore_slower(samples, n_samples, &long_n);
        ore_result * r = (ore_result *) calloc(1, sizeof(*r));
        if (!r || !result_clear(r) || !longer || ore_needs_segments(m, long_n)) {
            result_free(r);
            break;
        }
        float * const owner     = s->owner_fddt;
        const int     owner_T   = s->owner_fddt_T;
        float *       stretched = NULL;
        if (owner_T > 0) {
            int T     = 0;
            stretched = slower_owner(owner, owner_T, &T);
            if (!stretched) {
                result_free(r);
                break;
            }
            s->owner_fddt   = stretched;
            s->owner_fddt_T = T;
        }
        float * const orig_hints     = s->hints_buf;
        const int     orig_hints_T   = s->hints_n_steps;
        const int     orig_hints_off = s->hints_base_offset;
        float *       stretched_h    = NULL;
        if (s->hints_nonzero && orig_hints && orig_hints_T > 0 && s->hints_dim > 0) {
            int Th      = 0;
            stretched_h = slower_hints(orig_hints, orig_hints_T, s->hints_dim, &Th);
            if (!stretched_h) {
                s->owner_fddt   = owner;
                s->owner_fddt_T = owner_T;
                free(stretched);
                result_free(r);
                break;
            }
            s->hints_buf         = stretched_h;
            s->hints_n_steps     = Th;
            s->hints_base_offset = (int) (((int64_t) orig_hints_off * 107) / 100);
        }
        s->res = r;
        if (is_watched) ore_session_set_abort(s, again_ends, &watch);
        st = run_piece(s, longer, long_n, 0.0, -1.0);
        if (is_watched) ore_session_set_abort(s, watch.caller, watch.user);
        s->owner_fddt        = owner;
        s->owner_fddt_T      = owner_T;
        s->hints_buf         = orig_hints;
        s->hints_n_steps     = orig_hints_T;
        s->hints_base_offset = orig_hints_off;
        free(stretched);
        free(stretched_h);
        if (st != ORE_OK) {
            result_free(r);
            break;
        }
        heard[n] = r;
        save_projection(s, &frames[n]);
        ++n;
    }
    free(longer);

    double sure[ORE_LISTENS], apart[ORE_LISTENS * ORE_LISTENS];
    int    n_words[ORE_LISTENS];
    for (int i = 0; i < n; ++i) {
        sure[i]    = how_sure(s, heard[i]);
        n_words[i] = heard[i]->n_word;
        for (int j = 0; j < n; ++j) apart[i * n + j] = words_apart(heard[i], heard[j]);
    }
    const int best = ore_surest(sure, n_words, apart, n);
    if (best == 1) {
        // Back to the times of the clip.
        for (int i = 0; i < heard[1]->n_tok; ++i) {
            heard[1]->tok[i].t0 = heard[1]->tok[i].t0 * 100 / 107;
            heard[1]->tok[i].t1 = heard[1]->tok[i].t1 * 100 / 107;
        }
        for (int i = 0; i < heard[1]->n_word; ++i) {
            heard[1]->word[i].t0 = heard[1]->word[i].t0 * 100 / 107;
            heard[1]->word[i].t1 = heard[1]->word[i].t1 * 100 / 107;
        }
    }
    s->res = heard[best];
    restore_projection(s, frames[best]);
    s->dec.last_stretch = best == 1 ? 1.07 : 0.0;
    for (int i = 0; i < n; ++i) {
        if (i == best) continue;
        result_free(heard[i]);
        ore_free(frames[i].p);
    }
    // A later listen that could not be finished leaves the first one standing.
    return st == ORE_ERR_ABORTED && (!is_watched || watch.stopped) ? st : ORE_OK;
}

ore_status ore_run(ore_session * s, const float * samples, int n_samples) {
    if (!s || !samples || n_samples < 0) return ORE_ERR_INVALID;
    ore_span_free(&s->dec);  // what was asked about the last take, up to 25 MB of it
    const struct ore_model * m = s->m;
    s->dec.n_raw               = 0;
    s->dec.last_proj           = NULL;
    s->dec.last_T              = 0;
    s->dec.last_has_owner      = 0;
    s->dec.last_stretch        = 0.0;
    for (int ti = 0; ti < ORE_ENC_TAP_MAX; ++ti) {
        s->enc_tap_T[ti]   = 0;
        s->enc_tap_dim[ti] = 0;
    }
    s->oom                     = 0;
    s->t_mel = s->t_encode = s->t_decode = 0.0;
    ore_heads_reset_session(s);
    if (!result_clear((ore_result *) s->res)) return ORE_ERR_MEMORY;

    if (!ore_needs_segments(m, n_samples)) {
        // Attention over a whole clip needs memory that grows with the square
        // of its length. A model with no rule for cutting long audio is given
        // at most two minutes.
        if (!m->has_vad && n_samples > 120 * m->mel.sample_rate) return ORE_ERR_INVALID;
        ore_atomic_store_i32(&s->in_flight, 1);
        const double t0 = ore_now_ms();
        ore_status   st = run_piece(s, samples, n_samples, 0.0, -1.0);
        if (st == ORE_OK) st = listen_again(s, samples, n_samples, ore_now_ms() - t0);
        ore_atomic_store_i32(&s->in_flight, 0);
        return st;
    }

    // Longer than one segment: cut at pauses, recognize each piece as a clip
    // of its own, and join the results.
    ore_atomic_store_i32(&s->in_flight, 1);
    ore_segment * seg   = NULL;
    int           n_seg = 0;
    if (!ore_segments(s, samples, n_samples, &seg, &n_seg)) {
        ore_atomic_store_i32(&s->in_flight, 0);
        return failure(s);
    }
    ore_status   st   = ORE_OK;
    const double rate = (double) m->mel.sample_rate;
    for (int i = 0; i < n_seg && st == ORE_OK; ++i) {
        if (s->abort_fn && s->abort_fn(s->abort_user)) {
            st = ORE_ERR_ABORTED;
            break;
        }
        const double off_ms  = 1000.0 * (double) seg[i].start / rate;
        const double end_ms  = 1000.0 * (double) (seg[i].start + seg[i].n_samples) / rate;
        const int    has_lo  = (i > 0 && seg[i].core_start > seg[i].start);
        const int    has_hi  = (i + 1 < n_seg && seg[i].core_end < seg[i].start + seg[i].n_samples);
        const double keep_lo = has_lo ? (1000.0 * (double) seg[i].core_start / rate) : -1.0;
        const double keep_hi = has_hi ? (1000.0 * (double) seg[i].core_end / rate) : -1.0;
        s->more_pieces       = i + 1 < n_seg;
        st                   = run_piece_window(s, samples + seg[i].start, (int) seg[i].n_samples, off_ms, end_ms,
                                                keep_lo, keep_hi, has_lo, 0);
    }
    free(seg);
    s->more_pieces = 0;
    // Multi-segment runs overwrite per-piece encoder projections, so span
    // scoring cannot address clip-global timestamps after segmented decode.
    s->dec.last_proj      = NULL;
    s->dec.last_T         = 0;
    s->dec.last_has_owner = 0;
    for (int ti = 0; ti < ORE_ENC_TAP_MAX; ++ti) {
        s->enc_tap_T[ti]   = 0;
        s->enc_tap_dim[ti] = 0;
    }
    if (st != ORE_OK) result_clear((ore_result *) s->res);
    ore_atomic_store_i32(&s->in_flight, 0);
    return st;
}

int ore_model_has_vad(const ore_model * m) { return m ? m->has_vad : 0; }

float ore_model_vad_threshold(const ore_model * m) { return (m && m->has_vad) ? m->vad_threshold : 0.0f; }

int ore_model_vad_frame_samples(const ore_model * m) { return (m && m->has_vad) ? 8 * m->mel.hop_length : 0; }

ore_status ore_session_vad_probs(ore_session * s, const float * samples, int n_samples, float * out_probs,
                                 int max_frames, int * out_n_frames) {
    if (out_n_frames) *out_n_frames = 0;
    if (!s || n_samples < 0 || max_frames < 0 || (n_samples > 0 && !samples)) return ORE_ERR_INVALID;
    const struct ore_model * m = s->m;
    if (!m->has_vad) return ORE_ERR_INVALID;
    if (ore_mel_frames(&m->mel, n_samples) < 3) return ORE_OK;
    if (s->abort_fn && s->abort_fn(s->abort_user)) return ORE_ERR_ABORTED;

    const double  saved_mel = s->t_mel, saved_encode = s->t_encode;
    const float * probs = NULL;
    int           n     = 0;
    s->oom              = 0;
    ore_atomic_store_i32(&s->in_flight, 1);
    const int ok = ore_speech_probs(s, samples, n_samples, &probs, &n);
    ore_atomic_store_i32(&s->in_flight, 0);
    s->t_mel    = saved_mel;
    s->t_encode = saved_encode;
    if (!ok) return failure(s);

    if (out_n_frames) *out_n_frames = n;
    if (out_probs && max_frames > 0) {
        const int copy = n < max_frames ? n : max_frames;
        memcpy(out_probs, probs, (size_t) copy * sizeof(float));
    }
    return ORE_OK;
}

const char * ore_text(const ore_session * s) {
    const ore_result * r = s ? (const ore_result *) s->res : NULL;
    return (r && r->text) ? r->text : "";
}

int ore_word_count(const ore_session * s) { return s ? ((const ore_result *) s->res)->n_word : 0; }

int ore_word_at(const ore_session * s, int index, ore_word * out) {
    const ore_result * r = s ? (const ore_result *) s->res : NULL;
    if (!r || !out || index < 0 || index >= r->n_word) return 0;
    out->text  = r->arena + r->word[index].text;
    out->t0_ms = r->word[index].t0;
    out->t1_ms = r->word[index].t1;
    return 1;
}

int ore_token_count(const ore_session * s) { return s ? ((const ore_result *) s->res)->n_tok : 0; }

int ore_token_at(const ore_session * s, int index, ore_token * out) {
    const ore_result * r = s ? (const ore_result *) s->res : NULL;
    if (!r || !out || index < 0 || index >= r->n_tok) return 0;
    out->id         = r->tok[index].id;
    out->confidence = r->tok[index].p;
    out->t0_ms      = r->tok[index].t0;
    out->t1_ms      = r->tok[index].t1;
    out->text       = r->arena + r->tok[index].text;
    return 1;
}

ore_status ore_score_span(ore_session * s, const char * text, int64_t t0_ms, int64_t t1_ms, float * out_score) {
    if (!s || !text || !out_score) return ORE_ERR_INVALID;
    return (ore_status) ore_score_span_internal(s, text, t0_ms, t1_ms, out_score);
}

ore_status ore_score_frames(ore_session * s, const float * frames, int n_frames, const char * text, float * out_total) {
    if (!s) return ORE_ERR_INVALID;
    return (ore_status) ore_score_frames_internal(s, frames, n_frames, text, out_total);
}

ore_status ore_model_joint_info(const ore_model * m, ore_joint_info * out) {
    if (!m || !out) return ORE_ERR_INVALID;
    memset(out, 0, sizeof(*out));
    out->pred_hidden  = m->pred_hidden;
    out->pred_layers  = m->pred_layers;
    out->joint_hidden = m->joint_hidden;
    out->joint_n      = m->joint_n;
    out->n_tokens     = m->n_token_cls;
    out->blank_id     = m->blank_id;
    out->n_durations  = m->n_dur;
    for (int i = 0; i < m->n_dur && i < ORE_MAX_DURATIONS; ++i) {
        out->durations[i] = m->durations[i];
    }
    return ORE_OK;
}

int ore_session_joint_frames(const ore_session * s) {
    return (s && s->dec.last_proj && s->dec.last_T > 0) ? s->dec.last_T : 0;
}

double ore_session_joint_frame_ms(const ore_session * s) {
    if (ore_session_joint_frames(s) == 0) return 0.0;
    // Frames of a slowed listen are closer together in the clip's own time.
    const double stretch = s->dec.last_stretch > 0.0 ? s->dec.last_stretch : 1.0;
    return 1000.0 * 8.0 * (double) s->m->mel.hop_length / (double) s->m->mel.sample_rate / stretch;
}

const float * ore_session_joint_enc(const ore_session * s) {
    return (s && s->dec.last_proj && s->dec.last_T > 0) ? s->dec.last_proj : NULL;
}

int ore_session_joint_has_speaker_cond(const ore_session * s) {
    return (s && s->dec.last_proj && s->dec.last_T > 0) ? s->dec.last_has_owner : 0;
}

ore_status ore_session_set_enc_taps(ore_session * s, const int * layers, int n_taps) {
    if (!s || n_taps < 0 || n_taps > ORE_ENC_TAP_MAX) return ORE_ERR_INVALID;
    if (n_taps > 0 && !layers) return ORE_ERR_INVALID;
    for (int ti = 0; ti < n_taps; ++ti) {
        const int layer = layers[ti];
        if (layer < ORE_ENC_TAP_JOINT || layer >= s->m->n_layers) return ORE_ERR_INVALID;
    }
    s->n_enc_taps = n_taps;
    for (int ti = 0; ti < ORE_ENC_TAP_MAX; ++ti) {
        s->enc_tap_layers[ti] = (ti < n_taps) ? layers[ti] : ORE_ENC_TAP_OFF;
        s->enc_tap_T[ti]      = 0;
        s->enc_tap_dim[ti]    = 0;
        if (ti >= n_taps || s->enc_tap_layers[ti] == ORE_ENC_TAP_OFF || s->enc_tap_layers[ti] == ORE_ENC_TAP_JOINT) {
            buf_reset(&s->enc_tap_bufs[ti]);
        }
    }
    return ORE_OK;
}

int ore_session_enc_tap_count(const ore_session * s) { return s ? s->n_enc_taps : 0; }

const float * ore_session_enc_tap_at(const ore_session * s, int tap_index, int * out_frames, int * out_dim) {
    if (out_frames) *out_frames = 0;
    if (out_dim) *out_dim = 0;
    if (!s || tap_index < 0 || tap_index >= s->n_enc_taps) return NULL;
    // Never expose time-warped frames from a slowed second listen.
    if (s->dec.last_stretch > 0.0) return NULL;
    const int layer = s->enc_tap_layers[tap_index];
    if (layer == ORE_ENC_TAP_OFF) return NULL;
    if (layer == ORE_ENC_TAP_JOINT) {
        if (!s->dec.last_proj || s->dec.last_T <= 0) return NULL;
        if (out_frames) *out_frames = s->dec.last_T;
        if (out_dim) *out_dim = s->m->joint_hidden;
        return s->dec.last_proj;
    }
    if (!s->enc_tap_bufs[tap_index].p || s->enc_tap_T[tap_index] <= 0 || s->enc_tap_dim[tap_index] <= 0) return NULL;
    if (out_frames) *out_frames = s->enc_tap_T[tap_index];
    if (out_dim) *out_dim = s->enc_tap_dim[tap_index];
    return s->enc_tap_bufs[tap_index].p;
}

ore_status ore_session_set_enc_tap(ore_session * s, int layer) {
    if (!s) return ORE_ERR_INVALID;
    if (layer == ORE_ENC_TAP_OFF) return ore_session_set_enc_taps(s, NULL, 0);
    return ore_session_set_enc_taps(s, &layer, 1);
}

const float * ore_session_enc_tap(const ore_session * s, int * out_frames, int * out_dim) {
    return ore_session_enc_tap_at(s, 0, out_frames, out_dim);
}

void ore_last_timings(const ore_session * s, ore_timings * out) {
    if (!s || !out) return;
    out->mel_ms    = s->t_mel;
    out->encode_ms = s->t_encode;
    out->decode_ms = s->t_decode;
}

const char * ore_session_kernels(const ore_session * s) {
    if (!s) return "";
#if ORE_HAS_METAL
    if (ore_session_gpu_allowed(s) && (s->metal || (!s->m->metal_failed && ore_metal_available()))) return "metal";
#endif
    return s->k->name;
}
const char * ore_processor_kernels(void) { return ore_kernels_pick()->name; }
int          ore_session_threads(const ore_session * s) { return s ? ore_pool_active_threads(s->pool) : 0; }
