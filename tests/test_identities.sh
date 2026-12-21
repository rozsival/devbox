#!/usr/bin/env bash
# Regression tests for home/.local/libexec/devbox-identities.
# Executed under /bin/bash to verify macOS bash 3.2 compatibility at runtime.
set -euo pipefail

# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

setup_test_tmp

IDENTITIES_BIN="${REPO_ROOT}/home/.local/libexec/devbox-identities"
TEMPLATE_DIR="${REPO_ROOT}/home/.config/devbox/git"

export HOME="${TEST_TMP}/home"
mkdir -p "${HOME}/.config/devbox" "${HOME}/projects/work/client/app" "${HOME}/projects/work-other" \
  "${HOME}/projects/ghes" "${HOME}/projects/ghecloud" "${HOME}/outside"
export DEVBOX_IDENTITIES_TEMPLATE_DIR="${TEMPLATE_DIR}"

write_conf() {
  local path="$1"
  cat >"${path}"
}

# -- Valid multi-identity config ----------------------------------------------
# Note: [client] (longer dir) is deliberately listed BEFORE [work] (shorter dir)
# to prove both di_for (longest match) and di_dir_slugs (shortest first) are
# independent of config file order.
VALID_CONF="${TEST_TMP}/valid.conf"
write_conf "${VALID_CONF}" <<'EOF'
# Main test registry
[personal]
name = Jane Personal
email = jane@personal.example
pubkey = ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPersonalKey jane@personal
signing_pubkey = ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPersonalSign jane@personal
agent_name = personal-bot[bot]
agent_email = 1001+personal-bot[bot]@users.noreply.github.com
app = ~/.config/personal/app

[client]
dir = ~/projects/work/client///
name = Jane Client
email = jane@client.example
pubkey = ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPersonalKey jane@personal

[work]
dir = ~/projects/work
name = Jane Work
email = jane@work.example
pubkey = ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIWorkKey jane@work
signing_pubkey = ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIWorkSign jane@work
agent_name = work-bot[bot]
agent_email = 2002+work-bot[bot]@users.noreply.github.com
orgs = AcmeOrg, other-org
app = ~/.config/work/app

[ghes]
dir = ~/projects/ghes
host = github.corp.example
name = Jane Corp
email = jane@corp.example
pubkey = ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICorpKey jane@corp
agent_name = corp-bot[bot]
agent_email = 3003+corp-bot[bot]@users.noreply.github.corp.example
orgs = corp-team

[ghecloud]
dir = ~/projects/ghecloud
host = acme.ghe.com
name = Jane GHE Cloud
email = jane@acme.example
EOF

export DEVBOX_IDENTITIES_FILE="${VALID_CONF}"
# shellcheck source=../home/.local/libexec/devbox-identities
. "${IDENTITIES_BIN}"

# -- 1. Valid config acceptance & shipped example -----------------------------
test_start "di_check accepts valid config and shipped example"
run di_check
assert_exit 0 "${RUN_RC}" "valid config should pass di_check"

run env DEVBOX_IDENTITIES_FILE="${REPO_ROOT}/home/.config/devbox/identities.conf.example" /bin/bash "${IDENTITIES_BIN}" check
assert_exit 0 "${RUN_RC}" "identities.conf.example should pass di_check"

# -- 2. Longest-match dir prefix routing & default fallback -------------------
test_start "di_for longest-match dir routing and default fallback"
assert_eq "personal" "$(di_default)" "default identity"
assert_eq "work" "$(di_for "${HOME}/projects/work")" "exact dir match"
assert_eq "work" "$(di_for "${HOME}/projects/work/repo")" "child of work dir"
assert_eq "client" "$(di_for "${HOME}/projects/work/client")" "nested dir beats outer dir regardless of config order"
assert_eq "client" "$(di_for "${HOME}/projects/work/client/app")" "deeply nested dir"
assert_eq "personal" "$(di_for "${HOME}/projects/work-other")" "sibling prefix must not match work"
assert_eq "personal" "$(di_for "${HOME}/outside")" "unmatched tree falls back to default"
assert_eq "ghes" "$(di_for "${HOME}/projects/ghes/repo")" "ghes tree"
assert_eq "${HOME}/projects/work/client" "$(di_get client dir)" "trailing slashes trimmed from dir"

