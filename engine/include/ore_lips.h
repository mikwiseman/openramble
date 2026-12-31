// ore_lips.h - FLARE visual lip reader on OpenRamble's engine kernels.
//
// Two ConvNeXt visual front ends look at 96 x 96 grey pictures of the face and
// the lips (center-cropped to 88 x 88, 25 pictures a second). A bidirectional
// Conformer encoder reads the full sequence, and an autoregressive Transformer
// decoder scores every next word piece.
//
// Compiled for every platform; called only by the Mac app when a developer
// supplies a local GGUF file of architecture "flare-lips". No weights are
// bundled, offered, or downloaded.
//
// Running in pieces:
// - The visual front end has a 5-frame temporal stem ([t-2..t+2]) and is
//   otherwise frame-independent. Calling ore_lips_begin / ore_lips_feed /
//   ore_lips_finish runs the ConvNeXt front ends incrementally as frames
//   arrive and produces bit-identical output to ore_lips_encode at once.
// - The Conformer encoder uses global bidirectional self-attention across
//   [0, T) and centered 15-tap temporal convolutions, so splitting the
//   Conformer across independent calls does not match running at once.
//
// A model is immutable and may be shared across threads. A session is used by
// one thread at a time.
#ifndef ORE_LIPS_H
#define ORE_LIPS_H

#ifndef ORE_H
#include "ore.h"
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ore_lips_model ore_lips_model;
typedef struct ore_lips       ore_lips;
// What a lesson learned about one person's lips (GGUF of architecture
// "flare-lips-learned", some 19 MB), worn over one certain reader.
typedef struct ore_lips_learned ore_lips_learned;

enum {
    ORE_LIPS_FRAME_SIZE = 96,   // input grey picture width and height in pixels
    ORE_LIPS_CROP_SIZE  = 88,   // inner crop read by the network ([4..92))
    ORE_LIPS_MAX_FRAMES = 1500, // 60 s at 25 fps
};

// Maps a local GGUF file of architecture "flare-lips" and validates every
// tensor's name, type, shape, and alignment. Returns NULL on failure; `error`
// (may be NULL) receives a short static description.
ore_lips_model * ore_lips_model_open(const char * path, const char ** error);
// Same for a GGUF image already in memory (caller retains ownership until close).
ore_lips_model * ore_lips_model_open_memory(const void * bytes, size_t size, const char ** error);
void             ore_lips_model_close(ore_lips_model * model);

// Faults every mapped weight page into memory before a take ends.
void ore_lips_model_read_ahead(const ore_lips_model * model);

int ore_lips_model_vocab(const ore_lips_model * model);
int ore_lips_model_dim(const ore_lips_model * model);

// Optional decoder dictionary and SentencePiece metadata embedded in the same
// GGUF file (packed from dict.wrd.txt and spm.model by pack.py).
// Returns 1 if decoder dictionary pieces are present in `model`, else 0.
int ore_lips_model_has_dict(const ore_lips_model * model);

// Copies decoder symbol `id` (0 <= id < vocab) as NUL-terminated UTF-8 into
// `out` when `out != NULL && out_cap > 0`. Returns the full byte length
// (excluding NUL), or -1 if absent or out of range.
int ore_lips_model_dict_piece(const ore_lips_model * model, int id, char * out, size_t out_cap);

typedef struct {
    int32_t count;                      // number of SentencePiece entries (0 when absent)
    int32_t model_type;                 // 1 = unigram, 2 = bpe
    int32_t unk_id;                     // unknown piece index in spm.model
    int32_t byte_fallback;              // 0 or 1
    int32_t add_dummy_prefix;           // 0 or 1
    int32_t remove_extra_whitespaces;   // 0 or 1
    int32_t escape_whitespaces;         // 0 or 1
    int32_t treat_whitespace_as_suffix; // 0 or 1
    char    normalizer_name[64];        // NUL-terminated normalizer name (e.g. "nmt_nfkc")
} ore_lips_spm_info;

// Fills `out` with embedded SentencePiece settings (`count == 0` when absent).
ore_status ore_lips_model_spm_info(const ore_lips_model * model, ore_lips_spm_info * out);

