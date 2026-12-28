/*
 * DeviceReadingsAgentActionTest.cls
 *
 * The agent's read action: the latest readings of one device, newest first,
 * with the Asset's connection fields, and a plain message instead of a guess
 * when there is no such device, no reading, or a duplicate serial number.
 * Plus the newest reading stored in AWS, from POST /device-live, which
 * DeviceApiMock answers for every test that does not set its own mock.
 */
@IsTest
private class DeviceReadingsAgentActionTest {

    private static Integer readingNumber = 0;

    // Usernames are unique across every org, so these carry the org's Id.
    private static String username(String who) {
        return who + '@' + UserInfo.getOrganizationId() + '.example.com';
    }

    /**
     * A care team member who talks to the agent, and one who may not read
     * device data. The action reads in user mode, and fields deployed through
     * the Metadata API give no profile any field access, the deploying
     * admin's included, so the first gets it the way a real one does: from
     * Patient_Care_Agent. That also proves the permission set is enough.
     */
    @TestSetup
    static void users() {
        User member = user('agent-reader');
        User outsider = user('agent-outsider');
        insert new List<User>{ member, outsider };
        insert new PermissionSetAssignment(
            AssigneeId      = member.Id,
            PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'Patient_Care_Agent'].Id
        );
    }

    private static User user(String who) {
        return new User(
            Username          = username(who),
            Email             = who + '@example.com',
            LastName          = who,
            Alias             = who.left(8),
            ProfileId         = UserInfo.getProfileId(),
            TimeZoneSidKey    = UserInfo.getTimeZone().getID(),
            LocaleSidKey      = UserInfo.getLocale(),
            LanguageLocaleKey = UserInfo.getLanguage(),
            EmailEncodingKey  = 'UTF-8'
        );
    }

    private static User member() {
        return [SELECT Id FROM User WHERE Username = :username('agent-reader')];
    }

    private static DeviceApiMock aws;

    private static List<DeviceReadingsAgentAction.ReadingsResult> call(
            List<DeviceReadingsAgentAction.ReadingsRequest> requests) {
        if (aws == null) {
            aws = new DeviceApiMock();
        }
        Test.setMock(HttpCalloutMock.class, aws);
        List<DeviceReadingsAgentAction.ReadingsResult> results;
        System.runAs(member()) {
            Test.startTest();
            results = DeviceReadingsAgentAction.getLatestReadings(requests);
            Test.stopTest();
        }
        return results;
    }

    private static Asset device(String serialNumber) {
        Account patient = TestAccounts.patient('Readings Patient');
        insert patient;
        Asset device = new Asset(
            Name = 'Monitor ' + serialNumber, SerialNumber = serialNumber, AccountId = patient.Id, Status = 'Installed',
            Connection_Status__c = 'Online', Connection_Since__c = Datetime.newInstanceGmt(2026, 11, 6, 8, 0, 0),
            Last_Telemetry_At__c = Datetime.newInstanceGmt(2026, 11, 6, 12, 30, 0)
        );
        // The Asset trigger would provision the device in AWS.
        TriggerHandler.bypass('AssetTriggerHandler');
        insert device;
        TriggerHandler.clearBypass('AssetTriggerHandler');
        return device;
    }

    private static Patient_Vitals__c reading(String deviceId, Integer minute, Decimal heartRate) {
        readingNumber++;
        return new Patient_Vitals__c(
            Device__c = deviceId,
            Device_Reading_Id__c = deviceId + '-' + readingNumber,
            Timestamp__c = Datetime.newInstanceGmt(2026, 11, 6, 12, minute, 0),
            Heart_Rate__c = heartRate,
            SpO2__c = 97,
            Temperature__c = 36.8,
            Patient_State__c = 'STABLE',
            Risk_Score__c = 10,
            Source_System__c = 'AWS_IoT'
        );
    }

    private static DeviceReadingsAgentAction.ReadingsRequest req(String deviceId, Integer readingCount) {
        DeviceReadingsAgentAction.ReadingsRequest r = new DeviceReadingsAgentAction.ReadingsRequest();
        r.deviceId = deviceId;
        r.readingCount = readingCount;
        return r;
    }

    private static DeviceReadingsAgentAction.ReadingsResult one(String deviceId, Integer readingCount) {
        List<DeviceReadingsAgentAction.ReadingsResult> results = call(
            new List<DeviceReadingsAgentAction.ReadingsRequest>{ req(deviceId, readingCount) });
        Assert.areEqual(1, results.size(), 'One result per request');
        return results[0];
    }

    @IsTest
    static void lastTelemetryFallsBackToTheNewestReading() {
        Asset d = device('PatientExternalESP32');
        d.Last_Telemetry_At__c = null;
        TriggerHandler.bypass('AssetTriggerHandler');
        update d;
        TriggerHandler.clearBypass('AssetTriggerHandler');
        insert new List<Patient_Vitals__c>{ reading('PatientExternalESP32', 1, 70), reading('PatientExternalESP32', 4, 72) };

        DeviceReadingsAgentAction.ReadingsResult res = one('PatientExternalESP32', 5);

        Assert.isTrue(res.success, res.message);
        Assert.areEqual(Datetime.newInstanceGmt(2026, 11, 6, 12, 4, 0), res.lastTelemetryAt,
            'With no Last Telemetry At on the Asset, the newest reading\'s time');
    }

    @IsTest
    static void contactDetailsTypedOnTheAssetReachTheAgentMasked() {
        Asset d = device('PatientExternalESP32');
        d.Name = 'Room 4 monitor, family 555-123-4567, nurse.lead@example.com';
        d.Last_Disconnect_Reason__c = 'Unplugged, call 555-123-4567';
        TriggerHandler.bypass('AssetTriggerHandler');
        update d;
        TriggerHandler.clearBypass('AssetTriggerHandler');

        DeviceReadingsAgentAction.ReadingsResult res = one('PatientExternalESP32', 5);

        Assert.areEqual('Room 4 monitor, family [PHONE_1], [EMAIL_1]', res.deviceName);
        Assert.areEqual('Unplugged, call [PHONE_1]', res.lastDisconnectReason);
        Assert.areEqual('PatientExternalESP32', res.deviceId, 'The device ID is the key, never masked');
    }

    @IsTest
    static void returnsTheLatestReadingsNewestFirstWithTheConnection() {
        device('PatientExternalESP32');
        List<Patient_Vitals__c> rows = new List<Patient_Vitals__c>();
        for (Integer minute = 0; minute < 8; minute++) {
            rows.add(reading('PatientExternalESP32', minute, 70 + minute));
        }
        insert rows;

        DeviceReadingsAgentAction.ReadingsResult res = one('PatientExternalESP32', 3);

        Assert.isTrue(res.success, res.message);
        Assert.areEqual(3, res.readingsReturned, 'Only as many as asked for');
        Assert.areEqual(77, res.latestHeartRate, 'The newest reading is the latest');
        Assert.areEqual(Datetime.newInstanceGmt(2026, 11, 6, 12, 7, 0), res.latestReadingAt, 'Newest timestamp');
        Assert.areEqual('STABLE', res.latestPatientState, 'State of the newest reading');
        Assert.areEqual('Online', res.connectionStatus, 'The Asset\'s connection status');
        Assert.areEqual('Monitor PatientExternalESP32', res.deviceName, 'The Asset\'s name');
        Assert.areEqual(Datetime.newInstanceGmt(2026, 11, 6, 12, 30, 0), res.lastTelemetryAt, 'Last telemetry');

        List<String> lines = res.readings.split('\n');
        Assert.areEqual(3, lines.size(), 'One line per reading');
        Assert.isTrue(lines[0].startsWith('2026-11-06 12:07:00 UTC'), lines[0]);
        Assert.isTrue(lines[2].startsWith('2026-11-06 12:05:00 UTC'), lines[2]);
        Assert.isTrue(lines[0].contains('blood pressure not measured'), 'An unmeasured value says so: ' + lines[0]);
    }

    @IsTest
    static void aReadingSaysTheAlertTemperatureItWasJudgedBy() {
        device('PatientExternalESP32');
        Patient_Vitals__c demo = reading('PatientExternalESP32', 1, 70);
        demo.Alert_Temperature__c = 30.0;
        Patient_Vitals__c older = reading('PatientExternalESP32', 0, 70);
        insert new List<Patient_Vitals__c>{ demo, older };

        List<String> lines = one('PatientExternalESP32', 2).readings.split('\n');

        Assert.isTrue(lines[0].contains(', alert temperature 30.0 C'), lines[0]);
        Assert.isFalse(lines[1].contains('alert temperature'), 'Nothing said when the record has none: ' + lines[1]);
    }

    @IsTest
    static void defaultsToFiveAndCapsAtTwenty() {
        device('Test9');
        List<Patient_Vitals__c> rows = new List<Patient_Vitals__c>();
        for (Integer minute = 0; minute < 25; minute++) {
            rows.add(reading('Test9', minute, 80));
        }
        insert rows;

        List<DeviceReadingsAgentAction.ReadingsResult> results = call(
            new List<DeviceReadingsAgentAction.ReadingsRequest>{ req('Test9', null), req('Test9', 500), req('Test9', 0) });

        Assert.areEqual(DeviceReadingsAgentAction.DEFAULT_READINGS, results[0].readingsReturned, 'Default when not given');
        Assert.areEqual(DeviceReadingsAgentAction.MAX_READINGS, results[1].readingsReturned, 'Capped');
        Assert.areEqual(DeviceReadingsAgentAction.DEFAULT_READINGS, results[2].readingsReturned, 'Zero means the default');
    }

    @IsTest
    static void onlyTheNamedDevicesReadingsComeBack() {
        device('PatientExternalESP32');
        insert new List<Patient_Vitals__c>{ reading('PatientExternalESP32', 1, 72), reading('Other', 2, 140) };

        DeviceReadingsAgentAction.ReadingsResult res = one('PatientExternalESP32', 10);

        Assert.areEqual(1, res.readingsReturned, 'Another device\'s reading is not this one\'s');
        Assert.areEqual(72, res.latestHeartRate, 'This device\'s reading');
    }

    @IsTest
    static void anUnknownDeviceIsSaidPlainly() {
        DeviceReadingsAgentAction.ReadingsResult res = one('No-Such-Device', 5);

        Assert.isFalse(res.success, 'Nothing to answer from');
        Assert.isTrue(res.message.contains('No device with serial number No-Such-Device'), res.message);
        Assert.isNull(res.readings, 'No readings invented');
    }

    @IsTest
    static void aDeviceWithNoReadingsSucceedsWithNone() {
        device('Test10');

        DeviceReadingsAgentAction.ReadingsResult res = one('Test10', 5);

        Assert.isTrue(res.success, 'The device exists');
        Assert.areEqual(0, res.readingsReturned, 'No readings');
        Assert.isNull(res.latestHeartRate, 'No value invented');
        Assert.isTrue(res.message.contains('no readings'), res.message);
        Assert.areEqual('Online', res.connectionStatus, 'The connection is still reported');
    }

    @IsTest
    static void aDuplicateSerialNumberIsNotGuessedBetween() {
        device('Twin');
        device('Twin');
        insert reading('Twin', 1, 72);

        DeviceReadingsAgentAction.ReadingsResult res = one('Twin', 5);

        Assert.isFalse(res.success, 'Two devices: the readings belong to neither for sure');
        Assert.isTrue(res.message.contains('2 devices share serial number Twin'), res.message);
    }

    @IsTest
    static void aSerialNumberInAnotherCaseIsNotAMatch() {
        device('patientexternalesp32');

        DeviceReadingsAgentAction.ReadingsResult res = one('PatientExternalESP32', 5);

        Assert.isFalse(res.success, 'Serial numbers are matched case-sensitively, like the rest of the device code');
    }

    @IsTest
    static void aBlankDeviceIdIsRejectedWithoutFailingTheBatch() {
        device('PatientExternalESP32');
        insert reading('PatientExternalESP32', 1, 72);

        List<DeviceReadingsAgentAction.ReadingsResult> results = call(
            new List<DeviceReadingsAgentAction.ReadingsRequest>{ req(' ', 5), req('PatientExternalESP32', 5) });

        Assert.isFalse(results[0].success, 'Blank device ID');
        Assert.isTrue(results[0].message.contains('required'), results[0].message);
        Assert.isTrue(results[1].success, 'A bad request must not fail its neighbour');
    }

    @IsTest
    static void tooManyDevicesInOneCallAreRefusedNotQueriedPastTheLimit() {
        List<DeviceReadingsAgentAction.ReadingsRequest> many = new List<DeviceReadingsAgentAction.ReadingsRequest>();
        for (Integer i = 0; i < DeviceReadingsAgentAction.MAX_DEVICES_PER_CALL + 5; i++) {
            many.add(req('Device-' + i, 5));
        }

        List<DeviceReadingsAgentAction.ReadingsResult> results;
        Integer queries;
        System.runAs(member()) {
            Test.startTest();
            results = DeviceReadingsAgentAction.getLatestReadings(many);
            queries = Limits.getQueries();
            Test.stopTest();
        }

        Assert.areEqual(many.size(), results.size(), 'Every request gets a result');
        Assert.isTrue(results[results.size() - 1].message.startsWith('Too many devices'), results[results.size() - 1].message);
        Assert.isTrue(queries <= DeviceReadingsAgentAction.MAX_DEVICES_PER_CALL + 1, queries + ' queries');
    }

    @IsTest
    static void anEmptyCallReturnsNothing() {
        System.runAs(member()) {
            Assert.areEqual(0, DeviceReadingsAgentAction.getLatestReadings(new List<DeviceReadingsAgentAction.ReadingsRequest>()).size(),
                'No requests, no results');
            Assert.areEqual(0, DeviceReadingsAgentAction.getLatestReadings(null).size(), 'Null is treated as empty');
        }
    }

    @IsTest
    static void theNewestReadingStoredInAwsComesWithItsAge() {
        device('PatientExternalESP32');
        insert reading('PatientExternalESP32', 1, 72);

        DeviceReadingsAgentAction.ReadingsResult res = one('PatientExternalESP32', 5);

        Assert.isTrue(res.success, res.message);
        Assert.areEqual(new List<String>{ 'device-live' }, aws.paths, 'One callout, to POST /device-live');
        Assert.areEqual('PatientExternalESP32', aws.bodies[0].get('thingName'), 'Asked about the named device');
        Assert.areEqual('latest', aws.bodies[0].get('mode'), 'Only reads: mode latest sends nothing to the board');
        Assert.areEqual(Datetime.newInstanceGmt(2026, 11, 6, 5, 29, 30), res.liveReadingAt, 'When the board took it');
        Assert.areEqual(22.5, res.liveTemperature, 'Live temperature');
        Assert.areEqual(41, res.liveHumidity, 'Live humidity');
        Assert.isTrue(res.liveReadingAgeMinutes > 0, 'Its age in minutes');
        Assert.isTrue(res.latestReadingAgeMinutes > 0, 'The saved reading\'s age in minutes');
        Assert.isTrue(res.liveMessage.contains('22.5 C'), res.liveMessage);
    }

    @IsTest
    static void aFailedLiveCallStillReturnsTheSavedReadings() {
        device('PatientExternalESP32');
        insert reading('PatientExternalESP32', 1, 72);
        aws = new DeviceApiMock();
        aws.statusCode = 503;

        DeviceReadingsAgentAction.ReadingsResult res = one('PatientExternalESP32', 5);

        Assert.isTrue(res.success, 'The saved readings do not depend on AWS: ' + res.message);
        Assert.areEqual(72, res.latestHeartRate, 'Saved reading still there');
        Assert.isNull(res.liveReadingAt, 'No live reading made up');
        Assert.isTrue(res.liveMessage.contains('unavailable'), res.liveMessage);
    }

    @IsTest
    static void anUnknownDeviceCostsNoCallout() {
        one('Nobody', 5);
        Assert.areEqual(0, aws.paths.size(), 'No AWS call for a device that is not there');
    }

    @IsTest
    static void someoneWithoutThePermissionSetIsToldSo() {
        device('PatientExternalESP32');
        insert reading('PatientExternalESP32', 1, 72);
        User outsider = [SELECT Id FROM User WHERE Username = :username('agent-outsider')];

        DeviceReadingsAgentAction.ReadingsResult res;
        System.runAs(outsider) {
            Test.startTest();
            res = DeviceReadingsAgentAction.getLatestReadings(
                new List<DeviceReadingsAgentAction.ReadingsRequest>{ req('PatientExternalESP32', 5) })[0];
            Test.stopTest();
        }

        // Same profile, no Patient_Care_Agent: the device fields are out of
        // reach, user mode stops the read, and no reading reaches the agent.
        Assert.isFalse(res.success, 'Read as the user, not the system: ' + res.message);
        Assert.isNull(res.latestHeartRate, 'No reading leaks past the user\'s access');
        Assert.isTrue(res.message.contains('with your access'), res.message);
    }

    // Dec 3: "When did CompanyInternalESP32 last send anything?" was answered
    // from temperature history the gauge never has. Last contact now comes
    // from the connection AWS IoT reports, for any device.

    private static Asset internalDevice(String serialNumber, String status, Datetime since, String reason) {
        Asset d = device(serialNumber);
        // The Account lookup filter: an Internal Device belongs to a business account.
        Account ward = new Account(Name = 'Readings Ward');
        insert ward;
        d.AccountId = ward.Id;
        d.RecordTypeId = DeviceRoles.internalRecordTypeId();
        d.Connection_Status__c = status;
        d.Connection_Since__c = since;
        d.Last_Disconnect_Reason__c = reason;
        d.Last_Telemetry_At__c = null;
        TriggerHandler.bypass('AssetTriggerHandler');
        update d;
        TriggerHandler.clearBypass('AssetTriggerHandler');
        return d;
    }

    @IsTest
    static void anOnlineInternalDeviceIsInContactNowAndSendsNoReadings() {
        DeviceReadingsAgentAction.now = Datetime.newInstanceGmt(2026, 12, 3, 16, 0, 0);
        internalDevice('CompanyInternalESP32', 'Online', Datetime.newInstanceGmt(2026, 12, 3, 13, 0, 0), null);

        DeviceReadingsAgentAction.ReadingsResult res = one('CompanyInternalESP32', 5);

        Assert.isTrue(res.success, res.message);
        Assert.areEqual('Internal Device', res.deviceRole);
        Assert.isFalse(res.sendsReadings, 'The gauge has no sensor');
        Assert.areEqual(0, res.lastContactAgeMinutes, 'Online is in contact now');
        Assert.areEqual(DeviceReadingsAgentAction.now, res.lastContactAt);
        Assert.isTrue(res.contactSummary.contains('internal device with no sensor, so it never sends temperature readings'), res.contactSummary);
        Assert.isTrue(res.contactSummary.contains('is Online now: connected to AWS IoT since 2026-12-03 13:00 UTC (about 3 hours ago)'), res.contactSummary);
        Assert.areEqual(res.contactSummary, res.message, 'The message is the answer');
        Assert.areEqual(0, aws.paths.size(), 'No /device-live callout for a board with no readings');
        Assert.areEqual(0, res.readingsReturned);
    }

    @IsTest
    static void anOfflineInternalDeviceGivesItsDisconnectTimeAndReason() {
        DeviceReadingsAgentAction.now = Datetime.newInstanceGmt(2026, 12, 3, 16, 0, 0);
        internalDevice('CompanyInternalESP32', 'Offline', Datetime.newInstanceGmt(2026, 12, 3, 15, 48, 0), 'CONNECTION_LOST');

        DeviceReadingsAgentAction.ReadingsResult res = one('CompanyInternalESP32', 5);

        Assert.isTrue(res.success, res.message);
        Assert.areEqual(Datetime.newInstanceGmt(2026, 12, 3, 15, 48, 0), res.lastContactAt);
        Assert.areEqual(12, res.lastContactAgeMinutes);
        Assert.isTrue(res.contactSummary.contains('is Offline: AWS IoT last heard from it at 2026-12-03 15:48 UTC (12 minutes ago), disconnect reason CONNECTION_LOST.'), res.contactSummary);
    }

    @IsTest
    static void anInternalDeviceThatNeverConnectedIsSaidPlainly() {
        internalDevice('CompanyInternalESP32', null, null, null);

        DeviceReadingsAgentAction.ReadingsResult res = one('CompanyInternalESP32', 5);

        Assert.isTrue(res.success, res.message);
        Assert.isNull(res.lastContactAt, 'Nothing made up');
        Assert.isTrue(res.contactSummary.contains('Salesforce has no connection record for CompanyInternalESP32 yet'), res.contactSummary);
    }

    @IsTest
    static void aMonitoringDeviceGetsItsContactAndAQuietWarning() {
        DeviceReadingsAgentAction.now = Datetime.newInstanceGmt(2026, 11, 6, 15, 0, 0);
        device('PatientExternalESP32');
        insert reading('PatientExternalESP32', 1, 72);
        aws = new DeviceApiMock();
        aws.statusCode = 503;   // no live reading: the saved one, 3 hours old, is the newest

        DeviceReadingsAgentAction.ReadingsResult res = one('PatientExternalESP32', 5);

        Assert.areEqual('Monitoring Device', res.deviceRole);
        Assert.isTrue(res.sendsReadings);
        Assert.areEqual(0, res.lastContactAgeMinutes, 'Online');
        Assert.isFalse(res.contactSummary.contains('no sensor'), res.contactSummary);
        Assert.isTrue(res.contactSummary.contains('Its newest reading, though, is from about 3 hours ago.'), res.contactSummary);
    }

    @IsTest
    static void agesReadAtAGlance() {
        Assert.areEqual('1 minute ago', DeviceReadingsAgentAction.ago(1));
        Assert.areEqual('89 minutes ago', DeviceReadingsAgentAction.ago(89));
        Assert.areEqual('about 2 hours ago', DeviceReadingsAgentAction.ago(120));
        Assert.areEqual('about 3 days ago', DeviceReadingsAgentAction.ago(3 * 24 * 60));
    }
}
