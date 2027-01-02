#!/usr/bin/env bash
#
# uninstall-salesforce.sh - remove from one environment's Salesforce org what
# scripts/install.sh put there, and the data the project made in it since:
#
#   scripts/uninstall-salesforce.sh Dev           (SF_TARGET_ORG, default test-cloud-agentic-iot for Dev)
#   scripts/uninstall-salesforce.sh Dev --plan
#
# scripts/uninstall.sh runs this and scripts/uninstall-aws.sh together, with
# one question for both; run this one alone to clear only the org.
#
# First it lists what it found, deleting nothing, then it asks you to type
# "uninstall <env>". In order:
#   1. the nightly Business Value snapshot job, unscheduled;
#   2. Patient_Care_Agent and Patient_Portal_Agent, deactivated;
#   3. the Cases the project opened (its Case origins, its devices, the Care
#      Team queue);
#   4. the portal logins of the accounts in step 5: disabled, deactivated,
#      renamed; every assignment of the project's permission sets; the
#      members of Care_Team_Queue; and the role Care Team Administrator, when
#      it is yours;
#   5. the accounts "Cloud Architect 101", the sample person and every Person
#      Account that owns a Patient_Device, then the device Assets (record
#      types Internal_Device and Patient_Device). Steps 3 and 5 also empty
#      what they delete from the Recycle Bin. The records of the project's own
#      objects (readings, alerts, commands, snapshots) go with their objects
#      in step 6;
#   6. the metadata: everything in force-app/ and bootstrap/salesforce/, the
#      two agents, the Integration External Client App and the portal routing
#      flow, deleted in passes: a pass deletes what it can, and the next tries
#      again what something deleted in it had still been using. It stops when
#      a pass deletes nothing more, and names what is left with the reason;
#   7. the integration user and the portal agent's user: deactivated.
#
# Salesforce never deletes a user, so a user is deactivated and its username
# renamed (uninstalled-<time>.<old name>), which frees the name for the next
# install. Kept, because Salesforce makes them or they are yours: your own user
# and its permission set licences, the Customer Case origins, Salesforce's own
# permission sets (Slack Access, Data Cloud User), Data Cloud's data streams
# and objects (made in Data Cloud Setup), and anything you made by hand.
#
# Safe to run again: each step looks for what is still there, so a second run
# after a partial install or a partial uninstall finishes the job. Never Prod,
# never in CI except the install test's scratch org (scripts/lib/uninstall.sh).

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
need sf "Install the Salesforce CLI - see docs/INSTALL.md, step 1."
need jq "It reads the CLI's JSON output."
need node "It writes the list of metadata to delete."
cd "$REPO_ROOT"
ORG=$(install_org "$ENV")
require_scratch_org_in_ci "$ORG"
PASSES="${UNINSTALL_PASSES:-12}"

display=$(sf org display --target-org "$ORG" --json 2>/dev/null) \
  || die "Could not reach org $ORG. Sign in (sf org login web --alias $ORG) or set SF_TARGET_ORG to the org's alias."
org_id=$(jq -r '.result.id // empty' <<< "$display")
me=$(jq -r '.result.username // empty' <<< "$display")
[ -n "$org_id" ] && [ -n "$me" ] || die "Could not read the org Id and your username from $ORG."
org15=$(tr '[:upper:]' '[:lower:]' <<< "${org_id:0:15}")

# The paired AWS account names its org; when it names another one, this alias
# points at the wrong environment's org. No AWS access, or no pairing yet (a
# partial install, or the AWS side already uninstalled): nothing to compare.
if command -v aws > /dev/null 2>&1; then
  paired=$(aws ssm get-parameter --name "$SF_ORG_PARAM" --query Parameter.Value --output text 2>/dev/null || true)
  if [ -n "$paired" ] && [ "$paired" != "None" ] && [ "$paired" != "$org_id" ]; then
    die "Org $ORG ($org_id) is not the org the AWS account pairs with ($paired). SF_TARGET_ORG or AWS_PROFILE points at another environment. Nothing was deleted."
  fi
fi

