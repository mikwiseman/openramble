// ore-cli - run the engine from the command line.
//
//   ore-cli run  MODEL.gguf CLIP.wav [THREADS] [--owner-wav PATH] [--speaker-weights PATH]
//   ore-cli time MODEL.gguf CLIP.wav THREADS [REPS] [SECONDS...]
//   ore-cli dump MODEL.gguf LIST.txt [THREADS] [--owner-wav PATH] [--speaker-weights PATH]
//                                                  one WAV path per line (or CLIP.wav<TAB>OWNER.wav);
//                                                  prints name, text, tokens, confidences
//   ore-cli scribe MODEL.gguf CLIP.wav|LIST.txt [--cpu] [--show-backend]
//                                                  English with a network of ore_scribe.h, one WAV
//                                                  path per line (or CLIP.wav<TAB>what is expected);
//                                                  prints name, text, milliseconds, of them for the
//                                                  words, pieces, rounds, optionally encoder backend
//
// Environment, for testing: ORE_KERNELS names a kernel table ("generic");
// ORE_VOCABULARY is a file of words to favour, one per line; ORE_DUMP_DIR
// receives every intermediate tensor of a run as raw little-endian floats;
// ORE_SPELLING or --spelling PATH gives the table of usual spellings;
// --taught PATH is a person's dictionary, "what comes out<TAB>how they write it" a line;
// ORE_OWNER_WAV and ORE_SPEAKER_WEIGHTS enable Target-Speaker conditioning.
#include "ore.h"
#include "ore_scribe.h"
#include "tools.h"
#include <limits.h>

// Declared by the library for its tools.
ore_session * ore_session_open_kernels(const ore_model * model, int threads, const char * kernels);
typedef void (*ore_dump_fn)(void * user, const char * name, const float * data, int rows, int cols);
void          ore_session_set_dump(ore_session * s, ore_dump_fn fn, void * user);

static void dump_tensor(void * user, const char * name, const float * data, int rows, int cols) {
    char path[4096];
    snprintf(path, sizeof path, "%s/%s.f32", (const char *) user, name);
    FILE * f = fopen(path, "wb");
    if (!f) return;
    fwrite(data, sizeof(float), (size_t) rows * (size_t) cols, f);
    fclose(f);
    snprintf(path, sizeof path, "%s/%s.shape", (const char *) user, name);
    f = fopen(path, "w");
    if (f) {
        fprintf(f, "%d %d\n", rows, cols);
        fclose(f);
    }
}

static int load_vocabulary(ore_session * s, const char * path) {
    FILE * f = fopen(path, "r");
    if (!f) return 0;
    static char   buf[512][128];
    const char *  terms[512];
    int           n = 0;
    while (n < 512 && fgets(buf[n], 128, f)) {
        buf[n][strcspn(buf[n], "\r\n")] = 0;
        if (buf[n][0]) {
            terms[n] = buf[n];
            ++n;
        }
    }
    fclose(f);
    return ore_session_set_vocabulary(s, terms, n) == ORE_OK;
}

// A whole file with a zero behind it, NULL when it cannot be read.
static char * read_whole(const char * path, size_t * size) {
    FILE * f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    const long n     = ftell(f);
    char *     bytes = n >= 0 ? (char *) malloc((size_t) n + 1) : NULL;
    rewind(f);
    if (bytes && fread(bytes, 1, (size_t) n, f) != (size_t) n) {
        free(bytes);
        bytes = NULL;
    }
    fclose(f);
    if (bytes) bytes[n] = 0;
    *size = bytes ? (size_t) n : 0;
    return bytes;
}

// The session reads the table where it is, so it stays until the program ends.
static int load_spelling(ore_session * s, const char * path) {
    static char * table;
    size_t        size = 0;
    table              = read_whole(path, &size);
    return table && ore_session_set_spelling(s, table, size);
}

