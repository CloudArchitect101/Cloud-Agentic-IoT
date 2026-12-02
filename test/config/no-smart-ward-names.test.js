'use strict';

// Dec 2: Vitaly found the old "Smart Ward" names confusing next to the
// product's name. The step 11 MCP connection is now `cloud-agentic-iot`, its
// AWS profile `cloud-agentic-iot-mcp`, the MCP server's title and the sample
// procedures' note say Cloud Agentic IoT. This keeps the old name out of the
// repo, except the dated history rows in docs/TROUBLESHOOTING.md and the
// Slack workspace example, which test/config/slack-app-names.test.js covers.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const path = require('node:path');

const root = path.join(__dirname, '../..');
const SELF = 'test/config/no-smart-ward-names.test.js';

test('no file names "Smart Ward" or the smart-ward connection any more', () => {
  let out = '';
  try {
    out = execFileSync('git', ['grep', '-niE', 'smart[ _-]?ward', '--', '.', `:!${SELF}`, ':!docs/TROUBLESHOOTING.md'],
      { cwd: root, encoding: 'utf8' });
  } catch (e) {
    if (e.status !== 1) throw e; // 1 = no match
  }
  const hits = out.split('\n').filter(Boolean).filter((l) => !/Smart Ward Demo/.test(l));
  assert.deepEqual(hits, [], `old names found:\n${hits.join('\n')}`);
});

test('the step 11 connection and profile use the Cloud Agentic IoT names', () => {
  const fs = require('node:fs');
  const install = fs.readFileSync(path.join(root, 'docs/INSTALL.md'), 'utf8');
  assert.match(install, /claude mcp add cloud-agentic-iot -- uvx mcp-proxy-for-aws-cli@latest/);
  const guard = fs.readFileSync(path.join(root, 'docs/GUARDRAILS-AND-MCP.md'), 'utf8');
  assert.match(guard, /\[profile cloud-agentic-iot-mcp\]/);
});

test('the MCP server introduces itself as Cloud Agentic IoT', () => {
  const fs = require('node:fs');
  const src = fs.readFileSync(path.join(root, 'lambda/mcp-server/index.js'), 'utf8');
  assert.match(src, /serverInfo: \{ name: 'cloud-agentic-iot', title: 'Cloud Agentic IoT'/);
});
