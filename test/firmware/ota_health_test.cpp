// Host-side checks of firmware/libraries/CloudAgenticDevice/src/OtaHealth.h,
// compiled and run by ota-health.test.js: when a board keeps a build it got
// over the air, and when it goes back to the one before.

#include <cstdio>
#include <cstdint>

#include "../../firmware/libraries/CloudAgenticDevice/src/OtaHealth.h"

static int failures = 0;
#define CHECK(cond) do { if (!(cond)) { std::printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); failures++; } } while (0)

using cad::OtaHealth;
using cad::OTA_STABLE_MS;
using cad::OTA_VERIFY_DEADLINE_MS;

// A board that boots the new build at `boot`, connects at `connectAt`, hears
// its jobs and has `readings` reading slots come due.
static OtaHealth healthyRun(uint32_t boot, uint32_t connectAt, uint32_t readings) {
  OtaHealth h;
  h.start(boot, 2);
  h.update(connectAt, true);
  h.jobsAnswered();
  for (uint32_t i = 0; i < readings; i++) h.readingDue();
  return h;
}

static void a_build_that_works_is_kept_after_a_stable_minute() {
  OtaHealth h = healthyRun(0, 10000, 2);
  CHECK(h.verifying());
  CHECK(!h.healthy(10000 + OTA_STABLE_MS - 1));
  CHECK(h.healthy(10000 + OTA_STABLE_MS));
  CHECK(!h.overdue(10000 + OTA_STABLE_MS));
  h.confirmed();
  CHECK(!h.verifying());
  CHECK(!h.healthy(10000 + OTA_STABLE_MS));
  // Once kept, the deadline means nothing.
  CHECK(!h.overdue(OTA_VERIFY_DEADLINE_MS * 2));
}

static void each_condition_is_needed() {
  // Never connected.
  OtaHealth noNet;
  noNet.start(0, 2);
  noNet.jobsAnswered();
  noNet.readingDue(); noNet.readingDue();
  noNet.update(200000, false);
  CHECK(!noNet.healthy(200000));
  // A reading slot while offline does not count.
  OtaHealth offlineReadings;
  offlineReadings.start(0, 2);
  offlineReadings.readingDue(); offlineReadings.readingDue();
  offlineReadings.update(1000, true);
  offlineReadings.jobsAnswered();
  CHECK(!offlineReadings.healthy(1000 + OTA_STABLE_MS));
  offlineReadings.readingDue(); offlineReadings.readingDue();
  CHECK(offlineReadings.healthy(1000 + OTA_STABLE_MS));

  // Connected, but AWS IoT Jobs never answered: it could not hear the next update.
  OtaHealth noJobs;
  noJobs.start(0, 2);
  noJobs.update(1000, true);
  noJobs.readingDue(); noJobs.readingDue();
  CHECK(!noJobs.healthy(1000 + OTA_STABLE_MS));

  // Too few readings: the sketch's schedule has not come round.
  OtaHealth oneReading = healthyRun(0, 1000, 1);
  CHECK(!oneReading.healthy(1000 + OTA_STABLE_MS));
}

static void a_dropped_connection_starts_the_minute_over() {
  OtaHealth h = healthyRun(0, 1000, 2);
  h.update(50000, false);
  CHECK(!h.healthy(50000));
  h.update(55000, true);
  CHECK(!h.healthy(1000 + OTA_STABLE_MS));
  CHECK(!h.healthy(55000 + OTA_STABLE_MS - 1));
  CHECK(h.healthy(55000 + OTA_STABLE_MS));
  // Staying connected across passes does not reset it.
  h.update(70000, true);
  CHECK(h.healthy(55000 + OTA_STABLE_MS));
}

