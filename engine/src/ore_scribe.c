// ore_scribe.c - the network that writes a clip down: its file, its front end,
// its encoder on the processor, and the part that writes. See
// include/ore_scribe.h.
//
// Every product runs on the kernels the recognizer uses. Nothing here is
// reached unless a program opens an ore_scribe_model. The order of the steps
// follows transcribe.cpp (MIT), whose reading of the same file is what this
// one was checked against.
#ifdef __clang__
// The app's package leaves it to the compiler to join a product and a sum, the
// tests' build forbids it. Here nobody may, so that both give the same words.
#pragma STDC FP_CONTRACT OFF
#endif
#include "ore_scribe_internal.h"

#include <stdio.h>
#include <stdlib.h>

enum {
    SCRIBE_CHUNK       = 8,           // frames of the front end worked out together
    SCRIBE_ROWS        = 16,          // weight rows unpacked at a time
    SCRIBE_PART        = 128,         // every matrix has a multiple of so many rows
    SCRIBE_MAX_SAMPLES = 16000 * 35,  // the network heard nothing longer when it was taught
    SCRIBE_FFT         = 512,
    SCRIBE_WINDOW      = 400,
    SCRIBE_HOP         = 160,
    SCRIBE_MELS        = 128,
};

// ---- the file -------------------------------------------------------------------

typedef struct {
    const ore_gguf * g;
    int              bad, oom;
} reader;

// A tensor that must be there with the given sizes; 0 stands for any.
static ore_tensor read_tensor(reader * r, const char * name, uint64_t n_in, uint64_t n_out) {
    ore_tensor t;
    memset(&t, 0, sizeof(t));
    if (!ore_gguf_tensor(r->g, name, &t) || t.dims[2] != 1 || t.dims[3] != 1 || (n_in && t.dims[0] != n_in) ||
        (n_out && t.dims[1] != n_out) || ((uintptr_t) t.data & 15u) != 0) {
        r->bad = 1;
    }
    return t;
}

static const float * read_floats(reader * r, const char * name, uint64_t n_in, uint64_t n_out) {
    const ore_tensor t = read_tensor(r, name, n_in, n_out);
    if (t.type != ORE_T_F32) r->bad = 1;
    return (const float *) t.data;
}

// The weights of a convolution, whatever axes the file gives them.
static const float * read_filters(reader * r, const char * name, uint64_t each, uint64_t n_out) {
    ore_tensor t;
    memset(&t, 0, sizeof(t));
    if (!ore_gguf_tensor(r->g, name, &t) || t.type != ORE_T_F32 || ((uintptr_t) t.data & 15u) != 0 ||
        t.dims[0] * t.dims[1] * t.dims[2] != each || t.dims[3] != n_out) {
        r->bad = 1;
    }
    return (const float *) t.data;
}

static const float * read_part(reader * r, const char * where, const char * part, uint64_t n_in) {
    char name[96];
    snprintf(name, sizeof(name), "%s.%s", where, part);
    return read_floats(r, name, n_in, 1);
}

// A weight matrix the products accept, with a bias or without.
static scribe_lin read_lin(reader * r, const char * where, const char * part, uint64_t n_in, uint64_t n_out,
                           int bias) {
    char       name[96];
    scribe_lin l;
    snprintf(name, sizeof(name), "%s%s%s.weight", where, part[0] ? "." : "", part);
    memset(&l, 0, sizeof(l));
    l.w = read_tensor(r, name, n_in, n_out);
    if (r->bad) return l;
    if (l.w.dims[0] > SCRIBE_MAX_WIDTH || l.w.dims[1] > SCRIBE_MAX_WIDTH || l.w.dims[1] % SCRIBE_PART != 0 ||
        l.w.dims[0] % ORE_Q3K_BLOCK != 0 || l.w.type == ORE_T_Q6_K) {
        r->bad = 1;
    }
    if (!bias) return l;
    snprintf(name, sizeof(name), "%s%s%s.bias", where, part[0] ? "." : "", part);
    l.b = read_floats(r, name, r->bad ? 0 : l.w.dims[1], 1);
    return l;
}

static scribe_ff read_ff(reader * r, const char * where, const char * norm, const char * part, uint64_t d, int bias) {
    char      name[96];
    scribe_ff f;
    memset(&f, 0, sizeof(f));
    snprintf(name, sizeof(name), "%s.%s", where, part);
    f.norm = read_part(r, where, norm, d);
    f.gate = read_lin(r, name, "gate_proj", d, 0, bias);
    if (r->bad) return f;
    f.wide = (int) f.gate.w.dims[1];
    f.up   = read_lin(r, name, "up_proj", d, (uint64_t) f.wide, bias);
    f.down = read_lin(r, name, "down_proj", (uint64_t) f.wide, d, bias);
    return f;
}

// A number of the file's description.
static int read_number(reader * r, const char * key, int least, int most) {
    char     name[96];
    uint32_t v = 0;
    snprintf(name, sizeof(name), "stt.cohere_v2.%s", key);
    if (!ore_gguf_u32(r->g, name, &v) || v < (uint32_t) least || v > (uint32_t) most) {
        r->bad = 1;
        return least;
    }
    return (int) v;
}

static float read_float(reader * r, const char * key) {
    char  name[96];
    float v = 0.0f;
    snprintf(name, sizeof(name), "stt.cohere_v2.%s", key);
    if (!ore_gguf_f32(r->g, name, &v) || !(v > 0.0f)) r->bad = 1;
    return v;
}

// The one way this code knows to do a step.
static void expect(reader * r, const char * key, const char * value) {
    char         name[96];
    const char * s;
    size_t       n;
    snprintf(name, sizeof(name), "stt.cohere_v2.%s", key);
    if (!ore_gguf_str(r->g, name, &s, &n) || n != strlen(value) || memcmp(s, value, n) != 0) r->bad = 1;
}

static float * make(reader * r, size_t n) {
    float * p = r->bad || r->oom ? NULL : (float *) ore_alloc(n * sizeof(float));
    if (!p) r->oom |= !r->bad;
    return p;
}

// [n][taps] to [taps][n]
static float * turned(reader * r, const float * w, int n, int taps) {
    float * out = make(r, (size_t) n * (size_t) taps);
    if (!out) return NULL;
    for (int c = 0; c < n; ++c) {
        for (int j = 0; j < taps; ++j) out[(size_t) j * n + c] = w[(size_t) c * taps + j];
    }
    return out;
}

static void read_layer(reader * r, ore_scribe_model * m, int number) {
    scribe_layer * l = &m->layers[number];
    const int      w = m->width;
    const uint64_t d = (uint64_t) w, a = (uint64_t) m->head * (uint64_t) m->heads;
    char           where[48], name[96];
    snprintf(where, sizeof(where), "enc.blocks.%d", number);
    l->ff1       = read_ff(r, where, "norm_ff1.weight", "ff1", d, 1);
    l->ff2       = read_ff(r, where, "norm_ff2.weight", "ff2", d, 1);
    l->att_norm  = read_part(r, where, "norm_attn.weight", d);
    l->q         = read_lin(r, where, "attn.linear_q", d, a, 0);
    l->k         = read_lin(r, where, "attn.linear_k", d, a, 0);
    l->v         = read_lin(r, where, "attn.linear_v", d, a, 0);
    l->att_out   = read_lin(r, where, "attn.linear_out", a, d, 1);
    l->q_norm    = read_part(r, where, "attn.q_norm.weight", (uint64_t) m->head);
    l->k_norm    = read_part(r, where, "attn.k_norm.weight", (uint64_t) m->head);
    l->conv_norm = read_part(r, where, "norm_conv.weight", d);
    l->conv_in   = read_lin(r, where, "conv.pointwise1", d, 2 * d, 1);
    l->conv_out  = read_lin(r, where, "conv.pointwise2", d, d, 1);

    ore_tensor t;
    memset(&t, 0, sizeof(t));
    snprintf(name, sizeof(name), "%s.conv.depthwise.weight", where);
    if (!ore_gguf_tensor(r->g, name, &t) || t.type != ORE_T_F32 || t.dims[0] != (uint64_t) m->n_taps ||
        t.dims[1] != 1 || t.dims[2] != d || t.dims[3] != 1) {
        r->bad = 1;
        return;
    }
    l->taps                = turned(r, (const float *) t.data, w, m->n_taps);
    l->conv_scale          = make(r, (size_t) w);
    l->conv_shift          = make(r, (size_t) w);
    const float * bias     = read_part(r, where, "conv.depthwise.bias", d);
    const float * gamma    = read_part(r, where, "conv.bn.weight", d);
    const float * beta     = read_part(r, where, "conv.bn.bias", d);
    const float * mean     = read_part(r, where, "conv.bn.running_mean", d);
    const float * variance = read_part(r, where, "conv.bn.running_var", d);
    if (r->bad || r->oom) return;
    for (int i = 0; i < w; ++i) {
        const double scale = gamma[i] / sqrt((double) variance[i] + 1e-5);
        l->conv_scale[i]   = (float) scale;
        l->conv_shift[i]   = (float) (((double) bias[i] - mean[i]) * scale + beta[i]);
    }
}

