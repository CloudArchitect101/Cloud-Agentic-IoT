#!/usr/bin/env bash
#
# install.sh - the Quick install's deploy in one run: find or make the
# integration user, seed the settings, check,
# deploy AWS and Salesforce, give the people their permission sets (Data Cloud
# User too, once Data Cloud has made it), publish the
# agent on a first install (then its permission set, which needs it), set up
# the patient portal's agent and its user, give the portal's guest user its
# permission set, then
# print every value the remaining Setup steps ask for.
#
#   scripts/install.sh Dev
#   SF_TARGET_ORG=my-org DATA_CLOUD_READER_USER=my-reader scripts/install.sh Dev
#
# It only chains the scripts that already exist, in the order docs/INSTALL.md
# gives, so each one keeps its own guards (which account, which org, a clean
# tree). Run it again after any Setup step: every part is safe to repeat (an
# agent the org already runs is left as it is, see REPUBLISH_AGENT below). A
# permission set that is already assigned is left alone, and one the org does
# not have yet is reported, not failed. It also creates the AWS_IoT_Relay
# credential pieces the org lacks (scripts/bootstrap-salesforce.sh), with this
# environment's URL and Region; what exists is never changed, and the access
# key and role ARN stay yours to type in Setup (docs/INSTALL.md, step 7).
#
#   SF_TARGET_ORG             the org alias. Default for Dev: test-cloud-agentic-iot,
#                             the Quick Install Guide's name; else iot-<env>-deploy
#   DATA_CLOUD_READER_USER    the IAM user Data Cloud reads the bucket as, default
#                             cloud-agentic-iot-data-cloud-reader. Created when
#                             missing, then named to the AWS deploy. Set it empty
#                             (DATA_CLOUD_READER_USER=) for none.
#   BUDGET_USD, BUDGET_EMAIL  the spend card's budget: 20 USD a month and your
#                             Salesforce user's email unless set
#                             (scripts/create-spend-budget.sh)
#   SKIP_CHECK=yes            skip scripts/check.sh (the local tests)
#   SKIP_SOP_INDEX=yes        passed on to deploy-aws.sh: skip the Bedrock SOP index. Not
#                             needed for a new account that can't use Bedrock yet (a hold,
#                             or a zero quota that throttles): the deploy sees the refusal,
#                             skips the index and goes on, and this script names it again
#                             at the end (docs/INSTALL-GUIDE.md#without-bedrock)
#   SKIP_BOOTSTRAP=yes        do not create the AWS_IoT_Relay credential pieces; make
#                             them in Setup instead (docs/TROUBLESHOOTING.md, "If a Quick install step goes differently")
#   SKIP_AGENT=yes            never publish Patient_Care_Agent, nor set up the portal
#                             agent (scripts/setup-portal-agent.sh)
#   REPUBLISH_AGENT=yes       publish it even though the org already has an active
#                             version. Without this a second run leaves the agent
#                             alone: a publish replaces it with the repo's copy,
#                             which drops actions added by hand in Agentforce
#                             Builder (the Espressif MCP actions, INSTALL step 11)
#
# Prod is never installed from a laptop: the pipeline deploys it.

set -euo pipefail
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ENV="${1:-}"
check_environment "$ENV"
refuse_local_prod "$ENV" "Prod is installed by the pipeline: see docs/DEVELOPMENT.md."
need aws "Install the AWS CLI - see docs/INSTALL.md, step 1."
need sf "Install the Salesforce CLI - see docs/INSTALL.md, step 1."
need jq "It reads the CLI's JSON output."
cd "$REPO_ROOT"
org=$(install_org "$ENV")
export SF_TARGET_ORG="$org"
DATA_CLOUD_READER_USER="${DATA_CLOUD_READER_USER-$DATA_CLOUD_READER_DEFAULT}"
scripts="$REPO_ROOT/scripts"

count() {   # count <SOQL>: how many rows, 0 when the query fails. Always one value.
  local out
  out=$(sf data query --target-org "$org" --json --query "$1" 2>/dev/null) || { echo 0; return; }
  jq -r '.result.totalSize // 0' <<< "$out" 2>/dev/null || echo 0
}

