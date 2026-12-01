#!/usr/bin/env python3
"""Writes the puppet meshes (low-poly cars, one per body type) as Collada Z-up files plus their material file.

    python tools/make_meshes.py        # -> mod/art/shapes/hwTraffic/{sedan,suv,pickup,van,truck}.dae

Cars face +Y with the origin at the centre of the footprint on the ground (puppets.lua places the centre).
Materials: hwt_body takes the per-instance paint colour (instanceDiffuse), hwt_glass, hwt_dark (tyres, bumpers),
hwt_tail and hwt_head (lamps). Same Collada layout as BeamNG.Earth's server/dae.py (MIT); the game compiles .cdae.
"""
import json
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, 'mod', 'art', 'shapes', 'hwTraffic')

# name: (length, width, body height, roof height, hood share, cabin share, trunk share)
BODIES = {
    'sedan': (4.7, 1.85, 0.85, 1.45, 0.30, 0.45, 0.25),
    'suv': (4.8, 1.95, 1.0, 1.75, 0.25, 0.60, 0.15),
    'pickup': (5.6, 2.0, 1.05, 1.85, 0.27, 0.33, 0.40),
    'van': (5.2, 2.0, 1.1, 2.1, 0.15, 0.85, 0.0),
    'truck': (16.5, 2.55, 1.4, 3.6, 0.0, 0.14, 0.86),
}


class Mesh:
    def __init__(self):
        self.parts = {}  # material -> (positions, normals, tris)

    def quad(self, mat, a, b, c, d):
        pos, nrm, tri = self.parts.setdefault(mat, ([], [], []))
        ux, uy, uz = b[0] - a[0], b[1] - a[1], b[2] - a[2]
        vx, vy, vz = d[0] - a[0], d[1] - a[1], d[2] - a[2]
        n = (uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx)
        ln = (n[0] ** 2 + n[1] ** 2 + n[2] ** 2) ** 0.5 or 1
        n = (n[0] / ln, n[1] / ln, n[2] / ln)
        base = len(pos) // 3
        for p in (a, b, c, d):
            pos.extend(p)
            nrm.extend(n)
        tri.extend([base, base + 1, base + 2, base, base + 2, base + 3])

    def box(self, mat, x0, x1, y0, y1, z0, z1, top=None):
        """Axis box; `top` = (y0t, y1t) shrinks the top face along y (a sloped cabin)."""
        ty0, ty1 = top or (y0, y1)
        A = [(x0, y0, z0), (x1, y0, z0), (x1, y1, z0), (x0, y1, z0)]
        B = [(x0, ty0, z1), (x1, ty0, z1), (x1, ty1, z1), (x0, ty1, z1)]
        self.quad(mat, B[0], B[1], B[2], B[3])                 # top (CCW from +Z)
        self.quad(mat, A[3], A[2], A[1], A[0])                 # bottom
        self.quad(mat, A[0], A[1], B[1], B[0])                 # back (-Y)
        self.quad(mat, A[2], A[3], B[3], B[2])                 # front (+Y)
        self.quad(mat, A[1], A[2], B[2], B[1])                 # right (+X)
        self.quad(mat, A[3], A[0], B[0], B[3])                 # left (-X)


def car(name):
    L, W, hb, hr, hood, cab, trunk = BODIES[name]
    m = Mesh()
    y0, y1 = -L / 2, L / 2
    clear = 0.18 if name != 'truck' else 0.35
    w2 = W / 2
    # wheels (dark boxes), slightly inset
    r = 0.34 if name != 'truck' else 0.5
    axles = [y0 + 0.9, y1 - 0.95] if name != 'truck' else [y1 - 1.3, y0 + 1.6, y0 + 3.0, y1 - 5.5]
    for ay in axles:
        for sx in (-1, 1):
            x0, x1 = (w2 - 0.27, w2) if sx > 0 else (-w2, -w2 + 0.27)
            m.box('hwt_dark', x0, x1, ay - r, ay + r, 0, 2 * r)
    # lower body
    m.box('hwt_body', -w2, w2, y0, y1, clear, hb)
    # bumpers
    m.box('hwt_dark', -w2 + 0.05, w2 - 0.05, y0 - 0.05, y0 + 0.12, clear, clear + 0.3)
    m.box('hwt_dark', -w2 + 0.05, w2 - 0.05, y1 - 0.12, y1 + 0.05, clear, clear + 0.3)
    if name == 'truck':
        cab_len = L * cab
        m.box('hwt_body', -w2, w2, y1 - cab_len, y1, hb, hr * 0.85)
        m.box('hwt_glass', -w2 + 0.1, w2 - 0.1, y1 - 0.35, y1 + 0.01, hb + 0.6, hr * 0.8)
        m.box('hwt_trailer', -w2, w2, y0, y1 - cab_len - 0.4, hb, hr)
    else:
        ys = y0 + L * trunk                # back of the cabin
        ye = y1 - L * hood                 # front of the cabin (windscreen base)
        slope = min(0.5, (ye - ys) * 0.2)
        m.box('hwt_body', -w2 + 0.08, w2 - 0.08, ys, ye, hb, hb + 0.08)
        m.box('hwt_glass', -w2 + 0.12, w2 - 0.12, ys, ye, hb + 0.08, hr - 0.06,
              top=(ys + (slope * 0.6 if trunk > 0.05 else 0), ye - slope))
        m.box('hwt_body', -w2 + 0.14, w2 - 0.14, ys + (slope * 0.6 if trunk > 0.05 else 0), ye - slope, hr - 0.06, hr)
    # lamps
    lz = hb - 0.2
    m.box('hwt_tail', -w2 + 0.05, -w2 + 0.4, y0 - 0.02, y0 + 0.03, lz, lz + 0.15)
    m.box('hwt_tail', w2 - 0.4, w2 - 0.05, y0 - 0.02, y0 + 0.03, lz, lz + 0.15)
    m.box('hwt_head', -w2 + 0.1, -w2 + 0.45, y1 - 0.03, y1 + 0.02, lz, lz + 0.14)
    m.box('hwt_head', w2 - 0.45, w2 - 0.1, y1 - 0.03, y1 + 0.02, lz, lz + 0.14)
    return m


