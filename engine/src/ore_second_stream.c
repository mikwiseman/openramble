// ore_second_stream.c - pause-segmented live streaming coordinator for ore_ear
// and ore_scribe. See include/ore_second_stream.h.
#include "ore_second_stream.h"
#include "ore_internal.h"

#include <limits.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

enum {
    SS_SR         = 16000,
    SS_FRAME      = 320,  // 20 ms energy frame
    SS_TROUGH_WIN = 640,  // 40 ms trough search window
};

struct ore_second_stream {
    ore_ear *                ear;
    ore_scribe *             scribe;
    char                     language[16];
    int                      has_language;
    ore_second_stream_config cfg;

    float * audio;
    int     audio_len;
    int     audio_cap;
    int     scan_pos;        // next sample index to inspect for energy
    int     speech_seen;     // nonzero once energy crossed speech threshold in current buffer
    int     consec_sil_ms;   // consecutive quiet milliseconds at buffer tail
    float   noise_floor;     // adaptive RMS estimate of quiet frames

    char *  text;
    size_t  text_len;
    size_t  text_cap;
    size_t  audio_start;
    size_t  text_end;

    ore_second_stream_stats stats;
};

void ore_second_stream_default_config(ore_second_stream_config * cfg, int is_scribe) {
    if (!cfg) return;
    cfg->live_threads   = 2;
    cfg->finish_threads = 4;
    cfg->silence_ms     = 240;
    cfg->min_segment_ms = 1200;
    cfg->max_segment_ms = is_scribe ? 2000 : 4500;
    cfg->overlap_ms     = 120;
    cfg->silence_rms    = 0.012f;
}

static ore_second_stream * open_common(const ore_second_stream_config * cfg, int is_scribe) {
    ore_second_stream * ss = (ore_second_stream *) calloc(1, sizeof(*ss));
    if (!ss) return NULL;
    if (cfg) {
        ss->cfg = *cfg;
    } else {
        ore_second_stream_default_config(&ss->cfg, is_scribe);
    }
    if (ss->cfg.live_threads < 1) ss->cfg.live_threads = 1;
    if (ss->cfg.silence_ms < 80) ss->cfg.silence_ms = 80;
    if (ss->cfg.silence_ms > 60000) ss->cfg.silence_ms = 60000;
    if (ss->cfg.min_segment_ms < 400) ss->cfg.min_segment_ms = 400;
    if (ss->cfg.min_segment_ms > 60000) ss->cfg.min_segment_ms = 60000;
    if (ss->cfg.max_segment_ms < ss->cfg.min_segment_ms) ss->cfg.max_segment_ms = ss->cfg.min_segment_ms;
    if (ss->cfg.max_segment_ms > 60000) ss->cfg.max_segment_ms = 60000;
    if (ss->cfg.overlap_ms < 0) ss->cfg.overlap_ms = 0;
    if (ss->cfg.overlap_ms > 400) ss->cfg.overlap_ms = 400;
    if (!isfinite(ss->cfg.silence_rms) || ss->cfg.silence_rms <= 0.0f) ss->cfg.silence_rms = 0.012f;
    ss->noise_floor = ss->cfg.silence_rms * 0.5f;
    return ss;
}

ore_second_stream * ore_second_stream_open_ear(ore_ear * ear, const ore_second_stream_config * cfg) {
    if (!ear) return NULL;
    ore_second_stream * ss = open_common(cfg, 0);
    if (!ss) return NULL;
    ss->ear = ear;
    return ss;
}

ore_second_stream * ore_second_stream_open_scribe(ore_scribe * scribe, const char * language,
                                                  const ore_second_stream_config * cfg) {
    if (!scribe) return NULL;
    ore_second_stream * ss = open_common(cfg, 1);
    if (!ss) return NULL;
    ss->scribe = scribe;
    if (language && language[0]) {
        const size_t n = strlen(language);
        const size_t m = n < sizeof(ss->language) - 1 ? n : sizeof(ss->language) - 1;
        memcpy(ss->language, language, m);
        ss->language[m]  = '\0';
        ss->has_language = 1;
    }
    return ss;
}

