#!/bin/zsh
# Runs dg_test.py on every quote in a list ("<quoteId> <lines>" per line), one at a time, a log per quote.
# Usage: run_dg.sh <quote list> <log folder>
HERE=${0:A:h}; PY=${PY:-python3}; mkdir -p "$2"
while read -r id n; do
  [[ -z $id ]] && continue
  echo "=== $n $id $(date '+%H:%M:%S')"
  OUT="$2" $PY "$HERE/dg_test.py" "$id" "$n" > "$2/dg_$n.log" 2>&1; tail -4 "$2/dg_$n.log"
  sleep 20
done < "$1"
echo ALL DONE
