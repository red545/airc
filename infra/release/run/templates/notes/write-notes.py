# kit: @@VERSION@@ notes + What's new titles from the release's own notes/lines.json (no hand-edited script).
# argv[1:] = optional extra items: keys of lines.json "extras", appended after "lines" (e.g. a feature that lands
# just before the freeze; freeze.sh passes them through from auto-freeze / freeze-run).
# lines.json: {"intro": "makes Airc open faster", "subject": "Airc opens faster",
#              "lines": [{"lead": ..., "rest": ..., "title": ..., "detail": ..., "action": "none", "icon": "bolt",
#                         "image": null}], "extras": {"<name>": {<same as a line>}}}
# Checked against the landed commits by the release agent; this writer only formats.
import json, pathlib, re, sys, textwrap

N = pathlib.Path('@@NOTES_TREE@@')
art = pathlib.Path('@@OUT@@')
spec = json.loads((art / 'notes/lines.json').read_text())
extras = spec.get('extras', {})
unknown = [x for x in sys.argv[1:] if x not in extras]
assert not unknown, f'unknown extra items {unknown} (known: {sorted(extras)})'
L = list(spec['lines']) + [extras[x] for x in sys.argv[1:]]
assert 1 <= len(L) <= 7, len(L)
for l in L:
    assert len(l['lead']) <= 120 and len(l['title']) <= 26 and 60 < len(l['detail']) <= 280, (l['lead'], l['title'], len(l['detail']))
    assert not l['lead'].endswith('.'), 'lead without the final full stop: ' + l['lead']
    assert 'TODO' not in json.dumps(l), l


def _fill(b):  # release072: the lead-in stays on one line (whatsnew.py matches "- **…**" per line)
    head, sep, rest = b.partition('** ')
    return textwrap.fill(head.replace(' ', ' ') + sep + rest, 117, subsequent_indent='  ', break_on_hyphens=False,
                         break_long_words=False).replace(' ', ' ')


bullets = [_fill(f"- **{l['lead']}.** {l['rest']}") for l in L]
para = textwrap.fill(f"This update {spec['intro']}. It includes everything from @@PREV_VERSION@@. The release manifest "
                     'records the exact build, source and checksums.', 117)
p = N / 'docs/release-notes-beta.md'
t = p.read_text()
assert t.startswith('# Airc @@PREV_VERSION@@ public beta'), 'notes do not start with the previous release: ' + t[:40]
m = re.search(r'^## New since (\S+)\n', t, re.M)
assert m, 'no "## New since" heading in the previous notes'
head, rest = t[:m.start()], t[m.end():]
assert f'## Included from {m.group(1)}\n' in rest, f'no "## Included from {m.group(1)}" in the previous notes'
new = f"""# Airc @@VERSION@@ public beta

Airc is an Arc-style browser with a native macOS interface on Chromium @@CHROMIUM@@.
{para}

- **Mac:** Apple silicon only, macOS 14 or later. Tested on macOS 26.
- **Installing:** open the signed, notarized DMG and drag Airc to Applications.
- **Updates:** Stable checks automatically. Choose Nightly in Settings → General to try newer builds.
  Switching back never downgrades your data.

## New since @@PREV_VERSION@@

""" + '\n'.join(bullets) + """

## Included from @@PREV_VERSION@@
"""
p.write_text(new + rest)
tp = N / 'scripts/release/whatsnew-titles.json'
titles = json.loads(tp.read_text())
for l in L:
    titles[l['lead']] = {'title': l['title'], 'detail': l['detail'], 'action': l.get('action', 'none'), 'image': l.get('image')}
tp.write_text(json.dumps(titles, indent=2, ensure_ascii=False) + '\n')
(art / 'notes/icons.json').write_text(json.dumps({l['title']: l['icon'] for l in L if l.get('icon')}, ensure_ascii=False) + '\n')
print('notes written:', sys.argv[1:] or 'no extras', len(L), 'lines')
