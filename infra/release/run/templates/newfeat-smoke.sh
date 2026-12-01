#!/bin/bash
# release088: 0.1.76's features on the cut's test build, as their agents ran them: devtools (real input; C 41, W 25),
# devtoolscommands (real; C 87, W 74), parityp20d (bg; C 56, W 65), agentpane2 posted (72) and real (73) per engine,
# idlecpu per engine in front (a declared timing run: status/timing-run). Each needs >= the agent's PASS count and no FAIL.
set -uo pipefail
out=@@OUT@@; s=@@STATUS@@
scp -q $out/nf-check.sh $out/agents-run-script.sh buildmac:arcfork/work/@@AGENT@@/
mkdir -p $out/newfeat-smoke; : > $out/newfeat-smoke.log
rc=0
# release088: scripts that run through agents-run-script.sh (posted/real); freeze.sh may add more via extra-runner.txt.
AGENTS_RUNNER=" agentpane2 agenttasks agentlong agentpane agentrecall agentrecall-relaunch agentmain shortcuts $(cat $out/extra-runner.txt 2>/dev/null) "
run() { # engine script mode expected limit [tag]
  local e=$1 sc=$2 m=$3 want=$4 lim=$5 tag=${6:-} r=75 tr=0
  for attempt in $(seq 1 15); do
    while [[ -e $s/quiet-pending || -e $s/relink-pending ]]; do sleep 30; done
    ssh -n buildmac 'test ! -e /tmp/owner-ui-hold.state || test "$(cat /tmp/owner-ui-hold.state)" = released' || { sleep 120; continue; }
    if [[ $sc == idlecpu || $sc == cbperf ]]; then
      until ( set -o noclobber; echo "@@AGENT@@ pid=$$ $sc $e" > $s/timing-run ) 2>/dev/null; do sleep 30; done
      tr=1; echo "load $(ssh -n buildmac sysctl -n vm.loadavg)" >> $out/newfeat-smoke.log; sleep 10
      # release088 (lead 2026-11-20 00:20): start only at 1-min load < 8, waiting up to 15 min under timing-run;
      # otherwise "not measured (load)", not a red.
      lw=0; l1=99
      # release088 (brief): idlecpu also needs the agent build lock free (tidypolish's idlecpu was voided by a build).
      bl() { [[ $sc != idlecpu ]] || flock -n @@STATUS@@/.agent-build.lock true; }
      while :; do l1=$(ssh -n buildmac sysctl -n vm.loadavg | awk '{print $2}'); awk -v l="$l1" 'BEGIN{exit !(l<8)}' && bl && break
        [[ $lw -ge 900 ]] && break; sleep 30; lw=$((lw+30)); done
      if ! { awk -v l="$l1" 'BEGIN{exit !(l<8)}' && bl; }; then
        grep -q "^@@AGENT@@ pid=$$ " $s/timing-run 2>/dev/null && rm -f $s/timing-run; tr=0
        LASTV=NOTMEASURED; echo "$(date -u +%FT%TZ) newfeat $e $sc $m$tag: not measured (load $l1 >= 8 after 15 min)" | tee -a $out/newfeat-smoke.log >> $out/pipeline.log
        return 0
      fi
      echo "load gate passed: 1-min $l1 after $lw s" >> $out/newfeat-smoke.log
    fi
    if [[ $AGENTS_RUNNER == *" $sc "* ]]; then
      if [[ $m == real ]]; then ssh -n buildmac "cd ~/arcfork/work/@@AGENT@@ && ${DATA:+DATA=$DATA} ${OE:+OPEN_ENV=$OE} ${OE2:+OPEN_ENV2=$OE2} LIMIT=$lim FG=1 bash agents-run-script.sh $e real $sc" >> $out/newfeat-smoke.log 2>&1; r=$?
      else ssh -n buildmac "cd ~/arcfork/work/@@AGENT@@ && ${DATA:+DATA=$DATA} ${OE:+OPEN_ENV=$OE} ${OE2:+OPEN_ENV2=$OE2} LIMIT=$lim bash agents-run-script.sh $e posted $sc" >> $out/newfeat-smoke.log 2>&1; r=$?; fi
    else
      ssh -n buildmac "${NF:+NF_ENV='$NF'} bash ~/arcfork/work/@@AGENT@@/nf-check.sh $e $sc $m $lim $tag" >> $out/newfeat-smoke.log 2>&1; r=$?
      # pipcheck: a real-click run leaves the HID busy; the next check's owner-idle guard (120 s) would SKIP.
      [[ $r != 75 && ( $m == pfg || $m == tfg || $m == real ) ]] && sleep 130
    fi
    if [[ $sc == idlecpu && $r != 75 ]] && ! flock -n @@STATUS@@/.agent-build.lock true; then
      echo "$(date -u +%FT%TZ) newfeat $e $sc: a build holds the lock at the end: run void, not measured (load)" | tee -a $out/newfeat-smoke.log >> $out/pipeline.log; VOID=1
    fi
    [[ $tr == 1 ]] && { grep -q "^@@AGENT@@ pid=$$ " $s/timing-run 2>/dev/null && rm -f $s/timing-run; tr=0; }
    [[ $r != 75 ]] && break
    echo "lock refused ($e $sc $m), retry in 60 s" >> $out/newfeat-smoke.log; sleep 60
  done
  if [[ ${VOID:-0} == 1 ]]; then VOID=0; LASTV=NOTMEASURED; rsync -az --exclude=home --exclude=Chromium buildmac:arcfork/work/@@AGENT@@-nf/$e-$sc-$m$tag/ $out/newfeat-smoke/$e-$sc-$m$tag-void/; return 0; fi
  local d=$out/newfeat-smoke/$e-$sc-$m$tag
  mkdir -p $d
  if [[ $AGENTS_RUNNER == *" $sc "* ]]; then
    local run=posted; [[ $m == real ]] && run=real
    rsync -az --exclude=home --exclude=Data buildmac:arcfork/work/@@AGENT@@/build/runs/r028-$sc-$e-$run/out/ $d/
  else
    rsync -az --exclude=home --exclude=Chromium buildmac:arcfork/work/@@AGENT@@-nf/$e-$sc-$m$tag/ $d/
  fi
  local p f k
  p=$(grep -c '^PASS' $d/log.txt 2>/dev/null); f=$(grep -cE '^(FAIL|FAIL-ENV|ENGINE-FAIL)' $d/log.txt 2>/dev/null); k=$(grep -c '^SKIP' $d/log.txt 2>/dev/null)
  # release088: ALLOWENV=<regex> [ALLOWMAX=n]: FAIL-ENV lines matching it (at most n) don't count, as their agent documented.
  if [[ -n ${ALLOWENV:-} ]]; then local a; a=$(grep -E '^FAIL-ENV' $d/log.txt 2>/dev/null | grep -cE "$ALLOWENV")
    [[ $a -le ${ALLOWMAX:-0} ]] && f=$((f-a)); echo "  allowed FAIL-ENV ($ALLOWENV): $a (max ${ALLOWMAX:-0})" >> $out/newfeat-smoke.log; fi
  # release088: ALLOWFAIL=<regex> [ALLOWFMAX=n]: FAIL lines matching it exactly as their owner documented (and only with
  # the lead's OK in queue.md, recorded in REPORT.md) don't count; at most n of them.
  if [[ -n ${ALLOWFAIL:-} ]]; then local af; af=$(grep -E '^FAIL ' $d/log.txt 2>/dev/null | grep -cE "$ALLOWFAIL")
    [[ $af -le ${ALLOWFMAX:-1} ]] && f=$((f-af)); echo "  allowed FAIL ($ALLOWFAIL): $af (max ${ALLOWFMAX:-1})" >> $out/newfeat-smoke.log; fi
  local v=PASS; [[ ${p:-0} -ge $want && ${f:-0} == 0 ]] || v=FAIL
  [[ -e $d/hang.txt ]] && v=FAIL
  # release088 (lead): ganalytics' five plain-rule hosts must really run (Chromium needs --host-resolver-rules, else they
  # SKIP and zero-guard can't tell): no SKIP line at all, and a "typed <host> (a plain ||host^ rule) loads" PASS for each.
  if [[ $sc == ganalytics ]]; then local hk=0 h
    grep -q 'SKIP' $d/log.txt 2>/dev/null && { v=FAIL; echo "  ganalytics $e: SKIP line(s): $(grep 'SKIP' $d/log.txt | head -2 | cut -c1-160)" >> $out/newfeat-smoke.log; }
    for h in sentrymagic.com clarity.ms abilityscale.com abjectattempt.com aboutcorgis.com; do
      grep -qF "PASS ganalytics $e: typed $h (a plain ||host^ rule) loads" $d/log.txt 2>/dev/null && hk=$((hk+1)); done
    [[ $hk == 5 ]] || v=FAIL; echo "  ganalytics $e: plain-rule hosts proven $hk/5" >> $out/newfeat-smoke.log
  fi
  # release088 (brief): cbperf's first key must PASS (fixed in 0.1.75); the median is recorded (known since 0.1.74,
  # lead ruling 2026-11-21 02:25). Any other FAIL line, or a missing first-key PASS, is red.
  if [[ $sc == cbperf ]]; then
    local fk; fk=$(grep -c '^PASS cbperf: first keystroke' $d/log.txt 2>/dev/null)
    local other; other=$(grep -E '^(FAIL|FAIL-ENV|ENGINE-FAIL)' $d/log.txt 2>/dev/null | grep -vc '^FAIL cbperf: median keystroke')
    v=PASS; [[ ${p:-0} -ge $want && ${fk:-0} -ge 1 && ${other:-0} == 0 && ! -e $d/hang.txt ]] || v=FAIL
  fi
  [[ $v == FAIL && ${NORC:-0} != 1 ]] && rc=1
  [[ $sc == cbperf ]] && { echo "  load $(head -1 $d/runner.txt 2>/dev/null); budgets: $(grep -E '^(PASS|FAIL) cbperf: (first|median) keystroke' $d/log.txt | tr '\n' ' ')" | tee -a $out/newfeat-smoke.log >> $out/pipeline.log; }
  LASTV=$v; echo "$(date -u +%FT%TZ) newfeat $e $sc $m$tag: PASS ${p:-0} (want >= $want) FAIL ${f:-0} SKIP ${k:-0} rc $r -> $v" | tee -a $out/newfeat-smoke.log >> $out/pipeline.log
}
run chromium devtools real 41 330
run webkit devtools real 25 330
run chromium devtoolscommands real 87 330
run webkit devtoolscommands real 74 330
run chromium parityp20d bg 56 330
run webkit parityp20d bg 65 330
# release088: sidebarchrome 682bcb47 moved ✦ to the toolbar row (agentpane2 posted 102/0, real 103/0); agentux2 4260e1d9 grew agentpane2 (the ✦ button with real clicks, Connect in all 3 paths, key path with
# FakeModelServer, hint once, dot, menu): agentux2 ran real 100/0, posted 99/0.
# release088: agentux3 (a2c59a53, 481191f8, 703a5cae, DONE 12:25Z) added flicker + needs-you cases to agentpane2.
# As agentux3 ran them: AIRC_AGENTPANE2_ONLY=flicker,needsyou posted 93/0 both engines; the full agentpane2 with real
# input 194/0 both engines, with its documented FAIL-ENV (covered points, then posted: the toast's Show, the task's
# Agents row, the ✦ in full screen; max 3). Full posted: at least sidebarchrome's 102, 0 FAIL.
# release088 (brief): fe1d93f6 fixes AgentFixCheck's route setup (task in A, A key asserted: +2 checks), so the full
# posted run must now be all green: 0.1.75 had 206 assertions per engine (C 203/3, W 205/1, the 'records A' and Dock
# badge reds were this setup); want >= 206 and 0 FAIL, including 'the pane task in A records A' and the Dock badge.
for e in chromium webkit; do
  run $e agentpane2 posted 209 900  # release088: 209/0 on agentmainfix's build 7 (208 in 0.1.75)
  OE=AIRC_AGENTPANE2_ONLY=flicker,needsyou run $e agentpane2 posted 93 600 -ux3
  ALLOWENV="isn't on top at its place \(window #[0-9]+ there, ours #[0-9]+\); posted" ALLOWMAX=3 run $e agentpane2 real 223 900  # release088: agentmainfix 223/0 (+1 FAIL-ENV: the session console covers the Agents row)
