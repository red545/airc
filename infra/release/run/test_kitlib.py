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
