"""Test selection for the offline tests: run only the test files whose inputs changed (owner 2026-12-04: "when
changes are made, only run tests related to said change. When we do a full version release we can re-run all tests").

How it decides. Every time a test file passes in full, the runner records every repo file the test actually read
while it ran (Lua: require, dofile, loadfile, io.open, io.lines; Python: the interpreter's 'open' audit events and
the modules it imported) together with a hash of each file's content, in .testcache/ (git-ignored, per checkout).
A later --changed run selects a test file when:
  - it has no record (new test, first run in this checkout, or it failed last time: a failing test is never
    recorded, so it runs until it passes),
  - any file it read has different content now, or is gone, or a file it looked for and did not find now exists,
  - a folder it listed has a file added or removed,
  - it did something the tracer cannot follow (started a process, os.execute other than mkdir, io.popen): ALWAYS,
  - the runner itself, this file, or the Lua / Python runtime version changed: everything.
Why that is safe: a test file runs in its own fresh VM / process, so its result is a function of the files it read.
If none of them changed, it runs the same code on the same data and passes again. What this cannot see (so --all on
releases, and CI on main / release branches runs everything): files outside the repo (lupa, LuaJIT, Python packages
beyond their versions), the clock and randomness inside a test, and a test that reads a file only on some runs.
"""
import hashlib
import json
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CACHE_DIR = os.path.join(ROOT, '.testcache')
CACHE_VERSION = 1
ALWAYS = '*'   # a dep that always counts as changed (the test did something the tracer cannot follow)

# changes to these re-run every test file of their kind
RUNNER_FILES = {
    'lua': ['tools/run_tests.py', 'tools/testsel.py'],
    'py': ['tools/run_pytests.py', 'tools/testsel.py'],
}


def file_hash(rel):
    """Content hash of a repo file (relative path, '/' separated); None if it does not exist. 'dir:<path>': the
    folder's listing (a test that lists a folder sees a file added to it)."""
    if rel.startswith('dir:'):
        d = os.path.join(ROOT, rel[4:])
        if not os.path.isdir(d):
            return None
        names = sorted(n for n in os.listdir(d) if n not in ('__pycache__', '.testcache', '.git'))
        return hashlib.sha1('\n'.join(names).encode('utf-8')).hexdigest()
    p = os.path.join(ROOT, rel)
    if not os.path.isfile(p):
        return None
    h = hashlib.sha1()
    with open(p, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def rel_in_repo(path, cwd=None, folder=False):
    """Repo-relative path of a file the test touched, or None for files outside the repo, caches and run output.
    folder=True: a folder the test listed, as 'dir:<path>'."""
    if not path or not isinstance(path, str):
        return None
    p = os.path.normpath(os.path.join(cwd or os.getcwd(), path))
    try:
        rel = os.path.relpath(p, ROOT)
    except ValueError:      # another drive (Windows)
        return None
    if rel.startswith('..') or os.path.isabs(rel):
        return None
    rel = rel.replace('\\', '/')
    if folder:
        if rel == '.git' or rel.startswith(('.git/', '.testcache')) or '__pycache__' in rel:
            return None
        return 'dir:' + rel
    if rel.startswith(('.git/', '.testcache/')) or '/__pycache__/' in rel or rel.startswith('__pycache__/'):
        return None
    if os.path.isdir(os.path.join(ROOT, rel)):
        return None
    return rel


def _path(kind):
    return os.path.join(CACHE_DIR, kind + '.json')


def load(kind, runtime_id):
    """The records of one kind ('lua' or 'py'); empty if there is none or it was made by another runner / runtime."""
    try:
        with open(_path(kind), encoding='utf-8') as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    runner = {r: file_hash(r) for r in RUNNER_FILES[kind]}
    if data.get('version') != CACHE_VERSION or data.get('runtime') != runtime_id or data.get('runner') != runner:
        return {}
    return data.get('tests', {})


def save(kind, runtime_id, tests):
    os.makedirs(CACHE_DIR, exist_ok=True)
    data = {'version': CACHE_VERSION, 'runtime': runtime_id,
            'runner': {r: file_hash(r) for r in RUNNER_FILES[kind]}, 'tests': tests}
    tmp = _path(kind) + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(data, f, indent=0, sort_keys=True)
    os.replace(tmp, _path(kind))


def record(deps):
    """A record from the set of repo-relative paths a test read (ALWAYS kept as is)."""
    return {'deps': {d: (None if d == ALWAYS else file_hash(d)) for d in sorted(deps)}}


def why_selected(name, records):
    """None if the test can be skipped, else the reason it must run."""
    rec = records.get(name)
    if not rec:
        return 'no passing run recorded'
    for d, h in rec['deps'].items():
        if d == ALWAYS:
            return 'it starts processes (cannot be traced)'
        now = file_hash(d)
        if now != h:
            return f'{d} ' + ('is new' if h is None else 'was removed' if now is None else 'changed')
    return None


def select(names, records):
    """(selected [(name, reason)], skipped [name]) for the test names given."""
    sel, skip = [], []
    for n in names:
        r = why_selected(n, records)
        (sel.append((n, r)) if r else skip.append(n))
    return sel, skip


def touched_since(deps, t0):
    """True if a dep file was saved after t0 (the run started): the test may have read the old version, so the
    record (hashed now) could claim a pass for code that never ran."""
    for d in deps:
        if d == ALWAYS or d.startswith('dir:'):
            continue        # a folder's mtime moves with any write in it (the test's own output)
        p = os.path.join(ROOT, d)
        try:
            if os.stat(p).st_mtime >= t0 - 1:
                return True
        except OSError:
            pass
    return False


def update(kind, runtime_id, results, t0=None):
    """results: {name: (passed_in_full, deps or None)}. A full pass records the deps, a failure drops the record (so
    the test runs until it passes), a partial pass (--quick left tests out) leaves the old record."""
    tests = load(kind, runtime_id)
    for name, (ok, deps) in results.items():
        if ok is True and deps is not None:
            if t0 is not None and touched_since(deps, t0):
                tests.pop(name, None)   # edited during the run: run it again next time
            else:
                tests[name] = record(deps)
        elif ok is False:
            tests.pop(name, None)
    save(kind, runtime_id, tests)


def runtime_tag(*parts):
    return json.dumps(parts)
