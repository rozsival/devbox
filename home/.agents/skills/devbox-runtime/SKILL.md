---
name: devbox-runtime
description: How to work in the machine this agent session runs on - the Devbox container (remote, unprivileged Ubuntu sandbox) or the user's macOS laptop - and how the two relate. Use it whenever DEVBOX_ENV matters to a decision - installing a tool, running Docker or a dev server, giving the user a URL or port, a path that may only exist on the other machine, a git or gh authentication failure (a 403 "Resource not accessible by personal access token", "Could not resolve to a Repository"), calling git, gh or the GitHub API from a script, an eval/REPL kernel or another language, a commit with the wrong author, a secret or vault-rendered file that is missing - and whenever you catch yourself assuming root, sudo, the user's own credentials or the other machine's files.
---

# Working in the Devbox and on the laptop

`DEVBOX_ENV` (set by the `omp`/`claude`/`codex` launcher, or on the laptop by the Claude desktop app's `SessionStart` hook) says
where this session runs: `devbox` or `laptop`. Your context already holds a short summary for this machine. This skill
covers what to do about it.

```
laptop (macOS)                         workstation (Ubuntu host)            container "devbox"
the user, 1Password, ssh client    --ssh over Tailscale-->  BIND_ADDR:2223  -->  sshd as dev, agents, /home/dev
                                                            rootless dockerd (uid 1001)  <--socket--  docker CLI
```

The laptop's `~/projects` and the Devbox's `/home/dev/projects` are different trees. Nothing syncs them except git.

## On the Devbox

### A tool is missing

1. Check the PATH a login shell sees: `bash -lc 'command -v <tool>'`. Pinned tools live in `/usr/local/bin`; nvm,
   rustup and Ruby live under `/opt`.
2. Per-user installs work and survive rebuilds when they land under `/home/dev`:
   - `npm i -g --prefix ~/.local <pkg>`; never export `NPM_CONFIG_PREFIX`, because nvm refuses to activate with it set
   - `cargo install --root ~/.local <crate>`; bare `cargo install` writes to `CARGO_HOME=/opt/cargo`, which is lost
     whenever the container is recreated
   - `gem install --user-install <gem>`
   - `pipx` or `uv tool` when they exist, or a project-local virtualenv
3. A system package (`apt-get`) needs root, and there is none. Don't look for one: no `sudo`, no setuid helpers, and
   `docker run -v /:/host` reaches only a rootless daemon that has no host root. Propose the change instead: an
   `apt-get install` line or a pinned `ARG <TOOL>_VERSION` block in the Devbox repo's `Dockerfile`, followed by
   `./bin/devbox rebuild` on the workstation, which the user runs.

### Docker

- `docker` and `docker compose` reach a sibling rootless daemon through `/run/devbox/docker.sock`. It is not
  Docker-in-Docker and not the host's daemon.
- **Path identity:** the daemon resolves bind-mount sources on the host, where `/home/dev` is the same path. Mounts from
  `/tmp`, `/opt` or anywhere outside `/home/dev` silently resolve to the host's own directories.
- Files a container writes as its own unprivileged user (postgres as uid 999) come out owned by a subordinate uid that
  `dev` can't read. Prefer named volumes for database data.
- **Reaching a published port:** from this shell, `localhost:<port>` works a couple of seconds after the container
  starts: a watcher mirrors every published port there (`devbox-ports status` lists them and says whether it runs;
  `devbox-ports watch --detach` restarts it). `host.docker.internal:<port>` works at once. In a test, read the port
  from `docker compose port <service> <port>` and connect to the address it prints.
- **Several worktrees or projects:** ports belong to the worktree. Where the project's worktrunk `pre-start` hook writes
  `.env.worktree` (`COMPOSE_PROJECT_NAME` and hashed ports), read the ports from it rather than assuming `5432`, and pass
  it to compose (`--env-file .env --env-file .env.worktree`). A port that collides fails loudly: stop the other stack or
  tell the user, never pick another port yourself.
- **`127.0.0.1:<port>:<port>` in a compose file** binds the host's loopback, which nothing here can reach. Make the
  address a variable (`${DOCKER_BIND_IP:-127.0.0.1}`) and set `DOCKER_BIND_IP=172.17.0.1` in the project's Devbox
  `.env`; laptops leave it unset.
- `--network host` shares the **workstation's** network namespace, not this container's: its `localhost` is the
  workstation's, and what it listens on does not appear on this container's `localhost`. The firewall still keeps its
  processes off the workstation's own services and the Tailnet. `--privileged` is privileged only inside the rootless
  daemon's user namespace, never host root.

### Dev servers and URLs

The user's browser is on the laptop. A server listening here on `localhost:<port>` reaches them only through a
tunnel they run on the laptop:

```bash
ssh -N -L <port>:localhost:<port> devbox                # a port in the devbox, or one devbox-ports mirrors
ssh -N -L <port>:host.docker.internal:<port> devbox     # a project-container port without the mirror
```

Give the user that command with the URL. Never tell them to open `http://<workstation>:<port>`: nothing is published
beyond SSH. For your own browser checks, `agent-browser` runs a headless Chrome inside the Devbox, if it was installed
with `./bin/devbox skills`.

### Secrets

- Every shell sources `~/.config/devbox/secrets.env` and then unsets the per-identity `GH_TOKEN_<SLUG>` PATs and the
  `MCP_TOKEN_<NAME>` MCP server tokens again (`devbox-gh-token` and `mcp-token` read those from the file), which leaves
  any model API keys in the environment. An MCP server entry gets its `Authorization` header from
  `~/.local/bin/mcp-token`, never from a token written into the agent's config. Run it yourself only as
  `mcp-token --check <name>`: without `--check` it prints the token, which then sits in your transcript.
- There is no `op` (1Password) and no `gcloud`. A vault-rendered file such as `.env.local` from `op inject` or
  `pnpm run env:inject` is generated on the laptop and copied in by the user. Ask for it; don't stub the values.

### Persistence

`/home/dev` is a host bind mount and survives everything. `/tmp` is a tmpfs mounted `noexec`, gone on every container
restart: `chmod +x /tmp/x && /tmp/x` fails with "Permission denied", so run `bash /tmp/x` or use `mktemp -d -p "$HOME"`
(and clean it up). Anything installed outside `/home/dev` is lost on a rebuild. Background processes die with the
container. herdr restores the pane layout, not the processes.

## On the laptop

- macOS with a BSD userland: `sed -i ''`, `stat -f`, `date -j`, and no `grep -P` or `readlink -f` on old systems.
  Check `command -v gsed gstat` before assuming GNU behaviour.
- This is the user's own machine. Their SSH keys sit in 1Password, their `gh` OAuth login sits in the keychain, and
  their dotfiles are live. The launcher hides all of that from this session on purpose. The guardrail denies
  `security find-*-password`, `gh auth token` and absolute-path `gh`, and `op` prompts. Don't route around them.
- **Reaching the devbox:** `ssh devbox '<cmd>'` works but makes 1Password prompt the user for approval. Use it only
  when they ask for something to happen on the Devbox, and remember the paths there differ.
- Agent git and `gh` behave exactly as on the Devbox (next section).

## Git and GitHub (both machines)

- The launcher sets `GIT_CONFIG_GLOBAL` to a read-only agent gitconfig. Remotes are rewritten to HTTPS and answered by
  `devbox-git-credential` with the repository's GitHub App installation token, or a read-only PAT where no App is
  installed. Commits carry the identity's bot author and are unsigned. That is intended; never set `user.name` or
  `user.email` and never `git config --global`.
- Remotes may be SSH URLs (the user's own clones): the agent gitconfig rewrites the covered hosts to HTTPS, so leave
  every remote URL alone. Only a remote the rewrite does not cover reaches ssh, and that fails with a one-line
  explanation from `devbox-git-no-ssh`. That is the fence working, not a bug to work around.
- **`gh` only through the shim, only from the shell.** `gh` on the session's PATH is
  `~/.local/libexec/devbox-agent/gh`, a shim that mints the token on every call: the identity's App token for a command
  about one repository, its read-only PAT otherwise. Nothing exports a token, so a `gh` that skips the shim has none and
  fails, or on the laptop acts as the user. Run it as a plain `gh …` command in the shell, never:
  - from a script or another language (Python `subprocess`, Node `child_process`, a Makefile) that resolves `gh`
    itself, passes its own `env`, or runs a path such as `/usr/bin/gh` or `/opt/homebrew/bin/gh`
  - with `GH_TOKEN`, `GITHUB_TOKEN` or `GH_CONFIG_DIR` set or cleared by hand, or after `gh auth login`
  - as a GitHub REST or GraphQL call with a token you fetched yourself

  When a script needs GitHub data, run `gh` (`gh api …`, `gh pr view --json …`) in the shell and give the script its
  output. If `gh` fails with no token, stop and report the error; `command -v gh` should print the shim's path. Don't
  route around it.

- **The fence is the environment, not the PATH.** Finding the shim proves nothing: what makes git and `gh` act as the
  bot are the launcher's exports (`GIT_CONFIG_GLOBAL`, `GH_CONFIG_DIR`, …). A tool may start a child with a filtered
  environment - OMP's Python eval kernel keeps `PATH` and drops them all - and there git would read the user's
  `~/.gitconfig` and `gh` would get the PAT. The `git` shim in `devbox-agent/fenced` and the `gh` shim restore the
  fence in such a child, but run git and `gh` from the shell tool anyway, and in a child check
  `echo "${GIT_CONFIG_GLOBAL:-unset}"` before trusting the result.
- **Diagnosing a 403 or a missing repo:** in an agent session, `Resource not accessible by personal access token` or
  `Could not resolve to a Repository` means the call ran on the read-only PAT, almost always because it ran outside the
  fence (above). Re-run it as a plain shell command and check `devbox-git-credential explain <owner>/<repo>`, which
  names the identity and whether an App or the PAT answers, before you conclude that a permission is missing. A
  read-only PAT can't push: the identity needs its App installed on that repository. Tell the user; don't swap
  credentials.
- **Where App tokens come from:** on the Devbox the App private keys are not in the container; a token broker on the
  workstation mints each token (`devbox-git-credential status` shows which identities it serves). A git or `gh` error
  naming the token broker (socket missing, no answer) is the host's: report it to the user, who fixes it there with
  `sudo ./bin/devbox broker setup`. Don't look for an `app.pem`, ask for one, or fall back to another credential. On
  the laptop the helper mints locally from each identity's `app` directory.
- **Wrong author on a commit:** a clone's own `[user]` section outranks the agent author (`git config --local --list`),
  and a commit made outside the fence (above) carries the user's `~/.gitconfig` identity. Report it rather than
  rewriting history.

## When unsure

Check rather than guess: `echo $DEVBOX_ENV`, `uname -s`, `ls /etc/devbox-env`, `command -v <tool>`. When an action only
makes sense on the other machine, say so and hand the user the exact command to run there.
