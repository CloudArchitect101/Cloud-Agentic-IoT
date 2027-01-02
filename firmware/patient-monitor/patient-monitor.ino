/**
 * @file patient-monitor.ino
 * @brief The firmware of every board: patient monitors and ward indicators.
 *
 * Reads a DHT11 and drives a servo as a temperature alert: on a monitored
 * device the servo sweeps back and forth without stopping while its own DHT11
 * reads its alert temperature or more (40 C unless the fleet sets another,
 * such as 30 C for the arm demo), and stops once a reading is a degree below
 * it, decided on the board from every reading, with no Case involved. The sensor can sit wherever
 * the temperature matters: against a patient (the demo puts it under an arm),
 * in a fridge, in a room. On a ward's internal board such as a
 * nurse-station indicator, it turns while any Case waits in the queue, faster as
 * it fills (QUEUE_DEPTH, sent by CaseQueueMonitorService), and from its first
 * QUEUE_DEPTH on its own DHT11 no longer turns it. Which of these a
 * board is told depends on its Asset's record type in Salesforce, not on its
 * firmware, so one OTA build serves every board. A board without a DHT11, as
 * an internal one is, says so once and sends no readings.
 *
 * Everything else - NVS credentials, provisioning, WiFi, MQTT, and
 * over-the-air updates - comes from the shared CloudAgenticDevice library, so
 * this file contains only what the boards do.
 *
 * Build:
 *   arduino-cli compile --fqbn esp32:esp32:esp32doit-devkit-v1 \
 *     --libraries firmware/libraries firmware/patient-monitor
 */

#include <CloudAgenticDevice.h>
#include <DHT.h>
#include <ESP32Servo.h>
#include <Preferences.h>
#include "ServoSweep.h"
#include "ServoPulse.h"
#include "ServoDemand.h"
#include "SensorPresence.h"

// Raise this to ship a change. The pipeline publishes each version once and a
// board installs only a version it is not already running, so a change under
// the same number never reaches a board; the pull request checks fail it.
#define FIRMWARE_VERSION "1.1.0"

// Seconds between readings until the fleet sets its own. The fleet's value
// (scripts/ota.sh interval, or SET_TELEMETRY_INTERVAL through the device
// command API) is kept in NVS and wins over this from then on.
#define DEFAULT_TELEMETRY_SECONDS 30

// The sketch name MUST match this folder's name: it is sent in every OTA job
// document and checked by the device, so a job aimed at the wrong device type
// is refused rather than bricking the hardware. Every board in the field runs
// "patient-monitor", internal ones included, so it stays this name: a board
// refuses a build under any other.
CloudAgenticDevice device("patient-monitor", FIRMWARE_VERSION, DEFAULT_TELEMETRY_SECONDS);

#define DHT_PIN   4
#define SERVO_PIN 5
// Uncomment for a continuous-rotation servo (FS90R / SG90-360): it spins
// while the temperature is high instead of sweeping. A standard SG90 is positional
// (0-180) and physically cannot spin.
// #define CONTINUOUS_ROTATION_SERVO

DHT dht(DHT_PIN, DHT11);
// The servo's pulse, written by the sketch (ServoPulse.h): the ESP32Servo
// library's Servo class would keep it to 500-2500 us, too little for some
// SG90s to reach the full 180 degrees.
ESP32PWM motor;
#define SERVO_PWM_BITS 16
pm::SensorPresence sensor;

// The sketch keeps two things in NVS, the alert temperature the fleet set
// (SET_ALERT_TEMPERATURE) and the servo's pulse range (SET_SERVO_RANGE), so a
// board that restarts with no network still alerts at the fleet's level and
// turns as far as it was set to. The sensor is read again within seconds, and
// Salesforce sends the queue's depth every time the board connects.
pm::ServoDemand demand;
Preferences alertPrefs;
#define NVS_ALERT "alert"
float alertC = pm::DEFAULT_ALERT_C;
Preferences servoPrefs;
#define NVS_SERVO "servo"
int servoMinUs = pm::DEFAULT_SERVO_MIN_US;   // the pulse for 0 degrees
int servoMaxUs = pm::DEFAULT_SERVO_MAX_US;   // the pulse for 180 degrees

