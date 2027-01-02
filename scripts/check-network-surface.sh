#!/bin/bash
# Tests the core promise of the product: the network is only used where
# this is declared to the user.
#
# Exactly three places in the Mac app may reach the network:
# • ModelDownloading.swift — downloading a model using a button, the teacher
#   of "Learn my voice" among them
# • SparkleUpdater.swift — update checks (on by default, can be turned off)
#   and update downloads, which always need a click
# • RambleDevices/Nearby.swift — the person's own devices on the local network,
#   once they have added one; held to that network below
#
# The Mac app's helper that teaches Ramble a voice (Packages/LessonHelper) has
# none. MLX, which it is built on, brings code for sockets, so the helper shuts
# the network for itself before anything else, and that is held to below.
#
# The iPhone app has two: the same Nearby.swift, and
# apps/ios/OpenRamble/System/ModelDownload.swift, the model download the person
# starts with a tap, run as a background transfer so it carries on when they
# leave the app. Its widget extension and the OpenRambleKit package have none.
#
# The iPhone keyboard hears through a web view, because iOS gives a keyboard no
# other microphone. apps/ios/Keyboard/WebMicrophone.swift is the one file that
# may name one, it is no network place, and it is held to that below: the page
# is a constant that forbids every load, it is never opened from an address,
# and every other symbol on the list is as forbidden there as anywhere.
#
# The Linux transcription server (apps/cli) accepts connections and makes
# none: exactly one file, apps/cli/src/listen.rs, may name a socket, and it
# may only listen; unsafe code is forbidden and the dependencies are an
# allowlist. ffmpeg, the one program the server runs, is started only from
# apps/cli/src/decode.rs, and only with a file-only protocol whitelist.
#
# The page of the Windows and Linux app (apps/desktop/ui) is no network place:
# every file of it is read here, and the policy in tauri.conf.json, which lets
# it reach the app's own side and nothing else, is pinned word for word.
#
# The browser version (web/ramble) is held twice: here, where only model.js may
# ask another server for anything, and in the browser, by the policy in
# index.html, which allows no address but the page's own and the model's.
#
# The recording app (web/voices) is no part of Ramble. It asks no server for
# anything: a person sends the file that it makes. It is held to that below.
#
# Two local-file asset wrappers are allowlisted without being network places:
# LocalRecordingAsset.swift and LocalAudioAsset.swift are the only spellings of
# `AVURLAsset(` in the repo, and both refuse anything but a local file URL with
# external references forbidden, so playback or decoding can never turn into a fetch.
#
# Everything else is a violation. The list of characters is wider than the obvious URLSession:
# You can download data from Foundation in a good dozen ways, and each of them
# would quietly turn “works on an airplane” into a lie.

set -euo pipefail
cd "$(dirname "$0")/.."

# Files that are allowed by the network.
ALLOWED='^(Packages/LocalASR/Sources/LocalASR/ModelDownloading\.swift|Packages/LocalASR/Sources/LocalASR/LocalAudioAsset\.swift|apps/macos/OpenRamble/System/SparkleUpdater\.swift|apps/macos/OpenRamble/System/LocalRecordingAsset\.swift|apps/ios/OpenRamble/System/ModelDownload\.swift|Packages/RambleCoreFFI/Sources/RambleDevices/Nearby\.swift)$'

# We only check the shipping code. The tests intentionally create a URLSession, read
# local fixture files via Data(contentsOf:) and raise control-connect;
# consider these seams to be the network surface of the product - a false PASS/FAIL signal.
SHIPPING_PATHS=(
  Packages/DictationCore/Sources
  Packages/LocalASR/Sources
  Packages/VoiceLessons/Sources
  Packages/LessonHelper/Sources
  Packages/RambleCoreFFI/Sources/RambleDevices
  apps/macos/OpenRamble
  apps/macos/OpenRambleCLI
  apps/ios/OpenRamble
  apps/ios/Kit/Sources
  apps/ios/Widgets
  apps/ios/Share
  apps/ios/Keyboard
  apps/ios/Watch
  apps/ios/WatchWidgets
)

# The one file that may name a web view: the iPhone keyboard's microphone.
WEB_MICROPHONE='apps/ios/Keyboard/WebMicrophone.swift'

# Symbols that can go online.
FORBIDDEN='URLSession|import[[:space:]]+Network|NWConnection|NWBrowser|NWListener|CFNetwork|CFStream|NSNetService|NSURLConnection'
# Silent download methods: These initializers take a URL and silently go to the network.
# `AVURLAsset(` is the other spelling of the same silent fetch; without it the
# line above reads as complete while an export path walks straight past it.
FORBIDDEN+='|Data\(contentsOf:|String\(contentsOf:|NSAttributedString\(url:|NSImage\(contentsOf:|AVAsset\(url:|AVURLAsset\('
# Sending speech to Apple servers is directly contrary to the purpose of the product.
FORBIDDEN+='|SFSpeechRecognizer'
# Synchronization between devices: data should not get here either.
FORBIDDEN+='|NSUbiquitousKeyValueStore|CKContainer|CKDatabase'
# Loading models past our manifest.
FORBIDDEN+='|MLModelCollection'
# A web view comes last, so the file that may name one is still held to
# everything above.
FORBIDDEN_IN_WEB_MICROPHONE="$FORBIDDEN"
FORBIDDEN+='|WKWebView|import[[:space:]]+WebKit'

status=0

echo "Checking network symbols..."
while IFS= read -r hit; do
  file="${hit%%:*}"
  if [[ "$file" =~ $ALLOWED ]]; then
    continue
  fi
  if [[ "$file" == "$WEB_MICROPHONE" ]] && ! grep -qE "$FORBIDDEN_IN_WEB_MICROPHONE" <<< "${hit#*:*:}"; then
    continue
  fi
  if [[ $status -eq 0 ]]; then
    echo ""
    echo "VIOLATION: network outside permitted locations."
    status=1
  fi
  echo "  $hit"
done < <(grep -rnE "$FORBIDDEN" "${SHIPPING_PATHS[@]}" 2>/dev/null \
  | grep -v '^Binary' \
  | grep -vE ':[0-9]+: *//' \
  | grep -vE 'URLSessionModelDownloader\(\)|: ModelDownloading' \
  || true)

