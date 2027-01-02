'use strict';

/*
 * scripts/lib/uninstall-manifest.js: the list scripts/uninstall-salesforce.sh
 * deletes. It must name everything the repo made, and nothing of
 * Salesforce's own.
 */

const test = require('node:test');
const assert = require('node:assert');
const os = require('node:os');
const { execFileSync } = require('node:child_process');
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

test('leaves to the reset what Salesforce refuses to delete through the API', () => {
  const members = [
    ['CustomField', 'Asset.AccountId'], ['CustomField', 'Asset.Thing_ARN__c'],
    ['Layout', 'Asset-Asset Layout'], ['Layout', 'Device_Command__c-Device Command Layout'],
    ['RecordType', 'Asset.Patient_Device'],
  ];
  const keys = build(members).map(([t, m]) => `${t}:${m}`);
  assert.ok(keys.includes('CustomField:Asset.Thing_ARN__c'));
  assert.ok(keys.includes('Layout:Device_Command__c-Device Command Layout'));
  for (const kept of ['CustomField:Asset.AccountId', 'Layout:Asset-Asset Layout', 'RecordType:Asset.Patient_Device']) {
    assert.ok(!keys.includes(kept), `${kept} is never deleted (Salesforce refuses), it is reset`);
  }
});

test('the reset layout loses the project fields, quick actions and related lists, and keeps the rest', () => {
  const fs = require('node:fs');
  const path = require('node:path');
  const { resetLayout } = require('../../scripts/lib/uninstall-manifest');
  const repo = fs.readFileSync(path.join(__dirname, '../../force-app/main/default/layouts/Asset-Asset Layout.layout-meta.xml'), 'utf8');
  const out = resetLayout(repo);
  assert.doesNotMatch(out, /__c<\/field>/);
  assert.doesNotMatch(out, /<field>RecordTypeId<\/field>/, 'refused once the record types are inactive');
  assert.doesNotMatch(out, /<actionType>QuickAction<\/actionType>/);
  assert.doesNotMatch(out, /<relatedList>[A-Za-z_]+__c\./);
  for (const kept of ['<field>Name</field>', '<field>AccountId</field>', '<actionName>Edit</actionName>', 'RelatedCaseList']) {
    assert.ok(out.includes(kept), `${kept} stays on the layout`);
  }
  const orders = [...out.match(/<platformActionList>[\s\S]*<\/platformActionList>/)[0].matchAll(/<sortOrder>(\d+)</g)].map((m) => Number(m[1]));
  assert.deepStrictEqual(orders, orders.map((_, i) => i), 'the actions left are numbered from 0 without gaps');
});

test('the reset takes each Experience Cloud site offline, and changes nothing else in it', () => {
  const fs = require('node:fs');
  const os = require('node:os');
  const path = require('node:path');
  const { writeReset } = require('../../scripts/lib/uninstall-manifest');
  const src = path.join(__dirname, '../../force-app/main/default');
  const out = fs.mkdtempSync(path.join(os.tmpdir(), 'reset-'));
  const members = writeReset(src, out).map(([t, m]) => `${t}:${m}`);
  assert.ok(members.includes('Network:patientPortal'));
  const before = fs.readFileSync(path.join(src, 'networks/patientPortal.network-meta.xml'), 'utf8');
  const after = fs.readFileSync(path.join(out, 'reset/networks/patientPortal.network'), 'utf8');
  assert.match(after, /<status>DownForMaintenance<\/status>/);
  assert.strictEqual(after.replace('DownForMaintenance', 'Live'), before);
});

test('only the portal site and what it uses count as kept with the site', () => {
  const { siteHeld } = require('../../scripts/lib/uninstall-manifest');
  for (const [t, m] of [['Network', 'patientPortal'], ['CustomSite', 'patientPortal'], ['UIBundle', 'patientPortal'],
    ['DigitalExperience', 'site/patientPortal1.sfdc_cms__site/patientPortal1'], ['DigitalExperienceBundle', 'site/patientPortal1'],
    ['DigitalExperienceConfig', 'patientPortal1'], ['PermissionSet', 'Patient_Portal_User'], ['Flow', 'Route_Patient_Portal_Chat'],
    ['QueueRoutingConfig', 'Care_Team_Chat'], ['Bot', 'Patient_Care_Agent'], ['Bot', 'Patient_Portal_Agent'],
    ['GenAiPlannerBundle', 'Patient_Care_Agent_v1'], ['GenAiPlannerBundle', 'Patient_Portal_Agent_v2']]) {
    assert.ok(siteHeld(t, m), `${t} ${m} is kept with the site`);
  }
  for (const [t, m] of [['ApexClass', 'DeviceApi'], ['PermissionSet', 'Care_Team'], ['Flow', 'Other_Flow'], ['Network', 'otherSite'],
    ['GenAiPlannerBundle', 'Some_Other_Agent_v1']]) {
    assert.ok(!siteHeld(t, m), `${t} ${m} left over is a failure`);
  }
});

