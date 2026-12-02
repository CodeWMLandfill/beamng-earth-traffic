#!/usr/bin/env python3
"""Writes the puppet meshes: low-poly lookalikes of the game's stock traffic cars, several variants per body type.

    python tools/make_meshes.py        # -> mod/art/shapes/hwTraffic/*.dae, main.materials.json,
                                       #    mod/lua/ge/extensions/hwTraffic/shapes.lua

The shapes are our own geometry, built here from a few numbers per car (length, width, wheel size, a side
silhouette and a beltline). The numbers follow the size and proportions of the stock traffic cars (a mid-size and a
full-size sedan, a compact hatch, an estate, a boxy SUV, a crossover, pickups, vans, a semi), but no BeamNG mesh,
texture or other asset is used or shipped (decided 2026-12-01: hand-built lookalikes only).

Each car is a loft: cross-sections along the length, each a ring of 8 points (sill, side, beltline, roof edge, on
both sides). The side silhouette gives the roof, windscreen, hood and trunk; the band between beltline and roof
inside the cabin is glass; the sill is raised over each axle to cut wheel arches. Wheels are 10-sided cylinders.

Two files per variant:
  <name>.dae      one detail level (~300-500 triangles), the layout already proven in game
  <name>_lod.dae  two detail levels (base00 > start01 > <name>_a80 and <name>_a8, BeamNG's static-mesh LOD naming:
                  the number is the smallest on-screen size in pixels that uses that level). The low level (~60-90
                  triangles, three materials) is a plain loft without arches, lamps or wheel rims.
config.t.puppetLodShapes picks which one puppets use (off until checked in game: debug window > Models > lineup).

Cars face +Y with the origin at the centre of the footprint on the ground (puppets.lua places the centre).
Materials: hwt_body takes the per-instance paint colour (instanceDiffuse), hwt_glass, hwt_dark (tyres, bumpers,
grilles, pickup beds), hwt_chrome (rims, trim), hwt_trailer, hwt_tail and hwt_head (lamps).
shapes.lua holds every variant's size, body type and share, read by cars.lua, puppets.lua and impostors.lua.
"""
import json
import math
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, 'mod', 'art', 'shapes', 'hwTraffic')
LUA_OUT = os.path.join(ROOT, 'mod', 'lua', 'ge', 'extensions', 'hwTraffic', 'shapes.lua')

