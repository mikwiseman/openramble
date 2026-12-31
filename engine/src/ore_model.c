// ore_model.c - open a model file and check that it is one this engine
// computes: a Parakeet TDT FastConformer with full attention. Anything else
// is refused by name rather than run wrong.
#include "ore_hints.h"
#include "ore_internal.h"
#include "ore_asks_v51.h"
#include "ore_not_meant_v51.h"

#include <stdio.h>
#if !defined(_WIN32)
#include <pthread.h>
#endif

static int key_is(const ore_gguf * g, const char * key, const char * want) {
    const char * s;
    size_t       n;
    return ore_gguf_str(g, key, &s, &n) && n == strlen(want) && memcmp(s, want, n) == 0;
}

static int get_int(const ore_gguf * g, const char * key, int * out) {
    uint32_t v;
    if (!ore_gguf_u32(g, key, &v)) return 0;
    *out = (int) v;
    return 1;
}

// A tensor that must exist with the given number of elements along each axis
// (0 = any). Sets *bad when it does not.
static void bind(const ore_gguf * g, const char * name, ore_tensor * t, uint64_t d0, uint64_t d1, uint64_t d2,
                 int * bad) {
    if (!ore_gguf_tensor(g, name, t)) {
        *bad = 1;
        return;
    }
    const uint64_t want[3] = { d0, d1, d2 };
    for (int i = 0; i < 3; ++i) {
        if (want[i] && t->dims[i] != want[i]) *bad = 1;
    }
}

static void bind_f32(const ore_gguf * g, const char * name, ore_tensor * t, uint64_t d0, uint64_t d1, uint64_t d2,
                     int * bad) {
    bind(g, name, t, d0, d1, d2, bad);
    if (!*bad && t->type != ORE_T_F32) *bad = 1;
}

// A weight matrix the products accept: Q4_K, Q8_0, F16 or F32, with rows no
// wider than the kernels' scratch.
static void bind_matrix(const ore_gguf * g, const char * name, ore_tensor * t, uint64_t n_in, uint64_t n_out,
                        int conv, int * bad) {
    if (conv) {
        bind(g, name, t, 1, n_in, n_out, bad);
    } else {
        bind(g, name, t, n_in, n_out, 0, bad);
    }
    if (*bad) return;
    if (n_in > ORE_Q4K_MAX_COLS) *bad = 1;
    if (t->type == ORE_T_Q4_K && n_in % ORE_Q4K_BLOCK) *bad = 1;
    if (t->type == ORE_T_Q8_0 && n_in % ORE_Q80_BLOCK) *bad = 1;
}

// Every element as single precision, in a new buffer.
static float * to_f32(const ore_tensor * t) {
    size_t n = 1;
    for (uint32_t i = 0; i < t->n_dims; ++i) n *= (size_t) t->dims[i];
    float * out = (float *) ore_alloc(n * sizeof(float));
    if (!out) return NULL;
    if (t->type == ORE_T_F32) {
        memcpy(out, t->data, n * sizeof(float));
    } else if (t->type == ORE_T_F16) {
        for (size_t i = 0; i < n; ++i) out[i] = ore_f16_to_f32(ore_rd16(t->data + 2 * i));
    } else if (t->type == ORE_T_Q8_0) {
        for (size_t b = 0; b < n / ORE_Q80_BLOCK; ++b) {
            const uint8_t * blk = t->data + b * ORE_Q80_BYTES;
            const float     d   = ore_f16_to_f32(ore_rd16(blk));
            for (int i = 0; i < 32; ++i) out[b * 32 + i] = (float) ((const int8_t *) blk)[2 + i] * d;
        }
    } else {  // Q4_K, as ggml dequantizes it
        for (size_t b = 0; b < n / ORE_Q4K_BLOCK; ++b) {
            const uint8_t * blk  = t->data + b * ORE_Q4K_BYTES;
            const float     d    = ore_f16_to_f32(ore_rd16(blk));
            const float     dmin = ore_f16_to_f32(ore_rd16(blk + 2));
            uint8_t         sc[8], mn[8];
            ore_q4k_scales(blk, sc, mn);
            const uint8_t * qs = blk + 16;
            for (int g = 0; g < 8; ++g) {
                const float d1 = d * (float) sc[g], m1 = dmin * (float) mn[g];
                for (int i = 0; i < 32; ++i) {
                    const int q                   = (qs[(g / 2) * 32 + i] >> ((g & 1) * 4)) & 0x0f;
                    out[b * 256 + g * 32 + i] = ore_fmaf(d1, (float) q, -m1);
                }
            }
        }
    }
    return out;
}

static int get_flag(const ore_gguf * g, const char * key, int * out) {
    uint32_t u = 0;
    int      b = 0;
    if (ore_gguf_u32(g, key, &u)) {
        *out = u != 0;
        return 1;
    }
    if (ore_gguf_bool(g, key, &b)) {
        *out = b != 0;
        return 1;
    }
    return 0;
}

// Loads an optional 1D or 2D F32/F16 tensor into an allocated F32 buffer.
// Returns 1 if loaded, 0 if absent or invalid (sets *bad on shape/type error,
// sets *oom on allocation failure).
static int load_opt_f32_or_f16(const ore_gguf * g, const char * name, uint64_t d0, uint64_t d1, float ** out,
                               int * bad, int * oom) {
    ore_tensor t;
    if (!ore_gguf_tensor(g, name, &t)) return 0;
    if ((t.type != ORE_T_F32 && t.type != ORE_T_F16) || t.dims[0] != d0 ||
        (d1 ? (t.n_dims < 2 || t.dims[1] != d1) : (t.n_dims != 1))) {
        *bad = 1;
        return 0;
    }
    float * buf = to_f32(&t);
    if (!buf) {
        *oom = 1;
        return 0;
    }
    *out = buf;
    return 1;
}

