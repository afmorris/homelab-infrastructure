#!/usr/bin/env python3
"""Create a Portainer stack on svp01docker01 that follows this repo's main branch.

    python3 stacks/deploy_stack.py NAME [--dry-run] [--yes]

It only creates. It never changes or removes an existing stack. After this,
Portainer polls the repo and redeploys when main changes.

The Portainer access token is read from the macOS Keychain (item
`portainer-api`, account `claude`). Secrets a stack needs are typed at a hidden
prompt and go to Portainer's stack environment, never to this repo.
"""

import argparse
import getpass
import json
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request

PORTAINER = "https://portainer.morriscloud.com"
REPO = "https://github.com/afmorris/homelab-infrastructure"
RAW = "https://raw.githubusercontent.com/afmorris/homelab-infrastructure/main"
BRANCH = "refs/heads/main"
POLL_EVERY = "5m"
WAIT_SECONDS = 600
ACTIVE, DEPLOYING, FAILED = 1, 3, 4


class Stop(Exception):
    """A problem to report in plain words."""


class NoRedirect(urllib.request.HTTPRedirectHandler):
    # A redirect would carry the token to wherever it points.
    def redirect_request(self, *args, **kwargs):
        return None


def read_token():
    found = subprocess.run(
        ["security", "find-generic-password", "-s", "portainer-api", "-a", "claude", "-w"],
        capture_output=True, text=True,
    )
    if found.returncode != 0 or not found.stdout.strip():
        raise Stop(
            "No Portainer token in the Keychain. In Portainer: My account > Access tokens > "
            "Add access token. Then run this and paste it at the prompt:\n"
            "  security add-generic-password -U -s portainer-api -a claude -w"
        )
    return found.stdout.strip()


def make_api(token):
    opener = urllib.request.build_opener(NoRedirect)

    def api(method, path, body=None):
        request = urllib.request.Request(
            f"{PORTAINER}/api{path}",
            method=method,
            data=None if body is None else json.dumps(body).encode(),
            headers={"X-API-Key": token, "Content-Type": "application/json"},
        )
        try:
            with opener.open(request, timeout=120) as response:
                return json.loads(response.read() or "null")
        except urllib.error.HTTPError as error:
            detail = error.read().decode(errors="replace")[:500]
            raise Stop(f"Portainer said {error.code} to {method} {path}: {detail}") from None
        except urllib.error.URLError as error:
            raise Stop(f"Can't reach {PORTAINER}: {error.reason}") from None

    return api


def fetch(path):
    """A file as it is on main, or None if it isn't there."""
    try:
        with urllib.request.urlopen(f"{RAW}/{path}", timeout=30) as response:
            return response.read().decode()
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise Stop(f"GitHub said {error.code} for {path}") from None
    except urllib.error.URLError as error:
        raise Stop(f"Can't reach GitHub: {error.reason}") from None


def needed_variables(compose):
    """Names the compose file reads that have no default."""
    text = "\n".join(l for l in compose.splitlines() if not l.lstrip().startswith("#"))
    if re.search(r"^\s*env_file\s*:", text, re.MULTILINE):
        raise Stop("This compose file uses env_file, so it isn't set up to run from Portainer.")
    names = []
    for match in re.finditer(r"(?<!\$)\$\{([A-Za-z_][A-Za-z0-9_]*)([^}]*)\}", text):
        name, rest = match.groups()
        if not rest.startswith(("-", ":-")) and name not in names:
            names.append(name)
    return names


def read_values(names):
    if not names:
        return []
    if not sys.stdin.isatty():
        raise Stop(
            f"This stack needs {', '.join(names)}. Run this script yourself in a terminal "
            "so you can type them at the hidden prompt."
        )
    values = []
    for name in names:
        value = getpass.getpass(f"{name} (hidden): ")
        if not value:
            raise Stop(f"{name} can't be empty.")
        values.append({"name": name, "value": value})
    return values


def find_environment(api):
    environments = api("GET", "/endpoints")
    if len(environments) != 1:
        raise Stop(f"Expected one Portainer environment, found {len(environments)}.")
    return environments[0]["Id"]


