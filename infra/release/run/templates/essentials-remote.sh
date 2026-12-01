#!/bin/bash
# release088 (essential set): darkfix (real clicks in Settings, 53/0 each engine in 0.1.75) and autodark (dedicated
# session, open -g), both engines, as release048's newfeatures-remote.sh ran them.
cd "$HOME/arcfork/work/@@AGENT@@" || exit 1
rc=0
for engine in chromium webkit; do
  DEDICATED=1 OPEN_ENV=AIRC_UI_DEDICATED_SESSION=1 bash agents-run-script.sh $engine r1 autodark || rc=1
  LIMIT=600 OPEN_ENV=AIRC_REAL_CLICKS=1 FG=1 bash agents-run-script.sh $engine r1 darkfix || rc=1
  n=$(grep -c '^PASS ' build/runs/r028-darkfix-$engine-r1/out/log.txt 2>/dev/null); [[ ${n:-0} -ge 53 ]] || { echo "darkfix $engine: $n PASS (53 expected)"; rc=1; }
  grep -qi 'real click' build/runs/r028-darkfix-$engine-r1/out/log.txt || { echo "darkfix $engine: no real clicks"; rc=1; }
done
exit $rc
