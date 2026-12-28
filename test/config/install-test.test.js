'use strict';

// The install test (.github/workflows/install-test.yml) installs the project
// into a scratch org and the Test environment's own AWS account, then removes
// it again. It deletes, unattended, so these tests pin what keeps it to its
// own throwaway environment, and that its role may make every AWS call the
// install and the uninstall make: a missing right would otherwise surface as
// an AccessDenied halfway through a run, with the account left half full.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { resource, source } = require('../helpers/template');
const { root, cliCalls, cliCallsIn, actionFor, actions, allows, chainOf } = require('../helpers/iam-policy');
const { loadConfig } = require('../../scripts/lib/stack-parameters');

const WORKFLOW = '.github/workflows/install-test.yml';
const BOOTSTRAP = 'infra/bootstrap/github-deploy.yaml';
const workflow = source(WORKFLOW);
const scratchDef = JSON.parse(source('config/project-scratch-def.json'));

/** The workflow's run: blocks, as one text, for the AWS calls it makes itself. */
const runBlocks = () => workflow.split('\n').filter((l) => !/^\s*#/.test(l)).join('\n');

/** One job's text: from its two-space key to the next job's. */
const job = (name) => {
  const from = workflow.indexOf(`\n  ${name}:\n`);
  assert.ok(from > 0, `job ${name} is missing`);
  const next = workflow.slice(from + 1).search(/\n {2}[a-z-]+:\n/);
  return workflow.slice(from, next < 0 ? undefined : from + 1 + next);
};

test('it runs by hand, weekly, or on a pull request into Dev, and never on a push', () => {
  const on = workflow.slice(workflow.indexOf('\non:'), workflow.indexOf('\npermissions:'));
  assert.match(on, /workflow_dispatch:/);
  assert.match(on, /schedule:/);
  assert.match(on, /\n {2}pull_request:\n {4}branches: \[Dev\]\n {4}types: \[opened, synchronize, reopened, ready_for_review\]/);
  // pull_request_target and workflow_run would run a fork's change with the Test environment's secrets.
  assert.doesNotMatch(workflow, /pull_request_target|workflow_run/);
  assert.doesNotMatch(on, /\bpush:/);
  // A paths filter would skip the whole workflow, and a required check that never reports blocks the merge.
  assert.doesNotMatch(on, /paths(-ignore)?:/);
  // By hand or weekly: from Dev only, and weekly only once the variable says so.
  const decide = job('changes');
  assert.match(decide, /schedule\)\n\s+if \[ "\$REF_NAME" = Dev \] && \[ "\$WEEKLY" = true \]; then run=yes; fi/);
  assert.match(decide, /\*\)\n\s+if \[ "\$REF_NAME" = Dev \]; then run=yes; else echo "::error::Run the install test from Dev\."; exit 1; fi/);
});

