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

    def test_input_occlusion_requires_scoped_complete_evidence(self):
        cases = json.loads(smokes.CATALOG.read_text())['cases']
        rows = [r for c in cases if c['id'] in smokes.OCCLUSION_CASES for r in smokes.runs(c)]
        self.assertEqual(len(rows), 6)
        for r in rows:
            tag = f"{r['script']} {r['engine']}"
            proof = (f'FAIL-ENV input-occluded {tag} bundle=org.example.Cover layer=0 '
                     'bounds=-620,20,600,480 window=58 point=-200,80 active=false key=false target=press\n')
            end = f'input-occluded end {tag} skipped=1\n'
            before = 'PASS item\n' * (r['want'] - 1)
            for extra in ('', 'PASS optional\n'):
                ok, critical, _, left, _, info = smokes.judge(before + extra + proof + end, r, {})
                self.assertFalse(ok or critical or left)
                self.assertEqual(info['skip_env'], [proof.strip()])
                self.assertEqual(info['want_effective'], r['want'])
            for bad in [before + proof, end + before + proof, before + proof * 2 + end,
                        before + proof.replace('layer=0 ', '') + end, before + proof.replace(tag, 'unrelated') + end,
                        before + proof.replace('point=-200,80', 'point=10,80') + end,
                        before + proof + end.replace('skipped=1', 'skipped=99'),
                        proof + end, before[10:] + proof + end, before + proof + end + 'FAIL-ENV another error\n',
                        before + proof + end + 'FAIL check failed\n', before + proof + end + 'ENGINE-FAIL hung\n']:
                with self.subTest(case=tag, suffix=bad[-140:]):
                    ok, _, _, left, _, info = smokes.judge(bad, r, {})
                    self.assertFalse(ok or info['skip_env'])
                    self.assertTrue(left)
            self.assertFalse(smokes.judge(before + proof + end, dict(r, case='unrelated'), {})[-1]['skip_env'])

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

    def test_repo_exit_time_ruling_covers_cmd_t_fullscreen(self):
        """Lead 2026-12-06T22:44Z (release096's ASK): the ⌘T case of the exit-time family. The 0.1.83 tail's
        webkit-cbfocus-tfg-C reruns: ⌘T 1719 ms with the 4 exit-time lines and the first-key line, end load 14.09."""
        import re
        rules = smokes.load_rules(smokes.standing_rulings())['cbfocus-tfg-C']
        cmdt = [x for x in rules if '⌘T' in x[0]]
        self.assertEqual([(m, l) for _, m, l in cmdt], [(1, 8.0)])
        rx = cmdt[0][0]
        line = 'FAIL cbfocus (WebKit, fix) fullscreen: ⌘T left element full screen within 1500 ms (exits ["1719"] ms)'
        self.assertTrue(re.search(rx, line))
        self.assertTrue(re.search(rx, line.replace('WebKit', 'Chromium')))
        self.assertFalse(re.search(rx, 'FAIL cbfocus (WebKit, fix) fullscreen: ⌘T left element full screen within 1500 ms (exits ["never"] ms)'))
        self.assertFalse(re.search(rx, 'FAIL cbfocus (WebKit, fix) fullscreen: ⌘T left element full screen within 1500 ms (never)'))
        self.assertFalse(re.search(rx, 'FAIL cbfocus (WebKit, fix) fullscreen: ⌘T opened the Command Bar (exits ["1719"] ms)'))
        r = dict(case='cbfocus-tfg-C', id='webkit-cbfocus-tfg-C', engine='webkit', want=21, allow_env=None)
        exits = [f'FAIL cbfocus (WebKit, fix) {c}: left element full screen within 1500 ms ({ms} ms)'
                 for c, ms in (('fsesc', 2528), ('fsbutton', 2647), ('fstab', 2436), ('fsrace', 2245))]
        key = 'FAIL cbfocus (WebKit, fix) fullscreen: the field holds exactly “k i”, the first key included (typed “”, field “”)'
        text = 'PASS x\n' * 16 + '\n'.join([key, line] + exits) + '\n'
        at = smokes.load_rules(smokes.standing_rulings())
        allow = {'webkit-cbfocus-tfg-C': [(a['regex'], a['max']) for a in smokes.standing_rulings()
                                           if a['target'] == 'webkit-cbfocus-tfg-C' and a.get('load_min') is None]}
        self.assertTrue(smokes.judge(text, r, allow, 14.09, at)[0])
        # lead 2026-12-08T16:52Z: WebKit's measured exit lines are standing at any load (release-only allows since
        # 0.1.86 made standing), so WebKit is green on a quiet machine too; Chromium's stays load-gated (red).
        self.assertTrue(smokes.judge(text, r, allow, 7.5, at)[0])                     # WebKit, quiet machine
        rc = dict(r, id='chromium-cbfocus-tfg-C', engine='chromium')
        ctext = text.replace('WebKit', 'Chromium')
        self.assertFalse(smokes.judge(ctext, rc, {}, 7.5, at)[0])                      # Chromium, quiet machine: red
        two = text + line.replace('1719', '1800') + '\n'
        self.assertFalse(smokes.judge(two, dict(r, want=22), allow, 14.09, at)[0])     # max 1 ⌘T line

    def test_repo_split_divider_tick_never_excused(self):
        """splitframes 2026-12-05: the 2026-12-05T08:30Z load excuse for the split divider-tick p95 is withdrawn. The
        cause was app-side (a WindowServer fence on every tick's commit, both engines), fixed with a ~15x smaller p95
        (Chromium ABBA 6+6: 0.88 vs 13.69 ms), so the tick line is red at any load, with or without the pace line,
        whose own older load ruling stays."""
        rules = smokes.load_rules(smokes.standing_rulings())['chromium-events-fg']
        self.assertFalse([x for x in rules if 'divider tick' in x[0]])
        at = smokes.load_rules(smokes.standing_rulings())
        r = dict(case='events-fg', id='chromium-events-fg', engine='chromium', want=200, allow_env=None)
        line = 'FAIL split (resize): each divider tick fits a 120 Hz frame (p95 8.992 ms of 8.3)'
        pace = "FAIL split (resize): the drag kept the display's pace: 16 of 77 frames longer than 1.5 intervals at 120 Hz"
        for load in (3.6, 9.81, 23.53):                                              # 0.1.78 tail, rerun, littleflow
            self.assertFalse(smokes.judge('PASS x\n' * 199 + line + '\n', r, {}, load, at)[0])
            self.assertFalse(smokes.judge('PASS x\n' * 198 + line + '\n' + pace + '\n', r, {}, load, at)[0])
        ok, _, _, left, allowed, _ = smokes.judge('PASS x\n' * 199 + pace + '\n', r, {}, 9.81, at)
        self.assertTrue(ok); self.assertEqual(allowed, [pace]); self.assertEqual(left, [])  # the pace ruling alone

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


