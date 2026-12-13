'use strict';

// The docs are the product for a newcomer: a Salesforce admin following the
// Quick install should never hit a dead link or a page with no way back.
// These tests keep that true on every pull request:
//   - every relative link in the docs, the README and CONTRIBUTING points to
//     a file that exists, and every #anchor to a heading or <a id> on it;
//   - every page in docs/ links back to the docs home;
//   - every Quick install step has its anchor, a row in the step map, and
//     Previous / Next links, so the step map on the docs site can find it.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.join(__dirname, '../..');
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');
const DOCS = fs.readdirSync(path.join(ROOT, 'docs')).filter((f) => f.endsWith('.md')).map((f) => `docs/${f}`);
const PAGES = [...DOCS, 'hardware/cases/README.md', 'docs/images/platforms/CREDITS.md', 'README.md', 'CONTRIBUTING.md', 'firmware/README.md', 'force-app/main/default/uiBundles/patientPortal/README.md'];

// Fenced code and HTML comments are not rendered as links.
const prose = (s) => s.replace(/```[\s\S]*?```/g, '').replace(/<!--[\s\S]*?-->/g, '');

// GitHub's heading anchors: lower case, punctuation dropped, spaces to dashes,
// and -1, -2 on repeats.
function anchorsOf(file) {
  const s = read(file);
  const seen = new Map();
  const out = new Set();
  for (const m of prose(s).matchAll(/^#{1,6}\s+(.*?)\s*#*$/gm)) {
    const slug = m[1].trim().toLowerCase().replace(/<[^>]+>/g, '')
      .replace(/[^\p{L}\p{N}_\- ]/gu, '').replace(/ /g, '-');
    const n = seen.get(slug) || 0;
    out.add(n ? `${slug}-${n}` : slug);
    seen.set(slug, n + 1);
  }
  for (const m of s.matchAll(/<a (?:name|id)="([^"]+)"/g)) out.add(m[1]);
  return out;
}

function linksOf(file) {
  const text = prose(read(file));
  // Markdown links, plus href and src in the landing pages' HTML.
  return [...text.matchAll(/\]\(([^)\s]+)(?:\s+"[^"]*")?\)/g), ...text.matchAll(/\b(?:href|src)="([^"]+)"/g)].map((m) => m[1])
    .filter((u) => !/^(https?:|mailto:)/.test(u))
    // GitHub-relative links (issues, security advisories) resolve only on github.com.
    .filter((u) => !/^\.\.\/\.\.\/(issues|security)\//.test(u));
}

test('every relative link in the docs points to a file and anchor that exist', () => {
  const broken = [];
  for (const file of PAGES) {
    for (const url of linksOf(file)) {
      const [p, anchor] = url.split('#');
      const target = p ? path.normalize(path.join(path.dirname(file), p)) : file;
      if (p && !fs.existsSync(path.join(ROOT, target))) { broken.push(`${file}: ${url} (no such file)`); continue; }
      if (anchor && target.endsWith('.md') && !anchorsOf(target).has(anchor.toLowerCase())) {
        broken.push(`${file}: ${url} (no such anchor)`);
      }
    }
  }
  assert.deepEqual(broken, []);
});

test('every docs page links back to the docs home', () => {
  const missing = DOCS.filter((f) => f !== 'docs/index.md')
    .filter((f) => !linksOf(f).some((u) => u.split('#')[0] === 'index.md'));
  assert.deepEqual(missing, []);
});

// Dec 9 (Vitaly): the per-step lines "Step map · 1. Install the tools → · Why: Detailed guide, step 0"
// are gone from the Quick Install Guide; the step rail and the step map table move between steps.
test('every Quick install step has its anchor and a step map row, and no per-step nav line', () => {
  const s = read('docs/INSTALL.md');
  const steps = [...s.matchAll(/^## (\d+)\. /gm)].map((m) => Number(m[1]));
  assert.ok(steps.length >= 10, 'the Quick install has its numbered steps');
  assert.match(s, /<a id="step-map"><\/a>/);
  for (const n of steps) {
    assert.match(s, new RegExp(`<a id="step-${n}"></a>\\s*\\n## ${n}\\. `), `step ${n} anchor sits right above its heading`);
    assert.match(s, new RegExp(`^\\| \\[${n}\\]\\(#step-${n}\\) \\|`, 'm'), `step ${n} has a step map row`);
  }
  assert.doesNotMatch(s, /\[Step map\]\(#step-map\) ·/, 'a per-step nav line is back in the Quick Install Guide');
  assert.doesNotMatch(s, /\[Why: Detailed guide, step \d+\]/, 'a per-step "Why: Detailed guide" link is back in the Quick Install Guide');
});

test('every audience path is linked from Start here; the docs home explains each role without separate paths', () => {
  for (const p of ['ADMIN', 'DEVICE', 'DEVELOPER', 'PIPELINES']) {
    assert.ok(fs.existsSync(path.join(ROOT, `docs/PATH-${p}.md`)), `docs/PATH-${p}.md exists`);
    assert.ok(read('docs/START-HERE.md').includes(`href="PATH-${p}.md"`), `Start here links PATH-${p}`);
    assert.ok(!read('docs/index.md').includes(`PATH-${p}.md`), `the docs home links PATH-${p}, but everyone follows the same install`);
  }
  assert.ok(read('docs/index.md').includes('](INSTALL.md)'), 'the docs home points every role to the Quick Install Guide');
});

test('Start here is linked from the README', () => {
  assert.ok(read('README.md').includes('](docs/START-HERE.md)'));
});

test('every plain HTML page in docs has the same top menu as the Markdown pages', () => {
  const head = read('docs/_includes/head-custom.html');
  const list = head.match(/nav\.innerHTML = (\[\[.*?\]\])/)[1];
  const entries = [...list.matchAll(/\["([^"]+)", "([^"]*)"\]/g)].map(([, t, h]) => `<a href="/Cloud-Agentic-IoT/${h}">${t}</a>`);
  const walk = (d) => fs.readdirSync(d, { withFileTypes: true }).flatMap((e) => {
    const p = path.join(d, e.name);
    if (e.isDirectory()) return e.name.startsWith('_') ? [] : walk(p);
    return e.name.endsWith('.html') ? [p] : [];
  });
  const pages = walk(path.join(ROOT, 'docs')).filter((p) => /<html/i.test(fs.readFileSync(p, 'utf8')));
  assert.ok(pages.length > 0, 'no plain HTML pages found');
  for (const p of pages) {
    const s = fs.readFileSync(p, 'utf8');
    const nav = (s.match(/<nav class="site-nav">([\s\S]*?)<\/nav>/) || [])[1];
    assert.ok(nav, `${path.relative(ROOT, p)} has no top menu`);
    const links = nav.match(/<a href="\/Cloud-Agentic-IoT\/[^"]*">[^<]+<\/a>/g) || [];
    assert.deepEqual(links, entries, `${path.relative(ROOT, p)} menu differs from head-custom.html`);
    assert.ok(nav.includes('class="gh"') && nav.includes('class="hire"'), `${path.relative(ROOT, p)} menu lacks GitHub or Hire Me Now`);
  }
});

test('every page ends with "This site is open source. Improve this page"', () => {
  // Markdown pages get it from the Primer theme; nothing may hide it.
  assert.doesNotMatch(read('docs/_includes/head-custom.html'), /\.footer\{[^}]*display:\s*none/);
  // Plain HTML pages carry it themselves, with an edit link to their own file.
  const html = read('docs/process/index.html');
  assert.match(html, /This site is open source\. <a href="https:\/\/github\.com\/CloudArchitect101\/Cloud-Agentic-IoT\/edit\/Dev\/docs\/process\/index\.html"[^>]*>Improve this page<\/a>\./);
});

test('the docs site is light only: no dark-mode styles on any page or picture', () => {
  const walk = (d) => fs.readdirSync(d, { withFileTypes: true }).flatMap((e) => {
    const p = path.join(d, e.name);
    return e.isDirectory() ? walk(p) : /\.(html|md|css|svg)$/.test(e.name) ? [p] : [];
  });
  for (const p of [...walk(path.join(ROOT, 'docs')), path.join(ROOT, 'scripts/render-process-flow.py')]) {
    assert.doesNotMatch(fs.readFileSync(p, 'utf8'), /prefers-color-scheme:\s*dark|color-scheme:\s*light dark/, `${path.relative(ROOT, p)} has dark-mode styles`);
  }
});
