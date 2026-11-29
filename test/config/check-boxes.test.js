'use strict';

// Nov 29: Vitaly found no "I see this" checkbox on install steps 13 and 14. The
// Pages site adds that checkbox to a step's "Check before you go on" callout,
// so a step or scenario without one gets no checkbox. These checks keep one on
// every Quick Install Guide step and every use case scenario (TRY-IT), and keep
// the testing-setup note at the top of the Quick Install Guide.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (f) => fs.readFileSync(path.join(__dirname, '../../docs', f), 'utf8');

function sections(text, prefix) {
  const parts = text.split(new RegExp(`(?=<a id="${prefix}-\\d+"></a>)`)).slice(1);
  return parts.map((p) => ({ n: p.match(new RegExp(`${prefix}-(\\d+)`))[1], body: p }));
}

for (const [file, prefix, min] of [['INSTALL.md', 'step', 15], ['TRY-IT.md', 'scenario', 11]]) {
  test(`every ${prefix} in docs/${file} has a "Check before you go on" box, so the site gives it a checkbox`, () => {
    const found = sections(read(file), prefix);
    assert.ok(found.length >= min, `only ${found.length} ${prefix} anchors in docs/${file}`);
    for (const { n, body } of found) {
      assert.match(body, /> \[!TIP\]\n> \*\*Check before you go on\.\*\*/, `docs/${file}: ${prefix} ${n} has no check box`);
    }
  });
}

test('the site script draws the checkbox rail for both install steps and scenarios', () => {
  const js = read('_includes/head-custom.html');
  assert.match(js, /prefix: "step"/);
  assert.match(js, /prefix: "scenario"/);
});

test('the Quick Install Guide opens with the test-setup note, and the Detailed guide explains it', () => {
  const quick = read('INSTALL.md');
  assert.ok(quick.indexOf('This install is a test setup') < quick.indexOf('<a id="step-map"></a>'));
  assert.match(quick, /regular AWS accounts and paid Salesforce orgs/);
  assert.match(read('INSTALL-GUIDE.md'), /<a id="test-or-real-use"><\/a>/);
});
