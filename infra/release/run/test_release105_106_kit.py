# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""Release kit fixes from release104-106 (kitfix5b), on dry folders and synthetic gate runs (no Mac, no network):
- a post-freeze `kit.py render --force` uses origin/main's kit and puts the freeze fills back;
- `freeze.sh --refreeze` = NOTES_BASE (the notes' cut) + KIT_SKIP_NOTES=1; the tooling tree is detached at the cut;
- kitlib gate-env / chain-stop-class: stops handled under a standing ruling or a kit.json self_rules kind post an FYI,
  every other stop an ASK; gate-retry.sh runs dev and counted retries (moves attempts aside, refuses never-launched);
- the chain waits for a resume unit and resume-from-stage.sh restarts it; a CANCELED identity deployment is followed by
  a site-identical descendant's.
Run: python3 -m unittest infra/release/run/test_release105_106_kit.py"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import kit  # noqa: E402
import kitlib  # noqa: E402
from test_kit import sample  # noqa: E402

RULINGS = json.loads((HERE.parent / 'standing-rulings.json').read_text())
OSA = "TimeoutExpired(['/usr/bin/osascript', '-l', 'JavaScript', '/tmp/w/infra/release/fast-window-state.js', '4242', 'hover'], 5)"
LEAD = 'lead 2026-12-15T01:56:59Z: self-rule, up to 3 counted attempts'


def run_dir(base: Path, name: str, outcome: str, engine: str = 'webkit', crash: bool = False) -> Path:
    """A fast-gate run folder like run-gate.py + gate-verdict.py leave it. outcome: GO | timeout (pipreturn-rapid hard
    timeout, 0 FAIL, PiP waits 3 s) | pipfail (pipreturn-rapid FAIL line) | osascript (release-fast fast-window-state
    timeout, app idle) | nolaunch | unc (UserNotificationCenter alert)."""
    d = base / name
    d.mkdir(parents=True)
    (d / 'runner.log').write_text('FileExistsError: build/alert-watch-release001\n' if outcome == 'nolaunch' else '@@LOCKED@@\nRUN\n')
    if outcome == 'GO':
        (d / 'verdict.json').write_text(json.dumps({'verdict': 'GO', 'problems': [], 'crash_reports': []}))
        return d
    script = 'release-fast' if outcome == 'osascript' else 'pipreturn-rapid'
    probs = ['runner exit 1', 'state FAIL', '3 cases, not 9', f'{engine}/{script} FAIL', f"{engine}/{script} exit {{'4242': 15}}"]
    if outcome == 'unc':
        probs.append('UserNotificationCenter alert')
    (d / 'verdict.json').write_text(json.dumps({'verdict': 'STOP', 'problems': probs, 'crash_reports': ['x.ips'] if crash else []}))
    c = d / f'{engine}-{script}'
    c.mkdir()
    err = {'timeout': 'Case/global hard timeout (75 s)', 'pipfail': "RuntimeError('Raw assertion failure or skipped gate')",
           'osascript': OSA, 'unc': 'Case/global hard timeout (75 s)', 'nolaunch': 'x'}[outcome]
    (c / 'result.json').write_text(json.dumps({'error': err}))
    log = '[snapshot] PASS pipreturn: rapid 1\n'
    if outcome == 'pipfail':
        log += "[snapshot] FAIL pipreturn: rapid 2: the reopen during the close is answered requested (already)\n"
    (c / 'log.txt').write_text(log)
    (c / 'stderr.txt').write_text('open runs after waiting 3.10 s\nopen runs after waiting 3.62 s\n')
    (c / 'watchdog-sample-1.txt').write_text('    866 __CFRunLoopServiceMachPort  (in CoreFoundation)\n'
                                             '      866 mach_msg2_internal  (in libsystem_kernel.dylib)\n')
    return d


def rendered(d: str, **extra) -> Path:
    out = Path(d) / 'release900'
    out.mkdir()
    k = sample(out)
    k.update(extra)
    (out / 'kit.json').write_text(json.dumps(k))
    assert kit.render(out) == 0
    return out


def stub_bin(d: Path) -> dict:
    b = d / 'bin'
    b.mkdir()
    (b / 'ssh').write_text('#!/bin/bash\nexit 0\n')
    (b / 'systemctl').write_text('#!/bin/bash\nexit 3\n')          # every unit inactive
    (b / 'systemd-run').write_text('#!/bin/bash\necho "systemd-run $*" >> "$STUB_LOG"\n')
    for f in b.iterdir():
        f.chmod(0o755)
    return dict(os.environ, PATH=f'{b}:{os.environ["PATH"]}', STUB_LOG=str(d / 'stub.log'))


def git(cwd, *a):
    return subprocess.run(['git', '-C', str(cwd), *a], check=True, capture_output=True, text=True,
                          env=dict(os.environ, GIT_AUTHOR_NAME='t', GIT_AUTHOR_EMAIL='t@example.com',
                                   GIT_COMMITTER_NAME='t', GIT_COMMITTER_EMAIL='t@example.com')).stdout.strip()


def commit(repo: Path, path: str, text: str, msg: str) -> str:
    p = repo / path
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text)
    git(repo, 'add', path)
    git(repo, 'commit', '-q', '-m', msg)
    return git(repo, 'rev-parse', 'HEAD')


