# Does learning a voice help other people?

`daily-teach` made Ramble better for one person: a teacher model writes the text of that person's dictations, and 65,536 numbers inside the
model learn from it. Before this can become something for everyone, on their own computer, two questions need numbers:

- **A.** Does it help other people, and does it harm nobody?
- **B.** How few minutes are enough, and how small a part of the model? A small part at the end would let any Mac do it in minutes.

Everything here is measured on public speakers. Nobody's private dictations are used, and this folder holds counts only: people have codes, and
there are no words from texts and no numbers of recordings.

## The rules, written on 23 December 2026 before anything was read

**People.** Five who speak English and up to five who speak Russian, all in free talk.

| | English, E1 to E5 | Russian, R1 to R5 |
|---|---|---|
| From | [ICSI Meeting Corpus](https://groups.inf.ed.ac.uk/ami/icsi/), CC BY 4.0: people in meetings, each with a headset | [YODAS2](https://huggingface.co/datasets/espnet/yodas2), CC BY 3.0: talks people put on the net with their own captions |
| Who | the five who speak most; two of them learned English later in life | people alone in two or more talks of 15 minutes and more, 66 minutes together, with captions that have marks; the five with the most minutes. A sixth waits in case one of them falls out |
| The text that judges | written by people for the corpus | the captions, with the check below |
| Heard in training? | Never by our models. The base model's makers do not list it | No talk of these people is in our lists. The base model's public list has up to half a minute of a held-back talk |

**Lessons and test.** Whole recordings are held back, 20 minutes a person: of the meetings the newest ones, of the talks, which have no dates, those
the base model's list has least of. The lessons come from the other recordings, 46 minutes at most, in pieces of at most 20 seconds. The teachers of `daily-teach` write the lessons, GigaAM-v4 for Russian and Cohere for English. No
text by people is used for teaching. In the meetings only stretches count in which nobody else speaks.

**Captions.** Their times are too rough to cut by, so a held-back talk is read in pieces that end at the quietest moment between 8 and 20 seconds, and
judged as one text against all its captions. A person goes, and the sixth comes in, when 5.1 is wrong in more than 30 of 100 words, because then the captions are not what was
said. This is decided with 5.1 as it is, before a taught version is looked at.

**Counting.** Wrong, missing and extra words against the text people wrote, as in `daily-teach`. Um and uh, marks, capitals and broken-off words do not
count, and a number counts as one thing whether it is written in digits or words. See `score.py`.

**A.** Today's recipe on the newest 40 minutes: all 32 blocks, HOLD 3, QUIET 1, rate 0.001, three passes, three seeds and their average. It is useful for
people if

1. there are at least 8% fewer wrong words over all people together,
2. at least 7 of 10 people, or the same share, have fewer,
3. nobody has more than 2% more.

The interval is drawn over people, 10,000 times. It is reported and is not part of the rule.

**B.** The same people and the same test, with one seed each because three would take three times as long:

- 10, 20 and 40 minutes with all 32 blocks,
- on 40 minutes only the last 8 blocks, only the last 4, and only a scale and a shift of what the encoder gives. For the last one the encoder hears
  every lesson once and never again, so 30 passes are tried beside the usual 3.

Each is reported with its change against 5.1, the seconds of training and the memory at its peak on an L40S. One seed of A stands beside them for
a fair comparison.

**Also watched, and not part of the rule:** Voice Lock with the versions of A on 2,000 public clips: words of strangers let through, and clips of the
owner left empty, against 5.1 read by the same code.

## Files

- `cut.py`: recordings to pieces, and the teachers' texts to lessons
- `measure.py`: teaches and reads, on the rented machine, with the code of `../daily-teach/server/learn.py`
- `score.py`: counts wrong words, on the Mac
