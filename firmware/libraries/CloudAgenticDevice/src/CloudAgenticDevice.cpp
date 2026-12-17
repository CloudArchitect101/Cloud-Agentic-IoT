#include "CloudAgenticDevice.h"
#include "OtaVersion.h"

// esp_random() moved headers between ESP-IDF 4 (Arduino core 2.x) and 5 (3.x).
#if __has_include(<esp_random.h>)
#include <esp_random.h>
#else
#include <esp_system.h>
#endif
// esp_timer_get_time(), for uptime: 64 bits of microseconds, where millis()
// wraps after 49 days. The same header in both cores.
#include <esp_timer.h>
// The OTA partition states: a build written over the air boots "pending
// verify" until it is kept or rolled back (OtaHealth.h).
#include <esp_ota_ops.h>

#define NVS_IDENTITY "identity"
#define NVS_WIFI     "wifi"
#define NVS_CONFIG   "config"
#define WIFI_SLOTS   3
#define WIFI_ATTEMPT_MS 15000

// Amazon Root CA 1 is identical for every device in every account, so unlike
// per-device material it is fine to compile in. It is public: the same file is
// published at https://www.amazontrust.com/repository/AmazonRootCA1.pem
// (SHA-256 fingerprint 8E:CD:E6:88:4F:3D:87:B1:12:5B:A3:1A:C3:FC:B1:3D:
// 70:16:DE:7F:57:CC:90:4F:E1:CB:97:C6:AE:98:19:6E). It also signs the S3
// certificate, which is why the OTA download below can use it too.
static const char AWS_ROOT_CA[] = R"EOF_CA(
-----BEGIN CERTIFICATE-----
MIIDQTCCAimgAwIBAgITBmyfz5m/jAo54vB4ikPmljZbyjANBgkqhkiG9w0BAQsF
ADA5MQswCQYDVQQGEwJVUzEPMA0GA1UEChMGQW1hem9uMRkwFwYDVQQDExBBbWF6
b24gUm9vdCBDQSAxMB4XDTE1MDUyNjAwMDAwMFoXDTM4MDExNzAwMDAwMFowOTEL
MAkGA1UEBhMCVVMxDzANBgNVBAoTBkFtYXpvbjEZMBcGA1UEAxMQQW1hem9uIFJv
b3QgQ0EgMTCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBALJ4gHHKeNXj
ca9HgFB0fW7Y14h29Jlo91ghYPl0hAEvrAIthtOgQ3pOsqTQNroBvo3bSMgHFzZM
9O6II8c+6zf1tRn4SWiw3te5djgdYZ6k/oI2peVKVuRF4fn9tBb6dNqcmzU5L/qw
IFAGbHrQgLKm+a/sRxmPUDgH3KKHOVj4utWp+UhnMJbulHheb4mjUcAwhmahRWa6
VOujw5H5SNz/0egwLX0tdHA114gk957EWW67c4cX8jJGKLhD+rcdqsq08p8kDi1L
93FcXmn/6pUCyziKrlA4b9v7LWIbxcceVOF34GfID5yHI9Y/QCB/IIDEgEw+OyQm
jgSubJrIqg0CAwEAAaNCMEAwDwYDVR0TAQH/BAUwAwEB/zAOBgNVHQ8BAf8EBAMC
AYYwHQYDVR0OBBYEFIQYzIU07LwMlJQuCFmcx7IQTgoIMA0GCSqGSIb3DQEBCwUA
A4IBAQCY8jdaQZChGsV2USggNiMOruYou6r4lK5IpDB/G/wkjUu0yKGX9rbxenDI
U5PMCCjjmCXPI6T53iHTfIUJrU6adTrCC2qJeHZERxhlbI1Bjjt/msv0tadQ1wUs
N+gDS63pYaACbvXy8MWy7Vu33PqUXHeeE6V/Uq2V8viTO96LXFvKWlJbYK8U90vv
o/ufQJVtMVT8QtPHRh8jrdkPSHCa2XV4cdFyQzR1bldZwgJcJmApzyMZFo6IQ6XU
5MsI+yMRQ+hDKXJioaldXgjUkK642M4UwtBV8ob2xJNDd2ZhwLnoQdeXeGADbkpy
rqXRfboQnoZsG4q5WTP468SQvvG5
-----END CERTIFICATE-----
)EOF_CA";

CloudAgenticDevice* CloudAgenticDevice::_instance = nullptr;

/* ------------------------------------------------- keeping an OTA build */

