#!/usr/bin/env bash
# Keep Location on Configure: makes SC_Product_Configurator the default product configurator flow
# (creates or updates its Product Configuration Flow record). Run after deploying force-app.
# Usage: scripts/set-default-configurator.sh <org alias>
set -euo pipefail
ORG="${1:?Usage: scripts/set-default-configurator.sh <org alias>}"

EXISTING=$(sf data query -o "$ORG" --json \
  -q "SELECT Id FROM ProductConfigurationFlow WHERE FlowIdentifier = 'SC_Product_Configurator' LIMIT 1" \
  | python3 -c "import sys,json; r=json.load(sys.stdin)['result']['records']; print(r[0]['Id'] if r else '')")
OTHER_DEFAULTS=$(sf data query -o "$ORG" --json \
  -q "SELECT Id FROM ProductConfigurationFlow WHERE IsDefault = true AND FlowIdentifier != 'SC_Product_Configurator'" \
  | python3 -c "import sys,json; print(' '.join(r['Id'] for r in json.load(sys.stdin)['result']['records']))")
if [ -n "$OTHER_DEFAULTS" ]; then
  echo "Another default configurator flow is set ($OTHER_DEFAULTS). Add the SC Location Sync component to that flow"
  echo "instead (see README), or clear its Default flag first. Nothing changed."
  exit 1
fi
if [ -n "$EXISTING" ]; then
  sf data update record -o "$ORG" -s ProductConfigurationFlow -i "$EXISTING" -v "Status=Active IsDefault=true"
else
  sf data create record -o "$ORG" -s ProductConfigurationFlow \
    -v "FlowIdentifier=SC_Product_Configurator Status=Active IsDefault=true"
fi
