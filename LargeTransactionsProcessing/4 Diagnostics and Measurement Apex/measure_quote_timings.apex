// =====================================================================================
// Revenue Cloud large-transaction test: timings from record timestamps
// Set quoteId, run as Execute Anonymous, filter the log on "###".
// Prints (1) a Dubai-time timeline of every timestamp it can find and (2) a results row.
//
// Timestamps are written when records are SAVED, not when you click. So each duration is
// "first write -> last write" and slightly understates the time you'd see on a stopwatch
// (it excludes queue wait before the first write). Lines Load Time can't be recorded
// this way; time it in the browser.
// =====================================================================================
Id quoteId = '0Q0XXXXXXXXXXXXXXX';   // <-- the quote
String TZ = 'Asia/Dubai';
List<String> timeline = new List<String>();

// ---------- Quote (discover status / sync / calc / datetime fields dynamically) ----------
Map<String, Schema.SObjectField> qf = Schema.SObjectType.Quote.fields.getMap();
List<String> cols = new List<String>{ 'Id', 'Name', 'OpportunityId', 'CreatedDate', 'LastModifiedDate' };
Set<String> skip = new Set<String>{ 'LastViewedDate', 'LastReferencedDate', 'SystemModstamp' };
for (Schema.SObjectField f : qf.values()) {
    Schema.DescribeFieldResult d = f.getDescribe();
    String n = d.getName();
    if (cols.contains(n) || skip.contains(n) || !d.isAccessible()) continue;
    if (n.containsIgnoreCase('Status') || n.containsIgnoreCase('Sync') || n.containsIgnoreCase('Calc')
        || n == 'LineItemCount' || d.getType() == Schema.DisplayType.DATETIME) cols.add(n);
}
SObject q = Database.query('SELECT ' + String.join(cols, ',') + ' FROM Quote WHERE Id = :quoteId');
Datetime quoteCreated = (Datetime) q.get('CreatedDate');
System.debug(LoggingLevel.ERROR, '### ===== QUOTE: ' + q.get('Name') + ' =====');
for (String c : cols) {
    Object v = q.get(c);
    if (v == null) continue;
    System.debug(LoggingLevel.ERROR, '###   ' + c + ' = ' + fmt(v, TZ));
    if (v instanceof Datetime) addEvt(timeline, (Datetime) v, 'Quote.' + c, TZ);
}

// ---------- Quote field history (only if history tracking is on) ----------
for (String parentFld : new List<String>{ 'QuoteId', 'ParentId' }) {
    try {
        for (SObject h : Database.query('SELECT Field, OldValue, NewValue, CreatedDate FROM QuoteHistory WHERE '
                + parentFld + ' = :quoteId ORDER BY CreatedDate')) {
            addEvt(timeline, (Datetime) h.get('CreatedDate'), 'Quote history: ' + h.get('Field') + ' '
                + h.get('OldValue') + ' -> ' + h.get('NewValue'), TZ);
        }
        break;
    } catch (Exception e) { /* history object/field not available */ }
}

// ---------- Quote lines -> Calculation ----------
AggregateResult qa = [SELECT COUNT(Id) n, MIN(CreatedDate) c1, MAX(CreatedDate) c2,
                             MIN(LastModifiedDate) m1, MAX(LastModifiedDate) m2
                      FROM QuoteLineItem WHERE QuoteId = :quoteId];
Integer lineCount = (Integer) qa.get('n');
Datetime qliC1 = (Datetime) qa.get('c1'), qliC2 = (Datetime) qa.get('c2');
Datetime qliM1 = (Datetime) qa.get('m1'), qliM2 = (Datetime) qa.get('m2');
addEvt(timeline, qliC1, 'Quote lines: first created', TZ);
addEvt(timeline, qliC2, 'Quote lines: last created', TZ);
addEvt(timeline, qliM1, 'Quote lines: first modified', TZ);
addEvt(timeline, qliM2, 'Quote lines: last modified', TZ);

Long calcSecs = null;
String calcNote = '';
if (qliM1 != null && qliC2 != null && qliM1 > qliC2) {
    calcSecs = secs(qliM1, qliM2);
} else if (qliM2 != null && qliC2 != null && qliM2 > qliC2) {
    calcSecs = secs(qliC2, qliM2);
    calcNote = ' (some lines unchanged since creation; measured from last create)';
} else {
    calcNote = ' (lines not modified after creation, so no calculation detected)';
}

// ---------- Opportunity sync ----------
Id oppId = (Id) q.get('OpportunityId');
Opportunity opp = [SELECT Id, Name, SyncedQuoteId, LastModifiedDate FROM Opportunity WHERE Id = :oppId];
AggregateResult oa = [SELECT COUNT(Id) n, MIN(CreatedDate) c1, MAX(CreatedDate) c2, MAX(LastModifiedDate) m2
                      FROM OpportunityLineItem WHERE OpportunityId = :oppId];
