// =====================================================================================
// Clean re-sync test, v2. Run it twice:
//   RUN 1 (RUN_SEQUENCE = false): finds the way of calling the sync action that works.
//          The quote is still syncing, so a successful call is just a normal re-sync.
//   RUN 2 (RUN_SEQUENCE = true):  the full clean re-sync, for real:
//          stop sync -> delete Opportunity products -> sync again.
//          (Products can't be deleted while the quote is synced: INVALID_OPERATION.)
// Run as Execute Anonymous. Filter the log on "###".
// =====================================================================================

Id quoteId          = '0Q0XXXXXXXXXXXXXXX';   // the 150-line quote
String SYNC_INPUT   = 'quoteId';               // confirmed 22/10/2026
Boolean RUN_SEQUENCE = false;
Integer VARIANT      = 0;                     // confirmed: variant 0 works

// Ways of calling the action (variant 0 is the confirmed one)
List<List<String>> variants = new List<List<String>>{
    new List<String>{ 'standard', 'syncQuoteOpportunity', null },
    new List<String>{ 'custom',   'syncQuoteOpportunity', 'syncQuoteOpportunity' },
    new List<String>{ 'custom',   'syncQuoteOpportunity', 'syncQuoteOpportunity-syncQuoteOpportunity' }
};

Quote q = [SELECT Id, OpportunityId, IsSyncing FROM Quote WHERE Id = :quoteId];
Id oppId = q.OpportunityId;
System.debug(LoggingLevel.ERROR, '### Start: IsSyncing=' + q.IsSyncing + ' | Opportunity products=' + [SELECT COUNT() FROM OpportunityLineItem WHERE OpportunityId = :oppId]);

if (!RUN_SEQUENCE) {
    for (Integer i = 0; i < variants.size(); i++) {
        List<String> v = variants[i];
        try {
            Invocable.Action a = v[0] == 'standard'
                ? Invocable.Action.createStandardAction(v[1])
                : Invocable.Action.createCustomAction(v[1], v[2]);
            a.setInvocationParameter(SYNC_INPUT, String.valueOf(quoteId));   // the action wants a String, not an Id
            List<Invocable.Action.Result> res = a.invoke();
            System.debug(LoggingLevel.ERROR, '### Variant ' + i + ' ' + v + ': success=' + res[0].isSuccess() + ' | errors=' + res[0].getErrors());
            if (res[0].isSuccess()) { System.debug(LoggingLevel.ERROR, '### USE VARIANT ' + i); break; }
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, '### Variant ' + i + ' ' + v + ': FAILED ' + e.getMessage());
        }
    }
    return;
}

// ---------------- RUN 2: stop sync, delete, sync again ----------------
List<String> v = variants[VARIANT];

// 1. Stop the sync (same as Cancel Sync)
update new Opportunity(Id = oppId, SyncedQuoteId = null);
System.debug(LoggingLevel.ERROR, '### 1. Sync stopped: IsSyncing=' + [SELECT IsSyncing FROM Quote WHERE Id = :quoteId].IsSyncing);

// 2. Delete the Opportunity products
List<OpportunityLineItem> olis = [SELECT Id FROM OpportunityLineItem WHERE OpportunityId = :oppId];
delete olis;
System.debug(LoggingLevel.ERROR, '### 2. Deleted ' + olis.size() + ' Opportunity products');

// 3. Sync again with the action
Invocable.Action a = v[0] == 'standard'
    ? Invocable.Action.createStandardAction(v[1])
    : Invocable.Action.createCustomAction(v[1], v[2]);
a.setInvocationParameter(SYNC_INPUT, String.valueOf(quoteId));   // the action wants a String, not an Id
List<Invocable.Action.Result> res = a.invoke();
System.debug(LoggingLevel.ERROR, '### 3. Sync action: success=' + res[0].isSuccess() + ' | errors=' + res[0].getErrors());
System.debug(LoggingLevel.ERROR, '### End: IsSyncing=' + [SELECT IsSyncing FROM Quote WHERE Id = :quoteId].IsSyncing
    + ' | Opportunity.SyncedQuoteId=' + [SELECT SyncedQuoteId FROM Opportunity WHERE Id = :oppId].SyncedQuoteId);
System.debug(LoggingLevel.ERROR, '### The sync runs in the background: check the Opportunity product count and Amount in a minute.');
