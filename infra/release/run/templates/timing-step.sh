#!/bin/bash
# kit: one signed timing check of the staged build vs the published @@PREV_VERSION@@ (fresh clones; the runners declare
# status/timing-run and wait for the load gate themselves).
#   timing-step.sh <prelive|tail> <kind> <engine> [run]
#   kinds: linkpaint (link -> paint, app closed; prelive also judged by lp-noise.py), launchab (signed launch A/B,
#   launchab-verdict.py), timeline-late / timeline-atlaunch (LaunchTimeline), launchcount (Chromium only).
# Writes <tier>-<kind>-<engine>[-r<run>].exit and one "<tier> <kind> <engine> rc N: <verdict>" line in pipeline.log.
# A run that measured 0 rows is a FAIL whatever its exit code (release057 zero-guard).
# Tail steps start only at 1-min load < 8 (kitfix4; release094's tail measured idlecpu at load 36.6): wait up to
# TAIL_LOAD_WAIT s (default 1800), re-checking every TAIL_LOAD_EVERY s (60); if it never gets below 8, the step is
# "not measured (load)": rc 0, a <tier>-<name>.not-measured file and that verdict line, never a red. The verdict line
# records the load at start and end.
set -uo pipefail
exec < /dev/null
cd @@OUT@@
tier=$1 kind=$2 engine=$3 run=${4:-}
name=$kind-$engine
mload(){ ssh -n -o ConnectTimeout=20 buildmac 'sysctl -n vm.loadavg' 2>/dev/null | awk '{print $2}'; }
# A refusal has no measurement to grade. Preserve partial logs outside
# the numbered evidence and return the reservation before a tail retry.
refused(){
  [[ $rc == 75 ]] || return 0
  local archive f
  archive=$(mktemp -d "uncounted-$name.XXXXXXXX") || exit 1
  for f in "$name" "$name.log" "$name.exit" "$name-driver.log"; do
    [[ ! -e $f ]] || mv "$f" "$archive/" || exit 1
  done
  echo "$(date -u +%FT%TZ) $tier $name UI refused, uncounted ($archive)" >> pipeline.log
  exit 75
}
load_start='' load_end=''
if [[ $tier == tail ]]; then
  # release098: another release that freezes while this tail waits writes release-staging; the runners then refuse
  # ("needs our release-staging or tail-owned with no release staging") and all of 0.1.85's signed tail timings were
  # rc 1, unmeasured. Its UI goes first: wait while another release stages (no limit, re-checked every
  # TAIL_STAGING_EVERY s), then start the load gate.
  rs=@@STATUS@@/release-staging; said=''
  while [[ -e $rs ]] && ! grep -q '^@@AGENT@@ ' $rs 2>/dev/null; do
    [[ -z $said ]] && { said=1; echo "$(date -u +%FT%TZ) $tier $kind $engine${run:+ run $run}: waits for another release's staging ($(head -c 40 $rs))" >> pipeline.log; }
    sleep ${TAIL_STAGING_EVERY:-60}
  done
  t0=$(date +%s); wait_s=${TAIL_LOAD_WAIT:-1800}
  while :; do
    l=$(mload); waited=$(( $(date +%s) - t0 ))
    awk -v l="$l" 'BEGIN { exit !(l ~ /^[0-9.]+$/ && l + 0 < 8) }' && break
    if (( waited >= wait_s )); then
      msg="not measured (load): 1-min load ${l:-unknown} >= 8 after $waited s"
      echo 0 > $tier-$name${run:+-r$run}.exit; echo "$msg" > $tier-$name${run:+-r$run}.not-measured
      echo "$(date -u +%FT%TZ) $tier $kind $engine${run:+ run $run} rc 0: $msg" >> pipeline.log
      exit 0
    fi
    sleep ${TAIL_LOAD_EVERY:-60}
  done
  load_start=$l
  echo "$(date -u +%FT%TZ) $tier $kind $engine${run:+ run $run}: load gate 1-min $l < 8 after $waited s" >> pipeline.log
