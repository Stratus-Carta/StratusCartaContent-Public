import { LightningElement, api, wire } from 'lwc';
import { MessageContext, publish, subscribe, unsubscribe, APPLICATION_SCOPE } from 'lightning/messageService';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { RefreshEvent } from 'lightning/refresh';
import { getFocusedTabInfo, refreshTab } from 'lightning/platformWorkspaceApi';
import COMMS_SALES_CHANNEL from '@salesforce/messageChannel/lightning__commsSalesMessageChannel';
import copyNow from '@salesforce/apex/SC_ConfigureLocationController.copyNow';
import isSaved from '@salesforce/apex/SC_ConfigureLocationController.isSaved';
import queueCopies from '@salesforce/apex/SC_ConfigureLocationController.queueCopies';
import getCopyLabels from '@salesforce/apex/SC_ConfigureLocationController.getCopyLabels';
import { onCopyRequest, setSelectedRecipients } from 'c/sc_copyBus';

/** Save & Exit commits a few seconds after the configurator closes: check every second. */
const POLL_MILLIS = 1000;
/** Nothing saved after this many silent checks: the configurator was cancelled (or the save is slow). */
const POLL_TRIES = 10;
/** Tries of copyNow once the save is seen (the quote can still be locked for a moment). */
const COPY_TRIES = 5;
const DONE_VISIBLE_MILLIS = 8000;
/** The standard location list publishes the selected locations with this action... */
const SELECTED_RECIPIENTS_ACTION = 'SELECTED_RECIPIENT_IDS';
/** ...when the selection changes, and when a location picker asks for it with this one. */
const LOCATION_TAB_LOADED_ACTION = 'LOCATION_TAB_LOADED';
const LOCATION = 'Location';

/**
 * Keep Location on Configure: banner on the Browse Catalogs (Product Discovery) product screen.
 *
 * 1. Keeps the selected locations in c/sc_copyBus, where sc_locationSync reads them when the configurator
 *    opens. The standard location list (the quote's Locations tab, and the Manage dialog in Browse Catalogs)
 *    publishes SELECTED_RECIPIENT_IDS on lightning__commsSalesMessageChannel when the selection changes and
 *    when a location picker asks for it (LOCATION_TAB_LOADED). The banner listens, and asks once on load the
 *    same way the standard picker does, because the picker's own request is answered before the banner exists.
 * 2. When the configurator closes with more than one location selected, sc_locationSync hands over the copy.
 *    The banner checks silently every second whether Salesforce has saved the bundle (so Cancel shows
 *    nothing), then shows "Adding <product> to <locations>…", calls copyNow and shows the result.
 *    On an error, or when nothing is saved in time, the copy is queued as a background job.
 */
export default class Sc_copyStatusBanner extends LightningElement {
    /** Quote the Browse Catalogs flow runs on. */
    @api recordId;

    visible = false;
    state = 'working';
    message = '';
    runId = 0;
    copied = false;
    running = false;
    closed = false;
    hideTimer;
    subscription;
    unregister;

    @wire(MessageContext) messageContext;

    connectedCallback() {
        this.subscription = subscribe(
            this.messageContext,
            COMMS_SALES_CHANNEL,
            (message) => this.handlePickerMessage(message),
            { scope: APPLICATION_SCOPE }
        );
        // Ask the location list for the current selection (the same request the standard picker makes).
        publish(this.messageContext, COMMS_SALES_CHANNEL, { action: LOCATION_TAB_LOADED_ACTION, message: {} });
        this.unregister = onCopyRequest((request) => this.start(request));
    }

    disconnectedCallback() {
        this.closed = true;
        if (this.subscription) {
            unsubscribe(this.subscription);
            this.subscription = null;
        }
        if (this.unregister) {
            this.unregister();
        }
        clearTimeout(this.hideTimer);
        // The standard quote line editor does not reload on its own: reload the quote tab to show the copies.
        if (this.copied && !this.running) {
            reloadQuoteTab();
        }
    }

