# Can a lip reader learn one person's lips?

Yes. Five minutes of a person's own films take 13 of 100 mistakes away, somebody else's five minutes add some, and the gain comes from the lips
and not from the person's favourite words. 28 and 29 December 2026.

The reader is FLARE Large, 400 million numbers, lips only, without any sound. What it is and what else was tried with it stands in
[lip-team-2026-12](../lip-team-2026-12/README.md). How Ramble gives such a lesson: [docs/lip-lessons.md](../../docs/lip-lessons.md).

## How it was measured

Free films (CC BY) of people who talk to a camera, one channel one person. Every channel was looked at by eye: 9 of 31 fell out because guests
sat in them. The words were written by Voice 5.1 from the sound. A lesson and its test never come from the same film.

13 people chose how to teach. 10 others count: nothing was chosen on them. The limits were written down before: 5 minutes have to take at least
10% of the mistakes away with a range above zero, the exam may let nobody get worse by more than 2 of 100, and a stranger's lesson may bring less
than half of one's own.

## What it brings

Wrong words of 100, the 10 people who count, ordinary speech:

| lesson | before | after | fewer (range) | better |
|---|---:|---:|---:|---:|
| 1 minute | 28.4 | 26.4 | 2.0 (0.7 to 3.4) | 8 of 10 |
| **5 minutes** | **28.4** | **24.7** | **3.7 (2.0 to 5.8)** | **9 of 10** |
| 5 minutes, only lessons that pass their exam | 28.4 | 25.3 | 3.2 (1.5 to 5.2) | |
| 15 minutes, 5 people who have so many | 24.8 | 19.6 | 5.2 (3.6 to 8.2) | 5 of 5 |
| 5 minutes of a stranger | 28.4 | 29.8 | 1.4 more (0.0 to 2.9) | 3 of 10 |

The lips or only the favourite words? The same 5-minute lessons once more, with a blank picture in place of the face, so that only the words can teach:
28.4 to 28.3. What the real face brings on top of that: 3.6 fewer (2.3 to 5.1), 10 of 10 better. So it learns the lips.

A second set of 13 people, films that nobody had sorted, guests among them: 36.8 to 32.5 after 5 minutes (4.2 fewer, 1.9 to 7.1), 11 of 13 better.

## How to teach

What was tried on the people who choose, 5 minutes each. One kind of number alone (norms, narrow pairs, attention, a whole copy of the layers) took
about 1 of 27 away. Norms and narrow pairs of rank 8 together took twice as much. Three times the rate was worse, so were 24 times through instead
of 8. The way that stayed: 4.8 million numbers, rate 3e-4, 8 times through, 14 seconds on an L40S.

- A too strong lesson makes the held-back sentences likelier and the words worse all the same (norms alone at 3e-3: 18.5 to 24.4). So the exam is
  a guard and no proof.
- Every picture as it is and in four versions changed a little (24.7), or only as it is (24.8): the same. So a lesson needs nothing but
  what the eyes gave once, while the person dictated, and no picture has to be kept.
- Teaching all 400 million numbers, the eyes too, needs the pictures and brings little more: 28.3 to 24.2 after 5 minutes (10 of 10 better), 24.7 to
  19.3 after 15 (5 of 5). The small part has 24.7 and 19.6. So Ramble takes the small one and keeps no picture. The eyes alone brought 0.4.

Time on a Mac with M5 Max, a lesson with its exam, with made-up numbers of the real size:

| | 5 minutes of film | 15 minutes | memory |
|---|---:|---:|---:|
| the finished program, `pace.py` | 81 s | 224 s | 0.9 GB |
| the same lesson in PyTorch | 25 s | | 3.3 GB, 10.9 on the graphics |

The program is slower on purpose. It keeps one layer at a time and computes each layer twice, and its exam runs in Ramble's own engine. It
teaches while nobody dictates, so memory counts more than speed.

The finished program once with the real reader and one of the people who choose, 3.4 minutes of one film: the exam went from 0.353 to 0.323, the part
stayed, and in two other films of the same person 121 wrong words of 793 became 108 (15.3 to 13.6 of 100). One person, so it only shows that the
program does what the numbers above come from.

