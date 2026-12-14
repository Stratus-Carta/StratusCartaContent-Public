/**
 * Tests for ARC Activator: worker links, dispatcher, cleanup, settings and the fulfillment-asset quantity fix.
 * The Revenue Cloud action layer is mocked (MockActions); SC_ArcActivatorServiceTest covers the real one.
 */
@IsTest
private class SC_ArcActivatorTest {
    private static final String RUN_ID = 'RUN-TEST-1';

    // -------------------------------------------------------------------------------------------------------------
    // Mock action layer
    // -------------------------------------------------------------------------------------------------------------

    private class MockActions implements SC_ArcActivatorActions {
        Boolean failAmend = false;
        Boolean asyncOrder = false;
        Boolean failSubmit = false;
        Boolean failActivate = false;
        String quoteState = SC_ArcActivatorService.READY;
        String orderState = SC_ArcActivatorService.READY;
        Integer amendCalls = 0;
        Integer orderCalls = 0;
        Integer activateCalls = 0;
        Integer submitCalls = 0;
        Id opportunityId;

        public SC_ArcActivatorService.ActionResult amend(Id assetId, Datetime startDate, String outputType) {
            amendCalls++;
            if (failAmend) {
                return new SC_ArcActivatorService.ActionResult(false, null, 'initiateAmendment: mocked failure');
            }
            Asset a = [SELECT AccountId FROM Asset WHERE Id = :assetId];
            if (outputType == SC_ArcActivatorConfig.OUTPUT_ORDER) {
                return new SC_ArcActivatorService.ActionResult(true, newOrder(a.AccountId, null), null);
            }
            Quote q = new Quote(
                Name = 'Amendment ' + assetId,
                OpportunityId = opportunityId,
                Pricebook2Id = Test.getStandardPricebookId()
            );
            insert q;
            SC_ArcActivatorService.ActionResult result = new SC_ArcActivatorService.ActionResult(true, q.Id, null);
            result.requestId = 'amend-request';
            return result;
        }

        public SC_ArcActivatorService.ActionResult createOrderFromQuote(Id quoteId) {
            orderCalls++;
            Id accountId = [SELECT AccountId FROM Opportunity WHERE Id = :opportunityId].AccountId;
            Id orderId = newOrder(accountId, quoteId);
            SC_ArcActivatorService.ActionResult result = new SC_ArcActivatorService.ActionResult(
                true,
                asyncOrder ? null : orderId,
                null
            );
            result.requestId = 'order-request';
            return result;
        }

        public Map<Id, String> activateOrders(Set<Id> orderIds) {
            activateCalls++;
            Map<Id, String> errors = new Map<Id, String>();
            if (failActivate) {
                for (Id orderId : orderIds) {
                    errors.put(orderId, 'Activate order: mocked failure');
                }
            }
            return errors;
        }

        public SC_ArcActivatorService.ActionResult submitOrder(Id orderId) {
            submitCalls++;
            if (failSubmit) {
                return new SC_ArcActivatorService.ActionResult(false, orderId, 'submitOrder: mocked failure');
            }
            SC_ArcActivatorService.ActionResult result = new SC_ArcActivatorService.ActionResult(true, orderId, null);
            result.requestId = 'submit-request';
            return result;
        }

        public Map<Id, String> readiness(Set<Id> recordIds) {
            Map<Id, String> states = new Map<Id, String>();
            for (Id recordId : recordIds) {
                states.put(recordId, recordId.getSobjectType() == Quote.SObjectType ? quoteState : orderState);
            }
            return states;
        }

        public Map<Id, Id> findOrdersForQuotes(Set<Id> quoteIds) {
            return new SC_ArcActivatorService().findOrdersForQuotes(quoteIds);
        }

