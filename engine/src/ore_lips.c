// ore_lips.c - FLARE visual lip reader on OpenRamble's engine kernels.
//
// Plain C11, zero globals, checked allocations, no network or stdio output.
// See include/ore_lips.h for the public interface.
#include "ore_lips_internal.h"

#include <stdio.h>
#include <stdlib.h>

enum {
    LIPS_SEE_BATCH = 8, // frames per ConvNeXt batch on CPU
};

// ---- GGUF model reader -----------------------------------------------------

typedef struct {
    const ore_gguf * g;
    int              bad;
} lips_reader;

static ore_tensor rd_tensor(lips_reader * r, const char * name, uint64_t d0, uint64_t d1) {
    ore_tensor t;
    memset(&t, 0, sizeof(t));
    if (!ore_gguf_tensor(r->g, name, &t) || t.dims[2] != 1 || t.dims[3] != 1 || (d0 && t.dims[0] != d0) ||
        (d1 && t.dims[1] != d1) || ((uintptr_t) t.data & 15u) != 0) {
        r->bad = 1;
    }
    return t;
}

static const float * rd_f32(lips_reader * r, const char * p, const char * n, uint64_t d0, uint64_t d1) {
    char s[96];
    snprintf(s, sizeof(s), "%s%s", p, n);
    const ore_tensor t = rd_tensor(r, s, d0, d1);
    if (t.type != ORE_T_F32) r->bad = 1;
    return (const float *) t.data;
}

static lips_lin rd_lin(lips_reader * r, const char * p, const char * n, int in, int out, int has_bias) {
    char     s[96];
    lips_lin l;
    memset(&l, 0, sizeof(l));
    snprintf(s, sizeof(s), "%s%s.weight", p, n);
    l.w = rd_tensor(r, s, (uint64_t) in, (uint64_t) out);
    if (!r->bad) {
        const uint32_t ty = l.w.type;
        if (ty != ORE_T_Q8_0 && ty != ORE_T_Q4_K && ty != ORE_T_F16 && ty != ORE_T_F32) r->bad = 1;
        if (l.w.dims[0] > ORE_Q4K_MAX_COLS || l.w.dims[1] > ORE_Q4K_MAX_COLS) r->bad = 1;
        if (l.w.dims[0] % 32 != 0 || l.w.dims[1] % 32 != 0) r->bad = 1;
        if (ty == ORE_T_Q4_K && l.w.dims[0] % ORE_Q4K_BLOCK != 0) r->bad = 1;
        if (ty == ORE_T_Q8_0 && l.w.dims[0] % ORE_Q80_BLOCK != 0) r->bad = 1;
        l.in  = (int) l.w.dims[0];
        l.out = (int) l.w.dims[1];
    }
    if (has_bias) {
        char bs[96];
        snprintf(bs, sizeof(bs), "%s.bias", n);
        l.b = rd_f32(r, p, bs, (uint64_t) l.out, 1);
    }
    return l;
}

static int eye_kernel_from_sq(uint64_t sq) {
    switch (sq) {
        case 1:  return 1;
        case 9:  return 3;
        case 25: return 5;
        case 49: return 7;
        default: return 0;
    }
}

static int rd_eye_dims(lips_reader * r, ore_lips_model * m) {
    ore_tensor t;
    t = rd_tensor(r, "face.stem.weight", LIPS_STEM_IN, 0);
    if (r->bad || t.type != ORE_T_F32 || t.dims[1] < 32 || t.dims[1] > LIPS_MAX_DIM || t.dims[1] % 32 != 0) return 0;
    m->eye_c[0] = (int) t.dims[1];
    for (int s = 1; s < LIPS_STAGES; ++s) {
        char nm[64];
        snprintf(nm, sizeof(nm), "face.down.%d.conv.weight", s);
        t = rd_tensor(r, nm, (uint64_t) (4 * m->eye_c[s - 1]), 0);
        if (r->bad || t.dims[1] < 32 || t.dims[1] > LIPS_MAX_DIM || t.dims[1] % 32 != 0) return 0;
        m->eye_c[s] = (int) t.dims[1];
    }
    for (int s = 0; s < LIPS_STAGES; ++s) {
        char nm[64];
        snprintf(nm, sizeof(nm), "face.stages.%d.0.dwconv.weight", s);
        t = rd_tensor(r, nm, (uint64_t) m->eye_c[s], 0);
        if (r->bad || t.type != ORE_T_F32) return 0;
        m->eye_k[s] = eye_kernel_from_sq(t.dims[1]);
        if (m->eye_k[s] == 0) return 0;
    }
    m->d_model = m->eye_c[LIPS_STAGES - 1];
    return 1;
}

static void rd_eye(lips_reader * r, const ore_lips_model * m, lips_eye * e, const char * p) {
    char s[64];
    e->stem = rd_f32(r, p, "stem.weight", LIPS_STEM_IN, (uint64_t) m->eye_c[0]);
    e->sg   = rd_f32(r, p, "stem_norm.weight", (uint64_t) m->eye_c[0], 1);
    e->sb   = rd_f32(r, p, "stem_norm.bias", (uint64_t) m->eye_c[0], 1);
    e->ng   = rd_f32(r, p, "norm.weight", (uint64_t) m->d_model, 1);
    e->nb   = rd_f32(r, p, "norm.bias", (uint64_t) m->d_model, 1);
    e->proj = rd_lin(r, p, "proj", m->d_model, m->d_model, 1);
    for (int st = 0; st < LIPS_STAGES; ++st) {
        const int c = m->eye_c[st], k2 = m->eye_k[st] * m->eye_k[st];
        if (st > 0) {
            const int pc = m->eye_c[st - 1];
            snprintf(s, sizeof(s), "%sdown.%d.", p, st);
            e->dn[st].g    = rd_f32(r, s, "norm.weight", (uint64_t) pc, 1);
            e->dn[st].b    = rd_f32(r, s, "norm.bias", (uint64_t) pc, 1);
            e->dn[st].conv = rd_lin(r, s, "conv", 4 * pc, c, 1);
        }
        for (int j = 0; j < LIPS_STAGE_BLOCKS; ++j) {
            lips_eye_block * b = &e->bl[st][j];
            snprintf(s, sizeof(s), "%sstages.%d.%d.", p, st, j);
            b->dw    = rd_f32(r, s, "dwconv.weight", (uint64_t) c, (uint64_t) k2);
            b->dwb   = rd_f32(r, s, "dwconv.bias", (uint64_t) c, 1);
            b->g     = rd_f32(r, s, "norm.weight", (uint64_t) c, 1);
            b->nb    = rd_f32(r, s, "norm.bias", (uint64_t) c, 1);
            b->gamma = rd_f32(r, s, "gamma", (uint64_t) c, 1);
            b->up    = rd_lin(r, s, "pwconv1", c, 4 * c, 1);
            b->down  = rd_lin(r, s, "pwconv2", 4 * c, c, 1);
        }
    }
}

static lips_dec_att rd_dec_att(lips_reader * r, const ore_lips_model * m, const char * p, const char * n) {
    char         s[80];
    lips_dec_att a;
    memset(&a, 0, sizeof(a));
    snprintf(s, sizeof(s), "%s%s.", p, n);
    a.q = rd_lin(r, s, "q_proj", m->d_model, m->d_model, 1);
    a.k = rd_lin(r, s, "k_proj", m->d_model, m->d_model, 1);
    a.v = rd_lin(r, s, "v_proj", m->d_model, m->d_model, 1);
    a.o = rd_lin(r, s, "out_proj", m->d_model, m->d_model, 1);
    snprintf(s, sizeof(s), "%s%s_layer_norm.", p, n);
    a.g = rd_f32(r, s, "weight", (uint64_t) m->d_model, 1);
    a.b = rd_f32(r, s, "bias", (uint64_t) m->d_model, 1);
    return a;
}

// The layers of a reader that also hears: all of them or none.
static int rd_ear(lips_reader * r, ore_lips_model * m) {
    static const char * const names[] = { "ear.norm.weight", "ear.two.weight", "ear.into.weight", "ear.tail.weight" };
    ore_tensor                probe;
    int                       there = 0;
    for (int i = 0; i < 4; ++i) there += ore_gguf_tensor(r->g, names[i], &probe) ? 1 : 0;
    if (there == 0) return 1;
    probe = rd_tensor(r, "ear.two.weight", 0, (uint64_t) (2 * m->d_model));
    if (r->bad || probe.dims[0] < 32 || probe.dims[0] > LIPS_MAX_EAR || probe.dims[0] % 32 != 0) return 0;
    const int dim = (int) probe.dims[0];
    m->ear_ng     = rd_f32(r, "ear.", "norm.weight", (uint64_t) dim, 1);
    m->ear_nb     = rd_f32(r, "ear.", "norm.bias", (uint64_t) dim, 1);
    m->ear_two    = rd_lin(r, "ear.", "two", dim, 2 * m->d_model, 1);
    m->ear_into   = rd_lin(r, "ear.", "into", m->d_model, m->d_model, 1);
    m->ear_tail   = rd_lin(r, "ear.", "tail", m->d_model, m->d_model, 1);
    m->ear_dim    = dim;
    return !r->bad;
}

