#!/usr/bin/env bash
# Regression tests for home/.local/libexec/devbox-agent/devbox-git-credential.
# Covers both the laptop local-signing path and the Devbox token-broker client
# path, executed under /bin/bash to verify macOS bash 3.2 compatibility.
set -euo pipefail

# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

setup_test_tmp

CRED_SRC="${REPO_ROOT}/home/.local/libexec/devbox-agent/devbox-git-credential"
export HOME="${TEST_TMP}/home"
export XDG_RUNTIME_DIR="${TEST_TMP}/runtime"
mkdir -p "${HOME}/.config/devbox" "${HOME}/.config/work/app" "${HOME}/projects/work" \
  "${HOME}/.local/bin" "${HOME}/.local/libexec" "${XDG_RUNTIME_DIR}" "${TEST_TMP}/client"

# Patch only DEVBOX_MARKER and BROKER_SOCKET on a throwaway copy so both the
# laptop path (marker absent) and the Devbox broker path (marker present) work
# identically on macOS and inside a Devbox container where /etc/devbox-env exists.
CRED_BIN="${TEST_TMP}/client/devbox-git-credential"
DEVBOX_MARKER_FILE="${TEST_TMP}/devbox-env"
BROKER_SOCK_FILE="${TEST_TMP}/broker.sock"

grep -qxF "readonly DEVBOX_MARKER='/etc/devbox-env'" "${CRED_SRC}" || {
  printf 'test_git_credential.sh: expected DEVBOX_MARKER line changed\n' >&2
  exit 1
}
grep -qxF "readonly BROKER_SOCKET='/run/devbox-broker/broker.sock'" "${CRED_SRC}" || {
  printf 'test_git_credential.sh: expected BROKER_SOCKET line changed\n' >&2
  exit 1
}
sed \
  -e "s|readonly DEVBOX_MARKER='/etc/devbox-env'|readonly DEVBOX_MARKER='${DEVBOX_MARKER_FILE}'|" \
  -e "s|readonly BROKER_SOCKET='/run/devbox-broker/broker.sock'|readonly BROKER_SOCKET='${BROKER_SOCK_FILE}'|" \
  "${CRED_SRC}" >"${CRED_BIN}"
chmod +x "${CRED_BIN}"

ln -sf "${REPO_ROOT}/home/.local/libexec/devbox-identities" "${HOME}/.local/libexec/devbox-identities"
ln -sf "${REPO_ROOT}/home/.local/bin/devbox-gh-token" "${HOME}/.local/bin/devbox-gh-token"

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
app = ~/.config/work/app
EOF

cat >"${HOME}/.config/devbox/secrets.env" <<'EOF'
GH_TOKEN_PERSONAL=pat_personal_123
GH_TOKEN_WORK=pat_work_456
EOF

# Generate real ephemeral RSA key for the laptop App path.
printf '111\n' >"${HOME}/.config/work/app/app-id"
openssl genrsa 2048 >"${HOME}/.config/work/app/app.pem" 2>/dev/null
chmod 600 "${HOME}/.config/work/app/app.pem"

MOCK_BIN="${TEST_TMP}/mock-bin"
pin_bash32_in_dir "${MOCK_BIN}"

CURL_LOG="${TEST_TMP}/curl.log"
CURL_PLAN="${TEST_TMP}/curl.plan"
cat >"${MOCK_BIN}/curl" <<'MOCK'
#!/bin/bash
set -euo pipefail
method='GET'
out_file=''
data=''
url=''
while (($# > 0)); do
  case "$1" in
  -X)
    method="$2"
    shift 2
    ;;
  -o)
    out_file="$2"
    shift 2
    ;;
  -d)
    data="$2"
    shift 2
    ;;
  -H | -w | --proto | --max-time)
    shift 2
    ;;
  -*)
    shift
    ;;
  *)
    url="$1"
    shift
    ;;
  esac
