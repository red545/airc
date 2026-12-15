"""kit: outside page proof after the Vercel CLI reports READY for the pushed identity commit.

Derived, not hand-kept (release ports kept shifting "Included from" lines and dropping versions):
- /changelog: every published version has its anchor; the @@VERSION@@ section shows every heading, paragraph and list
  item of the staged notes.md (kitlib notes-expect) and links every URL the notes link;
- /features: every catalog row site-expectations.mjs computed (title and line), plus the What's new card picture;
- home and fixed strings (present/absent): kit/site-checks.json, maintained in the repo with the site.
"""
from pathlib import Path
from html.parser import HTMLParser
import hashlib, json, re, subprocess, sys

out = Path('@@OUT@@')
sys.path.insert(0, str(out / 'kit'))
import kitlib  # noqa: E402

d = json.loads((out / 'site-deployment-ready.json').read_text())
assert d['readyState'] == 'READY' and d['target'] == 'production', (d.get('readyState'), d.get('target'))
rev = (out / 'notes-revision.txt').read_text().strip()
sha = (d.get('meta') or {}).get('githubCommitSha')
if sha not in (None, rev):   # kitfix5b (release105): the identity's deployment was CANCELED by a later push
    ok, why = kitlib.site_descendant_ok(rev, sha, '@@NOTES_TREE@@')
    assert ok, f'READY deployment is for {sha}, not the pushed identity {rev}: {why}'
    print(f'NOTE READY deployment {why}')
proof = out / 'site-proof'; proof.mkdir(exist_ok=True)
checks = json.loads((out / 'kit/site-checks.json').read_text())
expected_site = json.loads((out / 'site-expected.json').read_text())
stage = Path((out / 'stage.txt').read_text().strip())
notes = (stage / 'notes.md').read_text()
norm = kitlib.normalized


class Text(HTMLParser):
    def __init__(self):
        super().__init__(); self.parts = []

    def handle_data(self, data):
        self.parts.append(data)


def text_of(html):
    t = Text(); t.feed(html); return norm(' '.join(t.parts))


problems = []


def need(ok, what):
    if not ok:
        problems.append(what)


results = {}
for page in ['features', 'changelog', '']:
    p = proof / ((page or 'home') + '.html')
    subprocess.run(['curl', '--http1.1', '--fail', '--silent', '--show-error', '--location', '--max-time', '45',
                    'https://aircbrowser.com/' + page + '?@@AGENT@@=@@VERSION@@', '-o', str(p)], check=True)
    raw = p.read_text(); text = text_of(raw)
    need('@@VERSION@@' in text, f'{page or "home"}: @@VERSION@@ not shown')
    if page == '':
        for s in checks['home_raw']:
            need(s in raw, 'home: ' + s)
        for s in checks['home_text']:
            need(kitlib.compact(s) in kitlib.compact(text), 'home: ' + s)
    elif page == 'features':
        ct = kitlib.compact(text)
        for row in expected_site['rows']:
            need(kitlib.compact(row['title']) in ct, 'features row title: ' + row['title'])
            need(kitlib.compact(row['line']) in ct, 'features row line: ' + row['title'])
        for s in checks['features_present']:
            need(kitlib.compact(s) in ct, 'features: ' + s)
        for s in checks['features_absent']:
            need(kitlib.compact(s) not in ct, 'features still shows: ' + s)
        shot = re.findall(r'src="(/_astro/whats-new-card[^"]+)"', raw)
        need(bool(shot), "What's new screenshot missing on /features")
        if shot:
            subprocess.run(['curl', '--http1.1', '--fail', '--silent', '--show-error', '--max-time', '45',
                            'https://aircbrowser.com' + shot[0], '-o', str(proof / 'whats-new-card.webp')], check=True)
            need((proof / 'whats-new-card.webp').read_bytes()[:4] == b'RIFF', "What's new card is not a webp")
    else:
        for version in expected_site['versions']:
            need('id="v' + version + '"' in raw, 'historical changelog missing: ' + version)
        assert 'id="v@@VERSION@@"' in raw and 'id="v@@PREV_VERSION@@"' in raw, 'changelog anchors missing'
        section = raw.split('id="v@@VERSION@@"', 1)[1].split('id="v@@PREV_VERSION@@"', 1)[0]
        current = text_of(section); cc = kitlib.compact(current)
        lines = kitlib.notes_expectations(notes)
        need(len(lines) > 3, 'notes.md gave no changelog lines')
        for line in lines:
            need(kitlib.compact(line) in cc, 'changelog @@VERSION@@ missing: ' + line[:100])
        for url in re.findall(r'\]\((https?://[^)\s]+)\)', notes):
            need(url.split('://', 1)[1] in section, 'changelog link missing: ' + url)
        for s in checks['changelog_absent']:
            need(kitlib.compact(s) not in cc, 'changelog still says: ' + s)
    results[page] = {'sha256': hashlib.sha256(p.read_bytes()).hexdigest(), 'verified': True}
if problems:
    print('\n'.join('FAIL ' + x for x in problems))
    print(f'FAIL site proof: {len(problems)} problems')
    sys.exit(1)
(proof / 'result.json').write_text(json.dumps({'passed': True, 'version': '@@VERSION@@', 'deploymentId': d['id'], 'readyState': 'READY',
                                                'sourceRevision': rev, 'pages': results}, indent=2) + '\n')
print('PASS Vercel READY and live features/changelog for @@VERSION@@ (home, features, changelog)')