// The Arduino core calls this before setup(). Its own weak copy returns
// false, and the core then marks every build valid the moment it starts, so
// only a build that cannot start at all could ever roll back. True leaves the
// decision to this library: a new build is kept once it shows it works
// (OtaHealth.h, checkOtaHealth()). It is a C function in the core, hence
// extern "C": a C++ name would not replace it, and nothing would say so.
extern "C" bool verifyRollbackLater() { return true; }

// The deadline runs on esp_timer, not in loop(): a build whose loop() hangs
// never gets to check a clock. Rolling back restarts into the build before.
static esp_timer_handle_t s_verifyDeadline = nullptr;
static volatile bool s_buildKept = false;

static void rollBackNow(void*) {
  if (!s_buildKept) esp_ota_mark_app_invalid_rollback_and_reboot();
}

CloudAgenticDevice::CloudAgenticDevice(const char* sketchName, const char* version,
                                       uint32_t defaultTelemetrySeconds)
  : _sketch(sketchName), _version(version), _telemetrySeconds(defaultTelemetrySeconds), _mqtt(_net) {
  _instance = this;
}

void CloudAgenticDevice::trampoline(char* t, byte* p, unsigned int l) {
  if (_instance) _instance->handleMessage(t, p, l);
}

/* ------------------------------------------------------------- identity */

bool CloudAgenticDevice::loadIdentity() {
  _prefs.begin(NVS_IDENTITY, true);
  _thingName = _prefs.getString("thingName", "");
  _endpoint  = _prefs.getString("endpoint", "");
  _cert      = _prefs.getString("cert", "");
  _key       = _prefs.getString("key", "");
  _prefs.end();
  _haveIdentity = _thingName.length() && _endpoint.length() && _cert.length() && _key.length();
  return _haveIdentity;
}

/* ------------------------------------------------------------- settings */

// Settings the fleet changes at run time, kept apart from identity and Wi-Fi.
void CloudAgenticDevice::loadSettings() {
  _prefs.begin(NVS_CONFIG, false);   // read-write creates the namespace, so no "not found" log on a new board
  uint32_t stored = _prefs.getUInt("telemetrySec", 0);
  _prefs.end();
  if (cad::validTelemetrySeconds(stored)) _telemetrySeconds = stored;
  Serial.printf("telemetry: every %lu s\n", (unsigned long)_telemetrySeconds);
}

bool CloudAgenticDevice::setTelemetryInterval(long seconds, const char* source) {
  if (!cad::validTelemetrySeconds(seconds)) {
    Serial.printf("telemetry: %ld s from %s refused, allowed %lu-%lu\n", seconds, source,
                  (unsigned long)cad::MIN_TELEMETRY_SECONDS, (unsigned long)cad::MAX_TELEMETRY_SECONDS);
    return false;
  }
  if ((uint32_t)seconds != _telemetrySeconds) {
    // Written only when it changes: flash wears out with every write.
    _prefs.begin(NVS_CONFIG, false);
    _prefs.putUInt("telemetrySec", (uint32_t)seconds);
    _prefs.end();
    _telemetrySeconds = (uint32_t)seconds;
    _telemetryScheduled = false;   // spread again from now, at the new pace
  }
  Serial.printf("telemetry: every %ld s, set by %s\n", seconds, source);
  return true;
}

bool CloudAgenticDevice::telemetryDue() {
  if (!_mqtt.connected()) return false;
  uint32_t now = millis();
  uint32_t interval = _telemetrySeconds * 1000UL;
  if (!_telemetryScheduled) {
    _nextTelemetryAt = now + cad::between(0, interval, esp_random());
    _telemetryScheduled = true;
    return false;
  }
  if (!cad::due(now, _nextTelemetryAt, interval)) return false;
  // From now, not from the missed slot: a board back from an outage sends one
  // reading, not a burst of every one it missed.
  _nextTelemetryAt = now + interval;
  // A new build on probation: the sketch's own schedule came round again.
  _health.readingDue();
  return true;
}

/* ----------------------------------------------------------------- live */

// Someone has the board's card open in Salesforce: the device-live API sends
// LIVE when the card opens and again every few minutes while it stays open,
// and each one starts the window over. When the card closes the renewals stop
// and the window runs out by itself.
bool CloudAgenticDevice::setLive(long seconds, long minutes) {
  if (!cad::validLive(seconds, minutes)) {
    Serial.printf("live: refused %ld s for %ld min, allowed %lu-%lu s for 1-%lu min, or 0 min to stop\n",
                  seconds, minutes, (unsigned long)cad::MIN_LIVE_SECONDS,
                  (unsigned long)cad::MAX_LIVE_SECONDS, (unsigned long)cad::MAX_LIVE_MINUTES);
    return false;
  }
  _live.start(millis(), (uint32_t)seconds, (uint32_t)minutes);
  if (minutes == 0) Serial.println("live: off");
  else Serial.printf("live: every %ld s for %ld min\n", seconds, minutes);
  return true;
}

