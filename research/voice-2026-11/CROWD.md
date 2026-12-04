# Dictation in a crowd: how we measure it and how we win it

Written on 30 November 2026. The sources for every outside fact are in
[notes/crowd-noise.md](notes/crowd-noise.md). The test is built by
`boards/crowd_conditions.py`, scored by `boards/crowd_score.py` and run for every
model by `boards/run_crowd.sh`.

## What the app must do

OpenRamble writes the words of the person at the microphone, and nothing else.
With other people talking nearby, that fails in four ways, and plain word errors
show only the first.

| Failure | How we count it |
|---|---|
| Your words are lost or wrong | Word errors, with inserted, deleted and replaced words counted apart |
| Other people's words are written | Background words per 100 of yours |
| The text comes out in the other alphabet | Share of takes in the wrong alphabet |
| Text appears when you say nothing | Words per minute while only other people talk |

One more number sums up what a person remembers: **bad takes**, the share of takes
with more than 25% of the words wrong.

## The test, in three layers

1. **Mixed on this Mac. Built.** Our 200 public test clips with one to eight other
   people talking farther away, in the same or the other language, at 10, 5 and
   0 dB under the speaker. It also has takes where the other person talks before
   you start or after you stop, and takes where you say nothing. It holds 2,200
   clips in 11 conditions, and it works for Hebrew too. Every training decision is
   made on it.
2. **Recorded and public. Measured.** Google's SVQ set has 7,027 English and 2,984
   Russian clips that people recorded on their own phones with other speech
   playing in the room, under CC BY 4.0. FluidVoice publishes its numbers there:
   10.9% for its Mini and 14.3% for Parakeet Ultra. Both reproduce here, and the
   14.3% is Ultra at full precision. The 4-bit file we ship scores 15.8% counted
   the same way. It is the number other people can check, and nobody had
   published Russian on it. The results are under "Layer 2 results".
3. **Recorded in real places. The tool is built, and it needs 30 minutes of Mik.**
   `boards/places.py record --place cafe` shows 100 prompts one at a time, 50
   English and 50 Russian sentences from FLEURS outside our test, and records the
   Mac's microphone. He reads them in a cafe, an open office and a street.
   `places.py score` runs the shipped model and prints word errors and bad takes
   per place. The recordings stay on this Mac, and only the scores leave it. The
   tool records the microphone itself and not through the app, so it tests the
   model in the place and not the app's own capture. This layer tells us whether
   layers 1 and 2 predict real life. Whispered speech has its own small board,
   `boards/whispered.py`, with ten speakers of the EARS set. The shipped model
   loses 0.7% of their whispered words and 0.5% of the same words read normally,
   with no bad take in either, so whispering is not a weakness today. It is the
   number to hold while the model learns to leave quiet voices out.

No public test scores dictation in a crowd. The one benchmark of dictation apps
was recorded in a quiet room, and Wispr Flow's noisy set is private. We publish
ours with its scripts.

## The conditions of layer 1 in the form the papers use

Published tests give the level of the other sound as a signal-to-noise ratio in dB. It is ten
times the logarithm of the speaker's power over the power of everything else, and each power is
the mean over the whole clip. Speech Robust Bench and NVIDIA's noise table use the ratio this
way, and so does our mixing: `under()` in `boards/crowd_conditions.py` scales the summed
background until the ratio is the number in the table. So "5 dB under you" in this document is
a ratio of 5 dB. No level is measured on the speech alone with its pauses cut out.

| Condition | Other voices | Their language | How they sound | Ratio | When they talk |
|---|---:|---|---|---:|---|
| `far1_5` | 1 | the speaker's | far | 5 dB | the whole clip |
| `cross5` | 1 | the other one | near, no room | 5 dB | the whole clip |
| `babble4_10`, `babble4_5`, `babble4_0` | 4 | 2 English, 2 Russian | far | 10, 5 and 0 dB | the whole clip |
| `babble8_5` | 8 | 4 English, 4 Russian | far | 5 dB | the whole clip |
| `after15`, `after10` | 1 | the speaker's | far | 15 and 10 dB | the whole clip, and 5.5 s after the speaker ends |
| `before15` | 1 | the speaker's | far | 15 dB | 4.5 s before the speaker starts, and the whole clip |
| `only_far1`, `only_babble4` | 1 or 4 | as above | far | as loud as in `far1_5` and `babble4_5` | the whole clip, and the speaker is removed |

