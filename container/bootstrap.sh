#!/usr/bin/env bash
# Idempotent per-user setup for the devbox. Runs as `dev` from the entrypoint on
# every container start, and by hand through `./bin/devbox bootstrap`. Every step
# is guarded, so a re-run is a no-op that only reprints the checklist.
set -euo pipefail

log_info() { echo -e "\033[0;34m[INFO]\033[0m  $*"; }
log_success() { echo -e "\033[0;32m[OK]\033[0m    $*"; }
log_warn() { echo -e "\033[1;33m[WARN]\033[0m  $*" >&2; }

readonly HOME_DIR="${HOME:-/home/dev}"
readonly SSH_DIR="${HOME_DIR}/.ssh"
readonly TEMPLATE_DIR='/opt/devbox/home'

export PATH="${HOME_DIR}/.local/libexec/devbox-agent:${HOME_DIR}/.local/bin:${PATH}"

# Manual, human-only follow-ups collected while bootstrapping and printed once at
# the end. Nothing here is ever attempted automatically.
declare -a ACTIONS=()
register_action() { ACTIONS+=("$1"); }

# -- 1. Agents: OMP, Claude Code and Codex ------------------------------------
# Deliberately not in the image: all three install to ~/.local/bin on the bind
# mount (Claude's native installer keeps ~/.local/bin/claude as a symlink into
# ~/.local/share/claude/versions, Codex's ~/.local/bin/codex into
# ~/.codex/packages/standalone), so `omp update`, `codex update` and Claude's
# own auto-update work without an image rebuild - which is also why none has an
# ARG pin. Checked by path, not `command -v`: the launchers installed in §13
# answer to all three names on the PATH set above.
#
# OMP is fetched directly instead of `curl https://omp.sh/install.sh | sh`:
# upstream's installer downloads the release binary and installs it unchecked.
# GitHub records a SHA-256 for every release asset (the release API's
# `digest`), and both the binary URL and that digest come from one read of the
# `latest` release, so they always describe the same build. Claude's and
# Codex's installers verify their downloads against their own manifests (Codex:
# the release's SHA-256 digests), so they run as published.
install -d -m 755 "${HOME_DIR}/.local/bin"
# A container stop SIGKILLs an in-flight bootstrap, so no cleanup runs and its
# temp file (possibly the full asset) stays on the bind mount - also beside an
# installed omp, hence swept before that check. A live download writes at
# least every ~40 s (10 s connect timeout + 30 s speed window), so only a dead
# run's file is ever 5 minutes stale; a concurrent bootstrap's is left alone.
# The name matches the mktemp template below exactly. Best-effort: a concurrent
# run may rename or delete a file mid-scan, which must not stop bootstrap.
find "${HOME_DIR}/.local/bin" -maxdepth 1 -ignore_readdir_race -type f -name '.omp.??????' -mmin +5 -delete ||
  log_warn 'Could not sweep stale OMP downloads from ~/.local/bin.'
if [[ -x "${HOME_DIR}/.local/bin/omp" ]]; then
  log_info "OMP already installed: ${HOME_DIR}/.local/bin/omp"
else
  log_info 'Installing OMP...'
  case "$(uname -m)" in
  x86_64 | amd64) omp_asset='omp-linux-x64' ;;
  aarch64 | arm64) omp_asset='omp-linux-arm64' ;;
  *) omp_asset='' ;;
  esac
  # The binary downloads beside its final name and is renamed into place once
  # verified: never a half-written or unchecked `omp` on the PATH, and no
  # ~280 MB in /tmp, which is a RAM-backed tmpfs here (and noexec).
  # The asset download aborts only when it stalls, not after a fixed time: on
  # a slow link a total cap fails every run, re-runs included.
  omp_tmp="$(mktemp -d)"
  omp_new=''
  if [[ -z "${omp_asset}" ]]; then
    log_warn "Unsupported architecture $(uname -m); skipping OMP."
  elif curl -fsSL --max-time 30 -o "${omp_tmp}/release.json" https://api.github.com/repos/can1357/oh-my-pi/releases/latest &&
    omp_url="$(jq -r --arg a "${omp_asset}" '.assets[] | select(.name == $a) | .browser_download_url' "${omp_tmp}/release.json")" &&
    omp_sum="$(jq -r --arg a "${omp_asset}" '.assets[] | select(.name == $a) | .digest // "" | select(startswith("sha256:")) | ltrimstr("sha256:")' "${omp_tmp}/release.json")" &&
    [[ -n "${omp_url}" && -n "${omp_sum}" ]] &&
    omp_new="$(mktemp "${HOME_DIR}/.local/bin/.omp.XXXXXX")" &&
    curl -fsSL --connect-timeout 10 --speed-limit 1024 --speed-time 30 -o "${omp_new}" "${omp_url}" &&
    printf '%s  %s\n' "${omp_sum}" "${omp_new}" | sha256sum -c - >/dev/null 2>&1; then
    chmod 0755 "${omp_new}"
    mv -f "${omp_new}" "${HOME_DIR}/.local/bin/omp"
    log_success "Installed OMP $(jq -r '.tag_name' "${omp_tmp}/release.json")."
  else
    log_warn 'OMP download or digest verification failed; skipping.'
    register_action 'Install OMP: re-run ./bin/devbox bootstrap (the release download or its digest check failed)'
  fi
  [[ -z "${omp_new}" ]] || rm -f "${omp_new}"
  rm -rf "${omp_tmp}"
fi
# Non-fatal: a box without Claude Code or Codex still runs OMP, and everything
# below (identities, the agent override) must not depend on a download.
if [[ -x "${HOME_DIR}/.local/bin/claude" ]]; then
  log_info "Claude Code already installed: ${HOME_DIR}/.local/bin/claude"
else
  log_info 'Installing Claude Code...'
  if ! curl -fsSL https://claude.ai/install.sh | bash; then
    log_warn 'Claude Code install failed; re-run ./bin/devbox bootstrap.'
  fi
fi
if [[ -x "${HOME_DIR}/.local/bin/claude" && ! -f "${HOME_DIR}/.claude/.credentials.json" ]]; then
  register_action "Log Claude Code in once: run 'claude' in a pane and follow /login (the credentials land in ~/.claude on the bind mount and survive rebuilds)"
