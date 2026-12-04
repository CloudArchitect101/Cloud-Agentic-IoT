# shellcheck shell=bash
#
# uninstall.sh - the guards and the confirmation scripts/uninstall*.sh share.
# Sourced after lib/common.sh, never run on its own.
#
# An uninstall deletes, so it is stricter than a deploy:
#   - never Prod, not even with ALLOW_LOCAL_PROD=yes: a Prod environment holds
#     real readings and real people's logins, and taking it down is a planned
#     job done by hand, not a script run;
#   - never in CI, with one exception: a pipeline has no person to read the
#     plan and say yes. The exception is the install test (environment Test,
#     .github/workflows/install-test.yml): its AWS account exists only to be
#     installed and emptied again and is labelled Test, and its org is a
#     scratch org the same run created, so there is nothing a person could
#     lose. uninstall-aws.sh still refuses an account not labelled Test, and
#     uninstall-salesforce.sh an org that is not a scratch org;
#   - nothing is deleted before the plan is shown and a person types the
#     exact phrase, or a parent script that already asked passes --yes.

# uninstall_guard <env>: stops for Prod, and for CI unless it is the install test.
uninstall_guard() {
  if in_ci && [ "$1" != "Test" ]; then
    die "The uninstall never runs in CI, except for the install test (Test): it deletes, so a person reads the plan and confirms it."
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

# require_scratch_org_in_ci <org alias>: in CI the org must be a scratch org
# this runner's Dev Hub created (sf org list names it under scratchOrgs), so
# the install test can never empty an org somebody works in.
require_scratch_org_in_ci() {
  in_ci || return 0
  local listed
  listed=$(sf org list --json 2>/dev/null | jq -r --arg a "$1" \
    '[.result.scratchOrgs[]? | select(.alias == $a or .username == $a)] | length' 2>/dev/null || echo 0)
  [ "${listed:-0}" != "0" ] || die "In CI the uninstall only empties a scratch org, and $1 is not one. Nothing was deleted."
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