class GateEnv(unittest.TestCase):
    def cls(self, outcome, kitj=None, attempt=None, name='dev001', **kw):
        with tempfile.TemporaryDirectory() as d:
            return kitlib.gate_env(run_dir(Path(d), name, outcome, **kw), kitj or {}, RULINGS, attempt)

    def test_standing_pipreturn_timeout_is_self(self):
        ok, why = self.cls('timeout')
        self.assertTrue(ok, why)
        self.assertIn('standing pipreturn-rapid', why)
        self.assertIn('2026-12-13T18:56Z', why)

    def test_lifted_standing_ruling_is_red(self):
        lifted = json.loads(json.dumps(RULINGS))
        for e in lifted['fast_gate']:
            e['lifted'] = 'lead 2026-12-20T00:00Z: buildmac rebooted'
        with tempfile.TemporaryDirectory() as d:
            ok, why = kitlib.gate_env(run_dir(Path(d), 'dev001', 'timeout'), {}, lifted)
        self.assertFalse(ok, why)

    def test_never_self(self):
        for outcome, kw in (('timeout', {'crash': True}), ('nolaunch', {}), ('unc', {}), ('pipfail', {})):
            ok, why = self.cls(outcome, **kw)
            self.assertFalse(ok, (outcome, why))
            self.assertTrue(why.startswith('RED'), why)

    def test_osascript_needs_the_self_rule_and_counts_attempts(self):
        self.assertFalse(self.cls('osascript', name='gate')[0])
        k = {'self_rules': {'osascript-window-state': {'ruling': LEAD, 'max': 3}}}
        ok, why = self.cls('osascript', k, attempt=3, name='gate')
        self.assertTrue(ok, why)
        self.assertIn('osascript-window-state (lead 2026-12-15T01:56:59Z', why)
        ok, why = self.cls('osascript', k, attempt=4, name='gate')
        self.assertFalse(ok)
        self.assertIn('allows 3', why)

    def test_pipreturn_exempt_only_for_dev_runs(self):
        k = {'self_rules': {'pipreturn-exempt': 'brief release106 2026-12-15: cut-only exemption'}}
        self.assertTrue(self.cls('pipfail', k)[0])
        self.assertFalse(self.cls('pipfail', k, name='gate')[0])
        self.assertFalse(self.cls('pipfail', k, crash=True)[0])

    def test_self_rules_are_checked(self):
        with self.assertRaises(kitlib.KitError):
            kitlib.self_rules({'self_rules': {'osascript': LEAD}})
        with self.assertRaises(kitlib.KitError):
            kitlib.self_rules({'self_rules': {'osascript-window-state': 'fine by me'}})
        self.assertEqual(kitlib.self_rules({'self_rules': {'prev-gate-reds': 'lead 2026-12-15T07:15Z: x'}})['prev-gate-reds']['max'], None)


T = '2026-12-15T08:'