# The helper behind "Learn my voice" reads what a person said, and is built on a
# library that can talk to other computers: MLX always has its ring, and JACCL
# unless it is switched off. So its own code is read above like the app's, with
# no exception, and four more things are pinned here: it shuts the network
# before any other line of it runs, the shutting is the one macOS enforces,
# JACCL stays out, and nothing new comes in with a dependency. On the finished
# program, build-lesson-helper.sh looks for the same, and
# smoke-installed-artifact.sh has it try to connect.
LESSON_HELPER=Packages/LessonHelper
echo "Checking the helper that learns a voice..."
lesson_violation() {
  if [[ $status -eq 0 ]]; then
    echo ""
    echo "VIOLATION: the helper that learns a voice could reach the network."
    status=1
  fi
  echo "  $1"
}
for folder in "$LESSON_HELPER/Sources" Packages/VoiceLessons/Sources; do
  [[ -d "$folder" ]] || lesson_violation "$folder is not there, so nobody has read it"
done
# Ways out that need no name from the list above: the sockets of C, other
# programs, and MLX's own way to other computers. main.swift may name socket and
# connect, because --check-network tries both after the shut.
LESSON_FORBIDDEN='\b(socket|connect|getaddrinfo|gethostbyname|popen|system|posix_spawnp?|fork|execve?|execvp|dlopen)[[:space:]]*\(|\bProcess\(|MLXDistributed|@main\b'
while IFS= read -r hit; do
  code="${hit#*:*:}"
  if [[ "$hit" == "$LESSON_HELPER/Sources/ramble-lessons/main.swift:"* ]]; then
    code=$(sed -E 's/(^|[^A-Za-z0-9_])(socket|connect)[[:space:]]*\(/\1/g' <<< "$code")
    grep -qE "$LESSON_FORBIDDEN" <<< "$code" || continue
  fi
  lesson_violation "$hit"
done < <(grep -rnE "$LESSON_FORBIDDEN" "$LESSON_HELPER/Sources" Packages/VoiceLessons/Sources 2>/dev/null \
  | grep -vE ':[0-9]+: *//' || true)

# The first line of main.swift that is no import and no comment. One that is
# only compiled sometimes, inside an #if, does not count.
first=$(awk '
  inside { if ($0 !~ /\*\/[ \t]*$/) next; inside = 0; next }
  /^[ \t]*\/\*/ && !/\*\// { inside = 1; next }
  /^[ \t]*(\/\/.*)?$/ { next }
  /^(@[A-Za-z]+ )?import [A-Za-z.]+[ \t]*(\/\/.*)?$/ { next }
  /^#if (canImport|os)\([A-Za-z]+\)$/ { depth++; next }
  /^#else$/ { next }
  /^#endif$/ { depth--; next }
  { print (depth ? "inside an #if: " : "") $0; exit }
' "$LESSON_HELPER/Sources/ramble-lessons/main.swift" 2>/dev/null || true)
[[ "$first" == 'guard lesson_shut_network() == 0 else {'* ]] \
  || lesson_violation "main.swift no longer shuts the network first, but begins with: ${first:-nothing}"
while IFS= read -r hit; do
  lesson_violation "the shut is replaced by another function of its name: $hit"
done < <(grep -rnE 'func[[:space:]]+lesson_shut_network' "$LESSON_HELPER/Sources" Packages/VoiceLessons/Sources 2>/dev/null || true)

quiet=$(grep -vE '^[[:space:]]*//' "$LESSON_HELPER/Sources/LessonQuiet/LessonQuiet.c" 2>/dev/null || true)
for required in \
  '#ifdef __APPLE__' \
  'int shut = sandbox_init("(version 1)(allow default)(deny network*)", 0, &why);' \
  'return shut;'; do
  grep -qF -- "$required" <<< "$quiet" || lesson_violation "LessonQuiet.c no longer has the line '$required'"
done

manifest=$(grep -vE '^[[:space:]]*//' "$LESSON_HELPER/Package.swift" 2>/dev/null || true)
grep -qE '\.package\(url: "https://github\.com/ml-explore/mlx-swift", exact: "[0-9.]+", traits: \[\]\)' <<< "$manifest" \
  || lesson_violation "Package.swift no longer takes one exact mlx-swift with traits: []"
if grep -qF 'JACCL' <<< "$manifest"; then
  lesson_violation "Package.swift switches on JACCL, MLX's way to other computers"
fi
# A new dependency is added here in the same review as the code that needs it.
while IFS= read -r source; do
  case "$source" in
    'url: "https://github.com/ml-explore/mlx-swift"' | \
    'url: "https://github.com/apple/swift-numerics"' | \
    'path: "../VoiceLessons"' | 'path: "../../engine"') ;;
    *) lesson_violation "Package.swift takes something that is not on this list: $source" ;;
  esac
done < <(grep -E '\.package\(' <<< "$manifest" | grep -oE '(url|path|id): *"[^"]*"' || true)
if grep -vE '^[[:space:]]*//' Packages/VoiceLessons/Package.swift 2>/dev/null | grep -F '.package(' > /dev/null; then
  lesson_violation "VoiceLessons, which the app and the helper share, takes a dependency"
fi

# The way to the person's other devices stays on the local network: nothing
# looks up a name on the internet, the mobile connection is out, and both the
# call and the answer ask first whether the address is a local one.
APPLE_NEARBY=Packages/RambleCoreFFI/Sources/RambleDevices/Nearby.swift
if [[ -f "$APPLE_NEARBY" ]]; then
  echo "Checking the connection to the person's other devices..."
  apple_nearby_violation() {
    if [[ $status -eq 0 ]]; then
      echo ""
      echo "VIOLATION: the connection to nearby devices could leave the local network."
      status=1
    fi
    echo "  $APPLE_NEARBY: $1"
  }
  while IFS= read -r hit; do
    apple_nearby_violation "names a way to the internet: $hit"
  done < <(grep -nE 'https?:|URL|NWEndpoint\.Host\(|host: "|\.name\(|NWConnection\(host|includePeerToPeer|domain: nil' "$APPLE_NEARBY" \
    | grep -vE '^[0-9]+: *//' || true)
  for required in \
    'guard !isClosed, Self.isLocal(connection.endpoint)' \
    'guard Nearby.isLocal(connection.currentPath?.remoteEndpoint ?? connection.endpoint) else { return end() }' \
    'parameters.prohibitedInterfaceTypes = [.cellular]' \
    'ip.version = .v4'; do
    grep -qF -- "$required" "$APPLE_NEARBY" || apple_nearby_violation "no longer has the line '$required'"
  done
