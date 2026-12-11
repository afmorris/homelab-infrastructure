# Docker stacks

## New stack on svp01docker01

1. Merge the `stacks/<name>/` folder to `main`.
2. From a Mac on the home network:

   ```sh
   python3 stacks/deploy_stack.py <name> --dry-run
   python3 stacks/deploy_stack.py <name>
   ```

3. If it needs a web address, make it with Home Control.

The script creates a Portainer stack that follows this repo. From then on
Portainer checks every 5 minutes and redeploys when `main` changes, so
**merging is deploying**. Polling is set on the repository, not on one stack: it
covers every Portainer stack that pulls from here.

It needs a Portainer access token (**My account → Access tokens**), saved in the
password manager (suggested entry: **Portainer API token (claude)**, Home Admin
vault) and in the Keychain:

```sh
security add-generic-password -U -s portainer-api -a claude -w
```

The token can do whatever that Portainer user can.

The script only creates. A stack made by pasting into Portainer has to be
removed there first (keep its volumes), then created with the same name so the
volumes are reused. Back up its data before that.

`icloud-backup` runs on TrueNAS, not Portainer, and the script refuses it.