        private Id newOrder(Id accountId, Id quoteId) {
            Order o = new Order(
                AccountId = accountId,
                EffectiveDate = Date.today(),
                Status = 'Draft',
                Pricebook2Id = Test.getStandardPricebookId(),
                QuoteId = quoteId
            );
            insert o;
            PricebookEntry pbe = [SELECT Id, Product2Id FROM PricebookEntry WHERE Product2.Name = 'ARC Test Bundle' LIMIT 1];
            insert new OrderItem(
                OrderId = o.Id,
                PricebookEntryId = pbe.Id,
                Product2Id = pbe.Product2Id,
                Quantity = 1,
                UnitPrice = 0
            );
            return o.Id;
        }
    }

    // -------------------------------------------------------------------------------------------------------------
    // Data
    // -------------------------------------------------------------------------------------------------------------

    @TestSetup
    static void makeData() {
        Account acc = new Account(Name = 'ARC Test Cafe');
        insert acc;
        insert new Opportunity(AccountId = acc.Id, Name = 'ARC Test', StageName = 'Prospecting', CloseDate = Date.today());

        Product2 bundle = new Product2(Name = 'ARC Test Bundle', IsActive = true);
        Product2 part = new Product2(Name = 'ARC Test Component', IsActive = true);
        insert new List<Product2>{ bundle, part };
        insert new PricebookEntry(
            Pricebook2Id = Test.getStandardPricebookId(),
            Product2Id = bundle.Id,
            UnitPrice = 50,
            IsActive = true
        );

        Asset root = newAsset(acc.Id, bundle.Id, 'Root A', true, true);
        Asset standalone = newAsset(acc.Id, bundle.Id, 'Root B', true, true);
        Asset comp1 = newAsset(acc.Id, part.Id, 'Component 1', true, true);
        Asset comp2 = newAsset(acc.Id, part.Id, 'Component 2', true, true);
        Asset notFlagged = newAsset(acc.Id, bundle.Id, 'Not migrated', false, true);
        insert new List<Asset>{ root, standalone, comp1, comp2, notFlagged };

        insert new List<AssetRelationship>{ bundleLink(root.Id, comp1.Id), bundleLink(root.Id, comp2.Id) };
    }

    private static Asset newAsset(Id accountId, Id productId, String name, Boolean flagged, Boolean lifecycle) {
        return new Asset(
            AccountId = accountId,
            Product2Id = productId,
            Name = name,
            Quantity = 1,
            HasLifecycleManagement = lifecycle,
            SC_Asset_Migration__c = flagged
        );
    }

    private static AssetRelationship bundleLink(Id rootId, Id componentId) {
        return new AssetRelationship(
            AssetId = rootId,
            RelatedAssetId = componentId,
            AssetRole = 'Bundle',
            RelatedAssetRole = 'BundleComponent',
            FromDate = Datetime.now().addDays(-30)
        );
    }

    private static Id accountId() {
        return [SELECT Id FROM Account WHERE Name = 'ARC Test Cafe'].Id;
    }

    private static MockActions mock() {
        // Ignore jobs of a real run in the org: CronTrigger and AsyncApexJob are not test-isolated.
        SC_ArcActivatorDispatcher.ignoreJobsBefore = Datetime.now().addSeconds(-1);
        MockActions m = new MockActions();
        m.opportunityId = [SELECT Id FROM Opportunity WHERE Name = 'ARC Test'].Id;
        SC_ArcActivatorService.setInstance(m);
        // The quote path has the most steps; tests of the order path switch to setting('Order').
        SC_ArcActivatorConfig.settingOverride = setting('Quote');
        return m;
    }

    private static SC_ArcActivatorWorker worker(String runId) {
        return new SC_ArcActivatorWorker(accountId(), runId, SC_ArcActivatorConfig.load());
    }

    /** Runs links until the worker is done or waits; returns the last outcome. */
    private static SC_ArcActivatorWorker.Outcome drive(SC_ArcActivatorWorker w, Integer maxLinks) {
        SC_ArcActivatorWorker.Outcome last;
        for (Integer i = 0; i < maxLinks; i++) {
            last = w.runLink();
            if (last != SC_ArcActivatorWorker.Outcome.CONTINUE_NOW) {
                break;
            }
        }
        return last;
    }