bool CloudAgenticDevice::liveDue() {
  if (!_mqtt.connected()) return false;
  return _live.due(millis());
}

/* ----------------------------------------------------------------- wifi */

// False when there is no network name, so nothing was stored.
bool CloudAgenticDevice::saveNetwork(const String& ssid, const String& pass) {
  if (!ssid.length()) return false;
  _prefs.begin(NVS_WIFI, false);
  int count = _prefs.getInt("count", 0);
  int slot = -1;
  for (int i = 0; i < count && i < WIFI_SLOTS; i++) {
    if (_prefs.getString(("s" + String(i)).c_str(), "") == ssid) { slot = i; break; }
  }
  if (slot < 0) {
    slot = (count < WIFI_SLOTS) ? count : (WIFI_SLOTS - 1);
    if (count < WIFI_SLOTS) _prefs.putInt("count", count + 1);
  }
  _prefs.putString(("s" + String(slot)).c_str(), ssid);
  _prefs.putString(("p" + String(slot)).c_str(), pass);
  _prefs.end();
  Serial.printf("wifi: stored '%s' in slot %d\n", ssid.c_str(), slot);
  return true;
}

bool CloudAgenticDevice::connectWiFi() {
  _prefs.begin(NVS_WIFI, true);
  int count = _prefs.getInt("count", 0);
  for (int i = 0; i < count; i++) {
    String ssid = _prefs.getString(("s" + String(i)).c_str(), "");
    String pass = _prefs.getString(("p" + String(i)).c_str(), "");
    if (!ssid.length()) continue;
    Serial.printf("wifi: trying '%s'\n", ssid.c_str());
    WiFi.begin(ssid.c_str(), pass.c_str());
    unsigned long deadline = millis() + WIFI_ATTEMPT_MS;
    while (WiFi.status() != WL_CONNECTED && millis() < deadline) { delay(250); Serial.print("."); }
    if (WiFi.status() == WL_CONNECTED) {
      _prefs.end();
      Serial.printf("\nwifi: connected to '%s', ip %s\n", ssid.c_str(), WiFi.localIP().toString().c_str());
      return true;
    }
    Serial.println("\nwifi: failed, next candidate");
    WiFi.disconnect();
  }
  _prefs.end();
  return false;
}

/* --------------------------------------------------------- provisioning */

bool CloudAgenticDevice::provisionFromSerial(bool hasIdentity) {
  Serial.println();
  Serial.println(hasIdentity
    ? "WIFI RECOVERY MODE - paste {\"ssid\":...,\"passphrase\":...} and press Enter:"
    : "PROVISIONING MODE - paste the provisioning bundle and press Enter:");

  unsigned long deadline = millis() + 120000;
  String line;
  while (millis() < deadline) {
    if (Serial.available()) { line = Serial.readStringUntil('\n'); line.trim(); if (line.length()) break; }
    delay(50);
  }
  if (!line.length()) { Serial.println("timed out"); return false; }

  StaticJsonDocument<6144> doc;
  if (deserializeJson(doc, line)) { Serial.println("not valid JSON"); return false; }

  saveNetwork(doc["ssid"] | "", doc["passphrase"] | "");

  if (!hasIdentity) {
    _prefs.begin(NVS_IDENTITY, false);
    _prefs.putString("thingName", doc["thingName"] | "");
    _prefs.putString("endpoint",  doc["endpoint"]  | "");
    _prefs.putString("cert",      doc["certificatePem"] | "");
    _prefs.putString("key",       doc["privateKey"] | "");
    _prefs.end();
    Serial.println("identity stored (write-once)");
  } else {
    Serial.println("identity left untouched");
  }
  Serial.println("restarting");
  delay(300);
  ESP.restart();
  return true;
}

void CloudAgenticDevice::checkSerialWifiUpdate() {
  if (!Serial.available()) return;
  String line = Serial.readStringUntil('\n');
  line.trim();
  if (!line.length()) return;
  StaticJsonDocument<512> doc;
  if (deserializeJson(doc, line)) { Serial.println("wifi: not valid JSON, ignored"); return; }
  if (!doc.containsKey("ssid")) { Serial.println("wifi: no 'ssid' field, ignored"); return; }
  saveNetwork(doc["ssid"] | "", doc["passphrase"] | "");
  Serial.println("wifi: updated over serial - identity and certificate untouched");
  // Someone is at the board: try the new network now, not after the backoff.
  _waiting = false;
  _retry.reset();
}

