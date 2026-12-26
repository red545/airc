#!/bin/bash
# kit (fastgate2): after the counted fast gate's GO: smokes.py gate tier (core + changed paths, 15 min budget, bespoke
# groups via groups.tsv), this release's after-gate hooks (hooks/after-gate/*.sh, e.g. a brief's extra verdict over the
# gate smokes' evidence; each writes hook-<name>.exit and the chain requires 0), then stage + notarize + distribution,
# then the release-tier signed checks (ui-checks.sh). Any red stops here.
[[ -f @@OUT@@/fetch-path.sh ]] && source @@OUT@@/fetch-path.sh   # release107: chunked build Mac downloads (opt-in)
set -uo pipefail
out=@@OUT@@; cd $out
W=@@TREE@@
log(){ echo "$(date -u +%FT%TZ) $*" >> $out/pipeline.log; }
# kitfix3: a STOP before the stage ends the release hold; run-stage.sh ends it on success (after stage + distribution).
trap 'rc=$?; [[ $rc == 0 ]] || python3 @@PRIO@@ unhold @@AGENT@@ --reason "after-gate STOP (rc $rc)" >> $out/pipeline.log 2>&1 || true' EXIT
while systemctl --user is-active -q @@AGENT@@-gate; do sleep 20; done
grep -qE '^[0-9T:.-]+Z release001 GO$' pipeline.log ||   # release102: whole line; 'no release001 GO, stop' matched once
   { log "after-gate: no release001 GO, stop"; exit 1; }
ALLOW=(); [[ -f $out/allows.txt ]] && while IFS= read -r l; do [[ -z $l || $l == \#* ]] || ALLOW+=(--allow "$l"); done < $out/allows.txt
python3 @@PRIO@@ hold @@AGENT@@ >> $out/pipeline.log 2>&1 || true   # kitfix3: renew the release hold
log "gate smokes start ($(python3 -c "import json;print(len(json.load(open('$out/plan.json'))['gate']))") launches)"
python3 $W/infra/release/smokes.py run --plan $out/plan.json --tier gate --work @@AGENT@@ --out $out/gate-smokes \
  --during-staging --groups $out/groups.tsv "${ALLOW[@]}" < /dev/null >> $out/gate-smokes.driver.log 2>&1
r=$?; echo $r > $out/gate-smokes.exit
log "gate smokes rc $r: $(tail -1 $out/gate-smokes/smokes.log)"
[[ $r == 75 ]] && { log "gate smokes paused, uncounted"; exit 75; }
[[ $r == 0 ]] || { log "gate smokes RED: stop (rule or rerun, then resume-from-stage.sh)"; exit 1; }
bash $out/after-gate-hooks.sh < /dev/null || exit 1   # kitfix5: shared with resume-from-stage.sh
bash $out/run-stage.sh < /dev/null || { log "stage STOP"; exit 1; }
bash $out/ui-checks.sh < /dev/null
