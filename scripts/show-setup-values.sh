#!/usr/bin/env bash
#
# show-setup-values.sh - print again the values scripts/install.sh ends with
# (docs/INSTALL-GUIDE.md, step 6), for when that output scrolled away or the
# terminal was closed. No need to run the install again:
#
#   scripts/show-setup-values.sh Dev
#
# Read-only: it reads the stacks' outputs and the caller user's access key ID,
# and changes nothing in AWS or Salesforce. It prints no secret. The caller
# key's secret was shown once, when scripts/create-salesforce-caller.sh made
# it, and AWS can't show it again: the table names the command that makes a
# new key. The table itself is print_setup_values in lib/setup-values.sh, the same
# code install.sh prints with, so the two always match.
#
# It reads the AWS account your profile points at: in a new terminal, export
# AWS_PROFILE first (docs/INSTALL.md, the resume lines).

set -euo pipefail
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
# shellcheck source=lib/setup-values.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/setup-values.sh"

ENV="${1:-}"
check_environment "$ENV"
need aws "Install the AWS CLI v2 - see docs/INSTALL.md, step 1."
need jq "It reads the config and the CLI's JSON output."
cd "$REPO_ROOT"
account=$(aws sts get-caller-identity --query Account --output text 2>/dev/null) \
  || die "AWS did not answer. Sign in first: aws login --profile \"\${AWS_PROFILE:-test-cloud-agentic-iot}\" (docs/INSTALL.md, step 4)."
echo "AWS account $account, profile ${AWS_PROFILE:-default}, environment $ENV"
print_setup_values "$ENV"