    private static Map<String, Integer> countByStatus() {
        Map<String, Integer> counts = new Map<String, Integer>();
        for (SC_Arc_Activator_Ledger__c row : [SELECT Status__c FROM SC_Arc_Activator_Ledger__c]) {
            Integer n = counts.containsKey(row.Status__c) ? counts.get(row.Status__c) : 0;
            counts.put(row.Status__c, n + 1);
        }
        return counts;
    }

    private static SC_Arc_Activator_Ledger__c rowFor(String assetName) {
        return [
            SELECT Id, Status__c, Step__c, Attempts__c, Error__c, Quote__c, Order__c, Order_Number__c, Root_Asset__c,
                Request_Id__c, Activated_At__c, Submitted_At__c, Completed_At__c
            FROM SC_Arc_Activator_Ledger__c
            WHERE Asset__r.Name = :assetName
            ORDER BY CreatedDate DESC
            LIMIT 1
        ];
    }

    private static SC_Arc_Activator_Setting__mdt setting(String outputType) {
        return new SC_Arc_Activator_Setting__mdt(
            DeveloperName = 'Default',
            Max_Concurrent_Workers__c = 5,
            Phase_1_Chunk_Size__c = 10,
            Phase_2_Chunk_Size__c = 20,
            Wait_Timeout_Minutes__c = 30,
            Max_Attempts__c = 3,
            Amend_Output_Type__c = outputType
        );
    }

    // -------------------------------------------------------------------------------------------------------------
    // Worker
    // -------------------------------------------------------------------------------------------------------------

    @IsTest
    static void happyPathViaQuote() {
        MockActions m = mock();
        SC_ArcActivatorConfig.settingOverride = setting('Quote');

        Test.startTest();
        SC_ArcActivatorWorker.Outcome last = drive(worker(RUN_ID), 20);
        Test.stopTest();

        Assert.areEqual(SC_ArcActivatorWorker.Outcome.DONE, last);
        Map<String, Integer> counts = countByStatus();
        Assert.areEqual(2, counts.get('Completed'), 'two roots completed: ' + counts);
        Assert.areEqual(2, counts.get('Skipped'), 'two bundle components skipped: ' + counts);
        Assert.areEqual(2, m.amendCalls);
        Assert.areEqual(2, m.orderCalls);
        Assert.areEqual(2, m.submitCalls);

        SC_Arc_Activator_Ledger__c rootRow = rowFor('Root A');
        Assert.areEqual('Submitted', rootRow.Step__c);
        Assert.isNotNull(rootRow.Quote__c);
        Assert.isNotNull(rootRow.Order__c);
        Assert.isNotNull(rootRow.Order_Number__c);
        Assert.isNotNull(rootRow.Submitted_At__c);
        Assert.isTrue([SELECT SC_Asset_Migration__c FROM Order WHERE Id = :rootRow.Order__c].SC_Asset_Migration__c);
        Assert.areEqual(
            0,
            [SELECT COUNT() FROM OrderItem WHERE OrderId = :rootRow.Order__c AND SC_Asset_Migration__c = FALSE],
            'order lines stamped after activation'
        );

        SC_Arc_Activator_Ledger__c compRow = rowFor('Component 1');
        Assert.areEqual([SELECT Id FROM Asset WHERE Name = 'Root A'].Id, compRow.Root_Asset__c);
        Assert.areEqual(0, [SELECT COUNT() FROM Asset WHERE SC_Asset_Migration__c = TRUE], 'all flags cleared');
        Assert.isFalse([SELECT SC_Asset_Migration__c FROM Asset WHERE Name = 'Not migrated'].SC_Asset_Migration__c);
    }

    @IsTest
    static void happyPathViaOrder() {
        MockActions m = mock();
        SC_ArcActivatorConfig.settingOverride = setting('Order');

        Test.startTest();
        SC_ArcActivatorWorker.Outcome last = drive(worker(RUN_ID), 20);
        Test.stopTest();

        Assert.areEqual(SC_ArcActivatorWorker.Outcome.DONE, last);
        Assert.areEqual(2, countByStatus().get('Completed'));
        Assert.areEqual(0, m.orderCalls, 'no order-from-quote hop on the order path');
        Assert.isNull(rowFor('Root A').Quote__c);
    }

