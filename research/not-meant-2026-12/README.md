# An ear for words that were not meant

While the next thought loads, the mouth goes on: "it's, like, we should we should wait". An editor crosses such words out. Word lists can't do it:
"like" goes in "it was like really late" and stays in "I like it". The sound tells them apart, and Voice 5.1's own frames hold what it takes: one row of
640 weights over a word's mean frame says how sure it is that the word was not meant. It costs nothing to run and needs no other model.

`ore_cross_out` in `engine/src/ore_decoder.c`, switched on by `ore_session_set_crossing_out`. It only ever takes whole words out.

## What never goes

Written in the engine as rules, because a wrong deletion is worse than a filler that stays:

- numbers, names, "not" and its kin, words from the person's dictionary, and the whole run of words around one;
- "like" (or "типа") before a number, an amount or a length of time: "it takes like 10 minutes" is a guess, "it takes 10 minutes" a fact;
- "scratch that", and the "I mean" of "on Tuesday, I mean, on Wednesday", which the text steps read;
- a dictation that would have nothing left;
- "uh" and "um", which the text steps take out in every language.

What was said twice around a crossed-out stretch goes with it: in "we need, you know, we need more" the first "we need" goes too, up to three
words, but never a number and never "very, very".

## It speaks English only

A row works in the language of its lessons. Without a gate the English row took meant words out of French, Spanish and Italian, about one in
1,000. So it crosses out only where the text reads as English, told by the most common small words. That leaves 1.3 of 100 words of the
English meetings unheard, mostly very short answers.

A Russian row was tried and stays out: 17,668 words of 129 people from captioned videos (YODAS2, CC BY), 625 of them crossed out by the same
editor. On 38 other people it took 31 words out, 29 rightly, but found only 15 of 100; the bar, written before, was 95 right and 20 found.
Neighbouring frames, pauses and the word itself as extra lessons gave nothing. Rules on Russian words and their commas find more, so
the text steps do that work. About twice as many people would be the next thing to try; the engine has the place for the row.

## The same ear for everybody

An ear that learns how one person fills, from their earlier dictations and with nobody correcting, was tried in eight ways: the person's mean sound taken
away, the threshold moved by how often the ear fires on their earlier words, and the same for each word. 67 people of the lessons, each judged by a row
that never heard them, the first 40 of 100 words as history: at 98 of 100 right the common ear finds 45.6 of 100, the personal ones 32 to 44. Not built.

## Lessons

`teach.py` makes the row and its threshold in a few seconds.

- 21,100 words of 67 people in public meetings (AMI, CC BY 4.0, headset microphones), as Voice 5.1 wrote them. Claude Opus 5.6 was the editor, with the
  rules in `editor.txt`: it may only delete whole words, and in doubt it keeps them.
- 4,000 words read aloud in English and Russian, all kept. Without them the row would cross out 3 to 5 of 1,000 words in read Russian.
- The threshold is where 98 of 100 crossed-out words are right in people the row was not taught on, found inside the lessons.

## Numbers, 23 December 2026

People the row never heard, everything through the engine:

| recordings | words | crossed out | right |
|---|---|---|---|
| 16 people in English meetings | 18,398 | 1,281 | 98.3 of 100; of the 3,075 words the editor crossed out it finds 40.9 of 100 |
| English read aloud, 40 dictations looked at word by word | 715 | 0 | nothing to cross out |
| Dictation Bench, 151 dictations | | 14 places | all 14, by one judge who saw both texts |

- One judge and one round decided what was right, and the judge is of the same kind as the editor. Editors also disagree with each other: that is why more people among the
  lessons, or a small net in the place of the row, add little.
- Nobody has tried it in the apps yet. The lessons are meetings: people who talk to people, not to a machine.
