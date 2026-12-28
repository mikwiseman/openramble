// ore_team.c - Unified multi-model dictation coordinator (exact pipelining +
// safe neural-VAD pause-reset read-ahead).
#include "../include/ore_team.h"
#include "ore_internal.h"

#include <ctype.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if !defined(_WIN32)
#include <pthread.h>
#define ORE_TEAM_PTHREADS 1
#else
#define ORE_TEAM_PTHREADS 0
#endif

enum { ORE_TEAM_MAX_CLAUSES = 32, ORE_TEAM_FRAME_SAMP = 1280 };

typedef struct {
    char * text;
    float  begin;
    float  end;
    float  certainty;
} team_ear_word;

struct ore_team {
    ore_session *    voice;
    ore_scribe *     scribe;
    ore_ear *        ear;
    ore_team_config  cfg;
    ore_team_timings timings;
    // Optional Voice Lock conditioning shared across Voice 5.1 and taught Ear.
    int              has_owner;
    float            owner_emb[ORE_SPEAKER_DIM];
    float *          owner_fddt;
    int              owner_fddt_T;
    int              owner_fddt_cap;
    // Safe pause-reset read-ahead state (mode ORE_TEAM_PAUSE_READAHEAD, 0 MB GPU KV).
    int              clause_start;
    int              scan_frame;      // next global 80 ms frame index to inspect for energy
    int              quiet_start_f;   // global frame index where current quiet run began
    int              quiet_run;       // consecutive quiet 80 ms frames seen so far
    int              speech_after;    // consecutive speech frames after a >=min_pf quiet run
    int              pause_end_f;     // global frame index where quiet run ended
    float            peak_rms;        // adaptive speech RMS envelope
    int              n_comm;
    int              comm_start[ORE_TEAM_MAX_CLAUSES];
    int              comm_ear_n[ORE_TEAM_MAX_CLAUSES];
    char *           comm_voice[ORE_TEAM_MAX_CLAUSES];
    char *           comm_second[ORE_TEAM_MAX_CLAUSES];
    char             comm_lang[16];
    team_ear_word *  ear_words;
    int              ear_words_len;
    int              ear_words_cap;
    char *           out_voice;
    size_t           out_voice_cap;
    char *           out_second;
    size_t           out_second_cap;
    int              use_out_buf;
};

static void clear_ear_words(ore_team * t) {
    for (int i = 0; i < t->ear_words_len; ++i) free(t->ear_words[i].text);
    t->ear_words_len = 0;
}

static void pop_ear_words(ore_team * t, int n) {
    if (n <= 0) return;
    if (n > t->ear_words_len) n = t->ear_words_len;
    for (int i = t->ear_words_len - n; i < t->ear_words_len; ++i) free(t->ear_words[i].text);
    t->ear_words_len -= n;
}

static void clear_clauses(ore_team * t) {
    for (int i = 0; i < t->n_comm; ++i) {
        free(t->comm_voice[i]);
        free(t->comm_second[i]);
        t->comm_voice[i]  = NULL;
        t->comm_second[i] = NULL;
        t->comm_ear_n[i]  = 0;
    }
    clear_ear_words(t);
    t->n_comm        = 0;
    t->clause_start  = 0;
    t->scan_frame    = 0;
    t->quiet_start_f = 0;
    t->quiet_run     = 0;
    t->speech_after  = 0;
    t->pause_end_f   = 0;
    t->peak_rms      = 0.0f;
    t->use_out_buf   = 0;
    t->comm_lang[0]  = 0;
    if (t->out_voice) t->out_voice[0] = 0;
    if (t->out_second) t->out_second[0] = 0;
}

static char * dup_str(const char * s) {
    if (!s) s = "";
    const size_t n = strlen(s) + 1;
    char *       p = (char *) malloc(n);
    if (p) memcpy(p, s, n);
    return p;
}

static int ensure_str(char ** buf, size_t * cap, size_t need) {
    if (need <= *cap && *buf) return 1;
    size_t nc = *cap ? *cap * 2 : 1024;
    while (nc < need) nc *= 2;
    char * p = (char *) realloc(*buf, nc);
    if (!p) return 0;
    *buf = p;
    *cap = nc;
    return 1;
}

static int append_clause_text(char ** buf, size_t * cap, const char * src) {
    if (!src || !src[0]) {
        if (!*buf && !ensure_str(buf, cap, 16)) return 0;
        if (!*buf) return 0;
        return 1;
    }
    const size_t cur = *buf ? strlen(*buf) : 0;
    const size_t add = strlen(src);
    const size_t sep = cur > 0 ? 1 : 0;
    if (!ensure_str(buf, cap, cur + sep + add + 1)) return 0;
    if (sep) (*buf)[cur] = ' ';
    memcpy(*buf + cur + sep, src, add + 1);
    return 1;
}

