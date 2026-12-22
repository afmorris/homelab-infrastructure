#!/bin/bash
# Builds "~/Applications/Proxy Backup Copy.app" from proxy-backup-copy.applescript.
# Rebuilding changes the app's signature, so macOS asks for permission again.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="${HOME:?}/Applications/Proxy Backup Copy.app"
PLIST="$APP/Contents/Info.plist"

mkdir -p "$HOME/Applications"
osacompile -o "$APP" "$HERE/proxy-backup-copy.applescript"   # replaces an older build

set_key() {
  /usr/libexec/PlistBuddy -c "Delete :$1" "$PLIST" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Add :$1 $2 $3" "$PLIST"
}
set_key CFBundleIdentifier string com.morriscloud.proxybackupcopy
set_key LSUIElement bool true
set_key NSNetworkVolumesUsageDescription string "Proxy Backup Copy keeps a second copy of the proxy backup from the NAS."

codesign --force --sign - "$APP"
echo "built $APP"
