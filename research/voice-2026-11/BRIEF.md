# OpenRamble voice: the goal, the evaluation and the plan

A brief of 1 December 2026, third version, written to be checked by someone who has not
seen the project. It is revised in rounds, and
[notes/plan-reviews.md](notes/plan-reviews.md) records what each round found and
changed. The details are in [PLAN.md](PLAN.md), [EVAL.md](EVAL.md),
[ENGINE.md](ENGINE.md), [TRAINING.md](TRAINING.md), [CROWD.md](CROWD.md),
[NEXT.md](NEXT.md) and [notes/evaluation-practice.md](notes/evaluation-practice.md).

## What OpenRamble is

Local dictation for Mac, Windows, Linux and iPhone: hold a key, speak, release it, and
the text appears in the app you are in. Nothing leaves the computer. It ships Parakeet
Ultra, a 600 million parameter model (CC BY 4.0), as a 4-bit file of 486 MB. Its nearest
rival is FluidVoice, which is also local and open source.

## The goal

A person dictates and does not have to fix the text or wait for it, wherever they are,
in English, Russian and Hebrew, with nothing leaving the device. We get there by two
means together: a better model and a faster engine.

What a person feels is the goal. Each line has one measure.

| What a person feels | How we measure it | Today | Target |
|---|---|---|---|
| The text is right the first time | Drafts that need no edit on the public Dictation Bench in English, counted as the drafts only one of two builds got right. The same on the owner's own takes in Russian and English | 54% in English. Cloud leaders 83%, Apple 35%. No set of our own yet | A gain that is shown on the same clips. 60% is the aim, and the teacher model scores 62% |
| Names, addresses and links come out exact | A test of our own: the field the person writes in is filled, empty, or filled with other names | No test yet | Built before the feature, so the feature is judged by it |
| It is right in a crowd | Bad takes when another person talks in the speaker's pauses, and word errors on Google's recordings with background speech | 51% to 91% bad takes, FluidVoice 7% to 13%. Recorded: 16.6%, FluidVoice 10.6% | Better than every on-device rival, and no text when the speaker is silent |
| It is right in my language | Russian: word errors on Golos, which nothing trains on, and on a set no model has seen. Russian mixed with English: the English words kept. Hebrew: ivrit.ai's sets, in one model | Russian 9.28% on four sets. The Russian teacher has 5.32% and writes no English word at all. Hebrew is a separate model | Russian at least 25% fewer errors, and ahead of the Russian teacher on mixed speech. Hebrew within 10% of the separate model |
| The text is there at once | The time from key release to the paste, in real use, from the app's journal. The number is the share of takes over 300 ms | Half of takes in 194 ms. 42 of 206 takes are over 300 ms | Fewer than 1 take in 10 over 300 ms |
| The start of my sentence is never cut | Takes whose first sound is lost, with built-in and Bluetooth microphones | 31 of 178 takes lost up to 0.2 s. Bluetooth is not measured | Measured, then under 1 take in 50 |
| It never loses a take | Takes per 1,000 with no text, a stall over 2 seconds, the wrong alphabet, or text when nobody spoke, from the journal, which holds no speech or text | Not counted as one number yet | Counted before, and not worse after |
| It is light | The file to download, memory in use, and the time on a slow computer | 486 MB. Our engine holds 118 MB, and it is 3 to 9 times faster than transcribe.cpp on Windows and Linux | No larger file. Under 150 MB on every computer |
| It is private | A check on every change that fails the build when app code touches the network outside model downloads and updates | Holds | Holds |

One result other people can check without us: on the Open ASR Leaderboard's seven public
sets, below FluidVoice's model with the plain decoding the app ships. Today the best
open model under 1 billion parameters has 4.96% there, FluidVoice 5.43% and our model
6.05%. First place is not the goal: it needs a search over candidates that the app does
not ship, and our English teacher scores 6.15% on that board.

## The evaluation

There are two levels. The measures in the table above decide what ships. Technical
measures, such as word errors on a named set, decide the trials, and each one is there
because it predicts a line of the table.

Seven rules.

1. Every goal has a measure before money is spent on it.
2. Every stage ends with a result and a rule written before the run.
3. Every number has a margin. We draw speakers again 2,000 times, or sentences where a
   set has no speakers, because clips of one speaker are alike. A gap inside the margin
   is "not shown", which is neither pass nor fail.
4. The clips that decide the trials (gate sets) are not the clips we report (test
   sets), and no speaker is in both. Nothing trains on either, and a check on names,
   sentences and sound proves it before each run.
5. Two builds are compared on the same clips, by what only one of them got right.
6. A trial asks for a gain that is shown and guards that hold. The targets of the goal
   are asked of the full run and of the file we ship.
7. We measure what we ship: the 4-bit file, in the app's engine, on this Mac.

What forced these rules, measured on our own data:

- The same model with 5-bit in place of 4-bit rounding moves clean Russian by 0.11
  points, and eleven checks allowed only 0.1.
- The crowd limit of 13% bad takes came from 100 clips, where the margin is 7% to 20%.
- Google's recordings have 30 English and 12 Russian speakers. By speaker their margin
  is 2.5 to 6.6 times wider than by clip, so more clips cannot make them a fine test.
