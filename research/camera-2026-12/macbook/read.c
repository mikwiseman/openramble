// The engine as a small library for Python: reads a clip with the lock on or off and gives back what the encoder told the
// joint network, and writes the words again from two such readings with a weight for every 80 ms.
// Includes the decoder's source to reach its static parts, so it is linked without ore_decoder.c.
#include ORE_DECODER
#include "ore.h"
#include "ore_speaker.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

void ore_session_set_dump(ore_session * s, ore_dump_fn fn, void * user);
typedef struct { ore_session * s; ore_speaker * k; float * enc; int T, d, cap; } ear;
static void keep_first(void * u, const char * name, const float * x, int r, int c) {
    ear * e = u;
    if (e->T || strcmp(name, "enc.final")) return;
    if (r * c > e->cap) { e->cap = r * c; e->enc = realloc(e->enc, sizeof(float) * (size_t) e->cap); }
    memcpy(e->enc, x, sizeof(float) * (size_t) r * c); e->T = r; e->d = c;
}
ear * ear_open(const ore_model * m, const char * speaker, int threads, int beam) {
    const char * why = 0; ear * e = calloc(1, sizeof *e);
    e->s = ore_session_open(m, threads); e->k = ore_speaker_open(speaker, threads, &why);
    if (!e->s || !e->k) return 0;
    ore_session_set_beam_width(e->s, beam);
    return e;
}
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec * 1e-6; }
int ear_voice(ear * e, const float * x, int n, float * v) { return ore_speaker_embed(e->k, x, n, 0, v); }
// f: [T][4], how near each 80 ms is to the owner. whole: the same for the whole clip.
int ear_near(ear * e, const float * x, int n, const float * v, float * f, int most, float * whole, double * ms) {
    int T = 0, U = 0; const double t0 = now();
    if (ore_speaker_build_fddt(e->k, x, n, v, f, most, &T) != ORE_OK) return -1;
    *ms = now() - t0;
    float * c = malloc(sizeof(float) * (size_t) most);
    if (ore_speaker_scan(e->k, x, n, v, 0, 0, whole, c, most, &U) != ORE_OK) *whole = 0;
    free(c);
    return T;
}
// The app's whole reading. v == NULL: lock off. proj: [T][640]. words: "start end word\n"
int ear_read(ear * e, const float * x, int n, const float * v, const float * f, int F, float * proj, int most, char * text, int chars, char * words, int wchars, double * ms) {
    ore_session * s = e->s; e->T = 0;
    if (ore_session_set_speaker_cond(s, v, f, F) != ORE_OK) return -1;
    ore_session_set_dump(s, keep_first, e);
    const double t0 = now(); if (ore_run(s, x, n) != ORE_OK) return -2; *ms = now() - t0;
    ore_session_set_dump(s, NULL, NULL);
    snprintf(text, (size_t) chars, "%s", ore_text(s));
    int at = 0; words[0] = 0;
    for (int i = 0; i < ore_word_count(s); ++i) { ore_word w; ore_word_at(s, i, &w); if (at < wchars - 200) at += snprintf(words + at, (size_t) (wchars - at), "%lld %lld %s\n", (long long) w.t0_ms, (long long) w.t1_ms, w.text); }
    if (!e->T || e->T > most) return e->T ? -3 : 0;
    if (!ore_decode(s, e->enc, e->T, ORE_SCAN_NONE)) return -4;
    memcpy(proj, s->dec.last_proj, sizeof(float) * (size_t) e->T * s->m->joint_hidden);
    return e->T;
}
// Speech by the model's own detector, one number for 80 ms.
int ear_speech(ear * e, const float * x, int n, float * p, int most) { int k = 0; return ore_session_vad_probs(e->s, x, n, p, most, &k) == ORE_OK ? k : -1; }
// Plain writing as in decode_greedy, from two readings: off + w[t] * (on - off), in the joint's numbers (how = 0) or in the encoder's (how = 1).
// blank[t] is taken from the number for silence. Out: tokens, their frames and their certainty.
int ear_steer(ear * e, const float * on, const float * off, int T, const float * w, const float * blank_bias, int how, int * id, int * at, float * sure, int most) {
    ore_session * s = e->s; const struct ore_model * m = s->m; ore_dec * d = &s->dec;
    if (!ensure_decode_buffers(s)) return -1;
    const int H = m->pred_hidden, L = m->pred_layers, J = m->joint_hidden, NT = m->n_token_cls, blank = m->blank_id;
    float * pred = d->pred_proj.p, * st = d->state.p, * y = d->logits.p, * probs = d->probs.p, * act = d->act.p, z[16384];
    float * cur = st, * nxt = st + (size_t) 2 * L * H; memset(st, 0, sizeof(float) * (size_t) 4 * L * H);
    int last = -1, t = 0, still = 0, dirty = 1, n = 0; int64_t left = (int64_t) m->max_symbols * T;
    while (t < T && left > 0) {
        if (dirty) { predictor_step(s, cur, last, nxt, pred, d->x.p, d->gates.p, d->recur.p); dirty = 0; }
        const float * a = on + (size_t) t * J, * b = off + (size_t) t * J; const float g = w[t];
        if (how == 1 || g == 1.f || g == 0.f) {
            for (int i = 0; i < J; ++i) { const float v = (g == 1.f ? a[i] : g == 0.f ? b[i] : b[i] + g * (a[i] - b[i])) + pred[i]; act[i] = v > 0 ? v : 0; }
            gemv_mat(s, &m->out_w, m->joint_n, J, act, y);
        } else {
            for (int i = 0; i < J; ++i) { const float v = b[i] + pred[i]; act[i] = v > 0 ? v : 0; }
            gemv_mat(s, &m->out_w, m->joint_n, J, act, z);
            for (int i = 0; i < J; ++i) { const float v = a[i] + pred[i]; act[i] = v > 0 ? v : 0; }
            gemv_mat(s, &m->out_w, m->joint_n, J, act, y);
            for (int i = 0; i < m->joint_n; ++i) y[i] = z[i] + g * (y[i] - z[i]);
        }
        for (int i = 0; i < m->joint_n; ++i) y[i] += m->out_b[i];
        y[blank] -= blank_bias ? blank_bias[t] : 0.f;
        const int k = argmax(y, NT), dur = m->durations[argmax(y + NT, m->n_dur)];
        if (k != blank) {
            if (n >= most) return n;
            id[n] = k; at[n] = t; sure[n++] = confidence(y, NT, probs);
            last = k; float * q = cur; cur = nxt; nxt = q; dirty = 1;
        }
        if (dur != 0 || k == blank || ++still >= m->max_symbols) { t += dur != 0 ? dur : 1; still = 0; }
        --left;
    }
    return n;
}
int ear_text(const ore_model * m, const int * id, int n, char * out, int chars) {
    int at = 0;
    for (int i = 0; i < n && at < chars - 256; ++i) if (!ore_piece_is_special(m, id[i])) at += (int) ore_piece_text(m, id[i], out + at);
    out[at] = 0; return at;
}
int ear_starts(const ore_model * m, int id) { return ore_piece_starts_word(m, id); }
int ear_global(const ore_model * m) { return m->global_budget; }
int ear_joint(const ore_model * m) { return m->joint_hidden; }
// for fuse.py: the predictor one step at a time, and the joint's last layer as plain numbers
int ear_pred_sizes(ear * e, int * o) { const struct ore_model * m = e->s->m; o[0] = m->pred_hidden; o[1] = m->pred_layers; o[2] = m->joint_hidden; o[3] = m->joint_n; o[4] = m->n_token_cls; o[5] = m->blank_id; o[6] = m->n_dur; for (int i = 0; i < m->n_dur; ++i) o[7 + i] = m->durations[i]; return 7 + m->n_dur; }
int ear_pred(ear * e, float * cur, int last, float * next, float * pred) { ore_dec * d = &e->s->dec; if (!ensure_decode_buffers(e->s)) return -1; predictor_step(e->s, cur, last, next, pred, d->x.p, d->gates.p, d->recur.p); return 0; }
int ear_out(ear * e, const float * act, float * y) { const struct ore_model * m = e->s->m; gemv_mat(e->s, &m->out_w, m->joint_n, m->joint_hidden, act, y); return m->joint_n; }
int ear_bias(ear * e, float * b) { const struct ore_model * m = e->s->m; memcpy(b, m->out_b, sizeof(float) * (size_t) m->joint_n); return m->joint_n; }
