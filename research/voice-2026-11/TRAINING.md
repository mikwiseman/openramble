# Training our own speech model

This file is step 4 of [PLAN.md](PLAN.md) in full. It says what the model must
gain, how each gain is trained, what each trial costs, and which measured result
lets the next part of the money be spent. Sources for the numbers are in
[notes/](notes/).

## The starting point

We start from Parakeet Ultra, the model the app ships.

- Moondream publishes Ultra under CC BY 4.0 at revision `73175eb7` of
  `moondream/parakeet-ultra`. Ultra is NVIDIA's `parakeet-tdt-0.6b-v3` trained
  further. A model we derive from it must credit both and can be published under
  CC BY 4.0.
- Ultra has 24 Conformer blocks in the encoder (605 million values), a small
  prediction network (12 million), a joint network (6 million), and a small
  voice-activity head (213,377 values) that we leave untouched.
- The vocabulary has 8,192 pieces. They cover Latin, Cyrillic and Greek letters.
  There are no Hebrew or Arabic letters, no "ё", and no quotation marks,
  parentheses or long dash.

The pilot on this Mac proved the path from weights to a shipped file before any
money is spent:

- Ultra loads into a trainable model of the v3 shape. 723 of 725 parts load. The
  two that do not are fixed tables of the audio front end, which are computed and
  never trained.
- Writing the weights back out and converting them gives a file in which all 703
  parts are byte for byte the same as the file the app ships.
- That file gives the same text as the shipped file on all 200 test clips in our
  engine.
- The trainable model and our engine give the same words on 200 of 200 clips when
  both use the full-precision weights. So word errors measured on a rented server
  are our engine's word errors.
- Real training steps ran on this Mac on the whole model, the loss fell, and the
  weights after training were exported and ran in our engine.

The pilot's own report, with every number and every problem it met, is
[train/STATUS.md](train/STATUS.md).

## What the model must gain

| Gain | Today | Measured on | Rule for the final model |
|---|---|---|---|
| English leaderboard | On version 1.16.3 of 25 November, TheStageAI's thewhisper-large-v3-turbo leads open models under 1B at 5.65%, and Fluid Speech Pro scores 6.06%. Ultra is not listed. | The Open ASR Leaderboard's sets, run by its maintainers | Below 5.65% |
| Russian | Ultra averages 9.28% on the Russian board's four public sets, and GigaAM-v3 averages 5.32%, both measured on this Mac. | The board's four public sets, and FLEURS Russian | At least 25% fewer errors than Ultra on the public sets |
| Hebrew in the same model | Ultra cannot write Hebrew. The separate Hebrew model scores 6.1% and 8.8% on ivrit.ai's two test sets, by its author's figures. | ivrit.ai's test sets and FLEURS Hebrew | Within 10% of the separate Hebrew model's errors, with English words in Latin letters |
| Two languages in one take | On alternating Russian and English the app keeps all the Russian and 67% of the English words. | Joined clips and the mixed files of the scorecard | At least 95% of the words of both languages kept |
| Noise | Ultra's errors double to triple in noise, and Russian loses more than English. FluidVoice leads here in English. | The leaderboard's noisy set, and FLEURS with noise added at fixed levels | At least 15% fewer errors than Ultra in noise, in English and in Russian |
| Cut pieces | Russian is 1.7 to 2.5 points worse in 20-second pieces, and a clause cut at the end is dropped. | Clips cut in the middle of a sentence | Half as many lost clauses, and a Russian penalty of at most 0.5 points |
| Nothing gets worse | | FLEURS in all 25 languages, the clips with no speech, Mik's private English clips | No language more than 0.25 points worse, no invented words, no wrong alphabet |
| Low resources | The shipped file is 486 MB. FluidVoice's Mini is 242 MB and scores 4.54% on eight English sets, by FluidVoice's own figure. | File size, peak memory, and speed on an Intel Mac, an 8 GB Mac and the iPhone, with the same test sets as above | A small file of about 250 MB that beats Ultra on every set above, and a full file that beats Fluid Speech Pro |

## The order: the full model first

The full model comes first, and the small file comes after it, because the small
file is trained from the full model. The full model must beat Fluid Speech Pro
in every language we ship. Where each language stands:

- **English.** FluidVoice leads, mostly in noise. The noise training and the best
  English teacher close it, and the leaderboard is the judge.
- **Russian.** Fluid Speech Pro gains no more over v3 than Ultra does, and
  GigaAM-v3 shows large room above both, so better Russian labels decide it.
- **Hebrew.** Fluid Speech Pro has no Hebrew, so adding Hebrew wins it.
- **The other 22 languages.** Fluid Speech Pro is close to Ultra, and worse than
  Ultra in Danish. Replaying them with noise in every batch keeps us level or
  ahead.

Fluid Speech Pro is measured on every set of the scoreboard in our own
training framework, because its weights are published under CC BY 4.0.

## Better data, not more data

Every controlled comparison found for [notes/data-and-teachers.md](notes/data-and-teachers.md)
says the same thing. A cleaned or chosen 2% to 50% of the hours matched or beat
the whole set. For example, 100 hours kept by three models agreeing matched
7,500 hours, and NVIDIA trained a model of our size on 47% of Granary-v2's hours
and got 4.67% against 4.91%. So we label about 15,000 hours and train on the
half that the teachers agree on.

| Language | Labels | Check | Hours trained |
|---|---|---|---|
| English, read speech | NVIDIA's Granary-v2 labels, `high_quality` part, which cost nothing | NVIDIA's own filter | the cleared sets |
| English, conversations and noise | Qwen3-ASR 1.7B (Apache-2.0), 3.75% on English FLEURS against Ultra's 4.84%, with the best punctuation | TheStage's thewhisper-large-v3-turbo. Where the two agree within 5%, 62% of clips are kept and their labels have 2.42% errors. It also drops the clips where Qwen3-ASR wrote a second speaker's words | People's Speech, YODAS, AMI, ICSI |
| Russian | GigaAM-v3, words from the plain variant and the written form from the e2e variant | The e2e variant must agree within 5% of the words. On the four board sets this keeps 72% of clips with 3.34% label errors, and a check by Whisper large-v3-turbo kept 56% with 3.14%, dropping the hard clips. On real YouTube audio it keeps 58% of the hours | about 4,600 kept of 8,000 labelled, plus the 754 human hours, weighted toward clips Ultra gets wrong |
| Hebrew | ivrit.ai's Whisper turbo, 16.8% on Hebrew FLEURS against 20.6% for our shipped Hebrew Parakeet | Our shipped Hebrew Parakeet. It was trained on ivrit.ai's labels, so the two share mistakes. On FLEURS it keeps 96% of clips, and their labels still have 15.3% errors | 3,000 to 5,000 plus 350 human hours, with the human hours weighted up because the machine labels are noisy |
| The other 22 languages | Granary-v2 labels | | replay only, to keep them level |

The check model only decides which clips to keep, and it never votes on the
words. When one teacher is far better than the others, voting made labels
worse in the published tests.

## The phone model

A third model is made for the iPhone, and it must beat every model in its class:
models that run locally on a phone, in about 250 MB or less of memory, on the
processor, because iOS does not let an app use the graphics chip in the
background.

- **The class it must beat.** Apple's own on-device recognition
  (SpeechAnalyzer), FluidVoice's Mini (242 MB) and Pico (154 MB), Moonshine,
  Whisper base and small, NVIDIA's Parakeet of 110 million parameters, and
  Canary 180M Flash.
- **Two ways to make it, chosen by measurement.**
  - The full model at 2 to 4 bits per weight, as FluidVoice made Mini. The
    file is small, but the phone still computes 600 million parameters per
    second of speech.
  - A smaller model of about 100 to 150 million parameters, taught by the full
    model. It is faster and uses less battery, and it is harder to make as
    accurate.
- **How it is judged.** Word errors in English, Russian and Hebrew, peak memory,
  seconds of waiting per minute of speech, and battery, measured on a real
  iPhone with our engine.
- **When.** After the full model, which is its teacher. The class is measured
  now, so the target is known before training starts.

## The teachers

