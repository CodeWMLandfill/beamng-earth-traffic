#!/usr/bin/env python3
"""The Python tests (tests/py/test_*.py), one module per process, with --changed selection (tools/testsel.py).

    python tools/run_pytests.py            # every module (what `python -m unittest discover tests/py` runs)
    python tools/run_pytests.py --changed  # only modules whose inputs changed since they last passed
    python tools/run_pytests.py --all      # every module (releases)

Each module runs in its own interpreter with an audit hook that records every repo file it opens or imports
(.testcache/py.json). A folder it lists counts by its file names; a module that starts a process is marked untraceable and always runs.
Exit code 1 if anything fails.
"""
import concurrent.futures
import glob
import json
import os
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testsel  # noqa: E402

ROOT = testsel.ROOT

# runs inside the child: argv = [module path, output json]
CHILD = r'''
import os, sys, json, unittest
mod_path, out = sys.argv[1], sys.argv[2]
seen, dirs, wrote, always = set(), set(), set(), []
def hook(ev, args):
    if ev == 'open' and args and isinstance(args[0], (str, bytes)):
        mode = args[1] if len(args) > 1 and isinstance(args[1], str) else 'r'
        p = args[0].decode() if isinstance(args[0], bytes) else args[0]
        (wrote if any(c in mode for c in 'wax') else seen).add(os.path.abspath(p))
    elif ev in ('subprocess.Popen', 'os.system', 'os.exec', 'os.spawn', 'os.posix_spawn', 'os.startfile'):
        always.append(ev)
    elif ev in ('os.listdir', 'os.scandir'):
        d = args[0] if args and args[0] is not None else '.'
        if isinstance(d, (str, bytes)):
            dirs.add(os.path.abspath(d.decode() if isinstance(d, bytes) else d))
sys.addaudithook(hook)
sys.path.insert(0, os.path.dirname(mod_path))
name = os.path.basename(mod_path)[:-3]
suite = unittest.defaultTestLoader.loadTestsFromName(name)
res = unittest.TextTestRunner(verbosity=1, stream=sys.stderr).run(suite)
mods = [getattr(m, '__file__', None) for m in list(sys.modules.values())]
seen.update(os.path.abspath(f) for f in mods if isinstance(f, str))
with open(out, 'w') as f:
    json.dump({'ok': res.wasSuccessful(), 'run': res.testsRun, 'skipped': len(res.skipped),
               'files': sorted(seen), 'dirs': sorted(dirs), 'wrote': sorted(wrote), 'always': always}, f)
'''


def runtime_id():
    return testsel.runtime_tag(sys.version)


def run_module(path):
    """(name, ok, output, deps or None)"""
    rel = os.path.relpath(path, ROOT).replace(os.sep, '/')
    fd, out = tempfile.mkstemp(suffix='.json')
    os.close(fd)
    try:
        p = subprocess.run([sys.executable, '-c', CHILD, path, out], cwd=ROOT, capture_output=True, text=True)
        try:
            with open(out, encoding='utf-8') as f:
                r = json.load(f)
        except (OSError, ValueError):
            return rel, False, p.stdout + p.stderr, None
    finally:
        os.unlink(out)
    deps = {d for d in (testsel.rel_in_repo(f) for f in r['files']) if d}
    deps |= {d for d in (testsel.rel_in_repo(x, folder=True) for x in r['dirs']) if d}
    deps.add(rel)
    # what the module writes itself (a golden file it rebuilds) is its output, not an input
    deps -= {d for d in (testsel.rel_in_repo(f) for f in r['wrote']) if d}
    if r['always']:
        deps.add(testsel.ALWAYS)
    ok = r['ok'] and p.returncode == 0
    # a module with skipped tests (a missing package) did not test everything: no record, so it runs every time
    return rel, ok, p.stdout + p.stderr, (sorted(deps) if not r['skipped'] else None)


def main():
    changed = '--changed' in sys.argv and '--all' not in sys.argv
    files = sorted(glob.glob(os.path.join(ROOT, 'tests', 'py', 'test_*.py')))
    rel = {f: os.path.relpath(f, ROOT).replace(os.sep, '/') for f in files}
    rid = runtime_id()
    if changed:
        sel, skip = testsel.select([rel[f] for f in files], testsel.load('py', rid))
        for n, why in sel:
            print(f'  run   {n}: {why}')
        print(f'--changed: {len(sel)} of {len(files)} test modules to run, {len(skip)} unchanged since they passed\n')
        keep = {n for n, _ in sel}
        files = [f for f in files if rel[f] in keep]
    t0 = time.time()
    with concurrent.futures.ThreadPoolExecutor(max_workers=os.cpu_count() or 4) as ex:
        results = list(ex.map(run_module, files))
    failed = [r for r in results if not r[1]]
    for name, ok, output, _ in results:
        last = [ln for ln in output.strip().splitlines() if ln.strip()][-1:] or ['']
        print(f'  {"ok  " if ok else "FAIL"}  {name}  {last[0]}')
        if not ok:
            print(output)
    testsel.update('py', rid, {name: (ok if deps is not None or not ok else None, deps)
                               for name, ok, _, deps in results}, t0=t0)
    print(f'\n{len(results) - len(failed)} modules passed, {len(failed)} failed in {time.time() - t0:.1f} s')
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
