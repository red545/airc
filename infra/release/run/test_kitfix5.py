# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""kitfix5 (release095's kit fixes), run on rendered dry folders with ssh/scp/rsync stubbed (no Mac needed):
resume-from-stage.sh runs the after-gate hooks, the chain needs every hook's exit file, profile/sync/oauthapps reruns
judge only their own run, and the final cleanup honours a time-limited hold.
Run: python3 -m unittest infra/release/run/test_kitfix5.py"""
import datetime as dt
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import kit  # noqa: E402
import kitlib  # noqa: E402
from test_kit import sample  # noqa: E402


def rendered(d: str) -> Path:
    out = Path(d) / 'release900'
    out.mkdir()
    (out / 'kit.json').write_text(json.dumps(sample(out)))
    assert kit.render(out) == 0
    return out


def stub_bin(d: Path, rsync_logs: dict | None = None) -> dict:
    """ssh/scp succeed silently; rsync writes log.txt with N PASS lines for a run name in rsync_logs."""
    b = d / 'bin'
    b.mkdir()
    (b / 'ssh').write_text('#!/bin/bash\nexit 0\n')
    (b / 'scp').write_text('#!/bin/bash\nexit 0\n')
    logs = json.dumps(rsync_logs or {})
    (b / 'rsync').write_text(f'''#!/usr/bin/env python3
import json, sys, pathlib
logs = json.loads({logs!r})
args = [a for a in sys.argv[1:] if not a.startswith('-')]
src, dst = args[-2], args[-1]
for name, n in logs.items():
    if src.rstrip('/').endswith('/runs/' + name):
        pathlib.Path(dst).mkdir(parents=True, exist_ok=True)
        (pathlib.Path(dst) / 'log.txt').write_text('PASS x\\n' * n)
''')
    for f in b.iterdir():
        f.chmod(0o755)
    return dict(os.environ, PATH=f'{b}:{os.environ["PATH"]}')


class ResumeRunsHooks(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.out = rendered(self.tmp.name)
        (self.out / 'hooks/after-gate').mkdir(parents=True, exist_ok=True)
        (self.out / 'gate-smokes.exit').write_text('0\n')
        (self.out / 'pipeline.log').write_text('')
        # the stage and signed checks are stubbed: they only record that they ran
        (self.out / 'run-stage.sh').write_text(f'echo stage >> {self.out}/ran.txt\n')
        (self.out / 'ui-checks.sh').write_text(f'echo ui >> {self.out}/ran.txt\n')

    def tearDown(self):
        self.tmp.cleanup()

    def hook(self, name, rc):
        (self.out / f'hooks/after-gate/{name}.sh').write_text(f'echo {name} >> {self.out}/ran.txt; echo "{name} says {rc}"; exit {rc}\n')

    def resume(self):
        return subprocess.run(['bash', str(self.out / 'resume-from-stage.sh')], capture_output=True, text=True).returncode

    def ran(self):
        f = self.out / 'ran.txt'
        return f.read_text().split() if f.exists() else []

    def test_resume_runs_hooks_before_the_stage(self):
        self.hook('a-prevtail', 0); self.hook('micprompt', 0)
        self.assertEqual(self.resume(), 0)
        self.assertEqual(self.ran(), ['a-prevtail', 'micprompt', 'stage', 'ui'])
        for n in ('a-prevtail', 'micprompt'):
            self.assertEqual((self.out / f'hook-{n}.exit').read_text().strip(), '0')
        self.assertIn('hook micprompt rc 0: micprompt says 0', (self.out / 'pipeline.log').read_text())

    def test_a_red_hook_stops_before_the_stage(self):
        self.hook('a-prevtail', 0); self.hook('quit-verdict', 1)
        self.assertEqual(self.resume(), 1)
        self.assertEqual(self.ran(), ['a-prevtail', 'quit-verdict'])
        log = (self.out / 'pipeline.log').read_text()
        self.assertIn('hook quit-verdict RED: stop', log)
        self.assertIn('unhold release900 --reason resume: after-gate hook red', log)   # dry-priority.py echoes it

    def test_resume_keeps_passed_hooks_and_reruns_the_rest(self):
        self.hook('a-prevtail', 0); self.hook('micprompt', 0)
        (self.out / 'hook-a-prevtail.exit').write_text('0\n')
        (self.out / 'hook-micprompt.exit').write_text('1\n')
        self.assertEqual(self.resume(), 0)
        self.assertEqual(self.ran(), ['micprompt', 'stage', 'ui'])
        self.assertIn('hook a-prevtail rc 0 (kept', (self.out / 'pipeline.log').read_text())

    def test_after_gate_uses_the_same_hook_runner(self):
        t = (self.out / 'pipeline-after-gate.sh').read_text()
        self.assertIn('bash $out/after-gate-hooks.sh', t)
        self.assertNotIn('for h in', t)

    def test_chain_needs_an_exit_file_for_every_hook(self):
        chain = (self.out / 'release-chain.sh').read_text()
        self.assertIn('for h in hooks/after-gate/*.sh; do [[ -e $h ]] && exits+=("hook-$(basename $h .sh)"); done', chain)
        # the loop as the chain runs it: a hook file without an exit file is a missing step
        self.hook('micprompt', 0)
        snippet = ('cd "$1"; exits=(gate); for h in hooks/after-gate/*.sh; do [[ -e $h ]] && exits+=("hook-$(basename $h .sh)"); done\n'
                   'for e in "${exits[@]}"; do [[ $(cat $e.exit 2>/dev/null) == 0 ]] || { echo "STOP $e"; exit 1; }; done')
        (self.out / 'gate.exit').write_text('0\n')
        r = subprocess.run(['bash', '-c', snippet, 'x', str(self.out)], capture_output=True, text=True)
        self.assertEqual((r.returncode, r.stdout.strip()), (1, 'STOP hook-micprompt'))


class GroupRerunsCountOnlyTheirRun(unittest.TestCase):
    def run_group(self, out, script, env):
        return subprocess.run(['bash', str(out / script)], capture_output=True, text=True, env=env).returncode

    def test_profile_rerun_ignores_the_first_runs_unc_line_and_pass_rows(self):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            (out / 'pipeline.log').write_text('')
            rows = [l.split() for l in (out / 'pj-rows.txt').read_text().splitlines() if l.strip() and not l.startswith('#')]
            # the first run: a UserNotificationCenter refusal in one row's appended .out, 8 PASS rows in the log, and a
            # stale log.txt in every evidence folder
            (out / 'profile-smoke').mkdir()
            (out / 'profile-smoke' / f'{rows[0][2]}.out').write_text('WARNING: UserNotificationCenter already present\n')
            (out / 'profile-smoke.log').write_text(''.join(f't profile {r[2]}: PASS 99 (want >= 1) FAIL 0 rc 0 -> PASS\n' for r in rows))
            for r in rows:
                (out / 'profile-smoke' / r[2]).mkdir()
                (out / 'profile-smoke' / r[2] / 'log.txt').write_text('PASS x\n' * 99)
            env = stub_bin(Path(d), {r[2]: int(r[5]) for r in rows})
            self.assertEqual(self.run_group(out, 'profile-smoke.sh', env), 0)          # green rerun: not judged by run 1
            prev = list((out / 'profile-smoke.prev').iterdir())
            self.assertEqual(len(prev), 1)
            self.assertTrue((prev[0] / 'profile-smoke' / f'{rows[0][2]}.out').is_file())
            self.assertEqual((out / 'profile-smoke.exit').read_text().strip(), '0')
            # a rerun whose launches leave no log.txt must not pass on the earlier run's files
            sub = Path(d) / 'empty'; sub.mkdir(); env = stub_bin(sub, {})
            self.assertEqual(self.run_group(out, 'profile-smoke.sh', env), 1)
            self.assertIn('only 0 of 8 profile rows PASSED', (out / 'profile-smoke.log').read_text())

    def test_sync_rerun_starts_empty(self):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            (out / 'pipeline.log').write_text('')
            rows = [l.split() for l in (out / 'sync-rows.txt').read_text().splitlines() if l.strip() and not l.startswith('#')]
            (out / 'sync-smoke').mkdir()
            (out / 'sync-smoke' / f'{rows[0][2]}.out').write_text('WARNING: UserNotificationCenter already present\n')
            env = stub_bin(Path(d), {r[2]: int(r[5]) for r in rows})
            self.assertEqual(self.run_group(out, 'sync-smoke.sh', env), 0)
            self.assertFalse((out / 'sync-smoke' / f'{rows[0][2]}.out').read_text().count('UserNotificationCenter'))

    def test_oauthapps_rotates_its_evidence(self):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            t = (out / 'oauthapps-smoke.sh').read_text()
            self.assertIn('oauthapps-smoke.prev/', t)
            self.assertLess(t.index('oauthapps-smoke.prev/'), t.index('oa $e warm real'))


class CleanupHold(unittest.TestCase):
    NOW = dt.datetime(2026, 12, 6, 12, 0, tzinfo=dt.timezone.utc)

    def test_hold_ends_at_its_time_and_never_after_the_limit(self):
        h = kitlib.hold_cleanup('release096', 3, 'rerun 0.1.83 reds', now=self.NOW)
        self.assertEqual(h['until'], '2026-12-06T15:00:00Z')
        self.assertTrue(kitlib.cleanup_held(json.dumps(h), self.NOW + dt.timedelta(hours=2))[0])
        held, why = kitlib.cleanup_held(json.dumps(h), self.NOW + dt.timedelta(hours=3))
        self.assertFalse(held); self.assertIn('expired', why)
        forged = dict(h, until='2027-01-01T00:00:00Z')        # an edited 'until' still ends 12 h after 'set'
        self.assertFalse(kitlib.cleanup_held(json.dumps(forged), self.NOW + dt.timedelta(hours=12))[0])
        self.assertFalse(kitlib.cleanup_held(None)[0])
        with self.assertRaises(kitlib.KitError):
            kitlib.hold_cleanup('release096', 13)
        with self.assertRaises(kitlib.KitError):
            kitlib.hold_cleanup('', 1)

    def test_cli_and_hand_made_file(self):
        with tempfile.TemporaryDirectory() as d:
            out = Path(d)
            (out / 'pipeline.log').write_text('')
            k = [sys.executable, str(HERE / 'kitlib.py')]
            self.assertEqual(subprocess.run(k + ['cleanup-held', d], capture_output=True).returncode, 1)
            r = subprocess.run(k + ['hold-cleanup', d, '--by', 'release096', '--hours', '2'], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)
            r = subprocess.run(k + ['cleanup-held', d], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0); self.assertIn('held by release096', r.stdout)
            subprocess.run(k + ['release-cleanup', d], check=True, capture_output=True)
            self.assertFalse((out / 'hold-cleanup').exists())
            (out / 'hold-cleanup').write_text('release095 rerunning\n')       # release095's style: holds, with a limit
            self.assertEqual(subprocess.run(k + ['cleanup-held', d], capture_output=True).returncode, 0)
            old = (self.NOW - dt.timedelta(hours=13)).timestamp()
            os.utime(out / 'hold-cleanup', (old, old))
            self.assertEqual(subprocess.run(k + ['cleanup-held', d], capture_output=True).returncode, 1)
            self.assertNotEqual(subprocess.run(k + ['hold-cleanup', str(out / 'nope'), '--by', 'x'], capture_output=True).returncode, 0)

    def test_final_cleanup_waits_first(self):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            t = (out / 'final-cleanup.sh').read_text()
            self.assertLess(t.index('cleanup-held'), t.index("python3 - \"$out\""))
            self.assertIn('24 * 3600', t)
            self.assertLess(t.index('lsregister -u'), t.index('rm -rf $(printf'))


class StaleTestAppRegistrations(unittest.TestCase):
    """scripts/tests/ls-test-apps.py: only our test apps under ~/arcfork/work, never Airc/Arc or system apps."""
    DUMP = '''--------------------------------------------------------------------------------
bundle id:                  Fake Desktop App (0x1cd78)
path:                       /W/release069/build/oauthapps/Fake Desktop App.app (0x1fe54)
identifier:                 org.airc.test.fakedesktopapp
--------------------------------------------------------------------------------
bundle id:                  Fake Desktop App (0x1cd79)
path:                       /W/release096/build/oauthapps/Fake Desktop App.app (0x1fe55)
identifier:                 org.airc.test.fakedesktopapp
--------------------------------------------------------------------------------
bundle id:                  Fake Desktop App (0x1cd7a)
path:                       /W/kitfix5/build/oauthapps/Fake Desktop App.app (0x1fe56)
identifier:                 org.airc.test.fakedesktopapp
--------------------------------------------------------------------------------
bundle id:                  Airc (0x1)
path:                       /W/release069/build/Airc.app (0x2)
identifier:                 org.airc.Airc.test.webkit
--------------------------------------------------------------------------------
bundle id:                  x (0x3)
path:                       /W/gone/build/Airc.app/Contents/Helpers/fixture.app (0x4)
identifier:                 org.airc.fixture
--------------------------------------------------------------------------------
bundle id:                  Arc (0x5)
path:                       /Applications/Arc.app (0x6)
identifier:                 company.thebrowser.Browser
--------------------------------------------------------------------------------
bundle id:                  fixture (0x7)
path:                       /W/bgsuite-1/build/replacement-watch.app (0x8)
identifier:                 org.airc.fixture
'''

    def test_plan(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location('lsta', HERE.parents[2] / 'scripts/tests/ls-test-apps.py')
        m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
        recs = m.parse(self.DUMP)
        self.assertEqual(len(recs), 7)
        live = {'/W/release096/build/oauthapps/Fake Desktop App.app', '/W/kitfix5/build/oauthapps/Fake Desktop App.app',
                '/W/release069/build/Airc.app', '/Applications/Arc.app'}
        todo = m.plan(recs, keep=['/W/kitfix5/build/oauthapps/Fake Desktop App.app'], exists=lambda p: p in live, work='/W/')
        self.assertEqual(sorted((p, why) for p, _, why in todo), [
            ('/W/bgsuite-1/build/replacement-watch.app', 'deleted'),
            ('/W/gone/build/Airc.app/Contents/Helpers/fixture.app', 'deleted'),  # synctest: deleted nested bundles go too
            ('/W/release069/build/oauthapps/Fake Desktop App.app', 'deleted'),
            ('/W/release096/build/oauthapps/Fake Desktop App.app', 'old fake app')])


class OauthappsRegistersPerRun(unittest.TestCase):
    def test_run_checks_registers_inside_the_lock_and_unregisters_on_exit(self):
        t = (HERE.parents[2] / 'scripts/tests/oauthapps/run-checks.sh').read_text()
        self.assertIn("trap '\"$lsreg\" -u \"$fake\" 2>/dev/null' EXIT", t)
        guard = t[t.index("guard='"):t.index("exec \"$@\"'")]
        self.assertLess(guard.index('NOLOCK'), guard.index('"$OA_LSREG" -f "$OA_FAKE"'))
        self.assertIn('"$OA_LSREG" -u "$o"', guard)


if __name__ == '__main__':
    unittest.main()
