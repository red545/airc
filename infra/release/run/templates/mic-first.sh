#!/bin/bash
# kit (release082/release086 rule, engine_mode new only; pipeline-gate.sh skips it for an unchanged engine): micprompt on
# the FRESH Chromium test bundle, as its FIRST launch, without fake devices (NF_ARGS unset): want >= 33 PASS, 0 FAIL,
# 0 macOS prompts. Before it: the bundle's engine UUID is not the previous release's (@@PREV_ENGINE_UUID@@) and, when
# kit.json expect_engine_uuid is set, is exactly that UUID; AircEngineBuild=@@ENGINE_BUILD@@ (kit engine_variant); deep/strict signature.
# A UserNotificationCenter watch runs alongside (only observed, never touched; never click Allow). A tccd
# AUTHREQ_PROMPTING line from this work folder fails the run. Refusal (75) of the UI lock launches nothing, so a retry
# is still the first launch.
set -uo pipefail
exec < /dev/null
out=@@OUT@@; mkdir -p $out/mic-first
log(){ echo "$(date -u +%FT%TZ) $*" >> $out/pipeline.log; }
for attempt in $(seq 1 20); do
  ssh buildmac 'bash -s' > $out/mic-first/runner.log 2>&1 <<'REMOTE'
set -uo pipefail
cd ~/arcfork/work/@@AGENT@@
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
fw='build/Airc-Chromium.app/Contents/Frameworks/Airc Framework.framework/Airc Framework'
dwarfdump --uuid "$fw" | tee build/mic-first-identity.txt
! grep -q '@@PREV_ENGINE_UUID@@' build/mic-first-identity.txt || { echo "WRONG ENGINE: still the previous @@PREV_ENGINE_UUID@@"; exit 2; }
exp='@@EXPECT_ENGINE_UUID@@'
[[ -z $exp ]] || grep -q "$exp" build/mic-first-identity.txt || { echo "WRONG ENGINE: expected $exp"; exit 2; }
[[ $(/usr/libexec/PlistBuddy -c 'Print :AircEngineBuild' build/Airc-Chromium.app/Contents/Info.plist) == @@ENGINE_BUILD@@ ]] || { echo "WRONG ENGINE VARIANT: want AircEngineBuild=@@ENGINE_BUILD@@"; exit 2; }
codesign --verify --deep --strict build/Airc-Chromium.app || exit 2
# A bundle that was launched before can't prove a once-per-build prompt is gone.
[[ ! -e build/runs/smoke/mic-first/log.txt ]] || { echo "NOT FIRST: mic-first already ran"; exit 3; }
(while :; do date -u +%FT%TZ; pgrep -fl UserNotificationCenter || true; sleep 1; done) > build/mic-first-unc.txt &
w=$!
unset NF_ARGS
bash infra/micprobe/run.sh chromium micprompt 240 mic-first; rc=$?
kill $w 2>/dev/null
exit $rc
REMOTE
  r=$?; [[ $r != 75 ]] && break; sleep 60
done
for f in build/runs/smoke/mic-first/log.txt build/runs/smoke/mic-first/tcc.txt build/micprobe/mic-first.log build/mic-first-unc.txt build/mic-first-identity.txt; do
  scp -q "buildmac:arcfork/work/@@AGENT@@/$f" $out/mic-first/ 2>/dev/null
done
p=$(grep -c '^PASS' $out/mic-first/log.txt 2>/dev/null); f=$(grep -cE '^(FAIL|ENGINE-FAIL)' $out/mic-first/log.txt 2>/dev/null)
prompts=$(grep 'AUTHREQ_PROMPTING' $out/mic-first/tcc.txt 2>/dev/null | grep -c '/work/@@AGENT@@/')
unc=$(grep -vc 'Z$' $out/mic-first/mic-first-unc.txt 2>/dev/null)
# Fail closed: the tccd log and the UNC watch must exist (an empty grep would count 0 prompts).
[[ -s $out/mic-first/tcc.txt && -s $out/mic-first/mic-first-unc.txt ]] || prompts=missing
if [[ $r == 0 && ${p:-0} -ge 33 && ${f:-1} == 0 && ${prompts:-1} == 0 && ${unc:-1} == 0 ]]; then v=PASS; rc=0; else v=FAIL; rc=1; fi
log "mic-first chromium (fresh bundle, first launch, no fake devices, engine variant @@ENGINE_VARIANT@@): PASS $p (want >= 33) FAIL $f, tccd prompts $prompts, UNC lines $unc, rc $r -> $v $(grep -m2 -E '^(FAIL|ENGINE-FAIL)' $out/mic-first/log.txt 2>/dev/null | cut -c1-140 | tr '\n' '|')"
echo $rc > $out/mic-first.exit
exit $rc
