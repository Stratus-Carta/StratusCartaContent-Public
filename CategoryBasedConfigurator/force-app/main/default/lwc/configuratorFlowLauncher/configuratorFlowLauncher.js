/**
 * @description The screen of Product_Configurator_Category_Router.
 * Takes the category name productDiscoveryCategoryListener stored for this quote, deletes it so it
 * cannot be reused, asks ConfiguratorRouterController which configurator flow to open,
 * and runs that flow here with the same configuratorContext.
 */
import { LightningElement, api } from 'lwc';
import resolveFlow from '@salesforce/apex/ConfiguratorRouterController.resolveFlow';
import { categoryKey } from 'c/productDiscoveryCategoryListener';

export default class ConfiguratorFlowLauncher extends LightningElement {
    /** @description Supplied by the configurator host. @type {object} */
    @api configuratorContext;

    flowApiName;
    flowInputs;
    errorMessage;

    async connectedCallback() {
        const context = this.configuratorContext;
        const key = categoryKey(context.transactionId);
        const categoryName = sessionStorage.getItem(key);
        sessionStorage.removeItem(key);
        const nodes = context.addedNodes || [];
        const line = nodes.find((node) => node.id === context.transactionLineId) || nodes[0];
        try {
            this.flowInputs = [{ name: 'configuratorContext', type: 'SObject', value: context }];
            this.flowApiName = await resolveFlow({ productId: line ? line.product : null, categoryName });
        } catch (error) {
            this.errorMessage = error?.body?.message || 'The configurator could not be opened.';
        }
    }
}
