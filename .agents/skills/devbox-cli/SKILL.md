---
name: devbox-cli
description: Drives ./bin/devbox, the one CLI for the Devbox workstation and the laptop - working out which machine a command must run on and how to reach it (directly, or `ssh <workstation> 'cd ~/devbox && ./bin/devbox ...'`), which commands are read-only, which are pane-safe and which kill live SSH sessions or need sudo or a human answer, reading its exit status and [OK]/[WARN]/[ERROR] output, and changing the CLI itself (cli/bashly.yml, cli/commands/, cli/lib/, make build). Use this whenever someone asks to run, check, restart, update or inspect the Devbox - doctor, sessions, logs, keys, start, stop, rebuild, bootstrap, hook, update, skills, env, deploy, sync omp, sync claude, sync identities, agent install, install, completions, docker setup, broker setup, broker key - hits "This is a workstation command" or "This is a laptop command", gets "Refusing to continue with live sessions", or wants to add or change a Devbox subcommand or flag.
---

# Devbox CLI

`bin/devbox` is one bashly-generated CLI for both machines: workstation commands drive the container's Docker
daemon, laptop commands push state into it, and every command is side-guarded. Drive it rather than reproducing its
steps by hand (raw `docker compose`, raw `rsync`): the commands carry preflights and guards a hand-typed equivalent
skips.

Full reference: `docs/cli.md`. For flags, trust `./bin/devbox <command> --help` over memory - it is generated from the
same `cli/bashly.yml` the command runs. Which apply step a change needs (`start` vs `rebuild` vs `bootstrap`) is the
`devbox-deploy` skill's; fixing what `doctor laptop` reports is `devbox-laptop`'s.

## 1. Where am I, and how do I reach the right side

Decide before running anything: `uname -s`, plus `/.dockerenv` for the container.

| You are on                                                                                              | Run directly                                                                                                                                                   | Reach the other side                                                                              |
| ------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------- |
| macOS laptop, in the repo checkout                                                                      | `deploy`, `sync omp`, `sync claude`, `sync identities`, `agent install`, `doctor`                                                                              | `ssh <workstation> 'cd ~/devbox && ./bin/devbox <cmd>'`                                           |
| Linux workstation, `~/devbox`                                                                           | `env`, `start`, `stop`, `rebuild`, `bootstrap`, `skills`, `sessions`, `logs`, `hook`, `update`, `keys`, `docker setup`, `broker setup`, `broker key`, `doctor` | none needed - the laptop commands are the user's to run                                           |
| Inside the container (`/.dockerenv`, `DEVBOX_ENV=devbox` in an agent session: herdr pane, `ssh devbox`) | nothing - every command refuses                                                                                                                                | none, by design: the sandbox does not drive its own host. Give the user the exact command instead |

`install` and `completions` run on either machine.

- **The workstation alias is per-laptop and never in the repo.** Resolve it as `devbox deploy` does: `$DEVBOX_HOST`,
  else `DEVBOX_HOST=` in `.push.env` at the repo root (gitignored). Neither set: ask - never guess a hostname. The
  remote checkout is `$DEVBOX_REMOTE_PATH`, default `~/devbox`.
- **Over `ssh`, call `./bin/devbox`, not `devbox`.** A non-interactive `ssh` has no `~/.local/bin` on its PATH, so the
  bare name is missing there even when `install` succeeded.
- **`sync` talks to the container, not the workstation:** its host is `$DEVBOX_SSH_HOST` / `.push.env`, then `devbox`.
- A side-guard refusal (`This is a workstation command: ...`, `This is a laptop command: ...`) means re-route, not
  work around: the guard is what keeps a laptop `start` from driving the wrong Docker daemon.
- Every `ssh`/`rsync` from the laptop authenticates through the 1Password SSH agent. A hang or `Permission denied
(publickey)` is usually 1Password locked or awaiting approval - tell the user, don't retry in a loop.

## 2. Command map by intent

