# How small can a screen recording be?

1 January 2027 · the video chip of an Apple silicon Mac · macOS 27

**Small file**, the default, writes ordinary work on a 1080p screen at about **175 MB per hour**, with the sound. Until now the same clip took 2,203. The letters stay sharp, also while they scroll.

| In Settings | Aim | Pictures a second | Work, MB/h | A film plays, MB/h | Letters at work, dB |
|---|---|---:|---:|---:|---:|
| Before | 8,294 kbit/s | 30 | 2,203 | 3,788 | 50.0 |
| **Small file** | **quality 0.5** | **15** | **175** | **324** | **34.3** |
| Sharp | quality 0.65 | 30 | 381 | 994 | 41.1 |
| Best | quality 0.75 | 30 | 846 | 2,552 | 45.8 |

The separate sound file that Ramble reads is not in these numbers.

## Why an even quality

The first try gave Small file a fixed 580 kbit/s. The encoder fills such a budget even while nothing moves. An even quality spends nothing on a screen that stands still and more on one that moves.

| H.264, 15 pictures a second | Work, MB/h | Letters, dB | Film, MB/h | Letters, dB |
|---|---:|---:|---:|---:|
| 580 kbit/s | 300 | 37.8 | 298 | 31.3 |
| Quality 0.55 | 202 | 37.0 | 416 | 35.7 |
| **Quality 0.5** | **175** | **34.3** | **324** | **32.7** |
| Quality 0.45 | 152 | 32.3 | 284 | 30.7 |
| Quality 0.35 | 124 | 28.7 | 222 | 27.4 |

We laid the same lines from the first four under each other at double size, once while they scroll and once in a code editor. We could not tell them apart.

The writer asks for both the quality and the rate. This Mac's encoder then goes by the quality alone: with 200, 580 or 2,000 kbit/s beside it, the file had the same size. An encoder that knows no quality still has the rate. We have not tried one.

HEVC would save 11% more at work (155 MB/h). We kept H.264, because more players open it.

A software encoder had promised 230 MB/h for the fixed rate, and the chip wrote 300. Measure on the chip that writes the files.

## How we measured

The tool draws its own screens, so no real screen, microphone or camera is used. Each clip is 20 seconds at 1920 × 1080 with a moving pointer and a moving, grainy face in a circle.

- **Work** scrolls a page for five seconds, types in a code editor for six and shows three slides for three seconds each. The circle is 20% of the height.
- **Film** plays a moving landscape in a window beside small text, with a circle of 34%.

MB/h is the size of the video plus 28.8 for the sound (43.2 before, when the same mix was written twice). "Letters" compares a strip of small text in every picture with the original, as PSNR. Higher is closer. The app writes the sound at 48 kbit/s, 21.6 MB an hour: at 16 kHz, AAC takes no more for one channel.

```sh
bash research/screen-video-size-2027-01/run.sh
```

It takes about a minute and deletes every clip. A real hour of work can differ from these 20 seconds, and a screen larger than 1080p takes more. We have not measured an hour of a real recording, and not yet checked how a recording survives a crash with the new settings.
