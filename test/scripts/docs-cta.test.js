'use strict';

// Where a reader finishes installing (the end of step 13 and step 14 in both
// install guides), a big "Test every feature" button hands them to the use
// case scenarios. It is a Markdown image link inside a markdown="1" block, so
// it works on github.com and on the docs site (kramdown converts TRY-IT.md to
// the page's URL only in Markdown links, not in raw <a href>).

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.join(__dirname, '../..');
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');
const BUTTON = '[![Test every feature: After install, use case scenarios](images/test-every-feature-button.svg)](TRY-IT.md)';

function section(s, from, to) {
  const a = s.indexOf(`<a id="${from}"></a>`);
  const b = to ? s.indexOf(`<a id="${to}"></a>`, a + 1) : s.length;
  assert.ok(a >= 0 && b > a, `${from} section found`);
  return s.slice(a, b);
}

for (const f of ['docs/INSTALL.md', 'docs/INSTALL-GUIDE.md']) {
  test(`${f} shows the Test every feature button at the end of steps 13 and 14`, () => {
    const s = read(f);
    for (const [from, to] of [['step-13', 'step-14'], ['step-14', null]]) {
      const sec = section(s, from, to);
      const i = sec.indexOf(BUTTON);
      assert.ok(i >= 0, `${f} ${from} has the button`);
      const before = sec.slice(0, i);
      assert.match(before.slice(before.lastIndexOf('<div')), /^<div align="center" class="cta" markdown="1">\n\n$/, 'wrapped in a markdown="1" block with blank lines');
    }
  });
}

test('the button image exists and the docs site styles it to fit a phone', () => {
  const svg = read('docs/images/test-every-feature-button.svg');
  assert.match(svg, /<title id="t">Test every feature/);
  assert.match(read('docs/_includes/head-custom.html'), /\.markdown-body \.cta img\{[^}]*max-width:100%/);
});

test('red arrows point at every next-step button, still for readers who ask for less motion', () => {
  const css = read('docs/_includes/head-custom.html');
  assert.match(css, /\.markdown-body \.cta a::before,\.markdown-body \.cta a::after\{[^}]*content:""[^}]*%23dc2626/, 'red arrow on both sides of every .cta button');
  assert.match(css, /@media \(max-width:760px\)\{[^\n]*\.cta a::before\{[^}]*top:-56px/, 'on a phone one arrow sits above the button, pointing down');
  assert.match(css, /prefers-reduced-motion:reduce\)\{\.markdown-body \.cta a::before,\.markdown-body \.cta a::after\{animation:none\}/);
  // Every big button on the docs site uses the .cta block, so it gets the arrows.
  for (const f of ['docs/index.md', 'docs/INSTALL.md', 'docs/INSTALL-GUIDE.md']) {
    const s = read(f);
    for (const m of s.matchAll(/\[!\[[^\]]*\]\(images\/[a-z-]+-button\.svg\)\]/g)) {
      const before = s.slice(0, m.index);
      assert.match(before.slice(before.lastIndexOf('<div')), /^<div align="center" class="cta" markdown="1">\n\n$/, `${f}: ${m[0].slice(0, 40)} sits in a .cta block`);
    }
  }
});

test('the README Start Here button has the same red arrows, as images since github.com strips CSS', () => {
  const readme = read('README.md');
  assert.match(readme, /<img src="docs\/images\/cta-arrow-right\.svg" alt="" [^>]*>&nbsp;&nbsp;<a href="https:\/\/cloudarchitect101\.github\.io\/Cloud-Agentic-IoT\/"><img src="docs\/images\/start-here-button\.svg"[^>]*><\/a>&nbsp;&nbsp;<img src="docs\/images\/cta-arrow-left\.svg" alt=""/);
  for (const d of ['right', 'left']) {
    const svg = read(`docs/images/cta-arrow-${d}.svg`);
    assert.match(svg, /fill="#dc2626"/, `${d} arrow is the site's red`);
    assert.match(svg, /<animateTransform /, `${d} arrow nudges toward the button`);
  }
});
