# The lips as one more listener for a whisper

Somebody whispers in English beside people who talk. Voice 5.1 with Voice Lock knows whose voice it is and drops words. The English model writes
better and follows whoever is loudest. The camera sees who speaks and can't tell many sounds apart. So three whole sentences go on the table, one
from each, the lips and the English model say how likely they find every one of them, and a rule picks one. The text is always one of the three.
Since the evening of 28 December there is a fourth: what the English model hears while it follows the person's voice.

In the app: `LipTeam.swift` (the rule, its numbers in one place), `LipListeners.swift` (who is asked, and when), `KnownMouth.swift` (whose
mouth it is), behind the switch "Also read my lips", off until somebody turns it on. In the engine: `ore_scribe_judge`, the English model's chance
of each word of somebody else's sentence. `rule.py` is the rule in Python.

## What it brings

Wrong words of 100, whispered sentences from films in computed rooms, a MacBook's measured microphones, two colleagues who talk aloud, 28 December
2026. All but the first row behind the small network that aims the microphones. The three numbers of the rule were chosen on 29 people. Then 13
others were read, once.

| | 29 people, beside colleagues | alone | 13 new people, beside colleagues | alone |
|---|---:|---:|---:|---:|
| today's Ramble with Voice Lock | 52.5 | 14.8 | 33.9 | 8.6 |
| the English model unless it says far less (0.73) | 17.4 | 1.6 | 8.8 | 3.4 |
| best way found without a camera, a search of seconds | 14.4 | 2.1 | 7.3 | 4.5 |
| **with the lips, this rule** | **9.4** | **2.0** | **4.6** | **1.3** |
| with the lips, a search of seconds | 8.0 | 1.6 | 4.3 | 1.5 |

The app's own Swift code, run on Linux with the real models on 60 practice whispers (an older network): 12.0 wrong words of 100, the English model by
itself 27.2. The lips' opinions are those of the Python program to 0.03, and the rule decides like `rule.py` in all 60.

## The fourth sentence

The English model has a Voice Lock of its own. Told whose voice to follow it writes another sentence than by itself. Wrong words of 100 on the 303
practice takes of the 29 people, with colleagues as loud as the whisper, softer ones, and nobody else:

| | loud | softer | alone |
|---|---:|---:|---:|
| the English model unless it says far less (0.73) | 28.8 | 6.1 | 1.6 |
| the one that follows the voice, no camera | 18.9 | 5.4 | 1.6 |
| three sentences, a mouth that is known | 12.7 | 5.0 | 1.7 |
| **four sentences, a mouth that is known** | **8.7** | **5.2** | **1.5** |
| three sentences, a mouth never seen before | 27.5 | 5.4 | 1.5 |
| four sentences, a mouth never seen before | 16.7 | 5.2 | 1.7 |

Its numbers were chosen on these takes, so they flatter it. With the setting chosen on one half and counted on the other it is 10.3 beside loud
colleagues. The 13 new people were read with three sentences only.

## Without a camera

The reading that follows the person's voice helps by itself, too, and since 29 December every whisper beside others is read that way behind the
switch "Whisper beside people", with or without a camera (`SecondEarSource.followingEnglish`, `LipTeam.heardBesideOthers`): where the two English
readings differ in at most a quarter of the words, the free one is written, else the one that follows the voice, else what Voice Lock heard. The rule
was frozen before 83 new people (267 whispers, computed rooms) were read, once. Wrong words of 100:

| | colleagues as loud | softer | both | alone |
|---|---:|---:|---:|---:|
| today's Ramble with Voice Lock | 61.9 | 22.1 | 42.0 | 8.8 |
| 0.73, the English model unless it says far less | 15.8 | 4.8 | 10.3 | 2.0 |
| **the new rule, no camera** | **10.3** | **3.9** | **7.1** | **2.0** |
| four sentences, a mouth that is known | 7.7 | 3.1 | 5.4 | 2.0 |

Against 0.73 that is 31% fewer (14 to 46), so proven. The camera's part on top, 25% fewer (5 to 40) beside loud colleagues, missed its own line of 20
on the second way of counting (18%, 1 to 33), so it is undecided. Most of the new rule's gain sits in whispers in which Voice Lock heard nothing, 24
of 267.

