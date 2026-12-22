#!/bin/bash
#
# proxy-backup.sh: nightly backup of Nginx Proxy Manager and Portainer on
# morrispi-01, copied to the NAS. It never stops or restarts a container.
# See README.md.
#
# Run as root by proxy-backup.timer, or by hand: sudo /usr/local/sbin/proxy-backup
# Exit status: 0 = archive made AND copied to the NAS; non-zero = failed.

set -euo pipefail
umask 077

NPM_DIR=/home/tony/src/nginx-proxy-manager
NPM_DB_CONTAINER=nginx-proxy-manager-db-1
NPM_APP_CONTAINER=nginx-proxy-manager-app-1
PORTAINER_DATA=/var/lib/docker/volumes/portainer_data/_data

LOCAL_DIR=/var/backups/proxy-backup
LOCAL_KEEP=3
NAS_EXPORT="${PROXY_BACKUP_NAS:-truenas:/mnt/storage0/data}"
NAS_SUBDIR=backups/morrispi-01
NAS_KEEP=30
MIN_FREE_KB=$((1024 * 1024))

STAMP="$(date '+%Y-%m-%d_%H%M%S')"
NAME="morrispi-01_$STAMP.tar.gz"
NAME_RE='^morrispi-01_[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}\.tar\.gz$'
WORK=""
NAS_MNT=""

log() { printf '%s\n' "$*"; }
die() { log "FAILED: $*" >&2; exit 1; }

cleanup() {
  if [ -n "$NAS_MNT" ]; then
    if mountpoint -q "$NAS_MNT"; then umount "$NAS_MNT" || umount -l "$NAS_MNT" || true; fi
    rmdir "$NAS_MNT" 2>/dev/null || true
  fi
  if [ -n "$WORK" ]; then rm -rf "${WORK:?}"; fi
  rm -f "${LOCAL_DIR:?}/.incomplete_${NAME:?}"
}
trap cleanup EXIT

# Delete all but the newest $2 archives in folder $1, running as $3 if given.
# Only touches files named exactly like one of our archives.
prune() {
  local dir="$1" keep="$2" as="${3:-env}" old
  "$as" find "$dir" -maxdepth 1 -type f -printf '%f\n' | { grep -E "$NAME_RE" || true; } | sort -r \
    | tail -n +"$((keep + 1))" | while read -r old; do
        "$as" rm -f "${dir:?}/${old:?}" "${dir:?}/${old:?}.sha256"
        log "pruned $dir/$old"
      done
}

[ "$(id -u)" -eq 0 ] || die "run as root"
exec 9>/run/lock/proxy-backup.lock
flock -n 9 || die "another run is in progress"

install -d -m 700 "$LOCAL_DIR"
free_kb="$(df -Pk "$LOCAL_DIR" | awk 'NR==2 {print $4}')"
[ "$free_kb" -ge "$MIN_FREE_KB" ] || die "only $((free_kb / 1024)) MB free on the Pi"

# 1. Collect.
WORK="$(mktemp -d /var/tmp/proxy-backup.XXXXXX)"
S="$WORK/morrispi-01"
mkdir -p "$S/npm" "$S/portainer" "$S/host/etc"

# The database is dumped with its own tools; its live files are never copied.
# shellcheck disable=SC2016  # expands inside the container
docker exec "$NPM_DB_CONTAINER" sh -c \
  'D=$(command -v mariadb-dump || command -v mysqldump); MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec "$D" -uroot --routines "$MYSQL_DATABASE"' \
  > "$S/npm/npm.sql" || die "database dump failed"
last="$(tail -n 1 "$S/npm/npm.sql")"
case "$last" in *'Dump completed'*) ;; *) die "database dump is not complete" ;; esac
# shellcheck disable=SC2016  # literal backticks
grep -q 'CREATE TABLE `proxy_host`' "$S/npm/npm.sql" || die "database dump has no proxy_host table"

cp -p "$NPM_DIR/docker-compose.yml" "$S/npm/"
tar -C "$NPM_DIR" --exclude=data/logs -cf - data letsencrypt | tar -C "$S/npm" -xpf -
[ -s "$S/npm/data/keys.json" ] || die "keys.json is missing from the copy"

