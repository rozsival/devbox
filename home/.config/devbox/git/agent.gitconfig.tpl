# Template for the git configuration of an agent session. Rendered by
# devbox-identities (the @MARKER@ lines below are replaced with the blocks
# derived from ~/.config/devbox/identities.conf) and installed read-only as
# ~/.config/devbox/git/agent.gitconfig by container/bootstrap.sh and
# `devbox agent install`. Edit this file in the repo, never the rendered one.
#
# The `omp` and `claude` launchers in ~/.local/libexec/devbox-agent export
# GIT_CONFIG_GLOBAL pointing at the rendered file, so every git the agent runs -
# and every tool that shells out to git: gh, wt, lazygit, the agent itself -
# reads it *instead of* ~/.gitconfig. Nothing else on the machine sees it: the
# same clone opened in an IDE or a plain shell keeps its SSH remote, the
# 1Password agent and the signing key. See docs/git.md.
#
# ~/.config/devbox/git/ is installed read-only (dir 500, files 444) because
# `git config --global` inside a session writes *here*: one such call replaced
# the author with the user's own name and email, and five commits carried it
# before anyone noticed. git needs to create a lock file beside the file it
# rewrites, so a directory without write permission turns that into an
# immediate "could not lock config file" instead of silent drift.
#
# Self-contained on purpose. ~/.gitconfig carries SSH `insteadOf` rewrites for
# the same prefixes as below (`gh:`), and when two rewrites tie on length git
# keeps the first one it read - so including that file would let an SSH rewrite
# win over the HTTPS one. Its per-tree and per-org includes would also hand an
# agent your own author, signing key and ssh tag.

# The author of every agent commit, outside the trees the includes at the end
# claim: the identity's App bot, the only principal an agent pushes as - the
# author is visibly not you. Beside it `devbox.coauthor`, you: the identity's
# own name and email, which the hook below credits.
@DEFAULT_AUTHOR@

# Every agent commit credits the person who started the agent: a
# `Co-authored-by: <devbox.coauthor>` trailer, added unless the message already
# carries it (so an amend does not add a second). A config-based hook (git >=
# 2.54; older versions ignore the section) runs beside the repository's own
# hooks - .git/hooks, husky's core.hooksPath - instead of replacing them. `f`
# exists because git appends the hook's arguments to the command: $1 is the
# message file, $2 (prepare-commit-msg only) where the message came from.
#
# Only on a commit the agent authors. `git commit` hands its hooks the author in
# GIT_AUTHOR_EMAIL, which must be the bot's - an amend of, or `-C`, someone
# else's commit keeps their authorship and gets no trailer. A cherry-pick, a
# revert and a `rebase -i` pick export no author at all: they replay a commit,
# whoever wrote it, so they get none either (an agent's own commit already
# carries the trailer it was made with). A merge exports none but is the
# committer's own, so it does.
#
# Never on an empty message, which git must still be able to abort on. Both
# events: prepare-commit-msg covers `-m` and every message git prefills, and
# runs under `--no-verify`; commit-msg covers a message first written in an
# editor, which prepare-commit-msg sees empty.
#
# The gh shim adds the same trailer to PRs and comments an agent posts.
[hook "devbox-coauthor"]
	event = prepare-commit-msg
	event = commit-msg
	command = "f() { c=\"$(git config --get devbox.coauthor)\" && [ -n \"$c\" ] || return 0; if [ -n \"${GIT_AUTHOR_EMAIL+set}\" ]; then [ \"$GIT_AUTHOR_EMAIL\" = \"$(git config --get user.email)\" ] || return 0; elif [ \"${2-}\" != merge ]; then return 0; fi; [ -n \"$(git stripspace --strip-comments <\"$1\")\" ] || return 0; git interpret-trailers --in-place --if-exists addIfDifferent --trailer \"Co-authored-by: $c\" \"$1\"; }; f"

# Unsigned: the signing keys are yours, and never within an agent's reach.
[commit]
	gpgsign = false
[tag]
	gpgsign = false

# Every forge remote goes over HTTPS whatever URL the clone was made with, and
# the helper mints a token per operation: a repository-scoped GitHub App
# installation token where an App is installed, a read-only fine-grained PAT
# elsewhere (clone and fetch, never push).
# The user-less `<host>:` forms are what an `ssh` config with `User git` lets a
# clone get away with; `gh:` is the personal ~/.gitconfig shorthand.
#
# The empty helper entry resets the list inherited from the system config
# (osxkeychain on macOS, gh's own helper if it was ever configured): an agent
# must never reach a credential stored for you. Any other HTTPS remote is
# therefore left without a helper and fails - GIT_TERMINAL_PROMPT=0 in the
# launcher turns that into an immediate error rather than a hung prompt.
# `!` runs the value as a shell command found on the PATH the launcher set; a
# bare name would be looked up as `git credential-<name>`, and an absolute path
# would tie this file to one machine's home directory.
[credential]
	helper =
	# Helpers that would ask for input fail instead, and so does git itself.
	interactive = false
@URL_REWRITES@

# No askpass program either. When a helper comes back empty git asks one - in
# an IDE terminal that is the IDE's (GIT_ASKPASS, which the launcher also
# clears), answering with your own login. The empty value also keeps git from
# falling back to SSH_ASKPASS.
[core]
	askPass =

[init]
	defaultBranch = main
[pull]
	rebase = true
	ff = only
[push]
	default = simple
	followTags = true
[filter "lfs"]
	clean = git-lfs clean -- %f
	smudge = git-lfs smudge -- %f
	process = git-lfs filter-process
	required = true

# Same directory rule as ~/.gitconfig: a tree with its own agent author gets it
# here. Must stay after the [user] block above - later wins. Relative paths: git
# resolves them against this file's own directory, so the set moves together.
@INCLUDES@
