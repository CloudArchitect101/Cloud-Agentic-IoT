#!/usr/bin/env bash
#
# assign-data-cloud-user.sh - give people Salesforce's standard Data Cloud
# User permission set, which the Patient Care Agent's Get Device History needs
# (it queries Data Cloud as the person asking: docs/DATA-CLOUD.md, "How the
# agent reads it").
#
#   scripts/assign-data-cloud-user.sh <org alias>                  you
#   scripts/assign-data-cloud-user.sh <org alias> <username> ...   those users
#
# Data Cloud makes the set when its instance is set up (docs/INSTALL.md, step
# 9.1, Get Started), not before. So on a new org this says so and stops
# without failing; scripts/install.sh runs it every time, and
# scripts/data-cloud-insights.sh (step 12c, the first script after Data Cloud
# is set up) runs it again, so nobody runs it by hand. Safe to repeat: a set or licence someone
# already holds is left alone.
#
# The set is found by its label, "Data Cloud User", because that is what Setup
# shows and what the docs name. When the set needs a permission set licence
# that the person lacks, the licence is assigned first, as Setup does when
# you assign the set there.

set -euo pipefail
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ORG="${1:-${SF_TARGET_ORG:-}}"
[ -n "$ORG" ] || die "Name the org: scripts/assign-data-cloud-user.sh <org alias> [username ...]"
shift || true
need sf "Install the Salesforce CLI - see docs/INSTALL.md, step 1."
need jq "It reads the CLI's JSON output."
LABEL="Data Cloud User"

query() {   # query <SOQL>: the records as JSON, [] when the query fails
  sf data query --target-org "$ORG" --json --query "$1" 2>/dev/null | jq -c '.result.records // []' 2>/dev/null || echo '[]'
}

step "$LABEL permission set"
set_row=$(query "SELECT Name, LicenseId FROM PermissionSet WHERE Label = '$LABEL' AND IsOwnedByProfile = false ORDER BY NamespacePrefix NULLS FIRST LIMIT 1")
set_name=$(jq -r '.[0].Name // empty' <<< "$set_row")
if [ -z "$set_name" ]; then
  note "$ORG has no $LABEL permission set yet: Data Cloud makes it when its instance is set up. Once Data Cloud Setup Home shows every step done (docs/INSTALL.md, step 9.1), run: scripts/assign-data-cloud-user.sh $ORG"
  endstep
  exit 0
fi
echo "  $LABEL is $set_name"

# Its licence, when it needs one: a PermissionSetLicense Id starts with 0PL.
licence=""
license_id=$(jq -r '.[0].LicenseId // empty' <<< "$set_row")
case "$license_id" in
  0PL*) licence=$(query "SELECT DeveloperName FROM PermissionSetLicense WHERE Id = '$license_id'" | jq -r '.[0].DeveloperName // empty') ;;
esac

users=("$@")
if [ "${#users[@]}" -eq 0 ]; then
  me=$(sf org display --target-org "$ORG" --json 2>/dev/null | jq -r '.result.username // empty')
  [ -n "$me" ] || die "Could not read your username from $ORG: run sf org login web --alias $ORG."
  users=("$me")
fi

failed=0
for user in "${users[@]}"; do
  case "$user" in *"'"*|*" "*|"") warn "Skipped '$user': not a username."; failed=1; continue ;; esac
  if [ -n "$licence" ] && [ "$(query "SELECT Id FROM PermissionSetLicenseAssign WHERE PermissionSetLicense.DeveloperName = '$licence' AND Assignee.Username = '$user'" | jq length)" = "0" ]; then
    if out=$(sf org assign permsetlicense --name "$licence" --on-behalf-of "$user" --target-org "$ORG" 2>&1); then
      echo "  $user now holds the $licence licence"
    else
      printf '%s\n' "$out" >&2
      warn "Could not give $user the $licence licence $LABEL needs (none left? Setup -> Company Information -> Permission Set Licenses)."
      failed=1
      continue
    fi
  fi
  if [ "$(query "SELECT Id FROM PermissionSetAssignment WHERE PermissionSet.Name = '$set_name' AND Assignee.Username = '$user'" | jq length)" != "0" ]; then
    echo "  $user already holds $LABEL"
  elif out=$(sf org assign permset --name "$set_name" --on-behalf-of "$user" --target-org "$ORG" 2>&1); then
    echo "  $user now holds $LABEL"
  else
    printf '%s\n' "$out" >&2
    warn "Could not give $user $LABEL."
    failed=1
  fi
done
endstep
exit "$failed"
