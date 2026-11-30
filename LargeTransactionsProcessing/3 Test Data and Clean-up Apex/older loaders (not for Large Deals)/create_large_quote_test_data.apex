// =====================================================================================
// Revenue Cloud - Large Quote Line Test Data (Summer '26 large transaction testing)
// Run in: Developer Console > Debug > Open Execute Anonymous Window  (or VS Code / sf apex run)
//
// Creates 7 Opportunities on the Account, 1 Quote per Opp (same name), and N Quote Lines per
// Quote, where N = 150, 200, 500, 1000, 3000, 8000, 15000  (27,850 lines total).
//
// RERUNNABLE, SO IT IS SAFE TO RUN MORE THAN ONCE: Salesforce allows at most 10,000 DML rows per
// transaction, so all 27,850 lines can't be inserted in one run. Each run finds the existing
// Opps and Quotes (matched by name on this Account), counts the lines each Quote already has,
// and adds only the missing ones, up to MAX_LINES_PER_RUN. Run it again until the debug log
// says "ALL DONE". With the defaults that takes about 6 runs.
//
// NO AUTO-CALC / NO SYNC: lines are inserted with plain DML at list price, so the pricing
// procedure / Place Sales Transaction API is never called. The Quote is NOT set as the Opp's
// SyncedQuoteId. Use Calculate / Refresh Prices on the Quote yourself when you're ready to time it.
// (Your own triggers and record-triggered flows on Quote/QuoteLineItem will still run. Turn them
// off first if you want clean measurements.)
//
// Filter the debug log on "###" to see the summary.
// =====================================================================================

// ---------------- CONFIG ----------------
Id accountId          = '001XXXXXXXXXXXXXXX';   // <-- SET YOUR ACCOUNT ID
Id productId          = '01ta30064UXeA8CAQV';
Id pricebookId        = null;   // null = auto-pick (Standard Price Book preferred)
Id pricebookEntryId   = null;   // optional: force a specific PBE (e.g. a specific selling model)
List<Integer> lineCounts = new List<Integer>{ 150, 200, 500, 1000, 1100, 1500, 1700, 1900, 2000, 3000, 8000, 15000, 16000 };
String nameTemplate   = 'Test Quote Line Counts W27 Pass2 Settings On - <LINECOUNT>';
Boolean MARK_LARGE_DEAL = true;  // Winter '27 pass 2: set Quote.IsLargeDeal when the quote is created,
                                 // BEFORE any lines are added (turning it on later fails above 1,000 lines).
                                 // Set false for pass 1 (settings off) and for Summer '26.
Integer MAX_LINES_PER_RUN = 5000;  // must stay < 10,000 (DML row limit)
Integer CHUNK_SIZE        = 500;   // lines per insert call
Decimal CPU_SAFETY        = 0.6;   // stop inserting once 60% of the CPU limit is used
// ----------------------------------------

Account acc = [SELECT Id, Name FROM Account WHERE Id = :accountId];
Boolean multiCcy = UserInfo.isMultiCurrencyOrganization();
String ccy = UserInfo.getDefaultCurrency();

Map<String, Schema.SObjectField> pbeFields = Schema.SObjectType.PricebookEntry.fields.getMap();
Map<String, Schema.SObjectField> qliFields = Schema.SObjectType.QuoteLineItem.fields.getMap();
Boolean hasPsm = pbeFields.containsKey('productsellingmodelid');

// ---- Pricebook entry for the product ----
String pbeSoql = 'SELECT Id, UnitPrice, Pricebook2Id, Pricebook2.Name, Pricebook2.IsStandard'
    + (hasPsm ? ', ProductSellingModelId' : '')
    + ' FROM PricebookEntry WHERE Product2Id = :productId AND IsActive = true AND Pricebook2.IsActive = true'
    + (pricebookEntryId != null ? ' AND Id = :pricebookEntryId' : '')
    + (pricebookId != null ? ' AND Pricebook2Id = :pricebookId' : '')
    + (multiCcy ? ' AND CurrencyIsoCode = :ccy' : '')
    + ' ORDER BY Pricebook2.IsStandard DESC LIMIT 1';
List<PricebookEntry> pbes = Database.query(pbeSoql);
if (pbes.isEmpty()) {
    throw new IllegalArgumentException('No active PricebookEntry found for product ' + productId
        + (multiCcy ? ' in currency ' + ccy : '') + '. Check the product, pricebook and selling model setup.');
}
PricebookEntry pbe = pbes[0];

