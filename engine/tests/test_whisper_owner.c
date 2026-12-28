// test_whisper_owner.c - Unit, edge-case, concurrency, and 24-take parity tests
// for ore_whisper_owner.h/.c.
//
// Usage:
//   test_whisper_owner <whisper-owner.bin> [speaker-weight.bin] [in/parity]
#define _POSIX_C_SOURCE 200809L
#include "ore_whisper_owner.h"
#include "ore_place_internal.h"

#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern ore_speaker * ore_speaker_test_synthetic_open(int threads);

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static int g_checks = 0;
static int g_fails  = 0;

#define CHECK(cond, ...)                                           \
    do {                                                           \
        ++g_checks;                                                \
        if (!(cond)) {                                             \
            fprintf(stderr, "FAIL [%s:%d]: ", __FILE__, __LINE__); \
            fprintf(stderr, __VA_ARGS__);                          \
            fprintf(stderr, "\n");                                 \
            ++g_fails;                                             \
        }                                                          \
    } while (0)

static uint8_t * read_file_all(const char * path, size_t * out_n) {
    FILE * fp = fopen(path, "rb");
    if (!fp) return NULL;
    fseek(fp, 0, SEEK_END);
    long sz = ftell(fp);
    fseek(fp, 0, SEEK_SET);
    if (sz <= 0) { fclose(fp); return NULL; }
    uint8_t * b = (uint8_t *) malloc((size_t) sz);
    if (!b || fread(b, 1, (size_t) sz, fp) != (size_t) sz) { free(b); fclose(fp); return NULL; }
    fclose(fp);
    *out_n = (size_t) sz;
    return b;
}

static int read_wav3(const char * path, float * out[3], int * out_n) {
    FILE * fp = fopen(path, "rb");
    if (!fp) return 0;
    uint8_t hdr[12];
    if (fread(hdr, 1, 12, fp) != 12) { fclose(fp); return 0; }
    uint32_t db = 0;
    while (!feof(fp)) {
        uint8_t ch[8];
        if (fread(ch, 1, 8, fp) != 8) break;
        uint32_t sz = (uint32_t) ch[4] | ((uint32_t) ch[5] << 8) | ((uint32_t) ch[6] << 16) | ((uint32_t) ch[7] << 24);
        if (memcmp(ch, "data", 4) == 0) { db = sz; break; }
        fseek(fp, (long) (sz + (sz & 1u)), SEEK_CUR);
    }
    if (db < 6) { fclose(fp); return 0; }
    int n = (int) (db / 6);
    int16_t * raw = (int16_t *) malloc(db);
    if (!raw || fread(raw, 1, db, fp) != db) { free(raw); fclose(fp); return 0; }
    fclose(fp);
    for (int c = 0; c < 3; ++c) out[c] = (float *) malloc((size_t) n * sizeof(float));
    for (int i = 0; i < n; ++i)
        for (int c = 0; c < 3; ++c) out[c][i] = (float) raw[i * 3 + c] / 32768.0f;
    free(raw);
    *out_n = n;
    return 1;
}

static void make_3mic_48k(float * ch[3], int n48, float f0, float amp, uint32_t seed) {
    uint32_t st = seed;
    for (int i = 0; i < n48; ++i) {
        const float t   = (float) i / 48000.0f;
        const float env = (i >= n48 / 8 && i < 7 * n48 / 8) ? (0.55f + 0.45f * sinf(14.0f * t)) : 0.01f;
        st              = st * 1664525u + 1013904223u;
        const float rnd = ((float) (int32_t) (st >> 8) / 8388608.0f) - 1.0f;
        ch[0][i]        = amp * env * (0.6f * sinf(2.0f * (float) M_PI * f0 * t) +
                                       0.3f * sinf(4.0f * (float) M_PI * f0 * t) + 0.25f * rnd);
    }
    for (int i = 0; i < n48; ++i) {
        ch[1][i] = (i >= 1) ? 0.88f * ch[0][i - 1] : 0.0f;
        ch[2][i] = (i >= 2) ? 0.94f * ch[0][i - 2] : 0.0f;
    }
}

static int stop_soon(void * u) { return --(*(int *) u) == 0; }

static int answer_finite(const ore_whisper_owner_answer * a) {
    return isfinite(a->score) && isfinite(a->spoken_score) && isfinite(a->likeness) &&
           isfinite(a->whisper_likeness) && isfinite(a->voice_likeness) &&
           isfinite(a->coh) && isfinite(a->front) && isfinite(a->tdoa_us) && isfinite(a->track_front) &&
           a->score >= 0.0f && a->score <= 1.0f && a->spoken_score >= 0.0f && a->spoken_score <= 1.0f;
}