# Body types (index = cars.lua body): 1 sedan-like cars, 2 SUVs, 3 pickups, 4 vans, 5 trucks.
# A variant: L length, W width, r wheel radius, tw tyre width, axles (u, 0 = rear end, 1 = front end), clr sill height,
# upper: side silhouette as (u, z) points rear to front, belt: beltline z, cabin: (u0, u1) range with side glass,
# roofW: roof half-width as a share of the body's, bed: (u0, u1) open pickup bed, lamps: (tail z, head z),
# share: share inside its body type.
VARIANTS = [
    # mid-size sedan (Pessima / ETK-like proportions)
    dict(name='sedan', body=1, share=0.36, L=4.75, W=1.80, r=0.32, tw=0.22, axles=(0.20, 0.79), clr=0.20,
         upper=[(0, 0.90), (0.03, 0.98), (0.19, 1.01), (0.31, 1.40), (0.58, 1.43), (0.71, 1.02), (0.96, 0.86), (1, 0.66)],
         belt=1.0, cabin=(0.25, 0.72), roofW=0.80, lamps=(0.86, 0.74)),
    # full-size sedan, long hood and trunk, boxy (Grand Marshal-like)
    dict(name='sedan_full', body=1, share=0.24, L=5.35, W=2.0, r=0.34, tw=0.24, axles=(0.21, 0.76), clr=0.22,
         upper=[(0, 0.95), (0.02, 1.00), (0.22, 1.02), (0.30, 1.42), (0.58, 1.44), (0.67, 1.04), (0.97, 0.95), (1, 0.72)],
         belt=1.03, cabin=(0.26, 0.68), roofW=0.82, lamps=(0.88, 0.80)),
    # compact hatchback (Covet-like)
    dict(name='sedan_hatch', body=1, share=0.22, L=4.05, W=1.68, r=0.30, tw=0.19, axles=(0.17, 0.80), clr=0.19,
         upper=[(0, 0.95), (0.02, 1.08), (0.07, 1.38), (0.12, 1.43), (0.55, 1.45), (0.72, 1.00), (0.97, 0.84), (1, 0.66)],
         belt=0.98, cabin=(0.0, 0.73), roofW=0.80, lamps=(0.98, 0.76)),
    # estate / wagon (ETK-like)
    dict(name='sedan_wagon', body=1, share=0.18, L=4.85, W=1.82, r=0.32, tw=0.22, axles=(0.19, 0.79), clr=0.20,
         upper=[(0, 0.95), (0.02, 1.05), (0.05, 1.40), (0.10, 1.45), (0.58, 1.45), (0.71, 1.02), (0.96, 0.86), (1, 0.66)],
         belt=1.0, cabin=(0.0, 0.72), roofW=0.82, lamps=(0.92, 0.74)),
    # boxy body-on-frame SUV (Roamer-like)
    dict(name='suv', body=2, share=0.55, L=4.75, W=1.88, r=0.38, tw=0.25, axles=(0.20, 0.78), clr=0.32,
         upper=[(0, 1.10), (0.02, 1.82), (0.62, 1.84), (0.72, 1.22), (0.97, 1.14), (1, 0.95)],
         belt=1.22, cabin=(0.0, 0.72), roofW=0.88, lamps=(1.10, 0.98)),
    # rounded crossover
    dict(name='suv_cross', body=2, share=0.45, L=4.65, W=1.86, r=0.36, tw=0.23, axles=(0.19, 0.79), clr=0.26,
         upper=[(0, 1.00), (0.02, 1.25), (0.06, 1.60), (0.14, 1.68), (0.56, 1.69), (0.71, 1.14), (0.96, 1.00), (1, 0.80)],
         belt=1.12, cabin=(0.0, 0.71), roofW=0.80, lamps=(1.05, 0.90)),
    # full-size pickup, regular cab, long bed (D-Series-like)
    dict(name='pickup', body=3, share=0.55, L=5.55, W=2.0, r=0.40, tw=0.26, axles=(0.17, 0.80), clr=0.38,
         upper=[(0, 1.12), (0.44, 1.12), (0.45, 1.86), (0.62, 1.88), (0.69, 1.30), (0.97, 1.22), (1, 1.00)],
         belt=1.30, cabin=(0.45, 0.69), roofW=0.86, bed=(0.0, 0.44), lamps=(1.00, 1.08)),
    # crew-cab pickup, short bed
    dict(name='pickup_crew', body=3, share=0.45, L=5.75, W=2.0, r=0.40, tw=0.26, axles=(0.16, 0.80), clr=0.38,
         upper=[(0, 1.12), (0.33, 1.12), (0.34, 1.86), (0.62, 1.88), (0.69, 1.30), (0.97, 1.22), (1, 1.00)],
         belt=1.30, cabin=(0.34, 0.69), roofW=0.86, bed=(0.0, 0.33), lamps=(1.00, 1.08)),
    # full-size van (H-Series-like)
    dict(name='van', body=4, share=0.55, L=5.35, W=2.0, r=0.38, tw=0.25, axles=(0.17, 0.82), clr=0.30,
         upper=[(0, 2.05), (0.80, 2.08), (0.86, 1.30), (0.98, 1.20), (1, 0.95)],
         belt=1.30, cabin=(0.68, 0.86), roofW=0.90, lamps=(1.10, 1.00)),
    # minivan
    dict(name='van_mini', body=4, share=0.45, L=5.05, W=1.92, r=0.34, tw=0.23, axles=(0.17, 0.80), clr=0.24,
         upper=[(0, 1.00), (0.02, 1.70), (0.62, 1.74), (0.78, 1.18), (0.97, 0.98), (1, 0.78)],
         belt=1.10, cabin=(0.0, 0.78), roofW=0.84, lamps=(1.10, 0.86)),
    # semi: conventional tractor + box trailer
    dict(name='truck', body=5, share=1.0, L=16.5, W=2.55, r=0.52, tw=0.30, axles=(0.07, 0.13, 0.80, 0.86, 0.95),
         clr=0.75, truck=True, lamps=(1.10, 1.10)),
]