| Intent                                           | Command                            | Side        | Effect on live sessions / who may run it                                                                                                                                                                                                                                                                                                                                                    |
| ------------------------------------------------ | ---------------------------------- | ----------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Is everything healthy                            | `doctor` (`host`/`laptop` implied) | either      | read-only                                                                                                                                                                                                                                                                                                                                                                                   |
| Who is connected; why did a session drop         | `sessions`                         | workstation | read-only                                                                                                                                                                                                                                                                                                                                                                                   |
| Why did the container fail to start              | `logs` (last 100 lines)            | workstation | read-only - never `--follow`/`-f` from an agent: it does not return                                                                                                                                                                                                                                                                                                                         |
| Which identity keys are installed                | `keys`                             | workstation | read-only                                                                                                                                                                                                                                                                                                                                                                                   |
| Re-apply in-container user setup                 | `bootstrap`                        | workstation | pane-safe (`docker compose exec`)                                                                                                                                                                                                                                                                                                                                                           |
| Restart / upgrade `moshi-hook`                   | `hook`, `hook --update`            | workstation | pane-safe                                                                                                                                                                                                                                                                                                                                                                                   |
| Upgrade OMP, Claude Code, Codex and `moshi-hook` | `update`                           | workstation | pane-safe (runs `omp update`, `claude update`, `codex update`, then the hook); no rebuild or recreate, applies no repo change (that is `start`); one failed updater doesn't stop the others, exit status counts failures                                                                                                                                                                    |
| Install optional agent skills + agent-browser    | `skills`                           | workstation | pane-safe; ~180 MB on first run                                                                                                                                                                                                                                                                                                                                                             |
| Create or resync `.env` (`BIND_ADDR`, uid/gid)   | `env`                              | workstation | edits `.env` only; never clobbers it                                                                                                                                                                                                                                                                                                                                                        |
| Apply a repo change: build and start             | `start`                            | workstation | kills sessions **if** compose recreates; a no-op `start` never asks. Not `update`: that upgrades the agent tools, not the container                                                                                                                                                                                                                                                         |
| Cache-free image                                 | `rebuild`                          | workstation | always recreates - kills sessions                                                                                                                                                                                                                                                                                                                                                           |
| Stop the Devbox                                  | `stop`                             | workstation | kills sessions and takes the box offline - only on explicit request                                                                                                                                                                                                                                                                                                                         |
| Ship the runtime files                           | `deploy [HOST] [--start]`          | laptop      | allowlist only (`bin/`, `container/`, `home/`, `host/`, `Dockerfile`, `docker-compose.yml`, `.env.example`) incl. uncommitted edits; `--delete-excluded` prunes every other remote file but `.env`, `data/`, `docker-compose.override.yml`, `docker-compose.tailnet.yml`, `.git/`; needs GNU rsync on the laptop; `--start` as `start`                                                      |
| Apply the repo's OMP preset                      | `sync omp`                         | laptop      | replaces the laptop's and the Devbox's whole `config.yml` (one `.bak` kept on each)                                                                                                                                                                                                                                                                                                         |
| Apply the repo's Claude Code preset              | `sync claude`                      | laptop      | merges, never copies: keeps keys the preset does not set (hooks, status line), replaces the rule lists whole (one `settings.json.bak` kept on each); needs `jq`                                                                                                                                                                                                                             |
| Push the identity registry                       | `sync identities`                  | laptop      | validates locally, copies, re-runs bootstrap there                                                                                                                                                                                                                                                                                                                                          |
| Laptop agent git override                        | `agent install`                    | laptop      | idempotent; installs the omp/claude/codex launchers and rewrites `~/.codex/rules/devbox.rules`; reports whether each agent resolves to its launcher; prints the manual steps left                                                                                                                                                                                                           |
| `devbox` on the PATH with completion             | `install`                          | either      | idempotent; refuses to replace a real `~/.local/bin/devbox`                                                                                                                                                                                                                                                                                                                                 |
| Provision the rootless project daemon            | `docker setup [--check]`           | workstation | `sudo`, so hand to the user; `--check` only reports what is missing. Restarts the project daemon and every project container when dev's user manager needs it (drop-in changed or manager predates it) - Ubuntu's 5 s stop timeout SIGKILLs slow ones, those without a restart policy need `docker compose up -d`; the Devbox's own sessions survive; a re-run on a current host is a no-op |
| Install the GitHub App token broker              | `broker setup [--check]`           | workstation | `sudo`, so hand to the user; asks before writing `apps.conf` (the App ids and API URLs it will trust); `--check` reports only                                                                                                                                                                                                                                                               |
| Import an App private key into the broker        | `broker key <slug>`                | workstation | `sudo` plus the PEM pasted on its terminal - a human step, never an agent's: `ssh -t <workstation> 'cd ~/devbox && sudo ./bin/devbox broker key <slug>'`                                                                                                                                                                                                                                    |
| A shell in the container                         | `shell`                            | workstation | interactive - from an agent use `ssh devbox '<cmd>'` instead                                                                                                                                                                                                                                                                                                                                |

## 3. Guards an agent must leave in place

