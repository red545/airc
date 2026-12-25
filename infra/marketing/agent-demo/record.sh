#!/bin/bash
# One take of the Airc Agent demo (marketing part "aidemo", Debug/MarketingAgentDemo.swift) on the build Mac, on screen,
# in a dedicated foreground session under the UI-check lock, with the UI driver's real pointer and keys.
# Runs ON the build Mac: bash record.sh <work folder name> <take> [engine]
# Never launches on the lock's refusal (exit 75: retry later). Our app is stopped by its exact PID if it is still
# running LIMIT s after launch. Output: build/runs/aidemo-<take>/out/aidemo/{aidemo.mov,timeline.json} and log.txt.
work=$1 take=$2 engine=${3:-chromium}
[[ $work =~ ^[A-Za-z0-9._-]+$ && $take =~ ^[A-Za-z0-9._-]+$ ]] || { echo "bad work/take name"; exit 2; }
cd "$HOME/arcfork/work/$work" || exit 1
app="$PWD/build/Airc-Chromium.app"; [ "$engine" = webkit ] && app="$PWD/build/Airc.app"
[ -x "$app/Contents/Helpers/airc-mcp" ] || { echo "no bundled helper in $app"; exit 1; }
base="$PWD/build/runs/aidemo-$take"
rm -rf "$base"; mkdir -p "$base/home/Library" "$base/out"
home="$base/home"
port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
ours() { ps -axo pid=,command= | awk -v o="--snapshot $base/out" 'index($0, o) && $0 ~ /Contents\/MacOS\/Airc/ {print $1; exit}'; }
watchdog() {
  local deadline=$((SECONDS + ${LIMIT:-330})) pid=""
  while [ $SECONDS -lt $deadline ]; do
    sleep 5
    pid=$(ours)
    [ -n "$pid" ] || { [ -f "$base/out/log.txt" ] && return; continue; }
  done
  pid=$(ours)
  if [ -n "$pid" ]; then echo "watchdog: stopping our app pid $pid (past ${LIMIT:-330} s)"; kill "$pid"; sleep 10; kill -9 "$pid" 2>/dev/null; fi
}
echo "== aidemo take $take ($engine): start $(date -u +%H:%M:%S)"
before=$(ls -d "$TMPDIR"/airc-run-* 2>/dev/null | sort)
watchdog & wd=$!
# HTTPS-First Mode can upgrade even with HttpsUpgrades disabled. Exempt only this synthetic HTTP origin,
# which the resolver rule sends to our loopback fixture; the shop does not serve TLS.
env AIRC_UI_DEDICATED_SESSION=1 python3 scripts/ui-check-lock.py /bin/sh -c \
  'case "$(cat "$HOME/arcfork/.ui-check.lock")" in "pid=$PPID "*) ;; *) echo "NOLOCK: lock not ours, not launching"; exit 75;; esac; exec "$@"' \
  sh open -g -n -W --env AIRC_LA_AS_OWNER=1 --env AIRC_REAL_KEYS=1 --env AIRC_MARKETING_ONSCREEN=1 \
  --env "CFFIXED_USER_HOME=$home" --env AIRC_MARKETING_PART=aidemo --env AIRC_AIDEMO_SHOP=$PWD/tools/agent-demo-shop/site --env "AIRC_MARKETING_PORT=$port" --env AIRC_LIVE_SUGGESTIONS=0 \
  ${OPEN_ENV:+--env "$OPEN_ENV"} \
  "$app" --args --engine="$engine" --snapshot "$base/out" --script marketing --ephemeral --data-dir "$home/aidemo" \
  "--host-resolver-rules=MAP *.aircbrowser.com 127.0.0.1:$port" --disable-features=HttpsUpgrades \
  --unsafely-treat-insecure-origin-as-secure=http://steepwell.aircbrowser.com \
  -AppleLanguages '(en-GB)' -AppleLocale en_GB </dev/null
rc=$?
kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
# The take's CLI session files (socket, lock, MCP config) if the app left any: ours only (new since the launch).
for f in $(comm -13 <(echo "$before") <(ls -d "$TMPDIR"/airc-run-* 2>/dev/null | sort)); do echo "removing our leftover $f"; rm -f "$f"; done
echo "== aidemo take $take: exit $rc $(date -u +%H:%M:%S)"
grep -E "aidemo:|marketing: aidemo|FAIL" "$base/out/log.txt" 2>/dev/null | tail -60
ls -la "$base/out/aidemo" 2>/dev/null
exit $rc
