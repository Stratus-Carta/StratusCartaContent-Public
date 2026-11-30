# Re-sync pseudocode

Goal: once a synced quote finishes calculating, the Opportunity is re-synced in the background, with **only one sync running at a time**, so Opportunity products are never duplicated.

Stepped order: **stop sync → delete products → turn sync back on → sync → check → unlock, or run the queued re-sync → final sync (v7).**

```text
-- FLOW 1: Quote Re-sync: Request and Lock   (Quote, before save)
WHEN Quote.CalculationStatus has just changed
  final := IsLargeDeal ? "CompletedWithPricing"      -- Large Deal: tax is skipped
                       : "CompletedWithTax"
  IF CalculationStatus <> final THEN stop            -- ignore intermediate values, or the sync runs twice

  running := ResyncInProgress
             AND ResyncRequestedAt > now - 15 minutes -- an older lock is treated as stale
  IF running THEN
    ResyncPending := true                             -- queue it; never start a second sync
  ELSE IF IsSyncing THEN
    ResyncInProgress  := true                         -- take the lock
    ResyncPending     := false
    ResyncRequestedAt := now                          -- this change starts Flow 2
  END IF

-- FLOW 2: Quote Re-sync: Clean Sync   (Quote, after save)
WHEN ResyncRequestedAt changed AND ResyncInProgress
  start batch job QuoteCleanResync(quote)             -- a batch starts a fresh job chain

-- APEX: QuoteCleanResync   (one batch job)
START
  IF count(Opportunity products) = count(quote lines)
     AND Opportunity.Amount = Quote.TotalPrice
    THEN skip, go to RELEASE(ok)                      -- already in sync (e.g. straight after Initiate Sync)
  Opportunity.SyncedQuoteId := null                   -- stop the sync: products on a synced
                                                      -- Opportunity can't be deleted (INVALID_OPERATION)
EXECUTE (2,000 records at a time)
  delete the Opportunity products
FINISH
  Opportunity.SyncedQuoteId := quote                  -- sync back on: IsSyncing = true, "Cancel Sync" shows
  call syncQuoteOpportunity(quoteId as String)        -- copies the current quote lines
  schedule CHECK in 1 minute

CHECK   (the lock stays on while the sync writes)
  IF products = lines          THEN outcome := ok
  ELSE IF products > lines     THEN outcome := "Duplicates: <counts>"
  ELSE IF checks remain        THEN schedule CHECK in 1 minute; stop
  ELSE                              outcome := "Sync not complete: <counts>"
  RELEASE(outcome)

RELEASE(outcome)
  ResyncLastError := outcome                          -- blank means it worked
  IF ResyncPending THEN                               -- a quote change arrived during this re-sync
    ResyncPending     := false
    ResyncRequestedAt := now                          -- lock kept; Flow 2 starts the next re-sync
  ELSE
    ResyncInProgress  := false                        -- unlock
    FINAL_SYNC                                        -- v7: the unlock was a write to the quote
  END IF

FINAL_SYNC   (v7; also runs after the skip in START)
  IF Opportunity.SyncedQuoteId <> quote THEN stop     -- sync turned off: nothing to do
  IF a QuoteToOpportunitySync job is running THEN stop -- two syncs at once duplicate products
  call syncQuoteOpportunity(quoteId as String)        -- the last write to the quote is now a sync
  log any error (debug log only)                      -- saving it on the quote would block orders again
```

## Why each step is there

| Step | Problem it prevents |
|---|---|
| Final status only | Firing on both Completed With Pricing and Completed With Tax ran two syncs and duplicated products (500 lines gave 800 products) |
| Lock + Pending | A second edit during a re-sync would start an overlapping sync |
| Stop sync before delete | `INVALID_OPERATION: You can't add or remove the Opportunity Product … because it's synchronized with a Quote` |
| Delete before sync | The sync action adds and updates products but never removes leftovers |
| Turn sync back on | The sync action copies lines but doesn't set the synced quote, so IsSyncing would stay false and later edits would stop re-syncing |
| Quote ID as String | `Unexpected data type for quoteId: expected String` |
| One batch job | Chained queueable jobs failed with `Maximum stack depth has been reached` |
| Check before unlock | The sync writes in the background, so "job completed" doesn't mean the Opportunity is right |
| Final sync after unlock (v7) | Any write to a synced quote after its last sync makes Create Order fail with E16 ("currently syncing with its opportunity and has uncommitted changes"). v6 wrote the lock fields after the sync, and skipped the re-sync after Reprice All, so every order failed |
| No outcome saved after the final sync | Saving it on the quote would be another write after the sync, and bring E16 back |