test('a pull request is installed only from this repository, out of draft, when it changes what the install runs', () => {
  const decide = job('changes');
  assert.match(decide, /SAME_REPOSITORY: \$\{\{ github\.event\.pull_request\.head\.repo\.full_name == github\.repository \}\}/);
  // The order matters: a fork is turned away before anything else is looked at.
  const fork = decide.indexOf('if [ "$SAME_REPOSITORY" != true ]');
  const draft = decide.indexOf('elif [ "$DRAFT" = true ]');
  const files = decide.indexOf('elif git diff --name-only HEAD^1 HEAD | grep -Eq "$INSTALL_FILES"');
  assert.ok(fork > 0 && fork < draft && draft < files, 'fork, then draft, then the changed files');
  assert.equal(decide.match(/run=yes/g).length, 3, 'one run=yes each: pull request, schedule, by hand');
  // The decision job holds no credentials.
  assert.match(decide, /permissions:\n {6}contents: read\n/);
  assert.doesNotMatch(decide, /secrets\.|environment:/);

  // The files: everything the install and the uninstall read, and nothing else.
  const pattern = new RegExp(decide.match(/INSTALL_FILES='([^']+)'/)[1]);
  for (const file of ['scripts/install.sh', 'scripts/uninstall-aws.sh', 'infra/bootstrap/github-deploy.yaml', 'lambda/a/index.mjs',
    'force-app/main/default/classes/A.cls', 'config/Dev.json', 'manifest/package.xml', 'sfdx-project.json', WORKFLOW]) {
    assert.match(file, pattern, `${file} must start an install test`);
  }
  for (const file of ['docs/INSTALL.md', 'README.md', 'firmware/patient-monitor/patient-monitor.ino', 'test/config/a.test.js',
    'hardware/cases/a.stl', '.github/workflows/checks.yml', 'docs/scripts/a.md']) {
    assert.doesNotMatch(file, pattern, `${file} must not start an install test`);
  }
  // Every top-level folder scripts/install.sh names is in the pattern.
  const named = new Set([...source('scripts/install.sh').matchAll(/(?:\$REPO_ROOT|\$ROOT|\.)\/([a-z-]+)\//g)].map((m) => m[1]));
  for (const folder of named) {
    if (fs.existsSync(path.join(root, folder)) && !['docs', 'test', 'node_modules'].includes(folder)) {
      assert.match(`${folder}/x`, pattern, `scripts/install.sh uses ${folder}/, so a change there must start an install test`);
    }
  }
});

test('the credentials are behind the decision, said again for forks, and one install runs at a time', () => {
  const install = job('install-test');
  assert.match(install, /needs: \[changes, checks\]/);
  assert.match(install, /if: >-\n\s+needs\.changes\.outputs\.run == 'yes' &&\n\s+\(github\.event_name != 'pull_request' \|\| github\.event\.pull_request\.head\.repo\.full_name == github\.repository\)/);
  // On the job: a pull request that needs no install test must not queue behind one.
  assert.match(install, /\n {4}concurrency:\n {6}group: install-test\n {6}cancel-in-progress: false/);
  assert.doesNotMatch(workflow, /\nconcurrency:/);
  assert.match(job('checks'), /needs: changes\n\s+if: needs\.changes\.outputs\.run == 'yes'\n\s+uses: \.\/\.github\/workflows\/checks\.yml/);
  // Only the install job may touch the Test environment or a secret.
  for (const name of ['changes', 'checks', 'result']) {
    assert.doesNotMatch(job(name), /secrets\.|environment: /, `${name} must hold no credentials`);
  }
});

test('one check always reports: green when the install passed or none was needed, red otherwise', () => {
  const result = job('result');
  assert.match(result, /name: Install test result\n\s+needs: \[changes, checks, install-test\]\n\s+if: always\(\)/);
  assert.match(result, /permissions: \{\}/);
  const script = result.slice(result.indexOf('run: |'));
  const run = (env) => spawnSync('bash', ['-c', script.split('\n').slice(1).map((l) => l.replace(/^ {10}/, '')).join('\n')],
    { env: { PATH: process.env.PATH, ...env }, encoding: 'utf8' }).status;
  assert.equal(run({ DECIDED: 'success', NEEDED: 'no', CHECKS: 'skipped', INSTALL: 'skipped' }), 0, 'none needed');
  assert.equal(run({ DECIDED: 'success', NEEDED: 'yes', CHECKS: 'success', INSTALL: 'success' }), 0, 'passed');
  assert.equal(run({ DECIDED: 'success', NEEDED: 'yes', CHECKS: 'success', INSTALL: 'failure' }), 1, 'install failed');
  assert.equal(run({ DECIDED: 'success', NEEDED: 'yes', CHECKS: 'success', INSTALL: 'cancelled' }), 1, 'cancelled');
  assert.equal(run({ DECIDED: 'success', NEEDED: 'yes', CHECKS: 'failure', INSTALL: 'skipped' }), 1, 'checks failed');
  assert.equal(run({ DECIDED: 'failure', NEEDED: '', CHECKS: 'skipped', INSTALL: 'skipped' }), 1, 'no decision');
});

test('the Test environment lets in Dev and pull request runs, and nothing else', () => {
  const script = source('scripts/setup-github-secrets.sh');
  assert.match(script, /if \[\[ "\$ENV" == "Test" \]\]; then BRANCHES=\(Dev 'refs\/pull\/\*\/merge'\); fi/);
});

test('it works in the Test environment only, and signs in to AWS through OIDC, or with a key only when no role is set', () => {
  assert.match(workflow, /environment: Test\n/);
  assert.match(workflow, /ENVIRONMENT: Test\n/);
  assert.doesNotMatch(workflow, /environment: (Dev|Prod)\b/);
  assert.match(workflow, /AWS_SIGN_IN: \$\{\{ secrets\.AWS_ROLE_ARN != '' && 'oidc' \|\| 'key' \}\}/);
  assert.match(workflow, /if: env\.AWS_SIGN_IN == 'oidc'\n\s+uses: aws-actions\/configure-aws-credentials@v4\n\s+with:\n\s+role-to-assume: \$\{\{ secrets\.AWS_ROLE_ARN \}\}/);
  // The key appears once each, as a secret, in the step that runs only without a role.
  const keyStep = workflow.slice(workflow.indexOf("if: env.AWS_SIGN_IN == 'key'"));
  assert.match(keyStep, /^if: env\.AWS_SIGN_IN == 'key'\n\s+uses: aws-actions\/configure-aws-credentials@v4\n\s+with:\n\s+aws-access-key-id: \$\{\{ secrets\.AWS_ACCESS_KEY_ID \}\}\n\s+aws-secret-access-key: \$\{\{ secrets\.AWS_SECRET_ACCESS_KEY \}\}/);
  assert.equal(runBlocks().match(/AWS_ACCESS_KEY_ID/g).length, 1);
  assert.equal(runBlocks().match(/AWS_SECRET_ACCESS_KEY/g).length, 1);
  assert.doesNotMatch(workflow, /sfdx-url|SFDX_AUTH_URL/);
  assert.match(workflow, /id-token: write/);
});

test('the AWS project key is made by a person, goes straight into GitHub and is never shown', () => {
  const script = source('scripts/setup-github-secrets.sh');
  const fn = script.slice(script.indexOf('function set_install_test_key()'), script.indexOf('\n}\n', script.indexOf('function set_install_test_key()')));
  assert.match(fn, /key=\$\(aws iam create-access-key --user-name "\$INSTALL_TEST_USER" --output json\)/);
  assert.match(fn, /jq -r '\.AccessKey\.SecretAccessKey' <<< "\$key" \| tr -d '\\n' \| gh secret set AWS_SECRET_ACCESS_KEY --env "\$ENV"/);
  // Nothing echoes the key or writes it to a file.
  for (const line of fn.split('\n').filter((l) => /\$key|SecretAccessKey/.test(l))) {
    assert.doesNotMatch(line, /echo|printf|>\s*[^&]|tee/, line.trim());
  }
  assert.match(fn, /unset key/);
  // The template never makes a key, so none can surface in a stack output.
  assert.doesNotMatch(source(BOOTSTRAP), /AWS::IAM::AccessKey/);
});

test('it installs and uninstalls the Test environment, and always cleans up', () => {
  assert.match(workflow, /scripts\/install\.sh "\$ENVIRONMENT"/);
  assert.match(workflow, /scripts\/uninstall\.sh "\$ENVIRONMENT" --yes/);
  // Before the install too: an earlier run that died leaves the account full.
  const steps = runBlocks();
  assert.ok(steps.indexOf('scripts/uninstall-aws.sh "$ENVIRONMENT" --yes') < steps.indexOf('scripts/install.sh'));
  for (const step of ['Uninstall - both sides', 'Verify - nothing of the project', 'Delete the scratch org', 'Report', 'Remove key material']) {
    const block = workflow.slice(workflow.indexOf(`name: ${step}`));
    assert.match(block.slice(0, block.indexOf('run:')), /if: always\(\)/, `${step} must run after a failure too`);
  }
  // A scratch org that outlives a lost run still goes after a day.
  assert.match(workflow, /sf org create scratch [^\n]*\n?[^\n]*--duration-days 1/);
  assert.match(workflow, /--definition-file "\$SCRATCH_DEF"/);
  assert.match(workflow, /SCRATCH_DEF: config\/project-scratch-def\.json/);
  // A Dev Hub signed in to through an External Client App: without these the signup fails with C-1016.
  assert.match(workflow, /SF_SCRATCH_SIGNUP_CONNECTED_APP: PlatformCLI/);
  assert.match(workflow, /SF_SCRATCH_SIGNUP_CALLBACK_URL: http:\/\/localhost:1717\/OauthRedirect/);
});

test('every Quick Install Guide step 3 switch is in the scratch org definition', () => {
  const features = scratchDef.features.map((f) => f.toLowerCase());
  const settings = scratchDef.settings;
  // Einstein and Agentforce
  assert.ok(features.includes('einstein1aiplatform'));
  assert.equal(settings.einsteinGptSettings.enableEinsteinGptPlatform, true);
  assert.equal(settings.agentPlatformSettings.enableAgentPlatform, true);
  // Person Accounts
  assert.ok(features.includes('personaccounts'));
  // Digital Experiences, with standard external profiles for user creation
  assert.ok(features.includes('communities'));
  assert.equal(settings.communitiesSettings.enableNetworksEnabled, true);
  assert.equal(settings.communitiesSettings.enableOotbProfExtUserOpsEnable, true);
  // Omni-Channel (force-app has queue routing configs) and Messaging
  assert.equal(settings.omniChannelSettings.enableOmniChannel, true);
  assert.ok(features.includes('livemessage'));
  assert.equal(settings.liveMessageSettings.enableLiveMessage, true);
  assert.equal(scratchDef.edition, 'Developer');
  // The step 3 table is what the definition stands in for: a new row there
  // needs a line here. The Profiles row (Dec 4) is part of Person Accounts:
  // the Person Account record type on your profile, which the
  // PersonAccounts feature stands in for.
  const step3 = source('docs/INSTALL.md').split('<a id="step-3"></a>')[1].split('<a id="step-4"></a>')[0];
  const rows = step3.split('\n').filter((l) => /^\| \*\*/.test(l)).length;
  assert.equal(rows, 7, 'docs/INSTALL.md step 3 changed: switch the new feature on in config/project-scratch-def.json too');
});

test('the scratch org asks for no Data Cloud: only a Partner Business Org Dev Hub can have it', () => {
  const features = scratchDef.features.map((f) => f.toLowerCase());
  assert.ok(!features.some((f) => f.startsWith('customerdataplatform')));
  assert.ok(!('customerDataPlatformSettings' in scratchDef.settings));
});

test('Test installs with Dev\'s settings and has no config file of its own', () => {
  assert.ok(!fs.existsSync(path.join(root, 'config/Test.json')), 'Test uses config/Dev.json; one current version of each setting');
  assert.deepEqual(loadConfig('Test'), loadConfig('Dev'));
  const run = spawnSync('bash', ['-c', 'source scripts/lib/common.sh; config_file Test; echo; config_file Prod'], { cwd: root, encoding: 'utf8' });
  assert.equal(run.stdout, 'config/Dev.json\nconfig/Prod.json');
});

test('the uninstall runs in CI for Test only, and in CI only on a scratch org', () => {
  const guard = (env) => spawnSync('bash', ['-c', `source scripts/lib/common.sh; source scripts/lib/uninstall.sh; uninstall_guard ${env}`],
    { cwd: root, encoding: 'utf8', env: { ...process.env, GITHUB_ACTIONS: 'true' } }).status;
  assert.equal(guard('Test'), 0);
  assert.notEqual(guard('Dev'), 0);
  assert.notEqual(guard('Prod'), 0);
  assert.match(source('scripts/uninstall-salesforce.sh'), /\nrequire_scratch_org_in_ci "\$ORG"\n/);
  // uninstall-aws.sh compares the account's label with the environment it was given.
  assert.match(source('scripts/uninstall-aws.sh'), /case "\$label" in\n\s+"\$ENV"\) ;;/);
});

// What the Test role may do: DeployPolicy (with NoUsers, which the Test role's
// tag lifts) plus InstallTestPolicy.
const testRole = () => {
  const deploy = resource(BOOTSTRAP, 'DeployPolicy').Properties.PolicyDocument.Statement;
  const extra = resource(BOOTSTRAP, 'InstallTestPolicy').Properties.PolicyDocument.Statement;
  return actions([...deploy, ...extra], ['NoUsers']);
};

// Calls the install or uninstall makes that the Test role is not given, and why
// they are never reached in the install test.
const NEVER_IN_THE_TEST = {
  'budgets:ModifyBudget': "the Test account's bootstrap stack owns the budget, so create-spend-budget.sh and uninstall-aws.sh leave it",
  'iam:CreateAccessKey': 'create-salesforce-caller.sh stops in CI before it makes a key, so no key reaches a log',
};

test('the Test role may make every AWS call the install, the uninstall and the workflow make', () => {
  const role = testRole();
  const scripts = new Set(['install.sh', ...chainOf('install.sh'), 'uninstall.sh', ...chainOf('uninstall.sh')]);
  // Stops in CI before its first AWS call (the test below pins that).
  scripts.delete('create-salesforce-caller.sh');
  const calls = new Set([...scripts].flatMap((s) => [...cliCalls(`scripts/${s}`)]));
  for (const call of cliCallsIn(runBlocks())) calls.add(call);
  assert.ok(calls.size > 40, `found only ${calls.size} calls; the scan is reading nothing`);
  const missing = [...new Set([...calls].map(actionFor))]
    .filter((action) => !(action in NEVER_IN_THE_TEST))
    .filter((action) => !allows(role, action));
  assert.deepEqual(missing, [], `Add these to InstallTestPolicy in ${BOOTSTRAP}`);
});

test('create-salesforce-caller.sh stops in CI before any AWS call, so no access key is ever made there', () => {
  const lines = source('scripts/create-salesforce-caller.sh').split('\n').filter((l) => !/^\s*#/.test(l));
  const stop = lines.findIndex((l) => /^in_ci && die /.test(l));
  const firstCall = lines.findIndex((l) => /(?:^|[\s($`])aws [a-z]/.test(l) && !/^need /.test(l));
  assert.ok(stop > 0 && stop < firstCall);
});

test('only the Test role or the Test user is tagged to lift NoUsers, and the extra policy exists only in a Test account', () => {
  const text = source(BOOTSTRAP);
  assert.match(text, /IsInstallTest: !Equals \[!Ref Environment, Test\]/);
  assert.match(text, /Key: cloud-agentic-iot-install-test\n\s+Value: !If \[IsInstallTest, 'true', 'false'\]/);
  const noUsers = resource(BOOTSTRAP, 'DeployPolicy').Properties.PolicyDocument.Statement.find((s) => s.Sid === 'NoUsers');
  assert.equal(noUsers.Effect, 'Deny');
  assert.deepEqual(noUsers.Condition, { StringNotEquals: { 'aws:PrincipalTag/cloud-agentic-iot-install-test': 'true' } });
  const extra = resource(BOOTSTRAP, 'InstallTestPolicy');
  assert.equal(extra.Condition, 'IsInstallTest');
  // In an AWS project the same two policies go to the user instead of the role.
  const user = resource(BOOTSTRAP, 'InstallTestUser');
  assert.equal(user.Condition, 'CreateInstallTestUser');
  assert.match(text, /CreateInstallTestUser: !And\n\s+- !Condition IsInstallTest\n\s+- !Not \[!Condition CreateGitHub\]/);
  // Not cloud-agentic-iot-*: InstallUsers must not reach it.
  assert.equal(user.Properties.UserName, 'github-actions-install-test');
  assert.deepEqual(user.Properties.Tags, [{ Key: 'cloud-agentic-iot-install-test', Value: 'true' }]);
  assert.ok(!('LoginProfile' in user.Properties), 'no console password');
  for (const name of ['DeployPolicy', 'InstallTestPolicy']) {
    const props = resource(BOOTSTRAP, name).Properties;
    assert.deepEqual(props.Users, { '!If': ['CreateInstallTestUser', ['!Ref InstallTestUser'], '!Ref AWS::NoValue'] }, name);
    assert.deepEqual(props.Roles, { '!If': ['CreateGitHub', ['!Ref DeployRole'], '!Ref AWS::NoValue'] }, name);
  }
  for (const statement of extra.Properties.PolicyDocument.Statement) {
    for (const on of [].concat(statement.Resource)) {
      assert.match(on, /:(user|budget|parameter)\/cloud-agentic-iot(\/\*|-\*)?'?$/, `${statement.Sid}: ${on}`);
    }
  }
});

test('every step the workflow runs is one a script on a laptop runs too', () => {
  // The install test proves the scripts, so it must not grow its own install.
  const scripts = [...runBlocks().matchAll(/scripts\/([a-z0-9-]+\.sh)/g)].map(([, s]) => s);
  assert.deepEqual([...new Set(scripts)].sort(), ['install.sh', 'uninstall-aws.sh', 'uninstall.sh']);
  for (const s of scripts) assert.ok(fs.existsSync(path.join(root, 'scripts', s)));
});
