#!/usr/bin/env bash
#
# create-spend-budget.sh - once per AWS account: the cloud-agentic-iot-monthly
# AWS budget the Home page's spend card compares this month's spend with, and
# that emails at 80% of actual spend and when the forecast passes 100%
# (docs/INSTALL-GUIDE.md, step 6; docs/SPEND-AND-LIMITS.md).
#
#   scripts/create-spend-budget.sh <env> <org alias>
#   BUDGET_USD=50 BUDGET_EMAIL=you@example.com scripts/create-spend-budget.sh Dev <org alias>
#
#   BUDGET_USD    the monthly limit in US dollars; 20 when unset
#   BUDGET_EMAIL  who the alerts go to; when unset, the email on the Salesforce
#                 user the org alias signs in as (the user the install deploys
#                 as), the same address the Integration app's contact email is
#
# scripts/install.sh runs it on every run. A budget of that name is never
# changed: a rerun leaves it, and its limit and address are edited in the
# Billing console (AWS Billing -> Budgets -> cloud-agentic-iot-monthly -> Edit),
# or by deleting it there and running this again with new values. The same
# budget can come from scripts/bootstrap-aws.sh (the pipeline accounts' stack);
# whichever runs first makes it and the other leaves it.
#
# The Budgets API is served from us-east-1 for every account. A budget without
# actions costs nothing.

set -euo pipefail
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ENV="${1:-}"
check_environment "$ENV"
ORG="${2:-${SF_TARGET_ORG:-}}"
need aws "Install the AWS CLI v2 - see docs/INSTALL.md, step 1."
need jq "It writes the budget's JSON."
BUDGET="$PROJECT-monthly"
LIMIT="${BUDGET_USD:-20}"
[[ "$LIMIT" =~ ^[0-9]+(\.[0-9]+)?$ ]] && [ "$LIMIT" != 0 ] \
  || die "BUDGET_USD must be a number of US dollars above 0, not '$LIMIT'."
EMAIL_RE='^[^@[:space:]<>&|"]+@[^@[:space:]<>&|"]+\.[^@[:space:]<>&|"]+$'

step "The spend card's budget ($BUDGET)"
account=$(aws sts get-caller-identity --query Account --output text) \
  || die "The AWS CLI has no working credentials. export AWS_PROFILE=<your profile> and sign in."

if aws budgets describe-budget --region us-east-1 --account-id "$account" --budget-name "$BUDGET" > /dev/null 2>&1; then
  limit=$(aws budgets describe-budget --region us-east-1 --account-id "$account" --budget-name "$BUDGET" \
            --query 'Budget.BudgetLimit.Amount' --output text 2>/dev/null || true)
  echo "  $BUDGET already exists in account $account (${limit:-?} USD a month): left as it is"
  endstep
  exit 0
fi

email="${BUDGET_EMAIL:-}"
if [ -z "$email" ] && [ -n "$ORG" ] && command -v sf > /dev/null 2>&1; then
  me=$(sf org display --target-org "$ORG" --json 2>/dev/null | jq -r '.result.username // empty' 2>/dev/null || true)
  if [ -n "$me" ]; then
    email=$(sf data query --target-org "$ORG" --json \
      --query "SELECT Email FROM User WHERE Username = '${me//\'/}'" 2>/dev/null \
      | jq -r '.result.records[0].Email // empty' 2>/dev/null || true)
  fi
fi
[[ "$email" =~ $EMAIL_RE ]] \
  || die "No email for the budget's alerts: the user ${ORG:+$ORG }signs in as has none, or it could not be read. Run: BUDGET_EMAIL=you@example.com scripts/create-spend-budget.sh $ENV ${ORG:-<org alias>}"

# The same budget as infra/bootstrap/github-deploy.yaml's MonthlyBudget: every
# cost before credits, refunds and tax, as a spend limit counts.
budget=$(jq -nc --arg name "$BUDGET" --arg limit "$LIMIT" '{
  BudgetName: $name, BudgetType: "COST", TimeUnit: "MONTHLY",
  BudgetLimit: {Amount: $limit, Unit: "USD"}, Metrics: ["UnblendedCost"],
  FilterExpression: {Not: {Dimensions: {Key: "RECORD_TYPE", Values: ["Credit", "Refund", "Tax"]}}}}')
alerts=$(jq -nc --arg email "$email" '[
  {Notification: {NotificationType: "ACTUAL", ComparisonOperator: "GREATER_THAN", Threshold: 80, ThresholdType: "PERCENTAGE"},
   Subscribers: [{SubscriptionType: "EMAIL", Address: $email}]},
  {Notification: {NotificationType: "FORECASTED", ComparisonOperator: "GREATER_THAN", Threshold: 100, ThresholdType: "PERCENTAGE"},
   Subscribers: [{SubscriptionType: "EMAIL", Address: $email}]}]')

if out=$(aws budgets create-budget --region us-east-1 --account-id "$account" \
           --budget "$budget" --notifications-with-subscribers "$alerts" 2>&1); then
  echo "  created $BUDGET in account $account: $LIMIT USD a month, alerts to $email"
elif [[ "$out" == *DuplicateRecord* ]]; then
  echo "  $BUDGET already exists in account $account: left as it is"
else
  printf '%s\n' "$out" >&2
  die "Could not create $BUDGET. Fix what AWS said above, then run: scripts/create-spend-budget.sh $ENV ${ORG:-<org alias>}"
fi
endstep
