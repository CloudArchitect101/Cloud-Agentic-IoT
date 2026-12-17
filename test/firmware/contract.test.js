'use strict';

// The firmware, the IoT rule, the device policy and the scripts each name the
// same few things: the rule readings go to, the topic it reads, the interval
// range a board accepts. Nothing at run time would say they drifted apart: a
// board publishing to a rule that does not exist loses every reading in
// silence, and one publishing where its policy does not allow is disconnected.
// So the build checks they agree.

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { loadWithFakes, fakeAwsSdk, fakeSsm } = require('../helpers/fakes');

const root = path.join(__dirname, '../..');
const read = (file) => fs.readFileSync(path.join(root, file), 'utf8');

const header = read('firmware/libraries/CloudAgenticDevice/src/CloudAgenticDevice.h');
const timing = read('firmware/libraries/CloudAgenticDevice/src/DeviceTiming.h');
const vitalsTemplate = read('lambda/patient-vitals/cloudformation.yaml');
const relayTemplate = read('lambda/queue-relay/cloudformation.yaml');
const ota = read('scripts/ota.sh');

const rule = header.match(/#define TELEMETRY_RULE "([^"]+)"/)[1];

test('readings go to a rule that exists', () => {
  assert.equal(vitalsTemplate.match(/RuleName: (\S+)/)[1], rule);
});

test('the device policy lets each board publish readings through Basic Ingest, as itself only', () => {
  assert.ok(
    relayTemplate.includes(`topic/$aws/rules/${rule}/device/\${!iot:Connection.Thing.ThingName}/telemetry`),
    'device policy must allow $aws/rules/<rule>/device/<own thing>/telemetry',
  );
});

test('the rule reads the thing name from the topic in a way Basic Ingest keeps', () => {
  // AWS hides the $aws/rules/<rule> prefix from topic(), so topic(2) is the
  // Thing name for firmware on either path, and FROM still matches boards
  // that publish to device/<thing>/telemetry directly (older firmware).
  const sql = vitalsTemplate.match(/Sql: "([^"]+)"/)[1];
  assert.match(sql, /topic\(2\) AS thingName/);
  assert.match(sql, /FROM 'device\/\+\/telemetry'/);
});

