#!/usr/bin/env python3
"""One command, no clicking: install the dev build into the TEST user folder, start BeamNG, run a suite through the
file mailbox, collect the telemetry and logs, close the game, check the run and compare it with the baseline.

    python tools/harness/run.py --suite smoke --asked          # Aidan asked for a run now
    python tools/harness/run.py --suite i405-nightly           # nightly window only (03:00-07:00 Pacific)
    python tools/harness/run.py --check runs/<id>              # re-check a finished run (also in the cloud)

Settings live in tools/harness/local.json (not committed; see local.example.json). Exit codes: 0 pass,
1 regressions or errors, 2 run invalid or crashed, 3 refused by a guard.

Guards (the plan's safety rules):
- runs only when asked (--asked) or inside the nightly window; at night only after 15 min without input;
- never when BeamNG is already running (Aidan may be playing);
- only ever installs into, and launches with, the separate test user folder, never the normal one.
"""
import argparse
import datetime
import json
import os
import shutil
import subprocess
import sys
import time
import traceback

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.dirname(HERE))

from harness import checkers, report  # noqa: E402
from harness.mailbox import HarnessError, Mailbox, find_harness_dir  # noqa: E402
# quick by default (owner 2026-12-03: "the tests take way too long"): half-length drives and perf phases; --full
# for the overnight runs. Read before the suites are built.
os.environ['HWT_QUICK'] = '0' if '--full' in sys.argv else '1'
if '--fresh-lod1' in sys.argv:
    os.environ['HWT_FRESH_LOD1'] = '1'
from harness.suites import SUITES  # noqa: E402

DEFAULTS = {
    'beamng_exe': r'C:\Program Files (x86)\Steam\steamapps\common\BeamNG.drive\BeamNG.drive.exe',
    'user_root': r'C:\BeamNGTest',          # -userpath: the test user folder, never the normal one
    'mods_dir': None,                       # default: found after the first start (<user_root>[/<version>]/mods)
    'extra_args': [],
    'earth_cmd': None,                      # command line that starts BeamNG.Earth with the test folder (probe M0)
    'earth_env': {},                        # environment for earth_cmd (LOCALAPPDATA: the app's own settings)
    'copy_from_user': ['settings/hwTraffic/corridors', 'settings/hwTraffic/us'],
    'timezone': 'America/Los_Angeles',
    'window': [3, 7],                       # nightly window, local hours [start, end)
    'idle_min': 15,
    'exe_names': ['BeamNG.drive.x64.exe', 'BeamNG.drive.exe', 'BeamNG.tech.x64.exe'],
    'heartbeat_timeout_s': 60,
    'start_timeout_s': 300,
    'runs_dir': os.path.join(ROOT, 'runs'),
}


def load_config(path=None):
    cfg = dict(DEFAULTS)
    path = path or os.path.join(HERE, 'local.json')
    if os.path.isfile(path):
        with open(path, encoding='utf-8') as f:
            cfg.update(json.load(f))
    return cfg


def normal_user_folder():
    la = os.environ.get('LOCALAPPDATA')
    return os.path.normcase(os.path.abspath(os.path.join(la, 'BeamNG'))) if la else None


# ------------------------------------------------------------------ guards
def local_hour(tz):
    try:
        from zoneinfo import ZoneInfo
        return datetime.datetime.now(ZoneInfo(tz)).hour
    except Exception:  # no tz database (Windows without tzdata): fall back to the PC's clock
        return datetime.datetime.now().hour


def in_window(cfg, hour=None):
    h = local_hour(cfg['timezone']) if hour is None else hour
    a, b = cfg['window']
    if a == b:
        return False   # an empty window: never
    return a <= h < b if a < b else (h >= a or h < b)


def idle_minutes():
    """Minutes since the last keyboard or mouse input (Windows); None elsewhere."""
    if os.name != 'nt':
        return None
    import ctypes

    class LASTINPUTINFO(ctypes.Structure):
        _fields_ = [('cbSize', ctypes.c_uint), ('dwTime', ctypes.c_uint)]
    li = LASTINPUTINFO()
    li.cbSize = ctypes.sizeof(li)
    if not ctypes.windll.user32.GetLastInputInfo(ctypes.byref(li)):
        return None
    return (ctypes.windll.kernel32.GetTickCount() - li.dwTime) / 60000.0


