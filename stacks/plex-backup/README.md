# plex-backup (mac-plex to NAS)

A nightly copy of the Plex Media Server library data, so a dead Mac disk does
not mean rebuilding Plex by hand. It runs on mac-plex (192.168.3.71) and
writes to the NAS (TrueNAS, 192.168.3.224) under `/Volumes/data/backups/plex-mac/`.

It never stops, restarts or edits Plex, and it never touches Plex's data folder.

## What is copied

Source: `~/Library/Application Support/Plex Media Server/`

| Item | How | Why |
|---|---|---|
| `Plug-in Support/Databases/com.plexapp.plugins.library.db` (about 0.6 GB) | `VACUUM INTO` via Plex's SQLite | Watch history, collections, library, settings |
| `Plug-in Support/Databases/com.plexapp.plugins.library.blobs.db` (about 0.7 GB) | `VACUUM INTO` via Plex's SQLite | Companion database, needed with the library DB |
| `Plug-in Support/Databases/com.plexapp.plugins.trakttv.db` (about 4 MB) | `VACUUM INTO` via Plex's SQLite | Trakt plugin state |
| `Preferences.xml` | plain copy, mode 0600 | Server settings and identity (see the warning below) |
| `Plug-in Support/Preferences`, `Plug-in Support/Data` (about 45 MB) | plain copy | Plugin settings and data |
| `MANIFEST.sha256` | written by the script | Checksums of every file in the copy |

Live SQLite files are never copied raw. The databases are copied with
`VACUUM INTO`, which reads one consistent snapshot while Plex keeps running.
It must be Plex's own SQLite binary (`/Applications/Plex Media Server.app/Contents/MacOS/Plex SQLite`):
the stock macOS `sqlite3` cannot open the library database ("no such collation
sequence: icu_root"). Plain `sqlite3 .backup` was tried first and never
finished on the busy library database. Each copy is checked with `PRAGMA quick_check`.

**Not copied, on purpose:**

- `Cache` (about 4.3 GB), `Codecs`, `Crash Reports`, `Logs`, `Updates`,
  `Scanners`, `Plug-ins`, `Diagnostics`, `Drivers`: regenerated or reinstalled
  by Plex.
- `Plug-in Support/Caches`, `Music Analysis`: regenerable.
- `.LocalAdminToken`: a local admin secret. Excluded.
- Plex's own dated database copies (`...db-YYYY-MM-DD`): they sit on the same
  disk as the live database, so they are not a real backup.
- `Metadata` and `Media` (posters and artwork): both are symlinks to
  `/Volumes/metadata/`, so they already live on the NAS and are not on the Mac
  disk. The script does not follow them. Artwork can be re-downloaded anyway.
  Recommended: make sure the NAS `metadata` dataset has periodic snapshots
  (not done by this stack).

Size and time of one copy, measured on 2026-12-09: 913 MB, about 13 minutes
(785 s) while Plex was running (a run on 2026-12-10 took 38 minutes). From the log: the library database about 2
minutes, the blobs database about 7 minutes, the small files and checksums about
4.5 minutes.

**Metadata (posters and artwork) is not copied.** It is already on the NAS
(see above), and it is re-downloadable, so it is not worth copying again. This
was a recommendation, not a measured choice.

## Warning: `Preferences.xml` contains Plex's sign-in token

`Preferences.xml` holds the server's Plex sign-in token. Anyone with a copy
can act as this server on Plex's account. The backup copies it because it
holds the server identity and settings, so a restore comes back as the same
server.

Rules that follow from this:

- The copy lives only on the private NAS folder `backups/plex-mac/` (folder
  0700, files 0600).
- Never paste its contents anywhere. The checksum in `MANIFEST.sha256` is
  safe to share.
- Off-site copies (see below) must be encrypted, or must exclude
  `Preferences.xml`.
- If the token is ever exposed, sign out and back in to Plex, which revokes
  and replaces it.

## Where it writes

```
/Volumes/data/backups/plex-mac/
  2026-12-09_053000/        one dated copy (the newest 14 are kept)
    com.plexapp.plugins.library.db
    com.plexapp.plugins.library.blobs.db
    com.plexapp.plugins.trakttv.db
    Preferences.xml
    Plug-in Support/...
    MANIFEST.sha256
```

- A copy is first written to `.incomplete_<stamp>` and renamed only when it
  is complete and checked. A failed run deletes its own incomplete folder.
- Only folders named exactly like `YYYY-MM-DD_HHMMSS` are ever pruned. After
  each successful run, all but the newest 14 are deleted.
- Approximate space: 14 copies at about 1.3 GB each is about 18 GB on the NAS.

## When it runs

- LaunchAgent `com.morriscloud.plex-backup`, every day at **05:30**.
  05:30 is after Plex's maintenance window (its own dated database copies
  appear at 02:05), so it avoids overlapping with Plex's cleanup jobs.
