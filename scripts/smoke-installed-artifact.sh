#!/bin/bash
set -euo pipefail

REPOSITORY_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ARTIFACT_ARGUMENT="${1:?Pass OpenRamble.app or the exact OpenRamble DMG}"
if [[ "$ARTIFACT_ARGUMENT" == /* ]]; then
  ARTIFACT="$ARTIFACT_ARGUMENT"
else
  ARTIFACT="$PWD/$ARTIFACT_ARGUMENT"
fi
cd "$REPOSITORY_ROOT"

# shellcheck source=lib/lesson-helper.sh
source scripts/lib/lesson-helper.sh

PROJECT_YML="apps/macos/project.yml"
OFFICIAL_FEED_URL="https://mikwiseman.github.io/openramble/appcast.xml"
PERMANENT_PUBLIC_KEY="9ATQM2BrR8XItn19YR1bHKzPn32SZ2oiyJb3dbqaJOI="

project_value() {
  sed -n "s/^ *$1: *\"\{0,1\}\([^\"]*\)\"\{0,1\} *$/\1/p" "$PROJECT_YML" | head -1
}

EXPECTED_VERSION="${EXPECTED_VERSION:-$(project_value MARKETING_VERSION)}"
EXPECTED_BUILD="${EXPECTED_BUILD:-$(project_value CURRENT_PROJECT_VERSION)}"
EXPECTED_MIN_OS="${EXPECTED_MIN_OS:-14.0}"
EXPECTED_FEED_URL="${EXPECTED_FEED_URL:-$OFFICIAL_FEED_URL}"
EXPECTED_PUBLIC_KEY="${EXPECTED_PUBLIC_KEY:-$PERMANENT_PUBLIC_KEY}"
EXPECTED_APP_NAME="${EXPECTED_APP_NAME:-}"
EXPECTED_BUNDLE_ID="${EXPECTED_BUNDLE_ID:-}"
REQUIRE_DEVELOPER_ID="${REQUIRE_DEVELOPER_ID:-0}"
REQUIRE_OFFLINE_RECOGNITION="${REQUIRE_OFFLINE_RECOGNITION:-0}"
# 1: the image must have the lesson helper. One that is there is always checked.
REQUIRE_LESSON_HELPER="${REQUIRE_LESSON_HELPER:-0}"
# 1: an early version, whose own programs are for Apple silicon alone.
APPLE_SILICON_ONLY="${APPLE_SILICON_ONLY:-0}"

for value_name in EXPECTED_VERSION EXPECTED_BUILD EXPECTED_MIN_OS EXPECTED_FEED_URL EXPECTED_PUBLIC_KEY; do
  [[ -n "${!value_name}" ]] || {
    echo "$value_name is empty; exact artifact verification cannot continue." >&2
    exit 1
  }
done
[[ "$REQUIRE_DEVELOPER_ID" == "0" || "$REQUIRE_DEVELOPER_ID" == "1" ]] || {
  echo "REQUIRE_DEVELOPER_ID accepts only 0 or 1." >&2
  exit 1
}
[[ "$REQUIRE_OFFLINE_RECOGNITION" == "0" || "$REQUIRE_OFFLINE_RECOGNITION" == "1" ]] || {
  echo "REQUIRE_OFFLINE_RECOGNITION accepts only 0 or 1." >&2
  exit 1
}
[[ "$APPLE_SILICON_ONLY" == "0" || "$APPLE_SILICON_ONLY" == "1" ]] || {
  echo "APPLE_SILICON_ONLY accepts only 0 or 1." >&2
  exit 1
}
[[ "$REQUIRE_LESSON_HELPER" == "0" || "$REQUIRE_LESSON_HELPER" == "1" ]] || {
  echo "REQUIRE_LESSON_HELPER accepts only 0 or 1." >&2
  exit 1
}
if [[ "$REQUIRE_DEVELOPER_ID" == "1" && "$REQUIRE_OFFLINE_RECOGNITION" != "1" ]]; then
  echo "Developer ID artifact smoke requires recognition with network denied." >&2
  exit 1
fi

MOUNT_DIRECTORY=""
TEMP_DIRECTORY=""
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
cleanup() {
  if [[ -n "$MOUNT_DIRECTORY" ]]; then
    # Or macOS remembers the app in this image, and can start it at the next login.
    [[ -z "${APP:-}" ]] || "$LSREGISTER" -u "$(cd "$APP" 2>/dev/null && pwd -P)" >/dev/null 2>&1 || true
    # "Resource busy" for a moment after the app in it has ended.
    local pause
    for pause in 1 2 4 0; do
      hdiutil detach "$MOUNT_DIRECTORY" >/dev/null 2>&1 && break
      sleep "$pause"
    done
    rmdir "$MOUNT_DIRECTORY" >/dev/null 2>&1 || true
  fi
  if [[ -n "$TEMP_DIRECTORY" ]]; then
    rm -rf -- "$TEMP_DIRECTORY"
  fi
}
trap cleanup EXIT

if [[ -f "$ARTIFACT" && "$ARTIFACT" == *.dmg ]]; then
  hdiutil verify "$ARTIFACT" >/dev/null
  MOUNT_DIRECTORY=$(mktemp -d -t openramble-dmg-smoke)
  hdiutil attach "$ARTIFACT" -nobrowse -readonly -mountpoint "$MOUNT_DIRECTORY" >/dev/null

  APP_CANDIDATES=()
  while IFS= read -r candidate; do
    APP_CANDIDATES+=("$candidate")
  done < <(find "$MOUNT_DIRECTORY" -maxdepth 1 -type d -name '*.app' -print)
  [[ ${#APP_CANDIDATES[@]} -eq 1 ]] || {
    echo "The DMG must contain exactly one top-level application." >&2
    exit 1
  }
  APP="${APP_CANDIDATES[0]}"
  [[ -L "$MOUNT_DIRECTORY/Applications" ]] || {
    echo "The DMG does not contain the Applications symlink." >&2
    exit 1
  }
  [[ "$(readlink "$MOUNT_DIRECTORY/Applications")" == "/Applications" ]] || {
    echo "The DMG Applications symlink does not point to /Applications." >&2
    exit 1
  }
  while IFS= read -r entry; do
    case "$(basename "$entry")" in
      "$(basename "${APP_CANDIDATES[0]}")"|Applications) ;;
      # How the window of the image looks: scripts/lay-out-dmg.py.
      .background|.DS_Store) ;;
      *)
        echo "Unexpected top-level DMG entry: $(basename "$entry")" >&2
        exit 1
        ;;
    esac
  done < <(find "$MOUNT_DIRECTORY" -mindepth 1 -maxdepth 1 -print)
else
  APP="$ARTIFACT"
fi

[[ -d "$APP" && "$APP" == *.app ]] || {
  echo "Artifact is neither a readable .app nor a readable .dmg: $ARTIFACT" >&2
  exit 1
}

APP_BASENAME="$(basename "$APP" .app)"
if [[ -z "$EXPECTED_APP_NAME" ]]; then
  EXPECTED_APP_NAME="$APP_BASENAME"
fi
[[ "$APP_BASENAME" == "$EXPECTED_APP_NAME" ]] || {
  echo "Invalid app name: expected $EXPECTED_APP_NAME, got $APP_BASENAME." >&2
  exit 1
}

if [[ -z "$EXPECTED_BUNDLE_ID" ]]; then
  case "$EXPECTED_APP_NAME" in
    OpenRamble) EXPECTED_BUNDLE_ID="is.waiwai.dictation" ;;
    OpenRambleDev) EXPECTED_BUNDLE_ID="is.waiwai.dictation.dev" ;;
    *)
      echo "EXPECTED_BUNDLE_ID is required for an unfamiliar app name." >&2
      exit 1
      ;;
  esac
fi

if [[ -n "$MOUNT_DIRECTORY" ]]; then
  EXPECTED_DMG_NAME="$EXPECTED_APP_NAME-$EXPECTED_VERSION.dmg"
  [[ "$(basename "$ARTIFACT")" == "$EXPECTED_DMG_NAME" ]] || {
    echo "Invalid DMG name: expected $EXPECTED_DMG_NAME, got $(basename "$ARTIFACT")." >&2
    exit 1
  }
fi

PLIST="$APP/Contents/Info.plist"
plist_value() {
  /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null || true
}

# A diagnostics build writes durable per-take records for one machine. It is
# built deliberately, with the same identifier and signature as a release so
# the Accessibility grant survives — which is exactly why the artifact has to
# be checked here rather than trusted to the shell that produced it.
DIAGNOSTICS_MARKER=$(plist_value "OpenRambleDiagnostics")
[[ -z "$DIAGNOSTICS_MARKER" ]] || {
  echo "This is a diagnostics build (OpenRambleDiagnostics=$DIAGNOSTICS_MARKER); it must not be distributed." >&2
  exit 1
}
expect_plist() {
  local key="$1" expected="$2" actual
  actual=$(plist_value "$key")
  [[ "$actual" == "$expected" ]] || {
    echo "Invalid $key: expected '$expected', got '${actual:-missing}'." >&2
    exit 1
  }
}

expect_plist CFBundleExecutable "$EXPECTED_APP_NAME"
expect_plist CFBundleIdentifier "$EXPECTED_BUNDLE_ID"
expect_plist CFBundleShortVersionString "$EXPECTED_VERSION"
expect_plist CFBundleVersion "$EXPECTED_BUILD"
expect_plist LSMinimumSystemVersion "$EXPECTED_MIN_OS"
expect_plist LSUIElement true
expect_plist SUFeedURL "$EXPECTED_FEED_URL"
expect_plist SUPublicEDKey "$EXPECTED_PUBLIC_KEY"
expect_plist SUEnableAutomaticChecks true
expect_plist SUSendProfileInfo false
expect_plist SUAllowsAutomaticUpdates false

EXECUTABLE="$APP/Contents/MacOS/$EXPECTED_APP_NAME"
[[ -x "$EXECUTABLE" ]] || { echo "No executable: $EXECUTABLE" >&2; exit 1; }
CLI="$APP/Contents/MacOS/openramble-cli"
[[ -x "$CLI" ]] || { echo "No CLI executable: $CLI" >&2; exit 1; }
# This Mac's own half of the universal binary, and no other. Both halves are
# checked without running them (slices, minimum system, signature), and CI's
# "Intel Mac" job builds and runs the Intel half on an Intel Mac. Until 0.42.1
# the Intel half was run here under Rosetta. macOS 27 files that under Legacy
# Software, against OpenRamble's own bundle identifier, and tells the person
# at this Mac that OpenRamble "includes a component that will not open in
# macOS 28". hw.optional.arm64 and not `uname -m`, which answers x86_64 from
# inside a translated shell.
if [[ "$(sysctl -n hw.optional.arm64 2>/dev/null)" == "1" ]]; then
  HOST_ARCH=arm64
else
  HOST_ARCH=x86_64
fi
for architecture in "$HOST_ARCH"; do
  /usr/bin/arch -"$architecture" "$CLI" --help >/dev/null
  # A malformed question must fail parsing. Even an old binary must find no running app here.
  status=0
  OPENRAMBLE_ASSUME_RUNNING=0 OPENRAMBLE_LISTEN_BUNDLE_ID=is.waiwai.no-such-test-app \
    /usr/bin/arch -"$architecture" "$CLI" listen --from Assistant --json >/dev/null 2>&1 || status=$?
  [[ "$status" == 64 ]] || { echo "Expected a usage error for --from without --question" >&2; exit 1; }
done
MCP_HELPER="$APP/Contents/MacOS/openramble-mcp"
[[ ! -e "$MCP_HELPER" ]] || { echo "Unexpected MCP helper: $MCP_HELPER" >&2; exit 1; }
RETIRED_WORKER="$APP/Contents/MacOS/openramble-asr-worker"
[[ ! -e "$RETIRED_WORKER" ]] || { echo "Unexpected retired ASR worker: $RETIRED_WORKER" >&2; exit 1; }
RETIRED_RUNTIME="$APP/Contents/Frameworks/CTranscribe.framework"
[[ ! -e "$RETIRED_RUNTIME" ]] || { echo "Unexpected retired runtime: $RETIRED_RUNTIME" >&2; exit 1; }

# The helper that teaches Ramble its owner's voice. An app without it is whole
# and does not offer lessons; half of it is a fault.
LESSONS="$APP/$LESSON_PROGRAM"
if [[ -e "$LESSONS" ]]; then
  HAS_LESSONS=1
  LESSONS_SUMMARY="arm64 alone"
  check_lesson_helper "$LESSONS" "$APP/$LESSON_KERNELS" "$EXPECTED_MIN_OS"
else
  HAS_LESSONS=0
  LESSONS_SUMMARY="not in this image"
  [[ "$REQUIRE_LESSON_HELPER" == "0" ]] || { echo "No lesson helper: $LESSONS" >&2; exit 1; }
  [[ ! -e "$APP/$LESSON_KERNELS" ]] || { echo "Kernels without their lesson helper: $APP/$LESSON_KERNELS" >&2; exit 1; }
fi

SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
SPARKLE_VERSION="$SPARKLE/Versions/B"
NESTED_CODE_COMPONENTS=(
  "$CLI"
  "$SPARKLE_VERSION/XPCServices/Installer.xpc"
  "$SPARKLE_VERSION/XPCServices/Downloader.xpc"
  "$SPARKLE_VERSION/Autoupdate"
  "$SPARKLE_VERSION/Updater.app"
  "$SPARKLE"
)
if [[ "$HAS_LESSONS" == "1" ]]; then
  NESTED_CODE_COMPONENTS+=("$LESSONS")
fi

codesign --verify --strict --verbose=2 "$APP"
for component in "${NESTED_CODE_COMPONENTS[@]}"; do
  [[ -e "$component" ]] || {
    echo "Missing expected nested code component: $component" >&2
    exit 1
  }
  codesign --verify --strict --verbose=2 "$component"
done

app_signature_identifier=$(codesign -dvv "$APP" 2>&1 \
  | sed -n 's/^Identifier=//p' | head -1)
[[ "$app_signature_identifier" == "$EXPECTED_BUNDLE_ID" ]] || {
  echo "Invalid application signature identifier: $app_signature_identifier" >&2
  exit 1
}
cli_signature_identifier=$(codesign -dvv "$CLI" 2>&1 \
  | sed -n 's/^Identifier=//p' | head -1)
[[ "$cli_signature_identifier" == "$EXPECTED_BUNDLE_ID.cli" ]] || {
  echo "Invalid CLI signature identifier: $cli_signature_identifier" >&2
  exit 1
}

if [[ "$HAS_LESSONS" == "1" ]]; then
  lessons_signature=$(codesign -dvv "$LESSONS" 2>&1)
  grep -Fxq "Identifier=$EXPECTED_BUNDLE_ID.lessons" <<< "$lessons_signature" || {
    echo "Invalid lesson helper signature identifier:" >&2
    sed -n 's/^Identifier=/  /p' <<< "$lessons_signature" >&2
    exit 1
  }
  grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\(([a-z-]+,)*runtime(,[a-z-]+)*\)' <<< "$lessons_signature" || {
    echo "The lesson helper is signed without the hardened runtime." >&2
    exit 1
  }
  lessons_entitlements=$(codesign -d --entitlements :- "$LESSONS" 2>/dev/null || true)
  [[ -z "$lessons_entitlements" ]] || {
    echo "The lesson helper must have no entitlements, got:" >&2
    echo "$lessons_entitlements" >&2
    exit 1
  }

  # The promise about it: MLX brings code for sockets, and the helper shuts the
  # network for itself before anything else. Here the finished program, as it
  # was signed, tries to reach this Mac and a public address, and macOS has to
  # refuse both. Not under sandbox-exec: a process that is in a sandbox already
  # can't enter a second one, and the helper would stop. Never on an Intel Mac,
  # which has no half of it to run.
  if [[ "$HOST_ARCH" == "arm64" ]]; then
    LESSONS_STATUS=0
    LESSONS_ANSWER=$("$LESSONS" --check-network </dev/null 2>&1) || LESSONS_STATUS=$?
    if [[ "$LESSONS_STATUS" != "0" ]] || ! grep -Fxq "network shut" <<< "$LESSONS_ANSWER"; then
      echo "The lesson helper did not prove that its network is shut (code $LESSONS_STATUS):" >&2
      echo "$LESSONS_ANSWER" >&2
      exit 1
    fi
    LESSONS_SUMMARY="arm64 alone, opened no connection when it tried"
  fi
fi

audio_input_entitlement=$(
  codesign -d --entitlements :- "$APP" 2>/dev/null \
    | /usr/bin/plutil -extract 'com\.apple\.security\.device\.audio-input' raw -o - - 2>/dev/null \
    || true
)
[[ "$audio_input_entitlement" == "true" ]] || {
  echo "The signature does not contain com.apple.security.device.audio-input=true." >&2
  exit 1
}

camera_entitlement=$(
  codesign -d --entitlements :- "$APP" 2>/dev/null \
    | /usr/bin/plutil -extract 'com\.apple\.security\.device\.camera' raw -o - - 2>/dev/null \
    || true
)
[[ "$camera_entitlement" == "true" ]] || {
  echo "The signature does not contain com.apple.security.device.camera=true." >&2
  exit 1
}

if [[ "$REQUIRE_DEVELOPER_ID" == "1" ]]; then
  APP_AUTHORITY=$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)
  [[ "$APP_AUTHORITY" == Developer\ ID\ Application:* ]] || {
    echo "The mounted application is not Developer ID signed: ${APP_AUTHORITY:-ad-hoc}." >&2
    exit 1
  }
  for component in "${NESTED_CODE_COMPONENTS[@]}"; do
    COMPONENT_AUTHORITY=$(codesign -dvv "$component" 2>&1 \
      | sed -n 's/^Authority=//p' | head -1)
    [[ "$COMPONENT_AUTHORITY" == "$APP_AUTHORITY" ]] || {
      echo "Nested code is not signed by the application identity: $component" >&2
      exit 1
    }
  done
  if [[ -n "$MOUNT_DIRECTORY" ]]; then
    codesign --verify --verbose=2 "$ARTIFACT"
    DMG_AUTHORITY=$(codesign -dvv "$ARTIFACT" 2>&1 | sed -n 's/^Authority=//p' | head -1)
    [[ "$DMG_AUTHORITY" == "$APP_AUTHORITY" ]] || {
      echo "The DMG is not signed by the application identity." >&2
      exit 1
    }
  fi
fi

while IFS= read -r binary; do
  file "$binary" | grep -q 'Mach-O' || continue
  codesign --verify --strict --verbose=2 "$binary"
  # The one exception, by its full path. It was held to arm64 alone above.
  [[ "$binary" != "$LESSONS" ]] || continue
  archs=$(lipo -archs "$binary")
  [[ "$archs" == "arm64 x86_64" || "$archs" == "x86_64 arm64" \
     || ( "$APPLE_SILICON_ONLY" == "1" && "$archs" == "arm64" ) ]] || {
    echo "Not universal arm64/x86_64: $binary ($archs)" >&2
    exit 1
  }
done < <(find "$APP" -type f)

OWN_SLICES=(arm64 x86_64)
[[ "$APPLE_SILICON_ONLY" == "0" ]] || OWN_SLICES=(arm64)
for architecture in "${OWN_SLICES[@]}"; do
  for binary in "$EXECUTABLE" "$CLI"; do
    minos=$(vtool -arch "$architecture" -show-build "$binary" | awk '/minos/{print $2; exit}')
    [[ "$minos" == "$EXPECTED_MIN_OS" ]] || {
      echo "Invalid $architecture minOS for $binary: expected $EXPECTED_MIN_OS, got $minos." >&2
      exit 1
    }
  done
done

for resource in \
  LICENSE NOTICE THIRD_PARTY_LICENSES.md model-manifest.json \
  Sparkle-LICENSE.txt Parakeet-CC-BY-4.0.txt ore-NOTICE.txt \
  Onest.ttf Onest-OFL.txt
do
  [[ -s "$APP/Contents/Resources/$resource" ]] || {
    echo "No required resource: $resource" >&2
    exit 1
  }
done

if [[ "$HAS_LESSONS" == "1" && ! -s "$APP/$LESSON_LICENSES" ]]; then
  echo "No licences of the lesson helper: $APP/$LESSON_LICENSES" >&2
  exit 1
fi

if [[ "$REQUIRE_OFFLINE_RECOGNITION" == "1" ]]; then
  # The CLI resolves the engine folder from this root exactly as a user's run
  # would, so the packaged manifest and store path are exercised, not bypassed.
  MODELS_ROOT="${WAI_MODELS_ROOT:-$HOME/Library/Application Support/OpenRamble/Models}"

  TEMP_DIRECTORY=$(mktemp -d -t openramble-offline-smoke)
  FIXTURE="${WAI_PACKAGED_WORKER_FIXTURE:-}"
  EXPECTED_TEXT="${WAI_EXPECTED_TEXT:-Checking work without the Internet}"
  if [[ -z "$FIXTURE" ]]; then
    say -v Samantha -o "$TEMP_DIRECTORY/probe-en.aiff" "$EXPECTED_TEXT"
    afconvert -f WAVE -d LEI16@16000 -c 1 \
      "$TEMP_DIRECTORY/probe-en.aiff" "$TEMP_DIRECTORY/probe-en.wav"
    FIXTURE="$TEMP_DIRECTORY/probe-en.wav"
  elif [[ -z "${WAI_EXPECTED_TEXT:-}" ]]; then
    echo "WAI_EXPECTED_TEXT is required with a custom offline fixture." >&2
    exit 64
  fi
  [[ -f "$FIXTURE" ]] || { echo "No offline fixture: $FIXTURE" >&2; exit 1; }

  PROFILE="$TEMP_DIRECTORY/no-network.sb"
  cat > "$PROFILE" <<'PROFILE_END'
(version 1)
(allow default)
(deny network*)
PROFILE_END

  # Positive control: this exact sandbox profile must turn a local connect into
  # EPERM. A missing or ignored sandbox is therefore a hard failure, not a pass.
  sandbox-exec -f "$PROFILE" /usr/bin/python3 -c \
    'import errno,socket,sys
try:
    socket.socket().connect(("127.0.0.1", 9))
except PermissionError as error:
    sys.exit(0 if error.errno == errno.EPERM else 2)
except OSError:
    sys.exit(3)
sys.exit(4)'
  echo "Deny-network sandbox positive control passed (connect returned EPERM)."

  # Exercise the CLI from this artifact, including its embedded runtime.
  # Building a separate benchmark here would miss broken packaging.
  # Its support folder is this run's own: the real one holds the lock and the
  # voices of the Ramble somebody may be dictating into.
  for architecture in "$HOST_ARCH"; do
    CLI_STATUS=0
    OPENRAMBLE_SUPPORT_ROOT="$TEMP_DIRECTORY/support" WAI_MODELS_ROOT="$MODELS_ROOT" sandbox-exec -f "$PROFILE" /usr/bin/arch -"$architecture" "$CLI" "$FIXTURE" \
      > "$TEMP_DIRECTORY/transcript-$architecture.txt" 2> "$TEMP_DIRECTORY/diagnostics.txt" || CLI_STATUS=$?
    if [[ "$CLI_STATUS" != "0" ]]; then
      echo "The packaged $architecture CLI failed with network access denied (code $CLI_STATUS):" >&2
      sed 's/^/  /' "$TEMP_DIRECTORY/diagnostics.txt" >&2
      exit "$CLI_STATUS"
    fi
    if ! grep -Fqi "$EXPECTED_TEXT" "$TEMP_DIRECTORY/transcript-$architecture.txt"; then
      echo "The packaged $architecture CLI did not recognize the expected phrase. Recognized:" >&2
      sed 's/^/  /' "$TEMP_DIRECTORY/transcript-$architecture.txt" >&2
      exit 1
    fi
    echo "$architecture recognition succeeded with network access denied by macOS."
  done
  WAI_MODELS_ROOT="$MODELS_ROOT" sandbox-exec -f "$PROFILE" /usr/bin/python3 \
    scripts/tests/test-cli-transcription.py --cli "$CLI" --audio "$FIXTURE"
fi

echo "Installed artifact smoke: exact identity/version/build/feed/key/minOS, ${OWN_SLICES[*]} code ($HOST_ARCH run here), mounted DMG layout, embedded inference runtime and CLI, entitlement, signature and resources OK. Lesson helper: $LESSONS_SUMMARY."