static int rd_model(lips_reader * r, ore_lips_model * m) {
    const char * arch = NULL;
    size_t       alen = 0;
    if (!ore_gguf_str(r->g, "general.architecture", &arch, &alen) || alen != 10 ||
        memcmp(arch, "flare-lips", 10) != 0) {
        return 0;
    }
    if (!rd_eye_dims(r, m)) return 0;
    rd_eye(r, m, &m->face, "face.");
    rd_eye(r, m, &m->lip, "lip.");
    m->lng  = rd_f32(r, "", "layer_norm.weight", (uint64_t) (3 * m->d_model), 1);
    m->lnb  = rd_f32(r, "", "layer_norm.bias", (uint64_t) (3 * m->d_model), 1);
    m->join = rd_lin(r, "", "post_extract_proj", 3 * m->d_model, m->d_model, 1);
    if (r->bad) return 0;

    // Count Conformer encoder layers.
    int n_enc = 0;
    for (; n_enc < LIPS_MAX_ENC_LAYERS + 1; ++n_enc) {
        char       nm[64];
        ore_tensor probe;
        snprintf(nm, sizeof(nm), "enc.%d.input_layernorm1.weight", n_enc);
        if (!ore_gguf_tensor(r->g, nm, &probe)) break;
    }
    if (n_enc < 1 || n_enc > LIPS_MAX_ENC_LAYERS) return 0;
    for (int k = n_enc; k <= LIPS_MAX_ENC_LAYERS; ++k) {
        char       nm[64];
        ore_tensor probe;
        snprintf(nm, sizeof(nm), "enc.%d.input_layernorm1.weight", k);
        if (ore_gguf_tensor(r->g, nm, &probe)) return 0;
        snprintf(nm, sizeof(nm), "enc.%d.self_attn.q_proj.weight", k);
        if (ore_gguf_tensor(r->g, nm, &probe)) return 0;
    }
    m->enc_layers = n_enc;

    // Infer encoder FF, KV dim, and conv kernel from enc.0.
    ore_tensor t_ff   = rd_tensor(r, "enc.0.mlp1.gate_proj.weight", (uint64_t) m->d_model, 0);
    ore_tensor t_kv   = rd_tensor(r, "enc.0.self_attn.k_proj.weight", (uint64_t) m->d_model, 0);
    ore_tensor t_conv = rd_tensor(r, "enc.0.conv.net.4.conv.weight", (uint64_t) m->d_model, 0);
    if (r->bad || t_ff.dims[1] < 32 || t_ff.dims[1] > LIPS_MAX_FF || t_ff.dims[1] % 32 != 0 ||
        t_kv.dims[1] < 16 || t_kv.dims[1] > (uint64_t) m->d_model ||
        t_conv.type != ORE_T_F32 || t_conv.dims[1] < 1 || t_conv.dims[1] > LIPS_MAX_CONV_K ||
        (t_conv.dims[1] & 1u) == 0) {
        return 0;
    }
    m->d_ff       = (int) t_ff.dims[1];
    m->enc_conv_k = (int) t_conv.dims[1];
    const int kv_dim = (int) t_kv.dims[1];

    uint32_t hd = 64;
    if (!ore_gguf_u32(r->g, "flare.head_dim", &hd)) {
        if (m->d_model % 64 != 0 || kv_dim % 64 != 0) hd = 32;
    }
    if (hd < 16 || hd > (uint32_t) m->d_model || (hd & 15u) != 0 || m->d_model % (int) hd != 0 ||
        kv_dim % (int) hd != 0) {
        return 0;
    }
    m->enc_hd       = (int) hd;
    m->enc_heads    = m->d_model / m->enc_hd;
    m->enc_kv_heads = kv_dim / m->enc_hd;
    if (m->enc_kv_heads < 1 || m->enc_heads % m->enc_kv_heads != 0) return 0;

    for (int i = 0; i < m->enc_layers; ++i) {
        char             s[32];
        lips_enc_layer * l = &m->enc[i];
        snprintf(s, sizeof(s), "enc.%d.", i);
        l->n1   = rd_f32(r, s, "input_layernorm1.weight", (uint64_t) m->d_model, 1);
        l->n2   = rd_f32(r, s, "input_layernorm2.weight", (uint64_t) m->d_model, 1);
        l->n3   = rd_f32(r, s, "input_layernorm3.weight", (uint64_t) m->d_model, 1);
        l->post = rd_f32(r, s, "post_layernorm.weight", (uint64_t) m->d_model, 1);
        l->cn1  = rd_f32(r, s, "conv.net.0.weight", (uint64_t) m->d_model, 1);
        l->cn2  = rd_f32(r, s, "conv.net.6.weight", (uint64_t) m->d_model, 1);
        l->dw   = rd_f32(r, s, "conv.net.4.conv.weight", (uint64_t) m->d_model, (uint64_t) m->enc_conv_k);
        l->dwb  = rd_f32(r, s, "conv.net.4.conv.bias", (uint64_t) m->d_model, 1);
        l->c1   = rd_lin(r, s, "conv.net.1", m->d_model, 2 * m->d_model, 1);
        l->c2   = rd_lin(r, s, "conv.net.8", m->d_model, m->d_model, 1);
        l->q    = rd_lin(r, s, "self_attn.q_proj", m->d_model, m->d_model, 1);
        l->k    = rd_lin(r, s, "self_attn.k_proj", m->d_model, kv_dim, 1);
        l->v    = rd_lin(r, s, "self_attn.v_proj", m->d_model, kv_dim, 1);
        l->o    = rd_lin(r, s, "self_attn.o_proj", m->d_model, m->d_model, 0);
        l->g1   = rd_lin(r, s, "mlp1.gate_proj", m->d_model, m->d_ff, 0);
        l->u1   = rd_lin(r, s, "mlp1.up_proj", m->d_model, m->d_ff, 0);
        l->d1   = rd_lin(r, s, "mlp1.down_proj", m->d_ff, m->d_model, 0);
        l->g2   = rd_lin(r, s, "mlp2.gate_proj", m->d_model, m->d_ff, 0);
        l->u2   = rd_lin(r, s, "mlp2.up_proj", m->d_model, m->d_ff, 0);
        l->d2   = rd_lin(r, s, "mlp2.down_proj", m->d_ff, m->d_model, 0);
    }
    if (r->bad) return 0;

    // Count Transformer decoder layers.
    int n_dec = 0;
    for (; n_dec < LIPS_MAX_DEC_LAYERS + 1; ++n_dec) {
        char       nm[64];
        ore_tensor probe;
        snprintf(nm, sizeof(nm), "dec.%d.fc1.weight", n_dec);
        if (!ore_gguf_tensor(r->g, nm, &probe)) break;
    }
    if (n_dec < 1 || n_dec > LIPS_MAX_DEC_LAYERS) return 0;
    for (int k = n_dec; k <= LIPS_MAX_DEC_LAYERS; ++k) {
        char       nm[64];
        ore_tensor probe;
        snprintf(nm, sizeof(nm), "dec.%d.fc1.weight", k);
        if (ore_gguf_tensor(r->g, nm, &probe)) return 0;
        snprintf(nm, sizeof(nm), "dec.%d.self_attn.q_proj.weight", k);
        if (ore_gguf_tensor(r->g, nm, &probe)) return 0;
    }
    m->dec_layers = n_dec;

    ore_tensor t_dff = rd_tensor(r, "dec.0.fc1.weight", (uint64_t) m->d_model, 0);
    if (r->bad || t_dff.dims[1] < 32 || t_dff.dims[1] > LIPS_MAX_FF || t_dff.dims[1] % 32 != 0) return 0;
    m->dec_ff = (int) t_dff.dims[1];

    uint32_t dheads = 4;
    if (!ore_gguf_u32(r->g, "flare.dec_heads", &dheads)) {
        if (m->d_model % 4 != 0) dheads = 2;
    }
    if (dheads < 1 || dheads > (uint32_t) m->d_model || m->d_model % (int) dheads != 0) return 0;
    m->dec_heads = (int) dheads;
    m->dec_hd    = m->d_model / m->dec_heads;
    if (m->dec_hd < 16 || (m->dec_hd & 15) != 0) return 0;

    for (int i = 0; i < m->dec_layers; ++i) {
        char             s[32];
        lips_dec_layer * d = &m->dec[i];
        snprintf(s, sizeof(s), "dec.%d.", i);
        d->self  = rd_dec_att(r, m, s, "self_attn");
        d->cross = rd_dec_att(r, m, s, "encoder_attn");
        d->fc1   = rd_lin(r, s, "fc1", m->d_model, m->dec_ff, 1);
        d->fc2   = rd_lin(r, s, "fc2", m->dec_ff, m->d_model, 1);
        d->g     = rd_f32(r, s, "final_layer_norm.weight", (uint64_t) m->d_model, 1);
        d->b     = rd_f32(r, s, "final_layer_norm.bias", (uint64_t) m->d_model, 1);
    }

    m->dg = rd_f32(r, "dec.", "layer_norm.weight", (uint64_t) m->d_model, 1);
    m->db = rd_f32(r, "dec.", "layer_norm.bias", (uint64_t) m->d_model, 1);
    ore_tensor t_emb = rd_tensor(r, "dec.embed_tokens.weight", (uint64_t) m->d_model, 0);
    if (r->bad || t_emb.type != ORE_T_F32 || t_emb.dims[1] < 4 || t_emb.dims[1] > LIPS_MAX_VOCAB) return 0;
    m->emb   = (const float *) t_emb.data;
    m->vocab = (int) t_emb.dims[1];
    if (r->bad) return 0;
    if (!rd_ear(r, m)) return 0;

    // Optional embedded decoder dictionary (dict.wrd.txt).
    uint64_t dict_n = 0;
    if (ore_gguf_str_array(r->g, "flare.dict.pieces", &dict_n)) {
        if (dict_n != (uint64_t) m->vocab) return 0;
        m->dict_piece     = (const char **) calloc((size_t) m->vocab, sizeof(const char *));
        m->dict_piece_len = (uint32_t *) calloc((size_t) m->vocab, sizeof(uint32_t));
        if (!m->dict_piece || !m->dict_piece_len) return 0;
        for (int i = 0; i < m->vocab; ++i) {
            const char * s   = NULL;
            size_t       len = 0;
            if (!ore_gguf_str_array_item(r->g, "flare.dict.pieces", (uint64_t) i, &s, &len)) return 0;
            m->dict_piece[i]     = s;
            m->dict_piece_len[i] = (uint32_t) len;
        }
        m->has_dict = 1;
    }

    // Optional embedded SentencePiece model (spm.model).
    uint64_t spm_n = 0;
    if (ore_gguf_str_array(r->g, "flare.spm.pieces", &spm_n)) {
        if (spm_n == 0 || spm_n > LIPS_MAX_VOCAB) return 0;
        if (ore_gguf_f32_array(r->g, "flare.spm.scores", NULL, 0) != (int) spm_n) return 0;
        if (ore_gguf_u32_array(r->g, "flare.spm.types", NULL, 0) != (int) spm_n) return 0;
        const int n       = (int) spm_n;
        m->spm_piece      = (const char **) calloc((size_t) n, sizeof(const char *));
        m->spm_piece_len  = (uint32_t *) calloc((size_t) n, sizeof(uint32_t));
        m->spm_score      = (float *) calloc((size_t) n, sizeof(float));
        m->spm_type       = (uint32_t *) calloc((size_t) n, sizeof(uint32_t));
        if (!m->spm_piece || !m->spm_piece_len || !m->spm_score || !m->spm_type) return 0;
        for (int i = 0; i < n; ++i) {
            const char * s   = NULL;
            size_t       len = 0;
            if (!ore_gguf_str_array_item(r->g, "flare.spm.pieces", (uint64_t) i, &s, &len)) return 0;
            m->spm_piece[i]     = s;
            m->spm_piece_len[i] = (uint32_t) len;
        }
        if (ore_gguf_f32_array(r->g, "flare.spm.scores", m->spm_score, n) != n) return 0;
        if (ore_gguf_u32_array(r->g, "flare.spm.types", m->spm_type, n) != n) return 0;
        m->spm_model_type                 = 1;
        m->spm_unk_id                     = 0;
        m->spm_byte_fallback              = 0;
        m->spm_add_dummy_prefix           = 1;
        m->spm_remove_extra_whitespaces   = 1;
        m->spm_escape_whitespaces         = 1;
        m->spm_treat_whitespace_as_suffix = 0;
        m->spm_normalizer_name            = "nmt_nfkc";
        m->spm_normalizer_name_len        = 8;
        (void) ore_gguf_u32(r->g, "flare.spm.model_type", &m->spm_model_type);
        (void) ore_gguf_u32(r->g, "flare.spm.unk_id", &m->spm_unk_id);
        (void) ore_gguf_bool(r->g, "flare.spm.byte_fallback", &m->spm_byte_fallback);
        (void) ore_gguf_bool(r->g, "flare.spm.add_dummy_prefix", &m->spm_add_dummy_prefix);
        (void) ore_gguf_bool(r->g, "flare.spm.remove_extra_whitespaces", &m->spm_remove_extra_whitespaces);
        (void) ore_gguf_bool(r->g, "flare.spm.escape_whitespaces", &m->spm_escape_whitespaces);
        (void) ore_gguf_bool(r->g, "flare.spm.treat_whitespace_as_suffix", &m->spm_treat_whitespace_as_suffix);
        const char * norm_s = NULL;
        size_t       norm_l = 0;
        if (ore_gguf_str(r->g, "flare.spm.normalizer_name", &norm_s, &norm_l)) {
            m->spm_normalizer_name     = norm_s;
            m->spm_normalizer_name_len = norm_l;
        }
        m->spm_count = n;
    } else if (ore_gguf_f32_array(r->g, "flare.spm.scores", NULL, 0) >= 0 ||
               ore_gguf_u32_array(r->g, "flare.spm.types", NULL, 0) >= 0) {
        return 0;
    }
    return 1;
}

static ore_lips_model * open_from_gguf(ore_gguf * g, const char ** error) {
    ore_lips_model * m = (ore_lips_model *) calloc(1, sizeof(*m));
    if (!m) {
        ore_gguf_close(g);
        if (error) *error = "out of memory";
        return NULL;
    }
    m->g = g;
    lips_reader r = { g, 0 };
    if (!rd_model(&r, m)) {
        if (error) *error = "not a flare-lips model, or a tensor is missing or invalid";
        ore_lips_model_close(m);
        return NULL;
    }
    if (error) *error = NULL;
    return m;
}

ore_lips_model * ore_lips_model_open(const char * path, const char ** error) {
    if (error) *error = "no file named";
    if (!path) return NULL;
    ore_gguf * g = ore_gguf_open(path, error);
    if (!g) return NULL;
    return open_from_gguf(g, error);
}

ore_lips_model * ore_lips_model_open_memory(const void * bytes, size_t size, const char ** error) {
    if (error) *error = "no memory buffer";
    if (!bytes || size == 0) return NULL;
    ore_gguf * g = ore_gguf_open_memory(bytes, size, error);
    if (!g) return NULL;
    return open_from_gguf(g, error);
}

void ore_lips_model_close(ore_lips_model * m) {
    if (!m) return;
    free(m->dict_piece);
    free(m->dict_piece_len);
    free(m->spm_piece);
    free(m->spm_piece_len);
    free(m->spm_score);
    free(m->spm_type);
    ore_gguf_close(m->g);
    free(m);
}

void ore_lips_model_read_ahead(const ore_lips_model * m) {
    if (m) ore_gguf_read_ahead(m->g);
}

