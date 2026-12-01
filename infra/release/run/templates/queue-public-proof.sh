#!/bin/bash
set -euo pipefail
cd @@OUT@@
while [[ ! -f upload.exit ]]; do sleep 5; done
[[ $(cat upload.exit) == 0 ]]
date -u +%FT%TZ > feeds-live-at.txt
sleep 45
sleep 75   # release088 (release061 lesson): appcast CDN lag ~65 s after the pointer write
python3 verify-public.py "$(cat stage.txt)" > public-proof.log 2>&1
