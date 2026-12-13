#!/usr/bin/env bash
# Zero-dependency automated test runner for devbox.
# Runs laptop/bash-3.2 suites under /bin/bash and host/bash-4+ suites under bash >= 4.2.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tests_dir="${repo_root}/tests"

find_bash4() {
  local candidate version
  for candidate in "$(command -v bash 2>/dev/null || true)" /opt/homebrew/bin/bash /usr/local/bin/bash /bin/bash; do
    [[ -n ${candidate} && -x ${candidate} ]] || continue
    # shellcheck disable=SC2016 # expanded by the candidate bash, not the outer shell
    version="$("${candidate}" -c 'printf "%d.%d" "${BASH_VERSINFO[0]}" "${BASH_VERSINFO[1]}"' 2>/dev/null || true)"
    case "${version}" in
    [5-9].* | [1-9][0-9].* | 4.[2-9]* | 4.[1-9][0-9]*)
      printf '%s\n' "${candidate}"
      return 0
      ;;
    esac
  done
  return 1
}

BASH4_BIN="$(find_bash4 || true)"
if [[ -z ${BASH4_BIN} ]]; then
  printf 'tests/run.sh: bash >= 4.2 is required (on macOS: brew install bash)\n' >&2
  exit 1
fi
export DEVBOX_TEST_BASH4="${BASH4_BIN}"

suites=()
if (($# > 0)); then
  for arg in "$@"; do
    if [[ -f ${arg} ]]; then
      suites+=("${arg}")
    elif [[ -f "${tests_dir}/${arg}" ]]; then
      suites+=("${tests_dir}/${arg}")
    else
      printf 'tests/run.sh: unknown test suite: %s\n' "${arg}" >&2
      exit 1
    fi
  done
else
  for f in "${tests_dir}"/test_*.sh; do
    [[ -f ${f} ]] || continue
    suites+=("${f}")
  done
fi

if ((${#suites[@]} == 0)); then
  printf 'tests/run.sh: no test suites found in %s\n' "${tests_dir}" >&2
  exit 1
fi

passed=0
failed=0
for suite in "${suites[@]}"; do
  shell_bin='/bin/bash'
  if grep -q '^# test-shell: bash4$' "${suite}"; then
    shell_bin="${BASH4_BIN}"
  fi
  if "${shell_bin}" "${suite}"; then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
  fi
done

printf '\nSummary: %d/%d suites passed\n' "${passed}" "$((passed + failed))"
((failed == 0))
