#!/bin/bash
# 30 Nov: do the custom re-sync flows add delay? Flows off, then on; 1,000 and 15,000 lines; Qty +1 Save and Reprice All.
cd "$(dirname "$0")"; OUT=../logs/flows_30nov; mkdir -p $OUT; PY=../.venv/bin/python
for state in off on; do
  for Q in 0Q0a3004eV3ML16CQG:1000 0Q0a30057eXXarACAT:15000; do
    q=${Q%%:*}; n=${Q##*:}; $PY wait_idle.py $q
    if [ "$Q" = 0Q0a3004eV3ML16CQG:1000 ]; then echo "=== flows $state $(TZ=Asia/Dubai date +%H:%M:%S)"; bash flows.sh $state; fi
    for a in line1 reprice; do
      echo "=== flows $state | $n lines | $a | $(TZ=Asia/Dubai date +%H:%M:%S)"; $PY wait_idle.py $q
      out=$($PY ld_timeline.py $q $n $a $OUT/${state}_${n} 2>&1); echo "$out" | grep -E '^(BEFORE|SETUP|EV|END|Traceback|playwright|  File|[A-Za-z]+Error)'
      T0=$(echo "$out" | grep '^T0 ' | awk '{print $2}'); $PY wait_idle.py $q; $PY sysq.py $q $T0 $(TZ=Asia/Dubai date +%H:%M:%S) 2>&1 | grep SYS
    done
  done
done
bash flows.sh on
echo "##### ALL DONE $(TZ=Asia/Dubai date)"