    @IsTest
    static void amendFailureKeepsFlagAndRetriesNextRun() {
        MockActions m = mock();
        m.failAmend = true;

        Test.startTest();
        drive(worker(RUN_ID), 10);
        Assert.areEqual(2, countByStatus().get('Failed'));
        Assert.areEqual(4, [SELECT COUNT() FROM Asset WHERE SC_Asset_Migration__c = TRUE], 'failed roots keep flags');

        // Same run: nothing is re-seeded.
        Assert.areEqual(SC_ArcActivatorWorker.Outcome.DONE, worker(RUN_ID).runLink());
        Assert.isFalse(SC_ArcActivatorDispatcher.accountHasWork(accountId(), RUN_ID));

        // Next run: the failed assets are seeded again.
        Assert.isTrue(SC_ArcActivatorDispatcher.accountHasWork(accountId(), 'RUN-TEST-2'));
        m.failAmend = false;
        SC_ArcActivatorWorker.Outcome last = drive(worker('RUN-TEST-2'), 20);
        Test.stopTest();

        Assert.areEqual(SC_ArcActivatorWorker.Outcome.DONE, last);
        Assert.areEqual(2, countByStatus().get('Completed'));
        Assert.areEqual(2, countByStatus().get('Failed'), 'history kept');
    }

    @IsTest
    static void asyncOrderCreationIsNotRequestedTwice() {
        MockActions m = mock();
        m.asyncOrder = true;

        Test.startTest();
        SC_ArcActivatorWorker.Outcome last = drive(worker(RUN_ID), 20);
        Test.stopTest();

        Assert.areEqual(SC_ArcActivatorWorker.Outcome.DONE, last);
        Assert.areEqual(2, m.orderCalls, 'one order request per root');
        Assert.areEqual(2, countByStatus().get('Completed'));
    }

    @IsTest
    static void waitsForPricingThenTimesOut() {
        MockActions m = mock();
        m.quoteState = SC_ArcActivatorService.WAIT;
        SC_ArcActivatorWorker w = worker(RUN_ID);

        Test.startTest();
        Assert.areEqual(SC_ArcActivatorWorker.Outcome.WAIT, drive(w, 10));
        Assert.areEqual('Amended', rowFor('Root A').Step__c);
        Assert.areEqual(0, m.orderCalls);

        List<SC_Arc_Activator_Ledger__c> rows = [
            SELECT Id
            FROM SC_Arc_Activator_Ledger__c
            WHERE Status__c = 'In Progress'
        ];
        for (SC_Arc_Activator_Ledger__c row : rows) {
            row.Last_Step_At__c = Datetime.now().addHours(-2);
        }
        update rows;
        SC_ArcActivatorWorker.Outcome last = drive(w, 10);
        Test.stopTest();

        Assert.areEqual(SC_ArcActivatorWorker.Outcome.DONE, last);
        SC_Arc_Activator_Ledger__c rootRow = rowFor('Root A');
        Assert.areEqual('Failed', rootRow.Status__c);
        Assert.isTrue(rootRow.Error__c.contains('Timed out'));
    }

    @IsTest
    static void failedQuotePricingFailsAfterMaxAttempts() {
        MockActions m = mock();
        m.quoteState = SC_ArcActivatorService.FAILED_PREFIX + 'calculation status PriceCalculationFailed';

        Test.startTest();
        drive(worker(RUN_ID), 20);
        Test.stopTest();

        SC_Arc_Activator_Ledger__c rootRow = rowFor('Root A');
        Assert.areEqual('Failed', rootRow.Status__c);
        Assert.areEqual(3, rootRow.Attempts__c);
        Assert.isTrue(rootRow.Error__c.contains('PriceCalculationFailed'));
    }

