#!/bin/bash
# Runs Pass 1/2 tests on one quote, retrying any step hit by a network drop.
# Usage: run_quote.sh <quoteId> <lines> [steps...]   steps: load calc sync calcsync pdf clone edit order (default all)
cd "$(dirname "$0")"; Q=$1; N=$2; shift 2; STEPS=${*:-load calc sync calcsync pdf clone edit order}; PY=${PY:-.venv/bin/python}
online() { until [ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 ${SF_DOMAIN:-https://stratuscarta18.my.salesforce.com/})" = 200 ]; do sleep 15; done; }
sysq() { online; $PY wait_idle.py $Q; online; $PY sysq.py $Q $1 $(TZ=Asia/Dubai date +%H:%M:%S) 2>&1 | grep SYS; }
attempt() {  # runs "$@" up to 3 times while the failure is a network error; prints output
  for i in 1 2 3; do online; out=$("$@" 2>&1); echo "$out" | grep -q -E 'net::ERR_|fetch failed' || break; echo "(network error, retry $i)" >&2; sleep 30; done; }
echo "##### $N lines $Q"
for s in $STEPS; do
  case $s in
    load|calc|sync|calcsync) attempt $PY run_tests.py $Q $N $s; echo "$out" | grep -E '^(===|UI|SYS|MSG|WAIT)';;
    pdf|clone|edit) attempt $PY ${s}_test.py $Q $N; echo "=== ${s}_test.py"; echo "$out" | grep -E '^(UI|MSG|Traceback|playwright)' | grep -v 'Dialog buttons'
      sysq $(echo "$out" | grep -E '^T[01] ' | awk '{print $2}');;
    order) attempt $PY order_test.py $Q; echo "=== order_test.py"; echo "$out" | grep -E '^(UI|MSG|Traceback|playwright)'
      sysq $(echo "$out" | grep -E '^UI\|Clicked Next' | cut -d'|' -f3 | cut -c1-8);;
  esac
done
echo "##### DONE $N"
