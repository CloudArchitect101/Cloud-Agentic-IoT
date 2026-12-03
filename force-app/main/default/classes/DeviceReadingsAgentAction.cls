/*
 * DeviceReadingsAgentAction.cls
 *
 * The Patient Care agent's read action: what a patient monitoring device has
 * reported lately, and whether it is connected. The topic tells the agent to
 * answer only from retrieved readings, so without this action every answer
 * would be "I have no data".
 *
 * A device is named by its serial number (Asset.SerialNumber), which is also
 * its AWS IoT Thing name and the Device__c on each Patient_Vitals__c row.
 *
 * Read-only, and it reads as the person talking to the agent: "with sharing"
 * and WITH USER_MODE, so the agent sees exactly the Assets, readings and
 * fields that person may see. An unreadable field fails the query rather
 * than coming back empty, and the agent is told so instead of guessing.
 * No patient name is returned: the device is the subject, not the person.
 * The two fields people or AWS write free text into, the Asset's name and
 * its last disconnect reason, go through PiiMaskingService first, so an
 * email or phone number typed there reaches the model as [EMAIL_1] or
 * [PHONE_1], never as itself.
 *
 * Two sources, because Salesforce keeps only the readings someone must act
 * on (state changes and re-alerts): the saved readings come from
 * Patient_Vitals__c, and the newest reading the board stored in AWS comes
 * from one callout per device to the device API's POST /device-live in mode
 * "latest", which only reads (it sends nothing to the board). The live part
 * may fail or be absent (Prod keeps no readings in AWS) without failing the
 * saved part; liveMessage then says why. Both carry their age in minutes,
 * so the agent never has to work out from timestamps how old a reading is.
 *
 * Last contact (Dec 3): "When did CompanyInternalESP32 last send anything?"
 * was answered from Data Cloud's temperature history, which an Internal
 * Device (the corp ticket gauge, no sensor) never has, so the agent said "no
 * readings for 7 days" about a board that was online. Contact Summary now
 * answers it for any device from what AWS IoT last saw: Online means AWS IoT
 * heard from the board within about 45 s (it closes a silent connection
 * after 1.5 times the keep-alive); Offline gives the disconnect time and
 * reason. An Internal Device is said plainly to send no readings, and gets
 * no readings query and no /device-live callout, since it has none.
 *
 * Its own class because Apex allows one @InvocableMethod per class.
 */