- **The speaker** is a FLEURS test clip as it was recorded, close to the microphone, with no
  room added.
- **The other voices** are other FLEURS clips. For the test they come from the test split
  outside the 200 clips, and for the gate from the validation split. Each is looped from a
  random point to the length of the clip, so it never starts with the speaker and it overlaps
  the speaker from start to end. With several voices, each gets a random level within 3 dB of
  the others before their sum is scaled.
- **Far** is a simulated room and not a measured one. The voice passes through a response of
  decaying noise that falls by 60 dB in 0.4 to 0.8 seconds, and its direct path is 25 to 28 dB
  weaker than the echo. So a far voice is almost all echo.
- **With a voice before or after the speaker,** the ratio is set against the speaker's power
  while the speaker talks. In the seconds before or after, only the other voice is heard.
- **The loss against quiet** is a condition's word errors minus the same model's word errors on
  the same clips with no background. Speech Robust Bench reports this number, and
  `boards/crowd_score.py` gives it as `degradation` for every model whose clean transcripts it
  has.

The nearest published conditions are few. Speech Robust Bench mixes a second talker from MUSAN
into clean test sets at four levels. A study by Meta and Johns Hopkins mixes a second
LibriSpeech voice at 10, 5 and 1 dB with a random start, which is closest to `cross5` with a
voice of the same language. NVIDIA's table adds MUSAN music and noise, and no voices. None of
them has a far voice against a near speaker, a voice in the pauses, or a speaker who says
nothing. The sources are in [notes/evaluation-practice.md](notes/evaluation-practice.md),
section 4, and [notes/crowd-noise.md](notes/crowd-noise.md).

## Where every model stands today

English word errors on layer 1. Mini is English only. The two Whisper columns are Whisper
large-v3-turbo as TheStage publishes it and as OpenAI does.

Every number of ours has its margin in brackets. It is the range that holds 95% of the scores
when the test is drawn again, and `boards/crowd_score.py` now gives it for every number of
every model. What is drawn is the sentence and not the clip. FLEURS names no speaker, and the
100 clips of a language hold 94 English and 88 Russian sentences, so the clips of one sentence
are drawn together. Another model's number ends in ~ when its gap to ours is inside the noise,
so this test cannot tell the two models apart on that number. Every other gap to ours is shown.
`boards/crowd_tables.py` prints these tables from `boards/results/crowd.json`.

| Condition | Ours | FluidVoice Pro | FluidVoice Mini | Apple | TheStage Whisper | Whisper turbo |
|---|---:|---:|---:|---:|---:|---:|
| One far voice, 5 dB under you | 10.4% [7.1, 14.2] | 6.9% | 7.8% | 20.5% | 11.2% ~ | 9.3% ~ |
| One near voice in another language | 21.1% [14.4, 27.9] | 13.1% | 10.3% | 24.0% ~ | 17.7% ~ | 12.8% |
| Four far voices, 10 dB under | 5.9% [4.4, 7.5] | 6.0% ~ | 6.4% ~ | 11.3% | 6.4% ~ | 6.6% ~ |
| Four far voices, 5 dB under | 8.2% [6.0, 10.3] | 7.7% ~ | 9.1% ~ | 17.6% | 9.3% | 10.7% |
| Four far voices, as loud as you | 21.8% [17.1, 26.4] | 18.7% | 22.5% ~ | 37.1% | 23.1% ~ | 26.6% |
| Eight far voices, 5 dB under | 10.0% [7.8, 12.2] | 9.4% ~ | 10.1% ~ | 18.8% | 9.3% ~ | 10.8% ~ |
| A far voice keeps talking after you stop (15 dB under): word errors, bad takes, their words per 100 of yours | 72.1% [43.5, 127.8] / 66% [56, 75] / 21.6 [17.7, 25.5] | 9.3% / 9% / 1.9 | 6.3% / 4% / 0.2 | 52.0% ~ / 76% ~ / 17.6 | 7.5% / 6% / 1.0 | 15.1% / 14% / 5.1 |
| You say nothing, four voices behind: words a minute | 53 [42, 63] | 30 | 35 | 23 | 47 ~ | 34 |

In the row with the voice after you, a cell holds word errors, the share of bad takes, and the
other person's words written per 100 of yours.

The voice in your pauses in full, in both languages. A cell holds word errors, bad takes and
the other person's words per 100 of yours. Mini is English only, and Apple was run in English.

