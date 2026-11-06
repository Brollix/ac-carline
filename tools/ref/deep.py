"""Full 67 Hz look at a replay: g-forces (lateral, longitudinal, vertical) from the trajectory, how much of the car's
grip is used in each corner, the incidents with their context, and where time goes against the app's line.
Usage: deep.py <replay> <car> <track key as in the app's files>
"""
import os
import sys

import numpy as np
from scipy.signal import savgol_filter
from scipy.spatial import cKDTree

import bestlaps as BL
import fastopt as F
import refline as R
from replay import read_replay

G = 9.81


def main():
    path, car_id, tkey = sys.argv[1], sys.argv[2], sys.argv[3]
    _, dt, pos, gas, brake = read_replay(path)
    car = R.Car(car_id)
    track = R.Track(BL.track_dir(tkey), car)
    N, step = track.N, track.step

    # derivatives of the trajectory, smoothed over ~0.15 s (10 frames) so double differentiation stays usable
    win = 11
    x, y, z = (savgol_filter(pos[:, i], win, 3) for i in range(3))
    vx, vy, vz = (savgol_filter(pos[:, i], win, 3, deriv=1, delta=dt) for i in range(3))
    ax, ay, az = (savgol_filter(pos[:, i], win, 3, deriv=2, delta=dt) for i in range(3))
    sp = np.hypot(vx, vz)
    spd = np.sqrt(vx ** 2 + vy ** 2 + vz ** 2)
    ux, uz = vx / np.maximum(sp, 0.1), vz / np.maximum(sp, 0.1)
    a_lon = (ax * vx + ay * vy + az * vz) / np.maximum(spd, 0.1)
    a_lat = ux * az - uz * ax                                   # signed, horizontal
    a_ver = ay + G                                              # vertical: 1 g on the flat, more in a compression
    # resets / teleports (the car put back on track or in the pits): a jump no car can make in one frame
    jump = np.r_[False, np.hypot(np.diff(pos[:, 0]), np.diff(pos[:, 2])) > 5.0]
    bad = np.convolve(jump.astype(float), np.ones(2 * win + 1), mode='same') > 0
    moving = (sp > 8) & ~bad
    print(f'resets / teleports skipped: {int(jump.sum())}')

    idx = cKDTree(np.c_[track.px, track.pz]).query(np.c_[x, z])[1]
    cum = np.arange(N) * step
    print(f'{car_id}: {len(pos) * dt / 60:.1f} min of replay at {1 / dt:.1f} Hz')

    # ---- incidents: more lateral g than the tyres can give (a hit), or the car going sideways (a spin)
    cap = car.look(car.lat, sp) / 0.92                           # tyre peak at that speed (model without its 0.92)
    head = np.arctan2(np.gradient(z), np.gradient(x))
    yaw = np.unwrap(np.arctan2(uz, ux))
    hit = moving & (np.abs(a_lat) > 1.35 * cap) & (sp < 100)
    ev, last = [], -999
    for h in np.where(hit)[0]:
        if h - last > 120:
            ev.append(h)
        last = h
    print(f'\nincidents ({len(ev)}):')
    for e in ev:
        a, b = max(0, e - 60), min(len(sp) - 1, e + 60)
        print(f'  {cum[idx[e]]:6.0f} m  {sp[a] * 3.6:4.0f} -> {sp[b] * 3.6:4.0f} km/h in 2 s, peak {abs(a_lat[e]) / G:4.1f} g lateral '
              f'(tyres {cap[e] / G:3.1f} g), throttle {gas[e] * 100:3.0f}% brake {brake[e] * 100:3.0f}% just before: '
              f'throttle {gas[max(0, e - 30)] * 100:3.0f}% brake {brake[max(0, e - 30)] * 100:3.0f}%')

    # ---- per track section of 2 m: what the car did, at its best pass through that section
    best_v = np.zeros(N)
    best_t = np.full(N, np.nan)
    vlat, vver, vlon, usage = (np.zeros(N) for _ in range(4))
    for i in np.where(moving)[0]:
        j = idx[i]
        if sp[i] > best_v[j]:
            best_v[j] = sp[i]
            vlat[j], vlon[j], vver[j] = a_lat[i], a_lon[i], a_ver[i]
            lat_cap, lon_cap = car.look(car.lat, sp[i]), car.look(car.brk if a_lon[i] < 0 else car.acc, sp[i])
            usage[j] = np.hypot(a_lat[i] / max(lat_cap, 1e-3), a_lon[i] / max(lon_cap, 1e-3))
    seen = best_v > 0

    # the app's line (new model) and its speed at each point
    txt = open(os.path.join(BL.APPDIR, f'line_{car_id}__{tkey}.txt')).read().split('\n')
    n = np.array([float(v) for v in txt[1].split(',') if v.strip()])
    n = np.interp(np.linspace(0, len(n), N, endpoint=False), np.arange(len(n)), n)
    safe = R.Car(car_id)
    safe.lat, safe.brk = safe.lat * 0.95, safe.brk * 0.95
    _, kline, vline = F.Sim(track, safe, gg=True).profile(n)

    # ---- corners (the app's own), with the vertical load: a compression gives the tyres more grip than the flat model
    corners = []
    for line in open(os.path.join(BL.APPDIR, f'learn_{car_id}__{tkey}_opt.txt')):
        f = line.split(';')
        if len(f) >= 14 and f[0].isdigit():
            corners.append(int(int(f[0]) * N / len(n)))
    print('\n corner     | your best through it: min km/h, lateral g, vertical g, grip used | line km/h')
    w = int(40 / step)
    for c, m in enumerate(corners, 1):
        win_ = [(m + o) % N for o in range(-w, w + 1) if seen[(m + o) % N]]
        if not win_:
            continue
        j = win_[int(np.argmin(best_v[win_]))]
        jl = win_[int(np.argmax(np.abs(vlat[win_])))]
        print(f'  C{c:<3d} {cum[m]:5.0f} m | {best_v[j] * 3.6:4.0f}   {abs(vlat[jl]) / G:4.2f} g   {max(vver[win_]) / G:4.2f} g   '
              f'{100 * max(usage[win_]):4.0f}%            | {vline[j] * 3.6:4.0f}')

    # ---- where the time goes: user's best through each 500 m section vs the line
    print('\n section    | you (best pass) | line  | lost')
    sec = int(500 / step)
    tot_y = tot_l = 0
    for s0 in range(0, N, sec):
        sl = slice(s0, min(N, s0 + sec))
        if not seen[sl].all():
            continue
        ty = np.sum(step / np.maximum(best_v[sl], 1))
        tl = np.sum(step / np.maximum(vline[sl], 1))
        tot_y += ty
        tot_l += tl
        print(f'  {cum[s0] / 1000:4.1f}-{min(N, s0 + sec) * step / 1000:4.1f} km | {ty:6.2f} s        | {tl:5.2f} | {ty - tl:+5.2f} s')
    print(f'  total of the sections seen: you {tot_y:.1f} s, line {tot_l:.1f} s (best pass per section, so faster than any real lap)')


if __name__ == '__main__':
    main()
