---
name: devbox-laptop
description: Sets up and checks the laptop side of the Devbox - bash >= 4.2 (brew install bash) for the generated ./bin/devbox, private keys only in 1Password, one id_<slug>.pub/signing_<slug>.pub pair per identity in ~/.ssh (plus the fixed Devbox key), the identity registry at ~/.config/devbox/identities.conf, ~/.ssh/config that selects keys through the 1Password agent, gitconfigs signing through op-ssh-sign, the agent git override (./bin/devbox agent install - claude, omp and codex launchers and their PATH line, gh shim, credential helper, rendered agent gitconfigs, Codex guardrail rules), one fine-grained PAT per identity in ~/.config/devbox/secrets.env, the GitHub App credentials, and ./bin/devbox doctor laptop as the acceptance test. Use this whenever someone is onboarding a new laptop or Mac, asks where a key, token or config file lives on the laptop, wants Claude Code, OMP or Codex on the laptop to stop using their identity, finds a private key on disk, sees commits Unverified on GitHub, is adding a new account to the registry, or gets a Devbox doctor laptop warning.
---

# Devbox laptop

Laptop and Devbox share one identity layout; every private half lives on the laptop, in 1Password, served
by its SSH agent. Everything on disk: public key, config, or token. `./bin/devbox doctor laptop` is the
acceptance test - run it, fix what it names, run again; its checks are the phases below.

Prerequisite: bash >= 4.2 - `bin/devbox` is bashly-generated and refuses to start under macOS's /bin/bash 3.2.
`brew install bash`, so `/usr/bin/env bash` finds the Homebrew one first on the PATH. (The launchers, `gh` and `git`
shims, credential helper and `devbox-identities` are not generated and stay bash 3.2 compatible.)

Blocks, rationale: `docs/installation.md` (key, ssh config), `docs/git.md` (identities, agent override, signing).
Read the needed section, not retyped, so a changed default gets picked up, not reintroduced.

A laptop set up with Dotfiles (rozsival/dotfiles, `~/.ssh/config` a symlink into it, `~/.gitconfig` whose first line
names `dot identities`) owns phases 1-3 differently: `id_*`/`signing_*.pub`, the GitHub ssh blocks,
`~/.gitconfig` with its includes and `allowed_signers` are rendered by `dot identities` from `identities.conf` -
fix the registry and re-run it, never edit the output; `Host *`/`<workstation>`/`devbox` are edited in the Dotfiles
repo's `home/.ssh/config`. Phases 4-5 apply unchanged.

## Phase 1 - keys: 1Password items, public halves on disk

One 1Password SSH Key item per identity's authentication key and per identity's signing key, plus the
fixed `devbox` key, each exported as one `.pub` file in `~/.ssh`. `identities.conf` names the slugs; the
file names follow from them:

| file                 | 1Password item              | used by                                                                                                            |
| -------------------- | --------------------------- | ------------------------------------------------------------------------------------------------------------------ |
| `id_<slug>.pub`      | that identity's auth key    | `Host <host>` (plain) or `Match host <host> tagged <slug>` (its own key); the default's also `Host <workstation>`  |
| `signing_<slug>.pub` | that identity's signing key | `~/.gitconfig` `user.signingkey` (default) or `user-<slug>.gitconfig`/`org-<slug>.gitconfig`; GitHub _Signing_ key |
| `devbox.pub`         | Devbox Laptop               | `Host devbox`, `DEVBOX_EXTRA_AUTHORIZED_KEYS` - never the workstation                                              |

Never authorize `devbox.pub` on the workstation: 1Password approves a key per application, so every
`ssh -A devbox` leaves it approved for anything inside the Devbox to sign with. `Host <workstation>` on the
default identity's key does not close this: an approval covers the whole terminal app until 1Password locks,
so any key that app has used since then (`id_<slug>.pub` after a `devbox deploy` or `ssh <workstation>`
included) can sign from the Devbox while an `ssh -A devbox` from it is open; `devbox-docker-firewall` is what
keeps the Devbox off the workstation's sshd. `devbox.pub` is never registered on GitHub.