static int ends_sentence(const char * s) {
    if (!s) return 0;
    size_t l = strlen(s);
    while (l > 0 && isspace((unsigned char) s[l - 1])) --l;
    if (l == 0) return 0;
    const char c = s[l - 1];
    return c == '.' || c == '?' || c == '!';
}

static int append_ear_words(ore_team * t, int sample_offset, int * out_added) {
    if (out_added) *out_added = 0;
    if (!t->ear) return 1;
    const int   nw    = ore_ear_word_count(t->ear);
    const float shift = (float) sample_offset / 16000.0f;
    if (nw <= 0) return 1;
    if (t->ear_words_len + nw > t->ear_words_cap) {
        int nc = t->ear_words_cap ? t->ear_words_cap * 2 : 64;
        while (nc < t->ear_words_len + nw) nc *= 2;
        team_ear_word * p = (team_ear_word *) realloc(t->ear_words, (size_t) nc * sizeof(*p));
        if (!p) return 0;
        t->ear_words     = p;
        t->ear_words_cap = nc;
    }
    int added = 0;
    for (int i = 0; i < nw; ++i) {
        ore_ear_word w;
        if (!ore_ear_word_at(t->ear, i, &w) || !w.text) continue;
        char * copy = dup_str(w.text);
        if (!copy) {
            pop_ear_words(t, added);
            return 0;
        }
        t->ear_words[t->ear_words_len++] = (team_ear_word) { copy, w.begin + shift, w.end + shift, w.certainty };
        ++added;
    }
    if (out_added) *out_added = added;
    return 1;
}

static int starts_lower(const char * s) {
    if (!s) return 0;
    const unsigned char * p = (const unsigned char *) s;
    for (;;) {
        if (!*p) return 0;
        if (isspace(*p) || *p == '"' || *p == '\'' || *p == '(' || *p == '-') {
            ++p;
            continue;
        }
        if (p[0] == 0xC2 && p[1] == 0xAB) { p += 2; continue; }                // «
        if (p[0] == 0xE2 && p[1] == 0x80 && p[2] == 0x94) { p += 3; continue; } // —
        break;
    }
    if (islower(*p)) return 1;
    // UTF-8 Cyrillic lowercase: а..п (D0 B0..BF), р..я (D1 80..8F), ё (D1 91)
    if (p[0] == 0xD0 && p[1] >= 0xB0 && p[1] <= 0xBF) return 1;
    if (p[0] == 0xD1 && ((p[1] >= 0x80 && p[1] <= 0x8F) || p[1] == 0x91)) return 1;
    return 0;
}

static int is_tiny_fragment(const char * s) {
    if (!s) return 1;
    int                   tokens = 0, max_alnum = 0;
    const unsigned char * p = (const unsigned char *) s;
    while (*p) {
        while (*p && isspace(*p)) ++p;
        if (!*p) break;
        int al = 0;
        while (*p && !isspace(*p)) {
            if (*p < 0x80) {
                if (isalnum(*p)) ++al;
                ++p;
            } else if ((p[0] == 0xD0 || p[0] == 0xD1) && (p[1] & 0xC0) == 0x80) {
                ++al;
                p += 2;
            } else {
                // Skip other UTF-8 sequence (punctuation or non-Cyrillic letters).
                int n = (p[0] < 0xE0) ? 2 : (p[0] < 0xF0) ? 3 : 4;
                if (p[0] >= 0xC2 && p[0] <= 0xDF && !(p[0] == 0xC2 && (p[1] == 0xAB || p[1] == 0xBB))) ++al;
                for (int k = 0; k < n && *p; ++k) ++p;
            }
        }
        if (al > 0) {
            ++tokens;
            if (al > max_alnum) max_alnum = al;
        }
    }
    return tokens < 2 || max_alnum <= 1;
}

void ore_team_config_default(ore_team_config * cfg, ore_team_mode mode) {
    if (!cfg) return;
    memset(cfg, 0, sizeof(*cfg));
    cfg->mode              = mode;
    cfg->pause_vad_thresh  = 0.15f;  // neural-VAD silence threshold
    cfg->pause_min_frames  = 6;      // 480 ms silence pause (6 * 80 ms)
    cfg->pause_trim_margin = 1;      // keep 80 ms silence margin on each side of cut
    cfg->pause_safe_gate   = 1;      // require terminal .?! on prefix & re-read uncertain tail
    cfg->pause_language    = "en";
}

ore_team * ore_team_open(ore_session * voice, ore_scribe * scribe, ore_ear * ear, const ore_team_config * cfg) {
    if (!voice) return NULL;
    ore_team * t = (ore_team *) calloc(1, sizeof(*t));
    if (!t) return NULL;
    t->voice  = voice;
    t->scribe = scribe;
    t->ear    = ear;
    if (cfg) {
        t->cfg = *cfg;
    } else {
        ore_team_config_default(&t->cfg, ORE_TEAM_WHOLE_PIPELINED);
    }
    return t;
}

