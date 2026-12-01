#!/bin/bash
# flows.sh on|off : activate (Request_Lock v3, Clean_Sync v2) or deactivate the two re-sync flows via the Tooling API
set -e
for pair in 300a300CjsufHcSAEU:3 300a300CjgZvdPwAEJ:2; do
  id=${pair%%:*}; n=0; [ "$1" = on ] && n=${pair##*:}
  sf api request rest -o CommsCloudOrg -X PATCH "/services/data/v62.0/tooling/sobjects/FlowDefinition/$id" --body "{\"Metadata\":{\"activeVersionNumber\":$n}}" >/dev/null
done
sf data query -o CommsCloudOrg --use-tooling-api -q "SELECT DeveloperName, ActiveVersion.VersionNumber FROM FlowDefinition WHERE DeveloperName LIKE 'Quote_Resync%'" --json 2>/dev/null | python3 -c "import json,sys; print('FLOWS', [(r['DeveloperName'], (r['ActiveVersion'] or {}).get('VersionNumber')) for r in json.load(sys.stdin)['result']['records']])"
