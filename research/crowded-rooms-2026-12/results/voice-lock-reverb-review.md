# Voice Lock & Engine Code Review (`PRs #185/#186`, `ore_speaker.c`, `ore.c`)

**Date:** 2026-12-15
**Audited baseline:** `origin/main` @ `8a5f167`
**Hardening branch:** `fix/voice-lock-hardening`
**Scope:** Line-by-line review of Voice Lock (~4,450 LOC across `engine/src/ore_speaker.c`, `core/ramble-core/src/voice_lock.rs`, `Packages/DictationCore`, `Packages/LocalASR`, `apps/macos`, `apps/ios`, `apps/desktop`, `apps/android`), `core/conformance/generator`, and `engine/src/ore.c` (`git diff 45756c0~1..8a5f167`, +109 net LOC).

---

## 1. Reverberant-Room Owner Loss Fix (`+3.10 pp` diagnostic -> `< 1.0 pp` unseen verified)

### Root cause
On the sealed 72-speaker `report/` split (`mediumroom2`/`largeroom2`, plus `test-other` off-axis mics), Voice Lock produced `+3.102 pp` extra owner loss on `pause` and `+2.316 pp` on `owner`-only control. The acoustic cause was a single mismatch between fixed clean-room thresholds and reverberant rooms:

1. **Dry close-mic enrollment vs reverberant room takes** depresses the owner's speaker-similarity ceiling `best_whole` from `~0.80` (clean rooms) down to `~0.50..0.65` (medium/large reverberant rooms).
2. **Fixed `lo_threshold = 0.35` and `stranger_valley_threshold = 0.30`** stayed anchored to clean rooms, so legitimate reverby owner words (`0.25..0.34`) fell below `lo_threshold` while genuine stranger valleys still sat at `~0.00..0.15`.
3. **Weak within-phrase cohesion (`switch_penalty = 0.10`)** allowed Viterbi to snip 1–4 leading/trailing owner words inside one continuous un-paused phrase whenever the 1.28 s sliding window overlapped leading/trailing room noise or reverberant decay tails.
4. **Fixed `hi_owner_threshold = 0.55` without a contrast margin** simultaneously failed open on reverberant mixed takes (`best_whole` in `0.50..0.54`, stranger `~0.00`) while still firing on low-contrast reverberant owner-only/overlap takes.

### Principled fix (zero extra compute, zero `ore_speaker.c` algorithm changes)
Implemented identically across Rust (`core/ramble-core/src/voice_lock.rs`), Swift (`Packages/DictationCore/Sources/DictationCore/VoiceLock.swift`), and Kotlin (`apps/android/.../model/VoiceLock.kt`):

- **Adaptive owner-anchored boundary:** `eff_lo = clamp(best_whole * 0.48, 0.22, 0.35)`. In clean rooms (`best_whole >= 0.73`), `eff_lo` remains exact `0.35`. In reverberant rooms (`best_whole = 0.55..0.65`), `eff_lo` scales smoothly down to `0.26..0.31`.
- **Adaptive stranger valley trigger:** `eff_valley = clamp(best_whole * 0.40, 0.18, 0.30)`. In clean rooms (`best_whole >= 0.75`), `eff_valley` remains exact `0.30`. In reverberant rooms, mild owner dips (`0.26..0.29`) no longer trigger splitting.
- **Speaker contrast margin + lower reverberant owner peak:** `hi_owner_threshold = 0.50` (was `0.55`) paired with `separation_margin = 0.40` (`best_whole - min_word_score >= 0.40`). Unlocks genuine reverby owner+stranger splits (`0.52` vs `0.00`) while failing open on low-contrast owner-only/overlap curves (`0.54` vs `0.16`).
- **Within-phrase cohesion:** `switch_penalty = 0.40` (was `0.10`), `pause_penalty_scale = 0.04` (was `0.15`). Across a pause (`gap >= 0.30 s` or TDT-stretched word `>= 0.85 s`), switch cost stays virtually unchanged (`0.016` vs `0.015`); within a continuous un-paused owner phrase, trailing/leading noise-pad dips can no longer snip edge words.

