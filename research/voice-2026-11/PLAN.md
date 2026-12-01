# OpenRamble voice training plan archive

> The [interactive voice plan](voice-plan.html) and [current brief](BRIEF.md) define the competitive targets. This page preserves the earlier training sequence and its estimates as of 1 December 2026.

Revised on 1 December 2026, after an audit of how we measure. The audit and the
rules for every measure are in [EVAL.md](EVAL.md), and it comes first: no stage is
paid for before the stage under it has shown its result. The method and every
measurement are in [TRAINING.md](TRAINING.md). The server commands are in
[RUNBOOK.md](RUNBOOK.md). How we measure and train for crowded, noisy places is in
[CROWD.md](CROWD.md). The next build of the app is in [NEXT.md](NEXT.md).

## The goal

Dictation in OpenRamble is measurably better than in FluidVoice, with our own speech
model, in English, Russian and Hebrew. Other people can check these five results:

1. **English.** First among open models under 1 billion parameters on the Open ASR
   Leaderboard. The bar is 5.65% word errors, and FluidVoice's model has 6.06%.
2. **Russian.** At least 25% fewer errors than the model we ship, on the public
   Russian sets.
3. **Hebrew.** In the same model, within 10% of the separate Hebrew model we ship.
4. **A crowd.** With other people talking around the speaker, fewer errors than
   every other on-device model, none of their words in the text, and no text when
   the speaker says nothing. [CROWD.md](CROWD.md) has the test and the pass rule.
5. **Our scoreboard.** Fewer errors on takes that mix languages and on quiet
   speech, and the same short wait after key-up for a take of any length.

## Where we stand

| Area | State on 1 December |
|---|---|
| Shipped | 0.45.0 on Mac, Windows and Linux, on 30 November. It has both level rules from 0.44.0, the cleanup of hedges and repeated starts, written e-mail addresses and links, and the microphone read at every take. |
| The dictation board | 54% of our drafts need no edit on the board's 151 public clips. The best open English model with our rules scores 62%, and the cloud leaders 83%. |
| The crowd test | Built: 2,200 clips in 11 conditions, and Google's recorded questions, with our model, FluidVoice's two models, TheStage's Whisper and Apple's measured. |
| Training | Every stage is written and rehearsed on this Mac at small scale. Nothing has run on a graphics card yet. |
| How we measure | Not ready. The audit of 1 December found that several pass rules could not be judged, that English had no trial, and that nothing checked the file we ship. [EVAL.md](EVAL.md) lists what is being built. |
| Accounts | Hyperstack has 25 USD since 1 December, and Mik approved the first run. The Hugging Face token reads every set but one, which needs one setting on the token. |

## What the measurements changed

- **FluidVoice's lead is one thing.** Its model equals ours on clean speech, 4.85%
  against 4.84% in English. It wins with one or two voices in the background,
  12.5% against 19.7%. With four or more voices it is no better than ours.
- **Nobody handles a crowd.** With voices behind as loud as the speaker, every
  model gets a fifth of the words wrong. Every model also writes text when the
  speaker says nothing. Our worst case is another person talking in the
  speaker's pauses.
- **Russian is the surest gain.** The Russian teacher makes 5.56% errors where our
  model makes 10.45%.
- **Mixed languages needed no training for most of the gain.** The level fix
  recovered it in the app.
- **Hebrew is the riskiest part.** The best Hebrew teacher makes 16.8% errors itself,
  so its labels are noisy.
- **English 5.65% is the hardest result.** It needs conversational speech and beam
  search. For the leaderboard, beam search runs in the training framework, so our
  engine needs no change for that result.

## The next big step

1. **Finish stage 0 on this Mac, for free.** Margins on every measure, the English
   trial, the larger crowd test, the guard for the other languages, the gate for the
   file we ship, and four data sets read from real files.
2. **Stage 1 on the card, about 5 USD.** The card must write the same text as our
   engine. Then every trial runs at 1/100 scale, from the first step to a file our
   engine runs. This is the first paid result.
3. **Stage 2, the six trials.** Each ends with pass, fail or not shown against its own
   rule, and the crowd trial runs twice to show the noise between two runs.

## The order after that

| # | Step | Cost | Time | Done when |
|---|---|---:|---|---|
| 1 | Stage 0: finish how we measure, on this Mac | 0 | this week | Every item of [EVAL.md](EVAL.md)'s last table is built |
| 2 | Stages 1 and 2: the card, then six trials, the crowd trial first | 50 to 120 USD | 2 days | The card matches our engine, the whole chain ran at small scale, and each trial has its verdict |
| 3 | Part 3: label the audio and train the combined run | 260 to 450 USD | 2 weeks | Better than our model after one pass, then 1.5 passes |
| 4 | Part 4: final stage, publish the model, ship it in the app | 15 to 25 USD | 3 days | The four results hold |
| 5 | Recognize while speaking | 0 | Mac work | The words arrive within 150 ms at the median for a take of any length. It starts when trial 5 shows that cut pieces lose nothing. |
| 6 | The phone model | up to 250 USD | after step 4 | It beats FluidVoice Mini in English and Whisper small in Russian and Hebrew, in 250 MB or less |
| 7 | Our engine on the Mac's graphics chip | 0 | later | Only when a smaller model file needs it. People would not feel this step alone. |

The cap is 1,225 USD. The likely total through step 4 is 300 to 600 USD. Each part
has a stop rule, and the server's balance is paid in advance, so the balance is a
hard limit.

## What Mik does

1. **One setting on the Hugging Face token.** Tick "Read access to contents of all
   public gated repos you can access". The terms of the Hebrew set are accepted, and
   the token still cannot read it.
2. **A Hyperstack API key,** saved to `~/.openramble/hyperstack.key`. With it the
   machine is rented and deleted from this Mac by `train/server/hyperstack.py`.
3. **Listen to the two label pages** and give the two counts from each.
4. **Thirty minutes of recordings.** Read 100 prompts through the app in a cafe, an
   open office and a street, with `boards/places.py`.
5. **Decide one app change.** Long recordings treat speech quieter than about
   −74 dBFS as silence. Lowering that floor fixes them, from 80% to 4.6% English
   errors, and it changes the planner that the server shares. I recommend yes.
6. **Before part 3.** Download the Common Voice archives from the Mozilla Data
   Collective. `fetch.py manual` lists them.
7. **Later.** A name for the model and the account that publishes it.

## What is not proven yet

[EVAL.md](EVAL.md) has the full list. In short:

- **How we measure.** Margins, the English trial, the larger crowd test and the gate
  for the file we ship are being built.
- **Speed and memory on the card.** Stage 1 measures them in the first paid hour.
- **Four data sets have never been read from real files.** They are AMI, People's
  Speech, Russian LibriSpeech and the Knesset recordings.
- **Labels nobody has listened to.** The pages made by `train/label/review.py` let a
  person hear real training clips next to their labels.

## What we will not build

- An agent that runs terminal commands by voice.
- Cloud models of any kind.
- A cleanup model that can reword you.
- Analytics.
