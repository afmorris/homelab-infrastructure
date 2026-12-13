# Actual Bench

Third-party workbench for [Actual Budget](../actual-budget/): bulk edits, rule
and payee clean-up, reconciliation, queries. Lives on svp01docker01 as a
Portainer stack named `actual-bench` (https://money.morriscloud.com, made with
Home Control: service `money` -> `svp01docker01:3001`, http).

- Stack: `docker-compose.yml`. No secrets in the file.
- Set the Bench sign-in password on the first visit, right after deploying:
  until then, anyone on the home network could set it.
- Connect with **Direct Actual Server**, URL `https://budget.morriscloud.com`.
- "Remember this budget" is on by default and stores the Actual server password
  (encrypted with the Bench password). Untick it unless you want that.
- Enrolling a budget for automations also stores the password, encrypted with
  the vault key that sits in the same volume.
- Backups: `/backups` in the container is the NAS share
  `storage0/data/budget-exports`, copied to Backblaze daily at 05:00. In Bench,
  add `/backups` as a folder destination, enroll the budget (with an Actual API
  key rather than the server password) and schedule a daily backup rule before
  05:00. Bench writes under `/backups/actual-budget/<budget name>/`.
- Data is the `bench-data` volume (`/data`): Bench's own settings and history,
  not a copy of the budget. Covered by the svp01docker01 nightly VM backup.
- Export the budget from Actual before a large bulk edit.
- Upgrade: change the image tag and merge. The stack follows `main`, so
  Portainer redeploys it within about 5 minutes. Check it still opens the budget.
- To rebuild: `python3 stacks/deploy_stack.py actual-bench` (see `../README.md`).
