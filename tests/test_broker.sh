#!/usr/bin/env bash
# test-shell: bash4
# Regression tests for host/devbox-broker (bash >= 4.2, host-only).
set -euo pipefail

# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

setup_test_tmp

# Copy host/devbox-broker with only CONF redirected to a throwaway path so the
# production script keeps its hardcoded root-owned /etc/devbox-broker/apps.conf.
BROKER_BIN="${TEST_TMP}/devbox-broker"
APPS_CONF="${TEST_TMP}/apps.conf"
CREDS_DIR="${TEST_TMP}/creds"
MOCK_BIN="${TEST_TMP}/bin"
CURL_LOG="${TEST_TMP}/curl.log"
CURL_PLAN="${TEST_TMP}/curl.plan"
mkdir -p "${CREDS_DIR}" "${MOCK_BIN}"

grep -qxF "readonly CONF='/etc/devbox-broker/apps.conf'" "${REPO_ROOT}/host/devbox-broker" || {
  printf 'test_broker.sh: expected CONF line in host/devbox-broker changed\n' >&2
  exit 1
}
sed "s|readonly CONF='/etc/devbox-broker/apps.conf'|readonly CONF='${APPS_CONF}'|" \
  "${REPO_ROOT}/host/devbox-broker" >"${BROKER_BIN}"
chmod +x "${BROKER_BIN}"

# Generate real ephemeral RSA keys for RS256 JWT signing.
openssl genrsa 2048 >"${CREDS_DIR}/work.pem" 2>/dev/null
openssl genrsa 2048 >"${CREDS_DIR}/alt.pem" 2>/dev/null

# Mock curl: parses -X, -o, -d, URL and stdin Authorization header; serves
# pre-configured responses line-by-line from CURL_PLAN (`<status>\t<body>`).
cat >"${MOCK_BIN}/curl" <<'MOCK'
#!/usr/bin/env bash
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
  printf 'mock curl: no planned response left for %s %s\n' "${method}" "${url}" >&2
  exit 7
fi
IFS=$'\t' read -r code resp_body <"${MOCK_CURL_PLAN}"
tail -n +2 "${MOCK_CURL_PLAN}" >"${MOCK_CURL_PLAN}.next"
mv "${MOCK_CURL_PLAN}.next" "${MOCK_CURL_PLAN}"
printf '%s' "${resp_body}" >"${out_file}"
printf '%s' "${code}"
MOCK
chmod +x "${MOCK_BIN}/curl"

export PATH="${MOCK_BIN}:${PATH}"
export CREDENTIALS_DIRECTORY="${CREDS_DIR}"
export MOCK_CURL_LOG="${CURL_LOG}"
export MOCK_CURL_PLAN="${CURL_PLAN}"

