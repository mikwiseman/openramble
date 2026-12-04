# How the plan was revised

The brief in [../BRIEF.md](../BRIEF.md) is revised in rounds until a round changes no
decision. Each round is listed here with what it found and what changed. A finding that
was not taken is listed with the reason.

## Round 0, 1 December 2026: the audit

An audit of every stage against the question "does each goal have a measure, and can
each rule be judged". It wrote [../EVAL.md](../EVAL.md).

- Pass rules of 0.1 points could not be judged: rounding alone moves the score by more.
- The crowd limit came from 100 clips.
- English had no trial, real recordings were in no rule, and nothing checked the file
  we ship.

## Round 1, 1 December 2026: what a person feels

A rethink from the product side: what does a person who dictates notice, and is each of
those things measured.

| Finding | Change |
|---|---|
| The goal was a list of test results, not what a person feels. | The goal is now seven lines a person feels, each with one measure. The two public results follow from them. |
| Nothing measured dictation as it is spoken in Russian, or Russian mixed with English. Every Russian test is read speech. | Stage 0 builds a test from the owner's own takes, checked by ear on this Mac. Only totals leave it. It needs the owner's yes, because it keeps takes longer than the app does. |
| Failures were not a number. A model that is more accurate on average can still lose takes. | A count per 1,000 takes from the journal, before and after. |
| The ship gate asked for the goals to "hold". It did not say what happens when one line is better and another worse. | The gate is: shown better on at least one line, and shown worse on none. |
| No stage tested the model in real use before everyone gets it. | Stage 6: three days on the owner's Mac beside the old model, with the journal's counts. |
| Fifteen kept clips per language cannot bound the label error. With none wrong, the error could still be 18%. | A person listens first to the clips where a third model disagrees with the label. |
| The dictation target of 62% is the teacher's own score. | The target is 60% or more, shown on the same clips, and 70% with names from the field. |
| Two free changes to the app can be worth as much as the model on the dictation board, and they were waiting. | They are in the plan as work that does not wait for the model. |

## Round 2, 1 December 2026: four reviewers and a survey

A survey of evaluation practice ([evaluation-practice.md](evaluation-practice.md)) and
three independent reviewers who read the brief and the code: product, training, and
engine with execution. A fourth, on evaluation, reported after this round.

| Finding | From | Change |
|---|---|---|
| Russian labels erase English words. The teacher never writes a Latin letter, and the rule kept 11.6% of clips with an English word against 65.5% overall. | Training | The rule keeps and writes those words. The Russian trial is judged on mixed speech. |
| English labels teach almost nothing. On kept clips our model differs from the label in 2.54% of words, and the label's own error is 2.42%. | Training | A clip is kept when two of three models agree, and training draws more from clips where our model differs. |
| The full run is a recipe no trial ran, and two trials teach opposite things about a quieter voice. | Training | Stage 2b trains everything together on 1,000 hours and judges every rule again. The two-language trial joins clips at most 10 dB apart. |
| Trial rules asked for the final targets after 1% to 5% of the training. | Training | A trial asks for a gain that is shown and guards that hold. |
| The Russian trial trains on the collections two of its test sets come from. | Training, survey | It is judged on Golos and on a set no model has seen, and it has a second arm without the teacher's labels. |
| Replay falls to about 9% in the full run, and to 0.1% for the smallest language. | Training | 15% shared equally by language, and the higher learning rate only on the new Hebrew rows. |
| Margins drawn by clip are too narrow. Google's recordings have 42 speakers. | Survey | Margins are drawn by speaker or sentence. Those recordings stay as a check, and no rule is sized on them. |
| 5.65% is a mean of nine sets, two of them private. Our model is already listed, at 6.56%. | Survey, product | The public result is: below FluidVoice on the seven public sets, with the decoding the app ships. First place is not a goal. |
| A rival can ship the Russian teacher itself in a day, and it is 43% better than our model on plain Russian. | Product | Our Russian must be ahead on mixed speech, which now has a measure. Shipping the teacher as a model people can choose is put to the owner. |
| The Dictation Bench cannot show names from the field, because its test has no field. Its judges ignore punctuation and capitals. | Product | Names get a test of their own. Punctuation and capitals are guards at the ship gate. |
| The speed target was set where nobody feels it. The median already matches the fastest apps. People feel the slow takes and a cut start. | Product, engine | The measure is the share of takes over 300 ms, from one mark, and a new line counts takes with a cut start. |
| The journal already splits the wait: in real use the graphics chip costs 60 ms more than on the bench, and 14 of the 32 slowest takes are stalls. | Engine | Step 0 is to explain those two. |
| Recognizing finished stretches while the person speaks already ships for takes with a pause. It cannot change the median. | Engine | The step is now: cut a take with no pause, after the cut-pieces trial. |
| Our own engine may already beat the graphics chip on short takes in real use. | Engine | The two take turns for a week. Our own kernels on the graphics chip move to the end. |
| A model that reads in order is a new encoder. | Engine | It is research, last in the order. |
| Three days on one Mac cannot judge a model: 45 takes give a margin of 314 to 821 ms. | Engine, product | Old and new take turns take by take for a week, then two weeks as a choice with one click back. |
| Labelling cost comes from published speeds. The safety timer ran on a Mac that can sleep, and deleting lost the results. | Engine | Stage 1 measures labelled hours per paid hour. The timer keeps the Mac awake and copies before it deletes. |
| The levelling rule we ship raises another person's voice in the speaker's pauses. | Product | A version that leaves a far voice alone is free work on the app. The owner chose to ship the rule as it is on 30 November. |