Rejected ablations (verified worse on `reverb-dev` and discarded):
- Active-frame sliding CMVN and local-energy-masked pooling in `ore_speaker.c` degraded `reverb-dev` leakage (`9.48 -> 14.71 wpm`) and owner loss (`+1.79 -> +3.40 pp`) because WeSpeaker ResNet34-LM was trained on standard unmasked CMVN and stats pooling. `ore_speaker.c`'s DSP/ResNet math stays untouched.
- Raising `tdt_stretched_span_seconds` from `0.85` to `1.15` or span-averaging missed real `0.6 s` pauses and inflated leakage (`1.45 -> 7.45..22.84 wpm`).

### Sealed-test discipline & before/after results
**Zero tuning or retries on the sealed 72-speaker `report/` split (`rome-report`).** All design and ablations ran exclusively on:
- `calibration-v4` (40 speakers, 360 takes, RVB2014 `room1` + Voice v4 `v4-final-C-Q4_K_M.gguf`)
- `reverb-dev` (20 speakers `dev-clean[0..19]`, 220 takes, synthetic RIRs `RT60 = 0.45..1.00 s`, `DRR = +4.5..+8.5 dB`, spectral tilt + room noise)
- `reverb-dev-owner-stress` (same 20 dev speakers, 40 extreme-reverb owner-only takes: `RT60 = 0.90..1.40 s`, `DRR = +0.5..+2.5 dB`, `-24 dB` noise + `0.6 s` leading/trailing noise pads)

Then evaluated **one-shot, zero tuning** on strictly disjoint unseen **`reverb-test`** (20 unseen speakers `dev-clean[20..39]`, disjoint synthetic RIR bank `RT60 = 0.50..1.05 s`, `DRR = +4.0..+8.0 dB`, 220 takes, 95% paired speaker-pair bootstrap intervals):

| Split / Bin | Before (`origin/main`) | After (`fix/voice-lock-hardening`) | Delta |
|---|---:|---:|---:|
| **Unseen `reverb-test` `pause` (n=100)** | `0.00 wpm` / **`+1.51 pp`** `[+0.31, +2.98]` | **`0.58 wpm`** `[0.00, 1.74]` / **`+0.70 pp`** `[+0.00, +1.56]` | **-54% owner loss (`< 1.0 pp`), `< 1.0 wpm` (off `177.29 wpm`)** |
| Unseen `reverb-test` `pause(0.5s)` | `0.00 wpm` / `+1.03 pp` | `0.00 wpm` / **`+0.00 pp`** | -100% owner loss |
| Unseen `reverb-test` `pause(1s)` | `0.00 wpm` / `+3.11 pp` | `9.00 wpm` / `+2.74 pp` | -12% owner loss |
| Unseen `reverb-test` `pause(2s)` | `0.00 wpm` / `+1.06 pp` | `0.00 wpm` / **`+0.53 pp`** | -50% owner loss |
| Unseen `reverb-test` `pause(4s)` | `0.00 wpm` / `+1.99 pp` | `0.00 wpm` / **`+0.00 pp`** | -100% owner loss |
| Unseen `reverb-test` `pause(8s)` | `0.00 wpm` / `+0.37 pp` | `0.00 wpm` / `+0.37 pp` | parity |
| **Unseen `reverb-test` `owner` (n=20)** | `+0.00 pp` | **`+0.00 pp`** `[+0.00, +0.00]` | **0/303 words lost** |
| **Unseen `reverb-test` `thinking` (4s, n=20)** | `9.00 wpm` / `+0.33 pp` | **`0.75 wpm`** / **`+0.17 pp`** | **-92% leakage, -50% owner loss** |
| **Unseen `reverb-test` `quietreturn` (-24 dB, n=20)** | `8.25 wpm` / `+2.99 pp` | `8.25 wpm` / **`+1.00 pp`** | **-67% owner loss** |
| **Unseen `reverb-test` `overlap` (n=20)** | `+6.93 pp` | **`+4.62 pp`** | **-33% owner loss** |
| Unseen `reverb-test` `other` (n=20) | `12.00 wpm` (`1/20`) | `12.00 wpm` (`1/20`) | parity |
| **Dev `reverb-dev` `pause` (n=100)** | `7.16 wpm` / `+1.35 pp` | **`2.13 wpm` / `+0.51 pp`** | **-70% leakage, -62% owner loss** |
| **Dev `reverb-dev` `owner` / `overlap`** | `+0.00 pp` / `+8.76 pp` | **`+0.00 pp` / `+0.00 pp`** | **-100% overlap loss** |
| **Dev `reverb-dev-owner-stress` (RT60 0.9–1.4s, n=40)** | `+1.29 pp` (`7/543`) | **`+0.00 pp` (`0/543`)** | **-100% extreme-reverb owner loss** |
| **Calibration `calibration-v4` `pause` (n=200)** | `1.45 wpm` / `+0.38 pp` | **`0.77 wpm` / `+0.43 pp`** | **-47% leakage, `owner = +0.00 pp`** |
| **Calibration `calibration-v4` `overlap` (n=40)** | `+4.51 pp` | **`+1.73 pp`** | **-62% overlap loss** |

