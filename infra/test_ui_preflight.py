# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import importlib.util
from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('preflight', Path(__file__).resolve().parents[1] / 'scripts/ui-session-preflight.py')
preflight = importlib.util.module_from_spec(spec)
spec.loader.exec_module(preflight)


class PreflightTests(unittest.TestCase):
    def test_foreign_console_refused_before_mutation(self):
        with patch.object(preflight.os, 'getuid', return_value=501), \
             patch.object(preflight.os, 'stat', return_value=SimpleNamespace(st_uid=502)), \
             patch.object(preflight.subprocess, 'run') as run, patch.object(preflight.os, 'kill') as kill:
            with self.assertRaises(RuntimeError):
                preflight.prepare()
            run.assert_not_called()
            kill.assert_not_called()

    READY = dict(loginDone=True, locked=False, uncWindows=0)

    def test_only_an_unlocked_usable_console_is_admitted(self):
        for state in (None, {}, [], dict(self.READY, loginDone=False), dict(self.READY, locked=True),
                      dict(self.READY, locked=None), dict(self.READY, uncWindows=1),
                      dict(self.READY, uncWindows=False), dict(self.READY, uncWindows=None)):
            with self.subTest(state=state):
                self.assertIsNotNone(preflight.refusal(state))
        for key in self.READY:
            self.assertIsNotNone(preflight.refusal({k: v for k, v in self.READY.items() if k != key}))
        self.assertIsNone(preflight.refusal(self.READY))
        self.assertIsNone(preflight.refusal(dict(self.READY, uncProcesses=1)))
        self.assertIsNone(preflight.refusal(dict(self.READY, previous=False), recover=True))
        self.assertIsNotNone(preflight.refusal(dict(self.READY, previous=True), recover=True))
        self.assertIsNotNone(preflight.refusal(self.READY, recover=True))

    def test_loginwindow_on_unlocked_console_warns_but_does_not_refuse(self):
        import contextlib
        import io
        import json
        err = io.StringIO()
        state = json.dumps(dict(self.READY, loginWindow=True))
        with patch.object(preflight.os, 'stat', return_value=SimpleNamespace(st_uid=preflight.os.getuid())), \
                patch.object(preflight.subprocess, 'run', return_value=SimpleNamespace(stdout=state)), \
                contextlib.redirect_stderr(err):
            self.assertTrue(preflight.admit())
        self.assertIn('warning: loginwindow', err.getvalue())
        self.assertIsNotNone(preflight.refusal(dict(self.READY, loginWindow=True, locked=True)))

    def test_unreadable_probe_refuses_before_mutation(self):
        for result in (SimpleNamespace(stdout='not JSON'), OSError(), preflight.subprocess.TimeoutExpired('probe', 10)):
            with self.subTest(result=result), patch.object(preflight.os, 'stat', return_value=SimpleNamespace(st_uid=preflight.os.getuid())), \
                    patch.object(preflight.subprocess, 'run', side_effect=[result]) as run:
                with self.assertRaises(RuntimeError):
                    preflight.prepare()
                run.assert_called_once()

    def test_preparation_does_not_hide_apps_or_dismiss_notifications(self):
        with patch.object(preflight, 'check', side_effect=[None, 'locked']), \
                patch.object(preflight.subprocess, 'run') as run, patch.object(preflight.os, 'kill') as kill, \
                patch.object(preflight, 'TOKEN') as token:
            preflight.prepare()
            self.assertFalse(preflight.admit())
            run.assert_not_called()
            kill.assert_not_called()
            token.with_suffix.return_value.replace.assert_called_once()

    def test_refused_after_handshake_never_runs_the_child(self):
        import os
        import shutil
        import subprocess
        import sys
        import tempfile
        for dedicated in ('0', '1'):
            with self.subTest(dedicated=dedicated), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                scripts = root / 'scripts'; scripts.mkdir()
                (root / 'build').mkdir()
                wrapper = scripts / 'ui-check-lock.py'
                shutil.copyfile(Path(preflight.__file__).with_name(wrapper.name), wrapper)
                # Simulate the bridge at the boundary, with no production override switch.
                source = Path(preflight.__file__).read_text()
                (scripts / 'ui-session-preflight.py').write_text(source + '\ndef check(): return refusal('
                    + repr(dict(self.READY, locked=True)) + ')\n')
                env = dict(os.environ, HOME=directory, AIRC_UI_LOCK_STRICT='1', AIRC_UI_COORDINATOR='1',
                           AIRC_UI_DEDICATED_SESSION=dedicated)
                result = subprocess.run([sys.executable, str(wrapper), 'touch', str(root / 'child')],
                                        env=env, input='RUN\n', text=True, capture_output=True, timeout=5)
                self.assertEqual(result.returncode, 75, result.stderr)
                self.assertIn('@@LOCKED@@\nSESSION-REFUSED uncounted: screen locked', result.stdout)
                self.assertFalse((root / 'child').exists())
                self.assertEqual(len((root / 'build/.ui-session-refused').read_text()), 32)

    def test_preflight_cannot_run_without_the_ui_lock(self):
        import fcntl
        import os
        import shutil
        import subprocess
        import sys
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'arcfork').mkdir()
            wrapper = root / 'ui-check-lock.py'
            shutil.copyfile(Path(__file__).resolve().parents[1] / 'scripts/ui-check-lock.py', wrapper)
            (root / 'ui-session-preflight.py').write_text(
                "from pathlib import Path\ndef admit():\n Path(__file__).with_name('prepared').touch()\n return True\n")
            env = os.environ | {'HOME': str(root), 'AIRC_UI_DEDICATED_SESSION': '1',
                                'AIRC_UI_LOCK_STRICT': '1', 'AIRC_UI_LOCK_TIMEOUT': '0.1'}
            env.pop('AIRC_UI_COORDINATOR', None)
            env.pop('AIRC_UI_LOCK_BUDGET_FILE', None)
            with (root / 'arcfork/.ui-check.lock').open('w') as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                result = subprocess.run([sys.executable, str(wrapper), '/usr/bin/true'], env=env, capture_output=True)
                self.assertEqual(result.returncode, 75)
                self.assertFalse((root / 'prepared').exists())
            result = subprocess.run([sys.executable, str(wrapper), '/usr/bin/true'], env=env, capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue((root / 'prepared').exists())