Integer oliCount = (Integer) oa.get('n');
Datetime oliC1 = (Datetime) oa.get('c1'), oliC2 = (Datetime) oa.get('c2'), oliM2 = (Datetime) oa.get('m2');
addEvt(timeline, opp.LastModifiedDate, 'Opportunity.LastModifiedDate', TZ);
addEvt(timeline, oliC1, 'Opp products: first created', TZ);
addEvt(timeline, oliC2, 'Opp products: last created', TZ);
addEvt(timeline, oliM2, 'Opp products: last modified', TZ);
Datetime syncStart = oliC1;
try {
    for (OpportunityFieldHistory h : [SELECT Field, OldValue, NewValue, CreatedDate FROM OpportunityFieldHistory
                                      WHERE OpportunityId = :oppId AND CreatedDate >= :quoteCreated ORDER BY CreatedDate]) {
        addEvt(timeline, h.CreatedDate, 'Opp history: ' + h.Field + ' ' + h.OldValue + ' -> ' + h.NewValue, TZ);
        if (String.valueOf(h.Field).containsIgnoreCase('Sync') && (syncStart == null || h.CreatedDate < syncStart)) syncStart = h.CreatedDate;
    }
} catch (Exception e) { }
// Two separate sync events can exist:
//  (a) initial sync  = when you clicked Start Sync: opp products are CREATED   -> first..last created
//  (b) re-sync after calculation: opp products are UPDATED -> quote lines last modified .. opp last modified
Datetime quoteLmd = (Datetime) q.get('LastModifiedDate');
Long initialSyncSecs = (oliCount > 0) ? secs(oliC1, oliC2) : null;
Datetime resyncEnd = maxDt(oliM2, opp.LastModifiedDate);
Long resyncSecs = (qliM2 != null && resyncEnd != null && resyncEnd >= qliM2 && oliM2 != null && oliM2 > oliC2)
    ? secs(qliM2, resyncEnd) : null;
Long quoteToOppSecs = secs(quoteLmd, opp.LastModifiedDate);   // Quote LMD -> Opp LMD
Long syncSecs = resyncSecs != null ? resyncSecs : initialSyncSecs;
String syncNote = opp.SyncedQuoteId == quoteId
    ? (' | initial sync (opp products created): ' + show(initialSyncSecs)
       + ' | re-sync after calc (quote lines last modified -> opp last modified): ' + show(resyncSecs)
       + ' | Quote LMD -> Opp LMD: ' + (quoteToOppSecs == null ? 'n/a' : (quoteToOppSecs < 0 ? 'quote edited after opp' : show(quoteToOppSecs)))
       + ' | ' + oliCount + ' opp products')
    : ' (quote is not the synced quote)';

// ---------- CLM document generation ----------
// The generated file's CreatedDate is the END. The START is the doc gen request, which we look for
// in DocumentGenerationProcess within 15 min before the file (no filter on ReferenceObject, since
// CLM may reference a different record than the quote).
Long docSecs = null;
String docNote = ' (file found, but no doc gen request record found for the start time; use a stopwatch)';
Datetime latestFile = null;
String latestFileTitle = null;
for (ContentDocumentLink l : [SELECT ContentDocument.Title, ContentDocument.CreatedDate FROM ContentDocumentLink
                              WHERE LinkedEntityId = :quoteId ORDER BY ContentDocument.CreatedDate]) {
    addEvt(timeline, l.ContentDocument.CreatedDate, 'File attached: ' + l.ContentDocument.Title, TZ);
    latestFile = l.ContentDocument.CreatedDate;
    latestFileTitle = l.ContentDocument.Title;
}
if (latestFile == null) {
    docNote = ' (no file on the quote)';
} else {
    Datetime winStart = latestFile.addMinutes(-15), winEnd = latestFile.addMinutes(1);
    try {
        for (SObject d : Database.query('SELECT Id, Status, Type, ReferenceObject, CreatedDate, LastModifiedDate '
                + 'FROM DocumentGenerationProcess WHERE CreatedDate >= :winStart AND CreatedDate <= :winEnd ORDER BY CreatedDate')) {
            Datetime c = (Datetime) d.get('CreatedDate'), m = (Datetime) d.get('LastModifiedDate');
            addEvt(timeline, c, 'DocGen requested: type=' + d.get('Type') + ' ref=' + d.get('ReferenceObject') + ' (' + d.get('Id') + ')', TZ);
            addEvt(timeline, m, 'DocGen last update: status=' + d.get('Status'), TZ);
            docSecs = secs(c, maxDt(m, latestFile));
            docNote = ' (doc gen request -> "' + latestFileTitle + '" created, status ' + d.get('Status') + ')';
        }
    } catch (Exception e) { docNote = ' (file found; DocumentGenerationProcess not queryable: ' + e.getMessage() + ')'; }
}

// ---------- Output ----------
timeline.sort();
System.debug(LoggingLevel.ERROR, '### ===== TIMELINE (' + TZ + ') =====');
for (String t : timeline) System.debug(LoggingLevel.ERROR, '###   ' + t);

System.debug(LoggingLevel.ERROR, '### ===== RESULT ROW =====');
System.debug(LoggingLevel.ERROR, '### Lines: ' + lineCount);
System.debug(LoggingLevel.ERROR, '### Lines Load Time: manual (time it in the browser)');
System.debug(LoggingLevel.ERROR, '### Calculation Time: ' + show(calcSecs) + calcNote);
System.debug(LoggingLevel.ERROR, '### Opportunity Sync Time: ' + show(syncSecs) + syncNote);
System.debug(LoggingLevel.ERROR, '### CLM Doc Gen Time: ' + show(docSecs) + docNote);

// ---------- helpers ----------
static Long secs(Datetime a, Datetime b) {
    return (a == null || b == null) ? null : (b.getTime() - a.getTime()) / 1000;
}
static String show(Long s) {
    return s == null ? 'n/a' : (s <= 0 ? '<1 s' : s + ' s');
}
static Datetime maxDt(Datetime a, Datetime b) {
    if (a == null) return b;
    if (b == null) return a;
    return a > b ? a : b;
}
static String fmt(Object v, String tz) {
    return (v instanceof Datetime) ? ((Datetime) v).format('yyyy-MM-dd HH:mm:ss', tz) : String.valueOf(v);
}
static void addEvt(List<String> tl, Datetime dt, String label, String tz) {
    if (dt != null) tl.add(dt.format('yyyy-MM-dd HH:mm:ss', tz) + ' | ' + label);
}
