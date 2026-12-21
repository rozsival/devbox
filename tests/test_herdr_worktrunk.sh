#!/usr/bin/env bash
# Tests for home/.local/libexec/herdr-worktrunk/worktrunk.sh: the PATH its popups run wt with.
set -euo pipefail

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
setup_test_tmp

WORKTRUNK="${REPO_ROOT}/home/.local/libexec/herdr-worktrunk/worktrunk.sh"
export HOME="${TEST_TMP}/home"
mkdir -p "${HOME}/.local/bin" "${TEST_TMP}/tools" "${TEST_TMP}/repo"
git init -q "${TEST_TMP}/repo"
cd "${TEST_TMP}/repo"

# wt stands in for worktrunk running a project hook that needs a tool from the shell rc.
cat >"${HOME}/.local/bin/wt" <<'EOF'
#!/bin/sh
[ "$1" = herdr ] || exit 1
printf 'PATH=%s\n' "$PATH"
hook-tool
EOF
printf '#!/bin/sh\necho hook-tool ran\n' >"${TEST_TMP}/tools/hook-tool"
chmod +x "${HOME}/.local/bin/wt" "${TEST_TMP}/tools/hook-tool"

server_path="$(dirname "$(command -v git)"):/usr/bin:/bin"

# The create popup, as a herdr server with a bare PATH and login shell $1 starts it.
create() {
  run_stdin $'feature\n' env PATH="${server_path}" SHELL="$1" /bin/bash "${WORKTRUNK}" pane create
}

test_start "login shell PATH reaches the hooks"
cat >"${HOME}/.bash_profile" <<EOF
echo 'noise from the rc'
export PATH="${TEST_TMP}/tools:\${PATH}"
EOF
create /bin/bash
assert_exit 0 "${RUN_RC}" "create"
assert_contains "${RUN_OUT}" "hook-tool ran" "tool from the shell rc"
assert_not_contains "${RUN_OUT}" "noise" "rc output"
assert_contains "${RUN_OUT}" ":${server_path}" "server PATH kept"

test_start "unusable login shell keeps the server PATH"
create "${TEST_TMP}/no-such-shell"
assert_exit 1 "${RUN_RC}" "create without the tool"
assert_contains "${RUN_OUT}" "PATH=${HOME}/.local/bin:${server_path}" "server PATH plus ~/.local/bin"
assert_contains "${RUN_OUT}" "wt herdr feature failed" "failure reported"

finish_suite "test_herdr_worktrunk.sh"
