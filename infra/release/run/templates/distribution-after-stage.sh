#!/bin/bash
set -euo pipefail
cd @@OUT@@
while [[ ! -f stage.exit ]]; do sleep 5; done
[[ $(cat stage.exit) == 0 ]]
python3 @@PRIO@@ hold @@AGENT@@ >> pipeline.log 2>&1 || true   # kitfix3: renew the release hold for distribution
python3 distribution.py < /dev/null > distribution-driver.log 2>&1
