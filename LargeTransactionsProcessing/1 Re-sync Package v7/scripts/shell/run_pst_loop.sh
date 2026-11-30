#!/bin/bash
# Runs create_large_quote_test_data_pst.apex over and over until all quote lines are loaded.
# Stops by itself on ALL DONE, on a failed batch, or if a run errors. Press Ctrl+C to stop early.

ORG="${SF_ORG:-CommsCloudOrg}"                              # org alias (see: sf org list), or set SF_ORG
SCRIPT="scripts/apex/create_large_quote_test_data_pst.apex"  # path from the project root
MAX_RUNS=150                                               # FORCE pricing waits for each batch to price, so allow plenty
PAUSE=20                                                   # seconds between runs

for i in $(seq 1 $MAX_RUNS); do
  out=$(sf apex run --file "$SCRIPT" --target-org "$ORG" 2>&1)
  hits=$(echo "$out" | grep '###')
  if [ -z "$hits" ]; then
    echo "Run $i errored before the script could log anything:"
    echo "$out" | tail -15
    exit 1
  fi
  echo "$(date +%H:%M:%S) Run $i: $(echo "$hits" | tail -1 | sed 's/.*### //')"
  if echo "$hits" | grep -q "ALL DONE"; then echo "Finished."; exit 0; fi
  if echo "$hits" | grep -q "FAILED"; then echo "Stopped on a failed batch. Full status:"; echo "$hits" | sed 's/.*### /  /'; exit 1; fi
  sleep $PAUSE
done
echo "Reached $MAX_RUNS runs without finishing. Run this file again to continue."
