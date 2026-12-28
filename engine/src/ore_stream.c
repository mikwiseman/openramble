// ore_stream.c - Incremental zero-flicker streaming & two-pass speculative
// preview for OpenRamble.
//
// Plain C11, zero external dependencies, strictly monotonic committed prefix.
#include "ore_stream.h"

#include "ore_dsp.h"
#include "ore_internal.h"

#include <limits.h>
#include <stdlib.h>

typedef struct {
    char *  text;
    int64_t t1_ms;
    int     streak;
} stream_word;

typedef struct {
    char * data;
    size_t len;
    size_t cap;
} str_buf;

static int str_buf_reserve(str_buf * b, size_t need) {
    if (need <= b->cap) return 1;
    size_t cap = b->cap ? b->cap : 128u;
    while (cap < need) {
        if (cap > SIZE_MAX / 2u) {
            cap = need;
            break;
        }
        cap *= 2u;
    }
    char * p = (char *) realloc(b->data, cap);
    if (!p) return 0;
    b->data = p;
    b->cap  = cap;
    return 1;
}

static int str_buf_clear(str_buf * b) {
    if (!str_buf_reserve(b, 1)) return 0;
    b->len     = 0;
    b->data[0] = '\0';
    return 1;
}

static int str_buf_append_word(str_buf * b, const char * w) {
    if (!w || !w[0]) return 1;
    const size_t wl  = strlen(w);
    const size_t sep = b->len > 0 ? 1u : 0u;
    if (!str_buf_reserve(b, b->len + sep + wl + 1u)) return 0;
    if (sep) b->data[b->len++] = ' ';
    memcpy(b->data + b->len, w, wl);
    b->len += wl;
    b->data[b->len] = '\0';
    return 1;
}

static char * str_copy_new(const char * s) {
    if (!s) s = "";
    const size_t n = strlen(s);
    char *       p = (char *) malloc(n + 1u);
    if (!p) return NULL;
    memcpy(p, s, n + 1u);
    return p;
}

static void free_word_list(stream_word * arr, int n) {
    if (!arr) return;
    for (int i = 0; i < n; ++i) free(arr[i].text);
    free(arr);
}

static unsigned char ascii_lower(unsigned char c) {
    return (c >= 'A' && c <= 'Z') ? (unsigned char) (c - 'A' + 'a') : c;
}

static int word_eq_ci(const char * a, const char * b) {
    if (!a || !b) return 0;
    const size_t la = strlen(a), lb = strlen(b);
    if (la != lb) return 0;
    for (size_t i = 0; i < la; ++i) {
        if (ascii_lower((unsigned char) a[i]) != ascii_lower((unsigned char) b[i])) return 0;
    }
    return 1;
}

struct ore_stream {
    ore_session *     primary;
    ore_session *     fast;
    ore_stream_config cfg;
    ore_preroll *     preroll;

    // Rolling uncommitted audio window (16 kHz mono float).
    float * audio;
    int     audio_len;
    int     audio_cap;
    int64_t total_fed_samples;
    int64_t last_primary_samples;
    int64_t last_fast_samples;

    // Transcript state: strictly monotonic committed words + tentative tail.
    int           n_committed_words;
    int           win_committed_words;
    int64_t       last_committed_t1_ms;

    stream_word * prev_hyp;
    int           n_prev_hyp;

    int           n_tentative_words;
    str_buf       committed_text;
    str_buf       tentative_text;
    str_buf       full_text;

    int           is_final;
    int           used_fast_pass;
    int           using_stream_hints;
    double        last_latency_ms;
};

static int rebuild_full_text(ore_stream * st) {
    if (!str_buf_clear(&st->full_text)) return 0;
    if (st->committed_text.len > 0) {
        if (!str_buf_reserve(&st->full_text, st->committed_text.len + 1u)) return 0;
        memcpy(st->full_text.data, st->committed_text.data, st->committed_text.len + 1u);
        st->full_text.len = st->committed_text.len;
    }
    if (st->tentative_text.len > 0) {
        const size_t sep = st->full_text.len > 0 ? 1u : 0u;
        if (!str_buf_reserve(&st->full_text, st->full_text.len + sep + st->tentative_text.len + 1u)) return 0;
        if (sep) st->full_text.data[st->full_text.len++] = ' ';
        memcpy(st->full_text.data + st->full_text.len, st->tentative_text.data, st->tentative_text.len + 1u);
        st->full_text.len += st->tentative_text.len;
    }
    return 1;
}

