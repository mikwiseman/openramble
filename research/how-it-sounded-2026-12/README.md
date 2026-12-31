# Tags for how it sounded: [laugh], [cough], [shouting]

31 December 2026. Could Ramble write `[laugh]` where somebody laughs while they dictate? A tag would name a sound, not a feeling.

**Not yet. No tag passes, and nothing of this is in any app.** `[laugh]` came closest on the first test and failed the second one plainly.

## The marks

Written down before each count, for each kind of speech alone:

1. at least 60 of 100 clear sounds get a tag;
2. at least 90 of 100 written tags are right, in natural speech;
3. at most 1 false tag an hour, in read English, read Russian and natural speech.

The people of a test taught nothing and chose nothing. A frozen version reads a test once.

## [laugh]

One row of 2,048 whole numbers over the frames of Voice 5.1's encoder after blocks 8 and 11 (of 0 to 31), taught on 127 people of the AMI meetings, FSD50K clips and read speech.
Its mean over three frames has to stay above a threshold for a third of a second. That costs 2,048 multiplications every 80 ms.

"Audible" means marked by a person, and a second network that teaches nothing here (AST, taught on AudioSet) hears a laugh there, too. Many marked laughs of meetings are only a breath.

| | needed | English meetings, 63 other people, 4.64 h | German pairs at a table, 17 dialogues, 2.39 h |
|---|---|---|---|
| audible laughs found | 60 | 179 of 278 = 64 | **8 of 111 = 7** |
| written tags right | 90 | **173 of 197 = 88** | **6 of 8 = 75** |
| false tags an hour | 1 | **5.2** | 0.8 |

Read English (3.26 h) and read Russian (3.41 h) got no false tag.

- **English.** 19 of the 24 false tags stand in takes where the person does laugh, at another moment than the label: people go on laughing while they talk, and the labels only mark laughs between words.
  If the second network may excuse a tag, 1.5 an hour are left, still a miss.
- **German.** So the second test had a kinder rule, written before it was read: a tag is right if somebody laughs in that hand-marked sentence. No tag became right through it. One of 31 laughs while speaking was found.
  The fall from 64 to 7 looked like a fault, but the sound was prepared rightly: the row does rise at the laughs, only not up to the threshold it learned in the meetings.
- **No other threshold helps.** Looked at afterwards: on the German pairs 60 of 100 found cost 6.7 false tags an hour, and on lesson people of the meetings 0.9 an hour leave 12 of 100 clear laughs.
  What the row learned belongs to the microphones and rooms of its lessons.

## The other sounds and feelings

| tag | what came out |
|---|---|
| [cough] | 57 of 100 found, 1.3 false an hour in natural English |
| [sigh] | 31 of 100 found, 4.7 false an hour in read Russian |
| [gasp], [sings] | 4.6 and 1.8 false an hour in read English |
| [shouting] | 61 of 100 found and nothing false in 11 hours, but only on acted shouts, so it isn't shown |
| [whispering] | 65 and 80 of 100 whole takes found with the measure Ramble already has, 0.3 false an hour, but only on acted whispers, so it isn't shown |
| [angry] | on real calls 43 of 100 found, 18 of 100 tags right. Two open models for feelings did no better |

In 91 hours of podcasts with listeners' votes (Dusha), one listener who hears anger has the majority of the others on their side 19 to 27 times in 100. A tag can't be surer than that.

## Worth knowing next time

- **The last block forgets what is no word.** At the same rate of false tags on the lessons, block 11 finds 75 of 100 coughs, block 8 finds 71 and block 14 finds 51. On the test the last block finds 21 of 100 coughs.
- **AMI's times for sounds are wrong.** 57 of 100 laugh and cough labels have no length and stand at the end of a word stretched over the sound. Let a label cover the gap between its neighbouring words, or lessons and counts are worthless.
- **Count false tags on the lessons exactly as the test will.** Ours were counted only in takes without any laugh and promised 0.5 an hour. Counted like the test, the same lessons give 3.7. That was there to be seen before the test.
- **One set of rooms is no test for a tag.** 63 new people in the same meeting rooms looked like success. Other microphones showed the truth.
- Both tests are used up for laughs.

**What would change the decision?** Natural recordings from many devices with every laugh marked, laughing while speaking included. We found none that is free to use for this.
For `[whispering]` on a whole take only a natural test is missing: five or more people, 20 or more whispered dictations.

## Recordings

[AMI Meeting Corpus](https://groups.inf.ed.ac.uk/ami/corpus/), individual headsets (CC BY 4.0). [FSD50K](https://zenodo.org/records/4060432), only clips under CC0 and CC BY.
[BeMaTaC 2.1](https://www.linguistik.hu-berlin.de/de/institut/professuren/korpuslinguistik/forschung/bematac/bematac), Humboldt-Universität zu Berlin (CC BY 3.0). [LibriSpeech](https://www.openslr.org/12) (CC BY 4.0), [Russian LibriSpeech](https://www.openslr.org/96) and Common Voice (CC0) for read speech.
[AVID](https://zenodo.org/records/10524873) (CC BY 4.0) for shouts. The second network is [AST](https://github.com/YuanGongND/ast).
