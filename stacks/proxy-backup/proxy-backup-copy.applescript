-- "Proxy Backup Copy" app: runs ~/bin/proxy-backup-copy.sh.
-- It exists so macOS can give this one app permission to read the NAS.
-- A plain launchd script is refused ("Operation not permitted") with no prompt.
try
	do shell script "/bin/bash \"$HOME/bin/proxy-backup-copy.sh\" >> \"$HOME/Library/Logs/proxy-backup-copy.log\" 2>&1"
on error
	display notification "Details are in ~/Library/Logs/proxy-backup-copy.log" with title "Proxy backup problem"
	delay 5
end try