void ore_team_close(ore_team * t) {
    if (!t) return;
    clear_clauses(t);
    free(t->ear_words);
    free(t->owner_fddt);
    free(t->out_voice);
    free(t->out_second);
    free(t);
}

void ore_team_set_config(ore_team * t, const ore_team_config * cfg) {
    if (t && cfg) t->cfg = *cfg;
}

void ore_team_reset(ore_team * t) {
    if (!t) return;
    memset(&t->timings, 0, sizeof(t->timings));
    clear_clauses(t);
    ore_session_reset_mel(t->voice);
}

ore_status ore_team_set_speaker_cond(ore_team * t, const float * emb256, const float * fddt_4xT, int T) {
    if (!t) return ORE_ERR_INVALID;
    if (emb256 == NULL) {
        t->has_owner    = 0;
        t->owner_fddt_T = 0;
        memset(t->owner_emb, 0, sizeof(t->owner_emb));
        (void) ore_session_set_speaker_cond(t->voice, NULL, NULL, 0);
        if (t->ear) (void) ore_ear_set_speaker_cond(t->ear, NULL, NULL, 0);
        if (t->scribe) (void) ore_scribe_set_speaker_cond(t->scribe, NULL, NULL, 0);
        return ORE_OK;
    }
    if (T < 0 || T > (1 << 20) || (T > 0 && !fddt_4xT)) return ORE_ERR_INVALID;
    double norm2 = 0.0;
    for (int i = 0; i < ORE_SPEAKER_DIM; ++i) {
        if (!isfinite(emb256[i])) return ORE_ERR_INVALID;
        norm2 += (double) emb256[i] * (double) emb256[i];
    }
    if (!isfinite(norm2)) return ORE_ERR_INVALID;
    if (norm2 <= 1e-12) {
        t->has_owner    = 0;
        t->owner_fddt_T = 0;
        memset(t->owner_emb, 0, sizeof(t->owner_emb));
        (void) ore_session_set_speaker_cond(t->voice, NULL, NULL, 0);
        if (t->ear) (void) ore_ear_set_speaker_cond(t->ear, NULL, NULL, 0);
        if (t->scribe) (void) ore_scribe_set_speaker_cond(t->scribe, NULL, NULL, 0);
        return ORE_OK;
    }
    const size_t n_fddt = (size_t) T * (size_t) ORE_SPEAKER_FDDT_DIM;
    for (size_t i = 0; i < n_fddt; ++i) {
        if (!isfinite(fddt_4xT[i])) return ORE_ERR_INVALID;
    }
    if (T > t->owner_fddt_cap) {
        int nc = t->owner_fddt_cap ? t->owner_fddt_cap * 2 : 256;
        while (nc < T) nc *= 2;
        float * p = (float *) realloc(t->owner_fddt, (size_t) nc * (size_t) ORE_SPEAKER_FDDT_DIM * sizeof(float));
        if (!p) return ORE_ERR_MEMORY;
        t->owner_fddt     = p;
        t->owner_fddt_cap = nc;
    }
    if (n_fddt > 0) memcpy(t->owner_fddt, fddt_4xT, n_fddt * sizeof(float));
    memcpy(t->owner_emb, emb256, sizeof(t->owner_emb));
    t->owner_fddt_T = T;
    t->has_owner    = 1;

    const ore_status vst = (ore_status) ore_session_set_speaker_cond(t->voice, t->owner_emb, T > 0 ? t->owner_fddt : NULL, T);
    if (vst != ORE_OK) return vst;
    if (t->ear) {
        const ore_status est = ore_ear_set_speaker_cond(t->ear, t->owner_emb, T > 0 ? t->owner_fddt : NULL, T);
        if (est != ORE_OK) return est;
    }
    if (t->scribe) {
        const ore_status sst = ore_scribe_set_speaker_cond(t->scribe, t->owner_emb, T > 0 ? t->owner_fddt : NULL, T);
        if (sst != ORE_OK) return sst;
    }
    return ORE_OK;
}