BODY_NAMES = ['sedan', 'suv', 'pickup', 'van', 'truck']


class Mesh:
    def __init__(self):
        self.parts = {}  # material -> list of triangles ((p, p, p) with p = (x, y, z))

    def tri(self, mat, a, b, c):
        n = _normal(a, b, c)
        if n is None:
            return
        self.parts.setdefault(mat, []).append((a, b, c))

    def poly(self, mat, pts, out=None):
        """Convex polygon (fan). out = a point the face must point away from (fixes the winding)."""
        pts = _dedupe(pts)
        if len(pts) < 3:
            return
        if out is not None:
            n = _newell(pts)
            c = _centroid(pts)
            if _dot(n, _sub(c, out)) < 0:
                pts = pts[::-1]
        for i in range(1, len(pts) - 1):
            self.tri(mat, pts[0], pts[i], pts[i + 1])

    def box(self, mat, x0, x1, y0, y1, z0, z1):
        c = ((x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2)
        A = [(x0, y0, z0), (x1, y0, z0), (x1, y1, z0), (x0, y1, z0)]
        B = [(x0, y0, z1), (x1, y0, z1), (x1, y1, z1), (x0, y1, z1)]
        for f in ([B[0], B[1], B[2], B[3]], [A[0], A[1], A[2], A[3]], [A[0], A[1], B[1], B[0]],
                  [A[2], A[3], B[3], B[2]], [A[1], A[2], B[2], B[1]], [A[3], A[0], B[0], B[3]]):
            self.poly(mat, f, out=c)

    def count(self):
        return sum(len(t) for t in self.parts.values())

    def bounds(self):
        lo, hi = [1e9] * 3, [-1e9] * 3
        for ts in self.parts.values():
            for t in ts:
                for p in t:
                    for i in range(3):
                        lo[i], hi[i] = min(lo[i], p[i]), max(hi[i], p[i])
        return lo, hi

    def arrays(self, mat, smooth_deg=40):
        """positions, normals (flat, or smoothed across faces within smooth_deg), triangle index list."""
        tris = self.parts[mat]
        fn = [_normal(*t) for t in tris]
        cos_lim = math.cos(math.radians(smooth_deg))
        share = {}
        for ti, t in enumerate(tris):
            for p in t:
                share.setdefault(_key(p), []).append(ti)
        pos, nrm, idx = [], [], []
        for ti, t in enumerate(tris):
            for p in t:
                n = [0.0, 0.0, 0.0]
                for tj in share[_key(p)]:
                    if _dot(fn[tj], fn[ti]) >= cos_lim:
                        n = [n[i] + fn[tj][i] for i in range(3)]
                ln = math.sqrt(sum(x * x for x in n)) or 1
                idx.append(len(pos) // 3)
                pos.extend(p)
                nrm.extend(x / ln for x in n)
        return pos, nrm, idx


def _sub(a, b): return (a[0] - b[0], a[1] - b[1], a[2] - b[2])
def _dot(a, b): return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
def _key(p): return (round(p[0], 4), round(p[1], 4), round(p[2], 4))
def _centroid(pts): return tuple(sum(p[i] for p in pts) / len(pts) for i in range(3))


def _cross(u, v):
    return (u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0])


def _normal(a, b, c):
    n = _cross(_sub(b, a), _sub(c, a))
    ln = math.sqrt(_dot(n, n))
    if ln < 1e-9:
        return None
    return (n[0] / ln, n[1] / ln, n[2] / ln)


def _newell(pts):
    n = [0.0, 0.0, 0.0]
    for i, p in enumerate(pts):
        q = pts[(i + 1) % len(pts)]
        n[0] += (p[1] - q[1]) * (p[2] + q[2])
        n[1] += (p[2] - q[2]) * (p[0] + q[0])
        n[2] += (p[0] - q[0]) * (p[1] + q[1])
    return tuple(n)


def _dedupe(pts):
    out = []
    for p in pts:
        if not out or _key(out[-1]) != _key(p):
            out.append(p)
    if len(out) > 1 and _key(out[0]) == _key(out[-1]):
        out.pop()
    return out


def _interp(pts, u):
    if u <= pts[0][0]:
        return pts[0][1]
    for (u0, z0), (u1, z1) in zip(pts, pts[1:]):
        if u <= u1:
            return z0 if u1 - u0 < 1e-9 else z0 + (z1 - z0) * (u - u0) / (u1 - u0)
    return pts[-1][1]


# ------------------------------------------------------------------ the loft
def loft(m, L, W, y0, y1, upper, belt, clr, cabin=None, roofW=0.85, bed=None, arches=(), r=0.33, detail=True,
         mat='hwt_body', round_m=0.35):
    """Body from y0 (rear) to y1 (front). upper(u) gives the top at u in [0, 1] along this piece."""
    span = y1 - y0
    us = set(u for u, _ in upper)
    if detail:
        us.update(i / 20 for i in range(21))
        R = r * 1.15
        for ua in arches:
            for f in (-1, -0.87, -0.5, 0, 0.5, 0.87, 1):
                us.add(min(1, max(0, ua + f * R / span)))
    else:
        us.update((0, 1))
        if cabin:
            us.update(cabin)
    us = sorted(us)

    def sill(u):
        z = clr
        if detail:
            y = u * span
            R = r * 1.15
            for ua in arches:
                d = abs(y - ua * span)
                if d < R:
                    z = max(z, r + math.sqrt(R * R - d * d) * 0.92)
        return z

    def ring(u):
        y = y0 + u * span
        e = min(u * span, (1 - u) * span)
        shrink = 1 - (0.10 * ((round_m - e) / round_m) ** 2 if e < round_m else 0)
        hw = W / 2 * shrink
        top = _interp(upper, u)
        zb = min(sill(u), top - 0.05)
        zbelt = min(top, belt)
        hasroof = top > belt + 0.02
        incab = bool(cabin) and cabin[0] - 1e-6 <= u <= cabin[1] + 1e-6 and hasroof
        zroof = top if hasroof else zbelt
        hr = hw * roofW if hasroof else hw * 0.97
        if detail:
            zm = zb + 0.5 * (zbelt - zb)
            half = [(hw * 0.95, zb), (hw, zm), (hw * 0.97, zbelt), (hr, zroof)]
        else:
            half = [(hw * 0.97, zb), (hw, zbelt), (hr, zroof)]
        left = [(-x, y, z) for x, z in half]
        right = [(x, y, z) for x, z in reversed(half)]
        return left + right, incab

    rings = [ring(u) for u in us]
    n = len(rings[0][0])
    nh = n // 2
    for k in range(len(us) - 1):
        (a, cabA), (b, cabB) = rings[k], rings[k + 1]
        umid = (us[k] + us[k + 1]) / 2
        isbed = bed and bed[0] - 1e-6 <= umid <= bed[1] + 1e-6
        for i in range(n):
            j = (i + 1) % n
            quad = [a[i], a[j], b[j], b[i]]
            c = _centroid(quad)
            zc = (rings[k][0][0][2] + max(p[2] for p in rings[k][0])) / 2
            out = (0, c[1], zc)
            if j == 0:
                mt = 'hwt_dark'                       # underside
            elif i == nh - 1:                         # top strip (roof / hood / deck)
                dz = abs(b[i][2] - a[i][2]) / max(1e-6, abs(b[i][1] - a[i][1]))
                if isbed:
                    mt = 'hwt_dark'
                elif cabA and cabB and dz > 0.45:
                    mt = 'hwt_glass'                  # windscreen / back glass
                else:
                    mt = mat
            elif (i == nh - 2 or i == nh) and cabA and cabB:
                mt = 'hwt_glass'                      # side windows
            else:
                mt = mat
            m.poly(mt, quad, out=out)
    # end caps
    # end caps: the lower part body, the part above the beltline glass when the cabin reaches the end (hatch glass)
    for k, sign in ((0, -1), (len(rings) - 1, 1)):
        pts, incab = rings[k]
        c = _centroid(pts)
        o = (c[0], c[1] - sign, c[2])
        top = [pts[nh - 2], pts[nh - 1], pts[nh], pts[nh + 1]]
        low = pts[:nh - 1] + pts[nh + 1:]
        m.poly(mat, low, out=o)
        m.poly('hwt_glass' if incab and top[1][2] - top[0][2] > 0.25 else mat, top, out=o)
    return rings


def wheel(m, cx, cy, r, tw, rim=True, sides=10):
    x0, x1 = (cx - tw / 2, cx + tw / 2)
    outer = x1 if cx > 0 else x0
    inner = x0 if cx > 0 else x1
    ang = [2 * math.pi * (k + 0.5) / sides for k in range(sides)]       # a vertex straight down: tyre on the ground
    ring = [(cy + r * math.cos(a), r + r * math.sin(a)) for a in ang]
    centre = (cx, cy, r)
    for k in range(sides):
        a, b = ring[k], ring[(k + 1) % sides]
        m.poly('hwt_dark', [(x0, a[0], a[1]), (x1, a[0], a[1]), (x1, b[0], b[1]), (x0, b[0], b[1])], out=centre)
    m.poly('hwt_dark', [(inner, y, z) for y, z in ring], out=(outer, cy, r))
    if rim:
        rr = r * 0.62
        o2 = outer + (0.005 if cx > 0 else -0.005)
        disc = [(o2, cy + rr * math.cos(a), r + rr * math.sin(a)) for a in ang]
        m.poly('hwt_chrome', disc, out=(inner, cy, r))
    else:
        m.poly('hwt_dark', [(outer, y, z) for y, z in ring], out=(inner, cy, r))


def lamps(m, v, y0, y1, w2):
    tz, hz = v['lamps']
    # tail lamps, rear bumper
    m.box('hwt_tail', -w2 + 0.06, -w2 + 0.42, y0 - 0.02, y0 + 0.02, tz, tz + 0.13)
    m.box('hwt_tail', w2 - 0.42, w2 - 0.06, y0 - 0.02, y0 + 0.02, tz, tz + 0.13)
    # head lamps, grille
    m.box('hwt_head', -w2 + 0.10, -w2 + 0.42, y1 - 0.02, y1 + 0.02, hz, hz + 0.12)
    m.box('hwt_head', w2 - 0.42, w2 - 0.10, y1 - 0.02, y1 + 0.02, hz, hz + 0.12)
    m.box('hwt_dark', -w2 + 0.46, w2 - 0.46, y1 - 0.02, y1 + 0.015, hz - 0.08, hz + 0.12)


def bumpers(m, v, y0, y1, w2):
    z0 = v['clr'] + 0.04
    m.box('hwt_dark', -w2 + 0.10, w2 - 0.10, y0 - 0.04, y0 + 0.10, z0, z0 + 0.16)
    m.box('hwt_dark', -w2 + 0.10, w2 - 0.10, y1 - 0.10, y1 + 0.04, z0, z0 + 0.16)


def car(v, detail=True):
    m = Mesh()
    L, W, r, tw = v['L'], v['W'], v['r'], v['tw']
    y0, y1 = -L / 2, L / 2
    w2 = W / 2
    if v.get('truck'):
        return truck(v, detail)
    ax = [y0 + u * L for u in v['axles']]
    loft(m, L, W, y0, y1, v['upper'], v['belt'], v['clr'], cabin=v['cabin'], roofW=v['roofW'], bed=v.get('bed'),
         arches=v['axles'], r=r, detail=detail)
    for ay in ax:
        for sx in (-1, 1):
            cx = sx * (w2 - tw / 2 - 0.03)
            if detail:
                wheel(m, cx, ay, r, tw)
            else:
                m.box('hwt_dark', cx - tw / 2, cx + tw / 2, ay - r * 0.8, ay + r * 0.8, 0, v['clr'] + 0.02)
    if detail:
        bumpers(m, v, y0, y1, w2)
        lamps(m, v, y0, y1, w2)
    return m


def truck(v, detail=True):
    m = Mesh()
    L, W, r, tw = v['L'], v['W'], v['r'], v['tw']
    y0, y1 = -L / 2, L / 2
    w2 = W / 2
    cab0 = y1 - 3.3
    # trailer: a plain box from the rear to just behind the cab, on the trailer material
    loft(m, cab0 - 0.3 - y0, W, y0, cab0 - 0.3, [(0, 4.0), (1, 4.0)], 4.0, 1.15, detail=False,
         mat='hwt_trailer', round_m=0.1)
    # tractor: sleeper cab and a long hood
    cab_upper = [(0, 3.0), (0.48, 3.0), (0.55, 2.85), (0.62, 1.95), (0.98, 1.80), (1, 1.55)]
    loft(m, y1 - cab0, W * 0.98, cab0, y1, cab_upper, 1.95, v['clr'], cabin=(0.0, 0.62), roofW=0.9,
         arches=((y1 - 1.2 - cab0) / (y1 - cab0),), r=r, detail=detail, round_m=0.25)
    axles = [y0 + 1.3, y0 + 2.6, cab0 - 0.4, cab0 + 0.9, y1 - 1.2]
    for ay in axles:
        for sx in (-1, 1):
            cx = sx * (w2 - tw / 2 - 0.02)
            if detail:
                wheel(m, cx, ay, r, tw, rim=True)
                if ay < y1 - 2:
                    wheel(m, cx - sx * (tw + 0.02), ay, r, tw, rim=False)   # dual tyres
            else:
                m.box('hwt_dark', cx - tw / 2, cx + tw / 2, ay - r * 0.8, ay + r * 0.8, 0, 1.0)
    if detail:
        m.box('hwt_dark', -w2 + 0.3, w2 - 0.3, y0 + 0.5, cab0 + 1.5, 0.9, 1.15)     # frame under the trailer
        tz, hz = v['lamps']
        m.box('hwt_tail', -w2 + 0.05, -w2 + 0.35, y0 - 0.02, y0 + 0.02, tz, tz + 0.15)
        m.box('hwt_tail', w2 - 0.35, w2 - 0.05, y0 - 0.02, y0 + 0.02, tz, tz + 0.15)
        m.box('hwt_head', -w2 + 0.12, -w2 + 0.45, y1 - 0.02, y1 + 0.02, hz, hz + 0.15)
        m.box('hwt_head', w2 - 0.45, w2 - 0.12, y1 - 0.02, y1 + 0.02, hz, hz + 0.15)
        m.box('hwt_chrome', -0.55, 0.55, y1 - 0.02, y1 + 0.02, 0.95, 1.50)          # grille
    return m


# ------------------------------------------------------------------ Collada
def fl(v):
    return ' '.join('%.4f' % x for x in v)


def _geometries(mesh, prefix, gstart):
    geos, inst = [], []
    for gi, mt in enumerate(sorted(mesh.parts)):
        pos, nrm, tri = mesh.arrays(mt)
        nv, nt = len(pos) // 3, len(tri) // 3
        p = ' '.join(f'{i} {i}' for i in tri)
        g = f'g{gstart + gi}'
        geos.append(
            f'<geometry id="{g}" name="{prefix}_{mt}"><mesh>'
            f'<source id="{g}-pos"><float_array id="{g}-pos-a" count="{nv*3}">{fl(pos)}</float_array><technique_common>'
            f'<accessor source="#{g}-pos-a" count="{nv}" stride="3"><param name="X" type="float"/><param name="Y" type="float"/>'
            f'<param name="Z" type="float"/></accessor></technique_common></source>'
            f'<source id="{g}-nrm"><float_array id="{g}-nrm-a" count="{nv*3}">{fl(nrm)}</float_array><technique_common>'
            f'<accessor source="#{g}-nrm-a" count="{nv}" stride="3"><param name="X" type="float"/><param name="Y" type="float"/>'
            f'<param name="Z" type="float"/></accessor></technique_common></source>'
            f'<vertices id="{g}-vtx"><input semantic="POSITION" source="#{g}-pos"/></vertices>'
            f'<triangles material="m_{mt}" count="{nt}"><input semantic="VERTEX" source="#{g}-vtx" offset="0"/>'
            f'<input semantic="NORMAL" source="#{g}-nrm" offset="1"/><p>{p}</p></triangles></mesh></geometry>')
        inst.append(f'<instance_geometry url="#{g}"><bind_material><technique_common><instance_material symbol="m_{mt}" '
                    f'target="#{mt}"/></technique_common></bind_material></instance_geometry>')
    return geos, inst


def write_dae(path, levels):
    """levels = [(node name, mesh)]; one level: a plain node (layout already proven in game); more: base00 > start01."""
    mats = sorted(set(mt for _, mesh in levels for mt in mesh.parts))
    eff = ''.join(f'<effect id="{mt}-fx"><profile_COMMON><technique sid="common"><lambert><diffuse><color>0.7 0.7 0.7 1</color>'
                  f'</diffuse></lambert></technique></profile_COMMON></effect>' for mt in mats)
    lib_m = ''.join(f'<material id="{mt}" name="{mt}"><instance_effect url="#{mt}-fx"/></material>' for mt in mats)
    geos, nodes, g = [], [], 0
    for name, mesh in levels:
        gs, inst = _geometries(mesh, name, g)
        g += len(gs)
        geos += gs
        nodes.append(f'<node id="{name}" name="{name}">{"".join(inst)}</node>')
    if len(levels) == 1:
        scene = nodes[0]
    else:
        scene = f'<node id="base00" name="base00"><node id="start01" name="start01">{"".join(nodes)}</node></node>'
    xml = f'''<?xml version="1.0" encoding="utf-8"?>
<COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">
<asset><unit name="meter" meter="1"/><up_axis>Z_UP</up_axis></asset>
<library_effects>{eff}</library_effects>
<library_materials>{lib_m}</library_materials>
<library_geometries>{''.join(geos)}</library_geometries>
<library_visual_scenes><visual_scene id="scene">{scene}</visual_scene></library_visual_scenes>
<scene><instance_visual_scene url="#scene"/></scene>
</COLLADA>
'''
    with open(path, 'w', newline='\n') as f:
        f.write(xml)


def stage(color, instance=False, emissive=None, metallic=0.0, rough=0.8):
    s = {'baseColorFactor': color + [1], 'metallicFactor': metallic, 'roughnessFactor': rough}
    if instance:
        s['instanceDiffuse'] = True
    if emissive:
        s['emissiveFactor'] = emissive
    return s


def materials():
    m = {}

    def add(name, st):
        m[name] = {'name': name, 'mapTo': name, 'class': 'Material', 'version': 1.5, 'Stages': [st, {}, {}, {}]}
    add('hwt_body', stage([1, 1, 1], instance=True, metallic=0.3, rough=0.4))
    add('hwt_trailer', stage([0.85, 0.85, 0.85]))
    add('hwt_glass', stage([0.04, 0.06, 0.08], metallic=0.1, rough=0.15))
    add('hwt_dark', stage([0.03, 0.03, 0.03]))
    add('hwt_chrome', stage([0.62, 0.63, 0.65], metallic=0.9, rough=0.3))
    add('hwt_tail', stage([0.45, 0.02, 0.02], emissive=[0.25, 0, 0]))
    add('hwt_head', stage([0.9, 0.9, 0.85], emissive=[0.3, 0.3, 0.28]))
    return m


def info(v):
    hi_mesh = car(v)
    lo, hi = hi_mesh.bounds()
    return {'name': v['name'], 'body': v['body'], 'share': v['share'], 'len': v['L'], 'width': v['W'],
            'height': round(hi[2], 2), 'tailZ': v['lamps'][0], 'headZ': v['lamps'][1], 'tris': hi_mesh.count(),
            'trisLow': car(v, False).count()}


def write_lua(path, rows, mats):
    lines = ['-- hwTraffic shapes: the puppet mesh variants. GENERATED by tools/make_meshes.py, do not edit by hand.',
             '-- Each variant: file name, body type (cars.BODIES index), share inside its body type, size in metres',
             '-- (length, width, height), lamp heights and triangle counts (near level, far level).',
             '-- Files: <name>.dae (one detail level) and <name>_lod.dae (two).',
             'local M = {}', '', 'M.VARIANTS = {']
    for r in rows:
        lines.append("  { name = '%s', body = %d, share = %.2f, len = %.2f, width = %.2f, height = %.2f, tailZ = %.2f, "
                     "headZ = %.2f,\n    tris = %d, trisLow = %d }," % (
                         r['name'], r['body'], r['share'], r['len'], r['width'], r['height'], r['tailZ'], r['headZ'],
                         r['tris'], r['trisLow']))
    lines += ['}', '', '-- body type -> list of its variants (in VARIANTS order)', 'M.byBody = {}',
              'for i, v in ipairs(M.VARIANTS) do',
              '  v.index = i',
              '  local l = M.byBody[v.body]',
              '  if not l then l = {}; M.byBody[v.body] = l end',
              '  l[#l + 1] = v',
              'end', '',
              '-- A variant for a body type from a number in [0, 1) (the share decides). Pure, no RNG of its own.',
              'function M.pick(body, x)',
              '  local l = M.byBody[body] or M.byBody[1]',
              '  local acc = 0',
              '  for _, v in ipairs(l) do',
              '    acc = acc + v.share',
              '    if x < acc then return v end',
              '  end',
              '  return l[#l]',
              'end', '',
              '-- The materials (same values as main.materials.json): puppets.lua puts them back onto materials the',
              '-- game registered without them (grey stand-ins it wrote itself).',
              'M.MATERIALS = {']
    for name in sorted(mats):
        st = mats[name]['Stages'][0]
        f = ['baseColorFactor = { %s }' % ', '.join('%g' % x for x in st['baseColorFactor']),
             'metallicFactor = %g' % st['metallicFactor'], 'roughnessFactor = %g' % st['roughnessFactor']]
        if st.get('instanceDiffuse'):
            f.append('instanceDiffuse = true')
        if st.get('emissiveFactor'):
            f.append('emissiveFactor = { %s }' % ', '.join('%g' % x for x in st['emissiveFactor']))
        lines.append('  %s = { %s },' % (name, ', '.join(f)))
    lines += ['}', '', 'return M', '']
    with open(path, 'w', newline='\n') as f:
        f.write('\n'.join(lines))


def main():
    os.makedirs(OUT, exist_ok=True)
    rows = []
    for v in VARIANTS:
        hi, lo = car(v, True), car(v, False)
        write_dae(os.path.join(OUT, v['name'] + '.dae'), [(v['name'], hi)])
        write_dae(os.path.join(OUT, v['name'] + '_lod.dae'), [(v['name'] + '_a80', hi), (v['name'] + '_a8', lo)])
        rows.append(info(v))
        print('%-12s %4d tris (%d materials), low %3d tris (%d materials)' % (
            v['name'], hi.count(), len(hi.parts), lo.count(), len(lo.parts)))
    # main.materials.json: the name BeamNG looks for next to a shape. Under any other name the game does not find the
    # materials when it imports the .dae and writes grey stand-ins to <user folder>/art/shapes/hwTraffic/
    # main.materials.json, which then shadow ours (0.7.0-test: white cars, no glass or lamps).
    with open(os.path.join(OUT, 'main.materials.json'), 'w', newline='\n') as f:
        json.dump(materials(), f, indent=2)
    write_lua(LUA_OUT, rows, materials())
    print('wrote materials and', os.path.relpath(LUA_OUT, ROOT))


if __name__ == '__main__':
    main()