// How often the board reads its DHT11 for the motor, between the readings it
// stores. The DHT11 answers at most once a second.
#define ROOM_CHECK_MS 5000
uint32_t lastRoomCheck = 0;
pm::ServoSweep sweep;

// Puts the servo at an angle, 0 to 180, within the board's pulse range.
void writeAngle(int angle) {
  motor.write(pm::dutyForPulse(pm::pulseForAngle(angle, servoMinUs, servoMaxUs), SERVO_PWM_BITS));
}

// Where the servo rests: arm home on a positional servo, standing still on a
// continuous one.
void park() {
#ifdef CONTINUOUS_ROTATION_SERVO
  writeAngle(pm::CONTINUOUS_STOP);
#else
  writeAngle(0);
#endif
}

// Sets the servo going, faster or slower, or stops it, for what the
// temperature and the queue ask now.
void applyDemand() {
  uint32_t now = millis();
  if (demand.active()) {
    if (!sweep.active()) sweep.set(true, now);
    sweep.setPeriod(demand.sweepPeriodMs(), now);
  } else if (sweep.active()) {
    sweep.set(false, now);
  }
#ifdef CONTINUOUS_ROTATION_SERVO
  writeAngle(demand.continuousWrite());
#else
  if (!demand.active()) park();
#endif
}

// Just before an OTA download: the arm goes home and stays there, so the
// board restarts from rest, not mid-sweep. Nothing drives it again until the
// restart, and the new build starts parked anyway.
void quiesceForUpdate() {
  uint32_t now = millis();
  if (sweep.active()) sweep.set(false, now);
  park();
  Serial.println("OTA: motor parked for the update");
}

// A good reading of this board's DHT11: the motor turns from the alert
// temperature and stops a degree below it. Said only when it changes.
// An internal board, one sent QUEUE_DEPTH, ignores it.
void roomReading(float celsius) {
  bool hot = pm::nextHot(demand.roomHot(), celsius, alertC);
  if (!demand.setRoomHot(hot)) return;
  applyDemand();
  Serial.printf("temperature %.1fC (alert at %.1fC): %s\n", celsius, alertC, hot ? "high, motor turning"
                : demand.active() ? "normal, motor turning for the queue" : "normal, motor stopped");
}

// The alert temperature the fleet set, or the default before it set one. A
// stored value outside the range (an older build's, a bad write) is ignored.
void loadAlertTemperature() {
  alertPrefs.begin(NVS_ALERT, false);   // read-write creates the namespace, so no "not found" log
  float stored = alertPrefs.getFloat("celsius", NAN);
  alertPrefs.end();
  if (pm::validAlertTemperature(stored)) alertC = stored;
  Serial.printf("alert temperature: %.1fC\n", alertC);
}

// SET_ALERT_TEMPERATURE: from the fleet's job (scripts/ota.sh alert-temp),
// which reaches every board of the group, offline ones when they reconnect
// and new ones when they join. Kept in NVS, so it holds through restarts and
// with no network. Written only when it changes, to spare the flash.
bool setAlertTemperature(JsonDocument& doc) {
  float celsius = doc["celsius"] | NAN;
  if (!pm::validAlertTemperature(celsius)) {
    Serial.printf("alert temperature: refused, must be %.0f-%.0f C\n", pm::MIN_ALERT_C, pm::MAX_ALERT_C);
    return false;
  }
  if (celsius != alertC) {
    alertPrefs.begin(NVS_ALERT, false);
    alertPrefs.putFloat("celsius", celsius);
    alertPrefs.end();
    alertC = celsius;
  }
  Serial.printf("alert temperature: %.1fC\n", alertC);
  return true;
}

