// =====================================================================================
// Re-sync health check for one quote: lines vs Opportunity products, totals, and the
// re-sync lock fields. Products should equal lines and Amount should equal the quote total
// once the re-sync has finished (about 1-4 minutes after the edit, by size).
// Run as Execute Anonymous. Filter the log on "###".
// =====================================================================================
Id quoteId = '0Q0XXXXXXXXXXXXXXX';   // <-- the quote

Quote x = [SELECT Name, OpportunityId, IsSyncing, Resync_In_Progress__c, Resync_Pending__c, Resync_Requested_At__c,
                  Resync_Last_Error__c, TotalPrice, Opportunity.Amount, Opportunity.SyncedQuoteId
           FROM Quote WHERE Id = :quoteId];
Integer lines = [SELECT COUNT() FROM QuoteLineItem WHERE QuoteId = :quoteId];
Integer prods = [SELECT COUNT() FROM OpportunityLineItem WHERE OpportunityId = :x.OpportunityId];
System.debug(LoggingLevel.ERROR, '### ' + x.Name);
System.debug(LoggingLevel.ERROR, '### Quote lines ' + lines + ' | Opportunity products ' + prods
    + (prods == lines ? ' (match)' : (prods > lines ? ' (DUPLICATES)' : ' (sync not finished or failed)')));
System.debug(LoggingLevel.ERROR, '### Quote total ' + x.TotalPrice + ' | Opportunity Amount ' + x.Opportunity.Amount);
System.debug(LoggingLevel.ERROR, '### IsSyncing ' + x.IsSyncing + ' | Opportunity synced quote is this quote: ' + (x.Opportunity.SyncedQuoteId == quoteId));
System.debug(LoggingLevel.ERROR, '### Lock (Re-sync In Progress) ' + x.Resync_In_Progress__c + ' | Pending ' + x.Resync_Pending__c
    + ' | Requested At ' + (x.Resync_Requested_At__c == null ? '-' : x.Resync_Requested_At__c.format('dd/MM HH:mm:ss', 'Asia/Dubai') + ' Dubai'));
System.debug(LoggingLevel.ERROR, '### Last outcome: ' + (String.isBlank(x.Resync_Last_Error__c) ? 'OK (blank)' : x.Resync_Last_Error__c));
for (SObject j : Database.query('SELECT JobType, Status, CreatedDate FROM AsyncOperationTracker WHERE ReferenceEntityId = :quoteId ORDER BY CreatedDate DESC LIMIT 5'))
    System.debug(LoggingLevel.ERROR, '### Job ' + j.get('JobType') + ' ' + j.get('Status') + ' ' + ((DateTime) j.get('CreatedDate')).format('dd/MM HH:mm:ss', 'Asia/Dubai'));