static void a_build_that_does_not_show_it_works_goes_back_at_the_deadline() {
  OtaHealth h;
  h.start(5000, 2);
  CHECK(!h.overdue(5000 + OTA_VERIFY_DEADLINE_MS - 1));
  CHECK(h.overdue(5000 + OTA_VERIFY_DEADLINE_MS));
  // Connected but never heard its jobs: still goes back.
  OtaHealth deaf;
  deaf.start(0, 2);
  deaf.update(1000, true);
  deaf.readingDue(); deaf.readingDue();
  CHECK(!deaf.healthy(OTA_VERIFY_DEADLINE_MS));
  CHECK(deaf.overdue(OTA_VERIFY_DEADLINE_MS));
}

static void a_board_that_was_not_updated_is_never_on_probation() {
  OtaHealth h;   // never started: flashed over USB, or already kept
  CHECK(!h.verifying());
  h.update(1000, true);
  h.jobsAnswered();
  h.readingDue();
  CHECK(!h.healthy(1000 + OTA_STABLE_MS));
  CHECK(!h.overdue(OTA_VERIFY_DEADLINE_MS * 10));
}

static void it_holds_across_the_millis_wrap() {
  // millis() wraps every 49.7 days; a board can boot its new build just before.
  uint32_t boot = 0xFFFFFFFFu - 20000;
  OtaHealth h = healthyRun(boot, boot + 10000, 2);   // connects just before the wrap
  CHECK(!h.healthy(boot + 10000 + OTA_STABLE_MS - 1));
  CHECK(h.healthy(boot + 10000 + OTA_STABLE_MS));    // after the wrap
  OtaHealth late;
  late.start(boot, 2);
  CHECK(!late.overdue(boot + OTA_VERIFY_DEADLINE_MS - 1));
  CHECK(late.overdue(boot + OTA_VERIFY_DEADLINE_MS));
}

static void readings_needed_fit_the_window() {
  CHECK(cad::readingsNeeded(5) == 2);
  CHECK(cad::readingsNeeded(30) == 2);    // the default interval
  CHECK(cad::readingsNeeded(60) == 2);
  CHECK(cad::readingsNeeded(61) == 1);
  CHECK(cad::readingsNeeded(120) == 1);
  CHECK(cad::readingsNeeded(121) == 0);   // a long interval never holds up a good build
  CHECK(cad::readingsNeeded(86400) == 0);
  CHECK(cad::readingsNeeded(0) == 2);
  OtaHealth slow;
  slow.start(0, cad::readingsNeeded(600));
  slow.update(1000, true);
  slow.jobsAnswered();
  CHECK(slow.healthy(1000 + OTA_STABLE_MS));
  // Whatever the interval, a working build is kept before the deadline.
  for (uint32_t s = 5; s <= 86400; s += 5) {
    uint32_t needed = cad::readingsNeeded(s);
    // The first slot comes at most one interval after connecting, the rest one interval apart.
    uint64_t latest = 10000ull + (uint64_t)needed * s * 1000ull;
    uint64_t keptBy = latest > 10000ull + OTA_STABLE_MS ? latest : 10000ull + OTA_STABLE_MS;
    if (keptBy >= OTA_VERIFY_DEADLINE_MS) { CHECK(keptBy < OTA_VERIFY_DEADLINE_MS); break; }
  }
}

static void the_deadline_leaves_room() {
  // A minute stable plus two 30 s readings fit several times over.
  CHECK(OTA_STABLE_MS + 2 * 30000 < OTA_VERIFY_DEADLINE_MS / 2);
  CHECK(cad::OTA_READING_WINDOW_SECONDS * 1000 + 30000 < OTA_VERIFY_DEADLINE_MS);
}

int main() {
  a_build_that_works_is_kept_after_a_stable_minute();
  each_condition_is_needed();
  a_dropped_connection_starts_the_minute_over();
  a_build_that_does_not_show_it_works_goes_back_at_the_deadline();
  a_board_that_was_not_updated_is_never_on_probation();
  it_holds_across_the_millis_wrap();
  readings_needed_fit_the_window();
  the_deadline_leaves_room();
  std::printf("%s: %d failure(s)\n", failures ? "FAILED" : "ok", failures);
  return failures ? 1 : 0;
}