static void load_req_f32_or_f16(const ore_gguf * g, const char * name, uint64_t d0, uint64_t d1, float ** out,
                                int * bad, int * oom) {
    if (!load_opt_f32_or_f16(g, name, d0, d1, out, bad, oom) && !*oom) *bad = 1;
}
static uint8_t classify_piece_script(const char * p, size_t len, uint8_t type) {
    if (!p || len == 0 || type == 2 || type == 3) return ORE_SCRIPT_NEUTRAL;
    if (len == 6 && p[0] == '<' && p[1] == '0' && p[2] == 'x' && p[5] == '>') return ORE_SCRIPT_NEUTRAL;
    if (len >= 2 && p[0] == '<' && p[len - 1] == '>') return ORE_SCRIPT_NEUTRAL;

    int has_ascii = 0, has_ru = 0, has_el = 0, has_other = 0;
    for (size_t i = 0; i < len;) {
        const unsigned char c0 = (unsigned char) p[i];
        uint32_t            cp = 0;
        if (c0 < 0x80u) {
            cp = c0;
            ++i;
        } else if ((c0 & 0xE0u) == 0xC0u && i + 1 < len) {
            cp = ((uint32_t) (c0 & 0x1Fu) << 6) | ((uint32_t) ((unsigned char) p[i + 1] & 0x3Fu));
            i += 2;
        } else if ((c0 & 0xF0u) == 0xE0u && i + 2 < len) {
            cp = ((uint32_t) (c0 & 0x0Fu) << 12) | ((uint32_t) ((unsigned char) p[i + 1] & 0x3Fu) << 6) |
                 ((uint32_t) ((unsigned char) p[i + 2] & 0x3Fu));
            i += 3;
        } else if ((c0 & 0xF8u) == 0xF0u && i + 3 < len) {
            cp = ((uint32_t) (c0 & 0x07u) << 18) | ((uint32_t) ((unsigned char) p[i + 1] & 0x3Fu) << 12) |
                 ((uint32_t) ((unsigned char) p[i + 2] & 0x3Fu) << 6) |
                 ((uint32_t) ((unsigned char) p[i + 3] & 0x3Fu));
            i += 4;
        } else {
            ++i;
            continue;
        }

        // Ignore SentencePiece word marker, spaces, digits, and common punctuation/symbols.
        if (cp == 0x2581u || cp == 0x00A0u || cp == 0x00ABu || cp == 0x00BBu || cp == 0x20ACu ||
            (cp >= 0x2000u && cp <= 0x206Fu)) {
            continue;
        }
        if (cp < 0x80u) {
            if ((cp >= 'A' && cp <= 'Z') || (cp >= 'a' && cp <= 'z')) has_ascii = 1;
            continue;
        }
        // Russian Cyrillic: А-Я, а-я, Ё, ё.
        if ((cp >= 0x0410u && cp <= 0x044Fu) || cp == 0x0401u || cp == 0x0451u) {
            has_ru = 1;
            continue;
        }
        // Greek (modern + polytonic letters, excluding punctuation 0x037E/0x0387).
        if (((cp >= 0x0386u && cp <= 0x03CEu) && cp != 0x0387u && cp != 0x038Bu && cp != 0x038Du && cp != 0x03A2u) ||
            (cp >= 0x1F00u && cp <= 0x1FFFu)) {
            has_el = 1;
            continue;
        }
        // Non-English Latin diacritics (FI/DE/FR/ES/PL/CS/HU/RO/TR/Baltic/...),
        // non-Russian Cyrillic (UK/BE/SR: іїєґўђјљњћџ...), or any other script letters.
        if ((cp >= 0x00C0u && cp <= 0x00FFu && cp != 0x00D7u && cp != 0x00F7u) ||
            (cp >= 0x0100u && cp <= 0x024Fu) || (cp >= 0x1E00u && cp <= 0x1EFFu) ||
            (cp >= 0x0400u && cp <= 0x052Fu) || (cp >= 0x0530u && cp <= 0x1DFFu) ||
            (cp >= 0x2C00u && cp <= 0x2DFFu) || (cp >= 0x3040u && cp <= 0xD7AFu)) {
            has_other = 1;
        }
    }
    if (has_other) return ORE_SCRIPT_OTHER_NON_LM;
    if (has_ru) return ORE_SCRIPT_CYR_RU;
    if (has_el) return ORE_SCRIPT_GREEK;
    if (has_ascii) return ORE_SCRIPT_LATIN_ASCII;
    return ORE_SCRIPT_NEUTRAL;
}

int ore_vocab_classify_scripts(ore_vocab * v) {
    if (!v || v->n_tokens <= 0) return 0;
    free(v->tok_script);
    v->tok_script = (uint8_t *) calloc((size_t) v->n_tokens, 1);
    if (!v->tok_script) return 0;
    for (int i = 0; i < v->n_tokens; ++i) {
        const uint8_t ty = v->type ? v->type[i] : 1;
        v->tok_script[i] = classify_piece_script(v->piece[i], v->piece_len[i], ty);
    }
    return 1;
}

static int load_vocab(struct ore_model * m) {
    ore_vocab * v = &m->vocab;
    uint64_t    n = 0;
    if (!ore_gguf_str_array(m->g, "tokenizer.ggml.tokens", &n) || n == 0 || n > 1u << 20) return 0;
    v->n_tokens  = (int) n;
    v->piece     = (const char **) calloc((size_t) n, sizeof(char *));
    v->piece_len = (uint32_t *) calloc((size_t) n, sizeof(uint32_t));
    v->type      = (uint8_t *) calloc((size_t) n, 1);
    uint32_t * types = (uint32_t *) calloc((size_t) n, sizeof(uint32_t));
    if (!v->piece || !v->piece_len || !v->type || !types) {
        free(types);
        return 0;
    }
    for (uint64_t i = 0; i < n; ++i) {
        size_t len;
        if (!ore_gguf_str_array_item(m->g, "tokenizer.ggml.tokens", i, &v->piece[i], &len)) {
            free(types);
            return 0;
        }
        v->piece_len[i] = (uint32_t) len;
        v->type[i]      = 1;
    }
    if (ore_gguf_u32_array(m->g, "tokenizer.ggml.token_type", types, (int) n) == (int) n) {
        for (uint64_t i = 0; i < n; ++i) v->type[i] = (uint8_t) types[i];
    }
    free(types);
    v->unk_id = -1;
    get_int(m->g, "tokenizer.ggml.unknown_token_id", &v->unk_id);
    if (!ore_vocab_classify_scripts(v)) return 0;
    return 1;
}

