#!/bin/bash
# OpenRamble on the 151 public clips of Voice Arena's Dictation Bench: the model's text, then
# the app's own text pipeline, ready for the judge.
#
#   ./boards/dictation_bench.sh [asr-bench binary]
#
# The clips are VoiceArena/Dictation_Dataset at ab671bb2 (CC BY-NC 4.0, test only), already
# converted to 16 kHz WAV with inputs.json in ~/.openramble/voice/boards/dictation-bench.
# Waits while ~/.openramble/release-window exists. Writes there:
#   raw.jsonl              what the speech model wrote, through asr-bench (the app's path)
#   drafts-prose.json      the shipping text pipeline in prose mode, as document apps get it
#   drafts-verbatim.json   the same in verbatim mode
# The text pipeline runs through core/conformance/generator, which is the shipping Swift code.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../../.." && pwd)"
bench_dir="$HOME/.openramble/voice/boards/dictation-bench"
asr_bench="${1:-$HOME/.openramble/voice/level/build-both/release/asr-bench}"
while [ -e "$HOME/.openramble/release-window" ]; do sleep 30; done

cd "$here/../train"
source env.sh
python3 - "$asr_bench" "$bench_dir" <<'EOF'
import sys
from pathlib import Path
import engine_run
bench, folder = sys.argv[1], Path(sys.argv[2])
engine_run.ASR_BENCH = Path(bench)
sys.argv = ["engine_run.py", "asr-bench", "--model-dir", str(engine_run.ROOT / "shipped-link"),
            "--manifest", str(folder / "clips.json"), "--out", str(folder / "raw.jsonl")]
import json
rows = json.loads((folder / "inputs.json").read_text())["dictation_bench"]
(folder / "clips.json").write_text(json.dumps(rows, ensure_ascii=False))
raise SystemExit(engine_run.main())
EOF

python3 - "$bench_dir" <<'EOF'
import json, sys
from pathlib import Path
folder = Path(sys.argv[1])
rows = [json.loads(line) for line in (folder / "raw.jsonl").read_text().splitlines() if line.strip()]
for mode in ("prose", "verbatim"):
    cases = [{"name": r.get("id") or r.get("fixture"), "dictionary": [], "allowPressReturnCommand": False,
              "phoneticMatching": True, "mode": mode, "input": r.get("text", "")} for r in rows]
    (folder / f"corpus-{mode}.json").write_text(json.dumps(cases, ensure_ascii=False))
EOF

swift build -c release --package-path "$repo/core/conformance/generator" --scratch-path "$bench_dir/generator-build" 2>&1 | tail -2
generator="$(find "$bench_dir/generator-build" -type f -name GenerateFixtures -perm +111 | head -1)"
for mode in prose verbatim; do
  "$generator" "$bench_dir/corpus-$mode.json" "$bench_dir/drafts-$mode.json"
done
python3 - "$bench_dir" <<'EOF'
import json, sys
from pathlib import Path
folder = Path(sys.argv[1])
raw = {(json.loads(l).get("id") or json.loads(l).get("fixture")): json.loads(l).get("text", "")
       for l in (folder / "raw.jsonl").read_text().splitlines() if l.strip()}
for mode in ("prose", "verbatim"):
    out = json.loads((folder / f"drafts-{mode}.json").read_text())
    changed = sum(f["text"] != raw[f["name"]] for f in out)
    print(f"{mode}: {len(out)} drafts, the pipeline changed {changed}")
EOF
