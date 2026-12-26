# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""Tests for the release kit's renderer. Run: python3 -m unittest infra/release/run/test_kit.py"""
import json
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import kit  # noqa: E402

HEAD = subprocess.check_output(['git', '-C', str(HERE), 'rev-parse', 'HEAD'], text=True).strip()


def sample(out: Path) -> dict:
    k = dict(kit.DEFAULTS)
    k.update(agent='release900', prev_agent='release899', version='9.9.9', prev_version='9.9.8', prev_build='209901010000',
             prev_revision=HEAD, prev_cut=HEAD, engine_ready=HEAD, engine_mode='unchanged',
             engine_uuid='4C4C4445-0000-0000-0000-000000000000', prev_engine_uuid='4C4C4445-0000-0000-0000-000000000000',
             chromium='1.2.3.4', notes_basis=HEAD, driver_sha='0' * 64, dry_run=True,
             paths=kit.paths('release900', out, True))
    return k


class Render(unittest.TestCase):
    def test_every_template_renders_and_nothing_is_left(self):
        with tempfile.TemporaryDirectory() as d:
            out = Path(d) / 'release900'
            out.mkdir()
            (out / 'kit.json').write_text(json.dumps(sample(out)))
            self.assertEqual(kit.render(out), 0)
            man = json.loads((out / 'kit-manifest.json').read_text())
            self.assertGreater(len(man['files']), 100)
            for f in man['files']:
                t = (out / f).read_text()
                left = [m for m in kit.PLACEHOLDER.findall(t) if m not in kit.PROTOCOL_TOKENS]
                self.assertEqual(left, [], f)
                self.assertNotIn('release088', re.sub(r'(^|\s)#.*$', '', t, flags=re.M) if f.endswith(('.sh', '.py')) else '', f)
            self.assertTrue((out / 'kit/kitlib.py').is_file())
            self.assertTrue((out / 'kit/dry-priority.py').is_file())
            # Inputs are created once and never overwritten.
            (out / 'msg/social.txt').write_text('mine\n')
            kit.render(out)
            self.assertEqual((out / 'msg/social.txt').read_text(), 'mine\n')
            # A dry folder never names the real queue or status.
            chain = (out / 'release-chain.sh').read_text()
            self.assertIn(str(out / 'dry-queue.md'), chain)
            self.assertNotIn(str(kit.ARCFORK / 'briefs/queue.md'), chain)

    def test_release_hold_wiring(self):
        # kitfix3: the release hold starts at the freeze, is renewed by each step through the stage, ends with
        # run-stage.sh's unhold (after stage + distribution) or a STOP; no hand-made prio-guard, no rejoin.
        with tempfile.TemporaryDirectory() as d:
            out = Path(d) / 'release900'
            out.mkdir()
            (out / 'kit.json').write_text(json.dumps(sample(out)))
            self.assertEqual(kit.render(out), 0)
            prio = sample(out)['paths']['PRIO']
            hold, unhold = f'{prio} hold release900', f'{prio} unhold release900'
            for f in ('freeze.sh', 'build.sh', 'queue-build.sh', 'pipeline-gate.sh', 'pipeline-after-gate.sh',
                      'run-stage.sh', 'stage-after-gate.sh', 'distribution-after-stage.sh'):
                self.assertIn(hold if f != 'run-stage.sh' else '$T hold release900', (out / f).read_text(), f)
            rs = (out / 'run-stage.sh').read_text()
            self.assertRegex(rs, r"trap '[^']*\$T unhold release900")
            self.assertIn('stage + distribution done', rs.split('stage+distribution done', 1)[1])
            self.assertNotRegex(rs, r"trap '[^']*leave release900")
            for f in ('pipeline-gate.sh', 'pipeline-after-gate.sh'):
                self.assertRegex((out / f).read_text(), r"trap '[^']*" + re.escape(unhold), f)
            self.assertIn(unhold, (out / 'release-chain.sh').read_text())
            self.assertNotIn('join release900', (out / 'queue-build.sh').read_text())
            self.assertFalse((out / 'run/prio-guard.sh').exists())
            # The release hold must come after release-staging is written in freeze.sh
            fz = (out / 'freeze.sh').read_text()
            self.assertLess(fz.index('release-staging.release900.tmp $st/release-staging'), fz.index(hold))

    def test_unknown_placeholder_stops(self):
        with self.assertRaises(SystemExit):
            kit.render_text('x @@NOPE@@', {})
        self.assertEqual(kit.render_text('@@LOCKED@@ @@AGENT@@', {'AGENT': 'a'}), '@@LOCKED@@ a')

    def test_frozen_folder_is_not_re_rendered(self):
        with tempfile.TemporaryDirectory() as d:
            out = Path(d)
            (out / 'kit.json').write_text(json.dumps(sample(out)))
            (out / 'frozen.json').write_text('{}')
            with self.assertRaises(SystemExit):
                kit.render(out)


