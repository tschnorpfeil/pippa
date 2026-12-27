#!/usr/bin/env bash
# Test the real app's window behavior without touching Pippa's preferences, single-instance lock or local AI.
# APFS cloning shares payload storage; the temporary bundle identifier isolates cfprefsd as well as HOME.
# It opens windows: start it while nobody is here; it takes about a minute. The cloned app has no Accessibility grant, so the
# real Option-Space press is skipped: trying it anyway leaves a macOS permission dialog behind after every run.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="${1:-$ROOT/dist/Pippa.app}"
WORK="$(mktemp -d)"
TEST_ID="io.github.tschnorpfeil.pippa.window-check.$(uuidgen | tr '[:upper:]' '[:lower:]')"
cleanup() {
  # LaunchServices started it, so it does not end with this script.
  for pid in $(pgrep -f "^$WORK/Pippa.app/Contents/MacOS/Pippa"); do kill "$pid" 2>/dev/null || true; done
  while pgrep -f "^$WORK/Pippa.app/Contents/MacOS/Pippa" >/dev/null; do sleep 0.2; done
  defaults delete "$TEST_ID" >/dev/null 2>&1 || true
  # Only after the delete: macOS leaves an empty file behind.
  sleep 1; rm -f "$HOME/Library/Preferences/${TEST_ID:?}.plist"
  rm -rf "$WORK"
}
trap cleanup EXIT
cp -cR "$APP" "$WORK/Pippa.app"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $TEST_ID" "$WORK/Pippa.app/Contents/Info.plist"
codesign --force --sign - "$WORK/Pippa.app" >/dev/null 2>&1
mkdir -p "$WORK/home"
# Use LaunchServices, like a Dock/Finder launch. Directly executing the Mach-O does not grant foreground activation.
open -n -W --env "HOME=$WORK/home" --env "CFFIXED_USER_HOME=$WORK/home" --env "PIPPA_PI_HOME=$WORK/home" --env "PIPPA_CHECK_HOME=$WORK/home" \
  --stdout "$WORK/checks.log" --stderr "$WORK/errors.log" "$WORK/Pippa.app" --args --check-window-lifecycle
cat "$WORK/checks.log"
if ! rg -q '^Window lifecycle checks passed\.$' "$WORK/checks.log"; then
  cat "$WORK/errors.log" >&2
  exit 1
fi
