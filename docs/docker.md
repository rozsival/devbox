# 🐳 Docker

> Projects that bring their own containers work inside the Devbox by speaking to a **second, rootless Docker daemon
> owned by a dedicated unprivileged host user** — never the host's root daemon, never a nested daemon. This page covers
> the architecture, the host prep script, the publish boundary, path identity, how to reach a service, and how several
> projects and worktrees share ports.

**Related:** [Architecture](architecture.md) · [Installation](installation.md) · [Networking](networking.md) ·
[Security Model](security.md) · [Secrets](secrets.md)

---

## 🗺️ The shape of it

```mermaid
flowchart LR
    subgraph WS["workstation"]
        direction LR
        ROOT["root dockerd (host)<br/>runs the devbox container itself"]
        subgraph BOX["devbox container"]
            CLI["docker CLI + compose<br/>DOCKER_HOST=/run/devbox/docker.sock"]
        end
        RL["rootless dockerd (user dev)<br/>runs the project's containers"]
        ROOT --> BOX
        CLI -- "socket /run/devbox/docker.sock<br/>bind-mounted into the Devbox" --> RL
        RL -- "publish #lt;docker0 gateway#gt;:#lt;port#gt;<br/>the devbox bridge gateway,<br/>alias host.docker.internal" --> BOX
        RL <-. "home /home/dev<br/>the same path on both sides" .-> BOX
    end
```

One command provisions the whole host side, once:

```bash
sudo ./bin/devbox docker setup      # then, as your own user:
./bin/devbox rebuild
```

`sudo ./bin/devbox docker setup --check` reports state, changing nothing. Inside the Devbox, `docker` and
`docker compose` work with no flags, no `sudo`, no socket path to remember.

## 🚫 Why not the two obvious options

| Option                              | What it actually grants                                                       |
| ----------------------------------- | ----------------------------------------------------------------------------- |
| Mount `/var/run/docker.sock`        | Host root. The API can start a container that bind-mounts `/` and adds caps   |
| Nested daemon in the Devbox         | Needs setuid `newuidmap`, which `cap_drop: ALL` + `no-new-privileges` prevent |
| Privileged sidecar `dind`           | Same as the first row, one indirection later                                  |
| **Rootless sibling, dedicated uid** | Only what the `dev` host user can reach: `/home/dev` and world-readable paths |

Worth spelling out the nested case, since "docker-in-docker" usually means exactly that: rootless `dockerd` maps
subordinate ids via setuid helpers `newuidmap`/`newgidmap`, needing `CAP_SETUID` and the ability to gain privileges —
both removed here (rule 4, `AGENTS.md`), not worth restoring for Docker. Sharing the _host's_ rootless daemon leaves the
container's hardening untouched: nothing in `docker-compose.yml` was relaxed.

## 🧰 What the prep script does