int ore_lips_model_vocab(const ore_lips_model * m) { return m ? m->vocab : 0; }
int ore_lips_model_dim(const ore_lips_model * m) { return m ? m->d_model : 0; }
int ore_lips_model_ear_dim(const ore_lips_model * m) { return m ? m->ear_dim : 0; }

int ore_lips_model_has_dict(const ore_lips_model * m) { return m && m->has_dict ? 1 : 0; }

int ore_lips_model_dict_piece(const ore_lips_model * m, int id, char * out, size_t out_cap) {
    if (!m || !m->has_dict || id < 0 || id >= m->vocab) return -1;
    const size_t len = (size_t) m->dict_piece_len[id];
    if (out && out_cap > 0) {
        const size_t copy = len < out_cap - 1 ? len : out_cap - 1;
        if (copy > 0) memcpy(out, m->dict_piece[id], copy);
        out[copy] = '\0';
    }
    return (int) len;
}

ore_status ore_lips_model_spm_info(const ore_lips_model * m, ore_lips_spm_info * out) {
    if (!m || !out) return ORE_ERR_INVALID;
    memset(out, 0, sizeof(*out));
    out->count = m->spm_count;
    if (m->spm_count > 0) {
        out->model_type                 = (int32_t) m->spm_model_type;
        out->unk_id                     = (int32_t) m->spm_unk_id;
        out->byte_fallback              = m->spm_byte_fallback ? 1 : 0;
        out->add_dummy_prefix           = m->spm_add_dummy_prefix ? 1 : 0;
        out->remove_extra_whitespaces   = m->spm_remove_extra_whitespaces ? 1 : 0;
        out->escape_whitespaces         = m->spm_escape_whitespaces ? 1 : 0;
        out->treat_whitespace_as_suffix = m->spm_treat_whitespace_as_suffix ? 1 : 0;
        const size_t nlen               = m->spm_normalizer_name_len < sizeof(out->normalizer_name) - 1
                                              ? m->spm_normalizer_name_len
                                              : sizeof(out->normalizer_name) - 1;
        if (nlen > 0 && m->spm_normalizer_name) memcpy(out->normalizer_name, m->spm_normalizer_name, nlen);
        out->normalizer_name[nlen] = '\0';
    }
    return ORE_OK;
}

int ore_lips_model_spm_piece(const ore_lips_model * m, int index, char * out, size_t out_cap, float * out_score,
                             uint32_t * out_type) {
    if (!m || index < 0 || index >= m->spm_count) return -1;
    if (out_score) *out_score = m->spm_score[index];
    if (out_type) *out_type = m->spm_type[index];
    const size_t len = (size_t) m->spm_piece_len[index];
    if (out && out_cap > 0) {
        const size_t copy = len < out_cap - 1 ? len : out_cap - 1;
        if (copy > 0) memcpy(out, m->spm_piece[index], copy);
        out[copy] = '\0';
    }
    return (int) len;
}

// ---- one person's own lips -------------------------------------------------

// FNV-1a over the numbers of the norms and the word table: they are kept as F32
// in every packing of a reader, so the packing doesn't change the mark.
static uint64_t mark_floats(uint64_t mark, const float * x, size_t n) {
    const uint8_t * p = (const uint8_t *) x;
    for (size_t i = 0; i < n * sizeof(float); ++i) mark = (mark ^ p[i]) * 1099511628211u;
    return mark;
}

uint64_t ore_lips_model_mark(const ore_lips_model * m) {
    if (!m) return 0;
    const size_t D    = (size_t) m->d_model;
    uint64_t     mark = 14695981039346656037u;
    for (int i = 0; i < m->enc_layers; ++i) {
        const lips_enc_layer * l        = &m->enc[i];
        const float * const    n[LN_COUNT] = { l->n1, l->n2, l->n3, l->post, l->cn1, l->cn2 };
        for (int k = 0; k < LN_COUNT; ++k) mark = mark_floats(mark, n[k], D);
    }
    for (int i = 0; i < m->dec_layers; ++i) {
        const lips_dec_layer * d    = &m->dec[i];
        const float * const    n[6] = { d->self.g, d->self.b, d->cross.g, d->cross.b, d->g, d->b };
        for (int k = 0; k < 6; ++k) mark = mark_floats(mark, n[k], D);
    }
    return mark_floats(mark, m->emb, (size_t) m->vocab * D);
}

// One tensor of a part: F32, aligned, of this shape, and every number a number.
static const float * rd_learned(lips_reader * r, const char * p, const char * n, const char * what, int d0, int d1) {
    char s[96];
    snprintf(s, sizeof(s), "%s%s.%s", p, n, what);
    const ore_tensor t = rd_tensor(r, s, (uint64_t) d0, (uint64_t) d1);
    if (r->bad || t.type != ORE_T_F32) {
        r->bad = 1;
        return NULL;
    }
    const float * x = (const float *) t.data;
    for (size_t i = 0; i < (size_t) d0 * (size_t) d1; ++i) {
        if (!isfinite(x[i])) {
            r->bad = 1;
            return NULL;
        }
    }
    return x;
}

// Norm(x) * (1 + scale) + shift. The scale goes into the norm's own weight, and
// where the norm has a bias the shift goes into that; `room` moves on.
static void wear_norm(lips_reader * r, const char * p, const char * n, int D, const float ** g, const float ** b,
                      const float ** shift, float ** room) {
    const float * scale = rd_learned(r, p, n, "scale", D, 1);
    const float * add   = rd_learned(r, p, n, "shift", D, 1);
    if (r->bad) return;
    float * ng = *room;
    for (int i = 0; i < D; ++i) ng[i] = (*g)[i] * (1.0f + scale[i]);
    *g = ng;
    *room += D;
    if (!b) {
        *shift = add;
        return;
    }
    float * nb = *room;
    for (int i = 0; i < D; ++i) nb[i] = (*b)[i] * (1.0f + scale[i]) + add[i];
    *b = nb;
    *room += D;
}

static void wear_lin(lips_reader * r, const char * p, const char * n, int rank, lips_lin * l) {
    l->down = rd_learned(r, p, n, "down", l->in, rank);
    l->up   = rd_learned(r, p, n, "up", l->out, rank);
    l->rank = rank;
}

static int rd_part(lips_reader * r, ore_lips_learned * part) {
    ore_lips_model * m = &part->worn;
    const int        D = m->d_model;
    ore_tensor       t = rd_tensor(r, "enc.0.self_attn.q_proj.down", (uint64_t) D, 0);
    if (r->bad || t.dims[1] < 1 || t.dims[1] > LIPS_MAX_RANK) return 0;
    const int rank = (int) t.dims[1];
    float *   room = part->norms;
    char      s[32];
    for (int i = 0; i < m->enc_layers && !r->bad; ++i) {
        lips_enc_layer * l = &m->enc[i];
        snprintf(s, sizeof(s), "enc.%d.", i);
        const struct { const char * n; const float ** g; } norms[LN_COUNT] = {
            { "input_layernorm1", &l->n1 }, { "input_layernorm2", &l->n2 }, { "input_layernorm3", &l->n3 },
            { "post_layernorm", &l->post }, { "conv.net.0", &l->cn1 },      { "conv.net.6", &l->cn2 },
        };
        for (int k = 0; k < LN_COUNT; ++k) wear_norm(r, s, norms[k].n, D, norms[k].g, NULL, &l->shift[k], &room);
        const struct { const char * n; lips_lin * l; } lins[] = {
            { "mlp1.gate_proj", &l->g1 },   { "mlp1.up_proj", &l->u1 },     { "mlp1.down_proj", &l->d1 },
            { "mlp2.gate_proj", &l->g2 },   { "mlp2.up_proj", &l->u2 },     { "mlp2.down_proj", &l->d2 },
            { "self_attn.q_proj", &l->q },  { "self_attn.k_proj", &l->k },  { "self_attn.v_proj", &l->v },
            { "self_attn.o_proj", &l->o },  { "conv.net.1", &l->c1 },       { "conv.net.8", &l->c2 },
        };
        for (size_t k = 0; k < sizeof(lins) / sizeof(*lins); ++k) wear_lin(r, s, lins[k].n, rank, lins[k].l);
    }
    for (int i = 0; i < m->dec_layers && !r->bad; ++i) {
        lips_dec_layer * d = &m->dec[i];
        snprintf(s, sizeof(s), "dec.%d.", i);
        wear_norm(r, s, "self_attn_layer_norm", D, &d->self.g, &d->self.b, NULL, &room);
        wear_norm(r, s, "encoder_attn_layer_norm", D, &d->cross.g, &d->cross.b, NULL, &room);
        wear_norm(r, s, "final_layer_norm", D, &d->g, &d->b, NULL, &room);
    }
    return !r->bad;
}

static ore_lips_learned * learned_from_gguf(const ore_lips_model * m, ore_gguf * g, const char ** error) {
    const char * arch = NULL, * mark = NULL;
    size_t       alen = 0, mlen = 0;
    char         want[17];
    snprintf(want, sizeof(want), "%016llx", (unsigned long long) ore_lips_model_mark(m));
    const char * what = NULL;
    if (!ore_gguf_str(g, "general.architecture", &arch, &alen) || alen != 18 ||
        memcmp(arch, "flare-lips-learned", 18) != 0) {
        what = "not a learned part";
    } else if (!ore_gguf_str(g, "flare.learned.reader", &mark, &mlen) || mlen != 16 || memcmp(mark, want, 16) != 0) {
        what = "learned on another reader";
    }
    ore_lips_learned * part = what ? NULL : (ore_lips_learned *) calloc(1, sizeof(*part));
    // A weight for each of the Conformer's norms, a weight and a bias for each of the decoder's.
    const size_t floats = ((size_t) m->enc_layers + (size_t) m->dec_layers) * 6u * (size_t) m->d_model;
    if (part) part->norms = (float *) ore_alloc(floats * sizeof(float));
    if (!part || !part->norms) {
        if (error) *error = what ? what : "out of memory";
        free(part);
        ore_gguf_close(g);
        return NULL;
    }
    part->g       = g;
    part->base    = m;
    part->worn    = *m;
    lips_reader r = { g, 0 };
    if (!rd_part(&r, part)) {
        if (error) *error = "a learned number is missing or invalid";
        ore_lips_learned_close(part);
        return NULL;
    }
    if (error) *error = NULL;
    return part;
}

ore_lips_learned * ore_lips_learned_open(const ore_lips_model * m, const char * path, const char ** error) {
    if (error) *error = "no reader or no file named";
    if (!m || !path) return NULL;
    ore_gguf * g = ore_gguf_open(path, error);
    return g ? learned_from_gguf(m, g, error) : NULL;
}

ore_lips_learned * ore_lips_learned_open_memory(const ore_lips_model * m, const void * bytes, size_t size,
                                                const char ** error) {
    if (error) *error = "no reader or no memory buffer";
    if (!m || !bytes || size == 0) return NULL;
    ore_gguf * g = ore_gguf_open_memory(bytes, size, error);
    return g ? learned_from_gguf(m, g, error) : NULL;
}

void ore_lips_learned_close(ore_lips_learned * part) {
    if (!part) return;
    ore_gguf_close(part->g);
    ore_free(part->norms);
    free(part);
}

ore_status ore_lips_wear(ore_lips * s, const ore_lips_learned * part) {
    if (!s || (part && part->base != s->base)) return ORE_ERR_INVALID;
    s->m       = part ? &part->worn : s->base;
    s->T       = 0;
    s->n_nodes = 0;
    return ORE_OK;
}

int ore_lips_wears(const ore_lips * s) { return s && s->m != s->base; }

// ---- session buffers and matrix products -----------------------------------

static float * need_buf(ore_lips * s, ore_buf * b, size_t n) {
    float * p = ore_buf_need(b, n);
    if (!p) s->oom = 1;
    return p;
}

int ore_lips_stopped(const ore_lips * s) { return s && s->abort_fn && s->abort_fn(s->abort_user); }

static float dot_vec(const float * ORE_RESTRICT a, const float * ORE_RESTRICT b, int n) {
    float s[16] = { 0 };
    int   i     = 0;
    for (; i + 16 <= n; i += 16) {
        for (int j = 0; j < 16; ++j) s[j] = ore_fmaf(a[i + j], b[i + j], s[j]);
    }
    for (; i < n; ++i) s[i & 15] = ore_fmaf(a[i], b[i], s[i & 15]);
    float r = 0.0f;
    for (int j = 0; j < 16; ++j) r += s[j];
    return r;
}

