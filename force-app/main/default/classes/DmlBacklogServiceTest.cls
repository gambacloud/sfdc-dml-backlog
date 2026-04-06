@IsTest
private class DmlBacklogServiceTest {

    @IsTest
    static void insertSuccess() {
        List<Account> accs = new List<Account>();
        for (Integer i = 0; i < 5; i++) {
            accs.add(new Account(Name = 'BKL Test ' + i));
        }

        Test.startTest();
        DmlBacklogService.BacklogResult res = DmlBacklogService.execute(accs, 'INSERT');
        Test.stopTest();

        System.assertEquals(5, res.successCount);
        System.assertEquals(0, res.backlogCount);
        System.assertEquals(5, [SELECT COUNT() FROM Account WHERE Name LIKE 'BKL Test%']);
    }

    @IsTest
    static void updateSuccess() {
        Account acc = new Account(Name = 'BKL Original');
        insert acc;
        acc.Name = 'BKL Updated';

        Test.startTest();
        DmlBacklogService.BacklogResult res = DmlBacklogService.execute(new List<Account>{ acc }, 'UPDATE');
        Test.stopTest();

        System.assertEquals(1, res.successCount);
        System.assertEquals('BKL Updated', [SELECT Name FROM Account WHERE Id = :acc.Id].Name);
    }

    @IsTest
    static void upsertMixed() {
        Account existing = new Account(Name = 'BKL Existing');
        insert existing;
        existing.Name = 'BKL Upserted';

        Test.startTest();
        DmlBacklogService.BacklogResult res = DmlBacklogService.execute(
            new List<Account>{ existing, new Account(Name = 'BKL New') }, 'UPSERT'
        );
        Test.stopTest();

        System.assertEquals(2, res.successCount);
        System.assertEquals(2, [SELECT COUNT() FROM Account WHERE Name LIKE 'BKL%']);
    }

    @IsTest
    static void deleteSuccess() {
        Account acc = new Account(Name = 'BKL Delete');
        insert acc;

        Test.startTest();
        DmlBacklogService.BacklogResult res = DmlBacklogService.execute(new List<Account>{ acc }, 'DELETE');
        Test.stopTest();

        System.assertEquals(1, res.successCount);
        System.assertEquals(0, [SELECT COUNT() FROM Account WHERE Id = :acc.Id]);
    }

    @IsTest
    static void nonRetryableFailureDoesNotBacklog() {
        Account acc = new Account(Name = 'BKL Fail');
        insert acc;
        acc.Name = null;

        Test.startTest();
        DmlBacklogService.BacklogResult res = DmlBacklogService.execute(new List<Account>{ acc }, 'UPDATE');
        Test.stopTest();

        System.assertEquals(1, res.failCount);
        System.assertEquals(0, res.backlogCount);
        System.assertEquals(0, [SELECT COUNT() FROM DML_Backlog__c]);
        System.assertEquals(1, res.failures.size());
        System.assertNotEquals(null, res.failures[0].errorCode);
        System.assertNotEquals(null, res.failures[0].errorMessage);
        System.assertEquals(acc.Id, res.failures[0].record.Id);
    }

    @IsTest
    static void enqueueCreatesEntries() {
        List<Account> accs = new List<Account>{ new Account(Name = 'BKL Queued') };

        Test.startTest();
        DmlBacklogService.enqueue(accs, 'INSERT', 'UNABLE_TO_LOCK_ROW', 'Row lock');
        Test.stopTest();

        DML_Backlog__c entry = [
            SELECT SObject_Type__c, Operation__c, Status__c, Error_Type__c, Error_Message_Short__c
            FROM DML_Backlog__c LIMIT 1
        ];
        System.assertEquals('Account', entry.SObject_Type__c);
        System.assertEquals('INSERT', entry.Operation__c);
        System.assertEquals('TO_DO', entry.Status__c);
        System.assertEquals('UNABLE_TO_LOCK_ROW', entry.Error_Type__c);
        System.assertEquals('Row lock', entry.Error_Message_Short__c);
    }

    @IsTest
    static void invocableFlow() {
        DmlBacklogService.BacklogRequest req = new DmlBacklogService.BacklogRequest();
        req.serializedRecords = JSON.serialize(new List<Account>{ new Account(Name = 'BKL Flow') });
        req.operation = 'INSERT';
        req.sObjectType = 'Account';

        Test.startTest();
        List<DmlBacklogService.BacklogResult> results = DmlBacklogService.executeInvocable(
            new List<DmlBacklogService.BacklogRequest>{ req }
        );
        Test.stopTest();

        System.assertEquals(1, results[0].successCount);
        System.assertEquals(1, [SELECT COUNT() FROM Account WHERE Name = 'BKL Flow']);
    }

    @IsTest
    static void emptyAndNullInput() {
        DmlBacklogService.BacklogResult r1 = DmlBacklogService.execute(new List<Account>(), 'INSERT');
        DmlBacklogService.BacklogResult r2 = DmlBacklogService.execute(null, 'INSERT');
        System.assertEquals(0, r1.successCount);
        System.assertEquals(0, r2.successCount);
    }

    @IsTest
    static void enqueueNullSafe() {
        DmlBacklogService.enqueue(null, 'INSERT', 'ERR', 'msg');
        DmlBacklogService.enqueue(new List<Account>(), 'INSERT', 'ERR', 'msg');
        System.assertEquals(0, [SELECT COUNT() FROM DML_Backlog__c]);
    }
}
