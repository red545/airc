#!/bin/bash
# kit (fastgate2): run-timelines.sh release = timeline atlaunch C + wkrules bundle check (they hold the release);
# run-timelines.sh tail = kit.json tail_timing after LIVE (e.g. "timeline-late chromium 3" = three runs, "linkpaint
# webkit", "launchcount chromium"), each through timing-step.sh.
# Lead 17:38Z (release template): between tail timing launches leave >= 90 s with no timing-run marker of ours, so a
# priority-build head (it polls every 60 s) can take the build lock; if a build then holds the agent build lock, wait
# for it to end (<= 60 min) instead of measuring under its load. Release-tier steps don't wait.
cd @@OUT@@
tier=${1:-release}
s=@@STATUS@@
gap(){
  [[ $tier == tail ]] || return 0
  local t0=$(date +%s); sleep 95
  while ! flock -n -E 99 $s/.agent-build.lock true 2>/dev/null && (( $(date +%s) - t0 < 3600 )); do sleep 30; done
  echo "$(date -u +%FT%TZ) tail timing gap $(( $(date +%s) - t0 )) s (build lock $(flock -n -E 99 $s/.agent-build.lock true 2>/dev/null && echo free || echo held))" >> pipeline.log
}
if [[ $tier == release ]]; then
  bash timing-step.sh release timeline-atlaunch chromium
  [[ $? == 75 ]] && exit 75
  # wkrules' BlockingRules inside the signed, notarized, stapled bundle.
  python3 wkrules-bundle.py < /dev/null > wkrules-bundle.log 2>&1; rc=$?; echo $rc > wkrules-bundle.exit
  echo "$(date -u +%FT%TZ) wkrules bundle check rc $rc" >> pipeline.log
  exit 0
fi
tail_step(){
  local rc
  while :; do
    gap
    bash timing-step.sh tail "$@"; rc=$?
    [[ $rc == 75 ]] || return "$rc"
  done
}
lpred=0
while read -r kind engine runs; do
  [[ -n $kind ]] || continue
  if [[ -n $runs ]]; then
    for n in $(seq 1 $runs); do tail_step "$kind" "$engine" "$n"; done
  else
    tail_step "$kind" "$engine" || { [[ $kind == linkpaint ]] && lpred=1; }
  fi
done < <(python3 kit/kitlib.py get kit.json tail_timing)
if (( ! lpred )); then ssh -n buildmac "rm -rf ~/arcfork/work/@@AGENT@@-linkpaint" && echo "$(date -u +%FT%TZ) deleted work/@@AGENT@@-linkpaint" >> pipeline.log; fi
