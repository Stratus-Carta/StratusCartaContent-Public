import { LightningElement, api, wire } from 'lwc';
import { MessageContext, publish } from 'lightning/messageService';
import CONFIGURATOR_CHANNEL from '@salesforce/messageChannel/lightning__productConfigurator_notification';
import getContext from '@salesforce/apex/SC_ConfigureLocationController.getContext';
import queueCopies from '@salesforce/apex/SC_ConfigureLocationController.queueCopies';
import { getSelectedRecipients, requestCopy } from 'c/sc_copyBus';

const QUOTE_PREFIX = '0Q0';
/** Lines added in the open configurator session have temporary ids starting with this. */
const NEW_LINE_PREFIX = 'ref_';

/**
 * Keep Location on Configure: invisible component on the product configurator flow screen.
 *
 * Salesforce saves a product configured from Browse Catalogs (Configure, then Save & Exit) from the
 * configurator session, which has no location. This component puts the first selected location on every new
 * line of the session, over the configurator's message channel (lightning__productConfigurator_notification,
 * action valueChanged, custom-field format), so Salesforce's own Save & Exit saves the lines on it.
 *
 * With more than one location selected, it hands the "copy to the other locations" request to
 * sc_copyStatusBanner on the Browse Catalogs screen when the configurator closes (Save & Exit and Cancel look
 * the same from here; Cancel saves nothing, so nothing gets copied). Without the banner on screen, the copy
 * is queued as a background job.
 */
export default class Sc_locationSync extends LightningElement {
    /** Configurator context transactionId (the quote Id). */
    @api transactionId;
    /** Configurator context transactionLineId (the configured line). */
    @api transactionLineId;

    _items;
    _apiInProgress = false;
    /** Selected locations, first one is put on the configurator lines; null until loaded. */
    recipients = null;
    sentLineIds = new Set();
    /** New root lines in this session: line id -> product Id. */
    newRoots = new Map();
    openedAt = Date.now();

    @wire(MessageContext) messageContext;

    /** Data Manager salesTransactionItems: the lines in the configurator session. */
    @api
    get salesTransactionItems() {
        return this._items;
    }
    set salesTransactionItems(value) {
        this._items = value;
        this.sync();
    }

    /** Data Manager isApiInProgress: changes are only sent while the configurator is idle. */
    @api
    get isApiInProgress() {
        return this._apiInProgress;
    }
    set isApiInProgress(value) {
        this._apiInProgress = value;
        if (!value) {
            this.sync();
        }
    }

    get quoteId() {
        return this.transactionId && this.transactionId.startsWith(QUOTE_PREFIX) ? this.transactionId : null;
    }

    connectedCallback() {
        this.loadRecipients();
    }

    disconnectedCallback() {
        if (!this.quoteId || !this.recipients || this.recipients.length < 2 || !this.newRoots.size) {
            return;
        }
        const request = {
            quoteId: this.quoteId,
            productIds: [...new Set([...this.newRoots.values()].filter(Boolean))],
            primaryRecipientId: this.recipients[0],
            extraRecipientIds: this.recipients.slice(1),
            openedAtMillis: this.openedAt
        };
        if (!requestCopy(request)) {
            queueCopies(request).catch((error) => console.error('[sc_locationSync] queueCopies failed', error));
        }
    }

    async loadRecipients() {
        if (!this.quoteId) {
            return;
        }
        try {
            const context = await getContext({ quoteId: this.quoteId });
            if (!context) {
                return;
            }
            const onQuote = context.quoteRecipientIds || [];
            // Locations selected in Browse Catalogs, else the quote's only location.
            let ids = getSelectedRecipients().filter((id) => onQuote.includes(id));
            if (!ids.length && onQuote.length === 1) {
                ids = [...onQuote];
            }
            this.recipients = ids;
            this.sync();
        } catch (error) {
            console.error('[sc_locationSync] could not read the locations', error);
        }
    }

    /** Puts the location on every new line that has none yet, and remembers the new root lines. */
    sync() {
        const items = this._items;
        if (!this.recipients || !this.recipients.length || this._apiInProgress || !items || !items.length) {
            return;
        }
        const primary = this.recipients[0];
        const byId = new Map(items.map((item) => [item.id, item]));
        const changes = [];
        items.forEach((item) => {
            if (!isNewLine(item) || !item.LineItemPath) {
                return;
            }
            const path = item.LineItemPath.split('/');
            if (path.length === 1) {
                this.newRoots.set(item.id, productOf(item));
            }
            if (recipientOf(item) || this.sentLineIds.has(item.id)) {
                return;
            }
            // A child added under an existing line keeps that line's location.
            const parent = path.length > 1 ? byId.get(path[path.length - 2]) : null;
            const location = (parent && recipientOf(parent)) || primary;
            this.sentLineIds.add(item.id);
            changes.push({ key: path, values: [{ field: 'SalesTransactionRecipient', value: location }] });
        });
        if (changes.length) {
            publish(this.messageContext, CONFIGURATOR_CHANNEL, { action: 'valueChanged', data: changes });
        }
    }
}

function isNewLine(item) {
    return typeof item.id === 'string' && item.id.startsWith(NEW_LINE_PREFIX);
}

function recipientOf(item) {
    const value = item.SalesTransactionRecipient;
    return (value && (value.id || value)) || null;
}

function productOf(item) {
    const value = item.Product;
    return (value && (value.id || value)) || null;
}