static void read_writer(reader * r, ore_scribe_model * m, int number) {
    scribe_writer * l = &m->writers[number];
    const uint64_t  d = (uint64_t) m->w_width, h = (uint64_t) m->w_head;
    const uint64_t  q = h * (uint64_t) m->w_heads, kv = h * (uint64_t) m->w_kv;
    char            where[48];
    snprintf(where, sizeof(where), "dec.blocks.%d", number);
    l->self_norm    = read_part(r, where, "norm_self.weight", d);
    l->self_q       = read_lin(r, where, "self_attn.q", d, q, 0);
    l->self_k       = read_lin(r, where, "self_attn.k", d, kv, 0);
    l->self_v       = read_lin(r, where, "self_attn.v", d, kv, 0);
    l->self_out     = read_lin(r, where, "self_attn.out", q, d, 0);
    l->self_q_norm  = read_part(r, where, "self_attn.q_norm.weight", h);
    l->self_k_norm  = read_part(r, where, "self_attn.k_norm.weight", h);
    l->cross_norm   = read_part(r, where, "norm_cross.weight", d);
    l->cross_q      = read_lin(r, where, "cross_attn.q", d, q, 0);
    l->cross_k      = read_lin(r, where, "cross_attn.k", d, q, 0);
    l->cross_v      = read_lin(r, where, "cross_attn.v", d, q, 0);
    l->cross_out    = read_lin(r, where, "cross_attn.out", q, d, 0);
    l->cross_q_norm = read_part(r, where, "cross_attn.q_norm.weight", h);
    l->cross_k_norm = read_part(r, where, "cross_attn.k_norm.weight", h);
    l->ff           = read_ff(r, where, "norm_ff.weight", "ffn", d, 0);
}

static void read_front(reader * r, ore_scribe_model * m) {
    m->ch            = read_number(r, "encoder.subsampling_channels", 16, 1024);
    const uint64_t c = (uint64_t) m->ch;
    if (m->ch % 16 != 0) r->bad = 1;
    m->c1_w = read_filters(r, "enc.pre_encode.conv.0.weight", 9, c);
    m->c1_b = read_floats(r, "enc.pre_encode.conv.0.bias", c, 1);
    for (int i = 0; i < 2 && !r->bad; ++i) {
        char          name[64];
        const int     dw = 2 + 3 * i;
        snprintf(name, sizeof(name), "enc.pre_encode.conv.%d.weight", dw);
        const float * w = read_filters(r, name, 9, c);
        if (!r->bad) m->dw_w[i] = turned(r, w, m->ch, 9);
        snprintf(name, sizeof(name), "enc.pre_encode.conv.%d.bias", dw);
        m->dw_b[i] = read_floats(r, name, c, 1);
        snprintf(name, sizeof(name), "enc.pre_encode.conv.%d.weight", dw + 1);
        m->pw_w[i] = read_filters(r, name, c, c);
        snprintf(name, sizeof(name), "enc.pre_encode.conv.%d.bias", dw + 1);
        m->pw_b[i] = read_floats(r, name, c, 1);
    }
    m->bands     = SCRIBE_MELS / 8;
    m->front_out = read_lin(r, "enc.pre_encode.out", "", c * (uint64_t) m->bands, (uint64_t) m->width, 1);
}

static void read_encoder(reader * r, ore_scribe_model * m) {
    expect(r, "encoder.ffn_act", "swiglu_silu");
    expect(r, "encoder.norm", "rms_norm");
    expect(r, "encoder.rope_style", "neox");
    expect(r, "encoder.conv_act", "silu");
    expect(r, "encoder.subsampling_act", "silu");
    m->n_layers  = read_number(r, "encoder.n_layers", 1, SCRIBE_MAX_LAYERS);
    m->width     = read_number(r, "encoder.d_model", 256, SCRIBE_MAX_WIDTH / 2);
    m->heads     = read_number(r, "encoder.n_heads", 1, 64);
    m->head      = read_number(r, "encoder.head_dim", 16, SCRIBE_MAX_HEAD);
    m->n_taps    = read_number(r, "encoder.conv_kernel", 1, SCRIBE_MAX_TAPS);
    m->eps       = read_float(r, "encoder.rms_norm_eps");
    m->turn_base = read_float(r, "encoder.rope_theta");
    if (read_number(r, "encoder.subsampling_factor", 1, 64) != 8 || m->n_taps % 2 == 0 || m->head % 16 != 0) r->bad = 1;
    if (read_float(r, "encoder.ffn_residual_scale") != 0.5f) r->bad = 1;
    if (r->bad) return;
    read_front(r, m);
    for (int i = 0; i < m->n_layers && !r->bad && !r->oom; ++i) read_layer(r, m, i);
    m->end_norm = read_floats(r, "enc.final_norm.weight", (uint64_t) m->width, 1);
}

// A row of the file's Q6_K table of pieces.
static void unpack_q6k(const uint8_t * w, size_t blocks, float * out) {
    for (; blocks > 0; --blocks, w += ORE_Q6K_BYTES, out += ORE_Q6K_BLOCK) {
        const float d = ore_f16_to_f32(ore_rd16(w + 208));
        for (int i = 0; i < ORE_Q6K_BLOCK; ++i) {
            const uint8_t * low  = w + (i >> 7) * 64 + (i & 63), * top = w + 128 + (i >> 7) * 32 + (i & 31);
            const int       half = (low[0] >> (i & 64 ? 4 : 0)) & 15;
            const int       q    = (half | ((top[0] >> (2 * ((i >> 5) & 3))) & 3) << 4) - 32;
            out[i]               = d * (float) (int8_t) w[192 + (i >> 4)] * (float) q;
        }
    }
}

static void piece_vector(const ore_scribe_model * m, int piece, float * out) {
    const size_t n = (size_t) m->w_width;
    if (m->embed.type == ORE_T_F32) {
        memcpy(out, (const float *) m->embed.data + (size_t) piece * n, n * sizeof(float));
    } else {
        const size_t blocks = n / ORE_Q6K_BLOCK;
        unpack_q6k(m->embed.data + (size_t) piece * blocks * ORE_Q6K_BYTES, blocks, out);
    }
}

// The table of pieces is also the last matrix. A product reads it as Q8_0,
// which is finer than what the file has.
static void make_scores(reader * r, ore_scribe_model * m) {
    const size_t blocks = (size_t) m->w_width / ORE_Q80_BLOCK, bytes = blocks * ORE_Q80_BYTES;
    m->scores           = (uint8_t *) ore_alloc((size_t) m->n_words * bytes);
    float *  row        = (float *) ore_alloc((size_t) m->w_width * sizeof(float));
    if (!m->scores || !row) {
        ore_free(row);
        r->oom = 1;
        return;
    }
    for (int p = 0; p < m->n_words; ++p) {
        uint8_t * out = m->scores + (size_t) p * bytes;
        piece_vector(m, p, row);
        for (size_t b = 0; b < blocks; ++b, out += ORE_Q80_BYTES) {
            // The scale is rounded to half precision, so the values are found for the rounded one.
            float most = 0.0f;
            for (int i = 0; i < ORE_Q80_BLOCK; ++i) most = ORE_MAX(most, fabsf(row[b * ORE_Q80_BLOCK + i]));
            const uint16_t half = ore_f32_to_f16(most / 127.0f);
            const float    unit = ore_f16_to_f32(half);
            memcpy(out, &half, 2);
            for (int i = 0; i < ORE_Q80_BLOCK; ++i) {
                const float v = unit > 0.0f ? nearbyintf(row[b * ORE_Q80_BLOCK + i] / unit) : 0.0f;
                out[2 + i]    = (uint8_t) (int8_t) (v > 127.0f ? 127.0f : v < -127.0f ? -127.0f : v);
            }
        }
    }
    ore_free(row);
}

static void read_decoder(reader * r, ore_scribe_model * m) {
    expect(r, "decoder.ffn_act", "swiglu_silu");
    expect(r, "decoder.rope_style", "neox");
    m->n_writers   = read_number(r, "decoder.n_layers", 1, SCRIBE_MAX_WRITERS);
    m->w_width     = read_number(r, "decoder.d_model", 256, SCRIBE_MAX_WIDTH / 2);
    m->w_heads     = read_number(r, "decoder.n_heads", 1, 64);
    m->w_kv        = read_number(r, "decoder.n_kv_heads", 1, 64);
    m->w_head      = read_number(r, "decoder.head_dim", 16, SCRIBE_MAX_HEAD);
    m->w_eps       = read_float(r, "decoder.rms_norm_eps");
    m->w_turn_base = read_float(r, "decoder.rope_theta");
    m->longest     = read_number(r, "generation.max_length", 16, 1 << 16);
    m->longest     = ORE_MIN(m->longest, SCRIBE_MAX_PIECES);
    if (read_number(r, "decoder.cross_n_heads", 1, 64) != m->w_heads || m->w_heads % m->w_kv != 0 ||
        m->w_head % 16 != 0) {
        r->bad = 1;
    }
    if (r->bad) return;
    m->to_words   = read_lin(r, "enc_dec_proj", "", (uint64_t) m->width, (uint64_t) m->w_width, 0);
    m->embed      = read_tensor(r, "dec.embed.token.weight", (uint64_t) m->w_width, 0);
    m->w_end_norm = read_floats(r, "dec.final_norm.weight", (uint64_t) m->w_width, 1);
    if (r->bad || (m->embed.type != ORE_T_Q6_K && m->embed.type != ORE_T_F32) || m->embed.dims[1] < 16 ||
        m->embed.dims[1] > 1u << 18 || m->embed.dims[1] % SCRIBE_PART != 0) {
        r->bad = 1;
        return;
    }
    m->n_words = (int) m->embed.dims[1];
    for (int i = 0; i < m->n_writers && !r->bad; ++i) read_writer(r, m, i);
    if (!r->bad && !r->oom) make_scores(r, m);
}

// Where the table says which piece has these letters: its number and one, or 0
// when none has.
static uint32_t * place_of_piece(const ore_scribe_model * m, const char * p, size_t len) {
    uint32_t h = 2166136261u;
    for (size_t i = 0; i < len; ++i) h = (h ^ (unsigned char) p[i]) * 16777619u;
    for (h ^= h >> 15;; ++h) {
        uint32_t *     at = &m->places[h & (m->n_places - 1)];
        const uint32_t id = *at - 1;
        if (*at == 0 || (m->piece_len[id] == len && memcmp(m->piece[id], p, len) == 0)) return at;
    }
}

