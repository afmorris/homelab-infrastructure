#!/bin/bash
#
# plex-backup.sh: nightly copy of the Plex Media Server library data from
# mac-plex to the NAS. It never stops, restarts or edits Plex. See README.md.
#
# Usage: plex-backup.sh
#   Run by the LaunchAgent com.morriscloud.plex-backup, or by hand.
# Exit status: 0 = copy made and old copies pruned; non-zero = failed (see log).

set -euo pipefail

PLEX_DATA="$HOME/Library/Application Support/Plex Media Server"
DB_DIR="$PLEX_DATA/Plug-in Support/Databases"

# The NAS share. Overridable so the fail-loud path can be tested with a bogus mount.
NAS_MOUNT="${PLEX_BACKUP_MOUNT:-/Volumes/data}"
NAS_SOURCE="${PLEX_BACKUP_SOURCE:-192.168.3.224:/mnt/storage0/data}"
DEST_ROOT="${PLEX_BACKUP_DEST:-$NAS_MOUNT/backups/plex-mac}"
KEEP="${PLEX_BACKUP_KEEP:-14}"
NAS_TRIES=5
NAS_WAIT="${PLEX_BACKUP_WAIT:-60}"   # seconds between tries

LOG="$HOME/Library/Logs/plex-backup.log"
LOCK="$HOME/Library/Logs/plex-backup.lock"

# SQLite databases: copied with VACUUM INTO, never as raw files. The library
# databases need Plex's own SQLite build (stock sqlite3 fails with
# "no such collation sequence: icu_root").
PLEX_SQLITE="/Applications/Plex Media Server.app/Contents/MacOS/Plex SQLite"
DBS="com.plexapp.plugins.library.db com.plexapp.plugins.library.blobs.db com.plexapp.plugins.trakttv.db"

# Refuse to run if the Mac disk is nearly full (the copy itself goes to the NAS).
MIN_FREE_MAC_KB=$((2 * 1024 * 1024))

STAMP="$(date '+%Y-%m-%d_%H%M%S')"
STAGE="$DEST_ROOT/.incomplete_$STAMP"
FINAL="$DEST_ROOT/$STAMP"
START_TS="$(date '+%s')"
LOCK_OWNED=0

log() {
  printf '%s  %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG"
}

die() {
  log "FAILED: $*"
  exit 1
}

# Print the second line (the data line) of df for a path. A dead NFS mount can
# hang df forever, so give up after 30 seconds and print nothing.
df_line() {
  local tmp="$HOME/Library/Logs/.plex-backup-df.$$" p i=0 rc=0
  df -Pk "$1" >"$tmp" 2>/dev/null &
  p=$!
  while kill -0 "$p" 2>/dev/null; do
    i=$((i + 1))
    if [ "$i" -gt 30 ]; then
      kill -9 "$p" 2>/dev/null || true
      rm -f "$tmp"
      return 1
    fi
    sleep 1
  done
  wait "$p" 2>/dev/null || rc=$?
  awk 'NR==2' "$tmp"
  rm -f "$tmp"
  return "$rc"
}

# macOS disconnects the NAS share after an hour without use, and connects it again
# only when something opens a folder in it. df does not count: on a disconnected
# share it reports the source "map". So open the share first. A dead NFS mount can
# hang ls forever, so give up after 60 seconds.
open_nas() {
  local p i=0
  ls "$NAS_MOUNT/" >/dev/null 2>&1 &
  p=$!
  while kill -0 "$p" 2>/dev/null; do
    i=$((i + 1))
    if [ "$i" -gt 60 ]; then
      kill -9 "$p" 2>/dev/null || true
      return 1
    fi
    sleep 1
  done
  wait "$p" 2>/dev/null
}

cleanup() {
  local status=$?
  if [ "$status" -ne 0 ] && [ -d "$STAGE" ]; then
    # Only ever remove our own half-written folder.
    case "$STAGE" in
      "$DEST_ROOT"/.incomplete_*) rm -rf "$STAGE" ;;
    esac
    log "removed incomplete copy $STAGE"
  fi
  if [ "$LOCK_OWNED" -eq 1 ]; then
    rmdir "$LOCK" 2>/dev/null || true
  fi
}
trap cleanup EXIT

mkdir -p "$(dirname "$LOG")"
log "---- plex-backup start ($STAMP)"

# 1. One run at a time.
if ! mkdir "$LOCK" 2>/dev/null; then
  die "another run is in progress (lock folder $LOCK exists). If no run is active, delete that folder."
fi
LOCK_OWNED=1

# 2. The NAS must be mounted. Checking df's source stops a missing mount from
#    silently turning into writes onto the Mac's own disk.
NAS_SRC_NOW=""
for try in $(seq "$NAS_TRIES"); do
  open_nas || true
  NAS_LINE="$(df_line "$NAS_MOUNT")" || NAS_LINE=""
  NAS_SRC_NOW="$(printf '%s\n' "$NAS_LINE" | awk '{print $1}')"
  if [ "$NAS_SRC_NOW" = "$NAS_SOURCE" ]; then break; fi
  log "NAS not ready at $NAS_MOUNT (try $try of $NAS_TRIES, df source: '${NAS_SRC_NOW:-none}')"
  if [ "$try" -lt "$NAS_TRIES" ]; then sleep "$NAS_WAIT"; fi
