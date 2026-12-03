# `devbox broker setup` and `devbox broker key`: the host-side GitHub App token
# broker (host/devbox-broker, docs/secrets.md).
#
# The App private keys used to sit in each identity's `app` directory on the
# bind mount, where every agent in the container could read them. The broker
# holds them on the workstation instead: encrypted with systemd-creds under
# /etc/devbox-broker/keys, decrypted by systemd only into one short-lived,
# sandboxed process per request. It narrows nothing an agent may ask for - any
# uid/gid 1001 process can still get a token for any repository an App is
# installed on - but the key itself can no longer be copied out, minting stops
# with `systemctl stop devbox-broker.socket`, and every request is logged in
# the host's journal, which the devbox cannot edit.
#
# Everything the broker reads is root-owned and outside /home/dev. The registry
# (identities.conf, each App's `app-id`) is read only to *propose* apps.conf,
# as dev - never by root following paths the container controls - and a human
# confirms it, because the API URL pinned there is where each App's JWT goes.
#
# Names are BROKER_-prefixed: every cli/lib file shares one namespace, and
# docker_setup.sh already declares SOCKET, UNIT and friends readonly.

readonly BROKER_ETC='/etc/devbox-broker'
readonly BROKER_APPS="${BROKER_ETC}/apps.conf"
readonly BROKER_KEYS="${BROKER_ETC}/keys"
readonly BROKER_LIBEXEC='/usr/local/libexec/devbox-broker'
readonly BROKER_SCRIPT="${BROKER_LIBEXEC}/devbox-broker"
# The checkout's copy; deploy ships host/ (cli/commands/deploy.sh).
readonly BROKER_SOURCE_REL='host/devbox-broker'
# Root-owned and separate from the dev-owned /run/devbox: the socket's own
# root:devbox 0660 decides who connects, and nothing in the container can
# replace it. docker-compose.yml mounts the directory read-only.
readonly BROKER_RUN_DIR='/run/devbox-broker'
readonly BROKER_SOCKET="${BROKER_RUN_DIR}/broker.sock"
readonly BROKER_SOCKET_NAME='devbox-broker.socket'
readonly BROKER_SOCKET_UNIT="/etc/systemd/system/${BROKER_SOCKET_NAME}"
readonly BROKER_SERVICE_UNIT='/etc/systemd/system/devbox-broker@.service'
readonly BROKER_CREDS_SECRET='/var/lib/systemd/credential.secret'
# A connection waits at most this long for the broker; it keeps 40 s for GitHub.
readonly BROKER_RUNTIME_MAX=60
# The `api` the broker accepts and the slug shape devbox-identities checks.
readonly BROKER_SLUG_RE='^[a-z][a-z0-9_]{0,63}$'
readonly BROKER_API_RE='^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~-]+)*$'

# -- Units --------------------------------------------------------------------
# Functions, as netfilter_unit is: `--check` and `doctor host` compare the
# installed files with what this checkout would write.
broker_socket_unit() {
  cat <<UNIT_BODY
# Managed by ./bin/devbox broker setup - do not edit.
# The GitHub App token broker's socket: one ${BROKER_SERVICE_UNIT##*/} instance
# per connection. root:devbox 0660 - the devbox (uid/gid 1001) and root connect.
[Unit]
Description=GitHub App token broker socket for the devbox
Documentation=file://${BROKER_SCRIPT}

[Socket]
ListenStream=${BROKER_SOCKET}
SocketUser=root
SocketGroup=${DEV_GROUP}
SocketMode=0660
DirectoryMode=0755
RemoveOnStop=yes
Accept=yes
MaxConnections=16

[Install]
WantedBy=sockets.target
UNIT_BODY
}