/* ------------------------------------------------------------------ OTA */

void CloudAgenticDevice::reportJobStatus(const String& jobId, const char* status, const String& detail) {
  String topic = "$aws/things/" + _thingName + "/jobs/" + jobId + "/update";
  StaticJsonDocument<256> doc;
  doc["status"] = status;
  if (detail.length()) doc["statusDetails"]["detail"] = detail;
  char buf[256];
  serializeJson(doc, buf);
  _mqtt.publish(topic.c_str(), buf);
}

void CloudAgenticDevice::applyFirmware(const String& jobId, const String& url) {
  // AWS IoT pre-signs the link with the OTA role: its query string holds the
  // signature and that role's session token, which have no place in a console
  // log that gets pasted into tickets. The part before it names the image,
  // which is all the console needs.
  int query = url.indexOf('?');
  Serial.printf("OTA: downloading %s\n", (query < 0 ? url : url.substring(0, query)).c_str());
  reportJobStatus(jobId, "IN_PROGRESS", "downloading");
  // Quiet first: the sketch stops what it drives (the servo parks), and live
  // mode ends, so the board is not half-way through something when it
  // restarts, and the new build starts from rest, not from a state the old
  // one left. Nothing else runs until the restart: no commands, no readings.
  _live.start(millis(), 0, 0);
  if (_updateStartingHandler) _updateStartingHandler();

  WiFiClientSecure otaClient;
  otaClient.setCACert(AWS_ROOT_CA);
  HTTPClient http;
  if (!http.begin(otaClient, url)) { reportJobStatus(jobId, "FAILED", "http begin failed"); return; }

  int code = http.GET();
  if (code != HTTP_CODE_OK) { reportJobStatus(jobId, "FAILED", "http " + String(code)); http.end(); return; }

  int len = http.getSize();
  if (len <= 0 || !Update.begin(len)) { reportJobStatus(jobId, "FAILED", "insufficient space"); http.end(); return; }

  size_t written = Update.writeStream(http.getStream());
  http.end();
  if (written != (size_t)len || !Update.end(true)) {
    reportJobStatus(jobId, "FAILED", "write incomplete");
    Update.abort();
    return;
  }
  // Not SUCCEEDED yet: the build is written, but only the build itself,
  // started and connected, shows that it runs. After the restart the board
  // asks for its next job, gets this one back, and handleJobDocument() answers
  // from the version it came back on. Said before rebooting, because after
  // ESP.restart() there is no chance to speak.
  reportJobStatus(jobId, "IN_PROGRESS", "rebooting");
  _mqtt.loop();
  delay(500);
  Serial.println("OTA: complete, restarting");
  ESP.restart();
}

