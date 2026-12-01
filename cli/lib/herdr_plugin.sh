# The herdr plugin that puts `wt herdr` on keybindings (home/.local/libexec/herdr-worktrunk):
# both installers link it in place, and its own `worktrunk.sh status` says where the
# registration stands, so the doctors read the state the same way the link step does.

# Reports state word $1 (from `worktrunk.sh status`, or not-installed when it is missing); $2 is the
# command that fixes it.
# Disabled or registered from another directory is your choice, not drift.
herdr_plugin_report() {
  case $1 in
  enabled) log_success 'herdr plugin devbox.worktrunk linked and current (wt herdr keybindings)' ;;
  disabled) log_info 'herdr plugin devbox.worktrunk linked but disabled (herdr plugin enable devbox.worktrunk)' ;;
  elsewhere) log_info 'herdr plugin devbox.worktrunk is registered from another directory - a development link?' ;;
  no-herdr) log_info 'herdr is not installed - the devbox.worktrunk plugin is not linked' ;;
  not-installed) fail "the devbox.worktrunk herdr plugin is not installed - run $2" ;;
  unlinked) fail "herdr plugin devbox.worktrunk is not linked - run $2" ;;
  stale) fail "herdr plugin devbox.worktrunk is linked with an older manifest - run $2" ;;
  *) fail "could not read the state of herdr plugin devbox.worktrunk (${1:-no answer}) - run $2" ;;
  esac
}
