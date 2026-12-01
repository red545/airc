#!/bin/bash
# kit: one signed timing check of the staged build vs the published @@PREV_VERSION@@ (fresh clones; the runners declare
# status/timing-run and wait for the load gate themselves).
#   timing-step.sh <prelive|tail> <kind> <engine> [run]
#   kinds: linkpaint (link -> paint, app closed; prelive also judged by lp-noise.py), launchab (signed launch A/B,
#   launchab-verdict.py), timeline-late / timeline-atlaunch (LaunchTimeline), launchcount (Chromium only).
# Writes <tier>-<kind>-<engine>[-r<run>].exit and one "<tier> <kind> <engine> rc N: <verdict>" line in pipeline.log.
# A run that measured 0 rows is a FAIL whatever its exit code (release057 zero-guard).
set -uo pipefail
exec < /dev/null
cd @@OUT@@
tier=$1 kind=$2 engine=$3 run=${4:-}
b=$(python3 -c "import json,pathlib;print(json.loads((pathlib.Path(open('stage.txt').read().strip())/'release.json').read_text())['build'])")
name=$kind-$engine; verdict=""
case $kind in
  linkpaint)
    python3 run-linkpaint.py "$b" $engine > linkpaint-$engine-driver.log 2>&1; rc=$?
    python3 zero-guard.py rows linkpaint-$engine >> pipeline.log 2>&1 || { [[ $rc == 0 ]] && rc=1; }
    if [[ $tier == prelive && $rc == 0 ]]; then python3 lp-noise.py linkpaint-$engine.log > linkpaint-$engine-noise.log 2>&1 || rc=1; verdict=$(tail -1 linkpaint-$engine-noise.log); fi
    [[ $rc == 0 ]] && ssh -n buildmac "rm -rf ~/arcfork/work/@@AGENT@@-linkpaint/clones" ;;
  launchab)
    python3 run-launchab.py "$b" $engine > launchab-$engine-driver.log 2>&1; rc=$?
    [[ $rc == 0 ]] && { python3 launchab-verdict.py launchab-$engine/rows.json > launchab-$engine-verdict.log 2>&1 || rc=1; }
    verdict=$(tail -1 launchab-$engine-verdict.log 2>/dev/null)
    [[ $rc == 0 ]] && ssh -n buildmac "rm -rf ~/arcfork/work/@@AGENT@@-launchab/clones ~/arcfork/work/@@AGENT@@-launchab/out/$engine/launches" ;;
  timeline-late|timeline-atlaunch)
    when=${kind#timeline-}
    python3 run-timeline-declared.py $when "$b" $engine > timeline-$when-$engine-driver.log 2>&1; rc=$?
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
    python3 zero-guard.py rows launchcount-chromium 10 >> pipeline.log 2>&1 || { [[ $rc == 0 ]] && rc=1; } ;;
  *) echo "unknown timing kind $kind" >&2; exit 2 ;;
esac
echo $rc > $tier-$name${run:+-r$run}.exit
echo "$(date -u +%FT%TZ) $tier $kind $engine${run:+ run $run} rc $rc: $verdict" >> pipeline.log
exit $rc
