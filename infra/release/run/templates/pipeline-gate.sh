#!/bin/bash
set -euo pipefail
cd @@OUT@@
# kitfix3: a STOP ends the release hold (others may build while the lead rules); a resume re-takes it (run-stage.sh).
trap 'rc=$?; [[ $rc == 0 ]] || python3 @@PRIO@@ unhold @@AGENT@@ --reason "gate unit STOP (rc $rc)" >> pipeline.log 2>&1 || true' EXIT
# kitfix5b: every STOP gets a "gate-env <run>: SELF|RED ..." line (kitlib gate-env: the standing pipreturn ruling and
# kit.json self_rules); the chain posts a SELF stop as an FYI, a RED one as an ASK. Retries: gate-retry.sh start.
genv(){ echo "$(date -u +%FT%TZ) gate-env $1: $(python3 kit/kitlib.py gate-env $2 kit.json @@TREE@@/infra/release/standing-rulings.json ${3:+--attempt $3} 2>&1 | tail -1)" >> pipeline.log; }
bash queue-build.sh < /dev/null
echo "$(date -u +%FT%TZ) test build done" >> pipeline.log
# kit (release082/release086 rule): a NEW engine's fresh Chromium bundle has micprompt as its FIRST launch, without fake
# devices, before the fast gate (mic-first.sh; 0 macOS prompts). An unchanged engine skips it.
if [[ @@ENGINE_MODE@@ == new ]]; then
  bash mic-first.sh < /dev/null || { echo "$(date -u +%FT%TZ) mic-first STOP" >> pipeline.log; exit 1; }
fi
python3 run-gate.py dev001 < /dev/null > gate-dev001-driver.log 2>&1 || {
  rc=$?
  if [[ $rc == 75 ]]; then echo "$(date -u +%FT%TZ) UI lock refused, uncounted" >> pipeline.log; exit 75; fi
  echo "$(date -u +%FT%TZ) dev001 runner rc $rc" >> pipeline.log
}
python3 gate-verdict.py gate-development/dev001 > gate-dev001-verdict.log 2>&1 || true
grep -q '"verdict": "GO"' gate-development/dev001/verdict.json || { echo "$(date -u +%FT%TZ) dev001 STOP" >> pipeline.log; genv dev001 gate-development/dev001; exit 1; }
echo "$(date -u +%FT%TZ) dev001 GO" >> pipeline.log
python3 @@PRIO@@ hold @@AGENT@@ >> pipeline.log 2>&1 || true   # kitfix3: renew the release hold for the counted gate
python3 run-gate.py release001 --release < /dev/null > gate-driver.log 2>&1 || {
  rc=$?
  if [[ $rc == 75 ]]; then echo "$(date -u +%FT%TZ) UI lock refused, uncounted" >> pipeline.log; exit 75; fi
  echo "$(date -u +%FT%TZ) release001 runner rc $rc" >> pipeline.log
}
python3 gate-verdict.py gate > gate-verdict.log 2>&1 || true
grep -q '"verdict": "GO"' gate/verdict.json || { echo "$(date -u +%FT%TZ) release001 STOP" >> pipeline.log; genv release001 gate 1; exit 1; }
echo "$(date -u +%FT%TZ) release001 GO" >> pipeline.log
