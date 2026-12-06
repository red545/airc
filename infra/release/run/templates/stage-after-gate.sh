#!/bin/bash
set -euo pipefail
cd @@OUT@@
[[ $(cat gate.exit) == 0 ]]
# kit: the test build's framework UUID (engine-uuid.txt, from run-gate.py) is the one every later proof expects
# (engine_mode unchanged: the previous release's; new: filled into the rendered files by run-gate.py).
u=$(cat engine-uuid.txt); [[ $u == @@ENGINE_UUID@@ ]]
[[ -s test-cleanup.log ]] && grep -q "^PASS preserved" test-cleanup.log || bash cleanup-test-build.sh < /dev/null > test-cleanup.log 2>&1
python3 @@PRIO@@ hold @@AGENT@@ >> pipeline.log 2>&1 || true   # kitfix3: renew the release hold for the stage
python3 stage.py < /dev/null > stage-driver.log 2>&1
