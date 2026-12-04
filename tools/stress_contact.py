"""Adversarial contact stress on the fake engine (Aidan, 2026-12-04: the player must NEVER touch a model car).

    python tools/stress_contact.py              # every scenario, 3 seeds each, in parallel
    python tools/stress_contact.py --quick      # the first 12 scenarios, 1 seed
    python tools/stress_contact.py weave swerve # scenarios whose name contains a word
    python tools/stress_contact.py --seeds 5    # more seeds

Each scenario runs the whole mod for 20 s warm-up + 40-60 s on its own Lua state (tests/lua/stress/contact_sim.lua).
FAIL = any frame where a drawn model car's box (from the engine's TSStatic: position, rotation, object box, scale)
overlaps the player's box with no soft body covering it. Exit 1 on any FAIL, Lua error or physics cap overrun.
"""
import concurrent.futures
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from run_tests import runtime  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def run_one(name, seed, twin=False):
    lua = runtime()
    stress = os.path.join(ROOT, 'tests', 'lua', 'stress').replace('\\', '/')
    lua.execute(f"package.path = '{stress}/?.lua;' .. package.path")
    fn = lua.eval('''function(name, seed, twin)
      local Sc = require('contact_scenarios')
      local P = {}
      for k, v in pairs(Sc[name]) do P[k] = v end
      P.name, P.seed, P.twin = name, seed, twin
      local ok, r = xpcall(function() return require('contact_sim').run(P) end, debug.traceback)
      if not ok then return { err = tostring(r) } end
      local ev = {}
      for i, e in ipairs(r.events) do ev[i] = e end
      r.ev = table.concat(ev, '\\n')
      return r
    end''')
    t0 = time.time()
    r = fn(name, seed, twin)
    out = {k: r[k] for k in r.keys() if k != 'events'}
    out['secs'] = time.time() - t0
    out['name'], out['seed'], out['twin'] = name, seed, twin
    return out


def order():
    lua = runtime()
    stress = os.path.join(ROOT, 'tests', 'lua', 'stress').replace('\\', '/')
    lua.execute(f"package.path = '{stress}/?.lua;' .. package.path")
    Sc = lua.eval("require('contact_scenarios')")
    return ([Sc.ORDER[i + 1] for i in range(len(Sc.ORDER))], Sc.QUICK,
            [Sc.CONTROLS[i + 1] for i in range(len(Sc.CONTROLS))])


def main():
    words = [a for a in sys.argv[1:] if not a.startswith('--') and not a.isdigit()]
    quick = '--quick' in sys.argv
    seeds = 1 if quick else 3
    if '--seeds' in sys.argv:
        seeds = int(sys.argv[sys.argv.index('--seeds') + 1])
    names, nq, controls = order()
    if quick:
        names = names[:nq]
    # the controls run first and must FAIL (no physics cars: the oracle has to see the player inside model cars)
    names = controls + names
    if words:
        names = [n for n in names if any(w in n for w in words)]
    jobs = [(n, 7 + 1000 * k) for n in names for k in range(seeds)]
    t0 = time.time()
    bad = 0
    with concurrent.futures.ProcessPoolExecutor(max_workers=os.cpu_count() or 4) as ex:
        futs = [ex.submit(run_one, n, s) for n, s in jobs]
        # every scenario's no-protection twin (no soft bodies, no give-way): it must FAIL, or the scenario never put
        # him into a model car and its pass says nothing
        twins = {n: ex.submit(run_one, n, 7, True) for n in names if '--twins' in sys.argv and not n.startswith('control_')}
        for f in futs:
            r = f.result()
            if r.get('err'):
                bad += 1
                print(f"ERROR {r['name']} seed {r['seed']}: {r['err'][:1500]}")
                continue
            fail = r['failFrames'] > 0 or r.get('luaErrors') or r['capOver'] > 0
            if r['name'].startswith('control_'):
                fail = r['failFrames'] == 0     # a control that sees nothing means a blind oracle
                print(f"{'BLIND ORACLE' if fail else 'control ok (oracle sees model cars)'}: {r['name']} "
                      f"fail frames {r['failFrames']} cars {r['failCars']} | {r['diag']}")
                bad += 1 if fail else 0
                continue
            bad += 1 if fail else 0
            print(f"{'FAIL' if fail else 'ok  '} {r['name']:<22} seed {r['seed']:<5} frames {r['frames']:>5}  "
                  f"fail {r['failFrames']:>4} fr / {r['failCars']:>2} cars (deepest {r['worst']:.2f} m)  "
                  f"covered {r['coveredFrames']:>4}  vanish {r['vanishNear']:>2}  spawnInto {r['spawnInto']:>2}  "
                  f"maxDriving {r['maxActive']:>2} capOver {r['capOver']}  {r['secs']:.0f}s")
            print(f"       {r['stats']} | {r['real']} | {r['diag']}" + (f" | LUA ERRORS {r['luaErrors']}" if r.get('luaErrors') else ''))
            if r['vanishNear'] or r['spawnInto'] or r['doubled']:
                print(f"       WARN vanish {r['vanishNear']} spawnInto {r['spawnInto']} doubled {r['doubled']}")
            if r['failFrames'] > 0 and r['ev']:
                for line in r['ev'].split('\n'):
                    print('       ' + line)
                if '--hist' in sys.argv and r.get('hist'):
                    print(r['hist'])
    for n, f in twins.items():
        r = f.result()
        ok = not r.get('err') and r['failFrames'] > 0
        print(f"twin {'valid ' if ok else 'BLIND '} {n:<28} unprotected fail frames {r.get('failFrames')} cars {r.get('failCars')}")
        bad += 0 if ok else 1
    print(f"\n{len(jobs) - bad}/{len(jobs)} clean in {time.time() - t0:.0f} s")
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()
