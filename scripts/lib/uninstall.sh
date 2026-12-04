# shellcheck shell=bash
#
# uninstall.sh - the guards and the confirmation scripts/uninstall*.sh share.
# Sourced after lib/common.sh, never run on its own.
#
# An uninstall deletes, so it is stricter than a deploy:
#   - never Prod, not even with ALLOW_LOCAL_PROD=yes: a Prod environment holds
#     real readings and real people's logins, and taking it down is a planned
#     job done by hand, not a script run;
#   - never in CI: a pipeline has no person to read the plan and say yes;
#   - nothing is deleted before the plan is shown and a person types the
#     exact phrase, or a parent script that already asked passes --yes.

# uninstall_guard <env>: stops for Prod and for CI.
uninstall_guard() {
  if in_ci; then
    die "The uninstall never runs in CI: it deletes, so a person reads the plan and confirms it."
  fi
  if [ "$1" = "Prod" ]; then
    die "The uninstall never removes Prod: it holds real readings and real logins. Take Prod down by hand, one planned step at a time (docs/INSTALL-GUIDE.md, Uninstall)."
  fi
}

# uninstall_args <args...>: reads --plan and --yes into UNINSTALL_MODE
# (plan|ask|yes).
UNINSTALL_MODE=ask
uninstall_args() {
  local a
  for a in "$@"; do
    case "$a" in
      --plan) UNINSTALL_MODE=plan ;;
      --yes) UNINSTALL_MODE=yes ;;
      *) die "Unknown option '$a'. Options: --plan (show what would go, delete nothing), --yes (skip the question; only for a script that already asked)." ;;
    esac
  done
}

# confirm_uninstall <env>: asks for the exact phrase. --yes skips the question;
# without a terminal to ask on, and without --yes, it stops.
confirm_uninstall() {
  local phrase="uninstall $1" answer
  [ "$UNINSTALL_MODE" = yes ] && return 0
  [ -t 0 ] || die "Nothing was deleted: there is no terminal to confirm on. Run this in your own terminal, read the plan above, and type the phrase it asks for."
  printf '\n\033[1mEverything listed above will be deleted. This cannot be undone.\033[0m\n'
  read -rp "Type '$phrase' to go ahead, anything else to stop: " answer
  [ "$answer" = "$phrase" ] || die "Nothing was deleted (you typed '${answer}', not '$phrase')."
}

# words: one name per line, without the CLI's "None" and empty lines.
words() { tr '\t ' '\n\n' | sed -e '/^$/d' -e '/^None$/d'; }

# retry <command...>: AWS completes some detaches a few seconds after it says
# so, and a delete straight after can be refused while it settles.
retry() {
  local n=1 tries="${UNINSTALL_TRIES:-6}" pause="${UNINSTALL_RETRY_SECONDS:-5}"
  until "$@"; do
    [ "$n" -lt "$tries" ] || return 1
    n=$((n + 1))
    sleep "$pause"
  done
}
