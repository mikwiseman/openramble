# Voice on the Mac: the plan to pass FluidVoice

First written on 25 November 2026 and revised the same day, after reading
FluidVoice's code and model files, our own earlier research, the public record of
how the leading models were trained, and current prices for rented graphics
servers. The notes behind every number are in [notes/](notes/). The training
program is in [TRAINING.md](TRAINING.md).

## The goal

Dictation in OpenRamble is measurably better than in FluidVoice, with our own
engine and our own speech model, in English, Russian and Hebrew first. "Better"
means four results that other people can check:

1. Our model is first among open models under 1 billion parameters on the Open
   ASR Leaderboard, which is English and is run by Hugging Face. The model to
   beat is Fluid Speech Pro at 6.06% average word errors.
2. Our model is the best model of many languages on the independent Russian
   board. Parakeet v3 scores 14.85% there and the best Russian-only model 7.19%.
3. The same model recognizes Hebrew as well as the separate Hebrew model we ship
   today, and writes English words in Latin letters.
4. On our own scorecard the app wins on the wait after key-up, on takes that mix
   languages, on noisy and quiet speech, and on long takes.

The Mac comes first. Windows, Linux and the iPhone get the same model file,
because our engine already runs there.

## What we learned

| Question | Answer | Source |
|---|---|---|
| What is FluidVoice's own model? | Fluid Speech Pro is Parakeet v3 with one small block added in front of the encoder, trained to copy Parakeet Ultra. Its decoder is Ultra's, unchanged. Ultra is the model we ship. | Their model file's `config.json` |
| How much better is it? | An independent run on the leaderboard gives 6.06% against 7.04% for Parakeet v3, with beam search. On the leaderboard's private sets the gain is 7.5%. Its gain in Russian equals Ultra's own, and on a Danish board it is worse than Ultra. | [notes/leaders.md](notes/leaders.md) |
| Where is it ahead of us? | English speech in noise. Their smaller model, Mini, halves the errors when a second voice is in the background. | [notes/leaders.md](notes/leaders.md) |
| How did they train? | They do not publish data or compute for Pro. For Mini they do: a teacher hears the clean clip, the student hears the same clip with noise, and the student must write the same text. The whole recipe ran on one RTX 5090 card. | [notes/leaders.md](notes/leaders.md) |
| What does our model get wrong? | When two languages share one piece of audio, it loses the quieter one. It loses Russian accuracy in short pieces. It drops a clause that is cut off at the end. English commas are right about 71% of the time. | [notes/our-research.md](notes/our-research.md), [train/STATUS.md](train/STATUS.md) |
| Is there a better teacher for Russian? | Yes. On this Mac, on four public Russian test sets, the model we ship averages 9.28% word errors and GigaAM-v3 from Sber, under the MIT license, averages 5.32%. | [TRAINING.md](TRAINING.md) |
| How does our model hold up in noise? | Its errors double to triple, and Russian loses more than English. With a second voice 5 dB under the speaker, errors reach about 20%. | [TRAINING.md](TRAINING.md) |
| What data may we train on? | About 19,500 hours of English, 754 hours of Russian with human transcripts plus about 20,000 hours to be labelled, and about 15,600 hours of Hebrew. Golos, GigaSpeech and SPGISpeech are out. | [notes/data-licenses.md](notes/data-licenses.md) |
| Can one model hold Hebrew? | Yes. The Hebrew model we ship is Parakeet v3 with 1,014 Hebrew pieces appended to the vocabulary, and both our engines already run it. | [notes/our-research.md](notes/our-research.md) |
| What does training cost? | One pass over 10,000 hours of audio costs 11 to 72 US dollars. Published gains of this kind came from 14 to 50 hours of one graphics card. | [notes/compute.md](notes/compute.md) |
| Can we turn a trained model into a file our engines run? | Yes. The pilot on this Mac loaded Ultra into a trainable model and wrote it back out, and all 703 parts of the file came out byte for byte the same as the file we ship. It then took real training steps and ran the trained weights in our engine. | [train/STATUS.md](train/STATUS.md) |