fi

# The keyboard's web view reaches nothing, and each line that makes it so is
# pinned here. Changing one means changing this check in the same review.
if [[ -f "$WEB_MICROPHONE" ]]; then
  echo "Checking the keyboard's microphone..."
  web_violation() {
    if [[ $status -eq 0 ]]; then
      echo ""
      echo "VIOLATION: the keyboard's web view could reach the network."
      status=1
    fi
    echo "  $WEB_MICROPHONE: $1"
  }
  # The page forbids every load of its own, keeps nothing, and is the only
  # thing the view ever opens.
  for required in \
    "content=\"default-src 'none'; script-src 'unsafe-inline'\"" \
    'URL(string: "https://keyboard.openramble.invalid/")' \
    'websiteDataStore = .nonPersistent()' \
    '!isLoaded && navigationAction.request.url == Self.address ? .allow : .cancel'; do
    grep -qF -- "$required" "$WEB_MICROPHONE" || web_violation "no longer has the line '$required'"
  done
  # It is loaded from the constant, never from an address or a file, and the
  # one address the file names is the page's own, which cannot exist.
  while IFS= read -r hit; do
    web_violation "opens something other than its own page: $hit"
  done < <(grep -nE 'URLRequest|\.load\(|loadFileURL|loadSimulatedRequest|loadHTMLString|URL\(' "$WEB_MICROPHONE" \
    | grep -vE '^[0-9]+: *//' \
    | grep -vF 'loadHTMLString(Self.page, baseURL: Self.address)' \
    | grep -vF 'URL(string: "https://keyboard.openramble.invalid/")' \
    || true)
  # The page's script names no way out either.
  while IFS= read -r hit; do
    web_violation "the page names a way to the network: $hit"
  done < <(grep -nE 'fetch\(|XMLHttpRequest|WebSocket|EventSource|RTCPeerConnection|sendBeacon|importScripts|import\(|src=|href=|location|window\.open' "$WEB_MICROPHONE" \
    | grep -vE '^[0-9]+: *//' || true)
fi

# On the iPhone the same leak has other spellings: the plain UIPasteboard
# setters hand a take to Universal Clipboard. Words are copied only through
# Clipboard.swift, with setItems(_:options:) and .localOnly.
FORBIDDEN_IOS_PASTEBOARD='UIPasteboard\.general\.(string|strings|items|url|urls|image|images|color|colors)[[:space:]]*=|\.(setValue|setData|addItems|setItems)\('
echo "Checking the way between the watch and the iPhone..."
while IFS= read -r file; do
  if [[ $status -eq 0 ]]; then
    echo ""
    echo "VIOLATION: only WatchLink.swift and WatchInbox.swift may talk to the other device:"
    status=1
  fi
  echo "  $file"
done < <(grep -rlE 'WCSession|import WatchConnectivity' "${SHIPPING_PATHS[@]}" --include='*.swift' 2>/dev/null \
  | grep -vE '^apps/ios/(Watch/WatchLink|OpenRamble/System/WatchInbox)\.swift$' \
  || true)

echo "Checking the iPhone clipboard entry..."
while IFS= read -r hit; do
  if [[ $status -eq 0 ]]; then
    echo ""
    echo "VIOLATION: a take reaches the iPhone's clipboard without .localOnly,"
    echo "which hands it to every device on the Apple Account."
    status=1
  fi
  echo "  $hit"
done < <(grep -rnE "$FORBIDDEN_IOS_PASTEBOARD" apps/ios/OpenRamble apps/ios/Kit/Sources apps/ios/Widgets apps/ios/Share apps/ios/Keyboard apps/ios/Watch apps/ios/WatchWidgets 2>/dev/null \
  | grep -vE ':[0-9]+: *//' \
  | grep -E 'UIPasteboard|pasteboard\.' \
  | grep -v 'localOnly: true' \
  || true)
if ! grep -q 'options: \[\.localOnly: true\]' apps/ios/OpenRamble/System/Clipboard.swift 2>/dev/null; then
  if [[ -d apps/ios ]]; then
    echo ""
    echo "VIOLATION: Clipboard.swift no longer copies with .localOnly."
    status=1
  fi
fi

# A plain clearContents()/declareTypes() puts dictation on Universal Clipboard,
# where it reaches every device on the Apple ID. The definition used to sit
# beside the ASR worker's control-plane scan and was removed with it, which left
# this check reading an unset variable: it printed an error, matched nothing and
# exited zero — a gate that looked like it was running and was not.
FORBIDDEN_PASTEBOARD='clearContents\(\)|declareTypes\('
echo "Checking the clipboard entry..."
while IFS= read -r hit; do
  if [[ $status -eq 0 ]]; then
    echo ""
    echo "VIOLATION: flushing buffer past .currentHostOnly takes away dictation"
    echo "to Universal Clipboard - to all Apple ID devices."
    echo "Use prepareForNewContents(with: .currentHostOnly)."
    status=1
  fi
  echo "  $hit"
  # Comments are excluded in the same way as in network symbol checking. Without this
  # the gate crashed on a line that itself explains why you can’t write it like that -
  # and a false positive here is more expensive than a pass: they start to bypass it, and
  # one day they will bypass the present.
done < <(grep -rnE "$FORBIDDEN_PASTEBOARD" "${SHIPPING_PATHS[@]}" 2>/dev/null \
  | grep -v '^Binary' \
  | grep -vE ':[0-9]+: *//' \
  || true)