done
# release088 (brief): cardflicker 88e3c154 (live card opts its page into patch 042): the flicker case at 60 Hz pictures,
# posted + real, both engines, as cardflicker's xf runs (AIRC_AGENTPANE2_ONLY=flicker, AIRC_FLICKER_HZ=60: posted 8/0,
# real 9/0, 0 blank in each). A Chromium blank here is this release's change: NOT a simple flake, ask the lead.
for e in chromium webkit; do
  OE=AIRC_AGENTPANE2_ONLY=flicker OE2=AIRC_FLICKER_HZ=60 run $e agentpane2 posted 8 600 -flicker60
  OE=AIRC_AGENTPANE2_ONLY=flicker OE2=AIRC_FLICKER_HZ=60 run $e agentpane2 real 9 600 -flicker60
done
run chromium idlecpu front 1 800
run webkit idlecpu front 1 800
# release088: 0.1.76's features. winclose as winclose ran it (real drags/clicks/keys, both engines, 27/0); cbperf as
# cbperf3 ran it (front, declared timing run, both budgets). A red cbperf is rerun once (attempt 1 kept, tag r2) and
# the load recorded; only the rerun counts.
run chromium winclose real 27 330
# release088: fpbridge 97cde489 fairplaybridge as fpbridge ran it (Chromium, front, real clicks + keys, 27/0): EZDRM
# stream through the bridge, tray/Now Playing/media keys, failure offer, setting off by default = today's routing.
run chromium fairplaybridge fp 27 330
# release088: fpbridge 16196c16 fairplayvideo as fpbridge's final.sh ran it (Chromium, FG=1, network: Axinom's public
# CMAF vectors, clear + FairPlay cbcs; 21/0).
run chromium fairplayvideo fg 21 330
# release088: ganalytics 8679b830 (relink 14:01Z): 60/0 both engines with the fixture host rules (C). Older: ganalytics as ganalytics ran it (open -g, real
# network, both engines; landed build 47/2 + 47/2, the 2 fixed by the 41e395e4 assertion change: want >= 47, 0 FAIL);
# parityp20c under the engine test gate (ganalytics' regress run: WK 82/0, C 87/0); fairplayua as fpbridge (C 4/0).
run chromium ganalytics bg 60 330
run webkit ganalytics bg 60 330
run chromium parityp20c gate 87 330
run webkit parityp20c gate 82 330
run chromium fairplayua bg 4 330
# release088 (brief): fpbridge 7703d21f spotifyprobe as fpbridge's spot2.sh ran it (Chromium, FG=1, real open.spotify.com
# signed out: opens in Safari's engine; forced into Chromium the offer appears; 5/0).
run chromium spotifyprobe fg 5 330
run webkit winclose real 27 330
# release088 (brief): asidepass's agenttasks on both engines, posted + real, as asidepass ran it (agents-run-script.sh,
# FG=1 for real). Landed 8679b830 (asidepass build 6): posted 64/0, real 65/0 (the extra line is the real-key "@").
# release088 (brief, agentrows 396a5882..cc0df4c9): agenttasks counts rows before/after Show all now; agentrows ran
# posted 84/0 both engines, real 85/0 both (b48f8007).
run chromium agenttasks posted 84 600
run webkit agenttasks posted 84 600
run chromium agenttasks real 85 600
run webkit agenttasks real 85 600
# release088 (brief): tidyux (1f63b176, 1fd88b6c, 8173934a) with the Tidy-by-site gate ON (2c954d60, fe1d93f6), as
# tidyux ran it (FG=1: open -g, dedicated session, real driver clicks + real ⌘Z). tidyux had 23/0 ungated; gated, case 6
# has 3 checks instead of 5: want 21. Its regressions as tidyux ran them (open -g): parityp18b 18/0 ungated -> 17 gated
# (case 1 is one check again), sidebarpolish 47, archive 16, multiselect 57, paritytodayfolders 15; both engines.
# release088 (brief): tidypolish 727959d6 as tidypolish ran it (FG=1 = tfg: dedicated session, real driver clicks/keys
# and real hover): 47/0 both engines on its final build; dialogs (Chromium, engine test gate, not --ephemeral) 21/0.
for e in chromium webkit; do run $e tidypolish tfg 47 600; done
run chromium dialogs dgate 21 600
for e in chromium webkit; do
  run $e tidyux tfg 21 600
  run $e parityp18b bg 17 330
  run $e sidebarpolish bg 47 330
  run $e archive bg 21 330  # release088: paritygaps SET-3 cases (17597c91): C 21/0, W 21/0
  run $e multiselect bg 57 330
  run $e paritytodayfolders bg 15 330