# -- 3. Field derivation: host, api, gh_env, token_var, tag, inheritance ------
test_start "di_get derived fields for github.com, GHE.com and GHES"
assert_eq "github.com" "$(di_get personal host)" "default host"
assert_eq "https://api.github.com" "$(di_get personal api)" "github.com api"
assert_eq "GH_TOKEN" "$(di_get personal gh_env)" "github.com gh_env"
assert_eq "GH_TOKEN_PERSONAL" "$(di_get personal token_var)" "token_var uppercased"
assert_eq "" "$(di_get personal tag)" "default identity has no ssh tag"

assert_eq "work" "$(di_get work tag)" "distinct pubkey gets slug as ssh tag"
assert_eq "" "$(di_get client tag)" "shared pubkey with default gets no ssh tag"

assert_eq "github.corp.example" "$(di_get ghes host)" "ghes host"
assert_eq "https://github.corp.example/api/v3" "$(di_get ghes api)" "ghes api"
assert_eq "GH_ENTERPRISE_TOKEN" "$(di_get ghes gh_env)" "ghes gh_env"
assert_eq "" "$(di_get ghes tag)" "only identity on its host needs no tag"

assert_eq "acme.ghe.com" "$(di_get ghecloud host)" "ghe.com host"
assert_eq "https://acme.ghe.com/api/v3" "$(di_get ghecloud api)" "ghe.com api"
assert_eq "GH_TOKEN" "$(di_get ghecloud gh_env)" "ghe.com uses GH_TOKEN"

# -- 4. Rendering: dir-slugs order, agent.gitconfig and agent author ----------
test_start "di_render_agent_gitconfig ordering, GHES rewrites and author inheritance"
dir_slugs="$(di_dir_slugs)"
work_line="$(printf '%s\n' "${dir_slugs}" | grep -n '^work$' | cut -d: -f1)"
client_line="$(printf '%s\n' "${dir_slugs}" | grep -n '^client$' | cut -d: -f1)"
assert_eq "1" "$((work_line < client_line ? 1 : 0))" "shorter dir (work) must precede longer nested dir (client)"

rendered="$(di_render_agent_gitconfig)"
assert_contains "${rendered}" $'name = personal-bot[bot]\n\temail = 1001+personal-bot[bot]@users.noreply.github.com' \
  "default agent author rendered"
assert_contains "${rendered}" '[url "https://github.com/"]' "github.com url rewrite"
assert_contains "${rendered}" 'insteadOf = gh:' "gh: shorthand for github.com"
assert_contains "${rendered}" '[url "https://github.corp.example/"]' "ghes url rewrite"
assert_contains "${rendered}" '[credential "https://github.corp.example"]' "ghes credential helper"
assert_contains "${rendered}" '[credential "https://acme.ghe.com"]' "ghe.com credential helper"

# Verify gh: shorthand does NOT appear under the GHES url block
ghes_block="$(printf '%s\n' "${rendered}" | awk '/^\[url "https:\/\/github\.corp\.example\/"\]/{flag=1;next} /^\[/{flag=0} flag')"
assert_not_contains "${ghes_block}" 'insteadOf = gh:' "ghes block must not rewrite gh:"

# Verify includeIf ordering in rendered agent.gitconfig (shortest dir first so longest wins)
inc_work_line="$(printf '%s\n' "${rendered}" | grep -n "gitdir:${HOME}/projects/work/" | head -n 1 | cut -d: -f1)"
inc_client_line="$(printf '%s\n' "${rendered}" | grep -n "gitdir:${HOME}/projects/work/client/" | head -n 1 | cut -d: -f1)"
assert_eq "1" "$((inc_work_line < inc_client_line ? 1 : 0))" "agent.gitconfig emits outer includeIf before nested includeIf"

# Author inheritance: [client] omits agent_name/agent_email and inherits from [personal]
client_author="$(di_render_agent_author client)"
assert_contains "${client_author}" "name = personal-bot[bot]" "client inherits default agent_name"
assert_contains "${client_author}" "email = 1001+personal-bot[bot]@users.noreply.github.com" "client inherits default agent_email"

