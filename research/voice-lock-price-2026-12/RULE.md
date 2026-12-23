# Voice Lock without its price: the rule

Written on 23 December 2026, 23:40 Moscow, before any clip was read by the model.

## The question

With Voice Lock on, Voice 5.1 hears only its owner. The price on the sealed clips: quiet Russian goes from 5.0 to 7.1 wrong words of 100, and 12 of 500 takes come back empty. Can that price go away without any training, by reading a take with the lock on and with it off and steering between the two?

The idea is classifier-free guidance, arXiv 2609.30476. Two differences to keep in mind. The paper trained its Whisper for both readings and its second reading writes everybody, while Voice 5.1 is used here as it is. The paper's own gain from steering alone is small (0.1 to 2.9 points); most of what it reports came from that training.

## The clips

Nothing sealed is read. Two sets are built with the project's own builder (`research/crowded-rooms-2026-12/build_benchmark.py`) from the open development parts of its sources: Common Voice 22 Russian dev, RuLS dev, LibriSpeech dev-clean and dev-other, simulated rooms, MUSAN.

- **Set A, for choosing.** Any number of forms may be tried on it.
- **Set B, for the verdict.** Other people than in A, both as owners and as strangers. One form is read on it, once.

The model file is the one the desktop apps ship, `openramble-voice-v5-Q8_0.gguf` (2e016d73…), in the engine of the main branch.

## What passes, on set B, against today's lock on the same clips

| # | Row | Passes when |
|---|---|---|
| 1 | Quiet Russian | at least three quarters of the price are gone (price: wrong words with the lock on minus with it off), and the 95% interval of the gain lies wholly on the good side |
| 2 | Empty takes, quiet Russian and English together | at most one more than with the lock off |
| 3 | Only a stranger speaks, English and Russian | not more words a minute, and not more takes with words, than today. The goal beyond that is a quarter fewer takes with words |
| 4 | A stranger talks over the owner, English and Russian, each | at most 0.3 points worse, and the interval's bad end at most 1.0 |
| 5 | Café crowd while the owner is silent, each | at most 5 words a minute, and at most 0.5 more than today |
| 6 | Café, and speaking with pauses, English and Russian, each | at most 0.3 points worse |
| 7 | Quiet English | at most 0.1 points worse |
| 8 | Time | reported. Above 1.3 times today's mean time for a take it is "works, but too slow for the app" |

Intervals are paired, 2,000 draws over speakers. If rows 1 and 2 pass and any of 3 to 7 fails, the result is "no". If the price on set B is too small to judge, the result is "not shown".

## Added on 23 December, 23:59 Moscow, before set B was read

Nothing above is changed. After 800 of the 1,800 clips of set A the question itself moved, so this says beforehand how set B is judged now.

**What was seen.** The price isn't there on open clips. Quiet Russian, lock off and on: 6.14 and 6.08 on the project's development split (160 takes, texts saved on 20 December), 3.74 and 3.24 on set A (161 takes). No take was empty. A voice sample cut to 5 seconds gave 2 empty takes of 161, both from one person whose cut sample was mostly silence and hardly resembled them. Cut to 3 seconds, none of the 128 takes read came back empty, so a short sample alone is not the reason.

**Set B answers two questions, each once.**

1. *Is there a price at all when the voice sample is a proper one?* "No price" if quiet Russian with the lock on is at most 0.3 worse than with it off, the interval's upper end is at most 1.0, and at most one take more is empty. "There is a price" if the whole interval lies above zero. Otherwise "open".
2. *Does one rule leave out more takes in which only a stranger speaks?* The rule is chosen on set A and on the project's development split, and works only with numbers the app already computes, so that it costs no second reading. It passes if at least a quarter of today's written stranger-only takes are gone in English and in Russian, rows 3 to 7 hold as written above, and at most one in 200 of the owner's takes that have words today is left out. Those takes are listed one by one.

If the rule passes, it is a finding for the judge and not a change to the app. If row 1 finds no price, steering between two readings has nothing to repair and is closed as an idea for Voice 5.1.

## The one form, fixed on 24 December, 00:34 Moscow, before set B was read

**Hold a whole take back, words and all, when all three are true:**

- *Nothing in it resembles the owner:* the mean of the three highest values of the lock's own 1.6-second likeness is under **0.34**.
- *The sound is clear:* the 95th percentile of the step levels lies at least **22 dB** above the 10th. A crowd or music fills the gaps and makes this small, and there the owner's own likeness drops.
- *It is not a phone-quality call:* at least **-55 dB** of the sound lies between 5 and 7.5 kHz, measured against 300 to 3400 Hz (`tools/band.py`). On such calls the owner's likeness drops too.

