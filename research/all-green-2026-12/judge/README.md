# Stage 1 · dictation in noisy places

From this directory, with the frozen local voice data, run one build on the full English and Russian board.

```sh
uv run --with jiwer==4.0.0 --with numpy python -B judge.py --root "$VOICE" --engine "$CLI" --model "$GGUF" --cache "$PRIVATE/cache" --baseline "$PRIVATE/055" --release "$PRIVATE/previous" --out "$PRIVATE/trial"
```

Omit either comparator when first recording it. Its own output folder becomes a comparator. Give each run its own private directory. Use the same command with `--measures N1 N3` for selected cells. Include earlier cells when extending the same run. The board updates after each completed suite. A failed rerun leaves the last complete board available. Keep all recordings, caches, captures and transcripts out of Git.

The runner uses `ore-cli dump`, one thread, the entire take, beam 1 by default. Change the beam with `--beam`. The cache binds the audio, engine and model bytes, machine architecture, operating system, thread count and decoder settings. Clear any incompatible caches across machines. Actual elapsed times and cache misses are in `board.json` for each suite. Captures imported from other machines report scoring time only.

## Read the result

- `board.md` compares the candidate with the strongest matched app, strongest teacher, historical baseline and previous release. `board.json` lists each pair and exclusion. Positive differences mean more errors than the comparator.
- A 95% paired interval comes from 2,000 fixed-seed draws of the same speaker or source groups on both sides. A difference touching zero is level. Two perfect scores are level. Bootstrap intervals on all-zero observations describe the sample only. These are individual pair intervals. They do not correct for selecting a winner across repeated trials.
- An app ranks first only if it beats every declared rival outside the margin. Declare the full roster before inference. A missing, incompatible or incomplete rival blocks first. Smaller samples or only the best-performing languages cannot stand in for the full program.
- An engine, isolated recognizer, file import or model replay can guide diagnosis. Only live released apps on the same platform, device, recording protocol and profile setup can receive a place. A single board cannot certify five platforms. A row is evidence for its own sample only.

| Test | Held recordings | Measurement and limits |
|---|---:|---|
| N1 | 100 EN + 100 RU | WER in a simulated four-person crowd, 5 dB below the owner. |
| N2 | 730 EN + 761 RU | WER on SVQ background speech. Only 15 and 6 speakers. These clips were used in a Voice Lock pilot. Keep them out of lock confirmation. |
| N3 | 100 + 100 | Crowd alone, words per minute. Every mix has two English and two Russian recordings. Language and resampling groups refer to the absent owner who sets duration and volume. Reused background sentences limit the margin to this fixture. Require fresh independent rooms before generalizing. |
| N4 | 2,000 | Total stray words in ESC-50, grouped by the 1,524 original recordings. Compare against engine 0.55.0 in `--baseline`. |
| N4d | 175 | Selected historical failures plus controls. The goal is at most two words. Diagnostic only. |
| N5 | 100 + 100 | A distant speaker alone, words per minute. Resampled by audible sentence. The goal below one requires enrollment. |
| N6 | 100 + 100 | WER with a second near voice at 5 dB below the owner, the original voice5 test. |
| N6a | 100 + 100 | WER with one distant voice. |
| N6b | 350 + 350 | Supplemental overlap test. Reuses reference sentences from N6. Diagnostic only. |

N3 and N5 contain no owner audio. For interruptions inside a take, run a separate owner–bystander–owner test and check for lost owner words. The simulated rooms can repeat the bystander recording. N1, N3, N5, N6 and N6a reuse source recordings. Never pool them into one confidence interval.

## Score an installed build

Replace `--engine` and `--model` with `--answers "$CAPTURE"`. Add `--apps "$APP_A" "$APP_B"` for independently captured rivals. Each directory has a `run.json` naming the actual build, device and mode. For example, a test fixture looks like this.

```json
{"name":"Example","version":"1.0","device":"test-device-1","platform":"macOS","kind":"app","date":"2026-12-13","lock":"off","released":true,"protocol":"same recorded playback"}
```

Use `kind` of `app` for a live dictation capture, `file` for a packaged import, `engine` for an engine or `model` for a recognizer. Pass file import competitors through `--apps` as well. The judge reports pairs of released file importers under `files`, separate from `live_app_coverage`. That section lists actual matches on each of Mac, Windows, Linux, iPhone and Android. A live or file comparison against a previous release requires its own `released=true` receipt.

Use `--lock on` only with captures that actually ran the enrolled speaker path. Record a common `profile_protocol` for this case. The judge excludes enrolled N2 results from ranking because a Voice Lock pilot reused these speakers. Verify the capture path and provenance independently. Labels in a file cannot prove that a build was installed or that a profile ran.