done
# release088 (brief): agentrecall (67201daa..36b7b4b3) as agentrecall's run/suite.sh ran it: agentrecall then
# agentrecall-relaunch on one kept data folder (DATA), posted and real (FG=1), both engines. Its final build 4:
# posted 30/0 + 9/0, real 31/0 + 10/0 on both engines.
for e in chromium webkit; do
  for m in posted real; do
    ssh -n buildmac "rm -rf ~/arcfork/work/@@AGENT@@/build/runs/recall-data-$e-$m ~/arcfork/work/@@AGENT@@/build/runs/recall-data-$e-$m-home; mkdir -p ~/arcfork/work/@@AGENT@@/build/runs/recall-data-$e-$m"
    w1=30; w2=9; [[ $m == real ]] && { w1=31; w2=10; }
    DATA="\$HOME/arcfork/work/@@AGENT@@/build/runs/recall-data-$e-$m" run $e agentrecall $m $w1 600
    DATA="\$HOME/arcfork/work/@@AGENT@@/build/runs/recall-data-$e-$m" run $e agentrecall-relaunch $m $w2 600
  done
done
# release088 (brief, review21 18e1b631): Peek's ⌘Z reopen is checked by PeekCheck inside --script events (Chromium
# only; ~239-259 PASS in earlier runs): front, dedicated session, no driver input (as eventsfront). want >= 200, 0 FAIL.
run chromium events fg 200 600
# release088 (brief, 0.1.76's features): arctextures (4cc80471..759e3963) as arctextures ran them (open -g, posted, both
# engines, 0 FAIL): paritytextures 29, importux 53, themeparity 29, managespaces 17 (spaceswitch: 17/0 too).
# sidebarpolish / multiselect / paritytodayfolders run above (tidyux block).
for e in chromium webkit; do
  run $e paritytextures bg 32 600  # release088: grainmatch 742de9fa adds grain cases (zero-guard 32; 32/0 both engines)
  run $e importux bg 53 600
  run $e themeparity bg 29 600
  run $e managespaces bg 17 600
