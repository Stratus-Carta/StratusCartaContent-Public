#!/bin/bash
# 27 Nov: is the quote locked while Opp sync / Create Order finish in the background? (15,000 lines, Large Deals on)
cd "$(dirname "$0")"; Q=0Q0a30057eXXarACAT; N=15000; OUT=../logs/lock_27nov; mkdir -p $OUT; PY=../.venv/bin/python
for a in sync order; do
  echo "=== timeline $a $(TZ=Asia/Dubai date +%H:%M:%S)"; $PY wait_idle.py $Q
  out=$($PY ld_timeline.py $Q $N $a $OUT 2>&1); echo "$out" | grep -E '^(BEFORE|SETUP|EV|END|Traceback|playwright|  File|[A-Za-z]+Error)'
  T0=$(echo "$out" | grep '^T0 ' | awk '{print $2}'); $PY wait_idle.py $Q; $PY sysq.py $Q $T0 $(TZ=Asia/Dubai date +%H:%M:%S) 2>&1 | grep SYS
done
echo "##### ALL DONE $(TZ=Asia/Dubai date)"