// Every piece that can stand in a text. Half of the table stays free, so a
// search always ends. 0 when out of memory.
static int make_places(ore_scribe_model * m) {
    m->n_places = 4;
    while (m->n_places < 2 * (uint32_t) m->n_words) m->n_places *= 2;
    m->places = (uint32_t *) calloc((size_t) m->n_places, sizeof(uint32_t));
    if (!m->places) return 0;
    for (int i = 0; i < m->n_words; ++i) {
        if (m->piece_kind[i] != PIECE_LETTERS && m->piece_kind[i] != PIECE_BYTE) continue;
        uint32_t * at = place_of_piece(m, m->piece[i], m->piece_len[i]);
        if (*at == 0) *at = (uint32_t) i + 1;
    }
    return 1;
}

static void read_pieces(reader * r, ore_scribe_model * m) {
    uint64_t       n = 0;
    uint32_t       end;
    const uint64_t v = (uint64_t) m->n_words;
    if (!ore_gguf_str_array(r->g, "tokenizer.ggml.tokens", &n) || n != v ||
        !ore_gguf_u32(r->g, "tokenizer.ggml.eos_token_id", &end) || end >= v) {
        r->bad = 1;
        return;
    }
    m->end      = (int) end;
    m->n_prompt = ore_gguf_u32_array(r->g, "stt.cohere_v2.prompt.prefix_token_ids", m->prompt, SCRIBE_MAX_PROMPT - 2);
    uint32_t style[8];
    if (m->n_prompt < 1 || m->n_prompt > SCRIBE_MAX_PROMPT - 2 ||
        ore_gguf_u32_array(r->g, "stt.cohere_v2.prompt.transcript_style_token_ids", style, 8) < 1 ||
        !ore_gguf_u32(r->g, "stt.cohere_v2.prompt.auto_language_token_id", &m->any_language) || m->any_language >= v) {
        r->bad = 1;
        return;
    }
    m->prompt[m->n_prompt++] = style[0];  // what was said, word for word
    for (int i = 0; i < m->n_prompt; ++i) r->bad |= m->prompt[i] >= v;

    m->piece      = (const char **) calloc((size_t) n, sizeof(char *));
    m->piece_len  = (uint32_t *) calloc((size_t) n, sizeof(uint32_t));
    m->piece_kind = (uint32_t *) calloc((size_t) n, sizeof(uint32_t));
    if (!m->piece || !m->piece_len || !m->piece_kind) {
        r->oom = 1;
        return;
    }
    if (ore_gguf_u32_array(r->g, "tokenizer.ggml.token_type", m->piece_kind, (int) n) != (int) n) r->bad = 1;
    for (uint64_t i = 0; i < n && !r->bad; ++i) {
        size_t len;
        if (!ore_gguf_str_array_item(r->g, "tokenizer.ggml.tokens", i, &m->piece[i], &len) || len > 1024) r->bad = 1;
        m->piece_len[i] = r->bad ? 0 : (uint32_t) len;
    }
    if (!r->bad && !make_places(m)) r->oom = 1;
    // The first look makes the file's list of languages. Afterwards readings only
    // read it, so several sessions may use one model at once.
    const char * languages = "stt.cohere_v2.prompt.languages", * first;
    size_t       len;
    if (!r->bad && !r->oom && ore_gguf_str_array(r->g, languages, &n) && n &&
        !ore_gguf_str_array_item(r->g, languages, 0, &first, &len)) r->oom = 1;
}

static void read_model(reader * r, ore_scribe_model * m) {
    const char * arch;
    size_t       n;
    if (!ore_gguf_str(r->g, "general.architecture", &arch, &n) || n != 9 || memcmp(arch, "cohere_v2", 9)) {
        r->bad = 1;
        return;
    }
    static const struct {
        const char * key;
        uint32_t     value;
    } sound[] = { { "stt.frontend.num_mels", SCRIBE_MELS },
                  { "stt.frontend.sample_rate", 16000 },
                  { "stt.frontend.n_fft", SCRIBE_FFT },
                  { "stt.frontend.win_length", SCRIBE_WINDOW },
                  { "stt.frontend.hop_length", SCRIBE_HOP } };
    for (size_t i = 0; i < sizeof(sound) / sizeof(sound[0]); ++i) {
        uint32_t v = 0;
        if (!ore_gguf_u32(r->g, sound[i].key, &v) || v != sound[i].value) r->bad = 1;
    }
    float emphasis = 0.0f, low = -1.0f, high = 0.0f;
    if (!ore_gguf_f32(r->g, "stt.frontend.pre_emphasis", &emphasis) ||
        !ore_gguf_f32(r->g, "stt.frontend.f_min", &low) || !ore_gguf_f32(r->g, "stt.frontend.f_max", &high) ||
        !(low >= 0.0f && high > low && high <= 8000.0f)) {
        r->bad = 1;
    }
    if (r->bad) return;
    if (!ore_mel_init(&m->mel, 16000, SCRIBE_FFT, SCRIBE_WINDOW, SCRIBE_HOP, SCRIBE_MELS, low, high, emphasis)) {
        r->oom = 1;
        return;
    }
    read_encoder(r, m);
    if (!r->bad && !r->oom) read_decoder(r, m);
    if (!r->bad && !r->oom) read_pieces(r, m);
}

ore_scribe_model * ore_scribe_model_open(const char * path, const char ** error) {
    if (error) *error = "no file named";
    if (!path) return NULL;
    ore_scribe_model * m = (ore_scribe_model *) calloc(1, sizeof(*m));
    if (!m) {
        if (error) *error = "out of memory";
        return NULL;
    }
#if ORE_SCRIBE_METAL
    m->refs = 1;
#endif
    m->g = ore_gguf_open_packed(path, error);
    if (!m->g) {
        ore_scribe_model_close(m);
        return NULL;
    }
    reader r = { m->g, 0, 0 };
    read_model(&r, m);
    if (r.bad || r.oom) {
        if (error) *error = r.oom ? "out of memory" : "not a model of this kind, or a tensor is missing";
        ore_scribe_model_close(m);
        return NULL;
    }
    if (error) *error = NULL;
    return m;
}

void ore_scribe_model_close(ore_scribe_model * m) {
    if (!m) return;
#if ORE_SCRIBE_METAL
    if (__atomic_sub_fetch(&m->refs, 1, __ATOMIC_ACQ_REL)) return;
#endif
    for (int i = 0; i < SCRIBE_MAX_LAYERS; ++i) {
        ore_free(m->layers[i].taps);
        ore_free(m->layers[i].conv_scale);
        ore_free(m->layers[i].conv_shift);
    }
    ore_free(m->dw_w[0]);
    ore_free(m->dw_w[1]);
    ore_free(m->scores);
    ore_mel_free(&m->mel);
    free((void *) m->piece);
    free(m->piece_len);
    free(m->piece_kind);
    free(m->places);
    ore_gguf_close(m->g);
    free(m);
}

void ore_scribe_model_read_ahead(const ore_scribe_model * m) {
    if (m) ore_gguf_read_ahead(m->g);
}

// The piece that names a language to the network, or -1.
static int language_piece(const ore_scribe_model * m, const char * language) {
    uint32_t   ids[64];
    uint64_t   n   = 0;
    const int  got = ore_gguf_u32_array(m->g, "stt.cohere_v2.prompt.language_token_ids", ids, 64);
    if (!language) return (int) m->any_language;
    if (got < 1 || got > 64 || !ore_gguf_str_array(m->g, "stt.cohere_v2.prompt.languages", &n) || n != (uint64_t) got) {
        return -1;
    }
    for (int i = 0; i < got; ++i) {
        const char * s;
        size_t       len;
        if (ore_gguf_str_array_item(m->g, "stt.cohere_v2.prompt.languages", (uint64_t) i, &s, &len) &&
            len == strlen(language) && memcmp(s, language, len) == 0) {
            return ids[i] < (uint32_t) m->n_words ? (int) ids[i] : -1;
        }
    }
    return -1;
}

int ore_scribe_model_knows(const ore_scribe_model * m, const char * language) {
    return m && language && language_piece(m, language) >= 0;
}

// ---- products -------------------------------------------------------------------

// Room in a buffer; a refusal is remembered and ends the reading at its next
// step. Called from the calling thread only.
static float * need(ore_scribe * s, ore_buf * b, size_t n) {
    float * p = ore_buf_need(b, n);
    if (!p) s->oom = 1;
    return p;
}

typedef struct {
    const ore_tensor * w;
    const float *      b;
    float *            y;
} part;

// One input for every part: y[t * stride + r] = w[r] x[t] + b[r].
typedef struct {
    ore_scribe *  s;
    const float * x;
    size_t        xstride;
    int           rows, n_in;
    const part *  parts;
    size_t        stride;
    float *       packed;
} product;

static void job_quantize_q8k(void * v, int begin, int end, int th) {
    product * p = (product *) v;
    (void) th;
    p->s->k->quantize_q8k(p->x, p->xstride, begin, end, &p->s->q8k);
}

static void job_quantize_q80(void * v, int begin, int end, int th) {
    product * p = (product *) v;
    (void) th;
    p->s->k->quantize_q80(p->x, p->xstride, begin, end, &p->s->q80);
}

static void job_pack(void * v, int begin, int end, int th) {
    product * p = (product *) v;
    (void) th;
    ore_pack16(p->x, p->xstride, p->rows, p->n_in, begin, end, p->packed);
}

