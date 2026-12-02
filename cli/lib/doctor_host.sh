# The workstation half of `devbox doctor`.
doctor_host() {
  require_env_file

  if command -v docker >/dev/null 2>&1; then
    log_success 'docker present'
  else
    fail 'docker missing'
  fi

  if docker compose version >/dev/null 2>&1; then
    log_success "compose present: $(docker compose version --short)"
  else
    fail 'docker compose v2 missing'
  fi

  local bind_addr ssh_port addr
  bind_addr="$(env_get BIND_ADDR)"
  ssh_port="$(env_get DEVBOX_SSH_PORT)"
  addr="$(tailscale_addr)"

  # BIND_ADDR is what keeps sshd off the public internet; without a Tailscale
  # address there is nothing to compare it with, so that is a failure too.
  if [[ -z "${bind_addr}" ]]; then
    fail 'BIND_ADDR is empty'
  elif [[ -z "${addr}" ]]; then
    fail "Tailscale reports no IPv4 address - cannot verify BIND_ADDR ${bind_addr} (is tailscale installed and up?)"
  elif [[ "${bind_addr}" != "${addr}" ]]; then
    fail "BIND_ADDR is ${bind_addr} but Tailscale reports ${addr} - run './bin/devbox env'"
  else
    log_success "BIND_ADDR matches the Tailscale address (${bind_addr})"
  fi

  # tailscaled before 1.98 relays a LocalAPI dial to any address as root, so
  # anything that reaches /run/tailscale/tailscaled.sock - a project container
  # through a bind mount - gets past the firewall's uid rules to the host's
  # sshd and loopback services; 1.98 and later relay only Tailnet routes.
  # The relay lives in the running tailscaled, which can lag a CLI upgrade, so
  # read its version from the Daemon line of 'tailscale version --daemon'; with
  # no such line (daemon unreachable, or a CLI without --daemon) fall back to
  # the first line of plain 'tailscale version', the CLI's own version.
  # Without tailscale the BIND_ADDR check above already fails.
  local ts_version='' ts_source='running tailscaled' ts_output ts_line
  if command -v tailscale >/dev/null 2>&1; then
    ts_output="$(tailscale version --daemon 2>/dev/null || true)"
    while IFS= read -r ts_line; do
      if [[ "${ts_line}" == 'Daemon: '* ]]; then
        ts_version="${ts_line#Daemon: }"
        break
      fi
    done <<<"${ts_output}"
    if [[ -z "${ts_version}" ]]; then
      ts_source='tailscale CLI - tailscaled did not report its version'
      ts_version="$(tailscale version 2>/dev/null || true)"
      ts_version="${ts_version%%$'\n'*}"
    fi
    if [[ ! "${ts_version}" =~ ^([0-9]+)\.([0-9]+) ]]; then
      fail "could not read the Tailscale version from the ${ts_source} ('${ts_version}') - 1.98 or later is required"
    elif ((10#${BASH_REMATCH[1]} < 1 || (10#${BASH_REMATCH[1]} == 1 && 10#${BASH_REMATCH[2]} < 98))); then
      fail "Tailscale ${ts_version} (${ts_source}) is older than 1.98 - its tailscaled relays LocalAPI dials to any address as root, the host's sshd and loopback services included: upgrade Tailscale"
    else
      log_success "Tailscale ${ts_version} (${ts_source}) relays LocalAPI dials only to the Tailnet"
    fi
  fi

  if grep -qE "${bind_addr}:${ssh_port}\b" <<<"$(ss -ltn 2>/dev/null)"; then
    log_success "sshd published on ${bind_addr}:${ssh_port}"
  else
    fail "nothing listening on ${bind_addr}:${ssh_port}"
  fi

  if grep -qE "0\.0\.0\.0:${ssh_port}\b" <<<"$(ss -ltn 2>/dev/null)"; then
    fail "port ${ssh_port} is published on 0.0.0.0 - the devbox is internet-exposed"
  else
    log_success "port ${ssh_port} is not published on 0.0.0.0"
  fi

  local health
  health="$(docker inspect -f '{{ .State.Health.Status }}' "${SERVICE}" 2>/dev/null || echo 'missing')"
  if [[ "${health}" == 'healthy' ]]; then
    log_success 'container healthy'
  else
    fail "container health: ${health}"
  fi

  local pid1_user
  pid1_user="$(compose exec -T "${SERVICE}" ps -o user= -p 1 2>/dev/null | tr -d ' ' || true)"
  if [[ "${pid1_user}" == 'dev' ]]; then
    log_success 'PID 1 runs as dev (no root process)'
  else
    fail "PID 1 user: ${pid1_user:-unknown}"
  fi

  log_info 'Toolchain versions:'
  # Each probe's exit status matters: a tool missing from the PATH of a login
  # shell is a broken devbox even though the loop itself would succeed.
  # shellcheck disable=SC2016 # the probe list must expand inside the container
  if ! compose exec -T "${SERVICE}" bash -lc '
    status=0
    for probe in "herdr --version" "omp --version" "claude --version" "codex --version" "node -v" "pnpm -v" "corepack --version" "rustc --version" \
      "cargo --version" "ruby --version" "gh --version" "lazygit --version" "wt --version" "terraform version" \
      "shellcheck --version" "git --version" "docker --version" "docker compose version"; do
      # No pipe into head: a multi-line tool would take SIGPIPE (141) once head
      # exits, and the real exit code is the whole point of this loop.
      label="${probe%% *}"
      [[ "${probe}" == "docker compose"* ]] && label=compose
      if output="$($probe 2>&1)"; then
        IFS= read -r first <<< "$output"
        printf "  %-12s %s\n" "$label" "$first"
      else
        IFS= read -r first <<< "$output"
        printf "  %-12s FAILED: %s\n" "$label" "$first"
        status=1
      fi
    done
    exit "$status"
  '; then
    fail 'one or more toolchain probes failed'
  fi

  # The agent git override: `omp`, `claude` and `codex` on the PATH must be the
  # launchers, reached through symlinks. A plain file there is what `omp
  # update` takes over in place - agent sessions then read ~/.gitconfig and
  # reach for SSH keys.
  local agent launcher_state
  for agent in omp claude codex; do
    # shellcheck disable=SC2016,SC2018 # the body expands in the container; tr keeps the ASCII state word
    launcher_state="$(compose exec -T -e AGENT="${agent}" "${SERVICE}" bash -lc '
      agent_dir="$HOME/.local/libexec/devbox-agent"
      [[ -L "${agent_dir}/${AGENT}" ]] || { echo notalink; exit 0; }
      resolved="$(command -v "${AGENT}" 2>/dev/null || true)"
      [[ "$(readlink -f "${resolved}")" == "${agent_dir}/${AGENT}-launcher" ]] || { echo bypassed; exit 0; }
      echo ok
    ' 2>/dev/null | tr -cd 'a-z')"
    case "${launcher_state}" in
    ok) log_success "agent git override: ${agent} resolves to the launcher" ;;
    notalink)
      # shellcheck disable=SC2088 # literal ~ in a message
      fail "~/.local/libexec/devbox-agent/${agent} is not a symlink to ${agent}-launcher - an ${agent} release binary may have replaced it; run ./bin/devbox bootstrap"
      ;;
    *) fail "agent git override: ${agent} does not resolve to the launcher - run './bin/devbox bootstrap'" ;;
    esac
  done

  # Codex's guardrail is a file bootstrap rewrites on every run, so a stale one
  # means bootstrap has not run since a deploy. Its sandbox default comes from
  # the image (container/codex-config.toml): without /etc/codex/config.toml
  # Codex tries its own bubblewrap sandbox, which this container cannot start.
  local codex_state
  # shellcheck disable=SC2016,SC2018 # the body expands in the container; tr keeps the ASCII state word
  codex_state="$(compose exec -T "${SERVICE}" bash -c '
    cmp -s /opt/devbox/home/.codex/rules/devbox.rules "$HOME/.codex/rules/devbox.rules" || { echo rules; exit 0; }
    [[ -e /etc/codex/config.toml ]] || { echo image; exit 0; }
    echo ok
  ' 2>/dev/null | tr -cd 'a-z')"
  case "${codex_state}" in
  ok) log_success 'Codex guardrail current (~/.codex/rules/devbox.rules) and its sandbox left to the container (/etc/codex/config.toml)' ;;
  rules)
    # shellcheck disable=SC2088 # literal ~ in a message
    fail "~/.codex/rules/devbox.rules is missing or differs from the repo's - run './bin/devbox bootstrap'"
    ;;
  image) fail "the image has no /etc/codex/config.toml, so every Codex command fails in its own sandbox - run './bin/devbox rebuild'" ;;
  *) fail "could not check Codex's guardrail - run './bin/devbox bootstrap'" ;;
  esac

  # The plugin behind the `wt herdr` keybindings, which bootstrap links on every run.
  # shellcheck disable=SC2016,SC2018 # the body expands in the container; tr keeps the state word
  herdr_plugin_report "$(compose exec -T "${SERVICE}" bash -lc '
    script="$HOME/.local/libexec/herdr-worktrunk/worktrunk.sh"
    if [[ -f ${script} ]]; then bash "${script}" status; else echo not-installed; fi
  ' 2>/dev/null | tr -cd 'a-z-')" "'./bin/devbox bootstrap'"

  # The identity registry itself: every identity-derived file (SSH keys and
  # config, ~/.gitconfig's per-tree includes, allowed_signers, the agent
  # gitconfigs, GitHub tokens and Apps) is skipped as one block by bootstrap
  # when this fails, so a broken registry costs configuration with no other
  # symptom until something tries to use it.
  local registry_output registry_line
  # shellcheck disable=SC2016 # the script body must expand inside the container
  if registry_output="$(compose exec -T "${SERVICE}" bash -lc '"$HOME/.local/libexec/devbox-identities" check' 2>&1)"; then
    log_success 'identity registry valid (devbox-identities check)'
  else
    fail 'identity registry check failed - everything identity-derived is skipped until it is fixed:'
    while IFS= read -r registry_line; do
      [[ -z "${registry_line}" ]] || log_warn "  ${registry_line}"
    done <<<"${registry_output}"
  fi

  # The agent gitconfigs: GIT_CONFIG_GLOBAL points into ~/.config/devbox/git, so
  # `git config --global` in a session rewrites the agent identity itself - on
  # the laptop one such call put the user's own name and email on five commits.
  # The directory mode is what stops it, since git locks beside the file. The
  # expected file set is registry-driven, not hard-coded: the root
  # agent.gitconfig plus one agent-<slug>.gitconfig per identity that has its
  # own agent_name or agent_email - so a renamed, added or dropped account is
  # caught here too, in both directions (missing and unexpected files).
  local gitconfig_state
  # shellcheck disable=SC2016 # the script body must expand inside the container
  gitconfig_state="$(compose exec -T "${SERVICE}" bash -c '
    set -e
    . "$HOME/.local/libexec/devbox-identities"
    dir="$HOME/.config/devbox/git"
    export DEVBOX_IDENTITIES_TEMPLATE_DIR=/opt/devbox/home/.config/devbox/git
    # every tree-claiming identity; the default one has no include of its own
    bad=""
    [[ -f "$dir/agent.gitconfig" && "$(di_render_agent_gitconfig)" == "$(cat "$dir/agent.gitconfig")" ]] ||
      bad="agent.gitconfig"
    expected_slugs=""
    for slug in $(di_dir_slugs); do
      expected_slugs="$expected_slugs $slug"
      name="agent-${slug}.gitconfig"
      [[ -f "$dir/$name" && "$(di_render_agent_author "$slug")" == "$(cat "$dir/$name")" ]] ||
        bad="$bad $name"
    done
    for f in "$dir"/agent-*.gitconfig; do
      [[ -e "$f" ]] || continue
      slug="$(basename "$f" .gitconfig)"
      slug="${slug#agent-}"
      case " $expected_slugs " in
      *" $slug "*) ;;
      *) bad="$bad unexpected:$(basename "$f")" ;;
      esac
    done
    if [[ -n "$bad" ]]; then
      printf "stale:%s\n" "${bad# }"
    elif [[ -w "$dir" ]]; then
      echo writable
    else
      echo ok
    fi
  ' 2>/dev/null || echo error)"
  case "${gitconfig_state}" in
  ok) log_success 'agent gitconfigs read-only and matching the registry' ;;
  writable)
    # shellcheck disable=SC2088 # literal ~ in a message
    fail "~/.config/devbox/git is writable - a stray 'git config --global' in a session would rewrite the agent identity; run './bin/devbox bootstrap'"
    ;;
  stale:*)
    # shellcheck disable=SC2088 # literal ~ in a message
    fail "~/.config/devbox/git/{${gitconfig_state#stale:}} do not match identities.conf (missing, stale, or not expected by the registry) - run './bin/devbox bootstrap'"
    ;;
  *) fail "could not check ~/.config/devbox/git against the registry - run './bin/devbox bootstrap'" ;;
  esac

  # Which machine an agent believes it is on: the devbox template imported
  # through ~/.claude/CLAUDE.md, which OMP reads through ~/.omp/agent/DEVBOX.md
  # once its config lists that file in contextFiles.extra, plus the image's
  # /etc/devbox-env marker behind DEVBOX_ENV. Checked by the same script
  # bootstrap installs them with.
  local agent_context_out context_line
  if agent_context_out="$(compose exec -T "${SERVICE}" \
    bash /opt/devbox/container/agent-context check devbox /opt/devbox/home 2>&1)"; then
    log_success 'agent context current (devbox): marker, ~/.config/devbox/agent-context.md, CLAUDE.md import, OMP DEVBOX.md import and skills, ~/.codex/AGENTS.md copy, devbox-runtime skill'
  else
    while IFS= read -r context_line; do
      [[ -z "${context_line}" ]] || fail "agent context: ${context_line}"
    done <<<"${agent_context_out}"
  fi

  # Moshi's notifications, approvals and Chat View all arrive through this
  # daemon, which the entrypoint starts because the container has no systemd.
  # Unpaired is a warning, not a failure: the box works, the phone just gets
  # nothing. A stopped daemon is a failure - something killed it.
  local hook_state
  # shellcheck disable=SC2016,SC2018 # the body expands in the container; tr keeps the ASCII state word
  hook_state="$(compose exec -T "${SERVICE}" bash -lc '
    command -v moshi-hook >/dev/null 2>&1 || { echo absent; exit 0; }
    pgrep -f "(^|/)(moshi|moshi-hook) serve( |$)" >/dev/null 2>&1 || { echo stopped; exit 0; }
    case "$(moshi-hook status 2>/dev/null || true)" in *unpaired*) echo unpaired ;; *) echo paired ;; esac
  ' 2>/dev/null | tr -cd 'a-z')"
  case "${hook_state}" in
  paired) log_success 'moshi-hook daemon running and paired' ;;
  unpaired) log_warn "moshi-hook daemon running but unpaired - pair in the container ('moshi-hook pair --token <token>'), then './bin/devbox hook'" ;;
  stopped) fail "moshi-hook is installed but not running - './bin/devbox hook' restarts it without touching SSH sessions" ;;
  *) fail "moshi-hook is not installed - run './bin/devbox bootstrap'" ;;
  esac

  # The project daemon must be reachable from inside the container and must be
  # rootless: a rootful server here would mean the socket belongs to the host's
  # root daemon, which is exactly what this design refuses.
  local docker_info
  docker_info="$(compose exec -T "${SERVICE}" bash -lc \
    'docker info -f "{{ .ServerVersion }} {{ .SecurityOptions }}"' 2>&1 || true)"
  if [[ "${docker_info}" == *rootless* ]]; then
    log_success "project docker reachable: ${docker_info%% *} (rootless)"
  elif [[ -n "${docker_info}" && "${docker_info}" != *'Cannot connect'* && "${docker_info}" != *error* ]]; then
    fail "project docker is not rootless: ${docker_info}"
  else
    fail "project docker unreachable from the container - run: sudo ./bin/devbox docker setup --check"
  fi

  # The entrypoint starts the devbox-ports watcher, which keeps localhost:<port>
  # in step with what the project daemon publishes. A warning, not a failure:
  # without it the box works and host.docker.internal:<port> still answers;
  # only ports published since are missing from localhost. `status` is
  # read-only and its "watcher running" line is the contract read here.
  local ports_status
  ports_status="$(compose exec -T "${SERVICE}" devbox-ports status 2>&1 || true)"
  if [[ "${ports_status}" == *'watcher running'* ]]; then
    log_success 'devbox-ports watcher running (project ports mirror onto localhost)'
  else
    log_warn "devbox-ports watcher not running - new project ports are not mirrored onto localhost; in the container: devbox-ports watch --detach"
  fi

  # host.docker.internal is how everything in the container reaches a project
  # service, so an unresolvable name means every published port is unreachable
  # while both halves still look healthy. The daemon's publish address has to
  # agree with it, or a project's ports land where nothing can reach them.
  local gateway publish_ip
  gateway="$(compose exec -T "${SERVICE}" \
    sh -c "getent hosts host.docker.internal | awk '{ print \$1; exit }'" 2>/dev/null | tr -cd '0-9.' || true)"
  # From the unit file, not `systemctl --machine` - the file is world-readable,
  # the other user's manager is not addressable without root.
  publish_ip="$(sed -n 's/^ExecStart=.*--ip \([0-9.]*\).*/\1/p' \
    /etc/systemd/user/docker.service 2>/dev/null | head -1 || true)"
  if [[ -z "${gateway}" ]]; then
    fail 'host.docker.internal does not resolve inside the container'
  elif [[ -n "${publish_ip}" && "${publish_ip}" != "${gateway}" ]]; then
    fail "host.docker.internal is ${gateway} but the daemon publishes on ${publish_ip}: sudo ./bin/devbox docker setup"
  else
    log_success "host.docker.internal resolves to ${gateway}${publish_ip:+ (matches the daemon publish address)}"
  fi

  # The rootless daemon publishes every project port on 0.0.0.0 and cannot be
  # told otherwise, so this table - not the daemon - is what keeps those ports
  # off the Tailnet and the LAN, and the host's own services out of reach of
  # the devbox and of dev's uid and subordinate uids (host-network project
  # containers included). `is-active` needs no privileges; reading the table
  # itself would, so the files the unit is made of stand in for it - the
  # ruleset rendered from the world-readable /etc/subuid, exactly as setup
  # renders it: a ruleset or unit this checkout changed stays inert until
  # `docker setup` runs again.
  local tailnet_problem
  while IFS= read -r tailnet_problem; do
    fail "${tailnet_problem} - the devbox cannot reach it"
  done < <(tailnet_allow_problems)
  if ! systemctl is-active --quiet "${NFT_SERVICE}"; then
    fail 'devbox-docker-firewall is inactive - project ports would reach the Tailnet and the LAN:'' sudo ./bin/devbox docker setup'
  elif [[ "$(cat "${NFT_CONF}" 2>/dev/null)" != "$(netfilter_ruleset)" ]]; then
    fail "${NFT_CONF} is not the ruleset this checkout writes - the host still runs an older boundary:"' sudo ./bin/devbox docker setup'
  elif [[ "$(cat "${NFT_UNIT}" 2>/dev/null)" != "$(netfilter_unit)" ]]; then
    fail "${NFT_UNIT} is not the unit this checkout writes - the boundary may load out of order at boot:"' sudo ./bin/devbox docker setup'
  else
    log_success 'project port boundary active and current (devbox-docker-firewall)'
  fi

  # The allowlisted peers' names: the file setup writes has to match the
  # allowlist, and the running container has to resolve each name to the
  # address the table opens - a container created before the file still asks
  # the LAN's DNS and hangs on Tailscale's public servers. </dev/null keeps
  # compose exec off the loop's input.
  local hosts_file="${REPO_ROOT}/${TAILNET_HOSTS_FILE}" host_name host_addr resolved
  if [[ "$(cat "${hosts_file}" 2>/dev/null)" != "$(tailnet_hosts_compose)" ]]; then
    fail "${TAILNET_HOSTS_FILE} does not match DEVBOX_TAILNET_ALLOW:"' sudo ./bin/devbox docker setup, then ./bin/devbox start'
  else
    while read -r host_name host_addr; do
      resolved="$(compose exec -T "${SERVICE}" getent ahostsv4 "${host_name}" </dev/null 2>/dev/null |
        awk '{ print $1; exit }' || true)"
      if [[ "${resolved}" == "${host_addr}" ]]; then
        log_success "${host_name} resolves to ${host_addr} inside the container"
      else
        fail "${host_name} resolves to ${resolved:-nothing} inside the container, not ${host_addr}:"' ./bin/devbox start'
      fi
    done < <(sed -n "s/^      - '\(.*\):\([0-9.]*\)'\$/\1 \2/p" "${hosts_file}" 2>/dev/null)
  fi

  # The daemon's own configuration has to stay out of the container's reach:
  # dev's user manager reads its units and environment.d from the root-owned
  # directories the drop-in names, never from the bind mount. The file is
  # world-readable, the manager's live environment is not, so its start time
  # stands in - a manager started before the drop-in was written still reads
  # /home/dev. Both in unix seconds: systemd's own record of the start, against
  # the file's mtime. MainPID first, because a stopped unit keeps the timestamp
  # of its last run.
  local manager_pid manager_started dropin_written
  manager_pid="$(systemctl show "user@${DEV_UID}.service" -p MainPID --value 2>/dev/null || true)"
  if [[ "$(cat "${MANAGER_DROPIN}" 2>/dev/null)" != "$(manager_dropin)" ]]; then
    fail "${MANAGER_DROPIN} is missing or stale - the project daemon's user manager reads its configuration from the bind mount:"' sudo ./bin/devbox docker setup'
  elif [[ -z "${manager_pid}" || "${manager_pid}" == 0 ]]; then
    fail "user@${DEV_UID}.service is not running, so neither is the project daemon:"' sudo ./bin/devbox docker setup'
  else
    manager_started="$(systemctl show "user@${DEV_UID}.service" -p ExecMainStartTimestamp --timestamp=unix --value 2>/dev/null || true)"
    manager_started="${manager_started#@}"
    dropin_written="$(stat -c %Y "${MANAGER_DROPIN}")"
    if [[ -z "${manager_started}" || "${manager_started}" == 0 ]]; then
      fail "user@${DEV_UID}.service reports no start time, so the project daemon is not running:"' sudo ./bin/devbox docker setup'
    elif ((manager_started < dropin_written)); then
      fail "user@${DEV_UID}.service predates ${MANAGER_DROPIN}, so it still reads ${DEV_HOME}:"' sudo ./bin/devbox docker setup'
    else
      log_success "project daemon's user manager reads root-owned ${MANAGER_DIR}, not the bind mount"
    fi
  fi

  # dev's home is the bind mount, so a key written there from the devbox must
  # not open a host login: `docker setup` denies the account in the host's
  # sshd. The file first, then whether sshd applies it: `sshd -T` needs no root,
  # only a host key to load, and the host's own are root-only - so it gets a
  # throwaway one through -h.
  local sshd_bin key_dir effective
  sshd_bin="$(command -v sshd 2>/dev/null || echo /usr/sbin/sshd)"
  if [[ -x "${sshd_bin}" ]]; then
    if [[ "$(cat "${SSHD_DROPIN}" 2>/dev/null)" != "$(sshd_dropin)" ]]; then
      fail "${SSHD_DROPIN} is missing or stale - a key written into ${DEV_HOME} from the devbox could open a host login as ${DEV_USER}:"' sudo ./bin/devbox docker setup'
    else
      effective=''
      if command -v ssh-keygen >/dev/null 2>&1 && key_dir="$(mktemp -d)"; then
        if ssh-keygen -q -t ed25519 -N '' -f "${key_dir}/hk" >/dev/null 2>&1; then
          effective="$("${sshd_bin}" -T -h "${key_dir}/hk" \
            -C "user=${DEV_USER},host=localhost,addr=127.0.0.1" 2>/dev/null || true)"
        fi
        rm -rf "${key_dir}"
      fi
      if [[ -z "${effective}" ]]; then
        log_warn "could not confirm host sshd applies ${SSHD_DROPIN} (sshd -T unusable here) - sudo ./bin/devbox docker setup --check asks it"
      elif grep -qiE "^denyusers( .*)? ${DEV_USER}( |\$)" <<<"${effective}"; then
        log_success "host sshd denies ${DEV_USER} (effective config)"
      else
        fail "host sshd does not apply ${SSHD_DROPIN} - /etc/ssh/sshd_config lacks 'Include /etc/ssh/sshd_config.d/*.conf'; add 'DenyUsers ${DEV_USER}' there yourself"
      fi
    fi
  fi

  log_info 'GitHub App token broker'
  doctor_broker

  log_info 'devbox command'
  devbox_command_checks

  finish_checks
}

