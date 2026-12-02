#!/usr/bin/env node
'use strict';

/*
 * salesforce-limits.js - Salesforce limits at 1, 10,000 and 1,000,000 devices.
 *
 *   npm run limits                     the three tiers, Prod settings, as Markdown
 *   node test/load/salesforce-limits.js --devices 250000
 *
 * Works out, per day, what a fleet costs a production Salesforce org with ONE
 * Salesforce licence: Daily API Requests, platform events, async Apex, data
 * storage and Data Cloud credits, plus the AWS bill. docs/SALESFORCE-LIMITS.md
 * prints these tables, and test/load/salesforce-limits.test.js fails when the
 * page and this model disagree, or when a tier stops fitting.
 *
 * Where each number comes from:
 *   - Records sent to Salesforce per device per day: measured, not assumed.
 *     The fleet simulation (fleet-simulation.js) runs lambda/patient-vitals and
 *     lambda/salesforce-sync, unchanged, over 10,000 boards with Prod settings.
 *   - How those records become API calls: the batch size, batching window and
 *     maximum concurrency of each SQS queue in config/Prod.json and the
 *     templates, with a deliberately pessimistic floor (below).
 *   - What happens per device that the code cannot tell us (how often a board
 *     reconnects, how many commands it gets, how many cross the alert
 *     temperature): ASSUMPTIONS, each stated on the page.
 *   - Salesforce's allocations: LIMITS, each with its source.
 */

const path = require('node:path');
const fs = require('node:fs');
const { simulate, perMonth } = require('./fleet-simulation');
const { loadConfig } = require('../../scripts/lib/stack-parameters');

const ROOT = path.join(__dirname, '../..');
const DAY_SECONDS = 86_400;
const TIERS = [1, 10_000, 1_000_000];

// Salesforce's allocations for a production org with one Salesforce licence.
// Checked 2026-12-02 against the pages listed under Sources in
// docs/SALESFORCE-LIMITS.md.
const LIMITS = {
  licences: 1,
  // 100,000 + licences x calls per licence type (Salesforce licence: 1,000 in
  // Enterprise, 5,000 in Unlimited and Performance). Developer Edition: 15,000.
  apiRequestsPerDay: { enterprise: 100_000 + 1 * 1_000, unlimited: 100_000 + 1 * 5_000, developer: 15_000 },
  // API calls running 20 seconds or longer at once: 25 in production.
  longRunningConcurrent: 25,
  // High-volume platform events: published per hour (Enterprise and
  // Unlimited 250,000); delivered to API clients (CometD, empApi, Pub/Sub)
  // per 24 hours (Enterprise 25,000, Unlimited 50,000). Apex trigger
  // subscribers do not count toward delivery.
  platformEventsPublishedPerHour: 250_000,
  platformEventDeliveriesPerDay: { enterprise: 25_000, unlimited: 50_000 },
  // Async Apex (Queueable, batch, future, scheduled) per 24 hours: 250,000 or
  // 200 x user licences, whichever is greater.
  asyncApexPerDay: Math.max(250_000, 200 * 1),
  // Data storage: 10 GB plus 20 MB per user licence (Enterprise, Unlimited).
  dataStorageMB: 10 * 1024 + 20 * 1,
  // Most records count as 2 KB of data storage.
  recordKB: 2,
  // Data Cloud: credits per million rows through an external batch data
  // pipeline (the S3 data stream), and per million rows read by federation.
  dataCloudBatchCreditsPerMillionRows: 2_000,
  dataCloudFederationCreditsPerMillionRows: 70,
  // What an Enterprise org gets free each year with Data Cloud (COST-MODEL.md).
  dataCloudFreeCreditsPerYear: 250_000,
};