// Copies SentencePiece piece `index` (0 <= index < count) as NUL-terminated
// UTF-8 into `out` when `out != NULL && out_cap > 0`, and optionally stores its
// score and piece type (1=NORMAL, 2=UNKNOWN, 3=CONTROL, 4=USER_DEFINED,
// 5=UNUSED, 6=BYTE). Returns the full byte length (excluding NUL), or -1.
int ore_lips_model_spm_piece(
    const ore_lips_model * model,
    int                    index,
    char *                 out,
    size_t                 out_cap,
    float *                out_score,
    uint32_t *             out_type);

// Opens one session. `threads` counts the caller; 0 picks a default. On Apple
// silicon Macs the visual front end runs on Metal with automatic CPU fallback.
// Returns NULL when out of memory or `model` is NULL.
ore_lips * ore_lips_open(const ore_lips_model * model, int threads);
void       ore_lips_close(ore_lips * lips);

// Releases temporary buffers and decoder nodes; the mapped model stays open.
void ore_lips_trim(ore_lips * lips);

// Asked between stages; nonzero stops encoding and returns ORE_ERR_ABORTED.
void ore_lips_set_abort(ore_lips * lips, int (*callback)(void * user), void * user);
void ore_lips_set_gpu_enabled(ore_lips * lips, int enabled);
int  ore_lips_uses_gpu(const ore_lips * lips);

// Encodes `n_frames` aligned 96 x 96 grey frames of `lip` and `face` at once
// and precomputes the decoder's cross-attention keys and values. `out_enc`
// (may be NULL) receives [n_frames][dim] encoder floats.
ore_status ore_lips_encode(ore_lips * lips, const uint8_t * lip, const uint8_t * face, int n_frames, float * out_enc);

// Incremental front-end feeding: begin -> one or more feed calls -> finish.
// Produces bit-identical encoder output to ore_lips_encode at once while
// running the ConvNeXt front ends as pictures arrive during recording.
ore_status ore_lips_begin(ore_lips * lips);
ore_status ore_lips_feed(ore_lips * lips, const uint8_t * lip, const uint8_t * face, int n_frames);
ore_status ore_lips_finish(ore_lips * lips, float * out_enc);

// Encoded frame count and pointer to [frames][dim] encoder output (valid until
// the next encode/begin/trim/close).
int           ore_lips_frames(const ore_lips * lips);
const float * ore_lips_enc(const ore_lips * lips);

// Advances the decoder tree by one token after `parent` (-1 for the root step,
// typically token 2). Writes `vocab` log-probabilities to `logp` and stores the
// new node id in `*out_node` (when non-NULL).
ore_status ore_lips_next(ore_lips * lips, int parent, int token, float * logp, int * out_node);

// The same for `count` sentences at once, bit for bit what `count` calls of
// ore_lips_next give, for about the price of one up to 16: the weights go
// through memory once. A parent may be a node of this same call that stands
// before it (they are numbered on from ore_lips_next_node), so a sentence that
// is known already is told in one call. `logp` takes [count][vocab], `nodes`
// (may be NULL) [count]. After any error no node was added.
#define ORE_LIPS_MAX_NEXT 256
ore_status ore_lips_next_many(ore_lips * lips, int count, const int * parents, const int * tokens, float * logp,
                              int * nodes);
// The number that the next node gets.
int        ore_lips_next_node(const ore_lips * lips);

// ---- one person's own lips -------------------------------------------------
//
// A lesson changes no weight of the reader. It learns a scale and a shift for
// every norm of the Conformer and the decoder and a narrow pair of layers beside
// every matrix of the Conformer. The eyes stay as they are, so what they gave for
// a film (ore_lips_rows) is all that a lesson needs of it, and a part can be put
// on and taken off between two takes without reading anything again.

// Which reader this is: a number over its norms and its word table. A part
// belongs to the reader it was learned on and is refused by every other.
uint64_t ore_lips_model_mark(const ore_lips_model * model);

// Opens a part for `model`, which has to stay open longer than the part. NULL if
// the file is broken, belongs to another reader or holds a number that is none.
ore_lips_learned * ore_lips_learned_open(const ore_lips_model * model, const char * path, const char ** error);
ore_lips_learned * ore_lips_learned_open_memory(const ore_lips_model * model, const void * bytes, size_t size,
                                                const char ** error);
void               ore_lips_learned_close(ore_lips_learned * learned);

