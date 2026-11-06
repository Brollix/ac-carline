"""Edges limited to change by `slope` metres per metre (only narrowing): lap time and zig-zag before/after."""
import numpy as np
from lupa import LuaRuntime
import refline as R
from zigzag import wobble

def limit(lo, hi, slope, step):
    lo, hi, s = lo.copy(), hi.copy(), slope * step
    N = len(lo)
    for _ in range(2):
        for i in range(N):
            hi[i] = min(hi[i], hi[i - 1] + s); lo[i] = max(lo[i], lo[i - 1] - s)
        for i in range(N - 1, -1, -1):
            j = (i + 1) % N
            hi[i] = min(hi[i], hi[j] + s); lo[i] = max(lo[i], lo[j] - s)
    bad = lo > hi
    m = (lo + hi) / 2
    lo[bad], hi[bad] = m[bad], m[bad]
    return lo, hi

def tuned(track, car):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lo = lua.eval(f"dofile('{(R.APP + '/lineopt.lua').replace(chr(92), '/')}')")
    inp = track.lua_input(lua, car)
    ns, _, _ = lo.run(inp, 'smooth', None, None)
    nr, _, lap, _ = lo.run(inp, 'refine', ns, None)
    n = np.array([nr[i] for i in range(1, track.N + 1)])
    w = wobble(track.px + track.sx * n, track.pz + track.sz * n)
    zz = np.minimum(np.abs(w), np.abs(np.roll(w, -1))) * (np.sign(w) != np.sign(np.roll(w, -1)))
    return lap, zz.max() * 100

for car_id, tr in (('f1_2025_rb21b', 'spa/layout_f1_2025'), ('bmw_z4_gt3', 'ks_laguna_seca'), ('fsr_audi_lms_evo_2_gt3', 'miami_f1/layout_f1_2025')):
    car = R.Car(car_id); track = R.Track(tr, car)
    base = tuned(track, car)
    row = f'{tr:24s} edges as they are: {base[0]:8.3f} s, worst zig-zag {base[1]:4.1f} cm'
    for slope in (0.1, 0.2):
        lo0, hi0 = track.lo, track.hi
        track.lo, track.hi = limit(lo0, hi0, slope, track.step)
        r = tuned(track, car)
        track.lo, track.hi = lo0, hi0
        row += f' | slope {slope}: {r[0] - base[0]:+.3f} s, {r[1]:4.1f} cm'
    print(row, flush=True)