# The token broker holds the App private keys on this host (host/devbox-broker,
# cli/lib/broker_setup.sh). Unprivileged like the rest of this doctor: the units,
# the script and apps.conf are world-readable and keys/ is world-listable, while
# the registry and the bind mount are read through the container. What needs
# root - the systemd-creds host key, each key decrypting - is
# `sudo ./bin/devbox broker setup --check`'s, whose status round trip loads them.
doctor_broker() {
  local setup=' sudo ./bin/devbox broker setup'
  if systemctl is-active --quiet "${BROKER_SOCKET_NAME}"; then
    log_success "${BROKER_SOCKET_NAME} listening on ${BROKER_SOCKET}"
  else
    fail "${BROKER_SOCKET_NAME} is inactive - agent git and gh in the devbox fail closed:${setup}"
  fi
  if ! cmp -s "${REPO_ROOT}/${BROKER_SOURCE_REL}" "${BROKER_SCRIPT}"; then
    fail "${BROKER_SCRIPT} is missing or not this checkout's ${BROKER_SOURCE_REL}:${setup}"
  elif [[ "$(cat "${BROKER_SOCKET_UNIT}" 2>/dev/null)" != "$(broker_socket_unit)" ]]; then
    fail "${BROKER_SOCKET_UNIT} is missing or not the unit this checkout writes:${setup}"
  elif [[ "$(cat "${BROKER_SERVICE_UNIT}" 2>/dev/null)" != "$(broker_service_unit)" ]]; then
    fail "${BROKER_SERVICE_UNIT} is missing or not the unit this checkout writes for the keys in ${BROKER_KEYS}:${setup}"
  else
    log_success 'broker script and units match this checkout'
  fi

  # The registry's side, from inside the container: per identity naming an
  # App, its app-id, the API its host implies, whether an app.pem is still on
  # the bind mount, and the directory - last, so `read` keeps it whole.
  # A missing or broken registry (exit 3) was reported above and skips this
  # comparison, as it skips everything identity-derived; a first install has
  # none yet and an apps.conf without Apps.
  local registry registry_rc=0
  # shellcheck disable=SC2016 # the body expands in the container
  registry="$(compose exec -T "${SERVICE}" bash -c '
    . "$HOME/.local/libexec/devbox-identities"
    di_check >/dev/null 2>&1 || exit 3
    for slug in $(di_slugs); do
      app="$(di_get "${slug}" app)"
      [[ -n ${app} ]] || continue
      id="$(tr -d "[:space:]" <"${app}/app-id" 2>/dev/null || true)"
      pem=no
      [[ -e ${app}/app.pem || -L ${app}/app.pem ]] && pem=yes
      printf "%s %s %s %s %s\n" "${slug}" "${id:--}" "$(di_get "${slug}" api)" "${pem}" "${app}"
    done
  ' 2>/dev/null)" || registry_rc=$?

  local conf_slugs=' ' slug id api pem app conf_id conf_api
  if [[ ! -r "${BROKER_APPS}" ]]; then
    fail "${BROKER_APPS} is missing:${setup}"
  elif ((registry_rc == 3)); then
    log_warn "identity registry missing or invalid (above) - ${BROKER_APPS} not compared with it"
  elif ((registry_rc != 0)); then
    fail 'could not read the identity registry inside the container to compare it with the broker'
  else
    while read -r slug id api pem app; do
      [[ -n "${slug}" ]] || continue
      conf_slugs+="${slug} "
      read -r conf_id conf_api < <(awk -v s="${slug}" '$1 == s { print $2, $3; exit }' "${BROKER_APPS}") || true
      if [[ "${id}" == - ]]; then
        fail "[${slug}] has no ${app}/app-id, so the broker cannot be set up for its App - write the App's id there, then:${setup}"
      elif [[ -z "${conf_id:-}" ]]; then
        fail "[${slug}] names an App in the registry that ${BROKER_APPS} lacks:${setup}"
      elif [[ "${conf_id}" != "${id}" ]]; then
        fail "[${slug}] App id is ${id} in ${app}/app-id but ${conf_id} in ${BROKER_APPS} - fix whichever is wrong, then:${setup}"
      elif [[ "${conf_api}" != "${api}" ]]; then
        fail "[${slug}] API URL DIFFERS: the broker pins ${conf_api}, the registry now implies ${api}. The broker keeps sending this App's JWT to ${conf_api} only. If you changed the identity's host, confirm it with${setup}; if you did not, something in the devbox edited identities.conf"
      else
        log_success "[${slug}] App ${id} at ${api} agrees with the registry"
      fi
      if [[ "${pem}" == yes ]]; then
        fail "[${slug}] ${app}/app.pem is still on the bind mount, readable by every agent - rotate the key (docs/secrets.md, \"Rotating an App key\"), then delete it there"
      fi
      conf_id='' conf_api=''
    done <<<"${registry}"
    while read -r slug; do
      [[ "${conf_slugs}" == *" ${slug} "* ]] ||
        log_warn "${BROKER_APPS} names [${slug}], which no registry identity has an App for -${setup} drops it"
    done < <(awk '!/^[[:space:]]*(#|$)/ { print $1 }' "${BROKER_APPS}")
  fi

  # The round trip the credential helper makes, from where it makes it.
  local status_reply key_line
  # shellcheck disable=SC2016 # the body expands in the container
  if ! status_reply="$(compose exec -T "${SERVICE}" bash -c \
    '"$HOME/.local/libexec/devbox-agent/devbox-git-credential" status' 2>&1)"; then
    fail "status round trip from the container failed: ${status_reply:-no output} - './bin/devbox start' if the mount is missing, else sudo ./bin/devbox broker setup --check"
  elif ! command -v jq >/dev/null 2>&1; then
    fail 'jq is missing on this host, so the broker status cannot be read'
  else
    log_success 'the container reaches the broker (status round trip)'
    while read -r key_line; do
      [[ -n "${key_line}" ]] || continue
      fail "[${key_line}] the broker holds no key - its agents can only read: sudo ./bin/devbox broker key ${key_line} (paste the PEM)"
    done < <(jq -r '.apps[]? | select(.key != true) | .slug' <<<"${status_reply}" 2>/dev/null || true)
  fi
  log_info "  root-only parts (systemd-creds host key, TPM2, each key decrypting): sudo ./bin/devbox broker setup --check"
}
