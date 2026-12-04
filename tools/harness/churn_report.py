"""Soft-body churn and the 2026-12-04 drive findings, from a run's mod event log (or any events.jsonl + log.jsonl).

    python tools/harness/churn_report.py runs/<run>            # uses runs/<run>/events.jsonl and log.jsonl
    python tools/harness/churn_report.py <events.jsonl> [t0 t1]  # a player's own log, a time window

Prints per minute of ready time: swaps in/out, demotions by reason, ping-pong (a car real again within 5 s of
going back to the model), the same pool vehicle bounced between cars, road-graph-gap demotions near the player,
guard events, blocked binds, wrecks, off-road warnings, corridors loaded with one carriageway, and swap-in heights
that jump at the same spot (cars on the overpass level).
"""
import collections
import json
import os
import re
import sys


def load(path):
    out = []
    if not os.path.exists(path):
        return out
    with open(path, encoding='utf-8', errors='replace') as f:
        for line in f:
            try:
                out.append(json.loads(line))
            except ValueError:
                pass
    return out


def main(argv):
    p = argv[1]
    if os.path.isdir(p):
        ev, lg = load(os.path.join(p, 'events.jsonl')), load(os.path.join(p, 'log.jsonl'))
    else:
        ev, lg = load(p), load(os.path.join(os.path.dirname(p), 'log.jsonl'))
    if len(argv) >= 4:
        t0, t1 = float(argv[2]), float(argv[3])
        ev = [e for e in ev if t0 <= e.get('t', 0) <= t1]
        lg = [e for e in lg if t0 <= e.get('t', 0) <= t1]
    ts = [e['t'] for e in ev if 't' in e]
    if not ts:
        print('no events')
        return {}
    span = max(1.0, max(ts) - min(ts))
    mins = span / 60
    swaps = [e for e in ev if e.get('kind') == 'swap']
    sin = [e for e in swaps if e.get('dir') == 'in']
    sout = [e for e in swaps if e.get('dir') == 'out']
    tiers = [e for e in ev if e.get('kind') == 'tier']
    why = collections.Counter(re.sub(r' \(priority.*\)', '', re.sub(r'\d+', 'N', e.get('why', ''))) for e in tiers
                              if e.get('to') == 'model')
    # ping-pong: model -> real again within 5 s
    last_down = {}
    pingpong = 0
    for e in sorted(tiers, key=lambda e: e['t']):
        c = e.get('car')
        if e.get('to') == 'model':
            last_down[c] = e['t']
        elif e.get('to') == 'real' and c in last_down and e['t'] - last_down[c] < 5:
            pingpong += 1
    gap_near = sum(1 for e in tiers if e.get('why') == 'road graph gap' and (e.get('reach') or 99) < 2)
    guard = [e for e in ev if e.get('kind') == 'guard']
    wrecks = [e for e in ev if e.get('kind') == 'wreck']
    turns = [e for e in ev if e.get('kind') == 'turn']
    cors = [e for e in ev if e.get('kind') == 'corridor']
    one_cw = [e for e in cors if e.get('carriageways') == 1]
    blocked = collections.Counter()
    for m in lg:
        mm = re.search(r'bind failed for car \d+: blocked by (player|real)', m.get('msg', ''))
        if mm:
            blocked[mm.group(1)] += 1
    # swap-in heights at the same spot (10 m bins of world x, y; same lane): spread > 2 m = the level changed.
    # Not bins of s: s starts afresh when the corridor is re-chained, so far-apart spots shared a bin
    bins = collections.defaultdict(list)
    for e in sin:
        if e.get('x') is not None and e.get('z') is not None:
            bins[(int(e['x'] // 10), int(e['y'] // 10), e.get('lane'))].append(e['z'])
    zjump = [(k, min(v), max(v)) for k, v in bins.items() if len(v) > 1 and max(v) - min(v) > 2.0 and max(v) < 400]
    r = {
        'minutes': round(mins, 1),
        'swaps_in_per_min': round(len(sin) / mins, 1), 'swaps_out_per_min': round(len(sout) / mins, 1),
        'demotions': dict(why), 'pingpong': pingpong, 'gap_demotions_close': gap_near,
        'guard_events': len(guard), 'blocked_binds': dict(blocked), 'wrecks': len(wrecks),
        'stuck_wrecks': sum(1 for e in wrecks if e.get('stuck')), 'turn_warnings': len(turns),
        'corridors': len(cors), 'corridors_one_carriageway': len(one_cw),
        'swap_height_jumps': len(zjump), 'swap_height_examples': zjump[:5],
    }
    for k, v in r.items():
        print(f'{k:28} {v}')
    return r


if __name__ == '__main__':
    main(sys.argv)
