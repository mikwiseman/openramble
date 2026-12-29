# Talking aloud beside louder colleagues: one idea missed, one passed

Somebody dictates in an office, and the colleagues behind them are louder than they are. A MacBook has three microphones, Ramble aims them at the
person, Voice 5.1 with Voice Lock writes what the person said, and the English model writes the same sound better. The last step compares the two texts
and cuts four or more words in a row that Voice 5.1 didn't have, as somebody else's. That is right when a stranger talks. It is wrong when Voice Lock
missed the person's own words. Two ways out were tried:

1. **Listen once more.** Where the two texts differ by more than a fifth of the words, the English model listens again, for the person alone, and that
   text is the take. For three aimed microphones, no camera.
2. **Ask the lips.** With one microphone, FLARE's sentence comes to the same table as the others (`LipTeam`), if it resembles what an ear heard for
   the person.

## The count that decides

The rule, the limits and the programs were fixed before anybody was read. 45 people from free films, 170 sentences, read once, opened once. Computed
rooms with a MacBook's measured microphones, Voice Lock taught with 14 seconds of ordinary speech, the app's own code with the real models, read from
files on Linux. Wrong words of 100, and how many fewer in 95 of 100 draws over the people:

| | three microphones: 0.74 | listens once more | fewer | one microphone: 0.74 | with the lips | fewer |
|---|---:|---:|---|---:|---:|---|
| colleagues 0 to 6 dB louder than the person | 6.6 | 6.5 | -0.3 to 0.6 | 21.3 | **13.2** | 5.3 to 11.1 |
| the person 0 to 6 dB louder | 3.8 | 3.5 | -0.2 to 0.9 | 6.9 | 3.9 | 0.9 to 5.3 |
| the person 6 to 14 dB louder | 2.5 | 2.4 | -0.1 to 0.2 | 3.7 | 1.9 | 0.8 to 2.9 |
| nobody else in the room | 2.6 | 2.8 | -0.6 to 0.0 | 2.7 | 1.4 | 0.7 to 1.9 |
| only colleagues talk, takes with a word written, of 180 | 0 | 0 | | 52 | 52 | |

- **Listening once more missed.** It does no harm and brings nothing sure, so 0.74's last step stays. On 13 practice people it had looked like 10.8
  to 5.2. A few of them carried that number.
- **The lips passed**, by all three ways to count. With a face that Ramble knows already it is 21.3 to 11.4. Without "like", "I mean" and "you know",
  which Ramble leaves out on purpose, the gain in the second and the last room isn't sure any more. The app asks the lips only about whispers today.
- One sentence between twice four seconds of only colleagues was asked only as "no harm": 10.7 to 8.2 (1.1 to 4.5 fewer). A hint for a rule of its own,
  with other people.

## What went wrong on the way

- **13 people are too few to choose by.** The gain sat in a handful of them, and the average hid it. Count the people who got better, too.
- **Listening for the person at once, everywhere** made the text worse where the person is the louder one (2.0 to 2.5): the reading that follows a
  voice drops small words that everybody can hear.
- **The aiming network's sign "somebody else is here"** looked like the natural switch. On a real MacBook it says so in 48 of 51 takes, whatever the
  room, so nothing here rests on it.

## What to distrust

- The rooms are computed, and people raise their voice in a real noisy room. No real room was tried.
- The right words are those on which Whisper large v3 turbo and Qwen3-ASR agree. Mumbled sentences are missing, which flatters every way alike.
- Every helper answered in time in these files. A Mac may be slower.