plan_curl() {
  : >"${CURL_LOG}"
  : >"${CURL_PLAN}"
  while (($# >= 2)); do
    printf '%s\t%s\n' "$1" "$2" >>"${CURL_PLAN}"
    shift 2
  done
}

call_broker() {
  local req="$1"
  run_stdin "${req}" "${BASH}" "${BROKER_BIN}" "test-conn"
  assert_exit 0 "${RUN_RC}" "broker always exits 0 with a JSON reply"
}

cat >"${APPS_CONF}" <<'EOF'
# Configured Apps
work 111 https://api.github.com
alt 222 https://api.github.com
personal 333 https://github.corp.example/api/v3
EOF

# -- 1. status op -------------------------------------------------------------
test_start "status op reports configured slugs and key presence"
plan_curl
call_broker $'{"v":1,"op":"status"}\n'
assert_eq "true" "$(jq -r '.ok' <<<"${RUN_OUT}")" "status ok"
assert_eq "3" "$(jq -r '.apps | length' <<<"${RUN_OUT}")" "three configured apps"
assert_eq "work:111:https://api.github.com:true" \
  "$(jq -r '.apps[0] | "\(.slug):\(.app_id):\(.api):\(.key)"' <<<"${RUN_OUT}")" "work has key"
assert_eq "alt:222:https://api.github.com:true" \
  "$(jq -r '.apps[1] | "\(.slug):\(.app_id):\(.api):\(.key)"' <<<"${RUN_OUT}")" "alt has key"
assert_eq "personal:333:https://github.corp.example/api/v3:false" \
  "$(jq -r '.apps[2] | "\(.slug):\(.app_id):\(.api):\(.key)"' <<<"${RUN_OUT}")" "personal missing key"

# -- 2. Input validation & rejections -----------------------------------------
test_start "rejects malformed JSON, wrong version, unknown op"
for bad_req in \
  '' \
  'not-json' \
  '[]' \
  '{"v":2,"op":"status"}' \
  '{"v":"1","op":"status"}' \
  '{"v":1,"op":"delete"}' \
  '{"v":1,"op":"explain","candidates":["work"],"owner":"o","repo":"r","permissions":{"contents":"read"}}' \
  '{"v":1,"op":"status","permissions":{"contents":"read"}}' \
  '{"v":1,"op":"token","candidates":["work"],"owner":"o","repo":"r","permissions":{}}' \
  '{"v":1,"op":"token","candidates":["work"],"owner":"o","repo":"r","permissions":{"contents":"foo"}}' \
  '{"v":1,"op":"token","candidates":["work"],"owner":"o","repo":"r","permissions":{"Bad-Name":"read"}}'; do
  call_broker "${bad_req}"$'\n'
  assert_eq "false" "$(jq -r '.ok' <<<"${RUN_OUT}")" "must reject: ${bad_req}"
done

test_start "rejects invalid owner and repo names"
check_bad_owner_repo() {
  local bad_owner="$1" bad_repo="$2" payload
  payload="$(jq -cn --arg owner "${bad_owner}" --arg repo "${bad_repo}" \
    '{v: 1, op: "explain", candidates: ["work"], owner: $owner, repo: $repo}')"
  call_broker "${payload}"$'\n'
  assert_eq "false" "$(jq -r '.ok' <<<"${RUN_OUT}")" "must reject owner=${bad_owner} repo=${bad_repo}"
}
check_bad_owner_repo '' 'repo'
check_bad_owner_repo '-leading' 'repo'
check_bad_owner_repo '../evil' 'repo'
check_bad_owner_repo 'has space' 'repo'
check_bad_owner_repo 'owner' ''
check_bad_owner_repo 'owner' '.'
check_bad_owner_repo 'owner' '..'
check_bad_owner_repo 'owner' 'a/b'
check_bad_owner_repo 'owner' 'has space'

test_start "rejects control characters in owner/repo"
call_broker $'{"v":1,"op":"explain","candidates":["work"],"owner":"o\\u0007x","repo":"r"}\n'
assert_eq "false" "$(jq -r '.ok' <<<"${RUN_OUT}")" "must reject control char in owner"

test_start "ignores unknown slugs and never trusts request api url"
plan_curl
call_broker $'{"v":1,"op":"explain","candidates":["evil","unknown"],"owner":"acme","repo":"app","api":"https://evil.example"}\n'
assert_eq "true" "$(jq -r '.ok' <<<"${RUN_OUT}")" "unknown slugs ok"
assert_eq "true" "$(jq -r '.none' <<<"${RUN_OUT}")" "unknown slugs yields none"
assert_eq "0" "$(wc -l <"${CURL_LOG}" | tr -d ' ')" "no curl call made for unknown slugs"

# -- 3. explain op ------------------------------------------------------------
test_start "explain op returns installation id and signs RS256 JWT"
plan_curl 200 '{"id":4242}'
call_broker $'{"v":1,"op":"explain","candidates":["work"],"owner":"acme","repo":"widget","api":"https://evil.example"}\n'
assert_eq "true" "$(jq -r '.ok' <<<"${RUN_OUT}")" "explain ok"
assert_eq "work" "$(jq -r '.slug' <<<"${RUN_OUT}")" "explain slug"
assert_eq "4242" "$(jq -r '.installation' <<<"${RUN_OUT}")" "explain installation id"

# Verify URL came from apps.conf (not evil.example) and JWT header/payload decode cleanly.
IFS=$'\t' read -r logged_method logged_url logged_auth _ <"${CURL_LOG}"
assert_eq "GET" "${logged_method}" "explain uses GET"
assert_eq "https://api.github.com/repos/acme/widget/installation" "${logged_url}" "URL comes from apps.conf"
jwt="${logged_auth#Authorization: Bearer }"
assert_match "${jwt}" '^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$' "RS256 JWT structure"
jwt_payload_b64="$(printf '%s' "${jwt}" | cut -d. -f2 | tr -- '-_' '+/')"
while ((${#jwt_payload_b64} % 4 != 0)); do jwt_payload_b64="${jwt_payload_b64}="; done
jwt_iss="$(printf '%s' "${jwt_payload_b64}" | openssl base64 -d -A | jq -r '.iss')"
assert_eq "111" "${jwt_iss}" "JWT iss matches app_id in apps.conf"

test_start "explain op falls through 404 to second candidate, or returns none"
plan_curl 404 '{"message":"Not Found"}' 200 '{"id":9001}'
call_broker $'{"v":1,"op":"explain","candidates":["work","alt"],"owner":"acme","repo":"widget"}\n'
assert_eq "true" "$(jq -r '.ok' <<<"${RUN_OUT}")" "fallback ok"
assert_eq "alt" "$(jq -r '.slug' <<<"${RUN_OUT}")" "second candidate matched"
assert_eq "9001" "$(jq -r '.installation' <<<"${RUN_OUT}")" "second candidate installation"

plan_curl 404 '{"message":"Not Found"}' 404 '{"message":"Not Found"}'
call_broker $'{"v":1,"op":"explain","candidates":["work","alt"],"owner":"acme","repo":"widget"}\n'
assert_eq "true" "$(jq -r '.ok' <<<"${RUN_OUT}")" "all 404 ok"
assert_eq "true" "$(jq -r '.none' <<<"${RUN_OUT}")" "all 404 returns none:true"

test_start "explain op fails closed on HTTP 500"
plan_curl 500 '{"message":"Internal Server Error"}'
call_broker $'{"v":1,"op":"explain","candidates":["work","alt"],"owner":"acme","repo":"widget"}\n'
assert_eq "false" "$(jq -r '.ok' <<<"${RUN_OUT}")" "500 fails closed"
assert_contains "$(jq -r '.error' <<<"${RUN_OUT}")" "HTTP 500" "error reports HTTP 500"
assert_eq "1" "$(wc -l <"${CURL_LOG}" | tr -d ' ')" "stops immediately on 500 without trying next candidate"

# -- 4. token op --------------------------------------------------------------
test_start "token op mints repo-scoped token without permissions narrowing"
plan_curl \
  200 '{"id":4242}' \
  201 '{"token":"ghs_test.token-123","expires_at":"2030-01-01T00:00:00Z","permissions":{"contents":"write","metadata":"read"}}'
call_broker $'{"v":1,"op":"token","candidates":["work"],"owner":"acme","repo":"widget"}\n'
assert_eq "true" "$(jq -r '.ok' <<<"${RUN_OUT}")" "token ok"
assert_eq "work" "$(jq -r '.slug' <<<"${RUN_OUT}")" "token slug"
assert_eq "ghs_test.token-123" "$(jq -r '.token' <<<"${RUN_OUT}")" "token value"
assert_eq "write" "$(jq -r '.permissions.contents' <<<"${RUN_OUT}")" "relayed granted permissions"
assert_not_contains "${RUN_ERR}" "ghs_test.token-123" "stderr log must never leak minted token"

post_data="$(sed -n '2p' "${CURL_LOG}" | cut -f4)"
assert_eq '["widget"]' "$(jq -c '.repositories' <<<"${post_data}")" "token restricted to single repo"
assert_eq "false" "$(jq -r 'has("permissions")' <<<"${post_data}")" "no permissions field when unrequested"

test_start "token op passes permissions narrowing and relays granted permissions"
plan_curl \
  200 '{"id":4242}' \
  201 '{"token":"ghs_narrowed.tok","expires_at":"2030-01-01T00:00:00Z","permissions":{"contents":"read","issues":"write","metadata":"read"}}'
call_broker $'{"v":1,"op":"token","candidates":["work"],"owner":"acme","repo":"widget","permissions":{"contents":"read","issues":"write"}}\n'
assert_eq "true" "$(jq -r '.ok' <<<"${RUN_OUT}")" "narrowed token ok"
assert_eq "ghs_narrowed.tok" "$(jq -r '.token' <<<"${RUN_OUT}")" "narrowed token value"
assert_eq '{"contents":"read","issues":"write","metadata":"read"}' "$(jq -c '.permissions' <<<"${RUN_OUT}")" \
  "relayed granted permissions"

post_data="$(sed -n '2p' "${CURL_LOG}" | cut -f4)"
assert_eq '{"contents":"read","issues":"write"}' "$(jq -c '.permissions' <<<"${post_data}")" \
  "POST body includes requested permissions"

test_start "token op rejects tokens with unexpected characters"
plan_curl \
  200 '{"id":4242}' \
  201 '{"token":"ghs_bad token;evil","expires_at":"2030-01-01T00:00:00Z"}'
call_broker $'{"v":1,"op":"token","candidates":["work"],"owner":"acme","repo":"widget"}\n'
assert_eq "false" "$(jq -r '.ok' <<<"${RUN_OUT}")" "bad token chars rejected"
assert_contains "$(jq -r '.error' <<<"${RUN_OUT}")" "unexpected characters" "error mentions unexpected characters"

test_start "token op fails closed on HTTP error during mint"
plan_curl \
  200 '{"id":4242}' \
  422 '{"message":"The permissions requested are not granted to this installation."}'
call_broker $'{"v":1,"op":"token","candidates":["work"],"owner":"acme","repo":"widget","permissions":{"contents":"admin"}}\n'
assert_eq "false" "$(jq -r '.ok' <<<"${RUN_OUT}")" "422 fails closed"
assert_contains "$(jq -r '.error' <<<"${RUN_OUT}")" "HTTP 422" "error reports HTTP 422"

# -- 5. apps.conf strict parsing ----------------------------------------------
test_start "rejects malformed apps.conf (non-https URL)"
printf 'work 111 http://api.github.com\n' >"${APPS_CONF}"
call_broker $'{"v":1,"op":"status"}\n'
assert_eq "false" "$(jq -r '.ok' <<<"${RUN_OUT}")" "http:// in apps.conf must fail"

finish_suite "test_broker.sh"
