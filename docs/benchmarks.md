# Benchmarks

Where the published numbers come from, and how to measure again.

| Question | Record |
|---|---|
| How fast is the engine, next to others? | [`research/ore-bench-2026-12/BOARD.md`](../research/ore-bench-2026-12/BOARD.md) |
| How many words does the app's model get wrong in a noisy room? | [`voice-v5.1.md`](../research/crowded-rooms-2026-12/results/voice-v5.1.md) |
| How do other open models do on the same clips? | [`rivals-9-sealed-matrix.md`](../research/crowded-rooms-2026-12/results/rivals-9-sealed-matrix.md) |
| Which parts of the engine were measured, and on which machines? | [`research/own-engine-2026-11/`](../research/own-engine-2026-11/) |
| What was measured with the engines before it? | [August 2026](../research/asr-performance-2026-08/engine-measurements-2026-08.md) |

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

Measured in August 2026, when transcribe.cpp replaced Core ML. The starter
dictionary reached 22 of its 24 terms in Latin on real model output. `Docker`
and `Kubernetes` no longer do. They used to arrive because a second Core ML
model pulled the recognizer towards them. The dictionary works on the text, so
it can only match what the recognizer wrote, and that is now "Дакары" and
"Кюберниц". `TermDictionaryEndToEndTests` keeps both as known gaps.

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
