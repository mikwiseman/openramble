#!/bin/zsh
# Generate one direction's sheets with Codex's built-in image generator.
# usage: run.sh <slug> [sheet-name ...]   (no sheet names = all six)
set -u
ROOT="${0:A:h:h}"
slug="$1"; shift
only="${*:-all sheets}"
refs=()
# REFS="a b" attaches those sheets of this slug as style references.
# NOREF=1 skips the default style references, for when the sheets on disk are from an older pass.
# LOG=name keeps this run's log apart, so several runs of one slug can go at once.
log="${LOG:-run}"
if [[ -n "${REFS:-}" ]]; then
  for f in ${=REFS}; do
    [[ -f "$ROOT/out/$slug/$f.png" ]] && refs+=(-i "$ROOT/out/$slug/$f.png")
  done
elif [[ $# -gt 0 && -z "${NOREF:-}" ]]; then
  for f in 1-foundations 2-components; do
    [[ -f "$ROOT/out/$slug/$f.png" ]] && refs+=(-i "$ROOT/out/$slug/$f.png")
  done
fi
mark_note=""
if [[ -n "${ICONREF:-}" || $# -eq 0 || " $* " == *" 6-icons "* ]]; then
  refs+=(-i "$ROOT/gen/current-icon.png")
  mark_note=" One attached image, a black triangle holding white bars on a white rounded square, is not a style reference: it is OpenRamble's app icon today, the mark that the 'kept' icon of the icons sheet redraws in this system."
fi
out="$ROOT/out/$slug"
mkdir -p "$out"
CODEX="${CODEX_APP_CLI:-/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex}"

read -r -d '' PROMPT <<EOF
You are producing design presentation images with your built-in image generation tool (image_gen). Do not use the CLI or API-key fallback, and do not draw anything with code, SVG or HTML.

Read the brief at $ROOT/briefs/$slug.md. It holds image prompts, each between a line "=== SHEET <name>.png ===" and a line "=== END SHEET ===".
Sheets to make in this run: $only.

For each sheet, in the order of the brief:
1. Call image_gen once with that sheet's prompt text passed verbatim. Do not shorten it, paraphrase it or add to it. Landscape 3:2, at the largest size the tool offers.
2. Images attached to this message, and earlier sheets of this thread, are the style reference: colours, typeface and shapes must stay identical to them. They are references only; never edit them.$mark_note
3. Look at the result. Regenerate only for a real defect: misspelled or garbled text, a missing group or screen, a mark drawn as the wrong shape or colour, or things the prompt did not ask for. Do not regenerate for sizes, weights or small differences in layout. At most one retry per sheet; keep the better one.
4. Copy the chosen PNG to $out/<name>.png (overwrite an existing file of that name).

Create no other files. Finish with the saved paths and, for each sheet, one line naming any defect that remains.
EOF

cd "$out" && "$CODEX" exec --json --ephemeral --skip-git-repo-check -s workspace-write -C "$out" "${refs[@]}" -- "$PROMPT" \
  < /dev/null > "$out/$log.jsonl" 2> "$out/$log.err"
echo "$slug exit $? $(ls "$out"/*.png 2>/dev/null | wc -l | tr -d ' ') png"