fi
# Non-interactive: no prompt, and with ~/.local/bin already on the PATH set
# above the installer appends no PATH block to a shell profile.
if [[ -x "${HOME_DIR}/.local/bin/codex" ]]; then
  log_info "Codex already installed: ${HOME_DIR}/.local/bin/codex"
else
  log_info 'Installing Codex...'
  if ! curl -fsSL https://chatgpt.com/codex/install.sh | CODEX_NON_INTERACTIVE=1 sh; then
    log_warn 'Codex install failed; re-run ./bin/devbox bootstrap.'
  fi
fi
# The browser sign-in calls back to localhost on this container, which a
# laptop browser cannot reach; the device code flow needs no callback.
if [[ -x "${HOME_DIR}/.local/bin/codex" && ! -f "${HOME_DIR}/.codex/auth.json" ]]; then
  register_action "Log Codex in once: allow device code sign-in in ChatGPT's security settings, then run 'codex login --device-auth' in a pane (the credentials land in ~/.codex on the bind mount and survive rebuilds)"
fi

# -- 2. Identity registry -----------------------------------------------------
# One file decides who this box is in which tree: ~/.config/devbox/
# identities.conf, read through devbox-identities and by nothing else. Both are
# installed before anything derived from them runs. The config lives on the bind
# mount, so it survives every rebuild, and it is the same file the laptop holds
# (`devbox sync identities` copies it over) - which is why no identity is named in
# .env, in docker-compose.yml or anywhere in this script.
secrets_dir="${HOME_DIR}/.config/devbox"
git_config_dir="${secrets_dir}/git"
libexec_dir="${HOME_DIR}/.local/libexec"
install -d -m 755 "${HOME_DIR}/.local/bin" "${libexec_dir}"
install -m 755 "${TEMPLATE_DIR}/.local/libexec/devbox-identities" "${libexec_dir}/devbox-identities"
# Reachable by name: it is a user-facing inspector (`devbox-identities check`,
# `for`, `show`) that the docs and every checklist tell people to run, and
# devbox.sh puts ~/.local/bin on the PATH while ~/.local/libexec is deliberately
# not. A symlink rather than a copy, so `devbox doctor laptop`'s byte comparison keeps
# having exactly one file to compare.
ln -sfn "${libexec_dir}/devbox-identities" "${HOME_DIR}/.local/bin/devbox-identities"
install -d -m 700 "${secrets_dir}"

identities_file="${secrets_dir}/identities.conf"
# Deliberately NOT seeded from the example. The example is a *valid* file - it
# has to be, to be worth copying - so seeding it would let the identity steps
# below run against `Your Name <you@example.com>` and quietly re-stamp a box
# that already had an identity. An absent file fails the check instead, which
# writes nothing and puts the copy command in the checklist.
if [[ ! -f "${identities_file}" ]]; then
  register_action "Create ${identities_file}: cp /opt/devbox/home/.config/devbox/identities.conf.example ${identities_file} and fill in one [slug] block per account (name, email, the laptop's public keys, optionally a GitHub App directory), then ./bin/devbox bootstrap - until then this box has no git identity"
fi

# A broken registry must cost configuration, never SSH access: everything
# derived from it is skipped in one place and the checklist says so. The
# library is sourced rather than shelled out to, so the sections below can use
# di_* directly.
# shellcheck source=../home/.local/libexec/devbox-identities
. "${libexec_dir}/devbox-identities"
identities_ok=true
if ! di_check; then
  identities_ok=false
  log_warn 'identities.conf is not usable; no identity-derived configuration written this run.'
  # Only when the file exists: a missing one already has its "create it" action
  # above, and two entries for one cause read like two problems.
  if [[ -f "${identities_file}" ]]; then
    register_action "Fix ${identities_file} (./bin/devbox shell -- devbox-identities check prints every problem), then ./bin/devbox bootstrap"
  fi
fi