Auth/signing are separate files: GitHub registers each separately, per account - signing with auth key
verifies locally, shows _Unverified_ on GitHub.

`ssh-keygen -t …` is wrong: it creates a private key on disk - exactly what this layout removes.
`devbox doctor laptop` reporting `private key(s) on disk`: delete if already a 1Password item, else import (1Password →
New item → SSH Key → import), then delete.

The same public keys go into `~/.config/devbox/identities.conf` as `pubkey`/`signing_pubkey` on each
identity's block - see `devbox-setup`, phase 5.

## Phase 2 - `~/.ssh/config`

`Host *` names the 1Password socket as `IdentityAgent`; one plain `Host <host>` block per forge names the
key most identities on it share, `IdentitiesOnly yes` so ssh offers only that key of the ones held; a
`Match host <host> tagged <slug>` block per identity whose key differs, selected by the `ssh -P <slug>` its
`org-<slug>.gitconfig` sets as `core.sshCommand` - no alias `Host` block, ever. `Host devbox` sets
`ForwardAgent no` - a plain connection never carries the agent; only explicit `ssh -A devbox` does. Blocks verbatim:
`docs/installation.md#2-add-the-sshconfig-blocks` for `Host *`/`<workstation>`/`devbox`; the GitHub blocks follow
the pattern in `docs/git.md#-laptop-install` - one `Match … tagged <slug>` per identity with a key of its
own, the plain `Host github.com` block for the rest.

