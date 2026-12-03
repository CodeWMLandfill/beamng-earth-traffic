"""What happened on a driving run (runs/<run>/drive.jsonl, written by mod_dev autopilot.lua every second).

    python tools/harness/drive_report.py runs/<run>

Prints: distance and speed, time off the corridor, corridor moves and reloads (when), cars near the player on each
carriageway (an empty other direction, sudden jumps of the count = traffic popping in or out), soft-body crashes,
the autopilot's last word, and the frame times of the same seconds (perf.jsonl) for the worst moments.
"""
import json
import os
import sys


def load(path):
    out = []
    with open(path, encoding='utf-8') as f:
        for line in f:
            try:
                out.append(json.loads(line))
            except ValueError:
                pass
    return out


def report(run_dir):
    rows = [r for r in load(os.path.join(run_dir, 'drive.jsonl')) if r.get('k') == 'dr']
    if not rows:
        return 'no drive.jsonl lines'
    out = [f'### {os.path.basename(os.path.normpath(run_dir))}: {len(rows)} s of driving']
    v = [r.get('v') or 0 for r in rows]
    out.append(f'speed: mean {sum(v) / len(v):.0f} km/h, stopped (<5 km/h) {sum(1 for x in v if x < 5)} s, '
               f'distance about {sum(v) / 3.6 / 1000:.1f} km')
    off = sum(1 for r in rows if not r.get('onC'))
    out.append(f'off the corridor: {off} s; corridors: {sorted(set(str(r.get("cor")) for r in rows))}')
    last = rows[0]
    for r in rows[1:]:
        for k in ('moves', 'reloads'):
            if (r.get(k) or 0) != (last.get(k) or 0):
                out.append(f'  t {r["t"]:.0f}: corridor {k} {last.get(k)} -> {r.get(k)} (cw {r.get("cw")} s {r.get("s")}, '
                           f'{r.get("v")} km/h)')
        if bool(r.get('onC')) != bool(last.get('onC')):
            out.append(f'  t {r["t"]:.0f}: onCorridor {last.get("onC")} -> {r.get("onC")} (why {r.get("why")})')
        last = r
    # cars per carriageway near the player
    per = {}
    jumps = []
    prev = {}
    for r in rows:
        for c in r.get('cw_') or []:
            per.setdefault(c['id'], []).append(c.get('n1k') or 0)
            p = prev.get(c['id'])
            if p is not None and abs((c.get('n300') or 0) - p) >= 6:
                jumps.append((r['t'], c['id'], p, c.get('n300')))
            prev[c['id']] = c.get('n300') or 0
    for cid, xs in per.items():
        zero = sum(1 for x in xs if x == 0)
        out.append(f'carriageway {cid}: cars within 1 km mean {sum(xs) / len(xs):.0f}, min {min(xs)}, '
                   f'empty {zero} s of {len(xs)}')
    out.append(f'count jumps within 300 m (>= 6 cars in 1 s): {len(jumps)}' +
               ''.join(f'\n  t {t:.0f} cw {c}: {a} -> {b}' for t, c, a, b in jumps[:12]))
    crashes = [(r['t'], x) for r in rows for x in (r.get('crash') or [])]
    out.append(f'soft-body crashes (damage > 50 in a second while bound): {len(crashes)}' +
               ''.join(f'\n  t {t:.0f}: vid {x["vid"]} dmg {x["dmg"]} lane {x.get("lane")} {x.get("v")} km/h' for t, x in crashes[:12]))
    b = [r.get('bound') or 0 for r in rows]
    out.append(f'soft bodies bound: mean {sum(b) / len(b):.1f}, max {max(b)}; drawn LOD 0 mean '
               f'{sum(r.get("near") or 0 for r in rows) / len(rows):.1f}, LOD 1 {sum(r.get("pup") or 0 for r in rows) / len(rows):.1f}, '
               f'LOD 2 {sum(r.get("imp") or 0 for r in rows) / len(rows):.0f}')
    g = [r.get('gEst') for r in rows if r.get('gEst') is not None]
    if g:
        out.append(f'road profile estimated share: mean {sum(g) / len(g):.0f} %, max {max(g)} %')
    whys = {}
    for r in rows:
        whys[r.get('why')] = whys.get(r.get('why'), 0) + 1
    out.append(f'autopilot: {whys}')
    return '\n'.join(out)


if __name__ == '__main__':
    for rd in sys.argv[1:]:
        print(report(rd))
        print()
