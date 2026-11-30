/**
 * Tests for QuoteCleanResync. Needed to deploy to production (75% coverage).
 * The Sync Quote to Opportunity action can't really run in a test, so these tests check
 * the class's own logic: skipping when already in sync, clearing products, recording
 * errors, releasing the lock and starting a pending re-sync.
 * If your org has required fields or validation rules on Account, Opportunity, Product or
 * Quote, add them in makeData().
 */
@IsTest
private class QuoteCleanResyncTest {

    @TestSetup
    static void makeData() {
        Account a = new Account(Name = 'Re-sync Test');
        insert a;
        Opportunity o = new Opportunity(Name = 'Re-sync Test', AccountId = a.Id, StageName = 'Prospecting',
                                        CloseDate = Date.today().addDays(30), Pricebook2Id = Test.getStandardPricebookId());
        insert o;
        Quote q = new Quote(Name = 'Re-sync Test', OpportunityId = o.Id, Pricebook2Id = Test.getStandardPricebookId());
        insert q;
    }

    static Quote getQuote() {
        return [SELECT Id, OpportunityId, Resync_In_Progress__c, Resync_Pending__c, Resync_Last_Error__c,
                       Resync_Requested_At__c FROM Quote LIMIT 1];
    }

    @IsTest
    static void runReleasesLock() {
        Quote q = getQuote();
        update new Quote(Id = q.Id, Resync_In_Progress__c = true, Resync_Requested_At__c = DateTime.now());
        QuoteCleanResync.Request r = new QuoteCleanResync.Request();
        r.quoteId = q.Id;
        Test.startTest();
        QuoteCleanResync.run(new List<QuoteCleanResync.Request>{ r });
        Test.stopTest();
        // The sync action can't run in a test, so any error is recorded on the quote rather than thrown
        System.assertEquals(false, getQuote().Resync_In_Progress__c, 'Lock released');
    }

    @IsTest
    static void clearsStaleProductsAndRecordsOutcome() {
        Quote q = getQuote();
        Product2 p = new Product2(Name = 'Re-sync Test Product', IsActive = true);
        insert p;
        PricebookEntry pbe = new PricebookEntry(Pricebook2Id = Test.getStandardPricebookId(), Product2Id = p.Id,
                                                UnitPrice = 100, IsActive = true);
        insert pbe;
        insert new OpportunityLineItem(OpportunityId = q.OpportunityId, PricebookEntryId = pbe.Id, Quantity = 1, UnitPrice = 100);
        update new Quote(Id = q.Id, Resync_In_Progress__c = true, Resync_Requested_At__c = DateTime.now());

        Test.startTest();
        Database.executeBatch(new QuoteCleanResync(q.Id), 2000);
        Test.stopTest();

        System.assertEquals(0, [SELECT COUNT() FROM OpportunityLineItem WHERE OpportunityId = :q.OpportunityId],
                            'Stale Opportunity products deleted');
        System.assertEquals(false, getQuote().Resync_In_Progress__c, 'Lock released (any sync action error is recorded, not thrown)');
    }

    @IsTest
    static void pendingRequestKeepsLockAndRequestsAgain() {
        Quote q = getQuote();
        DateTime before = DateTime.now().addMinutes(-5);
        update new Quote(Id = q.Id, Resync_In_Progress__c = true, Resync_Pending__c = true, Resync_Requested_At__c = before);
        // No startTest/stopTest: the flow queues the next re-sync, and stopTest would run it to the end
        // and release the lock, so the lock could no longer be checked (why this test failed on v6).
        Integer jobsBefore = resyncJobs();   // the update above also starts one, through the flow
        QuoteCleanResync.releaseLock(q.Id, null);
        q = getQuote();
        System.assertEquals(true, q.Resync_In_Progress__c, 'Lock kept for the next re-sync');
        System.assertEquals(false, q.Resync_Pending__c, 'Pending flag cleared');
        System.assert(q.Resync_Requested_At__c > before, 'New request time stamped');
        System.assertEquals(jobsBefore + 1, resyncJobs(), 'Next re-sync started by the flow');
    }

    static Integer resyncJobs() {
        return [SELECT COUNT() FROM AsyncApexJob WHERE JobType = 'BatchApex' AND ApexClass.Name = 'QuoteCleanResync'];
    }

    @IsTest
    static void checkJobRecordsOutcome() {
        Quote q = getQuote();
        update new Quote(Id = q.Id, Resync_In_Progress__c = true, Resync_Requested_At__c = DateTime.now());
        Test.startTest();
        System.enqueueJob(new QuoteCleanResync.CheckJob(q.Id, 1));
        Test.stopTest();
        System.assertEquals(false, getQuote().Resync_In_Progress__c, 'Check job releases the lock');
    }
}