My first plan had three mistakes, and this revision corrects them. The 39% word
errors on mixed Russian and English was the figure before the app's new way of
cutting audio, and the shipped app gets 22%. Training with 8-bit weights does not
make the file smaller. FluidVoice's model is built from Ultra's parts, so the
distance between us in the model is small and is mostly noise in English.

## Where we stand on this Mac

The app's own journal holds 292 takes from 19 to 25 November 2026 on an M4 Pro.
`journal_wait.py` in this folder prints the table from the journal, which holds
timings and never words.

| Take length | Takes | Key-up until the app has the words, median | 95th percentile | Engine share, median |
|---|---:|---:|---:|---:|
| Under 10 s | 168 | 164 ms | 376 ms | 108 ms |
| 10 to 30 s | 91 | 267 ms | 535 ms | 198 ms |
| 30 to 90 s | 28 | 420 ms | 839 ms | 341 ms |
| 90 s and longer | 5 | 230 ms | 326 ms | 175 ms |
| All takes | 292 | 210 ms | 599 ms | 143 ms |

The wait grows with the length of the take up to 90 seconds, because 264 of the
292 takes were recognized only after key-up. The five longest takes waited less,
because their earlier pieces were recognized while Mik was still speaking.

## The plan

1. **One scoreboard for everything.**
   - What we do. We extend the scorecard with the sets that decide the four
     results above. They are the leaderboard's public English test sets, the
     Russian board's sets, the ivrit.ai Hebrew test sets, the FLEURS test of all
     26 languages, and our own dictation sets for mixed takes, cut pieces, noise
     and quiet speech. We measure Ultra on all of them first.
   - Done when one page shows, for every set, Ultra today, Fluid Speech Pro, and
     later each model we train.
   - What is open. Measuring Fluid Speech Pro ourselves on Russian and on our
     dictation sets needs their library built on this Mac, and the permission
     check refused that. Their public leaderboard numbers stand in until Mik
     allows it.

   - Two fixes found on the way that need no training. Both are small changes in
     the app, and each comes with a test first.
     - **Raise the level of quiet speech.** A quiet English clip gets 13.5% word
       errors, and the same clip with only its level raised gets 8.9%.
     - **Level each piece between pauses, and recognize it in its own pass.** On
       clips that join a Russian and an English utterance, the shipped model
       keeps 61% of the English words. It keeps 84% when the pieces are brought
       to one level, and 96% when each piece is recognized alone.

2. **Make the wait after key-up the same for every take.**
   - What we do. We recognize the take while the person is still speaking, and
     at key-up only the last second or two is left. The dictation panel shows the
     words as they settle.
   - A caution from our own research. Short pieces cost Russian 1.7 to 2.5 points
     and lose a clause that is cut off. So the design must keep long context
     where it can, and step 4 trains the model on cut pieces.
   - Done when the app has the words within 150 ms at the median and 350 ms at
     the 95th percentile for a take of any length, with no lost words and word
     errors within the scorecard's bound of the full pass.

3. **Run our own engine on Apple silicon.**
   - What we do. We give our engine a path on the graphics chip through Metal,
     and we keep the matrix unit path for the M4. Then one engine runs on every
     platform and gives the same words on every machine.
   - Done when our engine is at least as fast as transcribe.cpp warm and cold on
     the scorecard, uses no more memory, and stays within the scorecard's bound
     on all 1,422 FLEURS clips. Then transcribe.cpp leaves the Mac app.
   - A person will not feel this step alone, because both engines already answer
     in about 80 ms. We do it because a smaller model file in step 4 needs
     kernels that only our own engine can have.