static ore_status apply_speaker_cond_for_offset(ore_team * t, int sample_offset) {
    if (!t->has_owner) return ORE_OK;
    const float * fptr = NULL;
    int           fT   = 0;
    if (t->owner_fddt_T > 0 && t->owner_fddt) {
        int row = sample_offset / ORE_SPEAKER_STEP_SAMPLES;
        if (row < 0) row = 0;
        if (row >= t->owner_fddt_T) row = t->owner_fddt_T - 1;
        fptr = t->owner_fddt + (size_t) row * (size_t) ORE_SPEAKER_FDDT_DIM;
        fT   = t->owner_fddt_T - row;
    }
    const ore_status vst = (ore_status) ore_session_set_speaker_cond(t->voice, t->owner_emb, fptr, fT);
    if (vst != ORE_OK) return vst;
    if (t->ear) {
        const ore_status est = ore_ear_set_speaker_cond(t->ear, t->owner_emb, fptr, fT);
        if (est != ORE_OK) return est;
    }
    if (t->scribe) {
        const ore_status sst = ore_scribe_set_speaker_cond(t->scribe, t->owner_emb, fptr, fT);
        if (sst != ORE_OK) return sst;
    }
    return ORE_OK;
}

#if ORE_TEAM_PTHREADS
typedef struct {
    ore_session * voice;
    ore_status    status;
    double        elapsed_ms;
} voice_dec_job;

static void * run_voice_decode_thread(void * arg) {
    voice_dec_job * j  = (voice_dec_job *) arg;
    const double    t0 = ore_now_ms();
    j->status          = ore_session_decode_loaded(j->voice);
    j->elapsed_ms      = ore_now_ms() - t0;
    return NULL;
}

typedef struct {
    ore_scribe *  scribe;
    ore_ear *     ear;
    const float * samples;
    int           n_samples;
    const char *  language;
    ore_status    status;
} second_concurrent_job;

static void * run_second_concurrent_thread(void * arg) {
    second_concurrent_job * j = (second_concurrent_job *) arg;
    if (j->scribe) {
        j->status = ore_scribe_run(j->scribe, j->samples, j->n_samples, j->language);
    } else if (j->ear) {
        j->status = ore_ear_run(j->ear, j->samples, j->n_samples);
    } else {
        j->status = ORE_OK;
    }
    return NULL;
}
#endif

static void record_scribe_stats(ore_team * t) {
    if (!t->scribe) return;
    ore_scribe_timings st;
    ore_scribe_last_timings(t->scribe, &st);
    t->timings.second_enc_ms = st.sound_ms + st.encoder_ms;
    t->timings.second_dec_ms = st.words_ms;
    t->timings.scribe_pieces = st.pieces;
    t->timings.scribe_rounds = st.rounds;
}

static void record_ear_stats(ore_team * t) {
    if (!t->ear) return;
    ore_ear_timings et;
    ore_ear_last_timings(t->ear, &et);
    t->timings.second_enc_ms = et.sound_ms + et.encoder_ms;
    t->timings.second_dec_ms = et.words_ms;
}

static int has_spoken_word(const char * s) {
    if (!s) return 0;
    for (; *s; ++s) {
        if (!isspace((unsigned char) *s)) return 1;
    }
    return 0;
}

static const char * raw_second_text(const ore_team * t) {
    if (!t) return "";
    if (t->scribe) return ore_scribe_text(t->scribe);
    if (t->ear) return ore_ear_text(t->ear);
    return "";
}

