#!/usr/bin/env python3
"""Tests of smokes/incident-watch.py's attribution (runs anywhere: no macOS calls)."""
import importlib.util, os, signal, subprocess, sys, tempfile, time, unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('incident_watch', HERE / 'smokes' / 'incident-watch.py')
w = importlib.util.module_from_spec(spec); spec.loader.exec_module(w)

# The 0.1.68 tail's alert (01:06:26Z), shortened: another agent's test app raised the macOS microphone prompt.
MIC = ('2026-11-29 02:06:25.944 Df tccd[722:41ca29b] [com.apple.TCC:access] AUTHREQ_PROMPTING: msgID=473.29710, '
       'service=kTCCServiceMicrophone, subject=Sub:{org.airc.Airc.test}Resp:{TCCDProcess: identifier=org.airc.Airc.test, '
       'pid=42923, auid=501, euid=501, responsible_path=/tmp/airc-test-home/arcfork/work/micprompt/build/Airc-Chromium.app/'
       'Contents/MacOS/Airc, binary_path=/tmp/airc-test-home/arcfork/work/micprompt/build/Airc-Chromium.app/Contents/MacOS/Airc},')
OTHER = 'AUTHREQ_CTX: msgID=1, service=kTCCServiceMicrophone, preflight=yes, binary_path=/tmp/airc-test-home/arcfork/work/release080/x'


