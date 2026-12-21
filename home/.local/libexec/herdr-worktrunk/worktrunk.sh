#!/usr/bin/env bash
# Installed by container/bootstrap.sh (devbox) and `devbox agent install` (laptop) into
# ~/.local/libexec/herdr-worktrunk - edit home/.local/libexec/herdr-worktrunk/ in the repo.
#
# The herdr plugin devbox.worktrunk: keybindings for `wt herdr`. Each action opens a
# popup on the focused pane's repository that asks what it needs, then runs wt-herdr,
# which does the work - so the plugin adds no behaviour a typed `wt herdr` lacks, and
# the devbox's HTTPS fetch, the pull and the refusals come along unchanged.
#
#   worktrunk.sh link           register the plugin with herdr (the installers run it)
#   worktrunk.sh status         where the registration stands, in one word (the doctors)
#   worktrunk.sh action <name>  an action: open popup <name> on the focused repository
#   worktrunk.sh pane <name>    popup <name>: create, switch, remove or merge; or adopt,
#                               the split an event opens in a worktree herdr created
#   worktrunk.sh event <name>   herdr's own worktree create or remove happened: follow up
#
# Plugin commands run in the herdr server's environment, not a pane's: whatever the
# shell that started the server had, with none of an agent session's fence. Only the
# PATH is taken from your login shell instead (use_shell_path).
#
# bash 3.2 compatible: on the laptop this runs under whatever `bash` the herdr server
# finds first on its PATH.
set -euo pipefail

plugin_id=devbox.worktrunk
herdr=${HERDR_BIN_PATH:-herdr}

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
manifest="${root}/herdr-plugin.toml"
# The manifest herdr was last given, kept beside it: herdr reads a manifest only
# when linking, so one that differs from this copy has not reached herdr yet.
linked="${root}/.linked-herdr-plugin.toml"

# One word for where the plugin stands: no-herdr, unlinked, elsewhere (this id is
# registered from another directory - a development checkout, say), stale (linked
# from here with an older manifest), enabled, disabled, or unknown when herdr would
# not list its plugins.
plugin_state() {
  local state
  command -v herdr >/dev/null || {
    echo no-herdr
    return 0
  }
  state="$(herdr plugin list --plugin "${plugin_id}" --json |
    jq -r --arg m "${manifest}" '.result.plugins[0] // empty |
      if .manifest_path != $m then "elsewhere" elif .enabled then "enabled" else "disabled" end')" || {
      echo unknown
      return 0
    }
  case ${state} in
  '') echo unlinked ;;
  enabled | disabled) if cmp -s "${manifest}" "${linked}"; then echo "${state}"; else echo stale; fi ;;
  *) echo "${state}" ;;
  esac
}

# Registers this directory as the plugin; a stale link is relinked, keeping its
# enabled state. A registration from anywhere else is left alone.
link() {
  local state was
  state="$(plugin_state)"
  case ${state} in
  no-herdr) printf 'herdr is not installed; the %s plugin is not linked\n' "${plugin_id}" ;;
  elsewhere) printf 'herdr plugin %s is registered from another directory; left as it is\n' "${plugin_id}" ;;
  enabled | disabled) printf 'herdr plugin %s is linked and current (%s)\n' "${plugin_id}" "${state}" ;;
  stale)
    was="$(herdr plugin list --plugin "${plugin_id}" --json | jq -r 'if .result.plugins[0].enabled then "enabled" else "disabled" end')"
    herdr plugin unlink "${plugin_id}" >/dev/null
    # The path first: herdr's parser takes nothing positional after an option.
    herdr plugin link "${root}" "--${was}" >/dev/null
    cp "${manifest}" "${linked}"
    printf 'herdr plugin %s relinked with its new manifest (%s)\n' "${plugin_id}" "${was}"
    ;;
  unlinked | unknown)
    # Unknown: bootstrap runs before any herdr server, and herdr documents only
    # link and install as working without one. Linking is then the best guess; a
    # refusal reaches the caller's warning.
    herdr plugin link "${root}" >/dev/null
    cp "${manifest}" "${linked}"
    printf 'herdr plugin %s linked from %s\n' "${plugin_id}" "${root}"
    ;;
  esac
}

# An action has no terminal: it opens the popup that does the asking, in the
# focused pane's directory - the repository a keybinding means.
action() {
  local context=${HERDR_PLUGIN_CONTEXT_JSON:-'{}'} cwd
  cwd="$(jq -r '.focused_pane_cwd // .workspace_cwd // empty' <<<"${context}")"
  [[ -n ${cwd} && -d ${cwd} ]] || cwd=${HOME}
  exec "${herdr}" plugin pane open --plugin "${HERDR_PLUGIN_ID:-${plugin_id}}" --entrypoint "$1" --cwd "${cwd}" --focus
}