class TailRecordAndReruns(unittest.TestCase):
    """kitfix5: a rerun of a previous tail never turns blockers OK by resetting release-tail.json."""
    RED = dict(release='0.1.82', rev='r', work='release094', started='2026-12-06T08:00:00Z', ended='2026-12-06T11:00:00Z',
               state='red', reds=['chromium-gesturefeel-bg', 'profile-group'], critical=[], results=[{}] * 177)

    def blockers(self, d):
        import io, contextlib
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = smokes.blockers(SimpleNamespace(status=d))
        return rc, buf.getvalue()

    def write(self, d, state):
        (Path(d) / 'release-tail.json').write_text(json.dumps(state))

    def test_running_zero_done_fails_closed(self):
        with tempfile.TemporaryDirectory() as d:
            self.write(d, dict(release='0.1.83', state='running', reds=[], critical=[], results=[]))
            rc, out = self.blockers(d)
            self.assertEqual(rc, 1)
            self.assertTrue(out.startswith('BLOCKED: 0.1.83 tail running, 0 done'), out)
            self.write(d, dict(release='0.1.83', state='running', reds=[], critical=[], results=[{}]))
            self.assertEqual(self.blockers(d)[0], 0)

    def test_release095_reset_is_judged_by_the_record(self):
        with tempfile.TemporaryDirectory() as d:
            self.write(d, self.RED)
            self.assertEqual(self.blockers(d)[0], 1)          # blockers keeps the ended tail as its record
            self.assertTrue((Path(d) / 'release-tails/0.1.82.json').is_file())
            # an older smokes.py's `run --tier tail` with a filtered plan resets the file …
            self.write(d, dict(release='0.1.82', work='release094', started='2026-12-06T12:36:00Z', state='running',
                               reds=[], critical=[], results=[]))
            rc, out = self.blockers(d)
            self.assertEqual(rc, 1, out)
            self.assertIn("tail red: ['chromium-gesturefeel-bg', 'profile-group']", out)
            self.assertIn('rewritten', out)
            # … and stays BLOCKED once it has green results (they are not reruns added to the record)
            self.write(d, dict(release='0.1.82', work='release094', started='2026-12-06T12:36:00Z', state='complete',
                               reds=[], critical=[], results=[{}] * 15))
            self.assertEqual(self.blockers(d)[0], 1)
            # a ruling written into the live file still counts (union with the record)
            self.write(d, dict(release='0.1.82', started='2026-12-06T12:36:00Z', state='complete', reds=[], critical=[],
                               results=[{}], ruled=['chromium-gesturefeel-bg', 'profile-group']))
            self.assertEqual(self.blockers(d)[0], 0)

    def test_rerun_green_on_the_same_build_clears_a_red(self):
        s = dict(self.RED, reruns=[dict(id='chromium-gesturefeel-bg', verdict='FAIL', work='release094'),
                                   dict(id='profile-group', verdict='PASS', work='release094')])
        def at(state):
            with tempfile.TemporaryDirectory() as d:
                self.write(d, state)
                return self.blockers(d)
        rc, out = at(s)
        self.assertEqual(rc, 1); self.assertIn("['chromium-gesturefeel-bg']", out)
        if True:
            g = dict(id='chromium-gesturefeel-bg', verdict='PASS', work='release094')
            rc, out = at(dict(s, reruns=s['reruns'] + [g]))
            self.assertEqual(rc, 0, out); self.assertIn('rerun green on work/release094', out)
            # another build's green, or a later red, doesn't clear it
            self.assertEqual(at(dict(s, reruns=s['reruns'] + [dict(g, work='release095')]))[0], 1)
            self.assertEqual(at(dict(s, reruns=s['reruns'] + [g, dict(g, verdict='FAIL')]))[0], 1)
            # crash/hang-class never clears by a rerun
            self.assertEqual(at(dict(s, critical=['x'], reruns=[dict(g, id=i) for i in s['reds']]))[0], 1)

    def test_tail_run_refuses_to_reset_an_ended_tail_of_the_same_release(self):
        with tempfile.TemporaryDirectory() as d:
            self.write(d, self.RED)
            plan = Path(d) / 'plan.json'; plan.write_text(json.dumps(dict(rev='r', tail=[], gate=[])))
            old = smokes.STATUS
            smokes.STATUS = Path(d)
            try:
                import io, contextlib
                with contextlib.redirect_stderr(io.StringIO()):
                    rc = smokes.run(SimpleNamespace(plan=str(plan), tier='tail', out=str(Path(d) / 'o'), work='release094',
                                                    release='0.1.82', allow=None, groups=None, during_staging=False, load_wait=0))
            finally:
                smokes.STATUS = old
            self.assertEqual(rc, 2)
            self.assertEqual(json.loads((Path(d) / 'release-tail.json').read_text())['state'], 'red')

    def test_rerun_adds_to_the_record_only(self):
        with tempfile.TemporaryDirectory() as d:
            self.write(d, self.RED)
            plan = Path(d) / 'plan.json'
            plan.write_text(json.dumps(dict(rev='r', gate=[], tail=[dict(id='profile-group', case='profile-group'),
                                                                     dict(id='chromium-x', case='x')])))
            seen = {}
            def fake_run(a):
                seen['rows'] = [r['id'] for r in json.loads(Path(a.plan).read_text())['tail']]
                seen['rerun_of'] = a.rerun_of
                (Path(a.out) / 'rerun-smokes.json').write_text(json.dumps(dict(
                    results=[dict(id='profile-group', verdict='PASS', at='t')], critical=[])))
                return 0
            old = smokes.run
            smokes.run = fake_run
            try:
                import io, contextlib
                args = dict(plan=str(plan), ids=['profile-group'], work='release094', out=str(Path(d) / 'rr'),
                            release='0.1.82', allow=None, groups=None, load_wait=0, during_staging=False, status=d)
                with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                    self.assertEqual(smokes.rerun(SimpleNamespace(**dict(args, work='release095'))), 2)   # other build
                    self.assertEqual(smokes.rerun(SimpleNamespace(**dict(args, ids=['nope']))), 2)
                    self.assertEqual(smokes.rerun(SimpleNamespace(**args)), 0)
            finally:
                smokes.run = old
            self.assertEqual(seen, dict(rows=['profile-group'], rerun_of=self.RED['started']))
            live = json.loads((Path(d) / 'release-tail.json').read_text())
            rec = json.loads((Path(d) / 'release-tails/0.1.82.json').read_text())
            for s in (live, rec):
                self.assertEqual(s['state'], 'red'); self.assertEqual(s['started'], self.RED['started'])
                self.assertEqual([(x['id'], x['verdict'], x['work']) for x in s['reruns']], [('profile-group', 'PASS', 'release094')])
            rc, out = self.blockers(d)
            self.assertEqual(rc, 1); self.assertIn("['chromium-gesturefeel-bg']", out)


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


