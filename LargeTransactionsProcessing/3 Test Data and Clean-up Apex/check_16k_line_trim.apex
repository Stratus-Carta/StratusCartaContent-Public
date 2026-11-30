// =====================================================================================
// Did Salesforce trim the 16,000-line Large Deal quote back to 15,000 lines?
// Deleted quote lines stay in the Recycle Bin for 15 days, so this checks:
//   - live lines vs deleted lines (ALL ROWS)
//   - when the deleted lines were deleted, and by whom
//   - which line numbers were deleted ("PST load line N of 16000" descriptions)
//   - background jobs and error logs on the quote around that time
// Run as Execute Anonymous. Filter the log on "###".
// =====================================================================================

Id quoteId = '0Q0XXXXXXXXXXXXXXX';   // the 16,000-line Large Deal quote

Quote q = [SELECT Id, Name, IsLargeDeal, CalculationStatus, CreatedDate, LastModifiedDate FROM Quote WHERE Id = :quoteId];
System.debug(LoggingLevel.ERROR, '### ' + q.Name + ' | IsLargeDeal=' + q.IsLargeDeal + ' | ' + q.CalculationStatus
    + ' | created ' + q.CreatedDate.format('yyyy-MM-dd HH:mm:ss', 'Asia/Dubai'));

// ---- live vs deleted ----
AggregateResult live = [SELECT COUNT(Id) n, MIN(CreatedDate) f, MAX(CreatedDate) l FROM QuoteLineItem WHERE QuoteId = :quoteId];
System.debug(LoggingLevel.ERROR, '### Live lines: ' + live.get('n') + ' | created ' + fmt((DateTime) live.get('f')) + ' to ' + fmt((DateTime) live.get('l')));

List<AggregateResult> del = [SELECT COUNT(Id) n, MIN(LastModifiedDate) f, MAX(LastModifiedDate) l, LastModifiedById who
                             FROM QuoteLineItem WHERE QuoteId = :quoteId AND IsDeleted = true
                             GROUP BY LastModifiedById ALL ROWS];
if (del.isEmpty()) System.debug(LoggingLevel.ERROR, '### Deleted lines in the Recycle Bin: none (either never created, or deleted more than 15 days ago / emptied)');
for (AggregateResult a : del) {
    Id who = (Id) a.get('who');
    String name = [SELECT Name FROM User WHERE Id = :who].Name;
    System.debug(LoggingLevel.ERROR, '### Deleted lines: ' + a.get('n') + ' | deleted between ' + fmt((DateTime) a.get('f')) + ' and '
        + fmt((DateTime) a.get('l')) + ' | by ' + name);
}

// ---- which line numbers? (descriptions from the PST test-data script) ----
Integer liveMax = 0, liveMin = 999999, delMin = 999999, delMax = 0, delCount = 0;
for (QuoteLineItem l : [SELECT Description, IsDeleted FROM QuoteLineItem WHERE QuoteId = :quoteId AND Description LIKE 'PST load line %' ALL ROWS]) {
    Matcher m = Pattern.compile('PST load line (\\d+) of').matcher(l.Description);
    if (!m.find()) continue;
    Integer n = Integer.valueOf(m.group(1));
    if (l.IsDeleted) { delCount++; delMin = Math.min(delMin, n); delMax = Math.max(delMax, n); }
    else { liveMin = Math.min(liveMin, n); liveMax = Math.max(liveMax, n); }
}
System.debug(LoggingLevel.ERROR, '### Live line numbers: ' + liveMin + '–' + liveMax);
if (delCount > 0) System.debug(LoggingLevel.ERROR, '### Deleted line numbers: ' + delMin + '–' + delMax + ' (' + delCount + ' lines)');

// ---- background jobs and errors on the quote ----
Set<String> f = Schema.getGlobalDescribe().get('AsyncOperationTracker').getDescribe().fields.getMap().keySet();
List<String> cols = new List<String>{ 'CreatedDate', 'LastModifiedDate' };
for (String c : new List<String>{ 'jobtype', 'status' }) if (f.contains(c)) cols.add(c);
List<String> refs = new List<String>{ String.valueOf(quoteId), String.valueOf(quoteId).left(15) };
System.debug(LoggingLevel.ERROR, '### Background jobs on the quote (latest 25):');
List<SObject> jobs = Database.query('SELECT ' + String.join(cols, ',') + ' FROM AsyncOperationTracker WHERE ReferenceEntityId IN :refs ORDER BY CreatedDate DESC LIMIT 25');
for (Integer i = jobs.size() - 1; i >= 0; i--) {
    SObject j = jobs[i];
    System.debug(LoggingLevel.ERROR, '###   ' + fmt((DateTime) j.get('CreatedDate')) + ' → ' + fmt((DateTime) j.get('LastModifiedDate'))
        + ' | ' + (f.contains('jobtype') ? j.get('JobType') : '') + ' | ' + (f.contains('status') ? j.get('Status') : ''));
}
for (SObject e : Database.query('SELECT CreatedDate, ErrorCode, ErrorMessage FROM RevenueTransactionErrorLog WHERE PrimaryRecordId = :quoteId ORDER BY CreatedDate DESC LIMIT 10')) {
    System.debug(LoggingLevel.ERROR, '### Error log ' + fmt((DateTime) e.get('CreatedDate')) + ' | ' + e.get('ErrorCode') + ' | ' + e.get('ErrorMessage'));
}

static String fmt(DateTime d) { return d == null ? '-' : d.format('yyyy-MM-dd HH:mm:ss', 'Asia/Dubai'); }
