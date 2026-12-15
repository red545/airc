# kit: @@VERSION@@ notes + What's new titles from the release's own notes/lines.json (no hand-edited script).
# argv[1:] = optional extra items: keys of lines.json "extras", appended after "lines" (e.g. a feature that lands
# just before the freeze; freeze.sh passes them through from auto-freeze / freeze-run).
# --check [--exact] [extras...]: only check lines.json against the rules below (kit preflight and the start of freeze.sh run it,
# so a too-long title stops there with a clear message, not at the freeze; release094's first freeze failed on one).
# lines.json: {"intro": "makes Airc open faster", "subject": "Airc opens faster",
#              "lines": [{"lead": ..., "rest": ..., "title": ..., "detail": ..., "action": "none", "icon": "bolt",
#                         "image": null}], "extras": {"<name>": {<same as a line>}},
#              "drop": ["<lead-in of an older release's bullet>"]}
# "drop" (optional, release105): bullets of older sections that are no longer true once this release ships (a
# "Known issue" this release fixes). Each is the exact bold lead-in without the full stop; it must match exactly one
# bullet below "## Included from", or the writer stops. Removed in the notes commit, so the live notes keep the line
# until this release is published.
# Checked against the landed commits by the release agent; this writer only formats.
import json, pathlib, re, sys, textwrap

N = pathlib.Path('@@NOTES_TREE@@')
art = pathlib.Path('@@OUT@@')
# The same limits as scripts/release/whatsnew.py (TITLE_MAX, LEAD_MAX, DETAIL_MAX, MAX_PER_RELEASE) and make-notes.sh
# (detail > 60: WhatsNewTests fail on short details).
TITLE_MAX, LEAD_MAX, DETAIL_MIN, DETAIL_MAX, MAX_LINES = 26, 120, 61, 280, 7
ACTIONS = []  # whatsnew.py ACTIONS ("Show me" targets) from the notes tree, else the tooling tree; unchecked if neither
for _t in (N, pathlib.Path('@@TREE@@')):
    try:
        _m = re.search(r'^ACTIONS = (\[[^\]]*\])', (_t / 'scripts/release/whatsnew.py').read_text(), re.M)
    except OSError:
        continue
    if _m:
        ACTIONS = __import__('ast').literal_eval(_m.group(1))
        break


def problems(spec, extra_names, all_extras=False):
    """Readable rule violations of lines.json for these extra items (all_extras: also every extra on its own)."""
    extras = spec.get('extras', {})
    out = []
    unknown = [x for x in extra_names if x not in extras]
    if unknown:
        out.append(f'unknown extra items {unknown} (known: {sorted(extras)})')
    for k in ('intro', 'subject'):
        v = spec.get(k)
        if not isinstance(v, str) or not v.strip() or 'TODO' in v:
            out.append(f'"{k}" is missing or still TODO')
    lines = list(spec.get('lines', []))
    named = [(f'lines[{i}]', l) for i, l in enumerate(lines)] + [(f'extras.{x}', extras[x]) for x in extra_names if x in extras]
    n = len(named)
    if not 1 <= n <= MAX_LINES:
        out.append(f'{n} What\'s New items ({len(lines)} lines + {n - len(lines)} extras): 1 to {MAX_LINES} allowed')
    if all_extras:
        named += [(f'extras.{x}', l) for x, l in extras.items() if x not in extra_names]
    for where, l in named:
        if not isinstance(l, dict):
            out.append(f'{where}: not an object')
            continue
        miss = [k for k in ('lead', 'rest', 'title', 'detail') if not isinstance(l.get(k), str) or not l[k].strip()]
        if miss:
            out.append(f'{where}: missing {", ".join(miss)}')
            continue
        lead, title, detail = l['lead'], l['title'], l['detail']
        if len(title) > TITLE_MAX:
            out.append(f'{where}: What\'s New title {title!r} is {len(title)} characters, at most {TITLE_MAX} (lead {lead!r})')
        if len(lead) > LEAD_MAX:
            out.append(f'{where}: lead {lead[:40]!r}... is {len(lead)} characters, at most {LEAD_MAX}')
        if not DETAIL_MIN <= len(detail) <= DETAIL_MAX:
            out.append(f'{where}: detail of {title!r} is {len(detail)} characters, {DETAIL_MIN} to {DETAIL_MAX} allowed')
        if lead.endswith('.'):
            out.append(f'{where}: lead must not end with the full stop (the writer adds it): {lead!r}')
        if any('\n' in l[k] for k in ('lead', 'title', 'detail')):
            out.append(f'{where}: line break in lead, title or detail')
        if 'TODO' in json.dumps(l):
            out.append(f'{where}: still has TODO')
        icon = l.get('icon')
        if icon is not None and not re.fullmatch(r'[a-z0-9]+(\.[a-z0-9]+)*', str(icon)):
            out.append(f'{where}: icon {icon!r} is not an SF Symbol name')
        action = l.get('action', 'none')
        if action not in (None, 'none') and ACTIONS and action not in ACTIONS:
            out.append(f'{where}: action {action!r} is not "none" or one of whatsnew.py ACTIONS ({", ".join(ACTIONS)})')
    drop = spec.get('drop', [])
    if not isinstance(drop, list) or not all(isinstance(d, str) and d.strip() and not d.endswith('.') for d in drop):
        out.append('"drop" must be a list of bullet lead-ins without the final full stop')
    return out


def drop_bullets(text, leads):
    """Remove each older bullet whose bold lead-in is exactly one of leads (with its continuation lines)."""
    lines = text.split('\n')
    for lead in leads:
        hits = [i for i, l in enumerate(lines) if l.startswith(f'- **{lead}.**')]
        if len(hits) != 1:
            sys.exit(f'drop: {lead!r} matches {len(hits)} bullets in the older notes, need exactly 1')
        i = hits[0]; j = i + 1
        while j < len(lines) and lines[j].startswith('  '):
            j += 1
        del lines[i:j]
    return '\n'.join(lines)


if __name__ == '__main__' and sys.argv[1:2] == ['--check']:
    exact = sys.argv[2:3] == ['--exact']   # freeze.sh: exactly these extras; preflight: every extra on its own too
    names = sys.argv[3:] if exact else sys.argv[2:]
    errs = problems(json.loads((art / 'notes/lines.json').read_text()), names, all_extras=not exact and not names)
    for e in errs:
        print('notes/lines.json:', e)
    print('notes/lines.json: ' + ('OK' if not errs else f'{len(errs)} problem(s)'))
    sys.exit(1 if errs else 0)

spec = json.loads((art / 'notes/lines.json').read_text())
extras = spec.get('extras', {})
errs = problems(spec, sys.argv[1:])
if errs:
    sys.exit('notes/lines.json breaks the What\'s New rules:\n  ' + '\n  '.join(errs))
L = list(spec['lines']) + [extras[x] for x in sys.argv[1:]]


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
rest = drop_bullets(rest, spec.get('drop', []))
p.write_text(new + rest)
tp = N / 'scripts/release/whatsnew-titles.json'
titles = json.loads(tp.read_text())
for l in L:
    titles[l['lead']] = {'title': l['title'], 'detail': l['detail'], 'action': l.get('action', 'none'), 'image': l.get('image')}
tp.write_text(json.dumps(titles, indent=2, ensure_ascii=False) + '\n')
(art / 'notes/icons.json').write_text(json.dumps({l['title']: l['icon'] for l in L if l.get('icon')}, ensure_ascii=False) + '\n')
print('notes written:', sys.argv[1:] or 'no extras', len(L), 'lines')
