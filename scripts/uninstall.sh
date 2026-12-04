#!/usr/bin/env bash
#
# uninstall.sh - remove everything scripts/install.sh made, and the data the
# project kept since, from one environment's Salesforce org and AWS account,
# both sides at once:
#
#   export AWS_PROFILE=test-cloud-agentic-iot SF_TARGET_ORG=test-cloud-agentic-iot
#   scripts/uninstall.sh Dev           # show the plan, ask, then remove
#   scripts/uninstall.sh Dev --plan    # only show what would go
#
# 1. Reads both sides' plans at once (scripts/uninstall-salesforce.sh and
#    scripts/uninstall-aws.sh with --plan, which delete nothing) and shows
#    them. The Salesforce plan also checks that the org is the one the AWS
#    account pairs with, so a stale alias or profile cannot point the two
#    sides at different environments; either plan failing stops everything.
# 2. Asks once: type "uninstall <env>".
# 3. Runs both sides at the same time, each line marked [salesforce] or [aws]
#    as it happens. Neither side waits for the other: no step on one side
#    needs the other gone first. Each side's full log stays in a file named
#    at the end.
#
# Safe to run again: each side looks for what is still there. A side that
# failed partway is finished by a second run, and the other side's second run
# finds nothing more to do. Never Prod, never in CI except the install test
# (Test, scripts/lib/uninstall.sh). To clear only one side,
# run that side's script on its own.
#
# Afterwards, scripts/install.sh Dev reinstalls from the start: it makes the
# integration user, the org pairing, the stacks and the agents again.

set -euo pipefail
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
# shellcheck source=lib/uninstall.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/uninstall.sh"

ENV="${1:-}"
check_environment "$ENV"
uninstall_guard "$ENV"
shift
uninstall_args "$@"
need aws "Install the AWS CLI v2 - see docs/INSTALL.md, step 1."
need sf "Install the Salesforce CLI - see docs/INSTALL.md, step 1."
need jq "It reads the CLI's JSON output."
cd "$REPO_ROOT"
ORG=$(install_org "$ENV")
export SF_TARGET_ORG="$ORG"
scripts="$REPO_ROOT/scripts"

logs=$(mktemp -d "${TMPDIR:-/tmp}/cloud-agentic-iot-uninstall.XXXXXX")
: > "$logs/salesforce.log"; : > "$logs/aws.log"

# side <name> <script> <args...>: runs one side into $logs/<name>.log, its
# exit status into $logs/<name>.status. LIVE=yes also prints each line as it
# comes, marked with the side's name.
side() {
  local name="$1" line; shift
  (
    set +e
    "$@" < /dev/null 2>&1 | while IFS= read -r line; do
      printf '%s\n' "$line" >> "$logs/$name.log"
      if [ "${LIVE:-}" = yes ]; then printf '[%s] %s\n' "$name" "$line"; fi
    done
    echo "${PIPESTATUS[0]}" > "$logs/$name.status"
  )
}
show() {   # show <name>: the side's log, every line marked
  sed "s/^/[$1] /" "$logs/$1.log"
}

# ---------------------------------------------------------------- plans
side salesforce "$scripts/uninstall-salesforce.sh" "$ENV" --plan &
sf_pid=$!
side aws "$scripts/uninstall-aws.sh" "$ENV" --plan &
aws_pid=$!
wait "$sf_pid" "$aws_pid" || true
show salesforce
show aws
planned=ok
for name in salesforce aws; do
  [ "$(cat "$logs/$name.status")" = 0 ] || planned=failed
done
[ "$planned" = ok ] || die "A plan above stopped with an error, so nothing was deleted. Fix what it names and run this again."

[ "$UNINSTALL_MODE" = plan ] && exit 0
confirm_uninstall "$ENV"

# --------------------------------------------------------------- remove
step "Removing $ENV: Salesforce and AWS at the same time"
started=$(date +%s)
LIVE=yes side salesforce "$scripts/uninstall-salesforce.sh" "$ENV" --yes &
sf_pid=$!
LIVE=yes side aws "$scripts/uninstall-aws.sh" "$ENV" --yes &
aws_pid=$!
wait "$sf_pid" "$aws_pid" || true
endstep

failed=""
for name in salesforce aws; do
  [ "$(cat "$logs/$name.status")" = 0 ] || failed="$failed $name"
done
echo "Took $(( $(date +%s) - started )) s. Full logs: $logs/salesforce.log and $logs/aws.log"
[ -z "$failed" ] || die "Not finished on:$failed. Fix what the lines above name, then run scripts/uninstall.sh $ENV again: it picks up what is left."
note "$ENV is uninstalled from org $ORG and AWS account $(aws sts get-caller-identity --query Account --output text 2>/dev/null || echo '?'). To start over: scripts/install.sh $ENV"
