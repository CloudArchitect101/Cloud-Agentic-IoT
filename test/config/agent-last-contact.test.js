'use strict';

// Dec 3: asked "When did CompanyInternalESP32 last send anything?" (use case
// scenarios 3 and 11), the Patient Care Agent read Data Cloud's temperature
// history and said "no readings for the last 7 days" about an online board.
// CompanyInternalESP32 is the internal ticket gauge: it has no sensor and
// never sends readings. "Last sent anything" is a question about contact,
// which AWS IoT's connect and disconnect events answer for every device.
// These checks keep that question on Get Latest Device Readings' Contact
// Summary, and keep the internal device's "no sensor" answer in the Apex.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.join(__dirname, '../..');
const metadata = path.join(root, 'force-app/main/default');
const read = (p) => fs.readFileSync(path.join(metadata, p), 'utf8');

const agent = read('aiAuthoringBundles/Patient_Care_Agent/Patient_Care_Agent.agent');
const readingsApex = read('classes/DeviceReadingsAgentAction.cls');
const historyApex = read('classes/DeviceHistoryAgentAction.cls');

function monitoringInstructions() {
  const start = agent.indexOf('subagent Patient_Device_Monitoring:');
  const end = agent.indexOf('\n        actions:', start);
  assert.ok(start >= 0 && end > start, 'the Device Monitoring subagent has instructions');
  return agent.slice(start, end);
}

test('a "last sent anything" question goes to Get Latest Device Readings, not the history', () => {
  const topic = monitoringInstructions();
  assert.match(topic, /When the user asks when a device last sent anything, last reported, was last seen, or whether it is online, call Get Latest Device Readings, not Get Device History/);
  assert.match(topic, /answer with its Contact Summary as written/);
  // The history rule must no longer claim "when it last reported".
  const historyRule = topic.slice(topic.indexOf('When the user asks about a device over time'));
  assert.doesNotMatch(historyRule.split('\n')[0], /when it last reported/);
});

test('an internal device is said to have no sensor, never to have stopped reporting', () => {
  const topic = monitoringInstructions();
  assert.match(topic, /If Device Role is Internal Device \(Sends Readings is false\), say plainly that it has no sensor and never sends readings/);
  assert.match(topic, /never call Get Device History for it/);
});

test('both action descriptions point "last seen" at Get Latest Device Readings', () => {
  for (const text of [agent, read('genAiFunctions/Get_Device_History/Get_Device_History.genAiFunction-meta.xml')]) {
    assert.match(text, /or for when a device last sent anything or was last seen: that is Get Latest Device Readings/);
  }
  for (const text of [agent, read('genAiFunctions/Get_Device_Readings/Get_Device_Readings.genAiFunction-meta.xml')]) {
    assert.match(text, /when it last sent anything or was last seen \(Contact Summary answers that for every device/);
  }
});

test('the agent declares the new contact outputs', () => {
  for (const name of ['deviceRole', 'sendsReadings', 'lastContactAt', 'lastContactAgeMinutes', 'contactSummary']) {
    assert.match(agent, new RegExp(`^ {16}"${name}":`, 'm'), `${name} is declared on Get_Device_Readings`);
    assert.match(readingsApex, new RegExp(`public \\w+ ${name};`), `${name} is an output of the Apex`);
  }
});

test('the Apex tells an internal device apart by its record type and spends nothing on it', () => {
  assert.match(readingsApex, /RecordType\.DeveloperName/);
  assert.match(readingsApex, /DeviceRoles\.INTERNAL_DEVICE/);
  assert.match(readingsApex, /internal device with no sensor, so it never sends temperature readings/);
  // No readings query and no /device-live callout before the internal branch returns.
  const branch = readingsApex.slice(readingsApex.indexOf('if (!res.sendsReadings) {'));
  const body = branch.slice(0, branch.indexOf('continue;'));
  assert.doesNotMatch(body, /latestReadings\(|describeLive\(/);

  assert.match(historyApex, /internal\.contains\(res\.deviceId\)/);
  assert.match(historyApex, /describeInternal\(res\);\n\s+continue;\n\s+\}\n\s+describe\(res\);/, 'an internal device never reaches the Data Cloud queries');
});

test('Online and Offline come from the connection AWS IoT reports', () => {
  assert.match(readingsApex, /DeviceConnectionService\.ONLINE/);
  assert.match(readingsApex, /DeviceConnectionService\.OFFLINE/);
  assert.match(readingsApex, /about 45 seconds/);
});

// Dec 3, after #126: "Has PatientExternalESP32 been running hot this week,
// or is today a one-off?" got "only today ... highest 32.3 C". The minutes
// at or above were all on Dec 2 (the Home card agreed), and 32.3 C was a
// reading below the 40 C level it had then. The Summary now names the days
// and the 24-hour window, and the agent may not turn either into "today".
test('history days are named by date, the 24 hours are not "today", and the highest reading is not an alert', () => {
  const topic = monitoringInstructions();
  assert.match(topic, /never say today unless one of those dates is today/);
  assert.match(topic, /the last 24 hours is a rolling window/);
  assert.match(topic, /call a reading elevated only through the minutes at or above, never from the highest reading/);
  const history = fs.readFileSync(path.join(metadata, 'classes/DeviceHistoryAgentAction.cls'), 'utf8');
  assert.match(history, /daysNamed\(res\.dailyLines\)/);
  assert.match(history, /a rolling window since/);
  assert.match(history, /highest reading of any kind/);
  assert.doesNotMatch(history, /newest hours are not in them yet/, 'that note blamed a lag for a reading below its level');
});
