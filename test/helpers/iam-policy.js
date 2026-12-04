'use strict';

/*
 * Shared by the tests that check an IAM policy against the scripts that run
 * under it (test/config/deploy-policy.test.js, test/config/install-test.test.js)
 * and the tests that follow which scripts the install runs
 * (test/config/uninstall-coverage.test.js).
 */

const fs = require('node:fs');
const path = require('node:path');
const { listOf, source } = require('./template');

const root = path.join(__dirname, '../..');

// CLI commands whose IAM action is not their name in PascalCase.
const ACTION_OF = {
  's3 cp': 's3:PutObject',
  's3api head-object': 's3:GetObject',
  's3api head-bucket': 's3:ListBucket',
  's3api list-objects-v2': 's3:ListBucket',
  's3api list-object-versions': 's3:ListBucketVersions',
  's3api list-buckets': 's3:ListAllMyBuckets',
  's3api get-bucket-location': 's3:GetBucketLocation',
  's3api delete-objects': 's3:DeleteObject',
  'lambda wait': 'lambda:GetFunctionConfiguration',
  'lambda invoke': 'lambda:InvokeFunction',
  'cloudformation deploy': 'cloudformation:CreateChangeSet',
  'cloudformation wait': 'cloudformation:DescribeStacks',
  'iot list-job-executions-for-job': 'iot:ListJobExecutionsForJob',
  'budgets describe-budget': 'budgets:ViewBudget',
  'budgets create-budget': 'budgets:ModifyBudget',
  'budgets delete-budget': 'budgets:ModifyBudget',
};
// Not calls to AWS at all.
const NOT_CALLS = new Set(['configure get']);

const pascal = (command) => command.split('-').map((word) => word[0].toUpperCase() + word.slice(1)).join('');

/** Every "aws <service> <command>" in a text, outside comment lines. */
function cliCallsIn(text) {
  const calls = new Set();
  for (const line of text.split('\n')) {
    if (/^\s*#/.test(line)) continue;
    for (const [, service, command] of line.matchAll(/(?:^|[\s($`])aws ([a-z0-9]+) ([a-z0-9-]+)/g)) {
      if (!NOT_CALLS.has(`${service} ${command}`)) calls.add(`${service} ${command}`);
    }
  }
  return calls;
}

/** Every "aws <service> <command>" a script runs, outside comments. */
const cliCalls = (file) => cliCallsIn(source(file));

function actionFor(call) {
  if (ACTION_OF[call]) return ACTION_OF[call];
  const [service, command] = call.split(' ');
  return `${service === 's3api' ? 's3' : service}:${pascal(command)}`;
}

const matches = (pattern, action) => new RegExp(`^${pattern.replace(/[.+?^${}()|[\]\\]/g, '\\$&').replace(/\*/g, '.*')}$`, 'i').test(action);

/**
 * The Allow and Deny action patterns of a policy's statements. A Deny on
 * particular resources (the bootstrap stack) does not deny the action
 * everywhere, so only Denies on every resource count here. A Deny whose Sid
 * is in `lifted` is left out: the caller has shown its condition does not
 * hold for the principal in question.
 */
function actions(statements, lifted = []) {
  const allow = [];
  const deny = [];
  for (const statement of statements) {
    if (statement.Effect !== 'Deny') allow.push(...listOf(statement.Action));
    else if (lifted.includes(statement.Sid)) continue;
    else if (listOf(statement.Resource).includes('*')) deny.push(...listOf(statement.Action));
  }
  return { allow, deny };
}

const allows = ({ allow, deny }, action) => allow.some((p) => matches(p, action)) && !deny.some((p) => matches(p, action));

/** The scripts a script runs: "$scripts/x.sh" anywhere, or scripts/x.sh at a command's start. */
function runs(file) {
  const code = source(`scripts/${file}`).split('\n').filter((l) => !/^\s*#/.test(l)).join('\n');
  const found = new Set();
  for (const line of code.split('\n')) {
    for (const m of line.matchAll(/"\$scripts\/([a-z0-9-]+\.sh)"/g)) found.add(m[1]);
    const start = line.match(/^\s*(?:[A-Z_]+=\S+\s+)*scripts\/([a-z0-9-]+\.sh)\b/);
    if (start) found.add(start[1]);
  }
  found.delete(file);
  return found;
}

/** Every script a script runs, directly or through another, itself left out. */
function chainOf(file) {
  const seen = new Set();
  const queue = [...runs(file)];
  while (queue.length) {
    const s = queue.shift();
    if (seen.has(s)) continue;
    seen.add(s);
    queue.push(...runs(s));
  }
  return seen;
}

module.exports = { root, cliCalls, cliCallsIn, actionFor, matches, actions, allows, runs, chainOf };