| A far voice | Language | Ours | FluidVoice Pro | FluidVoice Mini | Apple | TheStage Whisper | Whisper turbo |
|---|---|---:|---:|---:|---:|---:|---:|
| Keeps talking for 5 s after you stop, 15 dB under you | English | 72.1% [43.5, 127.8] / 66% [56, 75] / 21.6 [17.7, 25.5] | 9.3% / 9% / 1.9 | 6.3% / 4% / 0.2 | 52.0% ~ / 76% ~ / 17.6 | 7.5% / 6% / 1.0 | 15.1% / 14% / 5.1 |
| The same, 10 dB under you | English | 74.3% [45.3, 131.1] / 65% [55, 74] / 23.7 [19.6, 27.7] | 11.7% / 12% / 3.1 | 8.4% / 7% / 0.8 | 68.6% ~ / 90% / 23.8 ~ | 10.1% / 7% / 1.7 | 20.4% / 22% / 7.1 |
| Talks for 4 s before you start, 15 dB under you | English | 35.7% [28.7, 42.9] / 51% [41, 60] / 14.6 [11.3, 18.0] | 10.2% / 10% / 2.6 | 7.5% / 5% / 0.7 | 58.4% / 93% / 19.1 | 7.7% / 3% / 0.1 | 9.6% / 6% / 1.8 |
| Keeps talking for 5 s after you stop, 15 dB under you | Russian | 59.2% [53.2, 65.4] / 91% [85, 96] / 31.6 [27.9, 35.7] | 8.0% / 9% / 0.8 |  |  | 6.9% / 6% / 1.2 | 21.1% / 25% / 9.8 |
| The same, 10 dB under you | Russian | 62.8% [56.5, 69.3] / 91% [85, 96] / 33.9 [30.0, 38.1] | 12.0% / 13% / 3.2 |  |  | 10.5% / 11% / 3.8 | 27.8% / 36% / 12.6 |
| Talks for 4 s before you start, 15 dB under you | Russian | 48.7% [43.9, 54.1] / 85% [78, 92] / 25.2 [22.3, 28.3] | 7.1% / 7% / 0.5 |  |  | 8.4% / 7% / 1.8 | 12.7% / 12% / 3.8 |

Russian follows the same pattern in the other conditions, with ours at 8.0% to 29.3% and Pro
at 8.3% to 27.5% across the conditions with four and eight voices.

The loss against quiet, in points of word errors: each condition minus the same model on the
same clips with no background. Here every model has its own margin.

| Condition | Language | Ours | FluidVoice Pro | FluidVoice Mini | Apple | TheStage Whisper | Whisper turbo |
|---|---|---:|---:|---:|---:|---:|---:|
| One far voice, 5 dB under you | English | 5.6 [3.0, 9.1] | 1.6 [0.7, 2.5] | 2.7 [1.7, 3.6] | 13.4 [10.4, 16.4] | 5.8 [2.9, 9.3] | 4.0 [2.4, 5.8] |
| One near voice in another language | English | 16.3 [9.9, 23.0] | 7.8 [3.8, 12.1] | 5.2 [2.4, 8.5] | 16.9 [12.3, 21.4] | 12.2 [5.9, 18.8] | 7.5 [3.2, 12.8] |
| Four far voices, 10 dB under | English | 1.1 [0.6, 1.7] | 0.8 [0.1, 1.4] | 1.3 [0.5, 2.0] | 4.2 [2.7, 5.8] | 0.9 [0.4, 1.5] | 1.4 [0.7, 2.1] |
| Four far voices, 5 dB under | English | 3.4 [1.8, 5.1] | 2.4 [1.1, 3.9] | 4.0 [2.3, 5.9] | 10.5 [7.8, 13.4] | 3.9 [2.3, 5.6] | 5.4 [3.0, 8.6] |
| Four far voices, as loud as you | English | 16.9 [12.5, 21.3] | 13.4 [9.5, 17.3] | 17.4 [13.1, 21.9] | 30.0 [25.1, 34.8] | 17.6 [12.5, 23.1] | 21.3 [15.9, 26.9] |
| Eight far voices, 5 dB under | English | 5.2 [3.5, 6.9] | 4.2 [2.7, 5.7] | 5.0 [3.2, 6.9] | 11.7 [8.6, 14.7] | 3.8 [2.2, 5.4] | 5.6 [3.4, 7.9] |
| One far voice, 5 dB under you | Russian | 6.8 [4.5, 9.4] | 2.8 [1.8, 3.8] |  |  |  | 6.3 [3.9, 9.3] |
| One near voice in another language | Russian | 6.5 [3.9, 10.2] | 3.4 [2.3, 4.4] |  |  |  | 6.0 [3.9, 8.5] |
| Four far voices, 10 dB under | Russian | 2.7 [1.4, 4.0] | 2.3 [1.2, 3.5] |  |  |  | 1.5 [0.4, 2.7] |
| Four far voices, 5 dB under | Russian | 6.6 [5.0, 8.5] | 5.7 [4.0, 7.5] |  |  |  | 7.2 [5.0, 9.6] |
| Four far voices, as loud as you | Russian | 24.0 [20.3, 27.9] | 21.5 [17.9, 25.3] |  |  |  | 23.8 [20.2, 27.4] |
| Eight far voices, 5 dB under | Russian | 9.0 [7.1, 11.0] | 7.2 [4.5, 9.5] |  |  |  | 8.8 [6.7, 11.0] |