static void multiply_rows(const product * p, const part * a, int r0, int r1, scribe_thread * ts) {
    ore_scribe *        s = p->s;
    const ore_kernels * k = s->k;
    if (a->w->type == ORE_T_Q4_K) {
        k->gemm_q4k(a->w->data, p->n_in, r0, r1, &s->q8k, a->y, p->stride);
        return;
    }
    if (a->w->type != ORE_T_Q3_K && a->w->type != ORE_T_Q8_0) {
        k->gemm_f32(a->w->data, a->w->type == ORE_T_F16, (size_t) p->n_in, p->n_in, r0, r1, p->packed, p->rows, a->y,
                    p->stride, ts->f.p);
        return;
    }
    const size_t blocks = (size_t) p->n_in / ORE_Q3K_BLOCK, row = (size_t) p->n_in / ORE_Q80_BLOCK * ORE_Q80_BYTES;
    const int    step   = a->w->type == ORE_T_Q3_K ? SCRIBE_ROWS : r1 - r0;
    for (int r = r0; r < r1; r += step) {
        const int       n = ORE_MIN(step, r1 - r);
        const uint8_t * w = a->w->data + (size_t) r * row;
        if (a->w->type == ORE_T_Q3_K) {
            k->q3k_to_q80(a->w->data + (size_t) r * blocks * ORE_Q3K_BYTES, (size_t) n * blocks, ts->rows);
            w = ts->rows;
        }
        if (p->rows == 1) {
            k->gemv_q80(w, n, p->n_in, s->xq, s->xd, a->y + r);
        } else {
            k->gemm_q80(w, p->n_in, 0, n, &s->q80, a->y + r, p->stride);
        }
    }
}

// Rows of all parts are counted through.
static void job_multiply(void * v, int begin, int end, int th) {
    const product * p = (const product *) v;
    for (const part * a = p->parts; begin < end; ++a) {
        const int rows = (int) a->w->dims[1], last = ORE_MIN(end, rows);
        if (begin < last) {
            multiply_rows(p, a, begin, last, &p->s->ts[th]);
            for (int t = 0; a->b && t < p->rows; ++t) {
                float * y = a->y + (size_t) t * p->stride;
                for (int r = begin; r < last; ++r) y[r] += a->b[r];
            }
        }
        begin = ORE_MAX(begin, rows) - rows;
        end -= rows;
    }
}

static void multiply(ore_scribe * s, const float * x, size_t xstride, int rows, const part * parts, int n_parts,
                     size_t stride) {
    if (s->oom) return;
    const int n_in   = (int) parts[0].w->dims[0];
    const int blocks = ore_frame_blocks(rows);
    product   p      = { s, x, xstride, rows, n_in, parts, stride, NULL };
    int       q8k = 0, q80 = 0, floats = 0, total = 0;
    for (int i = 0; i < n_parts; ++i) {
        const uint32_t type = parts[i].w->type;
        q8k |= type == ORE_T_Q4_K;
        q80 |= type == ORE_T_Q3_K || type == ORE_T_Q8_0;
        floats |= type == ORE_T_F32 || type == ORE_T_F16;
        total += (int) parts[i].w->dims[1];
    }
    if (q8k) s->oom |= !ore_qact_reserve(&s->q8k, rows, n_in, ORE_Q4K_BLOCK);
    if (q80 && rows > 1) s->oom |= !ore_qact_reserve(&s->q80, rows, n_in, ORE_Q80_BLOCK);
    if (floats) p.packed = need(s, &s->buf[SB_PACK], (size_t) blocks * (size_t) n_in * ORE_FB);
    for (int t = 0; t < s->threads; ++t) {
        scribe_thread * ts = &s->ts[t];
        const size_t    n  = (size_t) SCRIBE_ROWS * (size_t) n_in / ORE_Q80_BLOCK * ORE_Q80_BYTES;
        if (floats) need(s, &ts->f, (size_t) 6 * (size_t) n_in);
        if (q80 && ts->rows_cap < n) {
            ore_free(ts->rows);
            ts->rows     = (uint8_t *) ore_alloc(n);
            ts->rows_cap = ts->rows ? n : 0;
            s->oom |= !ts->rows;
        }
    }
    if (s->oom) return;
    if (q8k) ore_parallel_for(s->pool, blocks, 1, job_quantize_q8k, &p);
    if (q80 && rows > 1) ore_parallel_for(s->pool, blocks, 1, job_quantize_q80, &p);
    if (q80 && rows == 1) {
        ore_quantize_vec_q80(x, n_in, s->xq, s->xd);
        // Many rows have their scales in half precision, so one alone does too.
        for (int b = 0; b < n_in / ORE_Q80_BLOCK; ++b) s->xd[b] = ore_f16_to_f32(ore_f32_to_f16(s->xd[b]));
    }
    if (floats) ore_parallel_for(s->pool, blocks, 1, job_pack, &p);
    // Every part has a multiple of SCRIBE_PART rows, so no chunk lies in two.
    ore_parallel_for(s->pool, total, rows == 1 ? SCRIBE_PART : 32, job_multiply, &p);
}

static void multiply_lin(ore_scribe * s, const scribe_lin * l, const float * x, size_t xstride, int rows, float * y) {
    const part a = { &l->w, l->b, y };
    multiply(s, x, xstride, rows, &a, 1, (size_t) l->w.dims[1]);
}

// ---- steps of both parts ----------------------------------------------------------

// y = g x / rms(x)
static void rms_norm(const float * x, float * y, int n, const float * g, double eps) {
    float a[16] = { 0 };
    for (int i = 0; i < n; i += 16) {
        for (int j = 0; j < 16; ++j) a[j] += x[i + j] * x[i + j];
    }
    double sum = 0.0;
    for (int j = 0; j < 16; ++j) sum += a[j];
    const float f = (float) (1.0 / sqrt(sum / n + eps));
    for (int i = 0; i < n; ++i) y[i] = x[i] * f * g[i];
}

// Turns one head's vector by its place: the first half against the second.
static void turn(float * q, const float * c, int head) {
    const int     h = head / 2;
    const float * s = c + h;
    for (int i = 0; i < h; ++i) {
        const float a = q[i], b = q[h + i];
        q[i]     = a * c[i] - b * s[i];
        q[h + i] = b * c[i] + a * s[i];
    }
}

void ore_scribe_make_turns(float * out, int first, int n, int head, double base) {
    for (int t = 0; t < n; ++t) {
        for (int i = 0; i < head / 2; ++i) {
            const double a                        = (first + t) * pow(base, -2.0 * i / head);
            out[(size_t) t * head + i]            = (float) cos(a);
            out[(size_t) t * head + head / 2 + i] = (float) sin(a);
        }
    }
}

// ---- the front end ----------------------------------------------------------------

typedef struct {
    ore_scribe *  s;
    const float * mel;  // [SCRIBE_MELS][stride]
    int           stride, L, T1, T2, T;
    float *       flat;  // [T][channels * bands]
} sound;

// y = silu(w x + b) for a few rows on one thread.
static void mix_channels(const ore_scribe * s, scribe_thread * ts, const float * w, const float * b, int n_in,
                         const float * x, int rows, float * y) {
    const int c = s->m->ch;
    ore_pack16(x, (size_t) n_in, rows, n_in, 0, ore_frame_blocks(rows), ts->packed.p);
    s->k->gemm_f32(w, 0, (size_t) n_in, n_in, 0, c, ts->packed.p, rows, y, (size_t) c, ts->f.p);
    for (int r = 0; r < rows; ++r) {
        for (int i = 0; i < c; ++i) y[(size_t) r * c + i] += b[i];
    }
    s->k->silu(y, (size_t) rows * (size_t) c);
}

// One depthwise convolution with steps of two, and the channels mixed. x holds
// frames [x0, x0 + ...) of `T` with `bands` bands each; frames [begin, end) come out.
static void halve(const ore_scribe * s, scribe_thread * ts, int which, const float * x, int x0, int T, int bands,
                  int begin, int end, float * y) {
    const ore_scribe_model * m = s->m;
    const int                c = m->ch, out = bands / 2;
    float *                  d = ts->tmp3.p;
    for (int t = begin; t < end; ++t) {
        for (int f = 0; f < out; ++f) {
            const float * taps[9];
            for (int i = 0; i < 9; ++i) {
                const int tt = 2 * t + i / 3 - 1, ff = 2 * f + i % 3 - 1;
                taps[i] = tt >= 0 && tt < T && ff >= 0 && ff < bands
                              ? x + ((size_t) (tt - x0) * (size_t) bands + (size_t) ff) * (size_t) c
                              : NULL;
            }
            s->k->dwconv_bias(taps, m->dw_w[which], 9, c, m->dw_b[which],
                              d + ((size_t) (t - begin) * (size_t) out + (size_t) f) * (size_t) c);
        }
    }
    mix_channels(s, ts, m->pw_w[which], m->pw_b[which], c, d, (end - begin) * out, y);
}

// Frames [begin, end) of 80 ms from the spectrum, SCRIBE_CHUNK at most: what
// lies between the steps would be large for a whole clip.
static void make_frames(const sound * j, scribe_thread * ts, int begin, int end) {
    const ore_scribe *       s  = j->s;
    const ore_scribe_model * m  = s->m;
    const int                c = m->ch, b1 = SCRIBE_MELS / 2, b2 = b1 / 2, b3 = m->bands;
    const int                lo2 = ORE_MAX(0, 2 * begin - 1), hi2 = ORE_MIN(j->T2, 2 * end);
    const int                lo1 = ORE_MAX(0, 2 * lo2 - 1), hi1 = ORE_MIN(j->T1, 2 * hi2);
    float *                  p = ts->tmp3.p;
    for (int t = lo1; t < hi1; ++t) {
        for (int f = 0; f < b1; ++f, p += 9) {
            for (int i = 0; i < 9; ++i) {
                const int tt = 2 * t + i / 3 - 1, ff = 2 * f + i % 3 - 1;
                p[i] = tt >= 0 && tt < j->L && ff >= 0 && ff < SCRIBE_MELS ? j->mel[(size_t) ff * j->stride + tt] : 0.0f;
            }
        }
    }
    mix_channels(s, ts, m->c1_w, m->c1_b, 9, ts->tmp3.p, (hi1 - lo1) * b1, ts->tmp.p);
    halve(s, ts, 0, ts->tmp.p, lo1, j->T1, b1, lo2, hi2, ts->tmp2.p);
    halve(s, ts, 1, ts->tmp2.p, lo2, j->T2, b2, begin, end, ts->tmp4.p);
    // A frame lists its bands channel by channel.
    for (int t = begin; t < end; ++t) {
        const float * x = ts->tmp4.p + (size_t) (t - begin) * b3 * c;
        float *       y = j->flat + (size_t) t * b3 * c;
        for (int f = 0; f < b3; ++f) {
            for (int i = 0; i < c; ++i) y[(size_t) i * b3 + f] = x[(size_t) f * c + i];
        }
    }
}

