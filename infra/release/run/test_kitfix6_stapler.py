#!/usr/bin/env python3
"""kitfix6: `stapler validate` retries exactly Error 68 (Apple ticket-delivery 503), bounded; other failures fail at once."""
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def fake_xcrun(d, script):
    """xcrun that answers from a counter: script = list of (rc, text) per call, last one repeats."""
    b = Path(d) / 'bin'; b.mkdir(exist_ok=True)
    cases = '\n'.join(f'  {i}) echo "{t}"; exit {rc};;' for i, (rc, t) in enumerate(script[:-1]))
    rc, t = script[-1]
    (b / 'xcrun').write_text(f'''#!/bin/bash
n=$(cat {d}/n 2>/dev/null || echo 0); echo $((n + 1)) > {d}/n
case $n in
{cases}
  *) echo "{t}"; exit {rc};;
esac
''')
    (b / 'xcrun').chmod(0o755)
    (b / 'sleep').write_text('#!/bin/bash\nexit 0\n'); (b / 'sleep').chmod(0o755)
    return dict(os.environ, PATH=f'{b}:{os.environ["PATH"]}', AIRC_STAPLER_RETRY_EVERY='120', AIRC_STAPLER_RETRY_S='360')


E68 = (68, 'CloudKit Status Code: 503\nThe validate action failed! Error 68.')
OK = (0, 'The validate action worked!')
OTHER = (65, 'The validate action failed! Error 65.')


def bash_fn(path):
    s = Path(path).read_text()
    return re.search(r'^stapler_validate\(\) \{.*?^\}\n', s, re.S | re.M).group(0)


class Stapler(unittest.TestCase):
    def run_bash(self, src, script):
        with tempfile.TemporaryDirectory() as d:
            env = fake_xcrun(d, script)
            r = subprocess.run(['bash', '-c', 'set -euo pipefail\n' + bash_fn(src) + 'stapler_validate /x/Airc.app; echo AFTER'],
                               env=env, capture_output=True, text=True)
            return r, int(Path(d, 'n').read_text())

    def test_bash_copies(self):
        for src in (ROOT / 'scripts/release/qualify.sh', HERE / 'templates/delta-proof.sh'):
            with self.subTest(src=src.name):
                r, n = self.run_bash(src, [E68, E68, OK])
                self.assertEqual((r.returncode, n), (0, 3)); self.assertIn('AFTER', r.stdout)
                r, n = self.run_bash(src, [OTHER])
                self.assertEqual((r.returncode, n), (65, 1)); self.assertNotIn('AFTER', r.stdout)
                r, n = self.run_bash(src, [E68])                              # 360 s / 120 s: 3 retries, then fail
                self.assertEqual((r.returncode, n), (68, 4)); self.assertIn('giving up', r.stdout)
        self.assertEqual(Path(ROOT / 'scripts/release/qualify.sh').read_text().count('xcrun stapler validate'), 1)   # only inside the function
        self.assertEqual((HERE / 'templates/delta-proof.sh').read_text().count('xcrun stapler validate'), 1)

    def test_python_copies(self):
        for name in ('continuity-proof.py', 'update-proof.py'):
            src = (HERE / 'templates' / name).read_text()
            fn = re.search(r'^def stapler_validate\(.*?(?=^\S)', src, re.S | re.M).group(0)
            self.assertNotIn("['xcrun','stapler','validate',str(app)],check=True", src)
            for script, want_rc, want_n in (([E68, OK], 0, 2), ([OTHER], 1, 1), ([E68], 1, 4)):
                with self.subTest(name=name, script=script[0][0]), tempfile.TemporaryDirectory() as d:
                    env = fake_xcrun(d, script)
                    prog = ('import os,subprocess,sys,time\ntime.sleep=lambda s: None\n' + fn +
                            'try:\n    stapler_validate("/x/Airc.app")\nexcept subprocess.CalledProcessError:\n    sys.exit(1)\n')
                    r = subprocess.run(['python3', '-c', prog], env=env, capture_output=True, text=True)
                    self.assertEqual((r.returncode, int(Path(d, 'n').read_text())), (want_rc, want_n), r.stderr)
                    self.assertEqual(r.stdout, '')                         # continuity-proof's stdout is its JSON

    def test_wkrules_bundle_retries_error_68_only(self):
        src = (HERE / 'templates/wkrules-bundle.py').read_text()
        self.assertIn('validate action failed! Error 68', src)
        self.assertIn('timeout=3000', src)


    def test_stage_moves_a_failed_stage_aside_before_the_holder(self):
        src = (HERE / 'templates/stage.py').read_text()
        i, j = src.index('stable-stage.failed-$b'), src.index('holder="""')
        self.assertLess(i, j)
        self.assertIn('if [ -d .release-running ]; then echo ACTIVE; exit 0; fi', src)
        self.assertNotIn('rm -rf', src[src.index('kitfix6 (release107): a stage that failed'):j])


if __name__ == '__main__':
    unittest.main()