done
if [ "$NAS_SRC_NOW" != "$NAS_SOURCE" ]; then
  die "$NAS_MOUNT is not the NAS share (df source: '${NAS_SRC_NOW:-none}', expected '$NAS_SOURCE'). Not backing up."
fi
NAS_FREE_KB="$(printf '%s\n' "$NAS_LINE" | awk '{print $4}')"

# 3. The Mac disk must have room for logs and the rest of the system.
MAC_FREE_KB="$(df_line "$HOME" | awk '{print $4}')" || die "could not read free space on the Mac disk."
if [ "$MAC_FREE_KB" -lt "$MIN_FREE_MAC_KB" ]; then
  die "Mac disk has only $((MAC_FREE_KB / 1024)) MB free; refusing to run."
fi

# 4. Sources must exist, and the NAS must have about twice their size free.
for db in $DBS; do
  [ -f "$DB_DIR/$db" ] || die "missing database $DB_DIR/$db"
done
[ -x "$PLEX_SQLITE" ] || die "Plex's SQLite binary is missing: $PLEX_SQLITE"
[ -f "$PLEX_DATA/Preferences.xml" ] || die "missing $PLEX_DATA/Preferences.xml"

SRC_KB="$(du -skc "$DB_DIR"/com.plexapp.plugins.library.db "$DB_DIR"/com.plexapp.plugins.library.blobs.db "$DB_DIR"/com.plexapp.plugins.trakttv.db \
  "$PLEX_DATA/Preferences.xml" "$PLEX_DATA/Plug-in Support/Preferences" "$PLEX_DATA/Plug-in Support/Data" 2>/dev/null | awk 'END{print $1}')"
if [ "$NAS_FREE_KB" -lt $((SRC_KB * 2)) ]; then
  die "NAS has only $((NAS_FREE_KB / 1024)) MB free; the backup needs about $((SRC_KB / 1024)) MB."
fi

if pgrep -f "Plex Media Server.app" >/dev/null 2>&1; then
  log "Plex is running (not touched; SQLite backups are safe while it runs)."
else
  log "Plex is not running; copying the databases as they are."
fi

# 5. Build the copy in a staging folder on the NAS, then rename it into place.
mkdir -p "$DEST_ROOT" 2>/dev/null || die "cannot create $DEST_ROOT on the NAS (permission denied? see README: macOS privacy)"
chmod 700 "$DEST_ROOT" 2>/dev/null || true
mkdir "$STAGE" 2>/dev/null || die "cannot create $STAGE on the NAS (permission denied? see README: macOS privacy)"
chmod 700 "$STAGE"

# VACUUM INTO reads the live database in one pass from a single WAL snapshot.
# (.backup restarts from the beginning whenever Plex writes, which on a busy
# library database may never finish.)
# The SQLite binary can exit 0 while printing an error, so its output is checked too.
# A failed attempt is retried; three failures stop the run.
backup_db() {
  local db="$1" try rc err quick
  for try in 1 2 3; do
    rc=0
    err="$("$PLEX_SQLITE" "$DB_DIR/$db" ".timeout 60000" "VACUUM INTO '$STAGE/$db'" 2>&1)" || rc=$?
    if [ "$rc" -eq 0 ] && [ -z "$err" ] && [ -s "$STAGE/$db" ]; then
      quick="$("$PLEX_SQLITE" "$STAGE/$db" 'PRAGMA quick_check;' 2>&1)" || quick="quick_check failed"
      if [ "$quick" = "ok" ]; then
        return 0
      fi
      log "quick_check on the copy of $db (attempt $try) said: $quick"
    else
      log "sqlite backup of $db (attempt $try) failed, exit $rc: ${err:-no file written}"
    fi
    rm -f "$STAGE/$db" "$STAGE/$db-journal" "$STAGE/$db-wal" "$STAGE/$db-shm"
    [ "$try" -lt 3 ] && sleep 30
  done
  return 1
}

for db in $DBS; do
  log "sqlite backup: $db"
  backup_db "$db" || die "could not make a good copy of $db after 3 tries"
done

log "copy: Preferences.xml (sign-in token inside; kept only on the NAS)"
cp -p "$PLEX_DATA/Preferences.xml" "$STAGE/Preferences.xml"
chmod 600 "$STAGE/Preferences.xml"

mkdir -p "$STAGE/Plug-in Support"
log "copy: Plug-in Support/Preferences and Plug-in Support/Data"
cp -R "$PLEX_DATA/Plug-in Support/Preferences" "$STAGE/Plug-in Support/"
cp -R "$PLEX_DATA/Plug-in Support/Data" "$STAGE/Plug-in Support/"

# 6. Checksums, so a restore can be checked against what was written.
( cd "$STAGE" && find . -type f ! -name MANIFEST.sha256 -print0 | xargs -0 shasum -a 256 > MANIFEST.sha256 )

# 7. Publish the copy under its final name, then prune old copies.
mv "$STAGE" "$FINAL"
SIZE="$(du -sh "$FINAL" | awk '{print $1}')"
log "copy complete: $FINAL ($SIZE)"

# Only folders named exactly like a backup stamp are ever pruned.
ls -1 "$DEST_ROOT" 2>/dev/null \
  | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}$' \
  | sort -r \
  | tail -n +"$((KEEP + 1))" \
  | while read -r old; do
      rm -rf "${DEST_ROOT:?}/${old:?}"
      log "pruned old copy $old (keeping $KEEP)"
    done || log "warning: pruning step had a problem (the new copy is fine)"

log "done in $(( $(date '+%s') - START_TS )) s"
