#!/usr/bin/env python3
"""kitfix6: stage-rsync.py's auto mode (probe, cached result, sticky marker, stall watchdog fallback)."""
import importlib.util
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

SRC = Path(__file__).resolve().parent / 'templates/stage-rsync.py'


def load(fetch_dir, prog='rsync', **env):
    with mock.patch.dict(os.environ, dict(AIRC_FETCH_DIR=fetch_dir or '', AIRC_STAGE_RSYNC_LOG=os.devnull, **env)):
        if fetch_dir is None:
            del os.environ['AIRC_FETCH_DIR']
        with mock.patch('sys.argv', [f'/x/{prog}']):
            spec = importlib.util.spec_from_file_location(f'stage_rsync_{prog}', SRC)
            m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m


def stream(n):
    def run(cmd, **k):
        assert 'head -c' in cmd[-1]
        return SimpleNamespace(returncode=0, stdout=b'x' * n)
    return run


class AutoMode(unittest.TestCase):
    def test_no_fetch_dir_keeps_the_old_opt_in_behaviour(self):
        self.assertEqual(load(None).mode('buildmac', run=stream(0)), 'chunked')

    def test_markers_win_without_a_probe(self):
        with tempfile.TemporaryDirectory() as d:
            m = load(d)
            Path(d, 'fetch-plain').touch()
            self.assertEqual(m.mode('buildmac', run=None), 'plain')
            Path(d, 'fetch-chunked').touch()
            self.assertEqual(m.mode('buildmac', run=None), 'chunked')

    def test_full_probe_is_plain_and_cached(self):
        with tempfile.TemporaryDirectory() as d:
            m = load(d, AIRC_FETCH_PROBE_BYTES='1000')
            self.assertEqual(m.mode('buildmac', run=stream(1000), clock=lambda: 100.0), 'plain')
            self.assertEqual(m.mode('buildmac', run=None, clock=lambda: 200.0), 'plain')            # cached
            calls = []
            def again(cmd, **k):
                calls.append(cmd); return SimpleNamespace(returncode=0, stdout=b'x' * 1000)
            self.assertEqual(m.mode('buildmac', run=again, clock=lambda: 100.0 + m.PROBE_TTL + 1), 'plain')
            self.assertEqual(len(calls), 1)                                                          # expired: probed again
            self.assertFalse(Path(d, 'fetch-chunked').exists())

    def test_stalled_probe_turns_chunked_on_for_the_release(self):
        with tempfile.TemporaryDirectory() as d:
            m = load(d, AIRC_FETCH_PROBE_BYTES='1000')
            def stall(cmd, **k):
                raise subprocess.TimeoutExpired(cmd, 25, output=b'x' * 300)
            self.assertEqual(m.mode('buildmac', run=stall), 'chunked')
            self.assertTrue(Path(d, 'fetch-chunked').read_text().startswith('auto '))
            self.assertIn('300 of 1000', Path(d, 'fetch-chunked').read_text())
            self.assertFalse(json.loads(Path(d, 'fetch-probe.json').read_text())['ok'])
            self.assertEqual(m.mode('buildmac', run=None), 'chunked')                                # sticky

    def test_plain_downloads_get_a_stall_watchdog(self):
        with tempfile.TemporaryDirectory() as d:
            r = load(d)
            self.assertEqual(r.watched('/usr/bin/rsync', ['-az', 'buildmac:a/', 'b/']), ['/usr/bin/rsync', '--timeout=60', '-az', 'buildmac:a/', 'b/'])
            self.assertEqual(r.watched('/usr/bin/rsync', ['--timeout=5', 'buildmac:a/', 'b/'])[1], '--timeout=5')
            s = load(d, prog='scp')
            self.assertEqual(s.watched('/usr/bin/scp', ['buildmac:a', 'b'])[1:5], ['-o', 'ServerAliveInterval=15', '-o', 'ServerAliveCountMax=4'])

    def test_a_stalled_plain_rsync_falls_back_to_chunked(self):
        with tempfile.TemporaryDirectory() as d:
            m = load(d)
            Path(d, 'fetch-plain').touch()      # force plain for the first try
            calls = []
            def fake_run(cmd, **k):
                calls.append(cmd); return SimpleNamespace(returncode=30)
            with mock.patch.object(m.subprocess, 'run', fake_run), \
                    mock.patch.object(m, 'listing', lambda h, p: ('FILE', [('', 10, 1)])), \
                    mock.patch.object(m, 'fetch_all', lambda *a: True) as fa, \
                    mock.patch.object(m, 'real_rsync', lambda argv, tries=10: 0), \
                    mock.patch.object(m, 'verify', lambda h, items: True):
                rc = m.main(['-a', 'buildmac:x.dmg', d + '/'])
            self.assertEqual(rc, 0)
            self.assertIn('--timeout=60', calls[0])
            self.assertTrue(Path(d, 'fetch-chunked').exists())

    def test_a_missing_source_is_not_a_stall(self):
        with tempfile.TemporaryDirectory() as d:
            m = load(d)
            Path(d, 'fetch-plain').touch()
            with mock.patch.object(m.subprocess, 'run', lambda cmd, **k: SimpleNamespace(returncode=23)):
                self.assertEqual(m.main(['-a', 'buildmac:nope/', d + '/']), 23)        # rsync rc 23: not a stall code
            with mock.patch.object(m.subprocess, 'run', lambda cmd, **k: SimpleNamespace(returncode=255)), \
                    mock.patch.object(m, 'listing', lambda h, p: (None, None)):
                self.assertEqual(m.main(['-a', 'buildmac:nope/', d + '/']), 255)
            self.assertFalse(Path(d, 'fetch-chunked').exists())

    def test_units_install_the_wrapper_without_the_marker(self):
        t = Path(__file__).resolve().parent / 'templates'
        self.assertIn('if [[ -e @@OUT@@/stage-rsync.py ]]; then', (t / 'fetch-path.sh').read_text())
        self.assertIn('export AIRC_FETCH_DIR=@@OUT@@', (t / 'fetch-path.sh').read_text())
        self.assertIn("env['AIRC_FETCH_DIR']=str(out)", (t / 'stage.py').read_text())


if __name__ == '__main__':
    unittest.main()