class Fill(unittest.TestCase):
    def test_fill_whole_words_everywhere_but_freeze_sh(self):
        with tempfile.TemporaryDirectory() as d:
            out = Path(d)
            (out / 'a.sh').write_text('x CUT_TBD CUT8_TBD BUILDREV_TBD xCUT_TBD\n')
            (out / 'freeze.sh').write_text('fill CUT_TBD=$cut\n')
            (out / 'kit-manifest.json').write_text(json.dumps({'files': ['a.sh', 'freeze.sh']}))
            kit.fill(out, ['CUT_TBD=c' * 1, 'CUT8_TBD=c8'])
            self.assertEqual((out / 'a.sh').read_text(), 'x c c8 BUILDREV_TBD xCUT_TBD\n')
            self.assertEqual((out / 'freeze.sh').read_text(), 'fill CUT_TBD=$cut\n')

    def test_fill_refuses_other_names(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / 'kit-manifest.json').write_text('{"files": []}')
            with self.assertRaises(SystemExit):
                kit.fill(Path(d), ['AGENT=x'])


class Previous(unittest.TestCase):
    def test_hand_ported_folder(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / 'release899'
            st = Path(d) / 'stage'
            p.mkdir(); st.mkdir()
            (st / 'release.json').write_text(json.dumps({'version': '9.9.8', 'build': '209901010000', 'revision': HEAD}))
            (p / 'stage.txt').write_text(str(st) + '\n')
            (p / 'release.env').write_text('export AIRC_RELEASE_VERSION=9.9.8\n')
            (p / 'HISTORY.md').write_text(f'2099-01-01T00:00:00Z prepared: dry freeze OK\n'
                                          f'2099-01-01T01:00:00Z freeze {HEAD[:8]}; build revision {HEAD[:8]}; engine {HEAD[:8]} official\n')
            (p / 'engine-uuid.txt').write_text('4C4C4445-0000-0000-0000-000000000000\n')
            (p / 'final-cleanup.sh').write_text('x --driver-sha ' + 'a' * 64 + ' y\n')
            (p / 'run-gate.py').write_text("['git','-C',str(root),'diff','--exit-code','a026d66f','HEAD']\nassert runner_sha=='" + 'b' * 64 + "'\n")
            v = kit.previous(p)
            self.assertEqual((v['version'], v['build'], v['revision'], v['cut'], v['engine_ready']),
                             ('9.9.8', '209901010000', HEAD, HEAD, HEAD))
            self.assertEqual(v['driver_sha'], 'a' * 64)
            self.assertEqual(v['fast_gate_runner_sha256'], 'b' * 64)
            self.assertEqual(v['gate_basis'], 'a026d66f')


class EngineModes(unittest.TestCase):
    def test_new_engine_renders_fill_placeholder(self):
        with tempfile.TemporaryDirectory() as d:
            k = sample(Path(d))
            k.update(engine_mode='new', engine_uuid='NEW_UUID_TBD')
            v = kit.values(k)
            self.assertEqual(v['ENGINE_UUID'], 'NEW_UUID_TBD')
            self.assertIn('NEW since 9.9.8', v['ENGINE_DESC'])

    def test_new_engine_fill_keeps_run_gate_fill_call(self):
        # release089: dev001's fill rewrote run-gate.py's own fill argument, so release001 failed in setup.
        with tempfile.TemporaryDirectory() as d:
            k = sample(Path(d))
            k.update(engine_mode='new', engine_uuid='NEW_UUID_TBD')
            out = Path(k['paths']['OUT']); out.mkdir(parents=True, exist_ok=True)
            (out / 'kit.json').write_text(json.dumps(k))
            self.assertEqual(kit.render(out), 0)
            uuid = '4C4C442E-5555-3144-A196-F2AE00DAE01C'
            for _ in range(2):  # dev001, then release001
                kit.fill(out, ['NEW_UUID_TBD=' + uuid])
                rg = (out / 'run-gate.py').read_text()
                self.assertIn("'NEW_UUID'+'_TBD='+uuid", rg)
                self.assertNotIn(uuid + "='", rg)
            self.assertIn(uuid, (out / 'stage-after-gate.sh').read_text())

    def test_new_engine_pipeline_runs_mic_first(self):
        with tempfile.TemporaryDirectory() as d:
            k = sample(Path(d))
            for mode, uuid in (('new', 'NEW_UUID_TBD'), ('unchanged', 'U' * 36)):
                k.update(engine_mode=mode, engine_uuid=uuid, expect_engine_uuid='E' * 36)
                v = kit.values(k)
                g = kit.render_text((kit.TEMPLATES / 'pipeline-gate.sh').read_text(), v)
                self.assertIn(f'if [[ {mode} == new ]]; then', g)
                self.assertIn('bash mic-first.sh', g)
                m = kit.render_text((kit.TEMPLATES / 'mic-first.sh').read_text(), v)
                self.assertIn("exp='" + 'E' * 36 + "'", m)
                self.assertNotIn('@@', m.replace('@@LOCKED@@', ''))


if __name__ == '__main__':
    unittest.main()


# --- kitfix4 -------------------------------------------------------------------------------------------------------

# release094's notes/lines.json with the brief's first title (its first freeze failed on it:
# AssertionError: ('Dragging the divider of a split view stays smooth', 'Resizing a split view stays smooth', 146)).
R094_LINE = {"lead": "Dragging the divider of a split view stays smooth",
             "rest": "About one step in four of a divider drag waited on macOS to re-send the window's title-bar regions.",
             "title": "Resizing a split view stays smooth",
             "detail": "Dragging the divider between the pages of a split view now keeps up with a 120 Hz display on both "
                       "engines, instead of stuttering every few frames.",
             "action": "none", "icon": "rectangle.split.2x1", "image": None}


def rendered(d):
    out = Path(d) / 'release900'
    out.mkdir()
    (out / 'kit.json').write_text(json.dumps(sample(out)))
    assert kit.render(out) == 0
    return out


def notes(out, lines, extras=None):
    (out / 'notes/lines.json').write_text(json.dumps({'intro': "keeps dragging a split view's divider smooth",
                                                      'subject': 'Resizing a split view stays smooth',
                                                      'lines': lines, 'extras': extras or {}}))


def check(out, *args):
    return subprocess.run([sys.executable, str(out / 'notes/write-notes.py'), '--check', *args], capture_output=True, text=True)


class WhatsNewPreflight(unittest.TestCase):
    def test_release094_title_fails_with_a_clear_message(self):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            notes(out, [R094_LINE])
            r = check(out)
            self.assertEqual(r.returncode, 1)
            self.assertIn("What's New title 'Resizing a split view stays smooth' is 34 characters, at most 26", r.stdout)
            notes(out, [dict(R094_LINE, title='Smooth split view resizing')])     # what release094 shipped
            r = check(out)
            self.assertEqual(r.returncode, 0, r.stdout)
            self.assertIn('notes/lines.json: OK', r.stdout)

    def test_every_rule_the_freeze_asserts(self):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            ok = dict(R094_LINE, title='Smooth split view resizing')
            cases = {
                'at most 7': [ok] * 8,
                'lead must not end with the full stop': [dict(ok, lead=ok['lead'] + '.')],
                'detail of': [dict(ok, detail='Too short.')],
                'characters, at most 120': [dict(ok, lead='x' * 121)],
                'still has TODO': [dict(ok, rest='TODO the rest')],
                'missing title': [{k: v for k, v in ok.items() if k != 'title'}],
                'not an SF Symbol name': [dict(ok, icon='Not A Symbol')],
            }
            for want, lines in cases.items():
                notes(out, lines)
                r = check(out)
                self.assertEqual(r.returncode, 1, want)
                self.assertIn(want.replace('at most 7', '1 to 7 allowed'), r.stdout, want)
            notes(out, [])
            self.assertIn('1 to 7 allowed', check(out).stdout)

    def test_extras_checked_alone_in_preflight_and_exactly_at_the_freeze(self):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            ok = dict(R094_LINE, title='Smooth split view resizing')
            notes(out, [ok] * 6, {'late': R094_LINE, 'good': ok})
            r = check(out)                                     # preflight: every extra on its own
            self.assertEqual(r.returncode, 1)
            self.assertIn('extras.late', r.stdout)
            self.assertEqual(check(out, '--exact').returncode, 0)            # freeze without extras: lines only
            self.assertEqual(check(out, '--exact', 'good').returncode, 0)    # 7 items
            r = check(out, '--exact', 'good', 'late')
            self.assertIn('8 What\'s New items', r.stdout)
            self.assertIn('unknown extra items', check(out, '--exact', 'nope').stdout)

    def test_writer_stops_on_the_same_rules_before_touching_the_notes(self):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            notes(out, [R094_LINE])
            r = subprocess.run([sys.executable, str(out / 'notes/write-notes.py')], capture_output=True, text=True)
            self.assertEqual(r.returncode, 1)
            self.assertIn("breaks the What's New rules", r.stderr)
            self.assertIn('34 characters, at most 26', r.stderr)

    def test_drop_removes_exactly_one_older_bullet(self):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            ok = dict(R094_LINE, title='Smooth split view resizing')
            spec = {'intro': 'x', 'subject': 'y', 'lines': [ok], 'extras': {}, 'drop': ['Known issue: slow.']}
            (out / 'notes/lines.json').write_text(json.dumps(spec))
            self.assertIn('"drop" must be a list', check(out).stdout)
            ns = {}
            src = (out / 'notes/write-notes.py').read_text().split("\nif __name__ == '__main__' and")[0]
            exec(compile(src, 'write-notes', 'exec'), ns)
            old = ('## Included from 0.1.90\n\n- **Quit.** Fixed.\n- **Known issue: slow tabs.** Slower\n'
                   '  than before.\n\n## Included from 0.1.89\n')
            self.assertEqual(ns['drop_bullets'](old, ['Known issue: slow tabs']),
                             '## Included from 0.1.90\n\n- **Quit.** Fixed.\n\n## Included from 0.1.89\n')
            with self.assertRaises(SystemExit):
                ns['drop_bullets'](old, ['Known issue: fast tabs'])

    def test_preflight_and_freeze_run_the_check(self):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            notes(out, [R094_LINE])
            r = subprocess.run([sys.executable, str(HERE / 'kit.py'), 'preflight', '--no-mac', '--out', str(out)],
                               capture_output=True, text=True)
            self.assertEqual(r.returncode, 1)
            self.assertIn("FAIL notes/lines.json follows the What's New rules (write-notes.py --check):", r.stdout)
            self.assertIn("'Resizing a split view stays smooth' is 34 characters, at most 26", r.stdout)
            notes(out, [dict(R094_LINE, title='Smooth split view resizing')])
            r = subprocess.run([sys.executable, str(HERE / 'kit.py'), 'preflight', '--no-mac', '--out', str(out)],
                               capture_output=True, text=True)
            self.assertIn("PASS notes/lines.json follows the What's New rules", r.stdout)
            fz = (out / 'freeze.sh').read_text()
            self.assertIn('notes/write-notes.py --check --exact "$@"', fz)
            # before the blockers poll and before make-notes.sh writes anything
            self.assertLess(fz.index('write-notes.py --check'), fz.index('smokes.py blockers'))
            self.assertLess(fz.index('write-notes.py --check'), fz.index('notes/make-notes.sh "$@"'))


class TailTimingLoadGate(unittest.TestCase):
    """kitfix4: release094's tail measured idlecpu at load 36.6; signed tail steps wait for load < 8."""

    def step(self, out, loads, env=None):
        bin_ = out / 'fakebin'; bin_.mkdir(exist_ok=True)
        (out / 'loads.txt').write_text('\n'.join(loads) + '\n')
        # fake ssh: each call prints the next load (the last one repeats)
        (bin_ / 'ssh').write_text('#!/bin/bash\nf=%s\nl=$(head -1 $f); [[ $(wc -l < $f) -gt 1 ]] && sed -i 1d $f\n'
                                  'echo "{ $l 9.0 9.0 }"\n' % (out / 'loads.txt'))
        (bin_ / 'ssh').chmod(0o755)
        import os
        e = dict(os.environ, PATH=f'{bin_}:{os.environ["PATH"]}', TAIL_LOAD_EVERY='0', **(env or {}))
        return subprocess.run(['bash', str(out / 'timing-step.sh'), 'tail', 'linkpaint', 'chromium'], env=e,
                              capture_output=True, text=True, timeout=60)

    def test_refused_timing_does_not_grade_or_consume_a_run(self):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            (out / 'stage.txt').write_text(str(out))
            (out / 'release.json').write_text('{"build": "test"}')
            (out / 'run-linkpaint.py').write_text("print('SESSION-REFUSED uncounted')\nraise SystemExit(75)\n")
            r = self.step(out, ['1.0'])
            self.assertEqual(r.returncode, 75, r.stderr)
            self.assertFalse((out / 'tail-linkpaint-chromium.exit').exists())
            self.assertNotIn('GUARD FAIL', (out / 'pipeline.log').read_text())
            self.assertEqual(len(list(out.glob('uncounted-*/linkpaint-chromium-driver.log'))), 1)

    def test_high_load_is_not_measured_not_red(self):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            r = self.step(out, ['36.6'], {'TAIL_LOAD_WAIT': '0'})
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual((out / 'tail-linkpaint-chromium.exit').read_text().strip(), '0')
            self.assertIn('not measured (load): 1-min load 36.6 >= 8', (out / 'tail-linkpaint-chromium.not-measured').read_text())
            self.assertIn('tail linkpaint chromium rc 0: not measured (load)', (out / 'pipeline.log').read_text())

    def test_waits_then_runs_when_the_load_drops(self):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            r = self.step(out, ['36.6', '12.0', '7.4'], {'TAIL_LOAD_WAIT': '30'})
            log = (out / 'pipeline.log').read_text()
            self.assertIn('tail linkpaint chromium: load gate 1-min 7.4 < 8', log)
            self.assertNotIn('not measured', log)
            # it went on to the measurement (no staged build in this folder, so the step fails there)
            self.assertIn('[load 7.4 at start', log)

    def test_waits_while_another_release_stages(self):
        """release098: 0.1.86 froze while 0.1.85's tail timings waited; every runner refused on release-staging."""
        import threading, time
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            st = out / 'dry-status'; st.mkdir(exist_ok=True)
            (st / 'release-staging').write_text('release901 9.0.1 cut 0123abcd\n')
            threading.Timer(1.5, lambda: (st / 'release-staging').unlink()).start()
            t = time.time()
            self.step(out, ['7.4'], {'TAIL_LOAD_WAIT': '30', 'TAIL_STAGING_EVERY': '0.2'})
            log = (out / 'pipeline.log').read_text()
            self.assertGreaterEqual(time.time() - t, 1.4)
            self.assertIn("tail linkpaint chromium: waits for another release's staging (release901", log)
            self.assertLess(log.index('waits for another'), log.index('load gate 1-min 7.4 < 8'))

    def test_own_staging_does_not_wait(self):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            st = out / 'dry-status'; st.mkdir(exist_ok=True)
            (st / 'release-staging').write_text('release900 9.0.0 cut 0123abcd\n')
            self.step(out, ['7.4'], {'TAIL_LOAD_WAIT': '30', 'TAIL_STAGING_EVERY': '0.2'})
            self.assertNotIn('waits for another', (out / 'pipeline.log').read_text())

    def test_prelive_steps_are_not_gated(self):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            self.assertIn('if [[ $tier == tail ]]; then', (out / 'timing-step.sh').read_text())


class LinkpaintArmOrder(unittest.TestCase):
    """release102: run-linkpaint.py alternates which arm linkpaint.py times first (ABBA over two runs)."""
    def arm_order(self):
        import ast, time as _time
        src = (HERE / 'templates' / 'run-linkpaint.py').read_text()
        fn = next(n for n in ast.parse(src).body if isinstance(n, ast.FunctionDef) and n.name == 'arm_order')
        ns = {'time': _time}
        exec(compile(ast.Module(body=[fn], type_ignores=[]), 'run-linkpaint.py', 'exec'), ns)
        return ns['arm_order']

    def test_alternates_and_survives_moved_attempt_files(self):
        f = self.arm_order()
        with tempfile.TemporaryDirectory() as d:
            c = Path(d) / 'linkpaint-chromium.order'
            got = [f(c, '9.9.9', '9.9.8') for _ in range(4)]
            self.assertEqual([g[0] for g in got], ['new-first', 'old-first', 'new-first', 'old-first'])
            self.assertEqual(got[1][1], ['9.9.8', '9.9.9'])
            self.assertEqual(len(c.read_text().splitlines()), 4)

    def test_forced_order_is_counted(self):
        f = self.arm_order()
        with tempfile.TemporaryDirectory() as d:
            c = Path(d) / 'o'
            self.assertEqual(f(c, 'n', 'o', 'old-first'), ('old-first', ['o', 'n']))
            self.assertEqual(f(c, 'n', 'o')[0], 'old-first')   # run 2 of the alternation
            with self.assertRaises(AssertionError):
                f(c, 'n', 'o', 'sideways')


class EngineCommand(unittest.TestCase):
    """release102: `kit.py engine` replaces release101's hand-written finalize-engine.sh."""
    def setup_kit(self, d):
        k = sample(Path(d))
        out = Path(k['paths']['OUT']); out.mkdir(parents=True, exist_ok=True)
        st = Path(k['paths']['STATUS']); st.mkdir(parents=True, exist_ok=True)
        (st / 'buildmac-engine-ready').write_text(HEAD + ' test\n')
        (out / 'kit.json').write_text(json.dumps(k))
        return out

    def run_engine(self, out, *extra):
        from types import SimpleNamespace
        a = SimpleNamespace(out=str(out), ready=None, chromium=None, uuid='4c4c44bc-5555-3144-a154-3ddcda0831c1')
        for kv in extra:
            setattr(a, *kv)
        return kit.engine(a)

    def test_switches_to_new_engine_and_renders(self):
        with tempfile.TemporaryDirectory() as d:
            out = self.setup_kit(d)
            chromium = kit.git('show', f'{HEAD}:CHROMIUM_VERSION').strip()
            self.assertEqual(self.run_engine(out, ('chromium', chromium)), 0)
            k = json.loads((out / 'kit.json').read_text())
            self.assertEqual((k['engine_mode'], k['engine_uuid'], k['expect_engine_uuid'], k['chromium'], k['engine_ready']),
                             ('new', 'NEW_UUID_TBD', '4C4C44BC-5555-3144-A154-3DDCDA0831C1', chromium, HEAD))
            self.assertIn("exp='4C4C44BC-5555-3144-A154-3DDCDA0831C1'", (out / 'mic-first.sh').read_text())

    def test_refuses_wrong_chromium_old_uuid_and_frozen(self):
        with tempfile.TemporaryDirectory() as d:
            out = self.setup_kit(d)
            with self.assertRaises(SystemExit):
                self.run_engine(out, ('chromium', '0.0.0.0'))
            with self.assertRaises(SystemExit):
                self.run_engine(out, ('uuid', '4C4C4445-0000-0000-0000-000000000000'))   # the previous engine
            with self.assertRaises(SystemExit):
                self.run_engine(out, ('uuid', 'not-a-uuid'))
            (out / 'frozen.json').write_text('{}')
            with self.assertRaises(SystemExit):
                self.run_engine(out)
            self.assertEqual(json.loads((out / 'kit.json').read_text())['engine_mode'], 'unchanged')


class MarkerGreps(unittest.TestCase):
    """release102: the after-gate unit took its own "no release001 GO, stop" line for a GO; the chain's STOP text quotes
    'ui checks done'. Marker checks match whole timestamped lines only."""
    def pattern(self, name, marker):
        import re as _re
        src = (HERE / 'templates' / name).read_text()
        m = _re.search(r"grep -qE '(\^[^']*" + _re.escape(marker) + r"\$)'", src)
        self.assertIsNotNone(m, f'{name}: no anchored check for {marker!r}')
        return m.group(1)

    def test_stop_lines_are_not_markers(self):
        stops = ("2026-12-09T20:59:36Z after-gate: no release001 GO, stop\n"
                 "2026-12-09T20:59:40Z chain: STOP: after-gate ended without 'ui checks done' (gate, stage or signed checks red)\n"
                 "2026-12-09T20:59:41Z chain stopped before post-live done\n")
        for name, marker in (('pipeline-after-gate.sh', 'release001 GO'), ('release-chain.sh', 'ui checks done'),
                             ('tail-unit.sh', 'post-live done')):
            pat = self.pattern(name, marker)
            with tempfile.TemporaryDirectory() as d:
                log = Path(d) / 'pipeline.log'
                log.write_text(stops)
                self.assertEqual(subprocess.run(['grep', '-qE', pat, str(log)]).returncode, 1, (name, 'stop line matched'))
                log.write_text(stops + f'2026-12-09T21:30:00Z {marker}\n')
                self.assertEqual(subprocess.run(['grep', '-qE', pat, str(log)]).returncode, 0, (name, 'marker missed'))


class EngineVariant(unittest.TestCase):
    """kitvariant: kit.json engine_variant official (default) | release (out/AircRelease, non-official, only via
    `kit.py engine --variant release`), carried into every script that names the engine, and never silent."""
    UUID = '4C4C44BC-5555-3144-A154-3DDCDA0831C1'
    VARIANT_FILES = ('build.sh', 'mic-first.sh', 'guard-remote.sh', 'identity-site.sh', 'distribution.py', 'release.env',
                     'final-cleanup.sh', 'freeze.sh')

    def setup_kit(self, d, **kw):
        k = sample(Path(d))
        k.update(kw)
        out = Path(k['paths']['OUT']); out.mkdir(parents=True, exist_ok=True)
        st = Path(k['paths']['STATUS']); st.mkdir(parents=True, exist_ok=True)
        (st / 'buildmac-engine-ready').write_text(HEAD + ' test\n')
        (out / 'kit.json').write_text(json.dumps(k))
        return out

    def engine(self, out, variant=None):
        from types import SimpleNamespace
        return kit.engine(SimpleNamespace(out=str(out), ready=None, chromium=None, uuid=self.UUID, variant=variant))

    def rendered(self, out):
        return {f: (out / f).read_text() for f in json.loads((out / 'kit-manifest.json').read_text())['files']}

    def assert_variant(self, out, var):
        ev = kit.ENGINE_VARIANTS[var]
        other = kit.ENGINE_VARIANTS['release' if var == 'official' else 'official']['out']
        files = self.rendered(out)
        self.assertEqual(json.loads((out / 'kit-manifest.json').read_text())['engine_variant'], var)
        # No rendered script links or asserts the other variant's engine output.
        for f, t in files.items():
            self.assertNotIn(f'out/{other}', t, f)
        b = files['build.sh']
        self.assertIn(f'export CHROMIUM_OUT="$HOME/arcfork/chromium/src/out/{ev["out"]}"', b)
        self.assertIn(f'export AIRC_ENGINE_OUT={var}\n', b)
        self.assertIn(f'[[ $eb == {ev["build"]} ]]', b)
        self.assertNotIn('== official ]]' if var == 'release' else '== release ]]', b)
        self.assertIn(f'test build: engine variant {var} (out/{ev["out"]}', b)
        self.assertIn(f"Info.plist) == {ev['build']} ]] ||", files['mic-first.sh'])
        self.assertIn(f'engine variant {var}):', files['mic-first.sh'])
        self.assertIn(f'CHROMIUM_OUT=$HOME/arcfork/chromium/src/out/{ev["out"]} bash', files['guard-remote.sh'])
        self.assertIn(f'Channel: stable. Engine: {ev["record"]}."', files['identity-site.sh'])
        dist = files['distribution.py']
        self.assertIn(f"variant='{var}'", dist)
        self.assertIn(f"'Engine: {ev['record']}.' in notes", dist)
        self.assertIn(f"{ev['fw_bytes'][0]} < size < {ev['fw_bytes'][1]}", dist)
        self.assertIn(f"r.split()[-1]=='{ev['build']}'", dist)
        compile(dist, 'distribution.py', 'exec')
        self.assertIn(f'export AIRC_ENGINE_OUT={var}\n', files['release.env'])
        self.assertIn(f'--engine-out {ev["out"]}', files['final-cleanup.sh'])
        self.assertIn(f'engine variant {var};', files['freeze.sh'])
        self.assertIn(ev['desc'], files['freeze.sh'])
        self.assertIn(f'Engine: {ev["record"]}', files['release-chain.sh'])
        # Every rendered shell script still parses.
        for f, t in files.items():
            if f.endswith('.sh'):
                r = subprocess.run(['bash', '-n', str(out / f)], capture_output=True, text=True)
                self.assertEqual(r.returncode, 0, (f, r.stderr))
        return files

    def test_default_is_official(self):
        self.assertEqual(kit.DEFAULTS['engine_variant'], 'official')
        with tempfile.TemporaryDirectory() as d:
            k = sample(Path(d)); k.pop('engine_variant')    # a kit.json written before kitvariant
            out = Path(k['paths']['OUT']); out.mkdir(parents=True, exist_ok=True)
            (out / 'kit.json').write_text(json.dumps(k))
            self.assertEqual(kit.render(out), 0)
            files = self.assert_variant(out, 'official')
            self.assertIn("if variant=='official': assert 'NON-OFFICIAL' not in pl", files['distribution.py'])
            self.assertNotIn('!!! ENGINE VARIANT', kit.values(k)['ENGINE_DESC'])
            self.assertIn('official PGO + ThinLTO', kit.values(k)['ENGINE_DESC'])

    def test_release_variant_via_engine_command(self):
        with tempfile.TemporaryDirectory() as d:
            out = self.setup_kit(d)
            self.assertEqual(self.engine(out, 'release'), 0)
            k = json.loads((out / 'kit.json').read_text())
            self.assertEqual((k['engine_variant'], k['engine_mode'], k['expect_engine_uuid']), ('release', 'new', self.UUID))
            files = self.assert_variant(out, 'release')
            self.assertIn(f"assert '{kit.PACKAGE_NON_OFFICIAL}' in pl and 'out/AircRelease' in pl", files['distribution.py'])
            self.assertIn('!!! ENGINE VARIANT release: freezing on the NON-OFFICIAL out/AircRelease', files['freeze.sh'])
            self.assertIn('NON-OFFICIAL out/AircRelease (AIRC_ENGINE_OUT=release)', kit.values(k)['ENGINE_DESC'])
            # Recorded: HISTORY.md line and REPORT.md section with the loud banner.
            hist = (out / 'HISTORY.md').read_text()
            self.assertRegex(hist, r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ engine variant release \(out/AircRelease, '
                                   r'AircEngineBuild=release, notes "Engine: release \(non-official, AIRC_ENGINE_OUT=release\)\."\); '
                                   r'engine [0-9a-f]{8} UUID 4C4C44BC; was official \(kit\.py engine\)$')
            rep = (out / 'REPORT.md').read_text()
            self.assertIn('## Engine variant: release', rep)
            self.assertIn('!!! ENGINE VARIANT release', rep)
            # The freeze line's anchor is unchanged (kitlib freeze-time still reads it).
            import kitlib
            line = f'2099-01-01T01:00:00Z freeze {HEAD[:8]}; build revision {HEAD[:8]}; engine {HEAD[:8]} new; ' \
                   f'{kit.values(k)["ENGINE_DESC"]}; engine variant release; extras: none; release-staging written\n'
            self.assertEqual(kitlib.freeze_time(hist + line).year, 2099)

    def test_record_matches_manifest_py(self):
        # The notes record identity-site.sh appends must equal what scripts/release/manifest.py writes into notes.md
        # from the app's AircEngineBuild, or the cmp with the staged notes fails.
        src = (kit.REPO / 'scripts/release/manifest.py').read_text()
        for var, ev in kit.ENGINE_VARIANTS.items():
            self.assertIn(f"'{ev['build']}': '{ev['record']}'", src, var)

    def test_engine_keeps_or_switches_back_the_variant(self):
        with tempfile.TemporaryDirectory() as d:
            out = self.setup_kit(d, engine_variant='release')
            self.assertEqual(self.engine(out), 0)            # no --variant: keep kit.json's
            self.assertEqual(json.loads((out / 'kit.json').read_text())['engine_variant'], 'release')
            self.assertEqual(self.engine(out, 'official'), 0)
            self.assertEqual(json.loads((out / 'kit.json').read_text())['engine_variant'], 'official')
            self.assert_variant(out, 'official')
            self.assertIn('engine variant official (out/AircOfficial', (out / 'HISTORY.md').read_text())
            self.assertIn('; was release (kit.py engine)', (out / 'HISTORY.md').read_text())

    def test_bad_variant_refused(self):
        with tempfile.TemporaryDirectory() as d:
            out = self.setup_kit(d, engine_variant='aircrelease')
            with self.assertRaises(SystemExit):
                kit.render(out)
            out2 = self.setup_kit(Path(d) / 'b')
            with self.assertRaises(SystemExit):
                self.engine(out2, 'debug')
            self.assertEqual(json.loads((out2 / 'kit.json').read_text())['engine_variant'], 'official')

    def preflight_out(self, out):
        import contextlib, io
        from types import SimpleNamespace
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = kit.preflight(SimpleNamespace(out=str(out), no_mac=True, strict=False))
        return rc, buf.getvalue()

    def test_preflight_is_loud_and_checks_the_render(self):
        with tempfile.TemporaryDirectory() as d:
            out = self.setup_kit(d)
            self.assertEqual(kit.render(out), 0)
            _, o = self.preflight_out(out)
            self.assertNotIn('!!! ENGINE VARIANT', o)
            self.assertIn('PASS rendered for engine variant official = kit.json engine_variant official', o)
            self.assertIn('PASS build.sh links out/AircOfficial and asserts AircEngineBuild=official', o)
            self.assertRegex(o, r'preflight: (OK|FAIL) .*engine variant official \(out/AircOfficial\)\n')
            self.assertEqual(self.engine(out, 'release'), 0)
            _, o = self.preflight_out(out)
            self.assertTrue(o.startswith('!!! ENGINE VARIANT release: this release ships the NON-OFFICIAL out/AircRelease'), o[:200])
            self.assertIn('PASS build.sh links out/AircRelease and asserts AircEngineBuild=release', o)
            self.assertIn('PASS HISTORY.md and REPORT.md record engine variant release', o)
            self.assertRegex(o, r'engine variant release \(out/AircRelease\) NON-OFFICIAL\n')
            # kit.json hand-edited without a re-render, or a lost record: FAIL.
            k = json.loads((out / 'kit.json').read_text()); k['engine_variant'] = 'official'
            (out / 'kit.json').write_text(json.dumps(k))
            rc, o = self.preflight_out(out)
            self.assertEqual(rc, 1)
            self.assertIn('FAIL rendered for engine variant release = kit.json engine_variant official', o)
            self.assertIn('FAIL build.sh links out/AircOfficial', o)
            k['engine_variant'] = 'release'; (out / 'kit.json').write_text(json.dumps(k))
            (out / 'REPORT.md').unlink()
            rc, o = self.preflight_out(out)
            self.assertEqual(rc, 1)
            self.assertIn('FAIL HISTORY.md and REPORT.md record engine variant release', o)

    def test_previous_kit_variant_is_carried(self):
        with tempfile.TemporaryDirectory() as d:
            p, st = Path(d) / 'release899', Path(d) / 'stage'
            p.mkdir(); st.mkdir()
            prev = sample(p); prev.update(version='9.9.8', engine_variant='release')
            (p / 'kit.json').write_text(json.dumps(prev))
            (p / 'engine-uuid.txt').write_text('4C4C4445-0000-0000-0000-000000000000\n')
            (st / 'release.json').write_text(json.dumps({'version': '9.9.8', 'build': '209901010000', 'revision': HEAD}))
            (p / 'stage.txt').write_text(str(st) + '\n')
            self.assertEqual(kit.previous(p)['engine_variant'], 'release')
