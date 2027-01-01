#!/usr/bin/env python3
"""Release smokes by change: pick, order, estimate and run the test-build smokes a release needs.

  smokes.py plan    [--from REV] [--to REV] [--extra FILE] [--allow ID=REGEX[:MAX]]… [--json OUT]   dry run
  smokes.py run     --plan PLAN.json --tier gate|tail --work NAME --out DIR [--allow ID=REGEX[:MAX]]…
  smokes.py rerun   --plan PLAN.json --ids ID[,ID…] --work NAME --out DIR --release X [--groups F] [--allow …]
  smokes.py tail-status [--status DIR]                                     the last release tail, for the lead
  smokes.py blockers    [--status DIR]                                     exit 1 if the next release must wait

RERUNS of a previous release's tail reds (kitfix5) use `rerun`, never `run --tier tail`: it runs the given rows
on that tail's own test build (--work must be the record's). Selecting either member of a shared-data pair runs
both in fresh scratch data. Reusing an output directory keeps earlier evidence in place and prints the new path.
The rerun keeps its state in rerun-smokes.json and only ADDS its
results to the tail's record (`reruns` in status/release-tail.json and status/release-tails/<release>.json). A red
whose latest rerun on the same build is PASS no longer blocks; crash/hang-class reds still need the lead. A final
tail's record is kept in status/release-tails/ (written by the tail, blockers and tail-status), so a later run that
rewrites release-tail.json (release095: an older smokes.py's `run --tier tail` reset it to "running, 0 done" and an
autofreeze froze on "OK") is judged against the record. blockers fails closed on "running, 0 done".
A tail that YIELDS to another release's staging (rc 75) is resumed by the next `run --tier tail` of the same release,
work and plan rev (kitfix6): same `started`, results kept, only the rows left run; never a reset to 0 results.

The catalog (smoke-catalog.json) lists every smoke releases ran since 0.1.61 with the paths it covers. The gate
runs the core set plus every smoke whose paths, Debug check file or SnapshotRunner case changed since the last
release (--from, default: the last `Source:` line in docs/release-notes-beta.md), within a 15-min budget. HEADLINE
checks (the check is new or changed since the last release AND its own product paths changed) always run at the gate:
the budget is raised by their cost and the plan says so. A lead-ruled --allow line (an exact FAIL line, at most MAX
per run) excuses that FAIL and lowers the run's PASS want by the lines it excused; the plan/state json records it.
A rule given for a case also covers its subset cases (catalog `subset_of`, e.g. agentpane2-posted → -ux3, -needsyou).
STANDING rulings (standing-rulings.json, the lead's rulings that hold until lifted) join every plan and run by
themselves, so a release never has to remember to pass them again. A standing ruling with `load_min` is a
measured-at-load ruling: it excuses its lines only in a run whose 1-min load at start or end (runner.txt) was at least
load_min; at lower load, or with no recorded load, the line stays red.
Everything else, timing smokes and
the slow signed-build measurements run in the release's TAIL, after LIVE, on the same test build. A red tail blocks
the next release (blockers); it never holds the release that made it. Crash/hang-class reds always stop.
TIMING rows (catalog tier "timing", e.g. idlecpu-front, cbperf-perf) run in the tail only when buildmac's 1-min load
is below 8 (lead 2026-11-20 00:20, kitfix4): the run waits for it (--load-wait, default 30 min, re-checked every 60 s),
then once more at the end of the tail; a row that never got below 8 is NOT-MEASURED (load), never a red or a blocker.
After the strict UI-lock handshake, each timing row exclusively reserves status/timing-run, waits ten seconds,
then checks load before allowing the launch. The reservation lasts until the check exits, including failures.
The result records the load at admission and nf-check.sh's load at start and end.
See infra/release/fast-gate.md, "Changed-path smokes", and docs/release.md, "Release gates".
"""
import argparse
import fnmatch
import json
import os
import re
import shlex
import signal
import subprocess
import sys
import time
import uuid
from datetime import datetime, timezone
from urllib.parse import unquote
from pathlib import Path
from types import SimpleNamespace

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
CATALOG = HERE / 'smoke-catalog.json'
STANDING = HERE / 'standing-rulings.json'
STATUS = Path(os.environ.get('AIRC_STATUS_DIR', Path.home() / 'arcfork/status'))
HID_MODES = {'real', 'tfg', 'pfg', 'fp'}            # the UI driver posts HID input: resets the Mac's idle clock
PREFIX = {'S/': 'apps/browser/Sources/Airc/', 'K/': 'packages/AircKit/Sources/AircKit/'}
CRITICAL = re.compile(r'\b(?:crash(?:ed|es)?|died|hung|hang|still alive|watchdog|no PID|never started|wrote no log)\b', re.I)
HOLDS = ('quiet-pending', 'relink-pending')
LOAD_BELOW = 8.0      # timing rows start only below this 1-min load (lead 2026-11-20 00:20)
LOAD_EVERY = 60       # seconds between load re-checks while a timing row waits
SSH = ['ssh', '-n', '-o', 'ConnectTimeout=20', '-o', 'ServerAliveInterval=10', 'buildmac']


def expand(pattern):
    for short, full in PREFIX.items():
        if pattern.startswith(short):
            return full + pattern[len(short):]
    return pattern


def matches(path, patterns):
    return [p for p in patterns if fnmatch.fnmatch(path, expand(p).split('#')[0])]


def git(*args):
    return subprocess.check_output(['git', '-C', str(ROOT), *args], text=True)


def last_release_source(rev):
    text = git('show', f'{rev}:docs/release-notes-beta.md')
    found = re.findall(r'^Source: `([0-9a-f]{40})`', text, re.M)
    if not found:
        raise SystemExit('no "Source:" line in docs/release-notes-beta.md; pass --from')
    return found[-1]


def debug_map(rev):
    """Debug file → scripts, from SnapshotRunner's case lines (`case "a", "b": fn()   // … (File.swift)`)."""
    runner = git('show', f'{rev}:apps/browser/Sources/Airc/Debug/SnapshotRunner.swift')
    files = git('ls-tree', '--name-only', rev, 'apps/browser/Sources/Airc/Debug/').split()
    defined = {}
    for f in files:
        if not f.endswith('.swift') or f.endswith('SnapshotRunner.swift'):
            continue
        for fn in re.findall(r'func (\w+Scenario|\w+Check)\s*\(', git('show', f'{rev}:{f}')):
            defined.setdefault(fn, f)
    out = {}
    for line in runner.splitlines():
        m = re.match(r'\s*case ((?:"[\w.-]+",?\s*)+):(.*)$', line)
        if not m:
            continue
        scripts = re.findall(r'"([\w.-]+)"', m[1])
        named = set(re.findall(r'\((\w+\.swift)\)', m[2])) | set(re.findall(r'\b(\w+Check\.swift)\b', m[2]))
        for fn in re.findall(r'(\w+)\(', m[2]):
            if fn in defined:
                named.add(Path(defined[fn]).name)
        for name in named:
            out.setdefault('apps/browser/Sources/Airc/Debug/' + name, set()).update(scripts)
    return out


def runner_cases_changed(base, rev):
    """Scripts whose SnapshotRunner case line changed (added/edited) between base and rev."""
    diff = git('diff', '-U0', base, rev, '--', 'apps/browser/Sources/Airc/Debug/SnapshotRunner.swift')
    scripts, other = set(), 0
    for line in diff.splitlines():
        if line.startswith(('+++', '---')) or not line[:1] in '+-':
            continue
        m = re.match(r'[+-]\s*case ((?:"[\w.-]+",?\s*)+):', line)
        if m:
            scripts.update(re.findall(r'"([\w.-]+)"', m[1]))
        elif line[1:].strip() and not line[1:].strip().startswith('//'):
            other += 1
    return scripts, other


def load_extra(path):
    """release074's extra-oe-smokes.txt format: engine script mode want limit tag OPEN_ENV(-) [paths=GLOB,GLOB] [args=ARG,ARG].
    paths= names the product paths the new check covers (S/, K/ prefixes): with them changed it is a headline check.
    args= adds app launch arguments to an agents-kind run, %20 for a space (e.g. Chromium's fixture resolver rules:
    args=--host-resolver-rules=MAP%20*.calprev.co.uk%20127.0.0.1). An argument the check needs must be here: without
    it the run is red for the harness, not the product (0.1.69's tail, chromium paritycalprev)."""
    cases = []
    if not path:
        return cases
    for line in Path(path).read_text().splitlines():
        if not line.strip() or line.lstrip().startswith('#'):
            continue
        e, sc, m, want, lim, *rest = line.split()
        paths = [p for t in rest if t.startswith('paths=') for p in t[6:].split(',') if p]
        app_args = [unquote(a) for t in rest if t.startswith('args=') for a in t[5:].split(',') if a]
        rest = [t for t in rest if not t.startswith(('paths=', 'args='))]
        tag = rest[0] if rest and rest[0] != '-' else ''
        oe = rest[1] if len(rest) > 1 and rest[1] != '-' else ''
        kind = 'agents' if m == 'posted' or (m == 'real' and (oe or app_args)) else 'nf'
        if app_args and kind != 'agents':
            raise SystemExit(f'{path}: args= needs an agents-kind run (posted or real): {line}')
        cases.append(dict(id=f'{sc}-{m}{tag}', kind=kind, script=sc, mode=m, tag=tag, engines={e: int(want)},
                          limit=int(lim), env=[oe] if oe and kind == 'agents' else [], nf_env=[oe] if oe and kind == 'nf' else [],
                          seconds={e: 60}, paths=paths, extra=True, reason=['extra (freeze list)'],
                          **({'app_args': app_args} if app_args else {})))
    merged = {}
    for c in cases:
        if c['id'] in merged:
            if merged[c['id']].get('app_args', []) != c.get('app_args', []):
                raise SystemExit(f"{path}: {c['id']} has different args= per engine; give one engine's line its own tag")
            merged[c['id']]['engines'].update(c['engines']); merged[c['id']]['seconds'].update(c['seconds'])
            merged[c['id']]['paths'] = sorted(set(merged[c['id']]['paths']) | set(c['paths']))
        else:
            merged[c['id']] = c
    return list(merged.values())