void CloudAgenticDevice::handleJobDocument(byte* payload, unsigned int length) {
  StaticJsonDocument<1024> doc;
  if (deserializeJson(doc, payload, length)) { Serial.println("OTA: malformed job document"); return; }

  // Any answer from AWS IoT Jobs, "nothing pending" too, shows a new build
  // can hear its next update (OtaHealth.h).
  _health.jobsAnswered();
  JsonObject execution = doc["execution"];
  if (execution.isNull()) return;   // notify-next with nothing pending

  String jobId  = execution["jobId"].as<String>();
  JsonObject jobDocument = execution["jobDocument"];
  if (strcmp(jobDocument["operation"] | "", "SET_TELEMETRY_INTERVAL") == 0) {
    handleConfigJob(jobId, jobDocument);
    return;
  }
  // Any other setting the fleet sends as a job, such as the patient monitor's
  // SET_ALERT_TEMPERATURE, is the sketch's to carry out: its onCommand handler
  // gets the job document, and the job is SUCCEEDED or REJECTED by its answer.
  // Firmware is the one job that is not a setting ("ota", or none).
  const char* jobOperation = jobDocument["operation"] | "";
  if (*jobOperation && strcmp(jobOperation, "ota") != 0) {
    handleSketchJob(jobId, jobDocument, jobOperation);
    return;
  }

  String url    = execution["jobDocument"]["url"].as<String>();
  String ver    = execution["jobDocument"]["version"].as<String>();
  String sketch = execution["jobDocument"]["sketch"].as<String>();
  // Where an earlier start of this job left off. A new job comes QUEUED. One
  // this board has started comes back IN_PROGRESS, with the statusDetails it
  // last reported: "rebooting" once it wrote the build and restarted into it,
  // "verifying" once the new build started and is showing that it works.
  // Read now, before anything is published: a publish reuses the buffer
  // these strings may still live in.
  bool started   = strcmp(execution["status"] | "", "IN_PROGRESS") == 0;
  const char* lastDetail = execution["statusDetails"]["detail"] | "";
  bool restarted = started && (strcmp(lastDetail, "rebooting") == 0 || strcmp(lastDetail, "verifying") == 0);

  // The safety check that matters most. Device types have different pins and
  // different logic; flashing a board with another type's firmware
  // bricks it, and a bricked device cannot be fixed over the air. Thing Group
  // targeting should prevent this, but a mis-targeted job must not be able to
  // destroy hardware - so the device refuses anything not built for it.
  if (sketch.length() && sketch != String(_sketch)) {
    Serial.printf("OTA: REFUSED - job is for '%s', this device runs '%s'\n", sketch.c_str(), _sketch);
    reportJobStatus(jobId, "REJECTED", "wrong sketch for this device type");
    return;
  }
  if (ver == String(_version)) {
    if (started && _health.verifying()) {
      // It installed this build and came back on it, and the build has not
      // shown yet that it works. The job is answered SUCCEEDED once it has
      // (keepBuild()); should it not, the board goes back to the build before
      // and that one answers FAILED.
      Serial.printf("OTA: %s started, verifying before keeping it\n", _version);
      _verifyJobId = jobId;
      reportJobStatus(jobId, "IN_PROGRESS", "verifying");
    } else if (started) {
      // It installed this build and came back on it: the update worked.
      Serial.printf("OTA: running %s\n", _version);
      reportJobStatus(jobId, "SUCCEEDED", "running " + ver);
    } else {
      Serial.println("OTA: already on this version");
      reportJobStatus(jobId, "SUCCEEDED", "already current");
    }
    return;
  }
  if (cad::isOlderRelease(ver.c_str(), _version)) {
    // A release older than this build: a job left over from before a newer
    // release reached this board (OtaVersion.h). Going back would only be
    // undone by the newer job, or worse, leave the board on the old build.
    // SUCCEEDED, not REJECTED: the board is where the fleet wants it, and a
    // refusal would count toward the job's abort rule and block promotion.
    Serial.printf("OTA: skipping %s, this device already runs newer %s\n", ver.c_str(), _version);
    reportJobStatus(jobId, "SUCCEEDED", "skipped, already on " + String(_version));
    return;
  }
  if (restarted) {
    // It wrote that build and restarted into it, but this one is running: the
    // new build did not start, and the bootloader went back to this one, or
    // the build calls itself another version. Installing it again would only
    // end here again, download after download, until the job timed out.
    Serial.printf("OTA: %s did not start, still on %s\n", ver.c_str(), _version);
    reportJobStatus(jobId, "FAILED", "came back on " + String(_version));
    return;
  }
  if (!url.length()) { reportJobStatus(jobId, "FAILED", "no url in job document"); return; }
  if (_health.verifying()) {
    // ESP-IDF refuses to write a build while the running one is unconfirmed,
    // and rightly: one on probation must not hand the board on. The job
    // stays pending; keepBuild() asks for it again.
    Serial.printf("OTA: %s waits until this build is kept\n", ver.c_str());
    return;
  }

  applyFirmware(jobId, url);
}

// A job that sets the reading interval for a whole Thing Group: one AWS call
// reaches every board of a type, at the rollout pace and with the abort rules
// of the job (scripts/ota.sh interval). Boards that are offline pick it up
// when they reconnect, like firmware.
void CloudAgenticDevice::handleConfigJob(const String& jobId, JsonObject jobDocument) {
  long seconds = jobDocument["seconds"] | 0L;
  if (!setTelemetryInterval(seconds, "job")) {
    reportJobStatus(jobId, "REJECTED", "seconds must be " + String((unsigned long)cad::MIN_TELEMETRY_SECONDS)
                                        + "-" + String((unsigned long)cad::MAX_TELEMETRY_SECONDS));
    return;
  }
  reportJobStatus(jobId, "SUCCEEDED", "telemetry every " + String(seconds) + " s");
}

// A fleet setting the sketch owns. Copied first: the handler takes a
// document, and the job's lives in the MQTT client's buffer, which the status
// report reuses. A sketch without a handler, or one that does not know the
// operation, refuses it, which counts toward the job's abort rule.
void CloudAgenticDevice::handleSketchJob(const String& jobId, JsonObject jobDocument, const char* operation) {
  StaticJsonDocument<256> doc;
  doc.set(jobDocument);
  String name = operation;
  if (_commandHandler && _commandHandler(doc)) {
    reportJobStatus(jobId, "SUCCEEDED", name + " applied");
  } else {
    reportJobStatus(jobId, "REJECTED", name + " refused by this firmware");
  }
}

/* -------------------------------------------------------------- runtime */

