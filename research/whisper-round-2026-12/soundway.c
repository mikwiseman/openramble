// soundway on | off | show : puts the Mac's sound output and input on Zoom's virtual device (its output comes back as its input), and back to what they were.
#include <CoreAudio/CoreAudio.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
static AudioObjectPropertyAddress A(AudioObjectPropertySelector s) { AudioObjectPropertyAddress a = {s, kAudioObjectPropertyScopeGlobal, 0}; return a; }
static void text(AudioObjectID d, AudioObjectPropertySelector k, char *o) { CFStringRef s = 0; UInt32 q = sizeof s; AudioObjectPropertyAddress a = A(k); o[0] = 0; if (!AudioObjectGetPropertyData(d, &a, 0, 0, &q, &s) && s) { CFStringGetCString(s, o, 300, kCFStringEncodingUTF8); CFRelease(s); } }
static AudioObjectID find(AudioObjectPropertySelector k, const char *want) { AudioObjectID ids[64]; UInt32 q = sizeof ids; AudioObjectPropertyAddress a = A(kAudioHardwarePropertyDevices); char b[300]; if (AudioObjectGetPropertyData(1, &a, 0, 0, &q, ids)) return 0; for (UInt32 i = 0; i < q / 4; i++) { text(ids[i], k, b); if (!strcmp(b, want)) return ids[i]; } return 0; }
static AudioObjectID now(AudioObjectPropertySelector k) { AudioObjectID d = 0; UInt32 q = 4; AudioObjectPropertyAddress a = A(k); AudioObjectGetPropertyData(1, &a, 0, 0, &q, &d); return d; }
static int set(AudioObjectPropertySelector k, AudioObjectID d) { AudioObjectPropertyAddress a = A(k); return d ? AudioObjectSetPropertyData(1, &a, 0, 0, 4, &d) : -1; }
int main(int c, char **v) {
    char f[600], in[300], out[300]; snprintf(f, sizeof f, "%s/.ramble-sound-before", getenv("HOME")); const char *w = c > 1 ? v[1] : "show";
    if (!strcmp(w, "on")) { AudioObjectID z = find(kAudioObjectPropertyName, "ZoomAudioDevice"); if (!z) { puts("Zoom's virtual device is not there"); return 1; }
        if (now(kAudioHardwarePropertyDefaultInputDevice) != z || now(kAudioHardwarePropertyDefaultOutputDevice) != z) { FILE *o = fopen(f, "wx"); if (!o) { puts("already on: run off first"); return 1; } text(now(kAudioHardwarePropertyDefaultInputDevice), kAudioDevicePropertyDeviceUID, in); text(now(kAudioHardwarePropertyDefaultOutputDevice), kAudioDevicePropertyDeviceUID, out); fprintf(o, "%s\n%s\n", in, out); fclose(o); }
        if (set(kAudioHardwarePropertyDefaultInputDevice, z) || set(kAudioHardwarePropertyDefaultOutputDevice, z)) { puts("could not set"); return 1; } }
    else if (!strcmp(w, "off")) { FILE *o = fopen(f, "r"); if (!o || !fgets(in, 300, o) || !fgets(out, 300, o)) { puts("nothing to put back"); return 1; } fclose(o); in[strcspn(in, "\n")] = 0; out[strcspn(out, "\n")] = 0;
        int e = set(kAudioHardwarePropertyDefaultInputDevice, find(kAudioDevicePropertyDeviceUID, in)) | set(kAudioHardwarePropertyDefaultOutputDevice, find(kAudioDevicePropertyDeviceUID, out)); if (e) { puts("could not put back"); return 1; } remove(f); }
    text(now(kAudioHardwarePropertyDefaultInputDevice), kAudioObjectPropertyName, in); text(now(kAudioHardwarePropertyDefaultOutputDevice), kAudioObjectPropertyName, out); printf("input: %s\noutput: %s\n", in, out); return 0; }
