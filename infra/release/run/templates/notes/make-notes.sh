#!/bin/bash
# kit: notes branch = origin/main (or NOTES_BASE) + notes commit + changelog copy. make-notes.sh [extra items...]
# The notes text lives in notes/lines.json; this only formats, runs whatsnew.py and commits in the notes worktree.
set -euo pipefail
cd @@NOTES_TREE@@
git fetch -q origin; git reset -q --hard ${NOTES_BASE:-origin/main}  # NOTES_BASE=<cut> when the lead cuts below main
python3 @@OUT@@/notes/write-notes.py "$@"
python3 scripts/release/whatsnew.py update @@VERSION@@ >/dev/null
python3 - <<'PY'
import json,pathlib
p=pathlib.Path('apps/browser/Resources/WhatsNew.json'); d=json.loads(p.read_text()); h=d['releases'][0]; assert h['version']=='@@VERSION@@'
icons=json.loads(pathlib.Path('@@OUT@@/notes/icons.json').read_text())
for l in h['highlights']:
    if l['title'] in icons: l['icon']=icons[l['title']]
    assert len(l['detail'])>60, l   # release050: WhatsNewTests fail on short details
assert len(h['highlights'])<=7
p.write_text(json.dumps(d,indent=2,ensure_ascii=False)+'\n')
PY
python3 scripts/release/whatsnew.py update @@VERSION@@ >/dev/null; python3 scripts/release/whatsnew.py check
python3 scripts/release/whatsnew.py show @@VERSION@@
subject=$(python3 -c "import json;print(json.load(open('@@OUT@@/notes/lines.json'))['subject'])")
git add apps/browser/Resources/WhatsNew.json docs/release-notes-beta.md scripts/release/whatsnew-titles.json
git commit -q -m "Prepare @@VERSION@@ release notes and What's new: $subject

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
cp docs/release-notes-beta.md apps/marketing/src/content/changelog/@@VERSION@@.md
git add apps/marketing/src/content/changelog/@@VERSION@@.md
git commit -q -m "@@VERSION@@ changelog

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
git log --oneline -3
