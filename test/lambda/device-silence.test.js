'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const path = require('node:path');
const {
  loadWithFakes, fakeAwsSdk, fakeDynamoDb, fakeSsm, fakeFetch, jsonResponse, captureConsole, withEnv, awsError,
} = require('../helpers/fakes');
const { resources } = require('../helpers/template');

const root = path.join(__dirname, '../..');
const HANDLER = path.join(root, 'lambda/device-silence/index.js');
const TEMPLATE = 'lambda/device-silence/cloudformation.yaml';
const INGEST_TEMPLATE = 'lambda/patient-vitals/cloudformation.yaml';
const KEY_PARAMETER = '/cloud-agentic-iot/salesforce/jwt-private-key';
const INSTANCE = 'https://example.my.salesforce.com';
const ALARM = 'cloud-agentic-iot-telemetry-falling-behind';

const ENV = {
  DYNAMODB_TABLE: 'patient-vitals',
  SILENT_INDEX: 'SilentIndex',
  DEVICE_SILENCE_ACTION: 'DeviceSilenceService',
  SILENT_DEVICE_MINUTES: '10',
  SILENT_SCAN_SEGMENTS: '2',
  SILENT_DEVICE_MAX_ALERTS_PER_RUN: '1000',
  INGEST_BEHIND_ALARM: ALARM,
  SALESFORCE_CLIENT_ID: 'consumer-key',
  SALESFORCE_USERNAME: 'integration@example.com',
  SALESFORCE_LOGIN_URL: 'https://login.salesforce.com',
  SALESFORCE_JWT_KEY_PARAMETER: KEY_PARAMETER,
  SALESFORCE_API_VERSION: '64.0',
  SALESFORCE_TOKEN_CACHE_MINUTES: '30',
  CONFIG_CACHE_SECONDS: '300',
};

const NOW = Date.parse('2026-12-16T18:00:00.000Z');
const MINUTE = 60_000;

/** A STATE item as patient-vitals leaves it: silent from silentAt on. */
const stateItem = (deviceId, silentAt, extra = {}) => ({
  PK: `PATIENT#${deviceId}`, SK: 'STATE', PatientState: 'STABLE', UpdatedAt: '2026-12-16T17:40:00.000Z',
  LastReadingAt: new Date(silentAt - 13 * MINUTE).toISOString(), SilentAt: silentAt,
  ...(extra.SilentAlertedAt ? {} : { SilentWatch: deviceId }), ...extra,
});
const opened = (input) => ({
  actionName: 'DeviceSilenceService', isSuccess: true, errors: null,
  outputValues: { deviceId: input.deviceId, outcome: 'OPENED', caseId: '500000000000001AAA' },
});

function load(t, {
  items = [], env = {}, alarmState = 'OK', alarmError = null, dynamo: dynamoOptions,
  answer = (inputs) => jsonResponse(200, inputs.map(opened)),
} = {}) {
  withEnv(t, { ...ENV, ...env });
  t.mock.method(Date, 'now', () => NOW);
  const dynamo = fakeDynamoDb(items, { indexes: { SilentIndex: 'SilentWatch' }, ...dynamoOptions });
  const cloudwatch = fakeAwsSdk('CloudWatchClient', ['DescribeAlarmsCommand'], (command, input) => {
    if (alarmError) throw alarmError;
    return { MetricAlarms: input.AlarmNames.map((AlarmName) => ({ AlarmName, StateValue: alarmState })) };
  });
  const ssm = fakeSsm({ [KEY_PARAMETER]: '-----BEGIN PRIVATE KEY-----\nfake\n-----END PRIVATE KEY-----' });
  const requests = fakeFetch(t, (request) => {
    if (request.url.endsWith('/services/oauth2/token')) {
      return jsonResponse(200, { access_token: 'token-1', instance_url: INSTANCE });
    }
    return answer(JSON.parse(request.body).inputs, request);
  });
  const { handler } = loadWithFakes(HANDLER, {
    '@aws-sdk/client-dynamodb': { DynamoDBClient: class {} },
    '@aws-sdk/lib-dynamodb': dynamo.sdk,
    '@aws-sdk/client-cloudwatch': cloudwatch.sdk,
    '@aws-sdk/client-ssm': ssm.sdk,
    jsonwebtoken: { sign: () => 'signed-assertion' },
  });
  const calls = () => requests.filter((r) => !r.url.endsWith('/services/oauth2/token'));
  const inputs = () => calls().flatMap((r) => JSON.parse(r.body).inputs);
  const state = (deviceId) => dynamo.table.get(`PATIENT#${deviceId}|STATE`);
  return { handler, dynamo, cloudwatch, calls, inputs, state };
}

