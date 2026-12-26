#!/usr/bin/env python3
"""kitfix6: a tail that yields to another release's staging keeps its results and resumes (no reset to 0)."""
import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import smokes  # noqa: E402


def row(i):
    return dict(id=f'chromium-c{i}', case=f'c{i}', engine='chromium', script=f'c{i}', mode='bg', tag='', kind='nf',
                want=1, idle=0, seconds=1, limit=60, nf_env=[], tier=None)


class TailResume(unittest.TestCase):
    def go(self, d, rows, staging_after):
        """Run the tail; release-staging appears once `staging_after` rows ran. Returns (rc, state, launched ids)."""
        launched = []
        out = Path(d) / 'out'

        def fake_run(cmd, *a, **k):
            c = cmd if isinstance(cmd, str) else ' '.join(map(str, cmd))
            if 'bash infra/release/smokes/nf-check.sh' in c:
                launched.append(c.split()[-1])
                if len(launched) >= staging_after:
                    (Path(d) / 'release-staging').write_text('release999 x\n')
            if c.startswith('rsync'):
                name = c.split('smoke/')[1].split('/')[0]
                dd = out / 'tail' / name; dd.mkdir(parents=True, exist_ok=True)
                (dd / 'log.txt').write_text('PASS one\n')
            return SimpleNamespace(returncode=0, stdout='SESSION-READY initial' if '--recover' in c else '', stderr='')
        plan = Path(d) / 'plan.json'
        plan.write_text(json.dumps(dict(rev='r1', gate=[], tail=rows, allow=[])))
        args = SimpleNamespace(plan=str(plan), tier='tail', out=str(out), work='release900', release='9.9.9', allow=None,
                               groups=None, during_staging=False, load_wait=0)
        with mock.patch.object(smokes, 'STATUS', Path(d)), mock.patch.object(smokes.subprocess, 'run', fake_run), \
                mock.patch.object(smokes, 'held', lambda *a: False), \
                mock.patch.object(smokes, 'standing_rulings', lambda: []), mock.patch.object(smokes, 'env_skips', lambda: []):
            rc = smokes.run(args)
        return rc, json.loads((Path(d) / 'release-tail.json').read_text()), launched

    def test_yield_keeps_results_and_resume_runs_only_the_rest(self):
        rows = [row(i) for i in range(5)]
        with tempfile.TemporaryDirectory() as d:
            rc, s, launched = self.go(d, rows, staging_after=2)
            self.assertEqual(rc, 75)
            self.assertEqual((s['state'], len(s['results'])), ('yielded', 2))
            started = s['started']
            # a restart while staging still exists yields again WITHOUT losing the two results
            rc, s, launched = self.go(d, rows, staging_after=99)
            self.assertEqual((rc, s['state'], len(s['results']), launched), (75, 'yielded', 2, []))
            (Path(d) / 'release-staging').unlink()
            rc, s, launched = self.go(d, rows, staging_after=99)
            self.assertEqual(rc, 0)
            self.assertEqual(s['state'], 'complete')
            self.assertEqual(s['started'], started)
            self.assertEqual([x['id'] for x in s['results']], [r['id'] for r in rows])
            self.assertEqual(launched, ['chromium-c2', 'chromium-c3', 'chromium-c4'])
            self.assertEqual(len(s['resumed']), 2)

    def test_reset_file_is_rebuilt_from_smokes_log(self):
        rows = [row(i) for i in range(3)] + [dict(id='g-group', case='g-group', engine='chromium', script='g', mode='group',
                                                  tag='', kind='group', want=1, idle=0, tier=None)]
        with tempfile.TemporaryDirectory() as d:
            out = Path(d) / 'out'; out.mkdir()
            (out / 'smokes.log').write_text(
                '2026-12-15T10:44:04Z smoke tail chromium c0 bg: PASS 246 (want >= 199 = 200 - 1 allowed) FAIL 4 ALLOWED 1 rc 0 [idle 2048 s after 0 s] [load 5.51/3.87] -> FAIL CRITICAL\n'
                'noise\n'
                '2026-12-15T10:49:15Z smoke tail chromium c1 bg: PASS 35 (want >= 1) FAIL 0 rc 0 [idle] [load 6/7] -> PASS\n'
                '2026-12-15T17:44:45Z smoke tail group g-group: rc 1 -> FAIL\n'
                '2026-12-15T17:44:46Z tail yields to release-staging\n')
            # what an older smokes.py left after a restart: yielded, 0 results
            (Path(d) / 'release-tail.json').write_text(json.dumps(dict(tier='tail', rev='r1', work='release900', release='9.9.9',
                                                                      started='T0', state='yielded', results=[], reds=[], critical=[])))
            got = smokes.results_from_log(out / 'smokes.log', rows)
            self.assertEqual([(x['id'], x['verdict'], x.get('critical')) for x in got],
                             [('chromium-c0', 'FAIL', True), ('chromium-c1', 'PASS', False), ('g-group', 'FAIL', None)])
            rc, s, launched = self.go(d, rows[:3], staging_after=99)
            self.assertEqual(launched, ['chromium-c2'])
            self.assertEqual((s['started'], s['state'], s['reds'], s['critical']), ('T0', 'red', ['chromium-c0'], ['chromium-c0']))

    def test_blockers_rebuild_an_emptied_file_from_its_log(self):
        rows = [row(0)]
        with tempfile.TemporaryDirectory() as d:
            out = Path(d) / 'out'; out.mkdir(); plan = Path(d) / 'plan.json'
            plan.write_text(json.dumps(dict(rev='r1', gate=[], tail=rows)))
            (out / 'smokes.log').write_text('2026-12-15T10:44:04Z smoke tail chromium c0 bg: PASS 1 (want >= 1) FAIL 2 rc 0 [i] [l] -> FAIL\n')
            (Path(d) / 'release-tail.json').write_text(json.dumps(dict(release='9.9.9', started='T0', state='yielded', results=[],
                                                                      out=str(out), plan=str(plan))))
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = smokes.blockers(SimpleNamespace(status=d))
            self.assertEqual(rc, 1)
            self.assertIn("tail red: ['chromium-c0']", buf.getvalue())
            self.assertIn('rebuilt from', buf.getvalue())

    def test_other_release_unfinished_tail_is_kept_as_evidence(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / 'release-tail.json').write_text(json.dumps(dict(tier='tail', rev='r0', work='release899', release='9.9.8',
                                                                      started='T0', state='yielded', results=[dict(id='x', verdict='PASS')])))
            rc, s, launched = self.go(d, [row(0)], staging_after=99)
            self.assertEqual((rc, s['release'], len(launched)), (0, '9.9.9', 1))
            kept = json.loads((Path(d) / 'release-tails' / '9.9.8.unfinished.json').read_text())
            self.assertEqual((kept['state'], kept['superseded_by'], len(kept['results'])), ('yielded', '9.9.9', 1))
            self.assertFalse((Path(d) / 'release-tails' / '9.9.8.json').exists())

    def test_tail_unit_waits_out_every_yield(self):
        src = (Path(__file__).resolve().parent / 'run/templates/tail-unit.sh').read_text()
        self.assertNotIn('seq 1 12', src)
        self.assertIn('while [[ -e $s/release-staging ]]; do sleep 60; done', src)


if __name__ == '__main__':
    unittest.main()
