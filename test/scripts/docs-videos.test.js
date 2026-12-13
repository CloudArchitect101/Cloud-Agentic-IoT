'use strict';

// Dec 13 (Vitaly): every Quick Install step (0 to 13) and every use case scenario (1 to 11)
// has its YouTube video embedded right under its heading, and the docs home shows the project
// video right before the Start the install button. Each video's YouTube description links
// back to the same anchor (INSTALL#step-N, TRY-IT#scenario-N), so an anchor that moves or a
// video that is swapped must change here too.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.join(__dirname, '../..');
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');
const ID = /^[A-Za-z0-9_-]{11}$/;
const embed = (id) => new RegExp(`^<div class="yt-video"><iframe src="https://www\\.youtube-nocookie\\.com/embed/${id.replace(/-/g, '\\-')}" title="Video: [^"]+" loading="lazy" [^>]*allowfullscreen></iframe></div>$`);

const VIDEOS = [
  ['INSTALL#step-0', '4pQy2ARIRy0'],
  ['INSTALL#print-the-cases', 'Y2WRp0v3C2Q'],
  ['INSTALL#step-1', 'Si_RDJNxHgk'],
  ['INSTALL#step-2', '4E9d1aGfHG8'],
  ['INSTALL#step-3', 'T_1KZQuNBJY'],
  ['INSTALL#step-4', 'UZy03ByRako'],
  ['INSTALL#step-5', 'NfwSMtH2Ibw'],
  ['INSTALL#step-6', 'DjQiZxcGnj4'],
  ['INSTALL#step-7', 'fzVSDVH6Kr4'],
  ['INSTALL#step-8', 'W0BWjobKbYk'],
  ['INSTALL#step-9', 'xbKlKILhB3A'],
  ['INSTALL#step-10', 'RMd9iYyNDhk'],
  ['INSTALL#step-11', 'JcTRw2BV62k'],
  ['INSTALL#step-12', 'SxiB8siqmh0'],
  ['INSTALL#step-13', 'w-FoKuumpkI'],
  ['TRY-IT#scenario-1', 'gX1avzLdugs'],
  ['TRY-IT#scenario-2', 'jaAHIQniaug'],
  ['TRY-IT#scenario-3', 'GbrlBiRJgsM'],
  ['TRY-IT#scenario-4', 'YE9M22w7B5E'],
  ['TRY-IT#scenario-5', 'JK5H84zZXlc'],
  ['TRY-IT#scenario-6', '1bA5S9cghJ8'],
  ['TRY-IT#scenario-7', 'XLpujzMANMM'],
  ['TRY-IT#scenario-8', '-GlBjgrrbAw'],
  ['TRY-IT#scenario-9', 'jujfQb1GVw0'],
  ['TRY-IT#scenario-10', 'z8Ti36LKbXQ'],
  ['TRY-IT#scenario-11', 'HDnw-FWdjUQ'],
];

for (const [anchor, id] of VIDEOS) {
  test(`${anchor} shows its video right under the heading`, () => {
    assert.match(id, ID);
    const [page, a] = anchor.split('#');
    const L = read(`docs/${page}.md`).split('\n');
    const i = L.indexOf(`<a id="${a}"></a>`);
    assert.ok(i >= 0, `anchor ${a} exists in ${page}.md`);
    let h = i + 1;
    while (h < L.length && !/^#{2,3} /.test(L[h])) h++;
    assert.ok(h - i <= 3, `${a}: the heading follows the anchor`);
    assert.equal(L[h + 1], '', `${a}: blank line after the heading`);
    assert.match(L[h + 2], embed(id), `${a}: the video block is the first thing under the heading`);
    assert.equal(L[h + 3], '', `${a}: blank line after the video`);
  });
}

test('each video is embedded once across the docs', () => {
  const all = ['INSTALL', 'TRY-IT', 'index'].map((p) => read(`docs/${p}.md`)).join('\n');
  for (const [, id] of VIDEOS) assert.equal(all.split(`/embed/${id}"`).length - 1, 1, id);
});

test('the docs home shows the project video right before the Start the install button', () => {
  const s = read('docs/index.md');
  assert.doesNotMatch(s, /coming soon/i);
  const v = s.indexOf('/embed/0R4VqK1_ddo"');
  const b = s.indexOf('images/start-install-button.svg');
  assert.ok(v > 0 && b > v, 'video above the button');
  assert.match(s, /<div class="yt-video yt-wide"><iframe src="https:\/\/www\.youtube-nocookie\.com\/embed\/0R4VqK1_ddo"/, 'the home video spans the text width');
  assert.match(s.slice(v, b), /<\/div>\n\n<div align="center" class="cta" markdown="1">\n\n\[!\[Start the install/);
});

test('the docs site sizes the videos 16:9 and to fit a phone', () => {
  const css = read('docs/_includes/head-custom.html');
  assert.match(css, /\.yt-video\{width:100%;max-width:720px;aspect-ratio:16\/9/);
  assert.match(css, /\.yt-video iframe\{width:100%;height:100%/);
  assert.match(css, /\.yt-video\.yt-wide\{max-width:none\}/);
});
