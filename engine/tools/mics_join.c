// mics-join - join a multi-channel (3-channel MacBook) WAV into one mono WAV
// using ore_mics (offline second pass or causal streaming), with optional
// Voice Lock FDDT marks from ore_speaker.
//
//   mics-join INPUT.wav OUTPUT.wav [--mode offline|streaming]
//             [--rate 16000|48000] [--format f32|i16]
//             [--speaker WEIGHT.bin --owner OWNER.wav]
//             [--rounds N] [--no-head-track] [--lag-ms 500]
//             [--prior-in PATH] [--prior-out PATH] [--threads N]
#include "ore.h"
#include "tools.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static void usage(void) {
    fprintf(stderr,
            "Usage:\n"
            "  mics-join INPUT.wav OUTPUT.wav [options]\n"
            "Options:\n"
            "  --mode offline|streaming   Join mode (default: offline)\n"
            "  --rate 16000|48000         Output sample rate (default: 16000; 48000 requires 48k input)\n"
            "  --format f32|i16           Output WAV sample format (default: f32)\n"
            "  --speaker WEIGHT.bin       WeSpeaker weight.bin for Voice Lock marks\n"
            "  --owner OWNER.wav          Owner voice sample WAV (requires --speaker)\n"
            "  --rounds N                 Offline cACGMM EM rounds (default: 0 = engine default)\n"
            "  --no-head-track            Disable offline moving-head localization\n"
            "  --lag-ms MS                Simulated Voice Lock lag in streaming mode (default: 500)\n"
            "  --prior-in PATH            Optional binary ore_mics_prior input\n"
            "  --prior-out PATH           Optional binary ore_mics_prior output\n"
            "  --threads N                Threads for ore_speaker (default: 2)\n");
}

typedef struct {
    int     rate;
    int     channels;
    int     frames;
    float * planar[ORE_MICS_MAX_CHANNELS];
} multi_wav_t;

static void multi_wav_free(multi_wav_t * w) {
    for (int c = 0; c < ORE_MICS_MAX_CHANNELS; ++c) free(w->planar[c]);
    memset(w, 0, sizeof(*w));
}

static uint16_t rd16(const unsigned char * p) {
    return (uint16_t) ((uint16_t) p[0] | ((uint16_t) p[1] << 8));
}

static uint32_t rd32(const unsigned char * p) {
    return (uint32_t) p[0] | ((uint32_t) p[1] << 8) | ((uint32_t) p[2] << 16) | ((uint32_t) p[3] << 24);
}

static void wr16(unsigned char * p, uint16_t v) {
    p[0] = (unsigned char) (v & 0xffu);
    p[1] = (unsigned char) ((v >> 8) & 0xffu);
}

static void wr32(unsigned char * p, uint32_t v) {
    p[0] = (unsigned char) (v & 0xffu);
    p[1] = (unsigned char) ((v >> 8) & 0xffu);
    p[2] = (unsigned char) ((v >> 16) & 0xffu);
    p[3] = (unsigned char) ((v >> 24) & 0xffu);
}