typedef struct {
    const uint8_t *            bin;
    size_t                     bin_n;
    const float * const *      raw48;
    int                        n48;
    float                      marks[2][256];
    const ore_place *          place;
    ore_whisper_owner_answer   ans;
    float *                    clearest;
    ore_status                 st;
    const char *               weight_path;
} thread_job;

static void * worker_fn(void * arg) {
    thread_job * jb = (thread_job *) arg;
    ore_whisper_owner * j = ore_whisper_owner_open(jb->bin, jb->bin_n, NULL);
    ore_speaker * spk = jb->weight_path ? ore_speaker_open(jb->weight_path, 1, NULL)
                                        : ore_speaker_test_synthetic_open(1);
    if (!j || !spk) {
        jb->st = ORE_ERR_MEMORY;
        ore_whisper_owner_close(j);
        ore_speaker_close(spk);
        return NULL;
    }
    ore_speaker_set_gpu_enabled(spk, 0);
    jb->st = ore_whisper_owner_judge(j, spk, jb->raw48, jb->n48, jb->marks, jb->place,
                                     jb->clearest, &jb->ans, NULL, NULL);
    ore_whisper_owner_close(j);
    ore_speaker_close(spk);
    return NULL;
}

int main(int argc, char ** argv) {
    if (argc < 2) {
        fprintf(stderr, "Usage: %s <whisper-owner.bin> [speaker-weight.bin] [in/parity]\n", argv[0]);
        return 1;
    }
    size_t bin_n = 0;
    uint8_t * bin = read_file_all(argv[1], &bin_n);
    CHECK(bin != NULL && bin_n > 64, "load %s", argv[1]);
    if (!bin) return 1;

    // 1. Broken file checks
    const char * err = NULL;
    CHECK(ore_whisper_owner_open(NULL, bin_n, &err) == NULL && err != NULL, "open NULL");
    CHECK(ore_whisper_owner_open(bin, 0, &err) == NULL, "open 0 bytes");
    CHECK(ore_whisper_owner_open(bin, 32, &err) == NULL, "open truncated hdr");
    CHECK(ore_whisper_owner_open(bin, bin_n - 1, &err) == NULL, "open truncated body");

    uint8_t * bad = (uint8_t *) malloc(bin_n);
    memcpy(bad, bin, bin_n);
    bad[0] ^= 0xFF;
    CHECK(ore_whisper_owner_open(bad, bin_n, &err) == NULL, "bad magic");
    bad[0] ^= 0xFF;
    bad[8] ^= 0x01; // version
    CHECK(ore_whisper_owner_open(bad, bin_n, &err) == NULL, "bad version");
    bad[8] ^= 0x01;
    bad[100] ^= 0x80; // payload flip -> SHA-256 mismatch
    CHECK(ore_whisper_owner_open(bad, bin_n, &err) == NULL, "bad sha256");
    bad[100] ^= 0x80;
    bad[16] = 0; // sound_mask == 0
    CHECK(ore_whisper_owner_open(bad, bin_n, &err) == NULL, "zero sound_mask");
    free(bad);

    // 2. Open valid bin and immediately free caller copy ("Read during the call only")
    uint8_t * tmp_bin = (uint8_t *) malloc(bin_n);
    memcpy(tmp_bin, bin, bin_n);
    ore_whisper_owner * judge = ore_whisper_owner_open(tmp_bin, bin_n, &err);
    memset(tmp_bin, 0xA5, bin_n);
    free(tmp_bin);
    CHECK(judge != NULL, "valid open failed: %s", err ? err : "?");

    ore_speaker * spk = (argc >= 3 && argv[2][0]) ? ore_speaker_open(argv[2], 2, &err)
                                                  : ore_speaker_test_synthetic_open(2);
    CHECK(spk != NULL, "speaker open");
    ore_speaker_set_gpu_enabled(spk, 0);

    // Build synthetic 2s take + lesson + marks
    enum { N48 = 48000 * 2, N16 = N48 / 3 };
    float * raw[3], * les[3];
    for (int c = 0; c < 3; ++c) {
        raw[c] = (float *) malloc(N48 * sizeof(float));
        les[c] = (float *) malloc(N48 * sizeof(float));
    }
    make_3mic_48k(les, N48, 160.0f, 0.008f, 0x111u);
    make_3mic_48k(raw, N48, 165.0f, 0.003f, 0x222u);
    const float * craw[3] = { raw[0], raw[1], raw[2] };
    const float * cles[3] = { les[0], les[1], les[2] };

    float marks[2][256];
    float * tmp16 = (float *) malloc(N16 * sizeof(float));
    float * tmpr  = (float *) malloc(N16 * sizeof(float));
    ore_place_decimate48(les[0], N48, tmp16); ore_place_raise(tmp16, tmpr, N16);
    CHECK(ore_speaker_embed(spk, tmpr, N16, 0, marks[0]) == ORE_OK, "embed m0");
    ore_place_decimate48(raw[0], N48, tmp16); ore_place_raise(tmp16, tmpr, N16);
    CHECK(ore_speaker_embed(spk, tmpr, N16, 0, marks[1]) == ORE_OK, "embed m1");

    ore_place * empty_place = ore_place_open();
    ore_place * place = ore_place_open();
    CHECK(ore_place_add(place, cles, N48) == ORE_OK, "place add");

    float * out_clr = (float *) malloc(N16 * sizeof(float));
    ore_whisper_owner_answer ans;

    // 3. Unlearned place rejected
    CHECK(ore_whisper_owner_judge(judge, spk, craw, N48, marks, empty_place, out_clr, &ans, NULL, NULL) == ORE_ERR_INVALID,
          "empty place must fail");
    CHECK(ore_whisper_owner_judge(judge, spk, craw, N48, marks, NULL, out_clr, &ans, NULL, NULL) == ORE_ERR_INVALID,
          "NULL place must fail");

    // 4. 0 samples
    CHECK(ore_whisper_owner_judge(judge, spk, craw, 0, marks, place, out_clr, &ans, NULL, NULL) == ORE_OK, "0 samples");
    CHECK(ans.lands == 0 && ans.n_samples == 0 && ans.first_sample == 0 && answer_finite(&ans), "0 samples answer");

    // 5. Silence
    float * zbuf[3];
    for (int c = 0; c < 3; ++c) zbuf[c] = (float *) calloc(N48, sizeof(float));
    const float * cz[3] = { zbuf[0], zbuf[1], zbuf[2] };
    memset(out_clr, 0x55, N16 * sizeof(float));
    CHECK(ore_whisper_owner_judge(judge, spk, cz, N48, marks, place, out_clr, &ans, NULL, NULL) == ORE_OK, "silence");
    CHECK(ans.lands == 0 && ans.score == 0.0f && answer_finite(&ans), "silence answer");
    float zsum = 0.0f;
    for (int i = 0; i < N16; ++i) zsum += fabsf(out_clr[i]);
    CHECK(zsum == 0.0f, "silence out_clearest nonzero");
    for (int c = 0; c < 3; ++c) free(zbuf[c]);

    // 6. 0.3s take (14400 samples @ 48 kHz = 4800 @ 16 kHz)
    CHECK(ore_whisper_owner_judge(judge, spk, craw, 14400, marks, place, out_clr, &ans, NULL, NULL) == ORE_OK, "0.3s take");
    CHECK(ans.first_sample == 0 && ans.n_samples == 4800 && answer_finite(&ans), "0.3s answer");

    // 7. One microphone dead
    float * edge[3];
    for (int c = 0; c < 3; ++c) { edge[c] = (float *) malloc(N48 * sizeof(float)); memcpy(edge[c], raw[c], N48 * sizeof(float)); }
    memset(edge[1], 0, N48 * sizeof(float));
    const float * cedge[3] = { edge[0], edge[1], edge[2] };
    CHECK(ore_whisper_owner_judge(judge, spk, cedge, N48, marks, place, out_clr, &ans, NULL, NULL) == ORE_OK, "dead mic");
    CHECK(answer_finite(&ans), "dead mic finite");
    int clr_ok = 1;
    for (int i = 0; i < N16; ++i) if (!isfinite(out_clr[i])) clr_ok = 0;
    CHECK(clr_ok, "dead mic out_clearest finite");

    // 8. Two identical microphones
    memcpy(edge[1], edge[0], N48 * sizeof(float));
    CHECK(ore_whisper_owner_judge(judge, spk, cedge, N48, marks, place, out_clr, &ans, NULL, NULL) == ORE_OK, "identical mics");
    CHECK(answer_finite(&ans), "identical mics finite");
    clr_ok = 1;
    for (int i = 0; i < N16; ++i) if (!isfinite(out_clr[i])) clr_ok = 0;
    CHECK(clr_ok, "identical mics out_clearest finite");

    // 9. NaN in audio and in marks
    edge[2][1234] = NAN;
    CHECK(ore_whisper_owner_judge(judge, spk, cedge, N48, marks, place, out_clr, &ans, NULL, NULL) == ORE_ERR_INVALID, "NaN audio");
    float bad_marks[2][256];
    memcpy(bad_marks, marks, sizeof(bad_marks));
    bad_marks[1][7] = NAN;
    CHECK(ore_whisper_owner_judge(judge, spk, craw, N48, bad_marks, place, out_clr, &ans, NULL, NULL) == ORE_ERR_INVALID, "NaN mark");
    for (int c = 0; c < 3; ++c) free(edge[c]);

    // 10. Abort callback
    {
        int polls = 4;
        CHECK(ore_whisper_owner_judge(judge, spk, craw, N48, marks, place, out_clr, &ans, stop_soon, &polls) == ORE_ERR_ABORTED,
              "abort callback");
        CHECK(ore_whisper_owner_judge(judge, spk, craw, N48, marks, place, out_clr, &ans, NULL, NULL) == ORE_OK,
              "recovery after abort");
    }

    // 11. Take > 30 s (36 s: quiet first 6 s, loud speech at 6..36 s -> loudest 30 s window starts near 6 s)
    {
        const int n48_long = 36 * 48000, n16_long = 36 * 16000;
        float * lch[3];
        for (int c = 0; c < 3; ++c) lch[c] = (float *) calloc((size_t) n48_long, sizeof(float));
        // Put quiet noise in 0..6s, loud speech in 6..36s
        float * seg[3];
        for (int c = 0; c < 3; ++c) seg[c] = lch[c] + 6 * 48000;
        make_3mic_48k(seg, 30 * 48000, 175.0f, 0.005f, 0x999u);
        const float * clch[3] = { lch[0], lch[1], lch[2] };
        float * lclr = (float *) malloc((size_t) n16_long * sizeof(float));
        ore_whisper_owner_answer lans;
        CHECK(ore_whisper_owner_judge(judge, spk, clch, n48_long, marks, place, lclr, &lans, NULL, NULL) == ORE_OK,
              "36s take");
        CHECK(lans.n_samples == 30 * 16000 && lans.first_sample >= 5 * 16000 && lans.first_sample <= 6 * 16000,
              "36s loudest 30s window: first=%d n=%d", lans.first_sample, lans.n_samples);
        CHECK(answer_finite(&lans), "36s finite");
        for (int c = 0; c < 3; ++c) free(lch[c]);
        free(lclr);
    }

    // 12. Sound mask bit 5 (ORE_WHISPER_SOUND_AIMED) in bin activates ore_seat without new code
    {
        uint8_t * bin3f = (uint8_t *) malloc(bin_n);
        memcpy(bin3f, bin, bin_n);
        bin3f[16] = 0x3Fu; // tampering without updating SHA-256 must fail
        CHECK(ore_whisper_owner_open(bin3f, bin_n, &err) == NULL, "tampered sound_mask rejected");
        // Re-sign header[0..32] + payload[64..bin_n]
        uint8_t * msg = (uint8_t *) malloc(bin_n - 32u);
        memcpy(msg, bin3f, 32u);
        memcpy(msg + 32u, bin3f + 64u, bin_n - 64u);
        ore_place_sha256(msg, bin_n - 32u, bin3f + 32u);
        free(msg);
        ore_whisper_owner * j3f = ore_whisper_owner_open(bin3f, bin_n, &err);
        CHECK(j3f != NULL, "open mask=0x3F: %s", err ? err : "?");
        if (j3f) {
            ore_whisper_owner_answer a3f;
            CHECK(ore_whisper_owner_judge(j3f, spk, craw, N48, marks, place, out_clr, &a3f, NULL, NULL) == ORE_OK,
                  "judge with mask=0x3F");
            CHECK(answer_finite(&a3f), "mask=0x3F finite");
            ore_whisper_owner_close(j3f);
        }
        free(bin3f);
    }

    // 13. Two judges in two threads running concurrently match single-thread results bit-for-bit
    {
        float * raw2[3];
        for (int c = 0; c < 3; ++c) raw2[c] = (float *) malloc(N48 * sizeof(float));
        make_3mic_48k(raw2, N48, 240.0f, 0.004f, 0x777u);
        const float * craw2[3] = { raw2[0], raw2[1], raw2[2] };

        ore_whisper_owner_answer ref_a, ref_b;
        float * ref_ca = (float *) malloc(N16 * sizeof(float));
        float * ref_cb = (float *) malloc(N16 * sizeof(float));
        ore_speaker * spk1 = (argc >= 3 && argv[2][0]) ? ore_speaker_open(argv[2], 1, NULL)
                                                       : ore_speaker_test_synthetic_open(1);
        ore_speaker_set_gpu_enabled(spk1, 0);
        CHECK(ore_whisper_owner_judge(judge, spk1, craw,  N48, marks, place, ref_ca, &ref_a, NULL, NULL) == ORE_OK, "ref A");
        CHECK(ore_whisper_owner_judge(judge, spk1, craw2, N48, marks, place, ref_cb, &ref_b, NULL, NULL) == ORE_OK, "ref B");
        ore_speaker_close(spk1);

        thread_job ja = { bin, bin_n, craw,  N48, { {0} }, place, {0}, (float *) malloc(N16 * sizeof(float)), ORE_ERR_INVALID, (argc >= 3 && argv[2][0]) ? argv[2] : NULL };
        thread_job jb = { bin, bin_n, craw2, N48, { {0} }, place, {0}, (float *) malloc(N16 * sizeof(float)), ORE_ERR_INVALID, (argc >= 3 && argv[2][0]) ? argv[2] : NULL };
        memcpy(ja.marks, marks, sizeof(marks));
        memcpy(jb.marks, marks, sizeof(marks));

        pthread_t ta, tb;
        CHECK(pthread_create(&ta, NULL, worker_fn, &ja) == 0, "spawn thread A");
        CHECK(pthread_create(&tb, NULL, worker_fn, &jb) == 0, "spawn thread B");
        pthread_join(ta, NULL);
        pthread_join(tb, NULL);

        CHECK(ja.st == ORE_OK && jb.st == ORE_OK, "concurrent judges OK");
        CHECK(memcmp(&ja.ans, &ref_a, sizeof(ref_a)) == 0 && memcmp(&jb.ans, &ref_b, sizeof(ref_b)) == 0,
              "concurrent answers bit-exact");
        CHECK(memcmp(ja.clearest, ref_ca, N16 * sizeof(float)) == 0 &&
              memcmp(jb.clearest, ref_cb, N16 * sizeof(float)) == 0,
              "concurrent audio bit-exact");

        free(ja.clearest); free(jb.clearest); free(ref_ca); free(ref_cb);
        for (int c = 0; c < 3; ++c) free(raw2[c]);
    }

    // 14. Optional: run all 24 parity takes if parity dir is passed as argv[3]
    if (argc >= 4 && argv[3][0]) {
        const char * pdir = argv[3];
        int ok24 = 0;
        for (int id = 0; id < 24; ++id) {
            char wp[256], lp[256], mp[256];
            snprintf(wp, sizeof(wp), "%s/%02d.wav", pdir, id);
            snprintf(lp, sizeof(lp), "%s/%02d.lesson.wav", pdir, id);
            snprintf(mp, sizeof(mp), "%s/%02d.marks.f32", pdir, id);
            float * w48[3], * l48[3];
            int wn = 0, ln = 0;
            CHECK(read_wav3(wp, w48, &wn) && read_wav3(lp, l48, &ln), "read parity %02d", id);
            float pm[2][256];
            FILE * mf = fopen(mp, "rb");
            CHECK(mf && fread(pm, 4, 512, mf) == 512, "read marks %02d", id);
            if (mf) fclose(mf);
            ore_place * pl = ore_place_open();
            const float * cw48[3] = { w48[0], w48[1], w48[2] };
            const float * cl48[3] = { l48[0], l48[1], l48[2] };
            CHECK(ore_place_add(pl, cl48, ln) == ORE_OK, "place_add %02d", id);
            float * clr = (float *) malloc((size_t) (wn / 3) * sizeof(float));
            ore_whisper_owner_answer pa;
            ore_status st = ore_whisper_owner_judge(judge, spk, cw48, wn, pm, pl, clr, &pa, NULL, NULL);
            CHECK(st == ORE_OK && answer_finite(&pa), "parity %02d status=%d", id, (int) st);
            if (st == ORE_OK && answer_finite(&pa)) ++ok24;
            free(clr);
            ore_place_close(pl);
            for (int c = 0; c < 3; ++c) { free(w48[c]); free(l48[c]); }
        }
        printf("[parity24] ran %d/24 takes cleanly\n", ok24);
    }

    for (int c = 0; c < 3; ++c) { free(raw[c]); free(les[c]); }
    free(tmp16); free(tmpr); free(out_clr);
    ore_place_close(empty_place);
    ore_place_close(place);
    ore_speaker_close(spk);
    ore_whisper_owner_close(judge);
    free(bin);

    if (g_fails == 0) printf("test_whisper_owner: ALL %d CHECKS PASSED\n", g_checks);
    else              fprintf(stderr, "test_whisper_owner: %d/%d FAILED\n", g_fails, g_checks);
    return g_fails ? 1 : 0;
}
