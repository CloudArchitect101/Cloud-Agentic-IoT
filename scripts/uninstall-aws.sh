#!/usr/bin/env bash
#
# uninstall-aws.sh - remove from one environment's AWS account what
# scripts/install.sh made there, and the data the project kept since:
#
#   AWS_PROFILE=test-cloud-agentic-iot scripts/uninstall-aws.sh Dev
#   AWS_PROFILE=test-cloud-agentic-iot scripts/uninstall-aws.sh Dev --plan
#
# scripts/uninstall.sh runs this and scripts/uninstall-salesforce.sh together,
# with one question for both; run this one alone to clear only the account.
#
# First it lists what it found, deleting nothing, then it asks you to type
# "uninstall <env>". In order:
#   1. the boards' identities: every Thing in the project's Thing Groups or
#      holding a certificate with the cloud-agentic-iot-device policy, the
#      way lambda/device-teardown does it (detach the policies and the Thing,
#      deactivate the certificate, delete it, then the Thing). Done here, not
#      through that function, so a rerun works after its stack is gone;
#   2. the project's S3 buckets, emptied, every version included: readings,
#      firmware, SOP index, provisioning bundles;
#   3. every cloud-agentic-iot-*-<env> CloudFormation stack, all at once (no
#      stack imports another's outputs), and each waited for;
#   4. the buckets the stacks keep on purpose (readings and firmware), and the
#      Lambda and IoT rule log groups the deploy made outside the stacks;
#   5. the IAM users the install made, with their access keys and policies:
#      the one Data Cloud read the bucket as (DATA_CLOUD_READER_USER, the
#      patient-vitals stack's parameter, or the install's default name), and
#      the one Salesforce signs its calls with (SalesforceCallerUserName);
#   6. the budget cloud-agentic-iot-monthly that scripts/create-spend-budget.sh
#      made, then every SSM parameter under /cloud-agentic-iot: the Salesforce settings,
#      the org pairing, the deployed commits, and last the account's
#      environment label.
#
# Kept: the cloud-agentic-iot-bootstrap-<env> stack (the GitHub deploy role,
# and the budget when that stack made it, once per account by
# scripts/bootstrap-aws.sh for the pipelines, not by the install), IoT jobs
# from OTA updates (no charge once done), and anything not named cloud-agentic-iot.
#
# It only touches names that begin with cloud-agentic-iot, in the account's
# Region, in an account labelled with this environment (or not labelled at all:
# a partial install, or a rerun after the label went). Safe to run again: each
# step looks for what is still there. Never Prod, never in CI except the
# install test (Test, scripts/lib/uninstall.sh).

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
need aws "Install the AWS CLI v2 - see docs/INSTALL.md, step 1."
need jq "It reads the CLI's JSON output."
cd "$REPO_ROOT"
aws_whoami

# The label, read only: assert_aws_environment would write it on an account
# without one, and an uninstall never adds anything.
if label=$(aws ssm get-parameter --name "$ENV_PARAM" --query Parameter.Value --output text 2>&1); then
  case "$label" in
    "$ENV") ;;
    Prod) die "AWS account $AWS_ACCOUNT_ID is labelled Prod. The uninstall never removes Prod. Check AWS_PROFILE." ;;
    *) die "AWS account $AWS_ACCOUNT_ID is labelled '$label', not $ENV. Check AWS_PROFILE. Nothing was deleted." ;;
  esac
elif [[ "$label" == *ParameterNotFound* ]]; then
  warn "AWS account $AWS_ACCOUNT_ID has no environment label ($ENV_PARAM): a partial install, or an uninstall that already ran. Only $PROJECT names are looked at."
else
  die "Could not read $ENV_PARAM, so this account's environment is unknown: $label"
fi

DEVICE_POLICY=cloud-agentic-iot-device
BOOTSTRAP_STACK=$(stack_name bootstrap "$ENV")
GROUPS_DECLARED=$(grep -h 'ThingGroupName:' infra/ota/cloudformation.yaml | sed 's/.*ThingGroupName:[[:space:]]*//' | tr -d '\r"' | sort -u)

