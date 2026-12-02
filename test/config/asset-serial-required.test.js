'use strict';

// Dec 2: the Asset's Serial Number is the device id (the IoT Thing name that
// provisioning, live status and Data Cloud all key on), so the Asset page
// layout marks it Required. These checks keep it that way: every Asset layout
// has SerialNumber as Required, and the Asset record page shows the layout's
// fields (force:detailPanel) instead of a Dynamic Forms section that could
// drop the requirement.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.join(__dirname, '../..');
const META = path.join(ROOT, 'force-app/main/default');

function assetLayouts() {
  const dir = path.join(META, 'layouts');
  return fs.readdirSync(dir).filter((f) => f.startsWith('Asset-') && f.endsWith('.layout-meta.xml'));
}

test('there is at least one Asset page layout', () => {
  assert.ok(assetLayouts().length > 0, 'no Asset layout found in force-app/main/default/layouts');
});

for (const file of assetLayouts()) {
  test(`${file}: Serial Number is Required`, () => {
    const xml = fs.readFileSync(path.join(META, 'layouts', file), 'utf8');
    const items = [...xml.matchAll(/<layoutItems>([\s\S]*?)<\/layoutItems>/g)].map((m) => m[1]);
    const serial = items.find((i) => /<field>SerialNumber<\/field>/.test(i));
    assert.ok(serial, 'SerialNumber is not on the layout');
    assert.match(serial, /<behavior>Required<\/behavior>/, 'SerialNumber must have behavior Required');
  });
}

test('Asset record pages use the page layout, not Dynamic Forms', () => {
  const dir = path.join(META, 'flexipages');
  const pages = fs.readdirSync(dir)
    .map((f) => fs.readFileSync(path.join(dir, f), 'utf8'))
    .filter((xml) => /<sobjectType>Asset<\/sobjectType>/.test(xml));
  assert.ok(pages.length > 0, 'no Asset record page found');
  for (const xml of pages) {
    assert.match(xml, /force:detailPanel/, 'Asset record page must show the layout via force:detailPanel');
    assert.doesNotMatch(xml, /flexipage:fieldSection|<fieldInstance>/, 'Dynamic Forms would bypass the layout requirement');
  }
});
