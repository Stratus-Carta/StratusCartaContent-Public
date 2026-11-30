// =====================================================================================
// System timings v2: fills the gaps in the Summer '26 and Large Deals off system tables.
// Uses only Salesforce's own record timestamps, so no click times are needed.
// Compared with v1 it also finds:
//   - Orders linked by Opportunity as well as by Quote (v1 missed some: "n/f")
//   - Clones by name ("<quote name> Copy...") anywhere, not only on the same Opportunity
//   - Document generation: request (DocumentGenerationProcess) -> file on the quote
//   - Last calculation wave: the burst of quote line updates written by the last pricing run
//   - Line load: first -> last quote line created
//   - Background jobs, summarised per type (count, last and longest run) instead of every row
//
// Output lines starting "### CSV," paste into Excel (Data > Text to Columns, comma).
// Times are Dubai time, to the second. Run as Execute Anonymous, filter the log on "###".
// 50,000-row limit per run: run small quotes together, and 8,000 / 15,000 / 16,000 one at a time.
// =====================================================================================

// ---------------- CONFIG ----------------
String NAME_TEMPLATE      = 'Test Quote Line Counts Processing Ability in Summer 26 Release - <LINECOUNT>';
// Large Deals off: 'Test Quote Line Counts W27 Pass1 Settings Off - <LINECOUNT>'
// Large Deals on:  'Test Quote Line Counts W27 Pass2 Settings On PST FORCE - <LINECOUNT>'
List<Integer> LINE_COUNTS = new List<Integer>{ 150, 200, 500, 1000, 1100, 1500 };
Integer WAVE_SECONDS      = 300;   // lines updated within this many seconds of the latest update = one pricing run
// ----------------------------------------

List<String> names = new List<String>();
for (Integer c : LINE_COUNTS) names.add(NAME_TEMPLATE.replace('<LINECOUNT>', String.valueOf(c)).trim());
Map<String, Quote> byName = new Map<String, Quote>();
for (Quote q : [SELECT Id, Name, OpportunityId FROM Quote WHERE Name IN :names]) byName.put(q.Name.trim(), q);

Boolean hasTracker = Schema.getGlobalDescribe().containsKey('AsyncOperationTracker');
Boolean hasDocGen  = Schema.getGlobalDescribe().containsKey('DocumentGenerationProcess');

System.debug(LoggingLevel.ERROR, '### CSV,Quote lines,Step,Records,Start (Dubai),End (Dubai),Seconds,Notes');