class ChainStopClass(unittest.TestCase):
    NO_UI = "after-gate ended without 'ui checks done' (gate, stage or signed checks red)"

    def c(self, log, kitj=None, reason=None, prev=None):
        return kitlib.chain_stop_class(reason or self.NO_UI, '\n'.join(log) + '\n', kitj or {}, prev)

    def test_dev_stop(self):
        base = [f'{T}26:36Z dev001 runner rc 0', f'{T}26:36Z dev001 STOP']
        self.assertTrue(self.c(base + [f'{T}26:37Z gate-env dev001: SELF dev001: webkit/pipreturn-rapid hard timeout - under x'])[0])
        self.assertFalse(self.c(base + [f'{T}26:37Z gate-env dev001: RED webkit/pipreturn-rapid: boom'])[0])
        self.assertFalse(self.c(base)[0])                                                     # not classified
        self.assertFalse(self.c([f'{T}20:00Z gate-env dev001: SELF old'] + base)[0])          # stale classification
        self.assertFalse(self.c(base + [f'{T}26:37Z gate-env dev001: kitlib gate-env: [Errno 2]'])[0])

    def test_counted_attempts(self):
        log = [f'{T}35:20Z release001 STOP', f'{T}35:21Z gate-env release001: SELF gate: osascript - under y']
        self.assertFalse(self.c(log)[0])                                    # counted_attempts 1: no retry left
        self.assertTrue(self.c(log, {'counted_attempts': 3})[0])
        log3 = log + [f'{T}36:29Z release001 attempt 2 STOP', f'{T}36:30Z gate-env release001: SELF gate: osascript',
                      f'{T}38:29Z release001 attempt 3 STOP', f'{T}38:30Z gate-env release001: SELF gate: osascript']
        self.assertFalse(self.c(log3, {'counted_attempts': 3})[0])
        inv = log + [f'{T}36:00Z note: (gate-retry: counted attempt 2 INVALID (never launched: no @@LOCKED@@))']
        ok, why = self.c(inv, {'counted_attempts': 3})
        self.assertFalse(ok)
        self.assertIn('INVALID', why)

    def test_prelive_linkpaint(self):
        r = 'prelive-linkpaint-chromium.exit = 1'
        k = {'self_rules': {'prelive-linkpaint-abba': 'lead 2026-12-13T23:50Z: ABBA mean <= +0.15 s'}}
        one = [f'{T}02:42Z prelive linkpaint chromium rc 1: ']
        self.assertTrue(self.c(one, k, r)[0])
        self.assertFalse(self.c(one, {}, r)[0])
        self.assertFalse(self.c(one + [f'{T}16:32Z prelive linkpaint chromium rc 1: '], k, r)[0])

    def test_prev_gate_reds(self):
        k = {'self_rules': {'prev-gate-reds': 'brief release106 2026-12-15: reds also red in the 0.1.92 gate are pre-existing'}}
        prev = f"{T}00:00Z gate smokes rc 1: {T}00:00Z gate smokes red: 45 launches; reds ['chromium-cbfocus-tfg-A', 'chromium-devtools'] critical []\n"
        log = [f'{T}39:24Z release001 GO', f"{T}58:06Z gate smokes rc 1: {T}58:06Z gate smokes red: 17 launches in 18.7 min; reds ['chromium-cbfocus-tfg-A'] critical []"]
        self.assertTrue(self.c(log, k, prev=prev)[0])
        self.assertTrue(self.c(log, k, 'gate smokes rc 1', prev)[0])
        self.assertFalse(self.c(log, {}, prev=prev)[0])
        self.assertFalse(self.c(log, k, prev=None)[0])
        new = log[:1] + [f"{T}58:06Z gate smokes rc 1: {T}58:06Z gate smokes red: x; reds ['chromium-cbfocus-tfg-A', 'webkit-new'] critical []"]
        self.assertFalse(self.c(new, k, prev=prev)[0])
        crit = log[:1] + [f"{T}58:06Z gate smokes rc 1: {T}58:06Z gate smokes red: x; reds ['chromium-cbfocus-tfg-A'] critical ['chromium-cbfocus-tfg-A']"]
        self.assertFalse(self.c(crit, k, prev=prev)[0])

    def test_anything_else_asks(self):
        self.assertFalse(self.c([], {}, 'new crash/hang reports since the freeze: x.ips')[0])
        self.assertFalse(self.c([], {}, 'stage.exit = 1')[0])


