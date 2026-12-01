#!/bin/bash
set -euo pipefail
cd @@OUT@@
bash queue-build.sh < /dev/null
echo "$(date -u +%FT%TZ) test build done" >> pipeline.log
# release088: engine unchanged (@@ENGINE_UUID8@@, as 0.1.75): no mic-first step (that was 0.1.75's new-engine first launch).
python3 run-gate.py dev001 < /dev/null > gate-dev001-driver.log 2>&1 || { echo "$(date -u +%FT%TZ) dev001 runner rc $?" >> pipeline.log; }
python3 gate-verdict.py gate-development/dev001 > gate-dev001-verdict.log 2>&1 || true
grep -q '"verdict": "GO"' gate-development/dev001/verdict.json || { echo "$(date -u +%FT%TZ) dev001 STOP" >> pipeline.log; exit 1; }
echo "$(date -u +%FT%TZ) dev001 GO" >> pipeline.log
python3 run-gate.py release001 --release < /dev/null > gate-driver.log 2>&1 || { echo "$(date -u +%FT%TZ) release001 runner rc $?" >> pipeline.log; }
python3 gate-verdict.py gate > gate-verdict.log 2>&1 || true
grep -q '"verdict": "GO"' gate/verdict.json || { echo "$(date -u +%FT%TZ) release001 STOP" >> pipeline.log; exit 1; }
echo "$(date -u +%FT%TZ) release001 GO" >> pipeline.log