agent_versions() {   # how many active versions Patient_Care_Agent has; "unknown" when the org would not say
  local out
  out=$(sf data query --target-org "$org" --json \
    --query "SELECT Id FROM BotVersion WHERE BotDefinition.DeveloperName = 'Patient_Care_Agent' AND Status = 'Active'" 2>/dev/null) \
    || { echo unknown; return; }
  jq -r '.result.totalSize // "unknown"' <<< "$out" 2>/dev/null || echo unknown
}

assign() {   # assign <permission set> [username]: once, and only if the set exists
  local set="$1" user="${2:-}" who
  who="${user:-you}"
  if [ "$(count "SELECT Id FROM PermissionSet WHERE Name = '$set'")" = "0" ]; then
    warn "The org has no $set yet, so $who did not get it. It comes from scripts/bootstrap-salesforce.sh, which this script runs first: see its message above, fix what it names and run this script again."
    return 0
  fi
  # For another user, ask first. For you, the CLI's own "Duplicate" answer says so.
  if [ -n "$user" ] && [ "$(count "SELECT Id FROM PermissionSetAssignment WHERE PermissionSet.Name = '$set' AND Assignee.Username = '$user'")" != "0" ]; then
    echo "  $who already holds $set"
    return 0
  fi
  local out
  if [ -n "$user" ]; then
    out=$(sf org assign permset --name "$set" --on-behalf-of "$user" --target-org "$org" 2>&1) || true
  else
    out=$(sf org assign permset --name "$set" --target-org "$org" 2>&1) || true
  fi
  case "$out" in
    *[Dd]uplicate*|*already*) echo "  $who already holds $set" ;;
    *[Ee]rror*|*[Ff]ailed*) printf '%s\n' "$out" >&2; die "Could not assign $set to $who." ;;
    *) echo "  $who now holds $set" ;;
  esac
}

if [ -n "${DATA_CLOUD_READER_USER:-}" ]; then
  step "Data Cloud's reader: IAM user $DATA_CLOUD_READER_USER"
  # S3 refuses a bucket policy that names a user who does not exist, so the
  # user comes before the deploy that writes the policy (docs/SETUP.md §7, 3a).
  if aws iam get-user --user-name "$DATA_CLOUD_READER_USER" > /dev/null 2>&1; then
    echo "  exists"
  else
    aws iam create-user --user-name "$DATA_CLOUD_READER_USER" > /dev/null
    echo "  created"
  fi
  export DATA_CLOUD_READER_USER
  endstep
fi

# The integration user: found or made in the org,
# then named to seed-ssm.sh, so nobody types it.
if [ -z "${SF_INTEGRATION_USERNAME:-}" ]; then
  current=$(aws ssm get-parameter --name "/$PROJECT/salesforce/username" --query Parameter.Value --output text 2>/dev/null || true)
  SF_INTEGRATION_USERNAME=$(INTEGRATION_USER="$current" "$scripts/setup-integration-user.sh" "$org") \
    || die "Could not find or make the integration user in $org: see the message above."
  export SF_INTEGRATION_USERNAME
fi

# The integration certificate: the key signs the Lambdas' JWT and stays on
# this computer until SSM stores it; the certificate goes on the External
# Client App. Made once, never replaced (a new one would need a new upload).
if [ -z "${SF_INTEGRATION_JWT_KEY_FILE:-}" ] && [ -z "${SF_INTEGRATION_JWT_KEY:-}" ]; then
  key=scripts/server-integration.key crt=scripts/server-integration.crt
  if [ ! -f "$key" ] && [ ! -f "$crt" ]; then
    step "The integration certificate"
    need openssl "It makes the integration certificate."
    (umask 077; openssl req -x509 -sha256 -nodes -days 3650 -newkey rsa:2048 \
      -keyout "$key" -out "$crt" -subj "/CN=CloudAgenticIoT-Integration/O=Personal/C=CA" 2> /dev/null)
    echo "  $key (private, stays on this computer) and $crt"
    endstep
  elif [ ! -f "$key" ] || [ ! -f "$crt" ]; then
    die "Only one of $key and $crt exists. They are a pair: move the one that is there aside and run this again to make both."
  fi
