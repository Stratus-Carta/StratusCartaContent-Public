// =====================================================================================
// Revenue Cloud - Large Quote Line Test Data, Winter '27 pass 2 (Large Deal quotes)
// Lines are added through the Place Sales Transaction API, not a direct insert.
// (Directly inserted lines price at £0 on Large Deal quotes; see the "Load Large Deal
//  Lines Through the API" finding.)
//
// Run in: VS Code / sf apex run (recommended, see the loop below) or Execute Anonymous.
// Filter the debug log on "###".
//
// HOW IT WORKS (rerunnable, safe to run many times):
//   Run 1      creates the Opportunities and Quotes (Quote marked Large Deal) and stops.
//   Runs 2+    each run adds ONE batch of up to BATCH_SIZE lines to ONE quote: the smallest
//              quote that still needs lines and isn't busy. Run again until the log says
//              "ALL DONE".
//   A quote is "busy" (skipped this run) if it was changed in the last WAIT_SECONDS or its
//   Calculation Status shows work in progress, so a new batch never lands mid-processing.
//
// PRICING: use 'FORCE'.
//   FORCE = each batch is priced as it loads (background pricing of the quote). Slower to
//           load, but the lines keep their price: £100 each in our tests.
//   SKIP  = lines load unpriced. They show £100, then drop to £0 net at the first
//           Reprice All on a Large Deal quote (found 03/11/2026). Kept only to reproduce that.
//
// 15,000-LINE LIMIT: a Large Deal quote holds at most 15,000 lines. Above that, Place Sales
//   Transaction still returns success, but its background job (PSTBaseJob) rejects the lines
//   (LIMIT_EXCEEDED in Revenue Transaction Error Logs). So targets are capped at
//   LARGE_DEAL_MAX: a "16,000" quote is loaded to 15,000 and reported COMPLETE (capped).
//
// Set up first: Large Transaction Processing on (Revenue Settings), and the user running this
//   has the Large Transaction permission. Quote.IsLargeDeal is set when the quote is created,
//   before any lines exist (turning it on later fails above 1,000 lines).
//
// Sync: quotes are NOT synced to their Opportunity. Start sync yourself when timing it.
// =====================================================================================

// ---------------- CONFIG ----------------
Id accountId          = '001XXXXXXXXXXXXXXX';   // <-- SET YOUR ACCOUNT ID
Id productId          = '01ta30064UXeA8CAQV';
Id pricebookId        = null;   // null = auto-pick (Standard Price Book preferred)
Id pricebookEntryId   = null;   // optional: force a specific price book entry
List<Integer> lineCounts = new List<Integer>{ 10, 150, 200, 500, 1000, 1100, 1500, 1700, 1900, 2000, 3000, 8000, 15000, 16000 };
String nameTemplate   = 'Test Quote Line Counts W27 Pass2 Settings On PST - <LINECOUNT>';   // new names: don't reuse quotes that have directly inserted lines
String PRICING        = 'FORCE';   // keep FORCE (see above)
Integer BATCH_SIZE    = 1000;     // lines per API call (max 1,000). Drop to 500 if a run hits the CPU limit.
Integer WAIT_SECONDS  = 30;       // skip quotes changed within this many seconds
Integer LARGE_DEAL_MAX = 15000;   // Winter '27 maximum; lines above it are silently rejected
// ----------------------------------------

Account acc = [SELECT Id, Name FROM Account WHERE Id = :accountId];
Boolean multiCcy = UserInfo.isMultiCurrencyOrganization();
String ccy = UserInfo.getDefaultCurrency();
Map<String, Schema.SObjectField> pbeFields = Schema.SObjectType.PricebookEntry.fields.getMap();
Map<String, Schema.SObjectField> quoteFields = Schema.SObjectType.Quote.fields.getMap();
Boolean hasPsm = pbeFields.containsKey('productsellingmodelid');

