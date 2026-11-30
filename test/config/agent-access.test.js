'use strict';

// A permission set that opens an agent (<agentAccesses>) cannot deploy until
// the org has that agent, and agents are published, not deployed. On an empty
// org the first deploy failed on it ("In field: botDefinition - no Bot named
// Patient_Care_Agent found", Nov 30). These checks keep the fix in place:
//   1. scripts/lib/agent-access.js finds every such set and the agents it opens.
//   2. Every agent a set opens is an Agent Script bundle in the repo, which
//      scripts/publish-agent.sh can publish (no hand-made agent to wait for).
//   3. Its strip leaves those sets and the bundles out of a deploy manifest.
//   4. The scripts use it: deploy-salesforce.sh holds the sets back while the
//      agent is missing, publish-agent.sh deploys them after publishing, and
//      install.sh assigns the agent's set only after the publish.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');

const root = path.join(__dirname, '../..');
const forceApp = path.join(root, 'force-app');
const lib = path.join(root, 'scripts/lib/agent-access.js');
const { agentAccessSets, agentsOpenedBy, stripFromManifest } = require(lib);

const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');

test('finds every permission set that opens an agent, by reading the files', () => {
  const dir = path.join(forceApp, 'main/default/permissionsets');
  const byGrep = fs.readdirSync(dir)
    .filter((f) => /<agentAccesses>/.test(fs.readFileSync(path.join(dir, f), 'utf8').replace(/<!--[\s\S]*?-->/g, '')))
    .map((f) => f.replace('.permissionset-meta.xml', ''))
    .sort();
  assert.deepEqual(agentAccessSets(forceApp).map((s) => s.name).sort(), byGrep);
  assert.ok(byGrep.includes('Patient_Care_Agent'), 'Patient_Care_Agent opens the staff agent');
});

test('every agent a permission set opens is an Agent Script bundle the repo publishes', () => {
  const bundles = fs.readdirSync(path.join(forceApp, 'main/default/aiAuthoringBundles'));
  for (const set of agentAccessSets(forceApp)) {
    for (const agent of set.agents) {
      assert.ok(bundles.includes(agent), `${set.name} opens ${agent}, which has no aiAuthoringBundles/${agent}`);
    }
  }
});

test('reads agent names, ignoring commented-out blocks', () => {
  const xml = `<PermissionSet>
    <!-- <agentAccesses><agentName>Old_Agent</agentName><enabled>true</enabled></agentAccesses> -->
    <agentAccesses>
        <agentName>Patient_Care_Agent</agentName>
        <enabled>true</enabled>
    </agentAccesses>
  </PermissionSet>`;
  assert.deepEqual(agentsOpenedBy(xml), ['Patient_Care_Agent']);
  assert.deepEqual(agentsOpenedBy('<PermissionSet><label>x</label></PermissionSet>'), []);
});

const MANIFEST = `<?xml version="1.0" encoding="UTF-8"?>
<Package xmlns="http://soap.sforce.com/2006/04/metadata">
    <types>
        <members>Patient_Care_Agent</members>
        <members>Patient_Portal_Agent</members>
        <name>AiAuthoringBundle</name>
    </types>
    <types>
        <members>Device_Integration</members>
        <members>Patient_Care_Agent</members>
        <members>Patient_Care_Agent_Extra</members>
        <name>PermissionSet</name>
    </types>
    <version>67.0</version>
</Package>
`;

test('strip leaves out the bundles and only the permission sets named', () => {
  const out = stripFromManifest(MANIFEST, ['Patient_Care_Agent']);
  assert.doesNotMatch(out, /AiAuthoringBundle/);
  assert.match(out, /<members>Device_Integration<\/members>/);
  assert.match(out, /<members>Patient_Care_Agent_Extra<\/members>/, 'a longer name that starts the same stays');
  assert.doesNotMatch(out, /<members>Patient_Care_Agent<\/members>/);
  assert.match(out, /<version>67\.0<\/version>/);
});

test('strip removes a PermissionSet type left with no members, and keeps all sets when none is named', () => {
  const only = MANIFEST.replace(/\s*<members>(Device_Integration|Patient_Care_Agent_Extra)<\/members>/g, '');
  assert.doesNotMatch(stripFromManifest(only, ['Patient_Care_Agent']), /PermissionSet/);
  assert.match(stripFromManifest(MANIFEST, []), /<members>Patient_Care_Agent<\/members>/);
});

test('the command line lists and strips the same way', () => {
  const listed = execFileSync('node', [lib, 'list', forceApp], { encoding: 'utf8' }).trim().split('\n');
  assert.ok(listed.includes('Patient_Care_Agent Patient_Care_Agent'), listed.join('\n'));
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'agent-access-'));
  const file = path.join(dir, 'package.xml');
  fs.writeFileSync(file, MANIFEST);
  execFileSync('node', [lib, 'strip', file, 'Patient_Care_Agent']);
  assert.equal(fs.readFileSync(file, 'utf8'), stripFromManifest(MANIFEST, ['Patient_Care_Agent']));
  fs.rmSync(dir, { recursive: true });
});

test('the deploy holds the sets back, the publish deploys them, the install assigns after the publish', () => {
  const deploy = read('scripts/deploy-salesforce.sh');
  assert.match(deploy, /agent-access\.js list force-app/);
  assert.match(deploy, /agent-access\.js strip "\$manifest_dir\/package\.xml"/);
  assert.match(deploy, /sf_agent_exists "\$org"/);

  const publish = read('scripts/publish-agent.sh');
  assert.match(publish, /agent-access\.js list force-app/);
  assert.match(publish, /--metadata "PermissionSet:\$set"/);
  assert.ok(publish.indexOf('sf agent activate') < publish.indexOf('PermissionSet:$set'),
    'the permission sets deploy after the agent is published and active');

  const install = read('scripts/install.sh');
  const loop = install.match(/^for set in ([^;]+); do/m);
  assert.ok(loop, 'install.sh assigns its permission sets in one loop');
  assert.doesNotMatch(loop[1], /Patient_Care_Agent/, 'assigned before the agent exists, the set is not there yet');
  assert.ok(install.indexOf('publish-agent.sh') < install.indexOf('assign Patient_Care_Agent'),
    'Patient_Care_Agent is assigned after the agent is published');
});
