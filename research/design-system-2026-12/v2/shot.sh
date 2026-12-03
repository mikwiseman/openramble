#!/bin/zsh
# usage: shot.sh <url-or-file> <out.png> [width] [height] [scale]
# Headless Chrome with a throwaway profile of its own for each call, so several can run at once.
# No window, no focus change. A path is turned into a file:// address; "?theme=dark" may follow it.
# Headless Chrome will not lay a page out narrower than 500 px, so a narrower width is rendered
# inside a frame of that width and the picture is cut to it: a true phone width.
set -e
u="$1"; w="${3:-1400}"; h="${4:-900}"; s="${5:-1}"
if [[ "$u" != http* && "$u" != file:* ]]; then f="${u%%\?*}"; q=""; [[ "$u" == *\?* ]] && q="?${u#*\?}"; u="file://${f:A}$q"; fi
P="$(mktemp -d "${TMPDIR:-/tmp}/bauspiel-shot.XXXXXX")"
ww="$w"
if (( w < 500 )); then
  print -r -- "<!doctype html><meta charset=utf-8><style>html,body{margin:0;background:#888}iframe{display:block;margin:0 auto;border:0;width:${w}px;height:${h}px}</style><iframe src=\"$u\"></iframe>" > "$P/wrap.html"
  u="file://$P/wrap.html"; ww=500
fi
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --disable-gpu --hide-scrollbars \
  --no-first-run --no-default-browser-check --user-data-dir="$P" --allow-file-access-from-files \
  --window-size="$ww,$h" --force-device-scale-factor="$s" \
  --virtual-time-budget=8000 --screenshot="$2" "$u" >/dev/null 2>&1 || true
rm -rf "$P"
[[ -s "$2" ]]
if (( w < 500 )); then sips -c $(( h * s )) $(( w * s )) "$2" >/dev/null 2>&1; fi
