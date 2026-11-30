#!/bin/bash
# 26 Nov 2026 re-test, one quote: earlier harness steps + new timeline steps for the three calculation actions.
cd "$(dirname "$0")"; Q=$1; N=$2; OUT=${3:-../logs/run_$N}; mkdir -p $OUT; export PY=../.venv/bin/python
tl() {  # timeline step + system records written + wait for idle
  echo "=== timeline $1"; $PY wait_idle.py $Q
  out=$($PY ld_timeline.py $Q $N $1 $OUT 2>&1); echo "$out" | grep -E '^(BEFORE|SETUP|EV|END|Traceback|playwright)'
  T0=$(echo "$out" | grep '^T0 ' | awk '{print $2}'); $PY wait_idle.py $Q; $PY sysq.py $Q $T0 $(TZ=Asia/Dubai date +%H:%M:%S) 2>&1 | grep SYS; }
echo "##### $N lines $Q  $(TZ=Asia/Dubai date)"
CAP=900 EDIT_CAP=300 ./run_quote.sh $Q $N load
tl reprice
CAP=900 ./run_quote.sh $Q $N sync
tl line1
CAP=900 ./run_quote.sh $Q $N pdf clone
tl editall
CAP=900 ./run_quote.sh $Q $N order
echo "##### ALL DONE $(TZ=Asia/Dubai date)"
