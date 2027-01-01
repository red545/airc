# Copyright 2027 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""Exercise display decisions without a console, application events or process signals."""
import hashlib
import io
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import display_guard as guard


class DisplayGuardTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.build = Path(tmp.name).resolve()
        self.smoke = self.build / 'runs/smoke'
        self.folder = self.smoke / 'chromium-example-posted/out'
        self.folder.mkdir(parents=True)
        self.quit = 'quitmenu-123.txt'
        self.write('ui-launch.json', '{"pid":123,"script":"example"}', 80)
        self.write('log.txt', 'PASS example\n', 99.95)
        self.write('step.txt', 'scenario-finish', 99.94)
        self.write(self.quit, '99.900 quitmenu: quit accepted, guard on\n')
        self.row = dict(reason='covered', covering=1, targets=3, pids=[123], pip=[], unc=0, time=100.0)
        self.clear = dict(reason='OK', covering=0, targets=0, pids=[], unc=0, time=100.21)
        self.read = Mock(return_value=self.clear)

    def write(self, name, data, stamp=99.9):
        path = self.folder / name
        path.write_text(data)
        os.utime(path, (stamp, stamp))

    def refused(self, **changes):
        row = dict(self.row, **changes)
        self.assertEqual(guard.inspect_sample(row, self.smoke, self.read), (False, row))

    def test_both_layouts_and_quit_orders_keep_original_row_and_receipts(self):
        for case in ('chromium-example-posted/out', 'webkit-example-real'):
            if not case.endswith('/out'):
                self.folder = self.folder.rename(self.smoke / case)
                self.write(self.quit, '99.990 quitmenu: quit accepted, guard on\n', 99.99)
            original = json.dumps(self.row)
            ok, result = guard.inspect_sample(self.row, self.smoke, self.read)
            self.assertTrue(ok)
            self.assertEqual(json.dumps(self.row), original)
            self.assertEqual(result.pop('clearRead'), self.clear)
            ev = result.pop('closedEvidence')
            self.assertEqual(result, self.row)
            self.assertEqual(ev['case'], case)
            self.assertEqual(ev['pid'], 123)
            self.assertEqual(ev['receipt'], (self.folder / self.quit).read_text().strip())
            self.assertEqual(ev['mtime'], {p.name: p.stat().st_mtime for p in self.folder.iterdir()})
            self.assertEqual(ev['sha'], {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                                         for p in self.folder.iterdir()})
        self.assertEqual(self.read.call_count, 2)

    def test_only_one_completed_test_pid_is_eligible(self):
        for changes in (dict(reason='UNC'), dict(reason='locked'), dict(reason='unreadable'),
                        dict(unc=1), dict(unc=False), dict(pip=['example']), dict(covering=2),
                        dict(covering=True), dict(onlyTestApps=False), dict(targets=0),
                        dict(pids=[]), dict(pids=None), dict(pids=[123, 124]), dict(pids=[1]),
                        dict(pids=[True]), dict(pids=[124]), dict(time=99.93), dict(time=101),
                        dict(time='100'), dict(time=float('nan')), dict(closedEvidence={'pid': 123})):
            with self.subTest(changes=changes):
                self.refused(**changes)
        for key in self.row:
            incomplete = self.row.copy()
            del incomplete[key]
            self.assertFalse(guard.inspect_sample(incomplete, self.smoke, self.read)[0])
        self.read.assert_not_called()

    def test_live_or_ambiguous_receipts_stop_without_waiting(self):
        for name, value in (('step.txt', 'scenario-running'), ('step.txt', 'scenario-finish\n'),
                            (self.quit, '99.9 quitmenu: quit accepted, guard on\nmore'),
                            (self.quit, '99.250 quitmenu: quit accepted, guard on'),
                            (self.quit, '100.1 quitmenu: quit accepted, guard on'),
                            ('log.txt', ''), ('ui-launch.json', '{'), ('ui-launch.json', '[]'),
                            ('ui-launch.json', '{"pid":124,"script":"example"}'),
                            ('ui-launch.json', '{"pid":123,"script":"pipcontrols"}')):
            with self.subTest(name=name, value=value):
                old = (self.folder / name).read_text()
                self.write(name, value, 80 if name == 'ui-launch.json' else 99.93)
                self.refused()
                self.write(name, old, 80 if name == 'ui-launch.json' else 99.93)
        self.write('ui-launch.json', '{"pid":123,"script":"example"}', 99.99)
        self.refused()
        self.read.assert_not_called()

    def test_all_three_finish_files_must_predate_observation_by_less_than_750_ms(self):
        for name in ('log.txt', 'step.txt', self.quit):
            for stamp in (99.25, 100.01):
                path = self.folder / name
                os.utime(path, (stamp, stamp))
                self.refused()
                os.utime(path, (99.93, 99.93))
        self.read.assert_not_called()

    def test_missing_duplicate_symlink_and_unrecognized_paths_stop(self):
        log = self.folder / 'log.txt'
        outside = log.rename(self.build / 'elsewhere')
        self.refused()
        log.symlink_to(outside)
        self.refused()
        log.unlink()
        outside.rename(log)
        duplicate = self.folder.parent / self.quit
        duplicate.write_bytes((self.folder / self.quit).read_bytes())
        self.refused()
        duplicate.unlink()
        outside = self.folder.rename(self.build / 'symlink-target')
        self.folder.symlink_to(outside, target_is_directory=True)
        self.refused()
        self.folder.unlink()
        outside.rename(self.smoke / 'other')
        self.refused()
        self.read.assert_not_called()

    def test_second_read_must_be_fresh_independently_clear_and_targetless(self):
        for changes in (dict(targets=1), dict(reason='covered'), dict(covering=1), dict(unc=1),
                        dict(pids=[123]), dict(pip=['example']), dict(reason='locked'), dict(time=100),
                        dict(time=100.86), dict(time=None)):
            with self.subTest(changes=changes):
                self.read.return_value = dict(self.clear, **changes)
                self.refused()
        self.read.side_effect = subprocess.TimeoutExpired('display-guard', 1)
        self.refused()

    def test_mutation_during_reread_stops(self):
        def changed():
            self.write('log.txt', 'changed\n', 99.95)
            return self.clear
        self.read.side_effect = changed
        self.refused()

    def test_observer_preserves_the_raw_stream_and_latches_a_subsequent_stop(self):
        rows = [self.clear, self.row, dict(self.row, reason='UNC', unc=1)]
        raw = b''.join(json.dumps(row).encode() + b'\n' for row in rows)
        with patch.object(guard.subprocess, 'Popen') as process, patch.object(guard.time, 'sleep'), \
                patch.object(guard.subprocess, 'run') as reread:
            reread.return_value.stdout = json.dumps(self.clear).encode() + b'\n'
            process.return_value.stdout = io.BytesIO(raw)
            self.assertEqual(guard.watch(self.build), 75)
            reread.assert_called_once()
            self.assertEqual(reread.call_args.args[0][-1], '--once')
        out = self.build / 'display-observer'
        self.assertEqual((out / 'raw.jsonl').read_bytes(), raw)
        records = [json.loads(line) for line in (out / 'samples.jsonl').read_text().splitlines()]
        self.assertEqual(json.loads((out / 'rereads.jsonl').read_text()), self.clear)
        self.assertEqual(records[1]['reason'], 'covered')
        self.assertEqual(records[1]['closedEvidence']['pid'], 123)
        self.assertEqual(json.loads((out / 'stop').read_text()), rows[2])
        with self.assertRaises(FileExistsError):
            guard.watch(self.build)
        self.assertEqual((out / 'raw.jsonl').read_bytes(), raw)

    def test_live_pip_in_either_layout_blocks_even_with_no_pip_window(self):
        for case in ('webkit-pipcontrols-bg', 'chromium-littlepipreturn-bg/out'):
            folder = self.smoke / case
            folder.mkdir(parents=True)
            (folder / 'ui-launch.json').write_text('{"pid":456}')
            with patch.object(guard.subprocess, 'check_output', return_value=b'123 456'):
                active = guard.active_pip(self.smoke)
                self.assertIn(case, active)
                self.refused(pip=active)
            with patch.object(guard.subprocess, 'check_output', return_value=b'123'):
                self.assertEqual(guard.active_pip(self.smoke), [])
        self.read.assert_not_called()

    @patch.object(subprocess, 'run')
    def test_admission_refuses_latched_or_stale_observer(self, probe):
        probe.return_value = subprocess.CompletedProcess([], 0, json.dumps(self.clear))
        refusal = runpy.run_path(str(HERE.parents[2] / 'scripts/ui-session-preflight.py'))['display_refusal']
        refusal.__globals__['TOKEN'] = self.build / '.ui-session-refused'
        self.assertIsNone(refusal())
        observer = self.build / 'display-observer'
        observer.mkdir()
        self.assertTrue(refusal())
        path = observer / 'samples.jsonl'
        path.touch()
        self.assertTrue(refusal())
        path.write_text(json.dumps(self.clear))
        self.assertIsNone(refusal())
        probe.return_value = subprocess.CompletedProcess([], 75, json.dumps(self.row))
        self.assertTrue(refusal())
        probe.return_value = subprocess.CompletedProcess([], 0, json.dumps(self.clear))
        os.utime(path, (1, 1))
        self.assertTrue(refusal())
        (observer / 'end').touch()
        self.assertIsNone(refusal())
        (observer / 'stop').touch()
        self.assertTrue(refusal())