Just those wait for a click, unless the judge of "Tell my whisper from others" hears words in its own sound or a known mouth said the same. The third
reading is asked only where the small network hears a whisper beside others, but it follows a colleague, too, while the person is silent. With the
click no more of a colleague's sentences go in at once than with 0.73's rule. How much the voice is like the person's is no way out: a line chosen on
one half of the people failed on the other. Of 202 whispers beside others (the 13 people above, read by the finished code), 19 had a blank Lock. In 9
of them more than half of the words were wrong, in one 26 of somebody else's beside 7 of the person's, who did speak. Over all 202 there are 17.4
wrong words of 100 with 0.73's rule, 14.2 in what goes in at once now and 11.7 with what waits. Where the judge knows the whisper, the sound it calls
the person's is read once more, as before. Only words heard in that sound, in time, spare the click: the judge can be wrong, too, and then the
sentence is the colleague's.

So the lesson decides. After a spoken one nearly all of the gain beside loud colleagues sits in sentences that wait. After a whispered one Voice Lock
was never blank in the whispers counted, and the gain goes in at once.
Whoever puts in a whisper that waited is therefore offered the whisper lesson, at most once a day (`offerToLearnTheWhisper`).

What it costs is one more reading, about as long as the English model's first: a whisper of 2.4 s is there 0.8 s after the key instead of 0.55, one of
8 s after 1.8 s instead of 1.2, on four processor cores without a graphics chip. It has until 2.5 s after the key. Where the first reading was so slow
that this can't be enough, or where both ears wrote the same words, it isn't asked (`LipsInTimeTests` measures it). With the lips, on an Apple silicon
MacBook: 0.7 s for 2.4 s of whisper, 1.05 s for 5 s, 1.3 s for 8 s, the middle of six takes.

## Whose mouth it is

With somebody else in front of the camera the rule writes what that person says: 72 to 84 wrong words of 100. So a mouth has to prove itself, with
words that are there anyway: its sentence and one that Voice Lock let through, or that follows the person's voice, share half of their letters. Then
it is believed for ten minutes, also where nobody heard a word. If the ears hear the person well and the lips say something else, it is believed no
longer. One long clear whisper on which all agree makes the mouth known for good: a yes that stays after a restart, until two sure takes in a row
contradict it. Ramble can't tell faces apart, so it is the yes that is kept and nothing about the mouth.

- Of 153 takes with somebody else's mouth none got through. The most alike pair shared 29% of its letters.
- The person's own mouth pays a little for it, mostly in the first take: 10 to 11 wrong words instead of 8.7 on the 29 people.
- No click is asked for only where the lips said the very sentence that is written and the person's voice says it, too. And
  only from a mouth that has shown to be the person's: a whisper went in for its voice alone, and the lips said just those words. Before that the
  lips help with the words, and the click stays. Voice Lock lets a neighbour's words through now and then, and it may be the neighbour in the
  picture. One such whisper is enough for ten minutes: 73 of the 101 practice whispers alone in the room could be it, at least one for 27 of 29
  people. One on which both ears agree is enough for good (68 of 101).
- In 21 of the 303 takes Voice Lock heard nothing. In 14 of them the lips vouch, and 15 of 100 words are wrong. The other 7 wait for a click, with 74 of 100 wrong.
- The English model may not vouch. It also writes what a colleague says, and that colleague may be the one in the picture.

## After a dictation in another language

Up to 0.75 a whisper of which Voice 5.1 heard nothing, or three words at most, was read by the
English model only if the last dictation had been English. So after a Russian one, or right
after the start, neither that model nor the lips were asked about the soft whispers that need
them most. Now they are, and the English model's own certainty of the middle word decides
whether it was English: at least .8, and four words or more.

| Whispers told to be English | With four words or more | Pass |
| --- | --- | --- |
| Russian | 153 | 3 |
| Hebrew | 33 | 0 |
| English | 119 | 114 |

These are whispers made by a computer out of sentences of FLEURS (CC BY 4.0), whole ones and
their first 1.6 and 2.6 seconds; the three Russian ones that pass are such beginnings. Real
English whispers from the practice films pass in 97 of 100 cases alone in the room and in 83
beside loud colleagues. Italian, German, French and Greek whispers pass, too, but the model
writes them in their own language, and the check of the language stops them. Real Russian
whispers weren't counted. What passes waits for a click, unless the lips said it or the
person's whisper is known.

## Slow cameras and a second face

In 0.74 and 0.75 the lips could stay silent in every whisper, and the journal couldn't say why.
Two rules did it. One doubtful picture threw the whole film away: a second face anywhere, a face
that moved by half its width from one picture to the next, or one that grew by a third. In 22
films of people at a webcam that hit 49 of 508 pieces of 3 s with a face in nearly all pictures. And
a camera with 15 pictures a second, as a dark room makes it, came to the reader with a black
picture in two of five places. Lips alone, no sound, 65 pieces of 3 s, 21 films, 610 words as the
English model heard them:

