/*
 * DeviceSilenceService.cls
 *
 * The silent-device alert, Salesforce half: a monitored device that sent no
 * reading for the configured minutes gets one Case, so a person goes and
 * looks before anyone trusts its quiet.
 *
 * AWS decides when, Salesforce decides what. The device-silence Lambda finds
 * the devices with no reading for SilentDeviceMinutes (config/<env>.json)
 * and calls this action once per 200 of them, as the integration user. It
 * reports each silent episode once; this class makes sure a device never
 * has two open Cases from the rule, so a device that comes and goes does
 * not fill the queue.
 *
 * For each device it opens a Case on the device's Asset (Origin
 * Silent Device Rule), owned by the alert queue
 * (Device_Platform_Setting__mdt.Room_Temp_Case_Queue__c, the same queue as
 * the temperature alert, so the ward board counts it), unless a Case from
 * this rule is already open for that Asset. The Case says what the Asset's
 * connection shows, because that is the first thing to check:
 *   - Offline: the board lost power, Wi-Fi or its connection to AWS.
 *   - Online: the board is up but sends no readings, so check the sensor.
 *
 * An Internal Device (DeviceRoles) is a ward board that sends no readings,
 * so it is never reported. A device with no matching Asset is answered
 * NO_DEVICE: AWS then stops reporting it until it reads again.
 *
 * Without sharing: the Cases are owned by a queue and the Assets may be
 * invisible to the integration user. A dedupe that cannot see the open Case
 * would open a duplicate. Only Device_Integration may run this class.
 *
 * Bulk shape: 3 queries (Assets, open Cases, queue) and 1 insert per call,
 * however many devices it carries. It never throws for one bad device: an
 * exception would fail all 200, and AWS would send them all again.
 */
