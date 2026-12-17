/**
 * @description Guided configurator: asks a few questions, one per step, instead of showing
 * the full product configurator. Runs next to the standard Data Manager on a configurator
 * flow screen. It reads the Data Manager's attributes and option groups, and sends the rep's
 * answers back over the documented configurator message channel, so pricing, validation
 * and Save & Exit stay standard.
 *
 * What to ask is set on the component in Flow Builder:
 * - attributeNames: attributes to ask, one step each
 * - includedOptions: options that are always on
 * - offeredOptions: options the rep can add, off until picked
 * Every other optional component is left out of the quote.
 */
import { LightningElement, api, wire } from 'lwc';
import { FlowAttributeChangeEvent } from 'lightning/flowSupport';
import { MessageContext, publish } from 'lightning/messageService';
import CONFIGURATOR_CHANNEL from '@salesforce/messageChannel/lightning__productConfigurator_notification';

const EXTRAS = 'extras';
const REVIEW = 'review';

const toNames = (text) => (text || '').split(',').map((name) => name.trim().toLowerCase()).filter(Boolean);

export default class GuidedConfigurator extends LightningElement {
    @api heading = 'Guided setup';
    @api attributeNames;
    @api includedOptions;
    @api offeredOptions;
    @api attributeCategories;
    @api isLastStep = false;

    _optionGroups;
    _isApiInProgress = false;
    stepIndex = 0;
    /** Answers: attribute Id -> picklist value Id. */
    answers = {};
    defaultsSent = false;

    @wire(MessageContext) messageContext;

    /** Data Manager option groups. */
    @api
    get optionGroups() {
        return this._optionGroups;
    }
    set optionGroups(value) {
        this._optionGroups = value;
        this.leaveOutOptions();
    }

    /** Data Manager isApiInProgress: changes are only sent while the configurator is idle. */
    @api
    get isApiInProgress() {
        return this._isApiInProgress;
    }
    set isApiInProgress(value) {
        this._isApiInProgress = value;
        this.leaveOutOptions();
    }

    // ---- What the Data Manager gives us ----

    get options() {
        return (this._optionGroups || []).flatMap((group) => group.components || []);
    }

    get attributes() {
        const all = (this.attributeCategories || []).flatMap((category) => category.attributes || []);
        return toNames(this.attributeNames)
            .map((name) => all.find((attribute) => attribute.label?.toLowerCase() === name))
            .filter(Boolean);
    }

    get productName() {
        return this._optionGroups?.[0]?.parentProductName;
    }

    // ---- Steps ----

    get steps() {
        const steps = this.attributes.map((attribute) => ({ id: attribute.id, label: attribute.label }));
        if (this.extras.length) {
            steps.push({ id: EXTRAS, label: 'Extras' });
        }
        steps.push({ id: REVIEW, label: 'Review' });
        return steps;
    }

    get currentStep() {
        return this.steps[this.stepIndex].id;
    }

    get progressLabel() {
        return `Step ${this.stepIndex + 1} of ${this.steps.length}: ${this.steps[this.stepIndex].label}`;
    }

    get isReady() {
        return Boolean(this.defaultsSent && this.attributeCategories);
    }

    get isBusy() {
        return this._isApiInProgress;
    }

    get isExtrasStep() {
        return this.currentStep === EXTRAS;
    }

    get isReviewStep() {
        return this.currentStep === REVIEW;
    }

    get isFirstStep() {
        return this.stepIndex === 0;
    }

    /** The attribute asked in this step, with its values as tiles. */
    get question() {
        const attribute = this.attributes.find((item) => item.id === this.currentStep);
        if (!attribute) {
            return null;
        }
        const values = [...(attribute.attributePicklist?.values || [])].sort((a, b) => a.sequence - b.sequence);
        return {
            title: `Choose the ${attribute.label.toLowerCase()}`,
            choices: values.map((value) => {
                const selected = this.answers[attribute.id] === value.id;
                return { id: value.id, label: value.displayValue, selected: String(selected), css: `tile${selected ? ' tile-selected' : ''}` };
            })
        };
    }

    get extras() {
        const offered = toNames(this.offeredOptions);
        return this.options
            .filter((option) => offered.includes(option.name.toLowerCase()))
            .sort((a, b) => offered.indexOf(a.name.toLowerCase()) - offered.indexOf(b.name.toLowerCase()))
            .map((option) => ({
                id: option.id,
                name: option.name,
                selected: String(Boolean(option.isSelected)),
                action: option.isSelected ? 'Added' : 'Add',
                css: `tile${option.isSelected ? ' tile-selected' : ''}`
            }));
    }

    get isNextDisabled() {
        return this.isBusy || Boolean(this.question && !this.answers[this.currentStep]);
    }

    /** Lines on the review step. */
    get review() {
        const lines = this.attributes.map((attribute) => ({
            id: attribute.id,
            label: attribute.label,
            value: attribute.attributePicklist?.values.find((value) => value.id === this.answers[attribute.id])?.displayValue
        }));
        const names = this.options.filter((option) => option.isSelected).map((option) => option.name);
        lines.push({ id: 'options', label: 'Included', value: names.join(', ') });
        return lines;
    }

    // ---- Actions ----

    handleChoice(event) {
        const attribute = this.attributes.find((item) => item.id === this.currentStep);
        const value = event.currentTarget.dataset.id;
        this.answers = { ...this.answers, [attribute.id]: value };
        this.send([{ key: attribute.productKey, field: 'AttributeField', attributeId: attribute.id, value }]);
    }

    handleExtra(event) {
        const option = this.options.find((item) => item.id === event.currentTarget.dataset.id);
        this.send([option.isSelected ? this.deselect(option) : this.select(option)]);
    }

    handleNext() {
        this.goTo(this.stepIndex + 1);
    }

    handleBack() {
        this.goTo(this.stepIndex - 1);
    }

    goTo(index) {
        this.stepIndex = index;
        this.isLastStep = this.isReviewStep;
        this.dispatchEvent(new FlowAttributeChangeEvent('isLastStep', this.isLastStep));
        if (this.isLastStep) {
            // Show real totals in the price summary of the review step.
            publish(this.messageContext, CONFIGURATOR_CHANNEL, { action: 'updatePrices' });
        }
    }

    /** Once, when the product opens: turn off the optional components the rep did not ask for. */
    leaveOutOptions() {
        if (this.defaultsSent || this._isApiInProgress || !this.options.length) {
            return;
        }
        this.defaultsSent = true;
        const keep = toNames(this.includedOptions);
        const changes = this.options
            .filter((option) => option.isSelected && !option.isPersisted && !option.isComponentRequired)
            .filter((option) => !keep.includes(option.name.toLowerCase()))
            .map((option) => this.deselect(option));
        if (changes.length) {
            this.send(changes);
        }
    }

    select(option) {
        return {
            key: option.productKey?.length > 1 ? option.productKey.slice(0, -1) : this.attributes[0]?.productKey,
            productRelatedComponentId: option.productRelatedComponent.id,
            field: 'isSelected',
            value: true
        };
    }

    deselect(option) {
        return { key: [...option.productKey], field: 'isSelected', value: false };
    }

    send(data) {
        publish(this.messageContext, CONFIGURATOR_CHANNEL, { action: 'valueChanged', data });
    }
}