| Pictures | Wrong words of 100 | Pieces that still resemble what was said |
| --- | ---: | ---: |
| 25 a second | 30.0 | 63 of 65 |
| 20, black ones between | 43.0 | 47 |
| 20, the nearest one instead | 38.4 | 52 |
| 15, black ones between | 55.9 | 33 |
| **15, the nearest one instead** | **37.7** | **57** |
| 10, the nearest one instead | 58.9 | 35 |
| 25, but the first half second missing | 40.8 | 53 |

Only pieces in which the lips agree with the sound when all pictures are there were counted, so the
first row is flattered. The rows below it are what matters.

Now `LipFilm` leaves out the pictures that don't show the person and keeps the rest. The person is
whoever is seen in at least 80 of 100 pictures with a face and is one and a half times as large as
anybody else. If more than 5 of 100 show somebody about as large, nothing is read. Of the 508
pieces it reads 496 instead of 459. A second person was then put into the 472 pieces with one face,
taken from another film, and the person was lost in up to 95 of 100 pictures:

| The second person | Films | The person read | The other one read |
| --- | ---: | ---: | ---: |
| behind, a third to two thirds as large | 6,136 | 1,320 | 3 |
| beside them, about as large | 6,136 | 9 | 11 |

All 14 wrong ones are films in which the person was found in 1 picture of 10 or 20 and the other
one in nearly all of them. The old rule read none of the 12,272. The places of the faces are real,
from MediaPipe's finder and not from Apple's, and the pairs are computed.

## Without a sound

Part of "Read my lips" since 0.78.1, an experiment before: somebody moves their lips and no ear hears a word, because they
make no sound, whisper too quietly, or a door before the lips closed ("nobody spoke", "another language", "not the person's
voice"). Every take that would end without a word asks the lips now (`OnlyLips`). What is written goes in at
once, without a question, and "Undo" takes it back. The face has to be there for 80 of 100 pictures.

An ear knows words better than lips do, so its words go first: where the lips say the same, where a whisper is certain, and also
where they are only a guess, if nobody else was in the sound. The lips' own sentence is written where the reader is sure of it: the
mean logarithm of the chances of its pieces is at least -.32, and it has three different words. Below that it is written only where
English is expected and the mouth talked: at least -.65, three different words, and less than a third of its pairs of words said
before. A mouth that listens, laughs or chews is read as "okay okay okay". Many words are wrong down there, and that is on purpose:
who held the key and spoke would rather correct a sentence than get none.

Practice only, 21 films of people at a webcam, sound off, pieces of 3 s that begin and end in the
middle of a sentence, held against what the English model heard:

| | Pieces | Surer than -.17 | -.25 | -.32 | -.5 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Somebody talks | 103 | 13 | 31 | 49 | 76 |
| wrong words of 100 in those shown | | 13.5 | 22.2 | 28.5 | 37.9 |
| Nobody talks | 14 | 0 | 0 | 0 | 0 |
| One picture that stands still | 35 | 0 | 0 | 0 | 0 |

So the reader knows a mouth that says nothing. On 107 whispered film sentences the surer half had
17.6 wrong words of 100 and the surest quarter 8.5. Not tried: chewing, laughing, a sentence in
another language, and whether people move their lips less when they make no sound. The line for a
release was set before anybody recorded such sentences: at least 8 of 16 are shown, with at most
20 wrong words of 100, and nothing is shown for a mouth that says nothing.

**Whispers that no ear hears.** 101 of the practice whispers (29 people) with the hum of a room over them, read by Voice 5.1 with
Voice Lock:

| Whisper under the room | Voice 5.1 writes nothing in | the surer half of the lips' words, wrong of 100 |
| --- | ---: | ---: |
| 9 dB | 12 of 31 | 16.7 |
| 12 dB | 87 of 101 | 18.6 |
| 15 dB | 97 of 101 | 18.5 |

All 196 empty takes together: the lips alone get 42 of 100 words wrong; what is surer than -.32 holds 52 of 100 words (35 to 67) with
18.4 wrong (14.2 to 23.6). These whispers had chosen the line, so it's no new proof of it. The English model writes nothing there by
itself, and 94 to 99 wrong when it is told to speak.

Tried and dropped: the English model as the judge, by how much likelier it finds the lips' sentence in the sound than sentences of
other people. After 11 people it seemed to take half of the wrong words away. With all 29, chosen on one half of them and counted on
the other, the shown sentences got worse, 25.0 wrong of 100 against 17.6 without it.

## Whispers up to 30 seconds

Until 0.77 the lips had a say in a whisper of up to 12 seconds, because the reader sees a film as one piece. Now a longer film is cut where the
person was quiet, into stretches of 11 seconds at most (`LipStretches`), and each stretch chooses its own sentence among the same four listeners.
Cut there the lips alone read as well as they read short films, 39.4 wrong words of 100 against 41.1.

With several stretches two mistakes showed that a single sentence hides, and the rule has an answer to each (`LipTeam`, `rule.py`):

- The free English sentence is off the table where neither the Lock's sentence nor the one that follows the voice resembles it (more than half of the
  letters differ). There it was mostly the colleague's.
