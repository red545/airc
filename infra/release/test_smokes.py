#!/usr/bin/env python3
"""Unit checks for smokes.py: judging, idle ordering, Debug mapping and blockers (no Mac needed)."""
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parent))
import smokes  # noqa: E402

DEFAULTS = {'overhead_seconds': 0, 'idle_by_mode': {'bg': 0, 'posted': 0, 'real': 6, 'tfg': 6}}


def run(id, mode, seconds, idle=None, after=None, engine='chromium'):
    return dict(id=f'{engine}-{id}', case=id, engine=engine, mode=mode, seconds=seconds, idle=idle, after=after,
                kind='nf', want=1, script=id, tag='')


class Judge(unittest.TestCase):
    def test_want_and_fails(self):
        r = dict(case='x', id='chromium-x', want=2, allow_env=None)
        self.assertTrue(smokes.judge('PASS a\nPASS b\n', r, {})[0])
        self.assertFalse(smokes.judge('PASS a\n', r, {})[0])
        ok, critical, _, left, _, _ = smokes.judge('PASS a\nPASS b\nFAIL the app crashed\n', r, {})
        self.assertFalse(ok); self.assertTrue(critical); self.assertEqual(len(left), 1)

    def test_allowances_are_bounded(self):
        r = dict(case='x', id='chromium-x', want=1, allow_env={'regex': 'covered', 'max': 1})
        self.assertTrue(smokes.judge('PASS a\nFAIL-ENV covered\n', r, {})[0])
        self.assertFalse(smokes.judge('PASS a\nFAIL-ENV covered\nFAIL-ENV covered\n', r, {})[0])
        self.assertTrue(smokes.judge('PASS a\nFAIL k i\n', r, {'x': [('k i', 1)]})[0])

    def test_lead_allowance_lowers_the_want(self):
        # agentpane2 real, 0.1.64: 222 PASS + the one ruled line = the want 223: green, and the json says why
        r = dict(case='agentpane2-real', id='chromium-agentpane2-real', want=4, allow_env=None)
        allow = smokes.parse_allow(['chromium-agentpane2-real=^FAIL needs you \\[notification\\]:1'])
        ok, critical, n, left, allowed, info = smokes.judge('PASS a\nPASS b\nPASS c\nFAIL needs you [notification]\n', r, allow)
        self.assertTrue(ok); self.assertFalse(critical); self.assertEqual(left, [])
        self.assertEqual((info['want'], info['want_effective'], info['lowered_by']), (4, 3, 1))
        self.assertEqual(info['rules'][0]['matched'], 1)
        # strict: one more missing PASS is red
        self.assertFalse(smokes.judge('PASS a\nPASS b\nFAIL needs you [notification]\n', r, allow)[0])
        # strict: any other FAIL is red
        self.assertFalse(smokes.judge('PASS a\nPASS b\nPASS c\nFAIL needs you [notification]\nFAIL other\n', r, allow)[0])
        # the allowed line passing instead: the want stays whole
        ok, _, _, _, _, info = smokes.judge('PASS a\nPASS b\nPASS c\nPASS needs you\n', r, allow)
        self.assertTrue(ok); self.assertEqual(info['want_effective'], 4)
        self.assertFalse(smokes.judge('PASS a\nPASS b\nPASS c\n', r, allow)[0])
        # over MAX: nothing is excused and the want is not lowered
        two = 'PASS a\nPASS b\nFAIL needs you [notification]\nFAIL needs you [notification]\n'
        ok, _, _, left, _, info = smokes.judge(two, r, allow)
        self.assertFalse(ok); self.assertEqual(len(left), 2); self.assertEqual(info['want_effective'], 4)
        self.assertFalse(info['rules'][0]['excused'])

    def test_allowance_rules_for_case_and_run_count_a_line_once(self):
        r = dict(case='x', id='webkit-x', want=2, allow_env={'regex': 'covered', 'max': 1})
        allow = {'x': [('dup', 1)], 'webkit-x': [('dup', 1)]}
        ok, _, _, _, allowed, info = smokes.judge('PASS a\nFAIL dup\nFAIL-ENV covered\n', r, allow)
        self.assertTrue(ok); self.assertEqual(info['lowered_by'], 1); self.assertEqual(len(allowed), 2)
        # the catalog's FAIL-ENV note excuses but does not lower the want
        ok, _, _, _, _, info = smokes.judge('PASS a\nFAIL-ENV covered\n', r, allow)
        self.assertFalse(ok); self.assertEqual(info['want_effective'], 2)

    def test_parse_allow(self):
        self.assertEqual(smokes.parse_allow(['a=^FAIL x:3', 'a=^FAIL x:3', 'b=FAIL 10:20 y']),
                         {'a': [('^FAIL x', 3)], 'b': [('FAIL 10:20 y', 1)]})