The best teacher for each language was chosen by measurement on this Mac, with
every open model that we may train on, and the results are in
[teachers/README.md](teachers/README.md). One teacher writes the words, and a
model of another family decides whether the clip is kept, as the table above
says. A second model from the same family agrees on the same mistakes, so it
removes few wrong labels. Labelling costs about 5 to 8 USD per 1,000 hours on an
H100, so 15,000 hours cost about 100 to 150 USD with overhead.

| Model | English FLEURS | Russian, 4 board sets | Second voice 5 dB under, English | Second voice, Russian |
|---|---:|---:|---:|---:|
| Ultra, the file we ship | 4.84 | 10.45 | 19.74 | 19.13 |
| Fluid Speech Pro, greedy | 4.85 | 10.17 | 12.49 | 15.57 |
| Qwen3-ASR 1.7B | 3.75 | | | |
| GigaAM-v3 RNNT | | 5.56 | | |

Fluid Speech Pro equals Ultra on clean speech, and its whole lead is speech
with a second voice in the background. That lead is the target of the first
trial below.

The phone-class rivals, measured on this Mac's processor:

| Model | English | Russian | Hebrew | Seconds per hour of audio |
|---|---:|---:|---:|---:|
| Ultra Q4_K_M | 4.84 | 4.91 | | 129 |
| FluidVoice Mini | 5.38 | | | 85 |
| Whisper small | 6.96 | 10.94 | 44.53 | 255 |
| Apple SpeechTranscriber | 8.05 | | | 61 |
| Parakeet TDT-CTC 110M | 8.60 | | | 26 |

The phone model must beat Mini in English, including its 11.27% with a second
voice, which is the best of every model measured, and Whisper small in Russian
and Hebrew.

The private clips are tested on this Mac only. They are never uploaded, because
our rule is that private recordings do not leave the Mac that holds them.

## What we measured on this Mac on 25 November

Both measurements use the model file the app ships, through the app's own
recognition path, and the scorecard's scoring. The scripts are in
[boards/](boards/) and the results in [boards/results/](boards/results/).

**Russian.** 600 clips from the test part of each public set of the Russian
board. GigaAM-v3 ran in our fork of transcribe.cpp from the files our upstream
publishes.

| Set | Ultra, shipped | GigaAM-v3 | GigaAM-v3 with punctuation |
|---|---:|---:|---:|
| Russian LibriSpeech | 11.12% | 4.48% | 6.69% |
| Golos Farfield | 6.75% | 4.00% | 6.45% |
| Golos Crowd | 4.10% | 2.35% | 14.15% |
| SOVA devices | 15.16% | 10.45% | 13.61% |

Ultra makes 1.5 to 2.5 times the errors of GigaAM-v3, and Ultra is no better
here than the board's figures for Parakeet v3. The variant with punctuation
scores worse because it writes numbers as digits, and the references spell them
out. So the plain variant is the teacher for words.

**Noise.** The 100 English and 100 Russian frozen FLEURS clips, with a
condition added by `boards/noise_conditions.py`. The noise is synthetic, so the
table shows where the model weakens and is not a claim about real rooms.

| Condition | English | Russian |
|---|---:|---:|
| Clean | 4.82% | 5.31% |
| Pink noise, 10 dB under the speech | 6.31% | 8.13% |
| Pink noise, 5 dB under | 7.62% | 12.17% |
| Pink noise, as loud as the speech | 13.99% | 23.06% |
| A second voice, 10 dB under | 5.71% | 7.65% |
| A second voice, 5 dB under | 19.97% | 19.18% |
| Room echo, 0.6 s | 6.36% | 8.13% |
| The clip 30 dB quieter | 13.47% | 6.22% |
| The quieter clip with its level raised back | 8.93% | 6.00% |

Errors double to triple in noise, and Russian loses more than English. A second
voice 5 dB under the speaker raises errors to about 20% in both languages.

The last two rows show a fault that needs no training. A quiet English clip gets
13.47% errors, and the same quiet clip with only its level raised gets 8.93%. So
the model is sensitive to the level of its input, and raising the level of a
quiet take before recognition removes a third of those errors. The rest comes
from the rounding of a quiet 16-bit file, which a live microphone does not have.
The fix belongs in the app, with a test first.

## The five things we train

