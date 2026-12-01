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
