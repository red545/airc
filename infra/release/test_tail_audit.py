import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('tail_audit', Path(__file__).with_name('tail-audit.py'))
ta = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ta)

HOME = '/tmp/airc-test-home'
OLD = '4C4C44C1-5555-3144-A167-4D8872663853'
NEW = '4C4C4445-5555-3144-A104-89B9E9ACB311'
SIGNED = 'arcfork/updates-cache/public/202611301058/Airc.app/Contents/Frameworks/Airc Framework.framework/Versions/Current/Airc Framework'
SELF = 500
BASE = {1: (0, '/sbin/launchd', '/sbin/launchd'),
        400: (1, '/usr/libexec/sshd-session', 'sshd-session: agent'),
        450: (400, '/bin/bash', f"bash -c python3 arcfork/work/release085-tools/final-audit.py --release release085"),
        SELF: (450, '/usr/bin/python3', f'python3 {HOME}/arcfork/work/release085-tools/final-audit.py --release release085')}


def uuids(promoted, signed):
    def uuid_of(path):
        if path.endswith('out/AircOfficial/Airc Framework.framework/Airc Framework'):
            return promoted
        return signed
    return uuid_of


def run(procs=None, promoted=OLD, signed=OLD, engine=OLD, signed_framework=SIGNED, driver_sha=None):
    return ta.audit('release085', engine, signed_framework, driver_sha, home=HOME, procs={**BASE, **(procs or {})},
                    uuid_of=uuids(promoted, signed), sha_of=lambda p: 'abc', self_pid=SELF)


class EngineRecordTests(unittest.TestCase):
    def test_promotion_after_the_release_does_not_stop_cleanup(self):
        r = run(promoted=NEW)
        self.assertTrue(r['safe'], r['problems'])
        self.assertFalse(r['engineIsPromoted'])
        self.assertEqual(r['promotedEngineUUID'], NEW)
        self.assertEqual(r['engineUUID'], OLD)

    def test_same_engine_still_promoted(self):
        r = run()
        self.assertTrue(r['safe'])
        self.assertTrue(r['engineIsPromoted'])

    def test_signed_framework_with_another_engine_is_fatal(self):
        r = run(signed=NEW)
        self.assertFalse(r['safe'])
        self.assertIn('signed framework UUID', r['problems'][0])

    def test_pruned_signed_framework_is_informational(self):
        r = run(signed=None, promoted=None)
        self.assertTrue(r['safe'], r['problems'])
        self.assertFalse(r['signedFrameworkPresent'])

    def test_lowercase_and_padded_uuid_is_normalized(self):
        self.assertTrue(run(engine=' ' + OLD.lower() + '\n')['safe'])

    def test_bad_uuid_and_bad_release_are_fatal(self):
        self.assertFalse(run(engine='UUID: n/a')['safe'])
        r = ta.audit('release085; rm -rf /', OLD, home=HOME, procs=dict(BASE), uuid_of=lambda p: None,
                     sha_of=lambda p: None, self_pid=SELF)
        self.assertFalse(r['safe'])

    def test_driver_sha_is_informational(self):
        r = run(driver_sha='def')
        self.assertTrue(r['safe'])
        self.assertFalse(r['stableDriverMatches'])


