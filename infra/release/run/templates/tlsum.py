import sys,json
for f in sys.argv[1:]:
    for l in open(f):
        if l.startswith('ROW '):
            r=json.loads(l[4:]);print(f.split('/')[-1],r['version'],r['start'],'link→window',r.get('linkWindowSeconds'),'main',r.get('mainWindowSeconds'))