fi

# The Integration External Client App (docs/INSTALL.md, step 6): the app now,
# its OAuth in Setup (the note below); its policy after the Salesforce deploy.
"$scripts/deploy-integration-app.sh" "$org" \
  || warn "The Integration External Client App did not deploy: see above, then run scripts/deploy-integration-app.sh $org"
if [ -z "${SF_INTEGRATION_CONSUMER_KEY:-}" ]; then
  have_key=$(aws ssm get-parameter --name "/$PROJECT/salesforce/consumer-key" --query Parameter.Value --output text 2>/dev/null || true)
  if [ -z "$have_key" ] || [ "$have_key" = placeholder ]; then
    note "Before the consumer key question below: Setup > External Client App Manager > Cloud Agentic IoT Integration > Settings > OAuth Settings > Edit: tick Enable OAuth, Callback URL http://localhost:1717/OauthRedirect, scopes Manage user data via APIs (api) and Perform requests at any time (refresh_token, offline_access), tick Enable JWT Bearer Flow, upload scripts/server-integration.crt, Save. Then Consumer Key and Secret: copy the Consumer Key and paste it below."
  fi
fi

step "Settings into SSM"
if [ -z "${SF_INTEGRATION_JWT_KEY_FILE:-}" ] && [ -z "${SF_INTEGRATION_JWT_KEY:-}" ] \
   && [ -f scripts/server-integration.key ]; then
  export SF_INTEGRATION_JWT_KEY_FILE=scripts/server-integration.key
fi
"$scripts/seed-ssm.sh" "$ENV"
endstep

if [ "${SKIP_CHECK:-}" != "yes" ]; then
  "$scripts/check.sh"
fi
# deploy-aws.sh writes here why it skipped the SOP index, if it did (an
# account that can't use Bedrock yet), and the end of this script repeats it.
SOP_INDEX_SKIPPED_FILE=$(mktemp)
export SOP_INDEX_SKIPPED_FILE
trap 'rm -f "$SOP_INDEX_SKIPPED_FILE"' EXIT
"$scripts/deploy-aws.sh" "$ENV"
"$scripts/deploy-salesforce.sh" "$ENV"

# Data Cloud won't create a data stream on an empty folder (step 9), and the
# boards only send from step 12, so a one-row sample goes there now.
step "Data Cloud's first file"
dc_bucket=$(stack_output "$(stack_name patient-vitals "$ENV")" ArchiveBucketName)
dc_folder=$(stack_output "$(stack_name patient-vitals "$ENV")" DataCloudFolder)
case "$dc_bucket|$dc_folder" in
  None\|*|\|*|*\|off*|*\|None|*\|) note "No Data Cloud folder in this environment, so no sample file was copied." ;;
  *) aws s3 cp "$REPO_ROOT/datacloud/room-readings-sample.csv" "s3://$dc_bucket/${dc_folder}room-readings-sample.csv" > /dev/null
     echo "  s3://$dc_bucket/${dc_folder}room-readings-sample.csv" ;;
esac
endstep

# The Integration External Client App's policy: it needs Device_Integration,
# which the deploy just brought.
"$scripts/deploy-integration-app.sh" "$org" \
  || warn "The Integration External Client App or its policy did not deploy: see above, then run scripts/deploy-integration-app.sh $org"