static void job_sound(void * v, int begin, int end, int th) {
    const sound * j = (const sound *) v;
    for (int i = begin; i < end; ++i) {
        make_frames(j, &j->s->ts[th], i * SCRIBE_CHUNK, ORE_MIN(j->T, (i + 1) * SCRIBE_CHUNK));
    }
}

// Samples to frames of 80 ms, [T][channels * bands]. Returns how many, 0 when
// there is nothing to read or no memory.
static int front_end(ore_scribe * s, const float * samples, int n, float ** out) {
    const ore_scribe_model * m = s->m;
    const int                L = n / SCRIBE_HOP;
    if (L < 2) return 0;
    const int     T1 = (L + 1) / 2, T2 = (T1 + 1) / 2, T = (T2 + 1) / 2, frames = ore_mel_frames(&m->mel, n);
    const size_t  c = (size_t) m->ch, flat = c * (size_t) m->bands;
    float *       mel = need(s, &s->buf[SB_MEL], (size_t) SCRIBE_MELS * (size_t) frames);
    sound         j   = { s, mel, frames, L, T1, T2, T, need(s, &s->buf[SB_FLAT], (size_t) T * flat) };
    // Frames a chunk needs of the two steps before it.
    const size_t  n2 = (2 * SCRIBE_CHUNK + 1) * (SCRIBE_MELS / 4), n1 = (4 * SCRIBE_CHUNK + 3) * (SCRIBE_MELS / 2);
    for (int t = 0; t < s->threads; ++t) {
        scribe_thread * ts = &s->ts[t];
        need(s, &ts->tmp, n1 * c);
        need(s, &ts->tmp2, n2 * c);
        need(s, &ts->tmp3, ORE_MAX(n1 * 9, n2 * c));
        need(s, &ts->tmp4, SCRIBE_CHUNK * flat);
        need(s, &ts->packed, ORE_MAX((n1 + ORE_FB) * 9, (n2 + ORE_FB) * c));
        need(s, &ts->f, 6 * ORE_MAX((size_t) 9, c));
    }
    if (s->oom) return 0;
    if (!ore_mel_compute_pool(&m->mel, samples, n, mel, s->pool)) {
        s->oom = 1;
        return 0;
    }
    ore_parallel_for(s->pool, (T + SCRIBE_CHUNK - 1) / SCRIBE_CHUNK, 1, job_sound, &j);
    *out = j.flat;
    return T;
}

// ---- the encoder on the processor --------------------------------------------------

typedef struct {
    ore_scribe *         s;
    const scribe_layer * l;
    int                  T;
    float *              x;            // [T][width], the running value
    float *              n, * h, * y;  // what goes into a part, what lies in it, what comes out
    float *              vt, * o;
    const float *        turns;        // [T][head]
    const float *        norm;
    int                  wide;
    float                share;
} layer_job;

static void job_norm(void * v, int begin, int end, int th) {
    layer_job *  j = (layer_job *) v;
    const size_t d = (size_t) j->s->m->width;
    (void) th;
    for (size_t t = (size_t) begin; t < (size_t) end; ++t) {
        rms_norm(j->x + t * d, j->n + t * d, (int) d, j->norm, j->s->m->eps);
    }
}

static void job_add(void * v, int begin, int end, int th) {
    layer_job *  j = (layer_job *) v;
    const size_t d = (size_t) j->s->m->width;
    const float  a = j->share;
    (void) th;
    for (size_t i = (size_t) begin * d; i < (size_t) end * d; ++i) j->x[i] += a * j->y[i];
}

static void job_gate(void * v, int begin, int end, int th) {
    layer_job * j = (layer_job *) v;
    const int   n = j->wide;
    (void) th;
    for (int t = begin; t < end; ++t) {
        float * h = j->h + (size_t) t * 2 * n;
        j->s->k->silu(h, (size_t) n);
        for (int i = 0; i < n; ++i) h[i] *= h[n + i];
    }
}

static void feed_forward(layer_job * j, const scribe_ff * f) {
    ore_scribe * s   = j->s;
    const size_t d   = (size_t) s->m->width, n = (size_t) f->wide;
    const part   in[2] = { { &f->gate.w, f->gate.b, j->h }, { &f->up.w, f->up.b, j->h + n } };
    j->norm  = f->norm;
    j->wide  = f->wide;
    j->share = 0.5f;
    ore_parallel_for(s->pool, j->T, 4, job_norm, j);
    multiply(s, j->n, d, j->T, in, 2, 2 * n);
    ore_parallel_for(s->pool, j->T, 4, job_gate, j);
    multiply_lin(s, &f->down, j->h, 2 * n, j->T, j->y);
    if (!s->oom) ore_parallel_for(s->pool, j->T, 4, job_add, j);
}

static void job_turn(void * v, int begin, int end, int th) {
    layer_job *              j = (layer_job *) v;
    const ore_scribe_model * m = j->s->m;
    const int                n = m->head, a = m->head * m->heads;
    (void) th;
    for (int t = begin; t < end; ++t) {
        float * q = j->h + (size_t) t * 3 * a;
        for (int h = 0; h < 2 * m->heads; ++h, q += n) {
            rms_norm(q, q, n, h < m->heads ? j->l->q_norm : j->l->k_norm, m->eps);
            turn(q, j->turns + (size_t) t * n, n);
        }
    }
}

// Values by channel, as the product over frames wants them.
static void job_transpose(void * v, int begin, int end, int th) {
    layer_job * j = (layer_job *) v;
    const int   a = j->s->m->head * j->s->m->heads;
    (void) th;
    for (int i = begin; i < end; ++i) {
        for (int t = 0; t < j->T; ++t) j->vt[(size_t) i * j->T + t] = j->h[(size_t) t * 3 * a + 2 * a + i];
    }
}

static void job_attend(void * v, int begin, int end, int th) {
    layer_job *              j  = (layer_job *) v;
    const ore_scribe_model * m  = j->s->m;
    scribe_thread *          ts = &j->s->ts[th];
    const ore_kernels *      k  = j->s->k;
    const int                T = j->T, n = m->head, a = n * m->heads, blocks = ore_frame_blocks(T);
    const float              scale = 1.0f / sqrtf((float) n);
    for (int h = begin; h < end; ++h) {
        const float * q = j->h + (size_t) h * n;
        ore_pack16(q, (size_t) 3 * a, T, n, 0, blocks, ts->packed.p);
        k->gemm_f32(q + a, 0, (size_t) 3 * a, n, 0, T, ts->packed.p, T, ts->scores.p, (size_t) T, ts->f.p);
        for (int t = 0; t < T; ++t) {
            float * row = ts->scores.p + (size_t) t * T;
            for (int i = 0; i < T; ++i) row[i] *= scale;
            k->softmax(row, T);
        }
        ore_pack16(ts->scores.p, (size_t) T, T, T, 0, blocks, ts->packed.p);
        k->gemm_f32(j->vt + (size_t) h * n * T, 0, (size_t) T, T, 0, n, ts->packed.p, T, j->o + (size_t) h * n,
                    (size_t) a, ts->f.p);
    }
}

static void attend(layer_job * j) {
    ore_scribe *             s = j->s;
    const ore_scribe_model * m = s->m;
    const size_t             a = (size_t) m->head * (size_t) m->heads;
    const part in[3] = { { &j->l->q.w, NULL, j->h }, { &j->l->k.w, NULL, j->h + a }, { &j->l->v.w, NULL, j->h + 2 * a } };
    j->norm  = j->l->att_norm;
    j->share = 1.0f;
    ore_parallel_for(s->pool, j->T, 4, job_norm, j);
    multiply(s, j->n, (size_t) m->width, j->T, in, 3, 3 * a);
    if (s->oom) return;
    ore_parallel_for(s->pool, j->T, 4, job_turn, j);
    ore_parallel_for(s->pool, (int) a, m->head, job_transpose, j);
    ore_parallel_for(s->pool, m->heads, 1, job_attend, j);
    multiply_lin(s, &j->l->att_out, j->o, a, j->T, j->y);
    if (!s->oom) ore_parallel_for(s->pool, j->T, 4, job_add, j);
}

static void job_open(void * v, int begin, int end, int th) {
    layer_job * j = (layer_job *) v;
    const int   d = j->s->m->width;
    (void) th;
    for (int t = begin; t < end; ++t) {
        const float * h = j->h + (size_t) t * 2 * d;
        j->s->k->glu(h, h + d, j->n + (size_t) t * d, (size_t) d);
    }
}

static void job_convolve(void * v, int begin, int end, int th) {
    layer_job *          j = (layer_job *) v;
    const scribe_layer * l = j->l;
    const int            d = j->s->m->width, n = j->s->m->n_taps, half = n / 2;
    (void) th;
    for (int t = begin; t < end; ++t) {
        const float * taps[SCRIBE_MAX_TAPS];
        for (int i = 0; i < n; ++i) {
            const int tt = t + i - half;
            taps[i]      = tt >= 0 && tt < j->T ? j->n + (size_t) tt * d : NULL;
        }
        j->s->k->dwconv_bn_silu(taps, l->taps, n, d, l->conv_scale, l->conv_shift, j->o + (size_t) t * d);
    }
}

