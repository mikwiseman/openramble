#!/bin/bash
# Archives the iPhone app, signs it for the App Store and uploads it to
# TestFlight.
#
#   ./scripts/upload-ios.sh
#
# The version and build number are MARKETING_VERSION and
# CURRENT_PROJECT_VERSION in apps/ios/project.yml. App Store Connect refuses a
# build number it has seen before, so raise CURRENT_PROJECT_VERSION before each
# upload, in the commit that is uploaded.
#
# Signing and the upload use the team's App Store Connect API key, read from
# ~/.appstoreconnect/config.json (key_id, issuer_id, key_filepath). Xcode
# registers the signing certificate and profiles with that key as needed.
# The archive and its logs are kept in ~/.openramble/ios/testflight.
set -euo pipefail
cd "$(dirname "$0")/.."

team=R4A779QVVY
config=$HOME/.appstoreconnect/config.json
key_id=$(plutil -extract key_id raw -o - "$config")
issuer=$(plutil -extract issuer_id raw -o - "$config")
key=$(plutil -extract key_filepath raw -o - "$config")
key=${key/#\~/$HOME}
auth=(-allowProvisioningUpdates
      -authenticationKeyPath "$key"
      -authenticationKeyID "$key_id"
      -authenticationKeyIssuerID "$issuer")

value() { sed -nE "s/^ *$1: \"?([^\"]*)\"?\$/\1/p" apps/ios/project.yml | head -1; }
version=$(value MARKETING_VERSION)
build=$(value CURRENT_PROJECT_VERSION)
out=$HOME/.openramble/ios/testflight/$version-$build
[[ ! -e "$out/uploaded" ]] || { echo "$version ($build) was uploaded already; raise CURRENT_PROJECT_VERSION." >&2; exit 1; }
mkdir -p "$out"

# The app links the shared core, whose binary is generated rather than committed.
echo "→ Building the shared core for Swift"
./scripts/build-ffi.sh > /dev/null

xcodegen=$(scripts/pinned-xcodegen.sh)
(cd apps/ios && "$xcodegen" generate > /dev/null)

echo "→ Archiving OpenRamble $version ($build), log in $out/archive.log"
if ! xcodebuild archive -project apps/ios/OpenRambleiOS.xcodeproj -scheme OpenRamble \
      -configuration Release -destination 'generic/platform=iOS' \
      -archivePath "$out/OpenRamble.xcarchive" DEVELOPMENT_TEAM="$team" "${auth[@]}" \
      > "$out/archive.log" 2>&1; then
  grep -E "error:" "$out/archive.log" | head -30
  echo "The archive failed." >&2
  exit 1
fi

cat > "$out/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$team</string>
  <key>signingStyle</key><string>automatic</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>uploadSymbols</key><true/>
</dict>
</plist>
EOF

# The upload happens inside the export: "EXPORT SUCCEEDED" with no .ipa on
# disk means the build reached App Store Connect.
echo "→ Uploading to App Store Connect, log in $out/export.log"
if ! xcodebuild -exportArchive -archivePath "$out/OpenRamble.xcarchive" \
      -exportPath "$out/export" -exportOptionsPlist "$out/ExportOptions.plist" "${auth[@]}" \
      > "$out/export.log" 2>&1; then
  grep -E "error:|Error" "$out/export.log" | head -30
  echo "The upload failed." >&2
  exit 1
fi
touch "$out/uploaded"
echo "Uploaded OpenRamble $version ($build). App Store Connect processes it for a few minutes before TestFlight offers it."
echo "Processing can still refuse it (an intent's words naming \"iPhone\" did, for build 1); the reason is in its build upload and in Apple's email."
