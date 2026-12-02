// Host-side checks of firmware/patient-monitor/ServoPulse.h, compiled and
// run by servo-pulse.test.js. No Arduino needed: the header is plain C++.
//
// ServoPulse turns an angle into the pulse the servo reads. The default range
// is wider than the ESP32Servo library's 544-2400 us, so an SG90 reaches the
// full 180 degrees, and the fleet can set another one within safe limits.

#include <cstdio>
#include <cstdint>

#include "../../firmware/patient-monitor/ServoPulse.h"

static int failures = 0;
#define CHECK(cond) do { if (!(cond)) { std::printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); failures++; } } while (0)

static void the_default_reaches_further_than_the_library() {
  CHECK(pm::DEFAULT_SERVO_MIN_US < 544);
  CHECK(pm::DEFAULT_SERVO_MAX_US > 2400);
  CHECK(pm::validServoRange(pm::DEFAULT_SERVO_MIN_US, pm::DEFAULT_SERVO_MAX_US));
}

static void ends_and_middle() {
  CHECK(pm::pulseForAngle(0, 500, 2500) == 500);
  CHECK(pm::pulseForAngle(90, 500, 2500) == 1500);
  CHECK(pm::pulseForAngle(180, 500, 2500) == 2500);
  CHECK(pm::pulseForAngle(0, 450, 2650) == 450);
  CHECK(pm::pulseForAngle(180, 450, 2650) == 2650);
}

static void angles_are_kept_to_0_180() {
  CHECK(pm::pulseForAngle(-10, 500, 2500) == 500);
  CHECK(pm::pulseForAngle(200, 500, 2500) == 2500);
}

static void every_degree_moves_the_pulse_forward() {
  int last = -1;
  for (int a = 0; a <= 180; a++) {
    int p = pm::pulseForAngle(a, 500, 2500);
    CHECK(p > last);
    last = p;
  }
}

static void duty_at_16_bits() {
  // 1500 us of 20000 us is 7.5% of 65536.
  CHECK(pm::dutyForPulse(1500, 16) == 4915);
  CHECK(pm::dutyForPulse(500, 16) == 1638);
  CHECK(pm::dutyForPulse(2500, 16) == 8192);
  CHECK(pm::dutyForPulse(20000, 16) == 65536);
  CHECK(pm::dutyForPulse(-5, 16) == 0);
}

static void only_a_safe_range_is_accepted() {
  CHECK(pm::validServoRange(400, 2700));
  CHECK(pm::validServoRange(600, 1600));
  CHECK(!pm::validServoRange(399, 2500));     // below the limit
  CHECK(!pm::validServoRange(500, 2701));     // above it
  CHECK(!pm::validServoRange(1000, 1999));    // too narrow
  CHECK(!pm::validServoRange(2500, 500));     // the wrong way round
  CHECK(!pm::validServoRange(-1, -1));        // nothing sent
}

int main() {
  the_default_reaches_further_than_the_library();
  ends_and_middle();
  angles_are_kept_to_0_180();
  every_degree_moves_the_pulse_forward();
  duty_at_16_bits();
  only_a_safe_range_is_accepted();
  if (failures) {
    std::printf("%d check(s) failed\n", failures);
    return 1;
  }
  std::printf("servo pulse: all checks passed\n");
  return 0;
}