test('a component Salesforce answers for twice is listed once', () => {
  const fs = require('node:fs');
  const path = require('node:path');
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'held-'));
  fs.writeFileSync(path.join(dir, 'r.tsv'), 'UIBundle\tpatientPortal\tone reason\nUIBundle\tpatientPortal\tanother\nApexClass\tDeviceApi\tin use\n');
  execFileSync('node', [path.join(__dirname, '../../scripts/lib/uninstall-manifest.js'), '--site-held',
    path.join(dir, 'r.tsv'), path.join(dir, 'kept.tsv'), path.join(dir, 'left.tsv')]);
  assert.strictEqual(fs.readFileSync(path.join(dir, 'kept.tsv'), 'utf8'), 'UIBundle\tpatientPortal\tone reason\n');
  assert.strictEqual(fs.readFileSync(path.join(dir, 'left.tsv'), 'utf8'), 'ApexClass\tDeviceApi\tin use\n');
});

test('a delete deploy that failed as a whole deleted nothing, and the rest is sent again', () => {
  const { readAnswer } = require('../../scripts/lib/uninstall-manifest');
  const batch = [['CustomField', 'Asset.A__c'], ['CustomField', 'Asset.B__c'], ['CustomField', 'Asset.Gone__c']];
  // Scratch org, Dec 28: one referenced field, status Failed, no error message,
  // and the other fields listed as deleted were all still in the org.
  const failed = readAnswer(batch, { status: 1, result: { status: 'Failed', details: { componentFailures: [
    { componentType: 'CustomField', fullName: 'Asset.A__c', problem: 'This custom field is referenced elsewhere' },
    { componentType: '', fullName: 'destructiveChangesPost.xml', problem: 'No CustomField named: Asset.Gone__c found' }] } } });
  assert.ok(failed.failedWhole);
  assert.deepStrictEqual(failed.stays, [['CustomField', 'Asset.A__c', 'This custom field is referenced elsewhere']]);
  assert.deepStrictEqual(failed.retry, [['CustomField', 'Asset.B__c']]);
  const unknown = readAnswer([['DigitalExperience', 'site/x']], { status: 1, result: { status: 'Failed',
    errorMessage: 'UNKNOWN_EXCEPTION: An unexpected error occurred.', details: { componentFailures:
      { componentType: 'DigitalExperience', fullName: 'site/x', problem: 'Cannot delete content of type sfdc_cms__site.' } } } });
  assert.match(unknown.why, /UNKNOWN_EXCEPTION/);
  assert.deepStrictEqual(unknown.retry, []);
  const partial = readAnswer(batch, { status: 1, result: { status: 'SucceededPartial', details: { componentFailures: [
    { componentType: 'CustomField', fullName: 'Asset.A__c', problem: 'referenced elsewhere' }] } } });
  assert.ok(!partial.failedWhole);
  assert.deepStrictEqual(partial.retry, []);
  const noType = readAnswer([['CustomMetadata', 'Vital_Sign_Threshold.SpO2'], ['CustomMetadata', 'Value_Assumption.Default']],
    { status: 1, result: { status: 'Failed', errorMessage: 'UNKNOWN_EXCEPTION: Custom metadata type Vital_Sign_Threshold__mdt is not available in this organization.' } });
  assert.deepStrictEqual(noType.retry, [['CustomMetadata', 'Value_Assumption.Default']]);
  const refused = readAnswer(batch, { status: 1, name: 'DeployFailed', message: 'rollbackOnError must be true' });
  assert.ok(refused.failedWhole);
  assert.strictEqual(refused.retry.length, 3);
});

test('what a kept agent or class uses is kept too; anything else left is a failure', () => {
  const { splitHeld } = require('../../scripts/lib/uninstall-manifest');
  const { kept, left } = splitHeld([
    ['Bot', 'Patient_Care_Agent', 'setup object in use'],
    ['GenAiPlannerBundle', 'Patient_Care_Agent_v1', 'This generative ai planner definition is referenced elsewhere. : Generative AI Conversation Definition - x'],
    ['ApexClass', 'DeviceReadingsAgentAction', 'This apex class is referenced elsewhere. : Generative AI Function Definition - Get_Device_Readings'],
    ['CustomField', 'Patient_Vitals__c.Temp__c', 'This custom field is referenced elsewhere. : Apex Class - DeviceReadingsAgentAction'],
    ['CustomObject', 'Patient_Vitals__c', 'This custom object is used by another feature. : Apex Class - DeviceReadingsAgentAction'],
    ['Layout', 'Patient_Vitals__c-Patient Vitals Layout', 'Cannot delete the only layout'],
    ['ApexClass', 'DeviceApi', 'This apex class is referenced elsewhere. : Apex Class - SomethingNotKept'],
    ['CustomField', 'Asset.X__c', 'the delete deploy failed as a whole, so nothing in it was deleted: no reason'],
  ]);
  assert.deepStrictEqual(left.map(([t, m]) => `${t} ${m}`), ['ApexClass DeviceApi', 'CustomField Asset.X__c']);
  assert.strictEqual(kept.length, 6);
  // Without a kept agent, a class its action uses is a failure like any other.
  const alone = splitHeld([['ApexClass', 'DeviceReadingsAgentAction', 'referenced elsewhere. : Generative AI Function Definition - x']]);
  assert.strictEqual(alone.left.length, 1);
});
