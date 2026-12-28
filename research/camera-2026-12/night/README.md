# The camera, second round: when to look, Russian lips, a lip reader of our own

24 and 25 December 2026. The rule in `RULE.md` was written before any film was read. No films, texts or models are in this folder.

| Question | Answer |
|---|---|
| When should Ramble look at the lips? | When the voice stands less than 8 dB over the room, or has no pitch. On 289 films of 166 new people it looks at 0.4% of the quiet ones, 98% of those with a cafe as loud as the voice, 55% of those 5 dB quieter. Quiet text stays as it is. |
| How much do lips bring there? | Not counted here. FLARE learned from AVSpeech, the collection these films come from, so its 37% fewer wrong words are no proof. |
| Do lips help in Russian? | Not with MultiVSR, the only open Russian reader found: 26.4 to 24.3 wrong words of 100 in the cafe, 8% fewer (2 to 14), 25% were asked. 91 films of 42 people, read once. Alone it gets 84 of 100 words wrong. |
| Is a lip reader of our own worth teaching? | No, not now. See below. |

## A reader of our own

Auto-AVSR's authors publish three readers of one build. Each was searched together with Voice 5.1 on 282 webcam clips of 47 people (CMU-MOSI, the half used for choosing),
in a cafe as loud as the voice and 5 dB quieter. The pair of weights was chosen on one half of the people and read on the other. 25% fewer wrong words were asked.

| Taught with | Alone, wrong of 100 | With Ramble in the cafe | Somebody else's lips |
|---|---|---|---|
| 438 hours | 82 | 16.7 to 15.7, 6% fewer (2 to 10) | 16.8 |
| 1,759 hours | 58 | 16.7 to 14.5, 13% fewer (8 to 19) | 19.1 |
| 3,291 hours | 48 | 16.7 to 13.6, 18% fewer (14 to 24) | 17.1 |

FLARE brings 20% on the same clips. Film with a clear licence adds up to about 650 to 780 hours, English only.
The three readers are for research only and served for measuring; none of them ships.

`own-reader-counts.txt` holds every count, `scripts/` what ran. The scripts name folders of the machine they ran on.
