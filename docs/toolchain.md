# 🧰 Toolchain

> `ubuntu:26.04` plus a pinned toolchain: every external binary has an explicit `ARG <TOOL>_VERSION` in the
> `Dockerfile` and is verified — upstream's checksum file, else GitHub's recorded asset digest, else a signed package
> repository. The one download pinned by tag only is nvm's installer (fetched over TLS; upstream publishes no checksum
> file or asset digest for it), and nvm then checks Node against nodejs.org's `SHASUMS256.txt`. This page covers the
> pinned versions, where each tool lives, the agents (Claude Code, OMP, Codex, Moshi), their MCP server tokens, skills
> and browser automation, and how to add a tool.

**Related:** [Installation](installation.md) · [Docker](docker.md) · [Secrets](secrets.md) ·
[Git Identities](git.md) · [Security Model](security.md) · [CLI Reference](cli.md)

---

## 📌 Pinned versions

Each version lives in one place, the `ARG` named below; the `Dockerfile` is the source of truth, and
[Renovate](#-updates) keeps it current.

| Tool                  | Pinned by                  | Installed as                                                           |
| --------------------- | -------------------------- | ---------------------------------------------------------------------- |
| `herdr`               | `HERDR_VERSION`            | `/usr/local/bin/herdr`                                                 |
| `node`                | `NODE_VERSION`             | nvm in `/opt/nvm`, symlinked into `/usr/local/bin`                     |
| `node` (previous LTS) | `NODE_MAINTENANCE_VERSION` | nvm in `/opt/nvm`, reached with `nvm use`                              |
| `pnpm`                | `PNPM_VERSION`             | `npm install -g`, symlinked into `/usr/local/bin`                      |
| `corepack`            | `COREPACK_VERSION`         | `npm install -g`, symlinked into `/usr/local/bin`                      |
| `rustc`/`cargo`       | `RUST_VERSION`             | rustup in `/opt/rustup` + `/opt/cargo`, wrapped into `/usr/local/bin`  |
| `rustup`              | `RUSTUP_VERSION`           | `/opt/cargo/bin/rustup`, wrapped into `/usr/local/bin`                 |
| `ruby`                | `RUBY_VERSION`             | built from source into `/opt/ruby`, symlinked into `/usr/local/bin`    |
| `gh`                  | `GH_VERSION`               | pinned `.deb`                                                          |
| `lazygit`             | `LAZYGIT_VERSION`          | `/usr/local/bin/lazygit` (alias `lg`)                                  |
| `wt` (worktrunk)      | `WORKTRUNK_VERSION`        | `/usr/local/bin/wt` + `git-wt`                                         |
| `terraform`           | `TERRAFORM_VERSION`        | `/usr/local/bin/terraform`                                             |
| `shellcheck`          | `SHELLCHECK_VERSION`       | `/usr/local/bin/shellcheck`                                            |
| `nvm`                 | `NVM_VERSION`              | `/opt/nvm`                                                             |
| Docker CLI            | `DOCKER_CLI_VERSION`       | `docker-ce-cli` from Docker's signed apt repository, `/usr/bin/docker` |
| Compose plugin        | `DOCKER_COMPOSE_VERSION`   | `/usr/local/lib/docker/cli-plugins/docker-compose`                     |
| Buildx plugin         | `DOCKER_BUILDX_VERSION`    | `/usr/local/lib/docker/cli-plugins/docker-buildx`                      |

Also from the Ubuntu archive: `bash-completion` (see [Shell completion](#-shell-completion)), `git`, `git-lfs`,
`starship`, `ripgrep`, `fd` (symlinked from `fdfind`), `jq`, `curl`,
`rsync`, `build-essential`, `python3`, `openssh-server`/`-client`, `nano`, `less`, `procps`, `iproute2`, `socat` (backs
`devbox-ports`, see [Project containers](#-project-containers)), and the headers Ruby and native gems build against
(`libssl-dev`, `libyaml-dev`, `libffi-dev`, `libgmp-dev`, `zlib1g-dev`).

Deliberately absent: **`op`** (no 1Password account here) and **`gcloud`** (projects reach Google APIs via a per-project
service-account key; ADC needs only the key file) — see [Secrets](secrets.md).

Check what's running — `doctor` fails on a tool's real exit code, not a blank line:

```bash
ssh <workstation> 'cd ~/devbox && ./bin/devbox doctor'
```

### 🔄 Updates

[Renovate](https://docs.renovatebot.com) (`renovate.json`, the Renovate GitHub App on the repository) opens PRs weekly
for the following. Every minor and patch update lands in one `non-major dependencies` PR; a major update, a digest or
commit pin and the Docker CLI each get a PR of their own:

- every `ARG <TOOL>_VERSION` in the `Dockerfile` and the pins in `container/skills.sh` — each found through the
  `# renovate: datasource=… depName=…` comment directly above it;
- the `ubuntu:26.04` base image's digest — never its release, which matches the workstation's Ubuntu;
- `mise.toml`'s repo tooling.

Nothing automerges: merging changes no machine, and the build is the only test — the checksum steps fail on an asset
upstream renamed. After a merge: `./bin/devbox deploy <workstation> --start` (then `./bin/devbox skills` there for the
`container/skills.sh` pins). Two exceptions to the plain flow:

- **Docker CLI** — waits for approval on the Dependency Dashboard issue, since `DOCKER_CLI_VERSION` must equal the host
  daemon's version: upgrade the workstation's Docker first, then tick it.
- **`skill-creator`** — `anthropics/skills` has no tags, so the PR proposes the branch head as a new commit. A skill is
  instructions an agent follows; read its diff before merging.

## ⌨️ Shell completion

Every interactive Devbox shell (`ssh devbox`, a herdr pane, `./bin/devbox shell`) completes on `<TAB>`. The image
installs `bash-completion`, which Ubuntu's skeleton `~/.bashrc` and the package's `/etc/profile.d` script load, and with
it the completions that `git`, `gh`, `docker-ce-cli` (`docker`, `docker compose`, `docker buildx`) and the archive tools
ship.

| Command                       | Where its completion comes from                                                                      |
| ----------------------------- | ---------------------------------------------------------------------------------------------------- |
| `ssh`, `make`, `apt-get`, ... | `bash-completion` itself, in `/usr/share/bash-completion/completions`                                |
| `git`, `gh`, `docker`         | Their own packages, in the same directory; `gh`'s goes through the `gh` shim on each `<TAB>`         |
| `herdr`, `rustup`, `cargo`    | Generated at build time by the pinned binary into `/usr/local/share/bash-completion/completions`     |
| `npm`, `pnpm`                 | Same, but the script asks the binary on each `<TAB>`, so it follows `nvm use`                        |
| `terraform`                   | `complete -C /usr/local/bin/terraform terraform`, in the same directory                              |
| `omp`, `codex`                | A stub there that runs `omp completions bash`/`codex completion bash` on the first `<TAB>` per shell |
| `nvm`                         | `$NVM_DIR/bash_completion`, sourced by `home/.bashrc.d/devbox.sh` (nvm is a shell function)          |
| `wt`                          | worktrunk's shell integration, installed by `bootstrap`                                              |

OMP and Codex update themselves in `~/.local/bin`, so their scripts are never frozen into the image. Claude Code and
`lazygit` ship no completion generator and complete file names only. A new tool that can print a bash completion gets
one line in the Dockerfile's completion `RUN`, which fails the build on an empty file or a syntax error.

## 📍 Why tools live where they do

| Location                                   | Why                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| ------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `/usr/local/bin`                           | Default _non-interactive_ SSH `PATH`; `herdr` needs it since non-interactive SSH uses only a pre-existing compatible binary and never installs.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| `/opt/nvm` + `/opt/corepack`               | Not `~/.nvm`: `/home/dev`'s bind mount would shadow anything the image installs there. `node`, `npm`, `npx`, `corepack`, `pnpm` symlink into `/usr/local/bin` to resolve without a login shell.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| `/opt/rustup` + `/opt/cargo` + `/opt/ruby` | Same reason as `/opt/nvm`; owned by `dev`, so `rustup target add`, `cargo install` and `gem install` work until the next rebuild. Ruby's binaries symlink into `/usr/local/bin`; the rustup proxies get `sh` wrappers there instead, defaulting `RUSTUP_HOME`/`CARGO_HOME`, which a proxy otherwise reads as the empty `~/.rustup`/`~/.cargo`. `home/.bashrc.d/devbox.sh` exports both and puts `/opt/cargo/bin` and `/opt/ruby/bin` on `PATH` for what `cargo install`/`gem install` add.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| `~/.local/bin`                             | Claude Code (`~/.local/bin/claude`, a symlink into `~/.local/share/claude/versions`), OMP, Codex (`~/.local/bin/codex`, a symlink into `~/.codex/packages/standalone`) and `moshi-hook`, installed by `bootstrap` rather than baked in, so `omp update`, Claude's auto-update, `codex update` and `moshi-hook update` work without a rebuild. Also `devbox-gh-token`, the per-directory GitHub token resolver ([Secrets](secrets.md#-github-cli)), `mcp-token`, the agents' MCP server header helper ([below](#-mcp-server-tokens)), and `wt-herdr` ([below](#worktrees-in-herdr)).                                                                                                                                                                                                                                                                                                                                                                                                                               |
| `~/.local/libexec/devbox-agent`            | The agent launchers (`claude-launcher`, `omp-launcher`, `codex-launcher`, and the `agent-launch` body they share), the `gh` shim, and two git-fencing scripts (`devbox-git-credential`, `devbox-git-no-ssh`), plus `claude`, `omp` and `codex` symlinks to the launchers. `home/.bashrc.d/devbox.sh` puts it first on every Devbox shell's `PATH`, shadowing `gh`, `claude`, `omp` and `codex`; a launcher does likewise for its own process tree on the laptop (`./bin/devbox agent install`, where the `claude`/`omp`/`codex` symlinks sit in a `launchers/` subdirectory of their own). `home/.bash_profile` re-asserts that order for login shells, where the distro's `~/.profile` prepends `~/.local/bin` _after_ sourcing `~/.bashrc` and would otherwise put the real binaries in front. Its `fenced/` subdirectory holds the `git` shim, on agent sessions' `PATH` only, on both machines ([Git Identities](git.md#children-with-a-filtered-environment)). See [Git Identities](git.md#-agent-sessions). |
| `/usr/local/lib/docker/cli-plugins`        | Home for `docker compose`/`docker buildx` as CLI plugins; only the client ships in the image, the daemon is the host's rootless `dev` daemon ([below](#-project-containers)).                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |

## 🐳 Project containers

Projects with their own containers reach Docker via a second, rootless host daemon, never one nested here — see
[Docker](docker.md) for the model and the one-time `sudo ./bin/devbox docker setup`.

```bash
docker compose up -d   # published ports appear on 127.0.0.1 by themselves: the devbox-ports watcher mirrors them
```

> [!IMPORTANT]
> Keep `DOCKER_CLI_VERSION` equal to the host daemon's — compose refuses an API newer than its server.

## 🧠 Claude Code

```bash
claude                  # TUI, through the agent launcher
claude --version
claude update           # updates ~/.local/bin/claude; it also auto-updates in the background
```

Claude Code is the primary agent; [OMP](#-omp) and [Codex](#-codex) each get a launcher, the git fence, a guardrail
and the agent context too. From the workstation, `./bin/devbox update` runs `omp update`, `claude update`, `codex update` and `hook --update` in one
go ([CLI](cli.md#devbox-update)).

`bootstrap` installs it with the native installer (`curl -fsSL https://claude.ai/install.sh | bash`), which verifies its
download against its own manifest's checksum, when `~/.local/bin/claude` is absent; it carries no `ARG` pin, because
it updates itself on the bind mount. `claude`
on the `PATH` is `~/.local/libexec/devbox-agent/claude` → `claude-launcher`, so every session commits and pushes as the
identity's bot ([Git Identities](git.md#-agent-sessions)); `claude update` passes through to the real install.

One manual step: log in once, from a pane — run `claude` and follow `/login` (open the printed URL in a laptop browser,
paste the code back). The credentials land in `~/.claude/.credentials.json` on the bind mount and survive rebuilds
([Secrets](secrets.md#claude-code)); `bootstrap` lists the login as outstanding until that file exists.
Everything else under `~/.claude` — sessions, memory, credentials — is Claude's own state, never synced from the
laptop. The one exception is `settings.json`, below.

### Claude Code preset

`home/.claude/settings.json` is the Claude Code preset the laptop and the Devbox share: `model` (`opus`),
`autoMemoryEnabled: false` ([below](#no-agent-memory)), `disableClaudeAiConnectors` and the agent guardrail as
`permissions.deny` / `permissions.ask` rules, written as `Bash(<pattern>)`. OMP's preset carries the same rules as
`bash.patterns` and Codex's guardrail the same categories as execpolicy rules:

| Action                        | Commands                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| ----------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `deny`                        | Reaching past the agent's scoped tokens: `gh auth token\|login\|…`, an absolute-path `gh`, `env -u`, unsetting or reassigning `GIT_CONFIG_GLOBAL`, `GIT_SSH_COMMAND`, `GH_CONFIG_DIR`, `GIT_TERMINAL_PROMPT`, keychain reads, `gh secret`/`variable`/`repo delete`. History rewrites: `--no-verify`, force push. Vercel/Neon project deletion, `api -X DELETE`, `vercel tokens create`, `neon api-keys create`.                                                                                 |
| `prompt` (Claude Code: `ask`) | `env -i` (this repo's smoke tests use it), `op`, `gcloud`, `terraform apply`. Every Vercel/Neon write: deploys (bare `vercel`, `vercel <path>`, any pinned `vercel@<v>`, `--prod`, `deploy`), `promote`/`rollback`, `env add\|rm\|pull`, `link`, `login`, `sandbox`, `api` with a method or body, and the rest by verb (`add`, `create`, `delete`, `update`, `set`, `reset`, …); plus the Neon commands that hand out the database password (`connection-string`, `psql`, `credentials reveal`) |

Vercel and Neon reads — `ls`, `inspect`, `logs`, `env ls`, `branches list`, `api` GETs — match nothing and stay with the
session's mode. Each of their rules comes in two forms, `*<cli> <verb>*` and `*<cli> * <verb>*`, so the global binary, a
path to it, `npx`/`pnpx`/`pnpm dlx`/`bunx` and global flags before the subcommand all match; every Vercel rule is
repeated for its `vc` alias and every Neon rule for both `neon` and `neonctl`. The CLI name must be followed by a space,
so a host that only contains it — `plachetky-pr-1.vercel.app`, `ep-x.neon.tech` — never prompts, whatever words come
after it. A pinned `vercel@<v>` (or `vc@`, `neon@`, `neonctl@`) prompts whatever follows it, reads included, and a deny
rule also has its `*<cli>@* <verb>*` form. The cost is a prompt on an unrelated command naming the CLI as a word before
such a word (`grep -rn vercel . | grep -v settings.json`; for `vc`, any word ending in it, such as `svc start`), on
`--help` for a write subcommand and on `sandbox list`. Writes are matched by verb rather than per resource, so a new
resource is covered and a new verb is not.

Bare `op`, `gcloud` and `vercel` need no separate rules here, unlike OMP's list: Claude's `Bash(op *)` also
matches bare `op`, so `op *` and `gcloud *` are one rule each, `*vercel token *` covers `*vercel token`, and
`Bash(*vercel)` covers bare `vercel` (likewise for `vc`).

`~/.claude/settings.json` has other writers — `moshi-hook` and IDE integrations add `hooks`
and `statusLine`, Claude itself writes `model` (`/model`) and rules (`/permissions`) — so the preset is _merged_, never
copied: `jq -s '.[0] * .[1]'` of the live file and the preset (`cli/lib/claude_settings.sh`). Every key the preset does
not set stays; the keys it sets take its value; arrays, the rule lists, are replaced whole, so a rule removed from the
preset disappears from the live files. A top-level key removed from the preset entirely stays in them.

It is seeded when absent, where absent means the file is missing _or_ holds no `permissions.deny` — `moshi-hook` writes
its hooks into the same file, so on a box that ran `bootstrap` before the preset existed it is rarely missing:

- `bootstrap` (section 14, before `moshi-hook`'s section 15) seeds or merges it on the Devbox; invalid JSON becomes a
  manual action in the checklist.
- `./bin/devbox agent install` does the same on the laptop, keeping the previous file as `settings.json.bak` when it
  changed an existing one; invalid JSON is listed as a manual step. It needs `jq`.
- A file that already has `permissions.deny` is left alone by both, so your own rules are never touched implicitly.

To re-apply the preset deliberately after changing it, commit it and run, from the laptop:

```bash
./bin/devbox sync claude              # preset merged into laptop and devbox:~/.claude/settings.json
./bin/devbox sync claude devbox-2     # a different ~/.ssh/config host
```

It merges this laptop's file first, then fetches the Devbox's over `ssh` (`Host devbox`), merges it locally and copies it
back, keeping one `settings.json.bak` on each machine when the file changed and skipping the copy when the Devbox
already holds the preset. The source defaults to `home/.claude/settings.json`; `CLAUDE_SETTINGS` overrides it. A running
Claude Code session needs a restart to pick the new rules up. There is no `--allow-unguarded` here: a merge cannot drop
the live rules unless the preset sets an empty array. Details: [CLI Reference](cli.md#devbox-sync-claude).

`disableClaudeAiConnectors: true` keeps the claude.ai connectors out of Claude Code: they are for the chat apps, and
coding tools use the MCP servers configured on each machine, as Codex does (it does not load ChatGPT's connectors). The
same servers are often both, at different URLs (a self-hosted server's tailnet port in `~/.claude.json`, its Funnel
address as the connector), and Claude Code hides a connector only when a configured server has the same URL, so without
it both load. Chats in the Claude apps keep the connectors.

How it differs from OMP's and Codex's guardrails, and what it does and does not stop: [Security Model](security.md#command-allowlists-are-a-guardrail-not-a-control).

> [!NOTE]
> An `ANTHROPIC_API_KEY` in the environment never reaches Claude: `claude-launcher` unsets it, so Claude always runs on
> the `/login` subscription rather than billing the key ([Secrets](secrets.md#claude-code)).

The container is the sandbox, so bypass-permission mode (`claude --dangerously-skip-permissions`) is the same call here
as it is for `omp` and `codex`: it reaches the project tree, the internet and the rootless project daemon, never the host.

## 🤖 OMP

OMP is the secondary agent, set up on both machines like Claude Code.

```bash
omp                 # TUI
omp --version
omp update          # updates ~/.local/bin/omp in place; no image rebuild
```

`omp` on the `PATH` is the agent launcher, not the binary; `omp update` passes through to the real install it shadows,
which is why the launcher survives an update. See [Git Identities](git.md#updates-omp-update-claude-update).

`bootstrap` installs the binary when `~/.local/bin/omp` is absent — straight from the latest GitHub release, not through
`omp.sh/install.sh`, which downloads the same asset and installs it unchecked. The release API's `digest` (the SHA-256
GitHub records for the asset) is checked first, and the file is renamed into place only then. Every `bootstrap`, with
OMP installed or not, first deletes any `~/.local/bin/.omp.??????` temp file older than 5 minutes: a killed run leaves
its temp file behind, while a live download writes at least every ~40 s (10 s connect timeout plus the 30 s stall
window), so a concurrent `bootstrap`'s download is never swept. The download aborts only when stalled (under 1 KiB/s
for 30 s), never a slow one. A failed download or check skips OMP and leaves a checklist item; it never stops the rest
of `bootstrap`.

`~/.omp/agent/config.yml` seeds from `home/.omp/agent/config.yml` only if absent — by `bootstrap` on the Devbox, by
`./bin/devbox agent install` on the laptop. That file is the one preset the laptop and the Devbox share: model roles,
theme and feature flags, `secrets: { enabled: true }` obfuscating an API key in the environment
(`~/.config/devbox/secrets.env` or a project `.env`) before it reaches a provider, and the agent guardrail as
`bash.patterns` — the same rules as [the Claude Code preset's](#claude-code-preset), in the same glob syntax.

The installers never overwrite your edits; an existing file without a `bash:` block is reported by both so you can
copy the block in. A project's own `bash.patterns` replaces this list entirely — arrays don't merge across settings
layers. What it does and does not stop: [Security Model](security.md#-accepted-limits).

Local workstation-served models are opt-in: copy your model-serving repo's `harnesses/omp.yml` into
`~/.omp/agent/models.yml`, pointing the provider `baseUrl` at the workstation's Tailscale address.

`home/.omp/agent/config.yml` is the one preset. Change it there, commit, and apply it to both machines:

```bash
./bin/devbox sync omp              # repo preset → laptop and devbox:~/.omp/agent/config.yml
./bin/devbox sync omp devbox-2     # a different ~/.ssh/config host
```

A setting changed in OMP on the laptop lands in the laptop's live file only: copy it over `home/.omp/agent/config.yml`
(`make fmt`) and commit first, or `sync omp` replaces it. Only `config.yml` moves; `agent.db`, `history.db`,
`sessions/`, `memories/` and `models.yml` stay per-machine, untouched. Each machine keeps the replaced file as
`config.yml.bak`; a running session needs a restart for the new preset.

> [!WARNING]
> A preset without a top-level `bash:` block is refused — it would silently replace each machine's seeded guardrail —
> unless you pass `--allow-unguarded`.

## 🔷 Codex

```bash
codex                   # TUI, through the agent launcher
codex --version
codex update            # updates the standalone install in place; no image rebuild
codex login --device-auth   # the one-time login, below
```

`bootstrap` installs it with OpenAI's standalone installer
(`curl -fsSL https://chatgpt.com/codex/install.sh | CODEX_NON_INTERACTIVE=1 sh`) when `~/.local/bin/codex` is absent.
The installer verifies its downloads against the release's SHA-256 digests itself, so it runs as published, like
Claude's. Like Claude Code and OMP it carries no `ARG` pin, because it updates itself on the bind mount: `~/.local/bin/codex`
is a symlink into `~/.codex/packages/standalone`, which the installer and `codex update` re-point at every release. A
failed install skips Codex and leaves a checklist item; it never stops the rest of `bootstrap`.

`codex` on the `PATH` is `~/.local/libexec/devbox-agent/codex` → `codex-launcher`, so every session commits and pushes
as the identity's bot, exactly like a `claude` session ([Git Identities](git.md#-agent-sessions)); `codex update` passes
through to the real install. The symlink never lives in `~/.local/bin`, because the installer re-points `codex` there.
On the laptop `./bin/devbox agent install` links the launcher as `launchers/codex`; Codex itself may come from the
standalone installer or Homebrew (`brew install --cask codex`).

One manual step: log in once, with the ChatGPT subscription. Codex's default browser login calls back to `localhost`,
which the container cannot receive, so use device-code sign-in: allow it in ChatGPT's security settings, then run
`codex login --device-auth` in a pane and follow the printed URL in a laptop browser. The credentials land in
`~/.codex/auth.json` on the bind mount and survive rebuilds ([Secrets](secrets.md#codex)); `bootstrap` lists the login
as outstanding until that file exists. Everything else under `~/.codex` — sessions, config, credentials — is Codex's own
state, never synced from the laptop; there is no `devbox sync codex`.

> [!NOTE]
> `OPENAI_API_KEY` and `CODEX_API_KEY` in the environment never reach Codex: `codex-launcher` unsets both, so Codex
> always runs on the ChatGPT sign-in rather than billing a key ([Secrets](secrets.md#codex)).

### Codex guardrail

`home/.codex/rules/devbox.rules` is the Codex counterpart of the Claude Code and OMP guardrails: Codex execpolicy rules
(Starlark `prefix_rule`, decisions `forbidden` and `prompt`) covering the same categories as
[the table above](#claude-code-preset).
Forbidden: the human `gh` login (`gh auth token|login|…`, an absolute-path `gh`), `env -u`/`unset` of the fence exports,
keychain reads, `gh repo delete`/`secret`/`variable`/`api -X DELETE`, `terraform destroy`, force pushes, `--no-verify`,
`docker system prune` and `docker volume rm`, Vercel/Neon project deletion and token or API-key minting. Prompting:
`op`, `gcloud`, `terraform apply|import`, `gh workflow run`, and every Vercel/Neon invocation.

It is a file of the repo's own, so nothing is seeded or merged: `bootstrap` (section 14) and `./bin/devbox agent install`
rewrite `~/.codex/rules/devbox.rules` on every run. Codex loads every `*.rules` file in `~/.codex/rules` and the
strictest match wins (`forbidden` over `prompt` over `allow`), so an "always allow" you click in the TUI — written to
`default.rules` beside it — never lifts a `forbidden`. To change the guardrail, edit the repo file, never the installed
copy:

```bash
make lint                  # loads it with `codex execpolicy check` (when codex is installed), running the inline examples
./bin/devbox agent install # laptop
./bin/devbox deploy <workstation> && ssh <workstation> 'cd ~/devbox && ./bin/devbox bootstrap'   # devbox
```

It is coarser than the Claude Code and OMP globs. A prefix rule sees only the start of the argument list, so a flag later in the line, an
assignment (`GIT_CONFIG_GLOBAL=x git push`, `export …`) or a `bash -lc` script that is not a plain chain of words falls
past it; and where Claude Code and OMP gate Vercel and Neon verb by verb, every invocation of either CLI prompts here, reads included.
What it does and does not stop: [Security Model](security.md#command-allowlists-are-a-guardrail-not-a-control).

### Codex sandbox

On the Devbox, `container/codex-config.toml` is symlinked by the `Dockerfile` to `/etc/codex/config.toml`, Codex's
system configuration layer: root-owned, outside the bind mount and the lowest-precedence layer, so your
`~/.codex/config.toml`, a trusted project's `.codex/config.toml` and `-c`/`--sandbox` all override it. It sets
`sandbox_mode = "danger-full-access"`. Codex's Linux sandbox is bubblewrap, which needs a user namespace that Docker's
default seccomp profile refuses without `CAP_SYS_ADMIN` — and the container runs with `cap_drop: ALL` and
`no-new-privileges` — so left at its default every sandboxed command would fail. The container is the sandbox, as it is
for `claude` and `omp`. Approvals keep their default (`on-request`), and the rules above still prompt and forbid.

The link points into the read-only `container/` bind mount, so editing the file is live without a rebuild; one rebuild
is needed once to create the link, and `doctor host` fails until `/etc/codex/config.toml` exists. The laptop writes no
Codex config: it keeps Codex's own macOS Seatbelt sandbox defaults.

### Codex background server

Since 0.157 an interactive `codex` attaches to one shared background server (`codex app-server --managed-daemon`) that
outlives the pane that started it and keeps that pane's environment for every later session. Moshi then attributes
every Codex session to the first pane (its Hooks screen reports "Codex's shared background server is on"), an attached
session runs under the server's environment rather than the fence, and the server's updater downloads ~370 MB releases
into `~/.codex` and restarts mid-turn. Two settings keep it out:

- `codex-launcher` passes `--no-daemon` on both machines, so a launcher session runs its own embedded server even while
  a shared one is up — one started by the desktop app or a bare `~/.local/bin/codex` would otherwise drop the fence
  ([Security](security.md#command-allowlists-are-a-guardrail-not-a-control)).
- On the Devbox, `bootstrap` runs `codex features disable daemon_auto_start` when `~/.codex/config.toml` does not
  mention the key, so a bare `codex` starts no server either. It is the user file, not `/etc/codex/config.toml`, because
  Moshi's check reads only that one; `moshi-hook install` would write the same, but only after asking, and `bootstrap`
  runs it without a terminal. On the laptop, `moshi-hook install` or `moshi-hook doctor --yes` makes that change.

A server already running keeps taking sessions started outside the launcher until it is stopped, which disconnects the
Codex sessions attached to it:

```bash
codex app-server daemon stop
pkill -f '[a]pp-server daemon pid-update-loop'   # `daemon stop` leaves the updater running
```

> [!WARNING]
> Codex sessions started by the ChatGPT/Codex desktop app on the laptop are not fenced: there is no `claude-session-env`
> for Codex (its `shell_environment_policy` could set the git exports but not the `gh` shim's `PATH`, and would need a
> TOML merge into the app's own `config.toml` - not done). They still read `~/.codex/AGENTS.md` — which
> tells an agent with an empty `DEVBOX_ENV` to stop before any git push or `gh` write — and still load the rules file.
> Only a launcher-started `codex` is fenced.

### No agent memory

None of the three agents keeps a memory store of its own: what an agent should know lives in `~/.claude/CLAUDE.md`
(which reaches all three, [below](#-which-machine-the-agent-context)) and in your shared notes, not in per-agent,
per-machine state.

| Agent       | Setting                                                        | Applied by                                                                     |
| ----------- | -------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| Claude Code | `autoMemoryEnabled: false` in `home/.claude/settings.json`     | `sync claude`                                                                  |
| OMP         | `memory.backend: 'off'` in `home/.omp/agent/config.yml`        | `sync omp`                                                                     |
| Codex       | `[features] memories = false` in `container/codex-config.toml` | the image's `/etc/codex/config.toml` (Devbox); `bootstrap` and `agent install` |

Codex's system layer is outranked by `~/.codex/config.toml`, and the laptop has no system layer at all (`/etc/codex`
needs root), so `bootstrap` and `./bin/devbox agent install` run `codex features disable memories` whenever
`codex features list` reports memories on: it removes the enable from `~/.codex/config.toml` — the desktop app's **Enable
Codex memories** toggle writes one — leaving Codex's default, off. Only then, since `disable` deletes the key and would
strip an explicit `memories = false` too.

## 🔌 MCP server tokens

An MCP server reached over HTTP with a static bearer token is configured in each agent on each machine, and none of
those configs holds the token: each entry names `~/.local/bin/mcp-token`, which every agent runs when it connects and
which prints the header from `MCP_TOKEN_<NAME>` in `~/.config/devbox/secrets.env`
([Secrets](secrets.md#-mcp-server-tokens)). One helper serves all three agents; only the way each one calls it differs.

```bash
mcp-token <name>          # {"Authorization":"Bearer <token>"}: Claude Code, Codex
mcp-token --raw <name>    # Bearer <token>: OMP
mcp-token                 # <name> from $CLAUDE_CODE_MCP_SERVER_NAME
mcp-token --check <name>  # MCP_TOKEN_<NAME> resolves: the same checks, the token never printed
mcp-token --help
```

| Agent       | User config                                       | Key                                    | Value                                  |
| ----------- | ------------------------------------------------- | -------------------------------------- | -------------------------------------- |
| Claude Code | `~/.claude.json` (`$CLAUDE_CONFIG_DIR` moves it)  | `headersHelper`                        | `~/.local/bin/mcp-token`               |
| Codex       | `~/.codex/config.toml` (`$CODEX_HOME` moves it)   | `http_headers_helper`                  | `~/.local/bin/mcp-token <name>`        |
| OMP         | `~/.omp/agent/mcp.json` (its own, not the preset) | `headers.Authorization`, a `!` command | `!~/.local/bin/mcp-token --raw <name>` |

The entries — name, URL and helper — are per machine: they live in those user files only, never in the presets
(`home/.claude/settings.json`, `home/.omp/agent/config.yml`) or anywhere else in this repo, and no `devbox sync` carries
them. Add them on each machine where the agents should reach the server, and put the server's token in that machine's
`secrets.env`. Use the same server name in all three, since the name picks the variable.

**Claude Code** passes the server's name to the helper as `CLAUDE_CODE_MCP_SERVER_NAME`, so the command needs none. Add
the entry at user scope: a `headersHelper` at project or local scope runs only in a folder you trusted.

```bash
claude mcp add-json -s user example \
  '{"type":"http","url":"https://mcp.example.com/mcp","headersHelper":"~/.local/bin/mcp-token"}'
claude mcp list    # connects to each server: ✔ Connected
```

**Codex** runs `http_headers_helper` through `sh -c` and passes it no server name, so the name goes in the command. It
is a string, not a table; its output must be a JSON object of string headers, within a 10 s timeout.
`codex mcp get <name>` shows the entry with the helper redacted.

```toml
[mcp_servers.example]
url = "https://mcp.example.com/mcp"
http_headers_helper = "~/.local/bin/mcp-token example"
```

**OMP** needs entries of its own. Since 19.3 it reads nothing under `~/.claude` and no `~/.claude.json`, so a server
registered only with Claude Code does not exist for OMP. A header value starting with `!` is a command run through
`/bin/sh -c` (10 s timeout), and its trimmed output becomes the value, so OMP takes `--raw`. OMP's one-time migration
from `~/.claude` copies Claude Code's servers into `~/.omp/agent/mcp.json` without `headersHelper`: give each copied
entry the header below.

```json
{
  "mcpServers": {
    "example": {
      "type": "http",
      "url": "https://mcp.example.com/mcp",
      "headers": { "Authorization": "!~/.local/bin/mcp-token --raw example" }
    }
  }
}
```

When the helper fails — no file, no variable, a refused token — Claude Code and OMP connect without the header, and the
server answers 401: Claude Code reports a failed connection, and OMP shows nothing of the helper's error. Run the helper
by hand with `--check` to see it. Without `--check` its output is the token itself, so never run the plain or `--raw`
form by hand or from an agent: the token would land in scrollback or the agent's transcript.

```bash
mcp-token --check example    # mcp-token: MCP_TOKEN_EXAMPLE is not set in ~/.config/devbox/secrets.env - ...
```

OMP caches a `!` command's output in memory, so assume a rotated token needs a new `omp` process; restart a Claude Code
or Codex session as well.

> [!NOTE]
> All three can also take the token from the environment — Claude Code and OMP expand `${VAR}` in a header, Codex has
> `bearer_token_env_var` and `env_http_headers` — but that puts every server's token in every agent's environment and in
> every process the agent starts. The helper keeps it in `secrets.env` alone.

## 🧭 Which machine: the agent context

Every agent session on either machine knows where it runs. That stops it assuming `sudo` in the container, a laptop path
on the Devbox, or the user's own credentials on the laptop. Three pieces, each installed by `bootstrap` (Devbox) and
`./bin/devbox agent install` (laptop) through `container/agent-context apply`:

| Piece                                     | What it holds                                                                                                                                                                                                                                                                                                  |
| ----------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `DEVBOX_ENV`                              | `devbox` or `laptop`, exported by `agent-launch` for the session's process tree; in a Claude desktop app session on the laptop, by its `SessionStart` hook ([Git Identities](git.md#claude-desktop-app)). `devbox` means the image's root-owned `/etc/devbox-env` exists; nothing in the bind mount can set it |
| `~/.config/devbox/agent-context.md`       | A short, always-loaded summary for this machine: what is there, what is missing, what not to try. Rendered on every run from `home/.config/devbox/agent-context/{devbox,laptop}.md`                                                                                                                            |
| `devbox-runtime` skill                    | How-tos for both machines (missing tools, Docker, ports for the user, secrets, git and `gh` failures), from `home/.agents/skills/devbox-runtime`: copied to `~/.agents/skills`, which OMP and Codex read, and linked from `~/.claude/skills`                                                                   |
| `@~/.config/devbox/agent-context.md` line | Appended once to `~/.claude/CLAUDE.md`; the rest of that file stays yours (a Dotfiles symlink is written through)                                                                                                                                                                                              |
| `~/.codex/AGENTS.md`                      | A copy of `~/.claude/CLAUDE.md` with its `@` imports expanded, for Codex, which reads that one global file and expands no imports. Rewritten on every run; a file without the marker comment on its first line is yours and left alone                                                                         |
| `~/.omp/agent/DEVBOX.md`                  | One line, `@~/.claude/CLAUDE.md`, for OMP, which reads nothing under `~/.claude` since 19.3 but expands imports itself. Rewritten on every run                                                                                                                                                                 |

One file reaches every session: `~/.claude/CLAUDE.md`, so what you add to it - your own instructions, more imports -
reaches all three agents. Claude Code reads it natively and Codex reads the copy in `~/.codex/AGENTS.md`, which is as
fresh as the last `bootstrap` or `agent install`; both doctors report a stale one. OMP reads it live through
`DEVBOX.md`, which the shared preset lists under `contextFiles.extra`: an extra context file, unlike an `AGENTS.md`,
reaches task subagents too. The preset's `skills.customDirectories: [~/.claude/skills]` gives OMP the skills installed
for Claude Code alone (`moshi-hook`'s `moshi-visuals`); the `~/.agents/skills` links there are deduplicated. Both doctors
and both installers report what in OMP's own config can still hide them, rather than edit that file:

- `DEVBOX.md` missing from `contextFiles.extra`, `~/.claude/skills` from `skills.customDirectories`, or
  `custom-context` listed in `disabledProviders`: `./bin/devbox sync omp` applies the preset.
- What OMP's one-time migration from `~/.claude` (whichever answer you gave it) left in `~/.omp/agent`: a copy of or link
  to `CLAUDE.md` as `AGENTS.md`, and copies of the `~/.claude/skills` skills, which OMP would load twice. The installers
  delete them while they are identical and once the config reads the originals (after `sync omp`), never the only
  copy; a drifted copy is reported for you to delete.

`DEVBOX_ENV=devbox` needs an image built after the marker was added: until `./bin/devbox start` or `rebuild` runs,
sessions on the Devbox get `laptop`, and `doctor host` and `bootstrap` say so. To change what agents are told, edit the
templates or the skill, commit, deploy, and re-run `bootstrap` and `agent install`; `doctor host` and `doctor laptop`
fail while either machine's copy is stale.

## 📱 Moshi and `moshi-hook`

[Moshi](https://getmoshi.app) connects like any SSH client (`BIND_ADDR:2223`, user `dev`, authorized key) for a terminal
and herdr panes only — not push notifications, lock-screen approvals or Chat View, which need `moshi-hook`, a companion
daemon `bootstrap` installs into `~/.local/bin` and the entrypoint starts. `bootstrap` wires it into every agent whose
config directory exists (`moshi-hook install`; `~/.claude`, `~/.omp`, `~/.codex`, … — a binary alone is not detected,
and no directory is created).

| Piece                       | Where it lives                             | What breaks without it                |
| --------------------------- | ------------------------------------------ | ------------------------------------- |
| `moshi-hook` binary         | `~/.local/bin` (bind mount, self-updating) | Everything below                      |
| Claude Code hooks           | `hooks` in `~/.claude/settings.json`       | No Claude lifecycle events emitted    |
| OMP extension               | `~/.omp/agent/extensions/moshi-hooks.ts`   | No OMP lifecycle events emitted       |
| Codex hooks                 | `~/.codex/hooks.json`                      | No Codex lifecycle events emitted     |
| Daemon (`moshi-hook serve`) | Started by `container/entrypoint.sh`       | Events go nowhere; socket silence     |
| Pairing                     | One manual `moshi-hook pair --token`       | Daemon runs, sends nothing to a phone |

OMP is a Tier A Moshi agent: pairing brings the inbox, approvals and native transcript view, not just completion pings.

### Pairing

Pairing is the one manual step: the token is per-account, belongs to the phone, not the repo:

```bash
ssh devbox 'moshi-hook pair --token <token from Settings → Hooks in the app>'
ssh <workstation> 'cd ~/devbox && ./bin/devbox hook'   # restart so it picks the pairing up
```

`bootstrap` flags pairing as outstanding until done; `doctor` reports it running-but-unpaired. Pairing state survives
rebuilds under the bind-mounted home like other credentials.

### Daemon lifecycle

No systemd means `moshi-hook service install` can't be used — `container/entrypoint.sh` starts the daemon, tying its
lifetime to the container's. Restart a crashed/hand-killed one with `./bin/devbox hook` (a detached
`docker compose exec`: no recreate, no dropped SSH sessions); `./bin/devbox start` alone won't revive it unless compose
recreates the container. A new release is `./bin/devbox hook --update`: `moshi-hook update`, every agent's hooks
rewritten (`moshi-hook install`), then the same restart — `update` alone leaves the old version serving.
`./bin/devbox update` does the same after updating OMP, Claude Code and Codex, and reinstalls the hooks even when the
`moshi-hook update` fails.

A second daemon is harmless: `serve` exits with `another moshi-hook serve is already running (pid N, lock …)`, and a
killed daemon's lock never blocks the next start, even across PID reuse.

Moshi also needs the daemon's gateway `127.0.0.1:24543`, reached over its own SSH connection — already permitted by
`AllowTcpForwarding yes` in `container/sshd_config` — so nothing new is published.

```bash
moshi-hook status                    # pairing, multiplexers, per-agent hook state
moshi-hook logs -f                   # ~/.local/state/moshi/hook.log
moshi-hook install                   # rewrite every agent's hooks by hand (hook --update and update already do)
```

## 🌐 Agent skills and browser automation

Optional, recommended, and not in `bootstrap` since the first run downloads a ~180 MB Chrome build:

```bash
ssh <workstation> 'cd ~/devbox && ./bin/devbox skills'
```

`container/skills.sh` installs two skills with `--global --agent universal claude-code`: the skill itself lands in
`~/.agents/skills`, which OMP and Codex read, and a symlink to it in `~/.claude/skills`, the only skills directory
Claude Code reads:

| Skill           | Source, pinned at                                                          | What it is for                                  |
| --------------- | -------------------------------------------------------------------------- | ----------------------------------------------- |
| `skill-creator` | `anthropics/skills` @ `SKILL_CREATOR_REF`, a commit (the repo has no tags) | Authoring, editing and evaluating skills        |
| `find-skills`   | `vercel-labs/skills` @ `v${SKILLS_CLI_VERSION}`, the skills CLI's tag      | Discovering and installing more skills mid-task |

A skill is instructions an agent follows, so it is pinned like a binary: each comes from a GitHub tree URL at that ref,
which the CLI refuses when the ref doesn't exist — a bare `owner/repo` would install whatever the default branch holds
that day.

Also installs the pinned `agent-browser` CLI and Chrome build:

```bash
agent-browser open https://example.com
agent-browser snapshot          # accessibility tree, with refs to act on
agent-browser close
```

### Why this works unprivileged

- **Chrome's shared libraries are in the image.** `agent-browser install --with-deps` needs root `apt-get`, unavailable
  to `dev`, so the ~26 packages Chrome links against are baked into the `Dockerfile` — the headless set, omitting GTK,
  Vulkan and CJK fonts on purpose (~300 MB).
- **The npm prefix is per call, not exported.** `npm install -g --prefix "$HOME/.local"` lands the binary in
  `~/.local/bin`, on the non-interactive `PATH` and bind mount, unlike a global install under `/opt/nvm`.
- **Chrome lives in `~/.agent-browser/browsers`.** Also the bind mount, so rebuilds skip re-download.

> [!CAUTION]
> Exporting `NPM_CONFIG_PREFIX` (or setting `prefix=` in `~/.npmrc`) instead of the per-call `--prefix` makes nvm refuse
> its default Node in every interactive shell — do neither.

Re-running `./bin/devbox skills` is safe: npm and `npx skills add` overwrite in place, Chrome skips if present. Bump
`SKILLS_CLI_VERSION`/`AGENT_BROWSER_VERSION`/`SKILL_CREATOR_REF` in `container/skills.sh` to move a pin
(`SKILLS_CLI_VERSION` moves `find-skills` with it), or export any of them for one run.

## 📦 Node and pnpm

```bash
node -v      # v<NODE_VERSION>
pnpm -v      # <PNPM_VERSION>
nvm use 24   # the previous LTS, v<NODE_MAINTENANCE_VERSION>, with the same pnpm and corepack
```

Two Node versions ship: `NODE_VERSION` (the default, symlinked into `/usr/local/bin`) and `NODE_MAINTENANCE_VERSION`,
the previous LTS, kept until its end of life. Renovate holds the latter on its major (`renovate.json`); at its end of
life, drop it from the Dockerfile and the docs.

pnpm installs via `npm install -g pnpm@<PNPM_VERSION>`, not `corepack prepare`: pnpm 12's JS wrapper loads a native binary from
its own `node_modules`, but corepack's cache held only the wrapper — every shimmed call re-downloaded it. Node 25+ no
longer bundles `corepack`, so it installs the same way (`corepack@<COREPACK_VERSION>`) and stays enabled for `yarn`,
with `COREPACK_HOME` set so repos declaring `packageManager` still work. The corepack package ships its own
`pnpm`/`pnpx` shims, so pnpm installs with `--force` to replace them.

## 🦀 Rust and Ruby

```bash
rustc --version   # rustc <RUST_VERSION>
ruby --version    # ruby <RUBY_VERSION>
```

Rust comes from a pinned `rustup-init`, checked against the `.sha256` static.rust-lang.org publishes beside it; rustup
then checks each component against the channel manifest. The `minimal` profile plus `clippy` and `rustfmt`: no
`rust-docs`. Ruby is built from the release tarball, checked against the SHA-256 in ruby-lang.org's `index.txt`, after
Rust so its JITs are compiled in. Gems and `cargo install` binaries live in the image's writable layer like global npm
installs: re-run `bundle install` after a rebuild.

## 🌳 Worktrees

`wt` (worktrunk) is shell-integrated by `bootstrap`, so `wt switch` can change the current directory:

```bash
wt switch -c smoke     # create a worktree and cd into it
wt switch main         # back
wt list
```

> [!TIP]
> Run `wt switch` directly, not piped: inside `cmd | tail` it runs in a subshell whose `cd` can't reach your shell.

### Worktrees in herdr

`wt herdr` (Devbox and laptop) keeps one herdr workspace per worktree, nested under the repository's own. Your shell
never moves:

```bash
wt herdr feat-login              # pull main, wt switch -c feat-login --no-cd, herdr worktree open --focus
wt herdr -n feat-login           # same, but herdr worktree open --no-focus
wt herdr --open feat-login       # an existing worktree (branch or path) opened as its workspace
wt herdr --remove                # wt remove the current worktree, close its workspace
wt herdr --remove -D feat-login  # the same for feat-login, deleting its branch even when unmerged
wt herdr --merge                 # pull main, wt merge the current worktree into it, remove it, close its workspace
wt herdr --adopt                 # a worktree herdr's own create made: fresh branch onto pulled main, wt creation hooks
```

Creating stops before changing anything when the default branch's worktree has uncommitted changes (untracked files
count), when the pull is not a fast-forward, or outside a herdr pane. With the default branch checked out nowhere, it
fast-forwards the local branch from its upstream instead of pulling. A re-run for a branch that already has a worktree
only opens it in herdr (the recovery when that step failed); a branch without a worktree is refused. The worktree's `wt`
hooks run as usual. On the Devbox, which holds no SSH key, the fetch takes the agent sessions' transport for every
forge host in `identities.conf`, SSH and HTTPS remote URLs alike: HTTPS with a token from `devbox-git-credential`, the
GitHub App installation token where the App covers the repository, the read-only PAT elsewhere ([Git](git.md)) — no
forwarded 1Password agent needed. A remote on any other host still goes over SSH. Only the fetch: the fast-forward, the
worktree and its hooks run under your own `~/.gitconfig`.

`--merge` pulls the same way and refuses the same way, so nothing merges into a stale default branch; it then runs
`wt merge <default> --no-remove` and a foreground `wt remove`, so the workspace closes only once the worktree is gone
(it always removes, whatever `[merge]` says in your worktrunk config). `--remove` pulls too, but best effort: a fresh
default branch is what lets worktrunk see that a squash-merged pull request's branch is integrated and delete it with
the worktree; without one the branch stays and `wt` says so. `-f`/`--force` removes a worktree with uncommitted
changes, `-D`/`--force-delete` an unmerged branch. When the workspace being closed is focused, the repository's own
takes the focus first; when it is the one you typed the command in, it closes once the command has finished.

> [!NOTE]
> On the Devbox, `--merge` usually needs a forwarded 1Password agent: `wt merge` squashes and rebases, which writes
> commits, and they sign with your own key, which the container does not hold ([Git](git.md)). Only a pure
> fast-forward writes none. Type `wt herdr --merge` in an `ssh -A devbox` shell. The plugin's merge popup runs in the
> herdr server's environment, which has no forwarded agent unless the server was started from an `ssh -A` session, so
> there the merge stops at the first commit with worktrunk's error. Agent sessions never sign, so their merges fail
> the same way.

It is `~/.local/bin/wt-herdr`, a worktrunk custom subcommand (any `wt-<name>` on the PATH answers as `wt <name>`),
installed by `bootstrap` and `./bin/devbox agent install` — a script rather than an `[aliases]` entry, so your own
`~/.config/worktrunk/config.toml` stays yours.

#### Keybindings: the herdr plugin

The same installers link a herdr plugin, `devbox.worktrunk`, from `~/.local/libexec/herdr-worktrunk` (template in
`home/.local/libexec/herdr-worktrunk/`). Each of its four actions opens a popup on the focused pane's repository, asks
what it needs and runs `wt herdr`, so a keybinding and a typed command behave the same, the Devbox fetch included:

| Action                    | Popup                                                                                                                                                                                                                                                                                 |
| ------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `devbox.worktrunk.create` | a branch name, then `wt herdr <branch>`                                                                                                                                                                                                                                               |
| `devbox.worktrunk.switch` | worktrunk's own picker (`wt switch --branches`: worktrees, then branches), then `wt herdr --open`                                                                                                                                                                                     |
| `devbox.worktrunk.remove` | a numbered list of linked worktrees, the current one the default, then `wt herdr --remove`; when `wt` refuses uncommitted changes it offers `--force` (worktrunk keeps a backup ref of what it discards; an unmerged branch it keeps rather than refuses, `-D` on the CLI deletes it) |
| `devbox.worktrunk.merge`  | the same list, then `wt herdr --merge`                                                                                                                                                                                                                                                |

The keybindings are yours to add, since the repo does not manage `~/.config/herdr/config.toml`. These keep herdr's own
new-worktree key (`prefix+shift+g`, followed up as below) and put the plugin's stricter create beside it:

```toml
[[keys.command]]
key = "prefix+shift+c"
type = "plugin_action"
command = "devbox.worktrunk.create"
description = "new worktree (wt herdr)"

[[keys.command]]
key = "prefix+shift+o"
type = "plugin_action"
command = "devbox.worktrunk.switch"
description = "switch worktree"

[[keys.command]]
key = "prefix+d"
type = "plugin_action"
command = "devbox.worktrunk.remove"
description = "remove worktree"

[[keys.command]]
key = "prefix+shift+m"
type = "plugin_action"
command = "devbox.worktrunk.merge"
description = "merge worktree"
```

Then `herdr server reload-config`. On the Devbox, add them to the container's `~/.config/herdr/config.toml`: Moshi and
`ssh devbox` attach to the herdr server there, whose keybindings apply. Without keybindings the actions still run as
`herdr plugin action invoke devbox.worktrunk.<action>`.

#### herdr's own create and remove

A plugin cannot intercept herdr's built-in worktree actions — its new-worktree key, the sidebar's right-click menu,
Moshi's Control mode, `herdr worktree create` — so the plugin follows up on them through herdr's events instead:

- **`worktree.created`**: a split opens below the new workspace's first pane and runs `wt herdr --adopt` there, focused
  only when the new workspace is (a menu create; a background one from Moshi never takes the focus). A branch herdr
  has just cut from the default branch — no upstream, still at its tip, never moved, its worktree untouched — is moved
  onto the freshly pulled default branch, by fast-forward only and over the Devbox's HTTPS fetch; then worktrunk's
  creation hooks run (`wt hook pre-start`, `post-start`, `post-switch`), asking for project hook approval in that split.
  It closes on success and stays up on a failure.
- **`worktree.removed`**: herdr removes the checkout and always keeps the branch; the plugin runs
  `wt remove --no-hooks <branch>`, which deletes it when it is merged into the default branch (by content, so a
  squash-merged pull request counts once the local default branch has it) and keeps it otherwise. Never the default
  branch, never a branch another worktree still has checked out. worktrunk's remove hooks do not run: the worktree
  they would run in is gone.

What the built-in create still cannot do is refuse up front: the worktree exists before the plugin hears of it, so a
dirty default branch or a pull that is not a fast-forward only leaves the new branch where herdr cut it (the split
says so). Its worktrees also live under herdr's `worktrees.directory` (`~/.herdr/worktrees/<repo>/<branch>`), not
worktrunk's path template; worktrunk manages them all the same. `wt herdr` and the plugin's create, switch and open
use `herdr worktree open`, which raises no `worktree.created`, so nothing is set up twice.

herdr reads a plugin's manifest only when linking it, so the installers relink whenever the installed manifest differs
from the one last linked (`.linked-herdr-plugin.toml` beside it), keeping its enabled state; a plugin with the same id
registered from anywhere else — a development `herdr plugin link` of the repo — is left alone. Plugin commands run in
the herdr server's environment, not a pane's: on the laptop that is the shell that started herdr, unfenced, so an agent
that runs `herdr plugin action invoke` gets your own git identity for the hooks and merge it triggers (the same reach
`herdr pane run` into one of your panes already gives it, [Security](security.md#%EF%B8%8F-accepted-limits)). Third-party worktrunk plugins
(herdr-worktrunk, herdr-worktree, trunkr) were evaluated and not adopted: none pulls the default branch before
creating or fetches over the Devbox's HTTPS transport, and they need fzf, Go or an unlocked `cargo build`.

## 🧩 Adding a tool

### 1. Pin the version

Add `ARG <TOOL>_VERSION=<version>` next to the others in the `Dockerfile`, under a
`# renovate: datasource=<datasource> depName=<tool> [packageName=<owner/repo>] [versioning=<scheme>]` line naming where
it is released (usually `github-releases` and the upstream repository), so [Renovate](#-updates) bumps it.

### 2. Add one install block

`curl -fsSL` to a temp dir, verify it, `install -m 0755` into `/usr/local/bin`. In order of preference: upstream's
checksum file (`sha256sum -c`); else, for a GitHub release asset, the SHA-256 GitHub records for it — the release API's
`digest` field, as `herdr` does; else a signed package repository, its key fingerprint pinned, as the Docker CLI does
(download.docker.com publishes no checksum for its static tarball).

> [!CAUTION]
> Never invent a hash: every value checked against comes from upstream or GitHub at build time, or is a fingerprint the
> vendor publishes. The one exception is nvm's installer, pinned by tag over TLS only: upstream publishes no checksum
> file or asset digest for it, and nvm then checks Node against nodejs.org's `SHASUMS256.txt`. Don't widen it.

### 3. Add a doctor probe

Add a probe to `doctor`'s list in `cli/lib/doctor_host.sh` if the version matters, then run
`make build` and commit `cli/` with the regenerated `bin/devbox`.

### 4. Deploy and rebuild

```bash
./bin/devbox deploy <workstation> && ssh <workstation> 'cd ~/devbox && ./bin/devbox rebuild'
```

### Host-specific tweaks

Host-specific tweaks go in `docker-compose.override.yml`: every `bin/devbox` command loads it (as a bare `docker compose`
does), gitignored, so extra mounts, env vars or resource limits stay local to one workstation. Its sibling
`docker-compose.tailnet.yml` is `docker setup`'s, not yours: the hosts entries for `DEVBOX_TAILNET_ALLOW`
([Docker](docker.md#2-the-boundary)), which only `bin/devbox` commands load.

---

## ❓ FAQ

### Can I `apt-get install` something inside the container?

No — `dev` has no root or sudo, by design: the image records what exists. Add it to the `Dockerfile` and rebuild; for
throwaway tools use `pnpm dlx` or `python3 -m venv`.

### Can I run Docker inside the Devbox?

Yes, via a second rootless daemon owned by a dedicated user — see [Docker](docker.md). The host's root socket stays
unmounted; nesting is impossible: rootless docker needs setuid helpers `newuidmap`/`newgidmap`, ruled out by
`cap_drop: [ALL]` and `no-new-privileges`.

### Does `rebuild` destroy my data?

No — the image rebuilds from scratch; `/home/dev` is a host bind mount, untouched. Only things installed _into the
image_ disappear.

### Why are Claude Code, `omp`, Codex and `moshi-hook` not pinned in the image?

So updates work without a rebuild: `bootstrap` installs each into `~/.local/bin` only if absent, never overwriting an
install already there — a build-time pin would be shadowed on `PATH` and falsified by self-update anyway.
`ARG <TOOL>_VERSION`'s only four exceptions, and all still verified: `moshi-hook` against upstream's `checksums.txt`,
OMP against GitHub's digest for its release asset — each fetched directly, since OMP's installer never checks and
`moshi-hook`'s skips the check whenever it can't run it — Claude Code by its own installer, against its manifest's
checksum, and Codex by its own, against the release's SHA-256 digests.

### A different Node version for one project?

`nvm use 24` switches to the previous LTS the image ships. `nvm install <version>` works normally — writes to `/opt/nvm`,
writable by `dev`, persisting until the next rebuild. Pin the default by bumping `NODE_VERSION`.

### A different Rust or Ruby version for one project?

Rust: a `rust-toolchain.toml` in the repo makes rustup fetch that toolchain into `/opt/rustup` on first use. Ruby has no
version manager in the image — bump `RUBY_VERSION` and rebuild.

### `starship` prompt is missing over `ssh devbox '<cmd>'`?

Expected — prompt, aliases and nvm loading are interactive-guarded in `home/.bashrc.d/devbox.sh`. `PATH` isn't guarded,
so tools still resolve.

### `<TAB>` completes nothing but file names?

The image predates `bash-completion`: `./bin/devbox rebuild`. Still nothing in a new shell? Your `~/.bashrc` lost the
skeleton's `bash_completion` block, which is what loads it in non-login shells: compare it with `/etc/skel/.bashrc`.
See [Shell completion](#-shell-completion).

### `nvm is not compatible with the "NPM_CONFIG_PREFIX" environment variable` on every login?

Something exported `NPM_CONFIG_PREFIX` (an earlier `home/.bashrc.d/devbox.sh` did), and nvm's `nvm_die_on_prefix`
refuses the default Node. `unset NPM_CONFIG_PREFIX` clears the shell; fix with `--prefix` on each `npm i -g` call.

### Why not install the skills for every agent with `--agent '*'`?

It symlinks them into ~45 per-agent dotdirs (`~/.aider-desk/skills`, `~/.astrbot/data/skills`, etc.) for tools not
installed here, reporting `Failed to install 2` for two rejecting global installs. `--agent universal` writes only
`~/.agents/skills`; add `--agent claude` for one reading its own directory.

### Does `agent-browser` need `--no-sandbox` here?

No — it launches and drives Chrome headless as `dev` with `cap_drop: [ALL]` unchanged, verified via `agent-browser open`
plus `snapshot`. Headed mode needs the omitted GTK packages and a virtual display.

### Why does OMP not see an MCP server Claude Code has?

OMP reads no `~/.claude.json` since 19.3. Add the server to `~/.omp/agent/mcp.json`, with the
`!~/.local/bin/mcp-token --raw <name>` header when it needs a token ([MCP server tokens](#-mcp-server-tokens)); an entry
OMP's migration copied from Claude Code lacks that header and connects without it.

### Do the skills survive a rebuild?

Yes — `~/.agents/skills` is on the bind mount. Only Chrome's shared libraries live in the image, rebuilt with it.
`npx skills update` keeps each skill at the ref recorded in `~/.agents/.skill-lock.json` (verified with skills 1.5.26
and 1.7.1), so it changes nothing here; to move a skill, bump its pin in `container/skills.sh` and re-run
`./bin/devbox skills`.
