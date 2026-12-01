#!/bin/bash
set -euo pipefail
out=@@OUT@@
# release088 (release034 lesson, 00:09Z: rc 75 "less than 15 GiB free" after the lock wait): retry on 75, diskwait each time.
for attempt in $(seq 1 24); do
bash "$out/diskwait.sh" "test build"   # posts in queue.md once if buildmac is below the floor
# priouse (28 Nov): build.sh runs itself under tools/agent-build.sh (join --front, wait, lock, build, hand on via trap).
# release088 (lead brief 28 Nov: keep priority-build head through test build -> stage; release079 lost 34 min): the helper
# hands on in its trap (no keep option), so rejoin first in next: at once. At most the one build handed to runs during
# the gate; then the head comes back to us and stays until stage.py hands on.
rc=0; bash "$out/build.sh" > "$out/test-build.log" 2>&1 || rc=$?
echo "$rc" > "$out/test-build.exit"
[[ $rc == 75 ]] || break
echo "$(date -u +%FT%TZ) test build refused (75: $(grep -m1 -E 'refused|free' "$out/test-build.log" | cut -c1-80)); retry $attempt in 2 min" >> "$out/pipeline.log"; cp "$out/test-build.log" "$out/test-build.75-$attempt.log"; sleep 120
done
[[ $rc == 0 ]] && python3 @@PRIO@@ join @@AGENT@@ --front --note "@@AGENT@@ @@VERSION@@: stage next (after the gate)" >> "$out/pipeline.log" 2>&1 || true
echo "$(date -u +%FT%TZ) test build rc=$rc; $(grep 'agent-build @@AGENT@@: hand on' "$out/test-build.log" | tail -1)" >> "$out/pipeline.log"
exit "$rc"
