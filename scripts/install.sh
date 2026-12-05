#!/usr/bin/env bash
# Macro Maker installer — installs (or upgrades) the latest release into /Applications.
#
#   curl -fsSL https://raw.githubusercontent.com/godman4242/MacroMaker/master/scripts/install.sh | bash
#
# What it does:
#   1. Asks GitHub for the latest release and downloads MacroMaker.zip
#   2. Quits any running Macro Maker and replaces /Applications/Macro Maker.app atomically
#   3. Removes the quarantine attribute so macOS doesn't block the unsigned app
#   4. Prints where to grant Accessibility / Input Monitoring
#
set -euo pipefail

REPO="godman4242/MacroMaker"
APP_NAME="Macro Maker"
DEST="/Applications"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

say() { printf '▸ %s\n' "$*"; }
die() { printf '✖ %s\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == "Darwin" ]] || die "This installer is for macOS."
sw_vers -productVersion | awk -F. '{exit !($1 >= 14)}' || die "macOS 14 (Sonoma) or later is required."

say "Fetching the latest release of ${REPO}…"
URL="$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" \
  | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin)["assets"][0]["browser_download_url"])' 2>/dev/null)" \
  || die "Could not reach GitHub. Check your internet connection and try again."
[[ -n "$URL" ]] || die "No downloadable asset found on the latest release."

say "Downloading $(basename "$URL")…"
curl -fsSL --retry 3 -o "$TMP/MacroMaker.zip" "$URL" || die "Download failed."
shasum -a 256 "$TMP/MacroMaker.zip" | awk '{print "  sha256 " $1}'

say "Unzipping…"
ditto -x -k "$TMP/MacroMaker.zip" "$TMP" || die "The zip is corrupt — download it again."
[[ -d "$TMP/$APP_NAME.app" ]] || die "The zip did not contain $APP_NAME.app."

# Close a running copy so the replacement isn't blocked; harmless if it isn't running.
osascript -e 'tell application "Macro Maker" to quit' >/dev/null 2>&1 || true
sleep 1

say "Installing to ${DEST}…"
if [[ -d "$DEST/$APP_NAME.app" ]]; then
  rm -rf "$DEST/$APP_NAME.app.incoming" && mv "$DEST/$APP_NAME.app" "$DEST/$APP_NAME.app.incoming"
fi
ditto "$TMP/$APP_NAME.app" "$DEST/$APP_NAME.app" 2>/dev/null \
  || {
    # Fall back to sudo only if /Applications genuinely refuses (rare on a personal Mac).
    say "/Applications needs your password for this one step."
    sudo ditto "$TMP/$APP_NAME.app" "$DEST/$APP_NAME.app" || die "Could not write to /Applications."
  }

say "Clearing Gatekeeper's quarantine flag…"
xattr -dr com.apple.quarantine "$DEST/$APP_NAME.app" 2>/dev/null || true

say "Verifying the installed app…"
codesign --verify --strict "$DEST/$APP_NAME.app" || die "The installed app failed verification."
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DEST/$APP_NAME.app/Contents/Info.plist")"

# Clean up the old copy only after the new one verifies.
rm -rf "$DEST/$APP_NAME.app.incoming" 2>/dev/null || true

cat <<EOF

✔ Macro Maker $VERSION installed in $DEST

First launch (once):
  1. Open $APP_NAME from Applications (Spotlight works too).
  2. Allow the two permissions macOS asks for:
       • Accessibility — for clicking and pressing keys
       • Input Monitoring — for recording macros
     (System Settings ▸ Privacy & Security; the app's banner opens the right page.)

Upgrading later: run the same command — it replaces the old copy in place.
EOF
