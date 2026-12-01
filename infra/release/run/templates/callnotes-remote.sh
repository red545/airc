#!/bin/bash
# release088: callnotes C on the cut's test build, as granola ran it (artifacts/granola/run/mac-checks-all.sh): the fake
# app opened by path only (AIRC_CALLNOTES_TEST_HANDLER), background, strict UI lock. The real Granola is never opened,
# quit or read; only its pid is compared before and after. granola's run: Chromium 21/0.
set -u
exec < /dev/null
cd ~/arcfork/work/@@AGENT@@ || exit 1
SRC=~/arcfork/work/@@AGENT@@-callnotes-src
FAKE=$HOME/arcfork/work/granola-fake/FakeGranola.app
G() { lsappinfo info -only pid com.granola.app 2>/dev/null | tr -d '\n'; }
before=$(G); echo "real Granola before: $before"
bash $SRC/install.sh install || exit 3
rc=1
for try in $(seq 1 20); do bash $SRC/mac-check.sh . installed chromium callnotes bg "--env AIRC_CALLNOTES_TEST_HANDLER=$FAKE"; rc=$?; [[ $rc == 75 ]] || break; sleep 60; done
echo "fake log:"; cat "${TMPDIR:-/tmp}/airc-fake-granola/received.log" 2>/dev/null | sed 's/^/  /'
bash $SRC/install.sh remove
pgrep -x FakeGranola || echo "no FakeGranola process left"
after=$(G); echo "real Granola after: $after"
[[ "$before" == "$after" ]] || { echo "real Granola pid changed"; rc=1; }
log=~/arcfork/work/@@AGENT@@-callnotes/installed/chromium/callnotes/log.txt
p=$(grep -c '^PASS' $log 2>/dev/null); f=$(grep -cE '^(FAIL|FAIL-ENV|ENGINE-FAIL)' $log 2>/dev/null)
echo "callnotes chromium PASS ${p:-0} FAIL ${f:-0}"
[[ ${p:-0} -ge 21 && ${f:-0} == 0 ]] || rc=1
exit $rc