/* --------------------------------------------------------- who is reported */

test('a device past its SilentAt is reported once, with when it last read, and marked', async (t) => {
  captureConsole(t);
  const { handler, inputs, state, calls } = load(t, { items: [stateItem('pm-1', NOW - MINUTE)] });

  const result = await handler({});

  assert.deepEqual(inputs(), [{
    deviceId: 'pm-1', lastReadingAtMillis: NOW - 14 * MINUTE, silentMinutes: 10,
  }]);
  assert.equal(calls()[0].url, `${INSTANCE}/services/data/v64.0/actions/custom/apex/DeviceSilenceService`);
  assert.equal(state('pm-1').SilentAlertedAt, new Date(NOW).toISOString());
  assert.equal(state('pm-1').SilentWatch, undefined, 'out of the index once reported');
  assert.equal(result.OPENED, 1);
  assert.equal(result.marked, 1);

  // The next run finds nothing: one alert per silent episode, never a reminder.
  const again = await handler({});
  assert.equal(calls().length, 1);
  assert.equal(again.silent, 0);
});

test('devices still within their window, unwatched, already reported, and reading items are left alone', async (t) => {
  captureConsole(t);
  const { handler, calls } = load(t, {
    items: [
      stateItem('pm-1', NOW + MINUTE),                            // still reading
      { PK: 'PATIENT#pm-2', SK: 'STATE', PatientState: 'STABLE' }, // watch off when it last read
      { PK: 'PATIENT#pm-3', SK: 'VITAL#2026-12-16T17:00:00.000Z', SilentAt: 1 },     // a reading: not in the index
      stateItem('pm-4', NOW - MINUTE, { SilentAlertedAt: '2026-12-16T17:50:00.000Z' }), // reported already
    ],
  });

  const result = await handler({});

  assert.equal(calls().length, 0, 'no Salesforce call when nobody is silent');
  assert.equal(result.silent, 0);
});

test('with SILENT_DEVICE_MINUTES 0 nothing is read or sent', async (t) => {
  captureConsole(t);
  const { handler, dynamo, calls } = load(t, { env: { SILENT_DEVICE_MINUTES: '0' }, items: [stateItem('pm-1', NOW - MINUTE)] });

  const result = await handler({});

  assert.equal(result.skipped, 'off');
  assert.equal(dynamo.calls.length, 0);
  assert.equal(calls().length, 0);
});

/* ------------------------------------------------------------------ noise */

test('a backlog is not silence: with the telemetry alarm in ALARM the run reports nobody', async (t) => {
  const lines = captureConsole(t);
  const { handler, dynamo, calls, cloudwatch } = load(t, { alarmState: 'ALARM', items: [stateItem('pm-1', NOW - MINUTE)] });

  const result = await handler({});

  assert.equal(result.skipped, 'ingest falling behind');
  assert.equal(dynamo.calls.length, 0);
  assert.equal(calls().length, 0);
  assert.deepEqual(cloudwatch.calls[0].input.AlarmNames, [ALARM]);
  assert.ok(lines.some((line) => line.startsWith('Silent-device check skipped')));
});

test('an alarm that cannot be read does not stop the check: a missed alert is worse', async (t) => {
  captureConsole(t);
  const { handler, inputs } = load(t, { alarmError: awsError('AccessDenied'), items: [stateItem('pm-1', NOW - MINUTE)] });

  await handler({});

  assert.equal(inputs().length, 1);
});

test('an outage reaches Salesforce over several runs, oldest silence first', async (t) => {
  captureConsole(t);
  const items = Array.from({ length: 450 }, (_, n) => stateItem(`pm-${n}`, NOW - (n + 1) * 1000));
  const { handler, calls, inputs } = load(t, { env: { SILENT_DEVICE_MAX_ALERTS_PER_RUN: '300' }, items });

  const first = await handler({});

  assert.deepEqual(calls().map((c) => JSON.parse(c.body).inputs.length), [200, 100], '200 devices per call');
  assert.equal(first.waiting, 150);
  assert.equal(inputs()[0].deviceId, 'pm-449', 'the longest silent goes first');

  const second = await handler({});
  assert.equal(second.silent, 150);
  assert.equal(second.waiting, 0);
  assert.equal(new Set(inputs().map((i) => i.deviceId)).size, 450, 'each device sent once');
});

/* ---------------------------------------------------------------- retries */

