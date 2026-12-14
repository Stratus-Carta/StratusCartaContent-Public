/**
 * The Revenue Cloud calls ARC Activator makes, all in-process (no named credential, no callout):
 *  - initiateAmendment: Apex Invocable.Action.createStandardAction.
 *  - createOrderFromQuote, submitOrder: Apex cannot invoke these two standard actions directly
 *    (Invocable.Action throws "isn't a valid action type"), so they run through two small autolaunched flows,
 *    SC_Arc_Activator_Create_Order and SC_Arc_Activator_Submit_Order, in the same transaction.
 *  - Order activation: a plain update of Order.Status to Activated, checked afterwards on StatusCode.
 *
 * Tests swap the whole class for a mock with setInstance().
 */
public inherited sharing class SC_ArcActivatorService implements SC_ArcActivatorActions {
    public static final String READY = 'READY';
    public static final String WAIT = 'WAIT';
    public static final String FAILED_PREFIX = 'FAILED: ';

    public static final String CREATE_ORDER_FLOW = 'SC_Arc_Activator_Create_Order';
    public static final String SUBMIT_ORDER_FLOW = 'SC_Arc_Activator_Submit_Order';

    /** Calculation states that mean "still working, ask again later". */
    private static final Set<String> WAIT_STATES = new Set<String>{
        'NotStarted', 'Saving', 'PriceCalculationQueued', 'PriceCalculationInProgress', 'TaxCalculationWaiting',
        'TaxCalculationInProcess', 'QueuedForConfiguration', 'QueuedForPricingAndSaving', 'QueuedForPricing',
        'QueuedForSaving', 'ConfigurationInProgress', 'ReconciliationInProgress', 'ContextHydrationInProgress',
        'QueuedForARC', 'ARCInProgress', 'QueuedForClone', 'CloneInProgress', 'ImportQLIInProgress'
    };

    /** Calculation states that mean "this record will not get priced". Anything else is treated as ready. */
    private static final Set<String> FAILED_STATES = new Set<String>{
        'PriceCalculationFailed', 'TaxCalculationFailed', 'SaveFailedOrIncomplete', 'QuoteRequestFailed',
        'ConfigurationFailed', 'ReconciliationFailed', 'GroupRampConfigurationFailed', 'PstBaseStepFailed',
        'ARCStepFailed', 'CloneFailed', 'ImportQLIFailed'
    };

    private static SC_ArcActivatorActions instance;

    /** The actions implementation in use (the real one unless a test set a mock). */
    public static SC_ArcActivatorActions getInstance() {
        if (instance == null) {
            instance = new SC_ArcActivatorService();
        }
        return instance;
    }

    @TestVisible
    private static void setInstance(SC_ArcActivatorActions actions) {
        instance = actions;
    }

    /** Outcome of one action call. */
    public class ActionResult {
        public Boolean success = false;
        public Id recordId;
        public String requestId;
        public String fulfillmentPlanId;
        public String message;

        public ActionResult() {
        }

        public ActionResult(Boolean success, Id recordId, String message) {
            this.success = success;
            this.recordId = recordId;
            this.message = message;
        }
    }

    public ActionResult amend(Id assetId, Datetime startDate, String outputType) {
        ActionResult result = new ActionResult();
        try {
            Invocable.Action action = Invocable.Action.createStandardAction('initiateAmendment');
            action.setInvocationParameter('amendAssetIds', new List<String>{ String.valueOf(assetId) });
            // The action rejects a Datetime object (INVALID_DATE_FORMAT): it wants the text yyyy-MM-dd'T'HH:mm:ss (GMT).
            action.setInvocationParameter('amendStartDate', startDate.formatGmt('yyyy-MM-dd\'T\'HH:mm:ss'));
            action.setInvocationParameter('quantityChange', 0);
            action.setInvocationParameter('amendOutputType', outputType);
            action.setInvocationParameter('skipPricing', false);
            List<Invocable.Action.Result> results = action.invoke();
            Invocable.Action.Result first = results.isEmpty() ? null : results[0];
            if (first == null) {
                result.message = 'initiateAmendment returned no result';
            } else if (!first.isSuccess()) {
                result.message = 'initiateAmendment: ' + describeErrors(first.getErrors());
            } else {
                Map<String, Object> outputs = first.getOutputParameters();
                result.recordId = toId(outputs.get('amendRecordId'));
                result.requestId = toText(outputs.get('requestIdentifier'));
                result.success = result.recordId != null;
                if (!result.success) {
                    result.message = 'initiateAmendment returned no amendment record (request ' + result.requestId + ')';
                }
            }
        } catch (Exception e) {
            result.message = 'initiateAmendment: ' + e.getTypeName() + ': ' + e.getMessage();
        }
        return result;
    }

    public ActionResult createOrderFromQuote(Id quoteId) {
        ActionResult result = new ActionResult();
        try {
            Flow.Interview interview = Flow.Interview.createInterview(
                CREATE_ORDER_FLOW,
                new Map<String, Object>{ 'quoteId' => String.valueOf(quoteId) }
            );
            interview.start();
            String error = toText(interview.getVariableValue('errorMessage'));
            result.recordId = toId(interview.getVariableValue('orderId'));
            result.requestId = toText(interview.getVariableValue('requestId'));
            result.success = String.isBlank(error) && (result.recordId != null || String.isNotBlank(result.requestId));
            if (!result.success) {
                result.message = 'createOrderFromQuote: ' + (String.isBlank(error) ? 'no order and no request id' : error);
            }
        } catch (Exception e) {
            result.message = 'createOrderFromQuote: ' + e.getTypeName() + ': ' + e.getMessage();
        }
        return result;
    }

    public ActionResult submitOrder(Id orderId) {
        ActionResult result = new ActionResult();
        try {
            Flow.Interview interview = Flow.Interview.createInterview(
                SUBMIT_ORDER_FLOW,
                new Map<String, Object>{ 'orderId' => String.valueOf(orderId) }
            );
            interview.start();
            String error = toText(interview.getVariableValue('errorMessage'));
            String errorCode = toText(interview.getVariableValue('errorCode'));
            result.requestId = toText(interview.getVariableValue('requestId'));
            result.fulfillmentPlanId = toText(interview.getVariableValue('fulfillmentPlanId'));
            result.recordId = orderId;
            result.success = String.isBlank(error) && String.isBlank(errorCode);
            if (!result.success) {
                result.message = 'submitOrder: ' + (String.isBlank(errorCode) ? '' : errorCode + ' ') +
                    (String.isBlank(error) ? '' : error);
            }
        } catch (Exception e) {
            result.message = 'submitOrder: ' + e.getTypeName() + ': ' + e.getMessage();
        }
        return result;
    }

    public Map<Id, String> activateOrders(Set<Id> orderIds) {
        Map<Id, String> errors = new Map<Id, String>();
        if (orderIds == null || orderIds.isEmpty()) {
            return errors;
        }
        List<Order> updates = new List<Order>();
        for (Id orderId : orderIds) {
            updates.add(new Order(Id = orderId, Status = 'Activated'));
        }
        List<Database.SaveResult> results = Database.update(updates, false);
        for (Integer i = 0; i < results.size(); i++) {
            if (!results[i].isSuccess()) {
                errors.put(updates[i].Id, 'Activate order: ' + describeDmlErrors(results[i].getErrors()));
            }
        }
        // The status picklist is not the activation state: confirm on StatusCode / ActivatedDate.
        for (Order o : [SELECT Id, StatusCode, ActivatedDate FROM Order WHERE Id IN :orderIds]) {
            if (!errors.containsKey(o.Id) && (o.StatusCode != 'Activated' || o.ActivatedDate == null)) {
                errors.put(o.Id, 'Activate order: order is not activated (StatusCode ' + o.StatusCode + ')');
            }
        }
        return errors;
    }

    public Map<Id, String> readiness(Set<Id> recordIds) {
        Map<Id, String> states = new Map<Id, String>();
        Set<Id> quoteIds = new Set<Id>();
        Set<Id> orderIds = new Set<Id>();
        for (Id recordId : recordIds) {
            if (recordId == null) {
                continue;
            }
            if (recordId.getSobjectType() == Quote.SObjectType) {
                quoteIds.add(recordId);
            } else if (recordId.getSobjectType() == Order.SObjectType) {
                orderIds.add(recordId);
            }
        }
        for (Quote q : [SELECT Id, CalculationStatus FROM Quote WHERE Id IN :quoteIds]) {
            states.put(q.Id, stateFor(q.CalculationStatus));
        }
        for (Order o : [SELECT Id, CalculationStatus FROM Order WHERE Id IN :orderIds]) {
            states.put(o.Id, stateFor(o.CalculationStatus));
        }
        for (Id recordId : recordIds) {
            if (recordId != null && !states.containsKey(recordId)) {
                states.put(recordId, FAILED_PREFIX + 'record ' + recordId + ' not found');
            }
        }
        return states;
    }

    public Map<Id, Id> findOrdersForQuotes(Set<Id> quoteIds) {
        Map<Id, Id> orderByQuote = new Map<Id, Id>();
        if (quoteIds == null || quoteIds.isEmpty()) {
            return orderByQuote;
        }
        for (Order o : [SELECT Id, QuoteId FROM Order WHERE QuoteId IN :quoteIds ORDER BY CreatedDate ASC]) {
            if (!orderByQuote.containsKey(o.QuoteId)) {
                orderByQuote.put(o.QuoteId, o.Id);
            }
        }
        return orderByQuote;
    }

    @TestVisible
    private static String stateFor(String calculationStatus) {
        if (String.isBlank(calculationStatus)) {
            return READY;
        }
        if (WAIT_STATES.contains(calculationStatus)) {
            return WAIT;
        }
        if (FAILED_STATES.contains(calculationStatus)) {
            return FAILED_PREFIX + 'calculation status ' + calculationStatus;
        }
        return READY;
    }

    @TestVisible
    private static String describeErrors(List<Invocable.Action.Error> errors) {
        List<String> parts = new List<String>();
        if (errors != null) {
            for (Invocable.Action.Error e : errors) {
                parts.add((String.isBlank(e.getCode()) ? '' : e.getCode() + ' ') + e.getMessage());
            }
        }
        return parts.isEmpty() ? 'unknown error' : String.join(parts, '; ');
    }

    public static String describeDmlErrors(List<Database.Error> errors) {
        List<String> parts = new List<String>();
        for (Database.Error e : errors) {
            parts.add(e.getStatusCode() + ' ' + e.getMessage());
        }
        return String.join(parts, '; ');
    }

    @TestVisible
    private static Id toId(Object value) {
        String text = toText(value);
        if (String.isBlank(text)) {
            return null;
        }
        try {
            return Id.valueOf(text);
        } catch (Exception e) {
            return null;
        }
    }

    private static String toText(Object value) {
        return value == null ? null : String.valueOf(value);
    }
}