    @IsTest
    static void activationFailureRetriesThenFails() {
        MockActions m = mock();
        m.failActivate = true;

        Test.startTest();
        drive(worker(RUN_ID), 20);
        Test.stopTest();

        SC_Arc_Activator_Ledger__c rootRow = rowFor('Root A');
        Assert.areEqual('Failed', rootRow.Status__c);
        Assert.areEqual('Ordered', rootRow.Step__c);
        Assert.areEqual(0, m.submitCalls);
    }

    @IsTest
    static void submitFailureRetriesThenFails() {
        MockActions m = mock();
        m.failSubmit = true;

        Test.startTest();
        drive(worker(RUN_ID), 20);
        Test.stopTest();

        SC_Arc_Activator_Ledger__c rootRow = rowFor('Root A');
        Assert.areEqual('Failed', rootRow.Status__c);
        Assert.areEqual('Activated', rootRow.Step__c);
        Assert.areEqual(3, rootRow.Attempts__c);
        Assert.areEqual(6, m.submitCalls, 'three tries per root');
        Assert.isTrue([SELECT SC_Asset_Migration__c FROM Asset WHERE Name = 'Root A'].SC_Asset_Migration__c);
    }

    @IsTest
    static void seedRejectsUnflaggedRootAndNonLifecycleAsset() {
        mock();
        Asset root = [SELECT Id FROM Asset WHERE Name = 'Root A'];
        root.SC_Asset_Migration__c = false;
        Asset standalone = [SELECT Id FROM Asset WHERE Name = 'Root B'];
        standalone.HasLifecycleManagement = false;
        update new List<Asset>{ root, standalone };

        Test.startTest();
        Assert.areEqual(SC_ArcActivatorWorker.Outcome.CONTINUE_NOW, worker(RUN_ID).runLink());
        Test.stopTest();

        Assert.areEqual('Failed', rowFor('Component 1').Status__c);
        Assert.isTrue(rowFor('Component 1').Error__c.contains('not flagged'));
        Assert.areEqual('Failed', rowFor('Root B').Status__c);
        Assert.isTrue(rowFor('Root B').Error__c.contains('lifecycle'));
    }

    @IsTest
    static void finalizerChargesInFlightRowsAndFailsAtMax() {
        mock();
        SC_ArcActivatorWorker w = worker(RUN_ID);
        w.runLink(); // seed
        Set<Id> inFlight = new Map<Id, SC_Arc_Activator_Ledger__c>(
                [SELECT Id FROM SC_Arc_Activator_Ledger__c WHERE Status__c = 'Queued']
            )
            .keySet();
        SC_ArcActivatorWorker.Recovery recovery = new SC_ArcActivatorWorker.Recovery(
            accountId(),
            RUN_ID,
            SC_ArcActivatorConfig.load()
        );
        recovery.inFlightRowIds = inFlight;

        Test.startTest();
        recovery.handleUncaught('System.LimitException: Too many SOQL queries');
        Assert.areEqual(1, rowFor('Root A').Attempts__c);
        Assert.areEqual('Queued', rowFor('Root A').Status__c);
        recovery.handleUncaught('again');
        recovery.handleUncaught('and again');
        Test.stopTest();

        Assert.areEqual('Failed', rowFor('Root A').Status__c);
        Assert.isTrue(rowFor('Root A').Error__c.contains('Uncaught failure'));
    }

    @IsTest
    static void retriedRowRunsAlone() {
        MockActions m = mock();
        SC_ArcActivatorWorker w = worker(RUN_ID);
        w.runLink(); // seed
        SC_Arc_Activator_Ledger__c rootRow = rowFor('Root B');
        rootRow.Attempts__c = 1;
        update rootRow;

        Test.startTest();
        w.runLink();
        Test.stopTest();

        Assert.areEqual(1, m.amendCalls, 'the retried row is processed on its own');
        Assert.areEqual('In Progress', rowFor('Root B').Status__c);
        Assert.areEqual('Queued', rowFor('Root A').Status__c);
    }

    @IsTest
    static void queueableExecutesOneLink() {
        mock();
        Test.startTest();
        System.enqueueJob(worker(RUN_ID));
        Test.stopTest();
        Assert.areEqual(2, countByStatus().get('Queued'), 'first link seeds the ledger');
    }