# ------------------------------------------------------------- discovery
stacks=$(aws cloudformation list-stacks --output text \
  --query "StackSummaries[?StackStatus!='DELETE_COMPLETE' && starts_with(StackName, '$PROJECT-') && ends_with(StackName, '-$ENV')].[StackName,StackStatus]" \
  | awk -v keep="$BOOTSTRAP_STACK" 'NF == 2 && $1 != keep { print $1 "\t" $2 }' | sort -u)
busy=$(awk -F'\t' '$2 ~ /_IN_PROGRESS$/ && $2 != "DELETE_IN_PROGRESS" && $2 != "REVIEW_IN_PROGRESS" { print $1 " (" $2 ")" }' <<< "$stacks")
[ -z "$busy" ] || die "These stacks are still changing: $busy. Wait until they finish (a deploy, or a rollback), then run this again. Nothing was deleted."
stack_names=$(cut -f1 <<< "$stacks" | words)

things=$(
  for g in $GROUPS_DECLARED; do
    aws iot list-things-in-thing-group --thing-group-name "$g" --recursive --query things --output text 2>/dev/null | words || true
  done
  for cert in $(aws iot list-targets-for-policy --policy-name "$DEVICE_POLICY" --query targets --output text 2>/dev/null | words || true); do
    aws iot list-principal-things --principal "$cert" --query things --output text 2>/dev/null | words || true
  done | sort -u
)
things=$(words <<< "$things" | sort -u)
certs=$(aws iot list-targets-for-policy --policy-name "$DEVICE_POLICY" --query targets --output text 2>/dev/null | words || true)

# A function, not inline: bash 3.2 (macOS) reads a case pattern's ")" inside
# $( ) as the end of the substitution.
bucket_region() {   # bucket_region <bucket>: its Region, us-east-1 spelled out
  local where
  where=$(aws s3api get-bucket-location --bucket "$1" --query LocationConstraint --output text 2>/dev/null || true)
  case "$where" in
    None|null|"") echo us-east-1 ;;
    EU) echo eu-west-1 ;;
    *) echo "$where" ;;
  esac
}
buckets=$(for b in $(aws s3api list-buckets --query "Buckets[?starts_with(Name, '$PROJECT-')].Name" --output text | words); do
  if [ "$(bucket_region "$b")" = "$AWS_REGION" ]; then echo "$b"; fi
done | sort -u)

log_groups=$(for prefix in "/aws/lambda/$PROJECT-" "/$PROJECT/"; do
  aws logs describe-log-groups --log-group-name-prefix "$prefix" --query 'logGroups[].logGroupName' --output text | words
done | sort -u)

reader="${DATA_CLOUD_READER_USER:-}"
if [ -z "$reader" ]; then
  reader=$(aws cloudformation describe-stacks --stack-name "$(stack_name patient-vitals "$ENV")" \
    --query "Stacks[0].Parameters[?ParameterKey=='DataCloudReaderUserName'].ParameterValue" --output text 2>/dev/null | words || true)
fi
[ -n "$reader" ] && [ "$reader" != None ] || reader=$DATA_CLOUD_READER_DEFAULT   # the install's default name
if [ -n "$reader" ] && ! aws iam get-user --user-name "$reader" > /dev/null 2>&1; then reader=""; fi
# The IAM user Salesforce signs its calls with (scripts/create-salesforce-caller.sh).
caller=$(jq -r '.stacks["queue-relay"].SalesforceCallerUserName // empty' "$(config_file "$ENV")" 2>/dev/null || true)
if [ -n "$caller" ] && ! aws iam get-user --user-name "$caller" > /dev/null 2>&1; then caller=""; fi
iam_users=$(printf '%s\n%s\n' "$reader" "$caller" | sed '/^$/d' | sort -u)

# The spend card's budget, unless the bootstrap stack made it (then it is kept
# with that stack). Budgets are served from us-east-1 for every account.
BUDGET="$PROJECT-monthly"
budget=""
if aws budgets describe-budget --region us-east-1 --account-id "$AWS_ACCOUNT_ID" --budget-name "$BUDGET" > /dev/null 2>&1 \
   && ! aws cloudformation describe-stack-resource --stack-name "$BOOTSTRAP_STACK" --logical-resource-id MonthlyBudget > /dev/null 2>&1; then
  budget=$BUDGET
