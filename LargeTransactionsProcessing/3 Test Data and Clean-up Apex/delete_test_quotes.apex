// =====================================================================================
// Deletes a set of test quotes and everything on them: orders and order products, quote lines,
// quote documents, quotes and their Opportunities. Matches Opportunities by name on one Account.
// Large quotes take several runs: rerun until the log says DONE. Start with DRY = true (counts only).
// Run as Execute Anonymous. Filter the log on "###".
// =====================================================================================
Boolean DRY = true;                                   // true = only count; false = delete
Id acc = '001XXXXXXXXXXXXXXX';                       // <-- the test Account
String pat = 'Test Quote Line Counts W27 Pass2 Settings On CLAUDE - %';   // <-- Opportunity names to delete (LIKE)
List<Opportunity> opps = [SELECT Id, Name FROM Opportunity WHERE AccountId = :acc AND Name LIKE :pat];
String KEEP = 'PST';                                   // safety: stop if a name containing this matches
for (Opportunity o : opps) if (KEEP != null && o.Name.contains(KEEP)) throw new IllegalArgumentException('Matched a record to keep: ' + o.Name);
Set<Id> oppIds = new Map<Id, Opportunity>(opps).keySet();
Set<Id> qIds = new Map<Id, Quote>([SELECT Id FROM Quote WHERE OpportunityId IN :oppIds]).keySet();
Integer lines = [SELECT COUNT() FROM QuoteLineItem WHERE QuoteId IN :qIds];
List<Order> ords = [SELECT Id, OrderNumber, Status FROM Order WHERE QuoteId IN :qIds];
Integer olines = [SELECT COUNT() FROM OrderItem WHERE OrderId IN :ords];
Integer docs = [SELECT COUNT() FROM QuoteDocument WHERE QuoteId IN :qIds];
Integer oppLines = [SELECT COUNT() FROM OpportunityLineItem WHERE OpportunityId IN :oppIds];
System.debug(LoggingLevel.ERROR, '###before: opps ' + opps.size() + ', quotes ' + qIds.size() + ', quote lines ' + lines + ', orders ' + ords.size() + ' (' + olines + ' items), docs ' + docs + ', opp products ' + oppLines);
if (DRY) return;
if (!ords.isEmpty()) { delete [SELECT Id FROM OrderItem WHERE OrderId IN :ords]; delete ords; }
List<QuoteLineItem> batch = [SELECT Id FROM QuoteLineItem WHERE QuoteId IN :qIds LIMIT 9000];
if (!batch.isEmpty()) { delete batch; System.debug(LoggingLevel.ERROR, '###deleted ' + batch.size() + ' quote lines, NOT DONE'); return; }
delete [SELECT Id FROM QuoteDocument WHERE QuoteId IN :qIds];
delete [SELECT Id FROM Quote WHERE Id IN :qIds];
delete opps;
System.debug(LoggingLevel.ERROR, '###DONE: deleted quotes and opportunities. Remaining on account: '
    + [SELECT COUNT() FROM Opportunity WHERE AccountId = :acc] + ' opps, ' + [SELECT COUNT() FROM Quote WHERE AccountId = :acc] + ' quotes');
