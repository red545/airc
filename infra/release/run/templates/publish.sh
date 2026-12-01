#!/bin/bash
set -euo pipefail
# kit: the upload config is the kit's wrapper around secrets/public-release.env (no values here or in the folder).
export AIRC_PUBLIC_UPLOAD_CONFIG=@@OUT@@/upload-env.sh
export AIRC_MAC_HOST=buildmac
release_stage=$(python3 - <<'PY'
from pathlib import Path
import json,subprocess
out=Path('@@OUT@@');root=Path('@@TREE@@');notes=Path('@@NOTES_TREE@@')
for phase in ['gate','stage','distribution','web-build']:
 assert (out/(phase+'.exit')).read_text().strip()=='0',phase+' not passed'
assert subprocess.check_output(['git','-C',str(notes),'rev-parse','HEAD'],text=True).strip()==(out/'web-build-revision.txt').read_text().strip(), 'Site changed after verification'
stage=Path((out/'stage.txt').read_text().strip());m=json.loads((stage/'release.json').read_text())
assert m['revision']=='BUILDREV_TBD' and m['version']=='@@VERSION@@'
assert m['qualified'] is True and m['qualification']=='fast-gate-v1'
subprocess.run(['python3',str(root/'scripts/release/fast_gate_proof.py'),str(stage/'evidence/fast-gate-result.json'),m['revision']],check=True,stdout=subprocess.DEVNULL)
assert not (stage/'REJECTED-DO-NOT-PUBLISH').exists()
assert (notes/'apps/marketing/src/content/changelog/@@VERSION@@.md').read_bytes()==(stage/'notes.md').read_bytes()
print(stage)
PY
)
if [[ @@DRY@@ == 1 ]]; then
  # kit dry run: every precondition above ran; nothing is uploaded. upload.exit 0 lets the chain go on to the
  # read-only proofs (meaningful in a replay of an already-published release).
  echo "DRY: upload.sh $release_stage --go skipped" > @@OUT@@/upload.log; echo 0 > @@OUT@@/upload.exit; exit 0
fi
set +e
bash @@TREE@@/scripts/release/upload.sh "$release_stage" --go > @@OUT@@/upload.log 2>&1
rc=$?
printf '%s\n' "$rc" > @@OUT@@/upload.exit
exit "$rc"
