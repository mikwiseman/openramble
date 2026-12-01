# OpenRamble voice: the goal, the evaluation and the plan

The brief of 1 December 2026, fourth version, after three rounds of review. It is
written to be checked by someone who has not seen the project.
[notes/plan-reviews.md](notes/plan-reviews.md) records what each round found and
changed. The details are in [EVAL.md](EVAL.md), [ENGINE.md](ENGINE.md),
[TRAINING.md](TRAINING.md), [CROWD.md](CROWD.md), [NEXT.md](NEXT.md) and
[notes/evaluation-practice.md](notes/evaluation-practice.md). Where one of them
differs from this page, this page is right.

## What OpenRamble is

Local dictation for Mac, Windows, Linux and iPhone: hold a key, speak, release it, and
the text appears in the app you are in. Nothing leaves the computer. It ships Parakeet
Ultra, a 600 million parameter model (CC BY 4.0), as a 4-bit file of 486 MB. Its nearest
rival is FluidVoice, which is also local and open source.

## Three things no one will do better

Chosen on 1 December 2026. On clean speech every good local model is level (ours 4.84%,
FluidVoice Pro 4.85%), and all of them keep the voice on the computer. So we compete
where a real gap exists and we can close it.

| # | The bet | Best on the market today | Ours today | We win when |
|---|---|---|---|---|
| 1 | Someone talks behind you, and only your words come out | FluidVoice Mini: 5% of takes go wrong when a voice talks in your pauses. Apple writes the fewest words in silence, 23 a minute | 72% as shipped (61% without the levelling rule), and 54 words a minute in silence | Fewer bad takes than Mini, and under 5 words a minute in silence |
| 2 | Russian the way people speak it, with English inside | GigaAM, offered in Handy: 5.32% on four Russian sets, and it never writes a Latin letter | 9.33% | Fewest errors on Russian with English inside, and under 7% on plain Russian |
| 3 | The text is there at once, on any computer | Not measured across apps yet. FluidVoice's own model needs an Apple chip; Handy runs transcribe.cpp everywhere | Half of takes in 194 ms, 42 of 206 over 300 ms. Our engine is 1.5 to 2.5 times faster than transcribe.cpp at the same threads | Fewer than 1 take in 10 over 300 ms on every computer, measured beside FluidVoice and Handy |

Why Mini beats Pro in a crowd: Pro was taught to copy the model we ship, and Mini was
taught on noisy speech with a clean copy of itself as the teacher. Mini pays for it on
clean speech, 5.38% against 4.85%. That method is our model 1.

## The goal

A person dictates and does not have to fix the text or wait for it, wherever they are,
with nothing leaving the device. We get there by a better model and a faster engine,
in small steps that each ship.

| What a person feels | How we measure it | Today | Target |
|---|---|---|---|
| It is right in a crowd | Bad takes when another person talks in the speaker's pauses | 51% to 91%. FluidVoice 7% to 13% | Better than every on-device rival, and no text when the speaker is silent |
| The text is there at once, from the first sound | Takes over 300 ms from key release to paste, and takes whose start is cut, in real use | 42 of 206 takes over 300 ms. 31 of 178 with a cut start | Fewer than 1 in 10 over 300 ms. Fewer than 1 in 50 cut |
| It is right in my language | Russian word errors on sets nothing trains on, and English words kept inside Russian speech | 9.28% on four sets. The best Russian model has 5.32% and writes no English word | At least 25% fewer errors, with no English word lost |
| The text is right the first time | Drafts that need no edit, on the same clips for two builds: the public Dictation Bench and the owner's own takes | 54% in English. Cloud leaders 83%, Apple 35% | A gain that is shown. 60% is the aim |
| It never loses a take | Takes per 1,000 with no text, a stall, the wrong alphabet, or text when nobody spoke | Not one number yet | Counted before, and not worse after |
| It is light and private | File size, memory, and a check that fails the build if app code touches the network | 486 MB. Our engine holds 118 MB. The check holds | No larger. Under 150 MB on every computer. The check holds |

One result others can check without us: on the Open ASR Leaderboard's seven public
sets, below FluidVoice's model with the decoding the app ships. Today the best open
model under 1 billion parameters has 4.96%, FluidVoice 5.43% and our model 6.05%.

## The evaluation

The table above decides what ships. Technical measures decide the trials, and each is
there because it predicts a line of the table.

1. **A measure before the money.** Every step has its measure built before it is paid
   for, and no sooner.
