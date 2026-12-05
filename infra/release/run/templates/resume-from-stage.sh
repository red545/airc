#!/bin/bash
# release088: after-gate resumed at the stage after the gate count ruled under the lead 05:34Z ruling (agentpane2-real 222 = all but the allowed line).
# kitfix2 (release090): a red gate resumes only with a matching gate-ruling.txt, and this writes the structured
# "<time> gate RULED (…)" line the chain's red scan starts after (release090 had to insert it by hand).
set -uo pipefail
cd @@OUT@@
K=@@OUT@@/kit/kitlib.py
if [[ $(cat gate-smokes.exit 2>/dev/null) != 0 ]]; then
  python3 $K gate-ruled pipeline.log gate-ruling.txt || { echo "resume-from-stage: gate smokes red and gate-ruling.txt missing or not matching the gate reds; not resuming" >&2; exit 1; }
  python3 $K mark pipeline.log gate-ruled "gate-ruling.txt: $(sed -n 2p gate-ruling.txt | cut -c1-200); resumed at the stage" > /dev/null || exit 1
fi
bash run-stage.sh < /dev/null || { echo "$(date -u +%FT%TZ) stage STOP" >> pipeline.log; exit 1; }
bash ui-checks.sh < /dev/null
