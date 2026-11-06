"""How much lap time does the app's line leave? The app's optimizer as it runs in the game, against a reference made
with far more effort: the same optimizer with 3x finer control points, more and smaller steps and more sweeps, then
polished by L-BFGS on the compiled simulator (fastopt). Same lap model everywhere (friction circle, vertical shape,
banking); the reference is never worse than its start.
Usage: reference.py [car] [track,track,...]
"""
import sys
import time

import numpy as np
from lupa import LuaRuntime

import fastopt as F
import refline as R


def lineopt(track, car, heavy):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lo = lua.eval(f"dofile('{(R.APP + '/lineopt.lua').replace(chr(92), '/')}')")
    if heavy:
        lo.TOL, lo.LMIN, lo.SWEEPS = 0.015, 3, 4
        lo.STEPS = lua.table_from([1.6, 0.8, 0.4, 0.2, 0.1, 0.05])
    inp = track.lua_input(lua, car)
    t0 = time.time()
    ns, _, _ = lo.run(inp, 'smooth', None, None)
    nr, _, lap, ncp = lo.run(inp, 'refine', ns, None)
    return np.array([nr[i] for i in range(1, track.N + 1)]), lap, time.time() - t0, ncp


def main():
    car_id = sys.argv[1] if len(sys.argv) > 1 else 'ks_bmw_m4_gt3_2022'
    tracks = sys.argv[2].split(',') if len(sys.argv) > 2 else ['spa/layout_f1_2025', 'ks_laguna_seca', 'fn_imola',
                                                                'miami_f1/layout_f1_2025']
    car = R.Car(car_id)
    print(f'{car_id}: app line vs reference (no safety margin)')
    for tr in tracks:
        track = R.Track(tr, car)
        sim = F.Sim(track, car, gg=True)
        n_app, lap_app, s_app, cp_app = lineopt(track, car, False)
        n_h, lap_h, s_h, cp_h = lineopt(track, car, True)
        pol = F.optimize(sim, n_h, spacings=(8, 4), maxiter=150)
        ref = min(lap_h, pol['lap'])
        print(f'  {tr:24s} app {R.fmt(lap_app)} ({s_app:4.1f} s, {cp_app} control points) | heavy {R.fmt(lap_h)} ({s_h:5.1f} s, {cp_h}) '
              f'| + polish {R.fmt(pol["lap"])} ({pol["seconds"]:4.0f} s) | app leaves {lap_app - ref:.3f} s ({100 * (lap_app - ref) / lap_app:.2f}%)',
              flush=True)


if __name__ == '__main__':
    main()
