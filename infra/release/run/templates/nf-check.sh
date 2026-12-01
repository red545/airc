#!/bin/bash
# release088 (from devtools' run/mac-check.sh + idlecpu's run/one.sh): nf-check.sh <engine> <script> <mode> [limit]
# mode: bg (open -g), real (front, dedicated session, UI driver clicks/keys), front (idlecpu: front, no driver input,
# AIRC_KEEP_OCCLUSION=1). One launch under the strict UI lock; our app is stopped by exact path after <limit> s.
set -u
exec < /dev/null
cd "$HOME/arcfork/work/@@AGENT@@" || exit 1
engine=$1; script=$2; mode=$3; limit=${4:-330}; tag=${5:-}
OUT="$HOME/arcfork/work/@@AGENT@@-nf"
app="$PWD/build/Airc.app"; [[ $engine == chromium ]] && app="$PWD/build/Airc-Chromium.app"
exe="$app/Contents/MacOS/Airc"
out="$OUT/$engine-$script-$mode$tag"; home="$OUT/home/$engine-$script-$mode$tag"
rm -rf "$out" "$home"; mkdir -p "$out" "$home/Library" "$home/data/Chromium"
OPEN="open -g -n -W"; FGENV=""; ARGS="--ephemeral --data-dir $home/data"
[[ $mode == real ]] && { OPEN="open -n -W"; FGENV="--env AIRC_REAL_CLICKS=1 --env AIRC_REAL_KEYS=1 --env AIRC_LA_AS_OWNER=1"; }
[[ $mode == front ]] && { OPEN="open -n -W"; FGENV="--env AIRC_LA_AS_OWNER=1 --env AIRC_KEEP_OCCLUSION=1"; }
# release088: perf = cbperf as cbperf3 ran it (front, dedicated session, no driver input, no occlusion override).
# release088: fp = fairplaybridge exactly as fpbridge's run-checks.sh ran it (FG=1 + AIRC_REAL_KEYS=1, no AIRC_REAL_CLICKS).
[[ $mode == fp ]] && { OPEN="open -n -W"; FGENV="--env AIRC_LA_AS_OWNER=1 --env AIRC_REAL_KEYS=1"; }
[[ $mode == perf ]] && { OPEN="open -n -W"; FGENV="--env AIRC_LA_AS_OWNER=1"; }
# release088: fg = fpbridge's FG=1 (fairplayvideo): front, dedicated session, no driver input.
[[ $mode == fg ]] && { OPEN="open -n -W"; FGENV="--env AIRC_LA_AS_OWNER=1"; }
# release088: tfg = tidyux's FG=1 (run-script.sh): open -g, dedicated session, AIRC_LA_AS_OWNER + the driver's real keys/clicks.
[[ $mode == tfg ]] && { OPEN="open -g -n -W"; FGENV="--env AIRC_LA_AS_OWNER=1 --env AIRC_REAL_KEYS=1"; }
# release088: pfg = pipcheck's FG=1 (run-script.sh): open -g, dedicated session, the driver's real keys AND clicks.
[[ $mode == pfg ]] && { OPEN="open -g -n -W"; FGENV="--env AIRC_LA_AS_OWNER=1 --env AIRC_REAL_KEYS=1 --env AIRC_REAL_CLICKS=1"; }
# release088: NF_ENV="K=V[ K=V]" adds --env pairs (windowleak's AIRC_WINDOWLEAK_CLOSE=direct, as windowleak ran it).
for kv in ${NF_ENV:-}; do FGENV="$FGENV --env $kv"; done
# release088: fairplaybridge as fpbridge's run-checks.sh ran it (Chromium gets --deny-permission-prompts).
[[ $engine == chromium && ( $script == fairplaybridge || $script == fairplayvideo || $script == fairplayua || $script == spotifyprobe || $script == ganalytics ) ]] && ARGS="$ARGS --deny-permission-prompts"
# release088: gate = the engine's scratch test gate as ganalytics ran parityp20c (open -g, no --ephemeral,
# --airc-data-dir = the data dir, Chromium/ made first, Chromium also --airc-test=unpackedExtension + no prompts).
if [[ $mode == gate ]]; then ARGS="--data-dir $home/data --airc-data-dir=$home/data"
  [[ $engine == chromium ]] && ARGS="$ARGS --deny-permission-prompts --airc-test=unpackedExtension"; fi