DEBUG = 'apps/browser/Sources/Airc/Debug/'


def debug_scripts(path, debug):
    """Scripts a Debug file belongs to: named on a case line, or an extension file of a named one
    (AgentMainBlank.swift → AgentMainCheck.swift's scripts)."""
    if path in debug:
        return debug[path]
    stem = Path(path).stem
    best = None
    for f, scripts in debug.items():
        root = Path(f).stem.removesuffix('Check')
        if len(root) >= 6 and stem.startswith(root) and (best is None or len(root) > len(best[0])):
            best = (root, scripts)
    return best[1] if best else set()


def catalog_cases_at(rev):
    """The catalog's cases at rev by id, or None when it had no catalog (then no case counts as changed by it)."""
    try:
        return {c['id']: c for c in json.loads(git('show', f'{rev}:infra/release/smoke-catalog.json'))['cases']}
    except (subprocess.CalledProcessError, ValueError, KeyError):
        return None


CASE_KEYS = ('script', 'scripts', 'mode', 'tag', 'env', 'nf_env', 'app_args', 'engines', 'data', 'after')   # not paths: a remap is no change


def headline_reason(c, new_scripts, old_cases):
    """Why a picked check counts as added or changed since the last release (None if it doesn't): on the freeze
    list (--extra, with its owner's new PASS count), a new script, or a new or edited catalog entry. An edit to an
    existing Debug check alone (a check fix) is not a headline; put the check in --extra to make it one."""
    names = {c['script'], *c.get('scripts', [])}
    if c.get('extra'):
        return 'new check (--extra)'
    if names & new_scripts:
        return 'new check'
    if old_cases is not None:
        old = old_cases.get(c['id'])
        if old is None:
            return 'new catalog entry'
        if any(old.get(k) != c.get(k) for k in CASE_KEYS):
            return 'catalog entry changed'
    return None


def select(catalog, base, rev, extra=None):
    """Gate picks: core + product paths. Test-only changes (Debug/, check scripts) go to the head of the tail."""
    changed = [p for p in git('diff', '--name-only', base, rev).split() if p]
    ignored, engine, broad, unmapped = [], [], [], []
    debug = debug_map(rev)
    by_script = {}
    for c in catalog['cases']:
        for name in [c['script'], *c.get('scripts', [])]:
            by_script.setdefault(name, []).append(c)
    picked, tail_first = {}, {}

    def pick(case, why, into=picked):
        entry = into.setdefault(case['id'], dict(case, reason=[]))
        if why not in entry['reason']:
            entry['reason'].append(why)

    for c in catalog['cases']:
        if c.get('tier') == 'core':
            pick(c, 'core')
    new_scripts = set()
    for path in changed:
        if path == DEBUG + 'SnapshotRunner.swift':
            scripts, other = runner_cases_changed(base, rev)
            for s in scripts:
                for c in by_script.get(s, []):
                    pick(c, 'case line ' + s, tail_first)
                if s not in by_script:
                    new_scripts.add(s)
            if other:
                broad.append(f'SnapshotRunner.swift ({other} harness lines: the fast gate re-applies its overlay)')
            continue
        if matches(path, catalog['ignore_paths']) and not path.startswith('infra/release/cloudkit'):
            ignored.append(path); continue
        hit = False
        if path.startswith(DEBUG) or path.startswith('scripts/tests/'):
            # test code: never in the public build, so it can't break the release; its checks still run, first in the tail
            for s in sorted(debug_scripts(path, debug)):
                for c in by_script.get(s, []):
                    pick(c, 'check ' + Path(path).name, tail_first); hit = True
                if s not in by_script and not s.startswith(('marketing', 'social')):
                    new_scripts.add(s); hit = True
            for c in catalog['cases']:
                if matches(path, c.get('paths', [])):
                    pick(c, path, tail_first); hit = True
            if not hit:
                unmapped.append(path)
            continue
        if matches(path, catalog['engine_paths']):
            engine.append(path); hit = True
            for c in catalog['cases']:
                if c.get('engine'):
                    pick(c, 'engine: ' + path)
        if matches(path, catalog['broad_paths']):
            broad.append(path); hit = True
        for c in catalog['cases']:
            if matches(path, c.get('paths', [])):
                pick(c, path); hit = True
        if not hit:
            unmapped.append(path)
    for c in load_extra(extra):
        if c['id'] in picked:
            picked[c['id']]['engines'].update(c['engines'])
            picked[c['id']]['extra'] = True
            picked[c['id']]['paths'] = sorted(set(picked[c['id']].get('paths', [])) | set(c['paths']))
        else:
            if not c['paths']:   # a new run of a catalogued check covers that check's paths
                c['paths'] = sorted({p for k in by_script.get(c['script'], []) for p in k.get('paths', [])})
            picked[c['id']] = c
        new_scripts.discard(c['script'])
    # headline checks: the check itself was added or changed since the last release AND its own product paths
    # changed. They are what the release is about, so they run before LIVE whatever the budget (plan raises it).
    old_cases = catalog_cases_at(base)
    product = [p for p in changed if p not in ignored and not p.startswith((DEBUG, 'scripts/tests/'))]
    for cid, c in picked.items():
        if c.get('tier') in ('core', 'timing'):
            continue
        why = headline_reason(c, new_scripts, old_cases)
        own = sorted({p for p in product if matches(p, c.get('paths', []))})
        if why and own:
            c['headline'] = f"{why}; own paths changed: {', '.join(Path(p).name for p in own[:3])}{' …' if len(own) > 3 else ''}"
        elif c.get('extra') and not c.get('paths'):
            c['headline_unknown'] = 'extra without paths= and no catalog entry: add paths= to tell whether it is a headline check'
    # a full run replaces its subsets
    for cid, c in list(picked.items()):
        if c.get('subset_of') in picked and not c.get('headline'):
            picked[c['subset_of']]['reason'].append(f'(covers {cid})')
            tail_first.setdefault(cid, dict(c, reason=['subset of a gate run']))
            del picked[cid]
    # posted/real twins (same script, same env): the gate runs the one with more assertions, the tail the other
    twins = {}
    for cid, c in picked.items():
        if c['kind'] in ('nf', 'agents', 'signin') and c.get('tier') != 'core' and c.get('mode') in ('posted', 'real', 'bg', 'tfg'):
            twins.setdefault((c['script'], tuple(c.get('env', [])), tuple(c.get('nf_env', [])), c.get('tag', '').replace(c.get('mode', ''), '')), []).append(cid)
    for ids in twins.values():
        if len(ids) > 1:
            keep = max(ids, key=lambda i: (bool(picked[i].get('headline')), max(picked[i]['engines'].values()), picked[i].get('mode') == 'real'))
            for i in ids:
                if i != keep:
                    tail_first.setdefault(i, dict(picked[i], reason=[f'twin of {keep}']))
                    del picked[i]
    for cid in list(tail_first):
        if cid in picked:
            del tail_first[cid]
    for c in picked.values():
        exact = sum(1 for path in changed if any('*' not in p and fnmatch.fnmatch(path, expand(p)) for p in c.get('paths', [])))
        wild = sum(1 for path in changed if matches(path, c.get('paths', [])))
        c['score'] = 3 * exact + wild + (100 if c.get('security') or c.get('must') else 0) + (50 if any(r.startswith('engine:') for r in c['reason']) else 0)
    return dict(base=base, rev=rev, changed=changed, ignored=ignored, engine=engine, broad=broad,
                unmapped=unmapped, new_scripts=sorted(new_scripts), picked=list(picked.values()),
                tail_first=list(tail_first.values()))


def runs(case):
    """One launch per engine (a bespoke group is one command for all its engines)."""
    if case['kind'] == 'group':
        yield dict(id=case['id'], case=case['id'], engine='+'.join(sorted(case['engines'])), want=sum(case['engines'].values()),
                   kind='group', script=case['script'], mode='group', tag='', env=[], nf_env=[], data=None, limit=0,
                   after=None, allow_env=None, seconds=sum(case.get('seconds', {}).values()), idle=0, tier=case.get('tier'),
                   reason=case.get('reason', []))
        return
    for engine, want in sorted(case['engines'].items()):
        yield dict(id=f"{engine}-{case['id']}", case=case['id'], engine=engine, want=want, kind=case['kind'],
                   script=case['script'], mode=case.get('mode', 'bg'), tag=case.get('tag', ''),
                   env=case.get('env', []), nf_env=case.get('nf_env', []), data=case.get('data'),
                   limit=case.get('limit', 600), after=case.get('after'), allow_env=case.get('allow_env'),
                   seconds=case.get('seconds', {}).get(engine, 60), idle=case.get('idle'),
                   tier=case.get('tier'), reason=case.get('reason', []), subset_of=case.get('subset_of'),
                   app_args=case.get('app_args', []))


