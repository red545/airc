"""@@AGENT@@ (brief item 3): linkpaint of the signed @@VERSION@@ must be within noise of @@PREV_VERSION@@ (same run, fresh
clones of both). Warm (closed-app) median: new - old <= 0.15 s (0.1.72-0.1.74 runs varied ~0.1 s between arms), and
linkpaint's own verdict PASS for @@VERSION@@. Usage: lp-noise.py linkpaint-<engine>.log"""
import re as _re
import json, sys
rows, v = [], {}
for l in open(sys.argv[1]):
    if '| ROW ' in l: rows.append(json.loads(l.split('| ROW ', 1)[1]))
    if '| VERDICT ' in l:
        d = json.loads(l.split('| VERDICT ', 1)[1]); ver = d['app'].split('/apps/')[1].split('/')[0]
        first = [r for r in rows if r['kind'] == 'first']
        v[ver] = dict(median=d['median_s'], ok=d['pass'], cold=first[0]['paint_s'] if first else None,
                      load=round(rows[1]['load_before'][0], 1) if len(rows) > 1 else None); rows = []
assert {'@@VERSION@@', '@@PREV_VERSION@@'} <= set(v), v
n, o = v['@@VERSION@@'], v['@@PREV_VERSION@@']; d = n['median'] - o['median']
ok = n['ok'] and d <= 0.15
print(f"{'PASS' if ok else 'FAIL'} linkpaint {_re.search(r'linkpaint-([a-z]+)', sys.argv[1]).group(1)} within noise: @@VERSION@@ warm median {n['median']} s vs @@PREV_VERSION@@ {o['median']} s "
      f"(diff {d:+.3f}, limit +0.15); cold {n['cold']} vs {o['cold']}; linkpaint pass {n['ok']}; load {n['load']}/{o['load']}")
sys.exit(0 if ok else 1)
