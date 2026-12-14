# Other voices in one take

This headless experiment compares a whole-take decision and a pause-based baseline.
Its recordings, scores and speaker identifiers stay outside git.

Run from the repository root on Apple silicon. Use `--board PATH` for an SVQ mirror with `inputs.json` and `audio/<locale>/background_speech/<id>.wav`. The two suites are
`en_background_speech_test` and `ru_background_speech_test` from Google's Simple Voice Questions
(CC BY 4.0, test only). No training or threshold selection uses these recordings.

## Judge commands

```sh
python3 research/all-green-2026-12/app/other_voices.py switch --board "$SVQ"
python3 research/all-green-2026-12/app/other_voices.py screen --board "$SVQ"
```

`switch` runs the six A–B–A recordings with A, B and an absent C enrolled in turn.
`screen` includes those same recordings plus the controls and 30 interruptions.
`full` expands the interruption rows to all 20 duration and level combinations per group.
Use `score --run PATH` to check and rescore a saved run without model inference.
The replay uses Python with NumPy, Swift 6, the installed Voice v3 and optional speaker model.
It needs no download, microphone, app launch, history or personal profile.
It builds locally with one Swift job and uses a single CPU recognition thread with Metal off.

Each run prints the path to a new private directory. Keep that entire directory out of git.
It contains 16 kHz Float32 audio, PCM hashes, a recognition plan, separate reference turns,
timed words and decisions in `observations.jsonl`, the three outputs per profile and side
counts in `messages.jsonl`, and aggregate `summary.json` and `results.csv`. Only aggregates go to the console.
Profiles are learned in memory from separate recordings with the app's normal checks.
Enrollment stops at 12 voiced seconds or after at most 40 candidate clips per person.
An incomplete profile keeps everything and is counted separately.

## What counts

* Six groups share no speaker ID. One ID appearing in both languages is excluded. Each
  group uses two speaking people and a third who never speaks. Enrollment clips and
  evaluation clips do not overlap. The recordings contain background speech even during
  enrollment. This tests that setting only. The quiet-room enrollment comparison is open.
* The app's recognizer decodes each composite **once**. Lock off uses its entire output.
  The current gate takes the better of the full and best active window scores. The trial
  cuts speaker checks at the midpoint of at least 350 ms below the existing 0.002 peak
  floor, then runs the same gate on each stretch. A word crossing a cut stays. There is
  no second decode, and the detector sees neither speaker labels nor reference times.
  A short, whispered, quiet, unscored or uncertain stretch stays. The scorer rejects
  missing inference, missing rows, empty raw output or text missing from the word times.
* A **distinct** pair has two nonempty different normalized messages. A **separated**
  pair also retains every decoded word attributed to each speaker, with no extras and
  speech recognized on every turn. **Exact** requires both normalized references as well.
  A **strict switch** requires separation plus no words for C. No mode is allowed to
  improve separation by deleting both messages.
* Score the primary A profile by turn. Charge an output word by its midpoint, splitting
  inserted silence at the middle. Count every token attributed to B, including misrecognitions.
  Divide by actual B clip duration in minutes, excluding the added gaps. The interval is
  a proxy for the speaker, so overlapping background words during A are not independently
  labelled. For each A turn, count unmatched reference tokens by longest common subsequence
  after NFKC, case folding and splitting on punctuation and whitespace. Substitutions count
  as missing. Added loss is the paired difference from lock off in percentage points.
* The screen includes B alone, A alone, a repeated owner phrase, the first half-second
  attenuated to 4%, no added gap, B after A stops, and a long interruption with four
  seconds of silence on either side. The duration sweep takes centered excerpts of
  0.5, 1, 2, 4 and 8 seconds at 0, −6, −12 and −20 dB relative to A's RMS. The shorter
  screen rotates levels by group and duration. Timing includes speaker checks and
  selection only. It excludes recognition, formatting, history, insertion and UI.
* Intervals use 2,000 paired resamples of entire groups with seed 20261213. Each draw
  recomputes pooled ratios. Single-trial-per-group proportions use Wilson 95% intervals.
  With no observed leaks, the summary also gives a one-sided 95% upper limit on the
  chance of any leak in a new independent group. A single group has no estimable spread.

## Verification

```sh
python3 -m unittest discover -s research/all-green-2026-12/app
swift test --package-path Packages/DictationCore --filter VoiceLockPhraseTests
swift run --package-path core/conformance/generator GenerateFixtures --voice-lock core/conformance/fixtures/voice-lock.jsonl
cargo test -p ramble-core --test voice_lock
```

The conformance file is generated from synthetic levels and word intervals. Keep the
Swift and Rust policies together. Neither is connected to insertion in this experiment.