def order(items, defaults):
    """Idle-hungry launches first or after HID-free time; relaunch pairs keep their order. Returns (items, model)."""
    overhead = defaults['overhead_seconds']
    def need(r):
        return r['idle'] if r['idle'] is not None else defaults['idle_by_mode'].get(r['mode'], 6)
    pending = list(items)
    done, clock, last_hid_end, waits = [], 0.0, -10 ** 6, 0.0
    names = {r['id'] for r in pending}
    while pending:
        ready = [r for r in pending if not r['after'] or f"{r['engine']}-{r['after']}" not in names
                 or f"{r['engine']}-{r['after']}" in {d['id'] for d in done}]
        idle_now = clock - last_hid_end
        # prefer a launch whose idle need is already met; among those, the hungriest; else the shortest wait
        fit = [r for r in ready if need(r) <= idle_now]
        r = max(fit, key=lambda r: (need(r), r['mode'] not in HID_MODES)) if fit else min(ready, key=lambda r: need(r) - idle_now)
        wait = max(0.0, need(r) - idle_now)
        waits += wait
        clock += wait + r['seconds'] + overhead
        if r['mode'] in HID_MODES or r['kind'] in ('signin', 'passkeyquit') and r['mode'] == 'real':
            last_hid_end = clock
        done.append(dict(r, est_wait=round(wait), est_end=round(clock)))
        pending.remove(r)
    return done, dict(total=clock, waits=waits, launches=len(done))


def plan(args):
    catalog = json.loads(CATALOG.read_text())
    rev = git('rev-parse', args.to).strip()
    base = git('rev-parse', args.base or last_release_source(rev)).strip()
    sel = select(catalog, base, rev, args.extra)
    # the gate budget: core, then security/engine picks, then the most specific changed-path picks per second
    gate_cases = sorted((c for c in sel['picked'] if c.get('tier') != 'timing'),
                        key=lambda c: (c.get('tier') != 'core', -c.get('score', 0), sum(c.get('seconds', {}).values())))
    spent, kept, over, raised = 0, [], [], []
    for c in gate_cases:
        cost = sum(c.get('seconds', {}).values()) + catalog['defaults']['overhead_seconds'] * len(c['engines'])
        if c.get('headline') and c.get('tier') != 'core' and c.get('score', 0) < 50:
            # the release's own new/changed checks: before LIVE, on top of the budget (not taken from it)
            kept.append(c); c['reason'] = ['HEADLINE ' + c['headline'], *c['reason']]
            raised.append(dict(id=c['id'], seconds=cost, why=c['headline']))
        elif c.get('tier') == 'core' or c.get('score', 0) >= 50 or not args.budget or spent + cost <= args.budget:
            kept.append(c); spent += cost
        else:
            over.append(dict(c, reason=['over the gate budget (' + '; '.join(c['reason'])[:60] + ')']))
    sel['tail_first'] = over + sel['tail_first']
    sel['picked'] = kept + [c for c in sel['picked'] if c.get('tier') == 'timing']
    gate = [r for c in kept for r in runs(c)]
    picked_ids = {c['id'] for c in sel['picked']}
    first_ids = {c['id'] for c in sel['tail_first']}
    head = [r for c in sel['tail_first'] for r in runs(c)]
    rest = [r for c in catalog['cases'] if (c['id'] not in picked_ids or c.get('tier') == 'timing') and c['id'] not in first_ids
            for r in runs(dict(c, reason=['tail']))]
    gate, gm = order(gate, catalog['defaults'])
    head, hm = order(head, catalog['defaults'])
    rest, tm = order(rest, catalog['defaults'])
    tail = head + rest
    tm = dict(total=hm['total'] + tm['total'], waits=hm['waits'] + tm['waits'])
    signed_gate = sum(s['seconds'] for s in catalog['signed'] if s['tier'] == 'release')
    signed_tail = sum(s['seconds'] for s in catalog['signed'] if s['tier'] == 'tail')
    out = dict(schema=1, made=datetime.now(timezone.utc).strftime('%FT%TZ'), base=base, rev=rev,
               changed=len(sel['changed']), ignored=sel['ignored'], engine_paths=sel['engine'], broad=sel['broad'],
               unmapped=sel['unmapped'], new_scripts=sel['new_scripts'], gate=gate, tail=tail, tail_head=len(head),
               budget=args.budget, estimate=dict(gate_smokes_s=round(gm['total']), gate_idle_waits_s=round(gm['waits']),
                             signed_release_s=signed_gate, tail_s=round(tm['total'] + signed_tail),
                             tail_idle_waits_s=round(tm['waits'])))
    out['budget_raised'] = dict(seconds=sum(x['seconds'] for x in raised), checks=raised,
                                why='headline checks (new/changed since the last release, own paths changed) run before LIVE') if raised else None
    out['headline_unknown'] = [dict(id=c['id'], why=c['headline_unknown']) for c in sel['picked'] if c.get('headline_unknown')]
    standing = standing_rulings()
    out['allow'] = [dict(target=t, regex=rx, max=mx) for t, rules in parse_allow(args.allow).items() for rx, mx in rules]
    given = {(a['target'], a['regex'], a['max']) for a in out['allow']}
    out['allow'] += [dict(target=a['target'], regex=a['regex'], max=a['max'], standing=a['ruled'],
                          **({'load_min': a['load_min']} if a.get('load_min') is not None else {}))
                     for a in standing if (a['target'], a['regex'], a['max']) not in given]
    ids = {x for r in gate + tail for x in (r['id'], r['case'])}
    out['allow_unknown'] = [a['target'] for a in out['allow'] if a['target'] not in ids and not a.get('standing')]
    if args.json:
        Path(args.json).write_text(json.dumps(out, indent=1) + '\n')
    report(out, catalog)
    return 1 if sel['new_scripts'] else 0


def mmss(s):
    return f'{int(s) // 60}:{int(s) % 60:02d}'


def report(p, catalog):
    print(f"release smokes {p['base'][:8]}..{p['rev'][:8]}: {p['changed']} changed paths, {len(p['ignored'])} need no smoke")
    for label, key in (('engine', 'engine_paths'), ('broad (fast gate + core cover them)', 'broad'), ('NOT COVERED by any smoke (core + fast gate only)', 'unmapped')):
        if p[key]:
            print(f'  {label}: ' + ', '.join(p[key][:12]) + (' …' if len(p[key]) > 12 else ''))
    if p['new_scripts']:
        print('  NEW CHECKS without a catalog entry (add them to --extra with the owner\'s PASS count): ' + ', '.join(p['new_scripts']))
    br = p.get('budget_raised')
    raised = f" + {br['seconds']} s for {len(br['checks'])} headline checks" if br else ''
    print(f"\nGATE (test build, after the fast gate; budget {p['budget'] or 'none'} s{raised}): {len(p['gate'])} launches")
    for r in p['gate']:
        wait = f" (+{r['est_wait']} s idle)" if r['est_wait'] > 8 else ''
        print(f"  {mmss(r['est_end']):>6}  {r['engine']:8s} {r['script']:22s} {r['mode']}{r['tag']:12s} want {r['want']:>3}{wait}  ← {'; '.join(r['reason'])[:90]}")
    e = p['estimate']
    if br:
        print('  budget raised for headline checks (they run before LIVE): ' +
              '; '.join(f"{x['id']} {x['seconds']} s ({x['why']})" for x in br['checks']))
    for x in p.get('headline_unknown', []):
        print(f"  HEADLINE? {x['id']}: {x['why']}")
    for a in p.get('allow', []):
        print(f"  allowance{' (STANDING, ' + a['standing'] + ')' if a.get('standing') else ''} (lowers the want by the lines it excuses{', only at load >= ' + str(a['load_min']) if a.get('load_min') is not None else ''}): {a['target']} ≤ {a['max']}: {a['regex']}"
              + ('   ← NO SUCH RUN OR CASE in this plan' if a['target'] in p.get('allow_unknown', []) and not a.get('standing') else ''))
    print(f"  ≈ {mmss(e['gate_smokes_s'])} min smokes ({mmss(e['gate_idle_waits_s'])} of it idle waits) + {mmss(e['signed_release_s'])} min signed-build smokes")
    print(f"\nTAIL (after LIVE, same test build; a red blocks the NEXT release): {len(p['tail'])} launches ≈ {e['tail_s'] / 3600:.1f} h "
          f"(idle waits {mmss(e['tail_idle_waits_s'])} min), incl. timing: " +
          ', '.join(sorted({r['script'] for r in p['tail'] if r['tier'] == 'timing'})) + ', ' +
          ', '.join(s['id'] for s in catalog['signed'] if s['tier'] == 'tail'))
    if p.get('tail_head'):
        print(f"  tail starts with {p['tail_head']} launches for changed checks/test code and gate twins:")
        for r in p['tail'][:p['tail_head']]:
            print(f"    {r['engine']:8s} {r['script']:22s} {r['mode']}{r['tag']:12s} ← {'; '.join(r['reason'])[:80]}")


# ---- run -------------------------------------------------------------------------------------------------------

def now():
    return datetime.now(timezone.utc).strftime('%FT%TZ')


def held(own_staging=False):
    if any((STATUS / h).exists() for h in HOLDS) or (not own_staging and (STATUS / 'release-staging').exists()):
        return True
    r = subprocess.run(SSH + ['test ! -e /tmp/owner-ui-hold.state || test "$(cat /tmp/owner-ui-hold.state)" = released'])
    return r.returncode != 0


def mac(cmd, timeout=None):
    return subprocess.run(SSH + [cmd], text=True, capture_output=True, timeout=timeout)


