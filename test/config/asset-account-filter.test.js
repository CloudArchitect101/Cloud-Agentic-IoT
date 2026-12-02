'use strict';

// Dec 2: the Asset's Account field lists only the accounts that fit the
// device's record type. A Monitoring Device (or an Asset with no record type)
// belongs to a person, so it offers only Person Accounts; an Internal Device
// belongs to the organization, so it offers only business accounts, such as
// Cloud Architect 101, which scripts/setup-sample-person.sh makes on install.
// The filter names record types by label, so a renamed label would silently
// break it: these checks tie it to the record type files.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.join(__dirname, '../..');
const ASSET = path.join(ROOT, 'force-app/main/default/objects/Asset');
const FIELD = path.join(ASSET, 'fields/AccountId.field-meta.xml');

const xml = fs.readFileSync(FIELD, 'utf8');
const items = [...xml.matchAll(/<filterItems>([\s\S]*?)<\/filterItems>/g)].map((m) => {
  const tag = (t) => (m[1].match(new RegExp(`<${t}>([^<]*)</${t}>`)) || [])[1];
  return { field: tag('field'), operation: tag('operation'), value: tag('value') };
});
const labelOf = (name) =>
  fs.readFileSync(path.join(ASSET, `recordTypes/${name}.recordType-meta.xml`), 'utf8').match(/<label>([^<]+)<\/label>/)[1];

test('the Account lookup filter is active and required (the API and Apex follow it too)', () => {
  assert.match(xml, /<active>true<\/active>/);
  assert.match(xml, /<isOptional>false<\/isOptional>/);
  for (const tag of ['description', 'errorMessage', 'infoMessage']) {
    const text = xml.match(new RegExp(`<${tag}>([\\s\\S]*?)</${tag}>`))[1];
    assert.ok(text.length <= 255, `${tag} is ${text.length} characters, the maximum is 255`);
  }
  assert.match(xml, /<booleanFilter>\(1 AND 2\) OR \(3 AND 4\)<\/booleanFilter>/);
});

test('an Internal Device offers business accounts, anything else Person Accounts', () => {
  const internal = labelOf('Internal_Device');
  assert.deepEqual(items, [
    { field: '$Source.RecordTypeId', operation: 'notEqual', value: internal },
    { field: 'Account.IsPersonAccount', operation: 'equals', value: 'True' },
    { field: '$Source.RecordTypeId', operation: 'equals', value: internal },
    { field: 'Account.IsPersonAccount', operation: 'equals', value: 'False' },
  ]);
});

test('the install makes the business account the Internal Device belongs to', () => {
  const script = fs.readFileSync(path.join(ROOT, 'scripts/setup-sample-person.sh'), 'utf8');
  assert.match(script, /BUSINESS='Cloud Architect 101'/);
  assert.match(fs.readFileSync(path.join(ROOT, 'scripts/install.sh'), 'utf8'), /setup-sample-person\.sh/);
});
