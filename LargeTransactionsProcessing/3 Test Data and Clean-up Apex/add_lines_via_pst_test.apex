// =====================================================================================
// Test: add a few lines to an existing Large Deal quote through Place Sales Transaction
// (the same route Browse Catalogs uses) instead of a direct insert.
// If these lines price at 100 while the directly inserted lines stay at 0, the creation
// script needs to switch to this route.
// Pattern taken from RLM_SetUpQuoteInvocable in Salesforce's Revenue Cloud Foundations repo.
// Run as Execute Anonymous. Filter the log on "###".
// =====================================================================================

// ---------------- CONFIG ----------------
Id quoteId          = '0Q0XXXXXXXXXXXXXXX';   // an existing Large Deal quote (e.g. the 10-line one)
Id pricebookEntryId = '01uXXXXXXXXXXXXXXX';   // same entry the creation script uses
Integer linesToAdd  = 2;
// ----------------------------------------

PricebookEntry pbe = [SELECT Id, Product2Id, UnitPrice FROM PricebookEntry WHERE Id = :pricebookEntryId];

List<RevSalesTrxn.RecordWithReferenceRequest> records = new List<RevSalesTrxn.RecordWithReferenceRequest>();

// Quote header: PATCH the existing quote with no changes, so the new lines join its transaction
RevSalesTrxn.RecordResource header = new RevSalesTrxn.RecordResource(Quote.getSObjectType(), 'PATCH', quoteId);
header.fieldValues = new Map<String, Object>();
records.add(new RevSalesTrxn.RecordWithReferenceRequest('refHeader', header));

for (Integer i = 1; i <= linesToAdd; i++) {
    RevSalesTrxn.RecordResource line = new RevSalesTrxn.RecordResource(QuoteLineItem.getSObjectType(), 'POST');
    line.fieldValues = new Map<String, Object>{
        'QuoteId'          => String.valueOf(quoteId),
        'Product2Id'       => pbe.Product2Id,
        'PricebookEntryId' => pbe.Id,
        'Quantity'         => 1,
        'UnitPrice'        => pbe.UnitPrice,
        'Description'      => 'PST test line ' + i
    };
    records.add(new RevSalesTrxn.RecordWithReferenceRequest('refLine' + i, line));
}

RevSalesTrxn.PlaceSalesTransactionResponse resp = RevSalesTrxn.PlaceSalesTransactionExecutor.execute(
    new RevSalesTrxn.GraphRequest('PstLineTest', records),
    RevSalesTrxn.PricingPreferenceEnum.FORCE,
    RevSalesTrxn.ConfigurationExecutionEnum.SKIP,
    new RevSalesTrxn.ConfigurationOptionsInput(),
    null   // contextId: none, let Salesforce build it
);

System.debug(LoggingLevel.ERROR, '### success = ' + resp.isSuccess);
if (!resp.isSuccess) System.debug(LoggingLevel.ERROR, '### errors = ' + String.valueOf(resp.errorResponse));
System.debug(LoggingLevel.ERROR, '### Now wait for the quote to show Completed With Pricing, then check the Net Unit Price on the "PST test line" lines.');
