#!/bin/bash
# release088: release074's agents-smoke.sh split by group for smokes.py --groups (one call per bespoke group).
#   group.sh <name>...   names: launchtimeline agentspike parityfedcm paritypagebubbles paritycontextmenu essentials callnotes agentux
#   settingsux sidebar profile sync chromeaccept onepassword diaimport guard oauthapps.  rc 0 = PASS.
set -uo pipefail
SEL=" $* "
want(){ [[ "$SEL" == *" $1 "* ]]; }
out=@@OUT@@
status=@@STATUS@@
while [[ -e $status/quiet-pending || -e $status/relink-pending ]]; do sleep 30; done   # release088: wait, never a red
[[ $(cat $out/gate.exit) == 0 ]] || exit 1
until ssh -n buildmac 'test ! -e /tmp/owner-ui-hold.state || test "$(cat /tmp/owner-ui-hold.state)" = released'; do sleep 60; done
scp -q $out/agents-run-script.sh buildmac:arcfork/work/@@AGENT@@/agents-run-script.sh
scp -q $out/incident-watch.py buildmac:arcfork/work/@@AGENT@@/incident-watch.py
rc=0
SETTINGSUX_DIRS=""; CA_DIRS=""
if want agentspike; then
# release088: agentspike on BOTH engines with 53e36105's security cases (AgentsCheck): an unknown script is asked, an
# approved one isn't, a spoof claiming its name is asked and Don't Allow opens no window, edited and second python3
# scripts are asked, inline code is asked every time. mcpfeedback ran it posted, open -g (C 114/0, W 110/0).
rc2=0
for e in chromium webkit; do
  ssh buildmac "cd ~/arcfork/work/@@AGENT@@ && rm -rf build/alert-watch-agentspike-$e && LIMIT=600 caffeinate -d -i python3 incident-watch.py build/alert-watch-agentspike-$e bash agents-run-script.sh $e r1 agentspike" </dev/null >> $out/agentspike-smoke.log 2>&1 || rc2=1
  mkdir -p $out/agentspike-smoke/$e
  rsync -az --exclude=home --exclude=Data buildmac:arcfork/work/@@AGENT@@/build/runs/r028-agentspike-$e-r1/out/ $out/agentspike-smoke/$e/
  rsync -az buildmac:arcfork/work/@@AGENT@@/build/alert-watch-agentspike-$e/ $out/agentspike-smoke/$e-alert-watch/
  for s in 'an approved script connects without asking' "Don't Allow: no window opened" 'an approved script that changed is asked again' "another python3 script with the same name is asked" 'inline code is asked again on its next connection' "answers kept under the old shared keys"; do
    [[ $(grep '^PASS ' $out/agentspike-smoke/$e/log.txt | grep -cF -- "$s") -ge 1 ]] || { echo "agentspike $e: no PASS for: $s" >> $out/agentspike-smoke.log; rc2=1; }
  done
  # release088 (release061 lesson + brief): EVERY FAIL line counts, not only the named security cases, and the PASS
  # count must reach 0.1.75's (C 143+1 = 144, W 138). A red here is NOT a simple flake: ASK the lead with the line.
  want=144; [[ $e == webkit ]] && want=138
  np=$(grep -c '^PASS ' $out/agentspike-smoke/$e/log.txt 2>/dev/null); nf=$(grep -cE '^(FAIL|FAIL-ENV|ENGINE-FAIL)' $out/agentspike-smoke/$e/log.txt 2>/dev/null)
  echo "agentspike $e: ${np:-0} PASS (want >= $want), ${nf:-0} FAIL" >> $out/agentspike-smoke.log
  grep -E '^(FAIL|FAIL-ENV|ENGINE-FAIL)' $out/agentspike-smoke/$e/log.txt >> $out/agentspike-smoke.log 2>/dev/null
  [[ ${np:-0} -ge $want && ${nf:-0} == 0 ]] || rc2=1
