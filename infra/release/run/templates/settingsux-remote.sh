#!/bin/bash
# release088: 0.1.76's settingsux (151b7e67, 8679b830) as settingsux ran it: --script settingsux and parityprefs in front with
# real clicks and keys (68/0, 20/0 each engine), sidebarpolish open -g (47/0 + 1 SKIP as on main), both engines.
cd "$HOME/arcfork/work/@@AGENT@@" || exit 1
rc=0
for engine in chromium webkit; do
  LIMIT=600 OPEN_ENV=AIRC_REAL_CLICKS=1 FG=1 bash agents-run-script.sh $engine r1 settingsux || rc=1
  n=$(grep -c '^PASS ' build/runs/r028-settingsux-$engine-r1/out/log.txt 2>/dev/null); [[ ${n:-0} -ge 68 ]] || { echo "settingsux $engine: $n PASS (68 expected)"; rc=1; }
  LIMIT=600 OPEN_ENV=AIRC_REAL_CLICKS=1 FG=1 bash agents-run-script.sh $engine r1 parityprefs || rc=1
  n=$(grep -c '^PASS ' build/runs/r028-parityprefs-$engine-r1/out/log.txt 2>/dev/null); [[ ${n:-0} -ge 20 ]] || { echo "parityprefs $engine: $n PASS (20 expected)"; rc=1; }
  LIMIT=600 bash agents-run-script.sh $engine r1 sidebarpolish || rc=1
  n=$(grep -c '^PASS ' build/runs/r028-sidebarpolish-$engine-r1/out/log.txt 2>/dev/null); [[ ${n:-0} -ge 47 ]] || { echo "sidebarpolish $engine: $n PASS (47 expected)"; rc=1; }
done
exit $rc
