#!/usr/bin/env bash
#
# create-salesforce-caller.sh - the IAM user Salesforce signs its calls to AWS
# with, and its access key (docs/INSTALL-GUIDE.md, step 7a):
#
#   scripts/create-salesforce-caller.sh Dev                 make what is missing
#   NEW_KEY=yes scripts/create-salesforce-caller.sh Dev     replace a lost key
#
# The user (SalesforceCallerUserName in config/<env>.json) may only assume the
# queue-relay stack's SalesforceCallerRole: its one inline policy says so, and
# is written again on every run, so it always names the role the stack has now.
# The access key is made only when the user has none, and its secret is shown
# here once, on this terminal: type it into Salesforce Setup (step 7b) and
# nowhere else. It is never written to a file, SSM or a log. A rerun leaves a
# user that already has a key alone. With NEW_KEY=yes the old key(s) are
# deleted and a new one is shown: Salesforce's calls fail until you type it.
#
# scripts/install.sh runs it after the AWS deploy. The pipeline's deploy
# identities may not create users or keys (NoBillingNoUsers in
# scripts/aws-project-policy.json), so in a regular account run it as an
# identity that may. scripts/uninstall-aws.sh deletes the user, its policy and
# its keys.

set -euo pipefail
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ENV="${1:-}"
check_environment "$ENV"
in_ci && die "Never in CI: it shows an access key's secret, which would land in the log."
need aws "Install the AWS CLI v2 - see docs/INSTALL.md, step 1."
need jq "It reads the config and the CLI's JSON output."
cd "$REPO_ROOT"
CALLER=$(jq -r '.stacks["queue-relay"].SalesforceCallerUserName // empty' "$(config_file "$ENV")")
[[ "$CALLER" =~ ^[A-Za-z0-9+=,.@_-]+$ ]] || die "$(config_file "$ENV") names no valid SalesforceCallerUserName."
POLICY=assume-salesforce-caller-role

step "Salesforce's caller: IAM user $CALLER"
role=$(stack_output "$(stack_name queue-relay "$ENV")" SalesforceCallerRoleArn)
case "$role" in
  arn:aws*:iam::*:role/*) ;;
  *) die "The $(stack_name queue-relay "$ENV") stack has no SalesforceCallerRoleArn output yet: deploy AWS first (scripts/install.sh $ENV), then run this again." ;;
esac
echo "  role it may assume: $role"

if aws iam get-user --user-name "$CALLER" > /dev/null 2>&1; then
  echo "  the user exists"
elif out=$(aws iam create-user --user-name "$CALLER" 2>&1 > /dev/null); then
  echo "  created the user"
else
  printf '%s\n' "$out" >&2
  die "Could not create $CALLER. In a regular account the deploy identity may not make users: run this as one that may (docs/INSTALL-GUIDE.md, step 7a)."
fi

document=$(jq -nc --arg role "$role" '{Version: "2012-10-17", Statement: [{Effect: "Allow", Action: "sts:AssumeRole", Resource: $role}]}')
aws iam put-user-policy --user-name "$CALLER" --policy-name "$POLICY" --policy-document "$document"
echo "  its only permission: sts:AssumeRole on that role"

keys=$(aws iam list-access-keys --user-name "$CALLER" --query 'AccessKeyMetadata[].AccessKeyId' --output text | tr '\t' '\n' | sed '/^None$/d;/^$/d')
if [ -n "$keys" ] && [ "${NEW_KEY:-}" != "yes" ]; then
  echo "  it already has access key $(paste -sd, - <<< "$keys"): left as it is. Its secret was shown once, when it was made."
  echo "  Lost it? Run NEW_KEY=yes scripts/create-salesforce-caller.sh $ENV, then type the new key in step 7b."
  endstep
  exit 0
fi
for k in $keys; do
  aws iam delete-access-key --user-name "$CALLER" --access-key-id "$k"
  echo "  deleted the old access key $k"
done

key=$(aws iam create-access-key --user-name "$CALLER" --output json) \
  || die "Could not create an access key for $CALLER. Run this as an identity that may (docs/INSTALL-GUIDE.md, step 7a)."
endstep
# On the terminal only, once. Typed into Setup in step 7b, nowhere else.
printf '\n\033[1m== Step 7b: type these into Salesforce now. The secret is not shown again.\033[0m\n'
printf '  %-34s %s\n' "STS Access Key" "$(jq -r '.AccessKey.AccessKeyId' <<< "$key")"
printf '  %-34s %s\n' "STS Access Secret" "$(jq -r '.AccessKey.SecretAccessKey' <<< "$key")"
printf '  %-34s %s\n' "IAM Role ARN (principal)" "$role"
unset key
