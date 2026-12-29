#!/usr/bin/env bash
#
# setup-integration-user.sh - the integration user the AWS Lambdas sign in to
# Salesforce as (docs/INSTALL.md, step 6): find it or create it, and give it
# the Salesforce API Integration permission set licence.
#
#   scripts/setup-integration-user.sh <org alias>
#   INTEGRATION_USER=<username> scripts/setup-integration-user.sh <org alias>
#
# Prints only the username on stdout, so scripts/install.sh can hand it to
# scripts/seed-ssm.sh; everything else goes to stderr. Safe to repeat: a user
# that exists is reused and never changed, and a licence already assigned is
# left alone.
#
# A new user is integration.<org id>@<your username's domain> (usernames are
# unique across every Salesforce org), licence Salesforce Integration,
# profile Salesforce API Only System Integrations. Its email is your own plus
# address (you+integration@...), never your own address, so a password reset
# for it can't be mistaken for yours. scripts/install.sh then gives it the
# Device_Integration permission set.

set -euo pipefail
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ORG="${1:-${SF_TARGET_ORG:-}}"
[ -n "$ORG" ] || die "Name the org: scripts/setup-integration-user.sh <org alias>"
need sf "Install the Salesforce CLI - see docs/INSTALL.md, step 1."
need jq "It reads the CLI's JSON output."

PROFILE='Salesforce API Only System Integrations'
# The same kind of profile under its other name: both are on the Salesforce
# Integration user licence. A scratch org has only this one (local run, Dec 28).
OTHER_PROFILE='Minimum Access - API Only Integrations'
LICENCE='Salesforce API Integration'
# Only for a scratch org that has neither, in this order.
SCRATCH_PROFILES=('Minimum Access - Salesforce' 'Standard User')

# The org is a scratch org this machine's Dev Hub made (sf org list names it).
is_scratch_org() {
  local listed
  listed=$(sf org list --json 2>/dev/null | jq -r --arg a "$ORG" \
    '[.result.scratchOrgs[]? | select(.alias == $a or .username == $a)] | length' 2>/dev/null || echo 0)
  [ "${listed:-0}" != "0" ]
}

query() {   # query <SOQL>: the records as JSON; stops when the org would not answer
  local out
  out=$(sf data query --target-org "$ORG" --json --query "$1" 2>/dev/null) \
    || die "Could not ask $ORG ($1). Is the alias right and are you signed in (sf org display --target-org $ORG)?"
  jq -c '.result.records // []' <<< "$out"
}

{
step "The integration user"
user=""
scratch_profile=""   # set when a scratch org's user is made on another profile
if [ -n "${INTEGRATION_USER:-}" ] && [ "$INTEGRATION_USER" != placeholder ]; then
  user=$(query "SELECT Id, Username FROM User WHERE Username = '$INTEGRATION_USER'" | jq -r '.[0].Username // empty')
  [ -n "$user" ] || warn "$INTEGRATION_USER is not a user in $ORG, so another integration user is found or made."
fi
if [ -z "$user" ]; then
  user=$(query "SELECT Username FROM User WHERE Profile.Name IN ('$PROFILE', '$OTHER_PROFILE') AND IsActive = true AND Username LIKE 'integration%' ORDER BY CreatedDate LIMIT 1" | jq -r '.[0].Username // empty')
fi
if [ -n "$user" ]; then
  echo "  $user"
else
  profile=$(query "SELECT Id FROM Profile WHERE Name = '$PROFILE'" | jq -r '.[0].Id // empty')
  if [ -z "$profile" ]; then
    profile=$(query "SELECT Id FROM Profile WHERE Name = '$OTHER_PROFILE'" | jq -r '.[0].Id // empty')
    if [ -n "$profile" ]; then echo "  profile $OTHER_PROFILE ($ORG has no '$PROFILE')"; fi
  fi
  made_with="licence Salesforce Integration"
  if [ -z "$profile" ] && is_scratch_org; then
    # A scratch org from a Developer Edition Dev Hub has no Salesforce
    # Integration licence, so no such profile (install test, Dec 27). The
    # install test's user then takes a profile every scratch org has; nothing
    # signs in as it there.
    for fallback in "${SCRATCH_PROFILES[@]}"; do
      profile=$(query "SELECT Id FROM Profile WHERE Name = '$fallback'" | jq -r '.[0].Id // empty')
      if [ -n "$profile" ]; then
        warn "$ORG is a scratch org without an API-only integration profile, so the integration user gets the profile '$fallback'."
        made_with="profile $fallback"
        scratch_profile="$fallback"
        break
      fi
    done
  fi
  [ -n "$profile" ] || die "$ORG has no '$PROFILE' or '$OTHER_PROFILE' profile. Make the integration user in Setup instead (docs/INSTALL.md, step 6)."
  display=$(sf org display --target-org "$ORG" --json 2>/dev/null) || die "Could not read $ORG: run sf org login web --alias $ORG."
  me=$(jq -r '.result.username // empty' <<< "$display")
  org_id=$(jq -r '.result.id // empty' <<< "$display")
  [ -n "$me" ] && [ -n "$org_id" ] || die "Could not read your username and the org Id from $ORG."
  mine=$(query "SELECT Email, TimeZoneSidKey, LocaleSidKey, EmailEncodingKey, LanguageLocaleKey FROM User WHERE Username = '$me'")
  v() { jq -r ".[0].$1" <<< "$mine"; }
  email=$(v Email)
  case "$email" in
    *+*@*) ;;   # already a plus address: keep it
    *@*) email="${email%%@*}+integration@${email#*@}" ;;
    *) die "Your user in $ORG has no email address to make the integration user's from." ;;
  esac
  user="integration.$(tr '[:upper:]' '[:lower:]' <<< "${org_id:0:15}")@${me#*@}"
  sf data create record --target-org "$ORG" --sobject User --values \
    "Username='$user' LastName='Integration' Alias='integ' Email='$email' ProfileId='$profile' TimeZoneSidKey='$(v TimeZoneSidKey)' LocaleSidKey='$(v LocaleSidKey)' EmailEncodingKey='$(v EmailEncodingKey)' LanguageLocaleKey='$(v LanguageLocaleKey)'" > /dev/null
  echo "  created $user ($made_with, email $email)"
fi

licence=$(query "SELECT Id FROM PermissionSetLicense WHERE MasterLabel = '$LICENCE'" | jq -r '.[0].Id // empty')
if [ -n "$scratch_profile" ]; then
  # The licence goes only with the Salesforce Integration user licence, which
  # this scratch org's user does not have (install test, Dec 28).
  echo "  no $LICENCE: it goes with the Salesforce Integration user licence, and this scratch org's user is on '$scratch_profile'"
elif [ -z "$licence" ]; then
  warn "$ORG has no '$LICENCE' permission set licence, so $user did not get it. Assign it on the user's page in Setup (docs/INSTALL.md, step 6)."
else
  user_id=$(query "SELECT Id FROM User WHERE Username = '$user'" | jq -r '.[0].Id')
  if [ "$(query "SELECT Id FROM PermissionSetLicenseAssign WHERE AssigneeId = '$user_id' AND PermissionSetLicenseId = '$licence'" | jq length)" != "0" ]; then
    echo "  already holds $LICENCE"
  else
    sf data create record --target-org "$ORG" --sobject PermissionSetLicenseAssign \
      --values "AssigneeId='$user_id' PermissionSetLicenseId='$licence'" > /dev/null
    echo "  $LICENCE"
  fi
fi
endstep
} >&2

printf '%s\n' "$user"