void ore_model_close_internal(struct ore_model * m) {
    if (!m) return;
#if ORE_HAS_METAL
    ore_metal_model_destroy(m->metal);
#endif
    ore_addon_close(m->addon);
    ore_hints_close(m->hints);
    if (m->blocks) {
        for (int i = 0; i < m->n_layers; ++i) {
            ore_block * b = &m->blocks[i];
            ore_free(b->bn_scale);
            ore_free(b->bn_bias);
            ore_free(b->dw_t);
            ore_free(b->ff1_l1_b);
            ore_free(b->ff1_l2_b);
            ore_free(b->att_q_b);
            ore_free(b->att_k_b);
            ore_free(b->att_v_b);
            ore_free(b->att_out_b);
            ore_free(b->att_pos_b);
            ore_free(b->pw1_b);
            ore_free(b->pw2_b);
            ore_free(b->ff2_l1_b);
            ore_free(b->ff2_l2_b);
            ore_free(b->spk_film_w1);
            ore_free(b->spk_film_b1);
            ore_free(b->spk_film_w2);
            ore_free(b->spk_film_b2);
            ore_free(b->spk_fddt_w);
            ore_free(b->spk_fddt_b);
        }
        free(m->blocks);
    }
    ore_free(m->c2_t);
    ore_free(m->c5_t);
    ore_free(m->embed.f32);
    for (int l = 0; l < 8; ++l) {
        ore_free(m->lstm_wx[l].f32);
        ore_free(m->lstm_wh[l].f32);
    }
    ore_free(m->lstm_b);
    ore_free(m->enc_w);
    ore_free(m->enc_b);
    ore_free(m->pred_w.f32);
    ore_free(m->pred_b);
    ore_free(m->out_w.f32);
    ore_free(m->out_b);
    free((void *) m->vocab.piece);
    free(m->vocab.piece_len);
    free(m->vocab.score);
    free(m->vocab.type);
    free(m->vocab.tok_script);
    free(m->vocab.sorted);
    ore_mel_free(&m->mel);
    ore_gguf_close(m->g);
    free(m);
}

// [taps][channels] from ggml's depthwise layout, where each channel's taps are
// contiguous.
static float * transpose_taps(const ore_tensor * t, int taps, int channels) {
    float * out = (float *) ore_alloc((size_t) taps * channels * sizeof(float));
    if (!out) return NULL;
    const float * w = (const float *) t->data;
    for (int c = 0; c < channels; ++c) {
        for (int j = 0; j < taps; ++j) out[(size_t) j * channels + c] = w[(size_t) c * taps + j];
    }
    return out;
}

static int load_dec_mat(const ore_tensor * t, int cols, ore_dec_mat * out) {
    out->q80 = NULL;
    out->f32 = NULL;
    if (t->type == ORE_T_Q8_0 && cols % ORE_Q80_BLOCK == 0) {
        out->q80 = t->data;
        return 1;
    }
    out->f32 = to_f32(t);
    return out->f32 != NULL;
}

static int voice_addon_shape(const void * model, int section, int layer, int slot,
                             uint32_t * out_in, uint32_t * out_out) {
    const struct ore_model * m = (const struct ore_model *) model;
    if (!m || section != ORE_ADDON_SEC_ENC || layer < 0 || layer >= m->n_layers) return 0;
    const ore_block *  b = &m->blocks[layer];
    const ore_tensor * w = NULL;
    switch (slot) {
        case ORE_ADDON_ENC_FF1_UP:   w = &b->ff1_l1; break;
        case ORE_ADDON_ENC_FF1_DOWN: w = &b->ff1_l2; break;
        case ORE_ADDON_ENC_ATT_Q:    w = &b->att_q; break;
        case ORE_ADDON_ENC_ATT_K:    w = &b->att_k; break;
        case ORE_ADDON_ENC_ATT_V:    w = &b->att_v; break;
        case ORE_ADDON_ENC_ATT_OUT:  w = &b->att_out; break;
        case ORE_ADDON_ENC_FF2_UP:   w = &b->ff2_l1; break;
        case ORE_ADDON_ENC_FF2_DOWN: w = &b->ff2_l2; break;
        case ORE_ADDON_ENC_CONV_IN:  w = &b->pw1; break;
        case ORE_ADDON_ENC_CONV_OUT: w = &b->pw2; break;
        default: return 0;
    }
    *out_in  = (uint32_t) (w->n_dims == 3 ? w->dims[1] : w->dims[0]);
    *out_out = (uint32_t) (w->n_dims == 3 ? w->dims[2] : w->dims[1]);
    return 1;
}

static void voice_fill_addon_spec(const struct ore_model * m, ore_addon_model_spec * spec) {
    spec->g        = m->g;
    spec->arch     = ORE_ADDON_ARCH_VOICE;
    spec->model    = m;
    spec->shape_fn = voice_addon_shape;
}

int ore_model_base_hash(const ore_model * m, uint8_t out32[32]) {
    if (!m || !out32) return 0;
    return ore_addon_gguf_hash(m->g, out32);
}

int ore_model_has_addon(const ore_model * m) { return (m && m->addon != NULL) ? 1 : 0; }

ore_status ore_model_load_addon(ore_model * m, const char * path, const char ** error) {
    if (!m) {
        if (error) *error = "invalid model";
        return ORE_ERR_INVALID;
    }
    if (!path) {
        ore_addon_close(m->addon);
        m->addon = NULL;
        ++m->addon_gen;
        if (error) *error = NULL;
        return ORE_OK;
    }
    ore_addon_model_spec spec;
    voice_fill_addon_spec(m, &spec);
    ore_addon * a = ore_addon_open_file(path, &spec, error);
    if (!a) return ORE_ERR_INVALID;
    ore_addon_close(m->addon);
    m->addon = a;
    ++m->addon_gen;
    if (error) *error = NULL;
    return ORE_OK;
}