static int load_taught(ore_session * s, const char * path) {
    size_t size = 0, n = 1;
    char * text = read_whole(path, &size);
    if (!text) return 0;
    for (size_t i = 0; i < size; ++i) n += text[i] == '\t' || text[i] == '\r' || text[i] == '\n';
    if (n > INT_MAX || n > SIZE_MAX / sizeof(ore_taught_form)) {
        free(text);
        return 0;
    }
    ore_taught_form * forms = (ore_taught_form *) malloc(sizeof(*forms) * n);
    int               count = 0;
    for (char * form = strtok(text, "\t\r\n"); forms && form; form = strtok(NULL, "\t\r\n")) {
        forms[count++] = (ore_taught_form) { form, 1 };
    }
    const int ok = forms && ore_session_set_taught(s, forms, count) == ORE_OK;
    free(forms);
    free(text);
    return ok;
}

static int enroll_owner_wav(ore_speaker * spk, const char * owner_wav, float out_emb[ORE_SPEAKER_DIM]) {
    long    n   = 0;
    float * pcm = wav_read(owner_wav, &n);
    if (!pcm || n < ORE_SPEAKER_MIN_SAMPLES) {
        free(pcm);
        return 0;
    }
    const ore_status st = ore_speaker_embed(spk, pcm, (int) n, 0, out_emb);
    free(pcm);
    return st == ORE_OK;
}

static int apply_clip_speaker_cond(ore_session * s, ore_speaker * spk, const float * owner_emb,
                                   const float * pcm, int n_samples) {
    if (!spk || !owner_emb) {
        return ore_session_set_speaker_cond(s, NULL, NULL, 0) == (int) ORE_OK;
    }
    const int max_steps = (n_samples / ORE_SPEAKER_STEP_SAMPLES) + 16;
    float *   fddt      = (float *) malloc((size_t) max_steps * ORE_SPEAKER_FDDT_DIM * sizeof(float));
    if (!fddt) return 0;
    int              fddt_T = 0;
    const ore_status bst    = ore_speaker_build_fddt(spk, pcm, n_samples, owner_emb, fddt, max_steps, &fddt_T);
    int              ok     = 0;
    if (bst == ORE_OK) {
        ok = (ore_session_set_speaker_cond(s, owner_emb, fddt, fddt_T) == (int) ORE_OK);
    }
    free(fddt);
    return ok;
}

static int scribe_clip(ore_scribe * s, char * path, int show_backend) {
    char * expected = strchr(path, '\t');
    if (expected) *expected++ = 0;
    ore_scribe_expect(s, expected);
    long         n    = 0;
    float *      pcm  = wav_read(path, &n);
    const char * name = strrchr(path, '/');
    const int    gpu  = ore_scribe_uses_gpu(s);  // a timeout may retire it during this reading
    const double t0   = now_ms();
    const int    ok   = pcm && n <= 35 * 16000 && ore_scribe_run(s, pcm, (int) n, "en") == ORE_OK;
    ore_scribe_timings took;
    ore_scribe_last_timings(s, &took);
    if (ok) printf("%s\t%s\t%.0f\t%.0f\t%d\t%d%s\n", name ? name + 1 : path, ore_scribe_text(s), now_ms() - t0,
                   took.words_ms, took.pieces, took.rounds,
                   !show_backend ? "" : took.graphics ? "\tgraphics" : "\tprocessor");
    else fprintf(stderr, "cannot read %s\n", path);
    free(pcm);
    // Very short inputs skip the encoder and have no decoding rounds.
    const int failed = ok && gpu && took.rounds && !took.graphics;
    if (failed) fprintf(stderr, "the graphics processor failed in %s\n", path);
    return ok && !failed;
}

static int scribe(const char * model, char * path, int cpu, int show_backend) {
    const char *       err = NULL;
    ore_scribe_model * m   = ore_scribe_model_open(model, &err);
    ore_scribe *       s   = ore_scribe_open(m, 0);
    if (!s) {
        fprintf(stderr, "cannot open %s: %s\n", model, err ? err : "no memory");
        return 1;
    }
    if (cpu) ore_scribe_set_gpu_enabled(s, 0);
    const size_t len = strlen(path);
    int          ok  = 1;
    if (len > 4 && strcmp(path + len - 4, ".wav") == 0) {
        ok = scribe_clip(s, path, show_backend);
    } else {
        FILE * f = fopen(path, "r");
        char   line[4096];
        ok = f != NULL;
        while (f && fgets(line, sizeof line, f)) {
            line[strcspn(line, "\r\n")] = 0;
            if (line[0]) ok &= scribe_clip(s, line, show_backend);
        }
        if (f) fclose(f);
    }
    ore_scribe_close(s);
    ore_scribe_model_close(m);
    return !ok;
}

