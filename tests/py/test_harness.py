"""Offline tests of the test harness's host side (tools/harness): the checkers on synthetic telemetry (each must fire on
the bug it targets and stay quiet on a clean run), the baseline diff, the guards, the mailbox, and a whole run of the
runner against a fake game that answers through the mailbox like the in-game harness."""
import json
import math
import os
import shutil
import sys
import tempfile
import threading
import time
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, 'tools'))

from harness import checkers, report, run, suites  # noqa: E402
from harness.mailbox import Mailbox, write_atomic  # noqa: E402


def hb_lines(t0, t1, ready=True, fps=60):
    return [{'k': 'hb', 't': float(t), 'fps': fps, 'ready': {'ready': ready}} for t in range(int(t0), int(t1) + 1)]


def puppet(cid, t0, t1, zfn, hz=10, v=25.0, lane=1):
    out, t = [], t0
    while t <= t1:
        z = zfn(t)
        out.append({'k': 'p', 't': t, 'id': cid, 'cw': 'A', 's': 1000 + v * (t - t0), 'lane': lane, 'v': v,
                    'x': 0, 'y': v * t, 'z': z, 'ray': 10.0, 'tz': z, 'near': True})
        t = round(t + 1.0 / hz, 4)
    return out


def swap(vid, t, car=1, forced=False):
    return {'k': 'e', 't': t, 'kind': 'swap', 'dir': 'in', 'vid': vid, 'car': car, 'forced': forced}


def soft(vid, t0, dur, zfn, yawfn=lambda t: 0.0, vzfn=lambda t: 0.0, body=1, car_body=1, hz=10,
         headfn=lambda t: 0.0, xyfn=lambda t: (0, 0)):
    out, t, prev = [], t0, None
    while t <= t0 + dur:
        y = yawfn(t)
        rate = None if prev is None else (y - prev) * hz
        x, yy = xyfn(t)
        h = headfn(t)
        out.append({'k': 'r', 't': t, 'vid': vid, 'id': 1, 'cw': 'A', 's': 2000 + 25 * (t - t0), 'lane': 1,
                    'x': x, 'y': yy, 'z': zfn(t), 'vz': vzfn(t), 'vx': 25 * math.sin(h), 'vy': 25 * math.cos(h), 'yaw': y, 'yawRate': rate, 'clear': 0.5, 'ray': 10.0,
                    'model': 'fake', 'body': body, 'carBody': car_body, 'near': True})
        prev = y
        t = round(t + 1.0 / hz, 4)
    return out


