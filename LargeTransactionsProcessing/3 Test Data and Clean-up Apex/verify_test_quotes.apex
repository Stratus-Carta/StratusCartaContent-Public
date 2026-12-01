// =====================================================================================
// Check the test quotes on one Account after loading: lines per quote, total and lowest
// Net Unit Price (0 means the lines lost their price), Large Deal flag, grand total,
// calculation status and sync. Run as Execute Anonymous. Filter the log on "###".
// =====================================================================================
Id accountId = '001XXXXXXXXXXXXXXX';   // <-- the test Account

for (AggregateResult r : [SELECT QuoteId q, Quote.Name qn, COUNT(Id) n, SUM(NetUnitPrice) net, MIN(NetUnitPrice) mn FROM QuoteLineItem WHERE Quote.AccountId = :accountId GROUP BY QuoteId, Quote.Name ORDER BY COUNT(Id)])
    System.debug(LoggingLevel.ERROR, '###' + String.valueOf(r.get('qn')).substringAfterLast('- ') + '|lines=' + r.get('n') + '|sumNet=' + r.get('net') + '|minNet=' + r.get('mn'));
for (Quote q : [SELECT Name, IsLargeDeal, GrandTotal, CalculationStatus, IsSyncing FROM Quote WHERE AccountId = :accountId ORDER BY Name])
    System.debug(LoggingLevel.ERROR, '###Q ' + q.Name.substringAfterLast('- ') + '|LD=' + q.IsLargeDeal + '|GT=' + q.GrandTotal + '|' + q.CalculationStatus + '|sync=' + q.IsSyncing);