typedef struct {
    ore_lips *       s;
    const lips_lin * l;
    const float *    x;
    float *          packed;
    float *          y;
    int              rows;
} mul_job;

static void job_mul_prep(void * ctx, int a, int b, int th) {
    mul_job * p = (mul_job *) ctx;
    (void) th;
    const uint32_t ty = p->l->w.type;
    if (ty == ORE_T_Q8_0) {
        p->s->k->quantize_q80(p->x, (size_t) p->l->in, a, b, &p->s->q80);
    } else if (ty == ORE_T_Q4_K) {
        p->s->k->quantize_q8k(p->x, (size_t) p->l->in, a, b, &p->s->q8k);
    } else {
        ore_pack16(p->x, (size_t) p->l->in, p->rows, p->l->in, a, b, p->packed);
    }
}

static void job_mul_gemm(void * ctx, int a, int b, int th) {
    mul_job * p = (mul_job *) ctx;
    const uint32_t ty = p->l->w.type;
    if (ty == ORE_T_Q8_0) {
        p->s->k->gemm_q80(p->l->w.data, p->l->in, a, b, &p->s->q80, p->y, (size_t) p->l->out);
    } else if (ty == ORE_T_Q4_K) {
        p->s->k->gemm_q4k(p->l->w.data, p->l->in, a, b, &p->s->q8k, p->y, (size_t) p->l->out);
    } else {
        p->s->k->gemm_f32(p->l->w.data, ty == ORE_T_F16, (size_t) p->l->in, p->l->in, a, b, p->packed, p->rows,
                          p->y, (size_t) p->l->out, p->s->ts[th].f.p);
    }
}

static void job_mul_bias(void * ctx, int a, int b, int th) {
    mul_job * p = (mul_job *) ctx;
    (void) th;
    for (int i = a; i < b; ++i) {
        float * row = p->y + (size_t) i * (size_t) p->l->out;
        for (int j = 0; j < p->l->out; ++j) row[j] += p->l->b[j];
    }
}

// y += (x down^T) up, what a lesson added.
static void job_mul_learned(void * ctx, int a, int b, int th) {
    const mul_job *  p = (const mul_job *) ctx;
    const lips_lin * l = p->l;
    (void) th;
    for (int i = a; i < b; ++i) {
        const float * x = p->x + (size_t) i * (size_t) l->in;
        float *       y = p->y + (size_t) i * (size_t) l->out;
        for (int r = 0; r < l->rank; ++r) {
            const float   w  = dot_vec(x, l->down + (size_t) r * (size_t) l->in, l->in);
            const float * up = l->up + (size_t) r * (size_t) l->out;
            for (int j = 0; j < l->out; ++j) y[j] = ore_fmaf(w, up[j], y[j]);
        }
    }
}

// y = x W^T + b for `rows` rows, and what a lesson added.
static void multiply(ore_lips * s, const lips_lin * l, const float * x, int rows, float * y) {
    if (s->oom || rows <= 0) return;
    const int blocks = ore_frame_blocks(rows);
    mul_job   p      = { s, l, x, NULL, y, rows };
    if (l->w.type == ORE_T_Q8_0) {
        if (!ore_qact_reserve(&s->q80, rows, l->in, ORE_Q80_BLOCK)) {
            s->oom = 1;
            return;
        }
    } else if (l->w.type == ORE_T_Q4_K) {
        if (!ore_qact_reserve(&s->q8k, rows, l->in, ORE_Q4K_BLOCK)) {
            s->oom = 1;
            return;
        }
    } else {
        p.packed = need_buf(s, &s->buf[LB_PACK], (size_t) blocks * (size_t) l->in * ORE_FB);
        for (int t = 0; t < s->threads; ++t) need_buf(s, &s->ts[t].f, (size_t) 6 * (size_t) l->in);
    }
    if (s->oom) return;
    ore_parallel_for(s->pool, blocks, 1, job_mul_prep, &p);
    ore_parallel_for(s->pool, l->out, 48, job_mul_gemm, &p);
    if (l->b) ore_parallel_for(s->pool, rows, 64, job_mul_bias, &p);
    if (l->rank > 0) ore_parallel_for(s->pool, rows, 16, job_mul_learned, &p);
}

// ---- elementwise steps -----------------------------------------------------

static void rms_norm(const float * x, float * y, const float * w, const float * shift, int rows, int D) {
    for (int t = 0; t < rows; ++t) {
        const float * a = x + (size_t) t * (size_t) D;
        float         lanes[16] = { 0 };
        for (int i = 0; i < D; ++i) lanes[i & 15] = ore_fmaf(a[i], a[i], lanes[i & 15]);
        float sum = 0.0f;
        for (int i = 0; i < 16; ++i) sum += lanes[i];
        const float inv = 1.0f / sqrtf(sum / (float) D + 1e-6f);
        float *     dst = y + (size_t) t * (size_t) D;
        for (int i = 0; i < D; ++i) dst[i] = a[i] * inv * w[i];
        if (shift) {
            for (int i = 0; i < D; ++i) dst[i] += shift[i];
        }
    }
}

// x * Phi(x), Abramowitz & Stegun 7.1.26 (matching lips.c).
static void gelu_inplace(float * ORE_RESTRICT x, size_t n) {
    for (size_t i = 0; i < n; ++i) {
        const float z = fabsf(x[i]) * 0.70710678f;
        const float t = 1.0f / (1.0f + 0.3275911f * z);
        float       q = -z * z;
        if (q < -87.0f) q = -87.0f;
        float       f = q * 1.44269504f;
        const float r = (float) (int32_t) (f - 0.5f);
        f             = (f - r) * 0.69314718f;
        float e = 1.0f + f * (1.0f + f * (0.5f + f * (0.16666667f + f * (0.041666667f +
                                                                         f * (0.0083333333f + f * 0.0013888889f)))));
        const int32_t bits = ((int32_t) r + 127) << 23;
        float         pow2;
        memcpy(&pow2, &bits, 4);
        e *= pow2;
        const float s = 1.0f - e * t * (0.254829592f + t * (-0.284496736f + t * (1.421413741f +
                                                                                  t * (-1.453152027f + t * 1.061405429f))));
        x[i] *= 0.5f * (1.0f + (x[i] < 0.0f ? -s : s));
    }
}

// ---- ConvNeXt visual front end (CPU) ---------------------------------------

typedef struct {
    ore_lips *             s;
    const lips_eye_block * b;
    const float *          x;
    float *                y;
    int                    sz, c, ks;
} dw2_job;

static void job_dw2(void * ctx, int a, int b, int th) {
    dw2_job *     j = (dw2_job *) ctx;
    (void) th;
    const int     sz = j->sz, c = j->c, k = j->ks, h = k / 2;
    const float * tap[LIPS_MAX_EYE_K * LIPS_MAX_EYE_K];
    float         tmp[LIPS_MAX_DIM];
    for (int f = a; f < b; ++f) {
        const float * p = j->x + (size_t) f * (size_t) sz * (size_t) sz * (size_t) c;
        for (int py = 0; py < sz; ++py) {
            for (int px = 0; px < sz; ++px) {
                for (int v = 0; v < k; ++v) {
                    for (int u = 0; u < k; ++u) {
                        const int yy = py + v - h, xx = px + u - h;
                        tap[v * k + u] = (yy < 0 || xx < 0 || yy >= sz || xx >= sz)
                                             ? NULL
                                             : p + ((size_t) yy * (size_t) sz + (size_t) xx) * (size_t) c;
                    }
                }
                j->s->k->dwconv_bias(tap, j->b->dw, k * k, c, j->b->dwb, tmp);
                j->s->k->layer_norm(tmp, j->y + (((size_t) f * (size_t) sz + (size_t) py) * (size_t) sz + (size_t) px) * (size_t) c,
                                    c, j->b->g, j->b->nb, 1e-6f);
            }
        }
    }
}

static inline float norm_pixel(uint8_t px) { return ((float) px / 255.0f - 0.421f) / 0.165f; }

// Runs ConvNeXt `e` on `out_n` frames starting at global frame `out_start`,
// reading raw 96x96 uint8 frames from `pic` (which holds `pic_count` frames
// starting at global index `pic_start`) with full-clip bounds `[0, total_T)`.
static int see_cpu(ore_lips * s, const lips_eye * e, const uint8_t * pic, int pic_start, int pic_count,
                   int out_start, int out_n, int total_T, float * out) {
    static const int S[LIPS_STAGES] = { 22, 11, 6, 3 };
    const ore_lips_model * m = s->m;

    // Max activation size across all 4 stages for one batch of LIPS_SEE_BATCH frames.
    size_t max_elems = (size_t) LIPS_SEE_BATCH * 484u * (size_t) ORE_MAX(LIPS_STEM_IN, 4 * m->eye_c[0]);
    for (int st = 1; st < LIPS_STAGES; ++st) {
        const size_t r  = (size_t) LIPS_SEE_BATCH * (size_t) S[st] * (size_t) S[st];
        const size_t e1 = r * (size_t) (4 * m->eye_c[st]);
        const size_t e2 = r * (size_t) (4 * m->eye_c[st - 1]);
        if (e1 > max_elems) max_elems = e1;
        if (e2 > max_elems) max_elems = e2;
    }
    const size_t pack_stem = (size_t) ore_frame_blocks(LIPS_SEE_BATCH * 484) * LIPS_STEM_IN * ORE_FB;
    float * x = need_buf(s, &s->buf[LB_SEE_X], max_elems);
    float * y = need_buf(s, &s->buf[LB_SEE_Y], max_elems);
    float * z = need_buf(s, &s->buf[LB_SEE_Z], ORE_MAX(max_elems, pack_stem));
    for (int t = 0; t < s->threads; ++t) need_buf(s, &s->ts[t].f, 6u * LIPS_STEM_IN);
    if (s->oom) return 0;

    for (int off = 0; off < out_n; off += LIPS_SEE_BATCH) {
        if (ore_lips_stopped(s)) return 0;
        const int n  = ORE_MIN(LIPS_SEE_BATCH, out_n - off);
        const int px = n * 22 * 22;

        // 5-frame temporal 4x4 patch gather with 88x88 center crop & normalize.
        for (int f = 0; f < n; ++f) {
            const int gf = out_start + off + f;
            for (int v = 0; v < 22; ++v) {
                for (int u = 0; u < 22; ++u) {
                    float * dst = y + (((size_t) f * 22u + (size_t) v) * 22u + (size_t) u) * LIPS_STEM_IN;
                    for (int d = 0; d < 5; ++d) {
                        const int g = gf + d - 2;
                        if (g < 0 || g >= total_T || g < pic_start || g >= pic_start + pic_count) {
                            memset(dst + d * 16, 0, 16u * sizeof(float));
                        } else {
                            const uint8_t * fr = pic + (size_t) (g - pic_start) * LIPS_FRAME_PIXELS;
                            for (int i = 0; i < 4; ++i) {
                                const uint8_t * row = fr + (size_t) (v * 4 + i + 4) * ORE_LIPS_FRAME_SIZE + (size_t) (u * 4 + 4);
                                dst[d * 16 + i * 4 + 0] = norm_pixel(row[0]);
                                dst[d * 16 + i * 4 + 1] = norm_pixel(row[1]);
                                dst[d * 16 + i * 4 + 2] = norm_pixel(row[2]);
                                dst[d * 16 + i * 4 + 3] = norm_pixel(row[3]);
                            }
                        }
                    }
                }
            }
        }
        ore_pack16(y, LIPS_STEM_IN, px, LIPS_STEM_IN, 0, ore_frame_blocks(px), z);
        s->k->gemm_f32(e->stem, 0, LIPS_STEM_IN, LIPS_STEM_IN, 0, m->eye_c[0], z, px, y, (size_t) m->eye_c[0],
                       s->ts[0].f.p);
        for (int i = 0; i < px; ++i) {
            s->k->layer_norm(y + (size_t) i * (size_t) m->eye_c[0], x + (size_t) i * (size_t) m->eye_c[0],
                             m->eye_c[0], e->sg, e->sb, 1e-6f);
        }

        for (int st = 0; st < LIPS_STAGES; ++st) {
            const int w = S[st], c = m->eye_c[st];
            if (st > 0) {
                const int ow = S[st - 1], oc = m->eye_c[st - 1], pad = (st == 2);
                const int orows = n * ow * ow;
                for (int i = 0; i < orows; ++i) {
                    s->k->layer_norm(x + (size_t) i * (size_t) oc, y + (size_t) i * (size_t) oc,
                                     oc, e->dn[st].g, e->dn[st].b, 1e-6f);
                }
                for (int f = 0; f < n; ++f) {
                    for (int v = 0; v < w; ++v) {
                        for (int u = 0; u < w; ++u) {
                            for (int q = 0; q < 4; ++q) {
                                const int yy = v * 2 - pad + q / 2, xx = u * 2 - pad + q % 2;
                                float *   dst = z + ((((size_t) f * (size_t) w + (size_t) v) * (size_t) w + (size_t) u) * 4u + (size_t) q) * (size_t) oc;
                                if (yy < 0 || xx < 0 || yy >= ow || xx >= ow) {
                                    memset(dst, 0, (size_t) oc * sizeof(float));
                                } else {
                                    memcpy(dst, y + (((size_t) f * (size_t) ow + (size_t) yy) * (size_t) ow + (size_t) xx) * (size_t) oc,
                                           (size_t) oc * sizeof(float));
                                }
                            }
                        }
                    }
                }
                multiply(s, &e->dn[st].conv, z, n * w * w, x);
                if (s->oom) return 0;
            }
            for (int b = 0; b < LIPS_STAGE_BLOCKS; ++b) {
                const int rows = n * w * w;
                dw2_job   j    = { s, &e->bl[st][b], x, y, w, c, m->eye_k[st] };
                ore_parallel_for(s->pool, n, 1, job_dw2, &j);
                multiply(s, &e->bl[st][b].up, y, rows, z);
                if (s->oom) return 0;
                gelu_inplace(z, (size_t) rows * 4u * (size_t) c);
                multiply(s, &e->bl[st][b].down, z, rows, y);
                if (s->oom) return 0;
                for (int i = 0; i < rows; ++i) {
                    float *       xr = x + (size_t) i * (size_t) c;
                    const float * yr = y + (size_t) i * (size_t) c;
                    for (int q = 0; q < c; ++q) xr[q] = ore_fmaf(e->bl[st][b].gamma[q], yr[q], xr[q]);
                }
            }
        }

        // Spatial 3x3 average pool + LayerNorm + proj.
        for (int f = 0; f < n; ++f) {
            float avg[LIPS_MAX_DIM];
            memset(avg, 0, (size_t) m->d_model * sizeof(float));
            for (int p9 = 0; p9 < 9; ++p9) {
                const float * src = x + ((size_t) f * 9u + (size_t) p9) * (size_t) m->d_model;
                for (int q = 0; q < m->d_model; ++q) avg[q] += src[q];
            }
            for (int q = 0; q < m->d_model; ++q) avg[q] /= 9.0f;
            s->k->layer_norm(avg, y + (size_t) f * (size_t) m->d_model, m->d_model, e->ng, e->nb, 1e-5f);
        }
        multiply(s, &e->proj, y, n, out + (size_t) off * (size_t) m->d_model);
        if (s->oom) return 0;
    }
    return 1;
}