Each one is proven alone in a small trial before the combined run. A trial trains
for a few hours on a few hundred hours of audio. Every trial also replays speech
in all 25 languages, because published fine-tunes on one language made the other
languages worse.

### 1. Noise and crowds in every language

[CROWD.md](CROWD.md) replaces the mix and the pass rule below
with the ones the crowd test asks for: one to eight far voices at 0 to 20 dB,
voices before and after the speaker, voices in the other language, noise recorded
in real places, and clips with only background voices and an empty label.

- **Method.** A fixed copy of Ultra hears the clean clip and writes the text. The
  model being trained hears the same clip with noise, room echo, a second quiet
  voice, a lower level or a narrower band, and must write the same text. No human
  transcripts are needed, so any speech with a license that allows it can be
  used.
- **Why we believe it.** FluidVoice describes this method for its Mini model. It
  halved the errors with a second voice in the background, and it ran on one
  RTX 5090. FluidVoice applied it to English, and we apply it to every language.
- **Trial.** About 300 hours, one pass.
- **Pass rule.** At least 10% fewer errors on the noisy sets, and the clean sets
  within 0.1 points.

### 2. Better Russian

- **Method.** Russian audio is labelled by GigaAM-v3, and the model learns from
  those labels. The plain variant of GigaAM-v3 gives the words, and its variant
  with punctuation gives commas, capital letters and numbers. A clip is kept when
  the two variants agree within 5% of the words. On real YouTube audio this keeps
  58% of the hours. A check by OpenAI's Whisper large-v3-turbo kept fewer clips at
  the same label quality, because Whisper is weak on far-field and phone Russian,
  so it is only an option (`--check whisper`).
- **Why we believe it.** On this Mac GigaAM-v3 made 43% fewer errors than Ultra
  over the four public Russian sets, as the table above shows.
- **Trial.** About 400 hours of Russian, one to two passes.
- **GigaAM's source.** Sber publishes GigaAM under the MIT license, and Sber is
  under sanctions in the European Union, the United Kingdom and the United
  States. On 25 November Mik decided to use it under that license. Without GigaAM
  we would train on the 754 hours of Russian with human transcripts that are
  cleared, which helps most on the kinds of speech those sets hold.
- **Pass rule.** At least 15% fewer errors on the public Russian sets, FLEURS
  English within 0.1 points, and Russian punctuation on FLEURS not worse.
- **Risk.** GigaAM writes numbers and punctuation by its own rules. If the
  trial lowers the punctuation score, we take only the words from GigaAM and
  keep Ultra's punctuation.

### 3. Hebrew in the same model

- **Method.** We append the 1,014 Hebrew pieces of the Hebrew model we already
  ship, so the first 8,192 pieces keep their numbers. The new rows of the
  prediction and joint networks start from that model's rows. Hebrew audio is
  labelled by ivrit.ai's Whisper model. The prediction and joint networks train
  at ten times the encoder's rate, with 500 steps of warm-up, as the Hebrew
  model's author found necessary.
- **Why we believe it.** That recipe produced the Hebrew model we ship, and both
  our engines already run its 9,207-piece file. What is new is keeping the other
  25 languages, which we get by training on them in the same batches.
- **Trial.** About 500 hours of Hebrew with as much replay of other languages.
- **Pass rule.** Hebrew errors falling steadily toward the separate model's, and
  English and Russian within 0.15 points.
- **Risk.** A published attempt at Hebrew and English in one Parakeet reached
  only 23.8% English errors, because it replaced the vocabulary. We extend the
  vocabulary and do not replace it. If the rule fails, we keep two models as
  today and lose nothing.

### 4. Two languages in one take

- **Method.** Training clips are joined from two or three utterances in
  different languages, with short joins, and the label is the texts in order.
  They make up about a tenth of each batch.
- **Why we believe it.** NVIDIA trained a model of this family on such clips. It
  followed the switches, and its accuracy on single languages did not change.
  NVIDIA also wrote that models without such data stay with the language the
  utterance started in, which is what we measure.
