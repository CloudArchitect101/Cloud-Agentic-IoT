#!/usr/bin/env bash
#
# deploy-salesforce.sh - validate, then deploy, everything in force-app/ to one
# environment's org.
#
#   scripts/deploy-salesforce.sh Dev                # laptop: deploy, no Apex tests
#   scripts/deploy-salesforce.sh Dev --with-tests   # validate with tests, then deploy
#   scripts/deploy-salesforce.sh Dev --dry-run      # validate, change nothing
#
# Apex tests: a laptop deploy to Dev skips them, to keep iterating fast
# (Salesforce allows NoTestRun only in non-production orgs: Developer Edition,
# sandbox, scratch). They always run in the pipeline (CI), on Prod, and with
# --with-tests or RUN_TESTS=yes. Before a feature counts as done, and before
# anything heads to Prod or a recorded deploy, run once with --with-tests.
#
# On a laptop it deploys as the deploy user (alias iot-dev-deploy, set up in
# docs/SETUP.md, "The deploy user can actually deploy"), not as you. That is
# deliberate: an admin deploy goes green where the deploy user would fail,
# because components that did not change skip the permission check. Dev looks
# fine and the first Prod deploy fails. Same user as the pipeline, same result.
#
# In the pipeline the workflow logs in with the JWT flow and passes the alias
# in SF_TARGET_ORG.
#
# Before anything changes, it checks that the org is the one paired with the
# environment's AWS account (SSM /cloud-agentic-iot/salesforce/org-id; the
# first deploy pairs them), so it needs the same AWS credentials as
# scripts/deploy-aws.sh. An org with no AWS side at all, such as a scratch org,
# can skip the pairing with ALLOW_UNPAIRED_ORG=yes. A laptop deploy also
# refuses uncommitted changes (ALLOW_DIRTY=yes overrides), and the commit it
# shipped is recorded in SSM, /cloud-agentic-iot/deployed-commit/salesforce.

set -euo pipefail
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ENV="${1:-}"
check_environment "$ENV"
refuse_local_prod "$ENV"
DRY_RUN=false
RUN_TESTS="${RUN_TESTS:-}"
for arg in "${@:2}"; do
  case "$arg" in
    --dry-run) DRY_RUN=true ;;
    --with-tests) RUN_TESTS=yes ;;
    *) die "Unknown option $arg. Use --dry-run and/or --with-tests." ;;
  esac
done
# Tests are never optional where it matters: in the pipeline and on Prod.
if in_ci || [ "$ENV" = "Prod" ]; then RUN_TESTS=yes; fi
[ "$RUN_TESTS" = "yes" ] || RUN_TESTS=no
need sf "Install the Salesforce CLI - see docs/SETUP.md."
need jq "It reads the CLI's JSON output."
cd "$REPO_ROOT"

if [ -z "$(find force-app -type f 2>/dev/null | head -1)" ]; then
  note "force-app/ holds no metadata, so there is nothing to deploy."
  exit 0
fi

org="${SF_TARGET_ORG:-iot-$(tr '[:upper:]' '[:lower:]' <<< "$ENV")-deploy}"
user=$(sf org display --target-org "$org" --json 2>/dev/null | jq -r '.result.username // empty' || true)
[ -n "$user" ] || die "No authorized org with alias $org. Log in as the deploy user first: docs/SETUP.md, \"The deploy user can actually deploy\"."
echo "Salesforce org $org, as $user"
case "$user" in
  deploy@*) ;;
  *) warn "$user is not the deploy user. A deploy as anyone else can pass where the pipeline fails." ;;
esac

if [ "$DRY_RUN" = false ]; then require_committed; fi

paired=true
if [ "${ALLOW_UNPAIRED_ORG:-}" = "yes" ]; then
  paired=false
  warn "ALLOW_UNPAIRED_ORG=yes: not checking which AWS account $org belongs with, and recording nothing in AWS."
else
  aws_whoami
  assert_aws_environment "$ENV"
  org_id=$(sf org display --target-org "$org" --json 2>/dev/null | jq -r '.result.id // empty' || true)
  [ -n "$org_id" ] || die "Could not read the org ID of $org."
  if [ "$DRY_RUN" = true ]; then assert_sf_org "$org" "$org_id" --dry-run; else assert_sf_org "$org" "$org_id"; fi
