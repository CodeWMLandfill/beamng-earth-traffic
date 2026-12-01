#!/usr/bin/env python3
"""Renders the puppet meshes from tools/make_meshes.py to a contact sheet, to check the look without the game.

    pip install numpy pillow
    python tools/preview_meshes.py [out.png] [--low]     # --low: the far detail level instead of the near one

A small z-buffer rasteriser with flat shading (no reflections, lamps not glowing): the game's own look is checked in
the debug window's Models tab (lineup).
"""
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import make_meshes  # noqa: E402

PAINTS = [(0.62, 0.08, 0.08), (0.12, 0.20, 0.42), (0.80, 0.80, 0.80), (0.10, 0.10, 0.11), (0.55, 0.56, 0.58),
          (0.10, 0.30, 0.15), (0.72, 0.64, 0.50), (0.92, 0.92, 0.92), (0.35, 0.10, 0.12), (0.20, 0.35, 0.55),
          (0.85, 0.85, 0.82)]
BASE = {'hwt_glass': (0.10, 0.13, 0.17), 'hwt_dark': (0.06, 0.06, 0.06), 'hwt_chrome': (0.70, 0.71, 0.73),
        'hwt_trailer': (0.86, 0.86, 0.86), 'hwt_tail': (0.85, 0.06, 0.04), 'hwt_head': (0.98, 0.97, 0.90)}
LIGHT = (-0.45, -0.35, 0.82)


def render(mesh, paint, yaw_deg, pitch_deg, size=(420, 260), scale=None):
    import numpy as np
    W, H = size
    img = np.ones((H, W, 3)) * np.array([0.93, 0.94, 0.95])
    zbuf = np.full((H, W), -1e9)
    yaw, pitch = math.radians(yaw_deg), math.radians(pitch_deg)
    cy, sy, cp, sp = math.cos(yaw), math.sin(yaw), math.cos(pitch), math.sin(pitch)
    ln = math.sqrt(sum(x * x for x in LIGHT))
    light = [x / ln for x in LIGHT]

    def cam(p):
        # world (x right, y forward, z up) -> view (u right, v up, depth toward the viewer)
        x, y = p[0] * cy - p[1] * sy, p[0] * sy + p[1] * cy
        z = p[2] - 0.8
        return x, z * cp - y * sp, y * cp + z * sp

    lo, hi = mesh.bounds()
    ext = max(hi[0] - lo[0], hi[1] - lo[1])
    s = scale or (W * 0.80 / ext)
    for mt, tris in mesh.parts.items():
        base = paint if mt == 'hwt_body' else BASE[mt]
        for t in tris:
            n = make_meshes._normal(*t)
            sh = 1.0 if mt in ('hwt_tail', 'hwt_head') else 0.30 + 0.70 * max(0.0, sum(n[i] * light[i] for i in range(3)))
            col = np.array([min(1, c * sh) for c in base])
            P = [cam(p) for p in t]
            xs = [W / 2 + q[0] * s for q in P]
            ys = [H * 0.62 - q[1] * s for q in P]
            ds = [q[2] for q in P]
            x0, x1 = max(0, int(min(xs))), min(W - 1, int(max(xs)) + 1)
            y0, y1 = max(0, int(min(ys))), min(H - 1, int(max(ys)) + 1)
            if x0 > x1 or y0 > y1:
                continue
            gx, gy = np.meshgrid(np.arange(x0, x1 + 1) + 0.5, np.arange(y0, y1 + 1) + 0.5)
            den = (ys[1] - ys[2]) * (xs[0] - xs[2]) + (xs[2] - xs[1]) * (ys[0] - ys[2])
            if abs(den) < 1e-9:
                continue
            a = ((ys[1] - ys[2]) * (gx - xs[2]) + (xs[2] - xs[1]) * (gy - ys[2])) / den
            b = ((ys[2] - ys[0]) * (gx - xs[2]) + (xs[0] - xs[2]) * (gy - ys[2])) / den
            c = 1 - a - b
            inside = (a >= -1e-4) & (b >= -1e-4) & (c >= -1e-4)
            d = a * ds[0] + b * ds[1] + c * ds[2]
            sub = zbuf[y0:y1 + 1, x0:x1 + 1]
            win = inside & (d > sub + 1e-5)
            sub[win] = d[win]
            img[y0:y1 + 1, x0:x1 + 1][win] = col
    return img


def main():
    import numpy as np
    from PIL import Image, ImageDraw

    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    low = '--low' in sys.argv
    out = args[0] if args else os.path.join(make_meshes.ROOT, 'dist', 'mesh_preview%s.png' % ('_low' if low else ''))
    os.makedirs(os.path.dirname(out), exist_ok=True)
    tiles = []
    for vi, v in enumerate(make_meshes.VARIANTS):
        mesh = make_meshes.car(v, detail=not low)
        paint = PAINTS[vi % len(PAINTS)]
        for label, yaw, pitch in (('rear', 215, 18), ('front', 35, 18)):
            im = Image.fromarray((render(mesh, paint, yaw, pitch) * 255).astype(np.uint8))
            ImageDraw.Draw(im).text((8, 6), '%s  %s  %d tris  %.2f m' % (v['name'], label, mesh.count(), v['L']),
                                    fill=(30, 30, 30))
            tiles.append(im)
    cols = 4
    w, h = tiles[0].size
    rows = (len(tiles) + cols - 1) // cols
    sheet = Image.new('RGB', (cols * w, rows * h), (255, 255, 255))
    for i, t in enumerate(tiles):
        sheet.paste(t, ((i % cols) * w, (i // cols) * h))
    sheet.save(out)
    print('wrote', out)


if __name__ == '__main__':
    main()