# records <SOQL>: the rows as JSON. A query the org refuses is not "nothing
# there": it is named, and the plan stops (a refused filter once showed 0
# accounts while the org had 2). records_if_on: the same, but [] when the org
# lacks the feature the query needs (Person Accounts off, no Agentforce).
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
records() {
  local out
  if out=$(sf data query --target-org "$ORG" --json --query "$1" 2>/dev/null) \
     && jq -e '.result.records' > /dev/null 2>&1 <<< "$out"; then
    jq -c '.result.records' <<< "$out"
  else
    warn "$ORG refused a query: $(jq -r '.message // "no answer"' <<< "$out" 2>/dev/null || echo 'no answer'). The query: $1"
    echo "$1" >> "$work/refused"
    echo '[]'
  fi
}
records_if_on() {
  sf data query --target-org "$ORG" --json --query "$1" 2>/dev/null | jq -c '.result.records // []' 2>/dev/null || echo '[]'
}
count() { records "$1" | jq length; }

# apex <name>: runs the Apex on stdin, prints its "UNINSTALL ..." debug lines.
# A failed run is a warning, not a stop: the steps after it still run, and a
# second uninstall tries it again. The Apex goes in a file: fed on stdin,
# `sf apex run` prints a "Start typing Apex code" prompt before its JSON, and
# the JSON can't be read (first real run, Dec 3).
apex() {
  local out file="$work/step.apex"
  cat > "$file"
  out=$(sf apex run --file "$file" --target-org "$ORG" --json 2>/dev/null) || true
  out=$(sed -n '/^{/,$p' <<< "$out")
  if ! jq -e . > /dev/null 2>&1 <<< "$out"; then
    warn "$1 did not finish: the Salesforce CLI's answer could not be read."
  elif [ "$(jq -r '.result.success // false' <<< "$out")" = "true" ]; then
    # Only the USER_DEBUG lines: the log also echoes the Apex source, whose
    # System.debug('UNINSTALL ...') calls would print as half-lines.
    jq -r '.result.logs // ""' <<< "$out" | grep 'USER_DEBUG' | grep -o 'UNINSTALL .*' | sed 's/^UNINSTALL /  /' || true
  else
    warn "$1 did not finish: $(jq -r '.result.exceptionMessage // .result.compileProblem // .message // "the org refused it"' <<< "$out")"
  fi
}

# The project's permission sets: the repo's own files, so a set added later
# is covered without a change here.
SETS=$(find force-app/main/default/permissionsets bootstrap/salesforce/permissionsets \
         -name '*.permissionset-meta.xml' 2>/dev/null | sed 's#.*/##; s#\.permissionset-meta\.xml$##' | sort -u)
set_list=$(sed "s/.*/'&'/" <<< "$SETS" | paste -sd, -)

DEVICE_TYPES="'Internal_Device','Patient_Device'"
CASE_ORIGINS="'Agentforce','Room Temperature Rule','Vital Alert','Patient Portal','Silent Device Rule'"
CASES="Origin IN ($CASE_ORIGINS) OR Asset.RecordType.DeveloperName IN ($DEVICE_TYPES) OR Owner.Name = 'Care Team Queue'"
ASSETS="RecordType.DeveloperName IN ($DEVICE_TYPES)"
# Step 6 deactivates the Asset record types, and an object with no active
# record type has no RecordType field to query: a rerun's plan was refused
# ("Didn't understand relationship 'RecordType'"). By then step 5 has deleted
# the device Assets, so there is nothing left to find by record type.
asset_fields=$(sf sobject describe --sobject Asset --target-org "$ORG" --json 2>/dev/null | jq -r '.result.fields[]?.name' 2>/dev/null || true)
[ -n "$asset_fields" ] || die "Could not read the Asset object's fields from $ORG (sf sobject describe). Nothing was deleted."
if ! grep -qx RecordTypeId <<< "$asset_fields"; then
  note "Asset has no active record type (an earlier uninstall deactivated them), so no device Asset is found by record type."
  CASES="Origin IN ($CASE_ORIGINS) OR Owner.Name = 'Care Team Queue'"
  ASSETS="Id = null"
fi
SERVICE_USERS="Username LIKE 'integration.$org15@%' OR Username LIKE 'portal-agent.$org15@%'"