if (!quoteFields.containsKey('islargedeal')) {
    throw new IllegalArgumentException('Quote.IsLargeDeal is not available in this org. Enable Large Transaction Processing first.');
}
if (PRICING != 'SKIP' && PRICING != 'FORCE') throw new IllegalArgumentException('PRICING must be SKIP or FORCE.');
if (PRICING == 'SKIP') System.debug(LoggingLevel.ERROR, '### WARNING: PRICING = SKIP. These lines will drop to £0 net at the first Reprice All.');
if (BATCH_SIZE > 1000) BATCH_SIZE = 1000;

// ---- Price book entry ----
String pbeSoql = 'SELECT Id, UnitPrice, Product2Id, Pricebook2Id, Pricebook2.Name'
    + (hasPsm ? ', ProductSellingModelId' : '')
    + ' FROM PricebookEntry WHERE Product2Id = :productId AND IsActive = true AND Pricebook2.IsActive = true'
    + (pricebookEntryId != null ? ' AND Id = :pricebookEntryId' : '')
    + (pricebookId != null ? ' AND Pricebook2Id = :pricebookId' : '')
    + (multiCcy ? ' AND CurrencyIsoCode = :ccy' : '')
    + ' ORDER BY Pricebook2.IsStandard DESC LIMIT 1';
List<PricebookEntry> pbes = Database.query(pbeSoql);
if (pbes.isEmpty()) throw new IllegalArgumentException('No active price book entry found for product ' + productId + '.');
PricebookEntry pbe = pbes[0];

// ---- Selling model: subscription lines need dates and billing fields ----
Id psmId = hasPsm ? (Id) pbe.get('ProductSellingModelId') : null;
String sellingModelType = null, pricingTermUnit = null;
if (psmId != null) {
    SObject psm = Database.query('SELECT SellingModelType, PricingTermUnit FROM ProductSellingModel WHERE Id = :psmId');
    sellingModelType = (String) psm.get('SellingModelType');
    pricingTermUnit  = (String) psm.get('PricingTermUnit');
}
Map<String, String> termToFreq = new Map<String, String>{ 'Months' => 'Monthly', 'Annual' => 'Annual', 'Quarterly' => 'Quarterly', 'Semi-Annual' => 'Semi-Annual' };
String billingFrequency = termToFreq.get(pricingTermUnit);
String startIso = DateTime.newInstanceGmt(Date.today(), Time.newInstance(0, 0, 0, 0)).formatGmt('yyyy-MM-dd') + 'T00:00:00.000Z';
String endIso   = DateTime.newInstanceGmt(Date.today().addYears(1).addDays(-1), Time.newInstance(0, 0, 0, 0)).formatGmt('yyyy-MM-dd') + 'T00:00:00.000Z';

System.debug(LoggingLevel.ERROR, '### Account: ' + acc.Name + ' | Price book: ' + pbe.Pricebook2.Name + ' | Entry: ' + pbe.Id
    + ' | Unit price: ' + pbe.UnitPrice + ' | Selling model: ' + (sellingModelType == null ? 'n/a' : sellingModelType) + ' | Pricing: ' + PRICING);

// ---- Opportunities and quotes ----
Map<Integer, String> nameByCount = new Map<Integer, String>();
for (Integer c : lineCounts) nameByCount.put(c, nameTemplate.replace('<LINECOUNT>', String.valueOf(c)));

Map<String, Opportunity> oppByName = new Map<String, Opportunity>();
for (Opportunity o : [SELECT Id, Name FROM Opportunity WHERE AccountId = :accountId AND Name IN :nameByCount.values()]) oppByName.put(o.Name, o);

Map<String, Quote> quoteByName = new Map<String, Quote>();
for (Quote q : [SELECT Id, Name FROM Quote WHERE Opportunity.AccountId = :accountId AND Name IN :nameByCount.values()]) quoteByName.put(q.Name, q);