    @IsTest
    static void enqueueNextStampsJobIdOnOpenRows() {
        mock();
        worker(RUN_ID).runLink(); // seed
        SC_ArcActivatorWorker.allowChainInTests = true;

        Test.startTest();
        Id jobId = SC_ArcActivatorWorker.enqueueNext(worker(RUN_ID), 0);
        SC_ArcActivatorWorker.allowChainInTests = false;
        Test.stopTest();

        Assert.isNotNull(jobId);
        String stamped = [SELECT Job_Id__c FROM SC_Arc_Activator_Ledger__c WHERE Asset__r.Name = 'Root A'].Job_Id__c;
        Assert.areEqual(jobId, Id.valueOf(stamped));
    }

    // -------------------------------------------------------------------------------------------------------------
    // Dispatcher
    // -------------------------------------------------------------------------------------------------------------

    @IsTest
    static void dispatcherStartsAndSeedsAccount() {
        mock();
        Test.startTest();
        Id jobId = SC_ArcActivatorDispatcher.start(5, 10, 3);
        Test.stopTest();

        Assert.isNotNull(jobId);
        Integer workers = [SELECT COUNT() FROM AsyncApexJob WHERE ApexClass.Name = 'SC_ArcActivatorWorker'];
        Integer seeded = [SELECT COUNT() FROM SC_Arc_Activator_Ledger__c];
        Assert.isTrue(workers == 1 || seeded == 4, 'one worker dispatched for the account (' + workers + ', ' + seeded + ')');
        Assert.isTrue(SC_ArcActivatorDispatcher.hasRemainingWork('RUN-OTHER'));
    }

    @IsTest
    static void dispatcherReschedulesWhileWorkRemains() {
        mock();
        SC_ArcActivatorDispatcher.rescheduleInTests = true;
        SC_ArcActivatorDispatcher d = new SC_ArcActivatorDispatcher(SC_ArcActivatorConfig.load(), RUN_ID, 1, null);

        Test.startTest();
        d.finish(null);
        Assert.isTrue(SC_ArcActivatorDispatcher.isDispatcherLive(), 'next pass scheduled');
        Assert.isTrue(SC_ArcActivatorDispatcher.stop() >= 1);
        Test.stopTest();

        Assert.isFalse(SC_ArcActivatorDispatcher.isDispatcherLive());
    }

    @IsTest
    static void dispatcherStopsWhenNothingRemains() {
        mock();
        drive(worker(RUN_ID), 20);
        SC_ArcActivatorDispatcher.rescheduleInTests = true;
        SC_ArcActivatorDispatcher d = new SC_ArcActivatorDispatcher(SC_ArcActivatorConfig.load(), RUN_ID, 1, null);

        Test.startTest();
        Assert.isFalse(SC_ArcActivatorDispatcher.hasRemainingWork(RUN_ID));
        List<Id> accounts = (List<Id>) d.start((Database.BatchableContext) null);
        d.finish(null);
        Test.stopTest();

        Assert.isTrue(accounts.isEmpty(), 'no flagged assets, no open rows');
        Assert.isFalse(SC_ArcActivatorDispatcher.isDispatcherLive());
    }

    @IsTest
    static void dispatcherSkipsAccountWithoutWork() {
        mock();
        drive(worker(RUN_ID), 20);
        SC_ArcActivatorDispatcher d = new SC_ArcActivatorDispatcher(SC_ArcActivatorConfig.load(), RUN_ID, 1, null);

        Test.startTest();
        d.execute(null, new List<Id>{ accountId() });
        Test.stopTest();

        Assert.areEqual(0, [SELECT COUNT() FROM AsyncApexJob WHERE ApexClass.Name = 'SC_ArcActivatorWorker']);
    }

    // -------------------------------------------------------------------------------------------------------------
    // Cleanup
    // -------------------------------------------------------------------------------------------------------------

