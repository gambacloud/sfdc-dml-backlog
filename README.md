# SFDC DML Backlog

Generic DML retry mechanism for Salesforce. Handles transient errors (`UNABLE_TO_LOCK_ROW`, `RECORD_IN_USE_BY_WORKFLOW`) by automatically queuing failed records and retrying them via a self-scheduling batch job.

## Features

- **SObject-agnostic** - works with any standard or custom object
- **All DML operations** - INSERT, UPDATE, UPSERT, DELETE
- **Invocable** - callable from Apex and Flow
- **Smart retry** - bulk first, then automatic single-record mode for persistent ROW_LOCK errors
- **Self-scheduling** - batch reschedules itself every N minutes (configurable)
- **Configurable** - Custom Metadata for retry counts, intervals, and batch size
- **Dashboard** - out-of-the-box reports and dashboard

## Installation

Deploy to your org using Salesforce CLI:

```bash
sf project deploy start --source-dir force-app
```

Then assign the permission set:

```bash
sf org assign permset --name DML_Backlog_Admin
```

## Usage

### From Apex

```apex
// Basic DML with automatic backlog for transient failures
DmlBacklogService.execute(accountList, 'INSERT');
DmlBacklogService.execute(contactList, 'UPDATE');
DmlBacklogService.execute(mixedList, 'UPSERT');  // records with and without IDs
DmlBacklogService.execute(recordsToDelete, 'DELETE');

// Returns a result object
DmlBacklogService.BacklogResult result = DmlBacklogService.execute(records, 'UPDATE');
System.debug(result.successCount);  // succeeded immediately
System.debug(result.backlogCount);  // queued for retry
System.debug(result.failCount);     // non-retryable failures (VR, required field, etc.)

// Inspect non-retryable failures
for (DmlBacklogService.FailedRecord f : result.failures) {
    System.debug(f.record.Id + ' -> ' + f.errorCode + ': ' + f.errorMessage);
}
```

Non-retryable errors (validation rules, required fields, duplicate rules, etc.) are **not** sent to the backlog - they are returned in `result.failures` so the caller can handle them.

### Manual Enqueue

For cases where you catch a limit exception yourself:

```apex
try {
    update records;
} catch (DmlException e) {
    DmlBacklogService.enqueue(records, 'UPDATE', 'UNABLE_TO_LOCK_ROW', e.getMessage());
}
```

### From Flow (Invocable)

Use the **Execute DML with Backlog** action with:
- `serializedRecords` - JSON serialized list of records
- `operation` - INSERT / UPDATE / UPSERT / DELETE
- `sObjectType` - API name (e.g., `Account`, `My_Object__c`)

### Start the Batch Scheduler

```apex
// Start the self-scheduling chain (runs every 10 min by default)
DmlBacklogBatch.scheduleJob();

// Stop it
DmlBacklogBatch.abortJob();

// Or run once manually
Database.executeBatch(new DmlBacklogBatch(), 200);
```

## Retry Logic

```
Attempts 1-3:  Bulk DML (allOrNone = false)
               If ROW_LOCK at attempt 3 → switch to single mode
               If other error at attempt 3 → FAILED

Attempts 4-5:  Single-record DML (one by one)
               Still failing → FAILED
```

This handles scenarios like two CampaignMembers for the same Campaign causing row locks in bulk - they'll be retried individually.

## Configuration

All settings are in the **DML Backlog Config** Custom Metadata (`DML_Backlog_Config__mdt`):

| Setting | Default | Description |
|---------|---------|-------------|
| Max Bulk Retries | 3 | Bulk DML attempts before escalation |
| Max Single Retries | 2 | Single-record attempts after bulk exhausted |
| Retry Interval Minutes | 10 | Minutes between batch runs |
| Batch Size | 200 | Records per batch execute chunk |

Edit via Setup > Custom Metadata Types > DML Backlog Config > Default.

## Object: DML_Backlog__c

| Field | Type | Description |
|-------|------|-------------|
| SObject_Type__c | Text(100) | API name of the SObject |
| Operation__c | Picklist | INSERT / UPDATE / UPSERT / DELETE |
| Serialized_Record__c | Long Text | JSON representation of the record |
| Status__c | Picklist | TO_DO / IN_PROGRESS / DONE / FAILED |
| Retry_Count__c | Number | Current retry attempt |
| Error_Type__c | Text(100) | Salesforce StatusCode |
| Error_Message__c | Long Text | Full error message |
| Error_Message_Short__c | Text(255) | Truncated error (queryable) |

## Running User & Audit Trail

The batch runs in the context of whoever scheduled it - **not** the user who caused the original error. This affects record ownership, audit trail, sharing, and field-level security.

### Recommended Setup

Create a dedicated integration user (e.g., `DML Backlog Processor`) with:
- **Permission Set**: `DML_Backlog_Admin`
- **Profile**: System Administrator or a dedicated integration profile
- **CRUD/FLS**: Full access to all objects that may appear in the backlog

Schedule the batch under this user:

```apex
// Run as DML Backlog Processor
DmlBacklogBatch.scheduleJob();
```

### Audit Trail Signature

When a record fails and gets retried, the audit trail will show **two different users**:

```
1. User A performs DML
   → ROW_LOCK on Account "Acme"
   → DML_Backlog__c record created (CreatedBy = User A)

2. DML Backlog Processor (batch) retries the DML
   → Account "Acme" inserted/updated successfully
   → DML_Backlog__c status set to DONE
   → Account LastModifiedBy = DML Backlog Processor (not User A)
```

This means:
- `DML_Backlog__c.CreatedBy` = the user who triggered the original DML
- Target record `CreatedBy` / `LastModifiedBy` = the integration user running the batch
- If audit accuracy per-user matters, consider adding a `Source_User__c` field to `DML_Backlog__c` for traceability

## Dashboard

Included out of the box under **DML Backlog Dashboards**:
- Donut chart: records by status
- Bar chart: records by error type
- Bar chart: retry count distribution by SObject type

## License

MIT
