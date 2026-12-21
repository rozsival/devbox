#!/usr/bin/env bash
# Regression tests for home/.local/libexec/devbox-agent/gh and fenced/git.
# Executed under /bin/bash to verify macOS bash 3.2 compatibility at runtime.
set -euo pipefail

# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

setup_test_tmp

export HOME="${TEST_TMP}/home"
AGENT_DIR="${HOME}/.local/libexec/devbox-agent"
FENCED_DIR="${AGENT_DIR}/fenced"
REAL_BIN="${TEST_TMP}/real-bin"
SPY_GIT_BIN="${TEST_TMP}/spy-git-bin"
BASH32_BIN="${TEST_TMP}/bash32-bin"
pin_bash32_in_dir "${BASH32_BIN}"

mkdir -p "${HOME}/.config/devbox/git" "${HOME}/.local/bin" "${HOME}/.local/libexec" \
  "${AGENT_DIR}/fenced" "${HOME}/projects/work/acme-widget" "${HOME}/projects/ghes" \
  "${REAL_BIN}" "${SPY_GIT_BIN}"

# Install scripts under throwaway HOME matching the real installed layout.
cp "${REPO_ROOT}/home/.local/libexec/devbox-identities" "${HOME}/.local/libexec/devbox-identities"
cp "${REPO_ROOT}/home/.local/bin/devbox-gh-token" "${HOME}/.local/bin/devbox-gh-token"
cp "${REPO_ROOT}/home/.local/libexec/devbox-agent/gh" "${AGENT_DIR}/gh"
cp "${REPO_ROOT}/home/.local/libexec/devbox-agent/agent-launch" "${AGENT_DIR}/agent-launch"
cp "${REPO_ROOT}/home/.local/libexec/devbox-agent/devbox-git-no-ssh" "${AGENT_DIR}/devbox-git-no-ssh"
cp "${REPO_ROOT}/home/.local/libexec/devbox-agent/fenced/git" "${FENCED_DIR}/git"
chmod +x "${HOME}/.local/libexec/devbox-identities" "${HOME}/.local/bin/devbox-gh-token" \
  "${AGENT_DIR}/gh" "${AGENT_DIR}/devbox-git-no-ssh" "${FENCED_DIR}/git"

AGENT_GITCONFIG="${HOME}/.config/devbox/git/agent.gitconfig"
printf '[user]\n\tname = bot[bot]\n\temail = 1+bot[bot]@users.noreply.github.com\n' >"${AGENT_GITCONFIG}"

cat >"${HOME}/.config/devbox/identities.conf" <<'EOF'
[personal]
name = Jane Personal
email = jane@personal.example
agent_name = personal-bot[bot]
agent_email = 1001+personal-bot[bot]@users.noreply.github.com

[work]
dir = ~/projects/work
name = Jane Work
email = jane@work.example
agent_name = work-bot[bot]
agent_email = 2002+work-bot[bot]@users.noreply.github.com
orgs = Acme-Corp

[ghes]
dir = ~/projects/ghes
host = github.corp.example
name = Jane Corp
email = jane@corp.example
agent_name = corp-bot[bot]
agent_email = 3003+corp-bot[bot]@users.noreply.github.corp.example
EOF

cat >"${HOME}/.config/devbox/secrets.env" <<'EOF'
GH_TOKEN_PERSONAL=pat_personal
GH_TOKEN_WORK=pat_work
GH_TOKEN_GHES=pat_ghes
EOF

# Create a real git repo in ~/projects/work/acme-widget with SSH origin.
GIT_CONFIG_GLOBAL=/dev/null git init -q "${HOME}/projects/work/acme-widget"
GIT_CONFIG_GLOBAL=/dev/null git -C "${HOME}/projects/work/acme-widget" remote add origin git@github.com:acme/widget.git

