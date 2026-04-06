public without sharing class DmlBacklogBatch implements Database.Batchable<SObject>, Database.Stateful, Schedulable {

    @TestVisible
    private static DML_Backlog_Config__mdt cfg {
        get {
            if (cfg == null) {
                cfg = DML_Backlog_Config__mdt.getInstance('Default');
            }
            return cfg;
        }
        set;
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        scheduleNextRun();
        return Database.getQueryLocator([
            SELECT Id, SObject_Type__c, Operation__c, Serialized_Record__c,
                   Retry_Count__c, Error_Type__c
            FROM DML_Backlog__c
            WHERE Status__c = 'TO_DO'
            ORDER BY SObject_Type__c, Operation__c, CreatedDate
        ]);
    }

    public void execute(Database.BatchableContext bc, List<DML_Backlog__c> scope) {
        Integer maxBulk = (Integer) cfg.Max_Bulk_Retries__c;
        Integer maxTotal = maxBulk + (Integer) cfg.Max_Single_Retries__c;

        Map<String, List<DML_Backlog__c>> bulkGroups = new Map<String, List<DML_Backlog__c>>();
        List<DML_Backlog__c> singleQueue = new List<DML_Backlog__c>();

        for (DML_Backlog__c entry : scope) {
            entry.Status__c = 'IN_PROGRESS';
            if (entry.Retry_Count__c >= maxBulk && entry.Error_Type__c == 'UNABLE_TO_LOCK_ROW') {
                singleQueue.add(entry);
            } else if (entry.Retry_Count__c >= maxBulk) {
                markFailed(entry);
            } else {
                String key = entry.SObject_Type__c + '|' + entry.Operation__c;
                if (!bulkGroups.containsKey(key)) {
                    bulkGroups.put(key, new List<DML_Backlog__c>());
                }
                bulkGroups.get(key).add(entry);
            }
        }

        for (List<DML_Backlog__c> group : bulkGroups.values()) {
            executeBulk(group, maxBulk, maxTotal);
        }
        for (DML_Backlog__c entry : singleQueue) {
            executeSingle(entry, maxTotal);
        }

        update scope;
    }

    private void executeBulk(List<DML_Backlog__c> entries, Integer maxBulk, Integer maxTotal) {
        String operation = entries[0].Operation__c;
        List<SObject> records = deserializeAll(entries);

        switch on operation {
            when 'INSERT' {
                mapSaveResults(Database.insert(records, false), entries, maxBulk, maxTotal);
            }
            when 'UPDATE' {
                mapSaveResults(Database.update(records, false), entries, maxBulk, maxTotal);
            }
            when 'UPSERT' {
                List<Database.UpsertResult> results = Database.upsert(records, false);
                for (Integer i = 0; i < results.size(); i++) {
                    if (results[i].isSuccess()) {
                        entries[i].Status__c = 'DONE';
                    } else {
                        handleRetry(entries[i], results[i].getErrors()[0], maxBulk, maxTotal);
                    }
                }
            }
            when 'DELETE' {
                List<Database.DeleteResult> results = Database.delete(records, false);
                for (Integer i = 0; i < results.size(); i++) {
                    if (results[i].isSuccess()) {
                        entries[i].Status__c = 'DONE';
                    } else {
                        handleRetry(entries[i], results[i].getErrors()[0], maxBulk, maxTotal);
                    }
                }
            }
        }
    }

    private void mapSaveResults(List<Database.SaveResult> results, List<DML_Backlog__c> entries,
            Integer maxBulk, Integer maxTotal) {
        for (Integer i = 0; i < results.size(); i++) {
            if (results[i].isSuccess()) {
                entries[i].Status__c = 'DONE';
            } else {
                handleRetry(entries[i], results[i].getErrors()[0], maxBulk, maxTotal);
            }
        }
    }

    private void executeSingle(DML_Backlog__c entry, Integer maxTotal) {
        SObject record = (SObject) JSON.deserialize(
            entry.Serialized_Record__c, Type.forName(entry.SObject_Type__c)
        );
        try {
            switch on entry.Operation__c {
                when 'INSERT' { Database.insert(record); }
                when 'UPDATE' { Database.update(record); }
                when 'UPSERT' { Database.upsert(record); }
                when 'DELETE' { Database.delete(record); }
            }
            entry.Status__c = 'DONE';
        } catch (Exception e) {
            entry.Retry_Count__c++;
            entry.Error_Type__c = (e instanceof DmlException)
                ? String.valueOf(((DmlException) e).getDmlType(0))
                : e.getTypeName();
            entry.Error_Message__c = e.getMessage();
            entry.Error_Message_Short__c = e.getMessage().abbreviate(255);
            entry.Status__c = entry.Retry_Count__c >= maxTotal ? 'FAILED' : 'TO_DO';
        }
    }

    private void handleRetry(DML_Backlog__c entry, Database.Error err, Integer maxBulk, Integer maxTotal) {
        entry.Retry_Count__c++;
        entry.Error_Type__c = String.valueOf(err.getStatusCode());
        entry.Error_Message__c = err.getMessage();
        entry.Error_Message_Short__c = err.getMessage().abbreviate(255);

        if (entry.Retry_Count__c >= maxBulk) {
            entry.Status__c = (err.getStatusCode() == StatusCode.UNABLE_TO_LOCK_ROW) ? 'TO_DO' : 'FAILED';
        } else {
            entry.Status__c = 'TO_DO';
        }
    }

    private List<SObject> deserializeAll(List<DML_Backlog__c> entries) {
        String sObjectType = entries[0].SObject_Type__c;
        List<SObject> records = (List<SObject>) Type.forName('List<' + sObjectType + '>').newInstance();
        Type recordType = Type.forName(sObjectType);
        for (DML_Backlog__c entry : entries) {
            records.add((SObject) JSON.deserialize(entry.Serialized_Record__c, recordType));
        }
        return records;
    }

    private void markFailed(DML_Backlog__c entry) {
        entry.Status__c = 'FAILED';
    }

    public void finish(Database.BatchableContext bc) {
    }

    public void execute(SchedulableContext sc) {
        Integer running = [
            SELECT COUNT() FROM AsyncApexJob
            WHERE ApexClass.Name = 'DmlBacklogBatch'
            AND JobType = 'BatchApex'
            AND Status IN ('Holding', 'Queued', 'Preparing', 'Processing')
        ];
        if (running == 0) {
            Database.executeBatch(new DmlBacklogBatch(), (Integer) cfg.Batch_Size__c);
        }
    }

    public static void scheduleJob() {
        scheduleNextRun();
    }

    public static void abortJob() {
        for (CronTrigger ct : [
            SELECT Id FROM CronTrigger
            WHERE CronJobDetail.Name LIKE 'DmlBacklog_%'
            AND State != 'DELETED'
        ]) {
            System.abortJob(ct.Id);
        }
    }

    private static void scheduleNextRun() {
        abortJob();
        Integer minutes = (Integer) cfg.Retry_Interval_Minutes__c;
        Datetime nxt = Datetime.now().addMinutes(minutes);
        String cron = nxt.second() + ' ' + nxt.minute() + ' ' + nxt.hour() + ' '
            + nxt.day() + ' ' + nxt.month() + ' ? ' + nxt.year();
        System.schedule('DmlBacklog_' + Datetime.now().getTime(), cron, new DmlBacklogBatch());
    }
}
