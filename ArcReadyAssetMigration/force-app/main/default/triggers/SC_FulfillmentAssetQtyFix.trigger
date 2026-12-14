/**
 * Copies the migration line quantity onto fulfillment assets that DRO created at quantity 0 for a migration order.
 * See SC_FulfillmentAssetQtyFixHandler.
 */
trigger SC_FulfillmentAssetQtyFix on FulfillmentAsset(after insert, after update) {
    SC_FulfillmentAssetQtyFixHandler.handle(Trigger.new);
}
