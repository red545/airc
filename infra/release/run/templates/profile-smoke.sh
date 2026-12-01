#!/bin/bash
# release088 (brief): profilejourney both engines (C 46/0, W 45/0), profilesignin write + relaunch read (C 63+14,
# W 62+14) and importux (54/0 each), exactly as profilejourney ran them (pj-check.py = its check2.py: strict UI lock
# with the coordinator RUN handshake, dedicated session, real driver clicks + keys, loopback identity fixture, mock
# keychain), each inside the UserNotificationCenter watcher. Exact PASS >= the agent's count, 0 FAIL/FAIL-ENV, no crash.
set -uo pipefail
exec < /dev/null
out=@@OUT@@; s=@@STATUS@@; L=$out/profile-smoke.log
scp -q $out/pj-check.py buildmac:arcfork/work/@@AGENT@@/build/pj-check.py
mkdir -p $out/profile-smoke; : >> $L; rc=0
allowed() { [[ ! -e $s/quiet-pending && ! -e $s/relink-pending ]] || return 1
  if [[ -e $s/timing-run ]] && ! grep -q '^@@AGENT@@ ' $s/timing-run; then return 1; fi
  ssh -n buildmac 'test ! -e /tmp/owner-ui-hold.state || grep -q released /tmp/owner-ui-hold.state'; }
while read -r engine script name mode xenv want; do
  [[ -z $engine || $engine == \#* ]] && continue
  r=75
  for attempt in $(seq 1 30); do
    until allowed; do sleep 60; done
    python3 - "$engine" "$script" "$name" "$mode" "$xenv" >> $out/profile-smoke/$name.out 2>&1 <<'PY'
import subprocess as sp, sys
engine, script, name, mode, xenv = sys.argv[1:6]
cmd = ['ssh', 'buildmac', f'cd ~/arcfork/work/@@AGENT@@ && rm -rf build/alert-watch-pj-{name} && caffeinate -is python3 incident-watch.py build/alert-watch-pj-{name} python3 build/pj-check.py {engine} {script} {name} {mode} {xenv}']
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
  d=$out/profile-smoke/$name; mkdir -p $d
  rsync -az --exclude 'data/' --exclude '*.png' buildmac:arcfork/work/@@AGENT@@/build/runs/$name/ $d/
  rsync -az --include '*/' --include 'profilejourney*.png' --exclude '*' buildmac:arcfork/work/@@AGENT@@/build/runs/$name/ $d/
  rsync -az buildmac:arcfork/work/@@AGENT@@/build/alert-watch-pj-$name/ $d/alert-watch/ 2>/dev/null
  p=$(grep -c '^PASS ' $d/log.txt 2>/dev/null); f=$(grep -cE '^(FAIL|FAIL-ENV|ENGINE-FAIL) ' $d/log.txt 2>/dev/null)
  v=PASS; [[ $r == 0 && ${p:-0} -ge $want && ${f:-0} == 0 && ! -e $d/Crash.log && ! -e $d/hang.txt ]] || v=FAIL
  grep -v '^FYI foreign' $out/profile-smoke/$name.out | grep -q 'UserNotificationCenter' && v=FAIL  # release088: foreign FYI lines (another agent's dialog) are not ours
  [[ $v == PASS ]] || rc=1
  echo "$(date -u +%FT%TZ) profile $name: PASS ${p:-0} (want >= $want) FAIL ${f:-0} rc $r -> $v" | tee -a $L >> $out/pipeline.log
done < $out/pj-rows.txt
ssh buildmac 'rm -rf ~/arcfork/work/@@AGENT@@/build/runs/data-*-profilejourney ~/arcfork/work/@@AGENT@@/build/runs/data-*-profilesignin ~/arcfork/work/@@AGENT@@/build/runs/data-*-importux'
# release088: release056's port lost pj-rows.txt, and 0 rows passed silently: require all 8 rows.
n=$(grep -c ' -> PASS$' $L); [[ $n -ge 8 ]] || { echo "only $n of 8 profile rows PASSED" | tee -a $L >> $out/pipeline.log; rc=1; }
echo $rc > $out/profile-smoke.exit
echo "$(date -u +%FT%TZ) profile smokes (profilejourney, profilesignin w+r, importux; both engines, real input) rc $rc" >> $out/pipeline.log
exit $rc
