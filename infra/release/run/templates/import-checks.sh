#!/bin/bash
# release088 (safestorage's import-checks.sh, from release051's diaimport-checks.sh): arcimport3 / diaimport on Chromium, in FRONT with real clicks,
# under the strict UI lock, with a SCRATCH keychain made under its own HOME: `security create-keychain` then writes
# the scratch search list there, so the user's keychain search list is never changed (asserted before and after;
# never "restored" by writing it). Never the login keychain, never Arc's or Dia's own item.
#   import-checks.sh <label> arcimport3|diaimport
set -u
exec < /dev/null
cd "$HOME/arcfork/work/@@AGENT@@" || exit 1
label=$1 script=$2
E="$HOME/arcfork/work/@@AGENT@@-guard/evidence/$label"; mkdir -p "$E"
KCHOME="$E/keychain-home"; mkdir -p "$KCHOME"
KC="$E/$script-scratch.keychain-db"
KCPW="$script-scratch-$(uuidgen)"; SECRET="synthetic-key-$(uuidgen)"
if [[ $script == diaimport ]]; then SERVICE="Airc Test Dia Safe Storage"; SVCESC="Airc\\ Test\\ Dia\\ Safe\\ Storage"; ACCT=Dia
else SERVICE="Airc Test Arc Safe Storage"; SVCESC="Airc\\ Test\\ Arc\\ Safe\\ Storage"; ACCT=Arc; fi
sec() { HOME="$KCHOME" CFFIXED_USER_HOME="$KCHOME" security "$@"; }
before=$(security list-keychains -d user | tr -d '\n')
cleanup() {
  sec delete-keychain "$KC" 2>/dev/null; rm -f "$KC"
  [[ "$(security list-keychains -d user | tr -d '\n')" == "$before" ]] && echo "keychain search list unchanged" || echo "KEYCHAIN LIST CHANGED: tell the lead"
}
trap cleanup EXIT
rm -f "$KC"
sec create-keychain -p "$KCPW" "$KC" || exit 1
[[ "$(security list-keychains -d user | tr -d '\n')" == "$before" ]] || { echo "search list changed by create-keychain"; exit 1; }
sec set-keychain-settings "$KC"
sec add-generic-password -A -s "$SERVICE" -a "$ACCT" -w "$SECRET" "$KC" || exit 1
sec lock-keychain "$KC"    # the app unlocks it itself with the known password
app="$PWD/build/Airc-Chromium.app"; engine=chromium
out="$E/chromium/$script"; home="$E/home/chromium-$script"
data="--data-dir $home/A3 --airc-data-dir=$home/A3 --airc-test=modalDialogs"
FGENV="--env AIRC_REAL_KEYS=1 --env AIRC_LA_AS_OWNER=1"; OPEN="open -n -W"
XKC="--env AIRC_TEST_ARC_KEYCHAIN=$KC --env AIRC_TEST_ARC_KEYCHAIN_PASSWORD=$KCPW --env AIRC_TEST_ARC_SAFE_STORAGE=$SVCESC --env AIRC_TEST_ARC_ACCOUNT=$ACCT --env AIRC_TEST_ARC_SECRET=$SECRET"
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
  if [[ $rc == 75 ]]; then echo "$label $script: UI lock refused, retry $try"; sleep 120; continue; fi
  break
done
echo "== $label chromium $script"
grep -E "^(FAIL|FAIL-ENV|SKIP)" "$out/log.txt" 2>/dev/null | sed 's/^/  /' | cut -c1-600
grep -E "denied|non-destructive|stayed locked" "$out/log.txt" 2>/dev/null | head -8 | sed 's/^/  evidence: /' | cut -c1-300
echo "  pass=$(grep -c '^PASS' "$out/log.txt" 2>/dev/null) fail=$(grep -c '^FAIL' "$out/log.txt" 2>/dev/null)"
pgrep -lx UserNotificationCenter && echo "  WARNING: UserNotificationCenter is running"
exit 0
