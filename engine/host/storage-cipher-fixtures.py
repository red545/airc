#!/usr/bin/env python3
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""Move ciphertext only between disposable host fixtures; never copy schemas."""
import json
from pathlib import Path
import sqlite3
import sys

mode, root_arg = sys.argv[1:3]
root = Path(root_arg).resolve()
assert (root / '.airc-cipher-fixture').read_text() == 'synthetic-only\n'
specs = {'Cookies': ('cookies', 'encrypted_value', ['host_key', 'name', 'path']),
         'Login Data': ('logins', 'password_value', ['origin_url', 'username_value'])}

if mode == 'export':
    result = []
    for filename, (table, column, keys) in specs.items():
        files = sorted((root / 'Chromium').rglob(filename))
        # Chromium also opens an empty bootstrap Default profile. It is not one
        # of the two host fixtures; never silently ignore data in that profile.
        default = root / 'Chromium' / 'Default' / filename
        if default in files:
            with sqlite3.connect(f'{default.as_uri()}?mode=ro', uri=True) as conn:
                assert conn.execute(f'SELECT count(*) FROM {table}').fetchone()[0] == 0
            files.remove(default)
        assert len(files) == 2, (filename, len(files))
        assert {db.relative_to(root / 'Chromium').parts[0] for db in files} == {
            'Profile One', 'Profile Two'}
        for db in files:
            with sqlite3.connect(f'{db.as_uri()}?mode=ro', uri=True) as conn:
                rows = conn.execute(f'SELECT {", ".join(keys)}, {column} FROM {table}').fetchall()
                assert rows and all(isinstance(row[-1], bytes) and row[-1] for row in rows)
                for row in rows:
                    result.append({'db': str(db.relative_to(root)),
                                   'identity': row[:-1], 'cipher': row[-1].hex()})
    print(json.dumps(result))
elif mode == 'import':
    records = json.load(sys.stdin)
    assert records
    for record in records:
        rel = Path(record['db'])
        assert not rel.is_absolute() and '..' not in rel.parts and rel.parts[0] == 'Chromium'
        db = (root / rel).resolve()
        assert root in db.parents and db.is_file()
        table, column, keys = specs[db.name]
        clause = ' AND '.join(f'{key}=?' for key in keys)
        with sqlite3.connect(db) as conn:
            assert conn.execute(f'SELECT count(*) FROM {table} WHERE {clause}', record['identity']).fetchone()[0] == 1
            data = bytes.fromhex(record['cipher'])
            assert data[:3] in [b'v10', b'v11']
            conn.execute(f'UPDATE {table} SET {column}=? WHERE {clause}', [data, *record['identity']])
    print(json.dumps({'updated_ciphertexts': len(records)}))
else:
    raise SystemExit('expected export or import')