- **What the pilot found.** It joined 40 pairs of one Russian and one English
  utterance with half a second of silence between them.
  - Recognized as one clip, the English part had 59.2% word errors. Recognized
    alone, each utterance had 4.0%.
  - The encoder's view of the whole clip is the cause. Clearing the prediction
    network's memory at the pause recovered only a quarter of the loss, and only
    when English came second.
  - Most of the loss is a gap in loudness together with the change of language.
    In our test set the English recordings are 16 dB quieter than the Russian
    ones. With every utterance brought to one level before joining, the English
    errors fell from 59.2% to 18.4%. Two recordings in the same language lost
    nothing, even with a gap of 20 to 39 dB.
- **The fix that needs no training is built.** The app now brings the stretches
  of speech inside a piece to one level, on branch `fix/level-quiet-and-mixed`.
  It keeps 84% of the English words on the joined clips, against 61% before. A
  separate encoder pass for each stretch kept 96%, and it made clean and noisy
  speech worse, so the app does not use it.
- **What is left for training.** The 16% of English words still lost after
  levelling, and switches with no pause between them. The joined clips we train on must have
  loudness gaps between the languages, because that is where the model fails.
- **Pass rule.** At least 95% of the words of both languages kept on the joined
  clips, and single languages within 0.1 points.

### 5. Cut pieces

- **Method.** Training clips are cut at a random word, at the start, the end or
  both, and the label is the words inside the cut.
- **Why we believe it.** Our own measurements show the loss: Russian gets worse
  in short pieces, and a clause cut at the end is dropped. Step 2 of the plan
  recognizes pieces while the person speaks, so it needs a model that handles
  them.
- **Pass rule.** Half as many lost clauses on the cut clips, and a Russian
  penalty of at most 0.5 points in 20-second pieces.

## The data

The full audit, with every license name and its source, is in
[notes/data-licenses.md](notes/data-licenses.md). We train only on sets whose
license allows a model that we publish under CC BY 4.0 and ship to commercial
users.

| Language | Cleared for training | Hours | Kept out, and why |
|---|---|---:|---|
| English | Common Voice 27, VoxPopuli, LibriSpeech, LibriHeavy, People's Speech (clean part), AMI, Europarl-ASR | about 19,500 | GigaSpeech and SPGISpeech allow research only. Earnings-22 and EdAcc are share-alike. |
| Russian, human transcripts | Common Voice 27, Russian LibriSpeech, SOVA RuDevices, SOVA RuAudiobooksDevices | 754 | Golos and Dusha are share-alike under Sber's own license. Open STT is non-commercial. |
| Russian, to be labelled by a teacher | YODAS Russian and YODAS-Granary Russian | about 20,000 | SOVA RuYoutube, because SOVA does not own the recordings. |
| Hebrew | ivrit.ai crowd-transcribe, crowd-recital, Knesset plenums and committees, HebDB | about 15,600 | Nothing. Only about 350 hours have transcripts made by people for recognition, and the rest is labelled by a teacher. |
| Noise and echo | MUSAN, the OpenSLR room responses, BUT ReverbDB, the free clips of FSD50K, our own simulated rooms | | WHAM!, DEMAND and AudioSet audio. |
| Two languages in one clip | None exists with a license we can use | 0 | So we build these clips by joining single-language clips. |

Golos and the other kept-out sets stay usable as test sets. Of the leaderboard's
own training sets, LibriSpeech, AMI and VoxPopuli are cleared for the tuning
stage.

A person has to settle these before the combined run:

- **Sber's GigaAM.** Settled on 25 November: we use it under its MIT license.
- **ivrit.ai.** Its license is CC BY 4.0 with one added paragraph, and it allows
  training and commercial use. It forbids imitating the voices in the data, which
  we do not do. A short email to ivrit.ai to confirm our case is cheap.
- **Common Voice.** Its new home, the Mozilla Data Collective, adds terms. One of
  them says that model outputs made with the data must be disclosed as made by a
  machine. A dictation app's output is plainly that, and Mik should read the
  sentence once.
- **Golos.** If Sber says in writing that a trained model is not bound by its
  share-alike term, 1,240 more hours of Russian with human transcripts open up.

## Synthetic speech and real noisy speech

