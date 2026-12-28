// ore_whisper_owner.c - Judges whether a 3-microphone MacBook whisper belongs to
// the owner, matching the rule in in/sim7.c, trees.json ("other"), and spoken.json.
//
// Plain C11, zero external dependencies, no global mutable state, no malloc in
// inner loops, allowed math symbols only (check-symbols.sh clean).
#include "ore_whisper_owner.h"
#include "ore_mics.h"
#include "ore_place_internal.h"
#include "ore_seat.h"

#if defined(__has_include)
#if __has_include("ore_tracks.h")
#define ORE_WHISPER_HAS_TRACKS 1
#include "ore_tracks.h"
#endif
#endif
#ifndef ORE_WHISPER_HAS_TRACKS
#define ORE_WHISPER_HAS_TRACKS 0
#endif

#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum {
    WO_DIM          = ORE_SPEAKER_DIM,
    WO_MAX_SEC      = 120,
    WO_JUDGE_SEC    = 30,
    WO_STEP16       = ORE_SPEAKER_STEP_SAMPLES,  /* 1280 samples = 80 ms @ 16 kHz */
    WO_STEP48       = WO_STEP16 * 3,             /* 3840 samples = 80 ms @ 48 kHz */
    WO_MAX_N48      = WO_MAX_SEC * 48000,
    WO_JUDGE_N16    = WO_JUDGE_SEC * 16000,      /* 480000 samples = 375 steps */
    WO_JUDGE_STEPS  = WO_JUDGE_N16 / WO_STEP16,  /* 375 */
    WO_MAX_T        = 400,                       /* >= 375 steps for 30 s */
    WO_N_SPOKEN     = 11,
    WO_HDR_BYTES    = 64,
    WO_NODE_BYTES   = 32,
    WO_FILE_VER     = 1,
    WO_VALID_MASK   = 0x3F
};

static const uint8_t WO_MAGIC[8] = { 'O', 'R', 'E', 'W', 'H', 'O', '0', '1' };

typedef struct {
    int32_t feature;
    int32_t left;
    int32_t right;
    uint8_t is_leaf;
    uint8_t missing_left;
    double  threshold;
    double  value;
} wo_node;

struct ore_whisper_owner {
    uint32_t   sound_mask;
    float      L[WO_DIM * WO_DIM];
    double     tree_base;
    double     tree_line;
    uint32_t   n_trees;
    uint32_t   total_nodes;
    uint32_t * tree_offsets;  /* [n_trees + 1] */
    wo_node *  nodes;         /* [total_nodes] */
    double     sp_start;
    double     sp_line;
    double     sp_mean[WO_N_SPOKEN];
    double     sp_scale[WO_N_SPOKEN];
    double     sp_weight[WO_N_SPOKEN];
};

// ---- Little-endian readers --------------------------------------------------

static uint32_t wo_rd_u32(const uint8_t * p) {
    return (uint32_t) p[0] | ((uint32_t) p[1] << 8) | ((uint32_t) p[2] << 16) | ((uint32_t) p[3] << 24);
}
static int32_t wo_rd_i32(const uint8_t * p) {
    uint32_t u = wo_rd_u32(p);
    int32_t s;
    memcpy(&s, &u, 4);
    return s;
}
static float wo_rd_f32(const uint8_t * p) {
    uint32_t u = wo_rd_u32(p);
    float f;
    memcpy(&f, &u, 4);
    return f;
}
static double wo_rd_f64(const uint8_t * p) {
    uint64_t u = (uint64_t) wo_rd_u32(p) | ((uint64_t) wo_rd_u32(p + 4) << 32);
    double d;
    memcpy(&d, &u, 8);
    return d;
}

static double wo_sigmoid(double z) {
    if (z >= 0.0) return 1.0 / (1.0 + exp(-z));
    const double ez = exp(z);
    return ez / (1.0 + ez);
}

static double wo_log1p(double x) {
    if (x <= -1.0) return -30.0;
    const double u = 1.0 + x;
    return (u == 1.0) ? x : log(u) * (x / (u - 1.0));
}

// ---- Model open / close -----------------------------------------------------

static void wo_set_err(const char ** error, const char * msg) {
    if (error) *error = msg;
}