Not taken:

- **"Within 15% of the Russian teacher on plain Russian."** It asks for 34% fewer
  errors from a student of that teacher. The target stays at 25%, and the gap to the
  teacher is stated in the brief.
- **"Move the kernels on the graphics chip behind everything."** They stay in the plan,
  after a probe, because the owner asked for one engine of our own on every Mac.

## Round 2, late: the evaluation reviewer

| Finding | Change |
|---|---|
| A guard that passes only when the whole margin lies under a limit taken from that margin lets an unchanged model pass one run in two. The ship gate's "shown worse on none" errs the other way: 151 clips show no loss under 8 points. | A guard names the loss we refuse and passes when the worst end of the margin is inside it. |
| 151 clips cannot show a gain of 6 points. The teacher itself wins 24 drafts and loses 6. And it makes more word errors than our model, so word errors do not predict a clean draft. | The technical measure for a clean draft is the share of clips with no error. English waits for a larger judged set. |
| Six of Google's speakers carry 86% of our gap to FluidVoice, and the same speakers were in the gate and test parts. | The parts are split by speaker, and no rule is sized on that set. |
| Hebrew was read on its 108 test clips at every checkpoint, with a margin of 16.6% to 24.8% against a 10% target. | Hebrew is judged on ivrit.ai's sets, split into a gate and a test part. |
| Checking a draft by ear keeps its errors and favours the model that wrote it. | The owner judges the takes where two models differ, without knowing which is which. |

## Round 3, 1 December 2026: how it fails, the owner's principles, and the fixes

Three reviewers. Two of them reached the same main finding on their own.

| Finding | From | Change |
|---|---|---|
| Nothing reached a user for about seven weeks, and the first week was all measuring. | Failure, principles | The plan is now small steps that each ship. Three faults from the journal come first, and they need no server. |
| The crowd trial needs no labels, costs about 4 USD a run and aims at the widest gap to the rival. | Failure, principles | It is the first model, and it ships by itself when it passes. |
| Six trials, a combined rehearsal and one full run made every gain wait for the slowest one. Trials 4 and 5 are judged on 40 clips and on a guard that mostly reads "not shown". | Principles | One model at a time: crowd, Russian, English. Each is trained on top of the last, and its trial is the small version of exactly what would ship. The combined rehearsal is gone. |
| Hebrew's target is parity with a model that already ships. It is the largest trial, the only change to the vocabulary, and a third of the labels. | Failure, principles | It is put to the owner as "later". |
| Taking turns cannot judge a model: a week gives 52 takes an arm, and 20% against 10% of slow takes is 10 takes against 5. | Failure, principles | The new model runs on every take after the shipped one has pasted, and the owner judges only the takes that differ. That is also how his private test grows. |
| The 4-bit file was first scored at the last stage, and 4 bits cost 1.5 points on recorded crowd speech. | Failure | The 4-bit file goes through the ship gate after every trial that passes. |
| The full run's stop rule read sets that no longer decide anything. | Failure | A model is judged by the gain checks of its own trial. |
| The fix for the two-language trial was not enough, and the loss it trains against came from recordings 16 dB apart, which one microphone does not produce. | Failure | The trial waits until real takes show the loss. |
| Every measure was to be built before anything ran. | Principles | A measure is built when its step needs it. |

The round ended here at the owner's word: no further confirming round.