// A command on device/<thing>/command. One that carries a commandId (a Device
// Command record's Id, from Salesforce) is answered on device/<thing>/ack, so
// the record can show whether the board carried it out; one without is
// carried out the same way and not answered.
void CloudAgenticDevice::handleMessage(char* topic, byte* payload, unsigned int length) {
  if (String(topic).indexOf("/jobs/") >= 0) { handleJobDocument(payload, length); return; }

  StaticJsonDocument<512> doc;
  if (deserializeJson(doc, payload, length)) { Serial.println("command: malformed JSON"); return; }

  // Copied before anything is carried out: the answer goes after, and with
  // ArduinoJson 6 the document's strings live in the MQTT client's buffer,
  // which every publish reuses (a sketch may publish from its
  // handler). An invalid commandId is dropped and the command still carried
  // out: the id is for the answer, not a permission.
  char operation[cad::MAX_DETAIL_LENGTH + 1];
  cad::copyText(operation, sizeof operation, doc["operation"] | "");
  char commandId[cad::MAX_COMMAND_ID_LENGTH + 1] = "";
  const char* id = doc["commandId"] | "";
  if (cad::validCommandId(id)) cad::copyText(commandId, sizeof commandId, id);

  // The same command a second time is answered again, not carried out again.
  cad::CommandResult result = cad::CommandResult::Done;
  if (_recent.find(commandId, result)) {
    finishCommand(commandId, operation, result, "already carried out");
    return;
  }

  if (strcmp(doc["operation"] | "", "RESTART") == 0) {
    // A restart of a build on probation would roll it back.
    if (_health.verifying()) {
      finishCommand(commandId, "RESTART", cad::CommandResult::Refused,
                    "new firmware still verifying, try again in 10 minutes");
      return;
    }
    restart(commandId);
    return;
  }

  char detail[cad::MAX_DETAIL_LENGTH + 1] = "";
  result = carryOut(doc, operation, detail, sizeof detail);
  finishCommand(commandId, operation, result, detail);
}

// Carries out every command but RESTART, and says what it came to. `detail`
// gets what the answer adds to the outcome, if anything.
cad::CommandResult CloudAgenticDevice::carryOut(JsonDocument& doc, const char* operation,
                                                char* detail, size_t size) {
  // Credentials are library business, not sketch business. Handling WIFI_UPDATE
  // here means every device type gets remote WiFi changes for free, and no
  // sketch has to know that WiFi exists. Storing is all that happens: the
  // device is by definition still on the OLD network to have received this, so
  // it keeps that connection and only uses the new entry once the old one is
  // gone. That is why the push must be sent BEFORE the network changes.
  if (strcmp(doc["operation"] | "", "WIFI_UPDATE") == 0) {
    if (!saveNetwork(doc["ssid"] | "", doc["passphrase"] | "")) {
      snprintf(detail, size, "ssid is required");
      return cad::CommandResult::Failed;
    }
    Serial.println("wifi: updated over MQTT - identity and certificate untouched");
    snprintf(detail, size, "stored");
    return cad::CommandResult::Done;
  }
  // The same setting the fleet job carries, for one board or a list of them
  // (the device-command API).
  if (strcmp(doc["operation"] | "", "SET_TELEMETRY_INTERVAL") == 0) {
    long seconds = doc["seconds"] | 0L;
    if (!setTelemetryInterval(seconds, "command")) {
      snprintf(detail, size, "seconds must be %lu-%lu",
               (unsigned long)cad::MIN_TELEMETRY_SECONDS, (unsigned long)cad::MAX_TELEMETRY_SECONDS);
      return cad::CommandResult::Failed;
    }
    snprintf(detail, size, "every %ld s", seconds);
    return cad::CommandResult::Done;
  }
  // Live readings for a card that is open, sent by the device-live API. The
  // library keeps the schedule; the sketch only says what a reading is. A
  // missing minutes is refused, not taken as 0, which would end live mode.
  if (strcmp(doc["operation"] | "", "LIVE") == 0) {
    long seconds = doc["seconds"] | 0L, minutes = doc["minutes"] | -1L;
    if (!setLive(seconds, minutes)) {
      snprintf(detail, size, "seconds must be %lu-%lu and minutes 1-%lu, or minutes 0 to stop",
               (unsigned long)cad::MIN_LIVE_SECONDS, (unsigned long)cad::MAX_LIVE_SECONDS,
               (unsigned long)cad::MAX_LIVE_MINUTES);
      return cad::CommandResult::Failed;
    }
    if (minutes == 0) snprintf(detail, size, "off");
    else snprintf(detail, size, "every %ld s for %ld min", seconds, minutes);
    return cad::CommandResult::Done;
  }

  if (_commandHandler && _commandHandler(doc)) return cad::CommandResult::Done;
  if (*operation) snprintf(detail, size, "unknown operation %s", operation);   // cut to fit
  else snprintf(detail, size, "no operation");
  return cad::CommandResult::Refused;
}

