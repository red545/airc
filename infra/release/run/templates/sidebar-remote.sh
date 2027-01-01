#!/bin/bash
# release088 (brief): 0.1.76's sidebarchrome checks on the cut's test build, as their agents ran them.
# - sidebarchrome (682bcb47 + 7b2434c6; its run-script.sh = this agents-run-script.sh, FG=1 real driver input, both
#   engines): quotecopy 19/0, feedbackbtn 29/0, paritysmallgaps 22/0 (winclose 27/0 runs in newfeat-smoke.sh).
# littlearcstage-real runs separately in the smoke catalog for per-engine repeats.
cd "$HOME/arcfork/work/@@AGENT@@" || exit 1
rc=0
count() { grep -c "^$1 " "$2" 2>/dev/null; }
for engine in chromium webkit; do
  for spec in quotecopy:19 feedbackbtn:29 paritysmallgaps:22; do
    sc=${spec%%:*}; want=${spec##*:}
    LIMIT=600 FG=1 bash agents-run-script.sh $engine real $sc || rc=1
    log=build/runs/r028-$sc-$engine-real/out/log.txt
    p=$(count PASS $log); f=$(grep -cE '^(FAIL|FAIL-ENV|ENGINE-FAIL) ' $log 2>/dev/null)
    [[ ${p:-0} -ge $want && ${f:-0} == 0 ]] && echo "SIDEBAR PASS $sc $engine: $p PASS (want >= $want), 0 FAIL" || { echo "SIDEBAR FAIL $sc $engine: ${p:-0} PASS (want >= $want), ${f:-0} FAIL"; rc=1; }
  done
done
exit $rc