done
auth_header="$(cat)"
printf '%s\t%s\t%s\t%s\n' "${method}" "${url}" "${auth_header}" "${data}" >>"${MOCK_CURL_LOG}"
if [[ ! -s ${MOCK_CURL_PLAN} ]]; then
  printf 'mock curl: unexpected call %s %s\n' "${method}" "${url}" >&2
  exit 7
fi
IFS=$'\t' read -r code resp_body <"${MOCK_CURL_PLAN}"
tail -n +2 "${MOCK_CURL_PLAN}" >"${MOCK_CURL_PLAN}.next"
mv "${MOCK_CURL_PLAN}.next" "${MOCK_CURL_PLAN}"
printf '%s' "${resp_body}" >"${out_file}"
printf '%s' "${code}"
MOCK
chmod +x "${MOCK_BIN}/curl"

# Mock timeout so broker client tests work even without GNU coreutils on macOS.
cat >"${MOCK_BIN}/timeout" <<'MOCK'
#!/bin/bash
shift
exec "$@"
MOCK
chmod +x "${MOCK_BIN}/timeout"

SOCAT_LOG="${TEST_TMP}/socat.log"
SOCAT_REPLY="${TEST_TMP}/socat.reply"
cat >"${MOCK_BIN}/socat" <<'MOCK'
#!/bin/bash
set -euo pipefail
req="$(cat)"
printf '%s\n' "${req}" >>"${MOCK_SOCAT_LOG}"
if [[ -n ${MOCK_SOCAT_CMD:-} ]]; then
  printf '%s\n' "${req}" | "${MOCK_SOCAT_CMD}"
  exit $?
fi
if [[ ${MOCK_SOCAT_FAIL:-0} == 1 ]]; then
  printf 'socat connection refused\n' >&2
  exit 1
fi
cat "${MOCK_SOCAT_REPLY}"
MOCK
chmod +x "${MOCK_BIN}/socat"

export PATH="${MOCK_BIN}:${HOME}/.local/bin:${PATH}"
export MOCK_CURL_LOG="${CURL_LOG}"
export MOCK_CURL_PLAN="${CURL_PLAN}"
export MOCK_SOCAT_LOG="${SOCAT_LOG}"
export MOCK_SOCAT_REPLY="${SOCAT_REPLY}"

