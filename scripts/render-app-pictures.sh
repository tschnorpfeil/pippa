#!/bin/bash
# Renders the app pictures for the README and the website from the real views, with made-up conversations:
#   scripts/render-app-pictures.sh
# Writes docs/images/{window-light,window-dark,island-answer,island-send}.png (English) and site/img/*.webp (both
# languages). Needs cwebp and ffmpeg. The debug build runs from a throwaway bundle with its own identifier, so the
# installed Pippa and her settings stay untouched, and macOS picks the German strings.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
swift build --package-path "$ROOT/app" --product Pippa
APP="$WORK/Pippa.app/Contents"
mkdir -p "$APP/MacOS" "$APP/Resources/en.lproj" "$APP/Resources/de.lproj" "$ROOT/site/img"
cp "$ROOT/app/.build/debug/Pippa" "$APP/MacOS/Pippa"
cp -R "$ROOT"/app/.build/debug/*.bundle "$APP/Resources/"
ln -s "$ROOT/app/.build/debug"/*.framework "$APP/MacOS/" 2>/dev/null || true
cat > "$APP/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Pippa</string><key>CFBundleIdentifier</key><string>app.heypippa.pictures</string>
<key>CFBundlePackageType</key><string>APPL</string><key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>de</string></array>
</dict></plist>
PLIST
for lang in en de; do
  PIPPA_SNAPSHOT_LIVE=1 "$APP/MacOS/Pippa" --snapshot-press "$WORK/$lang" -AppleLanguages "($lang)"
  # The island hangs from the top edge of a 640x420 pt scene: keep the island and a margin around it.
  ffmpeg -v error -y -i "$WORK/$lang/island-send.png" -vf "crop=880:680:200:0" "$WORK/$lang/send.png"
  ffmpeg -v error -y -i "$WORK/$lang/island-answer.png" -vf "crop=880:480:200:0" "$WORK/$lang/answer.png"
  cwebp -quiet -q 88 "$WORK/$lang/window-light.png" -o "$ROOT/site/img/window-light-$lang.webp"
  cwebp -quiet -q 90 "$WORK/$lang/send.png" -o "$ROOT/site/img/island-send-$lang.webp"
  cwebp -quiet -q 90 "$WORK/$lang/answer.png" -o "$ROOT/site/img/island-answer-$lang.webp"
done
cp "$WORK/en/window-light.png" "$WORK/en/window-dark.png" "$ROOT/docs/images/"
cp "$WORK/en/send.png" "$ROOT/docs/images/island-send.png"
cp "$WORK/en/answer.png" "$ROOT/docs/images/island-answer.png"
echo "App pictures written to docs/images and site/img."