# Controllable stub for devbox-git-credential inside AGENT_DIR.
CRED_LOG="${TEST_TMP}/cred.log"
cat >"${AGENT_DIR}/devbox-git-credential" <<'STUB'
#!/bin/bash
set -euo pipefail
printf '%s\n' "$*" >>"${STUB_CRED_LOG}"
case "${STUB_CRED_MODE:-ok}" in
ok)
  printf '%s\n' "${STUB_CRED_TOKEN:-ghs_app_token}"
  ;;
none)
  exit 0
  ;;
fail)
  printf 'stub credential error\n' >&2
  exit 1
  ;;
esac
STUB
chmod +x "${AGENT_DIR}/devbox-git-credential"
export STUB_CRED_LOG="${CRED_LOG}"

# Spy "real gh" that prints resolved env variables and argv.
cat >"${REAL_BIN}/gh" <<'SPY'
#!/bin/bash
printf 'GH_TOKEN=%s\n' "${GH_TOKEN-<unset>}"
printf 'GH_ENTERPRISE_TOKEN=%s\n' "${GH_ENTERPRISE_TOKEN-<unset>}"
printf 'GH_HOST=%s\n' "${GH_HOST-<unset>}"
printf 'GIT_CONFIG_GLOBAL=%s\n' "${GIT_CONFIG_GLOBAL-<unset>}"
printf 'GH_CONFIG_DIR=%s\n' "${GH_CONFIG_DIR-<unset>}"
printf 'ARGS=%s\n' "$*"
for a in "$@"; do printf 'ARG<%s>\n' "${a}"; done
# A body file's content as gh would read it: the shim removes its copy once gh
# exits, so only gh can still see it.
prev=''
for a in "$@"; do
  if [[ ${prev} == --body-file && -f ${a} ]]; then printf 'BODYFILE<%s>\n' "$(cat "${a}")"; fi
  prev="${a}"
done
SPY
chmod +x "${REAL_BIN}/gh"

# Spy "real git" for fenced/git recovery assertions.
cat >"${SPY_GIT_BIN}/git" <<'SPY'
#!/bin/bash
printf 'GIT_CONFIG_GLOBAL=%s\n' "${GIT_CONFIG_GLOBAL-<unset>}"
printf 'GIT_SSH_COMMAND=%s\n' "${GIT_SSH_COMMAND-<unset>}"
printf 'GIT_TERMINAL_PROMPT=%s\n' "${GIT_TERMINAL_PROMPT-<unset>}"
printf 'GH_CONFIG_DIR=%s\n' "${GH_CONFIG_DIR-<unset>}"
printf 'SSH_AUTH_SOCK=%s\n' "${SSH_AUTH_SOCK-<unset>}"
printf 'GIT_AUTHOR_NAME=%s\n' "${GIT_AUTHOR_NAME-<unset>}"
printf 'VSCODE_GIT_IPC_HANDLE=%s\n' "${VSCODE_GIT_IPC_HANDLE-<unset>}"
printf 'ARGS=%s\n' "$*"
SPY
chmod +x "${SPY_GIT_BIN}/git"

# Clean PATH that never leaks the user's real ~/.local/libexec/devbox-agent.
BASE_PATH="${BASH32_BIN}:${AGENT_DIR}:${HOME}/.local/bin:${REAL_BIN}:/usr/bin:/bin"

run_gh() {
  local cwd="$1"
  shift
  : >"${CRED_LOG}"
  run /bin/bash -c 'cd "$1" && shift && exec "$@"' _ "${cwd}" "${AGENT_DIR}/gh" "$@"
}

# -- 1. Non-agent shell PAT routing by cwd & GHES handling --------------------
test_start "non-agent shell selects PAT by cwd and exports GH_HOST/GH_ENTERPRISE_TOKEN for GHES"
run env -i HOME="${HOME}" PATH="${BASE_PATH}" STUB_CRED_LOG="${CRED_LOG}" \
  /bin/bash -c "cd '${HOME}' && '${AGENT_DIR}/gh' repo list"
