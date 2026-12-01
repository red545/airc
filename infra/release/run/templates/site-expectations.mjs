// kit: what the live /features and /changelog pages must show after this release, from the notes worktree's own
// catalog and changelog files (no hand-kept version or title lists: release ports kept dropping one).
// Writes site-expected.json {versions, rows} for verify-site.py. Every catalog "since" version must be published.
import { readFileSync, readdirSync, writeFileSync } from 'node:fs';
import assert from 'node:assert/strict';
import { groups, shown } from '@@NOTES_TREE@@/apps/marketing/src/data/catalog.ts';
import { publishedHistory } from '@@NOTES_TREE@@/apps/marketing/src/lib/published-history.mjs';
const dir = '@@NOTES_TREE@@/apps/marketing/src/content/changelog';
const files = readdirSync(dir).filter(n => /^\d+\.\d+\.\d+\.md$/.test(n));
const entries = Object.fromEntries(files.map(n => ['/notes/' + n, readFileSync(dir + '/' + n, 'utf8')]));
const versions = files.map(n => n.slice(0, -3)).filter(v => v !== '@@VERSION@@');
assert.ok(versions.includes('@@PREV_VERSION@@'), 'previous release @@PREV_VERSION@@ has no changelog file');
const history = publishedHistory(versions.map(version => ({ version, channel: 'stable', build: '202611152216', date: '2026-11-13T10:00:00Z' })), entries);
const rows = groups.flatMap(g => g.features).filter(f => shown(f, history, false));
for (const since of new Set(groups.flatMap(g => g.features).map(f => f.since))) {
  if (/^0\.1\.[0-9]+$/.test(since) && since !== '@@VERSION@@') assert.ok(history.has(since), 'Shipped version lost: ' + since);
}
assert.ok(rows.length > 0, 'no catalog rows shown');
writeFileSync('@@OUT@@/site-expected.json', JSON.stringify({ versions: [...history.keys()], rows }, null, 2) + '\n');
console.log(`site expectations: ${history.size} versions, ${rows.length} feature rows`);
