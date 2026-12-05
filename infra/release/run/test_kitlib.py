# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""Tests for the release kit's parsers. Run: python3 -m unittest infra/release/run/test_kitlib.py"""
import datetime as dt
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import kitlib  # noqa: E402

UTC = dt.timezone.utc
HISTORY = """2026-12-01T14:01:01Z prepared: port of release087; plan dry run gate 17 + 5 forced, dry freeze OK
2026-12-01T16:04:14Z lead ruling 16:01Z saved to blockers-ruled.txt (exact BLOCKED line)
2026-12-01T16:05:10Z freeze 48b57d62; build revision 7354a54a; engine 780919d9 official; extras: none; release-staging written
2026-12-01T18:11:29Z chain STOP: after-gate ended without 'ui checks done'
2026-12-01T19:32:02Z LIVE: quoted "2026-12-01T16:05:10Z freeze 00000000; " in a post is not a freeze line
"""
BLOCKED = ("BLOCKED: 0.1.75 tail red: ['chromium-pipcontrols-bg', 'webkit-cbfocus-tfg-C']: fix on main, rerun, "
           "or rule it (add the id to 'ruled' with the evidence)")


class FreezeTime(unittest.TestCase):
    def test_anchored_freeze_line(self):
        self.assertEqual(kitlib.freeze_time(HISTORY), dt.datetime(2026, 12, 1, 16, 5, 10, tzinfo=UTC))

    def test_prepared_dry_freeze_line_is_not_a_freeze(self):
        with self.assertRaises(kitlib.KitError):
            kitlib.freeze_time(HISTORY.splitlines()[0] + '\n')

    def test_last_freeze_wins(self):
        h = HISTORY + '2026-12-01T20:00:00Z freeze 1234abcd; build revision 1234abcd; re-freeze\n'
        self.assertEqual(kitlib.freeze_time(h).hour, 20)


