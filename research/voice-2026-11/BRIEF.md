# OpenRamble voice: the goal, the evaluation and the plan

A brief of 1 December 2026, written to be checked by someone who has not seen the
project. It is revised in rounds, and [notes/plan-reviews.md](notes/plan-reviews.md)
records what each round changed. The details are in [PLAN.md](PLAN.md),
[EVAL.md](EVAL.md), [ENGINE.md](ENGINE.md), [TRAINING.md](TRAINING.md),
[CROWD.md](CROWD.md) and [NEXT.md](NEXT.md).

## What OpenRamble is

Local dictation for Mac, Windows, Linux and iPhone: hold a key, speak, release it, and
the text appears in the app you are in. Nothing leaves the computer. It ships Parakeet
Ultra, a 600 million parameter model (CC BY 4.0), as a 4-bit file of 486 MB. Its nearest
rival is FluidVoice, which is also local and open source.

## The goal

A person dictates and does not have to fix the text or wait for it, wherever they are,
in English, Russian and Hebrew, with nothing leaving the device. We get there by two
means together: a better model and a faster engine.

What a person feels is the goal. Each line below has one measure.

| What a person feels | How we measure it | Today | Target |
|---|---|---|---|
| The text is right the first time | Share of drafts that need no edit, on real dictation speech: the public Dictation Bench in English, and the owner's own takes in Russian and English | 54% in English. Cloud leaders 83%, Apple 35%. No set of our own yet | 60% or more from the new model, shown on the same clips. 70% with names taken from where the person writes |
| It is right in a crowd | Share of bad takes when another person talks in the speaker's pauses, and word errors on Google's recordings with background speech | 51% to 91% bad takes, FluidVoice 7% to 13%. Recorded: 16.6%, FluidVoice 10.6% | Better than every on-device rival, and no text when the speaker is silent |
| It is right in my language | Word errors on four public Russian sets, and on Hebrew sets, in one model | Russian 9.28%, and the teacher model has 5.32%. Hebrew is a separate model | Russian at least 25% fewer errors. Hebrew within 10% of the separate model |
| The text is there at once | The wait from key release to text, for a take of any length | Half of takes 181 to 210 ms, 95% within 500 to 600 ms | Half within 150 ms, 95% within 300 ms |
| It never loses a take | Takes per 1,000 with no text, a stall over 2 seconds, text in the wrong alphabet, or text when nobody spoke, counted from the app's journal, which holds no speech or text | Not counted as one number yet | Counted before the change, and not worse after it |
| It is light | The file to download, memory in use, and the time on a slow computer | 486 MB. Our engine holds 118 MB, and it is 3 to 9 times faster than transcribe.cpp on Windows and Linux | No larger file. Under 150 MB on every computer, Apple silicon included |
| It is private | A check on every change that fails the build when app code touches the network outside model downloads and updates | Holds | Holds |

Two results that other people can check without us: first place among open models under
1 billion parameters on the Open ASR Leaderboard, which needs below 5.65% (our clean
FLEURS English is 4.86%, and the model is not listed yet), and a place on the Dictation
Bench above every other on-device tool.

## The evaluation

There are two levels. The measures in the table above decide what ships. Technical
measures, such as word errors on a named set, decide the trials, and each one is there
because it predicts a line of the table.

Five rules, from an audit of 1 December that found the old pass rules could not be
judged.

1. Every goal has a measure before money is spent on it.
2. Every stage ends with a result and a rule written before the run.
3. Every number has a margin, from drawing the clips again 2,000 times. A gap inside
   the margin is "not shown", which is neither pass nor fail.
4. The clips that decide the trials (gate sets) are not the clips we report (test
   sets). Nothing trains on either.
5. We measure what we ship: the 4-bit file, in the app's engine, on this Mac.

What forced these rules, measured on our own data:

- The same model with 5-bit in place of 4-bit rounding moves clean Russian by 0.11
  points (margin −0.30 to +0.08), and eleven checks allowed only 0.1.
