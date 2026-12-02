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

// The layout covers the page only. A validation rule stops an Asset without a
// Serial Number however it is saved: API, import, quick action, another layout.
const RULE = path.join(META, 'objects/Asset/validationRules/Serial_Number_Required.validationRule-meta.xml');

test('a validation rule requires Serial Number on every new Asset', () => {
  assert.ok(fs.existsSync(RULE), 'Serial_Number_Required validation rule is missing');
  const xml = fs.readFileSync(RULE, 'utf8');
  assert.match(xml, /<active>true<\/active>/, 'the rule must be active');
  const formula = (xml.match(/<errorConditionFormula>([\s\S]*?)<\/errorConditionFormula>/) || [])[1] || '';
  assert.match(formula, /LEN\(TRIM\(SerialNumber\)\)\s*=\s*0/, 'blank or spaces-only Serial Number must fail');
  assert.match(formula, /ISNEW\(\)/, 'the rule must apply when an Asset is created');
  assert.doesNotMatch(formula, /RecordType/, 'the rule applies to every record type, Internal Device included');
  assert.match(xml, /<errorDisplayField>SerialNumber<\/errorDisplayField>/);
});

// Every Asset the repo's Apex inserts must carry a Serial Number, or the rule
// above would fail the Apex tests and the provisioning code at deploy time.
test('every Asset the Apex code builds for insert sets SerialNumber', () => {
  const dir = path.join(META, 'classes');
  const missing = [];
  for (const file of fs.readdirSync(dir).filter((f) => f.endsWith('.cls'))) {
    const src = fs.readFileSync(path.join(dir, file), 'utf8');
    for (const m of src.matchAll(/new Asset\s*\(/g)) {
      let i = m.index + m[0].length;
      let depth = 1;
      while (depth && i < src.length) {
        if (src[i] === '(') depth += 1;
        else if (src[i] === ')') depth -= 1;
        i += 1;
      }
      const body = src.slice(m.index + m[0].length, i - 1);
      // An update by Id, an empty Asset, or an in-memory record-type check is
      // never inserted.
      if (/^\s*Id\s*=/.test(body) || body.trim() === '' || /^\s*RecordTypeId\s*=\s*\w+\s*$/.test(body)) continue;
      if (!/SerialNumber\s*=/.test(body)) missing.push(`${file}:${src.slice(0, m.index).split('\n').length}`);
    }
  }
  assert.deepEqual(missing, [], 'these new Asset(...) calls have no SerialNumber');
});