    @IsTest
    static void cleanupDryRunThenDeletesOnlyTrackedRecords() {
        mock();
        drive(worker(RUN_ID), 20);
        Id opportunityId = [SELECT Id FROM Opportunity WHERE Name = 'ARC Test'].Id;
        Quote unrelated = new Quote(Name = 'Someone else\'s quote', OpportunityId = opportunityId);
        insert unrelated;
        Order unflagged = new Order(
            AccountId = accountId(),
            EffectiveDate = Date.today(),
            Status = 'Draft',
            Pricebook2Id = Test.getStandardPricebookId()
        );
        insert unflagged;
        Integer quotesBefore = [SELECT COUNT() FROM Quote];

        String preview = SC_ArcActivatorCleanupBatch.preview();
        Assert.areEqual(quotesBefore, [SELECT COUNT() FROM Quote], 'dry run deletes nothing');
        Assert.isTrue(preview.contains('DRY RUN'), preview);
        Assert.isTrue(preview.contains('rows 2'), preview);

        Test.startTest();
        SC_ArcActivatorCleanupBatch.run(false);
        Test.stopTest();

        Assert.areEqual(0, [SELECT COUNT() FROM Order WHERE SC_Asset_Migration__c = TRUE]);
        Assert.areEqual(1, [SELECT COUNT() FROM Quote WHERE Id = :unrelated.Id], 'untracked quote kept');
        Assert.areEqual(1, [SELECT COUNT() FROM Order WHERE Id = :unflagged.Id], 'untracked order kept');
        Assert.areEqual(quotesBefore - 2, [SELECT COUNT() FROM Quote]);
        Assert.areEqual(
            2,
            [SELECT COUNT() FROM SC_Arc_Activator_Ledger__c WHERE Cleaned_Up_At__c != NULL AND Order_Number__c != NULL]
        );
        Assert.areEqual(4, [SELECT COUNT() FROM SC_Arc_Activator_Ledger__c], 'ledger kept');
    }

    @IsTest
    static void cleanupDeletesDroPlansAndFulfillmentOrdersOfTrackedOrdersOnly() {
        mock();
        drive(worker(RUN_ID), 20);
        List<Id> orderIds = new List<Id>();
        for (SC_Arc_Activator_Ledger__c row : [SELECT Order__c FROM SC_Arc_Activator_Ledger__c WHERE Order__c != NULL]) {
            orderIds.add(row.Order__c);
        }
        Assert.isFalse(orderIds.isEmpty());
        FulfillmentPlan tracked = new FulfillmentPlan(State = 'Completed', SourceIdentifier = String.valueOf(orderIds[0]));
        FulfillmentPlan other = new FulfillmentPlan(State = 'Completed', SourceIdentifier = String.valueOf(accountId()));
        insert new List<FulfillmentPlan>{ tracked, other };
        insert new FulfillmentStep(
            Name = 'Service Live',
            State = 'Completed',
            StepType = 'AutoTask',
            FulfillmentPlanId = tracked.Id
        );
        insert new FulfillmentOrder(
            FulfilledToName = 'ARC Test',
            Status = 'Draft',
            Type = 'Warehouse',
            OrderId = orderIds[0],
            AccountId = accountId()
        );

        Assert.isTrue(SC_ArcActivatorCleanupBatch.preview().contains('plans 1'));

        Test.startTest();
        SC_ArcActivatorCleanupBatch.run(false);
        Test.stopTest();

        Assert.areEqual(0, [SELECT COUNT() FROM FulfillmentPlan WHERE Id = :tracked.Id], 'plan of a tracked order deleted');
        Assert.areEqual(0, [SELECT COUNT() FROM FulfillmentStep], 'its steps deleted');
        Assert.areEqual(1, [SELECT COUNT() FROM FulfillmentPlan WHERE Id = :other.Id], 'other plan kept');
        Assert.areEqual(0, [SELECT COUNT() FROM FulfillmentOrder], 'fulfillment order deleted');
    }

    // -------------------------------------------------------------------------------------------------------------
    // Settings
    // -------------------------------------------------------------------------------------------------------------

