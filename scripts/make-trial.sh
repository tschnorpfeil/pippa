#!/bin/bash
# Makes "Pippa Trial.app" from dist/Pippa.app: a copy to try next to the installed Pippa, with a home folder, settings and a
# Keychain of its own (docs/development.md, "A trial copy next to the installed Pippa").
#   scripts/make-trial.sh <folder> [<home with a finished setup>]
# <folder> must not exist yet. The second folder's AI is cloned (no extra space, no download).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SOURCE="$ROOT/dist/Pippa.app"
[ $# -ge 1 ] || { sed -n '2,6p' "$0"; exit 2; }
[ -d "$SOURCE" ] || { echo "Build it first: scripts/build-app.sh"; exit 1; }
[ ! -e "$1" ] || { echo "$1 is already there. Name a new folder."; exit 1; }
mkdir -p "$1"
FOLDER=$(cd "$1" && pwd -P); APP="$FOLDER/Pippa Trial.app"; HOME_FOLDER="$FOLDER/Home"
SUPPORT="Library/Application Support/Pippa"

mkdir -p "$HOME_FOLDER"/{Desktop,Documents,Downloads,Library/Keychains,Library/Preferences} "$HOME_FOLDER/$SUPPORT/omlx"
if [ -n "${2:-}" ]; then
  cp -Rc "$2/$SUPPORT/omlx/models" "$HOME_FOLDER/$SUPPORT/omlx/models"
  cp -Rc "$2/$SUPPORT/mlx-runtime" "$HOME_FOLDER/$SUPPORT/mlx-runtime"
fi

# A Keychain of its own: macOS looks for it in HOME. The person's list of Keychains has to stay as it is.
before=$(security list-keychains; security default-keychain)
KEYCHAIN="$HOME_FOLDER/Library/Keychains/login.keychain-db"
HOME="$HOME_FOLDER" security create-keychain -p "" "$KEYCHAIN"
HOME="$HOME_FOLDER" security list-keychains -d user -s "$KEYCHAIN"
HOME="$HOME_FOLDER" security default-keychain -d user -s "$KEYCHAIN"
HOME="$HOME_FOLDER" security set-keychain-settings "$KEYCHAIN"   # stays open until the Mac restarts
[ "$before" = "$(security list-keychains; security default-keychain)" ] || { echo "The Keychain list of this account changed."; exit 1; }

cp -Rc "$SOURCE" "$APP"
/usr/bin/python3 - "$APP/Contents/Info.plist" "$HOME_FOLDER" <<'PY'
import plistlib, sys
path, home = sys.argv[1:]
with open(path, "rb") as file: info = plistlib.load(file)
info.update(CFBundleIdentifier=info["CFBundleIdentifier"] + ".trial", CFBundleName="Pippa Trial", CFBundleDisplayName="Pippa Trial",
            LSEnvironment={"HOME": home, "CFFIXED_USER_HOME": home, "PIPPA_PI_HOME": home, "PIPPA_NO_MOVE": "1"})
for key in [key for key in info if key.startswith("SU")] + ["NSServices", "CFBundleDocumentTypes"]: info.pop(key, None)
with open(path, "wb") as file: plistlib.dump(info, file)
PY
codesign --force --sign "${PIPPA_SIGN_IDENTITY:--}" --preserve-metadata=entitlements,flags "$APP"
codesign --verify --strict "$APP"
echo "$APP"
