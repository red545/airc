# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""release104's (0.1.91) kit fixes (kitfix4), no Mac needed:
1. init never inherits a fast-gate basis whose cut-only exemption was reverted on main; preflight checks the pins
   against the tooling worktree run-gate.py diffs;
2. `kit.py engine --variant X --uuid <previous UUID>` ships the unchanged engine on another variant;
3. headline-runs.txt: scripted checks (above all the Chromium engine test gate) as the after-gate hook "headlines".
Run: python3 -m unittest infra/release/run/test_release104_kit.py"""
import contextlib
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import kit  # noqa: E402
import kitlib  # noqa: E402
from test_kit import HEAD, sample  # noqa: E402


def sh(cwd, *args):
    return subprocess.check_output(['git', '-C', str(cwd), *args], text=True).strip()


def gate_repo(d: Path) -> dict:
    """A small repo with the fast-gate files: A (standing), B (a cut-only exemption), C (B reverted)."""
    r = d / 'tree'
    r.mkdir()
    sh(r, 'init', '-q')
    sh(r, 'config', 'user.email', 'kit@example.invalid'); sh(r, 'config', 'user.name', 'kit test')
    for rel in (*kit.GATE_PATHS, 'infra/release/prepare-fast-gate.py'):
        (r / rel).parent.mkdir(parents=True, exist_ok=True)
        (r / rel).write_text(f'# {rel}\n')
    (r / 'infra/release/fast-gate.json').write_text('{"cases": ["pipreturn-rapid"]}\n')
    sh(r, 'add', '-A'); sh(r, 'commit', '-qm', 'A')
    a = sh(r, 'rev-parse', 'HEAD')
    (r / 'infra/release/fast-gate.json').write_text('{"cases": [], "exempt": ["pipreturn-rapid"]}\n')
    sh(r, 'commit', '-qam', 'B exemption')
    b = sh(r, 'rev-parse', 'HEAD')
    sh(r, 'revert', '--no-edit', 'HEAD')
    c = sh(r, 'rev-parse', 'HEAD')
    pins = {k: kit.pin_sha(rel, 'HEAD', r) for k, rel in kit.GATE_PINS.items()}
    return dict(repo=r, A=a, B=b, C=c, **pins)


def quiet(fn, *a, **kw):
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        rc = fn(*a, **kw)
    return rc, buf.getvalue()


class GatePaths(unittest.TestCase):
    def test_kit_list_is_run_gate_list(self):
        t = (HERE / 'templates/run-gate.py').read_text()
        listed = re.search(r'^gate_paths=\[(.*)\]$', t, re.M).group(1)
        self.assertEqual(tuple(re.findall(r"'([^']+)'", listed)), kit.GATE_PATHS)


class StandingGatePins(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.g = gate_repo(Path(self.tmp.name))
        defaults = dict(kit.DEFAULTS, gate_basis=self.g['A'], **{k: self.g[k] for k in kit.GATE_PINS})
        self.p = mock.patch.dict(kit.DEFAULTS, defaults)
        self.p.start()

    def tearDown(self):
        self.p.stop(); self.tmp.cleanup()

    def pins(self, prev, ref='HEAD'):
        return kit.standing_gate_pins(prev, ref, self.g['repo'])

    def test_reverted_exemption_basis_is_not_inherited(self):
        # release104: the previous kit's basis was 0.1.90's exemption (here B); main reverted it (C).
        pins, notes = self.pins(dict(gate_basis=self.g['B'], **{k: self.g[k] for k in kit.GATE_PINS}))
        self.assertEqual(pins['gate_basis'], self.g['A'])
        self.assertEqual(len(notes), 1, notes)
        self.assertIn('no longer matches the gate files', notes[0])
        self.assertIn('using the standing basis ' + self.g['A'][:8], notes[0])

    def test_matching_previous_basis_is_kept(self):
        # e.g. a later standing basis the lead approved (C has A's gate files; the previous kit named C).
        pins, notes = self.pins(dict(gate_basis=self.g['C']))
        self.assertEqual((pins['gate_basis'], notes), (self.g['C'], []))

    def test_gate_files_changed_on_main_is_loud(self):
        # main itself at the exemption (B): neither the previous kit's nor the standing basis matches.
        pins, notes = self.pins(dict(gate_basis=self.g['A']), ref=self.g['B'])
        self.assertEqual(pins['gate_basis'], self.g['A'])
        self.assertTrue(any(n.startswith('GATE FILES CHANGED') and 'run-gate.py will refuse' in n for n in notes), notes)

    def test_stale_sha_pin_is_replaced_by_the_standing_one(self):
        pins, notes = self.pins(dict(gate_basis=self.g['A'], prepare_fast_gate_sha256='f' * 64))
        self.assertEqual(pins['prepare_fast_gate_sha256'], self.g['prepare_fast_gate_sha256'])
        self.assertTrue(any(n.startswith('prepare_fast_gate_sha256: previous kit') for n in notes), notes)

    def test_release105_would_drop_release104s_exemption_basis(self):
        # The real history: release104's kit.json ended with gate_basis ff55acd9 (0.1.91's exemption tooling HEAD) and
        # release103's with 0f4a06e7 (0.1.90's); main aedbec6d reverted both. Both must give way to a026d66f.
        self.p.stop()
        try:
            for c in ('ff55acd9', '0f4a06e7', 'aedbec6d', 'a026d66f'):
                if subprocess.run(['git', '-C', str(kit.REPO), 'cat-file', '-e', c + '^{commit}']).returncode:
                    self.skipTest(f'{c} not in this clone')
            for prev in ('ff55acd9', '0f4a06e7'):
                pins, notes = kit.standing_gate_pins(dict(gate_basis=prev), 'aedbec6d')
                self.assertEqual(pins['gate_basis'], 'a026d66f', (prev, notes))
            self.assertEqual(kit.standing_gate_pins(dict(gate_basis='a026d66f'), 'aedbec6d'), (
                {'gate_basis': 'a026d66f', 'prepare_fast_gate_sha256': kit.DEFAULTS['prepare_fast_gate_sha256'],
                 'fast_gate_runner_sha256': kit.DEFAULTS['fast_gate_runner_sha256']}, []))
        finally:
            self.p.start()


class PreflightGatePins(unittest.TestCase):
    def test_preflight_fails_on_a_reverted_basis_with_the_fix(self):
        with tempfile.TemporaryDirectory() as d:
            g = gate_repo(Path(d))
            out = Path(d) / 'release900'
            k = sample(out)
            k.update(gate_basis=g['B'], **{x: g[x] for x in kit.GATE_PINS})
            k['paths']['TREE'] = str(g['repo'])
            out.mkdir()
            (out / 'kit.json').write_text(json.dumps(k))
            self.assertEqual(quiet(kit.render, out)[0], 0)
            with mock.patch.dict(kit.DEFAULTS, gate_basis=g['A']):
                rc, o = quiet(kit.preflight, SimpleNamespace(out=str(out), no_mac=True, strict=False))
                self.assertEqual(rc, 1)
                self.assertRegex(o, r'FAIL fast-gate files .* = kit\.json gate_basis ' + g['B'][:8]
                                 + r' .*the standing basis ' + g['A'] + ' matches')
                self.assertIn(f'PASS infra/release/prepare-fast-gate.py sha256 {g["prepare_fast_gate_sha256"][:12]}', o)
                k['gate_basis'] = g['A']; (out / 'kit.json').write_text(json.dumps(k))
                _, o = quiet(kit.preflight, SimpleNamespace(out=str(out), no_mac=True, strict=False))
                self.assertRegex(o, r'PASS fast-gate files .* = kit\.json gate_basis ' + g['A'][:8])
                # An uncommitted gate-file edit in the tooling worktree is what run-gate.py would see too.
                (g['repo'] / 'infra/release/fast-gate.py').write_text('# edited\n')
                rc, o = quiet(kit.preflight, SimpleNamespace(out=str(out), no_mac=True, strict=False))
                self.assertIn('FAIL fast-gate files', o)
                self.assertIn('FAIL infra/release/fast-gate.py sha256', o)


class InitGatePins(unittest.TestCase):
    """init end to end on a fake arcfork (previous kit with 0.1.90's reverted basis), dry run."""
    def test_init_takes_the_standing_basis(self):
        if subprocess.run(['git', '-C', str(kit.REPO), 'cat-file', '-e', '0f4a06e7^{commit}']).returncode:
            self.skipTest('0f4a06e7 not in this clone')
        with tempfile.TemporaryDirectory() as d:
            arc = Path(d)
            prev = arc / 'artifacts/release899'; st = arc / 'stage'
            prev.mkdir(parents=True); st.mkdir(); (arc / 'status').mkdir()
            pk = sample(prev); pk.update(version='9.9.8', gate_basis='0f4a06e764f40c1f539c66916e12ef26bb0272e1')
            (prev / 'kit.json').write_text(json.dumps(pk))
            (prev / 'engine-uuid.txt').write_text(pk['engine_uuid'] + '\n')
            (st / 'release.json').write_text(json.dumps({'version': '9.9.8', 'build': '209901010000', 'revision': HEAD}))
            (prev / 'stage.txt').write_text(str(st) + '\n')
            (arc / 'status/buildmac-engine-ready').write_text(HEAD + ' test\n')
            a = SimpleNamespace(agent='release900', version='9.9.9', prev_agent='release899', notes_basis=HEAD,
                                driver_sha=None, out=str(arc / 'artifacts/release900'), tree=None, notes_tree=None,
                                dry_run=True, force=False)
            with mock.patch.object(kit, 'ARCFORK', arc):
                rc, o = quiet(kit.init, a)
            self.assertEqual(rc, 0)
            k = json.loads((arc / 'artifacts/release900/kit.json').read_text())
            main_ok = kit.gate_basis_ok('a026d66f', 'origin/main')
            if main_ok:
                self.assertEqual(k['gate_basis'], 'a026d66f')
                self.assertIn('NOTE gate_basis: 0f4a06e7 (previous kit) no longer matches', o)
                self.assertIn("'diff','--exit-code','a026d66f','HEAD'", (arc / 'artifacts/release900/run-gate.py').read_text())
            else:   # main is inside another exemption window: init must say so loudly
                self.assertIn('WARNING GATE FILES CHANGED', o)


class UnchangedEngineVariant(unittest.TestCase):
    """0.1.90 -> 0.1.91: the same out/AircRelease engine (same UUID) again, variant release."""
    UUID = '4C4C4445-0000-0000-0000-000000000000'   # sample()'s previous engine

    def setup_kit(self, d, **kw):
        k = sample(Path(d)); k.update(kw)
        out = Path(k['paths']['OUT']); out.mkdir(parents=True, exist_ok=True)
        st = Path(k['paths']['STATUS']); st.mkdir(parents=True, exist_ok=True)
        (st / 'buildmac-engine-ready').write_text(HEAD + ' test\n')
        (out / 'kit.json').write_text(json.dumps(k))
        return out

    def engine(self, out, variant=None, uuid=UUID):
        return quiet(kit.engine, SimpleNamespace(out=str(out), ready=None, chromium=None, uuid=uuid, variant=variant))

    def test_same_uuid_with_variant_release(self):
        with tempfile.TemporaryDirectory() as d:
            out = self.setup_kit(d)
            rc, o = self.engine(out, 'release', self.UUID.lower())
            self.assertEqual(rc, 0)
            self.assertIn('UNCHANGED since 9.9.8 (UUID 4C4C4445), Chromium', o)
            k = json.loads((out / 'kit.json').read_text())
            self.assertEqual((k['engine_mode'], k['engine_uuid'], k['expect_engine_uuid'], k['engine_variant'], k['engine_ready']),
                             ('unchanged', self.UUID, self.UUID, 'release', HEAD))
            rg = (out / 'run-gate.py').read_text()
            self.assertIn(f"if 'unchanged'=='unchanged': assert uuid=='{self.UUID}'", rg)
            self.assertIn('export CHROMIUM_OUT="$HOME/arcfork/chromium/src/out/AircRelease"', (out / 'build.sh').read_text())
            self.assertIn(' engine variant release ', (out / 'HISTORY.md').read_text())
            self.assertIn('## Engine variant: release', (out / 'REPORT.md').read_text())
            rc, o = quiet(kit.preflight, SimpleNamespace(out=str(out), no_mac=True, strict=False))
            self.assertIn('PASS rendered for engine variant release = kit.json engine_variant release', o)
            self.assertIn('PASS HISTORY.md and REPORT.md record engine variant release', o)

    def test_same_uuid_without_variant_is_refused(self):
        with tempfile.TemporaryDirectory() as d:
            out = self.setup_kit(d)
            with self.assertRaises(SystemExit) as e:
                self.engine(out)
            self.assertIn('pass --variant', str(e.exception))
            self.assertEqual(json.loads((out / 'kit.json').read_text())['engine_variant'], 'official')

    def test_same_uuid_after_the_engine_moved_is_refused(self):
        with tempfile.TemporaryDirectory() as d:
            out = self.setup_kit(d, engine_mode='new', engine_uuid='NEW_UUID_TBD')
            with self.assertRaises(SystemExit) as e:
                self.engine(out, 'release')
            self.assertIn('engine_mode is new', str(e.exception))

    def test_same_uuid_with_changed_engine_sources_is_refused(self):
        # kit.json engine_ready older than the marker, with engine sources changed in between.
        base = subprocess.check_output(['git', '-C', str(kit.REPO), 'log', '-1', '--format=%H', HEAD + '~1', '--', *kit.ENGINE_SOURCES],
                                       text=True).strip()
        if not base:
            self.skipTest('no engine-source change in this history')
        with tempfile.TemporaryDirectory() as d:
            out = self.setup_kit(d, engine_ready=base + '~1')
            with self.assertRaises(SystemExit) as e:
                self.engine(out, 'release')
            self.assertIn('an unchanged UUID cannot carry new engine sources', str(e.exception))

    def test_new_uuid_still_works(self):
        with tempfile.TemporaryDirectory() as d:
            out = self.setup_kit(d)
            rc, _ = self.engine(out, 'release', '4C4C44BC-5555-3144-A154-3DDCDA0831C1')
            self.assertEqual(rc, 0)
            self.assertEqual(json.loads((out / 'kit.json').read_text())['engine_mode'], 'new')


RELEASE104_ROWS = """# release104's translate.sh, as rows
translate webkit r1 24
translate chromium r1 24 testgate=contextMenu
translate webkit fg1 5 fg
translate chromium fg1 5 fg
quotecopy chromium fg1 19 fg   # Copy Quote Link
quotecopy webkit fg1 19 fg
"""


class HeadlineRuns(unittest.TestCase):
    def test_release104_rows_parse(self):
        rows = kitlib.headline_runs(RELEASE104_ROWS)
        self.assertEqual([r['name'] for r in rows], ['translate-webkit-r1', 'translate-chromium-r1', 'translate-webkit-fg1',
                                                     'translate-chromium-fg1', 'quotecopy-chromium-fg1', 'quotecopy-webkit-fg1'])
        self.assertEqual(kitlib.headline_remote_args(rows[1]), ['translate', 'chromium', 'r1', '600', '-', 'contextMenu'])
        self.assertEqual(kitlib.headline_remote_args(rows[4]), ['quotecopy', 'chromium', 'fg1', '600', 'fg', '-'])
        r = kitlib.headline_runs('pipmeet chromium r2 12 fg nokeys limit=900 args=--airc-trace=pip,--airc-test-url=http://127.0.0.1:8/')[0]
        self.assertEqual(kitlib.headline_remote_args(r),
                         ['pipmeet', 'chromium', 'r2', '900', 'fg,nokeys', '-', '--airc-trace=pip', '--airc-test-url=http://127.0.0.1:8/'])

    def test_bad_rows(self):
        for row, msg in (('translate webkit r1 24 testgate=contextMenu', 'Chromium engine test gate'),
                         ('translate safari r1 24', 'engine must be'),
                         ('translate chromium r1 0', 'want must be'),
                         ('translate chromium r1', 'need <script>'),
                         ('translate chromium r1 4 posted', 'unknown option'),
                         ('translate chromium r1 4 nokeys', 'nokeys only with fg'),
                         ('translate chromium r1 4 args=--x;rm', 'args must look like'),
                         ('translate chromium r1 4 testgate=contextMenu args=--ephemeral', 'drop them from args='),
                         ('a chromium r1 4\na chromium r1 5', 'twice'),
                         ('translate chromium r1 4 limit=5', 'unknown option')):
            with self.assertRaises(kitlib.KitError) as e:
                kitlib.headline_runs(row)
            self.assertIn(msg, str(e.exception), row)

    def test_verdict(self):
        r = kitlib.headline_runs('translate chromium r1 3')[0]
        self.assertTrue(kitlib.headline_verdict(r, 0, 'PASS a\nPASS b\nPASS c\n')[0])
        self.assertFalse(kitlib.headline_verdict(r, 0, 'PASS a\nPASS b\n')[0])
        self.assertFalse(kitlib.headline_verdict(r, 0, 'PASS a\nPASS b\nPASS c\nPASS d\n')[0])
        self.assertFalse(kitlib.headline_verdict(r, 0, 'PASS a\nPASS b\nPASS c\nFAIL-ENV x\n')[0])
        self.assertFalse(kitlib.headline_verdict(r, 1, 'PASS a\nPASS b\nPASS c\n')[0])
        ok, why = kitlib.headline_verdict(r, 0, None)
        self.assertFalse(ok); self.assertIn('no log.txt', why)

    def test_cli_count(self):
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / 'headline-runs.txt'
            run = lambda: subprocess.run([sys.executable, str(HERE / 'kitlib.py'), 'headline-runs', str(f), '--count'],
                                         capture_output=True, text=True)
            self.assertEqual(run().stdout.strip(), '0')            # no file
            f.write_text((HERE / 'templates/inputs/headline-runs.txt').read_text())
            self.assertEqual(run().stdout.strip(), '0')            # the template is comments only
            f.write_text(RELEASE104_ROWS)
            self.assertEqual(run().stdout.strip(), '6')
            f.write_text('translate webkit r1 24 testgate=x\n')
            r = run(); self.assertEqual(r.returncode, 2); self.assertIn('Chromium engine test gate', r.stderr)


def rendered(d: str) -> Path:
    out = Path(d) / 'release900'
    out.mkdir()
    (out / 'kit.json').write_text(json.dumps(sample(out)))
    assert quiet(kit.render, out)[0] == 0
    return out


class HeadlineHook(unittest.TestCase):
    """The rendered after-gate hook on a dry folder with ssh/scp/rsync stubbed: the commands it sends to buildmac, the
    evidence it pulls back and its verdicts; after-gate-hooks.sh and the chain's exit list."""
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.out = rendered(self.tmp.name)
        (self.out / 'pipeline.log').write_text('')
        self.bin = Path(self.tmp.name) / 'bin'; self.bin.mkdir()
        self.calls = Path(self.tmp.name) / 'calls.txt'
        (self.bin / 'ssh').write_text(f'#!/bin/bash\necho "ssh $*" >> {self.calls}\nexit 0\n')
        (self.bin / 'scp').write_text(f'#!/bin/bash\necho "scp $*" >> {self.calls}\nexit 0\n')
        # rsync: the out/ folder of a run gets log.txt with the PASS count in passes.json (missing = no log)
        (self.bin / 'rsync').write_text(f'''#!/usr/bin/env python3
import json, sys, pathlib
args = [a for a in sys.argv[1:] if not a.startswith('-')]
src, dst = args[-2], args[-1]
passes = json.loads(pathlib.Path({str(Path(self.tmp.name) / 'passes.json')!r}).read_text())
for name, n in passes.items():
    if src.rstrip('/').endswith('/runs/r028-' + name + '/out'):
        pathlib.Path(dst).mkdir(parents=True, exist_ok=True)
        (pathlib.Path(dst) / 'log.txt').write_text('PASS x\\n' * n)
''')
        for f in self.bin.iterdir():
            f.chmod(0o755)
        self.env = dict(os.environ, PATH=f'{self.bin}:{os.environ["PATH"]}')

    def tearDown(self):
        self.tmp.cleanup()

    def passes(self, d):
        (Path(self.tmp.name) / 'passes.json').write_text(json.dumps(d))

    def hooks(self, *args):
        return subprocess.run(['bash', str(self.out / 'after-gate-hooks.sh'), *args], capture_output=True, text=True, env=self.env)

    def test_template_input_means_no_hook(self):
        self.assertTrue((self.out / 'headline-runs.txt').is_file())
        self.assertEqual(self.hooks().returncode, 0)
        self.assertFalse((self.out / 'hook-headlines.exit').exists())
        self.assertFalse(self.calls.exists())

    def test_release104_rows_run_on_the_test_gate_and_pass(self):
        (self.out / 'headline-runs.txt').write_text(RELEASE104_ROWS)
        self.passes({'translate-webkit-r1': 24, 'translate-chromium-r1': 24, 'translate-webkit-fg1': 5,
                     'translate-chromium-fg1': 5, 'quotecopy-chromium-fg1': 19, 'quotecopy-webkit-fg1': 19})
        r = self.hooks()
        self.assertEqual(r.returncode, 0, (r.stdout, r.stderr, (self.out / 'pipeline.log').read_text()))
        self.assertEqual((self.out / 'hook-headlines.exit').read_text().strip(), '0')
        log = (self.out / 'hook-headlines.log').read_text()
        self.assertIn('translate-chromium-r1: rc 0 PASS 24/24 FAIL 0 -> PASS', log)
        self.assertIn('hook headlines rc 0: headline hook: PASS (6 runs, 0 red)', (self.out / 'pipeline.log').read_text())
        calls = self.calls.read_text()
        for f in ('agents-run-script.sh', 'headline-remote.sh', 'incident-watch.py'):
            self.assertIn(f'{self.out}/{f} buildmac:arcfork/work/release900/{f}', calls)
        self.assertIn('ssh buildmac cd ~/arcfork/work/release900 && rm -rf build/alert-watch-hl-translate-chromium-r1 && '
                      'caffeinate -d -i python3 incident-watch.py build/alert-watch-hl-translate-chromium-r1 '
                      'bash headline-remote.sh translate chromium r1 600 - contextMenu\n', calls)
        self.assertIn('bash headline-remote.sh quotecopy webkit fg1 600 fg -\n', calls)
        self.assertTrue((self.out / 'headline-smoke/quotecopy-webkit-fg1/out/log.txt').is_file())

    def test_a_short_count_is_red_and_resume_reruns_only_it(self):
        (self.out / 'headline-runs.txt').write_text('translate chromium r1 24 testgate=contextMenu\ntranslate webkit r1 24\n')
        self.passes({'translate-chromium-r1': 23, 'translate-webkit-r1': 24})
        r = self.hooks()
        self.assertEqual(r.returncode, 1)
        self.assertEqual((self.out / 'hook-headlines.exit').read_text().strip(), '1')
        self.assertIn('translate-chromium-r1: rc 0 PASS 23/24 FAIL 0 -> FAIL', (self.out / 'hook-headlines.log').read_text())
        self.assertIn('hook headlines RED: stop', (self.out / 'pipeline.log').read_text())
        self.passes({'translate-chromium-r1': 24, 'translate-webkit-r1': 24})
        self.assertEqual(self.hooks('--resume').returncode, 0)
        self.assertEqual((self.out / 'hook-headlines.exit').read_text().strip(), '0')

    def test_bad_rows_stop_before_any_launch(self):
        (self.out / 'headline-runs.txt').write_text('translate webkit r1 24 testgate=contextMenu\n')
        r = self.hooks()
        self.assertEqual(r.returncode, 1)
        self.assertIn('hook headlines RED: headline-runs.txt: kitlib headline-runs: headline-runs.txt line 1',
                      (self.out / 'pipeline.log').read_text())
        self.assertEqual((self.out / 'hook-headlines.exit').read_text().strip(), '2')
        self.assertFalse(self.calls.exists())

    def test_user_hooks_still_run_after_the_headlines(self):
        (self.out / 'headline-runs.txt').write_text('translate webkit r1 2\n')
        self.passes({'translate-webkit-r1': 2})
        (self.out / 'hooks/after-gate').mkdir(parents=True, exist_ok=True)
        (self.out / 'hooks/after-gate/verdict.sh').write_text('echo verdict ok\n')
        self.assertEqual(self.hooks().returncode, 0)
        log = (self.out / 'pipeline.log').read_text()
        self.assertLess(log.index('hook headlines rc 0'), log.index('hook verdict rc 0: verdict ok'))
        (self.out / 'hooks/after-gate/headlines.sh').write_text('exit 0\n')
        self.assertEqual(self.hooks().returncode, 1)
        self.assertIn('clashes with the reserved', (self.out / 'pipeline.log').read_text())

    def test_plan_prints_without_ssh(self):
        (self.out / 'headline-runs.txt').write_text(RELEASE104_ROWS)
        r = subprocess.run([sys.executable, str(self.out / 'headline-hook.py'), '--plan'], capture_output=True, text=True, env=self.env)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('translate-chromium-r1 (want 24 PASS): ssh buildmac', r.stdout)
        self.assertIn('headline hook: PLAN (6 runs)', r.stdout)
        self.assertFalse(self.calls.exists())

    def test_chain_needs_the_headlines_exit(self):
        chain = (self.out / 'release-chain.sh').read_text()
        line = next(l for l in chain.splitlines() if 'headline-runs' in l and 'exits+=' in l)
        snippet = f'cd "$1"; K=$1/kit/kitlib.py; exits=(); {line}\necho "${{exits[*]}}"'
        run = lambda: subprocess.run(['bash', '-c', snippet, 'x', str(self.out)], capture_output=True, text=True).stdout.strip()
        self.assertEqual(run(), '')                         # template input: nothing to require
        (self.out / 'headline-runs.txt').write_text(RELEASE104_ROWS)
        self.assertEqual(run(), 'hook-headlines')
        (self.out / 'headline-runs.txt').write_text('garbage\n')
        self.assertEqual(run(), 'hook-headlines')           # unreadable rows fail closed

    def test_preflight_checks_the_rows(self):
        (self.out / 'headline-runs.txt').write_text(RELEASE104_ROWS)
        _, o = quiet(kit.preflight, SimpleNamespace(out=str(self.out), no_mac=True, strict=False))
        self.assertIn('PASS headline-runs.txt: 6 row(s) (translate-webkit-r1, ', o)
        self.assertIn('PASS headline-hook.py + headline-remote.sh rendered', o)
        (self.out / 'headline-runs.txt').write_text('translate webkit r1 24 testgate=contextMenu\n')
        rc, o = quiet(kit.preflight, SimpleNamespace(out=str(self.out), no_mac=True, strict=False))
        self.assertEqual(rc, 1)
        self.assertIn('FAIL headline-runs.txt: headline-runs.txt line 1: testgate= is the Chromium engine test gate', o)


class HeadlineRemote(unittest.TestCase):
    """headline-remote.sh on a fake buildmac home: the env and app args it hands agents-run-script.sh."""
    def run_remote(self, *args):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            home = Path(d) / 'home'; w = home / 'arcfork/work/release900'
            w.mkdir(parents=True)
            (w / 'headline-remote.sh').write_text((out / 'headline-remote.sh').read_text())
            (w / 'agents-run-script.sh').write_text('echo "LIMIT=$LIMIT FG=${FG:-} NOKEYS=${NOKEYS:-} DATA=${DATA:-} ARGS=$*"\n'
                                                    '[ -n "${DATA:-}" ] && [ -d "$DATA/Chromium" ] && echo chromium-dir-ok; exit 0\n')
            r = subprocess.run(['bash', str(w / 'headline-remote.sh'), *args], capture_output=True, text=True,
                               env=dict(os.environ, HOME=str(home)))
            return r.returncode, r.stdout.replace(str(w), 'W')

    def test_engine_test_gate_row(self):
        rc, o = self.run_remote('translate', 'chromium', 'r1', '600', '-', 'contextMenu')
        self.assertEqual(rc, 0, o)
        self.assertIn('LIMIT=600 FG= NOKEYS= DATA=W/build/hl-data-translate-chromium-r1 ARGS=chromium r1 translate '
                      '--airc-data-dir=W/build/hl-data-translate-chromium-r1 --airc-test=contextMenu', o)
        self.assertIn('chromium-dir-ok', o)

    def test_fg_row_with_args(self):
        rc, o = self.run_remote('quotecopy', 'webkit', 'fg1', '900', 'fg,nokeys', '-', '--airc-trace=pip')
        self.assertEqual(rc, 0, o)
        self.assertIn('LIMIT=900 FG=1 NOKEYS=1 DATA= ARGS=webkit fg1 quotecopy --airc-trace=pip', o)
        self.assertNotIn('chromium-dir-ok', o)


if __name__ == '__main__':
    unittest.main()