ore_status ore_model_load_addon_memory(ore_model * m, const void * bytes, size_t size, const char ** error) {
    if (!m) {
        if (error) *error = "invalid model";
        return ORE_ERR_INVALID;
    }
    if (!bytes && size == 0u) {
        ore_addon_close(m->addon);
        m->addon = NULL;
        ++m->addon_gen;
        if (error) *error = NULL;
        return ORE_OK;
    }
    ore_addon_model_spec spec;
    voice_fill_addon_spec(m, &spec);
    ore_addon * a = ore_addon_open_memory(bytes, size, &spec, error);
    if (!a) return ORE_ERR_INVALID;
    ore_addon_close(m->addon);
    m->addon = a;
    ++m->addon_gen;
    if (error) *error = NULL;
    return ORE_OK;
}

struct ore_model * ore_model_open_internal(const char * path, const void * bytes, size_t size, const char ** err) {
    const char *       e = "out of memory";
    struct ore_model * m = (struct ore_model *) calloc(1, sizeof(*m));
    if (!m) goto fail;
    m->g = path ? ore_gguf_open(path, &e) : ore_gguf_open_memory(bytes, size, &e);
    if (!m->g) goto fail;
    const ore_gguf * g = m->g;

    // ---- what kind of model ----
    e = "not a Parakeet TDT model this engine supports";
    int   sub = 0, xscale = 1, use_bias = 0, ctx_l = 0, ctx_r = 0, sr = 0, n_fft = 0, win = 0, hop = 0;
    int   extra = 0, pred_vocab = 0;
    float f_min = 0, f_max = 0, preemph = 0, dither = 1;
    if (!key_is(g, "general.architecture", "parakeet") || !key_is(g, "stt.parakeet.head_kind", "tdt") ||
        !key_is(g, "stt.parakeet.encoder.att_context_style", "regular") ||
        !key_is(g, "stt.parakeet.encoder.conv_norm_type", "batch_norm") ||
        !key_is(g, "stt.parakeet.joint.activation", "relu") || !key_is(g, "stt.frontend.type", "mel") ||
        !key_is(g, "stt.frontend.window", "hann") || !key_is(g, "stt.frontend.normalize", "per_feature")) {
        goto fail;
    }
    m->decoder_arch = 1;  // ORE_DECODER_TDT
    if (!get_int(g, "stt.parakeet.encoder.n_layers", &m->n_layers) ||
        !get_int(g, "stt.parakeet.encoder.d_model", &m->d_model) ||
        !get_int(g, "stt.parakeet.encoder.n_heads", &m->n_heads) ||
        !get_int(g, "stt.parakeet.encoder.d_ff", &m->d_ff) ||
        !get_int(g, "stt.parakeet.encoder.conv_kernel", &m->conv_kernel) ||
        !get_int(g, "stt.parakeet.encoder.subsampling_factor", &sub) ||
        !get_int(g, "stt.parakeet.encoder.subsampling_channels", &m->sub_ch) ||
        !ore_gguf_bool(g, "stt.parakeet.encoder.xscaling", &xscale) ||
        !get_int(g, "stt.parakeet.encoder.att_context_left", &ctx_l) ||
        !get_int(g, "stt.parakeet.encoder.att_context_right", &ctx_r) ||
        !get_int(g, "stt.parakeet.predictor.hidden", &m->pred_hidden) ||
        !get_int(g, "stt.parakeet.predictor.n_layers", &m->pred_layers) ||
        !get_int(g, "stt.parakeet.predictor.vocab", &pred_vocab) ||
        !get_int(g, "stt.parakeet.joint.hidden", &m->joint_hidden) ||
        !get_int(g, "stt.parakeet.joint.num_extra_outputs", &extra) ||
        !get_int(g, "tokenizer.ggml.blank_token_id", &m->blank_id) || !get_int(g, "stt.frontend.num_mels", &m->n_mels) ||
        !get_int(g, "stt.frontend.sample_rate", &sr) || !get_int(g, "stt.frontend.n_fft", &n_fft) ||
        !get_int(g, "stt.frontend.win_length", &win) || !get_int(g, "stt.frontend.hop_length", &hop) ||
        !ore_gguf_f32(g, "stt.frontend.f_min", &f_min) || !ore_gguf_f32(g, "stt.frontend.f_max", &f_max) ||
        !ore_gguf_f32(g, "stt.frontend.pre_emphasis", &preemph) || !ore_gguf_f32(g, "stt.frontend.dither", &dither)) {
        goto fail;
    }
    // Optional encoder linear biases (default 0 if absent). Accepts both
    // `stt.parakeet.encoder.use_bias` (legacy bool) and `parakeet.encoder.use_bias` (u32/bool).
    {
        int ub_stt = 0, ub_pk = 0;
        if (get_flag(g, "stt.parakeet.encoder.use_bias", &ub_stt) && ub_stt) use_bias = 1;
        if (get_flag(g, "parakeet.encoder.use_bias", &ub_pk) && ub_pk) use_bias = 1;
        m->enc_use_bias = use_bias;
    }
    // Optional Target-Speaker FastConformer conditioning metadata (defaults: off, 256, 64, off, 4).
    m->ts_has_film  = 0;
    m->ts_film_dim  = 256;
    m->ts_film_rank = 64;
    m->ts_has_fddt  = 0;
    m->ts_fddt_dim  = 4;
    get_flag(g, "openramble.ts.has_film", &m->ts_has_film);
    get_int(g, "openramble.ts.film_dim", &m->ts_film_dim);
    get_int(g, "openramble.ts.film_rank", &m->ts_film_rank);
    get_flag(g, "openramble.ts.has_fddt", &m->ts_has_fddt);
    get_int(g, "openramble.ts.fddt_dim", &m->ts_fddt_dim);
    if ((m->ts_has_film && (m->ts_film_dim != 256 || m->ts_film_rank < 1 || m->ts_film_rank > 1024)) ||
        (m->ts_has_fddt && m->ts_fddt_dim != 4)) {
        goto fail;
    }
    // Two families share this architecture. Parakeet Ultra counts valid
    // lengths from the samples and always attends over the whole clip. The
    // older checkpoints (v3 and its fine-tunes) do neither, and past 20.5 s
    // they run with the 256-frame attention window NVIDIA documents for long
    // audio, as transcribe.cpp runs them.
    {
        const char * lm;
        size_t       n;
        if (!ore_gguf_str(g, "stt.parakeet.encoder.length_masking", &lm, &n) || (n == 4 && !memcmp(lm, "none", 4))) {
            m->length_masking = 0;
            m->att_band       = 256;
        } else if (n == 7 && !memcmp(lm, "kestrel", 7)) {
            m->length_masking = 1;
            m->att_band       = 0;
        } else {
            goto fail;
        }
    }
    const int d = m->d_model, C = m->sub_ch, H = m->pred_hidden;
    if (sub != 8 || xscale || ctx_l != -1 || ctx_r != -1 || !isfinite(dither) || dither < 0.0f || sr != 16000 ||
        m->n_layers < 1 || m->n_layers > 64 || d < 16 || d % 16 || m->n_heads < 1 || d % m->n_heads ||
        m->d_ff < 1 || m->d_ff > 65536 || m->joint_hidden < 1 || m->joint_hidden > 65536 ||
        m->conv_kernel < 1 || m->conv_kernel > 63 || !(m->conv_kernel & 1) || m->n_mels < 8 || m->n_mels % 8 ||
        C < 1 || m->pred_layers < 1 || m->pred_layers > 8 || H < 1 || extra < 1 || extra > ORE_MAX_DURATIONS ||
        pred_vocab < 2 || m->blank_id != pred_vocab - 1) {
        goto fail;
    }
    m->n_token_cls = pred_vocab;
    m->joint_n     = pred_vocab + extra;
    m->n_dur       = extra;
    {
        uint32_t dur[ORE_MAX_DURATIONS];
        if (ore_gguf_u32_array(g, "stt.parakeet.tdt.durations", dur, ORE_MAX_DURATIONS) != extra) goto fail;
        for (int i = 0; i < extra; ++i) {
            m->durations[i] = (int) dur[i];
            if (m->durations[i] < 0 || m->durations[i] > 64) goto fail;
        }
        m->max_symbols = 10;
        get_int(g, "stt.parakeet.tdt.max_symbols", &m->max_symbols);
        if (m->max_symbols < 1 || m->max_symbols > 1024) goto fail;
        m->global_budget = key_is(g, "stt.parakeet.tdt.symbol_budget", "global");
    }
    e = "out of memory";
    if (!ore_mel_init(&m->mel, sr, n_fft, win, hop, m->n_mels, f_min, f_max, preemph)) goto fail;