if ${identities_ok}; then
  slugs="$(di_slugs)"

  # -- 3. SSH identities: public keys only ------------------------------------
  # The devbox generates no keys and holds no private key for any forge. Manual
  # git work as yourself runs over the laptop's forwarded 1Password agent; the
  # public keys installed here are what selects the right forwarded key per
  # account (IdentitiesOnly + IdentityFile <pub> in ~/.ssh/config) and what git
  # names as the signing key. Two files per identity because GitHub registers
  # authentication and signing keys separately and each account uses a different
  # key for each; signing with the auth key verifies locally and shows
  # Unverified on GitHub. Agent git never uses the forwarded agent: it goes over
  # HTTPS with per-operation tokens (§13).
  mkdir -p "${SSH_DIR}"
  chmod 700 "${SSH_DIR}"
  for slug in ${slugs}; do
    for pair in 'id:pubkey:authentication' 'signing:signing_pubkey:signing'; do
      prefix="${pair%%:*}"
      field="${pair#*:}"
      what="${field#*:}"
      field="${field%%:*}"
      file="${SSH_DIR}/${prefix}_${slug}.pub"
      value="$(di_get "${slug}" "${field}")"
      if [[ -n ${value} ]]; then
        printf '%s\n' "${value}" >"${file}"
        chmod 644 "${file}"
      elif [[ ! -f "${file}" ]]; then
        register_action "Set ${field} for [${slug}] in ${identities_file} to the laptop's ${what} public key, then ./bin/devbox bootstrap"
      fi
    done
    # A private key generated by an earlier bootstrap is exactly what this
    # layout removes. Its fingerprint goes into the checklist first, because
    # once the file is gone nothing here can name the GitHub entry to revoke.
    if [[ -f "${SSH_DIR}/id_${slug}" ]]; then
      fingerprint="$(ssh-keygen -lf "${SSH_DIR}/id_${slug}.pub" 2>/dev/null | cut -d' ' -f2 || printf 'unknown')"
      rm -f "${SSH_DIR}/id_${slug}"
      log_warn "Removed the devbox-generated private key ${SSH_DIR}/id_${slug}; revoke it on GitHub."
      register_action "Revoke the retired devbox-${slug} key on GitHub (fingerprint ${fingerprint}) - both its Authentication and its Signing entry"
    fi
  done

  # -- 4. ~/.ssh/config -------------------------------------------------------
  # Rendered every run: it is generated, not hand-edited. One block per forge
  # host; the key comes from the ssh tag git passes for an identity's orgs
  # (`ssh -P <slug>`, §7), else the host's plain key - no alias hosts.
  rendered="$(mktemp)"
  di_render_ssh_config >"${rendered}"
  install -m 600 "${rendered}" "${SSH_DIR}/config"
  rm -f "${rendered}"

  # -- 5. known_hosts ---------------------------------------------------------
  # Seeded from each forge's own meta API. Without it the first agent-driven
  # `git push` blocks forever on a TOFU prompt.
  known_hosts="${SSH_DIR}/known_hosts"
  for slug in ${slugs}; do
    host="$(di_get "${slug}" host)"
    grep -q "^${host} " "${known_hosts}" 2>/dev/null && continue
    log_info "Seeding ${host} host keys into known_hosts..."
    if host_keys="$(curl -fsSL --max-time 15 "$(di_get "${slug}" api)/meta" | jq -r '.ssh_keys[]?')" &&
      [[ -n "${host_keys}" ]]; then
      {
        [[ -f "${known_hosts}" ]] && cat "${known_hosts}"
        while IFS= read -r host_key; do
          [[ -n "${host_key}" ]] && printf '%s %s\n' "${host}" "${host_key}"
        done <<<"${host_keys}"
      } | sort -u >"${known_hosts}.new"
      mv "${known_hosts}.new" "${known_hosts}"
      chmod 600 "${known_hosts}"
    else
      log_warn "Could not fetch $(di_get "${slug}" api)/meta; known_hosts left untouched."
      register_action "Seed ${host} host keys: ssh-keyscan ${host} >> ${known_hosts}"
    fi
  done

  # -- 6. ~/.gitconfig --------------------------------------------------------
  # Template copy once (aliases, colors, whitespace rules), then always re-apply
  # the derived values, so regenerated identity settings never fight hand edits.
  gitconfig="${HOME_DIR}/.gitconfig"
  if [[ ! -f "${gitconfig}" ]]; then
    log_info 'Installing ~/.gitconfig from the template...'
    install -m 644 "${TEMPLATE_DIR}/.gitconfig" "${gitconfig}"
  fi

  default_slug="$(di_default)"
  git config --global user.name "$(di_get "${default_slug}" name)"
  git config --global user.email "$(di_get "${default_slug}" email)"
  # Your own commits in a pane sign with the laptop key behind the forwarded
  # 1Password agent: ssh-keygen -Y sign takes a public key file and signs
  # through SSH_AUTH_SOCK when no private key is on disk. Without a forwarded
  # agent a manual commit fails to sign, which is the intended shape of the
  # escape hatch.
  git config --global user.signingkey "${SSH_DIR}/signing_${default_slug}.pub"
  git config --global gpg.format ssh
  git config --global commit.gpgsign true
  git config --global tag.gpgsign true
  git config --global gpg.ssh.allowedSignersFile "${SSH_DIR}/allowed_signers"
  git config --global init.defaultBranch main
  git config --global pull.rebase true
  git config --global pull.ff only
  git config --global push.default simple
  git config --global push.followTags true

  # -- 7. Your identity per tree and per GitHub owner -------------------------
  # Two kinds of generated file, both included from ~/.gitconfig:
  #   user-<slug>.gitconfig  author + signing key, by `gitdir:` for its `dir`
  #   org-<slug>.gitconfig   the same plus `core.sshCommand = ssh -P <slug>`,
  #                          by `hasconfig:remote.*.url:` for its `orgs` - which
  #                          holds during a first `git clone`, so remotes stay
  #                          plain `git@<host>:<org>/<repo>`
  # The include lists are rewritten every run: an identity that was renamed or
  # dropped leaves an entry behind otherwise, and git would keep applying a
  # stale name, email, signing key or ssh tag.
  # Read-only from §13 on; lifted back here because this run regenerates it.
  install -d -m 700 "${git_config_dir}"
  chmod 700 "${git_config_dir}"
  rm -f "${git_config_dir}"/user-*.gitconfig "${git_config_dir}"/org-*.gitconfig
  # Only entries pointing at a file this script generates. ~/.gitconfig is
  # "template once, hand edits kept", so an includeIf the user added for
  # something of their own must survive every start - sweeping the whole
  # `includeIf.*` namespace would delete it on the next boot.
  while IFS= read -r entry; do
    [[ ${entry} == *"${git_config_dir}/user-"*.gitconfig || ${entry} == *"${git_config_dir}/org-"*.gitconfig ]] || continue
    git config --global --unset-all "${entry%% *}" 2>/dev/null || true
  done < <(git config --global --get-regexp '^includeif\.(gitdir|hasconfig):.*\.path$' 2>/dev/null || true)
  # Shortest `dir` first: git applies every matching include and the last one
  # read wins, so a nested tree's identity has to be written last.
  for slug in $(di_dir_slugs); do
    # The tree itself, so a clone into it works on a fresh box and so `git`
    # resolves the include path against a real directory. The entrypoint
    # creates ~/projects and stops there: only the registry knows the names.
    mkdir -p "$(di_get "${slug}" dir)"
    rendered="$(mktemp)"
    di_render_user_gitconfig "${slug}" >"${rendered}"
    install -m 444 "${rendered}" "${git_config_dir}/user-${slug}.gitconfig"
    rm -f "${rendered}"
    git config --global "includeIf.gitdir:$(di_get "${slug}" dir)/.path" "${git_config_dir}/user-${slug}.gitconfig"
  done
  # After every `gitdir:` include, so the owner wins over the tree: a personal
  # repository cloned into a work tree still pushes with your personal key.
  for slug in ${slugs}; do
    [[ -n "$(di_get "${slug}" orgs)" ]] || continue
    rendered="$(mktemp)"
    di_render_org_gitconfig "${slug}" >"${rendered}"
    install -m 444 "${rendered}" "${git_config_dir}/org-${slug}.gitconfig"
    rm -f "${rendered}"
    while IFS= read -r url; do
      git config --global "includeIf.hasconfig:remote.*.url:${url}.path" "${git_config_dir}/org-${slug}.gitconfig"
    done < <(di_org_urls "${slug}")
  done
  # Clones from the SSH-alias era: nothing resolves `git@<slug>.<host>:` now.
  # Named, not rewritten - a project's remotes are the user's.
  stale_remotes="$(di_alias_remotes | awk '{printf "%sgit -C %s remote set-url %s %s", sep, $1, $2, $3; sep = "; "}')"
  [[ -z ${stale_remotes} ]] ||
    register_action "Point clones still on an SSH alias at the plain host (aliases are gone; orgs select the key): ${stale_remotes}"
  # A clone's own user.name/email outranks the agent author (and duplicates
  # §7's includes for your own commits). Named, not removed - it is the user's.
  user_overrides="$(di_local_user_overrides | awk '{printf "%sgit -C %s config --local --remove-section user", sep, $0; sep = "; "}')"
  [[ -z ${user_overrides} ]] ||
    register_action "Drop the [user] section from clones that set their own name or email (it overrides the agent author): ${user_overrides}"

  # -- 8. allowed_signers -----------------------------------------------------
  # So `git log --show-signature` verifies your own commits locally; agent
  # commits are unsigned by design (§13).
  di_render_allowed_signers >"${SSH_DIR}/allowed_signers"
  chmod 644 "${SSH_DIR}/allowed_signers"

  # -- 9. GitHub App credentials ----------------------------------------------
  # The App private keys are not here: the token broker on the workstation holds
  # them (host/devbox-broker, `sudo ./bin/devbox broker setup` and `broker key`),
  # out of reach of everything in this container. The credential helper (§13)
  # asks it for a repository-scoped installation token on every git operation
  # on a repository an App is installed on, and falls back to that identity's
  # PAT everywhere else - read-only by policy, so the App is the only way an
  # agent writes, and an identity without one is a manual step rather than a
  # reason to grant the PAT write access. Each `app` directory keeps only the
  # App's `app-id`, from which `broker setup` proposes the broker's apps.conf.
  #
  # The broker's `status` answer (no secrets) says which identities it holds a
  # key for. Asked through the template copy of the helper, since §13 installs
  # it later; an unreachable broker is a checklist entry, never fatal.
  broker_status=''
  broker_error_file="$(mktemp)"
  if ! broker_status="$(timeout 15 bash "${TEMPLATE_DIR}/.local/libexec/devbox-agent/devbox-git-credential" status 2>"${broker_error_file}")"; then
    broker_status=''
    register_action "The GitHub App token broker did not answer ($(head -c 300 "${broker_error_file}" | tr '\n' ' ')) - on the workstation: sudo ./bin/devbox broker setup, then ./bin/devbox start; until then agent git over HTTPS fails closed"
  fi
  rm -f "${broker_error_file}"
  for slug in ${slugs}; do
    creds_dir="$(di_get "${slug}" app)"
    if [[ -z ${creds_dir} ]]; then
      register_action "Create a GitHub App for [${slug}] and set app = <dir> in ${identities_file} - its PAT is read-only, so until then its agents can only read (docs/secrets.md, \"Permissions per token\")"
      continue
    fi
    mkdir -p "${creds_dir}"
    chmod 700 "${creds_dir}"
    if [[ ! -s "${creds_dir}/app-id" ]]; then
      register_action "Record the [${slug}] App's id: printf '%s' '<app-id>' > ${creds_dir}/app-id - 'sudo ./bin/devbox broker setup' on the workstation reads it from there"
    fi
    # A key left from before the broker is still readable by every agent here,
    # and the bind mount is backed up: retired by rotation, never by moving it.
    if [[ -e "${creds_dir}/app.pem" || -L "${creds_dir}/app.pem" ]]; then
      register_action "Retire ${creds_dir}/app.pem - every agent here can read it: generate a new private key for the [${slug}] App on GitHub, import it on the workstation (sudo ./bin/devbox broker key ${slug}), verify, then delete the old key on GitHub and rm ${creds_dir}/app.pem (docs/secrets.md, \"Rotating an App key\")"
    fi
    [[ -n ${broker_status} ]] || continue
    case "$(jq -r --arg s "${slug}" '[.apps[]? | select(.slug == $s) | .key] | if length == 0 then "absent" else (first | tostring) end' <<<"${broker_status}" 2>/dev/null)" in
    true) ;;
    false)
      register_action "Import the [${slug}] App's private key into the broker: ssh -t <workstation> 'cd ~/devbox && sudo ./bin/devbox broker key ${slug}' and paste the PEM - until then its agents can only read"
      ;;
    *)
      register_action "The token broker does not know [${slug}] - on the workstation: sudo ./bin/devbox broker setup (it reads ${creds_dir}/app-id), then sudo ./bin/devbox broker key ${slug}"
      ;;
    esac
  done