// The servo's pulse range the fleet or this board was set to, or the default
// before one was. A stored pair outside the range is ignored.
void loadServoRange() {
  servoPrefs.begin(NVS_SERVO, false);   // read-write creates the namespace, so no "not found" log
  int minUs = servoPrefs.getInt("minUs", -1);
  int maxUs = servoPrefs.getInt("maxUs", -1);
  servoPrefs.end();
  if (pm::validServoRange(minUs, maxUs)) {
    servoMinUs = minUs;
    servoMaxUs = maxUs;
  }
  Serial.printf("servo range: %d-%d us\n", servoMinUs, servoMaxUs);
}

// SET_SERVO_RANGE: the pulse for 0 and for 180 degrees, from
// scripts/ota.sh servo-range, for the whole fleet or one board. Widen it when
// the arm stops short of an end, narrow it when the servo buzzes at one.
// Kept in NVS, written only when it changes. The arm moves to the new
// angles at its next step, or now if it is resting.
bool setServoRange(JsonDocument& doc) {
  long minUs = doc["minUs"] | -1L;
  long maxUs = doc["maxUs"] | -1L;
  if (!pm::validServoRange(minUs, maxUs)) {
    Serial.printf("servo range: refused, must be %d-%d us and at least %d us wide\n",
                  pm::SERVO_LIMIT_MIN_US, pm::SERVO_LIMIT_MAX_US, pm::SERVO_MIN_SPAN_US);
    return false;
  }
  if (minUs != servoMinUs || maxUs != servoMaxUs) {
    servoPrefs.begin(NVS_SERVO, false);
    servoPrefs.putInt("minUs", (int)minUs);
    servoPrefs.putInt("maxUs", (int)maxUs);
    servoPrefs.end();
    servoMinUs = (int)minUs;
    servoMaxUs = (int)maxUs;
    if (!demand.active()) park();
  }
  Serial.printf("servo range: %d-%d us\n", servoMinUs, servoMaxUs);
  return true;
}

// QUEUE_DEPTH: how many Cases wait in the queue this board follows, and how
// fast to turn for them (0 stops it). The queue-depth API sends no commandId,
// so nothing answers it.
void setQueue(JsonDocument& doc) {
  long intensity = doc["intensity"] | 0L;
  long openCases = doc["openCaseCount"] | 0L;
  bool changed = demand.setQueue(intensity, openCases);
  if (changed) applyDemand();
  Serial.printf("queue: %d case(s), intensity %d%% -> %s\n", demand.openCases(), demand.queueIntensity(),
                demand.queueIntensity() > 0 ? "motor turning"
                : demand.active() ? "motor turning for the temperature" : "motor stopped");

  StaticJsonDocument<200> status;
  status["deviceId"]      = device.thingName();
  status["openCaseCount"] = demand.openCases();
  status["intensity"]     = demand.queueIntensity();
  device.publish("status", status);
}

// Called on every pass of loop(). Never waits: the angle comes from the clock.
void driveServo() {
#ifndef CONTINUOUS_ROTATION_SERVO
  int angle = sweep.next(millis());
  if (angle >= 0) writeAngle(angle);
#endif
}

// True once the command is carried out, false for an operation this sketch
// does not know: the library answers the command with that, done or refused.
bool onCommand(JsonDocument& doc) {
  const char* op = doc["operation"] | doc["command"] | "";
  // This is a temperature alert, not a dispenser: an operation it does not
  // know, such as DISPENSE_MEDICATION, is refused.
  if (strcmp(op, "CASE_ALERT") == 0) {
    // The motor follows the sensor, not the Cases. Answered as done, so a
    // command sent through the device API is not shown as failed.
    Serial.println("case alert: ignored, the motor follows the sensor's temperature");
    return true;
  }
  if (strcmp(op, "QUEUE_DEPTH") == 0) {
    setQueue(doc);
    return true;
  }
  if (strcmp(op, "SET_ALERT_TEMPERATURE") == 0) return setAlertTemperature(doc);
  if (strcmp(op, "SET_SERVO_RANGE") == 0) return setServoRange(doc);
  return false;
}

