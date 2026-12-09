'use strict';

// Dec 9 (Vitaly): on the docs site, every link to another site (Amazon parts, AWS and
// Salesforce docs, GitHub) opens in a new tab; links within
// cloudarchitect101.github.io stay in the same tab. One rule in the site script does it
// for every page, so no Markdown link needs its own target. This runs that rule.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname, '../../docs/_includes/head-custom.html'), 'utf8');
const src = html.match(/const linkTarget = \(href, here\) => \{[\s\S]*?\n  \};/);
const linkTarget = src && vm.runInNewContext(`(${src[0].replace(/^const linkTarget = /, '').replace(/;$/, '')})`, { URL });
const HERE = 'https://cloudarchitect101.github.io/Cloud-Agentic-IoT/INSTALL';

test('the site script has the external-link rule and applies it to every link on the page', () => {
  assert.ok(linkTarget, 'linkTarget() not found in docs/_includes/head-custom.html');
  assert.match(html, /for \(const a of document\.querySelectorAll\("a\[href\]"\)\) \{\s*const rel = linkTarget\(a\.getAttribute\("href"\), location\.href\);\s*if \(rel\) \{ a\.target = "_blank"; a\.rel = rel; \}/);
  // It runs after the ../ links are rewritten to GitHub, so those open in a new tab too.
  assert.ok(html.indexOf('REPO + a.getAttribute("href")') < html.indexOf('const linkTarget'));
});

test('links to other sites open in a new tab, without opener or referrer', () => {
  for (const href of [
    'https://www.amazon.ca/dp/B07QCP2451',
    'https://www.amazon.com/dp/B07QCP2451',
    'https://docs.aws.amazon.com/iot/latest/developerguide/',
    'https://help.salesforce.com/s/articleView?id=sf.x.htm',
    'https://github.com/CloudArchitect101/Cloud-Agentic-IoT/blob/Dev/README.md',
    'http://example.com/',
    '//cdn.example.com/x',
  ]) assert.equal(linkTarget(href, HERE), 'noopener noreferrer', href);
});

test('our own cloudarchitect101.com opens in a new tab and keeps the referrer for its analytics', () => {
  assert.equal(linkTarget('https://cloudarchitect101.com/about', HERE), 'noopener');
  assert.equal(linkTarget('https://cms.cloudarchitect101.com/x', HERE), 'noopener');
  assert.equal(linkTarget('https://notcloudarchitect101.com/', HERE), 'noopener noreferrer');
});

test('links within the docs site, anchors, mail and phone links stay in the same tab', () => {
  for (const href of [
    '#step-3', 'INSTALL-GUIDE#step-0', 'TRY-IT.md', '/Cloud-Agentic-IoT/START-HERE', './images/x.png',
    'https://cloudarchitect101.github.io/Cloud-Agentic-IoT/TRY-IT',
    'mailto:someone@example.com', 'tel:+15555550100', 'javascript:void(0)', 'http://[bad',
  ]) assert.equal(linkTarget(href, HERE), null, href);
});
