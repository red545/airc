#!/usr/bin/env python3
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""Tests for agent-build.sh. Every case runs on a temporary status folder (never the real one)
with a fast poll; the build command is a small shell snippet."""
import fcntl
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
HELPER = os.path.join(HERE, 'agent-build.sh')


class AgentBuildTest(unittest.TestCase):
    def setUp(self):
        self.s = tempfile.mkdtemp(prefix='agent-build-test.')
        open(os.path.join(self.s, '.agent-build.lock'), 'w').close()
        self.marker = os.path.join(self.s, 'priority-build')
        self.env = dict(os.environ, AIRC_BUILD_DISK_CMD='echo 100')
        self.env.pop('AIRC_PRIORITY_BUILD', None)

    def tearDown(self):
        shutil.rmtree(self.s, ignore_errors=True)

    # helpers
    def write(self, name, text):
        with open(os.path.join(self.s, name), 'w') as f:
            f.write(text)

    def read(self, name='priority-build'):
        try:
            with open(os.path.join(self.s, name)) as f:
                return f.read()
        except FileNotFoundError:
            return None

    def args(self, name, cmd, *opts):
        return [HELPER, '--status-dir', self.s, '--poll', '0.1', *opts, name, name, 'bash', '-c', cmd]

    def run_helper(self, name, cmd='true', *opts, timeout=20):
        return subprocess.run(self.args(name, cmd, *opts), env=self.env, capture_output=True,
                              text=True, timeout=timeout)

    def start(self, name, cmd='true', *opts):
        return subprocess.Popen(self.args(name, cmd, *opts), env=self.env, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, start_new_session=True)

    def wait_for(self, cond, timeout=10, what='condition'):
        end = time.time() + timeout
        while time.time() < end:
            if cond():
                return
            time.sleep(0.05)
        self.fail('timed out waiting for ' + what)

    def lock_free(self):
        fd = os.open(os.path.join(self.s, '.agent-build.lock'), os.O_RDWR)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            fcntl.flock(fd, fcntl.LOCK_UN)
            return True
        except BlockingIOError:
            return False
        finally:
            os.close(fd)

    def ran(self):
        return os.path.exists(os.path.join(self.s, 'ran'))

    def touch_ran(self):
        return 'touch %s/ran' % self.s

    # cases
    def test_no_marker_builds_and_leaves_none(self):
        r = self.run_helper('alpha', self.touch_ran() + '; echo "$AIRC_BUILD_NAME $AIRC_BUILD_WORK"')
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue(self.ran())
        self.assertIn('alpha alpha', r.stdout)
        self.assertIsNone(self.read())
        self.assertTrue(self.lock_free())

    def test_head_hands_on_to_next(self):
        self.write('priority-build', 'alpha\nnext: beta, gamma\n')
        r = self.run_helper('alpha', self.touch_ran())
        self.assertEqual(r.returncode, 0, r.stdout)
        m = self.read()
        self.assertTrue(m.startswith('beta\nHanded on by alpha at '), m)
        self.assertIn('(build step done)', m)
        self.assertTrue(m.endswith('next: gamma\n'), m)

    def test_head_last_removes_marker(self):
        self.write('priority-build', 'alpha\n')
        self.assertEqual(self.run_helper('alpha').returncode, 0)
        self.assertIsNone(self.read())

    def test_command_rc_passes_through_and_still_hands_on(self):
        self.write('priority-build', 'alpha\nnext: beta\n')
        r = self.run_helper('alpha', 'exit 3')
        self.assertEqual(r.returncode, 3)
        self.assertTrue(self.read().startswith('beta\n'))
        self.assertTrue(self.lock_free())

    def test_not_head_joins_waits_then_builds_when_handed_on(self):
        self.write('priority-build', 'beta\nnext: gamma\n')
        p = self.start('alpha', self.touch_ran())
        self.wait_for(lambda: 'alpha' in (self.read() or ''), what='join')
        self.assertEqual(self.read(), 'beta\nnext: gamma, alpha\n')
        time.sleep(0.5)
        self.assertFalse(self.ran())
        # beta and gamma hand on with the tool
        for who in ('beta', 'gamma'):
            subprocess.run([sys.executable, os.path.join(HERE, 'priority-build.py'), '--marker',
                            self.marker, 'handon', who], check=True, capture_output=True)
        out, _ = p.communicate(timeout=20)
        self.assertEqual(p.returncode, 0, out)
        self.assertTrue(self.ran())
        self.assertIsNone(self.read(), out)

    def test_own_name_in_handed_on_line_still_joins(self):
        # shotfixes/agentcopy: grep -qw <me> matched "Handed on by <me>", so they never rejoined.
        self.write('priority-build', 'beta\nHanded on by alpha at 2026-11-28T20:00:00Z (build step done)\n')
        p = self.start('alpha', self.touch_ran())
        self.wait_for(lambda: 'next: alpha' in (self.read() or ''), what='rejoin')
        os.killpg(p.pid, signal.SIGTERM)
        p.communicate(timeout=10)
        self.assertNotIn('next:', self.read())  # left the queue on the way out
        self.assertFalse(self.ran())

    def test_decorated_head_line_counts_as_head(self):
        # smallgaps2 case: "smallgaps2 (handed on by launchtails)" is smallgaps2's turn.
        self.write('priority-build', 'alpha (handed on by beta)\nnext: gamma\n')
        r = self.run_helper('alpha', self.touch_ran())
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertTrue(self.read().startswith('gamma\n'))

    def test_no_second_handon_when_someone_else_is_head_after_build(self):
        # launchtails case: a second hand-on skipped the next agent. If the head changed during
        # the build (lead moved it), the helper must not hand on again.
        self.write('priority-build', 'alpha\nnext: beta, gamma\n')
        cmd = ('printf "beta\\nnext: gamma\\n" > %s.t && mv %s.t %s' % (self.marker, self.marker, self.marker))
        r = self.run_helper('alpha', cmd)
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertEqual(self.read(), 'beta\nnext: gamma\n')

    def test_sigterm_during_build_hands_on(self):
        self.write('priority-build', 'alpha\nnext: beta\n')
        p = self.start('alpha', self.touch_ran() + '; sleep 30')
        self.wait_for(self.ran, what='build start')
        os.killpg(p.pid, signal.SIGTERM)
        out, _ = p.communicate(timeout=10)
        self.assertNotEqual(p.returncode, 0)
        self.assertTrue(self.read().startswith('beta\nHanded on by alpha'), out)
        self.assertTrue(self.lock_free())

    def test_waits_for_relink_and_quiet(self):
        for f in ('relink-pending', 'quiet-pending'):
            if os.path.exists(os.path.join(self.s, 'ran')):
                os.unlink(os.path.join(self.s, 'ran'))
            self.write(f, 'someone\n')
            p = self.start('alpha', self.touch_ran())
            time.sleep(0.6)
            self.assertFalse(self.ran(), f)
            os.unlink(os.path.join(self.s, f))
            out, _ = p.communicate(timeout=10)
            self.assertEqual(p.returncode, 0, out)
            self.assertTrue(self.ran())
            self.assertIn('waiting: status/' + f, out)

    def test_timing_run_own_does_not_block_other_does(self):
        self.write('timing-run', 'alpha pid=1 scenario\n')
        self.assertEqual(self.run_helper('alpha', self.touch_ran()).returncode, 0)
        os.unlink(os.path.join(self.s, 'ran'))
        self.write('timing-run', 'beta pid=1 scenario\n')
        r = self.run_helper('alpha', self.touch_ran(), '--max-wait', '1')
        self.assertEqual(r.returncode, 75)
        self.assertFalse(self.ran())

    def test_max_wait_gives_up_and_leaves_queue(self):
        self.write('priority-build', 'beta\n')
        r = self.run_helper('alpha', self.touch_ran(), '--max-wait', '1')
        self.assertEqual(r.returncode, 75, r.stdout)
        self.assertEqual(self.read(), 'beta\n')
        self.assertFalse(self.ran())

    def test_waits_for_build_lock(self):
        fd = os.open(os.path.join(self.s, '.agent-build.lock'), os.O_RDWR)
        fcntl.flock(fd, fcntl.LOCK_EX)
        p = self.start('alpha', self.touch_ran())
        time.sleep(0.6)
        self.assertFalse(self.ran())
        fcntl.flock(fd, fcntl.LOCK_UN)
        os.close(fd)
        out, _ = p.communicate(timeout=10)
        self.assertEqual(p.returncode, 0, out)
        self.assertTrue(self.ran())

    def test_marker_appearing_while_waiting_for_lock_backs_off(self):
        fd = os.open(os.path.join(self.s, '.agent-build.lock'), os.O_RDWR)
        fcntl.flock(fd, fcntl.LOCK_EX)
        p = self.start('alpha', self.touch_ran())
        time.sleep(0.4)
        self.write('priority-build', 'beta\n')  # the lead gives priority to beta meanwhile
        fcntl.flock(fd, fcntl.LOCK_UN)
        self.wait_for(lambda: 'next: alpha' in (self.read() or ''), what='back off + join')
        self.assertFalse(self.ran())
        self.wait_for(self.lock_free, what='lock given back')
        os.unlink(self.marker)
        out, _ = p.communicate(timeout=10)
        os.close(fd)
        self.assertEqual(p.returncode, 0, out)
        self.assertTrue(self.ran())
        self.assertIn('giving it back', out)

    def test_background_child_does_not_keep_the_lock(self):
        r = self.run_helper('alpha', '(sleep 5 &) ; true')
        self.assertEqual(r.returncode, 0)
        self.assertTrue(self.lock_free())

    def test_disk_floor(self):
        self.env['AIRC_BUILD_DISK_CMD'] = 'echo 10'
        r = self.run_helper('alpha', self.touch_ran(), '--max-wait', '1')
        self.assertEqual(r.returncode, 75)
        self.assertIn('waiting for disk: 10 GiB free, need 18', r.stdout)
        self.env['AIRC_BUILD_DISK_CMD'] = 'echo 20'
        self.assertEqual(self.run_helper('alpha', self.touch_ran()).returncode, 0)
        self.assertTrue(self.ran())

    def test_front_only_for_release_agents(self):
        self.write('priority-build', 'beta\nnext: gamma\n')
        r = self.run_helper('alpha', 'true', '--front', '--max-wait', '1')
        self.assertEqual(r.returncode, 2, r.stdout)
        self.assertEqual(self.read(), 'beta\nnext: gamma\n')
        p = self.start('release099', self.touch_ran(), '--front')
        self.wait_for(lambda: 'next: release099, gamma' in (self.read() or ''), what='front join')
        os.killpg(p.pid, signal.SIGTERM)
        p.communicate(timeout=10)
        self.assertEqual(self.read(), 'beta\nnext: gamma\n')

    def test_claim_creates_marker_and_hands_on(self):
        p = self.start('release099', self.touch_ran() + '; sleep 1', '--claim', '--front')
        self.wait_for(self.ran, what='build start')
        self.assertTrue(self.read().startswith('release099\n'))
        out, _ = p.communicate(timeout=10)
        self.assertEqual(p.returncode, 0, out)
        self.assertIsNone(self.read())

    def test_release_hold_through_gate_then_queued_agent_builds(self):
        # kitfix3: release-staging names the release; after its test build agent-build's trap keeps
        # it head; another agent waits until the kit's unhold.
        tool = [sys.executable, os.path.join(HERE, 'priority-build.py'), '--marker', self.marker]
        self.write('release-staging', 'release094 0.1.82 cut abcdef12 (...); no relink until removed\n')
        self.write('priority-build', 'redfix\n')
        r = self.run_helper('release094', 'true', '--front', '--claim')
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn('kept head', r.stdout)
        self.assertEqual(self.read().splitlines()[0], 'release094')
        # the gate runs; redfix (head before the freeze, not started) and a newcomer wait
        r = self.run_helper('splitframes', self.touch_ran(), '--max-wait', '1')
        self.assertEqual(r.returncode, 75, r.stdout)
        self.assertFalse(self.ran())
        p = self.start('redfix', self.touch_ran())
        time.sleep(1)
        self.assertFalse(self.ran())
        u = subprocess.run(tool + ['unhold', 'release094', '--reason', 'stage + distribution done'],
                           capture_output=True, text=True)
        self.assertEqual(u.returncode, 0, u.stderr)
        self.assertEqual(p.wait(timeout=20), 0)
        self.assertTrue(self.ran())
        self.assertIsNone(self.read())

    def test_dry_run_touches_nothing(self):
        self.write('priority-build', 'alpha\nnext: beta\n')
        before = self.read()
        r = self.run_helper('alpha', self.touch_ran(), '--dry-run')
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertFalse(self.ran())
        self.assertEqual(self.read(), before)
        self.assertIn('would run:', r.stdout)
        self.assertIn('handed on to beta', r.stdout)
        r = self.run_helper('gamma', 'true', '--dry-run')
        self.assertEqual(r.returncode, 75)
        self.assertIn('would wait for priority-build', r.stdout)
        self.assertEqual(self.read(), before)
        self.assertEqual(sorted(os.listdir(self.s)), ['.agent-build.lock', 'priority-build'])

    def test_dry_run_env(self):
        self.write('priority-build', 'alpha\nnext: beta\n')
        self.env['AIRC_BUILD_DRY_RUN'] = '1'
        r = self.run_helper('alpha', self.touch_ran())
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn('DRY RUN', r.stdout)
        self.assertFalse(self.ran())
        self.assertEqual(self.read(), 'alpha\nnext: beta\n')

    def test_self_wrapping_template(self):
        # the pattern the patched templates use: the script re-runs itself under the helper
        script = os.path.join(self.s, 'build.sh')
        with open(script, 'w') as f:
            f.write('#!/bin/bash\nme=alpha\n'
                    'if [[ ${AIRC_BUILD_NAME:-} != "$me" ]]; then\n'
                    '  exec %s --status-dir %s --poll 0.1 "$me" "$me" bash "$0" "$@"\nfi\n'
                    'echo "inner $1"; touch %s/ran; exit 4\n' % (HELPER, self.s, self.s))
        self.write('priority-build', 'alpha\nnext: beta\n')
        r = subprocess.run(['bash', script, 'x.log'], env=self.env, capture_output=True, text=True, timeout=20)
        self.assertEqual(r.returncode, 4, r.stdout)
        self.assertIn('inner x.log', r.stdout)
        self.assertTrue(self.ran())
        self.assertTrue(self.read().startswith('beta\nHanded on by alpha'))

    def test_log_file(self):
        log = os.path.join(self.s, 'b.log')
        r = self.run_helper('alpha', 'echo from-command', '--log', log)
        self.assertEqual(r.returncode, 0)
        with open(log) as f:
            text = f.read()
        self.assertIn('from-command', text)
        self.assertIn('agent-build alpha: done rc=0', text)

    def test_bad_names(self):
        r = subprocess.run([HELPER, '--status-dir', self.s, 'a b', 'w', 'true'], capture_output=True)
        self.assertEqual(r.returncode, 2)
        r = subprocess.run([HELPER, '--status-dir', self.s, 'a', '../w', 'true'], capture_output=True)
        self.assertEqual(r.returncode, 2)
        r = subprocess.run([HELPER, '--status-dir', self.s, 'a', 'w'], capture_output=True)
        self.assertEqual(r.returncode, 2)


if __name__ == '__main__':
    unittest.main()
