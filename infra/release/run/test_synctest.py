"""synctest: ls-test-apps.py removes deleted Airc test builds' registrations under ~/arcfork/work, nothing else; the tail
cleanup calls it for the folders it deleted."""
import importlib.util
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('lsta', HERE.parents[2] / 'scripts/tests/ls-test-apps.py')
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)


def rec(path, bid):
    return f'--------------------------------------------------------------------------------\nbundle id:  x (0x1)\npath:  {path} (0x2)\nidentifier:  {bid}\n' if bid else \
        f'--------------------------------------------------------------------------------\nbundle id:  x (0x1)\npath:  {path} (0x2)\n'


class DeletedAircBuilds(unittest.TestCase):
    RECS = [
        ('/W/r1/build/Airc.app', 'org.airc.Airc.test'),                               # deleted test build
        ('/W/r1/build/Airc.app/Contents/Frameworks/Airc Framework.framework/Helpers/Airc Helper.app', 'org.airc.Airc.test.helper'),
        ('/W/r1/build/Airc.app/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app', 'org.sparkle-project.Sparkle.Updater'),
        ('/W/r1-update.noindex/installed/Airc.app', 'com.aircbrowser.Airc'),         # deleted release copy
        ('/W/r1-x/Airc-Chromium.app', ''),                                           # id-less half build
        ('/W/r1/build/launchprep-delta/installed/UpdaterProof.app/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app', 'org.sparkle-project.Sparkle.Updater'),
        ('/W/r2/build/Airc.app', 'org.airc.Airc.test.webkit'),                       # EXISTS: kept
        ('/W/r1/home/Library/Caches/com.apple.python/Applications/Xcode.app', ''),     # someone else's app: kept
        ('/W/r1/chrome-home/GoogleUpdater/1/GoogleUpdater.app', 'com.google.GoogleUpdater'),
        ('/Applications/Airc.app', 'com.aircbrowser.Airc'),                          # never outside work/
        ('/Applications/Gone.app', 'org.airc.Airc.test'),                            # deleted but outside work/
        ('/W/../Applications/Airc.app', 'com.aircbrowser.Airc'),                      # '..' tricks
        ('/Wx/r1/Airc.app', 'org.airc.Airc.test'),                                   # sibling prefix
    ]
    LIVE = {'/W/r2/build/Airc.app', '/Applications/Airc.app'}

    def recs(self):
        recs = m.parse(''.join(rec(p, i) for p, i in self.RECS))
        self.assertEqual(len(recs), len(self.RECS))
        return recs

    def test_only_our_deleted_bundles_under_work(self):
        todo = m.plan(self.recs(), exists=lambda p: p in self.LIVE, work='/W/')
        self.assertEqual(sorted(p for p, _, _ in todo), sorted(p for p, _ in self.RECS[:6]))
        self.assertEqual({w for _, _, w in todo}, {'deleted'})

    def test_folders_limit_it(self):
        todo = m.plan(self.recs(), exists=lambda p: p in self.LIVE, work='/W/', folders=['/W/r1-*'])
        self.assertEqual(sorted(p for p, _, _ in todo), ['/W/r1-update.noindex/installed/Airc.app', '/W/r1-x/Airc-Chromium.app'])
        todo = m.plan(self.recs(), exists=lambda p: p in self.LIVE, work='/W/', folders=['/W/r1', '/W/r1-*'])
        self.assertEqual(len(todo), 6)

    def test_summary(self):
        states, _ = m.summary(self.recs(), exists=lambda p: p in self.LIVE, work='/W/')
        self.assertEqual(states, {('deleted', 'ours'): 6, ('deleted', 'other'): 2, ('exists', 'ours'): 1})


class TailCleanupCallsIt(unittest.TestCase):
    def test_final_cleanup_forgets_the_deleted_folders(self):
        t = (HERE / 'templates/final-cleanup.sh').read_text()
        call = t[t.index('ls-test-apps.py'):]
        self.assertLess(t.index('rm -rf $(printf'), t.index('ls-test-apps.py'))
        self.assertIn("--folder '~/arcfork/work/@@AGENT@@'", call)
        self.assertIn("--folder '~/arcfork/work/@@AGENT@@-*'", call)


if __name__ == '__main__':
    unittest.main()