fi

# Scheduled Apex (the nightly Business Value snapshot, install.sh schedules
# it) locks every class it uses: Salesforce refuses to deploy them again with
# "This schedulable class has jobs pending or in progress" unless Setup ->
# Deployment Settings -> "Allow deployments of components when corresponding
# Apex jobs are pending or in progress" is on. So every deploy turns it on
# first, on its own (in the same deploy as the classes it would come too
# late). A setting, not data: once on it stays on, and this is a no-op.
# Never fatal: a refusal names the Setup switch, and the deploy below says
# which classes are locked.
if [ "$DRY_RUN" = false ]; then
  step "Allow deploys while Apex jobs are scheduled"
  settings_dir=$(mktemp -d)
  mkdir -p "$settings_dir/settings"
  cat > "$settings_dir/settings/Deployment.settings" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<DeploymentSettings xmlns="http://soap.sforce.com/2006/04/metadata">
    <doesSkipAsyncApexValidation>true</doesSkipAsyncApexValidation>
</DeploymentSettings>
XML
  cat > "$settings_dir/package.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<Package xmlns="http://soap.sforce.com/2006/04/metadata">
    <types><members>Deployment</members><name>Settings</name></types>
    <version>67.0</version>
</Package>
XML
  if sf project deploy start --metadata-dir "$settings_dir" --target-org "$org" --test-level NoTestRun --wait 10 > /dev/null 2>&1; then
    echo "  deploys go ahead while Apex jobs are pending or in progress (Setup > Deployment Settings)"
  else
    warn "Could not turn on Allow deployments of components when corresponding Apex jobs are pending or in progress in $org. If the deploy below says a schedulable class has jobs pending, tick it in Setup > Deployment Settings and deploy again."
  fi
  rm -rf "$settings_dir"
  endstep
fi