ore_whisper_owner * ore_whisper_owner_open(const void * bytes, size_t n, const char ** error) {
    wo_set_err(error, NULL);
    if (!bytes || n < WO_HDR_BYTES) {
        wo_set_err(error, "whisper-owner.bin too short");
        return NULL;
    }
    const uint8_t * b = (const uint8_t *) bytes;
    if (memcmp(b, WO_MAGIC, 8) != 0) {
        wo_set_err(error, "whisper-owner.bin bad magic");
        return NULL;
    }
    const uint32_t ver         = wo_rd_u32(b + 8);
    const uint32_t total_bytes = wo_rd_u32(b + 12);
    const uint32_t mask        = wo_rd_u32(b + 16);
    const uint32_t n_trees     = wo_rd_u32(b + 20);
    const uint32_t total_nodes = wo_rd_u32(b + 24);
    const uint32_t n_spoken    = wo_rd_u32(b + 28);

    if (ver != WO_FILE_VER) { wo_set_err(error, "whisper-owner.bin unsupported version"); return NULL; }
    if ((size_t) total_bytes != n) { wo_set_err(error, "whisper-owner.bin length mismatch"); return NULL; }
    if (mask == 0u || (mask & ~(uint32_t) WO_VALID_MASK) != 0u) {
        wo_set_err(error, "whisper-owner.bin invalid sound mask");
        return NULL;
    }
    if (n_trees < 1u || n_trees > 4096u || total_nodes < n_trees || total_nodes > 131072u || n_spoken != WO_N_SPOKEN) {
        wo_set_err(error, "whisper-owner.bin invalid model dimensions");
        return NULL;
    }

    const size_t expected_n = (size_t) WO_HDR_BYTES
                            + (size_t) WO_DIM * WO_DIM * 4u
                            + 16u
                            + (size_t) (n_trees + 1u) * 4u
                            + (size_t) total_nodes * WO_NODE_BYTES
                            + 16u + (size_t) WO_N_SPOKEN * 3u * 8u;
    if (n != expected_n) {
        wo_set_err(error, "whisper-owner.bin size does not match contents");
        return NULL;
    }

    // Verify SHA-256 over header[0..32) || payload[64..n)
    uint8_t * hash_in = (uint8_t *) malloc(n - 32u);
    if (!hash_in) { wo_set_err(error, "out of memory"); return NULL; }
    memcpy(hash_in, b, 32u);
    memcpy(hash_in + 32u, b + WO_HDR_BYTES, n - WO_HDR_BYTES);
    uint8_t digest[32];
    ore_place_sha256(hash_in, n - 32u, digest);
    free(hash_in);
    uint8_t diff = 0;
    for (int i = 0; i < 32; ++i) diff |= (uint8_t) (digest[i] ^ b[32 + i]);
    if (diff != 0) {
        wo_set_err(error, "whisper-owner.bin SHA-256 mismatch");
        return NULL;
    }

    ore_whisper_owner * m = (ore_whisper_owner *) calloc(1, sizeof(*m));
    if (!m) { wo_set_err(error, "out of memory"); return NULL; }
    m->sound_mask  = mask;
    m->n_trees     = n_trees;
    m->total_nodes = total_nodes;
    m->tree_offsets = (uint32_t *) malloc((size_t) (n_trees + 1u) * sizeof(uint32_t));
    m->nodes        = (wo_node *) malloc((size_t) total_nodes * sizeof(wo_node));
    if (!m->tree_offsets || !m->nodes) {
        ore_whisper_owner_close(m);
        wo_set_err(error, "out of memory");
        return NULL;
    }

    const uint8_t * cur = b + WO_HDR_BYTES;
    for (int i = 0; i < WO_DIM * WO_DIM; ++i) {
        m->L[i] = wo_rd_f32(cur);
        cur += 4;
        if (!isfinite(m->L[i])) {
            ore_whisper_owner_close(m);
            wo_set_err(error, "whisper-owner.bin non-finite correction");
            return NULL;
        }
    }

    m->tree_base = wo_rd_f64(cur); cur += 8;
    m->tree_line = wo_rd_f64(cur); cur += 8;
    if (!isfinite(m->tree_base) || !isfinite(m->tree_line)) {
        ore_whisper_owner_close(m);
        wo_set_err(error, "whisper-owner.bin non-finite tree header");
        return NULL;
    }

    for (uint32_t i = 0; i <= n_trees; ++i) {
        m->tree_offsets[i] = wo_rd_u32(cur);
        cur += 4;
    }
    if (m->tree_offsets[0] != 0u || m->tree_offsets[n_trees] != total_nodes) {
        ore_whisper_owner_close(m);
        wo_set_err(error, "whisper-owner.bin bad tree offsets");
        return NULL;
    }
    for (uint32_t i = 0; i < n_trees; ++i) {
        if (m->tree_offsets[i + 1] <= m->tree_offsets[i]) {
            ore_whisper_owner_close(m);
            wo_set_err(error, "whisper-owner.bin empty tree");
            return NULL;
        }
    }

    for (uint32_t i = 0; i < total_nodes; ++i) {
        wo_node * nd = &m->nodes[i];
        nd->feature      = wo_rd_i32(cur);
        nd->left         = wo_rd_i32(cur + 4);
        nd->right        = wo_rd_i32(cur + 8);
        nd->is_leaf      = cur[12];
        nd->missing_left = cur[13];
        nd->threshold    = wo_rd_f64(cur + 16);
        nd->value        = wo_rd_f64(cur + 24);
        cur += WO_NODE_BYTES;
        if (!isfinite(nd->threshold) || !isfinite(nd->value)) {
            ore_whisper_owner_close(m);
            wo_set_err(error, "whisper-owner.bin non-finite node");
            return NULL;
        }
    }
    for (uint32_t ti = 0; ti < n_trees; ++ti) {
        const uint32_t off = m->tree_offsets[ti];
        const int32_t  cnt = (int32_t) (m->tree_offsets[ti + 1] - off);
        for (int32_t ni = 0; ni < cnt; ++ni) {
            const wo_node * nd = &m->nodes[off + (uint32_t) ni];
            if (!nd->is_leaf) {
                if (nd->feature < 0 || nd->feature >= 5 ||
                    nd->left <= ni || nd->left >= cnt ||
                    nd->right <= ni || nd->right >= cnt) {
                    ore_whisper_owner_close(m);
                    wo_set_err(error, "whisper-owner.bin corrupt tree structure");
                    return NULL;
                }
            }
        }
    }

    m->sp_start = wo_rd_f64(cur); cur += 8;
    m->sp_line  = wo_rd_f64(cur); cur += 8;
    if (!isfinite(m->sp_start) || !isfinite(m->sp_line)) {
        ore_whisper_owner_close(m);
        wo_set_err(error, "whisper-owner.bin non-finite spoken header");
        return NULL;
    }
    for (int i = 0; i < WO_N_SPOKEN; ++i) { m->sp_mean[i]   = wo_rd_f64(cur); cur += 8; }
    for (int i = 0; i < WO_N_SPOKEN; ++i) { m->sp_scale[i]  = wo_rd_f64(cur); cur += 8; }
    for (int i = 0; i < WO_N_SPOKEN; ++i) { m->sp_weight[i] = wo_rd_f64(cur); cur += 8; }
    for (int i = 0; i < WO_N_SPOKEN; ++i) {
        if (!isfinite(m->sp_mean[i]) || !isfinite(m->sp_scale[i]) || m->sp_scale[i] <= 0.0 || !isfinite(m->sp_weight[i])) {
            ore_whisper_owner_close(m);
            wo_set_err(error, "whisper-owner.bin invalid spoken weights");
            return NULL;
        }
    }
    return m;
}