class Checkers(unittest.TestCase):
    def base(self):
        return hb_lines(0, 60)

    def test_bounce_fires_only_on_the_bouncing_car(self):
        lines = self.base() + puppet(1, 1, 50, lambda t: 10.0) \
            + puppet(2, 1, 50, lambda t: 10.0 + 0.2 * math.sin(2 * math.pi * 1.5 * t)) \
            + puppet(3, 1, 50, lambda t: 10.0 + 0.005 * math.sin(2 * math.pi * 7 * t))   # mm jitter: not a bounce
        m = checkers.run_all(lines)['metrics']['lod1_bounce']
        ids = {e['id'] for e in m['events']}
        self.assertEqual(ids, {2})
        self.assertGreater(m['value'], 0)

    def test_road_grade_is_not_a_bounce(self):
        # a car climbing an 8% grade: z and the ray under it rise together
        lines = self.base() + [dict(l, ray=l['z']) for l in puppet(1, 1, 50, lambda t: 10.0 + 2.0 * t)]
        self.assertEqual(checkers.run_all(lines)['metrics']['lod1_bounce']['count'], 0)

    def test_overpass_ray_is_not_a_bounce(self):
        # a steady car under overpasses: every other ray hits the deck 9.5 m up (gate run 2026-12-02)
        lines = self.base() + [dict(l, ray=(l['z'] + 9.5 if int(l['t'] * 10) % 2 else l['z']))
                               for l in puppet(1, 1, 50, lambda t: 10.0)]
        self.assertEqual(checkers.run_all(lines)['metrics']['lod1_bounce']['count'], 0)

    def test_sky_needs_a_held_offset(self):
        lines = self.base() + puppet(1, 1, 20, lambda t: 11.0) \
            + puppet(2, 1, 20, lambda t: 11.0 if 5 <= t < 5.5 else 10.0)       # a 0.5 s blip
        m = checkers.run_all(lines)['metrics']['lod1_off_road']
        self.assertEqual({e['id'] for e in m['events']}, {1})

    def test_puppet_with_nothing_under_it(self):
        # BeamNG.Earth I-405, 2026-12-02: drawn at z 0 under a 47 m road, the ray under the car hit nothing
        under = puppet(3, 1, 20, lambda t: 0.0)
        for l in under:
            l['ray'] = None
        far = puppet(4, 1, 20, lambda t: 0.0)
        for l in far:
            l['ray'], l['near'] = None, None
        on_road = puppet(5, 1, 20, lambda t: 10.0)
        m = checkers.run_all(self.base() + under + far + on_road)['metrics']['lod1_no_ground']
        self.assertEqual({e['id'] for e in m['events']}, {3}, 'near and nothing under it; far ones are not judged')
        self.assertAlmostEqual(m['value'], 50.0, delta=1.0)

    def test_not_ready_and_rebase_are_masked(self):
        bouncing = lambda t: 10.0 + 0.3 * math.sin(2 * math.pi * 1.5 * t)  # noqa: E731
        lines = hb_lines(0, 60, ready=False) + puppet(1, 1, 50, bouncing)
        self.assertEqual(checkers.run_all(lines)['metrics']['lod1_bounce']['count'], 0, 'not ready: nothing counts')
        lines = self.base() + [{'k': 'm', 't': 20.0, 'name': 'rebase'}] + puppet(1, 18, 29, bouncing)
        self.assertEqual(checkers.run_all(lines)['metrics']['lod1_bounce']['count'], 0, 'rebase window masked')

    def test_drop_in(self):
        lines = self.base() + [swap(7, 10.0), swap(8, 20.0)] \
            + soft(7, 10.0, 2, lambda t: 10.5 + max(0, 0.8 - (t - 10)), vzfn=lambda t: -3.0 if t < 10.5 else 0) \
            + soft(8, 20.0, 2, lambda t: 10.5)
        m = checkers.run_all(lines)['metrics']['swap_drop_in']
        self.assertEqual(m['n'], 2)
        self.assertEqual(m['value'], 50.0)
        self.assertEqual(m['events'][0]['vid'], 7)

    def test_teleport_reading_is_not_a_drop_in(self):
        lines = self.base() + [swap(7, 10.0)] + soft(7, 10.0, 2, lambda t: 10.5, vzfn=lambda t: -18240.0 if t < 10.05 else 0)
        self.assertEqual(checkers.run_all(lines)['metrics']['swap_drop_in']['count'], 0)

    def test_spin(self):
        lines = self.base() + [swap(7, 10.0), swap(8, 20.0)] \
            + soft(7, 10.0, 3, lambda t: 10.5, yawfn=lambda t: (t - 10.0) * math.radians(60)) \
            + soft(8, 20.0, 3, lambda t: 10.5, yawfn=lambda t: math.radians(3) * math.sin(t))
        m = checkers.run_all(lines)['metrics']['swap_spin']
        self.assertEqual([e['vid'] for e in m['events']], [7])

    def test_teleport_frame_is_not_a_spin_or_a_drop_in(self):
        # I-405 busy, 2026-12-02: in the swap frame the engine still reports the parked pool spot (z 619, yaw 0,
        # vz -8651 m/s), the next frame a yaw rate of thousands of deg/s; the car itself drives on at yaw 3.13
        def z(t):
            return 619.0 if t < 10.05 else 10.5

        def yaw(t):
            return 0.0 if t < 10.05 else 3.13
        lines = self.base() + [swap(7, 10.0)] + soft(7, 10.0, 3, z, yawfn=yaw, headfn=lambda t: 3.13,
                                                     vzfn=lambda t: -8651.0 if t < 10.05 else 0.0)
        m = checkers.run_all(lines)['metrics']
        self.assertEqual(m['swap_spin']['count'], 0)
        self.assertEqual(m['swap_drop_in']['count'], 0)
        self.assertEqual(m['swap_spin']['n'], 1)

    def test_steering_round_the_player_is_not_a_spin(self):
        # contrarian pass 2026-12-02: cars swapped in behind the parked player steer 20 deg to pass it; body and
        # velocity turn together, so it is not a spin (the old heading-change rule flagged 10-54 % of swaps)
        def turn(t):
            return math.radians(20) * min(1.0, max(0.0, t - 10.5))
        lines = self.base() + [swap(7, 10.0)] + soft(7, 10.0, 3, lambda t: 10.5, yawfn=turn, headfn=turn)
        m = checkers.run_all(lines)['metrics']['swap_spin']
        self.assertEqual((m['n'], m['count']), (1, 0))

    def test_car_driving_off_the_road_is_a_spin(self):
        # West Coast USA 141047 t 77.4: the car turned 96 deg off the road, body and velocity together
        def turn(t):
            return math.radians(90) * min(1.0, max(0.0, t - 10.5))
        lines = self.base() + [swap(7, 10.0)] + soft(7, 10.0, 3, lambda t: 10.5, yawfn=turn, headfn=turn)
        self.assertEqual(checkers.run_all(lines)['metrics']['swap_spin']['count'], 1)

    def test_pool_spot_sample_is_not_a_spin_or_a_drop_in(self):
        # the first sample is the parked pool spot 2 km off, with a calm vz and yaw rate (passes _physical)
        def xy(t):
            return (1553.0, 1900.0) if t < 10.05 else (0.0, 25 * (t - 10))

        def yaw(t):
            return 0.77 if t < 10.05 else 0.0
        lines = self.base() + [swap(7, 10.0)] + soft(7, 10.0, 3, lambda t: 709.0 if t < 10.05 else 10.5,
                                                     yawfn=yaw, xyfn=xy)
        for ln in lines:
            if ln.get('k') == 'r':
                ln['yawRate'] = 0.0
        m = checkers.run_all(lines)['metrics']
        self.assertEqual(m['swap_spin']['count'], 0)
        self.assertEqual(m['swap_drop_in']['count'], 0)

    def test_mod_swap_yaw_guard_is_counted(self):
        lines = self.base() + [swap(7, 10.0), {'k': 'e', 'kind': 'swapYaw', 't': 11.0, 'vid': 7, 'deg': 26}]             + soft(7, 10.0, 3, lambda t: 10.5)
        self.assertIn('fired on 1 of 1', checkers.run_all(lines)['metrics']['swap_spin']['note'])

    def test_mismatch_reads_the_vehicle_body_and_skips_forced(self):
        lines = self.base() + [swap(7, 10.0), swap(8, 20.0, forced=True), swap(9, 30.0)] \
            + soft(7, 10.0, 1, lambda t: 10.5, body=5, car_body=1) \
            + soft(8, 20.0, 1, lambda t: 10.5, body=5, car_body=1) \
            + soft(9, 30.0, 1, lambda t: 10.5)
        m = checkers.run_all(lines)['metrics']['swap_mismatch']
        self.assertEqual(m['count'], 1)
        self.assertEqual(m['pairs'], {'1->5': 1})

    def test_mismatch_reads_the_swap_looks_and_allows_near_pairs(self):
        def sw(vid, t, a, b, forced=False):
            return dict(swap(vid, t, forced=forced), **{'from': a, 'to': b})
        lines = self.base() + [sw(7, 10.0, 'suv', 'van_mini'), sw(8, 12.0, 'suv_cross', 'sedan_wagon'),
                               sw(9, 14.0, 'sedan', 'sedan_full'), sw(10, 16.0, 'sedan', 'pickup'),
                               sw(11, 18.0, 'sedan', 'truck', forced=True)]
        m = checkers.run_all(lines)['metrics']['swap_mismatch']
        self.assertEqual((m['n'], m['count'], m['pairs']), (5, 1, {'sedan->pickup': 1}))

    def test_weave(self):
        lane = lambda t: 1 if t < 10 or t >= 14 else 2   # noqa: E731
        lines = self.base()
        for l in puppet(1, 1, 30, lambda t: 10.0):
            l['lane'] = lane(l['t'])
            lines.append(l)
        for l in puppet(2, 1, 30, lambda t: 10.0):
            l['lane'] = 1 if l['t'] < 10 else 2          # one lane change: fine
            lines.append(l)
        m = checkers.run_all(lines)['metrics']['weave']
        self.assertEqual({e['id'] for e in m['events']}, {1})

    def test_parked_cars_moving(self):
        lines = self.base() + [{'k': 'pk', 't': 5.0, 'vid': 3, 'state': 'parked', 'speed': 8.0},
                               {'k': 'pk', 't': 6.0, 'vid': 3, 'state': 'parked', 'speed': 9.0},
                               {'k': 'pk', 't': 6.0, 'vid': 4, 'state': 'parked', 'speed': 0.0},
                               # placing a pool car: one non-physical reading, then still
                               {'k': 'pk', 't': 5.0, 'vid': 5, 'state': 'parked', 'speed': 102200.0},
                               {'k': 'pk', 't': 6.0, 'vid': 5, 'state': 'parked', 'speed': 0.0},
                               # switched off: the last velocity stays, the car does not move (i405-reload 2026-12-03)
                               {'k': 'pk', 't': 5.0, 'vid': 6, 'state': 'parked', 'speed': 21.4, 'x': 10, 'y': 5},
                               {'k': 'pk', 't': 6.0, 'vid': 6, 'state': 'parked', 'speed': 21.4, 'x': 10, 'y': 5},
                               # moving: counted
                               {'k': 'pk', 't': 5.0, 'vid': 7, 'state': 'parked', 'speed': 9.0, 'x': 10, 'y': 5},
                               {'k': 'pk', 't': 6.0, 'vid': 7, 'state': 'parked', 'speed': 9.0, 'x': 19, 'y': 5}]
        self.assertEqual(checkers.run_all(lines)['metrics']['parked_cars_moving']['value'], 2)

    def test_validity(self):
        v = checkers.run_all(hb_lines(0, 100, fps=15))['validity']
        self.assertFalse(v['valid'])
        self.assertIn('fps', v['reasons'][0])
        self.assertTrue(checkers.run_all(hb_lines(0, 100))['validity']['valid'])

    def test_diff(self):
        a = {'metrics': {'lod1_bounce': {'value': 2.0, 'better': 'lower'}, 'ours_ms_p95': {'value': 0.9}}}
        b = {'metrics': {'lod1_bounce': {'value': 0.1}, 'ours_ms_p95': {'value': 0.85}}}
        d = checkers.diff(a, b)
        self.assertEqual(d['lod1_bounce']['status'], 'regressed')
        self.assertEqual(d['ours_ms_p95']['status'], 'same')
        self.assertEqual(checkers.diff(a, None)['lod1_bounce']['status'], 'new')


