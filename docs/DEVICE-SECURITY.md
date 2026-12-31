# Device security: what stops a stolen or copied board key

What protects a board's AWS IoT credentials today, what was added after a
community review, and what is next. Most of this page comes from advice that
Jari Timonen (Lead Cloud Architect) gave on LinkedIn
([issue #194](https://github.com/CloudArchitect101/Cloud-Agentic-IoT/issues/194)).

Where the credentials live and how they get onto a board is in
[Device identity](DEVICE-IDENTITY.md). This page covers what an attacker can do
with them, and what limits the damage.

## The threat in one line

Anyone who can read a board's flash gets its certificate, private key and
stored Wi-Fi passphrases. Today that takes only a USB cable and `esptool`,
because the flash is not encrypted. Everything below either limits what
that key can do, spots it being misused, or replaces it.

## 1. A key can act only as its own board

| Control | Where | What it stops |
|---|---|---|
| `iot:Connect` only as `${iot:Connection.Thing.ThingName}`, only when `iot:Connection.Thing.IsAttached` is true | `DevicePolicy` in `lambda/queue-relay/cloudformation.yaml` | Connecting with another board's client id, which would also kick that board offline |
| Publish, Subscribe and Receive only on the board's own topics (`device/<thing>/...`, `$aws/things/<thing>/jobs/*`) | same | Reading another board's commands (they carry Wi-Fi passphrases), or sending readings as another patient's device |
| Certificates attached with `EXCLUSIVE_THING` | `device-provisioning` and `device-reprovision` | Attaching a copied certificate to a second Thing, so a key can only ever be one board |
| The hand-made policy in the Detailed Install Guide is the same document | [INSTALL-GUIDE.md](INSTALL-GUIDE.md#create-the-thing-and-its-certificate) | A hand-built board getting a looser policy than a provisioned one |

The firmware connects with its Thing name as the MQTT client id
(`CloudAgenticDevice.cpp`), so the stricter Connect rule costs a real board
nothing.

## 2. Our own monitoring, because Device Defender Detect is closed

AWS IoT Device Defender **Detect** (rules detect and ML detect) has been
[closed to new customers since August 31, 2026](https://docs.aws.amazon.com/iot-device-defender/latest/devguide/dd-detect-availability-change.html).
Accounts that already used it keep it. A new install of this project can't
turn it on. Device Defender **Audit** is still available. It checks
configuration (for example, overly permissive policies or a certificate
shared by several devices) rather than behaviour, and costs extra per device.
The project doesn't turn it on.

What the project does instead:

- **`cloud-agentic-iot-device-auth-errors`** (CloudWatch alarm, queue-relay
  stack). It sums AWS IoT's `Connect.AuthError`, `PublishIn.AuthError` and
  `Subscribe.AuthError` over 5 minutes and fires on any refusal. It goes to the
  same SNS topic as the other alarms (`ALARM_EMAIL`). This repo's firmware never
  does anything the policy refuses, so a refusal means a misbuilt board or a
  copied key reaching for another board's topics.
- **Silent-device alert** ([#172](https://github.com/CloudArchitect101/Cloud-Agentic-IoT/issues/172)):
  opens a Case for a board that stops sending readings.
- **Connection status** on the Asset (Online / Offline), from AWS IoT lifecycle
  events.

The alarm doesn't count `Connection.AuthNError` (a failed TLS handshake),
because that metric includes internet scanners probing the endpoint and would
be noise.

**When the alarm fires:** in AWS IoT, turn on logging at `ERROR`
(Settings → Logs) if it's off, find the client id in CloudWatch Logs
`AWSIotLogsV2` (`eventType` Connect, Publish-In or Subscribe, `status`
Failure), then revoke that board's certificate with **Re-provision**
(section 3).

**Cost:** 3 standard metrics on one alarm, about US$0.30 a month for the
whole fleet, whatever the number of boards.

## 3. Revoking is easy; replacing is the part to rehearse

**Re-provision** on the Asset (`device-reprovision`) revokes and deletes every
certificate attached to the Thing, issues a new one, attaches it exclusively
to the same Thing, and returns a 15-minute bundle link. The Thing, its group
(so OTA still targets it) and all its history are kept. The hard part is
the board: the new key has to get onto it, and that needs USB.

**Drill on one board** (once per release, and before relying on it in an
incident):

1. Pick one board that's online. Note its Asset's **Certificate Id**.
2. Press **Re-provision** on the Asset. The board drops offline within
   seconds. Its old certificate is revoked, which is the point.
3. In AWS IoT → Security → Certificates, check the old id is gone and the new
   one is **Active** and attached only to this Thing.
4. Download the new bundle from the Asset's **Provisioning Bundle Link**,
   plug the board in and run
   `./scripts/provision-device.sh ~/Downloads/bundle.json && rm ~/Downloads/bundle.json`
   (as in [step 12a](INSTALL.md#step-12a), without the firmware flash). It
   clears NVS and writes the new identity and Wi-Fi.
5. Wait until the Asset shows **Online** and a new reading arrives. Then
   confirm the `cloud-agentic-iot-device-auth-errors` alarm stayed OK.

**KPI:** time from Re-provision to the board's first reading on the new
certificate. A board within reach should take under 10 minutes. A board in
the field takes as long as the trip to it, which is why point 4 matters.

## 4. Wi-Fi: AWS can't revoke it, so isolate it

A board's flash also holds up to three Wi-Fi passphrases. Revoking the
certificate does nothing to those. Anyone holding a copied flash image can
still join that network.

- Put devices on **their own network**: a separate SSID on its own VLAN, or
  the access point's IoT / guest network. It should have internet access
  only, with no route to clinic PCs, printers or the EHR. Then a leaked
  passphrase lets someone onto a network with nothing else on it.
- Use a **different passphrase** for that network than for staff Wi-Fi, and
  change it when a board is lost. Edit the Wi-Fi Network record first, so
  every online board gets the new one
  ([how](INSTALL-GUIDE.md#change-wifi-later)).
- The phone hotspot slot (slot 1) is a personal network. Change its
  password too if a board with it goes missing.

## 5. Next: encrypt the flash, verify the firmware, then move the key off it

None of these are turned on yet. Each one permanently burns eFuses on the
ESP32, so each needs its own tested release and can't be undone on that board.

| Step | What it gives | What it doesn't |
|---|---|---|
| **Flash encryption + NVS encryption** | A flash dump over USB no longer shows the key or the Wi-Fi passphrases | The firmware still sees the decrypted key, so compromised firmware can read it |
| **Secure Boot v2** | The chip runs only firmware signed with our key, OTA builds included | It doesn't hide the key from the signed firmware |
| **Secure element** (for example Microchip ATECC608B over I2C, as in Jari's open-source SOLMU gateway) | The private key is generated on the chip and never leaves it, so not even the firmware can copy it | Without Secure Boot, bad firmware can still ask the chip to sign for it. Keep both |

The ESP32's own Digital Signature (DS) peripheral also hides an RSA key from
the firmware, but the classic ESP32 in the parts list doesn't have it, and
on the chips that do it holds RSA keys only. A secure element works on any board and
with the ECC (P-256) certificates AWS IoT supports. The cost is about US$1
per board plus a small change to the case.

The order matters: Secure Boot first, so only our firmware runs, then the
secure element, so even our firmware can't leak the key.

---

[← Docs home](index.md) · [Device identity](DEVICE-IDENTITY.md) · [Troubleshooting](TROUBLESHOOTING.md) · [Security policy](../SECURITY.md)
