# 🔑 Git Identities

> Any number of identities, chosen by directory and generated from one registry, `~/.config/devbox/identities.conf`. The
> Devbox holds no private key for any of them; you (a forwarded 1Password agent) and an agent session (HTTPS,
> per-operation tokens) use them differently.

**Related:** [Secrets](secrets.md) · [Security Model](security.md) · [CLI Reference](cli.md) ·
[Connecting](connecting.md)

---

## 🗺️ Overview

Any number of identities, chosen by directory. Each is a `[slug]` block in `~/.config/devbox/identities.conf`, read by
`devbox-identities`, the one script that turns the registry into everything below. The Devbox holds no private key for
any of them; you and an agent session use them differently.

| Who                                         | Default identity (everywhere)                                                                                           | A second identity (`~/projects/work/**`, org `your-org`)                                                                  |
| ------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| **You** (manual, `ssh -A devbox` or laptop) | SSH `git@github.com:`, forwarded `id_personal.pub` (the host's plain key), author `Your Name <you@example.com>`, signed | SSH `git@github.com:`, forwarded `id_work.pub` (`ssh -P work` tags it), author `Your Name <you@work.example.com>`, signed |
| **Agent session** (`claude`/`omp` launcher) | HTTPS, token from `devbox-git-credential`, author `your-agent <your-agent@users.noreply.github.com>`, unsigned          | HTTPS, same helper, author `your-app[bot] <00000000+your-app[bot]@users.noreply.github.com>`, unsigned                    |

A `dir` in `identities.conf` picks the identity both ways: `includeIf gitdir:` in your own `~/.gitconfig`, the same
prefix in `agent.gitconfig`'s `includeIf` for an agent. Exactly one block omits `dir` — that one is the default,
catching every tree no other block claims; the rest match by longest prefix, so one tree can nest inside another.

Nesting works because of two things the generators do, not because git does it for you. git applies _every_ matching
`includeIf` and the last one read wins, so every identity with a `dir` gets a file of its own — even one that only
inherits the default author, which is then written out explicitly — and the includes are emitted shortest `dir` first,
whatever order the blocks appear in the config. A tree inside another identity's tree therefore ends on its own name,
email, signing key and agent author.

Org includes (`org-<slug>.gitconfig`, below) are separate from this nesting: `hasconfig:remote.*.url:` matches a
remote's URL text, not a directory, so they apply to a repository wherever it lives — and, unlike `gitdir:`, from the
very first `git clone`, since a clone writes the remote before it fetches. Both kinds of `includeIf` land in
`~/.gitconfig`; the tree-based ones are written first, so an org include — when one applies — is read last and wins.

---

## 🗂️ The identity registry

`~/.config/devbox/identities.conf` is the single source. `~/.local/libexec/devbox-identities` (`DEVBOX_IDENTITIES_FILE`
overrides the path) is its one reader on both machines: `~/.ssh/config`, `~/.gitconfig`'s `includeIf` chain,
`allowed_signers`, both agent gitconfigs, and which GitHub token or App a directory gets all come out of it.

> [!IMPORTANT]
> You create the registry by copying `home/.config/devbox/identities.conf.example`; neither `container/bootstrap.sh` nor
> `./bin/devbox agent install` writes it for you — the example is a _valid_ file, so seeding it would quietly make
> `Your Name <you@example.com>` this machine's identity instead of failing the check. Both print the `cp` command while
> it is missing.

Both machines need the _same_ file; `./bin/devbox sync identities` copies the laptop's copy to the Devbox and re-runs
bootstrap so everything derived from it catches up (see [Laptop install](#-laptop-install)).

One `[slug]` block per identity, `slug` lowercase `[a-z][a-z0-9_]*`:

| Field                       | Meaning                                                                                                                                                                                                                                                                                                                                                                                              | Default                                                |
| --------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------ |
| `dir`                       | Directory prefix that selects this identity. Must be absolute or start `~/`, and contain no whitespace — it also becomes a `gitdir:` pattern and a config key, and a relative path resolves differently for git than for the token resolver, so `check` rejects both. Omit on exactly one block — that one is the default, catching every tree no other `dir` matches. Longest matching prefix wins. | none on the default block                              |
| `name`, `email`             | Your git identity in that tree. Required.                                                                                                                                                                                                                                                                                                                                                            | —                                                      |
| `pubkey`                    | The laptop's _public_ authentication key, one line, as in `~/.ssh/id_<slug>.pub`. Devbox only: it holds no private key. Empty disables SSH-as-you for that tree.                                                                                                                                                                                                                                     | empty                                                  |
| `signing_pubkey`            | The matching _public_ signing key. GitHub registers authentication and signing keys separately; signing with the auth key shows _Unverified_.                                                                                                                                                                                                                                                        | empty                                                  |
| `agent_name`, `agent_email` | Author of agent commits in that tree — the identity's App bot, `<app-slug>[bot]` and `<bot-user-id>+<app-slug>[bot]@users.noreply.github.com` (`gh api 'users/<app-slug>[bot]' --jq .id`).                                                                                                                                                                                                           | the default identity's                                 |
| `app`                       | Directory holding the identity's GitHub App `app-id`, plus `app.pem` (mode 600) on the laptop only — on the Devbox the key lives with the workstation's [token broker](secrets.md#-github-app-token-broker) — see [`devbox-git-credential`](#devbox-git-credential). Every identity gets one: PATs are read-only, so it is the only way an agent writes.                                             | none — agents in that tree can only read               |
| `host`                      | Forge host. A GitHub Enterprise host moves the HTTPS rewrite, the API this identity's credentials use, and every `orgs` pattern onto that instance.                                                                                                                                                                                                                                                  | `github.com`                                           |
| `orgs`                      | GitHub owners (orgs or user logins) whose repositories this identity pushes to — space- or comma-separated, spelled exactly as GitHub spells them (matching is case-sensitive). Required for any identity whose `pubkey` differs from its host's plain key, since nothing else would ever select it. See [Cloning](#-cloning).                                                                       | none — the plain key and the default identity's author |

Everything else is derived from the slug alone:

| Derived from the slug | Where                                                                                                               |
| --------------------- | ------------------------------------------------------------------------------------------------------------------- |
| Key files             | `~/.ssh/id_<slug>.pub` / `~/.ssh/signing_<slug>.pub` (see the key files below)                                      |
| ssh tag               | `<slug>`, when its key differs from its host's plain one (`devbox-identities get <slug> tag`, [Cloning](#-cloning)) |
| GitHub token          | `GH_TOKEN_<SLUG>` in `~/.config/devbox/secrets.env` (see [Secrets](secrets.md#-github-cli))                         |
| Generated gitconfigs  | `agent-<slug>.gitconfig` / `user-<slug>.gitconfig` / `org-<slug>.gitconfig` (below)                                 |

> [!TIP]
> **Adding an account is therefore a block in `identities.conf`, a token in `secrets.env`, and the two public keys — no
> code change anywhere.** See [Laptop install](#-laptop-install) and [Secrets](secrets.md#-manual-checklist) for the
> exact steps.

`devbox-identities` is symlinked into `~/.local/bin`, so it answers by name in any shell. `devbox-identities check`
validates the file:

- exactly one default
- no duplicate slugs
- every `dir` absolute and whitespace-free
- `name`/`email` present
- the default identity's `agent_name`/`agent_email` present
- every `orgs` entry a valid GitHub owner name
- no org claimed by two identities on the same host
- an `orgs` entry on any identity whose `pubkey` differs from its host's plain key (otherwise nothing ever selects that
  key)

`check` is what a broken registry fails on: every identity-derived step of `bootstrap` is then skipped as one block, so
a bad edit costs configuration, never SSH access.

`devbox-identities` inspects the resolved registry and prints exactly what `bootstrap` installs:

| Command                                           | Purpose                                                                                      |
| ------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| `devbox-identities list`                          | Inspect the resolved registry                                                                |
| `devbox-identities for <dir>`                     | Inspect the resolved registry — who owns a directory                                         |
| `devbox-identities get <slug> <field>`            | Inspect the resolved registry — one field                                                    |
| `devbox-identities show <slug>`                   | Inspect the resolved registry — every resolved field for an identity                         |
| `devbox-identities org-urls <slug>`               | Inspect the resolved registry — the four `hasconfig:` patterns for an identity's `orgs`      |
| `devbox-identities alias-remotes`                 | Inspect the resolved registry — old clones left on a `git@<slug>.<host>:` remote             |
| `devbox-identities local-user-overrides`          | Inspect the resolved registry — clones whose own `.git/config` sets `user.name`/`user.email` |
| `devbox-identities render ssh-config`             | Print exactly what `bootstrap` installs                                                      |
| `devbox-identities render agent-gitconfig [slug]` | Print exactly what `bootstrap` installs                                                      |
| `devbox-identities render user-gitconfig <slug>`  | Print exactly what `bootstrap` installs                                                      |
| `devbox-identities render org-gitconfig <slug>`   | Print exactly what `bootstrap` installs                                                      |
| `devbox-identities render allowed-signers`        | Print exactly what `bootstrap` installs                                                      |

---

## 📥 Cloning

Plain GitHub URLs, chosen by directory, from a pane with the 1Password agent forwarded (`ssh -A devbox`, next section):

```bash
git clone git@github.com:<your-github-username>/<repo> ~/projects/<your-github-username>/<repo>  # default identity
git clone git@github.com:<org>/<repo> ~/projects/work/<repo>                                       # work identity - <org> in its `orgs`
```

No alias host, ever — the remote is the same text whichever identity clones it. Two independent things key off that text
and pick the right identity, both live from the very first clone:

- **Which key SSH offers.** `org-work.gitconfig` sets `core.sshCommand = ssh -P work` for this repository, which selects
  `Match host github.com tagged work` in `~/.ssh/config` — `id_work.pub`, not the host's plain key. Only an identity
  whose key differs from the plain one gets a tag (`devbox-identities get work tag`; empty means no tag, and none
  needed).
- **Which author and signing key sign it.** `~/.gitconfig`'s `includeIf "hasconfig:remote.*.url:<pattern>"` (one per URL
  form git accepts for a GitHub remote — `git@github.com:<org>/**`, `git@github.com:/<org>/**` (the form JetBrains IDEs
  clone with), `ssh://git@github.com/<org>/**`, `https://github.com/<org>/**`, from `devbox-identities org-urls work`)
  loads `org-work.gitconfig`. `hasconfig:` matches the remote URL the clone itself writes, before the first fetch —
  unlike `includeIf gitdir:`, which only starts matching once the directory already exists.
- Matching is exact text, case-sensitive: `orgs = your-org` in `identities.conf` must be spelled exactly as GitHub
  spells the owner (`ApiTreeCZ`, not `apitreecz`).
- Directory-independent: an org's repository gets that org's identity wherever it is cloned to. The `dir` prefix only
  matters as a fallback — an identity's own non-org repositories inside its tree.

`gh repo clone` works the same way for every identity — `gh config` sets `git_protocol ssh`, and the URL it clones with
is the same `git@github.com:<owner>/<repo>` either way.

Confirm which identity a repo picked up (your manual identity in `~/.gitconfig`, not an agent session's — see [Agent
sessions](#-agent-sessions)):

```bash
cd ~/projects/work/<repo>
git config user.email        # you@work.example.com
git config user.signingkey   # /home/dev/.ssh/signing_work.pub
git config core.sshCommand   # ssh -P work
git remote -v                # git@github.com:<org>/<repo> - no alias host
```

---

## 🚪 Manual work on the Devbox — the escape hatch

The Devbox generates and holds no private GitHub key. A push, signed commit, or cloning a private repo as _you_ borrows
the laptop's running 1Password agent, forwarded for one connection:

```bash
ssh -A devbox
```

`container/sshd_config` sets `AllowAgentForwarding yes` for this. The Devbox's `~/.ssh/config` (`bootstrap`, rendered
from `identities.conf` by `devbox-identities render ssh-config`) has one plain `Host <host>` block per forge naming the
key most identities on it share (`IdentityFile` + `IdentitiesOnly yes`), plus a `Match host <host> tagged <slug>` block
per identity whose key differs, selected by the `ssh -P <slug>` an org's `core.sshCommand` passes — so `ssh` offers
exactly one key, never whichever the forwarded agent happens to list first.

Without `-A`, a manual `git push` or signed commit fails on purpose — no key to answer. Plain `ssh devbox` and
`./bin/devbox shell` do **not** forward the agent: the laptop's `Host devbox` block keeps it off — only an explicit
`ssh -A devbox` does. Moshi connects from its own device, where the laptop's 1Password agent does not exist.

> [!WARNING]
> **Accepted limit.** For that connection's lifetime the forwarded socket is open to every process in the Devbox, not
> just the shell you forwarded it into. Git in an agent session can't use it (fenced to HTTPS); a raw `ssh` from
> anything else can. 1Password approves per key and per application, not per use, so a key your terminal app is
> already approved for signs without a prompt. See [Security Model](security.md#-accepted-limits).

---

## 🤖 Agent sessions

Every agent session — a Claude Code or OMP process started through its launcher, and everything it shells out
to (`gh`, `wt`, `lazygit`, git itself) — runs under five exports the launcher sets for its process tree, before
`exec`-ing the real binary. Both launchers (`claude-launcher`, `omp-launcher` in
`~/.local/libexec/devbox-agent`, each reached as `claude`/`omp` through a symlink) are three lines around one
shared body, `agent-launch`, so the agents can never drift apart:

| Export                | Value                                  | What it does                            |
| --------------------- | -------------------------------------- | --------------------------------------- |
| `GIT_CONFIG_GLOBAL`   | `~/.config/devbox/git/agent.gitconfig` | replaces `~/.gitconfig`, not merged     |
| `GIT_SSH_COMMAND`     | `…/devbox-git-no-ssh`                  | refuses every SSH remote, exit 255      |
| `GIT_TERMINAL_PROMPT` | `0`                                    | missing credential errors, never hangs  |
| `GH_CONFIG_DIR`       | `~/.config/devbox/gh`                  | `gh` sees no login: shim token, or none |
| `PATH`                | launcher's directory and its `fenced/` | puts the `gh` and `git` shims in front  |

Nothing outside that process tree sees any of it — a clone opened in a pane or IDE keeps its SSH remote, forwarded
agent, signed commits.

It also clears what the shell that started it may carry for you: an IDE terminal's askpass (`GIT_ASKPASS`,
`SSH_ASKPASS`, VS Code's `VSCODE_GIT_*` — it answers git's credential prompts with your own GitHub login), your
`GITHUB_TOKEN`, `GH_ENTERPRISE_TOKEN` and `GITHUB_ENTERPRISE_TOKEN`, `SSH_AUTH_SOCK` (a forwarded agent on the Devbox;
on the laptop the session's own `ssh` still reaches 1Password through `IdentityAgent`), and `GIT_CONFIG_COUNT`/
`GIT_CONFIG_PARAMETERS`, which outrank every config file. `GH_TOKEN` stays: the `gh` shim honours an explicit one as a
deliberate choice. Clearing is a default, not a boundary — a forwarded agent's socket is still under `~/.ssh/agent/`
(OpenSSH >= 10.1), on the bind mount, for anything that looks ([accepted limit 2](security.md#-accepted-limits)).

`GIT_CONFIG_GLOBAL` beats `includeIf` via `GIT_CONFIG_COUNT`/`GIT_CONFIG_KEY_*`, which ignores `includeIf gitdir:` and
can't follow the repo tree like `agent.gitconfig`'s `includeIf`. Pointing `GIT_CONFIG_GLOBAL` at a file that itself
`includeIf`s a second makes the rule work under an env override.

> [!NOTE]
> A repository's own `.git/config` `user.email` wins over `GIT_CONFIG_GLOBAL` — local always outranks global in git.
> Stock git behavior.

### Children with a filtered environment

A tool inside a session can start a child process with an environment of its own choosing. OMP's Python eval kernel
passes on an allowlist (`PATH`, `HOME`, `SSH_AUTH_SOCK`, `LC_*`, `XDG_*`, `PI_*` …) and drops all five exports: git
there reads `~/.gitconfig` and commits under your name, and `gh` gets the read-only PAT, or on the laptop without
`GH_CONFIG_DIR` your own login. `PATH` is the one part such a filter keeps, so the fence travels on it:
`agent_fence` also prepends `~/.local/libexec/devbox-agent/fenced`, which holds a `git` shim and is on no other `PATH`
— not your own shell's on either machine, not `devbox.sh`'s. When `GIT_CONFIG_GLOBAL` is unset, the `git` shim and the
`gh` shim (on finding `fenced/` on the `PATH`) run `agent_fence` again before the real binary, so git commits as the
bot and `gh` takes the App token again. A `GIT_CONFIG_GLOBAL` that is set to anything else, a test suite's
`/dev/null` say, is a choice and stays. A child that also rebuilds `PATH` from scratch is out of reach of this.

OMP's selective-commit helper (eval `commit`, `/commit`) never runs `git` for the commit itself: it reads the
configuration through gitoxide, which loads `~/.gitconfig` and ignores `GIT_CONFIG_GLOBAL`, then sets
`GIT_AUTHOR_*`/`GIT_COMMITTER_*` to your identity and asks for a signature
([can1357/oh-my-pi#19819](https://github.com/can1357/oh-my-pi/issues/19819)). The signing step then runs under the
fence, without your `gpg.format ssh`, and fails — the only thing that stopped those commits; with signing off they land
as you. The OMP preset therefore sets `commit.enabled: false` until that is fixed.

### Claude desktop app

The Claude desktop app starts its sessions itself, from launchd's environment, so no launcher runs and git and `gh`
would act as you. On the laptop `./bin/devbox agent install` therefore also adds a `SessionStart` hook to
`~/.claude/settings.json`: `~/.local/libexec/devbox-agent/claude-session-env` sources `agent-launch`, runs the same
`agent_fence` the launchers run, and writes its exports and unsets (plus `DEVBOX_ENV=laptop` and guarded `PATH`
prepends for the `gh` and `git` shims) into the session's `CLAUDE_ENV_FILE`, which Claude Code runs before every Bash command. The
entry is appended next to the herdr, `moshi-hook` and IDE ones, never in the preset: `sync claude` replaces arrays
whole. Under a launcher it writes the values the session already has.

It covers Bash commands only — git, `gh`, `wt` run by the agent. Claude Code's own process, its other hooks and MCP
servers keep the app's environment, and so does anything the app itself runs outside the Bash tool. Without a readable
`agent.gitconfig` the hook writes nothing and fails, so `DEVBOX_ENV` stays empty and the agent stops before any push.
`devbox doctor laptop` fails while the entry is missing.

### Read-only by install

`~/.config/devbox/git/` is a directory of mode 500 holding both gitconfigs at 444, because `GIT_CONFIG_GLOBAL` points
_into_ it: a `git config --global …` anywhere in a session rewrites the agent's own configuration. That is not
hypothetical, and it needs no agent — on this laptop `~/.bash_profile` sources `~/.extra`, which ends in

```bash
git config --global user.name "$GIT_AUTHOR_NAME"
git config --global user.email "$GIT_AUTHOR_EMAIL"
```

so _every login bash started inside a session_ stamped the owner's name and email into `agent.gitconfig`, and five
commits in a personal repo carried it before anyone looked. git creates a lock file beside the config it rewrites, so a
directory without write permission turns that into an immediate `error: could not lock config file` — loud, at the
offending call, instead of silent drift. Reading is unaffected. Fix the dotfile too (the
`GIT_AUTHOR_*`/`GIT_COMMITTER_*` assignments above those lines serve your own shell perfectly well);
`./bin/devbox doctor laptop` flags the pattern. The launcher additionally `unset`s `GIT_AUTHOR_NAME`,
`GIT_AUTHOR_EMAIL`, `GIT_COMMITTER_NAME` and `GIT_COMMITTER_EMAIL`, which outrank every configuration file, and refuses
to start at all if the gitconfig is missing — no session may run without an identity, because that is what invites
something to set one. Both sides of `doctor` check the mode and compare the files against the repo templates; the
installers (`./bin/devbox agent install`, `./bin/devbox bootstrap`) lift the mode, regenerate, and lock it again.

### Updates: `omp update`, `claude update`

`omp update` picks what to replace by looking `omp` up on the `PATH`, and takes over whatever it finds — a plain file in
place, a symlink through its target. Every launcher is on that `PATH`, so each drops its own entries for `update`: any
lookup then lands on the real install — bun/npm-managed or `~/.local/bin/omp` for OMP, the native install's
`~/.local/bin/claude` for Claude Code — which is what the updater must replace. The same passthrough covers
`claude update`; Claude's background auto-update re-points `~/.local/bin/claude` itself, which is exactly why no
launcher symlink ever lives there. The other
exports still apply, so a prompt that is literally `update` runs fenced, with a token-less `gh`, not as you.

Belt and braces, because the failure was silent: `claude` and `omp` are **symlinks** to their launchers
(`~/.local/libexec/devbox-agent/<agent>` on the Devbox, `~/.local/libexec/devbox-agent/launchers/<agent>` on the
laptop), never files named after the tool. An argv shape the passthrough does not recognise therefore hits omp's own
refusal to replace a script behind a symlink — a one-line error — instead of a release binary landing on top of the
launcher, which leaves agent sessions on your `~/.gitconfig`, with SSH remotes and your keys. `./bin/devbox doctor`
checks, on either side, that the symlinks are still symlinks.

### `agent.gitconfig`

- **Author**: the identity's App bot (`<app-slug>[bot]`), since the App's token is what pushes and the author is visibly
  not you.
- **Co-author**: `devbox.coauthor` (your own `name <email>` for the repository's owner or tree) and the
  `devbox-coauthor` hook that puts it in a `Co-authored-by:` trailer on every agent-authored commit —
  [Co-author](#co-author).
- **Unsigned**: `commit.gpgsign = false`, `tag.gpgsign = false` — keys are yours, out of an agent's reach.
- **HTTPS rewrite**: one `[url "https://<host>/"]` block per forge host any identity names, covering `git@<host>:`, the
  user-less `<host>:` form an ssh config with `User git` allows, `ssh://git@<host>/`, and (on `github.com`) the `gh:`
  shorthand — every remote on that host goes over HTTPS however cloned, whichever identity it was cloned with. No alias
  host to cover: remotes are always plain.
- **Credential helper**: `[credential] helper =` clears inherited helpers (blocking `osxkeychain` or your `gh` login),
  then one `[credential "https://<host>"] helper = !devbox-git-credential, useHttpPath = true` per forge host (`!` runs
  it as a command on the launcher's PATH; a bare name would mean `git credential-<name>`). A host no identity's `host`
  field names gets no helper and fails outright (`GIT_TERMINAL_PROMPT=0`: immediate, not hung).
- **No prompts**: `credential.interactive = false` and an empty `core.askPass`. When the helper has no answer git fails
  instead of asking an askpass program — in an IDE terminal, one that answers with your own login — and never falls back
  to `SSH_ASKPASS`.
- **`includeIf gitdir:<dir>/`** — one per non-default identity that sets its own `agent_name`/`agent_email`, pulling in
  `agent-<slug>.gitconfig`, resetting `user.name`/`user.email` to that identity's bot author — the same bot whose App
  installation token, if `app` is configured, pushes it. An identity that leaves `agent_name`/`agent_email` unset simply
  inherits the default author and gets no include.
- **`includeIf hasconfig:remote.*.url:<pattern>`** — after the tree includes, one per remote form of every owner an
  identity's `orgs` claims (the patterns `~/.gitconfig` uses), pulling in `agent-org-<slug>.gitconfig`: that identity's
  `devbox.coauthor` alone. The co-author follows the owner as your own author does; the bot author stays the tree's.
- **Self-contained**: excludes `~/.gitconfig`. Both files carry `insteadOf` rewrites for the same prefixes and git keeps
  the first read on a length tie, so including `~/.gitconfig` would let its SSH rewrite beat the HTTPS one.
- **Rendered, not hand-edited**: the static shape is `home/.config/devbox/git/agent.gitconfig.tpl`;
  `devbox-identities render agent-gitconfig` substitutes the registry-derived blocks above for its
  `@DEFAULT_AUTHOR@`/`@URL_REWRITES@`/`@INCLUDES@` markers. `container/bootstrap.sh` installs the result, plus one
  `agent-<slug>.gitconfig` per identity that claims a `dir` — every one of them, including those inheriting the default
  author, because git applies _every_ matching `includeIf` and a tree nested inside another would otherwise keep the
  outer identity's author — and one `agent-org-<slug>.gitconfig` per identity claiming `orgs`
  (`devbox-identities agent-files` lists the set), and deletes any left over from a renamed or dropped identity.

### Co-author

The bot is the author of what an agent makes; you, the person who started the agent, are its co-author. Every agent
commit, and every PR, issue, comment and review an agent posts with `gh`, ends in the same trailer:

```text
Co-authored-by: <name> <email>
```

`<name>` and `<email>` are the `name` and `email` of the identity you make your own commits there with, so GitHub
credits the account that owns that email: the identity whose `orgs` own the repository, else the one that owns the
tree — the same order as `~/.gitconfig`. A work repository cloned into the personal tree credits your work identity
(its author stays the personal tree's bot), and a tree nested in another credits its own identity even when it shares
the outer tree's bot. Nothing outside an agent session adds it.

- **Commits**: `agent.gitconfig` sets `devbox.coauthor` (each `agent-<slug>.gitconfig` overrides it for its tree, each
  `agent-org-<slug>.gitconfig` for its owners) and defines a config-based hook, `devbox-coauthor`, that runs
  `git interpret-trailers --if-exists addIfDifferent` with it on `prepare-commit-msg` (a `-m` message, and every one git
  prefills; `--no-verify` does not skip it) and `commit-msg` (a message written in the editor). A config hook runs
  _beside_ the repository's own hooks (`.git/hooks`, husky's `core.hooksPath`) rather than replacing them, and an amend
  does not add a second trailer. It needs git ≥ 2.54: older versions ignore the section without a word, so the image
  builds git from source (`GIT_VERSION`), the laptop needs Homebrew's, and both doctors fail on an older one.
- **Only the agent's own commits**: `git commit` tells its hooks the author, and the trailer goes on only when that is
  the bot — amending someone else's commit, or `commit -C` with theirs, adds nothing. A cherry-pick, a revert and a
  `rebase -i` pick replay a commit whoever wrote it, and git tells the hook no author there, so they add nothing
  either: an agent's own commit already carries the trailer it was made with. A merge commit is the agent's and gets
  it. An empty message gets nothing, so git still aborts the commit.
- **PRs and comments**: the `gh` shim appends the trailer, after a blank line, to the text a command line carries —
  `--body`/`-b` and `--body-file`/`-F` of `pr create`/`pr new`, `pr comment`, `pr review`, `pr edit`, `pr merge` (the
  merge commit's message), `issue create`/`issue new`, `issue comment` and `issue edit`, with or without `-R` before
  the subcommand, and a `body` field (`-f`/`-F`, `-F body=@file` included) of `gh api` on a repository's `pulls` or
  `issues` endpoints, which is how review-thread replies and PR conversation comments go. A `--body-file` is copied,
  attributed, to a hidden file beside it — gh resolves `--attach` references against that directory — and the copy is
  removed when gh exits (stdin, or a directory it cannot write to, goes in as `--body`). The identity is picked by the
  target repository's owner, then the tree, as for commits. A body that already holds the trailer, or no body at all
  (`pr review --approve`), is left alone.

Not covered, by design of where the hook sits: a GraphQL mutation (`gh api graphql`), `gh api --input` JSON, text an
agent types into `--editor` or `--web`, `pr create --fill` (whose body is the commit messages — which already carry the
trailer for a single commit), a revert (see above), and history rewritten without re-running the hook (`git rebase`
keeps each message as it was). It is attribution, not enforcement: inside its own repository an agent can set `hook.devbox-coauthor.enabled =
false` or its own `devbox.coauthor`, the same way a local `user.email` beats the agent author (note above).

### `devbox-git-credential`

Configured with `useHttpPath`: requests name the repository. Each request is answered from the identities that could
serve the request's host — the one owning the working directory first, then the rest in config order, so two accounts
with two Apps on the same host stay apart:

1. For each candidate identity with an App: sign a JWT (RS256, `openssl`; handed to `curl` on stdin, never on its
   command line, which any local user can read), call `GET /repos/{owner}/{repo}/installation` against that identity's
   API (`https://api.github.com`, or `https://<host>/api/v3` for a GitHub Enterprise `host`). `200` → mint an
   installation token (`POST /app/installations/{id}/access_tokens`, `repositories:[repo]`, one hour) and use it.
   `404` → try the next candidate identity; any other status, or a failed mint, → hard failure, never a silent PAT
   downgrade.
2. Otherwise, the read-only fine-grained PAT of the identity the working directory belongs to — `devbox-gh-token`, the
   same rule `gh` and git's `includeIf` use. A clone or fetch succeeds, a push is refused by GitHub.

Who does step 1 depends on the machine, decided by the image's `/etc/devbox-env` marker (the one behind `DEVBOX_ENV`),
never by an environment variable an agent could set:

| Machine | Step 1 runs                                                                                                                                                                                                                                                                                                                                                                                                            |
| ------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Devbox  | In the workstation's [token broker](secrets.md#-github-app-token-broker), over `/run/devbox-broker/broker.sock` (`socat`). The helper sends the candidate slugs and `owner/repo`; the broker signs with a key the container cannot read, against the API URL pinned in its own root-owned `apps.conf`. No local fallback: a missing socket, a timeout, an empty or garbled reply is an error, never "no App installed" |
| Laptop  | Locally, from each identity's `app` directory (`app-id` + `app.pem`, mode 600)                                                                                                                                                                                                                                                                                                                                         |

Any failure past the host check also prints `quit=1`: git otherwise reads a failed helper as "no answer" and asks the
next source, an askpass program. A failure therefore ends the operation, with the helper's one-line reason. A failed App
lookup or mint is never cached, and `devbox-git-credential token` exits non-zero on it, so the `gh` shim stops there
instead of falling back to the PAT. Only a definitive "App not installed" (every candidate `404`) falls back.

`store` and `erase` are accepted and ignored. Five subcommands inspect, mint or reset it:

| Command                                                          | Prints                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  |
| ---------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `devbox-git-credential explain owner/repo [dir]`                 | Which path a request would take — `app:<slug>:<installation-id>` or `pat:<slug>` — without minting anything                                                                                                                                                                                                                                                                                                                                                                                                             |
| `devbox-git-credential token owner/repo [dir]`                   | Just the App token, or nothing when no App covers the repository, and exits 1 when the lookup or mint fails: the `gh` shim's way to act as the same bot in an agent session ([Secrets](secrets.md#agent-sessions-use-the-app))                                                                                                                                                                                                                                                                                          |
| `devbox-git-credential mint owner/repo [permissions-json] [dir]` | `<slug> <token>`: a fresh App token on every call, never cached, narrowed to `permissions-json` (`{"contents":"read","issues":"write"}`) when given; nothing when no App covers the repository, exit 1 on any failure — a permission the installation lacks included (GitHub's `422`), since a narrowing can never widen. For a caller holding several differently scoped tokens for one repository and caching them itself, such as a per-role agent team; the slug names the identity, and so the bot, that minted it |
| `devbox-git-credential forget [owner/repo]`                      | The cache entries it dropped — every identity's for that repository, or all of them without one; run after an App's permissions change ([Secrets](secrets.md#changing-app-permissions))                                                                                                                                                                                                                                                                                                                                 |
| `devbox-git-credential status`                                   | Devbox only: the broker's answer — each configured identity, its App id and API URL, and whether the broker holds its key; no secrets. `bootstrap` and `devbox doctor host` ask it                                                                                                                                                                                                                                                                                                                                      |

Minting takes two API round trips (~0.75 s), so the App answer is cached per repository and per working directory's
identity: a token for 30 of its 60 minutes (whoever receives it keeps at least half an hour — `gh run watch` included),
"no App installed" for 5 minutes, so installing the App on a repository takes effect within that; a failure is never
cached. The cache is `devbox-agent-<uid>/` under `$XDG_RUNTIME_DIR`, else `/dev/shm` (the container's tmpfs), else
`$TMPDIR` (the laptop) — mode 700, files 600, never under `$HOME`, which is the bind mount and gets backed up; a
directory not owned by you there disables caching rather than trusting it. `devbox-git-credential forget` forces a fresh
mint. The PAT path was never slow and is not cached.

An App is scoped per repository by its installation — no allowlist; installing it is all the configuration. A repo
without the App gets the PAT, which is read-only ([Secrets](secrets.md#permissions-per-token)): agents can clone it, not
push to it. A host nothing in the registry names gets no credential at all.

### The fence

`GIT_SSH_COMMAND` points at `devbox-git-no-ssh`, printing a one-line explanation and exiting 255 (ssh's own "could not
connect") for _any_ uncovered remote. Set in the environment, not `core.sshCommand`, so a repository-local override
can't reach past it — keeping an agent's git off your SSH keys and any forwarded agent, whatever the remote says.

---

## ✍️ Signing

Agent commits are unsigned — `commit.gpgsign = false` in `agent.gitconfig`, by design: the signing keys are yours.

Your manual commits are signed with `gpg.format = ssh` — on the laptop through 1Password's signer
(`gpg.ssh.program = /Applications/1Password.app/Contents/MacOS/op-ssh-sign`), on the Devbox (`ssh -A devbox`) against
the forwarded 1Password agent:

```
user.signingkey = ~/.ssh/signing_personal.pub   # or signing_work.pub under ~/projects/work/
commit.gpgsign = true
tag.gpgsign = true
gpg.ssh.allowedSignersFile = ~/.ssh/allowed_signers
```

The signing key is separate from the authentication key (`id_*.pub`) — GitHub registers both separately, one per
account; signing with it verifies locally but shows _Unverified_. `signing_pubkey` in `~/.config/devbox/identities.conf`
is the public key GitHub lists under _SSH signing keys_ — `git config user.signingkey` prints it on the laptop.

`ssh-keygen -Y sign` takes a _public_ key file and signs through `SSH_AUTH_SOCK` — no private key on disk needed.
1Password asks the first time your terminal app uses the key, then remembers until it locks (its default). Without a
forwarded agent (`ssh devbox`, a herdr pane, `./bin/devbox shell`), a manual commit fails to sign — by design.

```bash
git log --show-signature -1                                          # Good "git" signature with ED25519 key
gh api repos/<owner>/<repo>/commits/<sha> --jq .commit.verification  # verified: true
```

---

## 💻 Laptop install

`./bin/devbox agent install` installs the identical mechanism on the laptop, from the `home/` templates the Devbox
bootstraps from:

```bash
./bin/devbox agent install
```

### What the installer writes

| Destination                                                                                                             | Installed                                                                                                                                                                                                                                                                                     |
| ----------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `~/.local/libexec/devbox-agent`                                                                                         | `agent-launch`, `claude-launcher`, `omp-launcher`, the `gh` shim, `fenced/git` (the `git` shim), `devbox-git-credential`, `devbox-git-no-ssh`                                                                                                                                                 |
| `~/.local/bin`                                                                                                          | `devbox-gh-token`, `mcp-token` (MCP server headers, [Toolchain](toolchain.md#-mcp-server-tokens)), `wt-herdr` (`wt herdr <branch>`, [Toolchain](toolchain.md#worktrees-in-herdr))                                                                                                             |
| `~/.local/libexec/herdr-worktrunk`                                                                                      | the `devbox.worktrunk` herdr plugin behind the `wt herdr` keybindings, linked into herdr ([Toolchain](toolchain.md#keybindings-the-herdr-plugin))                                                                                                                                             |
| `~/.local/libexec`                                                                                                      | `devbox-identities`                                                                                                                                                                                                                                                                           |
| `~/.local/libexec/devbox-agent/launchers`                                                                               | `claude` and `omp` symlinks to their launchers (the pre-Claude `~/.local/bin/omp` symlink is removed once `omp` resolves through the new directory — until then that link is what keeps `omp` fenced)                                                                                         |
| `~/.config/devbox/git/`                                                                                                 | `agent*.gitconfig`, rendered from the registry; every file is regenerated each run and the directory is locked read-only afterwards                                                                                                                                                           |
| `~/.config/devbox/identities.conf`                                                                                      | Never written — the installer names the `cp` command when it is absent (the example validates, so seeding it would author agent commits as `your-agent`)                                                                                                                                      |
| `~/.config/devbox/secrets.env`                                                                                          | Created from the example if absent and never overwritten either                                                                                                                                                                                                                               |
| `~/.omp/agent/config.yml`, `~/.claude/settings.json`                                                                    | The agent guardrail presets: OMP's seeded only when absent, Claude Code's merged in with `jq` only when it holds no `permissions.deny` ([Toolchain](toolchain.md#-claude-code))                                                                                                               |
| `~/.config/devbox/agent-context.md`, `~/.agents/skills/devbox-runtime`, `~/.claude/CLAUDE.md`, `~/.omp/agent/DEVBOX.md` | The agent context: the laptop template and the `devbox-runtime` skill (linked from `~/.claude/skills`), regenerated each run, plus one import line appended to `CLAUDE.md` when missing and OMP's one-line import of `CLAUDE.md` ([Toolchain](toolchain.md#-which-machine-the-agent-context)) |

The installer reads or edits nothing of yours in either file. It does **not** touch `~/.ssh/config` or `~/.gitconfig` —
on the laptop they are yours (below); `bootstrap` renders them on the Devbox because nothing there is meant to be
hand-edited. Yours to write by hand, or to have rendered: a laptop set up with
[Dotfiles](https://github.com/rozsival/dotfiles) gets both from `dot identities`, which calls the same
`devbox-identities render …` functions shown below — there, edit `identities.conf` and re-run it rather than editing the
output.

### The launchers on your `PATH`

On the laptop the launchers need their own directory, first on your `PATH`, holding nothing but the two symlinks:
`~/.local/bin` cannot carry them, because Claude's native install owns `~/.local/bin/claude` and re-points it on every
update. Add, as the last line of `~/.zshrc`/`~/.bashrc`
(after anything that prepends `~/.local/bin`; dotfiles' `env.sh` already does this):

```bash
export PATH="$HOME/.local/libexec/devbox-agent/launchers:$PATH"
```

Only a launcher's own `PATH` puts the libexec directory itself first — an ordinary shell or IDE never resolves the `gh`
shim, so your `gh` keeps its OAuth login. Whatever else resolves `claude`/`omp` is "the real" one; the
installer reports which, whether each name resolves to its launcher, and prints the line above as a manual step until
it does. An agent that is not installed is fine — its launcher waits for it, and until then prints how to install it
(OMP's points the Devbox at `./bin/devbox bootstrap`, the laptop at the `omp.sh` installer).

### Remaining manual steps

Printed by the installer: fill in each identity's block in `~/.config/devbox/identities.conf` (at minimum
`name`/`email`, plus `agent_name`/`agent_email` on the default identity — see [The identity
registry](#-the-identity-registry)), a `GH_TOKEN_<SLUG>` per identity in `~/.config/devbox/secrets.env`, and any
configured `app` directory's GitHub App credentials. See [Secrets](secrets.md). `./bin/devbox doctor laptop` then checks
this with the rest of the laptop side — keys, `~/.ssh/config`, signing, tokens, connections ([CLI
Reference](cli.md#-devbox-doctor)).

### `~/.ssh/config`

Not installed by this repo either — `devbox-identities render ssh-config` prints the forge part (the `Host`/`Match`
blocks below plus a `Host *` with `ServerAliveInterval`), to copy in by hand or `Include`; the 1Password `IdentityAgent`
and the workstation/`devbox` blocks ([Installation](installation.md#2-add-the-sshconfig-blocks)) are yours to add.
`devbox doctor laptop` checks the result, not what produced it. One plain `Host <host>` block per forge,
one `Match host <host> tagged <slug>` per identity whose key differs from the plain one, `IdentityAgent` on `Host *`
pointing at 1Password:

```
Host *
  IdentityAgent "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"

Host github.com
  User git
  IdentitiesOnly yes

Match host github.com tagged work
  IdentityFile ~/.ssh/id_work.pub

Match host github.com !tagged work
  IdentityFile ~/.ssh/id_personal.pub
```

Why tags rather than `ssh -i`: ssh tries the keys the agent lists in the _agent's_ order, not the order given on the
command line, so `ssh -i id_work.pub` still answers as whichever account the forwarded agent offers first — measured,
not theoretical. A `Match … tagged` block is the only thing that overrides it.

### `~/.gitconfig`

The laptop side of the _manual_ identity isn't installed by this repo either — it's your own `~/.gitconfig` — but
`devbox doctor laptop` holds it to the same layout the Devbox bootstraps: a base `[user]` that is the default
identity's, since every repository no include claims commits as it, one `includeIf "gitdir:…"` per tree (author and
signing key only — the SSH key follows the repository's owner, not the tree), and one set of four
`includeIf "hasconfig:remote.*.url:…"` per identity with `orgs` (author, signing key, and the ssh tag):

```
gpg.format = ssh
gpg.ssh.program = /Applications/1Password.app/Contents/MacOS/op-ssh-sign
commit.gpgsign = true
user.name = Your Name
user.email = you@personal.example
user.signingkey = ~/.ssh/signing_personal.pub
gpg.ssh.allowedSignersFile = ~/.ssh/allowed_signers
includeIf "gitdir:~/projects/work/"                                 → user-work.gitconfig ([user] only)
includeIf "hasconfig:remote.*.url:git@github.com:your-org/**"       → org-work.gitconfig
includeIf "hasconfig:remote.*.url:git@github.com:/your-org/**"      → org-work.gitconfig
includeIf "hasconfig:remote.*.url:ssh://git@github.com/your-org/**" → org-work.gitconfig
includeIf "hasconfig:remote.*.url:https://github.com/your-org/**"   → org-work.gitconfig
```

`devbox-identities org-urls work` prints the four patterns for an identity's `orgs`;
`devbox-identities render org-gitconfig work` prints the file they point at — any path; the Devbox keeps them in
`~/.config/devbox/git/`, dotfiles in `~/.config/git/identities/`, both named `org-<slug>.gitconfig`:

```
[user]
  name = Your Name
  email = you@work.example.com
  signingkey = ~/.ssh/signing_work.pub
[core]
  sshCommand = ssh -P work
```

`[core] sshCommand` is only in the org file, never the `gitdir:` one: it is what makes the _ssh tag_ follow the
repository's owner, independent of which tree it was cloned into. `devbox-identities render user-gitconfig work` prints
the `gitdir:` file the same way — `[user]` only, no `sshCommand`, since a personal repository cloned into a work tree
still has to push with your own key.

`allowed_signers` needs one line per identity (`<email> <key type> <key>`) so `git log --show-signature` verifies all of
them — `devbox-identities render allowed-signers` builds it from whichever `signing_<slug>.pub` files exist on disk.

### Keeping both machines in sync

Both machines hold the same `identities.conf`. `./bin/devbox sync identities [ssh-host]` copies the laptop's copy to the
Devbox (keeping one `identities.conf.bak` there), validates it locally with `devbox-identities check` first so a broken
file never lands, then re-runs `container/bootstrap.sh` so `~/.ssh/config`, `~/.gitconfig`'s `user-*`/`org-*` includes,
the agent gitconfigs and `allowed_signers` catch up — the same regeneration `./bin/devbox bootstrap` does on its own,
and just as idempotent. The laptop's own `~/.ssh/config` and `~/.gitconfig` follow by hand, or by `dot identities` on a
Dotfiles laptop; `devbox doctor laptop` is what notices drift.

---

## 🧪 Verify

| Check                                                            | Command                                                                            | Expected                                                |
| ---------------------------------------------------------------- | ---------------------------------------------------------------------------------- | ------------------------------------------------------- |
| Which credential path a repo would take, without minting a token | `devbox-git-credential explain <owner>/<repo>`                                     | `app:<slug>:<installation-id>` or `pat:<slug>`          |
| Who owns a directory                                             | `devbox-identities for ~/projects/work/<repo>`                                     | —                                                       |
| Every resolved field for an identity                             | `devbox-identities show work`                                                      | —                                                       |
| Inside an agent session: who git thinks it is                    | `git var GIT_AUTHOR_IDENT`                                                         | `your-agent <your-agent@users.noreply.github.com> ...`  |
| Inside an agent session: the co-author hook is active            | `git hook list prepare-commit-msg`                                                 | `devbox-coauthor`                                       |
| Inside an agent session: HTTPS and the helper are wired          | `git config --get credential.https://github.com.helper`                            | `!devbox-git-credential`                                |
| Inside an agent session: the request really goes over HTTPS      | `GIT_TRACE=1 git ls-remote https://github.com/<owner>/<repo> 2>&1 \| grep -i http` | —                                                       |
| A second identity's directory picks its own author               | `cd ~/projects/work/<repo> && git var GIT_AUTHOR_IDENT`                            | `your-app[bot] <...>`                                   |
| The fence: any non-GitHub SSH remote refuses                     | `git ls-remote git@gitlab.com:foo/bar`                                             | `devbox: ssh remotes are disabled in agent sessions...` |
| Manual identity, forwarded agent required                        | `ssh -A devbox`, then `ssh -T git@github.com`                                      | `Hi <user>!` — default identity's key                   |
| Manual identity, second key                                      | `ssh -P work -T git@github.com`                                                    | `Hi <user>!` — work identity's key                      |

---

## ❓ FAQ

### Can I put a repo for my default identity outside `~/projects/<your-github-username>/`?

Yes. The default identity catches every tree no other `dir` overrides; the `~/projects/<slug>/` layout is
organisational, not functional.

### I cloned an org's repo into the wrong directory. Do I need to fix anything?

No — `hasconfig:remote.*.url:` matches the remote's URL text, not a directory, so the org's identity (author, signing
key, ssh tag) applies wherever the clone lives. Move it for tidiness if you like; nothing to fix. Only the `dir`-scoped
fallback — an identity's own non-org repositories inside its tree — cares where a repo sits.

### Why no SSH aliases?

ssh picks a key by _host_, so before tags existed, a second identity needed a fake `Host <slug>.<host>` block and a
`git@<slug>.<host>:` URL in every remote and every clone command just to give ssh something to key off. Two things
removed the need: `hasconfig:remote.*.url:` matches the remote itself — case-sensitively, as text, against
`git@<host>:<org>/**`, `ssh://git@<host>/<org>/**` and `https://<host>/<org>/**` (`orgs` must be spelled exactly as
GitHub spells the owner) — and it already holds on the very first `git clone`, since clone writes the remote before it
fetches; no alias was ever needed to make that first clone land right. The ssh tag (`ssh -P <slug>`, set by
`org-<slug>.gitconfig`'s `core.sshCommand`) replaced the alias host for picking the _key_: a
`Match host <host> tagged <slug>` block, not `ssh -i` — ssh offers keys in the order the _agent_ lists them, not the
order given on the command line, so `ssh -i id_work.pub` still answered as whichever account the forwarded agent offered
first, measured on this repo before tags existed. Old clones left on a `git@<slug>.<host>:` remote resolve nothing now
(`devbox-identities alias-remotes` lists them; `devbox doctor laptop` and `bootstrap` print the `git remote set-url`
commands to fix each one).

### After `omp update`, why did my agent try to use my SSH keys?

Fixed in the launcher, and worth recognising: before the `update` passthrough existed, the updater resolved `omp` on the
launcher's own `PATH` and wrote the release binary straight over the launcher script, so later sessions read
`~/.gitconfig` — SSH remotes, your keys, 1Password prompting. Repair is `./bin/devbox agent install` on the laptop,
`./bin/devbox bootstrap` on the Devbox; both are idempotent and the update itself is not lost (re-run `omp update`).
Recognition cue: `./bin/devbox doctor laptop` reports the installed launcher no longer matching the repo template — the
`omp` symlink stays intact, it is the file behind it that became a ~180 MB binary. Inside a session,
`echo $GIT_CONFIG_GLOBAL` printing nothing says the same thing.

### Do Claude Code and OMP sessions commit as the same bot?

Yes. Both launchers source the same `agent-launch`, so they read the same `agent.gitconfig`, the same credential helper
and the same `gh` shim: the identity follows the tree a repository sits in, never the agent. Claude Code's own `Co-Authored-By` trailer and
PR credit are off: the preset sets `attribution.commit` and `attribution.pr` to empty strings, since the App's bot
already marks the work as an agent's, and the human credit is yours: [Co-author](#co-author).

### Why does my `claude` run as me on the laptop?

`command -v claude` prints `~/.local/bin/claude`: the launchers directory is not ahead of it on the `PATH`. Add the
`export PATH=…/launchers:$PATH` line from [Laptop install](#-laptop-install) after whatever puts `~/.local/bin` first,
then open a new shell. A `claude` started from an IDE that ignores your shell `PATH` bypasses the launcher the same way;
start agent sessions from a terminal. The Claude desktop app is the exception: its sessions get the fence from a
`SessionStart` hook instead ([Claude desktop app](#claude-desktop-app)).

### Why did an agent commit under my own name and email?

Different failure from the one above, and the fence was working: HTTPS remote, per-operation token, unsigned commit —
only the author was wrong. The `[user]` section of the installed `~/.config/devbox/git/agent.gitconfig` had been
rewritten, which is what a `git config --global user.name …` inside a session does: `GIT_CONFIG_GLOBAL` points at that
file. On this laptop the caller was not an agent at all but `~/.extra`, sourced by `~/.bash_profile`, so any login bash
a session started did it. Delete those two lines from the dotfile. The directory is mode 500 now, so the same call fails
with `could not lock config file`; repair a drifted copy with `./bin/devbox agent install` (laptop) or
`./bin/devbox bootstrap` (Devbox). Both sides of `doctor` compare the two files against the templates and check the
mode. Commits already made are only fixable by rewriting history, and `--reset-author` is the wrong tool: it takes the
author from the shell doing the rewrite, so from your own terminal it stamps you again. Name the author instead, per
commit to rewrite, and leave your own commits alone: `git rebase -i <base>` from your own terminal with
`exec git commit --amend --no-edit --no-gpg-sign --author='your-agent <your-agent@users.noreply.github.com>'` after each
offending pick. `--no-gpg-sign` matters: your `commit.gpgsign = true` would otherwise sign the bot-authored commits with
_your_ key. Commits of yours that the rebase re-creates are re-signed automatically (1Password asks once per terminal
app, then remembers until it locks). Then force-push, after checking nobody else has pulled the branch.

### Why are agent commits unsigned?

No private key to sign with in an agent session, and its git never touches a forwarded agent — `GIT_SSH_COMMAND` fences
off SSH, with no HTTPS equivalent of `ssh-keygen -Y sign`. `agent.gitconfig` sets `commit.gpgsign = false` rather than
fail. Provenance: author identity, and for App-backed pushes, only the App's token could have pushed it — not a
signature.

### Why does the Devbox generate no keys?

A private key there is ambient push authority for every agent, present or not. Public keys, plus an agent forwarded
only for one `ssh -A` connection, keep that authority with you. `bootstrap` deletes any earlier devbox-generated
private key, printing its fingerprint for revoking on GitHub. See [Security Model](security.md).

### Why does a push say `Permission denied (publickey)`?

Either the connection wasn't `-A` forwarded (`ssh devbox` instead of `ssh -A devbox`), or the laptop's key isn't
registered as an Authentication key on the GitHub account. Reconnect with `-A` and check `ssh -T git@github.com`.

### Why do commits show as unverified on GitHub?

For a manual commit: the laptop key is missing as a _Signing_ key, or the commit email isn't attached to the account.
For an agent commit: expected — never signed.

### How do I run two `gh` accounts?

The same way git picks an identity: by directory. `GH_TOKEN_<SLUG>` for each identity lives in
`~/.config/devbox/secrets.env`; the `gh` shim (`~/.local/libexec/devbox-agent/gh`) resolves one per invocation from the
directory (`devbox-gh-token --account` reports which). See [Secrets](secrets.md#-github-cli).

### Can an agent push to a repo the App is not installed on?

No. It gets the identity's PAT, which is read-only by design, so GitHub refuses the push. Install the App on the
repository — `devbox-git-credential explain <owner>/<repo>` then prints `app:<slug>:<id>`. Never give the PAT write
access: every agent could then push as you.

### Why are an agent's PRs opened by the App's bot and not by me?

In an agent session, `gh` commands about one repository the identity's App is installed on use that App's installation
token — the one its git pushes with — so PRs, issues and comments carry the same author as the commits. Your own `gh`,
and account-wide agent commands (`gh repo list`, `gh api user`), keep the PAT. See
[Secrets](secrets.md#agent-sessions-use-the-app). You are credited as the co-author: the shim appends your
`Co-authored-by:` trailer to what the agent posts ([Co-author](#co-author)).

### How do I add a third account?

One `[slug]` block in `~/.config/devbox/identities.conf` with its own `app` directory, a read-only `GH_TOKEN_<SLUG>` in
`~/.config/devbox/secrets.env`, the App's `app-id` (plus `app.pem` on the laptop), and the identity's two public keys,
already on GitHub. Apply with `./bin/devbox sync identities` from the laptop, or `./bin/devbox bootstrap` on the Devbox
alone — no code change, nowhere. On the workstation, `sudo ./bin/devbox broker setup` adds the App to the broker and
`sudo ./bin/devbox broker key <slug>` imports its key ([Secrets](secrets.md#-github-app-token-broker)). See
[The identity registry](#-the-identity-registry).

### Can two identities be the same GitHub account?

Yes — the way to give an organization of your own its own token, since a fine-grained PAT has exactly one resource owner
(your user _or_ one org). Copy the default block under a new slug with its own `dir` and `orgs` naming that org, the
same `pubkey`/`signing_pubkey` as the default (so it gets no tag — the key already matches the plain one), and copy
`id_<default>.pub`/`signing_<default>.pub` to the new slug's names on the laptop. A key of its own per org on the same
account works too: give the block its own `pubkey`/`signing_pubkey` and it gets a tag. Either way `devbox doctor laptop`
only checks that each connection authenticates with the key its `pubkey` names, not which account answers.

### Both machines hold `identities.conf` — which one wins?

Neither is authoritative by itself; they're expected to agree. `./bin/devbox sync identities` always copies laptop →
Devbox (validating with `devbox-identities check` before it copies), because the laptop is where you hand-edit the file
and where 1Password holds the private keys it names. Editing the Devbox's copy directly works too —
`./bin/devbox bootstrap` re-derives everything from whichever copy is on disk there — but the next `sync identities`
overwrites it with the laptop's, so a devbox-only edit should be mirrored back by hand or it will be lost on the next
sync.

### Can two identities share one GitHub App?

Point both blocks' `app` field at the same directory. `devbox-git-credential` tries the working directory's own identity
first and then the rest in config order, so whichever one the App is actually installed for answers
`GET /repos/{owner}/{repo}/installation` with `200`; the other falls through. One App installed on repositories from two
orgs works the same way as two Apps, at the cost of both identities sharing one key to protect. On the Devbox the broker
holds keys per identity, so import that one key under both slugs (`broker key <slug>` twice).

### What happens if I run an agent session by hand inside `ssh -A devbox`?

Its git is still fenced to HTTPS — same as anywhere else. Nothing else is: while that connection lasts, any process in
the Devbox, that session's shell commands included, can reach the forwarded agent socket with a raw `ssh` call. See
[Security Model](security.md#-accepted-limits).
