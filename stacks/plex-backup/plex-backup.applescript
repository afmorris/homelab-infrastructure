-- "Plex Backup" app: runs ~/bin/plex-backup.sh.
-- It exists so macOS can give this one app permission to write to the NAS.
-- A plain launchd script is refused ("Operation not permitted") with no prompt.
try
	do shell script "/bin/bash \"$HOME/bin/plex-backup.sh\" >> \"$HOME/Library/Logs/plex-backup.launchd.log\" 2>&1"
on error
	display notification "Details are in ~/Library/Logs/plex-backup.log" with title "Plex backup failed"
	delay 5
end try
