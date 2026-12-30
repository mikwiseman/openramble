// ore_longform.c - cutting a clip longer than the model's segment limit.
//
// Parakeet Ultra carries a small speech-detection head and a rule for long
// audio: find the pauses, cut at the last pause that keeps a piece under the
// limit (30 s), and recognize each piece as a clip of its own. This is a port
// of transcribe.cpp's segmenter (arch/parakeet/longform.cpp), which follows
// the model's reference implementation; the comparisons are in double
// precision and in the same order, so the cuts fall on the same samples.
#include "ore_internal.h"

typedef struct {
    double a, b;  // seconds
} region;

typedef struct {
    region * r;
    int      n, cap;
} regions;

static int regions_push(regions * rs, double a, double b) {
    if (rs->n == rs->cap) {
        const int cap = rs->cap ? rs->cap * 2 : 64;
        region *  nr  = (region *) realloc(rs->r, sizeof(region) * (size_t) cap);
        if (!nr) return 0;
        rs->r   = nr;
        rs->cap = cap;
    }
    rs->r[rs->n].a = a;
    rs->r[rs->n].b = b;
    ++rs->n;
    return 1;
}

// Nearest integer, ties to even: Python's round().
static int64_t round_half_even(double x) { return (int64_t) nearbyint(x); }

static int64_t samples_for(double seconds, int rate) { return round_half_even(seconds * (double) rate); }

// A pause source reports region edges on its own frame grid, so a gap of
// exactly min_pause comes out as a difference of two multiples of that frame;
// ties go to the pause.
static const double k_pause_epsilon   = 1e-6;
static const double k_boundary_window = 0.1;  // seconds
static const double k_min_tail        = 0.5;  // seconds
static const int    k_min_feature     = 320;  // samples too few to normalize

static int has_speech(const regions * rs, double seconds) {
    for (int i = 0; i < rs->n; ++i) {
        if (rs->r[i].b > 0.0 && rs->r[i].a < seconds) return 1;
    }
    return 0;
}

// Runs of frames at or above the threshold; gaps shorter than min_gap are
// bridged, then runs shorter than min_speech are dropped.
static int speech_regions(const struct ore_model * m, const float * probs, int n, double frame_seconds,
                          regions * out) {
    regions all       = { 0 };
    int     run_start = -1, ok = 1;
    for (int i = 0; i <= n && ok; ++i) {
        const int speaking = i < n && probs[i] >= m->vad_threshold;
        if (speaking && run_start < 0) {
            run_start = i;
        } else if (!speaking && run_start >= 0) {
            const double start = (double) run_start * frame_seconds;
            const double end   = (double) i * frame_seconds;
            if (all.n > 0 && start - all.r[all.n - 1].b < m->vad_min_gap) {
                all.r[all.n - 1].b = end;
            } else {
                ok = regions_push(&all, start, end);
            }
            run_start = -1;
        }
    }
    for (int i = 0; i < all.n && ok; ++i) {
        if (all.r[i].b - all.r[i].a >= m->vad_min_speech) ok = regions_push(out, all.r[i].a, all.r[i].b);
    }
    free(all.r);
    return ok;
}

static int cmp_region(const void * x, const void * y) {
    const region * a = (const region *) x, *b = (const region *) y;
    if (a->a != b->a) return a->a < b->a ? -1 : 1;
    if (a->b != b->b) return a->b < b->b ? -1 : 1;
    return 0;
}

// Gaps of at least min_pause before, between and after the speech.
static int pauses_from_speech(const struct ore_model * m, const regions * speech, double duration, regions * out) {
    const double least = m->seg_min_pause - k_pause_epsilon;
    regions      sorted = { 0 };
    int          ok     = 1;
    for (int i = 0; i < speech->n && ok; ++i) ok = regions_push(&sorted, speech->r[i].a, speech->r[i].b);
    if (ok && sorted.n > 1) qsort(sorted.r, (size_t) sorted.n, sizeof(region), cmp_region);
    double previous = 0.0;
    for (int i = 0; i < sorted.n && ok; ++i) {
        if (sorted.r[i].a - previous >= least) ok = regions_push(out, previous, sorted.r[i].a);
        if (sorted.r[i].b > previous) previous = sorted.r[i].b;
    }
    if (ok && duration - previous >= least) ok = regions_push(out, previous, duration);
    free(sorted.r);
    return ok;
}