plan_curl() {
  : >"${CURL_LOG}"
  : >"${CURL_PLAN}"
  while (($# >= 2)); do
    printf '%s\t%s\n' "$1" "$2" >>"${CURL_PLAN}"
    shift 2
  done
}

# =============================================================================
# Part A: Laptop path (local app.pem + mocked curl; marker file absent)
# =============================================================================
rm -f "${DEVBOX_MARKER_FILE}"

test_start "laptop: explain returns app installation or pat fallback"
plan_curl 200 '{"id":777}'
run /bin/bash "${CRED_BIN}" explain acme/widget "${HOME}/projects/work"
assert_exit 0 "${RUN_RC}" "explain app installed"
assert_eq "app:work:777" "${RUN_OUT}" "explain output"

plan_curl 404 '{"message":"Not Found"}'
run /bin/bash "${CRED_BIN}" explain acme/uninstalled "${HOME}/projects/work"
assert_exit 0 "${RUN_RC}" "explain no app"
assert_eq "pat:work" "${RUN_OUT}" "explain falls back to pat:<slug>"

test_start "laptop: token caches result and forget clears cache"
plan_curl 200 '{"id":777}' 201 '{"token":"ghs_laptop_cached_1"}'
run /bin/bash "${CRED_BIN}" token acme/widget "${HOME}/projects/work"
assert_exit 0 "${RUN_RC}" "first token call"
assert_eq "ghs_laptop_cached_1" "${RUN_OUT}" "first token value"
assert_eq "2" "$(wc -l <"${CURL_LOG}" | tr -d ' ')" "two API calls on cache miss"

# Second call hits cache: zero curl calls
plan_curl
run /bin/bash "${CRED_BIN}" token acme/widget "${HOME}/projects/work"
assert_exit 0 "${RUN_RC}" "cached token call"
assert_eq "ghs_laptop_cached_1" "${RUN_OUT}" "cached token value"
assert_eq "0" "$(wc -l <"${CURL_LOG}" | tr -d ' ')" "zero API calls on cache hit"

# forget removes cache entry so next call hits API again
run /bin/bash "${CRED_BIN}" forget acme/widget
assert_exit 0 "${RUN_RC}" "forget repo"
assert_contains "${RUN_OUT}" "forgot" "forget reports dropped entry"

plan_curl 200 '{"id":777}' 201 '{"token":"ghs_laptop_fresh_2"}'
run /bin/bash "${CRED_BIN}" token acme/widget "${HOME}/projects/work"
assert_exit 0 "${RUN_RC}" "post-forget token call"
assert_eq "ghs_laptop_fresh_2" "${RUN_OUT}" "fresh token after forget"
assert_eq "2" "$(wc -l <"${CURL_LOG}" | tr -d ' ')" "API called again after forget"

test_start "laptop: get outputs credentials, falls back to PAT on 404, and ignores unknown hosts"
run_stdin $'protocol=https\nhost=github.com\npath=acme/widget.git\n\n' \
  /bin/bash -c "cd '${HOME}/projects/work' && /bin/bash '${CRED_BIN}' get"
assert_exit 0 "${RUN_RC}" "get from cached app token"
assert_contains "${RUN_OUT}" "username=x-access-token" "get username"
assert_contains "${RUN_OUT}" "password=ghs_laptop_fresh_2" "get app password"

plan_curl 404 '{"message":"Not Found"}'
run_stdin $'protocol=https\nhost=github.com\npath=acme/noapp.git\n\n' \
  /bin/bash -c "cd '${HOME}/projects/work' && /bin/bash '${CRED_BIN}' get"
assert_exit 0 "${RUN_RC}" "get with 404 falls back to PAT"
assert_contains "${RUN_OUT}" "password=pat_work_456" "get uses work PAT"

run_stdin $'protocol=https\nhost=gitlab.example.com\npath=acme/repo.git\n\n' \
  /bin/bash "${CRED_BIN}" get
assert_exit 0 "${RUN_RC}" "unknown host exits 0 silently"
assert_eq "" "${RUN_OUT}" "unknown host prints nothing"

run_stdin $'protocol=http\nhost=github.com\npath=acme/repo.git\n\n' \
  /bin/bash "${CRED_BIN}" get
assert_exit 0 "${RUN_RC}" "non-https exits 0 silently"
assert_eq "" "${RUN_OUT}" "non-https prints nothing"

test_start "laptop: fail closed on HTTP error (token exits 1, get outputs quit=1, never cached)"
run /bin/bash "${CRED_BIN}" forget
plan_curl 500 '{"message":"boom"}'
run /bin/bash "${CRED_BIN}" token acme/broken "${HOME}/projects/work"
assert_exit 1 "${RUN_RC}" "token exits 1 on HTTP 500"
assert_eq "" "${RUN_OUT}" "token prints nothing on error"

plan_curl 500 '{"message":"boom"}'
run_stdin $'protocol=https\nhost=github.com\npath=acme/broken.git\n\n' \
  /bin/bash -c "cd '${HOME}/projects/work' && /bin/bash '${CRED_BIN}' get"
assert_exit 1 "${RUN_RC}" "get exits 1 on HTTP 500"
assert_eq "quit=1" "${RUN_OUT}" "get emits quit=1 so git does not try askpass or PAT"

test_start "laptop: mint is uncached, narrows permissions, and does not pollute repo cache"
run /bin/bash "${CRED_BIN}" forget
plan_curl 200 '{"id":777}' 201 '{"token":"ghs_full_cached"}'
run /bin/bash "${CRED_BIN}" token acme/widget "${HOME}/projects/work"
assert_exit 0 "${RUN_RC}" "seed repo cache"

plan_curl 200 '{"id":777}' 201 '{"token":"ghs_narrow_1"}'
run /bin/bash "${CRED_BIN}" mint acme/widget '{"contents":"read"}' "${HOME}/projects/work"
assert_exit 0 "${RUN_RC}" "first narrowed mint"
assert_eq "work ghs_narrow_1" "${RUN_OUT}" "mint prints <slug> <token>"
post_body="$(sed -n '2p' "${CURL_LOG}" | cut -f4)"
assert_eq '{"contents":"read"}' "$(jq -c '.permissions' <<<"${post_body}")" "mint passes permissions to GitHub"

# Second mint hits API again (uncached)
plan_curl 200 '{"id":777}' 201 '{"token":"ghs_narrow_2"}'
run /bin/bash "${CRED_BIN}" mint acme/widget '{"contents":"read"}' "${HOME}/projects/work"
assert_exit 0 "${RUN_RC}" "second narrowed mint"
assert_eq "work ghs_narrow_2" "${RUN_OUT}" "second mint returns fresh token"

# Repo cache MUST still hold ghs_full_cached (not polluted by narrowed mint)
plan_curl
run /bin/bash "${CRED_BIN}" token acme/widget "${HOME}/projects/work"
assert_exit 0 "${RUN_RC}" "cached full token survives mint"
assert_eq "ghs_full_cached" "${RUN_OUT}" "mint did not overwrite repo cache"

# Mint for an uncached repo must not create a cache entry either
plan_curl 200 '{"id":777}' 201 '{"token":"ghs_uncached_mint"}'
run /bin/bash "${CRED_BIN}" mint acme/only-mint '{"issues":"read"}' "${HOME}/projects/work"
assert_exit 0 "${RUN_RC}" "mint on uncached repo"
assert_file_not_exists "${XDG_RUNTIME_DIR}/devbox-agent-$(id -u)/work@github.com@acme@only-mint" \
  "mint must not write a cache file"

test_start "laptop: status fails on laptop"
run /bin/bash "${CRED_BIN}" status
assert_exit 1 "${RUN_RC}" "status rejected on laptop"

# =============================================================================
# Part B: Devbox broker client path (marker file present, real unix socket)
# =============================================================================
: >"${DEVBOX_MARKER_FILE}"

make_unix_socket() {
  rm -f "${BROKER_SOCK_FILE}"
  perl -MIO::Socket::UNIX -e 'IO::Socket::UNIX->new(Local => shift, Listen => 1) or die $!' "${BROKER_SOCK_FILE}"
}

test_start "devbox: missing broker socket fails closed (get outputs quit=1)"
rm -f "${BROKER_SOCK_FILE}"
run /bin/bash "${CRED_BIN}" forget
run_stdin $'protocol=https\nhost=github.com\npath=acme/widget.git\n\n' \
  /bin/bash -c "cd '${HOME}/projects/work' && /bin/bash '${CRED_BIN}' get"
assert_exit 1 "${RUN_RC}" "missing socket fails closed"
assert_eq "quit=1" "${RUN_OUT}" "missing socket emits quit=1"

make_unix_socket

test_start "devbox: status, explain and token via broker"
printf '%s\n' '{"ok":true,"apps":[{"slug":"work","app_id":"111","api":"https://api.github.com","key":true}]}' >"${SOCAT_REPLY}"
: >"${SOCAT_LOG}"
run /bin/bash "${CRED_BIN}" status
assert_exit 0 "${RUN_RC}" "devbox status"
assert_eq '{"v":1,"op":"status"}' "$(cat "${SOCAT_LOG}")" "status sends exact protocol request"
assert_eq "true" "$(jq -r '.ok' <<<"${RUN_OUT}")" "status relays broker JSON"

printf '%s\n' '{"ok":true,"slug":"work","installation":888}' >"${SOCAT_REPLY}"
run /bin/bash "${CRED_BIN}" explain acme/widget "${HOME}/projects/work"
assert_exit 0 "${RUN_RC}" "devbox explain"
assert_eq "app:work:888" "${RUN_OUT}" "devbox explain formats installation"

printf '%s\n' '{"ok":true,"none":true}' >"${SOCAT_REPLY}"
run /bin/bash "${CRED_BIN}" explain acme/noapp "${HOME}/projects/work"
assert_exit 0 "${RUN_RC}" "devbox explain none"
assert_eq "pat:work" "${RUN_OUT}" "devbox explain none falls back to pat"

printf '%s\n' '{"ok":true,"slug":"work","token":"ghs_broker_tok_1","expires_at":2000000000,"permissions":{"contents":"write"}}' >"${SOCAT_REPLY}"
: >"${SOCAT_LOG}"
run /bin/bash "${CRED_BIN}" token acme/widget "${HOME}/projects/work"
assert_exit 0 "${RUN_RC}" "devbox token"
assert_eq "ghs_broker_tok_1" "${RUN_OUT}" "devbox token output"
assert_eq "1" "$(wc -l <"${SOCAT_LOG}" | tr -d ' ')" "one broker call on cache miss"

# Cached hit does not call broker again
: >"${SOCAT_LOG}"
run /bin/bash "${CRED_BIN}" token acme/widget "${HOME}/projects/work"
assert_exit 0 "${RUN_RC}" "devbox cached token"
assert_eq "ghs_broker_tok_1" "${RUN_OUT}" "cached broker token"
assert_eq "0" "$(wc -l <"${SOCAT_LOG}" | tr -d ' ')" "zero broker calls on cache hit"

test_start "devbox: fail closed on broken broker replies (never falls back to PAT)"
run /bin/bash "${CRED_BIN}" forget
for bad_reply in \
  '' \
  'not-json' \
  $'{"ok":true,"none":true}\n{"ok":true,"none":true}' \
  '{"ok":false,"error":"upstream down"}' \
  '{"ok":true,"slug":"unproposed","token":"ghs_evil_tok"}' \
  '{"ok":true,"slug":"work","token":"ghs_bad token"}'; do
  printf '%s' "${bad_reply}" >"${SOCAT_REPLY}"
  [[ -z ${bad_reply} ]] || printf '\n' >>"${SOCAT_REPLY}"
  run /bin/bash "${CRED_BIN}" token acme/fail "${HOME}/projects/work"
  assert_exit 1 "${RUN_RC}" "token rejects bad broker reply: ${bad_reply}"
  run_stdin $'protocol=https\nhost=github.com\npath=acme/fail.git\n\n' \
    /bin/bash -c "cd '${HOME}/projects/work' && /bin/bash '${CRED_BIN}' get"
  assert_exit 1 "${RUN_RC}" "get rejects bad broker reply: ${bad_reply}"
  assert_eq "quit=1" "${RUN_OUT}" "get outputs quit=1 on bad broker reply"
done

test_start "devbox: broker_token permission narrowing verification"
# Accepts GitHub's unasked metadata:read alongside requested permissions
printf '%s\n' '{"ok":true,"slug":"work","token":"ghs_nar_ok","expires_at":2000000000,"permissions":{"contents":"read","metadata":"read"}}' >"${SOCAT_REPLY}"
run /bin/bash "${CRED_BIN}" mint acme/widget '{"contents":"read"}' "${HOME}/projects/work"
assert_exit 0 "${RUN_RC}" "accepts metadata:read added by GitHub"
assert_eq "work ghs_nar_ok" "${RUN_OUT}" "narrowed mint output"

# Accepts strictly narrower grant (requested write, granted read)
printf '%s\n' '{"ok":true,"slug":"work","token":"ghs_nar_sub","expires_at":2000000000,"permissions":{"contents":"read","metadata":"read"}}' >"${SOCAT_REPLY}"
run /bin/bash "${CRED_BIN}" mint acme/widget '{"contents":"write"}' "${HOME}/projects/work"
assert_exit 0 "${RUN_RC}" "accepts narrower permission than requested"
assert_eq "work ghs_nar_sub" "${RUN_OUT}" "narrower grant accepted"

# Rejects wider grant (requested read, granted write)
printf '%s\n' '{"ok":true,"slug":"work","token":"ghs_too_wide","expires_at":2000000000,"permissions":{"contents":"write","metadata":"read"}}' >"${SOCAT_REPLY}"
run /bin/bash "${CRED_BIN}" mint acme/widget '{"contents":"read"}' "${HOME}/projects/work"
assert_exit 1 "${RUN_RC}" "rejects wider permission than requested"
assert_contains "${RUN_ERR}" "did not confirm the requested permissions" "wider permission error"

# Rejects extra unrequested permission (issues:read not requested)
printf '%s\n' '{"ok":true,"slug":"work","token":"ghs_extra","expires_at":2000000000,"permissions":{"contents":"read","issues":"read","metadata":"read"}}' >"${SOCAT_REPLY}"
run /bin/bash "${CRED_BIN}" mint acme/widget '{"contents":"read"}' "${HOME}/projects/work"
assert_exit 1 "${RUN_RC}" "rejects unrequested extra permission"

# Rejects broker reply missing permissions field (pre-narrowing broker)
printf '%s\n' '{"ok":true,"slug":"work","token":"ghs_no_perms","expires_at":2000000000}' >"${SOCAT_REPLY}"
run /bin/bash "${CRED_BIN}" mint acme/widget '{"contents":"read"}' "${HOME}/projects/work"
assert_exit 1 "${RUN_RC}" "rejects reply without permissions field when narrowing requested"

# Verify devbox mint did not pollute cache
assert_file_not_exists "${XDG_RUNTIME_DIR}/devbox-agent-$(id -u)/work@github.com@acme@widget" \
  "devbox mint must not write to repository cache"

test_start "devbox: end-to-end client <-> real host/devbox-broker wire protocol"
if [[ -n ${DEVBOX_TEST_BASH4:-} && -x ${DEVBOX_TEST_BASH4} ]]; then
  E2E_BROKER="${TEST_TMP}/e2e-broker"
  E2E_CONF="${TEST_TMP}/e2e-apps.conf"
  E2E_CREDS="${TEST_TMP}/e2e-creds"
  mkdir -p "${E2E_CREDS}"
  cp "${HOME}/.config/work/app/app.pem" "${E2E_CREDS}/work.pem"
  printf 'work 111 https://api.github.com\n' >"${E2E_CONF}"
  sed "s|readonly CONF='/etc/devbox-broker/apps.conf'|readonly CONF='${E2E_CONF}'|" \
    "${REPO_ROOT}/host/devbox-broker" >"${E2E_BROKER}"
  chmod +x "${E2E_BROKER}"

  E2E_WRAPPER="${TEST_TMP}/e2e-socat-cmd"
  cat >"${E2E_WRAPPER}" <<EOF
#!/bin/bash
exec env CREDENTIALS_DIRECTORY='${E2E_CREDS}' '${DEVBOX_TEST_BASH4}' '${E2E_BROKER}' e2e
EOF
  chmod +x "${E2E_WRAPPER}"

  plan_curl \
    200 '{"id":555}' \
    201 '{"token":"ghs_e2e_narrow.tok","expires_at":"2030-01-01T00:00:00Z","permissions":{"contents":"read","metadata":"read"}}'
  run env MOCK_SOCAT_CMD="${E2E_WRAPPER}" /bin/bash "${CRED_BIN}" mint acme/e2e '{"contents":"read"}' "${HOME}/projects/work"
  assert_exit 0 "${RUN_RC}" "e2e client + broker mint succeeds"
  assert_eq "work ghs_e2e_narrow.tok" "${RUN_OUT}" "e2e minted token matches"
fi

finish_suite "test_git_credential.sh"
