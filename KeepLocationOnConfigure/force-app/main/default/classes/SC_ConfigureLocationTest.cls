/**
 * Tests for Keep Location on Configure: SC_ConfigureLocationController and SC_ConfigureLocationCopyQueueable.
 * The Place Sales Transaction call cannot run in unit tests, so the tests check the copy graph it would get.
 */
@IsTest
private class SC_ConfigureLocationTest {

    @TestSetup
    static void setup() {
        Account acct = new Account(Name = 'Test Customer');
        insert acct;
        Opportunity opp = new Opportunity(
            Name = 'Test Opportunity', AccountId = acct.Id, StageName = 'Prospecting', CloseDate = Date.today().addMonths(1)
        );
        insert opp;
        Quote q = new Quote(Name = 'Test Quote', OpportunityId = opp.Id, Pricebook2Id = Test.getStandardPricebookId());
        insert q;
        insert new List<QuoteLineItemRecipient>{
            new QuoteLineItemRecipient(Name = 'Site A', QuoteId = q.Id, RecipientType = 'Location', ServiceStreet = '1 First St'),
            new QuoteLineItemRecipient(Name = 'Site B', QuoteId = q.Id, RecipientType = 'Location', ServiceStreet = '2 Second St'),
            new QuoteLineItemRecipient(Name = 'Site C', QuoteId = q.Id, RecipientType = 'Location')
        };
        List<Product2> products = new List<Product2>{
            new Product2(Name = 'Test Bundle', IsActive = true),
            new Product2(Name = 'Test Option', IsActive = true)
        };
        insert products;
        List<PricebookEntry> entries = new List<PricebookEntry>();
        for (Product2 p : products) {
            entries.add(new PricebookEntry(
                Pricebook2Id = Test.getStandardPricebookId(), Product2Id = p.Id, UnitPrice = 10, IsActive = true
            ));
        }
        insert entries;
    }

    private static Quote quote() {
        return [SELECT Id FROM Quote LIMIT 1];
    }

    private static List<QuoteLineItemRecipient> locations() {
        return [SELECT Id, Name FROM QuoteLineItemRecipient ORDER BY Name];
    }

    private static Product2 product(String name) {
        return [SELECT Id FROM Product2 WHERE Name = :name];
    }

    private static QuoteLineItem saveLine(Id quoteId, String productName, Id recipientId) {
        Product2 p = product(productName);
        PricebookEntry pbe = [SELECT Id FROM PricebookEntry WHERE Product2Id = :p.Id LIMIT 1];
        QuoteLineItem line = new QuoteLineItem(
            QuoteId = quoteId, Product2Id = p.Id, PricebookEntryId = pbe.Id,
            QuoteLineItemRecipientId = recipientId, Quantity = 2, UnitPrice = 10, ServiceDate = Date.today()
        );
        insert line;
        return line;
    }

    private static List<Id> ids(List<QuoteLineItemRecipient> recipients, Integer fromIndex) {
        List<Id> result = new List<Id>();
        for (Integer i = fromIndex; i < recipients.size(); i++) {
            result.add(recipients[i].Id);
        }
        return result;
    }

    @IsTest
    static void contextListsQuoteLocations() {
        Map<String, Object> context = SC_ConfigureLocationController.getContext(quote().Id);
        Assert.areEqual(3, ((List<Id>) context.get('quoteRecipientIds')).size(), 'All quote locations');
        Map<String, Object> notAQuote = SC_ConfigureLocationController.getContext(UserInfo.getUserId());
        Assert.areEqual(0, ((List<Id>) notAQuote.get('quoteRecipientIds')).size(), 'Not a quote: no locations');
    }

    @IsTest
    static void copyNowCopiesSavedBundleToEveryOtherLocation() {
        Quote q = quote();
        List<QuoteLineItemRecipient> locs = locations();
        QuoteLineItem root = saveLine(q.Id, 'Test Bundle', locs[0].Id);
        QuoteLineItem child = saveLine(q.Id, 'Test Option', locs[0].Id);
        ProductRelationshipType relType = new ProductRelationshipType(
            Name = 'Test Bundle Component', MainProductRoleCat = 'Bundle', AssociatedProductRoleCat = 'BundleComponent'
        );
        insert relType;
        insert new QuoteLineRelationship(
            MainQuoteLineId = root.Id, AssociatedQuoteLineId = child.Id, ProductRelationshipTypeId = relType.Id,
            AssociatedQuoteLinePricing = 'IncludedInBundlePrice', AssociatedQuantScaleMethod = 'Proportional'
        );
        List<Id> productIds = new List<Id>{ product('Test Bundle').Id };

        Test.startTest();
        Boolean saved = SC_ConfigureLocationController.isSaved(q.Id, productIds, locs[0].Id, ids(locs, 1), 0);
        Map<String, Object> result = SC_ConfigureLocationController.copyNow(
            q.Id, productIds, locs[0].Id, ids(locs, 1), System.now().getTime() - 1000
        );
        Test.stopTest();

        Assert.isTrue(saved, 'Saved bundle found');
        Assert.areEqual(SC_ConfigureLocationController.COPIED, result.get('status'), 'Copied');
        // Quote + per other location (2): root, child, relationship.
        List<RevSalesTrxn.RecordWithReferenceRequest> graph = SC_ConfigureLocationCopyQueueable.lastGraph;
        Assert.areEqual(1 + 2 * 3, graph.size(), 'One full copy per other location');
    }