done
echo $rc2 > $out/agentspike-smoke.exit
echo "$(date -u +%FT%TZ) agentspike smoke (both engines, security cases, test build) rc $rc2" >> $out/pipeline.log
[[ $rc2 == 0 ]] || rc=$rc2
fi
if want launchtimeline; then
# release088 (brief item 3, HEADLINE): launchfix fee6c3ac's guarantee "rules before the first request", as launchfix ran it
# (run/checks.sh, open -g, one launch each): --script launchtimeline WebKit + Chromium plain and with
# AIRC_LINKLAUNCH_SLOW_RULES=3 (13/0 each), Chromium hybrid AIRC_LAF_HYBRID=1 plain and + AIRC_LAF_SLOW_WEBKIT_RULES=3
# (16/0 each). Every FAIL counts; both rule-order PASS lines must be there in every run.
rc9=0; : > $out/launchtimeline-smoke.log
for spec in "webkit r1 13" "webkit slow 13 AIRC_LINKLAUNCH_SLOW_RULES=3" "chromium r1 13" "chromium slow 13 AIRC_LINKLAUNCH_SLOW_RULES=3" \
            "chromium hybrid 16 AIRC_LAF_HYBRID=1" "chromium hybridslow 16 AIRC_LAF_HYBRID=1 AIRC_LAF_SLOW_WEBKIT_RULES=3"; do
  set -- $spec; e=$1 run=$2 want=$3; oe=${4:-}; oe2=${5:-}
  ssh buildmac "cd ~/arcfork/work/@@AGENT@@ && rm -rf build/alert-watch-launchtimeline-$e-$run && OPEN_ENV='$oe' OPEN_ENV2='$oe2' LIMIT=300 caffeinate -d -i python3 incident-watch.py build/alert-watch-launchtimeline-$e-$run bash agents-run-script.sh $e $run launchtimeline" </dev/null >> $out/launchtimeline-smoke.log 2>&1 || rc9=1
  d=$out/launchtimeline-smoke/$e-$run; mkdir -p $d
  rsync -az --exclude=home --exclude=Data buildmac:arcfork/work/@@AGENT@@/build/runs/r028-launchtimeline-$e-$run/out/ $d/
  rsync -az buildmac:arcfork/work/@@AGENT@@/build/alert-watch-launchtimeline-$e-$run/ $d-alert-watch/
  np=$(grep -c '^PASS ' $d/log.txt 2>/dev/null); nf=$(grep -cE '^(FAIL|FAIL-ENV|ENGINE-FAIL)' $d/log.txt 2>/dev/null)
  echo "launchtimeline $e $run ${oe:+$oe }${oe2}: ${np:-0} PASS (want >= $want), ${nf:-0} FAIL" >> $out/launchtimeline-smoke.log
  grep -E '^(FAIL|FAIL-ENV|ENGINE-FAIL)' $d/log.txt >> $out/launchtimeline-smoke.log 2>/dev/null
  for s in 'came after its rules were in force' 'no page existed in a profile before its blocking rules were ready'; do
    grep '^PASS ' $d/log.txt 2>/dev/null | grep -qF -- "$s" || { echo "launchtimeline $e $run: no PASS for: $s" >> $out/launchtimeline-smoke.log; rc9=1; }
  done
  [[ ${np:-0} -ge $want && ${nf:-0} == 0 ]] || rc9=1