Check: `ssh -G devbox | grep -E 'identityfile|identitiesonly|identityagent'`, then `ssh -T git@github.com`
plus `ssh -P <slug> -T git@github.com` per identity with a tag (`devbox-identities get <slug> tag`) - each
must authenticate with its own registry `pubkey` (`ssh -v` prints `Server accepts key: … SHA256:…`); two
identities may reach the same account.
`devbox doctor laptop` also checks the `Host <workstation>` block (the default identity's `id_<slug>.pub`) and
asks the workstation, without signing, whether it would accept `devbox.pub` - but the repo names no
workstation hostname: set `DEVBOX_HOST` (environment, or `DEVBOX_HOST=<alias>` in `.push.env`, which
`devbox deploy` reads too) or both are skipped. It also flags any leftover `Host <slug>.<host>` block -
aliases are gone; the tag replaces it.

## Phase 3 - gitconfigs

Commits sign through 1Password (`gpg.ssh.program = op-ssh-sign`), signing key named by file so laptop and
Devbox read it alike. Two kinds of block in `~/.gitconfig`, hand-maintained unless Dotfiles renders them, both
checked by `devbox doctor laptop` against a fresh `devbox-identities render …`:

```
~/.gitconfig                    user.signingkey = ~/.ssh/signing_personal.pub, gpg.format = ssh,
                                 commit.gpgsign = true, gpg.ssh.allowedSignersFile = ~/.ssh/allowed_signers,
                                 includeIf gitdir:~/projects/work/ → <dir>/user-work.gitconfig
                                 includeIf hasconfig:remote.*.url:git@github.com:your-org/**       (+ 2 more URL forms)
                                                                  → <dir>/org-work.gitconfig
<dir>/user-work.gitconfig       user.name/email for work (gitdir: - a tree fallback, no ssh tag)
<dir>/org-work.gitconfig        user.name/email for work, core.sshCommand = ssh -P work (hasconfig: - the
                                 org's repos, wherever cloned)
~/.ssh/allowed_signers          one line per identity: <email> <key type> <key>
```

`<dir>` is any directory: the Devbox uses `~/.config/devbox/git`, dotfiles `~/.config/git/identities`.

`devbox-identities org-urls work` prints the four `hasconfig:` patterns for `work`'s `orgs`;
`devbox-identities render user-gitconfig work` / `render org-gitconfig work` print the two files' content -
`org-<slug>.gitconfig` is the only one carrying `core.sshCommand`, so the ssh tag follows the repository's
owner, not the tree it was cloned into.

Check: an empty commit in a throwaway repo under each tree, `git log --show-signature -1` → `Good "git"
signature for <email>` with the _signing_ key's fingerprint.

## Phase 4 - the agent git override

```bash
./bin/devbox agent install
```

Installs the Devbox's bootstrap override, from `home/` templates: `agent-launch` with `claude-launcher`,
`omp-launcher` and `codex-launcher` (`~/.local/libexec/devbox-agent/launchers/{omp,claude,codex}` → their launcher), `gh`
shim, `devbox-git-credential`, `devbox-git-no-ssh`, `devbox-gh-token`, `mcp-token` (an MCP server entry's bearer
header from `MCP_TOKEN_<NAME>` in `secrets.env`), `wt-herdr` (`wt herdr [-n] <branch>`: a
worktree from the freshly pulled default branch, opened in herdr, focused unless `-n`/`--no-focus`; `--open`, `--remove`
and `--merge` for the rest of a worktree's life, `--adopt` for one herdr's own create made), the `devbox.worktrunk` herdr
plugin in `~/.local/libexec/herdr-worktrunk` that puts those on keybindings and follows up herdr's built-in create and
remove (linked into herdr; the keybindings themselves go in your `~/.config/herdr/config.toml`, `docs/toolchain.md`),
and `devbox-identities` - the
registry reader, in `~/.local/libexec` with a `~/.local/bin` symlink, since only the latter is on the PATH
and every checklist tells you to run `devbox-identities check` (`devbox doctor laptop` checks that hop too).
It never writes `~/.config/devbox/identities.conf`: when that file is absent it prints
the `cp` command for it, because the example is valid and would otherwise become the agent's author. Nor
does it edit your shell rc: the launchers directory must come before `~/.local/bin` on the PATH - Claude's and Codex's
native installs own `~/.local/bin/claude` and `~/.local/bin/codex` and re-point them on every update (Codex may also
come from Homebrew, `brew install --cask codex`) - so add the line it prints,
`export PATH="$HOME/.local/libexec/devbox-agent/launchers:$PATH"`, after anything that prepends
`~/.local/bin`, then open a new shell. A dotfiles laptop already has it (`~/.config/bash/env.sh`).

The agent gitconfigs are _rendered_ from the registry, not copied: `~/.config/devbox/git/agent.gitconfig`
plus one `agent-<slug>.gitconfig` per identity claiming a `dir` (all of them - an inherited author is
written out explicitly, or a tree nested inside another identity's would keep the outer bot), directory
locked to mode 500 afterwards. Every Claude Code, OMP or Codex session through a shell after gets HTTPS
remotes, per-operation tokens, a bot author, no signing, a `gh` with no stored login - shell/IDE on same
clones keep SSH remote, 1Password agent, signed commits. Re-run after `git pull` touches `home/` or after
editing `identities.conf`; `devbox doctor laptop` reports drift from a fresh render.

The launchers only cover what resolves `claude`/`omp`/`codex` via PATH - a herdr pane or alias naming the binary
by absolute path (`~/.bun/bin/omp`, `~/.local/bin/claude`, `~/.local/bin/codex`) bypasses them, as does an app or IDE that starts
its own Claude or Codex; use plain `claude`/`omp`/`codex` from a terminal. Proof: `echo $GIT_CONFIG_GLOBAL` prints
`~/.config/devbox/git/agent.gitconfig`; empty means session predates install or bypassed launcher.

`omp update`, `claude update` and `codex update` are safe: the launchers drop their own PATH entries for that subcommand,
so the updater replaces the real install (bun/npm-managed or `~/.local/bin/omp`, `~/.local/bin/claude`, `~/.local/bin/codex`) and
not the launcher. Before that passthrough, an `omp update` wrote the release binary over the launcher and
agent sessions silently fell back to `~/.gitconfig` - SSH remotes, your keys. Re-run
`./bin/devbox agent install` if a session ever reaches for a key; the symlinks are what `devbox doctor laptop`
checks.

`devbox agent install` also seeds `~/.omp/agent/config.yml` when absent from `home/.omp/agent/config.yml`, the
one OMP preset the laptop and the Devbox share: model roles, feature flags and `bash.patterns` denying the
obvious reach past the scoped tokens (`gh auth token|login|…`, keychain reads, force push). An existing config
is never edited; one without a `bash:` block is listed as a manual step (copy the block from
`home/.omp/agent/config.yml`). On a dotfiles laptop `dot setup` seeds the same file first, before OMP ever
starts, and `dot doctor` flags any difference between the live file and this template. It is a guardrail, not
a boundary: on the laptop an agent runs as you and can
still reach your `gh` login or 1Password by other means - `docs/security.md`, accepted limit 7.

It also merges the Claude Code preset, `home/.claude/settings.json` (`model` plus `permissions.deny`/`ask` rules,
the same guardrail as OMP's, written `Bash(<pattern>)`), into `~/.claude/settings.json` when that file is missing or
has no `permissions.deny` - a merge (`jq`, needed on the laptop), because `moshi-hook` and IDE integrations write
`hooks`/`statusLine` there too, with one `settings.json.bak` kept when it changed an existing file. A file that already
has `permissions.deny` is left alone; invalid JSON is listed as a manual step. `./bin/devbox sync claude` re-applies
the preset to the laptop and the Devbox on purpose. Claude Code applies deny/ask to every subcommand of a compound
command and merges permission arrays across settings scopes, so a repository's own `.claude/settings.json` cannot drop
these rules; it is the same guardrail, not a boundary - `docs/security.md`.

The run also rewrites `~/.codex/rules/devbox.rules` from `home/.codex/rules/devbox.rules` - Codex execpolicy rules
(`forbidden`/`prompt`) for the same categories - on every `agent install`, since the file is ours alone: nothing is
seeded or merged, and there is no `sync codex`. Codex loads every `*.rules` in `~/.codex/rules` and the strictest match
wins, so an "always allow" (written to `default.rules`) never lifts a `forbidden`. Prefix rules are coarser than the Claude Code and
OMP globs - a flag later in the line, an assignment or a non-plain `bash -lc` script falls past them, and every
Vercel/Neon invocation prompts. The laptop keeps Codex's own macOS Seatbelt sandbox; the Devbox is where it is off
(`docs/security.md`). To change the rules: edit `home/.codex/rules/devbox.rules`, `make lint`, then `devbox agent
install`.

The Claude desktop app starts sessions no launcher wraps, so the same run appends a `SessionStart` hook to
`~/.claude/settings.json` (beside the herdr, `moshi-hook` and IDE entries; never part of the preset, since the preset
merge replaces arrays whole): `~/.local/libexec/devbox-agent/claude-session-env` runs `agent-launch`'s `agent_fence` and
writes its exports and unsets into the session's `CLAUDE_ENV_FILE`, which Claude Code runs before every Bash command.
Bash commands only - Claude's own process, other hooks and MCP servers keep the app's environment. `devbox doctor
laptop` fails while the entry is missing.

There is no `claude-session-env` for Codex (`shell_environment_policy` could set the git exports but not the `gh` shim's `PATH`, and would need a TOML merge into the desktop app's `config.toml` - not done), so sessions the ChatGPT/Codex desktop app starts are **not** fenced: only a
launcher-started `codex` is (accepted limit 7, `docs/security.md`). They still load `~/.codex/rules/devbox.rules` and
read `~/.codex/AGENTS.md` - the laptop context, which tells an agent with an empty `DEVBOX_ENV` to stop before any git
push or `gh` write. `codex-launcher` also unsets `OPENAI_API_KEY` and `CODEX_API_KEY`, so Codex stays on its ChatGPT
sign-in, and passes `--no-daemon`, so a session never attaches to a shared background server the desktop app started
(that server's environment, not the fence, would apply).

And it tells laptop agents where they run (`container/agent-context apply laptop`). It installs the laptop template as
`~/.config/devbox/agent-context.md` - plus the `devbox-runtime` skill in `~/.agents/skills` with a link in
`~/.claude/skills` (Claude Code; Codex reads `~/.agents/skills` directly), and appends one `@~/.config/devbox/agent-context.md` line to `~/.claude/CLAUDE.md`. Claude Code reads
that file natively. OMP (19.3+) reads nothing under `~/.claude`, so the same run writes `~/.omp/agent/DEVBOX.md`, one
`@~/.claude/CLAUDE.md` line, which OMP loads through `contextFiles.extra` in the shared preset (`./bin/devbox sync omp`
applies it to an existing config), and deletes what OMP's migration copied into `~/.omp/agent` while identical. Codex reads
no `@` imports, so the same run writes `~/.codex/AGENTS.md` as a copy of `~/.claude/CLAUDE.md` with its imports
expanded - re-run it after editing `CLAUDE.md` or a file it imports; a file of yours without the marker comment is left
alone and listed as a manual step, as is a non-empty
`~/.codex/AGENTS.override.md`, which shadows it. Launcher and Claude desktop app sessions also get `DEVBOX_ENV=laptop`. On a dotfiles laptop where `~/.claude/CLAUDE.md` is a symlink, the line lands in
the Dotfiles repo: commit it there.

A session's git config is the file `GIT_CONFIG_GLOBAL` names, so any `git config --global …` in its
process tree rewrites the agent's own identity. The real caller here was `~/.extra` (sourced by
`~/.bash_profile`), whose `git config --global user.name/email` lines ran in every login bash a session
started - five agent commits ended up authored by the laptop owner. Remedies, both applied:
`~/.config/devbox/git/` is mode 500 with 444 files, so such a call now fails with `could not lock config
file`, and the launcher unsets `GIT_AUTHOR_*`/`GIT_COMMITTER_*` and `GIT_CONFIG_COUNT`/`GIT_CONFIG_PARAMETERS`
(they outrank every gitconfig) and refuses to start without a readable agent gitconfig. `devbox doctor laptop`
checks the mode, the `cmp` against the templates, and the `~/.extra` pattern; `./bin/devbox agent install`
repairs a drifted copy. Commits already authored wrongly need `git commit --amend --reset-author` (or
`rebase -x`) plus a force-push.

Same reason, credentials: an IDE terminal hands its shell an askpass program (`GIT_ASKPASS`, VS Code's
`VSCODE_GIT_*`) that answers git with your own GitHub login the moment a helper comes back empty. The
launcher clears it along with `SSH_ASKPASS`, `GITHUB_TOKEN`, the enterprise token variables and
`SSH_AUTH_SOCK` (the session's own `ssh` still finds 1Password via `IdentityAgent`); the agent gitconfig
refuses prompts (`credential.interactive = false`, empty `core.askPass`), and a failing credential helper
answers `quit=1`. A failed App lookup or mint is never cached and never falls back to the PAT: git stops, and
so does the `gh` shim (`devbox-git-credential token` exits 1). `GH_TOKEN` passes through - the `gh` shim
treats an explicit one as deliberate.

## Phase 5 - what the override needs

- `~/.config/devbox/secrets.env` (mode 600, from `devbox agent install`): one `GH_TOKEN_<SLUG>` per identity -
  fine-grained and **read-only** (`metadata`, `contents` read; `issues`/`pull-requests` read if agents search;
  `docs/secrets.md#permissions-per-token`). Never grant a PAT write: any agent can read this file, so a write
  permission there is every agent writing as you. Used by the credential helper for clone/fetch on repos
  without the App and by `gh` for commands naming no repo. Same file and variable names as
  the Devbox, and on neither machine are the `GH_TOKEN_<SLUG>` lines exported (the Devbox's
  `~/.bashrc.d/devbox.sh` unsets them after sourcing): they are read by name, from the file. All three agents log
  in with their own subscription (`/login`, `codex login --device-auth`), so no model key is needed.
- Every identity has an `app` field in `identities.conf` - your personal account included - with
  `<app-dir>/app-id` and `<app-dir>/app.pem` (mode 600): the credential helper mints a repo-scoped installation
  token (cached ≤30 min on tmpfs) for agent git on a repo the App is installed on, and the `gh` shim uses the
  same token for an agent's `pr`/`issue`/`run`/... there, so commits and PRs carry the bot author. The App is
  the only way an agent writes: on a repo without it, push and `gh pr create` fail on the read-only PAT - fix
  by installing the App, never by widening the PAT. The App holds the write set (`contents`, `pull-requests`,
  `issues`, `actions` write; `checks`, `statuses` read; `workflows` write only if agents push
  `.github/workflows/`); a permission change applies only after the installation's owner accepts it and the
  cached token (≤30 min) expires. The laptop's helper mints locally from these files; the Devbox's never reads an
  `app.pem` - it asks the workstation's token broker, which holds the keys (`docs/secrets.md#-github-app-token-broker`),
  so a key on the laptop is a separate custody from the broker's and is revoked separately.

Check: `./bin/devbox doctor laptop` validates every identity's own token (`devbox-gh-token --identity <slug>`,
with `GH_HOST` set to that identity's host, for every identity) against its host, each `app.pem` as a key;
`devbox-git-credential explain <owner>/<repo>` prints `app:<slug>:<installation>` or `pat:<slug>` for a
repo.

## When `devbox doctor laptop` warns

| Warning                                                                       | Meaning and fix                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| ----------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `private key(s) on disk`                                                      | Import to 1Password if missing, delete file (phase 1)                                                                                                                                                                                                                                                                                                                                                                                                                    |
| `<name>.pub … is not held by the 1Password agent`                             | Wrong export, or item disabled; re-export via `ssh-add -L`                                                                                                                                                                                                                                                                                                                                                                                                               |
| `1Password SSH agent not reachable`                                           | Agent off (1Password → Developer → SSH agent) or locked                                                                                                                                                                                                                                                                                                                                                                                                                  |
| `identities.conf: …`                                                          | Registry does not validate (`devbox-identities check`); fix the named block, phase 1/5                                                                                                                                                                                                                                                                                                                                                                                   |
| `~/.ssh/config does not parse: … line N`                                      | Option-name typo; ssh clients die before the agent, 1Password never prompts                                                                                                                                                                                                                                                                                                                                                                                              |
| `Host …: IdentityFile is …`                                                   | Names a private key path or wrong `.pub` (phase 2)                                                                                                                                                                                                                                                                                                                                                                                                                       |
| `~/.ssh/config still has the alias Host <slug>.<host>`                        | Aliases are gone; delete the block - the tag selects the key now (phase 2)                                                                                                                                                                                                                                                                                                                                                                                               |
| `Host devbox: ForwardAgent yes`                                               | Remove it; forward via `ssh -A devbox` when needed                                                                                                                                                                                                                                                                                                                                                                                                                       |
| `user.signingkey is …`                                                        | Points at literal or auth key; use `signing_*.pub`                                                                                                                                                                                                                                                                                                                                                                                                                       |
| `user.email is …` / `user.name is …`                                          | Base `[user]` in `~/.gitconfig` isn't the default identity's; every repo no include claims commits as it - fix it                                                                                                                                                                                                                                                                                                                                                        |
| `includeIf gitdir:… is not configured`                                        | Add the tree's `includeIf "gitdir:…"` (phase 3)                                                                                                                                                                                                                                                                                                                                                                                                                          |
| `… still rewrites remote URLs (url.*.insteadof)`                              | Old alias-era file; replace with `devbox-identities render user-gitconfig <slug>` (phase 3)                                                                                                                                                                                                                                                                                                                                                                              |
| `a <pattern> remote gets '…'`                                                 | Missing or wrong `includeIf "hasconfig:remote.*.url:<pattern>"`; add it with `devbox-identities render org-gitconfig <slug>` (phase 3)                                                                                                                                                                                                                                                                                                                                   |
| `clones still on an SSH alias`                                                | Run the printed `git remote set-url` commands (`devbox-identities alias-remotes` lists them again)                                                                                                                                                                                                                                                                                                                                                                       |
| `clones setting their own user.name/email`                                    | Run the printed `git config --local --remove-section user` commands: a clone's own `[user]` outranks the agent author, so agent commits show as you; your own commits keep the identity from the `~/.gitconfig` includes                                                                                                                                                                                                                                                 |
| `omp`/`claude`/`codex resolves to …, not the launcher`                        | `./bin/devbox agent install`; add its `export PATH=…/devbox-agent/launchers:$PATH` line after whatever puts `~/.local/bin` first (a Homebrew `codex` ahead of the launchers directory needs the same)                                                                                                                                                                                                                                                                    |
| `… is not a symlink to …/<agent>-launcher`                                    | A release binary replaced a launcher symlink; `./bin/devbox agent install`, then `omp update`/`claude update`/`codex update` again                                                                                                                                                                                                                                                                                                                                       |
| `differ from a fresh render of the templates`                                 | `./bin/devbox agent install` (templates or `identities.conf` changed since last install)                                                                                                                                                                                                                                                                                                                                                                                 |
| `the keychain holds an agent token`                                           | Homebrew's `osxkeychain` preempted the helper; erase via `git credential-osxkeychain erase`, reinstall                                                                                                                                                                                                                                                                                                                                                                   |
| `no <slug> token` / `token is rejected`                                       | Fill/re-issue `GH_TOKEN_<SLUG>` in `secrets.env` (phase 5)                                                                                                                                                                                                                                                                                                                                                                                                               |
| `ssh devbox failed` / `ssh <workstation> failed`                              | 1Password locked, or that host's key (`devbox.pub` / the default `id_<slug>.pub`) unapproved for this app                                                                                                                                                                                                                                                                                                                                                                |
| `<workstation> accepts devbox.pub`                                            | In order: authorize `~/.ssh/id_<default>.pub` on the workstation (devbox-setup phase 1's `ssh-copy-id -f -i ~/.ssh/id_<default>.pub -p 2222 <user>@<workstation>`) and point `Host <workstation>` at it (phase 2) until `ssh <workstation> true` passes; only then delete `devbox.pub` from that account's `~/.ssh/authorized_keys`                                                                                                                                      |
| `[<slug>] … with <fingerprint>, not its pubkey <fingerprint>`                 | That identity's `id_<slug>.pub` holds another key than its registry `pubkey`, or its `Host`/`Match` block is missing; re-run the renderer or re-export the `.pub` (phase 1)                                                                                                                                                                                                                                                                                              |
| `agent context: …` / `~/.claude/CLAUDE.md does not import …`                  | `./bin/devbox agent install`. For `contextFiles.extra` or `skills.customDirectories`, run `./bin/devbox sync omp`. For a drifted migration copy in `~/.omp/agent` (`AGENTS.md`, `skills/<name>`), move what is yours into `~/.claude/CLAUDE.md` or `~/.claude/skills` and delete it. For a `~/.codex/AGENTS.md` that is not the link, move your own instructions out, delete it and re-run the install; a non-empty `~/.codex/AGENTS.override.md` shadows it - delete it |
| `… is not a symlink onto …/bin/devbox` / `bash completion … missing or stale` | `./bin/devbox install` from the checkout you want `devbox` to run                                                                                                                                                                                                                                                                                                                                                                                                        |
| `a login shell does not find devbox` / `… does not load bash-completion`      | Add the printed `PATH` line, or `brew install bash-completion@2` and source it from `~/.bashrc`                                                                                                                                                                                                                                                                                                                                                                          |

## What is deliberately not here

- No `op` for tokens: `secrets.env` is plaintext at mode 600 on both machines, by choice; an `op://`
  resolver branch is the documented next step if changed.
- No laptop-side `gh auth` change: your `gh` keeps its OAuth logins; only agent sessions see the login-less
  `GH_CONFIG_DIR` launcher exports.
- Nothing GitHub-facing is registered: it reuses these same public keys, already on both accounts.

## Where the details live

| Topic                                          | File                   |
| ---------------------------------------------- | ---------------------- |
| Key item, ssh config, 1Password                | `docs/installation.md` |
| Both git modes, launcher, helper, signing      | `docs/git.md`          |
| Tokens, App credentials, `secrets.env`         | `docs/secrets.md`      |
| `devbox agent install`, `devbox doctor laptop` | `docs/cli.md`          |
| Workstation/container side of the same setup   | `devbox-setup` skill   |
