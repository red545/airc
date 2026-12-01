#!/bin/bash
# release088 (brief): chromeaccept's new checks once on Chromium, as chromeaccept ran them (artifacts/chromeaccept/run/
# checks.sh): --script chromeaccept (renderer/GPU crash recovery, PDF, IME composition) in front without the driver's keys
# (FG=1 NOKEYS=1, LIMIT=420), then chromeaccept-write and chromeaccept-read on one kept data folder (isolation across a
# restart per profile and per Space profile, private window leaves nothing).
cd "$HOME/arcfork/work/@@AGENT@@" || exit 1
rc=0
# release088 (tailreds 01:37Z): mac-helper.sh mark/sweep (waits for ReportCrash) replaces ca-ips.py.
bash infra/release/smokes/mac-helper.sh mark build/chromeaccept-mark
env LIMIT=420 FG=1 NOKEYS=1 bash agents-run-script.sh chromium r1 chromeaccept || rc=1
rm -rf build/iso-chromium build/iso-chromium-home
env DATA=$PWD/build/iso-chromium bash agents-run-script.sh chromium r1 chromeaccept-write || rc=1
env DATA=$PWD/build/iso-chromium bash agents-run-script.sh chromium r1 chromeaccept-read || rc=1
# Our own chrome://crash renderer report(s): move them out of DiagnosticReports (common.md 2026-11-06 20:10), only ours.
bash infra/release/smokes/mac-helper.sh sweep build/chromeaccept-mark build/chromeaccept-ips 1 || true
exit $rc