    @IsTest
    static void configClampsAndOverrides() {
        SC_ArcActivatorConfig.settingOverride = new SC_Arc_Activator_Setting__mdt(
            Max_Concurrent_Workers__c = 500,
            Phase_1_Chunk_Size__c = 0,
            Phase_2_Chunk_Size__c = null,
            Wait_Timeout_Minutes__c = 1,
            Max_Attempts__c = 99,
            Amend_Output_Type__c = 'Order'
        );
        SC_ArcActivatorConfig fromSetting = SC_ArcActivatorConfig.load();
        Assert.areEqual(50, fromSetting.maxWorkers);
        Assert.areEqual(1, fromSetting.phase1Chunk);
        Assert.areEqual(20, fromSetting.phase2Chunk);
        Assert.areEqual(5, fromSetting.waitTimeoutMinutes);
        Assert.areEqual(5, fromSetting.maxAttempts);
        Assert.areEqual('Order', fromSetting.amendOutputType);
        SC_ArcActivatorConfig.settingOverride = new SC_Arc_Activator_Setting__mdt(Amend_Output_Type__c = 'Quote');
        Assert.areEqual('Quote', SC_ArcActivatorConfig.load().amendOutputType);
        SC_ArcActivatorConfig.settingOverride = new SC_Arc_Activator_Setting__mdt();
        Assert.areEqual('Order', SC_ArcActivatorConfig.load().amendOutputType, 'blank setting = Order');

        SC_ArcActivatorConfig overridden = SC_ArcActivatorConfig.load(7, 70, -1);
        Assert.areEqual(7, overridden.phase1Chunk);
        Assert.areEqual(50, overridden.phase2Chunk);
        Assert.areEqual(1, overridden.maxWorkers);
        Assert.isTrue(overridden.toString().contains('phase1Chunk=7'));

        SC_ArcActivatorConfig.settingOverride = null;
        SC_ArcActivatorConfig fromMetadata = SC_ArcActivatorConfig.load();
        Assert.isTrue(fromMetadata.maxWorkers >= 1 && fromMetadata.maxWorkers <= 50);
    }

    // -------------------------------------------------------------------------------------------------------------
    // Fulfillment-asset quantity fix
    // -------------------------------------------------------------------------------------------------------------

    @IsTest
    static void quantityFixCopiesMigrationLineQuantity() {
        Product2 p = [SELECT Id FROM Product2 WHERE Name = 'ARC Test Component'];
        SC_FulfillmentAssetQtyFixHandler.quantityOverride = 1;

        Test.startTest();
        FulfillmentAsset zero = new FulfillmentAsset(Name = 'Fibre Line', ProductId = p.Id, AccountId = accountId(), Quantity = 0);
        FulfillmentAsset two = new FulfillmentAsset(Name = 'ONT', ProductId = p.Id, AccountId = accountId(), Quantity = 2);
        insert new List<FulfillmentAsset>{ zero, two };
        Test.stopTest();

        Assert.areEqual(1, [SELECT Quantity FROM FulfillmentAsset WHERE Id = :zero.Id].Quantity);
        Assert.areEqual(2, [SELECT Quantity FROM FulfillmentAsset WHERE Id = :two.Id].Quantity, 'non-zero untouched');
    }

    @IsTest
    static void quantityFixIgnoresAssetsWithoutMigrationLine() {
        Product2 p = [SELECT Id FROM Product2 WHERE Name = 'ARC Test Component'];
        Test.startTest();
        FulfillmentAsset zero = new FulfillmentAsset(Name = 'Fibre Line', ProductId = p.Id, AccountId = accountId(), Quantity = 0);
        insert zero;
        Integer fixedCount = SC_FulfillmentAssetQtyFixHandler.fixFulfillmentAssets(new Set<Id>{ zero.Id });
        Test.stopTest();

        Assert.areEqual(0, fixedCount);
        Assert.areEqual(0, [SELECT Quantity FROM FulfillmentAsset WHERE Id = :zero.Id].Quantity);
        Assert.areEqual(0, SC_FulfillmentAssetQtyFixHandler.fixFulfillmentAssets(null));
    }
}