// ---- Selling model (Revenue Cloud) so lines carry the right term fields ----
Id psmId = hasPsm ? (Id) pbe.get('ProductSellingModelId') : null;
String sellingModelType = null;
Integer pricingTerm = null;
String pricingTermUnit = null;
if (psmId != null) {
    SObject psm = Database.query('SELECT Id, Name, SellingModelType, PricingTerm, PricingTermUnit FROM ProductSellingModel WHERE Id = :psmId');
    sellingModelType = (String) psm.get('SellingModelType');
    pricingTerm      = psm.get('PricingTerm') == null ? null : Integer.valueOf(psm.get('PricingTerm'));
    pricingTermUnit  = (String) psm.get('PricingTermUnit');
}
System.debug(LoggingLevel.ERROR, '### Account: ' + acc.Name + ' | Pricebook: ' + pbe.Pricebook2.Name
    + ' | PBE: ' + pbe.Id + ' | UnitPrice: ' + pbe.UnitPrice
    + ' | Selling model: ' + (psmId == null ? 'n/a' : sellingModelType + ' (' + pricingTerm + ' ' + pricingTermUnit + ')'));

// ---- Opportunities (find or create) ----
Map<Integer, String> nameByCount = new Map<Integer, String>();
for (Integer c : lineCounts) nameByCount.put(c, nameTemplate.replace('<LINECOUNT>', String.valueOf(c)));

Map<String, Opportunity> oppByName = new Map<String, Opportunity>();
for (Opportunity o : [SELECT Id, Name FROM Opportunity WHERE AccountId = :accountId AND Name IN :nameByCount.values()]) {
    oppByName.put(o.Name, o);
}
String openStage = [SELECT ApiName FROM OpportunityStage WHERE IsActive = true AND IsClosed = false ORDER BY SortOrder LIMIT 1].ApiName;

List<Opportunity> newOpps = new List<Opportunity>();
for (Integer c : lineCounts) {
    String n = nameByCount.get(c);
    if (!oppByName.containsKey(n)) {
        Opportunity o = new Opportunity(
            Name = n,
            AccountId = accountId,
            StageName = openStage,
            CloseDate = Date.today().addDays(30),
            Pricebook2Id = pbe.Pricebook2Id
        );
        if (multiCcy) o.put('CurrencyIsoCode', ccy);
        newOpps.add(o);
    }
}
if (!newOpps.isEmpty()) insert newOpps;
for (Opportunity o : newOpps) oppByName.put(o.Name, o);

// ---- Quotes (find or create, same name as Opp; NOT synced) ----
Set<Id> oppIds = new Set<Id>();
for (Opportunity o : oppByName.values()) oppIds.add(o.Id);

Map<Id, Quote> quoteByOpp = new Map<Id, Quote>();
for (Quote q : [SELECT Id, Name, OpportunityId FROM Quote WHERE OpportunityId IN :oppIds AND Name IN :nameByCount.values()]) {
    quoteByOpp.put(q.OpportunityId, q);
}

Map<String, Schema.SObjectField> quoteFields = Schema.SObjectType.Quote.fields.getMap();
if (MARK_LARGE_DEAL && !quoteFields.containsKey('islargedeal')) {
    throw new IllegalArgumentException('MARK_LARGE_DEAL is true but Quote.IsLargeDeal is not available in this org '
        + '(Winter \'27 large transactions not enabled, or no field access). Set MARK_LARGE_DEAL = false or enable the feature.');
}

// Existing quotes found by name: they must already be large deals, or still be empty
if (MARK_LARGE_DEAL && !quoteByOpp.isEmpty()) {
    Set<Id> existingIds = new Set<Id>();
    for (Quote q : quoteByOpp.values()) existingIds.add(q.Id);
    List<SObject> toFlag = new List<SObject>();
    for (SObject q : Database.query('SELECT Id, Name, IsLargeDeal, (SELECT Id FROM QuoteLineItems LIMIT 1) FROM Quote WHERE Id IN :existingIds')) {
        if (q.get('IsLargeDeal') == true) continue;
        if (q.getSObjects('QuoteLineItems') == null || q.getSObjects('QuoteLineItems').isEmpty()) {
            q.put('IsLargeDeal', true);
            toFlag.add(q);
        } else {
            throw new IllegalArgumentException('Quote "' + q.get('Name') + '" already has lines but is not a Large Deal. '
                + 'Change nameTemplate to create fresh quotes, so IsLargeDeal is set before lines are added.');
        }
    }
    if (!toFlag.isEmpty()) update toFlag;
}

