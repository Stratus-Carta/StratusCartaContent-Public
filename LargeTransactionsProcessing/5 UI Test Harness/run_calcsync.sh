#!/bin/bash
# Calc + sync (Naz's method) on every quote in quotes.txt: first line Quantity +1, Save, until "was synced to its Opportunity".
# One log per quote in logs/calcsync_<lines>.log, with UI times and the system records written.
cd "$(dirname "$0")"; mkdir -p logs; PY=${PY:-.venv/bin/python}
while read Q N; do
  {
    echo "##### $N lines $Q"
    $PY wait_idle.py $Q
    out=$($PY calcsync_test.py $Q $N 2>&1); echo "=== calcsync_test.py"; echo "$out" | grep -E '^(UI|MSG|Traceback|playwright)'
    T0=$(echo "$out" | grep -E '^T0 ' | awk '{print $2}')
    $PY wait_idle.py $Q; $PY sysq.py $Q $T0 $(TZ=Asia/Dubai date +%H:%M:%S) 2>&1 | grep SYS
    echo "##### DONE $N"
  } > logs/calcsync_$N.log 2>&1
  echo "$(TZ=Asia/Dubai date +%H:%M) done $N: $(grep -E 'Calculation done|Sync done' logs/calcsync_$N.log | cut -d'|' -f2,4 | tr '\n' ' ')"
done < quotes.txt
echo ALL QUOTES DONE
