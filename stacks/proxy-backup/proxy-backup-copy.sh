#!/bin/bash
#
# proxy-backup-copy.sh: keeps a second copy of the proxy backups on mac-plex,
# because the NAS runs on the Proxmox server. See README.md.
#
# Usage: proxy-backup-copy.sh
#   Run by "~/Applications/Proxy Backup Copy.app", or by hand.
# Exit status: 0 = the newest NAS backup is here, checked, and recent.

set -euo pipefail
umask 077

NAS_MOUNT="${PROXY_COPY_MOUNT:-/Volumes/data}"
NAS_SOURCE="192.168.3.224:/mnt/storage0/data"
SRC="${PROXY_COPY_SRC:-$NAS_MOUNT/backups/morrispi-01}"
DEST="${PROXY_COPY_DEST:-$HOME/Backups/morrispi-01}"
KEEP=14
MAX_AGE_HOURS=30
WAIT="${PROXY_COPY_WAIT:-30}"
NAME_RE='^morrispi-01_[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}\.tar\.gz$'

log() { printf '%s  %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
die() { log "FAILED: $*"; exit 1; }

# The NAS share mounts itself when a folder in it is opened, so open it first
# and give it a few tries.
ok=0
for try in 1 2 3 4 5; do
  ls "$NAS_MOUNT/backups" >/dev/null 2>&1 || true
  if [ "$(df -Pk "$NAS_MOUNT" 2>/dev/null | awk 'NR==2 {print $1}')" = "$NAS_SOURCE" ]; then ok=1; break; fi
  if [ "$try" -lt 5 ]; then sleep "$WAIT"; fi
done
[ "$ok" -eq 1 ] || die "the NAS is not mounted at $NAS_MOUNT"

list="$(ls -1 "$SRC" 2>/dev/null)" || die "cannot read $SRC"
newest="$(printf '%s\n' "$list" | grep -E "$NAME_RE" | sort | tail -n 1)" || true
[ -n "$newest" ] || die "no backups found in $SRC"

mkdir -p "$DEST"
chmod 700 "$DEST"
if [ ! -f "$DEST/$newest" ]; then
  cp "$SRC/$newest" "$DEST/.incomplete_$newest"
  want="$(awk '{print $1}' "$SRC/$newest.sha256")"
  got="$(shasum -a 256 "$DEST/.incomplete_$newest" | awk '{print $1}')"
  if [ -z "$want" ] || [ "$want" != "$got" ]; then
    rm -f "${DEST:?}/.incomplete_${newest:?}"
    die "checksum of $newest does not match"
  fi
  printf '%s  %s\n' "$want" "$newest" > "$DEST/$newest.sha256"
  mv "$DEST/.incomplete_$newest" "$DEST/$newest"
  log "copied $newest"
else
  log "already have $newest"
fi

# Only files named exactly like a backup are pruned.
find "$DEST" -maxdepth 1 -type f | sed 's#.*/##' | { grep -E "$NAME_RE" || true; } | sort -r \
  | tail -n +"$((KEEP + 1))" | while read -r old; do
      rm -f "${DEST:?}/${old:?}" "${DEST:?}/${old:?}.sha256"
      log "pruned $old"
    done

# An old newest backup means that the Pi has stopped making them.
stamp="${newest#morrispi-01_}"; stamp="${stamp%.tar.gz}"
made="$(date -j -f '%Y-%m-%d_%H%M%S' "$stamp" '+%s')"
age=$(( ($(date '+%s') - made) / 3600 ))
[ "$age" -le "$MAX_AGE_HOURS" ] || die "the newest backup is $age hours old; the Pi may not be making them"
log "done: newest backup is $age hours old"