A held take isn't lost: the apps already keep such takes in History with their words ("left out by Voice Lock").

Chosen on 1,107 clips of set A and on 38 people of Speech-MASSIVE. Tried there: 9 constant blends of the two readings, 8 likeness numbers, 10 numbers from comparing with a crowd of other voices, and a table of 32 pairs of likeness and spread. At this pair 2 of 1,099 owner takes with words were held, and 13 of 31 Russian, 11 of 27 English and 26 of 77 Speech-MASSIVE takes of a stranger alone. Under 0.36 more strangers would be stopped (16, 15, 32) for one owner take more. The lower number was taken because holding the owner back is the worse mistake, and because in real meeting recordings of 22 December 2 to 3 of 100 owner takes of three seconds and more lay under it.

Set B is read as written above: quiet takes with the lock on and off, all others with the lock on, once.

## A third set, added on 24 December, 01:00 Moscow, before it was read

Another thread of the night found that in real meetings (AMI, everybody with a headset, English) Voice 5.1 writes a stranger who speaks alone in 144 of 160 pieces, far more than on read sentences. So the same form, unchanged, is also read on such meetings. Set B still gives the verdict; this set says whether the rule holds outside read sentences.

- **Set C:** AMI headset recordings, test and validation part, people with at least 50 pieces of 3 to 8 seconds and 8 words. For each: a voice sample of 12 seconds and more from the first half of their pieces, 12 takes of their own and 10 strangers from the second half, by one seed.
- **It holds** if at least a quarter of today's written strangers are gone, and at most 1 in 200 of the owner's takes is held.
- Shown beside it, deciding nothing: the line that the app already has and doesn't use with this model, likeness of the whole take under 0.20. On set A it would hold 18 of 882 owner takes, almost all of them with other people talking, so it isn't a candidate as it is.

The same form is also counted on the project's development split with the texts saved on 21 December (lock on, 1,920 takes of the rows used here). Its texts had been counted before, its likeness numbers had not. The same two limits, deciding nothing: it shows what the rule does to the rows by which the other models of the night are judged.

## What set B said, and a second form, fixed on 24 December, 01:55 Moscow, before set D existed

**Set B, read once.** Quiet Russian went from 4.14 to 5.53 with the lock on, +1.38 (+0.05 to +3.10), and 8 of 700 takes were empty: by question 1 *there is a price*. The one form failed question 2: it held 18 of 2,010 owner takes (limit 1 in 200), 15 of them where a stranger talks over the owner, and those rows got 1.9 and 1.3 worse (limit 0.3). It doesn't go into the apps. **Set C** held: strangers alone written in 276 of 350 takes today and in 70 with the form, 1 of 418 owner takes held.

So the form is too eager where two people speak at once, and strangers in real meetings are far enough away from the owner for a more careful line. Sets A, B, C and the 38 people of Speech-MASSIVE are all used for choosing now. Nine likeness numbers and 28 pairs of limits were tried on them.

**The second form.** Hold a whole take back when all three are true:

- the mean of the three highest values is under **0.22** in the 1.6-second likeness *and* in the 0.64-second one. In the short window a word of the owner between two words of a stranger can be seen;
- the 95th percentile of the step levels lies at least **18 dB** above the 10th;
- at least -55 dB of the sound lies between 5 and 7.5 kHz, as before.

On the choosing sets: 0 of 3,282 owner takes without talk-over held, 3 of 514 with talk-over (+0.29 Russian, +0.15 English), strangers alone in real meetings 276 to 81 written, on read sentences hardly any change (244 to 233).

**It is judged once on set D:** AMI headset recordings, *training* part, 60 people whom no set here has used, one seed. For each 8 takes of their own, 8 of a stranger alone, 8 of their own with a stranger over them (as loud to 5 dB louder, like the project's builder), and 6 in which a stranger speaks and the owner puts in one short reply. The lock is on.

It **passes** if all are true: at least a quarter of today's written strangers are gone; at most 1 in 200 of the owner's takes alone is held; the talk-over row and the short-reply row are each at most 0.3 worse and the bad end of the interval is at most 1.0.

Beside it, on the project's development split with the saved texts (its likeness numbers have not been counted yet): every owner's row at most 0.3 worse, bad end at most 1.0. If one of the two fails, the form fails. A pass is a finding for the judge and not a change to the app.
