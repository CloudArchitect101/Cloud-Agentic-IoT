# shellcheck shell=bash
#
# setup-values.sh - the table of values the Setup steps after step 6 ask for.
# Sourced, after lib/common.sh, by scripts/install.sh, which ends with it, and
# by scripts/show-setup-values.sh, which prints it again on its own. One copy,
# so the two always print the same thing. Never run on its own. Kept out of
# common.sh because the pipeline sources that, and the pipeline's deploy role
# may not read IAM users (test/config/deploy-policy.test.js).

# print_setup_values <env>: read from the stacks and IAM. Read-only. It prints
# no secret: the caller key's secret exists only in the one answer AWS gave
# when the key was made (scripts/create-salesforce-caller.sh), so its line
# says how to get a new key.
print_setup_values() {
  local env="$1" caller="" keys=""
  step "Values for the Setup steps"
  if [ -f "$REPO_ROOT/$(config_file "$env")" ]; then
    caller=$(jq -r '.stacks["queue-relay"].SalesforceCallerUserName // empty' "$REPO_ROOT/$(config_file "$env")")
  fi
  # Not in CI: the pipeline's deploy role reads no IAM users, and CI never
  # makes the key (create-salesforce-caller.sh refuses to run there).
  if [ -n "$caller" ] && ! in_ci; then
    keys=$(aws iam list-access-keys --user-name "$caller" --query 'AccessKeyMetadata[].AccessKeyId' --output text 2>/dev/null \
      | tr '\t' '\n' | sed '/^None$/d;/^$/d' | paste -sd, - || true)
  fi
  _setup_value "Step 7b, STS Access Key"         "${keys:-(not made yet)}"
  _setup_value "Step 7b, STS Access Secret"      "shown once, when the key was made"
  _setup_stack_value "Step 7b, IAM Role ARN"     queue-relay        SalesforceCallerRoleArn "$env"
  _setup_stack_value "Step 8a, Slack Request URL" slack-integration SlackCommandsUrl "$env"
  _setup_stack_value "Step 9, Data Cloud bucket" patient-vitals     ArchiveBucketName "$env"
  _setup_stack_value "Step 9, Data Cloud folder" patient-vitals     DataCloudFolder "$env"
  _setup_stack_value "Step 11, MCP endpoint"     mcp-server         McpServerEndpoint "$env"
  _setup_stack_value "Step 11, MCP client role"  mcp-server         McpClientRoleArn "$env"
  printf '  Lost the secret? NEW_KEY=yes scripts/create-salesforce-caller.sh %s makes a new key and shows it once: type both into step 7b again.\n' "$env"
  endstep
}
_setup_value() { printf '  %-34s %s\n' "$1" "$2"; }
_setup_stack_value() {   # _setup_stack_value <label> <stack dir> <output key> <env>
  local value
  value=$(stack_output "$(stack_name "$2" "$4")" "$3")
  [ "$value" != "None" ] || value=""   # the CLI's text output for an output the stack lacks
  _setup_value "$1" "${value:-(not deployed)}"
}
