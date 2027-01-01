# How small can a screen recording be?

1 January 2027 · Mac · baseline `d6035c0c0`

**Small file** kept the screen at 1920 × 1080 and reduced a 20-second work clip from 16,760,129 to 1,276,031 bytes. That projects to **230 MB per hour** for the MP4. The same choice came to **281 MB per hour** with a film and a large camera bubble. The separate sound file used for recognition is outside these numbers.

**These are software H.264 measurements.** The sandbox could not reach either hardware encoder. Both sessions reported −12908 and both AVAssetWriter starts failed with −11834. The hourly estimates in Settings are provisional until measured on the hardware that writes the files.

## Repeat with hardware

From the repository root on a Mac, run

```sh
bash research/screen-video-size-2027-01/run.sh
```

The tool draws its own screens and writes one temporary MP4 at a time. It requires hardware, prints a table and removes each clip. It runs offline, without capturing a display, microphone or camera. The 16 configurations each get both clips. A missing encoder skips that codec. No completed trials gives a nonzero exit.

The first four configurations cover the previous H.264 settings and the three new choices from `ScreenVideoQuality`. For both H.264 and HEVC, the tool also tries 30, 15 and 10 fps with reordering and four-second key frames. It compares a quality request of 0.55 with a 580 kbit/s average limited to 290,000 bytes per two seconds. The SDK documents the quality key for still images. An encoder may ignore it or refuse it. The app uses the average alone.

The hardware run uses one-second movie fragments. It measures video file bytes and adds the audio budget of 28.8 MB/h, or 43.2 MB/h for the baseline. It checks every decoded timestamp and frame count before reporting text PSNR. Full hardware run time, playback and crash recovery still need a check outside this sandbox.

## What we measured here

Each 20-second clip has a moving pointer and a moving, grainy face drawn inside a circle.

- **Work** scrolls a page for five seconds, types in a code editor for six seconds and shows three slides for three seconds each. The circle spans 20% of screen height.
- **Film** plays a panning landscape in a window beside small text, with a 34% circle. This stresses motion. The text score says nothing about the detail in the film or face.

The software comparison used the same generated pixels. To supply them to a separate local encoder, pipe the output of `bash research/screen-video-size-2027-01/run.sh --frames work` or replace `work` with `film`. The stream is 30 fps BGRA, 1920 × 1080. Keep every second or third picture for the slower rates. We used 8-bit 4:2:0, one pass, medium preset, four threads and the indicated average rate. Reordering allowed up to three B frames. The optional buffer limited the peak to twice the average with two seconds of capacity. The software MP4s include encoded synthetic pink noise at 16 kHz, mono AAC at 64 kbit/s, or duplicate stereo at 96 kbit/s for the baseline.

MB/h is the full file size in bytes × 180 ÷ 1,000,000. Text PSNR uses the mean squared luma error across all matching frames in a 512 × 128 rectangle, 64 pixels from the left and 96 from the top. It covers six to seven lines of 13-pixel type. Higher dB means closer to the source. Scroll covers just the first five seconds of Work.

| Work | Video kbit/s | fps | Key s | Reorder | Peak limit | MB/h | Text dB | Scroll dB |
|---|---:|---:|---:|---|---|---:|---:|---:|
| Previous | 8294.4 | 30 | 2 | No | No | 3016.8 | 60.33 | 54.76 |
| Lower rate | 480 | 15 | 4 | Yes | Yes | 172.2 | 34.93 | 31.65 |
| More frames | 580 | 30 | 4 | No | No | 181.2 | 31.62 | 27.24 |
| Fewer frames | 580 | 10 | 4 | No | No | 236.7 | 35.45 | 30.55 |
| Shorter interval | 580 | 15 | 2 | No | No | 203.2 | 34.07 | 30.59 |
| Longer interval | 580 | 15 | 6 | No | No | 226.4 | 36.94 | 33.25 |
| Peak limit | 580 | 15 | 4 | No | Yes | 228.3 | 36.88 | 33.20 |
| Reordered | 580 | 15 | 4 | Yes | No | 231.3 | 37.28 | 33.65 |
| Both | 580 | 15 | 4 | Yes | Yes | 228.8 | 37.27 | 33.65 |
| **Small file** | **580** | **15** | **4** | **No** | **No** | **229.7** | **36.92** | **33.25** |
| Sharp | 1150 | 30 | 4 | No | No | 474.4 | 39.43 | 34.48 |
| Best | 3200 | 30 | 4 | No | No | 1320.9 | 49.76 | 45.30 |

| Film | MB/h | Text dB |
|---|---:|---:|
| Small file | 281.1 | 34.68 |
| Sharp | 527.4 | 36.74 |
| Best | 1465.3 | 44.59 |

## Why these choices

At 580 kbit/s, 15 fps gave clearer scrolling letters than 10 or 30. A crop one second in showed rougher letter edges at 30. Sharp and Best buy smoother motion with more bits. The screen keeps its current dimensions. The video budget follows the square root of pixel count, from two thirds of the 1080p rate up to twice that rate at 4K. A long recording can differ from a short clip. At the full average, Small file plus sound would take about 290 MB/h at 1080p before container overhead.

Four seconds between key frames gave the same scroll score as six and bounds the work of seeking sooner. Reordering gained 0.36 dB on Work. Keeping display order avoids waiting for a future picture when the screen stops changing. Capture still feeds only delivered frames. The bubble is composited as before. Sound and highlighted words keep their existing clock. We kept H.264 in MP4 for existing players and Macs without hardware HEVC.

The MP4 used to carry the same mix twice. One channel saves 14.4 MB/h at the requested rates and keeps both sources. We did not run a speech listening test. The separate recognition WAV keeps both channels unchanged.

A software decoder read all 1,500 pictures in the three selected Work clips. Seven seeks per clip matched the corresponding pictures from a full decode. The local media reader saw the expected tracks and durations but native frame decoding failed with −11821. Repeat on hardware before treating the estimates as typical. Check text during motion, seek to a spoken word, pause and resume, leave a screen still and recover a recording interrupted during a fragment.
