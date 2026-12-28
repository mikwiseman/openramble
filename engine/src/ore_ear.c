// ore_ear.c - the second network: its file, its front end, its encoder on the
// processor, and its words. See include/ore_ear.h.
//
// Every product runs on the kernels the recognizer uses. Nothing here is
// reached unless a program opens an ore_ear_model.
#include "ore_ear_internal.h"

#include <stdio.h>
#include <stdlib.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

enum {
    EAR_CHUNK       = 8,               // frames of the front end worked out together
    EAR_LANG        = 128,             // width of the language's vector
    EAR_MAX_SAMPLES = 16000 * 60,      // every frame looks at every other, so room grows with the square
};

// ---- the file -------------------------------------------------------------------

typedef struct {
    const ore_gguf * g;
    int              bad;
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

static const float * read_part(reader * r, const char * where, int number, const char * part, uint64_t n_in,
                               uint64_t n_out) {
    char name[64];
    snprintf(name, sizeof(name), "%s%d.%s", where, number, part);
    return read_floats(r, name, n_in, n_out);
}

// The same with a size the file decides; *n_out gets it.
static const float * read_sized(reader * r, const char * name, uint64_t n_in, int most, int * n_out) {
    const ore_tensor t = read_tensor(r, name, n_in, 0);
    if (t.type != ORE_T_F32 || t.dims[1] % 16 != 0 || t.dims[1] > (uint64_t) most) r->bad = 1;
    *n_out = r->bad ? 0 : (int) t.dims[1];
    return (const float *) t.data;
}

// A number of the file's description, or what it is when the file is silent.
static int read_number(reader * r, const char * key, int usual, int most) {
    uint32_t v = (uint32_t) usual;
    if (ore_gguf_u32(r->g, key, &v) && (v < 1 || v > (uint32_t) most)) r->bad = 1;
    return (int) v;
}

// A weight matrix the products accept.
static ore_tensor read_matrix(reader * r, const char * name, uint64_t n_in, uint64_t n_out) {
    const ore_tensor t = read_tensor(r, name, n_in, n_out);
    if (r->bad) return t;
    if (t.dims[0] > ORE_Q4K_MAX_COLS || t.dims[1] > ORE_Q4K_MAX_COLS || t.dims[1] % 32 != 0) r->bad = 1;
    if (t.type == ORE_T_Q4_K && t.dims[0] % ORE_Q4K_BLOCK) r->bad = 1;
    if (t.type == ORE_T_Q8_0 && t.dims[0] % ORE_Q80_BLOCK) r->bad = 1;
    if (t.dims[0] % 32 != 0) r->bad = 1;
    return t;
}

static ear_lin read_lin(reader * r, const char * name, uint64_t n_in, uint64_t n_out) {
    char    part[64];
    ear_lin l;
    snprintf(part, sizeof(part), "%s.w", name);
    l.w = read_matrix(r, part, n_in, n_out);
    snprintf(part, sizeof(part), "%s.b", name);
    l.b = read_floats(r, part, r->bad ? 0 : l.w.dims[1], 1);
    return l;
}

static ear_lin read_layer_lin(reader * r, int layer, const char * part, uint64_t n_in, uint64_t n_out) {
    char name[32];
    snprintf(name, sizeof(name), "l%d.%s", layer, part);
    return read_lin(r, name, n_in, n_out);
}

// out = bias + w lang, in double precision and once, when the file is opened:
// the language is the same for every clip.
static float * fold_language(const float * w, const float * bias, const float * lang, int n) {
    float * out = (float *) ore_alloc((size_t) n * sizeof(float));
    if (!out) return NULL;
    for (int r = 0; r < n; ++r) {
        double a = bias[r];
        for (int i = 0; i < EAR_LANG; ++i) a += (double) w[(size_t) r * EAR_LANG + i] * lang[i];
        out[r] = (float) a;
    }
    return out;
}

static int read_layer(reader * r, ear_layer * l, int number, int width, int head, const float * lang, int * oom) {
    const uint64_t d = (uint64_t) width;
    l->width         = width;
    l->ff1_up        = read_layer_lin(r, number, "ff1a", d, 0);
    l->ff1_down      = read_layer_lin(r, number, "ff1b", r->bad ? 0 : l->ff1_up.w.dims[1], d);
    l->ff2_up        = read_layer_lin(r, number, "ff2a", d, 0);
    l->ff2_down      = read_layer_lin(r, number, "ff2b", r->bad ? 0 : l->ff2_up.w.dims[1], d);
    l->query_key     = read_layer_lin(r, number, "qk", d, 0);
    if (r->bad || l->query_key.w.dims[1] % (uint64_t) (2 * head) != 0) return 0;
    const uint64_t a = l->query_key.w.dims[1] / 2;
    l->att           = (int) a;
    l->heads         = l->att / head;
    l->value_gate    = read_layer_lin(r, number, "vg", d, 3 * a);
    l->att_out       = read_layer_lin(r, number, "ao", a, d);
    l->conv_in       = read_layer_lin(r, number, "ca", d, 2 * d);
    l->conv_out      = read_layer_lin(r, number, "cb", d, d);
    l->att_norm      = read_part(r, "l", number, "an", d, 1);
    l->end_norm      = read_part(r, "l", number, "no", d, 1);
    l->mean_w        = read_part(r, "l", number, "wm", d, 1);
    l->dw_b          = read_part(r, "l", number, "dw.b", d, 1);
    char       name[32];
    snprintf(name, sizeof(name), "l%d.dw.w", number);
    const ore_tensor taps = read_tensor(r, name, d, 0);
    if (r->bad || taps.type != ORE_T_F32 || taps.dims[1] > EAR_MAX_TAPS || taps.dims[1] % 2 == 0) return 0;
    l->dw   = (const float *) taps.data;
    l->taps = (int) taps.dims[1];

    ore_tensor film;
    snprintf(name, sizeof(name), "film.%d.w", number);
    if (!ore_gguf_tensor(r->g, name, &film)) return 1;
    const float * w = read_floats(r, name, EAR_LANG, 2 * d);
    snprintf(name, sizeof(name), "film.%d.b", number);
    const float * b = read_floats(r, name, 2 * d, 1);
    if (r->bad) return 0;
    l->lang = fold_language(w, b, lang, 2 * width);
    if (!l->lang) {
        *oom = 1;
        return 0;
    }
    for (int i = 0; i < width; ++i) l->lang[i] += 1.0f;
    return 1;
}

static int read_stacks(reader * r, ore_ear_model * m, const float * lang, int * oom) {
    for (int s = 0; s < EAR_MAX_STACKS + 1; ++s) {
        char       name[32];
        ore_tensor t;
        snprintf(name, sizeof(name), "s%d.proj", s);
        if (!ore_gguf_tensor(r->g, name, &t)) {
            // The last stack was the one before. A layer that is left belongs to a stack the file has lost.
            snprintf(name, sizeof(name), "l%d.ff1a.w", m->n_layers);
            return s > 0 && !ore_gguf_tensor(r->g, name, &t);
        }
        if (s == EAR_MAX_STACKS) return 0;
        ear_stack * st = &m->stacks[s];
        st->in         = read_matrix(r, name, 0, 0);
        if (r->bad) return 0;
        const uint64_t w = (uint64_t) m->width, d = st->in.dims[1];
        st->pair = st->in.dims[0] == 2 * w ? 2 : 1;
        if (st->in.dims[0] != w * (uint64_t) st->pair || d > EAR_MAX_WIDTH) return 0;
        snprintf(name, sizeof(name), "s%d.back", s);
        st->back = read_matrix(r, name, d, w * (uint64_t) st->pair);
        snprintf(name, sizeof(name), "s%d.rs", s);
        const ore_tensor scales = read_tensor(r, name, 0, 1);
        const float *    in     = read_part(r, "s", s, "in", 1, 1);
        if (r->bad || scales.type != ORE_T_F32 || scales.dims[0] < 2 ||
            scales.dims[0] - 1 > (uint64_t) (EAR_MAX_LAYERS - m->n_layers)) {
            return 0;
        }
        st->width     = (int) d;
        st->sum_scale = (const float *) scales.data;
        st->in_scale  = in[0];
        st->first     = m->n_layers;
        st->n_layers  = (int) scales.dims[0] - 1;
        m->n_stacks   = s + 1;
        for (int i = 0; i < st->n_layers; ++i) {
            if (!read_layer(r, &m->layers[m->n_layers], m->n_layers, st->width, m->head, lang, oom)) return 0;
            ++m->n_layers;
        }
    }
    return 0;
}

static int read_words(reader * r, ore_ear_model * m, int * oom) {
    uint64_t n = 0;
    if (!ore_gguf_str_array(r->g, "e2e.pieces", &n) || n < 1 || n > 1u << 20) return 0;
    const uint64_t   v     = n + 1;  // and the blank
    const ore_tensor embed = read_tensor(r, "e2e.embed", 0, v);
    if (r->bad || embed.type != ORE_T_F32 || embed.dims[0] % 32 != 0 || embed.dims[0] > EAR_MAX_WIDTH) return 0;
    const uint64_t h = embed.dims[0];
    m->hidden        = (int) h;
    m->n_pieces      = (int) n;
    m->per_frame     = read_number(r, "e2e.per_frame", 3, 64);
    m->embed         = (const float *) embed.data;
    m->lstm_x        = read_floats(r, "e2e.wx", h, 4 * h);
    m->lstm_h        = read_floats(r, "e2e.wh", h, 4 * h);
    m->lstm_b        = read_floats(r, "e2e.wb", 4 * h, 1);
    m->pred_w        = read_floats(r, "e2e.pred.w", h, h);
    m->pred_b        = read_floats(r, "e2e.pred.b", h, 1);
    m->out_w         = read_floats(r, "e2e.out.w", h, v);
    m->out_b         = read_floats(r, "e2e.out.b", v, 1);
    m->enc           = read_lin(r, "e2e.enc", (uint64_t) m->width, h);
    if (r->bad) return 0;
    m->piece      = (const char **) calloc((size_t) n, sizeof(char *));
    m->piece_len  = (uint32_t *) calloc((size_t) n, sizeof(uint32_t));
    m->piece_kind = (uint32_t *) calloc((size_t) n, sizeof(uint32_t));
    if (!m->piece || !m->piece_len || !m->piece_kind) {
        *oom = 1;
        return 0;
    }
    if (ore_gguf_u32_array(r->g, "e2e.types", m->piece_kind, (int) n) != (int) n) return 0;
    for (uint64_t i = 0; i < n; ++i) {
        size_t len;
        if (!ore_gguf_str_array_item(r->g, "e2e.pieces", i, &m->piece[i], &len) || len > 1024) return 0;
        m->piece_len[i] = (uint32_t) len;
    }
    return 1;
}

static int read_front(reader * r, ore_ear_model * m, int * oom) {
    const float * window = read_floats(r, "mel.window", EAR_FFT, 1);
    m->bank              = read_floats(r, "mel.fb", EAR_BINS, EAR_MELS);
    m->c1_w              = read_sized(r, "fe.c1.w", 9, EAR_MAX_FRONT, &m->c1);
    m->c2_w              = read_sized(r, "fe.c2.w", 9 * (uint64_t) m->c1, EAR_MAX_FRONT, &m->c2);
    m->c3_w              = read_sized(r, "fe.c3.w", 9 * (uint64_t) m->c2, EAR_MAX_FRONT, &m->c3);
    m->up_w              = read_sized(r, "fe.cp1.w", (uint64_t) m->c3, EAR_MAX_FRONT, &m->up);
    if (r->bad) return 0;
    const uint64_t c3 = (uint64_t) m->c3, up = (uint64_t) m->up;
    m->c1_b           = read_floats(r, "fe.c1.b", (uint64_t) m->c1, 1);
    m->c2_b           = read_floats(r, "fe.c2.b", (uint64_t) m->c2, 1);
    m->c3_b           = read_floats(r, "fe.c3.b", c3, 1);
    m->dw_w           = read_floats(r, "fe.cd.w", c3, 9);
    m->dw_b           = read_floats(r, "fe.cd.b", c3, 1);
    m->up_b           = read_floats(r, "fe.cp1.b", up, 1);
    m->down_w         = read_floats(r, "fe.cp2.w", up, c3);
    m->down_b         = read_floats(r, "fe.cp2.b", c3, 1);
    m->front_out      = read_lin(r, "fe.out", c3 * EAR_F3, 0);
    if (r->bad || m->front_out.w.dims[1] > EAR_MAX_WIDTH) return 0;
    m->width = (int) m->front_out.w.dims[1];
    m->dft   = (float *) ore_alloc(sizeof(float) * 2 * EAR_BINS * EAR_FFT);
    if (!m->dft) {
        *oom = 1;
        return 0;
    }
    for (int f = 0; f < EAR_BINS; ++f) {
        for (int i = 0; i < EAR_FFT; ++i) {
            const double a                          = 2.0 * M_PI * ((f * i) % EAR_FFT) / EAR_FFT;
            m->dft[f * EAR_FFT + i]                 = (float) (cos(a) * window[i]);
            m->dft[(EAR_BINS + f) * EAR_FFT + i]    = (float) (-sin(a) * window[i]);
        }
    }
    return 1;
}

static int read_model(reader * r, ore_ear_model * m, int * oom) {
    const char * arch;
    size_t       n;
    if (!ore_gguf_str(r->g, "general.architecture", &arch, &n) || n != 14 || memcmp(arch, "zapformer-rnnt", 14)) {
        return 0;
    }
    if (!read_front(r, m, oom)) return 0;
    m->head = read_number(r, "attention.head", 64, EAR_MAX_HEAD);
    if (r->bad || m->head % 4 != 0) return 0;
    // The first language is "any": the network finds out by itself.
    const float * lang = read_floats(r, "lang.emb", EAR_LANG, 0);
    if (r->bad || !read_stacks(r, m, lang, oom)) return 0;
    const float * norm = read_floats(r, "out.norm", 2, 1);
    m->lang_a          = read_lin(r, "fuse.a", (uint64_t) m->width, 0);
    if (r->bad) return 0;
    const uint64_t up   = m->lang_a.w.dims[1];
    const float *  fold = read_floats(r, "fuse.a.lang", EAR_LANG, up);
    m->lang_b           = read_lin(r, "fuse.b", up, (uint64_t) m->width);
    if (r->bad) return 0;
    m->out_scale = norm[0];
    m->out_eps   = norm[1];
    m->lang_a_b  = fold_language(fold, m->lang_a.b, lang, (int) up);
    if (!m->lang_a_b) {
        *oom = 1;
        return 0;
    }
    return read_words(r, m, oom);
}

static int ear_addon_shape(const void * model, int section, int layer, int slot,
                           uint32_t * out_in, uint32_t * out_out) {
    const ore_ear_model * m = (const ore_ear_model *) model;
    if (!m || section != ORE_ADDON_SEC_ENC || layer < 0 || layer >= m->n_layers) return 0;
    const ear_layer *  l = &m->layers[layer];
    const ore_tensor * w = NULL;
    switch (slot) {
        case ORE_ADDON_ENC_FF1_UP:   w = &l->ff1_up.w; break;
        case ORE_ADDON_ENC_FF1_DOWN: w = &l->ff1_down.w; break;
        case ORE_ADDON_ENC_ATT_QK:   w = &l->query_key.w; break;
        case ORE_ADDON_ENC_ATT_VG:   w = &l->value_gate.w; break;
        case ORE_ADDON_ENC_ATT_OUT:  w = &l->att_out.w; break;
        case ORE_ADDON_ENC_FF2_UP:   w = &l->ff2_up.w; break;
        case ORE_ADDON_ENC_FF2_DOWN: w = &l->ff2_down.w; break;
        case ORE_ADDON_ENC_CONV_IN:  w = &l->conv_in.w; break;
        case ORE_ADDON_ENC_CONV_OUT: w = &l->conv_out.w; break;
        default: return 0;
    }
    *out_in  = (uint32_t) w->dims[0];
    *out_out = (uint32_t) w->dims[1];
    return 1;
}

static void ear_fill_addon_spec(const ore_ear_model * m, ore_addon_model_spec * spec) {
    spec->g        = m->g;
    spec->arch     = ORE_ADDON_ARCH_EAR;
    spec->model    = m;
    spec->shape_fn = ear_addon_shape;
}

ore_ear_model * ore_ear_model_open(const char * path, const char ** error) {
    if (error) *error = "no file named";
    if (!path) return NULL;
    ore_ear_model * m = (ore_ear_model *) calloc(1, sizeof(*m));
    if (!m) {
        if (error) *error = "out of memory";
        return NULL;
    }
    m->g = ore_gguf_open(path, error);
    if (!m->g) {
        ore_ear_model_close(m);
        return NULL;
    }
    reader r   = { m->g, 0 };
    int    oom = 0;
    if (!read_model(&r, m, &oom) || r.bad) {
        if (error) *error = oom ? "out of memory" : "not a model of this kind, or a tensor is missing";
        ore_ear_model_close(m);
        return NULL;
    }
    const char * lerr = NULL;
    if (!ore_ear_lock_probe_beside(path, m, &m->lock, &lerr)) {
        if (error) *error = lerr ? lerr : "damaged orearlk file";
        ore_ear_model_close(m);
        return NULL;
    }
    if (m->lock) m->lock_gen = 1u;
    {
        ore_addon_model_spec aspec;
        ear_fill_addon_spec(m, &aspec);
        ore_addon_probe_beside(path, &aspec, &m->addon);
        if (m->addon) m->addon_gen = 1u;
    }
    if (error) *error = NULL;
    return m;
}

void ore_ear_model_close(ore_ear_model * m) {
    if (!m) return;
    ore_addon_close(m->addon);
    ore_ear_lock_close(m->lock);
    for (int i = 0; i < EAR_MAX_LAYERS; ++i) ore_free(m->layers[i].lang);
    ore_free(m->dft);
    ore_free(m->lang_a_b);
    free((void *) m->piece);
    free(m->piece_len);
    free(m->piece_kind);
    ore_gguf_close(m->g);
    free(m);
}

void ore_ear_model_read_ahead(const ore_ear_model * m) {
    if (!m) return;
    ore_gguf_read_ahead(m->g);
    ore_lock_read_ahead(m->lock);
    ore_addon_read_ahead(m->addon);
}

int ore_ear_model_base_hash(const ore_ear_model * m, uint8_t out32[32]) {
    if (!m || !out32) return 0;
    return ore_addon_gguf_hash(m->g, out32);
}

int ore_ear_model_has_addon(const ore_ear_model * m) { return (m && m->addon != NULL) ? 1 : 0; }

ore_status ore_ear_model_load_addon(ore_ear_model * m, const char * path, const char ** error) {
    if (!m) {
        if (error) *error = "invalid ear model";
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
    ear_fill_addon_spec(m, &spec);
    ore_addon * a = ore_addon_open_file(path, &spec, error);
    if (!a) return ORE_ERR_INVALID;
    ore_addon_close(m->addon);
    m->addon = a;
    ++m->addon_gen;
    if (error) *error = NULL;
    return ORE_OK;
}

ore_status ore_ear_model_load_addon_memory(ore_ear_model * m, const void * bytes, size_t size, const char ** error) {
    if (!m) {
        if (error) *error = "invalid ear model";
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
    ear_fill_addon_spec(m, &spec);
    ore_addon * a = ore_addon_open_memory(bytes, size, &spec, error);
    if (!a) return ORE_ERR_INVALID;
    ore_addon_close(m->addon);
    m->addon = a;
    ++m->addon_gen;
    if (error) *error = NULL;
    return ORE_OK;
}

void ore_ear_set_addon(ore_ear * e, int enabled) {
    if (e) e->addon_enabled = enabled != 0;
}

int ore_ear_addon_enabled(const ore_ear * e) { return (e && e->addon_enabled != 0) ? 1 : 0; }

// ---- products -------------------------------------------------------------------

// Room in a buffer; a refusal is remembered and ends the reading at its next
// step. Called from the calling thread only.
static float * need(ore_ear * e, ore_buf * b, size_t n) {
    float * p = ore_buf_need(b, n);
    if (!p) e->oom = 1;
    return p;
}

// The two activations of the network: silu of a scaled and shifted value, less
// a part of it. A is the milder one, inside the layers; B is the front end's.
enum { ACT_NONE, ACT_A, ACT_B, ACT_RELU };

static void activate(const ore_kernels * k, float * x, int n, int act, float * tmp) {
    if (act == ACT_NONE) return;
    if (act == ACT_RELU) {
        for (int i = 0; i < n; ++i) x[i] = x[i] > 0.0f ? x[i] : 0.0f;
        return;
    }
    const int   a     = act == ACT_A;
    const float scale = a ? 0.683202862739563f : 0.639521598815918f;
    const float shift = a ? 0.31602001190185547f : 2.087040662765503f;
    const float slope = a ? 0.012898006476461887f : 0.021007252857089043f;
    const float level = a ? 0.133248575988922f : 0.2303316444158554f;
    for (int i = 0; i < n; ++i) tmp[i] = scale * x[i] - shift;
    k->silu(tmp, (size_t) n);
    for (int i = 0; i < n; ++i) x[i] = tmp[i] - slope * x[i] + level;
}

typedef struct {
    ore_ear *               e;
    const ore_tensor *      w;
    const float *           b;
    const ore_addon_entry * addon;
    const float *           x;
    int                     rows, n_in, n_out, act;
    float *                 packed;
    float *                 addon_z;
    float *                 y;
} product;

static void job_quantize(void * v, int begin, int end, int th) {
    product * p = (product *) v;
    (void) th;
    if (p->w->type == ORE_T_Q4_K) {
        p->e->k->quantize_q8k(p->x, (size_t) p->n_in, begin, end, &p->e->q8k);
    } else if (p->w->type == ORE_T_Q8_0) {
        p->e->k->quantize_q80(p->x, (size_t) p->n_in, begin, end, &p->e->q80);
    } else {
        p->e->k->pack16(p->x, (size_t) p->n_in, p->rows, p->n_in, begin, end, p->packed);
    }
    if (p->addon) {
        const int t0 = begin * ORE_FB;
        const int t1 = ORE_MIN(p->rows, end * ORE_FB);
        if (t0 < t1) {
            p->e->k->lora_down(p->addon->a, p->addon->rank, p->n_in, p->addon->scale,
                               p->x, (size_t) p->n_in, t0, t1, p->addon_z);
        }
    }
}

static void job_multiply(void * v, int begin, int end, int th) {
    product *           p = (product *) v;
    const ore_kernels * k = p->e->k;
    if (p->w->type == ORE_T_Q4_K) {
        k->gemm_q4k(p->w->data, p->n_in, begin, end, &p->e->q8k, p->y, (size_t) p->n_out);
    } else if (p->w->type == ORE_T_Q8_0) {
        k->gemm_q80(p->w->data, p->n_in, begin, end, &p->e->q80, p->y, (size_t) p->n_out);
    } else {
        k->gemm_f32(p->w->data, p->w->type == ORE_T_F16, (size_t) p->n_in, p->n_in, begin, end, p->packed, p->rows,
                    p->y, (size_t) p->n_out, p->e->ts[th].f.p);
    }
    if (p->addon) {
        k->lora_up_add(p->addon->b, begin, end, p->addon->rank, p->addon_z, p->rows, p->y, (size_t) p->n_out);
    }
}

static void job_finish(void * v, int begin, int end, int th) {
    product * p = (product *) v;
    for (int t = begin; t < end; ++t) {
        float * y = p->y + (size_t) t * p->n_out;
        if (p->b) {
            for (int i = 0; i < p->n_out; ++i) y[i] += p->b[i];
        }
        activate(p->e->k, y, p->n_out, p->act, p->e->ts[th].act.p);
    }
}

// y[t] = act(w x[t] + s * B(A x[t]) + b) for every row
static void multiply_ex(ore_ear * e, const ore_tensor * w, const float * b, const ore_addon_entry * addon,
                        const float * x, int rows, float * y, int act) {
    if (e->oom) return;
    product p = { e, w, b, addon, x, rows, (int) w->dims[0], (int) w->dims[1], act, NULL, NULL, y };
    const int blocks = ore_frame_blocks(rows);
    if (w->type == ORE_T_Q4_K) {
        e->oom |= !ore_qact_reserve(&e->q8k, rows, p.n_in, ORE_Q4K_BLOCK);
    } else if (w->type == ORE_T_Q8_0) {
        e->oom |= !ore_qact_reserve(&e->q80, rows, p.n_in, ORE_Q80_BLOCK);
    } else {
        p.packed = need(e, &e->buf[EB_PACK], (size_t) blocks * (size_t) p.n_in * ORE_FB);
    }
    if (addon) {
        p.addon_z = need(e, &e->buf[EB_ADDON_Z], (size_t) rows * (size_t) addon->rank);
    }
    for (int t = 0; t < e->threads; ++t) {
        need(e, &e->ts[t].f, (size_t) 6 * (size_t) p.n_in);
        need(e, &e->ts[t].act, (size_t) p.n_out);
    }
    if (e->oom) return;
    ore_parallel_for(e->pool, blocks, 1, job_quantize, &p);
    ore_parallel_for(e->pool, p.n_out, 48, job_multiply, &p);
    if (b || act != ACT_NONE) ore_parallel_for(e->pool, rows, 4, job_finish, &p);
}

static void multiply(ore_ear * e, const ore_tensor * w, const float * b, const float * x, int rows, float * y,
                     int act) {
    multiply_ex(e, w, b, NULL, x, rows, y, act);
}

static void multiply_lin_addon(ore_ear * e, const ear_lin * l, const ore_addon_entry * addon, const float * x,
                               int rows, float * y, int act) {
    multiply_ex(e, &l->w, l->b, addon, x, rows, y, act);
}

static void multiply_lin(ore_ear * e, const ear_lin * l, const float * x, int rows, float * y, int act) {
    multiply_ex(e, &l->w, l->b, NULL, x, rows, y, act);
}

// ---- spectrum and front end --------------------------------------------------------

typedef struct {
    ore_ear *     e;
    const float * pcm;
    float *       mel;
    int           T;
} spectrum;

// Log energies in 64 bands, 16 frames at a time: the transform is a product
// like any other, which at this size is as quick as a fast one.
static void job_spectrum(void * v, int begin, int end, int th) {
    spectrum *            s = (spectrum *) v;
    const ore_ear_model * m = s->e->m;
    const ore_kernels *   k = s->e->k;
    (void) th;
    float packed[EAR_FFT * ORE_FB], f[6 * EAR_FFT];
    float parts[ORE_FB * 2 * EAR_BINS], power[ORE_FB * EAR_BINS], power_p[EAR_BINS * ORE_FB];
    for (int block = begin; block < end; ++block) {
        const int t0 = block * ORE_FB, n = ORE_MIN(ORE_FB, s->T - t0);
        float *   mel = s->mel + (size_t) t0 * EAR_MELS;
        k->pack16(s->pcm + (size_t) t0 * EAR_HOP, EAR_HOP, n, EAR_FFT, 0, 1, packed);
        k->gemm_f32(m->dft, 0, EAR_FFT, EAR_FFT, 0, 2 * EAR_BINS, packed, n, parts, 2 * EAR_BINS, f);
        for (int t = 0; t < n; ++t) {
            const float * re = parts + (size_t) t * 2 * EAR_BINS, * im = re + EAR_BINS;
            for (int b = 0; b < EAR_BINS; ++b) power[t * EAR_BINS + b] = re[b] * re[b] + im[b] * im[b];
        }
        k->pack16(power, EAR_BINS, n, EAR_BINS, 0, 1, power_p);
        k->gemm_f32(m->bank, 0, EAR_BINS, EAR_BINS, 0, EAR_MELS, power_p, n, mel, EAR_MELS, f);
        for (int i = 0; i < n * EAR_MELS; ++i) {
            const float x = mel[i];
            mel[i]        = logf(x > 1e-9f ? (x < 1e9f ? x : 1e9f) : 1e-9f);
        }
    }
}

// y = act(w x + b) for a few rows on one thread.
static void multiply_here(const ore_ear * e, ear_thread * ts, const float * w, const float * b, int n_in, int n_out,
                          const float * x, int rows, float * y, int act) {
    e->k->pack16(x, (size_t) n_in, rows, n_in, 0, ore_frame_blocks(rows), ts->packed.p);
    e->k->gemm_f32(w, 0, (size_t) n_in, n_in, 0, n_out, ts->packed.p, rows, y, (size_t) n_out, ts->f.p);
    for (int r = 0; r < rows; ++r) {
        float * o = y + (size_t) r * n_out;
        for (int i = 0; i < n_out; ++i) o[i] += b[i];
        activate(e->k, o, n_out, act, ts->act.p);
    }
}

// One 3 x 3 convolution over [T][bands][channels].
typedef struct {
    ore_ear *     e;
    const float * x, * w, * b;
    float *       y;
    int           T, bands, ch, bands_out, ch_out;
    int           step;     // of both axes
    int           lead_t, lead_f;
    int           src_base, dst_base;
} convolution;

static void job_convolve(void * v, int begin, int end, int th) {
    convolution * c    = (convolution *) v;
    ear_thread *  ts   = &c->e->ts[th];
    const int     n_in = 9 * c->ch;
    for (int t0 = begin; t0 < end; t0 += EAR_CHUNK) {
        const int n = ORE_MIN(EAR_CHUNK, end - t0);
        float *   p = ts->tmp.p;
        for (int t = t0; t < t0 + n; ++t) {
            const int tg = c->dst_base + t;
            for (int f = 0; f < c->bands_out; ++f, p += n_in) {
                for (int i = 0; i < 9; ++i) {
                    const int     tt = tg * c->step + i / 3 - c->lead_t, ff = f * c->step + i % 3 - c->lead_f;
                    const int     in = tt >= 0 && tt < c->T && ff >= 0 && ff < c->bands;
                    const float * x  = in ? c->x + ((size_t) (tt - c->src_base) * c->bands + ff) * c->ch : NULL;
                    for (int ch = 0; ch < c->ch; ++ch) p[ch * 9 + i] = in ? x[ch] : 0.0f;
                }
            }
        }
        multiply_here(c->e, ts, c->w, c->b, n_in, c->ch_out, ts->tmp.p, n * c->bands_out,
                      c->y + (size_t) t0 * c->bands_out * c->ch_out, ACT_A);
    }
}

// The last step of the front end: a depthwise convolution, up, down, added to
// what came in, and turned so that a frame lists its bands channel by channel.
typedef struct {
    ore_ear *     e;
    const float * x;
    float *       y;
    int           src_base, dst_base;
} mixing;

static void job_mix(void * v, int begin, int end, int th) {
    mixing *              c  = (mixing *) v;
    const ore_ear_model * m  = c->e->m;
    ear_thread *          ts = &c->e->ts[th];
    const int             c3 = m->c3, flat = c3 * EAR_F3;
    float *               d = ts->tmp.p, * up = d + (size_t) EAR_CHUNK * flat;
    for (int t0 = begin; t0 < end; t0 += EAR_CHUNK) {
        const int n = ORE_MIN(EAR_CHUNK, end - t0);
        for (int t = 0; t < n; ++t) {
            const int tg = c->dst_base + t0 + t;
            for (int f = 0; f < EAR_F3; ++f) {
                const float * taps[9];
                for (int i = 0; i < 9; ++i) {
                    const int tt = tg + i / 3 - 2, ff = f + i % 3 - 1;
                    taps[i] = tt >= 0 && ff >= 0 && ff < EAR_F3
                                  ? c->x + ((size_t) (tt - c->src_base) * EAR_F3 + ff) * c3
                                  : NULL;
                }
                c->e->k->dwconv_bias(taps, m->dw_w, 9, c3, m->dw_b, d + ((size_t) t * EAR_F3 + f) * c3);
            }
        }
        multiply_here(c->e, ts, m->up_w, m->up_b, c3, m->up, d, n * EAR_F3, up, ACT_B);
        multiply_here(c->e, ts, m->down_w, m->down_b, m->up, c3, up, n * EAR_F3, d, ACT_NONE);
        for (int t = 0; t < n; ++t) {
            const int     tg = c->dst_base + t0 + t;
            const float * x  = c->x + (size_t) (tg - c->src_base) * flat;
            const float * a  = d + (size_t) t * flat;
            float *       y  = c->y + (size_t) (t0 + t) * flat;
            for (int f = 0; f < EAR_F3; ++f) {
                for (int ch = 0; ch < c3; ++ch) y[ch * EAR_F3 + f] = x[f * c3 + ch] + a[f * c3 + ch];
            }
        }
    }
}

static uint64_t ear_hash_pcm_f32(const float * pcm, int n_samples) {
    uint64_t        h      = 0xcbf29ce484222325ULL ^ (uint64_t) (uint32_t) n_samples;
    const uint8_t * p      = (const uint8_t *) pcm;
    const size_t    nbytes = (size_t) n_samples * sizeof(float);
    size_t          i      = 0;
    for (; i + 8 <= nbytes; i += 8) {
        uint64_t w;
        memcpy(&w, p + i, 8);
        h = (h ^ w) * 0x100000001b3ULL;
    }
    if (i < nbytes) {
        uint64_t w = 0;
        memcpy(&w, p + i, nbytes - i);
        h = (h ^ w) * 0x100000001b3ULL;
    }
    return h ^ (h >> 33);
}

// Samples to frames of 40 ms. Returns how many, 0 when there is nothing to
// read or no memory; *out has one empty frame more, for a stack that takes two
// at a time.
static int front_end(ore_ear * e, const float * pcm, int n, float ** out) {
    const ore_ear_model * m = e->m;
    if (n < EAR_FFT) return 0;
    const int T1 = (n - EAR_FFT) / EAR_HOP + 1;
    if (T1 < 4) return 0;
    const int      T2       = (T1 + 1) / 2, T3 = (T2 + 1) / 2;
    const size_t   out_elems = (size_t) (T3 + 1) * (size_t) m->width;
    const uint64_t pcm_hash = ear_hash_pcm_f32(pcm, n);
    if (e->fe_cache.p && e->fe_cache_samples == n && e->fe_cache_T == T3 && e->fe_cache_hash == pcm_hash) {
        float * frames = need(e, &e->buf[EB_FRAMES], out_elems);
        if (e->oom) return 0;
        memcpy(frames, e->fe_cache.p, out_elems * sizeof(float));
        *out = frames;
        return T3;
    }
    // Strip-tile the conv front end in time (48 T3 frames = 1.92 s per strip)
    // so EB_C1/EB_C2 stay ~3.5 MB instead of growing to 45+ MB on 30 s takes.
    enum { EAR_FE_STRIP = 48 };
    const int    strip_t3 = ORE_MIN(T3, EAR_FE_STRIP);
    const int    max_a3   = ORE_MIN(T3, strip_t3 + 2);
    const int    max_b2   = ORE_MIN(T2, 2 * max_a3 + 2);
    const int    max_a1   = ORE_MIN(T1, 2 * max_b2 + 2);
    const size_t c1 = (size_t) m->c1, c2 = (size_t) m->c2, c3 = (size_t) m->c3, up = (size_t) m->up;
    const size_t n1 = (size_t) max_a1 * EAR_MELS * c1;
    const size_t n2 = (size_t) max_b2 * EAR_F2 * c2;
    const size_t n3 = (size_t) max_a3 * EAR_F3 * c3;
    float * mel    = need(e, &e->buf[EB_MEL], (size_t) T1 * EAR_MELS);
    float * a      = need(e, &e->buf[EB_C1], ORE_MAX(n1, n3));
    float * b      = need(e, &e->buf[EB_C2], ORE_MAX(n2, n3));
    float * frames = need(e, &e->buf[EB_FRAMES], out_elems);
    // The widest row a product takes, and the largest chunk: what one of the
    // convolutions gathers, or the mixing's two.
    const size_t row   = ORE_MAX(9 * ORE_MAX(c1, c2), ORE_MAX(c3, up));
    const size_t chunk = EAR_CHUNK * ORE_MAX(ORE_MAX((size_t) EAR_MELS * 9, EAR_F2 * 9 * c1), EAR_F3 * ORE_MAX(9 * c2, c3 + up));
    for (int t = 0; t < e->threads; ++t) {
        need(e, &e->ts[t].tmp, chunk);
        need(e, &e->ts[t].packed, chunk + ORE_FB * row);
        need(e, &e->ts[t].f, 6 * row);
        need(e, &e->ts[t].act, ORE_MAX(ORE_MAX(c1, c2), ORE_MAX(c3, up)));
    }
    if (e->oom) return 0;

    spectrum s = { e, pcm, mel, T1 };
    ore_parallel_for(e->pool, (T1 + ORE_FB - 1) / ORE_FB, 1, job_spectrum, &s);
    for (int s3_0 = 0; s3_0 < T3; s3_0 += EAR_FE_STRIP) {
        const int s3_1   = ORE_MIN(T3, s3_0 + EAR_FE_STRIP);
        const int s3_len = s3_1 - s3_0;
        const int a3_0   = ORE_MAX(0, s3_0 - 2);
        const int a3_1   = s3_1;
        const int a3_len = a3_1 - a3_0;
        const int b2_0   = ORE_MAX(0, 2 * a3_0 - 1);
        const int b2_1   = ORE_MIN(T2, 2 * (a3_1 - 1) + 2);
        const int b2_len = b2_1 - b2_0;
        const int a1_0   = ORE_MAX(0, 2 * b2_0 - 1);
        const int a1_1   = ORE_MIN(T1, 2 * (b2_1 - 1) + 2);
        const int a1_len = a1_1 - a1_0;

        convolution first = { e, mel, m->c1_w, m->c1_b, a, T1, EAR_MELS, 1, EAR_MELS, m->c1, 1, 2, 1, 0, a1_0 };
        ore_parallel_for(e->pool, a1_len, EAR_CHUNK, job_convolve, &first);
        convolution second = { e, a, m->c2_w, m->c2_b, b, T1, EAR_MELS, m->c1, EAR_F2, m->c2, 2, 1, 0, a1_0, b2_0 };
        ore_parallel_for(e->pool, b2_len, EAR_CHUNK, job_convolve, &second);
        convolution third = { e, b, m->c3_w, m->c3_b, a, T2, EAR_F2, m->c2, EAR_F3, m->c3, 2, 1, 0, b2_0, a3_0 };
        ore_parallel_for(e->pool, a3_len, EAR_CHUNK, job_convolve, &third);
        mixing x = { e, a, b, a3_0, s3_0 };
        ore_parallel_for(e->pool, s3_len, EAR_CHUNK, job_mix, &x);
        multiply_lin(e, &m->front_out, b, s3_len, frames + (size_t) s3_0 * m->width, ACT_NONE);
        if (e->oom) return 0;
    }
    memset(frames + (size_t) T3 * m->width, 0, (size_t) m->width * sizeof(float));
    // Best-effort cache for repeated readings on the same clip (e.g. untaught -> Voice Lock).
    if (e->fe_cache.cap >= out_elems || ore_buf_need(&e->fe_cache, out_elems) != NULL) {
        memcpy(e->fe_cache.p, frames, out_elems * sizeof(float));
        e->fe_cache_samples = n;
        e->fe_cache_T       = T3;
        e->fe_cache_hash    = pcm_hash;
    }
    *out = frames;
    return T3;
}

// ---- the encoder on the processor --------------------------------------------------

#define EAR_EPS ((double) 1e-6f)

typedef struct {
    ore_ear *         e;
    const ear_layer * l;
    int               layer;
    int               T;
    float *           x;     // the running value
    float *           r;     // what the layer began with
    float *           sum;   // the stack's sum of its layers
    float *           h, * y, * vg, * o;
    const float *     turn;  // [T][head / 2] cosines, then sines
    float *           mean;
    float             scale;
} layer_job;

static void job_add(void * v, int begin, int end, int th) {
    layer_job *  j = (layer_job *) v;
    const size_t d = (size_t) j->l->width;
    (void) th;
    for (size_t i = (size_t) begin * d; i < (size_t) end * d; ++i) j->x[i] += j->y[i];
}

static void job_norm(void * v, int begin, int end, int th) {
    layer_job *         j = (layer_job *) v;
    const ore_kernels * k = j->e->k;
    const int           d = j->l->width;
    (void) th;
    for (int t = begin; t < end; ++t) {
        k->rms_norm(j->r + (size_t) t * d, j->h + (size_t) t * d, d, j->l->att_norm, EAR_EPS);
    }
}

// Turns queries and keys by their place in the clip and applies the values' gate.
static void job_turn(void * v, int begin, int end, int th) {
    layer_job *         j = (layer_job *) v;
    const ore_kernels * k = j->e->k;
    const int           d = j->l->att, head = j->e->m->head;
    (void) th;
    for (int t = begin; t < end; ++t) {
        const float * c = j->turn + (size_t) t * head, * s = c + head / 2;
        float *       q = j->y + (size_t) t * 2 * d;
        for (int h = 0; h < 2 * j->l->heads; ++h, q += head) {
            for (int i = 0; i < head / 2; ++i) {
                const float a = q[2 * i], b = q[2 * i + 1];
                q[2 * i]     = a * c[i] - b * s[i];
                q[2 * i + 1] = a * s[i] + b * c[i];
            }
        }
        float * vg = j->vg + (size_t) t * 3 * d;
        k->sigmoid(vg + d, (size_t) (2 * d));
        for (int i = 0; i < d; ++i) vg[i] *= vg[d + i];
    }
}

static void job_attend(void * v, int begin, int end, int th) {
    layer_job *         j     = (layer_job *) v;
    ear_thread *        ts    = &j->e->ts[th];
    const ore_kernels * k     = j->e->k;
    const int           T     = j->T, d = j->l->att, head = j->e->m->head;
    const float         scale = 1.0f / sqrtf((float) head);
    for (int h = begin; h < end; ++h) {
        const float * q = j->y + (size_t) h * head;
        k->attend_f32(q, (size_t) (2 * d), q + d, (size_t) (2 * d), j->vg + (size_t) h * head, (size_t) (3 * d),
                      j->o + (size_t) h * head, (size_t) d, T, head, scale, ts->scores.p);
    }
}

static void job_gate(void * v, int begin, int end, int th) {
    layer_job * j = (layer_job *) v;
    const int   d = j->l->att;
    (void) th;
    for (int t = begin; t < end; ++t) {
        const float * g = j->vg + (size_t) t * 3 * d + 2 * d;
        float *       o = j->o + (size_t) t * d;
        for (int i = 0; i < d; ++i) o[i] *= g[i];
    }
}

static void job_convolution(void * v, int begin, int end, int th) {
    layer_job *         j = (layer_job *) v;
    const ear_layer *   l = j->l;
    const ore_kernels * k = j->e->k;
    float *             g = j->e->ts[th].tmp.p;
    const int           d = l->width;
    k->dwconv_bias_rows(j->h, (size_t) (2 * d), l->dw, l->dw_b, j->T, begin, end, l->taps, d, j->o, (size_t) d);
    for (int t = begin; t < end; ++t) {
        float * o = j->o + (size_t) t * d;
        memcpy(g, j->h + (size_t) t * 2 * d + d, (size_t) d * sizeof(float));
        k->sigmoid(g, (size_t) d);
        for (int i = 0; i < d; ++i) o[i] = (o[i] + j->mean[i]) * g[i];
        activate(k, o, d, ACT_A, g);
    }
}

// A layer ends with a quarter of its change, a norm, the language's scale and
// shift, and its share of the stack's sum.
static void job_end(void * v, int begin, int end, int th) {
    layer_job *         j = (layer_job *) v;
    const ear_layer *   l = j->l;
    const ore_kernels * k = j->e->k;
    const int           d = l->width;
    (void) th;
    for (int t = begin; t < end; ++t) {
        float * x = j->x + (size_t) t * d, * r = j->r + (size_t) t * d, * sum = j->sum + (size_t) t * d;
        for (int i = 0; i < d; ++i) x[i] = r[i] + 0.25f * (x[i] - r[i]);
        k->rms_norm(x, x, d, l->end_norm, EAR_EPS);
        if (l->lang) {
            for (int i = 0; i < d; ++i) x[i] = x[i] * l->lang[i] + l->lang[d + i];
        }
        for (int i = 0; i < d; ++i) sum[i] += j->scale * x[i];
        memcpy(r, x, (size_t) d * sizeof(float));
    }
}

static void run_layer(ore_ear * e, layer_job * j) {
    const ear_layer * l  = j->l;
    const ore_addon * ad = (e->addon_enabled && e->m) ? e->m->addon : NULL;
    const int         T  = j->T, d = l->width, li = j->layer;
#define FRAMES(job) if (!e->oom) ore_parallel_for(e->pool, T, 4, job, j)
    multiply_lin_addon(e, &l->ff1_up, ore_addon_enc(ad, li, ORE_ADDON_ENC_FF1_UP), j->x, T, j->h, ACT_A);
    multiply_lin_addon(e, &l->ff1_down, ore_addon_enc(ad, li, ORE_ADDON_ENC_FF1_DOWN), j->h, T, j->y, ACT_NONE);
    FRAMES(job_add);

    FRAMES(job_norm);  // the scores come from what the layer began with, the values from now
    multiply_lin_addon(e, &l->query_key, ore_addon_enc(ad, li, ORE_ADDON_ENC_ATT_QK), j->h, T, j->y, ACT_NONE);
    multiply_lin_addon(e, &l->value_gate, ore_addon_enc(ad, li, ORE_ADDON_ENC_ATT_VG), j->x, T, j->vg, ACT_NONE);
    FRAMES(job_turn);
    if (!e->oom) ore_parallel_for(e->pool, l->heads, 1, job_attend, j);
    FRAMES(job_gate);
    multiply_lin_addon(e, &l->att_out, ore_addon_enc(ad, li, ORE_ADDON_ENC_ATT_OUT), j->o, T, j->y, ACT_NONE);
    FRAMES(job_add);

    multiply_lin_addon(e, &l->conv_in, ore_addon_enc(ad, li, ORE_ADDON_ENC_CONV_IN), j->x, T, j->h, ACT_NONE);
    if (e->oom) return;
    memset(j->mean, 0, (size_t) d * sizeof(float));
    for (int t = 0; t < T; ++t) {
        const float * h = j->h + (size_t) t * 2 * d;
        for (int i = 0; i < d; ++i) j->mean[i] += h[i];
    }
    for (int i = 0; i < d; ++i) j->mean[i] = j->mean[i] / (float) T * l->mean_w[i];
    FRAMES(job_convolution);
    multiply_lin_addon(e, &l->conv_out, ore_addon_enc(ad, li, ORE_ADDON_ENC_CONV_OUT), j->o, T, j->y, ACT_NONE);
    FRAMES(job_add);

    multiply_lin_addon(e, &l->ff2_up, ore_addon_enc(ad, li, ORE_ADDON_ENC_FF2_UP), j->x, T, j->h, ACT_A);
    multiply_lin_addon(e, &l->ff2_down, ore_addon_enc(ad, li, ORE_ADDON_ENC_FF2_DOWN), j->h, T, j->y, ACT_NONE);
    FRAMES(job_add);
    FRAMES(job_end);
#undef FRAMES
}

// ---- Voice Lock on the processor (shared implementation in ore_ear_lock.c) -------

static void ear_lock_matmul(void * user, const ore_tensor * w, const float * b, const float * x, int T, float * y) {
    multiply((ore_ear *) user, w, b, x, T, y, ACT_NONE);
}

static void apply_lock_layer(ore_ear * e, layer_job * j, int layer_idx, float * z) {
    ore_lock_apply_layer(e->m->lock, &e->lock, e->k, e->pool, layer_idx, j->T, j->x, j->r, j->h, z, j->y,
                         ear_lock_matmul, e, &e->oom);
}

static void apply_lock_late(ore_ear * e, float * x, int T, layer_job * j, float * z) {
    ore_lock_apply_late(e->m->lock, &e->lock, e->k, e->pool, T, x, j->h, z, j->y, ear_lock_matmul, e, &e->oom);
}

int ore_ear_stopped(const ore_ear * e) { return e->abort_fn && e->abort_fn(e->abort_user); }

// frames: [T + 1][width], the last one empty. 1 on success, 0 when stopped or
// out of memory. The result is [T][hidden] in EB_PROJ.
static int encode(ore_ear * e, float * x, int T, const float ** proj) {
    const ore_ear_model * m        = e->m;
    const int             use_lock = m->lock != NULL && e->lock.has_owner;
    const int             w = m->width, head = m->head;
    int                   d = 0, att = 0, up = 0;
    for (int i = 0; i < m->n_layers; ++i) {
        const ear_layer * l = &m->layers[i];
        d   = ORE_MAX(d, l->width);
        att = ORE_MAX(att, l->att);
        up  = ORE_MAX(up, (int) ORE_MAX(l->ff1_up.w.dims[1], l->ff2_up.w.dims[1]));
    }
    up = ORE_MAX(ORE_MAX(up, 2 * d), (int) m->lang_a.w.dims[1]);
    const size_t P = (size_t) T + 1;
    layer_job    j;
    memset(&j, 0, sizeof(j));
    j.e    = e;
    j.x    = need(e, &e->buf[EB_X], P * (size_t) d);
    j.r    = need(e, &e->buf[EB_R], P * (size_t) d);
    j.sum  = need(e, &e->buf[EB_SUM], P * (size_t) d);
    j.h    = need(e, &e->buf[EB_H], P * (size_t) up);
    j.y    = need(e, &e->buf[EB_Y], P * (size_t) ORE_MAX(2 * ORE_MAX(d, att), w));
    j.vg   = need(e, &e->buf[EB_VG], P * (size_t) ORE_MAX(3 * att, 2 * w));
    j.o    = need(e, &e->buf[EB_O], P * (size_t) ORE_MAX(d, att));
    j.mean = need(e, &e->buf[EB_MEAN], (size_t) d);
    float * turn = need(e, &e->buf[EB_TURN], P * (size_t) head);
    float * out  = need(e, &e->buf[EB_PROJ], P * (size_t) m->hidden);
    float * lock_z = NULL;
    if (use_lock) {
        const int z_w = ORE_MAX(m->lock->adapter_rank, m->lock->late_hidden);
        lock_z        = need(e, &e->buf[EB_LOCK_Z], P * (size_t) z_w);
    }
    const size_t att_scr = 2 * (size_t) T * (size_t) head + 16 * (size_t) T + 22 * (size_t) head;
    for (int t = 0; t < e->threads; ++t) {
        need(e, &e->ts[t].tmp, (size_t) d);
        need(e, &e->ts[t].act, (size_t) up);
        need(e, &e->ts[t].f, (size_t) 6 * (size_t) up);
        need(e, &e->ts[t].scores, att_scr);
    }
    if (e->oom) return 0;
    if (use_lock && !ore_ear_lock_ensure_folded(e)) return 0;
    for (int t = 0; t < T; ++t) {
        for (int i = 0; i < head / 2; ++i) {
            const double a                         = t * exp(-log(10000.0) * i / (head / 2));
            turn[(size_t) t * head + i]            = (float) cos(a);
            turn[(size_t) t * head + head / 2 + i] = (float) sin(a);
        }
    }
    j.turn = turn;

    for (int s = 0; s < m->n_stacks; ++s) {
        const ear_stack * st = &m->stacks[s];
        const int         n  = (T + st->pair - 1) / st->pair;
        multiply(e, &st->in, NULL, x, n, j.x, ACT_NONE);
        if (e->oom) return 0;
        for (size_t i = 0; i < (size_t) n * (size_t) st->width; ++i) {
            j.sum[i] = st->sum_scale[0] * j.x[i];
            j.x[i] *= st->in_scale;
            j.r[i] = j.x[i];
        }
        j.T = n;
        for (int i = 0; i < st->n_layers; ++i) {
            if (ore_ear_stopped(e)) return 0;
            const int lidx = st->first + i;
            j.l            = &m->layers[lidx];
            j.layer        = lidx;
            j.scale        = st->sum_scale[i + 1];
            if (use_lock) {
                apply_lock_layer(e, &j, lidx, lock_z);
                if (e->oom) return 0;
            }
            run_layer(e, &j);
            if (e->oom) return 0;
        }
        multiply(e, &st->back, NULL, j.sum, n, j.vg, ACT_NONE);
        if (e->oom) return 0;
        for (size_t i = 0; i < (size_t) T * (size_t) w; ++i) x[i] += j.vg[i];
    }
    for (int t = 0; t < T; ++t) {
        float * r = x + (size_t) t * w;
        e->k->rms_norm(r, r, w, NULL, (double) (m->out_eps * m->out_eps));
        for (int i = 0; i < w; ++i) r[i] *= m->out_scale;
    }
    multiply(e, &m->lang_a.w, m->lang_a_b, x, T, j.h, ACT_RELU);
    multiply_lin(e, &m->lang_b, j.h, T, j.y, ACT_NONE);
    if (e->oom) return 0;
    for (size_t i = 0; i < (size_t) T * (size_t) w; ++i) x[i] += j.y[i];
    if (use_lock) {
        apply_lock_late(e, x, T, &j, lock_z);
        if (e->oom) return 0;
    }
    multiply_lin(e, &m->enc, x, T, out, ACT_NONE);
    *proj = out;
    return !e->oom;
}

// ---- words -----------------------------------------------------------------------

static int text_add(ore_ear * e, const char * s, size_t n) {
    if (e->text_len + n + 1 > e->text_cap) {
        const size_t cap = ORE_MAX(e->text_cap * 2, e->text_len + n + 1024);
        char *       t   = (char *) realloc(e->text, cap);
        if (!t) return 0;
        e->text     = t;
        e->text_cap = cap;
    }
    memcpy(e->text + e->text_len, s, n);
    e->text_len += n;
    e->text[e->text_len] = 0;
    return 1;
}

static int text_space(ore_ear * e) {
    if (e->text_len == 0 || e->text[e->text_len - 1] == ' ') return 1;
    return text_add(e, " ", 1);
}

// A piece's letters, its word marker as a space. A piece that stands for
// letters the vocabulary lacks parts the words around it.
static int text_piece(ore_ear * e, int id) {
    const ore_ear_model * m = e->m;
    if (m->piece_kind[id] == 3) return 1;
    if (m->piece_kind[id] == 2) return text_space(e);
    const char * s = m->piece[id], * end = s + m->piece_len[id];
    while (s < end) {
        if (end - s >= 3 && memcmp(s, "\xe2\x96\x81", 3) == 0) {
            if (!text_space(e)) return 0;
            s += 3;
        } else {
            const char * from = s++;
            while (s < end && !(end - s >= 3 && memcmp(s, "\xe2\x96\x81", 3) == 0)) ++s;
            if (!text_add(e, from, (size_t) (s - from))) return 0;
        }
    }
    return 1;
}

// One step of the LSTM on the piece written last (-1: none yet). work: [5 n].
static void predict(const ore_ear * e, int piece, float * h, float * c, float * out, float * work) {
    const ore_ear_model * m = e->m;
    const int             n = m->hidden;
    float *               r = work, * g = work + 4 * n;
    e->k->gemv_f32(m->lstm_h, 4 * n, n, h, r);
    if (piece >= 0) {
        for (int part = 0; part < 4; ++part) {
            e->k->gemv_f32(m->lstm_x + (size_t) part * n * n, n, n, m->embed + (size_t) piece * n, g);
            for (int i = 0; i < n; ++i) r[part * n + i] += g[i];
        }
    }
    for (int i = 0; i < 4 * n; ++i) r[i] += m->lstm_b[i];
    e->k->sigmoid(r, (size_t) (2 * n));
    e->k->sigmoid(r + 3 * n, (size_t) n);
    for (int i = 0; i < n; ++i) {
        c[i] = r[n + i] * c[i] + r[i] * tanhf(r[2 * n + i]);
        h[i] = r[3 * n + i] * tanhf(c[i]);
    }
    e->k->gemv_f32(m->pred_w, n, n, h, out);
    for (int i = 0; i < n; ++i) out[i] += m->pred_b[i];
}

typedef struct {
    const ore_kernels * k;
    const float *       w;
    const float *       xp;
    float *             y;
    int                 n, B, V;
} ear_out_batch_job;

static void job_ear_out_batch(void * v, int begin, int end, int th) {
    const ear_out_batch_job * j = (const ear_out_batch_job *) v;
    (void) th;
    j->k->gemm_f32(j->w, 0, (size_t) j->n, j->n, begin, end, j->xp, j->B, j->y, (size_t) j->V, NULL);
}

// Records one emitted piece into e->words, matching `words` in ref/texts.json:
// a piece starting with "▁" (or the first piece) begins a new word with leading
// "▁" stripped; continuation pieces extend the last word's text, end frame, and
// minimum piece certainty. Empty words are dropped after decoding completes.
static int word_chars_reserve(ore_ear * e, size_t need_bytes) {
    if (need_bytes <= e->word_chars_cap) return 1;
    const size_t cap = ORE_MAX(e->word_chars_cap * 2, need_bytes + 512);
    char *       p   = (char *) realloc(e->word_chars, cap);
    if (!p) return 0;
    e->word_chars     = p;
    e->word_chars_cap = cap;
    return 1;
}

static int word_push_empty(ore_ear * e, int frame, float prob) {
    if (e->words_len + 1 > e->words_cap) {
        const int       cap = ORE_MAX(e->words_cap * 2, 64);
        ear_word_item * w   = (ear_word_item *) realloc(e->words, (size_t) cap * sizeof(*w));
        if (!w) return 0;
        e->words     = w;
        e->words_cap = cap;
    }
    if (!word_chars_reserve(e, e->word_chars_len + 1)) return 0;
    ear_word_item * it = &e->words[e->words_len++];
    it->text_off       = (uint32_t) e->word_chars_len;
    it->text_len       = 0;
    it->first_frame    = frame;
    it->last_frame     = frame;
    it->first_step     = it->last_step = e->step_count - 1;
    it->begin          = 0.0f;
    it->end            = 0.0f;
    it->certainty      = prob;
    e->word_chars[e->word_chars_len++] = 0;
    return 1;
}

static int word_append_bytes(ore_ear * e, const char * s, size_t n) {
    if (n == 0) return 1;
    // Overwrite the current word's trailing NUL, append bytes, and write new NUL.
    if (!word_chars_reserve(e, e->word_chars_len + n)) return 0;
    ear_word_item * it = &e->words[e->words_len - 1];
    memcpy(e->word_chars + e->word_chars_len - 1, s, n);
    e->word_chars_len += n;
    e->word_chars[e->word_chars_len - 1] = 0;
    it->text_len += (uint32_t) n;
    return 1;
}

static int record_word_piece(ore_ear * e, int id, int frame, float prob) {
    const ore_ear_model * m = e->m;
    if (m->piece_kind[id] == 3) return 1;
    if (m->piece_kind[id] == 2) return word_push_empty(e, frame, prob);
    const char * s         = m->piece[id];
    size_t       len       = (size_t) m->piece_len[id];
    const int    starts_sp = (len >= 3 && memcmp(s, "\xe2\x96\x81", 3) == 0);
    while (len >= 3 && memcmp(s, "\xe2\x96\x81", 3) == 0) {
        s += 3;
        len -= 3;
    }
    if (starts_sp || e->words_len == 0) {
        if (!word_push_empty(e, frame, prob)) return 0;
        return word_append_bytes(e, s, len);
    }
    ear_word_item * it = &e->words[e->words_len - 1];
    it->last_frame     = frame;
    it->last_step      = e->step_count - 1;
    if (prob < it->certainty) it->certainty = prob;
    return word_append_bytes(e, s, len);
}

static float piece_certainty(const float * score, int V, int best) {
    const double top = (double) score[best];
    double       sum = 0.0;
    for (int i = 0; i < V; ++i) sum += exp((double) score[i] - top);
    return (float) (1.0 / sum);
}

// Keep both public views in step. Retain the timing and acoustic certainty
// of the original span. Don't reconstruct text with unusual piece boundaries.
static int apply_vocabulary(ore_ear * e) {
    size_t off = 0;
    for (int i = 0; i < e->words_len; ++i) {
        const ear_word_item * it = &e->words[i];
        if (i && (off >= e->text_len || e->text[off++] != ' ')) return 1;
        if (off + it->text_len > e->text_len ||
            memcmp(e->text + off, e->word_chars + it->text_off, it->text_len)) return 1;
        off += it->text_len;
    }
    if (off != e->text_len) return 1;
    int changed = 0;
    for (int i = 0; i < e->words_len; ++i) {
        if (ore_ear_stopped(e)) return 0;
        ear_word_item * it = &e->words[i];
        char spelling[EAR_SPELLING_BYTES];
        if (!ore_ear_match_word(e, it, spelling)) continue;
        const size_t len = strlen(spelling);
        if (!word_chars_reserve(e, e->word_chars_len + len + 1)) goto memory;
        it->text_off = (uint32_t) e->word_chars_len;
        it->text_len = (uint32_t) len;
        memcpy(e->word_chars + e->word_chars_len, spelling, len + 1);
        e->word_chars_len += len + 1;
        changed = 1;
    }
    if (!changed) return 1;
    e->text_len = 0;
    for (int i = 0; i < e->words_len; ++i) {
        const ear_word_item * it = &e->words[i];
        if (!text_space(e) || !text_add(e, e->word_chars + it->text_off, it->text_len)) goto memory;
    }
    return 1;
memory:
    e->oom = 1;
    return 0;
}

// The likeliest piece at every step, until the frames run out. 0 when stopped
// or out of memory. Uses adaptive speculative blank-frame batching (up to 8
// frames at once via gemm_f32 once two consecutive blanks are seen) so blank
// stretches read the output projection once per 8 frames instead of per frame.
static int write_words(ore_ear * e, const float * proj, int T, int n_samples) {
    enum { EAR_DEC_BATCH = 8 };
    const ore_ear_model * m = e->m;
    const int             n = m->hidden, V = m->n_pieces + 1;
    if (e->vocabulary && !ore_ear_steps_begin(e, T)) {
        e->oom = 1;
        return 0;
    }
    const size_t          need_floats = (size_t) (9 + EAR_DEC_BATCH + ORE_FB) * (size_t) n + (size_t) EAR_DEC_BATCH * (size_t) V;
    float *               h           = need(e, &e->buf[EB_WORDS], need_floats);
    if (!h) return 0;
    float * c      = h + n;
    float * p      = c + n;
    float * a      = p + n;
    float * work   = a + n;
    float * abatch = work + 5 * n;
    float * packed = abatch + (size_t) EAR_DEC_BATCH * (size_t) n;
    float * score  = packed + (size_t) ORE_FB * (size_t) n;
    memset(h, 0, (size_t) 2 * (size_t) n * sizeof(float));
    predict(e, -1, h, c, p, work);
    int here = 0, run_blanks = 0;
    for (int t = 0; t < T;) {
        const int batch = (run_blanks >= 2 && here == 0 && T - t >= 4) ? ORE_MIN(EAR_DEC_BATCH, T - t) : 1;
        if (batch == 1) {
            const float * x = proj + (size_t) t * n;
            for (int i = 0; i < n; ++i) {
                const float v = x[i] + p[i];
                a[i]          = v > 0.0f ? v : 0.0f;
            }
            e->k->gemv_f32(m->out_w, V, n, a, score);
            int best = 0;
            for (int i = 0; i < V; ++i) {
                score[i] += m->out_b[i];
                if (score[i] > score[best]) best = i;
            }
            if (e->vocabulary) ore_ear_save_step(e, best, score);
            if (best != m->n_pieces) {
                const float prob = piece_certainty(score, V, best);
                if (!text_piece(e, best) || !record_word_piece(e, best, t, prob)) {
                    e->oom = 1;
                    return 0;
                }
                predict(e, best, h, c, p, work);
                run_blanks = 0;
                if (++here < m->per_frame) continue;
            } else {
                ++run_blanks;
            }
            ++t;
            here = 0;
            if (t % 32 == 0 && ore_ear_stopped(e)) return 0;
        } else {
            for (int f = 0; f < batch; ++f) {
                const float * x  = proj + (size_t) (t + f) * n;
                float *       af = abatch + (size_t) f * n;
                for (int i = 0; i < n; ++i) {
                    const float v = x[i] + p[i];
                    af[i]         = v > 0.0f ? v : 0.0f;
                }
            }
            e->k->pack16(abatch, (size_t) n, batch, n, 0, 1, packed);
            if (e->threads > 1 && V >= 512) {
                ear_out_batch_job bj = { e->k, m->out_w, packed, score, n, batch, V };
                ore_parallel_for(e->pool, V, 256, job_ear_out_batch, &bj);
            } else {
                e->k->gemm_f32(m->out_w, 0, (size_t) n, n, 0, V, packed, batch, score, (size_t) V, NULL);
            }
            for (int f = 0; f < batch; ++f) {
                float * sf   = score + (size_t) f * V;
                int     best = 0;
                for (int i = 0; i < V; ++i) {
                    sf[i] += m->out_b[i];
                    if (sf[i] > sf[best]) best = i;
                }
                if (e->vocabulary) ore_ear_save_step(e, best, sf);
                if (best != m->n_pieces) {
                    const float prob = piece_certainty(sf, V, best);
                    if (!text_piece(e, best) || !record_word_piece(e, best, t, prob)) {
                        e->oom = 1;
                        return 0;
                    }
                    predict(e, best, h, c, p, work);
                    run_blanks = 0;
                    if (++here >= m->per_frame) {
                        ++t;
                        here = 0;
                        if (t % 32 == 0 && ore_ear_stopped(e)) return 0;
                    }
                    break;
                }
                ++run_blanks;
                ++t;
                here = 0;
                if (t % 32 == 0 && ore_ear_stopped(e)) return 0;
            }
        }
    }
    while (e->text_len > 0 && e->text[e->text_len - 1] == ' ') e->text[--e->text_len] = 0;
    const double shift = (T > 0) ? ((double) n_samples / 16000.0 / (double) T) : 0.0;
    int          kept  = 0;
    for (int i = 0; i < e->words_len; ++i) {
        if (e->words[i].text_len == 0) continue;
        ear_word_item it = e->words[i];
        it.begin         = (float) ((double) it.first_frame * shift);
        it.end           = (float) ((double) (it.last_frame + 1) * shift);
        e->words[kept++] = it;
    }
    e->words_len = kept;
    return 1;
}

// ---- a session -------------------------------------------------------------------

ore_ear * ore_ear_open_kernels(const ore_ear_model * m, int threads, const char * kernels) {
    if (!m) return NULL;
    const ore_kernels * k = kernels ? ore_kernels_named(kernels) : ore_kernels_pick();
    ore_ear *           e = k ? (ore_ear *) calloc(1, sizeof(*e)) : NULL;
    if (!e) return NULL;
    e->m    = m;
    e->k    = k;
    e->pool = ore_pool_new(ORE_MIN(threads, ORE_MAX_THREADS));
    if (!e->pool) {
        free(e);
        return NULL;
    }
    e->threads     = ore_pool_threads(e->pool);
    e->gpu_enabled = 1;
    return e;
}

ore_ear * ore_ear_open(const ore_ear_model * m, int threads) {
    ore_ear * e = ore_ear_open_kernels(m, threads, NULL);
#if ORE_EAR_METAL
    // The shaders are compiled here, not in the first reading.
    if (e) e->metal = ore_ear_metal_open(m);
#endif
    return e;
}

void ore_ear_trim(ore_ear * e) {
    if (!e) return;
    for (int i = 0; i < EB_COUNT; ++i) {
        ore_free(e->buf[i].p);
        memset(&e->buf[i], 0, sizeof(e->buf[i]));
    }
    ore_free(e->fe_cache.p);
    memset(&e->fe_cache, 0, sizeof(e->fe_cache));
    e->fe_cache_samples = 0;
    e->fe_cache_T       = 0;
    e->fe_cache_hash    = 0;
    for (int t = 0; t < ORE_MAX_THREADS; ++t) {
        ear_thread * ts = &e->ts[t];
        ore_free(ts->f.p);
        ore_free(ts->tmp.p);
        ore_free(ts->act.p);
        ore_free(ts->scores.p);
        ore_free(ts->packed.p);
        memset(ts, 0, sizeof(*ts));
    }
    ore_qact_free(&e->q8k);
    ore_qact_free(&e->q80);
    ore_lock_trim(&e->lock);
    free(e->steps);
    e->steps = NULL;
    e->step_cap = e->step_count = 0;
    e->proj              = NULL;
    e->frames            = 0;
#if ORE_EAR_METAL
    ore_ear_metal_trim(e->metal);
#endif
}

void ore_ear_close(ore_ear * e) {
    if (!e) return;
    ore_ear_trim(e);
    ore_ear_set_vocabulary_weighted(e, NULL, 0);
#if ORE_EAR_METAL
    ore_ear_metal_close(e->metal);
#endif
    ore_lock_free(&e->lock);
    ore_pool_free(e->pool);
    free(e->text);
    free(e->words);
    free(e->word_chars);
    free(e);
}

ore_status ore_ear_set_speaker_cond(ore_ear * e, const float * emb256, const float * fddt_4xT, int T) {
    if (!e) return ORE_ERR_INVALID;
    // Whose part a step lies in is not for the weights: they know voiced as 0 and 1.
    return ore_lock_set_cond(&e->lock, emb256, fddt_4xT, T, 0, 1);
}

void ore_ear_set_abort(ore_ear * e, int (*callback)(void * user), void * user) {
    if (!e) return;
    e->abort_fn   = callback;
    e->abort_user = user;
}

void ore_ear_set_active_threads(ore_ear * e, int threads) {
    if (e && e->pool) ore_pool_set_active_threads(e->pool, threads);
}

void ore_ear_set_gpu_enabled(ore_ear * e, int enabled) {
    if (e) e->gpu_enabled = enabled != 0;
}

int ore_ear_uses_gpu(const ore_ear * e) { return e && e->metal && e->gpu_enabled; }

static int run_encoder(ore_ear * e, float * frames, int T, const float ** proj) {
#if ORE_EAR_METAL
    if (ore_ear_uses_gpu(e)) {
        const int rc = ore_ear_metal_encode(e, frames, T, proj);
        if (rc >= 0) return rc;
        if (ore_ear_stopped(e)) return 0;  // else this once on the processor
    }
#endif
    return encode(e, frames, T, proj);
}

ore_status ore_ear_run(ore_ear * e, const float * samples, int n_samples) {
    if (!e || n_samples < 0 || n_samples > EAR_MAX_SAMPLES || (!samples && n_samples > 0)) return ORE_ERR_INVALID;
    e->oom            = 0;
    e->proj           = NULL;
    e->frames         = 0;
    e->text_len       = 0;
    e->words_len      = 0;
    e->word_chars_len = 0;
    if (e->text) e->text[0] = 0;
    memset(&e->timings, 0, sizeof(e->timings));
    if (ore_ear_stopped(e)) return ORE_ERR_ABORTED;

    const double  t0     = ore_now_ms();
    float *       frames = NULL;
    const float * proj   = NULL;
    const int     T      = front_end(e, samples, n_samples, &frames);
    const double  t1     = ore_now_ms();
    e->timings.sound_ms  = t1 - t0;
    if (e->oom) return ORE_ERR_MEMORY;
    if (T == 0) return ORE_OK;
    if (ore_ear_stopped(e)) return ORE_ERR_ABORTED;
    if (!run_encoder(e, frames, T, &proj)) return e->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
    const double t2       = ore_now_ms();
    e->timings.encoder_ms = t2 - t1;
    e->proj               = proj;
    e->frames             = T;
    const int ok          = write_words(e, proj, T, n_samples) && (!e->vocabulary || apply_vocabulary(e));
    e->timings.words_ms   = ore_now_ms() - t2;
    if (ok) return ORE_OK;
    e->text_len       = 0;
    e->words_len      = 0;
    e->word_chars_len = 0;
    if (e->text) e->text[0] = 0;
    return e->oom ? ORE_ERR_MEMORY : ORE_ERR_ABORTED;
}

const char * ore_ear_text(const ore_ear * e) { return e && e->text ? e->text : ""; }

int ore_ear_word_count(const ore_ear * e) { return e ? e->words_len : 0; }

int ore_ear_word_at(const ore_ear * e, int index, ore_ear_word * out) {
    if (!e || !out || index < 0 || index >= e->words_len) return 0;
    const ear_word_item * it = &e->words[index];
    out->text                = e->word_chars + it->text_off;
    out->begin               = it->begin;
    out->end                 = it->end;
    out->certainty           = it->certainty;
    return 1;
}

void ore_ear_last_timings(const ore_ear * e, ore_ear_timings * out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    if (e) *out = e->timings;
}
