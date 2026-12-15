# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""release106's (0.1.93) kit fix, no Mac needed: kit.json new_scripts_ruled lets plan-fix pass scenario names the planner
calls new (relaunch halves in a changed Debug file without a catalog row) only when the lead ruled them, by exact name.
Run: python3 -m unittest infra/release/run/test_release106_kit.py"""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent


def run_plan_fix(d: Path, new_scripts, kit_extra):
    (d / 'kit.json').write_text(json.dumps(dict(gate_force=[], gate_need=[], gate_add=[], **kit_extra)))
    (d / 'plan.json').write_text(json.dumps(dict(gate=[], tail=[], new_scripts=new_scripts)))
    src = (HERE / 'templates/plan-fix.py').read_text().replace('@@OUT@@', str(d)).replace('@@AGENT@@', 'release999')
    (d / 'plan-fix.py').write_text(src)
    r = subprocess.run([sys.executable, str(d / 'plan-fix.py'), str(d / 'plan.json')], capture_output=True, text=True)
    return r.returncode, r.stdout, json.loads((d / 'plan.json').read_text())


class NewScriptsRuled(unittest.TestCase):
    NEW = ['paritytodayfolders-read', 'paritytodayfolders-write']

    def test_unruled_new_scripts_stop(self):
        with tempfile.TemporaryDirectory() as t:
            rc, out, _ = run_plan_fix(Path(t), self.NEW, {})
            self.assertEqual(rc, 1)
            self.assertIn("new scripts without an entry: ['paritytodayfolders-read', 'paritytodayfolders-write']", out)

    def test_ruled_names_pass_and_are_recorded(self):
        ruled = {s: 'LEAD 2026-12-15T07:40Z: not new' for s in self.NEW}
        with tempfile.TemporaryDirectory() as t:
            rc, out, plan = run_plan_fix(Path(t), self.NEW, dict(new_scripts_ruled=ruled))
            self.assertEqual(rc, 0, out)
            self.assertIn('ruled not new: LEAD 2026-12-15T07:40Z', out)
            self.assertEqual(plan['new_scripts_ruled'], ruled)

    def test_only_exact_names_with_a_ruling(self):
        with tempfile.TemporaryDirectory() as t:
            rc, out, _ = run_plan_fix(Path(t), self.NEW + ['brandnew'],
                                      dict(new_scripts_ruled={'paritytodayfolders-read': 'LEAD x: ok',
                                                              'paritytodayfolders-write': '  '}))
            self.assertEqual(rc, 1)
            self.assertIn("new scripts without an entry: ['paritytodayfolders-write', 'brandnew']", out)


if __name__ == '__main__':
    unittest.main()
