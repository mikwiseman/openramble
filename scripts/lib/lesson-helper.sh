#!/bin/bash
# Where ramble-lessons, the program behind "Learn my voice", lies inside the
# application, and what it has to be. Sourced by the scripts that build and
# check it, and by the Debug build phase in apps/macos/project.yml.
#
# The program is in Contents/MacOS, beside the command-line tool. Its kernels
# for the graphics processor are in Contents/Resources: MLX looks from the
# program's own folder for
#   ../Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib
# (load_default_library in mlx/backend/metal/device.cpp), and what lies in
# Resources is sealed by the application's signature like a picture. A file
# beside the program would count as code: codesign keeps the signature of such
# a file in extended attributes, which a ZIP or a copy can lose.

LESSON_PROGRAM="Contents/MacOS/ramble-lessons"
LESSON_KERNELS="Contents/Resources/mlx-swift_Cmlx.bundle"
LESSON_LICENSES="Contents/Resources/lessons-LICENSES.txt"

# Whether a release has the helper: 1 or 0. LESSON_HELPER says so, and otherwise the
# clips do that a lesson cannot begin without. While no manifest names them, the
# app offers no lessons and the program would only lie there.
lesson_helper_wanted() {
  local clips=Packages/LocalASR/Sources/LocalASR/Resources/lesson-company-manifest.json
  if [[ -n "${LESSON_HELPER:-}" ]]; then
    echo "$LESSON_HELPER"
  elif [[ -f "$clips" ]]; then
    echo 1
  else
    echo 0
  fi
}

# take_lesson_helper_out <application>
take_lesson_helper_out() {
  rm -rf "${1:?}/$LESSON_PROGRAM" "${1:?}/$LESSON_KERNELS" "${1:?}/$LESSON_LICENSES"
}

# put_lesson_helper_in <folder from build-lesson-helper.sh> <application>
put_lesson_helper_in() {
  take_lesson_helper_out "$2" \
    && cp "$1/ramble-lessons" "$2/$LESSON_PROGRAM" \
    && cp -R "$1/mlx-swift_Cmlx.bundle" "$2/$LESSON_KERNELS" \
    && cp "$1/lessons-LICENSES.txt" "$2/$LESSON_LICENSES"
}

# The oldest macOS that a Metal library runs on, such as 14.0. Its file says so
# in bytes 11 to 15: the system, 0x81 for macOS, and two numbers.
metal_library_min_os() {
  od -An -tu1 -j11 -N5 "$1" \
    | awk '$1 == 129 { print ($2 + 256 * $3) "." ($4 + 256 * $5) }'
}

# check_lesson_helper <program> <bundle with the kernels> <minimum macOS>
#
# The one program here that is for Apple silicon only, because MLX is. The app
# does not offer lessons on an Intel Mac and never opens it there.
check_lesson_helper() {
  local program="$1" library="$2/Contents/Resources/default.metallib" min_os="$3"
  local archs minos kernels

  [[ -x "$program" ]] || { echo "No lesson helper: $program" >&2; return 1; }
  archs=$(lipo -archs "$program")
  [[ "$archs" == "arm64" ]] || {
    echo "The lesson helper must be arm64 and nothing else, got: $archs" >&2
    return 1
  }
  minos=$(vtool -arch arm64 -show-build "$program" | awk '/minos/{print $2; exit}')
  [[ "$minos" == "$min_os" ]] || {
    echo "The lesson helper must run on macOS $min_os, got ${minos:-nothing}." >&2
    return 1
  }

  [[ -s "$library" ]] || {
    echo "The lesson helper has no kernels, so MLX would stop at its first sum: $library" >&2
    return 1
  }
  kernels=$(metal_library_min_os "$library")
  if [[ -z "$kernels" ]] || awk "BEGIN { exit !($kernels > $min_os) }"; then
    echo "The kernels must run on macOS $min_os, got ${kernels:-no version for macOS}." >&2
    return 1
  fi
}
