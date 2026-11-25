# Voice on the Mac: the plan to pass FluidVoice

Written on 25 November 2026. The goal is that dictation on a Mac is measurably
better in OpenRamble than in FluidVoice, with our own engine and our own speech
model. Windows, Linux and the iPhone follow after the Mac.

## What FluidVoice ships

I read FluidVoice's code at version 1.6.13 (commit `7c744b7`, 24 November 2026).
FluidVoice is GPL-3.0 and OpenRamble is MIT, so we learn what it does and copy
none of its code.

| | FluidVoice | OpenRamble 0.43.0 |
|---|---|---|
| Speech model | Fluid Speech Pro, which is Parakeet Ultra trained further by them (0.63B parameters, CC BY 4.0, 622 MiB). Their README says it ranked first among open models under 1B parameters on the Open ASR Leaderboard in November 2026. The repository holds no numbers for it. | Parakeet Ultra as Moondream published it, in a 486 MB file. |
| Engine on Apple silicon | Their fork of FluidAudio, which runs Core ML on the Neural Engine. In our October measurement the upstream library took 56 ms on a short clip where our Metal path took 112 ms. It lost 13 words on long clips and was worse in Russian. | Our fork of transcribe.cpp on Metal. Our own engine runs on Intel Macs, Windows, Linux and the iPhone. |
| Words while you speak | The overlay shows words while you speak, because the app decodes the whole take again every 0.6 seconds. Nothing reaches the target app until you stop. | No words are shown while you speak. |
| The wait after you stop | A fresh full pass with 0.25 seconds of added silence and a second model for taught words. They publish no timing. | Measured on this Mac, in the table below. |
| Cleanup | A closed model of 600 to 750 MB that can reword you. It is off by default, and the app downloads it on first run anyway. Nine cloud providers are offered as well. | Clean Verbatim, which is a set of open rules that only delete words. |
| Taught words | A second model that rescores the final pass, matching against recorded examples of a word, and learning from the corrections you type. | A dictionary by sound, and the recognizer leans toward the spellings you taught. |
| Privacy | Analytics are on by default, and a daily ping has no switch. Update checks run every hour. | No analytics. Updates and model downloads are the only network use. |
| Proof | No accuracy or speed numbers are checked in. | The scorecard in `research/scorecard`. |

## Where we stand on this Mac

The app's own journal holds 292 takes from 19 to 25 November 2026 on an M4 Pro.
`journal_wait.py` in this folder prints the table from the journal, which holds
timings and never words.

| Take length | Takes | Key-up until the app has the words, median | 95th percentile | Engine share, median |
|---|---:|---:|---:|---:|
| Under 10 s | 168 | 164 ms | 376 ms | 108 ms |
| 10 to 30 s | 91 | 267 ms | 535 ms | 198 ms |
| 30 to 90 s | 28 | 420 ms | 839 ms | 341 ms |
| 90 s and longer | 5 | 230 ms | 326 ms | 175 ms |
| All takes | 292 | 210 ms | 599 ms | 143 ms |

The wait grows with the length of the take up to 90 seconds, because 264 of the
292 takes were recognized only after key-up. The five longest takes waited less,
because their earlier pieces were recognized while Mik was still speaking. The engine is fast enough already, and it starts
too late.

## The plan

1. **Put FluidVoice on our scorecard.**
   - What we do. We run their engine with Fluid Speech Pro and with their default
     Parakeet v3, through the same steps their app takes at key-up, on the
     scorecard's frozen inputs. We add two sets of inputs the scorecard lacks.
     The first is speech that mixes Russian and English in one take. The second
     is written forms, which means numbers, dates and money.
   - Done when one page ranks OpenRamble and FluidVoice on accuracy in English
     and Russian, mixed speech, long takes, taught words, speed warm and cold,
     and memory.
   - Every later step is kept or dropped by its effect on that page.

2. **Make the wait after key-up the same for every take.**
   - What we do. We recognize the take while the person is still speaking. A
     piece that ends at a pause is recognized at once. Where there is no pause,
     we decode the growing take again and keep the words that two passes in a row
     agree on. At key-up only the last second or two is left. The dictation
     panel shows the words as they settle.
   - Done when the app has the words within 150 ms at the median and 350 ms at
     the 95th percentile for a take of any length, measured by the journal as in
     the table above. The text must lose no words, and its word errors must stay
     within the scorecard's bound of the full pass.

3. **Run our own engine on Apple silicon.**
   - What we do. We give our engine a path on the graphics chip through Metal,
     and we keep the matrix unit path for the M4. Then one engine runs on every
     platform and gives the same words on every machine.
   - Done when our engine is at least as fast as transcribe.cpp warm and cold on
     the scorecard, uses no more memory, and stays within the scorecard's bound
     on all 1,422 FLEURS clips. Then transcribe.cpp leaves the Mac app and the
     About credit changes.
   - A person will not feel this step alone, because both engines already answer
     in about 80 ms. We do it because steps 2 and 4 are simpler and faster inside
     an engine we own.

4. **Train our own speech model.**
   - What we do. We train Parakeet Ultra further, as Moondream did with Parakeet
     v3 and as FluidVoice did with Ultra. The CC BY 4.0 license allows it with
     credit. We aim the training at what the page from step 1 shows we lose. We
     already know three such places. Speech that alternates Russian and English
     has 39% word errors on the hour-long file. Developer terms are missed.
     Punctuation in English scores 83%. We train with the engine's 8-bit weights
     in the loop, so the file gets smaller and the fast kernels lose no words.
   - The first experiment is free and runs on this Mac. We keep the encoder
     fixed, save its outputs once, and retrain only the small decoder on mixed
     speech built from public recordings. In a few days it shows whether the
     mixed speech failure is in the decoder.
   - Full training needs a rented graphics server. My estimate is 300 to 1,500
     US dollars in total, and the first small run will replace the estimate with
     a measured figure. Renting is the only part of the plan that costs money,
     and nothing is rented before Mik says yes.
   - Done when the model beats Parakeet Ultra and Fluid Speech Pro on the page in
     English and in Russian, mixed speech falls from 39% to under 10% word
     errors, and no other scorecard gate gets worse.

## What the page decides

- **A cleanup model.** Clean Verbatim stays a set of rules unless the page shows
  that FluidVoice's model cleans better without losing words. If it does, we
  train a small model that labels each word as keep, delete or punctuate. A model
  of that kind cannot write a word you did not say.
- **Written forms.** If numbers, dates and money come out wrong, the model in
  step 4 learns them first, and rules cover only what the model cannot.
- **Learning from corrections.** FluidVoice learns spellings from the edits you
  type after a paste. We measure taught words first and add learning only if we
  lose there.

## What we will not build

- An agent that runs terminal commands by voice.
- Cloud models of any kind.
- A cleanup model that can reword you.
- Analytics.

## Order

Step 1 starts first, because steps 2 to 4 are judged by it. Steps 2 and 3 can run
at the same time in separate sessions, since step 2 changes the app's segmenter
and step 3 changes the engine. The free experiment of step 4 starts when the page
from step 1 exists.
