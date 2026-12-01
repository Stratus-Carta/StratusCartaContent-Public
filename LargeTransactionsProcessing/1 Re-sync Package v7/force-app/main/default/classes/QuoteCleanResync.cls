/**
 * Clean re-sync of a Quote to its Opportunity (Winter '27, Asynchronous Opportunity Sync). v7.
 * v7: Create Order failed with "currently syncing with its opportunity and has uncommitted changes"
 * (E16) because the quote was written to after its last sync: by Reprice All when the re-sync was
 * skipped (products and Amount already matched), and by releaseLock() itself after the re-sync.
 * Any write to a synced quote, even a custom field, blocks orders until Sync Quote to Opportunity
 * runs again. releaseLock() now finishes by calling the sync action, so the last thing to touch a
 * synced quote is always a sync.
 * v6: an edit made while a re-sync is running is no longer dropped. Step 1 of the flow ticks
 * Re-sync Pending, and when this re-sync finishes, releaseLock() starts the next one.
 *
 * v4 chained background jobs (queueables). The quote edit is priced in Salesforce's own
 * background job, so our flow already starts deep in a chain, and this org allows only a
 * few levels: "System.AsyncException: Maximum stack depth has been reached".
 * v5 runs as ONE batch job instead (a batch starts its own fresh chain):
 *
 *   start()   Skip if the Opportunity already matches the quote (same product count and
 *             Amount), e.g. straight after Initiate Sync. Otherwise stop the sync
 *             (Opportunity.SyncedQuoteId = null): Salesforce won't let us delete products
 *             on a synced Opportunity (INVALID_OPERATION).
 *   execute() Delete the stale Opportunity products, 2,000 per chunk (handles 16,000).
 *   finish()  Turn the sync back on (SyncedQuoteId = quote), so the quote keeps showing
 *             Cancel Sync, then call Sync Quote to Opportunity (syncQuoteOpportunity,
 *             quoteId as a String) straight away to copy the current quote lines.
 *             Then a short check (only where the org allows another job) keeps the lock
 *             until the products match. The outcome goes into Re-sync Last Error.
 * Every step catches its own errors, so a failure is recorded and the lock is released.
 */