# Check-only first: every component compiles and every local Apex test passes,
# and nothing in the org changes. On Prod a bad deploy fails here, before it
# touches anything.
# By manifest, so the deploy can also remove what left force-app/
# (manifest/destructiveChangesPost.xml). A component the org never had only
# warns, hence --ignore-warnings.
# The patient portal's React app deploys as its build (ui-bundle.json,
# outputDir dist), which Git does not hold, so build it first.
for bundle in force-app/main/default/uiBundles/*/; do
  [ -f "$bundle/package.json" ] || continue
  step "Build the React app in $bundle"
  (cd "$bundle" && npm ci --no-audit --no-fund && npm run build)
  endstep
done

manifest_dir=$(mktemp -d)
sf project generate manifest --source-dir force-app --output-dir "$manifest_dir" --name package >/dev/null
# Agent Script agents (aiAuthoringBundles/) are published, not deployed:
# `sf agent publish authoring-bundle` compiles the script, creates the agent
# and its version, then deploys the bundle (scripts/publish-agent.sh).
# A permission set that opens an agent (<agentAccesses>) names the agent's
# Bot, and Salesforce refuses it, failing the whole deploy, while the org has
# no such agent: on an empty org, before the first publish. Such a set waits
# here and scripts/publish-agent.sh deploys it right after the publish. Once
# the agent exists, every deploy ships it as usual.
waiting_sets=()
while read -r set agents; do
  [ -n "$set" ] || continue
  for agent in $agents; do
    if ! sf_agent_exists "$org" "$agent"; then
      waiting_sets+=("$set")
      note "Permission set $set waits for agent $agent, which $org does not have yet: scripts/publish-agent.sh $ENV $agent deploys it after publishing the agent."
      break
    fi
  done
done < <(node scripts/lib/agent-access.js list force-app)
node scripts/lib/agent-access.js strip "$manifest_dir/package.xml" ${waiting_sets[@]+"${waiting_sets[@]}"}
# ConnectApi.CdpQuery does not compile in an org without Data Cloud, and one
# class that fails takes every class that names it along. Only
# DataCloudConnectQuerier names it, and nothing names that class
# (DataCloudValueController finds it by name), so such an org, the install
# test's scratch org, is deployed without it. Left out only when the org
# itself says the type is missing; any other answer keeps the class.
# The line names the class, not its input type (the input compiles
# everywhere), inside if (false) so an org with Data Cloud runs no query.
probe=$(printf 'if (false) { ConnectApi.CdpQuery.queryAnsiSql(new ConnectApi.CdpQueryInput()); }\n' | sf apex run --target-org "$org" --json 2> /dev/null || true)
probe=$(sed -n '/^{/,$p' <<< "$probe")
# A compile failure comes back as name executeCompileFailure with the reason
# in message; older CLIs answer compiled false with compileProblem.
if jq -e '[.message, (.result // .data // {} | .compileProblem)] | map(select(. != null)) | join(" ") | test("Type is not visible: ConnectApi\\.CdpQuery|Invalid type: ConnectApi\\.CdpQuery"; "i")' > /dev/null 2>&1 <<< "$probe"; then
  note "$org has no Data Cloud, so DataCloudConnectQuerier is left out: the Data Cloud value card and Get Device History answer that Data Cloud is not turned on."
  sed -i.bak '/<members>DataCloudConnectQuerier<\/members>/d' "$manifest_dir/package.xml" && rm -f "$manifest_dir/package.xml.bak"
fi
deploy_flags=(--manifest "$manifest_dir/package.xml"
  --post-destructive-changes manifest/destructiveChangesPost.xml --ignore-warnings
  --target-org "$org")

# Follow a deploy that runs in the org until it ends. The CLI's wait can die on
# a dropped connection ("Metadata API request failed: fetch failed", Nov 8 and
# Dec 7) while the deploy goes on in the org, so a failed wait asks the org
# how the deploy really stands: still running, wait again; succeeded, carry
# on; failed, stop (the wait has already printed what failed).
follow_deploy() {
  local id="$1" try status
  for try in 1 2 3; do
    if sf project deploy resume --job-id "$id" --wait 30; then return 0; fi
    status=$(sf project deploy report --job-id "$id" --target-org "$org" --json 2>/dev/null \
      | jq -r '.result.status // empty' || true)
    case "$status" in
      Succeeded) note "Deploy $id succeeded in the org; only the CLI's wait was cut off."; return 0 ;;
      Pending|InProgress|Canceling|"")
        warn "Lost track of deploy $id (status: ${status:-unknown}). It goes on in the org; waiting again ($try of 3)."
        sleep "${FOLLOW_DEPLOY_PAUSE:-10}" ;;
      *) die "Deploy $id ended $status in $org. Fix what it names above, then run this again." ;;
    esac
  done
  die "Still could not follow deploy $id. Check it with: sf project deploy report --job-id $id --target-org $org"
}

# An org without the agent is deployed without the permission sets that open
# it (above), and Apex tests that assign such a set cannot pass until
# scripts/publish-agent.sh has published the agent and deployed the set. So
# on such an org, an empty one, the tests move to that script: it runs every
# local Apex test right after the set is in (laptop scratch org, Dec 28).
# Nothing is lost by deploying first: the org has no earlier version to keep.
TESTS_AFTER_PUBLISH=no
if [ "$RUN_TESTS" = "yes" ] && [ "${#waiting_sets[@]}" -gt 0 ]; then
  TESTS_AFTER_PUBLISH=yes
  note "Apex tests run after the agent is published, not in this deploy: ${waiting_sets[*]} is not in $org yet and tests assign it. scripts/publish-agent.sh $ENV runs every local Apex test once it is."
fi

if [ "$RUN_TESTS" = "no" ] || [ "$TESTS_AFTER_PUBLISH" = "yes" ]; then
  # Fast path for iterating: one deploy, no Apex tests. Compile and metadata
  # errors still stop it, before anything changes (the deploy is atomic).
  if [ "$TESTS_AFTER_PUBLISH" = "no" ]; then
    warn "Skipping Apex tests (laptop deploy to $ENV). Before calling a feature done, run with --with-tests."
  fi
  if [ "$DRY_RUN" = true ]; then
    step "Validate: check-only deploy, no Apex tests"
    sf project deploy validate "${deploy_flags[@]}" --test-level NoTestRun --wait 30
    endstep
    rm -rf "$manifest_dir"
    note "Dry run: $org validated without tests, nothing changed."
    exit 0
  fi
  step "Deploy to $org, no Apex tests"
  started=$(sf project deploy start "${deploy_flags[@]}" --test-level NoTestRun --async --json || true)
  deploy_id=$(jq -r '.result.id // empty' <<< "$started" 2>/dev/null || true)
  [ -n "$deploy_id" ] || die "Salesforce did not start the deploy: $(jq -r '.message // empty' <<< "$started" 2>/dev/null || true)"
  note "Deploy $deploy_id"
  follow_deploy "$deploy_id"
  endstep
else
# Validate once, then quick-deploy that validation: Salesforce applies the
# package it already compiled and tested, without running the Apex tests a
# second time. It refuses the quick deploy if the org changed since, so it is
# as safe as a second full deploy, in seconds instead of minutes.
step "Validate: check-only deploy, running every local Apex test"
validation=$(sf project deploy validate "${deploy_flags[@]}" \
  --test-level RunLocalTests --async --json | jq -r '.result.id // empty')
[ -n "$validation" ] || die "Salesforce did not start the validation."
note "Validation $validation"
# Readable progress and, on a failure, every component and test that failed.
follow_deploy "$validation"
endstep

if [ "$DRY_RUN" = true ]; then
  rm -rf "$manifest_dir"
  note "Dry run: $org validated, nothing changed."
  exit 0
fi

step "Deploy to $org: quick deploy of validation $validation (tests already passed)"
sf project deploy quick --job-id "$validation" --target-org "$org" --wait 30
endstep
fi
rm -rf "$manifest_dir"
if [ "$paired" = true ]; then record_deployed_commit salesforce; fi

# The integration user writes the readings, so the triggers they fire (a
# temperature alert Case moving the queue indicator) call AWS as that
# user, through the hand-made AWS_IoT_Relay credential. Give it the callers'
# permission set once that exists (scripts/bootstrap-salesforce.sh creates it;
# install.sh runs that right after this deploy).
if [ "$paired" = true ]; then
  step "Let the integration user call AWS"
  integration=$(aws ssm get-parameter --name "/$PROJECT/salesforce/username" --query Parameter.Value --output text 2>/dev/null || true)
  callers=$(sf data query --target-org "$org" --json \
    --query "SELECT Id FROM PermissionSet WHERE Name = 'AWS_IoT_Relay_Callers'" 2>/dev/null | jq -r '.result.totalSize // 0' || echo 0)
  if [ -z "$integration" ] || [ "$integration" = "placeholder" ]; then
    warn "No integration username in SSM yet, so AWS_IoT_Relay_Callers was not assigned. Run scripts/seed-ssm.sh $ENV, then deploy again."
  elif [ "$callers" = "0" ]; then
    warn "The org has no AWS_IoT_Relay_Callers permission set yet. scripts/install.sh creates it right after this deploy and gives it to $integration. Until $integration holds it, a temperature alert Case cannot move the queue indicator: \"couldn't access the credential\"."
  else
    held=$(sf data query --target-org "$org" --json \
      --query "SELECT Id FROM PermissionSetAssignment WHERE PermissionSet.Name = 'AWS_IoT_Relay_Callers' AND Assignee.Username = '$integration'" 2>/dev/null | jq -r '.result.totalSize // 0' || echo 0)
    if [ "$held" = "0" ]; then
      sf org assign permset --name AWS_IoT_Relay_Callers --on-behalf-of "$integration" --target-org "$org"
    else
      echo "  $integration already holds AWS_IoT_Relay_Callers"
    fi
  fi
  endstep
fi

# Portal patients (Patient_Portal_User) and the portal agent's user
# (Patient_Portal_Agent) read the board's newest reading from AWS, so they
# need the credential's principal access too. It lives in the hand-made
# AWS_IoT_Relay_Callers, never in the repo's sets: a deploy replaces a repo
# set whole, so access added to one by hand vanishes at the next deploy.
# One Apex insert covers any number of users (DML rows limit 10,000).
callers=${callers:-$(sf data query --target-org "$org" --json \
  --query "SELECT Id FROM PermissionSet WHERE Name = 'AWS_IoT_Relay_Callers'" 2>/dev/null | jq -r '.result.totalSize // 0' || echo 0)}
if [ -n "$callers" ] && [ "$callers" != "0" ]; then
  step "Let portal patients and the portal agent call AWS"
  # A callout needs Read on User External Credentials too, and the Customer
  # Community licence refuses it ("Read ExternalDataConnector"), so it lives
  # in the repo's AWS_IoT_Relay_Credential_Reader, never in the hand-made set.
  # 1. Internal holders of AWS_IoT_Relay_Callers (and the Automated Process
  #    user) get the reader set. 2. Orgs set up before Nov 25 put the Read in
  #    AWS_IoT_Relay_Callers itself: take it out, now that 1 covers them,
  #    or no portal patient can be given the set. A set made in Setup records
  #    that Read as ExternalDataConnector; metadata calls it
  #    UserExternalCredential, so match both. 3. Portal users get it.
  apex_file=$(mktemp)
  cat > "$apex_file" <<'APEX'
Id callers = [SELECT Id FROM PermissionSet WHERE Name = 'AWS_IoT_Relay_Callers' LIMIT 1].Id;
List<PermissionSet> readerSets = [SELECT Id FROM PermissionSet WHERE Name = 'AWS_IoT_Relay_Credential_Reader' LIMIT 1];
if (!readerSets.isEmpty()) {
    Id reader = readerSets[0].Id;
    List<PermissionSetAssignment> readers = new List<PermissionSetAssignment>();
    for (User u : [SELECT Id FROM User WHERE IsActive = true
            AND (UserType = 'Standard' OR (UserType = 'AutomatedProcess' AND Username LIKE 'autoproc@%'))
            AND Id IN (SELECT AssigneeId FROM PermissionSetAssignment WHERE PermissionSetId = :callers)
            AND Id NOT IN (SELECT AssigneeId FROM PermissionSetAssignment WHERE PermissionSetId = :reader)
            LIMIT 9000]) {
        readers.add(new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = reader));
    }
    insert readers;
    List<ObjectPermissions> inCallers = [SELECT Id, PermissionsRead FROM ObjectPermissions
        WHERE ParentId = :callers AND SobjectType IN ('UserExternalCredential', 'ExternalDataConnector')
        AND PermissionsRead = true];
    for (ObjectPermissions op : inCallers) { op.PermissionsRead = false; }
    update inCallers;
    System.debug(LoggingLevel.ERROR, 'AWS_IoT_Relay_Credential_Reader given to ' + readers.size()
        + ' user(s); Read removed from AWS_IoT_Relay_Callers: ' + !inCallers.isEmpty());
}
List<PermissionSetAssignment> missing = new List<PermissionSetAssignment>();
for (User u : [SELECT Id FROM User WHERE IsActive = true
        AND Id IN (SELECT AssigneeId FROM PermissionSetAssignment
                   WHERE PermissionSet.Name IN ('Patient_Portal_User', 'Patient_Portal_Agent'))
        AND Id NOT IN (SELECT AssigneeId FROM PermissionSetAssignment WHERE PermissionSetId = :callers)
        LIMIT 9000]) {
    missing.add(new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = callers));
}
insert missing;
System.debug(LoggingLevel.ERROR, 'AWS_IoT_Relay_Callers given to ' + missing.size() + ' portal user(s)');
APEX
  sf apex run --file "$apex_file" --target-org "$org" >/dev/null \
    && echo "  portal users who lacked AWS_IoT_Relay_Callers now hold it" \
    || warn "Could not give AWS_IoT_Relay_Callers to portal users; assign it by hand (docs/PATIENT-PORTAL.md step 11)."
  rm -f "$apex_file"
  endstep
fi
note "Salesforce $ENV is deployed from $(deployed_commit)."
note "New objects or fields stay hidden, even from admins, until a permission set grants them: assign the feature's permission set (e.g. Business_Value_Viewer, docs/BUSINESS-VALUE.md)."
