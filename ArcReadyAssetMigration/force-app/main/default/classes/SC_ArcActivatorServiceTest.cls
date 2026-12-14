/**
 * Tests for the real action layer (SC_ArcActivatorService). Ids point at records that do not exist, so the
 * Revenue Cloud actions answer with an error, which must come back as a failed ActionResult, never an exception.
 */
@IsTest
private class SC_ArcActivatorServiceTest {
    private static Id fakeId(Schema.SObjectType type) {
        return Id.valueOf(type.getDescribe().getKeyPrefix() + '000000000001');
    }

    @IsTest
    static void getInstanceReturnsRealService() {
        SC_ArcActivatorService.setInstance(null);
        Assert.isInstanceOfType(SC_ArcActivatorService.getInstance(), SC_ArcActivatorService.class);
    }

    @IsTest
    static void amendUnknownAssetFails() {
        Test.startTest();
        SC_ArcActivatorService.ActionResult result = new SC_ArcActivatorService()
            .amend(fakeId(Asset.SObjectType), Datetime.now(), SC_ArcActivatorConfig.OUTPUT_QUOTE);
        Test.stopTest();
        Assert.isFalse(result.success);
        Assert.isTrue(result.message.startsWith('initiateAmendment'), result.message);
    }

    @IsTest
    static void createOrderFromUnknownQuoteFails() {
        Test.startTest();
        SC_ArcActivatorService.ActionResult result = new SC_ArcActivatorService()
            .createOrderFromQuote(fakeId(Quote.SObjectType));
        Test.stopTest();
        Assert.isFalse(result.success);
        Assert.isTrue(result.message.startsWith('createOrderFromQuote'), result.message);
    }

    @IsTest
    static void submitUnknownOrderFails() {
        Test.startTest();
        SC_ArcActivatorService.ActionResult result = new SC_ArcActivatorService().submitOrder(fakeId(Order.SObjectType));
        Test.stopTest();
        Assert.isFalse(result.success);
        Assert.isTrue(result.message.startsWith('submitOrder'), result.message);
    }

    @IsTest
    static void activateReportsOrdersThatDidNotActivate() {
        Account acc = new Account(Name = 'ARC Service Test');
        insert acc;
        Order o = new Order(
            AccountId = acc.Id,
            EffectiveDate = Date.today(),
            Status = 'Draft',
            Pricebook2Id = Test.getStandardPricebookId()
        );
        insert o;

        Test.startTest();
        Map<Id, String> errors = new SC_ArcActivatorService().activateOrders(new Set<Id>{ o.Id });
        Map<Id, String> none = new SC_ArcActivatorService().activateOrders(new Set<Id>());
        Test.stopTest();

        Assert.isTrue(errors.containsKey(o.Id), 'an order without products does not activate');
        Assert.isTrue(errors.get(o.Id).startsWith('Activate order'));
        Assert.isTrue(none.isEmpty());
    }

    @IsTest
    static void readinessAndOrderLookup() {
        Account acc = new Account(Name = 'ARC Service Test');
        insert acc;
        Opportunity opp = new Opportunity(
            AccountId = acc.Id,
            Name = 'ARC Service Test',
            StageName = 'Prospecting',
            CloseDate = Date.today()
        );
        insert opp;
        Quote q = new Quote(Name = 'ARC Service Test', OpportunityId = opp.Id);
        insert q;
        Order o = new Order(
            AccountId = acc.Id,
            EffectiveDate = Date.today(),
            Status = 'Draft',
            Pricebook2Id = Test.getStandardPricebookId(),
            QuoteId = q.Id
        );
        insert o;
        Id missing = fakeId(Quote.SObjectType);

        Test.startTest();
        SC_ArcActivatorService service = new SC_ArcActivatorService();
        Map<Id, String> states = service.readiness(new Set<Id>{ q.Id, o.Id, missing, null });
        Map<Id, Id> orders = service.findOrdersForQuotes(new Set<Id>{ q.Id });
        Map<Id, Id> noOrders = service.findOrdersForQuotes(null);
        Test.stopTest();

        Assert.isNotNull(states.get(q.Id));
        Assert.isNotNull(states.get(o.Id));
        Assert.isTrue(states.get(missing).startsWith(SC_ArcActivatorService.FAILED_PREFIX));
        Assert.areEqual(o.Id, orders.get(q.Id));
        Assert.isTrue(noOrders.isEmpty());
    }

    @IsTest
    static void calculationStatusMapping() {
        Assert.areEqual(SC_ArcActivatorService.READY, SC_ArcActivatorService.stateFor(null));
        Assert.areEqual(SC_ArcActivatorService.READY, SC_ArcActivatorService.stateFor('CompletedWithPricing'));
        Assert.areEqual(SC_ArcActivatorService.WAIT, SC_ArcActivatorService.stateFor('ARCInProgress'));
        Assert.areEqual(SC_ArcActivatorService.WAIT, SC_ArcActivatorService.stateFor('PriceCalculationQueued'));
        Assert.isTrue(SC_ArcActivatorService.stateFor('PriceCalculationFailed').startsWith(SC_ArcActivatorService.FAILED_PREFIX));
    }

    @IsTest
    static void helpers() {
        Assert.isNull(SC_ArcActivatorService.toId(null));
        Assert.isNull(SC_ArcActivatorService.toId('not an id'));
        Id accountId = fakeId(Account.SObjectType);
        Assert.areEqual(accountId, SC_ArcActivatorService.toId(String.valueOf(accountId)));
        Assert.areEqual('unknown error', SC_ArcActivatorService.describeErrors(null));
        SC_ArcActivatorService.ActionResult empty = new SC_ArcActivatorService.ActionResult();
        Assert.isFalse(empty.success);
        Assert.isNull(SC_ArcActivatorWorker.truncate(null));
        Assert.areEqual(32000, SC_ArcActivatorWorker.truncate('x'.repeat(40000)).length());
    }
}