# The project's accounts, found now, before any device Asset is deleted: a
# patient's Person Account is found through its device. Three top-level
# queries, because Salesforce refuses a semi-join (IN (SELECT ...)) inside OR.
account_rows=$( {
  records "SELECT Id, Name FROM Account WHERE Name = 'Cloud Architect 101'"
  records_if_on "SELECT Id, Name FROM Account WHERE IsPersonAccount = true AND PersonEmail LIKE '%+monitored-person@%'"
  records_if_on "SELECT Id, Name FROM Account WHERE IsPersonAccount = true AND Id IN (SELECT AccountId FROM Asset WHERE RecordType.DeveloperName = 'Patient_Device')"
} | jq -s -c 'add | unique_by(.Id)')
id_list=$(jq -r '.[].Id' <<< "$account_rows" | grep -E '^[A-Za-z0-9]{15,18}$' | sed "s/.*/'&'/" | paste -sd, - || true)
if [ -n "$id_list" ]; then
  ACCOUNTS="Id IN ($id_list)"
  PORTAL_USERS="Username LIKE 'monitored-person.$org15@%' OR Contact.AccountId IN ($id_list)"
else
  ACCOUNTS="Id = null"
  PORTAL_USERS="Username LIKE 'monitored-person.$org15@%'"
fi

# The metadata list, written from the repo's own source the way the deploy
# reads it, so it names exactly what a deploy would have made.
sf project generate manifest --source-dir force-app --source-dir bootstrap/salesforce \
  --output-dir "$work" --name source > /dev/null \
  || die "Could not read the repo's Salesforce source (sf project generate manifest)."
# Each published agent version leaves a planner in the org that holds its Bot
# ("setup object in use", first real run, Dec 3): they go on the list too.
records_if_on "SELECT DeveloperName FROM GenAiPlannerDefinition WHERE DeveloperName LIKE 'Patient_Care_Agent%' OR DeveloperName LIKE 'Patient_Portal_Agent%'" \
  | jq -r '.[].DeveloperName | "GenAiPlannerBundle\t\(.)"' > "$work/planners.tsv" 2>/dev/null || : > "$work/planners.tsv"
components=$(node scripts/lib/uninstall-manifest.js "$work/source.xml" "$work" "$work/planners.tsv")
# What Salesforce never lets the API delete (a standard object's only layout,
# record types) is reset instead: the layout loses the project's fields and
# actions, the record types are deactivated.
resets=$(node scripts/lib/uninstall-manifest.js --reset force-app/main/default "$work")

# ------------------------------------------------------------------- plan
step "Salesforce: what will be removed from $ORG ($org_id, $ENV)"
person_accounts=$(jq -r '.[].Name' <<< "$account_rows")
service_users=$(records "SELECT Username FROM User WHERE IsActive = true AND ($SERVICE_USERS)" | jq -r '.[].Username')
portal_users=$(records "SELECT Username FROM User WHERE IsActive = true AND ($PORTAL_USERS)" | jq -r '.[].Username')
printf '  %-38s %s\n' "Business Value snapshot job" "$(count "SELECT Id FROM CronTrigger WHERE CronJobDetail.Name = 'Business Value snapshot'")"
printf '  %-38s %s\n' "Active agent versions" "$(records_if_on "SELECT Id FROM BotVersion WHERE Status = 'Active' AND BotDefinition.DeveloperName IN ('Patient_Care_Agent','Patient_Portal_Agent')" | jq length)"
printf '  %-38s %s\n' "Cases the project opened" "$(count "SELECT Id FROM Case WHERE $CASES")"
printf '  %-38s %s\n' "Device Assets" "$(count "SELECT Id FROM Asset WHERE $ASSETS")"
printf '  %-38s %s\n' "Accounts" "$(grep -c . <<< "$person_accounts" || true)"
sed 's/^/      /' <<< "$person_accounts" | sed '/^ *$/d'
printf '  %-38s %s\n' "Portal logins to disable" "$(grep -c . <<< "$portal_users" || true)"
sed 's/^/      /' <<< "$portal_users" | sed '/^ *$/d'
printf '  %-38s %s\n' "Permission set assignments" "$(count "SELECT Id FROM PermissionSetAssignment WHERE PermissionSet.Name IN ($set_list)")"
printf '  %-38s %s\n' "Metadata components (repo + extras)" "$components"
printf '  %-38s %s\n' "Reset, not deleted (site, layout, types)" "$resets"
printf '  %-38s %s\n' "Users to deactivate" "$(grep -c . <<< "$service_users" || true)"
sed 's/^/      /' <<< "$service_users" | sed '/^ *$/d'
echo "  Kept: your own user, Salesforce's own permission sets, Data Cloud setup, the CaseOrigin values, Asset's Account field filter."
endstep

