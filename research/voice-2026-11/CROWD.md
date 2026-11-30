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
2. **Recorded and public. Next.** Google's SVQ set has 7,027 English and 2,984
   Russian clips that people recorded on their own phones with other speech
   playing in the room, under CC BY 4.0. FluidVoice publishes its numbers there:
   10.9% for its Mini and 14.3% for the model we ship. It is the number other
   people can check, and nobody has published Russian on it.
3. **Recorded through the app in real places. Needs 30 minutes of Mik.** He reads
   100 prompts in a cafe, an open office and a street. The recordings stay on this
   Mac, and only the scores leave it. This layer tells us whether layers 1 and 2
   predict real life. Whispered speech is tested the same way.

No public test scores dictation in a crowd. The one benchmark of dictation apps
was recorded in a quiet room, and Wispr Flow's noisy set is private. We publish
ours with its scripts.

## Where every model stands today

English word errors on layer 1. Mini is English only.

| Condition | Ours | FluidVoice Pro | FluidVoice Mini | Apple |
|---|---:|---:|---:|---:|
| One far voice, 5 dB under you | 10.4% | 6.9% | 7.8% | 20.5% |
| One near voice in another language | 21.1% | 13.1% | 10.3% | 24.0% |
| Four far voices, 10 dB under | 5.9% | 6.0% | 6.4% | 11.3% |
| Four far voices, 5 dB under | 8.2% | 7.7% | 9.1% | 17.6% |
| Four far voices, as loud as you | 21.8% | 18.7% | 22.5% | 37.1% |
| Eight far voices, 5 dB under | 10.0% | 9.4% | 10.1% | 18.8% |
| You say nothing, four voices behind | 53 words a minute | 30 | 35 | 23 |

Russian follows the same pattern, with ours at 8.0% to 29.3% and Pro at 8.3% to
27.5% across the conditions with four and eight voices.

- **FluidVoice is ahead only against one or two voices.** With four or more
  voices its models are no better than ours.
- **Nobody handles a real crowd.** When the voices behind are as loud as you,
  every model gets about a fifth of the words wrong, and a quarter to a half of
  the takes are bad.
- **Every model writes text when you say nothing.** That includes Apple's.
- **Our worst case is a voice in your pauses.** When a far person 15 dB quieter
  keeps talking for five seconds after you stop, our model writes 22 to 32 of
  their words per 100 of yours, and 66% to 91% of the takes are bad. The
  competitors are not measured on this case yet.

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

We do not add a noise remover in front of the model. It made word errors worse in
every published test on models of this strength.

## Data we add, all cleared for training

| For | Sets | Size |
|---|---|---|
| Voices behind you | Distant microphones of AMI, ICSI, DiPCo and NOTSOFAR-1, the speech part of MUSAN, and our own training clips played through recorded rooms | about 250 hours of recorded far speech |
| Places | RealMAN (31 indoor, outdoor and transport scenes), EigenScape, the crowd classes of FSD50K, MUSAN noise | about 160 hours |
| Testing only | Google SVQ, EARS whispered speech, the leaderboard's noisy set | |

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

- Bad takes fall by half where a voice talks before or after you.
- Under 5 words a minute when you say nothing and four people talk.
- Fewer errors than FluidVoice Pro and Mini against one voice, and fewer than our
  model today against four and eight.
- Clean, quiet and whispered speech are not worse.

Every model we train later runs the whole test, and it does not ship if any
number is worse than the shipped model's.

## What this means for 0.44.0

The release has two rules. Measured on the new cases:

| Rule | Effect in a crowd |
|---|---|
| Raise very quiet speech | No change where a voice talks before or after you. With only very quiet voices and you silent, words rise from 36.6 to 42.3 a minute in English. |
| Bring the stretches of a take to one level | Worse. It raises the other person's voice in your pauses. English bad takes go from 66% to 78% with a voice after you, and from 51% to 69% with a voice before you. |

The second rule's gain on mixed Russian and English was measured on clips joined
from recordings that differ by 16 dB. One person speaking two languages into one
microphone has no such gap, and on joined clips at one level the rule changes
nothing. So I recommend shipping the first rule alone and leaving two languages
in one take to training.