public with sharing class QuoteCleanResync implements Database.Batchable<SObject>, Database.Stateful {

    private static final String SYNC_ACTION = 'syncQuoteOpportunity';
    private static final String SYNC_INPUT  = 'quoteId';
    private static final Integer DELETE_CHUNK = 2000;   // batch maximum
    private static final Integer MAX_CHECKS = 3;        // follow-up checks, 1 minute apart

    public class Request {
        @InvocableVariable(required=true label='Quote ID')
        public Id quoteId;
    }

    @InvocableMethod(label='Clean Re-sync Quote to Opportunity'
                     description='Deletes the stale Opportunity products, then syncs the quote straight away.')
    public static void run(List<Request> requests) {
        for (Request r : requests) {
            try {
                Database.executeBatch(new QuoteCleanResync(r.quoteId), DELETE_CHUNK);
            } catch (Exception e) {
                releaseLock(r.quoteId, 'Could not start the re-sync: ' + e.getTypeName() + ': ' + e.getMessage());
            }
        }
    }

    // ---------------- Batch ----------------
    private Id quoteId;
    private Id oppId;
    private Boolean skip = false;
    private String err;

    public QuoteCleanResync(Id quoteId) { this.quoteId = quoteId; }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        try {
            Quote q = [SELECT Id, OpportunityId, TotalPrice, Opportunity.Amount, Opportunity.SyncedQuoteId
                       FROM Quote WHERE Id = :quoteId];
            oppId = q.OpportunityId;
            if (productCount(oppId) == lineCount(quoteId) && q.TotalPrice == q.Opportunity.Amount) {
                skip = true;                                                    // already in sync
            } else if (q.Opportunity.SyncedQuoteId != null) {
                update new Opportunity(Id = oppId, SyncedQuoteId = null);       // stop the sync so we can delete
            }
        } catch (Exception e) {
            err = 'Stopping the sync failed: ' + e.getTypeName() + ': ' + e.getMessage();
            skip = true;
        }
        if (skip) return Database.getQueryLocator([SELECT Id FROM OpportunityLineItem WHERE Id = null]);
        return Database.getQueryLocator([SELECT Id FROM OpportunityLineItem WHERE OpportunityId = :oppId]);
    }

    public void execute(Database.BatchableContext bc, List<SObject> scope) {
        for (Database.DeleteResult dr : Database.delete(scope, false)) {
            if (!dr.isSuccess() && err == null) err = 'Delete failed: ' + String.valueOf(dr.getErrors());
        }
    }

    public void finish(Database.BatchableContext bc) {
        if (skip || err != null) { releaseLock(quoteId, err); return; }
        try {
            update new Opportunity(Id = oppId, SyncedQuoteId = quoteId);       // turn the sync back on
            err = callSyncAction(quoteId);                                      // copy the current lines now
        } catch (Exception e) {
            err = 'Turning the sync back on failed: ' + e.getTypeName() + ': ' + e.getMessage();
        }
        if (err == null && canChain()) {
            try { System.enqueueJob(new CheckJob(quoteId, 1), 1); return; } catch (Exception e) { /* fall through */ }
        }
        releaseLock(quoteId, err);
    }

    // ---------------- Follow-up check (keeps the lock until the products match) ----------------
    public class CheckJob implements Queueable {
        private Id quoteId; private Integer attempt;
        public CheckJob(Id quoteId, Integer attempt) { this.quoteId = quoteId; this.attempt = attempt; }
        public void execute(QueueableContext ctx) {
            String outcome = null;
            try {
                Quote q = [SELECT Id, OpportunityId, IsSyncing FROM Quote WHERE Id = :quoteId];
                Integer lines = lineCount(quoteId), prods = productCount(q.OpportunityId);
                String counts = prods + ' Opportunity products for ' + lines + ' quote lines, IsSyncing=' + q.IsSyncing;
                if (prods == lines) {
                    outcome = q.IsSyncing ? null : 'Products match, but the quote is not syncing: ' + counts + '. Click Initiate Sync.';
                } else if (prods > lines) {
                    outcome = 'Duplicates: ' + counts;
                } else if (attempt < MAX_CHECKS && canChain()) {
                    try { System.enqueueJob(new CheckJob(quoteId, attempt + 1), 1); return; } catch (Exception e) { /* fall through */ }
                    outcome = 'Sync still running at the last check: ' + counts;
                } else {
                    outcome = 'Sync still running at the last check: ' + counts + ' (check the Opportunity again shortly)';
                }
            } catch (Exception e) {
                outcome = 'Check failed: ' + e.getTypeName() + ': ' + e.getMessage();
            }
            releaseLock(quoteId, outcome);
        }
    }

    // ---------------- Helpers ----------------
    private static String callSyncAction(Id quoteId) {
        Invocable.Action action = Invocable.Action.createStandardAction(SYNC_ACTION);
        action.setInvocationParameter(SYNC_INPUT, String.valueOf(quoteId));   // must be a String, not an Id
        for (Invocable.Action.Result res : action.invoke()) {
            if (!res.isSuccess()) return 'Sync action failed: ' + String.valueOf(res.getErrors());
        }
        return null;
    }

    private static Boolean canChain() {
        try {
            if (Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) return false;
            if (!AsyncInfo.hasMaxStackDepth()) return true;
            return AsyncInfo.getCurrentQueueableStackDepth() < AsyncInfo.getMaximumQueueableStackDepth();
        } catch (Exception e) {
            return true;   // the enqueue itself is in a try/catch, so worst case the check is skipped
        }
    }

    private static Integer lineCount(Id quoteId) { return [SELECT COUNT() FROM QuoteLineItem WHERE QuoteId = :quoteId]; }
    private static Integer productCount(Id oppId) { return [SELECT COUNT() FROM OpportunityLineItem WHERE OpportunityId = :oppId]; }

    // Release the lock and record the outcome (blank = worked). Never throws.
    // If the quote changed while this re-sync was running (Re-sync Pending ticked by step 1
    // of the flow), keep the lock and stamp a new request time instead: step 2 of the flow
    // sees that and starts the next re-sync straight away, so no edit is missed.
    public static void releaseLock(Id quoteId, String err) {
        Boolean pending = false;
        try { pending = [SELECT Resync_Pending__c FROM Quote WHERE Id = :quoteId].Resync_Pending__c; } catch (Exception e) { }
        Quote upd = new Quote(Id = quoteId, Resync_Last_Error__c = err == null ? null : err.left(32000));
        if (pending) {
            upd.Resync_Pending__c = false;
            upd.Resync_In_Progress__c = true;
            upd.Resync_Requested_At__c = DateTime.now();    // step 2 of the flow fires on this change
        } else {
            upd.Resync_In_Progress__c = false;
        }
        Database.SaveResult sr = Database.update(upd, false);
        if (!sr.isSuccess()) {
            // The flow ignores a lock older than 15 minutes, so a stuck lock clears itself.
            System.debug(LoggingLevel.ERROR, 'QuoteCleanResync: lock release failed: ' + sr.getErrors());
        }
        if (!pending) finalSync(quoteId);   // a pending re-sync syncs at its own end
    }

    // The update above is a write to the quote, so sync once more or Create Order shows E16.
    // Not recorded on the quote: writing the outcome there would block orders again.
    private static void finalSync(Id quoteId) {
        try {
            Quote q = [SELECT Id, Opportunity.SyncedQuoteId FROM Quote WHERE Id = :quoteId];
            if (q.Opportunity.SyncedQuoteId != quoteId) return;              // sync turned off: nothing to do
            Integer running = [SELECT COUNT() FROM AsyncOperationTracker WHERE ReferenceEntityId = :quoteId
                               AND JobType = 'QuoteToOpportunitySync' AND Status IN ('Submitted', 'InProgress')];
            if (running > 0) return;                                         // two syncs at once duplicate products
            String err = callSyncAction(quoteId);
            if (err != null) System.debug(LoggingLevel.ERROR, 'QuoteCleanResync: final sync failed: ' + err);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'QuoteCleanResync: final sync failed: ' + e.getTypeName() + ': ' + e.getMessage());
        }
    }
}
