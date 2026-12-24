# The camera as a second check: the rule, written before the first result

24 December 2026, 09:36 Moscow. Free, cloud processor, no training, nothing released.

## Two questions
1. **Lips check the words.** A person dictates in a cafe and looks at the screen. Ramble hears them and also reads their lips. Fewer wrong words?
2. **Mouth moving or not.** Only the owner's mouth is watched, no words are read from it. Does it keep out what strangers say, when the owner is silent?

## Recordings
- **Words:** people at their own webcam (CMU-MOSI, 93 English film reviews from YouTube, typed by people, for tests only). Laid over them: a real cafeteria and a real restaurant (DEMAND, CC BY 4.0), the voice as loud as the room (0 dB) and 5 dB louder, and one other person of the same half talking at the same loudness. And quiet, as it is.
- **Mouth:** real meetings with a camera on each face and one microphone in the middle of the table (AMI, CC BY 4.0). Nothing is added up.
- Half of the people are for choosing, the other half decide, read once. Halves are set by a checksum of the person's name.

## What is compared
Voice 5.1 Q8 in our engine, Voice Lock on, voice sample 12 s or longer. The lip reader is FLARE Large, the one in Speechless (MIT). The face tracker is Google's, the one that matches a mouth to a sound is Light-ASD (MIT, 1 million numbers).
**Control:** the same program with the lips of somebody else. A lip reader also knows English, so a gain that stays with the wrong lips isn't from the camera.

## Lips are worth building when all hold, on the deciding half
1. Cafe, both levels together: at least **25% fewer** wrong words than Ramble alone, the 95% interval (whole people drawn) below zero. The same limit the iPhone on the table had.
2. Better than with somebody else's lips, interval below zero.
3. Quiet: at most 0.3 wrong words of 100 worse.
**Dropped** when the gain in the cafe is under 10%, or the wrong lips do as well. Between: unclear, and the next test is named.

## The mouth is worth building when all hold, on the deciding half
1. Takes in which only others talk: at least **75% fewer** words written than Voice Lock writes today.
2. The owner's own takes: at most 0.3 wrong words of 100 worse, bad end of the interval at most 1.0.
3. Where the camera doesn't see the face, Ramble does what it does today. These takes stay in the count.
**Dropped** when fewer than 25% of the strangers' words go away.
Shown beside it: the hold-a-stranger rule of last night (PR 322), and both together.

Limits are not moved afterwards.

## Added 24 December, 10:17 Moscow, after a first look at part of the choosing half, before the deciding half was heard
The typed texts of the webcam clips are sloppy: in quiet Ramble has 12.6 "wrong" words of 100 there, mostly the typist's (missing "and" and "so", "thinking on" for "keen on"). That hides differences.
So both halves get cleaned texts: where Voice 5.1 and a second, unrelated listener (Whisper large v3 turbo), both on the quiet sound, agree with each other against the typist, their word counts. The lips have no vote in it.
**The verdict is read on the cleaned texts.** The same numbers against the typist's own texts are shown beside it. The limits stay.

## The one form for the lips, fixed 24 December, 10:44 Moscow, before the deciding half was heard
Ramble's eight best guesses and the lip reader's ten best are laid over each other; every way through these words is tried. A word counts by how it sounds (Voice 5.1) plus **0.7** times how it looks (FLARE), and each word gets **2.1** so that words aren't left out. Chosen among six pairs on 47 to 61 takes of the choosing half. There: voice as loud as the room 32.8 to 27.4 wrong of 100, 5 dB louder 20.2 to 18.9, quiet 17.7 to 17.7, a stranger over the voice 30.2 to 27.0; with somebody else's lips 32.3, 19.0, 17.2 and 32.2 (this control with a bonus of 1.4).
Shown beside it, deciding nothing: a room 5 dB louder than the voice.

