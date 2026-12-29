# A complete, green check leaves a note for exactly these files, with this
# Xcode, this Rust, this macOS and these models. A release of the same files on
# the same Mac then doesn't run it a second time. Any other file, even one that
# isn't committed, has no note.

checked_tree_note() {
  local tree
  [[ -z "$(git status --porcelain)" ]] || return 1
  tree=$(git rev-parse 'HEAD^{tree}') || return 1
  printf '%s/.openramble/checked/%s\n' "$HOME" "$(
    {
      echo "$tree"
      xcodebuild -version
      cargo --version
      sw_vers -buildVersion
      echo "${WAI_MODELS_ROOT:-no models}"
    } 2>&1 | shasum -a 256 | cut -c1-40
  )"
}
