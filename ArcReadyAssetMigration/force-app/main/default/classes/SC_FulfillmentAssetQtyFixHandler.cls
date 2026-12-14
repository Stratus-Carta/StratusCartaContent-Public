/**
 * Fulfillment-asset quantity fix for migration orders.
 *
 * A zero-change (No Change) decomposition can leave the fulfillment asset at quantity 0 while its fulfillment line
 * says 1. For fulfillment assets at quantity 0 (or blank) that are linked to a migration fulfillment line
 * (FulfillmentOrderLineItem.SC_Asset_Migration__c), this copies the line's quantity (or its order line's quantity).
 * Normal orders are never touched. The line object is not triggerable, so the trigger sits on FulfillmentAsset;
 * the cleanup batch also sweeps the fix before it deletes fulfillment orders, in case a line was linked late.
 */
public with sharing class SC_FulfillmentAssetQtyFixHandler {
    private static Set<Id> alreadyFixed = new Set<Id>();

    /** Lets tests provide the migration line quantity without building fulfillment orders. */
    @TestVisible
    private static Decimal quantityOverride;

    /** Trigger entry point (after insert, after update). */
    public static void handle(List<FulfillmentAsset> records) {
        Set<Id> candidates = new Set<Id>();
        for (FulfillmentAsset fa : records) {
            if ((fa.Quantity == null || fa.Quantity == 0) && !alreadyFixed.contains(fa.Id)) {
                candidates.add(fa.Id);
            }
        }
        if (!candidates.isEmpty()) {
            fixFulfillmentAssets(candidates);
        }
    }

    /**
     * Fixes the quantity of the given fulfillment assets when they are at 0 and linked to a migration line.
     * @return number of fulfillment assets updated
     */
    public static Integer fixFulfillmentAssets(Set<Id> fulfillmentAssetIds) {
        if (fulfillmentAssetIds == null || fulfillmentAssetIds.isEmpty()) {
            return 0;
        }
        Map<Id, Decimal> quantityByAsset = migrationLineQuantities(fulfillmentAssetIds);
        if (quantityByAsset.isEmpty()) {
            return 0;
        }
        List<FulfillmentAsset> updates = new List<FulfillmentAsset>();
        for (FulfillmentAsset fa : [
            SELECT Id, Quantity
            FROM FulfillmentAsset
            WHERE Id IN :quantityByAsset.keySet() AND (Quantity = NULL OR Quantity = 0)
        ]) {
            updates.add(new FulfillmentAsset(Id = fa.Id, Quantity = quantityByAsset.get(fa.Id)));
            alreadyFixed.add(fa.Id);
        }
        if (!updates.isEmpty()) {
            update updates;
        }
        return updates.size();
    }

    /** Fulfillment asset -> quantity of its most recent migration line with a positive quantity. */
    private static Map<Id, Decimal> migrationLineQuantities(Set<Id> fulfillmentAssetIds) {
        Map<Id, Decimal> quantityByAsset = new Map<Id, Decimal>();
        if (quantityOverride != null) {
            for (Id fulfillmentAssetId : fulfillmentAssetIds) {
                quantityByAsset.put(fulfillmentAssetId, quantityOverride);
            }
            return quantityByAsset;
        }
        for (FulfillmentOrderLineItem line : [
            SELECT FulfillmentAssetId, Quantity, OrderItem.Quantity
            FROM FulfillmentOrderLineItem
            WHERE FulfillmentAssetId IN :fulfillmentAssetIds AND SC_Asset_Migration__c = TRUE
            ORDER BY CreatedDate DESC
        ]) {
            if (quantityByAsset.containsKey(line.FulfillmentAssetId)) {
                continue;
            }
            Decimal quantity = line.Quantity;
            if ((quantity == null || quantity == 0) && line.OrderItem != null) {
                quantity = line.OrderItem.Quantity;
            }
            if (quantity != null && quantity > 0) {
                quantityByAsset.put(line.FulfillmentAssetId, quantity);
            }
        }
        return quantityByAsset;
    }
}
