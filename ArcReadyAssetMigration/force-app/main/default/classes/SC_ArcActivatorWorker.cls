/**
 * ARC Activator account worker. One worker owns one account end to end, so two transactions never fight over the
 * same account's row locks. Each execution is one "link" (one transaction) that enqueues the next link:
 *
 *   seed     one ledger row per flagged asset: roots Queued, bundle components Skipped (DML only)
 *   phase 1  per root: zero-change amendment -> priced quote -> order from quote -> stamp the migration flag
 *            on the order and its lines -> activate                                   (phase 1 chunk per link)
 *   phase 2  per order: submit to DRO -> Completed, asset flags cleared                (phase 2 chunk per link)
 *   wait     a quote or order is still pricing: re-check in a minute (fails after the wait timeout)
 *   done     nothing left: the worker exits
 *
 * All progress lives in the ledger, so a link routes purely by row state and a re-dispatched account resumes
 * safely. In Progress rows are never put back to Queued (they are already amended). A Transaction Finalizer counts
 * an uncaught failure against the rows in flight and re-enqueues the worker; a row that failed before is retried
 * on its own, and becomes Failed at the configured maximum attempts.
 */
public with sharing class SC_ArcActivatorWorker implements Queueable, Database.AllowsCallouts {
    public static final String STATUS_QUEUED = 'Queued';
    public static final String STATUS_IN_PROGRESS = 'In Progress';
    public static final String STATUS_COMPLETED = 'Completed';
    public static final String STATUS_FAILED = 'Failed';
    public static final String STATUS_SKIPPED = 'Skipped';
    public static final List<String> OPEN_STATUSES = new List<String>{ STATUS_QUEUED, STATUS_IN_PROGRESS };

    public static final String STEP_SEEDED = 'Seeded';
    public static final String STEP_AMENDED = 'Amended';
    public static final String STEP_ORDERED = 'Ordered';
    public static final String STEP_ACTIVATED = 'Activated';
    public static final String STEP_SUBMITTED = 'Submitted';

    /** What the link did, and so what the worker does next. */
    public enum Outcome {
        CONTINUE_NOW,
        WAIT,
        DONE
    }

    @TestVisible
    private static final String ASYNC_ORDER_PREFIX = 'order:';
    private static final Integer SEED_LIMIT = 2000;
    private static final Integer ROW_LIMIT = 2000;
    private static final Integer JOB_STAMP_LIMIT = 200;
    private static final Integer WAIT_DELAY_MINUTES = 1;
    private static final Integer ERROR_MAX = 32000;
    private static final Set<String> BUNDLE_COMPONENT_ROLES = new Set<String>{
        'BundleComponent', 'ClassificationComponent'
    };

    private final Id accountId;
    private final String runId;
    private final SC_ArcActivatorConfig config;
    private final SC_ArcActivatorActions actions;

    /** Rows the current link is working on; the finalizer charges an uncaught failure to them. */
    @TestVisible
    private Set<Id> inFlightRowIds = new Set<Id>();

    @TestVisible
    private Recovery recovery;

    public SC_ArcActivatorWorker(Id accountId, String runId, SC_ArcActivatorConfig config) {
        this.accountId = accountId;
        this.runId = runId;
        this.config = config != null ? config : SC_ArcActivatorConfig.load();
        this.actions = SC_ArcActivatorService.getInstance();
    }

    public Id getAccountId() {
        return accountId;
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Queueable
    // ---------------------------------------------------------------------------------------------------------------

    public void execute(QueueableContext context) {
        recovery = new Recovery(accountId, runId, config);
        System.attachFinalizer(recovery);
        Outcome linkOutcome = runLink();
        if (linkOutcome == Outcome.DONE) {
            logSummary();
            return;
        }
        enqueueNext(
            new SC_ArcActivatorWorker(accountId, runId, config),
            linkOutcome == Outcome.WAIT ? WAIT_DELAY_MINUTES : 0
        );
    }

    /**
     * Enqueues the next link and stamps its job id on the account's open rows in the same transaction, so the
     * dispatcher always sees that this account has a live worker. If the platform refuses the enqueue (for example
     * the chain depth limit of a trial org), the rows stay as they are and the dispatcher re-dispatches the account.
     */
    @TestVisible
    private static Id enqueueNext(SC_ArcActivatorWorker next, Integer delayMinutes) {
        if (Test.isRunningTest() && !allowChainInTests) {
            return null; // Tests drive the links one by one with runLink().
        }
        Id jobId;
        try {
            jobId = delayMinutes > 0 ? System.enqueueJob(next, delayMinutes) : System.enqueueJob(next);
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'ARC Activator: could not enqueue the next link for account ' +
                next.accountId + ' (' + e.getMessage() + '). The dispatcher will resume it.');
            return null;
        }
        stampJobId(next.accountId, jobId);
        return jobId;
    }

    @TestVisible
    private static Boolean allowChainInTests = false;

    private static void stampJobId(Id accountId, Id jobId) {
        List<SC_Arc_Activator_Ledger__c> rows = [
            SELECT Id
            FROM SC_Arc_Activator_Ledger__c
            WHERE Account__c = :accountId AND Status__c IN :OPEN_STATUSES
            ORDER BY CreatedDate ASC
            LIMIT :JOB_STAMP_LIMIT
        ];
        for (SC_Arc_Activator_Ledger__c row : rows) {
            row.Job_Id__c = jobId;
        }
        update rows;
    }

    // ---------------------------------------------------------------------------------------------------------------
    // One link
    // ---------------------------------------------------------------------------------------------------------------

    /** Runs one link for the account and says what to do next. */
    public Outcome runLink() {
        if (seedIfNeeded()) {
            return Outcome.CONTINUE_NOW;
        }

        List<SC_Arc_Activator_Ledger__c> rows = [
            SELECT Id, Asset__c, Root_Asset__c, Quote__c, Order__c, Status__c, Step__c, Attempts__c,
                Last_Step_At__c, Error__c, Request_Id__c
            FROM SC_Arc_Activator_Ledger__c
            WHERE Account__c = :accountId AND Status__c IN :OPEN_STATUSES
            ORDER BY CreatedDate ASC, Id ASC
            LIMIT :ROW_LIMIT
        ];
        if (rows.isEmpty()) {
            return Outcome.DONE;
        }

        // Phase 1 candidates: Queued roots, and In Progress rows whose quote/order is not activated yet.
        List<SC_Arc_Activator_Ledger__c> queued = new List<SC_Arc_Activator_Ledger__c>();
        List<SC_Arc_Activator_Ledger__c> pending = new List<SC_Arc_Activator_Ledger__c>();
        List<SC_Arc_Activator_Ledger__c> activated = new List<SC_Arc_Activator_Ledger__c>();
        for (SC_Arc_Activator_Ledger__c row : rows) {
            if (row.Status__c == STATUS_QUEUED) {
                queued.add(row);
            } else if (row.Step__c == STEP_ACTIVATED) {
                activated.add(row);
            } else {
                pending.add(row);
            }
        }

        // Which pending rows can move now, and which are still pricing.
        List<SC_Arc_Activator_Ledger__c> pendingReady = new List<SC_Arc_Activator_Ledger__c>();
        List<SC_Arc_Activator_Ledger__c> waiting = new List<SC_Arc_Activator_Ledger__c>();
        splitPending(pending, pendingReady, waiting);

        List<SC_Arc_Activator_Ledger__c> phase1 = new List<SC_Arc_Activator_Ledger__c>();
        phase1.addAll(pendingReady);
        phase1.addAll(queued);
        if (!phase1.isEmpty()) {
            runPhase1(takeChunk(phase1, config.phase1Chunk));
            return Outcome.CONTINUE_NOW;
        }
        if (!activated.isEmpty()) {
            runPhase2(takeChunk(activated, config.phase2Chunk));
            return Outcome.CONTINUE_NOW;
        }
        if (!waiting.isEmpty()) {
            return timeOutStale(waiting) ? Outcome.CONTINUE_NOW : Outcome.WAIT;
        }
        return Outcome.DONE;
    }

    /**
     * Rows that failed before are retried one at a time, so one poison asset cannot sink a whole chunk again.
     */
    private List<SC_Arc_Activator_Ledger__c> takeChunk(List<SC_Arc_Activator_Ledger__c> rows, Integer chunkSize) {
        for (SC_Arc_Activator_Ledger__c row : rows) {
            if (row.Attempts__c != null && row.Attempts__c > 0) {
                return new List<SC_Arc_Activator_Ledger__c>{ row };
            }
        }
        List<SC_Arc_Activator_Ledger__c> chunk = new List<SC_Arc_Activator_Ledger__c>();
        for (Integer i = 0; i < rows.size() && i < chunkSize; i++) {
            chunk.add(rows[i]);
        }
        return chunk;
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Seed
    // ---------------------------------------------------------------------------------------------------------------

    /**
     * Creates ledger rows for the account's flagged assets that have no row in this run and no open row from an
     * earlier run. Roots are Queued; bundle components are Skipped (they migrate with their root). Idempotent.
     * @return true when rows were created (the link is used up)
     */
    @TestVisible
    private Boolean seedIfNeeded() {
        List<Asset> assets = [
            SELECT Id, Name, HasLifecycleManagement
            FROM Asset
            WHERE AccountId = :accountId
                AND SC_Asset_Migration__c = TRUE
                AND Id NOT IN (
                    SELECT Asset__c
                    FROM SC_Arc_Activator_Ledger__c
                    WHERE Run_Id__c = :runId OR Status__c IN :OPEN_STATUSES
                )
            ORDER BY CreatedDate ASC, Id ASC
            LIMIT :SEED_LIMIT
        ];
        if (assets.isEmpty()) {
            return false;
        }
        Set<Id> assetIds = new Map<Id, Asset>(assets).keySet();
        Map<Id, Id> rootByComponent = findBundleRoots(assetIds);

        // Roots of components that are not flagged themselves cannot carry the component.
        Set<Id> rootIds = new Set<Id>(rootByComponent.values());
        Set<Id> flaggedRoots = new Map<Id, Asset>(
                [SELECT Id FROM Asset WHERE Id IN :rootIds AND SC_Asset_Migration__c = TRUE]
            )
            .keySet();

        Datetime now = Datetime.now();
        List<SC_Arc_Activator_Ledger__c> rows = new List<SC_Arc_Activator_Ledger__c>();
        for (Asset a : assets) {
            SC_Arc_Activator_Ledger__c row = new SC_Arc_Activator_Ledger__c(
                Asset__c = a.Id,
                Account__c = accountId,
                Run_Id__c = runId,
                Step__c = STEP_SEEDED,
                Attempts__c = 0,
                Last_Step_At__c = now
            );
            Id rootId = rootByComponent.get(a.Id);
            if (rootId != null) {
                row.Root_Asset__c = rootId;
                if (flaggedRoots.contains(rootId)) {
                    row.Status__c = STATUS_SKIPPED;
                    row.Error__c = 'Bundle component: migrates with its root asset ' + rootId + '.';
                } else {
                    row.Status__c = STATUS_FAILED;
                    row.Error__c = 'Bundle component whose root asset ' + rootId +
                        ' is not flagged. Flag the root asset; components migrate with it.';
                }
                row.Completed_At__c = now;
            } else if (!a.HasLifecycleManagement) {
                row.Root_Asset__c = a.Id;
                row.Status__c = STATUS_FAILED;
                row.Error__c = 'Asset is not lifecycle managed (HasLifecycleManagement = false), so it cannot be amended.';
                row.Completed_At__c = now;
            } else {
                row.Root_Asset__c = a.Id;
                row.Status__c = STATUS_QUEUED;
            }
            rows.add(row);
        }
        insert rows;
        return true;
    }

    /**
     * Maps each bundle component among the assets to its top-level root, following active bundle relationships
     * (AssetRelationship with a bundle component role) upwards.
     */
    @TestVisible
    private static Map<Id, Id> findBundleRoots(Set<Id> assetIds) {
        Map<Id, Id> parentByChild = new Map<Id, Id>();
        Set<Id> frontier = new Set<Id>(assetIds);
        Datetime now = Datetime.now();
        for (Integer depth = 0; depth < 10 && !frontier.isEmpty(); depth++) {
            Set<Id> next = new Set<Id>();
            for (AssetRelationship rel : [
                SELECT AssetId, RelatedAssetId
                FROM AssetRelationship
                WHERE RelatedAssetId IN :frontier
                    AND RelatedAssetRole IN :BUNDLE_COMPONENT_ROLES
                    AND (ToDate = NULL OR ToDate > :now)
            ]) {
                if (!parentByChild.containsKey(rel.RelatedAssetId) && rel.AssetId != rel.RelatedAssetId) {
                    parentByChild.put(rel.RelatedAssetId, rel.AssetId);
                    next.add(rel.AssetId);
                }
            }
            frontier = next;
        }
        Map<Id, Id> rootByComponent = new Map<Id, Id>();
        for (Id assetId : assetIds) {
            if (!parentByChild.containsKey(assetId)) {
                continue;
            }
            Id current = assetId;
            Integer guard = 0;
            while (parentByChild.containsKey(current) && guard++ < 10) {
                current = parentByChild.get(current);
            }
            rootByComponent.put(assetId, current);
        }
        return rootByComponent;
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Phase 1: amend -> order -> stamp flag -> activate
    // ---------------------------------------------------------------------------------------------------------------

    private void splitPending(
        List<SC_Arc_Activator_Ledger__c> pending,
        List<SC_Arc_Activator_Ledger__c> ready,
        List<SC_Arc_Activator_Ledger__c> waiting
    ) {
        if (pending.isEmpty()) {
            return;
        }
        // An order may already exist for an amended quote (async order creation, or a crash after creating it).
        attachExistingOrders(pending);
        Set<Id> toCheck = new Set<Id>();
        for (SC_Arc_Activator_Ledger__c row : pending) {
            toCheck.add(recordToCheck(row));
        }
        toCheck.remove(null);
        Map<Id, String> states = toCheck.isEmpty() ? new Map<Id, String>() : actions.readiness(toCheck);
        for (SC_Arc_Activator_Ledger__c row : pending) {
            Id recordId = recordToCheck(row);
            String state = recordId == null ? SC_ArcActivatorService.READY : states.get(recordId);
            if (state == SC_ArcActivatorService.WAIT || awaitingAsyncOrder(row)) {
                waiting.add(row);
            } else {
                // READY, or FAILED: phase 1 records the failure on the row.
                ready.add(row);
            }
        }
    }

    /** Order creation was accepted asynchronously: wait for the order to appear on the quote, never ask twice. */
    private static Boolean awaitingAsyncOrder(SC_Arc_Activator_Ledger__c row) {
        return row.Step__c == STEP_AMENDED && row.Order__c == null && row.Request_Id__c != null &&
            row.Request_Id__c.startsWith(ASYNC_ORDER_PREFIX);
    }

    /** Quote while the order does not exist yet, else the order. */
    private static Id recordToCheck(SC_Arc_Activator_Ledger__c row) {
        return row.Order__c != null ? row.Order__c : row.Quote__c;
    }

    private void attachExistingOrders(List<SC_Arc_Activator_Ledger__c> rows) {
        Set<Id> quoteIds = new Set<Id>();
        for (SC_Arc_Activator_Ledger__c row : rows) {
            if (row.Order__c == null && row.Quote__c != null) {
                quoteIds.add(row.Quote__c);
            }
        }
        if (quoteIds.isEmpty()) {
            return;
        }
        Map<Id, Id> orderByQuote = actions.findOrdersForQuotes(quoteIds);
        for (SC_Arc_Activator_Ledger__c row : rows) {
            if (row.Order__c == null && orderByQuote.containsKey(row.Quote__c)) {
                row.Order__c = orderByQuote.get(row.Quote__c);
                row.Step__c = STEP_ORDERED;
            }
        }
    }

    @TestVisible
    private void runPhase1(List<SC_Arc_Activator_Ledger__c> chunk) {
        inFlightRowIds = new Map<Id, SC_Arc_Activator_Ledger__c>(chunk).keySet();
        if (recovery != null) {
            recovery.inFlightRowIds = inFlightRowIds;
        }
        Datetime now = Datetime.now();
        Boolean quotePath = config.amendOutputType == SC_ArcActivatorConfig.OUTPUT_QUOTE;

        // Step A: zero-change amendment of each Queued root. All action calls come before any DML in this link.
        for (SC_Arc_Activator_Ledger__c row : chunk) {
            if (row.Status__c != STATUS_QUEUED) {
                continue;
            }
            SC_ArcActivatorService.ActionResult result = actions.amend(
                row.Root_Asset__c != null ? row.Root_Asset__c : row.Asset__c,
                now,
                config.amendOutputType
            );
            if (!result.success) {
                // Nothing was created, so the next run can safely retry: Failed, asset keeps its flag.
                fail(row, result.message, now);
                continue;
            }
            row.Status__c = STATUS_IN_PROGRESS;
            row.Step__c = STEP_AMENDED;
            row.Started_At__c = now;
            row.Last_Step_At__c = now;
            row.Request_Id__c = result.requestId;
            row.Error__c = null;
            if (quotePath) {
                row.Quote__c = result.recordId;
            } else {
                row.Order__c = result.recordId;
                row.Step__c = STEP_ORDERED;
            }
        }

        // Step B: order from the priced quote (quote path).
        List<SC_Arc_Activator_Ledger__c> amended = rowsAt(chunk, STEP_AMENDED);
        if (!amended.isEmpty()) {
            attachExistingOrders(amended);
            Map<Id, String> quoteStates = actions.readiness(idsOf(rowsAt(amended, STEP_AMENDED), 'Quote__c'));
            for (SC_Arc_Activator_Ledger__c row : rowsAt(amended, STEP_AMENDED)) {
                String state = quoteStates.get(row.Quote__c);
                if (state == SC_ArcActivatorService.WAIT || awaitingAsyncOrder(row)) {
                    continue; // still pricing; a later link picks it up
                }
                if (isFailedState(state)) {
                    retryOrFail(row, 'Amendment quote: ' + state.removeStart(SC_ArcActivatorService.FAILED_PREFIX), now);
                    continue;
                }
                SC_ArcActivatorService.ActionResult result = actions.createOrderFromQuote(row.Quote__c);
                if (!result.success) {
                    retryOrFail(row, result.message, now);
                    continue;
                }
                row.Last_Step_At__c = now;
                if (result.recordId != null) {
                    row.Order__c = result.recordId;
                    row.Step__c = STEP_ORDERED;
                } else {
                    // Async order creation: the order shows up on the quote later; never ask twice.
                    row.Request_Id__c = (ASYNC_ORDER_PREFIX + result.requestId).left(255);
                }
            }
        }

        // Step C: stamp the migration flag on the order and its lines, then activate.
        List<SC_Arc_Activator_Ledger__c> ordered = rowsAt(chunk, STEP_ORDERED);
        if (!ordered.isEmpty()) {
            Map<Id, String> orderStates = actions.readiness(idsOf(ordered, 'Order__c'));
            List<SC_Arc_Activator_Ledger__c> toActivate = new List<SC_Arc_Activator_Ledger__c>();
            for (SC_Arc_Activator_Ledger__c row : ordered) {
                String state = orderStates.get(row.Order__c);
                if (state == SC_ArcActivatorService.WAIT) {
                    continue;
                }
                if (isFailedState(state)) {
                    retryOrFail(row, 'Migration order: ' + state.removeStart(SC_ArcActivatorService.FAILED_PREFIX), now);
                    continue;
                }
                toActivate.add(row);
            }
            activate(toActivate, now);
        }

        update chunk;
    }

    private void activate(List<SC_Arc_Activator_Ledger__c> rows, Datetime now) {
        if (rows.isEmpty()) {
            return;
        }
        Map<Id, SC_Arc_Activator_Ledger__c> rowByOrder = new Map<Id, SC_Arc_Activator_Ledger__c>();
        for (SC_Arc_Activator_Ledger__c row : rows) {
            rowByOrder.put(row.Order__c, row);
        }

        // Stamp the order header first, so order-activation automation and the DRO gate see a migration order.
        // The lines are stamped only after activation: editing order lines marks the prices stale, and an order
        // with stale prices cannot be activated ("The prices aren't currently up to date on this Order").
        Map<Id, String> stampErrors = stampOrders(rowByOrder.keySet());
        Set<Id> activatable = new Set<Id>();
        for (Id orderId : rowByOrder.keySet()) {
            if (stampErrors.containsKey(orderId)) {
                retryOrFail(rowByOrder.get(orderId), stampErrors.get(orderId), now);
            } else {
                activatable.add(orderId);
            }
        }
        if (activatable.isEmpty()) {
            return;
        }
        Map<Id, String> activationErrors = actions.activateOrders(activatable);
        Map<Id, Order> orders = new Map<Id, Order>([SELECT Id, OrderNumber FROM Order WHERE Id IN :activatable]);
        Set<Id> activated = new Set<Id>(activatable);
        activated.removeAll(activationErrors.keySet());
        Map<Id, String> lineErrors = stampOrderLines(activated);
        for (Id orderId : activatable) {
            SC_Arc_Activator_Ledger__c row = rowByOrder.get(orderId);
            if (activationErrors.containsKey(orderId)) {
                retryOrFail(row, activationErrors.get(orderId), now);
                continue;
            }
            row.Step__c = STEP_ACTIVATED;
            row.Activated_At__c = now;
            row.Last_Step_At__c = now;
            row.Attempts__c = 0;
            // A line stamp failure is only a note: the DRO gate reads the flag from the order header.
            row.Error__c = lineErrors.get(orderId);
            if (orders.containsKey(orderId)) {
                row.Order_Number__c = orders.get(orderId).OrderNumber;
            }
        }
    }

    /** Sets SC_Asset_Migration__c on the order headers. Returns an error per order that failed. */
    private static Map<Id, String> stampOrders(Set<Id> orderIds) {
        Map<Id, String> errors = new Map<Id, String>();
        List<Order> orders = new List<Order>();
        for (Id orderId : orderIds) {
            orders.add(new Order(Id = orderId, SC_Asset_Migration__c = true));
        }
        List<Database.SaveResult> orderResults = Database.update(orders, false);
        for (Integer i = 0; i < orderResults.size(); i++) {
            if (!orderResults[i].isSuccess()) {
                errors.put(orders[i].Id, 'Stamp migration flag on order: ' +
                    SC_ArcActivatorService.describeDmlErrors(orderResults[i].getErrors()));
            }
        }
        return errors;
    }

    /** Sets SC_Asset_Migration__c on the lines of activated orders. Returns an error per order that failed. */
    private static Map<Id, String> stampOrderLines(Set<Id> orderIds) {
        Map<Id, String> errors = new Map<Id, String>();
        if (orderIds.isEmpty()) {
            return errors;
        }
        // Update fresh sObjects: an OrderItem carrying its queried OrderId fails the update (OrderId is not updatable).
        List<OrderItem> items = new List<OrderItem>();
        List<Id> itemOrderIds = new List<Id>();
        for (OrderItem item : [
            SELECT Id, OrderId
            FROM OrderItem
            WHERE OrderId IN :orderIds AND SC_Asset_Migration__c = FALSE
        ]) {
            items.add(new OrderItem(Id = item.Id, SC_Asset_Migration__c = true));
            itemOrderIds.add(item.OrderId);
        }
        List<Database.SaveResult> itemResults = Database.update(items, false);
        for (Integer i = 0; i < itemResults.size(); i++) {
            if (!itemResults[i].isSuccess() && !errors.containsKey(itemOrderIds[i])) {
                errors.put(itemOrderIds[i], 'Stamp migration flag on order line: ' +
                    SC_ArcActivatorService.describeDmlErrors(itemResults[i].getErrors()));
            }
        }
        return errors;
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Phase 2: submit to DRO
    // ---------------------------------------------------------------------------------------------------------------

    @TestVisible
    private void runPhase2(List<SC_Arc_Activator_Ledger__c> chunk) {
        inFlightRowIds = new Map<Id, SC_Arc_Activator_Ledger__c>(chunk).keySet();
        if (recovery != null) {
            recovery.inFlightRowIds = inFlightRowIds;
        }
        Datetime now = Datetime.now();
        Set<Id> doneRoots = new Set<Id>();
        for (SC_Arc_Activator_Ledger__c row : chunk) {
            SC_ArcActivatorService.ActionResult result = actions.submitOrder(row.Order__c);
            if (!result.success) {
                retryOrFail(row, result.message, now);
                continue;
            }
            row.Status__c = STATUS_COMPLETED;
            row.Step__c = STEP_SUBMITTED;
            row.Submitted_At__c = now;
            row.Completed_At__c = now;
            row.Last_Step_At__c = now;
            row.Fulfillment_Plan_Id__c = result.fulfillmentPlanId;
            if (String.isNotBlank(result.requestId)) {
                row.Request_Id__c = result.requestId;
            }
            row.Error__c = null;
            doneRoots.add(row.Root_Asset__c != null ? row.Root_Asset__c : row.Asset__c);
        }
        update chunk;
        clearAssetFlags(doneRoots);
    }

    /** Clears the migration flag on completed roots and the components that rode with them. */
    private static void clearAssetFlags(Set<Id> rootIds) {
        if (rootIds.isEmpty()) {
            return;
        }
        Set<Id> assetIds = new Set<Id>(rootIds);
        for (SC_Arc_Activator_Ledger__c skipped : [
            SELECT Asset__c
            FROM SC_Arc_Activator_Ledger__c
            WHERE Root_Asset__c IN :rootIds AND Status__c = :STATUS_SKIPPED
        ]) {
            assetIds.add(skipped.Asset__c);
        }
        assetIds.remove(null);
        List<Asset> assets = [SELECT Id FROM Asset WHERE Id IN :assetIds AND SC_Asset_Migration__c = TRUE];
        for (Asset a : assets) {
            a.SC_Asset_Migration__c = false;
        }
        update assets;
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Waiting rows
    // ---------------------------------------------------------------------------------------------------------------

    /** Fails rows that waited longer than the timeout. @return true when any row changed */
    private Boolean timeOutStale(List<SC_Arc_Activator_Ledger__c> waiting) {
        Datetime now = Datetime.now();
        Datetime cutoff = now.addMinutes(-config.waitTimeoutMinutes);
        List<SC_Arc_Activator_Ledger__c> stale = new List<SC_Arc_Activator_Ledger__c>();
        for (SC_Arc_Activator_Ledger__c row : waiting) {
            if (row.Last_Step_At__c != null && row.Last_Step_At__c < cutoff) {
                fail(row, 'Timed out after ' + config.waitTimeoutMinutes + ' minutes waiting for the ' +
                    (row.Order__c != null ? 'order' : 'amendment quote') + ' to finish pricing.', now);
                stale.add(row);
            }
        }
        update stale;
        return !stale.isEmpty();
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------------------------------------

    /** A handled failure after the amendment: count it; Failed at max attempts, else retried by a later link. */
    private void retryOrFail(SC_Arc_Activator_Ledger__c row, String message, Datetime now) {
        row.Attempts__c = (row.Attempts__c == null ? 0 : row.Attempts__c) + 1;
        if (row.Attempts__c >= config.maxAttempts) {
            fail(row, message, now);
        } else {
            row.Error__c = truncate('Attempt ' + row.Attempts__c.intValue() + ': ' + message);
            row.Last_Step_At__c = now;
        }
    }

    private static void fail(SC_Arc_Activator_Ledger__c row, String message, Datetime now) {
        row.Status__c = STATUS_FAILED;
        row.Error__c = truncate(message);
        row.Completed_At__c = now;
        row.Last_Step_At__c = now;
    }

    private static Boolean isFailedState(String state) {
        return state != null && state.startsWith(SC_ArcActivatorService.FAILED_PREFIX);
    }

    private static List<SC_Arc_Activator_Ledger__c> rowsAt(List<SC_Arc_Activator_Ledger__c> rows, String step) {
        List<SC_Arc_Activator_Ledger__c> result = new List<SC_Arc_Activator_Ledger__c>();
        for (SC_Arc_Activator_Ledger__c row : rows) {
            if (row.Status__c == STATUS_IN_PROGRESS && row.Step__c == step) {
                result.add(row);
            }
        }
        return result;
    }

    private static Set<Id> idsOf(List<SC_Arc_Activator_Ledger__c> rows, String field) {
        Set<Id> ids = new Set<Id>();
        for (SC_Arc_Activator_Ledger__c row : rows) {
            Id value = (Id) row.get(field);
            if (value != null) {
                ids.add(value);
            }
        }
        return ids;
    }

    public static String truncate(String message) {
        if (message == null) {
            return null;
        }
        return message.length() > ERROR_MAX ? message.left(ERROR_MAX) : message;
    }

    private void logSummary() {
        Map<String, Integer> counts = new Map<String, Integer>();
        for (AggregateResult ar : [
            SELECT Status__c status, COUNT(Id) n
            FROM SC_Arc_Activator_Ledger__c
            WHERE Account__c = :accountId AND Run_Id__c = :runId
            GROUP BY Status__c
        ]) {
            counts.put((String) ar.get('status'), (Integer) ar.get('n'));
        }
        System.debug(LoggingLevel.INFO, 'ARC Activator: account ' + accountId + ' done for run ' + runId + ': ' + counts);
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Finalizer
    // ---------------------------------------------------------------------------------------------------------------

    /**
     * Runs after every link. On an uncaught failure (including limit exceptions) it charges the failure to the rows
     * that were in flight and re-enqueues the worker, so transient failures heal and persistent ones end as Failed.
     */
    public class Recovery implements Finalizer {
        private final Id accountId;
        private final String runId;
        private final SC_ArcActivatorConfig config;
        @TestVisible
        private Set<Id> inFlightRowIds = new Set<Id>();

        public Recovery(Id accountId, String runId, SC_ArcActivatorConfig config) {
            this.accountId = accountId;
            this.runId = runId;
            this.config = config;
        }

        public void execute(FinalizerContext context) {
            if (context.getResult() != ParentJobResult.UNHANDLED_EXCEPTION) {
                return;
            }
            Exception e = context.getException();
            handleUncaught(e == null ? 'Unknown failure' : e.getTypeName() + ': ' + e.getMessage());
        }

        @TestVisible
        private void handleUncaught(String message) {
            Datetime now = Datetime.now();
            List<SC_Arc_Activator_Ledger__c> rows = [
                SELECT Id, Attempts__c, Status__c
                FROM SC_Arc_Activator_Ledger__c
                WHERE Id IN :inFlightRowIds AND Status__c IN :OPEN_STATUSES
            ];
            for (SC_Arc_Activator_Ledger__c row : rows) {
                row.Attempts__c = (row.Attempts__c == null ? 0 : row.Attempts__c) + 1;
                if (row.Attempts__c >= config.maxAttempts) {
                    fail(row, 'Uncaught failure (attempt ' + row.Attempts__c.intValue() + '): ' + message, now);
                } else {
                    row.Error__c = truncate('Uncaught failure (attempt ' + row.Attempts__c.intValue() + '): ' + message);
                }
            }
            update rows;
            Boolean openWork = [
                    SELECT COUNT()
                    FROM SC_Arc_Activator_Ledger__c
                    WHERE Account__c = :accountId AND Status__c IN :OPEN_STATUSES
                    LIMIT 1
                ] > 0;
            if (openWork || inFlightRowIds.isEmpty()) {
                enqueueNext(new SC_ArcActivatorWorker(accountId, runId, config), 0);
            }
        }
    }
}
