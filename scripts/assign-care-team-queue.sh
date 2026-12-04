#!/usr/bin/env bash
#
# assign-care-team-queue.sh - make a user a member of Care_Team_Queue, the
# Case queue the temperature alert rule, the agent's escalations and the
# portal's nurse requests go to (docs/INSTALL-GUIDE.md, step 6).
#
#   scripts/assign-care-team-queue.sh <org alias>              you: the user the alias signs in as
#   scripts/assign-care-team-queue.sh <org alias> <username>   another user of that org
#
# The queue ships as metadata, but who is on it is data (GroupMember records),
# so the deploy cannot bring it. scripts/install.sh runs this on every run,
# after every deploy that touches the queue, and gives the queue the user it
# deploys as. The queue's metadata names no members, so a later deploy leaves
# them as they are. Safe to repeat: a user already on the queue is left alone.
# On an org without the queue yet it says so and stops without failing.
#
# By hand: Setup -> Queues -> Care Team Queue -> Edit -> Queue Members.

set -euo pipefail
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ORG="${1:-${SF_TARGET_ORG:-}}"
[ -n "$ORG" ] || die "Name the org: scripts/assign-care-team-queue.sh <org alias> [username]"
WHO="${2:-}"
case "$WHO" in
  *[!A-Za-z0-9._@+-]*) die "'$WHO' is not a Salesforce username." ;;
esac
need sf "Install the Salesforce CLI - see docs/INSTALL.md, step 1."
need jq "It reads the CLI's JSON output."
QUEUE=Care_Team_Queue

query() {   # query <SOQL>: the records as JSON, [] when the query fails
  sf data query --target-org "$ORG" --json --query "$1" 2>/dev/null | jq -c '.result.records // []' 2>/dev/null || echo '[]'
}
first() {   # first <field> <records JSON>: that field of the first record, or nothing
  jq -r --arg f "$1" '.[0][$f] // empty' <<< "$2"
}

step "$QUEUE members"
if [ -z "$WHO" ]; then
  WHO=$(sf org display --target-org "$ORG" --json 2>/dev/null | jq -r '.result.username // empty' 2>/dev/null || true)
  [ -n "$WHO" ] || die "Could not read your username from $ORG. Is the alias right and are you signed in (sf org login web --alias $ORG)?"
fi

queue_id=$(first Id "$(query "SELECT Id FROM Group WHERE Type = 'Queue' AND DeveloperName = '$QUEUE'")")
if [ -z "$queue_id" ]; then
  note "$ORG has no $QUEUE yet: it comes with the Salesforce deploy (docs/INSTALL.md, step 6). Then run: scripts/assign-care-team-queue.sh $ORG"
  endstep
  exit 0
fi

user_id=$(first Id "$(query "SELECT Id FROM User WHERE Username = '$WHO' AND IsActive = true")")
if [ -z "$user_id" ]; then
  warn "$ORG has no active user $WHO, so the queue was not changed."
  endstep
  exit 1
fi

if [ "$(query "SELECT Id FROM GroupMember WHERE GroupId = '$queue_id' AND UserOrGroupId = '$user_id'" | jq length)" != "0" ]; then
  echo "  $WHO is already on $QUEUE"
elif out=$(sf data create record --target-org "$ORG" --sobject GroupMember \
             --values "GroupId=$queue_id UserOrGroupId=$user_id" 2>&1); then
  echo "  $WHO is now on $QUEUE: the temperature alert Cases reach them"
else
  printf '%s\n' "$out" >&2
  warn "Could not add $WHO to $QUEUE. By hand: Setup -> Queues -> Care Team Queue -> Edit -> Queue Members."
  endstep
  exit 1
fi
endstep
