#!/bin/bash
# Pass 2: runs all 8 tests on every quote in quotes.txt (smallest first), one log per quote.
cd "$(dirname "$0")"; mkdir -p logs
while read Q N; do
  CAP=900 EDIT_CAP=300 ./run_quote.sh $Q $N > logs/run_$N.log 2>&1
  echo "$(TZ=Asia/Dubai date +%H:%M) done $N"
done < quotes.txt
echo ALL QUOTES DONE
