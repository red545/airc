#!/bin/bash
# kit: freeze-run.sh [extra notes items...]: notes, freeze, then the gate + after-gate + chain units.
# In a dry folder (or with KIT_DRY=1) it stops after the freeze: no units start.
[[ -f @@OUT@@/fetch-path.sh ]] && source @@OUT@@/fetch-path.sh   # release107: chunked build Mac downloads (opt-in)
set -euo pipefail
out=@@OUT@@; cd $out
[[ -f $out/extras.env ]] && { set -a; source $out/extras.env; set +a; }
bash $out/freeze.sh "$@"
if [[ @@DRY@@ == 1 || ${KIT_DRY:-0} == 1 ]]; then echo "DRY: freeze done; gate/after-gate/chain units not started"; exit 0; fi
systemctl --user stop @@AGENT@@-prefreeze 2>/dev/null || true
python3 $out/prio-join.py >> $out/pipeline.log 2>&1
systemd-run --user --unit=@@AGENT@@-gate --collect /bin/bash $out/start-gate.sh
sleep 5
systemd-run --user --unit=@@AGENT@@-after-gate --collect /bin/bash $out/pipeline-after-gate.sh
sleep 5
# release077 lesson + lead 27 Nov: the publish/post-LIVE chain as its own unit from the start (it waits for gate + after-gate).
systemd-run --user --unit=@@AGENT@@-chain --collect /bin/bash $out/release-chain.sh
systemctl --user is-active @@AGENT@@-gate @@AGENT@@-after-gate @@AGENT@@-chain
