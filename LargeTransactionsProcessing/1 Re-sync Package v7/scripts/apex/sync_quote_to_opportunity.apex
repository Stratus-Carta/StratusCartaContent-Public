// =====================================================================================
// Sync a quote to its Opportunity now (the standard Sync Quote to Opportunity action).
// Use it to clear E16 on Create Order: "We couldn't create an order from your quote because
// it's currently syncing with its opportunity and has uncommitted changes."
// E16 means the quote was written to after its last sync (even one custom field). With
// Asynchronous Opportunity Sync nothing syncs it by itself, and Initiate Sync is hidden while
// the quote is syncing, so users can't clear it from the screen. Re-sync v7 prevents it.
//
// Run as Execute Anonymous. Filter the log on "###". The sync runs in the background
// (QuoteToOpportunitySync job): wait for it to finish before Create Order.
// Note: the input must be a String. Passing an Id gives "Unexpected data type for quoteId".
// =====================================================================================
String quoteId = '0Q0XXXXXXXXXXXXXXX';   // <-- the quote

Invocable.Action a = Invocable.Action.createStandardAction('syncQuoteOpportunity');
a.setInvocationParameter('quoteId', quoteId);
for (Invocable.Action.Result r : a.invoke()) {
    System.debug(LoggingLevel.ERROR, '### Sync action ' + (r.isSuccess() ? 'started' : 'FAILED') + ' | output: '
        + r.getOutputParameters() + ' | errors: ' + r.getErrors());
}