List<Quote> newQuotes = new List<Quote>();
for (Integer c : lineCounts) {
    Opportunity o = oppByName.get(nameByCount.get(c));
    if (!quoteByOpp.containsKey(o.Id)) {
        Quote nq = new Quote(Name = o.Name, OpportunityId = o.Id, Pricebook2Id = pbe.Pricebook2Id);
        if (MARK_LARGE_DEAL) safePut(nq, 'IsLargeDeal', true, quoteFields);   // set before any lines exist
        newQuotes.add(nq);
    }
}
if (!newQuotes.isEmpty()) insert newQuotes;
for (Quote q : newQuotes) quoteByOpp.put(q.OpportunityId, q);

// ---- Quote Lines (top up to target, within limits) ----
Date startDate = Date.today();
Date endDate = null;
if (sellingModelType == 'TermDefined' && pricingTerm != null) {
    Integer months = (pricingTermUnit == 'Annual') ? pricingTerm * 12 : pricingTerm;
    endDate = startDate.addMonths(months).addDays(-1);
}

Integer budget = MAX_LINES_PER_RUN;
Boolean stoppedEarly = false;
List<String> summary = new List<String>();
Boolean allDone = true;

for (Integer c : lineCounts) {   // smallest first, so the small quotes are finished on run 1
    Opportunity o = oppByName.get(nameByCount.get(c));
    Quote q = quoteByOpp.get(o.Id);
    Id qid = q.Id;
    Integer existing = Database.countQuery('SELECT COUNT() FROM QuoteLineItem WHERE QuoteId = :qid');
    Integer needed = c - existing;
    Integer inserted = 0;

    while (needed > 0 && budget > 0 && !stoppedEarly) {
        if (Limits.getCpuTime() > Limits.getLimitCpuTime() * CPU_SAFETY) { stoppedEarly = true; break; }
        Integer size = Math.min(Math.min(needed, budget), CHUNK_SIZE);
        if (Limits.getDmlRows() + size > Limits.getLimitDmlRows()) { stoppedEarly = true; break; }

        List<QuoteLineItem> chunk = new List<QuoteLineItem>();
        for (Integer i = 0; i < size; i++) {
            Integer lineNo = existing + inserted + i + 1;
            QuoteLineItem li = new QuoteLineItem(
                QuoteId = qid,
                PricebookEntryId = pbe.Id,
                Quantity = 1,
                UnitPrice = pbe.UnitPrice
            );
            safePut(li, 'Product2Id', productId, qliFields);
            safePut(li, 'Description', 'Load test line ' + lineNo + ' of ' + c, qliFields);
            if (psmId != null) {
                safePut(li, 'ProductSellingModelId', psmId, qliFields);
                // Only subscription lines get a start date; one-time lines are left blank,
                // matching lines added through Browse Catalogs.
                if (sellingModelType != 'OneTime') safePut(li, 'StartDate', startDate, qliFields);
                if (endDate != null) {
                    safePut(li, 'EndDate', endDate, qliFields);
                    safePut(li, 'SubscriptionTerm', pricingTerm, qliFields);
                    safePut(li, 'SubscriptionTermUnit', pricingTermUnit, qliFields);
                }
            }
            chunk.add(li);
        }
        insert chunk;
        inserted += size;
        needed -= size;
        budget -= size;
    }

    Integer nowHas = existing + inserted;
    if (nowHas < c) allDone = false;
    summary.add(String.valueOf(c).leftPad(6) + ' target | ' + String.valueOf(nowHas).leftPad(6) + ' now | +'
        + inserted + ' this run | Quote ' + qid + (nowHas >= c ? ' | COMPLETE' : ' | INCOMPLETE'));
}

System.debug(LoggingLevel.ERROR, '### ---------- SUMMARY ----------');
System.debug(LoggingLevel.ERROR, '### Large Deal flag on new quotes: ' + (MARK_LARGE_DEAL ? 'ON (set before lines)' : 'off'));
for (String s : summary) System.debug(LoggingLevel.ERROR, '### ' + s);
System.debug(LoggingLevel.ERROR, '### DML rows used: ' + Limits.getDmlRows() + '/' + Limits.getLimitDmlRows()
    + ' | CPU: ' + Limits.getCpuTime() + '/' + Limits.getLimitCpuTime() + ' ms');
System.debug(LoggingLevel.ERROR, allDone ? '### ALL DONE - every quote has its full line count.'
                                         : '### NOT FINISHED - run this script again to add the remaining lines.');

// Sets a field only if it exists and is createable in this org (keeps the script portable).
static void safePut(SObject rec, String field, Object val, Map<String, Schema.SObjectField> fm) {
    Schema.SObjectField f = fm.get(field.toLowerCase());
    if (f != null && f.getDescribe().isCreateable() && val != null) rec.put(field, val);
}
