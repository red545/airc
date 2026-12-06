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