# One LoadCredentialEncrypted= line per key file present, and only those: a
# line naming a missing file fails every instance, which would stop minting
# for every identity because one has no key yet.
broker_service_unit() {
  local slug
  cat <<UNIT_BODY
# Managed by ./bin/devbox broker setup - do not edit; './bin/devbox broker key'
# rewrites the LoadCredentialEncrypted= lines.
# One request: stdin and stdout are the connection, stderr the journal.
[Unit]
Description=GitHub App token broker request (%i)
Documentation=file://${BROKER_SCRIPT}
CollectMode=inactive-or-failed

[Service]
ExecStart=${BROKER_SCRIPT} %i
StandardInput=socket
StandardOutput=socket
StandardError=journal
SyslogIdentifier=devbox-broker
Environment=PATH=/usr/sbin:/usr/bin:/sbin:/bin
RuntimeMaxSec=${BROKER_RUNTIME_MAX}
DynamicUser=yes
UMask=0077
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
PrivateIPC=yes
NoNewPrivileges=yes
CapabilityBoundingSet=
AmbientCapabilities=
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6
RestrictNamespaces=yes
RestrictRealtime=yes
RestrictSUIDSGID=yes
LockPersonality=yes
MemoryDenyWriteExecute=yes
SystemCallArchitectures=native
SystemCallFilter=@system-service
SystemCallErrorNumber=EPERM
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
ProtectProc=invisible
ProcSubset=pid
UNIT_BODY
  for slug in $(broker_key_slugs); do
    printf 'LoadCredentialEncrypted=%s.pem:%s/%s.cred\n' "${slug}" "${BROKER_KEYS}" "${slug}"
  done
}

# The slugs with a key file, sorted. The directory is world-listable (the
# files are 0600 and encrypted), so doctor renders the same unit unprivileged.
broker_key_slugs() {
  local file slug
  for file in "${BROKER_KEYS}"/*.cred; do
    [[ -f "${file}" ]] || continue
    slug="${file##*/}"
    slug="${slug%.cred}"
    [[ "${slug}" =~ ${BROKER_SLUG_RE} ]] && printf '%s\n' "${slug}"
  done | LC_ALL=C sort
}

# -- apps.conf from the registry ----------------------------------------------
# Fills BROKER_REG_LINES with `<slug> <app-id> <api>` per identity naming an
# `app`, and BROKER_REG_PROBLEMS with what kept one out. Read as dev, through
# the checkout's own devbox-identities, never by root through the bind mount:
# identities.conf and every app-id are agent-writable, and a symlink there
# would otherwise point root at any file on the host. Returns 1 when the
# registry cannot be read at all.
declare -a BROKER_REG_LINES=() BROKER_REG_PROBLEMS=()
broker_registry_read() {
  local registry tmp slug app api id
  BROKER_REG_LINES=()
  BROKER_REG_PROBLEMS=()
  registry="$(as_dev cat -- "${DEV_HOME}/.config/devbox/identities.conf" 2>/dev/null)" || return 1
  tmp="$(mktemp)"
  printf '%s\n' "${registry}" >"${tmp}"
  # Split on the ASCII unit separator: an identity without `app` leaves an
  # empty field, which a whitespace IFS would collapse into the next one.
  while IFS=$'\x1f' read -r slug app api; do
    if ! [[ "${slug}" =~ ${BROKER_SLUG_RE} ]]; then
      BROKER_REG_PROBLEMS+=("[${slug}] is not a slug the broker accepts")
      continue
    fi
    [[ -n "${app}" ]] || continue
    if ! [[ "${api}" =~ ${BROKER_API_RE} ]]; then
      BROKER_REG_PROBLEMS+=("[${slug}] has an API URL the broker will not use: ${api}")
      continue
    fi
    id="$(as_dev cat -- "${app}/app-id" 2>/dev/null | tr -d '[:space:]' || true)"
    if ! [[ "${id}" =~ ^[0-9]{1,12}$ ]]; then
      BROKER_REG_PROBLEMS+=("[${slug}] has no numeric App id in ${app}/app-id - in the devbox: printf '%s' '<app-id>' > ${app}/app-id")
      continue
    fi
    BROKER_REG_LINES+=("${slug} ${id} ${api}")
  done < <(
    # A subshell: the library sets its own options and readonly names.
    HOME="${DEV_HOME}" DEVBOX_IDENTITIES_FILE="${tmp}" bash -c '
      . "$1"
      for slug in $(di_slugs); do
        printf "%s\037%s\037%s\n" "${slug}" "$(di_get "${slug}" app)" "$(di_get "${slug}" api)"
      done
    ' broker-registry "${TEMPLATE_DIR}/.local/libexec/devbox-identities" 2>/dev/null
  )
  rm -f "${tmp}"
}