    // ---- tensors ----
    e       = "a tensor is missing or has an unexpected shape";
    int bad = 0;
    const uint64_t uC = (uint64_t) C, ud = (uint64_t) d, uff = (uint64_t) m->d_ff;
    bind_f32(g, "enc.pre_encode.conv.0.weight", &m->c0w, 3, 3, 1, &bad);
    bind_f32(g, "enc.pre_encode.conv.0.bias", &m->c0b, uC, 0, 0, &bad);
    ore_tensor c2w, c5w;
    bind_f32(g, "enc.pre_encode.conv.2.weight", &c2w, 3, 3, 1, &bad);
    bind_f32(g, "enc.pre_encode.conv.2.bias", &m->c2b, uC, 0, 0, &bad);
    bind_f32(g, "enc.pre_encode.conv.3.weight", &m->c3w, 1, 1, uC, &bad);
    bind_f32(g, "enc.pre_encode.conv.3.bias", &m->c3b, uC, 0, 0, &bad);
    bind_f32(g, "enc.pre_encode.conv.5.weight", &c5w, 3, 3, 1, &bad);
    bind_f32(g, "enc.pre_encode.conv.5.bias", &m->c5b, uC, 0, 0, &bad);
    bind_f32(g, "enc.pre_encode.conv.6.weight", &m->c6w, 1, 1, uC, &bad);
    bind_f32(g, "enc.pre_encode.conv.6.bias", &m->c6b, uC, 0, 0, &bad);
    bind_matrix(g, "enc.pre_encode.out.weight", &m->pre_out_w, uC * (uint64_t) (m->n_mels / 8), ud, 0, &bad);
    bind_f32(g, "enc.pre_encode.out.bias", &m->pre_out_b, ud, 0, 0, &bad);
    if (bad || m->c0w.dims[3] != uC || c2w.dims[3] != uC || c5w.dims[3] != uC || m->c3w.dims[3] != uC ||
        m->c6w.dims[3] != uC) {
        goto fail;
    }
    m->c2_t   = transpose_taps(&c2w, 9, C);
    m->c5_t   = transpose_taps(&c5w, 9, C);
    m->blocks = (ore_block *) calloc((size_t) m->n_layers, sizeof(ore_block));
    if (!m->c2_t || !m->c5_t || !m->blocks) {
        e = "out of memory";
        goto fail;
    }
    int n_film_layers = 0, n_fddt_layers = 0;
    int ts_oom = 0;
    for (int l = 0; l < m->n_layers; ++l) {
        ore_block * b = &m->blocks[l];
        char        n[96];
#define NAME(suffix) (snprintf(n, sizeof n, "enc.blocks.%d." suffix, l), n)
        bind_f32(g, NAME("norm_ff1.weight"), &b->norm_ff1_w, ud, 0, 0, &bad);
        bind_f32(g, NAME("norm_ff1.bias"), &b->norm_ff1_b, ud, 0, 0, &bad);
        bind_matrix(g, NAME("ff1.linear1.weight"), &b->ff1_l1, ud, uff, 0, &bad);
        bind_matrix(g, NAME("ff1.linear2.weight"), &b->ff1_l2, uff, ud, 0, &bad);
        bind_f32(g, NAME("norm_attn.weight"), &b->norm_attn_w, ud, 0, 0, &bad);
        bind_f32(g, NAME("norm_attn.bias"), &b->norm_attn_b, ud, 0, 0, &bad);
        bind_matrix(g, NAME("attn.linear_q.weight"), &b->att_q, ud, ud, 0, &bad);
        bind_matrix(g, NAME("attn.linear_k.weight"), &b->att_k, ud, ud, 0, &bad);
        bind_matrix(g, NAME("attn.linear_v.weight"), &b->att_v, ud, ud, 0, &bad);
        bind_matrix(g, NAME("attn.linear_out.weight"), &b->att_out, ud, ud, 0, &bad);
        bind_matrix(g, NAME("attn.linear_pos.weight"), &b->att_pos, ud, ud, 0, &bad);
        bind_f32(g, NAME("attn.pos_bias_u"), &b->pos_u, (uint64_t) (d / m->n_heads), (uint64_t) m->n_heads, 0, &bad);
        bind_f32(g, NAME("attn.pos_bias_v"), &b->pos_v, (uint64_t) (d / m->n_heads), (uint64_t) m->n_heads, 0, &bad);
        bind_f32(g, NAME("norm_conv.weight"), &b->norm_conv_w, ud, 0, 0, &bad);
        bind_f32(g, NAME("norm_conv.bias"), &b->norm_conv_b, ud, 0, 0, &bad);
        bind_matrix(g, NAME("conv.pointwise1.weight"), &b->pw1, ud, 2 * ud, 1, &bad);
        bind_matrix(g, NAME("conv.pointwise2.weight"), &b->pw2, ud, ud, 1, &bad);
        bind_f32(g, NAME("norm_ff2.weight"), &b->norm_ff2_w, ud, 0, 0, &bad);
        bind_f32(g, NAME("norm_ff2.bias"), &b->norm_ff2_b, ud, 0, 0, &bad);
        bind_matrix(g, NAME("ff2.linear1.weight"), &b->ff2_l1, ud, uff, 0, &bad);
        bind_matrix(g, NAME("ff2.linear2.weight"), &b->ff2_l2, uff, ud, 0, &bad);
        bind_f32(g, NAME("norm_out.weight"), &b->norm_out_w, ud, 0, 0, &bad);
        bind_f32(g, NAME("norm_out.bias"), &b->norm_out_b, ud, 0, 0, &bad);
        ore_tensor dw, bw, bb, rm, rv;
        bind_f32(g, NAME("conv.depthwise.weight"), &dw, (uint64_t) m->conv_kernel, 1, ud, &bad);
        bind_f32(g, NAME("conv.bn.weight"), &bw, ud, 0, 0, &bad);
        bind_f32(g, NAME("conv.bn.bias"), &bb, ud, 0, 0, &bad);
        bind_f32(g, NAME("conv.bn.running_mean"), &rm, ud, 0, 0, &bad);
        bind_f32(g, NAME("conv.bn.running_var"), &rv, ud, 0, 0, &bad);
        if (m->enc_use_bias && !bad && !ts_oom) {
            load_opt_f32_or_f16(g, NAME("ff1.linear1.bias"), uff, 0, &b->ff1_l1_b, &bad, &ts_oom);
            load_opt_f32_or_f16(g, NAME("ff1.linear2.bias"), ud, 0, &b->ff1_l2_b, &bad, &ts_oom);
            load_opt_f32_or_f16(g, NAME("attn.linear_q.bias"), ud, 0, &b->att_q_b, &bad, &ts_oom);
            load_opt_f32_or_f16(g, NAME("attn.linear_k.bias"), ud, 0, &b->att_k_b, &bad, &ts_oom);
            load_opt_f32_or_f16(g, NAME("attn.linear_v.bias"), ud, 0, &b->att_v_b, &bad, &ts_oom);
            load_opt_f32_or_f16(g, NAME("attn.linear_out.bias"), ud, 0, &b->att_out_b, &bad, &ts_oom);
            load_opt_f32_or_f16(g, NAME("attn.linear_pos.bias"), ud, 0, &b->att_pos_b, &bad, &ts_oom);
            load_opt_f32_or_f16(g, NAME("conv.pointwise1.bias"), 2 * ud, 0, &b->pw1_b, &bad, &ts_oom);
            load_opt_f32_or_f16(g, NAME("conv.pointwise2.bias"), ud, 0, &b->pw2_b, &bad, &ts_oom);
            load_opt_f32_or_f16(g, NAME("ff2.linear1.bias"), uff, 0, &b->ff2_l1_b, &bad, &ts_oom);
            load_opt_f32_or_f16(g, NAME("ff2.linear2.bias"), ud, 0, &b->ff2_l2_b, &bad, &ts_oom);
        }
#undef NAME
        // Optional Target-Speaker FiLM & FDDT tensors (`enc.layers.{l}.spk_*`).
#define TS_NAME(suffix) (snprintf(n, sizeof n, "enc.layers.%d." suffix, l), n)
        if (!bad && !ts_oom) {
            ore_tensor probe;
            if (ore_gguf_tensor(g, TS_NAME("spk_film.w1"), &probe)) {
                const uint64_t ufd = (uint64_t) m->ts_film_dim;
                const uint64_t ufr = (uint64_t) m->ts_film_rank;
                if (m->ts_film_dim != 256 || m->ts_film_rank < 1 || m->ts_film_rank > 1024) {
                    bad = 1;
                } else {
                    load_req_f32_or_f16(g, TS_NAME("spk_film.w1"), ufd, ufr, &b->spk_film_w1, &bad, &ts_oom);
                    load_req_f32_or_f16(g, TS_NAME("spk_film.b1"), ufr, 0, &b->spk_film_b1, &bad, &ts_oom);
                    load_req_f32_or_f16(g, TS_NAME("spk_film.w2"), ufr, 2 * ud, &b->spk_film_w2, &bad, &ts_oom);
                    load_req_f32_or_f16(g, TS_NAME("spk_film.b2"), 2 * ud, 0, &b->spk_film_b2, &bad, &ts_oom);
                    if (!bad && !ts_oom) {
                        b->has_spk_film = 1;
                        m->ts_has_film  = 1;
                        ++n_film_layers;
                    }
                }
            }
            if (!bad && !ts_oom && ore_gguf_tensor(g, TS_NAME("spk_fddt.w"), &probe)) {
                const uint64_t uft = (uint64_t) m->ts_fddt_dim;
                if (m->ts_fddt_dim != 4) {
                    bad = 1;
                } else {
                    load_req_f32_or_f16(g, TS_NAME("spk_fddt.w"), uft, 2 * ud, &b->spk_fddt_w, &bad, &ts_oom);
                    load_req_f32_or_f16(g, TS_NAME("spk_fddt.b"), 2 * ud, 0, &b->spk_fddt_b, &bad, &ts_oom);
                    if (!bad && !ts_oom) {
                        b->has_spk_fddt = 1;
                        m->ts_has_fddt  = 1;
                        ++n_fddt_layers;
                    }
                }
            }
        }
#undef TS_NAME
        if (ts_oom) {
            e = "out of memory";
            goto fail;
        }
        if (bad) goto fail;
        b->dw_t     = transpose_taps(&dw, m->conv_kernel, d);
        b->bn_scale = (float *) ore_alloc((size_t) d * sizeof(float));
        b->bn_bias  = (float *) ore_alloc((size_t) d * sizeof(float));
        if (!b->dw_t || !b->bn_scale || !b->bn_bias) {
            e = "out of memory";
            goto fail;
        }
        // Batch norm at inference is one multiply and one add per channel.
        for (int c = 0; c < d; ++c) {
            const float sc = ((const float *) bw.data)[c] / sqrtf(((const float *) rv.data)[c] + 1e-5f);
            b->bn_scale[c] = sc;
            b->bn_bias[c]  = ((const float *) bb.data)[c] - ((const float *) rm.data)[c] * sc;
        }
    }
    if ((m->ts_has_film && n_film_layers == 0) || (m->ts_has_fddt && n_fddt_layers == 0)) goto fail;