static void convolve(layer_job * j) {
    ore_scribe * s = j->s;
    const size_t d = (size_t) s->m->width;
    j->norm        = j->l->conv_norm;
    j->share       = 1.0f;
    ore_parallel_for(s->pool, j->T, 4, job_norm, j);
    multiply_lin(s, &j->l->conv_in, j->n, d, j->T, j->h);
    if (s->oom) return;
    ore_parallel_for(s->pool, j->T, 4, job_open, j);
    ore_parallel_for(s->pool, j->T, 4, job_convolve, j);
    multiply_lin(s, &j->l->conv_out, j->o, d, j->T, j->y);
    if (!s->oom) ore_parallel_for(s->pool, j->T, 4, job_add, j);
}

int ore_scribe_stopped(const ore_scribe * s) { return s->abort_fn && s->abort_fn(s->abort_user); }

// The front end's frames to what the clip sounds like, [T][w_width]. 1 on
// success, 0 when stopped or out of memory.
static int encode(ore_scribe * s, const float * flat, int T, const float ** out) {
    const ore_scribe_model * m = s->m;
    const size_t             P = (size_t) T, d = (size_t) m->width, a = (size_t) m->head * (size_t) m->heads;
    size_t                   wide = 0;
    for (int i = 0; i < m->n_layers; ++i) wide = ORE_MAX(wide, (size_t) ORE_MAX(m->layers[i].ff1.wide, m->layers[i].ff2.wide));
    layer_job j;
    memset(&j, 0, sizeof(j));
    j.s  = s;
    j.T  = T;
    j.x  = need(s, &s->buf[SB_X], P * d);
    j.n  = need(s, &s->buf[SB_N], P * d);
    j.h  = need(s, &s->buf[SB_H], P * ORE_MAX(2 * ORE_MAX(wide, d), 3 * a));
    j.y  = need(s, &s->buf[SB_Y], P * d);
    j.vt = need(s, &s->buf[SB_VT], P * a);
    j.o  = need(s, &s->buf[SB_O], P * ORE_MAX(a, d));
    float * turns = need(s, &s->buf[SB_TURN], P * (size_t) m->head);
    float * y     = need(s, &s->buf[SB_SOUND], P * (size_t) m->w_width);
    for (int t = 0; t < s->threads; ++t) {
        need(s, &s->ts[t].f, (size_t) 6 * (size_t) ORE_MAX(T, m->head));
        need(s, &s->ts[t].scores, P * P);
        need(s, &s->ts[t].packed, (size_t) ore_frame_blocks(T) * ORE_FB * (size_t) ORE_MAX(T, m->head));
    }
    if (s->oom) return 0;
    ore_scribe_make_turns(turns, 0, T, m->head, m->turn_base);
    j.turns = turns;
    multiply_lin(s, &m->front_out, flat, (size_t) m->front_out.w.dims[0], T, j.x);
    if (s->oom) return 0;
    for (int i = 0; i < m->n_layers; ++i) {
        if (ore_scribe_stopped(s)) return 0;
        j.l = &m->layers[i];
        feed_forward(&j, &j.l->ff1);
        if (!s->oom) attend(&j);
        if (!s->oom) convolve(&j);
        if (!s->oom) feed_forward(&j, &j.l->ff2);
        if (s->oom) return 0;
    }
    j.norm = m->end_norm;
    ore_parallel_for(s->pool, T, 4, job_norm, &j);
    multiply_lin(s, &m->to_words, j.n, d, T, y);
    *out = y;
    return !s->oom;
}

// ---- the part that writes ----------------------------------------------------------

// Every head of every layer looks at the whole clip for every piece, so what it
// compares with is worked out once: keys [layer][head][T][w_head], and values by
// channel, [layer][head][w_head][T].
typedef struct {
    ore_scribe *  s;
    const float * h;  // [T][2 a]: keys, then values
    const float * norm;
    float *       k, * v;
    int           T;
} listen_job;

static void job_listen(void * v, int begin, int end, int th) {
    listen_job *             j = (listen_job *) v;
    const ore_scribe_model * m = j->s->m;
    const int                n = m->w_head, a = n * m->w_heads, T = j->T;
    (void) th;
    for (int h = begin; h < end; ++h) {
        for (int t = 0; t < T; ++t) {
            const float * x = j->h + (size_t) t * 2 * a + (size_t) h * n;
            rms_norm(x, j->k + ((size_t) h * T + t) * n, n, j->norm, m->w_eps);
            for (int i = 0; i < n; ++i) j->v[((size_t) h * n + i) * T + t] = x[a + i];
        }
    }
}

// Each of `n` pieces has its own row of heads, one piece after the other.
typedef struct {
    ore_scribe *  s;
    const float * q;     // [n][stride], a row of [w_heads][w_head], turned already where that is due
    size_t        stride;
    const float * k, * v;
    float *       o;     // [n][w_heads * w_head]
    int           at;    // the first piece's place, when it looks among the pieces written,
    int           T;     // or the clip's frames, when it looks there
} look_job;

static void job_look(void * v, int begin, int end, int th) {
    const look_job *         j     = (const look_job *) v;
    const ore_scribe_model * m     = j->s->m;
    const ore_kernels *      k     = j->s->k;
    float *                  a     = j->s->ts[th].scores.p;
    const int                w     = m->w_head;
    const float              scale = 1.0f / sqrtf((float) w);
    for (int i = begin; i < end; ++i) {
        const int     t = i / m->w_heads, h = i % m->w_heads;
        const float * q = j->q + (size_t) t * j->stride + (size_t) h * w;
        float *       o = j->o + (size_t) i * w;
        // Several heads share the keys and values of the pieces written.
        const int    n    = j->T ? j->T : j->at + t + 1;
        const size_t room = j->T ? (size_t) j->T : (size_t) m->longest;
        const size_t from = (size_t) (j->T ? h : h * m->w_kv / m->w_heads) * room * (size_t) w;
        k->gemv_f32(j->k + from, n, w, q, a);
        for (int p = 0; p < n; ++p) a[p] *= scale;
        k->softmax(a, n);
        if (j->T) {
            k->gemv_f32(j->v + from, w, n, a, o);
            continue;
        }
        memset(o, 0, (size_t) w * sizeof(float));
        for (int p = 0; p < n; ++p) {
            const float * x = j->v + from + (size_t) p * w;
            for (int c = 0; c < w; ++c) o[c] += a[p] * x[c];
        }
    }
}

// Rows of up to SCRIBE_AT_ONCE pieces.
typedef struct {
    int     T;
    float * cross_k, * cross_v, * self_k, * self_v;
    float * x, * n, * h, * o, * y, * turns;
} writing;

static void add_and_norm(const ore_scribe_model * m, writing * w, int n, const float * g, int add) {
    const int d = m->w_width;
    for (int t = 0; t < n; ++t) {
        float * x = w->x + (size_t) t * d;
        for (int i = 0; add && i < d; ++i) x[i] += w->y[(size_t) t * d + i];
        rms_norm(x, w->n + (size_t) t * d, d, g, m->w_eps);
    }
}

// Takes `n` pieces, the first at place `at`, and says for each from the
// `first` on what comes after it: scores[t - first][n_words]. No piece hears of
// those behind it, so the scores are bit for bit the same whether the pieces
// come at once or one by one. The keys and values of all of them are
// remembered; what comes at the same places later takes their room.
static void take_pieces(ore_scribe * s, writing * w, const int * pieces, int n, int at, int first, float * scores) {
    const ore_scribe_model * m = s->m;
    const int                d = m->w_width, hd = m->w_head, a = hd * m->w_heads, kv = hd * m->w_kv;
    for (int t = 0; t < n; ++t) piece_vector(m, pieces[t], w->x + (size_t) t * d);
    ore_scribe_make_turns(w->turns, at, n, hd, m->w_turn_base);
    for (int i = 0; i < m->n_writers; ++i) {
        const scribe_writer * l      = &m->writers[i];
        float *               self_k = w->self_k + (size_t) i * (size_t) m->longest * (size_t) kv;
        float *               self_v = w->self_v + (size_t) i * (size_t) m->longest * (size_t) kv;
        const size_t          clip   = (size_t) i * (size_t) w->T * (size_t) a, row = (size_t) (a + 2 * kv);

        add_and_norm(m, w, n, l->self_norm, i > 0);
        const part in[3] = { { &l->self_q.w, NULL, w->h }, { &l->self_k.w, NULL, w->h + a }, { &l->self_v.w, NULL, w->h + a + kv } };
        multiply(s, w->n, (size_t) d, n, in, 3, row);
        if (s->oom) return;
        for (int t = 0; t < n; ++t) {
            float * q = w->h + (size_t) t * row;
            for (int h = 0; h < m->w_heads + m->w_kv; ++h) {
                rms_norm(q + (size_t) h * hd, q + (size_t) h * hd, hd, h < m->w_heads ? l->self_q_norm : l->self_k_norm, m->w_eps);
                turn(q + (size_t) h * hd, w->turns + (size_t) t * hd, hd);
            }
            for (int h = 0; h < m->w_kv; ++h) {
                const size_t to = ((size_t) h * (size_t) m->longest + (size_t) (at + t)) * (size_t) hd;
                memcpy(self_k + to, q + a + (size_t) h * hd, (size_t) hd * sizeof(float));
                memcpy(self_v + to, q + a + kv + (size_t) h * hd, (size_t) hd * sizeof(float));
            }
        }
        look_job written = { s, w->h, row, self_k, self_v, w->o, at, 0 };
        ore_parallel_for(s->pool, n * m->w_heads, m->w_heads, job_look, &written);
        multiply_lin(s, &l->self_out, w->o, (size_t) a, n, w->y);
        if (s->oom) return;

        add_and_norm(m, w, n, l->cross_norm, 1);
        multiply_lin(s, &l->cross_q, w->n, (size_t) d, n, w->h);
        if (s->oom) return;
        for (int h = 0; h < n * m->w_heads; ++h) {
            rms_norm(w->h + (size_t) h * hd, w->h + (size_t) h * hd, hd, l->cross_q_norm, m->w_eps);
        }
        look_job heard = { s, w->h, (size_t) a, w->cross_k + clip, w->cross_v + clip, w->o, 0, w->T };
        ore_parallel_for(s->pool, n * m->w_heads, 1, job_look, &heard);
        multiply_lin(s, &l->cross_out, w->o, (size_t) a, n, w->y);
        if (s->oom) return;

        add_and_norm(m, w, n, l->ff.norm, 1);
        const int  wide  = l->ff.wide;
        const part up[2] = { { &l->ff.gate.w, NULL, w->h }, { &l->ff.up.w, NULL, w->h + wide } };
        multiply(s, w->n, (size_t) d, n, up, 2, (size_t) (2 * wide));
        if (s->oom) return;
        for (int t = 0; t < n; ++t) {
            float * gate = w->h + (size_t) t * 2 * wide;
            s->k->silu(gate, (size_t) wide);
            for (int k = 0; k < wide; ++k) gate[k] *= gate[wide + k];
        }
        multiply_lin(s, &l->ff.down, w->h, (size_t) (2 * wide), n, w->y);
        if (s->oom) return;
    }
    add_and_norm(m, w, n, m->w_end_norm, 1);
    ore_tensor table = m->embed;
    table.type       = ORE_T_Q8_0;
    table.data       = m->scores;
    const part all   = { &table, NULL, scores };
    multiply(s, w->n + (size_t) first * d, (size_t) d, n - first, &all, 1, (size_t) m->n_words);
}