    @IsTest
    static void copyNowWaitsWhileNothingIsSaved() {
        Quote q = quote();
        List<QuoteLineItemRecipient> locs = locations();
        List<Id> productIds = new List<Id>{ product('Test Bundle').Id };
        Map<String, Object> result = SC_ConfigureLocationController.copyNow(q.Id, productIds, locs[0].Id, ids(locs, 1), 0);
        Assert.areEqual(SC_ConfigureLocationController.NOT_SAVED_YET, result.get('status'), 'Nothing saved yet');
        Assert.isFalse(SC_ConfigureLocationController.isSaved(q.Id, productIds, locs[0].Id, ids(locs, 1), 0), 'Not saved');
    }

    @IsTest
    static void nothingToCopyWithoutAnotherQuoteLocation() {
        Quote q = quote();
        List<QuoteLineItemRecipient> locs = locations();
        saveLine(q.Id, 'Test Bundle', locs[0].Id);
        List<Id> productIds = new List<Id>{ product('Test Bundle').Id };

        Map<String, Object> sameLocation = SC_ConfigureLocationController.copyNow(
            q.Id, productIds, locs[0].Id, new List<Id>{ locs[0].Id }, 0
        );
        Map<String, Object> foreignPrimary = SC_ConfigureLocationController.copyNow(
            q.Id, productIds, UserInfo.getUserId(), ids(locs, 1), 0
        );
        Map<String, Object> noProducts = SC_ConfigureLocationController.copyNow(q.Id, new List<Id>(), locs[0].Id, ids(locs, 1), 0);

        Assert.areEqual('Nothing to copy', sameLocation.get('detail'), 'Only the first location');
        Assert.areEqual('Nothing to copy', foreignPrimary.get('detail'), 'First location not on the quote');
        Assert.areEqual('Nothing to copy', noProducts.get('detail'), 'No configured product');
    }

    @IsTest
    static void linesSavedBeforeTheConfiguratorOpenedAreNotCopied() {
        Quote q = quote();
        List<QuoteLineItemRecipient> locs = locations();
        saveLine(q.Id, 'Test Bundle', locs[0].Id);
        Map<String, Object> result = SC_ConfigureLocationController.copyNow(
            q.Id, new List<Id>{ product('Test Bundle').Id }, locs[0].Id, ids(locs, 1),
            System.now().addMinutes(10).getTime()
        );
        Assert.areEqual(SC_ConfigureLocationController.NOT_SAVED_YET, result.get('status'), 'Older line ignored');
    }

    @IsTest
    static void bundleAlreadyCopiedIsSkipped() {
        Quote q = quote();
        List<QuoteLineItemRecipient> locs = locations();
        saveLine(q.Id, 'Test Bundle', locs[0].Id);
        saveLine(q.Id, 'Test Bundle', locs[1].Id); // the copy
        // The copy has the same CreatedDate second as the original, so the original still counts as newer only
        // when it was created later; make the copy clearly newer.
        Test.setCreatedDate(
            [SELECT Id FROM QuoteLineItem WHERE QuoteLineItemRecipientId = :locs[0].Id].Id, System.now().addMinutes(-1)
        );
        Map<String, Object> result = SC_ConfigureLocationController.copyNow(
            q.Id, new List<Id>{ product('Test Bundle').Id }, locs[0].Id, ids(locs, 1), 0
        );
        Assert.areEqual(SC_ConfigureLocationController.NOT_SAVED_YET, result.get('status'), 'Already copied');
    }

    @IsTest
    static void queueCopiesOnlyWhenAnotherLocation() {
        Quote q = quote();
        List<QuoteLineItemRecipient> locs = locations();
        List<Id> productIds = new List<Id>{ product('Test Bundle').Id };

        Test.startTest();
        SC_ConfigureLocationController.queueCopies(q.Id, productIds, locs[0].Id, new List<Id>{ locs[0].Id }, 0);
        Integer sameLocation = Limits.getQueueableJobs();
        SC_ConfigureLocationController.queueCopies(q.Id, productIds, locs[0].Id, ids(locs, 1), 0);
        Integer otherLocation = Limits.getQueueableJobs();
        Test.stopTest();

        Assert.areEqual(0, sameLocation, 'Only the first location: nothing queued');
        Assert.areEqual(1, otherLocation, 'Another location: copy queued');
    }

    @IsTest
    static void jobCopiesSavedBundle() {
        Quote q = quote();
        List<QuoteLineItemRecipient> locs = locations();
        saveLine(q.Id, 'Test Bundle', locs[0].Id);

        Test.startTest();
        System.enqueueJob(new SC_ConfigureLocationCopyQueueable(
            q.Id, new Set<Id>{ product('Test Bundle').Id }, locs[0].Id, ids(locs, 1), UserInfo.getUserId()
        ));
        Test.stopTest();

        Assert.areEqual(3, SC_ConfigureLocationCopyQueueable.lastGraph.size(), 'Quote + one line per other location');
        Assert.isFalse(SC_ConfigureLocationCopyQueueable.lastRunRetried, 'No retry needed');
    }

