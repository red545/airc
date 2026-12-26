#!/bin/bash
cd @@OUT@@
for s in ctxmenu ctxmain feedback fedcm mcpprompt; do python3 run-$s-smoke.py < /dev/null > $s-driver.log 2>&1; rc=$?
  if [[ $rc == 75 ]]; then
    echo "$(date -u +%FT%TZ) $s UI refused, uncounted" >> pipeline.log
    exit 75
  fi
  # release088 (lead 01:20): 0 assertions = FAIL, whatever the exit code says.
  python3 zero-guard.py steps $s-smoke >> pipeline.log 2>&1 || { [[ $rc == 0 ]] && rc=1; echo 1 > $s-smoke.exit; }
  echo "$(date -u +%FT%TZ) $s smoke rc $rc" >> pipeline.log
  [[ $rc == 0 ]] && ssh -n buildmac "rm -rf ~/arcfork/work/@@AGENT@@-$s.noindex" && echo "$(date -u +%FT%TZ) deleted work/@@AGENT@@-$s.noindex" >> pipeline.log
done