# Updates must behave exactly as README describes. This is not cosmetics: a
# missing or flipped key changes when the app goes online, and the promise on
# the main page becomes untrue.
echo "Checking update settings..."
PROJECT_YML="apps/macos/project.yml"
# What the gate defends is what README promises, and that promise changed:
# the app now looks for updates on its own, because a security fix that never
# arrives helps nobody. The two guarantees that did NOT change are the ones
# still pinned here — nothing about this Mac travels with the request, and
# nothing installs without a click.
#
# `SUEnableAutomaticChecks` stays in the list, now required to be `true`. It is
# pinned in BOTH directions on purpose: leaving the key absent lets Sparkle ask
# the person its own question on the second launch, and an unannounced modal
# about update policy is exactly what neither value is supposed to produce.
declare -a REQUIRED_UPDATE_KEYS=(
  "SUEnableAutomaticChecks: true"
  "SUSendProfileInfo: false"
  "SUAllowsAutomaticUpdates: false"
)
for required in "${REQUIRED_UPDATE_KEYS[@]}"; do
  if grep -qF "$required" "$PROJECT_YML"; then
    continue
  fi
  if [[ $status -eq 0 ]]; then
    echo ""
    echo "VIOLATION: Updates are not configured as promised to the user."
    status=1
  fi
  echo "$PROJECT_YML does not have the line '$required'"
done

# Logging the dictation text itself is something that the user definitely does not expect.
echo "Checking text logging..."
while IFS= read -r hit; do
  if [[ $status -eq 0 ]]; then
    echo ""
    echo "VIOLATION: recognized text is included in the log."
    status=1
  fi
  echo "  $hit"
done < <(grep -rnE 'log(ger)?\.(info|debug|error|warning|notice)\(.*(transcript|dictatedText|recognizedText)' \
  "${SHIPPING_PATHS[@]}" 2>/dev/null || true)

# Third-party reporting SDKs. CLAUDE.md bans telemetry, analytics and crash
# reporting, and nothing enforced it: the symbol scan above only sees an SDK once
# it is called. A port from a sibling project arrived carrying `import Sentry`,
# which is the moment to catch — before the first breadcrumb, not after.
echo "Checking third-party SDK imports..."
FORBIDDEN_IMPORTS='^[[:space:]]*import[[:space:]]+(Sentry[A-Za-z]*|Firebase[A-Za-z]*|Crashlytics|Amplitude|Mixpanel|PostHog|Bugsnag|Datadog[A-Za-z]*|Segment|AppCenter[A-Za-z]*)'
while IFS= read -r hit; do
  if [[ $status -eq 0 ]]; then
    echo ""
    echo "VIOLATION: a third-party reporting SDK is imported."
    status=1
  fi
  echo "  $hit"
done < <(grep -rnE "$FORBIDDEN_IMPORTS" "${SHIPPING_PATHS[@]}" 2>/dev/null || true)

# Recognition runs on OpenRamble's own engine in `engine/`, statically linked
# into the app and audited directly below. If an explicit RUNTIME_BINARY is
# passed (for legacy binary checks), audit its Mach-O symbols too.
if [[ -n "${RUNTIME_BINARY:-}" ]]; then
  echo "Checking the explicit runtime binary..."
  NETWORK_SYMBOLS='curl_easy|NSURLSession|NSURLConnection|NSURLRequest|CFNetwork|CFURLConnection|CFReadStream|_socket$|_connect$|_getaddrinfo$|_gethostby|SSLCreateContext|nw_connection|dns_sd'
  while IFS= read -r hit; do
    if [[ $status -eq 0 ]]; then
      echo ""
      echo "VIOLATION: the inference runtime references a network API."
      status=1
    fi
    echo "  $hit"
  done < <(nm -u "$RUNTIME_BINARY" 2>/dev/null | grep -E "$NETWORK_SYMBOLS" || true)

  while IFS= read -r hit; do
    if [[ $status -eq 0 ]]; then
      echo ""
      echo "VIOLATION: the inference runtime links a networking framework."
      status=1
    fi
    echo "  $hit"
  done < <(otool -L "$RUNTIME_BINARY" 2>/dev/null | grep -E "CFNetwork|Network\.framework|Security\.framework|libcurl" || true)
fi

# ---------------------------------------------------------------------------
# The same promise, on the Rust side.
#
# The recognition engine is C that the server, the desktop app and the Rust
# tests compile from engine/. It reads one model file and computes, so its
# sources may include no header of the network, of starting a process or of
# loading code, and may call none of their functions or read the environment.
# engine/scripts/check-symbols.sh checks the same promise on the built library
# on every platform the engine is built for.
#
# transcribe.cpp is held to the same: our C around it here, and the library that
# comes out of it, with everything it calls, by scripts/build-cohere-ear.sh, which
# ends without a result otherwise.
if [[ -d engine/src ]]; then
  echo ""
  echo "Checking the recognition engine..."
  ENGINE_FORBIDDEN='#[[:space:]]*include[[:space:]]*<(sys/socket|netinet/|arpa/|netdb|winsock|ws2tcpip|wininet|winhttp|curl/|spawn|dlfcn)|\b(socket|connect|getaddrinfo|gethostbyname|system|popen|fork|execve?|execvp|posix_spawnp?|CreateProcess[AW]?|ShellExecute[AW]?|LoadLibrary[AW]?|dlopen|getenv)[[:space:]]*\('
  while IFS= read -r hit; do
    if [[ $status -eq 0 ]]; then
      echo ""
      echo "VIOLATION: the recognition engine names the network, a process or the environment."
      status=1
    fi
    echo "  $hit"
  done < <(grep -rnE "$ENGINE_FORBIDDEN" engine/src engine/include \
    Packages/CohereEar/Sources Packages/CohereEar/native || true)
fi

