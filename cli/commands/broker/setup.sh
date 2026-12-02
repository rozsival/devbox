[[ -n "${args[--check]:-}" ]] && CHECK_ONLY='true'

[[ -f "${ENV_FILE}" ]] || log_error "Missing ${ENV_FILE} - run './bin/devbox env' first"
# Root-owned units, keys and configuration; --check reads the same files and
# asks the socket as dev, so it needs the same privileges and changes nothing.
[[ "${EUID}" -eq 0 ]] ||
  log_error 'This command installs root-owned units, keys and configuration - run it with sudo.'
# The socket's group and the registry's owner come from `docker setup`.
[[ "$(getent group "${DEV_GROUP}" | cut -d: -f3)" == "${DEV_UID}" ]] ||
  log_error "group ${DEV_GROUP} (gid ${DEV_UID}) missing - run 'sudo ./bin/devbox docker setup' first"
getent passwd "${DEV_USER}" >/dev/null ||
  log_error "user ${DEV_USER} missing - run 'sudo ./bin/devbox docker setup' first"

broker_step_packages
broker_step_creds
broker_step_dirs
broker_step_apps
broker_step_script
broker_step_units
broker_step_smoke

upsert_env_key DEVBOX_BROKER_SOCKET_DIR "${BROKER_RUN_DIR}"

if [[ "${CHECK_ONLY}" == 'true' ]]; then
  ((failures == 0)) || log_error "${failures} item(s) missing or stale - re-run without --check to provision."
  log_success 'The token broker is fully provisioned.'
  exit 0
fi
((failures == 0)) || log_error "${failures} step(s) could not be applied - see the warnings above, fix them and re-run."
log_success "Done. Next: import each identity's key (sudo ./bin/devbox broker key <slug>), then ./bin/devbox start (as your own user) so the devbox mounts ${BROKER_RUN_DIR}."
