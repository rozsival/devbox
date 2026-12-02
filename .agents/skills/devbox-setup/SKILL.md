---
name: devbox-setup
description: Sets up the Devbox end to end - the dedicated laptop SSH key, the two ~/.ssh/config host blocks, the first deploy and .env on the workstation, connecting Moshi, and the in-container manual steps (filling ~/.config/devbox/identities.conf, one GH_TOKEN_<SLUG> per identity in secrets.env, each GitHub App's app-id, and its private key imported into the workstation's token broker with sudo ./bin/devbox broker setup and broker key). Use this whenever someone is installing or re-installing the Devbox, onboarding a new laptop, says they cannot connect, gets "Too many authentication failures", "Permission denied (publickey)", or an empty BIND_ADDR preflight failure, or asks which manual steps are still outstanding.
---

# Devbox setup

Five phases, strict order: laptop key → `~/.ssh/config` → deploy/`.env` on the workstation → project
Docker → in-container identity steps. Each ends with a check that must pass before moving on - a failure two
phases later is almost always an earlier phase left unverified.

Command/config blocks live in `docs/installation.md` - read the section pointed to, not from memory, so a changed
default gets picked up. Phases 1-2 are the laptop's share of a larger layout (GitHub keys, gitconfigs, the
agent git override, tokens) owned by `devbox-laptop`; `./bin/devbox doctor laptop` checks it. A laptop set up
with Dotfiles (rozsival/dotfiles) has phases 1-2 done by its `workstation-setup` skill: verify with the phase checks; its
`~/.ssh/config` is a symlink into the dotfiles repo (`home/.ssh/config`), so a change there is a commit there.

## Phase 1 - the laptop key (on the laptop)

Laptop prerequisite: bash >= 4.2 (`brew install bash`) - `bin/devbox` is bashly-generated and refuses to
start under macOS's /bin/bash 3.2, so `/usr/bin/env bash` must find the Homebrew one first on the PATH.
The workstation's Ubuntu bash is fine. Workstation prerequisite: Tailscale >= 1.98 - older tailscaled relays
its LocalAPI `dial` to any address as root (host sshd and loopback included) for anything reaching
`/run/tailscale/tailscaled.sock`, which a project container can bind-mount; `doctor` fails on an older one,
reading the running tailscaled's version (`tailscale version --daemon`), falling back to the CLI's.

Two 1Password SSH items served by its agent: the Devbox key, whose public half lands in `~/.ssh/devbox.pub`,
and the default identity's key, `~/.ssh/id_<slug>.pub` - only the public halves on disk, which `IdentityFile`
selects. `devbox.pub` opens the Devbox and nothing else (never registered on GitHub) - the workstation's sshd
takes the default identity's `id_<slug>.pub`, because every `ssh -A devbox` leaves `devbox.pub` approved in
1Password for anything in the Devbox to sign with. Not only that key: an approval covers the whole terminal
app until 1Password locks, so any key that app has used since then (`id_<slug>.pub` after a `devbox deploy` or
`ssh <workstation>` included) can sign from the Devbox while an `ssh -A devbox` from it is open -
`devbox-docker-firewall` is what keeps the Devbox off the workstation's sshd. Steps:
`docs/installation.md#1-create-the-laptop-key`:

```bash
ssh-copy-id -f -i ~/.ssh/id_<slug>.pub -p 2222 <user>@<workstation>  # host sshd, needed by deploy - never devbox.pub
cat ~/.ssh/devbox.pub                                           # goes into .env in phase 3
```

## Phase 2 - `~/.ssh/config` (on the laptop)

Two `Host` entries, same machine, different ports: `2222` the workstation's sshd (needed by
`devbox deploy`), `2223` the container's. Copy both blocks verbatim from
`docs/installation.md#2-add-the-sshconfig-blocks` (the workstation block names the default identity's
`id_<slug>.pub`, never `devbox.pub`); the field people drop and debug for an hour is
`IdentitiesOnly yes` - without it the agent offers every key it holds and the server rejects with
`Too many authentication failures` before the right one.

Check: `ssh -G devbox | grep -E '^(hostname|port|user|identityfile|identitiesonly) '` then
`ssh <workstation> true`.

## Phase 3 - deploy and configure (from the laptop)

```bash
./bin/devbox deploy <workstation>
ssh <workstation> 'cd ~/devbox && ./bin/devbox env'
```

