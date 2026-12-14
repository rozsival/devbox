# 🛡️ Security Model

> This container exists to run agents with bypassed permissions, where the worst case is a lost project tree, not a lost
> host. The threat model is an agent (or dependency) executing arbitrary code inside the Devbox.

**Related:** [Architecture](architecture.md) · [Secrets](secrets.md) · [Docker](docker.md) · [Networking](networking.md)

---

## 🧱 Boundaries

| Boundary                   | Enforced by                                                                                                                                                                                                                                                                                                                             |
| -------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| No host filesystem access  | Only `${DEVBOX_DATA_DIR}` mounted, at `/home/dev` (see accepted limit 5)                                                                                                                                                                                                                                                                |
| No host root Docker daemon | `/var/run/docker.sock` not mounted; reachable daemon is rootless                                                                                                                                                                                                                                                                        |
| No privilege escalation    | `user: ${HOST_UID}:${HOST_GID}`, `cap_drop: [ALL]`, `no-new-privileges:true`                                                                                                                                                                                                                                                            |
| No public network exposure | `${BIND_ADDR}:${DEVBOX_SSH_PORT}:2222` — Tailnet address only                                                                                                                                                                                                                                                                           |
| No host services           | `devbox-docker-firewall`: the Devbox bridge reaches only the project daemon's ports; dev's uid and its subordinate uids — the daemon, its containers, `--network host` ones included — no host address, loopback included, but the DNS stub                                                                                             |
| No Tailnet or LAN egress   | `devbox-docker-firewall`: no new connection from the Devbox or dev's uids over `tailscale0`, to Tailscale ranges, to RFC 1918 / link-local / IPv6 ULA / on-link global IPv6 ranges, or to multicast/broadcast, except LAN DNS (port 53) and the TCP ports `.env`'s `DEVBOX_TAILNET_ALLOW` / `DEVBOX_LAN_ALLOW` open to the Devbox alone |
| No password auth           | `PubkeyAuthentication yes`, `PasswordAuthentication no`, `UsePAM no`                                                                                                                                                                                                                                                                    |
| No private keys at rest    | Devbox holds no SSH private key; `AllowAgentForwarding yes` only lets `ssh -A devbox` borrow the laptop's forwarded 1Password agent for one connection                                                                                                                                                                                  |
| No GitHub App keys         | The workstation's token broker holds them (`/etc/devbox-broker`, `systemd-creds`-encrypted) and mints per-repository tokens over a root-owned socket the container mounts read-only ([Secrets](secrets.md#-github-app-token-broker))                                                                                                    |

## 👤 No root process at runtime

The image ends as `USER dev`; `sshd` runs unprivileged, only ever authenticating the user it already is — with
`UsePAM no` and pubkey-only auth, needing neither `/etc/shadow` nor setuid.

This is the isolation that matters: user namespaces aren't configured on the workstation, so container root would be
**host UID 0** in a runtime escape. Running as the dedicated `dev` account (UID 1001) means an escape lands as a host
user with no password, no sudo, no files outside `/home/dev`.

Verify:

```bash
ssh <workstation> 'cd ~/devbox && docker compose exec -T devbox ps -o user= -p 1'   # dev
ssh <workstation> 'cd ~/devbox && ./bin/devbox logs | grep "Server listening"'      # no "must be run as root"
```

## 🎒 What the container holds

Authority is enumerated, not ambient: each credential is scoped, separately revocable, separately attributable.

