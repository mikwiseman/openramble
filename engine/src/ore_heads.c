// ore_heads.c - Unified single-pass multi-head outputs for OpenRamble.
//
// Evaluates optional zero-copy GGUF side-head tensors directly on encoder
// activations in one pass (EOT, affect valence/arousal, acoustic bursts,
// speaker embedding), with graceful zero-cost fallback when a GGUF omits
// optional heads.
#include "ore_heads.h"

#include "ore_internal.h"

#include <stdlib.h>

static float sigmoidf_safe(float x) {
    if (x >= 20.0f) return 1.0f;
    if (x <= -20.0f) return 0.0f;
    return 1.0f / (1.0f + ore_expf(-x));
}

uint32_t ore_model_heads_mask(const ore_model * model) {
    if (!model) return 0u;
    uint32_t mask = model->side_head_mask;
    if (model->has_vad) mask |= ORE_HEAD_VAD;
    return mask;
}

const char * ore_burst_tag(ore_burst_kind kind) {
    switch (kind) {
        case ORE_BURST_LAUGHTER:   return "[laughter]";
        case ORE_BURST_SIGH:       return "[sigh]";
        case ORE_BURST_HESITATION: return "[hesitation]";
        default:                   return "";
    }
}

const char * ore_pause_kind_name(ore_pause_kind kind) {
    switch (kind) {
        case ORE_PAUSE_NONE:          return "none";
        case ORE_PAUSE_BREATH:        return "breath";
        case ORE_PAUSE_HESITATION:    return "hesitation";
        case ORE_PAUSE_TURN_COMPLETE: return "turn_complete";
        default:                      return "none";
    }
}

void ore_heads_reset_session(struct ore_session * s) {
    if (!s) return;
    s->pass_heads_valid  = 0;
    s->pass_active_heads = 0u;
    s->pass_eot_prob     = 0.0f;
    s->pass_affect[0]    = 0.0f;
    s->pass_affect[1]    = 0.0f;
    s->pass_has_spk_emb  = 0;
    s->pass_n_bursts     = 0;
    s->pass_vad_n        = 0;
}

void ore_heads_free_session(struct ore_session * s) {
    if (!s) return;
    free(s->pass_words);
    s->pass_words     = NULL;
    s->pass_words_cap = 0;
    free(s->pass_vad);
    s->pass_vad     = NULL;
    s->pass_vad_cap = 0;
    s->pass_vad_n   = 0;
}

