"""Offline checkers on the harness telemetry (tele.jsonl, written by hwTrafficDev/tele.lua).

Each checker turns raw engine read-backs into one metric (a rate, so runs of different lengths compare) and the worst
events with car ids and times. They run anywhere: on the PC after a run, in the cloud on a pushed run folder, or in
tests on synthetic data. Thresholds are starting values; tune them on the 0.7.1-test (bad) / 0.7.2-test (good) pair.

    python -m tools.harness.checkers <run dir or tele.jsonl> [--baseline <run dir>]
"""
import argparse
import bisect
import json
import math
import os
import statistics
from collections import defaultdict

# Starting thresholds (see the plan's test catalogue)
BOUNCE_AMP_M = 0.15          # residual height swing in a 2 s window
BOUNCE_REVERSALS = 4         # direction reversals in that window (2 per second)
BOUNCE_WINDOW_S = 2.0
BOUNCE_STEP_M = 0.02         # ignore wiggles smaller than this when counting reversals
BOUNCE_RAY_MAX_M = 1.5       # a road ray further than this from the car hit something else (overpass, bridge)
SKY_M = 0.5                  # drawn height vs the ray under the car
SKY_HOLD_S = 1.0
DROP_CLEAR_M = 0.3           # tyres above the road right after a swap
DROP_VZ = -1.0               # falling faster than this in the first second
SPIN_SLIP = math.radians(30)  # body yaw against the velocity heading: a slide, not a lane change
SPIN_SLIP_N = 2              # samples over SPIN_SLIP (10 Hz)
SPIN_MIN_SPEED = 3.0         # m/s: below this the velocity heading means nothing
SPIN_TURN = math.radians(45)  # the direction of travel turns this much in SPIN_WINDOW_S: off the road (a lane
                             # change is 5-20 deg, a 500 m freeway curve 9 deg in 3 s at 25 m/s)
JUMP_M = 20.0                # a sample this far from the next one is the teleport, not the car
SPIN_WINDOW_S = 3.0
WEAVE_S = 10.0
AI_MOVE_MS = 1.0             # a parked pool car moving faster than this
REBASE_MASK_S = 3.0
SETTLE_AFTER_REBASE_S = 10.0
MIN_FPS = 50.0
MAX_PHYSICAL_MS = 80.0        # a velocity read back in the frame a car is teleported can be huge (M0: -18240 m/s)
TELEPORT_SKIP_S = 0.2        # samples this soon after a swap are the teleport itself
MAX_PHYSICAL_YAW = math.radians(720)  # a yaw rate read back across the teleport frame (I-405 busy: 3900-6900 deg/s)


def load(path):
    if os.path.isdir(path):
        path = os.path.join(path, 'tele.jsonl')
    out = []
    with open(path, encoding='utf-8') as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                out.append(json.loads(line))
            except ValueError:
                pass  # a line cut by a crash
    return out


class Tele:
    """Telemetry with the readiness gate: checkers only count samples while the game was ready (level, corridor,
    player on it, ground rays hit, no rebase) and outside +-3 s of a rebase / 10 s after one."""

    def __init__(self, lines):
        self.lines = lines
        self.kind = defaultdict(list)
        for l in lines:
            self.kind[l.get('k')].append(l)
        hb = sorted(self.kind['hb'], key=lambda l: l['t'])
        self._hb_t = [l['t'] for l in hb]
        self._hb_ready = [bool((l.get('ready') or {}).get('ready')) for l in hb]
        rebases = [l['t'] for l in lines if (l.get('k') == 'e' and l.get('kind') == 'rebase')
                   or (l.get('k') == 'm' and l.get('name') == 'rebase')]
        self.rebases = sorted(rebases)
        self.hb = hb

    def ready(self, t):
        i = bisect.bisect_right(self._hb_t, t) - 1
        if i < 0 or not self._hb_ready[i]:
            return False
        j = bisect.bisect_right(self.rebases, t + REBASE_MASK_S) - 1
        if j >= 0 and t - self.rebases[j] < SETTLE_AFTER_REBASE_S:
            return False
        return True

    def series(self, kind, key='id', near_only=False):
        by = defaultdict(list)
        for l in self.kind[kind]:
            if near_only and not l.get('near'):
                continue
            if l.get(key) is None:
                continue
            by[l[key]].append(l)
        for v in by.values():
            v.sort(key=lambda l: l['t'])
        return by

    def span_s(self):
        ts = [l['t'] for l in self.lines if 't' in l]
        return (max(ts) - min(ts)) if ts else 0.0