assert_exit 0 "${RUN_RC}" "personal cwd"
assert_contains "${RUN_OUT}" "GH_TOKEN=pat_personal" "personal PAT"
assert_contains "${RUN_OUT}" "GH_HOST=<unset>" "github.com leaves GH_HOST unset"
assert_contains "${RUN_OUT}" "GH_ENTERPRISE_TOKEN=<unset>" "github.com leaves GH_ENTERPRISE_TOKEN unset"

run env -i HOME="${HOME}" PATH="${BASE_PATH}" STUB_CRED_LOG="${CRED_LOG}" \
  /bin/bash -c "cd '${HOME}/projects/work' && '${AGENT_DIR}/gh' repo list"
assert_exit 0 "${RUN_RC}" "work cwd"
assert_contains "${RUN_OUT}" "GH_TOKEN=pat_work" "work PAT"

run env -i HOME="${HOME}" PATH="${BASE_PATH}" STUB_CRED_LOG="${CRED_LOG}" \
  /bin/bash -c "cd '${HOME}/projects/ghes' && '${AGENT_DIR}/gh' repo list"
assert_exit 0 "${RUN_RC}" "ghes cwd"
assert_contains "${RUN_OUT}" "GH_ENTERPRISE_TOKEN=pat_ghes" "GHES uses GH_ENTERPRISE_TOKEN"
assert_contains "${RUN_OUT}" "GH_HOST=github.corp.example" "GHES sets GH_HOST"
assert_contains "${RUN_OUT}" "GH_TOKEN=<unset>" "GHES must not export GH_TOKEN"

# Caller-set GH_HOST is preserved in GHES dir
run env -i HOME="${HOME}" PATH="${BASE_PATH}" GH_HOST="custom.corp.example" STUB_CRED_LOG="${CRED_LOG}" \
  /bin/bash -c "cd '${HOME}/projects/ghes' && '${AGENT_DIR}/gh' repo list"
assert_exit 0 "${RUN_RC}" "ghes respects explicit GH_HOST"
assert_contains "${RUN_OUT}" "GH_HOST=custom.corp.example" "explicit GH_HOST kept"

# -- 2. Explicit GH_TOKEN= (empty) skips resolution ---------------------------
test_start "explicit empty GH_TOKEN= is honoured and skips resolution"
: >"${CRED_LOG}"
run env -i HOME="${HOME}" PATH="${BASE_PATH}" GH_TOKEN='' GIT_CONFIG_GLOBAL="${AGENT_GITCONFIG}" \
  STUB_CRED_LOG="${CRED_LOG}" \
  /bin/bash -c "cd '${HOME}/projects/work/acme-widget' && '${AGENT_DIR}/gh' pr list"
assert_exit 0 "${RUN_RC}" "empty GH_TOKEN= succeeds"
assert_contains "${RUN_OUT}" $'GH_TOKEN=\n' "GH_TOKEN remains empty"
assert_eq "0" "$(wc -l <"${CRED_LOG}" | tr -d ' ')" "credential helper not called when GH_TOKEN="

run env -i HOME="${HOME}" PATH="${BASE_PATH}" GH_ENTERPRISE_TOKEN='' STUB_CRED_LOG="${CRED_LOG}" \
  /bin/bash -c "cd '${HOME}/projects/ghes' && '${AGENT_DIR}/gh' repo list"
assert_exit 0 "${RUN_RC}" "empty GH_ENTERPRISE_TOKEN= skips resolution"
assert_contains "${RUN_OUT}" $'GH_ENTERPRISE_TOKEN=\n' "GH_ENTERPRISE_TOKEN remains empty"

# -- 3. Agent session: repo-scoped vs account-wide commands -------------------
run_agent_gh() {
  local cwd="$1"
  shift
  : >"${CRED_LOG}"
  run env -i HOME="${HOME}" PATH="${BASE_PATH}" GIT_CONFIG_GLOBAL="${AGENT_GITCONFIG}" \
    STUB_CRED_LOG="${CRED_LOG}" STUB_CRED_MODE="${STUB_CRED_MODE:-ok}" STUB_CRED_TOKEN="ghs_bot_tok" \
    /bin/bash -c 'cd "$1" && shift && exec "$@"' _ "${cwd}" "${AGENT_DIR}/gh" "$@"
}

