"""@@AGENT@@: the @@VERSION@@ delta, ZIP and DMG through aircbrowser.com (relproxy 1581ea1c), from Linux and from buildmac.
For each: full GET sha256/size = published manifest, the peer IP (must not be the Blob region address 3.64.223.116),
and a Range request answers 206 with the right Content-Range and bytes. Also checks that vercel.json still sends
x-vercel-enable-rewrite-caching: 0 for /releases/* and that a plain GET after a Range GET is still a full 200."""
from pathlib import Path
import hashlib, json, subprocess, sys
out = Path('@@OUT@@'); proof = out/'relproxy-proof'; proof.mkdir(exist_ok=True)
stage = Path((out/'stage.txt').read_text().strip()); m = json.loads((stage/'release.json').read_text())
build, version = m['build'], m['version']; assert version == '@@VERSION@@'
vj = json.loads(Path('@@NOTES_TREE@@/apps/marketing/vercel.json').read_text())
hdr = [h for r in vj['headers'] if r['source'] == '/releases/:path*' for h in r['headers']]
assert {'key': 'x-vercel-enable-rewrite-caching', 'value': '0'} in hdr, 'rewrite-caching header gone'
names = [n for n in m['files'] if n.endswith('.delta') and '-@@PREV_BUILD@@.' in n] + [n for n in m['files'] if n.endswith('.zip') or n.endswith('.dmg')]
assert len(names) == 3, names
BLOB_REGION = '3.64.223.116'
script = r'''
set -eu
url=$1; f=$2
trap 'rm -f "$f" "$f.range" "$f.range.h"' EXIT
# Both full GETs have the same low-speed cutoff. Start over on a fresh
# connection only for a timed-out 200 with a partial body. A cached 206,
# a bad hash, or another error must remain visible as a proof failure.
full_get() {
    local phase=$1 dest=$2 attempt metrics rc code peer bytes seconds first
    for attempt in 1 2 3; do
        rc=0
        metrics=$(curl -q -sS --http1.1 -o "$dest" --max-time 600 --speed-limit 1024 --speed-time 30 \
            -w '%{http_code} %{remote_ip} %{size_download} %{time_total} %{time_starttransfer}' "$url") || rc=$?
        read -r code peer bytes seconds first <<< "$metrics"
        echo "$phase attempt=$attempt rc=$rc status=$code bytes=$bytes ttfb=$first seconds=$seconds" >&2
        if [[ $rc == 0 ]]; then
            if [[ $phase == full ]]; then echo "$code $peer $bytes $seconds"
            else echo "$code $peer $bytes"; fi
            return 0
        fi
        if [[ $rc != 28 || $code != 200 || $bytes -le 0 || $attempt == 3 ]]; then return "$rc"; fi
        sleep "$attempt"
    done
}
full_get full "$f"
shasum -a 256 "$f" 2>/dev/null || sha256sum "$f"
curl -q -sS --http1.1 -r 1000-2023 -o "$f.range" -D "$f.range.h" -w '%{http_code} %{remote_ip} %{size_download}\n' --max-time 60 "$url"
grep -i '^content-range' "$f.range.h"; grep -i '^x-vercel-cache' "$f.range.h" || true
dd if="$f" bs=1 skip=1000 count=1024 2>/dev/null | cmp - "$f.range"
echo RANGE-BYTES-OK
full_get after-range /dev/null
'''
results = {}
for where in ['linux', 'buildmac']:
    for name in names:
        url = f'https://aircbrowser.com/releases/{version}/{build}/{name}'
        if where == 'linux':
            r = subprocess.run(['bash', '-c', script, 'x', url, str(proof/('tmp-'+name))], capture_output=True, text=True)
        else:
            r = subprocess.run(['ssh', 'buildmac', 'mkdir -p ~/arcfork/work/@@AGENT@@-relproxy.noindex && bash -s -- '+url+' arcfork/work/@@AGENT@@-relproxy.noindex/'+name],
                               input=script, capture_output=True, text=True)
        lines = r.stdout.split('\n')
        (proof/f'{where}-{name}.log').write_text(r.stdout + r.stderr)
        r.check_returncode()
        timeouts = [line for line in r.stderr.splitlines() if ' rc=28 ' in line]
        for timeout in timeouts:
            print(f'RETRY {where} {name}: {timeout}', flush=True)
        code, ip, size, secs = lines[0].split()
        digest = lines[1].split()[0]
        rcode, rip, rsize = lines[2].split()
        crange = next((l for l in lines if l.lower().startswith('content-range')), '')
        plain = next(l for l in lines[3:] if l and l[0].isdigit() and len(l.split()) == 3 and not l.lower().startswith('content'))
        rec = m['files'][name]
        res = dict(url=url, status=code, peer=ip, bytes=int(size), seconds=float(secs), sha256=digest,
                   shaMatches=digest == rec['sha256'] and int(size) == rec['size'], range=dict(status=rcode, peer=rip, bytes=int(rsize), contentRange=crange.strip(), bytesMatch='RANGE-BYTES-OK' in r.stdout),
                   plainAfterRange=plain, timeouts=timeouts)
        assert code == '200' and res['shaMatches'], (where, name, res)
        assert BLOB_REGION not in (ip, rip, plain.split()[1]), (where, name, 'served from the Blob region address')
        assert rcode == '206' and int(rsize) == 1024 and crange.lower() == 'content-range: bytes 1000-2023/' + str(rec['size']) and res['range']['bytesMatch'], (where, name, res)
        assert plain.split()[0] == '200' and int(plain.split()[2]) == rec['size'], (where, name, 'plain GET after Range not full 200')
        results[f'{where}:{name}'] = res
        print(f'PASS {where} {name}: {size} B sha256 ok from {ip} in {secs} s; Range 206 {crange.strip()}', flush=True)
subprocess.run(['ssh', 'buildmac', 'rm -rf ~/arcfork/work/@@AGENT@@-relproxy.noindex'], check=True)
(proof/'result.json').write_text(json.dumps({'passed': True, 'build': build, 'results': results}, indent=2) + '\n')
print('PASS relproxy: delta, ZIP and DMG via aircbrowser.com from Linux and buildmac (published sha256, Range 206, not ' + BLOB_REGION + ')')
