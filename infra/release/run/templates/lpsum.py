import sys,json
for f in sys.argv[1:]:
    app=None
    rows=[]
    for l in open(f):
        if '| ROW ' in l: rows.append(json.loads(l.split('| ROW ',1)[1]))
        if '| VERDICT ' in l:
            v=json.loads(l.split('| VERDICT ',1)[1]); ver=v['app'].split('/apps/')[1].split('/')[0]
            cl=[r['paint_s'] for r in rows if r['kind']=='closed']; fi=[r for r in rows if r['kind']=='first']
            bm=[r.get('before_main_s') for r in rows if r['kind']!='settle']
            print(f, ver, 'warm(closed) paints',cl,'median',v['median_s'],'| cold(first) paint',fi[0]['paint_s'] if fi else None,'before_main',fi[0].get('before_main_s') if fi else None,'| slow_before_main',v['slow_before_main'],'pass',v['pass'],'| load',round(rows[1]['load_before'][0],1))
            rows=[]
