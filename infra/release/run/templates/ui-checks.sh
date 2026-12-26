#!/bin/bash
# kit (fastgate2): release-tier signed checks after the stage: timeline atlaunch C + wkrules bundle (run-timelines.sh
# release), the signed timing checks this release's brief wants before LIVE (kit.json prelive_timing, e.g.
# "linkpaint chromium", "launchab webkit"; >= 95 s apart), then ctxmenu, ctxmain, feedback, fedcm, mcpprompt
# (run-smokes.sh). The rest of the timing checks run in the tail after LIVE (kit.json tail_timing).
cd @@OUT@@
bash run-timelines.sh release < /dev/null
[[ $? == 75 ]] && exit 75
first=1
while read -r kind engine; do
  [[ -n $kind ]] || continue
  (( first )) || sleep 95   # >= 90 s between timing steps
  first=0
  bash timing-step.sh prelive $kind $engine
  [[ $? == 75 ]] && exit 75
done < <(python3 kit/kitlib.py get kit.json prelive_timing)
bash run-smokes.sh < /dev/null
[[ $? == 75 ]] && exit 75
echo "$(date -u +%FT%TZ) ui checks done" >> pipeline.log
