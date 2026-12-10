#!/bin/bash
# Builds "~/Applications/Plex Backup.app" from plex-backup.applescript.
# Rebuilding changes the app's signature, so macOS asks for permission again.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$HOME/Applications/Plex Backup.app"
PLIST="$APP/Contents/Info.plist"

mkdir -p "$HOME/Applications"
rm -rf "$APP"
osacompile -o "$APP" "$HERE/plex-backup.applescript"

set_key() {
  /usr/libexec/PlistBuddy -c "Delete :$1" "$PLIST" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Add :$1 $2 $3" "$PLIST"
}
set_key CFBundleIdentifier string com.morriscloud.plexbackup
set_key LSUIElement bool true
set_key NSNetworkVolumesUsageDescription string "Plex Backup saves a copy of the Plex library to the NAS."

codesign --force --sign - "$APP"
echo "built $APP"