| Piece                                                                     | What it does and why                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| ------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `uidmap`, `slirp4netns`                                                   | `newuidmap` maps subordinate ids; without it, one uid only, so privilege-dropping images (postgres, redis, node) can't start                                                                                                                                                                                                                                                                                                                                                  |
| Host user `dev:devbox`, uid 1001                                          | The daemon's authority ceiling: a dedicated account keeps your home, SSH keys and sudo out of reach                                                                                                                                                                                                                                                                                                                                                                           |
| `DenyUsers dev` in `/etc/ssh/sshd_config.d/devbox-docker.conf`            | `dev`'s `~/.ssh` is the bind mount, so the container can give the account a key — and a locked password doesn't stop a key login under `UsePAM yes`. `sshd -t` runs before the file is written and again before the reload: a broken host config, or a drop-in it rejects (then removed), fails the step with sshd's own error and leaves the rest of setup running. Reported if the host's `sshd_config` doesn't include the directory                                       |
| `DEVBOX_DATA_DIR` → `/home/dev`                                           | Path identity ([below](#-path-identity)); refuses mid-run, since it's just a `mv` plus `chown` — nothing recreated or lost                                                                                                                                                                                                                                                                                                                                                    |
| `chown -R dev:devbox /home/dev`                                           | Daemon and container share a uid, so either writes files owned by `dev`                                                                                                                                                                                                                                                                                                                                                                                                       |
| One `ufw` rule                                                            | `allow in on docker0 to <gateway>`: container-to-host traffic traverses `INPUT` (see [Networking](networking.md#why-ufw-cannot-help)), which UFW's default deny would drop — scoped to the one bridge and address the daemon publishes on, narrowed by the boundary table to the daemon's own sockets                                                                                                                                                                         |
| `/etc/tmpfiles.d/devbox-docker.conf`                                      | `/run/devbox` must exist _before_ the daemon starts: rootlesskit copy-ups `/run`, symlinking only what's already there; tmpfiles recreates it on boot                                                                                                                                                                                                                                                                                                                         |
| `loginctl enable-linger dev`                                              | A never-logged-in account gets no systemd user manager, so the daemon couldn't boot or survive. The root-owned manager configuration below (drop-in and wants link) is written before anything can start `user@1001` — linger, or the firewall unit's `Wants=` when its restart pulls the manager in — so a first provisioning's manager starts on `/etc/devbox-docker`, never on the bind mount                                                                              |
| Unit in `/etc/systemd/user`, owned by root                                | `dockerd-rootless-setuptool.sh install` would put it in `~/.config/systemd/user` on the bind mount, letting the container rewrite the daemon's command line; the script runs only for its prerequisite `check`, owning the unit itself. Old unit files in the bind mount are removed as `dev`, never by a root `rm` that would follow a planted symlink                                                                                                                       |
| `user@1001.service` drop-in → `/etc/devbox-docker`                        | dev's user manager reads units, drop-ins, wants links and `environment.d` from `XDG_CONFIG_HOME`/`XDG_DATA_HOME` — by default the bind mount. Pointed at root-owned directories (the wants link starting the daemon included), files the Devbox writes can't change the daemon's flags or add a host service — the manager's own bus is another matter ([below](#the-user-manager-is-not-fenced-off)). Written right after the data dir, before the firewall steps and linger |
| `/etc/nftables.d/devbox-docker.nft` plus `devbox-docker-firewall.service` | The publish boundary and the one around the host's own services, the non-obvious piece ([below](#-where-a-published-port-is-bound))                                                                                                                                                                                                                                                                                                                                           |

Every `docker` call the script makes as `dev` runs with a `DOCKER_CONFIG` outside `/home/dev`, so a `config.json` or CLI
plugin planted in the bind mount is never read or executed on the host.

A re-run restarts `user@1001.service` only when the drop-in changed or the running manager's environment lacks
`XDG_CONFIG_HOME=/etc/devbox-docker/config`; once everything is current it changes nothing. That restart takes the
project daemon and every project container with it: Ubuntu's `TimeoutStopSec=5` for `user@` SIGKILLs a container slower
to stop, and one without a restart policy stays down until `docker compose up -d`.

`./bin/devbox doctor` checks `host.docker.internal` resolves, the boundary service is active with the ruleset and unit
this checkout writes, the daemon's user manager reads the root-owned directories and started after the drop-in last
changed, the host sshd's effective configuration denies `dev`, and Tailscale is 1.98 or later
([below](#2-the-boundary)) — a project port silently exposed on every interface, a daemon configuration the bind mount
controls, or a LocalAPI that relays to the host's own services, gets reported, not discovered.

### The user manager is not fenced off

The drop-in closes the path the Devbox writes directly: files in the bind mount. It doesn't close dev's user manager
itself. A project container can bind-mount `/run/user/1001` — the manager's bus, `systemd/private`,
`systemd/user.control`, `systemd/transient` — and through it change the daemon's environment or start units as `dev` in
the host's network namespace. What bounds such code is the boundary table's output rules for dev's uid and its
subordinate uids ([below](#2-the-boundary)): no host service but systemd-resolved's stub, no Tailnet, and its listening
sockets answer only on loopback and `docker0`. Running the daemon from a root-owned system unit with no user manager would close it;
that isn't applied ([accepted limit 5](security.md#-accepted-limits)).

## 🧱 Where a published port is bound

Two mechanisms — the first is a default, not a boundary.

### 1. The daemon's publish address

`--ip <gateway>` sets the host binding for the _default_ bridge only. A compose project always creates its own
user-defined bridge, which ignores it and publishes on `0.0.0.0`. Measured here: `-p 8098:80` on `bridge` bound
`172.17.0.1:8098`; the same spec on a compose network bound `0.0.0.0:8099`, reachable from the Tailnet _and_ the LAN.
The unit therefore also passes

```
--default-network-opt bridge=com.docker.network.bridge.host_binding_ipv4=<gateway>
```

which applies that option to every bridge network the daemon creates, so `docker ps` honestly shows the gateway address.

### 2. The boundary

That default still loses to an explicit `ports: ['0.0.0.0:8099:80']`, and a network created before the flag keeps its
stored option. Per-project port specs are therefore not a boundary; netfilter enforces one:

```
table inet devbox {
  set lan_ipv6 {
    type ipv6_addr
    flags interval
    auto-merge
    elements = { fc00::/7, fe80::/10 }
  }

  chain input {
    type filter hook input priority filter - 10; policy accept;
    ct state established,related accept
    iifname "lo" accept
    iifname "docker0" socket cgroupv2 level 2 "user.slice/user-1001.slice" accept
    iifname "docker0" drop
    socket cgroupv2 level 2 "user.slice/user-1001.slice" drop
  }

  chain forward {
    type filter hook forward priority filter - 10; policy accept;
    iifname "docker0" ct state new oifname "tailscale0" drop
    iifname "docker0" ct state new ip daddr 100.64.0.0/10 drop
    iifname "docker0" ct state new ip6 daddr fd7a:115c:a1e0::/48 drop
    iifname "docker0" ct state new ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } meta l4proto { tcp, udp } th dport 53 accept
    iifname "docker0" ct state new ip6 daddr @lan_ipv6 meta l4proto { tcp, udp } th dport 53 accept
    iifname "docker0" ct state new ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } drop
    iifname "docker0" ct state new ip6 daddr @lan_ipv6 drop
    iifname "docker0" ip daddr { 224.0.0.0/4, 255.255.255.255 } drop
    iifname "docker0" ip6 daddr ff00::/8 drop
  }

  chain output {
    type filter hook output priority filter - 10; policy accept;
    meta skuid { 1001, 165536-231071 } ct state new ip daddr { 127.0.0.53, 127.0.0.54 } meta l4proto { tcp, udp } th dport 53 accept
    meta skuid { 1001, 165536-231071 } ct state new fib daddr type local drop
    meta skuid { 1001, 165536-231071 } ct state new oifname "tailscale0" drop
    meta skuid { 1001, 165536-231071 } ct state new ip daddr 100.64.0.0/10 drop
    meta skuid { 1001, 165536-231071 } ct state new ip6 daddr fd7a:115c:a1e0::/48 drop
    meta skuid { 1001, 165536-231071 } ct state new ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } meta l4proto { tcp, udp } th dport 53 accept
    meta skuid { 1001, 165536-231071 } ct state new ip6 daddr @lan_ipv6 meta l4proto { tcp, udp } th dport 53 accept
    meta skuid { 1001, 165536-231071 } ct state new ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } drop
    meta skuid { 1001, 165536-231071 } ct state new ip6 daddr @lan_ipv6 drop
    meta skuid { 1001, 165536-231071 } ip daddr { 224.0.0.0/4, 255.255.255.255 } drop
    meta skuid { 1001, 165536-231071 } ip6 daddr ff00::/8 drop
  }
}
```

The conntrack rule isn't decoration. `dockerd-rootless.sh` passes `--detach-netns`: the daemon runs in the _host_
namespace and its containers get the detached one — all but `--network host` ones, which share the host's (below) —
so image-pull and DNS replies also arrive on a socket in that slice. Without `ct state established` the daemon would
have no outbound connectivity. An inbound connection is `ct state new`, so it still meets the drop.

Matching is by the **listening socket's cgroup**, covering every port that daemon will ever publish, at any address,
without knowing port numbers: loopback and the Devbox bridge are accepted, everywhere else dropped — so
`ports: ['5432:5432']` works from the Devbox and host, invisible from Tailnet and LAN, whatever the compose file asks.
Unlike the DNAT case in [Networking](networking.md), these are ordinary host sockets, so `INPUT` genuinely applies.

The same table is the boundary around the host's own services. ufw's rule admits `docker0` to every port on the
gateway and the workstation's sshd listens on all addresses, so from `docker0` only the daemon's sockets are accepted
and the rest is dropped: the Devbox reaches project ports and nothing else on the host. Its project containers would
get there one hop later — they leave through slirp4netns, a `dev` process in the host namespace — hence the output
chain refusing new connections from dev's uid and its subordinate uids to any of the host's addresses, loopback
included. The one exception is systemd-resolved's stub (`127.0.0.53`/`127.0.0.54`, port 53), where the daemon's DNS
goes.

The `meta skuid` set is rendered when the table is written: dev's uid plus every range `/etc/subuid` gives `dev`
(`165536-231071` by default), as listed above. The ranges are what make it a boundary. A project container started with
`--network host` shares the host's network namespace, and its processes run on the host as dev's subordinate uids —
container root as `dev` itself, container uid N ≥ 1 as host uid 165536 + N − 1 — so `docker run --network host -u 1000`
would otherwise reach the host's sshd, every loopback-only service and the Tailnet. Such a container meets these rules
like any other `dev` process: no host service but the resolver stub, no Tailnet. So does code running as `dev` in the
host namespace, which a container can start through dev's user manager ([above](#the-user-manager-is-not-fenced-off)).
Ports the host's root daemon publishes are closed to both the Devbox and project containers as well: Docker's DNAT
rewrites them to RFC 1918 container addresses (`172.17-31.x`, `192.168.x`) before `forward` and `output` run, where the
private-range drop catches them (`DEVBOX_LAN_ALLOW` cannot target ephemeral container IPs; services the Devbox should
reach belong behind their own Tailscale sidecar and `DEVBOX_TAILNET_ALLOW`).

And it keeps both off the Tailnet overlay and the local network. Peers reach the Devbox — its sshd is published on the
Tailscale address — but nothing in it needs to reach a peer or a LAN host (router, NAS, IoT devices, or a Tailnet peer
at its LAN address), and a forwarded agent plus a peer's sshd is a way off this machine. So no new connection leaves
`docker0`, or leaves as dev's uid or a subordinate uid, through `tailscale0` or towards a Tailscale (`100.64.0.0/10`,
`fd7a:115c:a1e0::/48`), private/link-local (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `169.254.0.0/16`,
`fc00::/7`, `fe80::/10`) or on-link global IPv6 address, and multicast/broadcast discovery (`224.0.0.0/4`,
`255.255.255.255`, `ff00::/8` — mDNS, SSDP, `ff02::1`) is dropped unconditionally (without `ct state new`, since
conntrack may leave multicast untracked); replies to your inbound unicast sessions are established and pass. On a
dual-stack LAN, `docker setup` appends any connected on-link global IPv6 prefixes from `ip -6 route show` (e.g. an
ISP-delegated `/64`) into the `lan_ipv6` set with `auto-merge` — if that prefix later rotates, `./bin/devbox doctor
host` flags the drift until `sudo ./bin/devbox docker setup` runs again. DNS (TCP/UDP port 53) to LAN ranges stays open
in both chains so the Devbox — and hosts without `systemd-resolved` — keep using the LAN resolver; the Tailnet drops run
ahead of that accept so neither IPv4 (`100.100.100.100`) nor IPv6 (`fd7a:115c:a1e0::53`, inside `fc00::/7`) MagicDNS
slips through, and in `output` `fib daddr type local drop` stays ahead of it so host-local services remain closed beyond
the `127.0.0.53`/`127.0.0.54` stub. The address rules also cover `tailscaled` being down, when the host's Tailscale
address stops being local and a packet to it would follow the default route out to the ISP.

Two `.env` allowlists open individual TCP services to the Devbox container alone:

- **`DEVBOX_TAILNET_ALLOW`**: space-separated `<peer>:<port>` entries, each a Tailnet service the Devbox container
  itself may open — the LLM stack behind its own Tailscale sidecar, say (`panther-minor:8000 panther-minor:8001`).
  `docker setup` resolves each peer with `tailscale ip -4` and puts one accept per entry ahead of the Tailnet drops in
  `forward`, TCP to that address and port only:

```
    iifname "docker0" ct state new ip daddr 100.80.134.108 tcp dport 8000 accept
```

- **`DEVBOX_LAN_ALLOW`**: optional space-separated literal `<ipv4>:<port>` entries in the blocked private/link-local
  IPv4 ranges (e.g. `192.168.1.50:8080`), accepted after the Tailnet drops (so they never bypass `tailscale0`) and ahead
  of the LAN drops in `forward`, TCP to that address and port only.

The output chain gets no exception for either allowlist, so project containers and dev's uids stay off the Tailnet and
the LAN (beyond DNS port 53). Tailnet addresses are fixed when the table is written: a peer that moves keeps its old
address in the table until `sudo ./bin/devbox docker setup` runs again, and `./bin/devbox doctor host` reports the stale
ruleset — and any `DEVBOX_TAILNET_ALLOW` or `DEVBOX_LAN_ALLOW` entry it cannot parse or resolve — meanwhile. A Tailnet
connection leaves masqueraded as the workstation, so the Tailnet policy sees the workstation's node and must grant it
the port.

For `DEVBOX_TAILNET_ALLOW`, the address alone isn't enough: the Devbox resolves names through the LAN's DNS, never
MagicDNS (`100.100.100.100` is in the range the forward chain drops), and a `ts.net` name's public record points at
Tailscale's own servers — so `https://panther-minor.<tailnet>.ts.net:8000`, the name on the peer's certificate, would
hang. `docker setup` therefore also writes `docker-compose.tailnet.yml`: an `extra_hosts` entry for every peer given by
name, as written and, for a bare name, under the tailnet's MagicDNS suffix, from the same resolution as the table. Every
`bin/devbox` command loads the file (a bare `docker compose` doesn't); `./bin/devbox start` recreates the Devbox with
it, and `doctor host` checks each name resolves to its address inside the container. Like `.env`, it's host state:
gitignored, and `deploy` never touches it.

These rules stop direct connections over the overlay, to private/link-local LAN ranges, to connected on-link global IPv6
prefixes and to multicast/broadcast discovery, nothing more. A peer with a public address (or a routed global IPv6 LAN
subnet on another VLAN, or a freshly rotated ISP prefix before `docker setup` re-runs) stays reachable like the rest of
the public internet. And `tailscaled`'s LocalAPI socket,
`/run/tailscale/tailscaled.sock`, is world-accessible (`0666`): its `dial` endpoint has `tailscaled`, as root, open a
connection for any local caller, and a project container can bind-mount any host path `dev` reaches — so it can relay to
the Tailnet through it. Since 1.98 `tailscaled` relays only Tailnet routes, answering any other address with Dial-Self;
before 1.98 it dialled any address, the host's sshd and loopback services included, past every uid rule above — so
`./bin/devbox doctor host` fails below 1.98. Both are accepted limits ([Security Model](security.md#-accepted-limits)).

> [!WARNING]
> An **exit node** on the workstation leaves the Devbox and the project daemon without internet: with one set, every
> outbound packet leaves through `tailscale0`, and the `oifname "tailscale0"` rules drop it.

It lives in its own `inet` table at lower priority than ufw's chains, so neither touches the other's rules; ufw still
needs its allow rule, since a packet accepted in one table isn't exempt from later ones.

> [!IMPORTANT]
> nft resolves that cgroup path to an id **when the table loads**, so the slice must already exist and the id goes stale
> if it's ever recreated. The unit is therefore pulled in by, ordered after and `PartOf=` `user@1001.service` — the
> lingering user manager that owns the slice — rather than merely after ufw, which at boot lost the race and left the
> boundary down.

It is also ordered **before** the host's `docker.service`, which starts the Devbox container: at boot the root daemon
used to restore the Devbox while the table was still loading. That costs the root daemon about 0.1 s — the user manager
reports ready before its own units run. And the unit has no `ExecStop`: stopping it leaves the table loaded, and a
restart's `nft -f` replaces it atomically. Deleting it on stop opened a gap on every restart — including the one
`PartOf=` triggers when `docker setup` restarts the user manager — while the Devbox was running. Removing the boundary
therefore takes both: `sudo systemctl disable --now devbox-docker-firewall && sudo nft delete table inet devbox`.

The Devbox deliberately sits on the _default_ bridge (`network_mode: bridge`): `docker0` exists whenever the host
daemon does, while a compose-managed bridge is removed by `docker compose down` (`./bin/devbox stop`) and recreated with a new address — both
the publish address and the boundary table's interface are keyed to it.

## 📁 Path identity

The daemon resolves bind-mount sources **on the host**. A compose file saying

```yaml
volumes:
  - ./data:/var/lib/postgresql/data
```

sends the container's path (`/home/dev/projects/app/data`) to the daemon, which opens it as a host path — working only
because the bind mount sits at `/home/dev` on the host too, hence `DEVBOX_DATA_DIR=/home/dev` and the uid switch to
`dev`.

> [!IMPORTANT]
> Keep projects under `/home/dev`: a bind mount from `/tmp` or `/opt` resolves against the host's own version of that
> path.

Ownership follows suit: the rootless daemon maps container `root` to uid 1001 (`dev` inside the container), so files a
container writes into a bind mount are yours. A container dropping to its own unprivileged user (postgres runs as
uid 999) writes files owned by a subordinate id, unreadable by `dev` — normal rootless behaviour.

> [!TIP]
> Keep database data directories in **named volumes**, inside the daemon's own storage, avoiding this.

## 🌐 Reaching a service

Three ways, in order of preference:

| #   | Route                                           | How                                                                                                                                                                                                                                                                                                                       |
| --- | ----------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1   | From another container in the same stack        | Unchanged: compose networks and service DNS work as on a laptop; `postgres:5432` resolves                                                                                                                                                                                                                                 |
| 2   | Via `host.docker.internal`, from a Devbox shell | Every port published _on the gateway_ (a `ports:` entry with no explicit host address) is reachable there: the name resolves to the Devbox bridge gateway, the boundary table's one admitted interface. An entry naming `127.0.0.1` isn't — see [A compose file that binds 127.0.0.1](#-a-compose-file-that-binds-127001) |
| 3   | Via `localhost`, from a Devbox shell            | Automatic: `devbox-ports` forwards `127.0.0.1:<port>` to `host.docker.internal:<port>` for every gateway-published port, one `socat` per port, and its watcher keeps that set current. A loopback-bound publish is skipped with a warning naming the container, since a forward there relays to nothing                   |

That last one exists so a project whose `.env` says `postgres://localhost:5432` needs no devbox-specific edit. Each
forward is a detached `socat` bound to the port, not the container: it outlives its shell and every
`docker compose restart`, and stops only when nothing publishes its port any more, or with the Devbox itself.

### The `devbox-ports` watcher

`container/entrypoint.sh` starts `devbox-ports watch --detach` on every container start, so nobody runs `devbox-ports`
by hand. The watcher follows the project daemon's container `start` and `die` events and re-syncs after each burst:

- **Debounced:** a sync waits for 2 quiet seconds after the last event, never more than 10 in all, so a
  `docker compose up` of ten services is one sync, not ten
- **Adds and prunes:** it forwards every newly published port and stops the forward of a port nothing publishes any
  more, so the hashed ports of removed worktrees ([below](#-several-projects-and-worktrees)) don't pile up. A forward
  only ever relays to the same `host.docker.internal:<port>`, so another stack publishing that port later reuses it.
  Pruning trusts only a complete listing: if `docker ps` or `docker inspect` fails mid-way, as during a daemon restart,
  that sync adds forwards but stops none
- **Reconnects:** the daemon may start after the Devbox or restart on its own; the watcher retries with a backoff of up
  to a minute and syncs on every connect, which is also what restores the forwards a rebuild dropped. It re-syncs every
  5 minutes when idle, re-creating a forward that died
- **One per container:** a lock in the state directory (`/tmp/devbox-ports`) keeps a second watcher from starting, and
  a sync lock keeps a manual `devbox-ports` and the watcher from both starting a `socat` for one port
- **`[::1]` too:** where the container has `::1`, each forward also listens on `[::1]:<port>`, best-effort, since some
  clients resolve `localhost` to `::1` first and never try `127.0.0.1`; where it has none, that listener is skipped

```bash
devbox-ports status         # live forwards, and whether the watcher runs
devbox-ports                # sync once, now (the watcher makes this a nudge, never a need)
devbox-ports stop           # stop the watcher and every forward
devbox-ports watch --detach # start the watcher again; a no-op while one runs
```

Its log, changes only, is `/tmp/devbox-ports/watch.log`. `./bin/devbox doctor` warns when the watcher isn't running.

From the laptop, tunnel as usual: `ssh -N -L 5432:localhost:5432 devbox &` reaches a mirrored port, and
`ssh -N -L 5432:host.docker.internal:5432 devbox &` reaches one without the mirror.

## 📍 A compose file that binds 127.0.0.1

A project publishing with an explicit loopback prefix — `'127.0.0.1:5432:5432'`, common and correct on a laptop — is
**unreachable from the Devbox**: the daemon is a sibling, so that's the _host's_ loopback, with no Devbox route to it.
Neither `host.docker.internal` nor `devbox-ports` can see the port, since nothing published on the bridge gateway.

Make the address a variable in the project's compose file, defaulting to today's behaviour:

```yaml
ports:
  - '${DOCKER_BIND_IP:-127.0.0.1}:${POSTGRES_PORT:-5432}:5432'
```

Then set `DOCKER_BIND_IP=172.17.0.1` in that project's Devbox `.env` — the gateway address, printed by
`./bin/devbox doctor` and resolved by `host.docker.internal`. Laptops leave it unset, unaffected. This bind is safe: the
boundary table drops connections to a published port from every interface except `lo` and `docker0`, including ports
published to `0.0.0.0` (see [Where a published port is bound](#-where-a-published-port-is-bound)).

`<org>/<repo>` needs exactly this; the watcher mirrors its ports onto `localhost` a couple of seconds after they appear:

```bash
cd ~/projects/work/<repo>
echo 'DOCKER_BIND_IP=172.17.0.1' >>.env
pnpm run docker:start
pnpm dev                # apps on localhost:3000/4000-4002, natively in the box
```

The apps' own `localhost` URLs (`NEXT_PUBLIC_GATEWAY_URL`, `CORS_ORIGINS`, `AGENT_UPSTREAMS`, `AUTH_URL`) need no
change, since those processes run in the Devbox and its loopback is theirs. Renaming the two container-facing values to
`host.docker.internal` instead of mirroring works for Postgres but breaks Langfuse: compose feeds `LANGFUSE_BASE_URL` to
`NEXTAUTH_URL`, which must match the operator's browser address over the tunnel.

> [!WARNING]
> Leave it `localhost:3001` and mirror; a wrong value fails silently, since OTel's span processor drops spans instead of
> raising.

`.env.local` holds vault-injected credentials and can't be generated in the Devbox, which ships no `op` by design (see
[Secrets](secrets.md)). Generate it on the laptop with `pnpm run env:inject`, copy it in once — `.worktreeinclude`
carries it into every `wt` worktree.

## 🔀 Several projects and worktrees

Agents work one per worktree, often in several projects at once, and every stack wants the same `localhost:5432`. The
convention: **ports belong to the worktree, not the project**. The watcher mirrors whatever comes out of it, so nothing
below needs a Devbox-specific step.

### 1. Hashed, salted ports per worktree

A worktrunk `pre-start` hook writes a per-worktree env file, and compose and the app both read it:

```toml
# .config/wt.toml
[[pre-start]]
ports = '''
cat >.env.worktree <<EOF
COMPOSE_PROJECT_NAME={{ repo }}-{{ branch | sanitize }}
POSTGRES_PORT={{ (repo ~ '-db-' ~ branch) | hash_port }}
APP_PORT={{ (repo ~ '-app-' ~ branch) | hash_port }}
DATABASE_URL=postgres://postgres:postgres@localhost:{{ (repo ~ '-db-' ~ branch) | hash_port }}/app
EOF
'''

[[pre-start]]
port-check = '''
for var in POSTGRES_PORT APP_PORT; do
  port=$(sed -n "s/^$var=//p" .env.worktree)
  if bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$1"' _ "$port" 2>/dev/null; then
    echo "$var=$port is already taken on localhost: another worktree's stack, or a hash collision." >&2
    echo "Stop that stack or edit .env.worktree by hand; nothing picks another port for you." >&2
    exit 1
  fi
done
'''
```

```yaml
# compose.yaml
services:
  postgres:
    ports:
      - '${DOCKER_BIND_IP:-127.0.0.1}:${POSTGRES_PORT:-5432}:5432'
```

```bash
docker compose --env-file .env --env-file .env.worktree up -d   # an explicit --env-file replaces the implicit .env
```

- **Salted:** `hash_port` maps a string to 10000–19999. `branch | hash_port` alone gives every repository's `main` the
  same port, and every service in a worktree the same one; `repo ~ '-db-' ~ branch` differs per repository, service and
  branch
- **Deterministic:** an agent recomputes a port with `wt step eval "{{ (repo ~ '-db-' ~ branch) | hash_port }}"`, or
  reads `.env.worktree`, which wins when someone edited it by hand
- **`COMPOSE_PROJECT_NAME`** keeps containers, networks and volumes apart per worktree. Compose accepts only lowercase
  letters, digits, `-` and `_`: with uppercase or dots in branch names, append `| lower | replace('.', '-')`
- **Collisions fail loudly:** the check probes `localhost`, where the Devbox shows every published port (through the
  watcher) and every native listener, as Docker Desktop does on a laptop. It never re-picks a port. It sees only what
  listens when it runs; a stack started later on the same port fails just as loudly, at `docker compose up` ("port is
  already allocated"). Hooks run under `sh` (`dash` in the Devbox), hence `bash -c` for `/dev/tcp`
- **Once per worktree:** `pre-start` runs when the worktree is created and aborts the creation when it fails. For an
  existing worktree, or after changing the hook, run `wt hook pre-start ports port-check` with that worktree's stack
  stopped, since the probe can't tell its own ports from another's. Gitignore `.env.worktree`

### 2. Tests publish no fixed port

```yaml
services:
  postgres:
    ports: ['5432'] # the daemon picks a free host port
```

```bash
docker compose port postgres 5432   # 172.17.0.1:32791 - connect to this address
```

Two test runs never collide. Connect to the address `docker compose port` prints, the gateway in the Devbox, reachable
at once; the watcher mirrors the port onto `localhost` too, but a couple of seconds later, so a test must not wait for
it. Testcontainers maps random ports the same way.

### 3. Service-to-service stays on the compose network

`app` reaches `postgres:5432` over the project's own network, whatever port is published. Only what a person or a
native Devbox process must reach gets a published, hashed port.

### 4. A lease for ports that can't move

A project with `localhost:5432` baked in too widely to parameterise runs one stack at a time. Its `pre-start` refuses
while the canonical ports are taken:

```toml
# .config/wt.toml
[pre-start]
lease = '''
# This worktree's own stack already holds the lease.
[ -z "$(docker compose ps -q 2>/dev/null)" ] || exit 0
for port in 5432 3000; do
  if bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$1"' _ "$port" 2>/dev/null; then
    echo "localhost:$port is taken: this project runs one stack at a time." >&2
    echo "Stop the stack holding it (docker ps names it), then re-run: wt hook pre-start lease" >&2
    exit 1
  fi
done
'''
```

That refuses creating the worktree at all while another stack runs. To create worktrees freely and check only when a
stack starts, run the same hook in front of the project's start script (`wt hook pre-start lease && docker compose
up -d`).

## 🏗️ Building images

`docker build` and `docker compose build` work; `buildx` ships as a CLI plugin. Builds run on the rootless daemon with
the kernel's unprivileged overlayfs — no `--privileged` step, no `fuse-overlayfs` dependency. The image cache lives in
`/home/dev/.local/share/docker`, on the bind mount, surviving rebuilds and counting against host disk like any project
file.

## 📌 Versions

| Piece          | Pin                                    | Where                        |
| -------------- | -------------------------------------- | ---------------------------- |
| Docker CLI     | `DOCKER_CLI_VERSION` (signed apt repo) | `Dockerfile`                 |
| Compose plugin | `DOCKER_COMPOSE_VERSION` (+ checksum)  | `Dockerfile`                 |
| Buildx plugin  | `DOCKER_BUILDX_VERSION` (+ checksum)   | `Dockerfile`                 |
| Daemon         | The host's `docker-ce`                 | `apt-get` on the workstation |

> [!NOTE]
> Keep `DOCKER_CLI_VERSION` equal to the host daemon's (`docker version` on the host). An older CLI is fine; compose
> refuses an API newer than the server.

---

## ❓ FAQ

### Is this "docker-in-docker"?

No: docker _beside_ docker, a sibling daemon reached over a socket. True nesting needs the container to create user
namespaces with setuid helpers, ruled out by `cap_drop: ALL` and `no-new-privileges`.

### Does the container now have host root?

No — the socket belongs to `dev`: no password, no sudo, no files outside `/home/dev`, and no host login — its
`~/.ssh` is the bind mount, writable from the container, so `docker setup` denies the account in the host's sshd. A
container started through it can bind-mount host paths but reads only world-readable ones, writing only what `dev`
owns. The host's root daemon isn't exposed.

### Why a separate user instead of my own account?

The daemon's user _is_ the authority ceiling: running it as the deploying user would let anything with the socket mount
`/home/<you>/.ssh` as that uid, reading the host's private keys.

### Can an agent in the Devbox stop the Devbox container?

No — it runs on the host's root daemon, unreachable from the container. It can stop and start project containers —
that's the point.

### Do project ports end up on the Tailnet?

No, by two independent mechanisms: the daemon publishes on the bridge gateway by default (`--default-network-opt`, so
`docker ps` shows `172.17.0.1:5432`), and `devbox-docker-firewall` drops input to those sockets outside loopback and the
bridge, even when a port spec overrides the default. `./bin/devbox doctor` fails if the boundary service is inactive or
stale, or the address drifted.

### Can the Devbox reach the workstation's own services?

No — only the project daemon's published ports. `devbox-docker-firewall` drops everything else `docker0` sends the
host, the workstation's sshd included, and stops project containers — `--network host` ones too — or anything running
as `dev` on the host getting there through slirp4netns or loopback: dev's uid and its subordinate uids reach no host
address but systemd-resolved's DNS stub. All three checks should come back empty:

```bash
ssh devbox 'timeout 3 bash -c "</dev/tcp/host.docker.internal/2222" && echo reachable'
ssh devbox 'docker run --rm alpine:3 nc -w 3 <workstation-lan-ip> 2222 </dev/null'
ssh devbox 'docker run --rm --network host -u 1000 alpine:3 nc -w 3 127.0.0.1 2222 </dev/null'
```

### Can the Devbox reach other machines on my Tailnet or LAN?

Not directly — it is reachable _from_ the Tailnet, and `devbox-docker-firewall` drops every new connection from
`docker0`, or from dev's uid or its subordinate uids, through `tailscale0`, to a Tailscale address, to a
private/link-local LAN range (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `169.254.0.0/16`, `fc00::/7`,
`fe80::/10`), to connected on-link global IPv6 prefixes, or to multicast/broadcast (`224.0.0.0/4`, `255.255.255.255`,
`ff00::/8`), except DNS (port 53) to LAN resolvers and the TCP services `.env`'s `DEVBOX_TAILNET_ALLOW` /
`DEVBOX_LAN_ALLOW` open to the Devbox container alone. Ports the host's root daemon publishes are closed to both as
well, since Docker DNATs them to RFC 1918 container addresses before `forward` and `output` run. All three checks
should come back empty (a peer's Tailscale IP from `tailscale status`, and a LAN host such as your router):

```bash
ssh devbox 'timeout 3 bash -c "</dev/tcp/<peer-tailscale-ip>/22" && echo reachable'
ssh devbox 'timeout 3 bash -c "</dev/tcp/<lan-router-ip>/80" && echo reachable'
ssh devbox 'docker run --rm alpine:3 ping -c1 -W2 <peer-tailscale-ip> >/dev/null 2>&1 && echo reachable'
```

Two routes stay open, both accepted limits ([Security Model](security.md#-accepted-limits)): a peer's public address,
reachable like the rest of the public internet, and `tailscaled`'s world-accessible LocalAPI socket, whose `dial`
endpoint a project container bind-mounting `/run/tailscale` can use to relay to any peer (Tailscale 1.98 or later, which
`doctor host` requires, relays nothing else).

### Why does `doctor` say `devbox-docker-firewall is inactive` after a reboot?

`systemctl status devbox-docker-firewall` showing `cgroupv2 path fails: No such file or directory` is the unit loading
before `user-1001.slice` existed — a unit written by an older `devbox docker setup`. Re-run
`sudo ./bin/devbox docker setup`: it rewrites the unit with the ordering above and restarts it.

### Why does `docker pull` hang, then fail with an i/o timeout?

Almost certainly the boundary table dropping the daemon's _reply_ traffic — check `/etc/nftables.d/devbox-docker.nft`
still carries `ct state established,related accept`, and the running table matches the file
(`sudo nft list table inet devbox`). The error names whichever address Go dialled last, looking like an IPv6 problem; it
isn't.

### Why does `docker` say "Cannot connect to the Docker daemon"?

The daemon is down or unprovisioned. On the host: `sudo ./bin/devbox docker setup --check`, then
`systemctl --user --machine=dev@.host status docker` for its log.

### Where does the project daemon's `daemon.json` go?

`/etc/devbox-docker/config/docker/daemon.json`, written as root, then
`sudo systemctl --user --machine=dev@.host restart docker`. `~/.config/docker/daemon.json` is ignored on purpose:
anything in the Devbox can write the bind mount, and a daemon configuration it controls could turn off the boundaries
this page describes. Same for units and `environment.d`: dev's user manager reads them from `/etc/devbox-docker`. That
closes the files, not the manager's bus — see [The user manager is not fenced off](#the-user-manager-is-not-fenced-off).

### What if a service is running but nothing in the Devbox can reach its port?

Run `devbox-ports`: it names the case. A `[WARN]` means the compose file binds the _host's_ loopback, unreachable
here — parameterise the address and set `DOCKER_BIND_IP` (see
[A compose file that binds 127.0.0.1](#-a-compose-file-that-binds-127001)). An `[OK]` means the port's on the gateway
and mirrored, so `localhost:<port>` works; `docker port <container>` shows the same directly. If ports keep going
missing, `devbox-ports status` says whether the watcher runs, and `/tmp/devbox-ports/watch.log` what it did.

### Do I still run `devbox-ports` after `docker compose up`?

No. The watcher mirrors new ports a couple of seconds after the containers start, and restores every forward after a
rebuild. A manual `devbox-ports` only forces a sync now.

### Why did a `localhost` forward disappear?

Nothing published its port any more — the stack stopped, or the worktree that hashed it was removed — so the watcher
pruned it. It comes back with the next stack publishing that port. `devbox-ports stop` also removes them all, and stops
the watcher until `devbox-ports watch --detach`.

### Two worktrees hashed to the same port: now what?

The `port-check` hook refuses to create the second worktree ([above](#1-hashed-salted-ports-per-worktree)). Stop the
other stack, or set a different port in the new worktree's `.env.worktree` by hand; nothing picks one silently, since a
port an agent can't predict is worse than a loud failure.

### Why does `curl localhost:<port>` work but Node gets `ECONNREFUSED ::1`?

Node, and some other clients, resolve `localhost` to `::1` first. The watcher also listens on `[::1]:<port>` where the
container has `::1` (`devbox-ports status` prints `also [::1]`); where it has none, use `127.0.0.1:<port>` in the URL.

### Why is a bind mount empty inside a project container?

Path identity was broken — either the project lives outside `/home/dev`, or `DEVBOX_DATA_DIR` isn't `/home/dev`.
`sudo ./bin/devbox docker setup --check` reports the second case.

### Does a redeploy wipe images and volumes?

No — they live under `/home/dev/.local/share/docker` on the bind mount, which `devbox deploy` never touches and
`rebuild` never deletes. Removing them is `docker system prune`, by hand.

### Can I use the host's root daemon for something else?

It still runs the Devbox container itself, and it's yours over `ssh <workstation>`. Nothing inside the Devbox can reach
it. Give anything else you run on it its own network, as a compose project's default network does: a container it puts
on the default bridge (`docker0`) shares the Devbox's boundary — no host services, no Tailnet.
