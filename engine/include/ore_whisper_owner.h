/* The interface that the engine part (nx-owner) gives and the app part (nx-owner-app) uses. Agreed on 28 December 2026.
   Whoever finds it can't be kept writes that into RESULT.md and changes nothing here. */
#ifndef ORE_WHISPER_OWNER_H
#define ORE_WHISPER_OWNER_H
#include "ore.h"
#include "ore_speaker.h"
#ifdef __cplusplus
extern "C" {
#endif

/* ---- Where the owner's mouth is, for this MacBook's three microphones: numbers only, no sound, no voice. ---- */
#define ORE_PLACE_BYTES 65536               /* fixed size of the written form: version, checksum, numbers */
typedef struct ore_place ore_place;
ore_place * ore_place_open(void);                                /* empty, knows nothing */
ore_place * ore_place_read(const void * bytes, size_t n);        /* NULL when it isn't whole, of another version, or damaged */
void        ore_place_close(ore_place *);
/* One spoken take of the owner alone in a quiet room, three raw microphones, 48 kHz. All takes weigh the same; the newest 8 count. */
ore_status  ore_place_add(ore_place *, const float * const raw48[3], int n48);
int         ore_place_takes(const ore_place *);                  /* 0 to 8 */
ore_status  ore_place_write(const ore_place *, void * out /* ORE_PLACE_BYTES */);

/* ---- Is this whisper the owner's? ---- */
#define ORE_WHISPER_SOUND_MIC1    0         /* microphone 1 */
#define ORE_WHISPER_SOUND_JOINED  1         /* the three joined, the ordinary voice leads */
#define ORE_WHISPER_SOUND_JOINED2 2         /* the three joined, the whispered mark helps to lead */
#define ORE_WHISPER_SOUND_TRACK0  3
#define ORE_WHISPER_SOUND_TRACK1  4
#define ORE_WHISPER_SOUND_AIMED   5         /* aimed at the learned place; left out while the place is unknown */

typedef struct ore_whisper_owner ore_whisper_owner;
typedef struct {
    int   lands;                            /* 1: the owner's */
    float score;                            /* 0 to 1 */
    int   spoken;                           /* 1: this isn't a whisper, the ordinary way decides */
    float spoken_score;
    int   clearest;                         /* ORE_WHISPER_SOUND_... */
    float likeness, whisper_likeness, voice_likeness;
    float coh, front, tdoa_us, track_front;
    int   first_sample, n_samples;          /* the part that was judged, 16 kHz */
} ore_whisper_owner_answer;

/* bytes: whisper-owner.bin (correction, trees, lines, which sounds it was learned on). Read during the call only. */
ore_whisper_owner * ore_whisper_owner_open(const void * bytes, size_t n, const char ** error);
void                ore_whisper_owner_close(ore_whisper_owner *);

/* raw48: three raw microphones, 48 kHz, as loud as macOS gives them. marks: the owner's ordinary voice, then his whisper.
   out_clearest (room for n48 / 3): the clearest sound, 16 kHz, as loud as the app makes a take (28 times, softly bent).
   ORE_ERR_INVALID without a learned place. One judge is used by one thread at a time. */
ore_status ore_whisper_owner_judge(ore_whisper_owner *, ore_speaker *, const float * const raw48[3], int n48,
                                   const float marks[2][256], const ore_place * place,
                                   float * out_clearest, ore_whisper_owner_answer * out,
                                   int (*stop)(void *), void * user);
#ifdef __cplusplus
}
#endif
#endif
