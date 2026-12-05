#!/usr/bin/env python3
"""Every check a change needs, and only those (owner 2026-12-04: "when changes are made, only run tests related to
said change. When we do a full version release we can re-run all tests before launch").

    python tools/check.py              # luacheck, the Lua and Python tests whose inputs changed, and the in-game
                                       # suites the change needs (listed: they run on Station68, docs/HARNESS.md)
    python tools/check.py --release    # everything: every Lua and Python test, and the whole in-game list
    python tools/check.py --since REF  # in-game suites for the changes since REF (default: merge base with main)

Offline selection: tools/testsel.py (each test file's recorded inputs). In-game selection: tools/harness/pick.py.
Exit code 1 if anything fails.
"""
import os
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def step(title, cmd):
    print(f'\n=== {title}: {" ".join(cmd)}', flush=True)
    return subprocess.run(cmd, cwd=ROOT).returncode


def main():
    release = '--release' in sys.argv
    since = None
    if '--since' in sys.argv:
        since = sys.argv[sys.argv.index('--since') + 1]
    mode = '--all' if release else '--changed'
    bad = []
    if shutil.which('luacheck'):
        if step('luacheck', ['luacheck', '-q', 'mod/lua', 'tests/lua']):
            bad.append('luacheck')
    else:
        print('\n=== luacheck: not installed here (CI runs it)')
    # Python first: some Python tests rebuild golden files the Lua tests read (tests/golden/fixture_pack.json)
    if step('Python tests', [sys.executable, 'tools/run_pytests.py', mode]):
        bad.append('Python tests')
    if step('Lua tests', [sys.executable, 'tools/run_tests.py', mode]):
        bad.append('Lua tests')
    pick = [sys.executable, 'tools/harness/pick.py', '--why']
    pick += ['--release'] if release else (['--since', since] if since else [])
    if step('In-game suites (run on Station68)', pick):
        bad.append('suite selection')
    print('\n' + ('FAILED: ' + ', '.join(bad) if bad else 'offline checks passed'))
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()