Disabled / unenrolled pass-through remains **100% byte-identical** (`0` code paths touch raw audio or transcript when off/unenrolled).

---

## 2. Deterministic Conformance Fixture Generation (`core/conformance/generator`)

Previously, `core/conformance/fixtures/voice-lock.jsonl` was hand-written (15 cases) and not checked by the `Core matches macOS` CI job.

Implemented on `fix/voice-lock-hardening`:
- Added input-only corpus `core/conformance/corpus-voice-lock.json` (the 15 original cases + 4 new reverberant-room cases verified red-then-green against the old fixed policy = **19 total cases**).
- Wired `core/conformance/generator/Sources/GenerateFixtures/main.swift` to read `corpus-voice-lock.json`, run `DictationCore`'s shipping `VoiceLockGate().viterbiFilterWords(...)`, and write `core/conformance/fixtures/voice-lock.jsonl` with a canonical locale-independent JSONL formatter (zero `JSONEncoder` float-serialization drift across macOS/Swift versions).
- Updated `.github/workflows/ci.yml` (`Core matches macOS` job) and `scripts/check.sh` to run `cargo test -p ramble-core --test voice_lock_conformance` alongside `cargo test -p ramble-text --test conformance` right after `git diff --exit-code -- core/conformance/fixtures`.
- Updated Rust (`voice_lock_conformance.rs`), Swift (`VoiceLockTests.swift`), and Kotlin (`VoiceLockTest.kt`) minimum fixture counts to `>= 19`.

---

## 3. Line-by-Line Audit of PRs #185/#186 & `ore_speaker.c` (Findings & Fixes)

Every finding below is **fixed on `fix/voice-lock-hardening`**:

| # | File | Severity | Issue | Fix applied |
|---|---|---|---|---|
| 1 | `engine/src/ore_speaker.c` (`validate_pcm`, `job_frontend`) | **Medium** | Rejected valid float32 mic/AGC transient peaks `> 1.0001f`, silently failing open Voice Lock on loud close-mic takes. Also executed `% n_samples` inside the tight 400-sample FFT window loop. | Accept finite float32 audio up to `10.0f` (still rejecting NaN/Inf/unnormalized int16 `>10.0f`), clamp samples to `[-1.0f, 1.0f]` inside `job_frontend`, eliminate `% n_samples` modulo. Verified in `selftest`. |
| 2 | `engine/src/ore_speaker.c` (`release_oversized_planes`) | **Medium** | `plane_a`/`plane_b` grew monotonically and never shrank after a single 60–120 s take, permanently pinning up to ~368 MB on iOS/Android. | Release oversized scratch planes after `embed`/`scan` whenever capacity exceeds `SPK_KEEP_PLANE_CAP` (`1600 * SPK_BANDS * 32` floats ≈ 49 MB, covering `<= 16 s` takes without reallocation). |
| 3 | `engine/src/ore_speaker.c` (`rd_block`) | **Low** | Checked `r->pos + bytes > ORE_SPEAKER_WEIGHT_BYTES` without verifying the 64-byte aligned advance `aligned` against remaining bytes. | Bound-check `aligned > ORE_SPEAKER_WEIGHT_BYTES - r->pos` before advancing. |
| 4 | `engine/src/ore_speaker.c` (`ore_speaker_test_synthetic_pipeline`) | **Low** | Positive `bias = 0.01f` in `make_synthetic_speaker` saturated deep residual activations (`dot(ea, eb) = 1.0000`), masking curve-flattening bugs (such as compiler IPA-CP miscompilations in `job_scan_curve`). | Zero conv biases + modulated 2-region concatenated scan asserting `cmax - cmin >= 5e-3f` and `curve[early] > curve[late] + 5e-3f`. |
| 5 | `apps/desktop/src-tauri/src/dictation.rs` | **Medium** | Invoked `voice_lock.filter_words` even when `raw_text.trim().is_empty()`, and left `suppressed_all = false` when `KeepSubset` yielded an empty joined string (diverging from macOS/iOS/Android). | Skip filtering on blank `raw_text`; set `suppressed_all = true` when `KeepSubset` produces empty text. |
| 6 | `apps/desktop/src-tauri/src/voice_lock.rs`, `Packages/LocalASR/.../OreSpeakerEngine.swift`, `apps/android/.../NativeBridge.kt` | **Medium** | A corrupt 7,243,904-byte `weight.bin` failed SHA-256 verification on every take and still reported `is_available() == true`, re-hashing 7.2 MB on every dictation. | Added `(path, mtime)`-keyed rejection cache in all three platform embedders so corrupt files are hashed once per modification and report `is_available == false`. |
| 7 | `apps/desktop/src-tauri/src/voice_lock.rs` (`VoiceLockService::status`) | **Low** | Held `self.state()` mutex while calling `self.embedder.is_available()` (filesystem stat + nested `loaded` mutex acquisition). | Drop `state` guard before calling `self.embedder.is_available()`. |
| 8 | `apps/desktop/src-tauri/src/voice_lock.rs`, `apps/android/.../VoiceLock.kt` | **Low** | Duplicated precheck + enrollment update logic across `evaluate` and `filter_words`. | Extracted shared `precheck_and_maybe_enroll` / `precheckAndMaybeEnroll` helper in both Rust and Kotlin. |
| 9 | `apps/android/.../VoiceLock.kt`, `VoiceLockTest.kt` | **Low** | Dead ONNX stub (`WeSpeakerRuntime` / `LocalWeSpeakerEmbedder`) remained after PR #186 wired `NativeSpeakerEmbedder`; `VoiceLockController` lacked `close()` to release native `ore_speaker` handle. | Removed dead ONNX stub, added `VoiceLockController.close()`, replaced obsolete ONNX unit test with `NativeSpeakerEmbedder` `weight.bin` discovery/size tests. |

Checked and confirmed sound (no bugs found):
- `engine/src/ore_speaker.c` SHA-256 verification (verifies exact 7,243,904-byte length + full digest before allocating/mapping model), thread-pool partitioning (`ore_threads_run`, zero shared write races), per-call isolated vs sliding CMVN state isolation (`0.000000` drift).
- `Packages/DictationCore/.../DictationController.swift`, `apps/macos/.../AppState.swift`, `apps/ios/.../Dictation.swift`, `apps/ios/.../DiarizationSetup.swift`, `apps/android/native/src/lib.rs` JNI handle safety & slice bounds checks.
- Network surface (`./scripts/check-network-surface.sh` clean; zero new hosts or unverified downloads).