def session_token(work):
    """Positive admission only, including after an SSH outage. An older probe's empty stdout is not proof."""
    try:
        probe = mac(f'cd ~/arcfork/work/{work} && python3 scripts/ui-session-preflight.py --recover', timeout=35)
    except subprocess.TimeoutExpired:
        return None
    if probe.returncode == 0 and re.fullmatch(r'SESSION-READY (initial|[0-9a-f]{32})', probe.stdout.strip()):
        return probe.stdout.strip()
    return None


def data_family(r):
    """The seed and its relaunch share DATA and CFFIXED_USER_HOME on one engine and input mode."""
    if r.get('kind') == 'agents' and r.get('data'):
        return r['engine'], r['data'], r['mode'], r.get('after') or r['case']


def rerun_rows(plan, selected):
    """Expand only the selected families. Preserve the plan's seed-before-relaunch order."""
    families = {data_family(r) for r in selected} - {None}
    scopes = {key: uuid.uuid4().hex for key in families}
    # A time budget can split the seed into the gate and its relaunch into the tail.
    seeds = [r for r in plan.get('gate', []) if not r.get('after') and data_family(r) in families]
    rows = []
    for r in seeds + plan['tail']:
        key = data_family(r)
        if key in scopes:
            if r.get('after') and not any(data_family(s) == key and not s.get('after') for s in rows):
                raise ValueError(f"{r['id']} needs its seed {r['after']} in the plan")
            rows.append(dict(r, data_scope=scopes[key]))
        elif r in selected:
            rows.append(r)
    return rows


def remote_command(r, work):
    w = f'~/arcfork/work/{work}'
    name = r['id'] + r['tag'] if r['tag'] and not r['id'].endswith(r['tag']) else r['id']
    lim = r['limit']
    if r['kind'] == 'nf':
        env = f"NF_ENV={shlex.quote(' '.join(r['nf_env']))} " if r['nf_env'] else ''
        return name, f"cd {w} && {env}bash infra/release/smokes/nf-check.sh {r['engine']} {r['script']} {r['mode']} {lim} {name}", f'{w}/build/runs/smoke/{name}'
    if r['kind'] == 'agents':
        env = ''.join(f"OPEN_ENV{'' if i == 0 else '2'}={shlex.quote(e)} " for i, e in enumerate(r['env'][:2]))
        suffix = '-' + uuid.UUID(r['data_scope']).hex if r.get('data_scope') else ''
        # agents-run.sh recreates the named output at launch. Leave earlier logs intact too.
        remote_name = name + suffix
        data = f"DATA=$HOME/arcfork/work/{work}/build/runs/data-{r['engine']}-{r['data']}-{r['mode']}{suffix} " if r['data'] else ''
        run = 'real' if r['mode'] == 'real' else 'posted'
        args = ''.join(' ' + shlex.quote(a) for a in r.get('app_args', []))
        return name, f"cd {w} && {env}{data}LIMIT={lim} bash infra/release/smokes/agents-run.sh {r['engine']} {run} {r['script']} {remote_name}{args}", f'{w}/build/runs/smoke/{remote_name}/out'
    if r['kind'] == 'signin':
        return name, f"cd {w} && LIMIT={lim} bash scripts/tests/signin/run-checks.sh {r['engine']} {r['mode']} {name}", f"{w}/build/runs/signin-{r['engine']}-{r['mode']}-{name}/out"
    if r['kind'] == 'passkeyquit':
        env = ' '.join(r['env'])
        return name, f"cd {w} && {env} LIMIT={lim} bash scripts/tests/passkeyquit/run-checks.sh {r['engine']} {r['mode']} {name}", f"{w}/build/runs/passkeyquit-{r['engine']}-{r['mode']}-{name}/out"
    return name, None, None


def standing_rulings(path=None):
    """The lead's standing rulings (standing-rulings.json): every one without `lifted` applies to every later plan and
    run until the lead lifts it. Each: target (case or run id), regex, max, ruled (who/when), why."""
    f = Path(path or STANDING)
    if not f.exists():
        return []
    out = []
    for a in json.loads(f.read_text()).get('rulings', []):
        if a.get('lifted'):
            continue
        for k in ('target', 'regex', 'ruled', 'why'):
            if not a.get(k):
                raise SystemExit(f'{f}: a standing ruling without {k!r}: {a}')
        re.compile(a['regex'])
        if a.get('load_min') is not None and not (isinstance(a['load_min'], (int, float)) and a['load_min'] > 0):
            raise SystemExit(f'{f}: load_min must be a positive number: {a}')
        out.append(dict(a, max=int(a.get('max', 1))))
    return out


def env_skips(path=None):
    """The lead's standing environment self-skip line regexes (standing-rulings.json `env_skips`, lead
    2026-12-01T16:01Z): a run held back only by such a line is SKIP-ENV, never a red (see judge)."""
    f = Path(path or STANDING)
    if not f.exists():
        return []
    out = []
    for a in json.loads(f.read_text()).get('env_skips', []):
        if a.get('lifted'):
            continue
        for k in ('regex', 'ruled', 'why'):
            if not a.get(k):
                raise SystemExit(f'{f}: an env_skips entry without {k!r}: {a}')
        re.compile(a['regex']); out.append(a['regex'])
    return out


def allow_items(rules):
    """Unconditional rulings as --allow items. Measured-at-load rulings (load_min) are left out: see load_rules."""
    return [f"{a['target']}={a['regex']}:{a['max']}" for a in rules if a.get('load_min') is None]


def load_rules(rules):
    """Measured-at-load standing rulings → {target: [(regex, max, load_min)]}."""
    out = {}
    for a in rules:
        if a.get('load_min') is not None:
            out.setdefault(a['target'], []).append((a['regex'], a['max'], float(a['load_min'])))
    return out


def runner_loads(text):
    """(start, end) 1-min loads of nf-check.sh's runner.txt, None where not recorded."""
    def one(which):
        m = re.search(r'^load-at-' + which + r' \{\s*([0-9.]+)', text or '', re.M)
        return float(m[1]) if m else None
    return one('start'), one('end')


def parse_load(text):
    """mac-helper.sh load output → the 1-min load (float), or None when it isn't a number (ssh failed)."""
    try:
        return float((text or '').split()[0])
    except (IndexError, ValueError):
        return None


def load_gate(read, wait_s, below=LOAD_BELOW, every=LOAD_EVERY, sleep=time.sleep, clock=time.monotonic):
    """Wait until read() (the 1-min load, None = unknown) is below `below`, re-checking every `every` s for at most
    wait_s. → (ok, last load, seconds waited). An unknown load never counts as low."""
    t0 = clock()
    while True:
        load = read()
        waited = int(clock() - t0)
        if load is not None and load < below:
            return True, load, waited
        if waited >= wait_s:
            return False, load, waited
        sleep(min(every, max(1, wait_s - waited)))


def timing_gate_action(r, tier, ok, deferred_load):
    """What the tail does with a row after its load gate: 'run', 'defer' (to the end of the tail, once) or
    'not-measured'. Only tail TIMING rows are gated; everything else always runs."""
    if tier != 'tail' or r.get('tier') != 'timing' or ok:
        return 'run'
    return 'not-measured' if r['id'] in deferred_load else 'defer'


class TimingReservation:
    """An exclusive, per-case declaration. Never clear another coordinator's marker, even on a retry."""
    def __init__(self, path, work, case):
        self.path = path
        self.text = f'{work} pid={os.getpid()} {case}\n'
        self.identity = None

    def acquire(self):
        try:
            with self.path.open('x') as f:
                st = os.fstat(f.fileno())
                self.identity = (st.st_dev, st.st_ino)
                f.write(self.text)
            return True
        except FileExistsError:
            return False

    def release(self):
        try:
            st = self.path.stat()
            if self.identity == (st.st_dev, st.st_ino) and self.path.read_text() == self.text:
                self.path.unlink()
        except FileNotFoundError:
            pass
        finally:
            self.identity = None


def run_timing(cmd, row, args, log):
    """Strict UI lock → timing reservation → settle → low load → RUN. Returns rc and load admission.

    A busy reservation or a new hold returns the UI lock immediately (75); the caller retries. A load timeout
    launches nothing and keeps the existing defer/NOT-MEASURED policy. The remote check's watchdog still owns
    app cleanup. On interruption, keep the declaration until that bounded check exits, then release only ours.
    """
    if row['kind'] != 'nf':
        raise ValueError(f"timing row needs a coordinator-aware nf runner: {row['id']}")
    reservation = TimingReservation(STATUS / 'timing-run', args.work, row['id'])
    p = None
    launched = False
    admission = (None, None, 0)
    def note(message):
        print(f"{now()} timing {row['id']}: {message}", file=log, flush=True)
    class Held(Exception):
        pass
    def read_load():
        if held(args.during_staging):
            raise Held()
        try:
            result = mac('sysctl -n vm.loadavg', timeout=45)
            return parse_load(result.stdout.strip().strip('{}')) if result.returncode == 0 else None
        except subprocess.TimeoutExpired:
            return None
    try:
        # ssh -n would replace the coordinator's RUN/HOLD channel with /dev/null.
        remote = [x for x in SSH if x != '-n'] + ['export AIRC_UI_COORDINATOR=1; ' + cmd]
        p = subprocess.Popen(remote, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True, bufsize=1)
        for line in p.stdout:
            log.write(line); log.flush()
            if line.strip() != '@@LOCKED@@':
                continue
            command = 'HOLD'
            if not reservation.acquire():
                note('timing-run busy; returning UI lock')
            else:
                note('reserved after UI lock')
                try:
                    if held(args.during_staging):
                        raise Held()
                    time.sleep(10)
                    admission = load_gate(read_load, args.load_wait)
                    ok, value, waited = admission
                    note(f'load admission {ok}: 1-min {value}, waited {waited} s')
                    if ok and not held(args.during_staging):
                        command = 'RUN'
                except Held:
                    note('hold appeared; returning UI lock')
            p.stdin.write(command + '\n'); p.stdin.flush()
            launched = command == 'RUN'
        rc = p.wait()
        if not launched and admission[0] is not False:
            rc = rc or 75    # no handshake / admission never counts as a run
        return rc, admission
    finally:
        try:
            if p is not None and p.poll() is None:
                if not launched:
                    try:
                        p.stdin.close()  # EOF refuses a pending handshake on all local error paths
                    except OSError:
                        pass
                    p.stdin = None
                else:
                    note('waiting for launched check to exit before releasing timing-run')
                # Drain output too: waiting without reading could fill the pipe and deadlock cleanup.
                try:
                    rest, _ = p.communicate()
                    if rest:
                        log.write(rest); log.flush()
                finally:
                    p.wait()
        finally:
            if p is not None:
                for stream in (p.stdin, p.stdout):
                    if stream is not None:
                        try:
                            stream.close()
                        except OSError:
                            pass
            owned = reservation.identity is not None
            reservation.release()
            if owned:
                note('reservation released')