test('the firmware publishes readings on the Basic Ingest topic', () => {
  const library = read('firmware/libraries/CloudAgenticDevice/src/CloudAgenticDevice.cpp');
  assert.match(library, /"\$aws\/rules\/" TELEMETRY_RULE "\/device\/" \+ _thingName \+ "\/telemetry"/);
  assert.match(read('firmware/patient-monitor/patient-monitor.ino'), /device\.publishTelemetry\(/);
});

test('ota.sh interval offers exactly the range the firmware accepts', () => {
  const bound = (text, pattern) => Number(text.match(pattern)[1]);
  assert.equal(bound(ota, /^MIN_TELEMETRY_SECONDS=(\d+)$/m), bound(timing, /MIN_TELEMETRY_SECONDS = (\d+);/));
  assert.equal(bound(ota, /^MAX_TELEMETRY_SECONDS=(\d+)$/m), bound(timing, /MAX_TELEMETRY_SECONDS = (\d+);/));
});

test('each environment sets an interval the firmware accepts', () => {
  const min = Number(timing.match(/MIN_TELEMETRY_SECONDS = (\d+);/)[1]);
  const max = Number(timing.match(/MAX_TELEMETRY_SECONDS = (\d+);/)[1]);
  for (const env of ['Dev', 'Prod']) {
    const config = JSON.parse(read(`config/${env}.json`));
    for (const [sketch, settings] of Object.entries(config.devices || {})) {
      assert.ok(fs.existsSync(path.join(root, 'firmware', sketch, `${sketch}.ino`)), `${env}: no sketch named ${sketch}`);
      const seconds = settings.telemetrySeconds;
      assert.ok(Number.isInteger(seconds) && seconds >= min && seconds <= max, `${env}: ${sketch} telemetrySeconds ${seconds}`);
    }
  }
});

// Live mode. The board, the device-live API, its template and each
// environment's config all hold the live interval and window limits. A value
// the board refuses only prints "live: refused" on its serial console, and the
// card waits for readings that never come.
const liveLambda = read('lambda/device-live/index.js');
const presenceLambda = read('lambda/device-presence/index.js');
const timingBound = (name) => Number(timing.match(new RegExp(`const uint32_t ${name} = (\\d+);`))[1]);
const parameter = (template, name) => {
  const block = template.match(new RegExp(`\\n  ${name}:\\n((?: {4}.*\\n)+)`))[1];
  const number = (key) => Number(block.match(new RegExp(`${key}: (\\d+)`))[1]);
  return { min: number('MinValue'), max: number('MaxValue'), byDefault: number('Default') };
};

test('live mode: the API, its template and each environment stay inside what the board accepts', () => {
  const minSeconds = timingBound('MIN_LIVE_SECONDS');
  const maxSeconds = timingBound('MAX_LIVE_SECONDS');
  const maxMinutes = timingBound('MAX_LIVE_MINUTES');
  assert.equal(Number(liveLambda.match(/const MAX_LIVE_SECONDS = (\d+);/)[1]), maxSeconds);
  assert.equal(Number(liveLambda.match(/const MAX_LIVE_MINUTES = (\d+);/)[1]), maxMinutes);

  const seconds = parameter(relayTemplate, 'LiveReadingSeconds');
  const minutes = parameter(relayTemplate, 'LiveMinutes');
  assert.ok(seconds.min >= minSeconds && seconds.max <= maxSeconds, `LiveReadingSeconds ${seconds.min}-${seconds.max}`);
  // 0 minutes means "off" to the board, so the API must never send it.
  assert.ok(minutes.min >= 1 && minutes.max <= maxMinutes, `LiveMinutes ${minutes.min}-${minutes.max}`);

  for (const env of ['Dev', 'Prod']) {
    const relay = JSON.parse(read(`config/${env}.json`)).stacks['queue-relay'];
    for (const [name, bounds] of [['LiveReadingSeconds', seconds], ['LiveMinutes', minutes]]) {
      const value = relay[name] === undefined ? bounds.byDefault : relay[name];
      assert.ok(Number.isInteger(value) && value >= bounds.min && value <= bounds.max, `${env}: ${name} ${value}`);
    }
  }
});

test('live readings go where the device policy lets the board publish and the card listens', () => {
  const library = read('firmware/libraries/CloudAgenticDevice/src/CloudAgenticDevice.cpp');
  assert.match(library, /publishTo\("device\/" \+ _thingName \+ "\/live", doc\)/);
  assert.ok(relayTemplate.includes('topic/device/${!iot:Connection.Thing.ThingName}/live'),
    'device policy must allow device/<own thing>/live');
  assert.ok(liveLambda.includes('topic: `device/${thingName}/live`'), 'the card must be told the same topic');
  // The LIVE command the API sends is the one the library listens for.
  assert.match(library, /strcmp\(doc\["operation"\] \| "", "LIVE"\) == 0/);
  assert.match(liveLambda, /operation: 'LIVE'/);
});

test('presence leaves out the browsers that watch live readings', () => {
  // A viewer connects to AWS IoT too. Counted as a board, it would turn the
  // Asset Online whenever someone opened the card.
  const rule = vitalsTemplate.match(/RuleName: cloud_agentic_iot_device_presence\n[\s\S]*?Sql: "([^"]+)"/);
  assert.ok(rule, 'patient-vitals template must declare the cloud_agentic_iot_device_presence rule');
  assert.match(rule[1], /WHERE NOT startswith\(clientId, 'live-'\)/);
  assert.match(liveLambda, /return `live-\$\{/);
  assert.match(presenceLambda, /clientId\.startsWith\('live-'\)/);
});

// Device commands. A command from Salesforce carries its
// record's Id as commandId, and the board answers it on device/<thing>/ack;
// the record shows Acked or Failed only once that answer reaches it. Nothing
// at run time says the pieces drifted apart: an answer the device policy does
// not allow disconnects the board, one no rule reads is lost, and a commandId
// one side takes and another drops leaves its record Sent for good.
const commands = read('firmware/libraries/CloudAgenticDevice/src/DeviceCommands.h');

// The resources of the device policy's Publish statement, comments and all.
function devicePublishList() {
  const policy = relayTemplate.match(/\n  DevicePolicy:\n((?: {4,}.*\n|\s*\n)+)/);
  assert.ok(policy, 'queue-relay template must declare DevicePolicy');
  const publish = policy[1].match(/Action: iot:Publish\n +Resource:\n((?: {14,}.*\n)+)/);
  assert.ok(publish, 'DevicePolicy must have a statement for iot:Publish');
  return publish[1];
}

// What a Lambda exports as COMMAND_ID, the RegExp a commandId must match there.
function commandIdRule(file) {
  assert.ok(fs.existsSync(path.join(root, file)), `${file} does not exist`);
  const exported = loadWithFakes(path.join(root, file), {
    '@aws-sdk/client-iot-data-plane': fakeAwsSdk('IoTDataPlaneClient', ['PublishCommand']).sdk,
    '@aws-sdk/client-ssm': fakeSsm().sdk,
    jsonwebtoken: { sign: () => 'signed-assertion' },
  });
  assert.ok(exported.COMMAND_ID instanceof RegExp, `${file} must export COMMAND_ID, the RegExp a commandId must match`);
  // Without g or y, test() keeps no state from one call to the next.
  return new RegExp(exported.COMMAND_ID.source, exported.COMMAND_ID.flags.replace(/[gy]/g, ''));
}

test('answers go where the device policy lets each board publish, as itself only', () => {
  const library = read('firmware/libraries/CloudAgenticDevice/src/CloudAgenticDevice.cpp');
  assert.match(library, /publishTo\("device\/" \+ _thingName \+ "\/ack", answer\)/);
  assert.ok(devicePublishList().includes('topic/device/${!iot:Connection.Thing.ThingName}/ack'),
    'device policy must allow publishing to device/<own thing>/ack');
});

test('the answer rule reads every answer, and every field the board puts in one', () => {
  const rule = vitalsTemplate.match(/RuleName: cloud_agentic_iot_device_command_ack\n[\s\S]*?Sql: "([^"]+)"/);
  assert.ok(rule, 'patient-vitals template must declare the cloud_agentic_iot_device_command_ack rule');
  const sql = rule[1];
  assert.match(sql, /FROM 'device\/\+\/ack'$/);
  assert.match(sql, /topic\(2\) AS thingName/);

  // A field the board sends that the rule does not select never reaches
  // Salesforce, and one the rule selects that the board never sends is
  // always empty. Neither says so, so the two lists must be the same.
  const selected = sql.match(/^SELECT (.+) FROM /)[1].split(',').map((field) => field.trim())
    .filter((field) => /^\w+$/.test(field));
  const library = read('firmware/libraries/CloudAgenticDevice/src/CloudAgenticDevice.cpp');
  const sent = [...new Set([...library.matchAll(/answer\["(\w+)"\]/g)].map((match) => match[1]))];
  assert.deepEqual(sent.sort(), selected.sort());
  assert.deepEqual(selected.sort(), ['commandId', 'detail', 'operation', 'outcome']);
});

test('a commandId the board answers is one both command Lambdas take, and no other', () => {
  const maxLength = Number(commands.match(/const size_t MAX_COMMAND_ID_LENGTH = (\d+);/)[1]);
  const characters = commands.match(/const char COMMAND_ID_CHARACTERS\[\] =\s*"([^"]+)";/)[1];
  for (const file of ['lambda/device-command/index.js', 'lambda/device-command-ack/index.js']) {
    const rule = commandIdRule(file);
    for (let code = 1; code < 0x180; code++) {
      const character = String.fromCharCode(code);
      assert.equal(rule.test(character), characters.includes(character),
        `${file}: COMMAND_ID and DeviceCommands.h disagree on ${JSON.stringify(character)}`);
    }
    assert.ok(rule.test('a'.repeat(maxLength)), `${file}: COMMAND_ID must take ${maxLength} characters, as the board does`);
    assert.ok(!rule.test('a'.repeat(maxLength + 1)), `${file}: COMMAND_ID must refuse ${maxLength + 1} characters, as the board does`);
    assert.ok(!rule.test(''), `${file}: COMMAND_ID must refuse an empty commandId`);
    assert.ok(!rule.test('a0Bbm00000AbCdEFGH/x') && !rule.test('a0Bbm00000AbCdEFGH\n'),
      `${file}: COMMAND_ID must match the whole commandId, not part of it`);
    // What Salesforce sends: a Device Command record's 18-character Id.
    assert.ok(rule.test('a0Bbm00000AbCdEFGH'), `${file}: COMMAND_ID must take a Salesforce record Id`);
  }
});

// No case alert: Salesforce never sends one, and the board answers it as
// done and ignores it, so a command sent through the device API is Acked,
// not Failed.
test('CASE_ALERT is never sent by Salesforce and acknowledged by the patient monitor', () => {
  const sketch = read('firmware/patient-monitor/patient-monitor.ino');
  const sendJob = read('force-app/main/default/classes/DeviceCommandSendJob.cls');
  const picklist = read('force-app/main/default/objects/Device_Command__c/fields/Command__c.field-meta.xml');
  const destructive = read('manifest/destructiveChangesPost.xml');

  assert.ok(!fs.existsSync(path.join(root, 'force-app/main/default/classes/CaseAlertService.cls')));
  assert.match(destructive, /<members>CaseAlertService<\/members>/);
  assert.match(destructive, /<members>CaseAlertServiceTest<\/members>/);
  assert.match(picklist, /<fullName>CASE_ALERT<\/fullName><default>false<\/default><isActive>false<\/isActive>/);
  assert.doesNotMatch(sendJob, /Case_Alert_On__c|CASE_ALERT/);

  const caseAlert = sketch.match(/strcmp\(op, "CASE_ALERT"\) == 0\) \{([\s\S]*?)\n  \}/);
  assert.ok(caseAlert, 'the patient monitor still answers CASE_ALERT');
  assert.match(caseAlert[1], /return true;/);
});

test('the patient monitor turns its motor from its own reading at its alert temperature, not from Cases', () => {
  const sketch = read('firmware/patient-monitor/patient-monitor.ino');
  const demand = read('firmware/patient-monitor/ServoDemand.h');
  assert.match(demand, /if \(celsius >= alertC\) return true;/);
  assert.match(demand, /if \(celsius < alertC - ALERT_MARGIN_C\) return false;/);
  assert.match(sketch, /pm::nextHot\(demand\.roomHot\(\), celsius, alertC\)/);
  assert.match(sketch, /if \(ok\) roomReading\(t\);/);
  assert.doesNotMatch(sketch, /setCaseAlert/);
});

// One alert temperature, three places that must agree: the firmware (its
// default and the range it accepts), AWS (the default for a reading without a
// level, the range it trusts, the re-arm margin) and scripts/ota.sh (the range
// it lets through). A board and AWS that disagreed would turn the motor with
// no Case, or open a Case while the motor stands still.
test('the board and AWS share one default alert temperature, one range and one margin', () => {
  const demand = read('firmware/patient-monitor/ServoDemand.h');
  const number = (text, pattern) => Number(text.match(pattern)[1]);
  const firmware = {
    default: number(demand, /const float DEFAULT_ALERT_C = (\d+(?:\.\d+)?)f;/),
    min: number(demand, /const float MIN_ALERT_C = (\d+(?:\.\d+)?)f;/),
    max: number(demand, /const float MAX_ALERT_C = (\d+(?:\.\d+)?)f;/),
    margin: number(demand, /const float ALERT_MARGIN_C = (\d+(?:\.\d+)?)f;/),
  };
  const shared = require('../../lambda/shared/vitals');
  assert.equal(shared.ALERT_TEMPERATURE_MIN_C, firmware.min);
  assert.equal(shared.ALERT_TEMPERATURE_MAX_C, firmware.max);
  assert.equal(shared.ALERT_REARM_MARGIN_C, firmware.margin);
  assert.equal(number(ota, /^MIN_ALERT_C=(\d+)$/m), firmware.min);
  assert.equal(number(ota, /^MAX_ALERT_C=(\d+)$/m), firmware.max);
  for (const env of ['Dev', 'Prod']) {
    const { stacks } = JSON.parse(read(`config/${env}.json`));
    assert.equal(stacks['patient-vitals'].RoomTempAlertCelsius, firmware.default, `${env}: a new board starts where AWS's default is`);
  }
  for (const stack of ['patient-vitals', 'mcp-server']) {
    const template = read(`lambda/${stack}/cloudformation.yaml`);
    const block = template.match(/^ {2}RoomTempAlertCelsius:\n((?: {4}.*\n)+)/m)[1];
    assert.match(block, new RegExp(`Default: ${firmware.default}\\n`), stack);
    assert.match(block, new RegExp(`MinValue: ${firmware.min}\\n`), stack);
    assert.match(block, new RegExp(`MaxValue: ${firmware.max}\\n`), stack);
  }
});

