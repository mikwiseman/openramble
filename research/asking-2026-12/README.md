# Hearing that you ask

"Should we eat pizza tonight" came without any mark, and "You broke the vacuum." with a full stop, although the voice asked. In free English Voice 5.1
leaves out six of ten question marks. `ore_hear_questions` in `engine/src/ore_decoder.c` puts them in. Nobody has to do anything, and no word changes.

## How it works

At the end of a word the model adds up what it heard and what was said so far: 640 numbers, the hidden layer of its joint network. Its own choice of a mark
is made frame by frame and has to win against silence. One more row of 640 weights reads the mean over all frames up to the next word instead, and says how
sure it is that a question ends there. It has no word lists and no language.

The rules around it, chosen on the lessons:

- a question mark goes after the last word, or in the place of a comma or a full stop; no other mark is ever taken away;
- where the model wrote no mark and the person goes on, nothing goes in. The voice also rises when a word is stressed, and "our group did not? confirm" is worse
  than a lost mark;
- a sentence that ends with a question mark gets none inside: "okay, how do we get it?";
- "you know," in the middle and "scratch that" keep their marks, because the text steps read them by those;
- not in Greek, which asks with ";";
- the next word gets a capital.

It is a part of the marks (`ore_session_set_marks`), so it is off where the text has to stay as the model wrote it.

## Lessons

`teach.py` makes the row in a few seconds from `lessons.npz` (not in the repository).

- Public meetings with a text written by hand (AMI, CC BY 4.0, headset microphones): natural takes, and takes chosen because they hold a question.
- Videos with captions written by people (YODAS2, `espnet/yodas2.1`, CC BY): questions and as many other sentences, in English, Russian, German, Spanish, French
  and Italian.

9,623 places after a word, 1,314 questions, 342 people. The threshold and the rules were chosen on people the row had not heard, by leaving their takes out.

## Numbers, 24 December 2026

Question marks of the hand-written text that Ramble writes too, and how many of all it writes are in that text (Voice 5.1, one guess):

| | questions | before | now | new marks |
|---|---|---|---|---|
| **People in none of the lessons:** 547 natural takes of 16 people in meetings | 104 | 45 of 100, 81 right | 66 of 100, 73 right | 36 |
| 250 takes of the same people that hold a question | 246 | 36, 91 right | 65, 91 right | 76 |
| People left out of the lessons one group at a time: English meetings, natural takes | 161 | 36, 77 right | 59, 74 right | 54 |
| English captions | 226 | 81, 92 right | 83, 92 right | 6 |
| Russian captions | 221 | 73, 89 right | 77, 87 right | 16 |
| German captions | 136 | 71, 94 right | 74, 94 right | 4 |
| French captions | 82 | 67, 93 right | 78, 94 right | 9 |
| Spanish captions | 34 | 47, 94 right | 53, 95 right | 2 |
| Italian captions | 51 | 73, 90 right | 75, 88 right | 2 |

- The text of the meetings leaves many question marks out. An editor (Claude Opus 5.6) read the places without knowing who wrote what: of the 36 new marks in natural
  takes 26 are right, 5 fine either way and 5 wrong (3 of these 5 stand in the hand-written text, by people who heard them). With the 58 from before, 8 of 94 are wrong.
- The bar was written before the test: at least 60 of 100 found, and no more than 10 of 100 of all question marks judged wrong.
- Taught without any German, Spanish, French or Italian, the row does nearly the same there. So it needs no list of languages.
- Where nobody asks, nearly nothing is added. LibriSpeech, 128 takes: one new question mark, where the character asks ("something, I suppose?"). Acted Russian phone
  messages (RESON), 124 takes: two new ones, one of them wrong. Actors (StressPresso, a text without any marks), 202 takes: two new ones, both on the
  same sentence, which asks indeed.
- StressTest, 202 takes, the same words said with another stress: 24 of 43 question marks before, 38 now, two in sentences whose text has
  none. It showed the fault of an earlier form, a question mark at a stressed word, so it is no fresh test.
- In none of these takes a word changed.

## Surer before it writes, for version 0.69

The table above was made with the threshold at 0.05. When the parts of 0.69 were joined, 191 read sentences of FLEURS (107 English, 84 Russian, not one a question)
got six new question marks: "at least two were hospital health workers?". A question mark behind a plain sentence is worse than a missing one, so the threshold is
0.2 now. Places after a word, judged by the row alone, without the rules around it, people who are in none of its lessons:

| threshold | questions found, natural takes | right | wrong new marks | found, takes with a question | right | wrong new marks | FLEURS, wrong |
|---|---|---|---|---|---|---|---|
| without the row | 45 of 100 | 81 | 0 | 36 of 100 | 91 | 0 | 0 of 191 |
| 0.05 | 73 | 71 | 20 | 74 | 89 | 13 | 6 |
| 0.2, in the app | 66 | 76 | 11 | 70 | 92 | 6 | 2 |
| 0.4 | 62 | 81 | 4 | 62 | 94 | 0 | 2 |

The new threshold was chosen with all of these in view, so none of them is a fresh test of it.
