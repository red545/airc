#!/bin/bash
# release088: 0.1.26's check kept: cbfixes' importsuggest (eb672686, d1bc0d7a: imported engines' suggestions, the chat command from
# the second letter), FG=1 real keys in a dedicated foreground session, LIMIT=600, as cbfixes ran it (29/0 both engines).
# 0.1.24/0.1.75 features kept as recent checks (0.1.75's prelaunch change is checked on the signed build by run-launchcount.py). linklaunch (252fdc5a, 1e36f511): --script launchtimeline, open -g as linklaunch ran
# it, plain and with AIRC_LINKLAUNCH_SLOW_RULES=3 (a page made before its rules sends no request until they're in
# force), both engines. agentpanel2 (07797d75..9a0134df): --script agentpanel (streaming, Watch approval card, memory,
# "Ask Airc to…", Hand to Claude) against its FakeModelServer, in front with the UI driver's real input (as agentpanel2's
# r3fg ran it, 126/0). Recent-feature checks, both engines: 0.1.23's autodark (dedicated session, open -g),
# 0.1.21's askai (real keys) and settingssync-a, -b, -a2 between two instances on one mock database, as
# scripts/build-app.sh's suite runs them (--sync-mock, per-instance keychain and device name).
cd "$HOME/arcfork/work/@@AGENT@@" || exit 1
rc=0
for engine in chromium webkit; do
  # release088: 0.1.46's agentrows (b85a308d, d21ee20e): --script parityagentrows as agentrows ran it (posted,
  # open -g, LIMIT=600; r2 34/0 on each engine): connect-only and blank-window clients get no row, titles by work,
  # finished rows close after Keep finished agents for, held while watched.
  LIMIT=600 bash agents-run-script.sh $engine r1 parityagentrows || rc=1
  # release088: 0.1.47's agentcli (6ac092c3, 56fd4333): --script agentcli in front with the UI driver's real input
  # (⌥⌘A + typed task, real clicks on Deny / Allow / Stop), as agentcli's r4fg ran it (132/0 each engine; posted 129).
  LIMIT=600 FG=1 bash agents-run-script.sh $engine r1 agentcli || rc=1
  n=$(grep -c '^PASS ' build/runs/r028-agentcli-$engine-r1/out/log.txt 2>/dev/null); [[ ${n:-0} -ge 132 ]] || { echo "agentcli $engine: $n PASS, not the real-input run (132)"; rc=1; }
  # 0.1.29's quotecopy (71bdd45a, d7f66432, 2625c82c): --script quotecopy as quotecopy ran it, in front
  # with the UI driver's real drag, ⌃-click, keys and clicks (AIRC_LA_AS_OWNER=1; 16/0 on each engine).
  LIMIT=600 FG=1 OPEN_ENV=AIRC_UI_DEDICATED_SESSION=1 bash agents-run-script.sh $engine r1 quotecopy || rc=1
  grep -q 'a real drag selects' build/runs/r028-quotecopy-$engine-r1/out/log.txt || { echo "quotecopy $engine: no real drag"; rc=1; }
  # 0.1.29's mininoise (e9278f3f): --script medialib-noise as mininoise ran it (open -g, LIMIT=600,
  # Chromium with --autoplay-policy=no-user-gesture-required as in build-app.sh's medialib loop; r3 13/0 WK, 17/0 Cr).
  if [[ $engine == chromium ]]; then
    LIMIT=600 bash agents-run-script.sh $engine r1 medialib-noise --autoplay-policy=no-user-gesture-required || rc=1
  else
    LIMIT=600 bash agents-run-script.sh $engine r1 medialib-noise || rc=1
  fi
  # 0.1.29's Command Bar fixes (cbflicker2 af642cb7, ce9ce85f): the extended --script cbflicker with real
  # driver keys in a dedicated foreground session (FG=1, LIMIT=600, as cbflicker2 ran it: 114/0 both engines), and
  # askpage (41/0 both, open -g).
  LIMIT=600 FG=1 bash agents-run-script.sh $engine r1 cbflicker || rc=1
  grep -q 'real keys true' build/runs/r028-cbflicker-$engine-r1/out/log.txt || { echo "cbflicker $engine: not real keys"; rc=1; }
  grep -q 'stable rows true' build/runs/r028-cbflicker-$engine-r1/out/log.txt || { echo "cbflicker $engine: stable rows not on"; rc=1; }
  LIMIT=600 bash agents-run-script.sh $engine r1 askpage || rc=1
  LIMIT=600 FG=1 OPEN_ENV=AIRC_UI_DEDICATED_SESSION=1 bash agents-run-script.sh $engine r1 importsuggest || rc=1
  grep -q 'real keys true' build/runs/r028-importsuggest-$engine-r1/out/log.txt || { echo "importsuggest $engine: not real keys"; rc=1; }
  bash agents-run-script.sh $engine r1 launchtimeline || rc=1
  OPEN_ENV=AIRC_LINKLAUNCH_SLOW_RULES=3 bash agents-run-script.sh $engine slow launchtimeline || rc=1
  DEDICATED=1 OPEN_ENV=AIRC_UI_DEDICATED_SESSION=1 bash agents-run-script.sh $engine r1 autodark || rc=1
  # release088: 0.1.75's headline, darkfix (803301d3..f085e0e9): --script darkfix in front with the UI driver's real
  # clicks in Settings, as darkfix's "real" mode ran it (B4 53/0 each engine).
  LIMIT=600 OPEN_ENV=AIRC_REAL_CLICKS=1 FG=1 bash agents-run-script.sh $engine r1 darkfix || rc=1
  n=$(grep -c '^PASS ' build/runs/r028-darkfix-$engine-r1/out/log.txt 2>/dev/null); [[ ${n:-0} -ge 53 ]] || { echo "darkfix $engine: $n PASS (53 expected)"; rc=1; }
  grep -qi 'real click' build/runs/r028-darkfix-$engine-r1/out/log.txt || { echo "darkfix $engine: no real clicks"; rc=1; }
  LIMIT=900 OPEN_ENV=AIRC_UI_DEDICATED_SESSION=1 FG=1 bash agents-run-script.sh $engine r1 agentpanel || rc=1
  grep -q 'input real (UI driver)' build/runs/r028-agentpanel-$engine-r1/out/log.txt || { echo "agentpanel $engine: not real input"; rc=1; }
  OPEN_ENV=AIRC_REAL_CLICKS=1 FG=1 bash agents-run-script.sh $engine r1 askai || rc=1
  shared="$PWD/build/ss-$engine-shared"
  rm -rf "$shared" "$PWD/build/ss-$engine-SettingsA" "$PWD/build/ss-$engine-SettingsA-home" "$PWD/build/ss-$engine-SettingsB" "$PWD/build/ss-$engine-SettingsB-home"
  mkdir -p "$shared/cloud"
  for phase in "settingssync-a a SettingsA" "settingssync-b b SettingsB" "settingssync-a2 a SettingsA"; do
    read -r s k d <<< "$phase"
    mkdir -p "$PWD/build/ss-$engine-$d"
    DATA="$PWD/build/ss-$engine-$d" bash agents-run-script.sh $engine r1 $s --sync-mock "$shared/cloud" \
      --sync-keychain "$shared/keychain-$k" --sync-device-name "Settings Mac $k" || rc=1
  done
done
exit $rc
