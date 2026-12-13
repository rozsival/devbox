---
name: devbox-basics
description: Explains how the Devbox works - the container-as-sandbox model, the Tailnet-only exposure boundary, the three ways in, which machine owns which files, and how the identity registry routes Git identities by directory. Use this whenever someone asks what the Devbox is, how it is isolated, "where do I actually work", why a repo or tool is missing from the laptop, whether the Devbox is reachable from the internet, or is reading this repo for the first time. Also use it before answering any Devbox question from memory, so the answer matches what the repo actually does.
---

# Devbox basics

`devbox` provisions one Docker container on `<workstation>`: its own unprivileged `sshd`, published only on
its Tailscale address. Moshi connects straight to it over SSH, running Claude Code (primary) and OMP agents
inside, in herdr panes that survive disconnects. The laptop's herdr does not register it as a saved machine.

**The container is the sandbox.** A bypassed-permission agent reaches the project tree, internet, and a
rootless project Docker daemon - never the host filesystem or its root Docker daemon.

## The mental model

```
client                    <workstation> (host)              container "devbox"
Moshi/ssh      --ssh-->   BIND_ADDR:2223  --DNAT-->          :2222  sshd running as dev
devbox deploy  --rsync->  ~/devbox (runtime files)             /home/dev  <- bind mount of
                          ${DEVBOX_DATA_DIR}                 ${DEVBOX_DATA_DIR}
```

Four facts:

1. **Work happens inside the container.** Laptop, workstation `~/projects` differ from the container's
   `/home/dev/projects` - clone repos there for agents to see them.
2. **`/home/dev` is a host bind mount** (`${DEVBOX_DATA_DIR}`, also `/home/dev` on the host). Surviving a
   rebuild: keys, dotfiles, `~/.config/gh`, project checkouts, sshd host key, Docker images, volumes. Not
   surviving: installed packages, `/opt/nvm`, `/opt/cargo`, `/opt/ruby` gems (writable layer, lost on recreate).
3. **The published port is the entire network boundary**: `${BIND_ADDR}:2223:2222` in `docker-compose.yml`
   plus `127.0.0.1:2223`. Docker's DNAT matches the bound address, so UFW can't restrict it - binding to the
   Tailscale IP keeps Devbox off the public internet. An empty `BIND_ADDR` makes `./bin/devbox start` - and
   compose itself, via `${BIND_ADDR:?}` - refuse to start rather than publish on `0.0.0.0`; commands that
   load the compose project (`start`, `stop`, `logs`, `ps`) fail until `./bin/devbox env` fills it, while
   exec-based ones (`shell`, `bootstrap`, `hook`) still work, so the recovery shell stays available.