static int stream_max_window_samples(const ore_stream * st) {
    const int64_t sr  = st->cfg.sample_rate > 0 ? st->cfg.sample_rate : 16000;
    const int64_t ms  = st->cfg.max_window_ms >= 2000 ? st->cfg.max_window_ms : 15000;
    const int64_t val = (ms * sr) / 1000;
    const int64_t cap = (int64_t) (INT_MAX / 4);
    if (val <= 0) return (int) (sr * 2);
    return (int) (val > cap ? cap : val);
}

static void maybe_trim_audio_window(ore_stream * st) {
    const int sr              = st->cfg.sample_rate > 0 ? st->cfg.sample_rate : 16000;
    const int max_win_samples = stream_max_window_samples(st);
    int64_t   margin64        = ((int64_t) sr * 1500) / 1000;  // keep 1.5 s safety margin
    if (margin64 > max_win_samples / 2) margin64 = max_win_samples / 2;
    if (margin64 < 0) margin64 = 0;
    const int margin_samples = (int) margin64;

    if (st->audio_len <= max_win_samples) return;

    if (st->win_committed_words > 0 && st->last_committed_t1_ms > 0) {
        const int64_t cut64 = (st->last_committed_t1_ms * (int64_t) sr) / 1000;
        if (cut64 > 0 && cut64 < (int64_t) (st->audio_len - margin_samples)) {
            const int cut = (int) cut64;
            const int rem = st->audio_len - cut;
            memmove(st->audio, st->audio + cut, (size_t) rem * sizeof(float));
            st->audio_len            = rem;
            st->win_committed_words  = 0;
            st->last_committed_t1_ms = 0;
            return;
        }
        if (st->audio_len <= max_win_samples * 2) return;
    }

    // Prolonged silence or uncommitted audio beyond the sliding window cap:
    // discard excess leading audio so memory stays bounded even when win_committed_words == 0.
    int keep;
    if (st->win_committed_words == 0 && st->n_tentative_words == 0 && st->n_prev_hyp == 0) {
        keep = margin_samples;
    } else {
        keep = max_win_samples / 2;
        if (keep < margin_samples) keep = margin_samples;
    }
    if (keep >= st->audio_len) return;
    const int cut = st->audio_len - keep;
    if (keep > 0) memmove(st->audio, st->audio + cut, (size_t) keep * sizeof(float));
    st->audio_len            = keep;
    st->win_committed_words  = 0;
    st->last_committed_t1_ms = 0;
    if (st->n_prev_hyp > 0) {
        free_word_list(st->prev_hyp, st->n_prev_hyp);
        st->prev_hyp   = NULL;
        st->n_prev_hyp = 0;
    }
}