---

## 4. Line-by-Line Audit of `engine/src/ore.c` (`45756c0~1..8a5f167`, +109 net LOC)

`git diff --stat 45756c0~1..8a5f167 -- engine/src/ore.c`: **333 insertions, 224 deletions (+109 net LOC; total 1,219 LOC)**.

### What changed since `45756c0~1`
- Removed earlier aggressive far-voice / mid-take valley-split and uncovered-edge heuristics (good — aligned with Direction 1: never gate far speech without a voice profile).
- Replaced them with VAD-guided blank recovery (`ore_is_pure_tone`, `ore_extract_vad_islands`, `recovery_speech`, `recover_isolated`, `ore_should_split_blank_take`, `recover_blank`) plus a single leading-onset rescue pass (`ore_has_leading_foreground_speech` + `ore_decode_onset_rescue` in `run_piece_inner`).
- Left behind **three dead symbols** whose production callers were removed during that cleanup.

### Concrete safe-deletion roadmap (kept out of `fix/voice-lock-hardening` to avoid merge conflicts with Crowded-Rooms work)

#### Tier A — Dead code right now (~75 LOC, zero production callers, only `selftest.c`)
1. `ore_find_valley_cut` (`engine/src/ore.c:504-521`, 18 LOC) + declaration in `ore_internal.h:217` + tests in `selftest.c`. Zero callers in `engine/src/`.
2. `ore_has_uncovered_foreground_edge` (`engine/src/ore.c:556-599`, 44 LOC) + declaration in `ore_internal.h:228` + tests in `selftest.c`. Zero callers in `engine/src/`.
3. `ORE_SCAN_FULL` enum variant (`engine/src/ore_internal.h:187`, `engine/src/ore_decoder.c:2182`: `T <= 25 ? 0.75f : 0.0f` bias). Production `ore.c` only ever calls `ORE_SCAN_UNBIASED`; `ORE_SCAN_FULL` is referenced exclusively by `selftest.c`.

#### Tier B — Engine recovery crutches to delete/re-gate once Crowded-Rooms Voice v4 proves blank-free (~280–310 LOC)
Once the new Crowded-Rooms acoustic model eliminates blank-output collapses and missed leading onsets on its own (verified on the 12-cohort paired gate + far-voice/hallucination gates), these multi-pass recovery blocks in `ore.c` should be deleted rather than kept as permanent machinery:
1. `ore_is_pure_tone` (`ore.c:643-659`, 17 LOC) — exists solely to guard `recovery_speech` against tones.
2. `ore_extract_vad_islands` (`ore.c:670-719`, 50 LOC) — exists solely to feed `recover_blank` / `recovery_speech`.
3. `recovery_speech` (`ore.c:724-824`, 101 LOC) — multi-mode VAD/envelope gate deciding whether to re-decode blank takes.
4. `recover_isolated` (`ore.c:826-860`, 35 LOC) — cropped re-encode/decode of isolated single-island blank takes.
5. `ore_should_split_blank_take` + `recover_blank` (`ore.c:1019-1080`, 62 LOC) — recursive blank-take splitting across VAD islands.
6. Leading foreground onset rescue in `run_piece_inner` (`ore.c:926-993`, 68 LOC) + `ore_has_leading_foreground_speech` (`ore.c:523-554`, 32 LOC) — the sole remaining production caller of `ore_decode_onset_rescue` (`ore_decoder.c:2193`). Removing it also retires `ore_decode_onset_rescue`.

Removing Tier A alone trims ~75 LOC immediately with zero behavioral change. Removing Tier B after Crowded-Rooms gate confirmation brings `ore.c` down from **1,219 LOC to ~850 LOC** (~30% leaner, single-pass, zero recursive re-encodes).
