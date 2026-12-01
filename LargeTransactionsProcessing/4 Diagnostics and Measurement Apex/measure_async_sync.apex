// =====================================================================================
// Winter '27 background (async) Opportunity sync timing
// Run as Execute Anonymous AFTER clicking "Initiate Sync". Filter the log on "###".
//
// How to use:
//  1. Note the time on your clock when you click Initiate Sync (Dubai time) and put it
//     in clickTimeDubai below. Keep your stopwatch for "screen frees up" as before.
//  2. Run this script. If it says the sync is still running, run it again in a minute.
//  3. When it says COMPLETE, record "Background sync time" in the results table.
//
// It reads:
//  - Quote / Opportunity sync fields and the quote's line count
//  - Opportunity products (count, first/last created, last modified)
//  - AsyncOperationTracker jobs you started recently (background jobs), flagging any
//    that reference this quote or opportunity
// =====================================================================================

// ---------------- CONFIG ----------------
Id quoteId            = '0Q0XXXXXXXXXXXXXXX';   // <-- the quote you synced
String clickTimeDubai = '';                     // e.g. '2026-10-16 10:15:30'; leave blank if not noted
Integer lookbackHours = 6;                      // how far back to look for background jobs
String TZ = 'Asia/Dubai';
// ----------------------------------------

Datetime clickTime = String.isBlank(clickTimeDubai) ? null : Datetime.valueOfGmt(clickTimeDubai).addHours(-4); // Dubai = UTC+4

// ---------- Quote ----------
Map<String, Schema.SObjectField> qf = Schema.SObjectType.Quote.fields.getMap();
List<String> qCols = new List<String>{ 'Id', 'Name', 'OpportunityId', 'LastModifiedDate' };
for (Schema.SObjectField f : qf.values()) {
    Schema.DescribeFieldResult d = f.getDescribe();
    String n = d.getName();
    if (qCols.contains(n) || !d.isAccessible()) continue;
    if (n.containsIgnoreCase('Sync') || n.containsIgnoreCase('Calc') || n.containsIgnoreCase('Large')) qCols.add(n);
}
SObject q = Database.query('SELECT ' + String.join(qCols, ',') + ' FROM Quote WHERE Id = :quoteId');
Id oppId = (Id) q.get('OpportunityId');
Integer qliCount = [SELECT COUNT() FROM QuoteLineItem WHERE QuoteId = :quoteId];

System.debug(LoggingLevel.ERROR, '### ===== QUOTE: ' + q.get('Name') + ' (' + qliCount + ' lines) =====');
for (String c : qCols) if (q.get(c) != null) System.debug(LoggingLevel.ERROR, '###   ' + c + ' = ' + fmt(q.get(c), TZ));

// ---------- Opportunity + products ----------
Opportunity opp = [SELECT Id, Name, SyncedQuoteId, LastModifiedDate FROM Opportunity WHERE Id = :oppId];
AggregateResult oa = [SELECT COUNT(Id) n, MIN(CreatedDate) c1, MAX(CreatedDate) c2, MAX(LastModifiedDate) m2
                      FROM OpportunityLineItem WHERE OpportunityId = :oppId];
Integer oliCount = (Integer) oa.get('n');
Datetime oliC1 = (Datetime) oa.get('c1'), oliC2 = (Datetime) oa.get('c2'), oliM2 = (Datetime) oa.get('m2');

System.debug(LoggingLevel.ERROR, '### ===== OPPORTUNITY: ' + opp.Name + ' =====');
System.debug(LoggingLevel.ERROR, '###   SyncedQuoteId = ' + opp.SyncedQuoteId + (opp.SyncedQuoteId == quoteId ? ' (this quote)' : ' (NOT this quote)'));
System.debug(LoggingLevel.ERROR, '###   LastModifiedDate = ' + fmt(opp.LastModifiedDate, TZ));
System.debug(LoggingLevel.ERROR, '###   Opp products: ' + oliCount + ' of ' + qliCount + ' quote lines');
System.debug(LoggingLevel.ERROR, '###   First created: ' + fmt(oliC1, TZ) + ' | last created: ' + fmt(oliC2, TZ) + ' | last modified: ' + fmt(oliM2, TZ));

