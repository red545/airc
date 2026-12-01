from pathlib import Path
import subprocess,json,os
out=Path('@@OUT@@'); root=Path('@@TREE@@')
stage=Path((out/'stage.txt').read_text().strip()); m=json.loads((stage/'release.json').read_text());build=m['build']
assert m['revision']=='BUILDREV_TBD' and m['version']=='@@VERSION@@'
assert m['qualification']=='fast-gate-v1' and m['qualified'] is True
assert f'Airc-{build}-@@PREV_BUILD@@.delta' in m['files']
subprocess.run(['python3',str(root/'scripts/release/upload.py'),str(stage),'--verify-only'],check=True,stdout=(out/'verify-only.log').open('w'),stderr=subprocess.STDOUT)
subprocess.run(['ssh','buildmac','mkdir -p arcfork/work/@@AGENT@@-delta.noindex'],check=True)
subprocess.run(['scp',str(out/'delta-proof.sh'),str(out/'continuity-proof.py'),str(stage/f'Airc-{build}-@@PREV_BUILD@@.delta'),'buildmac:arcfork/work/@@AGENT@@-delta.noindex/'],check=True)
subprocess.run(['ssh','buildmac',f'bash arcfork/work/@@AGENT@@-delta.noindex/delta-proof.sh {build} @@PREV_BUILD@@'],check=True,stdout=(out/'real-delta-proof.log').open('w'),stderr=subprocess.STDOUT)
subprocess.run(['ssh','buildmac',f'python3 arcfork/work/@@AGENT@@-delta.noindex/continuity-proof.py {build}'],check=True,stdout=(out/'continuity-proof.json').open('w'))
# kit: the release record says Engine: official, packaging used it, and the signed framework is the engine named in kit.json.
notes=(stage/'notes.md').read_text(); assert 'Engine: official.' in notes, 'release record does not say Engine: official.'
pl=(stage/'evidence/package.log').read_text(errors='replace'); assert 'NON-OFFICIAL' not in pl, 'packaged on the non-official engine'
fw=f'arcfork/updates-cache/public/{build}/Airc.app/Contents/Frameworks/Airc Framework.framework/Versions/Current/Airc Framework'
r=subprocess.run(['ssh','buildmac',f'stat -f %z "{fw}"; dwarfdump --uuid "{fw}"; /usr/libexec/PlistBuddy -c "Print :AircEngineBuild" arcfork/updates-cache/public/{build}/Airc.app/Contents/Info.plist || true'],check=True,capture_output=True,text=True).stdout
(out/'signed-engine.txt').write_text(r); size=int(r.split()[0])
assert '@@ENGINE_UUID@@' in r and 240_000_000 < size < 270_000_000, r
# Exact public inventory plus expanded ZIP, using the cut's unchanged scanner and allowlist.
names=list(m['files'])+['release.json','SHA256SUMS','evidence/package.log']
for name in names:assert not Path(name).is_absolute() and '..' not in Path(name).parts
inventory=out/'privacy-transfer-files.txt';inventory.write_text('\n'.join(names)+'\n')
subprocess.run(['ssh','buildmac','mkdir -p arcfork/work/@@AGENT@@-verify.noindex'],check=True)
subprocess.run(['rsync','-az','--files-from='+str(inventory),str(stage)+'/', 'buildmac:arcfork/work/@@AGENT@@-verify.noindex/stage/'],check=True)
# kit: the public privacy scanner is the kit's copy (infra/release/public-privacy-scan.py, copied into kit/ at render).
# It reads the operator's private values from the private pattern file; those go to buildmac only for the scan, in a
# mode-600 file inside the verify folder, and are deleted right after. The private repo's name is added from origin.
import tempfile
pp=Path(os.environ.get('AIRC_PRIVATE_PATTERNS','@@ARCFORK@@/private-patterns.txt'))
assert pp.is_file(), 'no private-patterns.txt (infra/launch/make-private-patterns.sh)'
origin=subprocess.check_output(['git','-C',str(root),'remote','get-url','origin'],text=True).strip()
with tempfile.NamedTemporaryFile('w',delete=False) as extra: extra.write(origin.rstrip('/').removesuffix('.git').rsplit('/',1)[-1]+'\n')
v='arcfork/work/@@AGENT@@-verify.noindex'
subprocess.run(['scp',str(out/'kit/public-privacy-scan.py'),str(out/'dsstore-check.sh'),'buildmac:'+v+'/'],check=True)
subprocess.run(['ssh','buildmac',f'umask 077; cat > {v}/private-patterns.txt'],stdin=pp.open('rb'),check=True)
subprocess.run(['ssh','buildmac',f'umask 077; cat > {v}/private-extra.txt'],stdin=open(extra.name,'rb'),check=True); os.unlink(extra.name)
try:
    with (out/'public-privacy-scan.log').open('w') as log:
        subprocess.run(['ssh','buildmac',f'export AIRC_SCAN_ROOT="$HOME/arcfork/work/@@AGENT@@-tools" AIRC_SCAN_WORK="$HOME/{v}" AIRC_PRIVATE_PATTERNS="$HOME/{v}/private-patterns.txt" AIRC_PRIVATE_EXTRA="$HOME/{v}/private-extra.txt"; python3 {v}/public-privacy-scan.py {v}/stage'],check=True,stdout=log,stderr=subprocess.STDOUT)
finally:
    subprocess.run(['ssh','buildmac',f'rm -f {v}/private-patterns.txt {v}/private-extra.txt'],check=False)
# release088: the first DMG packaged at /Volumes/Airc: its .DS_Store (and every volume file) must hold no /Users/ path.
with (out/'dsstore-check.log').open('w') as log:
    subprocess.run(['ssh','buildmac','bash arcfork/work/@@AGENT@@-verify.noindex/dsstore-check.sh arcfork/work/@@AGENT@@-verify.noindex/stage/Airc-@@VERSION@@.dmg'],check=True,stdout=log,stderr=subprocess.STDOUT)
(out/'distribution.exit').write_text('0\n')