def game_running(cfg):
    if os.name != 'nt':
        return False
    try:
        out = subprocess.run(['tasklist', '/FO', 'CSV', '/NH'], capture_output=True, text=True, timeout=20).stdout
    except (OSError, subprocess.SubprocessError):
        return False
    names = {n.lower() for n in cfg['exe_names']}
    return any(line.split(',')[0].strip('"').lower() in names for line in out.splitlines())


def check_guards(cfg, asked, attach):
    """Returns a reason to refuse, or None."""
    nf = normal_user_folder()
    ur = os.path.normcase(os.path.abspath(cfg['user_root']))
    if nf and (ur == nf or ur.startswith(nf + os.sep)):
        return f'user_root {cfg["user_root"]} is inside the normal BeamNG user folder; use a separate test folder'
    if not asked:
        if not in_window(cfg):
            return f'outside the nightly window {cfg["window"]} ({cfg["timezone"]}) and not asked (--asked)'
        idle = idle_minutes()
        if idle is not None and idle < cfg['idle_min']:
            return f'the PC was used {idle:.0f} min ago (needs {cfg["idle_min"]} min idle at night)'
    if not attach and game_running(cfg):
        return 'BeamNG is already running (maybe Aidan is playing); not touching it'
    return None


# ------------------------------------------------------------------ install
def git(*args):
    try:
        return subprocess.run(['git', '-C', ROOT] + list(args), capture_output=True, text=True, timeout=20).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ''


def code_sha():
    sha = git('rev-parse', '--short=10', 'HEAD') or 'nogit'
    if git('status', '--porcelain', '--', 'mod', 'mod_dev'):
        sha += 'd'   # uncommitted changes under mod/ or mod_dev/ (kept alphanumeric for the harness)
    return sha


def find_mods_dir(cfg):
    if cfg.get('mods_dir'):
        return cfg['mods_dir']
    ur = cfg['user_root']
    cands = [os.path.join(ur, 'mods')]
    if os.path.isdir(ur):
        cands += [os.path.join(ur, d, 'mods') for d in sorted(os.listdir(ur)) if os.path.isdir(os.path.join(ur, d, 'mods'))]
    for c in cands[1:] + cands[:1]:
        if os.path.isdir(c):
            return c
    return os.path.join(ur, 'mods')


def mod_worktree(cfg, ref, log):
    """mod/ of another commit (--mod-from), from a git worktree in the TEST folder (<user_root>/src/<sha>)."""
    sha = git('rev-parse', '--short=10', ref)
    if not sha:
        raise HarnessError(f'--mod-from: no such git ref {ref!r}')
    wt = os.path.join(cfg['user_root'], 'src', sha)
    if not os.path.isdir(os.path.join(wt, 'mod')):
        out = subprocess.run(['git', '-C', ROOT, 'worktree', 'add', '--detach', wt, sha], capture_output=True, text=True)
        if out.returncode != 0:
            raise HarnessError(f'git worktree add {sha} failed: {out.stderr.strip()}')
        log(f'worktree {ref} ({sha}) -> {wt}')
    return os.path.join(wt, 'mod'), sha


def install(cfg, sha, log, mod_src=None, overlay=()):
    """Copies mod/ (or mod_src: another commit's, --mod-from) and mod_dev/ as unpacked mods into the TEST user folder
    (never anywhere else). overlay: files of this working tree (paths under mod/) copied over it afterwards."""
    mods = find_mods_dir(cfg)
    for name, src in (('hwTraffic', mod_src or os.path.join(ROOT, 'mod')), ('hwTrafficDev', os.path.join(ROOT, 'mod_dev'))):
        dst = os.path.join(mods, 'unpacked', name)
        if os.path.isdir(dst):
            shutil.rmtree(dst)
        shutil.copytree(src, dst, ignore=shutil.ignore_patterns('*.pyc', '__pycache__', '.*'))
        log(f'installed {name} -> {dst}' + (f' (from {src})' if name == 'hwTraffic' and mod_src else ''))
    for rel in overlay or ():
        rel = rel.replace('\\', '/')
        inner = rel[4:] if rel.startswith('mod/') else rel
        shutil.copy2(os.path.join(ROOT, 'mod', inner), os.path.join(mods, 'unpacked', 'hwTraffic', inner))
        log(f'overlay mod/{inner} from this working tree')
    # the sha of the installed code, read back by the harness (/hwTraffic_build.txt in the game's file system)
    with open(os.path.join(mods, 'unpacked', 'hwTraffic', 'hwTraffic_build.txt'), 'w') as f:
        f.write(sha)
    # road data from the normal user folder, read only (the zips never ship it)
    la = os.environ.get('LOCALAPPDATA')
    if la:
        src_user = os.path.join(la, 'BeamNG', 'BeamNG.drive', 'current')
        base = os.path.dirname(mods)
        for rel in cfg.get('copy_from_user') or []:
            s, d = os.path.join(src_user, rel), os.path.join(base, rel)
            if os.path.isdir(s) and not os.path.isdir(d):
                shutil.copytree(s, d)
                log(f'copied {rel} from the normal user folder (read only)')
    return mods


