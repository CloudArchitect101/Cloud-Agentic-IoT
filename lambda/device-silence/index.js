'use strict';

/*
 * device-silence/index.js
 *
 * The silent-device alert: a monitored device that sends no reading for
 * SILENT_DEVICE_MINUTES gets one Case in Salesforce, so a dead sensor, a board
 * that lost power or Wi-Fi, or a firmware fault is noticed by a person
 * instead of looking like a quiet, healthy device.
 *
 *   EventBridge schedule (every SilentDeviceCheckMinutes)
 *       -> this function: one Scan of SilentIndex for devices past their SilentAt
 *       -> DeviceSilenceService (invocable Apex), up to 200 devices a call
 *       -> one open Case per silent device (Origin Silent Device Rule)
 *       -> SilentAlertedAt on the device's STATE item, so it is reported once
 *
 * Why a reading, not the connection: a board whose sensor stopped answering
 * stays connected and Online, and simply stops publishing readings (the
 * patient monitor sends a stored reading only when its sensor reads). So
 * Online alone cannot say the device is working, and Offline alone opened
 * nothing. This catches both.
 *
 * patient-vitals keeps, on each device's STATE item, when AWS IoT last
 * received a reading (LastReadingAt) and when the device counts as silent
 * (SilentAt, epoch milliseconds), and SilentWatch, which puts the item in the
 * sparse SilentIndex this function scans. It refreshes them about every
 * third of the window, not on every reading, and SilentAt allows for that,
 * so a device is never reported early. Reporting a device takes it out of
 * the index; when readings come back, patient-vitals puts it back and
 * removes SilentAlertedAt, and the next silence is a new episode.
 *
 * Noise: one alert per silent episode, never a reminder. Salesforce opens no
 * second Case while the device's last one is open, so a device that comes
 * and goes adds to its open Case's history instead of the queue. A device
 * that has never sent a reading has no STATE item and is not watched; an
 * Internal Device (the ward board) sends no readings and is never watched.
 *
 * A backlog is not silence: when readings wait in the telemetry queue
 * (INGEST_BEHIND_ALARM in ALARM), every device would look silent, so the run
 * reports nothing and the next run, after the backlog, decides.
 *
 * Retries: a device is marked only after Salesforce took it, and only if no
 * reading arrived in between (the mark is conditional on the SilentAt that
 * was read). A call Salesforce does not take leaves its devices unmarked, and
 * the next run sends them again; the open-Case check makes that safe. At
 * most SILENT_DEVICE_MAX_ALERTS_PER_RUN devices are sent per run, oldest
 * silence first, so a site-wide outage reaches Salesforce over several runs
 * instead of in one burst. The rest wait, still unmarked.
 *
 * Measurable: one summary line per run and, in CloudWatch embedded metric
 * format, SilentDevices, SilentCasesOpened and SilentAlertsFailed in the
 * CloudAgenticIoT namespace. Logs carry Thing names and counts, never a
 * reading.
 *
 * Cost (docs/LIVE-STATUS.md#silent-devices): one Scan of the small sparse
 * index per run, and one Salesforce call per 200 silent devices, none when
 * every device reads.
 */

const { DynamoDBClient } = require('@aws-sdk/client-dynamodb');
const { DynamoDBDocumentClient, ScanCommand, UpdateCommand } = require('@aws-sdk/lib-dynamodb');
const { CloudWatchClient, DescribeAlarmsCommand } = require('@aws-sdk/client-cloudwatch');
const { invokeAction } = require('@cloud-agentic-iot/shared/salesforce');
const { chunk, isThingName } = require('@cloud-agentic-iot/shared/api');
const { requiredEnv, numberEnv } = require('@cloud-agentic-iot/shared/env');

const dynamodb = DynamoDBDocumentClient.from(new DynamoDBClient({}));
const cloudwatch = new CloudWatchClient({});

// Inputs per DeviceSilenceService call: the class takes them together, with
// a fixed number of queries and one insert.
const INPUTS_PER_CALL = 200;
const METRIC_NAMESPACE = 'CloudAgenticIoT';
// What DeviceSilenceService says it did with a device.
const OUTCOMES = ['OPENED', 'ALREADY_OPEN', 'NO_DEVICE', 'INTERNAL_DEVICE'];

