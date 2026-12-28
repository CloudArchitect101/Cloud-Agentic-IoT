/*
 * DeviceHistoryAgentActionTest.cls
 *
 * Get Device History over a fake Data Cloud: the numbers a week of history
 * adds up to, the last 24 hours, the newest reading, the device's alert
 * temperature now (also right after the fleet's level moved), and a plain message
 * instead of a guess when the device is unknown, the serial number is not
 * one, or Data Cloud cannot answer. No query is sent before the Asset is
 * found with the user's own access.
 */
@IsTest
private class DeviceHistoryAgentActionTest {

    private static final Datetime NOW = Datetime.newInstanceGmt(2026, 11, 27, 18, 0, 0);

    /** The key the newest-level query is answered under: it reads the raw readings too. */
    private static final String LEVEL = 'newest alert level';

    /** Answers each source's query from a list, or fails for some of them. */
    private class FakeQuerier implements DataCloudValueController.Querier {
        Map<String, List<Map<String, Object>>> answers = new Map<String, List<Map<String, Object>>>();
        Set<String> failFor = new Set<String>();
        List<String> asked = new List<String>();

        public List<Map<String, Object>> query(String sql) {
            asked.add(sql);
            if (sql.contains('alert_temperature_c__c IS NOT NULL')) {
                if (failFor.contains(LEVEL)) {
                    throw new CalloutException('Data Cloud is not set up in this org');
                }
                return answers.containsKey(LEVEL) ? answers.get(LEVEL) : new List<Map<String, Object>>();
            }
            for (String source : new List<String>{
                    DeviceHistoryAgentAction.DAILY, DeviceHistoryAgentAction.RAW, DeviceHistoryAgentAction.SILENCE }) {
                if (sql.contains(' FROM ' + source + ' ')) {
                    if (failFor.contains(source)) {
                        throw new CalloutException('Data Cloud is not set up in this org');
                    }
                    return answers.containsKey(source) ? answers.get(source) : new List<Map<String, Object>>();
                }
            }
            return new List<Map<String, Object>>();
        }
    }

    private static String username(String who) {
        return who + '@' + UserInfo.getOrganizationId() + '.example.com';
    }

