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
