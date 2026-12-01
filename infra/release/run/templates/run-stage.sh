#!/bin/bash
set -euo pipefail
cd @@OUT@@
# release031 lesson: tools-build waits on the build lock without priority; claim it first (stage.py accepts a marker naming us).
pb=@@STATUS@@/priority-build
T=@@PRIO@@
# priouse (28 Nov): whatever stops this script (failure, systemctl stop), never leave release088 head or queued:
# `leave` hands on if we are head and is a no-op once stage.py has handed on.
trap 'python3 $T leave @@AGENT@@ --reason "stage step ended" >> pipeline.log 2>&1 || true' EXIT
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