class ChainPosts(unittest.TestCase):
    """The rendered chain, end to end in a dry folder: stop() posts FYI or ASK by the classification."""

    def run_chain(self, log_lines, **extra):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d, **extra)
            (out / 'pipeline.log').write_text('\n'.join(log_lines) + '\n')
            r = subprocess.run(['bash', str(out / 'release-chain.sh')], env=stub_bin(Path(d)), capture_output=True, text=True, timeout=60)
            self.assertEqual(r.returncode, 1, r.stderr)
            return (out / 'dry-queue.md').read_text(), (out / 'pipeline.log').read_text()

    def test_self_handled_gate_stop_is_fyi(self):
        q, log = self.run_chain([f'{T}26:36Z dev001 STOP', f'{T}26:37Z gate-env dev001: SELF dev001: webkit/pipreturn-rapid hard timeout - under standing pipreturn-rapid (lead 2026-12-13T18:56Z)'])
        self.assertRegex(q, r'## release900 \S+Z: FYI chain stopped before the next step, self-handled under a standing ruling')
        self.assertIn('lead 2026-12-13T18:56Z', q)
        self.assertNotIn('@lead', q)
        self.assertNotIn('ASK', q)
        self.assertIn('chain: STOP self-handled:', log)

    def test_genuine_red_still_asks(self):
        q, _ = self.run_chain([f'{T}26:36Z dev001 STOP', f'{T}26:37Z gate-env dev001: RED webkit/release-fast: FAIL lines'])
        self.assertRegex(q, r"## release900 \S+Z: ASK chain stopped before the next step: after-gate ended without 'ui checks done'")
        self.assertIn('@lead', q)