**Synthetic speech.** ElevenLabs cannot be the source. Its Prohibited Use
Policy of 9 October 2026, section 12, forbids "Using our Services or Output to
develop, train, fine-tune, or improve any AI model or service", and it names
putting Output in a training dataset as well. Only a written permission from
ElevenLabs would change that. So we use an open speech synthesis model with a
permissive license, on the rented server. Chatterbox Multilingual (MIT) covers
Russian and Hebrew by my memory of its model card, and its license and languages
are checked again before use.

We use synthetic speech only where no real speech with a usable license exists:

- Sentences that mix languages inside one sentence, which are Russian or Hebrew
  with English terms, and switches with no pause.
- Developer terms and product names, several thousand of them, so that the
  model also learns terms it never heard.
- Written forms, which are numbers, dates, money, e-mail addresses and file
  paths.
- The app's voice commands.

The rules for synthetic speech come from the published attempts in
[notes/leaders.md](notes/leaders.md):

- It is at most a tenth of each batch, and real speech in the same language is
  always in the same batch. A Russian and English model trained on 2,160
  synthetic sentences cut its errors on mixed sentences from 24.6% to 9.1%, and
  plain Russian got 2.3 points worse because no plain Russian was mixed back in.
- Many voices, speeds and accents, and the same noise and room mixing as real
  speech.
- One written rule for the labels. English terms are written in Latin letters.
- We never test on synthetic speech. The test for mixed sentences is real
  recordings.

**Real noisy speech.** The cleared sets already hold real rooms and real
microphones: Common Voice (home microphones), SOVA RuDevices (Russian at a
distance), the distant microphones of AMI, and YODAS (video sound). On top of
them we mix noise from MUSAN and the free clips of FSD50K and room echo from the
OpenSLR and BUT sets, at random levels, as the first of the five things above
describes.

## After the combined run

- **Leaderboard tuning.** We add the public training parts of the leaderboard's
  sets whose licenses allow it, average the weights of the last checkpoints, and
  blend the result with Ultra at a share between 0.3 and 0.7 chosen on held-out
  sets. One published blend gained 0.18 points. We do not train for fewer word
  errors directly, because published tests made a model of our size worse with
  it.
- **Beam search.** The leaderboard allows it, and NVIDIA's beam of 4 took one
  set from 6.37% to 5.87% on a model of our kind. NeMo already has beam search
  for this model type, so the leaderboard result needs no engine work. Our engine
  decodes greedily, and the app gets beam search only if it costs little time.
- **A smaller file.** FluidVoice trained its Mini at about 3 bits per weight and
  got a 253 MB file. Our file is 486 MB. A smaller file needs new kernels in our
  engine, so it follows step 3 of the plan.

## Traps we already know

- Ultra's settings file says `layerdrop` 0.1. The model was trained with 0.0, and
  leaving 0.1 on causes loss spikes.
- Ultra is published as 16-bit weights in the Transformers layout, and there is
  no `.nemo` file. We load it through the name mapping that the pilot checked.
- NeMo's `change_vocabulary()` rebuilds the prediction and joint networks and
  switches to the wrong loss. We extend the rows ourselves.
- NeMo's loss for this model needs an NVIDIA card. The pilot wrote the same loss
  in plain PyTorch, and it agrees with NeMo's reference to six decimal places.
  Validation in NeMo must run with the CUDA-graph decoder turned off, or it
  reports 100% errors while the model is learning.
- NeMo masks the padded end of a clip in a different place than Ultra's own
  runtime does, and two of 200 transcripts change. The pilot's `ultra.py` masks
  as Ultra's runtime does.
- Moondream kept the 48 running statistics of the normalization layers frozen
  when it trained Ultra, and we do the same.
- The voice-activity head reads the output of the first stage of the encoder.
  That stage stays frozen, or the head is checked after training.
- The joint network's output is the largest thing in memory, about 1 GB for four
  12-second clips. Batches are bounded by frames times tokens.
- New vocabulary rows barely move at a normal learning rate.
- Batches are built by total audio length, about 600 seconds on an 80 GB card
  with 16-bit mixed precision. Fixed batch sizes waste half the compute and run
  out of memory at random.

## The machine and the money