// The last pause that lies wholly inside (min_segment, max_segment), else any
// pause whose middle does. Sets *found_pause = 1 when a genuine pause was found,
// or 0 when no pause exists in the window (requiring a valley cut + overlap).
static double next_cut(const struct ore_model * m, const regions * pauses, int * found_pause) {
    const region * last = NULL;
    for (int i = 0; i < pauses->n; ++i) {
        if (pauses->r[i].a >= m->seg_min && pauses->r[i].b <= m->seg_max) last = &pauses->r[i];
    }
    if (!last) {
        for (int i = 0; i < pauses->n; ++i) {
            const double mid = (pauses->r[i].a + pauses->r[i].b) / 2;
            if (m->seg_min <= mid && mid <= m->seg_max) last = &pauses->r[i];
        }
    }
    if (!last) {
        if (found_pause) *found_pause = 0;
        return m->seg_max;
    }
    if (found_pause) *found_pause = 1;
    return (last->a + last->b) / 2;
}

// When continuous speech or loud café music prevents any VAD pause, find the
// lowest-energy / lowest-VAD valley inside [18 s, 28 s] (clamped to the model's
// segment bounds) so adjacent segments can overlap by 2.0 s (+-1.0 s) without
// exceeding seg_max (30 s) or hard-chopping mid-word at 30.000 s.
static double valley_cut(struct ore_session * s, const float * pcm, int64_t consumed, int64_t avail) {
    const struct ore_model * m    = s->m;
    const int                sr   = m->mel.sample_rate;
    const double             rate = (double) sr;
    double                   lo_s = 18.0;
    double                   hi_s = 28.0;
    if (hi_s > m->seg_max - 2.0) hi_s = m->seg_max - 2.0;
    if (hi_s < m->seg_min || hi_s <= 0.0) hi_s = m->seg_max;
    if (lo_s < m->seg_min) lo_s = m->seg_min;
    if (lo_s <= 0.0) lo_s = hi_s;
    if (lo_s > hi_s) lo_s = hi_s;

    const int64_t scan_len = avail < samples_for(hi_s + 1.0, sr) ? avail : samples_for(hi_s + 1.0, sr);
    if (scan_len < k_min_feature) return hi_s;
    const float * probs = NULL;
    int           n     = 0;
    if (!ore_speech_probs(s, pcm + consumed, (int) scan_len, &probs, &n) || n <= 0) return hi_s;

    const int    step_samps = 8 * m->mel.hop_length;
    const double frame_s    = (double) step_samps / rate;
    int          f_lo       = (int) floor(lo_s / frame_s);
    int          f_hi       = (int) ceil(hi_s / frame_s);
    if (f_lo < 0) f_lo = 0;
    if (f_hi >= n) f_hi = n - 1;
    if (f_lo > f_hi) return hi_s;

    float * rms = (float *) calloc((size_t) n, sizeof(float));
    if (!rms) return hi_s;
    float max_rms = 0.0f;
    for (int i = 0; i < n; ++i) {
        const int64_t s0 = (int64_t) i * step_samps;
        int64_t       s1 = s0 + step_samps;
        if (s1 > scan_len) s1 = scan_len;
        if (s1 > s0) {
            double sq = 0.0;
            for (int64_t k = s0; k < s1; ++k) {
                const double v = (double) pcm[consumed + k];
                sq += v * v;
            }
            rms[i] = sqrtf((float) (sq / (double) (s1 - s0)));
            if (i >= f_lo && i <= f_hi && rms[i] > max_rms) max_rms = rms[i];
        }
    }
    const float inv_rms = max_rms > 1e-6f ? (1.0f / max_rms) : 0.0f;

    int    best_i     = f_hi;
    double best_score = 1e30;
    for (int i = f_lo; i <= f_hi; ++i) {
        const int    il   = i > 0 ? i - 1 : i;
        const int    ir   = i + 1 < n ? i + 1 : i;
        const double vad3 = ((double) probs[il] + (double) probs[i] + (double) probs[ir]) / 3.0;
        const double rms3 = ((double) rms[il] + (double) rms[i] + (double) rms[ir]) * (double) inv_rms / 3.0;
        const double sc   = vad3 + 0.35 * rms3;
        if (sc < best_score) {
            best_score = sc;
            best_i     = i;
        }
    }
    free(rms);
    double cut_s = ((double) best_i + 0.5) * frame_s;
    if (cut_s < lo_s) cut_s = lo_s;
    if (cut_s > hi_s) cut_s = hi_s;
    return cut_s;
}

