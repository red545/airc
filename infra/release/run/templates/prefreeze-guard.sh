#!/bin/bash
# release088: before the freeze, priority-build reaching release088 is handed on at once (nothing to build yet),
# keeping release088 FIRST in next:. Stops once the freeze has happened (status/release-staging is ours).
# priouse (28 Nov): all marker reads and writes via tools/priority-build.py (no hand edits, no greps for our own name).
s=@@STATUS@@; out=@@OUT@@
T=@@PRIO@@
while :; do
  grep -q '^@@AGENT@@ ' $s/release-staging 2>/dev/null && exit 0
  if python3 $T is-head @@AGENT@@ >/dev/null; then
    # hands on to the first of next: and puts release088 first again; removes the marker when next: is empty
    echo "$(date -u +%FT%TZ) prefreeze: $(python3 $T handon @@AGENT@@ --rejoin --front --reason 'not frozen yet, nothing to build' 2>&1)" >> $out/pipeline.log
  elif [[ -e $s/priority-build ]] && [[ $(python3 $T status --json | python3 -c 'import json,sys; q=json.load(sys.stdin)["queue"]; print(q[0] if q else "")') != @@AGENT@@ ]]; then
    python3 $out/prio-join.py >> $out/pipeline.log 2>&1   # join --front (moves release088 to the front of next:)
  fi
  sleep 20
done