# The shared core carries dictation logic for every platform, and it performs no
# I/O at all — bytes move through ports the shell implements. Adding an HTTP
# client here would put a network call inside code that macOS, Windows and Linux
# all link, in the one place this audit would not have been looking. The story
# must not fork by language.
if [[ -d core ]]; then
  echo ""
  echo "Checking the Rust core..."

  # Anything that opens a socket, and the async runtimes whose net features do.
  RUST_FORBIDDEN_CRATES='reqwest|hyper|ureq|curl|isahc|attohttpc|surf|awc|tungstenite|quinn|rustls|native-tls|openssl|trust-dns|hickory'
  while IFS= read -r hit; do
    if [[ $status -eq 0 ]]; then
      echo ""
      echo "VIOLATION: the Rust core declares a networking dependency."
      status=1
    fi
    echo "  $hit"
  done < <(grep -rnE "^[[:space:]]*($RUST_FORBIDDEN_CRATES)[[:space:]]*=" core --include=Cargo.toml || true)

  # The dependency graph of the core crates specifically, not the whole
  # workspace.
  #
  # A workspace-wide lockfile check was the first attempt and it was wrong: Tauri
  # links reqwest unconditionally, so the moment the desktop app joined the
  # workspace the gate failed on a dependency nobody chose. That is the same
  # distinction the Swift side already draws — Foundation contains URLSession and
  # is linked by everything, so the audit looks at what the code *calls*, not at
  # what the framework happens to contain.
  #
  # What must stay absolutely network-free is the shared core: it is compiled
  # into every platform's app, it is where a fetch would be least expected, and
  # it has no business owning one. The app shell's own network use is confined to
  # the declared areas and is caught by the source scan below.
  if command -v cargo > /dev/null && [[ -f Cargo.lock ]]; then
    for package in ramble-core ramble-text ramble-model ramble-audio ramble-engine ramble-recall ramble-history ramble-sync ramble-page ramble-web ramble-ffi; do
      if ! tree=$(cargo tree --package "$package" --target all --edges normal --prefix none 2>/dev/null); then
        echo "VIOLATION: cargo tree failed for $package."
        status=1
        break
      fi
      while IFS= read -r hit; do
        if [[ $status -eq 0 ]]; then
          echo ""
          echo "VIOLATION: a networking crate reached the shared core."
          status=1
        fi
        echo "  $package depends on $hit"
      done < <(awk '{print $1}' <<< "$tree" | sort -u | grep -xE "$RUST_FORBIDDEN_CRATES" || true)
    done
  else
    echo "VIOLATION: checking the shared core requires cargo and Cargo.lock."
    status=1
  fi

  # Where the Rust application is allowed to reach the network.
  #
  # The same shape as the Swift allowlist above: named files, not good
  # intentions. The desktop app has two network areas, and each is one module so
  # this check can be a filename rather than a judgement call:
  # • download.rs — the model a person explicitly asked for
  # • nearby.rs — the person's own devices on the local network, once they have
  #   added one; held to that network below
  RUST_ALLOWED='^apps/desktop/src-tauri/src/adapters/(download|nearby)\.rs$'
  # The library inside the Android app has no network area at all.
  RUST_CLIENTS='reqwest|ureq|hyper::|TcpStream|TcpListener|UdpSocket|UnixStream|std::net|socket2|tokio::net|libc::(socket|connect)|mdns_sd'
  while IFS= read -r hit; do
    file="${hit%%:*}"
    [[ "$file" =~ $RUST_ALLOWED ]] && continue
    if [[ $status -eq 0 ]]; then
      echo ""
      echo "VIOLATION: Rust code outside the download module reaches the network."
      status=1
    fi
    echo "  $hit"
  # Comment lines are excluded: the crates below are named in prose that
  # explains why the boundary exists, and a word in a comment is not a call.
  done < <(grep -rnE "$RUST_CLIENTS" apps/desktop/src-tauri/src apps/android/native core --include=*.rs --include=Cargo.toml --exclude-dir=target \
             | grep -vE "^[^:]+:[0-9]+:[[:space:]]*//" || true)

  # The way to the person's other devices stays on the local network: no HTTP
  # client, no name to look up, and both the call and the answer ask first
  # whether the address is a local one.
  NEARBY=apps/desktop/src-tauri/src/adapters/nearby.rs
  if [[ -f "$NEARBY" ]]; then
    nearby_violation() {
      if [[ $status -eq 0 ]]; then
        echo ""
        echo "VIOLATION: the connection to nearby devices could leave the local network."
        status=1
      fi
      echo "  $NEARBY: $1"
    }
    while IFS= read -r hit; do
      nearby_violation "names a way to the internet: $hit"
    done < <(grep -nE 'reqwest|ureq|hyper::|https?:|ToSocketAddrs|to_socket_addrs|TcpStream::connect\(|UdpSocket' "$NEARBY" \
      | grep -vE '^[0-9]+:[[:space:]]*//' \
      | grep -vF 'TcpStream::connect((Ipv4Addr::LOCALHOST, self.port))' || true)
    for required in \
      'stream.peer_addr().is_ok_and(|from| is_local(from.ip()))' \
      '.filter(|address| is_local(address.ip()))'; do
      grep -qF -- "$required" "$NEARBY" || nearby_violation "no longer has the line '$required'"
    done
  fi

  # std::net and the socket types reachable without a crate.
  RUST_FORBIDDEN_SYMBOLS='std::net|TcpStream|TcpListener|UdpSocket|UnixStream|ToSocketAddrs'
  while IFS= read -r hit; do
    if [[ $status -eq 0 ]]; then
      echo ""
      echo "VIOLATION: the Rust core reaches for a socket."
      status=1
    fi
    echo "  $hit"
  done < <(grep -rnE "$RUST_FORBIDDEN_SYMBOLS" core --include=*.rs || true)
fi

