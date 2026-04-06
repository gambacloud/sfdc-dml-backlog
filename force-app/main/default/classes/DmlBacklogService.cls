public without sharing class DmlBacklogService {

    private static final Set<StatusCode> RETRYABLE = new Set<StatusCode>{
        StatusCode.UNABLE_TO_LOCK_ROW,
        StatusCode.RECORD_IN_USE_BY_WORKFLOW
    };

    public class BacklogRequest {
        @InvocableVariable(required=true label='JSON Serialized Records')
        public String serializedRecords;
        @InvocableVariable(required=true label='Operation (INSERT/UPDATE/UPSERT/DELETE)')
        public String operation;
        @InvocableVariable(required=true label='SObject API Name')
        public String sObjectType;
    }

    public class FailedRecord {
        public SObject record;
        public String errorCode;
        public String errorMessage;
        public FailedRecord(SObject record, String errorCode, String errorMessage) {
            this.record = record;
            this.errorCode = errorCode;
            this.errorMessage = errorMessage;
        }
    }

    public class BacklogResult {
        @InvocableVariable public Integer successCount = 0;
        @InvocableVariable public Integer backlogCount = 0;
        @InvocableVariable public Integer failCount = 0;
        public List<FailedRecord> failures = new List<FailedRecord>();
    }

    @InvocableMethod(label='Execute DML with Backlog' description='Performs DML. Transient failures are automatically queued for retry.')
    public static List<BacklogResult> executeInvocable(List<BacklogRequest> requests) {
        List<BacklogResult> results = new List<BacklogResult>();
        for (BacklogRequest req : requests) {
            Type listType = Type.forName('List<' + String.escapeSingleQuotes(req.sObjectType) + '>');
            List<SObject> records = (List<SObject>) JSON.deserialize(req.serializedRecords, listType);
            results.add(execute(records, req.operation));
        }
        return results;
    }

    public static BacklogResult execute(List<SObject> records, String operation) {
        BacklogResult result = new BacklogResult();
        if (records == null || records.isEmpty()) {
            return result;
        }

        String sObjectType = String.valueOf(records[0].getSObjectType());
        String op = operation.toUpperCase();
        List<DML_Backlog__c> backlog = new List<DML_Backlog__c>();

        switch on op {
            when 'INSERT' {
                applySaveResults(Database.insert(records, false), records, sObjectType, op, backlog, result);
            }
            when 'UPDATE' {
                applySaveResults(Database.update(records, false), records, sObjectType, op, backlog, result);
            }
            when 'UPSERT' {
                applyUpsertResults(Database.upsert(records, false), records, sObjectType, backlog, result);
            }
            when 'DELETE' {
                applyDeleteResults(Database.delete(records, false), records, sObjectType, backlog, result);
            }
        }

        if (!backlog.isEmpty()) {
            insert backlog;
        }
        return result;
    }

    public static void enqueue(List<SObject> records, String operation, String errorType, String errorMessage) {
        if (records == null || records.isEmpty()) {
            return;
        }
        String sObjectType = String.valueOf(records[0].getSObjectType());
        String op = operation.toUpperCase();
        List<DML_Backlog__c> entries = new List<DML_Backlog__c>();
        for (SObject rec : records) {
            entries.add(buildEntry(rec, sObjectType, op, errorType, errorMessage));
        }
        insert entries;
    }

    private static void applySaveResults(List<Database.SaveResult> results, List<SObject> records,
            String sObjectType, String op, List<DML_Backlog__c> backlog, BacklogResult result) {
        for (Integer i = 0; i < results.size(); i++) {
            if (results[i].isSuccess()) {
                result.successCount++;
            } else {
                classify(results[i].getErrors(), records[i], sObjectType, op, backlog, result);
            }
        }
    }

    private static void applyUpsertResults(List<Database.UpsertResult> results, List<SObject> records,
            String sObjectType, List<DML_Backlog__c> backlog, BacklogResult result) {
        for (Integer i = 0; i < results.size(); i++) {
            if (results[i].isSuccess()) {
                result.successCount++;
            } else {
                classify(results[i].getErrors(), records[i], sObjectType, 'UPSERT', backlog, result);
            }
        }
    }

    private static void applyDeleteResults(List<Database.DeleteResult> results, List<SObject> records,
            String sObjectType, List<DML_Backlog__c> backlog, BacklogResult result) {
        for (Integer i = 0; i < results.size(); i++) {
            if (results[i].isSuccess()) {
                result.successCount++;
            } else {
                classify(results[i].getErrors(), records[i], sObjectType, 'DELETE', backlog, result);
            }
        }
    }

    private static void classify(List<Database.Error> errors, SObject record,
            String sObjectType, String op, List<DML_Backlog__c> backlog, BacklogResult result) {
        Database.Error err = errors[0];
        if (RETRYABLE.contains(err.getStatusCode())) {
            backlog.add(buildEntry(record, sObjectType, op, String.valueOf(err.getStatusCode()), err.getMessage()));
            result.backlogCount++;
        } else {
            result.failCount++;
            result.failures.add(new FailedRecord(record, String.valueOf(err.getStatusCode()), err.getMessage()));
        }
    }

    private static DML_Backlog__c buildEntry(SObject record, String sObjectType,
            String op, String errorType, String errorMessage) {
        return new DML_Backlog__c(
            SObject_Type__c = sObjectType,
            Operation__c = op,
            Serialized_Record__c = JSON.serialize(record),
            Status__c = 'TO_DO',
            Retry_Count__c = 0,
            Error_Type__c = errorType,
            Error_Message__c = errorMessage,
            Error_Message_Short__c = errorMessage?.abbreviate(255)
        );
    }
}
