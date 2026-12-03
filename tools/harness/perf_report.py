"""Frame-time table of a perf run (runs/<run>/perf.jsonl, written by mod_dev perf.lua).

    python tools/harness/perf_report.py runs/<run> [runs/<run2> ...]   # one table per run, markdown

Per phase (the suite's marks): frames, frame ms p50 / p95 / p99 / max, fps (frames / seconds), hitches per minute
over 33 / 50 / 100 ms, our GE Lua ms (mean and p95) and its biggest modules, and the drawn counts.
"""
import json
import os
import sys
from collections import defaultdict


def pct(xs, p):
    if not xs:
        return None
    s = sorted(xs)
    k = (len(s) - 1) * p / 100.0
    lo = int(k)
    hi = min(lo + 1, len(s) - 1)
    return s[lo] + (s[hi] - s[lo]) * (k - lo)


def load(run_dir):
    phases = defaultdict(list)
    order = []
    with open(os.path.join(run_dir, 'perf.jsonl'), encoding='utf-8') as f:
        for line in f:
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if d.get('k') != 'pf' or not d.get('ph') or d['ph'] in ('end', 'settle'):
                continue
            if d['ph'] not in phases:
                order.append(d['ph'])
            phases[d['ph']].append(d)
    return order, phases


def summarise(frames):
    ms = [f['ms'] for f in frames if f.get('ms')]
    secs = sum(ms) / 1000.0
    ours = [f.get('ours') or 0 for f in frames]
    mods = defaultdict(float)
    for f in frames:
        for k, v in (f.get('m') or {}).items():
            mods[k] += v
    n = max(1, len(frames))
    top = sorted(((v / n, k) for k, v in mods.items()), reverse=True)[:4]
    off = sum(1 for f in frames if f.get('onC') == 0)
    # GE Lua allocation: heap growth between frames (a drop is a collection); MB per second of frame time
    kbs = [f.get('kb') for f in frames]
    grow = sum(b - a for a, b in zip(kbs, kbs[1:]) if a is not None and b is not None and b > a)
    alloc = grow / 1024.0 / secs if secs else None

    def mean(key):
        xs = [f[key] for f in frames if f.get(key) is not None]
        return sum(xs) / len(xs) if xs else None

    def per_min(th):
        return sum(1 for x in ms if x > th) / max(secs / 60.0, 1e-9)

    return {
        'frames': len(ms), 'secs': secs, 'fps': len(ms) / secs if secs else None,
        'p50': pct(ms, 50), 'p95': pct(ms, 95), 'p99': pct(ms, 99), 'max': max(ms) if ms else None,
        'h33': per_min(33.3), 'h50': per_min(50), 'h100': per_min(100),
        'ours': sum(ours) / n, 'ours95': pct(ours, 95), 'top': top,
        'active': mean('active'), 'near': mean('near'), 'pup': mean('pup'), 'imp': mean('imp'), 'real': mean('real'),
        'self': mean('selfMs'), 'alloc': alloc, 'off': off / n, 'build': sum(1 for f in frames if f.get('build')) / n,
    }


def fmt(x, d=1):
    return '-' if x is None else f'{x:.{d}f}'


def table(run_dir):
    order, phases = load(run_dir)
    out = [f'### {os.path.basename(os.path.normpath(run_dir))}', '',
           '| phase | fps | frame ms p50 | p95 | p99 | max | hitches/min >33 / >50 / >100 ms | ours ms mean / p95 '
           '| biggest modules (ms/frame, debug = window + overlays) | LOD 0 / LOD 1 / LOD 2 / soft (all active) | off corridor / building | Lua alloc MB/s |',
           '| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |']
    for ph in order:
        s = summarise(phases[ph])
        top = ', '.join(f'{k} {v:.2f}' for v, k in s['top'])
        out.append(f"| {ph} | {fmt(s['fps'])} | {fmt(s['p50'])} | {fmt(s['p95'])} | {fmt(s['p99'])} | {fmt(s['max'], 0)} "
                   f"| {fmt(s['h33'])} / {fmt(s['h50'])} / {fmt(s['h100'])} | {fmt(s['ours'], 2)} / {fmt(s['ours95'], 2)} "
                   f"| {top} | {fmt(s['near'], 0)} / {fmt(s['pup'], 0)} / {fmt(s['imp'], 0)} / {fmt(s['real'], 0)} ({fmt(s['active'], 0)}) | {100 * s['off']:.0f} % / {100 * s['build']:.0f} % | {fmt(s['alloc'])} |")
    return '\n'.join(out)


def hitches(run_dir, th=50.0, n=15):
    """The worst frames: phase, time, ms, our ms, the modules and events of that frame."""
    rows = []
    with open(os.path.join(run_dir, 'perf.jsonl'), encoding='utf-8') as f:
        for line in f:
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if d.get('k') == 'pf' and (d.get('ms') or 0) > th:
                rows.append(d)
    rows.sort(key=lambda d: -d['ms'])
    out = [f'worst frames over {th:.0f} ms ({len(rows)}):']
    for d in rows[:n]:
        mods = ', '.join(f'{k} {v:.1f}' for k, v in sorted((d.get('m') or {}).items(), key=lambda kv: -kv[1])[:3])
        out.append(f"  {d.get('ph')} t {d['t']:.1f}: {d['ms']:.0f} ms, ours {d.get('ours') or 0:.1f} ({mods}) "
                   f"ev {d.get('ev') or ''}")
    return '\n'.join(out)


def alloc_by_module(run_dir):
    tot, secs = defaultdict(lambda: defaultdict(float)), defaultdict(float)
    order, phases = load(run_dir)
    for ph in order:
        for f in phases[ph]:
            secs[ph] += (f.get('ms') or 0) / 1000.0
            for k, v in (f.get('a') or {}).items():
                tot[ph][k] += v
    out = ['GE Lua allocation by module (KB/s):']
    for ph in order:
        if tot[ph]:
            out.append(f'  {ph}: ' + ', '.join(f'{k} {v / secs[ph]:.0f}' for k, v in
                                                sorted(tot[ph].items(), key=lambda kv: -kv[1])[:8]))
    return '\n'.join(out)


if __name__ == '__main__':
    for rd in sys.argv[1:]:
        print(table(rd))
        print()
        print(hitches(rd))
        print()
        print(alloc_by_module(rd))
        print()