def runner_load(text):
    """The higher 1-min load of nf-check.sh's runner.txt lines 'load-at-start { a b c }' / 'load-at-end { … }', or
    None when neither is recorded."""
    loads = [float(m[1]) for m in re.finditer(r'^load-at-(?:start|end) \{\s*([0-9.]+)', text or '', re.M)]
    return max(loads) if loads else None


def parse_allow(items):
    """--allow CASE_OR_RUN_ID=REGEX[:MAX] (MAX default 1) → {id: [(regex, max)]}."""
    allow = {}
    for a in items or []:
        cid, rule = a.split('=', 1)
        regex, _, mx = rule.rpartition(':') if re.search(r':\d+$', rule) else (rule, '', '1')
        if (regex, int(mx)) not in allow.get(cid, []):
            allow.setdefault(cid, []).append((regex, int(mx)))
    return allow


# Only these individual launches emit PressOcclusion evidence. A row is
# incomplete even if optional assertions happened to take it over the floor.
# Bound the accounting by dependent assertions only. The stage has two
# click/menu pairs and Chromium's three mini-player checks. The lights have
# five sets of three buttons plus seven controls. Sign-in includes passkeys.
OCCLUSION_CASES = {
    'littlearcstage-real': {'chromium': 7, 'webkit': 4},
    'agentlights-posted': {'chromium': 22, 'webkit': 22},
    'signin-real': {'chromium': 19, 'webkit': 15},
}


def occlusion_skip(lines, r, left, passes, want):
    """Match one obstruction and the scenario's final accounting, never a partial log."""
    if r['case'] not in OCCLUSION_CASES or len(left) != 1 or not passes or CRITICAL.search(left[0]):
        return False
    tag = re.escape(f"{r['script']} {r['engine']}")
    hit = re.fullmatch(rf'FAIL-ENV input-occluded {tag} bundle=[A-Za-z0-9.-]+ layer=\d+ '
                       r'bounds=(-?\d+),(-?\d+),([1-9]\d*),([1-9]\d*) window=[1-9]\d* point=(-?\d+),(-?\d+) '
                       r'active=(?:true|false) key=(?:true|false) target=.+', left[0])
    if not hit:
        return False
    x, y, width, height, px, py = map(int, hit.groups())
    if not (x <= px < x + width and y <= py < y + height):
        return False
    ends = [i for i, line in enumerate(lines) if line.startswith('input-occluded end ')]
    if len(ends) != 1 or ends[0] <= lines.index(left[0]):
        return False
    end = re.fullmatch(rf'input-occluded end {tag} skipped=(\d{{1,2}})', lines[ends[0]])
    return bool(end and int(end[1]) <= OCCLUSION_CASES[r['case']][r['engine']] and passes + int(end[1]) >= want)


def judge(text, r, allow, load=None, at_load=None, skips=None):
    """(ok, critical, passes, unexcused fails, excused fails, info). info: want_effective and the rules used.
    A lead-ruled line (allow) stands for a PASS the check didn't print, so each line it excuses lowers the want by
    one: a run whose only FAILs are excused lines is green, and any other FAIL or missing PASS stays red. A rule
    that matches more lines than its MAX excuses none of them. The catalog's allow_env (FAIL-ENV notes printed
    besides the PASS lines) excuses without changing the want. at_load ({target: [(regex, max, load_min)]}, the
    measured-at-load standing rulings) excuses like allow, but only when the run's load (runner_load) is at least
    load_min, and never a crash/hang-class line. skips (env_skips regexes): a run that fails only because it has
    fewer PASS lines than its want, and printed such a self-skip line, gets info['skip_env'] = those lines."""
    lines = text.splitlines()
    p = sum(l.startswith('PASS') for l in lines)
    fails = [l for l in lines if re.match(r'(FAIL|FAIL-ENV|ENGINE-FAIL)\b', l)]
    taken, lead, used = set(), set(), []
    if r.get('allow_env'):
        a = [i for i, l in enumerate(fails) if l.startswith('FAIL-ENV') and re.search(r['allow_env']['regex'], l)]
        if len(a) <= r['allow_env']['max']:
            taken.update(a)
    targets = [r['case'], r['id']]
    if r.get('subset_of'):   # a ruling for the full case covers its subsets (same lines, fewer groups)
        engine = r.get('engine') or r['id'][: -len(r['case']) - 1]
        targets += [r['subset_of'], f"{engine}-{r['subset_of']}"]
    for target in targets:
        for regex, mx in allow.get(target, []):
            a = [i for i, l in enumerate(fails) if i not in taken and re.search(regex, l)]
            if a:
                used.append(dict(target=target, regex=regex, max=mx, matched=len(a), excused=len(a) <= mx))
            if a and len(a) <= mx:
                taken.update(a); lead.update(a)
        for regex, mx, lmin in (at_load or {}).get(target, []):
            a = [i for i, l in enumerate(fails) if i not in taken and re.search(regex, l) and not CRITICAL.search(l)]
            if not a:
                continue
            ok_load = load is not None and load >= lmin
            used.append(dict(target=target, regex=regex, max=mx, matched=len(a), load=load, load_min=lmin,
                             excused=ok_load and len(a) <= mx))
            if ok_load and len(a) <= mx:
                taken.update(a); lead.update(a)
    want = max(0, r['want'] - len(lead))
    left = [l for i, l in enumerate(fails) if i not in taken]
    allowed = [l for i, l in enumerate(fails) if i in taken]
    critical = bool(CRITICAL.search('\n'.join(left)))
    ok = p >= want and not left
    skip_env = [l for l in lines if any(re.search(rx, l) for rx in skips or [])] if (not ok and not left and not critical) else []
    if occlusion_skip(lines, r, left, p, want):
        skip_env, left = left, []
    return ok, critical, p, left, allowed, dict(want=r['want'], want_effective=want, lowered_by=len(lead), rules=used,
                                                skip_env=skip_env)


FINAL = ('complete', 'red')


def tail_record_file(status, release):
    """status/release-tails/<release>.json: the record of one release's tail once it ended (kitfix5)."""
    return Path(status) / 'release-tails' / (re.sub(r'[^A-Za-z0-9._-]', '_', release or 'unknown') + '.json')


def _write_json(f, data):
    f.parent.mkdir(parents=True, exist_ok=True)
    tmp = f.with_name(f.name + '.tmp'); tmp.write_text(json.dumps(data, indent=1) + '\n'); tmp.replace(f)


def archive_tail(status, s):
    """Keep a FINAL tail state as its release's record. The first final tail of a release is the record; the same
    tail (same `started`) refreshes it, keeping the union of `ruled` and every rerun already added."""
    if not s or s.get('state') not in FINAL or not s.get('release') or s.get('rerun_of'):
        return None
    f = tail_record_file(status, s['release'])
    old = json.loads(f.read_text()) if f.exists() else None
    if old and old.get('started') != s.get('started'):
        return old
    rec = dict(s)
    if old:
        rec['ruled'] = sorted(set(old.get('ruled', [])) | set(s.get('ruled', [])))
        seen = {json.dumps(x, sort_keys=True) for x in old.get('reruns', [])}
        rec['reruns'] = old.get('reruns', []) + [x for x in s.get('reruns', []) if json.dumps(x, sort_keys=True) not in seen]
    _write_json(f, rec)
    return rec


def archive_superseded(status, prev, release):
    """kitfix6: a new release's tail replaces release-tail.json while the previous release's tail never ended (it gave
    up yielding, or died): keep that unfinished state as evidence in release-tails/<release>.unfinished.json. It is not
    a record (blockers judges FINAL records only); nothing about blocking changes."""
    if not prev or prev.get('state') in FINAL or prev.get('rerun_of') or not prev.get('release') or prev.get('release') == release:
        return None
    f = tail_record_file(status, prev['release'])
    f = f.with_name(f.stem + '.unfinished.json')
    _write_json(f, dict(prev, superseded_by=release, superseded_at=now()))
    return f


