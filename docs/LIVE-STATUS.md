# Live device status

Open a device's Asset in the Cloud Agentic IoT app and the **Live Status** card
at the top of the sidebar answers two questions without creating a single
record: is the board connected, and what is it reading right now. While the
card is on screen the board sends a reading every 2 seconds, straight from AWS
IoT to your browser. Salesforce never sees those readings, so watching a board
all day costs nothing in Salesforce limits and about a third of a cent an hour
in AWS.

- [What you see](#what-you-see)
- [How it works](#how-it-works)
- [Speeds](#speeds)
- [What it costs in AWS](#what-it-costs-in-aws)
- [What it costs Salesforce](#what-it-costs-salesforce)
- [Setting it up](#setting-it-up)
- [When something looks wrong](#when-something-looks-wrong)
- [Why it is built this way](#why-it-is-built-this-way)
- [Silent devices: no readings for X minutes](#silent-devices)
- [Where the code is](#where-the-code-is)

## What you see

**On the Asset**, three read-only fields kept up to date from AWS IoT's own
connect and disconnect events:

| Field | Shows |
|---|---|
| Connection | `Online` or `Offline` |
| Connection Since | When the board connected or disconnected |
| Last Disconnect Reason | AWS IoT's reason for the last disconnect, such as `MQTT_KEEP_ALIVE_TIMEOUT` (the board went quiet: power or Wi-Fi lost) or `CLIENT_INITIATED_DISCONNECT` |

They change only when the board connects or disconnects, so they work whether
or not anyone has the card open, and a list view or report can filter on them.

(A monitored board's servo follows its own sensor's temperature, not Cases.
See [Chapters, chapter 03](CHAPTERS.md#temperature-alert-demo-rule).)

**On the card**, while it is on screen:

- **Connection**, from the fields above, in green or red.
- **Temperature and humidity**, live, on a Monitoring Device. An Internal
  Device (the ticket gauge) has no sensor, so the card leaves out its Sensor,
  Temperature, Humidity and Alert rows. With a live reading the card also shows
  the **Wi-Fi signal** (dBm), the **firmware** version and the board's
  **uptime**, which tell you at a glance whether it restarted or updated.
- **Patient state**, when the board's readings have set one.
- A line such as *Live reading, updated 1 s ago*, and a badge: **Live, every
  2 s**, **Connecting**, or **Stored, every 5 s** when it had to fall back.

Two notices explain the cases where live readings do not arrive:

- *Waiting for the board: it may be offline.*
  The card is connected to AWS IoT but the board has sent nothing live.
- *Live connection unavailable; showing stored readings every 5 s.* The
  browser could not hold its live connection, so the card shows the latest
  stored reading instead (the board stores one every 30 s).

## How it works

Two independent paths: one keeps the Asset's fields current, the other streams
readings to the card only while someone is looking.

**Connection fields: AWS IoT presence events.** AWS IoT publishes an event
whenever a client connects or disconnects. One rule forwards the boards'
events to a queue, a Lambda takes them from it, and one Salesforce call
updates every Asset in the batch that changed:

```
Board connects or disconnects
  -> AWS IoT lifecycle event on $aws/events/presence/<connected|disconnected>/<thing>
  -> IoT rule cloud_agentic_iot_device_presence  (skips the cards' own live- connections)
  -> SQS: Dev hands each event on at once, Prod collects them for up to 60 s
  -> Lambda cloud-agentic-iot-device-presence
  -> Salesforce: DeviceConnectionService, one call per batch
  -> Asset: Connection, Connection Since, Last Disconnect Reason
```

Events can arrive late or twice; the Asset takes a change only when it is at
least as new as what it shows. The board's MQTT client ID is its Thing name,
and the Asset is found by its Thing ARN, exactly (Thing names are
case-sensitive).

**Live readings: straight from the board to the browser.**

```
The card becomes visible
  -> DeviceLiveController.start (one Apex callout, signed with the AWS_IoT_Relay credential)
  -> POST /device-live on the device API
       1. publishes {"operation":"LIVE","seconds":2,"minutes":15} to device/<thing>/command
       2. returns a signed WebSocket link, valid 15 minutes, that may only
          subscribe to device/<thing>/live, plus the latest stored reading
  -> the card connects to AWS IoT over MQTT on a WebSocket and subscribes
Board: a reading to device/<thing>/live every 2 s for 15 min,
  on top of its stored reading every 30 s
The card calls start again every 10 min while visible
Tab hidden or card closed -> the card disconnects; the board stops by itself
  when its 15 minutes run out
```

The live readings never pass through Salesforce, Lambda or a database: AWS
IoT hands each one from the board to every card subscribed to it. No rule
reads `device/+/live`, so nothing stores them. The stored readings carry on
exactly as before.

The link is a credential until it expires, so it is scoped tightly: one
client ID, subscribe and receive on one board's live topic, no publishing,
15 minutes. Nothing logs it, in the Lambda, in Apex or in the browser. The
firmware side is in [firmware/README.md, Live mode](../firmware/README.md#live-mode-readings-while-someone-watches).

## Speeds

| What | Default | Limits | Where to change it |
|---|---|---|---|
| Live reading interval | 2 s | the board takes 1 to 60 s | `LiveReadingSeconds`, `queue-relay` in `config/<env>.json` |
| How long a board stays live after the card last asked | 15 min | 1 to 30 min | `LiveMinutes`, same place |
| The card renews live mode and its link | every 10 min while visible | stays inside both 15-minute windows | `REFRESH_MS` in `deviceLiveCard.js` |
| First live reading on screen | about 2 s after the card subscribes | | |
| Stored readings | every 30 s, as before | 5 s to 24 h | `SET_TELEMETRY_INTERVAL` command |
| Fallback when the live connection fails | 3 reconnects, 2 s apart, then the stored reading every 5 s | | `deviceLiveCard.js` |
| Asset shows Online, or Offline after a clean disconnect | Dev: a second or two, one Salesforce call per event. Prod: within a minute, up to two when the queue has been quiet (batched to save API calls, [SALESFORCE-LIMITS.md](SALESFORCE-LIMITS.md#daily-api-requests)) | | `PresenceBatchWindowSeconds` and `PresenceBatchSize`, `patient-vitals` |
| Asset shows Offline after power or Wi-Fi loss | 30 to 45 s, plus the time above | | AWS IoT closes a silent connection after 1.5 times its keep-alive, and treats the board's 15 s keep-alive as its 30 s minimum |

**Why 2 seconds and not 1.** 2 s is the fastest the DHT11 gives a new value:
the Adafruit DHT library the sketch uses hands back the previous value when it
is asked again within 2 s. At 1 s the card would show every value twice, and
the board would send twice the messages for nothing. A different sensor that
measures faster can use 1 s: set `LiveReadingSeconds` to 1.

The first reading after the card opens is usually not the one the board sends
straight away: that one leaves before the card has subscribed, and AWS IoT
keeps nothing for a late subscriber. The next one, 2 s later, arrives.

## What it costs in AWS

Prices are us-east-2 list prices. Live messages are about 150 bytes, well
inside AWS IoT's 5 KB metering unit, so each counts as one message.

| Item | Rate | Cost |
|---|---|---|
| The board's live readings | 1,800 an hour at 2 s, $1.00 per million messages | $0.0018 an hour |
| Delivery to each open card | 1,800 an hour per card | $0.0018 an hour per card |
| Starting and renewing | 6 calls an hour: API Gateway, a 256 MB Lambda, STS, two DynamoDB reads, one command | under $0.0001 an hour |
| The card's connection | $0.08 per million connection-minutes | negligible |
| **One card watching one board** | | **about $0.0036 an hour: a third of a cent** |

So a board watched for a whole working day costs about 3 cents, and watched
around the clock for a month about $2.60. Each extra card watching the same
board at the same time adds half again: the board publishes once, AWS IoT
delivers to each card. When the last card closes, the board keeps sending for
what is left of its 15 minutes, at most 450 readings, then stops.

Presence costs a rule run, a few SQS requests and at most one Lambda call per
connect or disconnect: a board that reconnects a few times a day costs well
under a cent a month. Its queue costs a little even when nothing happens:
Lambda polls it while it is empty, a few hundred thousand requests a month,
which SQS's free million requests a month usually covers. Beyond the free
tier that is under 20 cents a month.

None of this changes the stored readings, which cost what
[COST-MODEL.md](COST-MODEL.md) says: about 8 cents a month per board on Prod
settings. On Dev settings a lone board costs more, about 60 to 70 cents a
month: with a 1-second batching window (`IngestBatchWindowSeconds: 1`) each of
its readings becomes its own batch and its own S3 object, and S3 requests are
two thirds of that.

## What it costs Salesforce

| Path | Salesforce work | Counts against |
|---|---|---|
| Live readings | **None.** No API call, no record, no Apex, no storage, no platform event | nothing |
| Opening the card, and every 10 min while it stays visible | One Apex call (`DeviceLiveController.start`): one SOQL query, one callout, no DML | Per-transaction limits only (1 of 100 callouts). Callouts out of Salesforce do not count against the org's daily API requests |
| Fallback, only while the live connection is down | One Apex call (`latest`) every 5 s, one callout | Same |
| Connection fields | One REST call per batch of changes, up to 100 changes a batch (10 in Dev, where most batches hold one): one SOQL query, one update. A batch with boards coming online whose case alert is on, or was turned off while they were away, adds up to one query, one insert of `CASE_ALERT` Device Commands and one send job | The daily API request allocation (15,000 a day in a Developer Edition). A board that reconnects a few times a day costs a few calls a day; none while boards stay connected |
| Storage | Three fields on the Asset | No new records |

In the browser, the card handles one small message every 2 seconds and
redraws a few numbers; Salesforce's servers do nothing per reading. A hidden
tab sends nothing at all: the card disconnects and stops its timers until you
come back.

## Setting it up

The pieces ship with the rest of the project; this is what to check.

1. **Deploy Salesforce first.** It adds the three fields,
   `DeviceConnectionService`, `DeviceLiveController`, the card and the CSP
   Trusted Sites. Until `DeviceConnectionService` exists, every presence batch
   fails: AWS retries it, moves it to `cloud-agentic-iot-device-presence-dlq`
   and the `cloud-agentic-iot-device-presence-dead-letters` alarm fires.
   Deployed in the other order, redrive that queue once Salesforce is in.
2. **Deploy AWS.** The `patient-vitals` stack carries the presence rule, queue
   and Lambda. The `queue-relay` stack carries `POST /device-live`, the role
   behind the card's link, and the device policy line that lets a board
   publish to `device/<thing>/live`.
3. **Flash the boards** with the current firmware (`scripts/firmware.sh
   flash patient-monitor`, once per board). Later builds reach them over the
   air: in an AWS project ([why](INSTALL-GUIDE.md#aws-project-or-regular-account)),
   `scripts/ota.sh try Dev patient-monitor`; through the pipelines, a release.
4. **Permissions.** People who use the card need the **Device Platform Admin**
   permission set and **External Credential Principal Access** to the
   AWS_IoT_Relay principal, the same access re-provisioning needs
   ([Detailed Install Guide, step 7 part d](INSTALL-GUIDE.md#step-7)).
   The integration user that the Lambdas sign in as needs **Device
   Integration**, which now includes `DeviceConnectionService` and edit
   access to the three fields.
5. **Region.** The card connects to `wss://<your endpoint>.iot.<region>.amazonaws.com`.
   CSP Trusted Sites for `us-east-2` and `ca-central-1` ship with the project.
   For another Region add one in Setup, Trusted URLs (formerly CSP Trusted
   Sites): URL `wss://*.iot.<region>.amazonaws.com`, context `connect-src`.

## When something looks wrong

| You see | Likely cause | Check |
|---|---|---|
| *Waiting for the board...* | The board is offline, or the `queue-relay` stack predates the `/live` policy line | The serial console prints `live: every 2 s for 15 min` when the card opens. If it does not, check `aws: connected, patient-monitor v1.1.0` after a restart |
| *Sensor: DHT read failed* or *no sensor* on an Internal Device | A card from before Dec 2: the ticket gauge has no DHT11, so this is expected. The card now hides the sensor rows for an Internal Device | Deploy Salesforce again (`scripts/deploy-salesforce.sh Dev`). The serial console says `DHT11: no sensor answers` once |
| *Live connection unavailable; showing stored readings every 5 s* | The browser could not keep a WebSocket to AWS IoT: no Trusted URL for the Region, or a network that blocks it | The browser console shows a CSP error naming `wss://...iot...` |
| *Live status is unavailable. Salesforce could not reach the device API...* | No principal access to the AWS_IoT_Relay external credential, or the device API is unreachable | Re-provisioning the same Asset fails the same way |
| *...has no device-live route yet* | The `queue-relay` stack is older than this feature | Deploy it |
| *This device has no AWS IoT Thing yet* | The Asset was never provisioned | Provision it first |
| Connection says *Not reported yet* | No connect or disconnect since presence was deployed, or Salesforce did not take the change | Restart the board: it reconnects and should show Online within seconds. Otherwise search `/aws/lambda/cloud-agentic-iot-device-presence` for `No Asset changed for a Thing` (the Asset's Thing ARN does not match, often another Region or account) and look at `cloud-agentic-iot-device-presence-dlq` |
| Still Online right after unplugging the board | AWS IoT notices a silent board only when its keep-alive runs out | Wait up to a minute: 30 to 45 s for AWS IoT, plus the presence queue |

The presence Lambda logs one summary line per batch, `Connection changes sent
to Salesforce`, with how many events it dropped and why, how many Assets
changed and how many changes Salesforce skipped as older than what the Asset
shows. Rule delivery errors go to
`/cloud-agentic-iot/iot-rule-errors/device-presence`. The device-live Lambda
logs one `live view` line per request, never the link.

## Why it is built this way

The brief was to see, on the Asset, whether a board is online and what it is
sending, without creating records and without spending Salesforce limits,
CPU or memory, and to see readings as fast as the board can usefully send
them.

- **Polling Salesforce records** every second would write a record per
  reading per board and spend API calls and storage, the opposite of the
  brief.
- **Platform events or Data Cloud** would still push every reading through
  Salesforce, with their own allocations and costs, for a value nobody keeps.
- **Streaming all the time** at 2 s, card open or not, costs a few dollars a
  month per board in AWS messages for readings nobody watches. Streaming
  only while a card is open costs the same per hour but only for the hours
  someone looks.
- **The browser talks to AWS IoT directly**, with a short, narrow credential
  that Salesforce asks for once every 10 minutes. AWS IoT already does
  fan-out to many subscribers; Salesforce only decides who may watch.
- **Connection comes from AWS IoT's own events**, not from the readings: a
  board that is connected but not sensing still shows Online, and the card's
  sensor line says what is wrong.

<a id="silent-devices"></a>

## Silent devices: no readings for X minutes

Online is not the same as working. A monitored device whose sensor stops
answering stays connected and `Online`: the board is fine, it just has nothing
to send, so it sends no stored reading. And a board that loses power goes
`Offline`, which shows on the Asset but asks nobody to act. Either way, what
the device watches is no longer watched, and a quiet device looks like a calm
one. So a monitored device that sends no reading for a set number of minutes
gets **one Case**, `No readings for <N> min from <device>`, Origin
`Silent Device Rule`, in the same queue as the temperature alert (so the ward
board counts it).

**What the Case says first** is what to check, from the Asset's connection:

| Connection | Likely cause | The Case says |
|---|---|---|
| `Offline` | Power, Wi-Fi or the network | Offline since when, and AWS IoT's reason (`CONNECTION_LOST`, `MQTT_KEEP_ALIVE_TIMEOUT`): check its power, Wi-Fi and cable |
| `Online` | The sensor or its wiring | The board is up but sends no readings: check the sensor and its wiring, then restart it from Device Commands |

**Noise.** One Case per silent episode, never a reminder: while a device's
Case from this rule is open, no second one opens, so a device that comes and
goes adds nothing to the queue. Close the Case once the device reads again;
the next silence after that opens a new one. An Internal Device (the ward
board) sends no readings and is never watched. A device that has never sent a
reading is not watched until its first one. When readings back up in AWS
(the `cloud-agentic-iot-telemetry-falling-behind` alarm), every device would
look silent, so the check reports nobody until the backlog clears. A
site-wide outage reaches the org over several runs, oldest silence first
(`SilentDeviceMaxAlertsPerRun`), not as one burst.

**Set the minutes** in `config/<env>.json`, then deploy AWS.
`SilentDeviceMinutes` is there twice and both must say the same, under
`stacks.patient-vitals` (which stamps each device) and `stacks.device-silence`
(which runs the check); the checks fail when they differ. The other three
settings are under `stacks.device-silence`. Nothing changes in Salesforce or
on the board.

| Setting | Dev | Prod | Meaning |
|---|---|---|---|
| `SilentDeviceMinutes` | 10 | 30 | No reading for this long opens a Case. `0` turns the check off. Keep it many readings long (the board sends every 30 s) |
| `SilentDeviceCheckMinutes` | 2 | 5 | How often the check runs |
| `SilentDeviceScanSegments` | 1 | 16 | Parallel reads per run, for a large fleet |
| `SilentDeviceMaxAlertsPerRun` | 200 | 2000 | Most devices sent to Salesforce per run |

**How soon.** A device is reported no earlier than `SilentDeviceMinutes`
after its last reading, and at most a third of that plus one check interval
later: 10 to about 15 minutes in Dev, 30 to about 45 in Prod.

**How it works.**

1. `patient-vitals` keeps, on each device's STATE item in DynamoDB, when AWS
   IoT last received a reading (`LastReadingAt`) and when the device counts as
   silent (`SilentAt`). It rewrites them only once the stored time is a third
   of the window old, not on every reading: at 30 s readings and a 30 minute
   window, one write in 20 readings. `SilentAt` allows for that step, so a
   device is never reported early.
2. `SilentWatch` puts the item in a sparse index, `SilentIndex`, which holds
   only devices that are watched and not yet reported (about 100 bytes each),
   never the readings Dev keeps in the same table.
3. Every `SilentDeviceCheckMinutes`, `device-silence` reads that index for
   devices past their `SilentAt` and calls `DeviceSilenceService` (invocable
   Apex) once per 200 of them. Salesforce opens the Case unless one is open.
4. The device is then marked reported (`SilentAlertedAt`) and leaves the
   index, but only if no reading arrived in the meantime. A call Salesforce
   refuses leaves its devices unmarked, so the next run sends them again.
5. When readings come back, `patient-vitals` puts the device back in the
   index and logs `Readings resumed after a silent-device alert`.

**Try it.** In Dev, unplug the DHT11 from the monitored device, or its
power. Within 10 to 15 minutes a Case `No readings for 10 min from
PatientExternalESP32` opens in Care_Team_Queue, and the ticket gauge counts
it. Plug it back, close the Case. In the terminal:

```bash
aws logs tail /aws/lambda/cloud-agentic-iot-device-silence --since 30m
```

**Measured by.** Each run logs `Silent-device check done` with its counts and
sends three CloudWatch metrics in the `CloudAgenticIoT` namespace:
`SilentDevices`, `SilentCasesOpened`, `SilentAlertsFailed`. The Business
Value dashboard counts these Cases as alerts, with their time to close. The
alarm `cloud-agentic-iot-device-silence-errors` fires when the check itself
fails three runs in a row, since a check that fails quietly is a silent
failure of its own.

**What it costs.**

| | 1 device (Dev) | 10,000 devices | 1,000,000 devices (Prod settings) |
|---|---|---|---|
| Watch writes (table + index, $0.625 per million) | about $0.02 a month | about $54 a month | about $5,400 a month |
| Index reads (every run) | under $0.01 a month | under $1 a month | about $16 a month |
| `device-silence` runs (Lambda) | free tier | free tier | under $1 a month |
| Salesforce | one API call per 200 silent devices, none when all read | same | same |

Per device that is about half a cent a month at Prod settings, against six
to nine cents for the readings it watches (AWS IoT messaging). It scales with the
fleet and with how often the watch is refreshed, so a longer
`SilentDeviceMinutes` costs less: 60 minutes halves it. Prices are
US East on-demand DynamoDB ([pricing](https://aws.amazon.com/dynamodb/pricing/on-demand/)).

**Why not the other ways.** The Data Cloud insight `Room_Device_Silence__cio`
already gives each device's last reading, but it refreshes hourly, spends
Data Cloud credits and opens nothing. Writing the time on every reading would
be one DynamoDB write per reading (33,000 a second at a million devices).
Scanning the table would read Dev's stored readings on every run. AWS IoT
Device Defender's `messages-sent` metric could watch traffic instead, at
about $0.002 a device a month ([pricing](https://aws.amazon.com/iot-device-defender/pricing/)),
but it counts every message, live readings and command answers too, so a
board with a dead sensor that is being watched live would not count as silent.

## Where the code is

| Piece | Files |
|---|---|
| Board | `firmware/libraries/CloudAgenticDevice/src/CloudAgenticDevice.cpp` (`setLive`, `publishLive`), `DeviceTiming.h` (the limits), [firmware/README.md](../firmware/README.md#live-mode-readings-while-someone-watches) |
| Presence | `lambda/device-presence/`, the presence section of `lambda/patient-vitals/cloudformation.yaml`, `force-app/main/default/classes/DeviceConnectionService.cls` |
| Live link | `lambda/device-live/`, `LiveViewerRole` and the device policy in `lambda/queue-relay/cloudformation.yaml`, `force-app/main/default/classes/DeviceLiveController.cls` |
| Card | `force-app/main/default/lwc/deviceLiveCard/` (`mqtt.js` is a small MQTT 3.1.1 client for the browser) |
| Silent devices | `lambda/patient-vitals/index.js` (`silenceWatch`), `lambda/device-silence/`, `lambda/device-silence/cloudformation.yaml` (its own stack), the `SilentIndex` in `lambda/patient-vitals/cloudformation.yaml`, `force-app/main/default/classes/DeviceSilenceService.cls` |
| Checks that keep them in step | `test/firmware/contract.test.js` (topics, limits, the `live-` prefix), `test/lambda/device-presence.test.js`, `test/lambda/device-live.test.js`, `test/lambda/live-viewer-role.test.js`, `test/lwc/device-live-mqtt.test.js`, `test/lambda/device-silence.test.js`, `DeviceSilenceServiceTest.cls` |

---

[← Docs home](index.md) · [Start here](START-HERE.md) · [Quick Install Guide](INSTALL.md) · [Troubleshooting](TROUBLESHOOTING.md)
