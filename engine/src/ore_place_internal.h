// ore_place_internal.h - internal helpers shared between ore_place.c and ore_whisper_owner.c.
#ifndef ORE_PLACE_INTERNAL_H
#define ORE_PLACE_INTERNAL_H

#include "ore_whisper_owner.h"
#include "ore_seat.h"
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define ORE_PLACE_RTF_BANDS 16

typedef struct {
    int   valid;
    float ild01_db;
    float ild02_db;
    float tdoa01_us;
    float tdoa02_us;
    float rtf_re[ORE_PLACE_RTF_BANDS][3];
    float rtf_im[ORE_PLACE_RTF_BANDS][3];
} ore_place_sref;

typedef struct {
    int   n_steps;
    int   q_steps;
    float quarter_dbfs;
    float voicing_ratio_db;
    float flatness;
    int   valid_3mic;
    float tdoa_dev_us;
    float coh_hi;
    float front_null_db;
} ore_place_signs;

// SHA-256 over arbitrary bytes (self-contained, no external deps).
void ore_place_sha256(const uint8_t * data, size_t len, uint8_t out[32]);

// Exact 45-tap Blackman 48 -> 16 kHz decimation (matches sim7.c decimate_ref_f).
void ore_place_decimate48(const float * x48, int n48, float * y16);

// App loudness raise (28x with soft tanh bend above 0.7; matches sim7.c raise_sample).
void ore_place_raise(const float * in, float * out, int n);

// Beamformer safety fallback (matches sim7.c give_way).
void ore_place_give_way(const float * beam, const float * first, float * out, int n);

// Reads learned spatial reference, lesson loudness (dBFS), and 257-bin seat vector
// from an initialized ore_place (returns 1 when valid / takes > 0, else 0).
int  ore_place_get_ref(const ore_place * p, ore_place_sref * out_ref, float * out_lesson_dbfs);
int  ore_place_get_how_heard(const ore_place * p, float out_how_heard[ORE_SEAT_BINS][6]);

// Single-take spatial reference (exact match to in/signs.c ore_signs_learn_ref).
void ore_place_learn_sref(const float * const raw48[3], int n48, ore_place_sref * out_ref);

// Acoustic + 3-mic spatial signs over PersonsQuarter (exact match to in/signs.c ore_signs_measure).
void ore_place_measure_signs(
    const float *           pcm16_mono,
    int                     n16,
    const float * const *   pcm48,
    int                     n48,
    const float *           rank_score,
    const float *           rel_energy,
    int                     n_steps,
    const ore_place_sref *  ref,
    ore_place_signs *       out);

// Principal eigenvector of a 3x3 Hermitian matrix (exposed for unit tests).
// h[0..2] = diag (r00,r11,r22), h[3..4] = r01 (re,im), h[5..6] = r02 (re,im), h[7..8] = r12 (re,im).
void ore_place_herm3_top_eigvec(const double h[9], double out_re[3], double out_im[3], double * out_eval);

#ifdef __cplusplus
}
#endif

#endif // ORE_PLACE_INTERNAL_H
