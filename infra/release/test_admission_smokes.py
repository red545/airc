"""Release admission, interruptions and paired smoke fixtures, without SSH or a real console."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import smokes


class SmokeAdmission(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.out = self.root / 'out'
        self.plan = self.root / 'plan.json'
        self.groups = self.root / 'groups.tsv'
        self.groups.write_text('mock-group\tgroup-command\n')
        self.args = SimpleNamespace(plan=str(self.plan), tier='tail', out=str(self.out), status=str(self.root),
                                    work='test', release='test', allow=[], groups=str(self.groups),
                                    during_staging=False, load_wait=0)
        self.ready = 'SESSION-READY initial'
        self.probes = []
        self.commands = []
        self.fetches = 0
        self.logs = []
        self.launch_rc = self.fetch_rc = self.idle_rc = 0
        self.row = dict(id='chromium-check', case='check', engine='chromium', kind='nf', script='check',
                        mode='bg', tag='', limit=10, want=1, idle=0, nf_env=[])
        self.rows([self.row])
        for obj, attr, value in [(smokes, 'STATUS', self.root), (smokes.subprocess, 'run', self.remote),
                                 (smokes.time, 'sleep', lambda seconds: None)]:
            p = patch.object(obj, attr, value)
            p.start()
            self.addCleanup(p.stop)

    def rows(self, rows):
        self.plan.write_text(json.dumps(dict(rev='rev', gate=[], tail=rows)))

    def remote(self, argv, **kw):
        cmd = ' '.join(map(str, argv))
        rc, output = 0, ''
        if '--recover' in cmd:
            probe = self.probes.pop(0) if self.probes else self.ready
            if isinstance(probe, Exception):
                raise probe
            rc, output = probe if isinstance(probe, tuple) else (0, probe)
        elif 'mac-helper.sh idle' in cmd:
            rc = self.idle_rc
        elif 'bash infra/release/smokes/' in cmd or 'bash scripts/tests/signin/' in cmd or 'group-command' in cmd:
            self.commands.append(cmd)
            rc = self.launch_rc
        elif argv[0] == 'rsync':
            self.fetches += 1
            if not self.fetch_rc:
                (Path(argv[-1]) / 'log.txt').write_text(self.logs.pop(0) if self.logs else 'PASS one\n')
            rc = self.fetch_rc
        return SimpleNamespace(returncode=rc, stdout=output, stderr='')

    def run_tail(self, expected):
        self.assertEqual(smokes.run(self.args), expected)
        return json.loads((self.root / 'release-tail.json').read_text())

    def uncounted(self):
        state = self.run_tail(75)
        self.assertEqual((state['state'], state['results'], state['reds'], state['critical']), ('yielded', [], [], []))

    def test_outage_and_reachable_but_unusable_console_never_admit(self):
        for result in ((255, ''), subprocess.TimeoutExpired('ssh', 10), (0, ''), (0, 'bad'),
                       (75, 'locked'), (75, 'notification window'), (75, 'previous test app')):
            with self.subTest(result=result):
                self.probes = [result]
                self.uncounted()
                self.assertEqual((self.commands, self.fetches), ([], 0))
        state = self.run_tail(0)
        self.assertEqual([x['verdict'] for x in state['results']], ['PASS'])
        self.assertEqual(len(self.commands), 1)

    def test_lock_refusals_never_fall_through_to_stale_evidence(self):
        self.launch_rc = 75
        self.uncounted()
        self.assertEqual((len(self.commands), self.fetches), (15, 0))

    def test_lost_connection_at_idle_launch_or_fetch(self):
        self.idle_rc = 255
        self.uncounted()
        self.assertEqual(self.commands, [])
        self.idle_rc, self.launch_rc = 0, 255
        self.uncounted()
        self.assertEqual(self.fetches, 0)
        self.launch_rc, self.fetch_rc = 0, 12
        self.uncounted()
        self.assertEqual(self.fetches, 1)

    def test_group_inner_refusal_token_survives_exit_code_translation(self):
        self.rows([dict(self.row, kind='group', id='mock-group', case='mock-group')])
        self.probes = [(75, 'locked')]
        self.uncounted()
        self.assertEqual(self.commands, [])
        self.launch_rc = 1
        self.probes = [self.ready, 'SESSION-READY ' + 'c' * 32]
        self.uncounted()
        # With no refusal, a genuine group red stays red.
        state = self.run_tail(1)
        self.assertEqual(state['reds'], ['mock-group'])

    def test_timing_refused_after_run_does_not_count_or_fetch(self):
        self.rows([dict(self.row, tier='timing')])
        self.probes = [self.ready, (75, 'locked')]
        with patch.object(smokes, 'run_timing', return_value=(75, (True, 1.0, 0))) as timing:
            self.uncounted()
        timing.assert_called_once()
        self.assertEqual(self.fetches, 0)

    def test_occlusion_only_repeats_the_affected_engine_once_and_keeps_both_logs(self):
        cases = json.loads(smokes.CATALOG.read_text())['cases']
        rows = list(smokes.runs(next(c for c in cases if c['id'] == 'agentlights-posted')))
        self.rows(rows)
        clear = 'PASS light\n' * 107
        covered = ('PASS light\n' * 106 + 'FAIL-ENV input-occluded agentlights chromium bundle=org.example.Cover '
                   'layer=0 bounds=10,30,640,480 window=7 point=15,90 active=false key=false target=close\n'
                   'input-occluded end agentlights chromium skipped=1\n')
        self.logs = [covered, clear, covered.replace('window=7 ', 'window=8 ')]
        state = self.run_tail(0)
        self.assertEqual([(r['id'], r['verdict']) for r in state['results']],
                         [(rows[0]['id'], 'SKIP-ENV'), (rows[1]['id'], 'PASS'), (rows[0]['id'], 'SKIP-ENV')])
        self.assertEqual(len(self.commands), 3)
        self.assertEqual(self.commands[0], self.commands[2])
        self.assertEqual(state['reds'], [])
        logs = list((self.out / 'tail').glob('chromium-agentlights-posted*/log.txt'))
        self.assertEqual(len(logs), 2)
        self.assertIn(covered, [p.read_text() for p in logs])

    def test_occluded_gate_row_repeats_once_and_clears(self):
        cases = json.loads(smokes.CATALOG.read_text())['cases']
        row = next(smokes.runs(next(c for c in cases if c['id'] == 'signin-real')))
        self.args.tier = 'gate'
        self.plan.write_text(json.dumps(dict(rev='rev', gate=[row], tail=[])))
        self.logs = ['PASS sign-in\n' * 26 + 'FAIL-ENV input-occluded signin chromium bundle=org.example.Cover '
                     'layer=0 bounds=10,30,640,480 window=7 point=15,90 active=false key=false target=popup\n'
                     'input-occluded end signin chromium skipped=1\n', 'PASS sign-in\n' * 27]
        self.assertEqual(smokes.run(self.args), 0)
        state = json.loads((self.out / 'gate-smokes.json').read_text())
        self.assertEqual([r['verdict'] for r in state['results']], ['SKIP-ENV', 'PASS'])
        self.assertEqual(len(self.commands), 2)
        self.assertEqual(self.commands[0], self.commands[1])
        self.assertEqual(state['reds'], [])

    def test_nonzero_runner_exit_never_excused_by_occlusion(self):
        cases = json.loads(smokes.CATALOG.read_text())['cases']
        row = next(smokes.runs(next(c for c in cases if c['id'] == 'agentlights-posted')))
        self.rows([row])
        self.launch_rc = 1
        self.logs = ['PASS light\n' * 106 + 'FAIL-ENV input-occluded agentlights chromium bundle=org.example.Cover '
                     'layer=0 bounds=10,30,640,480 window=7 point=15,90 active=false key=false target=close\n'
                     'input-occluded end agentlights chromium skipped=1\n']
        state = self.run_tail(1)
        self.assertEqual([r['verdict'] for r in state['results']], ['FAIL'])
        self.assertEqual(state['results'][0]['fails'], ['runner: exit 1'])

    def test_occluded_repeat_can_still_fail(self):
        cases = json.loads(smokes.CATALOG.read_text())['cases']
        row = next(smokes.runs(next(c for c in cases if c['id'] == 'littlearcstage-real')))
        self.rows([row])
        self.logs = ['PASS step\n' * 24 + 'FAIL-ENV input-occluded littlearcstage chromium bundle=org.example.Cover '
                     'layer=0 bounds=10,30,640,480 window=7 point=15,90 active=false key=false target=Window item\n'
                     'input-occluded end littlearcstage chromium skipped=1\n',
                     'PASS step\n' * 24 + 'FAIL real menu assertion\n']
        state = self.run_tail(1)
        self.assertEqual([r['verdict'] for r in state['results']], ['SKIP-ENV', 'FAIL'])
        self.assertEqual(state['reds'], [row['id']])

    def recall_rows(self):
        catalog = json.loads(Path(smokes.CATALOG).read_text())
        return [dict(row, want=1) for case in catalog['cases'] if case.get('data') == 'recall'
                for row in smokes.runs(case)]

    def test_reruns_share_only_the_matching_pair_and_keep_every_attempt(self):
        rows = self.recall_rows()
        self.assertEqual(len(rows), 8)
        self.rows(rows)
        source = self.plan.read_bytes()
        initial = self.run_tail(0)
        self.args.ids = ['agentrecall-posted,agentrecall-relaunch-real']
        self.args.out = str(self.root / 'again')
        # A caller can use the same --out twice. Preserve the plan, state and raw logs.
        history = {}
        all_data, all_logs = set(), set()
        for attempt in range(3):
            if attempt:
                self.assertEqual(smokes.rerun(self.args), 0)
            for path, content in history.items():
                self.assertEqual(path.read_bytes(), content)
            state = json.loads((self.root / 'release-tail.json').read_text())
            self.assertEqual(state['results'], initial['results'])
            self.assertEqual(len(state.get('reruns', [])), attempt * 8)
            self.assertEqual(self.plan.read_bytes(), source)
            records = state['reruns'][-8:] if attempt else state['results']
            out = Path(records[0]['out']) if attempt else self.out
            scopes = {}
            for row, rec, cmd in zip(rows, records, self.commands[-8:]):
                self.assertEqual(rec['id'], row['id'])
                self.assertEqual(rec['verdict'], 'PASS')
                data = cmd.split('DATA=')[1].split()[0]
                name = cmd.split('agents-run.sh ')[1].split()[3]
                key = row['engine'], row['mode']
                self.assertEqual(scopes.setdefault(key, data), data)
                self.assertNotIn(data, all_data)
                self.assertNotIn(name, all_logs)
                all_logs.add(name)
                if attempt:
                    self.assertTrue(data.endswith('-' + rec['data_scope']))
                    self.assertEqual(name, row['id'] + '-' + rec['data_scope'])
                path = out / 'tail' / row['id'] / 'log.txt'
                self.assertEqual(path.read_text(), 'PASS one\n')
                history[path] = path.read_bytes()
            self.assertEqual(len(set(scopes.values())), 4)
            all_data.update(scopes.values())
            if attempt:
                for path in (out / 'rerun-plan.json', out / 'rerun-smokes.json', out / 'smokes.log'):
                    history[path] = path.read_bytes()
        self.assertEqual(len(self.commands), 24)

    def test_relaunch_only_gets_its_seed_even_across_tiers(self):
        rows = self.recall_rows()
        follow = next(r for r in rows if r['id'] == 'webkit-agentrecall-relaunch-real')
        seed = next(r for r in rows if r['id'] == 'webkit-agentrecall-real')
        remaining = [row for row in rows if row != seed]
        pair = smokes.rerun_rows(dict(gate=[seed], tail=remaining), [follow])
        self.assertEqual([r['id'] for r in pair], [seed['id'], follow['id']])
        self.assertEqual(pair[0]['data_scope'], pair[1]['data_scope'])
        with self.assertRaisesRegex(ValueError, 'needs its seed'):
            smokes.rerun_rows(dict(gate=[], tail=remaining), [follow])

    def test_partial_pair_does_not_clear_a_blocker_or_reuse_a_seed(self):
        rows = [r for r in self.recall_rows() if r['mode'] == 'posted' and r['engine'] == 'chromium']
        self.rows(rows)
        self.run_tail(0)
        self.args.ids = [rows[1]['id']]
        # Reuse the original output root. A refusal after the seed keeps the ungraded partial run.
        self.probes = [self.ready, (75, 'locked')]
        self.assertEqual(smokes.rerun(self.args), 75)
        partial = next(self.out.glob('rerun-*/rerun-smokes.json'))
        state = json.loads(partial.read_text())
        self.assertEqual([r['id'] for r in state['results']], [rows[0]['id']])
        self.assertFalse(json.loads((self.root / 'release-tail.json').read_text()).get('reruns'))
        self.assertEqual(smokes.rerun(self.args), 0)
        reruns = json.loads((self.root / 'release-tail.json').read_text())['reruns']
        self.assertEqual(len(reruns), 2)
        self.assertNotEqual(state['results'][0]['data_scope'], reruns[0]['data_scope'])
        self.assertEqual(json.loads(partial.read_text()), state)

    def test_outage_mid_seed_starts_fresh_then_resumes_same_pair_after_lock(self):
        rows = [r for r in self.recall_rows() if r['mode'] == 'real' and r['engine'] == 'webkit']
        self.rows(rows)
        self.fetch_rc = 12
        self.uncounted()
        self.fetch_rc = 0
        self.probes = [self.ready, (75, 'locked')]
        paused = self.run_tail(75)
        self.assertEqual(len(paused['results']), 1)
        scope = paused['results'][0]['data_scope']
        rebuilt = smokes.results_from_log(self.out / 'smokes.log', rows)
        self.assertEqual(rebuilt[0]['data_scope'], scope)
        state = self.run_tail(0)
        self.assertEqual([x['data_scope'] for x in state['results']], [scope, scope])
        first, retry, follow = [cmd.split('DATA=')[1].split()[0] for cmd in self.commands]
        self.assertNotEqual(first, retry)
        self.assertEqual(retry, follow)


if __name__ == '__main__':
    unittest.main()