static int run_see(ore_lips * s, const lips_eye * e, const uint8_t * pic, int pic_start, int pic_count,
                   int out_start, int out_n, int total_T, float * out) {
#if ORE_LIPS_METAL
    if (ore_lips_uses_gpu(s)) {
        const int rc = ore_lips_metal_see(s, e, pic, pic_start, pic_count, out_start, out_n, total_T, out);
        if (rc >= 0) return rc;
        if (ore_lips_stopped(s)) return 0;
        // Metal failed: fall back cleanly to CPU.
    }
#endif
    return see_cpu(s, e, pic, pic_start, pic_count, out_start, out_n, total_T, out);
}

// Runs both eyes (face + lip) and post-extract join on `out_n` frames starting
// at `out_start`, writing `[out_n][d_model]` into `s->buf[LB_JOINED]` at offset
// `out_start * d_model`.
static int frontend_span(ore_lips * s, const uint8_t * lip, const uint8_t * face, int pic_start, int pic_count,
                         int out_start, int out_n, int total_T) {
    if (out_n <= 0) return 1;
    const ore_lips_model * m = s->m;
    const int              D = m->d_model;
    float * fa     = need_buf(s, &s->buf[LB_FACE_OUT], (size_t) out_n * (size_t) D);
    float * li     = need_buf(s, &s->buf[LB_LIP_OUT], (size_t) out_n * (size_t) D);
    float * j_in   = need_buf(s, &s->buf[LB_JOIN_IN], (size_t) out_n * 3u * (size_t) D);
    float * j_norm = need_buf(s, &s->buf[LB_JOIN_NORM], (size_t) out_n * 3u * (size_t) D);
    float * joined = need_buf(s, &s->buf[LB_JOINED], (size_t) (out_start + out_n) * (size_t) D);
    if (s->oom) return 0;

    if (!run_see(s, &m->face, face, pic_start, pic_count, out_start, out_n, total_T, fa)) return 0;
    if (ore_lips_stopped(s)) return 0;
    if (!run_see(s, &m->lip, lip, pic_start, pic_count, out_start, out_n, total_T, li)) return 0;
    if (ore_lips_stopped(s)) return 0;

    for (int t = 0; t < out_n; ++t) {
        float * dst = j_in + (size_t) t * 3u * (size_t) D;
        memset(dst, 0, (size_t) D * sizeof(float));
        memcpy(dst + D, fa + (size_t) t * (size_t) D, (size_t) D * sizeof(float));
        memcpy(dst + 2 * D, li + (size_t) t * (size_t) D, (size_t) D * sizeof(float));
        s->k->layer_norm(dst, j_norm + (size_t) t * 3u * (size_t) D, 3 * D, m->lng, m->lnb, 1e-5f);
    }
    multiply(s, &m->join, j_norm, out_n, joined + (size_t) out_start * (size_t) D);
    return !s->oom;
}

// ---- Conformer encoder -----------------------------------------------------

typedef struct {
    ore_lips *    s;
    const float * q, * k, * v;
    float *       o;
    int           T;
} att_job;

static void job_attend(void * ctx, int a, int b, int th) {
    att_job *              j  = (att_job *) ctx;
    const ore_lips_model * m  = j->s->m;
    const int              T  = j->T, D = m->d_model, hd = m->enc_hd, kv = m->enc_kv_heads;
    const int              gr = m->enc_heads / kv;
    const float            sc = 1.0f / sqrtf((float) hd);
    float *                sc_buf = j->s->ts[th].scores.p;
    for (int h = a; h < b; ++h) {
        const int g = h / gr;
        for (int t = 0; t < T; ++t) {
            const float * q = j->q + (size_t) t * (size_t) D + (size_t) h * (size_t) hd;
            float *       o = j->o + (size_t) t * (size_t) D + (size_t) h * (size_t) hd;
            for (int u = 0; u < T; ++u) {
                sc_buf[u] = dot_vec(q, j->k + ((size_t) u * (size_t) kv + (size_t) g) * (size_t) hd, hd) * sc;
            }
            j->s->k->softmax(sc_buf, T);
            memset(o, 0, (size_t) hd * sizeof(float));
            for (int u = 0; u < T; ++u) {
                const float * v = j->v + ((size_t) u * (size_t) kv + (size_t) g) * (size_t) hd;
                const float   w = sc_buf[u];
                for (int i = 0; i < hd; ++i) o[i] = ore_fmaf(w, v[i], o[i]);
            }
        }
    }
}

static void rope_half_split(float * x, int T, int heads, int hd) {
    const double ln_base = log(1e6);
    for (int t = 0; t < T; ++t) {
        for (int i = 0; i < hd / 2; ++i) {
            const float ang = (float) t * (float) exp(-ln_base * (2.0 * (double) i / (double) hd));
            const float c   = cosf(ang);
            const float sn  = sinf(ang);
            for (int h = 0; h < heads; ++h) {
                float *     p = x + ((size_t) t * (size_t) heads + (size_t) h) * (size_t) hd;
                const float u = p[i], v = p[i + hd / 2];
                p[i]          = u * c - v * sn;
                p[i + hd / 2] = v * c + u * sn;
            }
        }
    }
}

static void enc_ffn(ore_lips * s, const lips_lin * g, const lips_lin * u, const lips_lin * d, const float * n,
                    const float * shift, float * x, int T, float * a, float * b, float * c) {
    const int D = s->m->d_model, FF = s->m->d_ff;
    rms_norm(x, a, n, shift, T, D);
    multiply(s, g, a, T, b);
    multiply(s, u, a, T, c);
    if (s->oom) return;
    s->k->silu(b, (size_t) T * (size_t) FF);
    for (size_t i = 0; i < (size_t) T * (size_t) FF; ++i) b[i] *= c[i];
    multiply(s, d, b, T, a);
    if (s->oom) return;
    for (size_t i = 0; i < (size_t) T * (size_t) D; ++i) x[i] = ore_fmaf(0.5f, a[i], x[i]);
}

// What was heard, one row for each of `T` pictures; where the hearing has ended the rows are zero.
static const float * hear(ore_lips * s, int T) {
    const ore_lips_model * m    = s->m;
    const size_t           D    = (size_t) m->d_model, E = (size_t) m->ear_dim;
    const int              n    = ORE_MIN(s->ear_rows, (T + 1) / 2);
    const size_t           rows = (size_t) ORE_MAX(T, 2 * n), told = 2u * (size_t) n;
    float *                norm = need_buf(s, &s->buf[LB_EAR_NORM], (size_t) n * E);
    float *                h    = need_buf(s, &s->buf[LB_EAR_H], rows * D);
    if (s->oom) return NULL;
    for (int t = 0; t < n; ++t) {
        s->k->layer_norm(s->buf[LB_EAR].p + (size_t) t * E, norm + (size_t) t * E, m->ear_dim, m->ear_ng, m->ear_nb, 1e-5f);
    }
    multiply(s, &m->ear_two, norm, n, h);
    if (s->oom) return NULL;
    gelu_inplace(h, told * D);
    memset(h + told * D, 0, (rows - told) * D * sizeof(float));
    return h;
}