// ---- what is probably being said -------------------------------------------------------

// Bytes in the row of a letter that starts with this one, 0 when none does.
static int letter_bytes(const unsigned char * p, const unsigned char * end) {
    const int n = p[0] < 0x80 ? 1 : p[0] >= 0xc2 && p[0] < 0xe0 ? 2 : (p[0] & 0xf0) == 0xe0 ? 3 : p[0] >= 0xf0 && p[0] < 0xf5 ? 4 : 0;
    if (n == 0 || end - p < n) return 0;
    for (int i = 1; i < n; ++i) {
        if ((p[i] & 0xc0) != 0x80) return 0;
    }
    if ((p[0] == 0xe0 && p[1] < 0xa0) || (p[0] == 0xed && p[1] >= 0xa0) || (p[0] == 0xf0 && p[1] < 0x90) ||
        (p[0] == 0xf4 && p[1] >= 0x90)) {
        return 0;
    }
    return n;
}

// A run of letters that is one piece so far, and the piece it would be together
// with the next run, or -1.
typedef struct {
    int from, len, id, joined;
} run;

static int joined_piece(const ore_scribe_model * m, const char * text, const run * a) {
    const uint32_t id = *place_of_piece(m, text + a[0].from, (size_t) (a[0].len + a[1].len));
    return id && m->piece_kind[id - 1] == PIECE_LETTERS ? (int) id - 1 : -1;
}

// Splits a text into the pieces the network would write it with: single letters
// first, then again and again the two neighbours that together are the piece
// with the lowest number. The vocabulary is numbered in the order in which its
// makers joined pieces, and has every way to join one.
static int split_text(const ore_scribe_model * m, const char * from, int * pieces, int most) {
    enum { LONGEST = 4096 };
    const size_t given = strlen(from);
    const int    bytes = (int) ORE_MIN(given, (size_t) LONGEST);
    char *       text  = (char *) calloc((size_t) (3 * bytes + 3), 1);
    run *        runs  = (run *) calloc((size_t) (3 * bytes + 3), sizeof(run));
    int          len = 0, n = 0, gap = 1, out = 0;
    if (!text || !runs) {
        free(text);
        free(runs);
        return 0;
    }
    for (int i = 0; i < bytes; ++i) {
        if ((unsigned char) from[i] <= ' ') {
            gap = 1;
            continue;
        }
        if (gap) {
            memcpy(text + len, "\xe2\x96\x81", 3);
            len += 3;
        }
        gap         = 0;
        text[len++] = from[i];
    }
    for (int i = 0; i < len;) {
        const int      size = ORE_MAX(1, letter_bytes((const unsigned char *) text + i, (const unsigned char *) text + len));
        const uint32_t id   = *place_of_piece(m, text + i, (size_t) size);
        if (id) {
            runs[n++] = (run) { i, size, (int) id - 1, -1 };
        } else {
            for (int b = i; b < i + size; ++b) {
                char name[8];
                snprintf(name, sizeof(name), "<0x%02X>", (unsigned char) text[b]);
                runs[n++] = (run) { b, 1, (int) *place_of_piece(m, name, 6) - 1, -1 };
            }
        }
        i += size;
    }
    for (int i = 0; i + 1 < n; ++i) runs[i].joined = joined_piece(m, text, runs + i);
    for (;;) {
        int best = -1;
        for (int i = 0; i + 1 < n; ++i) {
            if (runs[i].joined >= 0 && (best < 0 || runs[i].joined < runs[best].joined)) best = i;
        }
        if (best < 0) break;
        runs[best].id = runs[best].joined;
        runs[best].len += runs[best + 1].len;
        --n;
        memmove(runs + best + 1, runs + best + 2, (size_t) (n - best - 1) * sizeof(run));
        runs[best].joined = best + 1 < n ? joined_piece(m, text, runs + best) : -1;
        if (best > 0) runs[best - 1].joined = joined_piece(m, text, runs + best - 1);
    }
    // A letter with no piece at all ends what can be guessed.
    while (out < n && out < most && runs[out].id >= 0) {
        pieces[out] = runs[out].id;
        ++out;
    }
    free(text);
    free(runs);
    return out;
}

void ore_scribe_expect(ore_scribe * s, const char * text) {
    if (s) s->n_guess = text ? split_text(s->m, text, s->guess, SCRIBE_MAX_PIECES) : 0;
}

// The network wrote a piece that the guess doesn't have at place *g. Where the
// guess goes on: behind the nearest place that has the last three pieces
// written, else the last two, else the last one. 0 when it has none of them
// near by; then *g is one further, as if one piece stood for the other.
static int find_again(const ore_scribe * s, const int * written, int n, int * g) {
    const int here = *g + 1;
    for (int same = ORE_MIN(3, n); same > 0; --same) {
        int best = -1;
        for (int e = ORE_MAX(here - 3, same); e <= ORE_MIN(here + 7, s->n_guess); ++e) {
            if (memcmp(s->guess + e - same, written + n - same, (size_t) same * sizeof(int)) != 0) continue;
            if (best < 0 || abs(e - here) < abs(best - here)) best = e;
        }
        if (best >= 0) {
            *g = best;
            return 1;
        }
    }
    *g = ORE_MIN(here, s->n_guess);
    return 0;
}

static int text_add(ore_scribe * s, const char * from, size_t n) {
    if (s->text_len + n + 1 > s->text_cap) {
        const size_t cap = ORE_MAX(s->text_cap * 2, s->text_len + n + 1024);
        char *       t   = (char *) realloc(s->text, cap);
        if (!t) return 0;
        s->text     = t;
        s->text_cap = cap;
    }
    memcpy(s->text + s->text_len, from, n);
    s->text_len += n;
    s->text[s->text_len] = 0;
    return 1;
}

static int hex_digit(char c) { return c >= '0' && c <= '9' ? c - '0' : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1; }

// A piece's letters, its word marker as a space. A letter the vocabulary lacks
// is written byte by byte, as "<0xE2>".
static int text_piece(ore_scribe * s, int id) {
    const ore_scribe_model * m = s->m;
    const char *             p = m->piece[id], * end = p + m->piece_len[id];
    if (m->piece_kind[id] == PIECE_UNKNOWN || m->piece_kind[id] == PIECE_CONTROL) return 1;
    if (m->piece_len[id] == 6 && memcmp(p, "<0x", 3) == 0 && p[5] == '>' && hex_digit(p[3]) >= 0 && hex_digit(p[4]) >= 0) {
        const char byte = (char) (hex_digit(p[3]) * 16 + hex_digit(p[4]));
        return text_add(s, &byte, 1);
    }
    while (p < end) {
        const int mark = end - p >= 3 && memcmp(p, "\xe2\x96\x81", 3) == 0;
        if (!text_add(s, mark ? " " : p, 1)) return 0;
        p += mark ? 3 : 1;
    }
    return 1;
}

// Single spaces, none at the ends, and no bytes that are not a letter.
static void text_tidy(ore_scribe * s) {
    if (!s->text) return;
    const unsigned char * p = (const unsigned char *) s->text, * end = p + s->text_len;
    char *                out = s->text;
    int                   gap = 0;
    while (p < end) {
        const int n = letter_bytes(p, end);
        if (n == 0) {
            ++p;
        } else if (n == 1 && (p[0] <= ' ' || p[0] == 0x7f)) {
            gap = 1;
            ++p;
        } else {
            if (gap && out > s->text) *out++ = ' ';
            gap = 0;
            memmove(out, p, (size_t) n);
            out += n;
            p += n;
        }
    }
    *out        = 0;
    s->text_len = (size_t) (out - s->text);
}

