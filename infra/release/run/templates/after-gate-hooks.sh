#!/bin/bash
# kitfix5: this release's after-gate hooks (hooks/after-gate/*.sh, in name order), shared by pipeline-after-gate.sh and
# resume-from-stage.sh (release095 had to run them by hand after a ruled gate red: resume skipped them). Each hook runs
# with stdin closed, writes hook-<name>.log and hook-<name>.exit, and logs "hook <name> rc N" in pipeline.log; the
# chain requires hook-<name>.exit = 0 for EVERY hook file. The first red stops (exit 1).
#   after-gate-hooks.sh            run every hook
#   after-gate-hooks.sh --resume   keep hooks whose hook-<name>.exit is already 0, run the rest (resume-from-stage.sh)
set -uo pipefail
out=@@OUT@@; cd $out
log(){ echo "$(date -u +%FT%TZ) $*" >> $out/pipeline.log; }
resume=0; [[ ${1:-} == --resume ]] && resume=1
for h in $out/hooks/after-gate/*.sh; do
  [[ -e $h ]] || continue
  n=$(basename $h .sh)
  if (( resume )) && [[ $(cat $out/hook-$n.exit 2>/dev/null) == 0 ]]; then
    log "hook $n rc 0 (kept: it passed before the resume)"; continue
  fi
  bash $h < /dev/null > $out/hook-$n.log 2>&1; r=$?; echo $r > $out/hook-$n.exit
  log "hook $n rc $r: $(tail -1 $out/hook-$n.log)"
  [[ $r == 0 ]] || { log "hook $n RED: stop (see hook-$n.log)"; exit 1; }
done
exit 0