static int run_conformer_and_cross_kv(ore_lips * s, int T, float * out_enc) {
    const ore_lips_model * m  = s->m;
    const int              D  = m->d_model;
    const int              FF = m->d_ff;
    const size_t           td = (size_t) T * (size_t) D;
    const size_t           w  = (size_t) T * (size_t) ORE_MAX(FF, 2 * D);

    float * enc = need_buf(s, &s->buf[LB_ENC], td);
    float * a   = need_buf(s, &s->buf[LB_ENC_A], w);
    float * b   = need_buf(s, &s->buf[LB_ENC_B], w);
    float * c   = need_buf(s, &s->buf[LB_ENC_C], w);
    float * d   = need_buf(s, &s->buf[LB_ENC_D], w);
    for (int t = 0; t < s->threads; ++t) need_buf(s, &s->ts[t].scores, (size_t) T);
    if (s->oom) return 0;

    memcpy(enc, s->buf[LB_JOINED].p, td * sizeof(float));
    const float * heard = s->ear_rows > 0 ? hear(s, T) : NULL;
    if (heard) {
        multiply(s, &m->ear_into, heard, T, a);
        for (size_t q = 0; !s->oom && q < td; ++q) enc[q] += a[q];
    }
    if (s->oom) return 0;

    const float * taps[LIPS_MAX_CONV_K];
    const int     half_k = m->enc_conv_k / 2;

    for (int i = 0; i < m->enc_layers; ++i) {
        if (ore_lips_stopped(s)) return 0;
        const lips_enc_layer * l = &m->enc[i];

        enc_ffn(s, &l->g1, &l->u1, &l->d1, l->n1, l->shift[LN_N1], enc, T, a, b, c);
        if (s->oom) return 0;

        rms_norm(enc, a, l->n2, l->shift[LN_N2], T, D);
        multiply(s, &l->q, a, T, b);
        multiply(s, &l->k, a, T, c);
        multiply(s, &l->v, a, T, d);
        if (s->oom) return 0;
        rope_half_split(b, T, m->enc_heads, m->enc_hd);
        rope_half_split(c, T, m->enc_kv_heads, m->enc_hd);
        att_job aj = { s, b, c, d, a, T };
        ore_parallel_for(s->pool, m->enc_heads, 1, job_attend, &aj);
        multiply(s, &l->o, a, T, b);
        if (s->oom) return 0;
        for (size_t q = 0; q < td; ++q) enc[q] += b[q];

        rms_norm(enc, a, l->cn1, l->shift[LN_CN1], T, D);
        multiply(s, &l->c1, a, T, b);
        if (s->oom) return 0;
        for (int t = 0; t < T; ++t) {
            s->k->glu(b + (size_t) t * 2u * (size_t) D, b + (size_t) t * 2u * (size_t) D + (size_t) D,
                      a + (size_t) t * (size_t) D, (size_t) D);
        }
        for (int t = 0; t < T; ++t) {
            for (int q = 0; q < m->enc_conv_k; ++q) {
                const int u = t + q - half_k;
                taps[q]     = (u < 0 || u >= T) ? NULL : a + (size_t) u * (size_t) D;
            }
            s->k->dwconv_bias(taps, l->dw, m->enc_conv_k, D, l->dwb, b + (size_t) t * (size_t) D);
        }
        rms_norm(b, a, l->cn2, l->shift[LN_CN2], T, D);
        s->k->silu(a, td);
        multiply(s, &l->c2, a, T, b);
        if (s->oom) return 0;
        for (size_t q = 0; q < td; ++q) enc[q] += b[q];

        enc_ffn(s, &l->g2, &l->u2, &l->d2, l->n3, l->shift[LN_N3], enc, T, a, b, c);
        if (s->oom) return 0;
        rms_norm(enc, a, l->post, l->shift[LN_POST], T, D);
        memcpy(enc, a, td * sizeof(float));
    }

    if (ore_lips_stopped(s)) return 0;
    if (heard) {
        multiply(s, &m->ear_tail, heard, T, a);
        if (s->oom) return 0;
        for (size_t q = 0; q < td; ++q) enc[q] += a[q];
    }

    // Precompute cross-attention K/V for every decoder layer.
    if (td > s->ckv_cap) {
        for (int i = 0; i < m->dec_layers; ++i) {
            float * nk = (float *) ore_alloc(td * sizeof(float));
            float * nv = (float *) ore_alloc(td * sizeof(float));
            if (!nk || !nv) {
                ore_free(nk);
                ore_free(nv);
                s->oom = 1;
                return 0;
            }
            ore_free(s->ck[i]);
            ore_free(s->cv[i]);
            s->ck[i] = nk;
            s->cv[i] = nv;
        }
        s->ckv_cap = td;
    }
    for (int i = 0; i < m->dec_layers; ++i) {
        if (ore_lips_stopped(s)) return 0;
        multiply(s, &m->dec[i].cross.k, enc, T, s->ck[i]);
        multiply(s, &m->dec[i].cross.v, enc, T, s->cv[i]);
        if (s->oom) return 0;
    }

    s->T       = T;
    s->n_nodes = 0;
    if (out_enc) memcpy(out_enc, enc, td * sizeof(float));
    return 1;
}

// ---- public encoding & incremental front-end API ---------------------------

static void reset_stream(ore_lips * s) {
    s->streaming        = 0;
    s->stream_received  = 0;
    s->stream_processed = 0;
    s->stage_start      = 0;
    s->stage_count      = 0;
}

ore_status ore_lips_encode(ore_lips * s, const uint8_t * lip, const uint8_t * face, int n_frames, float * out_enc) {
    if (!s || n_frames < 0 || n_frames > ORE_LIPS_MAX_FRAMES || (n_frames > 0 && (!lip || !face))) {
        return ORE_ERR_INVALID;
    }
    reset_stream(s);
    s->oom     = 0;
    s->T       = 0;
    s->n_nodes = 0;
    memset(&s->timings, 0, sizeof(s->timings));
    if (n_frames == 0) return ORE_OK;
    if (ore_lips_stopped(s)) return ORE_ERR_ABORTED;

    const double t0 = ore_now_ms();
    if (!frontend_span(s, lip, face, 0, n_frames, 0, n_frames, n_frames)) {
        return s->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
    }
    const double t1     = ore_now_ms();
    s->timings.frontend_ms = t1 - t0;

    if (!run_conformer_and_cross_kv(s, n_frames, out_enc)) {
        s->T       = 0;
        s->n_nodes = 0;
        return s->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
    }
    s->timings.encoder_ms = ore_now_ms() - t1;
    return ORE_OK;
}

ore_status ore_lips_begin(ore_lips * s) {
    if (!s) return ORE_ERR_INVALID;
    reset_stream(s);
    s->oom       = 0;
    s->T         = 0;
    s->n_nodes   = 0;
    s->streaming = 1;
    memset(&s->timings, 0, sizeof(s->timings));
    return ORE_OK;
}

ore_status ore_lips_feed(ore_lips * s, const uint8_t * lip, const uint8_t * face, int n_frames) {
    if (!s || !s->streaming || n_frames < 0 || (n_frames > 0 && (!lip || !face)) ||
        n_frames > ORE_LIPS_MAX_FRAMES - s->stream_received) {
        return ORE_ERR_INVALID;
    }
    if (n_frames == 0) return ORE_OK;
    if (ore_lips_stopped(s)) {
        reset_stream(s);
        return ORE_ERR_ABORTED;
    }

    s->oom = 0;
    const int need_frames = s->stage_count + n_frames;
    if (need_frames > s->stage_cap) {
        const size_t bytes = (size_t) need_frames * LIPS_FRAME_PIXELS;
        uint8_t *    nl    = (uint8_t *) realloc(s->stage_lip, bytes);
        if (!nl) {
            s->oom = 1;
            reset_stream(s);
            return ORE_ERR_MEMORY;
        }
        s->stage_lip = nl;
        uint8_t * nf = (uint8_t *) realloc(s->stage_face, bytes);
        if (!nf) {
            s->oom = 1;
            reset_stream(s);
            return ORE_ERR_MEMORY;
        }
        s->stage_face = nf;
        s->stage_cap  = need_frames;
    }

    memcpy(s->stage_lip + (size_t) s->stage_count * LIPS_FRAME_PIXELS, lip, (size_t) n_frames * LIPS_FRAME_PIXELS);
    memcpy(s->stage_face + (size_t) s->stage_count * LIPS_FRAME_PIXELS, face, (size_t) n_frames * LIPS_FRAME_PIXELS);
    s->stage_count += n_frames;
    s->stream_received += n_frames;

    // Any frame t <= stream_received - 3 has all 5 temporal neighbors [t-2..t+2] known.
    // Batch live dispatches to 8 frames (320 ms) to avoid 1-frame GEMM / GPU CB overhead;
    // ore_lips_finish flushes the remaining tail bit-identically.
    enum { LIPS_SEE_BATCH = 8 };
    const int ready = (s->stream_received - 2) - s->stream_processed;
    if (ready >= LIPS_SEE_BATCH) {
        // Reserve joined buffer up to stream_received (preserve previous frames!).
        const size_t want_joined = (size_t) s->stream_received * (size_t) s->m->d_model;
        if (want_joined > s->buf[LB_JOINED].cap) {
            const size_t new_cap = ORE_MAX(want_joined, s->buf[LB_JOINED].cap * 2);
            float *      nj      = (float *) ore_alloc(new_cap * sizeof(float));
            if (!nj) {
                s->oom = 1;
                reset_stream(s);
                return ORE_ERR_MEMORY;
            }
            if (s->buf[LB_JOINED].p && s->stream_processed > 0) {
                memcpy(nj, s->buf[LB_JOINED].p, (size_t) s->stream_processed * (size_t) s->m->d_model * sizeof(float));
            }
            ore_free(s->buf[LB_JOINED].p);
            s->buf[LB_JOINED].p   = nj;
            s->buf[LB_JOINED].cap = new_cap;
        }

        const double t0 = ore_now_ms();
        // total_T is at least stream_received (no right-border frame is in [stream_processed..stream_processed+ready)).
        if (!frontend_span(s, s->stage_lip, s->stage_face, s->stage_start, s->stage_count, s->stream_processed, ready,
                           s->stream_received)) {
            const int oom = s->oom;
            reset_stream(s);
            return oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
        }
        s->timings.frontend_ms += ore_now_ms() - t0;
        s->stream_processed += ready;

        // Retain only the 2 left-context frames before stream_processed plus unprocessed tail.
        const int keep_from = ORE_MAX(0, s->stream_processed - 2);
        const int drop      = keep_from - s->stage_start;
        if (drop > 0) {
            const int keep = s->stage_count - drop;
            if (keep > 0) {
                memmove(s->stage_lip, s->stage_lip + (size_t) drop * LIPS_FRAME_PIXELS,
                        (size_t) keep * LIPS_FRAME_PIXELS);
                memmove(s->stage_face, s->stage_face + (size_t) drop * LIPS_FRAME_PIXELS,
                        (size_t) keep * LIPS_FRAME_PIXELS);
            }
            s->stage_start = keep_from;
            s->stage_count = keep;
        }
    }
    return ORE_OK;
}

// The eyes look at the pictures that still wait for a neighbour. The stream is over then, however it ends,
// and LB_JOINED holds the rows of all `*frames` pictures.
static ore_status finish_eyes(ore_lips * s, int * frames) {
    if (!s || !s->streaming) return ORE_ERR_INVALID;
    const int T    = s->stream_received;
    const int left = T - s->stream_processed;
    *frames        = T;
    s->oom         = 0;
    if (T > 0 && ore_lips_stopped(s)) {
        reset_stream(s);
        return ORE_ERR_ABORTED;
    }

    if (left > 0) {
        const size_t want_joined = (size_t) T * (size_t) s->m->d_model;
        if (want_joined > s->buf[LB_JOINED].cap) {
            float * nj = (float *) ore_alloc(want_joined * sizeof(float));
            if (!nj) {
                s->oom = 1;
                reset_stream(s);
                return ORE_ERR_MEMORY;
            }
            if (s->buf[LB_JOINED].p && s->stream_processed > 0) {
                memcpy(nj, s->buf[LB_JOINED].p, (size_t) s->stream_processed * (size_t) s->m->d_model * sizeof(float));
            }
            ore_free(s->buf[LB_JOINED].p);
            s->buf[LB_JOINED].p   = nj;
            s->buf[LB_JOINED].cap = want_joined;
        }

        const double t0 = ore_now_ms();
        if (!frontend_span(s, s->stage_lip, s->stage_face, s->stage_start, s->stage_count, s->stream_processed, left, T)) {
            const int oom = s->oom;
            reset_stream(s);
            return oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
        }
        s->timings.frontend_ms += ore_now_ms() - t0;
    }
    reset_stream(s);
    return ORE_OK;
}

ore_status ore_lips_finish(ore_lips * s, float * out_enc) {
    int              T      = 0;
    const ore_status status = finish_eyes(s, &T);
    if (status != ORE_OK) return status;
    if (T == 0) {
        s->T       = 0;
        s->n_nodes = 0;
        return ORE_OK;
    }
    const double t1 = ore_now_ms();
    if (!run_conformer_and_cross_kv(s, T, out_enc)) {
        s->T       = 0;
        s->n_nodes = 0;
        return s->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
    }
    s->timings.encoder_ms = ore_now_ms() - t1;
    return ORE_OK;
}

ore_status ore_lips_finish_rows(ore_lips * s, float * out_rows, int room) {
    if (!s || !s->streaming || !out_rows || room < s->stream_received) return ORE_ERR_INVALID;
    int              T      = 0;
    const ore_status status = finish_eyes(s, &T);
    if (status != ORE_OK) return status;
    s->T       = 0;
    s->n_nodes = 0;
    if (T > 0) memcpy(out_rows, s->buf[LB_JOINED].p, (size_t) T * (size_t) s->m->d_model * sizeof(float));
    return ORE_OK;
}

ore_status ore_lips_encode_rows(ore_lips * s, const float * rows, int n_frames, float * out_enc) {
    if (!s || n_frames < 0 || n_frames > ORE_LIPS_MAX_FRAMES || (n_frames > 0 && !rows)) return ORE_ERR_INVALID;
    reset_stream(s);
    s->oom     = 0;
    s->T       = 0;
    s->n_nodes = 0;
    memset(&s->timings, 0, sizeof(s->timings));
    if (n_frames == 0) return ORE_OK;
    const size_t n    = (size_t) n_frames * (size_t) s->m->d_model;
    const double t0   = ore_now_ms();
    float *      room = need_buf(s, &s->buf[LB_JOINED], n);
    if (!room) return ORE_ERR_MEMORY;
    memmove(room, rows, n * sizeof(float));
    if (!run_conformer_and_cross_kv(s, n_frames, out_enc)) {
        s->T       = 0;
        s->n_nodes = 0;
        return s->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
    }
    s->timings.encoder_ms = ore_now_ms() - t0;
    return ORE_OK;
}