| Purpose                                          | Credential                                                                                                   | Reach                                                    |
| ------------------------------------------------ | ------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------- |
| Agent git where the App is installed (push)      | per-repository GitHub App installation token, one App per identity, minted by the workstation's token broker | one repo, 1h                                             |
| Agent git elsewhere (clone, fetch only)          | the identity's fine-grained PAT, read-only                                                                   | its named repos, read-only                               |
| Manual git, incl. signing (you)                  | the laptop's 1Password agent, forwarded per connection (`ssh -A devbox`)                                     | same as your laptop; the container stores no private key |
| Agent `gh` on one repository (PRs, issues, runs) | that repository's GitHub App installation token, else the PAT below                                          | App: one repo, 1h (cached ≤30 min on tmpfs)              |
| Dashboards, CI, issues, account-wide `gh`        | one read-only fine-grained PAT per GitHub account                                                            | named repos, read-only                                   |
| LLM inference                                    | per-project GCP service-account key                                                                          | one dev project, predict-only                            |
| Agent MCP connections (HTTP, static bearer)      | one `MCP_TOKEN_<NAME>` per MCP server, in `secrets.env`                                                      | whatever that one server exposes; no expiry              |
| Project secrets                                  | that project's `.env`                                                                                        | one project                                              |

Notably absent: any 1Password account (`op` isn't installed), any GitHub private key — SSH or App — and any Google user
credential. See [Secrets](secrets.md).

## 🔍 What an agent inside the Devbox can reach

**Can**: the whole `/home/dev` tree — every identity's public keys (useless without the laptop's forwarded agent), every
identity's `gh` token, every MCP server token, every project's `.env` and GCP key — plus the internet, the rootless
project Docker daemon ([Docker](docker.md)), the token broker's socket (which mints an installation token for any
repository an App is installed on), and any TCP ports `.env`'s `DEVBOX_TAILNET_ALLOW` or `DEVBOX_LAN_ALLOW` open.

**Cannot**: the host filesystem outside the data dir and world-readable paths, the host's **root** Docker daemon, the
host's own services (its sshd included), private/link-local LAN hosts (beyond DNS port 53 and ports `DEVBOX_LAN_ALLOW`
names), other Tailnet machines over the overlay beyond the ports `DEVBOX_TAILNET_ALLOW` names (accepted limits 1 and 8
name the routes that remain), the Devbox container's own lifecycle, root inside the container, any unpublished port, any
1Password vault, and the GitHub App private keys — they stay with the broker on the host, encrypted, decrypted only into
a sandboxed per-request process the container cannot see.

