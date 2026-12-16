#!/bin/bash
set -euo pipefail
# On the build Mac: apply a staged public delta to its published base (read only) and compare the result with the
# pending signed target in the release cache (read only). Writes only under ~/arcfork/work/release088-delta.noindex.
# kitfix6 (release107): Apple's CloudKit ticket-delivery can answer HTTP 503 for ~30 min; `stapler validate` then
# fails with "Error 68". Retry exactly that, every AIRC_STAPLER_RETRY_EVERY s (120) for at most AIRC_STAPLER_RETRY_S s
# (2400); any other failure, or the limit, fails as before.
stapler_validate() {
 local out rc t=0 max=${AIRC_STAPLER_RETRY_S:-2400} every=${AIRC_STAPLER_RETRY_EVERY:-120}
 while :; do
  out=$(xcrun stapler validate "$1" 2>&1) && rc=0 || rc=$?
  printf '%s\n' "$out"
  [[ $rc == 0 ]] && return 0
  grep -q 'The validate action failed! Error 68' <<< "$out" || return "$rc"
  (( t + every <= max )) || { echo "stapler validate: Error 68 for ${t} s (Apple ticket-delivery), giving up"; return "$rc"; }
  echo "stapler validate: Error 68 (Apple ticket-delivery 503); retry in ${every} s (${t} of ${max} s)"
  sleep "$every"; t=$((t + every))
 done
}
target_build=${1:?target build}; base_build=${2:?base build}
base="$HOME/arcfork/updates-cache/public/$base_build/Airc.app"
target="$HOME/arcfork/updates-cache/public/$target_build/Airc.app"
work="$HOME/arcfork/work/@@AGENT@@-delta.noindex"
test -f "$HOME/arcfork/updates-cache/public/$base_build/published"
trap 'rm -rf ~/arcfork/work/@@AGENT@@-delta.noindex/reconstructed.app' EXIT
rm -rf ~/arcfork/work/@@AGENT@@-delta.noindex/reconstructed.app
"$HOME/arcfork/tools/sparkle/bin/BinaryDelta" apply "$base" "$work/reconstructed.app" "$work/Airc-$target_build-$base_build.delta"
codesign --verify --deep --strict "$work/reconstructed.app"
stapler_validate "$work/reconstructed.app"
python3 - "$target" "$work/reconstructed.app" "$base_build" "$target_build" <<'COMPARE'
import hashlib,os,pathlib,stat,sys
def inventory(root):
    root=pathlib.Path(root); result={}
    for folder, dirs, files in os.walk(root,followlinks=False):
        for name in dirs+files:
            p=pathlib.Path(folder)/name; relative=str(p.relative_to(root))
            if p.is_symlink(): result[relative]=('link',os.readlink(p))
            elif p.is_file(): result[relative]=('file',hashlib.sha256(p.read_bytes()).hexdigest(),stat.S_IMODE(p.stat().st_mode))
    return result
before=inventory(sys.argv[1]); after=inventory(sys.argv[2])
assert before==after,'Reconstructed bundle differs'
print(f'PASS actual {sys.argv[3]} → {sys.argv[4]} delta: {len(before)} file/link entries match; all file hashes, modes and symlink targets identical')
COMPARE
echo 'PASS reconstructed app Developer ID signature and notarization ticket'
fw='Contents/Frameworks/Airc Framework.framework/Versions/Current/Airc Framework'
b=$(shasum -a 256 "$base/$fw" | cut -d' ' -f1); r=$(shasum -a 256 "$work/reconstructed.app/$fw" | cut -d' ' -f1); t=$(shasum -a 256 "$target/$fw" | cut -d' ' -f1)
[[ $r == "$t" ]]
# kit (release088 / release051 lessons): engine_mode unchanged = base and reconstructed carry the same UUID and their
# code bytes before LC_CODE_SIGNATURE are IDENTICAL (a file sha can differ from re-signing alone); new = the base carries
# the previous UUID, the reconstructed one the new UUID, and the code bytes DIFFER.
dwarfdump --uuid "$base/$fw" | grep -q @@PREV_ENGINE_UUID@@
dwarfdump --uuid "$work/reconstructed.app/$fw" | grep -q @@ENGINE_UUID@@
codebytes() { local off; off=$(otool -l "$1" | awk '/LC_CODE_SIGNATURE/{f=1} f&&/dataoff/{print $2; exit}'); [[ -n $off ]]; head -c "$off" "$1" | shasum -a 256 | cut -d' ' -f1; echo "$off" >&2; }
bc=$(codebytes "$base/$fw"); rc=$(codebytes "$work/reconstructed.app/$fw")
if [[ @@ENGINE_MODE@@ == unchanged ]]; then
  [[ $bc == "$rc" ]] || { echo "FAIL engine code bytes differ although the engine is unchanged: $bc -> $rc"; exit 1; }
  echo "PASS engine unchanged @@PREV_VERSION@@ -> @@VERSION@@ (code bytes $rc identical): reconstructed = target, engine @@ENGINE_READY8@@ UUID @@ENGINE_UUID@@"
else
  [[ $bc != "$rc" ]] || { echo "FAIL engine code bytes identical although the engine is new: $rc"; exit 1; }
  echo "PASS engine new @@PREV_VERSION@@ -> @@VERSION@@ (UUID @@PREV_ENGINE_UUID@@ -> @@ENGINE_UUID@@, code bytes differ): reconstructed = target"
fi
echo "engine framework bytes: base $(stat -f %z "$base/$fw"), reconstructed $(stat -f %z "$work/reconstructed.app/$fw")"
echo "PASS engine framework: base $b, reconstructed $r (= target; engine changed: $([[ $b != "$r" ]] && echo yes || echo NO)), UUID $(dwarfdump --uuid "$work/reconstructed.app/$fw" | awk '{print $2}')"
for app in "$base" "$work/reconstructed.app"; do
  echo "helpers in $([[ $app == "$base" ]] && echo base || echo reconstructed):"
  find "$app/Contents/Frameworks/Airc Framework.framework/Versions" -maxdepth 3 -name 'Airc Helper*.app' -print0 | sort -z | while IFS= read -r -d '' h; do
    printf '  %s -> %s\n' "$(basename "$h")" "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$h/Contents/Info.plist")"
  done
done
ls -l "$work/Airc-$target_build-$base_build.delta" | awk '{print "delta bytes", $5}'