exports.handler = async () => {
  // Read first, so a template defect fails the run by name before any call.
  const table = requiredEnv('DYNAMODB_TABLE');
  const index = requiredEnv('SILENT_INDEX');
  const action = requiredEnv('DEVICE_SILENCE_ACTION');
  const silentMinutes = minutesOrZero('SILENT_DEVICE_MINUTES');
  const segments = numberEnv('SILENT_SCAN_SEGMENTS');
  const maxAlerts = numberEnv('SILENT_DEVICE_MAX_ALERTS_PER_RUN');
  const behindAlarm = process.env.INGEST_BEHIND_ALARM || '';

  const tally = {
    silent: 0, sent: 0, waiting: 0, failed: 0, marked: 0, readingMeanwhile: 0,
    ...Object.fromEntries(OUTCOMES.map((o) => [o, 0])),
  };
  if (silentMinutes === 0) {
    // The schedule is off with it; a run by hand says why it did nothing.
    console.log('Silent-device check is off (SILENT_DEVICE_MINUTES is 0)');
    return { skipped: 'off', ...tally };
  }
  if (behindAlarm && await ingestBehind(behindAlarm)) {
    console.warn('Silent-device check skipped: readings are waiting in the telemetry queue, so devices only look silent', { alarm: behindAlarm });
    return { skipped: 'ingest falling behind', ...tally };
  }

  const now = Date.now();
  const silent = await findSilent(table, index, Math.round(segments), now);
  tally.silent = silent.length;
  // Oldest silence first, so a device is never starved by newer ones.
  silent.sort((a, b) => a.silentAt - b.silentAt);
  const toSend = silent.slice(0, Math.round(maxAlerts));
  tally.waiting = silent.length - toSend.length;

  // One call at a time: the org sees at most one of these open at once.
  for (const part of chunk(toSend, INPUTS_PER_CALL)) {
    let results;
    try {
      results = await invokeAction(action, part.map((device) => toInput(device, silentMinutes)));
    } catch (err) {
      // Down, out of API calls, or refusing the integration user. These
      // devices stay unmarked, and the next run sends them again.
      console.error('Salesforce did not take a silent-device call; the next run sends these again', {
        error: err.message, status: err.status, devices: part.length,
      });
      tally.failed += part.length;
      continue;
    }
    tally.sent += part.length;
    await Promise.all(part.map((device, n) => settle(device, Array.isArray(results) ? results[n] : undefined, table, tally)));
  }

  console.log('Silent-device check done', { silentMinutes, ...tally });
  console.log(JSON.stringify(metrics(tally, now)));
  return tally;
};

/** 0, or a positive number of minutes: 0 turns the check off. */
function minutesOrZero(name) {
  const value = Number(requiredEnv(name));
  if (!Number.isFinite(value) || value < 0) {
    throw new Error(`${name} must be 0 or a positive number of minutes, not "${process.env[name]}".`);
  }
  return value;
}

/**
 * Whether the telemetry queue is falling behind. A failed look counts as
 * not: a missed alert is worse than one more check, and the alarm has its
 * own notification.
 */
async function ingestBehind(alarmName) {
  try {
    const result = await cloudwatch.send(new DescribeAlarmsCommand({ AlarmNames: [alarmName], AlarmTypes: ['MetricAlarm'] }));
    const alarm = (result.MetricAlarms || [])[0];
    return Boolean(alarm && alarm.StateValue === 'ALARM');
  } catch (err) {
    console.warn('Could not read the telemetry backlog alarm; checking anyway', { alarm: alarmName, error: err.message });
    return false;
  }
}

/**
 * The devices past their SilentAt and not yet reported, from a parallel
 * Scan of SilentIndex. The index is sparse: it holds only the STATE items
 * of watched devices not yet reported (SilentWatch), about 100 bytes each,
 * never the readings Dev keeps in the same table. At a million devices a
 * run reads about 120 MB, under a cent (docs/LIVE-STATUS.md#silent-devices).
 * Throws when DynamoDB cannot answer: the run fails, its errors alarm fires,
 * and the next run tries again.
 */
