/**
 * Keep Location on Configure: shared state between the Browse Catalogs screen and the product configurator.
 *
 * An LWC module is loaded once per page, so both components see the same instance:
 * - sc_copyStatusBanner (Browse Catalogs) records the locations the rep selected in the location picker;
 * - sc_locationSync (configurator) reads them, and when the configurator closes hands the
 *   "copy to the other locations" request back to the banner, which is still on screen.
 */
let selectedRecipientIds = [];
const listeners = new Set();

/** Records the locations currently selected in the Browse Catalogs location picker. */
export function setSelectedRecipients(ids) {
    selectedRecipientIds = Array.isArray(ids) ? [...new Set(ids.filter(Boolean))] : [];
}

/** The locations last selected in the Browse Catalogs location picker (may be empty). */
export function getSelectedRecipients() {
    return [...selectedRecipientIds];
}

/**
 * Registers the component that copies and shows progress.
 * @param {(request: object) => void} listener
 * @returns {() => void} call to unregister
 */
export function onCopyRequest(listener) {
    listeners.add(listener);
    return () => listeners.delete(listener);
}

/**
 * Asks the on-screen banner to copy the configured bundle to the other locations.
 * @param {object} request quoteId, productIds, primaryRecipientId, extraRecipientIds, openedAtMillis
 * @returns {boolean} true when a banner took the request
 */
export function requestCopy(request) {
    if (!listeners.size) {
        return false;
    }
    listeners.forEach((listener) => listener(request));
    return true;
}
