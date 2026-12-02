#!/usr/bin/env python3
"""Offline tests for the hwTraffic Lua core, run in LuaJIT 2.1 (the same VM as BeamNG) through lupa.

    pip install lupa
    python tools/run_tests.py            # all tests in tests/lua/test_*.lua
    python tools/run_tests.py macro      # only files whose name contains "macro"

Each test file returns a table of test functions. tests/lua/stub.lua provides the few engine globals the pure
modules touch (log, os.clockhp). Exit code 1 if anything fails.
"""
import glob
import os
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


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


def main():
    filt = sys.argv[1] if len(sys.argv) > 1 else ''
    files = sorted(glob.glob(os.path.join(ROOT, 'tests', 'lua', 'test_*.lua')))
    files = [f for f in files if filt in os.path.basename(f)]
    failed, passed = 0, 0
    for f in files:
        lua = runtime()  # fresh VM per file: modules keep state
        name = os.path.basename(f)[:-4]
        suite = lua.execute(f"return dofile('{f.replace(chr(92), '/')}')")
        keys = sorted(k for k in suite.keys())
        call = lua.eval('function(f) local ok, e = xpcall(f, debug.traceback); return ok, tostring(e) end')
        for k in keys:
            t0 = time.time()
            ok, err = call(suite[k])
            ms = (time.time() - t0) * 1000
            if ok:
                passed += 1
                print(f'  ok    {name}.{k}  ({ms:.0f} ms)')
            else:
                failed += 1
                print(f'  FAIL  {name}.{k}: {err}')
    print(f'\n{passed} passed, {failed} failed')
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
