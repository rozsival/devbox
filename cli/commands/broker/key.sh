slug="${args[slug]}"

[[ "${EUID}" -eq 0 ]] || log_error 'This command writes a root-owned key - run it with sudo.'
[[ "${slug}" =~ ${BROKER_SLUG_RE} ]] || log_error "'${slug}' is not an identity slug"
[[ -f "${BROKER_APPS}" ]] || log_error "${BROKER_APPS} is missing - run 'sudo ./bin/devbox broker setup' first"
awk -v s="${slug}" '$1 == s { found = 1 } END { exit !found }' "${BROKER_APPS}" ||
  log_error "${slug} is not in ${BROKER_APPS} - give it an app directory with an app-id in the registry, then: sudo ./bin/devbox broker setup"

pem="$(broker_read_pem)"
[[ -n "${pem}" ]] || log_error 'No key read - pipe it in or paste it.'
((${#pem} <= 65536)) || log_error 'That is too large to be a GitHub App private key.'
printf '%s\n' "${pem}" | openssl pkey -noout 2>/dev/null ||
  log_error 'That is not a private key openssl can read (expected the PEM GitHub downloads).'
# RS256 needs RSA, which is what GitHub issues; a consistency check on top.
printf '%s\n' "${pem}" | openssl rsa -noout -check >/dev/null 2>&1 ||
  log_error 'That is not a valid RSA private key - GitHub App keys are RSA.'
# The form GitHub lists next to each of the App's private keys.
fingerprint="SHA256:$(printf '%s\n' "${pem}" | openssl rsa -pubout -outform DER 2>/dev/null |
  openssl dgst -sha256 -binary | openssl base64 -A)"

# Encrypted into a private temp directory beside the target, checked by
# decrypting it back into openssl (a pipe, never a file), then moved into
# place - a failed run leaves the previous key working.
install -d -o root -g root -m 755 "${BROKER_KEYS}"
staging="$(mktemp -d "${BROKER_KEYS}/.staging.XXXXXX")"
trap 'rm -rf "${staging}"' EXIT
printf '%s\n' "${pem}" |
  systemd-creds encrypt --with-key=auto --name="${slug}.pem" - "${staging}/${slug}.cred" ||
  log_error 'systemd-creds could not encrypt the key - is its host key set up? sudo ./bin/devbox broker setup'
unset pem
systemd-creds decrypt --name="${slug}.pem" "${staging}/${slug}.cred" - | openssl pkey -noout 2>/dev/null ||
  log_error 'The encrypted key does not decrypt back to a private key - nothing was replaced.'
chown root:root "${staging}/${slug}.cred"
chmod 600 "${staging}/${slug}.cred"
mv -f "${staging}/${slug}.cred" "${BROKER_KEYS}/${slug}.cred"
log_success "Imported the [${slug}] key (${fingerprint}) into ${BROKER_KEYS}/${slug}.cred"

if broker_write_service_unit; then
  systemctl daemon-reload
  log_success "${BROKER_SERVICE_UNIT} now loads ${slug}.pem"
fi

reply=''
if ! systemctl is-active --quiet "${BROKER_SOCKET_NAME}"; then
  log_warn "${BROKER_SOCKET_NAME} is not listening - run: sudo ./bin/devbox broker setup"
elif reply="$(broker_status_as_dev)" &&
  [[ "$(jq -r --arg s "${slug}" '.apps[] | select(.slug == $s) | .key' <<<"${reply}")" == true ]]; then
  log_success "The broker holds the [${slug}] key."
else
  log_error "The broker does not report the [${slug}] key: ${reply:-no answer} - journalctl -u 'devbox-broker@*'"
fi

echo
log_info "Compare ${fingerprint} with the fingerprint GitHub lists under the App's private keys. Then, in the devbox:"
log_info '  cd <a clone the App is installed on> && devbox-git-credential forget && devbox-git-credential explain <owner>/<repo>'
log_info 'Only then delete the old key on GitHub and the app.pem left in the devbox (docs/secrets.md, key rotation).'
