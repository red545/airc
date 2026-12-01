#!/bin/bash
set -euo pipefail
cd @@OUT@@
python3 run-update-proof.py < /dev/null > update-driver.log 2>&1
