"""@@AGENT@@ (brief item 3, HEADLINE): verdict of the signed launch A/B (run-launchab.py), @@VERSION@@ (N) vs @@PREV_VERSION@@ (O).
PASS when: every timed launch of both arms has a LaunchTimeline (>= 6 per arm, no error, none died early), no new crash
report in the window, and @@VERSION@@ is not slower: interactive median N - O <= +50 ms and window median N - O <= +50 ms
(launchfix: signed pb1 vs pb0 interactive medians equal, -30 W; noise between arms ~20-40 ms), and N has no more slow
launches (window -> interactive >= 300 ms) than O. Prints one line; the paired ABBA differences are in the line too.
    launchab-verdict.py launchab-<engine>/rows.json"""
import json, statistics as st, sys
doc = json.load(open(sys.argv[1]))
rows = [r for r in doc['rows'] if not r.get('warm')]
eng = doc['meta']['engine']
bad = [f"{r['arm']}/{r['tag']}: {r.get('error') or 'died early'}" for r in rows
       if r.get('error') or not r.get('alive_at_end') or not (r.get('timeline') or {}).get('interactive')]
by = {}
for r in rows:
    if r.get('error'): continue
    t = r.get('timeline') or {}
    w, i = t.get('window on screen'), t.get('interactive')
    by.setdefault(r['arm'], []).append(dict(round=r.get('round'), window=w, inter=i, w2i=(i - w) if (i and w) else None,
                                            load=r.get('load1_before')))
med = lambda a, k: round(st.median([v[k] for v in by.get(a, []) if v[k] is not None])) if [v for v in by.get(a, []) if v[k] is not None] else None
n_ok = all(len([v for v in by.get(a, []) if v['inter']]) >= 6 for a in ('O', 'N'))
pairs = {}
for k in ('window', 'inter'):
    pairs[k] = [n[k] - o[k] for rnd in sorted({v['round'] for v in by.get('N', [])})
                for n in by['N'] if n['round'] == rnd for o in by.get('O', []) if o['round'] == rnd and n[k] and o[k]]
slow = {a: sum(1 for v in by.get(a, []) if v['w2i'] is not None and v['w2i'] >= 300) for a in ('O', 'N')}
crashes = doc['meta'].get('new_crash_reports', [])
mi, mw = (med('N', 'inter') or 0) - (med('O', 'inter') or 0), (med('N', 'window') or 0) - (med('O', 'window') or 0)
loads = [v['load'] for a in by for v in by[a] if v['load'] is not None]
ok = not bad and n_ok and not crashes and mi <= 50 and mw <= 50 and slow['N'] <= slow['O']
print(f"{'PASS' if ok else 'FAIL'} launchab {eng} signed @@VERSION@@ vs @@PREV_VERSION@@ (fresh clones, {len(by.get('N', []))}+{len(by.get('O', []))} launches): "
      f"interactive median {med('N', 'inter')} vs {med('O', 'inter')} ms ({mi:+.0f}, limit +50; paired {sorted(round(x) for x in pairs['inter'])}); "
      f"window {med('N', 'window')} vs {med('O', 'window')} ms ({mw:+.0f}); window->interactive median {med('N', 'w2i')} vs {med('O', 'w2i')} ms; "
      f"slow (w->i >= 300 ms) {slow['N']}/{len(by.get('N', []))} vs {slow['O']}/{len(by.get('O', []))}; "
      f"load {round(min(loads), 1) if loads else '?'}-{round(max(loads), 1) if loads else '?'}; new crash reports {len(crashes)}"
      + (f"; problems: {bad[:4]}" if bad else ''))
sys.exit(0 if ok else 1)