`env` creates `.env` from `.env.example` (never clobbers an existing), filling `BIND_ADDR` from
`tailscale ip -4` plus `HOST_UID`/`HOST_GID` - the dedicated `dev` host user if it exists, else the invoking
user. Tailscale must be up first: down means no address to write, and every command that loads the compose
project (`start`, `stop`, `logs`, `ps`) refuses the empty value - exec-based ones (`shell`, `bootstrap`,
`hook`) still work, so the recovery shell stays available. Then edit `~/devbox/.env` on the workstation -
at minimum, `devbox.pub`
in `DEVBOX_EXTRA_AUTHORIZED_KEYS` (newline-separated).

`.env` is gitignored **and** protected from `devbox deploy`, so later deploys never touch it. `deploy` ships only the
runtime files and needs GNU rsync on the laptop (`brew install rsync`, ahead of macOS's openrsync on the `PATH`).

Next is phase 4, not `start`: project Docker moves the data directory and refuses while the container runs.

## Phase 4 - project Docker (on the workstation, once)

In an interactive shell on the workstation (`ssh <workstation>`; handed to `ssh` as a command, it fails even with
`-t`):

```bash
cd ~/devbox && sudo ./bin/devbox docker setup
```

Needs `sudo`, idempotent; `--check` reports state, no changes made. Installs `uidmap`, `slirp4netns`;
creates unprivileged host user `dev:devbox`, daemon owner, and denies it in the host's sshd (its `~/.ssh` is
the bind mount); moves `DEVBOX_DATA_DIR` to `/home/dev`, chowns
the tree; installs the nftables table and `devbox-docker-firewall.service`, keeping project ports off the
Tailnet and LAN, the host's own services (its sshd, anything on loopback) out of reach of the Devbox, its
project containers (a `--network host` one shares the host's network namespace, and the rules match dev's
uid plus every subordinate uid in its `/etc/subuid` ranges, so it is covered too) and anything else running
as those uids, and the Tailnet overlay (`tailscale0`, Tailscale's address ranges) closed to them, bar the
`<peer>:<port>` services `.env`'s `DEVBOX_TAILNET_ALLOW` opens to the Devbox container - peers' LAN
and public addresses stay
reachable like the rest of the network, and tailscaled's world-accessible LocalAPI socket can still relay to
peers for a project container that bind-mounts it (accepted limits, `docs/security.md`); enables a lingering
rootless `dockerd` on `/run/devbox/docker.sock`, whose user manager reads its units and environment from
root-owned `/etc/devbox-docker` rather than the bind mount. That closes the files the Devbox writes, not the
manager itself: a project container that bind-mounts `/run/user/1001` can still drive it, bounded by the
firewall rules on dev's uid and its subordinate uids (resolver stub only on the host, no Tailnet). A re-run
restarts that manager - the
project daemon and every project container with it - only when its drop-in changed or the running manager
predates it.

Two caveats (`docs/docker.md`):

- **Run it before the first `start`, or after `./bin/devbox stop`.** It refuses while the container runs - it
  moves the bind mount out from under it. Nothing's destroyed - just `mv` plus `chown`; keys, repos, `gh`
  login survive.
- **`DEVBOX_DATA_DIR` must end up as `/home/dev`.** The daemon resolves a project's bind mounts as host
  paths - both sides must agree, or every relative mount silently resolves to an empty directory.

Then install the GitHub App token broker, in the same interactive shell:

```bash
cd ~/devbox && sudo ./bin/devbox broker setup
```

It keeps the App private keys on the workstation - encrypted with `systemd-creds` under `/etc/devbox-broker`, never on
the bind mount - and mints the per-repository tokens the Devbox's credential helper asks for over
`/run/devbox-broker/broker.sock`, mounted read-only into the container. Installs `libtss2-rc0t64` and `socat`,
creates the `systemd-creds` host key, renders `apps.conf` (`<slug> <app-id> <api-url>`) from the registry - read as
`dev` - and asks before writing it, installs `host/devbox-broker` and its two units, then asks the socket for its
status as `dev`. On a first install the registry is still empty, so it starts with no Apps: re-run it after phase 5's
step 4. It moves custody, not authority - anything running as uid 1001 can still ask for a token for any repository an
App is installed on (`docs/secrets.md#-github-app-token-broker`).

Then start the container:

```bash
ssh <workstation> 'cd ~/devbox && ./bin/devbox start && ./bin/devbox doctor'
```

`doctor` is the acceptance test for phases 3 and 4: compose; `BIND_ADDR` vs Tailscale; running tailscaled at
1.98 or later; something on `BIND_ADDR:${DEVBOX_SSH_PORT}` and **nothing** on `0.0.0.0`; container health; PID 1
`dev`; project Docker daemon answering, rootless; `host.docker.internal` resolving; project-port boundary service
active and current; toolchain probes - exits non-zero on any failure. Then `ssh devbox 'docker run --rm hello-world'`.

If the node's Tailscale address changes later, `doctor` reports `BIND_ADDR is X but Tailscale reports Y`;
re-run `./bin/devbox env && ./bin/devbox start`.

## Phase 5 - connect Moshi and finish the identity steps

```bash
ssh devbox true                                # accept the container host key once
```

Then Moshi: host `<workstation>`, port `2223`, user `dev`, each device's key in `DEVBOX_EXTRA_AUTHORIZED_KEYS`
(`docs/connecting.md#-moshi`). Never register the Devbox as a saved machine in the laptop's herdr - Moshi is the
one client, a second one only duplicates the same panes.

Bootstrap runs every container start, fully idempotent, printing outstanding steps at the end - so
`./bin/devbox bootstrap` answers "what's left" authoritatively, never a guess:

```bash
ssh <workstation> 'cd ~/devbox && ./bin/devbox keys'       # installed public keys + host-key fingerprint
```

The Devbox generates no keys - it installs only the laptop's public keys from
`~/.config/devbox/identities.conf` (`pubkey` for authentication, `signing_pubkey` for signing). Nothing to
register on GitHub - already your normal, registered laptop keys.

1. Create `~/.config/devbox/identities.conf` - `cp /opt/devbox/home/.config/devbox/identities.conf.example
~/.config/devbox/identities.conf` (bootstrap never writes it for you: the example validates, so seeding
   it would give agent commits the placeholder author) - then fill it in: one `[slug]` block per account, `pubkey`/
   `signing_pubkey` set to
   the public keys `git config user.signingkey` prints for that account on the laptop, then
   `./bin/devbox start` - until then, manual git over a forwarded agent (`ssh -A devbox`) can't pick a key,
   commits sign with nothing. A prior bootstrap's private key is deleted this run, fingerprint printed to
   revoke.
2. Put one fine-grained, **read-only** GitHub token per identity in `~/.config/devbox/secrets.env`:
   `GH_TOKEN_<SLUG>` (e.g. `GH_TOKEN_PERSONAL`, `GH_TOKEN_WORK`) - `metadata` and `contents` read, plus
   `issues`/`pull-requests` read if agents search; never write, since any agent can read the file and would
   then write as you (`docs/secrets.md#permissions-per-token`). Agents write only through the App (step 4).
   Working directory picks which (the `dir` prefixes in `identities.conf`, same rule as git identities);
   `devbox-gh-token --account` reports it. Skip `gh auth login`: its web flow can't scope below `repo` +
   `read:org` + `gist` - non-expiring, account-wide, plaintext (no keyring here). A box-wide `GH_TOKEN`
   works but overrides every identity's own, killing the per-directory choice. Add an `MCP_TOKEN_<NAME>` per MCP
   server that takes a static bearer token (`docs/secrets.md#-mcp-server-tokens`) and check each with
   `mcp-token --check <name>`, never the plain form, which prints the token; the server entries themselves go in
   each agent's user config on each machine (`docs/toolchain.md#-mcp-server-tokens`).
3. Log the agents in once from a pane: `/login` in `omp` and in `claude`, `codex login --device-auth` for Codex
   (step 6) - subscriptions, no API key needed. Anything else in `~/.config/devbox/secrets.env` (mode 600) is optional,
   project-shared `KEY=value` pairs - a model API key only for a provider used by key. Every shell sources it,
   interactive or not. Never put one project's secrets here; those go in that project's `.env`. `claude-launcher`
   unsets `ANTHROPIC_API_KEY` so Claude Code stays on its `/login` subscription; `codex-launcher` likewise unsets
   `OPENAI_API_KEY` and `CODEX_API_KEY` so Codex stays on its ChatGPT sign-in.
4. Set up each identity's GitHub App - every identity has one, the personal account included. In the Devbox,
   write the App's id to _that identity's own_ `app` directory from `identities.conf`: `printf '%s' '<app-id>' >
<app>/app-id`. The private key never goes into the container: on the workstation, re-run
   `sudo ./bin/devbox broker setup` (it reads each `app-id` and asks you to confirm `apps.conf`), then per identity
   `ssh -t <workstation> 'cd ~/devbox && sudo ./bin/devbox broker key <slug>'` and paste the PEM (input hidden,
   ends at the `-----END` line; piping it in cannot work, `sudo` needs the terminal). From then on the credential
   helper gets a repo-scoped installation token from the broker for that identity's agent git, and agent `gh` on
   that repo (PRs, issues) uses it too. Without it, or on a repo the App is not installed on, agents can only read.
   An `app.pem` from before the broker is a key every agent could read: rotate it (a new key on GitHub, `broker key`, verify,
   then delete the old key on GitHub and the file; `docs/secrets.md#rotating-an-app-key`).
5. Log Claude Code in once (bootstrap installed it): `ssh -t devbox claude`, then `/login`, open the URL on
   the laptop, paste the code back. Lands in `~/.claude/.credentials.json`; survives rebuilds.
6. Log Codex in once (bootstrap installed it, and lists this step while `~/.codex/auth.json` is missing): allow device
   code sign-in in ChatGPT's security settings, then `ssh -t devbox codex login --device-auth` and enter the code in a
   browser - the usual browser callback to localhost cannot reach the container. Lands in `~/.codex/auth.json` on the
   bind mount; survives rebuilds. Codex runs on the ChatGPT subscription.

No `op` step: the container holds no 1Password account or `op` binary. Project secrets render on the
laptop (`op inject -i .env.tpl -o .env`), copy in; Google APIs need a per-project service-account key, never
`gcloud auth application-default login`. Reasoning, commands: `docs/secrets.md`.

Manual git and signing need the agent forwarded (`ssh -A devbox`, not plain `ssh devbox`, Moshi, or
`./bin/devbox shell`): `ssh -T git@github.com` → `Hi <your-github-username>!`, `ssh -P work -T git@github.com`
→ `Hi <your-work-username>!` for any identity with its own key (`devbox-identities get work tag`). Agent
sessions (`claude`/`omp`/`codex` launchers) skip this, pushing HTTPS with a token minted per operation. Full mechanism:
`docs/git.md`.

## Optional but recommended, after the phases pass

```bash
ssh <workstation> 'cd ~/devbox && ./bin/devbox skills'   # agent skills + agent-browser CLI + Chrome
./bin/devbox sync omp                                    # repo OMP preset → laptop and devbox
./bin/devbox sync claude                                 # repo Claude Code preset → laptop and devbox
```

`skills` installs `skill-creator` and `find-skills` into `~/.agents/skills` (OMP's skills dir) and symlinks each into
`~/.claude/skills` (Claude Code's), plus the `agent-browser` CLI and Chrome build. Separate from bootstrap
since the first run downloads ~180 MB, needs
Chrome shared libraries the `Dockerfile` provides - run after a `start` on the current image, not stale. Both
idempotent; details: `docs/toolchain.md#-agent-skills-and-browser-automation`.

## When setup does not work

| Symptom                                  | Cause and fix                                                                                                     |
| ---------------------------------------- | ----------------------------------------------------------------------------------------------------------------- |
| `start` aborts on empty `BIND_ADDR`      | Preflight by design - Tailscale up, then `env`                                                                    |
| `Too many authentication failures`       | `IdentitiesOnly yes` missing from that `Host` block (which names exactly one key: `devbox.pub` / `id_<slug>.pub`) |
| `Permission denied (publickey)`          | Key not in `DEVBOX_EXTRA_AUTHORIZED_KEYS`; restart (never register `devbox.pub` on GitHub)                        |
| `Host key verification failed`           | Data dir was wiped; `ssh-keygen -R '[<workstation>]:2223'`                                                        |
| `Permission denied` writing `/home/dev`  | `${DEVBOX_DATA_DIR}` not owned by `HOST_UID:HOST_GID`                                                             |
| SSH itself is the broken thing           | `./bin/devbox shell` on host bypasses container's sshd                                                            |
| `git push` hangs on a host-key prompt    | Key seeding failed; `ssh-keyscan github.com >> ~/.ssh/known_hosts`                                                |
| `the token broker's socket … is missing` | Broker not installed or container predates the mount: `sudo ./bin/devbox broker setup`, then `./bin/devbox start` |

`authorized_keys` is rebuilt on every container start from `https://github.com/<DEVBOX_GITHUB_USER>.keys` plus
`DEVBOX_EXTRA_AUTHORIZED_KEYS`, so key changes take a restart, not a manual edit.