// Runs exact whole-clip pipelined execution on one single-segment clip.
// Falls back to ore_run() when the clip exceeds single-segment VAD limits.
static ore_status run_pipelined_segment(ore_team * t, const float * samples, int n_samples, int sample_offset,
                                        const char * language) {
    ore_status cond_st = apply_speaker_cond_for_offset(t, sample_offset);
    if (cond_st != ORE_OK) return cond_st;

    if (ore_needs_segments(t->voice->m, n_samples)) {
        ore_status st = ore_run(t->voice, samples, n_samples);
        if (st != ORE_OK) return st;
        ore_timings vt;
        ore_last_timings(t->voice, &vt);
        t->timings.mel_ms       = vt.mel_ms;
        t->timings.voice_enc_ms = vt.encode_ms;
        t->timings.voice_dec_ms = vt.decode_ms;
        if (t->scribe) {
            const char * vt_txt = ore_text(t->voice);
            ore_scribe_expect(t->scribe, vt_txt);
            ore_scribe_must_speak(t->scribe, has_spoken_word(vt_txt));
            int           n_mels = 0, n_frames = 0, n_samp_m = 0;
            const float * mel    = ore_session_last_mel(t->voice, &n_mels, &n_frames, &n_samp_m);
            if (mel && n_mels == 128 && n_frames >= 3 && n_samp_m == n_samples) {
                st = ore_scribe_run_mel(t->scribe, mel, n_mels, n_frames, n_samples, language);
            } else {
                st = ore_scribe_run(t->scribe, samples, n_samples, language);
            }
            record_scribe_stats(t);
        } else if (t->ear) {
            st = ore_ear_run(t->ear, samples, n_samples);
            record_ear_stats(t);
        }
        return st;
    }

    const double t_seg0 = ore_now_ms();
    ore_status   st     = ore_session_encode_only(t->voice, samples, n_samples);
    if (st != ORE_OK) return st;

    ore_timings vt;
    ore_last_timings(t->voice, &vt);
    t->timings.mel_ms       = vt.mel_ms;
    t->timings.voice_enc_ms = vt.encode_ms;
    t->timings.total_frames = t->voice->enc_loaded_T;

    int           n_mels = 0, n_frames = 0, n_samp_m = 0;
    const float * mel     = ore_session_last_mel(t->voice, &n_mels, &n_frames, &n_samp_m);
    const int     use_mel = (t->scribe && mel && n_mels == 128 && n_frames >= 3 && n_samp_m == n_samples);

    ore_status dec_st = ORE_OK;
    ore_status sec_st = ORE_OK;
#if ORE_TEAM_PTHREADS
    if (t->scribe || t->ear) {
        voice_dec_job dj = { t->voice, ORE_OK, 0.0 };
        pthread_t     th;
        const int     spawned = pthread_create(&th, NULL, run_voice_decode_thread, &dj) == 0;
        if (t->scribe) {
            if (use_mel) {
                sec_st = ore_scribe_encode_mel(t->scribe, mel, n_mels, n_frames, n_samples);
            } else {
                sec_st = ore_scribe_run(t->scribe, samples, n_samples, language);
            }
        } else if (t->ear) {
            sec_st = ore_ear_run(t->ear, samples, n_samples);
        }
        if (spawned) {
            pthread_join(th, NULL);
            dec_st                  = dj.status;
            t->timings.voice_dec_ms = dj.elapsed_ms;
        } else {
            const double td0        = ore_now_ms();
            dec_st                  = ore_session_decode_loaded(t->voice);
            t->timings.voice_dec_ms = ore_now_ms() - td0;
        }
    } else
#endif
    {
        const double td0        = ore_now_ms();
        dec_st                  = ore_session_decode_loaded(t->voice);
        t->timings.voice_dec_ms = ore_now_ms() - td0;
        if (dec_st == ORE_OK && t->scribe) {
            sec_st = use_mel ? ore_scribe_encode_mel(t->scribe, mel, n_mels, n_frames, n_samples)
                             : ore_scribe_run(t->scribe, samples, n_samples, language);
        } else if (dec_st == ORE_OK && t->ear) {
            sec_st = ore_ear_run(t->ear, samples, n_samples);
        }
    }
    if (dec_st != ORE_OK) return dec_st;
    if (sec_st != ORE_OK) return sec_st;

    // Preserve Voice 5.1's listen_again pass identically to ore_run() after GPU overlap.
    st = ore_session_listen_again_loaded(t->voice, samples, n_samples, ore_now_ms() - t_seg0);
    if (st != ORE_OK) return st;

    if (use_mel) {
        const char * vt = ore_text(t->voice);
        ore_scribe_expect(t->scribe, vt);
        ore_scribe_must_speak(t->scribe, has_spoken_word(vt));
        st = ore_scribe_decode(t->scribe, language);
        if (st != ORE_OK) return st;
    } else if (t->scribe && !ore_scribe_text(t->scribe)[0] && has_spoken_word(ore_text(t->voice))) {
        const char * vt = ore_text(t->voice);
        ore_scribe_expect(t->scribe, vt);
        ore_scribe_must_speak(t->scribe, 1);
        st = ore_scribe_decode(t->scribe, language);
        if (st != ORE_OK) return st;
    }
    record_scribe_stats(t);
    record_ear_stats(t);
    return ORE_OK;
}

static float frame_rms(const float * x) {
    double e = 0.0;
    for (int i = 0; i < ORE_TEAM_FRAME_SAMP; i += 4) e += (double) x[i] * (double) x[i];
    return (float) sqrt(e / (ORE_TEAM_FRAME_SAMP / 4));
}

