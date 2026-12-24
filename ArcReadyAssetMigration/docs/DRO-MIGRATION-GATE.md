# DRO migration gate

ARC Activator submits a zero-change order to Dynamic Revenue Orchestration (DRO) so that DRO decomposes it and creates
the fulfillment assets. The customer already has the service, so the plan must **not** create billing accounts, start
billing or call provisioning systems for these orders. Normal orders keep the full plan.

The gate reads the migration flag on the **fulfillment order line** and skips the steps that would touch the outside world.

## Why on the fulfillment line

Rule conditions can only read what is hydrated for the product the scenario runs on. Scenarios that run on technical
(decomposed) products see the fulfillment line and its attributes, not the order header. A condition on the order
header silently evaluates to false there. So the flag is pushed down to the fulfillment line:
`Order.SC_Asset_Migration__c` → formula `FulfillmentOrderLineItem.SC_Asset_Migration__c` (both in this package).

## Setup (once per org)

1. **Deploy this package** and assign the `SC_Arc_Activator` permission set to the user who runs ARC Activator.
2. **Context attribute and tag.** In your extended sales transaction context (clone the standard one if you have not),
   on the fulfillment line node (`FulfillmentTransactionItem`): add an attribute for the migration flag, a tag for it
   (for example `SCAssetMigration__c`), and map it to `FulfillmentOrderLineItem.SC_Asset_Migration__c`.
3. **DRO Context Definition Settings** (Setup > Dynamic Revenue Orchestrator): point the sales transaction context at
   your extended context and map its nodes. Without this the rule builder only offers the standard tags.
4. **Rule library.** Create (or re-clone) the DRO rule library on the extended context (API name `DRORuleLibrary`,
   usage type Dynamic Revenue Orchestrator) and activate its version. Saving a rule fails until it exists.
5. **Execution rules.** On every step that must not run for a migrated asset (billing account, start billing,
   provisioning calls, shipping, field visits): Configure Execution Rules → based on *Fulfillment Line Items* →
   the migration tag **Equals False**. For a migration order the condition is false and the step is **Skipped**.
   Leave at least one step without the rule (for example a final "Service Live" milestone) so the plan completes and
   DRO creates the fulfillment assets.

   To skip a whole plan instead, put the same rule on the scenario. If you keep two scenarios on one product
   (normal and migration), make their conditions exact opposites so exactly one is selected.

6. **Order-activation automation.** ARC Activator activates each order so DRO accepts it. Add the entry condition
   `SC_Asset_Migration__c = false` to every record-triggered flow that runs on order activation (assetize, contract,
   billing activation). Zero-change lines are refused by assetization anyway, which is what prevents duplicate assets.

## Check it

- Submit one normal order and one flagged order. On the flagged order's plan, the gated steps show **Skipped** and the
  final milestone **Completed**; the normal order runs every step.
- DRO's Decision Explainer on the order shows which scenarios and rules were evaluated.
- The fulfillment assets of the flagged order link back to the original assets (`AssetFulfillmentDecomp`).

## The silent failure to watch

If the user DRO evaluates the rules as cannot read the formula field, the tag reads as false, "Equals False" matches,
and migration orders run real billing and provisioning. Nothing errors. Grant read on the flag fields (the
`SC_Arc_Activator` permission set does) and re-check after every permission change.

Every new scenario or step added later needs the same rule.
