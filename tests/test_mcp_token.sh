#!/usr/bin/env bash
# Regression tests for home/.local/bin/mcp-token.
# Executed under /bin/bash to verify macOS bash 3.2 compatibility at runtime.
set -euo pipefail

# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

setup_test_tmp

MCP_TOKEN_BIN="${REPO_ROOT}/home/.local/bin/mcp-token"
export HOME="${TEST_TMP}/home"
SECRETS_FILE="${HOME}/.config/devbox/secrets.env"
mkdir -p "${HOME}/.config/devbox"

# -- 1. Missing secrets.env ---------------------------------------------------
test_start "missing secrets.env fails"
run /bin/bash "${MCP_TOKEN_BIN}" my-server
assert_exit 1 "${RUN_RC}" "missing secrets.env exits 1"
assert_contains "${RUN_ERR}" "missing" "error mentions missing file"

# -- 2. Populate secrets.env (including canary commands proving no sourcing) --
CANARY_BARE="${TEST_TMP}/canary_bare"
CANARY_SUBSHELL="${TEST_TMP}/canary_subshell"
cat >"${SECRETS_FILE}" <<EOF
# Canary commands: mcp-token must NEVER source this file!
touch "${CANARY_BARE}"
MCP_TOKEN_MY_SERVER=tok_first
export MCP_TOKEN_MY_SERVER="tok_secret_123" # trailing comment
  export   MCP_TOKEN_FOO_BAR_BAZ=tok_bare_456
MCP_TOKEN_SINGLE_Q='tok\$literal_789' # single-quoted dollar is literal
MCP_TOKEN_DUP=old_val
MCP_TOKEN_DUP=new_val

# Invalid / dangerous values
MCP_TOKEN_EXPAND_DBL="\$FOO"
MCP_TOKEN_BACKTICK_DBL="\`id\`"
MCP_TOKEN_BARE_VAR=\$FOO
MCP_TOKEN_BARE_SUB=\$(touch "${CANARY_SUBSHELL}")
MCP_TOKEN_BARE_GLOB=tok*
MCP_TOKEN_BARE_SEMI=tok;id
MCP_TOKEN_SPACE="tok with space"
MCP_TOKEN_BACKSLASH='tok\\slash'
MCP_TOKEN_QUOTE='tok"quote'
MCP_TOKEN_EMPTY=
MCP_TOKEN_EMPTY_Q=""
EOF
printf 'MCP_TOKEN_CR=tok_cr\r\n' >>"${SECRETS_FILE}"

# -- 3. Normalization, default JSON, --raw, --check, CLAUDE_CODE_MCP_SERVER_NAME
test_start "name normalization and output modes"
run /bin/bash "${MCP_TOKEN_BIN}" my-server
assert_exit 0 "${RUN_RC}" "default JSON mode"
assert_eq '{"Authorization":"Bearer tok_secret_123"}' "${RUN_OUT}" "default JSON output"

run /bin/bash "${MCP_TOKEN_BIN}" --raw my-server
assert_exit 0 "${RUN_RC}" "--raw mode"
assert_eq "Bearer tok_secret_123" "${RUN_OUT}" "--raw output"

run /bin/bash "${MCP_TOKEN_BIN}" --check my-server
assert_exit 0 "${RUN_RC}" "--check mode"
assert_contains "${RUN_OUT}" "MCP_TOKEN_MY_SERVER resolves" "--check message"
assert_not_contains "${RUN_OUT}" "tok_secret_123" "--check must never print the token"

run env CLAUDE_CODE_MCP_SERVER_NAME=my-server /bin/bash "${MCP_TOKEN_BIN}"
assert_exit 0 "${RUN_RC}" "CLAUDE_CODE_MCP_SERVER_NAME fallback"
assert_eq '{"Authorization":"Bearer tok_secret_123"}' "${RUN_OUT}" "uses env server name"

run env CLAUDE_CODE_MCP_SERVER_NAME=wrong /bin/bash "${MCP_TOKEN_BIN}" --raw foo.bar/baz
assert_exit 0 "${RUN_RC}" "explicit arg overrides CLAUDE_CODE_MCP_SERVER_NAME and normalizes punctuation"
assert_eq "Bearer tok_bare_456" "${RUN_OUT}" "punctuation normalized to underscores"

run /bin/bash "${MCP_TOKEN_BIN}" --raw single-q
assert_exit 0 "${RUN_RC}" "single-quoted literal dollar accepted"
assert_eq "Bearer tok\$literal_789" "${RUN_OUT}" "single-quoted value preserved"

run /bin/bash "${MCP_TOKEN_BIN}" --raw dup
assert_exit 0 "${RUN_RC}" "last assignment wins"
assert_eq "Bearer new_val" "${RUN_OUT}" "last assignment value"

# -- 4. Invalid server names & CLI usage --------------------------------------
test_start "invalid server names and CLI errors"
run env -u CLAUDE_CODE_MCP_SERVER_NAME /bin/bash "${MCP_TOKEN_BIN}"
assert_exit 1 "${RUN_RC}" "missing server name exits 1"

run /bin/bash "${MCP_TOKEN_BIN}" "has space"
assert_exit 1 "${RUN_RC}" "whitespace in server name rejected"

run /bin/bash "${MCP_TOKEN_BIN}" -- "---"
assert_exit 1 "${RUN_RC}" "server name with no alphanumeric rejected"

run /bin/bash "${MCP_TOKEN_BIN}" --bogus my-server
assert_exit 2 "${RUN_RC}" "unknown flag exits 2"

run /bin/bash "${MCP_TOKEN_BIN}" a b
assert_exit 2 "${RUN_RC}" "too many args exits 2"

run /bin/bash "${MCP_TOKEN_BIN}" --help
assert_exit 0 "${RUN_RC}" "--help exits 0"

# -- 5. Refuses shell-expandable, control-char, quote, backslash, missing, empty
test_start "refuses unsafe, empty and missing values"
for bad in expand-dbl backtick-dbl bare-var bare-sub bare-glob bare-semi space backslash quote cr empty empty-q nonexistent; do
  run /bin/bash "${MCP_TOKEN_BIN}" "${bad}"
  assert_exit 1 "${RUN_RC}" "should reject ${bad}"
  assert_eq "" "${RUN_OUT}" "stdout empty on failure for ${bad}"
done

# -- 6. Never sources secrets.env (canaries never touched) --------------------
test_start "secrets.env is never sourced or executed"
assert_file_not_exists "${CANARY_BARE}" "bare command in secrets.env must not execute"
assert_file_not_exists "${CANARY_SUBSHELL}" "subshell command in secrets.env must not execute"

finish_suite "test_mcp_token.sh"
