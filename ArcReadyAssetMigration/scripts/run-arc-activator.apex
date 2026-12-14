// ARC Activator: start a run, or resume a stopped one (all progress is in the ledger).
// Run:  sf apex run -o <alias> -f scripts/run-arc-activator.apex
// Null = use SC_Arc_Activator_Setting__mdt.Default. Out-of-range values are clamped.
Integer phase1Chunk = null; // root assets amended, ordered and activated per worker link (1-20, default 10)
Integer phase2Chunk = null; // orders submitted to DRO per worker link (1-50, default 20)
Integer maxWorkers = null;  // account workers running at the same time (1-50, default 20)

Id jobId = SC_ArcActivatorDispatcher.start(phase1Chunk, phase2Chunk, maxWorkers);
System.debug(LoggingLevel.INFO, 'ARC Activator dispatcher started: ' + jobId);
