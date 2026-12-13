# shellcheck shell=bash
# Shared assertion and harness helpers for tests/test_*.sh.
# Kept bash 3.2 compatible so laptop-side test suites execute under macOS /bin/bash.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export REPO_ROOT

TESTS_PASSED=0
TESTS_FAILED=0
CURRENT_TEST='(setup)'
TEST_TMP=''
RUN_OUT=''
RUN_ERR=''
RUN_RC=0

# Clear caller credentials and devbox overrides so suites stay hermetic and a
# failing assertion can never echo a live token from the invoking shell.
sanitize_test_env() {
  unset GH_TOKEN GH_ENTERPRISE_TOKEN GITHUB_TOKEN GITHUB_ENTERPRISE_TOKEN GH_HOST GH_REPO GH_CONFIG_DIR
  unset "${!GH_TOKEN_@}"
  unset DEVBOX_IDENTITIES_FILE DEVBOX_IDENTITIES_TEMPLATE_DIR DEVBOX_ENV
  unset CLAUDE_CODE_MCP_SERVER_NAME CREDENTIALS_DIRECTORY SO_COOKIE
}

setup_test_tmp() {
  local raw
  sanitize_test_env
  raw="$(mktemp -d "${TMPDIR:-/tmp}/devbox-test.XXXXXX")"
  TEST_TMP="$(cd "${raw}" && pwd -P)"
  trap 'rm -rf "${TEST_TMP}"' EXIT
}

# Pin `bash` to `/bin/bash` in a directory prepended to PATH so child scripts
# invoked via `#!/usr/bin/env bash` also run under macOS bash 3.2.
pin_bash32_in_dir() {
  local dir="$1"
  mkdir -p "${dir}"
  ln -sf /bin/bash "${dir}/bash"
}

test_start() {
  CURRENT_TEST="$1"
}

pass() {
  TESTS_PASSED=$((TESTS_PASSED + 1))
}

fail() {
  printf '  FAIL [%s]: %s\n' "${CURRENT_TEST}" "$*" >&2
  TESTS_FAILED=$((TESTS_FAILED + 1))
}

assert_eq() {
  local expected="$1" actual="$2" msg="${3:-expected equality}"
  if [[ ${actual} == "${expected}" ]]; then
    pass
  else
    fail "${msg}: expected $(printf '%q' "${expected}"), got $(printf '%q' "${actual}")"
  fi
}

assert_ne() {
  local unexpected="$1" actual="$2" msg="${3:-expected inequality}"
  if [[ ${actual} != "${unexpected}" ]]; then
    pass
  else
    fail "${msg}: did not expect $(printf '%q' "${unexpected}")"
  fi
}

assert_contains() {
  local haystack="$1" needle="$2" msg="${3:-expected substring}"
  case "${haystack}" in
  *"${needle}"*) pass ;;
  *) fail "${msg}: expected $(printf '%q' "${needle}") in $(printf '%q' "${haystack}")" ;;
  esac
}

assert_not_contains() {
  local haystack="$1" needle="$2" msg="${3:-unexpected substring}"
  case "${haystack}" in
  *"${needle}"*) fail "${msg}: did not expect $(printf '%q' "${needle}") in $(printf '%q' "${haystack}")" ;;
  *) pass ;;
  esac
}

assert_match() {
  local value="$1" regex="$2" msg="${3:-expected regex match}"
  if [[ ${value} =~ ${regex} ]]; then
    pass
  else
    fail "${msg}: value $(printf '%q' "${value}") did not match /${regex}/"
  fi
}

assert_exit() {
  local expected="$1" actual="$2" msg="${3:-exit status}"
  if [[ ${actual} -eq ${expected} ]]; then
    pass
  else
    fail "${msg}: expected exit ${expected}, got ${actual} (stdout=$(printf '%q' "${RUN_OUT}"), stderr=$(printf '%q' "${RUN_ERR}"))"
  fi
}

assert_exit_nonzero() {
  local actual="$1" msg="${2:-expected non-zero exit}"
  if [[ ${actual} -ne 0 ]]; then
    pass
  else
    fail "${msg}: expected non-zero exit, got 0 (stdout=$(printf '%q' "${RUN_OUT}"), stderr=$(printf '%q' "${RUN_ERR}"))"
  fi
}

assert_file_exists() {
  local path="$1" msg="${2:-expected file to exist}"
  if [[ -e ${path} ]]; then
    pass
  else
    fail "${msg}: ${path} does not exist"
  fi
}

assert_file_not_exists() {
  local path="$1" msg="${2:-expected file not to exist}"
  if [[ ! -e ${path} ]]; then
    pass
  else
    fail "${msg}: ${path} unexpectedly exists"
  fi
}

# Run a command capturing stdout, stderr and exit status into RUN_OUT, RUN_ERR, RUN_RC.
run() {
  local out_file err_file
  out_file="$(mktemp "${TEST_TMP}/run.out.XXXXXX")"
  err_file="$(mktemp "${TEST_TMP}/run.err.XXXXXX")"
  RUN_RC=0
  "$@" >"${out_file}" 2>"${err_file}" || RUN_RC=$?
  RUN_OUT="$(cat "${out_file}")"
  RUN_ERR="$(cat "${err_file}")"
  rm -f "${out_file}" "${err_file}"
}

# Same as `run`, feeding $1 on stdin.
run_stdin() {
  local input="$1"
  shift
  local out_file err_file
  out_file="$(mktemp "${TEST_TMP}/run.out.XXXXXX")"
  err_file="$(mktemp "${TEST_TMP}/run.err.XXXXXX")"
  # shellcheck disable=SC2034 # read by test suites after run_stdin
  RUN_RC=0
  # shellcheck disable=SC2034 # read by test suites after run_stdin
  printf '%s' "${input}" | "$@" >"${out_file}" 2>"${err_file}" || RUN_RC=$?
  RUN_OUT="$(cat "${out_file}")"
  RUN_ERR="$(cat "${err_file}")"
  rm -f "${out_file}" "${err_file}"
}

finish_suite() {
  local name="$1"
  if ((TESTS_FAILED > 0)); then
    printf '[FAIL] %s (%d passed, %d failed)\n' "${name}" "${TESTS_PASSED}" "${TESTS_FAILED}" >&2
    exit 1
  fi
  printf '[PASS] %s (%d assertions)\n' "${name}" "${TESTS_PASSED}"
}