// The level reaches AWS on the reading the board sends anyway, and the fleet
// sets it with one job the library hands to the sketch.
test('SET_ALERT_TEMPERATURE: ota.sh sends it as a fleet job, the library gives it to the sketch, the sketch keeps it and reports it', () => {
  const sketch = read('firmware/patient-monitor/patient-monitor.ino');
  const library = read('firmware/libraries/CloudAgenticDevice/src/CloudAgenticDevice.cpp');
  assert.match(ota, /\{operation: "SET_ALERT_TEMPERATURE", celsius: \$celsius\}/);
  assert.match(ota, /--target-selection CONTINUOUS/);
  assert.match(ota, /thinggroup\/\$group/);
  assert.match(library, /if \(\*jobOperation && strcmp\(jobOperation, "ota"\) != 0\) \{\n\s+handleSketchJob/);
  assert.match(library, /_commandHandler && _commandHandler\(doc\)/);
  assert.match(sketch, /strcmp\(op, "SET_ALERT_TEMPERATURE"\) == 0\) return setAlertTemperature\(doc\);/);
  assert.match(sketch, /doc\["celsius"\]/);
  assert.match(sketch, /alertPrefs\.putFloat\("celsius", celsius\)/);
  assert.match(sketch, /loadAlertTemperature\(\);/);
  assert.match(sketch, /doc\["alertC"\] = alertC;/);
  assert.match(read('lambda/patient-vitals/index.js'), /alertTemperature: alertTemperatureOrNull\(data\.alertC\)/);
  // Not an agent or device-API command: the fleet's level is set for the
  // whole fleet, from a reviewed config or a person, never one board at a time.
  assert.doesNotMatch(read('lambda/shared/guardrails.js'), /SET_ALERT_TEMPERATURE/);
});