def launch_cmd(cfg, earth):
    """(command, environment changes) for the game or BeamNG.Earth; {user_root} is substituted in both."""
    def sub(s):
        return s.replace('{user_root}', cfg['user_root'])
    if earth:
        if not cfg.get('earth_cmd'):
            raise HarnessError('this suite needs BeamNG.Earth: set earth_cmd in local.json (see docs/HARNESS.md)')
        # earth_env: BeamNG.Earth keeps its own settings (app.json: launch mode, cache folder) in %LOCALAPPDATA%;
        # pointing that at the test folder keeps "--launch direct" out of Aidan's own settings
        return [sub(a) for a in cfg['earth_cmd']], {k: sub(v) for k, v in (cfg.get('earth_env') or {}).items()}
    return [cfg['beamng_exe'], '-userpath', cfg['user_root']] + list(cfg.get('extra_args') or []), {}


def launch(cfg, earth, log):
    cmd, env_add = launch_cmd(cfg, earth)
    for v in env_add.values():
        if v.startswith(cfg['user_root']):
            os.makedirs(v, exist_ok=True)
    log('launch: ' + ' '.join(cmd) + (f'  env {env_add}' if env_add else ''))
    env = dict(os.environ, **env_add) if env_add else None
    return subprocess.Popen(cmd, cwd=os.path.dirname(cmd[0]) or None, env=env)


def kill_game(cfg, proc, log):
    if proc and os.name == 'nt' and proc.poll() is None:
        # the whole tree: BeamNG.drive.exe starts Bin64\BeamNG.drive.x64.exe (and its helper processes), the
        # BeamNG.Earth app starts its world server and the game
        subprocess.run(['taskkill', '/F', '/T', '/PID', str(proc.pid)], capture_output=True)
    if proc and proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(20)
        except subprocess.TimeoutExpired:
            proc.kill()
    if os.name == 'nt':   # the launcher may have started the x64 exe as a child
        for n in cfg['exe_names']:
            subprocess.run(['taskkill', '/F', '/IM', n], capture_output=True)
        # wait until every game process is gone, so a run started right after is not refused as "already running"
        t_end = time.time() + 60
        while game_running(cfg) and time.time() < t_end:
            time.sleep(1)
    log('game closed')