test('a call Salesforce refuses leaves its devices unmarked, so the next run sends them again', async (t) => {
  captureConsole(t);
  let down = true;
  const { handler, state, inputs } = load(t, {
    items: [stateItem('pm-1', NOW - MINUTE)],
    answer: (batch) => (down ? jsonResponse(503, [{ message: 'Service Unavailable' }]) : jsonResponse(200, batch.map(opened))),
  });

  const first = await handler({});
  assert.equal(first.failed, 1);
  assert.equal(state('pm-1').SilentAlertedAt, undefined);

  down = false;
  await handler({});
  assert.equal(inputs().length, 2);
  assert.ok(state('pm-1').SilentAlertedAt);
});

test('a device Salesforce could not open a Case for stays unmarked; one that already has one is marked', async (t) => {
  captureConsole(t);
  const { handler, state } = load(t, {
    items: [stateItem('pm-1', NOW - MINUTE), stateItem('pm-2', NOW - 2 * MINUTE), stateItem('pm-3', NOW - 3 * MINUTE)],
    answer: (batch) => jsonResponse(200, batch.map((input) => {
      if (input.deviceId === 'pm-1') return { actionName: 'DeviceSilenceService', isSuccess: true, outputValues: { deviceId: 'pm-1', outcome: 'FAILED' } };
      if (input.deviceId === 'pm-2') return { actionName: 'DeviceSilenceService', isSuccess: false, errors: [{ statusCode: 'UNKNOWN_EXCEPTION', message: 'x' }] };
      return { actionName: 'DeviceSilenceService', isSuccess: true, outputValues: { deviceId: 'pm-3', outcome: 'ALREADY_OPEN' } };
    })),
  });

  const result = await handler({});

  assert.equal(result.failed, 2);
  assert.equal(result.ALREADY_OPEN, 1);
  assert.equal(state('pm-1').SilentAlertedAt, undefined);
  assert.equal(state('pm-2').SilentAlertedAt, undefined);
  assert.ok(state('pm-3').SilentAlertedAt);
});

test('a reading that arrives while Salesforce answers wins: the device is not marked silent', async (t) => {
  captureConsole(t);
  const { handler, state } = load(t, {
    items: [stateItem('pm-1', NOW - MINUTE)],
    dynamo: {
      beforeUpdate: (table, input) => {
        // patient-vitals moved the watch on between the Scan and the mark.
        if (input.UpdateExpression.startsWith('SET SilentAlertedAt')) table.get('PATIENT#pm-1|STATE').SilentAt = NOW + 13 * MINUTE;
      },
    },
  });

  const result = await handler({});

  assert.equal(result.readingMeanwhile, 1);
  assert.equal(state('pm-1').SilentAlertedAt, undefined);
});

test('a Scan DynamoDB refuses fails the run, for the errors alarm and the next run', async (t) => {
  captureConsole(t);
  const { handler } = load(t, {
    items: [stateItem('pm-1', NOW - MINUTE)],
    dynamo: { fail: (command) => { if (command === 'ScanCommand') throw awsError('ProvisionedThroughputExceededException'); } },
  });

  await assert.rejects(handler({}), /ProvisionedThroughputExceededException/);
});

/* -------------------------------------------------------------- measurable */

test('every run logs its KPIs as CloudWatch metrics, and no reading', async (t) => {
  const lines = captureConsole(t);
  const { handler } = load(t, { items: [stateItem('pm-1', NOW - MINUTE)] });

  await handler({});

  const emf = lines.map((line) => { try { return JSON.parse(line); } catch { return null; } }).find((x) => x && x._aws);
  assert.ok(emf, 'one embedded-metric line');
  assert.equal(emf._aws.CloudWatchMetrics[0].Namespace, 'CloudAgenticIoT');
  assert.deepEqual(emf._aws.CloudWatchMetrics[0].Metrics.map((m) => m.Name), ['SilentDevices', 'SilentCasesOpened', 'SilentAlertsFailed']);
  assert.equal(emf.SilentDevices, 1);
  assert.equal(emf.SilentCasesOpened, 1);
  assert.ok(!lines.some((line) => /temperature/i.test(line)), 'no reading in the logs');
});

/* --------------------------------------------------------------- template */

