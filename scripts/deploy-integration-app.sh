#!/usr/bin/env bash
#
# deploy-integration-app.sh - the Integration External Client App the AWS
# Lambdas sign in through (docs/INSTALL.md, step 6), from
# salesforce-templates/integration-app/.
#
#   scripts/deploy-integration-app.sh <org alias> [--dry-run]
#
# 1. The app and its OAuth settings (scopes api, refresh_token), when the org
#    has no app named Cloud_Agentic_IoT_Integration. An app that exists, made
#    here or in Setup, is never redeployed, so the JWT certificate added to it
#    by hand stays.
# 2. Its policy (only holders of Device_Integration, pre-authorized), once the
#    org has that permission set: on a new org that is after the first
#    Salesforce deploy, so scripts/install.sh runs this again.
#
# The app's contact email (Salesforce refuses the app without one) is the
# email of the user the CLI deploys as, read from the org, so nobody types it.
#
# The JWT certificate, callback URL and consumer key are left to Setup: see
# salesforce-templates/integration-app/README.md for why.

set -euo pipefail
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ORG="${1:-${SF_TARGET_ORG:-}}"
[ -n "$ORG" ] || die "Name the org: scripts/deploy-integration-app.sh <org alias> [--dry-run]"
DRY=""
[ "${2:-}" = "--dry-run" ] && DRY="--dry-run"
need sf "Install the Salesforce CLI - see docs/INSTALL.md, step 1."
need jq "It reads the CLI's JSON output."
cd "$REPO_ROOT"

APP=Cloud_Agentic_IoT_Integration
SRC=salesforce-templates/integration-app

apps=$(sf org list metadata --metadata-type ExternalClientApplication --target-org "$ORG" --json 2>/dev/null) \
  || die "Could not ask $ORG which External Client Apps it has, so nothing was deployed. Is the alias right and are you signed in (sf org display --target-org $ORG)?"
if jq -e --arg app "$APP" '[.result // [] | if type == "array" then .[] else . end | .fullName] | index($app)' <<< "$apps" > /dev/null; then
  has_app=true
else
  has_app=false
fi
sets=$(sf data query --target-org "$ORG" --json \
  --query "SELECT Id FROM PermissionSet WHERE Name = 'Device_Integration'" 2>/dev/null | jq -r '.result.totalSize // 0' 2>/dev/null || echo 0)

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
members=""
if [ "$has_app" = false ]; then
  mkdir -p "$work/externalClientApps" "$work/extlClntAppOauthSettings"
  # The email comes from the org's User record: `sf org display user` leaves it
  # out on some CLI versions, so it isn't used.
  me=$(sf org display --target-org "$ORG" --json 2>/dev/null | jq -r '.result.username // empty' 2>/dev/null || true)
  email=""
  if [ -n "$me" ]; then
    email=$(sf data query --target-org "$ORG" --json \
      --query "SELECT Email FROM User WHERE Username = '${me//\'/}'" 2>/dev/null \
      | jq -r '.result.records[0].Email // empty' 2>/dev/null || true)
  fi
  [[ "$email" =~ ^[^@[:space:]\<\>\&\|]+@[^@[:space:]\<\>\&\|]+\.[^@[:space:]\<\>\&\|]+$ ]] \
    || die "Could not read a valid email for ${me:-the user $ORG deploys as} (its User record in $ORG), and Salesforce needs one as the app's contact email. Set an email on that user in Setup, then run this again."
  eca=$(<"$SRC/externalClientApps/$APP.eca")
  printf '%s\n' "${eca/<description>/<contactEmail>$email</contactEmail>
    <description>}" > "$work/externalClientApps/$APP.eca"
  cp "$SRC/extlClntAppOauthSettings/${APP}_oauth.ecaOauth" "$work/extlClntAppOauthSettings/"
  members+="    <types><members>$APP</members><name>ExternalClientApplication</name></types>
    <types><members>${APP}_oauth</members><name>ExtlClntAppOauthSettings</name></types>
"
fi
if [ "$sets" != "0" ]; then
  mkdir -p "$work/extlClntAppOauthPolicies"
  cp "$SRC/extlClntAppOauthPolicies/${APP}_oauthPlcy.ecaOauthPlcy" "$work/extlClntAppOauthPolicies/"
  members+="    <types><members>${APP}_oauthPlcy</members><name>ExtlClntAppOauthConfigurablePolicies</name></types>
"
fi

if [ -z "$members" ]; then
  note "$APP is already in $ORG; its policy waits for Device_Integration, which the first Salesforce deploy brings (scripts/install.sh runs this again then)."
  exit 0
fi
cat > "$work/package.xml" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<Package xmlns="http://soap.sforce.com/2006/04/metadata">
$members    <version>67.0</version>
</Package>
XML

step "The Integration External Client App in $ORG${DRY:+ (dry run)}"
if [ "$has_app" = true ]; then echo "  the app exists: only its policy"; else echo "  contact email: $email (the user the CLI deploys as)"; fi
# shellcheck disable=SC2086  # DRY is empty or one flag
sf project deploy start --metadata-dir "$work" --target-org "$ORG" --test-level NoTestRun --wait 10 $DRY
if [ "$sets" = "0" ]; then
  echo "  its policy waits for Device_Integration: scripts/install.sh deploys it after the first Salesforce deploy"
fi
endstep