# ------------------------------------------------------------------ the run
class Runner:
    def __init__(self, cfg, suite_name, out_dir, log):
        self.cfg, self.suite_name, self.out, self.log = cfg, suite_name, out_dir, log
        self.saved = {}
        self.steps = []
        self.proc = None
        self.mb = None

    def alive(self):
        return self.proc is None or self.proc.poll() is None

    def watch(self, seconds, until=None):
        """Waits up to `seconds`; raises if the game died or stopped beating. until(hb) -> True ends early."""
        t_end = time.time() + seconds
        # a condition is checked 4x a second (the game writes a heartbeat every second, so a 1 s sleep here lost up
        # to a second per wait on top); a plain sleep never runs past its end
        tick = 0.25 if until else 1.0
        while time.time() < t_end:
            if not self.alive():
                raise HarnessError(f'game exited (code {self.proc.returncode})')
            hb = self.mb.heartbeat()
            if hb is None or hb.get('run') != self.mb.run_id or hb['_age_s'] > self.cfg['heartbeat_timeout_s']:
                age = hb and hb['_age_s']
                if age is not None and age > self.cfg['heartbeat_timeout_s']:
                    raise HarnessError(f'heartbeat stopped {age:.0f} s ago (game hung?)')
            elif until and until(hb):
                return hb
            time.sleep(max(0.0, min(tick, t_end - time.time())))
        if until:
            raise HarnessError(f'timed out after {seconds} s')
        return None

    def step(self, i, st):
        rec = {'i': i, 'step': {k: v for k, v in st.items() if k not in ('code', 'poll')}, 't0': time.time()}
        try:
            if 'do' in st:
                args = {k: v for k, v in st.items() if k not in ('do', 'save', 'may_fail', 'timeout', 'args_from')}
                if st.get('args_from'):
                    src = (self.saved.get(st['args_from']) or {}).get('result')
                    if not isinstance(src, dict):
                        raise HarnessError(f'no result saved as {st["args_from"]}')
                    args.update(src)
                r = self.mb.send(st['do'], timeout=st.get('timeout', 30), **args)
                rec['reply'] = r
                self.last_seq = r.get('seq') or getattr(self, 'last_seq', 0)
                if st.get('save'):
                    self.saved[st['save']] = r
                if not r.get('ok') and not st.get('may_fail'):
                    raise HarnessError(f'{st["do"]} failed: {r.get("err") or r.get("result") or r}')
            elif 'wait' in st:
                w = st['wait']
                checks = {
                    'player': lambda hb: hb.get('player') and hb.get('level'),
                    'level': lambda hb: bool(hb.get('level')),
                    'corridor': lambda hb: (hb.get('ready') or {}).get('corridor'),
                    'ready': lambda hb: (hb.get('ready') or {}).get('ready'),
                    # only a heartbeat written after the last command counts: an older one does not show the
                    # probe just started (runs 20261202_171811 / _172041_probes: results read while 'running...')
                    'probe_done': lambda hb: not hb.get('probe'),
                }
                # every wait: only a heartbeat written after the last command counts, so a wait right after a
                # command that changes the state (unloadCorridor, teleport, level load) never passes on the heartbeat
                # from before it (this replaces the fixed 5 s sleep after US_LOAD)
                last = getattr(self, 'last_seq', 0)
                check = checks[w]
                rec['hb'] = self.watch(st.get('timeout', 120),
                                       lambda hb: (hb.get('seq') or 0) >= last and check(hb))
            elif 'poll' in st:
                # {'poll': lua code, 'every': s, 'max_s': s, 'save': name}: runs the chunk every `every` seconds until
                # its result has done == true (fails after max_s); the last reply is saved, with the time it took
                t_end = time.time() + st.get('max_s', 300)
                while True:
                    r = self.mb.send('lua', timeout=st.get('timeout', 30), code=st['poll'])
                    res = r.get('result') if isinstance(r.get('result'), dict) else {}
                    if r.get('ok') and res.get('done'):
                        break
                    if time.time() >= t_end:
                        rec['reply'] = r
                        raise HarnessError(f'poll timed out after {st.get("max_s", 300)} s: {json.dumps(r)[:300]}')
                    self.watch(st.get('every', 5))
                r['waited_s'] = round(time.time() - rec['t0'], 1)
                rec['reply'] = r
                if st.get('save'):
                    self.saved[st['save']] = r
            elif 'sleep' in st:
                self.watch(st['sleep'])
            elif 'mark' in st:
                self.mb.send('mark', name=st['mark'])
        finally:
            rec['dt'] = round(time.time() - rec['t0'], 1)
            self.steps.append(rec)
            self.log(f'  step {i}: {json.dumps(rec["step"])[:100]} ({rec["dt"]} s)'
                     + (f' -> {json.dumps(rec.get("reply"))[:200]}' if rec.get('reply') else ''))


def collect(cfg, mb, out_dir, log_offsets, log):
    """Copies the run's telemetry and the new part of the mod's logs and beamng.log into the run folder."""
    if mb and os.path.isdir(mb.run_dir):
        for f in os.listdir(mb.run_dir):
            shutil.copy2(os.path.join(mb.run_dir, f), os.path.join(out_dir, f))
    base = os.path.dirname(os.path.dirname(os.path.dirname(mb.dir))) if mb else None
    if not base:
        return
    for rel, off in log_offsets.items():
        p = os.path.join(base, rel)
        if os.path.isfile(p):
            with open(p, 'rb') as f:
                f.seek(off if os.path.getsize(p) >= off else 0)
                data = f.read()
            with open(os.path.join(out_dir, os.path.basename(rel)), 'wb') as f:
                f.write(data)


def log_offsets_now(hdir):
    base = os.path.dirname(os.path.dirname(os.path.dirname(hdir)))
    out = {}
    for rel in ('settings/hwTraffic/logs/log.jsonl', 'settings/hwTraffic/logs/events.jsonl', 'beamng.log'):
        p = os.path.join(base, rel)
        out[rel] = os.path.getsize(p) if os.path.isfile(p) else 0
    return out


