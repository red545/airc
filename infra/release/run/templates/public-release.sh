#!/bin/bash
# release088: public source for 0.1.76 (common.md 2026-11-16 09:30), with the cron's env, from the notes worktree at origin/main.
set -uo pipefail
out=@@OUT@@
eval "$(crontab -l | grep 'sync-public.sh' | grep -o -E "AIRC_PUBLIC_(REMOTE|AUTHOR)=('[^']*'|[^ ]+)" | sed 's/^/export /')"
cd @@NOTES_TREE@@ && git fetch -q origin && git checkout -q --detach origin/main
# release088: the cut CUT8_TBD must be in a public sync first (the :20 run after the freeze).
grep -q '^status=OK' @@STATUS@@/public-sync.state || exit 1
bash infra/launch/public-sync-check.sh CUT_TBD > $out/public-sync-check.log 2>&1; echo $? > $out/public-sync-check.exit
[[ $(cat $out/public-sync-check.exit) == 0 ]] || exit 1
bash infra/launch/sync-public.sh --release @@VERSION@@ > $out/sync-public-release.log 2>&1; echo $? > $out/sync-public-release.exit
[[ $(cat $out/sync-public-release.exit) == 0 ]] || exit 1
bash infra/launch/public-release-check.sh @@VERSION@@ > $out/public-release-check.log 2>&1; echo $? > $out/public-release-check.exit