work_author="$(di_render_agent_author work)"
assert_contains "${work_author}" "name = work-bot[bot]" "work uses own agent_name"
assert_contains "${work_author}" "email = 2002+work-bot[bot]@users.noreply.github.com" "work uses own agent_email"

# The person an agent works for, per tree: the identity's own name and email,
# whether or not the tree has its own bot.
assert_contains "$(di_render_agent_author client)" $'[devbox]\n\tcoauthor = Jane Client <jane@client.example>' \
  "client co-author is its own identity"
assert_contains "$(di_render_agent_author work)" "coauthor = Jane Work <jane@work.example>" "work co-author"
assert_contains "${rendered}" "coauthor = Jane Personal <jane@personal.example>" "default co-author in agent.gitconfig"
assert_contains "${rendered}" '[hook "devbox-coauthor"]' "co-author hook in agent.gitconfig"

# The co-author per claimed owner, after every tree include, as ~/.gitconfig
# orders them: the owner wins over the tree.
agent_files="$(di_agent_gitconfig_names)"
assert_eq "$(di_dir_slugs | sed 's/.*/agent-&.gitconfig/')" "$(grep -v '^agent-org-' <<<"${agent_files}")" \
  "agent files: one per tree, in include order"
assert_eq $'agent-org-work.gitconfig\nagent-org-ghes.gitconfig' "$(tail -n 2 <<<"${agent_files}")" \
  "agent files: then one per identity claiming orgs"
assert_eq $'[devbox]\n\tcoauthor = Jane Work <jane@work.example>' "$(di_render_agent_file agent-org-work.gitconfig)" \
  "an org file holds the co-author alone, never an author"
assert_eq "$(di_render_agent_author client)" "$(di_render_agent_file agent-client.gitconfig)" "a tree file is the tree's author"
assert_contains "${rendered}" $'[includeIf "hasconfig:remote.*.url:git@github.com:AcmeOrg/**"]\n\tpath = agent-org-work.gitconfig' \
  "org include per remote form"
assert_contains "${rendered}" '[includeIf "hasconfig:remote.*.url:https://github.corp.example/corp-team/**"]' \
  "org include on the identity's own host"
last_gitdir="$(printf '%s\n' "${rendered}" | grep -n 'includeIf "gitdir:' | tail -n 1 | cut -d: -f1)"
first_org="$(printf '%s\n' "${rendered}" | grep -n 'includeIf "hasconfig:' | head -n 1 | cut -d: -f1)"
assert_eq "1" "$((last_gitdir < first_org ? 1 : 0))" "org includes come after every tree include"

