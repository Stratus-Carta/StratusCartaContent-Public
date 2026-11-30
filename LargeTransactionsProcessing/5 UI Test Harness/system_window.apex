// System side of one test step: every relevant record written for this quote / opportunity since the click.
// Output: ###<what>|<count>|<first Dubai>|<last Dubai>|<seconds from click to last>
Id qid = '<QID>';
DateTime t0 = <T0>;
DateTime t1 = <T1>;
static String fmt(DateTime d) { return d == null ? '-' : d.format('HH:mm:ss', 'Asia/Dubai'); }
static String secs(DateTime a, DateTime b) { return (a == null || b == null) ? '' : String.valueOf((b.getTime() - a.getTime()) / 1000); }
static void row(String what, Object n, DateTime f, DateTime l, DateTime t0) {
    if (n == null || (n instanceof Integer && (Integer) n == 0)) return;
    System.debug(LoggingLevel.ERROR, '###' + what + '|' + n + '|' + fmt(f) + '|' + fmt(l) + '|' + secs(t0, l));
}
Quote q = [SELECT Id, Name, OpportunityId, LastModifiedDate FROM Quote WHERE Id = :qid];
Id oppId = q.OpportunityId;
System.debug(LoggingLevel.ERROR, '###click|' + fmt(t0));

AggregateResult a = [SELECT COUNT(Id) n, MIN(LastModifiedDate) f, MAX(LastModifiedDate) l FROM QuoteLineItem WHERE QuoteId = :qid AND LastModifiedDate >= :t0 AND LastModifiedDate <= :t1];
row('Quote lines written', a.get('n'), (DateTime) a.get('f'), (DateTime) a.get('l'), t0);
if (q.LastModifiedDate >= t0 && q.LastModifiedDate <= t1) row('Quote header updated', 1, q.LastModifiedDate, q.LastModifiedDate, t0);

a = [SELECT COUNT(Id) n, MIN(CreatedDate) f, MAX(CreatedDate) l FROM OpportunityLineItem WHERE OpportunityId = :oppId AND CreatedDate >= :t0 AND CreatedDate <= :t1];
row('Opp products created', a.get('n'), (DateTime) a.get('f'), (DateTime) a.get('l'), t0);
a = [SELECT COUNT(Id) n, MIN(LastModifiedDate) f, MAX(LastModifiedDate) l FROM OpportunityLineItem WHERE OpportunityId = :oppId AND LastModifiedDate >= :t0 AND LastModifiedDate <= :t1 AND CreatedDate < :t0];
row('Opp products updated', a.get('n'), (DateTime) a.get('f'), (DateTime) a.get('l'), t0);
Opportunity o = [SELECT SyncedQuoteId, Amount, LastModifiedDate FROM Opportunity WHERE Id = :oppId];
if (o.LastModifiedDate >= t0 && o.LastModifiedDate <= t1) row('Opportunity updated (synced quote ' + (o.SyncedQuoteId == qid ? 'this quote' : String.valueOf(o.SyncedQuoteId)) + ', Amount ' + o.Amount + ')', 1, o.LastModifiedDate, o.LastModifiedDate, t0);

for (QuoteDocument d : [SELECT Name, CreatedDate FROM QuoteDocument WHERE QuoteId = :qid AND CreatedDate >= :t0 AND CreatedDate <= :t1])
    row('Quote document saved (' + d.Name + ')', 1, d.CreatedDate, d.CreatedDate, t0);

String nameLike = q.Name + '%';
for (Quote c : [SELECT Id, Name, CreatedDate FROM Quote WHERE Name LIKE :nameLike AND Id != :qid AND CreatedDate >= :t0 AND CreatedDate <= :t1]) {
    AggregateResult cl = [SELECT COUNT(Id) n, MAX(CreatedDate) l FROM QuoteLineItem WHERE QuoteId = :c.Id];
    row('Clone quote created (' + c.Name + ')', 1, c.CreatedDate, c.CreatedDate, t0);
    row('Clone quote lines created', cl.get('n'), c.CreatedDate, (DateTime) cl.get('l'), t0);
}
for (Order od : [SELECT Id, OrderNumber, CreatedDate FROM Order WHERE QuoteId = :qid AND CreatedDate >= :t0 AND CreatedDate <= :t1]) {
    AggregateResult oi = [SELECT COUNT(Id) n, MAX(CreatedDate) l FROM OrderItem WHERE OrderId = :od.Id];
    row('Order created (' + od.OrderNumber + ')', 1, od.CreatedDate, od.CreatedDate, t0);
    row('Order products created', oi.get('n'), od.CreatedDate, (DateTime) oi.get('l'), t0);
}
Set<Id> refs = new Set<Id>{ qid, oppId };
for (SObject j : Database.query('SELECT JobType, Status, CreatedDate, LastModifiedDate FROM AsyncOperationTracker WHERE ReferenceEntityId IN :refs AND CreatedDate >= :t0 AND CreatedDate <= :t1 ORDER BY CreatedDate'))
    row('Background job ' + j.get('JobType') + ' (' + j.get('Status') + ')', 1, (DateTime) j.get('CreatedDate'), (DateTime) j.get('LastModifiedDate'), t0);
for (RevenueTransactionErrorLog e : [SELECT ErrorCode, ErrorMessage, CreatedDate FROM RevenueTransactionErrorLog WHERE PrimaryRecordId IN :refs AND CreatedDate >= :t0 AND CreatedDate <= :t1])
    row('ERROR LOG ' + e.ErrorCode + ': ' + String.valueOf(e.ErrorMessage).abbreviate(120), 1, e.CreatedDate, e.CreatedDate, t0);