The consequence: an agent with shell access can push through the same App token `git`/`gh` already resolve, ask the
broker for a token for any other repository an App is installed on, and read every identity's PAT, and every project's
`.env` and GCP key directly. What it cannot take is an App's key: a token it obtains expires within the hour, and the
host can stop minting (`systemctl stop devbox-broker.socket`) and audits every request in its journal. None of that
writes as you: every PAT is read-only, so a stolen one reads what it names and nothing more, and every write an agent
makes carries an App's bot. Your own GitHub push authority stays out of reach — no private key to steal — unless an
`ssh -A devbox` connection is open (accepted limit 2). An MCP server token is the exception to "read-only": an agent can
read every one from `secrets.env`, and each does whatever its server lets a client do, until that server revokes it —
which is why a server fronting your own data has no entry here at all
([Deliberate boundaries](#-deliberate-boundaries)).

> [!IMPORTANT]
> Treat a compromise as "revoke every identity's PAT, every MCP server token, plus the service-account key, and stop the
> broker until it is cleaned up," not "rebuild a laptop." The App keys need rotating only if one was ever on the bind
> mount — an `app.pem` from before the broker, which backups may still hold.

> [!NOTE]
> The broker moves custody, not authority. Live authority is unchanged: anything running as uid/gid 1001 — every agent,
> a project container that bind-mounts the socket, dev's processes on the host — can still get a token for any
> repository an App is installed on, and the journal cannot tell one agent from another. It narrows nothing an agent
> may do today; it takes away the key, which would have outlived the compromise.

## ⚠️ Accepted limits

These are known and deliberate, not gaps to be closed later:

1. **Outbound internet is unrestricted.** `devbox-docker-firewall` blocks the Tailnet overlay (`tailscale0` and
   Tailscale's address ranges), private/link-local LAN ranges (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`,
   `169.254.0.0/16`, `fc00::/7`, `fe80::/10` — except DNS port 53 and explicit `DEVBOX_LAN_ALLOW` entries), connected
   on-link global IPv6 prefixes (rendered into `lan_ipv6` when `docker setup` runs; `doctor host` flags prefix drift),
   multicast/broadcast discovery (`224.0.0.0/4`, `255.255.255.255`, `ff00::/8`), and ports published by the host's root
   Docker daemon (DNATed to RFC 1918 container addresses before `forward` and `output`). Public internet egress stays
   unrestricted — the box needs it — so a Tailnet peer with a public address, a routed global IPv6 LAN subnet on another
   VLAN, or a freshly rotated ISP IPv6 prefix before `docker setup` re-runs stays reachable like any other public
   address. An agent reading a poisoned issue or README can still send whatever it holds anywhere on the internet: IAM
   and token scoping limit what it can _reach_, not _send_. The container is a containment boundary for authority,
   **not** confidentiality — assume anything inside can leave. A Tailscale exit node on the workstation removes the
   internet too: its traffic leaves through `tailscale0`, which the boundary drops for the Devbox and the project
   daemon.
2. **A forwarded agent is open to the whole Devbox while it lasts.** `ssh -A devbox` exposes the 1Password agent
   socket for the connection's lifetime, and the socket belongs to `dev`: every process in the container can use it, not
   just the shell you forwarded it into. Only agent git is fenced (HTTPS, through the `claude`/`omp` launchers,
   which also start each session without `SSH_AUTH_SOCK` — a default, since the socket stays findable under `~/.ssh/agent/`
   (OpenSSH ≥ 10.1)). That directory is on the bind mount, so any project container that bind-mounts `/home/dev`, and
   `dev` on the host, reach the socket as well. And 1Password approves per key and per application, not per use — a key
   your terminal app is already approved for (by this connection, or by anything since 1Password last locked) signs
   without a prompt. What a key can reach is therefore the limit: `devbox.pub` opens only the Devbox and is never
   registered on GitHub, and `Host <workstation>` uses the default identity's key rather than `devbox.pub`. That
   narrows, not closes: a key used through `ssh -A devbox` stays approved for the terminal app until 1Password locks,
   so it can sign from the Devbox too — what keeps the Devbox off the workstation's sshd is `devbox-docker-firewall`.
   What a forwarded agent still reaches is your GitHub push authority, for the connection's lifetime. Moshi (its own
   device, no laptop agent), `./bin/devbox shell` and a bare `ssh devbox` never forward one.
3. **No isolation between projects.** One container, one `dev` user, one bind mount: an agent in project A can read
   project B's `.env` and GCP key. Cloning something less trusted is where per-project containers or separate users stop
   being over-engineering.
4. **Secrets are plaintext at rest.** `.env` files, `gh` tokens, MCP server tokens, GCP key files and the Claude Code
   login (`~/.claude/.credentials.json`) are unencrypted on the workstation's disk,
   readable by the host user. The GitHub App keys are the exception: the broker keeps them encrypted with
   `systemd-creds` (the host key in `/var/lib/systemd/credential.secret`, plus the TPM2 where usable), so root — not the
   bind mount, not its backups — is what can read them. Workstation disk encryption and host account hygiene are part of this security model, not
   separate.
5. **The project Docker daemon widens reach to the `dev` account.** Anything in the container can start a container
   through that socket, including one bind-mounting a host path — but only as unprivileged `dev`: world-readable host
   files to read, only `dev`-owned files to write, never host root, the root daemon, or your home directory (`750`,
   untraversable by `dev`). The price of `docker compose up` inside the box — why the daemon gets its own dedicated
   account. dev's systemd user manager reads its units and `environment.d` from root-owned `/etc/devbox-docker`, which
   closes the path the Devbox writes directly — files in the bind mount. It doesn't close the manager: a project
   container can bind-mount `/run/user/1001` (its bus, `systemd/private`, `systemd/user.control`,
   `systemd/transient`) and change the daemon's environment or start units as `dev` in the host's network namespace.
   What bounds such code is the boundary's rules for dev's uid and its subordinate uids: no host address — loopback
   included — but systemd-resolved's stub, no Tailnet overlay, no private LAN (beyond DNS port 53), and its listening
   sockets answer only on loopback and `docker0`. The same rules cover a `--network host` project container, which shares
   the host's network namespace.
   Not applied: running the daemon from a root-owned system unit with no user manager.
6. **A project port is one firewall rule away from the Tailnet.** Rootless Docker binds every published port on
   `0.0.0.0`, with no way to change that — `devbox-docker-firewall`, an nftables table dropping input to that daemon's
   sockets outside loopback and the Devbox bridge, confines them, and keeps the host's own services, the Tailnet overlay
   and private LAN ranges away from the Devbox and its project containers. `./bin/devbox doctor` fails if it is inactive
   or stale; removed (`sudo systemctl disable --now devbox-docker-firewall && sudo nft delete table inet devbox` — `stop`
   alone leaves the table loaded), every project port reaches the Tailnet and LAN, and the Devbox reaches the host's sshd,
   the LAN and every Tailnet peer. A container the host's _root_ daemon puts on the default bridge shares the Devbox's
   boundary — give such containers their own network. See [Docker](docker.md).
7. **On the laptop, an agent is only as contained as your OS user.** The launchers, the `gh` shim and the SSH fence
   choose which credential an agent session uses _by default_ — clearing what your shell carries (an IDE's askpass,
   `GITHUB_TOKEN`, `SSH_AUTH_SOCK`) and refusing every credential prompt; they cannot stop a process running as you from
   calling the real `gh` with your OAuth login, reading the keychain, or asking the 1Password agent for a key (1Password's
   approval prompt is then the only gate). On the Devbox the same bypass gains nothing — no credential broader than the
   scoped PATs and App keys exists there. Keep autonomous or bypass-permission work against orgs you own on the Devbox;
   on the laptop, a `gh auth logout` (your own `gh` on fine-grained PATs too) and 1Password set to approve every SSH
   request remove what a bypass could reach. Sessions an app starts sit outside the launchers: the Claude desktop app's
   Bash commands are fenced by a `SessionStart` hook.
   The herdr server is a door of the same kind: it runs what `herdr pane run` types into one of your panes and every
   plugin command — the `devbox.worktrunk` actions behind the `wt herdr` keybindings among them — in its own
   environment, which on the laptop is the unfenced shell that started herdr.
8. **`tailscaled`'s LocalAPI relays to the Tailnet.** `/run/tailscale/tailscaled.sock` is world-accessible (`0666`),
   and its `dial` endpoint has `tailscaled`, as root, open a connection for any local caller. From 1.98 it relays only
   Tailnet routes — a peer, its sshd included — and answers a non-Tailscale address with Dial-Self; before 1.98 it
   dialled any address, so the host's own services, its sshd and loopback included, were reachable too, past the
   boundary's uid rules. `./bin/devbox doctor host` therefore fails when the running `tailscaled` is below 1.98 (read
   from `tailscale version --daemon`, falling back to the CLI's version when the daemon doesn't answer). The project
   daemon can bind-mount any host path `dev` reaches, so a project container can relay to a peer through that socket.
   The boundary stops direct connections from the Devbox and its containers, not this relay. Not applied, being the
   host's decision: restricting `/run/tailscale` through a `tailscaled` drop-in, or hiding it from dev's user manager.