- **Provider.** Hyperstack. It is a plain machine reached over SSH, billed by the
  minute, with free data transfer. Its A100 card with 80 GB costs 1.35 USD an
  hour and its H100 card 2.50 USD. The balance is paid in advance, so it limits
  the spending. RunPod is the second choice, with the RTX 5090 at 0.69 to
  1.39 USD an hour.
- **Speed.** Community runs of this model process 188 to 624 hours of audio in
  one hour on an A100 or an RTX 5090. Nobody has published the speed on an H100,
  so the first paid hour measures it.
- **Labelling.** The teachers and their check models label 10,000 hours for
  about 52 to 82 USD per language, measured on this Mac and scaled to an H100.
- **Storage.** The H100 machine's own 750 GB disk is free and holds parts 1 and
  2. Part 3 needs a 2.5 TB volume, because the audio is labelled in batches of
  1,000 hours and the clips that are not kept are deleted. The volume costs
  about 0.24 USD an hour, or about 120 USD for three weeks.

| Part | Up to | Work | Stop rule |
|---|---:|---|---|
| 0 | 0 USD | The pilot on this Mac. | The round trip has passed. |
| 1 | 25 USD | Set up the machine from our script. Measure training speed for 15 minutes. Measure Ultra on every scoreboard set. | If the speed makes the plan cost more than the cap, we cut the data. |
| 2 | 150 USD | The five trials. | Only what passes goes on. If nothing passes, we stop. |
| 3 | 500 USD | Label about 19,000 hours, keep the half the teachers agree on, and train the combined run for 1.5 passes. | We stop if the first pass is not better than Ultra. |
| 4 | 300 USD | Leaderboard tuning and the smaller file. | We stop when a round gains less than 1%. |
| 5 | 250 USD | The phone model: both ways, trained from the full model. | We stop if neither beats the best phone model in its class on accuracy at equal or smaller size. |

The cap is 1,225 USD. The likely total through part 4 is 300 to 600 USD, from the
rehearsals on this Mac and the speeds of published runs:

| Part | Likely cost |
|---|---|
| 1 | 1.50 to 3 USD |
| 2 | 30 to 95 USD, of which 20 to 75 is training and the rest is machine time while 409 GB download |
| 3 | 260 to 450 USD: labelling about 85, training 75 to 250, the volume about 100 |
| 4 | 15 to 25 USD |

The work takes about three weeks from the first paid hour, because downloading
and labelling the audio take days.

## Ready before the first paid hour

| Item | State |
|---|---|
| Ultra loads as a trainable model | Done |
| Weights go back to a file our engines run, byte for byte | Done |
| The same accuracy in the training framework as in our engine | Done, 200 of 200 clips |
| Real training steps run and the loss falls | Done, on the processor and on the graphics chip of this Mac |
| A model exported after training runs in our engine | Done |
| The test of what drops the second language | Done |
| The training code | NeMo's model classes with our own loop and loss, proven end to end on this Mac. Mixed precision is untested, because it needs an NVIDIA card. |
| Loading audio at scale, mixing noise in, joining clips | Done, in `train/data/`. 71 tests pass, and a resumed run repeats its steps bit for bit. |
| The scripts that label audio with the teachers | Done, in `train/label/`, for English, Russian and Hebrew, with a loop that downloads, labels and prunes batch by batch. On real YouTube audio the rules keep 58% of Russian hours and about half of English hours. |
| The scripts that download every set at a pinned version | Done, in `train/fetch/`. 27,807 hours are pinned file by file with checksums. |
| Hebrew in the same vocabulary | Done, in `train/extend_vocab.py`. The 9,207-piece file runs in our engine and writes Ultra's exact text on 200 of 200 clips. It writes no Hebrew before training. |
| The five trials, the combined run and the final stage | Done, in `train/trials/`, each one command, rehearsed on this Mac at 1/2000 scale. |
| Data and license audit | Done, with four questions for a person |
| Scoreboard sets on disk and Ultra measured on them | Done for the Russian public sets, noise and Hebrew FLEURS. The leaderboard's sets are pinned and download on the server. |
| The script that sets up the rented machine | Written, in `train/server/`, with a runbook for the first paid hour. |
| Accounts | The Hugging Face token works. Hyperstack needs its billing profile and 25 USD. One Hebrew set still needs its terms accepted. |