// What the code cannot know. Each is on the page, and each can be changed here.
const ASSUMPTIONS = {
  readingSeconds: null,           // from config/Prod.json devices.patient-monitor.telemetrySeconds
  atRisk: 0.02,                   // share of devices AT_RISK at any time (clinical reminders)
  critical: 0.01,                 // share CRITICAL
  stateChangesPerDay: 2,          // per device: STABLE to AT_RISK and back once a day
  presenceEventsPerDay: 2,        // per device: one dropped connection a day (disconnect + connect)
  commandsPerDay: 200,            // for the whole org: commands come from people and agents, not from devices
  alertCrossingShare: 0.01,       // share of devices crossing the alert temperature per day (rule on)
  alertRecordsPerHotDay: 2,       // a device hot all day: the crossing + one 12-hour safety repeat
  slackCommandsPerDay: 50,        // for the whole org, not per device
  slackCallsPerCommand: 3,        // a query or two and a write
  queueCardTabsOpen: 1,           // browser tabs with the live queue card open all day (empApi)
  vitalsRetentionDays: 90,        // Device_Platform_Setting.Default Vitals_Retention_Days__c
  caseRetentionDays: 90,          // closed Cases kept this long (an assumption: Salesforce keeps them until deleted)
};

// AWS, per device per month at a reading every 30 s (COST-MODEL.md section 2,
// SCALING.md "Monthly cost"), plus the per-account baseline (CloudWatch logs
// and alarms, about $1 to $5 a month).
const AWS = {
  perDeviceMonthUSD: 0.077,
  perDeviceMonthWithKinesisUSD: 0.037,   // lever 2 in SCALING.md: worth it near a million
  accountBaselineMonthUSD: 3,
};

/**
 * Salesforce API calls a day for one queue-fed function, as an upper bound.
 *
 * Lambda hands a function a batch when it holds batchSize messages or the
 * batching window has passed. Each invocation makes one call per `perCall`
 * records (200: sObject Collections and invocable actions take at most 200).
 * A quiet queue therefore costs up to one call per window per concurrent
 * poller, however few records are waiting: that is the floor below,
 * min(events, concurrency x windows a day). It is pessimistic on purpose;
 * the real count is the function's invocations in CloudWatch.
 */
function callsPerDay(events, { batchSize, windowSeconds, concurrency, perCall = 200 }) {
  if (!events) return 0;
  // No window: Lambda passes on whatever is waiting at once, at worst one
  // message an invocation.
  if (!(windowSeconds > 0)) return events;
  const windows = DAY_SECONDS / windowSeconds;
  const invocations = Math.min(events, concurrency * windows) + events / batchSize;
  return invocations + (batchSize > perCall ? events / perCall : 0);
}

/** The queue settings Prod deploys, from config/Prod.json and the template. */
function queueSettings(env = 'Prod') {
  const stack = loadConfig(env).stacks['patient-vitals'];
  const template = fs.readFileSync(path.join(ROOT, 'lambda/patient-vitals/cloudformation.yaml'), 'utf8');
  // device-presence and device-command-ack fix their concurrency in the template.
  const fixed = (logicalId) => {
    const block = template.slice(template.indexOf(`  ${logicalId}:`));
    return Number(block.match(/MaximumConcurrency:\s*(\d+)/)[1]);
  };
  return {
    sync: { batchSize: Number(stack.SyncBatchSize), windowSeconds: Number(stack.SyncBatchWindowSeconds), concurrency: Number(stack.SyncMaxConcurrency) },
    presence: { batchSize: Number(stack.PresenceBatchSize), windowSeconds: Number(stack.PresenceBatchWindowSeconds), concurrency: fixed('PresenceEventSourceMapping') },
    ack: { batchSize: 10, windowSeconds: 0, concurrency: fixed('CommandAckEventSourceMapping') },
  };
}

/**
 * Records per device per day that salesforce-sync sends, measured by running
 * the real ingest and sync code over a sample fleet. Linear in the fleet
 * (fleet-simulation.test.js checks that), so a sample of 10,000 stands for a
 * million.
 */