class GateRetry(unittest.TestCase):
    FAKE_RUN = '''import json, shutil, sys
from pathlib import Path
out = Path(__file__).parent
q = json.loads((out / 'outcomes.json').read_text()); o = q.pop(0); (out / 'outcomes.json').write_text(json.dumps(q))
run = sys.argv[1]
dest = out / ('gate' if run == 'release001' else 'gate-development/' + run)
assert not dest.exists(), 'Never overwrite an attempt'
dest.parent.mkdir(exist_ok=True)
shutil.copytree(out / 'fixtures' / o, dest)
print((dest / 'runner.log').read_text())
'''

    def setup(self, d, outcomes, **extra):
        out = rendered(d, **extra)
        (out / 'pipeline.log').write_text(f'{T}00:00Z markers clear; gate pipeline start\n')
        for o in ('GO', 'timeout', 'osascript', 'pipfail', 'nolaunch'):
            run_dir(out / 'fixtures', o, o)
        (out / 'outcomes.json').write_text(json.dumps(outcomes))
        (out / 'run-gate.py').write_text(self.FAKE_RUN)
        (out / 'gate-verdict.py').write_text('import sys\n')
        # gate-retry reads the standing rulings from the tooling tree: point the rendered script at this checkout's.
        gr = out / 'gate-retry.sh'
        gr.write_text(gr.read_text().replace(sample(out)['paths']['TREE'], str(HERE.parents[2])))
        return out

    def go(self, out, *args, env=None):
        return subprocess.run(['bash', str(out / 'gate-retry.sh'), 'run', *args], env=env, capture_output=True, text=True, timeout=120)

    def test_dev_retries_then_counted_attempts(self):
        with tempfile.TemporaryDirectory() as d:
            k = {'counted_attempts': 3, 'self_rules': {'osascript-window-state': {'ruling': LEAD, 'max': 3}}}
            out = self.setup(d, ['timeout', 'GO', 'osascript', 'GO'], **k)
            # the pipeline's own counted attempt 1 already stopped (osascript, SELF)
            run_dir(out, 'gate', 'osascript')
            (out / 'gate-driver.log').write_text('@@LOCKED@@\n')
            r = self.go(out, 'dev002', 'dev003', env=stub_bin(Path(d)))
            log = (out / 'pipeline.log').read_text()
            self.assertEqual(r.returncode, 0, log + r.stderr)
            self.assertRegex(log, r'Z dev002 STOP\n\S+Z gate-env dev002: SELF ')
            self.assertRegex(log, r'Z dev003 GO\n')
            self.assertRegex(log, r'Z release001 attempt 2 STOP\n\S+Z gate-env release001: SELF gate: webkit/release-fast osascript')
            self.assertRegex(log, r'\n\S+Z release001 GO\n')
            for a in ('gate-attempt1', 'gate-attempt1-driver.log', 'gate-attempt2'):
                self.assertTrue((out / a).exists(), a)
            self.assertIn('"verdict": "GO"', (out / 'gate/verdict.json').read_text())

    def test_red_dev_stop_and_never_launched_attempt(self):
        with tempfile.TemporaryDirectory() as d:
            out = self.setup(d, ['pipfail'])
            r = self.go(out, 'dev002', env=stub_bin(Path(d)))
            log = (out / 'pipeline.log').read_text()
            self.assertEqual(r.returncode, 1)
            self.assertRegex(log, r'gate-env dev002: RED webkit/pipreturn-rapid')
            self.assertFalse(kitlib.chain_stop_class(ChainStopClass.NO_UI, log, {})[0])
        with tempfile.TemporaryDirectory() as d:
            out = self.setup(d, ['nolaunch'], counted_attempts=3)
            r = self.go(out, env=stub_bin(Path(d)))
            log = (out / 'pipeline.log').read_text()
            self.assertEqual(r.returncode, 1)
            self.assertIn('INVALID (never launched', log)
            self.assertTrue((out / 'gate-attempt1-INVALID').is_dir())

    def test_refusal_after_handshake_does_not_spend_counted_attempt(self):
        with tempfile.TemporaryDirectory() as d:
            out = self.setup(d, ['GO'])
            env = stub_bin(Path(d))
            (out / 'run-gate.py').write_text("print('@@LOCKED@@')\nraise SystemExit(75)\n")
            self.assertEqual(self.go(out, env=env).returncode, 75)
            self.assertIn('UI lock refused, uncounted', (out / 'pipeline.log').read_text())
            self.assertFalse(list(out.glob('gate-attempt*')))
            (out / 'run-gate.py').write_text(self.FAKE_RUN)
            self.assertEqual(self.go(out, env=env).returncode, 0)
            self.assertIn('release001 GO', (out / 'pipeline.log').read_text())

    def test_no_counted_retry_beyond_counted_attempts(self):
        with tempfile.TemporaryDirectory() as d:
            out = self.setup(d, ['GO'])
            run_dir(out, 'gate', 'osascript')
            r = self.go(out, env=stub_bin(Path(d)))
            self.assertEqual(r.returncode, 1)
            self.assertIn('exceed kit.json counted_attempts 1', (out / 'pipeline.log').read_text())
            self.assertEqual(json.loads((out / 'outcomes.json').read_text()), ['GO'])   # never ran