The exam used to ask only whether the right words got likelier. A photo in front of the camera passed it: a lesson also learns which words
somebody likes. The counts above don't rest on it (they count wrong words, and a lesson with a blank picture brought nothing), but the program
did. Now the same sentences are read once more beside other lips, and a part stays only if the right lips gain more. One person who chooses, 2.5
minutes, 37 sentences of three other films: trust in the right words 64.7 to 67.2 of 100 with the right lips, 3.3 to 3.4 with others. The same
lesson with every sentence's words beside another sentence's lips, so that only words can teach: 64.7 down to 58.1, others 3.3 to 4.6. Its own
exam had called that lesson better.

The finished program with the real reader, 2.1 minutes of one person that teach, 0.7 that test. How unlikely the right words are, less is better:

| | right lips | other lips | |
|---|---:|---:|---|
| a real person | 0.534 to 0.520 | 3.596 to 3.545 | kept |
| the same person as a photo that never moves | 3.511 to 3.175 | 3.563 to 3.192 | refused |

The old exam would have kept both, and the photo with the bigger gain. The first line also says why certainty is compared and not these numbers: 0.014
less is a bigger step where the reader is nearly sure (58.6 to 59.4 of 100) than 0.051 less where it only guesses (2.7 to 2.9).

The new question throws no good lesson away. Nine counting people on the shared reader: of the lessons with their own lips 8 made the right words
likelier, and all 8 stay. Of the lessons with other sentences' lips none did, and none stays.

Every lesson with more passes was no better, every lesson with more film was: people who choose, all numbers learning, 24 times through 5 minutes 22.1
(8 times 22.3), 15 minutes 25.1 to 20.2, 11 of 11 better.

## One lesson for everybody

The whole reader, 400 million numbers, learned from 80 hours out of 895 free films of people who talk to a camera or in a hearing: 89 minutes on an L40S,
rate 1e-4 falling to nothing. A first try of twice that length was stopped: after an hour it only learned its films by heart (people who choose
25.4, then 25.7 and 26.2). How much of the taught reader is taken, three quarters, was picked by the people who choose (27.0 to 24.8).

Wrong words of 100, lips alone, people who neither taught nor chose, read once:

| | before | after | fewer (range) | better |
|---|---:|---:|---:|---:|
| ordinary speech, 15 people | 34.9 | 31.8 | 3.1 (1.9 to 4.5) | 14 of 15 |
| whispers, 35 people | 42.9 | 41.9 | 0.9 (-1.5 to 3.4) | 14 of 35 |
| of these, nothing before the mouth | 27.0 | 27.7 | -0.7 (-3.6 to 1.6) | |
| whispers, 71 more people, nothing before the mouth | 32.2 | 31.0 | 1.2, which is 4% (-2% to 8%) | 33 of 71 |

The limit written down before was 10% fewer mistakes in whispers with a free mouth, so this is a miss, and Ramble keeps the reader its makers gave.
Films of people who talk teach talking, and they do whispers no harm. For ordinary speech the gain is real and 9%.

Both lessons add up when people talk. The same ten people as in the first table, 5 minutes of their own:

| reader | wrong of 100 |
|---|---:|
| as its makers give it | 28.4 |
| taught by other people's films | 25.4 |
| taught by one's own 5 minutes | 24.7 |
| both | 23.3 |

Both against one's own alone: 1.5 fewer (0.8 to 2.3), 9 of 10 better. That one's own 5 minutes teach more than other people's 80 hours isn't shown
(0.7 fewer, from 0.3 more to 1.7 fewer).

With 15 minutes of one's own, five people: 24.8, shared 21.2, own 19.6, both 18.7. One minute on top of the shared lesson is no sure gain:
25.4 to 24.8 (from 0.8 more to 2.2 fewer).

## With the ear beside it

A reader taught by its own person is surer of itself everywhere, and in a dictation spoken aloud the ear is mostly right. Does the surer reader
outvote it? The ten counting people again, other films than their lessons', 336 takes and 40 in which they say nothing. Computed MacBook rooms, one
microphone, the app's own code, `LipTeam` with a face it doesn't know. Limits written before, opened once on 29 December.

Wrong words of 100:

| | no camera | today's reader | taught, 2 minutes | taught, 5 minutes | a stranger's 2 minutes |
|---|---:|---:|---:|---:|---:|
| colleagues beside them, 224 takes | 23.9 | 16.2 | 15.9 | 16.2 | 17.1 |
| nobody else, 112 takes | 5.6 | 4.2 | 4.1 | 4.2 | 4.3 |
| the lips alone, same takes | | 26.8 | 25.4 | 24.1 | 28.0 |