async function measuredRecordsPerDevicePerDay(sample = 10_000) {
  const result = await simulate({
    devices: sample, env: 'Prod',
    atRisk: ASSUMPTIONS.atRisk, critical: ASSUMPTIONS.critical, changesPerDay: ASSUMPTIONS.stateChangesPerDay,
  });
  const month = perMonth(result);
  return {
    recordsPerDevicePerDay: month.salesforceRecords / 30 / sample,
    firstContactCallsPerDevice: result.rounds.firstContact.salesforceUpserts / sample,
    readingSeconds: result.settings.intervalSeconds,
  };
}

/** Everything one fleet size costs Salesforce and AWS in a day (a month for AWS). */
function tier(devices, measured, { profile = 'typical', queues = queueSettings() } = {}) {
  const a = ASSUMPTIONS;
  const readingsPerDevice = DAY_SECONDS / measured.readingSeconds;
  const hotAllDay = profile === 'stress';
  const crossings = hotAllDay ? devices : devices * a.alertCrossingShare;   // Cases opened a day
  const alertRecords = hotAllDay ? devices * a.alertRecordsPerHotDay : crossings;

  const events = {
    sync: devices * measured.recordsPerDevicePerDay + alertRecords,
    presence: devices * a.presenceEventsPerDay,
    ack: devices ? Math.min(devices * 10, a.commandsPerDay) : 0,   // at most 10 a device a day
  };
  const calls = {
    sync: callsPerDay(events.sync, queues.sync),
    presence: callsPerDay(events.presence, queues.presence),
    ack: callsPerDay(events.ack, queues.ack),
    slack: a.slackCommandsPerDay * a.slackCallsPerCommand,
  };
  const apiCalls = Math.ceil(calls.sync + calls.presence + calls.ack + calls.slack);
  const unbatched = Math.ceil(events.sync + events.presence + events.ack + calls.slack);

  // A Case that opens or closes changes its queue's depth: one
  // Queue_Depth_Change__e per transaction (CaseQueueMonitorService). Opens
  // ride on sync calls, many Cases to a call; closes are one person's clicks.
  const caseOpenTransactions = Math.min(crossings, calls.sync);
  const caseCloses = hotAllDay ? 0 : crossings;   // hot all day: the Case stays open
  const platformEvents = Math.ceil(caseOpenTransactions + caseCloses);
  const deliveries = platformEvents * a.queueCardTabsOpen;
  // A close starts RoomTemperatureRearmJob; a depth change starts
  // QueueDepthRelayQueueable when a ward board follows the queue.
  const asyncApex = Math.ceil(caseCloses + platformEvents);

  const vitalsKept = events.sync * a.vitalsRetentionDays;
  const casesKept = crossings * a.caseRetentionDays;
  const storageMB = ((vitalsKept + casesKept + devices) * LIMITS.recordKB) / 1024;   // + one Asset per device

  // Data Cloud: Prod exports nothing (DataCloudExport false). If every
  // reading were exported, as Dev does:
  const dataCloudRowsPerDay = devices * readingsPerDevice;
  const dataCloudCreditsPerYear = (dataCloudRowsPerDay / 1e6) * LIMITS.dataCloudBatchCreditsPerMillionRows * 365;
  const hourlyRollupCreditsPerYear = ((devices * 24) / 1e6) * LIMITS.dataCloudBatchCreditsPerMillionRows * 365;

  return {
    devices, profile,
    events, calls, apiCalls, unbatched,
    apiPercent: { enterprise: pct(apiCalls, LIMITS.apiRequestsPerDay.enterprise), unlimited: pct(apiCalls, LIMITS.apiRequestsPerDay.unlimited) },
    apiCallsPer1000Devices: (apiCalls / devices) * 1000,
    firstContactCalls: Math.ceil(devices * measured.firstContactCallsPerDevice),
    longRunningConcurrentMax: queues.sync.concurrency + queues.presence.concurrency + queues.ack.concurrency,
    platformEvents, peakEventsPerHour: platformEvents, deliveries, asyncApex,
    storageMB, storagePercent: pct(storageMB, LIMITS.dataStorageMB),
    dataCloudRowsPerDay, dataCloudCreditsPerYear, hourlyRollupCreditsPerYear,
    awsMonthUSD: AWS.accountBaselineMonthUSD + devices * AWS.perDeviceMonthUSD,
    awsMonthWithKinesisUSD: AWS.accountBaselineMonthUSD + devices * AWS.perDeviceMonthWithKinesisUSD,
  };
}

