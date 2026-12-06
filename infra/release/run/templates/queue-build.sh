#!/bin/bash
set -euo pipefail
out=@@OUT@@
# release088 (release034 lesson, 00:09Z: rc 75 "less than 15 GiB free" after the lock wait): retry on 75, diskwait each time.
for attempt in $(seq 1 24); do
bash "$out/diskwait.sh" "test build"   # posts in queue.md once if buildmac is below the floor
# priouse (28 Nov): build.sh runs itself under tools/agent-build.sh (join --front, wait, lock, build, hand on via trap).
# kitfix3: release-staging is ours, so the trap's hand-on keeps us head (release hold, tools/priority-build.py): no
# other build runs during the gate. The hold ends with run-stage.sh's unhold (after stage + distribution).
rc=0; bash "$out/build.sh" > "$out/test-build.log" 2>&1 || rc=$?
echo "$rc" > "$out/test-build.exit"
[[ $rc == 75 ]] || break
echo "$(date -u +%FT%TZ) test build refused (75: $(grep -m1 -E 'refused|free' "$out/test-build.log" | cut -c1-80)); retry $attempt in 2 min" >> "$out/pipeline.log"; cp "$out/test-build.log" "$out/test-build.75-$attempt.log"; sleep 120
done
[[ $rc == 0 ]] && python3 @@PRIO@@ hold @@AGENT@@ >> "$out/pipeline.log" 2>&1 || true   # renew: the gate is next
echo "$(date -u +%FT%TZ) test build rc=$rc; $(grep 'agent-build @@AGENT@@: hand on' "$out/test-build.log" | tail -1)" >> "$out/pipeline.log"
exit "$rc"