def _km(series):
    d = 0.0
    for a, b in zip(series, series[1:]):
        if a.get('s') is not None and b.get('s') is not None and a.get('cw') == b.get('cw'):
            ds = abs(b['s'] - a['s'])
            if ds < 100:
                d += ds
    return d / 1000.0


def _metric(name, value, unit, n=None, events=None, better='lower', note=None):
    ev = sorted(events or [], key=lambda e: -e.get('severity', 0))
    return {'name': name, 'value': value, 'unit': unit, 'n': n, 'better': better, 'events': ev[:10],
            'count': len(events or []), 'note': note}


def _rate(count, km):
    return round(count / km, 3) if km > 0.05 else None


# ------------------------------------------------------------------ LOD 1 puppets
def bounce(tele):
    events, km = [], 0.0
    for cid, s in tele.series('p', near_only=True).items():
        s = [l for l in s if tele.ready(l['t']) and l.get('z') is not None]
        km += _km(s)
        # residual against the road under the car (removes grade); without a ray, against a 1 s moving mean
        res = []
        for i, l in enumerate(s):
            if l.get('ray') is not None:
                # a ray that lands far from the car hit something else (an overpass deck or a bridge above, from
                # 0.5 m over the car, or the ground below a bridge): gate run 2026-12-02, 0.7.2 events of 9.5 m
                # swing = the West Coast USA overpass height. Such a sample says nothing about bounce: skip it
                if abs(l['z'] - l['ray']) > BOUNCE_RAY_MAX_M:
                    continue
                res.append((l['t'], l['z'] - l['ray']))
            else:
                w = [x['z'] for x in s[max(0, i - 5):i + 6]]
                res.append((l['t'], l['z'] - sum(w) / len(w)))
        i, j = 0, 0
        while i < len(res):
            while j < len(res) and res[j][0] - res[i][0] <= BOUNCE_WINDOW_S:
                j += 1
            win = [r for _, r in res[i:j]]
            if len(win) >= 6:
                amp = max(win) - min(win)
                rev, last_dir, ref = 0, 0, win[0]
                for r in win[1:]:
                    d = r - ref
                    if abs(d) >= BOUNCE_STEP_M:
                        dr = 1 if d > 0 else -1
                        if last_dir and dr != last_dir:
                            rev += 1
                        last_dir, ref = dr, r
                if amp > BOUNCE_AMP_M and rev >= BOUNCE_REVERSALS:
                    events.append({'t': res[i][0], 'id': cid, 'amp_m': round(amp, 3), 'reversals': rev,
                                   'severity': amp * rev})
                    i = j          # one event per window
                    continue
            i += 1
    return _metric('lod1_bounce', _rate(len(events), km), 'per car-km', n=round(km, 2), events=events)


def sky(tele):
    """Puppets off the road vertically (in the sky or under it), held for over a second."""
    events, km = [], 0.0
    for cid, s in tele.series('p').items():
        s = [l for l in s if tele.ready(l['t'])]
        km += _km(s)
        start = None
        worst = 0.0
        for l in s:
            off = None if l.get('ray') is None or l.get('z') is None else l['z'] - l['ray']
            if off is not None and abs(off) > SKY_M:
                if start is None:
                    start, worst = l['t'], off
                worst = off if abs(off) > abs(worst) else worst
                if l['t'] - start >= SKY_HOLD_S:
                    events.append({'t': start, 'id': cid, 'off_m': round(worst, 2), 's': l.get('s'),
                                   'x': l.get('x'), 'y': l.get('y'), 'severity': abs(worst)})
                    start = float('inf')   # one event per excursion
            elif off is not None:
                start = None
    return _metric('lod1_off_road', _rate(len(events), km), 'per car-km', n=round(km, 2), events=events)