# herdr's own create and remove cannot be intercepted (plugin v1 has no hook into
# built-in actions or the sidebar menu), only followed up through their events.
#
# created: a split below the new workspace's first pane runs `wt herdr --adopt` there,
# in a terminal because worktrunk asks for project hook approval on one. Focused only
# when the new workspace is - a menu create - so a background create (Moshi, the CLI)
# never takes the focus.
#
# removed: herdr removed the checkout and keeps the branch, by design; `wt remove`
# deletes it when it is merged into the default branch and keeps it otherwise, as for a
# worktree. Never while another worktree still has it checked out - `wt remove` would
# take that worktree - and never the default branch. No hooks: the worktree they would
# run in is gone.
event() {
  local json=${HERDR_PLUGIN_EVENT_JSON:-'{}'} path workspace pane focus branch repo default
  case $1 in
  created)
    path="$(jq -r '.data.worktree.path // empty' <<<"${json}")"
    workspace="$(jq -r '.data.workspace.workspace_id // empty' <<<"${json}")"
    [[ -n ${path} && -d ${path} && -n ${workspace} ]] || exit 0
    focus=--no-focus
    [[ "$(jq -r '.data.workspace.focused' <<<"${json}")" != true ]] || focus=--focus
    # The event's pane is the new workspace's first; asked for when absent. The
    # target pane alone places the split: herdr refuses it beside --workspace.
    pane=${HERDR_PANE_ID:-}
    [[ -n ${pane} ]] ||
      pane="$("${herdr}" pane list --workspace "${workspace}" | jq -r '.result.panes[0].pane_id // empty')"
    [[ -n ${pane} ]] || exit 1
    exec "${herdr}" plugin pane open --plugin "${HERDR_PLUGIN_ID:-${plugin_id}}" --entrypoint adopt \
      --target-pane "${pane}" --placement split --direction down --cwd "${path}" "${focus}"
    ;;
  removed)
    branch="$(jq -r '.data.worktree.branch // empty' <<<"${json}")"
    repo="$(jq -r '.data.workspace.worktree.repo_root // empty' <<<"${json}")"
    [[ -n ${branch} && -d ${repo} ]] || exit 0
    use_shell_path
    git -C "${repo}" show-ref --verify --quiet "refs/heads/${branch}" || exit 0
    default="$(wt -C "${repo}" config state default-branch get)" || exit 0
    [[ ${branch} != "${default}" ]] || exit 0
    ! grep -qxF "branch refs/heads/${branch}" < <(git -C "${repo}" worktree list --porcelain) || exit 0
    exec wt -C "${repo}" remove --foreground --no-hooks "${branch}" </dev/null
    ;;
  *)
    printf 'unknown event: %s\n' "$1" >&2
    exit 2
    ;;
  esac
}

# The PATH a pane would have: the login shell's, ahead of the herdr server's own, which
# can be as bare as a service's. Project hooks run on it, and tools a version manager
# puts on the PATH from the shell rc (mise, nvm) are missing without it. A shell that
# answers nothing leaves the server's PATH. Only the PATH is taken: the rest of the
# environment stays the server's. The marker sets the answer apart from what an rc
# prints; printenv because not every shell keeps PATH colon-separated.
#
# ~/.local/bin is added when still absent: wt-herdr lives there on both machines.
use_shell_path() {
  local marker=devbox-worktrunk-path= out
  out="$("${SHELL:-/bin/sh}" -lc "printf '\n%s' '${marker}'; printenv PATH" </dev/null 2>/dev/null)" || true
  if [[ ${out} == *"${marker}"* ]]; then
    out=${out##*"${marker}"}
    out=${out%%$'\n'*}
    [[ -z ${out} ]] || PATH="${out}:${PATH}"
  fi
  case ":${PATH}:" in
  *":${HOME}/.local/bin:"*) ;;
  *) PATH="${HOME}/.local/bin:${PATH}" ;;
  esac
  export PATH
}

# Keeps the popup up on a failure, so its output can be read; it closes when this
# process exits.
fail() {
  printf '\n%s\n' "$*"
  read -r -s -n 1 -p 'Press any key to close' || true
  exit 1
}

confirm() {
  local answer=''
  read -r -n 1 -p "$* [y/N] " answer || true
  printf '\n'
  [[ ${answer} == y || ${answer} == Y ]]
}

# $1 with the home directory shown as ~.
tilde() {
  case $1 in
  "${HOME}"/*) printf '~%s' "${1#"${HOME}"}" ;;
  *) printf '%s' "$1" ;;
  esac
}

# The repository's name: its primary checkout's directory.
repo_name() {
  local common
  common="$(git rev-parse --path-format=absolute --git-common-dir)"
  common=${common%/.git}
  printf '%s' "${common##*/}"
}

pane_create() {
  local branch default
  default="$(wt config state default-branch get 2>/dev/null)" || default='the default branch'
  printf 'New worktree in %s, cut from %s as it is on the remote right now.\n' "$(repo_name)" "${default}"
  printf 'An empty name or Ctrl-C cancels.\n\n'
  read -r -e -p 'Branch: ' branch || exit 0
  [[ -n ${branch} ]] || exit 0
  wt herdr -- "${branch}" || fail "wt herdr ${branch} failed (above)."
}