# The credential Salesforce calls AWS with: created once, with this
# environment's values, when the org has none. Never fatal: an org where it
# cannot be created is set up by hand, as before.
if [ "${SKIP_BOOTSTRAP:-}" != "yes" ]; then
  api_url=$(stack_output "$(stack_name queue-relay "$ENV")" QueueDepthEndpoint)
  region="${AWS_REGION:-${AWS_DEFAULT_REGION:-$(aws configure get region 2>/dev/null || true)}}"
  bootstrap_args=("$org")
  case "$api_url" in https://*) bootstrap_args+=(--url "$api_url") ;; esac
  if [ -n "$region" ]; then bootstrap_args+=(--region "$region"); fi
  "$scripts/bootstrap-salesforce.sh" "${bootstrap_args[@]}" \
    || warn "Could not create the AWS_IoT_Relay credential pieces in $org. Make them in Setup (docs/TROUBLESHOOTING.md, Making the AWS_IoT_Relay credential by hand) and run this script again."
fi

step "Permission sets"
# Patient_Care_Agent comes after the agent is published, below: it opens the
# agent, so on a first install it only exists once the agent does.
# Business_Value_Viewer: the Home page's Business Value dashboard reads
# Value_Snapshot__c fields, hidden even from admins until a set grants them;
# without it every tile says "This report cannot be used as the source"
# (Dec 2, docs/TROUBLESHOOTING.md).
for set in Device_Platform_Admin Platform_Usage_Viewer Business_Value_Viewer AWS_IoT_Relay_Credential_Reader AWS_IoT_Relay_Callers; do
  assign "$set"
done
integration=$(aws ssm get-parameter --name "/$PROJECT/salesforce/username" --query Parameter.Value --output text 2>/dev/null || true)
if [ -n "$integration" ] && [ "$integration" != "placeholder" ]; then
  assign Device_Integration "$integration"
  # Readings it writes fire triggers that call AWS as this user, through the
  # AWS_IoT_Relay credential that bootstrap-salesforce.sh made just above.
  assign AWS_IoT_Relay_Callers "$integration"
  assign AWS_IoT_Relay_Credential_Reader "$integration"
else
  warn "No integration username in SSM yet: run this script again: it makes the integration user."
fi
# The queue indicator's platform event trigger runs as the Automated Process
# user, which Setup's user list doesn't show.
if [ "$(count "SELECT Id FROM PermissionSet WHERE Name = 'AWS_IoT_Relay_Callers'")" != "0" ]; then
  if [ "$(count "SELECT Id FROM PermissionSetAssignment WHERE PermissionSet.Name = 'AWS_IoT_Relay_Callers' AND Assignee.UserType = 'AutomatedProcess' AND Assignee.Username LIKE 'autoproc@%'")" = "0" ]; then
    sf apex run --target-org "$org" <<'EOF'
insert new PermissionSetAssignment(
    AssigneeId = [SELECT Id FROM User WHERE UserType = 'AutomatedProcess' AND Username LIKE 'autoproc@%' LIMIT 1].Id,
    PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'AWS_IoT_Relay_Callers'].Id);
EOF
    echo "  the Automated Process user now holds AWS_IoT_Relay_Callers"
  else
    echo "  the Automated Process user already holds AWS_IoT_Relay_Callers"
  fi
  # Its callouts also need Read on User External Credentials, which lives in
  # the repo set, not in AWS_IoT_Relay_Callers (docs/INSTALL-GUIDE.md, part d).
  if [ "$(count "SELECT Id FROM PermissionSetAssignment WHERE PermissionSet.Name = 'AWS_IoT_Relay_Credential_Reader' AND Assignee.UserType = 'AutomatedProcess' AND Assignee.Username LIKE 'autoproc@%'")" = "0" ]; then
    sf apex run --target-org "$org" <<'EOF'
insert new PermissionSetAssignment(
    AssigneeId = [SELECT Id FROM User WHERE UserType = 'AutomatedProcess' AND Username LIKE 'autoproc@%' LIMIT 1].Id,
    PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'AWS_IoT_Relay_Credential_Reader'].Id);
EOF
    echo "  the Automated Process user now holds AWS_IoT_Relay_Credential_Reader"
  fi
fi
endstep

# Publish the agent on a first install only. A publish replaces the org's
# agent with the repo's copy, so on an org that already runs one it would
# drop whatever was added in Agentforce Builder since.
# Only an answer of exactly 0 active versions counts as a first install: when
# the org would not say, leaving the agent alone is the choice that loses nothing.
if [ "${SKIP_AGENT:-}" = "yes" ]; then
  :