    // ---- decoder: keep Q8_0 matrices mapped in place (zero copy, 4x smaller
    // than FP32, fits in L2 cache); expand non-Q8_0 matrices to FP32 ----
    {
        ore_tensor t, tb;
        bind(g, "pred.embed.weight", &t, (uint64_t) H, (uint64_t) pred_vocab, 0, &bad);
        if (bad) goto fail;
        e = "out of memory";
        if (!load_dec_mat(&t, H, &m->embed)) goto fail;
        m->lstm_b = (float *) ore_alloc((size_t) m->pred_layers * 4 * H * sizeof(float));
        if (!m->lstm_b) goto fail;
        e = "a tensor is missing or has an unexpected shape";
        for (int l = 0; l < m->pred_layers; ++l) {
            char n[64];
            for (int which = 0; which < 2; ++which) {
                snprintf(n, sizeof n, "pred.lstm.%d.%s", l, which ? "Wh" : "Wx");
                bind(g, n, &t, (uint64_t) H, (uint64_t) (4 * H), 0, &bad);
                if (bad) goto fail;
                if (!load_dec_mat(&t, H, which ? &m->lstm_wh[l] : &m->lstm_wx[l])) {
                    e = "out of memory";
                    goto fail;
                }
            }
            snprintf(n, sizeof n, "pred.lstm.%d.bias", l);
            bind_f32(g, n, &tb, (uint64_t) (4 * H), 0, 0, &bad);
            if (bad) goto fail;
            memcpy(m->lstm_b + (size_t) l * 4 * H, tb.data, (size_t) 4 * H * sizeof(float));
        }
        const uint64_t jh = (uint64_t) m->joint_hidden;
        bind(g, "joint.enc.weight", &m->enc_w_tensor, ud, jh, 0, &bad);
        bind_f32(g, "joint.enc.bias", &m->enc_b_tensor, jh, 0, 0, &bad);
        if (!bad) m->enc_b = to_f32(&m->enc_b_tensor);
        bind(g, "joint.pred.weight", &t, (uint64_t) H, jh, 0, &bad);
        if (bad) goto fail;
        if (!load_dec_mat(&t, H, &m->pred_w)) { e = "out of memory"; goto fail; }
        bind_f32(g, "joint.pred.bias", &tb, jh, 0, 0, &bad);
        if (!bad) m->pred_b = to_f32(&tb);
        bind(g, "joint.out.weight", &t, jh, (uint64_t) m->joint_n, 0, &bad);
        if (bad) goto fail;
        if (!load_dec_mat(&t, (int) jh, &m->out_w)) { e = "out of memory"; goto fail; }
        bind_f32(g, "joint.out.bias", &tb, (uint64_t) m->joint_n, 0, 0, &bad);
        if (!bad) m->out_b = to_f32(&tb);
        if (bad) goto fail;
        if (!m->enc_b || !m->pred_b || !m->out_b) {
            e = "out of memory";
            goto fail;
        }
    }
    // ---- the speech-detection head, when the model has one ----
    {
        ore_tensor pw, pb, cw, cb, ow, ob;
        int        vh = 0, vk = 0;
        float      thr = 0, ms = 0, mg = 0, smax = 0, smin = 0, spause = 0, sblock = 0;
        if (ore_gguf_tensor(g, "vad.proj.weight", &pw) && get_int(g, "stt.parakeet.vad.hidden", &vh) &&
            get_int(g, "stt.parakeet.vad.context_kernel", &vk) && key_is(g, "stt.parakeet.vad.activation", "silu") &&
            ore_gguf_f32(g, "stt.parakeet.vad.speech_threshold", &thr) &&
            ore_gguf_f32(g, "stt.parakeet.vad.min_speech_seconds", &ms) &&
            ore_gguf_f32(g, "stt.parakeet.vad.min_gap_seconds", &mg) &&
            ore_gguf_f32(g, "stt.parakeet.segmenter.max_segment_seconds", &smax) &&
            ore_gguf_f32(g, "stt.parakeet.segmenter.min_segment_seconds", &smin) &&
            ore_gguf_f32(g, "stt.parakeet.segmenter.min_pause_seconds", &spause) &&
            ore_gguf_f32(g, "stt.parakeet.segmenter.scan_block_seconds", &sblock)) {
            e = "the speech-detection head has an unexpected shape";
            if (vh < 1 || vh > 4096 || vk < 1 || vk > 63 || !(vk & 1) ||
                !isfinite(thr) || !isfinite(ms) || !isfinite(mg) ||
                !isfinite(smax) || !isfinite(smin) || !isfinite(spause) || !isfinite(sblock) ||
                ms < 0.0f || mg < 0.0f || spause < 0.0f ||
                smax < 1.0f || smax > 3600.0f || smin <= 0.0f || smin > smax ||
                sblock < smax || sblock > 3600.0f) goto fail;
            bind_f32(g, "vad.proj.weight", &pw, 1, ud, (uint64_t) vh, &bad);
            bind_f32(g, "vad.proj.bias", &pb, (uint64_t) vh, 0, 0, &bad);
            bind_f32(g, "vad.ctx.weight", &cw, (uint64_t) vk, (uint64_t) vh, (uint64_t) vh, &bad);
            bind_f32(g, "vad.ctx.bias", &cb, (uint64_t) vh, 0, 0, &bad);
            bind_f32(g, "vad.out.weight", &ow, 0, 0, 0, &bad);
            bind_f32(g, "vad.out.bias", &ob, 1, 0, 0, &bad);
            if (bad || ow.bytes != (size_t) vh * 4) goto fail;
            m->has_vad       = 1;
            m->vad_hidden    = vh;
            m->vad_kernel    = vk;
            m->vad_proj_w    = (const float *) pw.data;
            m->vad_proj_b    = (const float *) pb.data;
            m->vad_ctx_w     = (const float *) cw.data;
            m->vad_ctx_b     = (const float *) cb.data;
            m->vad_out_w     = (const float *) ow.data;
            m->vad_out_b     = ((const float *) ob.data)[0];
            m->vad_threshold = thr;
            // The file holds these as single precision; the reference uses
            // the decimal numbers they were written from.
            const float  raw[6] = { ms, mg, smax, smin, spause, sblock };
            double *     dst[6] = { &m->vad_min_speech, &m->vad_min_gap, &m->seg_max,
                                    &m->seg_min,        &m->seg_min_pause, &m->seg_scan_block };
            for (int i = 0; i < 6; ++i) {
                char buf[32];
                snprintf(buf, sizeof buf, "%.6g", (double) raw[i]);
                *dst[i] = strtod(buf, NULL);
            }
        }
    }
    // ---- optional zero-copy single-pass side heads (gracefully skipped when absent) ----
    {
        ore_tensor hw, hb;
        if (ore_gguf_tensor(g, "eot.head.weight", &hw) && ore_gguf_tensor(g, "eot.head.bias", &hb) &&
            hw.type == ORE_T_F32 && hb.type == ORE_T_F32 &&
            hw.bytes == (size_t) d * sizeof(float) && hb.bytes == sizeof(float)) {
            m->eot_w = (const float *) hw.data;
            m->eot_b = (const float *) hb.data;
            m->side_head_mask |= (1u << 2);  // ORE_HEAD_EOT
        }
        if (ore_gguf_tensor(g, "affect.head.weight", &hw) && ore_gguf_tensor(g, "affect.head.bias", &hb) &&
            hw.type == ORE_T_F32 && hb.type == ORE_T_F32 &&
            hw.bytes == (size_t) d * 2u * sizeof(float) && hb.bytes == 2u * sizeof(float)) {
            m->affect_w = (const float *) hw.data;
            m->affect_b = (const float *) hb.data;
            m->side_head_mask |= (1u << 3);  // ORE_HEAD_AFFECT
        }
        if (ore_gguf_tensor(g, "burst.head.weight", &hw) && ore_gguf_tensor(g, "burst.head.bias", &hb) &&
            hw.type == ORE_T_F32 && hb.type == ORE_T_F32 &&
            hw.bytes == (size_t) d * 3u * sizeof(float) && hb.bytes == 3u * sizeof(float)) {
            m->burst_w = (const float *) hw.data;
            m->burst_b = (const float *) hb.data;
            m->side_head_mask |= (1u << 4);  // ORE_HEAD_BURSTS
        }
        if (ore_gguf_tensor(g, "spk.head.weight", &hw) && ore_gguf_tensor(g, "spk.head.bias", &hb) &&
            hw.type == ORE_T_F32 && hb.type == ORE_T_F32 &&
            hw.bytes == (size_t) d * 256u * sizeof(float) && hb.bytes == 256u * sizeof(float)) {
            m->spk_head_w = (const float *) hw.data;
            m->spk_head_b = (const float *) hb.data;
            m->side_head_mask |= (1u << 1);  // ORE_HEAD_SPEAKER
        }
    }
    if (key_is(g, "general.name", "OpenRamble Voice v5.1") && m->joint_hidden == 640) {
        m->not_meant = &k_not_meant_v51;
        m->asks      = &k_asks_v51;
    }
    e = "the tokenizer is missing or damaged";
    if (!load_vocab(m) || m->vocab.n_tokens < pred_vocab - 1) goto fail;
    if (path) {
        const char * herr = NULL;
        if (!ore_hints_probe_beside(path, m, &m->hints, &herr)) {
            e = herr ? herr : "damaged orhint file";
            goto fail;
        }
        ore_addon_model_spec aspec;
        voice_fill_addon_spec(m, &aspec);
        ore_addon_probe_beside(path, &aspec, &m->addon);
        if (m->addon) m->addon_gen = 1u;
    }
    return m;

fail:
    if (err) *err = e;
    ore_model_close_internal(m);
    return NULL;
}

