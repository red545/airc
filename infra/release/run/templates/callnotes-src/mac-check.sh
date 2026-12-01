#!/bin/bash
# buildmac: mac-check.sh <work dir> <evidence label> <engine> <script> <mode>
# mode: bg (open -g), real (front, dedicated session, driver clicks/keys), gate (bg + Chromium test gate for
# unpacked extensions), realgate (real + Chromium modal-dialog test gate). One launch under the strict UI lock;
# the runner stops its own app by exact executable path after 330 s.
set -u
exec < /dev/null
# Chromium maps the call fixture hosts to the loopback fixture (the check asserts it).
[[ $3 == chromium ]] && export MAP="MAP meet.jit.si 127.0.0.1, MAP whereby.com 127.0.0.1" || unset MAP
cd "$1" || exit 1
label=$2; engine=$3; script=$4; mode=$5; EXTRA=${6:-}   # e.g. "--env AIRC_PAGE_SCHEME_OFF=1"
OUT="$HOME/arcfork/work/@@AGENT@@-callnotes/$label"
app="$PWD/build/Airc.app"; [[ $engine == chromium ]] && app="$PWD/build/Airc-Chromium.app"
exe="$app/Contents/MacOS/Airc"
out="$OUT/$engine/$script"; home="$OUT/home/$engine-$script"
rm -rf "$out" "$home"; mkdir -p "$out" "$home/Library" "$home/data/Chromium"
OPEN="open -g -n -W"; FGENV=""; ARGS="--ephemeral --data-dir $home/data"
case $mode in
  real|realgate) OPEN="open -n -W"; FGENV="--env AIRC_REAL_CLICKS=1 --env AIRC_REAL_KEYS=1 --env AIRC_LA_AS_OWNER=1";;
esac
if [[ $engine == chromium ]]; then
  case $mode in
    gate) ARGS="--data-dir $home/data --airc-data-dir=$home/data --airc-test=unpackedExtension";;
    ctxgate) ARGS="--data-dir $home/data --airc-data-dir=$home/data --airc-test=contextMenu";;
    realgate) ARGS="--data-dir $home/data --airc-data-dir=$home/data --airc-test=modalDialogs";;
  esac
fi
echo "load-at-start $(sysctl -n vm.loadavg)" > "$out/runner.txt"
AIRC_UI_DEDICATED_SESSION=1 AIRC_UI_LOCK_STRICT=1 python3 scripts/ui-check-lock.py bash -c '
  '"$OPEN"' --env "CFFIXED_USER_HOME='"$home"'" --env AIRC_UI_DEDICATED_SESSION=1 '"$FGENV"' '"$EXTRA"' --env AIRC_MEDIA_PROMPT_CHECKS=0 --env AIRC_TELEMETRY_ENABLED=0 \
    "'"$app"'" --args --engine='"$engine"' --snapshot "'"$out"'" --script '"$script"' '"$ARGS"' ${MAP:+"--host-resolver-rules=$MAP"} ${MAP:+--disable-features=HttpsUpgrades} &
  opener=$!
  for i in $(seq 1 330); do kill -0 $opener 2>/dev/null || exit 0; sleep 1; done
  echo "runner: still running after 330 s, stopping by exact path" >> "'"$out"'/runner.txt"
  for pid in $(ps -axo pid=,comm= | awk -v e="'"$exe"'" "\$2==e {print \$1}"); do sample $pid 2 -file "'"$out"'/hang.txt" >/dev/null 2>&1; kill -TERM $pid; done
  sleep 3
  for pid in $(ps -axo pid=,comm= | awk -v e="'"$exe"'" "\$2==e {print \$1}"); do kill -KILL $pid; done
  kill $opener 2>/dev/null; exit 0'
rc=$?
echo "load-at-end $(sysctl -n vm.loadavg)" >> "$out/runner.txt"
[[ $rc == 75 ]] && { echo "LOCK-REFUSED"; exit 75; }
echo "== $label $engine $script $mode $(head -1 "$out/runner.txt")"
grep -E "^(FAIL|FAIL-ENV|SKIP)" "$out/log.txt" 2>/dev/null | sed 's/^/  /' | cut -c1-400
echo "  pass=$(grep -c '^PASS' "$out/log.txt" 2>/dev/null) fail=$(grep -c '^FAIL' "$out/log.txt" 2>/dev/null) skip=$(grep -c '^SKIP' "$out/log.txt" 2>/dev/null)"
