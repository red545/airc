#!/bin/bash
# release088: 0.1.76's agent pane (agentux 2ca546f4) as agentux ran it (artifacts/agentux/run/checks.sh): --script agentpane
# with the UI driver's real clicks and keys (FG=1, 99/0 each engine) and posted (open -g, 96/0 each engine); the old
# panel's agentpanel (FG=1 real input, LIMIT=900) and parityagentrows (posted, open -g, 34/0), both engines.
cd "$HOME/arcfork/work/@@AGENT@@" || exit 1
# release088 (release053 lesson): agentpanel lists peers' airc-run-* files in the per-user temp dir. Move stale ones
# (no process holds them) into a subfolder, never delete; log what moved.
T=$(getconf DARWIN_USER_TEMP_DIR); mkdir -p "$T/stale-airc-runs-@@AGENT@@"
for f in "$T"/airc-run-*; do [[ -e $f ]] || continue
  if [[ -d $f ]]; then lsof +D "$f" >/dev/null 2>&1; else lsof "$f" >/dev/null 2>&1; fi && { echo "airc-run in use, kept: $(basename "$f")"; continue; }
  mv "$f" "$T/stale-airc-runs-@@AGENT@@/" && echo "moved stale $(basename "$f")"; done
rc=0
# release088 (lead 04:38Z): AGENTUX_ENGINES=webkit AGENTUX_SKIP_REAL=1 = 0.1.75 tail's unrun W remainder (agentpane posted,
# agentpanel, parityagentrows, agentlights); W agentpane real was 142/0 there.
for engine in ${AGENTUX_ENGINES:-chromium webkit}; do
  if [[ ${AGENTUX_SKIP_REAL:-0} != 1 ]]; then
  LIMIT=600 FG=1 bash agents-run-script.sh $engine real agentpane || rc=1
  n=$(grep -c '^PASS ' build/runs/r028-agentpane-$engine-real/out/log.txt 2>/dev/null); [[ ${n:-0} -ge 99 ]] || { echo "agentpane real $engine: $n PASS (99 expected)"; rc=1; }
  fi
  # release088 (brief + lead ruling 2026-11-23 03:06Z): unless handback is in the cut (freeze.sh then deletes
  # known-agentpane-posted), the posted "… to the end (fake model: script ended)" line is the lead-ruled check issue:
  # that ONE line (and nothing else) is accepted, and the PASS count may then be one lower (95). Counted and reported.
  LIMIT=600 bash agents-run-script.sh $engine posted agentpane; pr=$?
  lg=build/runs/r028-agentpane-$engine-posted/out/log.txt; want=96
  fl=$(grep -E '^(FAIL|FAIL-ENV|ENGINE-FAIL) ' $lg 2>/dev/null); kn=$(grep -cF 'to the end (“(fake model: script ended)”)' <<<"$fl")
  if [[ -e known-agentpane-posted && $(grep -c . <<<"$fl") == 1 && $kn == 1 ]]; then
    echo "KNOWN agentpane posted $engine: lead-ruled check issue (release065 03:06Z): $fl"; want=95
  elif [[ $pr != 0 ]]; then rc=1; fi
  n=$(grep -c '^PASS ' $lg 2>/dev/null); [[ ${n:-0} -ge $want ]] || { echo "agentpane posted $engine: $n PASS ($want expected)"; rc=1; }
  LIMIT=900 OPEN_ENV=AIRC_UI_DEDICATED_SESSION=1 FG=1 bash agents-run-script.sh $engine r1 agentpanel || rc=1
  grep -q 'input real (UI driver)' build/runs/r028-agentpanel-$engine-r1/out/log.txt || { echo "agentpanel $engine: not real input"; rc=1; }
  LIMIT=600 bash agents-run-script.sh $engine r1 parityagentrows || rc=1
  # release088 (brief, agentrows): parityagentrows counts rows before/after Show all; agentrows ran posted 43/0 both engines.
  n=$(grep -c '^PASS ' build/runs/r028-parityagentrows-$engine-r1/out/log.txt 2>/dev/null); [[ ${n:-0} -ge 43 ]] || { echo "parityagentrows $engine: $n PASS (43 expected)"; rc=1; }
  # release088: agentux2 0a802829's agentlights (the "✦ … is using Airc" row under the traffic lights, never over
  # them), FG=1 real driver clicks as agentux2 ran it (W 109/0, C 108/0).
  # release088 (tailreds4): the W 109th line is conditional (only while a toast shows); want 108 on both engines.
  want=108
  LIMIT=600 FG=1 bash agents-run-script.sh $engine fg agentlights || rc=1
  n=$(grep -c '^PASS ' build/runs/r028-agentlights-$engine-fg/out/log.txt 2>/dev/null); [[ ${n:-0} -ge $want ]] || { echo "agentlights fg $engine: $n PASS ($want expected)"; rc=1; }
  # release088 (brief): agentlights posted too (agentux2: W 108/0, C 107/0), and with ef568a37 (Notification Centre's
  # layer-21 window ignored) both modes must be fully green: no FAIL and no FAIL-ENV, no ruling.
  LIMIT=600 bash agents-run-script.sh $engine posted agentlights || rc=1
  n=$(grep -c '^PASS ' build/runs/r028-agentlights-$engine-posted/out/log.txt 2>/dev/null); [[ ${n:-0} -ge $((want-1)) ]] || { echo "agentlights posted $engine: $n PASS ($((want-1)) expected)"; rc=1; }
  for m in fg posted; do f=$(grep -cE '^(FAIL|FAIL-ENV|ENGINE-FAIL)' build/runs/r028-agentlights-$engine-$m/out/log.txt 2>/dev/null)
    [[ ${f:-0} == 0 ]] || { echo "agentlights $m $engine: $f FAIL/FAIL-ENV lines"; rc=1; }
    grep -c 'ignored: system Notification Centre layer' build/runs/r028-agentlights-$engine-$m/out/log.txt | sed "s/^/agentlights $m $engine: Notification Centre window ignored in corner lists: /"; done
done
exit $rc