# The hook itself, through the real git: needs config-based hooks (git >= 2.54).
test_start "agent commits carry the tree identity as Co-authored-by"
git_version="$(git version 2>/dev/null || true)"
if [[ ${git_version} =~ ([0-9]+)\.([0-9]+) ]] &&
  ((BASH_REMATCH[1] > 2 || (BASH_REMATCH[1] == 2 && BASH_REMATCH[2] >= 54))); then
  agent_cfg_dir="${TEST_TMP}/agent-git"
  mkdir -p "${agent_cfg_dir}"
  di_render_agent_gitconfig >"${agent_cfg_dir}/agent.gitconfig"
  for name in $(di_agent_gitconfig_names); do di_render_agent_file "${name}" >"${agent_cfg_dir}/${name}"; done
  agent_git() { GIT_CONFIG_GLOBAL="${agent_cfg_dir}/agent.gitconfig" GIT_CONFIG_NOSYSTEM=1 git "$@"; }
  repo="${HOME}/projects/work/client/app"
  agent_git init -q "${repo}"
  # A repository hook of its own (husky style) must keep running beside ours.
  mkdir -p "${repo}/.husky"
  printf '#!/bin/sh\necho repo-hook >>"%s"\n' "${TEST_TMP}/repo-hook.log" >"${repo}/.husky/prepare-commit-msg"
  chmod +x "${repo}/.husky/prepare-commit-msg"
  agent_git -C "${repo}" config core.hooksPath .husky
  agent_git -C "${repo}" commit -q --allow-empty -m 'feat: one'
  assert_eq $'feat: one\n\nCo-authored-by: Jane Client <jane@client.example>' "$(agent_git -C "${repo}" log -1 --format=%B | sed '/^$/N;/^\n$/D')" \
    "commit carries the nested tree's identity"
  assert_eq "personal-bot[bot]" "$(agent_git -C "${repo}" log -1 --format=%an)" "author stays the bot"
  assert_eq "repo-hook" "$(cat "${TEST_TMP}/repo-hook.log")" "repository hook still ran"
  agent_git -C "${repo}" commit -q --amend --allow-empty --no-edit
  assert_eq "1" "$(agent_git -C "${repo}" log -1 --format=%B | grep -c '^Co-authored-by: Jane Client')" "amend adds no second trailer"

  # A message written in an editor: prepare-commit-msg sees it empty, commit-msg
  # adds the trailer.
  # shellcheck disable=SC2016 # expanded by the shell git runs the editor in
  GIT_EDITOR='f() { printf "feat: edited\n" >"$1"; }; f' agent_git -C "${repo}" commit -q --allow-empty
  assert_eq $'feat: edited\n\nCo-authored-by: Jane Client <jane@client.example>' \
    "$(agent_git -C "${repo}" log -1 --format=%B | sed '/^$/N;/^\n$/D')" "editor message attributed"

  # An empty message still aborts the commit.
  head_before="$(agent_git -C "${repo}" rev-parse HEAD)"
  run agent_git -C "${repo}" commit -q --allow-empty -m ''
  assert_exit_nonzero "${RUN_RC}" "empty message aborts"
  assert_eq "${head_before}" "$(agent_git -C "${repo}" rev-parse HEAD)" "no commit made"

  # Someone else's commit replayed or amended keeps its message: no trailer.
  agent_git -C "${repo}" checkout -q -b theirs
  printf 'theirs\n' >"${repo}/theirs.txt"
  agent_git -C "${repo}" add theirs.txt
  agent_git -C "${repo}" -c user.name=Other -c user.email=other@example.com commit -q -m 'fix: theirs'
  agent_git -C "${repo}" commit -q --amend -m 'fix: theirs, reworded'
  assert_eq "fix: theirs, reworded" "$(agent_git -C "${repo}" log -1 --format=%B | sed '/^$/d')" \
    "amending another author's commit adds nothing"
  agent_git -C "${repo}" checkout -q main
  agent_git -C "${repo}" cherry-pick theirs >/dev/null
  assert_eq "Other|fix: theirs, reworded" "$(agent_git -C "${repo}" log -1 --format='%an|%B' | sed '/^$/d')" \
    "cherry-picking another author's commit adds nothing"
  agent_git -C "${repo}" revert --no-edit HEAD >/dev/null
  assert_not_contains "$(agent_git -C "${repo}" log -1 --format=%B)" "Co-authored-by" "a revert replays, so adds nothing"

  # A merge commit is the agent's own.
  agent_git -C "${repo}" checkout -q -b side
  agent_git -C "${repo}" commit -q --allow-empty -m 'feat: side'
  agent_git -C "${repo}" checkout -q main
  agent_git -C "${repo}" merge -q --no-ff --no-edit side
  assert_contains "$(agent_git -C "${repo}" log -1 --format=%B)" "Co-authored-by: Jane Client <jane@client.example>" \
    "merge commit attributed"

  # A repository an identity's orgs own, cloned into another tree: the owner's
  # identity is the co-author, the tree's bot the author.
  org_repo="${HOME}/projects/acme-app"
  agent_git init -q "${org_repo}"
  agent_git -C "${org_repo}" remote add origin git@github.com:AcmeOrg/app.git
  agent_git -C "${org_repo}" commit -q --allow-empty -m 'feat: org'
  assert_eq "personal-bot[bot]|Co-authored-by: Jane Work <jane@work.example>" \
    "$(agent_git -C "${org_repo}" log -1 --format='%an|%(trailers:key=Co-authored-by)' | sed '/^$/d')" \
    "org-owned clone in the personal tree credits the org's identity"
else
  pass
  printf '  SKIP [%s]: %s has no config-based hooks\n' "${CURRENT_TEST}" "${git_version:-no git}" >&2
