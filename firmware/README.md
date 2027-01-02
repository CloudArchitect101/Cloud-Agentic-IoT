# Firmware

**One firmware for every board**, one shared runtime.

| Sketch | What it does | Thing Groups |
|---|---|---|
| `patient-monitor/` | Every board: DHT11 readings, the temperature alert motor at its alert temperature (40 C by default), and the queue indicator (QUEUE_DEPTH). What a board does is decided by its Asset's record type in Salesforce, not by its build | `canary-patient-monitor` and `internal-devices` inside `fleet-patient-monitor` |
| `libraries/CloudAgenticDevice/` | Shared: NVS credentials and settings, provisioning, WiFi, MQTT with backoff, OTA, live mode, commands and their answers | — |

## Why a shared library

Both types need identical identity, connectivity and update behaviour; only sensors and actuators differ. Duplicating that had already caused real drift — one sketch could be provisioned but not updated, the other updated but not provisioned. Now a sketch contains only what makes its device type different, and both inherit OTA for free.

## Build and flash

```bash
scripts/firmware.sh setup                     # once: ESP32 core and libraries
scripts/firmware.sh build                     # every sketch, into build/firmware/
scripts/firmware.sh flash patient-monitor     # build, then write it over USB
scripts/firmware.sh monitor                   # serial console
```

Underneath it is `arduino-cli compile --fqbn esp32:esp32:esp32doit-devkit-v1
--libraries firmware/libraries <sketch>`. The `--libraries` flag is required:
without it the shared header is not found. The OTA pipeline builds with the
same script, so what you flash and what the boards receive come from the same
command.

Setting up a new device? There are two ways, by where its identity was made:

- **An Asset in Salesforce made it** (the Quick Install Guide, the usual way): flash,
  then send the bundle, in one line:
  `./scripts/firmware.sh flash patient-monitor && ./scripts/provision-device.sh <bundle.json>`
  ([INSTALL step 12](../docs/INSTALL.md#step-12)).
- **You made the Thing and certificate by hand in AWS IoT**:
  `./scripts/setup-device.sh` compiles, flashes, and provisions in one
  interactive pass. See [`docs/DEVICE-IDENTITY.md`](../docs/DEVICE-IDENTITY.md).

## Wiring

Six jumper wires on a monitored device, three on a corp ticket gauge. The board
is drawn as you hold it with its printed pin names facing you (USB down, 3.3V
top right); with the metal shield up the two rows swap sides, so go by the
printed names. One plug per pin: the sensor and the servo each get their own
GND.

![Monitored device wiring, drawn from the real parts: the ESP32 held with its printed pin names facing you (USB down, 3.3V top right). DHT11 leg 1 to 3.3V (red), leg 2 to P4 (yellow), leg 4 to GND (black), 10 kΩ resistor soldered across legs 1 and 2. Servo orange to P5, red to 5V, brown to GND through 3 male-to-female jumpers](../docs/images/wiring-monitored-device.svg)

![Corp ticket gauge wiring: the same ESP32 and an SG90 servo only. Servo orange to P5, red to 5V, brown to GND; no wire goes to the bell](../docs/images/wiring-corp-gauge.svg)

| From | Board pin | Jumper |
|---|---|---|
| DHT11 leg 1 (VCC) | 3.3V | red |
| DHT11 leg 2 (DATA) | P4 (GPIO 4, `DHT_PIN`) | yellow |
| DHT11 leg 4 (GND) | GND, left row | black |
| 10 kΩ resistor | soldered across DHT11 legs 1 and 2 | |
| Servo orange | P5 (GPIO 5, `SERVO_PIN`) | orange |
| Servo red | 5V | red |
| Servo brown | GND, right row | brown |

The drawings come from `scripts/draw-wiring.js` (`node scripts/draw-wiring.js`
after a pin change); `test/config/wiring-diagrams.test.js` fails if they drift
from the sketches' pins.

## The safety check that matters

Each sketch declares its own name, which must match its folder:

```cpp
#define FIRMWARE_VERSION "1.1.0"
CloudAgenticDevice device("patient-monitor", FIRMWARE_VERSION, DEFAULT_TELEMETRY_SECONDS);
```

That name travels in every OTA job document, and **the device refuses any firmware built for a different type**. Thing Group targeting should already prevent a mismatch, but a mis-targeted job must not be able to destroy hardware: firmware for another type means wrong pins and wrong logic, and a bricked device cannot be fixed over the air — only by USB.

This is why the build every board runs is called `patient-monitor`, internal boards included: a board refuses a build under another name, so renaming the sketch later would mean a USB flash of every board.

## Built for a fleet, not a desk

Three behaviours of the shared library exist for the day there are a million boards:

- **Reconnecting backs off.** When AWS or a hospital network drops, every board loses its connection in the same second. Retrying every second would keep a million attempts a second hitting an account that accepts 3,000 connects a second. The library waits a random time that doubles after each failure, from 1 second up to 5 minutes, and keeps running the sketch while it waits. `test/firmware/device_timing_test.cpp` simulates a million boards through a 10-minute outage: about 13 million connection attempts instead of 767 million, and every board back about 9 minutes after AWS is.
- **The reading interval belongs to the fleet.** Each board keeps it in NVS. `scripts/ota.sh interval <env> patient-monitor [seconds]` (in Prod, the "Fleet reading interval" workflow) sets it on every board of a type with one AWS IoT job, at the rollout pace in `config/<env>.json`; boards that are offline or join later get it too. For one board or a list, send `{"operation":"SET_TELEMETRY_INTERVAL","seconds":60}` through the device command API. The board accepts 5 seconds to a day. Until set, a sketch uses its `DEFAULT_TELEMETRY_SECONDS`, and the first reading after power-up comes at a random point in the first interval so a ward of boards does not report in lockstep.
- **Readings skip the message broker.** `publishTelemetry()` publishes to `$aws/rules/cloud_agentic_iot_patient_vitals/device/<thing>/telemetry`: AWS IoT Basic Ingest hands it straight to the rule, and AWS does not bill it as messaging, the largest line of the IoT bill at fleet scale. The rule still sees `device/<thing>/telemetry`. One consequence: the MQTT test client cannot show readings any more; the serial console and the archive bucket can. `test/firmware/contract.test.js` keeps the rule name, the device policy and the firmware in step.

## Live mode: readings while someone watches

A board stores a reading every telemetry interval whether anyone looks or not. While someone has its card open in Salesforce it also streams one every 2 seconds. Opening the card sends this command, through the device-live API, on `device/<thing>/command`:

```json
{"operation":"LIVE","seconds":2,"minutes":15}
```

From then on the board publishes a reading every `seconds` to `device/<thing>/live`, the first one at once, until `minutes` have passed since the last LIVE command. The card sends it again every 10 minutes while it stays open, so the board streams while someone watches and stops by itself within 15 minutes of the card closing. Stored readings carry on exactly as before; live ones are extra, and nothing stores them.

```json
{"deviceId":"CompanyInternalESP32","temperature":22.5,"humidity":41,"alertC":40,"firmware":"1.1.0","rssi":-61,"uptime":5321}
```

`rssi` is the Wi-Fi signal in dBm and `uptime` the whole seconds since the board started. When the DHT11 does not answer, the reading says so instead of going quiet, so the card can tell a board that is up but not sensing from one that is offline:

```json
{"deviceId":"CompanyInternalESP32","sensorError":"DHT read failed","alertC":40,"firmware":"1.1.0","rssi":-61,"uptime":5323}
```

- **Bounds.** `seconds` 1 to 60 and `minutes` 1 to 30 (`MIN_LIVE_SECONDS`, `MAX_LIVE_SECONDS` and `MAX_LIVE_MINUTES` in `DeviceTiming.h`). `{"operation":"LIVE","minutes":0}` ends it at once. Anything else is refused, changes nothing, and the console says `live: refused` with what is allowed; a LIVE that carries a `commandId` is answered `failed` (see [Commands](#commands-what-a-board-takes-and-how-it-answers)).
- **2 seconds** is the default because faster gains nothing: asked again within 2 seconds, the DHT library returns the reading it already has. One read serves a stored reading and a live one that fall due together.
- **RAM only.** Live mode is never written to NVS, so a restart ends it.
- **A plain MQTT topic.** Live readings go through the message broker at QoS 0 rather than Basic Ingest, because the card subscribes to them and Basic Ingest reaches only rules. AWS bills them as messaging, which is why they flow only while someone watches.
- **The console** says `live: every 2 s for 15 min` for each command and `live: off` when it ends, by itself or by `minutes` 0. Live readings print nothing, and `DHT read failed` appears on stored readings only, so the console stays readable.
- **A board without a sensor**, such as an internal board, streams too: its live readings say `"sensorError":"no sensor"`.

`test/firmware/device_timing_test.cpp` checks the window on the host: the first reading at once, a second command extending the window, 0 minutes, and a window that straddles the `millis()` wrap.

## Commands: what a board takes, and how it answers

Commands arrive on `device/<thing>/command`: from the device-command API (Device Command records in Salesforce, Wi-Fi pushes), the device-live API and the queue-depth API.

| Operation | Handled by | What the board does | Answer |
|---|---|---|---|
| `WIFI_UPDATE` | library | Stores `ssid` and `passphrase`, for when the network it is on is gone | done `stored`; failed `ssid is required` |
| `SET_TELEMETRY_INTERVAL` | library | Sets the reading interval to `seconds`, kept in NVS | done `every 60 s`; failed `seconds must be 5-86400` |
| `LIVE` | library | Opens or ends live mode (above) | done `every 2 s for 15 min` or `off`; failed `seconds must be 1-60 and minutes 1-30, or minutes 0 to stop` |
| `RESTART` | library | Restarts the board | done `restarting`, sent before it restarts |
| `CASE_ALERT` | patient-monitor | Nothing: the motor follows the board's own sensor (below), not Cases. Answered so a command sent this way is not shown as failed | done |
| `QUEUE_DEPTH` | patient-monitor | `intensity` 0-100 (kept to that range) and `openCaseCount`: the servo turns while it is above 0, faster as the queue fills, and stops at 0 unless the temperature is high (below). It publishes `{"deviceId","openCaseCount","intensity"}` on `device/<thing>/status` | none: the queue-depth API sends no `commandId` |
| anything else | | Nothing | refused `unknown operation <operation>`, or `no operation` when it names none |

The device-command API checks a command against this table before it publishes it ([`lambda/shared/guardrails.js`](../lambda/shared/guardrails.js)): an operation not listed, a setting the operation does not take, or a value outside the range the board accepts is refused there with a 400, so it never reaches the board. `QUEUE_DEPTH` is not among those it sends; the queue-depth API publishes it itself.

**The answer.** A command that carries a `commandId` (1 to 40 of `A-Z a-z 0-9 _ -`; Salesforce sends the Device Command record's Id) is answered on `device/<thing>/ack`, a plain MQTT topic at QoS 0, so the MQTT test client shows answers:

```json
{"commandId":"a0Bbm00000AbCdEFGH","operation":"RESTART","outcome":"done","detail":"restarting"}
{"commandId":"a0Bbm00000AbCdEFGI","operation":"SET_TELEMETRY_INTERVAL","outcome":"failed","detail":"seconds must be 5-86400"}
```

`outcome` is `done` (carried out), `failed` (the board knows the operation but could not carry it out) or `refused` (nothing on the board knows the operation); `detail`, at most 120 characters, is there when there is more to say. Rule `cloud_agentic_iot_device_command_ack` takes each answer to Salesforce, where the record goes from Sent to Acked or Failed. A command without a `commandId` (Wi-Fi pushes, LIVE and QUEUE_DEPTH today) is carried out the same way and not answered. An invalid `commandId` is ignored and the command still carried out: the id is for the answer, not a permission.

- **A command sent twice is carried out once.** A send retried upstream after a timeout reaches the board as a second message with the same `commandId`. The board remembers the last 8 it carried out and what each came to, and answers a repeat with the outcome it remembers and detail `already carried out` instead of carrying it out again: one RESTART never restarts the board twice. The memory is RAM only and a restart clears it, which is fine: the board subscribes at QoS 0 with a clean session, so the broker never hands it an old message again after a restart.
- **RESTART** answers first, gives the answer half a second to leave, prints `command: restarting` and restarts. Live mode ends with it; the reading interval and the Wi-Fi networks are in NVS and stay.
- **The console** says `command: <operation> <outcome>` and the detail for every command, such as `command: RESTART done - restarting` or `command: LIVE done - every 2 s for 15 min`, and never the whole message: a WIFI_UPDATE carries a passphrase.

`test/firmware/device_commands_test.cpp` checks the `commandId` rule and the memory of recent commands on the host, and `test/firmware/contract.test.js` checks that the answer topic, the rule and the device-command APIs agree with the firmware.

## Temperature alert: the motor turns while the sensor reads its alert temperature or more

The sensor can sit wherever the temperature matters: against a patient (the demo puts the DHT11 under an arm, which reads about 33 to 36 C), in a medication fridge, in a room. The motor is the alert: it turns to tell whoever is near that the sensor reads high, and stops when it is back to normal. A monitored board decides by itself. It reads its DHT11 every 5 seconds (and at each stored reading), and its servo sweeps without stopping while a reading is at its alert temperature or more (40.0 C by default), and stops once a reading is a degree below it (39.0 C). No Case, no Salesforce and no network is involved, so it reacts within seconds and works offline too.

- **The sweep** goes 0 to 180° and back once every 2 seconds (`ServoSweep.h`). The angle comes from the clock, so `loop()` never waits for the servo and MQTT keeps running.
- **How far it turns** is the servo's pulse range (`ServoPulse.h`): 500 us for 0° and 2500 us for 180° by default, the SG90's own range, wider than the ESP32Servo library's 544 to 2400 us, which turned it only about 150°. The sketch writes the pulse itself (ESP32PWM, 50 Hz), so a servo that still stops short can be given more: `scripts/ota.sh servo-range <env> fleet <min_us> <max_us>` for every board, or a thing name for one board, from 400 to 2700 us and at least 1000 us wide. `SET_SERVO_RANGE` is kept in NVS (namespace `servo`). Narrow it by 50 us if a servo buzzes or strains at an end; if the whole sweep sits off to one side, move the horn one spline tooth instead.
- **No dose.** The motor only ever means "temperature high" on a monitored board; it dispenses nothing.
- **Only on a monitored board.** A board that has been sent `QUEUE_DEPTH` is an internal board, and from then on its own DHT11 no longer turns the motor; only the queue does. Salesforce sends `QUEUE_DEPTH` to internal boards only, each time one connects, so after a restart an internal board with a warm sensor can turn for the few seconds until it arrives. Changing a board's record type takes effect at its next restart.
- **A failed read** changes nothing; a sensor that stops answering stops the motor.
- **The alert temperature is a fleet setting.** `SET_ALERT_TEMPERATURE` with `celsius` (20 to 60), sent to every board by `scripts/ota.sh alert-temp <env> [celsius]` as one continuous job, is kept in NVS (namespace `alert`), so it holds offline and through restarts. Until a board gets one it uses `DEFAULT_ALERT_C`, 40 C. The arm demo sets 30. Every reading carries the level in use as `alertC`, and AWS judges the reading by it ([CHAPTERS.md, the alert temperature](../docs/CHAPTERS.md#alert-temperature)).
- **A degree of margin:** the motor starts at the alert temperature and stops only below it by `ALERT_MARGIN_C` (1 C), the same point where AWS ends the episode, so a DHT11 sitting on the line does not start and stop it from one reading to the next.
- **A continuous-rotation servo** (FS90R / SG90-360): uncomment `CONTINUOUS_ROTATION_SERVO` in the sketch. It then spins at about half speed while the temperature is high.
- **The console** says `alert temperature: 40.0C` at start and when the fleet changes it, then `temperature 40.0C (alert at 40.0C): high, motor turning` and `temperature 38.0C (alert at 40.0C): normal, motor stopped`, only when it changes.

`test/firmware/servo_demand_test.cpp` checks the alert temperature's on and off points and its range, `test/firmware/servo_sweep_test.cpp` the sweep and `test/firmware/servo_pulse_test.cpp` the pulse range on the host.

## One firmware for every board

Every board runs the patient-monitor build, so one OTA reaches them all. What a board is told depends on its Asset's record type in Salesforce ([`DeviceRoles`](../force-app/main/default/classes/DeviceRoles.cls)):

| Asset record type | Its servo turns while | Readings | Thing Group when Salesforce provisions it |
|---|---|---|---|
| Monitoring Device (API name `Patient_Device`; and an Asset with no record type) | its own DHT11 reads its alert temperature or more (40 C by default) | yes: the temperature alert opens a Case | `fleet-patient-monitor` |
| Internal Device: a ward board, such as a nurse-station indicator, on the ward's Account | any open Case is owned by Care_Team_Queue, on any device or none, faster as the queue fills: `QUEUE_DEPTH` | none needed: an internal board usually has no DHT11, and if it has one, its readings open no Case and do not turn its servo | `internal-devices`, inside `fleet-patient-monitor` |

- **The servo turns if either asks.** Only a board's own role asks (the temperature on a monitored board, the queue on an internal one), so both are on only for the seconds after an internal board restarts warm; then it sweeps at the faster of the two: the temperature sweeps once every 2 s; the queue from about 7 s a sweep at 1 Case (intensity 20, with a full-speed depth of 5) to about 1 s at full speed. It stops only when neither asks. `ServoDemand.h` holds the rule, `ServoSweep.h` the sweep, which can change speed without the arm jumping.
- **A continuous-rotation servo** spins instead: about half speed for the temperature alert, and from just above standing still to full speed for the queue, the larger of the two.
- **The queue's depth is not kept in NVS.** Salesforce sends it again each time an internal board connects (`DeviceConnectionService`), and at once when an Asset's record type changes.
- **No sensor, no noise.** A board without a DHT11 prints `DHT read failed` for its first three readings, then `DHT11: no sensor answers, so this board sends no readings (normal on a ward board)` once, and nothing more. It keeps trying once per reading interval, silently, and says `DHT11: answering again, readings on` if a sensor is plugged in. A sensor that worked and stops says `DHT11: stopped answering` once. No reading is published without a sensor, so nothing in AWS or Salesforce reacts. Its live card shows `sensorError: "no sensor"`. `SensorPresence.h` holds the rule.
- **The console** says `queue: 2 case(s), intensity 40% -> motor turning`, or `-> motor stopped`.

`test/firmware/servo_demand_test.cpp` checks the servo rule and the sensor rule on the host, `test/firmware/servo_sweep_test.cpp` the speed change, and `test/firmware/contract.test.js` that the queue relay and the sketch spell `QUEUE_DEPTH`, `intensity` and `openCaseCount` the same, that the build keeps the name `patient-monitor`, and that `internal-devices` sits inside `fleet-patient-monitor`.

## Lifecycle: manual once, automatic thereafter

1. **Once per device** — USB flash + serial provisioning bundle: `firmware.sh flash` then `provision-device.sh` for a board whose Asset made the bundle ([INSTALL step 12](../docs/INSTALL.md#step-12)), or `./scripts/setup-device.sh` for a certificate made by hand in AWS IoT. The only hands-on step in a device's life, because the ROM bootloader has no network stack and cannot fetch its own first firmware.
2. **Every update after that** is over the air. Raise `FIRMWARE_VERSION` (a pull request that changes firmware without raising it fails its checks) and merge. Merged into `Dev`, the pipeline builds, publishes, and sends it to every Dev board; merged into `Prod`, to that type's canary ring. A device that was offline during the rollout asks for pending jobs when it reconnects. AWS IoT hands them over oldest first, so each release (and each promotion) cancels the earlier ones of its kind that boards have not started yet, and a board also skips a release older than its own build: a board that missed two releases installs only the newest. To try a build over the air before merging, `scripts/ota.sh try Dev <type>` sends your working copy to every Dev board of that type as `<version>-try.<n>`, a version no release uses. The console names the image a board downloads (`OTA: downloading https://s3.<region>.amazonaws.com/<bucket>/firmware/...bin`); it leaves out the link's query string, which holds its signature and the OTA role's session token.
3. **One click per release** promotes a Prod release from canary to fleet, for that device type only.

See [`docs/DEVELOPMENT.md`](../docs/DEVELOPMENT.md) for the whole path from your desk to Prod.

### What a board reports on an update

A board answers its job on `$aws/things/<thing>/jobs/<jobId>/update`; `scripts/ota.sh status` and the AWS IoT console show where each board stands.

| Status | Detail | When |
|---|---|---|
| `IN_PROGRESS` | `downloading` | It has started the download. |
| `IN_PROGRESS` | `rebooting` | The build is written, and the board restarts into it. |
| `IN_PROGRESS` | `verifying` | The new build started, connected and heard this job. It is kept only once it has shown it works (below). |
| `SUCCEEDED` | `running <version>` | The new build showed it works and the board keeps it: the update worked. |
| `SUCCEEDED` | `already current` | It already runs that version. |
| `SUCCEEDED` | `skipped, already on <version>` | The job is a release older than the build the board runs, left over from before a newer release reached it. The board stays where it is. A try (`<version>-try.<n>`) is never skipped, and a release of the same number as the try a board runs still installs. |
| `FAILED` | `came back on <version>` | It restarted for the new build but came back on another version: the new build did not start, crashed, hung or did not show it works within 5 minutes, and the bootloader went back to the one before; or the build calls itself a different version. The board does not download it again: a bad build never puts a board in a loop. |
| `FAILED` | `http <code>`, `http begin failed`, `insufficient space`, `write incomplete`, `no url in job document` | The download or the write failed; the build it runs is untouched. |
| `REJECTED` | `wrong sketch for this device type` | The job is for another device type (see the safety check above). |
| `TIMED_OUT` | | Set by AWS when a board has not finished within the job's in-progress timeout (`inProgressTimeoutInMinutes` in `config/<env>.json`), most often because the board lost power or Wi-Fi after `rebooting` and stayed off. |

SUCCEEDED comes from the new build itself, not from the old one before it restarts, and only once the board has decided to keep it, so a canary job's results, which promotion reads, count only the boards that are staying on it.

### When a new build is kept, and when the board goes back

The ESP32 can go back to the build before an update: a build written over the air boots "pending verify", and if the board restarts before the build marks itself valid, the bootloader starts the previous one. The Arduino core marks every build valid the moment it starts, so out of the box only a build that cannot start at all rolls back. This library overrides that (`verifyRollbackLater()` returns true) and keeps a new build only once it has done what the next update needs (`OtaHealth.h`):

1. It connected to AWS IoT, MQTT over TLS, with its own code.
2. AWS IoT Jobs answered it, so it can hear the next OTA job.
3. It stayed connected for 5 minutes, its `loop()` running. A dropped connection starts the 5 minutes over.
4. The sketch's stored-reading schedule came due 5 times in that time (fewer when the reading interval is over 48 seconds, none past 4 minutes). A missing or broken DHT11 does not count against the build: a board without one is normal on a ward.

Then it marks itself valid and answers the job `SUCCEEDED`, in that order. If that has not happened 10 minutes after boot, the board goes back to the previous build, which answers `FAILED` `came back on <version>`. A crash, a watchdog reset or a hang before then goes back too: a restart of a build that is not yet kept is a rollback, and the 10-minute deadline runs on a hardware timer (`esp_timer`), not in `loop()`, so a hung loop cannot stop it. The job's in-progress timeout is at least twice that (20 minutes in every ring, 30 on the Prod fleet), and `test/firmware/contract.test.js` fails the build if a `config/<env>.json` ever sets one that is shorter.

Why 5 minutes and not 1: there is no prize for answering SUCCEEDED early, and a board that keeps a bad build needs a ladder and a USB cable. Many crashes appear only once a build has run a while: after a DHCP renewal, a reconnect, a full servo sweep, a live window. A reader on r/esp32 who runs boards in hard-to-reach places marks builds valid at about five minutes of real work, and this follows that advice.

**Quiet during the download.** Before the download starts, the library ends live mode and calls the sketch's `onUpdateStarting()` handler; the patient monitor parks its servo (`quiesceForUpdate()`). Nothing else runs until the restart, so the board restarts from rest and the new build does not inherit a half-finished state.

While a build is on probation the board takes no other OTA job (ESP-IDF would refuse to write one anyway, and rightly: a build that cannot take the next update could not be fixed over the air); the job waits, and the board asks for it again once the build is kept. It also refuses a `RESTART` command then (`refused`, "new firmware still verifying, try again in 10 minutes"), because a restart would roll the build back. Settings jobs and other commands work as usual. The console says `OTA: new build <version> on probation`, then `OTA: <version> works, kept`, or `OTA: <version> did not show it works in 600 s, going back to the previous build`. A board flashed over USB is never on probation. The reading-interval job answers SUCCEEDED `telemetry every <n> s`, or REJECTED `seconds must be 5-86400`.
