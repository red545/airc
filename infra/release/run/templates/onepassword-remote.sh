#!/bin/bash
# release088: onepassword op-real (opcheck 8679b830: Unlock is a documented SKIP without an account; 0.1.48's b02b404f..285bcad6 + 0.1.75's 79270fcc..80cb4436, fill off on load) on the cut's test build, as onepassword ran it
# (artifacts/onepassword/run-one.py: strict UI lock, dedicated session, scratch home, engine test gate):
# onepassword op-real (synthetic extension + fake native hosts + the real 1Password and Proton Pass extensions, no
# account; r3 38/2, the 2 = the check's own ✕ expectation, fixed after the cut), parityp09b + pwmanager (CRX fixture),
# parityp09 + parityp20c (gate), WebKit parityp09 (plain).
cd "$HOME/arcfork/work/@@AGENT@@" || exit 1
for f in op-fixture pp-fixture fixture; do rm -rf "build/$f"; cp -R "$HOME/arcfork/work/@@AGENT@@-opfixtures/$f" "build/$f" || exit 1; done
rc=0
run() {
  local engine=$1 script=$2 mode=$3 attempt r
  for attempt in 1 2 3 4 5 6 7 8 9 10; do
    AIRC_UI_LOCK_STRICT=1 AIRC_UI_DEDICATED_SESSION=1 python3 scripts/ui-check-lock.py python3 op-run-one.py $engine $script r1 $mode </dev/null > "build/op-$engine-$script.log" 2>&1
    r=$?; [ $r -ne 75 ] && break; echo "lock refused ($script); retry in 60 s"; sleep 60
  done
  local log="build/evidence/r1/$engine/$script/log.txt"
  echo "== $engine $script ($mode): exit $r; PASS $(grep -c '^PASS ' "$log" 2>/dev/null) FAIL $(grep -c '^FAIL' "$log" 2>/dev/null)"
  grep -E '^(FAIL|FAIL-ENV|ENGINE-FAIL) ' "$log" 2>/dev/null | head -20
  if [ "$script" = onepassword ]; then
    # release088 (brief, opcheck 8679b830): op-real must be fully green: 45 PASS, 0 FAIL and exactly 1 SKIP, the
    # documented "clicking 1Password's Unlock 1Password opens its popup: 1Password <v> with no account shows neither"
    # (a PASS of that line is also fine). Any red is a real finding; the 6 fill-on-load cases must pass.
    reds=$(grep -cE '^(FAIL|FAIL-ENV|ENGINE-FAIL) ' "$log"); n=$(grep -c '^PASS ' "$log"); k=$(grep -c '^SKIP ' "$log")
    unlock="clicking 1Password's Unlock 1Password opens its popup"
    skipok=$(grep '^SKIP ' "$log" | grep -cF "$unlock")
    echo "== op-real: PASS $n FAIL $reds SKIP $k (documented Unlock SKIP $skipok)"
    grep '^SKIP ' "$log"
    if [ "$k" -eq 1 ] && [ "$skipok" -eq 1 ]; then want=45; elif [ "$k" -eq 0 ] && grep '^PASS ' "$log" | grep -qF "$unlock"; then want=46; else want=x; fi
    [ "${reds:-0}" -eq 0 ] && [ "$want" != x ] && [ "${n:-0}" -ge "$want" ] || { echo "onepassword: not 45/0 + 1 documented SKIP (PASS $n FAIL $reds SKIP $k)"; rc=1; }
    for s in "no extensions: with Airc's passwords on, the saved login fills on page load" "no extensions: with them off, the saved login isn't filled on page load" \
      "1Password installed: with Airc's passwords on, the saved login fills on page load" "1Password installed: with them off, the saved login isn't filled on page load" \
      "1Password and Proton Pass installed: with Airc's passwords on, the saved login fills on page load" "1Password and Proton Pass installed: with them off, the saved login isn't filled on page load"; do
      grep '^PASS ' "$log" | grep -qF "$s" || { echo "onepassword: no PASS for $s"; rc=1; }
    done
  else
    [ $r -eq 0 ] && ! grep -q -E '^(FAIL|ENGINE-FAIL)' "$log" && [ "$(grep -c '^PASS ' "$log")" -gt 0 ] || rc=1
  fi
}
# release088 (release045 lesson): op-real runs from attempt 1 with op-unc-rerun.sh's capture, a log stream and a 0.2 s
# UserNotificationCenter ps sampler. 9ca8d0a4 (platform-only passkey request) is in this cut: a UNC now is a real finding.
ev=build/unc-evidence-r1; rm -rf $ev; mkdir -p $ev
log stream --info --style compact > $ev/log-stream.txt 2>&1 & lp=$!
( while :; do ps -axo pid=,ppid=,lstart=,command= | grep -i '[U]serNotificationCenter' | sed "s/^/$(date -u +%T.%N | cut -c1-12) /" >> $ev/unc-ps.txt; sleep 0.2; done ) & sp=$!
run chromium onepassword op-real
sleep 5; kill $sp $lp 2>/dev/null; wait $sp $lp 2>/dev/null
touch $ev/unc-ps.txt; echo "== UNC sampler lines: $(grep -c . $ev/unc-ps.txt)"; head -3 $ev/unc-ps.txt
[ -s $ev/unc-ps.txt ] && { echo "onepassword: UserNotificationCenter seen on attempt 1 (real finding)"; rc=1; }
grep -E 'TCCAccessRequest|kTCCService|UserNotificationCenter' $ev/log-stream.txt | grep -v 'grep' | head -20 > $ev/tcc-lines.txt
# release088: essential set only (brief): op-real's fill-on-load; p09b/pwmanager/p09/p20c are not rerun.
exit $rc