test('the template: an unconditional function, a schedule off at 0, a narrow role and an errors alarm', () => {
  const found = resources(TEMPLATE);
  const ingest = resources(INGEST_TEMPLATE);
  const lines = (name, from = found) => (from.get(name) || []).join('\n');
  assert.match(lines('DeviceSilenceFunction'), /FunctionName: cloud-agentic-iot-device-silence\n/);
  assert.doesNotMatch(lines('DeviceSilenceFunction'), /Condition:|ReservedConcurrentExecutions/,
    'scripts/deploy-aws.sh pushes code to every declared function, and a new account has no concurrency to reserve');
  assert.match(lines('DeviceSilenceSchedule'), /State: !If \[SilentCheckOn, ENABLED, DISABLED\]/);
  assert.match(lines('DeviceSilenceSchedule'), /'rate\(1 minute\)'/, 'EventBridge wants "minute" for 1');
  assert.match(lines('DeviceSilenceInvokePermission'), /SourceArn: !GetAtt DeviceSilenceSchedule\.Arn/);
  const role = lines('DeviceSilenceRole');
  assert.match(role, /Action: dynamodb:Scan\n\s+Resource: !Sub '.*:table\/\$\{PatientVitalsTableName\}\/index\/SilentIndex'/, 'the index, never the readings');
  assert.match(role, /Action: dynamodb:UpdateItem\n\s+Resource: !Sub '.*:table\/\$\{PatientVitalsTableName\}'/);
  assert.doesNotMatch(role, /dynamodb:\*|PutItem|DeleteItem|dynamodb:Query|GetItem/);
  assert.match(lines('DeviceSilenceFunction'), /DYNAMODB_TABLE: !Ref PatientVitalsTableName/);
  const table = lines('PatientVitalsTable', ingest);
  assert.match(table, /TableName: !Ref PatientVitalsTableName/, 'the name this stack is given');
  assert.match(table, /IndexName: SilentIndex\n\s+KeySchema:\n\s+- AttributeName: SilentWatch\n\s+KeyType: HASH/);
  assert.match(table, /NonKeyAttributes: \[SilentAt, LastReadingAt\]/);
  assert.match(role, /cloudwatch:DescribeAlarms\n\s+Resource: .*alarm:cloud-agentic-iot-telemetry-falling-behind'/);
  assert.match(lines('IngestFallingBehindAlarm', ingest), /AlarmName: cloud-agentic-iot-telemetry-falling-behind\n/, 'the alarm the check reads');
  assert.match(lines('DeviceSilenceErrorsAlarm'), /AlarmName: cloud-agentic-iot-device-silence-errors/);
  assert.match(lines('PatientVitalsLambda', ingest), /SILENT_DEVICE_MINUTES: !Ref SilentDeviceMinutes/);
  for (const name of Object.keys(ENV).filter((n) => !n.startsWith('SALESFORCE_') && n !== 'CONFIG_CACHE_SECONDS')) {
    assert.match(lines('DeviceSilenceFunction'), new RegExp(`${name}: `), `${name} is set by the template`);
  }
});

// The check has a stack of its own and no stack imports another's outputs, so
// what the two share is given to each, and has to be given the same.
test('the silence stack and the ingestion stack agree on what they share', () => {
  const fs = require('node:fs');
  const path = require('node:path');
  const { declaredParameters } = require('../../scripts/lib/stack-parameters');
  const text = (file) => fs.readFileSync(path.join(__dirname, '../..', file), 'utf8');
  const defaultOf = (file, parameter) => {
    const match = text(file).match(new RegExp(`\\n  ${parameter}:\\n(?:    .*\\n)*?    Default: (.*)\\n`));
    assert.ok(match, `${file} declares ${parameter} with a default`);
    return match[1];
  };
  for (const parameter of ['PatientVitalsTableName', 'SilentDeviceMinutes']) {
    assert.ok(declaredParameters(text(TEMPLATE)).includes(parameter), `${TEMPLATE} declares ${parameter}`);
    assert.equal(defaultOf(TEMPLATE, parameter), defaultOf(INGEST_TEMPLATE, parameter), `${parameter}: the two defaults`);
    for (const env of ['Dev', 'Prod']) {
      const { stacks } = require(`../../config/${env}.json`);
      assert.equal(stacks['device-silence'][parameter], stacks['patient-vitals'][parameter],
        `config/${env}.json: device-silence.${parameter} and patient-vitals.${parameter} differ`);
    }
  }
});

test('each environment watches for a window several readings long', () => {
  for (const env of ['Dev', 'Prod']) {
    const config = require(`../../config/${env}.json`);
    const minutes = config.stacks['patient-vitals'].SilentDeviceMinutes;
    const readingSeconds = config.devices['patient-monitor'].telemetrySeconds;
    assert.ok(minutes > 0, `${env}: the check is on`);
    assert.ok(minutes * 60 >= 10 * readingSeconds, `${env}: ${minutes} min is under 10 readings of ${readingSeconds} s, so a slow board looks silent`);
  }
});