// Says on the console what a command came to, and when it carried a
// commandId, remembers it and answers on device/<thing>/ack: QoS 0, a plain
// topic that rule cloud_agentic_iot_device_command_ack reads. The console
// never shows the whole message: a WIFI_UPDATE carries a passphrase.
void CloudAgenticDevice::finishCommand(const char* commandId, const char* operation,
                                       cad::CommandResult result, const char* detail) {
  Serial.printf("command: %s%s%s%s%s\n", operation, *operation ? " " : "", cad::resultName(result),
                *detail ? " - " : "", detail);
  if (!*commandId) return;
  _recent.remember(commandId, result);
  StaticJsonDocument<256> answer;
  answer["commandId"] = commandId;
  answer["operation"] = operation;
  answer["outcome"]   = cad::resultName(result);
  if (*detail) answer["detail"] = detail;
  publishTo("device/" + _thingName + "/ack", answer);
}

// Answered first, because after ESP.restart() the board cannot say anything;
// as in the OTA path, the client then gets half a second to send it. Remembered
// first too: should the same RESTART arrive while it waits, that one is only
// answered. Live mode ends with the restart; the reading interval is in NVS
// and stays.
void CloudAgenticDevice::restart(const char* commandId) {
  finishCommand(commandId, "RESTART", cad::CommandResult::Done, "restarting");
  _mqtt.loop();
  delay(500);
  Serial.println("command: restarting");
  ESP.restart();
}

void CloudAgenticDevice::configureMqtt() {
  _net.setCACert(AWS_ROOT_CA);
  _net.setCertificate(_cert.c_str());
  _net.setPrivateKey(_key.c_str());
  _mqtt.setServer(_endpoint.c_str(), 8883);
  // Jobs documents exceed PubSubClient's 256-byte default and oversized
  // messages are dropped silently - it looks like AWS never sent anything.
  // An OTA job's message is about 1.9 KB: its pre-signed link carries the OTA
  // role's session token. With 2048, a longer token or Thing name was enough
  // to lose the job.
  _mqtt.setBufferSize(4096);
  _mqtt.setCallback(trampoline);
}

// One attempt. Retrying is loop()'s job, paced by the backoff, so that a board
// that cannot reach AWS keeps running its sketch instead of spinning here.
bool CloudAgenticDevice::connectAWS() {
  Serial.printf("aws: connecting as %s\n", _thingName.c_str());
  if (!_mqtt.connect(_thingName.c_str())) {
    Serial.printf("aws: not connected, state %d\n", _mqtt.state());
    return false;
  }
  Serial.printf("aws: connected, %s v%s\n", _sketch, _version);

  _mqtt.subscribe(("$aws/things/" + _thingName + "/jobs/notify-next").c_str());
  _mqtt.subscribe(("device/" + _thingName + "/command").c_str());
  // The answer to $next/get arrives on $next/get/accepted, not notify-next.
  // Without this subscription a job queued while the device was offline is
  // never picked up.
  _mqtt.subscribe(("$aws/things/" + _thingName + "/jobs/$next/get/accepted").c_str());
  // Ask for anything queued while this device was offline.
  _mqtt.publish(("$aws/things/" + _thingName + "/jobs/$next/get").c_str(), "{}");
  return true;
}

void CloudAgenticDevice::retryLater(const char* what) {
  uint32_t wait = _retry.fail(esp_random());
  _nextAttemptAt = millis() + wait;
  _waiting = true;
  Serial.printf("%s: attempt %lu failed, next in %lu ms\n", what,
                (unsigned long)_retry.failures(), (unsigned long)wait);
}

bool CloudAgenticDevice::begin() {
  if (!loadIdentity()) { provisionFromSerial(false); return false; }
  loadSettings();
  // Before Wi-Fi: the deadline counts from boot, and a build that never gets
  // online is one to go back from.
  startOtaVerification();
  configureMqtt();
  if (!connectWiFi()) { provisionFromSerial(true); return false; }
  if (connectAWS()) _retry.reset();
  else retryLater("aws");
  return true;
}