public without sharing class DeviceSilenceService {

    /** Case Origin of the rule's Cases, and how it recognises its own. */
    public static final String ORIGIN = 'Silent Device Rule';

    public static final String OPENED = 'OPENED';
    public static final String ALREADY_OPEN = 'ALREADY_OPEN';
    public static final String NO_DEVICE = 'NO_DEVICE';
    public static final String INTERNAL_DEVICE = 'INTERNAL_DEVICE';
    public static final String FAILED = 'FAILED';

    /** One silent device, as the device-silence Lambda sends it. */
    public class Silence {
        @InvocableVariable(required=true label='Device ID' description='The board\'s AWS IoT Thing name, which is its Asset\'s Serial Number.')
        public String deviceId;

        @InvocableVariable(label='Last Reading At (ms)'
                           description='When AWS IoT last received a reading from it, in milliseconds since 1970-01-01 UTC. Empty when unknown.')
        public Long lastReadingAtMillis;

        @InvocableVariable(required=true label='Silent Minutes' description='The window it went over: SilentDeviceMinutes in AWS.')
        public Integer silentMinutes;
    }

    /** What happened for one device. */
    public class Outcome {
        @InvocableVariable public String deviceId;
        @InvocableVariable(description='OPENED, ALREADY_OPEN, NO_DEVICE, INTERNAL_DEVICE or FAILED.')
        public String outcome;
        @InvocableVariable public Id caseId;
    }

    @InvocableMethod(label='Report Silent Devices'
                     description='Opens one Case per monitored device that stopped sending readings, unless one from this rule is already open for its Asset.'
                     category='Device Platform')
    public static List<Outcome> report(List<Silence> silences) {
        List<Outcome> outcomes = new List<Outcome>();
        if (silences == null) {
            return outcomes;
        }
        // One Outcome per input, in order; the first input of a device decides.
        Map<String, Silence> firstByDevice = new Map<String, Silence>();
        for (Silence silence : silences) {
            Outcome o = new Outcome();
            o.deviceId = silence == null ? null : silence.deviceId;
            o.outcome = NO_DEVICE;
            outcomes.add(o);
            if (silence != null && String.isNotBlank(silence.deviceId) && !firstByDevice.containsKey(silence.deviceId)) {
                firstByDevice.put(silence.deviceId, silence);
            }
        }
        if (firstByDevice.isEmpty()) {
            return outcomes;
        }

        Map<String, String> outcomeByDevice = new Map<String, String>();
        Map<String, Id> caseByDevice = new Map<String, Id>();
        open(firstByDevice, outcomeByDevice, caseByDevice);

        for (Outcome o : outcomes) {
            if (o.deviceId != null && outcomeByDevice.containsKey(o.deviceId)) {
                o.outcome = outcomeByDevice.get(o.deviceId);
                o.caseId = caseByDevice.get(o.deviceId);
            }
        }
        return outcomes;
    }

    private static void open(Map<String, Silence> firstByDevice, Map<String, String> outcomeByDevice, Map<String, Id> caseByDevice) {
        Map<String, Asset> assetByDevice = assetsFor(firstByDevice.keySet(), outcomeByDevice);

        Set<Id> assetIds = new Set<Id>();
        for (Asset device : assetByDevice.values()) {
            assetIds.add(device.Id);
        }
        // Closed Cases are ignored on purpose: a closed one leads to a new one.
        Map<Id, Id> openCaseByAsset = new Map<Id, Id>();
        for (Case existing : [
            SELECT Id, AssetId FROM Case
            WHERE AssetId IN :assetIds AND IsClosed = false AND Origin = :ORIGIN
        ]) {
            openCaseByAsset.put(existing.AssetId, existing.Id);
        }
        for (String deviceId : new List<String>(assetByDevice.keySet())) {
            Id openCase = openCaseByAsset.get(assetByDevice.get(deviceId).Id);
            if (openCase != null) {
                outcomeByDevice.put(deviceId, ALREADY_OPEN);
                caseByDevice.put(deviceId, openCase);
                assetByDevice.remove(deviceId);
            }
        }
        if (assetByDevice.isEmpty()) {
            return;
        }

        Id queueId = alertQueueId();
        List<String> deviceIds = new List<String>(assetByDevice.keySet());
        List<Case> cases = new List<Case>();
        for (String deviceId : deviceIds) {
            Asset device = assetByDevice.get(deviceId);
            Silence silence = firstByDevice.get(deviceId);
            Case alertCase = new Case(
                AssetId = device.Id,
                Origin = ORIGIN,
                Priority = 'High',
                Subject = subject(deviceId, silence).left(255),
                Description = describe(deviceId, silence, device).left(32000)
            );
            if (queueId != null) {
                alertCase.OwnerId = queueId;
            }
            cases.add(alertCase);
        }

        Database.SaveResult[] results = Database.insert(cases, false);
        for (Integer i = 0; i < results.size(); i++) {
            if (results[i].isSuccess()) {
                outcomeByDevice.put(deviceIds[i], OPENED);
                caseByDevice.put(deviceIds[i], results[i].getId());
            } else {
                // FAILED: AWS leaves the device unreported and sends it again next run.
                outcomeByDevice.put(deviceIds[i], FAILED);
                System.debug(LoggingLevel.ERROR, 'Silent-device Case for ' + deviceIds[i] + ' not created: ' + errorsOf(results[i]));
            }
        }
    }

    /**
     * The one Asset of each device, locked so two calls for the same device
     * cannot both open a Case. Matched as RoomTemperatureCaseService does:
     * exactly one Asset with that serial number, compared case-sensitively,
     * whose Thing is the device. Devices left out get their outcome here.
     */
    private static Map<String, Asset> assetsFor(Set<String> keys, Map<String, String> outcomeByDevice) {
        Map<String, List<Asset>> bySerialNumber = new Map<String, List<Asset>>();
        for (Asset device : [
            SELECT Id, RecordTypeId, SerialNumber, Thing_ARN__c,
                   Connection_Status__c, Connection_Since__c, Last_Disconnect_Reason__c
            FROM Asset WHERE SerialNumber IN :keys FOR UPDATE
        ]) {
            if (String.isBlank(device.SerialNumber) || !keys.contains(device.SerialNumber)) {
                continue;   // the same serial number in another case
            }
            if (!bySerialNumber.containsKey(device.SerialNumber)) {
                bySerialNumber.put(device.SerialNumber, new List<Asset>());
            }
            bySerialNumber.get(device.SerialNumber).add(device);
        }
        Map<String, Asset> byDevice = new Map<String, Asset>();
        for (String deviceId : keys) {
            List<Asset> matches = bySerialNumber.get(deviceId);
            if (matches == null || matches.size() != 1
                    || !deviceId.equals(DeviceProvisioningService.thingNameIn(matches[0].Thing_ARN__c))) {
                outcomeByDevice.put(deviceId, NO_DEVICE);
            } else if (DeviceRoles.isInternal(matches[0])) {
                outcomeByDevice.put(deviceId, INTERNAL_DEVICE);
            } else {
                byDevice.put(deviceId, matches[0]);
            }
        }
        return byDevice;
    }

    /** The alert queue, or null (the Case keeps the default owner) when it is missing. */
    private static Id alertQueueId() {
        String queueName;
        try {
            queueName = DevicePlatformSettings.roomTempCaseQueue();
        } catch (DevicePlatformSettings.SettingException e) {
            System.debug(LoggingLevel.ERROR, e.getMessage() + ' Silent-device Cases keep the default owner.');
            return null;
        }
        for (QueueSobject row : [
            SELECT QueueId FROM QueueSobject
            WHERE SobjectType = 'Case' AND Queue.DeveloperName = :queueName
            LIMIT 1
        ]) {
            return row.QueueId;
        }
        System.debug(LoggingLevel.ERROR, 'Queue ' + queueName + ' is missing or does not accept Cases; Case left with the default owner');
        return null;
    }

    @TestVisible
    private static String subject(String deviceId, Silence silence) {
        return 'No readings for ' + minutes(silence) + ' min from ' + deviceId;
    }

    @TestVisible
    private static String describe(String deviceId, Silence silence, Asset device) {
        String last = silence.lastReadingAtMillis == null
            ? 'an unknown time'
            : Datetime.newInstance(silence.lastReadingAtMillis).formatGmt('yyyy-MM-dd HH:mm:ss') + ' UTC';
        String text = 'Device ' + deviceId + ' sent no reading for at least ' + minutes(silence)
            + ' minutes. Its last reading reached AWS at ' + last + '. ';
        if (device.Connection_Status__c == DeviceConnectionService.OFFLINE) {
            text += 'The board is Offline' + since(device)
                + (String.isBlank(device.Last_Disconnect_Reason__c) ? '' : ' (' + device.Last_Disconnect_Reason__c + ')')
                + ': check its power, its Wi-Fi network and its cable. ';
        } else if (device.Connection_Status__c == DeviceConnectionService.ONLINE) {
            text += 'The board is Online' + since(device)
                + ' but sends no readings: check that its sensor is plugged in and wired as in the install guide, '
                + 'then restart the board from its Device Commands. ';
        } else {
            text += 'Its connection is not known yet: check its power, Wi-Fi and sensor. ';
        }
        return text + 'Until it reads again, what it monitors is not watched: check it by hand. '
            + 'No new Case opens while this one is open; close it once the device reads again.';
    }

    private static Integer minutes(Silence silence) {
        return silence.silentMinutes == null ? 0 : silence.silentMinutes;
    }

    private static String since(Asset device) {
        return device.Connection_Since__c == null ? '' : ' since ' + device.Connection_Since__c.formatGmt('yyyy-MM-dd HH:mm:ss') + ' UTC';
    }

    private static String errorsOf(Database.SaveResult result) {
        List<String> messages = new List<String>();
        for (Database.Error error : result.getErrors()) {
            messages.add(error.getMessage());
        }
        return String.join(messages, ' | ');
    }
}
