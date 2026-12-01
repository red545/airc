#!/bin/bash
set -euo pipefail
cd @@OUT@@
bash stage-after-gate.sh < /dev/null
bash distribution-after-stage.sh < /dev/null
