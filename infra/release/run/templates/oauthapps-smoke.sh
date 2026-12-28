#!/bin/bash
# release088 (brief): oauthapps 3543e093 + check 8fc3e428 on the cut's test build, as oauthapps ran them
# (scripts/tests/oauthapps/run-checks.sh in the test build's work folder, one UI-lock hold per launch, exit 75 = retry):
#   warm real (UI driver, dedicated session) 52/0, warm posted 51/0, cold = Airc not running, the fake app's sign-in
#   link launches it: posted 12/0, real 12/0; both engines. Its regressions as its regress.sh ran them (run-script.sh,
#   open -g, ephemeral): routing C 14 / W 12 with *.co.uk mapped, parityfedcm W 4 (C runs in agents-smoke, FG),
#   prompts C 38 (WebKit: SKIP by design). littlearc and ganalytics run in newfeat-smoke.sh.
# Each run needs >= the agent's PASS count, 0 FAIL, 0 FAIL-ENV, and no zero-assertion run. A red in oauthapps is this
# release's change: NOT a simple flake, ask the lead.
set -uo pipefail
out=@@OUT@@; s=@@STATUS@@
log=$out/oauthapps-smoke.log
# kitfix5: judge only this run: an earlier run's evidence (a stale log.txt is judged when a rerun's rsync brings none)
# moves to oauthapps-smoke.prev/<time>/ first.
if [[ -e $out/oauthapps-smoke || -s $log ]]; then
  prev=$out/oauthapps-smoke.prev/$(date -u +%Y%m%dT%H%M%SZ)-$$; mkdir -p $prev
  [[ -e $out/oauthapps-smoke ]] && mv $out/oauthapps-smoke $prev/
  [[ -e $log ]] && mv $log $prev/
fi
: > $log; mkdir -p $out/oauthapps-smoke
rc=0
gate() {
  while [[ -e $s/quiet-pending || -e $s/relink-pending ]]; do sleep 30; done
  ssh -n buildmac 'test ! -e /tmp/owner-ui-hold.state || test "$(cat /tmp/owner-ui-hold.state)" = released' || { sleep 120; return 1; }
}
judge() { # dir want label
  local d=$1 want=$2 label=$3 p f fe v=PASS
  p=$(grep -c '^PASS' $d/log.txt 2>/dev/null); f=$(grep -cE '^(FAIL|ENGINE-FAIL) ' $d/log.txt 2>/dev/null); fe=$(grep -c '^FAIL-ENV' $d/log.txt 2>/dev/null)
  [[ ${p:-0} -ge $want && ${f:-0} == 0 && ${fe:-0} == 0 ]] || v=FAIL
  [[ $v == FAIL ]] && rc=1
  echo "$(date -u +%FT%TZ) oauthapps-smoke $label: PASS ${p:-0} (want >= $want) FAIL ${f:-0} FAIL-ENV ${fe:-0} -> $v" | tee -a $log >> $out/pipeline.log
  grep -E '^(FAIL|FAIL-ENV|ENGINE-FAIL|SKIP)' $d/log.txt 2>/dev/null | head -20 >> $log
}
oa() { # engine kind mode want
  local e=$1 k=$2 m=$3 want=$4 r=75
  for attempt in $(seq 1 15); do
    gate || continue
    ssh -n buildmac "cd ~/arcfork/work/@@AGENT@@ && LIMIT=300 bash scripts/tests/oauthapps/run-checks.sh $e $k $m r1" >> $log 2>&1; r=$?
    [[ $r != 75 ]] && break
    echo "lock refused ($e $k $m), retry in 60 s" >> $log; sleep 60
  done
  local d=$out/oauthapps-smoke/$e-$k-$m; mkdir -p $d
  rsync -az --exclude=home buildmac:arcfork/work/@@AGENT@@/build/runs/oauthapps-$e-$k-$m-r1/ $d/
  [[ -f $d/out/log.txt ]] && cp $d/out/log.txt $d/log.txt
  judge $d $want "$e $k $m (rc $r)"
  # real-click runs leave the HID busy; the next check's owner-idle guard would SKIP.
  [[ $m == real ]] && ssh -n buildmac "bash ~/arcfork/work/@@AGENT@@/infra/release/smokes/mac-helper.sh idle 6 900"   # release088 (fastgate2): needs-based idle wait, no fixed sleep
}
reg() { # engine script want [args…]
  local e=$1 sc=$2 want=$3; shift 3
  local q=""; for a in "$@"; do q+=" '$a'"; done
  local r=75
  for attempt in $(seq 1 15); do
    gate || continue
    ssh -n buildmac "cd ~/arcfork/work/@@AGENT@@ && LIMIT=420 bash agents-run-script.sh $e oa $sc$q" >> $log 2>&1; r=$?
    [[ $r != 75 ]] && break
    echo "lock refused ($e $sc), retry in 60 s" >> $log; sleep 60
  done
  local d=$out/oauthapps-smoke/reg-$sc-$e; mkdir -p $d
  rsync -az --exclude=home --exclude=Data buildmac:arcfork/work/@@AGENT@@/build/runs/r028-$sc-$e-oa/out/ $d/
  judge $d $want "regression $e $sc (rc $r)"
}
scp -q $out/agents-run-script.sh buildmac:arcfork/work/@@AGENT@@/agents-run-script.sh
for e in chromium webkit; do
  oa $e warm real 52
  oa $e warm posted 51
  oa $e cold posted 12
  oa $e cold real 12
done
reg chromium routing 14 "--host-resolver-rules=MAP *.co.uk 127.0.0.1" --disable-features=HttpsUpgrades
reg webkit routing 12 "--host-resolver-rules=MAP *.co.uk 127.0.0.1" --disable-features=HttpsUpgrades
reg webkit parityfedcm 4
reg chromium prompts 38 --use-fake-device-for-media-stream
# The fake desktop app is ours (build/oauthapps in the work folder); run-checks.sh registers it with Launch Services for
# each launch (inside its UI-lock hold) and unregisters it when it exits (kitfix5), so nothing is left outside it.
echo $rc > $out/oauthapps-smoke.exit
echo "$(date -u +%FT%TZ) oauthapps smoke (warm real/posted + cold posted/real, both engines; routing, parityfedcm W, prompts C) rc $rc" >> $out/pipeline.log
exit $rc