static ore_status feed_pause_readahead(ore_team * t, const float * samples, int n_samples) {
    if (t->clause_start > n_samples) clear_clauses(t);
    ore_status st = ore_session_feed_audio(t->voice, samples + t->clause_start, n_samples - t->clause_start);
    if (st != ORE_OK) return st;

    const int    min_pf   = t->cfg.pause_min_frames > 0 ? t->cfg.pause_min_frames : 6;
    const float  vad_th   = t->cfg.pause_vad_thresh > 0.0f ? t->cfg.pause_vad_thresh : 0.15f;
    const int    margin   = t->cfg.pause_trim_margin >= 0 ? t->cfg.pause_trim_margin : 1;
    const int    safe_g   = t->cfg.pause_safe_gate != 0;
    const int    min_cl_f = 25;  // >= 2.0 s active clause before splitting
    const char * lang     = (t->cfg.pause_language && t->cfg.pause_language[0]) ? t->cfg.pause_language : "en";
    int          total_f  = n_samples / ORE_TEAM_FRAME_SAMP;
    if (t->has_owner && t->owner_fddt_T > 0 && t->owner_fddt_T < total_f) {
        total_f = t->owner_fddt_T;  // never commit a pause clause past the Lock numbers ready so far
    }

    while (t->scan_frame < total_f && t->n_comm < ORE_TEAM_MAX_CLAUSES) {
        const int   f   = t->scan_frame++;
        const float rms = frame_rms(samples + (size_t) f * ORE_TEAM_FRAME_SAMP);
        if (rms > t->peak_rms) t->peak_rms = rms;
        else t->peak_rms = 0.965f * t->peak_rms + 0.035f * rms;
        const float q_th = ORE_MAX(1e-6f, 0.15f * t->peak_rms);

        if (rms < q_th) {
            if (t->quiet_run == 0 || t->speech_after > 0) {
                t->quiet_start_f = f;
                t->quiet_run     = 1;
                t->speech_after  = 0;
            } else {
                ++t->quiet_run;
            }
            continue;
        }

        if (t->quiet_run < min_pf) {
            t->quiet_run    = 0;
            t->speech_after = 0;
            continue;
        }
        if (t->speech_after == 0) t->pause_end_f = f;
        ++t->speech_after;
        if (t->speech_after < 2) continue;

        const int cand_start = t->quiet_start_f;
        const int cand_end   = t->pause_end_f;
        t->quiet_run         = 0;
        t->speech_after      = 0;

        const int clause_f0 = t->clause_start / ORE_TEAM_FRAME_SAMP;
        const int cand_mid  = cand_start + (cand_end - cand_start) / 2;
        if (cand_mid - clause_f0 < min_cl_f) continue;

        // Verify pause with Voice 5.1's neural VAD on a bounded <= 5.0 s window
        // around the candidate gap so CPU pre-encode scratch stays < 6 MB.
        int win_f0 = cand_start - 36;
        if (win_f0 < clause_f0) win_f0 = clause_f0;
        int win_f1 = cand_end + 8;
        if (win_f1 > total_f) win_f1 = total_f;
        if (win_f1 - win_f0 > 64) win_f0 = win_f1 - 64;
        const int win_s0 = win_f0 * ORE_TEAM_FRAME_SAMP;
        const int win_n  = (win_f1 - win_f0) * ORE_TEAM_FRAME_SAMP;
        const int max_vf = (win_f1 - win_f0) + 8;
        float     vad[80];
        int       n_vad = 0;

        if (ore_model_has_vad(t->voice->m)) {
            st = ore_session_vad_probs(t->voice, samples + win_s0, win_n, vad, max_vf < 80 ? max_vf : 80, &n_vad);
            if (st != ORE_OK) return st;
        } else {
            n_vad = win_f1 - win_f0;
            if (n_vad > 80) n_vad = 80;
            for (int k = 0; k < n_vad; ++k) {
                vad[k] = (frame_rms(samples + (size_t) (win_f0 + k) * ORE_TEAM_FRAME_SAMP) >= q_th) ? 1.0f : 0.0f;
            }
        }

        int best_s = 0, best_e = 0, best_len = 0, run = 0, rs = 0;
        for (int k = 0; k < n_vad; ++k) {
            if (vad[k] < vad_th) {
                if (run == 0) rs = k;
                ++run;
            } else {
                if (run > best_len) { best_len = run; best_s = rs; best_e = k; }
                run = 0;
            }
        }
        if (best_len < min_pf) continue;

        const int p_start = win_f0 + best_s;
        const int p_end   = win_f0 + best_e;
        const int mid     = p_start + (p_end - p_start) / 2;
        if (mid - clause_f0 < min_cl_f) continue;

        int ef = p_start + margin;
        int sf = p_end - margin;
        if (ef > mid) ef = mid;
        if (sf < mid) sf = mid;
        const int seg_end    = ef * ORE_TEAM_FRAME_SAMP;
        const int next_start = sf * ORE_TEAM_FRAME_SAMP;
        if (seg_end - t->clause_start < 16000 || next_start >= n_samples) continue;

        ore_session_reset_mel(t->voice);
        st = run_pipelined_segment(t, samples + t->clause_start, seg_end - t->clause_start, t->clause_start, lang);
        if (st != ORE_OK) return st;

        const char * vt      = ore_text(t->voice);
        const char * stxt    = raw_second_text(t);
        const int    ok_seam = !safe_g || (ends_sentence(vt) && (!t->scribe || ends_sentence(stxt)) &&
                                           (!t->ear || ends_sentence(stxt)));
        if (ok_seam) {
            t->comm_start[t->n_comm]  = t->clause_start;
            t->comm_voice[t->n_comm]  = dup_str(vt);
            t->comm_second[t->n_comm] = dup_str(stxt);
            if (!t->comm_voice[t->n_comm] || !t->comm_second[t->n_comm]) return ORE_ERR_MEMORY;
            int added_ew = 0;
            if (!append_ear_words(t, t->clause_start, &added_ew)) return ORE_ERR_MEMORY;
            t->comm_ear_n[t->n_comm] = added_ew;
            snprintf(t->comm_lang, sizeof(t->comm_lang), "%s", lang);
            ++t->n_comm;
            t->clause_start = next_start;
            t->peak_rms     = 0.0f;
        }
        ore_session_reset_mel(t->voice);
        st = ore_session_feed_audio(t->voice, samples + t->clause_start, n_samples - t->clause_start);
        if (st != ORE_OK) return st;
    }
    return ORE_OK;
}