- If the Mac is asleep at 05:30, launchd runs the job when it wakes.
- The LaunchAgent opens a small app, `~/Applications/Plex Backup.app`, which
  runs the script. The app is needed because macOS refuses a plain launchd
  script that writes to a network share ("Operation not permitted"). An app can
  ask once, and Tony clicks **Allow**. This gives that one app access to network
  volumes only, not Full Disk Access.
- A failed run shows a "Plex backup failed" notification on the Mac.

## Failure behaviour

The script exits non-zero and writes a `FAILED:` line to the log in these cases:

- The NAS is not mounted at `/Volumes/data` after 5 tries, one minute apart. macOS
  disconnects the share after an hour without use, so each try opens the share first
  (60 second limit), then reads its source with `df` (30 second limit).
  The check compares the mount's source with `192.168.3.224:/mnt/storage0/data`,
  so a missing mount can never turn into writes onto the Mac disk.
- The Mac disk has less than 2 GB free.
- The NAS has less than twice the needed space free.
- A database copy fails 3 times (each try is retried after 30 seconds).
- Another run holds the lock folder `~/Library/Logs/plex-backup.lock`.
- The script cannot create folders on the NAS (for example the app's network
  volume permission was turned off: System Settings, Privacy & Security, Files &
  Folders, Plex Backup).

Log: `~/Library/Logs/plex-backup.log`. LaunchAgent output:
`~/Library/Logs/plex-backup.launchd.log`.

If a crash leaves the lock folder behind (the script says so in the log),
check that no run is active, then delete the lock folder.

## Installed copies (not in git)

| Repo file | Installed as |
|---|---|
| `plex-backup.sh` | `~/bin/plex-backup.sh` |
| `com.morriscloud.plex-backup.plist` | `~/Library/LaunchAgents/com.morriscloud.plex-backup.plist` |
| `plex-backup.applescript` (built by `build-app.sh`) | `~/Applications/Plex Backup.app` |

launchd cannot read this repo's working tree from a branch that is not
checked out, and macOS privacy rules block launchd jobs from `~/Documents`.
So the installed script is a copy outside the repo. **After any edit to
`plex-backup.sh`, copy it again to `~/bin/`.** Then reload the agent.

Install (run on mac-plex, from the repo):

```sh
cp stacks/plex-backup/plex-backup.sh ~/bin/plex-backup.sh
chmod 755 ~/bin/plex-backup.sh
stacks/plex-backup/build-app.sh
cp stacks/plex-backup/com.morriscloud.plex-backup.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.morriscloud.plex-backup.plist
```

The first run asks "Plex Backup would like to access files on a network
volume". Click **Allow**. Rebuilding the app makes macOS ask again, so run it
once afterwards while someone is at the Mac. Editing the script does not need a
rebuild.

Run now, by hand:

```sh
launchctl kickstart gui/$(id -u)/com.morriscloud.plex-backup
```

Reload after editing the plist:

```sh
launchctl bootout gui/$(id -u)/com.morriscloud.plex-backup
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.morriscloud.plex-backup.plist
```

## How to restore

Restoring puts the old database back under a running Plex, so do it with Plex
fully stopped. Pick the copy you want; the newest is the last folder name.

1. Quit Plex Media Server from its menu bar icon. Confirm it is gone:
   `pgrep -fl "Plex Media Server"` shows nothing.
2. Check the copy first. In the dated folder, run
   `shasum -a 256 -c MANIFEST.sha256`. Every line should say `OK`.
3. Move the current (broken or old) databases aside, do not delete them:
   `mv "…/Plug-in Support/Databases/com.plexapp.plugins.library.db" "…/com.plexapp.plugins.library.db.old"`
   and the same for the blobs and trakt databases. Also remove the matching
   `-wal` and `-shm` files if they exist, next to the old database.
4. Copy the three database files from the backup into
   `~/Library/Application Support/Plex Media Server/Plug-in Support/Databases/`.
5. Copy `Preferences.xml` back to `~/Library/Application Support/Plex Media Server/`
   (if this is a new Mac, it is the same server identity).
6. Copy `Plug-in Support/Preferences` and `Plug-in Support/Data` back the same way.
7. Start Plex Media Server. Check `curl http://localhost:32400/identity` returns the server
   identity, then open the web app and check a library.