broker_apps_render() {
  local line
  cat <<HEAD
# Managed by ./bin/devbox broker setup from the devbox's identity registry, and
# confirmed by hand when it changes - re-run setup after a registry change.
# <slug> <app-id> <api-url>: the only identities the token broker mints for, and
# the only API each App's JWT is ever sent to. Pinned here, root-owned, because
# identities.conf is writable from inside the devbox.
HEAD
  for line in ${BROKER_REG_LINES[@]+"${BROKER_REG_LINES[@]}"}; do
    printf '%s\n' "${line}"
  done
}

# -- Steps --------------------------------------------------------------------
# libtss2-rc: systemd-creds seals to the TPM2 through it (dlopen), and without it
# a TPM is only `partial`. socat: the smoke test's client - the host has none.
broker_step_packages() {
  local missing=() pkg
  for pkg in libtss2-rc0t64 socat jq openssl curl; do
    grep -q 'ok installed' < <(dpkg-query -W -f='${Status}' "${pkg}" 2>/dev/null) || missing+=("${pkg}")
  done
  if ((${#missing[@]} == 0)); then
    log_success 'packages present: libtss2-rc0t64 socat jq openssl curl'
    return 0
  fi
  if [[ "${CHECK_ONLY}" == 'true' ]]; then
    fail "packages missing: ${missing[*]}"
    return 0
  fi
  log_info "Installing ${missing[*]}..."
  apt-get update -qq
  apt-get install -y --no-install-recommends "${missing[@]}"
}

# The host key systemd-creds encrypts with (alone, or with the TPM2). Created
# once; a re-run never replaces it, since that would orphan every key file.
broker_step_creds() {
  local tpm
  tpm="$(systemd-creds has-tpm2 2>/dev/null | head -1 || true)"
  log_info "TPM2 support: ${tpm:-unknown} ('yes' seals the keys to this machine's TPM as well as the host key)"
  if [[ -s "${BROKER_CREDS_SECRET}" ]]; then
    log_success "${BROKER_CREDS_SECRET} present"
  elif [[ "${CHECK_ONLY}" == 'true' ]]; then
    fail "${BROKER_CREDS_SECRET} missing - systemd-creds has no host key yet"
  else
    log_info 'Creating the systemd-creds host key...'
    systemd-creds setup
  fi
}

# Root-owned, world-readable directories: nothing secret is in plain text.
# keys/ is listable so doctor can render the unit; each .cred is 0600.
broker_step_dirs() {
  local dir state
  for dir in "${BROKER_ETC}" "${BROKER_KEYS}" "${BROKER_LIBEXEC}"; do
    state="$(stat -c '%U:%G %a' "${dir}" 2>/dev/null || true)"
    if [[ "${state}" == 'root:root 755' && ! -L "${dir}" ]]; then
      log_success "${dir} root:root 755"
    elif [[ "${CHECK_ONLY}" == 'true' ]]; then
      fail "${dir} is ${state:-missing}, expected root:root 755"
    else
      install -d -o root -g root -m 755 "${dir}"
      log_success "${dir} root:root 755"
    fi
  done
}

broker_step_apps() {
  local want current reply line
  # A first install has no registry yet: the broker still goes in, with no
  # Apps, and a re-run once the registry is filled adds them.
  if ! broker_registry_read; then
    if [[ -f "${BROKER_APPS}" ]]; then
      log_warn "cannot read ${DEV_HOME}/.config/devbox/identities.conf as ${DEV_USER} - ${BROKER_APPS} left as it is"
      return 0
    fi
    log_warn "cannot read ${DEV_HOME}/.config/devbox/identities.conf as ${DEV_USER} - ${BROKER_APPS} starts with no Apps; re-run this once the registry and each app-id are in place (docs/git.md)"
  fi
  for line in ${BROKER_REG_PROBLEMS[@]+"${BROKER_REG_PROBLEMS[@]}"}; do
    log_warn "registry: ${line} - left out of ${BROKER_APPS}"
  done
  ((${#BROKER_REG_LINES[@]} > 0)) ||
    log_warn "no identity in the registry names an App with an app-id - the broker will answer 'none' for everything"
  want="$(broker_apps_render)"
  current="$(cat "${BROKER_APPS}" 2>/dev/null || true)"
  if [[ -f "${BROKER_APPS}" && "${current}" == "${want}" ]]; then
    log_success "${BROKER_APPS} matches the registry ($(printf '%s\n' ${BROKER_REG_LINES[@]+"${BROKER_REG_LINES[@]}"} | awk 'NF { printf "%s%s", sep, $1; sep = " " }'))"
    return 0
  fi
  if [[ "${CHECK_ONLY}" == 'true' ]]; then
    fail "${BROKER_APPS} is missing or differs from the registry:"
    diff -u --label "${BROKER_APPS}" --label 'from the registry' <(printf '%s\n' "${current}") <(printf '%s\n' "${want}") >&2 || true
    return 0
  fi
  # Confirmed by a human whenever the old or the new file names an App: only
  # going from no App to no App pins nothing. Emptying a file that names Apps
  # asks too, since anything in the devbox can drop an `app` line or app-id.
  local current_apps
  current_apps="$(printf '%s\n' "${current}" | grep -cvE '^[[:space:]]*(#|$)' || true)"
  if ((${#BROKER_REG_LINES[@]} > 0 || current_apps > 0)); then
    echo
    if [[ -f "${BROKER_APPS}" ]]; then
      log_info "${BROKER_APPS} would change:"
      diff -u --label "${BROKER_APPS}" --label 'from the registry' <(printf '%s\n' "${current}") <(printf '%s\n' "${want}") || true
    else
      log_info "${BROKER_APPS} would be:"
      printf '%s\n' "${want}"
    fi
    echo
    log_info 'Check every App id and API URL: the URL is where that App'"'"'s signed JWT goes, and it came from identities.conf, which anything in the devbox can edit.'
    [[ -t 0 ]] || log_error "${BROKER_APPS} needs confirming in a terminal - re-run: sudo ./bin/devbox broker setup"
    read -rp "Write ${BROKER_APPS}? [y/N] " reply
    if ! [[ "${reply}" =~ ^[Yy]$ ]]; then
      fail "${BROKER_APPS} left unchanged"
      return 0
    fi
  fi
  local tmp
  tmp="$(mktemp "${BROKER_ETC}/.apps.conf.XXXXXX")"
  printf '%s\n' "${want}" >"${tmp}"
  chown root:root "${tmp}"
  chmod 644 "${tmp}"
  mv -f "${tmp}" "${BROKER_APPS}"
  log_success "Wrote ${BROKER_APPS}"
}

broker_step_script() {
  local source="${REPO_ROOT}/${BROKER_SOURCE_REL}"
  [[ -f "${source}" ]] || log_error "${source} is missing - deploy the checkout first"
  if cmp -s "${source}" "${BROKER_SCRIPT}" && [[ "$(stat -c '%U:%G %a' "${BROKER_SCRIPT}")" == 'root:root 755' ]]; then
    log_success "${BROKER_SCRIPT} current"
  elif [[ "${CHECK_ONLY}" == 'true' ]]; then
    fail "${BROKER_SCRIPT} missing or not the checkout's ${BROKER_SOURCE_REL}"
  else
    install -o root -g root -m 755 "${source}" "${BROKER_SCRIPT}"
    log_success "Installed ${BROKER_SCRIPT}"
  fi
}

# Writes the service unit when it differs; returns 0 when it changed. Shared
# with `broker key`, which adds a LoadCredentialEncrypted= line.
broker_write_service_unit() {
  local want
  want="$(broker_service_unit)"
  [[ "$(cat "${BROKER_SERVICE_UNIT}" 2>/dev/null)" != "${want}" ]] || return 1
  printf '%s\n' "${want}" >"${BROKER_SERVICE_UNIT}"
  chmod 644 "${BROKER_SERVICE_UNIT}"
  return 0
}

broker_step_units() {
  local socket_changed='false' service_changed='false'
  if [[ "$(cat "${BROKER_SOCKET_UNIT}" 2>/dev/null)" == "$(broker_socket_unit)" ]]; then
    log_success "${BROKER_SOCKET_UNIT} current"
  elif [[ "${CHECK_ONLY}" == 'true' ]]; then
    fail "${BROKER_SOCKET_UNIT} missing or stale"
  else
    broker_socket_unit >"${BROKER_SOCKET_UNIT}"
    chmod 644 "${BROKER_SOCKET_UNIT}"
    socket_changed='true'
    log_success "Wrote ${BROKER_SOCKET_UNIT}"
  fi
  if [[ "$(cat "${BROKER_SERVICE_UNIT}" 2>/dev/null)" == "$(broker_service_unit)" ]]; then
    log_success "${BROKER_SERVICE_UNIT} current (keys: $(broker_key_slugs | tr '\n' ' ' | sed 's/ $//'))"
  elif [[ "${CHECK_ONLY}" == 'true' ]]; then
    fail "${BROKER_SERVICE_UNIT} missing or stale"
  else
    broker_write_service_unit || true
    service_changed='true'
    log_success "Wrote ${BROKER_SERVICE_UNIT}"
  fi
  if [[ "${socket_changed}" == 'true' || "${service_changed}" == 'true' ]]; then
    systemctl daemon-reload
  fi

  if [[ "${CHECK_ONLY}" == 'true' ]]; then
    if systemctl is-active --quiet "${BROKER_SOCKET_NAME}" && systemctl is-enabled --quiet "${BROKER_SOCKET_NAME}"; then
      log_success "${BROKER_SOCKET_NAME} enabled and listening"
    else
      fail "${BROKER_SOCKET_NAME} is not enabled and listening"
    fi
    return 0
  fi
  systemctl is-enabled --quiet "${BROKER_SOCKET_NAME}" || systemctl enable --quiet "${BROKER_SOCKET_NAME}"
  # Restarting the socket re-creates broker.sock in the same directory, which
  # is what the container mounts, so a running devbox keeps reaching it. A
  # request already accepted runs on in its own instance.
  if [[ "${socket_changed}" == 'true' ]] || ! systemctl is-active --quiet "${BROKER_SOCKET_NAME}"; then
    systemctl restart "${BROKER_SOCKET_NAME}"
  fi
  systemctl is-active --quiet "${BROKER_SOCKET_NAME}" ||
    log_error "${BROKER_SOCKET_NAME} did not start - systemctl status ${BROKER_SOCKET_NAME}"
  log_success "${BROKER_SOCKET_NAME} listening on ${BROKER_SOCKET}"
}

# A `status` round trip as dev, so the socket's group permission is part of
# what is proven. Prints the reply; non-zero when there is no `ok` one.
broker_status_as_dev() {
  local reply
  reply="$(printf '%s\n' '{"v":1,"op":"status"}' |
    as_dev timeout 30 socat -t 30 -T 30 - "UNIX-CONNECT:${BROKER_SOCKET}" 2>&1)" || {
      printf '%s\n' "${reply}"
      return 1
    }
  jq -e '.ok == true and (.apps | type) == "array"' <<<"${reply}" >/dev/null 2>&1 || {
    printf '%s\n' "${reply}"
    return 1
  }
  printf '%s\n' "${reply}"
}

broker_step_smoke() {
  local reply slug key
  if ! reply="$(broker_status_as_dev)"; then
    fail "no status answer from ${BROKER_SOCKET} as ${DEV_USER}: ${reply:-nothing} - journalctl -u 'devbox-broker@*'"
    return 0
  fi
  log_success "broker answers ${DEV_USER} on ${BROKER_SOCKET}"
  while read -r slug key; do
    if [[ "${key}" == true ]]; then
      log_success "  [${slug}] key loaded"
    else
      log_warn "  [${slug}] has no key yet - import one: sudo ./bin/devbox broker key ${slug} (docs/secrets.md, key rotation)"
    fi
  done < <(jq -r '.apps[] | "\(.slug) \(.key)"' <<<"${reply}")
}

# -- broker key ---------------------------------------------------------------
# The PEM from stdin: piped (`... < key.pem`, where sudo needs no password), or
# pasted on a terminal with echo off, ending at the -----END line. Pasting is the
# route over `ssh -t`: there sudo needs the terminal for its password, so the
# key cannot also arrive on stdin. Never a file argument, never /home/dev.
broker_read_pem() {
  local pem='' line count=0
  if [[ -t 0 ]]; then
    log_info 'Paste the private key (PEM). Input is hidden; it ends at the -----END ... PRIVATE KEY----- line.' >&2
    # Runs in $(...), so this trap restores the terminal on Ctrl-C too and
    # leaves the caller's traps alone.
    trap 'stty echo 2>/dev/null' EXIT
    stty -echo
    while IFS= read -r -t 300 line; do
      line="${line%$'\r'}"
      pem+="${line}"$'\n'
      count=$((count + 1))
      [[ "${line}" =~ ^-----END\ .*PRIVATE\ KEY-----$ ]] && break
      ((count < 200)) || break
    done
    stty echo
    echo >&2
  else
    pem="$(head -c 65537)"
  fi
  printf '%s' "${pem}"
}
