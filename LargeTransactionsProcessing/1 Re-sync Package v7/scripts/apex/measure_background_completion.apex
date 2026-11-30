// =====================================================================================
// How long did the background work really take?
// For one quote, shows when the records behind each action were first and last
// created or updated, so you can compare "screen freed up" with "actually finished".
//
//   Quote lines            last update   -> Calculation finished (Reprice All / edit)
//   Opportunity products   first / last created -> Opportunity sync finished
//   Orders from the quote  order created, first / last order product -> Create Order finished
//   Cloned quote (optional) quote created, first / last line -> Quote Clone finished
//   Files on the quote     created       -> document generation finished
//   Background jobs        AsyncOperationTracker jobs for these records, with status
//
// If you give CLICK_TIME (when you clicked, Dubai time), each line also shows the
// seconds from your click. Salesforce stores times to the second, so figures are +/- 1 s.
//
// Run as Execute Anonymous. Filter the log on "###".
// Large quotes: each section reads every record (50,000-row limit per run). For the
// 15,000 / 16,000-line quotes, switch off the sections you don't need.
// =====================================================================================

// ---------------- CONFIG ----------------
Id quoteId          = '0Q0XXXXXXXXXXXXXXX';
String CLICK_TIME   = '2026-10-26 14:05:30';   // Dubai time you clicked, or '' to skip
Id cloneQuoteId     = null;                    // the new quote from Quote Clone, if timing a clone
Boolean SHOW_QUOTE_LINES = true;
Boolean SHOW_OPP_PRODUCTS = true;
Boolean SHOW_ORDERS = true;
Boolean SHOW_FILES = true;
Boolean SHOW_JOBS = true;
// ----------------------------------------

TimeZone dubai = TimeZone.getTimeZone('Asia/Dubai');
DateTime click = null;
if (String.isNotBlank(CLICK_TIME)) {
    // Convert the Dubai wall-clock time to GMT
    DateTime asGmt = DateTime.valueOfGmt(CLICK_TIME);
    click = asGmt.addSeconds(-dubai.getOffset(asGmt) / 1000);
}

Quote q = [SELECT Id, Name, OpportunityId, CalculationStatus, IsSyncing, LastModifiedDate,
                  Opportunity.Amount, Opportunity.LastModifiedDate, TotalPrice
           FROM Quote WHERE Id = :quoteId];
Id oppId = q.OpportunityId;

System.debug(LoggingLevel.ERROR, '### ===== ' + q.Name + ' =====');
System.debug(LoggingLevel.ERROR, '### Quote: CalculationStatus=' + q.CalculationStatus + ' | IsSyncing=' + q.IsSyncing
    + ' | TotalPrice=' + q.TotalPrice + ' | Opportunity Amount=' + q.Opportunity.Amount
    + (q.TotalPrice == q.Opportunity.Amount ? ' (match)' : ' (DIFFERENT)'));
if (click != null) System.debug(LoggingLevel.ERROR, '### Your click: ' + click.format('yyyy-MM-dd HH:mm:ss', 'Asia/Dubai') + ' Dubai');

// ---- helpers ----
static String fmt(DateTime d, DateTime click) {
    if (d == null) return '-';
    String s = d.format('HH:mm:ss', 'Asia/Dubai');
    if (click != null) s += ' (' + ((d.getTime() - click.getTime()) / 1000) + ' s after click)';
    return s;
}

static void line(String label, Integer n, DateTime first, DateTime last, DateTime click) {
    String span = (first != null && last != null) ? ' | span ' + ((last.getTime() - first.getTime()) / 1000) + ' s' : '';
    System.debug(LoggingLevel.ERROR, '### ' + label + ': ' + n + ' records | first ' + fmt(first, click) + ' | last ' + fmt(last, click) + span);
}

// ---- Quote lines: calculation writes the prices, so the last update = calculation done ----
if (SHOW_QUOTE_LINES) {
    AggregateResult a = [SELECT COUNT(Id) n, MIN(LastModifiedDate) f, MAX(LastModifiedDate) l FROM QuoteLineItem WHERE QuoteId = :quoteId];
    line('Quote lines, last updated (calculation)', (Integer) a.get('n'), (DateTime) a.get('f'), (DateTime) a.get('l'), click);
}

// ---- Opportunity products: created by the sync ----
if (SHOW_OPP_PRODUCTS) {
    AggregateResult a = [SELECT COUNT(Id) n, MIN(CreatedDate) f, MAX(CreatedDate) l, MAX(LastModifiedDate) m
                         FROM OpportunityLineItem WHERE OpportunityId = :oppId];
    line('Opportunity products, created (sync)', (Integer) a.get('n'), (DateTime) a.get('f'), (DateTime) a.get('l'), click);
    System.debug(LoggingLevel.ERROR, '###   last product update ' + fmt((DateTime) a.get('m'), click)
        + ' | Opportunity last modified ' + fmt(q.Opportunity.LastModifiedDate, click));
}

