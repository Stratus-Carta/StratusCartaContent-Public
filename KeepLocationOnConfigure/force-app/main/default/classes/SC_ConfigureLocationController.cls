/**
 * Keep Location on Configure: server side of the sc_locationSync and sc_copyStatusBanner components.
 *
 * Revenue Cloud saves a product configured from Browse Catalogs (Configure, then Save & Exit) from the
 * configurator session, which has no location. sc_locationSync puts the first selected location on every
 * line of that session, so Salesforce's own Save & Exit saves the lines on it. When more than one location
 * is selected, the bundle Salesforce saved is copied here to each other selected location.
 */
public with sharing class SC_ConfigureLocationController {

    /** copyNow: the bundle was copied to the other locations. */
    public static final String COPIED = 'COPIED';
    /** copyNow: nothing saved yet (or nothing to copy); ask again. */
    public static final String NOT_SAVED_YET = 'NOT_SAVED_YET';
    /** copyNow: the quote is still locked by the save; ask again. */
    public static final String BUSY = 'BUSY';

    /** Margin for the configurator open time (browser clock against server clock). */
    private static final Long OPEN_MARGIN_MILLIS = 2 * 60 * 1000;

    /**
     * The quote's locations (oldest first).
     * @param quoteId Quote the configurator or Browse Catalogs runs on.
     * @return quoteRecipientIds (List of Id).
     */
    @AuraEnabled
    public static Map<String, Object> getContext(Id quoteId) {
        List<Id> recipientIds = new List<Id>();
        if (isQuote(quoteId)) {
            for (QuoteLineItemRecipient recipient : [
                SELECT Id FROM QuoteLineItemRecipient WHERE QuoteId = :quoteId WITH USER_MODE ORDER BY CreatedDate, Id
            ]) {
                recipientIds.add(recipient.Id);
            }
        }
        return new Map<String, Object>{ 'quoteRecipientIds' => recipientIds };
    }

    /**
     * Copies the bundle(s) just saved by the configurator to the other selected locations, in this request.
     * @param quoteId Quote the configurator ran on.
     * @param productIds Products of the new root lines configured in the session.
     * @param primaryRecipientId Location put on the configurator lines (the first selected one).
     * @param extraRecipientIds The other selected locations.
     * @param openedAtMillis When the configurator opened (browser clock); older lines are never copied.
     * @return status (COPIED, NOT_SAVED_YET, BUSY) and detail.
     */
    @AuraEnabled
    public static Map<String, Object> copyNow(
        Id quoteId, List<Id> productIds, Id primaryRecipientId, List<Id> extraRecipientIds, Long openedAtMillis
    ) {
        SC_ConfigureLocationCopyQueueable copier = copier(
            quoteId, productIds, primaryRecipientId, extraRecipientIds, openedAtMillis
        );
        if (copier == null) {
            return response(NOT_SAVED_YET, 'Nothing to copy');
        }
        try {
            if (copier.copySaved() > 0) {
                return response(COPIED, SC_ConfigureLocationCopyQueueable.lastResult);
            }
            return response(NOT_SAVED_YET, null);
        } catch (QueryException lockError) {
            // FOR UPDATE on the quote timed out: Salesforce's save is still running.
            return response(BUSY, lockError.getMessage());
        } catch (Exception copyError) {
            throw newAuraError(copyError.getMessage());
        }
    }

    /**
     * Whether Save & Exit has saved a bundle that is not copied yet. The banner asks this silently and only
     * shows itself once it is true, so Cancel shows nothing.
     */
    @AuraEnabled
    public static Boolean isSaved(
        Id quoteId, List<Id> productIds, Id primaryRecipientId, List<Id> extraRecipientIds, Long openedAtMillis
    ) {
        SC_ConfigureLocationCopyQueueable copier = copier(
            quoteId, productIds, primaryRecipientId, extraRecipientIds, openedAtMillis
        );
        return copier != null && copier.hasSavedRoots();
    }

    /**
     * Background fallback: queues the copy (the job looks again a minute later while nothing is saved yet).
     */
    @AuraEnabled
    public static void queueCopies(
        Id quoteId, List<Id> productIds, Id primaryRecipientId, List<Id> extraRecipientIds, Long openedAtMillis
    ) {
        SC_ConfigureLocationCopyQueueable copier = copier(
            quoteId, productIds, primaryRecipientId, extraRecipientIds, openedAtMillis
        );
        if (copier != null) {
            System.enqueueJob(copier);
        }
    }

    /**
     * Names for the banner text "Adding <products> to <locations>".
     * @return products (names) and locations (street of each location, else its name).
     */
    @AuraEnabled(cacheable=true)
    public static Map<String, String> getCopyLabels(List<Id> productIds, List<Id> recipientIds) {
        List<String> products = new List<String>();
        List<String> locations = new List<String>();
        if (productIds != null && !productIds.isEmpty()) {
            for (Product2 product : [SELECT Name FROM Product2 WHERE Id IN :productIds WITH USER_MODE ORDER BY Name]) {
                products.add(product.Name);
            }
        }
        if (recipientIds != null && !recipientIds.isEmpty()) {
            for (QuoteLineItemRecipient recipient : [
                SELECT Name, ServiceStreet FROM QuoteLineItemRecipient
                WHERE Id IN :recipientIds WITH USER_MODE ORDER BY CreatedDate, Id
            ]) {
                locations.add(String.isNotBlank(recipient.ServiceStreet) ? recipient.ServiceStreet : recipient.Name);
            }
        }
        return new Map<String, String>{
            'products' => String.join(products, ', '),
            'locations' => String.join(locations, ', ')
        };
    }

    /** Checks the locations against the quote; null when there is nothing to copy. */
    private static SC_ConfigureLocationCopyQueueable copier(
        Id quoteId, List<Id> productIds, Id primaryRecipientId, List<Id> extraRecipientIds, Long openedAtMillis
    ) {
        if (!isQuote(quoteId) || primaryRecipientId == null || productIds == null || productIds.isEmpty()) {
            return null;
        }
        Set<Id> quoteRecipients = new Map<Id, QuoteLineItemRecipient>([
            SELECT Id FROM QuoteLineItemRecipient WHERE QuoteId = :quoteId WITH USER_MODE
        ]).keySet();
        if (!quoteRecipients.contains(primaryRecipientId)) {
            return null;
        }
        List<Id> extras = new List<Id>();
        if (extraRecipientIds != null) {
            for (Id recipientId : extraRecipientIds) {
                if (recipientId != primaryRecipientId && quoteRecipients.contains(recipientId) && !extras.contains(recipientId)) {
                    extras.add(recipientId);
                }
            }
        }
        if (extras.isEmpty()) {
            return null;
        }
        SC_ConfigureLocationCopyQueueable copier = new SC_ConfigureLocationCopyQueueable(
            quoteId, new Set<Id>(productIds), primaryRecipientId, extras, UserInfo.getUserId()
        );
        if (openedAtMillis != null && openedAtMillis > 0) {
            copier.withNotBefore(Datetime.newInstance(openedAtMillis - OPEN_MARGIN_MILLIS));
        }
        return copier;
    }

    private static Boolean isQuote(Id recordId) {
        return recordId != null && recordId.getSObjectType() == Quote.SObjectType;
    }

    private static Map<String, Object> response(String status, String detail) {
        return new Map<String, Object>{ 'status' => status, 'detail' => detail };
    }

    private static AuraHandledException newAuraError(String message) {
        AuraHandledException error = new AuraHandledException(message);
        error.setMessage(message);
        return error;
    }
}