class Standing(unittest.TestCase):
    """A standing lead ruling joins every plan and run by itself and covers the case's subset runs (0.1.65's tail:
    the 05:34Z full-screen lines were allowed for agentpane2-posted/-real but not for -ux3, -needsyou, -agentfix)."""
    LINE = 'FAIL agentpane2 chromium: needs you [notification, from a full-screen window] [posted: x]'

    def rulings(self, d, lifted=None):
        f = Path(d) / 'standing.json'
        f.write_text(json.dumps(dict(rulings=[
            dict(target='chromium-agentpane2-posted', regex=r'^FAIL agentpane2 chromium: needs you \[notification', max=3,
                 ruled='lead 2026-11-27T05:34Z', why='posted only', **({'lifted': lifted} if lifted else {})),
            dict(target='y', regex='z', max=1, ruled='lead', why='w', lifted='lead: fixed')])))
        return f

    def test_subset_runs_inherit_the_parent_rule(self):
        allow = smokes.parse_allow([r'chromium-agentpane2-posted=^FAIL agentpane2 chromium: needs you \[notification:3'])
        sub = dict(case='agentpane2-posted-ux3', id='chromium-agentpane2-posted-ux3', engine='chromium', want=3,
                   allow_env=None, subset_of='agentpane2-posted')
        ok, _, _, left, allowed, info = smokes.judge(f'PASS a\nPASS b\n{self.LINE}\n', sub, allow)
        self.assertTrue(ok); self.assertEqual(left, []); self.assertEqual(info['want_effective'], 2)
        # without subset_of (as before): red
        self.assertFalse(smokes.judge(f'PASS a\nPASS b\n{self.LINE}\n', dict(sub, subset_of=None), allow)[0])
        # another engine's rule never covers it
        other = smokes.parse_allow([r'webkit-agentpane2-posted=^FAIL agentpane2 chromium: needs you:3'])
        self.assertFalse(smokes.judge(f'PASS a\nPASS b\n{self.LINE}\n', sub, other)[0])
        # a case rule reaches subsets too; still strict on other FAILs
        case = smokes.parse_allow([r'agentpane2-posted=needs you \[notification:3'])
        self.assertTrue(smokes.judge(f'PASS a\nPASS b\n{self.LINE}\n', sub, case)[0])
        self.assertFalse(smokes.judge(f'PASS a\nPASS b\n{self.LINE}\nFAIL other\n', sub, case)[0])

    FS = 'FAIL cbfocus (WebKit, fix) fsrace: left element full screen within 1500 ms (1738 ms)'
    FS_RX = r'^FAIL cbfocus \(WebKit, fix\) fsrace: left element full screen within 1500 ms \([0-9]+ ms\)$'

    def test_runner_load(self):
        self.assertEqual(smokes.runner_load('load-at-start { 8.09 13.10 10.60 }\nload-at-end { 16.98 14.39 11.17 }\n'), 16.98)
        self.assertEqual(smokes.runner_load('load-at-start { 3.1 9.9 9.9 }\n'), 3.1)    # the 1-min value only
        self.assertIsNone(smokes.runner_load('runner: still running\n'))
        self.assertIsNone(smokes.runner_load(None))

    def test_measured_at_load_ruling_needs_the_load(self):
        """0.1.74's tail: webkit-cbfocus-tfg-C fsrace 1738 ms at load 8.1/17.0 (lead 2026-12-01T05:41Z standing)."""
        r = dict(case='cbfocus-tfg-C', id='webkit-cbfocus-tfg-C', engine='webkit', want=3, allow_env=None)
        at = {'webkit-cbfocus-tfg-C': [(self.FS_RX, 1, 8.0)]}
        text = f'PASS a\nPASS b\n{self.FS}\n'
        ok, _, _, left, allowed, info = smokes.judge(text, r, {}, 17.0, at)
        self.assertTrue(ok); self.assertEqual(allowed, [self.FS]); self.assertEqual(info['want_effective'], 2)
        self.assertEqual(info['rules'][0]['load'], 17.0)
        self.assertFalse(smokes.judge(text, r, {}, 7.9, at)[0])       # quiet machine: a real red
        self.assertFalse(smokes.judge(text, r, {}, None, at)[0])      # no load recorded: red
        self.assertFalse(smokes.judge(text, r, {}, 17.0, None)[0])    # without the ruling: red
        # stuck ("never"), a second line, or another FAIL stay red at any load
        never = 'FAIL cbfocus (WebKit, fix) fsrace: left element full screen within 1500 ms (never)'
        self.assertFalse(smokes.judge(f'PASS a\nPASS b\n{never}\n', r, {}, 17.0, at)[0])
        self.assertFalse(smokes.judge(f'PASS a\nPASS b\n{self.FS}\n{self.FS}\n', r, {}, 17.0, at)[0])
        self.assertFalse(smokes.judge(f'PASS a\nPASS b\n{self.FS}\nFAIL other\n', r, {}, 17.0, at)[0])
        # a crash-class line is never excused, even if a regex would match it
        crash = {'webkit-cbfocus-tfg-C': [(r'^FAIL', 1, 8.0)]}
        ok, critical, *_ = smokes.judge('PASS a\nPASS b\nFAIL the app crashed\n', r, {}, 17.0, crash)
        self.assertFalse(ok); self.assertTrue(critical)

    def test_measured_at_load_rulings_are_not_unconditional(self):
        rules = [dict(target='x', regex='y', max=1, ruled='lead', why='w'),
                 dict(target='webkit-cbfocus-tfg-C', regex=self.FS_RX, max=1, load_min=8, ruled='lead', why='w')]
        self.assertEqual(smokes.allow_items(rules), ['x=y:1'])
        self.assertEqual(smokes.load_rules(rules), {'webkit-cbfocus-tfg-C': [(self.FS_RX, 1, 8.0)]})
        with tempfile.TemporaryDirectory() as d:
            bad = Path(d) / 'bad.json'
            bad.write_text(json.dumps(dict(rulings=[dict(target='x', regex='y', ruled='lead', why='w', load_min='high')])))
            with self.assertRaises(SystemExit):
                smokes.standing_rulings(bad)

    def test_repo_load_rulings_match_only_the_timing_lines(self):
        """The lead's 2026-12-01T05:41Z standing rulings: the 0.1.74 tail lines match, the stuck forms don't."""
        at = smokes.load_rules(smokes.standing_rulings())
        fs = at['cbfocus-tfg-C'][0]; ev = at['chromium-events-fg'][0]
        self.assertEqual((fs[1], fs[2], ev[1], ev[2]), (4, 8.0, 1, 8.0))
        import re
        self.assertTrue(re.search(fs[0], self.FS))
        self.assertFalse(re.search(fs[0], 'FAIL cbfocus (WebKit, fix) fsrace: left element full screen within 1500 ms (never)'))
        self.assertFalse(re.search(fs[0], 'FAIL cbfocus (WebKit, fix) fstab: every tab switch left element full screen within 4 s, never stuck (2 of 3; stuck: b)'))
        self.assertTrue(re.search(ev[0], "FAIL split (resize): the drag kept the display's pace: 9 of 70 frames longer than 1.5 intervals at 120 Hz"))
        self.assertFalse(re.search(ev[0], "FAIL split (resize): the app hung"))

    def test_repo_exit_time_ruling_covers_every_exit_case(self):
        """Lead 2026-12-01T16:01Z: every cbfocus full-screen EXIT-time line (fsrace, fsbutton, fsesc, fstab), both
        engines, at load >= 8; never a stuck/never line. 0.1.75's tail: fsbutton 1782 ms at load 17.96."""
        import re
        rx, mx, lmin = smokes.load_rules(smokes.standing_rulings())['cbfocus-tfg-C'][0]
        self.assertEqual((mx, lmin), (4, 8.0))
        for case in ('fsrace', 'fsbutton', 'fsesc', 'fstab'):
            for eng in ('WebKit', 'Chromium'):
                self.assertTrue(re.search(rx, f'FAIL cbfocus ({eng}, fix) {case}: left element full screen within 1500 ms (1782 ms)'), (case, eng))
            self.assertFalse(re.search(rx, f'FAIL cbfocus (WebKit, fix) {case}: left element full screen within 1500 ms (never)'))
        self.assertFalse(re.search(rx, 'FAIL cbfocus (WebKit, fix) fstab: every tab switch left element full screen within 4 s, never stuck (2 of 3; stuck: b)'))
        self.assertFalse(re.search(rx, 'FAIL cbfocus (WebKit, fix) fsflip: left element full screen within 1500 ms (1782 ms)'))
        self.assertFalse(re.search(rx, 'FAIL cbfocus (WebKit, fix) fullscreen: left element full screen within 1500 ms (1782 ms)'))
        # the real 0.1.75 run: the case rule reaches webkit-cbfocus-tfg-C through r['case']
        r = dict(case='cbfocus-tfg-C', id='webkit-cbfocus-tfg-C', engine='webkit', want=21, allow_env=None)
        line = 'FAIL cbfocus (WebKit, fix) fsbutton: left element full screen within 1500 ms (1782 ms)'
        text = 'PASS x\n' * 20 + line + '\n'
        at = smokes.load_rules(smokes.standing_rulings())
        self.assertTrue(smokes.judge(text, r, {}, 17.96, at)[0])
        self.assertFalse(smokes.judge(text, r, {}, 7.5, at)[0])

    def test_repo_exit_time_ruling_covers_several_lines_in_one_run(self):
        """Lead 2026-12-04T23:38Z: any number of exit-time lines (0.1.77's tail: fsbutton 2065, fstab 1545, fsrace
        1610 ms in one WebKit run, load 4.68 at start, 11.63 at end); never a "never left" line."""
        r = dict(case='cbfocus-tfg-C', id='webkit-cbfocus-tfg-C', engine='webkit', want=20, allow_env=None)
        lines = [f'FAIL cbfocus (WebKit, fix) {c}: left element full screen within 1500 ms ({ms} ms)'
                 for c, ms in (('fsbutton', 2065), ('fstab', 1545), ('fsrace', 1610))]
        text = 'PASS x\n' * 17 + '\n'.join(lines) + '\n'
        at = smokes.load_rules(smokes.standing_rulings())
        ok, _, _, left, allowed, info = smokes.judge(text, r, {}, 11.63, at)
        self.assertTrue(ok); self.assertEqual(allowed, lines); self.assertEqual(info['want_effective'], 17)
        self.assertFalse(smokes.judge(text, r, {}, 7.5, at)[0])                      # quiet machine: red
        four = text + 'FAIL cbfocus (WebKit, fix) fsesc: left element full screen within 1500 ms (1700 ms)\n'
        self.assertTrue(smokes.judge(four, dict(r, want=21), {}, 11.63, at)[0])       # all four exit cases
        never = 'FAIL cbfocus (WebKit, fix) fsesc: left element full screen within 1500 ms (never)\n'
        self.assertFalse(smokes.judge(text + never, dict(r, want=21), {}, 11.63, at)[0])
        self.assertFalse(smokes.judge(text + 'FAIL other\n', dict(r, want=21), {}, 11.63, at)[0])

    def test_repo_split_divider_tick_ruling_at_load(self):
        """Lead 2026-12-05T08:30Z: the split divider-tick p95 timing line, measured at load (0.1.78 tail: 198 PASS +
        p95 8.992 ms at load 9.81 + the pace line; rerun 262 PASS + p95 11.135 ms at load 23.53); never at low load."""
        import re
        rules = smokes.load_rules(smokes.standing_rulings())['chromium-events-fg']
        tick = next(x for x in rules if 'divider tick' in x[0])
        self.assertEqual((tick[1], tick[2]), (1, 8.0))
        line = 'FAIL split (resize): each divider tick fits a 120 Hz frame (p95 8.992 ms of 8.3)'
        pace = "FAIL split (resize): the drag kept the display's pace: 16 of 77 frames longer than 1.5 intervals at 120 Hz"
        self.assertTrue(re.search(tick[0], line))
        self.assertFalse(re.search(tick[0], 'FAIL split (resize): each divider tick fits a 120 Hz frame (never)'))
        self.assertFalse(re.search(tick[0], 'FAIL split (resize): the app hung'))
        at = smokes.load_rules(smokes.standing_rulings())
        r = dict(case='events-fg', id='chromium-events-fg', engine='chromium', want=200, allow_env=None)
        tail = 'PASS x\n' * 198 + line + '\n' + pace + '\n'
        ok, _, _, left, allowed, info = smokes.judge(tail, r, {}, 9.81, at)
        self.assertTrue(ok); self.assertEqual(sorted(allowed), sorted([line, pace])); self.assertEqual(left, [])
        self.assertFalse(smokes.judge(tail, r, {}, 7.5, at)[0])                       # quiet machine: red
        rerun = 'PASS x\n' * 262 + 'FAIL split (resize): each divider tick fits a 120 Hz frame (p95 11.135 ms of 8.3)\n'
        self.assertTrue(smokes.judge(rerun, r, {}, 23.53, at)[0])
        self.assertFalse(smokes.judge(tail + line + '\n', r, {}, 9.81, at)[0])          # max 1 tick line
        self.assertFalse(smokes.judge(tail + 'FAIL other\n', r, {}, 9.81, at)[0])

    PIP = 'SKIP pipcontrols: owner HID idle must be at least 120 seconds'

    def test_env_skip_is_not_a_red(self):
        """Lead 2026-12-01T16:01Z: an environment self-skip (0.1.75 tail chromium-pipcontrols-bg PASS 9 of 52, FAIL 0)
        never blocks; any FAIL, crash or missing log keeps it red."""
        skips = smokes.env_skips()
        r = dict(case='pipcontrols-bg', id='chromium-pipcontrols-bg', engine='chromium', want=52, allow_env=None)
        text = 'PASS x\n' * 9 + self.PIP + '\n'
        ok, critical, _, left, _, info = smokes.judge(text, r, {}, None, None, skips)
        self.assertFalse(ok); self.assertEqual(left, []); self.assertEqual(info['skip_env'], [self.PIP])
        self.assertEqual(smokes.judge(text, r, {}, None, None, None)[5]['skip_env'], [])          # no rule: plain red
        self.assertEqual(smokes.judge(text + 'FAIL other\n', r, {}, None, None, skips)[5]['skip_env'], [])
        self.assertEqual(smokes.judge(text + 'FAIL the app crashed\n', r, {}, None, None, skips)[5]['skip_env'], [])
        self.assertEqual(smokes.judge('PASS x\n' * 9, r, {}, None, None, skips)[5]['skip_env'], [])  # no skip line
        self.assertEqual(smokes.judge('PASS x\n' * 9 + 'SKIP-ENV the display slept\n', r, {}, None, None, skips)[5]['skip_env'],
                         ['SKIP-ENV the display slept'])
        self.assertEqual(smokes.judge('PASS x\n' * 9 + 'SKIP pipcontrols: Chromium only\n', r, {}, None, None, skips)[5]['skip_env'], [])
        ok, *_ , info = smokes.judge('PASS x\n' * 52 + self.PIP + '\n', r, {}, None, None, skips)
        self.assertTrue(ok); self.assertEqual(info['skip_env'], [])                                 # green stays green

    def test_catalog_runs_carry_subset_of(self):
        cat = json.loads(smokes.CATALOG.read_text())
        ux3 = next(c for c in cat['cases'] if c['id'] == 'agentpane2-posted-ux3')
        self.assertEqual({r['subset_of'] for r in smokes.runs(ux3)}, {'agentpane2-posted'})

    def test_standing_file_loads_only_active_rulings(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual([a['target'] for a in smokes.standing_rulings(self.rulings(d))], ['chromium-agentpane2-posted'])
            self.assertEqual(smokes.standing_rulings(self.rulings(d, lifted='lead: fixed')), [])
            self.assertEqual(smokes.standing_rulings(Path(d) / 'none.json'), [])
            bad = Path(d) / 'bad.json'; bad.write_text(json.dumps(dict(rulings=[dict(target='x', regex='y')])))
            with self.assertRaises(SystemExit):
                smokes.standing_rulings(bad)      # no ruled/why: refused, never silently applied

    def test_repo_standing_file_is_valid(self):
        for a in smokes.standing_rulings():
            self.assertFalse(smokes.CRITICAL.search(a['regex'].replace('\\', '')), a)   # never a crash/hang line
            self.assertTrue(a['ruled'].startswith('lead'), a)
        ids = {x for c in json.loads(smokes.CATALOG.read_text())['cases'] for r in smokes.runs(c) for x in (r['id'], r['case'])}
        self.assertEqual([a['target'] for a in smokes.standing_rulings() if a['target'] not in ids], [])   # no typo'd target

    def test_plan_carries_standing_rulings(self):
        cat = dict(defaults=dict(overhead_seconds=0, idle_by_mode={}), signed=[], cases=[
            dict(id='agentpane2-posted', kind='agents', script='agentpane2', mode='posted', tier='core',
                 engines={'chromium': 9}, seconds={'chromium': 10}),
            dict(id='agentpane2-posted-ux3', kind='agents', script='agentpane2', mode='posted', tag='-ux3',
                 subset_of='agentpane2-posted', engines={'chromium': 3}, seconds={'chromium': 5})])
        sel = dict(changed=[], ignored=[], engine=[], broad=[], unmapped=[], new_scripts=[], tail_first=[],
                   picked=[dict(cat['cases'][0], reason=['core'])])
        orig = (smokes.select, smokes.git, smokes.CATALOG, smokes.STANDING)
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / 'cat.json'; f.write_text(json.dumps(cat)); out = Path(d) / 'plan.json'
            smokes.select, smokes.git, smokes.CATALOG, smokes.STANDING = (lambda *a: sel), (lambda *a: 'f' * 40), f, self.rulings(d)
            try:
                smokes.plan(SimpleNamespace(to='HEAD', base='b', extra=None, budget=0, json=str(out), allow=None))
            finally:
                smokes.select, smokes.git, smokes.CATALOG, smokes.STANDING = orig
            p = json.loads(out.read_text())
        self.assertEqual([(a['target'], a['standing']) for a in p['allow']], [('chromium-agentpane2-posted', 'lead 2026-11-27T05:34Z')])
        self.assertEqual(p['allow_unknown'], [])
        self.assertEqual([r['subset_of'] for r in p['tail']], ['agentpane2-posted'])

class Headline(unittest.TestCase):
    def test_reason(self):
        old = {'a-bg': dict(id='a-bg', script='a', mode='bg', engines={'chromium': 5})}
        same = dict(id='a-bg', script='a', mode='bg', engines={'chromium': 5}, paths=['S/x'])
        self.assertIsNone(smokes.headline_reason(same, set(), old))                       # unchanged check
        self.assertIsNone(smokes.headline_reason(same, set(), None))                      # no catalog at base
        self.assertIn('--extra', smokes.headline_reason(dict(same, extra=True), set(), old))
        self.assertEqual(smokes.headline_reason(same, {'a'}, old), 'new check')
        self.assertEqual(smokes.headline_reason(dict(same, engines={'chromium': 9}), set(), old), 'catalog entry changed')
        self.assertEqual(smokes.headline_reason(dict(same, id='a-real'), set(), old), 'new catalog entry')
        self.assertIsNone(smokes.headline_reason(dict(same, paths=['S/y']), set(), old))  # a path remap is no change

    def test_plan_raises_the_budget_for_headline_checks_only(self):
        cat = dict(defaults=dict(overhead_seconds=0, idle_by_mode={}), signed=[], cases=[
            dict(id='core-bg', kind='nf', script='core', mode='bg', tier='core', engines={'chromium': 1}, seconds={'chromium': 100}),
            dict(id='new-bg', kind='nf', script='new', mode='bg', engines={'chromium': 1}, seconds={'chromium': 500}),
            dict(id='old-bg', kind='nf', script='old', mode='bg', engines={'chromium': 1}, seconds={'chromium': 300}),
            dict(id='old2-bg', kind='nf', script='old2', mode='bg', engines={'chromium': 1}, seconds={'chromium': 300})])
        sel = dict(changed=['S/a'], ignored=[], engine=[], broad=[], unmapped=[], new_scripts=[], tail_first=[],
                   picked=[dict(cat['cases'][0], reason=['core']),
                           dict(cat['cases'][1], reason=['S/a'], score=1, headline='new check (--extra); own paths changed: a'),
                           dict(cat['cases'][2], reason=['S/a'], score=4), dict(cat['cases'][3], reason=['S/a'], score=3)])
        orig = (smokes.select, smokes.git, smokes.CATALOG)
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / 'cat.json'; f.write_text(json.dumps(cat)); out = Path(d) / 'plan.json'
            smokes.select, smokes.git, smokes.CATALOG = (lambda *a: sel), (lambda *a: 'f' * 40), f
            try:
                smokes.plan(SimpleNamespace(to='HEAD', base='b', extra=None, budget=450, json=str(out),
                                            allow=['old-bg=^FAIL x:2', 'nope=y']))
            finally:
                smokes.select, smokes.git, smokes.CATALOG = orig
            p = json.loads(out.read_text())
        gate = {r['case'] for r in p['gate']}
        self.assertEqual(gate, {'core-bg', 'new-bg', 'old-bg'})       # 100 + 300 within 450; the headline 500 on top
        self.assertIn('old2-bg', {r['case'] for r in p['tail']})
        self.assertEqual(p['budget_raised']['seconds'], 500)
        self.assertEqual([c['id'] for c in p['budget_raised']['checks']], ['new-bg'])
        self.assertEqual(p['allow'][0], dict(target='old-bg', regex='^FAIL x', max=2))
        self.assertEqual(p['allow_unknown'], ['nope'])


class Order(unittest.TestCase):
    def test_idle_hungry_after_hid_free_time(self):
        items = [run('fx', 'real', 20, idle=185), run('a', 'real', 30), run('b', 'bg', 100), run('c', 'bg', 100)]
        done, model = smokes.order(items, DEFAULTS)
        self.assertEqual(done[0]['case'], 'fx')          # idle is long at the start
        self.assertEqual(model['waits'], 0)
        items = [run('fx', 'real', 20, idle=185), run('fx2', 'real', 20, idle=185), run('b', 'bg', 100)]
        done, model = smokes.order(items, DEFAULTS)
        self.assertEqual([d['case'] for d in done], ['fx', 'b', 'fx2'])
        self.assertEqual(round(model['waits']), 85)       # 185 - 100 s of bg time

    def test_relaunch_pairs_keep_order(self):
        items = [run('rel', 'posted', 5, after='w'), run('w', 'posted', 5)]
        done, _ = smokes.order(items, DEFAULTS)
        self.assertEqual([d['case'] for d in done], ['w', 'rel'])


class Blockers(unittest.TestCase):
    def check(self, state):
        with tempfile.TemporaryDirectory() as d:
            if state is not None:
                (Path(d) / 'release-tail.json').write_text(json.dumps(state))
            return smokes.blockers(SimpleNamespace(status=d))

    def test_blockers(self):
        self.assertEqual(self.check(None), 0)
        self.assertEqual(self.check(dict(state='complete', reds=[], critical=[])), 0)
        self.assertEqual(self.check(dict(state='red', reds=['webkit-x'], critical=[])), 1)
        self.assertEqual(self.check(dict(state='red', reds=['webkit-x'], critical=[], ruled=['webkit-x'])), 0)
        self.assertEqual(self.check(dict(state='red', reds=['webkit-x'], critical=['webkit-x'], ruled=['webkit-x'])), 1)
        self.assertEqual(self.check(dict(state='yielded', reds=[], critical=[], results=[{}])), 0)
        self.assertEqual(self.check(dict(state='complete', reds=[], critical=[], skip_env=['chromium-pipcontrols-bg'])), 0)


class AppArgs(unittest.TestCase):
    def test_extra_args_reach_the_agents_command(self):
        with tempfile.NamedTemporaryFile('w', suffix='.txt', delete=False) as f:
            f.write('chromium paritycalprev real 92 400 -rules AIRC_RELEASE_SMOKE=1 args=--host-resolver-rules=MAP%20*.calprev.co.uk%20127.0.0.1\n')
            f.write('webkit paritycalprev real 92 400 - AIRC_RELEASE_SMOKE=1\n')
        cases = {c['id']: c for c in smokes.load_extra(f.name)}
        os.unlink(f.name)
        self.assertEqual(cases['paritycalprev-real-rules']['app_args'], ['--host-resolver-rules=MAP *.calprev.co.uk 127.0.0.1'])
        self.assertNotIn('app_args', cases['paritycalprev-real'])
        r = next(smokes.runs(cases['paritycalprev-real-rules']))
        _, cmd, _ = smokes.remote_command(r, 'w')
        self.assertTrue(cmd.endswith("chromium-paritycalprev-real-rules '--host-resolver-rules=MAP *.calprev.co.uk 127.0.0.1'"), cmd)
        _, cmd, _ = smokes.remote_command(next(smokes.runs(cases['paritycalprev-real'])), 'w')
        self.assertTrue(cmd.endswith('webkit-paritycalprev-real'), cmd)

    def test_args_need_an_agents_run_and_one_value_per_id(self):
        for text in ('chromium devtools bg 50 400 - - args=--x\n',
                     'chromium c real 9 400 - E=1 args=--x\nwebkit c real 9 400 - E=1\n'):
            with tempfile.NamedTemporaryFile('w', suffix='.txt', delete=False) as f:
                f.write(text)
            with self.assertRaises(SystemExit):
                smokes.load_extra(f.name)
            os.unlink(f.name)


class Catalog(unittest.TestCase):
    def test_catalog_shape(self):
        c = json.loads(smokes.CATALOG.read_text())
        ids = [x['id'] for x in c['cases']]
        self.assertEqual(len(ids), len(set(ids)))
        core = [x for x in c['cases'] if x.get('tier') == 'core']
        self.assertTrue(all(set(x['engines']) == {'chromium', 'webkit'} for x in core))
        for x in c['cases']:
            self.assertIn(x['kind'], ('nf', 'agents', 'signin', 'passkeyquit', 'group'))
            self.assertTrue(set(x['engines']) <= {'chromium', 'webkit'}, x['id'])
            if x.get('subset_of'):
                self.assertIn(x['subset_of'], ids)

    def test_debug_extension_files_map(self):
        debug = {'apps/browser/Sources/Airc/Debug/AgentMainCheck.swift': {'agentmain'}}
        self.assertEqual(smokes.debug_scripts('apps/browser/Sources/Airc/Debug/AgentMainBlank.swift', debug), {'agentmain'})
        self.assertEqual(smokes.debug_scripts('apps/browser/Sources/Airc/Debug/Other.swift', debug), set())


if __name__ == '__main__':
    unittest.main()