// ---- Orders created from this quote ----
if (SHOW_ORDERS) {
    List<Order> orders = [SELECT Id, OrderNumber, CreatedDate, LastModifiedDate FROM Order WHERE QuoteId = :quoteId ORDER BY CreatedDate];
    if (orders.isEmpty()) System.debug(LoggingLevel.ERROR, '### Orders: none from this quote');
    for (Order o : orders) {
        Id oid = o.Id;
        AggregateResult a = [SELECT COUNT(Id) n, MIN(CreatedDate) f, MAX(CreatedDate) l FROM OrderItem WHERE OrderId = :oid];
        System.debug(LoggingLevel.ERROR, '### Order ' + o.OrderNumber + ' created ' + fmt(o.CreatedDate, click)
            + ' | last modified ' + fmt(o.LastModifiedDate, click));
        line('  Order products, created', (Integer) a.get('n'), (DateTime) a.get('f'), (DateTime) a.get('l'), click);
    }
}

// ---- Cloned quote ----
if (cloneQuoteId != null) {
    Quote c = [SELECT Id, Name, CreatedDate FROM Quote WHERE Id = :cloneQuoteId];
    AggregateResult a = [SELECT COUNT(Id) n, MIN(CreatedDate) f, MAX(CreatedDate) l FROM QuoteLineItem WHERE QuoteId = :cloneQuoteId];
    System.debug(LoggingLevel.ERROR, '### Cloned quote "' + c.Name + '" created ' + fmt(c.CreatedDate, click));
    line('  Cloned quote lines, created', (Integer) a.get('n'), (DateTime) a.get('f'), (DateTime) a.get('l'), click);
}

// ---- Files on the quote (document generation) ----
if (SHOW_FILES) {
    List<ContentDocumentLink> files = [SELECT ContentDocument.Title, ContentDocument.CreatedDate
                                       FROM ContentDocumentLink WHERE LinkedEntityId = :quoteId
                                       ORDER BY ContentDocument.CreatedDate DESC LIMIT 5];
    if (files.isEmpty()) System.debug(LoggingLevel.ERROR, '### Files on the quote: none');
    for (ContentDocumentLink f : files) {
        System.debug(LoggingLevel.ERROR, '### File "' + f.ContentDocument.Title + '" created ' + fmt(f.ContentDocument.CreatedDate, click));
    }
}

// ---- Background jobs for the quote, Opportunity and orders ----
if (SHOW_JOBS && Schema.getGlobalDescribe().containsKey('AsyncOperationTracker')) {
    Set<String> refs = new Set<String>{ String.valueOf(quoteId).left(15), String.valueOf(oppId).left(15) };
    if (cloneQuoteId != null) refs.add(String.valueOf(cloneQuoteId).left(15));
    for (Order o : [SELECT Id FROM Order WHERE QuoteId = :quoteId]) refs.add(String.valueOf(o.Id).left(15));
    Set<String> f = Schema.getGlobalDescribe().get('AsyncOperationTracker').getDescribe().fields.getMap().keySet();
    List<String> cols = new List<String>{ 'Id', 'CreatedDate', 'LastModifiedDate' };
    for (String c : new List<String>{ 'jobtype', 'status', 'referenceentityid' }) if (f.contains(c)) cols.add(c);
    DateTime since = click != null ? click.addMinutes(-2) : DateTime.now().addHours(-2);
    System.debug(LoggingLevel.ERROR, '### Background jobs since ' + since.format('HH:mm:ss', 'Asia/Dubai') + ':');
    Integer shown = 0;
    for (SObject j : Database.query('SELECT ' + String.join(cols, ',') + ' FROM AsyncOperationTracker WHERE CreatedDate >= :since ORDER BY CreatedDate LIMIT 200')) {
        String ref = f.contains('referenceentityid') ? String.valueOf(j.get('ReferenceEntityId')) : null;
        if (ref != null && !refs.contains(ref.left(15))) continue;
        shown++;
        System.debug(LoggingLevel.ERROR, '###   ' + (f.contains('jobtype') ? String.valueOf(j.get('JobType')) : 'job')
            + ' | ' + (f.contains('status') ? String.valueOf(j.get('Status')) : '')
            + ' | started ' + fmt((DateTime) j.get('CreatedDate'), click)
            + ' | finished ' + fmt((DateTime) j.get('LastModifiedDate'), click));
    }
    if (shown == 0) System.debug(LoggingLevel.ERROR, '###   none found');
}
