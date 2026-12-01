#!/bin/bash
set -euo pipefail
cd @@OUT@@
[[ $(cat gate.exit) == 0 ]]
mkdir -p test-build-symbols test-build-binaries gate-complete
rsync -az buildmac:arcfork/work/@@AGENT@@/build/dSYMs/ test-build-symbols/
scp buildmac:arcfork/work/@@AGENT@@/build/Airc.app/Contents/MacOS/Airc test-build-binaries/Airc-WebKit
scp buildmac:arcfork/work/@@AGENT@@/build/Airc-Chromium.app/Contents/MacOS/Airc test-build-binaries/Airc-Chromium
for attempt in fast-gate-release001; do
  rsync -az "buildmac:arcfork/work/@@AGENT@@/build/$attempt/" "gate-complete/$attempt/"
done
ssh buildmac 'python3 -' <<'PY'
from pathlib import Path
import subprocess
prefix=str(Path.home()/'arcfork/work/@@AGENT@@')+'/'
rows=subprocess.check_output(['ps','-axo','pid=,comm='],text=True).splitlines()
assert not [r for r in rows if len(p:=r.strip().split(None,1))==2 and p[1].startswith(prefix)], 'Test process still running'
PY
rsync -az buildmac:arcfork/work/@@AGENT@@/build/alert-watch-release001/ @@OUT@@/alert-watch-release001/
# release088 (fastgate2): keep work/release088 (test build apps + scripts): the tail runs on it after LIVE; tail-unit.sh deletes it.
printf 'PASS preserved gate evidence and matching symbols; test folder kept for the tail\n'
