"""tools/harness/pick.py (which in-game suites a change needs) and tools/testsel.py (offline test selection).

The guards here are what keeps change-based selection from silently skipping a suite: every repo file must match a
rule, every suite must be in an area, the safety suites must run on every change that can move, swap or draw a car.
"""
import os
import subprocess
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
from harness import pick, suites  # noqa: E402
import testsel  # noqa: E402

EXT = pick.EXT


class Guards(unittest.TestCase):
    def test_every_repo_file_matches_a_rule(self):
        files = subprocess.run(['git', '-C', ROOT, 'ls-files'], capture_output=True, text=True).stdout.split()
        if not files:
            self.skipTest('not a git checkout')
        unmapped = [f for f in files if pick.areas_of(f) is None]
        self.assertEqual(unmapped, [], 'add these to pick.FILE_AREAS (unmatched files select every suite)')

    def test_every_mod_lua_module_has_its_own_rule(self):
        # 'mod/*' style catch-alls must not swallow a new module into the wrong area
        for f in sorted(os.listdir(os.path.join(ROOT, EXT))):
            if f.endswith('.lua'):
                self.assertTrue(any(p == EXT + f for p, _ in pick.FILE_AREAS), f'{f}: no rule of its own')

    def test_every_suite_is_in_an_area(self):
        mapped = {s for v in pick.AREA_SUITES.values() for s in v} | set(pick.SMOKE) | set(pick.SAFETY)
        missing = [n for n in suites.SUITES if n not in mapped and n not in pick.MANUAL]
        self.assertEqual(missing, [], 'add these suites to pick.AREA_SUITES')

    def test_areas_are_known(self):
        known = set(pick.AREA_SUITES) | {'CONFIG'}
        for pat, areas in pick.FILE_AREAS:
            for a in areas:
                self.assertIn(a, known, pat)
        self.assertTrue(pick.SAFETY_AREAS <= set(pick.AREA_SUITES))


class Select(unittest.TestCase):
    names = list(suites.SUITES) + ['contact-i405']

    def sel(self, *files):
        picked, _ = pick.select(list(files), self.names, base=None)
        return picked

    def test_docs_only_needs_no_game(self):
        self.assertEqual(self.sel('docs/HARNESS.md', 'tests/lua/test_micro.lua', 'tools/make_zip.py'), {})

    def test_swap_code_runs_smoke_and_the_never_touch_checks(self):
        for f in ('tiers.lua', 'real.lua', 'fleet.lua', 'match.lua', 'micro.lua', 'puppets.lua', 'nearmodels.lua',
                  'fade.lua', 'lanefix.lua', 'ground.lua', 'main.lua', 'cars.lua', 'motion.lua', 'world.lua'):
            p = self.sel(EXT + f)
            for s in ['smoke'] + pick.SAFETY:
                self.assertIn(s, p, f'{f} -> {s}')

    def test_data_builders_run_data_suites(self):
        self.assertIn('load-i405', self.sel('tools/build_us.py'))

    def test_config_line_with_several_keys(self):
        self.assertEqual(pick._KEYS.findall("  High = { nearCap = 28, farCap = 40 },"), ['High', 'nearCap', 'farCap'])
        self.assertEqual(pick._KEYS.findall("  if a == b then"), [])

    def test_ui_only_runs_smoke(self):
        self.assertEqual(sorted(self.sel(EXT + 'report.lua', 'mod/ui/modules/apps/hwTrafficReportBug/app.js')),
                         ['smoke'])

    def test_unknown_file_runs_everything(self):
        p = self.sel('mod/lua/ge/extensions/hwTraffic/brandnew.lua')
        self.assertEqual(set(p), set(pick.release(self.names)))

    def test_suite_in_no_area_runs_on_mod_changes(self):
        p, _ = pick.select([EXT + 'report.lua'], self.names + ['brand-new-suite'])
        self.assertIn('brand-new-suite', p)

    def test_changed_steps_run(self):
        p, _ = pick.select(['tools/harness/lod_trace.lua'], self.names, step_changes=['lod-cycle'])
        self.assertEqual(list(p), ['lod-cycle'])

    def test_config_without_base_is_every_area(self):
        p = self.sel(EXT + 'config.lua')
        self.assertEqual(set(p), set(pick.release(self.names)))

    def test_release_is_every_suite_but_the_manual_ones(self):
        r = pick.release(suites.SUITES)
        self.assertEqual(set(r), set(suites.SUITES) - pick.MANUAL)


class TestSel(unittest.TestCase):
    def test_record_and_select(self):
        rec = {'a': testsel.record(['tools/testsel.py', 'tests/py/no_such_file.py'])}
        self.assertEqual(testsel.select(['a', 'b'], rec), ([('b', 'no passing run recorded')], ['a']))
        rec['a']['deps']['tools/testsel.py'] = 'old'
        self.assertIn('changed', testsel.why_selected('a', rec))
        rec = {'a': testsel.record([testsel.ALWAYS])}
        self.assertIsNotNone(testsel.why_selected('a', rec))

    def test_missing_file_that_appears_counts(self):
        rec = {'a': {'deps': {'tools/testsel.py': None}}}
        self.assertIn('is new', testsel.why_selected('a', rec))

    def test_folder_listing(self):
        rec = {'a': testsel.record(['dir:tools'])}
        self.assertIsNone(testsel.why_selected('a', rec))
        rec['a']['deps']['dir:tools'] = 'old listing'
        self.assertIsNotNone(testsel.why_selected('a', rec))

    def test_paths_outside_the_repo_are_ignored(self):
        self.assertIsNone(testsel.rel_in_repo('/tmp/x.lua'))
        self.assertIsNone(testsel.rel_in_repo(os.path.join(ROOT, 'tools', '__pycache__', 'x.pyc')))
        self.assertEqual(testsel.rel_in_repo(os.path.join(ROOT, 'tools', 'testsel.py')), 'tools/testsel.py')


if __name__ == '__main__':
    unittest.main()
