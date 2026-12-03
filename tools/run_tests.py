#!/usr/bin/env python3
"""Offline tests for the hwTraffic Lua core, run in LuaJIT 2.1 (the same VM as BeamNG) through lupa.

    pip install lupa
    python tools/run_tests.py            # all tests in tests/lua/test_*.lua, test files in parallel
    python tools/run_tests.py macro      # only files whose name contains "macro"
    python tools/run_tests.py --quick    # leave out the long whole-sim tests (LONG below): seconds, for a quick check
    python tools/run_tests.py --serial   # one file after another (the old way)
    python tools/run_tests.py --known    # known-bug probes (tests/lua/known_*.lua): expected to FAIL until fixed;
                                         # rename a probe to test_*.lua when its bug is fixed

Each test file returns a table of test functions. tests/lua/stub.lua provides the few engine globals the pure
modules touch (log, os.clockhp). Exit code 1 if anything fails. Every file gets a fresh VM (modules keep state), so
files can run in separate processes.
"""
import concurrent.futures
import glob
import os
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Owner 2026-12-03: "the tests take way too long". These run the whole sim on the fake engine for minutes of game
# time and take 95 % of the run (about 76 s of 80): --quick leaves them out. CI and every PR run them all.
LONG = {
    'test_near.z_lod0_runs_on_fake_engine',
    'test_engine_smoke.main_runs_on_fake_engine',
    'test_waves.queue_behind_a_merge_runs_in_waves',
    'test_waves.window_runs_into_a_macro_queue',
    'test_harness.telemetry_and_reload_on_fake_engine',
    'test_usdata.main_loads_us_data_on_fake_engine',
    'test_usdata.stream_follows_the_player_on_fake_engine',
    'test_motion_engine.spin_and_wrong_way_on_fake_engine',
    'test_debugmap.map_and_window_on_fake_engine',
}


def runtime():
    try:
        from lupa import luajit21 as lupa_mod
    except ImportError:
        try:
            import lupa as lupa_mod  # older lupa: default runtime (may be Lua 5.x, bit library missing)
        except ImportError:
            sys.exit('lupa is not installed: pip install lupa')
    lua = lupa_mod.LuaRuntime(unpack_returned_tuples=True)
    ext = os.path.join(ROOT, 'mod', 'lua', 'ge', 'extensions').replace('\\', '/')
    dev = os.path.join(ROOT, 'mod_dev', 'lua', 'ge', 'extensions').replace('\\', '/')   # the test harness
    tests = os.path.join(ROOT, 'tests', 'lua').replace('\\', '/')
    lua.execute(f"package.path = '{ext}/?.lua;{dev}/?.lua;{tests}/?.lua;' .. package.path")
    lua.execute(f"HW_ROOT = '{ROOT.replace(chr(92), '/')}'")
    lua.execute("require('stub')")
    return lua


def run_file(f, quick=False):
    """Runs one test file; returns (lines, passed, failed, skipped)."""
    lua = runtime()
    name = os.path.basename(f)[:-4]
    suite = lua.execute(f"return dofile('{f.replace(chr(92), '/')}')")
    keys = sorted(k for k in suite.keys())
    call = lua.eval('function(f) local ok, e = xpcall(f, debug.traceback); return ok, tostring(e) end')
    lines, passed, failed, skipped = [], 0, 0, 0
    for k in keys:
        if quick and f'{name}.{k}' in LONG:
            skipped += 1
            continue
        t0 = time.time()
        ok, err = call(suite[k])
        ms = (time.time() - t0) * 1000
        if ok:
            passed += 1
            lines.append(f'  ok    {name}.{k}  ({ms:.0f} ms)')
        else:
            failed += 1
            lines.append(f'  FAIL  {name}.{k}: {err}')
    return lines, passed, failed, skipped


def main():
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    quick, serial = '--quick' in sys.argv, '--serial' in sys.argv
    filt = args[0] if args else ''
    prefix = 'known_' if '--known' in sys.argv else 'test_'
    files = sorted(glob.glob(os.path.join(ROOT, 'tests', 'lua', prefix + '*.lua')))
    files = [f for f in files if filt in os.path.basename(f)]
    t0 = time.time()
    results = []
    if serial or len(files) < 2:
        results = [run_file(f, quick) for f in files]
    else:
        # the slow files first, so the pool is not left waiting on one at the end
        order = sorted(files, key=lambda f: -sum(1 for t in LONG if t.startswith(os.path.basename(f)[:-4] + '.')))
        with concurrent.futures.ProcessPoolExecutor(max_workers=min(len(files), os.cpu_count() or 4)) as ex:
            futs = {f: ex.submit(run_file, f, quick) for f in order}
            results = [futs[f].result() for f in files]
    passed = failed = skipped = 0
    for lines, p, fl, sk in results:
        for line in lines:
            print(line)
        passed, failed, skipped = passed + p, failed + fl, skipped + sk
    print(f'\n{passed} passed, {failed} failed' + (f', {skipped} long tests left out (--quick)' if skipped else '')
          + f' in {time.time() - t0:.1f} s')
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
