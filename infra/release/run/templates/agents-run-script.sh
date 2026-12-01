#!/bin/bash
# release088 (from agentview tools/mac/run-script.sh): `--script agentspike` (the agents check, AgentSpikeCheck.swift + AgentsCheck.swift) in a fresh process and a
# scratch home, under buildmac's UI-check lock, with the bundled helper (Contents/Helpers/airc-mcp).
#   run-script.sh ENGINE RUN SCRIPT [extra app args…]   any scripted check (events, littlearc, quitdata…)
# Never launches on the lock's refusal (exit 75: retry later). Our app is stopped by its exact PID if it is still
# running 300 s after launch (the scenario's own limit is 240 s).
cd "$HOME/arcfork/work/@@AGENT@@" || exit 1
engine=$1 run=$2 script=$3; shift 3
B=${APPDIR:-$PWD/build}; app="$B/Airc.app"; [ "$engine" = chromium ] && app="$B/Airc-Chromium.app"
base="$PWD/build/runs/r028-$script-$engine-$run"
rm -rf "$base"; mkdir -p "$base/home/Library" "$base/out"
OPENFLAGS="-g"; LOCKENV=""
# DEDICATED=1 without FG: a dedicated session under the lock, still open -g (autodark's "bg" mode).
[ -n "${DEDICATED:-}" ] && LOCKENV="AIRC_UI_DEDICATED_SESSION=1"
# FG=1: a dedicated foreground session (the lock's preflight, window key, the app active) with the UI driver's real
# clicks and keys.
[ -n "${FG:-}" ] && { OPENFLAGS="-g --env AIRC_LA_AS_OWNER=1 --env AIRC_REAL_KEYS=1"; LOCKENV="AIRC_UI_DEDICATED_SESSION=1"; }
# NOKEYS=1 with FG: foreground without the driver's real input (events, as eventsfront ran it).
[ -n "${FG:-}" ] && [ -n "${NOKEYS:-}" ] && OPENFLAGS="-g --env AIRC_LA_AS_OWNER=1"
H="$base/home"; [ -n "${DATA:-}" ] && { H="$DATA-home"; mkdir -p "$H/Library"; }
[ -x "$app/Contents/Helpers/airc-mcp" ] || { echo "no bundled helper in $app"; exit 1; }
watchdog() {
  local deadline=$((SECONDS + ${LIMIT:-300})) pid=""
  while [ $SECONDS -lt $deadline ]; do
    sleep 5
    pid=$(ps -axo pid=,command= | awk -v o="--snapshot $base/out" 'index($0, o) && $0 ~ /Contents\/MacOS\/Airc/ {print $1; exit}')
    [ -n "$pid" ] || { [ -f "$base/out/log.txt" ] && return; continue; }
  done
  pid=$(ps -axo pid=,command= | awk -v o="--snapshot $base/out" 'index($0, o) && $0 ~ /Contents\/MacOS\/Airc/ {print $1; exit}')
  if [ -n "$pid" ]; then echo "watchdog: stopping our app pid $pid (past ${LIMIT:-300} s)"; kill "$pid"; sleep 10; kill -9 "$pid" 2>/dev/null; fi
}
launch() {
  local attempt rc
  for attempt in 1 2 3 4 5 6 7 8 9 10; do
    watchdog & wd=$!
    env $LOCKENV python3 scripts/ui-check-lock.py /bin/sh -c \
      'case "$(cat "$HOME/arcfork/.ui-check.lock")" in "pid=$PPID "*) ;; *) echo "NOLOCK: lock not ours, not launching"; exit 75;; esac; exec "$@"' \
      sh open $OPENFLAGS -n -W --env "CFFIXED_USER_HOME=$H" ${OPEN_ENV:+--env "$OPEN_ENV"} ${OPEN_ENV2:+--env "$OPEN_ENV2"} "$app" --args --engine="$engine" --snapshot "$base/out" "$@"
    rc=$?
    kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
    [ $rc -ne 75 ] && return $rc
    echo "lock refused; retrying in 60 s (attempt $attempt)"; sleep 60
  done
  return 75
}
echo "== $script $engine run $run: start $(date -u +%H:%M:%S)"
# DATA=<dir>: a data folder kept between runs (quitdata's write/read pair); otherwise an ephemeral one.
if [ -n "${DATA:-}" ]; then launch --script "$script" --data-dir "$DATA" "$@" </dev/null
else launch --script "$script" --ephemeral --data-dir "$base/home/Data" "$@" </dev/null; fi
rc=$?
log="$base/out/log.txt"
echo "== $script $engine run $run: exit $rc; PASS $(grep -c '^PASS ' "$log" 2>/dev/null) FAIL $(grep -c '^FAIL ' "$log" 2>/dev/null) FAIL-ENV $(grep -c '^FAIL-ENV ' "$log" 2>/dev/null)"
grep -E '^(FAIL|FAIL-ENV|ENGINE-FAIL) ' "$log" 2>/dev/null | head -40
exit $rc
