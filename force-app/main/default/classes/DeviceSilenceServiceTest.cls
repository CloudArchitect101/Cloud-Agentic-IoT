/*
 * DeviceSilenceServiceTest.cls
 *
 * Covers the Report Silent Devices action as the device-silence Lambda calls
 * it: one open Case per silent monitored device, owned by the alert queue and
 * linked to its Asset, saying what its connection shows; no second Case while
 * one is open; no Case for an Internal Device or a device with no Asset; one
 * Outcome per input, in order. When a device counts as silent is AWS's
 * decision, tested in test/lambda/device-silence.test.js and
 * test/lambda/patient-vitals.test.js.
 */
@IsTest
private class DeviceSilenceServiceTest {

    private static final String ARN_PREFIX = 'arn:aws:iot:us-east-2:111122223333:thing/';
    private static final String QUEUE = 'SilentDeviceTestQueue';
    private static final Long LAST_READING = Datetime.newInstanceGmt(2026, 12, 16, 12, 0, 0).getTime();

    @TestSetup
    static void queue() {
        // Group and QueueSobject are setup objects: mixed DML forces runAs.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Group caseQueue = new Group(Name = 'Silent Device Test Queue', DeveloperName = QUEUE, Type = 'Queue');
            insert caseQueue;
            insert new QueueSobject(QueueId = caseQueue.Id, SobjectType = 'Case');
        }
    }

    /** Every test starts here: the static override does not survive @TestSetup. */
    private static void settings() {
        Device_Platform_Setting__mdt settings = DeviceTestSettings.use();
        settings.Room_Temp_Case_Queue__c = QUEUE;
        Test.setMock(HttpCalloutMock.class, new DeviceApiMock());
    }

    private static Asset device(String thingName, String connection, Id recordTypeId) {
        // An Internal Device takes a business account (Asset.AccountId's lookup filter).
        Account patient = recordTypeId == null
            ? TestAccounts.patient('Silent Device Patient ' + thingName)
            : new Account(Name = 'Silent Device Ward ' + thingName);
        insert patient;
        Asset device = new Asset(
            Name = 'Device ' + thingName, SerialNumber = thingName, AccountId = patient.Id, Status = 'Installed',
            Thing_ARN__c = ARN_PREFIX + thingName, Provisioning_Status__c = 'Provisioned',
            Connection_Status__c = connection,
            Connection_Since__c = Datetime.newInstanceGmt(2026, 12, 16, 11, 0, 0),
            Last_Disconnect_Reason__c = connection == 'Offline' ? 'CONNECTION_LOST' : null
        );
        if (recordTypeId != null) {
            device.RecordTypeId = recordTypeId;
        }
        TriggerHandler.bypass('AssetTriggerHandler');
        insert device;
        TriggerHandler.clearBypass('AssetTriggerHandler');
        return device;
    }

    private static DeviceSilenceService.Silence silence(String deviceId) {
        DeviceSilenceService.Silence s = new DeviceSilenceService.Silence();
        s.deviceId = deviceId;
        s.lastReadingAtMillis = LAST_READING;
        s.silentMinutes = 10;
        return s;
    }

    private static List<DeviceSilenceService.Outcome> report(List<String> deviceIds) {
        List<DeviceSilenceService.Silence> inputs = new List<DeviceSilenceService.Silence>();
        for (String deviceId : deviceIds) {
            inputs.add(silence(deviceId));
        }
        return DeviceSilenceService.report(inputs);
    }

    private static List<Case> ruleCases() {
        return [SELECT Id, Origin, Priority, AssetId, OwnerId, Subject, Description
                FROM Case WHERE Origin = :DeviceSilenceService.ORIGIN ORDER BY CreatedDate, Id];
    }

    @IsTest
    static void aSilentOnlineDeviceGetsOneCaseThatSaysCheckTheSensor() {
        settings();
        Asset monitored = device('PatientExternalESP32', 'Online', null);

        Test.startTest();
        List<DeviceSilenceService.Outcome> outcomes = report(new List<String>{ 'PatientExternalESP32' });
        Test.stopTest();

        List<Case> cases = ruleCases();
        Assert.areEqual(1, cases.size(), 'One Case');
        Assert.areEqual(DeviceSilenceService.OPENED, outcomes[0].outcome);
        Assert.areEqual(cases[0].Id, outcomes[0].caseId, 'The Outcome names the Case');
        Assert.areEqual(monitored.Id, cases[0].AssetId, 'Linked to the device');
        Assert.areEqual([SELECT Id FROM Group WHERE DeveloperName = :QUEUE].Id, cases[0].OwnerId, 'Owned by the alert queue');
        Assert.areEqual('High', cases[0].Priority);
        Assert.areEqual('No readings for 10 min from PatientExternalESP32', cases[0].Subject);
        Assert.isTrue(cases[0].Description.contains('2026-12-16 12:00:00 UTC'), cases[0].Description);
        Assert.isTrue(cases[0].Description.contains('is Online'), cases[0].Description);
        Assert.isTrue(cases[0].Description.contains('sensor'), cases[0].Description);
    }

    @IsTest
    static void anOfflineDeviceCaseSaysCheckPowerAndWifi() {
        settings();
        device('PatientExternalESP32', 'Offline', null);

        Test.startTest();
        report(new List<String>{ 'PatientExternalESP32' });
        Test.stopTest();

        String description = ruleCases()[0].Description;
        Assert.isTrue(description.contains('is Offline since 2026-12-16 11:00:00 UTC (CONNECTION_LOST)'), description);
        Assert.isTrue(description.contains('Wi-Fi'), description);
    }

    @IsTest
    static void anOpenRuleCaseMeansNoSecondOne() {
        settings();
        device('PatientExternalESP32', 'Online', null);
        Id first = report(new List<String>{ 'PatientExternalESP32' })[0].caseId;

        Test.startTest();
        List<DeviceSilenceService.Outcome> again = report(new List<String>{ 'PatientExternalESP32' });
        Test.stopTest();

        Assert.areEqual(1, ruleCases().size(), 'Still one Case');
        Assert.areEqual(DeviceSilenceService.ALREADY_OPEN, again[0].outcome);
        Assert.areEqual(first, again[0].caseId, 'Names the open Case');
    }

    @IsTest
    static void aClosedRuleCaseMeansANewOne() {
        settings();
        Asset monitored = device('PatientExternalESP32', 'Online', null);
        insert new Case(Subject = 'Earlier', Origin = DeviceSilenceService.ORIGIN, AssetId = monitored.Id, Status = 'Closed');

        Test.startTest();
        List<DeviceSilenceService.Outcome> outcomes = report(new List<String>{ 'PatientExternalESP32' });
        Test.stopTest();

        Assert.areEqual(DeviceSilenceService.OPENED, outcomes[0].outcome);
        Assert.areEqual(1, [SELECT COUNT() FROM Case WHERE Origin = :DeviceSilenceService.ORIGIN AND IsClosed = false]);
    }

    @IsTest
    static void noCaseForAnInternalDeviceOrADeviceWithNoAsset() {
        settings();
        device('CompanyInternalESP32', 'Online', DeviceRoles.internalRecordTypeId());

        Test.startTest();
        List<DeviceSilenceService.Outcome> outcomes = report(new List<String>{ 'CompanyInternalESP32', 'NoSuchBoard' });
        Test.stopTest();

        Assert.areEqual(0, ruleCases().size(), 'No Case');
        Assert.areEqual(DeviceSilenceService.INTERNAL_DEVICE, outcomes[0].outcome);
        Assert.areEqual(DeviceSilenceService.NO_DEVICE, outcomes[1].outcome);
    }

    @IsTest
    static void manyDevicesInOneCallGetOneOutcomeEachInOrderAndOneCaseEach() {
        settings();
        List<String> names = new List<String>();
        for (Integer i = 0; i < 20; i++) {
            names.add('pm-' + i);
            device('pm-' + i, 'Online', null);
        }
        names.add('pm-3');   // a repeat in the same call opens nothing more

        Test.startTest();
        List<DeviceSilenceService.Outcome> outcomes = report(names);
        Integer queries = Limits.getQueries();
        Test.stopTest();

        Assert.areEqual(names.size(), outcomes.size(), 'One Outcome per input');
        for (Integer i = 0; i < names.size(); i++) {
            Assert.areEqual(names[i], outcomes[i].deviceId, 'In order');
        }
        Assert.areEqual(20, ruleCases().size(), 'One Case per device');
        Assert.isTrue(queries < 20, 'Fewer queries than devices (the Case trigger adds its own): ' + queries);
    }

    @IsTest
    static void emptyAndBlankInputsChangeNothing() {
        settings();
        Assert.areEqual(0, DeviceSilenceService.report(null).size());
        DeviceSilenceService.Silence blank = new DeviceSilenceService.Silence();
        List<DeviceSilenceService.Outcome> outcomes = DeviceSilenceService.report(new List<DeviceSilenceService.Silence>{ blank });
        Assert.areEqual(DeviceSilenceService.NO_DEVICE, outcomes[0].outcome);
        Assert.areEqual(0, ruleCases().size());
    }

    @IsTest
    static void anUnknownLastReadingSaysSo() {
        DeviceSilenceService.Silence s = silence('pm-1');
        s.lastReadingAtMillis = null;
        String text = DeviceSilenceService.describe('pm-1', s, new Asset());
        Assert.isTrue(text.contains('an unknown time'), text);
        Assert.isTrue(text.contains('not known yet'), text);
    }
}