### Command allowlists are a guardrail, not a control

An agent's own command allowlist — forbidding `op`, `gcloud` and similar — is a useful guardrail, not a control: a
subverted agent can call the same APIs through an SDK without either binary. The boundary is what each credential can
do.

`home/.claude/settings.json` ships exactly such a guardrail for Claude Code, the primary agent (both presets' rule lists
are generated from the single declarative spec in `guardrails/spec.json` by `make build` — edit that file, not the
generated lists): `permissions.deny` and
`permissions.ask` rules, written `Bash(<pattern>)`, that deny `gh auth token|login|…`, an absolute-path `gh`
(`*/bin/gh *` — past the shim), unsetting or reassigning the launcher's exports (`env -u`, `unset GIT_CONFIG_GLOBAL`,
`GH_CONFIG_DIR=…`; reading them stays allowed; `env -i` asks instead, since this repo's own smoke tests use it), keychain
reads, `gh secret`/`variable`/`repo delete`, `--no-verify` and force pushes, Vercel/Neon project deletion, API `DELETE`s
and token minting, and ask for `op`, `gcloud`, `terraform apply` and every Vercel/Neon write, deploy, login or
database-password read. Seeded or merged by `bootstrap` and `./bin/devbox agent install` when `~/.claude/settings.json`
has no `permissions.deny`, re-applied by `./bin/devbox sync claude`; merge, not copy, because other tools write that
file ([Toolchain](toolchain.md#claude-code-preset)). How Claude Code applies them:

- It splits compound commands (`&&`, `;`, `|`, subshells, `$(...)`) and applies `deny` and `ask` to every subcommand,
  strips wrappers (`timeout`, `nice`, `command`, …) before matching, and matches past leading environment assignments.
  `true && GH_CONFIG_DIR=/tmp/x true`, `command gh auth token` and `/opt/homebrew/bin/gh --version` are all denied.
- `deny` holds even under `bypassPermissions`.
- Permission arrays **merge** across settings scopes (user, project, local), so a repository's own
  `.claude/settings.json` cannot drop these rules.

`home/.omp/agent/config.yml` is the OMP counterpart: `bash.patterns` with the same rules and the same deny/prompt split
(bare `op`/`gcloud`/`vercel` and `*vercel token` as rules of their own, which Claude folds into its `Bash(… *)` or
`Bash(*vercel)` rule), seeded when absent by `bootstrap` and `./bin/devbox agent install`, replaced by
`./bin/devbox sync omp` ([Toolchain](toolchain.md#-omp)). OMP differs in three ways that matter here, and adds one thing:

- Each pattern is a glob over the command text as written: OMP does not split compound commands, strip wrappers or skip
  leading assignments the way Claude Code does.
- A project's own `bash.patterns` **replaces** the list (settings arrays never merge), so such a repository has to carry
  the rules it wants itself.
- `deny` holds even under yolo, but the rules match command text in the `bash` tool only — not `eval`, not a script file.
- `secrets.enabled` obfuscates environment secrets before they reach a provider; nothing in the Claude Code preset
  corresponds to it.

The limits are otherwise the same for Claude Code and OMP: rules match command text, so an interpreter one-liner or a
script file walks past them — accepted limit 7 still applies on the laptop.

## 🚫 Deliberate boundaries

| Boundary                          | Rationale                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| --------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **No host _root_ Docker socket**  | Mounting `/var/run/docker.sock` would hand the sandbox host root, voiding the container's point. Projects needing containers get a sibling rootless daemon owned by a dedicated unprivileged host user, reached through `DOCKER_HOST` — see [Docker](docker.md) for why nesting one needs the container's `CAP_SETUID` back                                                                                                                                                                                                                                                                                                                                                                                                               |
| **No root process at runtime**    | See [No root process at runtime](#-no-root-process-at-runtime)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| **No 1Password in the container** | A live `op` session is readable by any agent in that shell, turning a one-project leak into every vault the account can read — while project secrets sit in a plaintext `.env` regardless, since the app must read them. Secrets render on the laptop, then copy in                                                                                                                                                                                                                                                                                                                                                                                                                                                                       |
| **No Google user credential**     | `gcloud auth application-default login` writes a non-expiring refresh token for your whole Google identity; projects get a service-account key scoped to their own GCP project instead                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| **No personal-data MCP server**   | An MCP server fronting your own data — an agent memory, mail, calendar, files — isn't connected in the Devbox. Its token would sit in `secrets.env` for every process to read, nothing read here is kept from leaving (accepted limit 1), mail and documents are untrusted input to an agent that can push, and a memory your supervised sessions load elsewhere would carry whatever an agent here wrote into it out of the sandbox. Connect such servers only on a machine where you watch the agent work. A rule you keep, not one the repo enforces: the firewall covers only a server on the workstation, the Tailnet or the LAN, which stays unreachable while its port is in neither `DEVBOX_TAILNET_ALLOW` nor `DEVBOX_LAN_ALLOW` |

## 🤝 Trust assumptions

1. **The Tailnet is the perimeter.** Any Tailnet device with an authorized key can reach the Devbox — no second factor
   on the SSH port.
2. **`authorized_keys` trusts a GitHub account.** Every key on the `DEVBOX_GITHUB_USER` account can log in — the same
   trust model the workstation's host sshd uses. Narrow it: clear `DEVBOX_GITHUB_USER`, list keys explicitly in
   `DEVBOX_EXTRA_AUTHORIZED_KEYS`. The file itself is the bind mount's, so an agent can add a key to it: that key opens
   the Devbox — from the Tailnet only — until the next container start rebuilds the file. Without root at runtime there
   is no file sshd reads that `dev` can't write. It opens nothing on the host: `docker setup` puts `DenyUsers dev` in
   the host's sshd (`/etc/ssh/sshd_config.d/devbox-docker.conf`), since `/home/dev/.ssh` is that account's too and a
   locked password doesn't stop a key login under `UsePAM yes`.
3. **The `dev` host user owns the data, and root can read everything.** The bind mount belongs to the dedicated `dev`
   account, which also owns the project Docker daemon; your host account reaches it only via `sudo`. The container
   protects the host from the agent, not the files from its owner.

---

## ❓ FAQ

### Why not gVisor, Firecracker, or a VM?

Overkill for the actual risk (a hostile dependency, not a targeted attacker), and it breaks herdr's attach model. The
cheap, high-value controls — non-root, no socket, dropped capabilities, address-scoped port — are already in place.

### Should I enable user namespace remapping on the host?

It would let the container run as root safely, but nothing here needs container root, and `userns-remap` breaks the
UID-matched bind mount that makes the data dir inspectable from the host — not worth it.

### Is `cap_drop: ALL` compatible with sshd?

Yes: sshd never changes user. Dropping `CHOWN`/`SETUID`/`SETGID` is exactly what a root-launched sshd would have needed.

### What if unprivileged sshd stops working after an OpenSSH update?

Fix the unprivileged path — it's the whole design. `cap_add` and a root-launched sshd are off the table per
[AGENTS.md](../AGENTS.md) rule 4; `./bin/devbox shell` still gets you in while sshd is broken, so there's no lock-out
risk to trade the boundary away for.

### Can I give an agent a narrower key?

Already the default: agents write only through each identity's own GitHub App, scoped to specific repositories and
permissions, and `gh` otherwise uses a read-only fine-grained PAT rather than an account-wide OAuth token. The forwarded
1Password agent stays broad for manual work because it's yours — see accepted limit 2.

### Would per-repo deploy keys be tighter than the fine-grained PAT?

Not any more: the PAT writes nothing. Every agent write goes through an installed GitHub App, which mints a token scoped
to exactly one repository for one hour; a repository without the App is read-only to agents. Install the App on the
repositories agents should change instead of adding a deploy key.

### How do I revoke access from a lost laptop?

The SSH keys are 1Password items, not files, so the laptop carries no key — but remove the _Devbox Laptop_ key from
`DEVBOX_EXTRA_AUTHORIZED_KEYS` anyway (`devbox.pub` is never registered on GitHub), restart the container
(`authorized_keys` rebuilds on every start), and drop the default identity's key from the workstation's own
`~/.ssh/authorized_keys`. What the laptop **does** hold in plaintext, if `./bin/devbox agent install` ran there, is the
agent's own credentials: one `GH_TOKEN_<SLUG>` per identity and one `MCP_TOKEN_<NAME>` per MCP server in
`~/.config/devbox/secrets.env`, and each configured identity's App pem under its own `app` directory. Revoke every
identity's PAT, delete the laptop's App private keys on GitHub — the Devbox's broker holds keys of its own, so it keeps
working ([Rotating an App key](secrets.md#rotating-an-app-key)) — and rotate each MCP server token at its server.