class Attribution(unittest.TestCase):
    own = ['release080']

    def test_tcc_paths_only_prompting_lines(self):
        self.assertEqual(w.tcc_paths(MIC + '\n' + OTHER),
                         ['/tmp/airc-test-home/arcfork/work/micprompt/build/Airc-Chromium.app/Contents/MacOS/Airc'])

    def test_classify(self):
        self.assertEqual(w.classify('/x/arcfork/work/release080/build/Airc.app/Contents/MacOS/Airc', self.own), 'own')
        self.assertEqual(w.classify('/x/arcfork/work/release080-callnotes/Airc.app/Contents/MacOS/Airc', self.own), 'own')
        self.assertEqual(w.classify('/x/arcfork/work/release0801/Airc.app/Contents/MacOS/Airc', self.own), 'foreign')
        self.assertEqual(w.classify('/x/arcfork/work/micprompt/build/Airc.app/Contents/MacOS/Airc', self.own), 'foreign')
        self.assertEqual(w.classify('/Applications/Airc.app/Contents/MacOS/Airc', self.own), 'other')

    def test_verdict(self):
        mic = w.tcc_paths(MIC)
        self.assertEqual(w.verdict(mic, self.own), 'foreign')
        self.assertEqual(w.verdict(mic, ['micprompt']), 'stop')            # our own prompt stops
        self.assertEqual(w.verdict([], self.own), 'stop')                  # nothing explains it: stop
        self.assertEqual(w.verdict(mic + ['/Applications/Airc.app/Contents/MacOS/Airc'], self.own), 'stop')

    def test_own_names(self):
        self.assertEqual(w.own_names('/x/arcfork/work/release081', {'INCIDENT_OWN_WORK': 'a, b'}), ['release081', 'a', 'b'])

    def test_report_paths(self):
        with tempfile.TemporaryDirectory() as d:
            old = Path(d, 'Airc-old.ips'); old.write_text('{"app_name":"Airc"}\n{"procPath" : "\\/x\\/arcfork\\/work\\/agentcopy\\/build\\/Airc"}')
            os.utime(old, (time.time() - 120, time.time() - 120))
            new = Path(d, 'Airc-new.ips'); new.write_text('{"app_name":"Airc"}\n{"procPath" : "\\/x\\/arcfork\\/work\\/agentcopy\\/build\\/A"}')
            self.assertEqual(w.report_paths(time.time() - 30, d), ['/x/arcfork/work/agentcopy/build/A'])

    def test_exe_paths_keep_spaces(self):
        rows = ['  101 Mon Nov 30 04:20:04 2026     /tmp/airc-test-home/arcfork/work/engine042/build/passkey-host/AircHost.app/Contents/MacOS/AircHost',
                '  202 Mon Nov 30 04:20:05 2026     /tmp/airc-test-home/arcfork/work/x/Airc Helper (Renderer).app/Contents/MacOS/Airc Helper (Renderer)',
                'garbage']
        self.assertEqual(w.exe_paths(rows), {
            101: '/tmp/airc-test-home/arcfork/work/engine042/build/passkey-host/AircHost.app/Contents/MacOS/AircHost',
            202: '/tmp/airc-test-home/arcfork/work/x/Airc Helper (Renderer).app/Contents/MacOS/Airc Helper (Renderer)'})

    # 0.1.71's tail (03:21:38Z): engine042's passkey AircHost crashed; macOS wrote its report with the home redacted.
    REDACTED = ('{"app_name":"AircHost","bundleID":"dev.airc.airc-host","bug_type":"309"}\n'
                '{"procPath" : "\\/Users\\/USER\\/*\\/AircHost.app\\/Contents\\/MacOS\\/AircHost", "parentPid" : 1, '
                '"procName" : "AircHost", "pid" : 29031, "coalitionName" : "dev.airc.airc-host"}')
    HOST = '/tmp/airc-test-home/arcfork/work/engine042/build/passkey-host/AircHost.app/Contents/MacOS/AircHost'

    def reports(self, d, text):
        Path(d, 'AircHost-new.ips').write_text(text)

    def test_redacted_report_resolved_by_pid(self):
        with tempfile.TemporaryDirectory() as d:
            self.reports(d, self.REDACTED)
            paths = w.report_paths(time.time() - 30, d, seen={29031: self.HOST, 1: '/sbin/launchd'})
            self.assertEqual(paths, [self.HOST])
            self.assertEqual(w.verdict(paths, ['release083']), 'foreign')      # another agent's crash: watch on
            self.assertEqual(w.verdict(paths, ['engine042']), 'stop')          # our own crash still stops

    def test_redacted_report_unresolved_stays_a_stop(self):
        with tempfile.TemporaryDirectory() as d:
            self.reports(d, self.REDACTED)
            for seen in ({}, {29031: '/tmp/airc-test-home/arcfork/work/engine042/build/Other.app/Contents/MacOS/Other'}):
                paths = w.report_paths(time.time() - 30, d, seen=seen)    # pid unseen, or reused by another binary
                self.assertEqual(paths, ['/Users/USER/*/AircHost.app/Contents/MacOS/AircHost'])
                self.assertEqual(w.verdict(paths, ['release083']), 'stop')

    def test_unredacted_report_untouched(self):
        self.assertEqual(w.resolve('/Applications/Airc.app/Contents/MacOS/Airc', '"pid" : 5', {5: self.HOST}),
                         '/Applications/Airc.app/Contents/MacOS/Airc')

    def test_alerts_fill_seen(self):
        w.SEEN.clear()
        rows = ['  101 Mon Nov 30 04:20:04 2026     ' + self.HOST,
                '29810 Mon Nov 30 04:21:35 2026     /System/Library/CoreServices/UserNotificationCenter.app/Contents/MacOS/UserNotificationCenter']
        self.assertEqual(list(w.alerts(rows)), [29810])
        self.assertEqual(w.SEEN[101], self.HOST)

    def test_verdict_mode(self):
        fyi = ('FYI foreign UserNotificationCenter (pid 51337, not this work folder; watching on): '
               '{"/tmp/airc-test-home/arcfork/work/engine042/build/passkey-host-baseline/AircHost.app/Contents/MacOS/AircHost": "foreign"}')
        at_start = 'FYI foreign UserNotificationCenter at start (another work folder): {}'
        stop = 'FAIL-ENV new UserNotificationCenter: {"utc": "2026-11-30T03:21:38Z", "verdict": "stop"}'
        present = 'FAIL-ENV UserNotificationCenter already present; refuse: {}'
        with tempfile.TemporaryDirectory() as d:
            def f(name, *lines):
                Path(d, name).write_text('\n'.join(('PASS x',) + lines) + '\n'); return str(Path(d, name))
            self.assertEqual(w.check_logs([f('fyi.out', fyi, at_start)]), 0)    # 0.1.71 profile rows: not ours
            self.assertEqual(w.check_logs([f('clean.out')]), 0)
            self.assertEqual(w.check_logs([f('stop.out', fyi, stop)]), 1)
            self.assertEqual(w.check_logs([f('present.out', present)]), 1)
            self.assertEqual(w.check_logs([f('ok.out'), str(Path(d, 'missing.out'))]), 2)
            r = subprocess.run([sys.executable, str(HERE / 'smokes' / 'incident-watch.py'), '--verdict', f('cli.out', fyi)])
            self.assertEqual(r.returncode, 0)
            r = subprocess.run([sys.executable, str(HERE / 'smokes' / 'incident-watch.py'), '--verdict', f('cli2.out', stop)],
                               capture_output=True, text=True)
            self.assertEqual(r.returncode, 1); self.assertIn('FAIL-ENV new', r.stdout)

    def test_stop_ends_the_whole_group(self):
        # A bash script whose foreground child ignores nothing: bash itself defers SIGINT until the child ends
        # (the 0.1.68 TimeoutExpired); the group signal reaches the child too.
        p = subprocess.Popen(['bash', '-c', 'sleep 30; echo after'], start_new_session=True, stdout=subprocess.PIPE, text=True)
        time.sleep(0.3)
        t = time.time(); w.stop(p)
        self.assertIsNotNone(p.poll()); self.assertLess(time.time() - t, 10)
        self.assertNotIn('after', p.stdout.read())


if __name__ == '__main__':
    unittest.main()
