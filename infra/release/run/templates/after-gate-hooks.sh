#!/bin/bash
# kitfix5: this release's after-gate hooks (hooks/after-gate/*.sh, in name order), shared by pipeline-after-gate.sh and
# resume-from-stage.sh (release095 had to run them by hand after a ruled gate red: resume skipped them). Each hook runs
# with stdin closed, writes hook-<name>.log and hook-<name>.exit, and logs "hook <name> rc N" in pipeline.log; the
# chain requires hook-<name>.exit = 0 for EVERY hook file. The first red stops (exit 1).
# kitfix4 (release104): rows in headline-runs.txt run first as the hook "headlines" (headline-hook.py: scripted checks on
# this release's test build, incl. the Chromium engine test gate); the name is reserved for it.
#   after-gate-hooks.sh            run every hook
#   after-gate-hooks.sh --resume   keep hooks whose hook-<name>.exit is already 0, run the rest (resume-from-stage.sh)
set -uo pipefail
out=@@OUT@@; cd $out
log(){ echo "$(date -u +%FT%TZ) $*" >> $out/pipeline.log; }
resume=0; [[ ${1:-} == --resume ]] && resume=1
run_hook(){   # run_hook NAME CMD...
  local n=$1 r; shift
  if (( resume )) && [[ $(cat $out/hook-$n.exit 2>/dev/null) == 0 ]]; then
    log "hook $n rc 0 (kept: it passed before the resume)"; return 0
  fi
  "$@" < /dev/null > $out/hook-$n.log 2>&1; r=$?; echo $r > $out/hook-$n.exit
  log "hook $n rc $r: $(tail -1 $out/hook-$n.log)"
  [[ $r == 0 ]] || { log "hook $n RED: stop (see hook-$n.log)"; exit 1; }
}
rows=$(python3 $out/kit/kitlib.py headline-runs $out/headline-runs.txt --count 2>&1) ||
  { log "hook headlines RED: headline-runs.txt: $rows"; echo 2 > $out/hook-headlines.exit; exit 1; }
[[ -e $out/hooks/after-gate/headlines.sh ]] &&
  { log "hook headlines RED: hooks/after-gate/headlines.sh clashes with the reserved headline-runs.txt hook; rename it"; exit 1; }
(( rows > 0 )) && run_hook headlines python3 $out/headline-hook.py
for h in $out/hooks/after-gate/*.sh; do
  [[ -e $h ]] || continue
  run_hook "$(basename $h .sh)" bash $h
done
exit 0
