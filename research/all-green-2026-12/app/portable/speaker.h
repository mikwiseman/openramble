#ifndef OPENRAMBLE_RESEARCH_SPEAKER_H
#define OPENRAMBLE_RESEARCH_SPEAKER_H

#include <stddef.h>
#include <stdint.h>

/* Research only. The caller must verify the SHA-256 of the immutable weight.bin
   from the pinned speaker manifest before use. This function checks structure,
   not provenance. No file I/O, model discovery, networking or retained data.

   One 16 kHz mono clip of 5600..160000 float samples, 1..6 pairs of [lo,hi)
   sample indices in that clip. Non-overlapping input and output buffers.
   Returns 1 with rows*256 normalized floats in out, 0 on any failure. Discard
   all output on failure. There is deliberately no substitute embedding. */
int or_speaker_validate(const unsigned char *verified, size_t byte_count);
int or_speaker_window(const unsigned char *verified, size_t byte_count,
                      const float *pcm, size_t samples,
                      const uint32_t *bounds, size_t rows, float *out);

/* Each row pools the union of its [lo,hi) pairs, excluding pauses while
   preserving the full input waveform for the acoustic model. */
typedef struct {
    const uint32_t *bounds;
    size_t pairs;
} or_speaker_mask;

int or_speaker_masks(const unsigned char *verified, size_t byte_count,
                     const float *pcm, size_t samples,
                     const or_speaker_mask *masks, size_t rows, float *out);

#endif