fi

# CLI entrypoint smoke check under /bin/bash
test_start "devbox-identities CLI invocation under /bin/bash"
run /bin/bash "${IDENTITIES_BIN}" for "${HOME}/projects/work/client/app"
assert_exit 0 "${RUN_RC}" "CLI for"
assert_eq "client" "${RUN_OUT}" "CLI for returns nested slug"

# -- 5. di_check validation failures ------------------------------------------
check_invalid() {
  local label="$1" expected_err="$2" body="$3"
  test_start "di_check rejects ${label}"
  local cfg="${TEST_TMP}/invalid_${label// /_}.conf"
  printf '%s\n' "${body}" >"${cfg}"
  run env DEVBOX_IDENTITIES_FILE="${cfg}" /bin/bash "${IDENTITIES_BIN}" check
  assert_exit_nonzero "${RUN_RC}" "${label} should fail di_check"
  assert_contains "${RUN_ERR}" "${expected_err}" "${label} error message"
}

check_invalid "missing default" "no identity without a 'dir'" '
[work]
dir = ~/projects/work
name = Jane
email = jane@example.com
agent_name = bot[bot]
agent_email = 1+bot[bot]@users.noreply.github.com
'

check_invalid "duplicate defaults" "2 identities have no 'dir'" '
[personal]
name = Jane
email = jane@example.com
agent_name = bot[bot]
agent_email = 1+bot[bot]@users.noreply.github.com

[other]
name = Jane Two
email = jane2@example.com
agent_name = bot2[bot]
agent_email = 2+bot2[bot]@users.noreply.github.com
'

check_invalid "whitespace in dir" "contains whitespace" '
[personal]
name = Jane
email = jane@example.com
agent_name = bot[bot]
agent_email = 1+bot[bot]@users.noreply.github.com

[work]
dir = ~/my projects/work
name = Jane
email = jane@work.example
'

check_invalid "relative dir" "is not absolute" '
[personal]
name = Jane
email = jane@example.com
agent_name = bot[bot]
agent_email = 1+bot[bot]@users.noreply.github.com

[work]
dir = projects/work
name = Jane
email = jane@work.example
'

check_invalid "invalid slug uppercase" "not a valid slug" '
[Personal]
name = Jane
email = jane@example.com
agent_name = bot[bot]
agent_email = 1+bot[bot]@users.noreply.github.com
'

check_invalid "invalid slug hyphen" "not a valid slug" '
[personal]
name = Jane
email = jane@example.com
agent_name = bot[bot]
agent_email = 1+bot[bot]@users.noreply.github.com

[my-work]
dir = ~/projects/work
name = Jane
email = jane@work.example
'

check_invalid "distinct pubkey missing orgs" "has its own pubkey but no orgs" '
[personal]
name = Jane
email = jane@example.com
pubkey = ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPersonalKey jane@p
agent_name = bot[bot]
agent_email = 1+bot[bot]@users.noreply.github.com

[work]
dir = ~/projects/work
name = Jane Work
email = jane@work.example
pubkey = ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIWorkKey jane@w
'

check_invalid "duplicate orgs case-insensitive" "both claim the org" '
[personal]
name = Jane
email = jane@example.com
orgs = AcmeOrg
agent_name = bot[bot]
agent_email = 1+bot[bot]@users.noreply.github.com

[work]
dir = ~/projects/work
name = Jane Work
email = jane@work.example
orgs = acmeorg
'

check_invalid "missing default agent_email" "has no agent_email" '
[personal]
name = Jane
email = jane@example.com
agent_name = bot[bot]
'

check_invalid "unknown field" "has no field 'bogus'" '
[personal]
name = Jane
email = jane@example.com
agent_name = bot[bot]
agent_email = 1+bot[bot]@users.noreply.github.com
bogus = 123
'

test_start "di_check rejects missing file"
run env DEVBOX_IDENTITIES_FILE="${TEST_TMP}/does-not-exist.conf" /bin/bash "${IDENTITIES_BIN}" check
assert_exit_nonzero "${RUN_RC}" "missing file should fail"
assert_contains "${RUN_ERR}" "is missing" "missing file message"

finish_suite "test_identities.sh"
