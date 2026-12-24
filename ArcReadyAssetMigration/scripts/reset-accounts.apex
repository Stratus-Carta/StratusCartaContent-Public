// ARC Activator reset: undo a run for test accounts (sandbox or demo org) so it can be run again.
// For the ledger rows of the given accounts (and their child accounts) it deletes the throwaway quotes, orders and
// fulfillment orders (same rules as the cleanup batch), the fulfillment assets DRO generated for those assets (and
// their junction/child rows), and the ledger rows; then it sets the migration flag on the assets again.
// Never touches assets or fulfillment records that the ledger does not track.
// Run:  sf apex run -o <alias> -f scripts/reset-accounts.apex   (dry run first; then set dryRun = false)
Boolean dryRun = true;
Set<String> accountNames = new Set<String>{ 'Your Test Account' }; // parent account names; child accounts included

Set<Id> accountIds = new Map<Id, Account>(
        [SELECT Id FROM Account WHERE Name IN :accountNames OR Parent.Name IN :accountNames]
    )
    .keySet();
List<SC_Arc_Activator_Ledger__c> rows = [
    SELECT Id, Account__c, Asset__c, Quote__c, Order__c, Error__c, Status__c
    FROM SC_Arc_Activator_Ledger__c
    WHERE Account__c IN :accountIds
];
Set<Id> assetIds = new Set<Id>();
List<SC_Arc_Activator_Ledger__c> withRecords = new List<SC_Arc_Activator_Ledger__c>();
for (SC_Arc_Activator_Ledger__c row : rows) {
    assetIds.add(row.Asset__c);
    if (row.Order__c != null || row.Quote__c != null) {
        withRecords.add(row);
    }
}
assetIds.remove(null);

// Fulfillment assets generated for the tracked assets, followed down through fulfillment-to-fulfillment links.
Set<Id> fulfillmentAssetIds = new Set<Id>();
Set<Id> sources = new Set<Id>(assetIds);
List<AssetFulfillmentDecomp> decomps = new List<AssetFulfillmentDecomp>();
for (Integer depth = 0; depth < 5 && !sources.isEmpty(); depth++) {
    Set<Id> next = new Set<Id>();
    for (AssetFulfillmentDecomp d : [
        SELECT Id, FulfillmentTargetAssetId
        FROM AssetFulfillmentDecomp
        WHERE FulfillmentSourceAssetId IN :sources
    ]) {
        decomps.add(d);
        if (d.FulfillmentTargetAssetId != null && fulfillmentAssetIds.add(d.FulfillmentTargetAssetId)) {
            next.add(d.FulfillmentTargetAssetId);
        }
    }
    sources = next;
}

System.debug(LoggingLevel.INFO, 'ARC Activator reset' + (dryRun ? ' (DRY RUN)' : '') + ': accounts ' + accountIds.size() +
    ', ledger rows ' + rows.size() + ', rows with quote/order ' + withRecords.size() + ', assets ' + assetIds.size() +
    ', fulfillment assets ' + fulfillmentAssetIds.size() + ', junctions ' + decomps.size());
if (!dryRun) {
    // 1. Throwaway quotes, orders and fulfillment orders (only flagged orders tracked in the ledger).
    if (!withRecords.isEmpty()) {
        new SC_ArcActivatorCleanupBatch(false).execute(null, withRecords);
    }

    // 2. Junctions, fulfillment asset children, fulfillment assets.
    delete decomps;
    delete [
        SELECT Id
        FROM FulfillmentAssetRelationship
        WHERE MainFulfillmentAssetId IN :fulfillmentAssetIds OR AssociatedFulfillmentAssetId IN :fulfillmentAssetIds
    ];
    // FulfillmentAssetAttribute only takes deleteImmediate (plain delete fails: "Argument must be of internal sObject type").
    List<FulfillmentAssetAttribute> attributes = [
        SELECT Id FROM FulfillmentAssetAttribute WHERE FulfillmentAssetId IN :fulfillmentAssetIds
    ];
    if (!attributes.isEmpty()) {
        Database.deleteImmediate(attributes);
    }
    delete [SELECT Id FROM FulfillmentAssetStatePeriod WHERE FulfillmentAssetId IN :fulfillmentAssetIds];
    delete [SELECT Id FROM FulfillmentAsset WHERE Id IN :fulfillmentAssetIds];

    // 3. Ledger rows, then flag the assets again.
    delete rows;
    List<Asset> assets = [SELECT Id FROM Asset WHERE Id IN :assetIds];
    for (Asset a : assets) {
        a.SC_Asset_Migration__c = true;
    }
    update assets;
    System.debug(LoggingLevel.INFO, 'ARC Activator reset done: ' + assets.size() + ' assets flagged again.');
}