2. **A rule before the run.** Every step ends with a result judged by a rule written
   first.
3. **A margin on every number.** We draw speakers again 2,000 times, because clips of
   one speaker are alike. A gain passes when its whole margin is beyond zero. A guard
   names the loss we refuse, and passes when the worst end of its margin is inside it.
   Anything else is "not shown".
4. **Clean sets.** The clips that decide are not the clips we report, no speaker is in
   both, and a check proves that nothing trains on either.
5. **The same clips for both builds.** Two builds are compared by what only one of them
   got right. In real use the new model runs on every take after the shipped one has
   pasted, and the owner judges only the takes that differ, without knowing which is
   which.
6. **A trial is the small version of exactly what would ship.** It asks for a gain that
   is shown and guards that hold. The targets are asked of what ships.
7. **We measure what we ship.** The 4-bit file, in the app's engine, on this Mac, after
   every trial that passes.

What forced these rules, measured on our own data:

- Rounding the same model to 5 bits in place of 4 moves clean Russian by 0.11 points,
  and eleven checks allowed only 0.1.
- The crowd limit of 13% came from 100 clips, where 7% and 20% look the same.
- Google's recorded test has 42 speakers, and six of them carry 86% of our gap to
  FluidVoice.
- On the dictation board the teacher model makes more word errors than ours and still
  has 12 points more clean drafts. So the measure that predicts a clean draft is the
  share of clips with no error, and word errors are not.
- The dictation judge is stable: 50.3%, 49.0% and 49.0% in three rounds. One score on
  151 clips still has a margin of 8 points.
- Two of the four Russian test sets come from collections we train on.

## The plan

Small steps in order. Each one ends in something that ships.

| Step | Cost | What it is | It ships when |
|---|---:|---|---|
| Now | 0 | Three faults the journal shows: 14 of the 32 slowest takes are stalls, 31 of 178 starts are cut, and the levelling rule raises another person's voice. Also the switch that runs a second model on every take. | Each fix is shown on its own count |
| Model 1: the crowd | 20 to 70 USD | A fixed copy hears the clean clip and the trained copy hears it in a crowd. It needs no labels. The rented card is checked first, then the trial runs three times. | Shown better on bad takes in a crowd, clean speech and silence not worse, as the 4-bit file, then on the owner's Mac |
| Model 2: Russian | 100 to 200 USD | Labels from the best Russian model, with the English words kept and their errors measured on clips people labelled. A second arm trains without them. It is trained on top of model 1, with the crowd in every batch. | Shown better on clean Russian sets, no English word lost, model 1's gain kept |
| Model 3: English | up to 200 USD | Labels kept when two of three models agree, drawn more often where our model is wrong. | It starts when 300 of the owner's takes are judged, or the board runs all 759 clips |
| Later, each only when evidence asks | | Hebrew in the same model, two languages in one take, cut pieces, a smaller file, a model that reads in order | |

The first three models stay under 500 USD together. Every model's file goes through the
same path: the ship gate on this Mac, then beside the shipped model on the owner's Mac,
then a choice anyone can turn on and off for two weeks, then the default.

The engine, in order, all free work on this Mac:

1. Explain the stalls, and the 60 ms that the graphics chip takes in real use beyond
   what it takes on the bench.
2. Run our own engine on the same takes as the graphics chip. For short takes it may
   already be faster, and the faster one for each length stays.
3. The start of the take, with built-in and Bluetooth microphones.
4. Names from where the person writes, judged by a test built for it.
5. Later: cut a long take with no pause, our own kernels on the graphics chip, fewer
   bits, a model that reads in order.

The engine stays in C. On the processor, 98.5% of the time is in matrix routines of a
few hundred lines that are the same instructions in any language.

## Decisions that are the owner's

1. **Keep the takes where two models differ, on this Mac only.** They become the
   private test of rule 5.
2. **Hebrew later.** It ships today as a separate model. Putting it into the main model
   is the largest and riskiest run, for a result nobody would feel yet. Two reviewers
   advised leaving it out of the first rounds.
3. **The best Russian model as a choice in the app,** as Hebrew is. It sets what model 2
   must beat.
4. **Read the field for names.** It changes the privacy text.

## What is still not known

- Whether a crowd gain on voices we mix in holds in real rooms. The owner's takes are
  the check.
- Whether 300 hours are enough for model 1. If the gain is shown and small, the same
  run is made larger before model 2.
- How much of the teacher's 12 points a student keeps on dictation.
- Why some training steps on the rented card take a minute. The first run found it.