if [ -s "$work/refused" ]; then
  die "$ORG refused $(grep -c . "$work/refused") of the plan's queries (above), so its counts can't be trusted. Nothing was deleted."
fi
[ "$UNINSTALL_MODE" = plan ] && exit 0
confirm_uninstall "$ENV"

# ------------------------------------------------------------- 1 and 2
step "1. The Business Value snapshot job"
apex "Unscheduling the snapshot job" <<'EOF'
Integer n = 0;
for (CronTrigger c : [SELECT Id FROM CronTrigger WHERE CronJobDetail.Name = 'Business Value snapshot']) { System.abortJob(c.Id); n++; }
System.debug('UNINSTALL unscheduled ' + n + ' job(s)');
EOF
endstep

step "2. The agents"
for agent in Patient_Care_Agent Patient_Portal_Agent; do
  if [ "$(count "SELECT Id FROM BotVersion WHERE Status = 'Active' AND BotDefinition.DeveloperName = '$agent'")" = "0" ]; then
    echo "  $agent: not active"
  elif sf agent deactivate --api-name "$agent" --target-org "$ORG" > /dev/null 2>&1; then
    echo "  $agent: deactivated"
  else
    warn "Could not deactivate $agent. Deactivate it in Agentforce Builder, then run this again."
  fi
done
endstep

# ------------------------------------------------------------------- 3 and 4
step "3. The project's Cases"
# Before the Assets: a Case is the project's when its Asset is a device.
# A SOQL for loop runs once with an empty list when nothing matches, and
# emptyRecycleBin refuses an empty list (MISSING_ARGUMENT), which threw away
# the whole step; so only what was deleted is emptied, and only when there is
# some (first real run, Dec 3).
apex "Deleting Cases" <<EOF
Integer n = 0, failed = 0;
for (List<Case> rows : [SELECT Id FROM Case WHERE $CASES]) {
  List<Id> gone = new List<Id>();
  for (Database.DeleteResult r : Database.delete(rows, false)) { if (r.isSuccess()) { n++; gone.add(r.getId()); } else failed++; }
  if (!gone.isEmpty()) Database.emptyRecycleBin(gone);
}
System.debug('UNINSTALL deleted ' + n + ' Case(s)' + (failed > 0 ? ', ' + failed + ' could not be deleted (run again)' : ''));
EOF
endstep

step "4. Portal logins, permission set assignments and your role"
# User and assignment changes are setup changes, so they run apart from the
# record deletes (Salesforce refuses mixed DML in one transaction).
apex "Disabling portal logins and removing assignments" <<EOF
String stamp = 'uninstalled-' + String.valueOf(System.now().getTime()) + '.';
List<User> logins = [SELECT Id, Username FROM User WHERE IsActive = true AND ($PORTAL_USERS)];
// The nickname is unique in the org too, and a deactivated user keeps it:
// left as it was, the next install's portal login is refused ("Duplicate
// Nickname", scratch org, Dec 28).
Integer n = 0;
for (User u : logins) { u.IsActive = false; u.IsPortalEnabled = false; u.Username = stamp + u.Username; u.CommunityNickname = 'un' + System.now().getTime() + '-' + (n++); }
Integer done = 0;
for (Database.SaveResult r : Database.update(logins, false)) { if (r.isSuccess()) done++; else System.debug('UNINSTALL a portal login was not disabled: ' + r.getErrors()[0].getMessage()); }
System.debug('UNINSTALL disabled ' + done + ' portal login(s)');
// A login an earlier uninstall disabled before it renamed nicknames.
List<User> named = [SELECT Id FROM User WHERE IsActive = false AND CommunityNickname = 'monitored-person-$org15'];
for (User u : named) { u.CommunityNickname = 'un' + System.now().getTime() + '-' + (n++); }
Database.update(named, false);
List<PermissionSetAssignment> held = [SELECT Id FROM PermissionSetAssignment WHERE PermissionSet.Name IN ($set_list)];
Integer gone = 0;
for (Database.DeleteResult r : Database.delete(held, false)) { if (r.isSuccess()) gone++; }
System.debug('UNINSTALL removed ' + gone + ' of ' + held.size() + ' permission set assignment(s)');
List<GroupMember> members = [SELECT Id FROM GroupMember WHERE Group.Type = 'Queue' AND Group.DeveloperName = 'Care_Team_Queue'];
Integer left = 0;
for (Database.DeleteResult r : Database.delete(members, false)) { if (r.isSuccess()) left++; }
System.debug('UNINSTALL took ' + left + ' member(s) off Care_Team_Queue');
User me = [SELECT Id, UserRole.DeveloperName FROM User WHERE Id = :UserInfo.getUserId()];
if (me.UserRole != null && me.UserRole.DeveloperName == 'Care_Team_Administrator') {
  me.UserRoleId = null; update me;
  System.debug('UNINSTALL you no longer hold the role Care Team Administrator');
}
EOF
endstep

