#!/usr/bin/env bash
# Selected text and Replace through macOS itself: reads the selection of an invented app, puts a new text in its place and
# takes it back, and prints PASS or FAIL for each. Builds the test app into a temporary folder and starts it itself; no
# other app is ever looked at or touched. Needs an unlocked screen, and Accessibility for the app this runs in (Terminal,
# T3 Code …). Takes a few seconds after the build; leave mouse and keyboard alone until it is done.
#
#   scripts/check-selection.sh        exit 0: all passed, 1: a check failed, 2: could not run
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(ioreg -n Root -d1)" == *'"IOConsoleLocked" = Yes'* ]]; then
  echo "Not run: the screen is locked. macOS answers no question about other apps then. Unlock the Mac and run it again."
  exit 2
fi
WORK="$(mktemp -d)"
APP="$WORK/Testapp.app"
# macOS remembers every app it has started; this one goes with its folder.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
trap '"$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT
mkdir -p "$APP/Contents/MacOS"
swiftc -swift-version 5 -o "$APP/Contents/MacOS/Testapp" "$ROOT/scripts/selection-test/TestApp.swift" || exit 2
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Testapp</string>
<key>CFBundleIdentifier</key><string>test.pippa.selection</string>
<key>CFBundleName</key><string>Testapp</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1
swift build --package-path "$ROOT/app" --product PippaChecks -j 3 2>&1 | tail -1
[ "${PIPESTATUS[0]}" = 0 ] || exit 2
PIPPA_SELECTION_REAL="$APP" "$ROOT/app/.build/debug/PippaChecks"