def rerun_cleared(rec):
    """Red ids whose LATEST rerun on the tail's own test build (same work folder) passed."""
    latest = {}
    for x in rec.get('reruns', []):
        if x.get('work') == rec.get('work'):
            latest[x['id']] = x
    return {i for i, x in latest.items() if x.get('verdict') == 'PASS' and not x.get('critical')}


VERDICT_LINE = re.compile(r'^(\S+) smoke tail (?:group (\S+): rc (-?\d+) -> (PASS|FAIL)'
                          r'|(\S+) (\S+) (\S+): PASS (\d+) \(want >= [^)]*\) FAIL (\d+).* rc (\S+) .*-> (PASS|FAIL|SKIP-ENV)( CRITICAL)?'
                          r'|(\S+): .* -> NOT-MEASURED)')


def results_from_log(log, items):
    """kitfix6: rebuild tail results from smokes.log (its verdict lines) for a tail whose release-tail.json lost them
    (release106-tail: an older smokes.py reset it to 0 results on every restart after a yield). Rows are matched by
    group case, by id (NOT-MEASURED) or by engine + script + mode+tag; FAIL details stay in smokes.log."""
    log = Path(log)
    if not log.exists():
        return []
    by_key = {}
    for r in items:
        by_key.setdefault(('run', r.get('engine'), r.get('script'), r.get('mode', '') + r.get('tag', '')), r)
        by_key.setdefault(('group', r.get('case')), r) if r.get('kind') == 'group' else None
        by_key.setdefault(('id', r['id']), r)
    out = []
    for line in log.read_text(errors='replace').splitlines():
        m = VERDICT_LINE.match(line)
        if not m:
            continue
        at = m.group(1)
        if m.group(2):
            r = by_key.get(('group', m.group(2)))
            if r:
                out.append(dict(id=r['id'], script=r['script'], verdict=m.group(4), rc=int(m.group(3)), at=at,
                                note='rebuilt from smokes.log'))
        elif m.group(5):
            r = by_key.get(('run', m.group(5), m.group(6), m.group(7)))
            if r:
                rc = m.group(10)
                out.append(dict(id=r['id'], script=r['script'], mode=m.group(7), verdict=m.group(11),
                                critical=bool(m.group(12)), rc=int(rc) if rc.lstrip('-').isdigit() else None,
                                passes=int(m.group(8)), want=r.get('want'), fails=[], at=at,
                                note=f'rebuilt from smokes.log ({m.group(9)} FAIL lines there)'))
                scope = re.search(r'\[data-scope ([0-9a-f]{32})\]', line)
                if scope:
                    out[-1]['data_scope'] = scope.group(1)
        elif m.group(13):
            r = by_key.get(('id', m.group(13)))
            if r:
                out.append(dict(id=r['id'], script=r['script'], verdict='NOT-MEASURED', at=at, note='rebuilt from smokes.log'))
    return out


def tally(results):
    """reds / critical / skip_env / not_measured lists, as run() builds them, for a list of results."""
    t = dict(reds=[], critical=[], skip_env=[], not_measured=[])
    for x in results:
        v = x.get('verdict')
        if v == 'FAIL':
            t['reds'].append(x['id'])
        elif v == 'SKIP-ENV':
            t['skip_env'].append(x['id'])
        elif v == 'NOT-MEASURED':
            t['not_measured'].append(x['id'])
        if x.get('critical'):
            t['critical'].append(x['id'])
    return t


def resume_point(prev, args, rev, items, log):
    """kitfix6: a tail restarted after a yield (rc 75) continues where it stopped instead of resetting
    release-tail.json to 0 results. Same release, work and plan rev, state running/yielded: keep its results (or rebuild
    them from smokes.log when an older smokes.py had reset them) and its `started`; return (results, rows left,
    SKIP-ENV ids already re-queued) or None for a fresh tail."""
    if not prev or prev.get('state') not in ('running', 'yielded') or not args.release:
        return None
    if (prev.get('release'), prev.get('work'), prev.get('rev')) != (args.release, args.work, rev):
        return None
    results = list(prev.get('results') or [])
    if not results:
        results = results_from_log(log, items)
    seen = {}
    for x in results:
        seen.setdefault(x['id'], []).append(x.get('verdict'))
    left, reran = [], set()
    for r in items:
        v = seen.get(r['id'])
        if not v:
            left.append(r)
        elif v[-1] == 'SKIP-ENV' and len(v) == 1:
            reran.add(r['id']); left.append(r)              # its one end-of-tail rerun is still owed
    return results, left, reran


class _Locked:
    def __init__(self, status):
        import fcntl
        Path(status).mkdir(parents=True, exist_ok=True)
        self.fd = open(Path(status) / 'release-tail.lock', 'a'); fcntl.flock(self.fd, fcntl.LOCK_EX)
    def __enter__(self):
        return self
    def __exit__(self, *a):
        self.fd.close()


