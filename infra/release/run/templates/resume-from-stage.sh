#!/bin/bash
# release088: after-gate resumed at the stage after the gate count ruled under the lead 05:34Z ruling (agentpane2-real 222 = all but the allowed line).
set -uo pipefail
cd @@OUT@@
bash run-stage.sh < /dev/null || { echo "$(date -u +%FT%TZ) stage STOP" >> pipeline.log; exit 1; }
bash ui-checks.sh < /dev/null