**Live sessions.** `start` (when it recreates), `rebuild` and `stop` count established SSH connections first. With a
terminal they prompt; without one - every agent tool call, and `deploy --start`'s `ssh -t` from a TTY-less caller - they
stop with `[ERROR] Refusing to continue with live sessions - re-run with --force.` That refusal is the correct outcome,
not an obstacle. Those sessions are the user's herdr panes, often agents mid-task, and a recreate drops them with no
client-side message. So: run `sessions`, report how many are connected and what the pending step is, and let the user
choose. Add `--force` only after an explicit go-ahead that names the cost.

**Interactive prompts an agent cannot answer.** `sudo` (`docker setup` and `broker setup`, `--check`
included, and `broker key`) wants a password, `broker setup` asks before writing `apps.conf`, `broker key` reads a
private key nobody should hand an agent, and `docker setup` handed to `ssh` as a command fails even with `-t`. Tell the user to `ssh <workstation>` and run
`cd ~/devbox && sudo ./bin/devbox docker setup --check` there, and pick up from its output.

**Flags that remove a safeguard.** `sync omp --allow-unguarded` ships a config without the `bash:` guardrail block
the installers seeded; `deploy` ships uncommitted edits and deletes every remote file outside its allowlist. Both need the user's say-so
when the consequence is not what they asked for. `sync claude` has no such flag: its merge cannot drop the live rules. There is no `sync codex`: Codex's rules file is ours alone, rewritten by `bootstrap` and `agent install`.

## 4. Reading results

- **Exit status is the verdict.** Every command exits non-zero on failure; `[ERROR]` lines exit 1 on the spot.
- `[INFO]`/`[OK]` go to stdout, `[WARN]`/`[ERROR]` to stderr - capture with `2>&1` or a failure looks silent. Colour
  escapes are always emitted (no TTY detection); read past them.
- `doctor` runs every check, prints each failed one as `[WARN]`, then ends with `[ERROR] N check(s) failed.` or
  `[OK] All checks passed.` Report the named failures, not just the count. The registry check failing on either side
  skips everything identity-derived - fix it first (`devbox-identities check` prints why).
- `doctor host` also checks Codex: `codex --version` is one of the toolchain probes, `codex` must resolve through a
  symlink to `codex-launcher`, `~/.codex/rules/devbox.rules` must equal the repo's (else `bootstrap`) and
  `/etc/codex/config.toml` must exist (else `rebuild`: without it every Codex command fails in its own sandbox).
  `doctor laptop` checks the `codex` → launcher symlink and that `codex-launcher` and `~/.codex/rules/devbox.rules`
  match the templates.
- Common one-line failures: `Missing .../.env` -> `./bin/devbox env`; `BIND_ADDR is X but Tailscale reports Y` -> `env`
  then `start`; `bash version 4.2 or higher is required` on macOS -> `brew install bash`; missing `rsync` -> the remedy the
  error prints; `rsync is not GNU rsync` from `deploy` -> `brew install rsync` with Homebrew's bin ahead of `/usr/bin`
  (macOS's openrsync ignores the protect rules and would wipe the workstation's `.env`, `data/` and `.git`). Anything
  else: the FAQ at the end of `docs/cli.md` and `docs/operations.md`.
- Completion misbehaving: `./bin/devbox __complete <words...> ""` prints the raw candidates.

## 5. Changing the CLI itself

`bin/devbox` is generated - never edit it. The sources:

| Change                                       | Edit                                                                    |
| -------------------------------------------- | ----------------------------------------------------------------------- |
| A command, flag, arg, help, side, dependency | `cli/bashly.yml`                                                        |
| A command body                               | `cli/commands/<name>.sh` (nested: `cli/commands/sync/omp.sh`)           |
| Shared code                                  | `cli/lib/` (`compose.sh` session guard, `machine.sh` side filters, ...) |
| Constants every command sees                 | `cli/initialize.sh`                                                     |

- Every new command declares its side in `filters:` - `[host]`, `[laptop]` or `[machine]` (either, never the
  container) - and its `group:`.
- Read a flag with an inner dash through a quoted key: `${args['--allow-unguarded']}`. shfmt rewrites an unquoted one
  into arithmetic, a key bashly never sets; `make lint` catches it.
- Log with `log_info`/`log_success`/`log_warn`/`log_error`; a check-style command counts with `fail` and ends with
  `finish_checks`, as the doctors do.
- A destructive workstation command calls `guard_ssh_sessions '<action>'` and takes the shared `--force` flag.
- Then, on the laptop (the workstation has no Ruby/bashly): `make build`, `make check`, and commit `cli/` and
  `bin/devbox` together. Smoke-run the command on its side (`--help` first), then `deploy` to make it live there.
- Update `docs/cli.md`, the `AGENTS.md` CLI bullet and this skill in the same change.
