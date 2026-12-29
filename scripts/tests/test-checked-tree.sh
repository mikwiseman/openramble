#!/bin/bash
# The note of a green check belongs to exactly the files that were checked.
set -euo pipefail
cd "$(dirname "$0")/../.."
source scripts/lib/checked-tree.sh

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "$1" >&2; exit 1; }
commit() { git -c user.name=test -c user.email=test@example.com commit -qm "$1"; }

cd "$work"
git init -q
echo one > file && git add file && commit one
first=$(checked_tree_note) || fail "a clean tree has a note"
[[ "$first" == "$(checked_tree_note)" ]] || fail "the note changes by itself"
[[ "$first" != "$(WAI_MODELS_ROOT=/models checked_tree_note)" ]] || fail "a run without models counts as one with them"

echo two > file
! checked_tree_note > /dev/null || fail "an uncommitted change has a note"
git add file && commit two
[[ "$first" != "$(checked_tree_note)" ]] || fail "other files have the same note"
echo new > other
! checked_tree_note > /dev/null || fail "a file git doesn't know has a note"
rm other

echo one > file && git add file && commit "one again"
[[ "$first" == "$(checked_tree_note)" ]] || fail "the same files in another commit have another note"
echo "checked trees: 6 checks passed"
