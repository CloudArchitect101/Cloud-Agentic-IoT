'use strict';

// Nov 30: Vitaly, reading the Quick Install Guide's tools table ("uv ... MCP
// server (step 11)"), asked whether any doc explains how that MCP server
// works on his computer. The Detailed Install Guide now has a fold-out on
// what `uvx` downloads and where, what the proxy can do, its cost, and how to
// check and remove it. These checks keep that section, and keep step 11a on
// AWS's version-pinned proxy, signing for Lambda, with honest wording about
// where the server is added.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.join(__dirname, '../..');
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');

/** The text of one "## N." step, up to the next step heading. */
function step(text, n) {
  const start = text.indexOf(`\n## ${n}. `);
  assert.ok(start >= 0, `no step ${n}`);
  const next = text.indexOf('\n## ', start + 1);
  return text.slice(start, next < 0 ? undefined : next);
}

/** The fold-out explaining the connection on your computer. */
function foldOut() {
  const guide = read('docs/INSTALL-GUIDE.md');
  const start = guide.indexOf('<a id="mcp-on-your-computer"></a>');
  assert.ok(start >= 0, 'INSTALL-GUIDE.md has the mcp-on-your-computer anchor');
  const end = guide.indexOf('</details>', start);
  assert.ok(end > start, 'the fold-out is closed');
  return guide.slice(start, end);
}

test('step 11a adds the version-pinned MCP Proxy for AWS, signing for Lambda', () => {
  const s = step(read('docs/INSTALL.md'), 11);
  const add = s.match(/claude mcp add cloud-agentic-iot -- (.+\\\n.+)/);
  assert.ok(add, 'step 11a has the claude mcp add line');
  const line = add[1].replace(/\\\n\s*/, ' ');
  // The -cli build freezes every dependency; the bare package does not.
  assert.match(line, /uvx mcp-proxy-for-aws-cli@/);
  // A function URL is signed for lambda; the proxy's own examples sign for other services.
  assert.match(line, /--service lambda/);
  assert.match(line, /--region "\$REGION"/);
  assert.match(line, /--profile "\$NAME"/);
});

test('step 11a says it is added in the repo folder, since claude mcp add defaults to local scope', () => {
  const s = step(read('docs/INSTALL.md'), 11);
  assert.doesNotMatch(s, /claude mcp add[^\n]*--scope/, 'local scope is kept on purpose');
  const label = s.slice(0, s.indexOf('claude mcp add')).split('\n').filter((l) => /into your terminal/i.test(l)).pop();
  assert.match(label, /in the repo folder/i);
  assert.doesNotMatch(label, /per computer/i);
});

test('the Detailed Install Guide explains how the connection runs on your computer', () => {
  const f = foldOut();
  assert.match(f, /<details markdown="1">/, 'kramdown needs markdown="1" on the fold-out');
  const covers = {
    'nothing is installed in AWS': /Nothing in step 11a is installed in AWS/,
    'what claude mcp add writes and its scope': /~\/\.claude\.json[\s\S]*local\*\* scope/,
    'the package and where it comes from': /mcp-proxy-for-aws-cli[\s\S]*PyPI[\s\S]*Apache-2\.0/,
    'the Python it may download': /Python 3\.11/,
    'where the download goes': /uv cache dir[\s\S]*uv python dir/,
    'credentials stay on the computer': /credentials never leave your computer/,
    'what Claude can do': /three tools/,
    'least privilege': /McpClientRole/,
    'read-only option': /--read-only/,
    'telemetry': /telemetry/i,
    'cost': /\*\*Cost\.\*\*[\s\S]*free/,
    'how to check it': /claude mcp list/,
    'how to remove it': /claude mcp remove cloud-agentic-iot[\s\S]*uv cache clean mcp-proxy-for-aws-cli/,
  };
  for (const [what, re] of Object.entries(covers)) assert.match(f, re, `the fold-out covers ${what}`);
});

test('the tools tables and Troubleshooting point at the explanation', () => {
  assert.match(read('docs/INSTALL.md'), /\| uv \| latest \| `brew install uv` \| MCP server \(step 11\) \|/);
  const t = read('docs/TROUBLESHOOTING.md');
  assert.match(t, /INSTALL-GUIDE\.md#mcp-on-your-computer/);
  assert.match(t, /\| 11 \| `claude mcp list` shows no `cloud-agentic-iot` \|/);
});
