"""@@AGENT@@ (lead 01:20 hard rule): a smoke that ran 0 assertions or 0 rows FAILS, whatever its exit code said.
release056's port lost pj-rows.txt, and the profile smokes "passed" with 0 rows in 0.1.74.

  zero-guard.py log <dir|log.txt> [min]     Debug check: >= min '^PASS ' lines (default 1) and no FAIL/FAIL-ENV/ENGINE-FAIL
  zero-guard.py steps <evidence dir> [min]  signed smoke: result.json passed=true and >= min steps.jsonl lines (default 3)
  zero-guard.py rows <evidence dir> [min]   timeline: result.json rows >= min (default 1);
                                            linkpaint/launchcount: every app has a verdict and >= min rows
Prints one GUARD line and exits 0 (PASS) or 1 (FAIL). A missing or unreadable file is a FAIL."""
import json, os, re, sys
from pathlib import Path

def main(kind, path, minimum):
    p = Path(path)
    if kind == 'log':
        log = p/'log.txt' if p.is_dir() else p
        text = log.read_text(errors='replace')
        passed = len(re.findall(r'(?m)^PASS ', text)); fails = re.findall(r'(?m)^(?:FAIL|FAIL-ENV|ENGINE-FAIL) .*$', text)
        allow = os.environ.get('ZG_ALLOW')  # release088: one exact lead-ruled line may be allowed (at most 1)
        known = [f for f in fails if allow and allow in f][:1]
        failed = len(fails) - len(known)
        return passed >= minimum and failed == 0, f'{passed} PASS (want >= {minimum}), {failed} FAIL' + (f', 1 KNOWN (lead-ruled): {known[0]}' if known else '')
    result = json.loads((p/'result.json').read_text())
    if kind == 'steps':
        steps = sum(1 for line in (p/'steps.jsonl').read_text().splitlines() if line.strip())
        return result.get('passed') is True and steps >= minimum, f"passed={result.get('passed')}, {steps} steps (want >= {minimum})"
    if kind == 'rows':
        if 'apps' in result:
            apps = result['apps']; counts = [len(a.get('rows') or []) for a in apps]
            ok = bool(apps) and all(a.get('verdict') for a in apps) and min(counts) >= minimum
            return ok, f'{len(apps)} apps, rows {counts} (want >= {minimum} each, with a verdict)'
        rows = len(result.get('rows') or [])
        return rows >= minimum, f'{rows} rows (want >= {minimum})'
    raise SystemExit('unknown kind ' + kind)

if __name__ == '__main__':
    kind, path = sys.argv[1], sys.argv[2]
    minimum = int(sys.argv[3]) if len(sys.argv) > 3 else {'log': 1, 'steps': 3, 'rows': 1}[kind]
    try: ok, why = main(kind, path, minimum)
    except Exception as e: ok, why = False, f'unreadable evidence: {e!r}'
    print(f"GUARD {'PASS' if ok else 'FAIL'} {kind} {path}: {why}", flush=True)
    raise SystemExit(0 if ok else 1)
