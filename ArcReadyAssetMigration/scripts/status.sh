#!/usr/bin/env bash
# ARC Activator status: ledger by run/status/step, live jobs, open rows with errors.
# Usage: scripts/status.sh <org-alias>
set -euo pipefail
ORG="${1:?usage: scripts/status.sh <org-alias>}"
cd "$(dirname "$0")/.."
echo "== Ledger"
sf data query -o "$ORG" -f scripts/status.soql
echo "== Live ARC Activator jobs"
sf data query -o "$ORG" -q "SELECT ApexClass.Name, JobType, Status, COUNT(Id) jobs FROM AsyncApexJob WHERE ApexClass.Name IN ('SC_ArcActivatorDispatcher','SC_ArcActivatorWorker') AND Status IN ('Holding','Queued','Preparing','Processing') GROUP BY ApexClass.Name, JobType, Status"
echo "== Next dispatcher pass"
sf data query -o "$ORG" -q "SELECT CronJobDetail.Name, State, NextFireTime FROM CronTrigger WHERE CronJobDetail.Name LIKE 'SC ARC Activator Dispatcher%' AND State IN ('WAITING','ACQUIRED','EXECUTING')"
echo "== Failed or retried rows (latest 20)"
sf data query -o "$ORG" -q "SELECT Name, Account__r.Name, Asset__r.Name, Status__c, Step__c, Attempts__c, Error__c FROM SC_Arc_Activator_Ledger__c WHERE Status__c = 'Failed' OR Attempts__c > 0 ORDER BY LastModifiedDate DESC LIMIT 20"
echo "== DRO fulfillment plans of the submitted orders (latest 20)"
# FulfillmentPlan.SourceIdentifier holds the order id; DRO creates the plan a few seconds after the submit.
ORDER_IDS=$(sf data query -o "$ORG" --json -q "SELECT Order__c FROM SC_Arc_Activator_Ledger__c WHERE Status__c = 'Completed' AND Order__c != null ORDER BY Completed_At__c DESC LIMIT 20" |
    python3 -c "import json,sys; print(','.join(\"'%s'\" % r['Order__c'] for r in json.load(sys.stdin)['result']['records']))")
if [ -n "$ORDER_IDS" ]; then
    sf data query -o "$ORG" -q "SELECT Name, State, SourceIdentifier, Id FROM FulfillmentPlan WHERE SourceIdentifier IN ($ORDER_IDS) ORDER BY Name"
    echo "Open a plan: sf org open -o $ORG -p /lightning/r/FulfillmentPlan/<Id>/view"
else
    echo "(none yet)"
fi