def no_ground(tele):
    """Share of near puppet samples with nothing under them: the ray starts 0.5 m above the car, so a miss means
    the car is drawn under the road (or over a hole). BeamNG.Earth I-405, 2026-12-02: every puppet at z 0 under a
    47 m road, no ray hit, and lod1_off_road (which needs a hit) said 0. West Coast USA runs show about 3 %."""
    n = miss = 0
    events = {}
    for cid, s in tele.series('p').items():
        for l in s:
            if not l.get('near') or l.get('z') is None or not tele.ready(l['t']):
                continue
            n += 1
            if l.get('ray') is None:
                miss += 1
                if cid not in events:
                    events[cid] = {'t': l['t'], 'id': cid, 's': l.get('s'), 'z': l.get('z'), 'x': l.get('x'),
                                   'y': l.get('y'), 'severity': 1}
    return _metric('lod1_no_ground', round(100.0 * miss / n, 2) if n else None, '% of near samples', n=n,
                   events=list(events.values()))


# ------------------------------------------------------------------ swaps
def _swaps_in(tele):
    return [l for l in tele.kind['e'] if l.get('kind') == 'swap' and l.get('dir') == 'in' and tele.ready(l['t'])]


def _after(series, t0, dur):
    return [l for l in series if t0 - 0.05 <= l['t'] <= t0 + dur]


def _physical(l):
    """False for a sample read back in the frame the pool car is teleported in (or the one after): the engine still
    reports the parked pool spot (I-405 busy, 2026-12-02: z 619, yaw 0, vz -8651 m/s) or a yaw rate of thousands of
    deg/s across the jump. Such a sample is neither the car's height on arrival nor its heading."""
    return abs(l.get('vz') or 0.0) <= MAX_PHYSICAL_MS and abs(l.get('yawRate') or 0.0) <= MAX_PHYSICAL_YAW


def dropin(tele):
    swaps = _swaps_in(tele)
    rs = tele.series('r', key='vid')
    events, n = [], 0
    for sw in swaps:
        after = [l for l in _after(rs.get(sw.get('vid'), []), sw['t'], 1.2) if _physical(l)]
        settled_ = _settled(rs.get(sw.get('vid'), []), sw, 1.2)
        if after and settled_ and after[0] is not settled_[0] and after[0]['t'] < settled_[0]['t'] and                 after[0].get('x') is not None and settled_[0].get('x') is not None and                 math.hypot(after[0]['x'] - settled_[0]['x'], after[0]['y'] - settled_[0]['y']) > JUMP_M:
            after = [l for l in after if l['t'] >= settled_[0]['t']]   # the first sample was the pool spot
        if not after:
            continue
        n += 1
        first = after[0]
        clear = first.get('clear') or 0.0
        above = None
        if first.get('ray') is not None and first.get('z') is not None:
            above = first['z'] - clear - first['ray']
        settled = [l for l in after if l['t'] >= sw['t'] + TELEPORT_SKIP_S and abs(l.get('vz') or 0.0) <= MAX_PHYSICAL_MS]
        vz = min([(l.get('vz') or 0.0) for l in settled] or [0.0])
        if (above is not None and above > DROP_CLEAR_M) or vz < DROP_VZ:
            events.append({'t': sw['t'], 'vid': sw.get('vid'), 'id': sw.get('car'), 'above_m': above and round(above, 2),
                           'min_vz': round(vz, 2), 'model': first.get('model'), 'severity': max(above or 0, -vz)})
    return _metric('swap_drop_in', round(100.0 * len(events) / n, 1) if n else None, '% of swaps', n=n, events=events)


def _settled(series, sw, dur):
    """The car's samples after a swap, without the teleport: none sooner than TELEPORT_SKIP_S, none unphysical, and
    none that is a jump from the next sample (contrarian pass 2026-12-02: a sample at the parked pool spot, 2 km off
    with a calm vz and yaw rate, passed _physical and read as a 44 deg spin or a 697 m drop-in)."""
    after = [l for l in _after(series, sw['t'], dur) if l['t'] >= sw['t'] + TELEPORT_SKIP_S and _physical(l)]
    out = []
    for i, l in enumerate(after):
        nxt = after[i + 1] if i + 1 < len(after) else None
        if nxt is not None and l.get('x') is not None and nxt.get('x') is not None:
            if math.hypot(nxt['x'] - l['x'], nxt['y'] - l['y']) > JUMP_M:
                continue
        out.append(l)
    return out