# worktrunk's own picker - worktrees, then branches without one, with a live
# preview - drawn on the terminal while stdout carries the JSON result. Picking a
# branch without a worktree creates one for it, hooks and all. Escape prints nothing.
pane_switch() {
  local result path
  result="$(wt switch --branches --no-cd --format=json)" || fail 'wt switch failed (above).'
  [[ -n ${result} ]] || exit 0
  path="$(jq -r '.path // empty' <<<"${result}")"
  [[ -n ${path} ]] || fail "wt switch reported no worktree: ${result}"
  wt herdr --open "${path}" || fail "wt herdr --open ${path} failed (above)."
}

# Lists the linked worktrees and sets `picked` to the one chosen, the current one
# being the default when it is linked; exits when there is none or on no answer.
# $1 is the question.
picked=''
pick_worktree() {
  local here field path='' branch='' first=1 n=0 default='' choice canonical
  local paths=() labels=()
  here="$(cd "$(git rev-parse --show-toplevel)" && pwd -P)"
  # One record per worktree, its fields NUL-terminated and an empty field after
  # the last; the primary checkout comes first and is never offered.
  while IFS= read -r -d '' field; do
    case ${field} in
    'worktree '*)
      path=${field#worktree }
      branch='(detached)'
      ;;
    'branch refs/heads/'*) branch=${field#branch refs/heads/} ;;
    '')
      if [[ -n ${first} ]]; then
        first=''
      elif [[ -n ${path} ]]; then
        paths+=("${path}")
        labels+=("${branch}  $(tilde "${path}")")
        canonical="$(cd "${path}" 2>/dev/null && pwd -P)" || canonical=''
        n=$((n + 1))
        [[ ${canonical} != "${here}" ]] || {
          default=${n}
          labels[n - 1]="${labels[n - 1]}  (this one)"
        }
      fi
      path=''
      ;;
    esac
  done < <(git worktree list --porcelain -z)
  [[ ${n} -gt 0 ]] || fail "$(repo_name) has no linked worktrees."

  printf '%s\n\n' "$1"
  for ((choice = 0; choice < n; choice++)); do
    printf '  %d) %s\n' "$((choice + 1))" "${labels[choice]}"
  done
  printf '\n'
  read -r -p "Number${default:+ [${default}]} (empty or Ctrl-C cancels): " choice || exit 0
  choice=${choice:-${default}}
  [[ -n ${choice} ]] || exit 0
  [[ ${choice} =~ ^[0-9]+$ && ${choice} -ge 1 && ${choice} -le ${n} ]] || fail "No worktree ${choice}."
  picked=${paths[choice - 1]}
}

pane_remove() {
  pick_worktree "Remove which worktree of $(repo_name)? Its herdr workspace closes with it."
  confirm "Remove $(tilde "${picked}")?" || exit 0
  wt herdr --remove "${picked}" && exit 0
  # wt refuses a worktree with uncommitted changes (an unmerged branch it keeps,
  # and says so, rather than refusing); offer to discard them. wt keeps a backup
  # ref of what it discards. Deleting an unmerged branch stays with the CLI's -D.
  printf '\n'
  confirm 'Remove it anyway, discarding its uncommitted changes (wt keeps a backup ref)?' ||
    fail 'Nothing removed.'
  wt herdr --remove --force "${picked}" || fail 'wt herdr --remove failed (above).'
}

pane_merge() {
  local default
  default="$(wt config state default-branch get 2>/dev/null)" || default='the default branch'
  pick_worktree "Merge which worktree of $(repo_name) into ${default}?"
  confirm "Pull ${default}, merge $(tilde "${picked}") into it (squash, rebase, fast-forward), then remove the worktree and close its workspace?" ||
    exit 0
  wt herdr --merge "${picked}" || fail 'wt herdr --merge failed (above).'
}

# The setup split for a worktree herdr created: closes on success, its output having
# scrolled by, and stays up on a failure.
pane_adopt() {
  printf 'Setting up %s for worktrunk (wt herdr --adopt)...\n\n' "$(tilde "${PWD}")"
  wt herdr --adopt "${PWD}" || fail 'wt herdr --adopt failed (above).'
}

# A popup, or the adopt split: wt-herdr told to wait for this process - the popup -
# before moving the focus.
pane() {
  use_shell_path
  export WT_HERDR_DEFER_PID=$$
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || fail "Not inside a git repository: ${PWD}"
  case $1 in
  create) pane_create ;;
  switch) pane_switch ;;
  remove) pane_remove ;;
  merge) pane_merge ;;
  adopt) pane_adopt ;;
  *) fail "Unknown popup: $1" ;;
  esac
}

case ${1:-} in
link) link ;;
status) plugin_state ;;
action) action "${2:?usage: worktrunk.sh action <create|switch|remove|merge>}" ;;
pane) pane "${2:?usage: worktrunk.sh pane <create|switch|remove|merge|adopt>}" ;;
event) event "${2:?usage: worktrunk.sh event <created|removed>}" ;;
*)
  printf 'usage: worktrunk.sh link | status | action <name> | pane <name> | event <name>\n' >&2
  exit 2
  ;;
esac
