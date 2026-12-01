#!/bin/bash
# release088 (brief): 0.1.76's sidebarchrome and littlearcstage checks on the cut's test build, as their agents ran them.
# - sidebarchrome (682bcb47 + 7b2434c6; its run-script.sh = this agents-run-script.sh, FG=1 real driver input, both
#   engines): quotecopy 19/0, feedbackbtn 29/0, paritysmallgaps 22/0 (winclose 27/0 runs in newfeat-smoke.sh).
# - littlearcstage (8f84a120, d49e2bf7; main 19fcfbf6): --script littlearcstage, FG=1 + AIRC_REAL_CLICKS=1 +
#   AIRC_UI_DEDICATED_SESSION=1 in the app (its run-script.sh), LIMIT=420. Its r5 on main: C 25 PASS / 2 FAIL,
#   W 17 PASS / 2 FAIL, the 2 FAILs being the still-open real ⌘` item (brief: "Its ⌘` item is still open; include what's
#   on main as long as its own checks are green"). So: >= 25 / 17 PASS, no FAIL-ENV, and every FAIL is one of exactly
#   those 2 "real ⌘`" lines (Little Airc + settled panel). Any other FAIL is red.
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
  want=25; [[ $engine == webkit ]] && want=17
  LIMIT=420 FG=1 OPEN_ENV=AIRC_REAL_CLICKS=1 OPEN_ENV2=AIRC_UI_DEDICATED_SESSION=1 bash agents-run-script.sh $engine real littlearcstage || rc=1
  log=build/runs/r028-littlearcstage-$engine-real/out/log.txt
  p=$(count PASS $log); env=$(count FAIL-ENV $log); eng=$(count ENGINE-FAIL $log)
  f=$(count FAIL $log); known=$(grep -E '^FAIL ' $log 2>/dev/null | grep -cE ': (Little Airc|settled panel): real ⌘` ')
  # release088: since 92919e7f the same open ⌘` item is FAIL-ENV ("the system's Move-focus hotkey didn't fire for the
  # driver's key"), as littlearcstage's DONE and the lead (18:00Z) say. Allow those 2 as FAIL or FAIL-ENV, nothing else.
  kenv=$(grep -E '^FAIL-ENV ' $log 2>/dev/null | grep -E ': (Little Airc|settled panel): real ⌘` ' | grep -c "Move-focus hotkey didn't fire")
  env=$((${env:-0}-kenv)); known=$((known+kenv)); f=$((${f:-0}+kenv))
  grep -q 'real input true\|real input (UI driver)\|real input' $log || echo "  (no real-input note found in the log)"
  if [[ ${p:-0} -ge $want && ${env:-0} == 0 && ${eng:-0} == 0 && ${f:-0} == "${known:-0}" && ${known:-0} -le 2 ]]; then
    echo "SIDEBAR PASS littlearcstage $engine: $p PASS (want >= $want), $f FAIL/FAIL-ENV = the known open real-⌘\` item, no other FAIL-ENV"
  else
    echo "SIDEBAR FAIL littlearcstage $engine: ${p:-0} PASS (want >= $want), ${f:-0} FAIL (${known:-0} known ⌘\`), ${env:-0} FAIL-ENV"; rc=1
  fi
  grep -E '^(FAIL|FAIL-ENV|ENGINE-FAIL) ' $log 2>/dev/null | cut -c1-240 | sed 's/^/  /'
done
exit $rc
