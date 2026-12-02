---
name: devbox-deploy
description: Pushes repo changes out to the Devbox and applies them - ./bin/devbox deploy, choosing between start, rebuild and bootstrap for the file you actually changed, ./bin/devbox sync identities for the identity registry, rehearsing the rsync, and verifying with doctor. Use this whenever someone wants to deploy, redeploy, sync or "push to the devbox", has edited the Dockerfile, docker-compose.yml, container/, home/, .env or identities.conf and wants it live, is bumping a pinned tool version, asks whether a redeploy will wipe their keys or projects, or needs to restart, roll back or back up the Devbox.
---

# Devbox deploy

Deploying is two easily-conflated steps: **sync the repo** to the workstation (`devbox deploy`, laptop side), **apply
it** to the running container (`devbox start` and friends, workstation side) - picking the wrong one is
usually why a change seems to do nothing. Syncing the _identity registry_ is a separate, third step
(`devbox sync identities`): it never travels with `devbox deploy`, since `identities.conf` is gitignored,
hand-held state, not repo content. `devbox update` is none of these: it upgrades OMP, Claude Code, Codex and
`moshi-hook` in the running container and applies no repo change.

Full reference: `docs/cli.md` (flags), `docs/operations.md` (restart, backup, troubleshooting).

## The common case

```bash
./bin/devbox deploy <workstation> --start  # rsync, then ./bin/devbox start on the host
```

`devbox deploy` syncs an allowlist, not the tree: only `bin/`, `container/`, `home/`, `host/`, `Dockerfile`,
`docker-compose.yml` and `.env.example` (`.DS_Store` excluded inside them), as `rsync -az --delete
--delete-excluded`. Everything else on the workstation - `docs/`, `.agents/`, `.claude/`, `.idea/`, `Makefile`,
prettier and editor configs, `README.md`, leftovers of earlier deploys - is removed, except the protected host state:
`/.env`, `/data/`, `/docker-compose.override.yml`, `/docker-compose.tailnet.yml`, `/.git/`. A new runtime path has to be added to the `filters`
array in `cli/commands/deploy.sh`. It needs **GNU rsync** on the laptop (`brew install rsync`, Homebrew's bin ahead
of `/usr/bin`): macOS's `/usr/bin/rsync` is openrsync, which silently ignores the protect rules and would delete the
remote `.env`, `data/` and `.git`, so `deploy` refuses it with `... is not GNU rsync`. Host defaults to
`$DEVBOX_HOST` (environment or `.push.env`), remote to `$DEVBOX_REMOTE_PATH` then `~/devbox`. After the sync it runs
`bin/devbox install` there, keeping `devbox` and its bash completion on the workstation's PATH.

`--start` runs remote `start` over `ssh -t` so the live-session prompt reaches a human; an agent has none, so
`start` refuses instead - correct, not an obstacle. Check `./bin/devbox sessions` first; if connected, sync
files, report the pending step and whose session dies, let the user decide. `--force` needs an explicit
go-ahead: it kills shells/panes with no client-side message.

The workstation commands (`start`, `stop`, `rebuild`, `bootstrap`, ...) only run on the workstation, driving the
local Docker daemon, and `deploy`/`sync`/`agent install` only on the laptop. From the laptop that's
`ssh <workstation> 'cd ~/devbox && ./bin/devbox <cmd>'`, or just `deploy --start`.

## Which apply step does the change need