function pct(used, max) {
  return (used / max) * 100;
}

async function model({ tiers = TIERS, profile = 'typical' } = {}) {
  const measured = await measuredRecordsPerDevicePerDay();
  const queues = queueSettings();
  return { measured, queues, tiers: tiers.map((devices) => tier(devices, measured, { profile, queues })) };
}

// ---- Markdown, exactly as docs/SALESFORCE-LIMITS.md prints it -------------

const n = (v) => Math.round(v).toLocaleString('en-US');
const p = (v) => (v < 0.1 ? '<0.1%' : v < 10 ? `${v.toFixed(1)}%` : `${Math.round(v).toLocaleString('en-US')}%`);
const usd = (v) => `$${Math.round(v).toLocaleString('en-US')}`;
const gb = (mb) => (mb < 1024 ? `${n(mb < 1 ? 1 : mb)} MB` : `${(mb / 1024).toFixed(mb < 10 * 1024 ? 1 : 0)} GB`);
const verdict = (percent) => (percent < 50 ? 'fits' : percent < 80 ? 'fits, watch it' : percent <= 100 ? 'near the limit' : '**over**');

function apiTable({ tiers }) {
  const head = ['| Per day, Prod settings | 1 device | 10,000 devices | 1,000,000 devices |', '| --- | ---: | ---: | ---: |'];
  const row = (label, f) => `| ${label} | ${tiers.map(f).join(' | ')} |`;
  return [
    ...head,
    row('Records to `Patient_Vitals__c` (state changes, reminders, alerts)', (t) => n(t.events.sync)),
    row('API calls: `salesforce-sync`', (t) => n(t.calls.sync)),
    row('API calls: `device-presence` (Online / Offline)', (t) => n(t.calls.presence)),
    row('API calls: `device-command-ack` (whole org)', (t) => n(t.calls.ack)),
    row('API calls: Slack slash commands (whole org)', (t) => n(t.calls.slack)),
    row('**Daily API Requests, total**', (t) => `**${n(t.apiCalls)}**`),
    row('Share of Enterprise, 1 licence (101,000)', (t) => `${p(t.apiPercent.enterprise)}, ${verdict(t.apiPercent.enterprise)}`),
    row('Share of Unlimited, 1 licence (105,000)', (t) => `${p(t.apiPercent.unlimited)}, ${verdict(t.apiPercent.unlimited)}`),
    row('Same events with no batching (one call each)', (t) => `${n(t.unbatched)} (${p(pct(t.unbatched, LIMITS.apiRequestsPerDay.enterprise))})`),
    row('API calls per 1,000 devices', (t) => (t.devices < 1000 ? '-' : n(t.apiCallsPer1000Devices))),
    row('First contact, once in a fleet\'s life', (t) => `${n(t.firstContactCalls)} call${t.firstContactCalls === 1 ? '' : 's'}`),
  ].join('\n');
}

