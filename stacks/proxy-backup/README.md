# proxy-backup

Nightly backup of `morrispi-01`, the Raspberry Pi that runs Nginx Proxy Manager
(NPM) and Portainer. The containers are never stopped.

| Copy | Where | When | Kept |
|---|---|---|---|
| On the Pi | `/var/backups/proxy-backup/` | 03:30 | 3 |
| NAS | `data/backups/morrispi-01/` | 03:30 | 30 |
| Backblaze (encrypted) | bucket `afmorris-proxy-backup` | 04:30 | 30, then 30 more days |
| mac-plex | `~/Backups/morrispi-01/` | 06:30 | 14 |

## What is in an archive

`morrispi-01_YYYY-MM-DD_HHMMSS.tar.gz` (about 80 KB) and a `.sha256` file.

| Path | Contents |
|---|---|
| `npm/npm.sql` | Database dump: proxy hosts, users, certificate records |
| `npm/data/` | NPM's files, with `keys.json`; its logs are left out |
| `npm/letsencrypt/` | Certificates, private keys, DNS credentials |
| `npm/docker-compose.yml` | The live compose file |
| `portainer/data/` | Portainer's data volume |
| `images.txt` | Exact image digests that were running |
| `host/etc/` | `fstab`, and `/etc/letsencrypt` from the Pi itself |

**An archive holds passwords and private keys.** Do not put one in git or in a
shared folder.

## NAS folder

The NAS refuses root, so the Pi writes as uid 1000 with group 20. The folder was
made once from mac-plex:

```sh
mkdir /Volumes/data/backups/morrispi-01
chgrp 20 /Volumes/data/backups/morrispi-01
chmod 770 /Volumes/data/backups/morrispi-01
```

The Pi mounts the share only while it copies, with `soft`, so a NAS that is off
cannot hang the proxy. It does not use the old `/mnt/data` line in the Pi's `fstab`.

## Off-site copy (Backblaze B2)

The NAS encrypts the backups and sends them. It works like the Plex off-site copy
(`stacks/plex-backup/README.md`), and was set up through the NAS and B2 APIs.

| Setting | Value |
|---|---|
| Bucket | `afmorris-proxy-backup`: private, SSE-B2, no Object Lock, hidden versions removed after 30 days |
| Application key | `afmorris-proxy-backup`, that bucket only, same capabilities as the Plex key |
| NAS credential | *Proxy backup* |
| NAS task | *Proxy Backup to Backblaze*: PUSH, SYNC, `/mnt/storage0/data/backups/morrispi-01` to the top of the bucket, daily 04:30 |
| Excluded | `.incomplete_*`, `._*` |
| Encryption | TrueNAS *Remote Encryption* (rclone crypt) on, filename encryption off, no salt. Files in the bucket end in `.bin`. |
| 1Password (Home Admin) | *Backblaze key (afmorris-proxy-backup)* and *Proxy backup encryption password* |

**Without the encryption password the off-site copy cannot be read.**

To get the files back (needs `brew install rclone 1password-cli`):

```sh
item() { op item get "$1" --vault "Home Admin" --fields "label=$2" --reveal; }
export RCLONE_CONFIG_B2PROXY_TYPE=b2
export RCLONE_CONFIG_B2PROXY_ACCOUNT="$(item 'Backblaze key (afmorris-proxy-backup)' keyID)"
export RCLONE_CONFIG_B2PROXY_KEY="$(item 'Backblaze key (afmorris-proxy-backup)' password)"
export RCLONE_CONFIG_PROXYCRYPT_TYPE=crypt
export RCLONE_CONFIG_PROXYCRYPT_REMOTE=b2proxy:afmorris-proxy-backup
export RCLONE_CONFIG_PROXYCRYPT_FILENAME_ENCRYPTION=off
export RCLONE_CONFIG_PROXYCRYPT_PASSWORD="$(item 'Proxy backup encryption password' password | rclone obscure -)"

rclone lsf proxycrypt:
rclone copy proxycrypt: ./proxy-restore
```

Then follow [Restore](#restore).

## Install

On the Pi (from a copy of this folder):

```sh
sudo install -o root -g root -m 755 proxy-backup.sh /usr/local/sbin/proxy-backup
sudo install -o root -g root -m 644 proxy-backup.service proxy-backup.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now proxy-backup.timer
```

On mac-plex:

```sh
install -m 755 proxy-backup-copy.sh ~/bin/proxy-backup-copy.sh
./build-app.sh
install -m 644 com.morriscloud.proxy-backup-copy.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.morriscloud.proxy-backup-copy.plist
```

macOS can ask if the app may use a network volume, and, at the first failure, if it
may send notifications. Click **Allow** for both. Without the second one, failures are
only in the log. The installed files are copies: after an edit here, install again.

## Run and check

```sh
ssh tony@morrispi-01 'sudo systemctl start proxy-backup; journalctl -u proxy-backup -n 20 -o cat'
launchctl kickstart gui/$(id -u)/com.morriscloud.proxy-backup-copy
tail ~/Library/Logs/proxy-backup-copy.log
```

The Mac job shows a notification if it cannot read the NAS (or the NAS hangs), if a
checksum is wrong, or if last night's backup is missing. That last check is what
reports a Pi that has stopped making backups. Nothing reports a Mac job that does not run.

## Restore

Needs a machine with Docker, on the home network.

1. Check and unpack the newest archive:

   ```sh
   shasum -a 256 -c morrispi-01_<stamp>.tar.gz.sha256
   sudo tar -xzpf morrispi-01_<stamp>.tar.gz
   ```

2. Copy `npm/docker-compose.yml`, `npm/data` and `npm/letsencrypt` to
   `~/src/nginx-proxy-manager/`. In the compose file, change the `latest` tags to
   the digests in `images.txt`. Make an empty `data/logs` folder.
3. Start only the database, wait until it is ready, then load the dump:

   ```sh
   cd ~/src/nginx-proxy-manager
   docker compose up -d db
   docker compose exec -T db sh -c 'mariadb -uroot -p"$MYSQL_ROOT_PASSWORD" "$MYSQL_DATABASE"' < /path/to/npm/npm.sql
   docker compose up -d
   ```

   The first start needs internet access: NPM downloads its Cloudflare plug-in
   before the admin page works. Until then port 81 answers 502.
4. Portainer: put `portainer/data` in the `portainer_data` volume before you start
   the Portainer container.
5. `proxy.morriscloud.com` must point to the machine. Give a replacement the Pi's
   reserved address, `192.168.0.112`, or change the record in UniFi.

## Tested on 2026-12-22

- NPM was restored from the mac-plex copy into throwaway containers on mac-plex:
  26 of 26 proxy hosts, 1 certificate, 2 users. The nginx configuration was valid,
  the restored certificate was served and verified, and the login service answered.
- Failure cases gave a non-zero exit: NAS export refused, NAS not mounted on the Mac,
  bad checksum, one missed night, a NAS command that hangs.
- A forced failure through the app made macOS ask for permission to send
  notifications. A notification on screen has not been seen yet.
- Off-site: the first upload succeeded. All 3 archives, downloaded from Backblaze and
  decrypted, matched the NAS copies. The stored files are encrypted.
- Not tested: a restore of Portainer, a restore onto a new Pi, a real sign-in to the
  restored NPM, and the first unattended runs (due 2026-12-23).
