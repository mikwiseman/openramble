// ore_bench_runner.c - Manifest runner for the ORE Evaluation Board.
//
// Contract matches all rival runners: model loaded once, WAV read outside the
// clock, JSONL output per clip, measured externally under `/usr/bin/time -l`
// (macOS) or `/usr/bin/time -v` (Linux).
//
// Usage:
//   ore_bench_runner --model MODEL.gguf [--kernels metal|neon|avx2|...] [--threads N]
//                    [--beam N] [--idle-ms MS] [--freeze-ms MS] [--prewarm]
//                    MANIFEST.jsonl OUT.jsonl
#include "ore.h"
#include "tools.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
static void sleep_ms(int ms) { if (ms > 0) Sleep((DWORD) ms); }
#else
#include <unistd.h>
static void sleep_ms(int ms) { if (ms > 0) usleep((useconds_t) ms * 1000u); }
#endif

ore_session * ore_session_open_kernels(const ore_model * model, int threads, const char * kernels);

static void write_json_str(FILE * f, const char * s) {
    fputc('"', f);
    for (; *s; ++s) {
        unsigned char c = (unsigned char) *s;
        if (c == '"' || c == '\\') { fputc('\\', f); fputc(c, f); }
        else if (c == '\n') fputs("\\n", f);
        else if (c == '\r') fputs("\\r", f);
        else if (c == '\t') fputs("\\t", f);
        else if (c < 0x20) fprintf(f, "\\u%04x", c);
        else fputc(c, f);
    }
    fputc('"', f);
}

static int extract_field(const char * line, const char * key, char * dst, size_t cap) {
    char pat[64];
    snprintf(pat, sizeof pat, "\"%s\"", key);
    const char * p = strstr(line, pat);
    if (!p) return 0;
    p += strlen(pat);
    while (*p == ' ' || *p == ':' || *p == '\t') ++p;
    if (*p != '"') return 0;
    ++p;
    size_t n = 0;
    while (*p && *p != '"' && n + 1 < cap) {
        if (*p == '\\' && p[1]) {
            ++p;
            if (*p == 'n') dst[n++] = '\n';
            else if (*p == 't') dst[n++] = '\t';
            else dst[n++] = *p;
        } else {
            dst[n++] = *p;
        }
        ++p;
    }
    dst[n] = 0;
    return *p == '"';
}

int main(int argc, char ** argv) {
    const char * model_path  = NULL;
    const char * kernels     = NULL;
    int          threads     = 0;
    int          beam        = 1;
    int          idle_ms     = 0;
    int          freeze_ms   = 0;
    int          use_prewarm = 0;
    const char * pos[2]      = { NULL, NULL };
    int          npos        = 0;

    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--model") == 0 && i + 1 < argc) model_path = argv[++i];
        else if (strcmp(argv[i], "--kernels") == 0 && i + 1 < argc) kernels = argv[++i];
        else if (strcmp(argv[i], "--threads") == 0 && i + 1 < argc) threads = atoi(argv[++i]);
        else if (strcmp(argv[i], "--beam") == 0 && i + 1 < argc) beam = atoi(argv[++i]);
        else if (strcmp(argv[i], "--idle-ms") == 0 && i + 1 < argc) idle_ms = atoi(argv[++i]);
        else if (strcmp(argv[i], "--freeze-ms") == 0 && i + 1 < argc) freeze_ms = atoi(argv[++i]);
        else if (strcmp(argv[i], "--prewarm") == 0) use_prewarm = 1;
        else if (npos < 2) pos[npos++] = argv[i];
    }
    if (!model_path || npos != 2) {
        fprintf(stderr, "usage: ore_bench_runner --model M.gguf [--kernels K] [--threads N] [--beam B] [--idle-ms MS] [--freeze-ms MS] [--prewarm] MANIFEST OUT\n");
        return 2;
    }

    const char * err = NULL;
    double t0 = now_ms();
    ore_model * m = ore_model_open(model_path, &err);
    if (!m) { fprintf(stderr, "open failed: %s\n", err ? err : "?"); return 1; }
    ore_session * s = ore_session_open_kernels(m, threads, (kernels && *kernels) ? kernels : NULL);
    if (!s) { fprintf(stderr, "session open failed\n"); ore_model_close(m); return 1; }
    if (beam > 1) ore_session_set_beam_width(s, beam);
    double load_s = (now_ms() - t0) / 1000.0;

    FILE * mf = fopen(pos[0], "r");
    FILE * of = fopen(pos[1], "w");
    if (!mf || !of) { fprintf(stderr, "cannot open manifest or output\n"); return 1; }

    fprintf(stderr, "load_seconds %.3f (%s, %d threads)\n", load_s, ore_session_kernels(s), ore_session_threads(s));
    fprintf(of, "{\"id\":\"__load__\",\"load_seconds\":%.6f,\"runner\":\"ore %s\",\"kernels\":\"%s\",\"threads\":%d,\"beam\":%d}\n",
            load_s, ore_version(), ore_session_kernels(s), ore_session_threads(s), beam);
    fflush(of);

    char line[8192];
    int row_idx = 0;
    while (fgets(line, sizeof line, mf)) {
        char id[512], path[4096];
        if (!extract_field(line, "id", id, sizeof id) || !extract_field(line, "path", path, sizeof path)) continue;
        long n = 0;
        float * pcm = wav_read(path, &n);
        if (!pcm) { fprintf(stderr, "cannot read wav: %s\n", path); continue; }

        if (row_idx > 0 && idle_ms > 0) sleep_ms(idle_ms);
        double t_keyup = now_ms();
        if (row_idx > 0 && freeze_ms > 0) {
            if (use_prewarm) ore_session_prewarm_gpu(s);
            sleep_ms(freeze_ms);
        }
        double t_run0 = now_ms();
        ore_status st = ore_run(s, pcm, (int) n);
        double t_done = now_ms();
        ore_timings tm;
        ore_last_timings(s, &tm);
        const char * text = (st == ORE_OK) ? ore_text(s) : "";

        fprintf(of, "{\"id\":");
        write_json_str(of, id);
        fprintf(of, ",\"text\":");
        write_json_str(of, text);
        fprintf(of, ",\"audio_seconds\":%.6f,\"wall_seconds\":%.6f,\"keyup_seconds\":%.6f,\"mel_ms\":%.3f,\"encode_ms\":%.3f,\"decode_ms\":%.3f}\n",
                (double) n / 16000.0, (t_done - t_run0) / 1000.0, (t_done - t_keyup) / 1000.0,
                tm.mel_ms, tm.encode_ms, tm.decode_ms);
        fflush(of);
        free(pcm);
        ++row_idx;
    }

    fclose(mf);
    fclose(of);
    ore_session_close(s);
    ore_model_close(m);
    return 0;
}
