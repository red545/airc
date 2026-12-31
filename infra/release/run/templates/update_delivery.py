"""Decide whether the scratch updater actually fetched the previous build's delta."""
import json
import re


def archive_sizes(proof, previous):
    """Only take sizes from the release's verified public files."""
    names = (f'Airc-{proof["build"]}-{previous}.delta', f'Airc-{proof["version"]}.zip')
    sizes = []
    for name in names:
        record, = (r for r in proof['verified'] if r['file'] == name)
        if record['verified'] is not True or type(record['size']) is not int or record['size'] <= 0:
            raise ValueError(f'Unverified public archive: {name}')
        sizes.append(record['size'])
    if sizes[0] == sizes[1]:
        raise ValueError('Delta and full archive lengths are indistinguishable')
    return sizes


RETRY_START = 'retry: checking again'
RETRY_DELAYS = (5, 30, 120)


def abort_without_retry(text):
    """The delegate can log a retry shortly after Sparkle reports an abort."""
    current = text.rsplit(RETRY_START, 1)[-1]
    return 'aborted:' in current and 'download stalled' not in current


def check_attempts(cycle, build, *, failed):
    """Only a labelled, in-order delta retry can add a second start to a successful cycle."""
    start = 'downloading ' + build
    events = []
    for line in cycle.splitlines():
        if 'retrying delta ' in line:
            if f'retrying delta {build} after ' not in line:
                raise ValueError('Mismatched delta retry')
            events.append('retry')
        elif start in line:
            # Older clients omit the archive kind. Preserve their original limits.
            suffix = line.split(start, 1)[1]
            events.append('legacy' if suffix.startswith(' (') else suffix.strip().split(' ')[0])
    delta = ['delta', 'retry', 'delta']
    allowed = ([['legacy'], ['legacy', 'legacy'], ['full'], ['delta', 'full'], delta + ['full']]
               if failed else [['legacy'], ['delta'], delta])
    if events not in allowed:
        raise ValueError('Unexpected archive sequence or ZIP fallback: ' + str(events))


def check_delta(text, build, pid, stream, delta_size, zip_size):
    """Verify each failed cycle separately, including the single retry of older clients."""
    *failed, final = text.split(RETRY_START)
    start = 'downloading ' + build
    if (len(failed) > len(RETRY_DELAYS) or 'download stalled' in final or 'retry skipped' in text
            or len(re.findall(r'retrying once|retry [0-9]+ in ', text)) != len(failed)):
        raise ValueError('Unmatched or excess quiet retry')
    for index, previous in enumerate(failed):
        expected = f'retry {index + 1} in {RETRY_DELAYS[index]} s'
        # Up to and including 0.1.106 the client only reschedules once.
        if len(failed) == 1 and 'retrying once in 5 s' in previous:
            expected = 'retrying once in 5 s'
        abort = previous.find('aborted:')
        stall = previous.find('download stalled')
        check_attempts(previous, build, failed=True)
        if (previous.count('aborted:') != 1
                or previous.count('download stalled') != 1 or not previous.rfind(start) < abort < stall
                or expected not in previous[stall:].splitlines()[0]):
            raise ValueError('Missing failed download or invalid quiet retry sequence')
    if ('aborted:' in final or 'verified and extracted ' + build not in final
            or 'ready ' + build + ': installs on quit' not in final):
        raise ValueError('Final cycle did not verify and stage the expected update')
    check_attempts(final, build, failed=False)
    if not final.rfind(start) < final.rfind('verified and extracted ' + build) < final.rfind('ready ' + build):
        raise ValueError('Delta download, extraction and staging out of order')

    # CFNetwork redacts URL paths. Its task response_bytes includes wire encoding.
    # "Did Finish" records the decoded GET length. Never count a partial response,
    # another process, or a ZIP that succeeded after the delta request failed.
    completed = []
    for line in stream:
        if 'Did Finish:' not in line:
            continue
        try:
            event = json.loads(line)
        except json.JSONDecodeError:
            continue
        if (event.get('processID') != pid or event.get('subsystem') != 'com.apple.CFNetwork'
                or event.get('category') != 'Diagnostics'):
            continue
        message = event.get('eventMessage', '')
        if 'Did Finish:' not in message or 'Loader: request GET https://aircbrowser.com/' not in message:
            continue
        size = re.search(r'\btotal bytes: (\d+)', message)
        if size and int(size[1]) in (delta_size, zip_size):
            completed.append(int(size[1]))
    if completed != [delta_size]:
        raise ValueError(f'Expected one completed {delta_size}-byte delta, got archive lengths {completed}')
