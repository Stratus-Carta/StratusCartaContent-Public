// =====================================================================================
// Why is the Opportunity Amount double the syncing Quote's amount?
// Checks one quote: line counts on both sides, whether Opportunity products are doubled,
// when each batch of Opportunity products was created, and the background jobs around them.
// Run as Execute Anonymous. Filter the log on "###".
// =====================================================================================

Id quoteId = '0Q0XXXXXXXXXXXXXXX';   // <-- a quote whose Opportunity Amount is doubled

Quote q = [SELECT Id, Name, OpportunityId, IsSyncing, TotalPrice, GrandTotal, LastModifiedDate,
                  Opportunity.Amount, Opportunity.SyncedQuoteId, Opportunity.LastModifiedDate
           FROM Quote WHERE Id = :quoteId];
Id oppId = q.OpportunityId;
Integer qli = [SELECT COUNT() FROM QuoteLineItem WHERE QuoteId = :quoteId];
Integer oli = [SELECT COUNT() FROM OpportunityLineItem WHERE OpportunityId = :oppId];

System.debug(LoggingLevel.ERROR, '### ' + q.Name + ' | IsSyncing=' + q.IsSyncing + ' | Opp.SyncedQuoteId=' + q.Opportunity.SyncedQuoteId);
System.debug(LoggingLevel.ERROR, '### Quote TotalPrice=' + q.TotalPrice + ' | Opp Amount=' + q.Opportunity.Amount);
System.debug(LoggingLevel.ERROR, '### Quote lines=' + qli + ' | Opportunity products=' + oli
    + (oli == 2 * qli ? '  <-- exactly double: every quote line was synced twice' : ''));

// Opportunity products created per minute: two separate waves = two syncs that each added a full set
System.debug(LoggingLevel.ERROR, '### Opportunity products by creation minute (Dubai time):');
Map<String, Integer> byMinute = new Map<String, Integer>();
List<String> order = new List<String>();
for (OpportunityLineItem l : [SELECT CreatedDate FROM OpportunityLineItem WHERE OpportunityId = :oppId ORDER BY CreatedDate]) {
    String k = l.CreatedDate.format('yyyy-MM-dd HH:mm', 'Asia/Dubai');
    if (!byMinute.containsKey(k)) { byMinute.put(k, 0); order.add(k); }
    byMinute.put(k, byMinute.get(k) + 1);
}
for (String k : order) System.debug(LoggingLevel.ERROR, '###   ' + k + '  ' + byMinute.get(k));

// Background jobs on this quote (pricing and sync), same window
Schema.SObjectType t = Schema.getGlobalDescribe().get('AsyncOperationTracker');
if (t != null) {
    Set<String> f = t.getDescribe().fields.getMap().keySet();
    List<String> cols = new List<String>{ 'Id', 'CreatedDate', 'LastModifiedDate' };
    for (String c : new List<String>{ 'jobtype', 'status', 'referenceentityid' }) if (f.contains(c)) cols.add(c);
    DateTime since = DateTime.now().addDays(-3);
    System.debug(LoggingLevel.ERROR, '### Background jobs in the last 3 days for this quote or Opportunity:');
    for (SObject j : Database.query('SELECT ' + String.join(cols, ',') + ' FROM AsyncOperationTracker WHERE CreatedDate >= :since ORDER BY CreatedDate')) {
        String ref = f.contains('referenceentityid') ? String.valueOf(j.get('ReferenceEntityId')) : null;
        if (ref != null && ref != String.valueOf(quoteId) && ref != String.valueOf(oppId)
            && !ref.startsWith(String.valueOf(quoteId).left(15)) && !ref.startsWith(String.valueOf(oppId).left(15))) continue;
        System.debug(LoggingLevel.ERROR, '###   ' + ((DateTime) j.get('CreatedDate')).format('HH:mm:ss', 'Asia/Dubai')
            + ' -> ' + ((DateTime) j.get('LastModifiedDate')).format('HH:mm:ss', 'Asia/Dubai')
            + ' | ' + (f.contains('jobtype') ? j.get('JobType') : '') + ' | ' + (f.contains('status') ? j.get('Status') : ''));
    }
}