elif [ "${REPUBLISH_AGENT:-}" = "yes" ]; then
  "$scripts/publish-agent.sh" "$ENV"
else
  active=$(agent_versions)
  case "$active" in
    0) "$scripts/publish-agent.sh" "$ENV" ;;
    unknown) warn "Could not tell whether Patient_Care_Agent already runs in $org (is Agentforce on? docs/INSTALL.md, step 3), so it was not published. On a first install, run again with REPUBLISH_AGENT=yes." ;;
    *) note "Patient_Care_Agent already has an active version, so it was not published again. To replace it with the repo's copy (this drops actions added by hand in Agentforce Builder), run again with REPUBLISH_AGENT=yes." ;;
  esac
fi

# The agent's own permission set: it opens the agent, so Salesforce takes it
# only once the agent exists. deploy-salesforce.sh holds it back on an org
# without the agent and publish-agent.sh deploys it after publishing.
step "The agent's permission set"
if [ "$(count "SELECT Id FROM PermissionSet WHERE Name = 'Patient_Care_Agent'")" = "0" ]; then
  warn "The org has no Patient_Care_Agent permission set yet: it deploys right after the agent is published. Publish it (run this script again with REPUBLISH_AGENT=yes), then run this script again."
else
  assign Patient_Care_Agent
fi
# Slack Access lets you reach the agent from Slack (docs/INSTALL.md, step 8b).
# Salesforce ships it; an org without it gets a note, not a stop.
if [ "$(count "SELECT Id FROM PermissionSet WHERE Name = 'SlackAccess'")" = "0" ]; then
  note "The org has no SlackAccess (Slack Access) permission set, so you did not get it. Step 8b needs it only to use the agent from Slack."
else
  assign SlackAccess
fi
endstep

# The Business Value dashboard's nightly snapshot (docs/BUSINESS-VALUE.md):
# a scheduled job is a record, not metadata, so the deploy cannot bring it.
# Scheduled once, by name; the first snapshot is taken now so the dashboard
# shows numbers (zeros until boards and chats run) instead of nothing.
# Never fatal.
step "Business Value snapshot"
if [ "$(count "SELECT Id FROM ApexClass WHERE Name = 'ValueSnapshotJob'")" = "0" ]; then
  warn "The org has no ValueSnapshotJob class yet, so the Business Value snapshot is not scheduled. Run this script again after the Salesforce deploy succeeds."
elif [ "$(count "SELECT Id FROM CronTrigger WHERE CronJobDetail.Name = 'Business Value snapshot'")" != "0" ]; then
  echo "  the nightly Business Value snapshot is already scheduled"
else
  if sf apex run --target-org "$org" > /dev/null <<'EOF_APEX'
System.schedule('Business Value snapshot', '0 0 1 * * ?', new ValueSnapshotJob());
ValueSnapshotService.takeSnapshot();
EOF_APEX
  then
    echo "  scheduled the nightly Business Value snapshot (01:00) and took the first one"
  else
    warn "Could not schedule the Business Value snapshot. Run the two lines in docs/BUSINESS-VALUE.md, Set it up."
  fi
fi
endstep

# The Home page's spend card compares this month's AWS spend with the budget
# cloud-agentic-iot-monthly: 20 USD a month unless BUDGET_USD says otherwise,
# alerts to your Salesforce user's email unless BUDGET_EMAIL does (docs/INSTALL-GUIDE.md,
# step 6). Once per account: a budget that exists is left as it is. Never fatal.
"$scripts/create-spend-budget.sh" "$ENV" "$org" \
  || warn "The spend card's budget is not there yet: fix what scripts/create-spend-budget.sh named above, then run: scripts/create-spend-budget.sh $ENV $org"