def run_suite(cfg, suite_name, asked=False, attach=False, keep_game=False, baseline=None, mod_from=None, overlay=(),
              skip_install=False):
    suite = SUITES[suite_name]
    run_id = datetime.datetime.now().strftime('%Y%m%d_%H%M%S') + '_' + suite_name.replace('-', '')
    out_dir = os.path.join(cfg['runs_dir'], run_id)
    os.makedirs(out_dir, exist_ok=True)
    logf = open(os.path.join(out_dir, 'runner.log'), 'w', encoding='utf-8')

    def log(msg):
        line = f'{time.strftime("%H:%M:%S")} {msg}'
        print(line, flush=True)
        logf.write(line + '\n')
        logf.flush()

    meta = {'run': run_id, 'suite': suite_name, 'quick': os.environ.get('HWT_QUICK') == '1', 'sha': code_sha(), 'branch': git('rev-parse', '--abbrev-ref', 'HEAD'),
            'started': datetime.datetime.now().isoformat(timespec='seconds'), 'asked': asked,
            'mod_from': mod_from, 'overlay': list(overlay or [])}
    refuse = check_guards(cfg, asked, attach)
    if refuse:
        log('refused: ' + refuse)
        meta['refused'] = refuse
        report.write(out_dir, meta, None, None, steps=[])
        logf.close()
        return report.REFUSED, out_dir
    r = Runner(cfg, suite_name, out_dir, log)
    crashed = None
    offsets = {}
    try:
        mod_src = None
        if mod_from:
            mod_src, meta['mod_sha'] = mod_worktree(cfg, mod_from, log)
        if not skip_install:
            install(cfg, meta['sha'], log, mod_src=mod_src, overlay=overlay)
        if not attach:
            # a hello.json left by the last game would pass for this one's (the harness rewrites it at load)
            old = find_harness_dir(cfg['user_root'])
            if old:
                os.remove(os.path.join(old, 'hello.json'))
            r.proc = launch(cfg, suite.get('earth'), log)
        hdir = find_harness_dir(cfg['user_root'], timeout=cfg['start_timeout_s'])
        if not hdir:
            raise HarnessError(f'the harness did not start within {cfg["start_timeout_s"]} s (hello.json not found '
                               f'under {cfg["user_root"]}): mod not loaded?')
        offsets = log_offsets_now(hdir)
        r.mb = Mailbox(hdir, run_id)
        hb = r.mb.wait_heartbeat(timeout=60)
        meta.update({'version': hb.get('version'), 'harness_sha': hb.get('sha')})
        if skip_install:      # a batch: the code is what the first suite installed
            meta['sha'] = hb.get('sha') or meta['sha']
        if hb.get('sha') and hb.get('sha') != meta['sha'] and not skip_install:
            raise HarnessError(f'the game runs {hb.get("sha")}, not the installed {meta["sha"]} (stale code)')
        for i, st in enumerate(suite['steps']):
            r.step(i, st)
        log('suite done')
    except Exception as e:  # noqa: BLE001 - every failure ends the run cleanly and is reported
        crashed = f'{type(e).__name__}: {e}'
        log('RUN FAILED: ' + crashed)
        log(traceback.format_exc())
    finally:
        if r.mb:
            try:
                r.mb.send('record', on=False, timeout=5)
            except Exception:  # noqa: BLE001
                pass
            final_hb = r.mb.heartbeat()
            meta['final_heartbeat'] = final_hb
            collect(cfg, r.mb, out_dir, offsets, log)
            r.mb.close()
        if not keep_game and not attach:
            kill_game(cfg, r.proc, log)
        logf.close()
    meta['crashed'] = crashed
    checks = None
    if os.path.isfile(os.path.join(out_dir, 'tele.jsonl')):
        checks = checkers.run_all(os.path.join(out_dir, 'tele.jsonl'))
    base = report.find_baseline(cfg['runs_dir'], suite_name, exclude=run_id) if baseline == 'auto' else \
        (report.read(baseline) if baseline else None)
    code = report.write(out_dir, meta, checks, base, steps=r.steps)
    return code, out_dir


def group_by_game(names):
    """A batch in one launch per game: the suites of the game named first, then the other's, each in the order given
    (a, earth1, b, earth2 ran 4 launches, about 1-1.5 min each; now 2)."""
    first = bool(SUITES[names[0]].get('earth')) if names else False
    return [n for n in names if bool(SUITES[n].get('earth')) == first] + \
        [n for n in names if bool(SUITES[n].get('earth')) != first]


