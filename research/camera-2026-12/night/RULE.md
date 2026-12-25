# Lips in Russian, and when to look: the rule for the night run

Written 24 December 2026, 18:50 Moscow, before the first Russian film was read. Limits are not moved afterwards.

## Films
- AVSpeech, test part (YouTube, quiet, one visible speaker). Language found by the sound with Whisper, not with Ramble: a small Whisper sorts out, Whisper large v3 turbo confirms (at least 0.90).
- 2.5 to 12 s long, at most 6 films of one person. Films whose video number stands in MultiVSR's own list (`ytids.txt`) are left out, because the reader may have learned from them.
- One video is one person. Videos whose voices are the same (Voice Lock's likeness, line set where halves of one video fit each other and strangers don't) count as one person.
- Halves by person, drawn by a fixed formula, before any text is written.
- **Correct texts:** Whisper large v3 turbo and GigaAM v3 write the quiet sound. A film counts when both agree in at least 95% of the words, has at least 5 words, and neither writes a digit. Ramble has no part in it.
- At least 200 films of 60 people in both halves together. With fewer the answer can only be "not sure".

## Sounds
Quiet; a real cafe as loud as the voice; the same cafe 5 dB quieter. The halves hear different minutes of the cafe. Voice Lock off, because most videos have no 12 s for a voice sample.

## Joining
The way of the English test, unchanged: Ramble's 8 best and the lips' 10 best laid over each other, `ear + a x lips + b x words`. Only a and b may be chosen, on the choosing half, out of: 0.3/1.0, 0.5/1.5, 0.7/2.1, 1.0/2.5, 1.0/3.5, 1.3/3.5. The pair with the fewest wrong words in the cafe wins among those at most 0.3 of 100 worse in quiet; if none is, the fewest in the cafe.
A film without a face keeps Ramble's own text and stays in the count.

## Russian lips work when all hold on the deciding half, read once
1. Cafe, both levels together: at least **25% fewer** wrong words than Ramble alone, the 95% interval (people drawn) below zero.
2. Better than with somebody else's lips, interval below zero.
3. Quiet: at most **0.3** wrong words of 100 worse. If only this one fails, the answer is "only where it's loud", as in English.
**Doesn't work** when the gain in the cafe is under 10%, or somebody else's lips do as well. Between: not sure.

## When to look
- Two measures of the sound alone: how far the voice stands over the room (dB) and whether it has a pitch (Antigravity's `when_to_look.py`, unchanged). The pitch line is fixed at **0.45**, from what real quiet voices showed; no whispers are in these films, so it can only do harm here.
- The dB line is chosen on the choosing half of the English webcam films (all 282), with the lips joined as in the English verdict (0.7 and 2.1): among 4 to 20 dB the line with the fewest wrong words in the cafe, both levels, among those at most 0.3 of 100 worse in quiet. Equal within 0.1: the line that looks less often in quiet.
- It is decided on **new people**: at least 200 English films of 60 people from AVSpeech, texts by Whisper large v3 turbo and a second unrelated listener, same limits as above (25% fewer in the cafe, quiet at most 0.3 worse, better than somebody else's lips). The same line is shown on the Russian films.

## Added 24 December, 21:00 Moscow, before any lips or Ramble's own readings of these films
The two listeners agree on 155 of the 462 Russian films (93 people), and 200 are asked. So more films are fetched by the same rules: up to 6 instead of 4 a person (6 was always the limit), and the 474 first sounds that could not be fetched before are heard too. Everybody who already has a half keeps it. New people are split by the same program. If 200 films are still not reached, the answer stays "not sure", whatever the numbers say.

## The line for "when to look", chosen 24 December, 21:15 Moscow
**8 dB**: Ramble looks at the lips when the voice stands less than 8 dB over the room, or when it has no pitch (under 0.45). On the choosing half (282 films, 47 people): it looks at 0.4% of the quiet films and 82% of the cafe films; wrong words of 100 in the cafe 16.7 to 13.4 (20% fewer), quiet 0.02 worse. 9 dB was 0.05 better in the cafe, but looks more often in quiet. So the chosen line reaches less than the 25% that the new people have to show; the limit stays. The control with somebody else's lips finds no way through the words in 61% of the films and then keeps Ramble's own text; that was so in the English verdict too.

## Films like a Mac's camera, added 24 December, 21:58 Moscow, before anything is counted on these films
Looking only at the pictures (no text, no reading was opened): in 60 of the 243 new English films no face is found. They are lectures on a stage seen from far away, screen recordings with a tiny face, or two people at a table. Nobody dictates like that, and the webcam films that chose the line have a face nearly always.
So the verdicts, English and Russian, are read on **films with a face found in at least 80% of the pictures**. All films together, with Ramble's own text where there is no face, are always shown beside it, and if the two would give different answers, both are said. The numbers of films and people that are asked (200 and 60) count for the films with a face. To reach them, about 100 more English people are fetched by the same rules.

## Read once, 25 December, 00:55 and 01:30 Moscow
English "when to look": the rule's numbers are met (cafe 14.1 to 8.9, 37% fewer, 30 to 44; quiet unchanged; somebody else's lips worse; all 243 films of the first batch with those without a face: 26% fewer). **Not called "works"**, because FLARE's makers taught it with AVSpeech, which I only checked after the result looked too good. Russian: doesn't work (8% fewer). Files: `verdict-when-en.json`, `verdict-when-en-all.json`, `RESULT_avspeech.md`, `weights-ru.json`.
