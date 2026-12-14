/**
 * ARC Activator cleanup. For Completed ledger rows (and Failed rows that got a quote or order) it deletes the
 * throwaway records the run created: the fulfillment orders of the migration order (and DRO's link records), its DRO
 * fulfillment plan, the migration order (demoted from Activated first) and the amendment quote. It keeps the fulfillment assets, their junctions to the commercial assets, and the ledger.
 *
 * Only records tracked in the ledger are touched, and an order is only deleted when it carries the migration flag,
 * so quotes and orders that ARC Activator did not create are never deleted. Run a dry run first: it only counts.
 * Before deleting, it sweeps the fulfillment-asset quantity fix once more.
 */
public with sharing class SC_ArcActivatorCleanupBatch implements Database.Batchable<SObject>, Database.Stateful {
    public static final Integer DEFAULT_SCOPE = 10;

    /** Completed rows, and Failed rows that got as far as a quote or order (never submitted: pure throwaways). */
    private static final List<String> STATUSES = new List<String>{
        SC_ArcActivatorWorker.STATUS_COMPLETED,
        SC_ArcActivatorWorker.STATUS_FAILED
    };

    private final Boolean dryRun;
    private final Set<Id> accountIds;

    private Integer rowsSeen = 0;
    private Integer rowsCleaned = 0;
    private Integer quotesDeleted = 0;
    private Integer ordersDeleted = 0;
    private Integer fulfillmentOrdersDeleted = 0;
    private Integer plansDeleted = 0;
    private Integer quantitiesFixed = 0;
    private Integer errors = 0;

    public SC_ArcActivatorCleanupBatch(Boolean dryRun) {
        this(dryRun, null);
    }

    /** @param accountIds limit the cleanup to these accounts (null = all) */
    public SC_ArcActivatorCleanupBatch(Boolean dryRun, Set<Id> accountIds) {
        this.dryRun = dryRun != false;
        this.accountIds = accountIds;
    }

    /** Starts the cleanup. dryRun = true only counts. */
    public static Id run(Boolean dryRun) {
        return Database.executeBatch(new SC_ArcActivatorCleanupBatch(dryRun), DEFAULT_SCOPE);
    }

    /**
     * Dry run in the current transaction, for a quick preview in Execute Anonymous: counts what the cleanup would
     * delete for the first rows (up to 200). Deletes nothing.
     */
    public static String preview() {
        SC_ArcActivatorCleanupBatch dry = new SC_ArcActivatorCleanupBatch(true);
        List<SC_Arc_Activator_Ledger__c> rows = Database.query(dry.rowQuery() + ' LIMIT 200');
        if (!rows.isEmpty()) {
            dry.execute(null, rows);
        }
        return dry.summary();
    }

    public Database.QueryLocator start(Database.BatchableContext context) {
        return Database.getQueryLocator(rowQuery());
    }

    private String rowQuery() {
        String soql =
            'SELECT Id, Account__c, Quote__c, Order__c, Error__c FROM SC_Arc_Activator_Ledger__c ' +
            'WHERE Status__c IN :STATUSES AND Cleaned_Up_At__c = NULL AND (Order__c != NULL OR Quote__c != NULL)';
        if (accountIds != null) {
            soql += ' AND Account__c IN :accountIds';
        }
        soql += ' ORDER BY CreatedDate ASC';
        return soql;
    }

    public void execute(Database.BatchableContext context, List<SC_Arc_Activator_Ledger__c> rows) {
        rowsSeen += rows.size();
        Set<Id> orderIds = new Set<Id>();
        Set<Id> quoteIds = new Set<Id>();
        for (SC_Arc_Activator_Ledger__c row : rows) {
            if (row.Order__c != null) {
                orderIds.add(row.Order__c);
            }
            if (row.Quote__c != null) {
                quoteIds.add(row.Quote__c);
            }
        }

        // Safety net: only orders that carry the migration flag are ARC Activator's throwaway orders.
        Map<Id, Order> orders = new Map<Id, Order>(
            [SELECT Id, StatusCode FROM Order WHERE Id IN :orderIds AND SC_Asset_Migration__c = TRUE]
        );
        Map<Id, FulfillmentOrder> fulfillmentOrders = new Map<Id, FulfillmentOrder>(
            [SELECT Id, OrderId FROM FulfillmentOrder WHERE OrderId IN :orders.keySet()]
        );

        // Last chance for the quantity fix while the fulfillment lines still exist.
        Set<Id> fulfillmentAssetIds = new Set<Id>();
        for (FulfillmentOrderLineItem line : [
            SELECT FulfillmentAssetId
            FROM FulfillmentOrderLineItem
            WHERE FulfillmentOrderId IN :fulfillmentOrders.keySet() AND FulfillmentAssetId != NULL
        ]) {
            fulfillmentAssetIds.add(line.FulfillmentAssetId);
        }
        if (!dryRun) {
            quantitiesFixed += SC_FulfillmentAssetQtyFixHandler.fixFulfillmentAssets(fulfillmentAssetIds);
        }

        List<FulfillmentPlan> plans = plansFor(orders.keySet());
        if (dryRun) {
            plansDeleted += plans.size();
            fulfillmentOrdersDeleted += fulfillmentOrders.size();
            ordersDeleted += orders.size();
            quotesDeleted += quoteIds.size();
            return;
        }

        Map<Id, String> errorByOrder = new Map<Id, String>();
        Map<Id, String> errorByQuote = new Map<Id, String>();

        // 1. Fulfillment orders (their lines go with them). DRO's link records block the delete, so they go first.
        //    A link that will not delete shows up below as a failed fulfillment order delete.
        deleteFulfillmentLinks(orders.keySet(), fulfillmentOrders.keySet());
        List<FulfillmentOrder> foList = fulfillmentOrders.values();
        List<Database.DeleteResult> foResults = Database.delete(foList, false);
        for (Integer i = 0; i < foResults.size(); i++) {
            if (foResults[i].isSuccess()) {
                fulfillmentOrdersDeleted++;
            } else {
                errorByOrder.put(foList[i].OrderId, 'Delete fulfillment order: ' + firstError(foResults[i].getErrors()));
            }
        }

        // 2. Demote activated orders, then delete them.
        List<Order> demote = new List<Order>();
        for (Order o : orders.values()) {
            if (!errorByOrder.containsKey(o.Id) && o.StatusCode == 'Activated') {
                demote.add(new Order(Id = o.Id, Status = 'Draft'));
            }
        }
        List<Database.SaveResult> demoteResults = Database.update(demote, false);
        for (Integer i = 0; i < demoteResults.size(); i++) {
            if (!demoteResults[i].isSuccess()) {
                errorByOrder.put(demote[i].Id, 'Demote order: ' + firstError(demoteResults[i].getErrors()));
            }
        }
        List<Order> orderDeletes = new List<Order>();
        for (Id orderId : orders.keySet()) {
            if (!errorByOrder.containsKey(orderId)) {
                orderDeletes.add(new Order(Id = orderId));
            }
        }
        List<Database.DeleteResult> orderResults = Database.delete(orderDeletes, false);
        for (Integer i = 0; i < orderResults.size(); i++) {
            if (orderResults[i].isSuccess()) {
                ordersDeleted++;
            } else {
                errorByOrder.put(orderDeletes[i].Id, 'Delete order: ' + firstError(orderResults[i].getErrors()));
            }
        }

        // 3. The DRO plans of the deleted orders (steps and step dependencies first). A plan only deletes once its
        //    order is gone. A plan that will not delete does not block the rest: it is only left behind.
        List<FulfillmentPlan> orphanPlans = new List<FulfillmentPlan>();
        for (FulfillmentPlan plan : plans) {
            if (!errorByOrder.containsKey((Id) plan.SourceIdentifier)) {
                orphanPlans.add(plan);
            }
        }
        plansDeleted += deletePlans(orphanPlans);

        // 4. Amendment quotes (only those whose order is gone or that never got one).
        Set<Id> blockedQuotes = new Set<Id>();
        for (SC_Arc_Activator_Ledger__c row : rows) {
            if (row.Order__c != null && errorByOrder.containsKey(row.Order__c)) {
                blockedQuotes.add(row.Quote__c);
            }
        }
        List<Quote> quoteDeletes = new List<Quote>();
        for (Id quoteId : quoteIds) {
            if (!blockedQuotes.contains(quoteId)) {
                quoteDeletes.add(new Quote(Id = quoteId));
            }
        }
        List<Database.DeleteResult> quoteResults = Database.delete(quoteDeletes, false);
        for (Integer i = 0; i < quoteResults.size(); i++) {
            if (quoteResults[i].isSuccess()) {
                quotesDeleted++;
            } else {
                errorByQuote.put(quoteDeletes[i].Id, 'Delete quote: ' + firstError(quoteResults[i].getErrors()));
            }
        }

        // 5. Ledger: mark cleaned rows, record errors on the others. Update fresh records: the queried rows still
        //    hold the ids of the orders and quotes just deleted, and saving those fails with ENTITY_IS_DELETED.
        Datetime now = Datetime.now();
        List<SC_Arc_Activator_Ledger__c> ledgerUpdates = new List<SC_Arc_Activator_Ledger__c>();
        for (SC_Arc_Activator_Ledger__c row : rows) {
            String error = row.Order__c != null ? errorByOrder.get(row.Order__c) : null;
            if (error == null && row.Quote__c != null) {
                error = errorByQuote.get(row.Quote__c);
            }
            SC_Arc_Activator_Ledger__c ledgerUpdate = new SC_Arc_Activator_Ledger__c(Id = row.Id);
            if (error == null) {
                ledgerUpdate.Cleaned_Up_At__c = now;
                if (row.Error__c != null && row.Error__c.startsWith('Cleanup: ')) {
                    ledgerUpdate.Error__c = null; // an earlier cleanup attempt failed; this one worked
                }
                rowsCleaned++;
            } else {
                ledgerUpdate.Error__c = SC_ArcActivatorWorker.truncate('Cleanup: ' + error);
                errors++;
            }
            ledgerUpdates.add(ledgerUpdate);
        }
        update ledgerUpdates;
    }

    /**
     * Deletes the DRO records that tie fulfillment order lines to their sources (FulfillmentLineSourceRel,
     * FulfillmentLineRel, FulfillmentStepSource). Fulfillment assets and their decomposition links are not touched.
     */
    private static void deleteFulfillmentLinks(Set<Id> orderIds, Set<Id> fulfillmentOrderIds) {
        if (fulfillmentOrderIds.isEmpty()) {
            return;
        }
        Set<Id> lineIds = new Map<Id, FulfillmentOrderLineItem>(
                [SELECT Id FROM FulfillmentOrderLineItem WHERE FulfillmentOrderId IN :fulfillmentOrderIds]
            )
            .keySet();
        Set<Id> sourceIds = new Set<Id>(
            new Map<Id, OrderItem>([SELECT Id FROM OrderItem WHERE OrderId IN :orderIds]).keySet()
        );
        sourceIds.addAll(lineIds);
        List<SObject> links = new List<SObject>();
        links.addAll([SELECT Id FROM FulfillmentLineSourceRel WHERE FulfilmentOrderLineId IN :lineIds OR SourceLineItemId IN :sourceIds]);
        links.addAll([SELECT Id FROM FulfillmentLineRel WHERE FulfillmentOrderId IN :fulfillmentOrderIds]);
        links.addAll([SELECT Id FROM FulfillmentStepSource WHERE SourceLineItemId IN :sourceIds]);
        if (!links.isEmpty()) {
            Database.delete(links, false);
        }
    }

    /** DRO plans whose source is one of these orders (FulfillmentPlan.SourceIdentifier holds the order id). */
    private static List<FulfillmentPlan> plansFor(Set<Id> orderIds) {
        Set<String> sources = new Set<String>();
        for (Id orderId : orderIds) {
            sources.add(String.valueOf(orderId));
        }
        return sources.isEmpty()
            ? new List<FulfillmentPlan>()
            : [SELECT Id, SourceIdentifier FROM FulfillmentPlan WHERE SourceIdentifier IN :sources];
    }

    private static Integer deletePlans(List<FulfillmentPlan> plans) {
        if (plans.isEmpty()) {
            return 0;
        }
        Set<Id> planIds = new Map<Id, FulfillmentPlan>(plans).keySet();
        List<FulfillmentStep> steps = [SELECT Id FROM FulfillmentStep WHERE FulfillmentPlanId IN :planIds];
        Database.delete([
            SELECT Id FROM FulfillmentStepDependency WHERE DependentStepId IN :steps OR DependsOnStepId IN :steps
        ], false);
        Database.delete(steps, false);
        Integer deleted = 0;
        for (Database.DeleteResult result : Database.delete(plans, false)) {
            if (result.isSuccess()) {
                deleted++;
            }
        }
        return deleted;
    }

    public void finish(Database.BatchableContext context) {
        System.debug(LoggingLevel.INFO, summary());
    }

    /** Counts so far (deleted, or to delete in a dry run). */
    public String summary() {
        return 'ARC Activator cleanup' + (dryRun ? ' (DRY RUN, nothing deleted)' : '') + ': rows ' + rowsSeen +
            ', cleaned ' + rowsCleaned + ', fulfillment orders ' + fulfillmentOrdersDeleted + ', plans ' + plansDeleted + ', orders ' +
            ordersDeleted + ', quotes ' + quotesDeleted + ', quantities fixed ' + quantitiesFixed + ', errors ' + errors;
    }

    private static String firstError(List<Database.Error> errs) {
        return errs.isEmpty() ? 'unknown error' : errs[0].getStatusCode() + ' ' + errs[0].getMessage();
    }
}
