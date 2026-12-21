# Near-far rule on real people: a null result (21 Dec 2026)

The idea: with Voice Lock off, write the people near the microphone and leave out phrases that are
clearly quieter (farther away), keeping what was left out one tap away; group phrases by voice so one
person's soft ending is not dropped. On computer voices it took good requests from 2 to 50 of 80.

On real recordings it does not hold. Read this before trying a loudness rule again.

## Result

Engine at f4cb4e29 with Metal, greedy, whole clip; Voice 5.1 Q8 (the shipped file). Word errors per
100 words; 95% intervals from 2,000 draws by speaker (phones) or session (rooms); gap = rule − today.

Held-out exam, once, after `PREREGISTRATION.md` was written:

| Set | Today | Locked candidate C1, gap | Plain 10 dB rule, gap |
|---|---|---|---|
| SVQ phones English, 500 clips, 60 sealed speakers | 12.99 [10.06, 16.64] | −0.35 [−1.03, +0.09] | −0.35 [−1.64, +0.80] |
| SVQ phones Russian, 500 clips, 26 sealed speakers | 23.94 [14.57, 39.34] | −2.93 [−8.41, +0.06] | −5.36 [−15.87, +0.85] |
| REAL-T EVAL2 English rooms, friends' words kept | 57.9% | 0.00, 0 friend drops / 2,130 (acted on 6 of 590) | −1.02 [−1.75, −0.52], 19 drops |
| REAL-T EVAL1 English rooms, friends' words kept | 67.9% | −0.27 [−0.44, 0.00], 5 drops / 1,512 | −2.71 [−3.57, −1.17], 37 drops |

C1 = act only when one voice dominates the take (p99/p10 frame energy >= 35 dB), leave out phrases
12 dB under the loudest unless their voice matches a kept phrase (cosine 0.5), take the words out of
the one recognition. It met none of the phone bars and failed the room bar on EVAL1.

On the tuning sets (SVQ dev speakers; REAL-T DEV, 982 speaker turns) every cut that helped phones
dropped friends: 6 dB lost 11.4 points of friends' words and 107 friends, 10 dB 3.5 points and 32,
15 dB 0.9 points and 10; grouping by voice brought back about a quarter of them.

## Why

- Loudness does not tell a quiet friend from a stranger: 13 to 24% of friends' phrases in real rooms
  sit 10 to 20 dB under the loudest one, where most phone background sits too.
- A friend who is quiet throughout has no loud phrase for grouping by voice to match.
- In English the phone background mostly overlaps the question; word-level cuts take the speaker's
  own soft words.
- Russian gains come from the model typing background (13 to 27 extra words per 100), concentrated in
  a few speakers: an engine and model problem, not one for this rule.

## Traps

- REAL-T DEV's English sessions are the AMI test, CHiME-6 eval and DiPCo eval sessions our sealed
  real-room suites are built from. Tuning on REAL-T DEV spends those sealed suites.
- `google/svq` on Hugging Face now redirects to `google/mseb_svq`.

## Tools

`tools/`: `ore.py` (ctypes over `libore`, build with
`cmake -S engine -B build-nearfar -DORE_METAL=ON -DORE_BUILD_SHARED=ON`, set `ORE_LIB`, `ORE_MODEL`,
`ORE_SPEAKER_BIN`), `nearfar.py` (the rule), `prep.py` (REAL-T whole-talk and SVQ manifests), `run.py`
(today and variants, cached), `score.py` (paired gaps, friends' kept words, friend drops), and the
analysis scripts. Python needs numpy, soundfile, pyarrow, jiwer 4.0.0, whisper-normalizer 1.0.1.