static int multi_wav_read(const char * path, multi_wav_t * out) {
    memset(out, 0, sizeof(*out));
    FILE * f = fopen(path, "rb");
    if (!f) {
        fprintf(stderr, "mics-join: cannot open %s\n", path);
        return 0;
    }
    unsigned char hdr[12];
    if (fread(hdr, 1, 12, f) != 12 || memcmp(hdr, "RIFF", 4) != 0 || memcmp(hdr + 8, "WAVE", 4) != 0) {
        fprintf(stderr, "mics-join: %s is not a RIFF/WAVE file\n", path);
        fclose(f);
        return 0;
    }

    int      fmt = 0, ch = 0, rate = 0, bits = 0;
    int      got_fmt = 0;
    uint32_t data_sz = 0;
    for (;;) {
        unsigned char c[8];
        if (fread(c, 1, 8, f) != 8) {
            fprintf(stderr, "mics-join: missing data chunk in %s\n", path);
            fclose(f);
            return 0;
        }
        const uint32_t sz = rd32(c + 4);
        if (!memcmp(c, "fmt ", 4)) {
            unsigned char b[40] = { 0 };
            const size_t  rd    = sz < 40 ? sz : 40;
            if (fread(b, 1, rd, f) < 16) {
                fclose(f);
                return 0;
            }
            if (sz > 40) fseek(f, (long) sz - 40, SEEK_CUR);
            fmt  = rd16(b + 0);
            ch   = rd16(b + 2);
            rate = (int) rd32(b + 4);
            bits = rd16(b + 14);
            if (fmt == 0xfffe && sz >= 26) fmt = rd16(b + 24);
            got_fmt = 1;
            if (sz & 1) fseek(f, 1, SEEK_CUR);
        } else if (!memcmp(c, "data", 4)) {
            data_sz = sz;
            break;
        } else {
            fseek(f, (long) (sz + (sz & 1)), SEEK_CUR);
        }
    }

    if (!got_fmt || ch < 1 || ch > ORE_MICS_MAX_CHANNELS || (bits != 16 && bits != 24 && bits != 32)) {
        fprintf(stderr, "mics-join: unsupported WAV format (ch=%d rate=%d bits=%d fmt=%d)\n", ch, rate, bits, fmt);
        fclose(f);
        return 0;
    }
    const int    bytes_per_sample = bits / 8;
    const size_t frame_bytes      = (size_t) bytes_per_sample * (size_t) ch;
    void *       raw              = malloc(data_sz ? data_sz : 1);
    if (!raw) {
        fclose(f);
        return 0;
    }
    const size_t got    = fread(raw, 1, data_sz, f);
    fclose(f);
    const int frames = (int) (got / frame_bytes);
    if (frames <= 0) {
        free(raw);
        fprintf(stderr, "mics-join: empty audio in %s\n", path);
        return 0;
    }

    for (int c = 0; c < ch; ++c) {
        out->planar[c] = (float *) malloc((size_t) frames * sizeof(float));
        if (!out->planar[c]) {
            free(raw);
            multi_wav_free(out);
            return 0;
        }
    }

    const unsigned char * bytes = (const unsigned char *) raw;
    if (bits == 16 && fmt == 1) {
        const int16_t * p = (const int16_t *) raw;
        for (int i = 0; i < frames; ++i) {
            for (int c = 0; c < ch; ++c) out->planar[c][i] = (float) p[i * ch + c] / 32768.0f;
        }
    } else if (bits == 24 && fmt == 1) {
        for (int i = 0; i < frames; ++i) {
            for (int c = 0; c < ch; ++c) {
                const unsigned char * q = bytes + ((size_t) i * (size_t) ch + (size_t) c) * 3u;
                int32_t v = (int32_t) ((uint32_t) q[0] | ((uint32_t) q[1] << 8) | ((uint32_t) q[2] << 16));
                if (v & 0x800000) v |= ~0xffffff;
                out->planar[c][i] = (float) v / 8388608.0f;
            }
        }
    } else if (bits == 32 && fmt == 3) {
        const float * p = (const float *) raw;
        for (int i = 0; i < frames; ++i) {
            for (int c = 0; c < ch; ++c) out->planar[c][i] = p[i * ch + c];
        }
    } else if (bits == 32 && fmt == 1) {
        const int32_t * p = (const int32_t *) raw;
        for (int i = 0; i < frames; ++i) {
            for (int c = 0; c < ch; ++c) out->planar[c][i] = (float) p[i * ch + c] / 2147483648.0f;
        }
    } else {
        fprintf(stderr, "mics-join: unsupported encoding fmt=%d bits=%d\n", fmt, bits);
        free(raw);
        multi_wav_free(out);
        return 0;
    }

    free(raw);
    out->rate     = rate;
    out->channels = ch;
    out->frames   = frames;
    return 1;
}