test_start "agent session uses App token for repo-scoped commands"
run_agent_gh "${HOME}/projects/work/acme-widget" pr list
assert_exit 0 "${RUN_RC}" "gh pr list"
assert_contains "${RUN_OUT}" "GH_TOKEN=ghs_bot_tok" "pr uses App token"
assert_eq "token acme/widget" "$(cat "${CRED_LOG}")" "pr resolved origin repo"

run_agent_gh "${HOME}/projects/work/acme-widget" issue view 42
assert_exit 0 "${RUN_RC}" "gh issue view"
assert_contains "${RUN_OUT}" "GH_TOKEN=ghs_bot_tok" "issue uses App token"
assert_eq "token acme/widget" "$(cat "${CRED_LOG}")" "issue resolved origin repo"

run_agent_gh "${HOME}/projects/work/acme-widget" pr list -R other/repo
assert_exit 0 "${RUN_RC}" "gh pr list -R"
assert_eq "token other/repo" "$(cat "${CRED_LOG}")" "-R overrides origin"

run_agent_gh "${HOME}/projects/work" api repos/org1/repo1/pulls
assert_exit 0 "${RUN_RC}" "gh api repos/o/r/..."
assert_contains "${RUN_OUT}" "GH_TOKEN=ghs_bot_tok" "api repos/... uses App token"
assert_eq "token org1/repo1" "$(cat "${CRED_LOG}")" "api repos/... parsed owner/repo"

run_agent_gh "${HOME}/projects/work/acme-widget" api '/repos/{owner}/{repo}/issues'
assert_exit 0 "${RUN_RC}" "gh api /repos/{owner}/{repo}/..."
assert_eq "token acme/widget" "$(cat "${CRED_LOG}")" "api placeholder resolved from origin"

run_agent_gh "${HOME}/projects/work/acme-widget" api -X POST graphql -f query='{viewer{login}}'
assert_exit 0 "${RUN_RC}" "gh api graphql inside checkout"
assert_contains "${RUN_OUT}" "GH_TOKEN=ghs_bot_tok" "graphql in checkout uses App token"
assert_eq "token acme/widget" "$(cat "${CRED_LOG}")" "graphql resolved origin"

run_agent_gh "${HOME}/projects/work" api graphql -f query='{viewer{login}}'
assert_exit 0 "${RUN_RC}" "gh api graphql outside checkout"
assert_contains "${RUN_OUT}" "GH_TOKEN=pat_work" "graphql outside checkout keeps PAT"
assert_eq "0" "$(wc -l <"${CRED_LOG}" | tr -d ' ')" "graphql outside checkout does not call credential helper"

run_agent_gh "${HOME}/projects/work/acme-widget" project item-list 1 --owner ACME
assert_exit 0 "${RUN_RC}" "gh project with checkout owner (case-insensitive)"
assert_contains "${RUN_OUT}" "GH_TOKEN=ghs_bot_tok" "project for checkout owner uses App token"
assert_eq "token acme/widget" "$(cat "${CRED_LOG}")" "project resolved origin"

run_agent_gh "${HOME}/projects/work/acme-widget" project item-list 1 --owner other-org
assert_exit 0 "${RUN_RC}" "gh project with different owner"
assert_contains "${RUN_OUT}" "GH_TOKEN=pat_work" "project for other owner keeps PAT"
assert_eq "0" "$(wc -l <"${CRED_LOG}" | tr -d ' ')" "project for other owner skips App token"

run_agent_gh "${HOME}/projects/work/acme-widget" project item-list 1 --owner @me
assert_exit 0 "${RUN_RC}" "gh project --owner @me"
assert_contains "${RUN_OUT}" "GH_TOKEN=pat_work" "project @me keeps PAT"

