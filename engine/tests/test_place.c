// test_place.c - Unit tests for ore_place (place.py learn parity, 3x3 Hermitian
// eigensolver, single/multi-take spatial ref averaging, newest-8 ring, persistence
// with SHA-256 integrity, edge cases).
#include "ore_whisper_owner.h"
#include "ore_place_internal.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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

static void check_herm3_eigensolver(void) {
    uint64_t s = 0x9E3779B97F4A7C15ULL;
    double max_res = 0.0;
    for (int trial = 0; trial < 200; ++trial) {
        double h[9];
        if (trial == 0) {
            memset(h, 0, sizeof(h));
        } else if (trial == 1) {
            memset(h, 0, sizeof(h)); h[0] = h[1] = h[2] = 5.0; // triple degenerate
        } else if (trial == 2) {
            memset(h, 0, sizeof(h)); h[0] = -3.0; h[1] = -1.0; h[2] = -2.0; // negative definite
        } else if (trial == 3) {
            // Exact rank-1 complex matrix v v^H
            double vr[3] = { 0.6, -0.3, 0.5 }, vi[3] = { 0.1, 0.4, -0.2 };
            h[0] = vr[0]*vr[0]+vi[0]*vi[0]; h[1] = vr[1]*vr[1]+vi[1]*vi[1]; h[2] = vr[2]*vr[2]+vi[2]*vi[2];
            h[3] = vr[0]*vr[1]+vi[0]*vi[1]; h[4] = vi[0]*vr[1]-vr[0]*vi[1];
            h[5] = vr[0]*vr[2]+vi[0]*vi[2]; h[6] = vi[0]*vr[2]-vr[0]*vi[2];
            h[7] = vr[1]*vr[2]+vi[1]*vi[2]; h[8] = vi[1]*vr[2]-vr[1]*vi[2];
        } else {
            for (int k = 0; k < 9; ++k) {
                s = s * 6364136223846793005ULL + 1442695040888963407ULL;
                h[k] = ((double) (int64_t) (s >> 11) / 4503599627370496.0) - 0.5;
            }
        }
        double vr[3], vi[3], ev = 0.0;
        ore_place_herm3_top_eigvec(h, vr, vi, &ev);
        double nrm = 0.0;
        for (int i = 0; i < 3; ++i) {
            CHECK(isfinite(vr[i]) && isfinite(vi[i]), "herm3 finite");
            nrm += vr[i]*vr[i] + vi[i]*vi[i];
        }
        CHECK(fabs(sqrt(nrm) - 1.0) < 1e-11, "herm3 unit norm %.3e", sqrt(nrm));
        // Verify A * v == ev * v
        double Ar[3][3] = { { h[0], h[3], h[5] }, { h[3], h[1], h[7] }, { h[5], h[7], h[2] } };
        double Ai[3][3] = { { 0.0,  h[4], h[6] }, {-h[4], 0.0,  h[8] }, {-h[6],-h[8], 0.0  } };
        double res = 0.0;
        for (int i = 0; i < 3; ++i) {
            double xr = 0.0, xi = 0.0;
            for (int j = 0; j < 3; ++j) {
                xr += Ar[i][j]*vr[j] - Ai[i][j]*vi[j];
                xi += Ar[i][j]*vi[j] + Ai[i][j]*vr[j];
            }
            double dr = xr - ev * vr[i], di = xi - ev * vi[i];
            res += dr*dr + di*di;
        }
        res = sqrt(res);
        if (res > max_res) max_res = res;
        // Also check Rayleigh quotient of 10 random vectors <= ev + 1e-10
        for (int q = 0; q < 10; ++q) {
            double ur[3], ui[3], un = 0.0;
            for (int i = 0; i < 3; ++i) {
                s = s * 6364136223846793005ULL + 1442695040888963407ULL;
                ur[i] = ((double) (s >> 11) / 9007199254740992.0) - 0.5;
                s = s * 6364136223846793005ULL + 1442695040888963407ULL;
                ui[i] = ((double) (s >> 11) / 9007199254740992.0) - 0.5;
                un += ur[i]*ur[i] + ui[i]*ui[i];
            }
            double rq = 0.0;
            for (int i = 0; i < 3; ++i) {
                double xr = 0.0, xi = 0.0;
                for (int j = 0; j < 3; ++j) {
                    xr += Ar[i][j]*ur[j] - Ai[i][j]*ui[j];
                    xi += Ar[i][j]*ui[j] + Ai[i][j]*ur[j];
                }
                rq += ur[i]*xr + ui[i]*xi;
            }
            rq /= (un + 1e-30);
            CHECK(rq <= ev + 1e-10, "herm3 trial %d: rq=%.9f > ev=%.9f", trial, rq, ev);
        }
    }
    CHECK(max_res < 1e-11, "herm3 max residual %.3e", max_res);
    printf("[herm3] 200 matrices OK (max_res=%.2e)\n", max_res);
}