void ore_heads_eval_encoder(struct ore_session * s, const float * enc, int T, double offset_ms) {
    if (!s || !s->m || !enc || T <= 0) return;
    const struct ore_model * m    = s->m;
    const uint32_t           mask = m->side_head_mask;
    if (mask == 0u) return;

    const int d = m->d_model;
    if (d <= 0) return;
    float     mean_stack[2048];
    float *   mean = (d <= 2048) ? mean_stack : (float *) calloc((size_t) d, sizeof(float));
    if (!mean) return;
    if (mean == mean_stack) memset(mean, 0, (size_t) d * sizeof(float));

    for (int t = 0; t < T; ++t) {
        const float * row = enc + (size_t) t * (size_t) d;
        for (int c = 0; c < d; ++c) mean[c] += row[c];
    }
    const float inv_T = 1.0f / (float) T;
    for (int c = 0; c < d; ++c) mean[c] *= inv_T;

    const float * tail = enc + (size_t) (T - 1) * (size_t) d;

    // 1. Semantic End-of-Turn head (evaluates on final encoder frame).
    if ((mask & ORE_HEAD_EOT) && m->eot_w && m->eot_b) {
        double acc = (double) m->eot_b[0];
        for (int c = 0; c < d; ++c) acc += (double) m->eot_w[c] * (double) tail[c];
        s->pass_eot_prob = sigmoidf_safe((float) acc);
        s->pass_active_heads |= ORE_HEAD_EOT;
    }

    // 2. Affect head (valence & arousal in [-1, 1] over mean-pooled encoder state).
    if ((mask & ORE_HEAD_AFFECT) && m->affect_w && m->affect_b) {
        for (int k = 0; k < 2; ++k) {
            const float * w   = m->affect_w + (size_t) k * (size_t) d;
            double        acc = (double) m->affect_b[k];
            for (int c = 0; c < d; ++c) acc += (double) w[c] * (double) mean[c];
            s->pass_affect[k] = tanhf((float) acc);
        }
        s->pass_active_heads |= ORE_HEAD_AFFECT;
    }

    // 3. Speaker embedding side-head (256-d L2-normalized over mean-pooled encoder).
    if ((mask & ORE_HEAD_SPEAKER) && m->spk_head_w && m->spk_head_b) {
        double norm2 = 0.0;
        for (int k = 0; k < ORE_SPEAKER_DIM; ++k) {
            const float * w   = m->spk_head_w + (size_t) k * (size_t) d;
            double        acc = (double) m->spk_head_b[k];
            for (int c = 0; c < d; ++c) acc += (double) w[c] * (double) mean[c];
            s->pass_spk_emb[k] = (float) acc;
            norm2 += acc * acc;
        }
        if (norm2 > 1e-12) {
            const float inv = (float) (1.0 / sqrt(norm2));
            for (int k = 0; k < ORE_SPEAKER_DIM; ++k) s->pass_spk_emb[k] *= inv;
            s->pass_has_spk_emb = 1;
            s->pass_active_heads |= ORE_HEAD_SPEAKER;
        }
    }

    // 4. Acoustic burst head (per-frame classification for [laughter], [sigh], [hesitation]).
    if ((mask & ORE_HEAD_BURSTS) && m->burst_w && m->burst_b) {
        const double frame_ms =
            m->mel.sample_rate > 0 ? (1000.0 * 8.0 * (double) m->mel.hop_length / (double) m->mel.sample_rate) : 0.0;
        static const ore_burst_kind kinds[3] = { ORE_BURST_LAUGHTER, ORE_BURST_SIGH, ORE_BURST_HESITATION };
        s->pass_n_bursts = 0;
        for (int k = 0; k < 3 && s->pass_n_bursts < ORE_MAX_PASS_BURSTS; ++k) {
            const float * w       = m->burst_w + (size_t) k * (size_t) d;
            const float   bias    = m->burst_b[k];
            int           first_t = -1, last_t = -1;
            float         best_p  = 0.0f;
            for (int t = 0; t < T; ++t) {
                const float * row = enc + (size_t) t * (size_t) d;
                double        acc = (double) bias;
                for (int c = 0; c < d; ++c) acc += (double) w[c] * (double) row[c];
                const float p = sigmoidf_safe((float) acc);
                if (p >= 0.50f) {
                    if (first_t < 0) first_t = t;
                    last_t = t;
                    if (p > best_p) best_p = p;
                }
            }
            if (first_t >= 0) {
                const int idx          = s->pass_n_bursts++;
                s->pass_burst_kind[idx]  = (int) kinds[k];
                s->pass_burst_conf[idx]  = best_p;
                s->pass_burst_t0_ms[idx] = (int64_t) llround(offset_ms + (double) first_t * frame_ms);
                s->pass_burst_t1_ms[idx] = (int64_t) llround(offset_ms + (double) (last_t + 1) * frame_ms);
            }
        }
        s->pass_active_heads |= ORE_HEAD_BURSTS;
    }

    s->pass_heads_valid = 1;
    if (mean != mean_stack) free(mean);
}

static int ends_with_terminal_punct(const char * text) {
    if (!text) return 0;
    size_t n = strlen(text);
    while (n > 0 && (text[n - 1] == ' ' || text[n - 1] == '"' || text[n - 1] == '\'')) --n;
    if (n == 0) return 0;
    const char c = text[n - 1];
    return c == '.' || c == '?' || c == '!';
}

static ore_pause_kind classify_pause(float eot_prob, int64_t trail_ms, int terminal_punct) {
    if (eot_prob >= 0.70f || (terminal_punct && trail_ms >= 350)) return ORE_PAUSE_TURN_COMPLETE;
    if (trail_ms >= 650 && !terminal_punct) return ORE_PAUSE_HESITATION;
    if (trail_ms >= 180) return ORE_PAUSE_BREATH;
    return ORE_PAUSE_NONE;
}