On a new Mac, also re-download or restore `Metadata` and `Media` from the NAS
`metadata` dataset, and point the Plex libraries at the media folders.

## Off-site copy (Backblaze B2)

Every day at **08:00** (NAS time, after the 05:30 copy) the NAS sends the
backup folder to Backblaze, encrypted before it leaves the house, so
`Preferences.xml` is never readable off-site.

| Setting | Value |
|---|---|
| Bucket | `afmorris-plex-backup`: private, SSE-B2 default encryption, no Object Lock, hidden (deleted or replaced) versions removed after 30 days |
| Application key | `afmorris-plex-backup`, that bucket only. Capabilities: `listBuckets`, `listAllBucketNames`, `readBuckets`, `readBucketEncryption`, `listFiles`, `readFiles`, `writeFiles`, `deleteFiles` |
| NAS credential | *Plex backup* (Credentials, Backup Credentials, Cloud Credentials) |
| NAS task | *Plex Backup to Backblaze*: PUSH, SYNC, `/mnt/storage0/data/backups/plex-mac` to the top of the bucket, daily 08:00 |
| Excluded | `.incomplete_*/**`, `._*` |
| Encryption | TrueNAS *Remote Encryption* (rclone crypt) on, filename encryption off, no salt. Files in the bucket end in `.bin`. |
| 1Password (Home) | *Backblaze key (afmorris-plex-backup)* and *Plex backup encryption password* |

**Without the encryption password the off-site copy cannot be read.**

SYNC makes the bucket match the NAS folder, so a copy pruned on the NAS is
hidden in the bucket and removed for good 30 days later.

**Making a new key:** TrueNAS 25.04.2.6 signs in to Backblaze with the old B2
API. A key made with version 5 of the `b2` command-line tool is refused ("not
currently supported on API version number 1"). Make the key with the
`b2_create_key` call of the v2 API, passing a single `bucketId`.

### Getting files back from Backblaze

Needs `rclone` and the 1Password CLI (`brew install rclone 1password-cli`).
The Backblaze website and Cyberduck cannot decrypt these files.

```sh
item() { op item get "$1" --vault "Home Admin" --fields "label=$2" --reveal; }
export RCLONE_CONFIG_B2PLEX_TYPE=b2
export RCLONE_CONFIG_B2PLEX_ACCOUNT="$(item 'Backblaze key (afmorris-plex-backup)' keyID)"
export RCLONE_CONFIG_B2PLEX_KEY="$(item 'Backblaze key (afmorris-plex-backup)' password)"
export RCLONE_CONFIG_PLEXCRYPT_TYPE=crypt
export RCLONE_CONFIG_PLEXCRYPT_REMOTE=b2plex:afmorris-plex-backup
export RCLONE_CONFIG_PLEXCRYPT_FILENAME_ENCRYPTION=off
export RCLONE_CONFIG_PLEXCRYPT_PASSWORD="$(item 'Plex backup encryption password' password | rclone obscure -)"

rclone lsf plexcrypt:                                   # the dated copies
rclone copy plexcrypt:YYYY-MM-DD_HHMMSS ./plex-restore  # download and decrypt one
cd plex-restore && grep -v '/\._' MANIFEST.sha256 | shasum -a 256 -c -   # every line should say OK
```

The `grep` skips the macOS `._*` files. They are in the manifest but are not
uploaded, so a plain `shasum -c` would report them as missing.

Then follow [How to restore](#how-to-restore), skipping its checksum step.

## Current status (2026-12-22)

- **Scheduled run: works.** Started through the LaunchAgent on 2026-12-10, after
  Tony allowed Plex Backup to use network volumes. Copy `2026-12-10_120935`,
  913 MB, all 1,191 checksums in the manifest match.
- One run takes 13 to 40 minutes (785 s on 2026-12-09, 2311 s on 2026-12-10).
- Unattended 05:30 runs from 2026-12-11 to 2026-12-22: 7 worked, 5 failed. The NAS did
  not answer on 2026-12-11. On the other 4 nights the share was disconnected because
  nobody had used it. The script now opens the share first and retries (2026-12-22).
- Full run with that fix on 2026-12-22, through the LaunchAgent: 512 s, all 1,191
  checksums match, same number of library items and watch history as the live database.
  The next unattended run is due on 2026-12-23.
- Restore steps above are written but have not been run.
- Off-site copy: set up on 2026-12-10. The first upload succeeded (1,072 files,
  2.4 GiB, 15 minutes). One file downloaded from Backblaze and decrypted
  matched its checksum in `MANIFEST.sha256`. A full restore from Backblaze has
  not been run.