static int apply_hypothesis_words(ore_stream * st, const char * const * words, const int64_t * t1_ms, int n_words,
                                  int is_fast, int is_final) {
    if (!st || (n_words > 0 && !words)) return 0;

    // Skip words belonging to the already-committed prefix of the current window.
    int skip = st->win_committed_words;
    if (skip > n_words) skip = n_words;
    const int rem_n = n_words - skip;

    if (is_fast && !is_final) {
        // Two-pass speculative preview: update tentative tail only, never touch
        // committed prefix or primary agreement state.
        if (!str_buf_clear(&st->tentative_text)) return 0;
        st->n_tentative_words = 0;
        for (int i = 0; i < rem_n; ++i) {
            if (!str_buf_append_word(&st->tentative_text, words[skip + i])) return 0;
            ++st->n_tentative_words;
        }
        st->used_fast_pass = 1;
        return rebuild_full_text(st);
    }

    if (is_final) {
        // Authoritative final flush: commit all remaining words cleanly.
        for (int i = 0; i < rem_n; ++i) {
            if (!str_buf_append_word(&st->committed_text, words[skip + i])) return 0;
            ++st->n_committed_words;
            ++st->win_committed_words;
            if (t1_ms) st->last_committed_t1_ms = t1_ms[skip + i];
        }
        free_word_list(st->prev_hyp, st->n_prev_hyp);
        st->prev_hyp          = NULL;
        st->n_prev_hyp        = 0;
        st->n_tentative_words = 0;
        st->is_final          = 1;
        st->used_fast_pass    = 0;
        if (!str_buf_clear(&st->tentative_text)) return 0;
        return rebuild_full_text(st);
    }

    // Primary streaming pass: LocalAgreement-N over `words[skip .. n_words)`.
    // Never commit the very last trailing word while speech is still ongoing.
    const int req      = st->cfg.agreement_passes;
    const int max_comm = rem_n > 1 ? (rem_n - 1) : 0;
    int       agree_n  = 0;
    int       commit_n = 0;

    int * new_streaks = rem_n > 0 ? (int *) malloc(sizeof(int) * (size_t) rem_n) : NULL;
    if (rem_n > 0 && !new_streaks) return 0;

    for (int i = 0; i < rem_n; ++i) new_streaks[i] = 1;
    while (agree_n < rem_n && agree_n < st->n_prev_hyp &&
           word_eq_ci(words[skip + agree_n], st->prev_hyp[agree_n].text)) {
        new_streaks[agree_n] = st->prev_hyp[agree_n].streak + 1;
        ++agree_n;
    }
    while (commit_n < agree_n && commit_n < max_comm && new_streaks[commit_n] >= req) {
        ++commit_n;
    }

    // Append newly agreed words permanently to committed prefix.
    for (int i = 0; i < commit_n; ++i) {
        if (!str_buf_append_word(&st->committed_text, words[skip + i])) {
            free(new_streaks);
            return 0;
        }
        ++st->n_committed_words;
        ++st->win_committed_words;
        if (t1_ms) st->last_committed_t1_ms = t1_ms[skip + i];
    }

    // Rebuild primary previous-hypothesis tracker and tentative tail from
    // `words[skip + commit_n .. n_words)`.
    const int     tail_n = rem_n - commit_n;
    stream_word * next_h = tail_n > 0 ? (stream_word *) calloc((size_t) tail_n, sizeof(stream_word)) : NULL;
    if (tail_n > 0 && !next_h) {
        free(new_streaks);
        return 0;
    }
    if (!str_buf_clear(&st->tentative_text)) {
        free(next_h);
        free(new_streaks);
        return 0;
    }
    st->n_tentative_words = 0;
    for (int i = 0; i < tail_n; ++i) {
        const char * w = words[skip + commit_n + i];
        next_h[i].text = str_copy_new(w);
        if (!next_h[i].text) {
            free_word_list(next_h, i);
            free(new_streaks);
            return 0;
        }
        next_h[i].t1_ms  = t1_ms ? t1_ms[skip + commit_n + i] : 0;
        next_h[i].streak = new_streaks[commit_n + i];
        if (!str_buf_append_word(&st->tentative_text, w)) {
            free_word_list(next_h, i + 1);
            free(new_streaks);
            return 0;
        }
        ++st->n_tentative_words;
    }
    free(new_streaks);
    free_word_list(st->prev_hyp, st->n_prev_hyp);
    st->prev_hyp       = next_h;
    st->n_prev_hyp     = tail_n;
    st->used_fast_pass = 0;

    maybe_trim_audio_window(st);
    return rebuild_full_text(st);
}

int ore_stream_submit_words_for_test(struct ore_stream * st, const char * const * words, const int64_t * t1_ms,
                                     int n_words, int is_fast, int is_final) {
    return apply_hypothesis_words(st, words, t1_ms, n_words, is_fast, is_final);
}

int ore_stream_audio_len_for_test(const struct ore_stream * st) { return st ? st->audio_len : 0; }
int ore_stream_audio_cap_for_test(const struct ore_stream * st) { return st ? st->audio_cap : 0; }

