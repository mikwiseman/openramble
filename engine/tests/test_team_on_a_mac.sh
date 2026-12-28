#!/bin/bash
# Exercise the comparison with no compiler, models, recordings or Metal.
set -euo pipefail
work="$(mktemp -d "${TMPDIR:-/tmp}/test-team.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
export work
script="$(dirname "$0")/../scripts/team-on-a-mac.sh"
{
  echo 'set -euo pipefail'
  echo 'state() { :; }'
  echo 'clips=("/x/a one.wav" /x/b.wav /x/c.wav); helpers=(--ear ear); set -- voice ear folder'
  sed -n '/^"\$work\/team-bench"/,$p' "$script"
} > "$work/run"
cat > "$work/team-bench" <<'BENCH'
#!/bin/bash
kind=scribe device=graphics
case $scenario in
  other) kind=ear ;;
  cpu) device=processor ;;
  bench) exit 1 ;;
esac
printf 'open\tear\t9 ms\t%s\nkind\tear\t%s\n' "$device" "$kind"
BENCH
cat > "$work/test-scribe" <<'TEST'
#!/bin/bash
[ "$scenario" != tests ] || exit 1
[ "$scenario" != skipped ] || { echo "graphics processor: NOT TRIED"; echo ok; exit 0; }
echo "graphics processor: checked"
echo ok
TEST
cat > "$work/ore-cli" <<'CLI'
#!/bin/bash
[ "${!#}" = --show-backend ] || exit 2
case $scenario in
  other) echo 'unexpected CLI' >&2; exit 1 ;;
  crash) exit 139 ;;
  unread) echo 'cannot read /x/b.wav' >&2; exit 1 ;;
  missing) exit 0 ;;
esac
device=graphics
[ "${4:-}" != --cpu ] || device=processor
for name in 'a one.wav' b.wav c.wav; do
  words='private words'
  case $scenario in
    empty) words= ;;
    blank) words='   ' ;;
    different) [ "$device" = processor ] && words=changed ;;
    numeric) words=01; [ "$device" = processor ] && words=1 ;;
    fallback) [ "$name" = b.wav ] && device=processor ;;
    short) [ "$name" = c.wav ] && continue ;;
    duplicate) name=b.wav ;;
    cpu_fail) [ "$device" = processor ] && exit 1 ;;
  esac
  printf '%s\t%s\t41\t9\t2\t3\t%s\n' "$name" "$words" "$device"
done
CLI
chmod +x "$work"/{team-bench,test-scribe,ore-cli}
failed=0
for scenario in good other bench cpu tests skipped crash unread missing empty blank different numeric fallback short duplicate cpu_fail; do
  code=0
  scenario="$scenario" /bin/bash "$work/run" > "$work/log" 2>&1 || code=$?
  if grep -q 'private words' "$work/log"; then echo "words leaked"; exit 1; fi
  case $scenario in
    good) [ "$code" = 0 ] && grep -q 'same words in 3 of 3' "$work/log" && continue ;;
    different|numeric) [ "$code" = 0 ] && grep -q 'same words in 0 of 3' "$work/log" && continue ;;
    other) [ "$code" = 0 ] && ! grep -Eq 'same words|unexpected CLI' "$work/log" && continue ;;
    *) [ "$code" != 0 ] && ! grep -q '^done' "$work/log" && continue ;;
  esac
  echo "FAILED $scenario (exit $code)"
  failed=1
done
[ "$failed" = 0 ] && echo 'ok (17 comparisons with stand-ins)'
