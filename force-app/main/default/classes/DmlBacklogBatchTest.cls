@IsTest
private class DmlBacklogBatchTest {

    @TestSetup
    static void setup() {
        List<DML_Backlog__c> entries = new List<DML_Backlog__c>();
        for (Integer i = 0; i < 3; i++) {
            entries.add(new DML_Backlog__c(
                SObject_Type__c = 'Account',
                Operation__c = 'INSERT',
                Serialized_Record__c = JSON.serialize(new Account(Name = 'BKL Batch ' + i)),
                Status__c = 'TO_DO',
                Retry_Count__c = 0,
                Error_Type__c = 'UNABLE_TO_LOCK_ROW',
                Error_Message__c = 'Row lock',
                Error_Message_Short__c = 'Row lock'
            ));
        }
        entries.add(new DML_Backlog__c(
            SObject_Type__c = 'Account',
            Operation__c = 'INSERT',
            Serialized_Record__c = JSON.serialize(new Account(Name = 'BKL Single')),
            Status__c = 'TO_DO',
            Retry_Count__c = 3,
            Error_Type__c = 'UNABLE_TO_LOCK_ROW',
            Error_Message__c = 'Row lock',
            Error_Message_Short__c = 'Row lock'
        ));
        insert entries;
    }

    @IsTest
    static void batchProcessesBulkAndSingle() {
        Test.startTest();
        Database.executeBatch(new DmlBacklogBatch(), 200);
        Test.stopTest();

        System.assertEquals(4, [SELECT COUNT() FROM DML_Backlog__c WHERE Status__c = 'DONE']);
        System.assertEquals(4, [SELECT COUNT() FROM Account WHERE Name LIKE 'BKL%']);
    }

    @IsTest
    static void schedulableFiresBatch() {
        Test.startTest();
        new DmlBacklogBatch().execute((SchedulableContext) null);
        Test.stopTest();

        System.assert([SELECT COUNT() FROM AsyncApexJob WHERE JobType = 'BatchApex'] > 0);
    }

    @IsTest
    static void scheduleJobCreatesSchedule() {
        Test.startTest();
        DmlBacklogBatch.scheduleJob();
        Test.stopTest();

        System.assert(![SELECT Id FROM CronTrigger WHERE CronJobDetail.Name LIKE 'DmlBacklog_%'].isEmpty());
    }

    @IsTest
    static void abortJobRemovesSchedule() {
        DmlBacklogBatch.scheduleJob();
        System.assert(![SELECT Id FROM CronTrigger WHERE CronJobDetail.Name LIKE 'DmlBacklog_%'].isEmpty());

        Test.startTest();
        DmlBacklogBatch.abortJob();
        Test.stopTest();

        System.assert([
            SELECT Id FROM CronTrigger
            WHERE CronJobDetail.Name LIKE 'DmlBacklog_%' AND State != 'DELETED'
        ].isEmpty());
    }

    @IsTest
    static void updateOperationFromBacklog() {
        Account acc = new Account(Name = 'BKL Pre');
        insert acc;
        acc.Name = 'BKL Post';

        insert new DML_Backlog__c(
            SObject_Type__c = 'Account', Operation__c = 'UPDATE',
            Serialized_Record__c = JSON.serialize(acc),
            Status__c = 'TO_DO', Retry_Count__c = 0,
            Error_Type__c = 'UNABLE_TO_LOCK_ROW',
            Error_Message__c = 'lock', Error_Message_Short__c = 'lock'
        );

        Test.startTest();
        Database.executeBatch(new DmlBacklogBatch(), 200);
        Test.stopTest();

        System.assertEquals('BKL Post', [SELECT Name FROM Account WHERE Id = :acc.Id].Name);
    }

    @IsTest
    static void upsertOperationFromBacklog() {
        Account acc = new Account(Name = 'BKL UpsExist');
        insert acc;
        acc.Name = 'BKL UpsUpdated';

        insert new DML_Backlog__c(
            SObject_Type__c = 'Account', Operation__c = 'UPSERT',
            Serialized_Record__c = JSON.serialize(acc),
            Status__c = 'TO_DO', Retry_Count__c = 0,
            Error_Type__c = 'UNABLE_TO_LOCK_ROW',
            Error_Message__c = 'lock', Error_Message_Short__c = 'lock'
        );

        Test.startTest();
        Database.executeBatch(new DmlBacklogBatch(), 200);
        Test.stopTest();

        System.assertEquals('BKL UpsUpdated', [SELECT Name FROM Account WHERE Id = :acc.Id].Name);
    }

    @IsTest
    static void deleteOperationFromBacklog() {
        Account acc = new Account(Name = 'BKL Del');
        insert acc;

        insert new DML_Backlog__c(
            SObject_Type__c = 'Account', Operation__c = 'DELETE',
            Serialized_Record__c = JSON.serialize(acc),
            Status__c = 'TO_DO', Retry_Count__c = 0,
            Error_Type__c = 'UNABLE_TO_LOCK_ROW',
            Error_Message__c = 'lock', Error_Message_Short__c = 'lock'
        );

        Test.startTest();
        Database.executeBatch(new DmlBacklogBatch(), 200);
        Test.stopTest();

        System.assertEquals(0, [SELECT COUNT() FROM Account WHERE Id = :acc.Id]);
    }

    @IsTest
    static void nonRowLockAtMaxRetriesGoesToFailed() {
        Account acc = new Account(Name = 'BKL Ghost');
        insert acc;
        Id accId = acc.Id;
        delete acc;

        insert new DML_Backlog__c(
            SObject_Type__c = 'Account', Operation__c = 'UPDATE',
            Serialized_Record__c = JSON.serialize(new Account(Id = accId, Name = 'BKL Nope')),
            Status__c = 'TO_DO', Retry_Count__c = 2,
            Error_Type__c = 'ENTITY_IS_DELETED',
            Error_Message__c = 'deleted', Error_Message_Short__c = 'deleted'
        );

        Test.startTest();
        Database.executeBatch(new DmlBacklogBatch(), 200);
        Test.stopTest();

        DML_Backlog__c entry = [
            SELECT Status__c, Retry_Count__c FROM DML_Backlog__c
            WHERE Error_Type__c != 'UNABLE_TO_LOCK_ROW' LIMIT 1
        ];
        System.assertEquals('FAILED', entry.Status__c);
        System.assertEquals(3, entry.Retry_Count__c);
    }

    @IsTest
    static void singleModeFailsAfterMaxTotal() {
        Account acc = new Account(Name = 'BKL Ghost2');
        insert acc;
        Id accId = acc.Id;
        delete acc;

        insert new DML_Backlog__c(
            SObject_Type__c = 'Account', Operation__c = 'UPDATE',
            Serialized_Record__c = JSON.serialize(new Account(Id = accId, Name = 'BKL Nope2')),
            Status__c = 'TO_DO', Retry_Count__c = 4,
            Error_Type__c = 'UNABLE_TO_LOCK_ROW',
            Error_Message__c = 'lock', Error_Message_Short__c = 'lock'
        );

        Test.startTest();
        Database.executeBatch(new DmlBacklogBatch(), 200);
        Test.stopTest();

        DML_Backlog__c entry = [
            SELECT Status__c, Retry_Count__c FROM DML_Backlog__c
            WHERE Retry_Count__c >= 4 LIMIT 1
        ];
        System.assertEquals('FAILED', entry.Status__c);
    }
}