fi

# -- 10. Shell ----------------------------------------------------------------
install -d -m 755 "${HOME_DIR}/.bashrc.d"
install -m 644 "${TEMPLATE_DIR}/.bashrc.d/devbox.sh" "${HOME_DIR}/.bashrc.d/devbox.sh"

# The bind mount shadows the image's /home/dev, so a fresh data directory has no
# dotfiles at all - and without ~/.profile a login shell (herdr panes,
# `./bin/devbox shell`) never sources ~/.bashrc. Seed the distro skeleton;
# `cp -n` never touches a file the user already has.
cp -n /etc/skel/.bashrc /etc/skel/.profile /etc/skel/.bash_logout "${HOME_DIR}/" 2>/dev/null || true

# Bash prefers ~/.bash_profile over ~/.profile for login shells, and this one
# runs ~/.profile first: the skeleton file ends by prepending ~/.local/bin,
# *after* it has sourced ~/.bashrc, which put the real omp binary ahead of the
# agent launcher in every login shell (an interactive `ssh devbox`, a herdr
# pane, `./bin/devbox shell`). Generated, reinstalled on every run.
install -m 644 "${TEMPLATE_DIR}/.bash_profile" "${HOME_DIR}/.bash_profile"

bashrc="${HOME_DIR}/.bashrc"
touch "${bashrc}"
if ! grep -q '.bashrc.d' "${bashrc}"; then
  log_info 'Registering ~/.bashrc.d/*.sh in ~/.bashrc...'
  # Prepended, not appended: Ubuntu's skeleton ~/.bashrc returns early for
  # non-interactive shells, and `ssh devbox <cmd>` (how agents and tooling call
  # in) is exactly that. devbox.sh guards its own interactive-only parts.
  loader="$(mktemp)"
  cat >"${loader}" <<'BASHRC'