void ore_whisper_owner_close(ore_whisper_owner * m) {
    if (!m) return;
    free(m->tree_offsets);
    free(m->nodes);
    free(m);
}

// ---- Math & scoring helpers -------------------------------------------------

static int wo_normalize_256(const float in[WO_DIM], float out[WO_DIM]) {
    double n2 = 0.0;
    for (int i = 0; i < WO_DIM; ++i) {
        if (!isfinite(in[i])) return 0;
        n2 += (double) in[i] * (double) in[i];
    }
    if (!isfinite(n2) || n2 <= 1e-12) return 0;
    const float inv = (float) (1.0 / sqrt(n2));
    for (int i = 0; i < WO_DIM; ++i) out[i] = in[i] * inv;
    return 1;
}

// Row vector v[256] times matrix L[256][256], then L2-normalized.
static void wo_correct_unit(const float v[WO_DIM], const float L[WO_DIM * WO_DIM], float out[WO_DIM]) {
    float acc[WO_DIM];
    memset(acc, 0, sizeof(acc));
    for (int i = 0; i < WO_DIM; ++i) {
        const float vi = v[i];
        const float * row = L + (size_t) i * WO_DIM;
        for (int j = 0; j < WO_DIM; ++j) acc[j] += vi * row[j];
    }
    double n2 = 0.0;
    for (int j = 0; j < WO_DIM; ++j) n2 += (double) acc[j] * (double) acc[j];
    const float inv = (float) (1.0 / (sqrt(n2) + 1e-12));
    for (int j = 0; j < WO_DIM; ++j) out[j] = acc[j] * inv;
}

static float wo_dot256(const float a[WO_DIM], const float b[WO_DIM]) {
    double s = 0.0;
    for (int i = 0; i < WO_DIM; ++i) s += (double) a[i] * (double) b[i];
    return (float) s;
}

typedef struct {
    float both;
    float voice;
    float whisp;
} wo_step_sim;

static int wo_cmp_sim_desc(const void * a, const void * b) {
    const float x = ((const wo_step_sim *) a)->both;
    const float y = ((const wo_step_sim *) b)->both;
    return (x < y) - (x > y);
}

// Corrected likeness of one sound: top max(1, nv / 4) voiced steps by max(lo, lw).
// Returns 1 if nv >= 3, 0 if sound counts for nothing.
static int wo_score_sound(const float * embs, const float * fddt, int T,
                          const float L[WO_DIM * WO_DIM],
                          const float oc[WO_DIM], const float wc[WO_DIM],
                          float * out_like, float * out_wlike, float * out_vlike) {
    wo_step_sim sims[WO_MAX_T];
    int nv = 0;
    for (int t = 0; t < T && t < WO_MAX_T; ++t) {
        if (fddt[t * 4 + 3] > 0.0f) {
            float ec[WO_DIM];
            wo_correct_unit(embs + (size_t) t * WO_DIM, L, ec);
            const float lo = wo_dot256(ec, oc);
            const float lw = wo_dot256(ec, wc);
            sims[nv].voice = lo;
            sims[nv].whisp = lw;
            sims[nv].both  = (lo >= lw) ? lo : lw;
            ++nv;
        }
    }
    if (nv < 3) return 0;
    qsort(sims, (size_t) nv, sizeof(wo_step_sim), wo_cmp_sim_desc);
    int k = nv / 4;
    if (k < 1) k = 1;
    double sb = 0.0, sw = 0.0, sv = 0.0;
    for (int i = 0; i < k; ++i) {
        sb += sims[i].both;
        sw += sims[i].whisp;
        sv += sims[i].voice;
    }
    *out_like  = (float) (sb / (double) k);
    *out_wlike = (float) (sw / (double) k);
    *out_vlike = (float) (sv / (double) k);
    return 1;
}