# Data Cloud User lets you ask the agent for a device's history (docs/INSTALL.md,
# step 9). Data Cloud makes the set only once its instance is set up (step 9.1),
# so a first install gets a note; scripts/data-cloud-insights.sh (step 12c) runs
# the same script again.
"$scripts/assign-data-cloud-user.sh" "$org" \
  || warn "You do not hold Data Cloud User yet: fix what scripts/assign-data-cloud-user.sh named above, then run: scripts/assign-data-cloud-user.sh $org"

# The patient portal's agent: its Einstein Agent user, permission sets,
# publish and routing flow (docs/INSTALL.md, step 10). Never fatal: what it
# could not do it names, and it is safe to run again on its own.
if [ "${SKIP_AGENT:-}" != "yes" ]; then
  "$scripts/setup-portal-agent.sh" "$org" \
    || warn "The portal agent is not fully set up. Fix what scripts/setup-portal-agent.sh named above, then run: scripts/setup-portal-agent.sh $org"
fi

# The portal's sign-in pages run as the site's guest user, which Salesforce
# makes with the site in the deploy above (docs/INSTALL-GUIDE.md, step 10, what step 6 already did).
# Never fatal, and a note on an org without the site yet.
"$scripts/assign-portal-guest-user.sh" "$org" \
  || warn "The portal's guest user does not hold Patient_Portal_Guest_Api yet: fix what scripts/assign-portal-guest-user.sh named above, then run: scripts/assign-portal-guest-user.sh $org"

# Your role and the sample Person Account with its portal login and permission
# sets (docs/INSTALL-GUIDE.md, step 10, what step 6 already did). Never fatal: with Person Accounts or
# Digital Experiences still off it says so, and it is safe to run again.
"$scripts/setup-sample-person.sh" "$org" \
  || warn "The sample Person Account is not fully set up. Fix what scripts/setup-sample-person.sh named above, then run: scripts/setup-sample-person.sh $org"

# You, the user this install deploys as, on Care_Team_Queue, so the temperature
# alert Cases reach you (docs/INSTALL-GUIDE.md, step 6). After every deploy that
# touches the queue (the routing flow's above). Never fatal, safe to run again.
"$scripts/assign-care-team-queue.sh" "$org" \
  || warn "You are not on Care_Team_Queue yet: fix what scripts/assign-care-team-queue.sh named above, then run: scripts/assign-care-team-queue.sh $org"

# The IAM user Salesforce signs its calls to AWS with, and its key, shown
# once for step 7b (docs/INSTALL-GUIDE.md, step 7a). A user that has a key is
# left as it is. Never fatal.
"$scripts/create-salesforce-caller.sh" "$ENV" \
  || warn "Salesforce's caller user or its key is not there yet: fix what scripts/create-salesforce-caller.sh named above, then run: scripts/create-salesforce-caller.sh $ENV"

step "Values for the Setup steps"
out() {   # out <label> <stack dir> <output key>
  local value
  value=$(stack_output "$(stack_name "$2" "$ENV")" "$3")
  [ "$value" != "None" ] || value=""   # the CLI's text output for an output the stack lacks
  printf '  %-34s %s\n' "$1" "${value:-(not deployed)}"
}
out "Step 7b, IAM Role ARN"            queue-relay        SalesforceCallerRoleArn
out "Step 8a, Slack Request URL"       slack-integration  SlackCommandsUrl
out "Step 9, Data Cloud bucket"        patient-vitals     ArchiveBucketName
out "Step 9, Data Cloud folder"        patient-vitals     DataCloudFolder
out "Step 11, MCP endpoint"            mcp-server         McpServerEndpoint
out "Step 11, MCP client role"         mcp-server         McpClientRoleArn
endstep
if [ -s "$SOP_INDEX_SKIPPED_FILE" ]; then
  warn "$(cat "$SOP_INDEX_SKIPPED_FILE") Bedrock is not enabled for this AWS account yet, so the agent's SOP answers wait for it; everything else is installed. Once AWS enables it, run: scripts/index-sops.sh $ENV --force"
fi
note "$ENV is installed. Carry on with docs/INSTALL.md, step 7."