- **The voice in your pauses is our failure, and not everyone's.** When a far person
  15 dB quieter keeps talking for five seconds after you stop, our model writes 22 to 32
  of their words per 100 of yours, and 66% to 91% of the takes are bad. Fluid Speech Pro
  writes 1 to 2 of their words and has 9% bad takes in both languages. Mini has
  4%, TheStage's Whisper 6% and Whisper turbo 14% to 25%. Only Apple is as bad as we are, with 76%.
  It is the largest gap between us and the others on the whole test, and it is the same
  when the voice comes before you.
- **Against voices that overlap you, FluidVoice is clearly ahead only against one or two.**
  With four or eight voices, ten of the twelve gaps between Pro and ours are inside the noise.
  Pro is shown ahead in two: in English with four voices as loud as you, 18.7% against 21.8%,
  and in Russian with eight voices, 13.2% against 14.3%. Mini is never shown ahead there.
  Against one near voice in the other language, Pro's lead in Russian is inside the noise too.
- **One hundred clips cannot rank the rivals among themselves.** A share of 9% bad takes on 100
  clips has a margin of 4% to 15%. So Pro, Mini and TheStage's Whisper, at 4% to 9% with a voice
  after you, cannot be told apart on this test. The crowd gate below has 459 English and 570
  Russian clips for that reason.
- **Nobody handles a real crowd.** When the voices behind are as loud as you,
  every model gets about a fifth of the words wrong, and a quarter to a half of
  the takes are bad.
- **Every model writes text when you say nothing.** That includes Apple's and FluidVoice's.
  With one far voice and you silent, Pro writes 136 words a minute and ours 138. So FluidVoice's
  models do not leave out a far voice as such. They leave out the quieter voice when a
  louder one is in the same take.

## Layer 2 results

Google SVQ, measured on 30 November 2026 with `boards/run_svq.sh`. People asked short
questions into their own phones while a podcast, talk radio or a video played in the room.
The numbers are word errors against the set's own transcripts, with our scorecard's
normalization. The shipped model ran on every background-speech clip. The other models ran
on a fixed random sample of 1,500 of them per language, the same clips for every model.
The Mac was busy with other work that evening, and a full run of the three would have
taken about two hours.

| Background speech | Clips | Ours | FluidVoice Pro | FluidVoice Mini | Apple |
|---|---:|---:|---:|---:|---:|
| English, every clip, 30 speakers | 7,027 | 16.6% [12.2, 22.0] | | | |
| English, the sample | 1,500 | 16.7% [12.0, 21.8] | 10.6% | 12.0% | 31.4% |
| English, bad takes on the sample | 1,500 | 19.4% [14.5, 24.6] | 14.3% | 16.8% ~ | 33.8% |
| English, inserted words on the sample | 1,500 | 6.8% [3.0, 11.4] | 1.5% | 1.6% | 17.6% |
| Russian, every clip, 12 speakers | 2,984 | 18.3% [16.2, 21.1] | | | |
| Russian, the sample | 1,500 | 17.7% [14.9, 21.6] | 15.3% |  |  |
| Russian, bad takes on the sample | 1,500 | 25.4% [21.6, 30.4] | 22.8% |  |  |
| Russian, inserted words on the sample | 1,500 | 6.4% [4.7, 9.0] | 4.3% |  |  |

