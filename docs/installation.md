# 🛠️ Installation

> First deploy, per-host config, laptop SSH wiring and the laptop's agent git setup, in order — each step verifiable
> alone.

**Related:** [Connecting](connecting.md) · [Git Identities](git.md) · [Secrets](secrets.md) ·
[Toolchain](toolchain.md) · [Docker](docker.md) · [Operations](operations.md) · [CLI Reference](cli.md)

---

## 🧰 Prerequisites

| Where       | Requirement                                                                                 |
| ----------- | ------------------------------------------------------------------------------------------- |
| Workstation | Ubuntu 26.04, Docker with compose v2, Tailscale ≥ 1.98 up, `rsync`, a known UID/GID         |
| Laptop      | GNU `rsync` (`brew install rsync`), `jq`, an SSH client; Moshi on the devices you work from |
|             | bash ≥ 4.2 (`brew install bash`) — macOS's 3.2 can't run `./bin/devbox`                     |

> [!TIP]
> [Pantheon](https://github.com/rozsival/pantheon) prepares such a workstation from a fresh Ubuntu Server: Docker with
> Compose, Tailscale (then `sudo tailscale up`), key-only SSH and a firewall that Devbox's `docker setup` adds its one
> rule to.

`./bin/devbox` is bashly-generated and refuses older bash; Homebrew's bash, first on the `PATH`, is the one
`#!/usr/bin/env bash` finds. The workstation's Ubuntu bash is new enough. The same goes for `rsync`: macOS's
`/usr/bin/rsync` is openrsync, which `devbox deploy` refuses (it ignores the rules that protect the workstation's
`.env`, `data/` and `.git`), so Homebrew's GNU rsync must come first on the `PATH` too.

Tailscale before 1.98 relays its LocalAPI `dial` to any address as root, the host's sshd and loopback services
included, for anything that can reach `/run/tailscale/tailscaled.sock` — a project container can bind-mount it. 1.98
and later relay only Tailnet routes ([Security](security.md)); `./bin/devbox doctor` fails on an older version, reading
the running tailscaled's (`tailscale version --daemon`) and falling back to the CLI's when the daemon doesn't answer.

> [!IMPORTANT]
> Not optional: two **1Password SSH keys** — the Devbox Laptop key and your default identity's key — with only
> `~/.ssh/devbox.pub` and `~/.ssh/id_<slug>.pub` on disk, the two **`~/.ssh/config` blocks** and a non-empty
> **`BIND_ADDR`**.

Check the workstation in one call:

```bash
ssh <workstation> 'docker --version && docker compose version && tailscale version && tailscale ip -4 && id -u && command -v rsync'
```

Different host UID is fine: `./bin/devbox env` derives `HOST_UID`/`HOST_GID` from the current user, owning the
bind-mounted home.

## 🚀 Install

### 1. Create the laptop key

No private key sits on the laptop's disk — a 1Password SSH item served by the agent. The public half sits in `~/.ssh/`;
`IdentityFile` in `~/.ssh/config` picks it there.

1. 1Password → new SSH Key item (ed25519), e.g. _Devbox Laptop_; enable the SSH agent.
2. Save its public key as `~/.ssh/devbox.pub` (the item's _public key_ field, or via `ssh-add -l`/
   `ssh-add -L | grep <fingerprint>`).

It opens the Devbox and nothing else. The workstation's own sshd takes a different key — your default identity's
`id_<slug>.pub`, the GitHub key saved the same way ([Git Identities](git.md#-laptop-install)) — because 1Password
approves a key per application, not per use: while an `ssh -A devbox` connection lasts, anything in the Devbox can sign
with the key that connection authenticated with. Nor is that the only key: an approval covers the whole terminal app
until 1Password locks, so any key that app has used since then — `id_<slug>.pub` after a `devbox deploy` or an
`ssh <workstation>` included — can sign from the Devbox while an `ssh -A devbox` from it is open. What keeps the Devbox
off the workstation's sshd is `devbox-docker-firewall` ([Docker](docker.md)); `devbox.pub` is never registered on
GitHub.

```bash
# workstation host (needed by ./bin/devbox deploy): never devbox.pub
ssh-copy-id -f -i ~/.ssh/id_<slug>.pub -p 2222 <user>@<workstation>

# devbox container: paste devbox.pub into DEVBOX_EXTRA_AUTHORIZED_KEYS in .env (step 3)
cat ~/.ssh/devbox.pub
```

### 2. Add the `~/.ssh/config` blocks

Two hosts, one machine, different ports: `2222` workstation sshd, `2223` container's.

```
Host *
  IdentityAgent "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"

Host <workstation>
  HostName <workstation>
  Port 2222
  User <user>
  IdentitiesOnly yes
  IdentityFile ~/.ssh/id_<slug>.pub
  ServerAliveInterval 30

Host devbox
  HostName <workstation>
  Port 2223
  User dev
  IdentitiesOnly yes
  IdentityFile ~/.ssh/devbox.pub
  ForwardAgent no
  ServerAliveInterval 30
```

`ForwardAgent no` states the default: manual git needs explicit `ssh -A devbox` ([Git Identities](git.md)). GitHub
`Host`/`Match` blocks come from `~/.config/devbox/identities.conf`: one plain
`Host github.com` block naming the key most identities on it share, plus a `Match host github.com tagged <slug>` block
per identity whose key differs — see [Git Identities](git.md#-laptop-install).

`Host <workstation>` names the default identity's `id_<slug>.pub`, never `devbox.pub`; `Host devbox` names `devbox.pub`
and nothing else. `devbox doctor laptop` checks both, and asks the workstation — without signing anything, so without a
1Password prompt — whether it would accept `devbox.pub`.

> [!NOTE]
> On a laptop set up with [Dotfiles](https://github.com/rozsival/dotfiles), none of this is written by hand:
> `~/.ssh/config` is a tracked file symlinked from that repo (`Host *`, the workstation, `devbox`), and `dot identities`
> renders the GitHub blocks into `~/.ssh/config.d/identities`, together with `~/.gitconfig`, `allowed_signers` and the
> `id_*`/`signing_*.pub` files. Change them there — the registry plus `dot identities`, or the Dotfiles repo — never
> in place.

> [!IMPORTANT]
> `IdentitiesOnly yes` is load-bearing: without it the agent offers every key, and the server rejects with
> `Too many authentication failures` first.

Verify resolved parameters, then the connection:

```bash
ssh -G devbox | grep -E '^(hostname|port|user|identityfile|identitiesonly) '
ssh <workstation> true
```

### 3. Deploy and configure

```bash
./bin/devbox install                                # `devbox` on this laptop's PATH, with bash completion
./bin/devbox deploy <workstation>                   # or: echo 'DEVBOX_HOST=<workstation>' >.push.env && ./bin/devbox deploy
ssh <workstation> 'cd ~/devbox && ./bin/devbox env'
```

`install` symlinks `~/.local/bin/devbox` onto this checkout and installs its bash completion; every `deploy` does the
same on the workstation, so from then on `devbox <TAB>` works in any new shell on either machine. See
[`devbox install`](cli.md#-devbox-install). `deploy` ships only the runtime files (`bin/`, `container/`, `home/`, `host/`,
`Dockerfile`, `docker-compose.yml`, `.env.example`), not `docs/` or the agent skills.

`.push.env` (gitignored) holds `DEVBOX_HOST`, the default for `deploy`'s `<workstation>` argument, and optionally
`DEVBOX_SSH_HOST`, the `~/.ssh/config` host every `sync` (`omp`, `claude`, `identities`) uses for the container
(default `devbox`).

`env` creates `.env` from `.env.example`: `BIND_ADDR` from `tailscale ip -4`, `HOST_UID`/`HOST_GID` from `dev` (else
current user). Edit `~/devbox/.env`, at minimum `DEVBOX_EXTRA_AUTHORIZED_KEYS` with `devbox.pub`.

Provision the project Docker daemon once: needs `.env` present, moves `DEVBOX_DATA_DIR` to `/home/dev` under `dev`,
refusing while the container runs (before the first `start`). Run it in an interactive shell on the workstation
(`ssh <workstation>`): handed to `ssh` as a command, even with `-t`, it fails:

```bash
cd ~/devbox && sudo ./bin/devbox docker setup
```

`--check` reports what's missing, unchanged otherwise; see [Docker](docker.md). Then install the GitHub App token
broker, which keeps the App private keys on the workstation, outside the container
([Secrets](secrets.md#-github-app-token-broker)):

```bash
cd ~/devbox && sudo ./bin/devbox broker setup
```

On a first install the registry below does not exist yet, so it starts with no Apps; re-run it once `identities.conf`
and each App's `app-id` are in place, then import each App's key with `sudo ./bin/devbox broker key <slug>`. Then start
the container:

```bash
ssh <workstation> 'cd ~/devbox && ./bin/devbox start && ./bin/devbox doctor'
```

First boot leaves `~/.config/devbox/identities.conf` absent and prints the command that creates it:
`cp /opt/devbox/home/.config/devbox/identities.conf.example ~/.config/devbox/identities.conf`. Nothing seeds it for you,
because the example is a _valid_ file and bootstrap would otherwise configure git as `Your Name <you@example.com>`.

Fill it in from a shell in the container (`ssh <workstation> 'cd ~/devbox && ./bin/devbox shell'`, or any login shell
there): one `[slug]` block per account — name, email, the laptop's public keys — with exactly one block omitting `dir`
to become the default identity. Then re-run `./bin/devbox bootstrap` to derive `~/.ssh/config`, `~/.gitconfig`, the
agent gitconfigs and `allowed_signers` from it. For every identity with an `app` directory, write the App's id to
`<app>/app-id` there — its private key goes to the workstation's broker instead, never into the container. It lives on the bind mount, so it survives every rebuild;
`./bin/devbox sync identities` copies the laptop's own copy over instead of retyping it. See
[Git Identities](git.md).

> [!NOTE]
> `.env` is gitignored **and** protected from `devbox deploy` — deploys leave it untouched.

### 4. Connect

```bash
ssh devbox true                          # accept the host key once
```

Then point Moshi at the Devbox — host `<workstation>`, port `2223`, user `dev` — with each device's key in
`DEVBOX_EXTRA_AUTHORIZED_KEYS` ([Connecting](connecting.md#-moshi)). Don't add the Devbox to the laptop's herdr as a
saved machine: Moshi already reaches the same panes.

## 🧩 Recommended extras

### 5. Optional but recommended

Extras outside `bootstrap`, keeping first starts fast, offline-safe:

```bash
ssh <workstation> 'cd ~/devbox && ./bin/devbox skills'   # 2 global agent skills + agent-browser CLI + Chrome
./bin/devbox sync claude                                 # repo Claude Code preset → laptop and devbox
./bin/devbox sync omp                                    # repo OMP preset → laptop and devbox
ssh -t devbox claude                                     # once: /login for Claude Code on the devbox
ssh -t devbox codex login --device-auth                  # once: ChatGPT sign-in for Codex on the devbox
```

All idempotent, rerunnable anytime. Details: [Toolchain](toolchain.md#-agent-skills-and-browser-automation),
[Claude Code](toolchain.md#-claude-code), [Codex](toolchain.md#-codex).

Codex's sign-in is the one manual step `bootstrap` registers for it while `~/.codex/auth.json` is missing: allow device
code sign-in in ChatGPT's security settings first, then run `codex login --device-auth` in a pane (a browser callback to
`localhost` cannot reach the container). The credentials live in `~/.codex` on the bind mount and survive rebuilds.
There is no `sync` for Codex: its guardrail is a rules file `bootstrap` and `agent install` rewrite on every run.

### 6. Agent git on the laptop (optional but recommended)

The laptop is the only place a private key or a 1Password session ever lives; the Devbox borrows them per connection.
Agents run on the laptop too — Claude Code, OMP and Codex, same launchers, same mechanism. Two commands make the laptop
match:

```bash
./bin/devbox agent install   # claude + omp + codex launchers, gh shim, credential helper, fence, agent gitconfigs
./bin/devbox doctor laptop   # acceptance test: keys, ~/.ssh/config, signing, the override, tokens, connections
```

| Part       | What the laptop gets                                                                                                                                                                                                                                                                                               |
| ---------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Keys**   | One `id_<slug>.pub`/`signing_<slug>.pub` pair per identity in `~/.config/devbox/identities.conf`, plus `devbox`: 1Password SSH items, public halves only in `~/.ssh`, selected per `Host` by `IdentityFile <name>.pub` + `IdentitiesOnly`.                                                                         |
| **Git**    | Your own commits sign through `op-ssh-sign`; agents run through the `claude`/`omp`/`codex` launchers and get HTTPS remotes, per-operation tokens, a bot author and no signing, on the same clones. On the laptop the launchers need one `PATH` line, which `devbox agent install` prints.                          |
| **Tokens** | One `GH_TOKEN_<SLUG>` per identity in `~/.config/devbox/secrets.env` (mode 600) and each identity's GitHub App credentials in its own `app` directory, read only by agent sessions; in the same file, one `MCP_TOKEN_<NAME>` per MCP server that takes a bearer token, read by `mcp-token` when an agent connects. |

`devbox agent install` installs:

- `agent-launch`, `claude-launcher`, `omp-launcher`, `codex-launcher`, `claude-session-env`, `gh` shim, `fenced/git`
  shim, credential helper, fence in `~/.local/libexec/devbox-agent`
- `claude`, `omp` and `codex` symlinks to their launchers in `~/.local/libexec/devbox-agent/launchers`
- `devbox-gh-token`, `mcp-token` (MCP server headers, [Toolchain](toolchain.md#-mcp-server-tokens)) and `wt-herdr`
  (`wt herdr <branch>`) in `~/.local/bin`
- the `devbox.worktrunk` herdr plugin in `~/.local/libexec/herdr-worktrunk`, linked into herdr (its keybindings are
  yours to add, [Toolchain](toolchain.md#keybindings-the-herdr-plugin))
- `~/.config/devbox/git/agent*.gitconfig` (directory left read-only)
- the identity registry reader (`devbox-identities`)
- `~/.config/devbox/secrets.env` from template if missing
- the agent presets: `~/.omp/agent/config.yml` from template if missing, and the Claude Code preset merged into
  `~/.claude/settings.json` when that has no `permissions.deny` (needs `jq`; see [Toolchain](toolchain.md#-claude-code))
- a `SessionStart` hook in `~/.claude/settings.json` that fences Claude desktop app sessions the way the launcher fences
  terminal ones ([Git Identities](git.md#claude-desktop-app))
- the Codex guardrail, `~/.codex/rules/devbox.rules` (execpolicy rules, rewritten every run), and `~/.codex/AGENTS.md`, a
  copy of `~/.claude/CLAUDE.md` with its imports expanded, unless that file holds text of your own

`identities.conf` is never created for you — it prints the `cp` command instead, so placeholder values can never become
your agent's author. Idempotent: regenerates generated files, keeps `secrets.env` and `identities.conf`, touches nothing
else — your shell rc included. One line there is yours to add, after anything that puts `~/.local/bin` first (Claude's
native install owns `~/.local/bin/claude`, and Codex's installer and `codex update` re-point `~/.local/bin/codex`, so
the launchers cannot live there):

```bash
export PATH="$HOME/.local/libexec/devbox-agent/launchers:$PATH"
```

On a [Dotfiles](https://github.com/rozsival/dotfiles) laptop, `~/.config/bash/env.sh` already puts the launchers first.

It reports whether `claude`, `omp` and `codex` resolve to their launchers (an agent that is not installed is only noted:
its launcher takes over once it is), and prints the remaining manual steps per identity: a read-only `GH_TOKEN_<SLUG>`
in `~/.config/devbox/secrets.env`, and its GitHub App credentials in its `app` directory — every identity has one,
since the App is the only way its agents write. See [Git Identities](git.md#-laptop-install).

Codex is optional on the laptop: install it with the standalone installer
(`curl -fsSL https://chatgpt.com/codex/install.sh | sh`) or `brew install --cask codex`, then sign in. The launcher
fences it either way; the laptop keeps Codex's own macOS sandbox defaults, and sessions the Codex desktop app starts
are not fenced ([Git Identities](git.md#codex-desktop-app)).

`./bin/devbox doctor laptop` is the laptop's acceptance test. It covers steps 1, 2 and 6 plus the GitHub `Host` blocks
and the signing config: keys held by 1Password with none on disk, every `Host` selecting one `.pub` per registry
identity, every gitconfig signing via `op-ssh-sign`, the override current, every identity's token accepted, all
connections authenticating, and the workstation refusing `devbox.pub`. It names what is missing; the
[devbox-laptop](../.agents/skills/devbox-laptop/SKILL.md) skill and [Git Identities](git.md#-laptop-install) walk the
fixes. Details: [CLI Reference](cli.md#-devbox-doctor).

## 🧾 `.env` reference

| Variable                       | Default                | Purpose                                                                           |
| ------------------------------ | ---------------------- | --------------------------------------------------------------------------------- |
| `BIND_ADDR`                    | _(empty)_              | Publish address; empty = `start`, `stop`, `logs`, `ps` refuse                     |
| `DEVBOX_SSH_PORT`              | `2223`                 | Host port (container always uses `2222`)                                          |
| `DEVBOX_DATA_DIR`              | `/home/dev`            | Host path; must equal container home (path identity)                              |
| `HOST_UID` / `HOST_GID`        | `1001`                 | Dedicated `dev` host user; owns the data dir and project daemon                   |
| `DEVBOX_DOCKER_SOCKET_DIR`     | `/run/devbox`          | Project daemon socket dir, bind-mounted into the container                        |
| `DEVBOX_BROKER_SOCKET_DIR`     | `/run/devbox-broker`   | GitHub App token broker socket dir, bind-mounted read-only; set by `broker setup` |
| `DEVBOX_TAILNET_ALLOW`         | _(empty)_              | `<peer>:<port>` Tailnet services the Devbox may open; applied by `docker setup`   |
| `TZ`                           | `Europe/Prague`        | Container timezone                                                                |
| `DEVBOX_GITHUB_USER`           | `your-github-username` | Seeds keys from `github.com/<user>.keys`                                          |
| `DEVBOX_EXTRA_AUTHORIZED_KEYS` | _(empty)_              | Extra keys, newline-separated                                                     |

`.env` carries no git identity: who this box is, per account and per directory tree, lives in
`~/.config/devbox/identities.conf` (see [step 3](#3-deploy-and-configure)), never in `.env` or `docker-compose.yml`.

`.env` holds no other secrets either: tool credentials in `~/.config/devbox/secrets.env`, project secrets in each
project's own `.env`. See [Secrets](secrets.md).

## ✅ Next steps

1. Learn the everyday entry points — Moshi, `ssh devbox`, `./bin/devbox shell` — in [Connecting](connecting.md)
2. Wire up per-directory accounts, signing and agent credentials in [Git Identities](git.md)
3. Review the three layers and the manual checklist in [Secrets](secrets.md)
4. Bookmark redeploy, backup and health checks in [Operations](operations.md)

---

## ❓ FAQ

### Why does `authorized_keys` come from GitHub?

Rebuilt every container start from `https://github.com/<DEVBOX_GITHUB_USER>.keys` plus `DEVBOX_EXTRA_AUTHORIZED_KEYS` —
rotating a key is a restart, not an edit. Narrow trust: clear `DEVBOX_GITHUB_USER`, list keys explicitly.

### How do I authorize another client — a phone, a second laptop?

Append its public key to `DEVBOX_EXTRA_AUTHORIZED_KEYS` in `.env` **on the workstation** (`<workstation>:~/devbox/.env`;
never synced by `devbox deploy`), run `./bin/devbox start`. Values newline-separate in one quoted pair — compose passes
them intact:

```bash
DEVBOX_EXTRA_AUTHORIZED_KEYS="ssh-ed25519 AAAA…O/L+ laptop-devbox
ssh-ed25519 AAAA…a0iNF iphone"
```

`start` recreates the container, re-reading `.env` — `docker restart` keeps the old environment. Confirm with
`docker compose exec devbox ssh-keygen -lf /home/dev/.ssh/authorized_keys`. Client still needs the tailnet: port
publishes only on `BIND_ADDR`.

### Do I need a key file on disk at all?

No. Every key — Devbox key, every GitHub identity — is a 1Password item; `~/.ssh` holds only `.pub` halves.

### `start` failed with an empty `BIND_ADDR`. Is that a bug?

No — the preflight is working as intended. Every command that loads the compose project fails while `BIND_ADDR` is
empty — `start`, `stop`, `logs` and `ps` — and a bare `docker compose` stops with `required variable BIND_ADDR is missing a
value` for the same reason. The exec-based ones (`shell`, `bootstrap`, `hook`) still work, so the recovery shell stays
available. Run `./bin/devbox env` (Tailscale up first), or set the address by hand. A box already
published on `0.0.0.0` can't wait for that: `docker rm -f devbox` removes it without compose. `0.0.0.0` as fallback
would expose Devbox publicly.

### Does `devbox deploy` overwrite my host configuration?

No — it never touches `.env`, `data/`, `docker-compose.override.yml`, `docker-compose.tailnet.yml` or `.git/`, and it only syncs the runtime files
(`bin/`, `container/`, `home/`, `host/`, `Dockerfile`, `docker-compose.yml`, `.env.example`). Anything else in `~/devbox` on the
workstation is removed by the next deploy.

### Do I need to re-run `env` after a redeploy?

Only if the Tailscale address changed; `doctor` compares `BIND_ADDR` to `tailscale ip -4`, failing on drift.

### I already have a Devbox at the old data path. What does `sudo ./bin/devbox docker setup` do to it?

Nothing while the container runs — it refuses, pointing to `./bin/devbox stop` first. Stopped, it `mv`s the old
`DEVBOX_DATA_DIR` to `/home/dev`, chowned to `dev`. Keys, cloned repos, `~/.config/devbox/secrets.env` survive — a move,
not a recreate. Finish with `./bin/devbox rebuild`.

### Where does the data live on the host?

`${DEVBOX_DATA_DIR}` (default `/home/dev`), owned by `HOST_UID:HOST_GID`. See [Operations](operations.md) for
backup/restore.