if (quoteByName.size() < lineCounts.size()) {
    // ===== SETUP RUN: create what's missing, then stop so the quotes are saved before lines go in =====
    String openStage = [SELECT ApiName FROM OpportunityStage WHERE IsActive = true AND IsClosed = false ORDER BY SortOrder LIMIT 1].ApiName;
    List<Opportunity> newOpps = new List<Opportunity>();
    for (Integer c : lineCounts) {
        String n = nameByCount.get(c);
        if (oppByName.containsKey(n)) continue;
        Opportunity o = new Opportunity(Name = n, AccountId = accountId, StageName = openStage,
                                        CloseDate = Date.today().addDays(30), Pricebook2Id = pbe.Pricebook2Id);
        if (multiCcy) o.put('CurrencyIsoCode', ccy);
        newOpps.add(o);
    }
    if (!newOpps.isEmpty()) insert newOpps;
    for (Opportunity o : newOpps) oppByName.put(o.Name, o);

    List<Quote> newQuotes = new List<Quote>();
    for (Integer c : lineCounts) {
        String n = nameByCount.get(c);
        if (quoteByName.containsKey(n)) continue;
        Quote q = new Quote(Name = n, OpportunityId = oppByName.get(n).Id, Pricebook2Id = pbe.Pricebook2Id);
        q.put('IsLargeDeal', true);   // set before any lines exist
        newQuotes.add(q);
    }
    if (!newQuotes.isEmpty()) insert newQuotes;
    System.debug(LoggingLevel.ERROR, '### SETUP DONE: created ' + newOpps.size() + ' opportunities and ' + newQuotes.size()
        + ' Large Deal quotes. Run the script again to start adding lines.');
    return;
}

// ===== LINE RUN =====
Set<Id> qids = new Set<Id>();
for (Quote q : quoteByName.values()) qids.add(q.Id);
Map<Id, SObject> qInfo = new Map<Id, SObject>(Database.query(
    'SELECT Id, Name, IsLargeDeal, CalculationStatus, LastModifiedDate FROM Quote WHERE Id IN :qids'));
Map<Id, Integer> lineCount = new Map<Id, Integer>();
for (AggregateResult ar : [SELECT QuoteId qid, COUNT(Id) n FROM QuoteLineItem WHERE QuoteId IN :qids GROUP BY QuoteId]) {
    lineCount.put((Id) ar.get('qid'), (Integer) ar.get('n'));
}
// Guard: never mix in directly inserted lines from the old script
for (AggregateResult ar : [SELECT QuoteId qid FROM QuoteLineItem WHERE QuoteId IN :qids AND Description LIKE 'Load test line%' GROUP BY QuoteId]) {
    throw new IllegalArgumentException('Quote ' + ar.get('qid') + ' has lines from the old direct-insert script. Use a new nameTemplate.');
}

DateTime cutoff = DateTime.now().addSeconds(-WAIT_SECONDS);
Id targetId = null; Integer targetCount = null, targetHas = null;
List<String> summary = new List<String>();
Boolean allDone = true;
for (Integer c : lineCounts) {
    Quote q = quoteByName.get(nameByCount.get(c));
    SObject info = qInfo.get(q.Id);
    Integer has = lineCount.containsKey(q.Id) ? lineCount.get(q.Id) : 0;
    Integer goal = Math.min(c, LARGE_DEAL_MAX);   // never send lines Salesforce will drop
    String status = (String) info.get('CalculationStatus');
    Boolean busy = ((DateTime) info.get('LastModifiedDate')) > cutoff
        || (status != null && (status.contains('Progress') || status.contains('Waiting') || status.contains('Pending')));
    if (info.get('IsLargeDeal') != true) throw new IllegalArgumentException('Quote "' + q.Name + '" is not marked Large Deal.');
    String state = has >= goal ? (goal < c ? 'COMPLETE (capped at ' + goal + ')' : 'COMPLETE') : (busy ? 'busy, skipped this run' : 'waiting');
    if (has < goal) {
        allDone = false;
        if (!busy && targetId == null) { targetId = q.Id; targetCount = goal; targetHas = has; state = 'adding lines this run'; }
    }
    summary.add(String.valueOf(c).leftPad(6) + ' target | ' + String.valueOf(has).leftPad(6) + ' now | ' + (status == null ? '-' : status) + ' | ' + q.Id + ' | ' + state);
}

