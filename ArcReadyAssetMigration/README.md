# ARC-Ready Asset Migration

Load your customers' existing assets straight into Revenue Cloud, then make them **ARC-ready** (amend, renew, cancel)
with **ARC Activator**. From the Stratus Carta video *ARC-Ready Asset Migration*.

## What's in this folder

| Path | What it is |
|---|---|
| [docs/ASSET-FIELDS.md](docs/ASSET-FIELDS.md) | The fields to load on each asset record, in load order, and what breaks when one is wrong |
| [load-templates/](load-templates) | CSV templates in load order with sample rows (a fictional coffee chain on fibre broadband) and a sample loader |
| [docs/DRO-MIGRATION-GATE.md](docs/DRO-MIGRATION-GATE.md) | How to make DRO skip billing and provisioning for migration orders |
| `force-app/` | ARC Activator (Apex, flows, fields, ledger, settings, permission set, tests) |
| `scripts/` | Run, monitor, stop, clean up and reset |

## Steps

1. Load the commercial assets with the fields in [ASSET-FIELDS.md](docs/ASSET-FIELDS.md) (templates in `load-templates/`).
2. Set up the [DRO migration gate](docs/DRO-MIGRATION-GATE.md).
3. Deploy ARC Activator and run it (below). Pilot a few accounts first.
4. Check the fulfillment assets, then clean up the temporary orders.

## The problem

When you migrate customers into Revenue Cloud, you can load their assets directly as commercial assets (Asset,
AssetAction, AssetActionSource, AssetStatePeriod with attributes, AssetRelationship). That gives you the commercial
layer only. The technical layer (the fulfillment assets DRO would have created for a new sale) is missing, so the
first change order either fails or re-provisions a service the customer already has.

## What this does

For every **flagged** root asset (`Asset.SC_Asset_Migration__c = true`), ARC Activator runs a **zero-change
amendment** (quantity change 0) to a priced order (directly, or through a quote), stamps the migration flag on the
order, activates it and **submits it to Dynamic Revenue Orchestration (DRO)**. DRO decomposes the order and creates the
**fulfillment assets**. Your DRO scenarios skip billing and provisioning for migration orders (gate them on the
fulfillment line flag, see below). Nothing is assetized: the order lines are "No Change", which assetization refuses,
so no duplicate assets are created.

A staging ledger shows where every asset is: Queued, In Progress, Completed, Failed or Skipped (bundle components
migrate with their root).

## How it works

```
run script ─► Dispatcher (Batch Apex, scope 1) ─► one Worker per account (Queueable, self-chaining links)
                  │  max N workers at once              seed ledger ─► phase 1: amend ─► order ─► flag ─► activate
                  └─ reschedules itself every minute    phase 2: submit to DRO ─► Completed, asset flag cleared
                     until no work is left                                  │
                                                       DRO ─► fulfillment orders ─► fulfillment assets
```

- **One worker per account**, strictly serial inside an account, parallel across accounts: two transactions never
  fight over the same account's row locks.
- **All progress lives in the ledger.** Each link routes by row state, so a stopped run resumes when you run the
  script again. In Progress rows are never put back to Queued (they are already amended).
- **Failures:** a failed amendment marks the row Failed and the asset keeps its flag, so the next run retries it.
  Later steps are retried up to Max Attempts. A Transaction Finalizer catches uncaught failures (limits included),
  charges them to the rows in flight and re-enqueues the worker; a row that failed before is retried on its own.
- **Activation order:** the worker stamps the migration flag on the order header, activates the order, and only then
  stamps the order lines. Editing order lines marks the order's prices stale, and a stale order refuses to activate.
- **Asynchronous steps:** if the org prices or creates the order asynchronously, the worker waits and re-checks every
  minute (up to Wait Timeout Minutes).

## Components