// What to say about one stored reading's sensor read. Live reads say nothing.
void reportSensor(bool ok) {
  switch (sensor.report(ok)) {
    case pm::SensorPresence::FAILED:
      Serial.println("DHT read failed");
      break;
    case pm::SensorPresence::NONE:
      Serial.println("DHT11: no sensor answers, so this board sends no readings (normal on a ward board)");
      break;
    case pm::SensorPresence::STOPPED:
      Serial.println("DHT11: stopped answering, no readings until it does");
      break;
    case pm::SensorPresence::BACK:
      Serial.println("DHT11: answering again, readings on");
      break;
    default:
      break;
  }
}

void setup() {
  Serial.begin(115200);
  delay(1000);
  dht.begin();
  loadServoRange();
  motor.attachPin(SERVO_PIN, pm::SERVO_FRAME_HZ, SERVO_PWM_BITS);
  park();
  loadAlertTemperature();

  device.onCommand(onCommand);
  device.onUpdateStarting(quiesceForUpdate);
  if (!device.begin()) return;   // provisioning mode; begin() reboots on success
}

void loop() {
  device.loop();
  driveServo();
  // Two schedules: the stored reading every telemetry interval, and while a
  // card is open in Salesforce a live one every few seconds (the library
  // keeps both). Ask both on every pass; either can fall due alone.
  bool store = device.telemetryDue();
  bool live  = device.liveDue();
  // And a third, for the motor alone: the sensor every few seconds, so it
  // starts and stops within seconds of the alert temperature, not at the next
  // stored reading.
  bool room = !sensor.missing() && millis() - lastRoomCheck >= ROOM_CHECK_MS;
  if (!store && !live && !room) return;

  // One read serves both. Live mode's default of 2 s is as fast as it helps to
  // go: asked again sooner, the DHT library returns the reading it already has.
  // With no sensor there, only a stored reading tries again, to notice one
  // being plugged in; live readings just say so.
  bool ok = false;
  float h = NAN, t = NAN;
  if (store || !sensor.missing()) {
    h = dht.readHumidity();
    t = dht.readTemperature();
    ok = !isnan(h) && !isnan(t);
    lastRoomCheck = millis();
    // A failed read changes nothing: the motor keeps doing what the last
    // good reading said.
    if (ok) roomReading(t);
  }
  if (!store && !live) return;

  StaticJsonDocument<384> doc;   // room for alertC and what publishLive() adds
  doc["deviceId"] = device.thingName();
  if (ok) {
    doc["temperature"] = t;
    doc["humidity"]    = h;
  }
  // The level this board alerts at. It rides on the reading it already sends,
  // so AWS judges each reading by the same number the board does, and the
  // record and the live card show it, with no extra message or API call.
  doc["alertC"] = alertC;

  if (store) {
    // Said on stored readings only: every 2 s it would bury the console.
    reportSensor(ok);
    // A sensor that stopped answering cannot say the temperature is still high.
    if (sensor.missing() && demand.setRoomHot(false)) {
      applyDemand();
      Serial.println("temperature: no sensor, motor stopped");
    }
    if (ok) {
      device.publishTelemetry(doc);
      Serial.printf("telemetry: %.1fC %.0f%%\n", t, h);
    }
  }
  if (live) {
    // The card then says the board is up but its sensor is not reading,
    // rather than going quiet as if the board were offline.
    if (!ok) doc["sensorError"] = sensor.missing() ? "no sensor" : "DHT read failed";
    device.publishLive(doc);   // after publishTelemetry: it adds to doc
  }
}