step "5. The accounts, then the device Assets"
# The accounts first: a patient's Person Account is found through its device.
# Deleting a device Asset also asks AWS to tear its Thing down (Asset trigger),
# harmless when scripts/uninstall-aws.sh has already removed it.
apex "Deleting the accounts and Assets" <<EOF
Integer accounts = 0, assets = 0, failed = 0;
for (List<Account> rows : [SELECT Id FROM Account WHERE $ACCOUNTS]) {
  List<Id> gone = new List<Id>();
  for (Database.DeleteResult r : Database.delete(rows, false)) { if (r.isSuccess()) { accounts++; gone.add(r.getId()); } else { failed++; System.debug('UNINSTALL an account was kept: ' + r.getErrors()[0].getMessage()); } }
  if (!gone.isEmpty()) Database.emptyRecycleBin(gone);
}
for (List<Asset> rows : [SELECT Id FROM Asset WHERE $ASSETS]) {
  List<Id> gone = new List<Id>();
  for (Database.DeleteResult r : Database.delete(rows, false)) { if (r.isSuccess()) { assets++; gone.add(r.getId()); } else failed++; }
  if (!gone.isEmpty()) Database.emptyRecycleBin(gone);
}
System.debug('UNINSTALL deleted ' + accounts + ' account(s) and ' + assets + ' Asset(s)' + (failed > 0 ? ', ' + failed + ' kept (run again)' : ''));
EOF
endstep

# ------------------------------------------------------------------- 6
step "6. The metadata ($components component(s)), in passes"
# --ignore-errors: what can go goes, and the rest is tried again in the next
# pass, once what used it is gone. Not found counts as gone, so a rerun after
# a partial uninstall passes over what an earlier run deleted.
reset=$(sf project deploy start --metadata-dir "$work/reset" --ignore-errors --ignore-warnings \
  --test-level NoTestRun --target-org "$ORG" --wait 30 --json 2>/dev/null || true)