test_start "agent session keeps PAT for account-wide commands"
for cmd_args in "search repos foo" "repo list" "api user"; do
  # shellcheck disable=SC2086 # intentional word split on test subcommands
  run_agent_gh "${HOME}/projects/work/acme-widget" ${cmd_args}
  assert_exit 0 "${RUN_RC}" "gh ${cmd_args}"
  assert_contains "${RUN_OUT}" "GH_TOKEN=pat_work" "${cmd_args} keeps PAT"
  assert_eq "0" "$(wc -l <"${CRED_LOG}" | tr -d ' ')" "${cmd_args} does not call credential helper"
done

test_start "agent session fails closed when devbox-git-credential exits non-zero"
STUB_CRED_MODE=fail run_agent_gh "${HOME}/projects/work/acme-widget" pr list
assert_exit 1 "${RUN_RC}" "gh pr fails closed on credential error"
assert_eq "" "${RUN_OUT}" "real gh was never executed on credential error"

test_start "agent session falls back to PAT when no App is installed (empty token, exit 0)"
STUB_CRED_MODE=none run_agent_gh "${HOME}/projects/work/acme-widget" pr list
assert_exit 0 "${RUN_RC}" "gh pr falls back to PAT when no App covers repo"
assert_contains "${RUN_OUT}" "GH_TOKEN=pat_work" "uses PAT when no App covers repo"

# -- 4. Filtered-environment recovery (fenced/git and gh) ---------------------
test_start "fenced/git restores agent_fence when GIT_CONFIG_GLOBAL is unset"
FENCED_GIT_PATH="${BASH32_BIN}:${FENCED_DIR}:${AGENT_DIR}:${SPY_GIT_BIN}:/usr/bin:/bin"
run env -i HOME="${HOME}" PATH="${FENCED_GIT_PATH}" \
  SSH_AUTH_SOCK="/tmp/leaked.sock" GIT_AUTHOR_NAME="Human" VSCODE_GIT_IPC_HANDLE="leaked" \
  "${FENCED_DIR}/git" status
assert_exit 0 "${RUN_RC}" "fenced/git runs spy git"
assert_contains "${RUN_OUT}" "GIT_CONFIG_GLOBAL=${AGENT_GITCONFIG}" "GIT_CONFIG_GLOBAL restored"
assert_contains "${RUN_OUT}" "GIT_SSH_COMMAND=${AGENT_DIR}/devbox-git-no-ssh" "GIT_SSH_COMMAND restored"
assert_contains "${RUN_OUT}" "GIT_TERMINAL_PROMPT=0" "GIT_TERMINAL_PROMPT restored"
assert_contains "${RUN_OUT}" "GH_CONFIG_DIR=${HOME}/.config/devbox/gh" "GH_CONFIG_DIR restored"
assert_contains "${RUN_OUT}" "SSH_AUTH_SOCK=<unset>" "SSH_AUTH_SOCK cleared"
assert_contains "${RUN_OUT}" "GIT_AUTHOR_NAME=<unset>" "GIT_AUTHOR_NAME cleared"
assert_contains "${RUN_OUT}" "VSCODE_GIT_IPC_HANDLE=<unset>" "VSCODE_GIT_* cleared"
assert_contains "${RUN_OUT}" "ARGS=status" "argv preserved"

test_start "fenced/git preserves explicit non-empty GIT_CONFIG_GLOBAL override"
run env -i HOME="${HOME}" PATH="${FENCED_GIT_PATH}" \
  GIT_CONFIG_GLOBAL="/dev/null" SSH_AUTH_SOCK="/tmp/kept.sock" \
  "${FENCED_DIR}/git" status
assert_exit 0 "${RUN_RC}" "fenced/git with explicit GIT_CONFIG_GLOBAL"
assert_contains "${RUN_OUT}" "GIT_CONFIG_GLOBAL=/dev/null" "explicit GIT_CONFIG_GLOBAL kept"
assert_contains "${RUN_OUT}" "SSH_AUTH_SOCK=/tmp/kept.sock" "does not re-fence when GIT_CONFIG_GLOBAL was explicitly set"