class TimingLoad(unittest.TestCase):
    """kitfix4: tail timing rows start only at 1-min load < 8 (release094's tail ran idlecpu-front at load 36.6)."""

    def gate(self, loads, wait_s):
        seq, clock, slept = list(loads), [0.0], []
        def read():
            return seq.pop(0) if len(seq) > 1 else seq[0]
        def sleep(s):
            slept.append(s); clock[0] += s
        return smokes.load_gate(read, wait_s, sleep=sleep, clock=lambda: clock[0]), slept

    def test_load_gate_waits_and_rechecks(self):
        (ok, load, waited), slept = self.gate([36.6, 12.5, 7.0], 1800)
        self.assertEqual((ok, load, waited), (True, 7.0, 120)); self.assertEqual(slept, [60, 60])
        (ok, load, waited), _ = self.gate([36.6], 1800)
        self.assertEqual((ok, load), (False, 36.6)); self.assertGreaterEqual(waited, 1800)
        (ok, load, waited), _ = self.gate([None], 120)                # ssh failed: never counts as quiet
        self.assertFalse(ok)
        (ok, load, waited), _ = self.gate([8.0], 0)                    # 8 is not below 8
        self.assertFalse(ok)
        (ok, load, waited), slept = self.gate([3.2], 1800)
        self.assertEqual((ok, waited, slept), (True, 0, []))

    def test_parse_load(self):
        self.assertEqual(smokes.parse_load('36.60\n'), 36.6)
        self.assertIsNone(smokes.parse_load(''))
        self.assertIsNone(smokes.parse_load('ssh: connect to host buildmac port 22: Operation timed out'))

    def test_runner_loads_start_and_end(self):
        # release094 gate, chromium-events-tfg-split runner.txt
        text = 'load-at-start { 12.52 9.03 8.98 }\nload-at-end { 9.41 8.58 8.81 }\n'
        self.assertEqual(smokes.runner_loads(text), (12.52, 9.41))
        self.assertEqual(smokes.runner_loads('load-at-start { 3.0 1 1 }\n'), (3.0, None))
        self.assertEqual(smokes.runner_loads(''), (None, None))

    def test_only_tail_timing_rows_are_gated_and_deferred_once(self):
        idle = dict(id='chromium-idlecpu-front', tier='timing')
        func = dict(id='chromium-events-fg', tier='core')
        self.assertEqual(smokes.timing_gate_action(idle, 'tail', True, set()), 'run')
        self.assertEqual(smokes.timing_gate_action(idle, 'tail', False, set()), 'defer')
        self.assertEqual(smokes.timing_gate_action(idle, 'tail', False, {'chromium-idlecpu-front'}), 'not-measured')
        self.assertEqual(smokes.timing_gate_action(func, 'tail', False, set()), 'run')
        self.assertEqual(smokes.timing_gate_action(idle, 'gate', False, set()), 'run')

    def test_catalog_timing_rows_reach_the_tail_with_their_tier(self):
        cat = json.loads(smokes.CATALOG.read_text())
        ids = {c['id'] for c in cat['cases'] if c.get('tier') == 'timing'}
        self.assertIn('idlecpu-front', ids)
        self.assertIn('cbperf-perf', ids)

    def test_not_measured_is_not_a_blocker(self):
        s = dict(state='complete', reds=[], critical=[], not_measured=['chromium-idlecpu-front'])
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / 'release-tail.json').write_text(json.dumps(s))
            import io, contextlib
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = smokes.blockers(SimpleNamespace(status=d))
        self.assertEqual(rc, 0)
        self.assertIn('not measured (load, not reds)', buf.getvalue())


    def test_tail_run_records_not_measured_at_load(self):
        """End to end with ssh stubbed: a tail with idlecpu-front at load 36.6 (release094) waits, defers it to the
        end, waits again and records NOT-MEASURED (load); the tail is complete, not red, and the row never launched."""
        from unittest import mock
        calls = []
        def fake_run(cmd, *a, **k):
            calls.append(cmd if isinstance(cmd, str) else ' '.join(map(str, cmd)))
            out = '36.6\n' if 'mac-helper.sh load' in calls[-1] else 'SESSION-READY initial' if '--recover' in calls[-1] else ''
            return SimpleNamespace(returncode=0, stdout=out, stderr='')
        row = dict(id='chromium-idlecpu-front', case='idlecpu-front', engine='chromium', script='idlecpu', mode='front',
                   tag='', tier='timing', kind='nf', want=11, idle=None, seconds=524, limit=800, nf_env=[])
        with tempfile.TemporaryDirectory() as d:
            plan = Path(d) / 'plan.json'
            plan.write_text(json.dumps(dict(rev='0' * 40, gate=[], tail=[row], allow=[])))
            args = SimpleNamespace(plan=str(plan), tier='tail', out=str(Path(d) / 'out'), work='release900', release='9.9.9',
                                   allow=None, groups=None, during_staging=False, load_wait=0)
            with mock.patch.object(smokes, 'STATUS', Path(d)), mock.patch.object(smokes.subprocess, 'run', fake_run), \
                    mock.patch.object(smokes, 'standing_rulings', lambda: []), mock.patch.object(smokes, 'env_skips', lambda: []), \
                    mock.patch.object(smokes, 'run_timing', return_value=(75, (False, 36.6, 0))) as timing:
                rc = smokes.run(args)
                self.assertEqual(timing.call_count, 2)
            s = json.loads((Path(d) / 'release-tail.json').read_text())
            log = (Path(d) / 'out/smokes.log').read_text()
        self.assertEqual(rc, 0)
        self.assertEqual((s['state'], s['reds'], s['not_measured']), ('complete', [], ['chromium-idlecpu-front']))
        self.assertEqual(s['results'][0]['verdict'], 'NOT-MEASURED')
        self.assertIn('not measured (load): 1-min load 36.6 not below 8', s['results'][0]['reason'])
        self.assertIn('deferred to the end of the tail', log)
        self.assertFalse([c for c in calls if 'bash infra/release/smokes/nf-check.sh' in c])          # never launched at load 36.6

    def test_run_has_a_load_wait_option(self):
        src = Path(smokes.__file__).read_text()
        self.assertIn("'--load-wait', type=int, default=1800", src)


