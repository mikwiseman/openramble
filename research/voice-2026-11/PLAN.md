# OpenRamble voice: the plan

Revised on 30 November 2026, after everything below was checked again. The method
and every measurement are in [TRAINING.md](TRAINING.md). The server commands are in
[RUNBOOK.md](RUNBOOK.md). How we measure and train for crowded, noisy places is in
[CROWD.md](CROWD.md).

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

| Area | State on 30 November |
|---|---|
| Shipped | Mac 0.43.0 and Windows and Linux 0.43.0, on 23 November. The site and the update feed show 0.43.0, and the checks on `main` pass. |
| Built, not shipped | Two level rules in pull request 123, held as a draft. Raising very quiet speech takes quiet English from 13.5% to 9.0% errors, with no clean clip changed. Levelling the stretches of a take takes ten minutes of alternating Russian and English from 17.6% to 7.5%, and it makes a crowd worse, so it waits for Mik's decision. |
| The crowd test | Built: 2,200 clips in 11 conditions, with our model, FluidVoice's two models and Apple's measured on it. |
| Training | Every stage is written and rehearsed on this Mac at small scale: downloads (27,807 hours pinned file by file), labelling, the five trials, the combined run and the final stage. All 159 tests pass. Nothing has run on a graphics card yet. |
| Accounts | The Hugging Face token works. The Mozilla account exists. Hyperstack was open with a balance of 0 USD on 25 November, and its billing profile was not finished. |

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

1. **Ship 0.44.0.** The pull request is open and its checks pass. Mik decides
   whether it ships with both level rules or with the quiet rule alone.
2. **Finish the crowd test for free.** Measure every model on Google's recorded
   set, and record 100 prompts through the app in a cafe, an office and a street.
3. **Rent the server for the first two days.** Part 1 measures the card in one hour.
   Part 2 runs the five trials, and each ends with pass or fail against its own
   rule. The crowd trial runs first, in three versions. Both parts run back to back
   on one machine and cost 40 to 105 USD.

## The order after that

| # | Step | Cost | Time | Done when |
|---|---|---:|---|---|
| 1 | Ship 0.44.0, and finish the crowd test | 0 | this week | 0.44.0 is released, and every model has its numbers on recorded crowd speech |
| 2 | Parts 1 and 2: the card and five trials, the crowd trial first | 40 to 105 USD | 2 days | Each trial has pass or fail |
| 3 | Part 3: label the audio and train the combined run | 260 to 450 USD | 2 weeks | Better than our model after one pass, then 1.5 passes |
| 4 | Part 4: final stage, publish the model, ship it in the app | 15 to 25 USD | 3 days | The four results hold |
| 5 | Recognize while speaking | 0 | Mac work | The words arrive within 150 ms at the median for a take of any length. It starts when trial 5 shows that cut pieces lose nothing. |
| 6 | The phone model | up to 250 USD | after step 4 | It beats FluidVoice Mini in English and Whisper small in Russian and Hebrew, in 250 MB or less |
| 7 | Our engine on the Mac's graphics chip | 0 | later | Only when a smaller model file needs it. People would not feel this step alone. |

The cap is 1,225 USD. The likely total through step 4 is 300 to 600 USD. Each part
has a stop rule, and the server's balance is paid in advance, so the balance is a
hard limit.

## What Mik does

1. **0.44.0.** Choose: the quiet rule alone, which I recommend, or both rules.
2. **Thirty minutes of recordings.** Read 100 prompts through the app in a cafe, an
   open office and a street. I prepare the prompts and the scoring.
3. **Hyperstack.** Finish the billing profile and add 25 USD.
4. **One Hugging Face page.** Accept the terms of
   `ivrit-ai/crowd-recital-whisper-training`. It still answers 403.
5. **Say yes to part 1.** Nothing is rented before that.
6. **Decide one app change.** Long recordings treat speech quieter than about
   −74 dBFS as silence. Lowering that floor fixes them, from 80% to 4.6% English
   errors, and it changes the planner that the server shares. I recommend yes.
7. **Before part 3.** Download the Common Voice archives from the Mozilla Data
   Collective. `fetch.py manual` lists them.
8. **Later.** A name for the model and the account that publishes it.

## What is not proven yet

- **Speed and memory on the card.** Part 1 measures them in the first paid hour.
- **Four data sets have never been read from real files.** They are AMI, People's
  Speech, Russian LibriSpeech and the Knesset recordings. Their first run on the
  server is their first test.
- **Labels nobody has listened to.** The label rules are measured on test sets.
  The pages made by `train/label/review.py` let a person hear real training clips
  next to their labels. Listening found that 38% of the kept Russian hours had no
  punctuation, and the label rule now carries punctuation and capitals over to
  every kept label.

## What we will not build

- An agent that runs terminal commands by voice.
- Cloud models of any kind.
- A cleanup model that can reword you.
- Analytics.