class Guards(unittest.TestCase):
    def test_window(self):
        cfg = dict(run.DEFAULTS)
        self.assertTrue(run.in_window(cfg, 3))
        self.assertTrue(run.in_window(cfg, 6))
        self.assertFalse(run.in_window(cfg, 7))
        self.assertFalse(run.in_window(cfg, 12))
        cfg['window'] = [23, 2]
        self.assertTrue(run.in_window(cfg, 1))
        self.assertFalse(run.in_window(cfg, 3))

    def test_refuses_the_normal_user_folder(self):
        old = os.environ.get('LOCALAPPDATA')
        try:
            os.environ['LOCALAPPDATA'] = '/home/u/AppData/Local'
            cfg = dict(run.DEFAULTS, user_root='/home/u/AppData/Local/BeamNG/BeamNG.drive')
            self.assertIn('normal BeamNG user folder', run.check_guards(cfg, asked=True, attach=False))
            cfg['user_root'] = '/home/u/BeamNGTest'
            # attach: skip the "game already running" check, so the test also passes while the game is open
            self.assertIsNone(run.check_guards(cfg, asked=True, attach=True))
        finally:
            if old is None:
                os.environ.pop('LOCALAPPDATA', None)
            else:
                os.environ['LOCALAPPDATA'] = old

    def test_launch_commands(self):
        cfg = dict(run.DEFAULTS, user_root=r'C:\T')
        cmd, env = run.launch_cmd(cfg, earth=False)
        self.assertEqual(cmd[1:3], ['-userpath', r'C:\T'])
        self.assertEqual(env, {})
        with self.assertRaises(run.HarnessError):
            run.launch_cmd(cfg, earth=True)
        cfg.update(earth_cmd=['earth.exe', '--no-beammp', '--user-dir', r'{user_root}\current'],
                   earth_env={'LOCALAPPDATA': r'{user_root}\appdata'})
        cmd, env = run.launch_cmd(cfg, earth=True)
        self.assertEqual(cmd, ['earth.exe', '--no-beammp', '--user-dir', r'C:\T\current'])
        self.assertEqual(env, {'LOCALAPPDATA': r'C:\T\appdata'})


