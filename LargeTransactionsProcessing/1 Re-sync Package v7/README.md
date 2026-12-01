# Large Deal Re-sync Package v7 (Revenue Cloud, Winter '27)

Reusable components from Stratus Carta's Large Transactions Testing (October–November 2026, Winter '27).

**What it solves:** With **Asynchronous Opportunity Sync** on, quote changes no longer reach the Opportunity on their own. Summer '26 re-synced after every calculation. This package brings that behaviour back for synced quotes, safely:

- It re-syncs once per finished calculation.
- It clears stale Opportunity products first, so the Opportunity isn't inflated.
- It never runs two syncs on the same quote at the same time.
- **New in v7:** it always finishes on a sync, so Create Order works straight after an edit or Reprice All (no E16).

It also includes the scripts we used to build Large Deal test quotes, check the re-sync, and clear E16 by hand, and (added 13/11/2026, updated 16/11/2026) everything needed for **quote documents to 15,000 lines with Document Generation**: see `document-generation/README.md`.

> Deployed and tested in stratuscarta18 (Enterprise Edition production org, Winter '27) on 04/11/2026, deploy 0Afa3002S2B0qqyCIB. Test it in your own sandbox before using it in production.

## Version history

| Version | Change |
|---|---|
| v7 (04/11/2026) | `releaseLock()` ends by calling Sync Quote to Opportunity (`finalSync()`), unless a sync is already running or a pending re-sync will sync at its own end. Fixes E16 on Create Order. Test `pendingRequestKeepsLockAndRequestsAgain` fixed (it failed on v6 in production and blocked every deploy). |
| v6 | An edit made while a re-sync runs is queued (*Re-sync Pending*) and synced next, not dropped. |
| v5 | One batch job instead of chained queueables ("Maximum stack depth has been reached"). |

v6 is kept in `rollback v6/` (class only; the flows and fields are unchanged).

## Contents

```
force-app/main/default/
  classes/
    QuoteCleanResync.cls            Batch + invocable action: stop sync → delete products → turn sync on → sync → check → unlock → final sync
    QuoteCleanResyncTest.cls        Tests for production deployment
  flows/
    Quote_Resync_Request_Lock       Before-save, Quote (v3): decides a re-sync is needed (or queues one)
    Quote_Resync_Clean_Sync         After-save, Quote (v2): starts the QuoteCleanResync batch job
  objects/Quote/fields/
    Resync_In_Progress__c           Checkbox: the lock (one re-sync at a time)
    Resync_Pending__c               Checkbox: a quote change arrived while a re-sync was running
    Resync_Requested_At__c          Date/time: last request (a lock older than 15 min is ignored)
    Resync_Last_Error__c            Long text: outcome of the last run (blank = it worked)
  permissionsets/
    Quote_Resync_Fields             Read/edit on the four fields
  flows/Quote_Document_from_Word_Template   Screen flow: pick a Word template, request a PDF of the quote (Quote-<number>_<date>_<time>)
  quickActions/Quote.Document_Generation   Quote button "Document Generation": opens the flow
  documentGenerationSettings/DocGen      Document Generation settings: server-side generation on
manifest/
  package.xml                       Everything above
  classes_only.xml                  The two classes (for a class-only update, as used for v7)
  document_generation.xml           The Document Generation flow, button and settings
document-generation/
  README.md                         Set-up steps: deploy, context attributes, Word template, button on the Quote page
  Basic Quote Template.docx         The Word template
  reference/                        Our Quote Record Page and the three context attributes, for comparison (not for deployment)
rollback v6/                        QuoteCleanResync.cls as it was before v7
scripts/apex/
  create_large_quote_test_data_pst.apex       Builds Large Deal test quotes through Place Sales Transaction (FORCE pricing)
  sync_quote_to_opportunity.apex              Syncs one quote now: clears E16 by hand
  check_resync_state.apex                     Lines vs Opportunity products, totals, lock fields, recent jobs
  measure_background_after_the_fact.apex      Background completion times from record timestamps
  measure_background_completion.apex          Same, measured from a known click time
scripts/shell/
  run_pst_loop.sh                             Runs the test-data script repeatedly until all lines are loaded
```

## Prerequisites

Both toggles are on the Revenue Settings page, not Pricing Settings:

- Setup → **Revenue Settings** → **Large Transaction Processing**: on.
- Setup → **Revenue Settings** → **Asynchronous Processing for Quote to Opportunity Sync**: on.
- Users who work on Large Deal quotes need the **Large Transaction** permission.
- Add the **Initiate Sync** action to the Quote page layout. With Asynchronous Opportunity Sync on, Start Sync is no longer offered on any quote, so without it users can't sync at all.
- The pricing procedure must use only supported elements for Large Deal quotes. In our org, a **Promotion Execution** step and the **ItemLocationPrice** decision table made every Large Deal quote fail (SF-Pricing-00010). Salesforce documents that large transactions support only Advanced decision tables.

## Deploy

`package.xml` is the re-sync only. For quote documents, deploy `document_generation.xml` and follow `document-generation/README.md`.

```bash
# Sandbox
sf project deploy start --manifest manifest/package.xml --target-org <alias>
sf org assign permset --name Quote_Resync_Fields --target-org <alias>

# Production: the tests must pass
sf project deploy start --manifest manifest/package.xml --target-org <alias> \
  --test-level RunSpecifiedTests --tests QuoteCleanResyncTest

# Updating from v6 (class only, as done on 04/11/2026)
sf project deploy start --manifest manifest/classes_only.xml --target-org <alias> \
  --test-level RunSpecifiedTests --tests QuoteCleanResyncTest
```

- The flows are set to **Active** in the metadata.
- Assign the permission set to **every user who edits quotes**. Without field access the automation misbehaves silently.
- If your org has required fields or validation rules on Account, Opportunity, Product or Quote, add them in the test's `makeData()`.
- **Document Generation:** `sf project deploy start --manifest manifest/document_generation.xml --target-org <alias>`, then the manual steps in `document-generation/README.md` (context attributes, Word template, button on the Quote page).
- **Rollback to v6:** copy `rollback v6/QuoteCleanResync.cls` over the class and deploy `classes_only.xml`. E16 will come back.

## How it works

1. **Step 1 flow (before save):** when a quote's `CalculationStatus` changes to its final value, the flow decides what to do.
   - The final value is `CompletedWithPricing` for Large Deal quotes (tax skipped) and `CompletedWithTax` for others.
   - **If a re-sync is already running:** it ticks *Re-sync Pending*.
   - **Otherwise, if `IsSyncing` is true:** it sets the lock and stamps *Re-sync Requested At*.
2. **Step 2 flow (after save):** when *Re-sync Requested At* changes and the lock is on, it calls the **Clean Re-sync Quote to Opportunity** Apex action.
3. **QuoteCleanResync (one batch job):**
   1. It skips the clean-up if the Opportunity already matches the quote (same product count and Amount).
   2. It stops the sync (`Opportunity.SyncedQuoteId = null`). Synced Opportunity products can't be deleted otherwise (`INVALID_OPERATION`).
   3. It deletes the Opportunity products, 2,000 per chunk.
   4. It turns the sync back on (`SyncedQuoteId = quote`), so `IsSyncing` stays true and the quote keeps showing **Cancel Sync**.
   5. It calls `syncQuoteOpportunity` with input `quoteId` **as a String**, which copies the current lines.
   6. A follow-up check keeps the lock until the products match. It then releases the lock, or starts the queued re-sync if *Re-sync Pending* is ticked, and writes the outcome to *Re-sync Last Error*.
   7. **v7:** releasing the lock is itself a write to the quote, so it then calls `syncQuoteOpportunity` once more. This also covers the skip in step 1 (after Reprice All on an already matching quote). It doesn't sync if the Opportunity no longer syncs this quote, if a QuoteToOpportunitySync job is already running (two at once duplicate products), or if a pending re-sync is about to run. This last sync's outcome goes to the debug log only: saving it on the quote would block orders again.

See `PSEUDOCODE.md` for the full logic.

## Measured in the Pass 2 re-test (04/11/2026, Large Deals on, v7)

| Quote lines | Quote Edit on screen | Re-sync done (Opportunity updated) | Create Order on screen | Order job |
|---|---|---|---|---|
| 10 | 10 s | 72 s | 6 s | 3 s |
| 2,000 | 20 s | 84 s | 5 s | 14 s |
| 8,000 | 63 s | 134 s | 10 s | 47 s |
| 15,000 | 128 s | 219 s | 12 s | 99 s |

All 14 sizes (10 to 16,000 lines) created their order after an edit. With v6 every one failed with E16.

## Things we learned the hard way

- **Any write to a synced quote after its last sync blocks Create Order (E16).** "We couldn't create an order from your quote because it's currently syncing with its opportunity and has uncommitted changes. Wait for the sync to complete, then try again." Waiting doesn't help: nothing syncs the quote by itself. Even one custom field counts, including fields written by automation or integrations. Whatever writes to a synced quote must finish by calling Sync Quote to Opportunity. To clear it by hand, run `scripts/apex/sync_quote_to_opportunity.apex`.
- **Set Large Deal when the quote is created.** Turning it on later fails above 1,000 lines with "Your quote was not updated".
- **Add lines to Large Deal quotes through Place Sales Transaction with FORCE pricing**, up to 1,000 lines per call. With pricing skipped (`SKIP`), lines show £100 and then drop to £0 net at the first Reprice All. Lines inserted directly (Data Loader, Apex DML) price at £0 at any size, with no error.
- **A Large Deal quote holds at most 15,000 lines, and the API doesn't tell you.** Above that, Place Sales Transaction returns success, then its background job rejects the lines (LIMIT_EXCEEDED in Revenue Transaction Error Logs). Check the job and the error log, not the API response. The loader caps its targets at 15,000.
- **Chained queueable jobs hit "Maximum stack depth has been reached".** The quote is priced in Salesforce's own background job, so the flow already starts deep in a chain. That's why the class runs as a batch job.
- **The action's quote ID must be a String.** Passing an Id gives "Unexpected data type for quoteId: expected String". From Apex the action is `syncQuoteOpportunity`; the flow-file name `syncQuoteOpportunity-syncQuoteOpportunity` doesn't work there.
- **The sync action doesn't turn syncing on, and setting the synced quote doesn't copy lines.** You need both.
- **"Done" on screen isn't done.** Sync and orders finish in the background: 40 s and 99 s at 15,000 lines. Anything downstream must wait.
- **Back-to-back edits queue.** An edit made while a re-sync runs is synced next, about a minute later.
- **Test classes can block a production deploy.** `Test.stopTest()` runs every queued job to the end, so a test that checks a state in the middle of the chain must not wrap that part in `startTest()`/`stopTest()`.

## Scripts

- `create_large_quote_test_data_pst.apex`
  - Set `accountId` and `productId` (and `nameTemplate`, `lineCounts`), then run it from the package root with `scripts/shell/run_pst_loop.sh` (set `SF_ORG` to your org alias).
  - Run 1 creates the Opportunities and Large Deal quotes (`IsLargeDeal` set at creation). Each later run adds up to 1,000 lines to one quote.
  - Keep `PRICING = 'FORCE'`. Targets above `LARGE_DEAL_MAX` (15,000) are loaded to 15,000 and reported as capped.
- `sync_quote_to_opportunity.apex`: clears E16 on one quote. Wait for the background sync before Create Order.
- `check_resync_state.apex`: whether a quote's re-sync has finished and matches (products = lines, Amount = total).
- `measure_background_after_the_fact.apex` reports background completion times per quote: order products, clone lines, Opportunity products, and AsyncOperationTracker jobs.
