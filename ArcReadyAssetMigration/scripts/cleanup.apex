// ARC Activator cleanup: deletes the throwaway fulfillment orders, migration orders and amendment quotes of
// Completed (and Failed) ledger rows. Keeps fulfillment assets, their junctions and the ledger. Only touches
// records the ledger tracks, and only orders that carry the migration flag.
// Run:  sf apex run -o <alias> -f scripts/cleanup.apex      (dry run first; then set dryRun = false)
Boolean dryRun = true;

if (dryRun) {
    // Preview in this transaction: counts what would be deleted, deletes nothing.
    System.debug(LoggingLevel.INFO, 'ARC Activator cleanup preview: ' + SC_ArcActivatorCleanupBatch.preview());
} else {
    Id jobId = SC_ArcActivatorCleanupBatch.run(false);
    System.debug(LoggingLevel.INFO, 'ARC Activator cleanup started: ' + jobId + '. Check progress with scripts/status.sh.');
}