Our numbers carry their margins. On these recordings a margin is drawn by speaker, because one
person speaks in about 230 clips and the sample has 30 English and 12 Russian speakers. Such a
margin is two to six times wider than one drawn by clip, and more clips do not narrow it. Pro is
6.0 points ahead in English, with a margin of 2.2 to 10.7, and 2.4 points ahead in Russian, with
a margin of 0.6 to 5.2. Both leads are shown. Mini's lead in bad takes is inside the noise.
Every other gap to ours in the table is shown.

From 1 December the people in these recordings are split in two (`boards/svq.py split`). Half
the speakers of each condition are the test, and the other half are the gate that decides the
trials, so no person is in both. The test is the part of the sample above that the test speakers
said, about 750 clips from 15 English or 6 Russian speakers. A model's final claim is measured
on it:

| Background speech, the test speakers | Clips | Speakers | Ours | FluidVoice Pro | FluidVoice Mini | Apple |
|---|---:|---:|---:|---:|---:|---:|
| English, word errors | 730 | 15 | 13.8% [10.5, 17.9] | 10.9% | 12.7% ~ | 27.9% |
| English, bad takes | 730 | 15 | 18.2% [12.7, 24.4] | 16.2% ~ | 18.9% ~ | 33.4% |
| English, inserted words | 730 | 15 | 3.8% [1.6, 6.6] | 1.6% | 1.8% ~ | 14.9% |
| Russian, word errors | 761 | 6 | 20.4% [15.7, 27.0] | 16.6% |  |  |
| Russian, bad takes | 761 | 6 | 29.3% [23.2, 37.3] | 24.2% |  |  |
| Russian, inserted words | 761 | 6 | 8.2% [5.2, 12.4] | 4.9% |  |  |

- **Pro's lead holds on the test speakers.** It is 2.9 points in English and 3.8 in Russian,
  and both are shown.
- **Mini's lead is not shown there.** It is 1.2 points in English, with a margin from 4.2
  points ahead to 1.3 points behind.
- **People differ more than conditions do.** Our own score is 13.8% on the 15 test speakers and
  16.7% on all 30. That is why the margin is drawn by speaker.
- **Six Russian speakers can show a large gap and nothing finer.**

The shipped model on all four conditions. Background speech is every clip, and the other
three are a fixed random sample of 1,500 clips each.

| Condition | English | English, inserted | Russian | Russian, inserted |
|---|---:|---:|---:|---:|
| Clean | 7.9% | 0.9% | 13.9% | 3.6% |
| Background speech | 16.6% | 6.6% | 18.3% | 6.6% |
| Media noise | 9.2% | 1.2% | 24.7% | 13.7% |
| Traffic noise | 15.0% | 1.9% | 22.2% | 7.3% |

- **In English nearly the whole gap to FluidVoice is the other voice.** On the same 1,500 clips we
  write 6.8 extra words per 100 and Pro writes 1.5. Wrong and lost words are close:
  9.8 per 100 for us, 9.2 for Pro and 10.4 for Mini. It is the same failure as the voice in
  your pauses on layer 1, now on real recordings.
- **In Russian Pro leads by less,** 15.3% against 17.7%. Our worst Russian condition is not
  background speech but media noise, at 24.7% with 13.7 extra words per 100. Clean Russian is
  13.9%, far above FLEURS, so these questions are hard for the model before any noise.
- **Apple is the weakest here too,** at 31.4% in English with 17.6 extra words per 100.
- **FluidVoice's two published numbers reproduce, and the 14.3% is not the model we ship.**
  Their page gives 10.9% for Mini and 14.3% for Parakeet Ultra on "28,004 phone recordings".
  That count is all English clips in all four conditions. The numbers are for the 7,027
  background-speech clips, scored with Whisper's English normalizer as the Open ASR
  Leaderboard does. Scored that way on the 1,500 sample, our run of Mini's files gives
  10.9%, and Ultra's published weights at full precision give 14.5%, 0.2 points from
  their figure. The 4-bit file we ship gives 16.0% on the same clips and 15.8% on all 7,027,
  so shipping at 4 bits costs about 1.5 points here, most of it extra words. With our own
  normalization the gap on the sample is 1.45 points, with a margin of 0.4 to 2.8 drawn by
  speaker, so it is shown. On the 15 test speakers alone it is 1.2 points and inside the noise. Over all four
  conditions the shipped model scores 11.5%, which is how we know the 28,004 clips were not
  what was scored. On FLEURS the 4-bit file loses nothing, so clean tests hide this cost.

