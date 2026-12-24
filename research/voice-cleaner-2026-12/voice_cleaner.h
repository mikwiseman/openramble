// Keeps one known voice in a recording: PS4's network (BSRNN) in plain C, one channel, 16 kHz.
#pragma once
typedef struct voice_cleaner voice_cleaner;
voice_cleaner * voice_cleaner_open(const char * path);                       // weights from export.py; null when the file is wrong
void voice_cleaner_close(voice_cleaner * c);
// owner: 192 numbers from export.py's voice step. out has n numbers. threads: 1, 2 or 4. Returns 0 when it worked.
int voice_cleaner_run(const voice_cleaner * c, const float * sound, int n, const float * owner, float * out, int threads);
