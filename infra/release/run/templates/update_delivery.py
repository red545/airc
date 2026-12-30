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


def check_delta(text, build, pid, stream, delta_size, zip_size):
    """A failed cycle can try both delta and ZIP before Airc starts its one quiet retry."""
    previous, marker, final = text.rpartition('retry: checking again')
    if text.count('retrying once') != int(bool(marker)) or 'retry: checking again' in previous:
        raise ValueError('Unmatched or repeated quiet retry')
    start = 'downloading ' + build
    if marker and not (1 <= previous.count(start) <= 2 and 'aborted:' in previous
                       and 'download stalled' in previous and 'retrying once' in previous):
        raise ValueError('Missing failed download before quiet retry')
    if ('aborted:' in final or 'verified and extracted ' + build not in final
            or 'ready ' + build + ': installs on quit' not in final):
        raise ValueError('Final cycle did not verify and stage the expected update')
    if final.count(start) != 1:
        raise ValueError('Delta fell back to the full ZIP in the successful cycle; this proof requires delta use')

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
