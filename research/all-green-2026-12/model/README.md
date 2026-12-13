# Stage 1 model diagnostics

Use cached development transcripts to choose the next experiment. No release
decisions are made here. Keep the inputs and the report on the machine that
holds the evaluation data. The command writes aggregate counts, grouped 95%
intervals, paired gaps and input hashes. It emits no transcripts.

From this directory, point the three variables at the voice data root, the
folder containing the remix transcripts and the Greek specialist transcript
folder, respectively.

```sh
uv run --with jiwer==4.0.0 --with numpy python -m unittest test_saved.py
uv run --with jiwer==4.0.0 --with numpy python saved.py \
    --voice "$VOICE_DATA" --remix "$REMIX" --greek2 "$GREEK2" > "$REPORT"
```

Omit `--greek2` if unavailable. Add `--greek2-by-file` if legacy IDs end in
the original audio stem. File order is irrelevant. Duplicate, missing and
explicitly failed decodes stop the comparison. A historical cache may already
have lost error markers. The report hashes transcripts and manifests only.
Re-run the judge on the original audio for any decision.

- N1, N3, N5 and the N6 far-voice diagnostic use the crowd gate. Pause clips
  contain background speech only. N2 uses the real-room development speakers.
  N4 uses the complete recorded-sounds set. The N6 primary test stays sealed.
- The full comparisons use v3 and the blend. The first 100 clips per language
  in available screens also have Unified, Clean Ear and the remix. Compare
  models within a row. The smaller overlap screen is a separate mixture.
- The oracle picks the fewest errors per clip using the correct answer.
  It estimates a limit on choosing one transcript. The medoid picks the
  smallest sum of word edit distances to the other transcripts without access
  to the answer. Ties use input order, so with only two models it returns v3.
- Error counts use the existing scorecard. Report an excess word shared with
  the background only if it has at least four characters. Chance matches can
  occur, so compare with the quiet recording. These matches overlap other
  error counts. In real-room speech without a background transcript there
  is no reliable way to attribute an edit to a bystander.
- Strict Greek applies the engine’s word-final sigma rule to output before
  normalization. Count substitutions missing only final ς separately.
  Keep accents. Use the same rule for every model.
- Resample speakers for real rooms, source recordings for non-speech,
  and sentences for the crowd sets. For a single voice in a pause,
  group by the audible neighbour's sentence. A margin based on few speakers
  describes those speakers only.