fi

params=$(aws ssm get-parameters-by-path --path "/$PROJECT" --recursive --query 'Parameters[].Name' --output text | words | sort -u)

# ------------------------------------------------------------------ plan
listed() {   # listed <title> <names>
  printf '  %-30s %s\n' "$1" "$(grep -c . <<< "$2" || true)"
  sed -e '/^$/d' -e 's/^/      /' <<< "$2"
}
step "AWS: what will be removed from account $AWS_ACCOUNT_ID in $AWS_REGION ($ENV)"
listed "Boards (Things)" "$things"
listed "Device certificates" "$certs"
listed "S3 buckets, emptied, deleted" "$buckets"
listed "CloudFormation stacks" "$stack_names"
listed "Log groups" "$log_groups"
listed "IAM users (Data Cloud, caller)" "$iam_users"
listed "Spend budget" "$budget"
listed "SSM parameters" "$params"
echo "  Kept: $BOOTSTRAP_STACK (GitHub deploy role, and the budget when it made it), OTA job history, anything not named $PROJECT."
endstep

[ "$UNINSTALL_MODE" = plan ] && exit 0
confirm_uninstall "$ENV"
failures=0

# ------------------------------------------------------------------- 1
retire_certificate() {   # retire_certificate <cert ARN> [the Thing it just left]
  local cert="$1" id="${1##*/}" others p
  case "$cert" in arn:aws:iot:*:cert/*) ;; *) return 0 ;; esac
  others=$(aws iot list-principal-things --principal "$cert" --query things --output text 2>/dev/null | words | grep -vx "${2:-}" || true)
  if [ -n "$others" ]; then
    echo "  kept certificate $id: $(tr '\n' ' ' <<< "$others")still use it"
    return 0
  fi
  for p in $(aws iot list-attached-policies --target "$cert" --query 'policies[].policyName' --output text 2>/dev/null | words); do
    aws iot detach-policy --policy-name "$p" --target "$cert"
  done
  aws iot update-certificate --certificate-id "$id" --new-status INACTIVE 2>/dev/null || true
  if retry aws iot delete-certificate --certificate-id "$id" 2>/dev/null; then
    echo "  deleted certificate $id"
  else
    warn "Could not delete certificate $id yet (AWS may still be detaching it). Run this again."
    failures=$((failures + 1))
  fi
}

step "1. The boards' identities"
for thing in $things; do
  for cert in $(aws iot list-thing-principals --thing-name "$thing" --query principals --output text 2>/dev/null | words); do
    aws iot detach-thing-principal --thing-name "$thing" --principal "$cert"
    retire_certificate "$cert" "$thing"
  done
  if retry aws iot delete-thing --thing-name "$thing" 2>/dev/null; then
    echo "  deleted Thing $thing"
  else
    warn "Could not delete Thing $thing yet. Run this again."
    failures=$((failures + 1))
  fi
done
# Certificates with the device policy and no Thing: a provisioning that
# stopped halfway. The stack cannot delete the policy while they hold it.
for cert in $(aws iot list-targets-for-policy --policy-name "$DEVICE_POLICY" --query targets --output text 2>/dev/null | words || true); do
  retire_certificate "$cert"
done
endstep

# ------------------------------------------------------------------- 2
empty_bucket() {   # empty_bucket <bucket>: every object and every version
  local b="$1" batch n total=0
  while :; do
    batch=$(aws s3api list-object-versions --bucket "$b" --max-items 500 --output json 2>/dev/null \
      | jq -c '{Objects: ([(.Versions // [])[], (.DeleteMarkers // [])[]] | map({Key, VersionId})), Quiet: true}') || return 0
    n=$(jq '.Objects | length' <<< "$batch")
    [ "$n" -gt 0 ] || break
    aws s3api delete-objects --bucket "$b" --delete "$batch" > /dev/null
    total=$((total + n))
  done
  echo "  emptied $b ($total object version(s))"
}

step "2. Empty the buckets"
for b in $buckets; do empty_bucket "$b"; done
endstep

# ------------------------------------------------------------------- 3
step "3. The stacks"
for s in $stack_names; do
  aws cloudformation delete-stack --stack-name "$s"
  echo "  deleting $s"
done
for s in $stack_names; do
  if aws cloudformation wait stack-delete-complete --stack-name "$s" 2>/dev/null; then
    echo "  deleted $s"
  else
    reason=$(aws cloudformation describe-stack-events --stack-name "$s" --output text \
      --query "StackEvents[?ResourceStatus=='DELETE_FAILED'] | [0].[LogicalResourceId,ResourceStatusReason]" 2>/dev/null || true)
    warn "$s was not deleted: ${reason:-see its events in the CloudFormation console}. Run this again; it retries."
    failures=$((failures + 1))
  fi
done
endstep

# ------------------------------------------------------------------- 4
step "4. Kept buckets and log groups"
for b in $buckets; do
  aws s3api head-bucket --bucket "$b" > /dev/null 2>&1 || continue
  empty_bucket "$b"
  if aws s3api delete-bucket --bucket "$b"; then echo "  deleted bucket $b"; else failures=$((failures + 1)); fi
done
for g in $(for prefix in "/aws/lambda/$PROJECT-" "/$PROJECT/"; do
             aws logs describe-log-groups --log-group-name-prefix "$prefix" --query 'logGroups[].logGroupName' --output text | words
           done | sort -u); do
  if aws logs delete-log-group --log-group-name "$g"; then echo "  deleted log group $g"; else failures=$((failures + 1)); fi
done
endstep

# ------------------------------------------------------------------- 5
for user in $iam_users; do
  step "5. IAM user $user"
  for k in $(aws iam list-access-keys --user-name "$user" --query 'AccessKeyMetadata[].AccessKeyId' --output text | words); do
    aws iam delete-access-key --user-name "$user" --access-key-id "$k"
  done
  aws iam delete-login-profile --user-name "$user" 2>/dev/null || true
  for p in $(aws iam list-attached-user-policies --user-name "$user" --query 'AttachedPolicies[].PolicyArn' --output text | words); do
    aws iam detach-user-policy --user-name "$user" --policy-arn "$p"
  done
  for p in $(aws iam list-user-policies --user-name "$user" --query PolicyNames --output text | words); do
    aws iam delete-user-policy --user-name "$user" --policy-name "$p"
  done
  for g in $(aws iam list-groups-for-user --user-name "$user" --query 'Groups[].GroupName' --output text | words); do
    aws iam remove-user-from-group --user-name "$user" --group-name "$g"
  done
  if aws iam delete-user --user-name "$user"; then echo "  deleted"; else failures=$((failures + 1)); fi
  endstep
done

# ------------------------------------------------------------------- 6
step "6. The spend budget and SSM parameters"
if [ -n "$budget" ]; then
  if aws budgets delete-budget --region us-east-1 --account-id "$AWS_ACCOUNT_ID" --budget-name "$budget"; then
    echo "  deleted budget $budget"
  else
    failures=$((failures + 1))
  fi
fi
# The label last: while anything else is left, a rerun still finds this
# account labelled, and still refuses the wrong one.
rest=$(grep -vx "$ENV_PARAM" <<< "$params" || true)
batch=()
flush() {
  [ "${#batch[@]}" -gt 0 ] || return 0
  aws ssm delete-parameters --names "${batch[@]}" > /dev/null
  echo "  deleted ${#batch[@]} parameter(s)"
  batch=()
}
for p in $rest; do
  batch+=("$p")
  [ "${#batch[@]}" -lt 10 ] || flush
done
flush
if [ "$failures" -eq 0 ] && grep -qx "$ENV_PARAM" <<< "$params"; then
  aws ssm delete-parameter --name "$ENV_PARAM"
  echo "  deleted $ENV_PARAM (the account's environment label)"
fi
endstep

if [ "$failures" -gt 0 ]; then
  die "AWS $ENV is partly uninstalled: $failures step(s) above did not finish. Run this again; it picks up what is left."
fi
note "AWS $ENV is uninstalled from account $AWS_ACCOUNT_ID ($AWS_REGION)."