done
# release088 (brief): watchfix ed942104 (Watch across Stop/Continue) as watchfix ran watchlong: agentpane2 harness,
# OPEN_ENV=AIRC_AGENTPANE2_ONLY=watchlong, FG=1 (real); C 8/0 x3, W 8/0 x2. A red here is this release's change.
for e in chromium webkit; do
  # release088 (brief + allow-watchlong): the lead APPROVED (25 Nov 21:34Z) the stale "live card shows the agent's page"
  # line (no card while the agent's page is the selected main-view tab): that exact line allowed once, want the other 6+.
  if [[ -e $out/allow-watchlong ]]; then
    OE=AIRC_AGENTPANE2_ONLY=watchlong ALLOWFAIL="^FAIL agentpane2 $e: watchlong: the live card shows the agent's page \\(0 samples, never the page\\)\$" ALLOWFMAX=1 run $e agentpane2 real 6 900 -watchlong
  else OE=AIRC_AGENTPANE2_ONLY=watchlong run $e agentpane2 real 8 900 -watchlong; fi; [[ $LASTV == FAIL ]] && touch $out/agentwatch2-red
done
# release088 (brief, signinfix c9d8cc14): --script signin with its own runner (scripts/tests/signin/run-checks.sh: strict
# UI lock, --airc-data-dir, real = dedicated session + driver clicks), both engines, real + posted. signinfix ran build 7:
# C real 27/0, W real 23/0, C posted 26/0, W posted 21/0. A red here is this release's change: ask the lead.
signin() { # engine mode want
  local e=$1 m=$2 want=$3 r=75 d=$out/newfeat-smoke/$1-signin-$2
  for attempt in $(seq 1 15); do
    while [[ -e $s/quiet-pending || -e $s/relink-pending ]]; do sleep 30; done
    ssh -n buildmac "cd ~/arcfork/work/@@AGENT@@ && LIMIT=420 bash scripts/tests/signin/run-checks.sh $e $m r1" >> $out/newfeat-smoke.log 2>&1; r=$?
    [[ $r != 75 ]] && break; echo "lock refused (signin $e $m), retry in 60 s" >> $out/newfeat-smoke.log; sleep 60
  done
  mkdir -p $d; rsync -az buildmac:arcfork/work/@@AGENT@@/build/runs/signin-$e-$m-r1/out/ $d/
  local p f v=PASS; p=$(grep -c '^PASS' $d/log.txt 2>/dev/null); f=$(grep -cE '^(FAIL|FAIL-ENV|ENGINE-FAIL)' $d/log.txt 2>/dev/null)
  [[ ${p:-0} -ge $want && ${f:-0} == 0 && $r == 0 ]] || { v=FAIL; rc=1; }
  [[ $m == real ]] && sleep 130
  LASTV=$v; echo "$(date -u +%FT%TZ) newfeat $e signin $m: PASS ${p:-0} (want >= $want) FAIL ${f:-0} rc $r -> $v" | tee -a $out/newfeat-smoke.log >> $out/pipeline.log
}
signin chromium real 27
signin webkit real 23
signin chromium posted 26
signin webkit posted 21
# release088 (0.1.76 headline, agentmainview 32795d8e..5e36c655 + agentmainfix 93c33b6c..769d0e7d): --script agentmain as
# agentmainfix's run/checks.sh ran it (its run-script.sh = agents-run-script.sh, FG=1 = real: dedicated session, UI driver
# real input), one launch per group (AIRC_AGENTMAIN_ONLY). agentmainfix build 7/8, both engines: start,switch 45/0;
# two,dark 16/0; long 9/0; parked C 7/0, W 11/0; rows 9/0. Known limit (lead 15:23Z + brief): WebKit long, ONE white
# sample at a navigation in ~1 of 2 runs ("never a white or empty main view (1 of N)"): allowed once on WebKit long only.
# Any other red here is this release's change: NOT a simple flake, ask the lead.
for e in chromium webkit; do
  wp=7; [[ $e == webkit ]] && wp=11
  OE=AIRC_AGENTMAIN_ONLY=start,switch run $e agentmain real 45 600 -startswitch
  OE=AIRC_AGENTMAIN_ONLY=two,dark run $e agentmain real 16 600 -twodark
  if [[ $e == webkit ]]; then
    OE=AIRC_AGENTMAIN_ONLY=long ALLOWFAIL='^FAIL agentmain webkit: … and at 8 per second, never a white or empty main view \(1 of [0-9]+\)$' ALLOWFMAX=1 run $e agentmain real 9 600 -long  # release088: agentblank's long has 10 checks
  else OE=AIRC_AGENTMAIN_ONLY=long run $e agentmain real 10 600 -long; fi
  OE=AIRC_AGENTMAIN_ONLY=parked run $e agentmain real $wp 600 -parked
  OE=AIRC_AGENTMAIN_ONLY=rows run $e agentmain real 9 600 -rows
