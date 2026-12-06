#!/bin/bash
set -euo pipefail
cd @@OUT@@
# release031 lesson: tools-build waits on the build lock without priority; claim it first (stage.py accepts a marker naming us).
pb=@@STATUS@@/priority-build
T=@@PRIO@@
# kitfix3: the release hold keeps us head from the freeze through stage + distribution (stage.py's hand-on is kept).
# (Re-)take it now (a resume after a STOP), and end it on every exit path: `unhold` hands on (or leaves next:) and is
# idempotent. A dead unit's hold goes stale after the TTL; the lead can `leave @@AGENT@@ --force`.
python3 $T hold @@AGENT@@ >> pipeline.log 2>&1 || true
trap 'rc=$?; python3 $T unhold @@AGENT@@ --reason "stage step ended (rc $rc)" >> pipeline.log 2>&1 || true' EXIT
trap 'exit 143' INT TERM HUP
bash diskwait.sh "public build (stage)"
python3 prio-join.py >> pipeline.log 2>&1   # release088: rejoin first in next: only now, when the stage is ready to compile
# release088 (priotool rule): wait to be head; join (head if absent) with the shared tool, never by hand.
until python3 $T is-head @@AGENT@@ >/dev/null; do python3 $T join @@AGENT@@ --front >/dev/null; sleep 30; done
python3 tools-build.py < /dev/null > tools-build.log 2>&1
scp ctxmenu-smoke.py ctxmain-smoke.py feedback-smoke.py fedcm-smoke.py mcpprompt-smoke.py timeline.py buildmac:arcfork/work/@@AGENT@@-tools/
ssh buildmac 'ls -l ~/arcfork/work/@@AGENT@@-tools/*-smoke.py ~/arcfork/work/@@AGENT@@-tools/timeline.py' >> tools-build.log
bash pipeline-stage.sh < /dev/null
echo "$(date -u +%FT%TZ) stage+distribution done" >> pipeline.log
python3 $T unhold @@AGENT@@ --reason "stage + distribution done" >> pipeline.log 2>&1 || true