ore_status ore_session_last_pass(ore_session * s, const float * samples, int n_samples, ore_pass_result * out) {
    if (!s || !s->m || !out) return ORE_ERR_INVALID;
    memset(out, 0, sizeof(*out));

    const struct ore_model * m = s->m;
    out->model_heads           = ore_model_heads_mask(m);
    out->active_heads          = s->pass_heads_valid ? s->pass_active_heads : 0u;
    out->text                  = ore_text(s);

    // 1. Contiguous word table pointing into session's result arena.
    const int n_words = ore_word_count(s);
    if (n_words > 0) {
        if (n_words > s->pass_words_cap) {
            ore_word * nw = (ore_word *) realloc(s->pass_words, sizeof(ore_word) * (size_t) n_words);
            if (!nw) return ORE_ERR_MEMORY;
            s->pass_words     = nw;
            s->pass_words_cap = n_words;
        }
        ore_word * wa = (ore_word *) s->pass_words;
        for (int i = 0; i < n_words; ++i) ore_word_at(s, i, &wa[i]);
        out->words   = wa;
        out->n_words = n_words;
    }

    // 2. Neural VAD frame probabilities (when model has a VAD head and audio was given).
    if (m->has_vad) {
        out->vad_threshold = m->vad_threshold;
        if (samples && n_samples > 0) {
            const int frame_s   = ore_model_vad_frame_samples(m);
            const int est_cap   = frame_s > 0 ? (n_samples / frame_s + 16) : 64;
            if (est_cap > s->pass_vad_cap) {
                float * nv = (float *) realloc(s->pass_vad, sizeof(float) * (size_t) est_cap);
                if (!nv) return ORE_ERR_MEMORY;
                s->pass_vad     = nv;
                s->pass_vad_cap = est_cap;
            }
            int nv_out = 0;
            if (ore_session_vad_probs(s, samples, n_samples, s->pass_vad, s->pass_vad_cap, &nv_out) == ORE_OK &&
                nv_out > 0) {
                s->pass_vad_n     = nv_out;
                out->vad_probs    = s->pass_vad;
                out->n_vad_frames = nv_out;
                out->active_heads |= ORE_HEAD_VAD;
            }
        }
    }

    // 3. Speaker embedding & Voice Lock score.
    if (s->pass_heads_valid && s->pass_has_spk_emb) {
        out->speaker_embedding = s->pass_spk_emb;
        out->speaker_dim       = ORE_SPEAKER_DIM;
        if (s->has_owner) {
            double dot = 0.0;
            for (int i = 0; i < ORE_SPEAKER_DIM; ++i) {
                dot += (double) s->pass_spk_emb[i] * (double) s->owner_emb[i];
            }
            out->has_voice_lock   = 1;
            out->voice_lock_score = (float) dot;
        }
    } else if (s->has_owner) {
        out->has_voice_lock    = 1;
        out->speaker_embedding = s->owner_emb;
        out->speaker_dim       = ORE_SPEAKER_DIM;
        if (s->owner_fddt && s->owner_fddt_T > 0) {
            double sum = 0.0;
            int    cnt = 0;
            for (int t = 0; t < s->owner_fddt_T; ++t) {
                if (s->owner_fddt[(size_t) t * 4u + 3u] > 0.5f) {
                    sum += (double) s->owner_fddt[(size_t) t * 4u + 0u];
                    ++cnt;
                }
            }
            out->voice_lock_score = cnt > 0 ? (float) (sum / (double) cnt) : 0.0f;
        }
    }

    // 4. Trailing silence, semantic EOT, and pause classification.
    int64_t clip_ms = 0;
    if (n_samples > 0 && m->mel.sample_rate > 0) {
        clip_ms = (int64_t) (((int64_t) n_samples * 1000) / m->mel.sample_rate);
    }
    int64_t last_word_end = 0;
    if (out->words && out->n_words > 0) {
        last_word_end = out->words[out->n_words - 1].t1_ms;
    }
    out->trailing_silence_ms = (clip_ms > last_word_end && out->n_words > 0) ? (clip_ms - last_word_end) : 0;

    const int term_punct = ends_with_terminal_punct(out->text);
    if (s->pass_heads_valid && (s->pass_active_heads & ORE_HEAD_EOT)) {
        out->eot_prob = s->pass_eot_prob;
    } else {
        // Lightweight zero-cost fallback from punctuation + trailing silence.
        float p = 0.15f;
        if (term_punct) p += 0.50f;
        if (out->trailing_silence_ms >= 500) p += 0.25f;
        else if (out->trailing_silence_ms >= 250) p += 0.12f;
        if (p > 0.98f) p = 0.98f;
        out->eot_prob = out->n_words > 0 ? p : 0.0f;
    }
    out->pause_kind = classify_pause(out->eot_prob, out->trailing_silence_ms, term_punct);

    // 5. Affect valence/arousal & acoustic bursts.
    if (s->pass_heads_valid && (s->pass_active_heads & ORE_HEAD_AFFECT)) {
        out->affect_valence = s->pass_affect[0];
        out->affect_arousal = s->pass_affect[1];
    }
    if (s->pass_heads_valid && (s->pass_active_heads & ORE_HEAD_BURSTS)) {
        const int nb = ORE_MIN(s->pass_n_bursts, ORE_MAX_PASS_BURSTS);
        out->n_bursts = nb;
        for (int i = 0; i < nb; ++i) {
            const ore_burst_kind k = (ore_burst_kind) s->pass_burst_kind[i];
            out->bursts[i].kind       = k;
            out->bursts[i].tag        = ore_burst_tag(k);
            out->bursts[i].confidence = s->pass_burst_conf[i];
            out->bursts[i].t0_ms      = s->pass_burst_t0_ms[i];
            out->bursts[i].t1_ms      = s->pass_burst_t1_ms[i];
        }
    }

    return ORE_OK;
}

ore_status ore_run_pass(ore_session * s, const float * samples, int n_samples, ore_pass_result * out) {
    if (!s || !s->m || !out) return ORE_ERR_INVALID;
    const ore_status rc = ore_run(s, samples, n_samples);
    if (rc != ORE_OK) return rc;
    return ore_session_last_pass(s, samples, n_samples, out);
}