No harm and no help: 2 minutes against today's reader 0.3 fewer (1.7 more to 2.0 fewer), 4 people better, 5 worse. Of 60 takes that the ear had right to
the last word the taught reader broke 1. Strangers' words in 7 of 40 silent takes with every reader and without a camera. So the lesson may be worn for
everything, and what it's good for is lips without a sound. A stranger's lesson costs 0.9 of 100 (0.1 to 2.3), so whose lips teach has to be sure.

## Do somebody's own whispers teach?

The lesson of [How to teach](#how-to-teach) once more, this time from whispered film: five minutes at most out of the minutes 2 to 9 of a film, words
by the app's own English model, the film's second minute as the test. 28 people, 92 whispers, lips alone. These people had helped to choose things
before, so this is practice. The line was written before anybody was taught: 20% fewer wrong words over all 92, and the range over people above zero.
Four people had too little usable film for a lesson and count with today's reader.

| | wrong words of 100, the 24 people with a lesson | fewer, range over people | over all 28 |
|---|---:|---:|---:|
| own film, 5 minutes | 47.5 to 42.0 | 5.5 (-0.4 to 10.9) | 45.7 to 40.6, 11% fewer |
| own film, 2 minutes | 47.5 to 44.8 | 2.7 (-1.5 to 6.9) | 45.7 to 43.2, 5% fewer |
| a stranger's film, 5 minutes | 43.9 to 47.5 | 3.6 more (0.9 to 6.8 more) | |

**Missed.** A part that fails its exam isn't worn here, as in the app. 17 of 24 people got better and 3 worse, and a stranger's film harms, so it is
the person's own mouth that teaches. But it is half of what was asked, and that under kinder conditions than at a desk: lesson and test come from one
film. So Ramble offers no lip lesson from whispers, and ear and lips together weren't counted.

Seen afterwards, so only a hint: the taught reader knows better when it is right. Of the words it is surest of (chance over -0.25 a piece) it shows 48
of 100 with 12.2 wrong, today's reader 42 with 16.3. (The stranger's row has other people in it, because everybody wears the next one's lesson.)

## Russian lips

FLARE reads English. Can it learn Russian from free films? Voice of America's Russian films, public domain, with words written by GigaAM. (Counted
against Voice 5.1's words the result is the same to a tenth.) FLARE's eyes stay as they are, the rest learns. 50 people whose voices are in no lesson film: 20 choose, 30 count, once (343 pieces, 5,761
words, lips alone). The lines were written on 29 December before anything was taught: at most 65 wrong words of 100 with 60 hours, and at least 4
fewer than with 30.

| lesson | passes | choosing people | counting people |
|---|---:|---:|---:|
| 30 hours | 24 | 71.1 | 73.9 |
| 60 hours | 24 | 65.9 | 67.4 |
| 60 hours, somebody else's lips | | | 110.7 |
| all 79.7 hours, read after the verdict | 15 | 63.5 | 66.4 |

**Missed**, by 2.4. Twice the film does help: 6.5 fewer (5.0 to 8.1), 26 of 30 people better. But the last 20 hours brought only 1.0 (0.6 more to 2.6
fewer). Three points can't say whether more film gets under 65 (perhaps at 100 to 200 hours) or whether it stalls there because the eyes don't learn.
Only 35% of the hours with a face and words could teach, because every film with a voice like one of the 50 leaves the lessons. So Russian lips wait.

## Not known

Whether a lesson from ordinary speech helps the same person's whispers. A shared one didn't. A laptop's camera from below: these films were made
to be watched. Whispers with ear and lips together: no free film shows one person who both talks and whispers.

## The programs

`for-ramble.py` turns a reader taught in PyTorch into the file Ramble reads, on the pattern of the one in use: with today's reader it gives today's file
again, bit for bit. `flare.py` is the reader in PyTorch, written from our own C. `reference.py` writes what it computes for one film, its slopes and one step, and
`LipReferenceTests` in `Packages/LessonHelper` compares the lesson in Swift with it: slopes apart by at most 0.0005, a step by 0.8%. Both need a
reader's file and a film that aren't in this repository.
