# G-everyday: Blind Quiet-English "Ready-to-Send Without Edits" Eval

Measures how often dictated quiet English can be sent verbatim without manual
edits, split across public CC0 / CC-BY **read** and **spontaneous** clips and
broken down into six error categories:

- `punctuation` (terminal `.`/`?`/`!`, missed/false questions, commas, colons, hyphens)
- `casing` (sentence-initial, pronoun `I`, capitalization drift)
- `numbers` (digits, currencies, times, percentages, spoken-vs-written numbers)
- `names` (declared and mid-sentence proper nouns)
- `negations` (dropped/inserted polarity words such as `not`, `don't`, `never`)
- `asr_word_edits` (word substitutions, deletions, and insertions)

Every metric uses equal speaker weighting with a 5,000-draw speaker-cluster
95% bootstrap confidence interval. Non-CC0 / non-CC-BY entries are refused at
manifest load time.

## Input schemas (JSONL)

Manifest (`manifest.jsonl`), one JSON object per line:

```json
{"clip_id":"en-sp-001","speaker_id":"spk-01","style":"spontaneous","license":"CC0-1.0","reference":"Do not print the posters today.","names":[]}
```

Predictions (`0.70.2.jsonl`, `0.70.3.jsonl`), one JSON object per line:

```json
{"clip_id":"en-sp-001","text":"Do not print the posters today."}
```

## Quick commands

Run built-in verification:

```bash
python3 benchmarks/everyday-english/eval_ready_to_send.py self-test
```

Run blind `0.70.2` vs `0.70.3` comparison (model names masked for judges):

```bash
python3 benchmarks/everyday-english/eval_ready_to_send.py compare \
  --manifest manifest.jsonl \
  --system-a preds-0.70.2.jsonl \
  --system-b preds-0.70.3.jsonl \
  --name-a 0.70.2 \
  --name-b 0.70.3 \
  --blind \
  --blind-key-out sealed-key.json \
  --out-json report.json \
  --out-md report.md
```

Generate a per-clip randomized blind human review sheet:

```bash
python3 benchmarks/everyday-english/eval_ready_to_send.py make-blind-sheet \
  --manifest manifest.jsonl \
  --system-a preds-0.70.2.jsonl \
  --system-b preds-0.70.3.jsonl \
  --out-csv blind-review.csv \
  --key-out sealed-sheet-key.json
```
