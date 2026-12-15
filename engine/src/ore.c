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

// Appends the decoder's raw tokens as tokens, words and transcript text. For
// a piece of a long clip, `offset_ms` moves the times to the piece's place in
// the clip and `end_ms` (when not negative) is the piece's end, which no time
// may pass.
static int result_append(struct ore_session * s, double offset_ms, double end_ms) {
    const struct ore_model * m = s->m;
    ore_result *             r = (ore_result *) s->res;
    const ore_dec *          d = &s->dec;
    // One encoder frame is 8 mel hops.
    const double frame_ms = 1000.0 * 8.0 * (double) m->mel.hop_length / (double) m->mel.sample_rate;
    const int    first    = r->n_tok;

    for (int i = 0; i < d->n_raw; ++i) {
        const ore_raw_token * rt = &d->raw[i];
        if (ore_piece_is_special(m, rt->id)) continue;
        if (r->n_tok == r->cap_tok) {
            const int   cap = r->cap_tok ? r->cap_tok * 2 : 256;
            res_token * nt  = (res_token *) realloc(r->tok, sizeof(res_token) * (size_t) cap);
            if (!nt) return 0;
            r->tok     = nt;
            r->cap_tok = cap;
        }
        char * dst = arena_room(r, (size_t) m->vocab.piece_len[rt->id] + 2);
        if (!dst) return 0;
        const size_t n = ore_piece_text(m, rt->id, dst);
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

// ---- model ----------------------------------------------------------------------

ore_model * ore_model_open(const char * path, const char ** error) {
    if (!path) {
        if (error) *error = "no path";
        return NULL;
    }
    return ore_model_open_internal(path, error);
}

void ore_model_close(ore_model * model) { ore_model_close_internal(model); }

// ---- session --------------------------------------------------------------------

// For the tools and tests: a session on a named kernel table.
ore_session * ore_session_open_kernels(const ore_model * model, int threads, const char * kernels) {
    if (!model) return NULL;
#if ORE_HAS_METAL
    const int want_metal = (kernels == NULL) || (strcmp(kernels, "metal") == 0);
    const int must_metal = (kernels != NULL && strcmp(kernels, "metal") == 0);
    const ore_kernels * k = must_metal ? ore_kernels_pick() : (kernels ? ore_kernels_named(kernels) : ore_kernels_pick());
#else
    const ore_kernels * k = kernels ? ore_kernels_named(kernels) : ore_kernels_pick();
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
    s->n_threads = ore_pool_threads(s->pool);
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
    ore_buf * bufs[] = { &s->mel, &s->flat, &s->x,  &s->xn, &s->h,  &s->y,  &s->q,  &s->kk, &s->v,
                         &s->vt,  &s->p,    &s->qu, &s->qv, &s->o,  &s->gl, &s->cv, &s->pos };
    for (size_t i = 0; i < sizeof(bufs) / sizeof(bufs[0]); ++i) buf_reset(bufs[i]);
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
    free(d->pm_slot);
    d->pm_slot      = NULL;
    d->pm_mask      = 0;
    d->ext_enc_proj = NULL;
    d->last_proj    = NULL;
    d->last_T       = 0;
}

void ore_session_trim(ore_session * s) {
    if (!s) return;
#if ORE_HAS_METAL
    if (s->metal) ore_metal_session_trim(s->metal, 1);
#endif
    free_session_scratch(s);
}

void ore_session_close(ore_session * s) {
    if (!s) return;
#if ORE_HAS_METAL
    ore_metal_session_destroy(s->metal);
#endif
    ore_pool_free(s->pool);
    free_session_scratch(s);
    free(s->dec.raw);
    ore_boost_free(s->dec.boost);
    ore_result * r = (ore_result *) s->res;
    if (r) {
        free(r->arena);
        free(r->text);
        free(r->tok);
        free(r->word);
        free(r);
    }
    free(s);
}

ore_status ore_session_set_vocabulary(ore_session * s, const char * const * terms, int n_terms) {
    if (!s) return ORE_ERR_INVALID;
    return ore_boost_set(s, terms, n_terms) ? ORE_OK : ORE_ERR_MEMORY;
}

void ore_session_set_beam_width(ore_session * s, int width) {
    if (!s) return;
    if (width < 1) width = 1;
    if (width > 8) width = 8;
    s->beam_width = width;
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

int ore_find_valley_cut(const float * env, int n_frames, int frame_samples, float lo_frac, float hi_frac) {
    if (!env || n_frames < 3 || frame_samples <= 0) return (n_frames / 2) * frame_samples;
    int lo = (int) ((float) n_frames * lo_frac);
    int hi = (int) ((float) n_frames * hi_frac);
    if (lo < 1) lo = 1;
    if (hi > n_frames - 2) hi = n_frames - 2;
    if (lo > hi) return (n_frames / 2) * frame_samples;
    int   best   = (lo + hi) / 2;
    float best_e = 1e30f;
    for (int f = lo; f <= hi; ++f) {
        const float e3 = env[f - 1] + env[f] + env[f + 1];
        if (e3 < best_e) {
            best_e = e3;
            best   = f;
        }
    }
    return best * frame_samples + frame_samples / 2;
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

int ore_has_uncovered_foreground_edge(int n_samples, int sr, const float * env, int nf,
                                      const ore_clip_stats * full_st, int cov_s0, int cov_s1, int min_edge_samples) {
    if (!env || !full_st || sr < 50 || nf < 2 || min_edge_samples <= 0) return 0;
    const int F = sr / 50;
    float     vth = 2.0f * full_st->floor;
    if (vth < 1e-4f) vth = 1e-4f;
    const int f_lo   = ORE_MAX(0, ORE_MIN(nf, cov_s0 / F));
    const int f_hi   = ORE_MAX(f_lo, ORE_MIN(nf, cov_s1 / F));
    double    rec_sq = 0.0;
    int       rec_nv = 0;
    for (int f = f_lo; f < f_hi; ++f) {
        if (env[f] > vth) {
            rec_sq += (double) env[f] * (double) env[f];
            ++rec_nv;
        }
    }
    const float rec_rms = rec_nv > 0 ? sqrtf((float) (rec_sq / (double) rec_nv)) : full_st->voiced_rms;
    if (rec_rms <= 1e-4f) return 0;
    const int margin = (int) (0.160 * (double) sr);
    const int edges[2][2] = {
        { 0, cov_s0 - margin },
        { cov_s1 + margin, n_samples },
    };
    for (int ei = 0; ei < 2; ++ei) {
        const int s0 = ORE_MAX(0, edges[ei][0]);
        const int s1 = ORE_MIN(n_samples, edges[ei][1]);
        if (s1 - s0 < min_edge_samples) continue;
        const int ef0 = ORE_MAX(0, ORE_MIN(nf, s0 / F));
        const int ef1 = ORE_MAX(ef0, ORE_MIN(nf, s1 / F));
        double    esq = 0.0;
        int       env_n = 0;
        for (int f = ef0; f < ef1; ++f) {
            if (env[f] > vth) {
                esq += (double) env[f] * (double) env[f];
                ++env_n;
            }
        }
        if (env_n >= 15) {
            const float edge_rms = sqrtf((float) (esq / (double) env_n));
            if (edge_rms >= 0.50f * rec_rms) return 1;
        }
    }
    return 0;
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
// coefficient per 10 ms so that a swept tone is also recognized. This
// test applies only to recovery, never to the ordinary first pass.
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

// A few high frames also occur in tones and clicks. A wholly blank take
// needs sustained, confident speech for a forced onset. For a missed span
// inside speech, use the normal model threshold and allow gaps between words.
static recovery_level recovery_speech(ore_session * s, const float * samples, int n_samples, ore_speech_span * isolated,
                                      ore_speech_span * islands, int * out_n_islands) {
    if (out_n_islands) *out_n_islands = 0;
    if (!s->m->has_vad) return RECOVERY_FULL;  // Preserve older models without the detector.
    if (ore_is_pure_tone(samples, n_samples, s->m->mel.hop_length)) return RECOVERY_NONE;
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
    if (!isolated) return 4 * active >= n ? RECOVERY_FULL : RECOVERY_NONE;
    const int hop   = s->m->mel.hop_length;
    const int frame = ore_model_vad_frame_samples(s->m);
    if (islands && out_n_islands) {
        *out_n_islands =
            ore_extract_vad_islands(probs, n, s->m->vad_threshold, frame, n_samples, islands, MAX_VAD_ISLANDS);
    }
    isolated->active_samples = ORE_MIN(n_samples, active * frame);
    // Half the take or two seconds of strong support, whichever is shorter.
    if (strong >= ORE_MIN(25, (n + 1) / 2)) return RECOVERY_FULL;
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
    if (connected) return RECOVERY_CHECK;
    if (isolated->end - isolated->start >= n_samples) return RECOVERY_NONE;
    return RECOVERY_ISOLATED;
}

// Decode once without rescans or onset bias. Keep the fragment only if
// its tokens have high confidence. This is a conservative check on an
// isolated fragment, not a probability that it is speech.
static ore_status recover_isolated(ore_session * s, const float * samples, ore_speech_span span, double offset_ms,
                                   double end_ms) {
    const int length = span.end - span.start;
    if (ore_mel_frames(&s->m->mel, length) < 3) return ORE_OK;
    const float * enc = NULL;
    int           T   = 0;
    if (!ore_encode(s, samples + span.start, length, &enc, &T)) return failure(s);
    const double td = ore_now_ms();
    if (!ore_decode(s, enc, T, ORE_SCAN_NONE)) {
        if (s->abort_fn && s->abort_fn(s->abort_user)) return ORE_ERR_ABORTED;
        return ORE_ERR_MEMORY;
    }
    s->t_decode += ore_now_ms() - td;
    // These frames are relative to the crop, not to the full input.
    s->dec.last_proj = NULL;
    s->dec.last_T    = 0;
    int    n_ns       = 0;
    double confidence = 1.0;
    for (int i = 0; i < s->dec.n_raw; ++i) {
        const ore_raw_token * t = &s->dec.raw[i];
        if (!ore_piece_is_special(s->m, t->id)) {
            confidence *= t->p;
            ++n_ns;
        }
    }
    if (n_ns == 0 || !(confidence >= 0.8)) return ORE_OK;
    const double ms = 1000.0 / s->m->mel.sample_rate;
    if (!result_append(s, offset_ms + span.start * ms, clamp_end_ms(offset_ms + span.end * ms, end_ms))) {
        return ORE_ERR_MEMORY;
    }
    return ORE_OK;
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

// A complete encoder step spans four 20 ms frames.
static int quiet_context(const float *env, int nf, float floor) {
    if (nf < 8) return 0;
    const float limit = ORE_MAX(2.0f * floor, 1e-4f);
    int lead = 1, tail = 1;
    for (int i = 0; i < 4; ++i) {
        lead &= env[i] <= limit;
        tail &= env[nf - i - 1] <= limit;
    }
    return lead + tail;
}

static int same_word(const ore_result * r, int a, int b) {
    return !strcmp(r->arena + r->word[a].text, r->arena + r->word[b].text);
}

static ore_status recover_blank(ore_session * s, const float * samples, int n_samples, double offset_ms,
                                double end_ms, int depth, int edges, int T, const ore_speech_span * islands,
                                int n_islands);

// A missed onset or gap gets another look only on the original recording.
// Repeated phrases may be split across a pause, without biasing fragments.
static ore_status run_piece_inner(ore_session * s, const float * samples, int n_samples, double offset_ms,
                                  double end_ms, int depth) {
    const struct ore_model * m    = s->m;
    ore_result *             r    = (ore_result *) s->res;
    const int                sr   = m->mel.sample_rate;
    const double             rate = (double) sr;
    s->dec.n_raw                  = 0;
    // Fewer than three mel frames cannot be normalized, and hold no word.
    if (ore_mel_frames(&m->mel, n_samples) < 3) return ORE_OK;
    if (s->abort_fn && s->abort_fn(s->abort_user)) return ORE_ERR_ABORTED;

    const float * enc = NULL;
    int           T   = 0;
    if (!ore_encode(s, samples, n_samples, &enc, &T)) return failure(s);
    const double t0 = ore_now_ms();
    // First pass is plain greedy. Any blank rescan waits for speech detection
    // so tones stay silent and isolated replies get cropped before decoding.
    if (!ore_decode(s, enc, T, depth > 0 ? ORE_SCAN_FRAGMENT : ORE_SCAN_NONE)) {
        if (s->abort_fn && s->abort_fn(s->abort_user)) return ORE_ERR_ABORTED;
        return ORE_ERR_MEMORY;
    }
    s->t_decode += ore_now_ms() - t0;

    recovery_level  support   = RECOVERY_FULL;
    int             has_words = count_non_special(m, &s->dec);
    ore_speech_span isolated  = { 0 };
    ore_speech_span islands[MAX_VAD_ISLANDS];
    int             n_islands = 0;
    if (!has_words) {
        support = recovery_speech(s, samples, n_samples, depth == 0 ? &isolated : NULL,
                                  depth == 0 ? islands : NULL, depth == 0 ? &n_islands : NULL);
        if (support == RECOVERY_ERROR) return failure(s);
        if (support == RECOVERY_NONE) return ORE_OK;
        if (support == RECOVERY_ISOLATED) return recover_isolated(s, samples, isolated, offset_ms, end_ms);
        // A multi-frame blank can jump over a word. Try one frame at a time on
        // the cached projection before any split, with a small bias only up to 2 s.
        if (s->dec.n_raw == 0 && s->beam_width <= 1) {
            const double td   = ore_now_ms();
            const float  bias = depth == 0 && T <= 25 && support == RECOVERY_FULL ? 0.75f : 0.0f;
            if (!ore_decode_onset_rescue(s, NULL, T, bias, 1)) {
                if (s->abort_fn && s->abort_fn(s->abort_user)) return ORE_ERR_ABORTED;
                return ORE_ERR_MEMORY;
            }
            s->t_decode += ore_now_ms() - td;
            has_words = count_non_special(m, &s->dec);
        }
    }

    const int edges = quiet_edges(samples, n_samples, sr);

    if (has_words) {
        const double frame_ms = 1000.0 * 8.0 * (double) m->mel.hop_length / rate;

        // 1. Recover dropped leading foreground words (e.g. "Could you" skipped
        //    before "please open...") when plain greedy started late (>= 240 ms)
        //    despite foreground speech at the speaker's level before `first_step`.
        if (depth == 0 && s->beam_width <= 1 && sr >= 50) {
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
                                            recovery_speech(s, samples, f_lo * F, NULL, NULL, NULL);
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

        // 2. Check for large uncovered foreground-speech spans (e.g. embedded
        //    repeated clauses or dropped openings/endings) at top level on clips
        //    of at least 4 seconds. On normal takes with no >= 2.16 s gap, this
        //    touches only the raw token list and exits immediately.
        if (depth == 0 && n_samples >= 4 * sr && sr >= 50) {
            const double piece_ms = 1000.0 * (double) n_samples / rate;
            const int    nr       = s->dec.n_raw;
            typedef struct {
                int s0, s1;
                int before_idx;
                int active;
            } gap_span;
            gap_span gaps[8];
            int      ng        = 0;
            int      first_idx = -1, last_idx = -1;
            double   prev_end = -1.0;
            for (int i = 0; i < nr; ++i) {
                if (ore_piece_is_special(m, s->dec.raw[i].id)) continue;
                const double t_start = frame_ms * (double) s->dec.raw[i].step;
                const double t_end   = frame_ms * ((double) s->dec.raw[i].step + (double) s->dec.raw[i].duration);
                if (first_idx < 0) {
                    first_idx = i;
                    if ((edges & QUIET_HEAD) && t_start >= 2160.0 && ng < 8) {
                        gaps[ng].s0         = 0;
                        gaps[ng].s1         = (int) ((t_start - 160.0) * rate / 1000.0);
                        gaps[ng].before_idx = i;
                        gaps[ng].active     = 0;
                        ++ng;
                    }
                } else if (prev_end >= 0.0 && t_start - prev_end >= 2320.0 && ng < 7) {
                    gaps[ng].s0         = (int) ((prev_end + 160.0) * rate / 1000.0);
                    gaps[ng].s1         = (int) ((t_start - 160.0) * rate / 1000.0);
                    gaps[ng].before_idx = i;
                    gaps[ng].active     = 0;
                    ++ng;
                }
                if (t_end > prev_end) prev_end = t_end;
                last_idx = i;
            }
            if (edges == QUIET_BOTH && last_idx >= 0 && piece_ms - prev_end >= 2160.0 && ng < 8) {
                gaps[ng].s0         = (int) ((prev_end + 160.0) * rate / 1000.0);
                gaps[ng].s1         = n_samples;
                gaps[ng].before_idx = nr;
                gaps[ng].active     = 0;
                ++ng;
            }
            if (ng > 0 && first_idx >= 0) {
                const int F  = sr / 50;
                const int nf = n_samples / F;
                float *   env = nf > 0 ? (float *) malloc(sizeof(float) * (size_t) nf) : NULL;
                if (env) {
                    ore_clip_stats full_st;
                    ore_clip_analyze(samples, n_samples, sr, env, &full_st);
                    float vth = 2.0f * full_st.floor;
                    if (vth < 1e-4f) vth = 1e-4f;
                    const int f_lo = ORE_MAX(0, (int) (frame_ms * (double) s->dec.raw[first_idx].step / 20.0));
                    const int f_hi = ORE_MIN(nf, (int) (prev_end / 20.0));
                    double    rec_sq = 0.0;
                    int       rec_nv = 0;
                    for (int f = f_lo; f < f_hi; ++f) {
                        if (env[f] > vth) {
                            rec_sq += (double) env[f] * (double) env[f];
                            ++rec_nv;
                        }
                    }
                    const float rec_rms   = rec_nv > 0 ? sqrtf((float) (rec_sq / (double) rec_nv)) : full_st.voiced_rms;
                    int         any_valid = 0;
                    for (int gi = 0; gi < ng; ++gi) {
                        if (gaps[gi].s0 < 0) gaps[gi].s0 = 0;
                        if (gaps[gi].s1 > n_samples) gaps[gi].s1 = n_samples;
                        const int glen = gaps[gi].s1 - gaps[gi].s0;
                        if (glen < (int) (1.8 * rate)) continue;
                        ore_clip_stats gst;
                        ore_clip_analyze(samples + gaps[gi].s0, glen, sr, NULL, &gst);
                        // Require foreground speech matching the speaker's level
                        // and close-mic dynamic range so background talkers or
                        // café babble in pauses are never pulled in.
                        if (gst.n_voiced >= 25 && gst.voiced_rms >= 0.50f * rec_rms && gst.dr_db >= 20.0f) {
                            const recovery_level sp =
                                recovery_speech(s, samples + gaps[gi].s0, glen, NULL, NULL, NULL);
                            if (sp == RECOVERY_ERROR) {
                                free(env);
                                return failure(s);
                            }
                            gaps[gi].active = sp != RECOVERY_NONE;
                            any_valid |= gaps[gi].active;
                        }
                    }
                    free(env);
                    if (any_valid) {
                        ore_raw_token * saved = (ore_raw_token *) malloc(sizeof(ore_raw_token) * (size_t) nr);
                        if (!saved) return ORE_ERR_MEMORY;
                        memcpy(saved, s->dec.raw, sizeof(ore_raw_token) * (size_t) nr);
                        int        cur_tok = 0;
                        ore_status st      = ORE_OK;
                        for (int gi = 0; gi < ng && st == ORE_OK; ++gi) {
                            if (!gaps[gi].active) continue;
                            if (gaps[gi].before_idx > cur_tok) {
                                const int chunk_n = gaps[gi].before_idx - cur_tok;
                                memcpy(s->dec.raw, saved + cur_tok, sizeof(ore_raw_token) * (size_t) chunk_n);
                                s->dec.n_raw = chunk_n;
                                if (!result_append(s, offset_ms, end_ms)) st = ORE_ERR_MEMORY;
                                cur_tok = gaps[gi].before_idx;
                            }
                            if (st == ORE_OK) {
                                const double goff = offset_ms + 1000.0 * (double) gaps[gi].s0 / rate;
                                const double gend =
                                    clamp_end_ms(offset_ms + 1000.0 * (double) gaps[gi].s1 / rate, end_ms);
                                st = run_piece_inner(s, samples + gaps[gi].s0, gaps[gi].s1 - gaps[gi].s0, goff, gend,
                                                     depth + 1);
                            }
                        }
                        if (st == ORE_OK && cur_tok < nr) {
                            const int chunk_n = nr - cur_tok;
                            memcpy(s->dec.raw, saved + cur_tok, sizeof(ore_raw_token) * (size_t) chunk_n);
                            s->dec.n_raw = chunk_n;
                            if (!result_append(s, offset_ms, end_ms)) st = ORE_ERR_MEMORY;
                        }
                        free(saved);
                        // Recursive gap rescues overwrite `last_proj` with sub-piece frames.
                        s->dec.last_proj = NULL;
                        s->dec.last_T    = 0;
                        return st;
                    }
                }
            }
        }
        if (!result_append(s, offset_ms, end_ms)) return ORE_ERR_MEMORY;
        return ORE_OK;
    }

    const result_mark before = result_save(r);
    const ore_status  status =
        recover_blank(s, samples, n_samples, offset_ms, end_ms, depth, edges, T, islands, n_islands);
    // A weak detector response can be a distant sentence or isolated sounds.
    // Require at least one word per second of detected speech for a forced
    // onset or split; otherwise try the unbiased isolated crop instead.
    if (status == ORE_OK && depth == 0 && support == RECOVERY_CHECK &&
        (r->n_word - before.n_word) * rate < isolated.active_samples) {
        result_restore(r, before);
        if (isolated.end - isolated.start < n_samples) {
            return recover_isolated(s, samples, isolated, offset_ms, end_ms);
        }
    }
    return status;
}

static ore_status recover_blank(ore_session * s, const float * samples, int n_samples, double offset_ms,
                                double end_ms, int depth, int edges, int T, const ore_speech_span * islands,
                                int n_islands) {
    const struct ore_model * m    = s->m;
    ore_result *             r    = (ore_result *) s->res;
    const int                sr   = m->mel.sample_rate;
    const double             rate = (double) sr;

    // Blank take with confirmed speech support: split along VAD pauses first,
    // then fall back to one energy-valley split, and finally a gentle intact
    // onset retry on close-mic high-dynamic-range recordings.
    if (depth >= 2 || n_samples < (int) (1.8 * rate) || sr < 50) return ORE_OK;
    const int F   = sr / 50;
    const int nf  = n_samples / F;
    float *   env = (float *) malloc(sizeof(float) * (size_t) nf);
    if (!env) return ORE_ERR_MEMORY;
    ore_clip_stats st;
    ore_clip_analyze(samples, n_samples, sr, env, &st);
    if (st.peak < 1e-4f || st.n_voiced < 3) {
        free(env);
        return ORE_OK;
    }
    const int cut     = ore_find_valley_cut(env, nf, F, 0.30f, 0.70f);
    const int context = quiet_context(env, nf, st.floor);
    // A recording that starts mid-speech can contain continuous background
    // talk. Without a foreground rise, only try an actual pause and require
    // equal word counts and matching opening words on both sides.
    int require_repeat = 0;
    if (depth == 0 && !(edges & QUIET_HEAD) && nf >= 4) {
        const float onset = ORE_MAX(ORE_MAX(env[0], env[1]), ORE_MAX(env[2], env[3]));
        require_repeat    = st.active < 10.0f * onset;
        if (require_repeat && n_islands < 2) {
            const int   mid   = cut / F;
            const float limit = ORE_MAX(2.0f * st.floor, 1e-4f);
            if (mid < 1 || mid + 1 >= nf || env[mid - 1] > limit || env[mid] > limit || env[mid + 1] > limit) {
                free(env);
                return ORE_OK;
            }
        }
    }
    free(env);

    // Both CPU and Metal overwrite the projection when encoding a fragment.
    // Save the whole take when VAD-confirmed close-mic speech qualifies for an
    // intact onset retry.
    const int intact = edges == QUIET_BOTH && context == 2;
    ore_buf   whole  = { 0 };
    if (depth == 0 && !require_repeat && T > 25 && st.dr_db >= 22.0f && st.peak >= 0.002f) {
        const size_t count = (size_t) T * m->joint_hidden;
        if (!ore_buf_need(&whole, count)) return ORE_ERR_MEMORY;
        memcpy(whole.p, s->dec.last_proj, count * sizeof(float));
    }

    const result_mark before = result_save(r);
    ore_status        status = ORE_OK;

    // 1. Multi-island VAD pause split: recovers multi-sentence / repeated long
    //    takes (e.g. 20-30 s segments of repeated clauses) in one level without
    //    blind binary halving or symmetric-count rejection. Require close-mic
    //    dynamic range so continuous café babble is never split.
    if (depth == 0 && n_islands >= 2 && edges != 0 && st.dr_db >= 18.0f && !require_repeat) {
        for (int ki = 0; ki < n_islands && status == ORE_OK; ++ki) {
            const int len_k = islands[ki].end - islands[ki].start;
            if (len_k < (int) (0.25 * rate)) continue;
            const double off_k = offset_ms + 1000.0 * (double) islands[ki].start / rate;
            const double end_k = clamp_end_ms(offset_ms + 1000.0 * (double) islands[ki].end / rate, end_ms);
            status             = run_piece_inner(s, samples + islands[ki].start, len_k, off_k, end_k, 1);
        }
        s->dec.last_proj = NULL;
        s->dec.last_T    = 0;
        if (status == ORE_OK && r->n_word - before.n_word > 0) {
            buf_reset(&whole);
            return ORE_OK;
        }
        if (status != ORE_OK) {
            result_restore(r, before);
            buf_reset(&whole);
            return status;
        }
    }

    // 2. Single energy-valley split (for continuous repeats with no >= 240 ms
    //    VAD pause, or one blank island from step 1).
    if (((edges != 0 && st.dr_db >= 18.0f) || depth > 0) && cut >= (int) (0.7 * rate) &&
        n_samples - cut >= (int) (0.7 * rate)) {
        const double mid_ms      = offset_ms + 1000.0 * (double) cut / rate;
        const double full_end_ms = clamp_end_ms(offset_ms + 1000.0 * (double) n_samples / rate, end_ms);
        status                   = run_piece_inner(s, samples, cut, offset_ms, clamp_end_ms(mid_ms, end_ms), depth + 1);
        const int left           = r->n_word - before.n_word;
        const int minimum        = (intact || depth > 0) ? 1 : 2;
        if (status == ORE_OK && (left >= minimum || depth > 0)) {
            status = run_piece_inner(s, samples + cut, n_samples - cut, mid_ms, full_end_ms, depth + 1);
        }
        const int total  = r->n_word - before.n_word;
        const int right  = total - left;
        const int start  = before.n_word;
        s->dec.last_proj = NULL;
        s->dec.last_T    = 0;
        const int reject = status != ORE_OK ||
                           (depth == 0 && (left < minimum || right < minimum || total < 3)) ||
                           (depth > 0 && total < 1) ||
                           (require_repeat && (left != right || !same_word(r, start, start + left) ||
                                               (left >= 2 && !same_word(r, start + 1, start + left + 1)))) ||
                           (depth == 0 && context == 0 && left >= 1 && right >= 1 &&
                            !same_word(r, start, start + left) &&
                            !same_word(r, start + left - 1, start + total - 1));
        if (reject) {
            result_restore(r, before);
        } else {
            buf_reset(&whole);
            return ORE_OK;
        }
    }

    if (status != ORE_OK || !whole.p) {
        buf_reset(&whole);
        return status;
    }

    // 3. Intact close-mic high-DR gentle onset retry on confirmed speech.
    buf_reset(&s->dec.enc_proj);
    s->dec.enc_proj     = whole;
    s->dec.ext_enc_proj = NULL;
    const float gentle[] = { 0.75f, 1.5f, 2.5f };
    for (int bi = 0; bi < 3; ++bi) {
        const double t1 = ore_now_ms();
        if (!ore_decode_onset_rescue(s, NULL, T, gentle[bi], 1)) return failure(s);
        s->t_decode += ore_now_ms() - t1;
        if (!count_non_special(m, &s->dec)) continue;
        if (!result_append(s, offset_ms, end_ms)) return ORE_ERR_MEMORY;
        break;
    }
    return ORE_OK;
}

static ore_status run_piece(ore_session * s, const float * samples, int n_samples, double offset_ms, double end_ms) {
    return run_piece_inner(s, samples, n_samples, offset_ms, end_ms, 0);
}

ore_status ore_run(ore_session * s, const float * samples, int n_samples) {
    if (!s || !samples || n_samples < 0) return ORE_ERR_INVALID;
    const struct ore_model * m = s->m;
    s->dec.n_raw               = 0;
    s->dec.last_proj           = NULL;
    s->dec.last_T              = 0;
    s->oom                     = 0;
    s->t_mel = s->t_encode = s->t_decode = 0.0;
    if (!result_clear((ore_result *) s->res)) return ORE_ERR_MEMORY;

    if (!ore_needs_segments(m, n_samples)) {
        // Attention over a whole clip needs memory that grows with the square
        // of its length. A model with no rule for cutting long audio is given
        // at most two minutes.
        if (!m->has_vad && n_samples > 120 * m->mel.sample_rate) return ORE_ERR_INVALID;
        ore_atomic_store_i32(&s->in_flight, 1);
        const ore_status st = run_piece(s, samples, n_samples, 0.0, -1.0);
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
        st = run_piece(s, samples + seg[i].start, (int) seg[i].n_samples, 1000.0 * (double) seg[i].start / rate,
                       1000.0 * (double) (seg[i].start + seg[i].n_samples) / rate);
    }
    free(seg);
    // Multi-segment runs overwrite per-piece encoder projections, so span
    // scoring cannot address clip-global timestamps after segmented decode.
    s->dec.last_proj = NULL;
    s->dec.last_T    = 0;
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
