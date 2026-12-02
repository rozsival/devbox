# ⚙️ Operations

> Day-to-day running of the Devbox: redeploy, restart, persistence, backup, health checks, and the failure modes worth
> knowing.

**Related:** [Installation](installation.md) · [Connecting](connecting.md) · [CLI Reference](cli.md) ·
[Docker](docker.md) · [Toolchain](toolchain.md) · [Secrets](secrets.md) · [Security Model](security.md)

---

## 🚀 Redeploy

```bash
./bin/devbox deploy <workstation> --start
```

Repeatable and non-destructive: `.env`, `docker-compose.override.yml`, `docker-compose.tailnet.yml`, `data/`, `.git/`, `${DEVBOX_DATA_DIR}`, the broker's keys, identity
public keys and the sshd host key survive; `bootstrap` re-runs as a no-op. Verify with `./bin/devbox keys` — public keys
and host-key fingerprint must match before and after.

Only the runtime files travel (`bin/`, `container/`, `home/`, `host/`, `Dockerfile`, `docker-compose.yml`, `.env.example`), and
the workstation's copy is pruned to that list, so `docs/`, `.agents/` and the like are never there. `deploy` needs GNU
rsync on the laptop (`brew install rsync`) — see the [CLI reference](cli.md#devbox-deploy). `--start` is `start` on the
workstation: it applies the synced repo to the container. `./bin/devbox update` is the other direction — it upgrades OMP,
Claude Code, Codex and moshi-hook inside the running container and applies no repo change.

A deploy that changes `cli/lib/docker_setup.sh` — the boundary ruleset, the daemon's unit, its user manager's drop-in —
also needs `sudo ./bin/devbox docker setup`, run in an interactive shell on the workstation (`ssh <workstation>`, not a
command handed to `ssh`, where it fails even with `-t`): until then the host keeps the old
files. `doctor` flags a stale ruleset, firewall unit or drop-in and sshd's effective `DenyUsers`;
`sudo ./bin/devbox docker setup --check` reports every piece, the daemon unit included.

> [!WARNING]
> When the `user@1001.service` drop-in changed, or the running manager predates it, `docker setup` restarts `dev`'s user
> manager — and with it the project daemon and every project container. Ubuntu's 5 s stop timeout for `user@` SIGKILLs
> a container slower to stop; one without a restart policy stays down until its `docker compose up -d`. The Devbox
> itself runs on the host's root daemon and keeps going. Re-runs are no-ops once everything is current.

A deploy that changes `host/devbox-broker` or `cli/lib/broker_setup.sh` (the broker's units) needs
`sudo ./bin/devbox broker setup` the same way; `doctor` flags an installed script or unit that differs from the checkout.
A registry change that adds an App or moves an identity to another host needs it too, to update `apps.conf`.

Use `rebuild` over `start` for a cache-free image after a pinned version changes:

```bash
ssh <workstation> 'cd ~/devbox && ./bin/devbox rebuild && ./bin/devbox doctor'
```

## 💾 Persistence

`${DEVBOX_DATA_DIR}` bind-mounts at `/home/dev` and holds:

- dotfiles
- every SSH identity's public keys
- `~/.config/devbox` (`identities.conf`, `secrets.env`, the rendered agent and user gitconfigs and agent context)
- the sshd host key
- `~/.config/gh`
- the whole `~/projects` tree

The GitHub App private keys are not among them: the token broker keeps them on the host, encrypted under
`/etc/devbox-broker/keys`, with `apps.conf` beside them. That directory is outside the data dir and every backup of it;
losing it costs a new key per App ([Rotating an App key](secrets.md#rotating-an-app-key)), nothing more.

A bind mount (not a named volume) lets `tar` back it up and the host user (same UID) inspect it. Rebuilds keep
everything, including the client's `known_hosts` entry.

| Event                            | Filesystem | Running panes |
| -------------------------------- | ---------- | ------------- |
| herdr client killed / lid closed | kept       | **kept**      |
| `docker compose restart`         | kept       | lost          |
| `./bin/devbox stop` + `start`    | kept       | lost          |
| `./bin/devbox rebuild`           | kept       | lost          |
| `${DEVBOX_DATA_DIR}` deleted     | lost       | lost          |

Panes survive client loss — herdr's server runs in the container — but not a container restart.

Images, build cache, and named volumes for project containers live on the same bind mount, under
`/home/dev/.local/share/docker`: they survive `rebuild` and are excluded from `devbox deploy` like the rest of the data
dir. Prune manually: `docker system prune`.

## 🗂️ Backup

```bash
ssh -t <workstation> 'sudo tar -C /home --exclude=dev/.local/share/docker -czf /tmp/devbox-home.tar.gz dev'
scp <workstation>:/tmp/devbox-home.tar.gz "devbox-home-$(date +%F).tar.gz"
ssh -t <workstation> 'sudo rm -f /tmp/devbox-home.tar.gz'
```

The tarball carries `~/.config/devbox/identities.conf` and `secrets.env` along with the rest of `/home/dev`: restoring
it restores every registered identity — no re-running the manual checklist per account.

`sudo` is needed — the tree belongs to the dedicated `dev` account, not your host user.

> [!WARNING]
> The exclusion drops the project daemon's images, build cache **and named volumes** — all of
> `~/.local/share/docker`. Images rebuild from a `Dockerfile`; a named volume worth keeping should be dumped instead
> (`docker compose exec db pg_dump …`), which is the portable copy anyway.

**Restore:** extract into place with ownership preserved (`HOST_UID:HOST_GID`, i.e. `dev:devbox`), then
`./bin/devbox start`. Copy the host's `.env` separately — it's in neither the repo nor the data dir.

## 🩺 Health

```bash
ssh <workstation> 'cd ~/devbox && ./bin/devbox doctor'     # full check, non-zero on failure
ssh <workstation> 'cd ~/devbox && ./bin/devbox logs -f'    # follow sshd output
```

The compose healthcheck, `ss -ltn | grep -q ":2222"` every 30s with a 20s start period, reports `unhealthy` (not
silently broken) for a container up without a listening sshd.

`doctor` also probes `docker --version`, `docker compose version`, whether the project Docker daemon is reachable from
the container and rootless, whether `host.docker.internal` resolves, and whether the `devbox-ports` watcher runs.

## 🧯 Troubleshooting

### `Too many authentication failures`

The agent offered more than six keys. Give the `Host` block `IdentitiesOnly yes` plus that host's one key:
`IdentityFile ~/.ssh/devbox.pub` for `Host devbox`, `IdentityFile ~/.ssh/id_<slug>.pub` for `Host <workstation>`.

### `start` fails with `BIND_ADDR is empty`

Preflight working as intended — every command that loads the compose project (`start`, `stop`, `logs`, `ps`) fails until
it's set; the exec-based ones (`shell`, `bootstrap`, `hook`) still work, so the recovery shell stays available. Run
`./bin/devbox env` (Tailscale must be up first); a box already published on `0.0.0.0` goes with
`docker rm -f devbox`.

### `doctor` reports `published on 0.0.0.0`

> [!CAUTION]
> A `ports` entry lost its address scope — the Devbox is internet-exposed until fixed.

Correct `docker-compose.yml`, then `start`.

### Container is `unhealthy`

sshd isn't listening. Check `./bin/devbox logs` — usually a failed `authorized_keys` fetch or wrong permissions on
`/home/dev/.ssh`.

### `Host key verification failed`

Data dir was recreated, so the host key is new. Run `ssh-keygen -R '[<workstation>]:2223'`, reconnect, accept once.

### Permission denied writing to `/home/dev`

`${DEVBOX_DATA_DIR}` isn't owned by `HOST_UID:HOST_GID`. Fix with `sudo chown -R 1000:1000 <dir>`.

### A globally installed package "disappeared"

The container's writable layer is lost on recreate (`rebuild`, or `stop`/`start` onto a new image) — `npm install -g <pkg>`
and `nvm install <version>` write to `/opt`, not the bind mount. Pin it in the `Dockerfile` instead — see
[Toolchain](toolchain.md#-adding-a-tool).

### `wt switch` does not change directory

Run inside a pipeline, its `cd` happens in a subshell. Run it directly.

### `docker: Cannot connect to the Docker daemon`

Project daemon is down or never provisioned. On the host: `sudo ./bin/devbox docker setup --check`, then
`systemctl --user --machine=dev@.host status docker` for the daemon's own log.

### `the token broker's socket /run/devbox-broker/broker.sock is missing`

Agent git and `gh` in the Devbox fail closed without the broker — reads included. On the host,
`systemctl status devbox-broker.socket`, then `sudo ./bin/devbox broker setup --check`. If the socket is there on the
host but not in the container, the container predates the mount: `./bin/devbox start`. One request's own log:
`journalctl -t devbox-broker`.

### A project's bind mount is empty

Path identity broke: the project must live under `/home/dev` and `DEVBOX_DATA_DIR` must equal it — the daemon resolves
bind-mount sources on the host. `sudo ./bin/devbox docker setup --check` reports mismatches.

### `ssh devbox` closes mid-session with no error

The container went away under the session, killing sshd with it — nothing sent a disconnect, so the client just sees the
socket close. Three things do that:

1. **A deploy.** `./bin/devbox start` after an `.env`, `docker-compose.yml` or `Dockerfile` change recreates the
   container; `rebuild`/`stop` always do. All three count live sessions and prompt first; `./bin/devbox sessions` shows
   who's connected before deploying.
2. **A Docker restart on the host.** A manual `sudo apt upgrade` pulling `docker-ce` or `containerd.io` restarts the
   daemon and every container — `grep -h Upgrade /var/log/apt/history.log | grep -E 'docker|containerd'` dates it.
   `unattended-upgrades` alone won't: `Allowed-Origins` in `/etc/apt/apt.conf.d/50unattended-upgrades` lists only Ubuntu
   and ESM origins; Docker ships from `download.docker.com`. Verify before blaming it.
3. **A host reboot or OOM kill.**
   `docker inspect devbox --format '{{.State.StartedAt}} {{.State.OOMKilled}} {{.RestartCount}}'` separates the two.

A session that merely _hangs_ is the opposite — the network; `ClientAliveInterval 30` with `ClientAliveCountMax 6` in
`container/sshd_config` ends it after ~3 minutes of an unreachable client.

---

## ❓ FAQ

### Does the container come back after a host reboot?

Yes — `restart: unless-stopped`. Tailscale must be up for the published address to bind; boot without it, run `start`
once it is.

### How do I stop everything without losing state?

`./bin/devbox stop`. State is on the bind mount; only running processes end.

### Can I run two devboxes on one host?

Only with an override: `container_name: devbox` is hard-coded in `docker-compose.yml`, which `bin/devbox` targets by
name. A second checkout needs a `docker-compose.override.yml` changing `container_name`, plus distinct
`DEVBOX_SSH_PORT`, `DEVBOX_DATA_DIR`, and compose project name.

### How do I see what changed before deploying?

Rehearse the sync with `-n`, using the same filters as `cli/commands/deploy.sh` (GNU rsync, as `deploy` itself):

```bash
rsync -azni --delete --delete-excluded \
  --filter 'P /.env' --filter 'P /data/' --filter 'P /docker-compose.override.yml' \
  --filter 'P /docker-compose.tailnet.yml' --filter 'P /.git/' \
  --exclude .DS_Store --include '/bin/***' --include '/container/***' --include '/home/***' \
  --include /Dockerfile --include /docker-compose.yml --include /.env.example --exclude '*' \
  ./ <workstation>:devbox/
```

### Is `bootstrap` safe to run while I am working in a pane?

Yes — every step is guarded, touching only config files; it doesn't restart sshd or kill sessions.

### Where do container logs live?

Docker's json-file log for the `devbox` service — `./bin/devbox logs`. sshd logs to stderr (`-e`), so authentication
failures appear there.

### How do I move the Devbox to another workstation?

`./bin/devbox deploy <new-workstation>`, then `./bin/devbox env` there, restore the data tarball (or start fresh,
re-running the [manual checklist](secrets.md#-manual-checklist)), then `./bin/devbox start`. The SSH host key comes from
the data dir, so a restore keeps the laptop's `known_hosts` valid. The GitHub App keys do not move: they are sealed to
the old host's `systemd-creds` key (and TPM2) and are in no tarball, so on the new one run `sudo ./bin/devbox docker
setup` and `sudo ./bin/devbox broker setup`, then [import a new key](secrets.md#rotating-an-app-key) per identity with
`broker key <slug>` — until then agent git there fails closed.
