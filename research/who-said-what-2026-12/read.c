// Reads pieces of a recording as the app does, with the time of every word:
//   read MODEL.gguf SOUND.wav CUTS THREADS > READING.jsonl
// SOUND is 16 kHz, one channel, 16 bits. A line of CUTS is the first and the last frame of a piece.
// A line of the result is {"a": first frame, "b": last frame, "text": "...", "words": [[word, start, end], ...]}, in seconds
// of the recording.
// Build on Linux: cc -O2 -DORE_NO_METAL -I engine/include -I engine/tools read.c LIBORE.a -lm -lpthread -o read
#include "ore.h"
#include "tools.h"

static void put(const char * text) {
    putchar('"');
    for (; *text; ++text) {
        if (*text == '"' || *text == '\\') putchar('\\');
        if ((unsigned char) *text >= 32) putchar(*text);
    }
    putchar('"');
}

int main(int count, char ** given) {
    if (count != 5) return 2;
    const char * wrong = 0;
    ore_model * model = ore_model_open(given[1], &wrong);
    if (!model) {
        fprintf(stderr, "%s\n", wrong);
        return 1;
    }
    ore_session * session = ore_session_open(model, atoi(given[4]));
    long frames = 0, first, last;
    float * sound = wav_read(given[2], &frames);
    FILE * cuts = fopen(given[3], "r");
    if (!sound || !cuts) return 1;
    while (fscanf(cuts, "%ld %ld", &first, &last) == 2) {
        if (last > frames) last = frames;
        if (ore_run(session, sound + first, (int) (last - first)) != ORE_OK) {
            fprintf(stderr, "a piece was not read: %ld\n", first);
            return 1;
        }
        printf("{\"a\":%ld,\"b\":%ld,\"text\":", first, last);
        put(ore_text(session));
        printf(",\"words\":[");
        const double start = first / 16000.0;
        for (int i = 0; i < ore_word_count(session); i++) {
            ore_word word;
            ore_word_at(session, i, &word);
            printf(i ? ",[" : "[");
            put(word.text);
            printf(",%.3f,%.3f]", start + word.t0_ms / 1000.0, start + word.t1_ms / 1000.0);
        }
        printf("]}\n");
        fflush(stdout);
    }
    return 0;
}