void ore_second_stream_close(ore_second_stream * ss) {
    if (!ss) return;
    free(ss->audio);
    free(ss->text);
    free(ss);
}

void ore_second_stream_reset(ore_second_stream * ss) {
    if (!ss) return;
    ss->audio_len     = 0;
    ss->scan_pos      = 0;
    ss->speech_seen   = 0;
    ss->consec_sil_ms = 0;
    ss->noise_floor   = ss->cfg.silence_rms * 0.5f;
    ss->text_len      = 0;
    ss->audio_start   = 0;
    ss->text_end      = 0;
    if (ss->text) ss->text[0] = '\0';
    memset(&ss->stats, 0, sizeof(ss->stats));
}

static float frame_rms(const float * p, int n) {
    double s = 0.0;
    for (int i = 0; i < n; ++i) s += (double) p[i] * (double) p[i];
    return n > 0 ? (float) sqrt(s / (double) n) : 0.0f;
}

static unsigned char lower_ascii(unsigned char c) {
    return (c >= 'A' && c <= 'Z') ? (unsigned char) (c - 'A' + 'a') : c;
}

static int eq_ci(const char * a, size_t la, const char * b, size_t lb) {
    if (la != lb) return 0;
    for (size_t i = 0; i < la; ++i) {
        if (lower_ascii((unsigned char) a[i]) != lower_ascii((unsigned char) b[i])) return 0;
    }
    return 1;
}

// Appends `piece` to `ss->text`, avoiding a duplicated single boundary word
// when `dedup_boundary` is set (forced energy-trough split with overlap).
static int append_text(ore_second_stream * ss, const char * piece, int dedup_boundary) {
    if (!piece) return 1;
    while (*piece == ' ') ++piece;
    size_t len = strlen(piece);
    while (len > 0 && piece[len - 1] == ' ') --len;
    if (len == 0) return 1;

    if (dedup_boundary && ss->text_len > 0) {
        // Last word of committed text vs first word of new piece.
        size_t p_end = ss->text_len;
        size_t p_beg = p_end;
        while (p_beg > 0 && ss->text[p_beg - 1] != ' ') --p_beg;
        size_t f_end = 0;
        while (f_end < len && piece[f_end] != ' ') ++f_end;
        if (eq_ci(ss->text + p_beg, p_end - p_beg, piece, f_end)) {
            piece += f_end;
            len -= f_end;
            while (len > 0 && *piece == ' ') {
                ++piece;
                --len;
            }
            if (len == 0) return 1;
        }
    }

    const size_t sep  = ss->text_len > 0 ? 1u : 0u;
    const size_t need = ss->text_len + sep + len + 1u;
    if (need > ss->text_cap) {
        size_t cap = ss->text_cap ? ss->text_cap * 2u : 256u;
        while (cap < need) cap *= 2u;
        char * p = (char *) realloc(ss->text, cap);
        if (!p) return 0;
        ss->text     = p;
        ss->text_cap = cap;
    }
    if (sep) ss->text[ss->text_len++] = ' ';
    memcpy(ss->text + ss->text_len, piece, len);
    ss->text_len += len;
    ss->text[ss->text_len] = '\0';
    return 1;
}

