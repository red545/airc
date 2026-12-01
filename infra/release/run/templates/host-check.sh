#!/bin/bash
# release088 (safestorage's host-check.sh, from chromeaccept's ca-host.sh): engine/host/acceptance.mjs under buildmac's strict UI-check lock
# (exit 75 = refused: retry in 60 s). host-check.sh <run name> <host app> <scenario>  (env passes through: AIRC_WRITE_APP)
cd "$HOME/arcfork/work/@@AGENT@@" || exit 1
name=$1 host=$2; shift 2
NODE=$HOME/arcfork/chromium/src/third_party/node/mac_arm64/node-darwin-arm64/bin/node
# System prompt watch for the keychain cases (engine/host/promptwatch.swift).
PW=$HOME/arcfork/work/@@AGENT@@-guard/promptwatch
[ -x "$PW" ] || swiftc -O engine/host/promptwatch.swift -o "$PW" || exit 1
export AIRC_PROMPTWATCH=$PW
d="$HOME/arcfork/work/@@AGENT@@-guard/hostruns/$name"; mkdir -p "$HOME/arcfork/work/@@AGENT@@-guard/hostruns"
for attempt in 1 2 3 4 5 6 7 8 9 10; do
  rm -rf "$d"
  AIRC_UI_LOCK_STRICT=1 python3 scripts/ui-check-lock.py "$NODE" engine/host/acceptance.mjs "$host" "$d" "$@" </dev/null
  rc=$?; [ $rc -ne 75 ] && break; echo "lock refused; retry in 60 s"; sleep 60
done
echo "== host $name: exit $rc"
exit $rc