// The likeliest piece after every piece, until the network says it is done. A
// guess is taken along: pieces that may come next, up to the first that the
// network itself would not have written. Several pieces together cost about as
// much as two one by one, so while the guess is lost they go one by one. 0 when
// stopped or out of memory.
static int write_words(ore_scribe * s, const float * sound, int T, int language) {
    const ore_scribe_model * m = s->m;
    const size_t a = (size_t) m->w_head * (size_t) m->w_heads, kv = (size_t) m->w_head * (size_t) m->w_kv, d = (size_t) m->w_width;
    size_t       wide = 0;
    for (int i = 0; i < m->n_writers; ++i) wide = ORE_MAX(wide, (size_t) m->writers[i].ff.wide);
    const size_t inner = ORE_MAX(2 * wide, a + 2 * kv), layers = (size_t) m->n_writers, rows = SCRIBE_AT_ONCE;
    writing      w;
    w.T       = T;
    w.cross_k = need(s, &s->buf[SB_CROSS_K], layers * (size_t) T * a);
    w.cross_v = need(s, &s->buf[SB_CROSS_V], layers * (size_t) T * a);
    w.self_k  = need(s, &s->buf[SB_SELF_K], layers * (size_t) m->longest * kv);
    w.self_v  = need(s, &s->buf[SB_SELF_V], layers * (size_t) m->longest * kv);
    w.x       = need(s, &s->buf[SB_WORD], rows * (3 * d + inner + a + (size_t) m->w_head));
    float * h      = need(s, &s->buf[SB_H], (size_t) T * 2 * a);
    float * scores = need(s, &s->buf[SB_SCORES], rows * (size_t) m->n_words);
    for (int t = 0; t < s->threads; ++t) need(s, &s->ts[t].scores, (size_t) ORE_MAX(T, m->longest));
    if (s->oom) return 0;
    w.n     = w.x + rows * d;
    w.y     = w.n + rows * d;
    w.h     = w.y + rows * d;
    w.o     = w.h + rows * inner;
    w.turns = w.o + rows * a;

    for (int i = 0; i < m->n_writers; ++i) {
        const scribe_writer * l     = &m->writers[i];
        const part            in[2] = { { &l->cross_k.w, NULL, h }, { &l->cross_v.w, NULL, h + a } };
        multiply(s, sound, d, T, in, 2, 2 * a);
        if (s->oom) return 0;
        listen_job j = { s, h, l->cross_k_norm, w.cross_k + (size_t) i * T * a, w.cross_v + (size_t) i * T * a, T };
        ore_parallel_for(s->pool, m->w_heads, 1, job_listen, &j);
    }

    int * pieces = s->pieces;
    int   known  = m->n_prompt + 1, taken = 0, guessed = 0, sure = 1, next = -1;
    for (int i = 0; i < m->n_prompt; ++i) pieces[i] = (int) m->prompt[i];
    pieces[m->n_prompt] = language;
    // Nobody says sixteen pieces a second, and a network that repeats itself does.
    const int most = ORE_MIN(m->longest, m->n_prompt + 33 + (int) ((size_t) T * 16 * 8 / 100));
    while (next != m->end) {
        if (ore_scribe_stopped(s)) return 0;
        const int first = known - 1 - taken, room = ORE_MIN(SCRIBE_AT_ONCE, most - taken);
        int       n = first + 1;
        for (int g = guessed; sure && n < room && g < s->n_guess; ++g) pieces[taken + n++] = s->guess[g];
        take_pieces(s, &w, pieces + taken, n, taken, first, scores);
        if (s->oom) return 0;
        ++s->timings.rounds;
        for (int t = first, foreseen = 1; t < n && foreseen; ++t) {
            const float * score = scores + (size_t) (t - first) * (size_t) m->n_words;
            s->last_scores      = score;
            next = 0;
            for (int i = 1; i < m->n_words; ++i) {
                if (score[i] > score[next]) next = i;
            }
            taken             = known;
            s->timings.pieces = known - m->n_prompt - 1;
            if (next == m->end) break;
            if (known == most) {
                s->text_len = 0;
                if (s->text) s->text[0] = 0;
                return 1;
            }
            if (!text_piece(s, next)) s->oom = 1;
            pieces[known++] = next;
            foreseen        = guessed < s->n_guess && s->guess[guessed] == next;
            if (foreseen) ++guessed;
            sure = foreseen || find_again(s, pieces + m->n_prompt + 1, known - m->n_prompt - 1, &guessed);
        }
    }
    text_tidy(s);
    return !s->oom;
}

// ---- a session -------------------------------------------------------------------

ore_scribe * ore_scribe_open_kernels(const ore_scribe_model * m, int threads, const char * kernels) {
    if (!m) return NULL;
    const ore_kernels * k = kernels ? ore_kernels_named(kernels) : ore_kernels_pick();
    ore_scribe *        s = k ? (ore_scribe *) calloc(1, sizeof(*s)) : NULL;
    if (!s) return NULL;
    s->m    = m;
    s->k    = k;
    s->pool = ore_pool_new(ORE_MIN(threads, ORE_MAX_THREADS));
    if (!s->pool) {
        free(s);
        return NULL;
    }
    s->threads     = ore_pool_threads(s->pool);
    s->gpu_enabled = 1;
    s->patience_ms = 3000.0;
    return s;
}

ore_scribe * ore_scribe_open(const ore_scribe_model * m, int threads) {
    ore_scribe * s = ore_scribe_open_kernels(m, threads, NULL);
#if ORE_SCRIBE_METAL
    // The shaders are compiled here, not in the first reading.
    if (s) s->metal = ore_scribe_metal_open(m);
#endif
    return s;
}

void ore_scribe_trim(ore_scribe * s) {
    if (!s) return;
    for (int i = 0; i < SB_COUNT; ++i) {
        ore_free(s->buf[i].p);
        memset(&s->buf[i], 0, sizeof(s->buf[i]));
    }
    for (int t = 0; t < ORE_MAX_THREADS; ++t) {
        scribe_thread * ts = &s->ts[t];
        ore_free(ts->f.p);
        ore_free(ts->tmp.p);
        ore_free(ts->tmp2.p);
        ore_free(ts->tmp3.p);
        ore_free(ts->tmp4.p);
        ore_free(ts->packed.p);
        ore_free(ts->scores.p);
        ore_free(ts->rows);
        memset(ts, 0, sizeof(*ts));
    }
    ore_qact_free(&s->q8k);
    ore_qact_free(&s->q80);
    s->sound       = NULL;
    s->last_scores = NULL;
    s->frames      = 0;
#if ORE_SCRIBE_METAL
    ore_scribe_metal_trim(s->metal);
#endif
}

void ore_scribe_close(ore_scribe * s) {
    if (!s) return;
    ore_scribe_trim(s);
#if ORE_SCRIBE_METAL
    ore_scribe_metal_close(s->metal);
#endif
    ore_pool_free(s->pool);
    free(s->text);
    free(s);
}

void ore_scribe_set_abort(ore_scribe * s, int (*callback)(void * user), void * user) {
    if (!s) return;
    s->abort_fn   = callback;
    s->abort_user = user;
}

void ore_scribe_set_gpu_enabled(ore_scribe * s, int enabled) {
    if (s) s->gpu_enabled = enabled != 0;
}

int ore_scribe_uses_gpu(const ore_scribe * s) { return s && s->metal && s->gpu_enabled; }

static int run_encoder(ore_scribe * s, const float * flat, int T) {
#if ORE_SCRIBE_METAL
    // After an error its queue may refuse all that follows, so the next reading has
    // a new one. A chip that has failed three times in a row is left alone.
    enum { ENOUGH = 3 };
    if (!s->metal && s->gpu_enabled && s->metal_failures > 0 && s->metal_failures < ENOUGH) {
        s->metal = ore_scribe_metal_open(s->m);
    }
    if (ore_scribe_uses_gpu(s)) {
        const int rc        = ore_scribe_metal_encode(s, flat, T, &s->sound);
        s->timings.graphics = rc > 0;
        if (rc > 0) s->metal_failures = 0;
        if (rc >= 0) return rc;
        ++s->metal_failures;
        ore_scribe_metal_close(s->metal);
        s->metal = NULL;
        if (ore_scribe_stopped(s)) return 0;
    }
#endif
    return encode(s, flat, T, &s->sound);
}

static ore_status read_clip(ore_scribe * s, const float * samples, int n_samples, const char * language) {
    if (!s) return ORE_ERR_INVALID;
    s->oom         = 0;
    s->text_len    = 0;
    s->sound       = NULL;
    s->last_scores = NULL;
    s->frames      = 0;
    if (s->text) s->text[0] = 0;
    memset(&s->timings, 0, sizeof(s->timings));
    if (n_samples < 0 || n_samples > SCRIBE_MAX_SAMPLES || (!samples && n_samples > 0)) return ORE_ERR_INVALID;
    const int spoken = language_piece(s->m, language);
    if (spoken < 0) return ORE_ERR_INVALID;
    if (ore_scribe_stopped(s)) return ORE_ERR_ABORTED;

    const double  t0    = ore_now_ms();
    float *       flat  = NULL;
    const int     T     = front_end(s, samples, n_samples, &flat);
    const double  t1    = ore_now_ms();
    s->timings.sound_ms = t1 - t0;
    if (s->oom) return ORE_ERR_MEMORY;
    if (T == 0) return ORE_OK;
    int ok                = run_encoder(s, flat, T);
    s->frames             = ok ? T : 0;
    const double t2       = ore_now_ms();
    s->timings.encoder_ms = t2 - t1;
    if (ok) {
        ok                  = write_words(s, s->sound, T, spoken);
        s->timings.words_ms = ore_now_ms() - t2;
    }
    if (ok) return ORE_OK;
    s->text_len = 0;
    if (s->text) s->text[0] = 0;
    return s->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
}

ore_status ore_scribe_run(ore_scribe * s, const float * samples, int n_samples, const char * language) {
    const ore_status done = read_clip(s, samples, n_samples, language);
    if (s) s->n_guess = 0;
    return done;
}

const char * ore_scribe_text(const ore_scribe * s) { return s && s->text ? s->text : ""; }

void ore_scribe_last_timings(const ore_scribe * s, ore_scribe_timings * out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    if (s) *out = s->timings;
}
