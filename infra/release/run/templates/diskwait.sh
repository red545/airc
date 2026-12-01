#!/bin/bash
# release088 (brief): before a build step, buildmac must have >= 18 GiB free. Below: post once in queue.md asking agents to
# free space, then poll every 5 min until it's back.
step=${1:-build}; out=@@OUT@@; posted=0
while true; do
  free=$(ssh -n -o ConnectTimeout=20 buildmac "df -g /System/Volumes/Data | tail -1 | awk '{print \$4}'" 2>/dev/null)
  echo "$(date -u +%FT%TZ) diskwait $step free=${free:-?}G" >> $out/pipeline.log
  [[ -n $free && $free -ge 18 ]] && exit 0
  if [[ -n $free && $posted == 0 ]]; then posted=1
    printf '\n## @@AGENT@@ %s: buildmac %s GiB free, below the 18 GiB build floor: please free space\n- The @@VERSION@@ %s waits (diskwait, 5-min polls). Delete finished work folders under ~/arcfork/work/<you>.\n' "$(date -u +%FT%H:%MZ)" "$free" "$step" >> @@QUEUE@@
  fi
  sleep 300
done