ore_status ore_team_feed(ore_team * t, const float * samples, int n_samples) {
    if (!t || n_samples < 0 || (!samples && n_samples > 0)) return ORE_ERR_INVALID;
    if (n_samples == 0) return ORE_OK;
    if (t->cfg.mode == ORE_TEAM_IN_TURN || t->cfg.mode == ORE_TEAM_AT_ONCE) return ORE_OK;
    if (t->cfg.mode == ORE_TEAM_PAUSE_READAHEAD) return feed_pause_readahead(t, samples, n_samples);
    return ore_session_feed_audio(t->voice, samples, n_samples);
}

ore_status ore_team_finish(ore_team * t, const float * samples, int n_samples, const char * language) {
    if (!t || (!samples && n_samples > 0) || n_samples < 0) return ORE_ERR_INVALID;
    memset(&t->timings, 0, sizeof(t->timings));
    t->use_out_buf = 0;
    const double t_start = ore_now_ms();
    ore_status   st      = ORE_OK;

    if (t->cfg.mode == ORE_TEAM_IN_TURN) {
        st = apply_speaker_cond_for_offset(t, 0);
        if (st != ORE_OK) return st;
        st = ore_run(t->voice, samples, n_samples);
        if (st != ORE_OK) return st;
        ore_timings vt;
        ore_last_timings(t->voice, &vt);
        t->timings.mel_ms       = vt.mel_ms;
        t->timings.voice_enc_ms = vt.encode_ms;
        t->timings.voice_dec_ms = vt.decode_ms;
        if (t->scribe) {
            const char * vt_txt = ore_text(t->voice);
            ore_scribe_expect(t->scribe, vt_txt);
            ore_scribe_must_speak(t->scribe, has_spoken_word(vt_txt));
            int           n_mels = 0, n_frames = 0, n_samp_m = 0;
            const float * mel    = ore_session_last_mel(t->voice, &n_mels, &n_frames, &n_samp_m);
            if (mel && n_mels == 128 && n_frames >= 3 && n_samp_m == n_samples) {
                st = ore_scribe_run_mel(t->scribe, mel, n_mels, n_frames, n_samples, language);
            } else {
                st = ore_scribe_run(t->scribe, samples, n_samples, language);
            }
            record_scribe_stats(t);
        } else if (t->ear) {
            st = ore_ear_run(t->ear, samples, n_samples);
            record_ear_stats(t);
        }
        t->timings.total_ms = ore_now_ms() - t_start;
        return st;
    }

    if (t->cfg.mode == ORE_TEAM_AT_ONCE) {
        st = apply_speaker_cond_for_offset(t, 0);
        if (st != ORE_OK) return st;
#if ORE_TEAM_PTHREADS
        second_concurrent_job sj = { t->scribe, t->ear, samples, n_samples, language, ORE_OK };
        pthread_t             th;
        const int spawned = (t->scribe || t->ear) && pthread_create(&th, NULL, run_second_concurrent_thread, &sj) == 0;
        st = ore_run(t->voice, samples, n_samples);
        if (spawned) pthread_join(th, NULL);
        else if (t->scribe) sj.status = ore_scribe_run(t->scribe, samples, n_samples, language);
        else if (t->ear) sj.status = ore_ear_run(t->ear, samples, n_samples);
        if (st == ORE_OK) st = sj.status;
#else
        st = ore_run(t->voice, samples, n_samples);
        if (st == ORE_OK && t->scribe) st = ore_scribe_run(t->scribe, samples, n_samples, language);
        else if (st == ORE_OK && t->ear) st = ore_ear_run(t->ear, samples, n_samples);
#endif
        ore_timings vt;
        ore_last_timings(t->voice, &vt);
        t->timings.mel_ms       = vt.mel_ms;
        t->timings.voice_enc_ms = vt.encode_ms;
        t->timings.voice_dec_ms = vt.decode_ms;
        record_scribe_stats(t);
        record_ear_stats(t);
        t->timings.total_ms = ore_now_ms() - t_start;
        return st;
    }

    if (t->cfg.mode == ORE_TEAM_PAUSE_READAHEAD) {
        if (t->n_comm > 0 && t->scribe && language && t->comm_lang[0] && strcmp(language, t->comm_lang) != 0) {
            clear_clauses(t);
            ore_session_reset_mel(t->voice);
        }
        if (t->clause_start > n_samples) clear_clauses(t);

        const int tail_n = n_samples - t->clause_start;
        st = run_pipelined_segment(t, samples + t->clause_start, tail_n, t->clause_start, language);
        if (st != ORE_OK) return st;

        int reread = 0;
        if (t->cfg.pause_safe_gate && t->n_comm > 0) {
            const char * tv = ore_text(t->voice);
            const char * ts = raw_second_text(t);
            if (starts_lower(tv) || ((t->scribe || t->ear) && starts_lower(ts)) ||
                is_tiny_fragment(tv) || ((t->scribe || t->ear) && is_tiny_fragment(ts))) {
                --t->n_comm;
                free(t->comm_voice[t->n_comm]);
                free(t->comm_second[t->n_comm]);
                t->comm_voice[t->n_comm]  = NULL;
                t->comm_second[t->n_comm] = NULL;
                pop_ear_words(t, t->comm_ear_n[t->n_comm]);
                t->comm_ear_n[t->n_comm]  = 0;
                t->clause_start           = t->comm_start[t->n_comm];
                ore_session_reset_mel(t->voice);
                st = run_pipelined_segment(t, samples + t->clause_start, n_samples - t->clause_start,
                                           t->clause_start, language);
                if (st != ORE_OK) return st;
                reread = 1;
            }
        }

        if (t->out_voice) t->out_voice[0] = 0;
        if (t->out_second) t->out_second[0] = 0;
        for (int i = 0; i < t->n_comm; ++i) {
            if (!append_clause_text(&t->out_voice, &t->out_voice_cap, t->comm_voice[i]) ||
                !append_clause_text(&t->out_second, &t->out_second_cap, t->comm_second[i])) {
                return ORE_ERR_MEMORY;
            }
        }
        if (!append_clause_text(&t->out_voice, &t->out_voice_cap, ore_text(t->voice)) ||
            !append_clause_text(&t->out_second, &t->out_second_cap, raw_second_text(t))) {
            return ORE_ERR_MEMORY;
        }
        int expected_ew = 0;
        for (int i = 0; i < t->n_comm; ++i) expected_ew += t->comm_ear_n[i];
        if (t->ear_words_len > expected_ew) pop_ear_words(t, t->ear_words_len - expected_ew);
        if (!append_ear_words(t, t->clause_start, NULL)) return ORE_ERR_MEMORY;
        t->use_out_buf                     = 1;
        t->timings.stream_committed_frames = t->clause_start / ORE_TEAM_FRAME_SAMP;
        t->timings.total_frames            = n_samples / ORE_TEAM_FRAME_SAMP;
        t->timings.pause_splits            = t->n_comm;
        t->timings.pause_rereads           = reread;
        t->timings.total_ms                = ore_now_ms() - t_start;
        return ORE_OK;
    }

    // ORE_TEAM_WHOLE_PIPELINED (exact whole-clip unified GPU).
    st = run_pipelined_segment(t, samples, n_samples, 0, language);
    t->timings.total_ms = ore_now_ms() - t_start;
    return st;
}

const char * ore_team_voice_text(const ore_team * t) {
    if (!t) return "";
    if (t->use_out_buf) return t->out_voice ? t->out_voice : "";
    return t->voice ? ore_text(t->voice) : "";
}

const char * ore_team_second_text(const ore_team * t) {
    if (!t) return "";
    if (t->use_out_buf) return t->out_second ? t->out_second : "";
    return raw_second_text(t);
}

int ore_team_ear_word_count(const ore_team * t) {
    if (!t || !t->ear) return 0;
    if (t->use_out_buf) return t->ear_words_len;
    return ore_ear_word_count(t->ear);
}

int ore_team_ear_word_at(const ore_team * t, int index, ore_ear_word * out) {
    if (!t || !t->ear || !out || index < 0) return 0;
    if (t->use_out_buf) {
        if (index >= t->ear_words_len) return 0;
        const team_ear_word * w = &t->ear_words[index];
        out->text               = w->text ? w->text : "";
        out->begin              = w->begin;
        out->end                = w->end;
        out->certainty          = w->certainty;
        return 1;
    }
    return ore_ear_word_at(t->ear, index, out);
}

void ore_team_last_timings(const ore_team * t, ore_team_timings * out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    if (t) *out = t->timings;
}