reset=$(sed -n '/^{/,$p' <<< "$reset")
reset_failed=$(jq -r '(.result // .data // {}) | .details.componentFailures // [] | if type == "object" then [.] else . end
  | .[] | select(.componentType != null and .componentType != "") | "    \(.componentType) \(.fullName): \(.problem // "")"' <<< "$reset" 2>/dev/null || true)
if [ -z "$reset" ] || ! jq -e . > /dev/null 2>&1 <<< "$reset"; then
  warn "Resetting the Asset layout and record types did not finish: the Salesforce CLI's answer could not be read."
elif [ -n "$reset_failed" ]; then
  warn "Some of the Asset layout and record types were not reset (they stay; nothing else depends on it):"
  echo "$reset_failed" >&2
else
  echo "  reset $resets component(s): the portal site taken offline, the project's fields and actions off the Asset page layout, its record types deactivated"
fi
# One delete deploy per metadata type. Sent as one deploy, the whole delete
# was rolled back while its answer listed the components as deleted (scratch
# org, Dec 28): the site's content ends any deploy it is in with
# UNKNOWN_EXCEPTION, and so does one custom field still in use. A deploy that
# failed as a whole deleted nothing, so the members Salesforce did not
# complain about are sent again without the rest.
# --purge-on-delete: a deleted object or field otherwise waits 15 days in the
# org's Deleted Objects and Deleted Fields, where it still holds its
# relationship names: the next install into the org was refused ("There is
# already a Child Relationship named Device_Commands on Asset", Dec 28). The
# flag is refused by production orgs, which this script never touches. It
# does not purge everything: deleted Asset fields were still listed after it.
answer_shown=""
delete_batch() { # <batch.tsv> <dir> [plain: without --purge-on-delete]
  local batch=$1 dir=$2 result verdict why purge=--purge-on-delete
  [ "${3:-}" = plain ] && purge=""
  mkdir -p "$dir"
  node scripts/lib/uninstall-manifest.js --list "$batch" "$dir" > /dev/null
  # shellcheck disable=SC2086  # purge is empty or one flag
  result=$(sf project deploy start --manifest "$dir/package.xml" --post-destructive-changes "$dir/destructiveChanges.xml" \
    $purge --ignore-errors --ignore-warnings --test-level NoTestRun --target-org "$ORG" --wait 30 --json 2>/dev/null < /dev/null || true)
  sed -n '/^{/,$p' <<< "$result" > "$dir/answer.json"
  if ! jq -e . "$dir/answer.json" > /dev/null 2>&1; then
    awk -F'\t' -v OFS='\t' '{ print $1, $2, "no answer from the org" }' "$batch" >> "$remaining"
    return 0
  fi
  verdict=$(node scripts/lib/uninstall-manifest.js --answer "$batch" "$dir/answer.json" "$dir/stays.tsv" "$dir/retry.tsv")
  cat "$dir/stays.tsv" >> "$remaining"
  [ "$verdict" = applied ] && return 0
  why=${verdict#failed	}
  # Each resend is shorter than the one before, so this ends.
  if [ -s "$dir/retry.tsv" ] && [ "$(grep -c . "$dir/retry.tsv")" -lt "$(grep -c . "$batch")" ]; then
    delete_batch "$dir/retry.tsv" "$dir/retry"
    return 0
  fi
  # Failed as a whole with no member to blame (a Salesforce fault on one of
  # them, "NoDataFoundException ... get_custom_field_definition", Dec 28):
  # halve the batch, so the rest is deleted and the one at fault is named.
  local n half
  n=$(grep -c . "$dir/retry.tsv" || true)
  if [ "$n" -gt 1 ]; then
    half=$(( (n + 1) / 2 ))
    head -n "$half" "$dir/retry.tsv" > "$dir/a.tsv"
    tail -n +"$((half + 1))" "$dir/retry.tsv" > "$dir/b.tsv"
    delete_batch "$dir/a.tsv" "$dir/a"
    delete_batch "$dir/b.tsv" "$dir/b"
    return 0
  fi
  # One member, failed alone with nobody blamed: once more as a plain delete.
  if [ "$n" -eq 1 ] && [ -n "$purge" ]; then
    delete_batch "$dir/retry.tsv" "$dir/plain" plain
    return 0
  fi
  awk -F'\t' -v OFS='\t' -v why="the delete deploy failed as a whole, so nothing in it was deleted: $why" '{ print $1, $2, why }' "$dir/retry.tsv" >> "$remaining"
  if [ -s "$dir/retry.tsv" ] && [ -z "$answer_shown" ]; then
    # The whole answer, cut short, so the next reader has more than "failed".
    echo "  Salesforce's answer to the delete deploy: $(jq -c 'del(.result.files, .result.details.componentSuccesses, .warnings)' "$dir/answer.json" | cut -c1-1500)" >&2
    answer_shown=yes
  fi
}

# Fields, objects and their layouts go last, once the passes over everything
# else have stopped deleting: by then the classes and components that use a
# field are gone, so the field deploy has nothing to fail on. A field deploy
# that failed (one field still used by a class) left Salesforce answering
# every later field and object delete of the run with an error of its own
# (NoDataFoundException, first GitHub run of the per-type uninstall, Dec 29).
DATA_TYPES='CustomField CustomObject Layout'
pass=1
remaining="$work/remaining.tsv"
run_passes() { # <members.tsv> <kept-over.tsv>: pass after pass until nothing more goes
  local current=$1 over=$2 left now
  left=$(grep -c . "$current" || true)
  : > "$over"
  [ "$left" -gt 0 ] || return 0
  while :; do
    : > "$remaining"
    for type in $(cut -f1 "$current" | sort -u); do
      awk -F'\t' -v t="$type" '$1 == t' "$current" > "$work/batch.tsv"
      delete_batch "$work/batch.tsv" "$work/pass$pass/$type"
    done
    sort -u -t "$(printf '\t')" -k1,2 "$remaining" -o "$remaining"
    now=$(grep -c . "$remaining" || true)
    echo "  pass $pass: $((left - now)) deleted, $now still there"
    pass=$((pass + 1))
    if [ "$now" -eq 0 ] || [ "$now" -ge "$left" ] || [ "$pass" -gt "$PASSES" ]; then
      break
    fi
    cut -f1,2 "$remaining" > "$work/next.tsv"
    current="$work/next.tsv"
    left=$now
  done
  cp "$remaining" "$over"
}
awk -F'\t' -v d=" $DATA_TYPES " 'index(d, " " $1 " ") == 0' "$work/members.tsv" > "$work/first.tsv"
awk -F'\t' -v d=" $DATA_TYPES " 'index(d, " " $1 " ") > 0' "$work/members.tsv" > "$work/data.tsv"
echo "  everything but fields, objects and layouts:"
run_passes "$work/first.tsv" "$work/over-first.tsv"
echo "  fields, objects and layouts:"
before=$(grep -c . "$work/data.tsv" || true)
run_passes "$work/data.tsv" "$work/over-data.tsv"
# What stayed in the first round because a field or object still named it.
if [ -s "$work/over-first.tsv" ] && [ "$(grep -c . "$work/over-data.tsv" || true)" -lt "$before" ]; then
  cut -f1,2 "$work/over-first.tsv" > "$work/again.tsv"
  echo "  what was still there before the fields and objects went:"
  run_passes "$work/again.tsv" "$work/over-first.tsv"
fi
cat "$work/over-first.tsv" "$work/over-data.tsv" > "$remaining"
# A delete deploy can report a component deleted that stays (the Integration
# External Client App, first real run, Dec 3), so what the install made
# outside force-app is looked up again.
node scripts/lib/uninstall-manifest.js --extra | while IFS=$'\t' read -r type member; do
  grep -q "^$type	$member	" "$remaining" && continue
  if sf org list metadata --metadata-type "$type" --target-org "$ORG" --json 2>/dev/null < /dev/null \
       | sed -n '/^{/,$p' | jq -e --arg m "$member" '[.result // [] | if type == "object" then [.] else . end | .[] | .fullName] | index($m)' > /dev/null 2>&1; then
    printf '%s\t%s\t%s\n' "$type" "$member" "reported deleted, but still in the org" >> "$remaining"
  fi
done
node scripts/lib/uninstall-manifest.js --site-held "$remaining" "$work/site-held.tsv" "$work/left.tsv"
site_held=$(grep -c . "$work/site-held.tsv" || true)
metadata_left=$(grep -c . "$work/left.tsv" || true)
if [ "$site_held" -gt 0 ]; then
  echo "  kept with the offline patient portal site: $site_held component(s)"
  awk -F'\t' '{ printf "    %s %s\n", $1, $2 }' "$work/site-held.tsv"
  echo "  That includes what the site's two agents use: Salesforce keeps a published agent version's actions, and the classes, fields and objects those name."
  echo "  No API or Setup page deletes an Experience Cloud site, and Salesforce keeps what a site uses. The uninstall took the site offline; a reinstall into this org deploys over these, and a new org has none (docs/TROUBLESHOOTING.md, Uninstall)."
fi
if [ "$metadata_left" -gt 0 ]; then
  warn "$metadata_left component(s) are still in $ORG; each with Salesforce's reason:"
  awk -F'\t' '{ printf "    %s %s: %s\n", $1, $2, $3 }' "$work/left.tsv" >&2
fi
endstep

# ------------------------------------------------------------------- 7
step "7. The integration user and the portal agent's user"
apex "Deactivating the service users" <<EOF
String stamp = 'uninstalled-' + String.valueOf(System.now().getTime()) + '.';
List<User> users = [SELECT Id, Username FROM User WHERE IsActive = true AND ($SERVICE_USERS)];
for (User u : users) { u.IsActive = false; u.Username = stamp + u.Username; }
Integer done = 0;
for (Database.SaveResult r : Database.update(users, false)) { if (r.isSuccess()) done++; else System.debug('UNINSTALL a user was not deactivated: ' + r.getErrors()[0].getMessage()); }
System.debug('UNINSTALL deactivated ' + done + ' user(s)');
EOF
endstep

if [ "$metadata_left" -gt 0 ]; then
  die "Salesforce $ENV is partly uninstalled: the $metadata_left component(s) above are left. Fix what they name and run this again."
fi
if [ "$site_held" -gt 0 ]; then
  note "Salesforce $ENV is uninstalled from $ORG, except the $site_held offline portal site component(s) above, which Salesforce keeps."
  exit 0
fi
note "Salesforce $ENV is uninstalled from $ORG."
