# Does learning a voice help other people?

`daily-teach` made Ramble better for one person: a teacher model writes the text of that person's dictations, and 65,536 numbers inside the
model learn from it. Before this can become something for everyone, on their own computer, two questions need numbers:

- **A.** Does it help other people, and does it harm nobody?
- **B.** How few minutes are enough, and how small a part of the model? A small part at the end would let any Mac do it in minutes.

Everything here is measured on public speakers. Nobody's private dictations are used, and this folder holds counts only: people have codes, and
there are no words from texts and no numbers of recordings.

## The rules, written on 23 December 2026 before anything was read

**People.** Five who speak English and up to five who speak Russian, all in free talk. (Four Russians in the end, so nine people.)

| | English, E1 to E5 | Russian, R1 to R4 |
|---|---|---|
| From | [ICSI Meeting Corpus](https://groups.inf.ed.ac.uk/ami/icsi/), CC BY 4.0: people in meetings, each with a headset | [YODAS2](https://huggingface.co/datasets/espnet/yodas2), CC BY 3.0: talks people put on the net with their own captions |
| Who | the five who speak most; two of them learned English later in life | people alone in two or more talks of 15 minutes and more, 66 minutes together, with captions that have marks; those with the most minutes first, and the next in line when one falls out |
| The text that judges | written by people for the corpus | the captions, with the check below |
| Heard in training? | Never by our models. The base model's makers do not list it | No talk of these people is in our lists. The base model's public list has up to half a minute of a held-back talk |

**Lessons and test.** Whole recordings are held back, 20 minutes a person: of the meetings the newest ones, of the talks, which have no dates, those
the base model's list has least of. The lessons come from the other recordings, 46 minutes at most, in pieces of at most 20 seconds. The teachers of `daily-teach` write the lessons, GigaAM-v4 for Russian and Cohere for English. No
text by people is used for teaching. In the meetings only stretches count in which nobody else speaks.

**Captions.** Their times are too rough to cut by, so a held-back talk is read in pieces that end at the quietest moment between 8 and 20 seconds, and
judged as one text against all its captions. A person goes, and the next comes in, when 5.1 is wrong in more than 30 of 100 words, because then the captions are not what was
said. This is decided with 5.1 as it is, before a taught version is looked at.

**Counting.** Wrong, missing and extra words against the text people wrote, as in `daily-teach`. Um and uh, marks, capitals and broken-off words do not
count, and a number counts as one thing whether it is written in digits or words. See `score.py`.

**A change after the first reading.** The corpus writes PCA as `P_C_A`, and the first count made three words of it. So "PCA" cost three mistakes, and "p. c. a.", as
5.1 likes to write it, none. That was seen when the first three people had been read (+3.8% wrong words for A, which made no sense beside their texts). Since then letters said
one by one are one word for every version, in any case and with any dots, as the rule on capitals and marks asks. The zero that people read out as "oh" inside a number belongs to
the number since then too. No other rule was changed after a reading. Because of this change the verdict on A is given with three counts: this one, the first one, and one that
leaves every abbreviation out of all texts. If they do not agree, A is not decided.

**A.** Today's recipe on the newest 40 minutes: all 32 blocks, HOLD 3, QUIET 1, rate 0.001, three passes, three seeds and their average. It is useful for
people if

1. there are at least 8% fewer wrong words over all people together,
2. at least 7 of 10 people, or the same share, have fewer,
3. nobody has more than 2% more.

The interval is drawn over people, 10,000 times. It is reported and is not part of the rule.

**B.** The same people and the same test, with one seed each because three would take three times as long:

- 10, 20 and 40 minutes with all 32 blocks,
- on 40 minutes only the last 8 blocks, only the last 4, and only a scale and a shift of what the encoder gives. For the last one the encoder hears
  every lesson once and never again, so 30 passes were tried beside the usual 3, on six people: it takes the longest of all.

Each is reported with its change against 5.1, the seconds of training and the memory at its peak on an L40S. One seed of A stands beside them for
a fair comparison.

**Who fell out, before any taught version of theirs was looked at.** The set gives one voice several numbers, so all voices were compared: three of the
first five Russians were one person, and only the first of the three stays. Two of those next in line had captions that do not fit (5.1 wrong in 33 and
36 of 100), one before them too (51), and three speak so seldom with a pause, or over music, that their talks gave only 16 to 21 minutes of lessons.
Four Russians stay. Among them and the five English speakers no two voices are alike, and each is the same in lessons and test. No talk of the four
is in our lists; the base model's public list has at most half a minute of a held-back one.

**The teacher's lead.** Beside every person stands how many of 100 words 5.1 gets wrong on the held-back speech and how many the teacher does. If the
gain follows the teacher's lead, that says for whom a teacher is worth anything.

**Without a teacher.** Added on the same day, after A and B had been read for three people and before anything of this part was. The same people, the
same 40 minutes, the same training, one seed; only the text of the lessons changes, and with it nothing else:

1. *own*: what 5.1 itself writes for every lesson,
2. *sure*: the same, only for lessons it is sure of. It hears each lesson twice, as it is and with cafe noise 10 dB under the voice, and is sure when the
   two texts differ in at most 1 of 20 words,
3. *cafe*: what it writes for the clean sound, while it learns from the sound with cafe noise, 5 to 15 dB under the voice.

They are compared with the lessons of B, whose text is a teacher's and not the true one. The part of the model that learns is the one that does better in B over all
nine people, all 32 blocks or the last 4. The test is read twice, as it is and with the noise of another cafe, 10 dB under the voice. A way counts as useful by the
same three conditions as A, in quiet or in noise, if the other of the two gets no worse by more than 2%. Noise of the lessons: RealMAN, a cafeteria. Noise of the test:
CHiME-3, other cafes. Both CC BY 4.0.

**With the text people wrote.** Added on the same day, after the ways without a teacher had been read (none was useful) and before anything of this part was
trained. What is left without a teacher is the person's own corrections. This part shows the most they could give, and whether Ramble can pass its teacher
at all. The same nine people, test and training, one seed, all 32 blocks:

1. *human-40*: the newest 40 minutes of lessons with the text people wrote in place of the teacher's,
2. *human-10*: the newest 10 minutes,
3. *human-5*: the newest 5 minutes.

A lesson is left out when its human text cannot be used, and then for both texts: *same-40* and *same-10* teach the teacher's text on exactly the same pieces, and
the two are compared. In the meetings a piece falls out when the transcribers marked something in it as unclear. The times of the captions are too rough to cut by, so
captions are divided among the pieces by the words they share with the teacher's text; a piece falls out when an edge of it is not clear. For both, a piece
also falls out when more than half of the words differ, or when the text breaks the rules the teacher's texts must pass. How many are left, before any training:

| | E1 | E2 | E3 | E4 | E5 | R1 | R2 | R3 | R4 |
|---|---|---|---|---|---|---|---|---|---|
| Lessons before | 296 | 271 | 340 | 300 | 252 | 229 | 229 | 224 | 226 |
| Usable | 285 | 260 | 336 | 283 | 242 | 186 | 153 | 172 | 164 |
| Minutes | 42.9 | 44.0 | 45.4 | 42.9 | 44.2 | 37.2 | 31.1 | 35.4 | 33.5 |

So "40 minutes" are 31 to 37 for the Russians. Useful means the same three conditions as A, and the verdict is given with two counts, letters as one word and
without abbreviations. One more question: has the taught version fewer wrong words than the teacher itself, over all people, and for how many of the nine? The captions are what people chose to
upload, so they leave out small words that were said, in the lessons as in the test. What is learned from that is a habit of writing and not better hearing, so wrong and
missing words are also counted apart from extra ones.

**Names and rare words.** Added after the training of this part had begun and before any of its versions was read or counted. Corrections may teach words and not hearing, so
these are counted apart, for 5.1, the teacher and the versions *all* and *human*. The list is fixed from the text people wrote alone: a *name* has a capital inside a sentence and is
written small nowhere in the texts of these people; a *rare* word is outside the 5,000 most frequent forms of its language in
[FrequencyWords](https://github.com/hermitdave/FrequencyWords) (film subtitles of 2018, CC BY-SA 4.0). A Russian word in another case is another form. A word is wrong when it is missing
or replaced where it was said.

| In the held-back speech | English: different, said | Russian: different, said |
|---|---|---|
| Names | 175, 289 | 103, 232 |
| Rare words | 795, 1168 | 1699, 2295 |
| Both, and in the 40 minutes of lessons | 318, 661 | 264, 550 |
| Both, and in the newest 10 minutes | 140, 319 | 114, 305 |
| Both, and in the newest 5 minutes | 77, 163 | 60, 166 |

Only what stood in the lessons can have been taught, so those rows matter most.

**Worth building?** Written at the same moment. Corrections are worth building into the app if *human-10* does one of two things, in both cases with nobody more than 2% worse
over all words:

1. at least 8% fewer wrong words over all people, and at least 7 of 10 people, or the same share, better,
2. at least 25% fewer mistakes in the names and rare words that stood in its own 10 minutes of lessons, over all people. If 5.1 makes fewer than 30 mistakes in that group, a quarter is a
   handful of words, and the answer is "not decided".

Ten minutes, because that is about 1,400 words to read and correct, which is what a person may do in some weeks; forty are not. People rarely correct their dictations, so a gain
that needs 40 corrected minutes is not a yes: *human-40* is only the ceiling. The verdict rests on *human-10* and is told together with *human-5* and *worst-5*.

*worst-5*: 5 minutes again, but the ones people would correct, those where 5.1 was wrong most. 5.1 writes the newest 40 minutes of usable lessons, its wrong, missing and extra words against the
human text are counted for every piece, and the pieces with the most of them per second are taken until there are 5 minutes. The held-back speech plays no part in the pick.
Where captions leave words out, the pick also finds the pieces with the freest captions.

**Another teacher.** Added at the same moment, if the money allows: [thewhisper-large-v3-turbo](https://huggingface.co/TheStageAI/thewhisper-large-v3-turbo) (CC BY 4.0, 39 languages, small
enough for a computer at home) writes the lessons of the same nine people, the pieces of *all-20*, one seed. Version *stage-20* stands beside *all-20*, and the model's own wrong words
on the held-back speech beside 5.1's. Nothing about it is a condition.

**Also watched, and not part of the rule:** Voice Lock with the versions of A on 2,000 public clips: words of strangers let through, and clips of the
owner left empty, against 5.1 read by the same code.

## What came out, 23 December 2026

Change in wrong words against Voice 5.1, letters as one word, nine people together with the range for other people like them. 5.1 itself has 7.8 wrong of 100 words: 6.3 for the English
speakers, 10.4 for the Russian ones. "Useful" is the rule from above: 8% fewer, at least 7 of 10 better, nobody more than 2% worse.

| Version | All nine | Better | English, 5 | Russian, 4 | Useful |
|---|---|---|---|---|---|
| The big teachers themselves (Cohere Transcribe 2, GigaAM v4) | -14.0% [-22.7, -4.4] | 8 | -23.9% | -4.3% | |
| TheWhisper turbo itself, full size | -11.2% [-18.6, -3.6] | 8 | -14.4% | -8.0% | |
| all-40, their text, three seeds | -5.4% [-11.9, +1.3] | 8 | -10.9% | +0.1% | no |
| all-20, one seed | -5.8% [-11.2, -0.3] | 8 | -10.7% | -0.9% | no |
| stage-20, TheWhisper's text on the same pieces | -5.2% [-10.2, -0.5] | 7 | -7.4% | -2.9% | no |
| way-own, everything 5.1 wrote | -1.2% [-4.8, +2.0] | 6 | -2.9% | +0.4% | no |
| way-sure, only what it is sure of | -1.4% [-3.6, +0.7] | 7 | -1.8% | -1.1% | no |
| way-cafe, quiet teaches loud | +2.0% [-3.2, +6.2] | 5 | +1.4% | +2.6% | no |
| human-40, the text people wrote | -4.8% [-11.3, +1.7] | 8 | -10.4% | +0.7% | no |
| same-40, the teachers' text on the same pieces | -5.0% [-10.9, +1.2] | 7 | -10.1% | +0.1% | no |
| **human-10** | +0.1% [-6.5, +6.9] | 7 | -4.2% | +4.4% | **no** |
| human-5 | +2.6% [-4.8, +10.2] | 4 | -4.9% | +10.0% | no |
| worst-5, the pieces people would correct | +125% | 5 | -5.8% | +255% | no |

**Corrections are not worth building in as lessons.** *human-10* fails both conditions: no fewer wrong words, and 73 in place of 75 mistakes in the names and rare words that stood in its
own ten minutes (-3%, the bar was -25%). A second program that leaves out abbreviations says the same (+0.4%). Text that is surely right teaches no more than a good teacher's text on the
same minutes. *worst-5* and *same-10* broke: with each of them one held-back clip of a Russian speaker ran on to 1,400 words and more in place of 30, with *worst-5* a second one to 872.
Few or odd lessons are a danger and not only useless. One seed each, so the small differences between rows mean nothing.

**A small teacher teaches about as well as the big ones** (*stage-20* beside *all-20*). TheWhisper ran at full size here, 3.2 GB; the 8-bit copies of about 0.9 GB are untested.

**Does a big teacher earn its download?** Written on 23 December 2026 at 14:07, before any of these copies had read anything. Everything runs on one Mac with public speakers. Teachers:
*small*, an [8-bit copy of TheWhisper turbo for MLX](https://huggingface.co/enconvo/thewhisper-large-v3-turbo-8bit-mlx) (0.86 GB, CC BY 4.0), for both languages; for English
[Cohere Transcribe 2.0](https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf) in 4 bits (1.4 GB, Apache 2.0); for Russian
[GigaAM Multilingual v2](https://huggingface.co/handy-computer/gigaam-multilingual-v2-e2e-rnnt-gguf) in 8 bits (0.83 GB, MIT) and beside it
[GigaAM-v4](https://huggingface.co/handy-computer/gigaam-v4-e2e-rnnt-gguf) in 8 bits (0.26 GB, MIT). Each writes the newest 21 minutes of a person's lessons, `mlx/teach.py --blocks 4` teaches
three times from them and the average reads the held-back speech in the app's engine. The public clips that hold the model are the same for every teacher: older pieces of the other people.
One more version learns from the texts the rented machine wrote (*all-20*), so that the two ways of teaching can be compared.

- **The rule for a big teacher, for each language alone:** the version it taught has at least 3 points fewer wrong words (change against 5.1, in percent) than the version *small* taught, over that
  language's people together, and is better for at least three quarters of them (4 of 5 in English). Otherwise the small one is the answer for that language.
- **A copy is as good as the full size** if it writes at most 0.3 more wrong words of 100 over all its people together, and at most 0.6 more in each language. For *small* the result of
  *stage-20* then stands too. If Cohere in 4 bits fails this, its 8-bit copy (2.35 GB) is tried.
- **Russian.** The four speakers from before have captions as their text, and no witness helps, because the witness of before is a contestant now. So two people of Mozilla's Spontaneous Speech
  (CC0) join, who answered 165 and 168 questions and whose text was written by people: older answers teach, newer ones are held back, and the clips of our sealed test stay out of both. With
  them Russian has six people, and three quarters are five. The captions and the people's text are also told apart. Our plan for the next Voice keeps these speakers for testing only; what is
  taught here is thrown away and never goes into a Voice.

`teachers.py` writes and counts.

**The teachers themselves**, 23 December 2026, on the held-back speech (20 minutes a person), wrong words of 100. An M4 Pro with 24 GB; time and memory are for 20 minutes of speech on the graphics card.

| | file | time | memory beside the file | English, 5 people | Russian typed by people, 2 | Russian captions, 4 |
|---|---|---|---|---|---|---|
| 5.1 | | | | 6.28 | 7.71 | 9.92 |
| *small* | 0.86 GB | 73 s | 3.3 GB, file included | 5.36 | 5.97 | **9.57** |
| Cohere, 4 bits | 1.40 GB | 26 s | 0.3 GB | **4.80** | no Russian | no Russian |
| GigaAM v2, 8 bits | 0.83 GB | 14 s | 0.3 GB | 6.13 | **4.64** | 10.29 |
| GigaAM-v4, 8 bits | 0.26 GB | 5 s | 0.2 GB | 7.05 | 4.79 | 10.00 |

The copies are as good as the full size: *small* 6.95 against 6.96 over nine people, Cohere 4.80 against 4.77, GigaAM-v4 10.00 against 9.96. (GigaAM v2 was not run in full size.) Two threads of the processor at
background priority are enough for GigaAM-v4: 2 min 46 s for 20 minutes. Against captions no teacher is clearly ahead of 5.1, against text typed by people all are; the captions leave words out.
Clips that came out empty: one each for Cohere and GigaAM v2, three for GigaAM-v4.

**Russian, taught on this Mac**, 24 December 2026, 01:21: the last 4 blocks, 3 passes, three trainings, wrong words of 5.1 and of the versions taught by each teacher's text.

| | words | 5.1 | *small* | GigaAM v2 | GigaAM-v4 | *small* as written on the server |
|---|---|---|---|---|---|---|
| M1 | 2,350 | 210 | 199 | 205 | 210 | |
| M2 | 2,176 | 139 | 139 | 142 | 139 | |
| R1 | 2,356 | 148 | 149 | 146 | 150 | 146 |
| R2 | 2,082 | 184 | 178 | 181 | 186 | 185 |
| R3 | 2,883 | 274 | 271 | 273 | 269 | 269 |
| R4 | 2,053 | 324 | 327 | 339 | 338 | 343 |
| all six | 13,900 | 1,279 | 1,263, -1.3% | 1,286, +0.5% | 1,292, +1.0% | |

By the rule *small* is enough for Russian: each GigaAM is better for one person of six. None of these differences to 5.1 is more than chance
(drawn over the six people: *small* [-3.3, +0.4], GigaAM v2 [-1.6, +2.8], GigaAM-v4 [-0.9, +3.0]), and all are small, because so gentle a lesson hardly
teaches: on the lessons themselves, against the text that taught them, the versions have only 9%, 7% and 5% fewer wrong words than 5.1 (`look.py lessons`). So with 4 blocks and 3 passes
even the lessons themselves are barely learned, and the teaching was too weak, whichever teacher wrote the text. **That GigaAM brings nothing is therefore shown only for this weak way, not for ten
passes with all 32 blocks.**

The English half was not taught: since
23 December 2026 all trainings are done elsewhere. Left out for the same reason: `--sized`, below, and the longer lessons on a Mac. So Cohere as the teacher of English rests on its own wrong words
in the table above and on the rented machine's lessons, not on lessons given on a Mac.

**Half floats or float32?** One training, seed 1, the last 4 blocks, *all-20*. For the English speaker both versions have 170 wrong words of 2,983 (5.1: 177), for the Russian one 153 with half floats and
149 in float32 of 2,356 (5.1: 148); the four words come from two clips. The learned numbers lie 1.5% and 2.6% apart, and the public clips move equally far. Half floats stay: they take 48 s instead of 64 s.

**Do shifts in their own size teach more?** Never answered: it was stopped before a version was read. Written on 23 December 2026, before any version with them had read held-back speech. `mlx/README.md` shows why they are worth a test. The same eleven people,
the lessons of *small*, the last 4 blocks, three trainings, the same public clips: once as before, once with `teach.py --sized`. The sized shifts become the standard if the versions they taught
have at least 1 point fewer wrong words (change against 5.1, in percent) over all eleven together, no more than 1 point more in either language, and no held-back clip on which a text runs away (more than
three times the words of the human text and more than 60). Otherwise they stay an option. Voice Lock is read after that, as before, only if they pass.

**The Russian numbers are weaker than they look.** The English text was written by transcribers, the Russian one is captions, which leave words out. `score.py --two` counts only the wrong
words that TheWhisper does not write either. Counted so, *all-40* has 22% fewer [-29, -16], all nine better, *all-20* 21% fewer, *human-10* 4% fewer [-14, +8], *way-own* 7% and *way-sure* 6% fewer.
This count was made up **after** the results had been read, and a taught version may only have come closer to the habits both big models share. So it decides nothing. It says what to do before
the next measurement: Russian speech with text that somebody checked by ear. For corrections and for the ways without a teacher the answer is the same in both counts.

**What these people are not.** They speak freely, but not to a dictation app, and 5.1 already hears them well. The one person whose own dictations were tested had 17.1 wrong of 100
words and got 16% fewer. Whether others who ramble gain as much needs their own dictations.

Voice Lock, 2,000 public clips, with the taught version of each speaker: strangers' words let through 492 to 541 (5.1: 536), the owner's clips left empty 49 to 54 of 1,600 (5.1: 47). The rented
machine cost $1.96.

## More of the teacher's right words

**Verdict of 24 December 2026, 03:01: not confirmed. Ten passes are no better than three, and neither way is good enough for everyone.** Read by the engine inside the app, today's
way has 1.9% fewer wrong words for the six people nobody had chosen on, ten passes 1.8%. See "Read by the app's engine" below. What follows was written before that.

**First verdict: ten passes over the lessons in place of three are chosen, and not confirmed.** For the five people it was chosen on it has 10.1% fewer wrong words than 5.1 (*today* 6.7%), a lead
that chance can still explain. No taught version was read for the six people to confirm on, and the numbers of the *passes-10* trainings were not kept: whoever confirms it teaches it again.

Written on 23 December 2026 at 23:00 Moscow, before anything of this part was trained or read. The question: 5.1 is wrong and the teacher right in 156 to 196 places of 6,900 words, and the versions
taught on a Mac (three people, the last 4 blocks) learned 6 to 10% of them. What gets more across?

**People.** Eleven, as above. To choose on: E1, E2, R1, R2, M1. To confirm on, read once at the end: E3, E4, E5, R3, R4, M2. After them one person whose own dictations were tested before, on a Mac,
once, with the final way only.

**Lessons.** The newest 21 minutes of each person, as above. Teachers: Cohere for English, *small* (TheWhisper) for Russian. The machine is an L40S. Every version, 5.1 too, is rounded to the 8 bits of
the app's file before it is read, because that is what a Mac would have.

**The ways**, one seed each, each with one change beside today's (32 blocks, scale and shift, `HOLD` 3, `QUIET` 1, rate .001, 3 passes):

| | |
|---|---|
| today | nothing changed |
| passes-10, rate-3 | 10 passes; the rate times 3 |
| hold-1, hold-0.3 | the encoder's output held less |
| kl-1, kl-0.3 | the encoder free, but on the public clips the joint network's chances stay near 5.1's (KL, a step of what 5.1 writes there), at the price of a piece of a lesson and at 0.3 of it |
| sized | shifts in the size of their block, as `mlx/teach.py --sized` |
| low-8, low-32 | a matrix of rank 8 or 32 beside every matrix of every block (attention, both feed-forwards, both pointwise convolutions), in place of scale and shift |
| last8-low-8, last8-low-32 | the same on the last 8 blocks only, which a Mac can do in minutes |
| head | the prediction and the joint network only, held to their old answers (KL 1), rate .0001 |
| head+ | that together with the best of the four with low rank |
| agreed | 5.1's own text, with only those words changed on which two teachers agree against it (Cohere and TheWhisper; for Russian TheWhisper and GigaAM Multilingual v2) |
| hard | after the 3 passes 3 more, over the pieces where the teacher hears other words than 5.1: most of a lesson says what 5.1 knows already |

Two more to understand, not to choose: *human*, today's way with the text people wrote where there is one (E1, E2, R1, R2), and *cross*, a person's speech read by the version of the next person of the same
language: what it gains is not that person's voice.

**Measured for each:** wrong words against the text people wrote; of the places where the teacher is right and 5.1 wrong, how many were learned, and how many right words were lost (`look.py kinds`);
the same on the lessons' own recordings (`look.py lessons`), which tells whether there was no room for more or whether it does not carry over to new speech; the loss of people's text (*surprise*),
finer than counting words; Voice Lock on 800 public clips (400 with strangers alone, 400 of the owner in a cafe); 160 public clips that go from English to Russian or back (LibriSpeech and Common Voice,
joined, the development half of our set); seconds and memory. *Runs away*: a clip with more than three times the words of the human text and more than 60.

**A way is better than today's** if, over the five people together, its change in wrong words against 5.1 is at least 3 points lower, no more than 1 point higher in either language, nothing runs away, and with
Voice Lock strangers' words are at most 10% and 20 words more than 5.1's and at most 4 of the 400 clips of the owner more are empty. With fifteen ways and five people the best one looks better than it
is, and that is what the other six people are for. The better ways are put together, at most four mixtures. The final way is the one with the fewest wrong words that keeps the conditions; within
1 point the cheaper one for a Mac. If none is better, the one with the fewest is confirmed all the same and told as what it is.

**The verdict.** The final way with three trainings and their average, read once by the six to confirm on. It is *much better* if

1. there are at least 12% fewer wrong words than 5.1 writes over all people together, and at least 8% fewer in each language,
2. nobody has more than 2% more,
3. with Voice Lock, on 2,000 public clips, strangers' words and the owner's empty clips are no more than with the version that is installed on the test Mac today, read by the same code,
4. on the clips that change the language there are at most 2% more wrong words.

The six decide; all eleven stand beside them, and so does today's way with three trainings on the same people. GigaAM as the teacher of Russian is one line at the end and decides nothing.

**What the texts can show.** Added at 23:00, when some ways had been read for the people to choose on and before anything of tonight was read for the people to confirm on. The teachers themselves, by
the same texts, against 5.1: to choose on, Cohere -20.9% and *small* -17.5%; to confirm on, Cohere -25.5% and *small* **-2.3%** (R3 -8.0%, R4 +12.0%, M2 -24.5%). R3 and R4 have captions, which leave words out.
So in Russian a pupil that wrote exactly what its teacher writes would fail the 8% here. The verdict stays as it is written above. Beside it stands `score.py --two` for the four with captions: only the
wrong words count that GigaAM-v4, which teaches nobody here, does not write either; and M2 alone, whose text was typed by people.

**A second round of ways**, written at 23:02 after *low-8* and *today* had been read for all five people to choose on, and before any of these was. *low-8* writes its own lessons almost as its teacher does (80%
fewer differences, *today* 23%) and still learns only a third of the places on new speech (76 of 224, *today* 59): it learns by heart. So each of these has one change beside *low-8* against that, one seed:

| | |
|---|---|
| low-8-slow | the rate .0003 |
| low-8-hidden | two more bands and two more moments of a lesson are hidden each time, and a tenth of what enters the small matrices |
| low-8-others | the lessons of two other people of the same language, with their teacher's text, beside one's own: more words, and nothing private. An app could bring such lessons along |
| low-8-kl | the public clips hold the chances (KL 1) and not the encoder |
| low-8-three | the average of three trainings, which is what the final way gets anyway |
| today-others | *today* with the lessons of the two other people |

The rule for them is the same, and a mixture may take from both rounds.

**Together**, written at 00:20 after both rounds were read for the five and before any of these was. By the rule two are better than *today* (-6.7%): *passes-10* and *low-8-slow*, both -10.1%. *low-32* (-11.2%),
*last8-low-32* (-10.7%) and *low-8-others* (-11.5%) take more across and fail with Voice Lock: 5 to 6 of the owner's 400 clips more are empty, 4 are allowed. The slow rate had 2. So, one seed each:

| | |
|---|---|
| head+ | as said above, with *low-32* |
| mix-1 | *low-32*, the rate .0003, the lessons of two others |
| mix-2 | *low-32*, the rate .0003, hidden, 6 passes |
| mix-3 | *passes-10* and *low-8-slow* in one training, 10 passes |
| mix-4 | *mix-1*, hidden |

**The final way: *passes-10***, written at 01:10 on 24 December, before anything of tonight was read for the six. For the five: *mix-1* 12.5% fewer wrong words, *mix-4* 11.6%, *head+* 10.0%, *mix-2* 7.9%,
*mix-3* 7.8%. *mix-1* and *mix-4* fail with Voice Lock (4.8 and 6.2 of the owner's 400 clips more are empty, 4 are allowed). Of those that keep every condition *passes-10*, *low-8-slow* and *head+* lie
within 0.1 points, and *passes-10* is the cheapest by far: 65,536 numbers and one matrix of the file, as today, where low rank changes nearly the whole file of 670 MB. *mix-1*, one training, is read for the six
beside it. It decides nothing.

**Not confirmed.** The owner of this work gave all training to another team at 01:12, before any taught version was read for the six. Only 5.1 was. So -10.1% is what the best of many ways shows for the five people
it was chosen on, and that is more than it will hold. With `jobs/*.json` of `{"who": "E3", "name": "final", "way": {"passes": 10}, "seeds": [1, 2, 3], "read": ["test", "pool", "switch", "lock-all",
"harm"], "keep": true}` `across.py` does the rest, `asfile.py` and `../daily-teach/fold.py` put it into the app's file, and `ways.py` counts. Against chance: *passes-10* has 34 wrong words fewer than *today*;
without the words too many the difference is 1.4 points of 5.1's wrong words [-3.9, +1.2].

What condition 3 compares with, read at 01:10: the version that is installed on the test Mac lets 534 words of strangers through on the 2,000 clips, 5.1 534; of the owner's 1,600 clips 51 are empty, with 5.1 47.
On the clips that change the language it has 281 wrong words, 5.1 349.

A version of *another* person of the same language (*cross*) has 3.4% fewer wrong words than 5.1, one's own 6.7%. About half of the gain is not about one's own voice.

**Read by the app's engine**, 24 December 2026. The machine's decoder and the app's engine don't write the same text from the same numbers. The model has no letter ё and writes its sign for "unknown";
the engine makes the ё of it, the machine left it out, so "всё" became "вс", a wrong word. The engine also takes out single letters that nobody said. The teachers write "все", so a lesson seemed to repair words
that were never broken in the app. Plain 5.1 has 934 wrong words for the five in the engine, not 997. So at 02:20, before any count of the six was seen, the rule became: for the app only its own engine and
the 8-bit file count, with the limits as they stand above. Read once, the average of three trainings, wrong words:

| | words | 5.1 | today | ten passes | the small teacher | GigaAM v2 |
|---|---|---|---|---|---|---|
| E3 | 3,807 | 132 | 127 | 130 | 111 | |
| E4 | 2,781 | 180 | 163 | 161 | 151 | |
| E5 | 2,225 | 212 | 186 | 189 | 190 | |
| R3, captions | 2,883 | 271 | 268 | 263 | 252 | 278 |
| R4, captions | 2,053 | 320 | 353 | 361 | 363 | 371 |
| M2, typed text | 2,176 | 138 | 132 | 127 | 105 | 73 |
| **six** | 15,925 | 1,253 | 1,229 (-1.9%) | 1,231 (-1.8%, 95%: -9.1 to +6.0) | 1,172 (-6.5%) | |
| English | | 524 | 476 (-9.2%) | 480 (-8.4%) | 452 (-13.7%) | |
| Russian | | 729 | 753 (+3.3%) | 751 (+3.0%) | 720 (-1.2%) | 722 (-1.0%) |

Conditions 1 and 2 fail for both ways, so 3 and 4 decide nothing any more. For the five, one training each from one run: 5.1 934, today's way 893 (-4.4%), ten passes 883 (-5.5%); an earlier training of today's way
had 901. All eleven: 2,187, 2,122 (-3.0%) and 2,114 (-3.3%); English -6.8% and -7.5%, Russian -0.2% and -0.3%. All other numbers of this chapter, also those that chose *passes-10*,
are the machine's and make lessons look better than they are.

**GigaAM as the teacher for Russian: dropped.** The rule, written before any reading: better if its versions have at least 3 points fewer wrong words (percent of 5.1's) than the small teacher's over the six Russian
speakers, at least 5 of 6 better, nothing runs away; below 1 point it goes. Texts by GigaAM Multilingual v2 beside TheWhisper's on the same pieces, ten passes, one training each, read once by the app's engine:

| wrong words | 5.1 | taught by GigaAM | taught by the small teacher | GigaAM itself | the small teacher itself |
|---|---|---|---|---|---|
| R1, R2, R3, R4, captions | 922 | 988 | 951 | 965 | 897 |
| M1, M2, typed text | 348 | 332 | 326 | 210 | 270 |
| **six** | 1,270 | 1,320 (+3.9%) | 1,277 (+0.6%) | 1,175 | 1,167 |

For none of the six is GigaAM's version the better one. By typed text GigaAM hears 40% better than 5.1, and its pupil takes over an eighth of that lead, the small teacher's pupil a quarter of a smaller one. So a better
teacher isn't what is missing: twenty minutes of anybody's text carry little over to new speech in this way of teaching.

Three things beside the rule, looked at afterwards:

- **How much of the teacher's lead comes across.** In English two thirds (5.1 524, the teacher 452, the pupil 476). In Russian by typed text an eighth to a quarter, see above; by captions there is hardly any lead.
- **R4 is most likely a fault of the captions.** GigaAM, which taught nobody here, also finds R4's taught versions better (157 wrong beside its text, then 133 and 131). By people's text without R4: -6.1% and -6.8%.
- **The app's own test finds those whom it helps** (`LessonVerdict`, 13 minutes, the small teacher as the judge, 100 draws of the clips). It keeps a version for E1, E4, E5 and R4, and mostly today's model for the
  other seven. The three kept English versions have 9.4% fewer wrong words by people's text (564 to 511; 5.8 to 12.3% each). It was written before these texts were read.

*agreed* had been read for the five on the machine and brought half of *today* there: 963 wrong words, *today* 930, 5.1 997. It took over fewer of the teacher's mistakes (8 of 120, *today* 12) and learned less (47 of 224
places, *today* 59). It was not read for the six.

Lessons also taught Ramble to write "все" for "всё": 25 words with ё before, 8 to 12 after today's way and 2 after ten passes (R1, R2, M1). `LessonWords.lesson` in the app keeps Ramble's own ё since then.

**What the gain is made of**, counted at 00:20 on the first two rounds, which changes no rule. Wrong words come apart into another word, a word left out and a word too many (against what people wrote):

| | English: another, left out, too many | Russian |
|---|---|---|
| 5.1 | 147, 116, 132 | 255, 71, 222 |
| the teacher | 115, 130, 67 | 178, 61, 178 |
| *today* | 143, 117, 122 | 235, 69, 191 |
| *passes-10* | 144, 111, 97 | 228, 72, 191 |
| *low-32* | 145, 120, 80 | 226, 76, 183 |
| *low-8-others* | 142, 128, 75 | 226, 71, 189 |

In English the stronger ways learn to leave out what the teacher leaves out, and hardly a word that 5.1 takes for another. In Russian about a third of the teacher's better words do come across. And of the 224
places where the teacher is right, 114 are words that no lesson of that person holds; there *passes-10* learned 30 (26%), against 33 of the 91 (36%) that a lesson holds three times or more. Twenty minutes hold few of the
words a person will need next.

**Twice the speech**, to understand and not to choose, written at 23:15 before it was read: *today* and *low-8* for E1, E2, R1, R2 with 45 minutes of lessons in place of 21, the 21 among them, on the same
held-back clips. A person who goes on dictating gives more lessons every day. Does the version go on getting better?

Read at 01:10. E1, E2, R1, R2 together, 45 minutes against 21: *today* -7.8% against -7.0%, *low-8* -11.2% against -10.7%; of the teacher's 158 better places 50 against 48, and 68 against 66. So twice the speech
brings next to nothing, and with *low-8* six of the owner's 400 clips more are empty against four. A version gets most of what it can get from the first twenty minutes.

**The one person with own dictations**, written before it was read: the same 42 minutes of lessons, by the same teachers (Cohere; for Russian GigaAM-v4, which is not *small*), as the version that is installed
on that Mac, so that only the way differs. Read once in the app's engine on the test-only takes that Whisper large-v3 has written down (122 English, 42 Russian); Apple's texts are not used any more. By
that judge the installed version has 23.9% fewer wrong words in English and 1.5 of 100 fewer in Russian.

Read at 04:45, both versions beside 5.1 in one reading, wrong words. **These totals are too kind to the lessons:** at 05:45 it turned out that the program that read them, and the readings before it (16.1% on 268 takes,
23.9% above), had been built from the engine of 22 December (583c83df). Since then the engine takes out single letters nobody said and keeps numbers together, which a lesson had learned too. On E4 the old engine shows 17.2%
fewer wrong words, today's 12.6%. The takes were not read again.

| | words | 5.1 | installed, three passes | ten passes |
|---|---|---|---|---|
| English, 122 takes | 3,788 | 581 | 442 (-23.9%) | 413 (-28.9%) |
| Russian, 42 takes | 1,277 | 286 | 267 (-6.6%) | 271 (-5.2%) |
| both | 5,065 | 867 | 709 (-18.2%) | 684 (-21.1%) |

Ten passes against the installed version: 3.5% fewer (95%: 8.2 fewer to 2.2 more, drawn over the 7 sittings), 28 takes better, 9 worse. That can be chance, as for the six people, so the installed version stays.
No take came out empty and none ran away. The two versions' lessons also differ in 1.4% of their words. This person had the most to win: 5.1 has 15.3 wrong of 100 English words here, and 3.5 to 9.5 for the five
open English speakers.

**Does a lesson bring more to those whom Ramble hears badly?** Written on 24 December at 05:05 Moscow, before anything of it was read. The five open English speakers have 3.5 to 9.5 wrong words of 100 with 5.1 and
gain 2 to 12%, more the worse 5.1 hears them; the one person with own dictations has 15.3 and gains 24%. Six people, looked at afterwards, prove nothing, so new ones: the Edinburgh International Accents of English
Corpus (EdAcc, CC BY-SA 4.0, for this test only; nothing of it goes into the app), free talk of two people at a time, written down by people. Everybody of its 122 speakers with at least 26 minutes of clips that hold no
other voice, no foreign word and no signal tone: twelve. The last 9 minutes of each only test, everything before is the lesson, at most 21 minutes. Clips are joined to pieces of at least 12 seconds.

- *How* it is taught: by the app's own helper, with its own teacher (TheWhisper), as it would be in the app, three passes. Read by the app's engine from the 8-bit file against people's text.
- *Who* is taught: 5.1 reads the lesson part of all twelve, and only that ranks them. The five it hears worst are the group the question is about, the three it hears best stand beside them.
- Alive if the five have at least 12% fewer wrong words together, at least four of them fewer, nobody 2% more, and the gain of the five is larger than that of the three. Below 8% it is dropped, between it is unclear.
- Alive isn't proven: lesson and test come from one conversation and one microphone, which flatters a lesson. It would only be worth people with several recordings then. The other way round it counts: what doesn't help here
  won't help anywhere.

Read at 05:20, the lesson parts alone, wrong of 100 with 5.1: A35A 20.0 (Kenya), A29A 18.0 (Nigeria), A37A 17.2 (Spain), A29B 16.9 (Nigeria), A57B 16.2 (Israel), A36B 15.4 (Ghana), A31A 14.1 (Urdu),
A35B 14.0 (Kenya), A40A 12.1 (Egypt), A30B 11.7 (Romania), A36A 8.2 (India), A46A 6.9 (Scotland). So the first five are the group, the last three stand beside them.

**Changed at 06:00**, after the first of the eight was read (A35A: 238 wrong words before, 235 after) and before any other. The helper had used 11 of her 28 minutes: its voice check keeps only recordings in which the
person is alone all the time, and in a conversation taken apart and joined again it throws out more than half (counted here: 12.3 minutes left). In the app that is right, a lost dictation costs nothing. Here people have
already marked every clip as one voice, and a lesson of 9 minutes says little about lessons. So the trial build leaves the voice check out, for all eight, A35A too. Nothing else changes, the limits stay, and what
came out with the check is told beside it.

Read between 06:04 and 08:17 by the helper that would be in the app, on an M4 Pro. A46A was not reached again; with the voice check, which took 1 of its 18 minutes, it had 94 and then 95. Wrong words, people's text:

| | taught, minutes | words | 5.1 | after the lesson |
|---|---|---|---|---|
| A35A | 20.5 | 1,235 | 238 | 218 (-8.4%) |
| A29A | 21.2 | 1,687 | 295 | 282 (-4.4%) |
| A37A | 14.0 | 1,144 | 185 | 163 (-11.9%) |
| A29B | 21.0 | 1,761 | 273 | 257 (-5.9%) |
| A57B | 14.9 | 1,542 | 252 | 192 (-23.8%) |
| **the five heard worst** | | 7,369 | 1,243 | 1,112 (-10.5%, 95%: -19.0 to -3.8) |
| A36A | 15.9 | 1,578 | 137 | 128 (-6.6%) |
| A30B | 18.5 | 1,503 | 151 | 142 (-6.0%) |
| **two of those heard best** | | 3,081 | 288 | 270 (-6.3%) |

By the letter of the rule this is unclear: between 8 and 12%, all five better, nobody worse. Looked at closer it is a no. In one recording of A57B 5.1 writes nothing, 0 of 58 words, and the taught version writes 53 of them. That is
not the accent: with a tenth of a second cut off, or with silence before it, 5.1 writes 44 to 53 words as well. It is the known hole after a cut; the repair of pull request 300 finds 44 of the words without any lesson. Without that recording the
five have 6.6% fewer wrong words, as much as the two whom 5.1 hears well. So a lesson brings an English speaker 6 to 9%, whoever they are, and the 24% of the one person with own dictations has another reason (an older
engine, other models as judges, or words the lesson taught to leave out).

The app's own test would have kept none of the seven versions. It had 300 to 1,300 words to judge by, and for three people it saw more mistakes where people's text shows fewer. It wants 90 of 100 draws; the four whose draws were counted had
22, 34, 67 and 69. So it is careful, and with six minutes of tests it misses gains of this size.

**Why did the one person gain so much more?** Looked at on 24 December at 09:50, with texts that were there already, so it decides nothing. Three differences between that person and the others:

- *The judge.* The person's takes were judged by the text of another model, the public speakers by people's. For the five English speakers both can be done, today's engine and today's way (taught by
  Cohere): by people's text 917 wrong words become 855 (-6.8%); by TheWhisper's text, counted as for the one person, 1,346 become 1,189 (**-11.7%**), counted as for the others 603 become 548 (-9.1%).
  Two big models share habits, and a pupil of one takes them over. So a part of the person's gain is the ruler.
- *The engine.* That of 22 December shows more gain than today's: 17.2% against 12.6% for E4.
- *More mistakes to begin with* don't explain it: the five with strong accents have 16.9 wrong of 100 words, more than the person's 15.3 in English, and gain 6.6 to 10.5%.

What is left after the first two, nobody knows. In the five English speakers' speech the taught version and 5.1 differ in 1.6 places of 100 words. By people's text the taught one is nearer in 107 of them, 5.1 in 66,
neither in 79: where one of them is right, it is the taught one 62 times of 100. The person decides by ear now, see "four ways, one pair of ears" in `../daily-teach/README.md`.

**A change after the first readings of E1.** The training code's decoder lets a text that turns in circles go on until ten pieces a frame of the whole clip are used up: 5.1 itself wrote up to 1,347 words for
six of the 160 clips that change the language. The app's engine stops at ten pieces in one frame. So `across.py` decodes as the engine does, for 5.1 and every version, and all readings
were made again. Nothing else changed.

`across.py` teaches and reads, on the rented machine; `ways.py` counts, on the Mac.

## Files

- `cut.py`: recordings to pieces, and the teachers' texts to lessons
- `measure.py`: teaches and reads, on the rented machine, with the code of `../daily-teach/server/learn.py`
- `across.py`: the ways of teaching side by side, on the rented machine
- `stage.py`: the texts of the other teacher, on the rented machine
- `teachers.py`: small and big teachers on a Mac, and the rule between them
- `score.py`: counts wrong words, on the Mac
- `IN_THE_APP.md`: how a lesson could run inside the app
