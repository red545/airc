# kit: plan-fix.py plan.json: this release's headline checks into the gate, from kit.json (no per-release edits here).
#   gate_force: case or run ids the planner left in the tail that the brief wants in the gate (both engines where the
#               catalog has both); GATE_FORCE (env, comma list) adds more at freeze time.
#   gate_add:   rows with no catalog entry, added to the gate (e.g. a groups.tsv group); each a full plan row.
#   gate_need:  run ids that must be in the gate afterwards (else the freeze stops).
# New checks without a catalog/--extra entry still fail the freeze (plan new_scripts).
import json, os, sys
f = sys.argv[1]; p = json.load(open(f))
kit = json.load(open('@@OUT@@/kit.json'))
force = list(kit.get('gate_force', [])) + [x for x in os.environ.get('GATE_FORCE', '').split(',') if x]
moved = []
for r in list(p['tail']):
    if r['case'] in force or r['id'] in force:
        p['tail'].remove(r)
        r['reason'] = ['HEADLINE (@@AGENT@@ brief): moved from the tail into the gate'] + r.get('reason', [])
        p['gate'].append(r); moved.append(r['id'])
for row in kit.get('gate_add', []):
    if not any(r['id'] == row['id'] for r in p['gate'] + p['tail']):
        row = dict(row); row.setdefault('reason', ['HEADLINE (@@AGENT@@ brief): added by plan-fix'])
        p['gate'].append(row); moved.append(row['id'] + ' (added)')
need = set(kit.get('gate_need', []))
gate_ids = {r['id'] for r in p['gate']}
missing = sorted(need - gate_ids)
other = p.get('new_scripts', [])
p['plan_fix'] = f'@@AGENT@@: moved into the gate: {moved}'
json.dump(p, open(f, 'w'), indent=1)
print(f'plan-fix: moved into the gate {moved}; headline rows missing from the gate: {missing or "none"}; new scripts without an entry: {other or "none"}')
sys.exit(1 if (other or missing) else 0)