def fl(v):
    return ' '.join('%.4f' % x for x in v)


def write_dae(path, mesh, name):
    mats = sorted(mesh.parts)
    eff = ''.join(f'<effect id="{mt}-fx"><profile_COMMON><technique sid="common"><lambert><diffuse><color>0.7 0.7 0.7 1</color>'
                  f'</diffuse></lambert></technique></profile_COMMON></effect>' for mt in mats)
    lib_m = ''.join(f'<material id="{mt}" name="{mt}"><instance_effect url="#{mt}-fx"/></material>' for mt in mats)
    geos, inst = [], []
    for gi, mt in enumerate(mats):
        pos, nrm, tri = mesh.parts[mt]
        nv, nt = len(pos) // 3, len(tri) // 3
        p = ' '.join(f'{i} {i}' for i in tri)
        g = f'g{gi}'
        geos.append(
            f'<geometry id="{g}" name="{name}_{mt}"><mesh>'
            f'<source id="{g}-pos"><float_array id="{g}-pos-a" count="{nv*3}">{fl(pos)}</float_array><technique_common>'
            f'<accessor source="#{g}-pos-a" count="{nv}" stride="3"><param name="X" type="float"/><param name="Y" type="float"/>'
            f'<param name="Z" type="float"/></accessor></technique_common></source>'
            f'<source id="{g}-nrm"><float_array id="{g}-nrm-a" count="{nv*3}">{fl(nrm)}</float_array><technique_common>'
            f'<accessor source="#{g}-nrm-a" count="{nv}" stride="3"><param name="X" type="float"/><param name="Y" type="float"/>'
            f'<param name="Z" type="float"/></accessor></technique_common></source>'
            f'<vertices id="{g}-vtx"><input semantic="POSITION" source="#{g}-pos"/></vertices>'
            f'<triangles material="m{gi}" count="{nt}"><input semantic="VERTEX" source="#{g}-vtx" offset="0"/>'
            f'<input semantic="NORMAL" source="#{g}-nrm" offset="1"/><p>{p}</p></triangles></mesh></geometry>')
        inst.append(f'<instance_geometry url="#{g}"><bind_material><technique_common><instance_material symbol="m{gi}" '
                    f'target="#{mt}"/></technique_common></bind_material></instance_geometry>')
    # BeamNG detail-level naming: base00 / start01 / Colmesh-less shape with one LOD node "<name>_a1"
    xml = f'''<?xml version="1.0" encoding="utf-8"?>
<COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">
<asset><unit name="meter" meter="1"/><up_axis>Z_UP</up_axis></asset>
<library_effects>{eff}</library_effects>
<library_materials>{lib_m}</library_materials>
<library_geometries>{''.join(geos)}</library_geometries>
<library_visual_scenes><visual_scene id="scene"><node id="{name}" name="{name}">{''.join(inst)}</node></visual_scene></library_visual_scenes>
<scene><instance_visual_scene url="#scene"/></scene>
</COLLADA>
'''
    with open(path, 'w', newline='\n') as f:
        f.write(xml)


def stage(color, instance=False, emissive=None):
    s = {'baseColorFactor': color + [1], 'metallicFactor': 0.2 if instance else 0, 'roughnessFactor': 0.45 if instance else 0.8}
    if instance:
        s['instanceDiffuse'] = True
    if emissive:
        s['emissiveFactor'] = emissive
    return s


def materials():
    m = {}
    def add(name, st, **kw):
        m[name] = dict({'name': name, 'mapTo': name, 'class': 'Material', 'version': 1.5, 'Stages': [st, {}, {}, {}]}, **kw)
    add('hwt_body', stage([1, 1, 1], instance=True))
    add('hwt_trailer', stage([0.85, 0.85, 0.85]))
    add('hwt_glass', stage([0.05, 0.07, 0.09]))
    add('hwt_dark', stage([0.03, 0.03, 0.03]))
    add('hwt_tail', stage([0.45, 0.02, 0.02], emissive=[0.25, 0, 0]))
    add('hwt_head', stage([0.9, 0.9, 0.85], emissive=[0.3, 0.3, 0.28]))
    return m


def main():
    os.makedirs(OUT, exist_ok=True)
    for name in BODIES:
        path = os.path.join(OUT, name + '.dae')
        write_dae(path, car(name), name)
        print('wrote', os.path.relpath(path, ROOT))
    with open(os.path.join(OUT, 'hwTraffic.materials.json'), 'w', newline='\n') as f:
        json.dump(materials(), f, indent=2)
    print('wrote materials')


if __name__ == '__main__':
    main()
