"""Exercise the same shell fragment used on both machines with a deterministic curl."""
import ast
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SOURCE = Path(__file__).parent / 'templates' / 'verify-relproxy.py'
SCRIPT = next(ast.literal_eval(node.value) for node in ast.parse(SOURCE.read_text()).body
              if isinstance(node, ast.Assign) and getattr(node.targets[0], 'id', '') == 'script')
FAKE = r'''#!/bin/bash
set -eu
dest=
while [[ $# -gt 0 ]]; do
    case "$1" in
        -o) dest=$2; shift ;;
        -D) headers=$2; shift ;;
    esac
    shift
done
if [[ $dest == *.range ]]; then
    echo "Content-Range: bytes 1000-2023/4096" > "$headers"
    head -c 1024 /dev/zero > "$dest"
    echo "206 peer 1024"
    exit 0
fi
phase=full
if [[ $dest == /dev/null ]]; then phase=after-range; fi
echo "$phase" >> calls
if [[ $phase == "$PHASE" && $(grep -c "^$phase$" calls) -le $FAILURES ]]; then
    head -c 128 /dev/zero > "$dest"
    echo "$STATUS peer 128 35 0.1"
    exit "$RC"
fi
head -c 4096 /dev/zero > "$dest"
echo "200 peer 4096 1 0.1"
'''


class Relproxy(unittest.TestCase):
    def run_case(self, phase, failures=1, rc=28, status=200):
        with tempfile.TemporaryDirectory() as d:
            for name, body in [('curl', FAKE), ('sleep', '#!/bin/bash\nexit 0\n')]:
                path = Path(d, name)
                path.write_text(body)
                path.chmod(0o755)
            env = dict(os.environ, PATH=d + ':' + os.environ['PATH'], PHASE=phase,
                       FAILURES=str(failures), RC=str(rc), STATUS=str(status))
            result = subprocess.run(['bash', '-c', SCRIPT, 'test', 'https://example.com/file', 'body'],
                                    cwd=d, env=env, text=True, capture_output=True)
            self.assertFalse(list(Path(d).glob('body*')))
            return result, Path(d, 'calls').read_text().splitlines().count(phase)

    def test_partial_timeout_restarts_both_kinds_of_full_get(self):
        for phase in ('full', 'after-range'):
            with self.subTest(phase=phase):
                result, calls = self.run_case(phase)
                self.assertEqual((result.returncode, calls), (0, 2), result.stderr)
                self.assertIn('rc=28 status=200 bytes=128', result.stderr)
                self.assertIn('RANGE-BYTES-OK', result.stdout)
                self.assertEqual(result.stdout.splitlines()[-1], '200 peer 4096')

    def test_exhaustion_or_other_failure_remains_red(self):
        for rc, status, calls in ((28, 200, 3), (28, 206, 1), (18, 200, 1), (28, 503, 1)):
            with self.subTest(rc=rc, status=status):
                result, actual = self.run_case('after-range', failures=4, rc=rc, status=status)
                self.assertEqual((result.returncode, actual), (rc, calls), result.stderr)


if __name__ == '__main__':
    unittest.main()