# ---------------------------------------------------------------------------
# The Linux transcription server: one inbound listener, nothing outbound.
#
# Unlike the apps, this program is reached over the network on purpose — other
# applications send it audio. What must stay true is that it only ever
# listens, and every way to open a connection is closed by name:
# • a socket must be spelled with std::net, which only listen.rs may name,
#   and listen.rs may not connect;
# • a raw system call needs unsafe code, which both crate roots forbid (a
#   crate-level forbid, unlike the workspace's deny, cannot be allowed again
#   further down);
# • a crate that brings its own client cannot arrive, because the direct
#   dependencies are an allowlist, not a list of known clients;
# • the one program it starts is ffmpeg, from decode.rs, with a whitelist
#   that lets it open plain files only — a playlist naming a URL is refused
#   rather than fetched. No other file may name a process Command at all, so
#   an alias cannot start curl either.
# Only lines whose code starts with // are skipped as comments: a code line
# may start with *, as a dereference does.
if [[ -d apps/cli/src ]]; then
  echo ""
  echo "Checking the Linux transcription server..."

  cli_violation() {
    if [[ $status -eq 0 ]]; then
      echo ""
      echo "VIOLATION: $1"
      status=1
    fi
    echo "  $2"
  }
  CODE_ONLY='^[^:]+:[0-9]+:[[:space:]]*//'

  CLI_LISTENER='^apps/cli/src/listen\.rs$'
  CLI_SOCKETS='std::net|TcpListener|TcpStream|UdpSocket|UnixListener|UnixStream|ToSocketAddrs|SocketAddr'
  while IFS= read -r hit; do
    file="${hit%%:*}"
    [[ "$file" =~ $CLI_LISTENER ]] && continue
    cli_violation "server code outside listen.rs names a socket." "$hit"
  done < <(grep -rnE "$CLI_SOCKETS" apps/cli/src --include=*.rs | grep -vE "$CODE_ONLY" || true)

  if [[ -f apps/cli/src/listen.rs ]]; then
    while IFS= read -r hit; do
      cli_violation "the server's listener opens an outbound or local socket." "apps/cli/src/listen.rs:$hit"
    done < <(grep -nE 'connect(_timeout)?\(|UdpSocket|Unix(Listener|Stream)' apps/cli/src/listen.rs \
               | grep -vE "^[0-9]+:[[:space:]]*//" || true)
  fi

  for root in apps/cli/src/lib.rs apps/cli/src/main.rs apps/cli/src/bin/*.rs; do
    [[ -f "$root" ]] || continue
    grep -qx '#!\[forbid(unsafe_code)\]' "$root" \
      || cli_violation "a server crate root does not forbid unsafe code, so a raw socket could be opened." "$root"
  done

  # Every process Command, anywhere in the server. In decode.rs the one
  # import and the one ffmpeg call are taken out first; whatever still names
  # Command, an alias, a glob import or another program, is a violation.
  while IFS= read -r hit; do
    file="${hit%%:*}"
    code="${hit#*:*:}"
    if [[ "$file" == apps/cli/src/decode.rs ]]; then
      code=$(printf '%s' "$code" \
        | sed -E 's/Command::new\("ffmpeg"\)//g; s/^[[:space:]]*use std::process::\{Command, Stdio\};[[:space:]]*$//')
      grep -qE '\bCommand\b|process::\*' <<< "$code" || continue
    fi
    cli_violation "the server may start ffmpeg from decode.rs and nothing else." "$hit"
  done < <(grep -rnE '\bCommand\b|process::\*' apps/cli/src --include=*.rs | grep -vE "$CODE_ONLY" || true)

  for required in '-protocol_whitelist file ' '-format_whitelist '; do
    grep -qF -- "$required" apps/cli/src/decode.rs 2>/dev/null \
      || cli_violation "ffmpeg runs without its whitelists." "apps/cli/src/decode.rs does not pass '$required'"
  done

  # The direct dependencies, from every dependency table but the tests'.
  # Adding one means adding it here, in the same review as the code that
  # needs it.
  CLI_DEPENDENCIES='httparse|ramble-audio|ramble-engine|ramble-model|ramble-text|serde_json|sha2|signal-hook|tempfile'
  while IFS= read -r name; do
    [[ "$name" =~ ^($CLI_DEPENDENCIES)$ ]] && continue
    cli_violation "the server declares a dependency that is not on its list." "apps/cli/Cargo.toml: $name"
  done < <(awk '
    /^[[:space:]]*\[/ {
      header = $0
      gsub(/[[:space:]]/, "", header)
      table = 0
      if (header ~ /^\[(target\..*\.)?(build-)?dependencies\]$/) {
        table = 1
      } else if (header ~ /^\[(target\..*\.)?(build-)?dependencies\.[^]]+\]$/) {
        name = header
        sub(/^.*dependencies\./, "", name)
        sub(/\]$/, "", name)
        print name
      }
      next
    }
    table && /^[[:space:]]*[A-Za-z0-9_"-]/ {
      name = $0
      sub(/^[[:space:]]*/, "", name)
      sub(/[[:space:].=].*$/, "", name)
      gsub(/"/, "", name)
      print name
    }
  ' apps/cli/Cargo.toml)

  # And nothing that opens a socket further down the graph. A cargo tree
  # that fails is a violation: an empty answer from a failed command is not
  # a clean graph.
  if command -v cargo > /dev/null && [[ -f Cargo.lock ]]; then
    if tree=$(cargo tree --package openramble-cli --target all --edges normal --prefix none 2>&1); then
      while IFS= read -r hit; do
        cli_violation "a networking crate reached the server." "openramble-cli depends on $hit"
      done < <(awk '{print $1}' <<< "$tree" | sort -u | grep -xE "$RUST_FORBIDDEN_CRATES" || true)
    else
      cli_violation "the server's dependency graph could not be listed." "$(tail -n 1 <<< "$tree")"
    fi
  fi
fi

# --- Android app (apps/android) --------------------------------------------
# Two network areas, both in apps/android/app/src/main/java/com/waiwai/openramble/system:
# • ModelDownload.kt — the model a person explicitly asked for
# • Nearby.kt — the person's own devices on the local network, once they have
#   added one; held to that network below
# Everything else (UI, IME, recorder, decoder, native Rust/C library) is strictly offline.
if [[ -d apps/android/app/src/main ]]; then
  echo "Checking the Android app..."
  ANDROID_ALLOWED='^apps/android/app/src/main/java/com/waiwai/openramble/system/(ModelDownload|Nearby)\.kt$'
  ANDROID_FORBIDDEN='HttpURLConnection|HttpsURLConnection|\.openConnection\(|URL\(|OkHttp|Retrofit|Ktor|WebView|SpeechRecognizer|DownloadManager|Cronet|ServerSocket|DatagramSocket|MulticastSocket|java\.net\.Socket|java\.nio\.channels\.Socket|java\.net\.\*|java\.nio\.channels\.\*|\bSocket\(|openStream\(|toURL\(|NsdManager|firebase|analytics|crashlytics'
  while IFS= read -r hit; do
    file="${hit%%:*}"
    [[ "$file" =~ $ANDROID_ALLOWED ]] && continue
    if [[ $status -eq 0 ]]; then
      echo ""
      echo "VIOLATION: Android network/cloud API outside ModelDownload.kt and Nearby.kt."
      status=1
    fi
    echo "  $hit"
  done < <(grep -rnE "$ANDROID_FORBIDDEN" apps/android/app/src/main/java apps/android/native/src 2>/dev/null \
    | grep -vE ':[0-9]+:[[:space:]]*(//|\*)' || true)

  # As on Windows and Linux: no HTTP, no name to look up, and both the call and
  # the answer ask first whether the address is a local one.
  ANDROID_NEARBY=apps/android/app/src/main/java/com/waiwai/openramble/system/Nearby.kt
  android_nearby_violation() {
    if [[ $status -eq 0 ]]; then
      echo ""
      echo "VIOLATION: the Android connection to nearby devices could leave the local network."
      status=1
    fi
    echo "  $ANDROID_NEARBY: $1"
  }
  while IFS= read -r hit; do
    android_nearby_violation "names a way to the internet: $hit"
  done < <(grep -nE 'https?:|HttpURL|openConnection|URL\(|getByName|getAllByName|DatagramSocket|MulticastSocket|java\.nio\.channels|InetSocketAddress\("' "$ANDROID_NEARBY" \
    | grep -vE '^[0-9]+:[[:space:]]*(//|\*)' || true)
  for required in \
    'addresses.filter { isLocal(it.address) }' \
    'if (!isLocal(visitor.inetAddress) ||'; do
    grep -qF -- "$required" "$ANDROID_NEARBY" || android_nearby_violation "no longer has the line '$required'"
  done

  if ! grep -q 'EXTRA_IS_SENSITIVE' apps/android/app/src/main/java/com/waiwai/openramble/system/Clipboard.kt 2>/dev/null; then
    echo ""
    echo "VIOLATION: Android Clipboard.kt no longer marks copied dictation EXTRA_IS_SENSITIVE."
    status=1
  fi
