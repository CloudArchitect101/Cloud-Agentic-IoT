'use strict';

// Nov 19: Vitaly found the Quick install unclear about what to paste into the
// terminal: a block mixed a fill-in value with a loop, and some sf commands
// named no org, so a new terminal could send them to the wrong one. These
// checks keep every command block in docs/INSTALL.md (also the Pages site's
// Quick install) labelled, its fill-in values quoted, and every org named.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const file = path.join(__dirname, '../../docs/INSTALL.md');
const lines = fs.readFileSync(file, 'utf8').split('\n');
// "> " for a block inside a callout, spaces for one inside a list item.
const bare = (line) => line.replace(/^(\s*>\s?)+/, '').trim();

function blocks() {
  const found = [];
  for (let i = 0; i < lines.length; i++) {
    if (bare(lines[i]) !== '```bash') continue;
    const start = i;
    const body = [];
    for (i++; i < lines.length && bare(lines[i]) !== '```'; i++) body.push(bare(lines[i]));
    found.push({ line: start + 1, body });
  }
  return found;
}

// Lines joined across a trailing backslash, comments dropped.
function commands(body) {
  const joined = body.join('\n').replace(/\\\n/g, ' ');
  return joined.split('\n').map((l) => l.replace(/\s+#.*$/, '')).filter((l) => l.trim());
}

test('the Quick install has command blocks to check', () => {
  assert.ok(blocks().length >= 20, `only ${blocks().length} bash blocks found`);
});

test('every command block says it goes into the terminal, just above it', () => {
  for (const { line } of blocks()) {
    const before = [];
    for (let j = line - 2; j >= 0 && before.length < 3; j--) {
      if (bare(lines[j])) before.push(bare(lines[j]));
    }
    assert.ok(before.some((l) => /into your terminal/i.test(l)),
      `docs/INSTALL.md:${line}: no "Paste into your terminal" line above this block`);
  }
});

test('every sf command that talks to an org names it', () => {
  for (const { line, body } of blocks()) {
    for (const command of commands(body)) {
      for (const part of command.split('|')) {
        const sf = part.trim();
        if (!/^sf\s/.test(sf) || /^sf org login\b/.test(sf)) continue;
        assert.match(sf, /--target-org\s/, `docs/INSTALL.md:${line}: ${sf}`);
      }
    }
  }
});

test('a value to fill in sits between quotes, so the shell never reads its < > as a redirect', () => {
  for (const { line, body } of blocks()) {
    for (const command of commands(body)) {
      const unquoted = command.replace(/'[^']*'/g, "''").replace(/"(?:[^"\\]|\\.)*"/g, '""');
      assert.doesNotMatch(unquoted, /<[A-Za-z][^>]*>/, `docs/INSTALL.md:${line}: ${command}`);
    }
  }
});

test('no command block loops over permission sets: one line each is easier to read and rerun', () => {
  for (const { line, body } of blocks()) {
    assert.ok(!body.some((l) => /^for\s/.test(l)), `docs/INSTALL.md:${line}: a for loop`);
  }
});

// Vitaly, Nov 27: the Quick install is one straight path that deploys
// everything, with no choices and no failure branches. Recovery notes live in
// docs/TROUBLESHOOTING.md (#install-steps), the why in docs/INSTALL-GUIDE.md.
test('the Quick install reads as one straight path: no optional steps, choices or failure branches', () => {
  const text = fs.readFileSync(file, 'utf8');
  const banned = [
    /\boptional\b/i, /(?<!\*\*)\bskip (this|it|if|without)\b/i, /\(skip /i, /\bif you (want|wish|plan|prefer)\b/i,
    /\bBy hand instead\b/, /\bif (it|this|a step|a command|that) fails\b/i, /\bSKIP_[A-Z_]+=yes\b/,
    /test-yourname/,
  ];
  // Vitaly, Dec 4: the one exception is step 6's note for anyone who lost the
  // values install.sh printed, marked Optional so a reader who saved them
  // knows to go on (scripts/show-setup-values.sh).
  const lostValues = '**Optional: only if you lost the values.**';
  // Vitaly, Dec 4: step 0 also lists parts a reader may already own (cables,
  // charger, soldering iron, metal bell) under one Optional heading, with its own total.
  const optionalParts = '### Optional: parts you may already have';
  const optionalTotal = /^\| \| \*\*Total, optional parts\*\* \|/;
  // Vitaly, Dec 9: the Bedrock request in step 2 and all of step 14 are still in
  // progress, each marked with this one notice until they are finished.
  const inProgress = '> **Optional, still in progress: skip this';
  const allowed = (l) => l.includes(lostValues) || l === optionalParts || optionalTotal.test(l) || l.includes(inProgress);
  const lines = text.split('\n');
  for (const re of banned) {
    const hit = lines.findIndex((l) => re.test(l) && !allowed(l));
    assert.equal(hit, -1, `docs/INSTALL.md:${hit + 1}: ${re} - ${lines[hit] || ''}`);
  }
  assert.equal(lines.filter((l) => /\boptional\b/i.test(l)).length, 5, 'only step 6\'s lost-values note, step 0\'s optional parts heading and total, and the two in-progress notices (step 2 Bedrock, step 14) may say Optional');
  const notices = lines.map((l, i) => (l.includes(inProgress) ? i : -1)).filter((i) => i >= 0).map((i) => lines.slice(0, i).join('\n').length);
  assert.equal(notices.length, 2, 'exactly two in-progress notices');
  assert.ok(notices[0] > text.indexOf('<a id="step-2"></a>') && notices[0] < text.indexOf('<a id="step-3"></a>'), 'the Bedrock notice sits in step 2');
  assert.ok(notices[1] > text.indexOf('<a id="step-14"></a>'), 'the pipelines notice sits in step 14');
  assert.ok(text.indexOf(optionalParts) > text.indexOf('<a id="step-0"></a>') && text.indexOf(optionalParts) < text.indexOf('<a id="step-1"></a>'),
    'the optional parts list sits in step 0');
  assert.ok(text.indexOf(lostValues) > text.indexOf('<a id="step-6"></a>') && text.indexOf(lostValues) < text.indexOf('<a id="step-7"></a>'),
    'the lost-values note sits in step 6');
  assert.match(text, /NAME='test-cloud-agentic-iot'/);
  assert.ok(text.indexOf('<a id="resume"></a>') < text.indexOf('<a id="step-1"></a>'), 'the resume lines come before step 1');
  assert.match(fs.readFileSync(path.join(__dirname, '../../docs/TROUBLESHOOTING.md'), 'utf8'), /<a id="install-steps"><\/a>/);
  assert.match(fs.readFileSync(path.join(__dirname, '../../docs/INSTALL-GUIDE.md'), 'utf8'), /<a id="quick-install-explained"><\/a>/);
});

// Dec 2: Vitaly asked that the Quick install name only what the reader does.
// Work an earlier step or the install already did gets no line ("Step 6
// already made it", "The install already gave you..."): its item goes, and
// the reason lives in the Detailed Install Guide.
test('the Quick install never tells the reader what was already done for them', () => {
  const lines = fs.readFileSync(file, 'utf8').split('\n');
  const banned = [
    /\balready (made|did|gave|gives|created|assigned|deployed|done)\b/i,
    /\bStep \d+[a-z]? (made|did|gave|created|assigned) (it|the|your|them)\b/,
    /\bthe install (already )?(made|did|gave|does (it|this|that))\b/i,
    /\bNothing to do\b/i,
  ];
  for (const re of banned) {
    const hit = lines.findIndex((l) => re.test(l));
    assert.equal(hit, -1, `docs/INSTALL.md:${hit + 1}: ${re} - ${lines[hit] || ''}`);
  }
});

// Nov 30: with enhanced domains (every org since Winter '24) Salesforce names
// the Experience Cloud site from My Domain, and Enable Digital Experiences
// shows no domain field. No doc may ask you to pick one.
test('no doc asks you to pick a domain when enabling Digital Experiences', () => {
  const docs = path.join(__dirname, '../../docs');
  for (const name of fs.readdirSync(docs).filter((f) => f.endsWith('.md'))) {
    const text = fs.readFileSync(path.join(docs, name), 'utf8');
    if (name === 'TROUBLESHOOTING.md') continue; // records the old wording
    assert.doesNotMatch(text, /pick a domain/i, `${name} still says "pick a domain"`);
  }
  const quick = fs.readFileSync(file, 'utf8');
  assert.match(quick, /\*\*Enable Digital Experiences\*\*, then turn on \*\*Allow using standard external profiles/);
});

test('step 0 shows a total for the required parts and one for the optional parts, each the sum of its rows', () => {
  const text = fs.readFileSync(file, 'utf8');
  const step0 = text.slice(text.indexOf('<a id="step-0"></a>'), text.indexOf('### Print the cases'));
  const [required, optional] = step0.split('### Optional: parts you may already have');
  for (const [part, label] of [[required, 'required'], [optional, 'optional']]) {
    const prices = part.split('\n').filter((l) => /^\| <img /.test(l)).map((l) => Number(l.split('|').slice(-2)[0].trim()));
    assert.ok(prices.length > 0 && prices.every((p) => p > 0), label);
    const total = part.match(new RegExp(`\\*\\*Total, ${label} parts\\*\\* \\| \\| \\| \\| \\*\\*([\\d.]+)\\*\\*`));
    assert.ok(total, `${label} total row`);
    assert.equal(Number(total[1]).toFixed(2), prices.reduce((a, b) => a + b, 0).toFixed(2), `${label} total`);
  }
  for (const part of ['usbc.jpg', 'charger.jpg', 'solder.jpg', 'bell.jpg']) assert.ok(optional.includes(`images/parts/${part}`), part);
});