#if ORE_WHISPER_HAS_TRACKS
static int wo_cmp_f_desc(const void * a, const void * b) {
    const float x = *(const float *) a, y = *(const float *) b;
    return (x < y) - (x > y);
}

// Exact sim7.c quarter_mean_of (uncorrected, ceil(nv / 4)) for track pick.
static float wo_uncorr_q_both(const float * embs, const float * fddt, int T,
                              const float o_raw[WO_DIM], const float w_raw[WO_DIM],
                              float * out_rank_both, float * out_rel_e) {
    float vals[WO_MAX_T];
    int nv = 0;
    for (int t = 0; t < T && t < WO_MAX_T; ++t) {
        const float vc = fddt[t * 4 + 3];
        out_rel_e[t] = fddt[t * 4 + 2];
        if (vc > 0.0f) {
            const float lo = wo_dot256(embs + (size_t) t * WO_DIM, o_raw);
            const float lw = wo_dot256(embs + (size_t) t * WO_DIM, w_raw);
            const float b  = (lo >= lw) ? lo : lw;
            vals[nv++]       = b;
            out_rank_both[t] = b;
        } else {
            out_rank_both[t] = -2.0f;
        }
    }
    if (nv == 0) {
        for (int t = 0; t < T && t < WO_MAX_T; ++t) vals[nv++] = 0.0f;
        if (nv == 0) return 0.0f;
    }
    qsort(vals, (size_t) nv, sizeof(float), wo_cmp_f_desc);
    int q = (nv + 3) / 4;
    if (q < 1) q = 1;
    double s = 0.0;
    for (int i = 0; i < q; ++i) s += vals[i];
    return (float) (s / (double) q);
}
#endif

static double wo_eval_trees(const ore_whisper_owner * m, const double x[5]) {
    double s = m->tree_base;
    for (uint32_t ti = 0; ti < m->n_trees; ++ti) {
        const wo_node * tr = m->nodes + m->tree_offsets[ti];
        int32_t idx = 0;
        while (!tr[idx].is_leaf) {
            const double v = x[tr[idx].feature];
            if (!isfinite(v)) idx = tr[idx].missing_left ? tr[idx].left : tr[idx].right;
            else              idx = (v <= tr[idx].threshold) ? tr[idx].left : tr[idx].right;
        }
        s += tr[idx].value;
    }
    return wo_sigmoid(s);
}

static double wo_eval_spoken(const ore_whisper_owner * m, const double x[WO_N_SPOKEN]) {
    double z = m->sp_start;
    for (int i = 0; i < WO_N_SPOKEN; ++i) {
        z += ((x[i] - m->sp_mean[i]) / m->sp_scale[i]) * m->sp_weight[i];
    }
    return wo_sigmoid(z);
}

// Finds loudest 30 s window (375 steps of 80 ms) on microphone 1 when take > 30 s.
static int wo_loudest_30s_step(const float * mic0_48, int n48) {
    const int n_steps = n48 / WO_STEP48;
    if (n_steps <= WO_JUDGE_STEPS) return 0;
    double * e = (double *) malloc((size_t) n_steps * sizeof(double));
    if (!e) return 0;
    for (int t = 0; t < n_steps; ++t) {
        double ss = 0.0;
        const float * p = mic0_48 + (size_t) t * WO_STEP48;
        for (int i = 0; i < WO_STEP48; ++i) ss += (double) p[i] * (double) p[i];
        e[t] = ss;
    }
    double win = 0.0;
    for (int t = 0; t < WO_JUDGE_STEPS; ++t) win += e[t];
    double best = win;
    int best_s = 0;
    for (int t = WO_JUDGE_STEPS; t < n_steps; ++t) {
        win += e[t] - e[t - WO_JUDGE_STEPS];
        if (win > best) { best = win; best_s = t - WO_JUDGE_STEPS + 1; }
    }
    free(e);
    return best_s;
}

static int wo_stopped(int (*stop)(void *), void * user) {
    return stop && stop(user);
}

// ---- Main entry point -------------------------------------------------------

