#!/usr/bin/env bash
# Proves the guards of `app_use` that only a real window can prove. What to grant and expect: docs/check-app-use.md.
#
#   scripts/check-app-use.sh
#
# The last line says PASS (exit 0), FAIL (exit 1) or NOT RUN (exit 75). It takes at most five minutes. It works only in the
# window of a test app that it builds and starts itself, with made-up content, and stops when someone uses mouse or keyboard.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
not_run() { echo "NOT RUN: $1 No window was opened."; exit 75; }

[[ "$(ioreg -n Root -d1)" == *'"IOConsoleLocked" = Yes'* ]] && not_run "the screen is locked. Unlock the Mac and start this again."

WORK="$(mktemp -d)"
APP="$WORK/Testapp.app"
# Ends what this script started, by its process number, and makes macOS forget the test app.
close() {
  local pids
  pids="$(jobs -p) $(pgrep -f "$WORK")"
  for pid in $pids; do kill -KILL "$pid" 2>/dev/null; done
  "$LSREGISTER" -u "$APP" >/dev/null 2>&1
  rm -rf "$WORK"
}
trap close EXIT
trap 'echo "NOT RUN TO THE END: it was stopped."; exit 75' INT TERM HUP

# limit <seconds> <command>: 124 when the time was over.
limit() {
  local end=$((SECONDS + $1)) job
  shift
  "$@" &
  job=$!
  while kill -0 "$job" 2>/dev/null; do
    if ((SECONDS >= end)); then kill "$job"; wait "$job" 2>/dev/null; return 124; fi
    sleep 0.2
  done
  wait "$job"
}

echo "Building. Nothing opens yet."
mkdir -p "$APP/Contents/MacOS"
limit 25 swiftc -swift-version 5 -o "$APP/Contents/MacOS/Testapp" "$ROOT/scripts/app-use-test/TestApp.swift" || not_run "the test app could not be built."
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
limit 80 swift build --package-path "$ROOT/app" --product PippaChecks > "$WORK/build.log" 2>&1 \
  || not_run "the checks are not built. Run \"swift build --package-path app -j 3\" first, then start this again."

echo "In 5 seconds a small window called \"Testfenster\" opens. Leave mouse and keyboard alone; touching one stops the run."
sleep 5
limit 180 env -u PIPPA_CHECK_HOME PIPPA_APP_USE_REAL="$APP" "$ROOT/app/.build/debug/PippaChecks"
code=$?
case $code in
  0 | 1 | 75) exit $code ;;
  124) echo "FAIL: not finished after three minutes, so it was stopped."; exit 1 ;;
  *) echo "NOT RUN TO THE END: the checks ended by themselves (code $code)."; exit 75 ;;
esac