| Component | Type | What it does |
|---|---|---|
| `SC_Asset_Migration__c` on Asset, Order, OrderItem | Checkbox fields | Asset: migrate me. Order/OrderItem: this is a migration order (set by ARC Activator). |
| `SC_Asset_Migration__c` on FulfillmentOrderLineItem | Formula checkbox | `FulfillmentOrder.Order.SC_Asset_Migration__c`: the flag DRO can read on the fulfillment line. |
| `SC_Arc_Activator_Ledger__c` (+ tab) | Custom object | Staging ledger: one row per asset per run, with status, step, quote, order, error, job id, timestamps. |
| `SC_Arc_Activator_Setting__mdt` (`Default`) | Custom metadata | Max concurrent workers, phase 1 / phase 2 chunk sizes, amend via Order or Quote, wait timeout, max attempts. |
| `SC_ArcActivatorDispatcher` | Batch Apex | Hands each account to one worker, within the parallel budget; singleton; `start()` / `stop()`. |
| `SC_ArcActivatorWorker` | Queueable + Finalizer | Owns one account: seed, amend, order, flag, activate, submit, in chunks. |
| `SC_ArcActivatorService` / `SC_ArcActivatorActions` | Apex | The Revenue Cloud calls, behind an interface (mocked in tests). |
| `SC_Arc_Activator_Create_Order`, `SC_Arc_Activator_Submit_Order` | Autolaunched flows | Bridges for `createOrderFromQuote` and `submitOrder`, which Apex cannot invoke directly. |
| `SC_FulfillmentAssetQtyFix` + handler | Trigger on FulfillmentAsset | A No Change decomposition can leave a fulfillment asset at quantity 0: copies the migration line's quantity. |
| `SC_ArcActivatorCleanupBatch` | Batch Apex | Deletes the throwaway fulfillment orders, orders and quotes of Completed rows; keeps fulfillment assets and the ledger. Dry run first. |
| `SC_Arc_Activator` | Permission set | Classes, flows, settings, ledger, flag fields. |

## How the Revenue Cloud actions are called (no credential needed)

Everything runs in-process, as the user who starts the run. No named credential, no connected app.

| Step | How |
|---|---|
| `initiateAmendment` | Apex `Invocable.Action.createStandardAction('initiateAmendment')`; `amendAssetIds` must be a `List<String>`. |
| `createOrderFromQuote` (Quote path only) | Flow `SC_Arc_Activator_Create_Order`. Apex `Invocable.Action` creates the wrapper but `invoke()` throws *"createOrderFromQuote" isn't a valid action type*. |
| Order activation | `update Order.Status = 'Activated'`, then checked on `StatusCode` / `ActivatedDate`. |
| `submitOrder` | Flow `SC_Arc_Activator_Submit_Order` (same Apex limitation as above). |

## Requirements

Revenue Cloud with lifecycle-managed assets and Dynamic Revenue Orchestration, API 68.0. Products with decomposition
rules to technical products, and fulfillment scenarios on those technical products.

**DRO gate (do this in your org, it is not in this package; see [DRO-MIGRATION-GATE.md](docs/DRO-MIGRATION-GATE.md)):** map `FulfillmentOrderLineItem.SC_Asset_Migration__c` to
a context tag on the fulfillment-line node of your DRO context, re-clone and activate the rule library, and give every
scenario that must not run for migration orders an execution rule *tag equals false*. Grant read on the formula
field to the user DRO evaluates the rules as (assign `SC_Arc_Activator`): if that user cannot read it, the gate sees
"false" and migration orders run real billing and provisioning.

**Exclude migration orders from order-activation automation:** activating the order fires your "order activated"
automation. Add the entry condition `SC_Asset_Migration__c = false` to every record-triggered flow on Order activation
(assetize, contract, billing activation).

## Deploy

```bash
sf project deploy start -o <alias> --source-dir force-app --test-level RunSpecifiedTests \
  --tests SC_ArcActivatorTest --tests SC_ArcActivatorServiceTest
sf org assign permset -n SC_Arc_Activator -o <alias>     # the user who runs it + the DRO rule run-as user
```

Settings: Setup > Custom Metadata Types > ARC Activator Setting > Default.