ore_status ore_lips_set_ear(ore_lips * s, const float * rows, int n_rows, int dim) {
    if (!s || n_rows < 0) return ORE_ERR_INVALID;
    if (!rows || n_rows == 0) {
        s->ear_rows = 0;
        return ORE_OK;
    }
    if (s->m->ear_dim == 0 || dim != s->m->ear_dim || n_rows > ORE_LIPS_MAX_FRAMES) return ORE_ERR_INVALID;
    const size_t n   = (size_t) n_rows * (size_t) dim;
    float *      own = ore_buf_need(&s->buf[LB_EAR], n);
    s->ear_rows      = own ? n_rows : 0;
    if (!own) return ORE_ERR_MEMORY;
    memcpy(own, rows, n * sizeof(float));
    return ORE_OK;
}

ore_status ore_lips_encode_shut(ore_lips * s, int n_frames, float * out_enc) {
    if (!s || n_frames < 0 || n_frames > ORE_LIPS_MAX_FRAMES) return ORE_ERR_INVALID;
    reset_stream(s);
    s->oom     = 0;
    s->T       = 0;
    s->n_nodes = 0;
    memset(&s->timings, 0, sizeof(s->timings));
    if (n_frames == 0) return ORE_OK;
    const double t0     = ore_now_ms();
    const size_t D      = (size_t) s->m->d_model;
    float *      j_in   = need_buf(s, &s->buf[LB_JOIN_IN], 3u * D);
    float *      j_norm = need_buf(s, &s->buf[LB_JOIN_NORM], 3u * D);
    float *      joined = need_buf(s, &s->buf[LB_JOINED], (size_t) n_frames * D);
    if (s->oom) return ORE_ERR_MEMORY;
    memset(j_in, 0, 3u * D * sizeof(float));
    s->k->layer_norm(j_in, j_norm, 3 * s->m->d_model, s->m->lng, s->m->lnb, 1e-5f);
    multiply(s, &s->m->join, j_norm, 1, joined);
    if (s->oom) return ORE_ERR_MEMORY;
    for (int t = 1; t < n_frames; ++t) memcpy(joined + (size_t) t * D, joined, D * sizeof(float));
    if (!run_conformer_and_cross_kv(s, n_frames, out_enc)) {
        s->T       = 0;
        s->n_nodes = 0;
        return s->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
    }
    s->timings.encoder_ms = ore_now_ms() - t0;
    return ORE_OK;
}

const float * ore_lips_rows(const ore_lips * s) { return s && s->T > 0 ? s->buf[LB_JOINED].p : NULL; }

int ore_lips_frames(const ore_lips * s) { return s ? s->T : 0; }
int ore_lips_next_node(const ore_lips * s) { return s && s->T > 0 ? s->n_nodes : 0; }
const float * ore_lips_enc(const ore_lips * s) { return (s && s->T > 0) ? s->buf[LB_ENC].p : NULL; }

// ---- Transformer decoder ---------------------------------------------------

static void dec_heads(const ore_lips * s, const float * q, const float * const * k, const float * const * v, int n,
                      float * sc_buf, float * o) {
    const ore_lips_model * m  = s->m;
    const int              D  = m->d_model, H = m->dec_heads, hd = m->dec_hd;
    const float            sc = 1.0f / sqrtf((float) hd);
    memset(o, 0, (size_t) D * sizeof(float));
    for (int h = 0; h < H; ++h) {
        const float * qh = q + (size_t) h * (size_t) hd;
        float *       oh = o + (size_t) h * (size_t) hd;
        for (int u = 0; u < n; ++u) sc_buf[u] = dot_vec(qh, k[u] + (size_t) h * (size_t) hd, hd) * sc;
        s->k->softmax(sc_buf, n);
        for (int u = 0; u < n; ++u) {
            const float   w  = sc_buf[u];
            const float * vh = v[u] + (size_t) h * (size_t) hd;
            for (int i = 0; i < hd; ++i) oh[i] = ore_fmaf(w, vh[i], oh[i]);
        }
    }
}

// One step of the decoder for several sentences at once.
typedef struct {
    ore_lips *    s;
    int           first;  // node of row 0
    int           most;   // stride of the lists below
    int           layer;
    const float * q;      // [rows][D]
    float *       o;      // [rows][D]
    float *       logp;   // [rows][vocab]
} dec_job;

// What a sentence has said so far, looked at by its newest token.
static void job_dec_self(void * ctx, int a, int b, int th) {
    dec_job *      j      = (dec_job *) ctx;
    ore_lips *     s      = j->s;
    const size_t   D      = (size_t) s->m->d_model;
    const size_t   stride = (size_t) s->m->dec_layers * 2u * D;
    const float ** k      = s->dec_k + (size_t) th * (size_t) j->most;
    const float ** v      = s->dec_v + (size_t) th * (size_t) j->most;
    for (int r = a; r < b; ++r) {
        const int len = s->len[j->first + r];
        for (int u = len, node = j->first + r; u >= 0; --u, node = s->up[node]) {
            k[u] = s->nodes + (size_t) node * stride + (size_t) j->layer * 2u * D;
            v[u] = k[u] + D;
        }
        dec_heads(s, j->q + (size_t) r * D, k, v, len + 1, s->ts[th].scores.p, j->o + (size_t) r * D);
    }
}

// The film, looked at by every sentence's newest token.
static void job_dec_cross(void * ctx, int a, int b, int th) {
    dec_job *      j = (dec_job *) ctx;
    ore_lips *     s = j->s;
    const size_t   D = (size_t) s->m->d_model;
    const float ** k = s->dec_k + (size_t) th * (size_t) j->most;
    const float ** v = s->dec_v + (size_t) th * (size_t) j->most;
    for (int u = 0; u < s->T; ++u) {
        k[u] = s->ck[j->layer] + (size_t) u * D;
        v[u] = s->cv[j->layer] + (size_t) u * D;
    }
    for (int r = a; r < b; ++r) {
        dec_heads(s, j->q + (size_t) r * D, k, v, s->T, s->ts[th].scores.p, j->o + (size_t) r * D);
    }
}

static void job_dec_logp(void * ctx, int a, int b, int th) {
    dec_job *              j = (dec_job *) ctx;
    const ore_lips_model * m = j->s->m;
    (void) th;
    for (int r = a; r < b; ++r) {
        float * logp = j->logp + (size_t) r * (size_t) m->vocab;
        j->s->k->gemv_f32(m->emb, m->vocab, m->d_model, j->q + (size_t) r * (size_t) m->d_model, logp);
        float top = logp[0];
        for (int i = 1; i < m->vocab; ++i) {
            if (logp[i] > top) top = logp[i];
        }
        float sum = 0.0f;
        for (int i = 0; i < m->vocab; ++i) sum += ore_expf(logp[i] - top);
        const float lse = logf(sum) + top;
        for (int i = 0; i < m->vocab; ++i) logp[i] -= lse;
    }
}

// Room for `count` more nodes in the tree. 0 without memory.
static int need_nodes(ore_lips * s, int count, size_t stride) {
    if (count <= s->cap_nodes - s->n_nodes) return 1;
    int new_cap = s->cap_nodes ? s->cap_nodes : 256;
    while (new_cap - s->n_nodes < count) new_cap *= 2;
    float * nn = (float *) realloc(s->nodes, (size_t) new_cap * stride * sizeof(float));
    if (!nn) return 0;
    s->nodes = nn;
    int * nu = (int *) realloc(s->up, (size_t) new_cap * sizeof(int));
    if (!nu) return 0;
    s->up = nu;
    int * nl = (int *) realloc(s->len, (size_t) new_cap * sizeof(int));
    if (!nl) return 0;
    s->len       = nl;
    s->cap_nodes = new_cap;
    return 1;
}

// Room for one list of `most` keys and values for every thread. 0 without memory.
static int need_lists(ore_lips * s, int most) {
    const int want = most * s->threads;
    if (want <= s->dec_ptrs_cap) return 1;
    const float ** nk = (const float **) realloc(s->dec_k, (size_t) want * sizeof(float *));
    if (!nk) return 0;
    s->dec_k = nk;
    const float ** nv = (const float **) realloc(s->dec_v, (size_t) want * sizeof(float *));
    if (!nv) return 0;
    s->dec_v        = nv;
    s->dec_ptrs_cap = want;
    return 1;
}

static void add_rows(float * x, const float * b, size_t n) {
    for (size_t i = 0; i < n; ++i) x[i] += b[i];
}

static void norm_rows(const ore_lips * s, const float * x, float * y, int rows, const float * g, const float * b) {
    const int D = s->m->d_model;
    for (int r = 0; r < rows; ++r) s->k->layer_norm(x + (size_t) r * (size_t) D, y + (size_t) r * (size_t) D, D, g, b, 1e-5f);
}

ore_status ore_lips_next_many(ore_lips * s, int count, const int * parents, const int * tokens, float * logp,
                              int * out_nodes) {
    if (!s || !logp || !parents || !tokens || s->T <= 0 || count <= 0 || count > ORE_LIPS_MAX_NEXT) return ORE_ERR_INVALID;
    for (int r = 0; r < count; ++r) {
        if (parents[r] < -1 || parents[r] >= s->n_nodes + r || tokens[r] < 0 || tokens[r] >= s->m->vocab) {
            return ORE_ERR_INVALID;
        }
    }
    if (ore_lips_stopped(s)) return ORE_ERR_ABORTED;
    const double           t0    = ore_now_ms();
    const ore_lips_model * m     = s->m;
    const int              D     = m->d_model;
    const int              FF    = m->dec_ff;
    const size_t           rd    = (size_t) count * (size_t) D;
    const size_t           rf    = (size_t) count * (size_t) FF;
    const size_t           pair  = 2u * (size_t) D;
    const size_t           stride = (size_t) m->dec_layers * pair;
    const int              first = s->n_nodes;

    s->oom = 0;
    if (!need_nodes(s, count, stride)) return ORE_ERR_MEMORY;
    int most = s->T;
    for (int r = 0; r < count; ++r) {
        s->up[first + r]  = parents[r];
        s->len[first + r] = parents[r] < 0 ? 0 : s->len[parents[r]] + 1;
        most              = ORE_MAX(most, s->len[first + r] + 1);
    }
    if (!need_lists(s, most)) return ORE_ERR_MEMORY;

    float * x  = need_buf(s, &s->buf[LB_DEC_X], rd);
    float * a  = need_buf(s, &s->buf[LB_DEC_A], rd);
    float * b  = need_buf(s, &s->buf[LB_DEC_B], rd);
    float * kv = need_buf(s, &s->buf[LB_DEC_KV], rd);
    float * f  = need_buf(s, &s->buf[LB_DEC_F], rf);
    for (int t = 0; t < s->threads; ++t) need_buf(s, &s->ts[t].scores, (size_t) most);
    if (s->oom) return ORE_ERR_MEMORY;

    // Sinusoidal positional encoding at pos = len + 2.
    const int    half = D / 2;
    const double step = log(10000.0) / (double) (half - 1);
    for (int i = 0; i < half; ++i) {
        const float rate = (float) exp(-step * (double) i);
        for (int r = 0; r < count; ++r) {
            const float * e   = m->emb + (size_t) tokens[r] * (size_t) D;
            float *       to  = x + (size_t) r * (size_t) D;
            const float   ang = (float) (s->len[first + r] + 2) * rate;
            to[i]             = e[i] + sinf(ang);
            to[half + i]      = e[half + i] + cosf(ang);
        }
    }

    for (int i = 0; i < m->dec_layers; ++i) {
        if (ore_lips_stopped(s)) return ORE_ERR_ABORTED;
        const lips_dec_layer * d    = &m->dec[i];
        float *                mine = s->nodes + (size_t) first * stride + (size_t) i * pair;
        dec_job                j    = { s, first, most, i, b, a, NULL };

        // All keys and values of this layer first: a sentence may stand on another of the same call.
        norm_rows(s, x, a, count, d->self.g, d->self.b);
        multiply(s, &d->self.k, a, count, kv);
        if (s->oom) return ORE_ERR_MEMORY;
        for (int r = 0; r < count; ++r) memcpy(mine + (size_t) r * stride, kv + (size_t) r * (size_t) D, (size_t) D * sizeof(float));
        multiply(s, &d->self.v, a, count, kv);
        if (s->oom) return ORE_ERR_MEMORY;
        for (int r = 0; r < count; ++r) memcpy(mine + (size_t) r * stride + D, kv + (size_t) r * (size_t) D, (size_t) D * sizeof(float));
        multiply(s, &d->self.q, a, count, b);
        if (s->oom) return ORE_ERR_MEMORY;
        ore_parallel_for(s->pool, count, 1, job_dec_self, &j);
        multiply(s, &d->self.o, a, count, b);
        if (s->oom) return ORE_ERR_MEMORY;
        add_rows(x, b, rd);

        norm_rows(s, x, a, count, d->cross.g, d->cross.b);
        multiply(s, &d->cross.q, a, count, b);
        if (s->oom) return ORE_ERR_MEMORY;
        ore_parallel_for(s->pool, count, 1, job_dec_cross, &j);
        multiply(s, &d->cross.o, a, count, b);
        if (s->oom) return ORE_ERR_MEMORY;
        add_rows(x, b, rd);

        norm_rows(s, x, a, count, d->g, d->b);
        multiply(s, &d->fc1, a, count, f);
        if (s->oom) return ORE_ERR_MEMORY;
        for (size_t q = 0; q < rf; ++q) {
            if (f[q] < 0.0f) f[q] = 0.0f;
        }
        multiply(s, &d->fc2, f, count, b);
        if (s->oom) return ORE_ERR_MEMORY;
        add_rows(x, b, rd);
    }

    norm_rows(s, x, a, count, m->dg, m->db);
    dec_job last = { s, first, most, 0, a, NULL, logp };
    ore_parallel_for(s->pool, count, 1, job_dec_logp, &last);

    s->n_nodes = first + count;
    if (out_nodes) {
        for (int r = 0; r < count; ++r) out_nodes[r] = first + r;
    }
    s->timings.decoder_ms += ore_now_ms() - t0;
    return ORE_OK;
}