done
# release088 (wkpasskeyquit 066bdd00..2e0ee42f): --script passkeyquit with its own runner (scripts/tests/passkeyquit/
# run-checks.sh: strict UI lock, exact-PID exit watch "the app exits within 3 s of the quit", zero-guard), as
# wkpasskeyquit's final2.sh ran it (g7): WebKit real REAL=1 16/0, Chromium real REAL=1 16/0, WebKit Dock quit (QUIT=ae)
# REAL=1 15/0, Chromium Dock quit 13/0, Chromium menu Quit 13/0, WebKit menu Quit + SSO sheet (GUARD=sso REAL=1) 11/0,
# WebKit Dock quit + SSO sheet (GUARD=sso REAL=1) 11/0. Then shortcuts quit (AIRC_SHORTCUTS_ONLY=quit) 4/0 both, posted.
pkq() { # engine mode want tag env...
  local e=$1 m=$2 want=$3 tag=$4 d=$out/newfeat-smoke/$1-passkeyquit-$2-$4; shift 4; local env="$*" r=75
  for attempt in $(seq 1 15); do
    while [[ -e $s/quiet-pending || -e $s/relink-pending ]]; do sleep 30; done
    ssh -n buildmac "cd ~/arcfork/work/@@AGENT@@ && $env LIMIT=300 bash scripts/tests/passkeyquit/run-checks.sh $e $m $tag" >> $out/newfeat-smoke.log 2>&1; r=$?
    [[ $r != 75 ]] && break; echo "lock refused (passkeyquit $e $m $tag), retry in 60 s" >> $out/newfeat-smoke.log; sleep 60
  done
  mkdir -p $d; rsync -az --exclude=home buildmac:arcfork/work/@@AGENT@@/build/runs/passkeyquit-$e-$m-$tag/ $d/
  local p f v=PASS; p=$(grep -c '^PASS' $d/out/log.txt 2>/dev/null); f=$(grep -cE '^(FAIL|FAIL-ENV|ENGINE-FAIL)' $d/out/log.txt 2>/dev/null)
  [[ ${p:-0} -ge $want && ${f:-0} == 0 && $r == 0 ]] || { v=FAIL; rc=1; }
  [[ $m == real ]] && sleep 130
  LASTV=$v; echo "$(date -u +%FT%TZ) newfeat $e passkeyquit $m $tag ($env): PASS ${p:-0} (want >= $want) FAIL ${f:-0} rc $r -> $v" | tee -a $out/newfeat-smoke.log >> $out/pipeline.log
}
pkq webkit real 16 wreal REAL=1
pkq chromium real 16 creal REAL=1
pkq webkit posted 15 wae QUIT=ae REAL=1
pkq chromium posted 13 cae QUIT=ae
pkq chromium posted 13 cmenu QUIT=menu
pkq webkit posted 11 wmenusso QUIT=menu GUARD=sso REAL=1
pkq webkit posted 11 waesso QUIT=ae GUARD=sso REAL=1
for e in chromium webkit; do OE=AIRC_SHORTCUTS_ONLY=quit run $e shortcuts posted 4 330 -quit; done
# release088: extra items' checks that need OPEN_ENV (extra-oe-smokes.txt, written at the freeze from the DONE post:
# "<engine> <script> <mode> <want> <limit> <tag> <OPEN_ENV or ->" per line), e.g. agentblank's agentmain blank group.
if [[ -s $out/extra-oe-smokes.txt ]]; then
  while read -r e sc m want lim tag oe; do [[ -z $e || $e == \#* ]] && continue; [[ $oe == - ]] && oe=
    OE=$oe run $e $sc $m $want $lim $tag; [[ $LASTV == FAIL ]] && touch $out/extra-red
  done < <(cat $out/extra-oe-smokes.txt)
fi
# release088: checks of the items that were DONE at the freeze (extra-smokes.txt, written by freeze.sh:
# "<engine> <script> <mode> <want> <limit>" per line; agents-run-script.sh scripts use mode posted|real).
if [[ -s $out/extra-smokes.txt ]]; then
  while read -r e sc m want lim; do [[ -z $e || $e == \#* ]] && continue; run $e $sc $m $want $lim; done < <(cat $out/extra-smokes.txt)
fi
# release088 (brief): windowleak (c2a1e154 + checks cd1a9305..47e4020f) as windowleak ran it: the fixed path (direct
# NSWindow.close, AIRC_WINDOWLEAK_CLOSE=direct) C 25/0, W 21/0; FG real ⌘⇧W (run-script FG=1 = tfg) C 26/0, W 22/0. The 25
# include the 20-cycle footprint (cycle 5 -> settled < 15 MB) and the bounded last-window assertion; footprints logged.
for e in chromium webkit; do
  w=25; [[ $e == webkit ]] && w=21
  NF=AIRC_WINDOWLEAK_CLOSE=direct run $e windowleak bg $w 600 -direct
  run $e windowleak tfg $((w+1)) 600
done
for d in $out/newfeat-smoke/*-windowleak-*; do echo "  footprint $(basename $d): $(grep -iE 'footprint|MB' $d/log.txt 2>/dev/null | grep -E '^(PASS|FAIL)' | head -3 | cut -c1-220 | tr '\n' ' ')" >> $out/newfeat-smoke.log; done
# release088 (lead 19:29Z): watchfix 2a1977e9 + check cbcd4b4a are in the cut: agentwatch2 as watchfix ran it (its
# run-script.sh FG=1 = real here): Chromium real 46/0, Chromium product occlusion (AIRC_KEEP_OCCLUSION=1) real 45/0,
# WebKit real 42/0 (its documented residual 41/1 "first-page moves" under load). A red here is this release's change:
# NOT a simple flake, stop and ask the lead before staging (agentwatch2-red marker).
run chromium agentwatch2 real 46 600; [[ $LASTV == FAIL ]] && touch $out/agentwatch2-red
OE=AIRC_KEEP_OCCLUSION=1 run chromium agentwatch2 real 45 600 -occl; [[ $LASTV == FAIL ]] && touch $out/agentwatch2-red
# release088 (brief: lead-approved known limit): WebKit agentwatch2's "page moves in Watch" flake, one line, allowed once.
ALLOWFAIL='^FAIL agentwatch2 webkit after: the page moves in Watch \(the agent window off screen\)$' ALLOWFMAX=1 run webkit agentwatch2 real 41 600; [[ $LASTV == FAIL ]] && touch $out/agentwatch2-red
# release088 (brief): fsrest 81597316 (nothing behind the notch in full screen; lights out of sight at rest) as fsrest's
# run/mac-check.sh ran it (real: front, dedicated session, real ⌃⌘F/Esc/pointer): fsrest 34/0, fullscreen 10/0,
# fullscreen-exit 9/0 + its 1 owner-idle SKIP, both engines (r4 on the final tree). littlearc, winclose, pipreturn below/above.
for e in chromium webkit; do
  run $e fsrest real 34 600
  run $e fullscreen real 10 600
  run $e fullscreen-exit real 9 600
done
# release088 (brief): fsexit de0e3be3 fixed the check: fullscreen-exit must now be GREEN (no ruling; a red = ask the lead).
# Also its new real case as fsexit ran it (AIRC_FULLSCREEN_CASE=real, real pointer + clicks, dedicated session): 14/0, 2 SKIP.
for e in chromium webkit; do NF=AIRC_FULLSCREEN_CASE=real run $e fullscreen-exit real 14 600 -realcase; done
# release088 (brief): littlearc as windowleak ran it (FG: 57/0 both engines).
for e in chromium webkit; do run $e littlearc tfg 57 600; done
# release088 (brief): pipreturn + pipcontrols as pipcheck ran them on f7ec582b: pipreturn -g 89/0 both; pipcontrols C -g
# 52/0 (53 only when the launch starts active), W 8/0 (callcontrols only), C real click (FG=1 = pfg) 83/0.
for e in chromium webkit; do run $e pipreturn bg 89 600; done
run chromium pipcontrols bg 52 600
run webkit pipcontrols bg 8 600
run chromium pipcontrols pfg 83 600
# release088 (brief): agentfix's routing + Return-in-page checks as agentfix ran them (build 3, FG=1 real clicks + keys):
# AIRC_AGENTPANE2_ONLY=agentfix,needsyou 114/0 both engines, with agentpane2's documented posted FAIL-ENV (max 3).
for e in chromium webkit; do
  OE=AIRC_AGENTPANE2_ONLY=agentfix,needsyou ALLOWENV="isn't on top at its place \(window #[0-9]+ there, ours #[0-9]+\); posted" ALLOWMAX=3 run $e agentpane2 real 114 600 -agentfix
done
# release088 (brief, 0.1.76): nosteplimit 3ea55170..c3a14f04 as nosteplimit ran them (its run/c1.sh, run-script.sh =
# agents-run-script.sh): agentlong posted 34/0, FG (real clicks) 35/0 (60-step task Done; Stop after 25 stops at 25,
# message once); agentpane 98/0; agentpane2 needsyou (AIRC_AGENTPANE2_ONLY=needsyou) 87/0; both engines. agentpane2
# full, agenttasks, agentux3 needsyou (-ux3) above; agentspike in agents-smoke. A red here is this release's change.
for e in chromium webkit; do
  run $e agentlong posted 34 900
  run $e agentlong real 35 900
  run $e agentpane posted 98 600
  OE=AIRC_AGENTPANE2_ONLY=needsyou run $e agentpane2 posted 87 600 -needsyou
done
# release088 (brief): hoverscroll 27458fa2 (+ checks 3bf085f6, aa021e0d) as hoverscroll ran it (run/mac-check.sh real:
# front, dedicated session, driver pointer): fix on 23/0 both engines (zero-guard >= 20). Regressions (tidypolish,
# sidebarpolish, multiselect, parityp18b) run above.
for e in chromium webkit; do run $e hoverscroll real 23 330; done
# release088 (brief, cbfocus c92256fe): --script cbfocus as cbfocus's batch.sh ran it (FG=1 = tfg: open -g, dedicated
# session, the UI driver's real keys), 16 cases in two launches (AIRC_CBFOCUS_CASES), both engines. cbfocus's final
# tree: group A C 35/0, W 36/0; group B 41/0 both. A red here is this release's change: NOT a simple flake, ask the lead.
CBA=load,click,input,iframe,steal,fullscreen,tabswitch,space; CBB=twice,held,burst,littlearc,agent,pip,inactive,tab
# release088: with fskeys in the cut (fskeys-in, written by the freeze): its final tree ran A 38/0, B 41/0 and its new group
# C (fullscreen,fsesc,fsbutton,fstab,fsrace) 22/0 on both engines (real keys, its batch.sh). Known limit (lead 17:22Z, in
# fskeys' DONE): WebKit ⌘T over a full-screen video, a key typed during the ~0.7 s Space exit sometimes lost (~1 run in 5):
# that one exact line is allowed once per WebKit A/C launch. Anything else red is this release's change: ask the lead.
CBC=fullscreen,fsesc,fsbutton,fstab,fsrace
FKRES='^FAIL cbfocus \(WebKit, fix\) fullscreen: the field holds exactly “k i”, the first key included'
for e in chromium webkit; do
  wa=35; [[ $e == webkit ]] && wa=36
  if true; then  # release088: fskeys shipped in 0.1.75, always in
    wa=38
    if [[ $e == webkit ]]; then ALLOWFAIL=$FKRES ALLOWFMAX=1 NF=AIRC_CBFOCUS_CASES=$CBA run $e cbfocus tfg $((wa-1)) 420 -A
    else NF=AIRC_CBFOCUS_CASES=$CBA run $e cbfocus tfg $wa 420 -A; fi; [[ $LASTV == FAIL ]] && touch $out/cbfocus-red
    if [[ $e == webkit ]]; then ALLOWFAIL=$FKRES ALLOWFMAX=1 NF=AIRC_CBFOCUS_CASES=$CBC run $e cbfocus tfg 21 420 -C
    else NF=AIRC_CBFOCUS_CASES=$CBC run $e cbfocus tfg 22 420 -C; fi; [[ $LASTV == FAIL ]] && touch $out/cbfocus-red
  else
    NF=AIRC_CBFOCUS_CASES=$CBA run $e cbfocus tfg $wa 420 -A; [[ $LASTV == FAIL ]] && touch $out/cbfocus-red
  fi
  NF=AIRC_CBFOCUS_CASES=$CBB run $e cbfocus tfg 41 420 -B; [[ $LASTV == FAIL ]] && touch $out/cbfocus-red
done
# release088 (fskeys' reg.sh): fullscreen-exit's HTML5 cases on the Chromium build (its Chromium and Safari-engine pages),
# FG=1 via agents-run-script.sh, after 200 s without HID input: html 13/0, switch 13/0, pip 25/0. (Its "webkit" and
# "webkit-switch" cases are red in both arms of fskeys' A/B, pre-existing check expectations: not run here.)
# release088 (fsexitcheck 26773751): the webkit (20/0) and webkit-switch (32/0) cases are green now, as fsexitcheck ran
# them (Chromium build, dedicated foreground session, HID idle >= 190 s); no ruling: a red = ask the lead.
if true; then
  for m in html switch pip webkit webkit-switch; do
    w=13; [[ $m == pip ]] && w=25; [[ $m == webkit ]] && w=20; [[ $m == webkit-switch ]] && w=32
    sleep 200; AGENTS_RUNNER=" fullscreen-exit " OE=AIRC_FULLSCREEN_CASE=$m run chromium fullscreen-exit real $w 300 -fx$m
  done
fi
# release088 (brief): the Command Bar regressions as cbfocus's reg.sh ran them (open -g = bg): cmdtrust 23/0, parityp07
# 46/0, cbflicker 99/0 (C 98/1 once: "choose prompt, Ask Airc to… (no key)", red in BOTH arms of cbfocus's A/B = a
# documented flake), parityp07bc 45/1 both engines with cbfocus's documented pre-existing line "a typed question offers
# Ask ChatGPT, third (askai)" (row order has it second; same in both arms). That line is allowed only after the lead's OK
# (release088 ASK); without it the run is red. See $out/allow-p07bc.
for e in chromium webkit; do
  run $e cmdtrust bg 23 330
  run $e parityp07 bg 46 330
  run $e cbflicker bg 99 600
  # release088 (cbcheck d0cd44cb): parityp07bc asserts the real row order now: 46/0 both engines, no allowance.
  run $e parityp07bc bg 46 330
done
# release088 (brief): idlecpu must include the agent pane open (nosteplimit couldn't measure it): every idlecpu run above
# runs all cases; require a PASS line for the pane and thinking cases in each engine's counted run.
for e in chromium webkit; do
  d=$out/newfeat-smoke/$e-idlecpu-front
  if [[ -e $d/log.txt ]]; then
    for c in pane thinking; do grep -E '^PASS idlecpu' $d/log.txt | grep -qw "$c" || { echo "$(date -u +%FT%TZ) idlecpu $e: no PASS line for case $c" | tee -a $out/newfeat-smoke.log >> $out/pipeline.log; rc=1; }; done
    echo "  idlecpu $e pane/thinking: $(grep -E '^(PASS|FAIL) idlecpu' $d/log.txt | grep -wE 'pane|thinking' | cut -c1-200 | tr '\n' ' ')" >> $out/newfeat-smoke.log
  fi
done
for e in chromium webkit; do
  run $e cbperf perf 30 600
  if [[ $LASTV == FAIL ]]; then echo "$(date -u +%FT%TZ) cbperf $e red: rerun once" >> $out/pipeline.log; run $e cbperf perf 30 600 -r2; fi
done
echo $rc > $out/newfeat-smoke.exit
echo "$(date -u +%FT%TZ) newfeat smokes (cbfocus A/B, cmdtrust, parityp07, parityp07bc, cbflicker, devtools, devtoolscommands, parityp20d, agentpane2, idlecpu, winclose, fairplay*, spotifyprobe, ganalytics, parityp20c, tidyux + regressions, agentrecall, events (Peek), agentlong, agentpane, needsyou, hoverscroll, idlecpu pane, extras, cbperf; both engines) rc $rc" >> $out/pipeline.log
exit $rc