test_start "gh shim restores agent_fence when fenced/ is on PATH and GIT_CONFIG_GLOBAL is unset"
: >"${CRED_LOG}"
FENCED_GH_PATH="${BASH32_BIN}:${FENCED_DIR}:${AGENT_DIR}:${HOME}/.local/bin:${REAL_BIN}:/usr/bin:/bin"
run env -i HOME="${HOME}" PATH="${FENCED_GH_PATH}" STUB_CRED_LOG="${CRED_LOG}" \
  STUB_CRED_MODE=ok STUB_CRED_TOKEN="ghs_refenced_tok" \
  /bin/bash -c "cd '${HOME}/projects/work/acme-widget' && '${AGENT_DIR}/gh' pr list"
assert_exit 0 "${RUN_RC}" "gh re-fences when fenced/ is on PATH"
assert_contains "${RUN_OUT}" "GIT_CONFIG_GLOBAL=${AGENT_GITCONFIG}" "gh restored GIT_CONFIG_GLOBAL"
assert_contains "${RUN_OUT}" "GH_CONFIG_DIR=${HOME}/.config/devbox/gh" "gh restored GH_CONFIG_DIR"
assert_contains "${RUN_OUT}" "GH_TOKEN=ghs_refenced_tok" "gh chose App token after re-fencing"
assert_eq "token acme/widget" "$(cat "${CRED_LOG}")" "credential helper invoked after re-fencing"

test_start "gh shim does NOT re-fence when fenced/ is absent from PATH"
: >"${CRED_LOG}"
run env -i HOME="${HOME}" PATH="${BASE_PATH}" STUB_CRED_LOG="${CRED_LOG}" \
  /bin/bash -c "cd '${HOME}/projects/work/acme-widget' && '${AGENT_DIR}/gh' pr list"
assert_exit 0 "${RUN_RC}" "non-fenced gh runs normally"
assert_contains "${RUN_OUT}" "GIT_CONFIG_GLOBAL=<unset>" "non-fenced gh leaves GIT_CONFIG_GLOBAL unset"
assert_contains "${RUN_OUT}" "GH_TOKEN=pat_work" "non-fenced gh uses PAT"
assert_eq "0" "$(wc -l <"${CRED_LOG}" | tr -d ' ')" "non-fenced gh does not call credential helper"

# -- 5. Co-author attribution on what an agent posts ---------------------------
TRAILER_WORK='Co-authored-by: Jane Work <jane@work.example>'
WIDGET="${HOME}/projects/work/acme-widget"

test_start "agent PR body and comments get the tree identity as co-author"
run_agent_gh "${WIDGET}" pr create --title 'feat: x' --body 'Adds x.'
assert_exit 0 "${RUN_RC}" "pr create --body"
assert_contains "${RUN_OUT}" $'ARG<--body>\nARG<Adds x.\n\n'"${TRAILER_WORK}>" "pr create body attributed"
assert_contains "${RUN_OUT}" $'ARG<--title>\nARG<feat: x>' "other flags kept"

run_agent_gh "${WIDGET}" pr comment 7 -b 'LGTM'
assert_contains "${RUN_OUT}" $'ARG<LGTM\n\n'"${TRAILER_WORK}>" "pr comment -b attributed"

run_agent_gh "${WIDGET}" pr review 7 --comment --body='Two nits.'
assert_contains "${RUN_OUT}" $'ARG<Two nits.\n\n'"${TRAILER_WORK}>" "pr review --body= attributed"

run_agent_gh "${WIDGET}" pr review 7 --approve
assert_eq "ARGS=pr review 7 --approve" "$(grep '^ARGS=' <<<"${RUN_OUT}")" "no body, nothing added"