# -- devbox -------------------------------------------------------------------
for devbox_rc in "$HOME"/.bashrc.d/*.sh; do
  [ -r "$devbox_rc" ] && . "$devbox_rc"
done
unset devbox_rc

BASHRC
  cat "${bashrc}" >>"${loader}"
  mv "${loader}" "${bashrc}"
  chmod 644 "${bashrc}"
fi

if ! grep -q worktrunk "${bashrc}"; then
  log_info 'Installing the worktrunk shell integration...'
  # `wt config shell install` has no --yes flag and reads a confirmation from
  # stdin, which is closed here; feed it one.
  printf 'y\n' | wt config shell install bash || log_warn 'wt config shell install failed; run it by hand.'
fi
# `wt herdr <branch>`: worktrunk runs any `wt-<name>` on the PATH as a
# subcommand. Generated, reinstalled on every run.
install -d -m 755 "${HOME_DIR}/.local/bin"
install -m 755 "${TEMPLATE_DIR}/.local/bin/wt-herdr" "${HOME_DIR}/.local/bin/wt-herdr"
# The herdr plugin that puts `wt herdr` on keybindings, linked in place: herdr
# reads the manifest only when linking, so `worktrunk.sh link` relinks a changed
# one and is a no-op otherwise. Linking needs no running herdr server; a failure
# costs the keybindings only, never the rest of bootstrap.
herdr_plugin_dir="${HOME_DIR}/.local/libexec/herdr-worktrunk"
install -d -m 755 "${herdr_plugin_dir}"
install -m 644 "${TEMPLATE_DIR}/.local/libexec/herdr-worktrunk/herdr-plugin.toml" "${herdr_plugin_dir}/herdr-plugin.toml"
install -m 755 "${TEMPLATE_DIR}/.local/libexec/herdr-worktrunk/worktrunk.sh" "${herdr_plugin_dir}/worktrunk.sh"
if herdr_plugin_out="$(bash "${herdr_plugin_dir}/worktrunk.sh" link 2>&1)"; then
  log_info "${herdr_plugin_out}"
else
  log_warn "Linking the herdr plugin failed: ${herdr_plugin_out}"
fi

# -- 11. Tool credentials -----------------------------------------------------
# One box-wide file of plain KEY=value pairs, sourced by every shell (see
# home/.bashrc.d/devbox.sh) so `ssh devbox <cmd>` sees the same environment a
# pane does. Deliberately not 1Password-backed: the container holds no vault
# access, so values are written here by hand or rendered on the laptop and
# copied in. Per-project secrets belong in the project's own .env, never here.
# The directory itself is created in §2, beside identities.conf.
secrets_file="${secrets_dir}/secrets.env"
if [[ ! -f "${secrets_file}" ]]; then
  install -m 600 "${TEMPLATE_DIR}/.config/devbox/secrets.env.example" "${secrets_file}"
  register_action "Fill ${secrets_file} with one GH_TOKEN_<IDENTITY> per identity in ${identities_file} and any model API keys, then reconnect."
fi
# A credential file that became group- or world-readable is worth fixing
# silently; it is on the bind mount and survives every rebuild.
chmod 600 "${secrets_file}"

# Leftovers from the op-era layout. /home/dev outlives every rebuild, so a file
# written when `op run` resolved these references is still here - and this file
# is now sourced directly, which would export the literal `op://...` string into
# every shell. Warn instead of editing someone's credential file.
#
# Assignments only: the shipped template mentions `op://` in a comment, so a
# bare `grep op://` would flag every fresh install.
if grep -qE '^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*=.*op://' "${secrets_file}" 2>/dev/null; then
  log_warn "${secrets_file} still holds op:// references; they are now exported verbatim."
  register_action "Replace the op:// references in ${secrets_file} with plain values (op is no longer installed; render them on the laptop)"
fi

# -- 12. gh -------------------------------------------------------------------
# One fine-grained token per account, chosen from the working directory by the
# same rule git uses for identities: the `dir` prefixes in identities.conf.
# The `gh` shim resolves it per invocation, because an agent's cwd is a project
# while the shell that started it was opened in $HOME - a GH_TOKEN exported at
# startup would pin one account for the whole session. The shim lives in the
# agent directory (§13), which devbox.sh puts first on every PATH here.
#
# `gh auth login` is deliberately not part of this: its web flow can only ask
# for `repo` + `read:org` + `gist` (the floor is hard-coded upstream; `--scopes`
# only adds), i.e. non-expiring read/write on every repo either account can
# reach, stored in plaintext because the container has no keyring.
install -d -m 755 "${HOME_DIR}/.local/bin"
install -m 755 "${TEMPLATE_DIR}/.local/bin/devbox-gh-token" "${HOME_DIR}/.local/bin/devbox-gh-token"
# The same file's MCP_TOKEN_<NAME>, printed as a header for an MCP server's
# connect-time helper, so no agent config or environment holds the token.
install -m 755 "${TEMPLATE_DIR}/.local/bin/mcp-token" "${HOME_DIR}/.local/bin/mcp-token"
rm -f "${HOME_DIR}/.local/bin/gh" # pre-§13 location of the shim
agent_dir="${HOME_DIR}/.local/libexec/devbox-agent"
install -d -m 755 "${agent_dir}"
install -m 755 "${TEMPLATE_DIR}/.local/libexec/devbox-agent/gh" "${agent_dir}/gh"

# Every `gh` here goes through that shim: the agent directory is first on the
# PATH exported at the top of this script. stderr is dropped because the shim
# reports an unconfigured account on every call, and the checklist below says
# the same thing once, in the place people actually read.
gh config set git_protocol ssh 2>/dev/null

# A plain GH_TOKEN= line still works - the resolver returns it for every
# directory - but it overrides every per-account variable, so nothing is ever
# chosen per tree. Grep the file rather than the environment: this is advice
# about secrets.env, not about whatever the caller happens to export.
if grep -qE '^[[:space:]]*GH_TOKEN=' "${secrets_file}" 2>/dev/null; then
  log_warn "${secrets_file} sets a box-wide GH_TOKEN; it overrides the per-account tokens."
  register_action "Split the box-wide GH_TOKEN in ${secrets_file} into one GH_TOKEN_<IDENTITY> per identity in ${identities_file} (as written, the per-directory choice never applies)"
fi

# One check per identity, driven by the registry. Adding an account is a block
# in identities.conf and a token in secrets.env - nothing here changes.
if ${identities_ok}; then
  for slug in ${slugs}; do
    host="$(di_get "${slug}" host)"
    # Ask the resolver instead of reading the variables here, so this check
    # exercises the path `gh` takes - including secrets.env being read
    # directly. By --identity, not by directory: a directory lookup lets an
    # inherited GH_TOKEN answer for every identity, so a missing token would
    # show as accepted.
    if ! token="$(devbox-gh-token --identity "${slug}" 2>/dev/null)" || [[ -z "${token}" ]]; then
      register_action "Add a read-only fine-grained GitHub token for the ${slug} account to ${secrets_file} as $(di_get "${slug}" token_var) (permissions: docs/secrets.md, \"Permissions per token\" - never write: agents write through the App)"
    # gh_env: a GitHub Enterprise Server token is read from GH_ENTERPRISE_TOKEN,
    # and checked against its own host - as GH_TOKEN it would be tried on
    # github.com and reported rejected. GH_HOST because gh refuses a host it
    # has no stored login for, and this box has none. A subshell export keeps
    # the token off argv.
    elif ! (export "$(di_get "${slug}" gh_env)=${token}" GH_HOST="${host}" &&
      timeout 15 gh auth status --hostname "${host}" >/dev/null 2>&1); then
      # Present but rejected - expired, revoked, or the forge unreachable; a
      # variable-is-set check cannot see any of those. `timeout` because this
      # runs from the entrypoint before `exec sshd`: no check may delay SSH
      # access.
      register_action "The GitHub token for the ${slug} account is rejected by gh - check expiry and revocation (or network, if this box just came up) and re-issue it in ${secrets_file}"
    fi
  done
fi

# -- 13. Agent git override ---------------------------------------------------
# What makes one clone serve both you and an agent: the `omp`, `claude` and
# `codex` launchers export GIT_CONFIG_GLOBAL=~/.config/devbox/git/agent.gitconfig
# (HTTPS rewrites, the per-operation credential helper, the bot author, signing
# off) and a GIT_SSH_COMMAND that refuses, for their own process trees only -
# the shared body is agent-launch. The directory is first on the PATH from
# devbox.sh so all three resolve to the launchers ahead of the real installs in
# ~/.local/bin (§1). fenced/ holds the `git` shim, which only agent_fence puts
# on a PATH: it restores the fence in an agent child whose environment a tool
# stripped. All generated files: reinstalled on every run.
#
# `omp`, `claude` and `codex` here are symlinks to the launcher scripts, never
# the scripts themselves: `omp update` resolves what to replace by looking `omp`
# up on the PATH, and would take over a plain file in place. The launchers drop
# their own PATH entries for `update` so it lands on the real install; the
# symlink is the backstop, since omp's updater refuses to replace a script
# behind one.
install -d -m 755 "${agent_dir}/fenced"
for tool in omp-launcher claude-launcher codex-launcher devbox-git-credential devbox-git-no-ssh fenced/git; do
  install -m 755 "${TEMPLATE_DIR}/.local/libexec/devbox-agent/${tool}" "${agent_dir}/${tool}"
done
install -m 644 "${TEMPLATE_DIR}/.local/libexec/devbox-agent/agent-launch" "${agent_dir}/agent-launch"
for agent in omp claude codex; do
  ln -sfn "${agent_dir}/${agent}-launcher" "${agent_dir}/${agent}"
done

# The gitconfigs and their directory are read-only: GIT_CONFIG_GLOBAL points in
# there, so `git config --global` in a session would rewrite them - on the
# laptop one such call replaced the agent author with the user's own name and
# email, and five commits carried it. git needs a lock file beside the config it
# rewrites, so a directory without write permission is what stops it;
# reinstalling is why both modes are lifted here first.
#
# Rendered, not copied: the root file comes from agent.gitconfig.tpl with the
# registry's hosts and trees substituted in, and one
# agent-<slug>.gitconfig per identity that claims a tree - every one of them,
# including those inheriting the default author, because git applies every
# matching include and a nested tree would otherwise keep the outer author.
# Stale files from a renamed or dropped identity are deleted rather than left
# for GIT_CONFIG_GLOBAL to keep including.
install -d -m 700 "${git_config_dir}"
chmod 700 "${git_config_dir}"
if ${identities_ok}; then
  # Render first, replace second. A failed render must not be able to leave an
  # agent session with no HTTPS rewrite and no credential helper, which is a
  # session that would try SSH with keys it does not have.
  rendered="$(mktemp)"
  if DEVBOX_IDENTITIES_TEMPLATE_DIR="${TEMPLATE_DIR}/.config/devbox/git" di_render_agent_gitconfig >"${rendered}" &&
    [[ -s ${rendered} ]]; then
    rm -f "${git_config_dir}"/agent.gitconfig "${git_config_dir}"/agent-*.gitconfig
    install -m 444 "${rendered}" "${git_config_dir}/agent.gitconfig"
    for slug in $(di_dir_slugs); do
      di_render_agent_author "${slug}" >"${rendered}"
      install -m 444 "${rendered}" "${git_config_dir}/agent-${slug}.gitconfig"
    done
  else
    log_warn 'Rendering agent.gitconfig failed; the previous one is left in place.'
    register_action "Rendering ${git_config_dir}/agent.gitconfig failed - run './bin/devbox bootstrap' and read the error; agent sessions keep the previous configuration until it succeeds"
  fi
  rm -f "${rendered}"
fi
# Copies from before the directory existed: nothing reads them now. Globbed, so
# a dropped identity's file goes too.
rm -f "${secrets_dir}"/agent.gitconfig "${secrets_dir}"/agent-*.gitconfig
chmod 500 "${git_config_dir}"

# -- 14. Agent configs (OMP, Claude Code, Codex) ------------------------------
# Seeded once - `secrets.enabled` plus the bash approval guardrail (see the
# template's comments and docs/security.md). OMP owns the file afterwards and
# `devbox sync omp` may replace it with the repo preset, so an existing file is never
# merged into; one without the guardrail is reported instead.
omp_config_dir="${HOME_DIR}/.omp/agent"
mkdir -p "${omp_config_dir}"
if [[ ! -f "${omp_config_dir}/config.yml" ]]; then
  log_info 'Seeding ~/.omp/agent/config.yml...'
  install -m 644 "${TEMPLATE_DIR}/.omp/agent/config.yml" "${omp_config_dir}/config.yml"
elif ! grep -qE '^bash:' "${omp_config_dir}/config.yml"; then
  # shellcheck disable=SC2088 # a literal ~ in the message, not a path
  register_action "~/.omp/agent/config.yml has no bash: block - copy the guardrail patterns from home/.omp/agent/config.yml into it (and into the file 'devbox sync omp --allow-unguarded' copied, if that brought it here)"
fi

# The same guardrail for Claude Code, as permission rules. Here before §15 on
# purpose: moshi-hook merges its hooks into this file, so on a box that ran
# bootstrap before the preset existed it is never absent - "absent" therefore
# means no permissions.deny, and the preset is merged in (jq `*`: every key it
# does not set stays, see cli/lib/claude_settings.sh). A file holding deny
# rules of its own is left alone; `devbox sync claude` re-applies the preset.
claude_settings="${HOME_DIR}/.claude/settings.json"
mkdir -p "${claude_settings%/*}"
if [[ ! -f "${claude_settings}" ]]; then
  log_info 'Seeding ~/.claude/settings.json...'
  install -m 644 "${TEMPLATE_DIR}/.claude/settings.json" "${claude_settings}"
elif ! jq -e '.' "${claude_settings}" >/dev/null 2>&1; then
  # shellcheck disable=SC2088 # a literal ~ in the message, not a path
  register_action "~/.claude/settings.json is not valid JSON - fix it, then re-run ./bin/devbox bootstrap to merge in the Claude Code guardrail"
elif jq -e '.permissions.deny == null' "${claude_settings}" >/dev/null; then
  log_info 'Merging the Claude Code preset into ~/.claude/settings.json...'
  claude_tmp="$(mktemp "${claude_settings}.XXXXXX")"
  if jq -s '.[0] * .[1]' "${claude_settings}" "${TEMPLATE_DIR}/.claude/settings.json" >"${claude_tmp}"; then
    chmod 644 "${claude_tmp}"
    cp -p "${claude_settings}" "${claude_settings}.bak"
    mv -f "${claude_tmp}" "${claude_settings}"
  else
    rm -f "${claude_tmp}"
    log_warn 'Merging the Claude Code preset failed; ~/.claude/settings.json is unchanged.'
  fi
fi

# The same guardrail for Codex, as execpolicy rules in a file of its own:
# Codex loads every *.rules under ~/.codex/rules and the strictest match wins,
# so unlike the two above this is never anyone else's file and is rewritten on
# every run - nothing to seed, merge or sync. The rules the TUI learns from
# "always allow" go to default.rules beside it and cannot lift a `forbidden`.
# Codex's own sandbox is off here: /etc/codex/config.toml in the image.
install -d -m 755 "${HOME_DIR}/.codex/rules"
install -m 644 "${TEMPLATE_DIR}/.codex/rules/devbox.rules" "${HOME_DIR}/.codex/rules/devbox.rules"

# No shared Codex background server (0.157+, on by default): it outlives the
# pane that started it and keeps that pane's environment for every session
# attached later, so Moshi pins every Codex session to that first pane, and
# its updater pulls ~370 MB releases into ~/.codex. The launcher already passes
# --no-daemon for the fence; this stops a bare codex from starting one. In
# ~/.codex/config.toml rather than /etc/codex/config.toml because moshi-hook's
# check reads only that file, and §15's non-interactive `moshi-hook install`
# skips the question it would ask. Only when the key is absent, so an explicit
# choice of your own stands. A server already running keeps serving until
# `codex app-server daemon stop` (docs/toolchain.md).
codex_config="${HOME_DIR}/.codex/config.toml"
if [[ -x "${HOME_DIR}/.local/bin/codex" ]] && ! grep -qs 'daemon_auto_start' "${codex_config}"; then
  if "${HOME_DIR}/.local/bin/codex" features disable daemon_auto_start >/dev/null 2>&1; then
    log_success "Turned off Codex's shared background server in ${codex_config}."
  else
    log_warn "Could not turn off Codex's shared background server; run 'codex features disable daemon_auto_start'."
  fi
fi

# No Codex memories: /etc/codex/config.toml (container/codex-config.toml) turns
# them off, but ~/.codex/config.toml outranks it, so an enable there is removed
# - only when the effective value across both is on, as `devbox agent install`
# does on the laptop.
codex_bin="${HOME_DIR}/.local/bin/codex"
if [[ -x ${codex_bin} ]] && [[ "$("${codex_bin}" features list 2>/dev/null | awk '$1 == "memories" { print $NF }')" == true ]]; then
  if "${codex_bin}" features disable memories >/dev/null 2>&1; then
    log_success "Turned off Codex memories in ${codex_config}."
  else
    log_warn "Could not turn off Codex memories; run 'codex features disable memories'."
  fi
fi

# Which machine this is, for every agent session: ~/.config/devbox/agent-context.md
# (the devbox template), imported by one line in ~/.claude/CLAUDE.md that OMP
# and Claude Code read and linked as ~/.codex/AGENTS.md for Codex, plus the
# devbox-runtime skill. What the script cannot fix - OMP's own config not
# reading that file, a ~/.codex/AGENTS.md of your own, an image without the
# marker - is listed as a manual step. Never fatal: it costs agents context,
# not access.
agent_context=/opt/devbox/container/agent-context
if agent_context_out="$(bash "${agent_context}" apply devbox "${TEMPLATE_DIR}" 2>&1)"; then
  [[ -z ${agent_context_out} ]] || while IFS= read -r line; do log_info "${line}"; done <<<"${agent_context_out}"
else
  log_warn "Installing the agent context failed: ${agent_context_out}"
fi
if ! agent_context_out="$(bash "${agent_context}" check devbox "${TEMPLATE_DIR}" 2>&1)"; then
  while IFS= read -r line; do register_action "${line}"; done <<<"${agent_context_out}"
fi

# -- 15. moshi-hook -----------------------------------------------------------
# Companion daemon for the Moshi phone client: it owns the Unix socket the OMP
# extension and the Claude Code and Codex hooks post lifecycle events to, serves the local gateway on
# 127.0.0.1:24543 that the app reaches over its own SSH forward, and holds the
# WebSocket that turns those events into push notifications and approvals.
# Installed here rather than in the image for the same reason as the agents (§1): it
# lands in ~/.local/bin on the bind mount, so `moshi-hook update` works without
# a rebuild. That is also why there is no ARG pin - a pin on a self-updating
# bind-mount tool only records the version of the first install. The daemon is
# started by the entrypoint: there is no systemd in this container, so
# `moshi-hook service install` cannot be used.
#
# Fetched directly instead of `curl … install.sh | sh`: upstream's installer
# *skips* verification when checksums.txt or sha256sum is unavailable and
# installs the download anyway, while this repo verifies wherever upstream
# publishes a checksum. The version comes from upstream's own "latest" pointer
# and is then held fixed for both fetches, so the tarball and the checksum can
# never describe two different releases.
if command -v moshi-hook >/dev/null 2>&1; then
  log_info "moshi-hook already installed: $(command -v moshi-hook)"
else
  log_info 'Installing moshi-hook...'
  case "$(uname -m)" in
  x86_64 | amd64) moshi_arch='x86_64' ;;
  aarch64 | arm64) moshi_arch='arm64' ;;
  *) moshi_arch='' ;;
  esac
  moshi_cdn='https://cdn.getmoshi.app/hook'
  moshi_tmp="$(mktemp -d)"
  if [[ -z "${moshi_arch}" ]]; then
    log_warn "Unsupported architecture $(uname -m); skipping moshi-hook."
  elif ! moshi_version="$(curl -fsSL --max-time 15 "${moshi_cdn}/latest/version.txt" | tr -d '[:space:]')" ||
    [[ -z "${moshi_version}" ]]; then
    log_warn 'Could not resolve the latest moshi-hook version; skipping.'
  else
    moshi_asset="moshi-hook_Linux_${moshi_arch}.tar.gz"
    if curl -fsSL --max-time 180 "${moshi_cdn}/${moshi_version}/${moshi_asset}" -o "${moshi_tmp}/${moshi_asset}" &&
      curl -fsSL --max-time 15 "${moshi_cdn}/${moshi_version}/checksums.txt" -o "${moshi_tmp}/checksums.txt" &&
      (cd "${moshi_tmp}" && grep -F "  ${moshi_asset}" checksums.txt | sha256sum -c -) >/dev/null 2>&1 &&
      tar -xzf "${moshi_tmp}/${moshi_asset}" -C "${moshi_tmp}" moshi-hook; then
      install -m 0755 "${moshi_tmp}/moshi-hook" "${HOME_DIR}/.local/bin/moshi-hook"
      # The installer ships this alias too; `moshi <dir>` and `moshi diff` are
      # documented entry points and neither needs the daemon.
      ln -sf moshi-hook "${HOME_DIR}/.local/bin/moshi"
      log_success "Installed moshi-hook ${moshi_version}."
    else
      log_warn 'moshi-hook download or checksum verification failed; skipping.'
    fi
  fi
  rm -rf "${moshi_tmp}"
fi

if command -v moshi-hook >/dev/null 2>&1; then
  # Idempotent, and the cure for the daemon's "agent hooks missing or stale"
  # warning: the extension is generated by the installer, so it has to be
  # rewritten whenever the binary changes. Unscoped on purpose: it configures
  # every agent whose config directory already exists (~/.claude, ~/.omp,
  # ~/.codex, ~/.config/opencode, ...; a binary on the PATH alone is not
  # detected) and creates none, while `--target` writes its agents' files even
  # when absent. For Claude it merges hook entries into ~/.claude/settings.json,
  # for Codex into ~/.codex/hooks.json - the one change made to files either
  # agent otherwise owns.
  moshi-hook install >/dev/null 2>&1 ||
    log_warn 'moshi-hook install failed; agent events may be stale.'
  # Captured rather than piped into `grep -q`: status prints ~20 lines, grep
  # exits at the first match, and the resulting SIGPIPE makes the pipeline fail
  # under `set -o pipefail` - so the piped form silently never fires.
  moshi_status="$(moshi-hook status 2>/dev/null || true)"
  if [[ "${moshi_status}" == *unpaired* ]]; then
    register_action "Pair with Moshi: copy the token from Settings -> Hooks in the app, run 'moshi-hook pair --token <token>' in the container, then './bin/devbox hook' on the workstation to restart the daemon (while unpaired it is socket-only: no notifications, no approvals)"
  fi
fi

# -- 16. Summary --------------------------------------------------------------
echo
echo '== devbox identities ========================================================'
if ${identities_ok}; then
  for slug in ${slugs}; do
    dir="$(di_get "${slug}" dir)"
    printf '%-14s %-12s %-22s %s\n' "${slug}" "$(di_get "${slug}" host)" "$(di_get "${slug}" orgs | tr '\n' ' ' | sed 's/ $//')" "${dir:-(default - every other tree)}"
    if [[ -f "${SSH_DIR}/id_${slug}.pub" ]]; then
      printf '%-12s %s\n' '' "$(cat "${SSH_DIR}/id_${slug}.pub")"
    else
      printf '%-12s %s\n' '' '(no authentication public key - see the checklist)'
    fi
  done
else
  echo "none: ${identities_file} is not usable"
fi
echo
echo 'sshd host key fingerprint:'
ssh-keygen -lf "${SSH_DIR}/host/ssh_host_ed25519_key.pub"

if ((${#ACTIONS[@]} > 0)); then
  echo
  echo '== remaining manual steps =================================================='
  for action in "${ACTIONS[@]}"; do
    echo "  - ${action}"
  done
fi
echo '============================================================================'
log_success 'Bootstrap complete.'
