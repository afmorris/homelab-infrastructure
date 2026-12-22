#!/bin/bash
#
# proxy-backup-copy.sh: keeps a second copy of the proxy backups on mac-plex,
# because the NAS runs on the Proxmox server. See README.md.
#
# Usage: proxy-backup-copy.sh
#   Run by "~/Applications/Proxy Backup Copy.app", or by hand.
# Exit status: 0 = last night's backup is here and checked.

set -euo pipefail
umask 077

NAS_MOUNT="${PROXY_COPY_MOUNT:-/Volumes/data}"
NAS_SOURCE="192.168.3.224:/mnt/storage0/data"
SRC="${PROXY_COPY_SRC:-$NAS_MOUNT/backups/morrispi-01}"
DEST="${PROXY_COPY_DEST:-$HOME/Backups/morrispi-01}"
KEEP=14
WAIT="${PROXY_COPY_WAIT:-30}"
LIMIT="${PROXY_COPY_LIMIT:-60}"   # seconds before a NAS command counts as hung
NAME_RE='^morrispi-01_[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}\.tar\.gz$'

log() { printf '%s  %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
die() { log "FAILED: $*"; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/proxy-backup-copy.XXXXXX")"
trap 'rm -rf "${TMP:?}"' EXIT

# Run a command that touches the NAS, with its output in $TMP/out. If the NAS goes
# away, such a command can hang forever, so give up after $LIMIT seconds. A killed
# command is not waited for, because it can stay stuck.
nas() {
  local p i=0
  "$@" >"$TMP/out" 2>/dev/null &
  p=$!
  while kill -0 "$p" 2>/dev/null; do
    i=$((i + 1))
    if [ "$i" -gt $((LIMIT * 5)) ]; then
      disown "$p" 2>/dev/null || true
      kill -9 "$p" 2>/dev/null || true
      log "no answer from the NAS in $LIMIT seconds ($1)"
      return 1
    fi
    sleep 0.2
  done
  wait "$p"
}

# The NAS share mounts itself when a folder in it is opened, so open it first
# and give it a few tries.
ok=0
for try in 1 2 3 4 5; do
  if nas ls "$NAS_MOUNT/backups" && nas df -Pk "$NAS_MOUNT" \
     && [ "$(awk 'NR==2 {print $1}' "$TMP/out")" = "$NAS_SOURCE" ]; then ok=1; break; fi
  if [ "$try" -lt 5 ]; then sleep "$WAIT"; fi
done
[ "$ok" -eq 1 ] || die "the NAS is not mounted at $NAS_MOUNT"

nas ls -1 "$SRC" || die "cannot read $SRC"
newest="$(grep -E "$NAME_RE" "$TMP/out" | sort | tail -n 1)" || true
[ -n "$newest" ] || die "no backups found in $SRC"

mkdir -p "$DEST"
chmod 700 "$DEST"
if [ ! -f "$DEST/$newest" ]; then
  nas cat "$SRC/$newest.sha256" || die "cannot read the checksum of $newest"
  want="$(awk '{print $1}' "$TMP/out")"
  nas cp "$SRC/$newest" "$DEST/.incomplete_$newest" || die "cannot copy $newest"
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

# The Pi makes a backup at 03:30. If the newest one is older than the last 03:00,
# last night's backup is missing. (Before 04:00, last night means yesterday.)
stamp="${newest#morrispi-01_}"; stamp="${stamp%.tar.gz}"
cutoff="$(date '+%Y-%m-%d')_030000"
if [ "$(date '+%H')" -lt 4 ]; then cutoff="$(date -v-1d '+%Y-%m-%d')_030000"; fi
[[ "$stamp" > "$cutoff" ]] || die "last night's backup is missing; the newest is $stamp. Look at the Pi."
log "done: the newest backup is $stamp"