static ore_status run_segment(ore_second_stream * ss, const float * pcm, int n_samples, int threads,
                              const char * guess_hint, int is_finish, int dedup_boundary) {
    const double t0 = ore_now_ms();
    ore_status   st = ORE_OK;
    const char * out = "";
    if (ss->ear) {
        ore_ear_set_active_threads(ss->ear, threads);
        st = ore_ear_run(ss->ear, pcm, n_samples);
        if (st == ORE_OK) {
            out = ore_ear_text(ss->ear);
            if (is_finish) {
                ore_ear_timings tm;
                ore_ear_last_timings(ss->ear, &tm);
                ss->stats.keyup_sound_ms   = tm.sound_ms;
                ss->stats.keyup_encoder_ms = tm.encoder_ms;
                ss->stats.keyup_words_ms   = tm.words_ms;
            }
        }
    } else if (ss->scribe) {
        ore_scribe_set_active_threads(ss->scribe, threads);
        if (guess_hint && guess_hint[0]) ore_scribe_expect(ss->scribe, guess_hint);
        st = ore_scribe_run(ss->scribe, pcm, n_samples, ss->has_language ? ss->language : NULL);
        if (st == ORE_OK) {
            out = ore_scribe_text(ss->scribe);
            if (is_finish) {
                ore_scribe_timings tm;
                ore_scribe_last_timings(ss->scribe, &tm);
                ss->stats.keyup_sound_ms   = tm.sound_ms;
                ss->stats.keyup_encoder_ms = tm.encoder_ms;
                ss->stats.keyup_words_ms   = tm.words_ms;
            }
        }
    }
    const double dt = ore_now_ms() - t0;
    if (is_finish) {
        ss->stats.keyup_ms = dt;
    } else {
        ss->stats.live_compute_ms += dt;
    }
    if (st != ORE_OK) return st;
    const size_t before = ss->text_len;
    if (!append_text(ss, out, dedup_boundary)) return ORE_ERR_MEMORY;
    if (ss->text_len > before) ss->text_end = ss->audio_start + (size_t) n_samples;
    return ORE_OK;
}

// Finds the sample offset of the quietest 40 ms window inside [lo, hi).
static int find_energy_trough(const float * pcm, int lo, int hi) {
    if (hi <= lo + SS_TROUGH_WIN) return (lo + hi) / 2;
    int   best_pos = (lo + hi) / 2;
    float best_rms = 1e30f;
    for (int pos = lo; pos + SS_TROUGH_WIN <= hi; pos += SS_FRAME / 2) {
        const float r = frame_rms(pcm + pos, SS_TROUGH_WIN);
        if (r < best_rms) {
            best_rms = r;
            best_pos = pos + SS_TROUGH_WIN / 2;
        }
    }
    return best_pos;
}

static void shift_buffer(ore_second_stream * ss, int drop) {
    if (drop <= 0) return;
    ss->audio_start += (size_t) ORE_MIN(drop, ss->audio_len);
    if (drop >= ss->audio_len) {
        ss->audio_len = 0;
    } else {
        memmove(ss->audio, ss->audio + drop, (size_t) (ss->audio_len - drop) * sizeof(float));
        ss->audio_len -= drop;
    }
    ss->scan_pos      = 0;
    ss->speech_seen   = 0;
    ss->consec_sil_ms = 0;
}

