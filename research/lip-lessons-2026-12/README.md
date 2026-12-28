# Can a lip reader learn one person's lips?

Yes. Five minutes of a person's own films take 13 of 100 mistakes away, somebody else's five minutes add some, and most of the gain comes from
the lips and not from the person's favourite words. 28 and 29 December 2026.

The reader is FLARE Large, 200 million numbers, lips only, without any sound. What it is and what else was tried with it stands in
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

The lips or only the favourite words? The same 5-minute lessons once more, with a blank picture in place of the face, so that only the words can teach.
Plain mean of the ten people: 29.1 before, 28.6 after the blank lesson, 25.2 after the real one. So it learns the lips.

## How to teach

What was tried on the people who choose, 5 minutes each. One kind of number alone (norms, narrow pairs, attention, a whole copy of the layers) took
about 1 of 27 away. Norms and narrow pairs of rank 8 together took twice as much. Three times the rate was worse, so were 24 times through instead
of 8. The way that stayed: 4.8 million numbers, rate 3e-4, 8 times through, 14 seconds on an L40S.

- A too strong lesson makes the held-back sentences likelier and the words worse all the same (norms alone at 3e-3: 18.5 to 24.4). So the exam is
  a guard and no proof.
- The eyes can learn too, if they get the pictures: 25.5 to 22.3 on the 13 choosing people, all 13 better (all 400 million numbers, 6e-5, 8 times
  through). That would mean keeping pictures of a face, so Ramble doesn't.

## Not known

Whispers of the same person after a lesson from ordinary speech. A laptop's camera from below: these films were made to be watched. Anything but
English. Whether a lesson still helps once ear and lips decide together.

## The programs

`flare.py` is the reader in PyTorch, written from our own C. `reference.py` writes what it computes for one film, its slopes and one step, and
`LipReferenceTests` in `Packages/LessonHelper` compares the lesson in Swift with it: slopes apart by at most 0.0005, a step by 0.8%. Both need a
reader's file and a film that aren't in this repository.
