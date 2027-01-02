#!/usr/bin/env bash
#
# setup-portal-agent.sh - the patient portal agent's user and agent, in one
# run: create the Einstein Agent user when the org has none, give it its
# permission sets, publish and activate Patient_Portal_Agent on a first
# install, and deploy its Omni-Channel routing flow.
#
#   scripts/setup-portal-agent.sh <org alias>
#   PORTAL_AGENT_USER=<username> scripts/setup-portal-agent.sh <org alias>
#
# scripts/install.sh runs it after the deploy. It is safe to repeat: an
# existing agent user is reused, a set already held is left alone, and an
# agent that already has an active version is not published again (a publish
# replaces it with the repo's copy and drops actions added in Agentforce
# Builder), unless REPUBLISH_PORTAL_AGENT=yes.
#
# The user's username is made from the org Id, because usernames are unique
# across every Salesforce org: portal-agent.<org id>@<your username's domain>.
# Its email is yours, so nothing is sent anywhere new.

set -euo pipefail
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ORG="${1:-${SF_TARGET_ORG:-}}"
[ -n "$ORG" ] || die "Name the org: scripts/setup-portal-agent.sh <org alias>"
need sf "Install the Salesforce CLI - see docs/INSTALL.md, step 1."
need jq "It reads the CLI's JSON output."
cd "$REPO_ROOT"
scripts="$REPO_ROOT/scripts"

query() {   # query <SOQL>: the records as JSON, [] when the query fails
  sf data query --target-org "$ORG" --json --query "$1" 2>/dev/null | jq -c '.result.records // []' 2>/dev/null || echo '[]'
}

step "The portal agent's user"
user="${PORTAL_AGENT_USER:-}"
if [ -z "$user" ]; then
  user=$(query "SELECT Username FROM User WHERE Profile.Name = 'Einstein Agent User' AND IsActive = true ORDER BY CreatedDate LIMIT 1" | jq -r '.[0].Username // empty')
fi
if [ -n "$user" ]; then
  echo "  $user"
else
  profile=$(query "SELECT Id FROM Profile WHERE Name = 'Einstein Agent User'" | jq -r '.[0].Id // empty')
  if [ -z "$profile" ]; then
    warn "The org has no Einstein Agent User profile, so no agent user was made: turn on Agentforce (docs/INSTALL.md, step 3) and run this script again."
    exit 0
  fi
  me=$(sf org display --target-org "$ORG" --json 2>/dev/null | jq -r '.result.username // empty')
  [ -n "$me" ] || die "Could not read your username from $ORG: run sf org login web --alias $ORG."
  mine=$(query "SELECT Email, TimeZoneSidKey, LocaleSidKey, EmailEncodingKey, LanguageLocaleKey FROM User WHERE Username = '$me'")
  org_id=$(sf org display --target-org "$ORG" --json 2>/dev/null | jq -r '.result.id // empty')
  [ -n "$org_id" ] || die "Could not read the org Id of $ORG."
  user="portal-agent.$(tr '[:upper:]' '[:lower:]' <<< "${org_id:0:15}")@${me#*@}"
  v() { jq -r ".[0].$1" <<< "$mine"; }
  sf data create record --target-org "$ORG" --sobject User --values \
    "Username='$user' FirstName='Patient Portal' LastName='Agent' Alias='portagt' Email='$(v Email)' ProfileId='$profile' TimeZoneSidKey='$(v TimeZoneSidKey)' LocaleSidKey='$(v LocaleSidKey)' EmailEncodingKey='$(v EmailEncodingKey)' LanguageLocaleKey='$(v LanguageLocaleKey)'" > /dev/null
  echo "  created $user (licence Einstein Agent)"
fi
endstep

step "Its permission sets"
for set in AgentforceServiceAgentBase AgentforceServiceAgentUser EinsteinGPTPromptTemplateUser Patient_Portal_Agent AWS_IoT_Relay_Callers; do
  if [ "$(query "SELECT Id FROM PermissionSet WHERE Name = '$set'" | jq length)" = "0" ]; then
    warn "The org has no $set yet, so $user did not get it. Run this script again once it exists (AWS_IoT_Relay_Callers comes from scripts/install.sh)."
  elif [ "$(query "SELECT Id FROM PermissionSetAssignment WHERE PermissionSet.Name = '$set' AND Assignee.Username = '$user'" | jq length)" != "0" ]; then
    echo "  already holds $set"
  else
    sf org assign permset --name "$set" --on-behalf-of "$user" --target-org "$ORG" > /dev/null
    echo "  $set"
  fi
done
endstep

# Only an answer of exactly 0 active versions counts as a first install: when
# the org would not say, leaving the agent alone is the choice that loses nothing.
if bots=$(sf data query --target-org "$ORG" --json \
    --query "SELECT Id FROM BotVersion WHERE BotDefinition.DeveloperName = 'Patient_Portal_Agent' AND Status = 'Active'" 2>/dev/null); then
  active=$(jq -r '.result.totalSize // "unknown"' <<< "$bots" 2>/dev/null || echo unknown)
else
  active=unknown
fi
if [ "$active" = "unknown" ] && [ "${REPUBLISH_PORTAL_AGENT:-}" != "yes" ]; then
  warn "Could not tell whether Patient_Portal_Agent already runs in $ORG (is Agentforce on? docs/INSTALL.md, step 3), so it was not published. On a first install, run again with REPUBLISH_PORTAL_AGENT=yes."
  exit 0
elif [ "$active" = "0" ] || [ "${REPUBLISH_PORTAL_AGENT:-}" = "yes" ]; then
  PORTAL_AGENT_USER="$user" "$scripts/publish-portal-agent.sh" "$ORG"
  step "Activate Patient_Portal_Agent"
  # Name the version: once the agent has more than one, the CLI asks which,
  # and a script has no terminal to answer on (scratch org rerun, Dec 28).
  newest=$(sf data query --target-org "$ORG" --json \
    --query "SELECT VersionNumber FROM BotVersion WHERE BotDefinition.DeveloperName = 'Patient_Portal_Agent' ORDER BY VersionNumber DESC LIMIT 1" 2>/dev/null \
    | jq -r '.result.records[0].VersionNumber // empty' 2>/dev/null || true)
  [[ "$newest" =~ ^[0-9]+$ ]] || die "Could not read the newest version of Patient_Portal_Agent in $ORG, so it was not activated. Activate it in Setup > Agentforce Agents, or run this again."
  sf agent activate --api-name Patient_Portal_Agent --version "$newest" --target-org "$ORG"
  endstep
else
  note "Patient_Portal_Agent already has an active version, so it was not published again. To replace it with the repo's copy, run again with REPUBLISH_PORTAL_AGENT=yes."
fi

"$scripts/deploy-portal-routing.sh" "$ORG"