mkdir -p "${TEST_TMP}/notes"
printf 'From a file. ![shot](./shot.png)\n' >"${TEST_TMP}/notes/body.md"
run_agent_gh "${WIDGET}" issue comment 3 --body-file "${TEST_TMP}/notes/body.md" --attach ./shot.png
assert_exit 0 "${RUN_RC}" "issue comment --body-file"
assert_contains "${RUN_OUT}" $'BODYFILE<From a file. ![shot](./shot.png)\n\n'"${TRAILER_WORK}>" "--body-file attributed"
assert_contains "${RUN_OUT}" "ARG<${TEST_TMP}/notes/.gh-body." "the copy sits beside the original, where --attach paths resolve"
assert_contains "${RUN_OUT}" $'ARG<--attach>\nARG<./shot.png>' "--attach kept"
assert_eq "body.md" "$(ls -A "${TEST_TMP}/notes")" "the copy is removed once gh exits"
assert_eq "From a file. ![shot](./shot.png)" "$(cat "${TEST_TMP}/notes/body.md")" "the original is left as it was"

run_agent_gh "${TEST_TMP}/notes" pr create --title t --body-file=body.md
assert_contains "${RUN_OUT}" "ARG<./.gh-body." "a relative --body-file= gets a relative copy"
assert_contains "${RUN_OUT}" "BODYFILE<From a file." "--body-file= read"

printf 'Done.\n\n%s\n' "${TRAILER_WORK}" >"${TEST_TMP}/notes/done.md"
run_agent_gh "${WIDGET}" pr comment 7 -F "${TEST_TMP}/notes/done.md"
assert_contains "${RUN_OUT}" $'ARG<--body-file>\nARG<'"${TEST_TMP}/notes/done.md>" "a file already attributed is passed on as is"

chmod 500 "${TEST_TMP}/notes"
run_agent_gh "${WIDGET}" pr comment 7 --body-file "${TEST_TMP}/notes/body.md"
chmod 700 "${TEST_TMP}/notes"
assert_contains "${RUN_OUT}" $'ARG<--body>\nARG<From a file. ![shot](./shot.png)\n\n'"${TRAILER_WORK}>" \
  "no copy possible beside it: --body instead"

: >"${CRED_LOG}"
run env -i HOME="${HOME}" PATH="${BASE_PATH}" GIT_CONFIG_GLOBAL="${AGENT_GITCONFIG}" \
  STUB_CRED_LOG="${CRED_LOG}" STUB_CRED_TOKEN="ghs_bot_tok" \
  /bin/bash -c 'cd "$1" && printf "From stdin." | "$2" pr comment 7 -F -' _ "${WIDGET}" "${AGENT_DIR}/gh"
assert_contains "${RUN_OUT}" $'ARG<From stdin.\n\n'"${TRAILER_WORK}>" "-F - reads stdin"

run_agent_gh "${WIDGET}" pr comment 7 --body $'Already.\n\nco-authored-by: jane work <jane@work.example>'
assert_not_contains "${RUN_OUT}" "${TRAILER_WORK}" "an existing trailer is not repeated"

run_agent_gh "${WIDGET}" pr comment 7 --body-file "${TEST_TMP}/missing.md"
assert_contains "${RUN_OUT}" $'ARG<--body-file>\nARG<'"${TEST_TMP}/missing.md>" "unreadable file passed on for gh to report"

run_agent_gh "${WIDGET}" pr list --search 'body'
assert_eq "ARGS=pr list --search body" "$(grep '^ARGS=' <<<"${RUN_OUT}")" "other subcommands untouched"

run_agent_gh "${WIDGET}" pr new --title t --body 'Aliased.'
assert_contains "${RUN_OUT}" $'ARG<Aliased.\n\n'"${TRAILER_WORK}>" "gh pr new attributed"
run_agent_gh "${WIDGET}" issue new --title t -b 'Aliased.'
assert_contains "${RUN_OUT}" $'ARG<Aliased.\n\n'"${TRAILER_WORK}>" "gh issue new attributed"

run_agent_gh "${WIDGET}" pr -R acme/widget comment 7 --body 'Repo first.'
assert_contains "${RUN_OUT}" $'ARG<pr>\nARG<-R>\nARG<acme/widget>\nARG<comment>\nARG<7>\nARG<--body>\nARG<Repo first.\n\n'"${TRAILER_WORK}>" \
  "-R before the subcommand: attributed, order kept"
