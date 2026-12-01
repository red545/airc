#!/bin/bash
# release088 (copy of artifacts/diaimport/run/checks.sh, evidence folder renamed). buildmac: checks.sh <work dir> <label> <script...>; each launch under the strict UI lock, dedicated session; a stuck
# app is stopped by its exact PID (ui-launch.json), never by name. arcimport3 and diaimport run in FRONT with real clicks
# (AIRC_REAL_KEYS=1, AIRC_LA_AS_OWNER=1) and a SCRATCH keychain made here (never the login keychain, never Arc's item);
# the keychain is deleted on every exit path. ENGINES="webkit chromium" by default.
set -u
exec < /dev/null
cd "$1" || exit 1; label=$2; shift 2
OUT="$HOME/arcfork/work/@@AGENT@@-diaevidence/$label"; mkdir -p "$OUT"
KC="$HOME/arcfork/work/@@AGENT@@-diaevidence/dia-scratch.keychain-db"
KCPW="dia-scratch-$(uuidgen)"; SECRET="synthetic-dia-key-$(uuidgen)"; SERVICE="Airc Test Dia Safe Storage"
SVCESC="Airc\\ Test\\ Dia\\ Safe\\ Storage"; ACCT=Dia
before=$(security list-keychains -d user | tr -d '\n')
cleanup() {
  security delete-keychain "$KC" 2>/dev/null; rm -f "$KC"
  after=$(security list-keychains -d user | tr -d '\n')
  [[ "$after" == "$before" ]] || { echo "KEYCHAIN LIST CHANGED, restoring"; eval "security list-keychains -d user -s $before"; }
}
trap cleanup EXIT
rm -f "$KC"
security create-keychain -p "$KCPW" "$KC" || exit 1
# create-keychain may add it to the user's search list: put the list back exactly, so nothing else ever sees it.
eval "security list-keychains -d user -s $before"
[[ "$(security list-keychains -d user | tr -d '\n')" == "$before" ]] || { echo "search list not restored"; exit 1; }
security set-keychain-settings "$KC"
security add-generic-password -A -s "$SERVICE" -a Dia -w "$SECRET" "$KC" || exit 1
security lock-keychain "$KC"    # the app unlocks it itself with the known password
echo "scratch keychain ready (service '$SERVICE', list unchanged)"
for engine in ${ENGINES:-webkit chromium}; do
  app="$PWD/build/Airc.app"; [[ $engine == chromium ]] && app="$PWD/build/${CHAPP:-Airc-Chromium.app}"
  for script in "$@"; do
    data="--ephemeral --data-dir $OUT/home/$engine-$script/data"
    case $script in
      arcimport2) data="$data --host-resolver-rules=MAP\ chromewebstore.google.com\ 127.0.0.1 --disable-features=HttpsUpgrades";;
      arcimport3|diaimport) data="--data-dir $OUT/home/$engine-$script/A3 --airc-data-dir=$OUT/home/$engine-$script/A3 --airc-test=modalDialogs";;
    esac
    FGENV=""; OPEN="open -g -n -W"; XKC=""
    if [[ $script == arcimport3 || $script == diaimport ]]; then
      FGENV="--env AIRC_REAL_KEYS=1 --env AIRC_LA_AS_OWNER=1"; OPEN="open -n -W"
      XKC="--env AIRC_TEST_ARC_KEYCHAIN=$KC --env AIRC_TEST_ARC_KEYCHAIN_PASSWORD=$KCPW --env AIRC_TEST_ARC_SAFE_STORAGE=$SVCESC --env AIRC_TEST_ARC_ACCOUNT=$ACCT --env AIRC_TEST_ARC_SECRET=$SECRET"
    fi
    out="$OUT/$engine/$script"; home="$OUT/home/$engine-$script"
    for try in 1 2 3 4 5 6 7 8 9 10; do
      rm -rf "$out" "$home"; mkdir -p "$out" "$home/Library" "$home/A3"
      AIRC_UI_DEDICATED_SESSION=1 AIRC_UI_LOCK_STRICT=1 python3 scripts/ui-check-lock.py bash -c '
        '"$OPEN"' --env "CFFIXED_USER_HOME='"$home"'" --env AIRC_UI_DEDICATED_SESSION=1 '"$FGENV"' '"$XKC"' --env AIRC_MEDIA_PROMPT_CHECKS=0 \
          "'"$app"'" --args --engine='"$engine"' --snapshot "'"$out"'" --script '"$script"' '"$data"' &
        opener=$!
        for i in $(seq 1 330); do kill -0 $opener 2>/dev/null || exit 0; sleep 1; done
        echo "runner: still running after 330 s, stopping by exact PID" >> "'"$out"'/runner.txt"
        pid=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))[\"pid\"])" "'"$out"'/ui-launch.json" 2>/dev/null)
        if [[ -n $pid ]] && ps -ww -p $pid -o args= | grep -q -- "--snapshot '"$out"' "; then kill -TERM $pid; sleep 3; kill -KILL $pid 2>/dev/null; fi
        kill $opener 2>/dev/null; exit 0'
      rc=$?
      if [[ $rc == 75 ]]; then echo "$label $engine $script: UI lock refused, retry $try"; sleep 120; continue; fi
      break
    done
    echo "== $label $engine $script"
    grep -E "^(FAIL|FAIL-ENV|SKIP|NOTE|note)" "$out/log.txt" 2>/dev/null | grep -v '^note: wrote' | sed 's/^/  /' | cut -c1-600
    echo "  pass=$(grep -c '^PASS' "$out/log.txt" 2>/dev/null) fail=$(grep -c '^FAIL' "$out/log.txt" 2>/dev/null)"
    pgrep -lx UserNotificationCenter && echo "  WARNING: UserNotificationCenter is running"
  done
done
exit 0  # release088: the pgrep line above made checks.sh exit 1 when all was green (release046 lesson); counts are judged by agents-smoke.sh