4. **Train our own speech model from Parakeet Ultra.**
   - What we do. We add five things to Ultra, each proven alone in a small paid
     trial before one combined run. [TRAINING.md](TRAINING.md) gives the method,
     the data, the measure and the pass rule for each.
     - **Noise in every language.** The clean teacher and noisy student method
       that FluidVoice used for English only.
     - **Better Russian.** Russian audio labelled by GigaAM-v3.
     - **Hebrew in the same model.** The Hebrew pieces appended, trained
       together with the other languages so that English and Russian stay.
     - **Two languages in one take.** Training clips joined from utterances in
       different languages, with different loudness. The pilot showed that most
       of today's loss is a loudness gap between the languages, so the two app
       fixes in step 1 come first, and training covers what they leave.
     - **Cut pieces.** Training clips that end in the middle of a sentence, so
       that step 2 loses nothing.
   - After the combined run we tune for the leaderboard, and then we train a
     smaller file for slow computers and the iPhone.
   - Done when the four results in "The goal" hold and no scorecard gate got
     worse.

## The money

Nothing is rented before Mik says yes. The money is released in parts, and each
part has a rule that stops the spending.

| Part | Up to | What it buys | Stop rule |
|---|---:|---|---|
| 0 | 0 USD | The pilot on this Mac: load, train a few steps, export, run in our engine. Then the code that loads audio at scale and the scripts that label it, tested here at small scale. | If the round trip fails, nothing is rented. It has passed. |
| 1 | 25 USD | One to two hours on the rented card: real training speed, and Ultra measured on every scoreboard set. | If the measured speed makes the plan cost more than the cap, we cut the data first. |
| 2 | 150 USD | Five small trials, one for each thing in step 4. | Only the things that pass their rule go into the combined run. If none passes, we stop here. |
| 3 | 500 USD | Labelling the audio and the one combined run. | We stop if the model is not better than Ultra on the scoreboard after the first pass. |
| 4 | 300 USD | Leaderboard tuning and the smaller file. | We stop when a round of tuning gains less than 1%. |

The cap is 975 USD. The likely total is 400 to 700 USD, because the published
runs of this kind used far less than our estimate allows.

## What Mik has to do

- **A server account.** I recommend Hyperstack. It is a plain machine reached
  over SSH, its H100 card costs 2.50 USD an hour, and its balance is paid in
  advance, so the balance is a hard limit on spending. Mik opens the account,
  adds the money for the next part, and gives this session the access key.
- **A permission rule** that lets this session run commands on that one machine.
- **A Hugging Face token** with the terms accepted for the test sets that need
  them, which are the ivrit.ai Hebrew sets and the leaderboard's sets.
- **A yes or no** on building FluidVoice's library on this Mac for the
  head-to-head measurement.
- **A lawyer's word on GigaAM.** Sber publishes it under the MIT license, and
  Sber is under sanctions in the European Union, the United Kingdom and the
  United States. The license allows the use. Whether using Sber's free software
  is a problem for the company is not mine to judge. Without GigaAM the Russian
  gain is smaller, and the plan still holds.
- **Two short reads.** The ivrit.ai license for the Hebrew data, and one sentence
  in the Mozilla Data Collective terms for Common Voice. Both allow our use as I
  read them, and [TRAINING.md](TRAINING.md) says what to look at.
- **Later, a name** for the model and the account that publishes it.

## What the scoreboard decides

- **A cleanup model.** Clean Verbatim stays a set of rules unless the scoreboard
  shows that FluidVoice's cleanup loses fewer words. FluidVoice also trained a
  small add-on that makes the speech model itself write clean text, and we can
  train the same kind of add-on if rules fall behind.
- **Written forms.** If numbers, dates and money come out wrong, the model learns
  them in step 4, and rules cover only what the model cannot.
- **Learning from corrections.** FluidVoice learns spellings from the edits you
  type after a paste. We measure taught words first and add learning only if we
  lose there.

## What we will not build

- An agent that runs terminal commands by voice.
- Cloud models of any kind.
- A cleanup model that can reword you.
- Analytics.

## Order

The scoreboard and the pilot come first and cost nothing. Steps 2 and 3 are app
and engine work and can run in their own sessions at any time. Step 4 starts with
part 1 of the money as soon as Mik has opened the account.
