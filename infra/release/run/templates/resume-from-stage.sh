#!/bin/bash
# release088: after-gate resumed at the stage after the gate count ruled under the lead 05:34Z ruling (agentpane2-real 222 = all but the allowed line).
# kitfix2 (release090): a red gate resumes only with a matching gate-ruling.txt, and this writes the structured
# "<time> gate RULED (…)" line the chain's red scan starts after (release090 had to insert it by hand).
[[ -f @@OUT@@/fetch-path.sh ]] && source @@OUT@@/fetch-path.sh   # release107: chunked build Mac downloads (opt-in)
set -uo pipefail
cd @@OUT@@
K=@@OUT@@/kit/kitlib.py
if [[ $(cat gate-smokes.exit 2>/dev/null) != 0 ]]; then
  python3 $K gate-ruled pipeline.log gate-ruling.txt || { echo "resume-from-stage: gate smokes red and gate-ruling.txt missing or not matching the gate reds; not resuming" >&2; exit 1; }
  python3 $K mark pipeline.log gate-ruled "gate-ruling.txt: $(sed -n 2p gate-ruling.txt | cut -c1-200); resumed at the stage" > /dev/null || exit 1
fi
# kitfix5: the after-gate hooks run here too (release095 ran them by hand): hooks already at rc 0 are kept, the rest run
# now under the release hold; a red hook stops before the stage. run-stage.sh then takes the hold again and ends it.
python3 @@PRIO@@ hold @@AGENT@@ >> pipeline.log 2>&1 || true
bash after-gate-hooks.sh --resume < /dev/null || { python3 @@PRIO@@ unhold @@AGENT@@ --reason "resume: after-gate hook red" >> pipeline.log 2>&1 || true; exit 1; }
bash run-stage.sh < /dev/null || { echo "$(date -u +%FT%TZ) stage STOP" >> pipeline.log; exit 1; }
bash ui-checks.sh < /dev/null; rc=$?
# kitfix5b (release105/106 ran chain-after-resume.sh by hand): the chain stopped when the after-gate did; start it again
# once the UI checks are done, unless it already runs (it waits for this script when this runs as unit @@AGENT@@-resume).
if [[ $rc == 0 && @@DRY@@ != 1 ]] && grep -qE '^[0-9T:.-]+Z ui checks done$' pipeline.log && ! systemctl --user is-active -q @@AGENT@@-chain; then
  systemd-run --user --unit=@@AGENT@@-chain --collect /bin/bash @@OUT@@/release-chain.sh >> pipeline.log 2>&1 \
    && python3 $K mark pipeline.log note "resume-from-stage: chain unit @@AGENT@@-chain started" > /dev/null
fi
exit $rc
