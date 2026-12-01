"""Outside curl checks after publication; verifies immutable bytes as well as both live pointers."""
from pathlib import Path
import hashlib,json,subprocess,sys,xml.etree.ElementTree as ET
stage=Path(sys.argv[1]);m=json.loads((stage/'release.json').read_text())
out=Path('@@OUT@@/public-proof');out.mkdir(exist_ok=True)
ns='{http://www.andymatuschak.org/xml-namespaces/sparkle}'
def get(url,name):
 p=out/name
 subprocess.run(['curl','--http1.1','--fail','--silent','--show-error','--location','--retry','3','--max-time','180','--speed-limit','1024','--speed-time','20',url,'-o',str(p)],check=True)
 return p
latest=get('https://aircbrowser.com/latest.json?@@AGENT@@='+m['build'],'live-latest.json')
assert latest.read_bytes()==(stage/'latest.json').read_bytes(),'Live latest differs byte-for-byte'
feed=get('https://aircbrowser.com/appcast.xml?@@AGENT@@='+m['build']+'-'+str(__import__('time').time_ns()),'live-appcast.xml')
assert feed.read_bytes()==(stage/'uploaded-appcast.xml').read_bytes(),'Live merged appcast differs byte-for-byte'
items=ET.parse(feed).findall('./channel/item')
item=next(i for i in items if i.findtext(ns+'version')==m['build'])
assert item.findtext(ns+'channel')=='stable'
assert item.findtext(ns+'shortVersionString')=='@@VERSION@@'
assert item.findtext(ns+'releaseNotesLink')=='https://aircbrowser.com/changelog#v@@VERSION@@'
expected=ET.parse(stage/'appcast.xml').find('./channel/item')
assert ET.tostring(item)==ET.tostring(expected),'Live appcast item differs'
# Old saved links must still redirect rather than download HTML.
headers=out/'legacy-notes-redirect.headers'
legacy='https://aircbrowser.com/releases/@@PREV_VERSION@@/@@PREV_BUILD@@/notes.html'
subprocess.run(['curl','--http1.1','--fail','--silent','--show-error','--max-time','45','-D',str(headers),'-o','/dev/null',legacy],check=True)
lines=headers.read_text().splitlines()
assert any(' 307 ' in line for line in lines), 'Legacy redirect lost'
assert any(line.lower().startswith('location:') and line.strip().endswith('/changelog#v@@PREV_VERSION@@') for line in lines), 'Legacy notes target changed'
results=[]
for name,record in m['files'].items():
 # The legacy notes.html website route deliberately redirects to the changelog.
 # Verify its immutable payload at the public Blob origin instead.
 base='https://hpqylr02za4pig6a.public.blob.vercel-storage.com' if name=='notes.html' else 'https://aircbrowser.com'
 p=get(base+'/releases/'+m['version']+'/'+m['build']+'/'+name,name)
 with p.open('rb') as f:digest=hashlib.file_digest(f,'sha256').hexdigest()
 assert digest==record['sha256'] and p.stat().st_size==record['size'],'Public bytes differ: '+name
 results.append({'file':name,**record,'verified':True})
(out/'result.json').write_text(json.dumps({'version':m['version'],'build':m['build'],'transport':'HTTP/1.1','liveLatestByteEqual':True,'liveMergedAppcastByteEqual':True,'verified':results},indent=2)+'\n')
print('PASS outside curl: Stable latest/appcast identity and every published file size/SHA256')