# Which image versions were running (the compose file only says "latest").
for c in "$NPM_APP_CONTAINER" "$NPM_DB_CONTAINER" portainer; do
  img="$(docker inspect -f '{{.Image}}' "$c")"
  docker image inspect -f "$c {{join .RepoTags \",\"}} {{join .RepoDigests \",\"}}" "$img"
done > "$S/images.txt"

# Portainer's database is one file. Copy again if it changed during the copy.
for try in 1 2 3; do
  before="$(sha256sum < "$PORTAINER_DATA/portainer.db")"
  rm -rf "${S:?}/portainer/data"
  cp -a "$PORTAINER_DATA" "$S/portainer/data"
  if [ "$before" = "$(sha256sum < "$S/portainer/data/portainer.db")" ] \
     && [ "$before" = "$(sha256sum < "$PORTAINER_DATA/portainer.db")" ]; then break; fi
  [ "$try" -lt 3 ] || die "Portainer's database kept changing"
  sleep 5
done

cp -p /etc/fstab "$S/host/etc/"
if [ -d /etc/letsencrypt ]; then cp -a /etc/letsencrypt "$S/host/etc/"; fi

# 2. Pack and check.
tar -C "$WORK" -czf "$LOCAL_DIR/.incomplete_$NAME" morrispi-01
gzip -t "$LOCAL_DIR/.incomplete_$NAME" || die "archive is damaged"
tar -tzf "$LOCAL_DIR/.incomplete_$NAME" > "$WORK/list"
for f in npm/npm.sql npm/docker-compose.yml npm/data/keys.json portainer/data/portainer.db; do
  grep -qx "morrispi-01/$f" "$WORK/list" || die "archive is missing $f"
done
mv "$LOCAL_DIR/.incomplete_$NAME" "$LOCAL_DIR/$NAME"
(cd "$LOCAL_DIR" && sha256sum "$NAME" > "$NAME.sha256")
log "archive ready: $LOCAL_DIR/$NAME ($(du -h "$LOCAL_DIR/$NAME" | cut -f1))"
prune "$LOCAL_DIR" "$LOCAL_KEEP"

# 3. Copy to the NAS. The share is mounted only for this step, with "soft", so
#    a NAS that is off can never hang the Pi that runs the proxy.
NAS_MNT="$(mktemp -d /run/proxy-backup.XXXXXX)"
mounted=0
for try in 1 2 3; do
  if timeout 60 mount -t nfs -o soft,timeo=100,retrans=3,nosuid,nodev,noexec "$NAS_EXPORT" "$NAS_MNT"; then
    mounted=1; break
  fi
  log "NAS mount failed (try $try of 3)"
  if [ "$try" -lt 3 ]; then sleep "${PROXY_BACKUP_RETRY_WAIT:-60}"; fi
done
[ "$mounted" -eq 1 ] || die "cannot reach the NAS; the archive is only on the Pi"

# The NAS refuses root, so this step runs as tony with group 20 ("dialout" here,
# "staff" on mac-plex), which is the group that may write to this one folder.
as_nas() { setpriv --reuid=1000 --regid=20 --clear-groups -- "$@"; }
D="$NAS_MNT/$NAS_SUBDIR"
as_nas test -w "$D" || die "cannot write to $NAS_SUBDIR on the NAS (see README: NAS folder)"
as_nas find "$D" -maxdepth 1 -type f -name '.incomplete_morrispi-01_*' -delete
want="$(cut -d' ' -f1 "$LOCAL_DIR/$NAME.sha256")"
# shellcheck disable=SC2016  # $1 expands in the inner shell
put() { as_nas sh -c 'umask 027; cat > "$1"' sh "$1"; }
put "$D/.incomplete_$NAME" < "$LOCAL_DIR/$NAME" || die "copy to the NAS failed"
got="$(as_nas sha256sum "$D/.incomplete_$NAME" | cut -d' ' -f1)"
[ "$want" = "$got" ] || die "the NAS copy does not match"
put "$D/$NAME.sha256" < "$LOCAL_DIR/$NAME.sha256"
# The NAS ignores umask, so set the file permissions explicitly.
as_nas chmod 640 "$D/.incomplete_$NAME" "$D/$NAME.sha256" || die "cannot make the NAS copy private"
as_nas mv "$D/.incomplete_$NAME" "$D/$NAME"
prune "$D" "$NAS_KEEP" as_nas
log "done: copied to the NAS as $NAS_SUBDIR/$NAME"
