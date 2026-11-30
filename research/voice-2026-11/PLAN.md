# OpenRamble voice: the plan

Revised on 30 November 2026, after everything below was checked again. The method
and every measurement are in [TRAINING.md](TRAINING.md). The server commands are in
[RUNBOOK.md](RUNBOOK.md).

## The goal

Dictation in OpenRamble is measurably better than in FluidVoice, with our own speech
model, in English, Russian and Hebrew. Other people can check these four results:

1. **English.** First among open models under 1 billion parameters on the Open ASR
   Leaderboard. The bar is 5.65% word errors, and FluidVoice's model has 6.06%.
2. **Russian.** At least 25% fewer errors than the model we ship, on the public
   Russian sets.
3. **Hebrew.** In the same model, within 10% of the separate Hebrew model we ship.
4. **Our scoreboard.** Fewer errors on takes that mix languages, on noisy speech and
   on quiet speech, and the same short wait after key-up for a take of any length.

## Where we stand

| Area | State on 30 November |
|---|---|
| Shipped | Mac 0.43.0 and Windows and Linux 0.43.0, on 23 November. The site and the update feed show 0.43.0, and the checks on `main` pass. |
| Built, not shipped | Two level fixes on branch `fix/level-quiet-and-mixed`. Word errors on the mixed Russian and English hour fall from 17.6% to 7.5%, and on quiet English from 13.5% to 9.0%. None of the 1,422 clean test clips changed. |
| Training | Every stage is written and rehearsed on this Mac at small scale: downloads (27,807 hours pinned file by file), labelling, the five trials, the combined run and the final stage. All 159 tests pass. Nothing has run on a graphics card yet. |
| Accounts | The Hugging Face token works. The Mozilla account exists. Hyperstack was open with a balance of 0 USD on 25 November, and its billing profile was not finished. |

## What the measurements changed

- **FluidVoice's lead is one thing.** Its model equals ours on clean speech, 4.85%
  against 4.84% in English. It wins with a second voice in the background, 12.5%
  against 19.7%. So the noise trial is the one that passes FluidVoice.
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

1. **Ship the level fixes as 0.44.0.** It costs nothing and is ready now. It needs a
   pull request, green checks and a release for Mac, Windows and Linux.
2. **Rent the server for the first two days.** Part 1 measures the card in one hour.
   Part 2 runs the five trials, and each ends with pass or fail against its own
   rule. Both run back to back on one machine and cost 30 to 95 USD.

## The order after that

| # | Step | Cost | Time | Done when |
|---|---|---:|---|---|
| 1 | Ship the level fixes | 0 | this week | 0.44.0 is released |
| 2 | Parts 1 and 2: the card and five trials | 30 to 95 USD | 2 days | Each trial has pass or fail |
| 3 | Part 3: label the audio and train the combined run | 260 to 450 USD | 2 weeks | Better than our model after one pass, then 1.5 passes |
| 4 | Part 4: final stage, publish the model, ship it in the app | 15 to 25 USD | 3 days | The four results hold |
| 5 | Recognize while speaking | 0 | Mac work | The words arrive within 150 ms at the median for a take of any length. It starts when trial 5 shows that cut pieces lose nothing. |
| 6 | The phone model | up to 250 USD | after step 4 | It beats FluidVoice Mini in English and Whisper small in Russian and Hebrew, in 250 MB or less |
| 7 | Our engine on the Mac's graphics chip | 0 | later | Only when a smaller model file needs it. People would not feel this step alone. |

The cap is 1,225 USD. The likely total through step 4 is 300 to 600 USD. Each part
has a stop rule, and the server's balance is paid in advance, so the balance is a
hard limit.

## What Mik does

1. **Hyperstack.** Finish the billing profile and add 25 USD.
2. **One Hugging Face page.** Accept the terms of
   `ivrit-ai/crowd-recital-whisper-training`. It still answers 403.
3. **Say yes to part 1.** Nothing is rented before that.
4. **Decide one app change.** Long recordings treat speech quieter than about
   −74 dBFS as silence. Lowering that floor fixes them, from 80% to 4.6% English
   errors, and it changes the planner that the server shares. I recommend yes.
5. **Before part 3.** Download the Common Voice archives from the Mozilla Data
   Collective. `fetch.py manual` lists them.
6. **Later.** A name for the model and the account that publishes it.

## What is not proven yet

- **Speed and memory on the card.** Part 1 measures them in the first paid hour.
- **Four data sets have never been read from real files.** They are AMI, People's
  Speech, Russian LibriSpeech and the Knesset recordings. Their first run on the
  server is their first test.
- **Russian punctuation.** Of the Russian labels we keep, 38% have no punctuation.
  Trial 2 measures whether that hurts.

## What we will not build

- An agent that runs terminal commands by voice.
- Cloud models of any kind.
- A cleanup model that can reword you.
- Analytics.