4. **No root, no root socket.** `USER dev`, PID 1 `dev`, `cap_drop: [ALL]`, `no-new-privileges`; the host's
   root Docker socket is never mounted. Project containers come from a _second_ daemon: a rootless
   `dockerd` owned by the dedicated host user `dev`, socket `/run/devbox/docker.sock`, provisioned once by
   `sudo ./bin/devbox docker setup` - after which `docker` and `docker compose` work in the box. That daemon
   publishes project ports on the Devbox bridge gateway (`--ip` plus `--default-network-opt`, since `--ip`
   alone covers only the default bridge). `devbox-docker-firewall` - nftables matching the daemon's socket
   cgroup - holds the line regardless: even an explicit `0.0.0.0:` port never reaches the Tailnet or the
   LAN, and neither the Devbox nor its project containers - `--network host` ones included - reach the
   host's own services (sshd included; dev's uid and its `/etc/subuid` ranges get no host address, loopback
   included, but systemd-resolved's DNS stub), ports published by the host's root Docker daemon (DNATed to RFC 1918
   container addresses), a Tailnet peer over the overlay (`tailscale0`, Tailscale's ranges), or LAN hosts
   (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `169.254.0.0/16`, `fc00::/7`, `fe80::/10`, connected on-link
   global IPv6 prefixes, and multicast/broadcast `224.0.0.0/4`, `255.255.255.255`, `ff00::/8` — except DNS port 53)
   - bar the TCP `<peer>:<port>` services `.env`'s `DEVBOX_TAILNET_ALLOW` and literal private `<ipv4>:<port>`
     services `DEVBOX_LAN_ALLOW` open to the Devbox container alone. Accepted limits (`docs/security.md`): peers with
     public addresses (and routed global IPv6 VLANs or a rotated ISP prefix before `docker setup` re-runs) stay
     reachable there; a project container can relay to Tailnet peers through `tailscaled`'s world-accessible LocalAPI
     socket (Tailnet routes only from Tailscale 1.98, which `doctor host` requires; older versions also reached the
     host's own services), or drive dev's user manager through `/run/user/1001`. A Tailscale exit node on the
     workstation cuts the Devbox's internet (`docs/docker.md`).

## The three ways in

| Route                | Run from      | Use it for                                                |
| -------------------- | ------------- | --------------------------------------------------------- |
| Moshi                | Moshi devices | Normal work; herdr panes survive disconnects              |
| `ssh devbox`         | Laptop        | One-off commands, scripts, tunnels, `rsync`, `git`        |
| `./bin/devbox shell` | Workstation   | Recovery when SSH, `authorized_keys`, or Tailscale broken |

All three land as `dev` in `/home/dev`. `devbox` is an **SSH config alias**, not a shell alias: a
`Host devbox` block (`Port 2223`, `User dev`, `IdentityFile ~/.ssh/devbox.pub`) that anything reading
`~/.ssh/config` honours - so `rsync`, `git` and `ssh -L` work unchanged.

Moshi is a plain SSH client plus `moshi-hook` (daemon `bootstrap` installs, `entrypoint.sh` starts) - without
it Moshi gets a terminal but no notifications or approvals. Each device's key belongs in
`DEVBOX_EXTRA_AUTHORIZED_KEYS`: `authorized_keys` gets rewritten every start (`docs/toolchain.md`).

Dev servers are never published. Forward them: `ssh -N -L 5173:localhost:5173 devbox`.

## Identity registry: any number of accounts, one file

`~/.config/devbox/identities.conf` is the single source of identity truth, held on both machines
(`./bin/devbox sync identities` copies the laptop's copy to the Devbox). One `[slug]` block per account, routed by
directory prefix - the longest match wins, and exactly one block with no `dir` is the default that catches
every tree no other block claims:

- Everywhere else - the identity with no `dir`, the default; clone with `git@github.com:…`
- `~/projects/work/` - the `work` identity, via `includeIf gitdir:` for author/signing key; clone with the
  same plain `git@github.com:<org>/<repo>` - `<org>` in its `orgs`

No alias host: an `includeIf "hasconfig:remote.*.url:…"` matches the remote's own URL text (case-sensitive,
per `orgs`) and already applies on the very first `git clone`, since clone writes the remote before it
fetches - unlike `includeIf gitdir:`, which needs the directory to exist first. It also sets the ssh tag
(`core.sshCommand = ssh -P <slug>`) that picks the identity's key in `~/.ssh/config`.

The Devbox holds no private key for any identity: manual git (pane push, signed commit) borrows the
laptop's 1Password agent, forwarded per connection with `ssh -A devbox`; agent git never touches it - the
`claude`/`omp` launchers rewrite their git to HTTPS with a repo-scoped token and bot author, unsigned. Agents
write only through each identity's GitHub App (one per identity, personal included); every PAT is read-only,
so a repo without the App is clone/fetch only. Their `gh` on a repo the App covers uses the same App token,
so PRs carry the bot author too. The App private keys are not in the container either: a token broker on the
workstation (`host/devbox-broker`, socket-activated, keys sealed with `systemd-creds`) mints each token for the
Devbox's credential helper over a read-only socket mount. That moves key custody, not authority - anything running as
`dev` can still get a token for any repository an App is installed on - and with the broker down, agent git over
HTTPS fails closed. Full mechanism: `docs/git.md`, `docs/secrets.md#permissions-per-token`,
`docs/secrets.md#-github-app-token-broker`.

## Two optional extras, not installed by default

`./bin/devbox skills` (workstation) installs `skill-creator` and `find-skills` into `~/.agents/skills` (OMP)
with a symlink each in `~/.claude/skills` (Claude Code), plus the `agent-browser` CLI and a Chrome build, so panes can drive a
headless browser. `./bin/devbox sync omp` and `./bin/devbox sync claude` (laptop) apply the
repo's OMP preset, `home/.omp/agent/config.yml`, and Claude Code preset, `home/.claude/settings.json` (`model` plus
`permissions.deny`/`ask` rules mirroring OMP's `bash.patterns` guardrail), to the laptop and the Devbox so both share
them; `sync omp` copies, `sync claude` merges (other tools write `hooks` into that file). Neither sync nor `skills` runs
during bootstrap, which only seeds each preset when absent; all are idempotent.
Claude Code is installed by bootstrap and needs one login in a pane: `/login` in `claude`
(`docs/toolchain.md#-claude-code`).

## What credentials live in the box

Authority is enumerated, never ambient: **no 1Password account** (`op` not installed), **no GitHub private
key**, **no Google user credential** (`gcloud` not installed). Three layers:

- **Identity** - public keys only, from `~/.config/devbox/identities.conf` (`pubkey` for authentication,
  `signing_pubkey` for signing - GitHub registers them separately); no private key at rest - same
  borrow/token split as above.
- **Box-wide tool credentials** - `~/.config/devbox/secrets.env`, plain `KEY=value` mode 600, sourced by
  every shell including non-interactive `ssh devbox <cmd>`; holds model API keys (exported) and one
  fine-grained GitHub token per identity (`GH_TOKEN_<SLUG>`, e.g. `GH_TOKEN_PERSONAL`) and one token per
  bearer-token MCP server (`MCP_TOKEN_<NAME>`, read by `~/.local/bin/mcp-token` when an agent connects) - both
  unset again right after sourcing, so no process inherits them. Nothing exports `GH_TOKEN` - the `gh` shim in
  `~/.local/libexec/devbox-agent` resolves it per invocation from the working directory, reading the file,
  same rule as git identity (`devbox-gh-token --account` reports it); plus the Claude Code OAuth login in
  `~/.claude/.credentials.json` (from one `/login`)
- **Per project** - that project's `.env`, rendered on the laptop, copied in, so a leak stays scoped there;
  GCP keys are per-project too, via `GOOGLE_APPLICATION_CREDENTIALS`

The container isolates the host filesystem, contains authority - not a confidentiality boundary. Outbound
internet is unrestricted; the host's own services, the Tailnet overlay and private LAN ranges (beyond DNS port 53)
are not reachable. Assume anything inside can leave.

## Where to look things up

Answer from these files, not memory - each ends with an FAQ of real failures.

| Question                                             | File                   |
| ---------------------------------------------------- | ---------------------- |
| Doc index, reading paths, doc conventions            | `docs/README.md`       |
| System map, components, startup order, repo layout   | `docs/architecture.md` |
| First deploy, `.env`, laptop key, SSH cfg            | `docs/installation.md` |
| Getting a shell, cloning, port forwarding            | `docs/connecting.md`   |
| Identity split, signing, verification                | `docs/git.md`          |
| Installed tools, pinned versions, agent skills       | `docs/toolchain.md`    |
| Secret layers, `secrets.env`, `gh` tokens, GCP ADC   | `docs/secrets.md`      |
| Every `bin/devbox` command (workstation + laptop)    | `docs/cli.md`          |
| Exposure model, why UFW cannot help                  | `docs/networking.md`   |
| Redeploy, restart, backup, `doctor`, troubleshooting | `docs/operations.md`   |
| Containers, path identity, `devbox-ports`, worktrees | `docs/docker.md`       |
| Boundaries; what an escaped agent reaches            | `docs/security.md`     |
| Rules, regenerating the CLI, agent assets            | `docs/development.md`  |
| Conventions for this repo                            | `AGENTS.md`            |

## Misconceptions worth correcting on sight

- "I'll clone it on the laptop and push it over" - no; clone in the container, the bind mount does the rest.
- "Let's open another port for the dev server" - no; `ssh -L` exists so `docker-compose.yml` stays a
  one-port file.
- "Add the Docker socket so agents can run containers" - the host's _root_ socket is the one thing
  forbidden. Project containers come from the rootless sibling daemon; nesting a daemon here is impossible:
  rootless needs setuid `newuidmap` and this container has `cap_drop: ALL` plus `no-new-privileges`.
- "`ssh devbox` is a shell alias in `.bashrc`" - it is `~/.ssh/config`.
- "Firewall the port" - `ufw deny` cannot see Docker's DNAT; `BIND_ADDR` is the control.
