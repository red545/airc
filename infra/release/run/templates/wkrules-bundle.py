"""@@AGENT@@: wkrules (50b6362e) ships Contents/Resources/BlockingRules (rules.json + <id>.lzfse, ~15.8 MB).
Proves it is inside the signed, notarized @@VERSION@@: listed in the stage ZIP (Linux), present in the stapled app on
buildmac, sealed by the code signature (CodeResources), and the app passes codesign --strict, spctl and stapler."""
from pathlib import Path
import json, subprocess, zipfile
out = Path('@@OUT@@')
stage = Path((out / 'stage.txt').read_text().strip()); m = json.loads((stage / 'release.json').read_text())
build, version = m['build'], m['version']; assert version == '@@VERSION@@'
res = {'build': build}
with zipfile.ZipFile(stage / f'Airc-{version}.zip') as z:
    rows = [(i.filename, i.file_size) for i in z.infolist() if '/Contents/Resources/BlockingRules/' in i.filename and not i.is_dir()]
res['zip'] = rows
assert any(n.endswith('/rules.json') for n, _ in rows) and any(n.endswith('.lzfse') and s > 10_000_000 for n, s in rows), rows
app = f'~/arcfork/updates-cache/public/{build}/Airc.app'
cmd = (f'set -e; A={app}; ls -l "$A/Contents/Resources/BlockingRules"; du -sk "$A/Contents/Resources/BlockingRules"; '
       f'grep -c "Resources/BlockingRules/" "$A/Contents/_CodeSignature/CodeResources"; '
       f'codesign --verify --deep --strict "$A" && echo CODESIGN-OK; spctl -a -t exec -vv "$A" 2>&1; '
       f'xcrun stapler validate "$A" 2>&1 | tail -1')
r = subprocess.run(['ssh', 'buildmac', cmd], capture_output=True, text=True, timeout=300)
res['mac'] = r.stdout; res['rc'] = r.returncode
print(r.stdout, r.stderr)
assert r.returncode == 0 and 'CODESIGN-OK' in r.stdout and 'accepted' in r.stdout and 'Notarized Developer ID' in r.stdout \
    and 'worked' in r.stdout, 'bundle check failed'
res['passed'] = True
(out / 'wkrules-bundle.json').write_text(json.dumps(res, indent=2) + '\n')
print('PASS BlockingRules in the signed, notarized, stapled @@VERSION@@', build)
