/*
 * PatientCareAgentActions.cls
 *
 * Custom Agent Actions an Agentforce agent can invoke. Each @InvocableMethod
 * is a tool the agent may call; the agent decides *whether* to call it, this
 * class decides *what is allowed to happen* when it does.
 *
 * The split matters: an LLM choosing to escalate is a suggestion, not an
 * authorisation. Validation, sharing enforcement, and the audit trail live
 * here, in Apex, where they cannot be prompted away.
 *
 * Demonstrates: API development, OAuth 2.0 via Named Credential, workflow
 * automation, agents taking meaningful autonomous action.
 */
// "with sharing" = this class only sees records the running user is allowed
// to see, like row-level security enforced by the ORM. Without these two words
// the agent would read every patient in the org - a classic audit finding.
public with sharing class PatientCareAgentActions {

    // Inner classes as typed payloads: the closest Apex has to a Pydantic
    // model. @InvocableVariable marks a field as part of the action's schema -
    // Agentforce shows the label to the model deciding what to pass.
    public class EscalationRequest {
        @InvocableVariable(required=true label='Device ID')
        public String deviceId;

        @InvocableVariable(required=true label='Reason')
        public String reason;

        @InvocableVariable(label='Severity' description='LOW, MEDIUM or HIGH')
        public String severity;
    }

    public class EscalationResult {
        @InvocableVariable public Boolean success;
        @InvocableVariable public String caseNumber;
        @InvocableVariable public String message;
        // True when an escalation Case for this device was already open and no new one was made.
        @InvocableVariable public Boolean alreadyOpen;
        // True when this call's new details (reason or severity) were added to that open Case.
        @InvocableVariable public Boolean updated;
    }

    /**
     * Escalates a device condition to the care team by creating a Case.
     *
     * Idempotent per intent (issue #174). The intent is the normalized action:
     * the device (its Asset, or its serial number when no Asset matches), the
     * escalation Origin, the severity and the reason with case and spacing
     * normalized. Each confirmed escalation leaves a receipt on its Case, an
     * agent CaseComment, and a repeat is checked against those receipts.
     *
     * - No open escalation Case for the device: a new Case, with its receipt.
     * - One is open and this exact intent is already on it: nothing changes.
     *   A retried action, a double confirmation or a looping model lands here.
     * - One is open but the reason or severity differ: that is a new intent,
     *   which the platform confirmed with the user on its own (the action
     *   requires user confirmation on every call). It is added to the open
     *   Case as a new receipt, and raises its Priority, never lowers it, so
     *   the nurse sees one Case per device with every confirmed detail.
     *
     * Bulk-safe because Agentforce may invoke an action once per record in a
     * batch; a per-invocation DML would blow the governor limit on the third
     * patient.
     */
    // @InvocableMethod registers this as a callable tool - think "FastAPI
    // endpoint with a schema", except the caller is an AI agent or a Flow.
    // Signature is List-in/List-out by contract: the platform batches calls.
    @InvocableMethod(
        label='Escalate Device Condition'
        description='Creates a care team Case for a device condition the agent judged significant.'
        category='Patient Care')
    public static List<EscalationResult> escalate(List<EscalationRequest> requests) {
        List<EscalationResult> results = new List<EscalationResult>();
        List<Case> toInsert = new List<Case>();
        List<Integer> indexOfCase = new List<Integer>();
        // Device_Platform_Setting__mdt, so the Case Origin a support team
        // reports on is theirs to choose.
        String origin = DevicePlatformSettings.escalationCaseOrigin();
        // The queue the care team works from, also a setting. A Case the
        // running user owns never reaches the queue, so the queue indicator
        // would never move for an escalation.
        Id queueId = escalationQueueId(DevicePlatformSettings.escalationCaseQueue());
        // The device's Asset, so the Case shows on it and counts as that
        // device's open Case (the case alert counts by AssetId).
        Map<String, Id> assetBySerial = assetsBySerial(requests);
        // The receipts: escalations still open for these devices, by device key.
        OpenEscalations open = new OpenEscalations(origin, requests, assetBySerial);
        // Within the batch: device key -> index of the request that inserts its Case.
        Map<String, Integer> firstInBatch = new Map<String, Integer>();
        // Requests answered from an earlier Case: index -> device key.
        Map<Integer, String> laterFor = new Map<Integer, String>();
        List<String> keyOf = new List<String>();
        List<String> receiptOf = new List<String>();

        for (Integer i = 0; i < requests.size(); i++) {
            EscalationRequest req = requests[i];
            EscalationResult res = new EscalationResult();
            results.add(res);
            keyOf.add(null);
            receiptOf.add(null);

            if (req == null || String.isBlank(req.deviceId) || String.isBlank(req.reason)) {
                res.success = false;
                res.message = 'deviceId and reason are both required.';
                continue;
            }

            String serial = req.deviceId.trim();
            Id assetId = assetBySerial.get(serial);
            String priority = normalisePriority(req.severity);
            String key = deviceKey(assetId, subjectFor(serial));
            keyOf[i] = key;
            receiptOf[i] = receiptFor(priority, req.reason);

            if (open.caseFor(key) != null || firstInBatch.containsKey(key)) {
                laterFor.put(i, key);
                continue;
            }
            firstInBatch.put(key, i);

            Case escalation = new Case(
                Subject     = subjectFor(serial),
                Description = req.reason,
                Priority    = priority,
                Origin      = origin
            );
            if (queueId != null) {
                escalation.OwnerId = queueId;
            }
            escalation.AssetId = assetId;
            toInsert.add(escalation);
            indexOfCase.add(i);
        }

        // ONE insert for the whole batch. Governor limits count DML
        // *statements* (150/transaction), not rows - the Python instinct of
        // insert-per-loop-iteration dies at record 151 here. Collect, then act.
        // allOrNone=false: one invalid row must not fail the whole agent batch.
        List<Database.SaveResult> saves = toInsert.isEmpty()
            ? new List<Database.SaveResult>()
            : Database.insert(toInsert, false);

        Set<Id> insertedIds = new Set<Id>();
        List<CaseComment> receipts = new List<CaseComment>();
        for (Integer j = 0; j < saves.size(); j++) {
            Integer i = indexOfCase[j];
            EscalationResult res = results[i];
            if (saves[j].isSuccess()) {
                res.success = true;
                res.alreadyOpen = false;
                res.updated = false;
                insertedIds.add(saves[j].getId());
                receipts.add(new CaseComment(ParentId = saves[j].getId(), CommentBody = receiptOf[i]));
            } else {
                res.success = false;
                res.message = saves[j].getErrors()[0].getMessage();
            }
        }

        // CaseNumber is generated by the database on insert (like a Postgres
        // sequence/DEFAULT) - the in-memory object doesn't have it, so it must
        // be queried back. Returning null here means the agent cheerfully
        // tells the user "your case number is null".
        Map<Id, Case> byId = new CaseNumbers().numbersFor(insertedIds);
        for (Integer j = 0; j < saves.size(); j++) {
            if (saves[j].isSuccess()) {
                Integer i = indexOfCase[j];
                EscalationResult res = results[i];
                Case created = byId.get(saves[j].getId());
                res.caseNumber = created == null ? null : created.CaseNumber;
                // A repeat later in this batch is answered from this Case.
                open.add(keyOf[i], created == null ? toInsert[j] : created, receiptOf[i]);
                // String.valueOf first: a ternary takes its first branch's type, so
                // an Id there would turn the CaseNumber into an Id and throw.
                res.message = 'Case ' + (res.caseNumber == null ? String.valueOf(saves[j].getId()) : res.caseNumber) + ' created'
                    + (queueId == null ? '.' : ' for the care team queue.');
            }
        }

        // Requests for a device that already has a Case: a retry changes
        // nothing; new details become a new receipt on that Case.
        Map<Id, Case> raised = new Map<Id, Case>();
        List<Integer> laterOrder = new List<Integer>(laterFor.keySet());
        laterOrder.sort();
        for (Integer i : laterOrder) {
            EscalationResult res = results[i];
            Case target = open.caseFor(laterFor.get(i));
            if (target == null) {
                // Its first request in this batch failed to insert.
                Integer first = firstInBatch.get(laterFor.get(i));
                res.success = false;
                res.message = results[first].message;
                continue;
            }
            res.success = true;
            res.alreadyOpen = true;
            res.caseNumber = target.CaseNumber;
            if (open.hasReceipt(target.Id, receiptOf[i])) {
                res.updated = false;
                res.message = 'Case ' + target.CaseNumber + ' is already open for this device with these details.'
                    + ' Nothing was changed.';
                continue;
            }
            res.updated = true;
            receipts.add(new CaseComment(ParentId = target.Id, CommentBody = receiptOf[i]));
            open.addReceipt(target.Id, receiptOf[i]);
            String priority = normalisePriority(requests[i].severity);
            Boolean raises = rank(priority) > rank(target.Priority);
            if (raises) {
                target.Priority = priority;
                raised.put(target.Id, new Case(Id = target.Id, Priority = priority));
            }
            res.message = 'Case ' + target.CaseNumber + ' was already open for this device.'
                + ' The new details were added to it'
                + (raises ? ' and its priority raised to ' + priority + '.' : '.')
                + ' No new Case was created.';
        }

        new Receipts().save(receipts, raised.values());
        return results;
    }

    private static String subjectFor(String serial) {
        return 'Device escalation: ' + serial;
    }

    /** The device's Asset when one matched, else the Subject naming its serial number. */
    private static String deviceKey(Id assetId, String subject) {
        return assetId != null ? 'asset:' + assetId : 'subject:' + subject;
    }

    private static final String RECEIPT_PREFIX = 'Escalation from the agent (';
    private static final Integer MAX_REASON = 3900;   // CaseComment body holds 4,000

    /** One confirmed escalation as the nurse reads it on the Case. */
    private static String receiptFor(String priority, String reason) {
        return RECEIPT_PREFIX + priority + ' priority): ' + reason.trim().abbreviate(MAX_REASON);
    }

    /**
     * The canonical form two receipts are compared in: case, spacing and
     * line breaks do not make a new intent; a different word or severity does.
     */
    private static String canonical(String receipt) {
        return receipt == null ? '' : receipt.normalizeSpace().toLowerCase();
    }

    private static Integer rank(String priority) {
        switch on priority {
            when 'High'   { return 3; }
            when 'Medium' { return 2; }
            when 'Low'    { return 1; }
            when else     { return 0; }
        }
    }

    /**
     * The escalation Cases still open for the batch's devices and the receipts
     * on them, in one query. Without sharing for the same reason as
     * CaseNumbers: once the queue owns the Case, the user who escalated may
     * no longer see it, and the check would miss it and open a second one.
     * It reads only open escalation Cases for the devices the agent named.
     */
    private without sharing class OpenEscalations {
        private final Map<String, Case> byKey = new Map<String, Case>();
        private final Map<Id, Set<String>> receiptsByCase = new Map<Id, Set<String>>();

        OpenEscalations(String origin, List<EscalationRequest> requests, Map<String, Id> assetBySerial) {
            Set<Id> assetIds = new Set<Id>(assetBySerial.values());
            Set<String> subjects = new Set<String>();
            for (EscalationRequest req : requests) {
                if (req != null && String.isNotBlank(req.deviceId)) {
                    subjects.add(subjectFor(req.deviceId.trim()));
                }
            }
            if (subjects.isEmpty()) {
                return;
            }
            for (Case c : [
                SELECT Id, CaseNumber, AssetId, Subject, Priority, Description,
                    (SELECT CommentBody FROM CaseComments ORDER BY CreatedDate ASC)
                FROM Case
                WHERE Origin = :origin AND IsClosed = false
                AND (AssetId IN :assetIds OR Subject IN :subjects)
                ORDER BY CreatedDate ASC
            ]) {
                String key = null;
                if (c.AssetId != null && assetIds.contains(c.AssetId)) {
                    key = deviceKey(c.AssetId, null);
                } else if (c.AssetId == null && subjects.contains(c.Subject)) {
                    key = deviceKey(null, c.Subject);
                }
                if (key == null || byKey.containsKey(key)) {
                    continue;   // the oldest open Case is the device's Case
                }
                byKey.put(key, c);
                Set<String> receipts = new Set<String>();
                for (CaseComment comment : c.CaseComments) {
                    if (comment.CommentBody != null && comment.CommentBody.startsWith(RECEIPT_PREFIX)) {
                        receipts.add(canonical(comment.CommentBody));   // a nurse's own comments are not receipts
                    }
                }
                if (receipts.isEmpty() && c.Description != null) {
                    // A Case escalated before receipts existed: its own fields are the receipt.
                    receipts.add(canonical(receiptFor(c.Priority, c.Description)));
                }
                receiptsByCase.put(c.Id, receipts);
            }
        }

        Case caseFor(String key) {
            return byKey.get(key);
        }

        Boolean hasReceipt(Id caseId, String receipt) {
            Set<String> receipts = receiptsByCase.get(caseId);
            return receipts != null && receipts.contains(canonical(receipt));
        }

        void add(String key, Case created, String receipt) {
            byKey.put(key, created);
            receiptsByCase.put(created.Id, new Set<String>{ canonical(receipt) });
        }

        void addReceipt(Id caseId, String receipt) {
            receiptsByCase.get(caseId).add(canonical(receipt));
        }
    }

    /**
     * Writes the receipts and the raised priorities. Without sharing like
     * OpenEscalations: the queue owns the Case, and the user who confirmed the
     * escalation must still be able to add to it. Only Cases this method's
     * caller found or created are touched. A receipt that fails is logged,
     * not thrown: the Case itself is already with the care team.
     */
    private without sharing class Receipts {
        void save(List<CaseComment> receipts, List<Case> raised) {
            if (!raised.isEmpty()) {
                logFailures(Database.update(raised, false));
            }
            if (!receipts.isEmpty()) {
                logFailures(Database.insert(receipts, false));
            }
        }

        private void logFailures(List<Database.SaveResult> saves) {
            for (Database.SaveResult save : saves) {
                if (!save.isSuccess()) {
                    System.debug(LoggingLevel.ERROR, 'Escalation receipt not saved: ' + save.getErrors()[0].getMessage());
                }
            }
        }
    }

    /**
     * Each device serial number in the batch mapped to its one Asset, in one
     * query. A serial number with no Asset the user can see, or shared by
     * several, maps to nothing: the Case is still created, unlinked, rather
     * than tied to the wrong device. Matched case-sensitively, as
     * DeviceReadingsAgentAction matches a device.
     */
    private static Map<String, Id> assetsBySerial(List<EscalationRequest> requests) {
        Set<String> serials = new Set<String>();
        for (EscalationRequest req : requests) {
            if (req != null && String.isNotBlank(req.deviceId)) {
                serials.add(req.deviceId.trim());
            }
        }
        Map<String, Id> bySerial = new Map<String, Id>();
        if (serials.isEmpty()) {
            return bySerial;
        }
        Set<String> duplicated = new Set<String>();
        for (Asset device : [SELECT Id, SerialNumber FROM Asset WHERE SerialNumber IN :serials]) {
            if (!serials.contains(device.SerialNumber)) {
                continue;   // the same serial number in another case
            }
            if (bySerial.containsKey(device.SerialNumber)) {
                duplicated.add(device.SerialNumber);
            }
            bySerial.put(device.SerialNumber, device.Id);
        }
        for (String serial : duplicated) {
            bySerial.remove(serial);
        }
        return bySerial;
    }

    /**
     * The queue's Id, found the way RoomTemperatureCaseService finds its
     * queue: by DeveloperName, and only if it lists Case as a supported
     * object. Null when it is missing, and the Case keeps the running user
     * as its owner, so an escalation is never lost to a setup mistake.
     */
    private static Id escalationQueueId(String queueName) {
        for (QueueSobject row : [
            SELECT QueueId FROM QueueSobject
            WHERE SobjectType = 'Case' AND Queue.DeveloperName = :queueName
            LIMIT 1
        ]) {
            return row.QueueId;
        }
        System.debug(LoggingLevel.ERROR, 'Queue ' + queueName
            + ' is missing or does not accept Cases; agent Case left with the running user');
        return null;
    }

    /**
     * Reads back the CaseNumber of Cases this transaction has just inserted.
     * Without sharing on purpose, and for that one thing only: once a queue
     * owns the Case, a user whose org keeps Cases private may no longer see
     * the Case they just created, and the agent would have no number to
     * report. The Ids come from our own insert, never from the agent.
     */
    private without sharing class CaseNumbers {
        Map<Id, Case> numbersFor(Set<Id> ids) {
            return new Map<Id, Case>([SELECT Id, CaseNumber, Priority FROM Case WHERE Id IN :ids]);
        }
    }

    private static String normalisePriority(String severity) {
        if (String.isBlank(severity)) return 'Medium';
        switch on severity.toUpperCase() {
            when 'HIGH' { return 'High'; }
            when 'LOW'  { return 'Low'; }
            when else   { return 'Medium'; }
        }
    }
}