class SplitPaceRuling(unittest.TestCase):
    """Lead 2026-12-06T06:00Z: the pace-line ruling (load >= 8) covers events-tfg-split, both engines."""
    PACE = "FAIL split (resize): the drag kept the display's pace: 4 of 77 frames longer than 1.5 intervals at 120 Hz"
    RUNNER = 'load-at-start { 12.52 9.03 8.98 }\nload-at-end { 9.41 8.58 8.81 }\n'

    def test_release094_gate_red_is_excused_at_its_load(self):
        # release094 gate: chromium-events-tfg-split PASS 36 (want 37), the only FAIL the pace line, load 12.52/9.41
        at = smokes.load_rules(smokes.standing_rulings())
        r = dict(case='events-tfg-split', id='chromium-events-tfg-split', engine='chromium', want=37, allow_env=None)
        text = 'PASS x\n' * 36 + self.PACE + '\n'
        load = smokes.runner_load(self.RUNNER)
        ok, critical, npass, left, allowed, info = smokes.judge(text, r, {}, load, at)
        self.assertTrue(ok); self.assertFalse(critical); self.assertEqual(allowed, [self.PACE])
        self.assertEqual(info['want_effective'], 36)
        self.assertFalse(smokes.judge(text, r, {}, 5.0, at)[0])                    # quiet Mac: still red
        self.assertFalse(smokes.judge(text, r, {}, None, at)[0])                   # no load recorded: red
        tick = 'FAIL split (resize): each divider tick fits a 120 Hz frame (p95 8.992 ms of 8.3)'
        self.assertFalse(smokes.judge('PASS x\n' * 35 + self.PACE + '\n' + tick + '\n', r, {}, load, at)[0])
        # WebKit prints the same line (release094 gate: "1 of 78" PASS): same ruling
        w = dict(r, id='webkit-events-tfg-split', engine='webkit', want=35)
        self.assertTrue(smokes.judge('PASS x\n' * 34 + self.PACE + '\n', w, {}, load, at)[0])

    def test_ruling_is_active_and_timing_only(self):
        for target in ('chromium-events-tfg-split', 'webkit-events-tfg-split'):
            rules = smokes.load_rules(smokes.standing_rulings())[target]
            self.assertEqual([(m, l) for _, m, l in rules], [(1, 8.0)])
            rx = rules[0][0]
            self.assertRegex(self.PACE, rx)
            self.assertNotRegex("FAIL split (resize): the drag kept the display's pace: never", rx)


if __name__ == '__main__':
    unittest.main()
