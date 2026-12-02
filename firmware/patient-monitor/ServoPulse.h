#pragma once
/**
 * ServoPulse - the pulse that puts the servo at an angle.
 *
 * A hobby servo reads a pulse every 20 ms: the pulse's length is the angle.
 * Which lengths mean 0 and 180 degrees varies from servo to servo. The
 * ESP32Servo library's default, 544 to 2400 us, turns a typical SG90 only
 * about 150 degrees, which on the boards showed as a gauge needle that
 * stopped short of the bell and a cuff wiper that went less far on one side
 * than on the other. The board now sends DEFAULT_SERVO_MIN_US to
 * DEFAULT_SERVO_MAX_US (500 to 2500 us, the SG90's datasheet range) and
 * writes the pulse itself, so the library's own 500-2500 clamp does not
 * apply and a servo that needs a little more can be given it.
 *
 * The fleet, or one board, can set another range (SET_SERVO_RANGE,
 * scripts/ota.sh servo-range), which the board keeps in NVS. Anything outside
 * SERVO_LIMIT_MIN_US to SERVO_LIMIT_MAX_US, or narrower than
 * SERVO_MIN_SPAN_US, is refused: past its end stop a servo stalls, buzzes and
 * heats up, and draws enough current to reset the board.
 *
 * Plain C++ like ServoSweep.h, so test/firmware compiles and checks it on
 * any machine with a C++ compiler.
 */

#include <stdint.h>

namespace pm {

// 50 Hz: one pulse every 20 ms.
const uint32_t SERVO_FRAME_US = 20000;
const int SERVO_FRAME_HZ = 50;

// The pulse for 0 and for 180 degrees until the fleet sets its own.
const int DEFAULT_SERVO_MIN_US = 500;
const int DEFAULT_SERVO_MAX_US = 2500;
// What a board accepts from the fleet. scripts/ota.sh checks the same range,
// and test/firmware/contract.test.js keeps the two in step.
const int SERVO_LIMIT_MIN_US = 400;
const int SERVO_LIMIT_MAX_US = 2700;
const int SERVO_MIN_SPAN_US = 1000;

/** Whether the fleet may set this pulse range. */
inline bool validServoRange(long minUs, long maxUs) {
  return minUs >= SERVO_LIMIT_MIN_US && maxUs <= SERVO_LIMIT_MAX_US && maxUs - minUs >= SERVO_MIN_SPAN_US;
}

/** The pulse in us for an angle, 0 to 180 (kept to that), on a servo whose
 *  0 is minUs and whose 180 is maxUs. */
inline int pulseForAngle(int angle, int minUs, int maxUs) {
  if (angle < 0) angle = 0;
  if (angle > 180) angle = 180;
  return minUs + (int)(((long)(maxUs - minUs) * angle + 90) / 180);
}

/** The PWM duty for a pulse, at `bits` of resolution and 50 Hz. */
inline uint32_t dutyForPulse(int pulseUs, uint8_t bits) {
  if (pulseUs < 0) pulseUs = 0;
  return (uint32_t)((((uint64_t)pulseUs << bits) + SERVO_FRAME_US / 2) / SERVO_FRAME_US);
}

}  // namespace pm