static ore_status run_session_into_stream(ore_stream * st, ore_session * sess, const float * pcm, int n_samples,
                                          int is_fast, int is_final) {
    const int saved_hint_off = sess->hints_base_offset;
    if (st->using_stream_hints) {
        const int     step_samples = 8 * sess->m->mel.hop_length;
        const int64_t win_start    = st->total_fed_samples - (int64_t) st->audio_len;
        const int     win_step     = (step_samples > 0 && win_start > 0)
                                         ? (int) llround((double) win_start / (double) step_samples)
                                         : 0;
        ore_session_set_hints_offset(sess, win_step);
    }
    const double     t0 = ore_now_ms();
    const ore_status rc = ore_run(sess, pcm, n_samples);
    st->last_latency_ms = ore_now_ms() - t0;
    if (st->using_stream_hints) ore_session_set_hints_offset(sess, saved_hint_off);
    if (rc != ORE_OK) return rc;

    const int n_words = ore_word_count(sess);
    const char ** wtxt = NULL;
    int64_t *     wt1  = NULL;
    if (n_words > 0) {
        wtxt = (const char **) malloc(sizeof(char *) * (size_t) n_words);
        wt1  = (int64_t *) malloc(sizeof(int64_t) * (size_t) n_words);
        if (!wtxt || !wt1) {
            free(wtxt);
            free(wt1);
            return ORE_ERR_MEMORY;
        }
        for (int i = 0; i < n_words; ++i) {
            ore_word w;
            ore_word_at(sess, i, &w);
            wtxt[i] = w.text;
            wt1[i]  = w.t1_ms;
        }
    }
    const int ok = apply_hypothesis_words(st, wtxt, wt1, n_words, is_fast, is_final);
    free(wtxt);
    free(wt1);
    return ok ? ORE_OK : ORE_ERR_MEMORY;
}

static void fill_snapshot(const ore_stream * st, ore_stream_snapshot * out) {
    if (!out) return;
    out->committed         = st->committed_text.data ? st->committed_text.data : "";
    out->tentative         = st->tentative_text.data ? st->tentative_text.data : "";
    out->full_text         = st->full_text.data ? st->full_text.data : "";
    out->n_committed_words = st->n_committed_words;
    out->n_tentative_words = st->n_tentative_words;
    out->is_final          = st->is_final;
    out->used_fast_pass    = st->used_fast_pass;
    out->audio_ms          = 1000.0 * (double) st->total_fed_samples / (double) st->cfg.sample_rate;
    out->last_latency_ms   = st->last_latency_ms;
}

void ore_stream_config_default(ore_stream_config * cfg) {
    if (!cfg) return;
    cfg->sample_rate      = 16000;
    cfg->step_ms          = 480;
    cfg->fast_step_ms     = 160;
    cfg->flush_pad_ms     = 320;
    cfg->max_window_ms    = 15000;
    cfg->agreement_passes = 2;
    cfg->enable_preroll   = 0;
}

ore_stream * ore_stream_open(ore_session * primary, const ore_stream_config * cfg) {
    if (!primary) return NULL;
    ore_stream * st = (ore_stream *) calloc(1, sizeof(*st));
    if (!st) return NULL;
    st->primary = primary;
    if (cfg) {
        st->cfg = *cfg;
    } else {
        ore_stream_config_default(&st->cfg);
    }
    if (st->cfg.sample_rate <= 0) st->cfg.sample_rate = 16000;
    if (st->cfg.step_ms <= 0) st->cfg.step_ms = 480;
    if (st->cfg.fast_step_ms <= 0) st->cfg.fast_step_ms = 160;
    if (st->cfg.flush_pad_ms < 0) st->cfg.flush_pad_ms = 320;
    if (st->cfg.max_window_ms < 2000) st->cfg.max_window_ms = 15000;
    if (st->cfg.agreement_passes < 1) st->cfg.agreement_passes = 1;
    if (st->cfg.agreement_passes > 4) st->cfg.agreement_passes = 4;

    if (st->cfg.enable_preroll) {
        st->preroll = ore_preroll_open(ORE_PREROLL_DEFAULT_MS, st->cfg.sample_rate);
        if (!st->preroll) {
            ore_stream_close(st);
            return NULL;
        }
    }
    if (!str_buf_clear(&st->committed_text) || !str_buf_clear(&st->tentative_text) || !str_buf_clear(&st->full_text)) {
        ore_stream_close(st);
        return NULL;
    }
    return st;
}

ore_status ore_stream_set_fast_session(ore_stream * stream, ore_session * fast_session) {
    if (!stream) return ORE_ERR_INVALID;
    stream->fast = fast_session;
    if (fast_session && stream->using_stream_hints && stream->primary) {
        if (stream->primary->hints_nonzero && stream->primary->hints_buf && stream->primary->hints_n_steps > 0) {
            ore_session_set_hints(fast_session, stream->primary->hints_buf, stream->primary->hints_n_steps,
                                  stream->primary->hints_dim);
        } else {
            ore_session_set_hints(fast_session, NULL, 0, 0);
        }
    }
    return ORE_OK;
}

