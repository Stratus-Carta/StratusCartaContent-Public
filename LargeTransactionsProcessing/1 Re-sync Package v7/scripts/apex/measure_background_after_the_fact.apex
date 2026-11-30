// =====================================================================================
// Background completion times, worked out after the tests (no click times needed).
// For each test quote, uses the records' own timestamps:
//
//   Create Order   Order created  ->  last order product created        (best measure)
//   Quote Clone    Cloned quote created  ->  last cloned line created    (best measure)
//   Opp sync       first -> last Opportunity product created  (write time only; LATEST sync only,
//                  because each re-sync deletes and recreates the products)
//   Background jobs  every AsyncOperationTracker job on the quote, Opportunity, orders and
//                  clones: start -> finish. Kept for every run, not only the latest, while
//                  Salesforce retains them, so this also covers earlier calculations and syncs.
//
// Output lines starting "### CSV," can be pasted into Excel (Data > Text to Columns, comma).
// Times are Dubai time, to the second. Run as Execute Anonymous, filter the log on "###".
//
// 50,000-row limit per run: run the small quotes together and the big ones on their own,
// using LINE_COUNTS, e.g. {150,200,500,1000,1100,1500} then {1700,1900,2000,3000}, then
// {8000}, {15000}, {16000}.
// =====================================================================================

// ---------------- CONFIG ----------------
String NAME_TEMPLATE      = 'Test Quote Line Counts W27 Pass2 Settings On PST - <LINECOUNT>';
List<Integer> LINE_COUNTS = new List<Integer>{ 150, 200, 500, 1000, 1100, 1500 };
Boolean SHOW_JOBS         = true;
// ----------------------------------------

List<String> names = new List<String>();
for (Integer c : LINE_COUNTS) names.add(NAME_TEMPLATE.replace('<LINECOUNT>', String.valueOf(c)));
Map<String, Quote> byName = new Map<String, Quote>();
for (Quote q : [SELECT Id, Name, OpportunityId FROM Quote WHERE Name IN :names]) byName.put(q.Name, q);

System.debug(LoggingLevel.ERROR, '### CSV,Quote lines,Step,Records,Start (Dubai),End (Dubai),Seconds,Notes');

for (Integer c : LINE_COUNTS) {
    Quote q = byName.get(NAME_TEMPLATE.replace('<LINECOUNT>', String.valueOf(c)));
    if (q == null) { System.debug(LoggingLevel.ERROR, '### CSV,' + c + ',Quote not found,,,,,' ); continue; }
    Id qid = q.Id, oppId = q.OpportunityId;
    Set<String> refs = new Set<String>{ String.valueOf(qid), String.valueOf(oppId) };

    // ---- Create Order: order created -> last order product created ----
    for (Order o : [SELECT Id, OrderNumber, CreatedDate FROM Order WHERE QuoteId = :qid ORDER BY CreatedDate]) {
        Id oid = o.Id;
        refs.add(String.valueOf(oid));
        AggregateResult a = [SELECT COUNT(Id) n, MAX(CreatedDate) l FROM OrderItem WHERE OrderId = :oid];
        emit(c, 'Create Order (' + o.OrderNumber + ')', (Integer) a.get('n'), o.CreatedDate, (DateTime) a.get('l'), 'order created to last order product');
    }

    // ---- Quote Clone: any other quote on the same Opportunity ----
    for (Quote cl : [SELECT Id, Name, CreatedDate FROM Quote WHERE OpportunityId = :oppId AND Id != :qid ORDER BY CreatedDate]) {
        Id cid = cl.Id;
        refs.add(String.valueOf(cid));
        AggregateResult a = [SELECT COUNT(Id) n, MAX(CreatedDate) l FROM QuoteLineItem WHERE QuoteId = :cid];
        emit(c, 'Quote Clone', (Integer) a.get('n'), cl.CreatedDate, (DateTime) a.get('l'), 'clone created to last line: ' + cl.Name.replace(',', ' '));
    }

    // ---- Opp sync (latest sync only): first -> last Opportunity product created ----
    AggregateResult p = [SELECT COUNT(Id) n, MIN(CreatedDate) f, MAX(CreatedDate) l FROM OpportunityLineItem WHERE OpportunityId = :oppId];
    emit(c, 'Opp sync (latest)', (Integer) p.get('n'), (DateTime) p.get('f'), (DateTime) p.get('l'), 'first to last product written; excludes time before the first write');

    // ---- Background jobs: start -> finish, all runs retained ----
    if (SHOW_JOBS && Schema.getGlobalDescribe().containsKey('AsyncOperationTracker')) {
        Set<String> f = Schema.getGlobalDescribe().get('AsyncOperationTracker').getDescribe().fields.getMap().keySet();
        if (f.contains('referenceentityid')) {
            List<String> cols = new List<String>{ 'Id', 'CreatedDate', 'LastModifiedDate', 'ReferenceEntityId' };
            for (String col : new List<String>{ 'jobtype', 'status' }) if (f.contains(col)) cols.add(col);
            List<String> refIds = new List<String>();
            for (String r : refs) { refIds.add(r); refIds.add(r.left(15)); }   // match 18- or 15-character IDs
            for (SObject j : Database.query('SELECT ' + String.join(cols, ',') + ' FROM AsyncOperationTracker WHERE ReferenceEntityId IN :refIds ORDER BY CreatedDate')) {
                emit(c, 'Job ' + (f.contains('jobtype') ? String.valueOf(j.get('JobType')) : ''), null,
                     (DateTime) j.get('CreatedDate'), (DateTime) j.get('LastModifiedDate'),
                     (f.contains('status') ? String.valueOf(j.get('Status')) : '') + ' on ' + String.valueOf(j.get('ReferenceEntityId')).left(3));
            }
        }
    }
}
System.debug(LoggingLevel.ERROR, '### Rows used: ' + Limits.getQueryRows() + ' of ' + Limits.getLimitQueryRows());

static void emit(Integer lines, String step, Integer n, DateTime s, DateTime e, String note) {
    String secs = (s != null && e != null) ? String.valueOf((e.getTime() - s.getTime()) / 1000) : '';
    System.debug(LoggingLevel.ERROR, '### CSV,' + lines + ',' + step + ',' + (n == null ? '' : String.valueOf(n)) + ','
        + (s == null ? '' : s.format('yyyy-MM-dd HH:mm:ss', 'Asia/Dubai')) + ','
        + (e == null ? '' : e.format('yyyy-MM-dd HH:mm:ss', 'Asia/Dubai')) + ',' + secs + ',' + note);
}
