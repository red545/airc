#!/bin/bash
# release088: mount the public DMG read-only and prove its .DS_Store (and every other non-app volume file) holds no
# /Users/ or /home/ path; print the alias mount-point tag found in .DS_Store. Detaches on every exit path.
set -euo pipefail
dmg=$1; mp=$(mktemp -d /tmp/airc-dsstore.XXXX)
trap 'hdiutil detach -quiet "$mp" 2>/dev/null || hdiutil detach -force -quiet "$mp" 2>/dev/null; rmdir "$mp" 2>/dev/null' EXIT
hdiutil attach -readonly -nobrowse -noverify -noautoopen -mountpoint "$mp" "$dmg" >/dev/null
ls -A "$mp"
[[ -f "$mp/.DS_Store" ]] || { echo "FAIL no .DS_Store"; exit 1; }
echo ".DS_Store sha256 $(shasum -a 256 "$mp/.DS_Store" | cut -c1-16) size $(stat -f %z "$mp/.DS_Store")"
# UTF-16BE and UTF-8 views of the alias: the mount-point tag is stored in both forms.
python3 - "$mp/.DS_Store" <<'PY'
import sys,re
b=open(sys.argv[1],'rb').read()
u=b.decode('utf-16-be',errors='ignore')
paths=set(re.findall(r'/(?:Volumes|Users|home|private|tmp)/[\x20-\x7e]{0,80}',b.decode('latin-1')))|set(re.findall(r'/(?:Volumes|Users|home|private|tmp)/[\x20-\x7e]{0,80}',u))
for x in sorted(paths): print('path in .DS_Store:', re.sub(r'(/Users/|/home/)[^/]+', r'\1<account>', x))
bad=[x for x in paths if x.startswith(('/Users/','/home/'))]
print(('FAIL' if bad else 'PASS')+' .DS_Store has no /Users/ or /home/ path ('+str(len(paths))+' paths seen)')
sys.exit(1 if bad else 0)
PY
hits=$(find "$mp" -path "$mp/Airc.app" -prune -o -type f -print0 | xargs -0 grep -l -a -E '/Users/|/home/' 2>/dev/null || true)
[[ -z $hits ]] || { echo "FAIL volume files with a home path:"; echo "$hits" | sed "s|$mp|<volume>|"; exit 1; }
echo "PASS no volume file outside Airc.app has a home path"