| Setting | Default | Range | Why |
|---|---|---|---|
| Max Concurrent Workers | 20 | 1-50 | Stay under the org's concurrent long-running request limit. |
| Phase 1 Chunk Size | 10 | 1-20 | Root assets per link (amend + order + activate are heavy). |
| Phase 2 Chunk Size | 20 | 1-50 | Orders submitted per link. |
| Amend Output Type | Order | Order / Quote | Order = one call shorter. Use Quote if your pricing procedure only prices quotes. |
| Wait Timeout Minutes | 30 | 5-240 | Max wait for asynchronous pricing / order creation. |
| Max Attempts | 3 | 1-5 | Retries per asset before Failed. |

## Run

1. Load the assets (commercial layer, see [ASSET-FIELDS.md](docs/ASSET-FIELDS.md)) and set `SC_Asset_Migration__c = true` on every migrated asset (roots and
   bundle components).
2. Start the run (optional per-run overrides inside the script):

   ```bash
   sf apex run -o <alias> -f scripts/run-arc-activator.apex
   ```

   Pilot first (a few accounts / a few hundred roots) to calibrate chunk sizes and workers.

## Monitor

```bash
sf data query -o <alias> -f scripts/status.soql   # ledger by run / status / step
scripts/status.sh <alias>                         # + live jobs, next pass, failed rows, DRO plans of the orders
```

Or open the **ARC Activator Ledger** tab. On an order, DRO's Decision Explainer shows which scenarios were selected.

## Stop and resume

```bash
sf apex run -o <alias> -f scripts/stop.apex              # cancels the next pass and queued links
sf apex run -o <alias> -f scripts/run-arc-activator.apex # resumes from the ledger
```

A new run refuses to start while a dispatcher or workers of an earlier run are still live. Never set In Progress rows
back to Queued: those assets are already amended.

## Clean up and reset

```bash
sf apex run -o <alias> -f scripts/cleanup.apex      # dryRun = true first, then false
sf apex run -o <alias> -f scripts/reset-accounts.apex   # test orgs only: undo a run for the named accounts, re-flag assets
```

The cleanup works on Completed rows and on Failed rows that got as far as a quote or order. It deletes DRO's link
records (FulfillmentLineSourceRel, FulfillmentLineRel, FulfillmentStepSource) and the fulfillment orders, demotes and
deletes the migration orders, deletes their DRO plans (with steps) and the amendment quotes. It only deletes records
the ledger tracks, and only orders that carry the migration flag. It keeps the fulfillment assets, their junctions to
the commercial assets, and the ledger (rows get Cleaned Up At). The dry run is a preview in the same transaction: it
prints the counts and deletes nothing.

The reset (set your test account names in the script) runs the same cleanup, then deletes the fulfillment assets of the tracked assets (and their junctions,
relationships, attributes and state periods) and the ledger rows, and flags the assets again. The commercial assets
are not touched: a No-Change amendment adds no asset records, so the account is back to its loaded state.

## Limits and notes

- Chained Queueables: trial and Developer Edition orgs cap a chain at a few links. When a worker cannot enqueue its next
  link, the dispatcher's next pass (one minute later) re-dispatches the account and it resumes from the ledger.
- Assets on an account are processed serially; the largest account bounds the run time.
- The actions run in the worker's transaction and count against its limits; lower the chunk sizes if links hit limits.
- Bundle components are never amended on their own: they are Skipped and ride with their root. A flagged component
  whose root is not flagged is Failed with a message.

## Load templates

`load-templates/` holds one CSV per object, in load order (`00_` accounts and contacts, then `01_Asset` to
`06_AssetRelationship`). Rows use readable keys (account names, product codes, selling model names) instead of ids.
The sample rows are a fictional coffee chain with three cafés on a fibre broadband bundle (24 assets); replace them with
your own catalog's product codes, selling models and attributes.

```bash
cd load-templates
SF_ORG=<alias> KEY_PREFIX=NWC- python3 load.py    # re-runnable: inserts only what is missing
```

The loader expects the parent account to exist and the catalog (products, standard price book entries, selling models,
proration policy, attribute definitions, bundle components) to be in place. It is a sample for small volumes: for a
real migration, use your ETL tool with the same mapping.

## Disclaimer

Sample code from a Stratus Carta video, provided as is. Test in a sandbox and pilot on a few accounts before you run it
on production data.
