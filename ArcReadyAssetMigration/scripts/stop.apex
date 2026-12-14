// ARC Activator: stop a run. Cancels the next dispatcher pass and queued worker links; a running link finishes.
// Nothing is lost: run scripts/run-arc-activator.apex again to resume.
System.debug(LoggingLevel.INFO, 'ARC Activator: aborted ' + SC_ArcActivatorDispatcher.stop() + ' job(s).');