int ore_needs_segments(const struct ore_model * m, int64_t n_samples) {
    return m->has_vad && n_samples > samples_for(m->seg_max, m->mel.sample_rate);
}

// Speech in [start, start + len) of the clip, in seconds from `start`.
// Returns 1, or 0 on failure (out of memory or aborted).
static int speech_in(struct ore_session * s, const float * pcm, int64_t start, int64_t len, regions * out) {
    const struct ore_model * m        = s->m;
    const double             rate     = (double) m->mel.sample_rate;
    const double             duration = (double) len / rate;
    out->n                            = 0;
    if (len < k_min_feature) return regions_push(out, 0.0, duration);
    if (s->abort_fn && s->abort_fn(s->abort_user)) return 0;
    const float * probs = NULL;
    int           n     = 0;
    if (!ore_speech_probs(s, pcm + start, (int) len, &probs, &n)) return 0;
    const double frame_seconds = (double) m->mel.hop_length / rate * 8.0;
    regions      found         = { 0 };
    int          ok            = speech_regions(m, probs, n, frame_seconds, &found);
    for (int i = 0; i < found.n && ok; ++i) {
        ok = regions_push(out, found.r[i].a, found.r[i].b < duration ? found.r[i].b : duration);
    }
    free(found.r);
    return ok;
}

static int segment_push(ore_segment ** out, int * n, int * cap, int64_t start, int64_t len, int64_t core_start,
                        int64_t core_end) {
    if (*n == *cap) {
        const int     c  = *cap ? *cap * 2 : 16;
        ore_segment * ns = (ore_segment *) realloc(*out, sizeof(ore_segment) * (size_t) c);
        if (!ns) return 0;
        *out = ns;
        *cap = c;
    }
    (*out)[*n].start      = start;
    (*out)[*n].n_samples  = len;
    (*out)[*n].core_start = core_start;
    (*out)[*n].core_end   = core_end;
    ++*n;
    return 1;
}

