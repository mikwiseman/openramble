// Keeps one known voice in a recording: WeSep's network (BSRNN) in plain C, one channel, 16 kHz.
#pragma once
typedef struct voice_cleaner voice_cleaner;
voice_cleaner * voice_cleaner_open(const char * path);                       // weights from export.py; null when the file is wrong
void voice_cleaner_close(voice_cleaner * c);
// The voice to keep, 192 numbers from up to ten seconds of the owner alone. Returns 0 when it worked.
int voice_cleaner_owner(const voice_cleaner * c, const float * sample, int n, float * owner);
// out has n numbers. threads: 1, 2 or 4. Returns 0 when it worked.
int voice_cleaner_run(const voice_cleaner * c, const float * sound, int n, const float * owner, float * out, int threads);

// The same while the sound still comes in: every `piece` seconds it cleans what has come, looking `after` seconds ahead,
// and goes on from what it knows. So after the last word only the rest is left to do. `hear` works on the caller's thread.
typedef struct voice_cleaner_take voice_cleaner_take;
voice_cleaner_take * voice_cleaner_begin(const voice_cleaner * c, const float * owner, float piece, float after, int threads);
int voice_cleaner_hear(voice_cleaner_take * t, const float * sound, int n);
int voice_cleaner_finish(voice_cleaner_take * t, float * out);               // out has all numbers heard. Call `forget` after it.
void voice_cleaner_forget(voice_cleaner_take * t);