for (Integer c : LINE_COUNTS) {
    String nm = NAME_TEMPLATE.replace('<LINECOUNT>', String.valueOf(c)).trim();
    Quote q = byName.get(nm);
    if (q == null) { emit(c, 'Quote not found', null, null, null, nm); continue; }
    Id qid = q.Id, oppId = q.OpportunityId;
    Set<String> refs = new Set<String>{ String.valueOf(qid), String.valueOf(oppId) };

    // ---- Line load and last calculation wave (one pass over the lines) ----
    AggregateResult ql = [SELECT COUNT(Id) n, MIN(CreatedDate) cf, MAX(CreatedDate) cl, MAX(LastModifiedDate) lm
                          FROM QuoteLineItem WHERE QuoteId = :qid];
    Integer nLines = (Integer) ql.get('n');
    emit(c, 'Line load', nLines, (DateTime) ql.get('cf'), (DateTime) ql.get('cl'), 'first to last line created (includes any gaps between load runs)');
    DateTime lastMod = (DateTime) ql.get('lm');
    if (lastMod != null) {
        DateTime waveFrom = lastMod.addSeconds(-WAVE_SECONDS);
        AggregateResult w = [SELECT COUNT(Id) n, MIN(LastModifiedDate) f FROM QuoteLineItem
                             WHERE QuoteId = :qid AND LastModifiedDate >= :waveFrom];
        emit(c, 'Last calculation wave', (Integer) w.get('n'), (DateTime) w.get('f'), lastMod,
             'lines rewritten by the latest pricing run or edit; whole quote = ' + (w.get('n') == nLines ? 'yes' : 'no'));
    }

    // ---- Opportunity sync (latest) ----
    AggregateResult p = [SELECT COUNT(Id) n, MIN(CreatedDate) f, MAX(CreatedDate) l FROM OpportunityLineItem WHERE OpportunityId = :oppId];
    emit(c, 'Opp sync (latest)', (Integer) p.get('n'), (DateTime) p.get('f'), (DateTime) p.get('l'), 'first to last product written');

    // ---- Orders: by quote, or by opportunity ----
    for (Order o : [SELECT Id, OrderNumber, CreatedDate, QuoteId FROM Order WHERE QuoteId = :qid OR OpportunityId = :oppId ORDER BY CreatedDate]) {
        Id oid = o.Id;
        refs.add(String.valueOf(oid));
        AggregateResult a = [SELECT COUNT(Id) n, MAX(CreatedDate) l FROM OrderItem WHERE OrderId = :oid];
        emit(c, 'Create Order (' + o.OrderNumber + ')', (Integer) a.get('n'), o.CreatedDate, (DateTime) a.get('l'),
             'order created to last order product' + (o.QuoteId == qid ? '' : '; linked by Opportunity only'));
    }

    // ---- Clones: other quotes on the Opportunity, or named like this quote ----
    String likeName = nm + ' Copy%';   // UI clones are named "<quote name> Copy"; a bare % would also match the 1,500 quote from the 150 one
    for (Quote cl : [SELECT Id, Name, CreatedDate FROM Quote
                     WHERE Id != :qid AND (OpportunityId = :oppId OR Name LIKE :likeName) ORDER BY CreatedDate]) {
        Id cid = cl.Id;
        refs.add(String.valueOf(cid));
        AggregateResult a = [SELECT COUNT(Id) n, MAX(CreatedDate) l FROM QuoteLineItem WHERE QuoteId = :cid];
        emit(c, 'Quote Clone', (Integer) a.get('n'), cl.CreatedDate, (DateTime) a.get('l'), 'clone created to last line: ' + cl.Name.replace(',', ' '));
    }

    // ---- Document generation: request -> file ----
    for (ContentDocumentLink l : [SELECT ContentDocument.Title, ContentDocument.CreatedDate FROM ContentDocumentLink
                                  WHERE LinkedEntityId = :qid ORDER BY ContentDocument.CreatedDate DESC LIMIT 3]) {
        DateTime fileAt = l.ContentDocument.CreatedDate, reqAt = null;
        String st = '';
        if (hasDocGen) {
            DateTime ws = fileAt.addMinutes(-15), we = fileAt.addMinutes(1);
            try {
                for (SObject d : Database.query('SELECT Status, ReferenceObject, CreatedDate FROM DocumentGenerationProcess '
                        + 'WHERE CreatedDate >= :ws AND CreatedDate <= :we ORDER BY CreatedDate DESC LIMIT 5')) {
                    String ref = String.valueOf(d.get('ReferenceObject'));
                    if (ref == null || ref.startsWith(String.valueOf(qid).left(15))) { reqAt = (DateTime) d.get('CreatedDate'); st = String.valueOf(d.get('Status')); break; }
                }
            } catch (Exception e) { st = 'request not readable'; }
        }
        emit(c, 'Document generation', null, reqAt, fileAt,
             (reqAt == null ? 'file only, no request found; ' : 'request ' + st + ' to file; ') + l.ContentDocument.Title.replace(',', ' '));
    }

    // ---- Background jobs, summarised per type ----
    if (hasTracker) {
        List<String> refList = new List<String>();
        for (String r : refs) { refList.add(r); refList.add(r.left(15)); }
        Map<String, List<Long>> secsByType = new Map<String, List<Long>>();
        Map<String, Integer> fails = new Map<String, Integer>();
        Map<String, DateTime> lastStart = new Map<String, DateTime>();
        for (SObject j : Database.query('SELECT JobType, Status, CreatedDate, LastModifiedDate FROM AsyncOperationTracker '
                + 'WHERE ReferenceEntityId IN :refList ORDER BY CreatedDate')) {
            String t = String.valueOf(j.get('JobType'));
            if (!secsByType.containsKey(t)) { secsByType.put(t, new List<Long>()); fails.put(t, 0); }
            secsByType.get(t).add((((DateTime) j.get('LastModifiedDate')).getTime() - ((DateTime) j.get('CreatedDate')).getTime()) / 1000);
            if (String.valueOf(j.get('Status')) != 'Completed') fails.put(t, fails.get(t) + 1);
            lastStart.put(t, (DateTime) j.get('CreatedDate'));
        }
        for (String t : secsByType.keySet()) {
            List<Long> s = secsByType.get(t);
            Long mx = 0; for (Long v : s) mx = Math.max(mx, v);
            emit(c, 'Job ' + t, s.size(), lastStart.get(t), null,
                 'last run ' + s[s.size() - 1] + ' s; longest ' + mx + ' s; not completed ' + fails.get(t));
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