ore_status ore_lips_next(ore_lips * s, int parent, int token, float * logp, int * out_node) {
    return ore_lips_next_many(s, 1, &parent, &token, logp, out_node);
}

// ---- two looks at one take -------------------------------------------------

enum { LIPS_BEGIN = 0, LIPS_NOTHING = 1, LIPS_END = 2, LIPS_UNKNOWN = 3, LIPS_MAX_BEAM = 16 };

static int looks_fit(const ore_lips * open, const ore_lips * shut, float weight) {
    if (!open || open->T <= 0 || open->m->vocab <= LIPS_UNKNOWN) return 0;
    if (!shut) return 1;
    return shut != open && shut->T > 0 && shut->m->vocab == open->m->vocab && weight >= 0.0f && weight <= 1.0f;
}

// Joins the log chances of both looks in `a`, `n` numbers.
static void join_looks(float * ORE_RESTRICT a, const float * ORE_RESTRICT b, float weight, int n) {
    float top = -INFINITY;
    for (int i = 0; i < n; ++i) {
        a[i] = weight * a[i] + (1.0f - weight) * b[i];
        top  = ORE_MAX(top, a[i]);
    }
    double sum = 0.0;
    for (int i = 0; i < n; ++i) sum += exp((double) (a[i] - top));
    const float less = top + (float) log(sum);
    for (int i = 0; i < n; ++i) a[i] -= less;
}

typedef struct {
    float sum;
    int   row, token;
} lips_pick;

ore_status ore_lips_two_write(ore_lips * open, ore_lips * shut, float weight, int beam, int * tokens, int * out_n,
                              float * out_sure) {
    if (out_n) *out_n = 0;
    if (out_sure) *out_sure = -INFINITY;
    if (!looks_fit(open, shut, weight) || beam < 1 || beam > LIPS_MAX_BEAM || !tokens || !out_n) return ORE_ERR_INVALID;
    const int    V    = open->m->vocab;
    const int    most = ORE_MIN(ORE_LIPS_MAX_WRITTEN, open->T / 3 + 8);
    const size_t all  = (size_t) beam * (size_t) V;
    float *      lp   = (float *) ore_alloc(2u * all * sizeof(float));
    int *        said = (int *) calloc(2u * (size_t) beam * (size_t) most, sizeof(int)); // sentences now, and the next ones
    if (!lp || !said) {
        ore_free(lp);
        free(said);
        return ORE_ERR_MEMORY;
    }
    float * lp2  = lp + all;
    int *   now  = said, * next = said + (size_t) beam * (size_t) most;
    int     parents[2][LIPS_MAX_BEAM], nodes[2][LIPS_MAX_BEAM], last[LIPS_MAX_BEAM];
    float   sums[LIPS_MAX_BEAM];
    int     rows = 1, ended = 0;
    float   best = -INFINITY;
    parents[0][0] = parents[1][0] = -1;
    last[0]       = LIPS_END; // the reader begins with the end piece
    sums[0]       = 0.0f;
    ore_status status = ORE_OK;
    for (int n = 1; n <= most && rows > 0; ++n) {
        status = ore_lips_next_many(open, rows, parents[0], last, lp, nodes[0]);
        if (status == ORE_OK && shut) status = ore_lips_next_many(shut, rows, parents[1], last, lp2, nodes[1]);
        if (status != ORE_OK) break;

        lips_pick picks[2 * LIPS_MAX_BEAM];
        int       held = 0;
        for (int r = 0; r < rows; ++r) {
            float * p = lp + (size_t) r * (size_t) V;
            if (shut) join_looks(p, lp2 + (size_t) r * (size_t) V, weight, V);
            for (int t = 0; t < V; ++t) {
                const int   never = t == LIPS_BEGIN || t == LIPS_NOTHING || t == LIPS_UNKNOWN;
                const float sum   = sums[r] + (never ? -99.0f : p[t]);
                if (!(sum > -INFINITY) || (held == 2 * beam && !(sum > picks[held - 1].sum))) continue;
                int at = held < 2 * beam ? held++ : held - 1;
                for (; at > 0 && picks[at - 1].sum < sum; --at) picks[at] = picks[at - 1];
                picks[at] = (lips_pick) { sum, r, t };
            }
        }
        int   kept = 0;
        float next_sums[LIPS_MAX_BEAM];
        for (int i = 0; i < held && kept < beam; ++i) {
            const lips_pick p    = picks[i];
            const int *     text = now + (size_t) p.row * (size_t) most;
            if (p.token == LIPS_END) {
                ++ended;
                if (p.sum / (float) n > best) {
                    best   = p.sum / (float) n;
                    *out_n = n - 1;
                    memcpy(tokens, text, (size_t) (n - 1) * sizeof(int));
                    if (out_sure) *out_sure = p.sum;
                }
                continue;
            }
            int * to = next + (size_t) kept * (size_t) most;
            memcpy(to, text, (size_t) (n - 1) * sizeof(int));
            to[n - 1]        = p.token;
            last[kept]       = p.token;
            next_sums[kept]  = p.sum;
            parents[0][kept] = nodes[0][p.row];
            parents[1][kept] = shut ? nodes[1][p.row] : -1;
            ++kept;
        }
        if (ended >= beam) break;
        memcpy(sums, next_sums, (size_t) kept * sizeof(float));
        rows       = kept;
        int * swap = now;
        now        = next;
        next       = swap;
    }
    ore_free(lp);
    free(said);
    if (status != ORE_OK) {
        *out_n = 0;
        if (out_sure) *out_sure = -INFINITY;
    }
    return status;
}

ore_status ore_lips_two_sure(ore_lips * open, ore_lips * shut, float weight, const int * tokens, int n, float * out_sure) {
    if (out_sure) *out_sure = -INFINITY;
    if (!looks_fit(open, shut, weight) || !out_sure || n < 0 || n >= ORE_LIPS_MAX_NEXT || (n > 0 && !tokens)) {
        return ORE_ERR_INVALID;
    }
    const int    V     = open->m->vocab;
    const size_t all   = (size_t) (n + 1) * (size_t) V;
    float *      lp    = (float *) ore_alloc((shut ? 2u : 1u) * all * sizeof(float));
    if (!lp) return ORE_ERR_MEMORY;
    int parents[2][ORE_LIPS_MAX_NEXT], told[ORE_LIPS_MAX_NEXT];
    for (int i = 0; i <= n; ++i) {
        parents[0][i] = i == 0 ? -1 : ore_lips_next_node(open) + i - 1;
        parents[1][i] = i == 0 || !shut ? -1 : ore_lips_next_node(shut) + i - 1;
        told[i]       = i == 0 ? LIPS_END : tokens[i - 1];
    }
    ore_status status = ore_lips_next_many(open, n + 1, parents[0], told, lp, NULL);
    if (status == ORE_OK && shut) status = ore_lips_next_many(shut, n + 1, parents[1], told, lp + all, NULL);
    double sum = 0.0;
    for (int i = 0; status == ORE_OK && i <= n; ++i) {
        float * p = lp + (size_t) i * (size_t) V;
        if (shut) join_looks(p, p + all, weight, V);
        sum += (double) p[i < n ? tokens[i] : LIPS_END];
    }
    ore_free(lp);
    if (status == ORE_OK) *out_sure = (float) sum;
    return status;
}

// ---- session lifecycle -----------------------------------------------------

ore_lips * ore_lips_open_kernels(const ore_lips_model * m, int threads, const char * kernels) {
    if (!m) return NULL;
    const ore_kernels * k = kernels ? ore_kernels_named(kernels) : ore_voice_kernels();
    if (!k) return NULL;
    ore_lips * s = (ore_lips *) calloc(1, sizeof(*s));
    if (!s) return NULL;
    s->m    = m;
    s->base = m;
    s->k    = k;
    s->pool = ore_pool_new(ORE_MIN(threads, ORE_MAX_THREADS));
    if (!s->pool) {
        free(s);
        return NULL;
    }
    s->threads = ore_pool_threads(s->pool);
    ore_atomic_store_i32(&s->gpu_enabled, 1);
    return s;
}

ore_lips * ore_lips_open(const ore_lips_model * m, int threads) {
    ore_lips * s = ore_lips_open_kernels(m, threads, NULL);
#if ORE_LIPS_METAL
    if (s) s->metal = ore_lips_metal_open(m);
#endif
    return s;
}

void ore_lips_trim(ore_lips * s) {
    if (!s) return;
    reset_stream(s);
    for (int i = 0; i < LB_COUNT; ++i) {
        ore_free(s->buf[i].p);
        memset(&s->buf[i], 0, sizeof(s->buf[i]));
    }
    for (int t = 0; t < ORE_MAX_THREADS; ++t) {
        ore_free(s->ts[t].f.p);
        ore_free(s->ts[t].scores.p);
        memset(&s->ts[t], 0, sizeof(s->ts[t]));
    }
    ore_qact_free(&s->q80);
    ore_qact_free(&s->q8k);
    for (int i = 0; i < LIPS_MAX_DEC_LAYERS; ++i) {
        ore_free(s->ck[i]);
        ore_free(s->cv[i]);
        s->ck[i] = NULL;
        s->cv[i] = NULL;
    }
    s->ckv_cap  = 0;
    s->ear_rows = 0;
    free(s->stage_lip);   s->stage_lip  = NULL;
    free(s->stage_face);  s->stage_face = NULL;
    s->stage_cap = 0;
    free(s->nodes);       s->nodes      = NULL;
    free(s->up);          s->up         = NULL;
    free(s->len);         s->len        = NULL;
    s->n_nodes = s->cap_nodes = 0;
    free(s->dec_k);       s->dec_k      = NULL;
    free(s->dec_v);       s->dec_v      = NULL;
    s->dec_ptrs_cap = 0;
    s->T = 0;
#if ORE_LIPS_METAL
    ore_lips_metal_trim(s->metal);
#endif
}

void ore_lips_close(ore_lips * s) {
    if (!s) return;
    ore_lips_trim(s);
#if ORE_LIPS_METAL
    ore_lips_metal_close(s->metal);
#endif
    ore_pool_free(s->pool);
    free(s);
}

void ore_lips_set_abort(ore_lips * s, int (*callback)(void * user), void * user) {
    if (!s) return;
    s->abort_fn   = callback;
    s->abort_user = user;
}

void ore_lips_set_gpu_enabled(ore_lips * s, int enabled) {
    if (s) ore_atomic_store_i32(&s->gpu_enabled, enabled != 0);
}

int ore_lips_uses_gpu(const ore_lips * s) { return s && s->metal && ore_atomic_load_i32(&s->gpu_enabled) != 0; }

void ore_lips_last_timings(const ore_lips * s, ore_lips_timings * out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    if (s) *out = s->timings;
}
