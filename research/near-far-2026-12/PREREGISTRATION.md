# Near-far rule: locked candidate and pass rule, written before any held-out clip was run

Written 21 Dec 2026, about 00:45 Moscow, after tuning on SVQ dev speakers (31 English, 12 Russian;
Antigravity's split: sha256("svq:<lang>:<speaker>") % 100 < 30) and REAL-T DEV (AMI, CHiME-6, DiPCo,
320 mixtures, whole talk). No held-out clip had been decoded by any near-far variant at this point.

## Locked candidate C1 = `nf35-words-t12-v0.5`

1. Near-field gate: the rule acts only when the take's dynamic range, p99 over p10 of the non-silent
   20 ms frame energies, is at least 35 dB (one clearly dominant near voice).
2. Phrases: 20 ms frames; floor = 10th percentile energy; speech = 100 ms-smoothed energy above
   max(2.2 × floor, 0.004 × 95th percentile); phrases split after 300 ms without speech, at least 160 ms long.
   Level = 80th percentile of frame energy minus floor, in dB.
3. Left out: a phrase more than 12 dB under the loudest phrase.
4. Grouping by voice: a left-out phrase of at least 0.5 s comes back when its WeSpeaker embedding has
   cosine >= 0.5 with any kept phrase of at least 0.5 s.
5. One recognition (today's engine, Voice 5.1 Q8, greedy, whole clip). A word whose middle falls in a
   left-out phrase (padded 100 ms before, 120 ms after) is moved to "left out"; the rest is the text.

Secondary arm for context only (does not decide anything): `mask-t10`, Mik's rule as tested on
20 Dec (mute phrases 10 dB under the loudest, decode again), no gate, no grouping.

## Held-out sets, each run once

- Phones: a fresh stratified draw of Antigravity's sealed SVQ speakers (the exact 500 sealed clips sit
  on a disk I cannot reach): 500 English (5 locales) and 500 Russian, background speech, media noise,
  traffic noise, seed "20261215:RR-SVQ-<LANG>".
- Rooms: REAL-T EVAL2 unseen_EN (590 mixtures: restaurants, cafés, offices, homes; three devices
  including a phone) and REAL-T EVAL1 English (501 mixtures: AMI dev, CHiME-6 dev, DiPCo dev sessions;
  note that v5.1 trained on AMI and CHiME-6 train+dev, so EVAL1 is not unseen by the model).

## Pass rule (C1 must meet all)

1. Phones: word errors per 100 words, C1 minus today, 95% interval (2,000 draws by speaker) entirely
   below zero, in English and in Russian separately.
2. Rooms, on EVAL2 and on EVAL1 separately: friends' kept words (longest common subsequence of each
   speaker's reference words in the text), C1 minus today, 95% interval (draws by session) reaching
   zero or above; and friend drops (a speaker with >= 4 words who keeps under half of what today kept)
   at most 1 per 1,000 speaker turns; and text plus left-out words keeps at least today's words.

If any of these fails, the rule is not shipped switched on.