- Lips that go round in circles, half of their words or more said again, are off.

What the ears would have taken stays unless another sentence is clearly better (0.25). A film that misses 0.3 s or more of the sound can't take words
away: a chosen sentence that is only a part of what was heard doesn't win.

| Wrong words of 100, a known mouth | loud colleagues | softer | alone |
|---|---:|---:|---:|
| 23 people, whispers of 13 to 28 s, the ears | 22.6 | 10.3 | |
| the same, with the lips | 12.4 | 9.6 | |
| 29 people, 303 whispers of up to 12 s, the ears | 18.8 | 5.4 | 2.3 |
| the same, the older rule with the lips | 10.2 | 5.9 | 1.4 |
| the same, the rule of now | 10.3 | 4.7 | 1.4 |

The numbers of the rule were chosen on these very people, so new people have to show whether it holds.

## One microphone

A MacBook aims three microphones. AirPods, a USB microphone or a MacBook with its lid closed bring one, and Ramble neither knew there that somebody
whispered nor asked a second reader or the lips. The small network that aims can also be given the one sound three times. Then it can't aim, but it
still hears a whisper: at 0.1 of its sign instead of 0.5 for 83 of 101 whispers alone in the room, 86 beside softer colleagues and 60 beside loud
ones, and for none of 107 ordinary voices. What it says about "nobody" isn't believed there: it said so in 5 or 6 of 101 takes of somebody who
whispered. Only a take with the lips' camera is asked (`signsOfOneMicrophone`), so nobody else waits for it.

Wrong words of 100 with one microphone, the same practice people, computed rooms, "Only me" on and a known mouth. Every whisper counts, noticed or not:

| | loud colleagues | softer | alone |
|---|---:|---:|---:|
| whispers | 100 | 98 | 99 |
| Voice 5.1 alone, as up to 0.77 | 71.3 | 33.7 | 15.3 |
| noticed ones get two readings and the lips | 47.5 | 22.2 | 9.3 |
| and the others the lips, as below | 37.0 | | |

Among the noticed ones alone it is 61.5 to 24.8, 27.6 to 14.3 and 10.9 to 3.0.

### Whispers that nobody noticed

41 of the 100 whispers beside loud colleagues weren't noticed. Voice Lock left nothing there, or what a colleague said: 88 wrong of 100, while the lips
alone have 43. So the lips get a say without a noticed whisper too (`SeenSpeaking`), if all of this is true:

- others are in the room, and nobody would call the voice surely the person's (likeness under 0.3);
- the mouth is known to be the person's, and what it said has less than half of its letters in common with what was heard;
- the lips are sure (-0.40 or better, three words), or the second reading or the one that follows the voice says the same as they do;
- the sentence that wins agrees with the lips. Else everything stays as it was.

36 of those 41 were read: 88.4 wrong of 100 before, 52.3 with it. 17 changed, none for the worse. With -0.32 instead of -0.40 it is 60.8. The same
door helps somebody who speaks aloud beside others with one microphone: 10 people, 112 takes a room, 34.6 to 19.6 beside louder colleagues, 13.1 to 8.1
beside loud ones. Whoever listens to colleagues has a still mouth, and nothing was written in 40 of 40 such takes; the surest of those lips said -0.79.
A sentence in a take of which Voice Lock heard no word still waits for one click.

A person who has words already waits at most 1.5 s for their lips. And a Mac that was too slow for the last film isn't asked for a longer one
(`LipPace`), so a long whisper on an older Mac waits no longer than before.

All limits here were chosen on these very people.

## What it doesn't show

- The rooms are computed and the whispers acted for films. A real room and a real camera are still to come.
- The right words are those on which two models agreed, one of them our English model. That flatters every row in which it writes.
- The lip reader is FLARE, which learned from films that are for research only. It isn't part of Ramble and isn't offered.
- The films are for measuring inside only. They aren't here, and neither are their words.

## What was tried and left out

The same idea without a camera: Voice 5.1 with the Lock, the same without it, and the English model, each judging three sentences. 27.9 wrong words
with the older rule that mixes single words, 24.3 with whole sentences (13% fewer, 4 to 22, 202 takes, an older English model). Then the English
model got better at whispers, and simply taking its sentence was enough. A second judge and a third reading for the little that is left aren't
worth their wait and their code.
