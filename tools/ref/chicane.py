"""Braking zones of the app's line: how much of the tyre's lateral grip the car is still using while the model
assumes full braking (the model has no friction circle: braking and turning each get 100%)."""
import os, sys
import numpy as np
import refline as R, fastopt as F, bestlaps as BL
car_id, tkey = sys.argv[1], sys.argv[2]
car = R.Car(car_id)
track = R.Track(BL.track_dir(tkey), car)
txt = open(os.path.join(BL.APPDIR, f'line_{car_id}__{tkey}.txt')).read().split('\n')
n = np.array([float(x) for x in txt[1].split(',') if x.strip()])
if len(n) != track.N:
    n = np.interp(np.linspace(0, len(n), track.N, endpoint=False), np.arange(len(n)), n)
sim = F.Sim(track, car)
d, k, v = sim.profile(n)
N = len(v); cum = np.cumsum(d) - d
lat = car.look(car.lat, v); brk = car.look(car.brk, v)
use = k * v * v / lat                       # share of lateral grip used at each point
braking = v > np.roll(v, -1) + 1e-6         # speed falls to the next point: braking zone
i, zones = 0, []
while i < N:
    if braking[i]:
        j = i
        while j < N and braking[j]: j += 1
        zones.append((i, j)); i = j
    else:
        i += 1
print(f'{car_id} on {tkey}: first braking zones of the line (model: braking at full {brk.max()/9.81:.2f} g with no grip used to turn)')
for a, b in zones[:8]:
    seg = slice(a, b)
    worst = a + int(np.argmax(use[seg]))
    print(f'  at {cum[a]:5.0f} m, {cum[b-1]-cum[a]:4.0f} m long, {v[a]*3.6:4.0f} -> {v[b-1]*3.6:4.0f} km/h: '
          f'up to {100*use[worst]:3.0f}% of lateral grip used while braking (at {cum[worst]:5.0f} m, {v[worst]*3.6:.0f} km/h); '
          f'a friction circle leaves {100*np.sqrt(max(0, 1-min(1, use[worst])**2)):3.0f}% of the braking there')

# The same line with a friction circle (braking only gets the grip that turning leaves free)
sim_gg = F.Sim(track, car, gg=True)
_, _, vg = sim_gg.profile(n)
print(f'\nlap: model {sim.lap(n):.2f} s, with friction circle {sim_gg.lap(n):.2f} s')
print('  metres | speed the line asks (km/h) | with friction circle | lateral grip in use | curve direction')
for s_m in range(200, 560, 20):
    i = int(np.searchsorted(cum, s_m))
    side = 'left ' if k[i] > 0.004 else ('right' if k[i] > 0.004 else '')
    print(f'  {s_m:5d}  | {v[i]*3.6:6.0f}                     | {vg[i]*3.6:6.0f}               | {100*use[i]:4.0f}%')
