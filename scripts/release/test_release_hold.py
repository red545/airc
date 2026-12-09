# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""Exercise the entrypoint hold before any real signing-host access."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class ReleaseHoldTests(unittest.TestCase):
    def run_entrypoint(self, hold, dry):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ssh = root / 'ssh'
            ssh.write_text('#!/bin/sh\necho signing-preflight-reached\nexit 77\n')
            ssh.chmod(0o755)
            env = dict(os.environ, PATH=str(root) + os.pathsep + os.environ['PATH'],
                       AIRC_RELEASE_CONFIG=str(root / 'absent.env'),
                       AIRC_MAC_HOST='buildmac', AIRC_PUBLISH_HOLD='0', AIRC_PREPARATION='0',
                       AIRC_RELEASE_SCRIPT_LOADED='0')
            env[hold] = '1'
            return subprocess.run(['bash', str(Path(__file__).with_name('release.sh'))]
                                  + (['--dry-run'] if dry else []), env=env,
                                  capture_output=True, text=True)

    def test_holds_refuse_regular_staging_before_signing(self):
        for hold in ('AIRC_PUBLISH_HOLD', 'AIRC_PREPARATION'):
            with self.subTest(hold=hold):
                result = self.run_entrypoint(hold, False)
                self.assertEqual(result.returncode, 2)
                self.assertIn('Public release held', result.stderr)
                self.assertNotIn('signing-preflight-reached', result.stdout)

    def test_dry_staging_reaches_signing_without_clearing_holds(self):
        for hold in ('AIRC_PUBLISH_HOLD', 'AIRC_PREPARATION'):
            with self.subTest(hold=hold):
                result = self.run_entrypoint(hold, True)
                self.assertEqual(result.returncode, 77)
                self.assertIn('signing-preflight-reached', result.stdout)


class EngineOutTests(unittest.TestCase):
    """kitvariant: release.sh validates AIRC_ENGINE_OUT, says loudly when it is release, and forwards it to the build Mac's
    release.env (package.sh reads it there; before, an outer AIRC_ENGINE_OUT=release never reached it)."""
    def run_entrypoint(self, engine_out):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ssh = root / 'ssh'
            ssh.write_text('#!/bin/sh\necho signing-preflight-reached\nexit 77\n')
            ssh.chmod(0o755)
            env = dict(os.environ, PATH=str(root) + os.pathsep + os.environ['PATH'],
                       AIRC_RELEASE_CONFIG=str(root / 'absent.env'), AIRC_MAC_HOST='buildmac',
                       AIRC_PUBLISH_HOLD='0', AIRC_PREPARATION='0', AIRC_RELEASE_SCRIPT_LOADED='0')
            env.pop('AIRC_ENGINE_OUT', None)
            if engine_out is not None:
                env['AIRC_ENGINE_OUT'] = engine_out
            return subprocess.run(['bash', str(Path(__file__).with_name('release.sh')), '--dry-run'], env=env,
                                  capture_output=True, text=True)

    def test_bad_value_stops_before_the_signing_host(self):
        r = self.run_entrypoint('AircRelease')
        self.assertEqual(r.returncode, 2)
        self.assertIn('AIRC_ENGINE_OUT must be official or release', r.stderr)
        self.assertNotIn('signing-preflight-reached', r.stdout)

    def test_release_is_loud_and_official_is_quiet(self):
        r = self.run_entrypoint('release')
        self.assertEqual(r.returncode, 77)
        self.assertIn('NON-OFFICIAL out/AircRelease', r.stdout)
        for value in ('official', None):
            r = self.run_entrypoint(value)
            self.assertEqual(r.returncode, 77)
            self.assertNotIn('NON-OFFICIAL', r.stdout)

    def test_forwarded_into_the_remote_release_env(self):
        src = Path(__file__).with_name('release.sh').read_text()
        block = src[src.index('(umask 077'):src.index(') > "$scratch/release.env"')]
        self.assertIn("printf 'export AIRC_ENGINE_OUT=%q\\n' \"$AIRC_ENGINE_OUT\"", block)


if __name__ == '__main__':
    unittest.main()