fi

# Every way a page has to ask another address for something.
PAGE_FORBIDDEN='fetch|XMLHttpRequest|WebSocket|WebTransport|EventSource|RTCPeerConnection|sendBeacon|importScripts|serviceWorker|window\.open|https?:'

# --- The page of the Windows and Linux app (apps/desktop/ui) ----------------
# It has no network area. The folder is read as a whole, with the window's own
# folder in it, so that a new file is held to this from its first day.
if [[ -d apps/desktop/ui ]]; then
  echo "Checking the page of the Windows and Linux app..."
  desktop_page_violation() {
    if [[ $status -eq 0 ]]; then
      echo ""
      echo "VIOLATION: the page of the Windows and Linux app could reach the network."
      status=1
    fi
    echo "  $1"
  }
  while IFS= read -r hit; do
    # The name of the language of drawings is an address that nobody opens.
    rest="${hit//http:\/\/www.w3.org\/2000\/svg/}"
    if grep -qE "$PAGE_FORBIDDEN" <<< "${rest#*:*:}"; then desktop_page_violation "$hit"; fi
  done < <(grep -rnE "$PAGE_FORBIDDEN" apps/desktop/ui --include='*.js' --include='*.mjs' --include='*.html' --include='*.css' \
    | grep -vE '^[^:]+:[0-9]+: *(//|/?\*|<!--)' || true)
  grep -qF "\"csp\": \"default-src 'self'; img-src 'self' data:; connect-src ipc: http://ipc.localhost; style-src 'self'\"" apps/desktop/src-tauri/tauri.conf.json \
    || desktop_page_violation "apps/desktop/src-tauri/tauri.conf.json no longer has the policy that keeps every other address shut"
fi

