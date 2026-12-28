# Some tests hold a promise about time, and a Mac with other work to do breaks
# it for them. A red test gets one more try, and is named either way. Red twice
# is red. So is a crash, and so are more than five red tests at once.

red_tests() {
  sed -nE "s/^Test Case '-\[([A-Za-z0-9_]+\.[A-Za-z0-9_]+) ([A-Za-z0-9_]+)\]' failed.*/\1\/\2/p" "$1" | sort -u
}

# Says which tests were red at first. Fails where a second try means nothing.
name_red_tests() {
  local names count
  if grep -qE "unexpected signal|unexpected exit|Restarting after|Crash:|Test run with [0-9]+ tests.* failed" "$1"; then
    echo "The tests crashed."
    return 1
  fi
  names=$(red_tests "$1")
  [[ -n "$names" ]] || return 0
  count=$(wc -l <<< "$names" | tr -d ' ')
  sed 's/^/  red at first: /' <<< "$names"
  [[ "$count" -le 5 ]]
}

# red_tests_pass_alone <package> <log of the red run>
red_tests_pass_alone() {
  local package="$1" log="$2" names again name
  grep -q "^Test Suite 'All tests' failed" "$log" || return 1
  names=$(red_tests "$log")
  [[ -n "$names" ]] && name_red_tests "$log" || return 1
  again=$(mktemp)
  if ! swift test --skip-build --package-path "Packages/$package" \
       --filter "^($(paste -sd '|' - <<< "$names"))\$" > "$again" 2>&1; then
    cat "$again" >> "$log"
    rm -f "$again"
    return 1
  fi
  while read -r name; do
    grep -qF -- "-[${name%/*} ${name#*/}]' passed" "$again" || { rm -f "$again"; return 1; }
  done <<< "$names"
  rm -f "$again"
  grep -E "Executed [0-9]+ tests, with" "$log" | tail -1
  echo "  green alone, one more try"
}