ore_status ore_whisper_owner_judge(
    ore_whisper_owner *         m,
    ore_speaker *               spk,
    const float * const         raw48[3],
    int                         n48,
    const float                 marks[2][256],
    const ore_place *           place,
    float *                     out_clearest,
    ore_whisper_owner_answer *  out,
    int (*stop)(void *),
    void *                      user)
{
    if (out) memset(out, 0, sizeof(*out));
    if (!m || !spk || !raw48 || !raw48[0] || !raw48[1] || !raw48[2] || !marks || !place || !out) {
        return ORE_ERR_INVALID;
    }
    if (n48 < 0 || n48 > WO_MAX_N48) return ORE_ERR_INVALID;

    ore_place_sref sref;
    float lesson_dbfs = -20.0f;
    if (!ore_place_get_ref(place, &sref, &lesson_dbfs)) return ORE_ERR_INVALID;

    float norm_m[2][WO_DIM];
    if (!wo_normalize_256(marks[0], norm_m[0]) || !wo_normalize_256(marks[1], norm_m[1])) {
        return ORE_ERR_INVALID;
    }

    int nonzero = 0;
    for (int c = 0; c < 3; ++c) {
        const float * x = raw48[c];
        for (int i = 0; i < n48; ++i) {
            if (!isfinite(x[i])) return ORE_ERR_INVALID;
            if (x[i] != 0.0f) nonzero = 1;
        }
    }

    const int total16 = n48 / 3;
    if (total16 <= 0) return ORE_OK;

    // Select judged slice (full take if <= 30 s, else loudest 30 s aligned to 80 ms steps)
    int first16 = 0;
    int n16     = total16;
    if (total16 > WO_JUDGE_N16) {
        first16 = wo_loudest_30s_step(raw48[0], n48) * WO_STEP16;
        n16     = WO_JUDGE_N16;
        if (first16 + n16 > total16) first16 = total16 - n16;
    }
    const int first48 = first16 * 3;
    const int len48   = n16 * 3;
    const float * slice48[3] = { raw48[0] + first48, raw48[1] + first48, raw48[2] + first48 };

    out->first_sample = first16;
    out->n_samples    = n16;

    // Digital silence or shorter than speaker minimum: cannot judge as owner
    if (!nonzero || n16 < ORE_SPEAKER_MIN_SAMPLES) {
        if (out_clearest) {
            if (!nonzero) {
                memset(out_clearest, 0, (size_t) total16 * sizeof(float));
            } else {
                float * tmp = (float *) malloc((size_t) total16 * sizeof(float));
                if (!tmp) return ORE_ERR_MEMORY;
                ore_place_decimate48(raw48[0], n48, tmp);
                ore_place_raise(tmp, out_clearest, total16);
                free(tmp);
            }
        }
        return ORE_OK;
    }
    if (wo_stopped(stop, user)) return ORE_ERR_ABORTED;

    // Corrected taught marks: unit(mark @ L)
    float oc[WO_DIM], wc[WO_DIM];
    wo_correct_unit(norm_m[0], m->L, oc);
    wo_correct_unit(norm_m[1], m->L, wc);

    // Allocate per-call working buffers (bounded by 30 s = 480,000 samples)
    float * raw16_buf = (float *) malloc((size_t) n16 * 3u * sizeof(float));
    float * m0_r      = (float *) malloc((size_t) n16 * sizeof(float));
    float * best_pcm  = (float *) malloc((size_t) n16 * sizeof(float));
    float * snd_pcm   = (float *) malloc((size_t) n16 * sizeof(float));
    float * tmp_pcm   = (float *) malloc((size_t) n16 * 2u * sizeof(float));
    float * embs0     = (float *) malloc((size_t) WO_MAX_T * WO_DIM * sizeof(float));
    float * embs_cur  = (float *) malloc((size_t) WO_MAX_T * WO_DIM * sizeof(float));
    float * fddt0     = (float *) malloc((size_t) WO_MAX_T * 4u * sizeof(float));
    float * fddt_cur  = (float *) malloc((size_t) WO_MAX_T * 4u * sizeof(float));
    if (!raw16_buf || !m0_r || !best_pcm || !snd_pcm || !tmp_pcm || !embs0 || !embs_cur || !fddt0 || !fddt_cur) {
        free(raw16_buf); free(m0_r); free(best_pcm); free(snd_pcm); free(tmp_pcm);
        free(embs0); free(embs_cur); free(fddt0); free(fddt_cur);
        return ORE_ERR_MEMORY;
    }
    const float * craw16[3] = { raw16_buf, raw16_buf + n16, raw16_buf + 2 * n16 };
    for (int c = 0; c < 3; ++c) ore_place_decimate48(slice48[c], len48, raw16_buf + (size_t) c * (size_t) n16);
    ore_place_raise(craw16[0], m0_r, n16);

    ore_status ret = ORE_OK;
    int   best_sound = ORE_WHISPER_SOUND_MIC1;
    int   have_best  = 0;
    float best_like  = -1e9f, best_wlike = 0.0f, best_vlike = 0.0f;
    memcpy(best_pcm, m0_r, (size_t) n16 * sizeof(float));

    // ---- Sound 0: microphone 1 ----
    int T0 = 0;
    ret = ore_speaker_step_marks(spk, m0_r, n16, embs0, fddt0, norm_m[0], NULL, 1, WO_MAX_T, &T0, stop, user);
    if (ret != ORE_OK) goto cleanup;
    if (T0 > WO_MAX_T) T0 = WO_MAX_T;

    float rank_ord[WO_MAX_T], rank_both[WO_MAX_T], rel_e0[WO_MAX_T], raw_w0[WO_MAX_T];
    for (int t = 0; t < T0; ++t) {
        const float vc = fddt0[t * 4 + 3];
        rel_e0[t] = fddt0[t * 4 + 2];
        if (vc > 0.0f) {
            const float lo = wo_dot256(embs0 + (size_t) t * WO_DIM, norm_m[0]);
            const float lw = wo_dot256(embs0 + (size_t) t * WO_DIM, norm_m[1]);
            raw_w0[t]    = lw;
            rank_ord[t]  = lo;
            rank_both[t] = (lo >= lw) ? lo : lw;
        } else {
            raw_w0[t]    = 0.0f;
            rank_ord[t]  = -2.0f;
            rank_both[t] = -2.0f;
        }
    }

    if (m->sound_mask & (1u << ORE_WHISPER_SOUND_MIC1)) {
        float lk, wl, vl;
        if (wo_score_sound(embs0, fddt0, T0, m->L, oc, wc, &lk, &wl, &vl)) {
            have_best = 1; best_sound = ORE_WHISPER_SOUND_MIC1;
            best_like = lk; best_wlike = wl; best_vlike = vl;
            memcpy(best_pcm, m0_r, (size_t) n16 * sizeof(float));
        }
    }

    // Place & acoustic signs on microphone 1 (UNcorrected marks, exact sim7.c)
    ore_place_signs sg_ord, sg_both, sg_tkb;
    ore_place_measure_signs(m0_r, n16, NULL,    0,     rank_ord,  rel_e0, T0, NULL,  &sg_ord);
    ore_place_measure_signs(m0_r, n16, slice48, len48, rank_both, rel_e0, T0, &sref, &sg_both);
    sg_tkb = sg_both;

    // ---- Sound 1: 3 mics joined, ordinary voice leads ----
    int   have_s1 = 0;
    float s1_like = -1e9f, s1_wlike = 0.0f, s1_vlike = 0.0f;
    float * s1_pcm = tmp_pcm + n16; // holds snd[1] in case sound 2 matches fddt0 identically
    if (m->sound_mask & (1u << ORE_WHISPER_SOUND_JOINED)) {
        if (wo_stopped(stop, user)) { ret = ORE_ERR_ABORTED; goto cleanup; }
        ore_mics_offline_config mcfg = { 48000, 3, 0, 1, NULL };
        int n_out = 0;
        ore_status jst = ore_mics_join_offline(&mcfg, slice48, len48, fddt0, T0, tmp_pcm, &n_out, NULL, NULL);
        if (jst == ORE_OK && n_out == n16) {
            ore_place_raise(tmp_pcm, snd_pcm, n16);
            ore_place_give_way(snd_pcm, m0_r, s1_pcm, n16);
            int T1 = 0;
            ret = ore_speaker_step_marks(spk, s1_pcm, n16, embs_cur, fddt_cur, NULL, NULL, 0, WO_MAX_T, &T1, stop, user);
            if (ret != ORE_OK) goto cleanup;
            if (T1 > WO_MAX_T) T1 = WO_MAX_T;
            if (wo_score_sound(embs_cur, fddt_cur, T1, m->L, oc, wc, &s1_like, &s1_wlike, &s1_vlike)) {
                have_s1 = 1;
                if (!have_best || s1_like > best_like) {
                    have_best = 1; best_sound = ORE_WHISPER_SOUND_JOINED;
                    best_like = s1_like; best_wlike = s1_wlike; best_vlike = s1_vlike;
                    memcpy(best_pcm, s1_pcm, (size_t) n16 * sizeof(float));
                }
            }
        }
    }

    // ---- Sound 2: 3 mics joined, whispered mark helps to lead (fddt_both) ----
    if ((m->sound_mask & (1u << ORE_WHISPER_SOUND_JOINED2)) && T0 > 0) {
        if (wo_stopped(stop, user)) { ret = ORE_ERR_ABORTED; goto cleanup; }
        float fddt_both[WO_MAX_T * 4];
        int changed = 0;
        for (int t = 0; t < T0; ++t) {
            const float s0 = fddt0[t * 4 + 0], l0 = fddt0[t * 4 + 1];
            const float re = fddt0[t * 4 + 2], vc = fddt0[t * 4 + 3];
            float hw = raw_w0[t] - ORE_SPEAKER_WHISPERED_HANDICAP;
            if (hw < -1.0f) hw = -1.0f;
            if (vc > 0.0f && hw > l0) {
                fddt_both[t * 4 + 0] = hw;
                fddt_both[t * 4 + 1] = hw;
                if (hw != s0 || hw != l0) changed = 1;
            } else {
                fddt_both[t * 4 + 0] = s0;
                fddt_both[t * 4 + 1] = l0;
            }
            fddt_both[t * 4 + 2] = re;
            fddt_both[t * 4 + 3] = vc;
        }
        if (!changed && (m->sound_mask & (1u << ORE_WHISPER_SOUND_JOINED))) {
            // Identical FDDT to sound 1 -> identical beamformer output; first wins ties anyway.
            if (have_s1 && (!have_best || s1_like > best_like)) {
                have_best = 1; best_sound = ORE_WHISPER_SOUND_JOINED2;
                best_like = s1_like; best_wlike = s1_wlike; best_vlike = s1_vlike;
                memcpy(best_pcm, s1_pcm, (size_t) n16 * sizeof(float));
            }
        } else {
            ore_mics_offline_config mcfg = { 48000, 3, 0, 1, NULL };
            int n_out = 0;
            ore_status jst = ore_mics_join_offline(&mcfg, slice48, len48, fddt_both, T0, tmp_pcm, &n_out, NULL, NULL);
            if (jst == ORE_OK && n_out == n16) {
                ore_place_raise(tmp_pcm, snd_pcm, n16);
                ore_place_give_way(snd_pcm, m0_r, tmp_pcm, n16);
                int T2 = 0;
                ret = ore_speaker_step_marks(spk, tmp_pcm, n16, embs_cur, fddt_cur, NULL, NULL, 0, WO_MAX_T, &T2, stop, user);
                if (ret != ORE_OK) goto cleanup;
                if (T2 > WO_MAX_T) T2 = WO_MAX_T;
                float lk, wl, vl;
                if (wo_score_sound(embs_cur, fddt_cur, T2, m->L, oc, wc, &lk, &wl, &vl)) {
                    if (!have_best || lk > best_like) {
                        have_best = 1; best_sound = ORE_WHISPER_SOUND_JOINED2;
                        best_like = lk; best_wlike = wl; best_vlike = vl;
                        memcpy(best_pcm, tmp_pcm, (size_t) n16 * sizeof(float));
                    }
                }
            }
        }
    }

    // ---- Sounds 3 & 4: two tracks of ore_tracks_split_planar ----
#if ORE_WHISPER_HAS_TRACKS
    if (m->sound_mask & ((1u << ORE_WHISPER_SOUND_TRACK0) | (1u << ORE_WHISPER_SOUND_TRACK1))) {
        if (wo_stopped(stop, user)) { ret = ORE_ERR_ABORTED; goto cleanup; }
        double * tr0d = (double *) malloc((size_t) n16 * sizeof(double));
        double * tr1d = (double *) malloc((size_t) n16 * sizeof(double));
        if (!tr0d || !tr1d) { free(tr0d); free(tr1d); ret = ORE_ERR_MEMORY; goto cleanup; }
        ore_tracks_report trep;
        ore_tracks_status tst = ore_tracks_split_planar(craw16, n16, tr0d, tr1d, &trep);
        if (tst == ORE_TRACKS_OK) {
            float * tr_r[2] = { snd_pcm, tmp_pcm };
            for (int i = 0; i < n16; ++i) tr_r[0][i] = (float) tr0d[i];
            ore_place_raise(tr_r[0], tr_r[0], n16);
            for (int i = 0; i < n16; ++i) tr_r[1][i] = (float) tr1d[i];
            ore_place_raise(tr_r[1], tr_r[1], n16);
            free(tr0d); free(tr1d); tr0d = tr1d = NULL;

            float tr_rank[2][WO_MAX_T], tr_rele[2][WO_MAX_T];
            float tr_qb[2] = { -1e9f, -1e9f };
            int   tr_T[2]  = { 0, 0 };
            for (int k = 0; k < 2; ++k) {
                const int sid = (k == 0) ? ORE_WHISPER_SOUND_TRACK0 : ORE_WHISPER_SOUND_TRACK1;
                ret = ore_speaker_step_marks(spk, tr_r[k], n16, embs_cur, fddt_cur, NULL, NULL, 0,
                                             WO_MAX_T, &tr_T[k], stop, user);
                if (ret != ORE_OK) goto cleanup;
                if (tr_T[k] > WO_MAX_T) tr_T[k] = WO_MAX_T;
                tr_qb[k] = wo_uncorr_q_both(embs_cur, fddt_cur, tr_T[k], norm_m[0], norm_m[1],
                                            tr_rank[k], tr_rele[k]);
                if (m->sound_mask & (1u << sid)) {
                    float lk, wl, vl;
                    if (wo_score_sound(embs_cur, fddt_cur, tr_T[k], m->L, oc, wc, &lk, &wl, &vl)) {
                        if (!have_best || lk > best_like) {
                            have_best = 1; best_sound = sid;
                            best_like = lk; best_wlike = wl; best_vlike = vl;
                            memcpy(best_pcm, tr_r[k], (size_t) n16 * sizeof(float));
                        }
                    }
                }
            }
            const int pick = (tr_qb[1] > tr_qb[0]) ? 1 : 0;
            ore_place_measure_signs(tr_r[pick], n16, slice48, len48, tr_rank[pick], tr_rele[pick],
                                    tr_T[pick], &sref, &sg_tkb);
        }
        free(tr0d); free(tr1d);
    }
#endif

    // ---- Sound 5: aimed at learned place (ore_seat), when enabled by file mask ----
    if (m->sound_mask & (1u << ORE_WHISPER_SOUND_AIMED)) {
        if (wo_stopped(stop, user)) { ret = ORE_ERR_ABORTED; goto cleanup; }
        float how_heard[ORE_SEAT_BINS][6];
        if (ore_place_get_how_heard(place, how_heard)) {
            ore_seat * seat = ore_seat_open(how_heard);
            float * seat_out = (float *) malloc((size_t) (n16 + 4096) * sizeof(float));
            if (!seat || !seat_out) {
                ore_seat_close(seat); free(seat_out);
                ret = ORE_ERR_MEMORY; goto cleanup;
            }
            int w = ore_seat_push(seat, craw16, n16, seat_out);
            w += ore_seat_flush(seat, seat_out + w);
            ore_seat_close(seat);
            if (w == n16) {
                ore_place_raise(seat_out, snd_pcm, n16);
                int T5 = 0;
                ret = ore_speaker_step_marks(spk, snd_pcm, n16, embs_cur, fddt_cur, NULL, NULL, 0,
                                             WO_MAX_T, &T5, stop, user);
                if (ret != ORE_OK) { free(seat_out); goto cleanup; }
                if (T5 > WO_MAX_T) T5 = WO_MAX_T;
                float lk, wl, vl;
                if (wo_score_sound(embs_cur, fddt_cur, T5, m->L, oc, wc, &lk, &wl, &vl)) {
                    if (!have_best || lk > best_like) {
                        have_best = 1; best_sound = ORE_WHISPER_SOUND_AIMED;
                        best_like = lk; best_wlike = wl; best_vlike = vl;
                        memcpy(best_pcm, snd_pcm, (size_t) n16 * sizeof(float));
                    }
                }
            }
            free(seat_out);
        }
    }

    // ---- Decision: trees ("other") + spoken linear rule ----
    out->clearest    = best_sound;
    out->coh         = sg_both.coh_hi;
    out->front       = sg_both.front_null_db;
    out->tdoa_us     = sg_both.tdoa_dev_us;
    out->track_front = sg_tkb.front_null_db;

    if (have_best) {
        out->likeness         = best_like;
        out->whisper_likeness = best_wlike;
        out->voice_likeness   = best_vlike;

        const double tx[5] = {
            (double) best_like,
            (double) sg_both.coh_hi,
            (double) sg_both.front_null_db,
            wo_log1p((double) sg_both.tdoa_dev_us),
            (double) sg_tkb.front_null_db
        };
        const double sc = wo_eval_trees(m, tx);
        out->score = (float) sc;
        out->lands = (sc >= m->tree_line) ? 1 : 0;

        const double sx[WO_N_SPOKEN] = {
            (double) best_vlike,
            (double) best_wlike,
            (double) (best_vlike - best_wlike),
            (double) (sg_ord.quarter_dbfs - lesson_dbfs),
            (double) sg_ord.voicing_ratio_db,
            (double) sg_both.voicing_ratio_db,
            (double) (0.5f * (sg_ord.voicing_ratio_db + sg_both.voicing_ratio_db)),
            (double) sg_tkb.voicing_ratio_db,
            (double) sg_ord.flatness,
            (double) sg_both.flatness,
            (double) (sg_both.quarter_dbfs - lesson_dbfs)
        };
        const double sp_sc = wo_eval_spoken(m, sx);
        out->spoken_score = (float) sp_sc;
        out->spoken       = (sp_sc >= m->sp_line) ? 1 : 0;
    }

    // Write out_clearest (for takes > 30 s, fill outside the judged 30 s with raised mic 1)
    if (out_clearest) {
        if (total16 <= WO_JUDGE_N16) {
            memcpy(out_clearest, best_pcm, (size_t) total16 * sizeof(float));
        } else {
            float * full16 = (float *) malloc((size_t) total16 * sizeof(float));
            if (!full16) { ret = ORE_ERR_MEMORY; goto cleanup; }
            ore_place_decimate48(raw48[0], n48, full16);
            ore_place_raise(full16, out_clearest, total16);
            free(full16);
            memcpy(out_clearest + first16, best_pcm, (size_t) n16 * sizeof(float));
            // 10 ms linear crossfade at window boundaries if winning sound != mic 1
            if (best_sound != ORE_WHISPER_SOUND_MIC1) {
                const int xf = 160;
                if (first16 > 0 && n16 >= xf) {
                    for (int i = 0; i < xf; ++i) {
                        const float a = (float) i / (float) xf;
                        out_clearest[first16 + i] = (1.0f - a) * m0_r[i] + a * best_pcm[i];
                    }
                }
                if (first16 + n16 < total16 && n16 >= xf) {
                    for (int i = 0; i < xf; ++i) {
                        const float a = (float) i / (float) xf;
                        const int idx = n16 - xf + i;
                        out_clearest[first16 + idx] = (1.0f - a) * best_pcm[idx] + a * m0_r[idx];
                    }
                }
            }
        }
    }

cleanup:
    free(raw16_buf); free(m0_r); free(best_pcm); free(snd_pcm); free(tmp_pcm);
    free(embs0); free(embs_cur); free(fddt0); free(fddt_cur);
    return ret;
}