    @IsTest
    static void jobRetriesWhenNothingIsSaved() {
        Quote q = quote();
        List<QuoteLineItemRecipient> locs = locations();

        Test.startTest();
        System.enqueueJob(new SC_ConfigureLocationCopyQueueable(
            q.Id, new Set<Id>{ product('Test Bundle').Id }, locs[0].Id, ids(locs, 1), UserInfo.getUserId()
        ));
        Test.stopTest();

        Assert.isTrue(SC_ConfigureLocationCopyQueueable.lastRunRetried, 'Looks again later');
    }

    @IsTest
    static void jobStopsAfterLastAttempt() {
        Quote q = quote();
        List<QuoteLineItemRecipient> locs = locations();
        SC_ConfigureLocationCopyQueueable job = new SC_ConfigureLocationCopyQueueable(
            q.Id, new Set<Id>{ product('Test Bundle').Id }, locs[0].Id, ids(locs, 1), UserInfo.getUserId()
        );
        job.attempt = SC_ConfigureLocationCopyQueueable.MAX_ATTEMPTS;
        job.execute(null);
        Assert.isFalse(SC_ConfigureLocationCopyQueueable.lastRunRetried, 'No more retries');
    }

    @IsTest
    static void labelsNameProductsAndLocations() {
        List<QuoteLineItemRecipient> locs = locations();
        Map<String, String> labels = SC_ConfigureLocationController.getCopyLabels(
            new List<Id>{ product('Test Bundle').Id }, ids(locs, 1)
        );
        Assert.areEqual('Test Bundle', labels.get('products'), 'Product name');
        Assert.isTrue(labels.get('locations').contains('2 Second St'), 'Street when set');
        Assert.isTrue(labels.get('locations').contains('Site C'), 'Name when no street');
        Map<String, String> empty = SC_ConfigureLocationController.getCopyLabels(null, null);
        Assert.areEqual('', empty.get('products'), 'Nothing asked, nothing returned');
    }

    @IsTest
    static void graphCarriesAttributes() {
        // QuoteLineItemAttribute cannot be inserted in a unit test, so the graph is built from memory.
        Quote q = quote();
        List<QuoteLineItemRecipient> locs = locations();
        Id lineId = fakeId(QuoteLineItem.SObjectType);
        QuoteLineItem line = new QuoteLineItem(
            Id = lineId, QuoteId = q.Id, Product2Id = product('Test Bundle').Id, Quantity = 1, UnitPrice = 10
        );
        QuoteLineItemAttribute attr = new QuoteLineItemAttribute(
            QuoteLineItemId = lineId, AttributeDefinitionId = fakeId(AttributeDefinition.SObjectType), AttributeValue = '1 Gbps'
        );
        SC_ConfigureLocationCopyQueueable job = new SC_ConfigureLocationCopyQueueable(
            q.Id, new Set<Id>{ line.Product2Id }, locs[0].Id, ids(locs, 1), UserInfo.getUserId()
        );
        List<RevSalesTrxn.RecordWithReferenceRequest> graph = job.buildGraph(
            new List<Id>{ lineId, fakeId(QuoteLineItem.SObjectType) },
            new Map<Id, QuoteLineItem>{ lineId => line },
            new List<QuoteLineRelationship>{ new QuoteLineRelationship(MainQuoteLineId = lineId, AssociatedQuoteLineId = lineId) },
            new Map<Id, List<QuoteLineItemAttribute>>{ lineId => new List<QuoteLineItemAttribute>{ attr } }
        );
        // Quote + per other location (2): line, attribute, relationship.
        Assert.areEqual(1 + 2 * 3, graph.size(), 'Line, attribute and relationship per location');
    }

    private static Integer fakeCount = 0;
    private static Id fakeId(Schema.SObjectType objectType) {
        fakeCount++;
        return (Id) (objectType.getDescribe().getKeyPrefix() + String.valueOf(fakeCount).leftPad(12, '0'));
    }

    @IsTest
    static void graphValuesAreIsoStrings() {
        Assert.areEqual('2026-01-31', SC_ConfigureLocationCopyQueueable.toGraphValue(Date.newInstance(2026, 1, 31)), 'Date');
        Assert.areEqual(
            '2026-01-31T10:20:30.000Z',
            SC_ConfigureLocationCopyQueueable.toGraphValue(Datetime.newInstanceGmt(2026, 1, 31, 10, 20, 30)),
            'Datetime'
        );
        Assert.isNotNull(SC_ConfigureLocationCopyQueueable.toGraphValue(Time.newInstance(1, 2, 3, 0)), 'Time');
        Assert.areEqual(5, SC_ConfigureLocationCopyQueueable.toGraphValue(5), 'Other values unchanged');
        Assert.isFalse(SC_ConfigureLocationCopyQueueable.copyFields().contains('QuoteId'), 'Quote set per copy');
    }
}
