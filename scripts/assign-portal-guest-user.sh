#!/usr/bin/env bash
#
# assign-portal-guest-user.sh - give the patient portal site's guest user the
# Patient_Portal_Guest_Api permission set, so the React sign-in pages can call
# their Apex before a patient is signed in (docs/INSTALL-GUIDE.md, step 10, what step 6 already did).
#
#   scripts/assign-portal-guest-user.sh <org alias>            the patientPortal site
#   scripts/assign-portal-guest-user.sh <org alias> <site>     another site, by its API name
#
# Salesforce makes one guest user per site, when the site is created, so its
# username differs in every org. This finds it from the site (Site.GuestUserId),
# or else by the name Salesforce gives it, "<site> Site Guest User".
# scripts/install.sh runs it on every run, after the deploy that makes the
# site. On an org without the site yet it says so and stops without failing.
# Safe to repeat: a guest user that already holds the set is left alone.
#
# The new Experience Builder has no Administration -> Pages -> Public Access
# path, so the manual way is Setup -> Users -> "<site> Site Guest User" ->
# Permission Set Assignments (docs/TROUBLESHOOTING.md, Dec 2).

set -euo pipefail
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ORG="${1:-${SF_TARGET_ORG:-}}"
[ -n "$ORG" ] || die "Name the org: scripts/assign-portal-guest-user.sh <org alias> [site]"
SITE="${2:-patientPortal}"
case "$SITE" in
  *[!A-Za-z0-9_]*) die "'$SITE' is not a site API name (letters, digits and _ only)." ;;
esac
need sf "Install the Salesforce CLI - see docs/INSTALL.md, step 1."
need jq "It reads the CLI's JSON output."
SET=Patient_Portal_Guest_Api

query() {   # query <SOQL>: the records as JSON, [] when the query fails
  sf data query --target-org "$ORG" --json --query "$1" 2>/dev/null | jq -c '.result.records // []' 2>/dev/null || echo '[]'
}
first() {   # first <field> <records JSON>: that field of the first record, or nothing
  jq -r --arg f "$1" '.[0][$f] // empty' <<< "$2"
}

step "The $SITE site's guest user"
set_id=$(first Id "$(query "SELECT Id FROM PermissionSet WHERE Name = '$SET'")")
if [ -z "$set_id" ]; then
  warn "$ORG has no $SET permission set: it comes with the Salesforce deploy. Run scripts/install.sh Dev (docs/INSTALL.md, step 6), then: scripts/assign-portal-guest-user.sh $ORG"
  endstep
  exit 1
fi

guest_id=$(first GuestUserId "$(query "SELECT GuestUserId FROM Site WHERE Name = '$SITE'")")
if [ -z "$guest_id" ]; then
  guest_id=$(first Id "$(query "SELECT Id FROM User WHERE UserType = 'Guest' AND Name = '$SITE Site Guest User' LIMIT 1")")
fi
if [ -z "$guest_id" ]; then
  note "$ORG has no $SITE site with a guest user yet: the Salesforce deploy makes it, once Digital Experiences is on (docs/INSTALL.md, step 3). Then run: scripts/assign-portal-guest-user.sh $ORG"
  endstep
  exit 0
fi
guest=$(first Username "$(query "SELECT Username FROM User WHERE Id = '$guest_id'")")
echo "  the guest user is ${guest:-$guest_id}"

if [ "$(query "SELECT Id FROM PermissionSetAssignment WHERE PermissionSetId = '$set_id' AND AssigneeId = '$guest_id'" | jq length)" != "0" ]; then
  echo "  it already holds $SET"
elif out=$(sf data create record --target-org "$ORG" --sobject PermissionSetAssignment \
             --values "AssigneeId=$guest_id PermissionSetId=$set_id" 2>&1); then
  echo "  it now holds $SET"
else
  printf '%s\n' "$out" >&2
  warn "Could not give the guest user $SET. By hand: Setup -> Users -> '$SITE Site Guest User' -> Permission Set Assignments -> Edit Assignments."
  endstep
  exit 1
fi
endstep
