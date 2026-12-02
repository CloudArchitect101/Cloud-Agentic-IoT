'use strict';

// Dec 2: Quick Install step 12a told readers to pick the Asset record type
// "Patient Device", but the org's New Asset picker shows "Monitoring Device"
// (the record type's API name is still Patient_Device). These checks keep the
// docs on the labels a reader actually sees: every record type a doc names
// must be a label in force-app metadata, and no doc uses an old label.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.join(__dirname, '../..');
const OBJECTS = path.join(ROOT, 'force-app/main/default/objects');

// Labels the org no longer shows. Add one here when a record type is relabelled.
const RETIRED = ['Patient Device'];

function recordTypeLabels() {
  const labels = new Map(); // label -> "Object.ApiName"
  for (const obj of fs.readdirSync(OBJECTS)) {
    const dir = path.join(OBJECTS, obj, 'recordTypes');
    if (!fs.existsSync(dir)) continue;
    for (const f of fs.readdirSync(dir)) {
      const xml = fs.readFileSync(path.join(dir, f), 'utf8');
      const m = xml.match(/<label>([^<]+)<\/label>/);
      if (m) labels.set(m[1].trim(), `${obj}.${f.replace('.recordType-meta.xml', '')}`);
    }
  }
  return labels;
}

function docFiles() {
  const out = ['README.md'];
  for (const dir of ['docs', 'firmware', 'hardware', 'bootstrap']) {
    const walk = (d) => {
      if (!fs.existsSync(path.join(ROOT, d))) return;
      for (const e of fs.readdirSync(path.join(ROOT, d), { withFileTypes: true })) {
        const rel = path.join(d, e.name);
        if (e.isDirectory()) walk(rel);
        else if (e.name.endsWith('.md')) out.push(rel);
      }
    };
    walk(dir);
  }
  // TROUBLESHOOTING.md records what went wrong, so it may quote an old label.
  return out.filter((f) => fs.existsSync(path.join(ROOT, f)) && f !== path.join('docs', 'TROUBLESHOOTING.md'));
}

// Record type names a doc gives as the value to pick:
//   | Record type | **Monitoring Device** |
//   record type **Internal Device**   /   record type Monitoring Device
//   a **Monitoring Device** (record type API name ...)
function namedRecordTypes(text) {
  const found = [];
  const patterns = [
    /\|\s*Record type\s*\|\s*\*\*([^*|]+)\*\*/gi,
    /record type,?\s+\*\*([A-Z][\w-]*(?: [A-Z][\w-]*)*)\*\*/g,
    /record type\s+((?:[A-Z][\w-]*\s)*Device)\b/g,
    /\*\*([A-Z][\w-]*(?: [A-Z][\w-]*)* Device)\*\*\s*\((?:record type|the record type)/g,
  ];
  for (const re of patterns) for (const m of text.matchAll(re)) found.push(m[1].trim());
  return found;
}

test('the metadata has the two Asset record type labels the docs rely on', () => {
  const labels = recordTypeLabels();
  assert.equal(labels.get('Monitoring Device'), 'Asset.Patient_Device');
  assert.equal(labels.get('Internal Device'), 'Asset.Internal_Device');
});

test('every record type a doc names is a label in the metadata', () => {
  const labels = recordTypeLabels();
  const bad = [];
  for (const f of docFiles()) {
    const text = fs.readFileSync(path.join(ROOT, f), 'utf8');
    for (const name of namedRecordTypes(text)) {
      if (!labels.has(name)) bad.push(`${f}: "${name}"`);
    }
  }
  assert.deepEqual(bad, [], `record types not in metadata (labels: ${[...labels.keys()].join(', ')})`);
});

test('no doc or user-facing message uses a retired record type label', () => {
  const files = [
    ...docFiles(),
    'force-app/main/default/objects/Asset/validationRules/Patient_Device_Needs_Person_Account.validationRule-meta.xml',
  ];
  const bad = [];
  for (const f of files) {
    const text = fs.readFileSync(path.join(ROOT, f), 'utf8');
    for (const old of RETIRED) if (text.includes(old)) bad.push(`${f}: "${old}"`);
  }
  assert.deepEqual(bad, []);
});

test('Quick Install step 12 picks the record types by their labels', () => {
  const t = fs.readFileSync(path.join(ROOT, 'docs/INSTALL.md'), 'utf8');
  assert.match(t, /\| Record type \| \*\*Monitoring Device\*\* \|/);
  assert.match(t, /\| Record type \| \*\*Internal Device\*\* \|/);
});

test('Troubleshooting is the one doc left out, and it records the old label', () => {
  assert.ok(!docFiles().includes(path.join('docs', 'TROUBLESHOOTING.md')));
  assert.ok(docFiles().includes(path.join('docs', 'INSTALL.md')));
  const t = fs.readFileSync(path.join(ROOT, 'docs/TROUBLESHOOTING.md'), 'utf8');
  assert.match(t, /record-type-labels\.test\.js/);
});

test('the pattern catches an old label, so the check is not silently empty', () => {
  assert.deepEqual(namedRecordTypes('| Record type | **Patient Device** |'), ['Patient Device']);
  assert.deepEqual(namedRecordTypes('the Person Account, record type Patient Device. For'), ['Patient Device']);
});