def spin(tele):
    """A real car whose body does not point where it moves, after a swap in: |yaw - velocity heading| above
    SPIN_SLIP for SPIN_SLIP_N samples at SPIN_MIN_SPEED or more (a slide), or the direction of travel turning more
    than SPIN_TURN in the window (the car leaves the road, body and velocity together). Before 2026-12-02 this was the heading change since
    the first sample (> 15 deg), which flagged every car that steered round the parked player (West Coast USA 10-54 %
    of swaps, contrarian pass): a lane change is not a spin; a slide is. The mod's own swap yaw guard (`swapYaw`
    events, the car slewed off the road and was put back) is counted beside it in `mod_swapyaw`."""
    swaps = _swaps_in(tele)
    rs = tele.series('r', key='vid')
    guard = [l for l in tele.kind['e'] if l.get('kind') == 'swapYaw']
    events, n, n_guard = [], 0, 0
    for sw in swaps:
        after = [l for l in _settled(rs.get(sw.get('vid'), []), sw, SPIN_WINDOW_S) if l.get('yaw') is not None]
        if len(after) < 3:
            continue
        n += 1
        if any(g.get('vid') == sw.get('vid') and sw['t'] <= g['t'] <= sw['t'] + SPIN_WINDOW_S for g in guard):
            n_guard += 1
        slips = []
        for l in after:
            vx, vy = l.get('vx'), l.get('vy')
            if vx is None or vy is None or math.hypot(vx, vy) < SPIN_MIN_SPEED:
                continue
            slips.append(abs((l['yaw'] - math.atan2(vx, vy) + math.pi) % (2 * math.pi) - math.pi))
        bad = [a for a in slips if a > SPIN_SLIP]
        heads = [math.atan2(l['vx'], l['vy']) for l in after if l.get('vx') is not None and l.get('vy') is not None
                 and math.hypot(l['vx'], l['vy']) >= SPIN_MIN_SPEED]
        turn = max([abs((h - heads[0] + math.pi) % (2 * math.pi) - math.pi) for h in heads] or [0.0])
        if len(bad) >= SPIN_SLIP_N or turn > SPIN_TURN:
            events.append({'t': sw['t'], 'vid': sw.get('vid'), 'id': sw.get('car'),
                           'slip_deg': round(math.degrees(max(bad or [0.0])), 1), 'samples': len(bad),
                           'turn_deg': round(math.degrees(turn), 1), 'severity': max(bad + [turn])})
    note = f'mod swap yaw guard fired on {n_guard} of {n} swaps' if n else None
    return _metric('swap_spin', round(100.0 * len(events) / n, 1) if n else None, '% of swaps', n=n, events=events,
                   note=note)


# The mod's looks (shapes.lua) and the pairs it treats as near (match.lua NEAR, cost 3): a swap from one to the other is
# by design, not a mismatch (contrarian pass 2026-12-02: every West Coast USA "mismatch" was suv -> van_mini or
# suv_cross -> sedan_wagon, and the old check read car.body, the model car's spawn body, not the look the player saw)
VARIANT_BODY = {'sedan': 1, 'sedan_full': 1, 'sedan_hatch': 1, 'sedan_wagon': 1, 'suv': 2, 'suv_cross': 2,
                'pickup': 3, 'pickup_crew': 3, 'van': 4, 'van_mini': 4, 'truck': 5}
NEAR_LOOKS = {frozenset(p) for p in (('sedan_wagon', 'suv_cross'), ('sedan_hatch', 'suv_cross'), ('suv', 'van_mini'))}


