# The laptop half of `devbox doctor`: the identity registry, private keys only
# in 1Password, the named public halves in ~/.ssh, ssh and git configured to
# select through them, the agent git override installed and current, the tokens
# and App credentials it needs, the connections it makes, and `devbox` itself on
# the PATH with completion. Read-only.
doctor_laptop() {
  # Inside an agent session the launcher points git at agent.gitconfig and the
  # SSH fence, and puts the gh shim first on the PATH; this audits your own
  # configuration and calls gh with explicit tokens, so undo all of that.
  # fenced/ goes too: its git shim re-applies the fence whenever it finds
  # GIT_CONFIG_GLOBAL unset, so every gitconfig check here read the agent's.
  unset GIT_CONFIG_GLOBAL GIT_SSH_COMMAND GIT_TERMINAL_PROMPT GH_CONFIG_DIR
  PATH=":${PATH}:"
  PATH="${PATH//:${AGENT_DIR}\/fenced:/:}"
  PATH="${PATH//:${AGENT_DIR}:/:}"
  PATH="${PATH#:}"
  PATH="${PATH%:}"

  # The workstation's SSH alias is per-laptop, so it lives in the same gitignored
  # .push.env that `deploy` reads rather than in a second variable of its own:
  # one name, one place, or the documented one-liner that sets it up would leave
  # these checks silently skipped.
  load_push_env
  workstation_host="${DEVBOX_HOST:-}"
  local -r OP_AGENT_SOCK="${HOME}/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"

  # -- 0. Identity registry -------------------------------------------------------
  # Everything below that names a slug, a directory or a host comes from this
  # file; a broken registry must not stop the checks that do not depend on it
  # (keys still get checked, the launcher symlinks still get checked), so it is
  # read once here and every later section gates its own identity-derived part
  # on ${identities_ok} rather than failing outright.
  log_info 'identity registry'
  # The installed copy is ${identities_lib}; the doctor sources the checkout's,
  # so it always runs the di_* functions it was written against - an older
  # install would end it at the first function it lacks. An installed copy that
  # is missing or differs is reported with the other templates below.
  identities_lib="${LIBEXEC_DIR}/devbox-identities"
  identities_file="${CONFIG_DIR}/identities.conf"
  identities_ok=0
  slugs=''
  default_slug=''
  # Sourced, not shelled out to, so every section below can call di_* directly
  # and render a fresh agent gitconfig to compare against what is installed.
  # shellcheck source=../home/.local/libexec/devbox-identities
  . "${TEMPLATE_DIR}/.local/libexec/devbox-identities"
  if ! di_check; then
    fail "${identities_file} is not usable - the identity-derived checks below are skipped"
  else
    identities_ok=1
    slugs="$(di_slugs)"
    default_slug="$(di_default)"
    log_success "${identities_file} valid: $(tr '\n' ' ' <<<"${slugs}") (default: ${default_slug})"
  fi

  # -- 1. Private keys: none on disk, all in 1Password --------------------------
  log_info 'Keys'
  private_on_disk=()
  for f in "${SSH_DIR}"/*; do
    [[ -f ${f} ]] || continue
    if grep -q 'PRIVATE KEY' < <(head -c 40 "${f}" 2>/dev/null); then
      private_on_disk+=("${f##*/}")
    fi
  done
  if ((${#private_on_disk[@]})); then
    fail "private key(s) on disk: ${private_on_disk[*]} - 1Password is the only key store; delete them once the item exists there"
  else
    log_success 'no private key on disk'
  fi

  if [[ -S ${OP_AGENT_SOCK} ]] && agent_keys="$(SSH_AUTH_SOCK="${OP_AGENT_SOCK}" ssh-add -l 2>/dev/null)"; then
    log_success "1Password SSH agent up, $(wc -l <<<"${agent_keys}" | tr -d ' ') keys"
  else
    agent_keys=''
    fail '1Password SSH agent not reachable (1Password → Developer → SSH agent, and unlock)'
  fi

  pub_list=()
  if ((identities_ok)); then
    for slug in ${slugs}; do
      pub_list+=("id_${slug}" "signing_${slug}")
    done
  fi
  pub_list+=(devbox)
  for pub in "${pub_list[@]}"; do
    file="${SSH_DIR}/${pub}.pub"
    if [[ ! -f ${file} ]]; then
      fail "${file} missing"
      continue
    fi
    fingerprint="$(ssh-keygen -lf "${file}" 2>/dev/null | cut -d' ' -f2 || true)"
    if [[ -z ${fingerprint} ]]; then
      fail "${file} is not a public key"
    elif [[ -n ${agent_keys} ]] && ! grep -q "${fingerprint}" <<<"${agent_keys}"; then
      fail "${pub}.pub (${fingerprint}) is not held by the 1Password agent"
    else
      log_success "${pub}.pub ${fingerprint}"
    fi
  done

  # -- 2. ssh config: every host selects one public key through the agent ------
  log_info 'ssh config'
  # A config that does not parse kills every ssh client before it reaches the agent, so 1Password never
  # prompts. Name that once instead of failing every host below.
  if ! config_err="$(ssh -G localhost 2>&1 >/dev/null)"; then
    # shellcheck disable=SC2088  # literal ~ in a message
    fail "~/.ssh/config does not parse: ${config_err//$'\n'/; }"
  fi
  # `tag` is what git passes as `ssh -P <tag>` for an identity's orgs; empty for
  # a plain connection.
  check_host() {
    local host="$1" tag="$2" label resolved agent_cfg only files pub
    shift 2
    label="Host ${host}${tag:+ tagged ${tag}}"
    resolved="$(ssh ${tag:+-P "${tag}"} -G "${host}" 2>/dev/null)" || {
      fail "ssh -G ${host} failed"
      return
    }
    agent_cfg="$(sed -n 's/^identityagent //p' <<<"${resolved}")"
    only="$(sed -n 's/^identitiesonly //p' <<<"${resolved}")"
    files="$(sed -n 's/^identityfile //p' <<<"${resolved}")"
    files="${files//\~/${HOME}}"
    if [[ ${agent_cfg} != *1password* ]]; then
      fail "${label}: IdentityAgent is not the 1Password socket (${agent_cfg:-unset})"
      return
    elif [[ ${only} != yes ]]; then
      fail "${label}: IdentitiesOnly is not yes"
      return
    fi
    for pub in "$@"; do
      if [[ ${files} == "${SSH_DIR}/${pub}.pub" ]]; then
        log_success "${label} → ${pub}.pub via 1Password"
        return
      fi
    done
    # shellcheck disable=SC2088  # literal ~ in a message
    fail "${label}: IdentityFile is '${files//$'\n'/, }', expected exactly one of: $(printf '~/.ssh/%s.pub ' "$@")"
  }
  if ((identities_ok)); then
    # Per forge host: the plain connection gets the host's default key, and each
    # tag exactly its identity's - one IdentityFile each, since ssh tries the
    # listed keys in the agent's order, not the order they are written in.
    for host in $(for slug in ${slugs}; do di_get "${slug}" host; done | sort -u); do
      check_host "${host}" '' "id_$(di_host_default "${host}")"
      for slug in ${slugs}; do
        tag="$(di_get "${slug}" tag)"
        [[ -n ${tag} && "$(di_get "${slug}" host)" == "${host}" ]] || continue
        check_host "${host}" "${tag}" "id_${slug}"
      done
      for slug in ${slugs}; do
        if grep -Eqi "^[[:space:]]*Host[[:space:]].*(^|[[:space:]])${slug}\.${host//./\\.}([[:space:]]|$)" "${SSH_DIR}/config" 2>/dev/null; then
          # shellcheck disable=SC2088  # literal ~ in a message
          fail "~/.ssh/config still has the alias Host ${slug}.${host} - aliases are gone; delete the block (the tag selects the key)"
        fi
      done
    done
  fi
  # Not identity-derived: no slug names the workstation, so it comes from
  # DEVBOX_HOST (env or .push.env) rather than a hard-coded hostname in a repo
  # meant to go public. Its key is the default identity's, never devbox.pub:
  # 1Password approves a key per application, so for the lifetime of an `ssh -A
  # devbox` anything in the devbox can sign with the key that connection used.
  if [[ -z ${workstation_host} ]]; then
    log_info 'DEVBOX_HOST not set (env or .push.env) - skipping the Host <workstation> ssh config check'
  elif ((identities_ok)); then
    check_host "${workstation_host}" '' "id_${default_slug}"
  else
    log_warn 'identity registry unusable - skipping the Host <workstation> key check'
  fi
  check_host devbox '' devbox
  if [[ "$(ssh -G devbox 2>/dev/null | sed -n 's/^forwardagent //p')" == yes ]]; then
    fail 'Host devbox: ForwardAgent yes - every ssh devbox would carry your agent; forward explicitly with ssh -A instead'
  fi

  # -- 3. git: sign with the account signing key, through op-ssh-sign ----------
  log_info 'git config'
  check_git() {
    local label="$1" expect="$2" actual="$3"
    if [[ ${actual} == "${expect}" ]]; then
      log_success "${label} = ${actual}"
    else
      fail "${label} is '${actual:-unset}', expected '${expect}'"
    fi
  }
  check_git 'gpg.format' ssh "$(git config --global gpg.format || true)"
  check_git 'gpg.ssh.program' /Applications/1Password.app/Contents/MacOS/op-ssh-sign "$(git config --global gpg.ssh.program || true)"
  check_git 'commit.gpgsign' true "$(git config --global commit.gpgsign || true)"
  check_git 'gpg.ssh.allowedSignersFile' "${SSH_DIR}/allowed_signers" "$(git config --global gpg.ssh.allowedSignersFile || true)"
  if ((identities_ok)); then
    # The base [user] is what every repo no includeIf claims commits as.
    check_git 'user.name' "$(di_get "${default_slug}" name)" "$(git config --global user.name || true)"
    check_git 'user.email' "$(di_get "${default_slug}" email)" "$(git config --global user.email || true)"
    check_git 'user.signingkey' "${SSH_DIR}/signing_${default_slug}.pub" "$(git config --global user.signingkey || true)"
    for slug in ${slugs}; do
      [[ ${slug} != "${default_slug}" ]] || continue
      # The literal ~ form, not the expanded one: this is hand-written in
      # ~/.gitconfig, and git's own includeIf gitdir: matching is what expands it.
      dir_raw="$(di_raw "${slug}" dir)"
      while [[ ${dir_raw} == */ && ${dir_raw} != / ]]; do dir_raw="${dir_raw%/}"; done
      include_cfg="$(git config --global "includeIf.gitdir:${dir_raw}/.path" || true)"
      if [[ -z ${include_cfg} ]]; then
        # shellcheck disable=SC2088  # literal ~ in a message
        fail "includeIf gitdir:${dir_raw}/ is not configured in ~/.gitconfig"
      else
        include_file="${include_cfg/#\~/${HOME}}"
        for field in name email; do
          check_git "[${slug}] user.${field}" "$(di_get "${slug}" "${field}")" "$(git config --file "${include_file}" "user.${field}" || true)"
        done
        check_git "[${slug}] user.signingkey" "${SSH_DIR}/signing_${slug}.pub" "$(git config --file "${include_file}" user.signingkey || true)"
        if git config --file "${include_file}" --get-regexp '^url\..*\.insteadof$' >/dev/null 2>&1; then
          fail "${include_file} still rewrites remote URLs (url.*.insteadOf) - aliases are gone; replace it with: devbox-identities render user-gitconfig ${slug}"
        fi
      fi
    done
    # Per GitHub owner: a probe remote in each URL form, evaluated from / so no
    # `gitdir:` include interferes - exactly what a first `git clone` sees.
    for slug in ${slugs}; do
      tag="$(di_get "${slug}" tag)"
      while IFS= read -r pattern; do
        probe="${pattern%\*\*}probe.git"
        got_email="$(git -C / -c "remote.origin.url=${probe}" config user.email || true)"
        got_key="$(git -C / -c "remote.origin.url=${probe}" config user.signingkey || true)"
        got_ssh="$(git -C / -c "remote.origin.url=${probe}" config core.sshCommand || true)"
        if [[ ${got_email} == "$(di_get "${slug}" email)" && ${got_key} == "${SSH_DIR}/signing_${slug}.pub" &&
          ${got_ssh} == "${tag:+ssh -P ${tag}}" ]]; then
          log_success "[${slug}] ${pattern} → ${got_email}${tag:+, ssh -P ${tag}}"
        else
          fail "[${slug}] a ${pattern} remote gets '${got_email:-no email}', '${got_key:-no signing key}', '${got_ssh:-no sshCommand}' - add includeIf \"hasconfig:remote.*.url:${pattern}\" to ~/.gitconfig with path = a file holding: devbox-identities render org-gitconfig ${slug}"
        fi
      done < <(di_org_urls "${slug}")
    done
    stale_remotes="$(di_alias_remotes)"
    if [[ -n ${stale_remotes} ]]; then
      fail "clones still on an SSH alias (nothing resolves those now): $(awk '{printf "%sgit -C %s remote set-url %s %s", sep, $1, $2, $3; sep = "; "}' <<<"${stale_remotes}")"
    fi
    user_overrides="$(di_local_user_overrides)"
    if [[ -n ${user_overrides} ]]; then
      fail "clones setting their own user.name/email (outranks the agent author, so agent commits show as you): $(awk '{printf "%sgit -C %s config --local --remove-section user", sep, $0; sep = "; "}' <<<"${user_overrides}")"
    fi
    signing_keys_on_disk=0
    for slug in ${slugs}; do
      [[ -f "${SSH_DIR}/signing_${slug}.pub" ]] || continue
      signing_keys_on_disk=$((signing_keys_on_disk + 1))
    done
    if [[ -f ${SSH_DIR}/allowed_signers ]] && (($(grep -c . "${SSH_DIR}/allowed_signers") >= signing_keys_on_disk)); then
      log_success "allowed_signers lists ${signing_keys_on_disk} identit$([[ ${signing_keys_on_disk} == 1 ]] && echo y || echo ies)"
    else
      fail "${SSH_DIR}/allowed_signers missing or incomplete (one line per identity with a signing key on disk: <email> <key type> <key>)"
    fi
  else
    log_warn 'identity registry unusable - skipping user.signingkey, includeIf and allowed_signers checks'
  fi

  # -- 4. Agent git override: installed and identical to the templates ---------
  log_info 'agent git override'
  for agent in omp claude; do
    if resolved="$(command -v "${agent}" 2>/dev/null)" && [[ ${resolved} -ef "${AGENT_DIR}/${agent}-launcher" ]]; then
      log_success "${agent} → ${resolved} → launcher"
    else
      fail "${agent} resolves to ${resolved:-nothing}, not the launcher - run ./bin/devbox agent install and put ${LAUNCHER_DIR} first on the PATH"
    fi
    # Must stay a symlink. A plain file named `omp` on the PATH is what `omp
    # update` takes over in place: that is how a release binary once landed on
    # top of the launcher, leaving agent sessions on your own gitconfig and SSH
    # keys.
    link="${LAUNCHER_DIR}/${agent}"
    [[ -L ${link} ]] || fail "${link} is not a symlink to ${AGENT_DIR}/${agent}-launcher - an ${agent} release binary may have replaced it; run ./bin/devbox agent install"
  done
  # The reader is installed in libexec and reached by name through ~/.local/bin,
  # because that is the only one of the two the shells put on the PATH - and every
  # checklist, doc and `doctor` message tells people to run `devbox-identities
  # check`.
  reader_link="${BIN_DIR}/devbox-identities"
  if [[ ! -L ${reader_link} ]]; then
    fail "${reader_link} is not a symlink to ${identities_lib} - 'devbox-identities' will not resolve by name; run ./bin/devbox agent install"
  elif [[ ! ${reader_link} -ef ${identities_lib} ]]; then
    fail "${reader_link} points at $(readlink "${reader_link}"), not ${identities_lib}; run ./bin/devbox agent install"
  else
    log_success 'devbox-identities resolves by name through ~/.local/bin'
  fi
  stale=()
  for rel in .local/libexec/devbox-agent/agent-launch .local/libexec/devbox-agent/omp-launcher .local/libexec/devbox-agent/claude-launcher \
    .local/libexec/devbox-agent/claude-session-env .local/libexec/devbox-agent/gh \
    .local/libexec/devbox-agent/fenced/git .local/libexec/devbox-agent/devbox-git-credential \
    .local/libexec/devbox-agent/devbox-git-no-ssh .local/bin/devbox-gh-token .local/bin/mcp-token \
    .local/bin/wt-herdr .local/libexec/herdr-worktrunk/herdr-plugin.toml .local/libexec/herdr-worktrunk/worktrunk.sh \
    .local/libexec/devbox-identities; do
    cmp -s "${TEMPLATE_DIR}/${rel}" "${HOME}/${rel}" || stale+=("${HOME}/${rel}")
  done
  git_config_dir="${CONFIG_DIR}/git"
  if ((identities_ok)); then
    # Rendered, not copied, so drift is checked against a fresh render rather
    # than a template file that no longer exists on disk.
    rendered_root="$(mktemp)"
    DEVBOX_IDENTITIES_TEMPLATE_DIR="${TEMPLATE_DIR}/.config/devbox/git" di_render_agent_gitconfig >"${rendered_root}"
    cmp -s "${rendered_root}" "${git_config_dir}/agent.gitconfig" || stale+=("${git_config_dir}/agent.gitconfig")
    rm -f "${rendered_root}"
    expected_agent_configs=()
    # Every identity that claims a tree: that is what bootstrap and agent install
    # render, because git applies every matching include and a nested tree would
    # otherwise inherit the outer identity's author.
    # Plus one co-author file per identity claiming orgs.
    for name in $(di_agent_gitconfig_names); do
      expected_agent_configs+=("${name}")
      rendered_slug="$(mktemp)"
      di_render_agent_file "${name}" >"${rendered_slug}"
      cmp -s "${rendered_slug}" "${git_config_dir}/${name}" || stale+=("${git_config_dir}/${name}")
      rm -f "${rendered_slug}"
    done
    # A dropped or renamed identity must not keep claiming a tree through a file
    # `agent install` no longer knows to regenerate.
    for f in "${git_config_dir}"/agent-*.gitconfig; do
      [[ -e ${f} ]] || continue
      name="${f##*/}"
      known=0
      for expected in "${expected_agent_configs[@]:-}"; do
        [[ ${name} != "${expected}" ]] || {
          known=1
          break
        }
      done
      ((known)) || stale+=("${f} (no matching identity in ${identities_file})")
    done
  else
    log_warn 'identity registry unusable - skipping the agent gitconfig render comparison'
  fi
  if ((${#stale[@]})); then
    fail "differ from the repo templates: ${stale[*]} - run ./bin/devbox agent install"
  else
    log_success 'launchers, Claude session hook, shim, helper, fence, devbox-identities, mcp-token, wt-herdr, herdr plugin and agent gitconfigs match the repo templates'
  fi
  herdr_plugin_script="${LIBEXEC_DIR}/herdr-worktrunk/worktrunk.sh"
  if [[ -f ${herdr_plugin_script} ]]; then
    herdr_plugin_report "$("${BASH}" "${herdr_plugin_script}" status 2>/dev/null || true)" './bin/devbox agent install'
  else
    herdr_plugin_report not-installed './bin/devbox agent install'
  fi
  # Claude sessions no launcher starts (the desktop app) get the fence only
  # from this SessionStart hook; without it they run git and gh as you.
  if claude_session_hook_present "${HOME}/.claude/settings.json" "${CLAUDE_SESSION_HOOK}"; then
    log_success 'Claude Code SessionStart hook fences sessions the desktop app starts'
  else
    fail "${HOME}/.claude/settings.json has no SessionStart hook running ${CLAUDE_SESSION_HOOK} - Claude desktop sessions run git and gh as you; run ./bin/devbox agent install"
  fi
  # The gitconfigs must also be unwritable, directory included: GIT_CONFIG_GLOBAL
  # points in there, so `git config --global` in a session rewrites them - that is
  # how the agent author became your own name and email for five commits. git
  # locks beside the file it writes, so the directory mode is the one that counts.
  if [[ -w ${git_config_dir} ]]; then
    fail "${git_config_dir} is writable - a stray 'git config --global' in a session would rewrite the agent identity; run ./bin/devbox agent install"
  else
    writable_agent_cfg=()
    for f in "${git_config_dir}"/agent*.gitconfig; do
      [[ -e ${f} && -w ${f} ]] && writable_agent_cfg+=("${f}")
    done
    if ((${#writable_agent_cfg[@]})); then
      fail "${writable_agent_cfg[*]} writable - run ./bin/devbox agent install"
    else
      log_success 'agent gitconfigs read-only (directory 500, files 444)'
    fi
  fi
  # The git an agent session runs (the fenced shim execs the first other git on
  # the PATH, the one left here): the co-author hook needs 2.54. macOS's own
  # /usr/bin/git is older, so Homebrew's must come first.
  laptop_git="$(git version 2>/dev/null || true)"
  if git_has_config_hooks "${laptop_git}"; then
    log_success "${laptop_git} ($(command -v git)) credits the co-author on agent commits"
  else
    fail "$(command -v git || echo git): ${laptop_git:-not found} predates 2.54 and ignores the co-author hook - agent commits go out without Co-authored-by; brew install git, with Homebrew's bin ahead of /usr/bin"
  fi
  # A file at the pre-move path means something still points there: either
  # ./bin/devbox agent install has not run since the move, or an agent session started
  # before it is alive and its login shells keep writing your identity into it.
  stale_root_cfg=()
  for f in "${CONFIG_DIR}/agent.gitconfig" "${CONFIG_DIR}"/agent-*.gitconfig; do
    [[ -e ${f} ]] && stale_root_cfg+=("${f}")
  done
  if ((${#stale_root_cfg[@]})); then
    fail "${stale_root_cfg[*]} exists outside the read-only directory - run ./bin/devbox agent install, then restart any agent session older than it (its GIT_CONFIG_GLOBAL still names the old path)"
  fi
  # The class of writer that caused this, caught by behaviour rather than by
  # grepping one dotfile: a login shell that runs `git config --global …` writes
  # into whatever GIT_CONFIG_GLOBAL names, and inside a session that is the
  # agent's own configuration. ~/.extra (sourced by ~/.bash_profile) did exactly
  # that here, and every login bash a session started re-stamped the author.
  # ~/.gitconfig already carries the identity, so such a line is redundant even
  # for your own shell. Probe with a throwaway file: a login shell that writes
  # nothing leaves it empty. Interactive *and* login (`-ilc`), because ~/.bashrc
  # and ~/.zshrc are read only when interactive, and a herdr pane or
  # `./bin/devbox shell` inside the fence is exactly an interactive login shell;
  # stdin from /dev/null so no prompt framework can block the doctor.
  shell_writes=()
  for shell in bash zsh; do
    command -v "${shell}" >/dev/null 2>&1 || continue
    probe="$(mktemp)"
    GIT_CONFIG_GLOBAL="${probe}" "${shell}" -ilc true </dev/null >/dev/null 2>&1 || true
    if [[ -s ${probe} ]]; then
      shell_writes+=("${shell} ($(git config --file "${probe}" --list 2>/dev/null | tr '\n' ' '))")
    fi
    rm -f "${probe}"
  done
  if ((${#shell_writes[@]})); then
    log_warn "a login shell writes global git config: ${shell_writes[*]} - in an agent session that targets ${git_config_dir}/agent.gitconfig, which is why it is read-only now (the write fails loudly there). Remove the 'git config --global' lines from your dotfiles; ~/.gitconfig already holds your identity"
  else
    log_success 'no login shell writes into the agent gitconfig'
  fi
  # The tokens the helper mints are used with username x-access-token; if one is
  # in the macOS keychain, a system credential helper ran ahead of ours in an
  # agent session and stored it. Your own gh login uses your handle, never this.
  if grep -q '^password=' < <(printf 'protocol=https\nhost=github.com\nusername=x-access-token\n\n' | git credential-osxkeychain get 2>/dev/null); then
    fail 'the keychain holds an agent token for github.com (username x-access-token): a system credential helper ran ahead of devbox-git-credential - erase it with git credential-osxkeychain erase and check git config --show-origin --get-all credential.helper'
  else
    log_success 'no agent token in the macOS keychain'
  fi

  # Which machine an agent believes it is on comes from these files, not from
  # the launcher alone: the laptop template imported through ~/.claude/CLAUDE.md,
  # which OMP reads through ~/.omp/agent/DEVBOX.md once its config lists that
  # file in contextFiles.extra, plus the devbox-runtime skill.
  log_info 'agent context'
  local agent_context_out line
  if agent_context_out="$("${BASH}" "${REPO_ROOT}/container/agent-context" check laptop "${TEMPLATE_DIR}" 2>&1)"; then
    log_success 'agent context current: ~/.config/devbox/agent-context.md (laptop), imported by ~/.claude/CLAUDE.md, by ~/.omp/agent/DEVBOX.md for OMP, devbox-runtime skill'
  else
    while IFS= read -r line; do
      [[ -z ${line} ]] || fail "agent context: ${line}"
    done <<<"${agent_context_out}"
  fi

  # -- 5. What the helper needs: tokens and App credentials --------------------
  log_info 'credentials'
  secrets_file="${CONFIG_DIR}/secrets.env"
  if [[ ! -f ${secrets_file} ]]; then
    fail "${secrets_file} missing - run ./bin/devbox agent install"
  elif [[ "$(file_mode "${secrets_file}")" != 600 ]]; then
    fail "${secrets_file} is not mode 600"
  else
    log_success "${secrets_file} present, mode 600"
  fi
  if ((identities_ok)); then
    for slug in ${slugs}; do
      host="$(di_get "${slug}" host)"
      # The variable gh reads the token from follows the identity's host. An
      # installed reader older than gh_env answers nothing - the template
      # comparison above reports it stale; github.com is what it meant then.
      token_env="$(di_get "${slug}" gh_env)"
      [[ -n ${token_env} ]] || token_env=GH_TOKEN
      # By --identity, not by directory: a directory lookup lets an inherited
      # GH_TOKEN answer for every identity, so a missing token would show as
      # accepted.
      if ! token="$("${HOME}/.local/bin/devbox-gh-token" --identity "${slug}" 2>/dev/null)" || [[ -z ${token} ]]; then
        fail "no ${slug} token: set $(di_get "${slug}" token_var) in ${secrets_file} (fine-grained, read-only; permissions: docs/secrets.md, \"Permissions per token\")"
      # A subshell export, not a VAR=value prefix: the variable's name follows
      # the host, and `env NAME=token` would put the token on a command line.
      # GH_HOST because gh refuses a host it has no stored login for.
      elif ! (export "${token_env}=${token}" GH_HOST="${host}" GH_CONFIG_DIR="${CONFIG_DIR}/gh" &&
        timeout 15 gh auth status --hostname "${host}" >/dev/null 2>&1); then
        fail "the ${slug} token is rejected by gh - expired, revoked, or GitHub unreachable"
      else
        log_success "${slug} token accepted by gh"
      fi
      # Every identity writes through its own App: PATs are read-only, so an
      # identity without one leaves its agents unable to push - by policy
      # never fixed by giving the PAT write access, which would let any agent
      # act as you.
      app_dir="$(di_get "${slug}" app)"
      if [[ -z ${app_dir} ]]; then
        fail "[${slug}] has no app - create a GitHub App for it and set app = <dir> in ${identities_file}; until then its agents can only read (docs/secrets.md, \"Permissions per token\")"
      elif [[ -r ${app_dir}/app-id && -r ${app_dir}/app.pem ]]; then
        if [[ "$(file_mode "${app_dir}/app.pem")" != 600 ]]; then
          fail "${app_dir}/app.pem is not mode 600"
        elif openssl pkey -in "${app_dir}/app.pem" -noout >/dev/null 2>&1; then
          log_success "${slug} App credentials present (app-id $(tr -d '[:space:]' <"${app_dir}/app-id"))"
        else
          fail "${app_dir}/app.pem is not a readable private key"
        fi
      else
        fail "no App credentials in ${app_dir} - place app-id + app.pem (mode 600); until then ${slug} agents can only read"
      fi
    done
  else
    log_warn 'identity registry unusable - skipping per-identity token and App-credential checks'
  fi

  # -- 6. Connections ------------------------------------------------------------
  log_info 'connections'
  # Which login answers is only informative; the check is that every identity's
  # connection - `ssh -P <tag>` where it has a key of its own, plain otherwise -
  # authenticates with the key its registry `pubkey` names (`Server accepts key`
  # in ssh -v; ControlPath=none, since a shared master connection skips
  # authentication and never prints it). Two identities may reach one account,
  # with one key (a tree split off for its own PAT) or separate ones (a per-org
  # key on the same account).
  if ((identities_ok)); then
    for slug in ${slugs}; do
      host="$(di_get "${slug}" host)"
      tag="$(di_get "${slug}" tag)"
      pubkey="$(di_get "${slug}" pubkey)"
      label="git@${host}${tag:+ (ssh -P ${tag})}"
      conn_out="$(ssh -v ${tag:+-P "${tag}"} -o BatchMode=yes -o ConnectTimeout=10 -o ControlPath=none -T "git@${host}" 2>&1 || true)"
      login="$(sed -n 's/^Hi \([^!]*\)!.*/\1/p' <<<"${conn_out}")"
      accepted="$(sed -n 's/^debug1: Server accepts key: .* \(SHA256:[^ ]*\).*/\1/p' <<<"${conn_out}")"
      expected=''
      [[ -z ${pubkey} ]] || expected="$(ssh-keygen -lf - <<<"${pubkey}" 2>/dev/null | awk '{print $2}')"
      if [[ -z ${login} ]]; then
        # ssh's own last word (Permission denied, timeout, agent refused to sign),
        # not its -v debug lines.
        fail "[${slug}] ${label} did not authenticate: $(grep -v '^debug' <<<"${conn_out}" | tail -n 1)"
      elif [[ -n ${expected} && ${accepted} != "${expected}" ]]; then
        fail "[${slug}] ${label} → ${login} with ${accepted:-an unknown key}, not its pubkey ${expected} - the ssh config offers the wrong key (ssh -G${tag:+ -P ${tag}} ${host})"
      else
        log_success "[${slug}] ${label} → ${login}"
      fi
    done
  else
    log_warn 'identity registry unusable - skipping per-identity connection checks'
  fi
  if [[ -n ${workstation_host} ]]; then
    if ssh -o BatchMode=yes -o ConnectTimeout=10 "${workstation_host}" true 2>/dev/null; then
      log_success "ssh ${workstation_host}"
    else
      fail "ssh ${workstation_host} failed - is 1Password unlocked and the default identity's key approved?"
    fi
    # Whether the host would take devbox.pub, asked without ever signing: `-v`
    # reports "Server accepts key" before a signature is requested, and with no
    # agent and no private key on disk none can be made - so no 1Password prompt,
    # just one refused login in the host's log. `-i` is offered ahead of the
    # config's own IdentityFile; ControlPath=none keeps a shared master
    # connection from skipping authentication altogether.
    if [[ -f ${SSH_DIR}/devbox.pub ]]; then
      key_probe="$(ssh -v -o BatchMode=yes -o ConnectTimeout=10 -o ControlPath=none -o IdentityAgent=none \
        -o IdentitiesOnly=yes -i "${SSH_DIR}/devbox.pub" "${workstation_host}" true 2>&1 || true)"
      if [[ ${key_probe} == *"Server accepts key: ${SSH_DIR}/devbox.pub"* ]]; then
        # Ordered: devbox.pub may be the only key that account takes today, and
        # removing it first would lock the laptop out of the workstation.
        fail "${workstation_host} accepts devbox.pub - 1Password approves it for every ssh -A devbox, so anything in the devbox could log in to the host with it. First authorize ~/.ssh/id_${default_slug:-<default>}.pub on ${workstation_host} and point Host ${workstation_host} in ~/.ssh/config at it, until 'ssh ${workstation_host} true' passes; only then take devbox.pub out of that account's ~/.ssh/authorized_keys"
      elif [[ ${key_probe} == *"Offering public key: ${SSH_DIR}/devbox.pub"* ]]; then
        log_success "${workstation_host} refuses devbox.pub"
      else
        log_warn "could not ask ${workstation_host} whether it accepts devbox.pub - the connection never got to offering it"
      fi
    fi
  else
    log_info 'DEVBOX_HOST not set (env or .push.env) - skipping ssh reachability check for the workstation'
  fi
  if ssh -o BatchMode=yes -o ConnectTimeout=10 devbox true 2>/dev/null; then
    log_success 'ssh devbox'
  else
    fail 'ssh devbox failed - is 1Password unlocked and the Devbox Laptop key approved?'
  fi

  # -- 7. The devbox command: on the PATH, with completion ---------------------
  log_info 'devbox command'
  devbox_command_checks

  finish_checks
}
