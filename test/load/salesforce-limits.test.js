'use strict';

// Salesforce limits at 1, 10,000 and 1,000,000 devices, for a production org
// with one Salesforce licence. The model (salesforce-limits.js) measures the
// records each device sends with the real ingest and sync code, then turns
// them into API calls with the queue settings Prod deploys. These tests fail
// when a tier stops fitting, when a config change quietly removes the
// batching that makes it fit, or when docs/SALESFORCE-LIMITS.md no longer
// prints what the model works out.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { LIMITS, callsPerDay, queueSettings, model, markdown } = require('./salesforce-limits');

const DOC = fs.readFileSync(path.join(__dirname, '../../docs/SALESFORCE-LIMITS.md'), 'utf8');
const ENTERPRISE = LIMITS.apiRequestsPerDay.enterprise;

test('a one-licence Enterprise org allocates 101,000 API requests a day', () => {
  assert.equal(ENTERPRISE, 101_000);
  assert.equal(LIMITS.apiRequestsPerDay.unlimited, 105_000);
});

test('every tier fits the daily API allocation with room to spare, typical and hot all day', async () => {
  for (const profile of ['typical', 'stress']) {
    const { tiers } = await model({ profile });
    for (const t of tiers) {
      assert.ok(t.apiCalls < 0.8 * ENTERPRISE,
        `${profile}, ${t.devices} devices: ${t.apiCalls} calls is ${Math.round(t.apiPercent.enterprise)}% of ${ENTERPRISE}`);
    }
  }
});

test('batching is what makes a million fit: one call per event would be 47 times the allocation', async () => {
  const { tiers } = await model();
  const million = tiers.at(-1);
  assert.ok(million.unbatched > 40 * ENTERPRISE, `${million.unbatched} unbatched`);
  assert.ok(million.apiCalls < million.unbatched / 50, 'batched calls are a small fraction of the events');
});

test("Prod's queue settings keep each function's floor of quiet-queue calls small", () => {
  const { sync, presence } = queueSettings('Prod');
  // A quiet queue can cost one call per batching window per concurrent
  // poller. These ceilings keep that floor under a fifth of the allocation.
  assert.ok(sync.concurrency * (86_400 / sync.windowSeconds) <= 20_000, 'salesforce-sync floor');
  assert.ok(presence.concurrency * (86_400 / presence.windowSeconds) <= 5_000, 'device-presence floor');
  assert.ok(presence.batchSize >= 200, 'device-presence fills its 200-input calls');
});

test('callsPerDay: a quiet queue costs one call per event, a busy one batches 200 a call', () => {
  const settings = { batchSize: 1000, windowSeconds: 10, concurrency: 2 };
  assert.equal(callsPerDay(0, settings), 0);
  assert.ok(Math.abs(callsPerDay(5, settings) - 5.03) < 0.01, 'five events in a day: five calls');
  const busy = callsPerDay(10_000_000, settings);
  assert.ok(busy < 10_000_000 / 200 + 17_280 + 10_000 + 1, `${busy}`);
  assert.equal(callsPerDay(7, { batchSize: 10, windowSeconds: 0, concurrency: 2 }), 7, 'no window: one call each, at worst');
});

test('the other per-day limits stay inside a one-licence org at every tier, except storage at a million', async () => {
  const { tiers } = await model();
  for (const t of tiers) {
    assert.ok(t.asyncApex < 0.5 * LIMITS.asyncApexPerDay, `${t.devices}: async Apex ${t.asyncApex}`);
    assert.ok(t.peakEventsPerHour < LIMITS.platformEventsPublishedPerHour, `${t.devices}: platform events`);
    assert.ok(t.deliveries <= LIMITS.platformEventDeliveriesPerDay.enterprise, `${t.devices}: deliveries ${t.deliveries}`);
    assert.ok(t.longRunningConcurrentMax < LIMITS.longRunningConcurrent, `${t.devices}: concurrent calls`);
  }
  const [one, tenThousand, million] = tiers;
  assert.ok(one.storagePercent < 1 && tenThousand.storagePercent < 80, 'storage fits to 10,000');
  // The known gap the page names, with its fix: if this starts passing, the
  // page's storage row and recommendation need updating.
  assert.ok(million.storagePercent > 100, 'a million devices with a 90-day vitals window is over data storage');
});

test('docs/SALESFORCE-LIMITS.md prints exactly what the model works out', async () => {
  const md = await markdown();
  for (const key of ['api', 'other', 'stressApi', 'aws']) {
    assert.ok(DOC.includes(md[key]), `the ${key} table in docs/SALESFORCE-LIMITS.md is out of date; run npm run limits and paste it:\n${md[key]}`);
  }
  const perDevice = md.typical.measured.recordsPerDevicePerDay.toFixed(2);
  assert.ok(DOC.includes(`${perDevice} records`), `the page should quote ${perDevice} records per device per day`);
});