fi
b=$(python3 -c "import json,pathlib;print(json.loads((pathlib.Path(open('stage.txt').read().strip())/'release.json').read_text())['build'])")
verdict=""
case $kind in
  linkpaint)
    python3 run-linkpaint.py "$b" $engine > linkpaint-$engine-driver.log 2>&1; rc=$?
    refused
    python3 zero-guard.py rows linkpaint-$engine >> pipeline.log 2>&1 || { [[ $rc == 0 ]] && rc=1; }
    if [[ $tier == prelive && $rc == 0 ]]; then python3 lp-noise.py linkpaint-$engine.log > linkpaint-$engine-noise.log 2>&1 || rc=1; verdict=$(tail -1 linkpaint-$engine-noise.log); fi
    [[ $rc == 0 ]] && ssh -n buildmac "rm -rf ~/arcfork/work/@@AGENT@@-linkpaint/clones" ;;
  launchab)
    python3 run-launchab.py "$b" $engine > launchab-$engine-driver.log 2>&1; rc=$?
    refused
    [[ $rc == 0 ]] && { python3 launchab-verdict.py launchab-$engine/rows.json > launchab-$engine-verdict.log 2>&1 || rc=1; }
    verdict=$(tail -1 launchab-$engine-verdict.log 2>/dev/null)
    [[ $rc == 0 ]] && ssh -n buildmac "rm -rf ~/arcfork/work/@@AGENT@@-launchab/clones ~/arcfork/work/@@AGENT@@-launchab/out/$engine/launches" ;;
  timeline-late|timeline-atlaunch)
    when=${kind#timeline-}
    python3 run-timeline-declared.py $when "$b" $engine > timeline-$when-$engine-driver.log 2>&1; rc=$?
    if [[ $rc == 75 ]]; then
      # Keep the partial signed run on the Mac and free its fixed name for a retry.
      ssh -n buildmac "cd ~/arcfork/work && { test ! -e @@AGENT@@-$name.noindex || mv @@AGENT@@-$name.noindex @@AGENT@@-$name-uncounted-$(date +%s).noindex; }" || exit 1
      refused
    fi
    python3 zero-guard.py rows timeline-$when-$engine >> pipeline.log 2>&1 || { [[ $rc == 0 ]] && rc=1; }
    verdict=$(python3 tlsum.py timeline-$when-$engine.log 2>/dev/null | tr '\n' ' ')
    ssh -n buildmac "rm -rf ~/arcfork/work/@@AGENT@@-timeline-$when-$engine.noindex"
    if [[ -n $run ]]; then  # the runner reuses one name: keep each run's evidence as -r<run>
      for f in timeline-$when-$engine timeline-$when-$engine.log timeline-$when-$engine.exit timeline-$when-$engine-driver.log; do
        [[ -e $f ]] && rm -rf "$f-r$run" && mv "$f" "${f/timeline-$when-$engine/timeline-$when-$engine-r$run}"
      done
    fi ;;
  launchcount)
    [[ $engine == chromium ]] || { echo "launchcount is Chromium only" >&2; exit 2; }
    python3 run-launchcount.py "$b" > launchcount-chromium-driver.log 2>&1; rc=$?
    refused
    python3 zero-guard.py rows launchcount-chromium 10 >> pipeline.log 2>&1 || { [[ $rc == 0 ]] && rc=1; } ;;
  *) echo "unknown timing kind $kind" >&2; exit 2 ;;
esac
echo $rc > $tier-$name${run:+-r$run}.exit
[[ $tier == tail ]] && { load_end=$(mload); verdict="$verdict [load ${load_start:-?} at start, ${load_end:-?} at end]"; }
echo "$(date -u +%FT%TZ) $tier $kind $engine${run:+ run $run} rc $rc: $verdict" >> pipeline.log
exit $rc