def main(argv=None):
    ap = argparse.ArgumentParser(description='hwTraffic in-game test runner (docs/HARNESS.md)')
    ap.add_argument('--suite', help='a suite, or several separated by commas: one game launch for all of them '
                    '(the game stays open between them). Suites: ' + ', '.join(sorted(SUITES)))
    ap.add_argument('--full', action='store_true', help='full-length drives and perf phases (overnight); the default '
                    'is quick: half length')
    ap.add_argument('--fresh-lod1', action='store_true', help='clear the LOD 1 cache even if the builder code did not '
                    'change')
    ap.add_argument('--keep-order', action='store_true', help='run a batch in the order given (default: suites '
                    'that need the same game run together, so a mixed batch starts each game once)')
    ap.add_argument('--asked', action='store_true', help='Aidan asked for this run now (skips the nightly window)')
    ap.add_argument('--attach', action='store_true', help='use the game the harness already runs (no launch/close)')
    ap.add_argument('--keep-game', action='store_true', help='leave the game running after the suite')
    ap.add_argument('--baseline', default='auto', help="run dir to compare with, 'auto' (last valid run of the suite) "
                    "or 'none'")
    ap.add_argument('--mod-from', metavar='REF', help='install mod/ of this git ref (a worktree in the test folder); '
                    'mod_dev/ (the harness) stays the working tree one')
    ap.add_argument('--overlay', action='append', default=[], metavar='PATH',
                    help='with --mod-from: copy this file of the working tree mod/ over it (repeatable)')
    ap.add_argument('--changed', nargs='?', const='', metavar='SINCE',
                    help='run the suites the changes since SINCE (default: the merge base with origin/main, plus '
                    'uncommitted) need (tools/harness/pick.py)')
    ap.add_argument('--release', action='store_true', help='run every suite (before a version release); with '
                    '--full for full-length drives')
    ap.add_argument('--check', metavar='RUN_DIR', help='only re-check a finished run folder')
    ap.add_argument('--config', help='settings file (default tools/harness/local.json)')
    a = ap.parse_args(argv)
    cfg = load_config(a.config)
    baseline = None if a.baseline == 'none' else a.baseline
    if a.check:
        meta = report.read_meta(a.check)
        checks = checkers.run_all(os.path.join(a.check, 'tele.jsonl'))
        base = report.find_baseline(os.path.dirname(os.path.abspath(a.check)), meta.get('suite'),
                                    exclude=os.path.basename(os.path.abspath(a.check))) if baseline == 'auto' else \
            (report.read(baseline) if baseline else None)
        code = report.write(a.check, meta, checks, base, steps=meta.get('steps'))
        print(open(os.path.join(a.check, 'report.md'), encoding='utf-8').read())
        sys.exit(code)
    if a.changed is not None or a.release:
        from harness import pick
        names = pick.main((['--release'] if a.release else ['--why'] + (['--since', a.changed] if a.changed else [])))
        if not names:
            print('no in-game suite needed for these changes')
            sys.exit(0)
        a.suite = ','.join(names)
    if not a.suite:
        ap.error('--suite, --changed, --release or --check is required')
    names = [n.strip() for n in a.suite.split(',') if n.strip()]
    bad = [n for n in names if n not in SUITES]
    if bad:
        ap.error('unknown suite(s): ' + ', '.join(bad))
    if not a.keep_order:
        names = group_by_game(names)
    worst = 0
    for k, name in enumerate(names):
        last = k == len(names) - 1
        # a batch: the first suite launches the game, the rest attach to it; only the last one closes it. If a suite
        # crashed the game, the next one launches it again.
        same_game = k > 0 and bool(SUITES[name].get('earth')) == bool(SUITES[names[k - 1]].get('earth'))
        if k > 0 and not same_game and not a.attach and game_running(cfg):
            kill_game(cfg, None, print)
        attach = a.attach or (same_game and game_running(cfg))
        code, out = run_suite(cfg, name, asked=a.asked, attach=attach, keep_game=a.keep_game or not last,
                              baseline=baseline, mod_from=a.mod_from, overlay=a.overlay, skip_install=attach and k > 0)
        print(open(os.path.join(out, 'report.md'), encoding='utf-8').read())
        worst = max(worst, code)
    if len(names) > 1 and not a.keep_game and game_running(cfg):
        kill_game(cfg, None, print)
    sys.exit(worst)


if __name__ == '__main__':
    main()
