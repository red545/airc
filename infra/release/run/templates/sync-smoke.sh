#!/bin/bash
# release088: syncrecovery CUT8_TBD's sync checks (sync-rows.txt, incl. the new icloudsync-recovery a/b/c/a2) exactly as syncrecovery ran them (sync-check.py = its
# check.py: strict UI lock with the coordinator RUN handshake, dedicated session, mock cloud + keychain per group), each
# inside the UserNotificationCenter watcher. Exact PASS >= the agent's count per phase, 0 FAIL/FAIL-ENV, no crash.
set -uo pipefail
exec < /dev/null
out=@@OUT@@; s=@@STATUS@@; L=$out/sync-smoke.log
scp -q $out/sync-check.py buildmac:arcfork/work/@@AGENT@@/build/sync-check.py
# kitfix5: judge only THIS run's lines. Each run starts with an empty sync-smoke/ and sync-smoke.log; an earlier run's
# (appended <row>.out with its UNC lines, PASS rows of the log, stale log.txt/Crash.log/hang.txt in the evidence
# folders) moves to sync-smoke.prev/<time>/ first. release095's rerun of 0.1.82's group was judged FAIL by the first
# run's UserNotificationCenter line, and a rerun could have passed on an earlier run's PASS rows.
run_id=$(date -u +%Y%m%dT%H%M%SZ)-$$
if [[ -e $out/sync-smoke || -s $L ]]; then
  prev=$out/sync-smoke.prev/$run_id; mkdir -p $prev
  [[ -e $out/sync-smoke ]] && mv $out/sync-smoke $prev/
  [[ -e $L ]] && mv $L $prev/
fi
mkdir -p $out/sync-smoke; : > $L; rc=0
echo "$(date -u +%FT%TZ) sync smokes run $run_id start" >> $L
allowed() { [[ ! -e $s/quiet-pending && ! -e $s/relink-pending ]] || return 1
  if [[ -e $s/timing-run ]] && ! grep -q '^@@AGENT@@ ' $s/timing-run; then return 1; fi
  ssh -n buildmac 'test ! -e /tmp/owner-ui-hold.state || grep -q released /tmp/owner-ui-hold.state'; }
while read -r engine script name mode xenv want; do
  [[ -z $engine || $engine == \#* ]] && continue
  r=75
  for attempt in $(seq 1 30); do
    until allowed; do sleep 60; done
    python3 - "$engine" "$script" "$name" "$mode" "$xenv" >> $out/sync-smoke/$name.out 2>&1 <<'PY'
import subprocess as sp, sys
engine, script, name, mode, xenv = sys.argv[1:6]
cmd = ['ssh', 'buildmac', f'cd ~/arcfork/work/@@AGENT@@ && rm -rf build/alert-watch-sync-{name} && caffeinate -is python3 incident-watch.py build/alert-watch-sync-{name} python3 build/sync-check.py {engine} {script} {name} {mode} {xenv}']
p = sp.Popen(cmd, stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.STDOUT, text=True, bufsize=1)
for line in p.stdout:
    print(line, end='', flush=True)
    if '@@LOCKED@@' in line:
        p.stdin.write('RUN\n'); p.stdin.flush()
sys.exit(p.wait())
PY
    r=$?
    [[ $r != 75 ]] && break
    echo "$(date -u +%FT%TZ) $name: lock refused, retry in 60 s" >> $L; sleep 60
  done
  d=$out/sync-smoke/$name; mkdir -p $d
  rsync -az --exclude 'data/' --exclude '*.png' buildmac:arcfork/work/@@AGENT@@/build/runs/$name/ $d/
  rsync -az --include '*/' --include 'nothing*.png' --exclude '*' buildmac:arcfork/work/@@AGENT@@/build/runs/$name/ $d/
  rsync -az buildmac:arcfork/work/@@AGENT@@/build/alert-watch-sync-$name/ $d/alert-watch/ 2>/dev/null
  p=$(grep -c '^PASS ' $d/log.txt 2>/dev/null); f=$(grep -cE '^(FAIL|FAIL-ENV|ENGINE-FAIL) ' $d/log.txt 2>/dev/null)
  v=PASS; [[ $r == 0 && ${p:-0} -ge $want && ${f:-0} == 0 && ! -e $d/Crash.log && ! -e $d/hang.txt ]] || v=FAIL
  grep -v '^FYI foreign' $out/sync-smoke/$name.out | grep -q 'UserNotificationCenter' && v=FAIL  # release088: foreign FYI lines are not ours
  [[ $v == PASS ]] || rc=1
  echo "$(date -u +%FT%TZ) sync $name: PASS ${p:-0} (want >= $want) FAIL ${f:-0} rc $r -> $v" | tee -a $L >> $out/pipeline.log
done < $out/sync-rows.txt
ssh buildmac 'rm -rf ~/arcfork/work/@@AGENT@@/build/runs/*-ICloudShared ~/arcfork/work/@@AGENT@@/build/runs/*-BoostShared ~/arcfork/work/@@AGENT@@/build/runs/*-SettingsShared ~/arcfork/work/@@AGENT@@/build/runs/*-RecoveryShared'
# release088: 0 rows must not pass silently: require all 30 rows.
n=$(grep -c ' -> PASS$' $L); [[ $n -ge 30 ]] || { echo "only $n of 30 sync rows PASSED" | tee -a $L >> $out/pipeline.log; rc=1; }
echo $rc > $out/sync-smoke.exit
echo "$(date -u +%FT%TZ) sync smokes (icloudsync 4 phases, icloudsync-recovery 4, boostsync 4, settingssync 3; both engines, dedicated) rc $rc" >> $out/pipeline.log
exit $rc
