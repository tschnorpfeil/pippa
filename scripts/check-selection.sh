#!/usr/bin/env bash
# Selected text, Replace and Undo through macOS itself, from the real island: reads the selection of an invented app, puts a
# new text in its place and takes it back, and prints PASS or FAIL for each. Builds two test apps into a temporary folder and
# starts them itself; no other app is ever looked at or touched. Needs an unlocked screen, and Accessibility for the app
# this runs in (Terminal, T3 Code …). Takes about a minute after the build; leave mouse and keyboard alone until it is done.
#
#   scripts/check-selection.sh        exit 0: all passed, 1: a check failed, 2: could not run
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
not_run() { echo "Not run: $1"; exit 2; }
if [[ "$(ioreg -n Root -d1)" == *'"IOConsoleLocked" = Yes'* ]]; then
  not_run "the screen is locked. macOS answers no question about other apps then. Unlock the Mac and run it again."
fi
WORK="$(mktemp -d)"
APP="$WORK/Testapp.app" OTHER="$WORK/Otherapp.app"
# macOS remembers every app it has started; these go with their folder.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
trap '"$LSREGISTER" -u "$APP" -u "$OTHER" >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT
swiftc -swift-version 5 -o "$WORK/Testapp" "$ROOT/scripts/selection-test/TestApp.swift" || not_run "the test app did not build."
# The other one says that it keeps sign-in codes, so Pippa has to refuse it.
bundle() {
  mkdir -p "$1/Contents/MacOS" && cp "$WORK/Testapp" "$1/Contents/MacOS/Testapp" && cat > "$1/Contents/Info.plist" <<PLIST && codesign --force --sign - "$1" >/dev/null 2>&1
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Testapp</string>
<key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundleName</key><string>Testapp</string>
<key>CFBundlePackageType</key><string>APPL</string>
$3
</dict></plist>
PLIST
}
bundle "$APP" test.pippa.selection "" || not_run "the test app could not be made."
bundle "$OTHER" test.pippa.codes "<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLSchemes</key><array><string>otpauth</string></array></dict></array>" \
  || not_run "the second test app could not be made."
swift build --package-path "$ROOT/app" --product Pippa -j 3 > "$WORK/build.log" 2>&1 || { tail -20 "$WORK/build.log"; not_run "Pippa did not build."; }
code=0
"$ROOT/app/.build/debug/Pippa" --check-selection "$APP" "$OTHER" || code=$?
# Anything else is a crash, and no pass.
[[ $code = 0 || $code = 2 ]] || code=1
exit $code
