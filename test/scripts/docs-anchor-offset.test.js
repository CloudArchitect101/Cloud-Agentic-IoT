'use strict';

// Dec 14 (Vitaly): on the docs site, a click on a numbered dot (or any #anchor link)
// must land with the step or scenario title just below the sticky top menu, never
// under it. TRY-IT's scenario dots used to hide the title: the offset was a fixed
// scroll-margin on step-N anchors only, and 110px was too short on a phone, where
// the menu wraps to two rows. The site script now sets html{scroll-padding-top} to
// the sticky menu's measured height, on every page that has the menu.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.join(__dirname, '../..');
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');
const head = read('docs/_includes/head-custom.html');
const DOCS = fs.readdirSync(path.join(ROOT, 'docs')).filter((f) => f.endsWith('.md'));

test('the sticky menu sets the page scroll offset from its own measured height', () => {
  assert.match(head, /document\.documentElement\.style\.scrollPaddingTop = \(top\.offsetHeight \+ \d+\) \+ "px"/);
  // The menu wraps on narrow screens, so the offset follows its height.
  assert.match(head, /new ResizeObserver\(pad\)\.observe\(top\)/);
  // A page opened at #anchor jumps again once the menu is built.
  assert.match(head, /location\.hash && document\.getElementById\(decodeURIComponent\(location\.hash\.slice\(1\)\)\)/);
  assert.match(head, /if \(target\) target\.scrollIntoView\(\)/);
  // The offset is set where the menu is built, after the dots join it.
  const built = head.indexOf('top.append(rail);');
  assert.ok(built > 0 && built < head.indexOf('scrollPaddingTop'));
});

test('no fixed scroll-margin fights the measured offset', () => {
  const css = head.slice(0, head.indexOf('</style>'));
  assert.doesNotMatch(css, /scroll-margin-top/);
  assert.doesNotMatch(css, /scroll-padding-top/);
});

test('every page with a sticky dot menu has its numbered anchors covered', () => {
  const kinds = [...head.matchAll(/\{ prefix: "([a-z]+)"/g)].map((m) => m[1]);
  assert.deepEqual(kinds.sort(), ['scenario', 'step']);
  const pages = [];
  for (const f of DOCS) {
    const s = read(`docs/${f}`);
    for (const k of kinds) {
      const n = [...s.matchAll(new RegExp(`<a id="${k}-\\d+"></a>`, 'g'))].length;
      if (n > 3) pages.push(`${f}:${k}`);
    }
  }
  // TRY-IT is the page that was missed; the install guides already had the menu.
  for (const p of ['TRY-IT.md:scenario', 'INSTALL.md:step', 'INSTALL-GUIDE.md:step']) assert.ok(pages.includes(p), p);
  for (const p of pages) {
    const k = p.split(':')[1];
    assert.match(head, new RegExp(`\\.markdown-body a\\[id\\^="${k}-"\\]`), `${p}: its ${k}-N anchors need the display:block rule`);
  }
});
