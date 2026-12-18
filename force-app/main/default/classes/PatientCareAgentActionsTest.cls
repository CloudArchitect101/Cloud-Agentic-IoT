@IsTest
private class PatientCareAgentActionsTest {

    // Test-only queues, so no test depends on the org's Care_Team_Queue or
    // moves the real indicator: no Device_Queue_Binding names them.
    private static final String QUEUE = 'AgentEscalationTestQueue';
    private static final String NO_CASE_QUEUE = 'AgentEscalationNoCaseQueue';

    @TestSetup
    static void queues() {
        // Group and QueueSobject are setup objects: mixed DML forces runAs.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Group caseQueue = new Group(Name = 'Agent Escalation Test Queue', DeveloperName = QUEUE, Type = 'Queue');
            Group noCases = new Group(Name = 'Agent Escalation No Case Queue', DeveloperName = NO_CASE_QUEUE, Type = 'Queue');
            insert new List<Group>{ caseQueue, noCases };
            insert new QueueSobject(QueueId = caseQueue.Id, SobjectType = 'Case');
        }
    }

    /** Every test starts here: the static override does not survive @TestSetup. */
    private static Device_Platform_Setting__mdt settings() {
        Device_Platform_Setting__mdt settings = DeviceTestSettings.use();
        settings.Escalation_Case_Queue__c = QUEUE;
        Test.setMock(HttpCalloutMock.class, new DeviceApiMock());
        return settings;
    }

    private static Id queueId(String developerName) {
        return [SELECT Id FROM Group WHERE Type = 'Queue' AND DeveloperName = :developerName].Id;
    }

    private static PatientCareAgentActions.EscalationRequest req(String device, String reason, String sev) {
        PatientCareAgentActions.EscalationRequest r = new PatientCareAgentActions.EscalationRequest();
        r.deviceId = device; r.reason = reason; r.severity = sev;
        return r;
    }

    @IsTest
    static void createsCaseAndReturnsCaseNumber() {
        settings();
        Test.startTest();
        List<PatientCareAgentActions.EscalationResult> results =
            PatientCareAgentActions.escalate(new List<PatientCareAgentActions.EscalationRequest>{
                req('ESP32-01', 'Temperature above threshold for 15 minutes', 'HIGH')
            });
        Test.stopTest();

        Assert.isTrue(results[0].success, 'Escalation should succeed');
        Assert.isNotNull(results[0].caseNumber, 'CaseNumber must be read back after insert');

        Case c = [SELECT Priority, Origin, Description FROM Case LIMIT 1];
        Assert.areEqual('High', c.Priority, 'HIGH severity maps to High priority');
        Assert.areEqual('Agentforce', c.Origin, 'Origin identifies agent-created cases for audit');
    }

    @IsTest
    static void rejectsIncompleteRequestWithoutFailingTheBatch() {
        settings();
        Test.startTest();
        List<PatientCareAgentActions.EscalationResult> results =
            PatientCareAgentActions.escalate(new List<PatientCareAgentActions.EscalationRequest>{
                req(null, 'missing device', 'HIGH'),
                req('ESP32-02', 'valid request', 'LOW')
            });
        Test.stopTest();

        Assert.isFalse(results[0].success, 'Invalid row is rejected');
        Assert.isTrue(results[1].success, 'A bad row must not fail its neighbours');
        Assert.areEqual(1, [SELECT COUNT() FROM Case], 'Only the valid row creates a Case');
    }

    @IsTest
    static void severityDefaultsToMediumWhenAbsentOrUnknown() {
        settings();
        Test.startTest();
        PatientCareAgentActions.escalate(new List<PatientCareAgentActions.EscalationRequest>{
            req('ESP32-03', 'no severity given', null),
            req('ESP32-04', 'nonsense severity', 'BANANA')
        });
        Test.stopTest();

        for (Case c : [SELECT Priority FROM Case]) {
            Assert.areEqual('Medium', c.Priority, 'Unrecognised severity falls back to Medium');
        }
    }

    @IsTest
    static void bulkInvocationStaysWithinLimits() {
        settings();
        List<PatientCareAgentActions.EscalationRequest> many =
            new List<PatientCareAgentActions.EscalationRequest>();
        for (Integer i = 0; i < 200; i++) {
            many.add(req('ESP32-' + i, 'Bulk escalation ' + i, 'MEDIUM'));
        }

        Test.startTest();
        List<PatientCareAgentActions.EscalationResult> results = PatientCareAgentActions.escalate(many);
        Assert.isTrue(Limits.getDmlStatements() < Limits.getLimitDmlStatements(),
            'Bulk invocation must not approach the DML limit');
        Test.stopTest();

        Assert.areEqual(200, results.size(), 'Every request gets a result');
        Assert.areEqual(200, [SELECT COUNT() FROM Case], 'All 200 cases created');
    }

    @IsTest
    static void theCaseGoesToTheConfiguredQueue() {
        settings();
        Test.startTest();
        List<PatientCareAgentActions.EscalationResult> results =
            PatientCareAgentActions.escalate(new List<PatientCareAgentActions.EscalationRequest>{
                req('ESP32-05', 'SpO2 below threshold', 'HIGH')
            });
        Test.stopTest();

        Assert.isTrue(results[0].success, 'Escalation should succeed');
        Case c = [SELECT OwnerId, CaseNumber FROM Case LIMIT 1];
        Assert.areEqual(queueId(QUEUE), c.OwnerId, 'The care team queue owns the Case, so the indicator counts it');
        Assert.areEqual(c.CaseNumber, results[0].caseNumber, 'The agent reports the Case number');
        Assert.isTrue(results[0].message.contains('queue'), results[0].message);
    }

    @IsTest
    static void bulkEscalationsAllGoToTheQueueWithOneLookup() {
        settings();
        List<PatientCareAgentActions.EscalationRequest> many =
            new List<PatientCareAgentActions.EscalationRequest>();
        for (Integer i = 0; i < 50; i++) {
            many.add(req('ESP32-Q' + i, 'Bulk escalation ' + i, 'LOW'));
        }

        Test.startTest();
        PatientCareAgentActions.escalate(many);
        Integer queries = Limits.getQueries();
        Test.stopTest();

        Assert.areEqual(50, [SELECT COUNT() FROM Case WHERE OwnerId = :queueId(QUEUE)], 'Every Case is owned by the queue');
        Assert.isTrue(queries <= 5, 'The queue is looked up once, not per Case: ' + queries + ' queries');
    }

    @IsTest
    static void aMissingQueueLeavesTheCaseWithTheRunningUser() {
        settings().Escalation_Case_Queue__c = 'No_Such_Queue';
        Test.startTest();
        List<PatientCareAgentActions.EscalationResult> results =
            PatientCareAgentActions.escalate(new List<PatientCareAgentActions.EscalationRequest>{
                req('ESP32-06', 'Heart rate above threshold', 'MEDIUM')
            });
        Test.stopTest();

        Assert.isTrue(results[0].success, 'A setup mistake must not lose the escalation');
        Assert.isNotNull(results[0].caseNumber, 'Still reports the Case number');
        Assert.areEqual(UserInfo.getUserId(), [SELECT OwnerId FROM Case LIMIT 1].OwnerId, 'Default owner');
    }

    @IsTest
    static void aQueueThatDoesNotAcceptCasesIsNotUsed() {
        settings().Escalation_Case_Queue__c = NO_CASE_QUEUE;
        Test.startTest();
        List<PatientCareAgentActions.EscalationResult> results =
            PatientCareAgentActions.escalate(new List<PatientCareAgentActions.EscalationRequest>{
                req('ESP32-07', 'Temperature above threshold', 'HIGH')
            });
        Test.stopTest();

        Assert.isTrue(results[0].success, 'The Case is still created');
        Assert.areEqual(UserInfo.getUserId(), [SELECT OwnerId FROM Case LIMIT 1].OwnerId,
            'A queue without Case support cannot own one');
    }

    private static Asset device(String serial) {
        Account owner = TestAccounts.patient('Escalation Patient ' + serial);
        insert owner;
        Asset a = new Asset(Name = 'Monitor ' + serial, SerialNumber = serial, AccountId = owner.Id, Status = 'Installed');
        // The Asset trigger would provision the device in AWS.
        TriggerHandler.bypass('AssetTriggerHandler');
        insert a;
        TriggerHandler.clearBypass('AssetTriggerHandler');
        return a;
    }

    @IsTest
    static void theCaseIsLinkedToTheDevicesAsset() {
        settings();
        Asset monitored = device('PatientExternalESP32');
        Test.startTest();
        List<PatientCareAgentActions.EscalationResult> results =
            PatientCareAgentActions.escalate(new List<PatientCareAgentActions.EscalationRequest>{
                req('PatientExternalESP32', 'Room at 30 C', 'MEDIUM')
            });
        Test.stopTest();

        Assert.isTrue(results[0].success, results[0].message);
        Assert.areEqual(monitored.Id, [SELECT AssetId FROM Case LIMIT 1].AssetId,
            'An agent escalation is the device\'s own Case');
    }

    @IsTest
    static void anUnknownOrDuplicatedSerialLeavesTheCaseUnlinked() {
        settings();
        device('Twin');
        device('Twin');
        Test.startTest();
        List<PatientCareAgentActions.EscalationResult> results =
            PatientCareAgentActions.escalate(new List<PatientCareAgentActions.EscalationRequest>{
                req('Twin', 'Room at 30 C', 'MEDIUM'), req('Nobody', 'Room at 30 C', 'MEDIUM')
            });
        Test.stopTest();

        Assert.isTrue(results[0].success && results[1].success, 'Both Cases are still created');
        for (Case c : [SELECT AssetId FROM Case]) {
            Assert.isNull(c.AssetId, 'Never tied to the wrong device');
        }
    }

    // Idempotency (issue #174): the same escalation sent again, by a retry,
    // a user confirming twice or a looping model, must change nothing.

    private static List<PatientCareAgentActions.EscalationResult> escalateOne(String device, String reason, String sev) {
        return PatientCareAgentActions.escalate(new List<PatientCareAgentActions.EscalationRequest>{
            req(device, reason, sev)
        });
    }

    @IsTest
    static void aRepeatedEscalationChangesNothing() {
        settings();
        device('PatientExternalESP32');
        PatientCareAgentActions.EscalationResult first =
            escalateOne('PatientExternalESP32', 'Temperature at 41 C', 'HIGH')[0];
        Case before = [SELECT Id, CaseNumber, Priority, Description, OwnerId, SystemModstamp FROM Case];

        Test.startTest();
        PatientCareAgentActions.EscalationResult again =
            escalateOne('PatientExternalESP32', 'Temperature at 41 C', 'HIGH')[0];
        Test.stopTest();

        Assert.isTrue(first.success && first.alreadyOpen == false, first.message);
        Assert.areEqual(1, [SELECT COUNT() FROM CaseComment], 'The first escalation leaves its receipt');
        Assert.isTrue(again.success, again.message);
        Assert.isTrue(again.alreadyOpen, 'The repeat is answered from the open Case');
        Assert.areEqual(first.caseNumber, again.caseNumber, 'The agent reports the same Case number');
        Assert.isTrue(again.message.contains('already open'), again.message);
        Assert.areEqual(1, [SELECT COUNT() FROM Case], 'The repeat opens no second Case');
        Case after = [SELECT Id, CaseNumber, Priority, Description, OwnerId, SystemModstamp FROM Case];
        Assert.areEqual(before, after, 'The repeat does not touch the open Case either');
    }

    @IsTest
    static void aRetryWithOnlyCaseOrSpacingChangedIsTheSameIntent() {
        settings();
        device('PatientExternalESP32');
        escalateOne('PatientExternalESP32', 'Temperature at 41 C', 'HIGH');

        Test.startTest();
        PatientCareAgentActions.EscalationResult again =
            escalateOne(' PatientExternalESP32 ', '  temperature   at 41 c ', 'high')[0];
        Test.stopTest();

        Assert.isTrue(again.alreadyOpen && again.updated == false, again.message);
        Assert.areEqual(1, [SELECT COUNT() FROM CaseComment], 'Still one receipt');
    }

    @IsTest
    static void aChangedReasonOrSeverityIsANewIntentAddedToTheOpenCase() {
        settings();
        device('PatientExternalESP32');
        escalateOne('PatientExternalESP32', 'Temperature at 41 C', 'MEDIUM');

        Test.startTest();
        PatientCareAgentActions.EscalationResult changed =
            escalateOne('PatientExternalESP32', 'Still rising, 42 C', 'HIGH')[0];
        PatientCareAgentActions.EscalationResult changedAgain =
            escalateOne('PatientExternalESP32', 'Still rising, 42 C', 'HIGH')[0];
        Test.stopTest();

        Assert.isTrue(changed.alreadyOpen && changed.updated, changed.message);
        Assert.isTrue(changed.message.contains('raised to High'), changed.message);
        Assert.isTrue(changedAgain.alreadyOpen && changedAgain.updated == false,
            'A retry of the changed escalation changes nothing either: ' + changedAgain.message);
        Assert.areEqual(1, [SELECT COUNT() FROM Case], 'Still one Case per device');
        Assert.areEqual('High', [SELECT Priority FROM Case].Priority, 'The higher severity raises the open Case');
        List<CaseComment> receipts = [SELECT CommentBody FROM CaseComment ORDER BY CreatedDate, Id];
        Assert.areEqual(2, receipts.size(), 'One receipt per confirmed intent');
        Assert.isTrue(receipts[1].CommentBody.contains('Still rising, 42 C'), receipts[1].CommentBody);
    }

    @IsTest
    static void aLowerSeverityNeverLowersTheOpenCase() {
        settings();
        device('PatientExternalESP32');
        escalateOne('PatientExternalESP32', 'Temperature at 41 C', 'HIGH');

        Test.startTest();
        PatientCareAgentActions.EscalationResult lower =
            escalateOne('PatientExternalESP32', 'Cooling down, 38 C', 'LOW')[0];
        Test.stopTest();

        Assert.isTrue(lower.updated, lower.message);
        Assert.areEqual('High', [SELECT Priority FROM Case].Priority, 'Only the nurse lowers a priority');
    }

    @IsTest
    static void anEscalationFromBeforeReceiptsIsMatchedOnItsOwnFields() {
        settings();
        Asset monitored = device('PatientExternalESP32');
        insert new Case(Subject = 'Device escalation: PatientExternalESP32', Description = 'Temperature at 41 C',
            Priority = 'High', Origin = 'Agentforce', AssetId = monitored.Id);

        Test.startTest();
        PatientCareAgentActions.EscalationResult again =
            escalateOne('PatientExternalESP32', 'Temperature at 41 C', 'HIGH')[0];
        Test.stopTest();

        Assert.isTrue(again.alreadyOpen && again.updated == false, again.message);
        Assert.areEqual(0, [SELECT COUNT() FROM CaseComment], 'Nothing added');
    }

    @IsTest
    static void aRepeatInsideOneBatchOpensOneCase() {
        settings();
        device('PatientExternalESP32');

        Test.startTest();
        List<PatientCareAgentActions.EscalationResult> results =
            PatientCareAgentActions.escalate(new List<PatientCareAgentActions.EscalationRequest>{
                req('PatientExternalESP32', 'Temperature at 41 C', 'HIGH'),
                req('PatientExternalESP32', 'Temperature at 41 C', 'HIGH'),
                req('OtherDevice', 'Temperature at 41 C', 'HIGH')
            });
        Test.stopTest();

        Assert.areEqual(2, [SELECT COUNT() FROM Case], 'One Case per device in the batch');
        Assert.isFalse(results[0].alreadyOpen, results[0].message);
        Assert.isTrue(results[1].success && results[1].alreadyOpen && results[1].updated == false, results[1].message);
        Assert.areEqual(results[0].caseNumber, results[1].caseNumber, 'Both point to the one Case');
        Assert.isFalse(results[2].alreadyOpen, 'Another device gets its own Case');
    }

    @IsTest
    static void changedDetailsInsideOneBatchGoOnTheOneNewCase() {
        settings();
        device('PatientExternalESP32');

        Test.startTest();
        List<PatientCareAgentActions.EscalationResult> results =
            PatientCareAgentActions.escalate(new List<PatientCareAgentActions.EscalationRequest>{
                req('PatientExternalESP32', 'Temperature at 41 C', 'MEDIUM'),
                req('PatientExternalESP32', 'Now 43 C', 'HIGH')
            });
        Test.stopTest();

        Assert.areEqual(1, [SELECT COUNT() FROM Case], 'One Case');
        Assert.isTrue(results[1].alreadyOpen && results[1].updated, results[1].message);
        Assert.areEqual(results[0].caseNumber, results[1].caseNumber, 'Same Case');
        Assert.areEqual(2, [SELECT COUNT() FROM CaseComment], 'Both confirmed details are on it');
        Assert.areEqual('High', [SELECT Priority FROM Case].Priority, 'Raised by the second');
    }

    @IsTest
    static void aDeviceWithNoAssetIsKeyedByItsSerialNumber() {
        settings();
        escalateOne('Nobody', 'Temperature at 41 C', 'HIGH');

        Test.startTest();
        PatientCareAgentActions.EscalationResult again = escalateOne('Nobody', 'Temperature at 41 C', 'HIGH')[0];
        Test.stopTest();

        Assert.isTrue(again.alreadyOpen, 'An unlinked escalation is a receipt too');
        Assert.areEqual(1, [SELECT COUNT() FROM Case], 'No second Case');
    }

    @IsTest
    static void aClosedEscalationLetsTheNextOneThrough() {
        settings();
        device('PatientExternalESP32');
        escalateOne('PatientExternalESP32', 'Temperature at 41 C', 'HIGH');
        update new Case(Id = [SELECT Id FROM Case].Id, Status = 'Closed');

        Test.startTest();
        PatientCareAgentActions.EscalationResult next =
            escalateOne('PatientExternalESP32', 'Temperature at 41 C again', 'HIGH')[0];
        Test.stopTest();

        Assert.isTrue(next.success && next.alreadyOpen == false, next.message);
        Assert.areEqual(2, [SELECT COUNT() FROM Case], 'A new episode after the nurse closed the last one');
    }

    @IsTest
    static void anOpenCaseFromAnotherOriginDoesNotBlockTheEscalation() {
        settings();
        Asset monitored = device('PatientExternalESP32');
        insert new Case(Subject = 'Temperature alert', Origin = 'Room Temperature Rule', AssetId = monitored.Id);

        Test.startTest();
        PatientCareAgentActions.EscalationResult res =
            escalateOne('PatientExternalESP32', 'Temperature at 41 C', 'HIGH')[0];
        Test.stopTest();

        Assert.isFalse(res.alreadyOpen, 'Only an open agent escalation is the same intent');
        Assert.areEqual(2, [SELECT COUNT() FROM Case], 'The escalation is still created');
    }
}
