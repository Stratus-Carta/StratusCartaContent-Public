// =====================================================================================
// Everything that happened to one quote and its Opportunity, in Dubai time: last changes,
// background jobs (AsyncOperationTracker), Revenue Transaction Error Logs and field history.
// Used to trace E16 and the re-sync. Run as Execute Anonymous. Filter the log on "###".
// =====================================================================================
Id qid = '0Q0XXXXXXXXXXXXXXX';   // <-- the quote
Quote q = [SELECT OpportunityId, LastModifiedDate, IsSyncing, Resync_Last_Error__c, Resync_Requested_At__c FROM Quote WHERE Id = :qid];
System.debug(LoggingLevel.ERROR, '###quote mod ' + q.LastModifiedDate.format('HH:mm:ss','Asia/Dubai') + ' syncing=' + q.IsSyncing + ' lastErr=' + q.Resync_Last_Error__c + ' reqAt=' + q.Resync_Requested_At__c);
Opportunity o = [SELECT SyncedQuoteId, Amount, LastModifiedDate FROM Opportunity WHERE Id = :q.OpportunityId];
System.debug(LoggingLevel.ERROR, '###opp synced=' + o.SyncedQuoteId + ' amount=' + o.Amount + ' mod ' + o.LastModifiedDate.format('HH:mm:ss','Asia/Dubai'));
Set<Id> refs = new Set<Id>{ qid, q.OpportunityId };
for (AsyncOperationTracker a : [SELECT AsyncOperationNumber, JobType, Status, ReferenceEntityId, CreatedDate, LastModifiedDate FROM AsyncOperationTracker WHERE ReferenceEntityId IN :refs ORDER BY CreatedDate])
    System.debug(LoggingLevel.ERROR, '###aot ' + a.AsyncOperationNumber + ' ' + a.JobType + ' ' + a.Status + ' ref=' + (a.ReferenceEntityId == qid ? 'quote' : 'opp') + ' ' + a.CreatedDate.format('HH:mm:ss','Asia/Dubai') + '-' + a.LastModifiedDate.format('HH:mm:ss','Asia/Dubai'));
for (RevenueTransactionErrorLog e : [SELECT ErrorCode, ErrorMessage, CreatedDate, PrimaryRecordId FROM RevenueTransactionErrorLog WHERE PrimaryRecordId IN :refs ORDER BY CreatedDate])
    System.debug(LoggingLevel.ERROR, '###err ' + e.CreatedDate.format('HH:mm:ss','Asia/Dubai') + ' ' + e.ErrorCode + ' ' + String.valueOf(e.ErrorMessage).abbreviate(300));
for (QuoteHistory h : [SELECT Field, OldValue, NewValue, CreatedDate FROM QuoteHistory WHERE QuoteId = :qid ORDER BY CreatedDate])
    System.debug(LoggingLevel.ERROR, '###hist ' + h.CreatedDate.format('HH:mm:ss','Asia/Dubai') + ' ' + h.Field + ' ' + h.OldValue + ' -> ' + h.NewValue);