- The dictation judge is stable: three rounds gave 50.3%, 49.0% and 49.0%. One score on
  151 clips has a margin of 8 points.
- The Russian trial trained on the same collections that two of its four test sets come
  from. Only Golos is clean.

What the measures still lack, and stage 0 builds:

- The owner's own takes, with the text checked by ear on this Mac, as the test of
  Russian mixed with English. They never leave the Mac, and only totals are reported.
- The test for names, addresses and links.
- A Russian set no model has seen, and 500 recorded sounds with no speech.
- Label quality as word errors on clips that people have labelled.
- 100 prompts read through the app in a cafe, an office and a street.
- The failure count and the clipped starts from the journal.

## The plan

The model, by stages. No stage is paid for before the one under it shows its result.

| Stage | Cost | It must show |
|---|---:|---|
| 0. This Mac | 0 | Every gate and test set built, with our model and each rival measured, margins included. Labels listened to and their errors measured. Two faults in the labels fixed (below). |
| 1. The card | about 5 USD | The rented card writes the same text as our engine on 198 of 200 clips. Every trial runs at 1/100 scale, from the first step to a file our engine runs. Labelled hours per paid hour, on real files. |
| 2. Six trials | 60 to 130 USD | One verdict each: crowd and noise, Russian, Hebrew, two languages in one take, cut pieces, English. The cheapest trial runs three times, for the noise between runs. The Russian trial has a second arm without the teacher's labels. |
| 2b. The full recipe, small | about 20 USD | Everything that passed, trained together on 1,000 hours of the trials' data, with every trial's rule judged again. |
| 3. Labels and the full run | 260 to 450 USD | About 10,000 hours of labels. After one pass the model is shown better than the starting model, with no guard shown worse at any checkpoint. |
| 4. Final | 15 to 25 USD | The test sets, measured once, next to the rivals. |
| 5. The ship gate | 0 | The table of the goal, for the 4-bit file in the app's engine: shown better on at least one line, and shown worse on none. Punctuation and capitals are guards in each language. |
| 6. In use | 0 | On the owner's Mac the new and old model take turns, take by take, for a week. Then two weeks as a choice anyone can turn on and off. Then it is the default. |

The method: we fine-tune Parakeet Ultra and do not train from nothing. A fixed copy
hears the clean clip and the trained copy hears it in noise and a crowd. A stronger
model writes the labels for each language. Speech in the other 23 languages is replayed
in every batch, 15% shared equally by language.

Two faults in the labels, found by review and fixed before any trial:

- **Russian labels erased English words.** The Russian teacher never writes a Latin
  letter, and our rule dropped almost every clip with an English word. A model trained
  on them would lose English inside Russian speech. The rule now keeps and writes those
  words, and the Russian trial is judged on mixed speech too.
- **English labels taught almost nothing.** On the clips we kept, our model already
  agreed with the label on 97.5% of words. The rule now keeps a clip when two of three
  models agree, and training draws more often from clips where our model differs.

The engine, in order. All of it is free work on this Mac except steps 6 and 7.

0. Explain two things the journal shows. In real use the graphics chip takes 63 ms
   plus 9.4 ms for each second of speech, about 60 ms more than on the bench. And 14 of
   the 32 slowest takes are stalls.
1. Try our own engine on Apple silicon in real use. For short takes it may already be
   faster than the graphics chip. The two take turns for a week, and the faster one for
   each length stays.
2. The start of the take: measure it with built-in and Bluetooth microphones, then fix
   it.
3. Names from where the person writes, judged by its own test.
4. Cut a long take with no pause while the person speaks, once the cut-pieces trial
   shows that a cut loses nothing. A take with pauses is already recognized that way.
5. Our own kernels on the Mac's graphics chip, after a probe shows they can win.
6. A model file with fewer bits per weight, trained that way.
7. A model that reads in order. It is a new encoder, so it is research, and it is
   judged on the whole goal table.

The engine stays in C. On the processor, 98.5% of the time is in matrix routines of a
few hundred lines that are the same instructions in any language.

Free work on the app that does not wait for the model:

- Hedges in the middle of a sentence, by something that judges each word and can only
  delete.
- A version of the levelling rule that leaves a far voice alone. The rule we ship
  raises another person's voice in the speaker's pauses.

Decisions that are the owner's: keeping his takes as a private test, reading the field
for names, shipping the Russian teacher itself as a model people can choose, and asking
the Dictation Bench to list us.

## What a reviewer should attack

- **Mixed clips against real rooms.** The crowd trial trains on voices we mix in. The
  only recorded check has 42 speakers.
- **One trial teaches that a quieter voice is not you, and another that it is.** The
  two-language trial now joins clips at most 10 dB apart, which is where the app's own
  levelling stops.
- **Labels from a teacher.** The Hebrew teacher is wrong on 16.8% of words itself.
- **The dictation gain.** The English teacher is only a little better than our model on
  most speech, so the model may gain less than half of the teacher's 12 points.
- **One owner's takes as a test.** They are one voice and a few microphones.
- **Nothing has run on a rented card yet.** The first run is in progress.
