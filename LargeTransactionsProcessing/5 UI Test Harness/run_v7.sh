#!/bin/bash
# Edit then Create Order only (the Pass 2 re-run after re-sync v7) on every quote in quotes.txt, one log per quote.
cd "$(dirname "$0")"; mkdir -p logs
while read Q N; do
  CAP=900 EDIT_CAP=300 ./run_quote.sh $Q $N edit order > logs/v7_$N.log 2>&1
  echo "$(TZ=Asia/Dubai date +%H:%M) done $N: $(grep -E 'Order created|couldn' logs/v7_$N.log | head -1 | cut -c1-90)"
done < quotes.txt
echo ALL QUOTES DONE