// ---------- Background jobs (AsyncOperationTracker) ----------
Datetime earliestRelatedJob = null;
Datetime latestRelatedJobEnd = null;
Schema.SObjectType trackerType = Schema.getGlobalDescribe().get('AsyncOperationTracker');
if (trackerType == null) {
    System.debug(LoggingLevel.ERROR, '### AsyncOperationTracker not available to this user; skipping background jobs.');
} else {
    List<String> tCols = new List<String>();
    for (Schema.SObjectField f : trackerType.getDescribe().fields.getMap().values()) {
        Schema.DescribeFieldResult d = f.getDescribe();
        if (!d.isAccessible()) continue;
        Schema.DisplayType t = d.getType();
        if (t == Schema.DisplayType.STRING || t == Schema.DisplayType.PICKLIST || t == Schema.DisplayType.REFERENCE
            || t == Schema.DisplayType.ID || t == Schema.DisplayType.DATETIME || t == Schema.DisplayType.INTEGER
            || t == Schema.DisplayType.DOUBLE || t == Schema.DisplayType.BOOLEAN || t == Schema.DisplayType.TEXTAREA) {
            String n = d.getName();
            if (n != 'LastViewedDate' && n != 'LastReferencedDate' && n != 'SystemModstamp') tCols.add(n);
        }
    }
    Datetime since = Datetime.now().addHours(-lookbackHours);
    Id uid = UserInfo.getUserId();
    List<SObject> jobs = Database.query('SELECT ' + String.join(tCols, ',') + ' FROM AsyncOperationTracker'
        + ' WHERE CreatedDate >= :since AND CreatedById = :uid ORDER BY CreatedDate DESC LIMIT 50');
    String q15 = String.valueOf(quoteId).left(15), o15 = String.valueOf(oppId).left(15);

    System.debug(LoggingLevel.ERROR, '### ===== YOUR BACKGROUND JOBS, LAST ' + lookbackHours + ' H (' + jobs.size() + ') =====');
    for (SObject j : jobs) {
        Boolean related = false;
        List<String> detail = new List<String>();
        for (String c : tCols) {
            Object v = j.get(c);
            if (v == null) continue;
            String s = String.valueOf(v);
            if (s.contains(q15) || s.contains(o15)) related = true;
            if (c != 'Id' && c != 'CreatedDate' && c != 'LastModifiedDate' && c != 'CreatedById' && c != 'LastModifiedById' && c != 'OwnerId') {
                detail.add(c + '=' + (v instanceof Datetime ? fmt(v, TZ) : s.left(150)));
            }
        }
        Datetime c1 = (Datetime) j.get('CreatedDate'), m1 = (Datetime) j.get('LastModifiedDate');
        System.debug(LoggingLevel.ERROR, '### ' + (related ? '>> RELATED ' : '   ') + fmt(c1, TZ) + ' -> ' + fmt(m1, TZ)
            + ' (' + show(secs(c1, m1)) + ') ' + j.get('Id') + ' | ' + String.join(detail, ' | '));
        if (related) {
            if (earliestRelatedJob == null || c1 < earliestRelatedJob) earliestRelatedJob = c1;
            if (latestRelatedJobEnd == null || m1 > latestRelatedJobEnd) latestRelatedJobEnd = m1;
        }
    }
}

// ---------- Result ----------
Boolean complete = (opp.SyncedQuoteId == quoteId) && oliCount >= qliCount && qliCount > 0;
Datetime syncEnd = maxDt(maxDt(oliC2, oliM2), latestRelatedJobEnd);
Datetime syncStart = clickTime != null ? clickTime : (earliestRelatedJob != null ? earliestRelatedJob : oliC1);
String startSource = clickTime != null ? 'your click time' : (earliestRelatedJob != null ? 'first related background job' : 'first opp product created');

System.debug(LoggingLevel.ERROR, '### ===== RESULT =====');
if (!complete) {
    System.debug(LoggingLevel.ERROR, '### STILL RUNNING (or not synced): ' + oliCount + ' of ' + qliCount
        + ' opp products so far. Run this script again in a minute.');
} else {
    System.debug(LoggingLevel.ERROR, '### COMPLETE: ' + oliCount + ' opp products for ' + qliCount + ' quote lines');
}
System.debug(LoggingLevel.ERROR, '### Background sync time: ' + show(secs(syncStart, syncEnd))
    + ' (from ' + startSource + ' ' + fmt(syncStart, TZ) + ' to last opp product write ' + fmt(syncEnd, TZ) + ')');
if (clickTime == null) {
    System.debug(LoggingLevel.ERROR, '### Tip: set clickTimeDubai to the time you clicked Initiate Sync for the most accurate figure.');
}

// ---------- helpers ----------
static Long secs(Datetime a, Datetime b) { return (a == null || b == null) ? null : (b.getTime() - a.getTime()) / 1000; }
static String show(Long s) { return s == null ? 'n/a' : (s <= 0 ? '<1 s' : s + ' s'); }
static Datetime maxDt(Datetime a, Datetime b) { if (a == null) return b; if (b == null) return a; return a > b ? a : b; }
static String fmt(Object v, String tz) {
    if (v == null) return 'n/a';
    return (v instanceof Datetime) ? ((Datetime) v).format('yyyy-MM-dd HH:mm:ss', tz) : String.valueOf(v);
}
