# kit: plan-fix.py plan.json: this release's headline checks into the gate, from kit.json (no per-release edits here).
#   gate_force: case or run ids the planner left in the tail that the brief wants in the gate (both engines where the
#               catalog has both); GATE_FORCE (env, comma list) adds more at freeze time.
#   gate_add:   rows with no catalog entry, added to the gate (e.g. a groups.tsv group); each a full plan row.
#   gate_need:  run ids that must be in the gate afterwards (else the freeze stops).
#   new_scripts_ruled: {script: "LEAD <time>: <ruling>"}: scenario names the planner calls new that the lead ruled not
#               new for this cut (release106: relaunch halves in a changed Debug file that never had a catalog row).
#               Only those exact names, each with a non-empty ruling; they're printed in plan.txt and kept in plan.json.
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
ruled = kit.get('new_scripts_ruled', {}) or {}
other = [s for s in p.get('new_scripts', []) if not str(ruled.get(s, '')).strip()]
for s in p.get('new_scripts', []):
    if s not in other:
        print(f'plan-fix: new script {s} ruled not new: {ruled[s]}')
p['new_scripts_ruled'] = {s: ruled[s] for s in p.get('new_scripts', []) if s not in other}
p['plan_fix'] = f'@@AGENT@@: moved into the gate: {moved}'
json.dump(p, open(f, 'w'), indent=1)
print(f'plan-fix: moved into the gate {moved}; headline rows missing from the gate: {missing or "none"}; new scripts without an entry: {other or "none"}')
sys.exit(1 if (other or missing) else 0)
