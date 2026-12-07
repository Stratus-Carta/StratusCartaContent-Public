/**
 * Keep Location on Configure: copies a bundle saved by the product configurator (Save & Exit) on the first
 * selected location to each other selected location.
 *
 * The copy is exactly what Salesforce saved: the root line, its child lines (QuoteLineRelationship, any
 * depth), their attributes and every createable line field, placed with Place Sales Transaction, the same
 * API the Browse Catalogs "Add" button uses. Pricing and configuration rules run for each copy.
 *
 * Runs synchronously from SC_ConfigureLocationController.copyNow as soon as the save is committed, or as a
 * Queueable fallback (SC_ConfigureLocationController.queueCopies) that looks again a minute later, up to
 * MAX_ATTEMPTS times. Cancel saves nothing, so nothing is copied.
 */
public with sharing class SC_ConfigureLocationCopyQueueable implements Queueable {

    /** How deep a bundle is walked (root, child, grandchild, ...). */
    private static final Integer MAX_DEPTH = 5;
    /** Runs at most this many times (first run plus retries a minute apart). */
    @TestVisible
    private static final Integer MAX_ATTEMPTS = 3;
    /** How far back a saved root line may be. */
    private static final Integer LOOKBACK_MINUTES = 15;

    /**
     * Line fields not copied: the quote and location (set per copy), the opportunity line, sort order, and
     * identifiers that must be unique per line (configurator instance, binding, ramp and segment ids).
     */
    private static final Set<String> NOT_COPIED = new Set<String>{
        'quoteid', 'opportunitylineitemid', 'sortorder', 'quotelineitemrecipientid', 'quoterecipientgroupid',
        'quoteactionid', 'validationresult', 'productinstanceidentifier', 'bindinginstancetargetid',
        'segmentidentifier', 'rampidentifier', 'constraintenginenodestatus__c'
    };
    private static List<String> copyFieldNames;

    /** Graph built by the last run (the place call itself cannot run in unit tests). */
    @TestVisible
    private static List<RevSalesTrxn.RecordWithReferenceRequest> lastGraph;
    /** True when the last run queued a retry (tests). */
    @TestVisible
    private static Boolean lastRunRetried = false;
    /** Result of the last place call, returned to the browser console. */
    public static String lastResult;

    private final Id quoteId;
    private final Set<Id> productIds;
    private final Id primaryRecipientId;
    private final List<Id> extraRecipientIds;
    private final Id userId;
    /** Only lines created after this are copied (set from when the configurator opened). */
    private Datetime notBefore;
    @TestVisible
    private Integer attempt = 1;

    public SC_ConfigureLocationCopyQueueable(
        Id quoteId, Set<Id> productIds, Id primaryRecipientId, List<Id> extraRecipientIds, Id userId
    ) {
        this.quoteId = quoteId;
        this.productIds = productIds;
        this.primaryRecipientId = primaryRecipientId;
        this.extraRecipientIds = extraRecipientIds;
        this.userId = userId;
    }

    /** Only copy lines created after this time, so a bundle saved in an earlier session is never copied again. */
    public SC_ConfigureLocationCopyQueueable withNotBefore(Datetime value) {
        this.notBefore = value;
        return this;
    }

    public void execute(QueueableContext context) {
        lastRunRetried = false;
        if (copySaved() == 0) {
            retry();
        }
    }

    /**
     * Copies the saved, not yet copied bundles to the other locations, in the current transaction.
     * @return Number of saved root lines copied; 0 when nothing is saved yet or it is already copied.
     */
    public Integer copySaved() {
        lastGraph = null;
        // Lock the quote so two runs for the same quote go one after the other; the second sees the copies.
        if ([SELECT Id FROM Quote WHERE Id = :quoteId FOR UPDATE].isEmpty()) {
            return 0;
        }
        List<QuoteLineItem> roots = savedRoots();
        if (roots.isEmpty()) {
            return 0;
        }

        // Walk the bundle: the root lines, then their children through QuoteLineRelationship.
        List<Id> orderedIds = new List<Id>();
        Set<Id> seen = new Set<Id>();
        Set<Id> level = new Set<Id>();
        for (QuoteLineItem root : roots) {
            orderedIds.add(root.Id);
            seen.add(root.Id);
            level.add(root.Id);
        }
        List<QuoteLineRelationship> relationships = new List<QuoteLineRelationship>();
        for (Integer depth = 0; depth < MAX_DEPTH && !level.isEmpty(); depth++) {
            Set<Id> next = new Set<Id>();
            for (QuoteLineRelationship rel : [
                SELECT Id, MainQuoteLineId, AssociatedQuoteLineId, ProductRelationshipTypeId,
                       ProductRelatedComponentId, AssociatedQuoteLinePricing, AssociatedQuantScaleMethod
                FROM QuoteLineRelationship
                WHERE MainQuoteLineId IN :level
            ]) {
                relationships.add(rel);
                if (seen.add(rel.AssociatedQuoteLineId)) {
                    orderedIds.add(rel.AssociatedQuoteLineId);
                    next.add(rel.AssociatedQuoteLineId);
                }
            }
            level = next;
        }

        Map<Id, QuoteLineItem> lines = new Map<Id, QuoteLineItem>((List<QuoteLineItem>) Database.query(
            'SELECT Id, ' + String.join(copyFields(), ', ') + ' FROM QuoteLineItem WHERE Id IN :seen'
        ));
        Map<Id, List<QuoteLineItemAttribute>> attributesByLine = new Map<Id, List<QuoteLineItemAttribute>>();
        for (QuoteLineItemAttribute attr : [
            SELECT QuoteLineItemId, AttributeDefinitionId, AttributePicklistValueId, AttributeValue
            FROM QuoteLineItemAttribute
            WHERE QuoteLineItemId IN :seen
        ]) {
            if (!attributesByLine.containsKey(attr.QuoteLineItemId)) {
                attributesByLine.put(attr.QuoteLineItemId, new List<QuoteLineItemAttribute>());
            }
            attributesByLine.get(attr.QuoteLineItemId).add(attr);
        }

        lastGraph = buildGraph(orderedIds, lines, relationships, attributesByLine);
        if (!Test.isRunningTest()) {
            Object result = RevSalesTrxn.PlaceSalesTransactionExecutor.execute(
                new RevSalesTrxn.GraphRequest('KeepLocationCopy_' + quoteId, lastGraph),
                RevSalesTrxn.PricingPreferenceEnum.SYSTEM,
                RevSalesTrxn.ConfigurationExecutionEnum.SYSTEM,
                new RevSalesTrxn.ConfigurationOptionsInput(),
                null
            );
            lastResult = String.valueOf(result);
        }
        return roots.size();
    }

    /** True when the configurator has saved a bundle that is not copied yet (no lock: read only). */
    public Boolean hasSavedRoots() {
        return !savedRoots().isEmpty();
    }

    /**
     * Saved root lines not yet copied: a configured product on the first location, created by this user since
     * the configurator opened, not a child line, and with no newer line for the same product on the other
     * locations.
     */
    private List<QuoteLineItem> savedRoots() {
        Datetime since = System.now().addMinutes(-LOOKBACK_MINUTES);
        if (notBefore != null && notBefore > since) {
            since = notBefore;
        }
        List<QuoteLineItem> candidates = [
            SELECT Id, Product2Id, CreatedDate FROM QuoteLineItem
            WHERE QuoteId = :quoteId AND Product2Id IN :productIds
              AND QuoteLineItemRecipientId = :primaryRecipientId
              AND CreatedById = :userId AND CreatedDate >= :since
            ORDER BY CreatedDate DESC
        ];
        if (candidates.isEmpty()) {
            return candidates;
        }
        Set<Id> childIds = new Set<Id>();
        for (QuoteLineRelationship rel : [
            SELECT AssociatedQuoteLineId FROM QuoteLineRelationship WHERE AssociatedQuoteLineId IN :candidates
        ]) {
            childIds.add(rel.AssociatedQuoteLineId);
        }
        Map<Id, Datetime> latestCopyByProduct = new Map<Id, Datetime>();
        for (QuoteLineItem copy : [
            SELECT Product2Id, CreatedDate FROM QuoteLineItem
            WHERE QuoteId = :quoteId AND Product2Id IN :productIds
              AND QuoteLineItemRecipientId IN :extraRecipientIds AND CreatedDate >= :since
        ]) {
            Datetime current = latestCopyByProduct.get(copy.Product2Id);
            if (current == null || copy.CreatedDate > current) {
                latestCopyByProduct.put(copy.Product2Id, copy.CreatedDate);
            }
        }
        List<QuoteLineItem> roots = new List<QuoteLineItem>();
        for (QuoteLineItem candidate : candidates) {
            Datetime copiedAt = latestCopyByProduct.get(candidate.Product2Id);
            if (!childIds.contains(candidate.Id) && (copiedAt == null || copiedAt < candidate.CreatedDate)) {
                roots.add(candidate);
            }
        }
        return roots;
    }

    /** The save may not be committed yet: look again in a minute, a few times. */
    private void retry() {
        if (attempt >= MAX_ATTEMPTS) {
            return;
        }
        SC_ConfigureLocationCopyQueueable next = new SC_ConfigureLocationCopyQueueable(
            quoteId, productIds, primaryRecipientId, extraRecipientIds, userId
        );
        next.attempt = attempt + 1;
        next.notBefore = notBefore;
        lastRunRetried = true;
        if (Test.isRunningTest()) {
            return; // chained Queueables cannot run in tests
        }
        AsyncOptions options = new AsyncOptions();
        options.MinimumQueueableDelayInMinutes = 1;
        System.enqueueJob(next, options);
    }

    /** One Place Sales Transaction graph: the quote, then per other location a copy of every line. */
    @TestVisible
    private List<RevSalesTrxn.RecordWithReferenceRequest> buildGraph(
        List<Id> orderedIds,
        Map<Id, QuoteLineItem> lines,
        List<QuoteLineRelationship> relationships,
        Map<Id, List<QuoteLineItemAttribute>> attributesByLine
    ) {
        List<RevSalesTrxn.RecordWithReferenceRequest> graph = new List<RevSalesTrxn.RecordWithReferenceRequest>();
        String quoteRef = 'refQuote';
        graph.add(new RevSalesTrxn.RecordWithReferenceRequest(
            quoteRef, new RevSalesTrxn.RecordResource(Quote.getSObjectType(), 'PATCH', quoteId)
        ));

        Integer copyIndex = 0;
        for (Id recipientId : extraRecipientIds) {
            copyIndex++;
            Map<Id, String> refByLine = new Map<Id, String>();
            Integer lineIndex = 0;
            for (Id lineId : orderedIds) {
                QuoteLineItem line = lines.get(lineId);
                if (line == null) {
                    continue;
                }
                lineIndex++;
                String lineRef = 'refLine_' + copyIndex + '_' + lineIndex;
                refByLine.put(lineId, lineRef);

                Map<String, Object> fields = new Map<String, Object>{
                    'QuoteId' => '@{' + quoteRef + '.id}',
                    'QuoteLineItemRecipientId' => recipientId
                };
                Map<String, Object> populated = line.getPopulatedFieldsAsMap();
                for (String fieldName : copyFields()) {
                    if (populated.containsKey(fieldName)) {
                        putIfSet(fields, fieldName, toGraphValue(populated.get(fieldName)));
                    }
                }
                RevSalesTrxn.RecordResource lineRecord =
                    new RevSalesTrxn.RecordResource(QuoteLineItem.getSObjectType(), 'POST');
                lineRecord.fieldValues = fields;
                graph.add(new RevSalesTrxn.RecordWithReferenceRequest(lineRef, lineRecord));

                List<QuoteLineItemAttribute> attrs = attributesByLine.get(lineId);
                if (attrs == null) {
                    continue;
                }
                Integer attrIndex = 0;
                for (QuoteLineItemAttribute attr : attrs) {
                    attrIndex++;
                    Map<String, Object> attrFields = new Map<String, Object>{
                        'QuoteLineItemId' => '@{' + lineRef + '.id}',
                        'AttributeDefinitionId' => attr.AttributeDefinitionId
                    };
                    // Send the picklist value Id AND its text: with the Id only, configuration can fall back
                    // to the attribute's default value.
                    putIfSet(attrFields, 'AttributePicklistValueId', attr.AttributePicklistValueId);
                    putIfSet(attrFields, 'AttributeValue', attr.AttributeValue);
                    RevSalesTrxn.RecordResource attrRecord =
                        new RevSalesTrxn.RecordResource(QuoteLineItemAttribute.getSObjectType(), 'POST');
                    attrRecord.fieldValues = attrFields;
                    graph.add(new RevSalesTrxn.RecordWithReferenceRequest(lineRef + '_attr_' + attrIndex, attrRecord));
                }
            }

            Integer relIndex = 0;
            for (QuoteLineRelationship rel : relationships) {
                String mainRef = refByLine.get(rel.MainQuoteLineId);
                String assocRef = refByLine.get(rel.AssociatedQuoteLineId);
                if (mainRef == null || assocRef == null) {
                    continue;
                }
                relIndex++;
                Map<String, Object> relFields = new Map<String, Object>{
                    'MainQuoteLineId' => '@{' + mainRef + '.id}',
                    'AssociatedQuoteLineId' => '@{' + assocRef + '.id}'
                };
                putIfSet(relFields, 'ProductRelationshipTypeId', rel.ProductRelationshipTypeId);
                putIfSet(relFields, 'ProductRelatedComponentId', rel.ProductRelatedComponentId);
                putIfSet(relFields, 'AssociatedQuoteLinePricing', rel.AssociatedQuoteLinePricing);
                putIfSet(relFields, 'AssociatedQuantScaleMethod', rel.AssociatedQuantScaleMethod);
                RevSalesTrxn.RecordResource relRecord =
                    new RevSalesTrxn.RecordResource(QuoteLineRelationship.getSObjectType(), 'POST');
                relRecord.fieldValues = relFields;
                graph.add(new RevSalesTrxn.RecordWithReferenceRequest('refRel_' + copyIndex + '_' + relIndex, relRecord));
            }
        }
        return graph;
    }

    /** Createable QuoteLineItem fields copied to each location (from describe, so new fields are included). */
    @TestVisible
    private static List<String> copyFields() {
        if (copyFieldNames == null) {
            copyFieldNames = new List<String>();
            for (Schema.SObjectField field : QuoteLineItem.SObjectType.getDescribe().fields.getMap().values()) {
                Schema.DescribeFieldResult describe = field.getDescribe();
                if (describe.isCreateable() && !NOT_COPIED.contains(describe.getName().toLowerCase())) {
                    copyFieldNames.add(describe.getName());
                }
            }
            copyFieldNames.sort();
        }
        return copyFieldNames;
    }

    /** Dates and times go into the graph as ISO strings. */
    @TestVisible
    private static Object toGraphValue(Object value) {
        if (value instanceof Date) {
            return String.valueOf((Date) value);
        }
        if (value instanceof Datetime) {
            return ((Datetime) value).formatGmt('yyyy-MM-dd\'T\'HH:mm:ss.SSS\'Z\'');
        }
        if (value instanceof Time) {
            return String.valueOf((Time) value);
        }
        return value;
    }

    private static void putIfSet(Map<String, Object> fields, String name, Object value) {
        if (value != null) {
            fields.put(name, value);
        }
    }
}
