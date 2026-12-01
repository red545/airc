#!/bin/bash
# release088 (brief): the Safe Storage guard on the cut's engine, as safestorage ran it (run/eng/smokes.sh), each inside
# the UserNotificationCenter watcher: host safestorage-file (51/0) and safestorage-scratch (25/0) with promptwatch (a
# SecurityAgent/UNC prompt stops the case: "PROMPT" = red), chromeaccept's Safe Storage case (0.1.75's framework writes,
# the cut's reads), and arcimport3 (18/0) on the test build (diaimport runs in agents-smoke.sh). Run after the gate.
set -uo pipefail
exec < /dev/null
out=@@OUT@@; s=@@STATUS@@; L=$out/guard-smoke.log
W='$HOME/arcfork/work/@@AGENT@@'
for m in quiet-pending relink-pending; do [[ ! -e $s/$m ]] || { echo "blocked by $m"; exit 75; }; done
scp -q $out/host-check.sh $out/import-checks.sh $out/guard-remote.sh $out/incident-watch.py buildmac:arcfork/work/@@AGENT@@/
: > $L; rc=0
red() { echo "RED $1" >> $L; rc=1; }
ssh buildmac "pgrep -lx SecurityAgent; pgrep -lx UserNotificationCenter; echo prompt-procs-before-done" >> $L 2>&1
ssh buildmac "bash $W/guard-remote.sh" >> $L 2>&1 || red hosts
w() { ssh buildmac "cd $W && rm -rf build/alert-watch-$1 && caffeinate -d -i python3 incident-watch.py build/alert-watch-$1 $2" >> $L 2>&1; }
if [[ $rc == 0 ]]; then
  for t in safestorage-file:51 safestorage-scratch:25; do
    IFS=: read sc want <<< "$t"
    w $sc "bash host-check.sh $sc $W-guard/host-new/AircHost.app $sc" || red $sc
    tail -3 $L | grep -q "^PASS $sc: $want/0$" || red "$sc (no PASS $want/0 line)"
  done
  w ca-safestorage "env AIRC_WRITE_APP=$W-guard/host-old/AircHost.app bash host-check.sh ca-safestorage $W-guard/host-new/AircHost.app safestorage" || red chromeaccept-safestorage
  grep -q 'PASS safestorage: ' $L || red "chromeaccept-safestorage (no PASS line)"
fi
grep -nE 'PROMPT|SecurityAgent window|UserNotificationCenter window|WARNING: UserNotificationCenter' $L && red "system prompt seen"
w arcimport3 "bash import-checks.sh I1 arcimport3"
awk -v h="== I1 chromium arcimport3" 'index($0, h) == 1 {on=1; next} on && /pass=/ {print; exit}' $L | grep -qE "pass=(1[89]|[2-9][0-9]) fail=0$" || red arcimport3
grep -q 'KEYCHAIN LIST CHANGED' $L && red "keychain search list changed"
ssh buildmac "pgrep -lx SecurityAgent; pgrep -lx UserNotificationCenter; echo prompt-procs-after-done" >> $L 2>&1
mkdir -p $out/guard-smoke
rsync -az --exclude='*/Default/Cache' --exclude='GPUCache' --exclude='Code Cache' buildmac:arcfork/work/@@AGENT@@-guard/hostruns/ $out/guard-smoke/hostruns/
rsync -az --exclude=home --exclude='keychain-home' --exclude='*.keychain-db' buildmac:arcfork/work/@@AGENT@@-guard/evidence/ $out/guard-smoke/evidence/
for t in safestorage-file:51 safestorage-scratch:25; do
  IFS=: read sc want <<< "$t"
  echo "$(date -u +%FT%TZ) guard $sc: $(grep -E "^(PASS|FAIL) $sc" $L | tail -1 | cut -c1-200) (want $want/0)" >> $out/pipeline.log
done
echo $rc > $out/guard-smoke.exit
[[ $rc == 0 ]] && ssh -n buildmac "rm -rf ~/arcfork/work/@@AGENT@@-guard" && echo "$(date -u +%FT%TZ) deleted work/@@AGENT@@-guard" >> $out/pipeline.log
echo "$(date -u +%FT%TZ) guard smoke (safestorage-file/-scratch, chromeaccept Safe Storage, arcimport3; promptwatch) rc $rc" >> $out/pipeline.log
exit $rc