static int wav_write_mono(const char * path, const float * samples, int n, int rate, int as_f32) {
    FILE * f = fopen(path, "wb");
    if (!f) {
        fprintf(stderr, "mics-join: cannot create %s\n", path);
        return 0;
    }
    const uint16_t fmt_tag   = as_f32 ? 3u : 1u;
    const uint16_t bits      = as_f32 ? 32u : 16u;
    const uint16_t block     = (uint16_t) (bits / 8u);
    const uint32_t data_size = (uint32_t) n * (uint32_t) block;
    const uint32_t riff_size = 36u + data_size;

    unsigned char hdr[44];
    memcpy(hdr + 0, "RIFF", 4);
    wr32(hdr + 4, riff_size);
    memcpy(hdr + 8, "WAVE", 4);
    memcpy(hdr + 12, "fmt ", 4);
    wr32(hdr + 16, 16u);
    wr16(hdr + 20, fmt_tag);
    wr16(hdr + 22, 1u);
    wr32(hdr + 24, (uint32_t) rate);
    wr32(hdr + 28, (uint32_t) rate * (uint32_t) block);
    wr16(hdr + 32, block);
    wr16(hdr + 34, bits);
    memcpy(hdr + 36, "data", 4);
    wr32(hdr + 40, data_size);

    int ok = (fwrite(hdr, 1, 44, f) == 44);
    if (ok) {
        if (as_f32) {
            ok = (fwrite(samples, sizeof(float), (size_t) n, f) == (size_t) n);
        } else {
            int16_t * buf = (int16_t *) malloc((size_t) (n > 0 ? n : 1) * sizeof(int16_t));
            if (!buf) {
                fclose(f);
                return 0;
            }
            for (int i = 0; i < n; ++i) {
                float v = samples[i];
                if (!(v == v)) v = 0.0f;
                if (v > 1.0f) v = 1.0f;
                if (v < -1.0f) v = -1.0f;
                buf[i] = (int16_t) lrintf(v * 32767.0f);
            }
            ok = (fwrite(buf, sizeof(int16_t), (size_t) n, f) == (size_t) n);
            free(buf);
        }
    }
    fclose(f);
    return ok;
}

// Clean 45-tap Blackman-windowed 3:1 decimator (48 kHz -> 16 kHz) for Voice Lock input.
static float * decimate_48k_to_16k(const float * in48, int n48, int * out_n16) {
    const int n16 = n48 / 3;
    float *   out = (float *) malloc((size_t) (n16 > 0 ? n16 : 1) * sizeof(float));
    if (!out) return NULL;
    float  h[45];
    double sum = 0.0;
    const double fc = 7200.0 / 48000.0;
    for (int k = 0; k < 45; ++k) {
        const double m = (double) (k - 22);
        const double s = (m == 0.0) ? (2.0 * fc) : (sin(2.0 * M_PI * fc * m) / (M_PI * m));
        const double w = 0.42 - 0.50 * cos(2.0 * M_PI * (double) k / 44.0) + 0.08 * cos(4.0 * M_PI * (double) k / 44.0);
        h[k]           = (float) (s * w);
        sum += (double) h[k];
    }
    for (int k = 0; k < 45; ++k) h[k] /= (float) sum;
    for (int i = 0; i < n16; ++i) {
        float acc = 0.0f;
        const int base = i * 3 - 22;
        for (int k = 0; k < 45; ++k) {
            const int idx = base + k;
            if (idx >= 0 && idx < n48) acc += h[k] * in48[idx];
        }
        out[i] = acc;
    }
    *out_n16 = n16;
    return out;
}

static void normalize_for_lock(float * x, int n) {
    double sq = 0.0;
    for (int i = 0; i < n; ++i) sq += (double) x[i] * (double) x[i];
    const float rms = sqrtf((float) (sq / (double) (n > 0 ? n : 1)) + 1e-20f);
    const float sc  = 0.05f / rms;
    float       top = 0.0f;
    for (int i = 0; i < n; ++i) {
        x[i] *= sc;
        const float a = fabsf(x[i]);
        if (a > top) top = a;
    }
    if (top > 0.99f) {
        const float lim = 0.99f / top;
        for (int i = 0; i < n; ++i) x[i] *= lim;
    }
}