// "en,ru": the languages of the person's keyboards.
static int set_languages(ore_session * s, char * list) {
    const char * codes[16];
    int          n = 0;
    for (char * code = strtok(list, ","); code && n < 16; code = strtok(NULL, ",")) codes[n++] = code;
    return ore_session_set_languages(s, codes, n) == ORE_OK;
}

int main(int argc, char ** argv) {
    if (argc >= 4 && strcmp(argv[1], "scribe") == 0) {
        int cpu = 0, show_backend = 0;
        for (int i = 4; i < argc; ++i) {
            if (!strcmp(argv[i], "--cpu")) cpu = 1;
            else if (!strcmp(argv[i], "--show-backend")) show_backend = 1;
            else return 2;
        }
        return scribe(argv[2], argv[3], cpu, show_backend);
    }
    const char * owner_wav        = getenv("ORE_OWNER_WAV");
    const char * speaker_weights  = getenv("ORE_SPEAKER_WEIGHTS");
    const char * beam_arg         = getenv("ORE_BEAM");
    const char * blank_bias_arg   = getenv("ORE_BLANK_BIAS");
    const char * token_reward_arg = getenv("ORE_TOKEN_REWARD");
    const char * lm_path          = getenv("ORE_LM");
    const char * lm_weight_arg    = getenv("ORE_LM_WEIGHT");
    const char * lm_bonus_arg     = getenv("ORE_LM_BONUS");
    const char * spelling_path    = getenv("ORE_SPELLING");
    const char * taught_path      = NULL;
    char *       languages        = NULL;
    int          marks            = 1;
    if (owner_wav && !*owner_wav) owner_wav = NULL;
    if (speaker_weights && !*speaker_weights) speaker_weights = NULL;
    if (beam_arg && !*beam_arg) beam_arg = NULL;
    if (blank_bias_arg && !*blank_bias_arg) blank_bias_arg = NULL;
    if (token_reward_arg && !*token_reward_arg) token_reward_arg = NULL;
    if (lm_path && !*lm_path) lm_path = NULL;
    if (lm_weight_arg && !*lm_weight_arg) lm_weight_arg = NULL;
    if (lm_bonus_arg && !*lm_bonus_arg) lm_bonus_arg = NULL;
    if (spelling_path && !*spelling_path) spelling_path = NULL;

    // Extract optional CLI flags while keeping all positional arguments 100% backward-compatible.
    char ** pos  = (char **) malloc((size_t) (argc + 1) * sizeof(char *));
    int     npos = 0;
    if (!pos) return 1;
    pos[npos++] = argv[0];
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--owner-wav") == 0 && i + 1 < argc) {
            owner_wav = argv[++i];
        } else if (strcmp(argv[i], "--speaker-weights") == 0 && i + 1 < argc) {
            speaker_weights = argv[++i];
        } else if (strcmp(argv[i], "--beam") == 0 && i + 1 < argc) {
            beam_arg = argv[++i];
        } else if (strcmp(argv[i], "--blank-bias") == 0 && i + 1 < argc) {
            blank_bias_arg = argv[++i];
        } else if (strcmp(argv[i], "--token-reward") == 0 && i + 1 < argc) {
            token_reward_arg = argv[++i];
        } else if (strcmp(argv[i], "--lm") == 0 && i + 1 < argc) {
            lm_path = argv[++i];
        } else if (strcmp(argv[i], "--lm-weight") == 0 && i + 1 < argc) {
            lm_weight_arg = argv[++i];
        } else if (strcmp(argv[i], "--lm-bonus") == 0 && i + 1 < argc) {
            lm_bonus_arg = argv[++i];
        } else if (strcmp(argv[i], "--spelling") == 0 && i + 1 < argc) {
            spelling_path = argv[++i];
        } else if (strcmp(argv[i], "--taught") == 0 && i + 1 < argc) {
            taught_path = argv[++i];
        } else if (strcmp(argv[i], "--languages") == 0 && i + 1 < argc) {
            languages = argv[++i];
        } else if (strcmp(argv[i], "--no-marks") == 0) {
            marks = 0;
        } else {
            pos[npos++] = argv[i];
        }
    }
    pos[npos] = NULL;

    if (npos < 4) {
        fprintf(stderr,
                "usage: ore-cli run|time|dump MODEL.gguf CLIP.wav|LIST.txt [THREADS] [REPS] [SECONDS...] "
                "[--beam N] [--blank-bias F] [--token-reward F] [--lm PATH] [--lm-weight F] [--lm-bonus F] "
                "[--spelling PATH] [--taught PATH] [--languages en,ru] [--no-marks] [--owner-wav PATH] [--speaker-weights PATH]\n");
        free(pos);
        return 2;
    }
    const char * mode    = pos[1];
    const int    threads = npos > 4 ? atoi(pos[4]) : 0;
    const char * err     = NULL;
    double       t0      = now_ms();
    ore_model *  m       = ore_model_open(pos[2], &err);
    if (!m) {
        fprintf(stderr, "cannot open the model: %s\n", err);
        free(pos);
        return 1;
    }
    const char *  kn = getenv("ORE_KERNELS");
    ore_session * s  = ore_session_open_kernels(m, threads, (kn && *kn) ? kn : NULL);
    if (!s) {
        fprintf(stderr, "cannot open a session\n");
        ore_model_close(m);
        free(pos);
        return 1;
    }
    const double load_ms = now_ms() - t0;
    const char * vocab   = getenv("ORE_VOCABULARY");
    if (vocab && *vocab && !load_vocabulary(s, vocab)) {
        fprintf(stderr, "cannot read %s\n", vocab);
        ore_session_close(s);
        ore_model_close(m);
        free(pos);
        return 1;
    }
    const char * unread = spelling_path && !load_spelling(s, spelling_path) ? spelling_path
                          : taught_path && !load_taught(s, taught_path)     ? taught_path
                                                                            : NULL;
    if (unread) {
        fprintf(stderr, "cannot read the spelling table or taught forms\n");
        ore_session_close(s);
        ore_model_close(m);
        free(pos);
        return 1;
    }
    const char * dd = getenv("ORE_DUMP_DIR");
    if (dd && *dd) ore_session_set_dump(s, dump_tensor, (void *) dd);
    if (!marks) ore_session_set_marks(s, 0);
    if (languages) set_languages(s, languages);
    if (beam_arg && *beam_arg) ore_session_set_beam_width(s, atoi(beam_arg));
    if (blank_bias_arg && *blank_bias_arg) ore_session_set_blank_bias(s, (float) atof(blank_bias_arg));
    if (token_reward_arg && *token_reward_arg) ore_session_set_token_reward(s, (float) atof(token_reward_arg));

    ore_bpe_lm * bpe_lm = NULL;
    if (lm_path) {
        const char * lm_err = NULL;
        bpe_lm              = ore_bpe_lm_open(lm_path, &lm_err);
        if (!bpe_lm) {
            fprintf(stderr, "cannot open BPE LM %s: %s\n", lm_path, lm_err ? lm_err : "error");
            ore_session_close(s);
            ore_model_close(m);
            free(pos);
            return 1;
        }
        const float lm_w = (lm_weight_arg && *lm_weight_arg) ? (float) atof(lm_weight_arg) : 0.20f;
        const float lm_b = (lm_bonus_arg && *lm_bonus_arg) ? (float) atof(lm_bonus_arg) : 0.0f;
        ore_session_set_bpe_lm(s, bpe_lm, lm_w, lm_b);
    }

    ore_speaker * spk             = NULL;
    float         global_emb[ORE_SPEAKER_DIM];
    int           has_global_emb  = 0;
    if (owner_wav && !speaker_weights) {
        fprintf(stderr, "--owner-wav requires --speaker-weights (or ORE_SPEAKER_WEIGHTS)\n");
        ore_bpe_lm_close(bpe_lm);
        ore_session_close(s);
        ore_model_close(m);
        free(pos);
        return 2;
    }
    if (speaker_weights) {
        const char * spk_err = NULL;
        spk                  = ore_speaker_open(speaker_weights, threads, &spk_err);
        if (!spk) {
            fprintf(stderr, "cannot open speaker weights %s: %s\n", speaker_weights, spk_err ? spk_err : "error");
            ore_bpe_lm_close(bpe_lm);
            ore_session_close(s);
            ore_model_close(m);
            free(pos);
            return 1;
        }
        if (owner_wav) {
            if (!enroll_owner_wav(spk, owner_wav, global_emb)) {
                fprintf(stderr, "cannot enroll owner wav %s\n", owner_wav);
                ore_speaker_close(spk);
                ore_bpe_lm_close(bpe_lm);
                ore_session_close(s);
                ore_model_close(m);
                free(pos);
                return 1;
            }
            has_global_emb = 1;
        }
    }

    if (strcmp(mode, "dump") == 0) {
        FILE * list = fopen(pos[3], "r");
        if (!list) {
            fprintf(stderr, "cannot read %s\n", pos[3]);
            ore_speaker_close(spk);
            ore_bpe_lm_close(bpe_lm);
            ore_session_close(s);
            ore_model_close(m);
            free(pos);
            return 1;
        }
        char   line[8192];
        char   cached_owner_path[4096] = { 0 };
        float  cached_emb[ORE_SPEAKER_DIM];
        int    has_cached_emb = 0;
        double enc = 0, dec = 0;
        long   total = 0;
        while (fgets(line, sizeof line, list)) {
            line[strcspn(line, "\r\n")] = 0;
            if (!line[0]) continue;
            char *       tab        = strchr(line, '\t');
            const char * clip_path  = line;
            const char * line_owner = NULL;
            if (tab) {
                *tab       = 0;
                line_owner = tab + 1;
                if (!line_owner[0] || strcmp(line_owner, "-") == 0) line_owner = NULL;
            }
            long         n    = 0;
            float *      pcm  = wav_read(clip_path, &n);
            const char * name = strrchr(clip_path, '/');
            name              = name ? name + 1 : clip_path;
            if (!pcm) {
                printf("%s\tUNREADABLE\n", name);
                continue;
            }
            if (n > 16000 * 28 && !getenv("ORE_WHOLE")) n = 16000 * 28;  // ORE_WHOLE: clips of any length
            if (spk) {
                const float * active_emb = NULL;
                if (tab) {
                    if (line_owner) {
                        if (!has_cached_emb || strcmp(cached_owner_path, line_owner) != 0) {
                            if (enroll_owner_wav(spk, line_owner, cached_emb)) {
                                snprintf(cached_owner_path, sizeof cached_owner_path, "%s", line_owner);
                                has_cached_emb = 1;
                            } else {
                                has_cached_emb = 0;
                            }
                        }
                        if (has_cached_emb) active_emb = cached_emb;
                    }
                } else if (has_global_emb) {
                    active_emb = global_emb;
                }
                if (!apply_clip_speaker_cond(s, spk, active_emb, pcm, (int) n)) {
                    printf("%s\tFAILED\n", name);
                    free(pcm);
                    continue;
                }
            }
            if (ore_run(s, pcm, (int) n) != ORE_OK) {
                printf("%s\tFAILED\n", name);
                free(pcm);
                continue;
            }
            ore_timings tm;
            ore_last_timings(s, &tm);
            enc += tm.encode_ms;
            dec += tm.decode_ms;
            total += n;
            printf("%s\t%s\t", name, ore_text(s));
            const int nt = ore_token_count(s);
            for (int i = 0; i < nt; ++i) {
                ore_token t;
                ore_token_at(s, i, &t);
                printf("%d@%lld ", (int) t.id, (long long) t.t0_ms);
            }
            printf("\t");
            for (int i = 0; i < nt; ++i) {
                ore_token t;
                ore_token_at(s, i, &t);
                printf("%.6f ", t.confidence);
            }
            printf("\n");
            free(pcm);
        }
        fclose(list);
        fprintf(stderr, "audio %.0f s  encode %.0f ms  decode %.0f ms\n", total / 16000.0, enc, dec);
    } else {
        long    n   = 0;
        float * pcm = wav_read(pos[3], &n);
        if (!pcm || n < 1600) {
            fprintf(stderr, "cannot read %s\n", pos[3]);
            free(pcm);
            ore_speaker_close(spk);
            ore_bpe_lm_close(bpe_lm);
            ore_session_close(s);
            ore_model_close(m);
            free(pos);
            return 1;
        }
        if (strcmp(mode, "run") == 0) {
            if (has_global_emb && !apply_clip_speaker_cond(s, spk, global_emb, pcm, (int) n)) {
                fprintf(stderr, "failed to set speaker conditioning\n");
                free(pcm);
                ore_speaker_close(spk);
                ore_bpe_lm_close(bpe_lm);
                ore_session_close(s);
                ore_model_close(m);
                free(pos);
                return 1;
            }
            const ore_status st = ore_run(s, pcm, (int) n);
            if (st != ORE_OK) {
                fprintf(stderr, "run failed (%d)\n", (int) st);
                free(pcm);
                ore_speaker_close(spk);
                ore_bpe_lm_close(bpe_lm);
                ore_session_close(s);
                ore_model_close(m);
                free(pos);
                return 1;
            }
            ore_timings tm;
            ore_last_timings(s, &tm);
            printf("%s\n", ore_text(s));
            fprintf(stderr, "%.1f s of audio; load %.0f ms, mel %.1f, encode %.1f, decode %.1f ms; %s, %d threads\n",
                    n / 16000.0, load_ms, tm.mel_ms, tm.encode_ms, tm.decode_ms, ore_session_kernels(s),
                    ore_session_threads(s));
        } else {
            const int reps = npos > 5 ? atoi(pos[5]) : 3;
            printf("ore %s, %s, threads %d, load %.0f ms\n", ore_version(), ore_session_kernels(s), ore_session_threads(s),
                   load_ms);
            printf("seconds | wall min | median |  mel | encode | decode | chars\n");
            const double defaults[] = { 2, 4, 8, 16, 30 };
            const int    nl         = npos > 6 ? npos - 6 : 5;
            for (int li = 0; li < nl; ++li) {
                const double secs = npos > 6 ? atof(pos[6 + li]) : defaults[li];
                long         cn   = 0;
                float *      clip = clip_of(pcm, n, secs, &cn);
                if (has_global_emb && !apply_clip_speaker_cond(s, spk, global_emb, clip, (int) cn)) {
                    fprintf(stderr, "failed to set speaker conditioning\n");
                    free(clip);
                    free(pcm);
                    ore_speaker_close(spk);
                    ore_bpe_lm_close(bpe_lm);
                    ore_session_close(s);
                    ore_model_close(m);
                    free(pos);
                    return 1;
                }
                double       walls[64];
                ore_timings  best = { 0, 0, 0 };
                size_t       chars = 0;
                for (int r = 0; r < reps + 1 && r < 64; ++r) {
                    const double a  = now_ms();
                    const int    st = (int) ore_run(s, clip, (int) cn);
                    const double b  = now_ms();
                    if (st != ORE_OK) {
                        fprintf(stderr, "run failed %d\n", st);
                        free(clip);
                        free(pcm);
                        ore_speaker_close(spk);
                        ore_bpe_lm_close(bpe_lm);
                        ore_session_close(s);
                        ore_model_close(m);
                        free(pos);
                        return 1;
                    }
                    if (r >= 1) {
                        walls[r - 1] = b - a;
                        if (r == 1 || b - a <= walls[0]) ore_last_timings(s, &best);
                        chars = strlen(ore_text(s));
                    }
                }
                qsort(walls, (size_t) reps, sizeof(double), cmp_double);
                printf("%7.1f | %8.1f | %6.1f | %4.1f | %6.1f | %6.1f | %zu\n", secs, walls[0], walls[reps / 2],
                       best.mel_ms, best.encode_ms, best.decode_ms, chars);
                fflush(stdout);
                free(clip);
            }
        }
        free(pcm);
    }
    ore_speaker_close(spk);
    ore_bpe_lm_close(bpe_lm);
    ore_session_close(s);
    ore_model_close(m);
    free(pos);
    return 0;
}
