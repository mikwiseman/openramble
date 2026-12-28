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