# --- The browser version (web/ramble) ---------------------------------------
# One network area: model.js, the model the person asked for. Every other script
# may read only the page's own files, and the browser itself enforces the same
# with the policy in index.html, which is pinned here word for word. A worker has
# that policy only when it starts from a blob of the page's own.
if [[ -d web/ramble ]]; then
  echo "Checking the browser version..."
  web_page_violation() {
    if [[ $status -eq 0 ]]; then
      echo ""
      echo "VIOLATION: the browser version could reach the network outside model.js."
      status=1
    fi
    echo "  $1"
  }
  WEB_SOURCES=(web/ramble/*.js web/ramble/index.html web/ramble/engine.c
    apps/desktop/ui/{appearance,field,reeds}.js apps/desktop/ui/l10n.mjs)
  WEB_FORBIDDEN="$PAGE_FORBIDDEN|emscripten_(fetch|async|run_script)|EM_(ASM|JS)"
  while IFS= read -r hit; do
    # What is left once the page's own files, the links and the policy are taken out.
    rest=$(sed -E \
      -e 's/fetch\((new URL\()?["`]\.\/[^)]*\)//g' \
      -e 's/ href="page\.json" as="fetch"//' \
      -e 's/ content="https:\/\/ramble\.is\/[^"]*"//' \
      -e 's/ href="https:\/\/(ramble\.is|apps\.apple\.com|play\.google\.com)[^"]*"//g' \
      -e "s/^(web\/ramble\/index\.html:[0-9]+: *content=\"default-src 'none';).*$/\1/" <<< "$hit")
    [[ "$hit" == web/ramble/model.js:* ]] && rest="${rest/fetch(model.address, /}"
    grep -qE "$WEB_FORBIDDEN" <<< "${rest#*:*:}" && web_page_violation "$hit"
  done < <(grep -nE "$WEB_FORBIDDEN" "${WEB_SOURCES[@]}" | grep -vE '^[^:]+:[0-9]+: *(//|\*)' || true)
  for required in \
    "web/ramble/index.html|content=\"default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self' blob:; style-src 'self'; font-src 'self'; img-src 'self' data:; connect-src 'self' https://huggingface.co https://*.hf.co; base-uri 'none'; form-action 'none'\"" \
    'web/ramble/model.js|credentials: "omit"' \
    'web/ramble/app.js|new Worker(URL.createObjectURL(' \
    'web/ramble/worker.js|mainScriptUrlOrBlob: URL.createObjectURL(' \
    'web/ramble/worker.js|WebAssembly.instantiateStreaming(fetch(new URL("./ramble_web.wasm", import.meta.url)))'; do
    grep -qF -- "${required#*|}" "${required%%|*}" || web_page_violation "${required%%|*} no longer has '${required#*|}'"
  done
fi

# --- The recording app (web/voices) -----------------------------------------
# It is not Ramble and no part of it: a game that is played with the voice. What
# somebody gives for teaching becomes a file, and they send it by themselves. So
# the page loads its own files and nothing else, the policy in index.html lets the
# browser ask nobody, and the tool on the Mac that takes the files in has no
# network at all.
if [[ -d web/voices ]]; then
  echo "Checking the recording app..."
  voices_violation() {
    if [[ $status -eq 0 ]]; then
      echo ""
      echo "VIOLATION: the recording app could reach a server."
      status=1
    fi
    echo "  $1"
  }
  while IFS= read -r hit; do
    # What is left once the page's own files, the policy and the name of SVG are taken out.
    rest=$(sed -E \
      -e 's/^(web\/voices\/(app|round)\.js:.*)fetch\(new URL\(path, import\.meta\.url\)\)/\1/' \
      -e 's/^(web\/voices\/dom\.js:.*)"http:\/\/www\.w3\.org\/2000\/svg"/\1/' \
      -e 's/^(web\/voices\/game\/crowd\.js:.*)fetch\(new URL\(`\.\.\/sounds\/\$\{file\}\.mp3`, import\.meta\.url\)\)/\1/' \
      -e 's/^(web\/voices\/microphone\.js:.*)fetch\(address\)/\1/' \
      -e 's/^(web\/voices\/shell\.js:.*)fetch\(new URL\("\.\/(ear|eye|film)", import\.meta\.url\)\)/\1/' \
      -e "s/^(web\/voices\/((whisper|talk)\/)?index\.html:[0-9]+: *content=\"default-src 'none';).*$/\1/" <<< "$hit")
    grep -qE "$PAGE_FORBIDDEN" <<< "${rest#*:*:}" && voices_violation "$hit"
  done < <(grep -nE "$PAGE_FORBIDDEN" web/voices/*.js web/voices/game/*.js web/voices/whisper/*.js web/voices/talk/*.js web/voices/*.css web/voices/talk/*.css web/voices/index.html web/voices/whisper/index.html web/voices/talk/index.html | grep -vE '^[^:]+:[0-9]+: *(//|/?\*)' || true)
  local_only="content=\"default-src 'none'; script-src 'self' blob:; worker-src 'self' blob:; style-src 'self'; font-src 'self'; img-src 'self' data:; media-src 'self' blob:; connect-src 'self'; base-uri 'none'; form-action 'none'\""
  for required in \
    "web/voices/index.html|$local_only" \
    "web/voices/talk/index.html|$local_only" \
    "web/voices/whisper/index.html|$local_only" \
    'web/voices/microphone.js|const address = new URL("./ear.js", import.meta.url);'; do
    grep -qF -- "${required#*|}" "${required%%|*}" || voices_violation "${required%%|*} no longer has '${required#*|}'"
  done
  while IFS= read -r hit; do
    voices_violation "$hit"
  done < <(grep -nE 'import +(.*, *)?(urllib|http|socket|socketserver|ssl|subprocess|ftplib|smtplib|asyncio|requests)|from +(urllib|http|socket|asyncio)|os\.(system|popen|exec|spawn)|__import__|importlib' web/voices/mac/voices.py || true)
fi

# --- The recording app on a Mac (apps/voices-mac) ----------------------------
# The same pages in a window. The window is a web view, so what it may open is
# pinned: the app's own files, what the microphone hears and what the camera of the
# two filmed rounds sees, all given by Pages.swift under a scheme of the app's own. No address of the internet stands
# in it, and nothing else in it can ask for one.
if [[ -d apps/voices-mac ]]; then
  echo "Checking the recording app on a Mac..."
  voices_mac_violation() {
    if [[ $status -eq 0 ]]; then
      echo ""
      echo "VIOLATION: the recording app on a Mac could reach a server."
      status=1
    fi
    echo "  $1"
  }
  while IFS= read -r hit; do
    voices_mac_violation "$hit"
  done < <(grep -rnE "$FORBIDDEN|https?:|URLRequest|\.load\(|loadFileURL|loadSimulatedRequest|loadHTMLString|URL\(string|Process\(|dlopen|CloudKit|MultipeerConnectivity" apps/voices-mac/Sources --include='*.swift' \
    | grep -vE ':[0-9]+: *//' \
    | grep -vE '^apps/voices-mac/Sources/VoicesMac/(Pages|Shell)\.swift:[0-9]+:(import WebKit$|[^"]*WKWebView)' \
    | grep -vF 'Shell.swift:'"$(grep -nF 'view.load(URLRequest(url: eye == nil ? Pages.address : talk ? Pages.talk : Pages.whisper))' apps/voices-mac/Sources/VoicesMac/Shell.swift | cut -d: -f1)"':' \
    | grep -vF 'static let address = URL(string: "voices://localhost/index.html#invited")!' \
    | grep -vF 'static let talk = URL(string: "voices://localhost/talk/index.html")!' \
    | grep -vF 'static let whisper = URL(string: "voices://localhost/whisper/index.html")!' \
    | grep -vF 'let body = try? Data(contentsOf: file, options: .mappedIfSafe)' \
    || true)
  for required in \
    'Pages.swift|guard file.path.hasPrefix(folder.path + "/")' \
    'Shell.swift|if action.shouldPerformDownload { return action.request.url?.scheme == "blob" ? .download : .cancel }' \
    'Shell.swift|return action.request.url?.scheme == Pages.scheme ? .allow : .cancel'; do
    grep -qF -- "${required#*|}" "apps/voices-mac/Sources/VoicesMac/${required%%|*}" || voices_mac_violation "${required%%|*} no longer has '${required#*|}'"
  done
  while IFS= read -r hit; do
    voices_mac_violation "a right that the app doesn't need: $hit"
  done < <(grep -nE '<key>' apps/voices-mac/*.entitlements \
    | grep -vF 'com.apple.security.device.audio-input' \
    | grep -vE '^apps/voices-mac/Filmed\.entitlements:.*com\.apple\.security\.device\.camera' || true)
  # The game never sees anybody. Only Whisper and Talk have papers for filming.
  if grep -q 'NSCameraUsageDescription' apps/voices-mac/Info.plist apps/voices-mac/*.lproj/InfoPlist.strings; then
    voices_mac_violation "Info.plist asks for the camera"
  fi
fi

if [[ $status -eq 0 ]]; then
  echo ""
  echo "Network source surface is limited to model downloads, update checks and the person's own devices on the local network; the inference runtime, the recognition engine and the shared Rust core cannot reach the network at all; the helper that learns a voice shuts it for itself before anything else; the Linux server only accepts connections, in apps/cli/src/listen.rs, and makes none; Android network use stays inside ModelDownload.kt and Nearby.kt; the page of the Windows and Linux app names no address; the browser version asks another server only for the model, in model.js; the recording app, which is not Ramble, asks nobody."
fi
exit $status