ore_status ore_stream_feed_hints(ore_stream * stream, const float * hints, int n_steps, int dim) {
    if (!stream) return ORE_ERR_INVALID;
    ore_status rc = ore_session_append_hints(stream->primary, hints, n_steps, dim);
    if (rc != ORE_OK) return rc;
    if (stream->fast) {
        // Keep fast session in sync when compatible (ignore dim mismatch on a
        // fast model that carries no hints or different hint config).
        if (!stream->fast->m->hints || stream->fast->m->hints->hint_dim == dim) {
            ore_status frc = ore_session_append_hints(stream->fast, hints, n_steps, dim);
            if (frc == ORE_ERR_MEMORY) return frc;
        }
    }
    stream->using_stream_hints = 1;
    return ORE_OK;
}

ore_status ore_stream_feed(ore_stream * stream, const float * samples, int n_samples) {
    if (!stream || n_samples < 0 || (n_samples > 0 && !samples)) return ORE_ERR_INVALID;
    if (n_samples == 0) return ORE_OK;

    if (stream->preroll) ore_preroll_push(stream->preroll, samples, n_samples);

    const int    max_win  = stream_max_window_samples(stream);
    const size_t hard_cap = (size_t) max_win * 2u;
    const size_t max_samp = (size_t) INT_MAX < (SIZE_MAX / sizeof(float))
                                ? (size_t) INT_MAX
                                : (SIZE_MAX / sizeof(float));

    const float * src     = samples;
    size_t        add_len = (size_t) n_samples;
    if (add_len > max_samp) return ORE_ERR_MEMORY;

    // Bound rolling audio window even when prolonged silence is fed without calling peek().
    if ((size_t) stream->audio_len > hard_cap || add_len > hard_cap - (size_t) stream->audio_len) {
        maybe_trim_audio_window(stream);
        if ((size_t) stream->audio_len > hard_cap || add_len > hard_cap - (size_t) stream->audio_len) {
            if (add_len >= (size_t) max_win) {
                src               = samples + (add_len - (size_t) max_win);
                add_len           = (size_t) max_win;
                stream->audio_len = 0;
            } else {
                const int keep_prev = max_win - (int) add_len;
                if (keep_prev > 0 && stream->audio_len > keep_prev) {
                    const int cut = stream->audio_len - keep_prev;
                    memmove(stream->audio, stream->audio + cut, (size_t) keep_prev * sizeof(float));
                    stream->audio_len = keep_prev;
                } else if (keep_prev <= 0) {
                    stream->audio_len = 0;
                }
            }
            stream->win_committed_words  = 0;
            stream->last_committed_t1_ms = 0;
            if (stream->n_prev_hyp > 0) {
                free_word_list(stream->prev_hyp, stream->n_prev_hyp);
                stream->prev_hyp   = NULL;
                stream->n_prev_hyp = 0;
            }
        }
    }

    const size_t cur_len = (size_t) stream->audio_len;
    if (cur_len > max_samp - add_len) return ORE_ERR_MEMORY;
    const size_t need = cur_len + add_len;
    if (need > (size_t) stream->audio_cap) {
        size_t cap = stream->audio_cap > 0 ? (size_t) stream->audio_cap : 16384u;
        while (cap < need) {
            if (cap > max_samp / 2u) {
                cap = need;
                break;
            }
            cap *= 2u;
        }
        if (cap > max_samp) cap = need;
        float * na = (float *) realloc(stream->audio, cap * sizeof(float));
        if (!na) return ORE_ERR_MEMORY;
        stream->audio     = na;
        stream->audio_cap = (int) cap;
    }
    memcpy(stream->audio + cur_len, src, add_len * sizeof(float));
    stream->audio_len = (int) need;
    stream->total_fed_samples += (int64_t) n_samples;
    stream->is_final = 0;
    return ORE_OK;
}