    handlePickerMessage(message) {
        if (!message || message.action !== SELECTED_RECIPIENTS_ACTION) {
            return;
        }
        const detail = message.detail || {};
        // The picker also handles subscribers; only location selections matter here.
        if (detail.recipientType && detail.recipientType !== LOCATION) {
            return;
        }
        const ids = Array.isArray(detail.selectedIds) ? detail.selectedIds : detail.selectedRecipients || [];
        setSelectedRecipients(ids.map((item) => (item && item.id) || item).filter((id) => typeof id === 'string'));
    }

    get working() {
        return this.state === 'working';
    }

    get bannerClass() {
        return `banner banner_${this.state}`;
    }

    get iconName() {
        return this.state === 'error' ? 'utility:error' : 'utility:success';
    }

    get iconVariant() {
        return this.state === 'error' ? 'error' : 'success';
    }

    async start(request) {
        const runId = ++this.runId;
        this.running = true;
        clearTimeout(this.hideTimer);
        this.visible = false;
        const labels = await this.labelsFor(request);
        this.waitForSave(request, labels, runId, 1);
    }

    async labelsFor(request) {
        const fallback = {
            products: 'the configured product',
            locations: `${request.extraRecipientIds.length} more location(s)`
        };
        try {
            const result = await getCopyLabels({
                productIds: request.productIds,
                recipientIds: request.extraRecipientIds
            });
            return {
                products: (result && result.products) || fallback.products,
                locations: (result && result.locations) || fallback.locations
            };
        } catch {
            return fallback;
        }
    }

    /** Silent check every second: nothing is shown until Salesforce has saved the bundle (never on Cancel). */
    waitForSave(request, labels, runId, attempt) {
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        setTimeout(async () => {
            if (runId !== this.runId) {
                return;
            }
            let saved = false;
            try {
                saved = await isSaved(request);
            } catch {
                saved = false;
            }
            if (saved) {
                this.show('working', `Adding ${labels.products} to ${labels.locations}…`);
                this.copy(request, labels, runId, 1);
                return;
            }
            if (attempt < POLL_TRIES) {
                this.waitForSave(request, labels, runId, attempt + 1);
                return;
            }
            // Nothing saved: cancelled, or a slow save that the background job still picks up.
            this.running = false;
            queueCopies(request).catch(() => {});
        }, POLL_MILLIS);
    }

    /** The save is in: copy it now (retry briefly while the quote is still locked). */
    async copy(request, labels, runId, attempt) {
        if (runId !== this.runId) {
            return;
        }
        try {
            const result = await copyNow(request);
            if (result && result.status === 'COPIED') {
                this.running = false;
                this.copied = true;
                this.show('done', `${labels.products} added to ${labels.locations}.`);
                this.refreshLines(request.quoteId);
                if (this.closed) {
                    reloadQuoteTab();
                }
                this.hideLater();
                return;
            }
            if (attempt < COPY_TRIES) {
                // eslint-disable-next-line @lwc/lwc/no-async-operation
                setTimeout(() => this.copy(request, labels, runId, attempt + 1), POLL_MILLIS);
                return;
            }
            throw new Error('the saved lines were not found');
        } catch (error) {
            this.running = false;
            queueCopies(request).catch(() => {});
            this.show(
                'error',
                `Could not add ${labels.products} to ${labels.locations}: ${errorText(error)}. ` +
                    'It will be retried in the background; refresh the quote in a minute.'
            );
        }
    }

    refreshLines(quoteId) {
        notifyRecordUpdateAvailable([{ recordId: quoteId }]).catch(() => {});
        this.dispatchEvent(new RefreshEvent());
    }

    show(state, message) {
        this.state = state;
        this.message = message;
        this.visible = true;
    }

    hideLater() {
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this.hideTimer = setTimeout(() => {
            this.visible = false;
        }, DONE_VISIBLE_MILLIS);
    }
}

/** Reloads the focused console tab (the quote). Outside a console app there is no tab to reload. */
function reloadQuoteTab() {
    getFocusedTabInfo()
        .then((tab) => (tab && tab.tabId ? refreshTab(tab.tabId, { includeAllSubtabs: false }) : null))
        .catch(() => {});
}

function errorText(error) {
    return (error && error.body && error.body.message) || (error && error.message) || 'unknown error';
}