class FakeGame(threading.Thread):
    """Answers the mailbox like hwTrafficDev_harness and writes a little telemetry while recording."""

    def __init__(self, user_root):
        super().__init__(daemon=True)
        self.hd = os.path.join(user_root, 'current', 'settings', 'hwTraffic', 'harness')
        os.makedirs(os.path.join(self.hd, 'inbox'), exist_ok=True)
        os.makedirs(os.path.join(self.hd, 'outbox'), exist_ok=True)
        write_atomic(os.path.join(self.hd, 'hello.json'), '{}')
        self.stop = False
        self.seen = []
        self.build = os.path.join(user_root, 'current', 'mods', 'unpacked', 'hwTraffic', 'hwTraffic_build.txt')

    @staticmethod
    def read(p):
        if not os.path.isfile(p):
            return None
        with open(p) as f:
            return f.read().strip()

    def run(self):
        key, seq, rec, t = None, 1, None, 0.0
        while not self.stop:
            kp = os.path.join(self.hd, 'key.txt')
            k = self.read(kp)
            if k != key:
                key, seq = k, 1
            if key:
                sha = self.read(self.build)
                t += 0.5
                hb = {'run': key, 'seq': seq - 1, 'sha': sha, 'version': 'test', 'level': 'wcusa', 'player': True, 'fps': 60,
                      'ready': {'ready': True}, 'cars': {'pool': 3}}
                write_atomic(os.path.join(self.hd, 'heartbeat.json'), json.dumps(hb))
                p = os.path.join(self.hd, 'inbox', f'{seq}.json')
                if os.path.isfile(p):
                    with open(p) as f:
                        a = json.load(f)
                    os.remove(p)
                    self.seen.append(a['cmd'])
                    reply = {'ok': a.get('key') == key, 'seq': seq}
                    if a['cmd'] == 'lua':
                        reply['result'] = {'x': 1, 'y': 2, 'z': 3, 'dx': 0, 'dy': 1}
                    if a['cmd'] == 'record':
                        rd = os.path.join(self.hd, 'runs', key)
                        os.makedirs(rd, exist_ok=True)
                        rec = open(os.path.join(rd, 'tele.jsonl'), 'a') if a.get('on') else (rec and rec.close())
                    write_atomic(os.path.join(self.hd, 'outbox', f'{seq}.json'), json.dumps(reply))
                    seq += 1
                if rec:
                    rec.write(json.dumps({'k': 'hb', 't': t, 'fps': 60, 'ready': {'ready': True}}) + '\n')
                    rec.flush()
            time.sleep(0.05)