## What we train, ranked by evidence

1. **A clean teacher and a noisy student, with the mix the test asks for.** The
   teacher hears you alone. The student hears you with the crowd and must write
   the same text. It is the method FluidVoice used, and it took one voice from
   19.7% to 12.5%. Published results change our mix in four ways:
   - One to eight far voices, at 0 to 20 dB under the speaker and mostly at 0 to
     10 dB. A model trained at one fixed level of 10 dB scored 18% at 5 dB and
     50% at 1 dB.
   - Voices that start before the speaker and go on after. A trailing voice was
     the largest source of inserted words in the published test and in ours.
   - Voices in the other language, because that is what flips the alphabet.
   - Noise recorded in real places, added to the voices.
2. **Empty labels.** About 1% to 2% of training clips hold only far voices or
   place noise, and their label is empty. Other teams do it for noise, and it cut
   invented text by more than 80% in one study. Nobody has published it for
   background voices, so our trial measures it.
3. **Keep the cue that tells near from far.** The model can only tell you from the
   crowd by loudness and room echo. Anything in the app that evens those out works
   against it. See the release note below.
4. **Later, only if the test still shows a gap.** A published method uses the
   first second of your own voice in the take as a cue, with no setup by the
   user. It cut errors from a trailing voice from 38.7% to 13.3%, and it needs a
   small extra network. Apple's Voice Isolation is free to test in a cafe, and
   only the person at the Mac can turn it on.

A larger model file is not the fix either. The 8-bit file (740 MB against 486 MB)
and the full-precision weights make 0.5 to 2.5 points fewer errors against four
voices, and they change nothing where a voice talks in your pauses: 63% to 85%
bad takes against 66% to 91%. The numbers are in
`boards/results/crowd-quantization.json`.

We do not add a noise remover in front of the model. It made word errors worse in
every published test on models of this strength.

## Data we add, all cleared for training

| For | Sets | Size |
|---|---|---|
| Voices behind you | Distant microphones of AMI, ICSI, DiPCo and NOTSOFAR-1, the speech part of MUSAN, and our own training clips played through recorded rooms | 266 hours of far recordings, which hold 168 hours of distinct speech, because DiPCo and NOTSOFAR-1 record each conversation with several devices. MUSAN adds 60 hours of close speech |
| Places | RealMAN (31 indoor, outdoor and transport scenes), EigenScape, the crowd classes of FSD50K, MUSAN noise | 161 hours, and 1,273 crowd clips of FSD50K |
| Testing only | Google SVQ, EARS whispered speech, the leaderboard's noisy set | |

All of it is pinned in `train/fetch`, and [train/fetch/README.md](train/fetch/README.md) says
which folder is the place noise and which is the pool of far voices.

## The money

Nothing here raises the cap. It changes the order.

- **Free, before renting:** the test (done), SVQ on this Mac, the recordings in
  real places, and the Voice Isolation test.
- **The noise trial becomes the crowd trial, and it runs first.** One run costs
  about 4 USD. So we run three, about 12 USD in all: the mix we had, the new mix,
  and the new mix with empty labels. The cheapest runs in the plan settle its most
  important question.
- **A fifth of the main run's money is held back** for a second crowd round on
  whatever condition is still worst.

## The pass rule for the crowd trial

- Where a voice talks before or after you, at most 13% bad takes and at most 3.5
  of the other person's words per 100 of yours, in both languages. Those are
  Fluid Speech Pro's worst numbers there. Ours today are 51% to 91% and 15 to 34.
- Under 5 words a minute when you say nothing and four people talk.
- Fewer errors than FluidVoice Pro and Mini against one voice, and fewer than our
  model today against four and eight.
- Clean, quiet and whispered speech are not worse.

Every model we train later runs the whole test, and it does not ship if any
number is worse than the shipped model's.

## What 0.44.0 does in a crowd

0.44.0 shipped on 30 November with two level rules. Measured on the new cases:

| Rule | Effect in a crowd |
|---|---|
| Raise very quiet speech | No change where a voice talks before or after you. With only very quiet voices and you silent, words rise from 36.6 to 42.3 a minute in English. |
| Bring the stretches of a take to one level | It raises the other person's voice in your pauses. English bad takes go from 66% to 78% with a voice after you, and from 51% to 69% with a voice before you. |

Both rules stay until the crowd trial is measured. The trial is what removes the
other person's voice, and the test above shows whether the second rule still
costs anything once the model has learned that.
