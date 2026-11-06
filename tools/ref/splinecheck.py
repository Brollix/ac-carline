"""lineopt.lua (the app's) vs a saved copy: lap time (with the friction circle), roughness and time, on several tracks.
Usage: splinecheck.py <other lineopt.lua> [car]"""
import sys, time
import numpy as np
from lupa import LuaRuntime
import refline as R, fastopt as F

def run(path, track, car):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lo = lua.eval(f"dofile('{path.replace(chr(92), '/')}')")
    inp = track.lua_input(lua, car)
    ns, _, _ = lo.run(inp, 'smooth', None, None)
    t0 = time.time()
    nr, _, lap, ncp = lo.run(inp, 'refine', ns, None)
    secs = time.time() - t0
    n = np.array([nr[i] for i in range(1, track.N + 1)])
    d2 = np.abs(np.diff(np.r_[n, n[:2]], 2))
    return lap, d2.max(), np.percentile(d2, 99), secs

other = sys.argv[1]
car_id = sys.argv[2] if len(sys.argv) > 2 else 'bmw_z4_gt3'
car = R.Car(car_id)
print(f'{car_id}: lap s | max kink m | 99th pct kink m | seconds    (kink = change of slope between points 2 m apart)')
for tr in ('ks_laguna_seca', 'fn_imola', 'miami_f1/layout_f1_2025', 'fn_hungaroring'):
    track = R.Track(tr, car)
    a = run(other, track, car)
    b = run(R.APP + '/lineopt.lua', track, car)
    print(f'  {tr:24s} other {a[0]:8.3f} {a[1]:5.2f} {a[2]:5.3f} {a[3]:5.1f}s | app {b[0]:8.3f} {b[1]:5.2f} {b[2]:5.3f} {b[3]:5.1f}s | lap {b[0]-a[0]:+.3f}')
