/**
 * The Revenue Cloud calls ARC Activator makes. SC_ArcActivatorService is the real implementation; tests replace it
 * with a mock through SC_ArcActivatorService.setInstance().
 */
public interface SC_ArcActivatorActions {
    /** Zero-change amendment (quantity change 0) of one root asset. recordId = the quote or order created. */
    SC_ArcActivatorService.ActionResult amend(Id assetId, Datetime startDate, String outputType);

    /** Creates the order from a priced amendment quote. recordId = the order (null when the org creates it async). */
    SC_ArcActivatorService.ActionResult createOrderFromQuote(Id quoteId);

    /** Activates the orders. Returns an error message per order that did not activate. */
    Map<Id, String> activateOrders(Set<Id> orderIds);

    /** Submits an activated order to Dynamic Revenue Orchestration. */
    SC_ArcActivatorService.ActionResult submitOrder(Id orderId);

    /**
     * Whether each quote or order is ready for the next step (pricing finished).
     * Values: SC_ArcActivatorService.READY, SC_ArcActivatorService.WAIT, or 'FAILED: <reason>'.
     */
    Map<Id, String> readiness(Set<Id> recordIds);

    /** Orders already created from these quotes (async order creation, or a retry after a crash). Quote id -> order id. */
    Map<Id, Id> findOrdersForQuotes(Set<Id> quoteIds);
}