async function findSilent(table, index, segments, now) {
  const found = [];
  await Promise.all(Array.from({ length: segments }, async (_, segment) => {
    let start;
    do {
      const page = await dynamodb.send(new ScanCommand({
        TableName: table,
        IndexName: index,
        Segment: segment,
        TotalSegments: segments,
        FilterExpression: 'SilentAt <= :now',
        ProjectionExpression: 'PK, SilentAt, LastReadingAt',
        ExpressionAttributeValues: { ':now': now },
        ...(start ? { ExclusiveStartKey: start } : {}),
      }));
      for (const item of page.Items || []) {
        const deviceId = typeof item.PK === 'string' ? item.PK.slice('PATIENT#'.length) : '';
        if (!isThingName(deviceId) || !Number.isFinite(item.SilentAt)) {
          console.warn('Skipped a STATE item that names no device or has no SilentAt', { pk: String(item.PK).slice(0, 140) });
          continue;
        }
        found.push({ deviceId, silentAt: item.SilentAt, lastReadingAt: item.LastReadingAt });
      }
      start = page.LastEvaluatedKey;
    } while (start);
  }));
  return found;
}

/** DeviceSilenceService's input for one device. */
function toInput(device, silentMinutes) {
  const at = Date.parse(device.lastReadingAt);
  return {
    deviceId: device.deviceId,
    // Null when the item has none, and Salesforce says "unknown".
    lastReadingAtMillis: Number.isFinite(at) ? at : null,
    silentMinutes: Math.round(silentMinutes),
  };
}

/**
 * Counts what Salesforce did with one device and, when it took it, marks the
 * device reported. The mark holds only if SilentAt is still the one read: a
 * reading that arrived since moved it, and the device is not silent now.
 */
async function settle(device, result, table, tally) {
  if (!result || !result.isSuccess) {
    tally.failed += 1;
    console.error('Salesforce did not take a silent device', { deviceId: device.deviceId, errors: errorsOf(result) });
    return;
  }
  const outcome = String((result.outputValues || {}).outcome || '');
  if (!OUTCOMES.includes(outcome)) {
    // FAILED (the Case insert was refused) or an answer this does not know:
    // left unmarked, so the next run sends it again.
    tally.failed += 1;
    console.error('Salesforce opened no Case for a silent device', { deviceId: device.deviceId, outcome });
    return;
  }
  tally[outcome] += 1;
  if (outcome === 'OPENED') {
    console.log('Silent-device Case opened', { deviceId: device.deviceId, lastReadingAt: device.lastReadingAt || null });
  } else if (outcome === 'NO_DEVICE') {
    // A STATE item for a board with no Asset: deprovisioned, or a test.
    console.log('A silent device has no Asset in Salesforce', { deviceId: device.deviceId });
  }
  try {
    await dynamodb.send(new UpdateCommand({
      TableName: table,
      Key: { PK: `PATIENT#${device.deviceId}`, SK: 'STATE' },
      // Out of the index: reported once, and never read again until it reads.
      UpdateExpression: 'SET SilentAlertedAt = :at REMOVE SilentWatch',
      ConditionExpression: 'SilentAt = :seen',
      ExpressionAttributeValues: { ':at': new Date(Date.now()).toISOString(), ':seen': device.silentAt },
    }));
    tally.marked += 1;
  } catch (err) {
    if (err.name === 'ConditionalCheckFailedException') {
      tally.readingMeanwhile += 1;   // the device read again while Salesforce was answering
      return;
    }
    // Unmarked, it is sent again next run, and its open Case means no second one.
    console.error('Could not mark a silent device reported', { deviceId: device.deviceId, error: err.message });
  }
}

/** The run's KPIs as one CloudWatch embedded-metric-format line. */
function metrics(tally, now) {
  return {
    _aws: {
      Timestamp: now,
      CloudWatchMetrics: [{
        Namespace: METRIC_NAMESPACE,
        Dimensions: [[]],
        Metrics: [
          { Name: 'SilentDevices', Unit: 'Count' },
          { Name: 'SilentCasesOpened', Unit: 'Count' },
          { Name: 'SilentAlertsFailed', Unit: 'Count' },
        ],
      }],
    },
    SilentDevices: tally.silent,
    SilentCasesOpened: tally.OPENED,
    SilentAlertsFailed: tally.failed,
  };
}

/** Salesforce's error codes and messages for one input, whatever shape they came in. */
function errorsOf(result) {
  const errors = result && Array.isArray(result.errors) ? result.errors : [];
  return errors.map((error) => ({ statusCode: error && error.statusCode, message: error && error.message }));
}
