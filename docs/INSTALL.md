# Quick Install Guide

Every feature, from a fresh clone to a working system, in order: copy each block, paste it, and go on. Why each step is done this way: the [Detailed Install Guide](INSTALL-GUIDE.md#quick-install-explained), same step numbers; each step ends with a link to its explanation.

> [!NOTE]
> **This install is a test setup.** Steps 1 to 13 use an AWS project and a free Salesforce Developer Edition org, which are right for trying the system out. For real use, and for the Dev and Prod pipelines in step 14, use regular AWS accounts and paid Salesforce orgs. Why: [Detailed Install Guide, test setup or real use](INSTALL-GUIDE.md#test-or-real-use).

<a id="step-map"></a>

**Step map.** Not sure which guide to follow? [Start here](START-HERE.md).

| # | Step | Where you work |
|---|---|---|
| [0](#step-0) | [Order the parts and print the cases](#step-0) | <img class="pi" src="images/platforms/electronics.svg" alt="Electronics (wiring)" title="Electronics (wiring)" width="20" height="20"> Amazon + 3D printer |
| [1](#step-1) | [Install the tools](#step-1) | <img class="pi" src="images/platforms/terminal.svg" alt="Terminal" title="Terminal" width="20" height="20"> Terminal |
| [2](#step-2) | [Create the AWS project and the Salesforce org](#step-2) | <img class="pi" src="images/platforms/aws.svg" alt="AWS" title="AWS" width="20" height="20"> <img class="pi" src="images/platforms/salesforce.svg" alt="Salesforce" title="Salesforce" width="20" height="20"> Browser |
| [3](#step-3) | [Turn on the org's features](#step-3) | <img class="pi" src="images/platforms/salesforce.svg" alt="Salesforce" title="Salesforce" width="20" height="20"> Setup |
| [4](#step-4) | [Clone and sign in](#step-4) | <img class="pi" src="images/platforms/terminal.svg" alt="Terminal" title="Terminal" width="20" height="20"> <img class="pi" src="images/platforms/git.svg" alt="Git and GitHub" title="Git and GitHub" width="20" height="20"> Terminal |
| [5](#step-5) | [Make the Slack app](#step-5) | <img class="pi" src="images/platforms/slack.svg" alt="Slack" title="Slack" width="20" height="20"> Slack |
| [6](#step-6) | [Deploy everything in one run](#step-6) | <img class="pi" src="images/platforms/terminal.svg" alt="Terminal" title="Terminal" width="20" height="20"> <img class="pi" src="images/platforms/aws.svg" alt="AWS" title="AWS" width="20" height="20"> <img class="pi" src="images/platforms/salesforce.svg" alt="Salesforce" title="Salesforce" width="20" height="20"> Terminal + Setup |
| [7](#step-7) | [Let Salesforce call AWS](#step-7) | <img class="pi" src="images/platforms/salesforce.svg" alt="Salesforce" title="Salesforce" width="20" height="20"> <img class="pi" src="images/platforms/aws.svg" alt="AWS" title="AWS" width="20" height="20"> Setup + terminal |
| [8](#step-8) | [Slack](#step-8) | <img class="pi" src="images/platforms/slack.svg" alt="Slack" title="Slack" width="20" height="20"> <img class="pi" src="images/platforms/salesforce.svg" alt="Salesforce" title="Salesforce" width="20" height="20"> Slack + Setup |
| [9](#step-9) | [Data Cloud](#step-9) | <img class="pi" src="images/platforms/data-cloud.svg" alt="Data Cloud" title="Data Cloud" width="20" height="20"> Data Cloud |
| [10](#step-10) | [Patient portal with Enhanced Chat](#step-10) | <img class="pi" src="images/platforms/portal.svg" alt="Portal (Experience Cloud)" title="Portal (Experience Cloud)" width="20" height="20"> <img class="pi" src="images/platforms/terminal.svg" alt="Terminal" title="Terminal" width="20" height="20"> Setup + terminal |
| [11](#step-11) | [MCP servers](#step-11) | <img class="pi" src="images/platforms/agentforce.svg" alt="Agentforce" title="Agentforce" width="20" height="20"> Setup |
| [12](#step-12) | [Add the boards](#step-12) | <img class="pi" src="images/platforms/esp32.svg" alt="ESP32" title="ESP32" width="20" height="20"> <img class="pi" src="images/platforms/electronics.svg" alt="Electronics (wiring)" title="Electronics (wiring)" width="20" height="20"> Board + terminal |
| [13](#step-13) | [Check that it works](#step-13), then the [use case scenarios](TRY-IT.md) | <img class="pi" src="images/platforms/salesforce.svg" alt="Salesforce" title="Salesforce" width="20" height="20"> App |
| [14](#step-14) | [Dev and Prod pipelines](#step-14) | <img class="pi" src="images/platforms/git.svg" alt="Git and GitHub" title="Git and GitHub" width="20" height="20"> <img class="pi" src="images/platforms/aws.svg" alt="AWS" title="AWS" width="20" height="20"> GitHub + terminal |

> [!IMPORTANT]
>
> ### ⏱️ About 1 hour to set up + 1 hour for use cases, plus about 20 minutes for each board. Order and print (step 0) a few days before.

> [!IMPORTANT]
> **How to read a command block.** Every block starts with **Paste into your terminal** and how often to run it. Copy the whole block (the **Copy** button), paste it into the terminal in the `Cloud-Agentic-IoT` folder, and press Enter.
>
> **Fill in first.** A block that needs your own values has them on its first lines, with a **Fill in first** list above it. Replace only the text between the quotes, including the `<` `>`: `EMAIL='<your email>'` becomes `EMAIL='you@example.com'`.

> [!WARNING]
> Keys, passwords and tokens are typed only into your own terminal or into Salesforce Setup. Never paste them into a file in the repo, a chat or an issue.

<a id="resume"></a>

> [!NOTE]
> **Coming back later, or in a new terminal.** Run these lines first, every time. Your logins, the repo and the files you made stay.
>
> **Paste into your terminal.** In every new terminal, before any other block. If you chose your own name in step 4, put it between the quotes.
>
> ```bash
> NAME='test-cloud-agentic-iot'
> cd ~/Cloud-Agentic-IoT
> export AWS_PROFILE="$NAME" SF_TARGET_ORG="$NAME"
> echo "AWS profile $AWS_PROFILE, org $SF_TARGET_ORG"
> ```

<a id="step-0"></a>

## 0. Order the parts and print the cases

<div class="yt-video"><iframe src="https://www.youtube-nocookie.com/embed/4pQy2ARIRy0" title="Video: 0. Order the parts and print the cases" loading="lazy" allow="accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe></div>

Do this first: the parts take a few days to arrive, and step 12 puts them in the cases.

### Parts for both devices

The monitored device (arm cuff) and the corp ticket gauge (desk gauge with a bell). Each part has a link for Amazon Canada (CA), USA (US), the EU (amazon.de, ships across the EU) and Mexico (MX). Prices are amazon.ca, checked Dec 2, 2026. Listings and prices change: when a link is gone, search for the part's name.

| Photo | Part | Order | Used in | Buy on Amazon | Price (CA$) |
|---|---|---|---|---|---|
| <img src="images/parts/esp32.jpg" alt="ESP32 development board" width="120"> | ESP32 38-pin development board, ESP-WROOM-32, CP2102, 2-pack (KeeYees) | 1 pack | both devices, 1 board each | [CA](https://www.amazon.ca/dp/B07QCP2451) · [US](https://www.amazon.com/dp/B07QCP2451) · [EU](https://www.amazon.de/dp/B0B4DPKJTQ) · [MX](https://www.amazon.com.mx/dp/B0F5GG3R82) | 24.99 |
| <img src="images/parts/dht11.jpg" alt="DHT11 temperature sensor" width="120"> | DHT11 temperature and humidity sensor, bare 4-pin, 5 pcs (Walfront) | 1 pack | monitored device | [CA](https://www.amazon.ca/dp/B0B2Y1NNWC) · [US](https://www.amazon.com/dp/B0C2QBSDFQ) · [EU](https://www.amazon.de/dp/B0CMQF8RYY) · [MX](https://www.amazon.com.mx/dp/B0HFRZSYCQ) | 9.41 |
| <img src="images/parts/servo.jpg" alt="SG90 micro servo" width="120"> | SG90 9 g micro servo with horns and screws, 4 pcs | 1 pack | both devices, 1 servo each | [CA](https://www.amazon.ca/dp/B09CGYX76S) · [US](https://www.amazon.com/dp/B0DFL7QZRJ) · [EU](https://www.amazon.de/dp/B0H5QPQ7D5) · [MX](https://www.amazon.com.mx/dp/B0GHYCDL5K) | 12.99 |
| <img src="images/parts/resistor.jpg" alt="10 kilo-ohm resistor" width="120"> | 10 kΩ 1/4 W resistor, 200 pcs | 1 pack | monitored device, across DHT11 legs 1 and 2 | [CA](https://www.amazon.ca/dp/B0C2Q2JS7D) · [US](https://www.amazon.com/dp/B07DHGKYL6) · [EU](https://www.amazon.de/dp/B0C2Q2JS7D) · [MX](https://www.amazon.com.mx/dp/B0C2Q2JS7D) | 7.99 |
| <img src="images/parts/jumpers.jpg" alt="Dupont jumper wires" width="120"> | ELEGOO 120 Dupont jumper wires, M-F, M-M, F-F, 20 cm | 1 kit | both devices | [CA](https://www.amazon.ca/dp/B01EV70C78) · [US](https://www.amazon.com/dp/B01EV70C78) · [EU](https://www.amazon.de/dp/B01EV70C78) · [MX](https://www.amazon.com.mx/dp/B01EV70C78) | 12.99 |
| | **Total, required parts** | | | | **68.37** + tax |

### Optional: parts you may already have

Buy these only if you do not have them. The bell is 3D printed with the cases (`gauge-printed-bell`, hung from `gauge-hanger-for-32mm-bell`), so the metal bell is an extra: it rings, where the printed one ticks.

| Photo | Part | Order | Used in | Buy on Amazon | Price (CA$) |
|---|---|---|---|---|---|
| <img src="images/parts/usbc.jpg" alt="USB cable" width="120"> | USB-A data cable to the board's port (micro-USB for the KeeYees board), 2-pack | 1 pack | both devices: flashing and power | [CA](https://www.amazon.ca/dp/B0719H12WD) · [US](https://www.amazon.com/dp/B0719H12WD) · [EU](https://www.amazon.de/dp/B085S9XQ2M) · [MX](https://www.amazon.com.mx/dp/B0CLRT6HDD) | 12.61 |
| <img src="images/parts/charger.jpg" alt="USB wall charger" width="120"> | USB wall charger, 2 USB-A ports, 5 V 2.1 A | 1 | both devices: power | [CA](https://www.amazon.ca/dp/B0DM5T854F) · [US](https://www.amazon.com/dp/B07L1MPGHY) · [EU](https://www.amazon.de/dp/B08P898L25) · [MX](https://www.amazon.com.mx/dp/B07L1MPGHY) | 14.99 |
| <img src="images/parts/solder.jpg" alt="Soldering iron" width="120"> | 60 W soldering iron kit with solder and stand (HANDSKIT) | 1 kit | monitored device: the resistor | [CA](https://www.amazon.ca/dp/B075KLBQCV) · [US](https://www.amazon.com/dp/B0756VKPTB) · [EU](https://www.amazon.de/dp/B0CZN1GZT6) · [MX](https://www.amazon.com.mx/dp/B08HHY7J7D) | 23.99 |
| <img src="images/parts/bell.jpg" alt="Small metal bell" width="120"> | PATIKIL mini cow bells, 36 mm, silver, 4 pcs | 1 pack | corp ticket gauge, in place of the printed bell | [CA](https://www.amazon.ca/dp/B0CWNGM2FJ) · [US](https://www.amazon.com/dp/B0CWNGM2FJ) · [EU](https://www.amazon.de/dp/B0CWNGM2FJ) · [MX](https://www.amazon.com.mx/dp/B0CWNGM2FJ) | 17.39 |
| | **Total, optional parts** | | | | **68.98** + tax |

All parts together: CA$137.35 + tax.

Where a store does not sell the same listing, its link goes to the closest match: US and EU have a different bare DHT11, SG90 pack and soldering kit; US also a 100-pack of the same resistor; EU a 38-pin CP2102 board with a USB-C port, so its cable is USB-C; MX the 38-pin DIYables board with USB-C (the KeeYees is out of stock there) with a USB-C cable, one bare DHT11, a 60 W soldering kit. Chargers outside Canada are a local 2-port 5 V 2.1 A plug. On the US KeeYees page, pick the 38PIN option.

Photo credits: [part photos](images/parts/CREDITS.md).

<a id="print-the-cases"></a>

### Print the cases

<div class="yt-video"><iframe src="https://www.youtube-nocookie.com/embed/Y2WRp0v3C2Q" title="Video: 3D printing the corp ticket gauge" loading="lazy" allow="accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe></div>

<img src="images/parts/printed-cuff.jpg" alt="Printed monitored device: arm cuff with the hub" width="240"> <img src="images/parts/printed-gauge.jpg" alt="Printed corp ticket gauge with the bell" width="240">

1. Download the print file for your printer from [`hardware/cases/print-beds`](https://github.com/CloudArchitect101/Cloud-Agentic-IoT/tree/Dev/hardware/cases/print-beds). Each file holds every part, laid out:

   | Printer | Open in Bambu Studio, OrcaSlicer or PrusaSlicer |
   |---|---|
   | Bambu Lab X2D | `x2d-one-plate/all-parts-x2d-plate-standing.3mf`: both devices in one print |
   | Bambu Lab A1 mini (180 x 180 mm) | `a1mini-two-beds/a1mini-oneset-bed1.3mf` and `a1mini-oneset-bed2.3mf` |
   | Any 220 x 220 mm bed | `cuff-220x220-bed1.3mf`, `gauge-220x220-bed1.3mf` and `gauge-220x220-bed2.3mf` |

2. Slice with these settings and print:

   | Setting | Value |
   |---|---|
   | Plastic | PLA, white: ELEGOO PLA 1.75 mm, 1 kg: [CA](https://www.amazon.ca/dp/B0BM4QWPK9) · [US](https://www.amazon.com/dp/B0D421LTJ1) · [EU](https://www.amazon.de/dp/B0CD7B7ZKK) · [MX](https://www.amazon.com.mx/dp/B0BM7446JH), CA$22.99. One spool covers both devices (about 270 g) |
   | Layer height | 0.2 mm |
   | Walls | 3 |
   | Infill | 20% |
   | Supports | Off |
   | Brim | 8 to 10 mm on the standing dial plate |

3. Paint the raised art on the dial plate: the CLEAR mark green, the sweep arc red, the words and bell black.

> [!TIP]
> **Check before you go on.** The parts are ordered, and you have the printed cuff, sensor lid, hub, hub lid and wiper, and the dial plate, tub, needle, mast and hanger.

<a id="step-1"></a>

## 1. Install the tools

<div class="yt-video"><iframe src="https://www.youtube-nocookie.com/embed/Si_RDJNxHgk" title="Video: 1. Install the tools" loading="lazy" allow="accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe></div>

| Tool | Version | Install (macOS) | For |
|---|---|---|---|
| Node.js | 22+ | `brew install node` | everything |
| Salesforce CLI `sf` | 2.136+ | `npm install --global @salesforce/cli` | everything |
| AWS CLI | 2.32.0+ | `brew install awscli` | everything |
| jq | any | `brew install jq` | everything |
| arduino-cli | latest | `brew install arduino-cli` | boards (step 12) |
| uv | latest | `brew install uv` | MCP server (step 11) |
| GitHub CLI `gh` | latest | `brew install gh` | pipelines (step 14) |

**Paste into your terminal.** Once per computer. It installs the ESP32 board support and the four libraries the firmware needs for the boards in step 12.

```bash
arduino-cli core install esp32:esp32
arduino-cli lib install "PubSubClient" "ArduinoJson" "DHT sensor library" "ESP32Servo"
```

On Linux or Windows, the same tools: [SETUP.md §0](SETUP.md#0-prerequisites--install-the-tooling).

> [!TIP]
> **Check before you go on.** Each of these prints a version at least as new as the table: `node --version`, `sf --version`, `aws --version`, `jq --version`, `uv --version`, `gh --version`. `arduino-cli core list` shows `esp32:esp32`.

**What it looks like when it worked:** every tool prints a version, and `esp32:esp32` is installed.

<img src="images/screenshots/install/step-01-tool-versions.png" alt="Terminal: every tool prints its version, and arduino-cli lists the esp32 core" width="560" style="max-width:100%;height:auto">

<a id="step-2"></a>

## 2. Create the AWS project and the Salesforce org

<div class="yt-video"><iframe src="https://www.youtube-nocookie.com/embed/4E9d1aGfHG8" title="Video: 2. Create the AWS project and the Salesforce org" loading="lazy" allow="accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe></div>

1. Create an AWS **project** in [AWS Settings](https://settings.aws.com) on the paid plan, and set a monthly spend limit (the lowest is $20). Keep it a plain project with its advanced features off: that is what keeps the spend limit in place. Note its Region.
2. **Ask AWS to enable Bedrock.**

   > [!NOTE]
   > **Optional, still in progress: skip this for now.** The install finishes without Bedrock.

   Signed in to the project: [Support Center](https://support.console.aws.amazon.com/support/home#/case/create) → **Account and billing** → **Account**. Ask: "Please enable Amazon Bedrock for Titan Text Embeddings V2 in my Region for this new account." Then carry on: the install does not wait for the answer. Only the agent's SOP answers ([use case scenario 2](TRY-IT.md#scenario-2)) need Bedrock, and step 6 names the one command that turns them on once AWS has enabled it.
3. Sign up for a free **Developer Edition** org at [developer.salesforce.com/signup](https://developer.salesforce.com/signup). It comes with every Salesforce licence the install uses ([the list](INSTALL-GUIDE.md#org-licences)).

> [!TIP]
> **Check before you go on.** AWS Settings shows the project with its spend limit, and you can sign in to the new Developer Edition org.

<a id="step-3"></a>

## 3. Turn on the org's features

<div class="yt-video"><iframe src="https://www.youtube-nocookie.com/embed/T_1KZQuNBJY" title="Video: 3. Turn on the org's features" loading="lazy" allow="accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe></div>

| Setup page | Do |
|---|---|
| **Einstein Setup** | **Turn on Einstein** |
| **Agentforce Agents** | Turn on **Agentforce** |
| **Account Settings** | **Enable Person Accounts** |
| **Profiles** → your profile → **Object Settings** → **Accounts** → **Edit** | Record Types: tick **Person Account** and make it the default, keep **Business** ticked → **Save** |
| **Digital Experiences** → **Settings** | **Enable Digital Experiences**, then turn on **Allow using standard external profiles for self-registration, user creation, and login** |
| **Omni-Channel Settings** | **Enable Omni-Channel** |
| **Messaging Settings** | Turn on **Messaging** |

> [!TIP]
> **Check before you go on.** Reload each Setup page in the table: every switch stays on. In the Accounts tab, **New** offers the **Person Account** record type.

**What it looks like when it worked:** Einstein on, Omni-Channel enabled, Messaging on (the channel in its list comes in step 10).

<img src="images/screenshots/install/step-03-einstein-on.png" alt="Einstein Setup with Turn on Einstein switched on" width="720" style="max-width:100%;height:auto">
<img src="images/screenshots/install/step-03-omni-channel-on.png" alt="Omni-Channel Settings with Enable Omni-Channel ticked" width="720" style="max-width:100%;height:auto">
<img src="images/screenshots/install/step-03-messaging-on.png" alt="Messaging Settings with Messaging switched on" width="720" style="max-width:100%;height:auto">

<a id="step-4"></a>

## 4. Clone and sign in

<div class="yt-video"><iframe src="https://www.youtube-nocookie.com/embed/UZy03ByRako" title="Video: 4. Clone and sign in" loading="lazy" allow="accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe></div>

This guide calls your AWS profile and org alias `test-cloud-agentic-iot`, for simplicity, so every block pastes as it is. Any name works (letters, digits and `-`): change it here and in the [resume lines](#resume).

**Fill in first:**
- `REGION='us-east-2'`: your project's Region from step 2. Example: `REGION='ca-central-1'`.

**Paste into your terminal.** Once per computer. It clones the repo and signs you in to AWS and to the org in your browser.

```bash
NAME='test-cloud-agentic-iot'
REGION='us-east-2'
git clone https://github.com/CloudArchitect101/Cloud-Agentic-IoT.git
cd Cloud-Agentic-IoT
aws login --profile "$NAME"
aws configure set region "$REGION" --profile "$NAME"
sf org login web --alias "$NAME"
export AWS_PROFILE="$NAME" SF_TARGET_ORG="$NAME"
```

**Paste into your terminal.** Once per org. It lists the Customer Community licences the patient portal (step 10) uses.

```bash
sf data query --target-org "$NAME" \
  --query "SELECT Name, TotalLicenses, UsedLicenses FROM UserLicense WHERE Name LIKE '%Community%'"
```

> [!TIP]
> **Check before you go on.** `aws sts get-caller-identity` prints your project's account, and `sf org display --target-org "$NAME"` shows **Connected Status** `Connected`. The licence query above lists at least one Customer Community licence.

**What it looks like when it worked:** the org has Customer Community licences for the portal.

<img src="images/screenshots/install/step-04-community-licences.png" alt="Terminal: the licence query lists the Customer Community licences" width="720" style="max-width:100%;height:auto">

<a id="step-5"></a>

## 5. Make the Slack app

<div class="yt-video"><iframe src="https://www.youtube-nocookie.com/embed/NfwSMtH2Ibw" title="Video: 5. Make the Slack app" loading="lazy" allow="accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe></div>

First a free Slack workspace of your own:

1. Go to [slack.com/get-started#/createnew](https://slack.com/get-started#/createnew), enter your email, and type the code Slack emails you.
2. **Create a workspace**: name it `Cloud Agentic IoT`, and enter your name.
3. At the invite page, click **Skip this step**, and leave the paid trial. Slack opens the workspace.

Then the app: at [api.slack.com/apps](https://api.slack.com/apps) → **Create New App** → **From scratch**, name `Cloud Agentic IoT APP`, pick your workspace → **Create App**. Then **Basic Information** → **App Credentials** → **Signing Secret** → **Show**. Step 6 asks for it.

> [!TIP]
> **Check before you go on.** You have the Slack app's **Signing Secret**.

<a id="step-6"></a>

## 6. Deploy everything in one run

<div class="yt-video"><iframe src="https://www.youtube-nocookie.com/embed/DjQiZxcGnj4" title="Video: 6. Deploy everything in one run" loading="lazy" allow="accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe></div>

**Paste into your terminal.** Once per org. It makes the integration certificate, user and External Client App, deploys AWS and Salesforce, and asks for two values as it goes (typing is hidden).

```bash
scripts/install.sh Dev
```

When it asks for the **consumer key**: Setup → **External Client App Manager** → **Cloud Agentic IoT Integration** → **Settings** → **OAuth Settings** → **Edit**: tick **Enable OAuth**, Callback URL `http://localhost:1717/OauthRedirect`, scopes **Manage user data via APIs (api)** and **Perform requests at any time (refresh_token, offline_access)**, tick **Enable JWT Bearer Flow**, upload `scripts/server-integration.crt` → **Save**. Then **Consumer Key and Secret**: copy the **Consumer Key** and paste it. When it asks for the **Slack signing secret**, paste the one from step 5.

**Paste into your terminal.** Once. It prints the integration username AWS signs in as: the user `scripts/install.sh` made.

```bash
aws lambda get-function-configuration --function-name cloud-agentic-iot-salesforce-sync \
  --query Environment.Variables.SALESFORCE_USERNAME --output text
```

> [!TIP]
> **Check before you go on.** `scripts/install.sh` ends by showing the Salesforce caller's key for step 7 (once) and printing the values for the next steps. The App Launcher shows **Cloud Agentic IoT**, and the last command prints the integration username `scripts/install.sh` printed.

**What it looks like when it worked:** the queue takes Cases, and you are its member.

<img src="images/screenshots/install/step-06-queue-members.png" alt="Setup: the Care Team Queue takes Cases, with one member" width="720" style="max-width:100%;height:auto">

<a id="lost-setup-values"></a>

> [!NOTE]
> **Optional: only if you lost the values.** Saved the key, the secret and the values `scripts/install.sh` printed at the end? Go on to step 7 and don't run this. Lost them, or closed the terminal? Don't run the install again.
>
> **Paste into your terminal.** It prints the same values again in a few seconds and changes nothing.
>
> ```bash
> scripts/show-setup-values.sh Dev
> ```
>
> It can't print the **STS Access Secret**: AWS shows it only once. Lost the secret too? This deletes the old key and shows a new key and secret once. Have step 7 open, because Salesforce can't call AWS until you type them there.
>
> **Paste into your terminal.**
>
> ```bash
> NEW_KEY=yes scripts/create-salesforce-caller.sh Dev
> ```

<a id="step-7"></a>

## 7. Let Salesforce call AWS

<div class="yt-video"><iframe src="https://www.youtube-nocookie.com/embed/fzVSDVH6Kr4" title="Video: 7. Let Salesforce call AWS" loading="lazy" allow="accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe></div>

**Type the key and the role into the external credential.** Setup → **Named Credentials** → **External Credentials** → `AWS_IoT_Relay_Credential`:

1. **Edit**: type the **STS Access Key** and **STS Access Secret** that step 6 showed under **Step 7b: type these into Salesforce now**, then **Save**.
2. Under **Principals**, edit `SalesforceCaller`: type the role ARN into **IAM Role ARN**, then **Save**. It is the `IAM Role ARN (principal)` line under the key, the same as the `Step 7b, IAM Role ARN` line at the end, and it has `:role/`, not `:user/`.

> [!TIP]
> **Check before you go on.** Open the app's **Home** tab: the cost card shows this month's AWS spend against your limit, as in the [picture on Start here](START-HERE.md#what-success-looks-like).

**What it looks like when it worked:** the Home tab reads this month's AWS spend from AWS.

<img src="images/screenshots/install/step-07-cost-card.png" alt="Home tab: Platform cost and limits card with this month's AWS spend against the budget" width="720" style="max-width:100%;height:auto">

<a id="step-8"></a>

## 8. Slack

<div class="yt-video"><iframe src="https://www.youtube-nocookie.com/embed/W0BWjobKbYk" title="Video: 8. Slack" loading="lazy" allow="accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe></div>

`PatientExternalESP32` is the name you give the monitored device in step 12.

**a. The `/patient-status` command** (the `Cloud Agentic IoT APP` Slack app from step 5):

1. In your browser (not the Slack app), open [api.slack.com/apps](https://api.slack.com/apps) → **Cloud Agentic IoT APP**.
2. Left menu, under **Features**: **Slash Commands** → **Create New Command**: Command `/patient-status`, Request URL = the Slack Request URL step 6 printed, usage hint `PatientExternalESP32` → **Save**.
3. Left menu, under **Settings**: **Install App** → **Install to Workspace** (the button shows your workspace's name) → **Allow**.
4. In the Slack app, in any channel: `/patient-status PatientExternalESP32`.

**b. The Patient Care Agent in Slack:**

1. In Slack, as the workspace owner: **Tools & settings** → **Manage Salesforce Organizations** → **Connect Salesforce Org**: paste your My Domain URL, leave **Map user accounts automatically** off (you map users yourself in step 3) → **Request Connection**.
2. In Salesforce: Setup → Quick Find **Slack** → **Manage Slack Connection** → approve. Back in Slack's **Manage Salesforce Organizations**, open the pending connection → **Activate**.
3. Same page → the org → **Users** → **Add Individually**: yourself.
4. Sign in to Salesforce from Slack: the **Bring Salesforce data into Slack** prompt → **Sign in to Salesforce** (or your workspace name → **Preferences** → **Salesforce**) → **Continue** → **Continue to Salesforce** → your Salesforce login → **Allow**. The **Users** page now shows you as **Authenticated**.
5. Slack **Admin** → **Manage Agentforce** → **Review agent** → **Install Agent**.
6. In Salesforce, **Agentforce Builder** → **Patient Care Agent** → **Deactivate**, then **Activate**. Quit Slack (Cmd+Q) and reopen it.
7. DM the agent: "What is PatientExternalESP32 reading?"

> [!TIP]
> **Check before you go on.** `/patient-status` answers in the channel, and the agent answers your DM. Both show the board's live reading once you add it in step 12.

**What it looks like when it worked:** `/patient-status` answers only you, with the live reading and the last saved event.

<img src="images/screenshots/install/step-08-slack-patient-status.png" alt="Slack: /patient-status PatientExternalESP32 answers only you with the live reading and the last saved event" width="720" style="max-width:100%;height:auto">

<a id="step-9"></a>

## 9. Data Cloud

<div class="yt-video"><iframe src="https://www.youtube-nocookie.com/embed/xbKlKILhB3A" title="Video: 9. Data Cloud" loading="lazy" allow="accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe></div>

1. **Data Cloud instance.** Setup → Quick Find **Data Cloud Setup** → **Data Cloud Setup Home** → **Set Up Your Data Cloud Instance** → **Get Started**. Wait until every automated step on that page shows done; do 2 meanwhile.
2. **Its key**, typed into the connection in step 3 and nowhere else.

   **Paste into your terminal.** Once per AWS account. It prints the reader user's access key and secret once.

   ```bash
   aws iam create-access-key --user-name cloud-agentic-iot-data-cloud-reader
   ```

3. **Connection.** Data Cloud Setup → **Other Connectors** → **New** → **Amazon S3**: Name `Room Readings S3`, **Bucket Name** = the Data Cloud bucket step 6 printed, **Parent Directory** `datacloud/room-readings/`, **Access Key/Secret Based** with the key from 2. **Test Connection** → **Save**.
4. **Data stream.** Data Streams → **New** → **Amazon S3** → `Room Readings S3`:

   | Setting | Value |
   |---|---|
   | File Type / File Name | CSV, `room-readings-*.csv` (Import from Directory empty) |
   | Source | `AWS_IoT`. Letters, digits and single underscores only: no spaces, starts with a letter, no `__`, no `_` at the end, unique in the org |
   | Data lake object | New, `Room_Readings`. `reading_ts` and `received_ts` DateTime, `temperature_c`, `humidity_pct` and `alert_temperature_c` Number, the rest Text |
   | Date format of `reading_ts` and `received_ts` | Not in the list: choose the manual (custom) format and type `yyyy-MM-dd'T'HH:mm:ss.SSSXXX`. The CSV writes them as `2026-11-19T18:00:00.123Z` (UTC, milliseconds, a literal `Z`) |
   | Category / primary key / event time | Engagement, `reading_id`, `reading_ts` |
   | Refresh | **Upsert**, the most frequent schedule |

   **Deploy**, then **Refresh Now**.

5. **Mapping.** On the stream, **Start** the mapping → **New Custom Object** `Room_Readings`, every field under the same name, `reading_id` as primary key → Save.

> [!TIP]
> **Check before you go on.** Data Cloud Setup Home shows the instance set up, the data stream is deployed, and its mapping to `Room_Readings` is saved.

**What it looks like when it worked:** the data stream is active (its record count grows once the boards send readings in step 12).

<img src="images/screenshots/install/step-09-data-stream-active.png" alt="Data Streams list: Room_Readings from Amazon S3, last run Success, status Active, with records" width="720" style="max-width:100%;height:auto">

<a id="step-10"></a>

## 10. Patient portal with Enhanced Chat

<div class="yt-video"><iframe src="https://www.youtube-nocookie.com/embed/RMd9iYyNDhk" title="Video: 10. Patient portal with Enhanced Chat" loading="lazy" allow="accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe></div>

1. **Chat deployment.** First the channel: Setup → **Messaging Settings** → **New Channel** → **Enhanced Chat**. Name `Patient_Portal_Chat` and domain = the site's `*.my.site.com` domain, Routing Type **Omni-Flow**, Flow `Route_Patient_Portal_Chat`, Fallback Queue **Care Team Queue** → **Save**. Open it → **Embedded Service Deployments** → **Switch to V2** → **Publish**.
2. **User verification.** First the chat certificate: Setup → **Certificate and Key Management** → **Create Self-Signed Certificate**: Label and Unique Name `Patient_Portal_Chat`, key size 2048, **Exportable Private Key off**. Download the `.crt`, then:

   **Fill in first:**
   - `CRT=~/Downloads/Patient_Portal_Chat.crt`: where your browser saved the certificate. Change it only if it isn't in `~/Downloads`.

   **Paste into your terminal.** Once per org. It makes `~/Downloads/patient-portal-chat-key.json`, which you upload next.

   ```bash
   CRT=~/Downloads/Patient_Portal_Chat.crt
   node scripts/portal-chat-jwk.mjs "$CRT" patient-portal-chat-1 > ~/Downloads/patient-portal-chat-key.json
   ```

   Then Setup → **Enhanced Chat User Verification** → **JSON Web Keys** → **New Key**: name `Patient_Portal_Key`, upload `~/Downloads/patient-portal-chat-key.json`. Then **JSON Web Keysets** → **New Keyset**: name `Patient_Portal_Keyset`, issuer `cloud-agentic-iot-patient-portal`, add the key. In **Messaging Settings**, open the channel row's dropdown menu → **Edit**: tick **Add User Verification**, save. Then **Messaging Settings** → select the channel → scroll down to **User Verification Configuration** → **New** → `Patient_Portal_Keyset`.
3. **The site's chat link.** Go to Setup → **Digital Experiences** → **All Sites** and copy `<the site URL>` from the **URL** column of the `ESW…` site (example `https://yourdomain.develop.my.site.com/ESWPatientPortal1700000000000`).

   **Fill in first:**
   - `CHAT_SITE_URL='<the site URL>'`: the URL you just copied. Example: `CHAT_SITE_URL='https://yourdomain.develop.my.site.com/ESWPatientPortal1700000000000'`.

   **Paste into your terminal.** Once per org.

   ```bash
   CHAT_SITE_URL='<the site URL>'
   scripts/set-portal-chat-url.sh "$NAME" "$CHAT_SITE_URL"
   ```

4. **Check it.** Read-only: it names anything still missing and the command or Setup page that fixes it.

   **Paste into your terminal.**

   ```bash
   scripts/check-portal-chat.sh "$NAME"
   ```

> [!TIP]
> **Check before you go on.** `check-portal-chat.sh` printed no MISSING line.

<a id="step-11"></a>

## 11. MCP servers

<div class="yt-video"><iframe src="https://www.youtube-nocookie.com/embed/JcTRw2BV62k" title="Video: 11. MCP servers" loading="lazy" allow="accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe></div>

**a. Our MCP server in Claude Code**

**Fill in first:**
- `MCP_URL`: the "Step 11, MCP endpoint" URL step 6 printed. Example: `'https://abc123.lambda-url.us-east-2.on.aws/'`.
- `REGION`: your Region. Example: `'us-east-2'`.

**Paste into your terminal.** Once, in the repo folder.

```bash
MCP_URL='<MCP endpoint>'
REGION='<your region>'
claude mcp add cloud-agentic-iot -- uvx mcp-proxy-for-aws-cli@latest "$MCP_URL" \
  --service lambda --region "$REGION" --profile "$NAME"
```

<a id="espressif-mcp"></a>

**b. Espressif's MCP servers in both agents**

| Name in Registry | URL | Tools to allowlist |
|---|---|---|
| `ESPPilot` | `https://mcp.esp-pilot.espressif.com/mcp` | `catalog_list_socs`, `catalog_list_bmgr_boards`, `catalog_list_bmgr_peripherals` |
| `ESPComponentRegistry` | `https://components.espressif.com/mcp` | `search_components`, `fetch_component_detailed_information` |

1. **Register both servers.** Setup → **Agentforce Registry** → **New** → name and URL from the table (letters and digits only), authentication **No Authentication** → **Create and Continue** → allowlist that row's tools → **Save**.
2. **Add the actions.** Agentforce Builder → **Patient Care Agent** → subagent **ESP32 Hardware Questions** → add the five actions → **Commit** → **Activate**. Repeat in **Patient Portal Agent**, subagent **ESP32 Hardware**.

> [!TIP]
> **Check before you go on.** `claude mcp list` shows `cloud-agentic-iot`, `node scripts/lib/mcp-probe.js` reports both servers answering, and in Agentforce Builder both ESP32 subagents list the five actions on the active version. To try them, see [use case 5](TRY-IT.md#scenario-5).

**What it looks like when it worked:** both Espressif servers are registered, active and connected.

<img src="images/screenshots/install/step-11-espressif-mcp-registry.png" alt="Agentforce Registry: ESPComponentRegistry and ESPPilot, both Active and Connected" width="720" style="max-width:100%;height:auto">

<a id="step-12"></a>

## 12. Add the boards

<div class="yt-video"><iframe src="https://www.youtube-nocookie.com/embed/SxiB8siqmh0" title="Video: 12. Add the boards" loading="lazy" allow="accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe></div>

Two different devices, each with its own ESP32: first the monitored device, then the corp ticket gauge, then 12c once for both.

<a id="step-12a"></a>

### 12a. Monitored device: `PatientExternalESP32`

The arm cuff: a DHT11 temperature sensor and a servo. Click or tap the drawing to see it full size.

<a href="images/wiring-monitored-device.svg"><img src="images/wiring-monitored-device.svg" alt="Monitored device wiring, drawn from the real parts: the ESP32 held with its printed pin names facing you (USB down, 3.3V top right). DHT11 leg 1 to 3.3V (red), leg 2 to P4 (yellow), leg 4 to GND (black), 10 kΩ resistor soldered across legs 1 and 2. Servo orange to P5, red to 5V, brown to GND through 3 male-to-female jumpers" width="1720" style="width:100%;height:auto"></a>

**1. Wire it as drawn** (each wire ends on the pin printed on the board) and put it in the arm cuff:

<video src="videos/assembly-monitored-device.mp4" poster="videos/assembly-monitored-device.jpg" autoplay muted loop playsinline controls width="720" style="width:100%;max-width:720px;height:auto" aria-label="Animation: how the electronics go into the arm cuff"></video>

**2. In the Cloud Agentic IoT app,** create a **Wi-Fi Network** (the network the board joins), then an **Asset**:

| Field | Value |
|---|---|
| Record type | **Monitoring Device** |
| Asset Name and Serial Number | `PatientExternalESP32` |
| Account | **Test Monitored Person**, the **Person Account** from step 10. For a Monitoring Device the Account field lists only Person Accounts |
| Wi-Fi Network | The network you just created |

Once saved, the Asset turns **Provisioned** with a bundle link within a minute (reload the page).

**3. Download the bundle,** plug the board in by USB, and run the block below.

**Fill in first:**
- `BUNDLE=~/Downloads/bundle.json`: where you saved the bundle. Change it only if it's somewhere else.

**Paste into your terminal.** It writes the firmware, clears whatever identity and Wi-Fi the board held before, writes the new certificate and Wi-Fi, then deletes the bundle.

```bash
BUNDLE=~/Downloads/bundle.json
./scripts/firmware.sh flash patient-monitor && ./scripts/provision-device.sh "$BUNDLE" && rm "$BUNDLE"
```

**4. Add your phone's hotspot** as a second Wi-Fi network.

**Fill in first:**
- `HOTSPOT='<hotspot name>'`: the network's name. Example: `HOTSPOT='My iPhone'`.

**Paste into your terminal.** It asks for the hotspot's password, hidden.

```bash
HOTSPOT='<hotspot name>'
./scripts/update-wifi.sh "$HOTSPOT"
```

**5. Fit the wiper on the servo,** with the board still plugged in and the cuff off your arm. The servo now holds its home position, 0°. Press the horn straight onto the shaft with the "!" tile pointing to one side of the hub (at mid sweep it then points straight out from the arm), and fix it with the horn's screw.

<a href="images/servo-home-monitored-device.svg"><img src="images/servo-home-monitored-device.svg" alt="Monitored device, seen from the wiper end of the hub with the arm side down. At 0 degrees, the home position, the red ! wiper points to one side along the arm; it sweeps up through 90 degrees, straight out from the arm, to 180 degrees on the other side, and never points toward the arm" width="1000" style="width:100%;height:auto"></a>

<a id="step-12b"></a>

### 12b. Corp ticket gauge: `CompanyInternalESP32`

The ticket gauge with the bell: a servo only, no sensor. Click or tap the drawing to see it full size.

<a href="images/wiring-corp-gauge.svg"><img src="images/wiring-corp-gauge.svg" alt="Corp ticket gauge wiring, drawn from the real parts: the ESP32 held with its printed pin names facing you (USB down, 3.3V top right). Servo orange to P5, red to 5V, brown to GND through 3 male-to-female jumpers" width="1720" style="width:100%;height:auto"></a>

**1. Wire it as drawn** (each wire ends on the pin printed on the board) and put it in the gauge:

<video src="videos/assembly-corp-gauge.mp4" poster="videos/assembly-corp-gauge.jpg" autoplay muted loop playsinline controls width="720" style="width:100%;max-width:720px;height:auto" aria-label="Animation: how the electronics go into the ticket gauge"></video>

**2. In the Cloud Agentic IoT app,** create an **Asset**:

| Field | Value |
|---|---|
| Record type | **Internal Device** |
| Asset Name and Serial Number | `CompanyInternalESP32` |
| Account | **Cloud Architect 101**, a business account. For an Internal Device the Account field lists only business accounts |
| Wi-Fi Network | The network you created in 12a |

Once saved, the Asset turns **Provisioned** with a bundle link within a minute (reload the page).

**3. Download its bundle,** plug the gauge's board in by USB, and run the block below.

**Fill in first:**
- `BUNDLE=~/Downloads/bundle.json`: where you saved the bundle. Change it only if it's somewhere else.

**Paste into your terminal.** It writes the firmware, clears whatever identity and Wi-Fi the board held before, writes the new certificate and Wi-Fi, then deletes the bundle.

```bash
BUNDLE=~/Downloads/bundle.json
./scripts/firmware.sh flash patient-monitor && ./scripts/provision-device.sh "$BUNDLE" && rm "$BUNDLE"
```

**4. Add your phone's hotspot** as a second Wi-Fi network.

**Fill in first:**
- `HOTSPOT='<hotspot name>'`: the network's name. Example: `HOTSPOT='My iPhone'`.

**Paste into your terminal.** It asks for the hotspot's password, hidden.

```bash
HOTSPOT='<hotspot name>'
./scripts/update-wifi.sh "$HOTSPOT"
```

**5. Fit the needle on the servo,** with the board still plugged in. The servo now holds its home position, 0°. Press the horn straight onto the shaft pointing at the green **CLEAR** mark, the needle's lowest position, and screw the needle on over it.

<a href="images/servo-home-corp-gauge.svg"><img src="images/servo-home-corp-gauge.svg" alt="Corp ticket gauge, front view, bell on the left. At 0 degrees, the home position, the needle points at the green CLEAR mark at the lower right; with open Cases it sweeps over the top to 180 degrees, where its hammer hits the bell" width="1000" style="width:100%;height:auto"></a>

**What it looks like when it worked:** the gauge's Asset is `Online`, and its Live Status card shows Wi-Fi signal, firmware and uptime (the gauge has no sensor, so no readings).

<img src="images/screenshots/install/step-12b-gauge-online.png" alt="The corp ticket gauge's Asset: Connection Online, Live Status with Wi-Fi signal, firmware 1.0.0-try.1 and uptime" width="900" style="max-width:100%;height:auto">

<a id="step-12c"></a>

### 12c. Both boards: Data Cloud

**Data Cloud's calculated insights**, once both boards have sent readings for a few minutes.

**Paste into your terminal.** Once per org.

```bash
SF_TARGET_ORG="$NAME" scripts/data-cloud-insights.sh --dry-run
SF_TARGET_ORG="$NAME" scripts/data-cloud-insights.sh
```

> [!TIP]
> **Check before you go on.** Within a minute or two each board's Asset shows Connection `Online` and readings on the Live Status card. Data Cloud's data stream shows a record count above 0, and `scripts/data-cloud-insights.sh` reports both insights created. The Home page's **Data Cloud value** card fills in after their first run, within an hour; until then it says **Not set up yet** or **No rows yet**.

<a id="step-13"></a>

## 13. Check that it works

<div class="yt-video"><iframe src="https://www.youtube-nocookie.com/embed/w-FoKuumpkI" title="Video: 13. Check that it works" loading="lazy" allow="accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe></div>

When it all works, warming the monitored device to its alert temperature opens a Case (40 C by default; the [use case scenarios](TRY-IT.md#demo-alert-temperature) set 30 C for the arm with one command), and the corp ticket gauge sweeps and rings its bell:

<div style="display:flex;flex-wrap:wrap;gap:16px;margin-bottom:16px">
<figure style="flex:1 1 300px;margin:0"><video src="videos/working-monitored-device.mp4" poster="videos/working-monitored-device.jpg" autoplay muted loop playsinline controls width="720" style="width:100%;height:auto" aria-label="Animation: the monitored device on the arm reaches 40 C and starts a temperature alert"></video><figcaption><code>PatientExternalESP32</code> on the arm</figcaption></figure>
<figure style="flex:1 1 300px;margin:0"><video src="videos/working-corp-gauge.mp4" poster="videos/working-corp-gauge.jpg" autoplay muted loop playsinline controls width="720" style="width:100%;height:auto" aria-label="Animation: the corp ticket gauge sweeps its needle and rings the bell for an open ticket"></video><figcaption><code>CompanyInternalESP32</code> rings for the open Case</figcaption></figure>
</div>

**Check that it's alive:**

| Check | Expect |
|---|---|
| Each board's Asset (`PatientExternalESP32`, `CompanyInternalESP32`) | Connection `Online`, a reading every 2 s on the Live Status card |
| The app's Home tab | This month's AWS spend against the limit, and the org's limits |

> [!TIP]
> **Check before you go on.** Both boards' Assets show Connection `Online` with a reading every 2 s, and the Home tab shows this month's AWS spend and the org's limits. Warming the monitored device to its alert temperature opens a Case, and the corp ticket gauge sweeps and rings its bell.

**What it looks like when it worked:** the monitored device's Asset is `Online`, and its Live Status card updates every 2 s.

<img src="images/screenshots/install/step-12a-monitored-device-online.png" alt="The monitored device's Asset: Connection Online, and the Live Status card with a live reading every 2 seconds" width="900" style="max-width:100%;height:auto">

<div align="center" class="cta" markdown="1">

[![Test every feature: After install, use case scenarios](images/test-every-feature-button.svg)](TRY-IT.md)

</div>

Each feature end to end, one real situation at a time, with what you should see: the temperature alert and its Case, both boards, the agents (SOP answers, device history), Slack, the portal, over-the-air updates and the cost. The Detailed Install Guide's [step 13](INSTALL-GUIDE.md#step-13) explains what each check proves.

<a id="step-14"></a>

## 14. Dev and Prod pipelines

> [!NOTE]
> **Optional, still in progress: skip this step for now.** Steps 1 to 13 install the whole working system. Go on to the [use case scenarios](TRY-IT.md).

Two environments, Dev and Prod, each with its own branch, GitHub Environment, regular AWS account and paid Salesforce org. Do 1 to 5 for `Dev`, then again for `Prod` with the Prod account and org (replace `dev` with `prod` in the names).

1. **The AWS account, as root.** Create a regular AWS account and turn on MFA for root. IAM → **Policies** → **Create policy** → JSON: paste [`scripts/aws-project-policy.json`](../scripts/aws-project-policy.json), name `cloud-agentic-iot-operator`. IAM → **Users** → **Create user** `iot-operator`, attach that policy, MFA on, then **Security credentials** → **Create access key** (CLI). Then ask AWS to enable Bedrock for this account too, as in step 2.
2. **The deploy role and the budget.**

   **Fill in first:**
   - `aws configure` asks for `iot-operator`'s access key ID and secret (from 1). Type them at its prompts, Region `ca-central-1`, output `json`.
   - `BUDGET_USD='20'`: the monthly amount to watch, in US dollars. Example: `BUDGET_USD='50'`.
   - `BUDGET_EMAIL='<your email>'`: where the budget alerts go. Example: `BUDGET_EMAIL='you@example.com'`.
   - For Prod, use `iot-prod` instead of `iot-dev` and `Prod` instead of `Dev`.

   **Paste into your terminal.** Once per AWS account. `aws configure` and `gh auth login` ask questions: answer them.

   ```bash
   BUDGET_USD='20'
   BUDGET_EMAIL='<your email>'
   aws configure --profile iot-dev
   export AWS_PROFILE=iot-dev
   gh auth login
   BUDGET_USD="$BUDGET_USD" BUDGET_EMAIL="$BUDGET_EMAIL" scripts/bootstrap-aws.sh Dev
   ```

3. **The org's two service users and apps.** In the environment's org, do steps 3, 5 and 6 as before (the integration certificate, user and app come with step 6). Then add the deploy user the pipeline signs in as:

   **Paste into your terminal.** Once per environment's org. It signs you in to that org as `iot-dev-admin`, makes the deploy certificate in `scripts/`, and deploys the `Metadata_Deploy` permission set.

   ```bash
   sf org login web --alias iot-dev-admin
   export SF_TARGET_ORG=iot-dev-admin
   openssl req -x509 -sha256 -nodes -days 3650 -newkey rsa:2048 \
     -keyout scripts/server-deploy.key -out scripts/server-deploy.crt \
     -subj "/CN=CloudAgenticIoT-Deploy/O=Personal/C=CA"
   sf project deploy start --source-dir scripts/Metadata_Deploy.permissionset-meta.xml --target-org iot-dev-admin
   ```

   Setup → **Users** → **New User**: Last name `Deploy`, its own plus-address email, Username `deploy@iot-dev.<yourdomain>`, licence **Salesforce**, profile **System Administrator**. Then give it the permission set:

   **Fill in first:**
   - `DEPLOY_USER='<deploy username>'`: the username you just gave it. Example: `DEPLOY_USER='deploy@iot-dev.jsmith.com'`.

   **Paste into your terminal.** Once per environment's org.

   ```bash
   DEPLOY_USER='<deploy username>'
   sf org assign permset --name Metadata_Deploy --on-behalf-of "$DEPLOY_USER" --target-org iot-dev-admin
   ```

   Create a second External Client App, `Cloud Agentic IoT Deploy`, like the Integration app in step 6 (Settings → OAuth Settings: Enable JWT Bearer Flow) with `scripts/server-deploy.crt`, and set its policy: **Admin approved users are pre-authorized**, permission set `Metadata_Deploy`. Copy its **Consumer Key**.

4. **GitHub secrets and variables.**

   **Paste into your terminal.** Once per environment. Choose `Dev`, type each value it asks for, and answer `n` to `AUTO_DEPLOY` for now.

   ```bash
   ./scripts/setup-github-secrets.sh
   ```

   **Fill in first:**
   - `EVAL_DEVICE='PatientExternalESP32'`: the test patient's board, its Asset's Serial Number from step 12.
   - `EVAL_OTHER_DEVICE='CompanyInternalESP32'`: the corp ticket gauge's Serial Number from step 12, a board that is not the test patient's.
   - `EVAL_PATIENT_USERNAME='<patient username>'`: the test person's portal username, which the query in [use case scenario 7](TRY-IT.md#scenario-7) prints. Example: `EVAL_PATIENT_USERNAME='monitored-person.00d5g000004abcd@example.com'`.

   **Paste into your terminal.** Once. It sets the three repository variables the **Agent evals** workflow reads.

   ```bash
   EVAL_DEVICE='PatientExternalESP32'
   EVAL_OTHER_DEVICE='CompanyInternalESP32'
   EVAL_PATIENT_USERNAME='<patient username>'
   gh variable set EVAL_DEVICE --body "$EVAL_DEVICE"
   gh variable set EVAL_OTHER_DEVICE --body "$EVAL_OTHER_DEVICE"
   gh variable set EVAL_PATIENT_USERNAME --body "$EVAL_PATIENT_USERNAME"
   ```

   **Data Cloud's sign-in to the bucket**, as an AWS admin:

   **Fill in first:**
   - `MY_DOMAIN='<your My Domain>'`: from Setup → **My Domain**, without `https://`. Example: `MY_DOMAIN='jsmith-dev-ed.develop.my.salesforce.com'`.
   - `EXTERNAL_ID='<External ID>'`: the External ID the Data Cloud connection showed (9, step 2).
   - For Prod, use `--env Prod`.

   **Paste into your terminal.** Once per AWS account.

   ```bash
   MY_DOMAIN='<your My Domain>'
   EXTERNAL_ID='<External ID>'
   aws iam create-open-id-connect-provider \
     --url "https://$MY_DOMAIN/services/connectors" --client-id-list "https://$MY_DOMAIN"
   gh variable set DATA_CLOUD_OIDC_PROVIDER_ARN --env Dev \
     --body "arn:aws:iam::$(aws sts get-caller-identity --query Account --output text):oidc-provider/$MY_DOMAIN/services/connectors"
   gh variable set DATA_CLOUD_EXTERNAL_ID --env Dev --body "$EXTERNAL_ID"
   ```

   After the next deploy, paste the patient-vitals stack's `DataCloudReaderRoleArn` output into the connection's **IAM Role Name**.

5. **First run.** Actions → **Deploy** → **Run workflow** → branch `Dev` → part `everything`. When it's green: set the integration app's policy (step 6), then steps 7 to 13 against this org and account. Then switch pushes on.

   **Paste into your terminal.** Once. From now on a push to `Dev` deploys Dev.

   ```bash
   gh variable set AUTO_DEPLOY --body "Dev"
   ```

6. **Prod.** Once Dev's first deploy is green, create the branch and repeat 1 to 5 with `Prod`, the Prod account (`iot-prod`) and the Prod org (`iot-prod-admin`, `deploy@iot-prod.<yourdomain>`):

   **Paste into your terminal.** Once. It creates the `Prod` branch from `Dev`, asks for Prod's values (choose `Prod`), then lets pushes deploy Prod too.

   ```bash
   git switch Dev && git pull && git switch -c Prod && git push -u origin Prod
   ./scripts/setup-github-secrets.sh
   gh variable set AUTO_DEPLOY --body "Dev Prod"
   ```

   From then on, a pull request from `Dev` into `Prod` deploys Prod after you approve the run in the Actions tab.

7. **Branch rules.** Settings → **Branches** → add a rule for `Dev` and one for `Prod`: require a pull request, and require the checks to pass (Lambda tests, CloudFormation templates, Shell scripts, Salesforce metadata, Firmware, Patient portal (React)).

8. <a id="install-test"></a>**Install test.** A run that installs everything into a new scratch org and a Test AWS account, removes it all again, and checks nothing is left, so a change to the install is proven before you merge it ([how it works](INSTALL-GUIDE.md#install-test)).
   1. **Dev Hub.** In the Dev org (`iot-dev-admin`): Setup → **Dev Hub** → **Enable Dev Hub**, then on the same page **Enable Einstein Features**.
   2. **The Test AWS account.** Create one more regular AWS account, used only for this test, the same way as in 1, with its own `iot-operator` user and access key.
   3. **Its deploy role, budget and GitHub secrets.**

      **Fill in first:**
      - `aws configure` asks for the Test account's `iot-operator` access key ID and secret. Type them at its prompts, Region `ca-central-1`, output `json`.
      - `BUDGET_USD='10'`: the monthly amount to watch, in US dollars. Example: `BUDGET_USD='20'`.
      - `BUDGET_EMAIL='<your email>'`: where the budget alerts go. Example: `BUDGET_EMAIL='you@example.com'`.
      - The secrets script asks for the Dev Hub's sign-in: the Dev deploy user's Consumer Key and username (from 3), and the key file `scripts/server-deploy.key`.

      **Paste into your terminal.** Once.

      ```bash
      BUDGET_USD='10'
      BUDGET_EMAIL='<your email>'
      aws configure --profile iot-test
      export AWS_PROFILE=iot-test
      BUDGET_USD="$BUDGET_USD" BUDGET_EMAIL="$BUDGET_EMAIL" scripts/bootstrap-aws.sh Test
      ```

      It asks whether to store the role as the Test environment's `AWS_ROLE_ARN`: type `y`.

      **Paste into your terminal.** Once, after the block above. Choose `Test`, and type each value it asks for.

      ```bash
      ./scripts/setup-github-secrets.sh
      ```

   4. **First run.** Actions → **Install test** → **Run workflow** → branch `Dev`. Before you merge a pull request that changes the install, run it again.

> [!TIP]
> **Check before you go on.** GitHub → Settings → **Environments** lists `Dev` and `Prod`, `gh variable list` shows `AUTO_DEPLOY` as `Dev Prod`, and Actions → **Deploy** has a green run on `Dev` and on `Prod`. A pull request from `Dev` into `Prod` waits for your approval before it deploys. Actions → **Install test** has a green run on `Dev`, and the Test account's **CloudFormation** page lists only `cloud-agentic-iot-bootstrap-Test`.

**Installed. Now test what you built:**

<div align="center" class="cta" markdown="1">

[![Test every feature: After install, use case scenarios](images/test-every-feature-button.svg)](TRY-IT.md)

</div>

---

[← Docs home](index.md) · [Start here](START-HERE.md) · [Troubleshooting](TROUBLESHOOTING.md)