class RunnerEndToEnd(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.user = os.path.join(self.tmp, 'BeamNGTest')
        os.makedirs(os.path.join(self.user, 'current', 'mods'))
        self.cfg = dict(run.DEFAULTS, user_root=self.user, runs_dir=os.path.join(self.tmp, 'runs'),
                        start_timeout_s=10, copy_from_user=[])
        suites.SUITES['_test'] = {'steps': suites.COMMON_SETUP + [
            {'do': 'lua', 'code': 'return 1', 'save': 'pose'},
            {'do': 'teleport', 'args_from': 'pose'},
            {'wait': 'ready', 'timeout': 10},
            {'do': 'record', 'on': True},
            {'mark': 'x'},
            {'sleep': 5},
            {'do': 'record', 'on': False},
        ]}

    def tearDown(self):
        suites.SUITES.pop('_test', None)
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_whole_run_against_a_fake_game(self):
        game = FakeGame(self.user)
        game.start()
        try:
            code, out = run.run_suite(self.cfg, '_test', asked=True, attach=True, baseline=None)
        finally:
            game.stop = True
            game.join(2)
        with open(os.path.join(out, 'report.json')) as f:
            rep = json.load(f)
        self.assertIsNone(rep['meta']['crashed'], rep['meta'].get('crashed'))
        self.assertIn('teleport', game.seen)
        self.assertTrue(os.path.isfile(os.path.join(self.user, 'current', 'mods', 'unpacked', 'hwTrafficDev',
                                                    'lua', 'ge', 'extensions', 'hwTrafficDev', 'harness.lua')))
        self.assertFalse(os.path.isfile(os.path.join(game.hd, 'key.txt')), 'key removed after the run')
        self.assertTrue(os.path.isfile(os.path.join(out, 'tele.jsonl')))
        self.assertIn(rep['verdict'], ('PASS', 'INVALID'))   # the fake writes ~20 heartbeats a second
        self.assertTrue(os.path.isfile(os.path.join(out, 'report.md')))
        # a second run finds the first as its baseline when it passed
        if rep['verdict'] == 'PASS':
            self.assertIsNotNone(report.find_baseline(self.cfg['runs_dir'], '_test'))

    def test_refused_outside_the_window(self):
        cfg = dict(self.cfg, window=[0, 0])
        code, out = run.run_suite(cfg, '_test', asked=False, attach=True)
        self.assertEqual(code, report.REFUSED)


class MailboxBasics(unittest.TestCase):
    def test_new_run_clears_old_files(self):
        d = tempfile.mkdtemp()
        try:
            os.makedirs(os.path.join(d, 'outbox'))
            with open(os.path.join(d, 'outbox', '1.json'), 'w') as f:
                f.write('{}')
            mb = Mailbox(d, 'r1')
            self.assertEqual(os.listdir(os.path.join(d, 'outbox')), [])
            with open(os.path.join(d, 'key.txt')) as f:
                self.assertEqual(f.read(), 'r1')
            mb.close()
            self.assertFalse(os.path.isfile(os.path.join(d, 'key.txt')))
        finally:
            shutil.rmtree(d, ignore_errors=True)


if __name__ == '__main__':
    unittest.main()
