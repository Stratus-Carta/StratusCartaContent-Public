/**
 * @description Stores the name of the category the rep is browsing in the standard
 * Product List, for the Product Configurator Category Router. Place it on the product
 * list screen of your Discover Products flow and map its recordId to the flow's recordId.
 *
 * Lightning Web Security blocks reading the grid's DOM, and the grid exposes the
 * category nowhere else. A page stylesheet can still match the grid's active category
 * link, so one rule per mapped category gives this component's hidden probe its own
 * animation; animationstart then reports which category is active.
 *
 * The name is written to session storage, under a key for this quote, when the category changes and again on every
 * click on this screen, so the Configure click always carries the current category.
 * configuratorFlowLauncher deletes it as soon as it reads it.
 */
import { LightningElement, api } from 'lwc';
import getCategoryNames from '@salesforce/apex/ConfiguratorRouterController.getCategoryNames';

/**
 * Session storage key for a quote, read once and deleted by configuratorFlowLauncher.
 * The quote Id keeps quotes open in different console tabs apart.
 * @param {string} quoteId quote record Id
 * @returns {string}
 */
export function categoryKey(quoteId) {
    return `productDiscovery.browsedCategory.${String(quoteId || '').slice(0, 15)}`;
}
const PREFIX = 'pd-category-';

export default class ProductDiscoveryCategoryListener extends LightningElement {
    /** @description Quote being built; map to the flow's recordId. @type {string} */
    @api recordId;

    categoryNames = [];
    browsedCategory;
    rules = document.createElement('style');

    async connectedCallback() {
        document.addEventListener('click', this.storeCategory, true);
        window.addEventListener('pagehide', this.clearCategory);
        this.categoryNames = await getCategoryNames();
        const rule = (name, selector) =>
            `@keyframes ${PREFIX}${name} { from { opacity: 1; } to { opacity: 1; } }\n` +
            `${selector} .pd-category-probe { animation: ${PREFIX}${name} 1ms; }`;
        this.rules.textContent = [rule('none', '')]
            .concat(
                this.categoryNames.map((name, index) => {
                    const label = name.replace(/["\\]/g, '\\$&');
                    return rule(index, `html:has(.slds-nav-vertical__item.slds-is-active > a[data-label="${label}"])`);
                })
            )
            .join('\n');
        document.head.appendChild(this.rules);
    }

    disconnectedCallback() {
        document.removeEventListener('click', this.storeCategory, true);
        window.removeEventListener('pagehide', this.clearCategory);
        this.rules.remove();
        this.clearCategory();
    }

    handleCategoryChange(event) {
        this.browsedCategory = this.categoryNames[event.animationName.slice(PREFIX.length)];
        this.storeCategory();
    }

    // Capture phase: runs before the grid handles the click. Skipped while this
    // screen is hidden (for example in another console tab).
    storeCategory = () => {
        if (!this.template.querySelector('.pd-category-probe')?.offsetParent) {
            return;
        }
        if (this.browsedCategory) {
            sessionStorage.setItem(categoryKey(this.recordId), this.browsedCategory);
        } else {
            this.clearCategory();
        }
    };

    clearCategory = () => sessionStorage.removeItem(categoryKey(this.recordId));
}
