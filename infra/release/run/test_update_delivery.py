"""Release download checks. No network or app launches."""
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from templates.update_delivery import archive_sizes, check_delta, abort_without_retry  # noqa: E402

BUILD = '209901021230'
PREVIOUS = '209901011230'
START = f'downloading {BUILD} (idle timeout 20 s)\n'
FAIL = (START * 2 + 'aborted: download failed\ndownload stalled (-1001): retrying once in 5 s\n'
        'retry: checking again\n')
RETRIES = [FAIL.replace('retrying once in 5 s', f'retry {n} in {delay} s')
           for n, delay in enumerate((5, 30, 120), 1)]
READY = START + f'downloaded {BUILD}\nverified and extracted {BUILD}\nready {BUILD}: installs on quit\n'


def get(size, pid=42):
    return json.dumps(dict(processID=pid, subsystem='com.apple.CFNetwork', category='Diagnostics',
                           eventMessage='Did Finish: (null)\nLoader: request GET https://aircbrowser.com/<redacted>'
                                        f'\ntotal bytes: {size}\n'))


class UpdateDelivery(unittest.TestCase):
    def test_exact_previous_delta(self):
        delta = dict(file=f'Airc-{BUILD}-{PREVIOUS}.delta', size=400, verified=True)
        other = dict(file=f'Airc-{BUILD}-209812301230.delta', size=900, verified=True)
        archive = dict(file='Airc-9.8.7.zip', size=24000, verified=True)
        proof = dict(version='9.8.7', build=BUILD, verified=[archive, other, delta])
        self.assertEqual(archive_sizes(proof, PREVIOUS), [400, 24000])
        for bad in ([], [delta, delta], [dict(delta, verified=False)], [dict(delta, size=24000)]):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                archive_sizes(dict(proof, verified=[archive, other, *bad]), PREVIOUS)

    def test_verified_delta_on_first_try_or_after_both_initial_downloads_stalled(self):
        for log in (READY, FAIL + READY):
            with self.subTest(log=log):
                check_delta(log, BUILD, 42, [get(7200), get(24000, pid=43), get(400)], 400, 24000)

    def test_each_retry_can_recover_but_cannot_complete_a_zip(self):
        for count in range(1, 4):
            previous = ''.join(RETRIES[:count])
            check_delta(previous + READY, BUILD, 42, [get(400)], 400, 24000)
            for log, size in [(START + READY, 400), (READY, 24000)]:
                with self.assertRaises(ValueError):
                    check_delta(previous + log, BUILD, 42, [get(size)], 400, 24000)

    def test_only_explicit_same_delta_retry_can_add_a_start(self):
        delta = START.replace(' (', ' delta (')
        full = START.replace(' (', ' full (')
        retry = f'retrying delta {BUILD} after NSURLErrorDomain -1001\n'
        ready = READY.replace(START, delta)
        recovered = delta + retry + ready
        failed = ''.join(r.replace(START * 2, delta + retry + delta + full) for r in RETRIES)
        for log in [ready, recovered, failed + ready, failed + recovered]:
            check_delta(log, BUILD, 42, [get(400)], 400, 24000)
        for bad in [retry + ready, delta + ready, delta + retry * 2 + ready, delta + retry + recovered,
                    delta + retry + READY, delta + retry + full + ready, full + retry + ready,
                    delta + retry + READY.replace(START, full), recovered.replace(retry, retry.replace(BUILD, PREVIOUS)),
                    failed.replace(retry, '') + ready, failed.replace(full, delta) + ready, ready + retry]:
            with self.subTest(log=bad), self.assertRaises(ValueError):
                check_delta(bad, BUILD, 42, [get(400)], 400, 24000)
        for sizes in [[24000], [400, 24000], [400, 400], []]:
            with self.assertRaises(ValueError):
                check_delta(recovered, BUILD, 42, list(map(get, sizes)), 400, 24000)

    def test_excess_missing_or_out_of_order_retries_fail(self):
        for bad in [RETRIES[1], RETRIES[0] * 2, ''.join(RETRIES) + RETRIES[0], FAIL + RETRIES[1],
                    RETRIES[0].replace('5 s', '30 s'), RETRIES[0].replace('aborted:', '')]:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                check_delta(bad + READY, BUILD, 42, [get(400)], 400, 24000)

    def test_abort_grace_period_only_applies_to_latest_cycle(self):
        for previous in ['', FAIL, RETRIES[0], ''.join(RETRIES)]:
            self.assertFalse(abort_without_retry(previous))
            self.assertTrue(abort_without_retry(previous + START + 'aborted: failure'))
            self.assertFalse(abort_without_retry(previous + START + 'aborted: failure\ndownload stalled (-1001): retry 2 in 30 s'))

    def test_zip_fallback_or_no_retry_does_not_pass(self):
        for log in (START + READY, FAIL + START + READY, FAIL, FAIL + FAIL + READY,
                    READY + 'aborted: failed',
                    FAIL.replace('retry: checking again', '') + READY, READY.replace('verified', 'missing')):
            with self.subTest(log=log), self.assertRaises(ValueError):
                check_delta(log, BUILD, 42, [get(400)], 400, 24000)

    def test_missing_ambiguous_partial_or_unrelated_download_does_not_pass(self):
        for events in ([], [get(400, pid=43)], [get(399)], [get(24000)], [get(400), get(24000)],
                       [get(400), get(400)], [get(400).replace('Did Finish:', 'Did Receive:')],
                       [get(400).replace('aircbrowser.com', 'example.com')]):
            with self.subTest(events=events), self.assertRaises(ValueError):
                check_delta(FAIL + READY, BUILD, 42, events, 400, 24000)


if __name__ == '__main__':
    unittest.main()
