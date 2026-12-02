'use strict';

/*
 * The Live Status card (force-app/main/default/lwc/deviceLiveCard) hides the
 * Sensor, Temperature, Humidity and Alert rows for an Internal Device: the
 * ticket gauge and bell has no temperature sensor, so its board's "DHT read
 * failed" or "no sensor" is expected, not a fault (Dec 2).
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.join(__dirname, '../..');
const CARD = path.join(ROOT, 'force-app/main/default/lwc/deviceLiveCard');
const html = fs.readFileSync(path.join(CARD, 'deviceLiveCard.html'), 'utf8');
const js = fs.readFileSync(path.join(CARD, 'deviceLiveCard.js'), 'utf8');

test('the card names the Internal Device record type by its real API name', () => {
  const name = (js.match(/const INTERNAL_DEVICE = '(\w+)'/) || [])[1];
  assert.ok(name, 'INTERNAL_DEVICE constant missing');
  const file = path.join(ROOT, 'force-app/main/default/objects/Asset/recordTypes', `${name}.recordType-meta.xml`);
  assert.ok(fs.existsSync(file), `no Asset record type ${name}`);
  assert.match(js, /@salesforce\/schema\/Asset\.RecordType\.DeveloperName/);
  assert.match(js, /optionalFields: FIELDS/, 'the record type must be an optional field, so a user who cannot read it still gets readings');
  assert.match(js, /FIELDS = \[[^\]]*RECORD_TYPE[^\]]*\]/);
});

test('every sensor row sits inside the hasSensor block', () => {
  const start = html.indexOf('<template lwc:if={hasSensor}>');
  assert.ok(start >= 0, 'hasSensor block missing');
  // Find the matching </template>.
  const tags = /<template\b[^>]*>|<\/template>/g;
  tags.lastIndex = start;
  let depth = 0;
  let end = -1;
  for (let m; (m = tags.exec(html));) {
    depth += m[0].startsWith('</') ? -1 : 1;
    if (depth === 0) { end = m.index; break; }
  }
  assert.ok(end > start);
  const inside = html.slice(start, end);
  const outside = html.slice(0, start) + html.slice(end);
  for (const label of ['Sensor', 'Temperature', 'Humidity', 'Alert at']) {
    assert.match(inside, new RegExp(`>${label}</dt>`), `${label} row must be inside hasSensor`);
    assert.doesNotMatch(outside, new RegExp(`>${label}</dt>`), `${label} row must not appear outside hasSensor`);
  }
  // The board's own rows stay for every device.
  for (const label of ['Wi-Fi signal', 'Firmware', 'Uptime']) {
    assert.match(outside, new RegExp(`>${label}</dt>`), `${label} row must stay for Internal Devices`);
  }
});

test('hasSensor is false only for an Internal Device, true while the record loads', () => {
  const getter = js.match(/get hasSensor\(\) \{([\s\S]*?)\n    \}/);
  assert.ok(getter, 'hasSensor getter missing');
  const hasSensor = new Function('INTERNAL_DEVICE', `return function () {${getter[1]}};`)('Internal_Device');
  assert.equal(hasSensor.call({ recordType: 'Internal_Device' }), false);
  assert.equal(hasSensor.call({ recordType: 'Patient_Device' }), true);
  assert.equal(hasSensor.call({ recordType: undefined }), true);
});