def run(args):
    p = json.loads(Path(args.plan).read_text())
    items = p[args.tier]
    out = Path(args.out); out.mkdir(parents=True, exist_ok=True)
    log = out / 'smokes.log'
    # the plan's allowances (set at the freeze), the standing rulings as they are now, plus any given here
    # (a standing ruling lifted since the freeze no longer applies: the plan's copy of it is dropped)
    allow = parse_allow(allow_items([a for a in p.get('allow', []) if not a.get('standing')])
                        + allow_items(standing_rulings()) + (args.allow or []))
    at_load = load_rules(standing_rulings())
    skips = env_skips()
    reran = set()
    groups = {}
    for line in (Path(args.groups).read_text().splitlines() if args.groups else []):
        if line.strip() and not line.startswith('#'):
            k, _, v = line.partition('\t'); groups[k.strip()] = v.strip()
    rerun_of = getattr(args, 'rerun_of', None)
    resume = None
    if rerun_of is not None:
        state_file = out / 'rerun-smokes.json'          # a rerun never touches status/release-tail.json (kitfix5)
    elif args.tier == 'tail':
        state_file = STATUS / 'release-tail.json'
        if state_file.exists():
            prev = json.loads(state_file.read_text())
            if prev.get('state') in FINAL and prev.get('release') == args.release and args.release:
                print(f"smokes.py: the {args.release} tail already ended ({prev.get('state')}); rerun its rows with "
                      f"`smokes.py rerun --ids …`, never `run --tier tail` (it would reset release-tail.json)", file=sys.stderr)
                return 2
            resume = resume_point(prev, args, p['rev'], items, log)
            if resume is None:
                archive_tail(STATUS, prev)              # keep the previous release's tail as its record
                archive_superseded(STATUS, prev, args.release)
    else:
        state_file = out / 'gate-smokes.json'
    state = dict(tier=args.tier, rev=p['rev'], work=args.work, release=args.release, started=now(), state='running',
                 planned=len(items), results=[], reds=[], critical=[], out=str(out), plan=str(Path(args.plan).resolve()),
                 allow=[dict(target=t, regex=rx, max=mx) for t, rules in allow.items() for rx, mx in rules])
    if resume is not None:
        # kitfix6: continue the yielded tail: same `started` (its record key), its results, only the rows left
        res, items, owed = resume
        reran.update(owed)
        t = tally(res)
        state.update(started=prev['started'], results=res, reds=t['reds'], critical=t['critical'],
                     resumed=list(prev.get('resumed', [])) + [now()])
        for k in ('skip_env', 'not_measured'):
            if t[k]:
                state[k] = t[k]
        for k in ('ruled', 'reruns'):
            if prev.get(k):
                state[k] = prev[k]
        with log.open('a') as L:
            print(f"{now()} tail resumes ({prev.get('state')}): {len(res)} results kept, {len(items)} rows left", file=L)
    if rerun_of is not None:
        state['rerun_of'] = rerun_of
    def save():
        tmp = state_file.with_suffix('.tmp'); tmp.write_text(json.dumps(state, indent=1) + '\n'); tmp.replace(state_file)
        if args.tier == 'tail' and rerun_of is None and state['state'] in FINAL:
            archive_tail(STATUS, state)
    def pause(reason):
        # No verdict, evidence fetch or attempt for an unadmitted launch. The
        # tail unit retries from this checkpoint after the UI/network recovers.
        state.update(state='yielded', reason=reason)
        save()
        with log.open('a') as stream:
            print(f'{now()} {args.tier} yielded (uncounted): {reason}', file=stream)
        return 75

    save()
    w = f'~/arcfork/work/{args.work}'
    if mac(f'mkdir -p {w}/infra/release/smokes').returncode:
        return pause('work folder unavailable')
    copy = subprocess.run(['scp', '-q', *map(str, (HERE / 'smokes').glob('*.sh')), f'buildmac:arcfork/work/{args.work}/infra/release/smokes/'])
    if copy.returncode:
        return pause('smoke helpers unavailable')
    # Never reset the crash window on an interrupted tail.
    mark = f'{w}/build/runs/smoke-crash-mark'
    keep = f'test -f {mark} || ' if resume is not None else ''
    if mac(f'{keep}bash {w}/infra/release/smokes/mac-helper.sh mark {mark}').returncode:
        return pause('crash marker unavailable')
    t0 = time.time()
    deferred = set()
    deferred_load = set()
    # A connection loss can leave a written seed without a verdict. Start
    # any outstanding seed afresh, but reconnect a relaunch to a graded seed.
    scopes = {x['id']: x['data_scope'] for x in state['results'] if x.get('data_scope')}
    with log.open('a') as L:
        for r in items:
            if args.tier == 'tail' and (STATUS / 'release-staging').exists() and not args.during_staging:
                state.update(state='yielded', reason='release-staging exists: the next release has the UI'); save()
                print(f'{now()} tail yields to release-staging', file=L); return 75
            if data_family(r):
                seed = f"{r['engine']}-{r['after']}" if r.get('after') else r['id']
                if not r.get('after') and (resume is not None or r['id'] in reran):
                    scopes[seed] = uuid.uuid4().hex
                if seed in scopes:
                    r = dict(r, data_scope=scopes[seed])
            name, cmd, remote_out = remote_command(r, args.work)
            if cmd is None:
                # A bespoke group (fixtures, fake apps, mock cloud): its release script, from --groups (id<TAB>command,
                # run here on Linux). None given = red: a selected group never silently drops out.
                gcmd = groups.get(r['case'])
                if gcmd:
                    before = session_token(args.work)
                    if before is None or held(args.during_staging):
                        return pause(f"{r['id']}: console or connection unavailable")
                    rc = subprocess.run(['bash', '-c', gcmd], stdout=L, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL).returncode
                    # Some group scripts redirect the inner wrapper log and collapse its exit code.
                    if rc in (75, 255) or session_token(args.work) != before:
                        return pause(f"{r['id']}: group interrupted or UI refused")
                else:
                    rc = 1
                verdict = 'PASS' if rc == 0 else 'FAIL'
                res = dict(id=r['id'], script=r['script'], verdict=verdict, rc=rc, at=now(),
                           note=gcmd or 'no --groups command for this group')
                state['results'].append(res)
                if rc:
                    state['reds'].append(r['id'])
                save(); print(f"{now()} smoke {args.tier} group {r['case']}: rc {rc} -> {verdict}", file=L, flush=True); continue
            gate_load = None
            admission = (None, None, 0)
            timing = r.get('tier') == 'timing'
            for attempt in range(1, 16):
                while held(args.during_staging):
                    if args.tier == 'tail' and (STATUS / 'release-staging').exists() and not args.during_staging:
                        return pause('another release has the UI')
                    time.sleep(30)
                if session_token(args.work) is None:
                    return pause(f"{r['id']}: console, previous app or connection unavailable")
                need = r['idle'] if r['idle'] is not None else 6
                idle_wait = mac(f'bash {w}/infra/release/smokes/mac-helper.sh idle {need} 900')
                if idle_wait.returncode == 255:
                    return pause(f"{r['id']}: connection lost during idle check")
                idle = idle_wait.stdout.strip()
                if idle_wait.returncode and need > 60 and args.tier == 'tail' and r['id'] not in deferred:
                    # tailreds6: a full-screen case that needs minutes of HID idle went unrun in three tails in a row
                    # (other agents' real input on the shared Mac): once, it goes to the end of the tail instead.
                    deferred.add(r['id']); items.append(r); rc = None
                    print(f"{now()} smoke {args.tier} {r['id']}: {idle}; deferred to the end of the tail", file=L, flush=True)
                    break
                if timing:
                    rc, admission = run_timing(cmd, r, args, L)
                    _, gate_load, _ = admission
                else:
                    rc = subprocess.run(SSH + [cmd], stdout=L, stderr=subprocess.STDOUT).returncode
                if rc == 255:
                    return pause(f"{r['id']}: connection lost during check")
                if rc != 75 or admission[0] is False:
                    break
                print(f'{now()} lock refused ({r["id"]}), retry in 60 s', file=L, flush=True); time.sleep(60)
            else:
                return pause(f"{r['id']}: UI lock refused")
            if rc is None:
                continue
            if timing and admission[0] is False:
                _, gate_load, waited = admission
                act = timing_gate_action(r, args.tier, False, deferred_load)
                if act == 'defer':
                    deferred_load.add(r['id']); items.append(r)
                    print(f"{now()} smoke tail {r['id']}: load {gate_load} not below {LOAD_BELOW:g} after {waited} s; deferred to the end of the tail", file=L, flush=True)
                    continue
                if act == 'not-measured':
                    res = dict(id=r['id'], script=r['script'], mode=r['mode'] + r['tag'], verdict='NOT-MEASURED',
                               reason=f'not measured (load): 1-min load {gate_load} not below {LOAD_BELOW:g} after {waited} s, twice',
                               gate_load=gate_load, at=now())
                    state['results'].append(res); state.setdefault('not_measured', []).append(r['id']); save()
                    print(f"{now()} smoke tail {r['id']}: {res['reason']} -> NOT-MEASURED (not a red)", file=L, flush=True)
                    continue
            d = out / args.tier / name
            if (r.get('data_scope') or r['id'] in reran) and d.exists():
                d.rename(d.with_name(f'{name}-prior-{uuid.uuid4().hex}'))
            d.mkdir(parents=True, exist_ok=True)
            fetch = subprocess.run(['rsync', '-az', '--exclude=home', '--exclude=Data', '--exclude=Chromium', f'buildmac:{remote_out.replace("~/", "")}/', f'{d}/'])
            if fetch.returncode in (10, 12, 30, 35, 255):
                return pause(f"{r['id']}: evidence connection lost")
            text = (d / 'log.txt').read_text(errors='replace') if (d / 'log.txt').exists() else ''
            runner = (d / 'runner.txt').read_text(errors='replace') if (d / 'runner.txt').exists() else ''
            load = runner_load(runner) if runner else None
            load_start, load_end = runner_loads(runner)
            ok, critical, npass, left, allowed, info = judge(text, r, allow, load, at_load, skips)
            if rc and r['case'] in OCCLUSION_CASES:
                ok = False
                left.append(f'runner: exit {rc}')
            if (d / 'hang.txt').exists():
                ok, critical = False, True; left.append('runner: still running at its limit (hang.txt sampled)')
            if not text.strip():
                ok = False; left.append('no log.txt / 0 assertions (zero-guard)')
            if r['script'] == 'cbperf':   # standing ruling: first key must PASS, the median is recorded
                ok = npass >= info['want_effective'] and 'PASS cbperf: first keystroke' in text and not [l for l in left if 'median keystroke' not in l]
            if fetch.returncode:
                ok = False
                left.append(f'evidence transfer failed (rsync {fetch.returncode})')
            # standing (lead 2026-12-01T16:01Z): a check that only skipped itself for the environment is SKIP-ENV, never
            # a red. Repeat at the end of the tail, or of either tier for a covered input.
            skip_env = info['skip_env'] if (not ok and not critical and not left and r['script'] != 'cbperf') else []
            verdict = 'PASS' if ok else 'SKIP-ENV' if skip_env else 'FAIL'
            res = dict(id=r['id'], script=r['script'], mode=r['mode'] + r['tag'], verdict=verdict, critical=critical, rc=rc,
                       passes=npass, want=r['want'], want_effective=info['want_effective'], fails=left[:20], allowed=allowed,
                       allowances=info['rules'], idle=idle, load_start=load_start, load_end=load_end, at=now())
            if gate_load is not None:
                res['gate_load'] = gate_load
            if r.get('data_scope'):
                res['data_scope'] = r['data_scope']
            if skip_env:
                res['skip_env'] = skip_env[:3]
            state['results'].append(res)
            if skip_env:
                state.setdefault('skip_env', []).append(r['id'])
                if (args.tier == 'tail' or r['case'] in OCCLUSION_CASES) and r['id'] not in reran:
                    reran.add(r['id']); items.append(r)
                    print(f"{now()} smoke {args.tier} {r['id']}: SKIP-ENV ({skip_env[0]}); rerun at the end of the {args.tier}", file=L, flush=True)
            elif not ok:
                state['reds'].append(r['id'])
            if critical:
                state['critical'].append(r['id'])
            save()
            wanted = f"{info['want_effective']} = {r['want']} - {info['lowered_by']} allowed" if info['lowered_by'] else r['want']
            scope = f" [data-scope {r['data_scope']}]" if r.get('data_scope') else ''
            print(f"{now()} smoke {args.tier} {r['engine']} {r['script']} {r['mode']}{r['tag']}: PASS {npass} (want >= {wanted}) "
                  f"FAIL {len(left)}{' ALLOWED ' + str(len(allowed)) if allowed else ''} rc {rc} [{idle}] [load {load_start}/{load_end}]{scope} -> {verdict}{' CRITICAL' if critical else ''}",
                  file=L, flush=True)
            if critical and args.tier == 'gate':
                break
    crash = mac(f'bash {w}/infra/release/smokes/mac-helper.sh crashes {w}/build/runs/smoke-crash-mark')
    if crash.returncode == 255:
        return pause('crash audit connection lost')
    if crash.returncode:
        state['critical'].append('crash report: ' + crash.stdout.strip().replace('\n', ' '))
    state.update(state='complete' if not state['reds'] and not state['critical'] else 'red', ended=now(),
                 minutes=round((time.time() - t0) / 60, 1))
    save()
    with log.open('a') as L:
        nm = f"; not measured (load) {state['not_measured']}" if state.get('not_measured') else ''
        print(f"{now()} {args.tier} smokes {state['state']}: {len(state['results'])} launches in {state['minutes']} min; reds {state['reds']} critical {state['critical']}{nm}", file=L)
    return 0 if state['state'] == 'complete' else 1


def tail_status(args):
    f = Path(args.status) / 'release-tail.json'
    if not f.exists():
        print('no release tail recorded'); return 0
    s = json.loads(f.read_text())
    archive_tail(args.status, s)
    print(json.dumps({k: s.get(k) for k in ('release', 'rev', 'state', 'started', 'ended', 'reds', 'critical', 'ruled', 'not_measured')}, indent=1))
    return 0


