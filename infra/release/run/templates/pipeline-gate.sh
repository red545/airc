#!/bin/bash
set -euo pipefail
cd @@OUT@@
# kitfix3: a STOP ends the release hold (others may build while the lead rules); a resume re-takes it (run-stage.sh).
trap 'rc=$?; [[ $rc == 0 ]] || python3 @@PRIO@@ unhold @@AGENT@@ --reason "gate unit STOP (rc $rc)" >> pipeline.log 2>&1 || true' EXIT
bash queue-build.sh < /dev/null
echo "$(date -u +%FT%TZ) test build done" >> pipeline.log
# kit (release082/release086 rule): a NEW engine's fresh Chromium bundle has micprompt as its FIRST launch, without fake
# devices, before the fast gate (mic-first.sh; 0 macOS prompts). An unchanged engine skips it.
if [[ @@ENGINE_MODE@@ == new ]]; then
  bash mic-first.sh < /dev/null || { echo "$(date -u +%FT%TZ) mic-first STOP" >> pipeline.log; exit 1; }
fi
python3 run-gate.py dev001 < /dev/null > gate-dev001-driver.log 2>&1 || { echo "$(date -u +%FT%TZ) dev001 runner rc $?" >> pipeline.log; }
python3 gate-verdict.py gate-development/dev001 > gate-dev001-verdict.log 2>&1 || true
grep -q '"verdict": "GO"' gate-development/dev001/verdict.json || { echo "$(date -u +%FT%TZ) dev001 STOP" >> pipeline.log; exit 1; }
echo "$(date -u +%FT%TZ) dev001 GO" >> pipeline.log
python3 @@PRIO@@ hold @@AGENT@@ >> pipeline.log 2>&1 || true   # kitfix3: renew the release hold for the counted gate
python3 run-gate.py release001 --release < /dev/null > gate-driver.log 2>&1 || { echo "$(date -u +%FT%TZ) release001 runner rc $?" >> pipeline.log; }
python3 gate-verdict.py gate > gate-verdict.log 2>&1 || true
grep -q '"verdict": "GO"' gate/verdict.json || { echo "$(date -u +%FT%TZ) release001 STOP" >> pipeline.log; exit 1; }
echo "$(date -u +%FT%TZ) release001 GO" >> pipeline.log
