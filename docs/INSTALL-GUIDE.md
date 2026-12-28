# Detailed Install Guide

> [!TIP]
> New here? [Start here](START-HERE.md) shows which guide to follow. The [Quick Install Guide](INSTALL.md) is the one list of commands; this page explains them.

<a id="quick-install-explained"></a>

This page has the same steps as the [Quick Install Guide](INSTALL.md), with the same numbers and titles, from 0 to 14. The Quick Install Guide says what to paste. This page says what each step builds in AWS and Salesforce, how it works under the commands, which design was chosen and what else was considered, and what it means for security, scale and cost. It quotes a command only where the command needs explaining. When a step shows something else than the Quick Install Guide says, see [If a Quick Install Guide step goes differently](TROUBLESHOOTING.md#install-steps).

Every step below ends with a link back to the same step in the Quick Install Guide.

<a id="step-map"></a>

| # | Step | What it builds |
|---|---|---|
| [0](#step-0) | [Order the parts and print the cases](#step-0) | Two devices: the monitored device (arm cuff) and the corp ticket gauge (desk gauge with a bell) |
| [1](#step-1) | [Install the tools](#step-1) | The command-line tools every later step drives |
| [2](#step-2) | [Create the AWS project and the Salesforce org](#step-2) | A spend-limited AWS project and a free Developer Edition org |
| [3](#step-3) | [Turn on the org's features](#step-3) | The org features that accept terms or can't be turned off again |
| [4](#step-4) | [Clone and sign in](#step-4) | The repo on your computer, and both CLIs signed in without a stored key |
| [5](#step-5) | [Make the Slack app](#step-5) | The Slack workspace and app the slash commands come from |
| [6](#step-6) | [Deploy everything in one run](#step-6) | Every AWS stack, all Salesforce metadata, the permission sets and the staff agent |
| [7](#step-7) | [Let Salesforce call AWS](#step-7) | The one signed credential every Salesforce to AWS call uses |
| [8](#step-8) | [Slack](#step-8) | `/patient-status` and the Patient Care Agent in Slack |
| [9](#step-9) | [Data Cloud](#step-9) | Every reading in Data Cloud, for history and trends |
| [10](#step-10) | [Patient portal with Enhanced Chat](#step-10) | A React site for patients with a verified chat to its own agent |
| [11](#step-11) | [MCP servers](#step-11) | Your devices as tools for Claude Code, and Espressif's catalogs in both agents |
| [12](#step-12) | [Add the boards](#step-12) | Each board's identity in AWS IoT, its firmware and its Wi-Fi |
| [13](#step-13) | [Check that it works](#step-13) | Proof that every hop of the loop works |
| [14](#step-14) | [Dev and Prod pipelines](#step-14) | Two environments deployed by GitHub Actions |

To remove an install and start again from nothing: [Uninstall](#uninstall).

## The system you are installing

**The loop in one sentence.** A sensor on a board sends a reading, AWS takes it in and decides whether it matters, Salesforce stores what someone must act on and opens a Case, an agent helps the care team decide what to do, and the decision travels back out to move a motor on a desk. [How the pieces connect](HOW-IT-CONNECTS.md) draws it chapter by chapter, and the [architecture overview](ARCHITECTURE-OVERVIEW.md) draws the services.

**The path of one reading**, which most steps below add a piece to:

1. The board publishes a reading every 30 seconds to AWS IoT Core over MQTT with TLS, signed in with its own certificate (step 12).
2. AWS IoT **Basic Ingest** hands it straight to the IoT rule `cloud_agentic_iot_patient_vitals`, skipping the message broker, which is why AWS does not bill it as a message ([SCALING.md](SCALING.md#levers-in-order-of-effect)).
3. The rule puts it on an SQS telemetry queue, and the `patient-vitals` Lambda takes the queue in batches.
4. `patient-vitals` keeps each board's current state in DynamoDB, writes every reading to the S3 archive (and a CSV copy for Data Cloud, step 9), and passes on only what changed: a state change, a reminder, or a crossing of the board's alert temperature (40 C by default) temperature alert threshold.
5. A second queue and the `salesforce-sync` Lambda write those few readings to `Patient_Vitals__c` in Salesforce, signed in as the integration user (step 6).
6. A trigger opens a Case in `Care_Team_Queue`, and the corp ticket gauge, which follows that queue, starts to sweep and ring (step 12b).
7. Every call from Salesforce back to AWS (a command, provisioning, the live card, the spend card, the agent's procedure search) goes through one signed named credential, `AWS_IoT_Relay` (step 7), to API Gateway, and from there to a board through the `device-command` Lambda and its guardrails (step 11).

**Rules every step follows.** They explain most of the choices below:

| Rule | What it means for the install |
|---|---|
| The pipeline runs the same scripts you do | `scripts/install.sh` in step 6 only chains `check.sh`, `deploy-aws.sh`, `deploy-salesforce.sh` and the rest, which GitHub Actions runs in step 14. A green run on your laptop predicts a green pipeline ([DEVELOPMENT.md](DEVELOPMENT.md)) |
| Nothing secret in the repo, the firmware or a chat | Keys are typed hidden into a terminal or into Setup. `.gitignore` keeps `*.key` and `*.crt` out of Git, a test fails if a template creates an IAM user or key, and the firmware carries no certificate or Wi-Fi ([DEVICE-IDENTITY.md](DEVICE-IDENTITY.md)) |
| Numbers are configuration, not code | Batch sizes, thresholds, retention and rate limits live in `config/Dev.json` and `config/Prod.json` and in custom metadata, so Dev and Prod differ only there. `test/config/environments.test.js` fails when a key is not a parameter of its template |
| Every part is safe to run again | Each script checks what exists before it creates anything, so a step that stopped halfway is fixed by running it again |
| Least privilege by default | Each identity (the board, the integration user, the caller IAM user, Data Cloud's reader, the MCP server) can do one job and nothing else, and each step below says what that job is |

<a id="why-these-stay-manual"></a>

**What stays by hand, and why.** The Quick Install Guide has Setup clicks between its commands. Each one is there for a reason that a script can't remove:

| By hand | Step | Why it is not automated |
|---|---|---|
| Creating the AWS project, the org and the Slack workspace | 2, 5 | Billing identity, sign-up and terms belong to a person |
| Turning on Einstein, Agentforce, Person Accounts, Digital Experiences, Omni-Channel and Messaging | 3 | Each accepts terms or can't be turned off. The settings that switch Einstein and Agentforce on are documented for scratch orgs, not for deploying to an existing org ([SETUP.md §2.1](SETUP.md#21-create-the-org-and-secure-the-admin)) |
| The integration user, its External Client App and the chat certificate | 5 | Each holds something only this org can make: a username in your domain with its own licence, a consumer key Salesforce generates on save, a private key that never leaves Salesforce |
| The caller IAM user, its access key and the role ARN in the external credential | 7 | The deploy identities may not create IAM users or access keys (`NoBillingNoUsers` in [`scripts/aws-project-policy.json`](../scripts/aws-project-policy.json)), and Salesforce stores the key and the ARN as credentials, not as metadata a file can carry |
| Connecting Slack and installing the agent in it | 8 | It lives in Slack's console and needs the workspace owner |
| The Data Cloud connection, data stream and mapping | 9 | The connection holds a credential, and Data Cloud metadata moves between orgs as a data kit built in an org first ([DATA-CLOUD.md](DATA-CLOUD.md#why-the-data-cloud-side-is-not-in-force-app)) |
| The chat deployment, user verification, agent user and guest access | 10 | Salesforce keeps them out of metadata, or they hold org-specific Ids |
| Registering Espressif's MCP servers and adding their actions | 11 | The Agentforce Registry is Setup clicks today |
| A board's first flash over USB | 12 | A blank ESP32 has no network stack: over-the-air updates work only once this firmware runs |
| Approving a Prod deploy and promoting a release to the whole fleet | 14 | They are deliberate human checkpoints |

## The name and the resume lines

**The name `test-cloud-agentic-iot`.** The Quick Install Guide calls the AWS CLI profile and the Salesforce CLI org alias `test-cloud-agentic-iot`, so every block pastes as it is. The name lives only on your computer: no AWS resource or Salesforce record is named after it (bucket names use the account ID and Region), so two people using the same name never collide. Any name of letters, digits and `-` works. Every `sf` command names its org with `--target-org "$NAME"`, so a command always goes to that org, never to whichever org the CLI last used. `test/config/install-doc.test.js` fails the checks when a block in the Quick Install Guide leaves the org out.

**What a new terminal keeps** (the resume lines):

| What | After a restart |
|---|---|
| `NAME`, `AWS_PROFILE`, `SF_TARGET_ORG` (step 4) | **Gone.** Run the resume lines |
| `sf` org login (step 4) | Kept on disk. Nothing to do |
| `aws login` session (step 4) | Kept on disk for some hours. On a new day, run `aws login --profile "$NAME"` once |
| Variables set inside one command block (`ACCOUNT`, `LIMIT`, `EMAIL`, `STACK`, `CALLER`, `ROLE_ARN`, `INTEGRATION_USER`, `MEMBER`, `AGENT_USER`, `PATIENT_USER`, `CRT`, `BUNDLE`, `MCP_URL`, `REGION`, `MY_DOMAIN`) | Used only in that block. In a new terminal, run the whole block again |
| Pipelines (step 14): `AWS_PROFILE=iot-dev`, `SF_TARGET_ORG=iot-dev-admin` | **Gone.** Run their `export` lines again |
| Files you made: keys in `scripts/`, the portal key in `~/Downloads` | Kept. Nothing to do |

<a id="step-0"></a>

## 0. Order the parts and print the cases

**What it builds.** Two physical devices that run the same firmware but play different roles. The **monitored device** (`PatientExternalESP32`) is an arm cuff with a DHT11 temperature and humidity sensor and a servo: its sensor measures whatever it sits on (in the demo, under an arm; it could as well be a fridge or a room), and its servo sweeps while the reading is at or above its alert temperature (40 C by default; 30 C for the arm demo). The **corp ticket gauge** (`CompanyInternalESP32`) has a servo and a bell and no sensor: its needle sweeps and rings the bell while the care team's queue has open Cases.

**Why these parts.** Each is chosen for the code and the cases in this repo:

- The 38-pin ESP-WROOM-32 board (about 55 x 28 mm) fits the hub's board bay and the gauge's cradle. The firmware reads the DHT11 on P4 and drives the servo on P5.
- The DHT11 is the **bare 4-leg** part, not one on a breakout board, because the cuff's sensor pocket is shaped for it. The bare part needs a 10 kΩ pull-up between legs 1 and 2, which is why a soldering iron is on the list; nothing else is soldered.
- The SG90 is a **positional** servo (0 to 180°), not a continuous-rotation one. The firmware sweeps it like a gauge needle, faster as the queue deepens, which reads clearly on camera. A continuous-rotation FS90R also works with `#define CONTINUOUS_ROTATION_SERVO` ([CHAPTERS.md, chapter 03](CHAPTERS.md#03--physical-case-queue-indicator)).
- The packs hold spares: a DHT11 can fail after weeks of use, and three sensors cost less than one replacement shipped.
- Both boards run from one 2-port USB charger with a cable each, and the same cables flash them in step 12. Cables, charger and soldering iron are in the optional list because most readers already own them.
- The bell is printed with the cases (`gauge-printed-bell`, on the 32 mm hanger), so the gauge works with no metal bell, but plastic only ticks. The optional metal bell is iron, 36 mm across, open at the bottom, and hangs from a loop: the 36 mm hanger in the print files holds it so the needle's hammer strikes its rim and it rings.

**The cases.** The print files hold the default set: the cuff for a 27 to 31 cm upper arm (`r46`), the bell on the left of the gauge and the 36 mm hanger. For another arm size (`r40` for 24 to 27 cm, `r52` for 31 to 35 cm), or a servo that turns clockwise and needs the `bell-right` parts, swap that part in the slicer: every part is also a single STL in [`hardware/cases/stl`](https://github.com/CloudArchitect101/Cloud-Agentic-IoT/tree/Dev/hardware/cases/stl). The [cases README](https://github.com/CloudArchitect101/Cloud-Agentic-IoT/tree/Dev/hardware/cases) explains each part, how to check the servo's direction before printing, and the assembly. PLA is enough, since nothing gets hot and nothing flexes; PETG or ABS also work. No part needs supports. The dial plate's art is raised in three steps (3.4, 3.8 and 4.2 mm): painting the tops is simplest, and a printer that changes filament mid-print can print them in colour instead. The photos in the parts table are freely licensed stand-ins ([credits](images/parts/CREDITS.md)).

**Cost.** About CA$68 plus tax for the required parts of both devices, about CA$69 more for the optional ones (cables, charger, soldering iron, metal bell) if you have none of them, plus about CA$23 for a spool of PLA (both devices use about 270 g): CA$91 to CA$160 in all, so about CA$46 to CA$80 per device. Bought by the hundred, parts cost roughly half ([COST-MODEL.md §1](COST-MODEL.md#1-one-time-hardware-cad-retail-single-units)). The hardware is not where the money goes: spread over 24 months it is about six cents a month per device, less than the AWS line in step 6.

**Scale.** One board per patient is the unit the whole system is sized around. For a fleet made by the hundred thousand, the boards would get their certificates on the factory line instead of from step 12 ([SCALING.md, Provisioning a million boards](SCALING.md#provisioning-a-million-boards)).

[Quick Install Guide, step 0](INSTALL.md#step-0) · [Step map](#step-map) · [1. Install the tools →](#step-1)

<a id="step-1"></a>

## 1. Install the tools

**Why each tool.**

| Tool | What it does here |
|---|---|
| Node.js 22+ | Runs the Lambda tests and `scripts/check.sh`, reads `config/<env>.json` for the deploy scripts, turns the portal's certificate into a key (step 10), and builds the React portal |
| Salesforce CLI `sf` | Deploys `force-app/`, assigns permission sets, publishes the agents, runs queries |
| AWS CLI 2.32.0+ | Deploys the CloudFormation stacks. 2.32.0 is the first version with `aws login`, the browser sign-in step 4 uses, so no access key is stored on your computer ([AWS docs: Login with console credentials](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sign-in.html)) |
| jq | Reads the JSON the two CLIs print, inside the scripts |
| arduino-cli | Builds and flashes the firmware. `scripts/firmware.sh` wraps it, and the over-the-air pipeline builds with the same script, so the binary you flash and the one the pipeline sends come from one command |
| uv | Runs `uvx mcp-proxy-for-aws-cli`, AWS's open-source proxy that signs Claude Code's calls to the MCP server in step 11. It runs on your computer, not in AWS ([how it works](#mcp-on-your-computer)) |
| GitHub CLI `gh` | Stores the pipelines' secrets and variables in step 14 without a browser |

**The firmware's libraries.** `esp32:esp32` is Espressif's board support for Arduino. `PubSubClient` is the MQTT client that talks to AWS IoT Core, `ArduinoJson` reads commands and builds readings, `DHT sensor library` reads the DHT11, and `ESP32Servo` drives the servo. The repo's own library, `firmware/libraries/CloudAgenticDevice`, is compiled in from the repo: it holds the connection, the Wi-Fi slots, commands, live mode and over-the-air updates ([firmware/README.md](../firmware/README.md)).

**Design choice.** Everything is a command-line tool, so every step is a command you can read, repeat and later automate. There is no installer or wizard to trust blindly, and `scripts/check.sh` skips a part whose tool is missing on a laptop, so you can start with Node alone. In CI a missing tool is an error, since a check that quietly did not run is worse than no check.

[Quick Install Guide, step 1](INSTALL.md#step-1) · [← 0. Order the parts and print the cases](#step-0) · [Step map](#step-map) · [2. Create the AWS project and the Salesforce org →](#step-2)

<a id="step-2"></a>

## 2. Create the AWS project and the Salesforce org

**What it builds.** An AWS **project** on the paid plan with a monthly spend limit, a Support case asking AWS to enable Amazon Bedrock in it, and a free Salesforce **Developer Edition** org. Steps 3 to 13 deploy into these two.

<a id="test-or-real-use"></a>

**Test setup or real use.** Steps 1 to 13 build a **test setup**: an AWS project and a free Developer Edition org, cheap and safe for learning and demos. Real use, and the Dev and Prod pipelines of step 14, need **regular AWS accounts** and **paid Salesforce orgs**:

| | Test setup (steps 1 to 13) | Real use and the pipelines (step 14) |
|---|---|---|
| AWS | A project: spend capped, deployed from your laptop | A regular account: GitHub Actions signs in with OIDC, a budget alert watches the spend |
| Bedrock (SOP answers) | Often held back on a new project ([below](#without-bedrock)); everything else works | Ask AWS to enable it for each account; an account with billing history is usually enabled more readily |
| Salesforce | A Developer Edition: free, about 5 MB of data and 15,000 API calls a day, a few portal licences, no Agentforce Voice | A paid org: storage, API calls and licences sized to the ward, Agentforce Voice, Salesforce support |
| Meant for | Learning, demos, your own boards | Real monitored devices, their users and staff, and real data |

A Developer Edition is licensed for development and testing, not for running a business on, and a project's pause at its spend limit stops readings, which a real ward can't accept. The reasons for each choice follow, and step 14 explains the [pipelines](#step-14).

<a id="org-licences"></a>

**Salesforce licences the org needs.** A new Developer Edition has all of them. Check this table when you reuse an org you already have: Setup → **Company Information** lists **User Licenses**, **Permission Set Licenses** and **Feature Licenses** with how many are left. The scripts check the ones they use too, and name what is missing instead of failing halfway.

| Licence | Kind | How many | Who or what uses it | Step | Checked by |
|---|---|---|---|---|---|
| **Salesforce** | User licence | 1 | You, the admin who installs | 2 | (you sign in with it) |
| **Salesforce Integration** | User licence | 1 | The integration user the AWS Lambdas sign in as | 6 | `scripts/setup-integration-user.sh` (its profile, Salesforce API Only System Integrations) |
| **Salesforce API Integration** | Permission set licence | 1 | The same integration user | 6 | `scripts/setup-integration-user.sh` |
| **Einstein Agent** | User licence | 1 | The Patient Portal Agent's own user | 10 | `scripts/setup-portal-agent.sh` (its profile, Einstein Agent User) |
| **Customer Community** or **Customer Community Login** | User licence | 1 per test patient | Portal patients | 10 | The licence query in step 4 |
| **Data Cloud** | Org feature (Data Cloud Setup Home → Get Started) | 1 org | Readings history, calculated insights, Get Device History | 9 | Data Cloud Setup Home shows the instance |
| **Einstein / Agentforce** | Org feature (Einstein Setup, Agentforce Agents) | 1 org | Patient Care Agent and Patient Portal Agent | 3 | `scripts/install.sh` (it reads the agent's versions) |

Slack needs no Salesforce licence: the **Slack Access** permission set ships with the org (step 8b). Agentforce Voice is the one feature a Developer Edition lacks; the chat works without it ([PATIENT-PORTAL.md](PATIENT-PORTAL.md)).

<a id="aws-project-or-regular-account"></a>

<a id="why-a-project-and-what-it-costs-you"></a>

**Why a project and not a regular AWS account.** A project has a hard monthly spend limit, from $20: at the limit AWS pauses the project instead of billing more, so a bug or a loop can't run up a large bill. The price is that a project can't hold an IAM identity provider, so GitHub Actions can't sign in to it with OIDC. That is why steps 1 to 13 deploy from your laptop, and step 14 moves to regular accounts for the pipelines:

| | Project with a spend limit | Regular AWS account |
|---|---|---|
| Spending | Capped. AWS pauses the project at the limit | Not capped. A budget alert is the protection |
| Who deploys | You, from your laptop | GitHub Actions, signed in with OIDC |
| GitHub OIDC | Not possible: projects block IAM identity providers | Yes |
| Region | Set by your contact address (a Canadian address gets `us-east-2`) | Your choice |
| Console | Your AWS Builder ID. IAM users are command line only | IAM users with console access and MFA |

**You can't have both in one account.** Activating a project's **advanced features** lifts the OIDC block, but it removes every spend limit for good, and it can't be undone, so they stay off. A regular account can't hand access to a project either, because a project only trusts accounts in its own organization. So the project is deployed from your laptop, and GitHub comes in only with the regular accounts. For the same reason Data Cloud signs in to a project's bucket with an IAM user's access key, not the keyless way (step 9).

**The pipeline never deploys to the project**, so no firmware release reaches its boards on its own: firmware goes to them with `scripts/ota.sh try Dev patient-monitor` (step 12).

<a id="near-the-limit"></a>
<a id="what-happens-near-the-limit"></a>

**What happens near the spend limit.**

- As spending nears the limit, AWS denies Lambda invocations, Bedrock calls and new compute in the project. Readings stop flowing, which is the point.
- At the limit, AWS pauses the project and stops its resources for the rest of that month. Your data is kept. To resume, raise the limit in AWS Settings; some resources may need a manual restart.
- A paused project left untouched for 90 days is deleted, after reminder emails.
- The Home page's AWS spend may stop answering, because it runs on Lambda. The card says so, points to AWS Settings, and shows the last spend it read (a last-known snapshot, kept in Salesforce for exactly this). Its Salesforce half keeps working.
- Deploy changes that add Lambda functions well before the limit: once AWS stops new resource creation, a stack update that adds a function fails.

Sources for the project's behaviour:

- [AWS reimagines the getting started experience](https://aws.amazon.com/blogs/aws/aws-reimagines-the-getting-started-experience/): spend limits from $20, pausing, the 90-day deletion
- [New AWS builder experience (What's New, September 2026)](https://aws.amazon.com/about-aws/whats-new/2026/09/New-AWS-Builder-Experience)
- [Service and resource control policies for projects](https://docs.aws.amazon.com/accounts/latest/reference/scps-and-rcps-for-projects.html): the identity-provider block, what is denied near the limit, the organization-only trust
- [Activate advanced features](https://docs.aws.amazon.com/accounts/latest/reference/activate-advanced-features.html): removes spend limits, can't be reversed
- [Project Regions](https://docs.aws.amazon.com/accounts/latest/reference/project-regions.html)
- [Connect an AI coding tool](https://docs.aws.amazon.com/accounts/latest/reference/connect-ai-coding-tool.html) and [Login with console credentials](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sign-in.html): `aws login`, CLI 2.32.0, 12-hour sessions

<a id="without-bedrock"></a>

**Why the Bedrock request comes first, and why the install does not wait for it.** Exactly one feature uses Amazon Bedrock: the staff agent's **Find Procedure** action, which answers from an index of the ward's procedures (SOPs) that step 6 builds with **Titan Text Embeddings V2**. AWS often holds a new account back from Bedrock, in one of two ways: a hold (`authorizationStatus` `NOT_AUTHORIZED`, Bedrock answers `Operation not allowed`), or no quota at all, where the status says `AUTHORIZED` but every call, the console playground's too, answers `ThrottlingException: Too many requests`. AWS may refuse to lift either until the account has some history, and no IAM permission or console page lifts them. Asking in step 2 gives AWS the most time to answer.

What happens while the hold is on:

| Part | Without Bedrock |
|---|---|
| Every CloudFormation stack, including the SOP index bucket and functions | Deploys: they hold IAM permissions for Bedrock, not Bedrock resources |
| The SOP index (end of `deploy-aws.sh`) | Not built. The deploy checks the account's Bedrock status first and skips a held account. Otherwise it tries: the indexer answers `bedrockUnavailable` when Bedrock refuses its first embedding call (throttled, held, denied or no model in the Region), writes nothing, and the deploy warns and goes on. Any other index failure still stops it |
| Salesforce, permission sets, the agent's publish, Slack, Data Cloud, the portal and its patient agent, device history, OTA, the Home cards | Installed and working: none of them calls Bedrock |
| Find Procedure (use case scenario 2, second question), the SOP retrieval eval | Answers "No procedures are indexed yet" until the index is built |
| The pipelines (step 14) | The same deploy, so the same behaviour; the run's summary says the index was skipped |

`scripts/install.sh` repeats the warning at its very end with the one command to run once AWS enables Bedrock: `scripts/index-sops.sh Dev --force`. Nothing else needs a redeploy. To check the hold at any time: `aws bedrock get-foundation-model-availability --model-id amazon.titan-embed-text-v2:0 --query authorizationStatus --output text`. A zero quota does not show there: the Bedrock playground answering a prompt, or `scripts/index-sops.sh Dev --force` printing `indexed:`, is the test. `scripts/index-sops.sh` exits 3 when Bedrock refuses the account, so a script can tell it from a real failure. The index and why it is built this way: [SOP-GROUNDING.md](SOP-GROUNDING.md).

**Why a Developer Edition org.** It is free, and a new one comes with Agentforce and Data Cloud, which steps 8 to 11 use, with a limited allowance of credits. Its limits shape the design: about 5 MB of data storage and 15,000 API calls a day. That is less than a day of readings at one every 30 seconds, which is one reason Salesforce receives only the readings someone must act on, and AWS keeps the rest ([COST-MODEL.md §6](COST-MODEL.md#6-can-the-whole-build-run-free-nearly--with-four-traps)). Agentforce Voice in the portal's chat needs a licence a Developer Edition lacks, so this install is text chat only ([PATIENT-PORTAL.md](PATIENT-PORTAL.md#why-enhanced-chat-v2-and-not-a-chat-drawn-in-react)).

**Cost.** The whole AWS side costs well under a dollar a month for two boards, inside the lowest spend limit. The org costs nothing.

[Quick Install Guide, step 2](INSTALL.md#step-2) · [← 1. Install the tools](#step-1) · [Step map](#step-map) · [3. Turn on the org's features →](#step-3)

<a id="step-3"></a>

## 3. Turn on the org's features

**Why before the deploy.** The deploy in step 6 builds on each of these features, and none of them can be deployed as metadata: each one accepts terms or can't be turned off again, so it is a click of the org's admin. One pass through Setup, all before the deploy.

| Setting | What uses it |
|---|---|
| **Einstein** and **Agentforce** | Both agents. The staff agent is published in step 6 and the portal agent in step 10; neither publishes without them |
| **Person Accounts** | Each patient is a Person Account, the B2C model where a person is the account. Person Accounts need no licence of their own. A Monitoring Device Asset must sit on one: the validation rule `Patient_Device_Needs_Person_Account` refuses a business account, so Person Account is made the default record type and the New button offers it first |
| **Digital Experiences**, with **Allow using standard external profiles for self-registration, user creation, and login** | The patient portal is an Experience Cloud site. There is no domain to pick: enhanced domains are on in every org (required since Winter '24), so Salesforce names the site `<My Domain>.my.site.com` from your My Domain. Digital Experiences is off in every new org, production included, so the switch itself stays. The second switch lets Salesforce create users on the standard Customer Community User profile: without it, the portal's Apex tests fail with `FIELD_INTEGRITY_EXCEPTION` on `ProfileId`, and so does the deploy. The portal itself has no self-registration: the care team creates each patient's user |
| **Omni-Channel** | Routes the portal's chats: an Omni-Channel flow hands each chat to the portal agent, with `Care_Team_Queue` as the fallback (step 10) |
| **Messaging** | Enhanced Chat, the portal's chat window, runs on a Messaging channel |

Person Accounts can't be turned off once on, which is a reason to turn them on in a fresh org rather than one with years of business accounts. The patient portal needs one Customer Community licence per test patient; step 4 lists how many the org has.

[Quick Install Guide, step 3](INSTALL.md#step-3) · [← 2. Create the AWS project and the Salesforce org](#step-2) · [Step map](#step-map) · [4. Clone and sign in →](#step-4)

<a id="step-4"></a>

## 4. Clone and sign in

**What it builds.** The repo on your computer, an AWS CLI profile and a Salesforce CLI alias, both called `test-cloud-agentic-iot`.

**How the sign-ins work.** `aws login` opens a browser, you sign in to the project, and the CLI stores a session for some hours. **No access key is created**, so there is none on your computer to leak or rotate; when the session expires, you run `aws login` again ([AWS docs: Login with console credentials](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sign-in.html)). `sf org login web` also signs in through the browser and stores a refresh token for the org on disk, so it survives a restart. Neither puts a password in a file or in your shell history.

**Why the Region is set right after the login.** An AWS project works in its own Region only: a command sent to another Region fails with `explicit deny in a service control policy`. Setting it on the profile once means no later command has to name it.

**Why the licence query.** Each patient in the portal (step 10) needs a Customer Community user licence, and the number a Developer Edition comes with varies. Counting them now means step 10 doesn't stop halfway.

[Quick Install Guide, step 4](INSTALL.md#step-4) · [← 3. Turn on the org's features](#step-3) · [Step map](#step-map) · [5. Make the Slack app →](#step-5)

<a id="step-5"></a>

## 5. Make the Slack app

**What it builds.** A Slack workspace of your own, `Cloud Agentic IoT`, and the Slack app `Cloud Agentic IoT APP` in it. Step 6 asks for the app's signing secret.

**The workspace and app.** A free workspace of your own: slash commands and Agentforce in Slack both work on the free plan, and as its **owner** you can install apps and connect a Salesforce org (step 8), which in a company workspace needs an admin. The app's **Signing Secret** lets AWS prove each request really comes from Slack (step 8).

[Quick Install Guide, step 5](INSTALL.md#step-5) · [← 4. Clone and sign in](#step-4) · [Step map](#step-map) · [6. Deploy everything in one run →](#step-6)

<a id="step-6"></a>

<a id="stage-1--push-to-dev"></a>

## 6. Deploy everything in one run

**What it builds.** Every CloudFormation stack and its real Lambda code in AWS, everything in `force-app/` in Salesforce (the **Cloud Agentic IoT** app, objects, Apex, Flows, the React portal, the agents' actions, permission sets, the queue and its settings), the `AWS_IoT_Relay` credential pieces, your permission sets, and the published Patient Care Agent.

**The integration certificate, user and app.** AWS needs an identity in Salesforce before anything is deployed: `scripts/install.sh` makes all three, then stores the username, the consumer key and the private key in SSM, where the Lambdas read them at runtime ([SETUP.md §2.3](SETUP.md#23-the-bootstrap-order--read-this-before-clicking-anything)).

**The certificate.** AWS signs in to Salesforce with the **JWT Bearer Flow**: the Lambda signs a short token with `scripts/server-integration.key`, and Salesforce checks it against `server-integration.crt`, uploaded to the app while the install waits for the consumer key. No password exists anywhere. The certificate is self-signed, which is fine here because Salesforce trusts exactly the certificate you upload, not a certificate authority. It lasts 10 years (`-days 3650`). `.gitignore` keeps `*.key` and `*.crt` out of Git, and the key stays on your computer until the install stores it in SSM. `scripts/install.sh` makes the pair with `openssl` when neither file exists, and never replaces a pair: a new certificate would need a new upload.

**The user.** A separate, least-privilege user for runtime calls, never the admin and never the deploy user ([CI-CD-SECRETS.md](CI-CD-SECRETS.md)). Its **Salesforce Integration** licence and **Salesforce API Only System Integrations** profile allow API access and nothing else, and the profile grants almost nothing: all of its access arrives through the `Salesforce API Integration` permission set licence and the repo's `Device_Integration` permission set. So what it can do is answered by reading one permission set, not by auditing a profile ([SETUP.md §2.2](SETUP.md#22-create-the-two-service-users)). Its email is a plus address of yours, never the admin's, because Slack links people to Salesforce users by email and refuses an address that more than one active user has (step 8). `scripts/install.sh` makes it through `scripts/setup-integration-user.sh` before seeding SSM: it reuses the user SSM names, or an active `integration…` user on that profile, or creates `integration.<org id>@<your username's domain>` (usernames are unique across every org, hence the org Id) with your plus address, then assigns the permission set licence. It prints the username, which install.sh hands to `seed-ssm.sh`, so nobody types it.

**The app.** The app is what the JWT signs in through. External Client Apps are the current form of the OAuth apps Connected Apps used to provide, and new orgs have creating legacy Connected Apps switched off. Its scopes are `api` and `refresh_token, offline_access`, enough for the REST calls and nothing more. Salesforce generates the **Consumer Key** when the app is saved, so it can't be in the repo; the install deploys the app first, then asks for the key, and prints where to find it. Its policy pre-authorizes only users who hold `Device_Integration`, so the app can't be used by anyone else. `scripts/deploy-integration-app.sh` deploys the app from `salesforce-templates/integration-app/` (once: an app that exists is never redeployed), and the policy as soon as `Device_Integration` exists, so `scripts/install.sh` runs it again after the first Salesforce deploy. Turning OAuth on (with its scopes), the JWT certificate, the callback URL and the consumer key stay in Setup: a new org refuses the app's OAuth settings unless its global OAuth settings come in the same deploy, and those live where the Metadata API reaches them only after **Allow Access to OAuth Consumer Secrets via Metadata API** is turned on, which the Metadata API reaches only after **Allow Access to OAuth Consumer Secrets via Metadata API** is turned on, and that would put consumer secrets in reach of every metadata retrieve.

**What `scripts/install.sh` runs, in order.** It only chains scripts that exist on their own, each with its own guards ([`scripts/install.sh`](../scripts/install.sh)):

1. Creates Data Cloud's IAM reader user, `cloud-agentic-iot-data-cloud-reader` (another name with `DATA_CLOUD_READER_USER=<name>`, none with `DATA_CLOUD_READER_USER=`). It must exist before the deploy, because S3 refuses a bucket policy that names a user who doesn't exist (step 9).
2. Finds or makes the integration user, makes the integration certificate, and deploys the External Client App (above). Then `seed-ssm.sh`: it gets the integration **username** from the step before, asks for the **consumer key**, takes `scripts/server-integration.key`, and asks for the **Slack signing secret** (step 5). Nothing you type is shown, and no value passes through a command line: each is written to a private temporary file and handed to the AWS CLI as `file://`. A value you don't have yet is written as `placeholder`, so the stacks still deploy; a value already in SSM is never replaced by a placeholder.
3. `check.sh`, the local tests: Lambda tests, template lint, shellcheck, Salesforce metadata checks, the portal build and a firmware build. The same parts the pull request checks run.
4. `deploy-aws.sh`. It validates every template before deploying any, publishes the clinical bands from `config/vital-thresholds.json` to SSM (the Lambdas read them at runtime, so a change needs no code), checks that every SSM parameter a template reads exists, then deploys each stack as `cloud-agentic-iot-<directory>-Dev`, sized by that directory's section of `config/Dev.json`. It ends by building the SOP index with Bedrock (`scripts/index-sops.sh`), or, in an account AWS has not enabled Bedrock for yet, warns and leaves the index for later ([step 2](#without-bedrock)), and records the commit it shipped in SSM.
5. `deploy-salesforce.sh`. It builds the React app, then validates and deploys all of `force-app/`. Before anything changes, it checks that the org is the one paired with this AWS account (SSM `/cloud-agentic-iot/salesforce/org-id`, written by the first deploy), so the wrong alias can't deploy over another environment's org. A laptop deploy to Dev skips Apex tests to keep iterating fast; the pipeline, Prod and `--with-tests` always run them.
6. `bootstrap-salesforce.sh`: creates the `AWS_IoT_Relay_Credential` external credential, the `AWS_IoT_Relay` named credential and the `AWS_IoT_Relay_Callers` permission set with this project's URL and Region (step 7 explains them).
7. Gives you `Device_Platform_Admin`, `Platform_Usage_Viewer`, `Business_Value_Viewer`, `AWS_IoT_Relay_Credential_Reader` and `AWS_IoT_Relay_Callers`, gives the integration user `Device_Integration`, `AWS_IoT_Relay_Callers` and `AWS_IoT_Relay_Credential_Reader`, and gives the hidden **Automated Process** user `AWS_IoT_Relay_Callers` and the reader, because the queue's platform event trigger runs as that user and calls AWS (step 7d).
8. `publish-agent.sh`: publishes and activates the Patient Care Agent, on a first install only, then deploys the `Patient_Care_Agent` permission set, which opens the agent. Salesforce refuses that set while the org has no agent of that name, so on an empty org step 5 holds it back for this step ([Troubleshooting](TROUBLESHOOTING.md#salesforce-metadata-and-apex)). Then it gives you `Patient_Care_Agent`.
9. Schedules the Business Value dashboard's nightly snapshot, `ValueSnapshotJob` (01:00), once, and takes the first snapshot (below).
10. `create-spend-budget.sh`: creates the `cloud-agentic-iot-monthly` budget the Home page's spend card shows, once per AWS account (below).
11. Sets up the portal agent, the portal's guest user and the test person (step 10 explains them), then `assign-care-team-queue.sh` puts you on `Care_Team_Queue` (below).
12. `create-salesforce-caller.sh`: the IAM user Salesforce signs its calls to AWS with, its assume-role policy and, the first time, its access key, shown once for step 7 (step 7a).
13. Prints every value the next steps ask for: the caller's access key ID and the role ARN for step 7b, the Slack Request URL, the Data Cloud bucket and folder, and the MCP endpoint and client role.

<a id="show-setup-values"></a>

**Lost the values at the end?** (The Quick Install Guide's step 6 has the same note, marked optional: a reader who saved the values goes straight on to step 7.) The output scrolled away, or the terminal closed before you copied them: no need to run the install again. In the same terminal setup as step 6 (`AWS_PROFILE` exported, the resume lines), this prints the same table in a few seconds:

```bash
scripts/show-setup-values.sh Dev
```

It only reads: the stacks' outputs and the caller user's access key ID, nothing in AWS or Salesforce changes. It prints the same table as the install because both use one function, `print_setup_values` in [`scripts/lib/setup-values.sh`](../scripts/lib/setup-values.sh). The one value it can't print is the **STS Access Secret**: AWS shows a key's secret only once, in its answer when the key is made, and the install never stores it. If you lost it before typing it into step 7b, `NEW_KEY=yes scripts/create-salesforce-caller.sh Dev` deletes the old key and shows a new one once; type the new key and secret into step 7b. The integration username has its own command at the end of the Quick Install Guide's step 6.

Every part is safe to run again: `deploy-salesforce.sh` first turns on **Allow deployments of components when corresponding Apex jobs are pending or in progress** (Setup → **Deployment Settings**), because the snapshot job scheduled on the first run otherwise locks its classes against the next deploy; a permission set that is already assigned is left alone, one the org lacks is reported, not failed, and what `bootstrap-salesforce.sh` finds is never changed.

**How the AWS side is laid out.** One stack per directory with a `cloudformation.yaml`: `patient-vitals` (the IoT rule, the queues, the ingest and sync Lambdas, the DynamoDB table and the S3 archive), `queue-relay` (the device API on API Gateway, provisioning, commands, live readings, the spend card's function, the device policy and the caller role), `knowledge-indexer` (the SOP index and procedure search), `streaming` (the alert event stream), `mcp-server`, `guardrails`, `slack-integration` and `ota-saga` under `lambda/`, and `alarms` and `ota` under `infra/`. Each account is labelled by its first deploy (SSM `/cloud-agentic-iot/environment`), and every later deploy checks the label, so the wrong `AWS_PROFILE` stops before it changes anything. Function and group names are fixed, which is why Dev and Prod must be separate accounts (step 14).

**Why the agent is published only once.** The Patient Care Agent is written in Agent Script for the new Agentforce Builder (`aiAuthoringBundles/Patient_Care_Agent/Patient_Care_Agent.agent`). Publishing compiles the script into a new agent version, then activates it. A publish replaces the org's agent with the repo's copy, which would drop actions added in Agentforce Builder since, such as the Espressif actions in step 11. So `install.sh` publishes only when the org has no active version, and `REPUBLISH_AGENT=yes` forces it. `publish-agent.sh` also puts `force-app` back to the commit afterwards, because a publish writes generated files (a `bots/` and a `genAiPlannerBundles/` folder) into the checkout, which the next deploy would refuse as uncommitted. The staff agent is an **employee agent**: it acts as the person talking to it, with that person's own sharing and permissions, so it has no agent user of its own. After a change to the `.agent` file, publish again: each publish is a new version.

**The permission sets you get.** The app and the device fields stay hidden until a person holds `Device_Platform_Admin`, System Administrators included, because fields deployed through the Metadata API come with no field access for any profile. `Platform_Usage_Viewer` (with View Setup and Configuration, which System Administrator has) shows the Home page's costs and limits; it is a custom permission rather than a profile, so costs are for admins in every org whatever its profiles are called. `Patient_Care_Agent` opens the agent and gives its actions the device, reading and Case access they run with. Every capability arrives through a permission set, so who can do what is readable in the repo.

**What the install does that a deploy can't.**

1. **The app's policy.** **Admin approved users are pre-authorized**, with permission set `Device_Integration`, means the app needs no person to approve a sign-in, and only holders of that set (the integration user) can sign in through it.
2. **The queue.** The deploy creates `Care_Team_Queue`, a Case queue, as metadata; who is on it is data (a `GroupMember` record per member), so no deploy can bring it. `scripts/install.sh` runs `scripts/assign-care-team-queue.sh`, which puts the user the install deploys as (the org alias's user, you) on the queue once, after every deploy that touches it; the queue's metadata names no members, so a later deploy leaves them as they are. To add someone else: `scripts/assign-care-team-queue.sh "$NAME" <their username>`, or Setup → **Queues** → **Care Team Queue** → **Edit** → **Queue Members**. The agent's escalations and the temperature alert rule's Cases go to the queue `Device_Platform_Setting__mdt.Default` names (`Escalation_Case_Queue__c` and `Room_Temp_Case_Queue__c`), so a queue of another name means changing those two values, not code.
3. **The budget.** The Home page's spend card compares this month's AWS spend with a number, and the spend limit has no API to read it from. So the limit is mirrored in an AWS budget named `cloud-agentic-iot-monthly`, which emails you at 80% of actual spend and when the forecast passes 100%. `scripts/install.sh` creates it with `scripts/create-spend-budget.sh`: 20 USD a month, the lowest spend limit, and the email on your Salesforce user (the same address the integration app's contact email is), so nothing is typed. With a higher spend limit, run `BUDGET_USD=<your limit> scripts/install.sh Dev`; `BUDGET_EMAIL=<address>` sends the alerts elsewhere. A budget that exists is never changed: edit it in AWS Billing → **Budgets** → `cloud-agentic-iot-monthly` → **Edit**, or delete it there and run the script again. Reading a budget costs nothing, while Cost Explorer costs $0.01 a read: about $30 a month per account if the page asked it on every load. Cost Explorer stays off unless `SpendCostExplorer` turns it on ([SPEND-AND-LIMITS.md](SPEND-AND-LIMITS.md#why-it-is-built-this-way)). The budget is created in `us-east-1` because the Budgets API is served there for every account.

**The Business Value dashboard on the Home page.** The deploy ships the **Business Value** dashboard, which compares what the platform saves (staff time, chats the agent handled, faster responses) with what it costs (Agentforce and AWS). It needs two things a deploy doesn't do, so `install.sh` does them: the `Business_Value_Viewer` permission set, without which the reports can't see their own grouping fields and every tile says "This report cannot be used as the source for this component", and a nightly scheduled Apex job, `ValueSnapshotJob`, that measures the trailing week once a day. A scheduled job is a record in the org, not metadata, so it is started with `System.schedule` rather than deployed ([BUSINESS-VALUE.md](BUSINESS-VALUE.md#set-it-up)). Until boards send readings and patients chat, the tiles show zeros. Its as-is baseline (minutes a manual check, checks a device a day, the price of a staff hour) is custom metadata, **Value Assumption**, so each org compares against its own numbers.

The Lambda check at the end prints the username AWS signs in to Salesforce as, read from the `salesforce-sync` function's settings. It must be the integration user the install made, the one the app's policy allows, or every write to Salesforce fails.

**Design choices.**

- **One script, not a page of commands.** Every piece it calls is the script the pipeline runs, so the first install already exercises the deploy path Prod will use.
- **EventBridge is deliberately not on the per-reading path.** At a million boards it would cost about $86,000 a month at $1 per million events, so readings move through SQS in batches ([SCALING.md](SCALING.md#levers-in-order-of-effect)).
- **MuleSoft is an alternative ingestion path, not part of the install.** `mulesoft/` holds an Anypoint flow that can take the readings instead of the Lambda; chapter 07 explains when that is the right call. Anypoint has only a 30-day trial ([CHAPTERS.md, chapter 07](CHAPTERS.md#07--cross-cloud-integrations-ipaas--mulesoft)).
- **Salesforce gets state changes, not readings.** Of every reading, only a state change, a reminder or an alert temperature crossing becomes a `Patient_Vitals__c` record, which keeps the org inside its storage and API limits at any fleet size.

**Security.** Secrets are typed hidden and go straight to SSM. The deploy identities may not create IAM users, access keys or billing changes. The integration user signs in with a key, never a password, and can do only what `Device_Integration` allows. The Salesforce deploy refuses an org that isn't paired with the AWS account, and both deploys refuse uncommitted changes, so what runs is always a commit.

**Scale and cost.** AWS costs about $0.077 a month per monitored device at Prod settings: readings skip IoT messaging through Basic Ingest, and the Lambdas work in batches ([COST-MODEL.md §2](COST-MODEL.md#2-aws--per-device-per-month-usd-us-east-1west-2)). Dev and Prod differ only in `config/<env>.json`: for example Dev takes readings in batches of 100 and Prod in batches of 1,000. [SCALING.md](SCALING.md) carries the same design to a million boards, with a simulation behind it.

[Quick Install Guide, step 6](INSTALL.md#step-6) · [← 5. Make the Slack app](#step-5) · [Step map](#step-map) · [7. Let Salesforce call AWS →](#step-7)

<a id="step-7"></a>

<a id="stage-2--connect-the-seams-ci-cannot-reach"></a>

## 7. Let Salesforce call AWS

**What it builds.** One named credential, `AWS_IoT_Relay`, that signs every call from Salesforce to AWS with **AWS Signature Version 4**: device provisioning, re-provisioning and teardown, the Wi-Fi push, Device Commands, the live status card, the ticket gauge's queue depth, the Home page's AWS spend and the agent's Find Procedure. The device API on API Gateway accepts only requests signed by an AWS identity (`AWS_IAM`), so the credential has four parts: an IAM user, an external credential, a named credential and a permission set.

**a. The caller IAM user and its key.** The `queue-relay` stack creates `SalesforceCallerRole`, which may call this API (`execute-api:Invoke` on its `POST` routes) and nothing else. Salesforce reaches it through an IAM user that may only assume that role. `scripts/install.sh` makes it in step 6 with `scripts/create-salesforce-caller.sh`: the user `cloud-agentic-iot-salesforce-caller` (`SalesforceCallerUserName` in `config/<env>.json`), one inline policy, `assume-salesforce-caller-role`, allowing `sts:AssumeRole` on that role and nothing else (written again on every run, so it always names the stack's role), and one access key. The key's secret exists only in the answer AWS gives once, so the script shows it on your terminal under **Step 7b: type these into Salesforce now**, right before the values the install ends with, and nowhere else: not a file, not SSM, not a log, not the repo, not a chat; it refuses to run in CI, where it would land in a log. A rerun leaves a user that has a key alone and shows no secret. If you lost it before typing it in: `NEW_KEY=yes scripts/create-salesforce-caller.sh Dev` deletes the old key, shows a new one, and Salesforce's calls fail until you type the new one in part b. The pipeline's deploy identities may not create users or access keys (`NoBillingNoUsers` in [`scripts/aws-project-policy.json`](../scripts/aws-project-policy.json)), so in a regular account run the script as an identity that may; your `aws login` profile in a project may. The role trusts the account narrowed by a condition on the user's ARN rather than naming the user as its principal, so the stack deploys before the user exists. `scripts/uninstall-aws.sh` deletes the user with its policy and keys. In Prod the stack is `cloud-agentic-iot-queue-relay-Prod`.

**b. The external credential.** `scripts/install.sh` created it in step 6 with your Region. You type the key and the role ARN because Salesforce stores them as credentials, not as metadata a script can deploy. What the external credential holds:

| Setting | Value |
|---|---|
| Authentication Protocol | **AWS Signature Version 4** |
| Service | `execute-api` |
| Region | Your project's Region |
| Obtain Temporary IAM Credentials via STS | On, **IAM User Identified by Access Key** |
| STS Access Key / STS Access Secret | The key `scripts/install.sh` showed once in step 6 (part a) |
| STS Duration | Empty, or 3600 or less: the role's `MaxSessionDuration` is 3600 |
| Additional Status Codes for Token Refresh | `403` |
| Principal `SalesforceCaller` → IAM Role ARN | The role ARN that step 6 printed. It has `:role/`; the caller user's ARN, with `:user/`, looks much the same, and STS refuses it |

**Why `403` is in the refresh codes.** Salesforce asks STS for a new session only when a call comes back 401 or with one of these codes, and API Gateway answers an expired session with 403. Without it, every call fails from the moment the first session expires, an hour after it was issued.

**Why STS and a role, not the user's key directly.** Each call is signed with a temporary session of a role that can do one thing, so the long-lived key Salesforce holds can do nothing on its own except ask for that session. Rotating the key or narrowing the role changes nothing in Salesforce but the key itself.

**c. The named credential.** `scripts/install.sh` creates it in step 6, so the Quick Install Guide has no part c. Name `AWS_IoT_Relay`, URL = the stack's `QueueDepthEndpoint` output (the API's base URL; Apex adds `/provision-device`, `/device-command` and the other routes), the external credential from part b, and **Enabled for Callouts** and **Generate Authorization Header** both on. The name is a setting, `Named_Credential__c` on `Device_Platform_Setting__mdt.Default`, so an org can use another.

**Why the three pieces live in `bootstrap/`, not `force-app/`.** A deploy sets every value a file names. If the pipeline deployed these files on every merge, it would put placeholder values back over the URL and Region you set. So they ship in [`bootstrap/`](../bootstrap/README.md), outside every package directory, and `scripts/bootstrap-salesforce.sh` creates each one only when the org lacks it, never changes one that exists, and refuses to run in the pipeline. Without the URL and Region options it puts in placeholders (`https://dummy-replace-me.example.com`, Region `us-east-1`) for you to replace in Setup.

**d. Who may use it.** `scripts/install.sh` assigns it in step 6, so the Quick Install Guide has no part d. The permission set `AWS_IoT_Relay_Callers` gives **External Credential Principal Access** to the principal `SalesforceCaller` and nothing else, because portal patients hold it too, and their Customer Community licence refuses **Read** on **User External Credentials** ("Read ExternalDataConnector"), which a callout also needs. That Read comes from the repo's `AWS_IoT_Relay_Credential_Reader`, which `deploy-salesforce.sh` gives to every internal holder of `AWS_IoT_Relay_Callers` and to the Automated Process user; `Device_Integration` and `Patient_Portal_Agent` carry it too. A callout runs as the user whose action caused it: a Device Command is sent as the user who created it, a change to an Asset or a Wi-Fi Network as whoever saved it, a live card as whoever opened it. So the set goes to every user whose actions reach a device, to the integration user, to the portal agent's user and to each patient (step 10). The queue's platform event trigger runs as the Automated Process user, which Setup's user list doesn't show, so `install.sh` assigns that one through the API.

<a id="relay-callers-new-user"></a>

**Adding care team users later.** `install.sh` covers you, the integration user and the Automated Process user. Each care team user you add afterwards who uses the agent, sends Device Commands or opens the live card needs both sets.

Fill in first:

- `CARE_USER='<username>'`: the new user's Salesforce username. Example: `CARE_USER='nurse@iot-dev.jsmith.com'`.

```bash
CARE_USER='<username>'
sf org assign permset --name AWS_IoT_Relay_Callers --on-behalf-of "$CARE_USER" --target-org "$NAME"
sf org assign permset --name AWS_IoT_Relay_Credential_Reader --on-behalf-of "$CARE_USER" --target-org "$NAME"
```

Or run `scripts/install.sh Dev` again: `deploy-salesforce.sh` gives the reader to every internal holder of `AWS_IoT_Relay_Callers`.

`test/config/relay-callers-license.test.js` keeps the Read out of `AWS_IoT_Relay_Callers` and out of the patients' set, and checks that the deploy hands out the reader before it assigns portal users.

**How a call travels.**

```
Apex callout to callout:AWS_IoT_Relay/<route>
  -> Salesforce asks STS (with the caller user's key) for a session of SalesforceCallerRole, kept until it expires
  -> Salesforce signs the request with SigV4 for execute-api in your Region
  -> API Gateway checks the signature (AWS_IAM) and its rate limit
  -> the route's Lambda: device-command, device-provisioning, device-live, aws-spend, procedure-search ...
```

The Home tab's cost card comes through `AWS_IoT_Relay`, so a card that shows this month's spend proves every link of the chain works.

<a id="callout-fails"></a>

**If a callout fails.** `HTTP 0` with *We couldn't get credentials from Amazon Session Token Service* means STS refused the AssumeRole call. CloudTrail's record of it, in the stack's Region, names the cause:

```bash
aws cloudtrail lookup-events --lookup-attributes AttributeKey=EventName,AttributeValue=AssumeRole \
  --max-results 5 --query 'Events[].CloudTrailEvent' --output text \
  | grep -oE '"(eventTime|errorCode|errorMessage)":"[^"]*"'
```

- `AccessDenied` on the caller user's own ARN (`…:user/cloud-agentic-iot-salesforce-caller`): the principal's **IAM Role ARN** holds the user's ARN. Put the role's there (part b).
- `AccessDenied` on the role's ARN: the user's policy is missing or names another role (part a).
- An error about `DurationSeconds`: **STS Duration** is over 3600 (part b).
- No AssumeRole event within a few minutes: usually a mistyped **STS Access Key** or **STS Access Secret** (part b).

`HTTP 0` with *We couldn't access the credential(s)* means the user making the callout lacks `AWS_IoT_Relay_Callers` or the reader (part d). `HTTP 403: {"message":"Forbidden"}` means API Gateway refused the signed request. If calls worked and then stopped about an hour later, Salesforce is still signing with an expired STS session: add `403` to **Additional Status Codes for Token Refresh** (part b). Otherwise check the Region and Service in part b, and the URL in part c. More causes: [Troubleshooting, Salesforce to AWS](TROUBLESHOOTING.md#salesforce-to-aws-identity-and-permissions).

**Design choices.** One credential for every route keeps one place to rotate, audit and switch off. A keyless alternative is the external credential's **Roles Anywhere** option, which replaces the access key with a certificate and an AWS trust anchor; this repo doesn't set that up yet. Salesforce never stores an AWS key in a custom setting or in code.

**Security, scale and cost.** The key can only ask for a one-hour session of one role, the role can only call this API's `POST` routes, and API Gateway throttles the whole API (`ApiRateLimit` 20 a second and `ApiBurstLimit` 40 in Dev, in `config/<env>.json`). Each Lambda may be invoked only by this API. A call costs one API Gateway request and one Lambda run, fractions of a cent; on the Salesforce side, callouts don't count against the org's daily API requests.

[Quick Install Guide, step 7](INSTALL.md#step-7) · [← 6. Deploy everything in one run](#step-6) · [Step map](#step-map) · [8. Slack →](#step-8)

<a id="step-8"></a>

## 8. Slack

**What it builds.** Two ways to reach the system from Slack: the `/patient-status` slash command, which needs nobody signed in to Salesforce, and the Patient Care Agent as a Slack app the care team can message.

**a. How `/patient-status` works.** Slack sends the command to the Slack Request URL step 6 printed, an API Gateway route in front of the `slack-integration` Lambda. The function checks Slack's signature on every request (an HMAC of the body with the app's signing secret, with a timestamp so an old request can't be replayed), answers within Slack's 3 seconds, then does the work in an asynchronous call of itself and posts the result to the command's `response_url`. The answer has two lines: the live reading from AWS (the newest reading in the patient-vitals table, or "offline since" once it is older than five minutes), and the last event Salesforce saved, read as the integration user through the same JWT sign-in AWS uses everywhere. If either side can't be read, the other still answers and the reply says which part is missing ([CHAPTERS.md, chapter 04](CHAPTERS.md#04--headless-slack-integration)). The usage hint `PatientExternalESP32` is the monitored device's name from step 12.

**b. How the agent in Slack works.** Connecting the org to Slack lets Slack pass a member's messages to Agentforce as that member's Salesforce user. Slack finds the user by **email**, so each Slack member's email must match exactly one active Salesforce user; that is why every service and test user has its own plus address. Members are added individually, so each is linked to the user you choose; until that member signs in to Salesforce from Slack (8b.4), Slack's **Users** page shows them as **Not authenticated** and the agent can't act as them. Each needs two permission sets: `SlackAccess` (label **Slack Access**), which lets the user reach Salesforce from Slack, and `Patient_Care_Agent`, which opens the agent. The agent's own permission set alone is not enough: Slack then answers "You don't have permission to message this app" ([Troubleshooting, Slack](TROUBLESHOOTING.md#slack)). Because it is an employee agent, it answers in Slack with exactly the access the member has in Salesforce. Slack takes who may use the agent from Salesforce (its **Member Permissions** tab says "Managed in Salesforce"), and on a new install it only picked up the access once the agent was deactivated and activated again after it was installed in Slack; that is step 8b.6.

**Adding more Slack members later.** The Quick Install Guide tests with one user, you: step 6's install gives your Salesforce user both permission sets, so 8b.3 only adds you. For each other member, give their Salesforce user (same email as their Slack account) both sets, then add them in Slack's **Manage Salesforce Organizations** → the org → **Users** → **Add Individually**. Each then signs in to Salesforce from Slack (workspace name → **Preferences** → **Salesforce**) and quits and reopens Slack.

`MEMBER='<username>'` is that member's Salesforce username (Setup → **Users**, the **Username** column), for example `MEMBER='nurse.lee@iot-dev.jsmith.com'`:

```bash
MEMBER='<username>'
sf org assign permset --name SlackAccess --on-behalf-of "$MEMBER" --target-org "$NAME"
sf org assign permset --name Patient_Care_Agent --on-behalf-of "$MEMBER" --target-org "$NAME"
```

**Design choices.** The slash command is **headless**: a Slack user never signs in to Salesforce, so the integration user's access, not each nurse's, decides what it can read, which is why it is read-only. The agent is the opposite: each member's own user, so its answers respect their sharing. Both together show the two patterns an integration can take.

**Security.** A request without Slack's valid signature is refused before any work. The signing secret lives in SSM, read at runtime. The slash command reads and never writes.

**Cost.** Each `/patient-status` costs two Lambda runs and one DynamoDB query (well under a thousandth of a cent) and one Salesforce API call for the last saved event. The live reading never touches Salesforce's daily API limit. The agent in Slack costs agent actions like any other channel.

[Quick Install Guide, step 8](INSTALL.md#step-8) · [← 7. Let Salesforce call AWS](#step-7) · [Step map](#step-map) · [9. Data Cloud →](#step-9)

<a id="step-9"></a>

## 9. Data Cloud

**What it builds.** Every reading from every board in **Data Cloud** (Data 360), Salesforce's platform for large volumes, as the `Room_Readings` data model object. Step 12c then adds two calculated insights per device: how long it read at or above its alert temperature each day, and when it last sent anything. The staff agent's **Get Device History** reads both, and the raw readings, so a nurse can ask whether a device has been running hot all week.

**The path.**

```
patient-vitals Lambda
  -> S3 archive  readings/date=.../hour=.../  (gzipped NDJSON, every reading, for Athena)
  -> S3 archive  datacloud/room-readings/     (the same readings as CSV, Dev: DataCloudExport on)
       -> Amazon S3 connection -> data stream -> data lake object Room_Readings
            -> mapping -> data model object Room_Readings -> calculated insights
```

**Why a second copy, in CSV.** Data Cloud's Amazon S3 connector reads CSV or Parquet files, and ignores files in subfolders of the folder a stream reads. The archive is gzipped NDJSON in day and hour folders, built for Athena. Rather than change a format other readers rely on, the Lambda writes a copy shaped for Data Cloud: one flat folder, the day and hour in the file name (no colons, which Data Cloud refuses), a header row, and a missing value as nothing, so a failed sensor read loads as null, not 0. Both writes must succeed, or the batch is retried. The CSV files stay 30 days (`DataCloudExportRetentionDays`): they are only Data Cloud's pickup folder ([DATA-CLOUD.md](DATA-CLOUD.md#why-a-second-copy-in-csv)).

**1. The Data Cloud instance.** A new Developer Edition org has the Data Cloud licence but no instance yet: Data Cloud Setup Home shows **Set Up Your Data Cloud Instance** with **Get Started**. Get Started creates the instance, its metadata, the Customer 360 data model and the SSOT package, then syncs standard and custom objects. The rest of step 9 builds on that instance, so it comes first. It is a one-time step per org, and the page says it runs on its own, so the AWS key (2) can be made meanwhile.

**2. The reader user and its key.** `cloud-agentic-iot-data-cloud-reader` has no IAM policy of its own. The archive bucket's policy (`ArchiveBucketPolicy` in [`lambda/patient-vitals/cloudformation.yaml`](../lambda/patient-vitals/cloudformation.yaml)) gives it three permissions, the three Salesforce lists for an S3 source, and only when `DATA_CLOUD_READER_USER` named it in step 6:

| Action | Resource | Condition |
|---|---|---|
| `s3:GetBucketLocation` | the archive bucket | none |
| `s3:ListBucket` | the archive bucket | `s3:prefix` like `datacloud/*` |
| `s3:GetObject` | `<bucket>/datacloud/*` | none |

It can't write, delete, read `readings/` or call any other AWS service, and the bucket accepts it over TLS only. To see that it holds nothing else: `aws iam list-attached-user-policies --user-name cloud-agentic-iot-data-cloud-reader` and `aws iam list-user-policies --user-name cloud-agentic-iot-data-cloud-reader` both print empty lists. Its key is typed into the Data Cloud connection and nowhere else.

**Why a key here, and a role in the pipelines.** A role is the better design: Data Cloud gets a token from the org's own identity provider and assumes `cloud-agentic-iot-data-cloud-reader` as a role that trusts only the connection whose External ID it names, with no secret anywhere. An AWS project can't hold an IAM identity provider, so the key is the only way in step 9; step 14 uses the role in regular accounts ([DATA-CLOUD.md, How Data Cloud signs in to AWS](DATA-CLOUD.md#how-data-cloud-signs-in-to-aws)).

**The sample file.** Data Cloud checks that the stream's folder holds a file matching its name pattern before it lets the stream be created ("InvalidInputException: Given file is not present in the given location"). On a new install no board has sent yet, so `scripts/install.sh` (step 6) copies `datacloud/room-readings-sample.csv`, one reading from `sample-device` with the real columns, into the folder. It loads into `Room_Readings` like any reading; no Asset has that serial number, so no device's history shows it. The bucket's lifecycle rule removes it after 30 days.

**3 to 5. The connection, the stream and the mapping.** Why each setting:

| Setting | Why |
|---|---|
| **Parent Directory** `datacloud/room-readings/` | The only folder the reader may list |
| Source name `AWS_IoT` | Data Cloud builds API names from it, so it must be letters, digits and single underscores, and unique in the org |
| Data lake object `Room_Readings`, typed fields | `reading_ts` and `received_ts` as DateTime and the two measurements and `alert_temperature_c` as Number, so the insights can compare and sum them |
| Date format `yyyy-MM-dd'T'HH:mm:ss.SSSXXX` | The Lambda writes timestamps with JavaScript's `toISOString()`, such as `2026-11-19T18:00:00.123Z`. `XXX` reads the literal `Z` as UTC; a bare `Z` expects `+0000` and fails |
| Category **Engagement**, event time `reading_ts` | Readings are time-stamped events, which is what the Engagement category is for |
| Primary key `reading_id`, refresh **Upsert** | `reading_id` is `<device>-<timestamp>`, the same id as `Patient_Vitals__c.Device_Reading_Id__c`, so a reading delivered twice is one row |
| The most frequent refresh schedule | The insights are only as fresh as the stream's last refresh |
| Mapping to a data model object of the same name | The data model object is the shape every Data Cloud feature reads, whatever source the data came from |

**Why by hand, and not in `force-app/`.** Salesforce documents one way to move Data Cloud configuration between orgs: build it in an org, add it to a **data kit**, and retrieve the kit. The connection's credential never travels. And `scripts/deploy-salesforce.sh` deploys all of `force-app/` at once, so one refused Data Cloud component would fail the whole deploy, Apex and agent included ([DATA-CLOUD.md](DATA-CLOUD.md#why-the-data-cloud-side-is-not-in-force-app)). The calculated insights are an exception: each is one Connect REST API call, so a script creates them from SQL in the repo (step 12c).

**Who may ask for history, done for you.** Get Device History queries Data Cloud as the person asking, and the `Patient_Care_Agent` permission set can't grant Data Cloud access, so each asker holds the standard **Data Cloud User** permission set ([DATA-CLOUD.md, How the agent reads it](DATA-CLOUD.md#how-the-agent-reads-it)).

`scripts/assign-data-cloud-user.sh` assigns it. Its API name is `GenieUserEnhancedSecurity` (namespace `force`), and it needs the **Data Cloud** permission set licence (`GenieDataPlatformStarterPsl`), so the script gives that licence first, as Setup does when you assign the set there. It finds the set by its label, **Data Cloud User**, so a renamed API name doesn't break it.

**Why it runs twice, and never by hand.** Data Cloud makes its permission sets when its instance is set up (step 9.1). `scripts/install.sh` runs the script every time, so on a first install, before Data Cloud is set up, it prints a note and goes on. `scripts/data-cloud-insights.sh`, the first script you run after Data Cloud is set up (step 12c), runs it again for the user it signs in as, once the set exists, so the Quick Install Guide has no step for it. Until then the agent answers a history question by saying it can't read the history. Run `scripts/assign-data-cloud-user.sh "$NAME"` yourself only to have it sooner. Running it again changes nothing for someone who already holds it. After Get Started your admin user already holds **Data Cloud Architect** (`GenieAdmin`), but not Data Cloud User.

**Adding more care team members later.** Name their usernames after the org.

**Fill in first:**
- `CARE_TEAM`: the Salesforce usernames of the care team members who ask the agent for history, separated by spaces. They come from Setup → **Users**. Example: `CARE_TEAM='nurse.a@example.com nurse.b@example.com'`.

**Paste into your terminal.** Once per new member.

```bash
CARE_TEAM='nurse.a@example.com nurse.b@example.com'
scripts/assign-data-cloud-user.sh "$NAME" $CARE_TEAM
```

Each one uses a Data Cloud licence seat; a Developer Edition org has plenty (200,000 on Dec 2).

**Design choices.**

- **SQL, not a search index, for history.** "How long was it at or above its alert temperature yesterday" is a question about numbers over time. A search index would chunk and embed readings and leave the model to count minutes, at a cost that grows with the fleet (2,880 rows a device a day). The action sends three Data Cloud SQL queries and returns a summary line the agent quotes as written; the model never adds readings up itself.
- **Insights for trends, not alarms.** A stream and an insight each run on a schedule, so the newest hour or two may be missing. Live signals stay where they are: a board's Connection on its Asset changes within seconds, and a high reading opens a Case through the temperature alert rule.

**Security.** The reader can read one folder and nothing else. Get Device History looks the Asset up first as the person asking, so a device they can't see gets the same answer as one that doesn't exist, and Data Cloud is not asked. A serial number must match `^[A-Za-z0-9_-]{1,64}$` before it is written into the SQL, because the query API takes no bind variables.

**Cost.** In AWS: one more S3 PUT per batch and 30 days of CSV storage, cents a month for a ward. In Salesforce: rows ingested and insight runs count against the org's Data Cloud credits, which the org's consumption pages show. Each history question is one agent action, about $0.10, plus query credits ([COST-MODEL.md §9](COST-MODEL.md#9-device-history-for-the-staff-agent-get-device-history)).

[Quick Install Guide, step 9](INSTALL.md#step-9) · [← 8. Slack](#step-8) · [Step map](#step-map) · [10. Patient portal with Enhanced Chat →](#step-10)

<a id="step-10"></a>

## 10. Patient portal with Enhanced Chat

**What it builds.** A React site on Salesforce where a patient signs in, sees the readings of their own monitored device on **My monitor**, and chats with the **Patient Portal Agent**, which sees only that patient's devices and can send the care team a nurse request. The deploy in step 6 already brought the site, the React app, the Apex, the agent's actions and the permission sets. This step does the Setup pieces Salesforce keeps out of metadata.

**How the patient is proven, end to end.**

```
Patient signs in to the site -> the React app runs as the patient
  GET  /portal/my-devices  -> PortalIdentityService.forCurrentUser(): User.AccountId = their Person Account -> their devices only
  POST /portal/chat-token  -> a JWT {iss, sub = the patient's User Id, exp = 5 min}, signed RS256 in Apex with Patient_Portal_Chat
Enhanced Chat v2 -> setIdentityToken(JWT) -> Messaging checks it against the keyset (the certificate's public key)
Patient Portal Agent (runs as its agent user)
  Get My Devices / Request a Nurse -> PortalIdentityService.forMessagingSession(RoutableId): verified? active portal user? -> that AccountId
```

An Agentforce **service agent** runs as its own agent user, not as the patient, so sharing rules describe the agent user and say nothing about who is chatting. The patient therefore comes from the conversation itself, and only if Messaging verified the token. The Agent Script binds each action's session input to the `RoutableId` variable, so the model never supplies the patient. Another patient's device answers "No device X is linked to your account", the same answer as for a device that doesn't exist, and the Apex tests prove it with two patients ([PATIENT-PORTAL.md](PATIENT-PORTAL.md#how-the-patient-is-proven-end-to-end)).

**What each item does.**

1. **Chat deployment.** An Enhanced Chat web deployment on the site's `*.my.site.com` domain, with its own Messaging channel. **Switch to V2** because only Enhanced Chat v2 supports Agentforce Voice, for an org licensed for it later. Everything starts from the channel, in Messaging Settings: given the site's domain, the Enhanced Chat channel wizard makes the `Patient_Portal_Chat` deployment (and its `ESW_Patient_Portal_…` site) too, so there is no separate **New Deployment** step. Starting from Embedded Service Deployments → **New Deployment** instead is worse on a new org: its own **create a channel** fails at **Save** with "Sorry to interrupt" after it has already made the deployment's site, so each retry leaves one more site. The channel routes with the Omni-Flow `Route_Patient_Portal_Chat` from the start: `scripts/install.sh` deployed it in step 6 (see **The agent user** below). The flow hands each chat to the agent, with **Care Team Queue** as the fallback, so a chat is never dropped.
2. **User verification.** The portal proves to Enhanced Chat who the patient is with a token that Apex signs with this certificate (step 10). **Exportable Private Key** stays off, so the private key never leaves Salesforce: not to you, not to the repo. `scripts/portal-chat-jwk.mjs` turns the downloaded public certificate into the JSON Web Key that Messaging's user verification asks for. The key file is public, but it belongs in Setup, not in the repo. The JSON Web Key goes into a keyset with the issuer `cloud-agentic-iot-patient-portal` (the setting's `Issuer__c`), and the channel requires it. From then on an unverified conversation gets nothing from the agent.
3. **The site's chat link.** The chat URL differs in every org, so it is not in `force-app/`. It must be the deployment's own `ESW…` site, copied from the **URL** column in Digital Experiences → All Sites. `set-portal-chat-url.sh` deploys a copy of `Patient_Portal_Setting.Default` that names only `Chat_Site_Url__c`; later deploys from `force-app/`, which don't name that field, keep it.
4. **CORS and framing need no clicks.** The chat script on the portal fetches its configuration from the messaging host (`*.salesforce-scrt.com`), which answers only origins on the org's CORS list, and Enhanced Chat opens its window in a frame of the deployment's `ESW…` site, which only pages in its **Trusted Domains for Inline Frames** may frame. The deploy ships the Trusted URLs for the messaging host. Salesforce adds the portal's origin to the CORS list and its domain to the ESW site's frame list itself, because the deployment names the site's `*.my.site.com` domain (seen on a new org, Dec 4). The check below confirms both, and its MISSING line names the Setup page if either is ever absent.
5. **The check.** `scripts/check-portal-chat.sh` only reads. It confirms the chat URL is the deployment's own `ESW…` site (a failed wizard Save leaves others), that the site serves the chat script and lets the portal's domain frame it, then the certificate, the channel, an active portal agent and the CORS entry, and finally asks the messaging server for the deployment's configuration from the portal's origin, as the browser does: a published deployment that answers that origin settles both publish and CORS at once. If the chat still fails at run time, the portal shows the patient "The care assistant could not start" and logs what to check in the browser console.

**What step 6 already did for this step**, so the Quick Install Guide has no item for it:

- **The agent user.** The service agent's own user, licence **Einstein Agent**. `scripts/install.sh` runs `scripts/setup-portal-agent.sh`, which does all of it: it reuses an active Einstein Agent user or creates `portal-agent.<org id>@<your username's domain>` with your email and locale (usernames are unique across all orgs, hence the org Id), gives it the sets below, publishes and activates the agent on a first install only (`REPUBLISH_PORTAL_AGENT=yes` to replace a running one), and deploys the routing flow. To run it on its own: `scripts/setup-portal-agent.sh "$NAME"`. Its four permission sets let it run as an Agentforce service agent, use prompt templates, and run the portal agent's Apex. `publish-portal-agent.sh` writes this username into the Agent Script for the publish only, then puts the repo's placeholder back, because the username differs in every org. The agent is published, not deployed: Salesforce compiles the script into the agent with its version and planner. `deploy-portal-routing.sh` fills the agent's, the channel's and the queue's Ids into the Omni-Channel flow `Route_Patient_Portal_Chat` and deploys it; the flow lives in `salesforce-templates/portal-routing/` with placeholders, because its Route Work action stores org-specific Ids. The agent user also needs `AWS_IoT_Relay_Callers`, so the chat can fetch the device's newest reading from AWS.
- **Guest user.** The sign-in page runs before anyone is signed in, as the site's guest user, so `Patient_Portal_Guest_Api` lets it call only the sign-in Apex. Salesforce makes the guest user with the site, so its username differs in every org. `scripts/install.sh` runs `scripts/assign-portal-guest-user.sh`, which finds it from the site (`Site.GuestUserId`, or else the user named **patientPortal Site Guest User**) and assigns the set once; on an org without the site yet it prints a note and the command to run later. To run it on its own: `scripts/assign-portal-guest-user.sh "$NAME"`. By hand: Setup → **Users** → **patientPortal Site Guest User** → **Permission Set Assignments** → **Edit Assignments**. The new Experience Builder has no **Administration** → **Pages** → **Public Access** path, which older guides name.
- **The test person.** Salesforce enables a portal user only on an account whose owner has a role ("portal account owner must have a role"), so you take the deployed role **Care Team Administrator**. `scripts/install.sh` runs `scripts/setup-sample-person.sh`, which does all of it: it gives you that role unless you already have one, makes the Person Account **Test Monitored Person** with your own plus address (`you+monitored-person@…`, or `SAMPLE_PERSON_EMAIL`), makes the business account **Cloud Architect 101** (the Internal Device's Account in step 12b), turns on **Allow using standard external profiles for self-registration, user creation, and login** (Digital Experiences → Settings; a new org refuses users on the Customer Community User profile without it), enables its Customer Community user `monitored-person.<org id>@<your username's domain>` (usernames are unique across all orgs), and gives that user `Patient_Portal_User` (site access and the API access the React app's calls need) and `AWS_IoT_Relay_Callers` (live readings on **My monitor**). It sends no email and sets no password (Setup's **Generate new password and notify user immediately** stays off): the password is set in [use case scenario 7](TRY-IT.md#scenario-7), where the test person first signs in, so no password passes through a script or a chat. Each part that exists is reused, so it is safe to run again; with Person Accounts or Digital Experiences still off it names the step 3 switch and stops without an error. More people: Accounts → **New** → **Person Account**, **Enable Customer User**, then the two sets.

The end-to-end test of the portal, signing in and asking for a nurse, is [use case scenario 7](TRY-IT.md#scenario-7): "I need a nurse" proves the whole chain at once, the verified chat, the agent, its action and the queue.

**Why two agents and not one.** An agent has exactly one type. An employee agent can't sit on a public chat channel, and a service agent's sharing describes its agent user, not the person chatting. Two agents give a hard boundary instead of a judgement call: staff never reach the portal agent from Salesforce, and a staff user who signs in to the portal chat counts as unverified and is pointed to the Patient Care Agent ([PATIENT-PORTAL.md](PATIENT-PORTAL.md#why-two-agents-and-not-one)).

**Why Enhanced Chat v2 and not a chat drawn in React.** Agentforce Voice runs only in Salesforce's own Enhanced Chat v2 window on an Enhanced Web Chat channel. A chat drawn in React would talk to the Messaging REST API as a custom client and lose Salesforce voice. So the React site embeds Enhanced Chat, and every other part of the page is React.

**Why Customer Community, not Customer Community Plus.** A patient sees only their own account's records, so the portal needs no roles or sharing rules; Plus costs more and adds nothing the portal uses.

**Security.** The patient is proven by a 5-minute token signed with a key that never leaves Salesforce, checked by Messaging, and scoped in Apex to one Person Account. A patient never sees an internal board or another account's device. The model never chooses whose data it reads. Live readings come from AWS IoT with a short, narrow link that can only subscribe to one board's live topic for 15 minutes.

**Scale and cost.** An open **My monitor** tab costs 1 Salesforce API call plus 6 an hour, not 120, because live readings come straight from AWS IoT ([SCALING.md](SCALING.md#salesforce-api-calls-per-device)). The licence dominates the cost: about $10 per member a month, or $4 per login for patients who sign in rarely, plus about $0.10 per agent action. In a Developer Edition it costs nothing within its allowance ([COST-MODEL.md §7](COST-MODEL.md#7-patient-portal-react-site-enhanced-chat-and-agentforce-voice)).

[Quick Install Guide, step 10](INSTALL.md#step-10) · [← 9. Data Cloud](#step-9) · [Step map](#step-map) · [11. MCP servers →](#step-11)

<a id="step-11"></a>

## 11. MCP servers

**What it builds.** The Model Context Protocol in both directions. In **a**, the ward's devices become MCP tools that Claude Code (or any MCP client) can call. In **b**, both agents become MCP clients of Espressif's open servers, so anyone can ask a generic ESP32 question in Lightning, Slack or the portal.

**a. Our MCP server in Claude Code.** `lambda/mcp-server` is an MCP server over Streamable HTTP, answered as plain JSON with no session, so each request stands alone and a Lambda can answer it. Its tools:

| Tool | What it does |
|---|---|
| `get_room_status` | One monitored device: newest reading and when, online or stale, its state, and whether a high temperature alert is open |
| `list_rooms_out_of_range` | Every device at or above its alert temperature, with an open alert, or gone quiet for `OfflineAfterMinutes` (5) |
| `send_device_command` | `RESTART`, `CASE_ALERT` or `SET_TELEMETRY_INTERVAL` to one device, through the guardrails |

The tool names still say "room"; they are renamed later. Its function URL's auth type is **`AWS_IAM`**: Lambda checks each request's SigV4 signature before the code runs. MCP clients don't sign SigV4 themselves, so AWS's open-source **MCP Proxy for AWS** (`uvx mcp-proxy-for-aws-cli`) runs locally as a stdio MCP server and signs each request with your `test-cloud-agentic-iot` profile. The stack also creates `McpClientRole`, which may call this URL and nothing else, for a client that should hold no other rights ([GUARDRAILS-AND-MCP.md](GUARDRAILS-AND-MCP.md#the-mcp-server)).

<a id="mcp-on-your-computer"></a>

<details markdown="1">
<summary><strong>How the <code>cloud-agentic-iot</code> connection runs on your computer</strong>: what <code>uvx</code> downloads, where it lives, what Claude can do with it, its cost, and how to check or remove it</summary>

**The chain.** Nothing in step 11a is installed in AWS: the Lambda and its function URL were already made by step 6. Step 11a only tells Claude Code how to reach them.

```text
Claude Code ──stdio──> MCP Proxy for AWS ──HTTPS, SigV4──> function URL ──> mcp-server Lambda
(your computer)        (your computer, started by uvx)     (AWS, step 6)      (AWS, step 6)
```

**What `claude mcp add` writes.** One entry named `cloud-agentic-iot` in `~/.claude.json`: the command `uvx mcp-proxy-for-aws-cli@latest` and its arguments. No key or secret is written, only your profile's name. Without `--scope`, Claude Code saves it in **local** scope: it is yours only, and it loads when Claude Code starts in the repo folder, not in other folders.

**What `uvx` downloads, and where.** When Claude Code starts a session in the repo folder, it runs that command as a child process on your computer. `uvx` runs a Python tool in a throwaway environment without installing it for the whole system:

- **The package**: [`mcp-proxy-for-aws-cli`](https://pypi.org/project/mcp-proxy-for-aws-cli/) from PyPI, AWS's own open-source [MCP Proxy for AWS](https://github.com/aws/mcp-proxy-for-aws) (Apache-2.0). It is the version-pinned build: every dependency is frozen to versions AWS tested, so a fresh download cannot pull in a newer, possibly compromised, dependency. 2.0.0 was the newest on Nov 30, 2026.
- **Python 3.11 or newer**, which the proxy needs. macOS ships an older `python3`, so the first run may also download a Python that only uv uses.
- **Where they go**: uv's cache (`uv cache dir` prints it, usually `~/.cache/uv`) and uv's Pythons (`uv python dir`). Together they take a few hundred MB at most. Nothing goes into `/usr/local`, your shell profile or the repo.
- **`@latest`**: uvx checks PyPI for a newer release when it starts the proxy, and uses the cached copy when there is none. That keeps security fixes coming without a step. To freeze it, write a version instead, for example `mcp-proxy-for-aws-cli@2.0.0`.

**What it does while it runs.** The proxy speaks MCP to Claude Code over stdin and stdout, so it opens no port on your computer. For each request it reads your profile's temporary credentials from `~/.aws`, signs the request with SigV4 for the `lambda` service and your Region, and sends it to the function URL. Your credentials never leave your computer, only the signature does. It stops when Claude Code exits.

**What Claude can do with it.** Only the server's three tools: two read-only lookups (`get_room_status`, `list_rooms_out_of_range`) and `send_device_command` with three commands, one device at a time, checked by the guardrails in `device-command` (below). Claude Code asks you before each tool call unless you allow the tool. The proxy itself adds no tools in this setup.

**Permissions and security.**

| What | How it is limited |
|---|---|
| Who can call the URL | Only SigV4-signed requests from an identity with `lambda:InvokeFunctionUrl` and `lambda:InvokeFunction`; there is no resource policy, so no other account and nothing unsigned |
| The profile the proxy signs with | Step 11a uses your `test-cloud-agentic-iot` profile, which can do much more than call this URL. The proxy only signs requests to the URL you gave it, but for a client that should hold nothing else, sign with a profile that assumes `McpClientRole` ([GUARDRAILS-AND-MCP.md](GUARDRAILS-AND-MCP.md#connect-an-mcp-client)) |
| Commands to boards | Add `--read-only` to the `claude mcp add` line to hide `send_device_command` entirely |
| What the proxy reports | Its only "telemetry" is the User-Agent header, which names the proxy and the MCP client (for example Claude Code) and goes to our own function URL, nowhere else. `--disable-telemetry` drops the client's name |
| Device data in answers | `maskPii` and `checkOutput` run on every tool answer before it leaves the Lambda |

**Cost.** The proxy, uv and Python are free. Each tool call is one Lambda run and a few DynamoDB reads, a fraction of a cent, inside the free tier for a test install; `list_rooms_out_of_range` scans the table and is capped by `MaxRoomsScanned`. Claude's own usage is billed by your Claude plan, as any Claude Code session ([COST-MODEL.md](COST-MODEL.md)).

**Check it.**

```bash
claude mcp list              # cloud-agentic-iot ... ✓ Connected
claude mcp get cloud-agentic-iot    # the command, its arguments and the scope
uv cache dir                 # where the proxy was downloaded
```

Inside Claude Code, `/mcp` shows `cloud-agentic-iot` and its three tools. Ask "which devices are out of range?".

**Remove it.** Nothing in AWS changes; the MCP server stack stays until you delete it.

```bash
claude mcp remove cloud-agentic-iot                 # from the repo folder, since it is in local scope
uv cache clean mcp-proxy-for-aws-cli         # optional: the downloaded proxy
```

</details>

**Why the guardrails sit where they do.** Every command to a board, from Salesforce or from the MCP server, ends in the `device-command` Lambda, which runs `checkCommand` from `lambda/shared/guardrails.js` before it publishes anything. The rule set fails closed: only the five commands a board takes, only each command's own fields, only the ranges the firmware accepts, at most 200 devices a request. An agent outside Salesforce gets a narrower profile: three commands, one device at a time, and never `WIFI_UPDATE`, which carries credentials. The alternatives were weighed:

| Option | Why not |
|---|---|
| A guardrails Lambda in front of `device-command` | A second hop inside Salesforce's callout timeout, one more thing to fail, and `device-command` could still be invoked around it |
| Calling the guardrails from Apex before each callout | Each caller has to remember; one forgotten call means no guardrails |
| Guardrails in the agent's prompt | A prompt is a request, not a control |

The MCP server's own role may read the patient-vitals table and invoke `device-command`, and has no `iot:Publish`, so it can't reach a board around the guardrails. `maskPii` and `checkOutput` run on every tool answer. In Salesforce, the agent's Get Device Readings masks the device's name and disconnect reason, and Find Procedure the passages it returns ([GUARDRAILS-AND-MCP.md](GUARDRAILS-AND-MCP.md#guardrails-where-they-run-and-why-there)).

<a id="espressif-mcp"></a>

**b. Espressif's MCP servers in both agents.** ESP Pilot answers which chips ESP-IDF supports and Espressif's board catalog; the ESP Component Registry answers which drivers and components exist. **Nobody signs in**, so the patient agent can use them too.

- **Read-only.** Only the five tools in the table are allowlisted, and the ESP32 subagents have no device, procedure, escalation or nurse action.
- **No org data leaves.** The subagents send Espressif only generic terms (a chip, board or component name), never a patient, a serial number, a reading or a Case number. Because no one signs in, Espressif sees only Salesforce's servers, not who asked.
- **Grounded.** The subagents answer from the tools and a short reference card, and link to `docs.espressif.com` for the rest, never from memory. Agentforce turns any link whose host is not in the org's Trusted URLs into `URL_Redacted`, so the deploy ships Espressif's two hosts as Trusted URLs.
- **Not chosen:** Espressif's documentation server would answer full datasheet specs, but it needs each user to sign in with GitHub or WeChat and allows 40 searches an hour, so it could serve employee agents only, never the portal ([GUARDRAILS-AND-MCP.md](GUARDRAILS-AND-MCP.md#espressif-mcp-servers-for-the-agents)).

**Why the actions are added by hand, and nothing is retrieved afterwards.** Salesforce doesn't deploy an Agentforce Registry registration, and each MCP action's developer name is generated in the org when you add it, so the repo's `.agent` files can't carry the five actions: a fresh install publishes both ESP32 subagents with none, and the Builder clicks in 11b.2 add them. They live in the org, not the repo: a retrieve would only write this org's generated names into the `.agent` files, which a new user's org doesn't need, so 11b has no retrieve step. `install.sh` publishes an agent only when the org has no active version, so running it again keeps them. Only `REPUBLISH_AGENT=yes` drops them: repeat 11b.2 after it (step 6). `config/mcp-servers.json` records what each org registers.

**Cost.** Our MCP server costs a Lambda run per request; `list_rooms_out_of_range` scans the table and is capped by `MaxRoomsScanned` (500 in Dev). Espressif's servers are free; each answer costs one or two agent actions, about $0.15 a question ([COST-MODEL.md §8](COST-MODEL.md#8-espressif-mcp-servers-for-the-agents)).

[Quick Install Guide, step 11](INSTALL.md#step-11) · [← 10. Patient portal with Enhanced Chat](#step-10) · [Step map](#step-map) · [12. Add the boards →](#step-12)

<a id="step-12"></a>

<a id="stage-3--hardware"></a>

## 12. Add the boards

**What it builds.** For each board: an AWS IoT **Thing** named after its serial number, a certificate and private key of its own, a place in a Thing Group for over-the-air updates, the firmware, and its Wi-Fi networks. Then, once readings flow, Data Cloud's two calculated insights.

**One firmware, two roles.** Both boards run `firmware/patient-monitor` 1.0.0. The Asset's **record type** decides what a board is for, not the code: a **Monitoring Device** (the monitored device) sweeps its servo while its own DHT11 reads its alert temperature or more (40 C by default), and an **Internal Device** (the corp ticket gauge) ignores its own sensor and follows `Care_Team_Queue`, sweeping while at least one open Case is in it, faster as the queue deepens (`Full_Speed_Depth__c` 5 in `Device_Queue_Binding__mdt`). Apex turns the queue depth into a 0 to 100 intensity before it leaves Salesforce, so the firmware stays simple and the business rule stays where an admin can change it ([CHAPTERS.md, chapter 03](CHAPTERS.md#03--physical-case-queue-indicator)). Step 12 is split per device because the two are wired differently: the gauge has no sensor.

**How an Asset becomes a provisioned board.**

1. You create a **Wi-Fi Network** record: the SSID, and the passphrase in an Encrypted Text field.
2. You create the **Asset**: Serial Number (required) = the Thing name, the record type, the Account, the Wi-Fi Network. The Account field filters by the record type you picked (the lookup filter on `Asset.AccountId`): a Monitoring Device lists only Person Accounts, such as **Test Monitored Person**, and an Internal Device only business accounts, such as **Cloud Architect 101**, which the install makes so nobody has to guess which kind of account a gauge belongs to.
3. `AssetTrigger` calls `DeviceProvisioningService`, which calls AWS through `AWS_IoT_Relay` (step 7).
4. The `device-provisioning` Lambda creates the Thing and a certificate, attaches the `cloud-agentic-iot-device` policy, adds the Thing to its group (`fleet-patient-monitor` or `internal-devices`), writes the bundle to S3 (encrypted, AES-256) and returns a **15-minute pre-signed link**. If a step fails, it undoes what it did, so a failed attempt leaves only an empty Thing.
5. The Asset turns **Provisioned** with the link and its expiry.

**Why the private key never lands in Salesforce.** AWS returns a device's private key exactly once. Routing it through Salesforce would put a device identity into every CRM backup, export and report. So the bundle goes to S3, Salesforce stores only the link, its expiry and the certificate id, and the bundle bucket deletes the file after `BundleRetentionDays` (1). The block deletes your downloaded copy as soon as the board has it ([CHAPTERS.md, chapter 13](CHAPTERS.md#13--device-provisioning-automation)).

**Why flash first, then send the bundle.** A blank ESP32's ROM bootloader speaks serial and nothing else: no Wi-Fi, no TLS, no MQTT. So `firmware.sh flash` writes the firmware over USB, the firmware boots, finds no identity and waits on serial, and `provision-device.sh` sends the bundle. The script restarts the board, waits for it to ask, and sends the bundle in small paced pieces, because the ESP32 holds only a few hundred bytes between reads, and a character lost inside the certificate or key would still be stored, once. The board writes it to its **NVS** flash, reboots and connects ([DEVICE-IDENTITY.md](DEVICE-IDENTITY.md#why-the-firmware-has-to-be-flashed-first)).

<a id="why-provisioning-erases-nvs"></a>

**Why provisioning erases NVS first.** The firmware keeps the first identity it is given and refuses any later bundle, so a stray serial line can never replace a working certificate. That protects a board in service, but it also means a board that already holds an identity (a reused board, or one moving to a new AWS account or Salesforce org) could never take its new one. So `provision-device.sh` clears it first, in three steps: it checks the bundle, so a bad file never costs the board anything; it reads the partition table back from the board and finds its `nvs` partition there (`scripts/lib/partition_table.py` refuses a table that fails its MD5 or where NVS overlaps anything else); and it erases exactly that region with the esptool that `firmware.sh` already uses. Only then does it send the bundle. The bootloader, the firmware and its OTA data are outside NVS, so they stay. What goes with it is the old identity, its private key, the saved Wi-Fi networks and the board's settings (reading interval, alert temperature); the new bundle brings its Wi-Fi network, and the fleet settings come back with the next fleet job. AWS never issues a private key twice, so the board's old Thing cannot connect with this board again; if that Thing ever needs a board, its Asset's **Re-provision** button gives it a new certificate and keeps its history.

**Why nothing secret is compiled in.** Wi-Fi belongs to the location and the certificate to the device, so neither is in the binary. One `.bin` serves every board of its type, which is what lets one over-the-air job update a whole fleet. Over-the-air updates rewrite the application partition only; NVS is a separate partition, so the identity and Wi-Fi survive every update. Only a new bundle replaces them (`provision-device.sh` erases NVS just before it sends one, [above](#why-provisioning-erases-nvs)), or `esptool erase_flash`, which no script runs. If it happens, the Asset's **Re-provision** button rotates the certificate and keeps the Thing and all its history.

**Why the hotspot goes in second.** NVS holds three networks, tried in the order they were added, and only the third is ever overwritten. So the first two are permanent anchors: your desk Wi-Fi, then your phone's hotspot. Because the board can almost always reach AWS through the hotspot, the third slot can be changed remotely from the Wi-Fi Network record, with no USB. An LRU policy would let a venue's Wi-Fi push out the hotspot, and the board would be unreachable the first time that happened ([DEVICE-IDENTITY.md, What the 3 slots actually do](DEVICE-IDENTITY.md#what-the-3-slots-actually-do)).

**What the device policy allows.** `cloud-agentic-iot-device` uses the policy variable `${iot:Connection.Thing.ThingName}`, so one policy serves every board and each is scoped to its own topics: it can connect only as the Thing its certificate is attached to (`iot:Connection.Thing.IsAttached`), publish its readings through Basic Ingest, its status, its live readings and its command answers, and subscribe only to its own command topic and its own jobs. A board can't read another board's commands, which carry Wi-Fi passphrases, or publish as another patient.

**Why the wiper and the needle go on last, with the board powered.** The servo is a positional SG90, and 0° is its home. Every time the board starts (power on, reset, after an over-the-air update, after a rollback, which also restarts it) `setup()` drives the servo to 0° before it does anything else, before Wi-Fi. It also goes back to 0° every time it stops turning. A powered servo holds that angle firmly, so pressing the horn on can't move the shaft; an unpowered one stays wherever it was last turned or bumped. Never turn the shaft by hand, powered or not: it strains the gears. The shaft's teeth are about 17° apart, so if the horn sits slightly off, pull it off and move it one tooth.

- **Monitored device:** at rest the "!" tile points to one side of the hub, and up, straight out from the arm, is the middle of the 0° to 180° sweep. It must never point toward the arm. The cuff stays off the arm while you fit it because the board starts sweeping within about 5 seconds of a reading at or above its alert temperature (40 C by default, 30 C in a demo), and skin under the arm is 33 to 35 C.
- **Corp ticket gauge:** 0° is the green CLEAR mark, the needle's lowest position. The needle stays there until Salesforce sends the queue's depth, a few seconds after the board connects, and sweeps at once if a Case is open in `Care_Team_Queue`. A new org has none.
- **Which way it turns.** Most SG90s turn anticlockwise, seen from the shaft, as the angle goes up. To check, warm the monitored device's sensor with your fingers, or create a test Case for the gauge: if the monitored device's first move swings toward the arm, re-seat the horn pointing to the other side of the hub. If the gauge's needle swings away from the bell, the gauge needs its `bell-right` parts ([case README](../hardware/cases/README.md)).
- **A continuous-rotation servo** (FS90R or SG90-360) has no home position at all, and the sketch is built for a positional one, so use a plain SG90.

**12c. The insights.** `scripts/data-cloud-insights.sh` creates the two insights from the SQL in [`datacloud/calculated-insights.json`](../datacloud/calculated-insights.json), each with its schedule: **Room Device Silence** (each board's last reading time) every hour, **Room Out Of Range Daily** every 6 hours, to spend fewer Data Cloud credits. They wait for the boards because Data Cloud checks the SQL against the data model object and refuses an insight over fields it has no data for yet. `--dry-run` prints each request first. An insight that exists is left as it is.

**The videos.** The assembly animations are renders of the printed cases in [`docs/videos/`](videos/): `assembly-monitored-device.mp4` and `assembly-corp-gauge.mp4`, each with a `.jpg` poster frame. A real video saved under the same name replaces a render with no page edit. Step 13 shows two more renders the same way.

<a id="create-the-thing-and-its-certificate"></a>

<details markdown="1">
<summary><strong>The same identity by hand, without Salesforce</strong>: what the Asset automates, worth doing once to understand it</summary>

This is the path the Asset automates. The Quick Install Guide never uses it; `scripts/setup-device.sh` exists for a certificate made this way.

**1. Create a Thing.** AWS IoT Core → Manage → Things → Create things → Create single thing. Name it, for example, `ESP32-Patient-Monitor-01`: the name becomes the device's identity. Choose *Auto-generate a new certificate*.

**2. Create the policy.** Secure → Policies → Create policy, named `ESP32-Patient-Monitor-Policy`:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow", "Action": "iot:Connect",
      "Resource": "arn:aws:iot:REGION:ACCOUNT_ID:client/${iot:ClientId}" },
    { "Effect": "Allow", "Action": "iot:Publish",
      "Resource": [
        "arn:aws:iot:REGION:ACCOUNT_ID:topic/$aws/rules/cloud_agentic_iot_patient_vitals/device/${iot:Connection.Thing.ThingName}/telemetry",
        "arn:aws:iot:REGION:ACCOUNT_ID:topic/device/${iot:Connection.Thing.ThingName}/telemetry",
        "arn:aws:iot:REGION:ACCOUNT_ID:topic/device/${iot:Connection.Thing.ThingName}/status",
        "arn:aws:iot:REGION:ACCOUNT_ID:topic/device/${iot:Connection.Thing.ThingName}/live",
        "arn:aws:iot:REGION:ACCOUNT_ID:topic/device/${iot:Connection.Thing.ThingName}/ack",
        "arn:aws:iot:REGION:ACCOUNT_ID:topic/$aws/things/${iot:Connection.Thing.ThingName}/jobs/*"
      ] },
    { "Effect": "Allow", "Action": "iot:Subscribe",
      "Resource": [
        "arn:aws:iot:REGION:ACCOUNT_ID:topicfilter/device/${iot:Connection.Thing.ThingName}/command",
        "arn:aws:iot:REGION:ACCOUNT_ID:topicfilter/$aws/things/${iot:Connection.Thing.ThingName}/jobs/*"
      ] },
    { "Effect": "Allow", "Action": "iot:Receive",
      "Resource": [
        "arn:aws:iot:REGION:ACCOUNT_ID:topic/device/${iot:Connection.Thing.ThingName}/command",
        "arn:aws:iot:REGION:ACCOUNT_ID:topic/$aws/things/${iot:Connection.Thing.ThingName}/jobs/*"
      ] }
  ]
}
```

Replace `REGION` and `ACCOUNT_ID`. Readings go to the `$aws/rules/cloud_agentic_iot_patient_vitals/...` topic, Basic Ingest, which hands them straight to the rule. The `status` topic is where an Internal Device reports back, `live` carries live readings while someone has its card open, and `ack` answers commands. The `$aws/things/.../jobs/*` lines are over-the-air updates. None is optional: IoT Core disconnects a client that publishes to a topic its policy doesn't allow, and without the jobs lines the board reconnects in a loop, since the firmware asks for pending jobs every time it connects. This hand-made policy keys `iot:Connect` on the client id; the stack's `cloud-agentic-iot-device` policy also requires the certificate to be attached to the Thing it connects as, which is the stricter of the two.

**3. Download and attach.** Download the certificate, the private key and Amazon Root CA 1 into one folder, and attach the policy to the certificate.

**4. Create the Salesforce Asset** in the Cloud Agentic IoT app, with Serial Number = the Thing name and the patient's Person Account. Its Connection field, Live Status card and **Send Command** need a device provisioned from Salesforce, whose Asset carries its Thing ARN, so on a hand-made one they stay empty.

**5. Flash and send the credentials** with the wizard, which compiles, flashes over USB, sends the credentials and prints what the board says back:

```bash
./scripts/setup-device.sh
```

It asks for the folder with the downloaded files, the Thing name, the endpoint and the Wi-Fi, filling in a default wherever it can, and shows everything (passphrase masked) before it writes, because the `identity` namespace is write-once. The Windows wizard still sends the credentials in one burst without waiting for the board to ask, which can store a damaged identity; use the macOS or Linux one. Then add your hotspot with `./scripts/update-wifi.sh "<hotspot-SSID>"`, as in the Quick Install Guide.

</details>

<a id="change-wifi-later"></a>

**Changing a board's Wi-Fi later.** A board keeps up to three networks in NVS (see **Why the hotspot goes in second** above and [DEVICE-IDENTITY.md](DEVICE-IDENTITY.md#what-the-3-slots-actually-do)). Salesforce sends a network to a board in exactly one case: someone **edits the SSID or the passphrase on a Wi-Fi Network record**. `WiFiNetworkTrigger` then starts `WiFiCredentialPushJob`, which finds every **Provisioned** Asset with a Serial Number on that network and sends each board a `WIFI_UPDATE` command through `AWS_IoT_Relay` and the `device-command` Lambda. The board only stores the network: a known SSID gets its new passphrase in its own slot, a new SSID goes into the next free slot, and once all three are full a new SSID replaces the third. The first two never change, and nothing is erased. The board stays on the network it is using and tries the stored ones in slot order (15 seconds each) the next time it reconnects. Four things this does not do on its own:

1. **It needs View Encrypted Data.** The passphrase is an Encrypted Text field. The user who saves the record needs the **View Encrypted Data** permission, or the change goes unnoticed and nothing is sent, with no error. Neither the System Administrator profile nor any permission set the install assigns grants it, so give it by hand once: Setup → **Permission Sets** → **New**, Label `View Encrypted Data`, Save → **System Permissions** → **Edit** → tick **View Encrypted Data** → **Save** → **Manage Assignments** → **Add Assignment** → your user → **Assign**. `scripts/uninstall.sh` does not know this set; delete it by hand if you start again from nothing.
2. **Moving a provisioned Asset to another network sends nothing.** Changing the Asset's **Wi-Fi Network** field only starts provisioning for an Asset that has none yet, and creating a Wi-Fi Network record sends nothing either. For a new network, create the record with the **SSID only**, set it on each Asset, then type the **Passphrase** and save: that edit is the change that sends it to every board on the record. For an open network (no passphrase), or a single board on your desk, use the USB cable instead (below).
3. **An offline board misses it.** The command goes out once and is not kept for a board that isn't connected. Saving the record again with the same values sends nothing, so bring that board up to date over USB (below).
4. **Change it before the old network goes away.** A board can only receive the command over the network it is on now. A wrong passphrase doesn't cut a board off at once, because it stays on its current network; but if that network goes and no stored one works, the board waits on USB for a network (Wi-Fi recovery mode).

Over USB, close any serial monitor first. Fill in first:

- `<SSID>`: the network's name, exactly as on the Wi-Fi Network record, for example `ClinicGuest`.
- `<port>`: the board's serial port, for example `/dev/cu.usbserial-0001` (`ls /dev/cu.*` lists them).

```bash
./scripts/update-wifi.sh "<SSID>" <port>
```

It asks for the passphrase without showing it, sends the network the same way, and leaves the board's identity and certificate alone.

**Scale and cost.** This is the one-device-at-a-time pattern, automated: it scales to hundreds, because nothing is manual except a USB cable. AWS allows about 10 new certificates a second, so a million boards would take 28 hours of calls; at that size, **fleet provisioning by claim** replaces the bundle, with the same Things, groups and over-the-air updates ([SCALING.md](SCALING.md#provisioning-a-million-boards)). After an outage, boards reconnect with a random backoff that doubles from 1 second to 5 minutes, which asks AWS for 57 times fewer connections than retrying every second ([SCALING.md, Reconnect storms](SCALING.md#reconnect-storms)). Later firmware goes over the air: `scripts/ota.sh try Dev patient-monitor`.

[Quick Install Guide, step 12](INSTALL.md#step-12) · [← 11. MCP servers](#step-11) · [Step map](#step-map) · [13. Check that it works →](#step-13)

<a id="step-13"></a>

<a id="stage-4--verify-end-to-end"></a>

## 13. Check that it works

**Why in this order.** Start at the device and walk outward: a break is easiest to find at the first hop that goes quiet. The board's own serial console comes first:

```bash
scripts/firmware.sh monitor
```

Expect the Wi-Fi and AWS IoT connection lines, then a reading line every 30 seconds (or at the interval the fleet set). Then each check below proves one hop:

| Check | Where | Expect | What it proves |
|---|---|---|---|
| The board is publishing | S3 → the patient-vitals archive bucket, `readings/date=<today>/` | A new `.ndjson.gz` object for each batch | The certificate, the policy, Basic Ingest, the rule, the queue and `patient-vitals`. Readings skip the broker, so the MQTT test client doesn't show them |
| The board is online | The board's Asset in the Cloud Agentic IoT app | Connection `Online`, and a reading every 2 s on the Live Status card | AWS IoT's presence events reach Salesforce, and the live link reaches your browser ([LIVE-STATUS.md](LIVE-STATUS.md)) |
| Costs and limits show | The app's Home tab | This month's AWS spend against the limit, and the org's limits | `AWS_IoT_Relay` signs calls (step 7) and the budget exists (step 6) |
| The board takes commands | On the Asset, **Send Command** → `RESTART` | The Device Command goes `Sent`, then `Acked` | Apex, the device API, the guardrails, the command topic, and the board's answer on its `ack` topic |
| A high temperature opens a Case | Set the demo level (`scripts/ota.sh alert-temp Dev 30`), then warm the DHT11 to 30 C, for example under an arm | The monitored device's servo sweeps within about 5 s, and a Case `High temperature ... C on <device>` with Origin `Room Temperature Rule` opens in Care_Team_Queue | The board's own rule, and AWS flagging the crossing to Salesforce |
| The loop closes | The corp ticket gauge | It sweeps and rings while the Case is open, and stops when it is closed | Salesforce driving a motor: trigger, platform event, callout, IoT |
| The agent reads and cites | The agent panel: "What is PatientExternalESP32 reporting?", then what to do | The latest readings, then steps cited "per SOP-WARD-001" | Get Latest Device Readings and Find Procedure through Bedrock ([SOP-GROUNDING.md](SOP-GROUNDING.md)) |
| The agent knows the history | "How long was PatientExternalESP32 at or above its alert temperature yesterday?", the day after step 12 | An answer from Data Cloud, with a note that the newest hour or two may be missing | The stream, the insights and Data Cloud User (step 9) |
| Hardware questions | Any agent: "What is the spec of the ESP32-S3-DevKitC-1?" | An answer from Espressif's catalogs, with a docs.espressif.com link | The MCP actions and Trusted URLs (step 11) |
| Slack is headless | `/patient-status PatientExternalESP32` | The live reading, with nobody signed in to Salesforce | The signed Slack request and the JWT integration user (step 8) |
| The portal | Signed in as the patient | Their own device, and the assistant answering "what is my temperature?" | The verified chat and the patient's scoping (step 10) |

**How the temperature alert rule works.** A demo rule, not a clinical one. **AWS decides when, Salesforce decides what**: the alert temperature is one fleet setting, 40 C by default (`RoomTempAlertCelsius` in `config/<env>.json`), changed for every device with `scripts/ota.sh alert-temp Dev 30` and kept on each board; each reading carries it and AWS judges the reading by it ([CHAPTERS.md, the alert temperature](CHAPTERS.md#alert-temperature)). AWS reports a device on the crossing and then at most every `RealertIntervalMinutes` while it stays high, never per reading. An episode ends only a degree below the alert temperature, so a sensor wobbling on the line is one report. Salesforce opens one Case per device from this rule, and only after it is closed does the next report open a new one. The board's own servo follows its own sensor, every 5 s, with no Case or network, so it reacts in seconds and works offline. `RoomTempAlert` is on in Dev and off in Prod, and adding `PatientVitalsTriggerHandler` to `Integration_Control__c` Bypass Handlers stops it at once, with no deploy ([CHAPTERS.md, Temperature alert demo rule](CHAPTERS.md#temperature-alert-demo-rule)).

**After this step.** The Quick Install Guide's step 13 is a short check that the system is alive. Every feature, tested one real situation at a time with what you should see, is in [After install: use case scenarios](TRY-IT.md).

<div align="center" class="cta" markdown="1">

[![Test every feature: After install, use case scenarios](images/test-every-feature-button.svg)](TRY-IT.md)

</div>

**Why the checks are manual and also automated.** These checks are what a person sees. The same behaviour is pinned by tests that run on every pull request: the firmware contract, the guardrails, the fleet simulation, the Apex tests with two patients, and the agents' Testing Center specs in `test/agents/`, which `scripts/eval-agents.sh` and the **Agent evals** workflow run against an org ([AGENT-EVALS.md](AGENT-EVALS.md)).

[Quick Install Guide, step 13](INSTALL.md#step-13) · [← 12. Add the boards](#step-12) · [Step map](#step-map) · [14. Dev and Prod pipelines →](#step-14)

<a id="step-14"></a>

<a id="stage-5--promote-to-prod"></a>

## 14. Dev and Prod pipelines

**What it builds.** Two environments, each with its own branch, GitHub Environment, regular AWS account and paid Salesforce org, deployed by GitHub Actions. The names are case-sensitive and must match exactly:

| | Dev | Prod |
|---|---|---|
| Branch | `Dev`, the default branch (already exists) | `Prod`, created from `Dev`, changed only by pull requests from `Dev` |
| GitHub Environment | `Dev` | `Prod`, with you as the required reviewer |
| AWS account | A regular account (not a project), `ca-central-1` | A second regular account |
| Salesforce org | A paid org (a new Developer Edition is enough to try the pipeline) | A separate paid org |
| A push deploys when | `AUTO_DEPLOY` contains `Dev` | `AUTO_DEPLOY` contains `Prod`, and you approve the run |
| Boards | Every Dev board, in `fleet-<type>` | `canary-<type>` first, then `fleet-<type>` |

**Why regular accounts, and why two.** A project can't hold GitHub's OIDC provider, which the pipeline signs in to AWS with. Function and group names are fixed, so two environments in one account would overwrite each other; separate accounts also mean separate IoT certificate authorities, so a Dev board physically can't connect to Prod. Stacks and certificates don't move between accounts, so each board is provisioned again against the new one ([DEVELOPMENT.md](DEVELOPMENT.md#the-two-environments)).

**1. The account, as root.** Root turns on MFA and creates one IAM user, `iot-operator`, with the `cloud-agentic-iot-operator` policy from [`scripts/aws-project-policy.json`](../scripts/aws-project-policy.json). From then on root is not used. The policy denies billing, account and Organizations changes and creating IAM users or access keys, so even the operator can't hand out new keys.

**2. The deploy role and the budget.** `bootstrap-aws.sh` deploys `infra/bootstrap/github-deploy.yaml`: the GitHub OIDC provider, the `github-actions-deploy` role that trusts only this repository's GitHub Environment of the same name, its `cloud-agentic-iot-deploy` policy, and the `cloud-agentic-iot-monthly` budget the Home page shows. It runs from a laptop because the pipeline can't create the role it signs in with. **No long-lived AWS key exists anywhere**: each workflow run presents a signed OIDC claim and gets a short-lived session ([CI-CD-SECRETS.md](CI-CD-SECRETS.md#the-model)).

**3. The org's service users.** Each environment's org gets the same integration user and app as step 5, and a **deploy user** the pipeline signs in as, with its own certificate and External Client App. Salesforce sign-in is the JWT Bearer Flow again, so no password exists anywhere. The deploy user is a **System Administrator** deliberately: Apex tests run as whoever deploys, two tests create a Queue as fixture data, and creating a Queue can't be granted by any narrower permission; reworking those tests to inject queues would allow a least-privilege deploy user ([SETUP.md §2.3](SETUP.md#23-the-bootstrap-order--read-this-before-clicking-anything)). `Metadata_Deploy` lives in `scripts/`, not `force-app/`, because the deploy user needs it before the first deploy can run.

**4. GitHub secrets and variables.** `setup-github-secrets.sh` creates the environment, limits it to its branch (so only `Prod` can read Prod's secrets), makes you Prod's reviewer, and asks for each value, hiding secrets and base64-encoding the key files itself. Secret values never pass through a browser, an automated agent or a chat. Every value, per environment (Settings → **Environments** → `Dev` or `Prod`):

| Name | Kind | Value, and where it comes from | Set by the script? |
|---|---|---|---|
| `AWS_ROLE_ARN` | Secret | `DeployRoleArn` of the bootstrap stack (2) | Yes, read from the stack |
| `AWS_REGION` | Variable | `ca-central-1` | Yes |
| `ALARM_EMAIL` | Variable | Who the CloudWatch alarms email | Yes |
| `SF_CONSUMER_KEY` | Secret | Consumer key of `Cloud Agentic IoT Deploy` (3) | Yes |
| `SF_USERNAME` | Secret | `deploy@iot-dev.<yourdomain>` (3) | Yes |
| `SF_JWT_KEY` | Secret | `scripts/server-deploy.key`, base64-encoded (3) | Yes, from the file |
| `SF_LOGIN_URL` | Variable | `https://login.salesforce.com` | Yes |
| `SF_INTEGRATION_CONSUMER_KEY` | Secret | Consumer key of `Cloud Agentic IoT Integration` (step 6) | Yes |
| `SF_INTEGRATION_USERNAME` | Secret | The integration user's username (step 6) | Yes |
| `SF_INTEGRATION_JWT_KEY` | Secret | `scripts/server-integration.key`, base64-encoded (step 6) | Yes, from the file |
| `SLACK_SIGNING_SECRET` | Secret | The Slack app's signing secret (step 5) | Yes |
| `DATA_CLOUD_OIDC_PROVIDER_ARN` | Variable | The provider ARN from the Data Cloud commands | **No, by hand** |
| `DATA_CLOUD_EXTERNAL_ID` | Variable | The Data Cloud connection's External ID, with **Identity Provider (IdP) Based** | **No, by hand** |

And on the repository (Settings → **Secrets and variables** → **Actions** → **Variables**):

| Name | Kind | Value | Set by the script? |
|---|---|---|---|
| `AUTO_DEPLOY` | Variable | `Dev`, later `Dev Prod`: which branches deploy on a push | Yes, when you answer `y` |
| `EVAL_DEVICE`, `EVAL_OTHER_DEVICE`, `EVAL_PATIENT_USERNAME` | Variable | For the **Agent evals** workflow: the test patient's board, a board that is not the patient's (the corp ticket gauge), and the test patient's username | **No, by hand** |

The evals need a board that is not the patient's to prove the portal agent refuses it.

**Data Cloud in a regular account** reads the bucket with a role and no key: an IAM identity provider for the org's My Domain (`/services/connectors`), and the stack's `cloud-agentic-iot-data-cloud-reader` role, which trusts only the connection whose External ID it names (step 9).

**5. The first run, then the switch.** The first deploy is a manual run of the **Deploy** workflow, so you watch it before anything deploys on its own; then the app's policy and steps 7 to 13 run against this org and account, as before. `AUTO_DEPLOY` is the switch that lets a push deploy, and it names branches, so Dev can deploy on every push while Prod's secrets aren't in yet ([DEVELOPMENT.md, Turning it on](DEVELOPMENT.md#turning-it-on)).

**What the workflows do.**

| Workflow | Trigger | What it does |
|---|---|---|
| `checks.yml` | every pull request | `scripts/check.sh`, one job per part: Lambda tests, cfn-lint, shellcheck, Salesforce metadata, the portal build, a firmware build. It also fails a firmware change that doesn't raise `FIRMWARE_VERSION` |
| `deploy.yml` | a push to `Dev` or `Prod` once `AUTO_DEPLOY` names the branch, or by hand | The checks on that commit, then AWS (`deploy-aws.sh`), Salesforce (`deploy-salesforce.sh`, with Apex tests) and the boards (`ota.sh release`: every Dev board, or the Prod canary ring). Prod waits for your approval |
| `ota-promote.yml` | by hand, Prod | Sends a release the canary ran cleanly to the whole Prod fleet, one device type at a time. It refuses unless that version's canary job updated a board and none failed |
| `fleet-interval.yml` | by hand | Changes the reading interval for a whole device type with one job |
| `fleet-alert-temperature.yml` | by hand | Changes the alert temperature (40 C by default) for every patient monitor with one job |
| `agent-evals.yml` | by hand | Runs the agents' Testing Center specs against an org |
| `install-test.yml` | a pull request into `Dev` that changes what the install runs, by hand on `Dev`, or every Monday once `INSTALL_TEST_WEEKLY` is `true` | The [install test](#install-test): the whole scripted install into a new scratch org and the Test AWS account, then the uninstall, then a check that nothing is left |

**Conventions the pipelines enforce**, because each would otherwise fail at deploy time rather than when the change is written:

- A Lambda's `FunctionName` in CloudFormation must be `cloud-agentic-iot-<source directory name>`, or the source upload can't find the function it belongs to.
- A sketch folder must contain a `.ino` named after the folder, or `arduino-cli` reports "main file missing from sketch".
- A sketch must declare `#define FIRMWARE_VERSION`, and raise it to ship a change. A board installs only a version it isn't already running.

**Deploy order for a new field AWS writes.** The pipeline deploys AWS before Salesforce. A change that adds a field AWS writes (such as `Room_Temperature_Alert__c`) would then have AWS sending it before Salesforce knows it, and Salesforce refuses those records with `INVALID_FIELD`. So such a change ships in two pushes: first with the AWS side switched off in `config/Dev.json`, then a push that turns it on. On a laptop, deploy Salesforce first, then AWS. The sync queue retries a refused record 5 times before its dead-letter queue, and `SyncDeadLetterAlarm` fires, so nothing is lost quietly ([Troubleshooting](TROUBLESHOOTING.md#install-steps)).

<a id="moving-to-the-pipelines"></a>

**Moving from the project.** Stacks don't move between accounts: the regular account gets new resources, a new IoT endpoint and new certificates, so provision each board again against it. Keep the project for trying changes from your laptop; the pipelines never touch it. If you'd rather not keep it, copy anything you want out of its S3 buckets and DynamoDB table, then run `scripts/uninstall-aws.sh Dev` with its profile ([Uninstall](#uninstall)), or close the project. Its budget can also come from the bootstrap stack without the GitHub role: `GITHUB_OIDC=no BUDGET_USD=20 BUDGET_EMAIL='<your email>' scripts/bootstrap-aws.sh Dev` (not tried in a project yet; if it fails with AccessDenied, use `scripts/create-spend-budget.sh Dev "$NAME"`, which the install runs in step 6).

**6. Prod.** Prod is the same sequence against the second account and org, with two human checkpoints: you approve each Prod deploy, and you promote a firmware release from the canary boards to the whole fleet once the canary behaved. The one irreversible part is moving boards: Dev certificates can't connect to Prod, so re-provisioning the fleet is batched and comes last ([MIGRATION-RUNBOOK.md](MIGRATION-RUNBOOK.md)).

**7. Branch rules.** A pull request and green checks are required on both branches, so nothing reaches an environment without passing the same checks you ran on your laptop.

<a id="install-test"></a>

**8. Test the install on GitHub, without touching your own install.** Steps 1 to 7 deploy changes into environments you keep. The **Install test** workflow (`.github/workflows/install-test.yml`) checks something else: that `scripts/install.sh` still installs everything from nothing, and `scripts/uninstall.sh` still removes it all, so a change to either is proven before you repeat it by hand. Each side gets a throwaway target:

| | Where the test installs | Why |
|---|---|---|
| Salesforce | A **new scratch org** on every run, made from your Dev Hub with [`config/project-scratch-def.json`](../config/project-scratch-def.json), deleted at the end (it expires after one day anyway) | Your own org is never touched. The definition file switches on, as settings, what step 3 turns on by hand |
| AWS | A **separate AWS account, kept only for this test**, labelled `Test`. Every run starts by emptying it and ends empty | AWS has no scratch copy of an account. See below for why it can't be one of your accounts |

**Why a separate AWS account.** The install's AWS names are fixed: the stacks, the `cloud-agentic-iot-monthly` budget, the `cloud-agentic-iot-salesforce-caller` and `cloud-agentic-iot-data-cloud-reader` users. In the account that holds your install, a test run would update your stacks in place, and its uninstall would then delete them, with their readings. It can't even get that far: your account is paired with your org (`/cloud-agentic-iot/salesforce/org-id`), so the deploy refuses a scratch org, and the uninstall refuses any account not labelled `Test`.

**A regular account or an AWS project.** Either works as the Test account; the difference is how GitHub signs in:

| | A regular account | An AWS project |
|---|---|---|
| How GitHub signs in | OIDC: the `github-actions-deploy` role, no key anywhere | An access key of the IAM user `github-actions-install-test`, stored only in the `Test` GitHub Environment |
| Why | The better design: nothing long-lived to leak | A project can't hold GitHub's OIDC provider (step 1), so a key is the only way in |
| Spend | A budget alert emails you | A hard spend limit as well: at the limit AWS pauses the project |
| Bootstrap | `scripts/bootstrap-aws.sh Test` | `GITHUB_OIDC=no scripts/bootstrap-aws.sh Test` |

The key has exactly the rights the role would have, the same two policies, and nothing more. You make it with `scripts/setup-github-secrets.sh`, which pipes it straight into GitHub and never shows it; to rotate it, run the script again (it stores a new key, then deletes the old one). The pipeline itself still may not make a key.

**What a run does**, in order: the checks, on the same commit; empty the Test account of anything an earlier failed run left; create the scratch org; `scripts/install.sh Test`, with every local Apex test (CI always runs them); `scripts/uninstall.sh Test --yes`, both sides, which tests the uninstall too; check that nothing is left: no stack, bucket, parameter, IAM user, log group, IoT policy of the project, and, since the account is kept only for this test, no Lambda function, DynamoDB table, SQS queue, IoT thing, certificate or thing group at all; delete the scratch org. `Test` installs with `config/Dev.json`, so it checks exactly what Dev gets.

**When it runs.** Three ways, and never on a push:

| When | What happens |
|---|---|
| A pull request into `Dev`, from a branch of this repository, out of draft, that changes a file the install or the uninstall uses (`scripts/`, `infra/`, `lambda/`, `force-app/`, `config/`, `manifest/`, `datacloud/`, `knowledge/`, `salesforce-templates/`, `sfdx-project.json`, `package.json`, the workflow itself) | The full install test runs on the result of merging the pull request into `Dev`. Each new push to the pull request runs it again |
| Any other pull request into `Dev` (docs, firmware, tests, a draft, a fork) | No install, no scratch org, no AWS call. The check **Install test result** still turns green within a minute |
| By hand on `Dev`, or Mondays once `INSTALL_TEST_WEEKLY` is `true` | The full install test, on `Dev` as it is |

One install test runs at a time, because every run uses the same Test account. A second one waits. If a third arrives while one waits, GitHub cancels the one that was waiting, and its **Install test result** turns red: open that run and choose **Re-run all jobs**. Keep a pull request in **draft** while you are still pushing to it. A Developer Edition Dev Hub gives 6 scratch orgs a day, so that is the most install tests a day.

**Why it is built this way.** The order is fastest first, and nothing reaches an environment you keep without passing every stage before it:

| Stage | When | Minutes | What it proves |
|---|---|---|---|
| Checks (`checks.yml`) | every pull request | a few | the code: unit tests, templates, scripts, metadata, firmware build. No account needed |
| Install test | a pull request that changes the install | about an hour | the install and the uninstall, from nothing, in throwaway targets |
| Deploy to Dev (`deploy.yml`) | after the merge | 10 to 20 | the change deploys onto the real, already installed Dev: check-only with every Apex test first, then the deploy |
| Deploy to Prod | a merge into `Prod`, with your approval | 10 to 20 | the same, in Prod |

- **Test before the merge, not after.** A failed install test blocks the pull request, so `Dev` always holds a commit that installs. Tested after the merge, a broken install would already be in `Dev`, and every later change would sit on top of it.
- **Not on every pull request.** The slow test runs only when its subject changed. A docs or firmware change waits a minute, not an hour, and uses none of the 6 scratch orgs a day.
- **A throwaway target per side.** A scratch org per run on the Salesforce side, the standard Salesforce practice. AWS has no scratch account, so a separate account that every run empties first and leaves empty.
- **No stored cloud keys.** GitHub signs in to AWS with a short-lived OIDC token and to the Dev Hub with a JWT. Both are released only to the `Test` environment.
- **Forks get nothing.** The trigger is `pull_request`, which gives a fork's run no secrets and no OIDC token, and the workflow turns a fork away before the install job. `pull_request_target`, which would run with the repository's secrets, is banned in every workflow by a test.
- **One check to require.** A workflow skipped by a `paths` filter never reports, and a required check that never reports blocks the merge. So the workflow always starts, decides in its first job, and **Install test result** always reports.

Sources for these choices: [DORA, test automation](https://dora.dev/capabilities/test-automation/) (fast tests first, slower acceptance tests after), [AWS DevOps Guidance, QA.TEM.1](https://docs.aws.amazon.com/wellarchitected/latest/devops-guidance/qa.tem.1-establish-dedicated-testing-environments.html) (dedicated test environments, built by code), [GitHub, deployment environments](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments) and [required status checks](https://docs.github.com/en/pull-requests/collaborating-with-pull-requests/collaborating-on-repositories-with-code-quality-features/troubleshooting-required-status-checks), and Salesforce's scratch org per change model in [Salesforce DX](https://developer.salesforce.com/docs/atlas.en-us.sfdx_dev.meta/sfdx_dev/sfdx_dev_scratch_orgs.htm).

**What it does not test.** Only the scripted install. The steps you do by hand in Setup or a browser stay out: step 3's switches (the definition file does them instead), the Integration app's OAuth and certificate (so the Lambdas can't sign in to the scratch org, and their settings are placeholders), step 7's key, Slack (a made-up signing secret per run, so the Slack stack still deploys), Data Cloud, the portal's chat and the MCP registry. Two parts the install makes are skipped on purpose in CI: the `AWS_IoT_Relay` credential pieces (`scripts/bootstrap-salesforce.sh` is one-time setup and refuses CI) and the Salesforce caller's access key (`scripts/create-salesforce-caller.sh` refuses CI, so no secret reaches a log). **Data Cloud can't be switched on in a scratch org** from a Developer Edition Dev Hub: Salesforce gives it only to scratch orgs of a Partner Business Org, after a Partner Support case ([Data 360 scratch orgs](https://developer.salesforce.com/docs/data/data-cloud-dev/guide/data-cloud-2gp-workflow.html)). Agentforce in a scratch org is the `Einstein1AIPlatform` feature ([Agentforce scratch orgs](https://developer.salesforce.com/docs/ai/agentforce/guide/scratch-org.html)); Salesforce documents it for Partner Business Org Dev Hubs, so whether a Developer Edition Dev Hub can create it shows on the first run ([Troubleshooting](TROUBLESHOOTING.md#install-test)).

**Who is allowed what.** In a regular account, the Test account's role is the same `github-actions-deploy` role as Dev's and Prod's, trusting only the `Test` GitHub Environment, which only the `Dev` branch and pull request runs (`refs/pull/*/merge`) may use. A fork's pull request matches that pattern and still gets nothing: GitHub gives a fork's run no secrets and no OIDC token, and the workflow turns it away before the install job. Because the test runs the whole install and uninstall, not only the deploy, `bootstrap-aws.sh Test` also gives it the `cloud-agentic-iot-install-test` policy: the install's two IAM users (names starting `cloud-agentic-iot-` only), reading the budget, and clearing `/cloud-agentic-iot` parameters. It still may not make an access key, change the budget or billing, or touch the bootstrap stack. In an AWS project the user `github-actions-install-test` gets the same two policies and the same tag instead of the role, and only a `GITHUB_OIDC=no` `Test` bootstrap makes it. The Dev and Prod roles stay as they were: the user rights depend on a tag only a `Test` bootstrap sets. `test/config/install-test.test.js` fails when the install or the uninstall starts making a call the role isn't given.

**The one-time setup.** Only you can do these, once:

1. **A Dev Hub.** In a Developer Edition org you keep (your Dev org works; a 30-day trial does not, because its scratch orgs go with it): Setup → **Dev Hub** → **Enable Dev Hub**. It can't be turned off again. A Developer Edition Dev Hub has a small scratch org allowance per day and at a time; each run's summary shows what is left.
2. **The Dev Hub's sign-in for GitHub.** A System Administrator user of the Dev Hub org with an External Client App that has **Enable JWT Bearer Flow** and your certificate, as the deploy user in step 3. If the Dev Hub is your Dev org, the Dev deploy user's consumer key, username and `scripts/server-deploy.key` are all you need.
3. **The Test AWS account.** A new regular AWS account (for example a member account in AWS Organizations) with MFA on root and an `iot-operator` user with [`scripts/aws-project-policy.json`](../scripts/aws-project-policy.json), as in step 1; or a new AWS project with a spend limit, as in step 2. Sign in to it with its own profile, for example `aws login --profile iot-test`.
4. **The Test account's role and budget.** Fill in first:
   - `AWS_PROFILE='iot-test'`: the Test account's profile from item 3.
   - `BUDGET_USD=10`: the monthly budget in US dollars. The budget stays between runs, so it watches the account even when no test runs.
   - `BUDGET_EMAIL='you@example.com'`: who the budget emails at 80% of it.

   **Paste into your terminal.** Once, from the repository folder. It labels the account `Test` and makes the OIDC provider, the role, its two policies and the budget.

   ```bash
   AWS_PROFILE='iot-test' BUDGET_USD=10 BUDGET_EMAIL='you@example.com' scripts/bootstrap-aws.sh Test
   ```

   **In an AWS project, paste this instead.** It makes the budget, the user `github-actions-install-test` with the same two policies, and no key yet.

   ```bash
   AWS_PROFILE='iot-test' GITHUB_OIDC=no BUDGET_USD=10 BUDGET_EMAIL='you@example.com' scripts/bootstrap-aws.sh Test
   ```
5. **The GitHub secrets.** **Paste into your terminal**, with the same `AWS_PROFILE`, and pick **Test**. It creates the `Test` environment, lets only the `Dev` branch use it, and asks for `DEVHUB_CONSUMER_KEY`, `DEVHUB_USERNAME`, the Dev Hub user's key file (stored base64-encoded as `DEVHUB_JWT_KEY`), `AWS_ROLE_ARN` (read from the stack; in an AWS project, instead, whether to make the user's access key, which it stores as `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` without showing it) and `AWS_REGION`, and whether to run the test every Monday (`INSTALL_TEST_WEEKLY`).

   ```bash
   AWS_PROFILE='iot-test' scripts/setup-github-secrets.sh
   ```
6. **The first run.** GitHub → **Actions** → **Install test** → **Run workflow** on `Dev`.
7. **Make it a rule for pull requests.** After the first green run: GitHub → **Settings** → **Branches** → the rule for `Dev` → **Require status checks to pass before merging** → search for `Install test result` and add it. From then on a pull request that changes the install merges only once it has installed.

> [!TIP]
> **Check before you go on.** The run is green, and its summary shows the minutes for each phase, both outcomes `success`, and the scratch orgs left today. The Test account's **CloudFormation** page lists only `cloud-agentic-iot-bootstrap-Test`.

**What it measures.** Each run's summary page lists the minutes for cleaning, creating the scratch org, installing and uninstalling, each phase's result, and the Dev Hub's scratch org allowance left. The install's minutes are what a reader of step 6 waits for; a jump means a change made the install slower. The Test account's budget shows what the runs cost: scratch orgs are free, and the AWS resources live for about an hour per run, so a run should cost cents, not dollars (an estimate until the first runs; the budget shows the real number).

**Cost.** Both accounts and the GitHub workflows add next to nothing at this size: the AWS side is well under a dollar a month per account for a few boards, plus CloudWatch's few dollars of logs and alarms ([COST-MODEL.md §2](COST-MODEL.md#2-aws--per-device-per-month-usd-us-east-1west-2)). Each account's budget emails before it is spent.

**Installed. Now test what you built:**

<div align="center" class="cta" markdown="1">

[![Test every feature: After install, use case scenarios](images/test-every-feature-button.svg)](TRY-IT.md)

</div>

[Quick Install Guide, step 14](INSTALL.md#step-14) · [← 13. Check that it works](#step-13) · [Step map](#step-map) · [Docs home](index.md)

<a id="uninstall"></a>

## Uninstall: start again from nothing

**When.** An install stopped partway and you want a clean run, you are done with a test environment, or you are about to install again as a new user. `scripts/uninstall.sh` removes what `scripts/install.sh` made, plus the data the project kept since (readings, Cases, devices, sample people), from the org and the AWS account. Then `scripts/install.sh Dev` installs from the start.

**Fill in first:**
- `AWS_PROFILE`: the profile of the account to clear. Example: `test-cloud-agentic-iot`.
- `SF_TARGET_ORG`: the alias of the org to clear. Example: `test-cloud-agentic-iot`.

**Paste into your terminal.** It shows what it found and deletes nothing until you type `uninstall Dev`.

```bash
export AWS_PROFILE=test-cloud-agentic-iot SF_TARGET_ORG=test-cloud-agentic-iot
scripts/uninstall.sh Dev
```

`scripts/uninstall.sh Dev --plan` only shows the list. `scripts/uninstall-aws.sh Dev` and `scripts/uninstall-salesforce.sh Dev` clear one side each.

**How it works.** Both sides are read first, at the same time, and shown as one plan. The Salesforce plan also checks that the org is the one the AWS account pairs with (SSM `/cloud-agentic-iot/salesforce/org-id`), so a stale alias can't point the two sides at different environments. After one confirmation, both sides run at the same time, each line marked `[salesforce]` or `[aws]`. Neither waits for the other: no step on one side needs the other side gone first. On a Developer Edition org and a few boards it takes about as long as the slowest stack takes to delete, a few minutes.

**AWS, in order.**

1. The boards' identities: every Thing in the project's Thing Groups or holding a certificate with the `cloud-agentic-iot-device` policy loses its certificate (policies detached, certificate deactivated and deleted), then the Thing goes. Same order as the `device-teardown` Lambda, done from the CLI so a second run works after that Lambda's stack is gone. A stack can't delete the device policy while a certificate holds it.
2. The project's buckets are emptied, every version included. CloudFormation refuses to delete a bucket with anything in it.
3. Every `cloud-agentic-iot-*-Dev` stack is deleted, all at once (no stack imports another's outputs), and each is waited for.
4. The two buckets the stacks keep on purpose (readings and firmware) and the log groups the deploy made outside the stacks. The readings bucket has a fixed name, so while it exists a new install fails on "already exists".
5. Data Cloud's IAM reader user, `cloud-agentic-iot-data-cloud-reader` or the name the install was given, with its keys.
6. The `cloud-agentic-iot-monthly` budget the install made (kept when the bootstrap stack made it), then every SSM parameter under `/cloud-agentic-iot`, and the account's environment label last, only when everything else went. While anything is left, a rerun still finds the account labelled and still refuses the wrong one.

**Salesforce, in order.**

1. The nightly Business Value snapshot job is unscheduled.
2. Both agents are deactivated: an active agent can't be deleted.
3. The project's Cases (its Case origins, its devices, the Care Team queue).
4. The portal logins of the sample and patient Person Accounts are disabled, every assignment of the project's permission sets is removed, everyone is taken off `Care_Team_Queue`, and the role Care Team Administrator is taken off you when the install gave it.
5. The accounts (`Cloud Architect 101`, the sample person, every Person Account that owns a Monitoring Device), then the device Assets, all emptied from the Recycle Bin.
6. The metadata: everything in `force-app/` and `bootstrap/salesforce/`, both agents, the Integration External Client App and the portal's routing flow, in passes. A destructive deploy normally fails whole when one component is still used by another. Here each pass deletes what it can (`--ignore-errors`, allowed outside production orgs), and the next pass tries the rest again once what used it is gone. It stops when a pass deletes nothing more, and names each component left with Salesforce's reason. The records of the project's own objects go with their objects. First, what Salesforce won't let a script delete is reset: the patient portal site is taken offline, the Asset page layout loses the project's fields and actions, and the Asset record types are deactivated. Neither an API nor Setup deletes an Experience Cloud site (Setup only deactivates it, then archives it; on the test org on Dec 3 an inactive site showed no **Delete**), so the run lists the site and the 12 components it keeps in use as kept, and still finishes cleanly. Anything else left over is named with Salesforce's reason and fails the run. They are harmless: the site is offline, and a reinstall into the same org deploys over them. For a truly empty org, start from a new one.
7. The integration user and the portal agent's user are deactivated.

**What stays, and why.** Salesforce never deletes a user, so each one is deactivated and renamed `uninstalled-<time>.<old name>`, which frees the name for the next install. Salesforce's own pieces stay: standard objects (only the project's fields on them go), the Case Origin values, Slack Access and Data Cloud User, your user. Data Cloud's streams and objects are made in Data Cloud Setup by hand (step 9) and stay. The `cloud-agentic-iot-monthly` budget the install made goes; the `cloud-agentic-iot-bootstrap-Dev` stack stays, with the budget when that stack made it: it is the pipelines' GitHub role and budget (step 14), not part of the install. `scripts/server-integration.key` and `.crt` stay on your computer: the next install reuses them, and you upload the `.crt` to the new app again (step 6).

**Safety.**
- Never Prod and never in CI, not even with `ALLOW_LOCAL_PROD=yes`: Prod holds real readings and logins, and taking it down is planned by hand ([MIGRATION-RUNBOOK.md](MIGRATION-RUNBOOK.md)).
- Nothing is deleted before the plan is shown and you type `uninstall Dev`; without a terminal to ask on, it stops.
- Only names that begin with `cloud-agentic-iot`, in the profile's Region, in an account labelled `Dev` or not labelled at all. An account labelled anything else stops it.
- Safe to run again after a partial install or a partial uninstall: each step looks for what is still there.

<a id="uninstall-by-hand"></a>

**What to undo by hand.** The install's own clicks (steps 3, 5 and 7 to 11) are not metadata the script can delete. In this order, each only if you want it gone:

| Step | What | Where |
|---|---|---|
| 8 | The agent in Slack, and the org connection | Slack **Admin** → **Manage Agentforce** → remove the agent. **Tools & settings** → **Manage Salesforce Organizations** → disconnect the org |
| 10 | The portal chat | Setup → **Embedded Service Deployments** → `Patient_Portal_Chat`: deactivate, delete. **Messaging Settings** → channel `Patient_Portal_Chat`: deactivate, delete. **Certificate and Key Management** → `Patient_Portal_Chat`: delete. **CORS** → the `my.site.com` entry: delete. **Sites** → each `ESW_…` site: deactivate |
| 10 | The portal permission set | Workspaces → **Administration** → **Members**: take **Patient Portal User** out of the selected permission sets, Save. Then Setup → **Permission Sets** → **Patient Portal User** → Delete, and run the uninstall again |
| 10 | The chat routing | Setup → **Flows** → `Route_Patient_Portal_Chat` → Delete; **Routing Configurations** → `Care_Team_Chat` → Delete. Salesforce may refuse while the offline site holds them: then leave them |
| 11 | The MCP servers | Setup → **Agentforce Registry** → both entries → Delete |
| 9 | Data Cloud's readings | Data Cloud → **Data Streams** → the Room Readings stream → Delete (with its data object), then **Data Model** → `Room_Readings`, then **Other Connectors** → `Room Readings S3` |
| 5 | The Slack app and workspace | [api.slack.com/apps](https://api.slack.com/apps) → **Cloud Agentic IoT APP** → **Delete App**, or delete the whole workspace |
| | Optional tidy-up | Object Manager → Asset → **Record Types** (already inactive) → Delete; Asset → **Account** field → clear the lookup filter; Case → **Case Origin** → the four project values; **Deleted Objects** and Asset's **Deleted Fields** → Erase (they count against limits for 15 days) |
| 4 | Your sign-ins | `sf org logout --target-org test-cloud-agentic-iot`. Keep `scripts/server-integration.key` and `.crt`: the next install reuses them |
| 2 | The AWS project | Empty after the uninstall. Close it in AWS Settings when you are done with it |

**What can't be undone, and stays.** The patient portal site (offline: Salesforce has no Delete for an Experience Cloud site, in Setup or any API) and the parts it holds, Person Accounts, Digital Experiences, the Einstein and Agentforce switches, Data Cloud itself, and deactivated users. They cost nothing; a reinstall into the same org deploys over the site, and a new org has none of them. The boards keep their old certificates until step 12 provisions them again.

**Measured.** It prints how many of each kind it found and removed, and how long it took. The logs of both sides stay in a temporary folder it names at the end.

**Cost.** Nothing to run. Afterwards the account costs nothing for the project, apart from the bootstrap stack's budget (free) if you made one.

[Troubleshooting: Uninstall](TROUBLESHOOTING.md#uninstall) · [Step map](#step-map) · [Docs home](index.md)

---

[← Docs home](index.md) · [Start here](START-HERE.md) · [Quick Install Guide](INSTALL.md) · [Troubleshooting](TROUBLESHOOTING.md)