- The crowd limit of 13% bad takes came from 100 clips, where the margin is 7% to 20%.
- The dictation judge is stable: three rounds gave 50.3%, 49.0% and 49.0%. The board's
  151 clips give a margin of 41% to 57%, so only the same clips in two builds compare.

What the product measures still lack, and stage 0 builds:

- **Real takes in our own languages.** Every Russian test is read speech. The owner's
  own takes, with the text checked by ear on this Mac, would be the only test of
  Russian mixed with English as it is dictated. They never leave the Mac, and only
  totals are reported.
- **Real rooms.** 100 prompts read through the app in a cafe, an office and a street.
- **A count of failures** from the journal, before and after.
- **A larger and more exact check of the labels.** A person listens first to the clips
  where a third model disagrees with the label.

Speed is measured as the wait a person feels, on takes of 2 to 60 seconds, with the
spread of repeated runs, and only after the same-words check on 1,422 clips.

## The plan

The model, by stages. No stage is paid for before the one under it shows its result.

| Stage | Cost | It must show |
|---|---:|---|
| 0. This Mac | 0 | Every gate and test set built, with our model and each rival measured, margins included. Labels listened to. Data sets read from real files. The owner's test set and the failure count. |
| 1. The card | about 5 USD | The rented card writes the same text as our engine on 198 of 200 clips. Every trial runs at 1/100 scale, from the first step to a file our engine runs. |
| 2. Six trials | 45 to 115 USD | One verdict each: crowd and noise, Russian, Hebrew, two languages in one take, cut pieces, English. The crowd trial runs twice, for the noise between runs. |
| 3. Labels and the full run | 260 to 450 USD | About 10,000 hours kept where two models agree. After one pass the model is shown better than the starting model, with no guard shown worse. |
| 4. Final | 15 to 25 USD | The test sets, measured once, next to the rivals. |
| 5. The ship gate | 0 | The table of the goal, for the 4-bit file in the app's engine: shown better on at least one line, and shown worse on none. |
| 6. In use | 0 | The new model runs on the owner's Mac for three days beside the old one. The journal's wait and failure counts are not worse. Then it ships to everyone. |

The method: we fine-tune Parakeet Ultra and do not train from nothing. A fixed copy
hears the clean clip and the trained copy hears it in noise and a crowd. A stronger
model writes the labels for each language, and a clip is kept only when a second model
agrees. Speech in the other 23 languages is replayed in every batch.

The engine, in order. All of it is free work on this Mac except steps 3 and 4.

0. Split the wait into its parts.
1. Recognize finished stretches while the person speaks, and stop that work at key
   release.
2. Our own kernels on the Mac's graphics chip, after a probe shows they can win.
3. A model that also reads in order with a short look ahead, so only the last half
   second is left at key release.
4. A model file with fewer bits per weight, trained that way.
5. Names from where the person writes, and a search over several candidates.

The engine stays in C. On the processor, 98.5% of the time is in matrix routines of a
few hundred lines that are the same instructions in any language.

Free work on the app that does not wait for the model, each judged on the Dictation
Bench against the build before it:

- Names taken from the field the person types in. It changes the privacy text, so the
  owner decides.
- Hedges in the middle of a sentence, by something that judges each word and can only
  delete.

## What a reviewer should attack

- **Mixed clips against real rooms.** The crowd trial trains on voices we mix in. The
  check on real recordings is Google's recorded questions, which are short.
- **Margins by clip.** We draw clips again, and clips of one speaker are alike. Drawing
  speakers may give wider margins.
- **Labels from a teacher.** The Hebrew teacher is wrong on 16.8% of words itself.
- **The English target.** 5.65% needs conversational speech and a search over
  candidates, and the starting model is not on that board yet.
- **The Dictation Bench.** It has 151 public clips, one language, and a judge that is a
  model. A student rarely reaches its teacher, and the teacher scores 62%.
- **One owner's takes as a test.** They are one voice and a few microphones.
- **A model that reads in order.** Published models lose accuracy in that mode.
- **Nothing has run on a rented card yet.** Every stage is rehearsed only at 1/2000
  scale on a Mac's processor.
