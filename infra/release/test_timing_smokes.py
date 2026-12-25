#!/usr/bin/env python3
"""Exercise the timing handshake and ownership with real child pipes; no Mac or app launch."""
import io
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import smokes


# Stand in for the remote strict lock wrapper. A marker before the handshake is a test failure.
REMOTE = '''import os, pathlib, sys, time
root = pathlib.Path(sys.argv[1])
marker = root / 'timing-run'
if os.environ.get('REFUSE'):
    sys.exit(75)
(root / 'before').write_text(str(marker.exists()))
print('@@LOCKED@@', flush=True)
command = sys.stdin.readline().strip()
(root / 'command').write_text(command)
if command != 'RUN':
    sys.exit(75)
assert marker.exists()
(root / 'during').write_text(marker.read_text())
print('launched', flush=True)
time.sleep(float(os.environ.get('CASE_SECONDS', '0')))
assert marker.exists(), 'marker disappeared during the case'
print('finished', flush=True)
sys.exit(int(os.environ.get('CASE_RC', '0')))
'''


class TimingCoordinator(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.remote = self.root / 'remote.py'
        self.remote.write_text(REMOTE)
        self.args = SimpleNamespace(work='timing-test', during_staging=False, load_wait=900)
        self.row = dict(id='chromium-cbperf-perf', kind='nf')
        self.log = io.StringIO()
        for name, value in [('STATUS', self.root), ('SSH', [sys.executable, '-u', str(self.remote), str(self.root)])]:
            p = patch.object(smokes, name, value); p.start(); self.addCleanup(p.stop)
        self.holds = patch.object(smokes, 'held', return_value=False).start()
        self.addCleanup(patch.stopall)
        self.settle = Mock(side_effect=self.check_settle)
        patch.object(smokes, 'time', SimpleNamespace(sleep=self.settle)).start()
        self.gate = patch.object(smokes, 'load_gate', side_effect=self.check_gate).start()

    def check_settle(self, seconds):
        self.assertEqual(seconds, 10)
        self.assertTrue((self.root / 'timing-run').exists())
        self.assertFalse((self.root / 'during').exists())

    def check_gate(self, read, seconds):
        self.assertEqual(seconds, 900)
        self.assertTrue((self.root / 'timing-run').exists())
        self.assertEqual(self.settle.call_count, 1)
        return True, 2.5, 0

    def invoke(self):
        return smokes.run_timing('test-command', self.row, self.args, self.log)

    def test_all_four_rows_hold_marker_until_exit_including_failure(self):
        for engine in ('chromium', 'webkit'):
            for case in ('cbperf-perf', 'idlecpu-front'):
                for code in (0, 1):
                    with self.subTest(engine=engine, case=case, code=code), patch.dict(os.environ, CASE_RC=str(code)):
                        self.row['id'] = engine + '-' + case
                        self.settle.reset_mock()
                        (self.root / 'during').unlink(missing_ok=True)
                        self.assertEqual(self.invoke(), (code, (True, 2.5, 0)))
                        self.assertEqual((self.root / 'before').read_text(), 'False')
                        self.assertEqual((self.root / 'command').read_text(), 'RUN')
                        self.assertEqual((self.root / 'during').read_text(), f'timing-test pid={os.getpid()} {self.row["id"]}\n')
                        self.assertFalse((self.root / 'timing-run').exists())

    def test_busy_marker_returns_ui_lock_without_overwrite_or_removal(self):
        marker = self.root / 'timing-run'; marker.write_text('peer pid=123 timing\n')
        self.assertEqual(self.invoke()[0], 75)
        self.assertEqual(marker.read_text(), 'peer pid=123 timing\n')
        self.assertEqual((self.root / 'command').read_text(), 'HOLD')
        self.settle.assert_not_called(); self.gate.assert_not_called()

    def test_ui_lock_refusal_never_creates_reservation(self):
        with patch.dict(os.environ, REFUSE='1'):
            self.assertEqual(self.invoke()[0], 75)
        self.assertFalse((self.root / 'timing-run').exists())
        self.settle.assert_not_called()

    def test_high_or_unknown_load_never_launches_and_releases(self):
        for value in (8.0, None):
            with self.subTest(load=value):
                self.gate.side_effect = lambda *a: (False, value, 900)
                self.assertEqual(self.invoke(), (75, (False, value, 900)))
                self.assertEqual((self.root / 'command').read_text(), 'HOLD')
                self.assertFalse((self.root / 'timing-run').exists())

    def test_hold_before_settle_or_after_admission_returns_ui_lock(self):
        for states in ([True], [False, True]):
            with self.subTest(states=states):
                self.settle.reset_mock()
                self.holds.side_effect = states
                self.assertEqual(self.invoke()[0], 75)
                self.assertEqual((self.root / 'command').read_text(), 'HOLD')
                self.assertFalse((self.root / 'timing-run').exists())

    def test_load_probe_failure_closes_stdin_before_cleanup(self):
        self.gate.side_effect = RuntimeError('probe failed')
        with self.assertRaisesRegex(RuntimeError, 'probe failed'):
            self.invoke()
        self.assertEqual((self.root / 'command').read_text(), '')
        self.assertFalse((self.root / 'timing-run').exists())

    def test_raw_sysctl_load_is_parsed_after_reservation(self):
        def gate(read, _wait):
            value = read()
            return value is not None and value < 8, value, 0
        self.gate.side_effect = gate
        with patch.object(smokes, 'mac', return_value=SimpleNamespace(returncode=0, stdout='{ 2.5 3.0 4.0 }\n')):
            self.assertEqual(self.invoke(), (0, (True, 2.5, 0)))
        (self.root / 'during').unlink()
        with patch.object(smokes, 'mac', return_value=SimpleNamespace(returncode=255, stdout='')):
            self.assertEqual(self.invoke(), (75, (False, None, 0)))
        self.assertEqual((self.root / 'command').read_text(), 'HOLD')

    def test_hold_during_load_wait_returns_ui_lock(self):
        self.holds.side_effect = [False, True]
        self.gate.side_effect = lambda read, _wait: read()
        self.assertEqual(self.invoke(), (75, (None, None, 0)))
        self.assertEqual((self.root / 'command').read_text(), 'HOLD')
        self.assertFalse((self.root / 'timing-run').exists())

    def test_replacement_marker_survives_cleanup(self):
        marker = self.root / 'timing-run'
        r = smokes.TimingReservation(marker, 'timing-test', 'case')
        self.assertTrue(r.acquire())
        replacement = self.root / 'replacement'
        replacement.write_text(r.text)  # same text, different inode
        replacement.replace(marker)
        r.release()
        self.assertTrue(marker.exists())

    def test_sigterm_keeps_marker_until_launched_child_finishes(self):
        worker = self.root / 'worker.py'
        worker.write_text('''import signal, sys
from pathlib import Path
from types import SimpleNamespace
sys.path.insert(0, sys.argv[1])
import smokes
smokes.STATUS = Path(sys.argv[2])
smokes.SSH = [sys.executable, '-u', sys.argv[3], sys.argv[2]]
smokes.held = lambda _: False
smokes.time.sleep = lambda _: None
smokes.load_gate = lambda *a: (True, 1.0, 0)
def stop(s, f): raise SystemExit(128+s)
signal.signal(signal.SIGTERM, stop)
smokes.run_timing('test-command', dict(id='chromium-idlecpu-front', kind='nf'),
                  SimpleNamespace(work='timing-test', during_staging=False, load_wait=900), sys.stdout)
''')
        env = dict(os.environ, CASE_SECONDS='0.5')
        with subprocess.Popen([sys.executable, '-u', str(worker), str(smokes.HERE), str(self.root), str(self.remote)],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env) as p:
            for line in p.stdout:
                if line.strip() == 'launched':
                    p.send_signal(signal.SIGTERM)
                    break
            stdout, stderr = p.communicate(timeout=10)
            self.assertEqual(p.returncode, 143, stderr)
            self.assertIn('finished', stdout)
        self.assertFalse((self.root / 'timing-run').exists())

    def test_real_nf_helper_preserves_coordinator_stdin(self):
        # Execute the actual helper, replacing only the remote UI-lock/app launcher with a refusing stub.
        repo = self.root / 'repo'
        helper = repo / 'infra/release/smokes/nf-check.sh'
        helper.parent.mkdir(parents=True)
        shutil.copyfile(smokes.HERE / 'smokes/nf-check.sh', helper)
        scripts = repo / 'scripts'; scripts.mkdir()
        (scripts / 'ui-check-lock.py').write_text("import sys\nprint('@@LOCKED@@', flush=True)\nprint('answer=' + sys.stdin.readline().strip(), flush=True)\nsys.exit(75)\n")
        env = dict(os.environ, AIRC_UI_COORDINATOR='1')
        p = subprocess.run(['bash', str(helper), 'chromium', 'cbperf', 'perf', '1', 'case'],
                           input='HOLD\n', capture_output=True, text=True, env=env)
        self.assertEqual(p.returncode, 75)
        self.assertIn('answer=HOLD', p.stdout)


if __name__ == '__main__':
    unittest.main()
