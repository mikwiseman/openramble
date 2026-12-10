# Uncut 45-second café demo shot list

This script specifies one continuous, uncut 45-second recording in a real café for the Product Hunt gallery video, Tweet 1 of the X thread, and the GitHub README preview. Every beat proves one concrete claim on camera with zero cuts, zero speedups, and zero post-production edits to the transcript.

## Recording setup and rules

- **Hardware:** MacBook Pro (Apple Silicon) running OpenRamble v4 (`[V4_VERSION]`, 4-bit `Q4_K_M` model, `[V4_NUMBER]` MB) with a real live microphone (MacBook built-in mic or AirPods; name the exact mic in the corner caption).
- **Capture layout:** Screen recording at 1920 x 1080 (60 fps) with a small circular or rounded camera picture-in-picture showing Mik sitting in an active café with people talking at the next table behind him. Keep the raw room audio track audible so viewers clearly hear the café chatter and the next table talking.
- **On-screen windows:**
  - Left side: Clean plain editor or Claude Code terminal window at large font size (22 pt) so every typed character is readable on a phone screen.
  - Top-right corner: Large digital stopwatch showing the active dictation take duration, plus macOS menu bar Wi-Fi icon clearly visible.
  - Bottom-right corner: Small live latency badge (or OpenRamble log tail) displaying the real key-release time in milliseconds.
- **No deception rule:** One continuous recording from 0:00 to 0:45. Never edit out latency, never mute the room track during Beat 3, and never fake the 10:00 timer. Start a genuine continuous hands-free dictation take 9 minutes and 48 seconds before hitting record so the viewer watches the real take timer cross 10:00 live on screen.

## Four-beat uncut shot list

### Beat 1 (0:00 to 0:08): Wi-Fi off

- **Action on screen:** Click the macOS menu bar Wi-Fi icon and toggle Wi-Fi completely off (gray crossed-out icon remains visible in the menu bar for the rest of the video).
- **Audio:** Natural café background hum and voices at nearby tables.
- **Caption overlay (top left, plain text):** `Wi-Fi off. Running 100% offline on Mac.`
- **What this proves:** Zero cloud APIs, zero server latency, zero audio leaving the laptop.

### Beat 2 (0:08 to 0:18): Timer crosses 10:00 without stopping

- **Action on screen:** Bring focus to the active OpenRamble hands-free dictation take already running at `09:57`. Speak one calm sentence while the stopwatch ticks `09:58`, `09:59`, `10:00`, `10:01`, `10:02` with OpenRamble still listening smoothly and showing live words from the earlier minutes intact.
- **Spoken line:** "We are past ten minutes in this take and OpenRamble is still streaming locally without cutting me off."
- **Caption overlay:** `No 10-minute cap. Still listening past 10:00.`
- **What this proves:** Unlike cloud tools and built-in agent voice modes that stop at 5 to 20 minutes or drop the take on silence, OpenRamble streams indefinitely and preserves every word locally.

### Beat 3 (0:18 to 0:31): Next table talking silently ignored

- **Action on screen:** Mik stops speaking for 10 full seconds while keeping dictation active (hands visible resting near the laptop, mouth closed in the camera bubble). The people at the next table continue talking clearly enough that the viewer hears real human speech on the video's audio track. OpenRamble's audio level bar moves slightly with the room chatter, and the cursor types zero words.
- **Audio:** Unedited café microphone audio with audible voices from the next table.
- **Caption overlay:** `You pause. Next table keeps talking. Nothing typed.`
- **What this proves:** OpenRamble follows the closer voice at the microphone without voice enrollment and stays quiet during real pauses.

### Beat 4 (0:31 to 0:45): Hard developer terms and sub-100 ms finish

- **Action on screen:** Mik speaks one natural developer prompt containing four hard terms and one spoken self-correction, then stops the take. The final text lands cleanly at the cursor in under 100 ms (`[V4_NUMBER]` ms displayed from the app's real release-to-paste log).
- **Spoken line:** "Um, let's compare Qwen 3, Claude, and, uh, scratch that, compare Qwen 3, Claude, Gemini, and push the TestFlight build tonight."
- **Text that lands at cursor:** `Let's compare Qwen 3, Claude, Gemini, and push the TestFlight build tonight.`
- **Caption overlay (0:40 to 0:45):** `Landed in [V4_NUMBER] ms. Free, MIT code, CC BY 4.0 weights. waiwai.is/ramble`
- **What this proves:** Offline technical spelling (`Qwen 3`, `Claude`, `Gemini`, `TestFlight`), deterministic Clean Verbatim ("um", "uh", "scratch that" gone with nothing reworded), and sub-100 ms key-release latency in one shot.

## Pre-shoot verification checklist

1. Verify the personal dictionary or built-in developer dictionary has `Qwen 3`, `Claude`, `Gemini`, and `TestFlight` active before shooting, and note in the video description that built-in offline developer terms are enabled by default.
2. Do one 30-second audio check in the café first so Mik's voice is clearly louder at the mic than the next table (aim for roughly 5 to 15 dB above the next table, matching normal laptop or AirPods café usage).
3. Record three full uncut takes so you can pick the clearest next-table speech during Beat 3 without splicing two takes together.
4. Keep the raw log line showing exact release-to-paste milliseconds so `[V4_NUMBER]` matches the recorded take to the millisecond.
5. Export at 1080p60 MP4 (H.264, AAC 48 kHz) for YouTube (Product Hunt embeds via YouTube) and a native MP4 upload for X.
