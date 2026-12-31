# Our tests

We compared Ramble 0.76.0 with twelve other AI models that turn speech into text, two of Apple's among them. All of them got the same recordings, and we counted the mistakes.

- **Ramble beats all of them** when you say nothing in a loud café, when you switch between two languages, and when somebody talks over you in Russian.
- **One model beats Ramble** when somebody talks over you in English: CocktailASR-1 by Xiaomi, which is 20 times as large. The other ten get at least four times as many words wrong as Ramble.
- **Others are better** when you dictate in a loud café and in a quiet room.

[When others talk near you](#when-others-talk-near-you) · [Where Ramble is ahead](#where-ramble-is-ahead) · [Where it's level](#where-its-level) · [Where others are better](#where-others-are-better) · [Apple's models](#apples-speech-models) · [Speed](#speed) · [How we test](#how-we-test) · [Measure it yourself](#measure-it-yourself)

## When others talk near you

Here a model has to know whose words to write. Two of the thirteen can follow one voice:

- **Ramble.** You turn on **Only me** and read a few lines aloud, once. Its speech model is 0.9 GB large.
- **CocktailASR-1,** by Xiaomi. It takes a sample of your voice, too, and is 17.8 GB large.

The other eleven have no way to do that.

### Somebody talks over you

A second person talks at the same time, as loud as you or louder.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/numbers/talk-over-night.svg">
  <img alt="Wrong words out of 100: Ramble 12, Xiaomi CocktailASR-1 6, OpenAI Whisper 54, Apple's speech model 78." src="images/numbers/talk-over.svg" width="100%">
</picture>

**CocktailASR-1 is better here:** it gets half as many words wrong as Ramble. Ramble gets four times fewer wrong than the best of the ten others, Whisper large-v3-turbo.

In Russian, Ramble gets 26 words of 100 wrong, and the best of the ten others, Parakeet TDT 0.6B v3, 71. CocktailASR-1 knows only English and Chinese.

Without the few lines you read aloud, Ramble can't know which of the two is you. Then it gets 75 words of 100 wrong in English and 82 in Russian. And even with them it sometimes writes nothing at all: in 29 of the 500 English recordings and 50 of the 500 Russian ones.

### You stop to think, and others keep talking

You say a sentence, stop for a few seconds and go on. Other people don't stop.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/numbers/pause-night.svg">
  <img alt="Wrong words out of 100: Ramble 6, Xiaomi CocktailASR-1 7, GigaAM 16, OpenAI Whisper 18, Apple's speech model 33." src="images/numbers/pause.svg" width="100%">
</picture>

Ramble and CocktailASR-1 are level: 6.0 and 6.6 are so close that it could be chance. The best of the ten others, GigaAM Multilingual v2, gets 2.6 times as many words wrong. In Russian Ramble is level with GigaAM v4, 19.7 and 21.5.

### You say nothing, and somebody near you talks

You wait, and none of the other person's words is for your text. So the right text is an empty one.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/numbers/silent-night.svg">
  <img alt="Strangers' words in your text each minute: Ramble 26, Xiaomi CocktailASR-1 32, Apple's speech model 134, OpenAI Whisper 154." src="images/numbers/silent.svg" width="100%">
</picture>

Ramble and CocktailASR-1 are level again, and both let some of the words through. The ten others write down nearly everything they hear. The best of them here is Apple's DictationTranscriber, also in Russian: 68 words a minute, and 15 for Ramble.

### You say nothing in a loud café

Now four people talk behind you, and nobody close to you.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/numbers/silent-cafe-night.svg">
  <img alt="Strangers' words in your text each minute: Ramble 4, Apple's speech model 10, OpenAI Whisper 104, Xiaomi CocktailASR-1 112." src="images/numbers/silent-cafe.svg" width="100%">
</picture>

**Ramble is ahead of all eleven here.** CocktailASR-1 writes down the café when you say nothing. The best of the ten others, Apple's DictationTranscriber, writes more than twice as many of their words as Ramble. In Russian it is level with Ramble, both at 4 words a minute. Without **Only me** Ramble writes about 40 here.

## Where Ramble is ahead

### You switch between two languages

The language changes in the middle of a recording. This works without **Only me**, and you don't choose a language. English and Spanish:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/numbers/english-spanish-night.svg">
  <img alt="Wrong words out of 100: Ramble 3, Alibaba Qwen3-ASR 13, Nvidia Parakeet 15, OpenAI Whisper 48." src="images/numbers/english-spanish.svg" width="100%">
</picture>

Ramble wins with the other languages, too:

| Wrong words of 100 | Ramble | Best of the others |
|:---|---:|:---|
| English and Spanish | **3.0** | 12.9, Qwen3-ASR |
| English and Russian | **3.9** | 7.2, GigaAM v4 |
| English and German | **4.2** | 10.5, Parakeet Ultra |
| English and French | **4.7** | 9.2, Parakeet Ultra |
| English, Russian and Greek | **6.1** | 33, Parakeet Ultra |

We joined sentences of different people for this, so the voice changes together with the language. Apple's two models weren't in this test, because you have to tell them one language first, and CocktailASR-1 wasn't either.

### Two people talk at once in a meeting room

These recordings, called LibriCSS, were made in a real meeting room. The voices came from loudspeakers.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/numbers/meeting-room-night.svg">
  <img alt="Wrong words out of 100: Ramble 5, Cohere Transcribe 8, TheWhisper 12, OpenAI Whisper 23." src="images/numbers/meeting-room.svg" width="100%">
</picture>

A third fewer: 4.96 against 7.55. Ramble had a sample of each voice here, too. Three others read this test, without CocktailASR-1, and the best of them is Cohere Transcribe 2.

## Where it's level

The difference is so small here that it could be chance.

| Wrong words of 100 | Ramble | Best of the others |
|:---|---:|:---|
| Five more recorded rooms with several people: NOTSOFAR, CHiME-6, DiPCo, AMI, ICSI | 16.5 to 41.3 | 1 to 3 more in every room |

**Nobody speaks.** 500 recordings of noises, music and the hum of a café. A speech model should write nothing. Ramble writes 17 words for 100 recordings, and the best of the others, GigaAM Multilingual v2, writes 24. The next one, Cohere Transcribe 2, writes 92. Apple's two and CocktailASR-1 weren't in this test. In another one, short recordings of noise or of a crowd, Ramble does worse: without **Only me** it writes something in 6 of 10.

## Where others are better

### You dictate in a loud café

You speak, with four people talking behind you and the noise of a café. We added them by computer.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/numbers/cafe-night.svg">
  <img alt="Wrong words out of 100: Ramble 12, Cohere Transcribe 8, Xiaomi CocktailASR-1 12, OpenAI Whisper 18." src="images/numbers/cafe.svg" width="100%">
</picture>

Cohere Transcribe 2 is better in English. CocktailASR-1 is level with Ramble, both get 12 wrong. In Russian it's GigaAM Multilingual v2, with 13 words of 100 wrong against 29.

### In a quiet room

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/numbers/quiet-night.svg">
  <img alt="Wrong words out of 100: Ramble 2.6, Cohere Transcribe 2.0, OpenAI Whisper 2.9, Xiaomi CocktailASR-1 3.4, Apple's speech model 3.9." src="images/numbers/quiet.svg" width="100%">
</picture>

Cohere Transcribe 2 is a little better in English. CocktailASR-1 gets 3.4 words of 100 wrong. In Russian, GigaAM Multilingual v2 gets 1.5 wrong. Ramble gets 5.1, or 6.6 with **Only me**.

### Beside loud music

Cohere Transcribe 2 gets 4.3 words of 100 wrong in English, and Ramble 6.4. In Russian it's 16.2 for GigaAM v4 and 22.8 for Ramble, or 19.2 without **Only me**.

### More tests we lose

| Wrong words of 100 | Ramble | Best of the others |
|:---|---:|:---|
| One more recorded room with noise, VOiCES | 11.1 | 7.7, Cohere Transcribe 2 |
| Questions with voices behind them, Google SVQ, in English, without **Only me** | 20.2 | 8.2, Qwen3-ASR |
| The same in Russian | 25.8 | 8.2, GigaAM Multilingual v2 |
| A meeting heard by one microphone far away, AMI, without **Only me** | 31.4 | 26.2, GigaAM Multilingual v2 |
| Greek in a quiet room, without **Only me** | 7.7 | 6.0, Cohere Transcribe 2 |

### Whispers

We haven't published a number yet. It has to come from people whose whispers we've never heard, counted once.

## Apple's speech models

macOS has two speech models that every app may use. We gave both of them the same recordings. Here is the better of the two in each test, beside Ramble. In Russian there's only one, DictationTranscriber:

| | Ramble with **Only me** | Ramble without it | Apple |
|:---|---:|---:|---:|
| Somebody talks over you, wrong words of 100 | **12** | 75 | 78 |
| You stop to think, and others keep talking, wrong words of 100 | **6** | 28 | 33 |
| You say nothing, and somebody near you talks, their words each minute | **26** | 154 | 134 |
| You say nothing in a loud café, their words each minute | **3.8** | 42 | 9.5 |
| In a quiet room, wrong words of 100 | **2.6** | 2.6 | 3.9 |
| In Russian: somebody talks over you, wrong words of 100 | **26** | 82 | 79 |
| In Russian: you say nothing, and somebody near you talks, their words each minute | **15** | 87 | 68 |
| In Russian: you say nothing in a loud café, their words each minute | 4.0 | 38 | 4.3 |

The large difference comes from **Only me**. Ramble knows your voice then, and Apple's models have no way to learn it. Without it, the two are level when somebody talks over you, and Apple's models write fewer words of strangers while you say nothing.

This isn't the microphone key on your keyboard. In English, on a Mac with an M3 chip or later, that key works with a newer Apple model, and we haven't tested it yet. [How we read Apple's models](../research/crowded-rooms-2026-12/results/apple-macos-27.md)

## Speed

How long until the text is there? Same speech model, same 200 recordings, on a Mac with an M4 Pro. A typical recording lasts ten seconds.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/numbers/engine-night.svg">
  <img alt="Milliseconds for ten seconds of speech: Ramble 53, FluidAudio 60, transcribe.cpp 100, parakeet-mlx 162." src="images/numbers/engine.svg" width="100%">
</picture>

FluidAudio is close behind, on another part of the same chip. Without a graphics chip the distance is larger. This is the time for eight seconds of speech, with four threads:

| | Ramble | transcribe.cpp | |
|:---|---:|---:|:---|
| Windows, AMD EPYC | **374 ms** | 729 ms | almost twice as fast |
| Linux, Intel Xeon | **705 ms** | 1,038 ms | 1.5 times |
| Linux on ARM, Neoverse N2 | **492 ms** | 1,317 ms | 2.7 times |
| Mac with Intel, Core i7, smaller model file | **778 ms** | 1,931 ms | 2.5 times |

[All machines, memory and other engines](../research/ore-bench-2026-12/BOARD.md)

## How we test

- **What we compare.** Speech models, not finished apps: [Apple's two](#apples-speech-models), and these open ones: Whisper large-v3 and large-v3-turbo, Parakeet TDT 0.6B v3, Parakeet Ultra, Cohere Transcribe 2, Qwen3-ASR, TheWhisper, GigaAM Multilingual v2, CocktailASR-1, and GigaAM v4 in Russian. In the meeting room and beside music it was Whisper large-v3-turbo, Cohere Transcribe 2, TheWhisper and, in Russian, GigaAM v4.
- **CocktailASR-1** read six English tests: the four with others near you, the loud café and the quiet room. It got the same voice samples as Ramble. Both learned from other parts of the collection these voices come from, LibriSpeech, and that may help both. In an earlier, smaller test of ours with recordings of real meetings it made more mistakes than Ramble.
- **GigaAM Multilingual v2** writes two texts, one with full stops and one without. In each test the better one counts, a rule we set before.
- **What the pictures show.** The best of the others and the ones that people know. Where a company has two models, you see the one that does better in that test. The exact numbers of all models are in the tables linked below.
- **What Ramble brings.** Version 0.76.0 on a Mac, with its own speech model, Voice 5.1, which comes with every app. The recorded meeting rooms, the loud music and VOiCES were read with the engine of 19 December. The extra English and Russian models were not part of these tests.
- **What Ramble knows.** It heard about twelve seconds of each voice before, and so did CocktailASR-1. The other eleven have no way to use that. So the tests show what knowing your voice is worth, not who has the better model.
- **How many.** Usually 500 recordings per test (200 with Spanish, German, French or Greek; 400 in VOiCES; 730–1,500 in SVQ, far-away AMI and short noise), from open collections. None of them was used to teach Ramble. December 2026.
- **What we call ahead.** The distance to the best of the others is larger than chance can explain, with 95% certainty.
- **What's missing.** A real café, a real office, and the finished apps.

| Read more | |
|:---|:---|
| Every number of Ramble 0.76.0, CocktailASR-1 and GigaAM Multilingual v2 | [voice-v5.1-engine-0.76.md](../research/crowded-rooms-2026-12/results/voice-v5.1-engine-0.76.md) |
| Meeting rooms and music, and the engine of 19 December | [voice-v5.1.md](../research/crowded-rooms-2026-12/results/voice-v5.1.md) |
| Every number of the other models | [rivals-9-sealed-matrix.md](../research/crowded-rooms-2026-12/results/rivals-9-sealed-matrix.md) |
| How the recordings were made and chosen | [crowded-rooms-2026-12](../research/crowded-rooms-2026-12/README.md) |
| The engine, on every machine | [BOARD.md](../research/ore-bench-2026-12/BOARD.md) and [own-engine-2026-11](../research/own-engine-2026-11/) |
| What we measured with the engines before it | [August 2026](../research/asr-performance-2026-08/engine-measurements-2026-08.md) |

## Rules for a published number

- It names the machine, the model file, the clips and the date.
- It is compared only with numbers from the same clips, scored the same way.
- A result in which another program is better is published too.
- Synthetic speech is good for repeating a test. It says nothing about how well
  real speech is understood, and is never presented as if it did.
- Only public test recordings are used, or sound whose speakers agreed. Voices
  of private people stay out of Git.

## Measure it yourself

On a Mac:

```bash
swift build --package-path Packages/LocalASR -c release --product asr-bench
./Packages/LocalASR/.build/release/asr-bench install
./Packages/LocalASR/.build/release/asr-bench transcribe path/to/audio.wav
./Packages/LocalASR/.build/release/asr-bench latency-benchmark path/to/audio.wav
```

On Linux, with a model file in `models/`:

```bash
cargo build --release -p openramble-cli
./target/release/openramble bench speed --model models/openramble-voice-v5-Q8_0.gguf
```

The scorer, `scripts/scorecard/scorecard.py`, reports the word error rate,
punctuation errors, and each insertion, deletion and substitution. Case is
folded, and the Russian ё and е count as the same letter. Punctuation is scored
on its own.

## Terms inside Russian speech

Measured in August 2026, when transcribe.cpp replaced Core ML. With Core ML the
starter dictionary reached 22 of its 24 terms in Latin on real model output;
`Docker` and `Kubernetes` no longer do. They used to arrive because a second
Core ML model pulled the recognizer towards them. The dictionary works on the
text, so it can only match what the recognizer wrote ("Дакары" and "Кюберниц").
`TermDictionaryEndToEndTests` converts 19 of 24 and keeps five known gaps
(`Docker`, `Kubernetes`, `Python`, `Sentry`, `Postgres`).

One synthetic English fixture also regressed: the engine writes "and it" where
the old one wrote "send it", recorded the same way.

Product names joined the starter dictionary in December 2026 (`products` in
`StarterDictionary.swift`): Jira, PyTorch, Slack, Stripe, Notion, React, Figma,
Grafana, Confluence, Trello, GitLab, Terraform, Nginx, Django, TensorFlow,
ChatGPT, iOS, Google Drive, and Zoom after "в", "на" or "по". They were chosen
first and then measured on 46 Russian sentences written for the purpose (two
Piper voices each, Voice v4 Q4_K_M): 30 of 60 names came back in Latin instead
of 5, and none of the 32 sentences built on near words ("он слаб", "болит
зуб", "зум камеры", "реактор", "фигня", "питон сдавил добычу") or the 344
FLEURS Russian test sentences changed. The other 30 are recognition errors the
text cannot reach ("в фильме" for "в фигме", "пойторчик"). The entries are
exact and text-only, never acoustic hints or phonetic candidates.
