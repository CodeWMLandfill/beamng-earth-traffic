#!/usr/bin/env python3
"""Turns a top-down capture (debug window > Capture > Record times of day) into GIFs.

    pip install pillow
    python tools/make_gifs.py                      # newest run in your BeamNG user folder
    python tools/make_gifs.py <run folder>         # a specific run (the folder with manifest.json)
    python tools/make_gifs.py --width 480          # smaller GIFs (default 640 px per time of day)

Writes into the run folder:
    <slot>.gif         one GIF per time of day, labelled (time, cars in view, mean speed)
    compare.gif        all times of day side by side in a grid, playing in sync
The user folder is found at %LOCALAPPDATA%\\BeamNG\\BeamNG.drive\\current (or pass --user).
"""
import argparse
import glob
import json
import os
import sys

try:
    from PIL import Image, ImageDraw, ImageFont
except ImportError:
    print('This needs Pillow: pip install pillow')
    sys.exit(2)


def default_user_folder():
    for base in (os.environ.get('LOCALAPPDATA'), os.path.expanduser('~/AppData/Local')):
        if base:
            p = os.path.join(base, 'BeamNG', 'BeamNG.drive', 'current')
            if os.path.isdir(p):
                return p
    return None


def newest_run(user):
    runs = sorted(glob.glob(os.path.join(user, 'settings', 'hwTraffic', 'captures', '*', 'manifest.json')))
    return os.path.dirname(runs[-1]) if runs else None


def frames_of(run, slot, user):
    pats = [os.path.join(run, slot['dir'], 'f_*.*')]
    if user:   # some game versions put screenshots under screenshots/ with the same relative path
        pats.append(os.path.join(user, 'screenshots', 'settings', 'hwTraffic', 'captures', os.path.basename(run), slot['dir'], 'f_*.*'))
    for p in pats:
        files = sorted(f for f in glob.glob(p) if f.lower().endswith(('.jpg', '.jpeg', '.png')))
        if files:
            return files
    return []


def font(size):
    for name in ('arialbd.ttf', 'Arial Bold.ttf', 'DejaVuSans-Bold.ttf', 'arial.ttf'):
        try:
            return ImageFont.truetype(name, size)
        except OSError:
            pass
    return ImageFont.load_default()


def label_text(slot):
    lines = [slot.get('label', slot['id'])]
    for s in slot.get('stats') or []:
        bits = [f"{s['cw']}: {s['inView']} cars"]
        if s.get('meanKmh') is not None:
            bits.append(f"{s['meanKmh']:.0f} km/h")
        if s.get('flowVph') is not None:
            bits.append(f"{s['flowVph']:.0f} veh/h")
        lines.append('  '.join(bits))
    return lines


def prepare(files, width, lines):
    big, small = font(max(14, width // 26)), font(max(11, width // 40))
    out = []
    for f in files:
        im = Image.open(f).convert('RGB')
        h = round(im.height * width / im.width)
        im = im.resize((width, h), Image.LANCZOS)
        d = ImageDraw.Draw(im)
        pad = 6
        y = pad
        boxw = int(width * 0.62)
        boxh = pad * 2 + big.size + (len(lines) - 1) * (small.size + 3) + 4
        d.rectangle([0, 0, boxw, boxh], fill=(0, 0, 0))
        d.text((pad, y), lines[0], fill=(255, 255, 255), font=big)
        y += big.size + 6
        for ln in lines[1:]:
            d.text((pad, y), ln, fill=(210, 210, 210), font=small)
            y += small.size + 3
        out.append(im)
    return out


def save_gif(frames, path, fps):
    ms = max(20, round(1000 / fps))
    pal = [f.convert('P', palette=Image.ADAPTIVE, colors=128) for f in frames]
    pal[0].save(path, save_all=True, append_images=pal[1:], duration=ms, loop=0, optimize=True)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('run', nargs='?', help='run folder (with manifest.json); default: the newest run')
    ap.add_argument('--user', help='BeamNG user folder')
    ap.add_argument('--width', type=int, default=640, help='width of each time of day in px')
    ap.add_argument('--cols', type=int, default=2, help='columns in compare.gif')
    a = ap.parse_args(argv)
    user = a.user or default_user_folder()
    run = a.run or (user and newest_run(user))
    if not run or not os.path.isfile(os.path.join(run, 'manifest.json')):
        print('No capture found. Record one in the game (debug window > Capture), or pass the run folder.')
        if user:
            print(f'  looked in {os.path.join(user, "settings", "hwTraffic", "captures")}')
        return False
    with open(os.path.join(run, 'manifest.json'), encoding='utf-8-sig') as f:
        man = json.load(f)
    fps = man.get('fps') or 6
    slots = man.get('slots') or []
    if isinstance(slots, dict):   # an empty Lua table can come out as {}
        slots = list(slots.values())
    per = []
    for slot in slots:
        files = frames_of(run, slot, user)
        if not files:
            print(f"  {slot.get('label')}: no frames found in {os.path.join(run, slot['dir'])}")
            continue
        frames = prepare(files, a.width, label_text(slot))
        out = os.path.join(run, f"{slot['id']}.gif")
        save_gif(frames, out, fps)
        print(f"  {slot.get('label')}: {len(frames)} frames -> {out}")
        per.append(frames)
    if not per:
        print('No frames found. If the game saved them elsewhere, search the user folder for f_000.* and pass --user.')
        return False
    if len(per) > 1:
        n = min(len(p) for p in per)
        cols = max(1, min(a.cols, len(per)))
        rows = (len(per) + cols - 1) // cols
        w, h = per[0][0].size
        grid = []
        for i in range(n):
            g = Image.new('RGB', (cols * w + (cols - 1) * 4, rows * h + (rows - 1) * 4), (255, 255, 255))
            for k, p in enumerate(per):
                g.paste(p[i].resize((w, h)), ((k % cols) * (w + 4), (k // cols) * (h + 4)))
            grid.append(g)
        out = os.path.join(run, 'compare.gif')
        save_gif(grid, out, fps)
        print(f'  comparison: {out}')
    return True


if __name__ == '__main__':
    sys.exit(0 if main() else 1)