ore_status ore_second_stream_push(ore_second_stream * ss, const float * samples, int n_samples,
                                  const char * guess_hint) {
    if (!ss || n_samples < 0 || (n_samples > 0 && !samples)) return ORE_ERR_INVALID;
    if (n_samples == 0) return ORE_OK;

    const int64_t need = (int64_t) ss->audio_len + (int64_t) n_samples;
    if (need > INT_MAX / 2) return ORE_ERR_MEMORY;
    if ((int) need > ss->audio_cap) {
        int64_t cap = ss->audio_cap ? (int64_t) ss->audio_cap * 2 : (int64_t) SS_SR * 4;
        while (cap < need) cap *= 2;
        if (cap > INT_MAX / 2) cap = need;
        float * p = (float *) realloc(ss->audio, (size_t) cap * sizeof(float));
        if (!p) return ORE_ERR_MEMORY;
        ss->audio     = p;
        ss->audio_cap = (int) cap;
    }
    memcpy(ss->audio + ss->audio_len, samples, (size_t) n_samples * sizeof(float));
    ss->audio_len += n_samples;

    const int min_samples     = (int) (((int64_t) ss->cfg.min_segment_ms * SS_SR) / 1000);
    const int max_samples     = (int) (((int64_t) ss->cfg.max_segment_ms * SS_SR) / 1000);
    const int overlap_samples = (int) (((int64_t) ss->cfg.overlap_ms * SS_SR) / 1000);

    // Inspect new 20 ms frames for speech/pause boundaries.
    for (;;) {
        while (ss->scan_pos + SS_FRAME <= ss->audio_len) {
            const float r   = frame_rms(ss->audio + ss->scan_pos, SS_FRAME);
            const float thr = ORE_MAX(ss->cfg.silence_rms, ss->noise_floor * 2.5f);
            if (r < thr) {
                ss->noise_floor = 0.95f * ss->noise_floor + 0.05f * r;
                if (ss->speech_seen) ss->consec_sil_ms += 20;
            } else {
                ss->speech_seen   = 1;
                ss->consec_sil_ms = 0;
            }
            ss->scan_pos += SS_FRAME;

            // Natural pause commit once we have at least min_segment_ms of audio.
            if (ss->speech_seen && ss->consec_sil_ms >= ss->cfg.silence_ms && ss->scan_pos >= min_samples) {
                const int sil_samples = (int) (((int64_t) ss->consec_sil_ms * SS_SR) / 1000);
                const int cut         = ss->scan_pos - sil_samples / 2;
                if (cut >= SS_FRAME * 2) {
                    const ore_status st = run_segment(ss, ss->audio, cut, ss->cfg.live_threads, guess_hint, 0, 0);
                    if (st != ORE_OK) return st;
                    ++ss->stats.segments_committed;
                    shift_buffer(ss, cut);
                    goto recheck;
                }
            }
        }

        // Forced energy-trough split if the speaker talks past max_segment_ms without a pause.
        if (ss->audio_len >= max_samples) {
            const int search_lo = ORE_MAX(min_samples / 2, max_samples - (800 * SS_SR) / 1000);
            const int search_hi = ORE_MAX(search_lo + SS_TROUGH_WIN, max_samples - overlap_samples);
            const int cut       = find_energy_trough(ss->audio, search_lo, ORE_MIN(search_hi, ss->audio_len));
            const ore_status st = run_segment(ss, ss->audio, cut, ss->cfg.live_threads, guess_hint, 0, 1);
            if (st != ORE_OK) return st;
            ++ss->stats.segments_committed;
            const int drop = cut > overlap_samples ? cut - overlap_samples : cut;
            shift_buffer(ss, drop);
            goto recheck;
        }
        break;
    recheck:;
    }
    return ORE_OK;
}

ore_status ore_second_stream_finish(ore_second_stream * ss, const char * tail_guess_hint) {
    if (!ss) return ORE_ERR_INVALID;
    ss->stats.tail_samples = ss->audio_len;
    if (ss->audio_len <= 0) {
        ss->stats.keyup_ms = 0.0;
        return ORE_OK;
    }
    const int        burst = ss->cfg.finish_threads;
    const ore_status st    = run_segment(ss, ss->audio, ss->audio_len, burst, tail_guess_hint, 1, 1);
    // Restore throttled live thread count for the next utterance.
    if (ss->ear) ore_ear_set_active_threads(ss->ear, ss->cfg.live_threads);
    if (ss->scribe) ore_scribe_set_active_threads(ss->scribe, ss->cfg.live_threads);
    shift_buffer(ss, ss->audio_len);
    return st;
}

const char * ore_second_stream_text(const ore_second_stream * ss) { return ss && ss->text ? ss->text : ""; }

size_t ore_second_stream_text_end(const ore_second_stream * ss) { return ss ? ss->text_end : 0; }

void ore_second_stream_stats_get(const ore_second_stream * ss, ore_second_stream_stats * out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    if (ss) *out = ss->stats;
}
