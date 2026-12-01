#!/bin/bash
set -euo pipefail
cd @@OUT@@
bash publish.sh < /dev/null
bash queue-public-proof.sh < /dev/null