class RenderFromMain(unittest.TestCase):
    def setUp(self):
        self.saved = kit.fetch_origin, kit.kit_diff_main
        kit.fetch_origin = lambda *a, **k: None

    def tearDown(self):
        kit.fetch_origin, kit.kit_diff_main = self.saved

    def frozen(self, d):
        out = rendered(d)
        (out / 'plan.json').write_text(json.dumps({'gate': [], 'tail': [{}] * 7}))
        (out / 'frozen.json').write_text(json.dumps({'cut': 'c' * 40, 'buildrev': 'b' * 40, 'engine': 'e' * 40, 'dry': True}))
        return out

    def test_frozen_render_refuses_an_old_kit(self):
        kit.kit_diff_main = lambda *a, **k: ['templates/release-chain.sh']
        with tempfile.TemporaryDirectory() as d:
            out = self.frozen(d)
            with self.assertRaises(SystemExit) as e:
                kit.render_cli(out, True, main_kit=False)
            self.assertIn("not origin/main's kit", str(e.exception))
            self.assertIn('worktree add --detach <dir> origin/main', str(e.exception))
            with self.assertRaises(SystemExit):     # never re-renders a frozen folder without --force
                kit.render_cli(out, False)

    def test_frozen_render_puts_the_fills_back(self):
        kit.kit_diff_main = lambda *a, **k: []
        with tempfile.TemporaryDirectory() as d:
            out = self.frozen(d)
            self.assertEqual(kit.render_cli(out, True), 0)       # derived from frozen.json + plan.json
            rg = (out / 'run-gate.py').read_text()
            self.assertIn("cut='" + 'b' * 40 + "'", rg)
            self.assertIn('(7 launches', (out / 'release-chain.sh').read_text())
            self.assertIn('BUILDREV_TBD=$rev', (out / 'freeze.sh').read_text())   # freeze.sh keeps its fill line
            fills = json.loads((out / 'fills.json').read_text())
            self.assertEqual(fills['CUT8_TBD'], 'c' * 8)
            fills['TAIL_N'] = '9'                                   # fills.json wins once it exists
            (out / 'fills.json').write_text(json.dumps(fills))
            self.assertEqual(kit.render_cli(out, True), 0)
            self.assertIn('(9 launches', (out / 'release-chain.sh').read_text())

    def test_main_kit_worktree(self):
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            up = d / 'up'
            up.mkdir()
            git(up, 'init', '-q', '-b', 'main')
            head = commit(up, 'a.txt', '1', 'one')
            repo = d / 'airc'
            subprocess.run(['git', 'clone', '-q', str(up), str(repo)], check=True)
            k = {'agent': 'release900', 'paths': {'TREE': str(d / 'worktrees/release900'), 'NOTES_TREE': str(d / 'worktrees/release900-notes')}}
            (d / 'worktrees').mkdir()
            wt = kit.main_kit_worktree(k, repo)
            self.assertEqual(wt, d / 'worktrees/release900-kit')
            self.assertEqual(git(wt, 'rev-parse', 'HEAD'), head)
            self.assertEqual(git(wt, 'rev-parse', '--abbrev-ref', 'HEAD'), 'HEAD')      # detached
            head2 = commit(up, 'a.txt', '2', 'two')
            git(repo, 'fetch', '-q', 'origin')
            self.assertEqual(git(kit.main_kit_worktree(k, repo), 'rev-parse', 'HEAD'), head2)  # moved to the new main
            (wt / 'a.txt').write_text('dirty')
            with self.assertRaises(SystemExit):
                kit.main_kit_worktree(k, repo)
            with self.assertRaises(SystemExit):                     # never the tooling worktree
                kit.main_kit_worktree({**k, 'agent': 'x', 'paths': {**k['paths'], 'TREE': str(d / 'worktrees/x-kit')}}, repo)

    def test_kit_diff_main(self):
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            up = d / 'up'
            up.mkdir()
            git(up, 'init', '-q', '-b', 'main')
            commit(up, 'infra/release/run/templates/a.sh', 'new\n', 'kit fix')
            repo = d / 'airc'
            subprocess.run(['git', 'clone', '-q', str(up), str(repo)], check=True)
            run = repo / 'infra/release/run'
            self.assertEqual(kit.kit_diff_main(run), [])
            (run / 'templates/a.sh').write_text('old\n')
            self.assertEqual(kit.kit_diff_main(run), ['infra/release/run/templates/a.sh'])