// Puts a part on, or takes it off (NULL). What was encoded before is forgotten;
// pictures that are being fed stay. A part must be taken off before it is closed.
// ORE_ERR_INVALID if it was opened for another model.
ore_status ore_lips_wear(ore_lips * lips, const ore_lips_learned * learned);
int        ore_lips_wears(const ore_lips * lips);

// What the eyes gave for the encoded film, [frames][dim], the same with a part
// and without. NULL if nothing is encoded. Valid until the next encode, begin,
// trim or close. No picture can be made of it again, but it is one person's face
// at work: whoever keeps it keeps it like the voice.
const float * ore_lips_rows(const ore_lips * lips);
// Ends the feeding of a film that is too long to be read at once: only the eyes
// look at the rest, and [frames][dim] of their numbers go to `out_rows`, which has
// room for `room` frames. Nothing is encoded. ore_lips_encode_rows then reads one
// stretch of them after another.
ore_status    ore_lips_finish_rows(ore_lips * lips, float * out_rows, int room);
// Encodes a film from what the eyes gave for it instead of from its pictures.
ore_status    ore_lips_encode_rows(ore_lips * lips, const float * rows, int n_frames, float * out_enc);

// ---- a reader that also hears ----------------------------------------------
//
// A file may bring six more layers' numbers ("ear.norm", "ear.two", "ear.into",
// "ear.tail"). Such a reader was taught with what the recognizer's encoder made
// of the same take beside the pictures, one row for two pictures (80 ms). The
// rows go through a norm and a matrix to one row for each picture, and are added
// before the Conformer and once more after it. A file without these layers reads
// as before, and so does one with them while nothing is handed over.

// How many numbers a row of hearing has for this reader. 0: it can't hear.
int ore_lips_model_ear_dim(const ore_lips_model * model);

// Hands over [n_rows][dim], for every encoding from now on until NULL takes it
// back. The rows are copied. What was encoded before stays, and pictures that are
// being fed stay too, so it may be called at any time before ore_lips_finish.
// Pictures after the last row are read as if nothing was heard there; rows after
// the last picture are left out. ore_lips_trim forgets the rows.
// ORE_ERR_INVALID if the reader can't hear or `dim` is another.
ore_status ore_lips_set_ear(ore_lips * lips, const float * rows, int n_rows, int dim);

// Encodes `n_frames` as if the eyes were closed: what is left is the hearing, or,
// without it, what the reader would write about nothing. Whoever wants both looks
// at one take opens two sessions of one model. Ends a stream that is being fed.
ore_status ore_lips_encode_shut(ore_lips * lips, int n_frames, float * out_enc);

// Writes one sentence from two looks at the same take, `open` read with open eyes
// and `shut` with closed ones. Each next piece's log chances are joined, `weight`
// of the open eyes and the rest of the closed ones, and made chances again; the
// search follows `beam` (1 to 16) sentences and takes the ended one that is surest
// for each of its pieces. `shut` NULL: the open eyes alone. `tokens` has room for
// ORE_LIPS_MAX_WRITTEN; the end piece isn't among them. `*out_sure` (may be NULL)
// receives the log chance of the whole sentence with its end, -INFINITY and
// `*out_n` 0 if none came to an end. Pieces 0 begin, 1 nothing, 2 end, 3 unknown.
enum { ORE_LIPS_MAX_WRITTEN = 110 };
ore_status ore_lips_two_write(ore_lips * open, ore_lips * shut, float weight, int beam, int * tokens, int * out_n,
                              float * out_sure);

// How sure the same two looks are of a sentence that is known already: the log
// chance of its `n` pieces and the end after them. n is at most ORE_LIPS_MAX_NEXT - 1.
ore_status ore_lips_two_sure(ore_lips * open, ore_lips * shut, float weight, const int * tokens, int n, float * out_sure);

typedef struct {
    double frontend_ms;  // ConvNeXt visual front ends (face + lip) and join
    double encoder_ms;   // Conformer encoder and cross-attention K/V
    double decoder_ms;   // cumulative time spent in ore_lips_next
} ore_lips_timings;

void ore_lips_last_timings(const ore_lips * lips, ore_lips_timings * out);

#ifdef __cplusplus
}
#endif
#endif  // ORE_LIPS_H