ore_status ore_stream_peek(ore_stream * stream, ore_stream_snapshot * out) {
    if (!stream) return ORE_ERR_INVALID;

    const int     sr           = stream->cfg.sample_rate;
    const int64_t primary_step = ((int64_t) stream->cfg.step_ms * sr) / 1000;
    const int64_t fast_step    = ((int64_t) stream->cfg.fast_step_ms * sr) / 1000;
    const int64_t new_primary  = stream->total_fed_samples - stream->last_primary_samples;
    const int64_t new_fast     = stream->total_fed_samples - stream->last_fast_samples;

    ore_status rc = ORE_OK;
    if (stream->audio_len > 0 && new_primary >= primary_step) {
        rc = run_session_into_stream(stream, stream->primary, stream->audio, stream->audio_len, 0, 0);
        if (rc == ORE_OK) {
            stream->last_primary_samples = stream->total_fed_samples;
            stream->last_fast_samples    = stream->total_fed_samples;
        }
    } else if (stream->fast != NULL && stream->audio_len > 0 && new_fast >= fast_step) {
        rc = run_session_into_stream(stream, stream->fast, stream->audio, stream->audio_len, 1, 0);
        if (rc == ORE_OK) {
            stream->last_fast_samples = stream->total_fed_samples;
        }
    }

    if (rc == ORE_OK) fill_snapshot(stream, out);
    return rc;
}

ore_status ore_stream_flush(ore_stream * stream, ore_stream_snapshot * out) {
    if (!stream) return ORE_ERR_INVALID;

    if (stream->audio_len == 0) {
        stream->is_final       = 1;
        stream->used_fast_pass = 0;
        str_buf_clear(&stream->tentative_text);
        stream->n_tentative_words = 0;
        rebuild_full_text(stream);
        fill_snapshot(stream, out);
        return ORE_OK;
    }

    // Acoustic flush trick: append trailing silence padding so final syllables
    // at the right edge of the window receive clean lookahead frames.
    const int64_t pad64 = ((int64_t) stream->cfg.flush_pad_ms * stream->cfg.sample_rate) / 1000;
    const size_t  pad   = pad64 > 0 ? (size_t) pad64 : 0u;
    const size_t  max_samp =
        (size_t) INT_MAX < (SIZE_MAX / sizeof(float)) ? (size_t) INT_MAX : (SIZE_MAX / sizeof(float));
    if (pad > max_samp || (size_t) stream->audio_len > max_samp - pad) return ORE_ERR_MEMORY;
    const size_t tot = (size_t) stream->audio_len + pad;
    if (tot > (size_t) stream->audio_cap) {
        float * na = (float *) realloc(stream->audio, tot * sizeof(float));
        if (!na) return ORE_ERR_MEMORY;
        stream->audio     = na;
        stream->audio_cap = (int) tot;
    }
    if (pad > 0) memset(stream->audio + stream->audio_len, 0, pad * sizeof(float));

    const ore_status rc = run_session_into_stream(stream, stream->primary, stream->audio, (int) tot, 0, 1);
    if (rc == ORE_OK) {
        stream->last_primary_samples = stream->total_fed_samples;
        stream->last_fast_samples    = stream->total_fed_samples;
        fill_snapshot(stream, out);
    }
    return rc;
}

ore_status ore_stream_reset(ore_stream * stream) {
    if (!stream) return ORE_ERR_INVALID;
    stream->audio_len            = 0;
    stream->total_fed_samples    = 0;
    stream->last_primary_samples = 0;
    stream->last_fast_samples    = 0;
    stream->n_committed_words    = 0;
    stream->win_committed_words  = 0;
    stream->last_committed_t1_ms = 0;
    stream->n_tentative_words    = 0;
    stream->is_final             = 0;
    stream->used_fast_pass       = 0;
    stream->last_latency_ms      = 0.0;
    if (stream->using_stream_hints) {
        ore_session_set_hints(stream->primary, NULL, 0, 0);
        if (stream->fast) ore_session_set_hints(stream->fast, NULL, 0, 0);
        stream->using_stream_hints = 0;
    }
    free_word_list(stream->prev_hyp, stream->n_prev_hyp);
    stream->prev_hyp   = NULL;
    stream->n_prev_hyp = 0;
    if (stream->preroll) ore_preroll_reset(stream->preroll);
    if (!str_buf_clear(&stream->committed_text) || !str_buf_clear(&stream->tentative_text) ||
        !str_buf_clear(&stream->full_text)) {
        return ORE_ERR_MEMORY;
    }
    return ORE_OK;
}

void ore_stream_close(ore_stream * stream) {
    if (!stream) return;
    ore_preroll_close(stream->preroll);
    free(stream->audio);
    free_word_list(stream->prev_hyp, stream->n_prev_hyp);
    free(stream->committed_text.data);
    free(stream->tentative_text.data);
    free(stream->full_text.data);
    free(stream);
}