class ProcessTests(unittest.TestCase):
    def test_own_audit_and_ancestors_are_ignored(self):
        self.assertEqual(run()['ownProcesses'], [])

    def test_app_running_from_release_folder_is_fatal(self):
        app = f'{HOME}/arcfork/work/release085-update.noindex/Airc.app/Contents/MacOS/Airc'
        r = run({900: (1, app, app + ' --data-dir x')})
        self.assertFalse(r['safe'])
        self.assertEqual(len(r['ownProcesses']), 1)

    def test_argument_naming_release_folder_is_fatal(self):
        r = run({901: (1, '/usr/bin/caffeinate', f'caffeinate -i -s python3 {HOME}/arcfork/work/release085/x.py')})
        self.assertFalse(r['safe'])

    def test_other_releases_and_longer_names_are_not_matched(self):
        r = run({902: (1, '/bin/zsh', f'zsh {HOME}/arcfork/work/release086/tail.sh'),
                 903: (1, '/bin/zsh', f'zsh {HOME}/arcfork/work/release0851/x'),
                 904: (1, '/bin/zsh', f'zsh {HOME}/arcfork/work/engine-rollback-4C4C44C1/x')})
        self.assertTrue(r['safe'], r['ownProcesses'])

    def test_folder_pattern(self):
        p = ta.folder_pattern(HOME, 'release085')
        for s in ['release085', 'release085/a', 'release085-tools', 'release085.x', "release085'"]:
            self.assertTrue(p.search(f'{HOME}/arcfork/work/{s}'), s)
        self.assertFalse(p.search(f'{HOME}/arcfork/work/release0850'))


class ExactFolderTests(unittest.TestCase):
    FOLDERS = ['~/arcfork/work/release085', '~/arcfork/work/release085-tools', '~/arcfork/work/release085-update.noindex']

    def go(self, procs, folders=None):
        return ta.audit('release085', OLD, home=HOME, procs={**BASE, **procs}, uuid_of=lambda p: OLD,
                        sha_of=lambda p: None, self_pid=SELF, folders=folders or self.FOLDERS)

    def test_running_agent_folder_not_in_the_rm_list_does_not_stop_cleanup(self):
        r = self.go({905: (1, '/usr/bin/swift-test', f'swift-test --package-path {HOME}/arcfork/work/release085-aidemo/p')})
        self.assertTrue(r['safe'], r['problems'])

    def test_process_in_a_listed_folder_is_fatal(self):
        self.assertFalse(self.go({906: (1, '/bin/zsh', f'zsh {HOME}/arcfork/work/release085/run.sh')})['safe'])
        self.assertFalse(self.go({907: (1, f'{HOME}/arcfork/work/release085-update.noindex/A.app/Contents/MacOS/A', '')})['safe'])

    def test_folders_outside_the_release_are_refused(self):
        for f in ['~/arcfork/work/engine-rollback-4C4C44C1', '~/arcfork/work/wkmem', '~/arcfork/updates-cache',
                  '~/arcfork/work/release085/../wkmem', '/', '~/arcfork/work/release0851']:
            self.assertFalse(self.go({}, [f])['safe'], f)



class EngineOutTests(unittest.TestCase):
    """kitvariant: a release on the non-official engine reports out/AircRelease as its promoted engine (informational)."""
    def test_release_engine_out_reads_aircrelease(self):
        seen = []
        def uuid_of(path):
            seen.append(path)
            return NEW if path.endswith('out/AircRelease/Airc Framework.framework/Airc Framework') else OLD
        r = ta.audit('release085', NEW, SIGNED, None, home=HOME, procs=dict(BASE), uuid_of=uuid_of, sha_of=lambda p: 'abc',
                     self_pid=SELF, engine_out='AircRelease')
        self.assertEqual((r['engineOut'], r['promotedEngineUUID'], r['engineIsPromoted']), ('AircRelease', NEW, True))
        self.assertTrue(any('out/AircRelease/' in s for s in seen))
        self.assertEqual(run()['engineOut'], 'AircOfficial')

    def test_unknown_engine_out_refused(self):
        with self.assertRaises(ValueError):
            ta.audit('release085', OLD, SIGNED, None, home=HOME, procs=dict(BASE), uuid_of=uuids(OLD, OLD),
                     sha_of=lambda p: 'abc', self_pid=SELF, engine_out='Airc')
        with self.assertRaises(SystemExit):
            ta.main(['--release', 'release085', '--engine-uuid', OLD, '--engine-out', 'Airc'])

if __name__ == '__main__':
    unittest.main()