run_agent_gh "${WIDGET}" issue --repo=acme/widget comment 7 --body 'Repo first.'
assert_contains "${RUN_OUT}" $'ARG<Repo first.\n\n'"${TRAILER_WORK}>" "--repo= before the subcommand"
run_agent_gh "${WIDGET}" pr -R acme/widget list --search body
assert_not_contains "${RUN_OUT}" "Co-authored-by" "-R before a read-only subcommand: untouched"

test_start "agent gh api body fields on pulls and issues get the co-author"
run_agent_gh "${WIDGET}" api -X POST 'repos/{owner}/{repo}/pulls/7/comments/99/replies' -f body='Fixed.'
assert_contains "${RUN_OUT}" $'ARG<-f>\nARG<body=Fixed.\n\n'"${TRAILER_WORK}>" "review reply attributed"

printf 'Long reply.\n' >"${TEST_TMP}/reply.md"
run_agent_gh "${WIDGET}" api repos/acme/widget/issues/7/comments -F body=@"${TEST_TMP}/reply.md" -F draft=false
assert_contains "${RUN_OUT}" $'ARG<-f>\nARG<body=Long reply.\n\n'"${TRAILER_WORK}>" "-F body=@file read and attributed"
assert_contains "${RUN_OUT}" $'ARG<-F>\nARG<draft=false>' "other typed fields kept"

run_agent_gh "${WIDGET}" api repos/acme/widget/releases -f body='Notes.'
assert_not_contains "${RUN_OUT}" "${TRAILER_WORK}" "endpoints outside pulls and issues untouched"

run_agent_gh "${WIDGET}" api graphql -f query='mutation { x }'
assert_not_contains "${RUN_OUT}" "${TRAILER_WORK}" "graphql untouched"

test_start "the co-author follows the target repository's owner, then the tree"
# In the personal tree, but owned by an org [work] claims: the work identity,
# as git credits a commit there.
PERSONAL_CLONE="${HOME}/projects/corp-app"
GIT_CONFIG_GLOBAL=/dev/null git init -q "${PERSONAL_CLONE}"
GIT_CONFIG_GLOBAL=/dev/null git -C "${PERSONAL_CLONE}" remote add origin git@github.com:acme-corp/app.git
run_agent_gh "${PERSONAL_CLONE}" pr comment 7 --body 'Org.'
assert_contains "${RUN_OUT}" $'ARG<Org.\n\n'"${TRAILER_WORK}>" "origin owned by the identity's org, case ignored"
run_agent_gh "${HOME}" pr comment 7 -R Acme-Corp/app --body 'Org.'
assert_contains "${RUN_OUT}" $'ARG<Org.\n\n'"${TRAILER_WORK}>" "-R names the org"
run_agent_gh "${HOME}" api repos/acme-corp/app/issues/7/comments -f body='Org.'
assert_contains "${RUN_OUT}" $'ARG<body=Org.\n\n'"${TRAILER_WORK}>" "gh api endpoint names the org"
run_agent_gh "${WIDGET}" pr comment 7 -R someone/else --body 'Other.'
assert_contains "${RUN_OUT}" $'ARG<Other.\n\n'"${TRAILER_WORK}>" "an unclaimed owner keeps the tree's identity"

test_start "the co-author follows the tree, and only agent sessions get one"
run_agent_gh "${HOME}" issue create --title t --body 'Personal.'
assert_contains "${RUN_OUT}" $'ARG<Personal.\n\nCo-authored-by: Jane Personal <jane@personal.example>>' "default identity outside every tree"

run env -i HOME="${HOME}" PATH="${BASE_PATH}" STUB_CRED_LOG="${CRED_LOG}" \
  /bin/bash -c 'cd "$1" && shift && exec "$@"' _ "${WIDGET}" "${AGENT_DIR}/gh" pr comment 7 --body 'Mine.'
assert_contains "${RUN_OUT}" "ARGS=pr comment 7 --body Mine." "your own gh is left alone"
assert_not_contains "${RUN_OUT}" "Co-authored-by" "no trailer outside an agent session"

finish_suite "test_gh_shim.sh"