# release088: dgate = dialogs under the engine test gate as tidypolish's all.sh ran it (open -g, no --ephemeral,
# --airc-data-dir = the data dir with Chromium/ made first, --airc-test=modalDialogs).
[[ $mode == dgate ]] && ARGS="--data-dir $home/data --airc-data-dir=$home/data --airc-test=modalDialogs"
# release088: ganalytics' fixture hosts (REBUILD NOTICE 14:01Z): Chromium maps them to loopback and drops HTTPS upgrades.
if [[ $engine == chromium && $script == ganalytics ]]; then
  ARGS="$ARGS --host-resolver-rules=MAP\ sentrymagic.com\ 127.0.0.1,\ MAP\ clarity.ms\ 127.0.0.1,\ MAP\ abilityscale.com\ 127.0.0.1,\ MAP\ abjectattempt.com\ 127.0.0.1,\ MAP\ aboutcorgis.com\ 127.0.0.1,\ MAP\ allsportsflix.co.uk\ 127.0.0.1 --disable-features=HttpsUpgrades"
fi
if [[ $engine == chromium && $script == devtools* ]]; then
  port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
  ARGS="$ARGS --remote-debugging-port=$port --remote-allow-origins=*"
fi
echo "load-at-start $(sysctl -n vm.loadavg)" > "$out/runner.txt"
AIRC_UI_DEDICATED_SESSION=1 AIRC_UI_LOCK_STRICT=1 python3 scripts/ui-check-lock.py bash -c '
  '"$OPEN"' --env "CFFIXED_USER_HOME='"$home"'" --env AIRC_UI_DEDICATED_SESSION=1 '"$FGENV"' --env AIRC_MEDIA_PROMPT_CHECKS=0 --env AIRC_TELEMETRY_ENABLED=0 \
    "'"$app"'" --args --engine='"$engine"' --snapshot "'"$out"'" --script '"$script"' '"$ARGS"' &
  opener=$!
  for i in $(seq 1 '"$limit"'); do kill -0 $opener 2>/dev/null || exit 0; sleep 1; done
  echo "runner: still running after '"$limit"' s, stopping by exact path" >> "'"$out"'/runner.txt"
  for pid in $(ps -axo pid=,comm= | awk -v e="'"$exe"'" "\$2==e {print \$1}"); do sample $pid 2 -file "'"$out"'/hang.txt" >/dev/null 2>&1; kill -TERM $pid; done
  sleep 3
  for pid in $(ps -axo pid=,comm= | awk -v e="'"$exe"'" "\$2==e {print \$1}"); do kill -KILL $pid; done
  kill $opener 2>/dev/null; exit 0'
rc=$?
echo "load-at-end $(sysctl -n vm.loadavg)" >> "$out/runner.txt"
rm -rf "$home"
[[ $rc == 75 ]] && { echo "LOCK-REFUSED"; exit 75; }
echo "== $engine $script $mode rc $rc $(head -1 "$out/runner.txt")"
grep -E "^(FAIL|FAIL-ENV|SKIP|ENGINE-FAIL)" "$out/log.txt" 2>/dev/null | sed 's/^/  /' | cut -c1-500
echo "  pass=$(grep -c '^PASS' "$out/log.txt" 2>/dev/null) fail=$(grep -cE '^(FAIL|ENGINE-FAIL)' "$out/log.txt" 2>/dev/null) skip=$(grep -c '^SKIP' "$out/log.txt" 2>/dev/null)"
exit $rc