String result;
if (allDone) {
    result = 'ALL DONE - every quote has its full line count.';
} else if (targetId == null) {
    result = 'NOT FINISHED - every remaining quote is busy. Wait a minute and run again.';
} else {
    Integer size = Math.min(BATCH_SIZE, targetCount - targetHas);
    List<RevSalesTrxn.RecordWithReferenceRequest> records = new List<RevSalesTrxn.RecordWithReferenceRequest>();
    RevSalesTrxn.RecordResource header = new RevSalesTrxn.RecordResource(Quote.getSObjectType(), 'PATCH', targetId);
    header.fieldValues = new Map<String, Object>();
    records.add(new RevSalesTrxn.RecordWithReferenceRequest('refHeader', header));
    for (Integer i = 1; i <= size; i++) {
        Map<String, Object> f = new Map<String, Object>{
            'QuoteId'          => String.valueOf(targetId),
            'Product2Id'       => pbe.Product2Id,
            'PricebookEntryId' => pbe.Id,
            'Quantity'         => 1,
            'UnitPrice'        => pbe.UnitPrice,
            'Description'      => 'PST load line ' + (targetHas + i) + ' of ' + targetCount
        };
        if (billingFrequency != null && (sellingModelType == 'TermDefined' || sellingModelType == 'Evergreen')) {
            f.put('StartDate', startIso);
            f.put('PeriodBoundary', 'Anniversary');
            f.put('BillingFrequency', billingFrequency);
            if (sellingModelType == 'TermDefined') f.put('EndDate', endIso);
        }
        RevSalesTrxn.RecordResource line = new RevSalesTrxn.RecordResource(QuoteLineItem.getSObjectType(), 'POST');
        line.fieldValues = f;
        records.add(new RevSalesTrxn.RecordWithReferenceRequest('refLine' + i, line));
    }
    RevSalesTrxn.PlaceSalesTransactionResponse resp = RevSalesTrxn.PlaceSalesTransactionExecutor.execute(
        new RevSalesTrxn.GraphRequest('LargeQuoteTestData', records),
        PRICING == 'FORCE' ? RevSalesTrxn.PricingPreferenceEnum.FORCE : RevSalesTrxn.PricingPreferenceEnum.SKIP,
        RevSalesTrxn.ConfigurationExecutionEnum.SKIP,
        new RevSalesTrxn.ConfigurationOptionsInput(),
        null
    );
    if (resp != null && resp.isSuccess) {
        result = 'Added ' + size + ' lines to the ' + targetCount + '-line quote (' + (targetHas + size) + '/' + targetCount
            + '). NOT FINISHED - run again.';
    } else {
        result = 'API call FAILED for the ' + targetCount + '-line quote, nothing added: '
            + (resp == null ? 'no response' : String.valueOf(resp.errorResponse))
            + ' | If it mentions limits, lower BATCH_SIZE. Otherwise send this line to Claude.';
    }
}

System.debug(LoggingLevel.ERROR, '### ---------- STATUS (before this run\'s batch) ----------');
for (String s : summary) System.debug(LoggingLevel.ERROR, '### ' + s);
System.debug(LoggingLevel.ERROR, '### CPU: ' + Limits.getCpuTime() + '/' + Limits.getLimitCpuTime() + ' ms | DML rows: ' + Limits.getDmlRows());
System.debug(LoggingLevel.ERROR, '### ' + result);
