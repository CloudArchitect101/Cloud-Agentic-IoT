'use strict';

// Device credential hardening from a community review (#194,
// docs/DEVICE-SECURITY.md). Pins three things that would otherwise only
// fail in AWS: the hand-made policy in the Detailed Install Guide connects
// the same way as the stack's, certificates are attached to exactly one
// Thing, and refused device requests raise an alarm.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.join(__dirname, '../..');
const read = (file) => fs.readFileSync(path.join(root, file), 'utf8');

const RELAY = 'lambda/queue-relay/cloudformation.yaml';

/** One top-level resource's block of the template, by name. */
function block(name) {
  const match = read(RELAY).match(new RegExp(`\\n  ${name}:\\n((?: {4,}.*\\n|\\s*\\n)+)`));
  assert.ok(match, `${RELAY} declares no resource ${name}`);
  return match[1];
}

test('the stack policy lets a certificate connect only as the Thing it is attached to', () => {
  const policy = block('DevicePolicy');
  const connect = policy.match(/Action: iot:Connect\n\s+Resource: (.+)\n\s+Condition:\n\s+Bool:\n\s+(.+)\n/);
  assert.ok(connect, 'DevicePolicy must have an iot:Connect statement with a Bool condition');
  assert.match(connect[1], /:client\/\$\{!iot:Connection\.Thing\.ThingName\}'$/);
  assert.equal(connect[2].trim(), "iot:Connection.Thing.IsAttached: 'true'");
  assert.doesNotMatch(policy, /iot:ClientId/);
});

test("the Detailed Install Guide's hand-made policy connects the same way as the stack's", () => {
  const guide = read('docs/INSTALL-GUIDE.md');
  const json = guide.match(/named `ESP32-Patient-Monitor-Policy`:\n\n```json\n([\s\S]*?)\n```/);
  assert.ok(json, 'the guide must show ESP32-Patient-Monitor-Policy as a json block');
  const policy = JSON.parse(json[1]);
  const connect = policy.Statement.filter((s) => s.Action === 'iot:Connect');
  assert.equal(connect.length, 1);
  assert.equal(connect[0].Resource, 'arn:aws:iot:REGION:ACCOUNT_ID:client/${iot:Connection.Thing.ThingName}');
  assert.deepEqual(connect[0].Condition, { Bool: { 'iot:Connection.Thing.IsAttached': 'true' } });
  // Subscribe and Receive are scoped to the board's own topics, like Publish.
  for (const action of ['iot:Publish', 'iot:Subscribe', 'iot:Receive']) {
    const resources = policy.Statement.filter((s) => s.Action === action).flatMap((s) => [].concat(s.Resource));
    assert.ok(resources.length, `the guide's policy must allow ${action}`);
    for (const r of resources) assert.match(r, /\$\{iot:Connection\.Thing\.ThingName\}/, `${action} on ${r} is not the board's own`);
  }
});

test('provisioning and Re-provision attach each certificate to one Thing only', () => {
  for (const file of ['lambda/device-provisioning/index.js', 'lambda/device-reprovision/index.js']) {
    const calls = [...read(file).matchAll(/new AttachThingPrincipalCommand\(\{([\s\S]*?)\}\)/g)];
    assert.ok(calls.length, `${file} must attach a certificate to its Thing`);
    for (const [, args] of calls) assert.match(args, /thingPrincipalType: 'EXCLUSIVE_THING'/, file);
  }
});

test('requests the device policy refuses raise an alarm on the alarm topic', () => {
  const alarm = block('DeviceAuthErrorsAlarm');
  assert.match(alarm, /Type: AWS::CloudWatch::Alarm/);
  for (const metric of ['Connect.AuthError', 'PublishIn.AuthError', 'Subscribe.AuthError']) {
    assert.match(alarm, new RegExp(`Namespace: AWS/IoT\\n\\s+MetricName: ${metric.replace('.', '\\.')}\\n`), metric);
  }
  assert.match(alarm, /Expression: FILL\(connect, 0\) \+ FILL\(publish, 0\) \+ FILL\(subscribe, 0\)/);
  assert.match(alarm, /Threshold: 0\n\s+ComparisonOperator: GreaterThanThreshold/);
  assert.match(alarm, /AlarmActions: !If \[HasAlarmTopic, \[!Ref AlarmTopicArn\], !Ref AWS::NoValue\]/);
  const template = read(RELAY);
  assert.match(template, /\n  AlarmTopicArn:\n    Type: String\n    Default: ''/);
  assert.match(template, /\n  HasAlarmTopic: !Not \[!Equals \[!Ref AlarmTopicArn, ''\]\]/);
});