def mismatch(tele):
    """An unforced swap whose real car is another body than the puppet it replaces: the swap event's look before
    ('from', what the player saw) and the vehicle's ('to'). Same body or a NEAR_LOOKS pair is a match. Swap events
    without from/to (older builds) fall back to the vehicle body against the model car's body."""
    swaps = _swaps_in(tele)
    rs = tele.series('r', key='vid')
    events, n = [], 0
    pairs = defaultdict(int)
    for sw in swaps:
        a, b = sw.get('from'), sw.get('to')
        if a in VARIANT_BODY and b in VARIANT_BODY:
            n += 1
            if VARIANT_BODY[a] != VARIANT_BODY[b] and frozenset((a, b)) not in NEAR_LOOKS and not sw.get('forced'):
                pairs[f'{a}->{b}'] += 1
                events.append({'t': sw['t'], 'vid': sw.get('vid'), 'id': sw.get('car'), 'from': a, 'to': b,
                               'cost': sw.get('cost'), 'severity': 1})
            continue
        after = _after(rs.get(sw.get('vid'), []), sw['t'], 1.5)
        if not after:
            continue
        l = after[0]
        if l.get('body') is None or l.get('carBody') is None:
            continue
        n += 1
        if l['body'] != l['carBody'] and not sw.get('forced'):
            pairs[f'{l.get("carBody")}->{l.get("body")}'] += 1
            events.append({'t': sw['t'], 'vid': sw.get('vid'), 'id': sw.get('car'), 'car_body': l['carBody'],
                           'vehicle_body': l['body'], 'model': l.get('model'), 'severity': 1})
    m = _metric('swap_mismatch', round(100.0 * len(events) / n, 1) if n else None, '% of swaps', n=n, events=events)
    m['pairs'] = dict(pairs)
    return m


# ------------------------------------------------------------------ behaviour
def weave(tele):
    """A -> B -> A lane changes within 10 s (LOD 1 and soft-body cars)."""
    events, km = [], 0.0
    for kind, key in (('p', 'id'), ('r', 'id')):
        for cid, s in tele.series(kind, key=key).items():
            s = [l for l in s if tele.ready(l['t']) and l.get('lane') is not None]
            km += _km(s)
            changes = []
            for a, b in zip(s, s[1:]):
                if a['lane'] != b['lane']:
                    changes.append((b['t'], a['lane'], b['lane']))
            for c1, c2 in zip(changes, changes[1:]):
                if c2[2] == c1[1] and c2[0] - c1[0] <= WEAVE_S:
                    events.append({'t': c1[0], 'id': cid, 'tier': kind, 'lanes': [c1[1], c1[2], c2[2]],
                                   'dt_s': round(c2[0] - c1[0], 1), 'severity': WEAVE_S - (c2[0] - c1[0])})
    return _metric('weave', _rate(len(events), km), 'per car-km', n=round(km, 2), events=events)


def ai_moves(tele):
    """Parked or standby pool cars moving on their own (the game's traffic AI took them back)."""
    events = []
    seen = set()
    by = tele.series('pk', key='vid')
    for vid, s in by.items():
        # two samples in a row moving at a physical speed (one huge reading is the car being placed)
        moving = [l for l in s if l.get('state') == 'parked' and tele.ready(l['t'])
                  and AI_MOVE_MS < (l.get('speed') or 0) <= MAX_PHYSICAL_MS]
        for a, b in zip(moving, moving[1:]):
            # 2026-12-03 (i405-reload): a switched-off car keeps reporting its last velocity (21 m/s for 15 s at one
            # spot); only a car whose position changes is moving
            moved = (a.get('x') is None or b.get('x') is None
                     or math.hypot(b['x'] - a['x'], (b.get('y') or 0) - (a.get('y') or 0)) > 1.0)
            if vid not in seen and b['t'] - a['t'] <= 2.5 and moved:
                seen.add(vid)
                events.append({'t': a['t'], 'vid': vid, 'speed': b['speed'], 'model': a.get('model'),
                               'severity': b['speed']})
    return _metric('parked_cars_moving', len(events), 'cars', events=events)


# ------------------------------------------------------------------ cost and validity
def _pct(xs, p):
    if not xs:
        return None
    xs = sorted(xs)
    k = (len(xs) - 1) * p / 100.0
    f = math.floor(k)
    c = min(f + 1, len(xs) - 1)
    return round(xs[f] + (xs[c] - xs[f]) * (k - f), 3)