Each suite gets a file such as `N1.jsonl`. Each line contains `id`, `audio_sha256` and `text`. Use the original reference recording digest and preserve each exact ID. An explicit empty string from a successful capture is silence. If supplied, both `exit_code` and `returncode` must be integer zero, `status` must be `ok` or `success`, `language` must match the recording and `decoded_seconds` must be a positive finite number. A `failed` response is invalid even with text. Missing rows, extra rows, duplicate IDs, decoder errors and incorrect digests are invalid. The same rules apply to prior builds and rival apps. Archived teacher rows without recording hashes are matched by exact IDs only, and never enter the app ranking.

## Floor and additional languages

```sh
uv run --with jiwer==4.0.0 --with numpy --with soundfile python -B stage_fleurs.py "$FLOOR" --quiet "$VOICE/scorecard-root/scorecard-inputs.json"
uv run --with jiwer==4.0.0 --with numpy --with soundfile python -B stage_fleurs.py "$FLOOR"
uv run --with jiwer==4.0.0 --with numpy --with soundfile python -B stage_fleurs.py "$FLOOR" --mixes
```

Add `--floor-root "$FLOOR" --measures quiet switch other --base "$BASE"` to the board command. The first row uses the frozen 200 FLEURS recordings, mapped to full-test IDs by matching audio hash and reference. Switching uses 100 two-language and 50 three-language joins. `other` tests 22 languages individually on 50 distinct sentences each. Provide a same-device original Parakeet v3 capture as `--base`. A floor comparison needs a last release plus a matched app or base. A significant regression against that release fails. A significant gap over one WER point behind the comparison target also fails.

`--measures X1 X3 X5 X6 X6a` exercises Greek, Hebrew, German, French and Spanish with 25 simulated mixtures per language. The owner and neighbour source pools are disjoint by sentence. FLEURS has no speaker IDs. These fixtures are a diagnostic screen. They cannot establish real room performance, speaker independence or support for a language outside the model. In particular, test Hebrew in its actual language pack. Verify the stage hashes on the reference host and share the staged copy if a platform regenerates different PCM.

When testing the Mac configuration on these mixtures, pass `--hebrew-model "$HEBREW_GGUF"`. This selects the optional pack only for Hebrew fixtures, simulating a Hebrew keyboard. The judge records both model digests. This does not verify keyboard switching or language detection in the live app.

Measure warm engine time on an idle machine with the same weights.

```sh
uv run --with jiwer==4.0.0 --with numpy python -B timing.py --root "$VOICE" --floor-root "$FLOOR" --engine "$CLI" --release-engine "$PREVIOUS_CLI" --model "$GGUF" --out "$PRIVATE/speed"
```

This reports the median warm call time across the same 200 recordings, alternating AB and BA order with a warmup on each invocation. Differences of medians use the same paired source draws. Measure key release to visible text separately on installed builds.

## Tests and sources

```sh
uv run --with jiwer==4.0.0 --with numpy python -B -m unittest
```

- [Google FLEURS](https://huggingface.co/datasets/google/fleurs) supplied read speech. Test clips converted to PCM and mixed for these diagnostics. [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- [Google Simple Voice Questions](https://huggingface.co/datasets/google/svq) supplied the test audio under CC BY 4.0. Keep upstream query and text notices. No retrieval index is included.
- [Karol J. Piczak, ESC-50](https://github.com/karolpiczak/ESC-50) supplied recorded sound tests. Research evaluation only. Never include these noncommercial clips in training, teacher exports or product artifacts.

No audio, speech transcripts, model weights or personal data belong in this directory.

## Offline model comparisons

`export_public.py --root "$VOICE" --floor-root "$FLOOR" --out "$PRIVATE/stage1"` creates just the 2,691 frozen EN/RU clips in N1, N2, N3, N5, N6, N6a and quiet. The exact manifest digest covers the IDs, recording bytes, frame counts, languages and tests. No references leave the scoring host.

Run the frozen recognizer on an isolated machine with PyTorch, Transformers 5.27.1, SoundFile, SciPy and NumPy. Prepare local Safetensors files at the revision in `infer.REVISIONS`. Each weight directory must include `_pinned.json` containing the upstream `repo`, `revision`, license and a `files` object mapping each local model filename to its verified SHA-256. Never send a credential or a private recording. The runner is offline. It sends output rows to stdout and diagnostics to stderr.

```sh
python -B -u infer.py --root "$PRIVATE/stage1" --weights "$WEIGHTS" --device cpu --batch 1 --measures N2 --languages ru --limit 1 > "$PRIVATE/smoke.jsonl"
```

A smoke run cannot enter a score. For measurement, omit the limit, use a single device and batch size per file, and capture a complete cell before comparing it. Add `--replays "$PRIVATE/run-a.jsonl" "$PRIVATE/run-b.jsonl"` to the board command. The speech-to-text models receive the known language. The transducer detects it. These conditions are recorded and are insufficient for a live app claim.