int main(int argc, char ** argv) {
    if (argc < 3) {
        usage();
        return 64;
    }
    const char * in_path      = argv[1];
    const char * out_path     = argv[2];
    int          streaming    = 0;
    int          out_rate     = 16000;
    int          as_f32       = 1;
    const char * speaker_path = NULL;
    const char * owner_path   = NULL;
    const char * prior_in     = NULL;
    const char * prior_out    = NULL;
    int          rounds       = 0;
    int          head_track   = 1;
    int          lag_ms       = 500;
    int          threads      = 2;

    for (int i = 3; i < argc; ++i) {
        if (!strcmp(argv[i], "--mode") && i + 1 < argc) {
            ++i;
            if (!strcmp(argv[i], "streaming")) streaming = 1;
            else if (!strcmp(argv[i], "offline")) streaming = 0;
            else { usage(); return 64; }
        } else if (!strcmp(argv[i], "--rate") && i + 1 < argc) {
            out_rate = atoi(argv[++i]);
        } else if (!strcmp(argv[i], "--format") && i + 1 < argc) {
            ++i;
            if (!strcmp(argv[i], "f32")) as_f32 = 1;
            else if (!strcmp(argv[i], "i16")) as_f32 = 0;
            else { usage(); return 64; }
        } else if (!strcmp(argv[i], "--speaker") && i + 1 < argc) {
            speaker_path = argv[++i];
        } else if (!strcmp(argv[i], "--owner") && i + 1 < argc) {
            owner_path = argv[++i];
        } else if (!strcmp(argv[i], "--rounds") && i + 1 < argc) {
            rounds = atoi(argv[++i]);
        } else if (!strcmp(argv[i], "--no-head-track")) {
            head_track = 0;
        } else if (!strcmp(argv[i], "--lag-ms") && i + 1 < argc) {
            lag_ms = atoi(argv[++i]);
        } else if (!strcmp(argv[i], "--prior-in") && i + 1 < argc) {
            prior_in = argv[++i];
        } else if (!strcmp(argv[i], "--prior-out") && i + 1 < argc) {
            prior_out = argv[++i];
        } else if (!strcmp(argv[i], "--threads") && i + 1 < argc) {
            threads = atoi(argv[++i]);
        } else {
            usage();
            return 64;
        }
    }

    if (out_rate != 16000 && out_rate != 48000) {
        fprintf(stderr, "mics-join: --rate must be 16000 or 48000\n");
        return 64;
    }

    multi_wav_t wav;
    if (!multi_wav_read(in_path, &wav)) return 1;
    if (wav.rate != 16000 && wav.rate != 48000) {
        fprintf(stderr, "mics-join: input rate %d Hz unsupported (need 16000 or 48000 Hz)\n", wav.rate);
        multi_wav_free(&wav);
        return 1;
    }
    if (out_rate == 48000 && wav.rate != 48000) {
        fprintf(stderr, "mics-join: --rate 48000 requires 48000 Hz input\n");
        multi_wav_free(&wav);
        return 1;
    }

    // Honest single-channel passthrough
    if (wav.channels == 1) {
        int     out_n = wav.frames;
        float * mono  = wav.planar[0];
        float * dec   = NULL;
        if (wav.rate == 48000 && out_rate == 16000) {
            dec   = decimate_48k_to_16k(wav.planar[0], wav.frames, &out_n);
            mono  = dec;
        }
        const int ok = mono && wav_write_mono(out_path, mono, out_n, out_rate, as_f32);
        free(dec);
        multi_wav_free(&wav);
        if (!ok) return 1;
        printf("mics-join: passthrough 1ch in=%dHz out=%dHz samples=%d\n", wav.rate, out_rate, out_n);
        return 0;
    }

    // Optional per-device direction prior
    ore_mics_prior prior;
    ore_mics_prior_init(&prior, wav.channels);
    int has_prior = 0;
    if (prior_in) {
        FILE * pf = fopen(prior_in, "rb");
        if (pf && fread(&prior, sizeof(prior), 1, pf) == 1 && ore_mics_prior_is_valid(&prior, wav.channels)) {
            has_prior = 1;
        }
        if (pf) fclose(pf);
    }

    // Optional Voice Lock FDDT marks (computed on mic 0 at 16 kHz, matching count.py!)
    float * fddt   = NULL;
    int     n_fddt = 0;
    if (speaker_path && owner_path) {
        const char * err = NULL;
        ore_speaker * spk = ore_speaker_open(speaker_path, threads > 0 ? threads : 2, &err);
        if (!spk) {
            fprintf(stderr, "mics-join: failed to open speaker weights: %s\n", err ? err : "unknown");
            multi_wav_free(&wav);
            return 1;
        }
        multi_wav_t owav;
        if (!multi_wav_read(owner_path, &owav) || (owav.rate != 16000 && owav.rate != 48000)) {
            fprintf(stderr, "mics-join: failed to read 16/48 kHz owner WAV %s\n", owner_path);
            ore_speaker_close(spk);
            multi_wav_free(&owav);
            multi_wav_free(&wav);
            return 1;
        }
        int     own_n16 = owav.frames;
        float * own16   = NULL;
        if (owav.rate == 48000) {
            own16 = decimate_48k_to_16k(owav.planar[0], owav.frames, &own_n16);
        } else {
            own16 = (float *) malloc((size_t) own_n16 * sizeof(float));
            if (own16) memcpy(own16, owav.planar[0], (size_t) own_n16 * sizeof(float));
        }
        float owner_emb[ORE_SPEAKER_DIM];
        if (!own16 || own_n16 < ORE_SPEAKER_MIN_SAMPLES) {
            fprintf(stderr, "mics-join: owner sample too short (%d samples @ 16 kHz)\n", own_n16);
            free(own16);
            multi_wav_free(&owav);
            ore_speaker_close(spk);
            multi_wav_free(&wav);
            return 1;
        }
        normalize_for_lock(own16, own_n16);
        if (ore_speaker_embed(spk, own16, own_n16, 0, owner_emb) != ORE_OK) {
            fprintf(stderr, "mics-join: ore_speaker_embed failed\n");
            free(own16);
            multi_wav_free(&owav);
            ore_speaker_close(spk);
            multi_wav_free(&wav);
            return 1;
        }
        free(own16);
        multi_wav_free(&owav);

        // Decimate mic 0 to 16 kHz for Voice Lock FDDT
        int     ref_n16 = wav.frames;
        float * ref16   = NULL;
        if (wav.rate == 48000) {
            ref16 = decimate_48k_to_16k(wav.planar[0], wav.frames, &ref_n16);
        } else {
            ref16 = (float *) malloc((size_t) ref_n16 * sizeof(float));
            if (ref16) memcpy(ref16, wav.planar[0], (size_t) ref_n16 * sizeof(float));
        }
        if (ref16) {
            normalize_for_lock(ref16, ref_n16);
            const int max_steps = ref_n16 / ORE_SPEAKER_STEP_SAMPLES + 16;
            fddt = (float *) calloc((size_t) max_steps * ORE_SPEAKER_FDDT_DIM, sizeof(float));
            if (fddt && ore_speaker_build_fddt(spk, ref16, ref_n16, owner_emb, fddt, max_steps, &n_fddt) != ORE_OK) {
                free(fddt);
                fddt   = NULL;
                n_fddt = 0;
            }
            free(ref16);
        }
        ore_speaker_close(spk);
    }

    const int     n16_est = (wav.rate == 48000) ? (wav.frames / 3) : wav.frames;
    const int     cap16   = n16_est + 4096;
    const int     cap48   = wav.frames + 12288;
    float *       out16   = (float *) calloc((size_t) cap16, sizeof(float));
    float *       out48   = (out_rate == 48000) ? (float *) calloc((size_t) cap48, sizeof(float)) : NULL;
    const float * ptrs[ORE_MICS_MAX_CHANNELS] = {
        wav.planar[0], wav.planar[1], wav.planar[2], wav.planar[3]
    };

    int    wrote16 = 0;
    int    wrote48 = 0;
    double ms      = 0.0;
    ore_status rc  = ORE_OK;

    if (!streaming) {
        ore_mics_offline_config ocfg;
        memset(&ocfg, 0, sizeof(ocfg));
        ocfg.sample_rate       = wav.rate;
        ocfg.channels          = wav.channels;
        ocfg.cacgmm_rounds     = rounds;
        ocfg.enable_head_track = head_track;
        ocfg.prior             = has_prior ? &prior : NULL;

        const double t0 = now_ms();
        rc = ore_mics_join_offline(&ocfg, ptrs, wav.frames, fddt, n_fddt,
                                   out16, &wrote16, out48, prior_out ? &prior : NULL);
        ms = now_ms() - t0;
        wrote48 = wav.frames;
    } else {
        ore_mics_config scfg;
        memset(&scfg, 0, sizeof(scfg));
        scfg.sample_rate  = wav.rate;
        scfg.channels     = wav.channels;
        scfg.want_48k_out = (out_rate == 48000) ? 1 : 0;
        scfg.prior        = has_prior ? &prior : NULL;

        ore_mics * m = ore_mics_open(&scfg);
        if (!m) {
            fprintf(stderr, "mics-join: ore_mics_open failed\n");
            free(out16); free(out48); free(fddt); multi_wav_free(&wav);
            return 1;
        }
        const int chunk         = (wav.rate == 48000) ? 512 : 256;
        const int lag_16k       = (lag_ms > 0 ? lag_ms : 0) * 16;
        int       next_fddt_idx = 0;
        const double t0         = now_ms();
        for (int pos = 0; pos < wav.frames; pos += chunk) {
            const int     len = (pos + chunk <= wav.frames) ? chunk : (wav.frames - pos);
            const float * p[ORE_MICS_MAX_CHANNELS] = {
                wav.planar[0] + pos,
                wav.channels > 1 ? wav.planar[1] + pos : NULL,
                wav.channels > 2 ? wav.planar[2] + pos : NULL,
                wav.channels > 3 ? wav.planar[3] + pos : NULL,
            };
            int got16 = 0, got48 = 0;
            rc = ore_mics_process_planar(
                m, p, len,
                out16 + wrote16, cap16 - wrote16, &got16,
                out48 ? (out48 + wrote48) : NULL, out48 ? (cap48 - wrote48) : 0, out48 ? &got48 : NULL);
            if (rc != ORE_OK) break;
            wrote16 += got16;
            wrote48 += got48;

            if (fddt && n_fddt > 0) {
                const int cur16 = (wav.rate == 48000) ? ((pos + len) / 3) : (pos + len);
                const int avail = (cur16 - lag_16k) / ORE_SPEAKER_STEP_SAMPLES;
                if (avail > next_fddt_idx) {
                    int cnt = avail - next_fddt_idx;
                    if (next_fddt_idx + cnt > n_fddt) cnt = n_fddt - next_fddt_idx;
                    if (cnt > 0) {
                        ore_mics_push_fddt(m, next_fddt_idx, fddt + (size_t) next_fddt_idx * 4u, cnt);
                        next_fddt_idx += cnt;
                    }
                }
            }
        }
        if (rc == ORE_OK) {
            int f16 = 0, f48 = 0;
            ore_mics_flush(m, out16 + wrote16, cap16 - wrote16, &f16,
                           out48 ? (out48 + wrote48) : NULL, out48 ? (cap48 - wrote48) : 0, out48 ? &f48 : NULL);
            wrote16 += f16;
            wrote48 += f48;
            if (prior_out) ore_mics_export_prior(m, &prior);
        }
        ms = now_ms() - t0;
        ore_mics_close(m);

        // Trim leading STFT lookahead delay so streaming output aligns cleanly with input!
        const int lat16 = ORE_MICS_FFT_SIZE - ORE_MICS_HOP_SIZE;
        if (wrote16 > lat16) {
            const int keep16 = (wrote16 - lat16 < n16_est) ? (wrote16 - lat16) : n16_est;
            memmove(out16, out16 + lat16, (size_t) keep16 * sizeof(float));
            wrote16 = keep16;
        }
        if (out48) {
            const int lat48 = lat16 * 3;
            if (wrote48 > lat48) {
                const int keep48 = (wrote48 - lat48 < wav.frames) ? (wrote48 - lat48) : wav.frames;
                memmove(out48, out48 + lat48, (size_t) keep48 * sizeof(float));
                wrote48 = keep48;
            }
        }
    }

    if (rc != ORE_OK) {
        fprintf(stderr, "mics-join: join failed (status=%d)\n", (int) rc);
        free(out16); free(out48); free(fddt); multi_wav_free(&wav);
        return 1;
    }

    if (prior_out && ore_mics_prior_is_valid(&prior, wav.channels)) {
        FILE * pf = fopen(prior_out, "wb");
        if (pf) {
            fwrite(&prior, sizeof(prior), 1, pf);
            fclose(pf);
        }
    }

    const float * final_buf = (out_rate == 48000) ? out48 : out16;
    const int     final_n   = (out_rate == 48000) ? wrote48 : wrote16;
    const int     ok        = wav_write_mono(out_path, final_buf, final_n, out_rate, as_f32);
    if (ok) {
        printf("mics-join: mode=%s in=%dHz/%dch/%.2fs out=%dHz/1ch/%dsmp/%s voice_lock=%s wall=%.2fms\n",
               streaming ? "streaming" : "offline",
               wav.rate, wav.channels, (double) wav.frames / (double) wav.rate,
               out_rate, final_n, as_f32 ? "f32" : "i16",
               (fddt && n_fddt > 0) ? "yes" : "no", ms);
    }

    free(out16);
    free(out48);
    free(fddt);
    multi_wav_free(&wav);
    return ok ? 0 : 1;
}
