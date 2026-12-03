#!/usr/bin/env python3
"""Renders the debug map's recorded draw calls to PNG, for PR screenshots without the game.

    HW_MAP_DUMP=map.json python tools/run_tests.py debugmap     # the fake-engine run records the map's draw calls
    python tools/render_debugmap.py map.json out/                # out/map_near.png, map_mid.png, map_all.png

The draw calls come from debugmap.paint (the same code the game runs, with a recording painter instead of the ImGui
draw list), so roads, cells, cars, rings and labels are exactly what the game draws; the window frame and the legend
around them are drawn here to look like the ImGui window. Needs Pillow.
"""
import json
import os
import sys

from PIL import Image, ImageDraw, ImageFont

SS = 2  # supersampling


def font(size):
    for f in ('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf', 'DejaVuSans.ttf', 'arial.ttf'):
        try:
            return ImageFont.truetype(f, size * SS)
        except OSError:
            continue
    return ImageFont.load_default()


def rgba(c):
    return tuple(int(max(0, min(1, x)) * 255 + 0.5) for x in (c + [1])[:4])


def paint(img, ops, ox, oy, fnt):
    d = ImageDraw.Draw(img, 'RGBA')

    def P(x, y):
        return ((x + ox) * SS, (y + oy) * SS)

    for o in ops:
        k = o[0]
        if k == 'r':
            x0, y0, x1, y1, c = o[1:6]
            d.rectangle([P(x0, y0), P(x1, y1)], fill=rgba(c))
        elif k == 'l':
            x1, y1, x2, y2, c, th = o[1:7]
            w = max(1, int(round(th * SS)))
            d.line([P(x1, y1), P(x2, y2)], fill=rgba(c), width=w)
            if 3 <= th <= 6:  # round joints for the car bars and the player arrow
                r = th * SS / 2
                for x, y in ((x1, y1), (x2, y2)):
                    px, py = P(x, y)
                    d.ellipse([px - r, py - r, px + r, py + r], fill=rgba(c))
        elif k == 'c':
            x, y, r, c, th = o[1:6]
            px, py = P(x, y)
            r *= SS
            d.ellipse([px - r, py - r, px + r, py + r], outline=rgba(c), width=max(1, int(round(th * SS))))
        elif k == 'd':
            x, y, r, c = o[1:5]
            px, py = P(x, y)
            r *= SS
            d.ellipse([px - r, py - r, px + r, py + r], fill=rgba(c))
        elif k == 't':
            x, y, c, s = o[1:5]
            d.text(P(x, y), s, fill=rgba(c), font=fnt)


def window(dump, shot, path):
    W, MAP, TOP, BOTTOM = 920, 900, 92, 150
    H = TOP + MAP + BOTTOM
    img = Image.new('RGB', (W * SS, H * SS), (37, 38, 43))
    d = ImageDraw.Draw(img, 'RGBA')
    f13, f12 = font(13), font(12)
    d.rectangle([0, 0, W * SS, 24 * SS], fill=(41, 74, 122, 255))
    d.text((8 * SS, 5 * SS), 'hwTraffic map', fill=(240, 240, 240, 255), font=f13)
    # controls row (as debugui.mapControls lays it out)
    x = 10
    d.text((x * SS, 34 * SS), 'Zoom:', fill=(220, 220, 220, 255), font=f13)
    x += 46
    r = shot['radius']
    for lbl, rv in (('150 m', 150), ('400 m', 400), ('1 km', 1000), ('3 km', 3000), ('10 km', 10000), ('all', 0)):
        sel = (shot['name'] == 'all' and rv == 0) or abs(rv - r) < 1
        t = lbl + (' *' if sel else '')
        tw = d.textlength(t, font=f13) / SS + 14
        d.rectangle([x * SS, 30 * SS, (x + tw) * SS, 50 * SS], fill=(66, 150, 250, 110 if not sel else 200))
        d.text(((x + 7) * SS, 33 * SS), t, fill=(240, 240, 240, 255), font=f13)
        x += tw + 6
    d.text(((x + 6) * SS, 34 * SS), 'wheel zoom, drag pan, double-click re-centre, right-click a car to inspect it',
           fill=(150, 150, 155, 255), font=f12)
    x = 10
    for lbl in ('roads & cells', 'Earth ground', 'LOD ranges', 'model cars', 'LOD 3', 'standby / parked',
                'game traffic', 'swaps', 'labels'):
        d.rectangle([x * SS, 60 * SS, (x + 14) * SS, 74 * SS], fill=(66, 150, 250, 200))
        d.text(((x + 3) * SS, 58 * SS), '✓', fill=(255, 255, 255, 255), font=f12)
        d.text(((x + 19) * SS, 60 * SS), lbl, fill=(220, 220, 220, 255), font=f12)
        x += 19 + d.textlength(lbl, font=f12) / SS + 14
    # the map, clipped to its rectangle (the ImGui clip rect in game)
    m = Image.new('RGB', (MAP * SS, MAP * SS), (0, 0, 0))
    paint(m, shot['ops'], 0, 0, f12)
    img.paste(m, (10 * SS, TOP * SS))
    # legend (as debugui.mapLegend)
    y = TOP + MAP + 8
    b = dump['budget']
    world = b.get('world', 0)
    d.text((10 * SS, y * SS), 'Physics cars: %d of %d   (soft body %d, standby %d, game traffic %d; parked off %d; pool %d)'
           % (b['active'], b['cap'], b['bound'], b['standby'], world, b['parked'], b['pool']), fill=(220, 220, 220, 255), font=f13)
    y += 20
    bw = 320
    total = max(b['cap'], b['active'])
    d.rectangle([10 * SS, y * SS, (10 + bw) * SS, (y + 14) * SS], fill=(255, 255, 255, 20))
    x = 10
    kinds = dump['kinds']
    for n, ki in ((b['bound'], 0), (b['standby'], 5), (world, 7)):
        if n:
            x1 = x + bw * n / total
            d.rectangle([x * SS, y * SS, (x1 - 1) * SS, (y + 14) * SS], fill=rgba(kinds[ki]['col']))
            x = x1
    cx = 10 + bw * b['cap'] / total
    d.line([(cx * SS, (y - 2) * SS), (cx * SS, (y + 16) * SS)], fill=(220, 220, 220, 255), width=2 * SS)
    y += 22
    x = 10
    for i, k in enumerate(kinds):
        if i == 5:
            y += 20
            x = 10
        d.ellipse([(x + 1) * SS, (y + 3) * SS, (x + 10) * SS, (y + 12) * SS], fill=rgba(k['col']))
        t = '%s %d' % (k['label'], k['n'])
        d.text(((x + 15) * SS, y * SS), t, fill=(220, 220, 220, 255), font=f13)
        x += 15 + d.textlength(t, font=f13) / SS + 18
    y += 22
    d.text((10 * SS, y * SS), 'Roads: colour = speed against free flow (green free, red stopped), width = density; pale band = '
           'micro window.', fill=(150, 150, 155, 255), font=f12)
    d.text((10 * SS, (y + 16) * SS), 'Simulated area %.1f km round you.   Earth ground loaded out to %.0f m along the roads.'
           % (dump['extent'] / 1000, dump['groundR']), fill=(150, 150, 155, 255), font=f12)
    img = img.resize((W, H), Image.LANCZOS)
    img.save(path)


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    dump = json.load(open(sys.argv[1]))
    out = sys.argv[2]
    os.makedirs(out, exist_ok=True)
    for shot in dump['shots']:
        p = os.path.join(out, 'map_%s.png' % shot['name'])
        window(dump, shot, p)
        print(p)


if __name__ == '__main__':
    main()
