'use strict';

// Dec 2: Vitaly found the Slack names "Smart Ward Demo" (workspace) and
// "Ward Bot" (app) confusing next to the product's name. The install guides
// named the workspace `Cloud Agentic IoT APP` and the app
// `Cloud Agentic IoT BOT`. Dec 3: Vitaly renamed them again, so the
// workspace is `Cloud Agentic IoT` and the Slack app `Cloud Agentic IoT APP`.
// These checks keep the old names out of the docs a reader follows, and the
// two guides naming the same workspace and app.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (f) => fs.readFileSync(path.join(__dirname, '../../docs', f), 'utf8');
const DOCS = ['INSTALL.md', 'INSTALL-GUIDE.md', 'SETUP.md', 'TRY-IT.md'];

test('the install docs no longer name the Slack workspace or app with the old names', () => {
  for (const f of DOCS) {
    const t = read(f);
    assert.doesNotMatch(t, /Ward Bot/i, `${f} still says "Ward Bot"`);
    assert.doesNotMatch(t, /Smart Ward Demo/i, `${f} still says "Smart Ward Demo"`);
    assert.doesNotMatch(t, /Cloud Agentic IoT BOT/, `${f} still says "Cloud Agentic IoT BOT"`);
    assert.doesNotMatch(t, /workspace[^\n]{0,40}`Cloud Agentic IoT APP`/i, `${f} still names the workspace "Cloud Agentic IoT APP"`);
  }
});

test('Quick Install step 5 names the workspace and the app', () => {
  const t = read('INSTALL.md');
  const step5 = t.slice(t.indexOf('<a id="step-5"></a>'), t.indexOf('<a id="step-6"></a>'));
  assert.match(step5, /name it `Cloud Agentic IoT`, and enter your name/);
  assert.match(step5, /name `Cloud Agentic IoT APP`, pick your workspace/);
});

test('Quick Install step 8a opens the same app by its new name', () => {
  const t = read('INSTALL.md');
  const step8 = t.slice(t.indexOf('<a id="step-8"></a>'), t.indexOf('<a id="step-9"></a>'));
  assert.match(step8, /api\.slack\.com\/apps\]\(https:\/\/api\.slack\.com\/apps\) → \*\*Cloud Agentic IoT APP\*\*/);
});

test('the Detailed Install Guide step 5 names the same workspace and app', () => {
  const t = read('INSTALL-GUIDE.md');
  assert.match(t, /workspace of your own, `Cloud Agentic IoT`, and the Slack app `Cloud Agentic IoT APP` in it/);
});

test('Slack app names fit Slack limits (app name at most 35 characters)', () => {
  assert.ok('Cloud Agentic IoT APP'.length <= 35);
});
