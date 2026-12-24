#!/usr/bin/env bash
# Drives an invented app through the real system layer of `app_use` and prints PASS or FAIL for each guard that only a
# window can prove. Builds the test app into a temporary folder and starts it itself; no other app is ever looked at or
# touched. Both run in an empty home folder, so nobody's Pippa data is read or changed. Needs an unlocked screen, and
# Accessibility for the app this runs in (Terminal, T3 Code …). Takes about a minute; leave mouse and keyboard alone
# until it is done.
#
#   scripts/check-app-use.sh        exit 0: all passed, 1: a guard failed, 2: could not run
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(ioreg -n Root -d1)" == *'"IOConsoleLocked" = Yes'* ]]; then
  echo "Not run: the screen is locked. macOS shows no windows to other apps then. Unlock the Mac and run it again."
  exit 2
fi
WORK="$(mktemp -d)"
APP="$WORK/Testapp.app"
# macOS remembers every app it has started; this one goes with its folder.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
trap '"$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT
mkdir -p "$APP/Contents/MacOS"
swiftc -swift-version 5 -o "$APP/Contents/MacOS/Testapp" "$ROOT/scripts/app-use-test/TestApp.swift"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Testapp</string>
<key>CFBundleIdentifier</key><string>test.pippa.app-use</string>
<key>CFBundleName</key><string>Testapp</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1
swift build --package-path "$ROOT/app" --product PippaChecks 2>&1 | tail -1
env -u PIPPA_CHECK_HOME PIPPA_APP_USE_REAL="$APP" "$ROOT/app/.build/debug/PippaChecks"