def perf(tele):
    fr = [l for l in tele.kind['f'] if tele.ready(l['t'])]
    ours = [l['ours'] for l in fr if l.get('ours') is not None]
    teleMs = [l['teleMs'] for l in fr if l.get('teleMs') is not None]
    spikes = [l for l in tele.kind['e'] if l.get('kind') == 'spike' and tele.ready(l['t'])]
    # a spike is ours when our modules took over half of it
    ours_spikes = [s for s in spikes if (s.get('ours') or 0) > 0.5 * (s.get('frameMs') or 1e9)]
    m = _metric('ours_ms_p95', _pct(ours, 95), 'ms', n=len(ours),
                events=[{'t': s['t'], 'frameMs': s.get('frameMs'), 'ours': s.get('ours'), 'severity': s.get('ours', 0)}
                        for s in ours_spikes])
    m['p50'] = _pct(ours, 50)
    m['tele_ms_p95'] = _pct(teleMs, 95)
    m['spikes_ours'] = len(ours_spikes)
    m['spikes_all'] = len(spikes)
    return m


def validity(tele):
    """Is this run worth comparing? Low fps (unfocused window), auto mode on, too little ready time."""
    hb = tele.hb
    fps = [l.get('fps') or 0 for l in hb if (l.get('ready') or {}).get('ready')]
    ready_s = sum(1 for l in hb if (l.get('ready') or {}).get('ready'))
    low = sum(1 for f in fps if f < MIN_FPS)
    reasons = []
    if fps and low > 0.2 * len(fps):
        reasons.append(f'fps under {MIN_FPS:.0f} for {100 * low / len(fps):.0f}% of the ready time (window unfocused?)')
    if any(l.get('auto') for l in hb):
        reasons.append('auto mode was on (caps moved during the run)')
    if ready_s < 30:
        reasons.append(f'only {ready_s} s of ready time')
    errs = [l for l in tele.kind['err']]
    if errs:
        reasons.append(f'{len(errs)} telemetry errors, first: {errs[0].get("err")}')
    return {'valid': not reasons, 'reasons': reasons, 'ready_s': ready_s,
            'fps_p50': _pct(fps, 50), 'fps_p05': _pct(fps, 5), 'span_s': round(tele.span_s(), 1)}


CHECKERS = [bounce, sky, no_ground, dropin, spin, mismatch, weave, ai_moves, perf]


def run_all(path_or_lines):
    lines = path_or_lines if isinstance(path_or_lines, list) else load(path_or_lines)
    tele = Tele(lines)
    metrics = {}
    for fn in CHECKERS:
        m = fn(tele)
        metrics[m['name']] = m
    return {'validity': validity(tele), 'metrics': metrics,
            'counts': {k: len(v) for k, v in tele.kind.items()}}


# ------------------------------------------------------------------ baseline diff
# a metric regresses when it is worse than the baseline by more than max(abs, rel * baseline)
TOLERANCE = {
    'lod1_bounce': (0.5, 0.5), 'lod1_off_road': (0.5, 0.5), 'lod1_no_ground': (2.0, 0.5), 'swap_drop_in': (5.0, 0.5),
    'swap_spin': (5.0, 0.5),
    'swap_mismatch': (5.0, 0.5), 'weave': (0.5, 0.5), 'parked_cars_moving': (0, 0), 'ours_ms_p95': (0.2, 0.25),
}


def diff(result, baseline):
    out = {}
    for name, m in result['metrics'].items():
        b = (baseline or {}).get('metrics', {}).get(name)
        v, bv = m.get('value'), b and b.get('value')
        if v is None or bv is None:
            out[name] = {'status': 'no data' if v is None else 'new', 'value': v, 'baseline': bv}
            continue
        abs_t, rel_t = TOLERANCE.get(name, (0.0, 0.25))
        tol = max(abs_t, rel_t * abs(bv))
        worse = v - bv if m.get('better', 'lower') == 'lower' else bv - v
        status = 'regressed' if worse > tol else ('improved' if worse < -tol else 'same')
        out[name] = {'status': status, 'value': v, 'baseline': bv, 'tolerance': round(tol, 3)}
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('run')
    ap.add_argument('--baseline')
    a = ap.parse_args(argv)
    res = run_all(a.run)
    if a.baseline:
        bpath = a.baseline
        base = None
        rj = os.path.join(bpath, 'report.json') if os.path.isdir(bpath) else None
        if rj and os.path.isfile(rj):
            with open(rj, encoding='utf-8') as f:
                base = json.load(f).get('checks')
        res['diff'] = diff(res, base or run_all(bpath))
    print(json.dumps(res, indent=1, default=str))


if __name__ == '__main__':
    main()