| Changed                                                                           | Apply with                                               | Why                                                                                                                                                                             |
| --------------------------------------------------------------------------------- | -------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `docker-compose.yml`, `.env`                                                      | `start`                                                  | Config hash change recreates                                                                                                                                                    |
| `Dockerfile`, apt list, install block                                             | `start`                                                  | Rebuilds changed layers                                                                                                                                                         |
| A pinned `ARG <TOOL>_VERSION`                                                     | `start`, or `rebuild` for no cache                       | `ARG` invalidates that layer                                                                                                                                                    |
| `container/*`, `home/*`                                                           | `start`                                                  | In build context, recreate                                                                                                                                                      |
| `home/.codex/rules/devbox.rules` (the Codex guardrail)                            | `start` or `bootstrap`                                   | Bootstrap rewrites it on every run (no `sync codex`); on the laptop `./bin/devbox agent install` does                                                                           |
| `container/codex-config.toml` (`/etc/codex/config.toml`: Codex's Devbox sandbox)  | `start`; `rebuild` once for the link                     | Edits are live, since the symlink points into the `:ro` `container/` mount; the `Dockerfile` creates the link, so an image from before it needs one rebuild (`doctor` flags it) |
| `container/devbox-ports` (the project-port mirror and its watcher)                | nothing, or `start`                                      | Live through the `/usr/local/bin` symlink; a running watcher keeps the old code until `devbox-ports stop && devbox-ports watch --detach` in the container, or the next `start`  |
| Re-apply user setup only                                                          | `bootstrap`                                              | No restart, no lost panes                                                                                                                                                       |
| `bin/devbox` (regenerated from `cli/`)                                            | nothing                                                  | Read at invocation, on host                                                                                                                                                     |
| `container/skills.sh`                                                             | `start`, then `./bin/devbox skills`                      | Only run on demand                                                                                                                                                              |
| `home/.omp/agent/config.yml` (the OMP preset)                                     | `./bin/devbox sync omp`                                  | Live files are OMP-owned once seeded; `sync omp` replaces both, laptop and Devbox                                                                                               |
| `home/.claude/settings.json` (the Claude Code preset)                             | `./bin/devbox sync claude`                               | Merged, not copied: other tools write `hooks`/`statusLine` into the live files, which stay; rule lists are replaced whole                                                       |
| `~/.config/devbox/identities.conf`                                                | `./bin/devbox sync identities`                           | Hand-held state, not repo content                                                                                                                                               |
| A new host needing project Docker                                                 | `sudo ./bin/devbox docker setup`                         | Host provisioning, needs sudo                                                                                                                                                   |
| `cli/lib/docker_setup.sh` (firewall, daemon unit, user manager and sshd drop-ins) | `sudo ./bin/devbox docker setup`                         | `doctor` flags a stale ruleset, firewall unit or drop-in, and sshd's effective `DenyUsers`; `docker setup --check` reports every piece, the daemon unit included                |
| `host/devbox-broker`, `cli/lib/broker_setup.sh` (the token broker and its units)  | `sudo ./bin/devbox broker setup`                         | Host install, needs sudo; `doctor` flags an installed script or unit that differs from the checkout                                                                             |
| An identity's App added, or its `host` changed                                    | `sync identities`, then `sudo ./bin/devbox broker setup` | `apps.conf` pins each App id and API URL on the host; setup re-renders it from the registry and asks before writing                                                             |

`docker setup` restarts `dev`'s user manager - and with it the project daemon and every project container - when
the `user@1001` drop-in changed or the running manager predates it. Ubuntu's 5 s stop timeout for `user@`
SIGKILLs a slow container; one without a restart policy stays down until its `docker compose up -d`. The Devbox
itself (host root daemon) is untouched, and re-runs are no-ops once everything is current.

`start` = `docker compose build` then `docker compose up -d` behind a preflight (`BIND_ADDR` non-empty,
`${DEVBOX_DATA_DIR}` present and owned by `HOST_UID:HOST_GID`); missing project Docker socket only warns -
Devbox works without it. `rebuild` = `docker compose build --no-cache && docker compose up -d`.

A recreate kills every live SSH session instantly, no client-side reason - looks like `ssh devbox` closed
itself. `start`/`stop`/`rebuild` count sessions first: connected ones prompt on a terminal, refuse in a
script - `--force` overrides, needing say-so. `./bin/devbox sessions` also shows sshd's recent
`Accepted`/`Disconnected` lines. Only `bootstrap`, `skills`, `hook`, `update` are pane-safe: all `docker compose exec`
into the container. `hook` restarts `moshi-hook` (after `moshi-hook pair`, or crashing) without
costing anyone their session; `hook --update` upgrades it first, for a new release; `update` upgrades OMP, Claude
Code and Codex too (`codex update`), then does the same - in place, no rebuild or recreate, so it never applies a repo
change (`start` does).

`container/` and `home/` are bind-mounted `:ro` _and_ `COPY`d into the image (`COPY container/` / `COPY
home/` in the `Dockerfile`, as fallback): the mount makes new bytes visible immediately; editing also
changes the build context - `start` produces a new image id, compose recreates the container, re-running
entrypoint and bootstrap. That's why `start` answers both; unchanged, it's idempotent: compose reports
`Container devbox Running`, nothing restarts.

One caveat for `home/`: bootstrap rewrites several files unconditionally - `~/.bashrc.d/devbox.sh`,
`~/.bash_profile`, `~/.ssh/config`,
`~/.local/libexec/devbox-agent/{agent-launch,omp-launcher,claude-launcher,codex-launcher,omp,claude,codex,gh,devbox-git-credential,devbox-git-no-ssh,devbox-identities}`,
`~/.config/devbox/git/agent.gitconfig` and one `agent-<slug>.gitconfig` per identity claiming a `dir`
(reinstalled through their read-only directory: bootstrap lifts the mode, re-renders from
`identities.conf`, locks it again) - all generated, not hand-edited, so template edits land next run; so is
`~/.codex/rules/devbox.rules`.
`~/.gitconfig`, `~/.config/devbox/secrets.env`, `~/.config/devbox/identities.conf`, OMP config are
create-if-absent: editing those templates doesn't reach an existing home - delete the file under
`${DEVBOX_DATA_DIR}`, or apply by hand (`identities.conf` specifically: edit it, or
`./bin/devbox sync identities` from the laptop). Git identity re-applies via `git config --global` regardless.

## What a redeploy cannot destroy

This matters: "will I lose my keys / repos / gh login" is a flat no, by construction:

- `.env` is gitignored **and** protected from the sync, so host-local config survives every deploy; so do
  `docker-compose.override.yml`, `docker-compose.tailnet.yml` (`docker setup`'s hosts entries for
  `DEVBOX_TAILNET_ALLOW`), `data/` and `.git/` on the workstation.
- `${DEVBOX_DATA_DIR}` is a host bind mount, not the image: `~/.ssh/id_*.pub`,
  `~/.ssh/signing_*.pub` (public keys only - Devbox holds no private key), sshd host key under
  `~/.ssh/host/`, `~/.config/gh`, `~/.config/devbox/identities.conf`, `~/.config/devbox/secrets.env`,
  `~/.config/devbox/git/agent*.gitconfig`,
  `~/.local/libexec/devbox-agent` (`agent-launch`, all three launchers plus their `claude`/`omp`/`codex` symlinks, `gh`
  shim, credential helper, fence), the Claude Code, OMP and Codex installs in `~/.local/bin` with the Claude login
  in `~/.claude` and the Codex login in `~/.codex`, `~/.gitconfig`, every project checkout, project daemon's images,
  build cache, named volumes under
  `~/.local/share/docker` - all persist across `start`, `rebuild`, image changes.
- `--delete`/`--delete-excluded` apply to the workstation's checkout only; they _will_ remove anything there outside
  the allowlist and hand-added files inside a synced directory - the remote is a runtime mirror, deliberately.

What does **not** survive a recreate: anything in the container's writable layer, e.g.
`npm install -g <pkg>` or `nvm install <version>`, landing in `/opt`. Pin those in `Dockerfile`.

## Rehearse when unsure

```bash
rsync -azni --delete --delete-excluded \
  --filter 'P /.env' --filter 'P /data/' --filter 'P /docker-compose.override.yml' \
  --filter 'P /docker-compose.tailnet.yml' --filter 'P /.git/' \
  --exclude .DS_Store --include '/bin/***' --include '/container/***' --include '/home/***' \
  --include /Dockerfile --include /docker-compose.yml --include /.env.example --exclude '*' \
  ./ <workstation>:devbox/
```

`-n` is the dry run, `-i` itemizes changes. Without `-i` a dry run prints almost nothing - reads as "no
changes" when it's not.

## Verify after every deploy

```bash
ssh <workstation> 'cd ~/devbox && ./bin/devbox doctor'
```

`doctor` runs all checks, reports each, exits non-zero on any failure: compose present, `BIND_ADDR` equal
to `tailscale ip -4`, port listening on `BIND_ADDR`, **nothing** on `0.0.0.0`, container `healthy`, PID 1
as `dev`, eighteen toolchain probes (Codex's included), real exit codes, the agent git override intact (`claude`,
`omp` and `codex` each
resolving through a symlink to their launcher, not a file an update replaced), Codex's rules file matching the repo's
(else run `bootstrap`) and `/etc/codex/config.toml` present (else `rebuild`), `moshi-hook` running (unpaired warns,
stopped fails - `./bin/devbox hook` restarts it), project Docker daemon reachable and rootless, the `devbox-ports`
watcher running (warns otherwise: `devbox-ports watch --detach` in the container), `host.docker.internal`
resolving to publish address, `devbox-docker-firewall` active with the ruleset and unit this checkout writes, the
daemon's user manager reading root-owned `/etc/devbox-docker` (drop-in current, manager started after it), and the
host's sshd effectively denying `dev` (each stale after a deploy that changed it, until
`sudo ./bin/devbox docker setup`), and Tailscale 1.98 or later, read from the running tailscaled
(`tailscale version --daemon`, falling back to the CLI's; older tailscaled relays LocalAPI `dial` to the
host's own services - upgrade Tailscale and restart tailscaled).

If `doctor` reports `BIND_ADDR is X but Tailscale reports Y`, the node's address changed:
`./bin/devbox env && ./bin/devbox start`.

For a failed start, `./bin/devbox logs` (100 lines, `--follow`/`-f` follows) shows the entrypoint's output:
host-key generation, `authorized_keys` assembly, bootstrap, then `Server listening on 0.0.0.0 port 2222`.

## Rolling back and backing up

A rollback is just deploying an earlier commit - the image builds from the repo, no separate artifact to
revert. `devbox deploy` syncs the working tree of its runtime paths; commit or stash first, or in-flight edits ship instead:

```bash
git stash                                                      # or commit
git switch --detach <good-commit> && ./bin/devbox deploy <workstation> --start
git switch - && git stash pop                                  # back to where you were
```

State lives outside the repo, in a tree owned by dedicated `dev`, so backup needs `sudo` on the
host:

```bash
ssh -t <workstation> 'sudo tar -C /home --exclude=dev/.local/share/docker -czf /tmp/devbox-home.tar.gz dev'
scp <workstation>:/tmp/devbox-home.tar.gz "devbox-home-$(date +%F).tar.gz"
ssh -t <workstation> 'sudo rm -f /tmp/devbox-home.tar.gz'
```

The exclusion drops the project daemon's images, cache, named volumes; dump a database you care about,
don't tar its volume. Restore: extract into place, preserve `HOST_UID:HOST_GID` ownership, then
`./bin/devbox start`. Copy the host's `.env` separately - in neither repo nor data dir. The sshd host
key _is_ in the archive, so restore keeps the laptop's `known_hosts` valid.

## Repo conventions when the change is yours

`AGENTS.md` is authoritative. Parts biting most often: `apt-get` only, never `apt`; every external binary
comes from an explicit `ARG <TOOL>_VERSION` and is verified - upstream's checksum file, else GitHub's recorded
asset digest, else a signed repository with its key fingerprint pinned (never invent a hash), each pin under the
`# renovate:` comment `renovate.json` bumps it through (weekly PRs; merging one still needs a deploy and `start`).
The one exception is nvm's installer, pinned by tag over TLS only (upstream publishes no checksum file or asset
digest for it); nvm then checks Node against nodejs.org's `SHASUMS256.txt`. No root, no `cap_add`, no Docker
socket; `BIND_ADDR` on every published port;
bootstrap steps stay individually guarded, so re-runs are no-ops; commits are lowercase Conventional
Commits, no final punctuation, 100 characters max.