class CrashWindow(unittest.TestCase):
    def test_minutes_since_freeze_plus_one(self):
        f = dt.datetime(2026, 12, 1, 16, 5, 10, tzinfo=UTC)
        self.assertEqual(kitlib.crash_window_minutes(f, f + dt.timedelta(minutes=201, seconds=5)), 202)

    def test_out_of_range_stops(self):
        f = dt.datetime(2026, 12, 1, 16, 5, 10, tzinfo=UTC)
        for now in (f - dt.timedelta(minutes=5), f + dt.timedelta(days=3)):
            with self.assertRaises(kitlib.KitError):
                kitlib.crash_window_minutes(f, now)

    def test_cli_never_prints_an_empty_window(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / 'HISTORY.md'
            p.write_text(HISTORY.splitlines()[0] + '\n')
            r = subprocess.run([sys.executable, kitlib.__file__, 'crash-mins', str(p)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 2)
            self.assertEqual(r.stdout, '')


class Blockers(unittest.TestCase):
    def test_ok(self):
        self.assertEqual(kitlib.blockers('OK: no tail reds\n'), (True, 'OK'))

    def test_blocked_without_ruling(self):
        ok, why = kitlib.blockers(BLOCKED + '\n')
        self.assertFalse(ok)
        self.assertTrue(why.startswith('BLOCKED'))

    def test_exact_ruling(self):
        ok, why = kitlib.blockers(BLOCKED + '\n', BLOCKED + '\nlead RULING 16:01Z\n')
        self.assertTrue(ok)
        self.assertIn('lead RULING', why)

    def test_ruling_for_another_set_does_not_count(self):
        other = BLOCKED.replace("'webkit-cbfocus-tfg-C'", "'webkit-cbfocus-tfg-C', 'chromium-events-fg'")
        self.assertFalse(kitlib.blockers(other + '\n', BLOCKED + '\nruling\n')[0])
        self.assertFalse(kitlib.blockers(BLOCKED + '\n', BLOCKED[:40] + '\nprefix only\n')[0])
        self.assertFalse(kitlib.blockers(BLOCKED + '\n', '\n\n')[0])


LOG = """2026-12-01T17:46:00Z release001 GO
2026-12-01T18:11:21Z gate smokes rc 1: 2026-12-01T18:11:20Z gate smokes red: 24 launches in 24.6 min; reds ['chromium-events-fg'] critical []
2026-12-01T18:11:29Z chain: STOP: after-gate ended without 'ui checks done'
2026-12-01T18:14:48Z gate RULED: rerun green
2026-12-01T18:45:00Z stage STOP
2026-12-01T18:47:57Z resume: distribution + signed checks (scanner recovered)
2026-12-01T19:03:00Z linkpaint chromium (gate, fresh clones) rc 0: PASS
2026-12-01T19:22:53Z chain: STOP: red after the gate: 2026-12-01T18:46:29Z stage STOP
"""


class RedScan(unittest.TestCase):
    def test_starts_at_the_last_resume_marker(self):
        self.assertEqual(kitlib.red_scan(LOG), [])

    def test_without_resume_the_stage_stop_is_red(self):
        log = LOG.replace('resume: distribution', 'resumed by hand')
        self.assertEqual(kitlib.red_scan(log), ['2026-12-01T18:45:00Z stage STOP'])

    def test_red_after_resume(self):
        bad = '2026-12-01T19:05:00Z launchab webkit (gate, signed) rc 1: FAIL'
        self.assertEqual(kitlib.red_scan(LOG + bad + '\n'), [bad])

    def test_no_gate_line_stops(self):
        with self.assertRaises(kitlib.KitError):
            kitlib.red_scan('2026-12-01T17:46:00Z release001 GO\n')

    def test_gate_ruled_needs_the_exact_red_text(self):
        ruling = "gate smokes red: 24 launches in 24.6 min; reds ['chromium-events-fg'] critical []\nnote\n"
        self.assertTrue(kitlib.gate_ruled(LOG, ruling))
        self.assertFalse(kitlib.gate_ruled(LOG, ruling.replace("events-fg'", "events-fg', 'x'")))
        self.assertFalse(kitlib.gate_ruled(LOG, ''))


# release091's tail, trimmed: launchab attempt 1 red, the counted rerun green, a hand-written resume marker that quotes
# "rc 1", the chain's STOP line that quotes the marker (and so contains "resume: distribution" mid-line).
LOG091 = """2026-12-05T09:52:38Z gate smokes rc 0: 2026-12-05T09:52:38Z gate smokes complete: 43 launches in 31.7 min; reds [] critical []
2026-12-05T10:34:20Z stage+distribution done
2026-12-05T10:43:42Z prelive linkpaint chromium rc 0: PASS linkpaint chromium within noise
2026-12-05T10:51:26Z prelive launchab chromium rc 1: FAIL launchab chromium signed 0.1.79 vs 0.1.78: interactive median 839 vs 783 ms (+56, limit +50)
GUARD PASS steps ctxmenu-smoke: passed=True, 11 steps (want >= 3)
2026-12-05T10:51:55Z ctxmenu smoke rc 0
2026-12-05T10:53:57Z ui checks done
2026-12-05T10:55:43Z chain: STOP: prelive-launchab-chromium.exit = 1
2026-12-05T11:02:08Z prelive launchab chromium rc 0: PASS launchab chromium signed 0.1.79 vs 0.1.78: interactive median 818 vs 819 ms (-1, limit +50)
2026-12-05T11:02:47Z resume: distribution (enginetoday, inserted: prelive launchab C attempt 1 rc 1 [+56 ms, kept in launchab-r1/] self-ruled flake; red-scan before this line = attempt 1 only)
2026-12-05T11:02:47Z chain: STOP: red after the gate: 2026-12-05T11:02:47Z resume: distribution (enginetoday, inserted: prelive launchab C attempt 1 rc 1 [+56 ms, kept in launchab-r1/] self-ruled flake)
"""

# release090: gate red, lead ruling, resume-from-stage.sh ran the stage and checks but wrote no "gate RULED" line.
LOG090 = """2026-12-05T04:12:18Z groups sync rc 1
2026-12-05T04:17:22Z gate smokes rc 1: 2026-12-05T04:17:22Z gate smokes red: 29 launches in 29.0 min; reds ['sync-group'] critical []
2026-12-05T04:17:22Z gate smokes RED: stop (rule or rerun, then resume-from-stage.sh)
2026-12-05T04:17:27Z chain: STOP: gate smokes rc 1
2026-12-05T05:28:21Z stage+distribution done
2026-12-05T05:44:54Z prelive launchab chromium rc 0: PASS
2026-12-05T05:47:23Z ui checks done
"""

GREEN = """2026-12-05T09:20:41Z release001 GO
2026-12-05T09:30:57Z guard smoke (safestorage-file/-scratch, chromeaccept Safe Storage, arcimport3; promptwatch) rc 0
2026-12-05T09:52:38Z gate smokes rc 0: 2026-12-05T09:52:38Z gate smokes complete: 43 launches in 31.7 min; reds [] critical []
2026-12-05T10:34:20Z stage+distribution done
GUARD PASS rows linkpaint-chromium: 2 apps, rows [7, 7] (want >= 1 each, with a verdict)
2026-12-05T10:43:42Z prelive linkpaint chromium rc 0: PASS linkpaint chromium within noise: 0.1.79 warm median 1.117 s vs 0.1.78 1.098 s (diff +0.019, limit +0.15)
2026-12-05T10:53:57Z ui checks done
"""


class StructuredRedScan(unittest.TestCase):
    def test_release091_quoted_anchor_does_not_count(self):
        # The real resume marker anchors; the chain line that quotes it does not (the old scan anchored there and
        # scanned nothing). Nothing red follows the real marker: launchab attempt 1 is before it, quoted text is not red.
        self.assertEqual(kitlib.red_scan(LOG091), [])
        # Without the hand marker, only the chain's quote of it is left: the scan starts at the gate and finds attempt 1.
        lines = [l for l in LOG091.splitlines() if not l.startswith('2026-12-05T11:02:47Z resume')]
        self.assertEqual(kitlib.red_scan('\n'.join(lines)), [LOG091.splitlines()[3]])

    def test_release091_red_after_the_marker_is_found(self):
        bad = '2026-12-05T11:20:00Z update proof rc 1'
        self.assertEqual(kitlib.red_scan(LOG091 + bad + '\n'), [bad])

    def test_release090_missing_anchor_fails_closed(self):
        with self.assertRaises(kitlib.KitError):
            kitlib.red_scan(LOG090)
        # A quoted "gate RULED" (an FYI or a chain line) is not an anchor either.
        with self.assertRaises(kitlib.KitError):
            kitlib.red_scan(LOG090 + '2026-12-05T05:49:13Z chain: STOP: no "gate RULED" line; gate smokes rc 0 expected\n')

    def test_release090_with_the_written_ruling(self):
        mark = kitlib.mark_line('gate-ruled', 'gate-ruling.txt: lead 04:39Z', dt.datetime(2026, 12, 5, 4, 39, tzinfo=UTC))
        self.assertEqual(mark, '2026-12-05T04:39:00Z gate RULED (gate-ruling.txt: lead 04:39Z)')
        lines = LOG090.splitlines()
        log = '\n'.join(lines[:4] + [mark] + lines[4:]) + '\n'
        self.assertEqual(kitlib.red_scan(log), [])

    def test_normal_green_run(self):
        self.assertEqual(kitlib.red_scan(GREEN), [])

    def test_real_reds_after_the_anchor(self):
        reds = ['2026-12-05T10:51:26Z prelive launchab chromium rc 1: FAIL launchab',
                '2026-12-05T10:52:00Z guard smoke (a; b) rc 2',
                '2026-12-05T10:52:30Z stage STOP',
                '2026-12-05T10:52:40Z smoke retry STOP',
                'GUARD FAIL steps ctxmenu-smoke: passed=False, 1 steps (want >= 3)',
                '2026-12-05T10:53:00Z oauthapps-smoke chromium warm real (rc 1): PASS 51 (want >= 52) FAIL 1 -> FAIL',
                '2026-12-05T10:53:10Z sync webkit-settingssync-a: PASS 5 (want >= 6) FAIL 1 rc 1 -> FAIL',
                '2026-12-05T10:53:20Z tail: smokes rc 1: 2026-12-05T10:53:20Z tail smokes red',
                '2026-12-05T10:53:30Z after-gate: hand note says attempt rc 1']
        for bad in reds:
            self.assertEqual(kitlib.red_scan(GREEN + bad + '\n'), [bad], bad)

    def test_quoted_reds_are_not_red(self):
        for ok in [kitlib.mark_line('note', 'attempt 1 rc 1 ruled; STOP lifted'),
                   kitlib.mark_line('resume', 'attempt 1 rc 1 -> FAIL ruled'),
                   '2026-12-05T11:00:00Z test build rc=0; 2026-12-05T11:00:00Z agent-build: earlier attempt rc 1 STOP',
                   '2026-12-05T11:00:00Z chain: STOP: red after the gate: 2026-12-05T10:51:26Z x rc 1',
                   '  2026-12-05T11:00:00Z stage STOP (indented, quoted)',
                   'see GUARD FAIL in attempt 1']:
            self.assertEqual(kitlib.red_scan(GREEN + ok + '\n'), [], ok)

    def test_anchor_must_start_the_line(self):
        log = GREEN.replace('2026-12-05T09:52:38Z gate smokes rc 0:', 'gate smokes rc 0 2026-12-05T09:52:38Z:', 1)
        with self.assertRaises(kitlib.KitError):
            kitlib.red_scan(log)

    def test_cli_mark_and_scan(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / 'pipeline.log'
            p.write_text(LOG090)
            run = lambda *a: subprocess.run([sys.executable, kitlib.__file__, *a], capture_output=True, text=True)
            self.assertEqual(run('red-scan', str(p)).returncode, 2)
            r = run('mark', str(p), 'gate-ruled', 'lead', 'ruling', 'quotes rc 1')
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertRegex(p.read_text().splitlines()[-1], r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ gate RULED \(lead ruling quotes rc 1\)$')
            self.assertEqual(run('red-scan', str(p)).returncode, 0)
            p.write_text(p.read_text() + '2026-12-05T23:00:00Z update proof rc 1\n')
            r = run('red-scan', str(p))
            self.assertEqual((r.returncode, r.stdout.strip()), (1, '2026-12-05T23:00:00Z update proof rc 1'))
            self.assertEqual(run('mark', str(p), 'bogus').returncode, 2)
            self.assertEqual(run('mark', str(p), 'note', 'update proof rc 1 ruled').returncode, 0)
            self.assertEqual(run('red-scan', str(p)).stdout.strip(), '2026-12-05T23:00:00Z update proof rc 1')


QUEUE = """## release090 2026-12-05T05:58Z: DONE Airc 0.1.78 LIVE
text quoting a heading:
## release091 2026-12-05T04:00Z: DONE an older one, before since
> ## release091 2026-12-05T12:00Z: DONE quoted in a post body
## release091 2026-12-05T11:25Z: FYI social studio
## release091 2026-12-05T11:25Z: DONE Airc 0.1.79 LIVE 2026-12-05T11:08:49Z
## release0911 2026-12-05T11:30Z: DONE another agent with a longer name
## lead 2026-12-05T11:27Z: enginetoday/release091 DONE (lead summary)
"""


class QueueHeadings(unittest.TestCase):
    def test_colon_timestamps_parse(self):
        self.assertEqual(kitlib.queue_headings(QUEUE, agent='release090', kind='DONE'),
                         [('release090', '2026-12-05T05:58Z', 'DONE', ' Airc 0.1.78 LIVE')])

    def test_exact_agent_kind_and_since(self):
        hs = kitlib.queue_headings(QUEUE, agent='release091', kind='DONE', since='2026-12-05T08:48Z')
        self.assertEqual([h[1] for h in hs], ['2026-12-05T11:25Z'])
        self.assertEqual(kitlib.queue_headings(QUEUE, agent='release091', kind='DONE', since='2026-12-05T11:25:30Z'), [])
        self.assertEqual(kitlib.queue_headings(QUEUE, agent='lead', kind='DONE'), [])

    def test_cli(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / 'queue.md'
            p.write_text(QUEUE)
            r = subprocess.run([sys.executable, kitlib.__file__, 'queue-done', str(p), 'release091', '2026-12-05T08:48Z'],
                               capture_output=True, text=True)
            self.assertEqual((r.returncode, r.stdout), (0, '## release091 2026-12-05T11:25Z: DONE Airc 0.1.79 LIVE 2026-12-05T11:08:49Z\n'))
            r = subprocess.run([sys.executable, kitlib.__file__, 'queue-done', str(p), 'enginetoday'], capture_output=True, text=True)
            self.assertEqual(r.returncode, 1)


class SiteIdentity(unittest.TestCase):
    D = {'deployments': [
        {'url': 'pre-rebase.example.com', 'meta': {'githubCommitSha': 'a' * 40}},
        {'url': 'pushed.example.com', 'meta': {'githubCommitSha': 'b' * 40}},
        {'url': 'cli.example.com', 'meta': {}},
    ]}

    def test_waits_for_the_pushed_identity(self):
        self.assertEqual(kitlib.deployment_for(self.D, 'b' * 40), 'pushed.example.com')

    def test_not_yet_deployed(self):
        self.assertEqual(kitlib.deployment_for(self.D, 'c' * 40), '')

    def test_ambiguous_is_not_an_answer(self):
        d = {'deployments': self.D['deployments'] + [{'url': 'again.example.com', 'meta': {'githubCommitSha': 'b' * 40}}]}
        self.assertEqual(kitlib.deployment_for(d, 'b' * 40), '')


NOTES = """# Airc 0.1.76 public beta

Airc is an Arc-style browser with a native macOS interface on Chromium 156.0.8078.109.
This update makes Airc open faster. It includes everything from 0.1.75.

- **Mac:** Apple silicon only, macOS 14 or later. Tested on macOS 26.

## New since 0.1.75

- **Airc opens faster, and ⌘T right after opening no longer waits.** Airc shows its window
  and takes your typing sooner. See [the notes](https://example.com/notes) and `⌘T`.

## Included from 0.1.75

Source: `7354a54ad068ff1a3e08e3c9b85a95463a5aeb55`. Build: `202612011816`. Channel: stable. Engine: official.
"""


class NotesExpectations(unittest.TestCase):
    def test_visible_lines(self):
        e = kitlib.notes_expectations(NOTES)
        self.assertNotIn('Airc 0.1.76 public beta', e)
        self.assertFalse(any(x.startswith(('Mac:', 'Airc is an Arc-style', 'Source:')) for x in e), e)
        self.assertEqual(e[0], 'New since 0.1.75')
        self.assertIn('Airc opens faster, and ⌘T right after opening no longer waits. Airc shows its window and takes '
                      'your typing sooner. See the notes and ⌘T.', e)
        self.assertIn('Included from 0.1.75', e)

    def test_compact_ignores_inline_spacing(self):
        page = 'press <kbd>⌥⌘A</kbd> , or Take over ) . Details: 156.0.8078.96 , 156.0.8078.100 .'
        self.assertIn(kitlib.compact('press ⌥⌘A, or Take over). Details: 156.0.8078.96, 156.0.8078.100.'),
                      kitlib.compact(page.replace('<kbd>', '').replace('</kbd>', '')))

    def test_normalized_quotes(self):
        self.assertEqual(kitlib.normalized('it’s  “x”'), 'it\'s "x"')


class Get(unittest.TestCase):
    def test_cli_get(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / 'kit.json'
            p.write_text(json.dumps({'agent': 'release089', 'gate': {'force': ['a', 'b']}}))
            r = subprocess.run([sys.executable, kitlib.__file__, 'get', str(p), 'gate.force'], capture_output=True, text=True)
            self.assertEqual(r.stdout, 'a\nb\n')


if __name__ == '__main__':
    unittest.main()