    @TestSetup
    static void users() {
        User member = new User(
            Username = username('history-reader'), Email = 'history-reader@example.com', LastName = 'history-reader',
            Alias = 'histread', ProfileId = UserInfo.getProfileId(), TimeZoneSidKey = UserInfo.getTimeZone().getID(),
            LocaleSidKey = UserInfo.getLocale(), LanguageLocaleKey = UserInfo.getLanguage(), EmailEncodingKey = 'UTF-8');
        insert member;
        insert new PermissionSetAssignment(
            AssigneeId = member.Id,
            PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'Patient_Care_Agent'].Id);
    }

    private static void device(String serialNumber) {
        Account patient = TestAccounts.patient('History Patient');
        insert patient;
        // The Asset trigger would provision the device in AWS.
        TriggerHandler.bypass('AssetTriggerHandler');
        insert new Asset(Name = 'Monitor ' + serialNumber, SerialNumber = serialNumber, AccountId = patient.Id, Status = 'Installed');
        TriggerHandler.clearBypass('AssetTriggerHandler');
    }

    private static FakeQuerier weekOfHistory() {
        FakeQuerier fake = new FakeQuerier();
        fake.answers.put(DeviceHistoryAgentAction.DAILY, new List<Map<String, Object>>{
            new Map<String, Object>{ 'reading_day__c' => '2026-11-27T00:00:00.000Z', 'readings_out_of_range__c' => 20,
                'minutes_out_of_range__c' => 10.0, 'max_temperature_c__c' => 31.2 },
            // Upper case and a Datetime on purpose: still read.
            new Map<String, Object>{ 'READING_DAY__C' => Datetime.newInstanceGmt(2026, 11, 25), 'readings_out_of_range__c' => 70,
                'minutes_out_of_range__c' => 35.0, 'max_temperature_c__c' => 33.04 }
        });
        fake.answers.put(DeviceHistoryAgentAction.RAW, new List<Map<String, Object>>{
            new Map<String, Object>{ 'readings__c' => 2880, 'readings_out_of_range__c' => 20,
                'max_temperature_c__c' => 31.2, 'alert_temperature_c__c' => 30.0, 'min_alert_temperature_c__c' => 30.0,
                'last_reading_ts__c' => '2026-11-27 17:30:00' }
        });
        fake.answers.put(DeviceHistoryAgentAction.SILENCE, new List<Map<String, Object>>{
            new Map<String, Object>{ 'last_reading_ts__c' => '2026-11-27T17:00:00.000Z' }
        });
        return fake;
    }

    private static DeviceHistoryAgentAction.HistoryResult one(String deviceId, Integer days, FakeQuerier fake) {
        DeviceHistoryAgentAction.querier = fake;
        DeviceHistoryAgentAction.now = NOW;
        DeviceHistoryAgentAction.HistoryRequest req = new DeviceHistoryAgentAction.HistoryRequest();
        req.deviceId = deviceId;
        req.days = days;
        List<DeviceHistoryAgentAction.HistoryResult> results;
        User reader = [SELECT Id FROM User WHERE Username = :username('history-reader')];
        System.runAs(reader) {
            Test.startTest();
            results = DeviceHistoryAgentAction.getHistory(new List<DeviceHistoryAgentAction.HistoryRequest>{ req });
            Test.stopTest();
        }
        Assert.areEqual(1, results.size(), 'one result per request');
        return results[0];
    }

    @IsTest
    static void aWeekAddsUpFromTheInsightsAndTheRawReadings() {
        device('PatientExternalESP32');
        FakeQuerier fake = weekOfHistory();

        DeviceHistoryAgentAction.HistoryResult res = one('PatientExternalESP32', null, fake);

        Assert.isTrue(res.success, res.message);
        Assert.areEqual(3, fake.asked.size(), 'three queries, one per source: one level all day needs no fourth');
        Assert.areEqual(7, res.days, '7 days when the agent does not say');
        Assert.areEqual(2, res.daysWithAlerts);
        Assert.areEqual(45, res.minutesAtOrAbove.intValue());
        Assert.areEqual(33.04, res.highestTemperature);
        Assert.areEqual(2880, res.last24hReadings);
        Assert.areEqual(10, res.last24hMinutesAtOrAbove.intValue(), '20 readings at one every 30 seconds');
        Assert.areEqual(31.2, res.last24hHighest);
        Assert.areEqual(Datetime.newInstanceGmt(2026, 11, 27, 17, 30, 0), res.lastReadingAt, 'the fresher of the two sources');
        Assert.areEqual(30, res.lastReadingAgeMinutes);
        Assert.areEqual(30.0, res.thresholdCelsius);
        Assert.areEqual('2026-11-27: about 10 minutes at or above its alert temperature (20 readings), highest of them 31.2 C\n'
            + '2026-11-25: about 35 minutes at or above its alert temperature (70 readings), highest of them 33.0 C', res.dailyLines);
        Assert.areEqual('PatientExternalESP32 alert temperature: 30.0 C. '
            + 'Last 7 days: at or above its alert temperature on 2 days (2026-11-27, 2026-11-25), about 45 minutes in all, the highest of those at-or-above readings 33.0 C (not the highest reading of the period). '
            + 'Last 24 hours (a rolling window since 2026-11-26 18:00 UTC, not only today): 2880 readings, about 10 minutes at or above 30.0 C, '
            + 'highest reading of any kind 31.2 C (a reading below the alert temperature it had then is not an alert). '
            + 'Newest reading in Data Cloud: 2026-11-27 17:30 UTC (30 minutes ago).', res.summary);
        Assert.areEqual(DeviceHistoryAgentAction.NOTICE, res.notice);
    }

    @IsTest
    static void theSqlNamesOnlyTheDeviceAndStartTimesApexWrote() {
        device('PatientExternalESP32');
        FakeQuerier fake = weekOfHistory();

        one('PatientExternalESP32', 3, fake);

        String daily = fake.asked[0];
        Assert.isTrue(daily.contains(' FROM Room_Out_Of_Range_Daily__cio '), daily);
        Assert.isTrue(daily.contains('device_id__c = \'PatientExternalESP32\''), daily);
        Assert.isTrue(daily.contains('reading_day__c >= TIMESTAMP \'2026-11-25 00:00:00\''), '3 days counting today: ' + daily);
        String raw = fake.asked[1];
        Assert.isTrue(raw.contains(' FROM Room_Readings__dlm '), raw);
        Assert.isTrue(raw.contains('temperature_c__c >= alert_temperature_c__c THEN 1'), raw);
        Assert.isTrue(raw.contains('MIN(alert_temperature_c__c)'), 'tells whether the level moved: ' + raw);
        Assert.isTrue(raw.contains('reading_ts__c >= TIMESTAMP \'2026-11-26 18:00:00\''), '24 hours back: ' + raw);
        Assert.isTrue(fake.asked[2].contains(' FROM Room_Device_Silence__cio '), fake.asked[2]);
        for (String sql : fake.asked) {
            Assert.isFalse(sql.contains(';'), 'one statement only: ' + sql);
        }
    }

    @IsTest
    static void aQuietWeekSaysSo() {
        device('PatientExternalESP32');
        FakeQuerier fake = new FakeQuerier();
        fake.answers.put(DeviceHistoryAgentAction.SILENCE, new List<Map<String, Object>>{
            new Map<String, Object>{ 'last_reading_ts__c' => '2026-11-25T18:00:00.000Z' }
        });

        DeviceHistoryAgentAction.HistoryResult res = one('PatientExternalESP32', 7, fake);

        Assert.isTrue(res.success, res.message);
        Assert.areEqual(0, res.daysWithAlerts);
        Assert.areEqual(2880, res.lastReadingAgeMinutes, 'two days quiet');
        Assert.areEqual(4, fake.asked.size(), 'no reading of the last day carries a level, so the period is asked');
        Assert.isTrue(fake.asked[3].contains('reading_ts__c >= TIMESTAMP \'2026-11-21 00:00:00\''), fake.asked[3]);
        Assert.isTrue(fake.asked[3].contains('ORDER BY reading_ts__c DESC LIMIT 1'), fake.asked[3]);
        Assert.areEqual(40.0, res.thresholdCelsius, 'the default, as a number only');
        Assert.areEqual('PatientExternalESP32: no reading in Data Cloud carries its alert temperature, so it cannot be named here. '
            + 'Last 7 days: no reading at or above its alert temperature. No readings in the last 24 hours. '
            + 'Newest reading in Data Cloud: 2026-11-25 18:00 UTC (about 2 days ago).', res.summary);
        Assert.isFalse(res.summary.contains('40'), 'never names a level no reading carries: ' + res.summary);
    }

    // Dec 2: the fleet's level went from 40 C down to 22 C during the day.
    // The summary said "about 14 minutes at or above 40.0 C, highest 32.3 C":
    // the minutes were counted against 22 C, the label was the day's highest
    // level. It names today's level and says it moved.
    @IsTest
    static void aLevelThatMovedTodayIsNamedAsItIsNowAndSaidToHaveMoved() {
        device('PatientExternalESP32');
        FakeQuerier fake = weekOfHistory();
        fake.answers.put(DeviceHistoryAgentAction.DAILY, new List<Map<String, Object>>{
            new Map<String, Object>{ 'reading_day__c' => '2026-11-27T00:00:00.000Z', 'readings_out_of_range__c' => 8,
                'minutes_out_of_range__c' => 4.0, 'max_temperature_c__c' => 23.1 }
        });
        fake.answers.put(DeviceHistoryAgentAction.RAW, new List<Map<String, Object>>{
            new Map<String, Object>{ 'readings__c' => 118, 'readings_out_of_range__c' => 28,
                'max_temperature_c__c' => 32.3, 'alert_temperature_c__c' => 40.0, 'min_alert_temperature_c__c' => 22.0,
                'last_reading_ts__c' => '2026-11-27 17:30:00' }
        });
        fake.answers.put(LEVEL, new List<Map<String, Object>>{
            new Map<String, Object>{ 'alert_temperature_c__c' => 22.0, 'reading_ts__c' => '2026-11-27 17:30:00' }
        });

        DeviceHistoryAgentAction.HistoryResult res = one('PatientExternalESP32', 7, fake);

        Assert.isTrue(res.success, res.message);
        Assert.areEqual(4, fake.asked.size(), 'two levels in the last day: the newest reading says which is now');
        Assert.areEqual(22.0, res.thresholdCelsius, 'the level now, not the day\'s highest');
        Assert.areEqual('PatientExternalESP32 alert temperature: 22.0 C now; it was 40.0 C earlier in the last 24 hours. '
            + 'Each reading is counted against the level it had when it was taken. '
            + 'Last 7 days: at or above its alert temperature on 1 day (2026-11-27), about 4 minutes in all, the highest of those at-or-above readings 23.1 C (not the highest reading of the period). '
            + 'Last 24 hours (a rolling window since 2026-11-26 18:00 UTC, not only today): 118 readings, about 14 minutes at or above the alert temperature each reading had (40.0 C or 22.0 C), '
            + 'highest reading of any kind 32.3 C (a reading below the alert temperature it had then is not an alert). '
            + 'Newest reading in Data Cloud: 2026-11-27 17:30 UTC (30 minutes ago).', res.summary);
    }

    @IsTest
    static void aLevelRaisedTodayIsNamedAsItIsNow() {
        device('PatientExternalESP32');
        FakeQuerier fake = weekOfHistory();
        fake.answers.get(DeviceHistoryAgentAction.RAW)[0].put('min_alert_temperature_c__c', 30.0);
        fake.answers.get(DeviceHistoryAgentAction.RAW)[0].put('alert_temperature_c__c', 40.0);
        fake.answers.put(LEVEL, new List<Map<String, Object>>{
            new Map<String, Object>{ 'alert_temperature_c__c' => 40.0 }
        });

        DeviceHistoryAgentAction.HistoryResult res = one('PatientExternalESP32', 7, fake);

        Assert.areEqual(40.0, res.thresholdCelsius);
        Assert.isTrue(res.summary.startsWith('PatientExternalESP32 alert temperature: 40.0 C now; it was 30.0 C earlier'), res.summary);
    }

    @IsTest
    static void aLevelThatCannotBeReadIsNotGuessed() {
        device('PatientExternalESP32');
        FakeQuerier fake = weekOfHistory();
        fake.answers.get(DeviceHistoryAgentAction.RAW)[0].put('min_alert_temperature_c__c', 22.0);
        fake.failFor.add(LEVEL);

        DeviceHistoryAgentAction.HistoryResult res = one('PatientExternalESP32', 7, fake);

        Assert.isTrue(res.success, res.message);
        Assert.isTrue(res.message.contains('without its alert temperature'), res.message);
        Assert.isTrue(res.summary.contains('cannot be named here'), res.summary);
        Assert.isTrue(res.summary.contains('about 10 minutes at or above its alert temperature'), res.summary);
    }

    @IsTest
    static void onePartFailingLeavesTheOthersAndSaysWhichIsMissing() {
        device('PatientExternalESP32');
        FakeQuerier fake = weekOfHistory();
        fake.failFor.add(DeviceHistoryAgentAction.DAILY);

        DeviceHistoryAgentAction.HistoryResult res = one('PatientExternalESP32', 7, fake);

        Assert.isTrue(res.success, res.message);
        Assert.isTrue(res.message.contains('without its daily totals'), res.message);
        Assert.isFalse(res.summary.contains('last 7 days'), 'no claim about days it could not read: ' + res.summary);
        Assert.areEqual(2880, res.last24hReadings);
    }

    @IsTest
    static void dataCloudDownIsAFailureNotAnEmptyHistory() {
        device('PatientExternalESP32');
        FakeQuerier fake = weekOfHistory();
        fake.failFor.addAll(new List<String>{
            DeviceHistoryAgentAction.DAILY, DeviceHistoryAgentAction.RAW, DeviceHistoryAgentAction.SILENCE });

        DeviceHistoryAgentAction.HistoryResult res = one('PatientExternalESP32', 7, fake);

        Assert.isFalse(res.success);
        Assert.isTrue(res.message.contains('Data Cloud could not be queried'), res.message);
        Assert.isNull(res.summary, 'no summary to quote');
    }

    @IsTest
    static void anUnknownDeviceSendsNoQuery() {
        FakeQuerier fake = weekOfHistory();

        DeviceHistoryAgentAction.HistoryResult res = one('Test9', 7, fake);

        Assert.isFalse(res.success);
        Assert.areEqual('No device with serial number Test9 that you have access to.', res.message);
        Assert.areEqual(0, fake.asked.size(), 'Data Cloud is never asked about a device the user cannot see');
    }

    @IsTest
    static void somethingThatIsNotASerialNumberNeverReachesTheSql() {
        FakeQuerier fake = weekOfHistory();

        DeviceHistoryAgentAction.HistoryResult res = one('PatientExternalESP32\' OR 1=1 --', 7, fake);

        Assert.isFalse(res.success);
        Assert.isTrue(res.message.startsWith('That is not a device serial number'), res.message);
        Assert.isFalse(res.message.contains('OR 1=1'), 'the input is not echoed');
        Assert.areEqual(0, fake.asked.size());
    }

    @IsTest
    static void agesReadAsMinutesHoursOrDays() {
        Assert.areEqual('30 minutes ago', DeviceHistoryAgentAction.ago(30));
        Assert.areEqual('about 2 hours ago', DeviceHistoryAgentAction.ago(120));
        Assert.areEqual('about 6 days ago', DeviceHistoryAgentAction.ago(8478));
    }

    @IsTest
    static void daysAreKeptBetweenOneAndThirty() {
        Assert.areEqual(7, DeviceHistoryAgentAction.clampDays(null));
        Assert.areEqual(7, DeviceHistoryAgentAction.clampDays(0));
        Assert.areEqual(1, DeviceHistoryAgentAction.clampDays(1));
        Assert.areEqual(30, DeviceHistoryAgentAction.clampDays(365));
    }

    @IsTest
    static void timesAreReadInTheShapesDataCloudSends() {
        Datetime expected = Datetime.newInstanceGmt(2026, 11, 19, 20, 5, 0);
        Assert.areEqual(expected, DeviceHistoryAgentAction.toDatetime('2026-11-19T20:05:00.000Z'));
        Assert.areEqual(expected, DeviceHistoryAgentAction.toDatetime('2026-11-19 20:05:00'));
        Assert.areEqual(Datetime.newInstanceGmt(2026, 11, 19), DeviceHistoryAgentAction.toDatetime('2026-11-19'));
        Assert.isNull(DeviceHistoryAgentAction.toDatetime('not a time'));
        Assert.areEqual(31.5, DeviceHistoryAgentAction.toDecimal('31.5'));
        Assert.isNull(DeviceHistoryAgentAction.toDecimal('warm'));
    }

    @IsTest
    static void anEmptyRequestIsAnsweredPlainly() {
        DeviceHistoryAgentAction.querier = new FakeQuerier();
        List<DeviceHistoryAgentAction.HistoryResult> results = DeviceHistoryAgentAction.getHistory(
            new List<DeviceHistoryAgentAction.HistoryRequest>{ new DeviceHistoryAgentAction.HistoryRequest() });
        Assert.isFalse(results[0].success);
        Assert.areEqual('A device ID (the device serial number) is required.', results[0].message);
        Assert.areEqual(0, DeviceHistoryAgentAction.getHistory(null).size());
    }

    // Dec 3: asked when CompanyInternalESP32 last sent anything, the agent
    // read this action and said "no readings for 7 days" about an online
    // gauge. An internal device has no sensor: that is said plainly, and
    // Data Cloud is not asked.
    @IsTest
    static void anInternalDeviceHasNoHistoryAndCostsNoQuery() {
        // The Account lookup filter: an Internal Device belongs to a business account.
        Account ward = new Account(Name = 'Ward');
        insert ward;
        TriggerHandler.bypass('AssetTriggerHandler');
        insert new Asset(Name = 'Ticket gauge', SerialNumber = 'CompanyInternalESP32', AccountId = ward.Id, Status = 'Installed',
            RecordTypeId = DeviceRoles.internalRecordTypeId());
        TriggerHandler.clearBypass('AssetTriggerHandler');
        FakeQuerier fake = weekOfHistory();

        DeviceHistoryAgentAction.HistoryResult res = one('CompanyInternalESP32', 7, fake);

        Assert.isTrue(res.success, 'Not a failure: ' + res.message);
        Assert.areEqual(0, fake.asked.size(), 'No Data Cloud credits spent on a board with no sensor');
        Assert.isTrue(res.summary.contains('internal device with no sensor: it never sends temperature readings'), res.summary);
        Assert.isTrue(res.summary.contains('expected, not a fault'), res.summary);
        Assert.areEqual(DeviceHistoryAgentAction.INTERNAL_NOTICE, res.notice);
        Assert.isTrue(res.notice.contains('Get Latest Device Readings (Contact Summary)'), res.notice);
    }
}