class Refreeze(unittest.TestCase):
    def freeze(self, d, *args, notes_commits=True, env_extra=None, frozen=False):
        d = Path(d)
        notes = d / 'notes'
        notes.mkdir()
        git(notes, 'init', '-q', '-b', 'main')
        cut = commit(notes, 'x.txt', 'cut', 'the cut')
        if notes_commits:
            commit(notes, 'docs/release-notes-beta.md', 'n', "Prepare 9.9.9 release notes and What's new: x")
            commit(notes, 'apps/marketing/src/content/changelog/9.9.9.md', 'n', '9.9.9 changelog')
        out = d / 'release900'
        out.mkdir()
        k = sample(out)
        k['paths']['NOTES_TREE'] = str(notes)
        (out / 'kit.json').write_text(json.dumps(k))
        kit.render(out)
        if frozen:
            (out / 'frozen.json').write_text('{}')
        env = {k: v for k, v in os.environ.items() if k not in ('NOTES_BASE', 'KIT_SKIP_NOTES')}
        env.update(env_extra or {})
        r = subprocess.run(['bash', str(out / 'freeze.sh'), *args], capture_output=True, text=True, env=env, timeout=60)
        return r, cut, out

    def test_refreeze_sets_notes_base_and_skip(self):
        with tempfile.TemporaryDirectory() as d:
            r, cut, out = self.freeze(d, '--refreeze')
            self.assertIn(f'refreeze: cut {cut[:8]} (the committed notes', r.stdout)
            fz = (out / 'freeze.sh').read_text()
            self.assertIn('export NOTES_BASE=$rb KIT_SKIP_NOTES=1', fz)
            self.assertIn('git checkout -q --detach $rev', fz)
            self.assertNotIn('git checkout -q release/', fz)

    def test_refreeze_refusals(self):
        with tempfile.TemporaryDirectory() as d:
            r, _, _ = self.freeze(d, '--refreeze', notes_commits=False)
            self.assertEqual(r.returncode, 1)
            self.assertIn('not the 9.9.9 notes commits', r.stdout)
        with tempfile.TemporaryDirectory() as d:
            r, _, _ = self.freeze(d, '--dry-run', '--refreeze', frozen=True)
            self.assertEqual(r.returncode, 1)
            self.assertIn('already frozen', r.stdout)
        with tempfile.TemporaryDirectory() as d:
            r, _, _ = self.freeze(d, '--refreeze', env_extra={'NOTES_BASE': 'HEAD'})
            self.assertEqual(r.returncode, 1)
            self.assertIn("is not the notes' cut", r.stdout)


class ChainAndResumeUnits(unittest.TestCase):
    def test_wiring(self):
        with tempfile.TemporaryDirectory() as d:
            out = rendered(d)
            ch = (out / 'release-chain.sh').read_text()
            self.assertIn('for u in gate after-gate resume', ch)
            rs = (out / 'resume-from-stage.sh').read_text()
            self.assertIn('systemd-run --user --unit=release900-chain', rs)
            self.assertIn("ui checks done$' pipeline.log", rs)
            pg = (out / 'pipeline-gate.sh').read_text()
            self.assertIn('genv dev001 gate-development/dev001', pg)
            self.assertIn('genv release001 gate 1', pg)
            self.assertIn('@@LOCKED@@', (out / 'gate-retry.sh').read_text())


class SiteDescendant(unittest.TestCase):
    def test_descendant_rule(self):
        with tempfile.TemporaryDirectory() as d:
            repo = Path(d)
            git(repo, 'init', '-q', '-b', 'main')
            base = commit(repo, 'apps/marketing/x.md', '0', 'base')
            rev = commit(repo, 'docs/release-notes-beta.md', 'notes', 'identity')
            revert = commit(repo, 'infra/release/fast-gate.json', '{}', 'revert exemption')
            site = commit(repo, 'apps/marketing/x.md', '1', 'site change')
            self.assertTrue(kitlib.site_descendant_ok(rev, revert, d)[0])
            self.assertFalse(kitlib.site_descendant_ok(rev, site, d)[0])
            self.assertFalse(kitlib.site_descendant_ok(rev, base, d)[0])
            deps = {'deployments': [
                {'url': 'a', 'state': 'CANCELED', 'target': 'production', 'createdAt': 1, 'meta': {'githubCommitSha': rev}},
                {'url': 'b', 'state': 'READY', 'target': 'production', 'createdAt': 2, 'meta': {'githubCommitSha': revert}},
                {'url': 'c', 'state': 'READY', 'target': 'production', 'createdAt': 3, 'meta': {'githubCommitSha': site}}]}
            self.assertEqual(kitlib.descendant_deployment(deps, rev, d), ('b', revert))
            with tempfile.TemporaryDirectory() as d2:
                out = rendered(d2)
                self.assertIn('kitlib.site_descendant_ok(rev, sha', (out / 'verify-site.py').read_text())
                self.assertIn('site-descendant $out/site-deployments.json $rev', (out / 'site-vercel.sh').read_text())


if __name__ == '__main__':
    unittest.main()