static void make_synth_48k(float * ch[3], int n48, float scale, int delay1, int delay2) {
    uint32_t st = 0x12345u + (uint32_t) (delay1 * 97 + delay2 * 31);
    for (int i = 0; i < n48; ++i) {
        const float t = (float) i / 48000.0f;
        const float env = (i > n48 / 5 && i < 4 * n48 / 5) ? (0.5f + 0.5f * sinf(15.0f * t)) : 0.02f;
        st = st * 1664525u + 1013904223u;
        float rnd = ((float) (int32_t) (st >> 8) / 8388608.0f) - 1.0f;
        ch[0][i] = scale * env * (0.01f * sinf(2.0f * (float) M_PI * 1200.0f * t) + 0.008f * rnd);
    }
    for (int i = 0; i < n48; ++i) {
        int i1 = i - delay1, i2 = i - delay2;
        ch[1][i] = (i1 >= 0 && i1 < n48) ? 0.85f * ch[0][i1] : 0.0f;
        ch[2][i] = (i2 >= 0 && i2 < n48) ? 0.92f * ch[0][i2] : 0.0f;
    }
}

int main(int argc, char ** argv) {
    check_herm3_eigensolver();

    // 1. Empty place, persistence, and corruption checks
    ore_place * p = ore_place_open();
    CHECK(p != NULL && ore_place_takes(p) == 0, "empty place");
    CHECK(ore_place_takes(NULL) == 0, "NULL takes");

    uint8_t * buf = (uint8_t *) malloc(ORE_PLACE_BYTES);
    CHECK(buf != NULL, "buf alloc");
    CHECK(ore_place_write(p, buf) == ORE_OK, "write empty");
    ore_place * p_rd = ore_place_read(buf, ORE_PLACE_BYTES);
    CHECK(p_rd != NULL && ore_place_takes(p_rd) == 0, "read empty");
    ore_place_close(p_rd);

    // Corrupt header, payload, wrong length, wrong version
    CHECK(ore_place_read(NULL, ORE_PLACE_BYTES) == NULL, "read NULL");
    CHECK(ore_place_read(buf, ORE_PLACE_BYTES - 1) == NULL, "read short");
    CHECK(ore_place_read(buf, 0) == NULL, "read 0");
    buf[0] ^= 0xFF;
    CHECK(ore_place_read(buf, ORE_PLACE_BYTES) == NULL, "read bad magic");
    buf[0] ^= 0xFF;
    buf[8] ^= 0x01; // version
    CHECK(ore_place_read(buf, ORE_PLACE_BYTES) == NULL, "read bad version");
    buf[8] ^= 0x01;
    buf[200] ^= 0x40; // payload bit flip -> SHA-256 mismatch
    CHECK(ore_place_read(buf, ORE_PLACE_BYTES) == NULL, "read bad sha256");
    buf[200] ^= 0x40;
    CHECK(ore_place_write(NULL, buf) == ORE_ERR_INVALID, "write NULL place");
    CHECK(ore_place_write(p, NULL) == ORE_ERR_INVALID, "write NULL buf");

    // 2. Edge cases on ore_place_add
    enum { NS = 48000 };
    float * syn[3];
    for (int c = 0; c < 3; ++c) syn[c] = (float *) calloc(NS, sizeof(float));
    const float * csyn[3] = { syn[0], syn[1], syn[2] };
    CHECK(ore_place_add(p, csyn, NS) == ORE_ERR_INVALID && ore_place_takes(p) == 0, "silence rejected");
    CHECK(ore_place_add(p, csyn, 0) == ORE_ERR_INVALID, "0 samples rejected");
    CHECK(ore_place_add(p, csyn, 500) == ORE_ERR_INVALID, "short rejected");
    make_synth_48k(syn, NS, 1.0f, 1, 2);
    syn[1][400] = NAN;
    CHECK(ore_place_add(p, csyn, NS) == ORE_ERR_INVALID && ore_place_takes(p) == 0, "NaN rejected");

    // Direction and lesson loudness both use mic 1 as their reference.
    make_synth_48k(syn, NS, 1.0f, 1, 2);
    memset(syn[0], 0, NS * sizeof(float));
    CHECK(ore_place_add(p, csyn, NS) == ORE_ERR_INVALID && ore_place_takes(p) == 0, "dead reference rejected");

    // Extreme finite input (1e38) whose covariance overflows float32 scale must be rejected
    // cleanly rather than poisoning the place into an unreadable OREPLC01 blob.
    {
        ore_place * p_ext = ore_place_open();
        make_synth_48k(syn, NS, 1.0f, 1, 2);
        CHECK(ore_place_add(p_ext, csyn, NS) == ORE_OK && ore_place_takes(p_ext) == 1, "ext: baseline add");
        for (int c = 0; c < 3; ++c) {
            for (int i = 0; i < NS; ++i) syn[c][i] = 1e38f * sinf(2.0f * (float) M_PI * 1000.0f * (float) i / 48000.0f);
        }
        CHECK(ore_place_add(p_ext, csyn, NS) == ORE_ERR_INVALID && ore_place_takes(p_ext) == 1,
              "ext: 1e38 overflowing take must be rejected without losing earlier takes");
        CHECK(ore_place_write(p_ext, buf) == ORE_OK, "ext: write after rejected 1e38");
        ore_place * p_back = ore_place_read(buf, ORE_PLACE_BYTES);
        CHECK(p_back != NULL && ore_place_takes(p_back) == 1, "ext: saved place must still read back");
        ore_place_close(p_back);
        ore_place_close(p_ext);
    }

    // One dead mic & two identical mics: accepted without NaNs
    make_synth_48k(syn, NS, 1.0f, 1, 2);
    memset(syn[2], 0, NS * sizeof(float));
    ore_place * p_edge = ore_place_open();
    CHECK(ore_place_add(p_edge, csyn, NS) == ORE_OK, "dead mic accepted");
    float hh_edge[ORE_SEAT_BINS][6];
    CHECK(ore_place_get_how_heard(p_edge, hh_edge) == 1, "dead mic how_heard");
    for (int k = 0; k < ORE_SEAT_BINS; ++k)
        for (int j = 0; j < 6; ++j) CHECK(isfinite(hh_edge[k][j]), "dead mic hh finite");
    memcpy(syn[1], syn[0], NS * sizeof(float));
    memcpy(syn[2], syn[0], NS * sizeof(float));
    CHECK(ore_place_add(p_edge, csyn, NS) == ORE_OK, "identical mics accepted");
    CHECK(ore_place_get_how_heard(p_edge, hh_edge) == 1, "identical mics how_heard");
    for (int k = 0; k < ORE_SEAT_BINS; ++k)
        for (int j = 0; j < 6; ++j) CHECK(isfinite(hh_edge[k][j]), "identical mics hh finite");
    ore_place_close(p_edge);

    // 3. Newest-8 ring behavior + multi-take spatial ref averaging
    ore_place * p10 = ore_place_open();
    ore_place * p8  = ore_place_open();
    for (int t = 0; t < 10; ++t) {
        make_synth_48k(syn, NS, 0.8f + 0.05f * (float) t, (t % 3) - 1, (t % 2));
        CHECK(ore_place_add(p10, csyn, NS) == ORE_OK, "add p10[%d]", t);
        if (t >= 2) CHECK(ore_place_add(p8, csyn, NS) == ORE_OK, "add p8[%d]", t);
    }
    CHECK(ore_place_takes(p10) == 8 && ore_place_takes(p8) == 8, "newest 8 cap");
    ore_place_sref r10, r8;
    float d10 = 0, d8 = 0;
    float hh10[ORE_SEAT_BINS][6], hh8[ORE_SEAT_BINS][6];
    CHECK(ore_place_get_ref(p10, &r10, &d10) && ore_place_get_ref(p8, &r8, &d8), "get_ref");
    CHECK(ore_place_get_how_heard(p10, hh10) && ore_place_get_how_heard(p8, hh8), "get_hh");
    CHECK(fabsf(r10.ild01_db - r8.ild01_db) < 1e-6f && fabsf(r10.tdoa01_us - r8.tdoa01_us) < 1e-6f &&
          fabsf(d10 - d8) < 1e-6f, "newest-8 ref matches");
    float hh_ring_diff = 0.0f;
    for (int k = 0; k < ORE_SEAT_BINS; ++k)
        for (int j = 0; j < 6; ++j) {
            float d = fabsf(hh10[k][j] - hh8[k][j]);
            if (d > hh_ring_diff) hh_ring_diff = d;
        }
    CHECK(hh_ring_diff < 1e-6f, "newest-8 how_heard diff %.3e", hh_ring_diff);

    // Persistence round-trip on 8-take place
    CHECK(ore_place_write(p10, buf) == ORE_OK, "write 8 takes");
    ore_place * p10_rt = ore_place_read(buf, ORE_PLACE_BYTES);
    CHECK(p10_rt != NULL && ore_place_takes(p10_rt) == 8, "read 8 takes");
    ore_place_sref r_rt; float d_rt = 0; float hh_rt[ORE_SEAT_BINS][6];
    CHECK(ore_place_get_ref(p10_rt, &r_rt, &d_rt) && ore_place_get_how_heard(p10_rt, hh_rt), "rt getters");
    CHECK(memcmp(&r10, &r_rt, sizeof(r10)) == 0 && d10 == d_rt, "rt ref bit-exact");
    float rt_hh_diff = 0.0f;
    for (int k = 0; k < ORE_SEAT_BINS; ++k)
        for (int j = 0; j < 6; ++j) {
            float d = fabsf(hh10[k][j] - hh_rt[k][j]);
            if (d > rt_hh_diff) rt_hh_diff = d;
        }
    CHECK(rt_hh_diff < 2e-5f, "rt how_heard diff %.3e", rt_hh_diff);
    ore_place_close(p10_rt);
    ore_place_close(p10);
    ore_place_close(p8);

    // 4. Optional numpy parity check against in/parity/00..03.lesson.wav & work/place_ref{1,4}.f32
    if (argc >= 4) {
        const char * parity_dir = argv[1];
        const char * ref1_path  = argv[2];
        const char * ref4_path  = argv[3];
        ore_place * pp = ore_place_open();
        ore_place_sref indiv[4];
        for (int id = 0; id < 4; ++id) {
            char wp[256];
            snprintf(wp, sizeof(wp), "%s/%02d.lesson.wav", parity_dir, id);
            float * w48[3]; int n48 = 0;
            CHECK(read_wav3(wp, w48, &n48), "read %s", wp);
            const float * cw48[3] = { w48[0], w48[1], w48[2] };
            ore_place_learn_sref(cw48, n48, &indiv[id]);
            CHECK(ore_place_add(pp, cw48, n48) == ORE_OK, "add lesson %02d", id);
            if (id == 0) {
                // Single take: exact ref match + numpy place.py parity
                ore_place_sref r1; float ld1 = 0;
                ore_place_get_ref(pp, &r1, &ld1);
                CHECK(memcmp(&r1, &indiv[0], sizeof(r1)) == 0, "1-take sref exact match");
                float hh[ORE_SEAT_BINS][6], ref1[ORE_SEAT_BINS][6];
                ore_place_get_how_heard(pp, hh);
                FILE * rf = fopen(ref1_path, "rb");
                CHECK(rf && fread(ref1, sizeof(float), ORE_SEAT_BINS * 6, rf) == ORE_SEAT_BINS * 6, "read ref1");
                if (rf) fclose(rf);
                float max_d = 0.0f;
                for (int k = 0; k < ORE_SEAT_BINS; ++k) {
                    for (int c = 0; c < 3; ++c) {
                        float mag = hypotf(ref1[k][2*c], ref1[k][2*c+1]);
                        if (fabsf(mag - 0.35f) < 0.02f || fabsf(mag - 2.8f) < 0.05f) continue;
                        float dr = fabsf(hh[k][2*c]   - ref1[k][2*c]);
                        float di = fabsf(hh[k][2*c+1] - ref1[k][2*c+1]);
                        if (dr > max_d) max_d = dr;
                        if (di > max_d) max_d = di;
                    }
                }
                CHECK(max_d <= 1e-4f, "1-take place.py max diff %.3e > 1e-4", max_d);
                printf("[place.py 1-take] max_diff=%.2e\n", max_d);
            }
            for (int c = 0; c < 3; ++c) free(w48[c]);
        }
        // 4 takes: numpy parity + mean of spatial refs
        float hh4[ORE_SEAT_BINS][6], ref4[ORE_SEAT_BINS][6];
        ore_place_get_how_heard(pp, hh4);
        FILE * rf = fopen(ref4_path, "rb");
        CHECK(rf && fread(ref4, sizeof(float), ORE_SEAT_BINS * 6, rf) == ORE_SEAT_BINS * 6, "read ref4");
        if (rf) fclose(rf);
        float max_d4 = 0.0f;
        for (int k = 0; k < ORE_SEAT_BINS; ++k) {
            for (int c = 0; c < 3; ++c) {
                float mag = hypotf(ref4[k][2*c], ref4[k][2*c+1]);
                if (fabsf(mag - 0.35f) < 0.02f || fabsf(mag - 2.8f) < 0.05f) continue;
                float dr = fabsf(hh4[k][2*c]   - ref4[k][2*c]);
                float di = fabsf(hh4[k][2*c+1] - ref4[k][2*c+1]);
                if (dr > max_d4) max_d4 = dr;
                if (di > max_d4) max_d4 = di;
            }
        }
        CHECK(max_d4 <= 1e-4f, "4-take place.py max diff %.3e > 1e-4", max_d4);
        ore_place_sref r4; float ld4 = 0;
        ore_place_get_ref(pp, &r4, &ld4);
        float exp_ild01 = 0.25f * (indiv[0].ild01_db + indiv[1].ild01_db + indiv[2].ild01_db + indiv[3].ild01_db);
        float exp_tdoa01 = 0.25f * (indiv[0].tdoa01_us + indiv[1].tdoa01_us + indiv[2].tdoa01_us + indiv[3].tdoa01_us);
        CHECK(fabsf(r4.ild01_db - exp_ild01) < 1e-5f, "4-take ild01 mean");
        CHECK(fabsf(r4.tdoa01_us - exp_tdoa01) < 1e-5f, "4-take tdoa01 mean");
        printf("[place.py 4-take] max_diff=%.2e\n", max_d4);
        ore_place_close(pp);
    }

    for (int c = 0; c < 3; ++c) free(syn[c]);
    free(buf);
    ore_place_close(p);

    if (g_fails == 0) printf("test_place: ALL %d CHECKS PASSED\n", g_checks);
    else              fprintf(stderr, "test_place: %d/%d FAILED\n", g_fails, g_checks);
    return g_fails ? 1 : 0;
}
