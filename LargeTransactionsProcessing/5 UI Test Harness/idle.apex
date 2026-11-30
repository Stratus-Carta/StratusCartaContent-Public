Id qid = '<QID>';
Quote q = [SELECT OpportunityId, CalculationStatus, Resync_In_Progress__c, Resync_Pending__c FROM Quote WHERE Id = :qid];
Set<Id> refs = new Set<Id>{ qid, q.OpportunityId };
Set<String> ended = new Set<String>{ 'Completed', 'Failed', 'Failure', 'Error', 'Canceled', 'Cancelled', 'Success', 'CompletedWithErrors' };
Integer running = 0; String kinds = '';
for (SObject j : Database.query('SELECT JobType, Status FROM AsyncOperationTracker WHERE ReferenceEntityId IN :refs AND CreatedDate = TODAY'))
    if (!ended.contains((String) j.get('Status'))) { running++; kinds += j.get('JobType') + ':' + j.get('Status') + ' '; }
Integer apexJobs = [SELECT COUNT() FROM AsyncApexJob WHERE Status IN ('Queued','Preparing','Processing','Holding') AND JobType IN ('BatchApex','Queueable')];
String cs = q.CalculationStatus == null ? '' : q.CalculationStatus;
Boolean calcBusy = cs.contains('Progress') || cs.contains('Pending') || cs.contains('Waiting') || cs.contains('Queued');
System.debug(LoggingLevel.ERROR, '###IDLE|' + (running == 0 && apexJobs == 0 && !calcBusy && q.Resync_In_Progress__c != true && q.Resync_Pending__c != true)
    + '|jobs=' + running + ' ' + kinds + '|apex=' + apexJobs + '|calc=' + cs + '|resync=' + q.Resync_In_Progress__c + '/' + q.Resync_Pending__c);