function otherLimitsTable({ tiers }) {
  const head = ['| Per day, Prod settings | Allocation (1 licence) | 1 device | 10,000 devices | 1,000,000 devices |', '| --- | --- | ---: | ---: | ---: |'];
  const row = (label, limit, f) => `| ${label} | ${limit} | ${tiers.map(f).join(' | ')} |`;
  return [
    ...head,
    row('Platform events published (`Queue_Depth_Change__e`)', '250,000 an hour', (t) => n(t.platformEvents)),
    row('Platform event deliveries to the queue card (empApi, 1 tab)', '25,000 (Enterprise), 50,000 (Unlimited)', (t) => `${n(t.deliveries)} (${p(pct(t.deliveries, LIMITS.platformEventDeliveriesPerDay.enterprise))})`),
    row('Async Apex jobs (re-arm, queue relay)', '250,000', (t) => `${n(t.asyncApex)} (${p(pct(t.asyncApex, LIMITS.asyncApexPerDay))})`),
    row('Salesforce calls open at once (most)', '25 running 20 s or more', (t) => `${t.longRunningConcurrentMax}, each a second or two`),
    row(`Data storage at steady state (${ASSUMPTIONS.vitalsRetentionDays}-day window)`, '10 GB + 20 MB', (t) => `${gb(t.storageMB)} (${p(t.storagePercent)}${t.storagePercent > 100 ? ', **over**' : ''})`),
    row('Data Cloud credits a year if every reading were exported (Prod: off)', '250,000 free', (t) => `${n(t.dataCloudCreditsPerYear)}${t.dataCloudCreditsPerYear > LIMITS.dataCloudFreeCreditsPerYear ? ' (**over**)' : ''}`),
    row('Data Cloud credits a year for hourly rollups instead', '250,000 free', (t) => `${n(t.hourlyRollupCreditsPerYear)}${t.hourlyRollupCreditsPerYear > LIMITS.dataCloudFreeCreditsPerYear ? ' (**over**)' : ''}`),
  ].join('\n');
}

function stressTable({ tiers }) {
  const head = ['| Every device hot all day (arm demo, alert rule on) | 1 device | 10,000 devices | 1,000,000 devices |', '| --- | ---: | ---: | ---: |'];
  const row = (label, f) => `| ${label} | ${tiers.map(f).join(' | ')} |`;
  return [
    ...head,
    row('Records to `Patient_Vitals__c`', (t) => n(t.events.sync)),
    row('**Daily API Requests, total**', (t) => `**${n(t.apiCalls)}**`),
    row('Share of Enterprise, 1 licence', (t) => `${p(t.apiPercent.enterprise)}, ${verdict(t.apiPercent.enterprise)}`),
  ].join('\n');
}

function awsTable({ tiers }) {
  const head = ['| AWS a month (US East list prices) | 1 device | 10,000 devices | 1,000,000 devices |', '| --- | ---: | ---: | ---: |'];
  const row = (label, f) => `| ${label} | ${tiers.map(f).join(' | ')} |`;
  return [
    ...head,
    row('As built (Basic Ingest, SQS)', (t) => usd(t.awsMonthUSD)),
    row('With Kinesis for telemetry (SCALING.md lever 2)', (t) => usd(t.awsMonthWithKinesisUSD)),
    row('Per device', (t) => `$${(t.awsMonthUSD / t.devices).toFixed(t.devices === 1 ? 2 : 3)}`),
  ].join('\n');
}

async function markdown() {
  const typical = await model();
  const stress = await model({ profile: 'stress' });
  return {
    typical, stress,
    api: apiTable(typical),
    other: otherLimitsTable(typical),
    stressApi: stressTable(stress),
    aws: awsTable(typical),
  };
}

module.exports = { LIMITS, ASSUMPTIONS, AWS, TIERS, callsPerDay, queueSettings, measuredRecordsPerDevicePerDay, tier, model, markdown };

if (require.main === module) {
  (async () => {
    const devicesArg = process.argv.indexOf('--devices');
    if (devicesArg > 0) {
      const devices = Number(process.argv[devicesArg + 1]);
      const { tiers } = await model({ tiers: [devices] });
      console.log(JSON.stringify(tiers[0], null, 2));
      return;
    }
    const md = await markdown();
    console.log(`Measured: ${md.typical.measured.recordsPerDevicePerDay.toFixed(3)} records per device per day to Salesforce\n`);
    for (const key of ['api', 'other', 'stressApi', 'aws']) console.log(`${md[key]}\n`);
  })().catch((err) => { console.error(err); process.exitCode = 1; });
}