## The one form for the mouth, fixed 24 December, 11:02 Moscow, before the deciding half was counted
Mouth and Voice Lock are added up: matcher + 20 x (likeness of the voice - 0.30) must reach zero, first for the whole take (its best moment), then for every word (0.3 s around it). In words: Voice Lock's own line at 0.30 goes down when the mouth fits the sound and up when it doesn't. The matcher is Light-ASD; the newer LR-ASD of the same authors was no better on 58 takes. No face in at least half of the take: the text stays as today.
Chosen on 303 takes of the choosing half (105 only others, 64 alone, 83 talked over, 51 turns): strangers' words a minute 95.0 to 21.6 (takes with a face seen: 92.8 to 7.5), the owner's wrong words of 100 27.9 to 21.1, the owner alone 7.0 to 7.0. The same rule with the voice alone (line 0.30): 10.7, 22.4 and 9.8, so the camera's part is that the owner's own words stay.
**Stricter than above:** the limit of condition 2 (0.3 worse at most, bad end 1.0) must hold for all of the owner's takes together **and** for the takes in which nobody else talks. Deciding half: 382 takes of 36 other people (the first three takes of each kind), to keep the time short.
Shown beside: the voice alone, the mouth alone, PR 322.

## Second form for the mouth, fixed 24 December, 11:43 Moscow, after the deciding half was read, for people nobody has looked at
The first form is read: strangers' words 71% fewer where 75% were asked, so its verdict is **not sure**. The rest came from takes without a face. The second form differs in one thing: where the camera sees no face, the whole take is dropped when its best likeness to the owner's voice is under **0.25**; else the text stays as today. Chosen on the choosing half only (strangers' words a minute 95.0 to 11.8, owner alone 7.0 to 7.0, owner all 27.9 to 21.0); it was not counted on the deciding half first.
Read once, on new AMI meetings with other people. **The same limits as above**: 75% fewer strangers' words, the owner at most 0.3 of 100 worse (bad end 1.0), for all of the owner's takes together and for those in which nobody else talks. Beside it: the voice alone, line 0.30 for the take and for each word.

## Whispering, fixed 24 December, 12:55 Moscow, before the longer recording exists
The first four whispered English sentences of one person on a MacBook: Ramble alone 27 of 59 words wrong, lips alone 4, both together 2. Too few to decide. A longer recording decides: about 20 whispered English sentences in quiet, new texts, the form for the lips as fixed above (0.7 and 2.1, nothing changed).
**Whispering with lips works** when Ramble with the lips has at least **half as many** wrong words as Ramble alone, the 95% interval (sentences drawn) below zero, and at least 10 of 100 fewer. One person only, so it says "works for this person"; other people come after it.
Beside it, deciding nothing: lips alone, and somebody else's lips.
**When the ear hears nothing:** if Ramble writes less than a third as many words as the lips' best sentence, the lips' own sentence is taken. Chosen after seeing the four silent sentences (joined 57 of 59 wrong, lips alone 40), so it counts only on new silent sentences, and only when nothing is written while the mouth is closed, smiling or chewing.

**Changed on 24 December, 18:35 Moscow, still before the recording exists:** instead of 20 different sentences, 10 sentences whispered twice, once with today's sound and once with the three plain microphones, order changing, if the test app can do it easily. The limits stay. The interval draws sentences, so both takes of a sentence go together. Beside it, deciding nothing about lips: today's sound against the plain microphones.

**How the whispers are counted, written 24 December, 20:05 Moscow, before the recording exists:** the sentences are ids 31 to 40, each with two takes, "today" and "three", and round 1 or 2. Of "three" the first of its three channels is taken and brought to the same loudness as "today" (it is recorded about 27 dB quieter). The verdict on the lips is read on today's sound, because that is what the app hears; the same numbers on the plain microphone stand beside it.
**Plain microphones against today's sound** (Ramble alone, no lips; ten sentences drawn 10,000 times, both takes together): "plain is better" when it has at least 25% fewer wrong words, the 95% interval is below zero, and it also has fewer both in the sentences where today's sound came first and in those where it came second, because people read the second time quieter and worse. Better, but one of these missing: "a hint". Otherwise "no difference shown". With ten sentences of one person even "better" only means: worth a test with other people. Nothing in the app changes because of it alone.