int ore_segments(struct ore_session * s, const float * pcm, int64_t n_samples, ore_segment ** out, int * n_out) {
    const struct ore_model * m    = s->m;
    const int                sr   = m->mel.sample_rate;
    const double             rate = (double) sr;
    *out                          = NULL;
    *n_out                        = 0;
    int     cap = 0, ok = 1;
    regions carried = { 0 }, block = { 0 }, pauses = { 0 }, alone = { 0 };

    const int64_t cap_samples  = samples_for(m->seg_max, sr);
    const int64_t max_block    = samples_for(m->seg_scan_block, sr);
    const int64_t overlap_half = samples_for(1.0, sr);  // +-1.0 s -> 2.0 s total overlap on forced cuts
    int64_t       window       = samples_for(k_boundary_window, sr);
    if (window < 4) window = 4;
    int64_t min_tail = samples_for(k_min_tail, sr);
    if (min_tail < window) min_tail = window;

    // The carry is [consumed, consumed + carry_len) of the clip; the carried
    // regions are relative to its start.
    int64_t consumed = 0, carry_len = 0, block_start = 0, emitted = 0;
    int     cuts = 0, prev_forced = 0;
    while (ok && emitted < n_samples) {
        // The audio is scanned in blocks; a block is shortened only so that
        // the one after it is not too short to judge.
        const int64_t remaining = n_samples - emitted;
        int64_t       block_len = remaining;
        if (remaining > max_block) block_len = max_block < remaining - min_tail ? max_block : remaining - min_tail;
        emitted += block_len;

        const double offset = (double) carry_len / rate;
        ok                  = speech_in(s, pcm, block_start, block_len, &block);
        for (int i = 0; i < block.n && ok; ++i) ok = regions_push(&carried, block.r[i].a + offset, block.r[i].b + offset);
        carry_len += block_len;
        block_start += block_len;

        while (ok && carry_len > cap_samples) {
            pauses.n        = 0;
            ok              = pauses_from_speech(m, &carried, (double) carry_len / rate, &pauses);
            if (!ok) break;
            int    found_pause = 0;
            double cut         = next_cut(m, &pauses, &found_pause);
            int    this_forced = !found_pause;
            if (this_forced) {
                cut = valley_cut(s, pcm, consumed, n_samples - consumed);
            }
            int64_t       index   = round_half_even(cut * rate);
            if (index <= 0) index = cap_samples > 0 ? cap_samples : 1;
            if (index > carry_len) index = carry_len;
            const double  seconds = (double) index / rate;
            int           keep    = has_speech(&carried, seconds);
            if (!keep) {
                // Speech judged over a whole block is judged against
                // everything else in it: speech much quieter than a neighbour
                // can score as silence there and as speech by itself. So a
                // piece is asked about on its own before it is dropped.
                ok   = speech_in(s, pcm, consumed, index, &alone);
                keep = ok && has_speech(&alone, (double) index / rate);
            }
            if (ok && keep) {
                const int64_t core_a = consumed;
                const int64_t core_b = consumed + index;
                int64_t       seg_a  = prev_forced ? (core_a > overlap_half ? core_a - overlap_half : 0) : core_a;
                int64_t       seg_b  = this_forced ? (core_b + overlap_half < n_samples ? core_b + overlap_half : n_samples)
                                                   : core_b;
                // Left context from a forced cut must never push this
                // segment's last words past the model limit. The next
                // segment only owns samples starting at core_b.
                if (core_b - seg_a > cap_samples) seg_a = core_b - cap_samples;
                if (seg_b - seg_a > cap_samples) seg_b = seg_a + cap_samples;
                ok = segment_push(out, n_out, &cap, seg_a, seg_b - seg_a, core_a, core_b);
            }
            prev_forced = this_forced;
            consumed += index;
            carry_len -= index;
            ++cuts;
            int kept = 0;
            for (int i = 0; i < carried.n; ++i) {
                if (carried.r[i].b > seconds) {
                    const double a      = carried.r[i].a - seconds;
                    carried.r[kept].a   = a > 0.0 ? a : 0.0;
                    carried.r[kept++].b = carried.r[i].b - seconds;
                }
            }
            carried.n = kept;
        }
    }
    // What is left after the last cut is dropped when it is too short to
    // normalize or holds no speech.
    if (ok) {
        int keep = 1;
        if (cuts > 0) {
            if (carry_len < k_min_feature) {
                keep = 0;
            } else if (!has_speech(&carried, (double) carry_len / rate)) {
                ok   = speech_in(s, pcm, consumed, carry_len, &alone);
                keep = ok && has_speech(&alone, (double) carry_len / rate);
            }
        }
        if (ok && keep) {
            const int64_t core_a = consumed;
            const int64_t core_b = consumed + carry_len;
            int64_t       seg_a  = prev_forced ? (core_a > overlap_half ? core_a - overlap_half : 0) : core_a;
            if (core_b - seg_a > cap_samples) seg_a = core_b - cap_samples;
            ok = segment_push(out, n_out, &cap, seg_a, core_b - seg_a, core_a, core_b);
        }
    }
    free(carried.r);
    free(block.r);
    free(pauses.r);
    free(alone.r);
    if (!ok) {
        free(*out);
        *out   = NULL;
        *n_out = 0;
    }
    return ok;
}
