#!/usr/bin/env bash
#
# deploy-integration-app.sh - the Integration External Client App the AWS
# Lambdas sign in through (docs/INSTALL.md, step 6), from
# salesforce-templates/integration-app/.
#
#   scripts/deploy-integration-app.sh <org alias> [--dry-run]
#
# 1. The app, when the org has no app named Cloud_Agentic_IoT_Integration.
#    Its OAuth (scopes, callback URL, JWT certificate) is turned on in Setup:
#    a new org refuses OAuth settings deployed without the global OAuth
#    settings file, and that file needs consumer-secret access by Metadata API. An app that exists, made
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

# One deploy per part: Salesforce takes a deploy whole or not at all, and a
# new org refuses the policy until the app's OAuth is on in Setup, so the app
# sent with its policy was not made either (scratch org, Dec 28).
deploy_part() { # <dir> <type> <member>
  cat > "$1/package.xml" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<Package xmlns="http://soap.sforce.com/2006/04/metadata">
    <types><members>$3</members><name>$2</name></types>
    <version>67.0</version>
</Package>
XML
  # shellcheck disable=SC2086  # DRY is empty or one flag
  sf project deploy start --metadata-dir "$1" --target-org "$ORG" --test-level NoTestRun --wait 10 $DRY
}

if [ "$has_app" = true ] && [ "$sets" = "0" ]; then
  note "$APP is already in $ORG; its policy waits for Device_Integration, which the first Salesforce deploy brings (scripts/install.sh runs this again then)."
  exit 0
fi

step "The Integration External Client App in $ORG${DRY:+ (dry run)}"
if [ "$has_app" = false ]; then
  mkdir -p "$work/app/externalClientApps"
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
    <description>}" > "$work/app/externalClientApps/$APP.eca"
  echo "  contact email: $email (the user the CLI deploys as)"
  deploy_part "$work/app" ExternalClientApplication "$APP"
else
  echo "  the app exists: only its policy"
fi
if [ "$sets" != "0" ]; then
  mkdir -p "$work/policy/extlClntAppOauthPolicies"
  cp "$SRC/extlClntAppOauthPolicies/${APP}_oauthPlcy.ecaOauthPlcy" "$work/policy/extlClntAppOauthPolicies/"
  deploy_part "$work/policy" ExtlClntAppOauthConfigurablePolicies "${APP}_oauthPlcy" \
    || die "The policy of $APP did not deploy. When Salesforce says the OAuth settings are missing, turn the app's OAuth on in Setup first (docs/INSTALL.md, step 6), then run this again."
else
  echo "  its policy waits for Device_Integration: scripts/install.sh deploys it after the first Salesforce deploy"
fi
endstep