int ore_model_has_speaker_cond(const struct ore_model * m) {
    return (m && (m->ts_has_film || m->ts_has_fddt)) ? 1 : 0;
}

int ore_speaker_use_post_filter(const struct ore_model * m, int voice_lock_enabled) {
    return (voice_lock_enabled && m && !ore_model_has_speaker_cond(m)) ? 1 : 0;
}

#if !defined(_WIN32)
static pthread_mutex_t k_enc_w_mu = PTHREAD_MUTEX_INITIALIZER;
#endif

const float * ore_model_enc_w(const struct ore_model * m) {
    if (!m) return NULL;
    if (m->enc_w_tensor.type == ORE_T_F32) return (const float *) m->enc_w_tensor.data;
    struct ore_model * mut = (struct ore_model *) m;
#if !defined(_WIN32)
    float * cur = __atomic_load_n(&mut->enc_w, __ATOMIC_ACQUIRE);
    if (cur) return cur;
    pthread_mutex_lock(&k_enc_w_mu);
    cur = mut->enc_w;
    if (!cur) {
        cur = to_f32(&m->enc_w_tensor);
        __atomic_store_n(&mut->enc_w, cur, __ATOMIC_RELEASE);
    }
    pthread_mutex_unlock(&k_enc_w_mu);
    return cur;
#else
    if (!mut->enc_w) mut->enc_w = to_f32(&m->enc_w_tensor);
    return mut->enc_w;
#endif
}