public with sharing class DeviceReadingsAgentAction {

    /** How many readings come back when the agent does not say. */
    @TestVisible
    private static final Integer DEFAULT_READINGS = 5;

    /** The most it may ask for: enough for a trend, small enough to read. */
    @TestVisible
    private static final Integer MAX_READINGS = 20;

    /** Each device costs one query for its readings, so one call reads at most this many. */
    @TestVisible
    private static final Integer MAX_DEVICES_PER_CALL = 20;

    public class ReadingsRequest {
        @InvocableVariable(required=true label='Device ID'
            description='The device serial number (Asset.SerialNumber), the same as its AWS IoT Thing name.')
        public String deviceId;

        @InvocableVariable(label='Number of Readings'
            description='How many of the latest readings to return, newest first. 5 if empty, at most 20.')
        public Integer readingCount;
    }

    public class ReadingsResult {
        @InvocableVariable(label='Success') public Boolean success;
        @InvocableVariable(label='Message') public String message;
        @InvocableVariable(label='Device ID') public String deviceId;
        @InvocableVariable(label='Device Name') public String deviceName;
        @InvocableVariable(label='Connection Status') public String connectionStatus;
        @InvocableVariable(label='Connection Since') public Datetime connectionSince;
        @InvocableVariable(label='Last Disconnect Reason') public String lastDisconnectReason;
        @InvocableVariable(label='Last Telemetry At') public Datetime lastTelemetryAt;
        @InvocableVariable(label='Readings Returned') public Integer readingsReturned;
        @InvocableVariable(label='Latest Reading At') public Datetime latestReadingAt;
        @InvocableVariable(label='Latest Heart Rate') public Decimal latestHeartRate;
        @InvocableVariable(label='Latest SpO2') public Decimal latestSpO2;
        @InvocableVariable(label='Latest Temperature') public Decimal latestTemperature;
        @InvocableVariable(label='Latest Patient State') public String latestPatientState;
        @InvocableVariable(label='Latest Risk Score') public Decimal latestRiskScore;
        @InvocableVariable(label='Readings'
            description='One line per reading, newest first. A value that was not measured says not measured.')
        public String readings;
        @InvocableVariable(label='Latest Reading Age Minutes'
            description='How many minutes ago the newest saved reading was taken.')
        public Integer latestReadingAgeMinutes;
        @InvocableVariable(label='Live Reading At'
            description='When the board took its newest reading stored in AWS. Empty when AWS has none or could not be read.')
        public Datetime liveReadingAt;
        @InvocableVariable(label='Live Reading Age Minutes'
            description='How many minutes ago the board took its newest reading stored in AWS.')
        public Integer liveReadingAgeMinutes;
        @InvocableVariable(label='Live Temperature' description='Temperature in C of the newest reading stored in AWS.')
        public Decimal liveTemperature;
        @InvocableVariable(label='Live Humidity' description='Relative humidity in % of the newest reading stored in AWS.')
        public Decimal liveHumidity;
        @InvocableVariable(label='Live Message'
            description='About the newest reading stored in AWS: what it is, or why there is none.')
        public String liveMessage;
        @InvocableVariable(label='Device Role'
            description='Internal Device (a ward board such as the ticket gauge: no sensor, it never sends readings) or Monitoring Device (has a temperature sensor).')
        public String deviceRole;
        @InvocableVariable(label='Sends Readings'
            description='False for an Internal Device, which has no sensor and never sends readings.')
        public Boolean sendsReadings;
        @InvocableVariable(label='Last Contact At'
            description='When AWS IoT last heard from the board: now while it is Online, the disconnect time while Offline. Empty when Salesforce has no connection record for it.')
        public Datetime lastContactAt;
        @InvocableVariable(label='Last Contact Age Minutes'
            description='How many minutes ago AWS IoT last heard from the board. 0 while it is Online.')
        public Integer lastContactAgeMinutes;
        @InvocableVariable(label='Contact Summary'
            description='One or two sentences, as written for the user: whether the device is online, when it last made contact, and for an Internal Device that it sends no readings. Use it for when a device last sent anything or was last seen.')
        public String contactSummary;
    }

    @InvocableMethod(
        label='Get Latest Device Readings'
        description='Returns the latest readings a monitored device reported, and whether the device is connected.'
        category='Patient Care')
    public static List<ReadingsResult> getLatestReadings(List<ReadingsRequest> requests) {
        List<ReadingsResult> results = new List<ReadingsResult>();
        Set<String> wanted = new Set<String>();
        for (ReadingsRequest req : requests == null ? new List<ReadingsRequest>() : requests) {
            ReadingsResult res = new ReadingsResult();
            res.success = false;
            results.add(res);
            if (req == null || String.isBlank(req.deviceId)) {
                res.message = 'A device ID (the device serial number) is required.';
                continue;
            }
            res.deviceId = req.deviceId.trim();
            if (wanted.size() >= MAX_DEVICES_PER_CALL && !wanted.contains(res.deviceId)) {
                res.message = 'Too many devices in one request; ask for at most ' + MAX_DEVICES_PER_CALL + '.';
                res.deviceId = null;
                continue;
            }
            wanted.add(res.deviceId);
        }
        if (wanted.isEmpty()) {
            return results;
        }

        DeviceApiClient live = null;
        Map<String, List<Asset>> devicesBySerial;
        try {
            devicesBySerial = assetsBySerial(wanted);
        } catch (QueryException e) {
            // Most often a field the user may not read: say so, do not guess.
            return failAll(results, 'The device record could not be read with your access: ' + e.getMessage());
        }

        for (Integer i = 0; i < results.size(); i++) {
            ReadingsResult res = results[i];
            if (res.deviceId == null) {
                continue;
            }
            List<Asset> matches = devicesBySerial.get(res.deviceId);
            if (matches == null || matches.isEmpty()) {
                res.message = 'No device with serial number ' + res.deviceId + ' that you have access to.';
                continue;
            }
            if (matches.size() > 1) {
                res.message = matches.size() + ' devices share serial number ' + res.deviceId
                    + '; the readings cannot be tied to one of them. Ask an admin to fix the duplicate.';
                continue;
            }
            Asset device = matches[0];
            // Typed by people, so it can hold a phone number or an email; the
            // agent's model gets the PII tokens instead (chapter 10).
            res.deviceName = PiiMaskingService.mask(device.Name).maskedText;
            res.connectionStatus = device.Connection_Status__c;
            res.connectionSince = device.Connection_Since__c;
            res.lastDisconnectReason = PiiMaskingService.mask(device.Last_Disconnect_Reason__c).maskedText;
            res.lastTelemetryAt = device.Last_Telemetry_At__c;
            res.sendsReadings = device.RecordType?.DeveloperName != DeviceRoles.INTERNAL_DEVICE;
            res.deviceRole = res.sendsReadings ? MONITORING_ROLE : INTERNAL_ROLE;

            if (!res.sendsReadings) {
                // No sensor: no readings to query, nothing stored in AWS to call for.
                res.success = true;
                res.readingsReturned = 0;
                res.readings = '';
                res.liveMessage = 'Internal device: it has no sensor, so AWS stores no readings for it.';
                describeContact(res);
                res.message = res.contactSummary;
                continue;
            }

            List<Patient_Vitals__c> latest;
            try {
                latest = latestReadings(res.deviceId, clamp(requests[i].readingCount));
            } catch (QueryException e) {
                res.message = 'The readings could not be read with your access: ' + e.getMessage();
                continue;
            }
            describe(res, latest);
            if (live == null) {
                live = new DeviceApiClient();
            }
            describeLive(res, live);
            describeContact(res);
        }
        return results;
    }

    @TestVisible
    private static final String INTERNAL_ROLE = 'Internal Device';
    @TestVisible
    private static final String MONITORING_ROLE = 'Monitoring Device';

    /** Fixed in tests, so ages are known. */
    @TestVisible
    private static Datetime now = null;

    private static Datetime current() {
        return now == null ? Datetime.now() : now;
    }

    /**
     * When AWS IoT last heard from the board, and one sentence the agent
     * quotes. The connection fields come from AWS IoT's own connect and
     * disconnect events (DeviceConnectionService), so they hold for every
     * board, with or without a sensor.
     */
    @TestVisible
    private static void describeContact(ReadingsResult res) {
        Datetime at = current();
        List<String> parts = new List<String>();
        if (res.sendsReadings == false) {
            parts.add(res.deviceId + ' is an internal device with no sensor, so it never sends temperature readings; '
                + 'its last contact is its connection to AWS IoT.');
        }
        if (res.connectionStatus == DeviceConnectionService.ONLINE) {
            res.lastContactAt = at;
            res.lastContactAgeMinutes = 0;
            parts.add(res.deviceId + ' is Online now: connected to AWS IoT'
                + (res.connectionSince == null ? '' : ' since ' + stamp(res.connectionSince) + ' (' + ago(minutesBetween(res.connectionSince, at)) + ')')
                + ', and AWS IoT drops a board it has not heard from within about 45 seconds, so it is in contact now.');
        } else if (res.connectionStatus == DeviceConnectionService.OFFLINE) {
            res.lastContactAt = res.connectionSince;
            if (res.lastTelemetryAt != null && (res.lastContactAt == null || res.lastTelemetryAt > res.lastContactAt)) {
                res.lastContactAt = res.lastTelemetryAt;
            }
            res.lastContactAgeMinutes = minutesBetween(res.lastContactAt, at);
            parts.add(res.deviceId + ' is Offline'
                + (res.lastContactAt == null ? ', and Salesforce does not know when it was last in contact.'
                    : ': AWS IoT last heard from it at ' + stamp(res.lastContactAt) + ' (' + ago(res.lastContactAgeMinutes) + ')'
                        + (String.isBlank(res.lastDisconnectReason) ? '.' : ', disconnect reason ' + res.lastDisconnectReason + '.')));
        } else {
            res.lastContactAt = res.sendsReadings == false ? null : res.lastTelemetryAt;
            res.lastContactAgeMinutes = minutesBetween(res.lastContactAt, at);
            parts.add('Salesforce has no connection record for ' + res.deviceId
                + ' yet: it has not connected to AWS IoT since it was set up, or its connect events are not reaching Salesforce'
                + (res.lastContactAt == null ? '.' : '. Its newest reading was at ' + stamp(res.lastContactAt) + ' (' + ago(res.lastContactAgeMinutes) + ').'));
        }
        // Connected but quiet: a monitoring board whose newest reading is old.
        Integer readingAge = res.liveReadingAgeMinutes != null ? res.liveReadingAgeMinutes : res.latestReadingAgeMinutes;
        if (res.sendsReadings == true && res.connectionStatus == DeviceConnectionService.ONLINE
                && readingAge != null && readingAge > 60) {
            parts.add('Its newest reading, though, is from ' + ago(readingAge) + '.');
        }
        res.contactSummary = String.join(parts, ' ');
    }

    private static String stamp(Datetime at) {
        return at.formatGmt('yyyy-MM-dd HH:mm') + ' UTC';
    }

    private static Integer minutesBetween(Datetime earlier, Datetime later) {
        return earlier == null ? null : Math.max(0L, (later.getTime() - earlier.getTime()) / 60000L).intValue();
    }

    /** An age people read at a glance, as DeviceHistoryAgentAction.ago says it. */
    @TestVisible
    private static String ago(Integer minutes) {
        if (minutes == null || minutes < 90) {
            Integer m = minutes == null ? 0 : minutes;
            return m == 1 ? '1 minute ago' : m + ' minutes ago';
        }
        if (minutes < 48 * 60) {
            return 'about ' + Decimal.valueOf(minutes).divide(60, 0, System.RoundingMode.HALF_UP) + ' hours ago';
        }
        return 'about ' + Decimal.valueOf(minutes).divide(24 * 60, 0, System.RoundingMode.HALF_UP) + ' days ago';
    }

    /**
     * The newest reading the board stored in AWS, from POST /device-live in
     * mode "latest". Never fails the result: a failed call only says so in
     * liveMessage. This action writes nothing, so a callout here never
     * meets uncommitted work, and the next device's queries may follow it.
     */
    @TestVisible
    private static void describeLive(ReadingsResult res, DeviceApiClient client) {
        if (!client.canCall()) {
            res.liveMessage = 'The live reading was not read: this request has no callout left. Ask about fewer devices at once.';
            return;
        }
        DeviceApiClient.Result result = client.post('device-live',
            new Map<String, Object>{ 'thingName' => res.deviceId, 'mode' => 'latest' });
        if (!result.succeeded()) {
            res.liveMessage = 'The live reading from AWS is unavailable right now (' + result.summary() + ').';
            return;
        }
        Map<String, Object> latest;
        try {
            Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(result.body);
            latest = (Map<String, Object>) body.get('latest');
        } catch (Exception e) {
            res.liveMessage = 'AWS answered with something this action cannot read, so there is no live reading.';
            return;
        }
        if (latest == null || latest.get('at') == null) {
            res.liveMessage = 'AWS holds no stored reading for device ' + res.deviceId + '.';
            return;
        }
        res.liveReadingAt = (Datetime) JSON.deserialize('"' + (String) latest.get('at') + '"', Datetime.class);
        res.liveReadingAgeMinutes = ageMinutes(res.liveReadingAt);
        res.liveTemperature = decimalOrNull(latest.get('temperature'));
        res.liveHumidity = decimalOrNull(latest.get('humidity'));
        if (res.lastTelemetryAt == null || res.liveReadingAt > res.lastTelemetryAt) {
            res.lastTelemetryAt = res.liveReadingAt;
        }
        res.liveMessage = 'Newest reading the board stored in AWS, ' + res.liveReadingAgeMinutes + ' minutes ago: temperature '
            + value(res.liveTemperature, ' C') + ', humidity ' + value(res.liveHumidity, ' %') + '.';
    }

    private static Integer ageMinutes(Datetime at) {
        return minutesBetween(at, current());
    }

    private static Decimal decimalOrNull(Object raw) {
        return raw instanceof Decimal || raw instanceof Integer || raw instanceof Double || raw instanceof Long
            ? Decimal.valueOf(String.valueOf(raw)) : null;
    }

    /** Matched case-sensitively, as DeviceCommandService.prepare matches a device. */
    private static Map<String, List<Asset>> assetsBySerial(Set<String> serials) {
        Map<String, List<Asset>> bySerial = new Map<String, List<Asset>>();
        for (Asset device : [
            SELECT Id, Name, SerialNumber, Connection_Status__c, Connection_Since__c,
                   Last_Disconnect_Reason__c, Last_Telemetry_At__c, RecordType.DeveloperName
            FROM Asset
            WHERE SerialNumber IN :serials
            WITH USER_MODE
        ]) {
            if (!serials.contains(device.SerialNumber)) {
                continue;   // the same serial number in another case
            }
            if (!bySerial.containsKey(device.SerialNumber)) {
                bySerial.put(device.SerialNumber, new List<Asset>());
            }
            bySerial.get(device.SerialNumber).add(device);
        }
        return bySerial;
    }

    private static List<Patient_Vitals__c> latestReadings(String deviceId, Integer howMany) {
        return [
            SELECT Timestamp__c, Heart_Rate__c, SpO2__c, Temperature__c, BP_Systolic__c, BP_Diastolic__c,
                   Humidity__c, Patient_State__c, Risk_Score__c, Room_Temperature_Alert__c,
                   Alert_Temperature__c
            FROM Patient_Vitals__c
            WHERE Device__c = :deviceId
            WITH USER_MODE
            ORDER BY Timestamp__c DESC NULLS LAST
            LIMIT :howMany
        ];
    }

    private static void describe(ReadingsResult res, List<Patient_Vitals__c> latest) {
        res.success = true;
        res.readingsReturned = latest.size();
        if (latest.isEmpty()) {
            res.message = 'Device ' + res.deviceId + ' has no readings you have access to.';
            res.readings = '';
            return;
        }
        Patient_Vitals__c newest = latest[0];
        res.latestReadingAt = newest.Timestamp__c;
        res.latestReadingAgeMinutes = ageMinutes(newest.Timestamp__c);
        res.latestHeartRate = newest.Heart_Rate__c;
        res.latestSpO2 = newest.SpO2__c;
        res.latestTemperature = newest.Temperature__c;
        res.latestPatientState = newest.Patient_State__c;
        res.latestRiskScore = newest.Risk_Score__c;
        // Nothing writes Asset.Last_Telemetry_At__c yet, so fall back to the
        // newest reading: a null here made the device look silent.
        if (res.lastTelemetryAt == null) {
            res.lastTelemetryAt = newest.Timestamp__c;
        }

        List<String> lines = new List<String>();
        for (Patient_Vitals__c reading : latest) {
            lines.add(line(reading));
        }
        res.readings = String.join(lines, '\n');
        res.message = latest.size() + ' latest reading' + (latest.size() == 1 ? '' : 's')
            + ' for device ' + res.deviceId + ', newest first.';
    }

    private static String line(Patient_Vitals__c reading) {
        String at = reading.Timestamp__c == null ? 'unknown time' : reading.Timestamp__c.formatGmt('yyyy-MM-dd HH:mm:ss') + ' UTC';
        String bp = reading.BP_Systolic__c == null && reading.BP_Diastolic__c == null ? 'not measured'
            : value(reading.BP_Systolic__c) + '/' + value(reading.BP_Diastolic__c) + ' mmHg';
        return at
            + ': heart rate ' + value(reading.Heart_Rate__c, ' bpm')
            + ', SpO2 ' + value(reading.SpO2__c, ' %')
            + ', temperature ' + value(reading.Temperature__c, ' C')
            + ', blood pressure ' + bp
            + ', humidity ' + value(reading.Humidity__c, ' %')
            + ', state ' + (String.isBlank(reading.Patient_State__c) ? 'not reported' : reading.Patient_State__c)
            + ', risk score ' + value(reading.Risk_Score__c, '')
            // The level the device alerted at, so the agent never assumes one.
            + (reading.Alert_Temperature__c == null ? '' : ', alert temperature ' + reading.Alert_Temperature__c.toPlainString() + ' C')
            + (reading.Room_Temperature_Alert__c == true ? ', temperature alert flag set' : '');
    }

    private static String value(Decimal measured, String unit) {
        return measured == null ? 'not measured' : measured.toPlainString() + unit;
    }

    private static String value(Decimal measured) {
        return measured == null ? '?' : measured.toPlainString();
    }

    private static Integer clamp(Integer requested) {
        if (requested == null || requested < 1) {
            return DEFAULT_READINGS;
        }
        return Math.min(requested, MAX_READINGS);
    }

    private static List<ReadingsResult> failAll(List<ReadingsResult> results, String message) {
        for (ReadingsResult res : results) {
            if (res.deviceId != null) {
                res.message = message;
            }
        }
        return results;
    }
}