def rerun(args):
    """Rerun some of a previous release's tail rows on its own test build and ADD the results to its record."""
    status = Path(args.status)
    live_f = status / 'release-tail.json'
    live = json.loads(live_f.read_text()) if live_f.exists() else None
    rec_f = tail_record_file(status, args.release)
    rec = json.loads(rec_f.read_text()) if rec_f.exists() else None
    if live and live.get('release') == args.release and live.get('state') in FINAL and not (rec and rec.get('started') != live.get('started')):
        rec = archive_tail(status, live)
    if not rec or rec.get('state') not in FINAL:
        print(f'smokes.py rerun: no ended {args.release} tail recorded (release-tail.json / {rec_f}); a running tail reruns its own SKIP-ENV rows', file=sys.stderr)
        return 2
    if rec.get('work') and args.work != rec['work']:
        print(f"smokes.py rerun: the {args.release} tail ran on work/{rec['work']}; a rerun must use the same test build (--work {rec['work']})", file=sys.stderr)
        return 2
    ids = [i for a in args.ids for i in a.split(',') if i]
    p = json.loads(Path(args.plan).read_text())
    rows = [r for r in p['tail'] if r['id'] in ids or r.get('case') in ids]
    unknown = [i for i in ids if not any(i in (r['id'], r.get('case')) for r in rows)]
    if unknown or not rows:
        print(f'smokes.py rerun: not in the plan\'s tail: {unknown or ids}', file=sys.stderr); return 2
    try:
        rows = rerun_rows(p, rows)
    except ValueError as exc:
        print(f'smokes.py rerun: {exc}', file=sys.stderr); return 2
    out = Path(args.out); out.mkdir(parents=True, exist_ok=True)
    if any((out / item).exists() for item in ('tail', 'smokes.log', 'rerun-plan.json', 'rerun-smokes.json')):
        out = out / ('rerun-' + uuid.uuid4().hex)
        out.mkdir()
    print(f'rerun evidence: {out}', flush=True)
    with (out / 'rerun-plan.json').open('x') as stream:
        json.dump(dict(p, tail=rows), stream, indent=1)
        stream.write('\n')
    a = SimpleNamespace(**vars(args)); a.out = str(out); a.plan = str(out / 'rerun-plan.json'); a.tier = 'tail'; a.rerun_of = rec.get('started')
    rc = run(a)
    st = json.loads((out / 'rerun-smokes.json').read_text())
    # A partial rerun has no completed crash audit. Never clear a blocker with it.
    if rc == 75:
        return rc
    adds = [dict(id=r['id'], verdict=r['verdict'], critical=bool(r.get('critical')), at=r.get('at'), work=args.work,
                 out=str(out), passes=r.get('passes'), want=r.get('want'), fails=(r.get('fails') or [])[:5],
                 **({'data_scope': r['data_scope']} if r.get('data_scope') else {})) for r in st['results']]
    crash = [c for c in st.get('critical', []) if str(c).startswith('crash report')]
    with _Locked(status):
        targets = [rec_f]
        live = json.loads(live_f.read_text()) if live_f.exists() else None
        if live and live.get('release') == args.release and live.get('started') == rec.get('started'):
            targets.append(live_f)
        for f in targets:
            d = json.loads(f.read_text()) if f.exists() else dict(rec)
            d.setdefault('reruns', []).extend(adds)
            if crash:
                d['critical'] = list(d.get('critical', [])) + [f'rerun {out}: {c}' for c in crash]
            _write_json(f, d)
    print(f"rerun {args.release} on work/{args.work}: " + ', '.join(f"{x['id']} {x['verdict']}" for x in adds)
          + (f'; crash reports: {crash}' if crash else ''))
    return rc


def blockers(args):
    """The next release waits while the previous tail is red and not ruled (or rerun green on its own build), or has a
    crash/hang. Fails closed when release-tail.json was reset after the tail ended, or reads "running, 0 done"."""
    status = Path(args.status)
    f = status / 'release-tail.json'
    if not f.exists():
        print('OK: no release tail recorded'); return 0
    s = json.loads(f.read_text())
    rec_f = tail_record_file(status, s.get('release'))
    rec = json.loads(rec_f.read_text()) if rec_f.exists() else None
    warn = ''
    if rec and rec.get('state') in FINAL and rec.get('started') != s.get('started'):
        # release095: an older smokes.py's `run --tier tail` (a rerun) rewrote the file after the tail had ended.
        warn = (f"; release-tail.json was rewritten at {s.get('started')} ({s.get('state')}, {len(s.get('results', []))} done) "
                f"after the {s.get('release')} tail ended: judged by its record {rec_f.name} (rerun with `smokes.py rerun`)")
        rec = dict(rec, ruled=sorted(set(rec.get('ruled', [])) | set(s.get('ruled', []))))
        s = rec
    elif s.get('state') in FINAL:
        s = archive_tail(status, s) or s
    if s.get('state') in ('running', 'yielded') and not s.get('results') and s.get('out'):
        # kitfix6: a running/yielded tail whose file lost its results: its smokes.log still has the verdicts
        try:
            items = json.loads(Path(s.get('plan') or Path(s['out']).parent / 'plan.json').read_text())['tail']
        except (OSError, ValueError, KeyError):
            items = []
        got = results_from_log(Path(s['out']) / 'smokes.log', items)
        if got:
            t = tally(got)
            s = dict(s, results=got, reds=t['reds'], critical=t['critical'], skip_env=t['skip_env'], not_measured=t['not_measured'])
            warn += f"; release-tail.json had 0 results: {len(got)} verdicts rebuilt from {s['out']}/smokes.log"
    if s.get('state') == 'running' and not s.get('results'):
        print(f"BLOCKED: {s.get('release')} tail running, 0 done (started {s.get('started')}): no evidence yet; a run that "
              f"reset release-tail.json looks like this too. Wait for its first result, or rule this line{warn}"); return 1
    ruled = set(s.get('ruled', []))
    cleared = rerun_cleared(s)
    reds = [r for r in s.get('reds', []) if r not in ruled and r not in cleared]
    if s.get('critical'):
        print(f"BLOCKED: {s.get('release')} tail has crash/hang-class reds: {s['critical']} (never self-ruled; lead){warn}"); return 1
    if reds:
        print(f"BLOCKED: {s.get('release')} tail red: {reds}: fix on main, rerun (smokes.py rerun), or rule it (add the id to 'ruled' with the evidence){warn}"); return 1
    sk = f"; SKIP-ENV (not reds, lead 2026-12-01T16:01Z): {sorted(set(s['skip_env']))}" if s.get('skip_env') else ''
    if s.get('not_measured'):
        sk += f"; not measured (load, not reds): {sorted(set(s['not_measured']))}"
    rr = sorted(cleared & set(s.get('reds', [])) - ruled)
    if rr:
        sk += f"; rerun green on work/{s.get('work')}: {rr}"
    if s.get('state') in ('running', 'yielded'):
        print(f"OK with FYI: {s.get('release')} tail {s['state']} ({len(s.get('results', []))} done, no reds so far){sk}{warn}; its rest joins this release's tail")
        return 0
    print(f"OK: {s.get('release')} tail {s.get('state')}{sk}{warn}"); return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest='cmd', required=True)
    a = sub.add_parser('plan'); a.add_argument('--from', dest='base'); a.add_argument('--to', default='HEAD')
    a.add_argument('--extra'); a.add_argument('--json')
    a.add_argument('--allow', action='append', help='CASE_OR_RUN_ID=REGEX[:MAX]: a lead-ruled line, stored in the plan for run')
    a.add_argument('--budget', type=int, default=900, help='gate smoke seconds (core always runs; security/engine picks too); 0 = no cap')
    b = sub.add_parser('run'); b.add_argument('--plan', required=True); b.add_argument('--tier', choices=('gate', 'tail'), required=True)
    b.add_argument('--work', required=True); b.add_argument('--out', required=True); b.add_argument('--release', default='')
    b.add_argument('--allow', action='append', help='CASE_OR_RUN_ID=REGEX[:MAX] (a lead-approved line)')
    b.add_argument('--load-wait', type=int, default=1800,
                   help='tail timing rows: seconds to wait for 1-min load < 8 (twice: now and at the end of the tail)')
    b.add_argument('--groups', help='id<TAB>command per bespoke group (run on Linux; rc 0 = PASS)')
    b.add_argument('--during-staging', action='store_true',
                   help='the release that owns status/release-staging (its gate, or its tail before staging is removed); others wait for it')
    r = sub.add_parser('rerun', help="rerun a previous release's tail rows on its own test build; adds to its record")
    r.add_argument('--plan', required=True); r.add_argument('--ids', action='append', required=True, help='row ids or cases, comma-separated')
    r.add_argument('--work', required=True); r.add_argument('--out', required=True); r.add_argument('--release', required=True)
    r.add_argument('--allow', action='append'); r.add_argument('--groups'); r.add_argument('--load-wait', type=int, default=1800)
    r.add_argument('--during-staging', action='store_true'); r.add_argument('--status', default=str(STATUS))
    for n in ('tail-status', 'blockers'):
        c = sub.add_parser(n); c.add_argument('--status', default=str(STATUS))
    args = ap.parse_args()
    return dict(plan=plan, run=run, rerun=rerun, **{'tail-status': tail_status, 'blockers': blockers})[args.cmd](args)


if __name__ == '__main__':
    def interrupted(signum, _frame):
        raise SystemExit(128 + signum)
    signal.signal(signal.SIGTERM, interrupted)
    signal.signal(signal.SIGINT, interrupted)
    sys.exit(main())
