'use strict';

/*
 * scripts/lib/uninstall-manifest.js: the list scripts/uninstall-salesforce.sh
 * deletes. It must name everything the repo made, and nothing of
 * Salesforce's own.
 */

const test = require('node:test');
const assert = require('node:assert');
const { parse, build, render, EXTRA } = require('../../scripts/lib/uninstall-manifest');

const SOURCE = `<?xml version="1.0" encoding="UTF-8"?>
<Package xmlns="http://soap.sforce.com/2006/04/metadata">
    <types>
        <members>Asset</members>
        <members>Case</members>
        <members>Patient_Vitals__c</members>
        <members>Vital_Sign_Threshold__mdt</members>
        <members>Patient_Vital_Alert__e</members>
        <name>CustomObject</name>
    </types>
    <types>
        <members>Asset.Thing_ARN__c</members>
        <name>CustomField</name>
    </types>
    <types>
        <members>CaseOrigin</members>
        <name>StandardValueSet</name>
    </types>
    <types>
        <members>Patient_Care_Agent</members>
        <name>Bot</name>
    </types>
    <version>67.0</version>
</Package>`;

test('keeps standard objects and standard value sets, deletes the custom ones and fields', () => {
  const keys = build(parse(SOURCE)).map(([t, m]) => `${t}:${m}`);
  for (const gone of ['CustomObject:Patient_Vitals__c', 'CustomObject:Vital_Sign_Threshold__mdt',
    'CustomObject:Patient_Vital_Alert__e', 'CustomField:Asset.Thing_ARN__c']) {
    assert.ok(keys.includes(gone), gone);
  }
  for (const kept of ['CustomObject:Asset', 'CustomObject:Case', 'StandardValueSet:CaseOrigin']) {
    assert.ok(!keys.includes(kept), kept);
  }
});

test('adds what the install makes outside force-app, once', () => {
  const keys = build(parse(SOURCE)).map(([t, m]) => `${t}:${m}`);
  for (const [t, m] of EXTRA) assert.ok(keys.includes(`${t}:${m}`), `${t}:${m}`);
  assert.strictEqual(keys.filter((k) => k === 'Bot:Patient_Care_Agent').length, 1);
});

test('renders a package the next pass can read back', () => {
  const members = build(parse(SOURCE));
  assert.deepStrictEqual(build(parse(render(members))), members);
  assert.match(render([]), /<Package[^>]*>\n {4}<version>67\.0<\/version>\n<\/Package>/);
});