done
echo $rc9 > $out/launchtimeline-smoke.exit
echo "$(date -u +%FT%TZ) launchtimeline smoke (C+W plain/slow-rules, C hybrid plain/slow, test build) rc $rc9: $(grep -E '^launchtimeline .* PASS' $out/launchtimeline-smoke.log | sed 's/^launchtimeline //; s/ (want[^)]*)//' | tr '\n' ';')" >> $out/pipeline.log
[[ $rc9 == 0 ]] || rc=$rc9
fi
if want parityfedcm; then
# release088: parityfedcm with FedCM back ON (fa9f87a3, engine b12c5841): the real loading dialog, account chooser and
# passive bubble over the page, in front (FG=1). The signed build gets fedcm-smoke.py (account chooser, no crash).
ssh buildmac 'cd ~/arcfork/work/@@AGENT@@ && rm -rf build/alert-watch-fedcm && FG=1 caffeinate -d -i python3 incident-watch.py build/alert-watch-fedcm bash agents-run-script.sh chromium r1 parityfedcm' </dev/null > $out/parityfedcm-smoke.log 2>&1
rc3=$?; echo $rc3 > $out/parityfedcm-smoke.exit
mkdir -p $out/parityfedcm-smoke
rsync -az --exclude=home --exclude=Data buildmac:arcfork/work/@@AGENT@@/build/runs/r028-parityfedcm-chromium-r1/out/ $out/parityfedcm-smoke/out/
rsync -az buildmac:arcfork/work/@@AGENT@@/build/alert-watch-fedcm/ $out/parityfedcm-smoke/alert-watch/
echo "$(date -u +%FT%TZ) parityfedcm smoke (chromium, test build) rc $rc3" >> $out/pipeline.log
[[ $rc3 == 0 ]] || rc=$rc3
fi
if want paritypagebubbles; then
# release088: paritypagebubbles (dialogfix) on the test build, engine test gate, in front.
scp -q $out/pagebubbles-remote.sh buildmac:arcfork/work/@@AGENT@@/pagebubbles-remote.sh
ssh buildmac 'cd ~/arcfork/work/@@AGENT@@ && rm -rf build/alert-watch-pagebubbles && caffeinate -d -i python3 incident-watch.py build/alert-watch-pagebubbles bash pagebubbles-remote.sh' </dev/null > $out/paritypagebubbles-smoke.log 2>&1
rc4=$?; echo $rc4 > $out/paritypagebubbles-smoke.exit
mkdir -p $out/paritypagebubbles-smoke
rsync -az --exclude=home --exclude=Data buildmac:arcfork/work/@@AGENT@@/build/runs/r028-paritypagebubbles-chromium-r1/out/ $out/paritypagebubbles-smoke/out/
rsync -az buildmac:arcfork/work/@@AGENT@@/build/alert-watch-pagebubbles/ $out/paritypagebubbles-smoke/alert-watch/
echo "$(date -u +%FT%TZ) paritypagebubbles smoke (chromium, test build, gate) rc $rc4" >> $out/pipeline.log
[[ $rc4 == 0 ]] || rc=$rc4
fi
if want paritycontextmenu; then
# release088: paritycontextmenu on the official engine (dialogfix's ctxgate: Chromium, engine test gate, contextMenu hook).
scp -q $out/ctxmenu-remote.sh buildmac:arcfork/work/@@AGENT@@/ctxmenu-remote.sh
ssh buildmac 'cd ~/arcfork/work/@@AGENT@@ && rm -rf build/alert-watch-ctxmenu && caffeinate -d -i python3 incident-watch.py build/alert-watch-ctxmenu bash ctxmenu-remote.sh' </dev/null > $out/paritycontextmenu-smoke.log 2>&1
rc8=$?; echo $rc8 > $out/paritycontextmenu-smoke.exit
mkdir -p $out/paritycontextmenu-smoke
rsync -az --exclude=home --exclude=Data buildmac:arcfork/work/@@AGENT@@/build/runs/r028-paritycontextmenu-chromium-r1/out/ $out/paritycontextmenu-smoke/out/
rsync -az buildmac:arcfork/work/@@AGENT@@/build/alert-watch-ctxmenu/ $out/paritycontextmenu-smoke/alert-watch/
echo "$(date -u +%FT%TZ) paritycontextmenu smoke (chromium, test build, gate) rc $rc8" >> $out/pipeline.log
[[ $rc8 == 0 ]] || rc=$rc8
fi
if want essentials; then
# release088: darkfix (real clicks) and autodark, both engines (essentials-remote.sh).
scp -q $out/essentials-remote.sh buildmac:arcfork/work/@@AGENT@@/essentials-remote.sh
ssh buildmac 'cd ~/arcfork/work/@@AGENT@@ && rm -rf build/alert-watch-essentials && caffeinate -d -i python3 incident-watch.py build/alert-watch-essentials bash essentials-remote.sh' </dev/null > $out/essentials-smoke.log 2>&1
rc6=$?; echo $rc6 > $out/essentials-smoke.exit
mkdir -p $out/essentials-smoke
for e in chromium webkit; do for s in autodark darkfix; do
  rsync -az --exclude=home --exclude=Data buildmac:arcfork/work/@@AGENT@@/build/runs/r028-$s-$e-r1/out/ $out/essentials-smoke/$s-$e/
