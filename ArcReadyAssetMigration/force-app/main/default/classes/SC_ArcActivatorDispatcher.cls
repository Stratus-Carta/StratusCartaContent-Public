/**
 * ARC Activator dispatcher: Batch Apex, scope 1, stateful, singleton.
 *
 * Finds the accounts that own flagged assets (or still have open ledger rows) and, in each execute(), enqueues
 * exactly one SC_ArcActivatorWorker for one account. A batch is used because a Queueable may enqueue only one job
 * per transaction and so cannot fan out; scope 1 gives every account its own transaction and its own legal enqueue.
 *
 * - Never two workers on one account: an account is skipped while a worker job of its own is live (job ids from
 *   this run's dispatch map, and the job id the worker stamps on the account's open ledger rows).
 * - Parallel budget: at most maxWorkers worker jobs live at once; the rest wait for a later pass.
 * - finish() schedules the next pass one minute later while work remains (undispatched or unfinished accounts).
 * - start() refuses to run while a dispatcher is live, or while workers of an earlier run are still active (an
 *   enqueued worker that has not started yet leaves no ledger trace and could be dispatched twice).
 */
public with sharing class SC_ArcActivatorDispatcher implements Database.Batchable<Id>, Database.Stateful {
    public static final String JOB_NAME_PREFIX = 'SC ARC Activator Dispatcher';
    private static final List<String> LIVE_JOB_STATUSES = new List<String>{
        'Holding', 'Queued', 'Preparing', 'Processing'
    };
    private static final List<String> LIVE_CRON_STATES = new List<String>{
        'WAITING', 'ACQUIRED', 'EXECUTING', 'PAUSED', 'BLOCKED', 'PAUSED_BLOCKED'
    };

    public class ArcActivatorException extends Exception {
    }

    private final SC_ArcActivatorConfig config;
    private final String runId;
    private final Integer pass;
    /** Account -> worker job enqueued by this run (covers workers that have not stamped the ledger yet). */
    private Map<Id, Id> dispatchedJobs;
    private Integer dispatchedThisPass = 0;
    private Integer deferredThisPass = 0;

    @TestVisible
    private static Boolean rescheduleInTests = false;

    /** Tests set this so that jobs of a real run in the org (CronTrigger is not test-isolated) are ignored. */
    @TestVisible
    private static Datetime ignoreJobsBefore = Datetime.newInstanceGmt(2000, 1, 1);

    @TestVisible
    private SC_ArcActivatorDispatcher(SC_ArcActivatorConfig config, String runId, Integer pass, Map<Id, Id> dispatchedJobs) {
        this.config = config;
        this.runId = runId;
        this.pass = pass;
        this.dispatchedJobs = dispatchedJobs != null ? dispatchedJobs : new Map<Id, Id>();
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Entry points (see scripts/run-arc-activator.apex)
    // ---------------------------------------------------------------------------------------------------------------

    /** Starts (or resumes) a run with the settings from SC_Arc_Activator_Setting__mdt. */
    public static Id start() {
        return start(null, null, null);
    }

    /**
     * Starts (or resumes) a run. Null parameters use the custom metadata settings; values are clamped.
     * Re-running after a stop resumes from the ledger.
     * @return the dispatcher batch job id
     */
    public static Id start(Integer phase1Chunk, Integer phase2Chunk, Integer maxWorkers) {
        if (isDispatcherLive()) {
            throw new ArcActivatorException('ARC Activator is already running. Check scripts/status.soql, or stop it ' +
                'with SC_ArcActivatorDispatcher.stop().');
        }
        if (!liveWorkerJobIds().isEmpty()) {
            throw new ArcActivatorException('Account workers from an earlier run are still active. Wait until they ' +
                'finish (scripts/status.soql), then run again: the new run resumes from the ledger.');
        }
        SC_ArcActivatorConfig config = SC_ArcActivatorConfig.load(phase1Chunk, phase2Chunk, maxWorkers);
        String runId = 'RUN-' + Datetime.now().formatGmt('yyyyMMdd-HHmmss') + '-' +
            String.valueOf(Crypto.getRandomInteger()).right(4).replace('-', '0');
        System.debug(LoggingLevel.INFO, 'ARC Activator: starting ' + runId + ' (' + config + ')');
        return Database.executeBatch(new SC_ArcActivatorDispatcher(config, runId, 1, null), 1);
    }

    /**
     * Stops the run: cancels the next dispatcher pass and the worker links that are queued but not running.
     * A link that is running finishes its transaction. Nothing is lost: re-run the script to resume.
     * @return number of jobs aborted
     */
    public static Integer stop() {
        Integer aborted = 0;
        for (CronTrigger ct : [
            SELECT Id
            FROM CronTrigger
            WHERE CronJobDetail.Name LIKE :JOB_NAME_PREFIX + '%'
                AND State IN :LIVE_CRON_STATES
                AND CreatedDate >= :ignoreJobsBefore
        ]) {
            System.abortJob(ct.Id);
            aborted++;
        }
        for (AsyncApexJob job : [
            SELECT Id
            FROM AsyncApexJob
            WHERE ApexClass.Name IN ('SC_ArcActivatorDispatcher', 'SC_ArcActivatorWorker')
                AND Status IN ('Holding', 'Queued', 'Preparing')
                AND CreatedDate >= :ignoreJobsBefore
        ]) {
            System.abortJob(job.Id);
            aborted++;
        }
        return aborted;
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Batch
    // ---------------------------------------------------------------------------------------------------------------

    public Iterable<Id> start(Database.BatchableContext context) {
        Set<Id> accountIds = new Set<Id>();
        for (Account a : [
            SELECT Id
            FROM Account
            WHERE Id IN (SELECT AccountId FROM Asset WHERE SC_Asset_Migration__c = TRUE)
        ]) {
            accountIds.add(a.Id);
        }
        for (Account a : [
            SELECT Id
            FROM Account
            WHERE Id IN (
                SELECT Account__c
                FROM SC_Arc_Activator_Ledger__c
                WHERE Status__c IN :SC_ArcActivatorWorker.OPEN_STATUSES
            )
        ]) {
            accountIds.add(a.Id);
        }
        return new List<Id>(accountIds);
    }

    public void execute(Database.BatchableContext context, List<Id> scope) {
        for (Id accountId : scope) {
            dispatch(accountId);
        }
    }

    public void finish(Database.BatchableContext context) {
        Boolean remaining = hasRemainingWork(runId);
        System.debug(LoggingLevel.INFO, 'ARC Activator ' + runId + ' pass ' + pass + ': dispatched ' +
            dispatchedThisPass + ', deferred ' + deferredThisPass + ', work remaining: ' + remaining);
        if (!remaining) {
            System.debug(LoggingLevel.INFO, 'ARC Activator ' + runId + ' finished: ' + runSummary(runId));
            return;
        }
        if (Test.isRunningTest() && !rescheduleInTests) {
            return;
        }
        // Keep only the jobs that can still be live; the rest are visible in the ledger.
        Set<Id> live = liveWorkerJobIds();
        Map<Id, Id> stillLive = new Map<Id, Id>();
        for (Id accountId : dispatchedJobs.keySet()) {
            if (live.contains(dispatchedJobs.get(accountId))) {
                stillLive.put(accountId, dispatchedJobs.get(accountId));
            }
        }
        System.scheduleBatch(
            new SC_ArcActivatorDispatcher(config, runId, pass + 1, stillLive),
            JOB_NAME_PREFIX + ' ' + runId + ' #' + (pass + 1),
            1,
            1
        );
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Dispatch one account
    // ---------------------------------------------------------------------------------------------------------------

    @TestVisible
    private void dispatch(Id accountId) {
        if (!accountHasWork(accountId, runId)) {
            return;
        }
        Set<Id> live = liveWorkerJobIds();
        if (accountIsBusy(accountId, live)) {
            return;
        }
        if (live.size() >= config.maxWorkers) {
            deferredThisPass++;
            return;
        }
        Id jobId = System.enqueueJob(new SC_ArcActivatorWorker(accountId, runId, config));
        dispatchedJobs.put(accountId, jobId);
        dispatchedThisPass++;
    }

    private Boolean accountIsBusy(Id accountId, Set<Id> liveJobs) {
        if (liveJobs.isEmpty()) {
            return false;
        }
        Id known = dispatchedJobs.get(accountId);
        if (known != null && liveJobs.contains(known)) {
            return true;
        }
        List<String> liveIds = new List<String>();
        for (Id jobId : liveJobs) {
            liveIds.add(String.valueOf(jobId));
        }
        return [
                SELECT COUNT()
                FROM SC_Arc_Activator_Ledger__c
                WHERE Account__c = :accountId
                    AND Status__c IN :SC_ArcActivatorWorker.OPEN_STATUSES
                    AND Job_Id__c IN :liveIds
                LIMIT 1
            ] > 0;
    }

    /** Open ledger rows, or flagged assets not yet seeded in this run. */
    @TestVisible
    private static Boolean accountHasWork(Id accountId, String runId) {
        Boolean openRows = [
                SELECT COUNT()
                FROM SC_Arc_Activator_Ledger__c
                WHERE Account__c = :accountId AND Status__c IN :SC_ArcActivatorWorker.OPEN_STATUSES
                LIMIT 1
            ] > 0;
        if (openRows) {
            return true;
        }
        return [
                SELECT COUNT()
                FROM Asset
                WHERE AccountId = :accountId
                    AND SC_Asset_Migration__c = TRUE
                    AND Id NOT IN (SELECT Asset__c FROM SC_Arc_Activator_Ledger__c WHERE Run_Id__c = :runId)
                LIMIT 1
            ] > 0;
    }

    @TestVisible
    private static Boolean hasRemainingWork(String runId) {
        Boolean openRows = [
                SELECT COUNT()
                FROM SC_Arc_Activator_Ledger__c
                WHERE Status__c IN :SC_ArcActivatorWorker.OPEN_STATUSES
                LIMIT 1
            ] > 0;
        if (openRows) {
            return true;
        }
        return [
                SELECT COUNT()
                FROM Asset
                WHERE SC_Asset_Migration__c = TRUE
                    AND AccountId != NULL
                    AND Id NOT IN (SELECT Asset__c FROM SC_Arc_Activator_Ledger__c WHERE Run_Id__c = :runId)
                LIMIT 1
            ] > 0;
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Job checks
    // ---------------------------------------------------------------------------------------------------------------

    @TestVisible
    private static Set<Id> liveWorkerJobIds() {
        return new Map<Id, AsyncApexJob>(
                [
                    SELECT Id
                    FROM AsyncApexJob
                    WHERE ApexClass.Name = 'SC_ArcActivatorWorker'
                        AND JobType = 'Queueable'
                        AND Status IN :LIVE_JOB_STATUSES
                        AND CreatedDate >= :ignoreJobsBefore
                ]
            )
            .keySet();
    }

    @TestVisible
    private static Boolean isDispatcherLive() {
        Boolean batchLive = [
                SELECT COUNT()
                FROM AsyncApexJob
                WHERE ApexClass.Name = 'SC_ArcActivatorDispatcher'
                    AND JobType = 'BatchApex'
                    AND Status IN :LIVE_JOB_STATUSES
                    AND CreatedDate >= :ignoreJobsBefore
                LIMIT 1
            ] > 0;
        if (batchLive) {
            return true;
        }
        return [
                SELECT COUNT()
                FROM CronTrigger
                WHERE CronJobDetail.Name LIKE :JOB_NAME_PREFIX + '%'
                    AND State IN :LIVE_CRON_STATES
                    AND CreatedDate >= :ignoreJobsBefore
                LIMIT 1
            ] > 0;
    }

    private static Map<String, Integer> runSummary(String runId) {
        Map<String, Integer> counts = new Map<String, Integer>();
        for (AggregateResult ar : [
            SELECT Status__c status, COUNT(Id) n
            FROM SC_Arc_Activator_Ledger__c
            WHERE Run_Id__c = :runId
            GROUP BY Status__c
        ]) {
            counts.put((String) ar.get('status'), (Integer) ar.get('n'));
        }
        return counts;
    }
}
