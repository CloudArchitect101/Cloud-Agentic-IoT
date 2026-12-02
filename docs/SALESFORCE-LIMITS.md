# Salesforce limits at 1, 10,000 and 1,000,000 devices

Does one production Salesforce org, with a **single Salesforce licence**, keep up with a fleet of a million devices? This page answers that from the code, limit by limit, and shows what AWS costs at each size. A model in `test/load/salesforce-limits.js` produces every table here, and `test/load/salesforce-limits.test.js` fails the pull request checks when the page and the model disagree or when a tier stops fitting. Run `npm run limits` to print the tables again. Checked on 2026-12-02.

**The short answer.** Yes for API calls. A million devices use about **49,000 of the 101,000 daily API requests** a one-licence Enterprise org gets (49%), 10,000 devices about 21,000 (21%), one device about 165, nearly all from people using Slack. They fit because readings never go to Salesforce and everything that does goes in batches of up to 200 records per call. Without batching, a million devices would need 4.7 million calls a day, 47 times the allocation. Two other limits need work before a million devices: **data storage** (fix: keep each device's current state on its Asset, not a 90-day history) and **Data Cloud credits** if raw readings were streamed there (Prod does not stream them). Both are below.

The *Daily API Requests* of 438 of 15,000 on a new Developer Edition org's Home page is set-up activity: deploys poll their status every few seconds, and the CLI, Slack and the Agentforce platform sign in. It is not what devices use. A Developer Edition org has a fixed 15,000 a day, whatever its licences.

## The org this page sizes

- **Production Enterprise Edition with one Salesforce licence.** Its allocation is 100,000 + 1 × 1,000 = **101,000 API requests a day**. Unlimited and Performance give 5,000 per licence: 105,000. Each extra Salesforce licence adds 1,000 (Enterprise) or 5,000 (Unlimited), and Salesforce sells API add-ons on top.
- **No patient portal users.** Community Plus and other portal licences are left out for now. Portal page loads would add their own calls (one when the page opens and six an hour while visible, [SCALING.md](SCALING.md#salesforce-api-calls-per-device)).
- **Prod settings** from `config/Prod.json`: a reading every 30 seconds, reminders every 60 minutes, alert repeats every 12 hours.

## What calls Salesforce

Only these paths count against *Daily API Requests*:

| Path | Sends | Batched |
| --- | --- | --- |
| `salesforce-sync` → `Patient_Vitals__c` | A state change, a clinical reminder while AT_RISK or CRITICAL, a temperature alert crossing | Up to 1,000 records an invocation, 200 per sObject Collections upsert |
| `device-presence` → Asset Online / Offline | A board connects or disconnects | Up to 1,000 events an invocation, latest per board wins, 200 boards per call |
| `device-command-ack` → Device Command | A board answers a command a person or agent sent | Up to 10 per call |
| Slack slash commands | A person asks | A few calls each |

What does not count: the readings themselves (they stay in AWS: S3, DynamoDB, the live card's MQTT link), every Lightning page and its Apex, every callout from Salesforce to AWS (live card, commands, provisioning, re-arm, the Home cost card), Agentforce agents and their actions inside Salesforce, Data Cloud's S3 data stream, and OAuth token requests.

## Assumptions

What the code decides is measured: running the real `patient-vitals` and `salesforce-sync` code over 10,000 simulated boards with Prod settings (`test/load/fleet-simulation.js`) sends **2.74 records per device per day** to Salesforce. What people and boards do is assumed, and each assumption is one line in `ASSUMPTIONS` in the model:

| Assumption | Value |
| --- | --- |
| Reading interval | 30 seconds (2,880 a day), `config/Prod.json` |
| Devices AT_RISK / CRITICAL at any time | 2% / 1%, reminded every 60 minutes |
| State changes per device | 2 a day |
| Temperature alert crossings | 1% of devices a day (each opens a Case, which a person later closes) |
| Dropped connections | 1 a day per device (a disconnect and a connect) |
| Device commands | 200 a day for the whole org (people and agents send them, not devices) |
| Slack slash commands | 50 a day for the whole org, 3 calls each |
| Browser tabs with the live queue card open | 1, all day |
| `Patient_Vitals__c` kept | 90 days (`Vitals_Retention_Days__c`), Cases 90 days |

## Daily API requests

| Per day, Prod settings | 1 device | 10,000 devices | 1,000,000 devices |
| --- | ---: | ---: | ---: |
| Records to `Patient_Vitals__c` (state changes, reminders, alerts) | 3 | 27,460 | 2,746,000 |
| API calls: `salesforce-sync` | 3 | 17,445 | 33,756 |
| API calls: `device-presence` (Online / Offline) | 2 | 3,000 | 14,880 |
| API calls: `device-command-ack` (whole org) | 10 | 200 | 200 |
| API calls: Slack slash commands (whole org) | 150 | 150 | 150 |
| **Daily API Requests, total** | **165** | **20,795** | **48,986** |
| Share of Enterprise, 1 licence (101,000) | 0.2%, fits | 21%, fits | 49%, fits |
| Share of Unlimited, 1 licence (105,000) | 0.2%, fits | 20%, fits | 47%, fits |
| Same events with no batching (one call each) | 165 (0.2%) | 47,810 (47%) | 4,746,350 (4,699%) |
| API calls per 1,000 devices | - | 2,080 | 49 |
| First contact, once in a fleet's life | 1 call | 50 calls | 5,000 calls |

**Why a quiet queue still costs calls.** Lambda hands a function a batch when the batch is full or its batching window has passed. When records trickle in, each window can deliver a batch of one, so the model counts, pessimistically, up to one call per window per concurrent poller, on top of one call per 200 records. At 10,000 devices that floor is most of the `salesforce-sync` number. At a million it is a third.

**What this pull request changed in `config/Prod.json`** to keep that floor low (Dev is unchanged):

| Setting | Was | Now | Floor of calls a day | Cost |
| --- | --- | --- | --- | --- |
| `SyncMaxConcurrency` | 5 | 2 | 43,200 → 17,280 | Two writers still clear 1,000 records in a few seconds, against about 32 records a second at a million devices. A backlog, such as a million devices' first contact, drains at two fifths of the old speed |
| `PresenceBatchWindowSeconds` | 10 | 60 | 17,280 → 2,880 | An Asset's Online / Offline updates within about a minute instead of 10 seconds. The live card shows the board's connection from AWS at once |
| `PresenceBatchSize` | 100 | 1,000 | | Fills the 200-board calls, and a quick reconnect inside a minute becomes one update |

Before the change a million devices came to about 97,000 calls by this model, 96% of the allocation, and 10,000 devices to about 45,000; after it, about 49,000 and 21,000.

## Other Salesforce limits

| Per day, Prod settings | Allocation (1 licence) | 1 device | 10,000 devices | 1,000,000 devices |
| --- | --- | ---: | ---: | ---: |
| Platform events published (`Queue_Depth_Change__e`) | 250,000 an hour | 1 | 200 | 20,000 |
| Platform event deliveries to the queue card (empApi, 1 tab) | 25,000 (Enterprise), 50,000 (Unlimited) | 1 (<0.1%) | 200 (0.8%) | 20,000 (80%) |
| Async Apex jobs (re-arm, queue relay) | 250,000 | 2 (<0.1%) | 300 (0.1%) | 30,000 (12%) |
| Salesforce calls open at once (most) | 25 running 20 s or more | 6, each a second or two | 6, each a second or two | 6, each a second or two |
| Data storage at steady state (90-day window) | 10 GB + 20 MB | 1 MB (<0.1%) | 4.8 GB (47%) | 475 GB (4,741%, **over**) |
| Data Cloud credits a year if every reading were exported (Prod: off) | 250,000 free | 2,102 | 21,024,000 (**over**) | 2,102,400,000 (**over**) |
| Data Cloud credits a year for hourly rollups instead | 250,000 free | 18 | 175,200 | 17,520,000 (**over**) |

- **Platform events.** `CaseQueueMonitorService` publishes one `Queue_Depth_Change__e` each time a transaction opens or closes Cases in a queue. Apex trigger subscribers do not count toward delivery; the live queue card (empApi) does, once per open tab. At a million devices, 10,000 alert Cases a day opened and closed come to about 20,000 deliveries for one tab: 80% of Enterprise's 25,000. **Fix before then:** publish only when a queue's intensity band changes rather than on every count, or have the card read the count when it opens. Either takes deliveries to a few hundred a day.
- **Async Apex.** `RoomTemperatureRearmJob` (one per closed alert Case) and `QueueDepthRelayQueueable` (one per depth change, when a ward board follows the queue). 12% at a million.
- **Data storage is the limit that breaks first.** Most records count as 2 KB. A one-licence org has about 10 GB. At 10,000 devices the 90-day `Patient_Vitals__c` window uses about half of it; at a million it would need 475 GB. **Fix before 100,000 devices:** keep each device's current state on its Asset (one record per device, which exists anyway) and stop keeping vitals history in Salesforce. History stays in the S3 archive and, if wanted, Data Cloud. A million Assets and 90 days of Cases come to about 3.6 GB.
- **Data Cloud.** Prod exports nothing (`DataCloudExport` false). Exporting every reading, as Dev does for the demo, is 2,000 credits per million rows: about 2,100 credits a year for one device, but 21 million for 10,000. **For a real fleet:** export one row per device per hour (the insights are hourly and daily anyway), which fits the free credits up to about 10,000 devices, or leave readings in AWS and read them with Data Cloud's zero-copy federation, 70 credits per million rows a query actually reads.
- **People are the real limit on Cases.** 10,000 alert Cases a day at a few minutes each is about a hundred people, so a fleet that size has a hundred licences, and each adds 1,000 API requests a day (Enterprise) to the allocation.

## When every device runs hot

The arm demo sets the alert temperature to 30 C, so a device worn under the arm stays above it all day. Each one sends its crossing and then one safety repeat every 12 hours; closing its Case re-arms it. If every device in the fleet were worn like that, with the alert rule on:

| Every device hot all day (arm demo, alert rule on) | 1 device | 10,000 devices | 1,000,000 devices |
| --- | ---: | ---: | ---: |
| Records to `Patient_Vitals__c` | 5 | 47,360 | 4,736,000 |
| **Daily API Requests, total** | **167** | **20,915** | **60,926** |
| Share of Enterprise, 1 licence | 0.2%, fits | 21%, fits | 60%, fits, watch it |

## AWS cost

| AWS a month (US East list prices) | 1 device | 10,000 devices | 1,000,000 devices |
| --- | ---: | ---: | ---: |
| As built (Basic Ingest, SQS) | $3 | $773 | $77,003 |
| With Kinesis for telemetry (SCALING.md lever 2) | $3 | $373 | $37,003 |
| Per device | $3.08 | $0.077 | $0.077 |

The same per-device figure as [COST-MODEL.md](COST-MODEL.md) (§2) and [SCALING.md](SCALING.md#monthly-cost), plus about $3 a month of CloudWatch logs and alarms per account. Readings every 60 seconds instead of 30 halve every line except connectivity. The Salesforce path adds nothing measurable: `salesforce-sync`, `device-presence` and `device-command-ack` run tens of thousands of short invocations a day at a million devices, under a dollar a month. At a million devices, raise the AWS IoT Core quotas in [SCALING.md](SCALING.md#aws-quotas-to-raise-first) first.

## KPIs to watch

| KPI | Target | Where |
| --- | --- | --- |
| Daily API requests per 1,000 devices | Under 100 at fleet scale (the model: 49 at a million) | Home page, *Platform cost and limits*; Setup → *Company Information*; `sf org list limits` (`DailyApiRequests`) |
| Share of the daily API allocation | Under 50% (the Home card turns amber at 50%, red at 80%) | Same |
| `salesforce-sync` and `device-presence` invocations a day | At or below the model's call counts | CloudWatch, Lambda → Invocations |
| Data storage | Under 80% | Setup → *Storage Usage*; the Home card |
| Platform event deliveries | Under 50% of the daily allocation | `sf org list limits` (`DailyDeliveredPlatformEvents`) |
| AWS per device a month | About $0.08 | The Home card's AWS spend ÷ devices |

The cost they stand for: Salesforce sells API capacity, platform event deliveries, storage and Data Cloud credits as add-ons, so the target for each is the number that never needs one.

## Check it yourself

```bash
npm run limits                                   # the tables on this page
node test/load/salesforce-limits.js --devices 250000
node --test test/load/salesforce-limits.test.js  # fails if a tier stops fitting or this page is stale
```

Change an assumption in `ASSUMPTIONS` or a setting in `config/Prod.json`, run the first command, and paste the tables here; the test checks that you did.

## Sources

Checked on 2026-12-02.

- API allocation, what counts, concurrent long-running requests: [API Request Limits and Allocations](https://developer.salesforce.com/docs/platform/salesforce-app-limits-cheatsheet/guide/salesforce-app-limits-platform-api.html); add-ons and the soft limit: [API Limits and Monitoring Your API Usage](https://developer.salesforce.com/blogs/2024/11/api-limits-and-monitoring-your-api-usage) (Salesforce Developers Blog)
- Platform events: [Default Platform Event Allocations for Event Publishing and Delivery](https://developer.salesforce.com/docs/platform/platform-events/guide/platform-events-limits-default.html)
- Async Apex executions: [Execution Governors and Limits](https://developer.salesforce.com/docs/atlas.en-us.apexcode.meta/apexcode/apex_gov_limits.htm)
- Data storage: [Data and File Storage Allocations](https://help.salesforce.com/s/articleView?id=sf.overview_storage.htm)
- Data Cloud credits: [Data Cloud Platform Services Rate Sheet](https://www.salesforce.com/en-us/wp-content/uploads/sites/4/documents/platform/data-cloud-platform-services-rate-sheet.pdf) (July 2025)
- AWS prices: the sources in [SCALING.md](SCALING.md#sources)

---

[← Docs home](index.md) · [Start here](START-HERE.md) · [Scaling to a million boards](SCALING.md) · [Troubleshooting](TROUBLESHOOTING.md)