def find_source(api):
    """Portainer's record of this repo, if it has one. Polling is set on it."""
    wanted = REPO.lower()
    matches = [
        s for s in api("GET", "/gitops/sources?type=git")
        if s["url"].lower().rstrip("/").removesuffix(".git") == wanted
    ]
    if len(matches) > 1:
        raise Stop("Portainer has this repo listed more than once. Tidy that up in Portainer first.")
    return matches[0] if matches else None


def deploy(api, name, env, source, environment):
    if source is None:
        source = api("POST", "/gitops/sources/git", {"url": REPO, "interval": POLL_EVERY})
    elif not source.get("interval"):
        api("PUT", f"/gitops/sources/{source['id']}", {"interval": POLL_EVERY})
    stack = api(
        "POST",
        f"/stacks/create/standalone/repository?endpointId={environment}",
        {
            "name": name,
            "sourceID": source["id"],
            "repositoryReferenceName": BRANCH,
            "composeFile": f"stacks/{name}/docker-compose.yml",
            "env": env,
        },
    )
    # Portainer answers at once and deploys in the background.
    deadline = time.monotonic() + WAIT_SECONDS
    while stack["Status"] == DEPLOYING and time.monotonic() < deadline:
        time.sleep(3)
        stack = api("GET", f"/stacks/{stack['Id']}")
    if stack["Status"] == FAILED:
        messages = [d.get("Message") for d in stack.get("DeploymentStatus") or [] if d.get("Message")]
        raise Stop(
            f"Portainer made the stack but could not start it: {messages[-1] if messages else 'no reason given'}\n"
            "Fix the cause, remove the stack in Portainer (keep its volumes), and run this again."
        )
    if stack["Status"] != ACTIVE:
        raise Stop("Still deploying. Check the stack in Portainer.")


def run(argv, api=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("name", help="folder under stacks/")
    parser.add_argument("--dry-run", action="store_true", help="check only, change nothing")
    parser.add_argument("--yes", action="store_true", help="don't ask before creating")
    parser.add_argument(
        "--enable-polling", action="store_true",
        help="also turn polling on when other stacks already use this repo",
    )
    args = parser.parse_args(argv)
    name = args.name

    if not re.fullmatch(r"[a-z0-9][a-z0-9_-]*", name):
        raise Stop("A stack name is lowercase letters, digits, hyphens and underscores.")
    compose = fetch(f"stacks/{name}/docker-compose.yml")
    if compose is None:
        raise Stop(f"stacks/{name}/docker-compose.yml is not on main. Merge it first; if you just did, wait a few minutes.")
    names = needed_variables(compose)

    api = api or make_api(read_token())
    if any(s["Name"] == name for s in api("GET", "/stacks")):
        raise Stop(f"A stack named {name} already exists. This script only creates new ones.")
    environment = find_environment(api)
    source = find_source(api)

    others = source.get("usedBy", 0) if source else 0
    if others and not source.get("interval") and not args.enable_polling:
        raise Stop(
            f"{others} stack(s) already use this repo with polling off. Turning it on would make "
            "them follow main too. Check them in Portainer, then add --enable-polling."
        )

    print(f"Create stack {name} from {REPO} (main, stacks/{name}/docker-compose.yml)")
    print(f"Variables to ask for: {', '.join(names) or 'none'}")
    every = (source or {}).get("interval") or POLL_EVERY
    print(f"Polling: every {every}; other stacks on this repo: {others}")
    if args.dry_run:
        print("Dry run: nothing changed.")
        return

    env = read_values(names)
    if not args.yes:
        if not sys.stdin.isatty():
            raise Stop("Add --yes to create it without a prompt.")
        if input("Create it? [y/N] ").strip().lower() != "y":
            raise Stop("Nothing changed.")
    deploy(api, name, env, source, environment)
    print(f"{name} is running.")


if __name__ == "__main__":
    try:
        run(sys.argv[1:])
    except Stop as problem:
        sys.exit(str(problem))
