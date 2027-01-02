#pragma once
/**
 * OtaHealth - when a new build has shown it works, so the board can keep it.
 *
 * The ESP32 bootloader can go back to the previous build: a build written by
 * OTA starts as "pending verify", and a board that restarts before the build
 * marks itself valid comes back on the build before it. The Arduino core
 * marks every build valid the moment it starts, which leaves only a build
 * that cannot start at all to roll back. One that starts and then crashes,
 * hangs, or cannot reach AWS would stay on the board.
 *
 * So this library defers that (verifyRollbackLater() returns true) and keeps
 * the build only once it has done what the next update needs:
 *
 *   1. it is connected to AWS IoT (MQTT over TLS with this build's code),
 *   2. AWS IoT Jobs answered it, so it can hear the next OTA job,
 *   3. it stayed connected for OTA_STABLE_MS, five minutes, the sketch's
 *      loop() running: long enough for the states a build reaches only
 *      after a while (a DHCP renewal, a reconnect, a full sweep, a live
 *      window) to come round, not just the first pass of loop(),
 *   4. the sketch's stored-reading schedule came due readingsNeeded() times
 *      in that time, so the sensor path ran over and over.
 *
 * There is no glory in racing to SUCCEEDED: a board that keeps a bad build
 * after one minute needs a ladder and a USB cable. (Advice from a reader on
 * r/esp32, who marks builds valid at about five minutes of real work.)
 *
 * Until then it does not take another OTA: ESP-IDF refuses to write a new
 * build while the running one is unconfirmed, and a board that could not take
 * the next update could not be fixed over the air either.
 *
 * If that has not happened OTA_VERIFY_DEADLINE_MS (ten minutes) after boot, the board goes
 * back to the previous build. A crash or a hang before then goes back too: a
 * restart of an unconfirmed build is a rollback, and the deadline runs on a
 * hardware timer, not in loop().
 *
 * Readings count whether or not a sensor answers: a board without a DHT11 is
 * normal on a ward, and an unplugged sensor is not a broken build.
 *
 * Plain C++, no Arduino, so test/firmware checks it on any machine.
 */

#include <stdint.h>

namespace cad {

// How long the new build must stay connected, loop() running, before it is
// kept: five minutes, twenty MQTT keepalives (PubSubClient's 15 s), ten
// stored readings at the usual interval. A drop starts it over.
const uint32_t OTA_STABLE_MS = 300000;

// How long the new build has, from boot, to show it works: the stable five
// minutes, plus five for Wi-Fi and AWS to come up. Half the OTA job's
// in-progress timeout at most (20 minutes or more, config/<env>.json;
// contract.test.js checks), so the job hears the answer from one build or
// the other, not a timeout.
const uint32_t OTA_VERIFY_DEADLINE_MS = 600000;   // 10 minutes

// The stored readings must come due inside this part of the stable window
// (the first comes up to one interval after connecting).
const uint32_t OTA_READING_WINDOW_SECONDS = 240;
const uint32_t OTA_MAX_READINGS = 5;

// Five reading slots at the usual 30 s interval; fewer at a long interval, so
// a fleet that reads every 10 minutes is not rolled back for waiting.
inline uint32_t readingsNeeded(uint32_t telemetrySeconds) {
  if (telemetrySeconds == 0) return OTA_MAX_READINGS;
  uint32_t fit = OTA_READING_WINDOW_SECONDS / telemetrySeconds;
  return fit < OTA_MAX_READINGS ? fit : OTA_MAX_READINGS;
}

class OtaHealth {
 public:
  OtaHealth()
    : _verifying(false), _bootAt(0), _readingsNeeded(0), _readings(0),
      _jobsAnswered(false), _connected(false), _connectedAt(0) {}

  /** The build is pending verify: from `now`, it has the deadline to show it works. */
  void start(uint32_t now, uint32_t readingsNeeded) {
    _verifying = true;
    _bootAt = now;
    _readingsNeeded = readingsNeeded;
    _readings = 0;
    _jobsAnswered = false;
    _connected = false;
  }

  /** Waiting to keep this build: no new OTA starts, a restart rolls back. */
  bool verifying() const { return _verifying; }

  /** On every pass of loop(): whether MQTT is up. A drop starts the stable
   *  minute over, because a build that cannot hold a connection cannot be
   *  trusted to fetch the next one. */
  void update(uint32_t now, bool connected) {
    if (connected && !_connected) _connectedAt = now;
    _connected = connected;
  }

  /** AWS IoT Jobs answered: a job document, or "nothing pending". */
  void jobsAnswered() { _jobsAnswered = true; }

  /** A stored-reading slot came due. Counted only while connected. */
  void readingDue() {
    if (_verifying && _connected && _readings < 255) _readings++;
  }

  /** Everything the next update needs has worked. */
  bool healthy(uint32_t now) const {
    return _verifying && _connected && _jobsAnswered
        && (uint32_t)(now - _connectedAt) >= OTA_STABLE_MS
        && _readings >= _readingsNeeded;
  }

  /** The deadline passed without healthy(): go back to the previous build. */
  bool overdue(uint32_t now) const {
    return _verifying && (uint32_t)(now - _bootAt) >= OTA_VERIFY_DEADLINE_MS;
  }

  /** The build is kept. */
  void confirmed() { _verifying = false; }

 private:
  bool _verifying;
  uint32_t _bootAt;
  uint32_t _readingsNeeded, _readings;
  bool _jobsAnswered, _connected;
  uint32_t _connectedAt;
};

}  // namespace cad
