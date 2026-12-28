'use strict';

// ConnectApi.CdpQuery does not compile in an org without Data Cloud (the
// install test's scratch org, Dec 28), and a class that fails to compile takes
// every class that names it along. So one class names the type, nothing names
// that class, and the deploy can leave it out.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.join(__dirname, '..', '..');
const dir = path.join(root, 'force-app/main/default');
const ONLY = 'DataCloudConnectQuerier';

function files(d) {
  return fs.readdirSync(d, { withFileTypes: true }).flatMap((e) => {
    if (e.name === 'node_modules' || e.name === 'dist') return [];
    const full = path.join(d, e.name);
    return e.isDirectory() ? files(full) : [full];
  });
}

test('only DataCloudConnectQuerier names a Data Cloud ConnectApi type', () => {
  const classes = files(path.join(dir, 'classes')).filter((f) => /\.(cls|trigger)$/.test(f));
  for (const file of classes) {
    const code = fs.readFileSync(file, 'utf8').split('\n').filter((l) => !/^\s*(\/\/|\*|\/\*)/.test(l)).join('\n');
    if (path.basename(file) === `${ONLY}.cls`) {
      assert.match(code, /ConnectApi\.CdpQuery\./);
    } else {
      assert.doesNotMatch(code, /ConnectApi\.Cdp/, `${path.basename(file)} would not compile in an org without Data Cloud`);
    }
  }
});

test('nothing names DataCloudConnectQuerier except as text, so leaving it out breaks nothing', () => {
  for (const file of files(dir)) {
    if (path.basename(file).startsWith(`${ONLY}.cls`)) continue;
    if (!/\.(cls|trigger|xml|js|html|agent)$/.test(file)) continue;
    const text = fs.readFileSync(file, 'utf8');
    for (const line of text.split('\n').filter((l) => l.includes(ONLY))) {
      assert.match(line, new RegExp(`'${ONLY}'|^\\s*(//|\\*|/\\*)`), `${path.relative(root, file)}: ${line.trim()}`);
    }
  }
});

test('the deploy leaves the class out only when the org itself says the type is missing', () => {
  const script = fs.readFileSync(path.join(root, 'scripts/deploy-salesforce.sh'), 'utf8');
  // The class itself, not its input type (which compiles everywhere), and never run.
  assert.ok(script.includes("printf 'if (false) { ConnectApi.CdpQuery.queryAnsiSql(new ConnectApi.CdpQueryInput()); }\\n' | sf apex run --target-org \"$org\" --json"));
  assert.ok(script.includes('Type is not visible: ConnectApi\\\\.CdpQuery|Invalid type: ConnectApi\\\\.CdpQuery'));
  assert.match(script, /<members>DataCloudConnectQuerier<\\\/members>\/d/);
});

// The same kind of order problem: on an org without the agent, the deploy
// holds back the permission set that opens it, and tests assign that set.
test('the Apex tests a first install puts off run right after the agent\'s permission set deploys', () => {
  const deploy = fs.readFileSync(path.join(root, 'scripts/deploy-salesforce.sh'), 'utf8');
  assert.match(deploy, /if \[ "\$RUN_TESTS" = "yes" \] && \[ "\$\{#waiting_sets\[@\]\}" -gt 0 \]; then\n {2}TESTS_AFTER_PUBLISH=yes/);
  const publish = fs.readFileSync(path.join(root, 'scripts/publish-agent.sh'), 'utf8');
  const setsIn = publish.indexOf('sf project deploy start "${metadata[@]}"');
  const tests = publish.indexOf('sf apex run test --test-level RunLocalTests --target-org "$org"');
  assert.ok(setsIn > 0 && tests > setsIn, 'the tests run after the permission sets are in');
  // Only where the deploy would have run them, and only when a set was new.
  assert.match(publish, /if \[ "\$\{#new_sets\[@\]\}" -gt 0 \] && \{ in_ci \|\| \[ "\$ENV" = "Prod" \] \|\| \[ "\$\{RUN_TESTS:-\}" = "yes" \]; \}; then/);
});