// One firmware for every board. The queue relay sends QUEUE_DEPTH to
// every Internal Device board, and those boards run the patient-monitor
// build: a field one side spells differently leaves the nurse station still.
test('QUEUE_DEPTH and its fields are the same in the queue relay and the patient monitor', () => {
  const sketch = read('firmware/patient-monitor/patient-monitor.ino');
  const lambda = read('lambda/queue-relay/index.js');
  assert.match(lambda, /operation: 'QUEUE_DEPTH'/);
  assert.match(lambda, /openCaseCount: openCaseCount \?\? 0/);
  assert.match(lambda, /intensity: Math\.max\(0, Math\.min\(100, intensity\)\)/);
  assert.match(sketch, /strcmp\(op, "QUEUE_DEPTH"\) == 0/);
  assert.match(sketch, /doc\["intensity"\]/);
  assert.match(sketch, /doc\["openCaseCount"\]/);
  // The board answers on status, which its policy allows.
  assert.match(sketch, /device\.publish\("status", status\)/);
  assert.ok(relayTemplate.includes('topic/device/${!iot:Connection.Thing.ThingName}/status'));
});

// Boards refuse an OTA build named for another device type, and every board
// in the field runs "patient-monitor". The unified build must keep that name,
// and the internal boards' group must sit where the patient-monitor releases go.
test('every board, internal ones included, is reached by the patient-monitor build', () => {
  const sketch = read('firmware/patient-monitor/patient-monitor.ino');
  assert.match(sketch, /CloudAgenticDevice device\("patient-monitor", FIRMWARE_VERSION/);

  const otaTemplate = read('infra/ota/cloudformation.yaml');
  const internal = otaTemplate.match(/ThingGroupName: internal-devices\n\s+ParentGroupName: !Ref (\w+)/);
  assert.ok(internal, 'infra/ota declares internal-devices with a parent group');
  assert.match(otaTemplate, new RegExp(`  ${internal[1]}:\\n\\s+Type: AWS::IoT::ThingGroup\\n\\s+Properties:\\n\\s+ThingGroupName: fleet-patient-monitor\\n`));
  assert.match(ota, /INTERNAL_GROUP=internal-devices/);

  const settings = read('force-app/main/default/customMetadata/Device_Platform_Setting.Default.md-meta.xml');
  assert.match(settings, /<field>Internal_Thing_Group__c<\/field>\s*<value xsi:type="xsd:string">internal-devices<\/value>/);
  for (const recordType of ['Internal_Device', 'Patient_Device']) {
    assert.ok(fs.existsSync(path.join(root, `force-app/main/default/objects/Asset/recordTypes/${recordType}.recordType-meta.xml`)), recordType);
    assert.match(read('force-app/main/default/classes/DeviceRoles.cls'), new RegExp(`= '${recordType}';`));
  }
});

// A board that was offline while two releases went out gets the older job
// first. The firmware must ask OtaVersion.h before it downloads anything, and
// the script's job ids must be the ones it cancels by prefix.
test('a board checks for a stale release before it downloads', () => {
  const device = read('firmware/libraries/CloudAgenticDevice/src/CloudAgenticDevice.cpp');
  const handler = device.slice(device.indexOf('void CloudAgenticDevice::handleJobDocument'));
  const skip = handler.indexOf('cad::isOlderRelease(ver.c_str(), _version)');
  const apply = handler.indexOf('applyFirmware(jobId, url);');
  assert.ok(skip > 0, 'handleJobDocument must call cad::isOlderRelease');
  assert.ok(skip < apply, 'the stale-release check must come before applyFirmware');
  assert.match(handler.slice(skip, apply), /reportJobStatus\(jobId, "SUCCEEDED", "skipped, already on "/);
});

test('release and promote cancel the job ids they create, and nothing else', () => {
  assert.match(ota, /job_id="ota-\$sketch-\$\{version\/\/\.\/-\}-\$\(date \+%s\)"/);
  assert.match(ota, /cancel_superseded "\$group" "ota-\$sketch-" "\$job_id"/);
  assert.match(ota, /job_id="ota-fleet-\$sketch-\$\{version\/\/\.\/-\}-\$\(date \+%s\)"/);
  assert.match(ota, /cancel_superseded "fleet-\$sketch" "ota-fleet-\$sketch-" "\$job_id"/);
});

// How far the servos turn: one pulse range in the firmware and in
// scripts/ota.sh, which sends it as a job the library hands to the sketch.
test('SET_SERVO_RANGE: ota.sh and the board accept the same range, and the sketch keeps it and drives the servo with it', () => {
  const pulse = read('firmware/patient-monitor/ServoPulse.h');
  const sketch = read('firmware/patient-monitor/patient-monitor.ino');
  const number = (text, pattern) => Number(text.match(pattern)[1]);
  for (const name of ['SERVO_LIMIT_MIN_US', 'SERVO_LIMIT_MAX_US', 'SERVO_MIN_SPAN_US', 'DEFAULT_SERVO_MIN_US', 'DEFAULT_SERVO_MAX_US']) {
    assert.equal(number(ota, new RegExp(`^${name}=(\\d+)$`, 'm')), number(pulse, new RegExp(`const int ${name} = (\\d+);`)), name);
  }
  assert.match(ota, /\{operation: "SET_SERVO_RANGE", minUs: \$minUs, maxUs: \$maxUs\}/);
  assert.match(ota, /servo-range\) cmd_servo_range "\$env" "\$@" ;;/);
  assert.match(sketch, /strcmp\(op, "SET_SERVO_RANGE"\) == 0\) return setServoRange\(doc\);/);
  assert.match(sketch, /pm::validServoRange\(minUs, maxUs\)/);
  assert.match(sketch, /servoPrefs\.putInt\("minUs", \(int\)minUs\)/);
  assert.match(sketch, /loadServoRange\(\);\n\s+motor\.attachPin\(SERVO_PIN, pm::SERVO_FRAME_HZ, SERVO_PWM_BITS\);\n\s+park\(\);/);
  // Every write goes through the range: no angle written straight to the motor.
  assert.match(sketch, /motor\.write\(pm::dutyForPulse\(pm::pulseForAngle\(angle, servoMinUs, servoMaxUs\), SERVO_PWM_BITS\)\);/);
  assert.equal((sketch.match(/motor\.write\(/g) || []).length, 1);
  assert.doesNotMatch(sketch, /^Servo motor;/m);
  // Not an agent or device-API command: set by a person, for the fleet or one board.
  assert.doesNotMatch(read('lambda/shared/guardrails.js'), /SET_SERVO_RANGE/);
});

// Keeping a build that came over the air (OtaHealth.h). The Arduino core's
// own verifyRollbackLater() is a weak C function: a C++ definition would
// compile, link, and replace nothing, leaving every build marked valid at
// boot. And the deadline a new build has must end well before AWS times the
// job out, or the job would say TIMED_OUT instead of which build stayed.
test('a new OTA build is kept only once it works, inside every job timeout', () => {
  const library = read('firmware/libraries/CloudAgenticDevice/src/CloudAgenticDevice.cpp');
  const health = read('firmware/libraries/CloudAgenticDevice/src/OtaHealth.h');
  assert.match(library, /^extern "C" bool verifyRollbackLater\(\) \{ return true; \}$/m);
  assert.match(library, /esp_ota_mark_app_valid_cancel_rollback\(\)/);
  assert.match(library, /esp_ota_mark_app_invalid_rollback_and_reboot\(\)/);
  // Kept first, SUCCEEDED second.
  const keep = library.slice(library.indexOf('void CloudAgenticDevice::keepBuild()'));
  assert.ok(keep.indexOf('esp_ota_mark_app_valid_cancel_rollback') < keep.indexOf('"SUCCEEDED"'));
  // The build before reads a job left at "verifying" as a restart that did not stay.
  assert.match(library, /strcmp\(lastDetail, "verifying"\) == 0/);
  // No OTA and no RESTART while on probation.
  assert.match(library, /if \(_health\.verifying\(\)\) \{\n\s+\/\/ ESP-IDF refuses/);
  assert.match(library, /"new firmware still verifying, try again in 10 minutes"/);

  const deadlineMs = Number(health.match(/OTA_VERIFY_DEADLINE_MS = (\d+);/)[1]);
  for (const env of ['Dev', 'Prod']) {
    const config = JSON.parse(read(`config/${env}.json`));
    for (const [ring, settings] of Object.entries(config.ota)) {
      const minutes = settings && settings.timeout && settings.timeout.inProgressTimeoutInMinutes;
      if (minutes === undefined) continue;
      // Half the timeout at most: the download and the restart come first.
      assert.ok(deadlineMs <= minutes * 60000 / 2,
        `${env} ota.${ring}: a ${minutes}-minute job timeout leaves too little room for a ${deadlineMs / 60000}-minute verification`);
    }
  }
});

// A board quiets down before an OTA download: the sketch parks its motor and
// live mode ends, so it restarts from rest (OtaHealth.h, applyFirmware()).
test('an OTA download starts only after the sketch has quieted the board', () => {
  const library = read('firmware/libraries/CloudAgenticDevice/src/CloudAgenticDevice.cpp');
  const sketch = read('firmware/patient-monitor/patient-monitor.ino');
  const apply = library.slice(library.indexOf('void CloudAgenticDevice::applyFirmware('));
  assert.ok(apply.indexOf('_updateStartingHandler()') > 0);
  assert.ok(apply.indexOf('_updateStartingHandler()') < apply.indexOf('http.GET()'));
  assert.match(sketch, /device\.onUpdateStarting\(quiesceForUpdate\);/);
  assert.match(sketch, /void quiesceForUpdate\(\) \{[^}]*park\(\);/);
});