done; done
rsync -az buildmac:arcfork/work/@@AGENT@@/build/alert-watch-essentials/ $out/essentials-smoke/alert-watch/
echo "$(date -u +%FT%TZ) essentials smoke (darkfix real clicks, autodark, both engines, test build) rc $rc6" >> $out/pipeline.log
[[ $rc6 == 0 ]] || rc=$rc6
fi
if want callnotes; then
# release088: callnotes C with the fake Granola by path (callnotes-remote.sh).
ssh buildmac 'rm -rf ~/arcfork/work/@@AGENT@@-callnotes ~/arcfork/work/@@AGENT@@-callnotes-src && mkdir -p ~/arcfork/work/@@AGENT@@-callnotes-src'
scp -q $out/callnotes-src/* buildmac:arcfork/work/@@AGENT@@-callnotes-src/
scp -q $out/callnotes-remote.sh buildmac:arcfork/work/@@AGENT@@/callnotes-remote.sh
ssh buildmac 'cd ~/arcfork/work/@@AGENT@@ && rm -rf build/alert-watch-callnotes && caffeinate -d -i python3 incident-watch.py build/alert-watch-callnotes bash callnotes-remote.sh' </dev/null > $out/callnotes-smoke.log 2>&1
rc10=$?; echo $rc10 > $out/callnotes-smoke.exit
mkdir -p $out/callnotes-smoke
rsync -az --exclude=home buildmac:arcfork/work/@@AGENT@@-callnotes/ $out/callnotes-smoke/
rsync -az buildmac:arcfork/work/@@AGENT@@/build/alert-watch-callnotes/ $out/callnotes-smoke/alert-watch/
echo "$(date -u +%FT%TZ) callnotes smoke (chromium, fake Granola by path, test build) rc $rc10" >> $out/pipeline.log
[[ $rc10 == 0 ]] || rc=$rc10
fi
UXG=""; for g in agentux settingsux sidebar; do want $g && UXG="$UXG $g"; done
# release088 (lead 04:38Z): agentuxw = agentux on WebKit without agentpane real (0.1.75 tail's unrun remainder).
UXENV=""; want agentuxw && { UXG="$UXG agentux"; UXENV="AGENTUX_ENGINES=webkit AGENTUX_SKIP_REAL=1"; }
if [[ -n $UXG ]]; then
# release088: 0.1.76's features on the test build, each group inside the UserNotificationCenter watcher.
for grp in $UXG; do
  scp -q $out/$grp-remote.sh buildmac:arcfork/work/@@AGENT@@/$grp-remote.sh
  if [[ -e $out/known-agentpane-posted ]]; then ssh -n buildmac 'touch ~/arcfork/work/@@AGENT@@/known-agentpane-posted'; else ssh -n buildmac 'rm -f ~/arcfork/work/@@AGENT@@/known-agentpane-posted'; fi
  ev=""; [[ $grp == agentux ]] && ev=$UXENV
  ssh buildmac "cd ~/arcfork/work/@@AGENT@@ && rm -rf build/alert-watch-$grp && caffeinate -d -i python3 incident-watch.py build/alert-watch-$grp ${ev:+env $ev} bash $grp-remote.sh" </dev/null > $out/$grp-smoke.log 2>&1
  r=$?; echo $r > $out/$grp-smoke.exit
  mkdir -p $out/$grp-smoke
  rsync -az buildmac:arcfork/work/@@AGENT@@/build/alert-watch-$grp/ $out/$grp-smoke/alert-watch/
  echo "$(date -u +%FT%TZ) $grp smoke (both engines, test build) rc $r" >> $out/pipeline.log
  [[ $r == 0 ]] || rc=$r
done
NEWDIRS=""
for e in chromium webkit; do
  for d in agentpane-$e-real agentpane-$e-posted agentpanel-$e-r1 parityagentrows-$e-r1 agentlights-$e-fg agentlights-$e-posted quotecopy-$e-real feedbackbtn-$e-real paritysmallgaps-$e-real littlearcstage-$e-real settingsux-$e-r1 parityprefs-$e-r1 sidebarpolish-$e-r1; do
    g=agentux; [[ $d == settingsux* || $d == parityprefs* || $d == sidebarpolish* ]] && g=settingsux
    [[ $d == quotecopy* || $d == feedbackbtn* || $d == paritysmallgaps* || $d == littlearcstage* ]] && g=sidebar
    [[ " $UXG " == *" $g "* ]] || continue
    [[ -n $UXENV && $g == agentux && ( $e == chromium || $d == agentpane-$e-real ) ]] && continue   # release088: agentuxw
    rsync -az --exclude=home --exclude=Data buildmac:arcfork/work/@@AGENT@@/build/runs/r028-$d/out/ $out/$g-smoke/$d/
    [[ $d == littlearcstage* ]] || NEWDIRS="$NEWDIRS $g-smoke/$d"   # release088: littlearcstage is judged in sidebar-remote.sh (known open ⌘` FAILs)
  done
done
SETTINGSUX_DIRS="$NEWDIRS"
fi
if want profile; then
# release088 (brief): profilejourney (C 46/0, W 45/0), profilesignin write+relaunch (C 63+14, W 62+14) and importux
# (54/0 each) as profilejourney ran them (its check2.py: dedicated session, real clicks + keys, loopback identity fixture).
bash $out/profile-smoke.sh < /dev/null; rcp=$?
[[ $rcp == 0 ]] || rc=$rcp
fi
if want sync; then
# release088 (0.1.76, syncbackup ea12307a): icloudsync 43/0, boostsync 26/0, settingssync 19/0 per engine, as syncbackup
# ran them (sync-smoke.sh). A red here is this release's change: NOT a simple flake, ask the lead.
bash $out/sync-smoke.sh < /dev/null; rcs=$?
[[ $rcs == 0 ]] || rc=$rcs
fi
if want chromeaccept; then
# release088 (brief): chromeaccept's new checks once on Chromium (chromeaccept-remote.sh): isolation across a restart,
# crash recovery, PDF, IME. chromeaccept ran C chromeaccept + write/read green (isolation 19/19).
scp -q $out/chromeaccept-remote.sh $out/ca-ips.py buildmac:arcfork/work/@@AGENT@@/
ssh buildmac 'cd ~/arcfork/work/@@AGENT@@ && rm -rf build/alert-watch-chromeaccept && caffeinate -d -i python3 incident-watch.py build/alert-watch-chromeaccept bash chromeaccept-remote.sh' </dev/null > $out/chromeaccept-smoke.log 2>&1
rc11=$?; echo $rc11 > $out/chromeaccept-smoke.exit
mkdir -p $out/chromeaccept-smoke
for d in chromeaccept chromeaccept-write chromeaccept-read; do
  rsync -az --exclude=home --exclude=Data --exclude=Chromium --exclude='Profile *' buildmac:arcfork/work/@@AGENT@@/build/runs/r028-$d-chromium-r1/out/ $out/chromeaccept-smoke/$d/
  CA_DIRS="${CA_DIRS:-} chromeaccept-smoke/$d"
done
rsync -az buildmac:arcfork/work/@@AGENT@@/build/alert-watch-chromeaccept/ $out/chromeaccept-smoke/alert-watch/
rsync -az buildmac:arcfork/work/@@AGENT@@/build/chromeaccept-ips/ $out/chromeaccept-smoke/ips/ 2>/dev/null
echo "$(date -u +%FT%TZ) chromeaccept smoke (chromium: crash recovery, PDF, IME, isolation write/read, test build) rc $rc11" >> $out/pipeline.log
[[ $rc11 == 0 ]] || rc=$rc11
fi
if want onepassword; then
# release088: op-real (onepassword-remote.sh): the 6 fill-on-load cases must pass; the known Unlock-card red is the only one allowed.
# release088 (release053 lesson): copy the op-real fixtures first.
rsync -az @@TOOLS@@/releasekit/opfixtures/ buildmac:arcfork/work/@@AGENT@@-opfixtures/
scp -q $out/onepassword-remote.sh $out/op-run-one.py buildmac:arcfork/work/@@AGENT@@/
ssh buildmac 'cd ~/arcfork/work/@@AGENT@@ && rm -rf build/alert-watch-onepassword build/evidence/r1 && caffeinate -d -i python3 incident-watch.py build/alert-watch-onepassword bash onepassword-remote.sh' </dev/null > $out/onepassword-smoke.log 2>&1
rc7=$?; echo $rc7 > $out/onepassword-smoke.exit
mkdir -p $out/onepassword-smoke
rsync -az --exclude=data --exclude='hosts-*' buildmac:arcfork/work/@@AGENT@@/build/evidence/r1/ $out/onepassword-smoke/
rsync -az buildmac:arcfork/work/@@AGENT@@/build/alert-watch-onepassword/ $out/onepassword-smoke/alert-watch/
echo "$(date -u +%FT%TZ) onepassword smoke (op-real fill-on-load, test build) rc $rc7" >> $out/pipeline.log
[[ $rc7 == 0 ]] || rc=$rc7
fi
if want diaimport; then
rsync -az --exclude=log-stream.txt buildmac:arcfork/work/@@AGENT@@/build/unc-evidence-r1/ $out/onepassword-smoke/unc-evidence/
# release088: diaimport C (0.1.51's headline): --script diaimport on Chromium with diaimport's own checks.sh (strict UI
# lock, dedicated session, in front with real clicks, a scratch keychain made and deleted there; never the login
# keychain). diaimport ran C 18/0.
scp -q $out/diaimport-checks.sh buildmac:arcfork/work/@@AGENT@@/diaimport-checks.sh
ssh buildmac 'cd ~/arcfork/work/@@AGENT@@ && rm -rf ~/arcfork/work/@@AGENT@@-diaevidence build/alert-watch-diaimport && ENGINES="chromium" caffeinate -d -i python3 incident-watch.py build/alert-watch-diaimport bash diaimport-checks.sh ~/arcfork/work/@@AGENT@@ r1 diaimport' </dev/null > $out/diaimport-smoke.log 2>&1
rc9=$?; echo $rc9 > $out/diaimport-smoke.exit
mkdir -p $out/diaimport-smoke
rsync -az --exclude=home buildmac:arcfork/work/@@AGENT@@-diaevidence/r1/ $out/diaimport-smoke/
rsync -az buildmac:arcfork/work/@@AGENT@@/build/alert-watch-diaimport/ $out/diaimport-smoke/alert-watch/
for want in "chromium/diaimport 18"; do
  read -r d n <<< "$want"; got=$(grep -c '^PASS' $out/diaimport-smoke/$d/log.txt 2>/dev/null)
  [[ ${got:-0} -ge $n ]] || { echo "$d: ${got:-0} PASS, expected $n" >> $out/diaimport-smoke.log; rc9=1; }
done
grep -q 'WARNING: UserNotificationCenter' $out/diaimport-smoke.log && { echo "UNC during diaimport checks" >> $out/diaimport-smoke.log; rc9=1; }
echo "$(date -u +%FT%TZ) diaimport smoke (diaimport chromium, real clicks, scratch keychain, test build) rc $rc9" >> $out/pipeline.log
[[ $rc9 == 0 ]] || rc=$rc9
fi
if want guard; then
# release088 (brief): the Safe Storage guard (safestorage-file 51/0, -scratch 25/0, promptwatch), chromeaccept's Safe
# Storage case (0.1.75's framework writes, the cut's reads) and arcimport3 (guard-smoke.sh).
bash $out/guard-smoke.sh < /dev/null; rcg=$?
[[ $rcg == 0 ]] || rc=$rcg
fi
if want oauthapps; then
# release088 (brief): oauthapps (desktop-app sign-in, 0.1.76's headline) on both engines, real + posted + cold, and its
# regressions (routing, parityfedcm W, prompts C), inside the UserNotificationCenter watcher's evidence (none needed:
# the fake app is ours; no AppleEvents).
bash $out/oauthapps-smoke.sh < /dev/null; rco=$?
[[ $rco == 0 ]] || rc=$rco
fi
# release088: every Debug check above must have PASS lines and no FAIL/FAIL-ENV (exit 0 alone isn't enough).
for d in diaimport-smoke/chromium/diaimport agentspike-smoke/chromium agentspike-smoke/webkit parityfedcm-smoke/out paritypagebubbles-smoke/out paritycontextmenu-smoke/out essentials-smoke/autodark-chromium essentials-smoke/autodark-webkit essentials-smoke/darkfix-chromium essentials-smoke/darkfix-webkit callnotes-smoke/installed/chromium/callnotes ${SETTINGSUX_DIRS:-} ${CA_DIRS:-}; do
  case $d in *-smoke/*) g=${d%%-smoke/*}; [[ $g == agentux || $g == settingsux || $g == sidebar ]] || want $g || continue;; esac
  # release088: the agentpane posted known line (lead ruling, see agentux-remote.sh) is the only allowed FAIL there.
  if [[ $d == *agentpane-*-posted && -e $out/known-agentpane-posted ]]; then
    ZG_ALLOW='to the end (“(fake model: script ended)”)' python3 $out/zero-guard.py log $out/$d >> $out/pipeline.log 2>&1 || rc=1; continue; fi
  python3 $out/zero-guard.py log $out/$d >> $out/pipeline.log 2>&1 || rc=1   # release088: 0 PASS lines = FAIL
done
echo $rc > $out/group-$(echo $* | tr " " "+").exit
echo "$(date -u +%FT%TZ) groups $* rc $rc" >> $out/pipeline.log
exit $rc
