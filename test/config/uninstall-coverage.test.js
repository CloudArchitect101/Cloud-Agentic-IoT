'use strict';

// Every change to what the install makes comes with the matching change to the
// uninstall (Vitaly, Dec 3). These tests fail when the install starts making
// something the uninstall was not told about: a new script in the install's
// chain, a new kind of AWS or Salesforce record a script creates, a new
// scheduled job, agent or template, or an AWS name outside the project's
// prefix (the uninstall finds AWS resources by that prefix). The fix is to
// teach scripts/uninstall-aws.sh or scripts/uninstall-salesforce.sh to remove
// it, then list it below.

const test = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const { EXTRA } = require('../../scripts/lib/uninstall-manifest');

const ROOT = path.join(__dirname, '../..');
const read = (f) => fs.readFileSync(path.join(ROOT, f), 'utf8');
const code = (f) => read(f).split('\n').filter((l) => !/^\s*#/.test(l)).join('\n');
const UNINSTALL_AWS = read('scripts/uninstall-aws.sh');
const UNINSTALL_SF = read('scripts/uninstall-salesforce.sh');

// Each script the install runs, directly or through another, and where the
// uninstall undoes what it makes.
const UNDONE_BY = {
  'check.sh': 'nothing: local tests only',
  'firmware.sh': 'nothing: check.sh builds the firmware on this computer',
  'seed-ssm.sh': 'uninstall-aws.sh step 6 (every /cloud-agentic-iot parameter)',
  'deploy-aws.sh': 'uninstall-aws.sh steps 2 to 4 and 6 (stacks, buckets, log groups, parameters)',
  'index-sops.sh': 'uninstall-aws.sh step 2 (the index bucket, emptied)',
  'deploy-salesforce.sh': 'uninstall-salesforce.sh step 6 (all of force-app)',
  'deploy-integration-app.sh': 'uninstall-salesforce.sh step 6 (uninstall-manifest.js EXTRA)',
  'bootstrap-salesforce.sh': 'uninstall-salesforce.sh step 6 (bootstrap/salesforce)',
  'publish-agent.sh': 'uninstall-salesforce.sh steps 2 and 6 (Bot Patient_Care_Agent)',
  'publish-portal-agent.sh': 'uninstall-salesforce.sh steps 2 and 6 (Bot Patient_Portal_Agent)',
  'deploy-portal-routing.sh': 'uninstall-salesforce.sh step 6 (Flow Route_Patient_Portal_Chat)',
  'setup-integration-user.sh': 'uninstall-salesforce.sh step 7 (integration user)',
  'setup-portal-agent.sh': 'uninstall-salesforce.sh step 7 (portal agent user)',
  'assign-portal-guest-user.sh': 'uninstall-salesforce.sh step 4 (permission set assignments)',
  'assign-care-team-queue.sh': 'uninstall-salesforce.sh step 4 (Care_Team_Queue members)',
  'create-salesforce-caller.sh': 'uninstall-aws.sh step 5 (the caller IAM user, its policy and keys)',
  'create-spend-budget.sh': 'uninstall-aws.sh step 6 (the cloud-agentic-iot-monthly budget, unless the bootstrap stack owns it)',
  'assign-data-cloud-user.sh': "kept: Data Cloud User is Salesforce's own permission set",
  'setup-sample-person.sh': 'uninstall-salesforce.sh steps 4 and 5 (role, portal login, accounts)',
};

/** The scripts a script runs: "$scripts/x.sh" anywhere, or scripts/x.sh at a command's start. */
function runs(file) {
  const found = new Set();
  for (const line of code(`scripts/${file}`).split('\n')) {
    for (const m of line.matchAll(/"\$scripts\/([a-z0-9-]+\.sh)"/g)) found.add(m[1]);
    const start = line.match(/^\s*(?:[A-Z_]+=\S+\s+)*scripts\/([a-z0-9-]+\.sh)\b/);
    if (start) found.add(start[1]);
  }
  found.delete(file);
  return found;
}

function installChain() {
  const seen = new Set();
  const queue = [...runs('install.sh')];
  while (queue.length) {
    const s = queue.shift();
    if (seen.has(s)) continue;
    seen.add(s);
    queue.push(...runs(s));
  }
  return seen;
}

test('every script the install runs says where the uninstall undoes it', () => {
  const chain = installChain();
  const missing = [...chain].filter((s) => !(s in UNDONE_BY));
  assert.deepStrictEqual(missing, [],
    'scripts/install.sh now runs these: make the uninstall remove what they make, then add them to UNDONE_BY');
  const stale = Object.keys(UNDONE_BY).filter((s) => !chain.has(s));
  assert.deepStrictEqual(stale, [], 'no longer run by the install: drop them from UNDONE_BY');
});

test('the AWS calls that make something are the kinds the uninstall removes', () => {
  // command -> how the uninstall finds what it made
  const known = {
    'iam create-user': 'DATA_CLOUD_READER_USER / the patient-vitals stack parameter; SalesforceCallerUserName',
    'iam put-user-policy': 'goes with the user (step 5 deletes its inline policies)',
    'iam create-access-key': 'goes with the user (step 5 deletes its keys)',
    'logs create-log-group': 'the /aws/lambda/cloud-agentic-iot- prefix',
    'logs put-retention-policy': 'goes with the log group',
    'ssm put-parameter': 'the /cloud-agentic-iot path',
    'lambda update-function-code': 'goes with the stack',
    's3 cp': 'goes with the bucket',
    'budgets create-budget': 'the budget cloud-agentic-iot-monthly, by name',
  };
  const found = new Set();
  for (const s of [...installChain(), 'install.sh']) {
    for (const m of code(`scripts/${s}`).matchAll(/\baws ([a-z0-9-]+) (create-[a-z-]+|put-[a-z-]+|register-[a-z-]+|update-function-code|cp)\b/g)) {
      found.add(`${m[1]} ${m[2]}`);
    }
  }
  assert.ok(found.has('iam create-user') && found.has('ssm put-parameter'), 'the scan finds the calls it should');
  const unknown = [...found].filter((c) => !(c in known));
  assert.deepStrictEqual(unknown, [], 'the install makes these in AWS: teach scripts/uninstall-aws.sh to remove them, then list them here');
  assert.match(UNINSTALL_AWS, /aws budgets delete-budget .*--budget-name "\$budget"/);
  assert.ok(read('scripts/create-spend-budget.sh').includes('BUDGET="$PROJECT-monthly"') && UNINSTALL_AWS.includes('BUDGET="$PROJECT-monthly"'),
    'the install and the uninstall name the same budget');
});

test('the Salesforce records the install creates are the kinds the uninstall removes', () => {
  const known = ['Account', 'User', 'PermissionSetAssignment', 'PermissionSetLicenseAssign', 'GroupMember'];
  const found = new Set();
  for (const s of [...installChain(), 'install.sh']) {
    for (const m of code(`scripts/${s}`).matchAll(/--sobject\s+([A-Za-z_]+)/g)) found.add(m[1]);
    for (const m of code(`scripts/${s}`).matchAll(/insert new ([A-Za-z_]+)\(/g)) found.add(m[1]);
  }
  assert.ok(found.has('User') && found.has('Account'), 'the scan finds the records it should');
  const unknown = [...found].filter((o) => !known.includes(o));
  assert.deepStrictEqual(unknown, [], 'the install creates these records: teach scripts/uninstall-salesforce.sh to remove them, then list them here');
  for (const kind of ['IsPortalEnabled', 'PermissionSetAssignment', 'FROM Account WHERE', 'UserRoleId', 'FROM GroupMember WHERE']) {
    assert.ok(UNINSTALL_SF.includes(kind), `uninstall-salesforce.sh no longer handles ${kind}`);
  }
});

test('every scheduled job the install starts is unscheduled by name', () => {
  for (const s of [...installChain(), 'install.sh']) {
    for (const m of code(`scripts/${s}`).matchAll(/System\.schedule\('([^']+)'/g)) {
      assert.ok(UNINSTALL_SF.includes(`CronJobDetail.Name = '${m[1]}'`), `${s} schedules "${m[1]}": unschedule it in uninstall-salesforce.sh`);
    }
  }
});

test('every user the install names is deactivated', () => {
  const names = [];
  for (const s of [...installChain(), 'install.sh']) {
    for (const m of code(`scripts/${s}`).matchAll(/user="([a-z-]+)\.\$/g)) {
      names.push(m[1]);
      assert.ok(UNINSTALL_SF.includes(`'${m[1]}.$org15@%'`), `${s} makes ${m[1]}.<org>@ users: deactivate them in uninstall-salesforce.sh`);
    }
  }
  assert.ok(names.includes('integration') && names.includes('portal-agent'), 'the scan finds the users it should');
});

test('every agent and template the install deploys outside force-app is on the delete list', () => {
  const extra = EXTRA.map(([t, m]) => `${t}:${m}`);
  for (const [file, re, type] of [
    ['scripts/publish-agent.sh', /AGENT="\$\{2:-([A-Za-z_]+)\}"/, 'Bot'],
    ['scripts/publish-portal-agent.sh', /BUNDLE=([A-Za-z_]+)/, 'Bot'],
    ['scripts/deploy-integration-app.sh', /APP=([A-Za-z_]+)/, 'ExternalClientApplication'],
  ]) {
    const name = read(file).match(re)[1];
    assert.ok(extra.includes(`${type}:${name}`), `${file} makes ${type} ${name}: add it to EXTRA in scripts/lib/uninstall-manifest.js`);
  }
  for (const f of fs.readdirSync(path.join(ROOT, 'salesforce-templates/portal-routing'))) {
    const name = f.replace(/\.flow$/, '');
    assert.ok(extra.includes(`Flow:${name}`), `salesforce-templates/portal-routing/${f}: add Flow ${name} to EXTRA`);
  }
});

test('every AWS name a template or script sets begins with the prefix the uninstall finds by', () => {
  const templates = [];
  const walk = (dir) => {
    for (const e of fs.readdirSync(path.join(ROOT, dir), { withFileTypes: true })) {
      if (e.name === 'node_modules') continue;
      const p = path.join(dir, e.name);
      if (e.isDirectory()) walk(p);
      else if (e.name === 'cloudformation.yaml') templates.push(p);
    }
  };
  walk('infra');
  walk('lambda');
  const bad = [];
  for (const t of templates) {
    for (const m of read(t).matchAll(/^\s+(BucketName|LogGroupName): *(.+)$/gm)) {
      const v = m[2].replace(/^!Sub\s+/, '').replace(/['"]/g, '').trim();
      if (v.startsWith('!')) continue;   // a reference to another resource
      if (!/^(cloud-agentic-iot-|\/cloud-agentic-iot\/|\/aws\/lambda\/cloud-agentic-iot-)/.test(v)) bad.push(`${t}: ${m[1]} ${v}`);
    }
  }
  assert.deepStrictEqual(bad, [], 'scripts/uninstall-aws.sh only finds names that begin with cloud-agentic-iot');
  assert.match(UNINSTALL_AWS, /starts_with\(Name, '\$PROJECT-'\)/);
  assert.match(UNINSTALL_AWS, /get-parameters-by-path --path "\/\$PROJECT"/);
});
