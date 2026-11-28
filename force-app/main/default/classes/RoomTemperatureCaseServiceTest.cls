/*
 * RoomTemperatureCaseServiceTest.cls
 *
 * Covers Patient_Vitals__c insert -> PatientVitalsTrigger ->
 * PatientVitalsTriggerHandler -> RoomTemperatureCaseService: one open Case
 * per device from a flagged reading, owned by the configured queue and
 * linked to the device's Asset, and nothing else: no Device Command. When a reading counts (the alert temperature, the throttle) is AWS's decision and
 * is tested in test/lambda/patient-vitals.test.js; here a reading counts
 * when Room_Temperature_Alert__c is true.
 */
@IsTest
private class RoomTemperatureCaseServiceTest {

    private static final String ARN_PREFIX = 'arn:aws:iot:us-east-2:111122223333:thing/';
    private static final String QUEUE = 'RoomTempTestQueue';
    private static final String NO_CASE_QUEUE = 'RoomTempNoCaseQueue';
    private static final String ORIGIN = 'Room Temperature Rule';
    private static Integer readingNumber = 0;

    @TestSetup
    static void queues() {
        // Group and QueueSobject are setup objects: mixed DML forces runAs.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Group caseQueue = new Group(Name = 'Room Temp Test Queue', DeveloperName = QUEUE, Type = 'Queue');
            Group noCases = new Group(Name = 'Room Temp No Case Queue', DeveloperName = NO_CASE_QUEUE, Type = 'Queue');
            insert new List<Group>{ caseQueue, noCases };
            insert new QueueSobject(QueueId = caseQueue.Id, SobjectType = 'Case');
        }
    }

    /** Every test starts here: the static override does not survive @TestSetup. */
    private static Device_Platform_Setting__mdt settings() {
        Device_Platform_Setting__mdt settings = DeviceTestSettings.use();
        settings.Room_Temp_Case_Queue__c = QUEUE;
        Test.setMock(HttpCalloutMock.class, new DeviceApiMock());
        return settings;
    }

    private static Id queueId(String developerName) {
        return [SELECT Id FROM Group WHERE Type = 'Queue' AND DeveloperName = :developerName].Id;
    }

    /** Provisioned devices whose serial number is their Thing name, saved without the Asset trigger. */
    private static List<Asset> devices(List<String> thingNames) {
        Account patient = TestAccounts.patient('Room Temp Patient');
        insert patient;
        List<Asset> devices = new List<Asset>();
        for (Integer i = 0; i < thingNames.size(); i++) {
            devices.add(new Asset(
                Name = 'Device ' + thingNames[i], SerialNumber = thingNames[i], AccountId = patient.Id, Status = 'Installed',
                Thing_ARN__c = ARN_PREFIX + thingNames[i], Provisioning_Status__c = 'Provisioned'
            ));
        }
        TriggerHandler.bypass('AssetTriggerHandler');
        insert devices;
        TriggerHandler.clearBypass('AssetTriggerHandler');
        return devices;
    }

    private static Asset device(String thingName) {
        return devices(new List<String>{ thingName })[0];
    }

    private static Patient_Vitals__c reading(String deviceId, Decimal temperature, Boolean flagged) {
        readingNumber++;
        Datetime at = Datetime.newInstanceGmt(2026, 11, 6, 12, 0, 0).addSeconds(30 * readingNumber);
        return new Patient_Vitals__c(
            Device__c = deviceId,
            Device_Reading_Id__c = deviceId + '-' + readingNumber,
            Temperature__c = temperature,
            Humidity__c = 41,
            Timestamp__c = at,
            Patient_State__c = 'STABLE',
            Source_System__c = 'AWS_IoT',
            Room_Temperature_Alert__c = flagged
        );
    }

    private static Patient_Vitals__c hot(String deviceId) {
        return reading(deviceId, 30.0, true);
    }

    private static List<Case> ruleCases() {
        return [SELECT Id, Origin, Priority, AssetId, OwnerId, Subject, Description, Status
                FROM Case WHERE Origin = :ORIGIN ORDER BY CreatedDate, Id];
    }

    // The rule opens Cases only: it never sends the board a command.
    private static Integer commands() {
        return [SELECT COUNT() FROM Device_Command__c];
    }

    private static void close(Case roomCase) {
        update new Case(Id = roomCase.Id, Status = 'Closed');
    }

    @IsTest
    static void noRuleCaseYetOpensOneOwnedByTheQueueAndLinkedToTheAsset() {
        settings();
        Asset monitored = device('PatientExternalESP32');

        Test.startTest();
        insert hot('PatientExternalESP32');
        Test.stopTest();

        List<Case> cases = ruleCases();
        Assert.areEqual(1, cases.size(), 'One Case');
        Assert.areEqual(ORIGIN, cases[0].Origin, 'Marked as the rule\'s own');
        Assert.areEqual('High', cases[0].Priority, 'Priority');
        Assert.areEqual(monitored.Id, cases[0].AssetId, 'Linked to the device');
        Assert.areEqual(queueId(QUEUE), cases[0].OwnerId, 'Owned by the queue');
        Assert.isTrue(cases[0].Subject.contains('30.0'), cases[0].Subject);
        Assert.isTrue(cases[0].Subject.contains('PatientExternalESP32'), cases[0].Subject);
        Assert.isTrue(cases[0].Subject.startsWith('High temperature'), cases[0].Subject);
        Assert.isTrue(cases[0].Description.contains('not a diagnosis'), cases[0].Description);
        Assert.isTrue(cases[0].Description.contains('SOP-WARD-001'), cases[0].Description);
    }

    @IsTest
    static void anOpenRuleCaseMeansNoNewOne() {
        settings();
        device('PatientExternalESP32');

        Test.startTest();
        insert hot('PatientExternalESP32');
        insert hot('PatientExternalESP32');
        Test.stopTest();

        Assert.areEqual(1, ruleCases().size(), 'Still one open Case');
    }

    @IsTest
    static void onlyClosedRuleCasesMeansANewOne() {
        settings();
        Asset monitored = device('PatientExternalESP32');
        insert new Case(Subject = 'Earlier', Origin = ORIGIN, AssetId = monitored.Id, Status = 'Closed');

        Test.startTest();
        insert hot('PatientExternalESP32');
        Test.stopTest();

        List<Case> cases = ruleCases();
        Assert.areEqual(2, cases.size(), 'The closed one and a new one');
        Assert.areNotEqual('Closed', cases[1].Status, 'The new one is open');
    }

    @IsTest
    static void anOpenCaseWithAnotherOriginDoesNotCount() {
        settings();
        Asset monitored = device('PatientExternalESP32');
        insert new Case(Subject = 'Escalation', Origin = 'Agentforce', AssetId = monitored.Id);

        Test.startTest();
        insert hot('PatientExternalESP32');
        Test.stopTest();

        Assert.areEqual(1, ruleCases().size(), 'A rule Case is still opened');
    }

    @IsTest
    static void twoFlaggedReadingsOfOneDeviceInOneBatchOpenOneCase() {
        settings();
        device('PatientExternalESP32');

        Test.startTest();
        insert new List<Patient_Vitals__c>{ hot('PatientExternalESP32'), reading('PatientExternalESP32', 31.0, true) };
        Test.stopTest();

        List<Case> cases = ruleCases();
        Assert.areEqual(1, cases.size(), 'One Case for the device');
        Assert.isTrue(cases[0].Subject.contains('30.0'), 'The first reading wins: ' + cases[0].Subject);
        Assert.areEqual(0, commands(), 'No command to the board');
    }

    @IsTest
    static void unflaggedReadingsCostNoQueryAndNoDml() {
        settings();
        device('PatientExternalESP32');

        Test.startTest();
        Integer queries = Limits.getQueries();
        Integer dml = Limits.getDmlStatements();
        insert new List<Patient_Vitals__c>{ reading('PatientExternalESP32', 36.8, false), reading('PatientExternalESP32', 38.7, false) };
        Integer activeQueries = Limits.getQueries() - queries;
        Integer activeDml = Limits.getDmlStatements() - dml;

        TriggerHandler.bypass('PatientVitalsTriggerHandler');
        queries = Limits.getQueries();
        dml = Limits.getDmlStatements();
        insert new List<Patient_Vitals__c>{ reading('PatientExternalESP32', 36.8, false), reading('PatientExternalESP32', 38.7, false) };
        Integer bypassedQueries = Limits.getQueries() - queries;
        Integer bypassedDml = Limits.getDmlStatements() - dml;
        TriggerHandler.clearBypass('PatientVitalsTriggerHandler');
        Test.stopTest();

        Assert.areEqual(bypassedQueries, activeQueries, 'No query for unflagged readings');
        Assert.areEqual(bypassedDml, activeDml, 'No DML for unflagged readings');
        Assert.areEqual(0, ruleCases().size(), 'Body temperatures above 30 C open nothing');
    }

    @IsTest
    static void flaggedFalseIsTheAwsSideOf29point9() {
        settings();
        device('PatientExternalESP32');

        Test.startTest();
        insert reading('PatientExternalESP32', 29.9, false);
        Assert.areEqual(0, [SELECT COUNT() FROM Case WHERE Origin = :ORIGIN], 'Not flagged: no Case');
        insert reading('PatientExternalESP32', 30.0, true);
        Test.stopTest();

        Assert.areEqual(1, ruleCases().size(), 'Flagged: one Case');
    }

    @IsTest
    static void flaggedWithNullTemperatureIsSkippedAndOthersStillOpen() {
        settings();
        devices(new List<String>{ 'PatientExternalESP32', 'Test9' });

        Test.startTest();
        insert new List<Patient_Vitals__c>{ reading('PatientExternalESP32', null, true), hot('Test9') };
        Test.stopTest();

        List<Case> cases = [SELECT Asset.SerialNumber FROM Case WHERE Origin = :ORIGIN];
        Assert.areEqual(1, cases.size(), 'Only the reading with a temperature');
        Assert.areEqual('Test9', cases[0].Asset.SerialNumber, 'For the other device');
    }

    @IsTest
    static void noAssetMeansNoCaseAndTheVitalsStillSave() {
        settings();

        Test.startTest();
        insert hot('NoSuchBoard');
        Test.stopTest();

        Assert.areEqual(1, [SELECT COUNT() FROM Patient_Vitals__c WHERE Device__c = 'NoSuchBoard'], 'The reading saved');
        Assert.areEqual(0, ruleCases().size(), 'Nothing to link a Case to');
    }

    @IsTest
    static void anAssetWhoseThingIsAnotherBoardIsNotMatched() {
        settings();
        // Its serial number was edited after it was provisioned as CompanyInternalESP32.
        Asset renamed = device('CompanyInternalESP32');
        renamed.SerialNumber = 'PatientExternalESP32';
        TriggerHandler.bypass('AssetTriggerHandler');
        update renamed;
        TriggerHandler.clearBypass('AssetTriggerHandler');

        Test.startTest();
        insert hot('PatientExternalESP32');
        Test.stopTest();

        Assert.areEqual(0, ruleCases().size(), 'Matched as Device Commands are: serial number and Thing name');
    }

    @IsTest
    static void missingQueueFallsBackToTheDefaultOwner() {
        settings().Room_Temp_Case_Queue__c = 'NoSuchQueue';
        device('PatientExternalESP32');

        Test.startTest();
        insert hot('PatientExternalESP32');
        Test.stopTest();

        List<Case> cases = ruleCases();
        Assert.areEqual(1, cases.size(), 'The Case is still opened');
        Assert.areEqual(UserInfo.getUserId(), cases[0].OwnerId, 'Owned by whoever inserted the reading');
    }

    @IsTest
    static void aQueueThatDoesNotAcceptCasesFallsBackToTheDefaultOwner() {
        settings().Room_Temp_Case_Queue__c = NO_CASE_QUEUE;
        device('PatientExternalESP32');

        Test.startTest();
        insert hot('PatientExternalESP32');
        Test.stopTest();

        List<Case> cases = ruleCases();
        Assert.areEqual(1, cases.size(), 'The Case is still opened');
        Assert.areEqual(UserInfo.getUserId(), cases[0].OwnerId, 'Owned by whoever inserted the reading');
    }

    @IsTest
    static void aBlankSettingSkipsTheRuleButTheVitalsSave() {
        settings().Room_Temp_Case_Origin__c = '';
        device('PatientExternalESP32');

        Test.startTest();
        Database.SaveResult result = Database.insert(hot('PatientExternalESP32'), false);
        Test.stopTest();

        Assert.isTrue(result.isSuccess(), 'The reading saved');
        Assert.areEqual(0, [SELECT COUNT() FROM Case], 'No Case');
    }

    @IsTest
    static void worksAsTheIntegrationUser() {
        settings();
        Asset monitored = device('PatientExternalESP32');
        User integration;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            String who = 'room-temp-' + EncodingUtil.convertToHex(Crypto.generateAesKey(128)).left(8);
            integration = new User(
                Username          = who + '@' + UserInfo.getOrganizationId() + '.example.com',
                Email             = who + '@example.com',
                LastName          = who,
                Alias             = 'roomtmp',
                ProfileId         = [SELECT Id FROM Profile WHERE Name = 'Minimum Access - Salesforce'].Id,
                TimeZoneSidKey    = 'GMT',
                LocaleSidKey      = 'en_US',
                LanguageLocaleKey = 'en_US',
                EmailEncodingKey  = 'UTF-8'
            );
            insert integration;
            insert new PermissionSetAssignment(
                AssigneeId      = integration.Id,
                PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'Device_Integration'].Id
            );
        }

        System.runAs(integration) {
            Test.startTest();
            insert hot('PatientExternalESP32');
            Test.stopTest();
        }

        List<Case> cases = ruleCases();
        Assert.areEqual(1, cases.size(), 'The Case is opened for the integration user');
        Assert.areEqual(queueId(QUEUE), cases[0].OwnerId, 'Owned by the queue');
        Assert.areEqual(monitored.Id, cases[0].AssetId, 'Linked to the device');
        Assert.areEqual(0, commands(), 'No command: the patient monitor\'s motor follows its own reading');
    }

    @IsTest
    static void bulk200DevicesUseConstantQueriesAndDml() {
        settings();
        List<String> names = new List<String>();
        for (Integer i = 0; i < 201; i++) {
            names.add('Bulk-' + i);
        }
        devices(names);
        List<Patient_Vitals__c> two00 = new List<Patient_Vitals__c>();
        for (Integer i = 1; i < 201; i++) {
            two00.add(hot(names[i]));
        }
        Test.startTest();
        Integer queries = Limits.getQueries();
        Integer dml = Limits.getDmlStatements();
        insert hot(names[0]);
        Integer oneQueries = Limits.getQueries() - queries;
        Integer oneDml = Limits.getDmlStatements() - dml;

        queries = Limits.getQueries();
        dml = Limits.getDmlStatements();
        insert two00;
        Integer manyQueries = Limits.getQueries() - queries;
        Integer manyDml = Limits.getDmlStatements() - dml;
        Test.stopTest();

        Assert.areEqual(oneQueries, manyQueries, 'The same queries for 1 device and for 200');
        Assert.areEqual(oneDml, manyDml, 'The same DML statements for 1 device and for 200');
        Assert.areEqual(201, ruleCases().size(), 'A Case for every device');
        Assert.areEqual(0, commands(), 'And no command');
    }
}