void CloudAgenticDevice::loop() {
  checkSerialWifiUpdate();
  if (!_haveIdentity) return;   // still waiting to be provisioned
  if (_health.verifying()) checkOtaHealth();
  // A live window ends on time whether the board is online or not.
  if (_live.ended(millis())) Serial.println("live: off");
  if (_mqtt.connected()) { _mqtt.loop(); return; }

  // Offline. Until the next attempt is due, return at once.
  if (_waiting && !cad::due(millis(), _nextAttemptAt, _retry.capMs())) return;
  _waiting = false;

  if (WiFi.status() != WL_CONNECTED && !connectWiFi()) { retryLater("wifi"); return; }
  if (!connectAWS()) { retryLater("aws"); return; }
  _retry.reset();
  _mqtt.loop();
}

bool CloudAgenticDevice::publishTo(const String& topic, const JsonDocument& doc) {
  if (!_mqtt.connected()) return false;
  char buf[512];
  serializeJson(doc, buf);
  return _mqtt.publish(topic.c_str(), buf);
}

bool CloudAgenticDevice::publish(const char* subTopic, const JsonDocument& doc) {
  return publishTo("device/" + _thingName + "/" + subTopic, doc);
}

bool CloudAgenticDevice::publishTelemetry(const JsonDocument& doc) {
  return publishTo("$aws/rules/" TELEMETRY_RULE "/device/" + _thingName + "/telemetry", doc);
}

// What the card shows besides the reading itself: which firmware answers, how
// well it hears the access point, and whether it restarted since last time.
bool CloudAgenticDevice::publishLive(JsonDocument& doc) {
  doc["firmware"] = _version;
  doc["rssi"]     = (int)WiFi.RSSI();
  doc["uptime"]   = (uint32_t)(esp_timer_get_time() / 1000000);
  return publishTo("device/" + _thingName + "/live", doc);
}

void CloudAgenticDevice::onCommand(bool (*handler)(JsonDocument&)) { _commandHandler = handler; }

void CloudAgenticDevice::onUpdateStarting(void (*handler)()) { _updateStartingHandler = handler; }

/* ---------------------------------------------- keeping an OTA build */

// A build that boots "pending verify" was just written over the air. It gets
// OTA_VERIFY_DEADLINE_MS to show it works, or the board goes back.
void CloudAgenticDevice::startOtaVerification() {
  const esp_partition_t* running = esp_ota_get_running_partition();
  esp_ota_img_states_t state;
  if (!running || esp_ota_get_state_partition(running, &state) != ESP_OK) return;
  if (state != ESP_OTA_IMG_PENDING_VERIFY) return;

  _health.start(millis(), cad::readingsNeeded(_telemetrySeconds));
  esp_timer_create_args_t args = {};
  args.callback = &rollBackNow;
  args.name = "ota-verify";
  if (esp_timer_create(&args, &s_verifyDeadline) == ESP_OK) {
    esp_timer_start_once(s_verifyDeadline, (uint64_t)cad::OTA_VERIFY_DEADLINE_MS * 1000ULL);
  }
  Serial.printf("OTA: new build %s on probation: kept once it connects, hears its jobs and runs %lu s; "
                "back to the previous build after %lu s otherwise\n",
                _version, (unsigned long)(cad::OTA_STABLE_MS / 1000),
                (unsigned long)(cad::OTA_VERIFY_DEADLINE_MS / 1000));
}

void CloudAgenticDevice::checkOtaHealth() {
  uint32_t now = millis();
  _health.update(now, _mqtt.connected());
  if (_health.healthy(now)) { keepBuild(); return; }
  if (_health.overdue(now)) {
    // The timer would do it too; here the console says why first.
    Serial.printf("OTA: %s did not show it works in %lu s, going back to the previous build\n",
                  _version, (unsigned long)(cad::OTA_VERIFY_DEADLINE_MS / 1000));
    delay(100);
    esp_ota_mark_app_invalid_rollback_and_reboot();
  }
}

// Kept first, answered second: SUCCEEDED then means the board will stay on
// this build, whatever happens next.
void CloudAgenticDevice::keepBuild() {
  s_buildKept = true;
  if (s_verifyDeadline) esp_timer_stop(s_verifyDeadline);
  esp_err_t err = esp_ota_mark_app_valid_cancel_rollback();
  _health.confirmed();
  if (err != ESP_OK) {
    // The build then stays on probation in flash: the next restart goes back.
    Serial.printf("OTA: could not mark %s valid (error %d)\n", _version, (int)err);
  }
  Serial.printf("OTA: %s works, kept\n", _version);
  if (_verifyJobId.length()) {
    reportJobStatus(_verifyJobId, "SUCCEEDED", "running " + String(_version));
    _verifyJobId = "";
  }
  // Anything that waited while this build was on probation.
  _mqtt.publish(("$aws/things/" + _thingName + "/jobs/$next/get").c_str(), "{}");
}
